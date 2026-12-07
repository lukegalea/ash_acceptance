defmodule AshAcceptance.MissionEvidence do
  @moduledoc """
  A mission's runs as compliance evidence: an `ash_compliance` evidence producer
  (`AshCompliance.Evidence.Producer`) whose checks are a mission's decided runs.

  A host whose agents work under missions (a goal that is an acceptance item, a
  person's approval, a done-condition that decides each run against the item's
  criteria) declares one producer per mission whose runs evidence a control:

      defmodule MyApp.Evidence.ReleaseNotesMission do
        use AshAcceptance.MissionEvidence,
          mission: "release-notes",
          controls: ["CC8.1"],
          runs: {MyApp.Missions, :decided_runs, []},
          ci_jobs: %{"test" => "test", "compile" => "compile"}
      end

  and names it in the control file row by the `mission:` reference scheme
  (`AshAcceptance.MissionEvidence.Scheme`):

      "evidence_producer": "mission:release-notes"

  `AshCompliance.Evidence.Runner.run(MyApp.Evidence.ReleaseNotesMission, org, ...)`
  then records the evidence like any producer's. The package does not depend on
  `ash_compliance`: the module this generates declares the behaviour when the
  host has it, and is otherwise a plain module with the same functions.

  ## Options

    * `:mission` (required): the mission's goal item. The producer's name, the
      collector its artifacts carry, is `"mission:" <> mission`.
    * `:controls` (required): the criteria its runs evidence
      (`evidence_controls/0`).
    * `:runs` (required): `{module, function, args}`, called as
      `apply(module, function, args ++ [mission, config])`. It returns
      `{:ok, entries}`: every decided run of the mission the host still keeps,
      each `%{run: AshAcceptance.AgentRun.t(), verdict: verdict, decided_at: DateTime.t()}`,
      where `verdict` is the run's verdict as its done-condition recorded it
      (`met`, `not_met`, ...) and `run` carries the code checks the
      done-condition read. Or `{:error, reason}`.
    * `:ci_jobs` (required): a map of a check's kind (`"compile"`, `"test"`,
      `"probe"`, ...) to the CI job name or names that may attest a check of
      that kind; `"*"` is the default for kinds it does not name. This binds a
      run's checks to the jobs that ran their commands, so a docs-lint job
      cannot attest a `test` check (`AshAcceptance.AgentRun.Attestation.of/3`).
      It is required, and every value must be a non-empty job name or a
      non-empty list of them: a mission is compliance evidence, and an
      unbound check lets any first-attempt success on the run's tree attest it.
      `AshAcceptance.AgentRun.Attestation.of/2` remains the unbound form for
      hosts that do not declare this binding.

  ## What counts

  A run counts only when its evidence is attested to a release
  (`AshAcceptance.AgentRun.Attestation`): it has at least one code check, every
  one of them is attested, and they agree on one source tree and one environment. A
  check is attested only by one of the `:ci_jobs` its kind is bound to
  (`Attestation.of/3`). A run whose checks the host ran on its own, with no CI
  job behind them, is evidence that its code held where it ran, not that a
  release holds, so it is left out: it neither passes nor fails a control.

  A counted run is one check of the producer's result: `:pass` when its verdict
  is `met` (or `attested`), `:fail` when it is `not_met`. Any other verdict
  (`insufficient`, `review`: a person has not decided) is left out. Unknown never
  passes, and a run nobody decided is not a failure of the release.

  Each environment class (`test`, `staging`, `operated`, as
  `AshJourneys.Manifest.environments/0` names them) is one scope,
  `"mission:<mission>@<environment>"`. Which of them is production is the host's
  to declare to the runner, as journey evidence leaves it to the host: an
  audited deployment declares its operated scope
  (`production_scopes: ["mission:release-notes@operated"]`). `scope?/2` owns
  every scope of this mission. A declared production scope with no counted run
  is one the runner treats as missing, which is a finding, never evidence.

  `collect/1` fails closed: an entry that is not of the shape above, or a run
  listed twice, makes it return `{:error, reason}`, and the runner records
  nothing.
  """

  alias AshAcceptance.AgentRun
  alias AshAcceptance.AgentRun.Attestation

  @passing ~w(met attested)
  @failing ~w(not_met)

  @typedoc "The options `use` takes, checked (see the moduledoc)."
  @type options :: %{
          mission: String.t(),
          controls: [String.t()],
          runs: mfa_spec(),
          ci_jobs: ci_jobs()
        }

  @typedoc "Check kind to the CI job name or names that may attest it."
  @type ci_jobs :: %{String.t() => String.t() | [String.t()]}

  @typedoc "Where the runs come from: `{module, function, args}`."
  @type mfa_spec :: {module(), atom(), [term()]}

  @typedoc "One decided run (see the moduledoc)."
  @type entry :: %{run: AgentRun.t(), verdict: String.t(), decided_at: DateTime.t()}

  defmacro __using__(opts) do
    quote bind_quoted: [opts: opts] do
      @mission_evidence AshAcceptance.MissionEvidence.options!(opts)

      if Code.ensure_loaded?(AshCompliance.Evidence.Producer) do
        @behaviour AshCompliance.Evidence.Producer
      end

      @doc "The collector this producer's artifacts carry: `mission:<mission>`."
      def producer, do: AshAcceptance.MissionEvidence.producer(@mission_evidence)

      @doc "The criteria this mission's runs evidence."
      def evidence_controls, do: @mission_evidence.controls

      @doc "Whether `scope` is one of this mission's (`mission:<mission>@<environment>`)."
      def scope?(scope, _config),
        do: AshAcceptance.MissionEvidence.scope?(@mission_evidence, scope)

      @doc "This mission's counted runs, one result per environment."
      def collect(config), do: AshAcceptance.MissionEvidence.collect(@mission_evidence, config)

      @doc false
      def __mission_evidence__, do: @mission_evidence
    end
  end

  @doc "The options of `use`, checked; raises `ArgumentError` on a problem."
  @spec options!(keyword()) :: options()
  def options!(opts) do
    mission = Keyword.get(opts, :mission)
    controls = Keyword.get(opts, :controls)
    runs = Keyword.get(opts, :runs)
    ci_jobs = Keyword.get(opts, :ci_jobs)

    cond do
      not (is_binary(mission) and String.trim(mission) != "" and
               not String.contains?(mission, "@")) ->
        raise ArgumentError, "mission evidence needs :mission, a goal item key with no \"@\""

      not (is_list(controls) and controls != [] and
               Enum.all?(controls, &(is_binary(&1) and &1 != ""))) ->
        raise ArgumentError, "mission evidence needs :controls, a non-empty list of criterion ids"

      not match?({m, f, a} when is_atom(m) and is_atom(f) and is_list(a), runs) ->
        raise ArgumentError, "mission evidence needs :runs as {module, function, args}"

      not valid_ci_jobs?(ci_jobs) ->
        raise ArgumentError,
              "mission evidence needs :ci_jobs, a non-empty map of check kind " <>
                "(\"compile\", \"test\", \"probe\", ...) to the CI job name or names " <>
                "that may attest it"

      true ->
        %{mission: mission, controls: Enum.uniq(controls), runs: runs, ci_jobs: ci_jobs}
    end
  end

  defp valid_ci_jobs?(ci_jobs) when is_map(ci_jobs) and map_size(ci_jobs) > 0 do
    Enum.all?(ci_jobs, fn {kind, jobs} -> job_name?(kind) and job_names?(jobs) end)
  end

  defp valid_ci_jobs?(_other), do: false

  defp job_names?(name) when is_binary(name), do: job_name?(name)

  defp job_names?(names) when is_list(names) and names != [] do
    Enum.all?(names, &job_name?/1)
  end

  defp job_names?(_other), do: false

  defp job_name?(name), do: is_binary(name) and String.trim(name) != ""

  @doc "The producer name of a mission: `mission:<mission>`."
  @spec producer(options() | String.t()) :: String.t()
  def producer(%{mission: mission}), do: producer(mission)
  def producer(mission) when is_binary(mission), do: "mission:" <> mission

  @doc "The scope of `mission`'s runs in `environment`."
  @spec scope(options() | String.t(), String.t()) :: String.t()
  def scope(%{mission: mission}, environment), do: scope(mission, environment)
  def scope(mission, environment), do: "mission:" <> mission <> "@" <> environment

  @doc "Whether `scope` is one of `mission`'s."
  @spec scope?(options(), term()) :: boolean()
  def scope?(%{mission: mission}, scope) when is_binary(scope) do
    prefix = "mission:" <> mission <> "@"
    String.starts_with?(scope, prefix) and byte_size(scope) > byte_size(prefix)
  end

  def scope?(_options, _scope), do: false

  @doc "The producer results of a mission's runs (see the moduledoc)."
  @spec collect(options(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def collect(%{runs: {m, f, a}} = options, config) do
    case apply(m, f, a ++ [options.mission, config]) do
      {:ok, entries} when is_list(entries) -> results(options, entries)
      {:error, reason} -> {:error, {:runs_failed, reason}}
      other -> {:error, {:runs_failed, {:unexpected, other}}}
    end
  end

  @doc """
  The producer results of `entries` (see the moduledoc), or
  `{:error, {:malformed_entry, entry}}` / `{:error, {:duplicate_run, id}}`.
  """
  @spec results(options(), [term()]) :: {:ok, [map()]} | {:error, term()}
  def results(options, entries) do
    with :ok <- check_entries(entries) do
      counted = for entry <- entries, c = count(options, entry), do: c

      {:ok,
       counted
       |> Enum.group_by(& &1.environment)
       |> Enum.sort_by(fn {env, _} -> env end)
       |> Enum.map(fn {env, runs} -> result(options, env, runs) end)}
    end
  end

  defp check_entries(entries) do
    case Enum.find(entries, &(not entry?(&1))) do
      nil ->
        ids = Enum.map(entries, & &1.run.id)

        case ids -- Enum.uniq(ids) do
          [] -> :ok
          [id | _] -> {:error, {:duplicate_run, id}}
        end

      bad ->
        {:error, {:malformed_entry, bad}}
    end
  end

  defp entry?(%{run: %AgentRun{}, verdict: v, decided_at: %DateTime{}}) when is_binary(v),
    do: true

  defp entry?(_other), do: false

  # A counted run, or nil: decided, and attested to one tree and one environment.
  defp count(options, %{run: run, verdict: verdict, decided_at: at}) do
    status =
      cond do
        verdict in @passing -> :pass
        verdict in @failing -> :fail
        true -> nil
      end

    with status when status != nil <- status,
         {:ok, attestations} <- attestations(options, run),
         [env] <- attestations |> Enum.map(& &1["environment"]) |> Enum.uniq(),
         [tree] <- attestations |> Enum.map(& &1["tree"]) |> Enum.uniq() do
      %{
        environment: env,
        decided_at: at,
        tree: tree,
        check: %{
          id: run.id,
          status: status,
          criteria: options.controls,
          title: "mission #{options.mission} run #{run.id}: #{verdict}",
          resource: "tree:" <> tree,
          detail: detail(attestations)
        }
      }
    else
      _ -> nil
    end
  end

  defp attestations(options, %AgentRun{checks: checks} = run)
       when is_list(checks) and checks != [] do
    Enum.reduce_while(checks, {:ok, []}, fn c, {:ok, acc} ->
      case Attestation.of(run, c, ci_jobs: options.ci_jobs) do
        {:attested, a} -> {:cont, {:ok, [Map.put(a, "check", c["id"]) | acc]}}
        {:unattested, _} -> {:halt, :unattested}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      other -> other
    end
  end

  defp attestations(_options, _run), do: :unattested

  defp detail(attestations) do
    Enum.map_join(attestations, "; ", fn a ->
      job = a["ci"]

      "#{a["check"]}: CI job #{inspect(job["job"])} of CI run #{job["run_id"]} #{job["conclusion"]}"
    end)
  end

  defp result(options, env, runs) do
    %{
      scope: scope(options, env),
      collected_at:
        runs
        |> Enum.map(& &1.decided_at)
        |> Enum.max_by(&DateTime.to_unix(&1, :microsecond), fn -> nil end),
      checks: runs |> Enum.sort_by(& &1.check.id) |> Enum.map(& &1.check),
      source: %{
        "mission" => options.mission,
        "environment" => env,
        "runs" => length(runs),
        "trees" => runs |> Enum.map(& &1.tree) |> Enum.uniq() |> Enum.sort()
      }
    }
  end
end
