defmodule AshAcceptance.MissionEvidenceTest do
  @moduledoc """
  Attested checks and a mission's runs as compliance evidence: when a check is
  attested to a release, the `attested` option of the code observations, and the
  producer `use AshAcceptance.MissionEvidence` declares (which runs count, how,
  in which scope) with the `mission:` reference scheme that names it.
  """

  use ExUnit.Case, async: true

  alias AshAcceptance.AgentRun
  alias AshAcceptance.AgentRun.{Atoms, Attestation, Observe}
  alias AshAcceptance.MissionEvidence

  @commit String.duplicate("a", 40)
  @other String.duplicate("c", 40)
  @tree_id String.duplicate("b", 40)
  @at ~U[2026-12-04 10:00:00Z]

  defp attested(overrides \\ %{}) do
    Map.merge(
      %{
        "id" => "suite",
        "kind" => "test",
        "exit" => 0,
        "counts" => %{"tests" => 12, "failures" => 0},
        "commit_sha" => @commit,
        "ci_run_id" => "9001",
        "ci_result" => "pass",
        "environment" => "production"
      },
      overrides
    )
  end

  defp run(checks, overrides \\ %{}) do
    %{
      "id" => "run-1",
      "agent" => "writer",
      "status" => "completed",
      "tree" => %{"commit" => @commit, "id" => @tree_id},
      "checks" => checks
    }
    |> Map.merge(overrides)
    |> AgentRun.new!()
  end

  describe "attestation" do
    test "a check with its commit, CI run and result, and environment is attested" do
      r = run([attested()])

      assert {:attested,
              %{
                "commit_sha" => @commit,
                "ci_run_id" => "9001",
                "ci_result" => "pass",
                "environment" => "production"
              }} = Attestation.of(r, hd(r.checks))
    end

    test "a check the host ran on its own is recorded, but not attested" do
      r = run([%{"id" => "suite", "kind" => "test", "exit" => 0}])
      assert {:unattested, reasons} = Attestation.of(r, hd(r.checks))
      assert "no commit is recorded" in reasons
      assert "no CI run is recorded" in reasons
      assert "no CI result is recorded" in reasons
      assert "no environment is recorded" in reasons
    end

    test "a check of another commit says nothing about the run's code" do
      r = run([attested(%{"commit_sha" => @other})])
      assert {:unattested, [reason]} = Attestation.of(r, hd(r.checks))
      assert reason =~ "not the run's commit"
    end

    test "a CI result that disagrees with the check's exit is not an attestation" do
      r = run([attested(%{"exit" => 1})])
      assert {:unattested, [reason]} = Attestation.of(r, hd(r.checks))
      assert reason =~ "disagrees"

      # A failing check attested as failing is attested: it is evidence of a failure.
      failed = run([attested(%{"exit" => 1, "ci_result" => "fail"})])
      assert Attestation.attested?(failed, hd(failed.checks))
    end

    test "an integer CI run id is read as text" do
      r = run([attested(%{"ci_run_id" => 42})])
      assert {:attested, %{"ci_run_id" => "42"}} = Attestation.of(r, hd(r.checks))
    end

    test "a malformed attestation field is a problem of the record" do
      assert {:error, problems} =
               AgentRun.new(%{
                 "id" => "r",
                 "agent" => "a",
                 "status" => "completed",
                 "checks" => [attested(%{"commit_sha" => "abc", "ci_result" => "green"})]
               })

      assert "a check's commit_sha must be a full SHA" in problems
      assert "a check's ci_result must be pass or fail" in problems
    end

    test "the check's atom says how it is attested" do
      atom = Atoms.of(run([attested()]))["check.suite"]

      assert atom.text =~
               "attested: commit aaaaaaaaaaaa, CI run 9001 pass, environment production"

      bare = Atoms.of(run([%{"id" => "suite", "kind" => "test", "exit" => 0}]))["check.suite"]
      assert bare.text =~ "not attested: no commit is recorded"
    end
  end

  describe "the attested option" do
    defp part(observation, run),
      do: Observe.evaluate("T-1/AC-1", 0, observation, run).partition

    test "an unattested check that held reads unknown when attestation is asked" do
      local = run([%{"id" => "suite", "kind" => "test", "exit" => 0}])
      assert part(%{type: "test"}, local) == :in
      assert part(%{type: "test", attested: true}, local) == :unknown
      assert part(%{type: "test", attested: true}, run([attested()])) == :in
    end

    test "a failing check is out, attested or not" do
      failing = run([%{"id" => "suite", "kind" => "test", "exit" => 1}])
      assert part(%{type: "test", attested: true}, failing) == :out
    end

    test "attested must be a boolean" do
      assert Observe.problems(%{"type" => "test", "attested" => "yes"}) == [
               "attested must be true or false"
             ]

      assert Observe.problems(%{"type" => "compile", "attested" => true}) == []
    end
  end

  defmodule Runs do
    @moduledoc false
    def decided(entries, mission, config) do
      send(self(), {:asked, mission, config})
      entries
    end
  end

  defp producer(entries) do
    name = Module.concat(__MODULE__, "P#{System.unique_integer([:positive])}")

    Module.create(
      name,
      quote do
        use AshAcceptance.MissionEvidence,
          mission: "release-notes",
          controls: ["CC8.1", "CC7.1"],
          runs:
            {AshAcceptance.MissionEvidenceTest.Runs, :decided, [unquote(Macro.escape(entries))]}
      end,
      Macro.Env.location(__ENV__)
    )

    name
  end

  defp entry(id, verdict, checks, opts \\ []) do
    %{
      run: run(checks, %{"id" => id}),
      verdict: verdict,
      decided_at: Keyword.get(opts, :at, @at)
    }
  end

  describe "the producer" do
    test "names itself mission:<mission> and declares its controls" do
      p = producer({:ok, []})
      assert p.producer() == "mission:release-notes"
      assert p.evidence_controls() == ["CC8.1", "CC7.1"]
      assert p.scope?("mission:release-notes@production", [])
      refute p.scope?("mission:release-notes@", [])
      refute p.scope?("mission:other@production", [])
    end

    test "a met run with attested checks passes; a not_met one fails; one scope per environment" do
      later = DateTime.add(@at, 60)

      p =
        producer(
          {:ok,
           [
             entry("r1", "met", [attested()]),
             entry("r2", "not_met", [attested(%{"exit" => 1, "ci_result" => "fail"})], at: later),
             entry("r3", "met", [attested(%{"environment" => "staging"})])
           ]}
        )

      assert {:ok, [production, staging]} = p.collect(org: "o")
      assert_received {:asked, "release-notes", [org: "o"]}

      assert production.scope == "mission:release-notes@production"
      assert production.collected_at == later
      assert [%{id: "r1", status: :pass}, %{id: "r2", status: :fail}] = production.checks
      assert hd(production.checks).criteria == ["CC8.1", "CC7.1"]
      assert hd(production.checks).resource == "commit:" <> @commit
      assert production.source["commits"] == [@commit]

      assert staging.scope == "mission:release-notes@staging"
      assert [%{id: "r3", status: :pass}] = staging.checks
    end

    test "a run that is not attested, or that a person has not decided, is left out" do
      p =
        producer(
          {:ok,
           [
             entry("local", "met", [%{"id" => "suite", "kind" => "test", "exit" => 0}]),
             entry("no-checks", "met", []),
             entry("partly", "met", [
               attested(),
               %{"id" => "build", "kind" => "compile", "exit" => 0}
             ]),
             entry("two-envs", "met", [
               attested(),
               attested(%{"id" => "build", "kind" => "compile", "environment" => "staging"})
             ]),
             entry("undecided", "insufficient", [attested()]),
             entry("review", "review", [attested()])
           ]}
        )

      assert p.collect([]) == {:ok, []}
    end

    test "fails closed on a malformed entry, a run listed twice, or a source that fails" do
      assert {:error, {:malformed_entry, %{verdict: "met"}}} =
               producer({:ok, [%{verdict: "met"}]}).collect([])

      dup = entry("r1", "met", [attested()])
      assert {:error, {:duplicate_run, "r1"}} = producer({:ok, [dup, dup]}).collect([])
      assert {:error, {:runs_failed, :db_down}} = producer({:error, :db_down}).collect([])
      assert {:error, {:runs_failed, {:unexpected, :nope}}} = producer(:nope).collect([])
    end

    test "use refuses missing options" do
      assert_raise ArgumentError, ~r/:mission/, fn ->
        MissionEvidence.options!(controls: ["X"], runs: {M, :f, []})
      end

      assert_raise ArgumentError, ~r/:controls/, fn ->
        MissionEvidence.options!(mission: "m", controls: [], runs: {M, :f, []})
      end

      assert_raise ArgumentError, ~r/:runs/, fn ->
        MissionEvidence.options!(mission: "m", controls: ["X"])
      end
    end
  end

  describe "the mission: scheme" do
    test "resolves a mission with a producer, and proves only its declared controls" do
      p = producer({:ok, []})
      scheme = Module.concat(__MODULE__, "Scheme#{System.unique_integer([:positive])}")

      Module.create(
        scheme,
        quote(do: use(AshAcceptance.MissionEvidence.Scheme, producers: [unquote(p)])),
        Macro.Env.location(__ENV__)
      )

      assert scheme.resolve("release-notes", ".") == :ok

      assert {:error, "no evidence producer is declared for mission other"} =
               scheme.resolve("other", ".")

      assert scheme.proves_producer("release-notes", "CC8.1") == :ok

      assert {:error, "mission release-notes does not declare that it records evidence for A1.2"} =
               scheme.proves_producer("release-notes", "A1.2")
    end
  end
end
