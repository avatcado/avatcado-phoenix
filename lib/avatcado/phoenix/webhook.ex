defmodule Avatcado.Phoenix.Webhook do
  @moduledoc """
  Verify a signed callback before Plug.Parsers reads the request body.

  Configure an exact path and a secret provider. A matching POST request is
  read once, verified locally and exposed through fetch_event!/1. The plug
  drops signature headers and keeps body parameters empty. Other routes pass
  through unchanged. Select the account using trusted server context.
  """
  @behaviour Plug
  alias Avatcado.Phoenix.Provider
  alias Plug.Conn
  alias Avatcado.Webhook, as: Signature

  @max_bytes 16 * 1024 * 1024
  @type result ::
          {:ok, Signature.event(), Conn.t()}
          | {:error, :too_large | :invalid_webhook | :body_unavailable, Conn.t()}

  @impl true
  @spec init(keyword()) :: map()
  def init(opts) do
    Provider.options!(opts, [:path, :secret, :tolerance, :max_bytes])
    path = opts[:path]
    max_bytes = Keyword.get(opts, :max_bytes, @max_bytes)
    tolerance = Keyword.get(opts, :tolerance, 300)

    unless is_binary(path) and Regex.match?(~r/\A\/[a-zA-Z0-9._~\/-]*\z/, path) and
             not String.contains?(path, "//") and
             not Enum.any?(String.split(path, "/"), &(&1 in [".", ".."])) and
             max_bytes in 1..@max_bytes and tolerance in 0..300 do
      raise ArgumentError, "Invalid webhook path, body limit or timestamp tolerance"
    end

    %{
      path: path,
      secret: Provider.validate!(opts[:secret]),
      max_bytes: max_bytes,
      tolerance: tolerance
    }
  end

  @impl true
  @spec call(Conn.t(), map()) :: Conn.t()
  def call(%Conn{request_path: path} = conn, %{path: expected}) when path != expected do
    # Phoenix routes by decoded segments. Reject alternate spellings of this
    # receiver before an unverified body can reach its controller or parser.
    segments = Enum.map(conn.script_name ++ conn.path_info, &URI.decode/1)
    if segments == String.split(expected, "/", trim: true), do: reject(conn, 400), else: conn
  end

  def call(%Conn{method: method} = conn, _) when method != "POST" do
    conn |> Conn.put_resp_header("allow", "POST") |> reject(405)
  end

  def call(%Conn{} = conn, opts) do
    secret = Provider.resolve(opts.secret, conn)

    if is_binary(secret) and String.trim(secret) != "" do
      case verify(conn, secret, max_bytes: opts.max_bytes, tolerance: opts.tolerance) do
        {:ok, event, conn} -> Conn.put_private(conn, :avatcado_event, event)
        {:error, :too_large, conn} -> reject(conn, 413)
        {:error, _, conn} -> reject(conn, 400)
      end
    else
      reject(conn, 503)
    end
  end

  @doc "Read and verify a single body without sending a response. Use now only with a trusted clock in tests."
  @spec verify(Conn.t(), String.t(), keyword()) :: result()
  def verify(%Conn{} = conn, secret, opts \\ []) do
    Provider.options!(opts, [:max_bytes, :now, :tolerance])
    limit = Keyword.get(opts, :max_bytes, @max_bytes)
    unless limit in 1..@max_bytes, do: raise(ArgumentError, "Invalid webhook body limit")
    read_and_verify(conn, secret, limit, Keyword.delete(opts, :max_bytes))
  end

  defp read_and_verify(conn, secret, limit, opts) do
    case Conn.read_body(conn,
           length: limit,
           read_length: min(limit, 1_000_000),
           read_timeout: 5000
         ) do
      {:ok, raw, next} when byte_size(raw) <= limit ->
        cleaned = scrub(%{next | body_params: %{}})

        case Signature.verify(raw, conn.req_headers, secret, opts) do
          {:ok, event} -> {:ok, event, cleaned}
          {:error, _} -> {:error, :invalid_webhook, cleaned}
        end

      {status, _, next} when status in [:more, :ok] ->
        {:error, :too_large, scrub(next)}

      {:error, _} ->
        {:error, :body_unavailable, scrub(conn)}
    end
  rescue
    _ -> {:error, :body_unavailable, scrub(conn)}
  end

  @doc "Fetch a previously verified event. Never use query or body parameters as event data."
  @spec fetch_event!(Conn.t()) :: Signature.event()
  def fetch_event!(%Conn{private: %{avatcado_event: event}}), do: event
  def fetch_event!(%Conn{}), do: raise(ArgumentError, "No verified Avatcado event")

  defp reject(conn, status),
    do: conn |> scrub() |> Conn.send_resp(status, "Webhook rejected") |> Conn.halt()

  defp scrub(conn) do
    headers =
      Enum.reject(conn.req_headers, fn {name, _} ->
        String.downcase(name, :ascii) in ["x-avatcado-signature", "x-vatly-signature"]
      end)

    %{conn | req_headers: headers, private: Map.delete(conn.private, :avatcado_event)}
  end
end
