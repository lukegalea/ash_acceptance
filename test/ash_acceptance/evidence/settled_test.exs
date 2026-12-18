defmodule AshAcceptance.Evidence.SettledTest do
  @moduledoc """
  The evidence compiler over steps that go on past the interaction a block
  observes after: their snapshot is not read (snapshot observations are
  unknown there), but a failed act or `after` interaction still counts
  against the criterion, each block is decided on its own step, and an
  `after` interaction is never another persona's.
  """

  use ExUnit.Case, async: true

  import AshAcceptance.Test.Evidence
  import AshAcceptance.Test.SpecSource

  alias AshAcceptance.{Compile, Specs}

  defp journeys(only) do
    {:ok, journeys} = AshJourneys.Lock.declared([AshAcceptance.Test.SettledJourneys])
    Map.filter(journeys, fn {_id, %{ir: ir}} -> ir["id"] in only end)
  end

  defp spec(body) do
    module = fresh(__MODULE__)
    compile(module(module, criterion("deterministic true\nas :tenant_admin\n" <> body)))
    {:ok, declared} = Specs.declared([module])
    declared
  end

  defp performed(types), do: interactions(types, %{})

  defp interactions(types, failed) do
    for {type, node} <- Enum.with_index(types),
        do: %{
          "node" => node,
          "type" => type,
          "surface" => "people",
          "status" => Map.get(failed, node, "performed")
        }
  end

  defp run_of(journeys, journey, steps, run_id) do
    %{ir: ir, hash: hash} = journeys[journey]

    run(%AshJourneys.Manifest{
      run_id: run_id,
      commit: tree().commit,
      journey: journey,
      version: ir["version"],
      declaration_hash: hash,
      locale: "en",
      environment: :test,
      browser: %{name: "chromium", version: "1", executable: "chromium"},
      status: if(Enum.any?(steps, &(&1.status == :failed)), do: :failed, else: :passed),
      capture: ~w(a11y audit data_model expectations interactions url),
      tree: %{commit: tree().commit, id: tree().id, clean: true},
      stack: nil,
      retries: 0,
      texts: %{},
      steps: steps
    })
  end

  defp compiled(declared, journeys, runs) do
    {:ok, candidate} =
      Compile.run(declared, journeys, runs,
        tree: tree(),
        judge: nil,
        world: AshAcceptance.Test.EvidenceWorld
      )

    hd(candidate.criteria)
  end

  defp fact(criterion, step, block \\ 0),
    do: Enum.find(criterion["facts"], &(&1["step"] == step and &1["block"] == block))

  @after_fill """
  act open: :people
  observe after: [fill: {:people, "form.create"}] do
    text includes: "People list"
  end
  """

  test "a step that fills then submits is not read as the filled screen: no false out" do
    js = journeys(["fill_then_submit", "open_then_fill"])

    went_on =
      run_of(
        js,
        "fill_then_submit",
        [
          step("fill_and_submit", "admin",
            a11y: a11y(~s(- heading "Person added" [level=1])),
            interactions: performed(~w(open fill submit))
          )
        ],
        "ci-1"
      )

    ended =
      run_of(
        js,
        "open_then_fill",
        [
          step("look_and_fill", "admin",
            a11y: a11y(~s(- heading "People list" [level=1])),
            interactions: performed(~w(open fill))
          )
        ],
        "ci-2"
      )

    criterion = compiled(spec(@after_fill), js, [went_on, ended])

    assert criterion["verdict"] == "met"
    assert %{"partition" => "unknown", "reason" => reason} = fact(criterion, "fill_and_submit")
    assert reason =~ "goes on past the interaction this block observes after"
    assert %{"partition" => "in"} = fact(criterion, "look_and_fill")
  end

  test "a failed act in a step that goes on is out" do
    js = journeys(["open_then_fill", "open_only"])

    failed =
      run_of(
        js,
        "open_then_fill",
        [
          step("look_and_fill", "admin",
            status: :failed,
            a11y: a11y(~s(- heading "Error" [level=1])),
            interactions: interactions(~w(open), %{0 => "failed"})
          )
        ],
        "ci-1"
      )

    clean =
      run_of(
        js,
        "open_only",
        [
          step("look", "admin",
            a11y: a11y(~s(- heading "People" [level=1])),
            interactions: performed(~w(open))
          )
        ],
        "ci-2"
      )

    body = """
    act open: :people
    observe do
      text excludes: "SECRET"
    end
    """

    criterion = compiled(spec(body), js, [failed, clean])

    assert criterion["verdict"] == "not_met"
    assert %{"partition" => "out", "reason" => reason} = fact(criterion, "look_and_fill")
    assert reason =~ "failed on the run's first attempt"
  end

  test "a failed after interaction in a step that goes on is out" do
    js = journeys(["fill_then_submit", "open_then_fill"])

    failed =
      run_of(
        js,
        "fill_then_submit",
        [
          step("fill_and_submit", "admin",
            status: :failed,
            a11y: a11y(~s(- heading "People list" [level=1])),
            interactions: interactions(~w(open fill), %{1 => "failed"})
          )
        ],
        "ci-1"
      )

    ended =
      run_of(
        js,
        "open_then_fill",
        [
          step("look_and_fill", "admin",
            a11y: a11y(~s(- heading "People list" [level=1])),
            interactions: performed(~w(open fill))
          )
        ],
        "ci-2"
      )

    criterion = compiled(spec(@after_fill), js, [failed, ended])

    assert criterion["verdict"] == "not_met"
    assert %{"partition" => "out"} = fact(criterion, "fill_and_submit")
  end

  test "each block is decided on its own step: the act's step goes on, the submit's ends" do
    js = journeys(["fill_then_submit"])

    body = """
    act open: :people
    observe do
      text includes: "People list"
    end
    observe after: [submit: {:people, "form.create"}] do
      text includes: "Person added"
    end
    """

    went_on =
      run_of(
        js,
        "fill_then_submit",
        [
          step("fill_and_submit", "admin",
            a11y: a11y(~s(- heading "Person added" [level=1])),
            interactions: performed(~w(open fill submit))
          )
        ],
        "ci-1"
      )

    criterion = compiled(spec(body), js, [went_on])

    # The opened list is not on the snapshot taken after the submit: unknown,
    # never read as the list, and the criterion is not met on it.
    assert criterion["verdict"] == "insufficient"
    assert %{"partition" => "unknown"} = fact(criterion, "fill_and_submit", 0)
    assert %{"partition" => "in"} = fact(criterion, "fill_and_submit", 1)
  end

  test "another persona's later fill is not read as the criterion's screen" do
    js = journeys(["admin_then_member"])

    walked =
      run_of(
        js,
        "admin_then_member",
        [
          step("admin_adds", "admin",
            a11y: a11y(~s(- heading "Person added" [level=1])),
            interactions: performed(~w(open fill submit))
          ),
          step("member_fills", "leaver",
            a11y: a11y(~s(- heading "People list" [level=1])),
            interactions: performed(~w(open fill))
          )
        ],
        "ci-1"
      )

    criterion = compiled(spec(@after_fill), js, [walked])

    assert criterion["verdict"] == "insufficient"
    assert [%{"step" => "admin_adds", "partition" => "unknown"}] = criterion["facts"]
  end
end
