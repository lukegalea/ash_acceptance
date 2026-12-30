defmodule AshAcceptance.Review do
  @moduledoc """
  The items of a certification candidate a person must decide, and what their
  decisions make of each criterion's verdict. Pure: it reads a candidate's JSON
  data (`AshAcceptance.Candidate.to_json/1`, or the same data read back from
  storage) and the decisions a host stored, and changes neither.

  ## Review items

  A model's answer is advisory until a certified band table admits it
  (`AshAcceptance.Bands`). Every answer no band admitted is an item for a
  person:

    * `"judged"`: a judged observation's result that is not admitted and not
      `insufficient` (an `insufficient` result is unknown, not a question);
    * `"contradiction"`: a contradiction search that answered `contradicts`
      and was not admitted, or whose model asserted a contradiction without a
      usable citation (`AshAcceptance.Cascade.unanchored_contradiction?/1`:
      `insufficient`, `model_verdict` `contradicts`; only a result that
      records its `asks`, so an older candidate's items do not change);
    * `"prose"`: every result of a prose criterion, which a person decides
      until it is typed.

  These are exactly the results that make `AshAcceptance.Verdict` say
  `review`. Each item carries what a reviewer needs: the claim, the model's
  verdict and written reason, the atoms it cited and shortlisted with their
  digests (the atoms themselves are the candidate's `atoms`), and its own
  `digest`, the SHA-256 of all that. Its `id` (`"R"` and 12 hex digits) is
  derived from its criterion, kind, observation and locale, so the same
  candidate gives the same ids.

  ## Decisions

  A decision is a person's answer to the item's question, in the model's
  vocabulary: `"supports"` (the criterion holds there), `"contradicts"` (it
  does not) or `"insufficient"` (the evidence cannot tell). It is stored by the
  host as `%{"item" => id, "item_digest" => digest, "decision" => ...,
  "by" => person, "reason" => text}`: the digest binds it to the evidence the
  person saw. `check_decision/3` refuses one that does not fit.

  ## Effective verdicts

  `effective/2` applies the decisions to the criteria. A decision can only
  resolve what a model left open, never overturn a fact:

    * `not_met`, `met`, `attested`, `unreachable` and `retired` stay as they are;
    * `insufficient` stays `insufficient`, unless a person found a
      contradiction (`not_met`);
    * `review` becomes `not_met` when any of its items was decided
      `contradicts`, `insufficient` when any was decided `insufficient` or is
      still undecided, and `met` only when every item was decided `supports`.

  So a model's `supports` never becomes `met` without a person's decision.
  """

  alias AshAcceptance.Candidate
  alias AshAcceptance.Evidence.Atom, as: EvAtom

  @decisions ~w(supports contradicts insufficient)
  @kinds ~w(judged contradiction prose)

  @doc "The decisions a person may make on an item."
  @spec decisions() :: [String.t()]
  def decisions, do: @decisions

  @doc "The kinds of review item."
  @spec kinds() :: [String.t()]
  def kinds, do: @kinds

  @doc "The review items of `candidate`, ordered by criterion, kind, observation and locale."
  @spec items(Candidate.t() | map()) :: [map()]
  def items(%Candidate{} = c), do: c |> Candidate.to_json() |> items()

  def items(%{"criteria" => criteria} = json) do
    atoms = json["atoms"] || %{}

    for c <- criteria,
        {kind, result} <- results(c),
        do: item(c, kind, result, atoms)
  end

  # A prose result with no evidence atom has nothing to review: its criterion is
  # `insufficient` (`AshAcceptance.Verdict.prose/1`), waived or given evidence.
  defp results(%{"kind" => "prose"} = c),
    do: for(r <- c["judged"] || [], (r["stage0"] || []) != [], do: {"prose", r})

  defp results(%{"kind" => "agent"}), do: []
  defp results(%{"kind" => "evidence_record"}), do: []

  defp results(c) do
    judged =
      for r <- c["judged"] || [],
          r["band"] != "admitted",
          r["verdict"] != "insufficient",
          do: {"judged", r}

    contradictions =
      for r <- c["contradictions"] || [],
          (r["verdict"] == "contradicts" and r["band"] != "admitted") or
            AshAcceptance.Cascade.unanchored_contradiction?(r),
          do: {"contradiction", r}

    judged ++ contradictions
  end

  defp item(c, kind, r, atoms) do
    cited = r["cited"] || []
    shortlist = r["shortlist"] || []

    evidence =
      for id <- Enum.uniq(cited ++ shortlist),
          digest = get_in(atoms, [id, "digest"]),
          into: %{},
          do: {id, digest}

    body = %{
      "criterion" => c["id"],
      "criterion_version" => c["version"],
      "criterion_verdict" => c["verdict"],
      "kind" => kind,
      "observation" => r["observation"],
      "locale" => r["locale"],
      "claim" => r["claim"],
      "model_verdict" => r["verdict"],
      "band" => r["band"],
      "reason" => r["reason"],
      "cited" => cited,
      "shortlist" => shortlist,
      "evidence" => evidence
    }

    # Only when a band table's minimum confidence held it back, so an item of a
    # candidate without one keeps its digest.
    body =
      case r["band_reason"] do
        nil ->
          body

        why ->
          Map.merge(body, %{"band_reason" => why, "confidence" => r["confidence"]})
      end

    body
    |> Map.put("id", item_id(c["id"], kind, r["observation"], r["locale"]))
    |> Map.put("digest", digest(body))
  end

  @doc "The id of the item of `criterion`, `kind`, `observation` and `locale`."
  @spec item_id(String.t(), String.t(), String.t() | nil, String.t() | nil) :: String.t()
  def item_id(criterion, kind, observation, locale) do
    "R" <>
      binary_part(EvAtom.sha256(Jason.encode!([criterion, kind, observation, locale])), 0, 12)
  end

  @doc """
  Whether `item` (as `items/1` gives it, or read back from storage) still hashes
  to its digest.
  """
  @spec intact?(map()) :: boolean()
  def intact?(%{"digest" => d} = item),
    do: digest(Map.drop(item, ["id", "digest"])) == d

  def intact?(_item), do: false

  @doc """
  Checks a decision against the candidate before a host stores it. `decision`
  is `%{"item", "item_digest", "decision", "by", "reason"}`; `opts`:

    * `qa?` (required): whether the person deciding holds the role that may
      decide (the host knows its people; the package does not);
    * `seen` (required): `%{"candidate" => digest, "tree" => tree id}`, what the
      person was shown; a decision on another candidate, or on a tree that has
      moved on, is stale;
    * `decided`: the decisions already stored;
    * `signatures`: the signatures already stored. Once one exists the
      candidate is closed: nothing a signature covers may change.

  Returns `:ok` or `{:refused, reason}`.
  """
  @spec check_decision(Candidate.t() | map(), map(), keyword()) :: :ok | {:refused, String.t()}
  def check_decision(candidate, decision, opts) do
    candidate = json(candidate)

    item = Enum.find(items(candidate), &(&1["id"] == decision["item"]))
    seen = Keyword.fetch!(opts, :seen)

    cond do
      Keyword.fetch!(opts, :qa?) != true ->
        {:refused, "only a person who holds the QA role may decide a review item"}

      Keyword.get(opts, :signatures, []) != [] ->
        {:refused, "signing has started: the candidate takes no more decisions"}

      match?({:error, _}, Candidate.verify(candidate)) ->
        {:refused, "the candidate does not verify: #{elem(Candidate.verify(candidate), 1)}"}

      seen["candidate"] != candidate["digest"] or seen["tree"] != candidate["tree"]["id"] ->
        {:refused, "the decision is stale: it was made on another candidate or tree"}

      is_nil(item) ->
        {:refused, "#{inspect(decision["item"])} is not a review item of this candidate"}

      decision["item_digest"] != item["digest"] ->
        {:refused, "the item's evidence is not the evidence the decision was made on"}

      decision["decision"] not in @decisions ->
        {:refused, "a decision is one of #{Enum.join(@decisions, ", ")}"}

      not AshAcceptance.Gate.written?(decision["by"]) ->
        {:refused, "a decision names the person who made it"}

      Enum.any?(Keyword.get(opts, :decided, []), &(&1["item"] == decision["item"])) ->
        {:refused, "item #{decision["item"]} is already decided"}

      true ->
        :ok
    end
  end

  @doc """
  The criteria of `candidate` with the verdict `decisions` leave (see the
  moduledoc). Each keeps its `"id"`, and gains `"candidate_verdict"` (the
  compiled one), `"verdict"` and `"reasons"` (the effective ones) and
  `"undecided"` (its item ids no decision answers). A decision whose
  `item_digest` is not its item's does not count.
  """
  @spec effective(Candidate.t() | map(), [map()]) :: [map()]
  def effective(candidate, decisions) do
    candidate = json(candidate)
    by_item = Map.new(decisions, &{&1["item"], &1})
    items = items(candidate) |> Enum.group_by(& &1["criterion"])

    for c <- candidate["criteria"] do
      own = Map.get(items, c["id"], [])

      answers =
        for i <- own do
          digest = i["digest"]

          case by_item[i["id"]] do
            %{"item_digest" => ^digest, "decision" => v} = dec -> {i, v, dec}
            _none -> {i, nil, nil}
          end
        end

      {verdict, reasons} = apply_decisions(c, answers)

      %{
        "id" => c["id"],
        "version" => c["version"],
        "hash" => c["hash"],
        "candidate_verdict" => c["verdict"],
        "verdict" => verdict,
        "reasons" => reasons,
        "undecided" => for({i, nil, _} <- answers, do: i["id"])
      }
    end
  end

  defp apply_decisions(%{"verdict" => v} = c, answers) when v in ["review", "insufficient"] do
    contradicted = for {i, "contradicts", d} <- answers, do: said(i, d)
    insufficient = for {i, "insufficient", d} <- answers, do: said(i, d)
    undecided = for {i, nil, _} <- answers, do: "item #{i["id"]} (#{where(i)}) is not decided"

    cond do
      contradicted != [] -> {"not_met", contradicted}
      v == "insufficient" -> {"insufficient", c["reasons"] || []}
      insufficient != [] or undecided != [] -> {"insufficient", insufficient ++ undecided}
      true -> {"met", for({i, "supports", d} <- answers, do: said(i, d))}
    end
  end

  defp apply_decisions(c, _answers), do: {c["verdict"], c["reasons"] || []}

  defp said(i, d) do
    reason = if AshAcceptance.Gate.written?(d["reason"]), do: ": #{d["reason"]}", else: ""
    "#{where(i)}: #{d["by"]} decided #{d["decision"]}#{reason}"
  end

  defp where(i), do: "#{i["kind"]} #{i["observation"]} in #{i["locale"]}"

  @doc false
  def json(%Candidate{} = c), do: c |> Candidate.to_json() |> Jason.encode!() |> Jason.decode!()
  def json(%{} = json), do: json

  defp digest(body), do: body |> Jason.encode!() |> Jason.decode!() |> canonical()

  defp canonical(data), do: data |> AshJourneys.Ir.canonical_json() |> EvAtom.sha256()
end
