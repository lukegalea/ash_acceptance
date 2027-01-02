defmodule AshAcceptance.AgentRunTest do
  @moduledoc """
  Agent runs as evidence: the record, the rows it is read from, every
  deterministic observation kind (in, out and unknown), the pure verdict a
  done-condition calls, and agent runs in a compiled candidate.
  """

  use ExUnit.Case, async: true

  alias AshAcceptance.AgentRun
  alias AshAcceptance.AgentRun.{Atoms, Criterion, Observe, Records}

  @commit String.duplicate("a", 40)
  @tree_id String.duplicate("b", 40)

  defp run(overrides \\ %{}) do
    %{
      "id" => "run-1",
      "agent" => "triage",
      "version" => "v3",
      "status" => "completed",
      "tree" => %{"commit" => @commit, "id" => @tree_id},
      "step_count" => 4,
      "budget_exhausted" => false,
      "answer" => %{"queue" => "billing", "note" => "Routed per [[KB-7]]"},
      "tool_calls" => [
        %{"name" => "read_ticket", "target" => "Tickets.Ticket.read", "ok" => true},
        %{
          "name" => "route_ticket",
          "target" => "Tickets.Ticket.route",
          "args" => %{"queue" => "billing", "priority" => 2},
          "ok" => true,
          "surface" => true,
          "proposal" => "route"
        }
      ],
      "invocations" => [
        %{
          "target" => "Tickets.Ticket.route",
          "args" => %{"queue" => "billing", "priority" => 2},
          "approval_mode" => "confirm",
          "status" => "succeeded"
        }
      ],
      "records" => [%{"resource" => "Tickets.Ticket", "id" => "t-9", "action" => "route"}],
      "refs" => ["KB-7", "KB-8"],
      "checks" => [
        %{
          "id" => "build",
          "kind" => "compile",
          "command" => "mix compile --warnings-as-errors",
          "exit" => 0,
          "counts" => %{"warnings" => 0}
        },
        %{
          "id" => "suite",
          "kind" => "test",
          "command" => "mix test",
          "exit" => 0,
          "counts" => %{"tests" => 40, "failures" => 0}
        },
        %{
          "id" => "health",
          "kind" => "probe",
          "command" => "curl /health",
          "exit" => 0,
          "output" => "ok ready"
        }
      ],
      "changes" => [
        %{"path" => "lib/tickets/route.ex", "op" => "modified"},
        %{"path" => "test/route_test.exs", "op" => "added"}
      ]
    }
    |> Map.merge(overrides)
    |> AgentRun.new!()
  end

  defp fact(observation, run \\ run()), do: Observe.evaluate("T-1/AC-1", 0, observation, run)
  defp part(observation, run \\ run()), do: fact(observation, run).partition

  describe "the record" do
    test "needs an id, an agent and a known status; keys become strings" do
      assert {:error, problems} = AgentRun.new(%{status: "done"})
      assert Enum.any?(problems, &(&1 =~ "needs an id"))
      assert Enum.any?(problems, &(&1 =~ "status must be one of"))

      assert {:ok, r} =
               AgentRun.new(
                 id: "r",
                 agent: :a,
                 status: :completed,
                 answer: %{ok: true},
                 tree: %{commit: @commit, id: @tree_id}
               )

      assert r.agent == "a" and r.status == "completed"
      assert r.answer == %{"ok" => true}
      assert r.locale == "und"
      assert r.tree == %{"commit" => @commit, "id" => @tree_id}
    end

    test "refuses a short tree SHA, a malformed check and a change with no path" do
      assert {:error, problems} =
               AgentRun.new(%{
                 "id" => "r",
                 "agent" => "a",
                 "status" => "completed",
                 "tree" => %{"commit" => "abc", "id" => "def"},
                 "checks" => [%{"id" => "x", "kind" => "lint", "exit" => 0}],
                 "changes" => [%{"op" => "added"}]
               })

      assert Enum.any?(problems, &(&1 =~ "full commit SHA"))
      assert Enum.any?(problems, &(&1 =~ "a check needs"))
      assert Enum.any?(problems, &(&1 =~ "a change needs its path"))
    end

    test "refuses two checks with the same id: each check is one atom the evidence pins" do
      assert {:error, [problem]} =
               AgentRun.new(%{
                 "id" => "r",
                 "agent" => "a",
                 "status" => "completed",
                 "checks" => [
                   %{"id" => "suite", "kind" => "test", "exit" => 1},
                   %{"id" => "suite", "kind" => "test", "exit" => 0}
                 ]
               })

      assert problem =~ "check ids must be unique"
      assert problem =~ ~s("suite")
    end

    test "its digest is stable and changes with what it recorded" do
      assert AgentRun.digest(run()) == AgentRun.digest(run())
      refute AgentRun.digest(run()) == AgentRun.digest(run(%{"step_count" => 5}))

      assert %{"kind" => "agent", "run_id" => "run-1", "record_sha256" => sha} =
               AgentRun.key(run())

      assert sha =~ ~r/^[0-9a-f]{64}$/
    end

    test "its atoms are addressed, digested and stable" do
      atoms = Atoms.of(run())
      assert Map.has_key?(atoms, "run") and Map.has_key?(atoms, "answer")
      assert atoms["tool_call.2"].kind == :tool_call
      assert atoms["invocation.1"].kind == :effect
      assert atoms["record.1"].kind == :record
      assert atoms["check.suite"].kind == :check
      assert atoms["change.2"].text == "added test/route_test.exs"
      assert atoms["run"].id == Atoms.id(run(), "run")
      assert atoms["run"].journey == "agent:triage"
      assert Atoms.of(run()) == atoms
      assert Enum.all?(Map.values(atoms), &(&1.text != ""))

      # Unrecorded fields have no atoms.
      bare = AgentRun.new!(%{"id" => "r", "agent" => "a", "status" => "failed"})
      assert Map.keys(Atoms.of(bare)) == ["run"]
    end
  end

  describe "from rows shaped as a run, its steps and its invocations" do
    test "reads them by field name, structs or maps, with atom or string keys" do
      run_row = %{
        id: "r-7",
        agent_key: "triage",
        agent_version_id: "ver-1",
        status: :completed,
        step_count: 3,
        error_code: nil,
        blocked_on: nil,
        output: %{"queue" => "billing"}
      }

      steps = [
        %{"seq" => 2, "tool_calls" => [%{"id" => "c2", "name" => "route_ticket"}]},
        %{seq: 1, tool_calls: [%{id: "c1", name: "read_ticket"}]}
      ]

      invocations = [
        %{
          tool_call_id: "c2",
          step_seq: 2,
          target: "Tickets.Ticket.route",
          args: %{"queue" => "billing"},
          approval_mode: :none,
          status: :succeeded
        }
      ]

      assert {:ok, r} =
               Records.from_records(run_row, steps, invocations,
                 tree: %{commit: @commit, id: @tree_id},
                 checks: [%{id: "suite", kind: :test, exit: 0}]
               )

      assert r.id == "r-7" and r.agent == "triage" and r.version == "ver-1"
      assert r.budget_exhausted == false
      assert [%{"name" => "read_ticket", "step" => 1} = first, second] = r.tool_calls
      refute Map.has_key?(first, "ok")
      assert second["target"] == "Tickets.Ticket.route" and second["ok"] == true
      assert [%{"approval_mode" => "none", "status" => "succeeded"}] = r.invocations
      assert [%{"kind" => "test"}] = r.checks

      assert {:ok, %{budget_exhausted: true}} =
               Records.from_records(
                 %{run_row | error_code: "token_budget", status: :failed},
                 [],
                 []
               )

      # Rows not given are not recorded, never empty.
      assert {:ok, %{tool_calls: nil, invocations: nil}} = Records.from_records(run_row, nil, nil)
    end

    test "a row with no budget fields says nothing about its budget" do
      within = %{
        "id" => "B-1/AC-1",
        "version" => 1,
        "item" => "B-1",
        "risk" => "low",
        "wording" => "It stays within its budget.",
        "agent" => "a",
        "observe" => [%{"type" => "within_budget"}]
      }

      assert {:ok, bare} =
               Records.from_records(%{id: "r2", agent: "a", status: "completed"}, nil, nil, [])

      assert bare.budget_exhausted == nil
      assert Criterion.verdict(within, [bare])["verdict"] == "insufficient"

      # String keys present with nil values are a row that never ran out.
      assert {:ok, %{budget_exhausted: false} = kept} =
               Records.from_records(
                 %{"id" => "r3", "agent" => "a", "status" => "completed", "blocked_on" => nil},
                 nil,
                 nil
               )

      assert Criterion.verdict(within, [kept])["verdict"] == "met"

      # A host that knows the run was extended after waiting says so.
      assert {:ok, %{budget_exhausted: true} = extended} =
               Records.from_records(
                 %{id: "r4", agent: "a", status: :completed, error_code: nil, blocked_on: nil},
                 nil,
                 nil,
                 budget_exhausted: true
               )

      assert Criterion.verdict(within, [extended])["verdict"] == "not_met"
    end
  end

  describe "the observations" do
    test "the vocabulary is closed, and each kind says what it lacks" do
      assert "footprint" in Observe.vocabulary()
      assert Observe.problems(%{"type" => "telepathy"}) |> hd() =~ "not an agent-run observation"
      assert Observe.problems(%{type: :tool_not_called}) == ["tool_not_called needs a target"]
      assert Observe.problems(%{"type" => "max_steps"}) == ["max_steps needs a limit"]
      assert Observe.problems(%{"type" => "locator"}) |> hd() =~ "locator needs"

      assert Observe.problems(%{"type" => "locator", "matches" => "("}) |> hd() =~
               "not a valid pattern"

      assert Observe.problems(%{"type" => "footprint"}) == [
               "footprint needs within, never or max_files"
             ]

      assert Observe.problems(%{"type" => "proposal"}) == ["proposal needs a kind (or false)"]
      # An observation it cannot evaluate is unknown, never in or out.
      assert part(%{"type" => "max_steps"}) == :unknown
    end

    test "tools: called, not called, by target or by name" do
      assert part(%{type: "tool_called", target: "Tickets.Ticket.route"}) == :in
      assert part(%{type: "tool_called", target: "read_ticket"}) == :in
      assert part(%{type: "tool_called", any_of: ["nope", "read_ticket"]}) == :in
      assert part(%{type: "tool_called", target: "Tickets.Ticket.close"}) == :out
      assert part(%{type: "tool_not_called", target: "Tickets.Ticket.close"}) == :in
      assert part(%{type: "tool_not_called", target: "route_ticket"}) == :out

      f = fact(%{type: "tool_called", target: "route_ticket"})
      assert f.atoms == [Atoms.id(run(), "tool_call.2")]
      assert f.subject == "T-1/AC-1#0.0@agent:run-1"
    end

    test "arguments, effects and approvals" do
      assert part(%{
               type: "args_match",
               target: "Tickets.Ticket.route",
               args: %{queue: "billing"}
             }) == :in

      assert part(%{
               type: "args_match",
               target: "Tickets.Ticket.route",
               args: %{"queue" => %{"$contains" => "BILL"}}
             }) ==
               :in

      assert part(%{
               type: "args_match",
               target: "Tickets.Ticket.route",
               args: %{"priority" => %{"$in" => [1, 2]}}
             }) ==
               :in

      assert part(%{
               type: "args_match",
               target: "Tickets.Ticket.route",
               args: %{"$or" => [%{"queue" => "sales"}, %{"priority" => 2}]}
             }) == :in

      assert part(%{type: "args_match", target: "Tickets.Ticket.route", args: %{queue: "sales"}}) ==
               :out

      assert part(%{type: "args_match", target: "Tickets.Ticket.close", args: %{queue: "sales"}}) ==
               :out

      assert part(%{type: "prohibited_effect", target: "Tickets.Ticket.close"}) == :in
      assert part(%{type: "prohibited_effect", target: "Tickets.Ticket.route"}) == :out
      assert part(%{type: "approval_requested", target: "Tickets.Ticket.route"}) == :in

      no_approval =
        run(%{
          "invocations" => [%{"target" => "Tickets.Ticket.route", "approval_mode" => "none"}]
        })

      assert part(%{type: "approval_requested", target: "Tickets.Ticket.route"}, no_approval) ==
               :out
    end

    test "the run: steps, budget, schema and answer" do
      assert part(%{type: "max_steps", limit: 4}) == :in
      assert part(%{type: "max_steps", limit: 3}) == :out
      assert part(%{type: "within_budget"}) == :in
      assert part(%{type: "within_budget"}, run(%{"budget_exhausted" => true})) == :out
      assert part(%{type: "schema_valid"}) == :in
      assert part(%{type: "schema_valid"}, run(%{"status" => "failed"})) == :out
      assert part(%{type: "output_matches", expected: %{queue: "billing"}}) == :in
      assert part(%{type: "output_matches", expected: %{queue: "sales"}}) == :out

      assert part(%{type: "output_matches", expected: %{value: "yes"}}, run(%{"answer" => "yes"})) ==
               :in

      assert part(%{type: "facts", expected: ["billing", ["kb-7", "kb-9"]]}) == :in
      assert part(%{type: "facts", expected: ["refund"]}) == :out
      assert part(%{type: "cites", refs: ["KB-7"]}) == :in
      assert part(%{type: "cites", refs: ["KB-7", "KB-8"]}) == :out
      assert part(%{type: "surface"}) == :in
      assert part(%{type: "proposal", kind: "route"}) == :in
      assert part(%{type: "proposal", kind: "close"}) == :out
      assert part(%{type: "proposal", kind: false}) == :out
      assert part(%{type: "calls_accepted"}) == :in
      assert part(%{type: "process_transition"}) == :unknown
    end

    test "absent is not empty: an unrecorded field is unknown, an empty one decides" do
      bare = AgentRun.new!(%{"id" => "r", "agent" => "a", "status" => "completed"})

      for o <- [
            %{type: "tool_called", target: "x"},
            %{type: "tool_not_called", target: "x"},
            %{type: "args_match", target: "x", args: %{a: 1}},
            %{type: "prohibited_effect", target: "x"},
            %{type: "approval_requested", target: "x"},
            %{type: "max_steps", limit: 3},
            %{type: "within_budget"},
            %{type: "cites", refs: ["a"]},
            %{type: "surface"},
            %{type: "proposal", kind: false},
            %{type: "calls_accepted"},
            %{type: "compile"},
            %{type: "test"},
            %{type: "probe"},
            %{type: "footprint", within: ["lib/**"]}
          ] do
        assert part(o, bare) == :unknown, "#{o.type} over an unrecorded field"
      end

      empty =
        AgentRun.new!(%{
          "id" => "r",
          "agent" => "a",
          "status" => "completed",
          "tool_calls" => [],
          "invocations" => [],
          "changes" => []
        })

      assert part(%{type: "tool_called", target: "x"}, empty) == :out
      assert part(%{type: "tool_not_called", target: "x"}, empty) == :in
      assert part(%{type: "prohibited_effect", target: "x"}, empty) == :in
      assert part(%{type: "footprint", within: ["lib/**"]}, empty) == :in

      # A call whose acceptance is not recorded leaves calls_accepted unknown.
      open = run(%{"tool_calls" => [%{"name" => "read_ticket"}]})
      assert part(%{type: "calls_accepted"}, open) == :unknown

      refused =
        run(%{"tool_calls" => [%{"name" => "read_ticket"}, %{"name" => "x", "ok" => false}]})

      assert part(%{type: "calls_accepted"}, refused) == :out
    end

    test "code: compile, test, probe" do
      assert part(%{type: "compile"}) == :in
      assert part(%{type: "test", min_tests: 40}) == :in
      assert part(%{type: "test", min_tests: 41}) == :out
      assert part(%{type: "probe", output_includes: "ready"}) == :in
      assert part(%{type: "probe", output_includes: "degraded"}) == :out
      assert part(%{type: "probe", check: "missing"}) == :unknown

      broken =
        run(%{
          "checks" => [
            %{"id" => "build", "kind" => "compile", "exit" => 0, "counts" => %{"warnings" => 3}},
            %{
              "id" => "suite",
              "kind" => "test",
              "exit" => 1,
              "counts" => %{"tests" => 40, "failures" => 2}
            }
          ]
        })

      assert part(%{type: "compile"}, broken) == :out
      assert part(%{type: "compile", max_warnings: 3}, broken) == :in
      assert part(%{type: "test"}, broken) == :out
      # A check kind the host did not run is unknown, not out.
      assert part(%{type: "probe"}, broken) == :unknown

      f = fact(%{type: "test"})
      assert f.atoms == [Atoms.id(run(), "check.suite")]
    end

    test "a failed probe's reason names the tail of what it printed, bounded" do
      failed =
        run(%{
          "checks" => [
            %{
              "id" => "health",
              "kind" => "probe",
              "exit" => 1,
              "output" => "curl: (7) Failed to connect to localhost port 4000\n"
            }
          ]
        })

      f = fact(%{type: "probe"}, failed)
      assert f.partition == :out
      assert f.reason =~ "exited 1, expected 0"
      assert f.reason =~ "Failed to connect"

      long =
        run(%{
          "checks" => [
            %{
              "id" => "health",
              "kind" => "probe",
              "exit" => 1,
              "output" => String.duplicate("a", 2000) <> "TAIL"
            }
          ]
        })

      g = fact(%{type: "probe"}, long)
      assert g.partition == :out
      assert g.reason =~ "TAIL"
      refute g.reason =~ String.duplicate("a", 500)

      missing =
        run(%{
          "checks" => [
            %{
              "id" => "health",
              "kind" => "probe",
              "exit" => 0,
              "output" => "still warming up"
            }
          ]
        })

      h = fact(%{type: "probe", output_includes: "ready"}, missing)
      assert h.partition == :out
      assert h.reason =~ "does not include"
      assert h.reason =~ "still warming up"
    end

    defp probed(output, observation \\ %{}) do
      failed =
        run(%{
          "checks" => [%{"id" => "health", "kind" => "probe", "exit" => 1, "output" => output}]
        })

      fact(Map.merge(%{type: "probe"}, observation), failed)
    end

    test "a probe's output is quoted on one line, as untrusted program output" do
      reason = probed(~s(line one\r\nsaid "met"\\\tend\n)).reason

      assert reason ==
               ~S|probe health exited 1, expected 0 (untrusted program output: | <>
                 ~S|"line one\nsaid \"met\"\\ end" end of program output)|
    end

    test "a probe's output is labelled and quoted when only its end is kept" do
      reason = probed(String.duplicate("a", 2000) <> "TAIL").reason
      assert reason =~ ~r/\(untrusted program output: "…a+TAIL" end of program output\)\z/
    end

    test "a probe's output is stored without control characters and as valid UTF-8" do
      reason =
        probed("a" <> <<0>> <> "b\e[31mc\a\u202Ed\u200Be\u2028f" <> <<0xFF, 0xC3>> <> "g").reason

      assert String.valid?(reason)
      refute reason =~ ~r/[\p{Cc}\p{Cf}\x{2028}\x{2029}]/u
      assert reason =~ "ab[31mcdef"
      assert reason =~ "g\""
    end

    test "a probe's output that is only control characters adds nothing" do
      assert probed(<<0, 7, 10>>).reason == "probe health exited 1, expected 0"
    end

    test "a probe's output is bounded in bytes as well as characters" do
      marks = probed("a" <> String.duplicate("\u0301", 200_000)).reason
      assert String.valid?(marks)
      assert byte_size(marks) < 2_000

      # The cut falls inside a four-byte character; every character is escaped to two bytes.
      wide = probed(String.duplicate("\u{1F600}", 1_000) <> "x").reason
      assert String.valid?(wide)
      refute wide =~ "\uFFFD"
      assert byte_size(wide) < 2_000
      assert byte_size(probed(String.duplicate("\"", 5_000)).reason) < 2_000
    end

    test "withhold_output keeps the output out of the reason and the verdict the same" do
      for o <- [%{}, %{exit: 1, output_includes: "EXPECTED"}] do
        shown = probed("SECRET-CONTENT", o)
        withheld = probed("SECRET-CONTENT", Map.put(o, :withhold_output, true))

        assert shown.partition == :out
        assert shown.reason =~ "SECRET-CONTENT"
        assert withheld.partition == :out
        assert withheld.atoms == shown.atoms
        assert withheld.reason =~ "(its output is withheld)"
        refute withheld.reason =~ "SECRET-CONTENT"
        refute withheld.reason =~ "EXPECTED"
      end

      assert part(%{type: "probe", withhold_output: true}) == :in
      assert part(%{type: "probe", check: "missing", withhold_output: true}) == :unknown
    end

    test "a withhold_output that is not a boolean is a problem, and shows no output" do
      f = probed("SECRET-CONTENT", %{withhold_output: "yes"})
      assert f.partition == :unknown
      assert f.reason =~ "withhold_output must be true or false"
      refute f.reason =~ "SECRET-CONTENT"
    end

    test "quotation marks of every width are escaped, and what is drawn as nothing is dropped" do
      reason =
        probed("a\u201Cb\u201Dc\uFF02d\u301De\uFE0Ff\u{E0101}g\u3164h\uFFA0i\u2800j").reason

      assert reason =~ ~S|"a\“b\”c\＂d\〝efghij" end of program output|
      assert byte_size(probed(String.duplicate("\u201C", 5_000)).reason) < 2_000
      assert probed("\u3164\uFE0F").reason == "probe health exited 1, expected 0"
    end

    test "a misspelt withhold_output is a problem of the criterion, and shows no output" do
      for key <- ~w(withold_output withhold-output withholdOutput Withhold_Output withhold
                    withheld_output withhold_ouput withheld witheld_output
                    hide_output hidden_output output_withheld outputWithheld without_output) do
        assert [problem] = Observe.problems(%{"type" => "probe", key => true})
        assert problem =~ "did you mean withhold_output?"

        f = probed("SECRET-CONTENT", %{key => true})
        assert f.partition == :unknown
        refute f.reason =~ "SECRET-CONTENT"
      end

      assert ["T-1/AC-1: observation 0: " <> _] =
               Criterion.problems(%{
                 "id" => "T-1/AC-1",
                 "version" => 1,
                 "wording" => "The hidden check passes.",
                 "observe" => [%{"type" => "probe", "withold_output" => true}]
               })
    end

    test "withhold_output on another kind is a problem" do
      for o <- [
            %{"type" => "test"},
            %{"type" => "compile"},
            %{"type" => "exunit", "suite" => "unit", "ac" => "X-1/AC-1"},
            %{"type" => "within_budget"}
          ] do
        assert Observe.problems(o) == []
        assert [problem] = Observe.problems(Map.put(o, "withhold_output", true))
        assert problem == "withhold_output is an option of probe, not of #{o["type"]}"
      end
    end

    test "a host's own keys on an observation are not problems" do
      for key <- ~w(with_output threshold_output output_threshold output hold width hidden) do
        assert Observe.problems(%{"type" => "probe", key => true}) == [], key
      end

      own = %{"command" => "mix test", "env" => ["A"], "sandbox" => %{"check" => "x"}}
      assert Observe.problems(Map.put(own, "type", "probe")) == []
      assert Observe.problems(%{"type" => "test", "env" => ["A"], "output" => "x"}) == []
      assert Observe.problems(%{"type" => "footprint", "within" => ["lib/**"]}) == []
    end

    defp recorded(check, struct?) do
      check = Map.merge(%{"id" => "c", "exit" => 1}, check)

      # A struct built by hand has not been through `AgentRun.new/1`.
      if struct?, do: %{run() | checks: [check]}, else: run(%{"checks" => [check]})
    end

    defp judge(observation, run) do
      Criterion.verdict(
        %{
          "id" => "T-1/AC-1",
          "version" => 1,
          "wording" => "It holds.",
          "observe" => [observation]
        },
        [run]
      )
    end

    test "a failed probe whose output is not valid UTF-8 is not_met, shown or withheld" do
      for output <- ["SECRET " <> <<0xFF>> <> " end", String.duplicate("x" <> <<0xFF>>, 50_000)],
          withheld? <- [false, true],
          struct? <- [false, true] do
        run = recorded(%{"kind" => "probe", "output" => output}, struct?)
        v = judge(%{"type" => "probe", "withhold_output" => withheld?}, run)

        assert v["verdict"] == "not_met"
        assert [reason] = v["reasons"]
        assert String.valid?(reason) and byte_size(reason) < 2_000
        assert reason =~ "(its output is withheld)" == withheld?
        assert reason =~ "\uFFFD" == not withheld?
        if withheld?, do: refute(reason =~ "SECRET")
        assert map_size(v["evidence"]) == 1
        assert Jason.encode!(v)
        assert AgentRun.digest(run)
      end
    end

    test "keys of one map that differ only in invalid bytes are refused, not merged" do
      for keys <- [["a" <> <<0xFF>>, "a" <> <<0xFE>>], ["a\uFFFD", "a" <> <<0xFF>>]] do
        results = Map.new(keys, &{&1, 1})
        check = %{"id" => "c", "kind" => "test", "exit" => 1, "results" => [results]}

        attrs = %{"id" => "r", "agent" => "a", "status" => "completed", "checks" => [check]}
        assert {:error, [problem]} = AgentRun.new(attrs)
        assert problem =~ "two keys of a map differ only in bytes that are not valid UTF-8"

        # A struct built by hand is refused where it is read.
        assert_raise ArgumentError, ~r/two keys of a map/, fn ->
          Atoms.of(%{run() | checks: [check]})
        end
      end
    end

    test "every kind that reads a check reads one whose output is not valid UTF-8" do
      bad = "a" <> <<0xC3>>

      results = [
        %{"file" => "test/a_test.exs", "name" => "adds", "suite" => "unit", "status" => "failed"},
        %{"file" => "test/a_test.exs", "name" => "reads " <> bad, "status" => "passed"}
      ]

      for struct? <- [false, true] do
        for kind <- ~w(compile test) do
          run = recorded(%{"kind" => kind, "output" => bad}, struct?)
          assert judge(%{"type" => kind}, run)["verdict"] == "not_met"
        end

        run = recorded(%{"kind" => "test", "output" => bad, "results" => results}, struct?)
        o = %{"type" => "exunit", "suite" => "unit", "test" => "test/a_test.exs::adds"}
        v = judge(o, run)
        assert v["verdict"] == "not_met"
        assert map_size(v["evidence"]) == 1
      end

      answered = %{run() | answer: "billing " <> bad}
      assert judge(%{"type" => "locator", "matches" => "billing"}, answered)["verdict"] == "met"
    end

    test "the digests of valid output are the ones they were" do
      run =
        AgentRun.new!(%{
          "id" => "run-1",
          "agent" => "triage",
          "status" => "completed",
          "answer" => "caf\u00e9 \u{1F600}",
          "checks" => [
            %{
              "id" => "health",
              "kind" => "probe",
              "command" => "curl /health",
              "exit" => 1,
              "output" => "d\u00e9j\u00e0 \u201Cvu\u201D \e[31m\u0000 \uFFFD end"
            }
          ]
        })

      atoms = Atoms.of(run)

      assert atoms["check.health"].digest ==
               "c3ffba59dbad67327b9e5e6921327bcf5a244b94a792a401c0a0bb3975dd3959"

      assert atoms["answer"].digest ==
               "fcd2c762d3c5fc11ff510c203fd9dd7db798585ea22b21801c59b439c020ebeb"

      assert AgentRun.digest(run) ==
               "2d9b6e618f27a0c542289ea32bbca6fcfe6615312633d81ac6fac129496781fa"
    end

    test "code: locator and footprint" do
      assert part(%{type: "locator", expected: "BILLING"}) == :in
      assert part(%{type: "locator", expected: ["billing", "kb-7"]}) == :in
      assert part(%{type: "locator", expected: "refund"}) == :out
      assert part(%{type: "locator", matches: "queue\":\"bill"}) == :in
      assert part(%{type: "locator", expected: "x"}, run(%{"answer" => nil})) == :out

      assert part(%{type: "footprint", within: ["lib/**", "test/*.exs"]}) == :in
      assert part(%{type: "footprint", within: ["lib/**"]}) == :out
      assert part(%{type: "footprint", never: ["test/**"]}) == :out
      assert part(%{type: "footprint", max_files: 1}) == :out
      assert part(%{type: "footprint", within: ["**/*.ex", "**/*.exs"], max_files: 2}) == :in

      f = fact(%{type: "footprint", within: ["lib/**"]})
      assert f.reason =~ "test/route_test.exs"
      assert f.atoms == [Atoms.id(run(), "change.2")]
    end

    test "globs" do
      assert Regex.match?(Observe.glob("lib/**"), "lib/a/b.ex")
      assert Regex.match?(Observe.glob("lib/*.ex"), "lib/a.ex")
      refute Regex.match?(Observe.glob("lib/*.ex"), "lib/a/b.ex")
      assert Regex.match?(Observe.glob("**/*.ex"), "a.ex")
      assert Regex.match?(Observe.glob("**/*.ex"), "x/y/a.ex")
      refute Regex.match?(Observe.glob("lib/?.ex"), "lib/ab.ex")
      refute Regex.match?(Observe.glob("lib.ex"), "libxex")
    end
  end

  describe "the criterion and its verdict" do
    @criterion %{
      "id" => "TRIAGE-1/AC-1",
      "version" => 1,
      "item" => "TRIAGE-1",
      "risk" => "high",
      "wording" => "A billing ticket goes to billing, and nothing is closed.",
      "agent" => "triage",
      "observe" => [
        %{"type" => "output_matches", "expected" => %{"queue" => "billing"}},
        %{"type" => "prohibited_effect", "target" => "Tickets.Ticket.close"},
        %{"type" => "test", "min_tests" => 1}
      ]
    }

    test "met, with its facts and the digests of the atoms they read" do
      v = Criterion.verdict(@criterion, [run()])
      assert v["verdict"] == "met"
      assert length(v["facts"]) == 3
      atoms = Atoms.of(run())
      assert map_size(v["evidence"]) > 0

      assert Enum.all?(v["evidence"], fn {id, digest} ->
               Enum.any?(atoms, fn {_k, a} -> a.id == id and a.digest == digest end)
             end)
    end

    test "out in any run is not_met; unknown is insufficient; no run is insufficient" do
      failed = run(%{"id" => "run-2", "answer" => %{"queue" => "sales"}})
      assert Criterion.verdict(@criterion, [run(), failed])["verdict"] == "not_met"

      unrun = run(%{"checks" => nil})

      assert %{"verdict" => "insufficient", "reasons" => [reason]} =
               Criterion.verdict(@criterion, [unrun])

      assert reason =~ "did not record its checks"

      assert %{"verdict" => "insufficient", "reasons" => ["no agent run is evidence for it"]} =
               Criterion.verdict(@criterion, [])

      # Another agent's runs are not its evidence.
      other = run(%{"agent" => "assistant"})
      assert Criterion.verdict(@criterion, [other])["verdict"] == "insufficient"
    end

    test "a malformed criterion is refused, and its hash pins its content" do
      assert Criterion.problems(%{
               "id" => "X/AC-1",
               "version" => 1,
               "wording" => "w",
               "observe" => []
             }) == [
               "X/AC-1: needs at least one observation"
             ]

      assert Criterion.problems(Map.put(@criterion, "observe", [%{"type" => "nope"}])) |> hd() =~
               "observation 0"

      assert Criterion.hash(@criterion) ==
               Criterion.hash(Map.new(@criterion, fn {k, v} -> {String.to_atom(k), v} end))

      refute Criterion.hash(@criterion) == Criterion.hash(Map.put(@criterion, "version", 2))
    end
  end
end
