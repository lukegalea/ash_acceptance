defmodule AshAcceptance.VocabularyTest do
  @moduledoc """
  The interaction vocabulary is exactly the step kinds ash_journeys exports, and
  each kind's target is read from the field the journey IR names it in: the
  kinds that act through a manifest anchor are checked against an anchor of the
  kind they need, and are never matched on surface alone.
  """

  use ExUnit.Case, async: true

  alias AshAcceptance.{Plan, Vocabulary}
  alias AshAcceptance.Test.Surfaces

  @existing [:open, :row_action, :fill, :next_step, :back, :submit, :open_row, :search]
  @anchored [:primary_action, :reveal, :select_card, :tab, :sort, :page]
  @dom [:click, :select]

  test "the export lists exactly the existing kinds, the anchored ones and the DOM ones" do
    assert Enum.sort(Vocabulary.interaction_kinds()) == Enum.sort(@existing ++ @anchored ++ @dom)
    refute :await in Vocabulary.interaction_kinds()
  end

  test "every kind has a known target shape" do
    for kind <- Vocabulary.interaction_kinds(),
        do: refute(Vocabulary.target_field(kind) == :unknown, "#{kind} has no target shape")

    for kind <- @anchored, do: assert(Vocabulary.target_field(kind) == "anchor")
    assert Vocabulary.target_field(:back) == ["form", "anchor"]
    for kind <- @dom, do: assert(Vocabulary.target_field(kind) == "anchor")
    assert Vocabulary.target_field(:fill) == ["form", "anchor"]
    assert Vocabulary.target_field(:not_a_kind) == :unknown
    assert "anchor" in Vocabulary.target_fields()
  end

  describe "target/3" do
    test "an anchor of the kind the step needs" do
      for {kind, anchor} <- [
            tab: "assets.tab.archived",
            select_card: "assets.card.open",
            sort: "assets.sort.name",
            page: "assets.page",
            reveal: "assets.reveal.site",
            primary_action: "assets.primary_action",
            back: "assets.history"
          ],
          do: assert(Vocabulary.target(Surfaces, kind, {:assets, anchor}) == {:ok, :assets})
    end

    test "an unknown anchor, and one of another kind, are errors" do
      assert {:error, message} = Vocabulary.target(Surfaces, :tab, {:assets, "assets.tab.gone"})
      assert message =~ ~s(no :tab anchor "assets.tab.gone")

      assert {:error, message} = Vocabulary.target(Surfaces, :sort, {:assets, "assets.page"})
      assert message =~ "is a :page anchor, not a :sort one"
    end

    test "a back names a wizard form or a history anchor; anything else names both" do
      assert {:error, message} = Vocabulary.target(Surfaces, :back, {:assets, "assets.page"})
      assert message =~ "no form"
      assert message =~ "is a :page anchor, not a :history one"
    end

    test "an unknown surface is an error, never a pass" do
      assert {:error, _} = Vocabulary.target(Surfaces, :tab, {:nowhere, "assets.tab.archived"})
    end
  end

  describe "performs?/2" do
    defp act(type, surface, target),
      do: %{"type" => type, "surface" => surface, "target" => target}

    test "an anchored node performs the act naming its anchor, and no other" do
      node = %{
        "type" => "sort",
        "anchor" => "assets.sort.name",
        "direction" => "asc",
        "surface" => "assets"
      }

      assert Plan.performs?(node, act("sort", "assets", "assets.sort.name"))
      refute Plan.performs?(node, act("sort", "assets", "assets.sort.status"))
      refute Plan.performs?(node, act("page", "assets", "assets.sort.name"))
      refute Plan.performs?(node, act("sort", "people", "assets.sort.name"))
    end

    test "a history back acts on the surface it goes back to; a wizard back on its form" do
      history = %{
        "type" => "back",
        "to" => "assets",
        "anchor" => "assets.history",
        "surface" => "people"
      }

      assert Plan.performs?(history, act("back", "assets", "assets.history"))
      refute Plan.performs?(history, act("back", "people", "assets.history"))

      wizard = %{"type" => "back", "form" => "form.create", "surface" => "people"}
      assert Plan.performs?(wizard, act("back", "people", "form.create"))
      refute Plan.performs?(wizard, act("back", "people", "assets.history"))
    end
  end
end
