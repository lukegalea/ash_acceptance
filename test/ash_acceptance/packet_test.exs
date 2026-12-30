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

  describe "the band table" do
    defp packet_with_judge(judge) do
      {:ok, declared} = Specs.declared([CheckSpec])

      {:ok, candidate} =
        Compile.run(declared, %{}, [],
          tree: %{commit: String.duplicate("a", 40), id: String.duplicate("b", 40)},
          checks: [%{"id" => "CHECK-1/AC-1", "suite" => "unit", "status" => "passed"}]
        )

      candidate =
        Candidate.build(%{
          tree: candidate.tree,
          criteria: candidate.criteria,
          runs: candidate.runs,
          excluded: candidate.excluded,
          versions: Map.put(candidate.versions, "judge", judge),
          atoms: candidate.atoms
        })

      {:ok, packet} = Packet.build(candidate, declared, %{}, [], [])
      packet
    end

    @table %{
      "version" => "bt-1",
      "certified_by" => "Hari <hsubramaniam>",
      "certified_at" => "2026-12-18T10:00:00Z",
      "family" => "stub",
      "min_confidence" => 0.5
    }

    test "a certified table is named in the header and pinned by the manifest" do
      packet = packet_with_judge(%{"band_table" => "bt-1", "band_table_certification" => @table})

      assert packet.html =~
               "<strong>Band table bt-1</strong>, certified by Hari &lt;hsubramaniam&gt; " <>
                 "at 2026-12-18T10:00:00Z for model family stub, at verdict confidence 0.5 or more."

      assert packet.manifest["band_table"] == @table
      assert Packet.verify(packet) == :ok
    end

    test "a certified table that states no minimum confidence is said to admit nothing" do
      packet =
        packet_with_judge(%{
          "band_table" => "bt-1",
          "band_table_certification" => %{@table | "min_confidence" => nil}
        })

      assert packet.html =~ "it states no minimum verdict confidence, so it admits nothing"
    end

    test "with no certified table the header says every judged result is review" do
      packet = packet_with_judge(%{"band_table" => nil, "band_table_certification" => nil})

      assert packet.html =~
               "<strong>No certified band table.</strong> Every judged result is review"

      assert packet.manifest["band_table"] == nil
    end

    test "a candidate compiled before the certification was recorded still names its table" do
      packet = packet_with_judge(%{"band_table" => "bt-old"})

      assert packet.html =~
               "<strong>Band table bt-old</strong> (who certified it was not recorded"

      refute packet.html =~ "No certified band table"
      assert packet.manifest["band_table"] == %{"version" => "bt-old"}
    end

    test "nothing judged, nothing said" do
      packet = packet_with_judge(nil)
      refute packet.html =~ "band-table"
    end
  end
end
