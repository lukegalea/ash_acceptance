defmodule AshAcceptance.AgentCompileTest do
  @moduledoc """
  Agent runs in a compiled candidate: which runs are used, agent-run criteria
  beside journey criteria, prose judged over an agent's work, the prose-only
  candidate with no run at all, and certifying a candidate of agent runs.
  """

  use ExUnit.Case, async: true

  import AshAcceptance.Test.Evidence

  alias AshAcceptance.{AgentRun, Candidate, Certification, Compile, Gate, Judge, Review}
  alias AshAcceptance.Test.StubJudge

  @world AshAcceptance.Test.EvidenceWorld

  defp judge(overrides \\ []) do
    {:ok, judge} = Judge.load(StubJudge.config(Keyword.put(overrides, :ledger, pid: self())))
    judge
  end

  defp agent_run(overrides \\ %{}) do
    %{
      "id" => "run-1",
      "agent" => "builder",
      "status" => "completed",
      "tree" => %{"commit" => tree().commit, "id" => tree().id},
      "step_count" => 7,
      "answer" => "Added the export task; the suite passes.",
      "tool_calls" => [
        %{"name" => "edit_file", "ok" => true},
        %{"name" => "run_tests", "ok" => true}
      ],
      "invocations" => [],
      "checks" => [
        %{"id" => "build", "kind" => "compile", "exit" => 0, "counts" => %{"warnings" => 0}},
        %{
          "id" => "suite",
          "kind" => "test",
          "exit" => 0,
          "counts" => %{"tests" => 12, "failures" => 0}
        }
      ],
      "changes" => [%{"path" => "lib/export.ex", "op" => "added"}]
    }
    |> Map.merge(overrides)
    |> AgentRun.new!()
  end

  @builds %{
    "id" => "EXP-1/AC-1",
    "version" => 1,
    "item" => "EXP-1",
    "risk" => "medium",
    "wording" => "The export compiles cleanly, its tests pass, and only lib changes.",
    "observe" => [
      %{"type" => "compile"},
      %{"type" => "test", "min_tests" => 1},
      %{"type" => "footprint", "within" => ["lib/**", "test/**"]},
      %{"type" => "prohibited_effect", "target" => "Deploy.Release.promote"}
    ]
  }

  @prose %{"id" => "EXP-1/AC-2", "version" => 1, "wording" => "The export task is documented."}

  defp compile(runs, opts) do
    Compile.run(
      Keyword.get(opts, :declared, %{}),
      Keyword.get(opts, :journeys, %{}),
      runs,
      Keyword.merge(
        [tree: tree(), judge: judge(), world: @world],
        Keyword.drop(opts, [:declared, :journeys])
      )
    )
  end

  defp by_id(%Candidate{criteria: criteria}), do: Map.new(criteria, &{&1["id"], &1})

  test "an agent-run criterion beside the journey criteria, with its atoms carried and verified" do
    {:ok, c} =
      compile([revoke("en"), revoke("fr")],
        declared: declared(),
        journeys: journeys(),
        attestations: %{"OFF-1/AC-4" => attested_entry()},
        agent: [@builds],
        agent_runs: [agent_run()]
      )

    criteria = by_id(c)
    assert criteria["OFF-1/AC-1"]["verdict"] == "met"
    a = criteria["EXP-1/AC-1"]
    assert a["kind"] == "agent" and a["verdict"] == "met"
    assert a["hash"] =~ ~r/^[0-9a-f]{64}$/
    assert length(a["facts"]) == 4
    assert map_size(a["evidence"]) > 0
    assert Enum.all?(a["evidence"], fn {id, d} -> c.atoms[id]["digest"] == d end)
    assert Candidate.verify(c) == :ok

    assert [%{"kind" => "agent", "run_id" => "run-1", "record_sha256" => sha}] =
             Enum.filter(c.runs, &(&1["kind"] == "agent"))

    assert sha == AgentRun.digest(agent_run())
    assert c.summary["met"] == 3
  end

  test "only finished runs of the tree are used; the rest are excluded with reasons" do
    other_tree =
      agent_run(%{
        "id" => "run-2",
        "tree" => %{"commit" => String.duplicate("c", 40), "id" => tree().id}
      })

    running = agent_run(%{"id" => "run-3", "status" => "running"})
    no_tree = agent_run(%{"id" => "run-4", "tree" => nil})

    {:ok, c} = compile([], agent: [@builds], agent_runs: [other_tree, running, no_tree])

    assert by_id(c)["EXP-1/AC-1"]["verdict"] == "insufficient"
    assert by_id(c)["EXP-1/AC-1"]["reasons"] == ["no agent run is evidence for it"]

    codes = Map.new(c.excluded, &{&1["run_id"], Enum.map(&1["reasons"], fn r -> r["code"] end)})

    assert codes == %{
             "run-2" => ["other_tree"],
             "run-3" => ["unfinished"],
             "run-4" => ["other_tree"]
           }

    assert c.runs == []
  end

  test "a failed check or a change outside the footprint is not_met, and the gate blocks it" do
    broken =
      agent_run(%{
        "checks" => [
          %{"id" => "suite", "kind" => "test", "exit" => 2, "counts" => %{"failures" => 1}}
        ],
        "changes" => [%{"path" => "config/prod.exs", "op" => "modified"}]
      })

    {:ok, c} = compile([], agent: [@builds], agent_runs: [broken])
    a = by_id(c)["EXP-1/AC-1"]
    assert a["verdict"] == "not_met"
    assert Enum.any?(a["reasons"], &(&1 =~ "exited 2"))
    assert Enum.any?(a["reasons"], &(&1 =~ "config/prod.exs"))
    assert {:blocked, [%{"id" => "EXP-1/AC-1", "verdict" => "not_met"}]} = Gate.check(c)
  end

  test "agent-run criteria are checked before anything is compiled" do
    assert {:error, msg} = compile([], agent: [%{@builds | "observe" => [%{"type" => "nope"}]}])
    assert msg =~ "not an agent-run observation"
    assert {:error, msg} = compile([], agent: [@builds, @builds])
    assert msg =~ "share an id"

    assert {:error, msg} =
             compile([], agent: [@builds], prose: [%{@prose | "id" => "EXP-1/AC-1"}])

    assert msg =~ "reuse"

    assert {:error, msg} = compile([], agent: [@builds], agent_runs: [agent_run(), agent_run()])
    assert msg =~ "share an id"
  end

  test "Compile.run/4 rules on a criterion whose only evidence is an agent run" do
    # `Compile.run/4` itself, with no journey declared and `runs` literally [].
    assert {:ok, c} =
             Compile.run(%{}, %{}, [],
               tree: tree(),
               agent: [@builds],
               agent_runs: [agent_run()]
             )

    assert [%{"id" => "EXP-1/AC-1", "kind" => "agent", "verdict" => "met"}] = c.criteria
    assert [%{"kind" => "agent", "run_id" => "run-1"}] = c.runs
  end

  describe "the prose-only candidate" do
    test "with runs: [], every criterion that needs run evidence is insufficient, never met" do
      assert {:ok, c} =
               Compile.run(declared(), journeys(), [],
                 tree: tree(),
                 judge: judge(),
                 world: @world,
                 prose: [@prose],
                 agent: [@builds]
               )

      verdicts = Map.new(c.criteria, &{&1["id"], &1["verdict"]})

      assert Map.keys(verdicts) |> Enum.sort() ==
               Enum.sort(Map.keys(declared()) ++ ["EXP-1/AC-1", "EXP-1/AC-2"])

      assert Enum.uniq(Map.values(verdicts)) == ["insufficient"]
      assert c.runs == [] and c.atoms == %{}
      assert Review.items(c) == []
      assert {:blocked, _} = Gate.check(c)
    end

    test "no run at all: each prose criterion is insufficient, with nothing to review" do
      {:ok, c} = compile([], prose: [@prose])

      p = by_id(c)["EXP-1/AC-2"]
      assert p["kind"] == "prose"
      assert p["verdict"] == "insufficient"
      assert hd(p["reasons"]) =~ "no evidence"
      assert c.runs == [] and c.atoms == %{}
      assert Candidate.verify(c) == :ok
      assert Review.items(c) == []

      # Unknown never passes: it blocks, until a written waiver or evidence.
      assert {:blocked, [%{"verdict" => "insufficient"}]} = Gate.check(c)

      assert {:ok, %{"certifiable" => true}} =
               Gate.check(c, %{
                 "EXP-1/AC-2" => %{"by" => "qa", "reason" => "delivered before evidence"}
               })

      # A person's decisions cannot lift it: there is nothing they were shown.
      assert [%{"verdict" => "insufficient"}] = Review.effective(c, [])
    end

    test "named locales with no evidence are insufficient too" do
      {:ok, c} = compile([], prose: [Map.put(@prose, "locales", ["en", "fr"])])
      p = by_id(c)["EXP-1/AC-2"]
      assert p["verdict"] == "insufficient"
      assert length(p["judged"]) == 2
      assert Review.items(c) == []
    end

    test "prose is judged over an agent's work, and stays review" do
      {:ok, c} = compile([], prose: [@prose], agent_runs: [agent_run()])
      p = by_id(c)["EXP-1/AC-2"]
      assert p["verdict"] == "review"
      assert [%{"locale" => "und", "stage0" => stage0}] = p["judged"]
      assert stage0 != []
      assert Candidate.verify(c) == :ok
      assert [%{"kind" => "prose"}] = Review.items(c)
    end
  end

  test "a candidate of agent runs certifies, and its statement names each run's record" do
    {:ok, candidate} = compile([], agent: [@builds], agent_runs: [agent_run()])
    c = Review.json(candidate)
    assert {:ok, %{"certifiable" => true}} = Gate.check(c)

    cert = %{
      candidate: c,
      decisions: [],
      waivers: [],
      signatures: [],
      author: "author-1",
      statement: nil,
      revoked: nil,
      expires_at: ~U[2027-01-03 00:00:00Z]
    }

    sign = fn cert, by ->
      {:ok, sig} =
        Certification.check_signature(cert.candidate, by,
          qa?: true,
          author: cert.author,
          decisions: [],
          waivers: [],
          signatures: cert.signatures
        )

      %{cert | signatures: cert.signatures ++ [Map.put(sig, "at", "2026-12-03T10:00:00Z")]}
    end

    cert = cert |> sign.("qa-1") |> sign.("qa-2")

    {:ok, statement} =
      Certification.statement(cert,
        verifier: "https://example.test/acceptance",
        resource_uri: "git+https://example.test/app",
        time: ~U[2026-12-03 11:00:00Z]
      )

    uri = "ash_acceptance:agent_run/builder/run-1"
    assert Jason.encode!(statement) =~ uri
    cert = %{cert | statement: statement}

    assert :ok =
             Certification.verify_statement(statement, cert,
               manifests: %{uri => AgentRun.digest(agent_run())}
             )

    assert {:error, [reason]} =
             Certification.verify_statement(statement, cert,
               manifests: %{uri => String.duplicate("0", 64)}
             )

    assert reason =~ uri
  end
end
