defmodule AshAcceptance.PacketTest do
  use ExUnit.Case, async: true

  alias AshAcceptance.{Candidate, Compile, Packet, Specs}
  alias AshAcceptance.Test.CheckSpec

  test "the HTML packet includes every criterion, its reproduction reference and a verifiable manifest" do
    {:ok, declared} = Specs.declared([CheckSpec])

    {:ok, candidate} =
      Compile.run(declared, %{}, [],
        tree: %{commit: String.duplicate("a", 40), id: String.duplicate("b", 40)},
        checks: [%{"id" => "CHECK-1/AC-1", "suite" => "unit", "status" => "passed"}]
      )

    assert Candidate.verify(candidate) == :ok
    assert {:ok, packet} = Packet.build(candidate, declared, %{}, [], [])
    assert packet.html =~ "CHECK-1/AC-1"
    assert packet.html =~ "the unit suite runs"
    assert packet.html =~ "test/check_test.exs::the host test"
    assert packet.html =~ "A host check is recorded"
    assert packet.html =~ "Run the unit suite and inspect the named test result."
    assert packet.html =~ "This unit check does not exercise the browser journey."

    assert [%{"not_met" => "This unit check does not exercise the browser journey."}] =
             packet.manifest["criteria"]

    assert packet.manifest["candidate_sha256"] == candidate.digest
    assert Packet.verify(packet) == :ok
  end

  test "the packet refuses a candidate built from a different criterion declaration" do
    {:ok, declared} = Specs.declared([CheckSpec])

    {:ok, candidate} =
      Compile.run(declared, %{}, [],
        tree: %{commit: String.duplicate("a", 40), id: String.duplicate("b", 40)},
        checks: [%{"id" => "CHECK-1/AC-1", "suite" => "unit", "status" => "passed"}]
      )

    changed_candidate =
      Candidate.build(%{
        tree: candidate.tree,
        criteria: Enum.map(candidate.criteria, &Map.put(&1, "hash", String.duplicate("c", 64))),
        runs: candidate.runs,
        excluded: candidate.excluded,
        versions: candidate.versions,
        atoms: candidate.atoms
      })

    assert {:error, "candidate criterion CHECK-1/AC-1 differs from its current declaration"} =
             Packet.build(changed_candidate, declared, %{}, [], [])
  end
end
