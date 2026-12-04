defmodule AshAcceptance.EvidenceRecord.Criterion do
  @moduledoc """
  An acceptance criterion observed over evidence records
  (`AshAcceptance.EvidenceRecord`), as data (like an agent-run criterion):
  what a host's records must say, while they are fresh, for the criterion to
  be met.

      %{
        "id" => "SEC-1/AC-2",
        "version" => 1,
        "item" => "SEC-1",
        "risk" => "high",
        "wording" => "Access to production requires multi-factor authentication.",
        "source" => "controls",          # the records of this source are evidence
        "record" => "ev-42",             # optional: only this one
        "observe" => [
          %{"type" => "fresh"},
          %{"type" => "field_equals", "field" => "mfa.enforced", "value" => true}
        ]
      }

  Every observation is deterministic (`AshAcceptance.EvidenceRecord.Observe`).
  `hash/1` is the SHA-256 of the criterion's canonical JSON, so a candidate and
  a certification pin it as they pin a declared criterion.

  Every selected record is evidence: an observation `out` over any of them is
  `not_met`; one `unknown` over any of them (a stale record among them), or no
  record at all, is `insufficient` (`AshAcceptance.Verdict.evidence_records/1`).
  """

  alias AshAcceptance.{AgentRun, EvidenceRecord, Verdict}
  alias AshAcceptance.EvidenceRecord.Observe
  alias AshAcceptance.Evidence.Fact

  @risks ~w(low medium high)

  @doc "What `criterion` lacks, as messages; `[]` when nothing."
  @spec problems(map()) :: [String.t()]
  def problems(%{} = criterion) do
    c = normalize(criterion)
    id = c["id"]

    [
      not (is_binary(id) and id != "") && "an evidence-record criterion needs an id",
      not (is_integer(c["version"]) and c["version"] > 0) && "#{id}: needs a positive version",
      c["wording"] in [nil, ""] && "#{id}: needs its wording",
      not (is_nil(c["risk"]) or c["risk"] in @risks) && "#{id}: risk must be low, medium or high",
      not (is_binary(c["source"]) and c["source"] != "") &&
        "#{id}: needs the source whose records are its evidence",
      not (is_nil(c["record"]) or (is_binary(c["record"]) and c["record"] != "")) &&
        "#{id}: record must be a record id",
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

  def problems(other),
    do: ["an evidence-record criterion must be a map (got #{inspect(other)})"]

  @doc "The criterion as canonical JSON data (string keys)."
  @spec normalize(map()) :: map()
  def normalize(criterion), do: AgentRun.stringify(criterion)

  @doc "The SHA-256 of the criterion's canonical JSON."
  @spec hash(map()) :: String.t()
  def hash(criterion),
    do: criterion |> normalize() |> AgentRun.canonical() |> AshAcceptance.Evidence.Atom.sha256()

  @doc "The records of `records` that are evidence for `criterion`: its source's, or its one record."
  @spec records(map(), [EvidenceRecord.t()]) :: [EvidenceRecord.t()]
  def records(criterion, records) do
    c = normalize(criterion)

    Enum.filter(records, fn r ->
      r.source == c["source"] and (is_nil(c["record"]) or r.id == c["record"])
    end)
  end

  @doc "The facts of every observation of `criterion` over each of `records`, at `at` (pure)."
  @spec facts(map(), [EvidenceRecord.t()], DateTime.t()) :: [Fact.t()]
  def facts(criterion, records, %DateTime{} = at) do
    c = normalize(criterion)

    for r <- Enum.sort_by(records(c, records), & &1.id),
        {o, n} <- Enum.with_index(c["observe"] || []),
        do: Observe.evaluate(c["id"], n, o, r, at)
  end

  @doc """
  The verdict of `criterion` over `records` at the compile time `at` (see the
  moduledoc): `verdict`, `reasons`, `facts` (JSON) and `evidence` (atom id =>
  digest).
  """
  @spec verdict(map(), [EvidenceRecord.t()], DateTime.t()) :: %{String.t() => term()}
  def verdict(criterion, records, %DateTime{} = at) do
    case problems(criterion) do
      [] ->
        used = records(criterion, records)
        facts = facts(criterion, used, at)
        facts_json = Enum.map(facts, &Fact.to_json/1)
        missing = if used == [], do: ["no evidence record is evidence for it"], else: []

        Verdict.evidence_records(%{
          facts: facts_json,
          observations: length(normalize(criterion)["observe"]),
          missing: missing
        })
        |> Map.merge(%{"facts" => facts_json, "evidence" => evidence(used)})

      problems ->
        %{"verdict" => "insufficient", "reasons" => problems, "facts" => [], "evidence" => %{}}
    end
  end

  defp evidence(records),
    do: Map.new(records, &{EvidenceRecord.atom(&1).id, EvidenceRecord.atom(&1).digest})
end
