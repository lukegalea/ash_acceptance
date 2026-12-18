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
  model family its certification measured, and a compile under it refuses a
  judge whose decider or verdicter is another model
  (`judged_by_family/2`); this rule is provisional, for the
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

  `version` and `family` are required, one word each; `certified_by` is
  required, one line of text with no control character (free text: who may
  certify is the calling flow's decision); `certified_at` is optional, an
  ISO8601 time (`YYYY-MM-DDTHH:MM:SS` with `Z` or an offset) no later than
  now. Any other
  key, a key named twice, a value that is not text, and a file that does not
  read each refuse: a file that is not exactly a certified table is no table
  at all, never a partial one. What a candidate records of the table it was
  compiled under is `record/1`.
  """

  alias AshAcceptance.{Gate, Json}

  @keys ~w(version certified_by certified_at family)
  # One word: no whitespace, no control or format character (a zero-width
  # space is a format character).
  @token ~r/\A[^\s\p{Cc}\p{Cf}]+\z/u
  # One line of text: no control or format character, and no leading or
  # trailing space (a newline would let a name fake a line of a log).
  @text ~r/\A[^\s\p{Cc}\p{Cf}](?:[^\p{Cc}\p{Cf}]*[^\s\p{Cc}\p{Cf}])?\z/u
  @rfc3339 ~r/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})\z/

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

      not Regex.match?(@token, json["version"]) ->
        {:error,
         "band table version #{inspect(json["version"])} must be one word: no spaces or control characters"}

      not Regex.match?(@token, json["family"]) ->
        {:error,
         "band table family #{inspect(json["family"])} must be one word (a model id): no spaces or control characters"}

      not Regex.match?(@text, json["certified_by"]) ->
        {:error,
         "band table certified_by #{inspect(json["certified_by"])} must be one line of text, " <>
           "with no leading or trailing space and no control characters"}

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

  # An RFC 3339 time with a `T`, seconds and an offset: the form a person or
  # a GitHub timestamp gives. DateTime.from_iso8601/1 alone also reads a
  # space separator and year 0000.
  defp certified_at(at, now) do
    with true <- Regex.match?(@rfc3339, at),
         {:ok, at_time, _offset} <- DateTime.from_iso8601(at),
         true <- at_time.year >= 1 do
      if DateTime.compare(at_time, now) == :gt,
        do: {:error, "band table certified_at #{at} is later than now"},
        else: :ok
    else
      _ ->
        {:error,
         "band table certified_at #{inspect(at)} does not read as an ISO8601 time " <>
           "(YYYY-MM-DDTHH:MM:SS with Z or an offset)"}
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

  @doc """
  The band table file of `table` (`load/2` reads it back, and refuses one
  that is not a certified table): its fields, each only when set.
  """
  @spec to_json(t()) :: %{String.t() => term()}
  def to_json(%__MODULE__{} = table),
    do:
      %{
        "version" => table.version,
        "certified_by" => table.certified_by,
        "certified_at" => table.certified_at,
        "family" => table.family
      }
      |> Map.reject(fn {_k, v} -> is_nil(v) end)

  @doc """
  Whether `judge`'s models are the family `table` was certified for: the
  decider's and the verdicter's identity `"model"` (as `AshAcceptance.Judge.ready/1`
  reads them) must each equal `table.family`. `:ok` with no certified table;
  otherwise `{:error, why}`. A table measures one model family: a judge whose
  decider and verdicter are different models is under no table.
  """
  @spec judged_by_family(t() | nil, %{atom() => map()}) :: :ok | {:error, String.t()}
  def judged_by_family(table, identities) do
    if certified?(table) do
      models =
        for stage <- [:decider, :verdicter], do: {stage, get_in(identities, [stage, "model"])}

      case Enum.reject(models, fn {_stage, model} -> model == table.family end) do
        [] ->
          :ok

        _other ->
          {:error,
           "band table #{table.version} was certified for model family " <>
             "#{inspect(table.family)}, but the judge's " <>
             Enum.map_join(models, " and ", fn {stage, model} ->
               "#{stage} is #{inspect(model)}"
             end) <>
             ": a table admits only the verdicts of the family it was certified for"}
      end
    else
      :ok
    end
  end
end
