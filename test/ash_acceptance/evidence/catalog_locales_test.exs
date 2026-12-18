defmodule AshAcceptance.Evidence.CatalogLocalesTest do
  @moduledoc """
  A run's locale read from the catalog it is filed in (the spec's
  `gettext_locales:`): a `fr` run against catalogs that file French as
  `fr_CA` (`AshAcceptance.Test.CaGettext`, which also holds an empty msgstr
  and a msgid with two contexts).
  """

  use ExUnit.Case, async: true

  import Spark.Test
  import AshAcceptance.Test.Evidence
  import AshAcceptance.Test.SpecSource

  alias AshAcceptance.{Compile, Specs}
  alias AshAcceptance.Evidence.Collect

  @mapped ~s|AshAcceptance.Test.CaGettext,\n    gettext_locales: [fr: "fr_CA"]|

  defp french(msgid) do
    """
    as :tenant_admin
    act open: :people
    locale :fr
    observe do
      untranslated :none
      text includes: [t(#{inspect(msgid)}, domain: "a2ui_metadata")]
    end
    """
  end

  defp facts(gettext, runs, msgid \\ "People") do
    module = fresh(__MODULE__)
    compile(module(module, criterion(french(msgid)), gettext: gettext))
    {:ok, declared} = Specs.declared([module])
    {:ok, collected} = Collect.collect(runs, tree(), journeys())

    Compile.facts(declared, journeys(), collected, world: AshAcceptance.Test.EvidenceWorld)[
      "OFF-1/AC-1"
    ].facts
    |> Map.new(&{&1.type, {&1.partition, &1.reason}})
  end

  defp showing(text), do: [revoke("fr", find_a11y: a11y(text))]

  test "with the locale mapped, a fr run reads fr_CA's translations" do
    facts = facts(@mapped, [revoke("fr")])

    assert {:in, _} = facts["text"]
    assert {:in, reason} = facts["untranslated"]
    assert reason =~ "fr (catalog fr_CA)"
  end

  test "with the locale mapped, English on the French screen is still untranslated" do
    facts = facts(@mapped, showing(~s(- heading "People" [level=1])))

    assert {:out, reason} = facts["untranslated"]
    assert reason =~ ~s("People")
  end

  test "a msgid with an empty msgstr in the mapped catalog, shown as it is, is untranslated" do
    facts = facts(@mapped, showing(~s(- heading "From a vendor's quote" [level=1])))

    assert {:out, reason} = facts["untranslated"]
    assert reason =~ ~s("From a vendor's quote")
  end

  test "a msgid with two translations by context is unknown for t(), never a guess" do
    facts = facts(@mapped, [revoke("fr")], "Apply")

    assert {:unknown, reason} = facts["text"]
    assert reason =~ "has no fr (catalog fr_CA) translation (or more than one, by context)"
  end

  test "a msgid translated under every context, shown as it is, is untranslated" do
    facts = facts(@mapped, showing(~s(- button "Apply")), "People")

    assert {:out, reason} = facts["untranslated"]
    assert reason =~ ~s("Apply")
  end

  test "unmapped, a locale the catalogs do not hold is unknown, where it read as a vacuous in" do
    facts = facts("AshAcceptance.Test.CaGettext", [revoke("fr")])

    assert {:unknown, reason} = facts["text"]
    assert reason =~ "has no fr translation"
    assert {:unknown, reason} = facts["untranslated"]
    assert reason =~ "no fr locale"
  end

  describe "the option is checked" do
    for value <- [~s|[fr: 1]|, ~s|[fr: :fr_CA]|, ~s|[fr: %{a: 1}]|, ~s|["fr", "fr_CA"]|] do
      test "gettext_locales: #{value} is refused, naming the option" do
        source =
          module(fresh(__MODULE__), criterion(french("People")),
            gettext: "AshAcceptance.Test.CaGettext,\n    gettext_locales: #{unquote(value)}"
          )

        error = catch_error(compile(source))
        assert Exception.message(error) =~ "gettext_locales"
      end
    end

    defp verifier_errors(gettext) do
      module = fresh(__MODULE__)

      case dsl_errors(do: compile(module(module, criterion(french("People")), gettext: gettext))) do
        [{^module, errors}] -> Enum.map(errors, & &1.message)
        [] -> []
      end
    end

    test "a target the catalogs do not hold, or the source locale, is a verifier error" do
      assert [typo] =
               verifier_errors(
                 ~s|AshAcceptance.Test.CaGettext,\n    gettext_locales: [fr: "fr_Ca"]|
               )

      assert typo =~ ~s|gettext_locales: fr: "fr_Ca" is not a locale of the catalogs|

      assert [source] =
               verifier_errors(~s|AshAcceptance.Test.CaGettext,\n    gettext_locales: [fr: "en"]|)

      assert source =~ "is the source locale"

      assert [] = verifier_errors(@mapped)
    end
  end
end
