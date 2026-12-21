defmodule Checkout.Application do
  use Application

  @impl true
  def start(_type, _args) do
    Supervisor.start_link([{Checkout.Ledger, name: Checkout.Ledger}, Checkout.Endpoint],
      strategy: :one_for_one,
      name: Checkout.Supervisor
    )
  end
end
