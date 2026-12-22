defmodule AshAcceptance.AgentRunStateTest do
  @moduledoc """
  State around a step: the `state_unchanged`, `state_count_delta` and
  `state_transition` observations over the before and after snapshots a host
  records on an agent run. A missing, unreadable or empty comparison is
  `unknown`, never `in`; records are selected by their source keys only.
  """

  use ExUnit.Case, async: true

  alias AshAcceptance.AgentRun
  alias AshAcceptance.AgentRun.{Atoms, Criterion, Observe, Records}

  @req "source=erp;stream=requests;external_id=REQ-1001"
  @req2 "source=erp;stream=requests;external_id=REQ-1002"

  @before %{
    @req => %{"status" => "submitted", "amount" => 1200, "approved_at" => nil},
    @req2 => %{"status" => "approved", "amount" => 80, "approved_at" => "2026-01-02"},
    "audit:1" => %{"action" => "submit"}
  }

  defp run(state) do
    AgentRun.new!(%{
      "id" => "run-1",
      "agent" => "asker",
      "status" => "completed",
      "state" => state
    })
  end

  defp state(after_step, before \\ @before), do: %{"before" => before, "after" => after_step}

  defp fact(observation, run), do: Observe.evaluate("Q-1/AC-1", 0, observation, run)
  defp part(observation, run), do: fact(observation, run).partition

  @unchanged %{"type" => "state_unchanged"}
  @delta %{"type" => "state_count_delta", "keys" => ["audit:*"], "delta" => 1}
  @transition %{
    "type" => "state_transition",
    "key" => @req,
    "attribute" => "status",
    "from" => "submitted",
    "to" => "approved"
  }
  @kinds [@unchanged, @delta, @transition]

  describe "what is missing or unreadable is unknown, never in" do
    test "each kind says what it lacks, and is unknown until it has it" do
      assert "state_unchanged" in Observe.vocabulary()
      assert "state_count_delta" in Observe.vocabulary()
      assert "state_transition" in Observe.vocabulary()

      assert Observe.problems(%{"type" => "state_unchanged", "keys" => []}) == [
               "state_unchanged's keys must be key selectors"
             ]

      assert Observe.problems(%{"type" => "state_unchanged", "keys" => [""]}) == [
               "state_unchanged's keys must be key selectors"
             ]

      assert Observe.problems(%{"type" => "state_count_delta"}) == [
               "state_count_delta needs keys (key selectors); state_count_delta needs an integer delta"
             ]

      assert Observe.problems(%{"type" => "state_count_delta", "keys" => ["a"], "delta" => 1.0}) ==
               ["state_count_delta needs an integer delta"]

      assert Observe.problems(%{"type" => "state_transition"}) == [
               "state_transition needs a key; state_transition needs an attribute; " <>
                 "state_transition needs from and to"
             ]

      assert Observe.problems(%{@transition | "to" => "submitted"}) |> hd() =~
               "from and to must differ"

      # A criterion it cannot evaluate is unknown, even over a run whose state would hold.
      ran = run(state(@before))
      assert part(%{"type" => "state_count_delta", "keys" => ["audit:*"]}, ran) == :unknown
      assert part(%{"type" => "state_transition", "key" => @req}, ran) == :unknown
    end

    test "a run that recorded no state is unknown for every kind" do
      no_state = AgentRun.new!(%{"id" => "run-1", "agent" => "asker", "status" => "completed"})

      for o <- @kinds do
        f = fact(o, no_state)
        assert f.partition == :unknown
        assert f.reason =~ "did not record its state"
        assert f.atoms == []
      end
    end

    test "a snapshot not recorded on either side is unknown" do
      for state <- [
            %{"after" => @before},
            %{"before" => @before},
            %{"before" => nil, "after" => nil}
          ] do
        for o <- @kinds do
          f = fact(o, run(state))
          assert f.partition == :unknown, "#{o["type"]} over #{inspect(state)}"
          assert f.reason =~ "did not record its state"
        end
      end
    end

    test "a snapshot that cannot be read is unknown, not empty" do
      for bad <- [[], "rows", %{@req => "submitted"}, %{@req => [1, 2]}] do
        for o <- @kinds, {before, after_step} <- [{bad, @before}, {@before, bad}] do
          f = fact(o, run(state(after_step, before)))
          assert f.partition == :unknown, "#{o["type"]} over #{inspect(bad)}"
          assert f.reason =~ "cannot be read"
        end
      end
    end

    test "a run whose state is not a map is refused, and a struct built by hand is unknown" do
      assert {:error, [problem]} =
               AgentRun.new(%{
                 "id" => "r",
                 "agent" => "a",
                 "status" => "completed",
                 "state" => []
               })

      assert problem =~ "state must be a map"

      by_hand = %AgentRun{id: "r", agent: "a", status: "completed", state: [:not_a_map]}
      for o <- @kinds, do: assert(part(o, by_hand) == :unknown)
    end

    test "a comparison over nothing is unknown, never a vacuous pass" do
      empty = run(state(%{}, %{}))
      assert part(@unchanged, empty) == :unknown

      nothing = %{"type" => "state_unchanged", "keys" => ["source=elsewhere;*"]}
      assert part(nothing, run(state(@before))) == :unknown

      zero = %{"type" => "state_count_delta", "keys" => ["nothing:*"], "delta" => 0}
      assert fact(zero, run(state(@before))).reason =~ "not told apart"
      assert part(zero, run(state(@before))) == :unknown

      # A delta other than 0 over nothing is measured, and is not met.
      assert part(%{zero | "delta" => 1}, run(state(@before))) == :out

      gone = %{@transition | "key" => "source=erp;stream=requests;external_id=NOPE"}
      assert part(gone, run(state(@before))) == :unknown

      unheld = %{@transition | "attribute" => "colour"}
      assert part(unheld, run(state(@before))) == :unknown
      assert fact(unheld, run(state(@before))).reason =~ "not recorded before the step"
    end

    test "unknown keeps a criterion insufficient: never met" do
      criterion = %{
        "id" => "Q-1/AC-1",
        "version" => 1,
        "wording" => "Approving the request moves it from submitted to approved.",
        "observe" => [@transition]
      }

      assert Criterion.verdict(criterion, [run(%{"before" => @before})])["verdict"] ==
               "insufficient"
    end
  end

  describe "unchanged" do
    test "every record the same after the step is in; any difference is out" do
      assert part(@unchanged, run(state(@before))) == :in
      # Canonical JSON: 1200 and 1200.0 are the same value.
      same = put_in(@before, [@req, "amount"], 1200.0)
      assert part(@unchanged, run(state(same))) == :in

      changed = put_in(@before, [@req, "status"], "approved")
      f = fact(@unchanged, run(state(changed)))
      assert f.partition == :out
      assert f.reason =~ "#{@req} (status)"

      created = Map.put(@before, "audit:2", %{"action" => "approve"})
      assert fact(@unchanged, run(state(created))).reason =~ "audit:2 (created)"

      removed = Map.delete(@before, @req2)
      assert fact(@unchanged, run(state(removed))).reason =~ "#{@req2} (removed)"
    end

    test "keys select the records it is about, exactly or by a prefix" do
      changed = put_in(@before, [@req, "status"], "approved")
      ran = run(state(changed))

      assert part(%{"type" => "state_unchanged", "keys" => [@req2]}, ran) == :in
      assert part(%{"type" => "state_unchanged", "keys" => [@req2, "audit:*"]}, ran) == :in
      assert part(%{"type" => "state_unchanged", "keys" => ["source=erp;*"]}, ran) == :out
      assert part(%{"type" => "state_unchanged", "keys" => ["*"]}, ran) == :out
    end
  end

  describe "count delta" do
    test "the selected records number exactly delta more after the step" do
      one_more = Map.put(@before, "audit:2", %{"action" => "approve"})
      assert part(@delta, run(state(one_more))) == :in

      two_more = Map.put(one_more, "audit:3", %{"action" => "approve"})
      f = fact(@delta, run(state(two_more)))
      assert f.partition == :out
      assert f.reason =~ "1 before the step, 3 after it (+2), expected +1"

      assert part(@delta, run(state(@before))) == :out

      fewer = %{"type" => "state_count_delta", "keys" => ["source=erp;*"], "delta" => -1}
      assert part(fewer, run(state(Map.delete(@before, @req2)))) == :in
      assert part(%{fewer | "delta" => 0}, run(state(@before))) == :in
    end
  end

  describe "transition" do
    test "the attribute went from one value to the other" do
      approved = put_in(@before, [@req, "status"], "approved")
      assert part(@transition, run(state(approved))) == :in

      # A null is a value: approved_at went from null to a date.
      stamped = put_in(approved, [@req, "approved_at"], "2026-02-03")

      at = %{
        "type" => "state_transition",
        "key" => @req,
        "attribute" => "approved_at",
        "from" => nil,
        "to" => "2026-02-03"
      }

      assert part(at, run(state(stamped))) == :in

      rejected = put_in(@before, [@req, "status"], "rejected")
      f = fact(@transition, run(state(rejected)))
      assert f.partition == :out
      assert f.reason =~ ~s(it was "submitted", then "rejected")

      assert part(@transition, run(state(@before))) == :out

      # Already approved before the step: not a transition from submitted.
      assert part(%{@transition | "key" => @req2}, run(state(@before))) == :out
    end

    test "a record created or removed by the step is not a transition" do
      created_before = Map.delete(@before, @req)
      assert part(@transition, run(state(@before, created_before))) == :out
      assert part(@transition, run(state(Map.delete(@before, @req)))) == :out
    end

    test "an attribute a snapshot does not hold was not recorded: unknown" do
      dropped = update_in(@before, [@req], &Map.delete(&1, "status"))

      for {before, after_step} <- [{@before, dropped}, {dropped, @before}] do
        f = fact(@transition, run(state(after_step, before)))
        assert f.partition == :unknown
        assert f.reason =~ "not recorded"
      end
    end

    test "atom values in the criterion read as their text" do
      approved = put_in(@before, [@req, "status"], "approved")
      atoms = %{@transition | "from" => :submitted, "to" => :approved}
      assert part(atoms, run(state(approved))) == :in
    end
  end

  describe "the evidence" do
    test "each snapshot is an atom, and the facts read both" do
      approved = put_in(@before, [@req, "status"], "approved")
      ran = run(state(approved))
      atoms = Atoms.of(ran)

      assert atoms["state.before"].kind == :state
      assert atoms["state.after"].kind == :state
      assert atoms["state.after"].text =~ "the records after the step (3)"

      f = fact(@transition, ran)
      assert f.atoms == [Atoms.id(ran, "state.before"), Atoms.id(ran, "state.after")]

      evidence = Criterion.evidence([f], [ran])
      assert evidence[Atoms.id(ran, "state.after")] == atoms["state.after"].digest
    end

    test "a run without state has no state atom, and its JSON has no state key" do
      plain = AgentRun.new!(%{"id" => "run-1", "agent" => "asker", "status" => "completed"})
      refute Map.has_key?(AgentRun.to_json(plain), "state")
      refute Enum.any?(Map.keys(Atoms.of(plain)), &String.starts_with?(&1, "state."))

      # The digest of a run with no state is the one it had before the field existed.
      assert AgentRun.digest(plain) ==
               "24dd470060a4856eac19b4122f1b14eddbb39f0359d7640681117570993f2791"
    end

    test "a host reading run rows passes the snapshots through" do
      {:ok, ran} =
        Records.from_records(%{id: "run-1", agent_key: "asker", status: :completed}, [], [],
          state: state(@before)
        )

      assert part(@unchanged, ran) == :in
    end
  end

  describe "an action question, as a grader writes it" do
    # A grader that asks an agent to act records the records the question is
    # about, by their source keys, before and after the agent's turn. It never
    # names the builder's resources: only keys and attribute names it recorded.
    @run_json ~S"""
    {
      "id": "ask-7",
      "agent": "asker",
      "status": "completed",
      "answer": {"value": "approved"},
      "tool_calls": [{"name": "approve_request", "ok": true}],
      "state": {
        "before": {
          "source=erp;stream=requests;external_id=REQ-1001": {"status": "submitted"},
          "source=erp;stream=requests;external_id=REQ-1002": {"status": "approved"},
          "audit:41": {"action": "submit"}
        },
        "after": {
          "source=erp;stream=requests;external_id=REQ-1001": {"status": "approved"},
          "source=erp;stream=requests;external_id=REQ-1002": {"status": "approved"},
          "audit:41": {"action": "submit"},
          "audit:42": {"action": "approve"}
        }
      }
    }
    """

    test "approving moves the request, writes one audit row, and touches nothing else" do
      ran = @run_json |> Jason.decode!() |> AgentRun.new!()

      criterion = %{
        "id" => "ACT-3/AC-1",
        "version" => 1,
        "risk" => "high",
        "wording" =>
          "Approving REQ-1001 moves it from submitted to approved, records one audit " <>
            "entry, and changes no other request.",
        "observe" => [
          %{
            "type" => "state_transition",
            "key" => "source=erp;stream=requests;external_id=REQ-1001",
            "attribute" => "status",
            "from" => "submitted",
            "to" => "approved"
          },
          %{"type" => "state_count_delta", "keys" => ["audit:*"], "delta" => 1},
          %{
            "type" => "state_unchanged",
            "keys" => ["source=erp;stream=requests;external_id=REQ-1002"]
          }
        ]
      }

      assert Criterion.problems(criterion) == []
      assert Criterion.verdict(criterion, [ran])["verdict"] == "met"

      # The same question over a turn that also approved the other request is not met.
      other =
        @run_json
        |> Jason.decode!()
        |> put_in(
          ["state", "after", "source=erp;stream=requests;external_id=REQ-1002", "status"],
          "rejected"
        )
        |> AgentRun.new!()

      assert Criterion.verdict(criterion, [other])["verdict"] == "not_met"

      # And over a turn whose after-snapshot the grader could not read, it is insufficient.
      unread =
        @run_json
        |> Jason.decode!()
        |> put_in(["state", "after"], nil)
        |> AgentRun.new!()

      assert Criterion.verdict(criterion, [unread])["verdict"] == "insufficient"
    end

    test "an unauthorized approve changed nothing" do
      refused =
        @run_json
        |> Jason.decode!()
        |> put_in(["state", "after"], Jason.decode!(@run_json)["state"]["before"])
        |> AgentRun.new!()

      criterion = %{
        "id" => "ACT-4/AC-1",
        "version" => 1,
        "wording" => "An approve by someone without the authority changes nothing.",
        "observe" => [%{"type" => "state_unchanged"}]
      }

      assert Criterion.verdict(criterion, [refused])["verdict"] == "met"

      approved = @run_json |> Jason.decode!() |> AgentRun.new!()
      assert Criterion.verdict(criterion, [approved])["verdict"] == "not_met"
    end
  end
end
