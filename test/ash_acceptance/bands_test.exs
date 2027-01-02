defmodule AshAcceptance.BandsTest do
  @moduledoc """
  The band table: what a model's answer needs before it is admitted as a fact,
  and the file a person certifies one with. Every case here is one a host
  could get wrong into a false `met`.
  """

  use ExUnit.Case, async: true

  alias AshAcceptance.Bands

  @table %Bands{
    version: "bt-1",
    certified_by: "Hari (hsubramaniam)",
    family: "stub",
    min_confidence: 0.5
  }
  @sure [confidence: 0.9]
  @now ~U[2026-12-18 12:00:00Z]

  defp decided(id, answer, p) do
    rest = (1 - p) / 2

    %{
      id => %{
        answer: answer,
        probabilities:
          Map.new(~w(supports contradicts irrelevant), &{&1, if(&1 == answer, do: p, else: rest)})
      }
    }
  end

  describe "band/5" do
    test "with no table, a supports at 0.999 citing a shortlisted atom is review" do
      assert Bands.band("supports", ["A1"], decided("A1", "supports", 0.999), nil) ==
               {:review, nil, nil}
    end

    test "a table that does not name who certified it is no table" do
      for by <- [nil, "", "   "] do
        table = %Bands{version: "bt-1", certified_by: by}
        refute Bands.certified?(table)
        assert Bands.band("supports", ["A1"], %{}, table) == {:review, nil, nil}
        assert Bands.record(table) == nil
      end

      refute Bands.certified?(%Bands{version: "", certified_by: "qa"})
    end

    test "a certified table admits supports or contradicts citing a shortlisted atom, with its version" do
      assert Bands.band("supports", ["A1"], decided("A1", "supports", 0.9), @table, @sure) ==
               {:admitted, "bt-1", nil}

      assert Bands.band("contradicts", ["A1"], decided("A1", "contradicts", 0.9), @table, @sure) ==
               {:admitted, "bt-1", nil}
    end

    test "stage 3 answering the opposite at 0.5 or more for a cited atom holds the verdict back" do
      assert Bands.band("supports", ["A1"], decided("A1", "contradicts", 0.5), @table, @sure) ==
               {:review, nil, nil}

      assert Bands.band("contradicts", ["A1"], decided("A1", "supports", 0.7), @table, @sure) ==
               {:review, nil, nil}

      # Just under, it does not.
      assert Bands.band("supports", ["A1"], decided("A1", "contradicts", 0.49), @table, @sure) ==
               {:admitted, "bt-1", nil}

      # One disagreeing cited atom among agreeing ones is enough.
      decisions = Map.merge(decided("A1", "supports", 0.9), decided("A2", "contradicts", 0.6))
      assert Bands.band("supports", ["A1", "A2"], decisions, @table, @sure) == {:review, nil, nil}
    end

    test "no citation, never_admit and insufficient are never admitted" do
      assert Bands.band("supports", [], %{}, @table, @sure) == {:review, nil, nil}

      assert Bands.band("supports", ["A1"], decided("A1", "supports", 0.9), @table,
               never_admit: true,
               confidence: 0.9
             ) == {:review, nil, nil}

      assert Bands.band("insufficient", ["A1"], %{}, @table, @sure) == {:insufficient, nil, nil}
    end
  end

  describe "the minimum verdict confidence" do
    defp admit(table, opts), do: Bands.band("supports", ["A1"], %{}, table, opts)

    test "a verdict at the minimum is admitted, one below it is a person's" do
      assert admit(@table, confidence: 0.5) == {:admitted, "bt-1", nil}

      assert admit(@table, confidence: 0.4999) ==
               {:review, nil,
                "the model's confidence 0.4999 is below the minimum 0.5 of band table bt-1"}

      assert {:review, nil, _why} =
               Bands.band("contradicts", ["A1"], %{}, @table, confidence: 0.4999)

      assert admit(%{@table | min_confidence: 1}, confidence: 1.0) == {:admitted, "bt-1", nil}
    end

    test "a missing, nil, non-numeric or out-of-range confidence is a person's" do
      for opts <- [
            []
            | Enum.map([nil, "0.99", :high, true, [0.9], -0.1, 1.01, 97], &[confidence: &1])
          ] do
        assert {:review, nil, why} = admit(@table, opts), inspect(opts)
        assert why =~ "no usable confidence"
        assert why =~ "band table bt-1"
      end
    end

    test "a certified table that states no usable minimum admits nothing, at any confidence" do
      for min <- [nil, "0.5", :low, true, 0, 0.0, -1, 1.01] do
        table = %{@table | min_confidence: min}
        assert Bands.certified?(table)
        assert {:review, nil, why} = admit(table, confidence: 1.0), inspect(min)
        assert why =~ "band table bt-1 states no usable minimum verdict confidence"
        # What a candidate records says it stated none.
        assert %{"min_confidence" => nil} = Bands.record(table)
      end
    end

    test "with no certified table the confidence changes nothing" do
      for opts <- [[], [confidence: 1.0], [confidence: 0.1]] do
        assert admit(nil, opts) == {:review, nil, nil}
      end
    end
  end

  describe "the band table file" do
    setup do
      dir =
        Path.join(System.tmp_dir!(), "ash_acceptance_bands_#{System.unique_integer([:positive])}")

      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)
      %{path: Path.join(dir, "bands.json")}
    end

    defp valid,
      do: %{
        "version" => "bt-1",
        "certified_by" => "Hari (hsubramaniam)",
        "certified_at" => "2026-12-18T10:00:00Z",
        "family" => "anthropic/claude-haiku-5.5",
        "min_confidence" => 0.5
      }

    test "reads a certified table, and records exactly what it says", %{path: path} do
      File.write!(path, Jason.encode!(valid()))
      assert {:ok, table} = Bands.load(path, now: @now)
      assert Bands.certified?(table)
      assert Bands.record(table) == valid()
      assert Bands.to_json(table) == valid()

      # instrument is optional, and recorded only when named.
      named = Map.put(valid(), "instrument", "chat-completions")
      File.write!(path, Jason.encode!(named))
      assert {:ok, %Bands{instrument: "chat-completions"} = table} = Bands.load(path, now: @now)
      assert Bands.record(table) == named
      assert Bands.to_json(table) == named

      # certified_at is optional.
      File.write!(path, Jason.encode!(Map.delete(valid(), "certified_at")))
      assert {:ok, %Bands{certified_at: nil}} = Bands.load(path, now: @now)
    end

    test "every file that is not exactly a certified table refuses, naming why", %{path: path} do
      cases = [
        {Map.delete(valid(), "version"), "must name its version"},
        {Map.put(valid(), "version", " "), "must name its version"},
        {Map.delete(valid(), "certified_by"), "must name who certified it"},
        {Map.put(valid(), "certified_by", ""), "must name who certified it"},
        {Map.delete(valid(), "family"), "must name the model family"},
        {Map.put(valid(), "certified_at", "2026-12-18T12:00:01Z"), "is later than now"},
        {Map.put(valid(), "certified_at", "yesterday"), "does not read as an ISO8601"},
        {Map.put(valid(), "certified_at", nil), "certified_at must be text"},
        {Map.put(valid(), "version", 1), "version must be text"},
        {Map.put(valid(), "admit_at", "0.5"), ~s(names "admit_at")},
        {Map.put(valid(), "version", " bt-1"), "must be one word"},
        {Map.put(valid(), "version", "bt 1"), "must be one word"},
        {Map.put(valid(), "version", "\u200B"), "must be one word"},
        {Map.put(valid(), "family", "claude haiku"), "must be one word"},
        {Map.put(valid(), "instrument", "chat completions"), "must be one word"},
        {Map.put(valid(), "instrument", ""), "must be one word"},
        {Map.put(valid(), "instrument", nil), "instrument must be text"},
        {Map.put(valid(), "certified_by", "Hari "), "must be one line of text"},
        {Map.put(valid(), "certified_by", "Hari\nash_acceptance.certify: 9 met"),
         "must be one line of text"},
        {Map.put(valid(), "certified_by", "Hari\u200B"), "must be one line of text"},
        {Map.put(valid(), "certified_at", "0000-01-01T00:00:00Z"), "does not read as an ISO8601"},
        {Map.put(valid(), "certified_at", "2026-12-18 10:00:00Z"), "does not read as an ISO8601"},
        {Map.put(valid(), "certified_at", "2026-12-18T10:00:00"), "does not read as an ISO8601"},
        {Map.delete(valid(), "min_confidence"), "must state the minimum verdict confidence"},
        {Map.put(valid(), "min_confidence", nil), "greater than 0 and at most 1"},
        {Map.put(valid(), "min_confidence", "0.5"), "greater than 0 and at most 1"},
        {Map.put(valid(), "min_confidence", true), "greater than 0 and at most 1"},
        {Map.put(valid(), "min_confidence", 0), "greater than 0 and at most 1"},
        {Map.put(valid(), "min_confidence", -0.5), "greater than 0 and at most 1"},
        {Map.put(valid(), "min_confidence", 50), "greater than 0 and at most 1"},
        {[valid()], "must be a JSON object"}
      ]

      for {json, why} <- cases do
        File.write!(path, Jason.encode!(json))
        assert {:error, reason} = Bands.load(path, now: @now), inspect(json)
        assert reason =~ why, "#{inspect(json)}: #{reason}"
      end

      File.write!(
        path,
        ~s({"version": "bt-1", "version": "bt-2", "certified_by": "qa", "family": "f"})
      )

      assert {:error, reason} = Bands.load(path, now: @now)
      assert reason =~ ~s(names "version" more than once)

      File.write!(path, "{not json")
      assert {:error, "band table file is not valid JSON" <> _} = Bands.load(path, now: @now)

      File.rm!(path)
      assert {:error, "band table file cannot be read" <> _} = Bands.load(path, now: @now)
    end
  end

  describe "judged_by_family/2" do
    defp identities(decider, verdicter),
      do: %{
        decider: %{"model" => decider, "adapter" => "Stub"},
        verdicter: %{"model" => verdicter, "adapter" => "Stub"}
      }

    test "a table admits only the family its certification measured" do
      assert Bands.judged_by_family(@table, identities("stub", "stub")) == :ok

      assert {:error, why} = Bands.judged_by_family(@table, identities("stub", "other"))

      assert why =~
               ~s(certified for model family "stub", but the judge's decider is "stub" and verdicter is "other")

      assert {:error, _} = Bands.judged_by_family(@table, identities("other", "stub"))

      assert {:error, _} =
               Bands.judged_by_family(%{@table | family: nil}, identities("stub", "stub"))
    end

    test "a table covers only the instrument it was certified with, and none only none" do
      with_instruments = fn decider, verdicter ->
        "stub"
        |> identities("stub")
        |> put_in([:decider, "instrument"], decider)
        |> put_in([:verdicter, "instrument"], verdicter)
      end

      named = %{@table | instrument: "stated"}
      assert Bands.judged_by_family(named, with_instruments.("stated", "stated")) == :ok
      assert Bands.judged_by_family(@table, with_instruments.(nil, nil)) == :ok

      for {table, decider, verdicter} <- [
            {@table, "stated", "stated"},
            {@table, nil, "stated"},
            {named, nil, nil},
            {named, "stated", nil},
            {named, "other", "stated"}
          ] do
        assert {:error, why} =
                 Bands.judged_by_family(table, with_instruments.(decider, verdicter))

        assert why =~ "covers only the instrument it was certified with"
        assert Bands.admits(table, with_instruments.(decider, verdicter)) == {:error, why}
      end

      assert {:error, why} = Bands.judged_by_family(@table, with_instruments.("stated", nil))

      assert why =~
               ~s(certified for no instrument, but the judge's decider names instrument "stated")

      # A configured table without a family is held to the instrument.
      no_family = %{@table | family: nil}
      assert Bands.admits(no_family, with_instruments.(nil, nil)) == :ok
      assert {:error, _} = Bands.admits(no_family, with_instruments.("stated", "stated"))
    end

    test "with no certified table there is nothing to match" do
      assert Bands.judged_by_family(nil, identities("a", "b")) == :ok

      assert Bands.judged_by_family(%Bands{version: "v", certified_by: ""}, identities("a", "b")) ==
               :ok
    end
  end
end
