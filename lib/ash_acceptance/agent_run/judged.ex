defmodule AshAcceptance.AgentRun.Judged do
  @moduledoc """
  A judged criterion over agent runs, one criterion at a time: the call a
  done-condition makes when a run gives its final answer and a criterion has no
  deterministic observation (`AshAcceptance.AgentRun.Criterion` decides those).

  The judge is the host's (`AshAcceptance.Judge`): the four cascade components
  are behaviours (`AshAcceptance.Judge.Embedder`, `Reranker`, `Decider`,
  `Verdicter`), and any package may implement them. This module only runs the
  cascade (`AshAcceptance.Cascade`) over the runs' atoms
  (`AshAcceptance.AgentRun.Atoms`) and turns its result into a verdict entry.

      {:ok, judge} = AshAcceptance.Judge.load()
      {:ok, judge} = AshAcceptance.Judge.ready(judge)

      AshAcceptance.AgentRun.Judged.verdict(
        judge,
        %{"id" => "EXP-1/AC-2", "version" => 1, "wording" => "The answer explains the change."},
        [run]
      )
      #=> {:ok, %{"id" => "EXP-1/AC-2", "verdict" => "review", "cited" => [...], ...}}

  ## The verdict

  | verdict | when |
  |---|---|
  | `met` | a certified band admitted the model's `supports` |
  | `not_met` | a certified band admitted the model's `contradicts` |
  | `review` | the model answered, but no certified band admits it (none is certified, or its confidence is under the table's minimum or missing): a person decides |
  | `insufficient` | no run, no atom to judge over, or the cascade found nothing it can cite |

  Unknown never passes: only an admitted `supports` is `met`. A component that
  fails is `{:error, %AshAcceptance.Judge.Stop{}}`, never a verdict; the caller
  decides what a stopped judge means (a done-condition sends the run to a person).

  ## The criterion

  `%{"id", "version", "wording"}`, and optionally `"question"` (a question the
  model answers, `AshAcceptance.Cascade.Prompts.claim/2`) and `"kinds"` (the atom
  kinds it is judged over, as strings; default every kind).

  ## Options

  `tree` (`%{"commit", "id"}`, recorded with each ledger entry) and `figure`
  (`fn atom -> {:ok, png} | {:error, reason}`; agent-run atoms have no figure,
  default none).
  """

  alias AshAcceptance.{AgentRun, Cascade, Judge}
  alias AshAcceptance.AgentRun.Atoms
  alias AshAcceptance.Cascade.Prompts
  alias AshAcceptance.Judge.Stop

  @doc "The verdicts an entry may carry."
  @spec verdicts() :: [String.t()]
  def verdicts, do: ~w(met not_met review insufficient)

  @doc "Problems with `criterion` as a judged agent-run criterion; `[]` when it is valid."
  @spec problems(map()) :: [String.t()]
  def problems(%{} = criterion) do
    c = AgentRun.stringify(criterion)

    [
      !(is_binary(c["id"]) and c["id"] != "") && "a judged criterion needs an id",
      !(is_integer(c["version"]) and c["version"] > 0) &&
        "a judged criterion needs a positive integer version",
      !(is_binary(c["wording"]) and String.trim(c["wording"]) != "") &&
        "a judged criterion needs its wording",
      (c["kinds"] != nil and not (is_list(c["kinds"]) and Enum.all?(c["kinds"], &is_binary/1))) &&
        "kinds must be a list of atom kind names"
    ]
    |> Enum.filter(&is_binary/1)
  end

  def problems(other), do: ["a judged criterion must be a map (got #{inspect(other)})"]

  @doc """
  Judges `criterion` over `runs` with `judge`: `{:ok, entry}`, or
  `{:error, stop}` when a component failed. See the moduledoc.
  """
  @spec verdict(Judge.t(), map(), [AgentRun.t()], keyword()) ::
          {:ok, %{String.t() => term()}} | {:error, Stop.t()}
  def verdict(%Judge{} = judge, criterion, runs, opts \\ []) do
    c = AgentRun.stringify(criterion)

    case problems(c) do
      [] -> judge_valid(judge, c, runs, opts)
      problems -> {:ok, entry(c, "insufficient", problems, nil)}
    end
  end

  defp judge_valid(_judge, c, [], _opts),
    do: {:ok, entry(c, "insufficient", ["no agent run to judge it over"], nil)}

  defp judge_valid(judge, c, runs, opts) do
    query = %{
      kind: :judged,
      criterion: c["id"],
      version: c["version"],
      observation: "judged",
      claim: Prompts.claim(c["wording"], c["question"]),
      locale: nil
    }

    ctx = %{
      tree: opts[:tree],
      figure: opts[:figure] || fn _atom -> {:error, :no_figure} end,
      never_admit: false
    }

    with {:ok, result} <- Cascade.run(judge, query, atoms(runs, c["kinds"]), ctx) do
      {verdict, reasons} = decide(result)
      {:ok, entry(c, verdict, reasons, result)}
    end
  end

  defp atoms(runs, kinds) do
    for run <- runs,
        {_key, atom} <- Atoms.of(run),
        kinds == nil or Atom.to_string(atom.kind) in kinds,
        do: atom
  end

  defp decide(%{"verdict" => "insufficient"} = r),
    do: {"insufficient", [r["citation_error"] || r["reason"] || "insufficient evidence"]}

  defp decide(%{"band" => "admitted", "verdict" => "supports"} = r),
    do: {"met", ["the model said supports, admitted by band table #{r["band_table_version"]}"]}

  defp decide(%{"band" => "admitted", "verdict" => "contradicts"} = r),
    do:
      {"not_met",
       [
         "the model said contradicts, admitted by band table #{r["band_table_version"]}: #{r["reason"]}"
       ]}

  defp decide(r),
    do:
      {"review",
       [
         "#{r["band_reason"] || "no certified band admits the model's answer"}: a person decides",
         "the model said #{r["model_verdict"] || r["verdict"]}: #{r["reason"]}"
       ]}

  defp entry(c, verdict, reasons, result) do
    %{
      "id" => c["id"],
      "version" => c["version"],
      "kind" => "judged",
      "verdict" => verdict,
      "reasons" => reasons,
      "cited" => (result && result["cited"]) || [],
      "judged" => if(result, do: [result], else: [])
    }
  end
end
