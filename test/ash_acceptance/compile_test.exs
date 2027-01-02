defmodule AshAcceptance.CompileTest do
  @moduledoc """
  The compiler end to end, with stub components: verdicts, the cascade's
  guarantees, every way the judge is unavailable, and the candidate.
  """

  use ExUnit.Case, async: true

  import AshAcceptance.Test.Evidence

  alias AshAcceptance.{Bands, Candidate, Compile, Gate, Judge}
  alias AshAcceptance.Cascade.Prompts
  alias AshAcceptance.Judge.Stop
  alias AshAcceptance.Test.StubJudge

  @world AshAcceptance.Test.EvidenceWorld

  defp judge(overrides \\ []) do
    overrides =
      Keyword.update(overrides, :ledger, [pid: self()], &Keyword.put_new(&1, :pid, self()))

    {:ok, judge} = Judge.load(StubJudge.config(overrides))
    judge
  end

  defp compile(runs, opts \\ []) do
    Compile.run(
      Keyword.get(opts, :declared, declared()),
      journeys(),
      runs,
      Keyword.merge([tree: tree(), judge: judge(), world: @world], opts)
    )
  end

  defp by_id(%Candidate{criteria: criteria}), do: Map.new(criteria, &{&1["id"], &1})

  defp drain_ledger(acc \\ []) do
    receive do
      {:ledger, entry} -> drain_ledger([entry | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  test "the fixture runs compile to a candidate: met, review (judged), attested" do
    {:ok, candidate} =
      compile([revoke("en"), revoke("fr")], attestations: %{"OFF-1/AC-4" => attested_entry()})

    c = by_id(candidate)
    assert c["OFF-1/AC-1"]["verdict"] == "met"
    assert c["OFF-1/AC-2"]["verdict"] == "met"
    # A judged observation is review until a band table admits it.
    assert c["OFF-1/AC-3"]["verdict"] == "review"

    assert [%{"verdict" => "supports", "band" => "review", "band_table_version" => nil}] =
             c["OFF-1/AC-3"]["judged"]

    assert c["OFF-1/AC-4"]["verdict"] == "attested"
    assert candidate.summary["met"] == 2
    assert candidate.complete
    assert Candidate.verify(candidate) == :ok
  end

  test "the candidate carries verdicts, evidence digests, and model, prompt and band-table versions" do
    table = %Bands{version: "bt-7", certified_by: "qa lead", family: "stub", min_confidence: 0.5}

    {:ok, candidate} =
      compile([revoke("en"), revoke("fr")], judge: judge(settings: [band_table: table]))

    assert [%{"manifest_sha256" => sha, "run_id" => "ci-1"} | _] = candidate.runs
    assert sha =~ ~r/^[0-9a-f]{64}$/

    ac1 = by_id(candidate)["OFF-1/AC-1"]
    assert map_size(ac1["evidence"]) > 0

    assert Enum.all?(ac1["evidence"], fn {id, digest} ->
             id =~ ~r/^A[0-9a-f]{12}$/ and digest =~ ~r/^[0-9a-f]{64}$/
           end)

    assert ac1["hash"] =~ ~r/^[0-9a-f]{64}$/

    v = candidate.versions["judge"]
    assert v["band_table"] == "bt-7"
    assert %{"decision" => _, "verdict" => _} = v["prompts"]

    assert %{"model" => "stub", "runtime" => "stub", "adapter" => "AshAcceptance.Test.StubJudge"} =
             v["components"][:decider]

    assert candidate.versions["candidate_format"] == Candidate.format()

    # With a certified table, the judged observation is admitted, carrying its version.
    ac3 = by_id(candidate)["OFF-1/AC-3"]
    assert [%{"band" => "admitted", "band_table_version" => "bt-7"}] = ac3["judged"]
    assert ac3["verdict"] == "met"
  end

  test "every decision and verdict is in the ledger, with its versions" do
    {:ok, candidate} = compile([revoke("fr")])
    entries = drain_ledger()
    assert Enum.any?(entries, &(&1["answer_kind"] == "decision"))
    verdicts = Enum.filter(entries, &(&1["answer_kind"] == "verdict"))
    assert verdicts != []

    for e <- entries do
      assert e["family"] == "ash_acceptance"
      assert e["model_version"] == "stub"
      assert e["prompt_version"] =~ ~r/^[0-9a-f]{64}$/
      assert e["state_digest"] =~ ~r/^[0-9a-f]{64}$/
      assert e["atom_ids"] != []
      assert e["tree"]["commit"] == tree().commit
    end

    # The candidate carries every atom a decision judged, not only the ones a
    # criterion's evidence names: a ledger decision is checked against it, never
    # for shape alone. The judged observation decides more atoms than it shortlists.
    evidence_ids =
      candidate.criteria
      |> Enum.flat_map(&Map.keys(&1["evidence"] || %{}))
      |> MapSet.new()

    decided_ids =
      entries
      |> Enum.filter(&(&1["answer_kind"] == "decision"))
      |> Enum.flat_map(& &1["atom_ids"])
      |> MapSet.new()

    assert MapSet.subset?(decided_ids, MapSet.new(Map.keys(candidate.atoms)))
    refute MapSet.subset?(decided_ids, evidence_ids)

    # No admission without a recorded band table version.
    assert Enum.all?(verdicts, &(&1["band"] != "admitted" or is_binary(&1["band_table_version"])))
    assert Enum.all?(verdicts, &(&1["band"] == "review"))
  end

  # Every key an entry has, as a host's reader lists them.
  @entry_keys ~w(answer_kind atom_ids band band_table_version cited_ids confidence family
                 locale model_digest model_version predicate_id probabilities profile
                 prompt_version question_hash question_id question_version reason run_ids
                 runtime_version state_digest subject_id subject_type tree value)

  test "an entry names the instrument of the component that answered, and only then" do
    {:ok, plain} = compile([revoke("fr")])
    unnamed = drain_ledger()

    for e <- unnamed do
      extra = if e["answer_kind"] == "verdict", do: ~w(asks attempts), else: []
      assert e |> Map.keys() |> Enum.sort() == Enum.sort(@entry_keys ++ extra)
    end

    named = [decider: [instrument: "logprobs"], verdicter: [instrument: "chat-completions"]]
    {:ok, candidate} = compile([revoke("fr")], judge: judge(named))
    entries = drain_ledger()

    assert entries
           |> Enum.map(&{&1["answer_kind"], &1["instrument"]})
           |> Enum.uniq()
           |> Enum.sort() ==
             [{"decision", "logprobs"}, {"verdict", "chat-completions"}]

    # The instrument is the only difference, in the ledger and in what was judged.
    assert Enum.map(entries, &Map.delete(&1, "instrument")) == unnamed
    assert candidate.criteria == plain.criteria

    # One that names none beside one that does.
    {:ok, _} = compile([revoke("fr")], judge: judge(verdicter: [instrument: "chat-completions"]))

    assert Enum.all?(
             drain_ledger(),
             &(Map.has_key?(&1, "instrument") == (&1["answer_kind"] == "verdict"))
           )
  end

  test "a judged supports at 0.999 is still review with no band table" do
    j = judge(decider: [decide: fn _ -> {"supports", 0.999} end])
    {:ok, candidate} = compile([revoke("fr")], judge: j)
    ac3 = by_id(candidate)["OFF-1/AC-3"]
    assert [%{"band" => "review", "band_table_version" => nil}] = ac3["judged"]
    assert ac3["verdict"] == "review"
  end

  # A verdicter that answers the canary correctly, and `answer` otherwise: the
  # canary would stop the compile before a misbehaving verdicter was used.
  defp past_the_canary(answer) do
    fn %{"shortlist" => [first | _] = shortlist} ->
      if Enum.map(shortlist, & &1.id) == ["C1", "C2"],
        do: %{verdict: "supports", reason: "the heading", cited_ids: [first.id]},
        else: answer
    end
  end

  test "a verdicter that cites outside the shortlist fails the canary" do
    j =
      judge(
        verdicter: [
          verdict: fn _ ->
            %{verdict: "supports", reason: "see A0", cited_ids: ["A000000000000"]}
          end
        ]
      )

    assert {:error, %Stop{stage: :canary, reason: :canary_failed}} =
             compile([revoke("fr")], judge: j)
  end

  test "a citation outside the shortlist makes the observation insufficient" do
    j =
      judge(
        verdicter: [
          verdict:
            past_the_canary(%{
              verdict: "supports",
              reason: "see A0",
              cited_ids: ["A000000000000"]
            })
        ]
      )

    {:ok, candidate} = compile([revoke("fr")], judge: j)
    ac3 = by_id(candidate)["OFF-1/AC-3"]

    assert [
             %{
               "verdict" => "insufficient",
               "model_verdict" => "supports",
               "citation_error" => err
             }
           ] = ac3["judged"]

    assert err =~ "outside the shortlist"
    assert ac3["verdict"] == "insufficient"
  end

  test "a supports that cites nothing is insufficient" do
    j =
      judge(
        verdicter: [
          verdict: past_the_canary(%{verdict: "supports", reason: "trust me", cited_ids: []})
        ]
      )

    {:ok, candidate} = compile([revoke("fr")], judge: j)
    assert [%{"verdict" => "insufficient"}] = by_id(candidate)["OFF-1/AC-3"]["judged"]
  end

  describe "a malformed verdict is asked again" do
    @real_reason "The people list shows Dana with the status Inactive."
    @certified %Bands{version: "bt-1", certified_by: "qa", family: "stub", min_confidence: 0.5}

    # A judge whose verdicter answers the canary correctly and `answer.(request)` to
    # every other request, and tells the test each request it got. `opts`: `decider:`
    # and `settings:` overrides.
    defp verdicter(answer, opts \\ []) do
      canary_or = fn %{"shortlist" => [first | _] = shortlist} = request ->
        if Enum.map(shortlist, & &1.id) == ["C1", "C2"],
          do: %{verdict: "supports", reason: "the heading", cited_ids: [first.id]},
          else: answer.(request)
      end

      judge(
        verdicter: [pid: self(), verdict: canary_or],
        decider: Keyword.get(opts, :decider, []),
        settings: Keyword.get(opts, :settings, [])
      )
    end

    # The first ask answers `first`; an ask that spells out rules answers `again`.
    defp first_then(first, again),
      do: fn request -> if request["rules"], do: again.(request), else: first.(request) end

    defp supports(%{"shortlist" => [first | _]}),
      do: %{verdict: "supports", reason: @real_reason, cited_ids: [first.id]}

    # Stage 3 answers contradicts for the French "Actif" status, so OFF-1/AC-1's
    # contradiction search reaches stage 4 with that atom first in its shortlist.
    defp actif(text), do: if(text =~ "Actif", do: {"contradicts", 0.95}, else: {"supports", 0.9})

    defp verdict_requests(acc \\ []) do
      receive do
        {:verdict_request, %{"shortlist" => shortlist} = r} ->
          if Enum.map(shortlist, & &1.id) == ["C1", "C2"],
            do: verdict_requests(acc),
            else: verdict_requests([r | acc])
      after
        0 -> Enum.reverse(acc)
      end
    end

    defp verdict_entries, do: Enum.filter(drain_ledger(), &(&1["answer_kind"] == "verdict"))

    defp kinds(result), do: Enum.map(result["asks"], & &1["malformed"])

    test "a placeholder reason is asked again with the reason rule, and the answer to that is used" do
      placeholder = fn _ -> %{verdict: "insufficient", reason: "placeholder", cited_ids: []} end

      {:ok, candidate} =
        compile([revoke("fr")], judge: verdicter(first_then(placeholder, &supports/1)))

      ac3 = by_id(candidate)["OFF-1/AC-3"]

      assert [%{"verdict" => "supports", "reason" => @real_reason, "attempts" => 2} = r] =
               ac3["judged"]

      assert kinds(r) == [["placeholder_reason"], []]
      assert ac3["verdict"] == "review"
      assert Enum.any?(ac3["reasons"], &(&1 =~ "(verdict after 2 asks)"))

      entries = verdict_entries()
      assert entries != []

      for e <- entries do
        assert %{"value" => "supports", "attempts" => 2} = e

        assert [
                 %{"verdict" => "insufficient", "reason" => "placeholder", "cited_ids" => []},
                 %{"verdict" => "supports", "reason" => @real_reason, "malformed" => []}
               ] = e["asks"]
      end

      requests = verdict_requests()
      assert length(requests) == 2 * length(entries)

      # A journey's atoms get the journey text, at every ask, and the record says so.
      assert Enum.uniq(Enum.map(requests, & &1["system"])) == [Prompts.verdict_system(:journey)]
      assert Enum.all?(entries, fn e -> Enum.all?(e["asks"], &(&1["system"] == "journey")) end)
      {first_asks, asked_again} = Enum.split_with(requests, &(not Map.has_key?(&1, "rules")))
      assert length(first_asks) == length(entries)
      assert Enum.all?(asked_again, &(&1["rules"] == [Prompts.verdict_rules()[:reason]]))
    end

    test "an insufficient with a real reason, however short, is used as it is, asked once" do
      for reason <- [
            "No atom shows Dana after the revoke.",
            "none found",
            "None.",
            "No.",
            "Nothing contradicts it.",
            "Rien.",
            "Aucune contradiction.",
            "未发现任何矛盾。"
          ] do
        insufficient = fn _ -> %{verdict: "insufficient", reason: reason, cited_ids: []} end
        {:ok, candidate} = compile([revoke("fr")], judge: verdicter(insufficient))
        ac3 = by_id(candidate)["OFF-1/AC-3"]

        assert [%{"verdict" => "insufficient", "attempts" => 1} = r] = ac3["judged"]
        assert kinds(r) == [[]], "#{reason} was asked again"
        assert ac3["verdict"] == "insufficient"
        assert Enum.any?(ac3["reasons"], &String.ends_with?(&1, reason))

        entries = verdict_entries()
        assert Enum.all?(entries, &(&1["attempts"] == 1))
        requests = verdict_requests()
        assert length(requests) == length(entries)
        refute Enum.any?(requests, &Map.has_key?(&1, "rules"))
      end
    end

    test "the asks are bounded by verdict_attempts; still malformed at the last, it is insufficient" do
      # A supports that cites an atom, with a reason that says nothing.
      for reason <- ["<reason>", "`reason`", "**N/A**", "Text."] do
        echo = fn %{"shortlist" => [first | _]} ->
          %{verdict: "supports", reason: reason, cited_ids: [first.id]}
        end

        {:ok, candidate} = compile([revoke("fr")], judge: verdicter(echo))
        ac3 = by_id(candidate)["OFF-1/AC-3"]

        assert [
                 %{"verdict" => "insufficient", "model_verdict" => "supports", "attempts" => 3} =
                   r
               ] = ac3["judged"]

        assert kinds(r) == List.duplicate(["placeholder_reason"], 3)
        assert ac3["verdict"] == "insufficient"

        assert Enum.any?(
                 ac3["reasons"],
                 &(&1 =~ "no usable reason in 3 asks (placeholder_reason): #{inspect(reason)}")
               )

        entries = verdict_entries()
        assert Enum.all?(entries, &(&1["value"] == "insufficient" and &1["attempts"] == 3))
        assert length(verdict_requests()) == 3 * length(entries)
      end

      echo = fn %{"shortlist" => [first | _]} ->
        %{verdict: "supports", reason: "placeholder", cited_ids: [first.id]}
      end

      {:ok, candidate} =
        compile([revoke("fr")], judge: verdicter(echo, settings: [verdict_attempts: 1]))

      assert [%{"verdict" => "insufficient", "attempts" => 1}] =
               by_id(candidate)["OFF-1/AC-3"]["judged"]

      assert length(verdict_requests()) == length(verdict_entries())
    end

    test "a supports citing no atom, with a short reason, is asked again with both rules" do
      bare = fn _ -> %{verdict: "supports", reason: "ok", cited_ids: []} end
      {:ok, candidate} = compile([revoke("fr")], judge: verdicter(first_then(bare, &supports/1)))

      assert [%{"verdict" => "supports"} = r] = by_id(candidate)["OFF-1/AC-3"]["judged"]
      assert kinds(r) == [["uncited", "short_reason"], []]

      rules = Prompts.verdict_rules()
      again = Enum.filter(verdict_requests(), &Map.has_key?(&1, "rules"))
      assert again != []
      assert Enum.all?(again, &(&1["rules"] == [rules[:cite], rules[:reason]]))

      # verdict_min_reason sets what is too short.
      cited_ok = fn %{"shortlist" => [first | _]} ->
        %{verdict: "supports", reason: "ok", cited_ids: [first.id]}
      end

      {:ok, candidate} =
        compile([revoke("fr")], judge: verdicter(cited_ok, settings: [verdict_min_reason: 1]))

      assert [%{"verdict" => "supports", "attempts" => 1}] =
               by_id(candidate)["OFF-1/AC-3"]["judged"]
    end

    test "a reason's length is counted in characters, not bytes" do
      # 9 characters, 27 bytes: short.
      short = fn %{"shortlist" => [first | _]} ->
        %{verdict: "supports", reason: "列表显示为非活动。", cited_ids: [first.id]}
      end

      {:ok, candidate} = compile([revoke("fr")], judge: verdicter(first_then(short, &supports/1)))
      assert [r] = by_id(candidate)["OFF-1/AC-3"]["judged"]
      assert kinds(r) == [["short_reason"], []]

      # 15 characters: a reason.
      long = fn %{"shortlist" => [first | _]} ->
        %{verdict: "supports", reason: "列表显示达娜为非活动状态，已撤销。", cited_ids: [first.id]}
      end

      {:ok, candidate} = compile([revoke("fr")], judge: verdicter(long))
      assert [%{"attempts" => 1}] = by_id(candidate)["OFF-1/AC-3"]["judged"]
    end

    test "a citation outside the shortlist is asked again with the shortlist rule" do
      outside = fn _ ->
        %{verdict: "supports", reason: @real_reason, cited_ids: ["A000000000000"]}
      end

      {:ok, candidate} =
        compile([revoke("fr")], judge: verdicter(first_then(outside, &supports/1)))

      assert [%{"verdict" => "supports", "citation_error" => nil} = r] =
               by_id(candidate)["OFF-1/AC-3"]["judged"]

      assert kinds(r) == [["outside_shortlist"], []]
      again = Enum.filter(verdict_requests(), &Map.has_key?(&1, "rules"))
      assert again != []
      assert Enum.all?(again, &(&1["rules"] == [Prompts.verdict_rules()[:shortlist]]))
    end

    test "an answer that is not the verdict's JSON is asked again; never parsed, it stops the compile" do
      bad = fn _ ->
        {:error, {:bad_response, "the verdict is not the JSON the schema asks for"}}
      end

      {:ok, candidate} = compile([revoke("fr")], judge: verdicter(first_then(bad, &supports/1)))

      assert [%{"verdict" => "supports", "attempts" => 2} = r] =
               by_id(candidate)["OFF-1/AC-3"]["judged"]

      assert kinds(r) == [["unparsable"], []]
      assert %{"verdict" => nil, "error" => "the verdict is not the JSON" <> _} = hd(r["asks"])

      again = Enum.filter(verdict_requests(), &Map.has_key?(&1, "rules"))
      assert again != []
      assert Enum.all?(again, &(&1["rules"] == [Prompts.verdict_rules()[:json]]))

      assert {:error, %Stop{stage: :verdicter, reason: :bad_response, detail: detail}} =
               compile([revoke("fr")], judge: verdicter(fn _ -> "not a verdict" end))

      assert detail =~ "(3 asks)"
      assert length(verdict_requests()) == 3
    end

    test "a contradiction still without a usable reason at the last ask stays a contradiction, for a person" do
      contradicts = fn %{"shortlist" => [first | _]} ->
        if first.text =~ "Actif",
          do: %{verdict: "contradicts", reason: "placeholder", cited_ids: [first.id]},
          else: supports(%{"shortlist" => [first]})
      end

      for table <- [nil, @certified] do
        {:ok, candidate} =
          compile([revoke("en"), revoke("fr")],
            judge:
              verdicter(contradicts, decider: [decide: &actif/1], settings: [band_table: table])
          )

        ac1 = by_id(candidate)["OFF-1/AC-1"]
        assert ac1["verdict"] == "review"

        assert [%{"verdict" => "contradicts", "band" => "review", "attempts" => 3} = r] =
                 Enum.filter(ac1["contradictions"], &(&1["verdict"] == "contradicts"))

        assert r["reason"] ==
                 ~s{contradiction asserted without a usable reason (placeholder_reason) in 3 asks: "placeholder"}

        assert Enum.any?(
                 ac1["reasons"],
                 &(&1 =~ "a possible contradiction in fr (verdict after 3 asks)")
               )

        assert AshAcceptance.Review.items(candidate)
               |> Enum.any?(&(&1["criterion"] == "OFF-1/AC-1"))

        drain_ledger()
        verdict_requests()
      end
    end

    test "a judged contradiction is not asked away: a later supports does not improve it" do
      shop = fn %{"shortlist" => [first | _]} = request ->
        if request["rules"],
          do: supports(request),
          else: %{verdict: "contradicts", reason: "Not revoked", cited_ids: [first.id]}
      end

      for table <- [nil, @certified] do
        {:ok, candidate} =
          compile([revoke("fr")], judge: verdicter(shop, settings: [band_table: table]))

        ac3 = by_id(candidate)["OFF-1/AC-3"]
        assert ac3["verdict"] == "review"

        assert [%{"verdict" => "contradicts", "band" => "review", "attempts" => 2} = r] =
                 ac3["judged"]

        assert r["reason"] =~
                 ~s{contradiction ask 1 of 2 answered contradicts (short_reason), kept over the later supports: "Not revoked"}

        assert [%{"verdict" => "contradicts"}, %{"verdict" => "supports"}] = r["asks"]

        for e <- verdict_entries() do
          assert e["value"] == "contradicts"
          assert [%{"verdict" => "contradicts"}, %{"verdict" => "supports"}] = e["asks"]
        end

        verdict_requests()
      end
    end

    test "a contradiction found by the search is not asked away into insufficient" do
      shop = fn %{"shortlist" => [first | _]} = request ->
        cond do
          not (first.text =~ "Actif") ->
            supports(request)

          request["rules"] ->
            %{verdict: "insufficient", reason: "No atom clearly contradicts it.", cited_ids: []}

          true ->
            %{verdict: "contradicts", reason: "Still Actif", cited_ids: [first.id]}
        end
      end

      # Under a certified table too: stage 3 agrees it contradicts, yet a kept
      # contradiction is never admitted.
      for table <- [nil, @certified] do
        {:ok, candidate} =
          compile([revoke("en"), revoke("fr")],
            judge: verdicter(shop, decider: [decide: &actif/1], settings: [band_table: table])
          )

        ac1 = by_id(candidate)["OFF-1/AC-1"]
        assert ac1["verdict"] == "review"

        assert [%{"band" => "review", "model_verdict" => "contradicts"}] =
                 Enum.filter(ac1["contradictions"], &(&1["verdict"] == "contradicts"))

        kept =
          verdict_entries()
          |> Enum.filter(
            &(&1["predicate_id"] == "contradiction" and &1["value"] == "contradicts")
          )

        assert kept != []

        for e <- kept do
          assert %{"band" => "review", "attempts" => 2} = e

          assert [%{"verdict" => "contradicts"}, %{"verdict" => "insufficient"}] = e["asks"]
        end

        verdict_requests()
      end
    end

    # Answers the asks of each cascade whose first shortlisted atom `target?` picks
    # with `script` in turn (its last answer after that), every other with a supports.
    # A script step is `{verdict, cite, reason}`, `cite` one of `:first`, `:none`,
    # `:outside` or `:first_and_outside`.
    defp scripted(script, target?) do
      {:ok, counts} = Agent.start_link(fn -> %{} end)

      fn %{"shortlist" => [first | _] = shortlist} = request ->
        if target?.(first) do
          key = {request["criterion"], Enum.map(shortlist, & &1.id)}

          n =
            Agent.get_and_update(
              counts,
              &{Map.get(&1, key, 0), Map.update(&1, key, 1, fn n -> n + 1 end)}
            )

          {verdict, cite, reason} = Enum.at(script, n) || List.last(script)

          cited =
            case cite do
              :first -> [first.id]
              :none -> []
              :outside -> ["A000000000000"]
              :first_and_outside -> [first.id, "A000000000000"]
            end

          %{verdict: verdict, reason: reason, cited_ids: cited}
        else
          supports(request)
        end
      end
    end

    @still_actif "Dana still shows Actif in the people list."

    for {name, script} <- [
          {"uncited, then a supports",
           [{"contradicts", :none, @still_actif}, {"supports", :first, @real_reason}]},
          {"outside the shortlist, then a supports",
           [{"contradicts", :outside, @still_actif}, {"supports", :first, @real_reason}]},
          {"partly outside the shortlist, then a supports",
           [{"contradicts", :first_and_outside, @still_actif}, {"supports", :first, @real_reason}]},
          {"a short supports, an uncited one, then a supports",
           [
             {"supports", :first, "Yes"},
             {"contradicts", :none, @still_actif},
             {"supports", :first, @real_reason}
           ]},
          {"uncited at every ask", [{"contradicts", :none, @still_actif}]}
        ] do
      @script script
      test "a contradiction asserted without a usable citation is a review item: #{name}" do
        for table <- [nil, @certified] do
          {:ok, candidate} =
            compile([revoke("en"), revoke("fr")],
              judge:
                verdicter(scripted(@script, &(&1.text =~ "Actif")),
                  decider: [decide: &actif/1],
                  settings: [band_table: table]
                )
            )

          ac1 = by_id(candidate)["OFF-1/AC-1"]
          assert ac1["verdict"] == "review"

          assert [%{"model_verdict" => "contradicts", "reason" => reason} = r] =
                   Enum.filter(ac1["contradictions"], &(&1["verdict"] == "insufficient"))

          assert reason =~ "contradiction asserted without a usable citation"
          assert Enum.any?(r["asks"], &(&1["verdict"] == "contradicts"))
          assert Enum.any?(ac1["reasons"], &(&1 =~ "a possible contradiction in fr"))

          assert Enum.any?(
                   AshAcceptance.Review.items(candidate),
                   &(&1["criterion"] == "OFF-1/AC-1" and &1["kind"] == "contradiction")
                 )

          held =
            Enum.filter(
              verdict_entries(),
              &(&1["predicate_id"] == "contradiction" and &1["value"] == "insufficient")
            )

          assert held != []

          assert Enum.all?(
                   held,
                   &Enum.any?(&1["asks"], fn a -> a["verdict"] == "contradicts" end)
                 )

          verdict_requests()
        end
      end
    end

    test "an older candidate's uncited contradiction (no asks recorded) gains no review item" do
      {:ok, candidate} =
        compile([revoke("en"), revoke("fr")],
          judge:
            verdicter(
              scripted([{"contradicts", :none, @still_actif}], &(&1.text =~ "Actif")),
              decider: [decide: &actif/1]
            )
        )

      # The same candidate as a compile before asking again recorded it: no `asks` or
      # `attempts` on a result, and OFF-1/AC-1 met (its contradiction search held
      # insufficient), re-digested so it still verifies.
      json = Candidate.to_json(candidate)

      criteria =
        for c <- json["criteria"] do
          old =
            Map.update(c, "contradictions", [], fn rs ->
              Enum.map(rs, &Map.drop(&1, ["asks", "attempts"]))
            end)

          if c["id"] == "OFF-1/AC-1",
            do: Map.merge(old, %{"verdict" => "met", "reasons" => ["nothing contradicts it"]}),
            else: old
        end

      body = Map.delete(%{json | "criteria" => criteria}, "digest")

      digest =
        body
        |> Jason.encode!()
        |> Jason.decode!()
        |> AshJourneys.Ir.canonical_json()
        |> AshAcceptance.Evidence.Atom.sha256()

      old = Map.put(body, "digest", digest)
      assert Candidate.verify(old) == :ok

      refute Enum.any?(AshAcceptance.Review.items(old), &(&1["criterion"] == "OFF-1/AC-1"))

      assert %{"verdict" => "met", "undecided" => []} =
               Enum.find(AshAcceptance.Review.effective(old, []), &(&1["id"] == "OFF-1/AC-1"))

      blocked =
        case AshAcceptance.Certification.certifiable(old, [], []) do
          {:ok, _waived} -> []
          {:blocked, reasons} -> reasons
        end

      refute Enum.any?(blocked, &(&1 =~ "OFF-1/AC-1"))

      # The candidate as compiled now does carry the item.
      assert Enum.any?(
               AshAcceptance.Review.items(candidate),
               &(&1["criterion"] == "OFF-1/AC-1" and &1["kind"] == "contradiction")
             )
    end

    test "a reason of invisible characters is blank" do
      invisible = fn %{"shortlist" => [first | _]} ->
        %{verdict: "supports", reason: String.duplicate("\u200B", 12), cited_ids: [first.id]}
      end

      {:ok, candidate} = compile([revoke("fr")], judge: verdicter(invisible))

      assert [%{"verdict" => "insufficient", "attempts" => 3} = r] =
               by_id(candidate)["OFF-1/AC-3"]["judged"]

      assert kinds(r) == List.duplicate(["blank_reason"], 3)
    end

    test "an insufficient citing outside the shortlist is not improved to supports" do
      outside = fn _ ->
        %{verdict: "insufficient", reason: @real_reason, cited_ids: ["A000000000000"]}
      end

      {:ok, candidate} =
        compile([revoke("fr")], judge: verdicter(first_then(outside, &supports/1)))

      assert [%{"verdict" => "insufficient", "attempts" => 2} = r] =
               by_id(candidate)["OFF-1/AC-3"]["judged"]

      assert r["reason"] =~
               "ask 1 of 2 answered insufficient (outside_shortlist), kept over the later supports"
    end
  end

  test "stage 3 drops irrelevant atoms at 0.85 or more; with none left, the judged observation is insufficient" do
    j =
      judge(
        decider: [
          decide: fn text ->
            if text =~ "heading \"People\"", do: {"supports", 0.9}, else: {"irrelevant", 0.9}
          end
        ]
      )

    {:ok, candidate} = compile([revoke("fr")], judge: j)

    assert [%{"verdict" => "insufficient", "reason" => reason}] =
             by_id(candidate)["OFF-1/AC-3"]["judged"]

    assert reason =~ "dropped every atom"
  end

  test "stage 4 sees a figure only with its transcription, and only figures it can verify" do
    png = "\x89PNG fake bytes"

    figure = %AshJourneys.Manifest.Figure{
      name: "people",
      file: "people.png",
      file_sha256: AshAcceptance.Evidence.Atom.sha256(png),
      a11y: a11y(~s(- heading "Personnes" [level=1]))
    }

    j = judge(verdicter: [pid: self()])

    {:ok, _} =
      compile([revoke("fr", figures: [figure]) |> with_figures(%{"people.png" => png})], judge: j)

    assert_received {:verdict_request, %{"shortlist" => shortlist}}
    for item <- shortlist, item.image != nil, do: assert(item.text != "")

    {:error, %Stop{reason: :figure_unavailable}} =
      compile([revoke("fr", figures: [figure]) |> with_figures(%{"people.png" => "tampered"})],
        judge: j
      )
  end

  defp with_figures(run, files),
    do: %{run | figures: fn file -> Map.fetch(files, file) |> ok_or(:enoent) end}

  defp ok_or({:ok, v}, _), do: {:ok, v}
  defp ok_or(:error, e), do: {:error, e}

  describe "contradictions dominate" do
    test "a regression run in French showing English makes the criterion not met, never met" do
      {:ok, candidate} = compile([revoke("fr"), browse("fr", ~s(- heading "People" [level=1]))])
      ac3 = by_id(candidate)["OFF-1/AC-3"]
      assert ac3["verdict"] == "not_met"

      assert [%{"journey" => "browse_people", "partition" => "out", "contradiction" => true}] =
               ac3["contradiction_facts"]
    end

    test "even when every judged result is admitted" do
      table = %Bands{
        version: "bt-1",
        certified_by: "qa lead",
        family: "stub",
        min_confidence: 0.5
      }

      {:ok, candidate} =
        compile([revoke("fr"), browse("fr", ~s(- heading "People" [level=1]))],
          judge: judge(settings: [band_table: table])
        )

      assert by_id(candidate)["OFF-1/AC-3"]["verdict"] == "not_met"
    end

    test "a judged contradiction found by the search is review, or not met once admitted" do
      contradicts = fn text ->
        if text =~ "Actif", do: {"contradicts", 0.95}, else: {"supports", 0.9}
      end

      verdict = fn atoms_ids ->
        fn %{"shortlist" => [first | _]} ->
          if first.text =~ "Actif",
            do: %{
              verdict: "contradicts",
              reason: "dana is still active",
              cited_ids: [first.id],
              confidence: 0.9
            },
            else: %{
              verdict: "supports",
              reason: "ok",
              cited_ids: Enum.take(atoms_ids, 0) ++ [first.id],
              confidence: 0.9
            }
        end
      end

      {:ok, candidate} =
        compile([revoke("en"), revoke("fr")],
          judge: judge(decider: [decide: contradicts], verdicter: [verdict: verdict.([])])
        )

      ac1 = by_id(candidate)["OFF-1/AC-1"]

      assert Enum.any?(
               ac1["contradictions"],
               &(&1["verdict"] == "contradicts" and &1["band"] == "review")
             )

      assert ac1["verdict"] == "review"

      table = %Bands{
        version: "bt-1",
        certified_by: "qa lead",
        family: "stub",
        min_confidence: 0.5
      }

      {:ok, candidate} =
        compile([revoke("en"), revoke("fr")],
          judge:
            judge(
              decider: [decide: contradicts],
              verdicter: [verdict: verdict.([])],
              settings: [band_table: table]
            )
        )

      assert by_id(candidate)["OFF-1/AC-1"]["verdict"] == "not_met"
    end
  end

  test "a verdict below the band table's minimum confidence is review, and the reason and item say why" do
    low = fn %{"shortlist" => [first | _]} ->
      %{
        verdict: "supports",
        reason: "the list shows it",
        cited_ids: [first.id],
        confidence: 0.41
      }
    end

    table = %Bands{version: "bt-1", certified_by: "qa", family: "stub", min_confidence: 0.5}

    {:ok, candidate} =
      compile([revoke("en"), revoke("fr")],
        judge: judge(verdicter: [verdict: low], settings: [band_table: table])
      )

    ac3 = by_id(candidate)["OFF-1/AC-3"]
    why = "the model's confidence 0.41 is below the minimum 0.5 of band table bt-1"
    assert ac3["verdict"] == "review"
    assert Enum.any?(ac3["reasons"], &(&1 =~ why))

    assert %{"band_reason" => ^why, "confidence" => 0.41} =
             item =
             Enum.find(AshAcceptance.Review.items(candidate), &(&1["criterion"] == "OFF-1/AC-3"))

    assert AshAcceptance.Review.intact?(item)
    assert {:blocked, _} = Gate.check(candidate)
  end

  test "a support only on a retry is insufficient" do
    {:ok, candidate} = compile([revoke("en"), revoke("fr", retries: 1, run_id: "ci-2")])
    ac1 = by_id(candidate)["OFF-1/AC-1"]
    assert ac1["verdict"] == "insufficient"
    assert "no first-attempt run of a candidate journey in locale fr" in ac1["reasons"]
    assert [%{"run_id" => "ci-2", "reasons" => [%{"code" => "retried"} | _]}] = candidate.excluded
  end

  test "no world: fixtures are unknown, so the criterion is insufficient, never met" do
    {:ok, candidate} = compile([revoke("en"), revoke("fr")], world: nil)
    assert by_id(candidate)["OFF-1/AC-1"]["verdict"] == "insufficient"
  end

  test "an unreachable criterion is unreachable, never met; an attested one without attestation is insufficient" do
    declared = declared([AshAcceptance.Test.OffboardingSpec, AshAcceptance.Test.UnreachableSpec])
    {:ok, candidate} = compile([revoke("en"), revoke("fr")], declared: declared)
    c = by_id(candidate)
    assert c["OFF-2/AC-1"]["verdict"] == "unreachable"
    assert c["OFF-1/AC-4"]["verdict"] == "insufficient"
  end

  test "a prose criterion is review, never admitted, even under a certified band table" do
    table = %Bands{version: "bt-1", certified_by: "qa lead", family: "stub", min_confidence: 0.5}

    prose = [
      %{
        "id" => "IMP-1/AC-1",
        "version" => 1,
        "wording" => "The people list is in French.",
        "locales" => ["fr"]
      }
    ]

    {:ok, candidate} =
      compile([revoke("fr")],
        prose: prose,
        judge:
          judge(decider: [decide: fn _ -> {"supports", 0.999} end], settings: [band_table: table])
      )

    p = by_id(candidate)["IMP-1/AC-1"]
    assert p["verdict"] == "review"
    assert p["kind"] == "prose"
    assert Enum.all?(p["judged"], &(&1["band"] in ["review", "insufficient"]))

    assert {:error, msg} =
             compile([revoke("fr")], prose: [%{(prose |> hd()) | "id" => "OFF-1/AC-1"}])

    assert msg =~ "reuse"
  end

  describe "deterministic criteria" do
    defp deterministic, do: declared([AshAcceptance.Test.DeterministicSpec])

    test "compile with no judge, and are met on their facts alone" do
      {:ok, candidate} =
        compile([revoke("en"), revoke("fr")], declared: deterministic(), judge: nil)

      c = by_id(candidate)
      assert c["DET-1/AC-1"]["verdict"] == "met"
      assert c["DET-1/AC-2"]["verdict"] == "met"
      assert c["DET-1/AC-1"]["contradictions"] == []
      assert [reason] = c["DET-1/AC-1"]["reasons"]
      assert reason =~ "no judged contradiction search"
      assert candidate.versions["judge"] == nil
      assert Candidate.verify(candidate) == :ok
      assert {:ok, _} = Gate.check(Candidate.to_json(candidate))
    end

    test "a judge given to the compile is neither loaded nor called" do
      raising =
        for stage <- [:embedder, :reranker, :decider, :verdicter],
            do: {stage, {AshAcceptance.Test.RaisingJudge, []}}

      {:ok, candidate} =
        compile([revoke("en"), revoke("fr")],
          declared: deterministic(),
          judge: raising ++ [ledger: {AshAcceptance.Test.MemoryLedger, pid: self()}]
        )

      assert by_id(candidate)["DET-1/AC-1"]["verdict"] == "met"
      assert drain_ledger() == []
    end

    test "a fact that does not hold is not met" do
      {:ok, candidate} =
        compile(
          [revoke("en", deactivate_data_model: data_model(people_en("active"))), revoke("fr")],
          declared: deterministic(),
          judge: nil
        )

      assert by_id(candidate)["DET-1/AC-1"]["verdict"] == "not_met"
      assert by_id(candidate)["DET-1/AC-2"]["verdict"] == "met"
    end

    test "a fact that is unknown is insufficient, never met" do
      {:ok, candidate} =
        compile([revoke("en"), revoke("fr")], declared: deterministic(), judge: nil, world: nil)

      assert by_id(candidate)["DET-1/AC-1"]["verdict"] == "insufficient"
    end

    test "beside a criterion the judge decides, the judge is still required" do
      declared =
        declared([AshAcceptance.Test.DeterministicSpec, AshAcceptance.Test.OffboardingSpec])

      assert {:error, %Stop{reason: :not_configured}} =
               compile([revoke("en"), revoke("fr")], declared: declared, judge: nil)

      {:ok, candidate} = compile([revoke("en"), revoke("fr")], declared: declared)
      c = by_id(candidate)
      assert c["DET-1/AC-1"]["contradictions"] == []
      assert c["OFF-1/AC-1"]["contradictions"] != []
    end

    test "a prose criterion no attestation settles needs the judge" do
      prose = [
        %{"id" => "IMP-1/AC-1", "version" => 1, "wording" => "It is clear.", "locales" => []}
      ]

      assert {:error, %Stop{reason: :not_configured}} =
               compile([revoke("en"), revoke("fr")],
                 declared: deterministic(),
                 judge: nil,
                 prose: prose
               )
    end
  end

  test "re-running gives the same candidate, byte for byte" do
    {:ok, a} = compile([revoke("en"), revoke("fr")])
    {:ok, b} = compile([revoke("fr"), revoke("en")])
    assert Candidate.encode(a) == Candidate.encode(b)
    assert a.digest == b.digest
  end

  describe "judge unavailable is a hard stop, with no candidate" do
    for {name, overrides, stage, reason} <- [
          {"embedding down", [embedder: [fail: {:embed, {:endpoint_down, "refused"}}]], :embedder,
           :endpoint_down},
          {"rerank down", [reranker: [fail: {:rerank, {:endpoint_down, "refused"}}]], :reranker,
           :endpoint_down},
          {"decider down", [decider: [fail: {:decide, {:endpoint_down, "refused"}}]], :decider,
           :endpoint_down},
          {"verdicter HTTP error", [verdicter: [fail: {:verdict, {:http_error, "HTTP 500"}}]],
           :verdicter, :http_error},
          {"identity down", [decider: [fail: {:identity, {:endpoint_down, "refused"}}]], :decider,
           :endpoint_down},
          {"digest mismatch", [decider: [reports_digest: "sha256:aaa", digest: "sha256:bbb"]],
           :canary, :digest_mismatch},
          {"digest unavailable", [decider: [digest: "sha256:bbb"]], :canary, :digest_unavailable}
        ] do
      test name do
        assert {:error, %Stop{stage: unquote(stage), reason: unquote(reason)} = stop} =
                 compile([revoke("en"), revoke("fr")],
                   judge: judge(unquote(Macro.escape(overrides)))
                 )

        assert Exception.message(stop) =~ "judge unavailable"
      end
    end

    test "a canary answered wrongly" do
      assert {:error, %Stop{stage: :canary, reason: :canary_failed}} =
               compile([revoke("en")],
                 judge: judge(decider: [decide: fn _ -> {"irrelevant", 0.9} end])
               )
    end

    test "a timeout" do
      assert {:error, %Stop{reason: :timeout}} =
               compile([revoke("en")],
                 judge: judge(decider: [sleep: 200], settings: [timeout_ms: 50])
               )
    end

    test "a ledger that cannot record" do
      assert {:error, %Stop{stage: :ledger, reason: :record_failed}} =
               compile([revoke("fr")], judge: judge(ledger: [fail: true]))
    end

    test "not configured, or configured without a component" do
      assert {:error, %Stop{reason: :not_configured}} = compile([revoke("en")], judge: nil)
      assert {:error, %Stop{reason: :not_configured}} = Judge.load(nil)

      assert {:error, %Stop{stage: :ledger, reason: :not_configured}} =
               Judge.load(Keyword.delete(StubJudge.config(), :ledger))

      assert_raise Stop, ~r/judge unavailable/, fn ->
        Judge.load!(Keyword.delete(StubJudge.config(), :ledger))
      end
    end

    test "verdict_attempts and verdict_min_reason that are not positive integers stop the load" do
      for bad <- [[verdict_attempts: 0], [verdict_attempts: "3"], [verdict_min_reason: 0]] do
        assert {:error, %Stop{stage: :config, reason: :invalid_config}} =
                 Judge.load(StubJudge.config(settings: bad))
      end
    end

    test "a component that refuses its configuration stops the load" do
      assert {:error, %Stop{stage: :embedder, reason: :zero_day_retention_not_confirmed}} =
               Judge.load(
                 StubJudge.config(embedder: [configure: {:zero_day_retention_not_confirmed, "x"}])
               )
    end

    test "a configure/1 that answers something else, throws or exits is a stop by its type" do
      defmodule OddConfigure do
        def configure(opts), do: opts[:answer].()
      end

      secret = "sk-SECRET"

      for {answer, says} <- [
            {fn -> {:error, :nope} end, "answered an error that is an atom, not"},
            {fn -> {:error, secret} end, "answered an error that is text or bytes, not"},
            {fn -> {:error, {secret, "x"}} end, "answered an error that is a tuple, not"},
            {fn -> :error end, "answered an atom, not {:ok, config}"},
            {fn -> %{key: secret} end, "answered a map, not {:ok, config}"},
            {fn -> exit({:noproc, secret}) end, "stopped: exit of a tuple"},
            {fn -> throw(secret) end, "stopped: throw of text or bytes"},
            {fn -> raise secret end, "raised RuntimeError"},
            {fn -> {:error, {:invalid_config, %{key: secret}}} end,
             "its detail is a map, not text"},
            {fn -> {:error, Stop.new(:x, :invalid_config, {:key, secret})} end,
             "its detail is a tuple, not text"}
          ],
          component <- [:decider, :ledger] do
        config = Keyword.put(StubJudge.config(), component, {OddConfigure, answer: answer})
        assert {:error, %Stop{reason: :invalid_config} = stop} = Judge.load(config)
        assert stop.stage in [component, :x]
        assert stop.detail =~ says
        refute Exception.message(stop) =~ "SECRET"
      end
    end
  end

  describe "the gate" do
    test "passes met and attested, blocks review, insufficient (unless waived), not met and unreachable" do
      {:ok, candidate} =
        compile([revoke("en"), revoke("fr")], attestations: %{"OFF-1/AC-4" => attested_entry()})

      assert {:blocked, [%{"id" => "OFF-1/AC-3", "verdict" => "review"}]} = Gate.check(candidate)

      table = %Bands{
        version: "bt-1",
        certified_by: "qa lead",
        family: "stub",
        min_confidence: 0.5
      }

      {:ok, candidate} =
        compile([revoke("en"), revoke("fr")],
          attestations: %{"OFF-1/AC-4" => attested_entry()},
          judge: judge(settings: [band_table: table])
        )

      assert {:ok, %{"certifiable" => true}} = Gate.check(candidate)

      {:ok, candidate} =
        compile([revoke("en"), revoke("fr")], judge: judge(settings: [band_table: table]))

      assert {:blocked, [%{"id" => "OFF-1/AC-4", "verdict" => "insufficient"}]} =
               Gate.check(candidate)

      assert {:blocked, _} =
               Gate.check(candidate, %{"OFF-1/AC-4" => %{"by" => "qa", "reason" => " "}})

      assert {:ok, %{"waived" => [%{"id" => "OFF-1/AC-4"}]}} =
               Gate.check(candidate, %{
                 "OFF-1/AC-4" => %{"by" => "qa", "reason" => "attested on paper, filed"}
               })
    end

    test "refuses a candidate whose content no longer matches its digest" do
      {:ok, candidate} = compile([revoke("en"), revoke("fr")])
      json = Candidate.to_json(candidate)

      tampered =
        Map.update!(json, "criteria", &Enum.map(&1, fn c -> Map.put(c, "verdict", "met") end))

      assert {:error, _} = Gate.check(tampered)
      assert {:error, _} = Gate.check(Map.put(json, "complete", false))
      assert :ok = candidate |> Candidate.encode() |> Jason.decode!() |> Candidate.verify()
    end
  end
end
