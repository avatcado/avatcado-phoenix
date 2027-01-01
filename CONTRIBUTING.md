# Contributing to Avatcado for Phoenix

Use Elixir 1.19 or later, Erlang/OTP 28.4 or later and Python 3.10 or later. Run the tests through the [example application](examples/checkout) so the integration is loaded as a real dependency. The tests use no credentials, database or external service.

## Prepare the client

Install the tools in your development environment.

```sh
mix local.hex 2.8.0 --force
mix local.rebar --force
```

Before the first public release, check out the approved commit from [avatcado-elixir](https://github.com/avatcado/avatcado-elixir) in a sibling folder. Set `AVATCADO_ELIXIR_REVISION` to the exact `SDK_REVISION` in [the preparation script](scripts/prepare_sdk.py). From the integration root, run the following command.

```sh
python3 scripts/prepare_sdk.py --checkout ../avatcado-elixir
```

The script checks the approved revision, GitHub origin and HEAD before invoking Mix. It exports the chosen commit without local edits and builds a fresh package. The same process in CI uses a public repository variable and the fixed official repository. Never supply an untrusted source tree to a package build.

After the public SDK is independently verified, clear the revision variable and run `python3 scripts/prepare_sdk.py` to fetch the exact stable release from Hex. Both modes require the reviewed package digest. Missing packages, unexpected versions, prereleases and mismatched contents stop verification. Preparation creates `.build/sdk`. Use a fresh checkout for a new SDK revision and update the approved revision, version, digest, requirements and test matrix together.

## Updating Plug

The checkout example pins Plug in two independent lockfiles. After changing the exact version in `examples/checkout/mix.exs`, prepare the client and run the following from the repository root.

```sh
(cd examples/checkout && MIX_ENV=test PHOENIX_LINE=1.7 mix deps.update plug)
(cd examples/checkout && MIX_ENV=test PHOENIX_LINE=1.8 mix deps.update plug)
python3 -B scripts/test_gates.py
```

Review both lockfile diffs and run the locked checks below with each Phoenix line.

## Develop and test

Write a failing test before implementing a change. Include both local and remote behavior, invalid inputs, redaction and outages. Preserve Ecto metadata and returned error distinctions. Check the [compatibility policy](README.md#compatibility), public typespecs and examples when changing the API.

```sh
mix format --check-formatted
python3 scripts/test_gates.py
cd examples/checkout
export PHOENIX_LINE=1.8
mix deps.get --check-locked
mix hex.audit --check-unused-ignores
mix test --warnings-as-errors
mix run demo.exs
cd ../..
python3 scripts/verify_package.py --out .build/candidate
```

Repeat with `PHOENIX_LINE=1.7` and a fresh output directory to check the previous supported Phoenix line. Each uses its own lockfile. CI runs both versions under Elixir 1.19 and 1.20. The package verifier works offline after the dependencies are cached. It verifies source tests, executable documentation and the runtime configuration, builds two identical Hex archives and checks each file and dependency. It then installs the packaged sources in a new application outside the checkout and runs the same tests and demo there.

To try the resulting archive in another local application, unpack the verified integration and add a path dependency. Before SDK publication, also add the verified SDK source from `.build/sdk/avatcado` as an explicit path override.

```sh
mkdir -p .build/unpacked
tar -xOf .build/candidate/avatcado_phoenix-0.1.0.tar contents.tar.gz | tar -xzf - -C .build/unpacked
```

## Contract and release checks

The [fixture](tests/fixtures/contract-v1.json) covers 53 synthetic requests for 14 operations and five signed callbacks. Update the reviewed source contract before synchronizing the file. The protected verifier supplies `contract.json` in the consumer root, the [gateway script](scripts/gateway.exs) and an explicit HTTP port at `127.0.0.1` in `AVATCADO_BASE_URL`. The runner uses a synthetic credential and fails when the gateway is missing.

```sh
mix run --no-deps-check -r scripts/gateway.exs -e 'Avatcado.Phoenix.Gateway.run!()'
```

Submit a focused pull request with test results, compatibility implications and synthetic examples. Never include API keys, signatures, customer identifiers or delivery evidence. Report vulnerabilities through the [security policy](SECURITY.md).

Public CI verifies artifacts without release credentials. Release maintainers must verify the exact package digest, SDK version, protected integration results, source revision and compatibility against the previous public release. Never overwrite an existing version. Reinstall both packages from Hex independently after publication. Pause promotion if verification fails.
