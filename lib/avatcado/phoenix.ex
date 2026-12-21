defmodule Avatcado.Phoenix do
  @moduledoc """
  Request-scoped client injection for Phoenix controllers and Plug pipelines.

  Configure client as a module, function and arguments tuple. The provider
  receives the connection followed by your extra arguments and must return
  an Avatcado.Client. The provider runs only when no earlier plug supplied a
  client. Failed resolution halts the request with HTTP 503.
  """
  @behaviour Plug
  alias Avatcado.Client
  alias Avatcado.Phoenix.Provider
  alias Plug.Conn

  @impl true
  @spec init(keyword()) :: Provider.t()
  def init(opts) do
    Provider.options!(opts, [:client])
    Provider.validate!(opts[:client])
  end

  @impl true
  @spec call(Conn.t(), Provider.t()) :: Conn.t()
  def call(%Conn{private: %{avatcado_client: %Client{}}} = conn, _), do: conn

  def call(%Conn{} = conn, provider) do
    case Provider.resolve(provider, conn) do
      %Client{} = client -> put_client(conn, client)
      _ -> conn |> Conn.send_resp(503, "Client unavailable") |> Conn.halt()
    end
  end

  @doc "Attach a trusted client to a request. Useful for application overrides and isolated tests."
  @spec put_client(Conn.t(), Client.t()) :: Conn.t()
  def put_client(%Conn{} = conn, %Client{} = client),
    do: Conn.put_private(conn, :avatcado_client, client)

  @doc "Fetch the injected client or raise when the plug was not run."
  @spec fetch_client!(Conn.t()) :: Client.t()
  def fetch_client!(%Conn{private: %{avatcado_client: %Client{} = client}}), do: client
  def fetch_client!(%Conn{}), do: raise(ArgumentError, "Missing Avatcado request client")
end
