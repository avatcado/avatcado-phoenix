defmodule Checkout.Ledger do
  use Agent

  @moduledoc """
  Single-process receipt storage for the offline example. In a real app
  enforce uniqueness by account and signed key in the same database
  transaction as the business update, then acknowledge delivery.
  """
  alias Avatcado.{
    BatchCompletedEvent,
    TestEvent,
    ValidationCompletedEvent,
    ValidationFailedEvent,
    Webhook
  }

  def start_link(opts \\ []), do: Agent.start_link(fn -> %{} end, opts)
  def count(store), do: Agent.get(store, &map_size/1)
  def record(_store, _account, %TestEvent{}), do: "test"

  def record(store, account, event) do
    key = {account, Webhook.event_key(event)}

    outcome =
      case event do
        %ValidationCompletedEvent{data: data} -> {:completed, data.valid}
        %ValidationFailedEvent{} -> :defer
        %BatchCompletedEvent{data: data} -> {:batch, data.summary}
      end

    Agent.get_and_update(store, fn records ->
      if Map.has_key?(records, key) do
        {"duplicate", records}
      else
        {"recorded", Map.put(records, key, outcome)}
      end
    end)
  end
end
