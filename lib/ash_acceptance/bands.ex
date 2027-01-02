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
  that cites at least one shortlisted atom, at a confidence of the table's
  `min_confidence` or more, is `admitted`, unless stage 3 answered the
  opposite for a cited atom at 0.5 or more (then `review`). Stage
  3 can only hold a verdict back, never admit one: its one other use is to drop
  an atom it found irrelevant (`drop_at`). The table's `family` names the
  model family its certification measured, and a compile under it refuses a
  judge whose decider or verdicter is another model
  (`judged_by_family/2`); this rule is provisional, for the
  person certifying the table to confirm.

  The table's `instrument` names how that model's confidence was read: the
  `"instrument"` in the identity of the decider and the verdicter
  (`AshAcceptance.Adapters.ChatCompletions` names `"chat-completions"`). A table
  covers only the instrument it was certified with. A table that names none
  covers only a judge whose adapters name none, as every adapter did before
  there was an `instrument`: such a table keeps working there, and covers
  nothing else. A compile under a table that does not cover the judge refuses;
  in an agent run's judged criterion (`AshAcceptance.AgentRun.Judged`) it admits
  nothing, and the reason says why. An instrument's `irrelevant` is dropped at
  `drop_at` only under a table that covers it; an adapter that names no
  instrument drops as before.

  `min_confidence` is part of what the person certifies, measured with the
  rest of the table; the package has no default for it and suggests none. The
  confidence it is compared with is the one the verdicter answers with its
  verdict (`AshAcceptance.Judge.Verdicter`). A verdict below the minimum, or
  whose confidence is missing or is not a number from 0 to 1, is `review`;
  a table that states no usable minimum admits nothing. Each says why, in the
  result's `band_reason` and the criterion's reasons.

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
       "certified_at": "2026-12-18T15:00:00Z", "family": "anthropic/claude-haiku-5.5",
       "min_confidence": P}

  `min_confidence` is required: a number greater than 0 and at most 1 (`P`
  above stands for the one the certification measured). `version` and
  `family` are required, one word each; `instrument` is optional, one word, and
  required in practice for a judge whose adapters name one; `certified_by` is required, one line
  of text with no control character (free text: who may certify is the
  calling flow's decision); `certified_at` is optional, an ISO8601 time
  (`YYYY-MM-DDTHH:MM:SS` with `Z` or an offset) no later than now. Any other
  key, a key named twice, any other value that is not text, and a file that
  does not read each refuse: a file that is not exactly a certified table is no table
  at all, never a partial one. What a candidate records of the table it was
  compiled under is `record/1`.
  """

  alias AshAcceptance.{Gate, Json}

  @text_keys ~w(version certified_by certified_at family instrument)
  @keys @text_keys ++ ["min_confidence"]
  # One word: no whitespace, no control or format character (a zero-width
  # space is a format character).
  @token ~r/\A[^\s\p{Cc}\p{Cf}]+\z/u
  # One line of text: no control or format character, and no leading or
  # trailing space (a newline would let a name fake a line of a log).
  @text ~r/\A[^\s\p{Cc}\p{Cf}](?:[^\p{Cc}\p{Cf}]*[^\s\p{Cc}\p{Cf}])?\z/u
  @rfc3339 ~r/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})\z/

  @enforce_keys [:version, :certified_by]
  defstruct [:version, :certified_by, :certified_at, :family, :instrument, :min_confidence]

  @type t :: %__MODULE__{
          version: String.t(),
          certified_by: String.t(),
          certified_at: String.t() | nil,
          family: String.t() | nil,
          instrument: String.t() | nil,
          min_confidence: number() | nil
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
  `%{answer:, probabilities:}`): `{band, band_table_version, why}`. `why` says
  why a certified table's minimum confidence held the verdict back, else `nil`.
  `opts`: `confidence`, the verdict's own (without it a certified table admits
  nothing), and `never_admit`.
  """
  @spec band(String.t(), [String.t()], map(), t() | nil, keyword()) ::
          {band(), String.t() | nil, String.t() | nil}
  def band(verdict, cited, decisions, table, opts \\ [])

  def band("insufficient", _cited, _decisions, _table, _opts), do: {:insufficient, nil, nil}

  def band(verdict, cited, decisions, table, opts) when verdict in ["supports", "contradicts"] do
    opposite = if verdict == "supports", do: "contradicts", else: "supports"

    disagree? =
      Enum.any?(cited, fn id ->
        case decisions[id] do
          %{probabilities: p} -> (p[opposite] || 0) >= 0.5
          _ -> false
        end
      end)

    if certified?(table) and not Keyword.get(opts, :never_admit, false) and cited != [] do
      # The confidence first, so its reason is given even when stage 3 disagrees too.
      case too_weak(confidence(opts[:confidence]), minimum(table), table.version) do
        nil when disagree? -> {:review, nil, nil}
        nil -> {:admitted, table.version, nil}
        why -> {:review, nil, why}
      end
    else
      {:review, nil, nil}
    end
  end

  defp too_weak(_confidence, nil, version),
    do:
      "band table #{version} states no usable minimum verdict confidence, " <>
        "so it admits nothing automatically"

  defp too_weak(nil, minimum, version),
    do:
      "the model gave no usable confidence (a number from 0 to 1) with its verdict, " <>
        "and band table #{version} needs at least #{minimum}"

  defp too_weak(confidence, minimum, version) when confidence < minimum,
    do:
      "the model's confidence #{confidence} is below the minimum #{minimum} " <>
        "of band table #{version}"

  defp too_weak(_confidence, _minimum, _version), do: nil

  @doc "`value` when it is a usable verdict confidence, a number from 0 to 1; else `nil`."
  @spec confidence(term()) :: number() | nil
  def confidence(value) when is_number(value) and value >= 0 and value <= 1, do: value
  def confidence(_value), do: nil

  # The minimum `table` states, `nil` when it is not one: greater than 0, since
  # at 0 every verdict passes, and at most 1.
  defp minimum(%{min_confidence: min}), do: if(minimum?(min), do: min)

  defp minimum?(min), do: is_number(min) and min > 0 and min <= 1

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

      (bad = Enum.find(@text_keys, &(Map.has_key?(json, &1) and not is_binary(json[&1])))) != nil ->
        {:error, "band table #{bad} must be text"}

      not Gate.written?(json["version"]) ->
        {:error, "band table must name its version"}

      not Gate.written?(json["certified_by"]) ->
        {:error, "band table must name who certified it (certified_by)"}

      not Gate.written?(json["family"]) ->
        {:error, "band table must name the model family its certification measured (family)"}

      not Map.has_key?(json, "min_confidence") ->
        {:error,
         "band table must state the minimum verdict confidence it admits at (min_confidence)"}

      not minimum?(json["min_confidence"]) ->
        {:error,
         "band table min_confidence #{inspect(json["min_confidence"], limit: 3, printable_limit: 40)} " <>
           "must be a number greater than 0 and at most 1"}

      not Regex.match?(@token, json["version"]) ->
        {:error,
         "band table version #{inspect(json["version"])} must be one word: no spaces or control characters"}

      not Regex.match?(@token, json["family"]) ->
        {:error,
         "band table family #{inspect(json["family"])} must be one word (a model id): no spaces or control characters"}

      json["instrument"] != nil and not Regex.match?(@token, json["instrument"]) ->
        {:error,
         "band table instrument #{inspect(json["instrument"])} must be one word: no spaces or control characters"}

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
             family: json["family"],
             instrument: json["instrument"],
             min_confidence: json["min_confidence"]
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
  for which model family and at which minimum verdict confidence (`nil` when it
  states no usable one), and the instrument when it names one — `nil` when it
  is not certified (no table).
  """
  @spec record(t() | nil) :: %{String.t() => String.t() | number() | nil} | nil
  def record(table) do
    if certified?(table),
      do:
        %{
          "version" => table.version,
          "certified_by" => table.certified_by,
          "certified_at" => table.certified_at,
          "family" => table.family,
          "min_confidence" => minimum(table)
        }
        |> put_instrument(table.instrument)
  end

  # Only when named, so a table without one is recorded, and signed, as it was.
  defp put_instrument(record, nil), do: record
  defp put_instrument(record, instrument), do: Map.put(record, "instrument", instrument)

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
        "family" => table.family,
        "instrument" => table.instrument,
        "min_confidence" => table.min_confidence
      }
      |> Map.reject(fn {_k, v} -> is_nil(v) end)

  @doc """
  Whether `judge`'s models are the family `table` was certified for: the
  decider's and the verdicter's identity `"model"` (as `AshAcceptance.Judge.ready/1`
  reads them) must each equal `table.family`. `:ok` with no certified table;
  otherwise `{:error, why}`. A table measures one model family: a judge whose
  decider and verdicter are different models is under no table. So with the
  instrument: each identity's `"instrument"` must be `table.instrument`, both
  absent included.
  """
  @spec judged_by_family(t() | nil, %{atom() => map()}) :: :ok | {:error, String.t()}
  def judged_by_family(table, identities) do
    if certified?(table) do
      models =
        for stage <- [:decider, :verdicter], do: {stage, get_in(identities, [stage, "model"])}

      case Enum.reject(models, fn {_stage, model} -> model == table.family end) do
        [] ->
          judged_by_instrument(table, identities)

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

  defp judged_by_instrument(table, identities) do
    instruments =
      for stage <- [:decider, :verdicter],
          do: {stage, get_in(identities, [stage, "instrument"])}

    if Enum.all?(instruments, fn {_stage, instrument} -> instrument == table.instrument end),
      do: :ok,
      else:
        {:error,
         "band table #{table.version} was certified for #{instrument(table.instrument)}, " <>
           "but the judge's " <>
           Enum.map_join(instruments, " and ", fn {stage, instrument} ->
             "#{stage} names #{instrument(instrument)}"
           end) <> ": a table covers only the instrument it was certified with"}
  end

  defp instrument(nil), do: "no instrument"
  defp instrument(name), do: "instrument #{inspect(name)}"

  @doc """
  Whether `table` may admit what `judge`'s models answer, for a caller that bands
  without a compile: `judged_by_family/2`, where a configured table that names no
  `family` (no table file may) is held to the instrument only. Nothing is admitted
  under a certified table while the decider's or the verdicter's identity is missing or
  names no `"adapter"`, which `AshAcceptance.Judge.ready/1` adds: a table without a
  family or an instrument covers nothing else, and the judge must be ready.
  """
  @spec admits(t() | nil, %{atom() => map()}) :: :ok | {:error, String.t()}
  def admits(table, identities) do
    missing = Enum.reject([:decider, :verdicter], &match?(%{"adapter" => _}, identities[&1]))

    cond do
      not certified?(table) ->
        :ok

      missing != [] ->
        {:error,
         "band table #{table.version} admits nothing: the identity of the judge's " <>
           "#{Enum.join(missing, " and ")} was not read by Judge.ready/1, so the judge is not ready"}

      table.family == nil ->
        judged_by_instrument(table, identities)

      true ->
        judged_by_family(table, identities)
    end
  end

  @doc """
  Whether `drop_at` may act on what the model of `identity` (the decider's)
  answers: an adapter that names no instrument, or a certified `table` that
  covers this model and instrument. Never when the identity was not read (a judge
  that is not `AshAcceptance.Judge.ready/1`).
  """
  @spec drops?(t() | nil, map() | nil) :: boolean()
  def drops?(_table, nil), do: false

  def drops?(table, identity) do
    case identity["instrument"] do
      nil -> true
      name -> certified?(table) and table.instrument == name and table.family == identity["model"]
    end
  end
end
