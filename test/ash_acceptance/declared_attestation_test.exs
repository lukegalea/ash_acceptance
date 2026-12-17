defmodule AshAcceptance.DeclaredAttestationTest do
  @moduledoc """
  A declared `attested` criterion is settled only by an attestation that names who
  attests and, when it names a version, is for the criterion's version. Anything else
  is set aside with the reason, and the criterion stays insufficient.
  """

  use ExUnit.Case, async: true

  import AshAcceptance.Test.Evidence

  alias AshAcceptance.{Compile, Gate, Judge}
  alias AshAcceptance.Test.StubJudge

  @world AshAcceptance.Test.EvidenceWorld
  @id "OFF-1/AC-4"
  # Computed at compile time: the module-level case list below is data.
  @hash AshAcceptance.Compile.wording_hash(
          AshAcceptance.Test.Evidence.declared()[@id].ir["wording"]
        )

  # The wording hash of the criterion as declared, what a real entry binds.
  defp hash, do: Compile.wording_hash(declared()[@id].ir["wording"])

  defp compile(attestation, opts \\ []) do
    {:ok, judge} = Judge.load(StubJudge.config(ledger: [pid: self()]))

    {:ok, candidate} =
      Compile.run(
        declared(),
        journeys(),
        [revoke("en"), revoke("fr")],
        Keyword.merge(
          [tree: tree(), judge: judge, world: @world, attestations: %{@id => attestation}],
          opts
        )
      )

    Enum.find(candidate.criteria, &(&1["id"] == @id))
  end

  test "an attestation bound to the version and wording settles it" do
    c = compile(%{"by" => "qa", "version" => 1, "wording_hash" => hash()})
    assert c["verdict"] == "attested"
    assert c["reasons"] == ["attested by qa"]
    assert c["attestation"]["wording_hash"] == hash()
  end

  test "an attestation dated before the compile settles it" do
    c =
      compile(
        %{
          "by" => "qa",
          "version" => 1,
          "wording_hash" => hash(),
          "at" => "2026-01-01T00:00:00Z"
        },
        now: ~U[2026-06-01 00:00:00Z]
      )

    assert c["verdict"] == "attested"
  end

  for {label, attestation, reason} <- [
        {"names no attester", %{"at" => "2026-12-01T00:00:00Z"}, "names no attester"},
        {"names a blank attester", %{"by" => "  "}, "names no attester"},
        {"names a nil attester", %{by: nil, note: "signed on paper"}, "names no attester"},
        {"is for another version", %{"by" => "qa", "version" => 2},
         "is for version 2, not version 1"},
        {"names a version that is not a number", %{"by" => "qa", "version" => "1"},
         "names no version"},
        {"names no version", %{"by" => "qa"}, "names no version"},
        {"names no wording hash", %{"by" => "qa", "version" => 1}, "names no wording hash"},
        {"names a wording hash that is not text",
         %{"by" => "qa", "version" => 1, "wording_hash" => 7}, "names no wording hash"},
        {"is for other wording",
         %{"by" => "qa", "version" => 1, "wording_hash" => String.duplicate("0", 64)},
         "is for other wording"},
        {"names a time that is not ISO8601",
         %{"by" => "qa", "version" => 1, "wording_hash" => @hash, "at" => "yesterday"},
         "does not read as ISO8601"},
        {"names a time that is not text",
         %{"by" => "qa", "version" => 1, "wording_hash" => @hash, "at" => 5},
         "does not read as ISO8601"},
        {"is not a map", "qa", "is not a map"}
      ] do
    test "an attestation that #{label} is set aside, and the criterion is insufficient" do
      c = compile(unquote(Macro.escape(attestation)))

      assert c["verdict"] == "insufficient"
      assert Enum.any?(c["reasons"], &String.contains?(&1, unquote(reason)))
      assert {[%{"id" => @id}], []} = Gate.assess([c], %{})
    end
  end

  test "an attestation dated after the compile is set aside" do
    c =
      compile(
        %{
          "by" => "qa",
          "version" => 1,
          "wording_hash" => hash(),
          "at" => "2026-12-01T00:00:00Z"
        },
        now: ~U[2026-01-01 00:00:00Z]
      )

    assert c["verdict"] == "insufficient"
    assert Enum.any?(c["reasons"], &String.contains?(&1, "dated after the compile"))
  end

  # The time the compile runs at comes from `now:`, once: an attestation dated
  # after it does not apply even when a judge would not otherwise be needed.
  test "an attestation dated before a later compile applies, and no judge is needed" do
    {:ok, judge} = Judge.load(StubJudge.config(ledger: [pid: self()]))

    {:ok, candidate} =
      Compile.run(declared(), journeys(), [revoke("en"), revoke("fr")],
        tree: tree(),
        judge: judge,
        world: @world,
        attestations: %{@id => %{"by" => "qa", "version" => 1, "wording_hash" => @hash}},
        now: ~U[2030-01-01 00:00:00Z]
      )

    c = Enum.find(candidate.criteria, &(&1["id"] == @id))
    assert c["verdict"] == "attested"
  end

  test "an entry whose at is not text is set aside, and does not crash the plan check" do
    c =
      compile(%{"by" => "qa", "version" => 1, "wording_hash" => @hash, "at" => %{"year" => 2026}})

    assert c["verdict"] == "insufficient"
    assert Enum.any?(c["reasons"], &String.contains?(&1, "does not read as ISO8601"))
  end
end
