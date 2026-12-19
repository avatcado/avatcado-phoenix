defmodule Checkout.Registration do
  use Ecto.Schema
  import Ecto.Changeset
  alias Avatcado.Phoenix.Changeset, as: Check

  @primary_key false
  embedded_schema do
    field(:number, :string, redact: true)
  end

  def changeset(params, type) do
    form =
      %__MODULE__{}
      |> cast(params, [:number])
      |> validate_required(:number)

    case type do
      :vat -> Check.validate_vat_format(form, :number)
      :eori -> Check.validate_eori_format(form, :number)
    end
  end

  def decision(params, type, client) do
    form = changeset(params, type)

    result =
      case type do
        :vat -> Check.check_vat(form, :number, client)
        :eori -> Check.check_eori(form, :number, client)
      end

    case result do
      {:valid, _, _} -> {200, "verified"}
      {:invalid, _, _} -> {422, "unregistered"}
      {:malformed, _, _} -> {422, "correct_format"}
      {:skipped, _} -> {422, "correct_format"}
      {:unavailable, _, _} -> {503, "retry_later"}
      {:error, _, _} -> {503, "review"}
      {:review, _, _} -> {200, "review"}
    end
  end
end
