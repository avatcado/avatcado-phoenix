defmodule AvatcadoPhoenix.MixProject do
  use Mix.Project

  def project do
    [
      app: :avatcado_phoenix,
      version: "0.1.0",
      elixir: "~> 1.19",
      description: "Avatcado clients, Ecto checks and signed webhook receivers for Phoenix",
      source_url: "https://github.com/avatcado/avatcado-phoenix",
      deps: [
        {:avatcado, "~> 0.1.0"},
        {:ecto, "~> 3.13"},
        {:plug, "~> 1.20 and >= 1.20.6"}
      ],
      package: [
        licenses: ["MIT"],
        maintainers: ["Remco de Jongh"],
        links: %{
          "GitHub" => "https://github.com/avatcado/avatcado-phoenix",
          "API" => "https://docs.avatcado.com"
        },
        files: ~w(lib mix.exs README.md CHANGELOG.md SECURITY.md LICENSE)
      ]
    ]
  end
end
