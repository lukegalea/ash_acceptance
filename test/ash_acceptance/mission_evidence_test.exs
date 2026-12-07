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
  @squash String.duplicate("d", 40)
  @other_tree String.duplicate("c", 40)
  @tree_id String.duplicate("b", 40)
  @at ~U[2026-12-04 10:00:00Z]

  defp ci(overrides \\ %{}) do
    Map.merge(
      %{
        "run_id" => 9001,
        "job" => "test",
        "job_id" => 77,
        "conclusion" => "success",
        "attempt" => 1,
        "tree" => @tree_id
      },
      overrides
    )
  end

  defp attested(overrides \\ %{}) do
    Map.merge(
      %{
        "id" => "suite",
        "kind" => "test",
        "exit" => 0,
        "counts" => %{"tests" => 12, "failures" => 0},
        "ci" => ci(),
        "environment" => "operated"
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
    test "a check whose CI job tested the run's tree on its first attempt is attested" do
      r = run([attested()])

      assert {:attested,
              %{
                "ci" => %{"run_id" => 9001, "job" => "test", "conclusion" => "success"},
                "tree" => @tree_id,
                "environment" => "operated"
              }} = Attestation.of(r, hd(r.checks))
    end

    test "a check the host ran on its own is recorded, but not attested" do
      r = run([%{"id" => "suite", "kind" => "test", "exit" => 0}])
      assert {:unattested, reasons} = Attestation.of(r, hd(r.checks))
      assert "no CI job is recorded" in reasons
      assert "no environment is recorded" in reasons
    end

    test "a CI job of another tree says nothing about the run's code" do
      r = run([attested(%{"ci" => ci(%{"tree" => @other_tree})})])
      assert {:unattested, [reason]} = Attestation.of(r, hd(r.checks))
      assert reason =~ "not the run's tree"
    end

    test "trees, not commits: a squash commit with the same tree is still the run's code" do
      r = run([attested()], %{"tree" => %{"commit" => @squash, "id" => @tree_id}})
      assert Attestation.attested?(r, hd(r.checks))
    end

    test "a run that recorded no tree has nothing to match its checks against" do
      r = run([attested()], %{"tree" => nil})
      assert {:unattested, [reason]} = Attestation.of(r, hd(r.checks))
      assert reason =~ "recorded no source tree"
    end

    test "a job that passed on a retry is not an attestation (CiJob's first-attempt rule)" do
      r = run([attested(%{"ci" => ci(%{"attempt" => 2})})])
      assert {:unattested, [reason]} = Attestation.of(r, hd(r.checks))
      assert reason =~ "attempt 2"
    end

    test "a CI conclusion that disagrees with the check's exit is not an attestation" do
      r = run([attested(%{"exit" => 1})])
      assert {:unattested, [reason]} = Attestation.of(r, hd(r.checks))
      assert reason =~ "concluded success"

      passing = run([attested(%{"ci" => ci(%{"conclusion" => "failure"})})])
      assert {:unattested, [reason]} = Attestation.of(passing, hd(passing.checks))
      assert reason =~ "concluded failure"

      # A failing check whose job failed on its first attempt is attested: it is
      # evidence of a failure.
      failed = run([attested(%{"exit" => 1, "ci" => ci(%{"conclusion" => "failure"})})])
      assert Attestation.attested?(failed, hd(failed.checks))
    end

    test "the environment is a class from the journeys vocabulary, not free text" do
      assert Attestation.environments() == ["test", "staging", "operated"]

      assert {:error, ["a check's environment must be one of test, staging, operated"]} =
               AgentRun.new(%{
                 "id" => "r",
                 "agent" => "a",
                 "status" => "completed",
                 "checks" => [attested(%{"environment" => "eval"})]
               })
    end

    test "a malformed attestation field is a problem of the record" do
      assert {:error, problems} =
               AgentRun.new(%{
                 "id" => "r",
                 "agent" => "a",
                 "status" => "completed",
                 "checks" => [
                   attested(%{
                     "ci" => ci(%{"tree" => "abc", "attempt" => 0}),
                     "environment" => "production"
                   })
                 ]
               })

      assert "a check's ci: its CI job's attempt must be a positive integer" in problems
      assert "a check's ci: its CI job's tree must be a full git tree SHA" in problems
      assert "a check's environment must be one of test, staging, operated" in problems
    end

    test "a configured job attests a check of its kind" do
      r = run([attested()])

      assert {:attested, %{"ci" => %{"job" => "test"}}} =
               Attestation.of(r, hd(r.checks), ci_jobs: %{"test" => "test"})
    end

    test "another job's success does not attest the kind, and the reason says so" do
      r = run([attested(%{"ci" => ci(%{"job" => "docs-lint"})})])

      assert {:unattested, [reason]} =
               Attestation.of(r, hd(r.checks), ci_jobs: %{"test" => "test"})

      assert reason ==
               ~s|its CI job "docs-lint" is not one of the configured jobs for a test check ("test")|

      # of/2 is the trust boundary, unchanged: it still attests the job.
      assert Attestation.attested?(r, hd(r.checks))
    end

    test "a kind with no configured job is not attested at all" do
      r = run([attested(%{"kind" => "compile"})])

      assert {:unattested, [reason]} =
               Attestation.of(r, hd(r.checks), ci_jobs: %{"test" => "test"})

      assert reason == "no configured CI job may attest a compile check"
      assert Attestation.attested?(r, hd(r.checks))
    end

    test "a list-valued entry accepts any of its names and no other" do
      r = run([attested(%{"ci" => ci(%{"job" => "unit"})})])

      assert {:attested, _} =
               Attestation.of(r, hd(r.checks), ci_jobs: %{"test" => ["test", "unit"]})

      assert {:unattested, [reason]} =
               Attestation.of(r, hd(r.checks), ci_jobs: %{"test" => ["test", "integration"]})

      assert reason =~
               ~s|is not one of the configured jobs for a test check ("test", "integration")|
    end

    test "the \"*\" entry binds the kinds the map does not name" do
      r = run([attested(%{"kind" => "probe", "ci" => ci(%{"job" => "ci"})})])

      assert {:attested, _} =
               Attestation.of(r, hd(r.checks), ci_jobs: %{"*" => "ci"})

      assert {:unattested, [reason]} =
               Attestation.of(r, hd(r.checks), ci_jobs: %{"*" => "ci", "probe" => "probe"})

      assert reason =~ ~s|is not one of the configured jobs for a probe check ("probe")|
    end

    test "an unusable ci_jobs map fails closed instead of unbinding" do
      r = run([attested()])

      assert {:unattested, [reason]} =
               Attestation.of(r, hd(r.checks), ci_jobs: "test")

      assert reason == "the configured CI jobs are not a map of check kinds to job names"
    end

    test "the check's atom says how it is attested" do
      atom = Atoms.of(run([attested()]))["check.suite"]

      assert atom.text =~
               ~s|attested: CI job "test" (job 77 of CI run 9001) success on tree bbbbbbbbbbbb, environment operated|

      bare = Atoms.of(run([%{"id" => "suite", "kind" => "test", "exit" => 0}]))["check.suite"]
      assert bare.text =~ "not attested: no CI job is recorded"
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

  defp producer(entries, ci_jobs \\ %{"test" => "test", "compile" => "compile"}) do
    name = Module.concat(__MODULE__, "P#{System.unique_integer([:positive])}")

    Module.create(
      name,
      quote do
        use AshAcceptance.MissionEvidence,
          mission: "release-notes",
          controls: ["CC8.1", "CC7.1"],
          runs:
            {AshAcceptance.MissionEvidenceTest.Runs, :decided, [unquote(Macro.escape(entries))]},
          ci_jobs: unquote(Macro.escape(ci_jobs))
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
      assert p.scope?("mission:release-notes@operated", [])
      refute p.scope?("mission:release-notes@", [])
      refute p.scope?("mission:other@operated", [])
    end

    test "a met run with attested checks passes; a not_met one fails; one scope per environment" do
      later = DateTime.add(@at, 60)

      p =
        producer(
          {:ok,
           [
             entry("r1", "met", [attested()]),
             entry(
               "r2",
               "not_met",
               [attested(%{"exit" => 1, "ci" => ci(%{"conclusion" => "failure"})})],
               at: later
             ),
             entry("r3", "met", [attested(%{"environment" => "staging"})])
           ]}
        )

      assert {:ok, [operated, staging]} = p.collect(org: "o")
      assert_received {:asked, "release-notes", [org: "o"]}

      assert operated.scope == "mission:release-notes@operated"
      assert operated.collected_at == later
      assert [%{id: "r1", status: :pass}, %{id: "r2", status: :fail}] = operated.checks
      assert hd(operated.checks).criteria == ["CC8.1", "CC7.1"]
      assert hd(operated.checks).resource == "tree:" <> @tree_id
      assert operated.source["trees"] == [@tree_id]

      assert staging.scope == "mission:release-notes@staging"
      assert [%{id: "r3", status: :pass}] = staging.checks
    end

    test "collected_at is the latest decided_at, across a month boundary" do
      # Term order compares :day before :year, so 31 January sorts after 1 February.
      january = ~U[2026-01-31 23:00:00.000000Z]
      february = ~U[2026-02-01 00:00:00.000000Z]

      p =
        producer(
          {:ok,
           [
             entry("r1", "met", [attested()], at: january),
             entry("r2", "met", [attested()], at: february)
           ]}
        )

      assert {:ok, [operated]} = p.collect(org: "o")
      assert operated.collected_at == february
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

    test "a run is not counted when its check's job is not bound to its kind" do
      docs = entry("docs", "met", [attested(%{"ci" => ci(%{"job" => "docs-lint"})})])

      assert producer({:ok, [docs]}, %{"test" => "test"}).collect([]) == {:ok, []}

      assert {:ok, [operated]} =
               producer({:ok, [docs]}, %{"test" => "docs-lint"}).collect([])

      assert [%{id: "docs", status: :pass}] = operated.checks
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

    test "use requires :ci_jobs and refuses an unusable map or name" do
      base = [mission: "m", controls: ["X"], runs: {M, :f, []}]

      assert_raise ArgumentError, ~r/:ci_jobs/, fn -> MissionEvidence.options!(base) end

      for bad <- [
            %{},
            %{"test" => ""},
            %{"test" => []},
            %{"test" => ["", "test"]},
            %{"test" => :test},
            %{"" => "test"},
            "test",
            []
          ] do
        assert_raise ArgumentError, ~r/:ci_jobs/, fn ->
          MissionEvidence.options!(base ++ [ci_jobs: bad])
        end
      end

      assert %{ci_jobs: %{"test" => ["test", "unit"], "*" => "ci"}} =
               MissionEvidence.options!(
                 base ++ [ci_jobs: %{"test" => ["test", "unit"], "*" => "ci"}]
               )
    end

    test "a module using MissionEvidence without :ci_jobs does not compile" do
      name = Module.concat(__MODULE__, "NoJobs#{System.unique_integer([:positive])}")

      assert_raise ArgumentError, ~r/:ci_jobs/, fn ->
        Module.create(
          name,
          quote do
            use AshAcceptance.MissionEvidence,
              mission: "m",
              controls: ["X"],
              runs: {AshAcceptance.MissionEvidenceTest.Runs, :decided, []}
          end,
          Macro.Env.location(__ENV__)
        )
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
