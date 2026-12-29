defmodule AshAcceptance.Certify do
  @moduledoc """
  A certifying run of one source tree, with no database: from a directory of
  recorded runs to the files a deployment keeps.

  `compile/2` reads every run manifest under a directory (a journey runner's
  runs directory, or an artifact unpacked from one), compiles the declared
  criteria (`config :ash_acceptance, specs:`) against the declared journeys
  (`config :ash_journeys, journeys:`) for one exact source tree, with the
  configured judge (`config :ash_acceptance, :judge`), and writes, into the
  output directory:

    * `candidate.json` — the candidate (`AshAcceptance.Candidate.encode/1`);
    * `ledger.jsonl` — every model decision and verdict, recorded before it
      was used (`AshAcceptance.FileLedger`), beside the candidate;
    * `runs/<run id>/<journey>/<locale>/` — each run the candidate used,
      manifest and figures, byte for byte, so a deployment can keep them
      before its gate reads them.

  Nothing is written into a directory that already holds a candidate or a
  ledger.

  Only first-attempt runs of the tree being compiled are evidence
  (`AshAcceptance.Evidence.Collect`): a run of another tree, a retried or
  flaky run, a pseudo-locale run that captured nothing, is listed in the
  candidate's `excluded` with its reasons, and its directory is not kept.
  Nothing a compile needed is silently dropped either way: a manifest that
  does not read refuses the whole compile, so does a checks file
  (`AshAcceptance.Checks`), and a figure a used run's evidence names that
  cannot be read stops it (`AshAcceptance.Judge.Stop`, reason
  `:figure_unavailable`).

  A judge that is unavailable (not configured, an endpoint down, a wrong
  canary, a digest that differs, a ledger that cannot write) stops the compile
  with `{:error, {:judge_unavailable, stop}}` and nothing is written: no
  other model is tried, and there is no partial candidate. The judge's
  configuration must load even when no criterion would ask of it: a certifying
  run names its judge.

  How a deployment ingests the output directory into its own database is the
  host's: it verifies the candidate (`AshAcceptance.Candidate.verify/1`),
  checks every ledger line against it, and keeps each run the candidate
  names.
  """

  alias AshAcceptance.{Attestation, Bands, Candidate, Checks, Compile, FileLedger, Judge, Specs}
  alias AshAcceptance.Evidence.Run
  alias AshJourneys.Manifest

  @candidate_file "candidate.json"

  # `AshAcceptance.Compile.run/4`'s opts a certifying run passes through,
  # beside its own `tree`, `judge`, `world` and `checks`.
  # `attestations` is not forwarded: `compile/2` loads it from a path (or
  # takes a map) and hands `Compile.run/4` the decoded map itself.
  @forwarded [
    :prose,
    :agent,
    :record_criteria,
    :agent_runs,
    :evidence_records,
    :now
  ]

  @doc """
  Compiles a candidate (see the moduledoc). `opts`:

    * `out` (required): the output directory, which must not already hold a
      candidate or a ledger;
    * `commit` and `tree_id` (required): the source tree's full SHAs
      (`AshJourneys.Manifest.full_sha?/1`);
    * `judge`: a keyword configuration (default `config :ash_acceptance,
      :judge`); its `ledger` is always the file ledger in `out`;
    * `specs` and `journeys`: module lists (default the configured ones);
    * `checks`: a path to a file of recorded host-check results
      (`AshAcceptance.Checks.load/1`), which decide the criteria declared
      with `check:`; a file that does not read refuses the compile;
    * `attestations`: a path to a file of attestations
      (`AshAcceptance.Attestation.load/1`, what `mix ash_acceptance.attest`
      writes) or an already-decoded map of criterion id => attestation; a
      file that does not read refuses the compile;
    * `bands`: the band table a person certified — a path to a band table
      file (`AshAcceptance.Bands.load/2`, what `mix ash_acceptance.bands`
      writes) or an `AshAcceptance.Bands` — handed to the judge as its
      `band_table`, in place of any the judge configuration names. Under it
      a judged result the table admits is a fact; without one every judged
      result is `review`. A file (or a struct) that does not read, or is
      not a certified table (no version, no certifier, no family, no
      `min_confidence` or one that is not over 0 and at most 1, a value
      with control characters, a `certified_at` that is not an ISO8601 time
      or is later than `now`, a key the table does not have), refuses the
      compile; so does a `family` that is not the judge's decider and
      verdicter model (checked once the judge reads its identities, before
      anything is judged). The candidate's `versions` record the table
      (`"judge"` → `"band_table_certification"`). There is no way to ask for
      no table when the configuration names one: without `bands` the
      configured table applies;
    * `world`: the host's `AshAcceptance.Evidence.World`, which places a
      criterion's fixtures in the evidence (without it every fixture is
      unknown); a module that is not loaded or does not declare and
      implement the behaviour refuses the compile. The candidate's
      `versions` name it (`"world"`, `nil` with none);
    * any other opt of `AshAcceptance.Compile.run/4` except `tree`, `judge`,
      `world` and `checks` (`prose`, `agent`,
      `record_criteria`, `agent_runs`, `evidence_records`, `now`) is passed
      through.
  """
  @spec compile(Path.t(), keyword()) ::
          {:ok, %{candidate: Candidate.t(), out: Path.t(), used: [map()], excluded: [map()]}}
          | {:error, {:judge_unavailable, Judge.Stop.t()}}
          | {:error, String.t()}
  def compile(runs_dir, opts) do
    out = Keyword.fetch!(opts, :out)

    with {:ok, tree} <- tree(opts),
         {:ok, world} <- world(opts[:world]),
         {:ok, declared} <- named(specs(opts[:specs]), "the acceptance criteria"),
         {:ok, journeys} <- named(journeys(opts[:journeys]), "the journeys"),
         {:ok, checks} <- checks(opts[:checks]),
         {:ok, attestations} <- attestations(opts[:attestations]),
         {:ok, bands} <- bands(opts[:bands], opts[:now]),
         {:ok, runs} <- runs(runs_dir),
         :ok <- fresh(out),
         {:ok, judge} <- judge(opts[:judge], out, bands),
         {:ok, candidate} <-
           Compile.run(
             declared,
             journeys,
             Enum.map(runs, &elem(&1, 1)),
             Keyword.merge(Keyword.take(opts, @forwarded),
               tree: tree,
               judge: judge,
               world: world,
               checks: checks,
               attestations: attestations
             )
           )
           |> stopped(),
         :ok <- copy_used(candidate, runs, out) do
      File.write!(Path.join(out, @candidate_file), Candidate.encode(candidate))
      {:ok, %{candidate: candidate, out: out, used: candidate.runs, excluded: candidate.excluded}}
    end
  end

  defp tree(opts) do
    commit = opts[:commit]
    tree_id = opts[:tree_id]

    if Manifest.full_sha?(commit) and Manifest.full_sha?(tree_id),
      do: {:ok, %{commit: commit, id: tree_id}},
      else: {:error, "the commit and its tree must both be full SHAs"}
  end

  # The world is checked before anything is read or written: a module that
  # is not an `AshAcceptance.Evidence.World` would otherwise fail mid-compile,
  # at the first fixture an observation places.
  defp world(nil), do: {:ok, nil}

  defp world(module) when is_atom(module) do
    if Code.ensure_loaded?(module) and evidence_world?(module),
      do: {:ok, module},
      else:
        {:error,
         "the world #{inspect(module)} is not an AshAcceptance.Evidence.World " <>
           "(it must be loaded, declare the behaviour and define row/2 and attribute/4)"}
  end

  defp world(other),
    do: {:error, "world must be an AshAcceptance.Evidence.World module (got #{inspect(other)})"}

  defp evidence_world?(module) do
    behaviours =
      module.module_info(:attributes) |> Keyword.get_values(:behaviour) |> List.flatten()

    AshAcceptance.Evidence.World in behaviours and function_exported?(module, :row, 2) and
      function_exported?(module, :attribute, 4)
  end

  defp specs(nil), do: Specs.declared()
  defp specs(modules), do: Specs.declared(modules)

  # A certifying run reads its recorded check results from a file, the way it
  # reads its runs from a directory: one that does not read refuses the
  # compile, and nothing is left out silently.
  defp checks(nil), do: {:ok, nil}

  defp checks(path) when is_binary(path) do
    case Checks.load(path) do
      {:ok, envelope} -> {:ok, envelope}
      {:error, reason} -> {:error, "the checks file does not read: #{reason}"}
    end
  end

  defp checks(other),
    do: {:error, "checks must be a path to a checks file (got #{inspect(other)})"}

  # Attestations come as a path to a file of them (`AshAcceptance.Attestation`,
  # what `mix ash_acceptance.attest` writes) or as the map itself. A file that
  # does not read refuses the compile, like a checks file.
  defp attestations(nil), do: {:ok, nil}
  defp attestations(%{} = attestations), do: {:ok, attestations}

  defp attestations(path) when is_binary(path) do
    case Attestation.load(path) do
      {:ok, attestations} -> {:ok, attestations}
      {:error, reason} -> {:error, "the attestations file does not read: #{reason}"}
    end
  end

  defp attestations(other),
    do:
      {:error,
       "attestations must be a path to an attestations file or a map (got #{inspect(other)})"}

  # The band table a person certified, from a file (what `mix
  # ash_acceptance.bands` writes) or as the struct. A file that does not read
  # or is not a certified table refuses the compile before anything is
  # written: a certifying run never falls back to no table, or to the
  # configured one, when it was told which table to use.
  # A struct is held to the file's rules, so the two forms admit the same
  # tables.
  defp bands(nil, _now), do: {:ok, nil}

  defp bands(%Bands{} = table, now) do
    with {:ok, now} <- bands_now(now) do
      case Bands.from_json(Bands.to_json(table), now: now) do
        {:ok, table} -> {:ok, table}
        {:error, reason} -> {:error, "the band table is not a certified table: #{reason}"}
      end
    end
  end

  defp bands(path, now) when is_binary(path) do
    with {:ok, now} <- bands_now(now) do
      case Bands.load(path, now: now) do
        {:ok, table} -> {:ok, table}
        {:error, reason} -> {:error, "the band table file does not read: #{reason}"}
      end
    end
  end

  defp bands(other, _now),
    do:
      {:error,
       "bands must be a path to a band table file or an AshAcceptance.Bands (got #{inspect(other)})"}

  defp bands_now(nil), do: {:ok, DateTime.utc_now()}
  defp bands_now(%DateTime{} = now), do: {:ok, now}
  defp bands_now(other), do: {:error, "now must be a DateTime (got #{inspect(other)})"}

  defp journeys(nil), do: AshJourneys.Lock.declared()
  defp journeys(modules), do: AshJourneys.Lock.declared(modules)

  defp named({:ok, value}, _what), do: {:ok, value}
  defp named({:error, problems}, what), do: {:error, "#{what} do not read: #{inspect(problems)}"}

  # Every manifest under `dir`, each with the directory it was read from.
  defp runs(dir) do
    dirs =
      dir
      |> Path.join("**/" <> Manifest.file_name())
      |> Path.wildcard(match_dot: true)
      |> Enum.map(&Path.dirname/1)
      |> Enum.sort()

    read = Enum.map(dirs, &{&1, Run.from_dir(&1)})

    case for({d, {:error, problem}} <- read, do: "#{d}: #{inspect(problem)}") do
      [] when dirs == [] ->
        {:error, "no run manifest under #{dir}"}

      [] ->
        {:ok, for({d, {:ok, run}} <- read, do: {d, run})}

      unreadable ->
        {:error, "run manifests that do not read: " <> Enum.join(unreadable, "; ")}
    end
  end

  defp fresh(out) do
    cond do
      File.exists?(Path.join(out, @candidate_file)) ->
        {:error, "#{out} already holds a candidate; compile into an empty directory"}

      File.exists?(Path.join(out, FileLedger.file_name())) ->
        {:error, "#{out} already holds a ledger; compile into an empty directory"}

      true ->
        File.mkdir_p!(out)
        :ok
    end
  end

  # The file ledger, whatever configuration names: a certifying run records
  # beside its candidate, so the entries travel with it. A band table the run
  # was given replaces the configured one.
  defp judge(config, out, bands) do
    case config || Application.get_env(:ash_acceptance, :judge) do
      config when is_list(config) ->
        config
        |> Keyword.put(:ledger, {FileLedger, path: Path.join(out, FileLedger.file_name())})
        |> then(&if(bands, do: Keyword.put(&1, :band_table, bands), else: &1))
        |> Judge.load()
        |> stopped()

      _none ->
        {:error, {:judge_unavailable, Judge.Stop.new(:config, :not_configured, "no judge")}}
    end
  end

  defp stopped({:error, %Judge.Stop{} = stop}), do: {:error, {:judge_unavailable, stop}}
  defp stopped({:error, message}) when is_binary(message), do: {:error, message}
  defp stopped(ok), do: ok

  # Only a journey run has a manifest to keep; an agent run or an evidence
  # record the compile was given is the host's own, kept where it keeps them.
  @doc false
  @spec journey_run?(map()) :: boolean()
  def journey_run?(%{"manifest_sha256" => _, "journey" => _, "attempt" => _}), do: true
  def journey_run?(_), do: false

  defp copy_used(candidate, runs, out) do
    by_key = Map.new(runs, fn {dir, run} -> {Run.key(run), dir} end)

    candidate.runs
    |> Enum.filter(&journey_run?/1)
    |> Enum.reduce_while(:ok, fn used, :ok ->
      from = Map.fetch!(by_key, Map.take(used, ["run_id", "journey", "locale", "attempt"]))

      case copy_run(from, run_dir(out, used)) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp copy_run(from, to) do
    case File.ls(from) do
      {:ok, files} ->
        File.mkdir_p!(to)
        copy_each(files, from, to)

      {:error, reason} ->
        {:error, "#{from}: #{:file.format_error(reason)}"}
    end
  end

  defp copy_each(files, from, to) do
    Enum.reduce_while(files, :ok, fn file, :ok ->
      source = Path.join(from, file)

      cond do
        not File.regular?(source) ->
          {:cont, :ok}

        File.cp(source, Path.join(to, file)) == :ok ->
          {:cont, :ok}

        true ->
          {:halt, {:error, "#{source}: could not be kept"}}
      end
    end)
  end

  @doc "Where a used run sits in a certifying run's output directory `out`."
  @spec run_dir(Path.t(), map()) :: Path.t()
  def run_dir(out, %{"run_id" => run_id, "journey" => journey, "locale" => locale}),
    do: Path.join([out, "runs", run_id, journey, locale])

  @doc "A refused compile's line for a log: `JUDGE_UNAVAILABLE stage=... reason=...`, or the message."
  @spec describe({:judge_unavailable, Judge.Stop.t()} | String.t()) :: String.t()
  def describe({:judge_unavailable, %Judge.Stop{} = stop}),
    do: "JUDGE_UNAVAILABLE stage=#{stop.stage} reason=#{stop.reason}: #{Judge.Stop.message(stop)}"

  def describe(message) when is_binary(message), do: message
end
