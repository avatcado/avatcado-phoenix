defmodule Checkout.PlugTest do
  use ExUnit.Case, async: true
  alias Avatcado.Phoenix, as: Integration
  alias Avatcado.Phoenix.{Testing, Webhook}
  import Plug.Test, only: [conn: 2, conn: 3]

  @raw ~s({"event": "test", "data":{"message":"café"}, "created_at":"2026-01-15T12:00:00Z"}\n)
  @secret "disposable"
  @path "/hooks/avatcado"

  def provider(conn, account) do
    send(self(), {:called, account, conn.request_path})
    Avatcado.new!(api_key: "avat_test_sdk_fixture")
  end

  def secret(conn),
    do: if(conn.request_path == @path, do: @secret, else: raise("unexpected path"))

  defp hook(extra \\ []),
    do: Webhook.init(Keyword.merge([path: @path, secret: {__MODULE__, :secret, []}], extra))

  defp signed(raw \\ @raw, body \\ @raw),
    do: conn(:post, @path, body) |> Testing.put_signature(raw, @secret)

  test "request client is loaded lazily by MFA and can be overridden" do
    options = Integration.init(client: {__MODULE__, :provider, [:shop]})
    refute_received {:called, _, _}
    conn = conn(:get, "/orders")
    assert_raise ArgumentError, fn -> Integration.fetch_client!(conn) end
    loaded = Integration.call(conn, options)
    assert_received {:called, :shop, "/orders"}
    assert %Avatcado.Client{} = Integration.fetch_client!(loaded)
    refute inspect(loaded.private) =~ "avat_test_sdk_fixture"

    Testing.with_conn(conn, fn mock, isolated ->
      client = Integration.fetch_client!(isolated)
      Avatcado.Testing.vat(mock, "DE111111111", :valid)
      assert client == Integration.fetch_client!(Integration.call(isolated, options))
      assert {:ok, %{data: %{valid: true}}} = Avatcado.VAT.validate(client, "DE111111111")
    end)

    refute_received {:called, _, _}
  end

  test "bad configuration fails before dispatch and provider exceptions are redacted" do
    for invalid <- [[], [client: "private"], [client: {Foo, :key, [1]}, unknown: true]] do
      assert_raise ArgumentError, fn -> Integration.init(invalid) end
    end

    for load <- [fn _ -> raise "private" end, fn _ -> nil end] do
      reply = Integration.call(conn(:get, "/"), Integration.init(client: load))
      assert reply.halted and reply.status == 503
      refute reply.resp_body =~ "private"
    end
  end

  test "valid signed events bypass body parsing and leave only a typed event" do
    verified = Webhook.call(signed(), hook())
    refute verified.halted
    assert %Avatcado.TestEvent{data: %{message: "café"}} = Webhook.fetch_event!(verified)
    assert verified.body_params == %{}
    refute inspect(verified.private) =~ ~r/café|disposable|sha256=/
    assert_raise ArgumentError, fn -> Webhook.fetch_event!(conn(:post, @path)) end
  end

  test "other paths preserve the body without loading secrets" do
    other = conn(:post, "/orders", @raw)
    assert other == Webhook.call(other, hook())
    assert {:ok, @raw, _} = Plug.Conn.read_body(other)
    reply = Webhook.call(conn(:get, @path), hook())
    assert reply.halted and reply.status == 405
    assert Plug.Conn.get_resp_header(reply, "allow") == ["POST"]
  end

  test "invalid signatures, stale timestamps, duplicate headers and consumed bodies are rejected" do
    request = signed()
    bad = %{request | req_headers: request.req_headers ++ request.req_headers}
    {:ok, _, read} = Plug.Conn.read_body(request)

    for invalid <- [
          bad,
          read,
          signed(@raw, @raw <> " "),
          conn(:post, @path, @raw),
          Testing.put_signature(conn(:post, @path, @raw), @raw, @secret, 1)
        ] do
      reply = Webhook.call(invalid, hook())
      assert reply.halted and reply.status == 400
      refute reply.resp_body =~ ~r/café|sha256|disposable/
    end
  end

  test "oversized bodies, resolver failures and unsafe webhook settings fail closed" do
    oversized = Webhook.call(signed(), hook(max_bytes: 8))
    assert oversized.halted and oversized.status == 413

    for resolver <- [fn _ -> raise "private" end, fn _ -> "" end] do
      unavailable = Webhook.call(signed(), hook(secret: resolver))
      assert unavailable.halted and unavailable.status == 503
      refute unavailable.resp_body =~ "private"
    end

    for options <- [
          [path: "other"],
          [secret: "private"],
          [now: 1],
          [max_bytes: 0],
          [tolerance: 301]
        ] do
      assert_raise ArgumentError, fn -> hook(options) end
    end
  end

  test "rejected requests cannot keep a previous verified event" do
    first = Webhook.call(signed(), hook())
    assert %Avatcado.TestEvent{} = Webhook.fetch_event!(first)

    for opts <- [hook(), hook(secret: fn _ -> nil end)] do
      refused = Webhook.call(first, opts)
      assert refused.halted
      assert_raise ArgumentError, fn -> Webhook.fetch_event!(refused) end
    end

    assert {:error, :invalid_webhook, cleaned} = Webhook.verify(first, @secret)
    assert_raise ArgumentError, fn -> Webhook.fetch_event!(cleaned) end
  end

  test "webhook setup rejects paths that a router can collapse" do
    for path <- ["//hooks", "/hooks//avatcado", "/hooks/../avatcado", "/hooks/./avatcado"] do
      assert_raise ArgumentError, fn -> hook(path: path) end
    end
  end
end
