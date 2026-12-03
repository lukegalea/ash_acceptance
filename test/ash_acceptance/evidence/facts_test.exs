defmodule AshAcceptance.Evidence.FactsTest do
  @moduledoc """
  The deterministic facts, against expectations computed by hand from the
  fixture runs, with no model and no network.
  """

  use ExUnit.Case, async: true

  import AshAcceptance.Test.Evidence

  alias AshAcceptance.Compile
  alias AshAcceptance.Evidence.{Collect, Fact}

  defp facts(runs, opts \\ [world: AshAcceptance.Test.EvidenceWorld]) do
    {:ok, collected} = Collect.collect(runs, tree(), journeys())
    {collected, Compile.facts(declared(), journeys(), collected, opts)}
  end

  defp partitions(facts, id) do
    facts[id].facts
    |> Enum.map(&{&1.locale, &1.type, &1.partition})
    |> Enum.sort()
  end

  test "the fixture runs give the facts computed by hand" do
    {_collected, facts} = facts([revoke("en"), revoke("fr")])

    # AC-1 reads the deactivate step: dana's row shows Inactive (en) / Inactif
    # (fr); its expect record passed; one row of dana.
    assert partitions(facts, "OFF-1/AC-1") == [
             {"en", "cell", :in},
             {"en", "record", :in},
             {"en", "rows", :in},
             {"fr", "cell", :in},
             {"fr", "record", :in},
             {"fr", "rows", :in}
           ]

    # AC-2 reads signed_out: its expect lands_on passed.
    assert partitions(facts, "OFF-1/AC-2") == [{"en", "lands_on", :in}, {"fr", "lands_on", :in}]

    # AC-3 is French only: the French people list, no English string, "Personnes" shown.
    assert partitions(facts, "OFF-1/AC-3") == [{"fr", "text", :in}, {"fr", "untranslated", :in}]

    assert facts["OFF-1/AC-4"].facts == []
    assert Enum.all?(Map.values(facts), &(&1.coverage.missing == []))

    [cell] = Enum.filter(facts["OFF-1/AC-1"].facts, &(&1.type == "cell" and &1.locale == "fr"))
    assert cell.reason == ~s(lifecycle_status shows "Inactif")
    assert cell.step == "deactivate"
    assert cell.subject =~ ~r|^OFF-1/AC-1#0\.\d@ci-1/fr/1/deactivate$|
  end

  test "an English string on the French screen is untranslated: out" do
    {_c, facts} = facts([revoke("fr", find_a11y: a11y(~s(- heading "People" [level=1])))])
    assert {"fr", "untranslated", :out} in partitions(facts, "OFF-1/AC-3")
    [f] = Enum.filter(facts["OFF-1/AC-3"].facts, &(&1.type == "untranslated"))
    assert f.reason =~ ~s("People")
  end

  test "a row absent from a snapshot that may be paginated is unknown, not out" do
    others = for n <- 1..3, do: person("u-#{n}", "p#{n}@example.com", "Actif", "active")
    page = data_model(others, total: 40, has_more: true)
    {_c, facts} = facts([revoke("fr", deactivate_data_model: page)])

    assert {"fr", "rows", :unknown} in partitions(facts, "OFF-1/AC-1")
    assert {"fr", "cell", :unknown} in partitions(facts, "OFF-1/AC-1")
    [rows] = Enum.filter(facts["OFF-1/AC-1"].facts, &(&1.type == "rows"))
    assert rows.reason =~ "unknown, not out"
  end

  test "the same row absent from a complete listing is out" do
    complete = data_model([person("u-admin", "admin@example.com", "Actif", "active")])
    {_c, facts} = facts([revoke("fr", deactivate_data_model: complete)])
    assert {"fr", "rows", :out} in partitions(facts, "OFF-1/AC-1")
  end

  test "a failed act makes every observation of the block out; no world makes fixtures unknown" do
    {_c, facts} = facts([revoke("en", deactivate: "failed")])
    assert Enum.all?(facts["OFF-1/AC-1"].facts, &(&1.partition == :out))

    {_c, facts} = facts([revoke("en")], [])
    assert {"en", "cell", :unknown} in partitions(facts, "OFF-1/AC-1")
    assert {"en", "rows", :unknown} in partitions(facts, "OFF-1/AC-1")
  end

  test "a run that needed a retry, or a flaky step, is not evidence: its locale is uncovered" do
    retried = revoke("fr", retries: 1, run_id: "ci-2")

    flaky =
      revoke("fr",
        run_id: "ci-3",
        step_overrides: %{"deactivate" => %{attempts: 2}}
      )

    {collected, facts} = facts([revoke("en"), retried, flaky])
    reasons = for e <- collected.excluded, r <- e["reasons"], do: {e["run_id"], r["code"]}
    assert {"ci-2", "retried"} in reasons
    assert {"ci-3", "flaky"} in reasons
    assert Enum.all?(facts["OFF-1/AC-1"].facts, &(&1.locale == "en"))

    assert facts["OFF-1/AC-1"].coverage.missing == [
             "no first-attempt run of a candidate journey in locale fr"
           ]
  end

  test "a run of another tree or a stale declaration is excluded with its reason" do
    other =
      revoke("fr",
        run_id: "ci-4",
        tree: %{commit: String.duplicate("c", 40), id: String.duplicate("d", 40), clean: true}
      )

    stale = revoke("en", run_id: "ci-5", declaration_hash: String.duplicate("0", 64))
    {collected, _facts} = facts([other, stale])
    codes = for e <- collected.excluded, r <- e["reasons"], do: r["code"]
    assert "other_tree" in codes
    assert "stale_declaration" in codes
    assert collected.used == []
  end

  test "an untranslated string on a non-candidate run of the criterion's surface is a contradiction" do
    {_c, facts} = facts([revoke("fr"), browse("fr", ~s(- heading "People" [level=1]))])
    assert [c] = facts["OFF-1/AC-3"].contradiction_facts
    assert c.partition == :out
    assert c.contradiction?
    assert c.journey == "browse_people"
    # The candidate's own facts are unaffected: the contradiction is separate.
    assert {"fr", "untranslated", :in} in partitions(facts, "OFF-1/AC-3")
  end

  test "re-running gives byte-identical facts" do
    runs = [revoke("en"), revoke("fr"), browse("fr", ~s(- heading "People" [level=1]))]
    {_c, a} = facts(runs)
    {_c, b} = facts(Enum.reverse(runs))
    assert Compile.facts_json(a) == Compile.facts_json(b)

    assert :crypto.hash(:sha256, Compile.facts_json(a)) ==
             :crypto.hash(:sha256, Compile.facts_json(b))
  end

  test "atoms are addressed by run, step and key, and their ids are stable" do
    {collected, _} = facts([revoke("fr")])
    {collected2, _} = facts([revoke("fr")])

    assert collected.atoms |> Map.keys() |> Enum.sort() ==
             collected2.atoms |> Map.keys() |> Enum.sort()

    record =
      Enum.find(
        Map.values(collected.atoms),
        &(&1.key == "data_model/records/u-dana" and &1.step == "deactivate")
      )

    assert record.kind == :record
    assert record.run == "ci-1"
    assert record.locale == "fr"
    assert record.role == "tenant_admin"
    assert record.surface == "people"
    assert record.text =~ "lifecycle_status: Inactif"
    refute record.text =~ "_values"
  end

  if Code.ensure_loaded?(AshAcceptance.Rules) do
    test "ash_rules partitions the facts exactly as the compiler does" do
      others = for n <- 1..3, do: person("u-#{n}", "p#{n}@example.com", "Actif", "active")

      {_c, facts} =
        facts([
          revoke("en", deactivate: "failed"),
          revoke("fr", deactivate_data_model: data_model(others, total: 40, has_more: true)),
          browse("fr", ~s(- heading "People" [level=1]))
        ])

      all = facts |> Map.values() |> Enum.flat_map(&(&1.facts ++ &1.contradiction_facts))
      assert Enum.any?(all, &(&1.partition == :in))
      assert Enum.any?(all, &(&1.partition == :out))
      assert Enum.any?(all, &(&1.partition == :unknown))

      {:ok, by_rules} = AshAcceptance.Rules.partition(all)

      for p <- [:in, :out, :unknown] do
        expected = for(%Fact{partition: ^p, subject: s} <- all, do: s) |> Enum.sort()
        assert by_rules |> Map.fetch!(p) |> Enum.map(&to_string/1) |> Enum.sort() == expected
      end
    end
  end
end
