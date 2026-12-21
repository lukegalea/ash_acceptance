defmodule AshAcceptance.Evidence.UntranslatedExceptTest do
  @moduledoc """
  `untranslated :none, except: [msgid]`: user-authored data shown verbatim that
  happens to equal a catalog msgid is not untranslated text, and the exemption is
  listed in the criterion's reasons (and the packet), and a stale one is not a pass.
  """

  use ExUnit.Case, async: true

  import AshAcceptance.Test.Evidence
  import AshAcceptance.Test.SpecSource

  alias AshAcceptance.{Candidate, Compile, Packet, Specs}
  alias AshAcceptance.Evidence.Collect

  @gettext ~s|AshAcceptance.Test.CaGettext,\n    gettext_locales: [fr: "fr_CA"]|

  # French, so a msgid shown as it is ("Inactive", "People") is untranslated text.
  # One `observe` block, or a list of observations, each in a block of its own.
  defp body(untranslated) do
    blocks =
      untranslated
      |> List.wrap()
      |> Enum.map_join("\n", fn observation -> "observe do\n  #{observation}\nend" end)

    """
    deterministic true
    as :tenant_admin
    act open: :people
    locale :fr
    #{blocks}
    """
  end

  defp declared_with(untranslated) do
    module = fresh(__MODULE__)
    compile(module(module, criterion(body(untranslated)), gettext: @gettext))
    {:ok, declared} = Specs.declared([module])
    declared
  end

  # The French people page, plus `shown` as it is: a user's own words (a string), or a
  # snapshot line of its own (`{:line, ~s|- button "Inactive"|}`), interface text.
  defp runs(shown) do
    lines =
      Enum.map_join(shown, "\n", fn
        {:line, line} -> line
        text -> ~s|- text: "#{text}"|
      end)

    [revoke("fr", find_a11y: a11y("#{people_text("fr")}\n#{lines}"))]
  end

  defp facts(untranslated, shown) do
    declared = declared_with(untranslated)
    {:ok, collected} = Collect.collect(runs(shown), tree(), journeys())

    Compile.facts(declared, journeys(), collected, world: AshAcceptance.Test.EvidenceWorld)[
      "OFF-1/AC-1"
    ]
  end

  defp verdict(untranslated, shown) do
    declared = declared_with(untranslated)

    {:ok, candidate} =
      Compile.run(declared, journeys(), runs(shown),
        tree: tree(),
        judge: nil,
        world: AshAcceptance.Test.EvidenceWorld
      )

    {declared, candidate, Enum.find(candidate.criteria, &(&1["id"] == "OFF-1/AC-1"))}
  end

  defp untranslated_fact(%{facts: facts}), do: Enum.find(facts, &(&1.type == "untranslated"))

  test "without except:, a msgid shown as it is is untranslated" do
    f = untranslated_fact(facts("untranslated :none", ["Inactive"]))

    assert f.partition == :out
    assert f.reason =~ ~s|untranslated in fr (catalog fr_CA): ["Inactive"]|
    assert f.exempted == nil
  end

  test "an exempted msgid is not untranslated, and the fact says what it exempted" do
    f = untranslated_fact(facts(~s|untranslated :none, except: ["Inactive"]|, ["Inactive"]))

    assert f.partition == :in
    assert f.reason =~ ~s|same wording is exempted too: ["Inactive"]|
    assert f.exempted == ["Inactive"]
  end

  test "a msgid that is not exempted still fails, beside one that is" do
    f =
      untranslated_fact(
        facts(~s|untranslated :none, except: ["Inactive"]|, ["Inactive", "Deactivate"])
      )

    assert f.partition == :out
    assert f.reason =~ ~s|untranslated in fr (catalog fr_CA): ["Deactivate"]|
    assert f.reason =~ ~s|same wording is exempted too: ["Inactive"]|
  end

  test "a listed string is exempt wherever it is shown: interface text with the same wording too" do
    # "Inactive" is data in a row's text and the label of a button: one string to the check.
    shown = ["Inactive", {:line, ~s|- button "Inactive"|}]
    only_chrome = [{:line, ~s|- button "Inactive"|}]

    for shown <- [shown, only_chrome] do
      f = untranslated_fact(facts(~s|untranslated :none, except: ["Inactive"]|, shown))

      assert f.partition == :in
      assert f.exempted == ["Inactive"]
      assert f.reason =~ "matched by text, so interface text with the same wording"
    end

    {_declared, _candidate, c} =
      verdict(~s|untranslated :none, except: ["Inactive"]|, only_chrome)

    assert c["verdict"] == "met"

    assert Enum.any?(
             c["reasons"],
             &(&1 =~ "matches by text, so any interface string with the same text" and
                 &1 =~ ~s|["Inactive"]|)
           )
  end

  test "a listed string that is shown but is not an untranslated msgid exempts nothing: stale" do
    # "Quarterly notes" is no msgid, so listing it hides nothing; "Inactive" does.
    f =
      facts(
        ~s|untranslated :none, except: ["Inactive", "Quarterly notes"]|,
        ["Inactive", "Quarterly notes"]
      )

    assert untranslated_fact(f).exempted == ["Inactive"]
    assert %{exemptions: [%{"exempted" => ["Inactive"], "stale" => ["Quarterly notes"]}]} = f

    {_declared, _candidate, c} =
      verdict(~s|untranslated :none, except: ["Quarterly notes"]|, ["Quarterly notes"])

    assert c["verdict"] == "insufficient"

    assert Enum.any?(
             c["reasons"],
             &(&1 =~ "stale exemption" and &1 =~ ~s|["Quarterly notes"]|)
           )
  end

  test "the exemption applies to its observation only" do
    f =
      facts(
        """
        untranslated :none, except: ["Inactive"]
        text includes: [t("People", domain: "a2ui_metadata")]
        """,
        ["Inactive"]
      )

    assert %{exemptions: [%{"exempted" => ["Inactive"], "stale" => []}]} = f
    assert Enum.find(f.facts, &(&1.type == "text")).exempted == nil
  end

  test "an exemption does not reach another untranslated observation of the criterion" do
    # Two observations over one untranslated string; only the first lists it.
    {_declared, _candidate, c} =
      verdict([~s|untranslated :none, except: ["Inactive"]|, "untranslated :none"], ["Inactive"])

    assert [exempt, plain] =
             c["facts"]
             |> Enum.filter(&(&1["type"] == "untranslated" and &1["block"] in [0, 1]))
             |> Enum.sort_by(& &1["block"])

    assert exempt["partition"] == "in"
    assert exempt["exempted"] == ["Inactive"]
    assert plain["partition"] == "out"
    assert plain["reason"] =~ ~s|untranslated in fr (catalog fr_CA): ["Inactive"]|
    refute Map.has_key?(plain, "exempted")
    assert c["verdict"] == "not_met"
  end

  describe "the criterion's verdict" do
    test "met, with the exemption in its reasons" do
      {_declared, _candidate, c} =
        verdict(~s|untranslated :none, except: ["Inactive"]|, ["Inactive"])

      assert c["verdict"] == "met"

      assert Enum.any?(
               c["reasons"],
               &(&1 =~ ~s|untranslated (0.0): exempted by the spec| and
                   &1 =~ ~s|["Inactive"]|)
             )

      assert [%{"exempted" => ["Inactive"], "stale" => []}] = c["exemptions"]
    end

    test "a listed string that exempted nothing is stale: insufficient, never met" do
      {_declared, _candidate, c} =
        verdict(~s|untranslated :none, except: ["Ghost", "Inactive"]|, ["Inactive"])

      assert c["verdict"] == "insufficient"

      assert Enum.any?(
               c["reasons"],
               &(&1 =~ "stale exemption" and &1 =~ ~s|["Ghost"]| and not (&1 =~ "Inactive"))
             )

      assert Enum.any?(
               c["reasons"],
               &(&1 =~ "exempted by the spec" and &1 =~ "Inactive")
             )
    end

    test "a stale exemption is named even when untranslated text makes it not_met" do
      {_declared, _candidate, c} =
        verdict(~s|untranslated :none, except: ["Ghost"]|, ["Deactivate"])

      assert c["verdict"] == "not_met"
      assert Enum.any?(c["reasons"], &(&1 =~ ~s|["Deactivate"]|))
      assert Enum.any?(c["reasons"], &(&1 =~ "stale exemption" and &1 =~ ~s|["Ghost"]|))
    end

    test "without except:, the reasons and candidate keep their shape" do
      {_declared, candidate, c} = verdict("untranslated :none", [])

      assert c["verdict"] == "met"
      refute Map.has_key?(c, "exemptions")
      refute Enum.any?(c["facts"], &Map.has_key?(&1, "exempted"))
      assert Candidate.verify(candidate) == :ok
    end

    test "the packet lists the exempted and the stale strings, verbatim" do
      {declared, candidate, _c} =
        verdict(~s|untranslated :none, except: ["Ghost", "Inactive"]|, ["Inactive"])

      assert {:ok, packet} =
               Packet.build(candidate, declared, journeys(), runs(["Inactive"]), [])

      assert packet.html =~ "matches by text, so any interface string"
      assert packet.html =~ "[&quot;Inactive&quot;]"
      assert packet.html =~ "stale exemption"
      assert packet.html =~ "[&quot;Ghost&quot;]"
    end
  end

  describe "except: is checked when the module compiles" do
    defp message(untranslated) do
      error =
        assert_raise Spark.Error.DslError, fn ->
          compile(module(fresh(__MODULE__), criterion(body(untranslated)), gettext: @gettext))
        end

      Exception.message(error)
    end

    for {value, why} <- [
          {~s|"Coverage"|, "a string"},
          {~s|[]|, "an empty list"},
          {~s|[:coverage]|, "an atom"},
          {~s|["Coverage", ""]|, "an empty string"},
          {~s|["Coverage", "  "]|, "a blank string"},
          {~s|["Coverage", 1]|, "a number"}
        ] do
      test "except: #{value} (#{why}) is refused with the shape it needs" do
        message = message("untranslated :none, except: #{unquote(value)}")

        assert message =~ "except: must be a non-empty list of non-empty msgid strings"
        assert message =~ "OFF-1/AC-1"
      end
    end

    test "a string listed twice is refused" do
      assert message(~s|untranslated :none, except: ["Notice", "Coverage", "Notice"]|) =~
               ~s|lists a msgid twice (["Notice"])|
    end
  end
end
