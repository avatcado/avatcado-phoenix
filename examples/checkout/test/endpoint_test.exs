defmodule Checkout.EndpointTest do
  use ExUnit.Case, async: true
  alias Avatcado.Phoenix.Testing
  import Phoenix.ConnTest, only: [build_conn: 0, dispatch: 5, json_response: 2]
  import Plug.Conn, only: [put_req_header: 3, put_private: 3]

  defp post(conn, path, payload) do
    conn
    |> put_req_header("content-type", "application/json")
    |> dispatch(Checkout.Endpoint, :post, path, payload)
  end

  test "real endpoint separates fresh, negative, cached and operational results" do
    Testing.with_conn(build_conn(), fn mock, conn ->
      for {outcome, status, decision} <- [
            {:valid, 200, "verified"},
            {:invalid, 422, "unregistered"},
            {:stale, 200, "review"},
            {:unavailable, 503, "retry_later"},
            {:malformed, 422, "correct_format"}
          ] do
        Avatcado.Testing.vat(mock, "DE111111111", outcome)
        reply = post(conn, "/vat", JSON.encode!(%{number: "DE111111111"}))
        assert %{"decision" => ^decision} = json_response(reply, status)
        refute reply.resp_body =~ ~r/DE111111111|avat_test|private/
      end

      Avatcado.Testing.eori(mock, "NL111111111", :valid)

      assert %{"decision" => "verified"} =
               post(conn, "/eori", ~s({"number":"NL111111111"})) |> json_response(200)
    end)
  end

  test "invalid local input never reaches an upstream registry" do
    Testing.with_conn(build_conn(), fn mock, conn ->
      for path <- ["/vat", "/eori"], body <- ["{}", ~s({"number":"GB1"})] do
        assert %{"decision" => "correct_format"} = post(conn, path, body) |> json_response(422)
      end

      assert Avatcado.Testing.calls(mock) == 0
    end)
  end

  test "unconfigured application fails without contacting a remote server" do
    reply = post(build_conn(), "/vat", ~s({"number":"DE111111111"}))
    assert reply.status == 503
  end

  test "overlapping requests use their own test client" do
    tasks =
      for i <- 1..16 do
        Task.async(fn ->
          Testing.with_conn(build_conn(), fn mock, conn ->
            valid = rem(i, 2) == 0
            Avatcado.Testing.vat(mock, "DE111111111", if(valid, do: :valid, else: :invalid))
            reply = post(conn, "/vat", ~s({"number":"DE111111111"}))
            assert reply.status == if(valid, do: 200, else: 422)
          end)
        end)
      end

    Task.await_many(tasks)
  end

  test "all four event shapes arrive before JSON parsing and duplicates have no second effect" do
    fixture = File.read!("../../tests/fixtures/contract-v1.json") |> JSON.decode!()
    secret = fixture["webhook_secret"]
    {:ok, store} = Checkout.Ledger.start_link()

    for %{"body" => raw} <- Enum.flat_map(fixture["cases"], &Map.get(&1, "callbacks", [])) do
      conn = build_conn() |> put_private(:ledger, store) |> Testing.put_signature(raw, secret)
      assert post(conn, "/webhooks/avatcado", raw <> " ").status == 400
      reply = post(conn, "/webhooks/avatcado", raw)
      assert reply.status == 200
      refute reply.resp_body =~ ~r/sha256=|DE111|batch_id/

      refute Enum.any?(reply.req_headers, fn {name, _} ->
               String.ends_with?(name, "-signature")
             end)

      replay = post(conn, "/webhooks/avatcado", raw)

      if JSON.decode!(raw)["event"] == "test" do
        assert %{"receipt" => "test"} = json_response(replay, 200)
      else
        assert %{"receipt" => "recorded"} = json_response(reply, 200)
        assert %{"receipt" => "duplicate"} = json_response(replay, 200)
      end
    end

    assert Checkout.Ledger.count(store) == 3
  end

  test "a router alias cannot bypass the webhook plug" do
    raw =
      ~s({"event":"test","data":{"message":"private-value"},"created_at":"2026-01-15T12:00:00Z"})

    conn = build_conn() |> Testing.put_signature(raw, "synthetic-webhook-key-v1")

    for path <- ["/webhooks//avatcado", "/webhooks/%61vatcado", "/webhooks/avatcado/"] do
      reply = post(conn, path, raw)
      assert reply.status in [400, 404]
      refute reply.resp_body =~ "private-value"

      refute Enum.any?(reply.req_headers, fn {name, _} ->
               String.ends_with?(name, "-signature")
             end)
    end
  end
end
