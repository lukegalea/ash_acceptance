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

  defp compile(attestation) do
    {:ok, judge} = Judge.load(StubJudge.config(ledger: [pid: self()]))

    {:ok, candidate} =
      Compile.run(declared(), journeys(), [revoke("en"), revoke("fr")],
        tree: tree(),
        judge: judge,
        world: @world,
        attestations: %{@id => attestation}
      )

    Enum.find(candidate.criteria, &(&1["id"] == @id))
  end

  test "an attestation naming who attests settles it" do
    c = compile(%{"by" => "qa"})
    assert c["verdict"] == "attested"
    assert c["reasons"] == ["attested by qa"]
  end

  test "an attestation for the criterion's version settles it" do
    c = compile(%{"by" => "qa", "version" => 1})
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
        {"is for other wording", %{"by" => "qa", "wording_hash" => String.duplicate("0", 64)},
         "is for other wording"},
        {"is not a map", "qa", "is not a map"}
      ] do
    test "an attestation that #{label} is set aside, and the criterion is insufficient" do
      c = compile(unquote(Macro.escape(attestation)))

      assert c["verdict"] == "insufficient"
      assert Enum.any?(c["reasons"], &String.contains?(&1, unquote(reason)))
      assert {[%{"id" => @id}], []} = Gate.assess([c], %{})
    end
  end
end
