defmodule AshAcceptance.Evidence.CatalogLocalesTest do
  @moduledoc """
  A run's locale read from the catalog it is filed in (the spec's
  `gettext_locales:`): a `fr` run against catalogs that file French as
  `fr_CA`.
  """

  use ExUnit.Case, async: true

  import AshAcceptance.Test.Evidence
  import AshAcceptance.Test.SpecSource

  alias AshAcceptance.{Compile, Specs}
  alias AshAcceptance.Evidence.Collect

  @french """
  as :tenant_admin
  act open: :people
  locale :fr
  observe do
    untranslated :none
    text includes: [t("People", domain: "a2ui_metadata")]
  end
  """

  defp facts(gettext, runs) do
    module = fresh(__MODULE__)
    compile(module(module, criterion(@french), gettext: gettext))
    {:ok, declared} = Specs.declared([module])
    {:ok, collected} = Collect.collect(runs, tree(), journeys())

    Compile.facts(declared, journeys(), collected, world: AshAcceptance.Test.EvidenceWorld)[
      "OFF-1/AC-1"
    ].facts
    |> Map.new(&{&1.type, {&1.partition, &1.reason}})
  end

  test "with the locale mapped, a fr run reads fr_CA's translations" do
    facts =
      facts(~s|AshAcceptance.Test.CaGettext,\n    gettext_locales: [fr: "fr_CA"]|, [revoke("fr")])

    assert {:in, _} = facts["text"]
    assert {:in, _} = facts["untranslated"]
  end

  test "with the locale mapped, English on the French screen is still untranslated" do
    facts =
      facts(~s|AshAcceptance.Test.CaGettext,\n    gettext_locales: [fr: "fr_CA"]|, [
        revoke("fr", find_a11y: a11y(~s(- heading "People" [level=1])))
      ])

    assert {:out, reason} = facts["untranslated"]
    assert reason =~ ~s("People")
  end

  test "unmapped, a locale with no catalog is unknown, never every msgid untranslated" do
    facts = facts("AshAcceptance.Test.CaGettext", [revoke("fr")])

    assert {:unknown, reason} = facts["text"]
    assert reason =~ "has no fr translation"
    assert {:unknown, reason} = facts["untranslated"]
    assert reason =~ "no fr locale"
  end
end
