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
        "Write acceptance criteria for an Ash application in the words its user journeys use, and see which the recorded runs meet. People review and sign the result.",
      package: [
        licenses: ["MIT"],
        files: ~w(lib mix.exs README.md CHANGELOG.md usage-rules.md LICENSE)
      ],
      docs: [
        main: "readme",
        extras: [
          "README.md",
          "documentation/topics/criteria.md",
          "documentation/topics/evidence-and-verdicts.md",
          "documentation/topics/judge.md",
          "documentation/topics/certifying.md",
          "CHANGELOG.md"
        ]
      ]
    ]
  end

  def application do
    [extra_applications: [:logger, :crypto]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp deps do
    [
      # Test-only: the static checks behind test/serial_files_guard_test.exs.
      {:scoped_env, github: "lukegalea/scoped_env", tag: "v0.2.0", only: :test, runtime: false},
      # Pinned: a git dependency with no ref resolves to whatever its head is when a host
      # fetches it, not what this package was tested against.
      {:ash_journeys,
       github: "lukegalea/ash_journeys", ref: "1554c7e9df32fef5c69bc28b09669fdc03d26286"},
      {:spark, "~> 2.7"},
      # Optional. The evidence compiler's deterministic facts are ash_rules facts
      # (in, out or unknown); with ash_rules present, `AshAcceptance.Rules`
      # partitions them with ash_rules' own set evaluator.
      {:ash_rules, github: "lukegalea/ash_rules", optional: true},
      # Optional. The HTTP client of the model adapters (`AshAcceptance.Adapters.*`),
      # compiled only when it is present. The package itself calls no model.
      {:req, "~> 0.5", optional: true},
      # Tests declare A2UI surfaces, so the vocabulary checks read real manifests
      # (listed for :dev too, so the formatter can import its DSL).
      {:ash_a2ui, github: "lukegalea/ash_a2ui", only: [:dev, :test]},
      # Optional. Ceremony packets render a read-back-verified PDF when the host installs ash_paper.
      {:ash_paper,
       github: "lukegalea/ash_paper",
       ref: "aceece6fbad97ef1e24593efd763b8696e71ee59",
       optional: true},
      {:ex_doc, "~> 0.38", only: :dev, runtime: false},
      {:sourceror, "~> 1.7", only: [:dev, :test], runtime: false}
    ]
  end
end
