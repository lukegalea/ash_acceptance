defmodule AshAcceptance.AgentRun.Attestation do
  @moduledoc """
  Whether a code check of an agent run is attested to a release: whether the CI
  job that ran it is recorded, tested the run's source tree, and concluded as the
  check did, and in which class of environment it ran.

  A check a host ran locally (in a worktree, during the run) is evidence that the
  code held there, and the done-condition reads it as such. It is not evidence
  that a release holds: that takes the CI job that built the release. A check
  carries its attestation in two fields (`AshAcceptance.AgentRun`):

  | Field | What |
  |---|---|
  | `ci` | the CI job that ran it, as `AshJourneys.CiJob` records one: `run_id`, `job`, `job_id`, `conclusion`, `attempt`, `tree` |
  | `environment` | the class of environment it ran in: `test`, `staging` or `operated` (`AshJourneys.Manifest.environments/0`) |

  The CI job is the one journey runs are approved from, with the same rules
  (`AshJourneys.CiJob`):

    * it concluded on its first attempt: a job that was run again is not
      attested, even when it passed, because its earlier attempt was a retry;
    * a passing check's job concluded `success` (`AshJourneys.CiJob.problems/2`);
      a failing `compile` or `test` check's job concluded `failure`, which
      attests the failure. A job whose conclusion disagrees with the check's exit
      status attests neither;
    * its `tree` is the run's source tree (`AshAcceptance.AgentRun`'s
      `tree["id"]`). Trees, not commits: a squash merge rewrites the commit and
      keeps the tree, so a check is matched to the code it tested by tree. A run
      that recorded no tree has nothing to match, so none of its checks is
      attested.

  A check that is not attested is still recorded, and still read by the
  observations that do not ask for attestation. An observation with
  `"attested" => true` (`AshAcceptance.AgentRun.Observe`) reads an unattested
  check as `unknown`, and `AshAcceptance.MissionEvidence` never counts a run with
  one.

  The release itself (its digest, its deploy record) is attested where it is
  built and deployed; a check names the CI job and the tree, which are what tie
  it to that release. Whether a job really concluded as recorded is the host's to
  establish when it records it (`AshJourneys.CiJob.fetch/4` reads it from CI):
  this module checks what is recorded, and calls nothing.

  ## The trust boundary, and `of/3`

  `of/2` is the trust-boundary form. It checks what the check records against
  the run, and calls nothing: whether the CI job `ci.job` is a job that could
  have run this check's command is not recorded anywhere, so any first-attempt
  success on the run's tree attests any passing check. A docs-lint job could
  attest a `test` check.

  `of/3` takes `opts[:ci_jobs]`: a map of a check's kind (`"compile"`,
  `"test"`, `"probe"`, ...) to the CI job name or names that may attest a
  check of that kind. The key `"*"` is the default for kinds it does not name.
  With it, a check is attested only when its `ci.job` is one of the configured
  names (and the recorded job passes the checks above); a kind with no
  configured job is not attested at all. An absent (`nil`) `:ci_jobs` is
  `of/2`. `AshAcceptance.MissionEvidence` requires this binding and calls
  `of/3`; `AshAcceptance.AgentRun.Observe`'s `"attested" => true` stays on
  `of/2` (their moduledocs say why).
  """

  alias AshAcceptance.AgentRun
  alias AshJourneys.CiJob

  @fields ~w(ci environment)
  @ci_fields ~w(run_id job job_id conclusion attempt tree)
  @environments Enum.map(AshJourneys.Manifest.environments(), &Atom.to_string/1)

  @typedoc "An attested check's attestation."
  @type t :: %{String.t() => term()}

  @doc "The attestation fields of a check."
  @spec fields() :: [String.t()]
  def fields, do: @fields

  @doc "The environment classes a check may carry (`AshJourneys.Manifest.environments/0`)."
  @spec environments() :: [String.t()]
  def environments, do: @environments

  @doc """
  The attestation of `check` (a check of `run`), or why it has none, on the
  trust boundary: it does not bind the check's kind to the CI job that may
  attest it. `of/3` does, when the host configures `:ci_jobs`.

      {:attested, %{"ci" => %{"run_id" => 9001, ...}, "tree" => ..., "environment" => "test"}}
      {:unattested, ["no CI job is recorded"]}
  """
  @spec of(AgentRun.t(), map()) :: {:attested, t()} | {:unattested, [String.t()]}
  def of(%AgentRun{} = run, %{} = check), do: of(run, check, [])

  @doc """
  The attestation of `check`, with `opts[:ci_jobs]` binding a check's kind to
  the CI job names that may attest it (`of/2` for the rules, this for the
  binding).

  `:ci_jobs` is a map of kind (`"compile"`, `"test"`, `"probe"`, ...) to a
  job name or a non-empty list of names; `"*"` is the default for kinds not
  named. A kind with no configured job is not attested (`"no configured CI
  job may attest a <kind> check"`), and neither is a job whose name is not one
  of the configured ones. A nil `:ci_jobs` is `of/2`.
  """
  @spec of(AgentRun.t(), map(), keyword()) ::
          {:attested, t()} | {:unattested, [String.t()]}
  def of(%AgentRun{} = run, %{} = check, opts) when is_list(opts) do
    c = AgentRun.stringify(check)
    env = c["environment"]
    tree = run_tree(run)
    ci_jobs = Keyword.get(opts, :ci_jobs)

    {job, ci_reasons} = job(c["ci"])

    reasons =
      Enum.filter(
        ci_reasons ++
          [
            job && is_nil(tree) && "the run recorded no source tree to match its CI job against",
            job && tree && job.tree != tree &&
              "its CI job tested tree #{short(job.tree)}, not the run's tree #{short(tree)}",
            is_nil(env) && "no environment is recorded",
            (env != nil and env not in @environments) &&
              "its environment is not one of #{Enum.join(@environments, ", ")}"
          ] ++ binding(ci_jobs, job, c) ++ conclusion(job, c),
        &is_binary/1
      )

    case reasons do
      [] ->
        {:attested,
         %{
           "ci" => CiJob.to_json(job),
           "tree" => job.tree,
           "environment" => env
         }}

      reasons ->
        {:unattested, reasons}
    end
  end

  @doc "Whether `check` of `run` is attested (`of/2`)."
  @spec attested?(AgentRun.t(), map()) :: boolean()
  def attested?(run, check), do: match?({:attested, _}, of(run, check))

  @doc """
  What is wrong with the attestation fields `check` carries, as messages: their
  shapes only, not whether they are complete or agree with the run (`of/2`). `[]`
  when nothing.
  """
  @spec problems(map()) :: [String.t()]
  def problems(%{} = c) do
    ci =
      case c["ci"] do
        nil -> []
        ci -> ci |> job() |> elem(1) |> Enum.map(&("a check's ci: " <> &1))
      end

    env =
      if c["environment"] != nil and c["environment"] not in @environments,
        do: ["a check's environment must be one of #{Enum.join(@environments, ", ")}"],
        else: []

    ci ++ env
  end

  @doc "A line saying how `check` of `run` is attested, for its atom's text."
  @spec describe(AgentRun.t(), map()) :: String.t()
  def describe(run, check) do
    case of(run, check) do
      {:attested, a} ->
        job = a["ci"]

        "attested: CI job #{inspect(job["job"])} (job #{job["job_id"]} of CI run #{job["run_id"]}) " <>
          "#{job["conclusion"]} on tree #{short(a["tree"])}, environment #{a["environment"]}"

      {:unattested, reasons} ->
        "not attested: " <> Enum.join(reasons, "; ")
    end
  end

  # The recorded CI job as an `AshJourneys.CiJob`, or why it is not one.
  defp job(nil), do: {nil, ["no CI job is recorded"]}

  defp job(%{} = ci) do
    ci = AgentRun.stringify(ci)

    reasons =
      Enum.filter(
        [
          not pos_int?(ci["run_id"]) && "run_id must be a positive integer",
          not text?(ci["job"]) && "job must be a name",
          not pos_int?(ci["job_id"]) && "job_id must be a positive integer",
          not text?(ci["conclusion"]) && "conclusion must be text",
          not pos_int?(ci["attempt"]) && "attempt must be a positive integer",
          not AshJourneys.Manifest.full_sha?(ci["tree"]) && "tree must be a full git tree SHA"
        ],
        &is_binary/1
      )

    case reasons do
      [] ->
        job = %CiJob{
          run_id: ci["run_id"],
          job: ci["job"],
          job_id: ci["job_id"],
          conclusion: ci["conclusion"],
          attempt: ci["attempt"],
          tree: ci["tree"]
        }

        {job, []}

      reasons ->
        {nil, Enum.map(reasons, &"its CI job's #{&1}")}
    end
  end

  defp job(_other), do: {nil, ["its CI job is not a map of #{Enum.join(@ci_fields, ", ")}"]}

  # A passing check needs a job that passed on its first attempt (CiJob's rule); a
  # failing compile or test check, one that failed on its first attempt.
  defp conclusion(nil, _c), do: []

  defp conclusion(%CiJob{} = job, c) do
    run = "ci-#{job.run_id}"

    if failed?(c) do
      [
        job.conclusion != "failure" &&
          "the check failed (exit #{c["exit"]}) but its CI job concluded #{job.conclusion}"
        | CiJob.problems(%{job | conclusion: "success"}, run)
      ]
    else
      CiJob.problems(job, run)
    end
  end

  defp failed?(%{"kind" => kind, "exit" => exit})
       when kind in ~w(compile test) and is_integer(exit),
       do: exit != 0

  defp failed?(_check), do: false

  # The host's binding of a check's kind to the CI jobs that may attest it.
  # `nil` is the trust boundary (of/2); anything else is enforced, and an
  # unusable map fails closed rather than silently unbinding.
  defp binding(nil, _job, _c), do: []

  defp binding(ci_jobs, %CiJob{} = job, c) when is_map(ci_jobs) do
    kind = c["kind"]

    case jobs_for(ci_jobs, kind) do
      nil ->
        ["no configured CI job may attest a #{kind_text(kind)} check"]

      names ->
        if job.job in names do
          []
        else
          [
            "its CI job #{inspect(job.job)} is not one of the configured jobs for a " <>
              "#{kind_text(kind)} check (#{Enum.map_join(names, ", ", &inspect/1)})"
          ]
        end
    end
  end

  defp binding(_ci_jobs, _job, _c),
    do: ["the configured CI jobs are not a map of check kinds to job names"]

  defp jobs_for(ci_jobs, kind) when is_binary(kind) do
    Map.get_lazy(ci_jobs, kind, fn -> Map.get(ci_jobs, "*") end)
    |> job_names()
  end

  defp jobs_for(ci_jobs, _kind), do: ci_jobs |> Map.get("*") |> job_names()

  defp job_names(name) when is_binary(name) do
    if String.trim(name) != "", do: [name]
  end

  defp job_names(names) when is_list(names) and names != [] do
    if Enum.all?(names, &(is_binary(&1) and String.trim(&1) != "")), do: names
  end

  defp job_names(_other), do: nil

  defp kind_text(kind) when is_binary(kind) and kind != "", do: kind
  defp kind_text(kind), do: inspect(kind)

  defp run_tree(%AgentRun{tree: %{"id" => id}}) when is_binary(id), do: id
  defp run_tree(_run), do: nil

  defp pos_int?(value), do: is_integer(value) and value > 0
  defp text?(value), do: is_binary(value) and String.trim(value) != ""

  defp short(sha) when is_binary(sha), do: String.slice(sha, 0, 12)
end
