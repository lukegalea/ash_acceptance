defmodule AshAcceptance.AgentRunJudgedTest do
  @moduledoc """
  A judged criterion over agent runs (`AshAcceptance.AgentRun.Judged`): what a
  done-condition asks when a criterion has no deterministic observation. The
  judge is the stub cascade, so nothing reaches a model.
  """

  use ExUnit.Case, async: true

  alias AshAcceptance.{AgentRun, Bands, Judge}
  alias AshAcceptance.AgentRun.{Atoms, Judged}
  alias AshAcceptance.Test.StubJudge

  @criterion %{
    "id" => "EXP-1/AC-2",
    "version" => 1,
    "wording" => "The final answer explains the export change and how it was verified."
  }

  defp judge(overrides \\ []) do
    {:ok, judge} = Judge.load(StubJudge.config(Keyword.put(overrides, :ledger, pid: self())))
    judge
  end

  defp certified,
    do: [settings: [band_table: %Bands{version: "bt-1", certified_by: "qa lead", family: "stub"}]]

  defp run(overrides \\ %{}) do
    %{
      "id" => "run-1",
      "agent" => "builder",
      "status" => "completed",
      "answer" => "Added the export change and verified it: the export suite passes.",
      "tool_calls" => [%{"name" => "edit_file", "ok" => true}],
      "changes" => [%{"path" => "lib/export.ex", "op" => "added"}]
    }
    |> Map.merge(overrides)
    |> AgentRun.new!()
  end

  test "with no certified band, the model's answer waits for a person" do
    assert {:ok, entry} = Judged.verdict(judge(), @criterion, [run()])

    assert %{"id" => "EXP-1/AC-2", "kind" => "judged", "verdict" => "review"} = entry
    assert [cited] = entry["cited"]
    assert cited in Map.values(Map.new(Atoms.of(run()), fn {k, a} -> {k, a.id} end))
    assert [%{"band" => "review", "model_verdict" => "supports"}] = entry["judged"]
  end

  test "a certified band admits supports as met, with the cited atom" do
    assert {:ok, %{"verdict" => "met", "cited" => [_]}} =
             Judged.verdict(judge(certified()), @criterion, [run()])
  end

  test "a certified band admits contradicts as not_met" do
    contradicts = fn %{"shortlist" => [first | _]} ->
      %{verdict: "contradicts", reason: "the answer does not say how", cited_ids: [first.id]}
    end

    # Stage 3 must agree: a cited atom stage 3 called `supports` blocks admission.
    overrides =
      certified() ++
        [verdicter: [verdict: contradicts], decider: [decide: fn _ -> {"contradicts", 0.9} end]]

    assert {:ok, %{"verdict" => "not_met", "reasons" => [reason]}} =
             Judged.verdict(
               judge(overrides),
               @criterion,
               [run()]
             )

    assert reason =~ "the answer does not say how"
  end

  test "a citation outside the shortlist never passes" do
    outside = fn _request -> %{verdict: "supports", reason: "trust me", cited_ids: ["nope"]} end

    assert {:ok, %{"verdict" => "insufficient"}} =
             Judged.verdict(judge(certified() ++ [verdicter: [verdict: outside]]), @criterion, [
               run()
             ])
  end

  test "no run, or no atom of the asked kinds, is insufficient and calls no model" do
    judge = judge(all: [fail: {:embed, {:unavailable, "must not be called"}}])

    assert {:ok, %{"verdict" => "insufficient", "judged" => []}} =
             Judged.verdict(judge, @criterion, [])

    assert {:ok, %{"verdict" => "insufficient"}} =
             Judged.verdict(judge, Map.put(@criterion, "kinds", ["record"]), [run()])
  end

  test "kinds narrows the atoms the cascade sees" do
    assert {:ok, %{"judged" => [%{"stage0" => stage0}]}} =
             Judged.verdict(judge(), Map.put(@criterion, "kinds", ["answer"]), [run()])

    assert stage0 == [Atoms.id(run(), "answer")]
  end

  test "an invalid criterion is insufficient with its problems" do
    assert {:ok, %{"verdict" => "insufficient", "reasons" => reasons}} =
             Judged.verdict(judge(), %{"id" => "X"}, [run()])

    assert "a judged criterion needs its wording" in reasons
  end

  test "a failing component stops the judge instead of answering" do
    judge = judge(verdicter: [fail: {:verdict, {:unavailable, "down"}}])

    assert {:error, %Judge.Stop{}} = Judged.verdict(judge, @criterion, [run()])
  end
end
