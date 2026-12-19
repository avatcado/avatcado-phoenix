# Avatcado for Phoenix

<img src="https://www.avatcado.com/logo-512.png" width="64" height="64" alt="" />

[![CI](https://github.com/avatcado/avatcado-phoenix/actions/workflows/ci.yml/badge.svg)](https://github.com/avatcado/avatcado-phoenix/actions/workflows/ci.yml)
[![Phoenix](https://img.shields.io/badge/Phoenix-1.7%20%7C%201.8-FD4F00)](https://www.phoenixframework.org/)
[![License](https://img.shields.io/badge/license-MIT-green)](LICENSE)

Add local VAT, GST and EORI checks to Ecto changesets. Request a remote registry lookup explicitly and receive a separate result when a service is unavailable. Use the same [Elixir client](https://github.com/avatcado/avatcado-elixir) in controllers, contexts and background jobs. The webhook plug authenticates incoming bytes before JSON parsing.

## Try the checkout

The [sample application](examples/checkout) runs a supervised Phoenix endpoint, router, controllers and an embedded Ecto schema. It uses isolated test clients and synthetic signed callbacks. It opens no public listener and needs no credentials or database.

Follow the [candidate setup](CONTRIBUTING.md#prepare-the-client) from a source checkout, then run the example.

```sh
cd examples/checkout
mix deps.get --check-locked
mix run demo.exs
mix test --warnings-as-errors
```

| Scenario | HTTP response | Meaning |
| --- | --- | --- |
| Valid | 200 verified | A fresh lookup completed successfully |
| Invalid | 422 unregistered | A fresh lookup completed with a negative answer |
| Malformed | 422 correct_format | The input failed syntax checks |
| Outage | 503 retry_later | The registration remains unresolved |
| Stale | 200 review | The example requests manual review |

The demo sends the same signed job twice and records one outcome. [The endpoint tests](examples/checkout/test/endpoint_test.exs) also cover EORI, all four event types, missing configuration, tampering and concurrent requests.

## Install

The first Hex release is still a candidate. Until both packages have been verified on Hex, use the [local packaging instructions](CONTRIBUTING.md). Once released, add `{:avatcado_phoenix, "~> 0.1.0"}` to your dependencies and run `mix deps.get`. The package brings in `avatcado`, `ecto` and `plug`. Your application chooses the Phoenix version, server, JSON parser and database.

## Supply a client at runtime

[Create a free test key](https://www.avatcado.com/sign-up) to try synthetic lookups. Keep hosted secrets and API keys in the server environment. A signing secret comes from your webhook configuration. If you only use lookups, omit both the secret and the receiver plug.

The [runtime example](examples/checkout/config/runtime.exs) builds a reusable client and sets deadlines in milliseconds. Use your own OTP application name in place of `:checkout`.

```elixir
import Config

if config_env() == :prod do
  secret = System.fetch_env!("AVATCADO_WEBHOOK_SECRET")
  if String.trim(secret) == "", do: raise("Missing webhook secret")

  config :checkout,
    avatcado_client:
      Avatcado.new!(
        api_key: System.fetch_env!("AVATCADO_API_KEY"),
        timeout: 3000,
        total_timeout: 6000,
        retries: 1
      ),
    webhook_secret: secret
end
```

### Inject per request

A provider receives the connection followed by any extra arguments. It can select a client using an authenticated tenant or return one configured client. Only use trusted server context to choose the account. The [sample router and providers](examples/checkout/lib/endpoint.ex) implement the following pattern.

```elixir
defmodule Checkout.Settings do
  @moduledoc "Runtime providers. The offline demo injects a test client for each request."
  def client!(_conn), do: Application.fetch_env!(:checkout, :avatcado_client)
  def secret!(_conn), do: Application.fetch_env!(:checkout, :webhook_secret)
end
```

```elixir
  pipeline :registry do
    plug(Avatcado.Phoenix, client: {Checkout.Settings, :client!, []})
  end
```

Apply `pipe_through(:registry)` to the routes that use registration checks. Retrieve the client with `Avatcado.Phoenix.fetch_client!(conn)`. An earlier plug can inject a client using `Avatcado.Phoenix.put_client(conn, client)` and bypass the default provider. Failed resolution halts the request with HTTP 503 and a generic message.

Use an injected client directly for batch and queued VAT checks, rates, EORI and webhook management. The [SDK documentation](https://github.com/avatcado/avatcado-elixir#pick-an-operation) covers all 14 operations, timeouts, retries, cancellation tokens and private request IDs. Never repeat an ambiguous submission or delivery based solely on a timeout.

## Separate syntax from registry answers

Use `Avatcado.Phoenix.Changeset.validate_vat_format/3` or `validate_eori_format/3` during form editing. These run locally, preserve the original input and record Ecto validation metadata. Pass `message:` to customize the error or `allow_unsupported: true` to defer unsupported countries. Use `Ecto.Changeset.validate_required/2` separately for mandatory fields.

Run `check_vat/4` or `check_eori/4` explicitly on submission. The [tested checkout schema](examples/checkout/lib/registration.ex) shows one possible policy.

```elixir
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
```

| Tag | Returned values and effects |
| --- | --- |
| `:skipped` | Original changeset only. No call when the form is invalid or the value is empty or unchanged. |
| `:valid` | Unchanged changeset and fresh positive response. |
| `:invalid` | Changeset with a registration error and a fresh negative response. |
| `:malformed` | Changeset with a format error and the corresponding API error. |
| `:review` | Unchanged changeset and a cached, stale, fallback, unrecognized or mismatched response. |
| `:unavailable` | Unchanged changeset and an outage, timeout, network or rate-limit error. |
| `:error` | Unchanged changeset and another error such as authentication or cancellation. |

A fresh answer can decide registration only when the returned identifier and country match the submitted value after normalization. The check accounts for Swiss suffixes, Liechtenstein prefixes, Australian ABNs and Greek EORI prefixes. A format error about another identifier leaves the field unchanged. Duplicate options fail before dispatch.

Remote checks accept `message:` for negative answers and `format_message:` for malformed numbers. Both accept `cache:`, `request_id:` and `cancellation:`. VAT checks also support `requester_vat_number:` and `fallback:`. Omitted flags retain server defaults. A requester normally disables both cache and fallback. Pass `true` or `false` to override a default. In a LiveView, avoid blocking validation on each keystroke. A form can remain locally valid while the remote decision is unresolved, so branch on the result tag before persistence.

## Receive signed callbacks

Run `Avatcado.Phoenix.Webhook` in your endpoint before `Plug.Parsers`. Give it the exact callback path and a runtime signing-secret provider.

```elixir
defmodule Checkout.Endpoint do
  use Phoenix.Endpoint, otp_app: :checkout

  plug(Avatcado.Phoenix.Webhook,
    path: "/webhooks/avatcado",
    secret: {Checkout.Settings, :secret!, []}
  )

  plug(Plug.Parsers, parsers: [:json], json_decoder: Jason)
  plug(Checkout.Router)
end
```

Only a POST to the exact configured path is accepted. The plug rejects alternate spellings that Phoenix routes to the same receiver, including doubled slashes and encoded path segments. Unrelated paths pass through unchanged. A rejected request cannot reuse a previously verified event. The plug authenticates the original bytes, removes signature headers and leaves body parameters empty. Read the verified struct with `Avatcado.Phoenix.Webhook.fetch_event!(conn)`. Never trust query parameters as event data. Bad signatures or expired events yield HTTP 400, incorrect methods yield 405, oversized bodies yield 413 and unavailable secrets yield 503.

The maximum body size is 16 MiB. Lower it with `max_bytes:` when appropriate. The default timestamp tolerance is 300 seconds in either direction and can be narrowed with `tolerance:`. For custom handling before any parser, `Avatcado.Phoenix.Webhook.verify(conn, secret)` returns `{:ok, event, conn}` or `{:error, reason, conn}` without sending a response. Continue with the returned connection.

Use `Avatcado.Webhook.event_key(event)` to deduplicate a signed validation or batch by account. Test events have no business key. The [demo ledger](examples/checkout/lib/ledger.ex) is in memory. In production, enforce a durable unique constraint and apply the business update in the same transaction before acknowledging delivery.

## Test your own controllers

Use `Avatcado.Phoenix.Testing.with_conn(conn, fn mock, conn -> ... end)` to attach an isolated test client. Add expected lookups with `Avatcado.Testing.vat(mock, number, outcome)` or `Avatcado.Testing.eori/3`. Supported outcomes are `:valid`, `:invalid`, `:stale`, `:malformed` and `:unavailable`. Unexpected and unused calls fail the test. For a receiver, sign the exact binary with `Avatcado.Phoenix.Testing.put_signature(conn, raw, disposable_secret)` before dispatch. The [demo](examples/checkout/demo.exs) uses these helpers with `Phoenix.ConnTest`.

Keep parameters, API credentials, signatures, identifiers and response bodies out of logs. Filter sensitive parameters in Phoenix, mark sensitive Ecto fields with `redact: true` and avoid inspecting raw request connections or changesets. See the [security policy](SECURITY.md).

## Compatibility

Require Elixir 1.19 or later, Erlang/OTP 28.4 or later and Plug 1.20.6 or later in the 1.x line. The application matrix covers Phoenix 1.7.26 with Ecto 3.14.3 and Phoenix 1.8.19 with Ecto 3.15.0. Both use the same Elixir SDK 0.1 line.

Releases use semantic versioning. During 0.x, patches preserve the public API and breaking changes require a minor release. From 1.0, breaking changes require a major release. Deprecations include migration instructions and remain available for at least one minor release before removal in an eligible breaking release.

Read the [contribution guide](CONTRIBUTING.md), [changelog](CHANGELOG.md) and [API documentation](https://docs.avatcado.com). Licensed under [MIT](LICENSE).
