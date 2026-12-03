defmodule AshAcceptance.MixProject do
  use Mix.Project

  @version "0.1.0"

  def project do
    [
      app: :ash_acceptance,
      version: @version,
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      description:
        "Acceptance criteria for Ash applications, declared in the vocabulary their journeys use.",
      package: [
        licenses: ["MIT"],
        files: ~w(lib mix.exs README.md CHANGELOG.md usage-rules.md LICENSE)
      ],
      docs: [main: "readme", extras: ["README.md", "CHANGELOG.md"]]
    ]
  end

  def application do
    [extra_applications: [:logger, :crypto]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp deps do
    [
      {:ash_journeys, github: "lukegalea/ash_journeys"},
      {:spark, "~> 2.7"},
      # Tests declare A2UI surfaces, so the vocabulary checks read real manifests
      # (listed for :dev too, so the formatter can import its DSL).
      {:ash_a2ui, github: "lukegalea/ash_a2ui", only: [:dev, :test]},
      {:ex_doc, "~> 0.38", only: :dev, runtime: false},
      {:sourceror, "~> 1.7", only: [:dev, :test], runtime: false}
    ]
  end
end
