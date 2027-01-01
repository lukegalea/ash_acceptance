defmodule AshAcceptance.Evidence.TextListsTest do
  @moduledoc """
  A `text` observation with more than one of `includes`, `includes_all` and
  `excludes` is `in` only when every one of them holds.
  """

  use ExUnit.Case, async: true

  import AshAcceptance.Test.Evidence
  import AshAcceptance.Test.SpecSource

  alias AshAcceptance.{Compile, Specs}

  # The fact and the verdict of one `text` observation over a screen showing `shown`.
  defp observed(observation, shown) do
    module = fresh(__MODULE__)

    body = """
    deterministic true
    as :tenant_admin
    given fixture: {:user, :admin}
    act open: :people
    observe do
      #{observation}
    end
    """

    compile(module(module, criterion(body)))
    {:ok, declared} = Specs.declared([module])

    {:ok, journeys} = AshJourneys.Lock.declared([AshAcceptance.Test.SettledJourneys])
    journeys = Map.filter(journeys, fn {_id, %{ir: ir}} -> ir["id"] == "open_only" end)
    %{ir: ir, hash: hash} = journeys["open_only"]

    seen =
      step("look", "admin",
        a11y: a11y(~s(- paragraph: "#{shown}")),
        interactions: [
          %{"node" => 0, "type" => "open", "surface" => "people", "status" => "performed"}
        ]
      )

    manifest = %AshJourneys.Manifest{
      run_id: "ci-1",
      commit: tree().commit,
      journey: "open_only",
      version: ir["version"],
      declaration_hash: hash,
      locale: "en",
      environment: :test,
      browser: %{name: "chromium", version: "1", executable: "chromium"},
      status: :passed,
      capture: ~w(a11y audit data_model expectations interactions url),
      tree: %{commit: tree().commit, id: tree().id, clean: true},
      stack: nil,
      retries: 0,
      texts: %{},
      steps: [seen]
    }

    {:ok, candidate} =
      Compile.run(declared, journeys, [run(manifest)],
        tree: tree(),
        world: AshAcceptance.Test.EvidenceWorld
      )

    [compiled] = candidate.criteria
    [fact] = compiled["facts"]
    {compiled["verdict"], fact["partition"], fact["reason"]}
  end

  @both ~s|text includes_all: ["Ready to send"], excludes: ["Not ready"]|

  test "a required value that is missing is out, though no excluded one is shown" do
    assert {"not_met", "out", reason} = observed(@both, "Draft")
    assert reason == ~s(the text does not show ["Ready to send"])
  end

  test "in only when every list holds, and the reason says what held" do
    assert {"met", "in", reason} = observed(@both, "Ready to send")

    assert reason ==
             ~s(the text shows every one of ["Ready to send"]; the text shows none of ["Not ready"])
  end

  test "an excluded value shown is out, and a missing one is named with it" do
    assert {"not_met", "out", reason} = observed(@both, "Ready to send. Not ready yet")
    assert reason == ~s(the text shows ["Not ready"])

    assert {"not_met", "out", reason} = observed(@both, "Not ready")
    assert reason == ~s(the text does not show ["Ready to send"]; the text shows ["Not ready"])
  end

  test "includes and includes_all are both read" do
    both = ~s|text includes: ["Ready"], includes_all: ["Signed"]|

    assert {"not_met", "out", ~s(the text does not show ["Signed"])} = observed(both, "Ready")
    assert {"met", "in", _} = observed(both, "Ready and Signed")
  end

  # The world gives no `nickname`, so a list naming it cannot be read.
  @unresolved ~s|fixture(:admin, :nickname)|

  test "a list that fails is out although another cannot be resolved" do
    unread = ~s|text includes_all: [#{@unresolved}], excludes: ["Draft"]|
    assert {"not_met", "out", ~s(the text shows ["Draft"])} = observed(unread, "Draft")

    unread = ~s|text includes_all: ["Ready"], excludes: [#{@unresolved}]|
    assert {"not_met", "out", ~s(the text does not show ["Ready"])} = observed(unread, "Draft")
  end

  test "a list that cannot be resolved is unknown when the others hold" do
    unread = ~s|text includes_all: ["Ready"], excludes: [#{@unresolved}]|
    assert {"insufficient", "unknown", reason} = observed(unread, "Ready")
    assert reason =~ "nickname"

    unread = ~s|text includes_all: [#{@unresolved}], excludes: ["Draft"]|
    assert {"insufficient", "unknown", _} = observed(unread, "Ready")
  end

  test "one list alone reads as it did" do
    assert {"met", "in", ~s(the text shows none of ["Draft"])} =
             observed(~s|text excludes: "Draft"|, "Ready")

    assert {"met", "in", ~s(the text shows every one of ["Ready"])} =
             observed(~s|text includes: "Ready"|, "Ready")
  end
end
