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

  defp spec(body, deterministic \\ true) do
    module = fresh(__MODULE__)
    header = if deterministic, do: "deterministic true\n", else: ""
    compile(module(module, criterion(header <> "as :tenant_admin\n" <> body)))
    {:ok, declared} = Specs.declared([module])
    declared
  end

  defp performed(types), do: interactions(types, %{})

  defp interactions(types, failed) do
    for {type, node} <- Enum.with_index(types) do
      {type, surface} = if is_tuple(type), do: type, else: {type, "people"}

      %{
        "node" => node,
        "type" => type,
        "surface" => surface,
        "status" => Map.get(failed, node, "performed")
      }
    end
  end

  defp run_of(journeys, journey, steps, run_id, locale \\ "en") do
    %{ir: ir, hash: hash} = journeys[journey]

    run(%AshJourneys.Manifest{
      run_id: run_id,
      commit: tree().commit,
      journey: journey,
      version: ir["version"],
      declaration_hash: hash,
      locale: locale,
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

  defp compiled(declared, journeys, runs, judge \\ nil) do
    {:ok, candidate} =
      Compile.run(declared, journeys, runs,
        tree: tree(),
        judge: judge,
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

  test "a repeated act that ends the step must have been performed too" do
    js = journeys(["open_fill_open"])

    failed =
      run_of(
        js,
        "open_fill_open",
        [
          step("start_then_reopen", "admin",
            status: :failed,
            a11y: a11y(~s(- heading "Error" [level=1])),
            interactions: interactions(~w(open fill open), %{2 => "failed"})
          )
        ],
        "ci-1"
      )

    body = """
    act open: :people
    observe do
      text excludes: "SECRET"
    end
    """

    criterion = compiled(spec(body), js, [failed])

    assert criterion["verdict"] == "not_met"
    assert %{"partition" => "out"} = fact(criterion, "start_then_reopen")
  end

  describe "untranslated text on a step that goes on is still found" do
    @french """
    locale :fr
    act open: :people
    observe do
      untranslated :none
    end
    """

    @fr ~s(- heading "Personnes" [level=1])
    @en ~s(- heading "People" [level=1])

    defp clean_fr(js),
      do:
        run_of(
          js,
          "fr_open_only",
          [step("look", "admin", a11y: a11y(@fr), interactions: performed(~w(open)))],
          "ci-2",
          "fr"
        )

    test "on a candidate step that goes on, beside a clean run" do
      js = journeys(["fr_open_then_fill", "fr_open_only"])

      went_on =
        run_of(
          js,
          "fr_open_then_fill",
          [
            step("look_and_fill", "admin",
              a11y: a11y(@en),
              interactions: performed(~w(open fill))
            )
          ],
          "ci-1",
          "fr"
        )

      criterion = compiled(spec(@french), js, [went_on, clean_fr(js)])

      assert criterion["verdict"] == "not_met"

      assert [%{"step" => "look_and_fill", "partition" => "out"}] =
               criterion["contradiction_facts"]
    end

    test "on the candidate step of a run whose next step is clean" do
      js = journeys(["fr_fill_then_fill_again", "fr_open_only"])

      walked =
        run_of(
          js,
          "fr_fill_then_fill_again",
          [
            step("fill_and_submit", "admin",
              a11y: a11y(@en),
              interactions: performed(~w(open fill submit))
            ),
            step("fill_again", "admin", a11y: a11y(@fr), interactions: performed(~w(fill)))
          ],
          "ci-1",
          "fr"
        )

      criterion = compiled(spec(@french), js, [walked, clean_fr(js)])

      assert criterion["verdict"] == "not_met"

      assert [%{"step" => "fill_and_submit", "partition" => "out"}] =
               criterion["contradiction_facts"]
    end

    test "on a step whose closing repeat was never attempted, beside a clean run" do
      js = journeys(["fr_open_fill_open", "fr_open_only"])

      # open, fill (failed), open (not attempted): the step's last interaction
      # is the act again, but it never ran, so the step is not the block's
      # screen and the contradiction search reads it.
      stopped =
        run_of(
          js,
          "fr_open_fill_open",
          [
            step("start_then_reopen", "admin",
              status: :failed,
              a11y: a11y(@en),
              interactions: interactions(~w(open fill), %{1 => "failed"})
            )
          ],
          "ci-1",
          "fr"
        )

      criterion = compiled(spec(@french), js, [stopped, clean_fr(js)])

      assert criterion["verdict"] == "not_met"

      assert [%{"step" => "start_then_reopen", "partition" => "out"}] =
               criterion["contradiction_facts"]
    end

    test "on the step after the candidate, as before" do
      js = journeys(["fr_fill_then_fill_again", "fr_open_only"])

      walked =
        run_of(
          js,
          "fr_fill_then_fill_again",
          [
            step("fill_and_submit", "admin",
              a11y: a11y(@fr),
              interactions: performed(~w(open fill submit))
            ),
            step("fill_again", "admin", a11y: a11y(@en), interactions: performed(~w(fill)))
          ],
          "ci-1",
          "fr"
        )

      criterion = compiled(spec(@french), js, [walked, clean_fr(js)])

      assert criterion["verdict"] == "not_met"
      assert [%{"step" => "fill_again", "partition" => "out"}] = criterion["contradiction_facts"]
    end
  end

  test "a judged observation does not judge the snapshot of a step that went on to another screen" do
    js = journeys(["two_screens"])

    body = """
    act open: :people
    observe do
      judged :no_secret, from: [:a11y_text], question: "Is the people list free of secrets?"
    end
    """

    walked =
      run_of(
        js,
        "two_screens",
        [
          step("people_then_assets", "admin",
            a11y: a11y(~s(- heading "Assets" [level=1]\n- text "SECRET token")),
            interactions: performed([{"open", "people"}, {"open", "assets"}])
          )
        ],
        "ci-1"
      )

    judge =
      AshAcceptance.Test.StubJudge.config(
        decider: [
          decide: fn text ->
            if text =~ "SECRET", do: {"contradicts", 0.99}, else: {"supports", 0.9}
          end
        ],
        verdicter: [
          verdict: fn %{"shortlist" => [first | _]} ->
            if first.text =~ "SECRET",
              do: %{
                verdict: "contradicts",
                reason: "assets shows a secret",
                cited_ids: [first.id]
              },
              else: %{verdict: "supports", reason: "ok", cited_ids: [first.id]}
          end
        ]
      )

    criterion = compiled(spec(body, false), js, [walked], judge)

    # The assets screen is not the people list: nothing of it is judged for the
    # block, so the judged observation is insufficient, not a contradiction.
    assert criterion["verdict"] == "insufficient"
    assert [%{"verdict" => "insufficient"}] = criterion["judged"]
  end
end
