defmodule Avatcado.Phoenix.Changeset do
  @moduledoc """
  Local Ecto format checks and separate opt-in remote checks for changed values.

  Use Ecto.Changeset.validate_required/2 for required values. Remote checks
  skip invalid changesets and empty or unchanged values. A stale, cached or
  fallback answer requires review. Only a fresh negative answer or an explicit
  format error adds an error to the changeset.
  """
  alias Avatcado.{Client, EORI, Error, Format, Response, VAT}
  alias Avatcado.Phoenix.Provider
  alias Ecto.Changeset

  @type outcome(data, meta) ::
          {:skipped, Changeset.t()}
          | {:valid | :invalid | :review, Changeset.t(), Response.t(data, meta)}
          | {:malformed | :unavailable | :error, Changeset.t(), Error.t()}

  @doc "Screen a VAT or GST number locally. Options include message and allow_unsupported."
  @spec validate_vat_format(Changeset.t(), atom(), keyword()) :: Changeset.t()
  def validate_vat_format(changeset, field, opts \\ []),
    do: validate_format(changeset, field, :vat, opts)

  @doc "Screen an EORI number locally. Options include message and allow_unsupported."
  @spec validate_eori_format(Changeset.t(), atom(), keyword()) :: Changeset.t()
  def validate_eori_format(changeset, field, opts \\ []),
    do: validate_format(changeset, field, :eori, opts)

  @doc "Check a changed VAT or GST number remotely. Accepts VAT.validate/3 options plus message and format_message."
  @spec check_vat(Changeset.t(), atom(), Client.t(), keyword()) ::
          outcome(Avatcado.VATResult.t(), Avatcado.VATMeta.t())
  def check_vat(changeset, field, client, opts \\ []),
    do: check(changeset, field, client, :vat, opts)

  @doc "Check a changed EORI number remotely. Accepts EORI.validate/3 options plus message and format_message."
  @spec check_eori(Changeset.t(), atom(), Client.t(), keyword()) ::
          outcome(Avatcado.EORIResult.t(), Avatcado.EORIMeta.t())
  def check_eori(changeset, field, client, opts \\ []),
    do: check(changeset, field, client, :eori, opts)

  defp format_info(:vat), do: {:vat_format, "has an invalid VAT format", "invalid_vat_format"}
  defp format_info(:eori), do: {:eori_format, "has an invalid EORI format", "invalid_eori_format"}

  defp validate_format(changeset, field, type, opts) do
    {validation, default, _} = format_info(type)
    Provider.options!(opts, [:message, :allow_unsupported])
    opts = Keyword.merge([message: default, allow_unsupported: false], opts)

    unless is_binary(opts[:message]) and is_boolean(opts[:allow_unsupported]) do
      raise ArgumentError, "Invalid format validation settings"
    end

    Changeset.validate_change(changeset, field, {:avatcado_format, type}, fn key, value ->
      result =
        case type do
          :vat -> Format.vat(value)
          :eori -> Format.eori(value)
        end

      if result == :recognized or (result == :unsupported and opts[:allow_unsupported]) do
        []
      else
        [{key, {opts[:message], [validation: validation, reason: result]}}]
      end
    end)
  end

  defp check(%Changeset{valid?: false} = changeset, _, _, _, _), do: {:skipped, changeset}

  defp check(%Changeset{} = changeset, field, %Client{} = client, type, opts) do
    value = Changeset.get_change(changeset, field)
    {_, default, malformed} = format_info(type)

    cond do
      is_nil(value) or (is_binary(value) and String.trim(value) == "") ->
        {:skipped, changeset}

      not Provider.unique_options?(opts) ->
        {:error, changeset, %Error{kind: :invalid_argument}}

      true ->
        message = Keyword.get(opts, :message, "is not registered")
        format_message = Keyword.get(opts, :format_message, default)

        unless is_binary(message) and is_binary(format_message),
          do: raise(ArgumentError, "Invalid field message")

        options = Keyword.drop(opts, [:message, :format_message])

        reply =
          case type do
            :vat -> VAT.validate(client, value, options)
            :eori -> EORI.validate(client, value, options)
          end

        case reply do
          {:ok, %{meta: %{cached: false, stale: false, source_status: "live"}} = result} ->
            cond do
              not same_registration?(type, value, result.data) ->
                {:review, changeset, result}

              result.data.valid ->
                {:valid, changeset, result}

              true ->
                invalid =
                  Changeset.add_error(changeset, field, message,
                    validation: :avatcado_registration,
                    kind: type
                  )

                {:invalid, invalid, result}
            end

          {:ok, result} ->
            {:review, changeset, result}

          {:error, %Error{kind: :invalid_request, code: ^malformed} = error} ->
            if matches_format_error?(type, value, error.problem) do
              {validation, _, _} = format_info(type)

              invalid =
                Changeset.add_error(changeset, field, format_message,
                  validation: validation,
                  reason: :malformed
                )

              {:malformed, invalid, error}
            else
              {:error, changeset, error}
            end

          {:error, %Error{kind: kind} = error}
          when kind in [:network, :unavailable, :timeout, :rate_limited] ->
            {:unavailable, changeset, error}

          {:error, error} ->
            {:error, changeset, error}
        end
    end
  end

  defp same_registration?(type, input, data) do
    expected = canonical(type, input)
    String.starts_with?(expected, data.country_code) and expected == number(type, data)
  end

  defp matches_format_error?(type, input, problem) do
    returned = number(type, problem)
    is_nil(returned) or canonical(type, input) == canonical(type, returned)
  end

  defp number(:vat, data), do: data.vat_number
  defp number(:eori, data), do: data.eori_number

  # Compare against the API's canonical identifier without changing the submitted input.
  defp canonical(type, raw) do
    normalized = raw |> String.upcase() |> String.replace(~r/[\s\x{FEFF}.-]/u, "")

    case type do
      :vat ->
        normalized
        |> String.replace(~r/(?:MWST|TVA|IVA|MVA)\z/, "")
        |> String.replace(~r/\A(?:CHE|LI)(?=\d)/, "CH")
        |> String.replace(~r/\AABN(?=\d)/, "AU")

      :eori ->
        String.replace(normalized, ~r/\AEL(?=\d)/, "GR")
    end
  end
end
