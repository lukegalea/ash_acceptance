defmodule AshAcceptance.PlanTest do
  @moduledoc """
  The static plan: candidates computed from the shared vocabulary, and each way a
  criterion can be unreachable or partial named, never skipped.
  """

  use ExUnit.Case, async: true

  import AshAcceptance.Test.SpecSource

  alias AshAcceptance.{Journeys, Plan, Specs}

  defp journeys do
    {:ok, journeys} = AshJourneys.Lock.declared([AshAcceptance.Test.Journeys])
    journeys
  end

  defp plan(criteria, opts \\ []) do
    module = fresh(__MODULE__)
    compile(module(module, criteria, opts))
    {:ok, declared} = Specs.declared([module])
    Plan.plan(declared, Keyword.get(opts, :journeys, journeys()))
  end

  defp only(report), do: hd(report["criteria"])

  test "the fixture spec plans every observed criterion against a step, and the attested one as attested" do
    {:ok, declared} = Specs.declared([AshAcceptance.Test.OffboardingSpec])
    report = Plan.plan(declared, journeys())

    assert report["summary"] == %{
             "reachable" => 3,
             "partial" => 0,
             "unreachable" => 0,
             "attested" => 1,
             "check" => 0,
             "retired" => 0
           }

    by_id = Map.new(report["criteria"], &{&1["id"], &1})

    assert [%{"journey" => "revoke_a_leavers_access", "step" => "deactivate", "version" => 1}] =
             by_id["OFF-1/AC-1"]["candidates"]

    assert [%{"step" => "signed_out"}] = by_id["OFF-1/AC-2"]["candidates"]
    # AC-3 is French only: the English-only journey that also opens people is no candidate.
    assert [%{"journey" => "revoke_a_leavers_access", "step" => "find_the_person"}] =
             by_id["OFF-1/AC-3"]["candidates"]

    assert %{"status" => "attested", "candidates" => []} = by_id["OFF-1/AC-4"]
    assert Plan.failing(report) == []
  end

  test "a criterion is matched by vocabulary, never by name" do
    report =
      plan(
        criterion(
          "as :tenant_admin\nact submit: {:people, \"form.create\"}\nobserve do\n  rows table: \"people\"\nend"
        )
      )

    assert %{
             "status" => "reachable",
             "candidates" => [%{"journey" => "add_a_person", "step" => "add"}]
           } = only(report)
  end

  describe "where a block reads, and whether that step ends on its screen" do
    defp settled_journeys(only) do
      {:ok, journeys} = AshJourneys.Lock.declared([AshAcceptance.Test.SettledJourneys])
      Map.filter(journeys, fn {_id, %{ir: ir}} -> ir["id"] in only end)
    end

    defp reads(entry, journey) do
      Enum.find(entry["candidates"], &(&1["journey"] == journey))["reads"]
    end

    @after_fill "as :tenant_admin\nact open: :people\nobserve after: [fill: {:people, \"form.create\"}] do\n"

    test "the first fill is read, and the plan says whether its step ends on it" do
      entry =
        only(
          plan(criterion(@after_fill <> "  text includes: \"People\"\nend"),
            journeys: settled_journeys(["fill_then_submit", "open_then_fill"])
          )
        )

      assert entry["status"] == "reachable"

      assert [%{"block" => 0, "step" => "fill_and_submit", "ends_step" => false}] =
               reads(entry, "fill_then_submit")

      assert [%{"block" => 0, "step" => "look_and_fill", "ends_step" => true}] =
               reads(entry, "open_then_fill")
    end

    test "an after interaction is matched only in a step taken as the criterion's role" do
      # The member's later fill is not the admin's screen: the admin's own fill
      # is read, and its step goes on to submit.
      entry =
        only(
          plan(criterion(@after_fill <> "  text includes: \"People\"\nend"),
            journeys: settled_journeys(["admin_then_member"])
          )
        )

      assert [%{"step" => "admin_adds", "ends_step" => false}] =
               reads(entry, "admin_then_member")

      # Where only a member fills, no admin step is followed by a fill.
      report =
        plan(criterion(@after_fill <> "  text includes: \"People\"\nend"),
          journeys: settled_journeys(["admin_opens_member_fills"])
        )

      assert %{"status" => "unreachable", "missing" => [missing]} = only(report)
      assert missing["dimension"] == "after"
      assert missing["detail"] =~ "in a step taken as the criterion's role"
    end

    test "blocks each located after another candidate, none after all, are unreachable and named" do
      body = """
      as :tenant_admin
      act open: :people
      observe after: [fill: {:people, "form.create"}] do
        lands_on :people
      end
      observe after: [submit: {:people, "form.create"}] do
        lands_on :people
      end
      """

      report =
        plan(criterion(body), journeys: settled_journeys(["open_then_fill", "open_then_submit"]))

      assert %{"status" => "unreachable", "missing" => [missing]} = only(report)
      assert missing["dimension"] == "after"
      assert missing["detail"] =~ "by every block's interactions"
    end

    test "a block with no after and one with an after: the candidate that locates both" do
      body = """
      as :tenant_admin
      act open: :people
      observe do
        text includes: "People"
      end
      observe after: [fill: {:people, "form.create"}] do
        lands_on :people
      end
      """

      entry =
        only(plan(criterion(body), journeys: settled_journeys(["open_then_fill", "open_only"])))

      assert %{"status" => "reachable", "candidates" => [%{"journey" => "open_then_fill"} = c]} =
               entry

      assert [
               %{"block" => 0, "step" => "look_and_fill", "ends_step" => false},
               %{"block" => 1, "step" => "look_and_fill", "ends_step" => true}
             ] = c["reads"]
    end

    test "a step that performs the act again last ends on it" do
      entry =
        only(
          plan(
            criterion(
              "as :tenant_admin\nact open: :people\nobserve do\n  text includes: \"People\"\nend"
            ),
            journeys: settled_journeys(["open_fill_open"])
          )
        )

      assert [%{"step" => "start_then_reopen", "ends_step" => true}] =
               reads(entry, "open_fill_open")
    end
  end

  test "zero candidates is unreachable, naming the interaction no step performs" do
    report =
      plan(
        criterion(
          "as :tenant_admin\nact search: {:people, \"people\"}\nobserve do\n  rows table: \"people\"\nend"
        )
      )

    assert %{"status" => "unreachable", "candidates" => [], "missing" => [missing]} = only(report)
    assert missing["dimension"] == "interaction"
    assert missing["detail"] =~ "performs search people on people"
    assert [_] = Plan.failing(report)
  end

  test "unreachable names a role no journey has" do
    report =
      plan(
        criterion("as :member\nact open: :people\nobserve do\n  rows table: \"people\"\nend"),
        journeys: Map.take(journeys(), ["add_a_person"])
      )

    assert %{
             "status" => "unreachable",
             "missing" => [%{"dimension" => "persona", "value" => "member"}]
           } = only(report)
  end

  test "unreachable names a fixture no journey binds" do
    report =
      plan(
        criterion(
          ~s|as :tenant_admin\ngiven fixture: {:team, :platform}\nact open: :people\nobserve do\n  rows table: "people"\nend|
        )
      )

    assert %{"status" => "unreachable", "missing" => [missing]} = only(report)
    assert missing["dimension"] == "fixtures"
    assert missing["value"] == [["team", "platform"]]
  end

  test "unreachable names a clock no world pins, and a relative clock a pinned world cannot give" do
    pinned =
      plan(
        criterion(
          ~s|as :tenant_admin\ngiven clock: ~U[2027-01-01 00:00:00Z]\nact open: :people\nobserve do\n  rows table: "people"\nend|
        )
      )

    assert %{"status" => "unreachable", "missing" => [%{"dimension" => "clock"}]} = only(pinned)

    relative =
      plan(
        criterion(
          ~s|as :tenant_admin\ngiven fixture: {:user, "dana"}, clock: :relative\nact open: :people\nobserve do\n  rows table: "people"\nend|
        )
      )

    assert %{
             "status" => "unreachable",
             "missing" => [%{"dimension" => "clock", "value" => "relative"}]
           } = only(relative)
  end

  test "an observe after: sequence must follow the act in the same journey" do
    follows =
      plan(
        criterion(
          ~s|as :tenant_admin\nact open: :people\nobserve after: [row_action: {:people, "people.deactivate"}] do\n  rows table: "people"\nend|
        )
      )

    assert %{"status" => "reachable"} = only(follows)

    never =
      plan(
        criterion(
          ~s|as :tenant_admin\nact open: :people\nobserve after: [submit: {:people, "form.create"}, row_action: {:people, "people.deactivate"}] do\n  rows table: "people"\nend|
        )
      )

    assert %{"status" => "unreachable", "missing" => [%{"dimension" => "after"}]} = only(never)
  end

  test "a missing locale is reported: partial when another locale has candidates" do
    report =
      plan(
        criterion(
          ~s|as :tenant_admin\nact submit: {:people, "form.create"}\nlocale [:en, :fr]\nobserve do\n  rows table: "people"\nend|
        )
      )

    assert %{"status" => "partial", "missing" => [%{"dimension" => "locale", "value" => "fr"}]} =
             only(report)

    assert [_] = Plan.failing(report)
  end

  test "a locale no candidate runs in at all is unreachable" do
    report =
      plan(
        criterion(
          ~s|as :tenant_admin\nact submit: {:people, "form.create"}\nlocale :fr\nobserve do\n  rows table: "people"\nend|
        )
      )

    assert %{
             "status" => "unreachable",
             "missing" => [%{"dimension" => "locale", "value" => "fr"}]
           } = only(report)
  end

  test "across stacks: every stack is missing while journeys declare none, and it is never read as covered" do
    report =
      plan(
        criterion(
          ~s|as :tenant_admin\nact open: :people\nacross stacks: [:north, :south]\nobserve do\n  rows table: "people"\nend|
        )
      )

    assert %{"status" => "unreachable", "missing" => missing} = only(report)

    assert Enum.map(missing, &{&1["dimension"], &1["value"]}) == [
             {"stack", "north"},
             {"stack", "south"}
           ]
  end

  test "a stack only some candidates run on makes the criterion partial" do
    journeys =
      Map.new(journeys(), fn {id, entry} -> {id, put_in(entry, [:ir, "stacks"], ["north"])} end)

    report =
      plan(
        criterion(
          ~s|as :tenant_admin\nact open: :people\nacross stacks: [:north, :south]\nobserve do\n  rows table: "people"\nend|
        ),
        journeys: journeys
      )

    assert %{"status" => "partial", "missing" => [%{"dimension" => "stack", "value" => "south"}]} =
             only(report)
  end

  test "an attested criterion is planned as attested, never as covered" do
    report = plan(criterion("attested by: :qa"))
    assert %{"status" => "attested", "candidates" => []} = only(report)
    assert Plan.failing(report) == []
  end

  test "a retired criterion is not planned" do
    report = plan(criterion(~s|retired "Gone."\nattested by: :qa|))
    assert %{"status" => "retired", "retired_reason" => "Gone."} = only(report)
  end

  test "no declared journeys leaves every observed criterion unreachable" do
    body =
      criterion(~s|as :tenant_admin\nact open: :people\nobserve do\n  rows table: "people"\nend|)

    report = plan(body, journeys: %{})

    assert %{"status" => "unreachable", "missing" => [%{"dimension" => "purpose"}]} = only(report)
  end

  describe "journey eligibility: only journeys with acceptance among their purposes" do
    test "read from the journeys' IR" do
      {:ok, declared} = AshJourneys.Lock.declared([AshAcceptance.Test.PurposeJourneys])
      eligible = for {id, %{ir: ir}} <- declared, Journeys.eligible?(ir), do: id

      assert eligible == ["see_people_for_acceptance"]
      assert Journeys.eligibility() == "journeys whose purposes include acceptance"

      for {_id, %{ir: ir}} <- AshAcceptance.Test.Journeys |> List.wrap() |> declared!(),
          do: assert(Journeys.eligible?(ir))
    end

    test "the default purpose, [:docs], left out of the IR, is not eligible" do
      refute Journeys.eligible?(%{})
      refute Journeys.eligible?(%{"purpose" => ["docs", "regression"]})
      assert Journeys.eligible?(%{"purpose" => ["docs", "acceptance", "regression"]})
    end

    test "a purpose this version of ash_journeys does not know is an error, never eligible" do
      assert_raise ArgumentError, fn -> Journeys.eligible?(%{"purpose" => ["marketing"]}) end
      assert_raise ArgumentError, fn -> Journeys.eligible?(%{"purpose" => "acceptance"}) end
    end

    test "a criterion only a journey without acceptance could evidence is unreachable at purpose" do
      body =
        criterion(
          ~s|as :tenant_admin\nact open: :people\nobserve do\n  rows table: "people"\nend|
        )

      {:ok, docs_and_regression} = AshJourneys.Lock.declared([AshAcceptance.Test.PurposeJourneys])
      without_acceptance = Map.delete(docs_and_regression, "see_people_for_acceptance")

      assert %{"status" => "unreachable", "missing" => [%{"dimension" => "purpose"}]} =
               only(plan(body, journeys: without_acceptance))

      report = plan(body, journeys: docs_and_regression)
      assert %{"status" => "reachable", "candidates" => candidates} = only(report)

      assert Enum.map(candidates, & &1["journey"]) |> Enum.uniq() == [
               "see_people_for_acceptance"
             ]

      assert report["journeys"] == %{"declared" => 3, "eligible" => 1}
    end
  end

  defp declared!(modules) do
    {:ok, declared} = AshJourneys.Lock.declared(modules)
    declared
  end

  test "the report is JSON and reads back" do
    {:ok, declared} = Specs.declared([AshAcceptance.Test.OffboardingSpec])
    report = Plan.plan(declared, journeys())
    assert report |> Plan.encode() |> Jason.decode!() == report
  end
end
