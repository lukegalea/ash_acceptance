defmodule AshAcceptance.EvidenceRecord.Observe do
  @moduledoc """
  The deterministic observations of an evidence record
  (`AshAcceptance.EvidenceRecord`): a closed vocabulary, each a pure function of
  the record and the compile time into a fact `in`, `out` or `unknown`
  (`AshAcceptance.Evidence.Fact`). No model is involved.

  | type | `in` when | `out` when | options |
  |---|---|---|---|
  | `fresh` | the record is fresh at the compile time | never | |
  | `present` | the field holds a value | the record's fields lack it, or hold `null` | `field` |
  | `field_equals` | the field equals `value` | it holds another value | `field`, `value` |
  | `field_matches` | the field's text matches `pattern` (a regex) | it does not | `field`, `pattern` |

  `field` is a path into the record's `fields`: `"mfa.enforced"` or
  `["mfa", "enforced"]`.

  **Stale or missing evidence is unknown, never `in`.** A record that is not
  fresh at the compile time (`AshAcceptance.EvidenceRecord.freshness/2`:
  stale, with no validity window, or observed after the compile time) makes
  every observation over it `unknown`, `fresh` included. A record whose fields
  were not recorded makes every field observation `unknown`, and so does a
  field `field_equals` or `field_matches` reads that the record does not hold,
  or holds as something that is not a scalar.
  """

  alias AshAcceptance.{AgentRun, EvidenceRecord}
  alias AshAcceptance.Evidence.Fact

  @vocabulary ~w(fresh present field_equals field_matches)
  @needs_field ~w(present field_equals field_matches)

  @doc "The closed vocabulary."
  @spec vocabulary() :: [String.t()]
  def vocabulary, do: @vocabulary

  @doc "What `observation` lacks to be evaluated, as messages; `[]` when nothing."
  @spec problems(map()) :: [String.t()]
  def problems(%{} = observation) do
    o = AgentRun.stringify(observation)
    type = o["type"]

    if type in @vocabulary do
      [
        (type in @needs_field and is_nil(path(o["field"]))) &&
          "#{type} needs a field (a name, a dotted path or a list of names)",
        (type == "field_equals" and not Map.has_key?(o, "value")) && "field_equals needs a value",
        type == "field_matches" and pattern_problem(o["pattern"])
      ]
      |> Enum.filter(&is_binary/1)
    else
      ["#{inspect(type)} is not an evidence-record observation (#{Enum.join(@vocabulary, ", ")})"]
    end
  end

  def problems(other), do: ["an observation must be a map (got #{inspect(other)})"]

  defp pattern_problem(pattern) when is_binary(pattern) and pattern != "" do
    case Regex.compile(pattern, "u") do
      {:ok, _} -> nil
      {:error, {reason, at}} -> "field_matches: pattern does not compile (#{reason} at #{at})"
    end
  end

  defp pattern_problem(_pattern), do: "field_matches needs a pattern"

  @doc """
  The fact of observation `n` of criterion `criterion_id` over `record`, at the
  compile time `at`. `observation` must have no `problems/1`.
  """
  @spec evaluate(String.t(), non_neg_integer(), map(), EvidenceRecord.t(), DateTime.t()) ::
          Fact.t()
  def evaluate(criterion_id, n, observation, %EvidenceRecord{} = record, %DateTime{} = at) do
    o = AgentRun.stringify(observation)

    {partition, reason} =
      case {o["type"], EvidenceRecord.freshness(record, at)} do
        {"fresh", :fresh} ->
          {:in,
           "it is fresh: observed #{iso(record.observed_at)}, valid until #{iso(record.valid_until)}"}

        {_type, :fresh} ->
          field(o, record)

        {_type, {_stale_or_unknown, why}} ->
          {:unknown, why}
      end

    %Fact{
      subject: "#{criterion_id}##{n}@#{record.source}/#{record.id}",
      criterion: criterion_id,
      observation: n,
      type: o["type"],
      partition: partition,
      reason: reason,
      run: record.id,
      journey: "evidence_record:" <> record.source,
      locale: record.locale,
      atoms: [EvidenceRecord.atom(record).id]
    }
  end

  defp field(_o, %EvidenceRecord{fields: nil}),
    do: {:unknown, "the record's fields were not recorded"}

  defp field(%{"type" => "present"} = o, record) do
    name = name(o["field"])

    case fetch(record.fields, path(o["field"])) do
      {:ok, nil} -> {:out, "#{name} is null"}
      {:ok, _value} -> {:in, "#{name} holds a value"}
      :error -> {:out, "the record does not hold #{name}"}
    end
  end

  defp field(%{"type" => "field_equals"} = o, record) do
    name = name(o["field"])

    case scalar(record.fields, o["field"]) do
      {:ok, value} ->
        if value == o["value"],
          do: {:in, "#{name} is #{inspect(value)}"},
          else: {:out, "#{name} is #{inspect(value)}, not #{inspect(o["value"])}"}

      {:unknown, why} ->
        {:unknown, why}
    end
  end

  defp field(%{"type" => "field_matches"} = o, record) do
    name = name(o["field"])
    regex = Regex.compile!(o["pattern"], "u")

    case scalar(record.fields, o["field"]) do
      {:ok, nil} ->
        {:unknown, "#{name} is null"}

      {:ok, value} ->
        if Regex.match?(regex, to_string(value)),
          do: {:in, "#{name} (#{inspect(value)}) matches #{o["pattern"]}"},
          else: {:out, "#{name} (#{inspect(value)}) does not match #{o["pattern"]}"}

      {:unknown, why} ->
        {:unknown, why}
    end
  end

  defp scalar(fields, field) do
    case fetch(fields, path(field)) do
      {:ok, value} when is_map(value) or is_list(value) ->
        {:unknown, "#{name(field)} is not a single value"}

      {:ok, value} ->
        {:ok, value}

      :error ->
        {:unknown, "the record does not hold #{name(field)}"}
    end
  end

  defp fetch(value, []), do: {:ok, value}

  defp fetch(%{} = map, [key | rest]) do
    case Map.fetch(map, key) do
      {:ok, value} -> fetch(value, rest)
      :error -> :error
    end
  end

  defp fetch(_value, _path), do: :error

  defp path(field) when is_binary(field) and field != "", do: String.split(field, ".")

  defp path([_ | _] = field) do
    if Enum.all?(field, &(is_binary(&1) and &1 != "")), do: field
  end

  defp path(_field), do: nil

  defp name(field), do: Enum.join(path(field), ".")

  defp iso(at), do: EvidenceRecord.iso(at)
end
