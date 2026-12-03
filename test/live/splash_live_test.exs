defmodule AshAcceptance.Live.SplashTest do
  @moduledoc """
  A live smoke test of the Splash adapter, run by hand, never in CI:

      S1_GEN_BASE_URL=... S1_GEN_MODEL=... mix test --only live test/live

  It sends this package's own fixture text (a people list) to the endpoint the
  environment names: run it only against an endpoint that may receive that
  host's data. It checks the wire, not the model's judgement.
  """

  use ExUnit.Case, async: false

  alias AshAcceptance.Adapters.Splash
  alias AshAcceptance.Cascade.Prompts

  @moduletag :live
  @moduletag timeout: 600_000

  setup do
    for var <- ["S1_GEN_BASE_URL", "S1_GEN_MODEL"] do
      if System.get_env(var) in [nil, ""], do: flunk("#{var} is not set")
    end

    {:ok, conf} =
      Splash.configure(
        base_url_env: "S1_GEN_BASE_URL",
        model_env: "S1_GEN_MODEL",
        timeout_ms: 300_000
      )

    %{conf: conf}
  end

  test "identity, a decision and a verdict", %{conf: conf} do
    assert {:ok, %{"model" => model, "runtime" => "splash"}} = Splash.identity(conf)
    assert is_binary(model)

    claim = "The people list's heading reads Personnes."

    atoms = [
      %{id: "A1", text: ~s(- heading "Personnes" [level=1])},
      %{id: "A2", text: ~s(- button "Enregistrer")}
    ]

    assert {:ok, [d1, d2]} = Splash.decide(conf, Prompts.decision(claim), atoms)

    for d <- [d1, d2] do
      assert d.answer in ~w(supports contradicts irrelevant)
      assert_in_delta Enum.sum(Map.values(d.probabilities)), 1.0, 0.01
    end

    shortlist = Enum.map(atoms, &Map.merge(&1, %{kind: "text", image: nil}))
    assert {:ok, v} = Splash.verdict(conf, Prompts.verdict(claim, shortlist))
    assert v.verdict in ~w(supports contradicts insufficient)
    assert Enum.all?(v.cited_ids, &(&1 in ["A1", "A2"]))

    IO.puts(
      "\nlive splash: #{model}; decisions #{d1.answer}/#{d2.answer}; verdict #{v.verdict} citing #{inspect(v.cited_ids)}"
    )
  end
end
