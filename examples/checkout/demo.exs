import Phoenix.ConnTest, only: [build_conn: 0, dispatch: 5, json_response: 2]
import Plug.Conn, only: [put_req_header: 3, put_private: 3]
alias Avatcado.Phoenix.Testing

post = fn conn, path, payload ->
  conn
  |> put_req_header("content-type", "application/json")
  |> dispatch(Checkout.Endpoint, :post, path, payload)
end

Testing.with_conn(build_conn(), fn mock, conn ->
  for {number, outcome} <- [
        {"DE111111111", :valid},
        {"DE000000000", :invalid},
        {"DE123", :malformed},
        {"DE999999999", :unavailable},
        {"DE555555555", :stale}
      ] do
    if outcome != :malformed, do: Avatcado.Testing.vat(mock, number, outcome)
    response = post.(conn, "/vat", JSON.encode!(%{number: number}))

    IO.puts(
      "#{outcome} -> #{response.status} #{json_response(response, response.status)["decision"]}"
    )
  end
end)

fixture = File.read!("../../tests/fixtures/contract-v1.json") |> JSON.decode!()

callback =
  fixture["cases"]
  |> Enum.flat_map(&Map.get(&1, "callbacks", []))
  |> Enum.find(&(&1["headers"]["x-avatcado-event"] == "validation.completed"))

raw = callback["body"]
{:ok, store} = Checkout.Ledger.start_link()

for _ <- 1..2 do
  conn =
    build_conn()
    |> put_private(:ledger, store)
    |> Testing.put_signature(raw, fixture["webhook_secret"])

  reply = post.(conn, "/webhooks/avatcado", raw)
  IO.puts("callback -> #{json_response(reply, 200)["receipt"]}")
end

Agent.stop(store)
