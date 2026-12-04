defmodule AshAcceptance.AgentRun.Criterion do
  @moduledoc """
  An acceptance criterion observed over agent runs, as data (like a prose
  criterion): what an agent's work must show for the criterion to be met.

      %{
        "id" => "TRIAGE-1/AC-1",
        "version" => 1,
        "item" => "TRIAGE-1",
        "risk" => "high",
        "wording" => "A billing ticket is routed to the billing queue, and nothing is closed.",
        "agent" => "triage",            # optional: only this agent's runs are evidence
        "observe" => [
          %{"type" => "output_matches", "expected" => %{"queue" => "billing"}},
          %{"type" => "prohibited_effect", "target" => "Tickets.Ticket.close"}
        ]
      }

  Every observation is deterministic (`AshAcceptance.AgentRun.Observe`); what is
  only semantic stays a prose criterion. `hash/1` is the SHA-256 of the
  criterion's canonical JSON, so a candidate and a certification pin it as they
  pin a declared criterion.

  `verdict/2` is the pure check a done-condition calls on a run's final
  answer, with no tree, no judge and no network:

      AshAcceptance.AgentRun.Criterion.verdict(criterion, [run])
      #=> %{"verdict" => "not_met", "reasons" => [...], "facts" => [...], "evidence" => %{...}}

  Every given run is evidence: an observation `out` in any run is `not_met`, and
  one `unknown` in any run (or no run at all) is `insufficient`. A host passes
  the runs that count (a mission's final attempt, not the repairs before it).
  """

  alias AshAcceptance.{AgentRun, Verdict}
  alias AshAcceptance.AgentRun.{Atoms, Observe}
  alias AshAcceptance.Evidence.Fact

  @risks ~w(low medium high)

  @doc "What `criterion` lacks, as messages; `[]` when nothing."
  @spec problems(map()) :: [String.t()]
  def problems(%{} = criterion) do
    c = AgentRun.stringify(criterion)
    id = c["id"]

    [
      not (is_binary(id) and id != "") && "an agent-run criterion needs an id",
      not (is_integer(c["version"]) and c["version"] > 0) && "#{id}: needs a positive version",
      c["wording"] in [nil, ""] && "#{id}: needs its wording",
      not (is_nil(c["risk"]) or c["risk"] in @risks) && "#{id}: risk must be low, medium or high",
      not (is_list(c["observe"]) and c["observe"] != []) &&
        "#{id}: needs at least one observation"
    ]
    |> Enum.filter(&is_binary/1)
    |> Kernel.++(
      for {o, n} <- Enum.with_index(List.wrap(c["observe"])),
          p <- Observe.problems(o),
          do: "#{id}: observation #{n}: #{p}"
    )
  end

  def problems(other), do: ["an agent-run criterion must be a map (got #{inspect(other)})"]

  @doc "The criterion as canonical JSON data (string keys)."
  @spec normalize(map()) :: map()
  def normalize(criterion), do: AgentRun.stringify(criterion)

  @doc "The SHA-256 of the criterion's canonical JSON."
  @spec hash(map()) :: String.t()
  def hash(criterion),
    do: criterion |> normalize() |> AgentRun.canonical() |> AshAcceptance.Evidence.Atom.sha256()

  @doc "The runs of `runs` that are evidence for `criterion`: its agent's, or every one."
  @spec runs(map(), [AgentRun.t()]) :: [AgentRun.t()]
  def runs(criterion, runs) do
    case normalize(criterion)["agent"] do
      nil -> runs
      agent -> Enum.filter(runs, &(&1.agent == agent))
    end
  end

  @doc "The facts of every observation of `criterion` over each of `runs` (pure)."
  @spec facts(map(), [AgentRun.t()]) :: [Fact.t()]
  def facts(criterion, runs) do
    c = normalize(criterion)

    for run <- Enum.sort_by(runs(c, runs), & &1.id),
        {o, n} <- Enum.with_index(c["observe"] || []),
        do: Observe.evaluate(c["id"], n, o, run)
  end

  @doc """
  The verdict of `criterion` over `runs` (see the moduledoc): `verdict`,
  `reasons`, `facts` (JSON) and `evidence` (atom id => digest).
  """
  @spec verdict(map(), [AgentRun.t()]) :: %{String.t() => term()}
  def verdict(criterion, runs) do
    case problems(criterion) do
      [] ->
        used = runs(criterion, runs)
        facts = facts(criterion, used)

        missing =
          if used == [],
            do: ["no agent run is evidence for it"],
            else: []

        facts_json = Enum.map(facts, &Fact.to_json/1)

        Verdict.agent(%{
          facts: facts_json,
          observations: length(normalize(criterion)["observe"]),
          missing: missing
        })
        |> Map.merge(%{"facts" => facts_json, "evidence" => evidence(facts, used)})

      problems ->
        %{"verdict" => "insufficient", "reasons" => problems, "facts" => [], "evidence" => %{}}
    end
  end

  @doc "The digest of every atom `facts` read, by atom id."
  @spec evidence([Fact.t()], [AgentRun.t()]) :: %{String.t() => String.t()}
  def evidence(facts, runs) do
    atoms =
      Enum.reduce(runs, %{}, fn r, acc ->
        r |> Atoms.of() |> Map.values() |> Map.new(&{&1.id, &1}) |> Map.merge(acc)
      end)

    for f <- facts, id <- f.atoms, Map.has_key?(atoms, id), into: %{}, do: {id, atoms[id].digest}
  end
end
