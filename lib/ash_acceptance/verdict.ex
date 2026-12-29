defmodule AshAcceptance.Verdict do
  @moduledoc """
  A criterion's verdict, from its plan, its facts and its judged results.

  | Verdict | When |
  |---|---|
  | `met` | every observation is admitted `in`, in every locale and stack it must hold in, and nothing contradicts it (for a `deterministic` criterion, no deterministic fact: the judge searches for no contradiction of it) |
  | `not_met` | any observation is admitted `out` (a deterministic `out`, an admitted judged `contradicts`), or the contradiction search found an admitted contradiction in any first-attempt run of the tree |
  | `insufficient` | an observation is unknown, a judged result is insufficient, a locale or stack it needs has no first-attempt run, or the plan is partial |
  | `review` | otherwise, a judged result (or a judged contradiction) waits on a person: every judged result is `review` until a certified band admits it |
  | `attested` | an attested criterion with a recorded attestation (else `insufficient`), or a prose criterion with an attestation of its current version and wording |
  | `unreachable` | the plan found no journey step that can evidence it; never `met` |
  | `retired` | it no longer counts |

  An `untranslated` observation that lists `except:` strings is read as it
  reads without them, and its reasons (whatever the verdict) name the strings
  it exempted, verbatim. The match is by text, so an interface string with the
  same wording as a listed string, on any screen the observation read, is
  exempted too. A listed string that exempted no untranslated string on any
  step it was evaluated on (never shown, not a msgid, already translated) is a
  stale exemption: the observation cannot be said to have been checked as
  written, so it is `unknown` (the criterion is `insufficient`, as for any
  check that could not be evaluated), and the reasons name it even when
  `not_met` dominates.

  The order is `not_met` over `insufficient` over `review` over `met`: a
  contradiction dominates a support, and unknown is never folded into a pass.
  A prose criterion (imported, not yet typed) is `review` whatever its
  judgments say, and never `met`; with no evidence to judge it over (no run
  recorded an atom in its locales) it is `insufficient`, since there is
  nothing for a person to review.

  An agent-run criterion (`AshAcceptance.AgentRun.Criterion`) is decided by its
  deterministic facts alone (`agent/1`): `not_met` when any is `out`,
  `insufficient` when any is `unknown` or no run is evidence, else `met`.

  An evidence-record criterion (`AshAcceptance.EvidenceRecord.Criterion`) is
  decided the same way over its records (`evidence_records/1`): a stale record,
  or one not known to be fresh, makes its facts `unknown`, so it is
  `insufficient`, never `met`.
  """

  @verdicts ~w(met not_met insufficient review attested unreachable retired)

  @doc "Every verdict."
  @spec verdicts() :: [String.t()]
  def verdicts, do: @verdicts

  @typedoc "What the verdict of an observed criterion is computed from."
  @type input :: %{
          optional(:exemptions) => [map()],
          plan: map(),
          ir: map(),
          facts: [map()],
          contradiction_facts: [map()],
          judged: [map()],
          contradictions: [map()],
          coverage: %{missing: [String.t()]}
        }

  @doc "The verdict and its reasons for an observed criterion (see the moduledoc)."
  @spec observed(input()) :: %{String.t() => term()}
  def observed(%{plan: %{"status" => "unreachable"} = plan}) do
    %{
      "verdict" => "unreachable",
      "reasons" =>
        ["no journey step can evidence it"] ++
          Enum.map(plan["missing"], &"missing #{&1["dimension"]}: #{&1["detail"]}")
    }
  end

  def observed(input) do
    {out, unknown, review} = {[], [], []}

    # Deterministic observations: per observation, per locale.
    {o1, u1} = deterministic(input)

    # Judged observations.
    {o2, u2, r2} = judged(input.judged)

    # Contradictions: deterministic ones found outside the candidates, and judged ones.
    o3 =
      for %{"partition" => "out"} = f <- input.contradiction_facts,
          do:
            "contradicted in run #{f["run"]} (#{f["locale"]}, #{f["journey"]} step #{f["step"]}): #{f["reason"]}"

    {o4, r4} = contradictions(input.contradictions)

    plan_unknown =
      if input.plan["status"] == "partial",
        do:
          Enum.map(
            input.plan["missing"],
            &"the plan is partial: missing #{&1["dimension"]} #{inspect(&1["value"])}"
          ),
        else: []

    {exempted, stale} = exemptions(Map.get(input, :exemptions, []))

    out = out ++ o1 ++ o2 ++ o3 ++ o4
    unknown = unknown ++ plan_unknown ++ input.coverage.missing ++ u1 ++ u2 ++ stale
    review = review ++ r2 ++ r4

    result = decided(input, out, unknown, review)

    # The exemptions are shown whatever the verdict; a stale one is already a reason
    # of `insufficient`, and is added to any other verdict's.
    Map.update!(result, "reasons", &(&1 ++ exempted ++ (stale -- &1)))
  end

  defp decided(input, out, unknown, review) do
    cond do
      out != [] ->
        %{"verdict" => "not_met", "reasons" => out}

      unknown != [] ->
        %{"verdict" => "insufficient", "reasons" => unknown}

      review != [] ->
        %{"verdict" => "review", "reasons" => review}

      input.ir["deterministic"] == true ->
        %{
          "verdict" => "met",
          "reasons" => [
            "every observation is admitted in, and no deterministic fact contradicts it " <>
              "(a deterministic criterion: no judged contradiction search)"
          ]
        }

      true ->
        %{
          "verdict" => "met",
          "reasons" => ["every observation is admitted in, and nothing contradicts it"]
        }
    end
  end

  @doc "The verdict of an attested criterion: `attested` with an attestation, else `insufficient`."
  @spec attested(map() | nil) :: %{String.t() => term()}
  def attested(%{} = attestation) when map_size(attestation) > 0,
    do: %{
      "verdict" => "attested",
      "reasons" => ["attested by #{attestation["by"] || attestation[:by] || "a person"}"]
    }

  def attested(_none),
    do: %{
      "verdict" => "insufficient",
      "reasons" => ["no attestation is recorded; a person must attest it"]
    }

  @doc """
  The verdict of an agent-run criterion from its facts (JSON, as
  `AshAcceptance.Evidence.Fact.to_json/1` gives them), the number of its
  observations, and what is `missing` (no run is evidence): see the moduledoc.
  """
  @spec agent(%{facts: [map()], observations: non_neg_integer(), missing: [String.t()]}) ::
          %{String.t() => term()}
  def agent(%{facts: facts, observations: count, missing: missing}) do
    out =
      for %{"partition" => "out"} = f <- facts,
          do: "#{f["type"]} (#{f["observation"]}) is out in run #{f["run"]}: #{f["reason"]}"

    unknown =
      for %{"partition" => "unknown"} = f <- facts,
          do: "#{f["type"]} (#{f["observation"]}) is unknown in run #{f["run"]}: #{f["reason"]}"

    unread =
      for n <- 0..(count - 1)//1,
          missing == [],
          not Enum.any?(facts, &(&1["observation"] == n)),
          do: "observation #{n} has no fact"

    cond do
      out != [] ->
        %{"verdict" => "not_met", "reasons" => out}

      (reasons = missing ++ unread ++ unknown) != [] ->
        %{"verdict" => "insufficient", "reasons" => reasons}

      true ->
        %{"verdict" => "met", "reasons" => ["every observation is in, in every agent run"]}
    end
  end

  @doc """
  The verdict of an evidence-record criterion from its facts (JSON), the number
  of its observations, and what is `missing` (no record is evidence): see the
  moduledoc.
  """
  @spec evidence_records(%{
          facts: [map()],
          observations: non_neg_integer(),
          missing: [String.t()]
        }) :: %{String.t() => term()}
  def evidence_records(%{facts: facts, observations: count, missing: missing}) do
    where = fn f -> "#{f["journey"]}/#{f["run"]}" end

    out =
      for %{"partition" => "out"} = f <- facts,
          do: "#{f["type"]} (#{f["observation"]}) is out in #{where.(f)}: #{f["reason"]}"

    unknown =
      for %{"partition" => "unknown"} = f <- facts,
          do: "#{f["type"]} (#{f["observation"]}) is unknown in #{where.(f)}: #{f["reason"]}"

    unread =
      for n <- 0..(count - 1)//1,
          missing == [],
          not Enum.any?(facts, &(&1["observation"] == n)),
          do: "observation #{n} has no fact"

    cond do
      out != [] ->
        %{"verdict" => "not_met", "reasons" => out}

      (reasons = missing ++ unread ++ unknown) != [] ->
        %{"verdict" => "insufficient", "reasons" => reasons}

      true ->
        %{
          "verdict" => "met",
          "reasons" => ["every observation is in, over every evidence record, each one fresh"]
        }
    end
  end

  @doc """
  The verdict of a prose criterion: `review`, or `insufficient` when no result
  had any evidence atom to judge over (see the moduledoc).
  """
  @spec prose([map()]) :: %{String.t() => term()}
  def prose(results) do
    if Enum.all?(results, &((&1["stage0"] || []) == [])),
      do: %{
        "verdict" => "insufficient",
        "reasons" => [
          "no evidence: no recorded run has an atom it can be judged over"
          | for(r <- results, do: "#{r["locale"]}: #{r["reason"]}")
        ]
      },
      else: prose_review(results)
  end

  defp prose_review(results) do
    found =
      for r <- results,
          r["verdict"] in ["supports", "contradicts"],
          do: "#{r["locale"]}: the model said #{r["verdict"]}: #{r["reason"]}"

    %{
      "verdict" => "review",
      "reasons" => ["a prose criterion is decided by a person until it is typed" | found]
    }
  end

  defp exemptions(exemptions) do
    notes =
      for %{"block" => bi, "observation" => oi} = e <- exemptions do
        {"untranslated (#{bi}.#{oi})", e}
      end

    exempted =
      for {what, %{"exempted" => [_ | _] = shown}} <- notes,
          do:
            "#{what}: exempted by the spec's except: list; matches by text, so any interface " <>
              "string with the same text on the screens read is exempted too: #{inspect(shown)}"

    stale =
      for {what, %{"stale" => [_ | _] = stale}} <- notes,
          do:
            "#{what}: stale exemption: #{inspect(stale)} is listed in except: but exempted no " <>
              "untranslated string on any step it was evaluated on (never shown, not a msgid, or " <>
              "already translated); remove it from the spec, or find why the evidence lacks it"

    {exempted, stale}
  end

  defp deterministic(input) do
    observations =
      for {%{"observations" => obs}, bi} <- Enum.with_index(input.ir["observe"]),
          {o, oi} <- Enum.with_index(obs),
          o["type"] != "judged",
          do: {bi, oi, o["type"]}

    by = Enum.group_by(input.facts, &{&1["block"], &1["observation"]})

    Enum.reduce(observations, {[], []}, fn {bi, oi, type}, {out, unknown} ->
      facts = Map.get(by, {bi, oi}, [])
      locales = facts |> Enum.group_by(& &1["locale"])

      cond do
        facts == [] ->
          {out, unknown ++ ["#{type} (#{bi}.#{oi}) has no fact: no evidence step reads it"]}

        true ->
          per =
            Map.new(locales, fn {locale, fs} ->
              parts = Enum.map(fs, & &1["partition"])

              {locale,
               cond do
                 "out" in parts -> {:out, Enum.find(fs, &(&1["partition"] == "out"))}
                 "in" in parts -> {:in, nil}
                 true -> {:unknown, hd(fs)}
               end}
            end)

          o =
            for {l, {:out, f}} <- Enum.sort(per),
                do: "#{type} (#{bi}.#{oi}) is out in #{l} (run #{f["run"]}): #{f["reason"]}"

          u =
            for {l, {:unknown, f}} <- Enum.sort(per),
                do: "#{type} (#{bi}.#{oi}) is unknown in #{l} (run #{f["run"]}): #{f["reason"]}"

          {out ++ o, unknown ++ u}
      end
    end)
  end

  defp judged(results) do
    Enum.reduce(results, {[], [], []}, fn r, {out, unknown, review} ->
      what = "judged #{r["observation"]} in #{r["locale"]}#{asked(r)}"

      case {r["verdict"], r["band"]} do
        {"supports", "admitted"} ->
          {out, unknown, review}

        {"contradicts", "admitted"} ->
          {out ++ ["#{what}: admitted contradicts: #{r["reason"]}"], unknown, review}

        {"insufficient", _} ->
          {out, unknown ++ ["#{what} is insufficient: #{r["citation_error"] || r["reason"]}"],
           review}

        {verdict, _band} ->
          {out, unknown,
           review ++
             ["#{what}: #{verdict}, for a person to decide#{held_back(r)}: #{r["reason"]}"]}
      end
    end)
  end

  defp contradictions(results) do
    Enum.reduce(results, {[], []}, fn r, {out, review} ->
      case {r["verdict"], r["band"]} do
        {"contradicts", "admitted"} ->
          {out ++ ["an admitted contradiction in #{r["locale"]}#{asked(r)}: #{r["reason"]}"],
           review}

        {"contradicts", _} ->
          {out, review ++ [possible_contradiction(r)]}

        {"insufficient", _} ->
          if AshAcceptance.Cascade.unanchored_contradiction?(r),
            do: {out, review ++ [possible_contradiction(r)]},
            else: {out, review}

        _none ->
          {out, review}
      end
    end)
  end

  # A contradiction for a person: one not admitted, or one the model asserted without
  # a usable citation (its reason says so).
  defp possible_contradiction(r),
    do:
      "a possible contradiction in #{r["locale"]}#{asked(r)}, for a person to decide" <>
        "#{held_back(r)}: #{r["reason"]}"

  # Why a certified table's minimum confidence held the verdict back, when it did.
  defp held_back(%{"band_reason" => why}) when is_binary(why), do: " (#{why})"
  defp held_back(_result), do: ""

  # A stage-4 verdict the cascade had to ask again says so: the asks are in the
  # result's `asks` and the ledger entry.
  defp asked(%{"attempts" => n}) when is_integer(n) and n > 1, do: " (verdict after #{n} asks)"
  defp asked(_result), do: ""
end
