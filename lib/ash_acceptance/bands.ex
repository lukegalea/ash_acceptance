defmodule AshAcceptance.Bands do
  @moduledoc """
  The band table: which judged results are admitted as facts, and which a
  person decides. A model's answer, at any probability, is advisory until a
  band admits it.

  **With no certified band table, every judged result is `review`** (and an
  `insufficient` verdict is `insufficient`): a `supports` at probability 0.999
  is still `review`. A table is certified when it names its `version` and the
  person who certified it (`certified_by`); one that does not is no table.

  Under a certified table, a stage-4 verdict of `supports` or `contradicts`
  that cites at least one shortlisted atom is `admitted`, unless stage 3
  answered the opposite for a cited atom at 0.5 or more (then `review`). Stage
  3 can only hold a verdict back, never admit one: its one other use is to drop
  an atom it found irrelevant (`drop_at`). The table's `family` names the
  model family its certification measured; this rule is provisional, for the
  person certifying the table to confirm.

  Else it is `review`. An admitted result carries the table's `version`
  (`band_table_version`), recorded on the decision in the ledger: admission
  without a recorded version cannot happen. A prose criterion's results, and
  every result a caller marks `never_admit`, are `review` whatever the table.

  Locale and step identity are not banded: stage 0 decided them before any
  model saw an atom, so a judged atom is always of the right locale and step.

  ## A band table file

  A person certifies a table as a JSON file, what `mix ash_acceptance.bands`
  writes and `mix ash_acceptance.certify --bands PATH` reads (`load/2`):

      {"version": "bt-1", "certified_by": "Hari (hsubramaniam)",
       "certified_at": "2026-12-18T15:00:00Z", "family": "anthropic/claude-haiku-5.5"}

  `version`, `certified_by` and `family` are required written text;
  `certified_at` is optional, an ISO8601 time no later than now. Any other
  key, a key named twice, a value that is not text, and a file that does not
  read each refuse: a file that is not exactly a certified table is no table
  at all, never a partial one. What a candidate records of the table it was
  compiled under is `record/1`.
  """

  alias AshAcceptance.{Gate, Json}

  @keys ~w(version certified_by certified_at family)

  @enforce_keys [:version, :certified_by]
  defstruct [:version, :certified_by, :certified_at, :family]

  @type t :: %__MODULE__{
          version: String.t(),
          certified_by: String.t(),
          certified_at: String.t() | nil,
          family: String.t() | nil
        }

  @type band :: :admitted | :review | :insufficient

  @doc "Whether `table` is a certified band table."
  @spec certified?(t() | nil) :: boolean()
  def certified?(%__MODULE__{version: v, certified_by: by}),
    do: Gate.written?(v) and Gate.written?(by)

  def certified?(_table), do: false

  @doc "The version recorded for `table`: its version when certified, else `nil`."
  @spec version(t() | nil) :: String.t() | nil
  def version(table), do: if(certified?(table), do: table.version)

  @doc """
  The band of a stage-4 `verdict` (`"supports"`, `"contradicts"` or
  `"insufficient"`) citing `cited`, given stage 3's `decisions` (atom id =>
  `%{answer:, probabilities:}`): `{band, band_table_version}`.
  """
  @spec band(String.t(), [String.t()], map(), t() | nil, keyword()) :: {band(), String.t() | nil}
  def band(verdict, cited, decisions, table, opts \\ [])

  def band("insufficient", _cited, _decisions, _table, _opts), do: {:insufficient, nil}

  def band(verdict, cited, decisions, table, opts) when verdict in ["supports", "contradicts"] do
    opposite = if verdict == "supports", do: "contradicts", else: "supports"

    disagree? =
      Enum.any?(cited, fn id ->
        case decisions[id] do
          %{probabilities: p} -> (p[opposite] || 0) >= 0.5
          _ -> false
        end
      end)

    if certified?(table) and not Keyword.get(opts, :never_admit, false) and cited != [] and
         not disagree?,
       do: {:admitted, table.version},
       else: {:review, nil}
  end

  @doc """
  Loads a band table file (see the moduledoc). `opts`: `now`, the `DateTime`
  a `certified_at` may not be later than (default now). Refuses with why.
  """
  @spec load(Path.t(), keyword()) :: {:ok, t()} | {:error, String.t()}
  def load(path, opts \\ []) do
    with {:ok, bytes} <- read(path),
         {:ok, json} <- decode(bytes) do
      from_json(json, opts)
    end
  end

  defp read(path) do
    case File.read(path) do
      {:ok, bytes} ->
        {:ok, bytes}

      {:error, reason} ->
        {:error, "band table file cannot be read: #{:file.format_error(reason)}"}
    end
  end

  defp decode(bytes) do
    case Json.decode_unique(bytes) do
      {:ok, json} ->
        {:ok, json}

      {:error, {:duplicate_key, key}} ->
        {:error, "band table file names #{inspect(key)} more than once"}

      {:error, error} ->
        {:error, "band table file is not valid JSON: #{Exception.message(error)}"}
    end
  end

  @doc """
  The certified table a decoded band table file (a JSON object) describes, or
  why it is not one. `opts`: `now` (see `load/2`).
  """
  @spec from_json(term(), keyword()) :: {:ok, t()} | {:error, String.t()}
  def from_json(json, opts \\ [])

  def from_json(%{} = json, opts) when not is_struct(json) do
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)

    cond do
      (extra = Map.keys(json) -- @keys) != [] ->
        {:error,
         "band table names #{Enum.map_join(Enum.sort(extra), ", ", &inspect/1)}; " <>
           "it may name only #{Enum.join(@keys, ", ")}"}

      (bad = Enum.find(@keys, &(Map.has_key?(json, &1) and not is_binary(json[&1])))) != nil ->
        {:error, "band table #{bad} must be text"}

      not Gate.written?(json["version"]) ->
        {:error, "band table must name its version"}

      not Gate.written?(json["certified_by"]) ->
        {:error, "band table must name who certified it (certified_by)"}

      not Gate.written?(json["family"]) ->
        {:error, "band table must name the model family its certification measured (family)"}

      true ->
        with :ok <- certified_at(json["certified_at"], now) do
          {:ok,
           %__MODULE__{
             version: json["version"],
             certified_by: json["certified_by"],
             certified_at: json["certified_at"],
             family: json["family"]
           }}
        end
    end
  end

  def from_json(_other, _opts), do: {:error, "band table must be a JSON object"}

  defp certified_at(nil, _now), do: :ok

  defp certified_at(at, now) do
    case DateTime.from_iso8601(at) do
      {:ok, at_time, _offset} ->
        if DateTime.compare(at_time, now) == :gt,
          do: {:error, "band table certified_at #{at} is later than now"},
          else: :ok

      {:error, _} ->
        {:error, "band table certified_at #{inspect(at)} does not read as ISO8601"}
    end
  end

  @doc """
  What a candidate records of `table`: its version, who certified it, when,
  and for which model family — `nil` when it is not certified (no table).
  """
  @spec record(t() | nil) :: %{String.t() => String.t() | nil} | nil
  def record(table) do
    if certified?(table),
      do: %{
        "version" => table.version,
        "certified_by" => table.certified_by,
        "certified_at" => table.certified_at,
        "family" => table.family
      }
  end

  @doc "The band table file of `table` (`load/2` reads it back): its keys, `certified_at` only when set."
  @spec to_json(t()) :: %{String.t() => String.t()}
  def to_json(%__MODULE__{} = table),
    do: table |> record() |> Map.reject(fn {_k, v} -> is_nil(v) end)
end
