defmodule Checkout.Settings do
  @moduledoc "Runtime providers. The offline demo injects a test client for each request."
  def client!(_conn), do: Application.fetch_env!(:checkout, :avatcado_client)
  def secret!(_conn), do: Application.fetch_env!(:checkout, :webhook_secret)
end

defmodule Checkout.ErrorJSON do
  def render(_template, _assigns), do: %{error: "Request failed"}
end

defmodule Checkout.Controller do
  use Phoenix.Controller, formats: [:json]
  alias Avatcado.Phoenix, as: Integration

  def vat(conn, params), do: registration(conn, params, :vat)
  def eori(conn, params), do: registration(conn, params, :eori)

  def webhook(conn, _params) do
    event = Integration.Webhook.fetch_event!(conn)

    receipt =
      Checkout.Ledger.record(Map.get(conn.private, :ledger, Checkout.Ledger), :demo, event)

    json(conn, %{receipt: receipt})
  end

  defp registration(conn, params, type) do
    client = Integration.fetch_client!(conn)
    {status, decision} = Checkout.Registration.decision(params, type, client)
    conn |> put_status(status) |> json(%{decision: decision})
  end
end

defmodule Checkout.Router do
  use Phoenix.Router

  pipeline :registry do
    plug(Avatcado.Phoenix, client: {Checkout.Settings, :client!, []})
  end

  scope "/" do
    pipe_through(:registry)
    post("/vat", Checkout.Controller, :vat)
    post("/eori", Checkout.Controller, :eori)
  end

  post("/webhooks/avatcado", Checkout.Controller, :webhook)
end

defmodule Checkout.Endpoint do
  use Phoenix.Endpoint, otp_app: :checkout

  plug(Avatcado.Phoenix.Webhook,
    path: "/webhooks/avatcado",
    secret: {Checkout.Settings, :secret!, []}
  )

  plug(Plug.Parsers, parsers: [:json], json_decoder: Jason)
  plug(Checkout.Router)
end
