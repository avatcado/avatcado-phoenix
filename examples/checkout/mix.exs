defmodule Checkout.MixProject do
  use Mix.Project

  def application, do: [mod: {Checkout.Application, []}, extra_applications: [:logger]]

  def project do
    profile = System.get_env("PHOENIX_LINE", "1.8")

    {phoenix, ecto} =
      case profile do
        "1.7" -> {"1.7.26", "3.14.3"}
        "1.8" -> {"1.8.19", "3.15.0"}
        _ -> raise ArgumentError, "Choose a tested Phoenix version"
      end

    [
      app: :checkout,
      version: "0.1.0",
      elixir: "~> 1.19",
      lockfile: "mix-#{profile}.lock",
      deps: [
        {:avatcado_phoenix, "== 0.1.0", path: "../.."},
        {:avatcado, "== 0.1.0", path: "../../.build/sdk/avatcado", override: true},
        {:phoenix, "== " <> phoenix},
        {:ecto, "== " <> ecto, override: true},
        {:plug, "== 1.20.6", override: true},
        {:bandit, "~> 1.16.0"},
        {:jason, "~> 1.4.5"}
      ]
    ]
  end
end
