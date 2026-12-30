defmodule AshAcceptance.VerdictTest do
  @moduledoc """
  The verdict lattice, exhaustively: every combination of deterministic
  partitions, judged results and contradictions, against its laws.
  """

  use ExUnit.Case, async: true

  alias AshAcceptance.{Bands, Verdict}

  @ir %{
    "observe" => [
      %{"observations" => [%{"type" => "rows"}, %{"type" => "judged", "name" => "looks_right"}]}
    ]
  }

  defp fact(partition, locale \\ "en"),
    do: %{
      "block" => 0,
      "observation" => 0,
      "partition" => partition,
      "locale" => locale,
      "run" => "r",
      "reason" => "x"
    }

  defp judged(verdict, band),
    do: %{
      "verdict" => verdict,
      "band" => band,
      "observation" => "looks_right",
      "locale" => "en",
      "reason" => "y"
    }

  defp observed(facts, judged, contradictions \\ [], opts \\ []) do
    Verdict.observed(%{
      plan: %{
        "status" => Keyword.get(opts, :status, "reachable"),
        "missing" => Keyword.get(opts, :plan_missing, [])
      },
      ir: @ir,
      facts: facts,
      contradiction_facts: Keyword.get(opts, :contradiction_facts, []),
      judged: judged,
      contradictions: contradictions,
      coverage: %{missing: Keyword.get(opts, :missing, [])}
    })["verdict"]
  end

  @partitions ["in", "out", "unknown"]
  @judged [
    {"supports", "admitted"},
    {"supports", "review"},
    {"contradicts", "admitted"},
    {"contradicts", "review"},
    {"insufficient", "insufficient"}
  ]
  @contradictions [nil, {"none", "none"}, {"contradicts", "review"}, {"contradicts", "admitted"}]

  test "the lattice: not_met over insufficient over review over met, for every combination" do
    for en <- @partitions,
        fr <- @partitions ++ [nil],
        {jv, jb} <- @judged,
        c <- @contradictions,
        missing <- [[], ["no first-attempt run in locale de"]] do
      facts = [fact(en, "en")] ++ if(fr, do: [fact(fr, "fr")], else: [])

      contradictions =
        if c,
          do: [
            %{"verdict" => elem(c, 0), "band" => elem(c, 1), "locale" => "en", "reason" => "z"}
          ],
          else: []

      verdict = observed(facts, [judged(jv, jb)], contradictions, missing: missing)

      out? =
        "out" in [en, fr] or {jv, jb} == {"contradicts", "admitted"} or
          c == {"contradicts", "admitted"}

      unknown? = "unknown" in [en, fr] or jv == "insufficient" or missing != []
      review? = jb == "review" or c == {"contradicts", "review"}

      expected =
        cond do
          out? -> "not_met"
          unknown? -> "insufficient"
          review? -> "review"
          true -> "met"
        end

      assert verdict == expected,
             "#{inspect({en, fr, jv, jb, c, missing})}: #{verdict}, expected #{expected}"

      # The laws, stated on their own.
      if unknown?, do: refute(verdict == "met")
      if review?, do: refute(verdict == "met")
      if out?, do: assert(verdict == "not_met")
    end
  end

  test "insufficient is never met; an observation with no fact is insufficient" do
    assert observed([], [judged("supports", "admitted")]) == "insufficient"
    assert observed([fact("in")], [judged("insufficient", "insufficient")]) == "insufficient"
  end

  test "a partial plan is insufficient, never met" do
    assert observed([fact("in")], [judged("supports", "admitted")], [],
             status: "partial",
             plan_missing: [%{"dimension" => "locale", "value" => "de", "detail" => "x"}]
           ) == "insufficient"
  end

  test "a deterministic contradiction in another run dominates" do
    assert observed([fact("in")], [judged("supports", "admitted")], [],
             contradiction_facts: [
               Map.merge(fact("out", "fr"), %{"journey" => "j", "step" => "s"})
             ]
           ) == "not_met"
  end

  test "unreachable never yields met" do
    for missing <- [[], [%{"dimension" => "persona", "detail" => "no step"}]] do
      assert Verdict.observed(%{plan: %{"status" => "unreachable", "missing" => missing}})[
               "verdict"
             ] ==
               "unreachable"
    end
  end

  test "prose is always review, whatever the model said" do
    for v <- ["supports", "contradicts", "insufficient"] do
      assert Verdict.prose([
               %{
                 "verdict" => v,
                 "band" => "admitted",
                 "locale" => "en",
                 "reason" => "r",
                 "stage0" => ["A000000000001"]
               }
             ])["verdict"] ==
               "review"
    end
  end

  test "prose with no evidence to judge over is insufficient, not review" do
    assert %{"verdict" => "insufficient", "reasons" => ["no evidence" <> _ | _]} =
             Verdict.prose([])

    assert Verdict.prose([
             %{"verdict" => "insufficient", "locale" => "en", "reason" => "r", "stage0" => []}
           ])["verdict"] == "insufficient"
  end

  describe "agent/1" do
    defp agent_fact(n, partition),
      do: %{
        "type" => "t",
        "observation" => n,
        "partition" => partition,
        "run" => "r1",
        "reason" => "x"
      }

    test "out dominates unknown, unknown is never met, and no run is insufficient" do
      assert Verdict.agent(%{
               facts: [agent_fact(0, "in"), agent_fact(1, "in")],
               observations: 2,
               missing: []
             })[
               "verdict"
             ] == "met"

      assert Verdict.agent(%{
               facts: [agent_fact(0, "unknown"), agent_fact(1, "out")],
               observations: 2,
               missing: []
             })[
               "verdict"
             ] == "not_met"

      assert Verdict.agent(%{
               facts: [agent_fact(0, "in"), agent_fact(1, "unknown")],
               observations: 2,
               missing: []
             })[
               "verdict"
             ] == "insufficient"

      assert Verdict.agent(%{
               facts: [],
               observations: 1,
               missing: ["no agent run is evidence for it"]
             })[
               "verdict"
             ] == "insufficient"

      # An observation with no fact at all is never passed over.
      assert %{"verdict" => "insufficient", "reasons" => ["observation 1 has no fact"]} =
               Verdict.agent(%{facts: [agent_fact(0, "in")], observations: 2, missing: []})
    end
  end

  test "an attested criterion needs its attestation" do
    assert Verdict.attested(%{"by" => "qa"})["verdict"] == "attested"
    assert Verdict.attested(nil)["verdict"] == "insufficient"
    assert Verdict.attested(%{})["verdict"] == "insufficient"
  end

  describe "bands" do
    @decisions %{
      "A1" => %{
        answer: "supports",
        probabilities: %{"supports" => 0.999, "contradicts" => 0.0005, "irrelevant" => 0.0005}
      }
    }

    test "with no band table, a supports at 0.999 is review, with no version" do
      assert Bands.band("supports", ["A1"], @decisions, nil) == {:review, nil, nil}
    end

    test "an uncertified table is no table" do
      assert Bands.band("supports", ["A1"], @decisions, %Bands{version: "1", certified_by: ""}) ==
               {:review, nil, nil}
    end

    test "a certified table admits, and the admission carries its version" do
      table = %Bands{version: "bt-1", certified_by: "qa lead", min_confidence: 0.5}

      assert Bands.band("supports", ["A1"], @decisions, table, confidence: 0.9) ==
               {:admitted, "bt-1", nil}

      assert Bands.band("supports", ["A1"], @decisions, table, never_admit: true, confidence: 0.9) ==
               {:review, nil, nil}

      assert Bands.band("supports", [], @decisions, table, confidence: 0.9) == {:review, nil, nil}

      assert Bands.band("insufficient", ["A1"], @decisions, table, confidence: 0.9) ==
               {:insufficient, nil, nil}
    end

    test "stage 3 never admits: it can only hold a verdict back" do
      table = %Bands{version: "bt-1", certified_by: "qa lead", min_confidence: 0.5}

      against = %{
        "A1" => %{
          answer: "contradicts",
          probabilities: %{"supports" => 0.2, "contradicts" => 0.7, "irrelevant" => 0.1}
        }
      }

      assert Bands.band("supports", ["A1"], against, table, confidence: 0.9) ==
               {:review, nil, nil}
    end
  end
end
