defmodule AshAcceptance.AgentRunJudgedTest do
  @moduledoc """
  A judged criterion over agent runs (`AshAcceptance.AgentRun.Judged`): what a
  done-condition asks when a criterion has no deterministic observation. The
  judge is the stub cascade, so nothing reaches a model.
  """

  use ExUnit.Case, async: true

  alias AshAcceptance.{AgentRun, Bands, Judge}
  alias AshAcceptance.AgentRun.{Atoms, Judged}
  alias AshAcceptance.Cascade.Prompts
  alias AshAcceptance.Test.StubJudge

  @criterion %{
    "id" => "EXP-1/AC-2",
    "version" => 1,
    "wording" => "The final answer explains the export change and how it was verified."
  }

  defp judge(overrides \\ []) do
    {:ok, judge} = Judge.load(StubJudge.config(Keyword.put(overrides, :ledger, pid: self())))

    # The identities `Judge.ready/1` reads, without its canaries.
    identities =
      for name <- Judge.components(), into: %{} do
        {module, conf} = Judge.component(judge, name)
        {:ok, identity} = module.identity(conf)
        {name, Map.put(identity, "adapter", inspect(module))}
      end

    %{judge | identities: identities}
  end

  defp certified,
    do: [
      settings: [
        band_table: %Bands{
          version: "bt-1",
          certified_by: "qa lead",
          family: "stub",
          min_confidence: 0.5
        }
      ]
    ]

  defp run(overrides \\ %{}) do
    %{
      "id" => "run-1",
      "agent" => "builder",
      "status" => "completed",
      "answer" => "Added the export change and verified it: the export suite passes.",
      "tool_calls" => [%{"name" => "edit_file", "ok" => true}],
      "changes" => [%{"path" => "lib/export.ex", "op" => "added"}]
    }
    |> Map.merge(overrides)
    |> AgentRun.new!()
  end

  test "with no certified band, the model's answer waits for a person" do
    assert {:ok, entry} = Judged.verdict(judge(), @criterion, [run()])

    assert %{"id" => "EXP-1/AC-2", "kind" => "judged", "verdict" => "review"} = entry
    assert [cited] = entry["cited"]
    assert cited in Map.values(Map.new(Atoms.of(run()), fn {k, a} -> {k, a.id} end))
    assert [%{"band" => "review", "model_verdict" => "supports"}] = entry["judged"]
  end

  test "an agent run's evidence is judged with the agent system text, and every ask records it" do
    # The first ask answers a placeholder, so there are two.
    verdict = fn %{"shortlist" => [first | _]} = request ->
      reason = if request["rules"], do: "the answer explains the change", else: "placeholder"
      %{verdict: "supports", reason: reason, cited_ids: [first.id]}
    end

    judge = judge(verdicter: [pid: self(), verdict: verdict])
    assert {:ok, %{"judged" => [judged]}} = Judged.verdict(judge, @criterion, [run()])

    agent = Prompts.verdict_system(:agent)
    assert_received {:verdict_request, %{"system" => ^agent} = first}
    assert_received {:verdict_request, %{"system" => ^agent, "rules" => [_ | _]}}
    refute Map.has_key?(first, "rules")

    assert [%{"system" => "agent"}, %{"system" => "agent"}] = judged["asks"]
    assert_received {:ledger, %{"answer_kind" => "verdict", "asks" => asks}}
    assert asks == judged["asks"]
  end

  test "an ask whose answer cannot be read records its system text too" do
    verdict = fn %{"shortlist" => [first | _]} = request ->
      if request["rules"],
        do: %{
          verdict: "supports",
          reason: "the answer explains the change",
          cited_ids: [first.id]
        },
        else: %{verdict: "maybe", reason: "", cited_ids: []}
    end

    assert {:ok, %{"judged" => [%{"asks" => asks}]}} =
             Judged.verdict(judge(verdicter: [verdict: verdict]), @criterion, [run()])

    assert [%{"malformed" => ["unparsable"], "system" => "agent"}, %{"system" => "agent"}] = asks
  end

  test "a certified band admits supports as met, with the cited atom" do
    assert {:ok, %{"verdict" => "met", "cited" => [_]}} =
             Judged.verdict(judge(certified()), @criterion, [run()])
  end

  test "a certified band admits contradicts as not_met" do
    contradicts = fn %{"shortlist" => [first | _]} ->
      %{
        verdict: "contradicts",
        reason: "the answer does not say how",
        cited_ids: [first.id],
        confidence: 0.9
      }
    end

    # Stage 3 must agree: a cited atom stage 3 called `supports` blocks admission.
    overrides =
      certified() ++
        [verdicter: [verdict: contradicts], decider: [decide: fn _ -> {"contradicts", 0.9} end]]

    assert {:ok, %{"verdict" => "not_met", "reasons" => [reason]}} =
             Judged.verdict(
               judge(overrides),
               @criterion,
               [run()]
             )

    assert reason =~ "the answer does not say how"
  end

  describe "a judge whose adapters name an instrument" do
    defp named(instrument, table_instrument, overrides \\ []) do
      [settings: [band_table: table]] = certified()

      judge(
        [
          all: [instrument: instrument],
          settings: [band_table: %{table | instrument: table_instrument}]
        ] ++ overrides
      )
    end

    test "is admitted only by a table certified with that instrument" do
      assert {:ok, %{"verdict" => "met"}} =
               Judged.verdict(named("stated", "stated"), @criterion, [run()])

      for {instrument, table} <- [{"stated", nil}, {"stated", "other"}, {nil, "stated"}] do
        assert {:ok, %{"verdict" => "review", "reasons" => [why | _]} = entry} =
                 Judged.verdict(named(instrument, table), @criterion, [run()])

        assert why =~ "a table covers only the instrument it was certified with"
        assert [%{"band" => "review", "band_table_version" => nil}] = entry["judged"]
      end
    end

    test "is admitted only when its identities were read, whatever the table names" do
      [settings: [band_table: table]] = certified()

      for instrument <- ["stated", nil], family <- [nil, "stub"] do
        judge =
          judge(
            all: [instrument: instrument],
            settings: [band_table: %{table | family: family, instrument: instrument}]
          )

        assert {:ok, %{"verdict" => "met"}} = Judged.verdict(judge, @criterion, [run()])

        for identities <- [
              %{},
              Map.delete(judge.identities, :decider),
              Map.delete(judge.identities, :verdicter),
              update_in(judge.identities, [:verdicter], &Map.delete(&1, "adapter"))
            ],
            table <- [judge.band_table, %{table | family: nil, instrument: nil}] do
          unread = %{judge | identities: identities, band_table: table}

          assert {:ok, %{"verdict" => "review", "reasons" => [why | _]} = entry} =
                   Judged.verdict(unread, @criterion, [run()])

          assert why =~ "was not read by Judge.ready/1, so the judge is not ready"
          assert [%{"band" => "review", "band_table_version" => nil}] = entry["judged"]
        end
      end
    end

    test "has an atom dropped only under a table that covers it" do
      decide = fn text ->
        if text =~ "edit_file", do: {"irrelevant", 1.0}, else: {"supports", 0.9}
      end

      dropped = fn judge ->
        {:ok, %{"judged" => [judged]}} = Judged.verdict(judge, @criterion, [run()])
        judged["dropped"]
      end

      decider = [decider: [decide: decide]]
      assert [_ | _] = dropped.(named("stated", "stated", decider))
      assert dropped.(named("stated", nil, decider)) == []
      # The right instrument, certified with another model.
      other = named("stated", "stated", decider)
      assert dropped.(%{other | band_table: %{other.band_table | family: "other"}}) == []
      assert dropped.(judge([all: [instrument: "stated"]] ++ decider)) == []
      assert dropped.(%{judge(decider) | identities: %{}}) == []
      # An adapter that names none drops as before, with a table or without.
      assert [_ | _] = dropped.(judge(decider))
      assert [_ | _] = dropped.(judge(certified() ++ decider))
    end
  end

  # What the verdicter answers reaches the band table through the whole cascade.
  defp said(answer) do
    verdict = fn %{"shortlist" => [first | _]} ->
      Map.merge(
        %{verdict: "supports", reason: "the answer explains the change", cited_ids: [first.id]},
        answer
      )
    end

    {:ok, entry} =
      Judged.verdict(judge(certified() ++ [verdicter: [verdict: verdict]]), @criterion, [run()])

    [judged] = entry["judged"]
    assert_received {:ledger, %{"answer_kind" => "verdict"} = recorded}
    {entry, judged, recorded}
  end

  test "a verdict at the table's minimum confidence is admitted, and its confidence recorded" do
    {entry, judged, recorded} = said(%{confidence: 0.5})
    assert entry["verdict"] == "met"
    assert %{"confidence" => 0.5, "asks" => [%{"confidence" => 0.5}]} = judged
    refute Map.has_key?(judged, "band_reason")
    assert %{"confidence" => 0.5, "band" => "admitted"} = recorded
  end

  test "a verdict below the table's minimum confidence goes to a person, saying so" do
    for verdict <- ["supports", "contradicts"] do
      {entry, judged, recorded} = said(%{verdict: verdict, confidence: 0.49})
      assert %{"verdict" => "review", "reasons" => [why | _]} = entry
      assert why =~ "confidence 0.49 is below the minimum 0.5 of band table bt-1"
      assert why =~ "a person decides"
      assert %{"band" => "review", "band_table_version" => nil, "confidence" => 0.49} = judged
      assert %{"confidence" => 0.49, "band" => "review", "band_table_version" => nil} = recorded
    end
  end

  test "a verdict with no usable confidence goes to a person, and none is recorded" do
    for answer <- [%{} | Enum.map([nil, "0.99", :high, true, -0.1, 1.01, 97], &%{confidence: &1})] do
      {entry, judged, recorded} = said(answer)
      assert %{"verdict" => "review", "reasons" => [why | _]} = entry
      assert why =~ "no usable confidence"
      refute Map.has_key?(judged, "confidence")
      assert recorded["confidence"] == nil
    end
  end

  test "the confidence of a supports that did not settle is not recorded as the result's" do
    # Two asks: a supports citing nothing settles to insufficient.
    {entry, judged, recorded} = said(%{cited_ids: [], confidence: 0.99})
    assert entry["verdict"] == "insufficient"
    refute Map.has_key?(judged, "confidence")
    assert recorded["confidence"] == nil
    assert Enum.all?(recorded["asks"], &(&1["confidence"] == 0.99))
  end

  test "a configured table that states no minimum admits nothing" do
    table = %Bands{version: "bt-1", certified_by: "qa lead", family: "stub"}

    assert {:ok, %{"verdict" => "review", "reasons" => [why | _]}} =
             Judged.verdict(judge(settings: [band_table: table]), @criterion, [run()])

    assert why =~ "band table bt-1 states no usable minimum verdict confidence"
  end

  test "a citation outside the shortlist never passes" do
    outside = fn _request -> %{verdict: "supports", reason: "trust me", cited_ids: ["nope"]} end

    assert {:ok, %{"verdict" => "insufficient"}} =
             Judged.verdict(judge(certified() ++ [verdicter: [verdict: outside]]), @criterion, [
               run()
             ])
  end

  test "no run, or no atom of the asked kinds, is insufficient and calls no model" do
    judge = judge(all: [fail: {:embed, {:unavailable, "must not be called"}}])

    assert {:ok, %{"verdict" => "insufficient", "judged" => []}} =
             Judged.verdict(judge, @criterion, [])

    assert {:ok, %{"verdict" => "insufficient"}} =
             Judged.verdict(judge, Map.put(@criterion, "kinds", ["record"]), [run()])
  end

  test "kinds narrows the atoms the cascade sees" do
    assert {:ok, %{"judged" => [%{"stage0" => stage0}]}} =
             Judged.verdict(judge(), Map.put(@criterion, "kinds", ["answer"]), [run()])

    assert stage0 == [Atoms.id(run(), "answer")]
  end

  test "an invalid criterion is insufficient with its problems" do
    assert {:ok, %{"verdict" => "insufficient", "reasons" => reasons}} =
             Judged.verdict(judge(), %{"id" => "X"}, [run()])

    assert "a judged criterion needs its wording" in reasons
  end

  test "what a component throws or answers is named by its type, never quoted" do
    text = "EVIDENCE TEXT"

    for {fun, type} <- [
          {fn -> throw({:no, text}) end, "throw of a tuple"},
          {fn -> exit(text) end, "exit of text or bytes"},
          {fn -> raise text end, "RuntimeError"},
          {fn -> [text] end, "answered a list"},
          {fn -> {:error, text} end, "answered a tuple"},
          {fn -> {:error, {:timeout, {:no, text}}} end, "its detail is a tuple, not text"},
          {fn -> {:error, {:unknown, %{text => 1}}} end,
           "unknown: its detail is a map, not text"},
          {fn -> {:error, {:timeout, <<1::3>>}} end,
           "its detail is bits that are not whole bytes, not text"}
        ] do
      assert {:error, %Judge.Stop{stage: :decider, detail: detail}} =
               Judge.call(judge(), :decider, fun)

      assert detail =~ type
      refute detail =~ "EVIDENCE"
    end
  end

  test "a stop a component builds itself is used as it is, except a field that is not a stop's" do
    text = "EVIDENCE TEXT"
    call = fn stop -> Judge.call(judge(), :decider, fn -> {:error, stop} end) end

    for stop <- [Judge.Stop.new(:canary, :timeout, "late"), Judge.Stop.new(:decider, :raised)],
        do: assert(call.(stop) == {:error, stop})

    for {fields, stage, reason, says} <- [
          {[stage: :decider, reason: :timeout, detail: {:no, text}], :decider, :timeout,
           "its detail is a tuple, not text"},
          {[stage: :canary, reason: :timeout, detail: [text]], :canary, :timeout,
           "its detail is a list, not text"},
          {[stage: text, reason: :timeout, detail: "late"], :decider, :timeout, "late"},
          {[reason: :timeout, detail: "late"], :decider, :timeout, "late"},
          {[stage: :decider, reason: {:no, text}], :decider, :bad_response,
           "answered a stop whose reason is a tuple, not an atom"}
        ] do
      assert {:error, %Judge.Stop{stage: ^stage, reason: ^reason, detail: ^says} = stop} =
               call.(struct!(Judge.Stop, fields))

      assert Exception.message(stop) == "judge unavailable: #{stage} #{reason}: #{says}"
    end
  end

  test "a stop's message names a field that is not text by its type" do
    message = &Exception.message(struct!(Judge.Stop, &1))

    assert message.(stage: :decider, reason: :timeout) == "judge unavailable: decider timeout"

    assert message.(stage: :decider, reason: :timeout, detail: {:no, "EVIDENCE"}) ==
             "judge unavailable: decider timeout: its detail is a tuple, not text"

    assert message.(stage: {"EVIDENCE"}, reason: %{a: "EVIDENCE"}) ==
             "judge unavailable: (a tuple) (a map)"
  end

  test "a process that exits is a stop that does not say with what" do
    Process.flag(:trap_exit, true)

    assert {:error, %Judge.Stop{reason: :raised, detail: "its process exited"}} =
             Judge.call(judge(), :decider, fn -> Process.exit(self(), :kill) end)
  end

  test "an identity that is not a map is named by its type" do
    defmodule TextIdentity do
      def configure(opts), do: {:ok, opts}
      def identity(_conf), do: {:ok, "EVIDENCE TEXT"}
    end

    {:ok, judge} = Judge.load(StubJudge.config() |> Keyword.put(:embedder, {TextIdentity, []}))

    assert {:error, %Judge.Stop{stage: :embedder, reason: :bad_response, detail: detail}} =
             Judge.ready(judge)

    assert detail == "identity answered text or bytes, not a map"
  end

  test "a ledger's error is named by its type, never quoted" do
    defmodule LeakyLedger do
      def configure(opts), do: {:ok, opts}
      def record(conf, entry), do: conf[:answer].(entry)
    end

    for {answer, detail} <- [
          {&{:error, &1}, "answered an error: a map"},
          {&{:error, inspect(&1)}, "answered an error: text or bytes"},
          {fn _ -> {:error, :enospc} end, "answered an error: :enospc"},
          {& &1, "answered a map, not :ok"}
        ] do
      judge = %{judge() | ledger: {LeakyLedger, %{config: [answer: answer]}}}

      assert {:error, %Judge.Stop{stage: :ledger, reason: :record_failed, detail: ^detail}} =
               Judged.verdict(judge, @criterion, [run()])
    end
  end

  test "a file ledger that cannot be written says why, without its path" do
    path =
      Path.join(System.tmp_dir!(), "ledger_read_only_#{System.unique_integer([:positive])}.jsonl")

    File.write!(path, "")
    File.chmod!(path, 0o400)
    on_exit(fn -> File.rm!(path) end)

    full = if File.exists?("/dev/full"), do: [{"/dev/full", ":enospc"}], else: []

    for {path, code} <- [{path, ":eacces"} | full] do
      {:ok, conf} = AshAcceptance.FileLedger.configure(path: path)
      judge = %{judge() | ledger: {AshAcceptance.FileLedger, %{config: conf}}}

      assert {:error, %Judge.Stop{stage: :ledger, reason: :record_failed, detail: detail}} =
               Judged.verdict(judge, @criterion, [run()])

      assert detail == "answered an error: " <> code
    end
  end

  test "a failing component stops the judge instead of answering" do
    judge = judge(verdicter: [fail: {:verdict, {:unavailable, "down"}}])

    assert {:error, %Judge.Stop{}} = Judged.verdict(judge, @criterion, [run()])
  end
end
