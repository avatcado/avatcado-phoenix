defmodule Checkout.ChangesetTest do
  use ExUnit.Case, async: true
  alias Avatcado.Phoenix.Changeset, as: Check
  alias Avatcado.Testing
  alias Ecto.Changeset

  defp input(value),
    do: Changeset.cast({%{}, %{identifier: :string}}, %{identifier: value}, [:identifier])

  test "local checks record Ecto validation metadata and leave optional fields optional" do
    assert %{valid?: true} = Check.validate_vat_format(input(nil), :identifier)
    assert %{valid?: true} = Check.validate_vat_format(input("ABN 51 824 753 556"), :identifier)
    assert %{valid?: true} = Check.validate_eori_format(input("NL111111111"), :identifier)

    changeset =
      Check.validate_vat_format(input("NL111111111"), :identifier, message: "Check VAT syntax")

    refute changeset.valid?
    assert {:identifier, {:avatcado_format, :vat}} in Changeset.validations(changeset)

    assert [{"Check VAT syntax", [validation: :vat_format, reason: :malformed]}] =
             Keyword.get_values(changeset.errors, :identifier)

    refute Check.validate_eori_format(input("GB1"), :identifier).valid?
  end

  test "unknown countries fail local screening unless explicitly allowed" do
    for validate <- [&Check.validate_vat_format/3, &Check.validate_eori_format/3] do
      refute validate.(input("ZZ111111111"), :identifier, []).valid?
      assert validate.(input("ZZ111111111"), :identifier, allow_unsupported: true).valid?

      assert_raise ArgumentError, fn ->
        validate.(input("ZZ1"), :identifier, allow_unsupported: "true")
      end

      assert_raise ArgumentError, fn -> validate.(input("ZZ1"), :identifier, unsafe: true) end
    end
  end

  test "remote validation is explicit and skips invalid, unchanged and empty input" do
    Testing.with_mock(fn mock ->
      client = Testing.client(mock)
      invalid = Check.validate_vat_format(input("DE123"), :identifier)

      for changeset <- [
            invalid,
            input(nil),
            input(" "),
            Changeset.cast({%{identifier: "DE111111111"}, %{identifier: :string}}, %{}, [
              :identifier
            ])
          ] do
        assert {:skipped, ^changeset} = Check.check_vat(changeset, :identifier, client)
        assert {:skipped, ^changeset} = Check.check_eori(changeset, :identifier, client)
      end

      assert Testing.calls(mock) == 0
    end)
  end

  for type <- [:vat, :eori] do
    @type_name type
    test "#{type} distinguishes valid, completed negative and malformed inputs" do
      {lookup, expect, number} = setup_check(@type_name)

      Testing.with_mock(fn mock ->
        client =
          mock
          |> expect.(number, :valid)
          |> expect.(number, :invalid)
          |> expect.(number, :malformed)
          |> Testing.client()

        changeset = input(number)

        assert {:valid, ^changeset, %Avatcado.Response{data: %{valid: true}}} =
                 lookup.(changeset, :identifier, client, [])

        assert {:invalid, %{valid?: false} = invalid, %Avatcado.Response{data: %{valid: false}}} =
                 lookup.(changeset, :identifier, client, message: "Registration not found")

        assert [{"Registration not found", _}] = Keyword.get_values(invalid.errors, :identifier)

        assert {:malformed, %{valid?: false} = bad, %Avatcado.Error{kind: :invalid_request}} =
                 lookup.(changeset, :identifier, client, format_message: "Correct format")

        assert [{"Correct format", _}] = Keyword.get_values(bad.errors, :identifier)
        refute inspect([bad.errors, invalid.errors]) =~ number
      end)
    end

    test "#{type} leaves the changeset unchanged for outages and stale answers" do
      {lookup, expect, number} = setup_check(@type_name)

      Testing.with_mock(fn mock ->
        client =
          mock |> expect.(number, :unavailable) |> expect.(number, :stale) |> Testing.client()

        changeset = input(number)

        assert {:unavailable, ^changeset, %Avatcado.Error{kind: :unavailable}} =
                 lookup.(changeset, :identifier, client, [])

        assert {:review, ^changeset, %Avatcado.Response{meta: %{stale: true}}} =
                 lookup.(changeset, :identifier, client, [])
      end)
    end
  end

  defp setup_check(:vat), do: {&Check.check_vat/4, &Testing.vat/3, "DE111111111"}
  defp setup_check(:eori), do: {&Check.check_eori/4, &Testing.eori/3, "NL111111111"}

  test "a fallback or cached negative requires review" do
    Testing.with_mock(fn mock ->
      for {cached, status} <- [{true, "cached"}, {false, "fallback"}, {false, "future"}] do
        payload = %{
          data: %{
            valid: false,
            vat_number: "RO555555555",
            country_code: "RO",
            company: nil,
            requested_at: "2026-01-15T12:00:00Z"
          },
          meta: %{
            request_id: "offline",
            source: "test",
            source_status: status,
            cached: cached,
            cached_at: if(cached, do: "2026-01-15T12:00:00Z"),
            stale: false
          }
        }

        client =
          mock
          |> Testing.respond(
            :get,
            "/v1/validate?vat_number=RO555555555&requester_vat_number=NL111111111B01&cache=false&fallback=true",
            payload
          )
          |> Testing.client()

        changeset = input("RO555555555")

        assert {:review, ^changeset, %{data: %{valid: false}}} =
                 Check.check_vat(changeset, :identifier, client,
                   requester_vat_number: "NL111111111B01",
                   cache: false,
                   fallback: true
                 )
      end
    end)
  end

  test "timeouts, rate limiting, authentication and requester errors never mark the customer invalid" do
    Testing.with_mock(fn mock ->
      path = "/v1/validate?vat_number=DE111111111"

      client =
        mock
        |> Testing.fail(:get, path)
        |> Testing.respond(:get, path, %{error: %{code: "rate_limit_exceeded"}}, status: 429)
        |> Testing.respond(:get, path, %{error: %{code: "unauthorized"}}, status: 401)
        |> Testing.respond(:get, path, %{error: %{code: "invalid_requester_vat_format"}},
          status: 422
        )
        |> Testing.client()

      changeset = input("DE111111111")

      for {decision, kind} <- [
            unavailable: :network,
            unavailable: :rate_limited,
            error: :authentication,
            error: :invalid_request
          ] do
        assert {^decision, ^changeset, %Avatcado.Error{kind: ^kind}} =
                 Check.check_vat(changeset, :identifier, client)
      end

      token = Avatcado.Cancellation.new()
      Avatcado.Cancellation.cancel(token)

      assert {:error, ^changeset, %Avatcado.Error{kind: :cancelled}} =
               Check.check_vat(changeset, :identifier, client, cancellation: token)

      assert {:error, ^changeset, %Avatcado.Error{kind: :invalid_argument}} =
               Check.check_vat(changeset, :identifier, client, unsupported: true)
    end)
  end

  test "local and remote options never expose sensitive settings" do
    original = input("DE111111111")

    for option <- [[api_key: "private-value"], [message: "private-value", message: "other"]] do
      issue =
        assert_raise ArgumentError, fn ->
          Check.validate_vat_format(original, :identifier, option)
        end

      refute Exception.message(issue) =~ "private-value"
    end

    Testing.with_mock(fn mock ->
      client = Testing.client(mock)

      assert {:error, ^original, %Avatcado.Error{kind: :invalid_argument}} =
               Check.check_vat(original, :identifier, client,
                 message: "one",
                 message: "private-value"
               )

      assert Testing.calls(mock) == 0
    end)
  end

  defp answer(kind, returned, country, valid, extra \\ %{}) do
    key = if kind == :vat, do: :vat_number, else: :eori_number

    data = %{
      key => returned,
      country_code: country,
      valid: valid,
      company: nil,
      requested_at: "2026-01-15T12:00:00Z"
    }

    meta =
      Map.merge(
        %{
          request_id: "trace",
          source: "test",
          source_status: "live",
          cached: false,
          stale: false
        },
        extra
      )

    %Avatcado.HTTPResponse{status: 200, body: JSON.encode!(%{data: data, meta: meta})}
  end

  defp check(kind, submitted, response) do
    client =
      Avatcado.new!(api_key: "avat_test_sdk_fixture", transport: fn _ -> {:ok, response} end)

    lookup = if kind == :vat, do: &Check.check_vat/3, else: &Check.check_eori/3
    changeset = input(submitted)
    {changeset, lookup.(changeset, :identifier, client)}
  end

  test "mismatched identifiers and countries never decide registration" do
    for kind <- [:vat, :eori],
        valid <- [true, false],
        {returned, country} <- [{"DE222222222", "DE"}, {"DE111111111", "NL"}] do
      {changeset, decision} = check(kind, "DE111111111", answer(kind, returned, country, valid))
      assert {:review, ^changeset, %Avatcado.Response{}} = decision
    end
  end

  test "officially normalized identifiers still match local changes" do
    for {kind, submitted, returned} <- [
          {:vat, "de 111.111-111", "DE111111111"},
          {:vat, "ABN 51 824 753 556", "AU51824753556"},
          {:vat, "CHE 123.456.789 MWST", "CH123456789"},
          {:vat, "LI123456789", "CH123456789"},
          {:vat, "NO 123456789 MVA", "NO123456789"},
          {:eori, "el 123.456-789", "GR123456789"}
        ] do
      {changeset, decision} =
        check(kind, submitted, answer(kind, returned, String.slice(returned, 0, 2), true))

      assert {:valid, ^changeset, %Avatcado.Response{}} = decision
    end
  end

  test "inconsistent cache metadata leaves the changeset untouched" do
    for valid <- [false, true] do
      reply = answer(:vat, "DE111111111", "DE", valid, %{cached: true})
      {changeset, decision} = check(:vat, "DE111111111", reply)
      assert {:error, ^changeset, %Avatcado.Error{kind: :invalid_response}} = decision
    end
  end

  test "a format error for another number leaves the input unchanged" do
    payload = %{
      error: %{code: "invalid_vat_format", message: "Check format", vat_number: "NL111111111B01"},
      meta: %{request_id: "trace"}
    }

    {changeset, decision} =
      check(:vat, "DE111111111", %Avatcado.HTTPResponse{status: 422, body: JSON.encode!(payload)})

    assert {:error, ^changeset, %Avatcado.Error{kind: :invalid_request}} = decision
  end
end
