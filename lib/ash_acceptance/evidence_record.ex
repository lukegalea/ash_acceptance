defmodule AshAcceptance.EvidenceRecord do
  @moduledoc """
  One evidence record that is not a run: a record a host keeps that says
  something held when it was observed, for as long as it stays valid (for
  example a compliance control's collected evidence, with a collected-at time
  and a freshness window). The package depends on no package that keeps such
  records: a host reads its own rows and builds this one
  (`AshAcceptance.EvidenceRecord.Source`).

      {:ok, record} =
        AshAcceptance.EvidenceRecord.new(%{
          "id" => "ev-42",
          "source" => "controls",
          "observed_at" => ~U[2026-11-20 09:00:00Z],
          "valid_until" => ~U[2027-02-18 09:00:00Z],
          "fields" => %{"control" => "AC-7", "mfa" => %{"enforced" => true}}
        })

  | Field | What |
  |---|---|
  | `id` | the record's id within its source (required) |
  | `source` | what kind of record it is, as the host names it (required) |
  | `observed_at` | when what it says was observed: a `DateTime` or ISO 8601 text (required) |
  | `valid_until` | when it stops being evidence; `nil` when the host recorded no window |
  | `fields` | what it says, as JSON data |
  | `text` | a summary for a person and a judge; by default one is written from the fields |
  | `locale` | the locale it is in; `"und"` when it names none |

  **Fresh** means observed at or before the compile time and valid after it
  (`freshness/2`). A record with no `valid_until`, or one observed after the
  compile time, is not known to be fresh; one whose window has ended is stale.
  Neither is ever evidence that something holds
  (`AshAcceptance.EvidenceRecord.Observe`).

  `digest/1` is the SHA-256 of the record's canonical JSON: its evidence digest
  in a candidate, and what a certification statement names it by, with
  `uri/1`.
  """

  alias AshAcceptance.AgentRun
  alias AshAcceptance.Evidence.Atom, as: EvAtom

  @enforce_keys [:id, :source, :observed_at]
  defstruct [:id, :source, :observed_at, :valid_until, :fields, :text, locale: "und"]

  @type t :: %__MODULE__{
          id: String.t(),
          source: String.t(),
          observed_at: DateTime.t(),
          valid_until: DateTime.t() | nil,
          fields: map() | nil,
          text: String.t() | nil,
          locale: String.t()
        }

  @doc """
  The record of `attrs` (a map with atom or string keys, see the moduledoc).
  `{:error, problems}` when a required field is missing or a field has the
  wrong shape.
  """
  @spec new(map() | keyword()) :: {:ok, t()} | {:error, [String.t()]}
  def new(attrs) when is_list(attrs), do: attrs |> Map.new() |> new()

  def new(%{} = attrs) do
    a = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
    observed_at = datetime(a["observed_at"])
    valid_until = datetime(a["valid_until"])

    problems =
      [
        blank?(a["id"]) && "an evidence record needs an id",
        blank?(a["source"]) && "an evidence record needs its source",
        observed_at in [nil, :error] && "observed_at must be a DateTime or ISO 8601 text",
        valid_until == :error && "valid_until must be a DateTime or ISO 8601 text",
        (match?(%DateTime{}, observed_at) and match?(%DateTime{}, valid_until) and
           DateTime.compare(valid_until, observed_at) != :gt) &&
          "valid_until must be after observed_at",
        not (is_nil(a["fields"]) or is_map(a["fields"])) && "fields must be a map",
        not (is_nil(a["text"]) or is_binary(a["text"])) && "text must be text"
      ]
      |> Enum.filter(&is_binary/1)

    case problems do
      [] ->
        {:ok,
         %__MODULE__{
           id: to_string(a["id"]),
           source: to_string(a["source"]),
           observed_at: observed_at,
           valid_until: valid_until,
           fields: a["fields"] && AgentRun.stringify(a["fields"]),
           text: a["text"],
           locale: to_string(a["locale"] || "und")
         }}

      problems ->
        {:error, problems}
    end
  end

  @doc "As `new/1`, raising `ArgumentError` on a problem."
  @spec new!(map() | keyword()) :: t()
  def new!(attrs) do
    case new(attrs) do
      {:ok, record} -> record
      {:error, problems} -> raise ArgumentError, Enum.join(problems, "; ")
    end
  end

  defp datetime(nil), do: nil
  defp datetime(%DateTime{} = at), do: at

  defp datetime(text) when is_binary(text) do
    case DateTime.from_iso8601(text) do
      {:ok, at, _offset} -> at
      {:error, _} -> :error
    end
  end

  defp datetime(_other), do: :error

  defp blank?(value), do: value in [nil, ""]

  @doc """
  Whether the record is fresh at `at`: `:fresh`, `{:stale, reason}` when its
  window ended at or before `at`, or `{:unknown, reason}` when it names no
  window or was observed after `at`.
  """
  @spec freshness(t(), DateTime.t()) :: :fresh | {:stale | :unknown, String.t()}
  def freshness(%__MODULE__{} = r, %DateTime{} = at) do
    cond do
      DateTime.compare(r.observed_at, at) == :gt ->
        {:unknown, "it was observed at #{iso(r.observed_at)}, after the compile time #{iso(at)}"}

      is_nil(r.valid_until) ->
        {:unknown, "it names no validity window, so its freshness at #{iso(at)} is unknown"}

      DateTime.compare(r.valid_until, at) != :gt ->
        {:stale, "it is stale: valid until #{iso(r.valid_until)}, compiled at #{iso(at)}"}

      true ->
        :fresh
    end
  end

  @doc "The record as JSON data (times as ISO 8601 text)."
  @spec to_json(t()) :: map()
  def to_json(%__MODULE__{} = r) do
    %{
      "id" => r.id,
      "source" => r.source,
      "observed_at" => iso(r.observed_at),
      "valid_until" => r.valid_until && iso(r.valid_until),
      "fields" => r.fields,
      "text" => r.text,
      "locale" => r.locale
    }
  end

  @doc "The SHA-256 of the record's canonical JSON: its evidence digest."
  @spec digest(t()) :: String.t()
  def digest(%__MODULE__{} = r), do: r |> to_json() |> AgentRun.canonical() |> EvAtom.sha256()

  @doc "The URI a certification statement names the record by."
  @spec uri(t() | map()) :: String.t()
  def uri(%__MODULE__{source: source, id: id}),
    do: "ash_acceptance:evidence_record/#{source}/#{id}"

  def uri(%{"source" => source, "record_id" => id}),
    do: "ash_acceptance:evidence_record/#{source}/#{id}"

  @doc """
  The record as the candidate names it: `kind` `evidence_record`, its source,
  id, window, `record_sha256` (`digest/1`) and `checked_at`, the compile time
  its freshness was decided at.
  """
  @spec key(t(), DateTime.t()) :: map()
  def key(%__MODULE__{} = r, %DateTime{} = at) do
    %{
      "kind" => "evidence_record",
      "source" => r.source,
      "record_id" => r.id,
      "locale" => r.locale,
      "observed_at" => iso(r.observed_at),
      "valid_until" => r.valid_until && iso(r.valid_until),
      "checked_at" => iso(at),
      "record_sha256" => digest(r)
    }
  end

  @doc """
  The record's one addressed atom (`AshAcceptance.Evidence.Atom`), of kind
  `:evidence_record`: `run` its id, `journey` `"evidence_record:<source>"`, its
  locale and the key `record`. Its text is the record's `text`, or one written
  from its window and fields; its value is `to_json/1`.
  """
  @spec atom(t()) :: EvAtom.t()
  def atom(%__MODULE__{} = r) do
    address = %{
      run: r.id,
      journey: "evidence_record:" <> r.source,
      locale: r.locale,
      key: "record"
    }

    EvAtom.new(address, :evidence_record, text(r), to_json(r))
  end

  defp text(%__MODULE__{text: text}) when is_binary(text) and text != "", do: text

  defp text(r) do
    window = if r.valid_until, do: "valid until #{iso(r.valid_until)}", else: "no validity window"

    fields =
      if r.fields, do: "\n" <> AgentRun.canonical(r.fields), else: "\n(fields not recorded)"

    "#{r.source} evidence record #{r.id}: observed at #{iso(r.observed_at)}, #{window}" <> fields
  end

  @doc false
  def iso(%DateTime{} = at), do: DateTime.to_iso8601(at)
end
