defmodule AshAcceptance.Cascade do
  @moduledoc """
  The decision cascade: how a judged observation, a criterion's contradiction
  search, or a prose criterion is matched to the atoms its runs recorded.

  | Stage | What | Who |
  |---|---|---|
  | 0 filter | the atoms whose run, locale, step, persona and surface fit; locale and step are decided here, never by a model | the caller (`AshAcceptance.Compile`), deterministic |
  | 1 recall | the top `recall_k` atoms: BM25 and embedding cosine, fused | `AshAcceptance.Cascade.Lexical` and the `Embedder` |
  | 2 rerank | order them; keep `decide_k` | the `Reranker` |
  | 3 decide | one supports / contradicts / irrelevant answer per atom, with probabilities; an `irrelevant` at `drop_at` or more is dropped (`AshAcceptance.Bands.drops?/2`) | the `Decider`, text only |
  | 4 verdict | a written reason over the shortlist (`shortlist_k`), figures with their transcription, citing shortlisted ids only | the `Verdicter` |

  Every stage-3 decision and the stage-4 verdict is written to the ledger
  (`AshAcceptance.Ledger`) before it is used. The verdict is banded
  (`AshAcceptance.Bands`): with no certified band table, it is `review`. The
  confidence the verdicter answered with it is what a certified table's
  `min_confidence` is compared with; a result (and its asks) carries it as
  `confidence`, and `band_reason` says why that minimum held a verdict back.
  Neither key is there when there is nothing to say.

  A citation outside the shortlist, or a `supports` / `contradicts` citing
  nothing, that the model still gives at its last ask makes the result
  `insufficient`, whatever the model said (see below). A contradiction search
  runs stage 4 only when stage 3 kept an atom it answered `contradicts`; else
  it found none (`"none"`).

  ## A malformed verdict is asked again

  A stage-4 answer is malformed, of these kinds:

  | kind | when |
  |---|---|
  | `unparsable` | the verdicter answers `bad_response` (not the verdict's JSON), or a verdict that is not one of `Verdicter.verdicts/0` or lacks a field |
  | `uncited` | a `supports` or `contradicts` that cites no atom |
  | `outside_shortlist` | a citation of an id that is not in the shortlist |
  | `blank_reason` | the reason is empty or whitespace |
  | `placeholder_reason` | the reason, trimmed of spaces, punctuation and case, is one of `placeholder_words/0` or nothing |
  | `short_reason` | a `supports` or `contradicts` whose reason is shorter than the judge's `verdict_min_reason` characters (12); a short `insufficient` ("None found.") is an answer |

  The cascade asks a malformed answer again, for any verdicter, with the rules
  it broke (`Prompts.verdict_rules/0`) in the request's `"rules"`, up to the
  judge's `verdict_attempts` asks in all (3). Each ask is its own
  `Judge.call/3`. A well-formed answer is used as it is: an `insufficient`
  with a real reason is never asked again.

  The last ask settles the result, except that a verdict never improves across
  asks (`contradicts` over `insufficient` over `supports`):

    * still malformed at the last ask, an `unparsable` answer stops the
      compile (`bad_response`); a `contradicts` citing shortlisted atoms stays
      `contradicts` with its reason flagged ("contradiction asserted without
      a usable reason (placeholder_reason) in 3 asks: ..."); any other is
      `insufficient`, saying why;
    * an earlier ask more adverse than the last wins: a `contradicts` citing
      shortlisted atoms holds the result at `contradicts`, and a `contradicts`
      citing nothing usable, or an `insufficient` malformed for more than its
      reason, at `insufficient`; the reason names the ask it kept and the later
      answer it was kept over.

  A `contradicts` the cascade kept this way is banded `review`, never admitted:
  a person decides it. A contradiction the model asserted without a usable
  citation (none, or one outside the shortlist), at the last ask or an earlier
  one, is `insufficient` with `model_verdict` `contradicts`
  (`unanchored_contradiction?/1`) and a reason saying so; a contradiction
  search does not read it as none found (`AshAcceptance.Verdict`,
  `AshAcceptance.Review`): it is a review item. Every ask is recorded: a stage-4 result (in the
  candidate) and its ledger entry carry `attempts` and `asks` (each ask's
  `verdict`, `cited_ids`, `reason`, `malformed` kinds and `system`, in order;
  `system` names the system text that was sent, `"journey"` or `"agent"`,
  `Prompts.verdict_system/1`, as the prompt version covers both), and a
  criterion's reason naming a judged result or a contradiction says
  `(verdict after N asks)` (`AshAcceptance.Verdict`).

  Any component that fails stops the compile (`AshAcceptance.Judge.Stop`):
  there is no lexical-only recall, no unranked shortlist, no fallback model.
  """

  alias AshAcceptance.{Bands, Judge}
  alias AshAcceptance.Cascade.{Lexical, Prompts}
  alias AshAcceptance.Evidence.Atom, as: EvAtom
  alias AshAcceptance.Judge.{Decider, Stop, Verdicter}

  @typedoc "What one cascade is asked."
  @type query :: %{
          required(:kind) => :judged | :contradiction | :prose,
          required(:criterion) => String.t(),
          required(:version) => pos_integer(),
          required(:observation) => String.t(),
          required(:claim) => String.t(),
          optional(:locale) => String.t() | nil
        }

  @doc """
  Runs stages 1 to 4 for `query` over the stage-0 `atoms`. `ctx`: `tree`
  (JSON data), `figure` (`fn atom -> {:ok, bytes} | {:error, _}`), and
  `never_admit` (a prose criterion's results are never admitted).
  """
  @spec run(Judge.t(), query(), [EvAtom.t()], map()) :: {:ok, map()} | {:error, Stop.t()}
  def run(%Judge{} = judge, query, atoms, ctx) do
    atoms = atoms |> Enum.reject(&(&1.text == "")) |> Enum.sort_by(& &1.id)
    base = base(query, atoms)

    if atoms == [] do
      {:ok, finish(base, none_or_insufficient(query, "no evidence atom passed stage 0"))}
    else
      with {:ok, recalled} <- recall(judge, query.claim, atoms),
           {:ok, ranked} <- rerank(judge, query.claim, recalled),
           {:ok, decisions} <- decide(judge, query, ranked, ctx) do
        kept = Enum.filter(ranked, &(decisions[&1.id].band == "kept"))

        base =
          Map.merge(base, %{
            "recalled" => Enum.map(recalled, & &1.id),
            "reranked" => Enum.map(ranked, & &1.id),
            "decisions" => decisions_json(ranked, decisions),
            "dropped" => for(a <- ranked, decisions[a.id].band == "dropped", do: a.id)
          })

        cond do
          query.kind == :contradiction and
              not Enum.any?(kept, &(decisions[&1.id].answer == "contradicts")) ->
            {:ok,
             finish(base, %{
               "verdict" => "none",
               "reason" => "stage 3 found no atom that contradicts it"
             })}

          kept == [] ->
            {:ok,
             finish(base, none_or_insufficient(query, "stage 3 dropped every atom as irrelevant"))}

          true ->
            shortlist = shortlist(judge, query, kept, decisions)
            verdict(judge, query, shortlist, decisions, base, ctx)
        end
      end
    end
  end

  defp base(query, atoms) do
    %{
      "kind" => Atom.to_string(query.kind),
      "criterion" => query.criterion,
      "observation" => query.observation,
      "locale" => query[:locale],
      "claim" => query.claim,
      "stage0" => Enum.map(atoms, & &1.id),
      "recalled" => [],
      "reranked" => [],
      "decisions" => [],
      "dropped" => [],
      "shortlist" => [],
      "cited" => [],
      "reason" => nil,
      "model_verdict" => nil,
      "citation_error" => nil,
      "band" => nil,
      "band_table_version" => nil
    }
  end

  defp none_or_insufficient(%{kind: :contradiction}, reason),
    do: %{"verdict" => "none", "reason" => reason}

  defp none_or_insufficient(_query, reason),
    do: %{"verdict" => "insufficient", "reason" => reason}

  defp finish(base, %{"verdict" => verdict} = result) do
    band = if verdict in ["none", "insufficient"], do: verdict, else: result["band"]
    Map.merge(base, Map.put(result, "band", band))
  end

  # --- stage 1 --------------------------------------------------------------------

  defp recall(judge, claim, atoms) do
    {module, conf} = Judge.component(judge, :embedder)
    texts = Enum.map(atoms, & &1.text)

    with {:ok, [query_vector]} <- vectors(judge, fn -> module.embed(conf, [claim], :query) end, 1),
         {:ok, vectors} <-
           vectors(judge, fn -> module.embed(conf, texts, :document) end, length(texts)) do
      indexes =
        Lexical.fuse(
          [Lexical.rank(claim, texts), Lexical.cosine_rank(query_vector, vectors)],
          judge.recall_k
        )

      {:ok, Enum.map(indexes, &Enum.at(atoms, &1))}
    end
  end

  defp vectors(judge, fun, n) do
    case Judge.call(judge, :embedder, fun) do
      {:ok, vs} when is_list(vs) and length(vs) == n ->
        if Enum.all?(vs, &(is_list(&1) and &1 != [] and Enum.all?(&1, fn x -> is_number(x) end))),
          do: {:ok, vs},
          else:
            {:error, Stop.new(:embedder, :bad_response, "an embedding is not a list of numbers")}

      {:ok, vs} ->
        {:error,
         Stop.new(
           :embedder,
           :bad_response,
           "expected #{n} embeddings, got #{if is_list(vs), do: length(vs), else: "none"}"
         )}

      {:error, _} = error ->
        error
    end
  end

  # --- stage 2 --------------------------------------------------------------------

  defp rerank(judge, claim, atoms) do
    {module, conf} = Judge.component(judge, :reranker)
    n = length(atoms)

    case Judge.call(judge, :reranker, fn ->
           module.rerank(conf, claim, Enum.map(atoms, & &1.text), n)
         end) do
      {:ok, ranked} when is_list(ranked) ->
        indexes = for %{index: i} <- ranked, do: i

        if ranked != [] and length(ranked) == length(indexes) and
             Enum.all?(indexes, &(is_integer(&1) and &1 >= 0 and &1 < n)) and
             length(Enum.uniq(indexes)) == length(indexes) do
          {:ok, indexes |> Enum.take(judge.decide_k) |> Enum.map(&Enum.at(atoms, &1))}
        else
          {:error,
           Stop.new(:reranker, :bad_response, "the ranking does not index the documents given")}
        end

      {:ok, _other} ->
        {:error, Stop.new(:reranker, :bad_response, "the ranking is not a list")}

      {:error, _} = error ->
        error
    end
  end

  # --- stage 3 --------------------------------------------------------------------

  defp decide(judge, query, atoms, ctx) do
    {module, conf} = Judge.component(judge, :decider)
    request = Prompts.decision(query.claim)
    candidates = Enum.map(atoms, &%{id: &1.id, text: &1.text})

    with {:ok, answers} <-
           Judge.call(judge, :decider, fn -> module.decide(conf, request, candidates) end),
         :ok <- valid_decisions(answers, length(atoms)) do
      drops? = Bands.drops?(judge.band_table, judge.identities[:decider])

      decisions =
        atoms
        |> Enum.zip(answers)
        |> Map.new(fn {atom, %{answer: answer, probabilities: p}} ->
          dropped? =
            drops? and answer == "irrelevant" and (p["irrelevant"] || 0) >= judge.drop_at

          {atom.id,
           %{answer: answer, probabilities: p, band: if(dropped?, do: "dropped", else: "kept")}}
        end)

      atoms
      |> Enum.reduce_while(:ok, fn atom, :ok ->
        d = decisions[atom.id]

        entry =
          entry(judge, query, ctx, "decision", [atom], %{
            "value" => d.answer,
            "probabilities" => d.probabilities,
            "confidence" => d.probabilities[d.answer],
            "band" => d.band,
            "profile" => "decision",
            "identity" => judge.identities[:decider]
          })

        case record(judge, entry) do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)
      |> case do
        :ok -> {:ok, decisions}
        error -> error
      end
    end
  end

  defp valid_decisions(answers, n) when is_list(answers) and length(answers) == n do
    if Enum.all?(answers, &valid_decision?/1),
      do: :ok,
      else:
        {:error,
         Stop.new(
           :decider,
           :bad_response,
           "a decision is not one of #{inspect(Decider.options())} with probabilities summing to 1"
         )}
  end

  defp valid_decisions(_answers, n),
    do: {:error, Stop.new(:decider, :bad_response, "expected #{n} decisions")}

  defp valid_decision?(%{answer: answer, probabilities: %{} = p}) do
    answer in Decider.options() and Enum.all?(Map.keys(p), &(&1 in Decider.options())) and
      Enum.all?(Map.values(p), &(is_number(&1) and &1 >= 0 and &1 <= 1)) and
      abs(Enum.sum(Map.values(p)) - 1) < 0.01
  end

  defp valid_decision?(_), do: false

  defp decisions_json(atoms, decisions) do
    for a <- atoms do
      d = decisions[a.id]

      %{
        "atom" => a.id,
        "answer" => d.answer,
        "probabilities" => d.probabilities,
        "band" => d.band
      }
    end
  end

  # --- stage 4 --------------------------------------------------------------------

  @placeholders ~w(placeholder reason string text n/a na null nil todo tbd tba)
  @reason_kinds ["blank_reason", "placeholder_reason", "short_reason"]

  @doc "The words a verdict's whole reason may not be (`placeholder_reason`): what a model echoes from a schema."
  @spec placeholder_words() :: [String.t()]
  def placeholder_words, do: @placeholders

  defp shortlist(judge, %{kind: :contradiction}, kept, decisions) do
    {against, others} = Enum.split_with(kept, &(decisions[&1.id].answer == "contradicts"))
    Enum.take(against ++ others, judge.shortlist_k)
  end

  defp shortlist(judge, _query, kept, _decisions), do: Enum.take(kept, judge.shortlist_k)

  defp verdict(judge, query, shortlist, decisions, base, ctx) do
    ids = Enum.map(shortlist, & &1.id)

    with {:ok, items} <- shortlist_items(shortlist, ctx),
         {:ok, asks} <- ask(judge, query.claim, items, ids, [], source(shortlist)) do
      settled = settle(asks, ids)
      decided = Map.new(decisions, fn {id, d} -> {id, d} end)

      # The confidence is of the verdict the model gave: a result that settled to
      # another verdict has none.
      confidence = if settled.verdict == settled.model_verdict, do: settled.confidence

      {band, table_version, band_reason} =
        band(judge, settled, decided,
          confidence: confidence,
          never_admit: (ctx[:never_admit] || false) or settled.flagged
        )

      result =
        %{
          "verdict" => settled.verdict,
          "model_verdict" => settled.model_verdict,
          "reason" => settled.reason,
          "cited" => settled.cited,
          "citation_error" => settled.citation_error,
          "shortlist" => ids,
          "band" => Atom.to_string(band),
          "band_table_version" => table_version,
          "attempts" => length(asks),
          "asks" => asks
        }
        |> put_present("confidence", confidence)
        |> put_present("band_reason", band_reason)

      entry =
        judge
        |> entry(query, ctx, "verdict", shortlist, %{
          "value" => settled.verdict,
          "confidence" => confidence,
          "reason" => settled.reason,
          "cited_ids" => settled.cited,
          "band" => Atom.to_string(band),
          "band_table_version" => table_version,
          "profile" => "generative",
          "identity" => judge.identities[:verdicter]
        })
        |> Map.merge(%{"attempts" => length(asks), "asks" => asks})

      with :ok <- record(judge, entry), do: {:ok, Map.merge(base, result)}
    end
  end

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  # The verdict system text follows the evidence source: an agent run's atoms are
  # addressed `agent:<agent>` (AshAcceptance.Evidence.Atom), a journey's are not.
  defp source([%{journey: "agent:" <> _} | _]), do: :agent
  defp source(_atoms), do: :journey

  # Asks the verdicter, and asks a malformed answer again with the rules it broke
  # spelled out, up to the judge's `verdict_attempts` asks in all. `{:ok, asks}`:
  # every ask, in order (`%{"verdict", "cited_ids", "reason", "malformed", "system"}`), the
  # last well-formed or the last allowed; or the stop of a call that failed, or of an
  # answer still unparsable at the last ask.
  defp ask(judge, claim, items, ids, asks, source) do
    {module, conf} = Judge.component(judge, :verdicter)
    request = Prompts.verdict(claim, items, rules(asks), source)

    answered =
      with {:ok, answer} <- Judge.call(judge, :verdicter, fn -> module.verdict(conf, request) end),
           do: valid_verdict(answer)

    this =
      case answered do
        {:ok, a} ->
          %{
            "verdict" => a.verdict,
            "cited_ids" => a.cited_ids,
            "reason" => a.reason,
            "malformed" => malformed(a, ids, judge.verdict_min_reason),
            "system" => Atom.to_string(source)
          }
          |> put_present("confidence", Bands.confidence(a[:confidence]))

        {:error, %Stop{reason: :bad_response, detail: detail}} ->
          %{
            "verdict" => nil,
            "cited_ids" => [],
            "reason" => nil,
            "malformed" => ["unparsable"],
            "system" => Atom.to_string(source),
            "error" => detail
          }

        {:error, stop} ->
          stop
      end

    asks = asks ++ [this]

    case this do
      %Stop{} = stop ->
        {:error, stop}

      %{"malformed" => [_ | _]} when length(asks) < judge.verdict_attempts ->
        ask(judge, claim, items, ids, asks, source)

      %{"malformed" => ["unparsable"]} ->
        {:error, Stop.new(:verdicter, :bad_response, "#{this["error"]} (#{length(asks)} asks)")}

      _ ->
        {:ok, asks}
    end
  end

  # The result `asks` settle to. A result only grows more adverse across asks, by
  # rank: supports 0, insufficient 1, a contradiction asserted without a usable
  # citation 2 (an `insufficient` that is still a review item, see
  # `unanchored_contradiction?/1`), contradicts citing shortlisted atoms 3. The last
  # ask settles it unless an earlier ask ranks higher; then that ask settles it,
  # flagged for a person, its reason naming the ask kept and the answer it was kept
  # over.
  defp settle(asks, ids) do
    n = length(asks)
    # Only a parsed last ask settles (an unparsable one stopped the compile).
    last = settle_last(List.last(asks), ids, n)

    {a, i} =
      asks
      |> Enum.with_index(1)
      |> Enum.reject(fn {a, _i} -> a["verdict"] == nil end)
      |> Enum.max_by(fn {a, _i} -> floor_rank(a, ids) end)

    if floor_rank(a, ids) > result_rank(last),
      do: overridden(a, i, n, last, ids),
      else: last
  end

  @doc """
  Whether a stage-4 result is a contradiction the model asserted without a usable
  citation (none, or one outside the shortlist): `insufficient`, yet a person
  must look at it, so a contradiction search does not read it as none found.
  Only a result that records its `asks` (compiled with asking again) is one: a
  candidate compiled before keeps the verdicts and review items it was
  compiled with.
  """
  @spec unanchored_contradiction?(map()) :: boolean()
  def unanchored_contradiction?(r),
    do:
      is_list(r["asks"]) and r["verdict"] == "insufficient" and
        r["model_verdict"] == "contradicts"

  defp result_rank(%{verdict: "contradicts"}), do: 3
  defp result_rank(%{verdict: "insufficient", model_verdict: "contradicts"}), do: 2
  defp result_rank(%{verdict: "insufficient"}), do: 1
  defp result_rank(%{verdict: "supports"}), do: 0

  defp settle_last(a, ids, n) do
    outside = Enum.reject(a["cited_ids"], &(&1 in ids))
    reason_only = a["malformed"] != [] and Enum.all?(a["malformed"], &(&1 in @reason_kinds))

    base = %{
      verdict: a["verdict"],
      model_verdict: a["verdict"],
      reason: a["reason"],
      cited: a["cited_ids"],
      confidence: a["confidence"],
      citation_error: nil,
      flagged: false
    }

    cond do
      outside != [] ->
        unanchored(%{
          base
          | verdict: "insufficient",
            citation_error: "cited #{inspect(outside)}, outside the shortlist"
        })

      "uncited" in a["malformed"] ->
        unanchored(%{
          base
          | verdict: "insufficient",
            citation_error: "a #{a["verdict"]} verdict that cites no atom"
        })

      reason_only and a["verdict"] == "contradicts" ->
        %{
          base
          | flagged: true,
            reason:
              "contradiction asserted without a usable reason (#{kinds(a)}) in #{asks_text(n)}: " <>
                inspect(a["reason"])
        }

      reason_only ->
        %{
          base
          | verdict: "insufficient",
            reason: "no usable reason in #{asks_text(n)} (#{kinds(a)}): #{inspect(a["reason"])}"
        }

      true ->
        base
    end
  end

  # A contradiction without a usable citation names that in its reason, so the review
  # item and the criterion's reason say why a person must look.
  defp unanchored(%{model_verdict: "contradicts"} = r),
    do: %{
      r
      | flagged: true,
        reason:
          "contradiction asserted without a usable citation (#{r.citation_error}): " <>
            inspect(r.reason)
    }

  defp unanchored(r), do: r

  # How adverse an ask holds the result at least (the ranks of `settle/2`): a
  # contradicts citing shortlisted atoms 3; a contradicts citing nothing usable 2;
  # an insufficient malformed for more than a blank or placeholder reason 1.
  defp floor_rank(%{"verdict" => "contradicts", "cited_ids" => [_ | _] = cited}, ids),
    do: if(Enum.all?(cited, &(&1 in ids)), do: 3, else: 2)

  defp floor_rank(%{"verdict" => "contradicts"}, _ids), do: 2

  defp floor_rank(%{"verdict" => "insufficient", "malformed" => kinds}, _ids),
    do: if(kinds != [] and Enum.all?(kinds, &(&1 in @reason_kinds)), do: 0, else: 1)

  defp floor_rank(_ask, _ids), do: 0

  defp overridden(a, i, n, last, ids) do
    said = "ask #{i} of #{n} answered #{a["verdict"]}"
    why = if a["malformed"] == [], do: "", else: " (#{kinds(a)})"
    kept = "kept over the later #{last.model_verdict}: #{inspect(a["reason"])}"

    case floor_rank(a, ids) do
      3 ->
        %{
          verdict: "contradicts",
          model_verdict: "contradicts",
          reason: "contradiction #{said}#{why}, #{kept}",
          cited: a["cited_ids"],
          confidence: a["confidence"],
          citation_error: nil,
          flagged: true
        }

      2 ->
        %{
          verdict: "insufficient",
          model_verdict: "contradicts",
          reason: "contradiction asserted without a usable citation: #{said}#{why}, #{kept}",
          cited: [],
          confidence: nil,
          citation_error: nil,
          flagged: true
        }

      1 ->
        %{
          verdict: "insufficient",
          model_verdict: a["verdict"],
          reason: "#{said}#{why}, #{kept}",
          cited: [],
          confidence: nil,
          citation_error: nil,
          flagged: true
        }
    end
  end

  defp kinds(ask), do: Enum.join(ask["malformed"], ", ")
  defp asks_text(1), do: "1 ask"
  defp asks_text(n), do: "#{n} asks"

  defp rules(asks) do
    asks
    |> Enum.flat_map(& &1["malformed"])
    |> Enum.map(&rule/1)
    |> Enum.uniq()
    |> Enum.map(&Keyword.fetch!(Prompts.verdict_rules(), &1))
  end

  defp rule("unparsable"), do: :json
  defp rule("uncited"), do: :cite
  defp rule("outside_shortlist"), do: :shortlist
  defp rule(_reason_kind), do: :reason

  defp malformed(%{verdict: verdict, reason: reason, cited_ids: cited}, ids, min_reason) do
    citation =
      cond do
        Enum.any?(cited, &(&1 not in ids)) -> ["outside_shortlist"]
        verdict in ["supports", "contradicts"] and cited == [] -> ["uncited"]
        true -> []
      end

    # Invisible format characters (a zero-width space) are not a reason.
    visible = reason |> String.replace(~r/\p{Cf}/u, "") |> String.trim()
    citation ++ reason_kind(visible, verdict, min_reason)
  end

  defp reason_kind("", _verdict, _min_reason), do: ["blank_reason"]

  defp reason_kind(reason, verdict, min_reason) do
    bare = Regex.replace(~r/^[\s\p{P}\p{S}]+|[\s\p{P}\p{S}]+$/u, String.downcase(reason), "")

    cond do
      bare == "" or bare in @placeholders -> ["placeholder_reason"]
      # A short insufficient ("None found.", "Aucune.") is an answer, not a flake.
      verdict != "insufficient" and String.length(reason) < min_reason -> ["short_reason"]
      true -> []
    end
  end

  defp shortlist_items(shortlist, ctx) do
    Enum.reduce_while(shortlist, {:ok, []}, fn atom, {:ok, acc} ->
      item = %{id: atom.id, text: atom.text, kind: Atom.to_string(atom.kind), image: nil}

      case atom.kind do
        :figure ->
          case ctx.figure.(atom) do
            {:ok, bytes} when is_binary(bytes) ->
              if EvAtom.sha256(bytes) == atom.figure.file_sha256,
                do: {:cont, {:ok, acc ++ [%{item | image: bytes}]}},
                else:
                  {:halt,
                   {:error,
                    Stop.new(
                      :verdicter,
                      :figure_unavailable,
                      "figure #{atom.figure.file} does not hash to its manifest digest"
                    )}}

            _ ->
              {:halt,
               {:error,
                Stop.new(
                  :verdicter,
                  :figure_unavailable,
                  "figure #{atom.figure.file} of run #{atom.run} cannot be read"
                )}}
          end

        _ ->
          {:cont, {:ok, acc ++ [item]}}
      end
    end)
  end

  defp valid_verdict(%{verdict: v, reason: r, cited_ids: ids} = answer)
       when is_binary(r) and is_list(ids) do
    if v in Verdicter.verdicts() and Enum.all?(ids, &is_binary/1),
      do: {:ok, answer},
      else:
        {:error,
         Stop.new(
           :verdicter,
           :bad_response,
           "the verdict is not one of #{inspect(Verdicter.verdicts())}"
         )}
  end

  defp valid_verdict(_),
    do:
      {:error,
       Stop.new(:verdicter, :bad_response, "the verdict lacks verdict, reason or cited_ids")}

  # --- the ledger -----------------------------------------------------------------

  defp entry(_judge, query, ctx, kind, atoms, fields) do
    identity = fields["identity"] || %{}
    question = "ash_acceptance:#{query.criterion}##{query.observation}"

    %{
      "question_id" => question,
      "question_hash" => EvAtom.sha256(question <> "\n" <> query.claim),
      "question_version" => query.version,
      "family" => "ash_acceptance",
      "subject_type" => "criterion",
      "subject_id" => query.criterion,
      "predicate_id" => query.observation,
      "answer_kind" => kind,
      "value" => fields["value"],
      "probabilities" => fields["probabilities"],
      "confidence" => fields["confidence"],
      "reason" => fields["reason"],
      "cited_ids" => fields["cited_ids"] || [],
      "atom_ids" => Enum.map(atoms, & &1.id),
      "state_digest" => EvAtom.sha256(Enum.map_join(atoms, "\n", & &1.digest)),
      "model_version" => identity["model"],
      "model_digest" => identity["digest"],
      "runtime_version" => identity["runtime"],
      "profile" => fields["profile"],
      "prompt_version" =>
        Prompts.versions()[if(kind == "decision", do: "decision", else: "verdict")],
      "band" => fields["band"],
      "band_table_version" => fields["band_table_version"],
      "locale" => query[:locale],
      "run_ids" => atoms |> Enum.map(& &1.run) |> Enum.uniq() |> Enum.sort(),
      "tree" => ctx[:tree]
    }
    |> put_present("instrument", identity["instrument"])
  end

  # A ledger's own code (`:enospc`) says what to fix. Anything else may hold the entry.
  defp ledger_error(reason) when is_atom(reason), do: inspect(reason)
  defp ledger_error(reason), do: Judge.type(reason)

  defp record(judge, entry) do
    {module, conf} = Judge.component(judge, :ledger)

    case Judge.call(judge, :ledger, fn ->
           case module.record(conf, entry) do
             :ok ->
               {:ok, :recorded}

             {:error, reason} ->
               {:error, {:record_failed, "answered an error: #{ledger_error(reason)}"}}

             other ->
               {:error, {:record_failed, "answered #{Judge.type(other)}, not :ok"}}
           end
         end) do
      {:ok, :recorded} ->
        :ok

      {:error, %Stop{} = stop} ->
        {:error,
         %{
           stop
           | stage: :ledger,
             reason: if(stop.reason in [:timeout, :raised], do: stop.reason, else: :record_failed)
         }}
    end
  end

  # A table certified for another model or instrument admits nothing here (a compile
  # under one has already refused).
  defp band(judge, settled, decided, opts) do
    case Bands.admits(judge.band_table, judge.identities) do
      :ok ->
        Bands.band(settled.verdict, settled.cited, decided, judge.band_table, opts)

      {:error, why} ->
        {band, nil, nil} = Bands.band(settled.verdict, settled.cited, decided, nil, opts)
        {band, nil, if(band == :review, do: why)}
    end
  end

  # --- the canary -----------------------------------------------------------------

  @canary_claim "The page's main heading reads People."
  @canary_atoms [
    %{id: "C1", text: ~s(- heading "People" [level=1])},
    %{id: "C2", text: ~s(- button "Save")}
  ]

  @doc """
  The canary a judge must pass before a compile (`AshAcceptance.Judge.ready/1`):
  each component answers a fixed question whose answer is known. The embedder
  embeds two texts; the reranker ranks the heading first; the decider answers
  `supports` for the heading; the verdicter answers `supports` citing it, and
  only shortlisted ids. Nothing is recorded in the ledger.
  """
  @spec canary(Judge.t()) :: :ok | {:error, Stop.t()}
  def canary(judge) do
    texts = Enum.map(@canary_atoms, & &1.text)
    {embedder, e} = Judge.component(judge, :embedder)
    {reranker, r} = Judge.component(judge, :reranker)
    {decider, d} = Judge.component(judge, :decider)
    {verdicter, v} = Judge.component(judge, :verdicter)

    with {:ok, _} <- vectors(judge, fn -> embedder.embed(e, texts, :document) end, 2),
         {:ok, [%{index: 0} | _]} <-
           canary_call(judge, :reranker, fn -> reranker.rerank(r, @canary_claim, texts, 2) end),
         {:ok, [%{answer: "supports"} | _]} <-
           canary_call(judge, :decider, fn ->
             decider.decide(d, Prompts.decision(@canary_claim), Enum.take(@canary_atoms, 1))
           end),
         {:ok, %{verdict: "supports", cited_ids: cited}} when cited != [] <-
           canary_call(judge, :verdicter, fn ->
             verdicter.verdict(
               v,
               Prompts.verdict(@canary_claim, Enum.map(@canary_atoms, &Map.put(&1, :image, nil)))
             )
           end),
         true <- Enum.all?(cited, &(&1 in ["C1", "C2"])) do
      :ok
    else
      {:error, %Stop{}} = error ->
        error

      other ->
        {:error,
         Stop.new(
           :canary,
           :canary_failed,
           "a canary answered #{inspect(other, limit: 4, printable_limit: 120)}"
         )}
    end
  end

  defp canary_call(judge, stage, fun) do
    case Judge.call(judge, stage, fun) do
      {:ok, value} -> {:ok, value}
      {:error, %Stop{} = stop} -> {:error, stop}
    end
  end
end
