defmodule AshAcceptance.AgentRun.Attestation do
  @moduledoc """
  Whether a code check of an agent run is attested to a release: whether it says
  which commit it ran on, which CI run ran it and with what result, and in which
  environment.

  A check a host ran locally (in a worktree, during the run) is evidence that the
  code held there, and the done-condition reads it as such. It is not evidence
  that a release holds: that takes the CI run that built the release. A check
  carries its attestation in four fields (`AshAcceptance.AgentRun`):

  | Field | What |
  |---|---|
  | `commit_sha` | the full SHA of the commit the check ran on |
  | `ci_run_id` | the CI run that ran it |
  | `ci_result` | that CI run's result: `pass` or `fail` |
  | `environment` | the environment class it ran in (`production`, `staging`, `eval`, ...) |

  A check is attested when all four are present and they agree with the run and
  with the check itself:

    * `commit_sha` is a full SHA and, when the run recorded its tree, the run's
      commit: a check of another commit says nothing about this run's code;
    * for a `compile` or `test` check, `ci_result` agrees with its exit status
      (`pass` with exit 0, `fail` with any other);
    * `ci_run_id` and `environment` are not blank.

  A check that is not attested is still recorded, and still read by the
  observations that do not ask for attestation. An observation with
  `"attested" => true` (`AshAcceptance.AgentRun.Observe`) reads an unattested
  check as `unknown`, and `AshAcceptance.MissionEvidence` never counts a run with
  one.

  The release itself (its digest, its deploy record) is attested where it is
  built and deployed; a check names the commit and the CI run, which are what tie
  it to that release.
  """

  alias AshAcceptance.AgentRun

  @fields ~w(commit_sha ci_run_id ci_result environment)
  @results ~w(pass fail)

  @typedoc "An attested check's attestation."
  @type t :: %{String.t() => String.t()}

  @doc "The attestation fields of a check."
  @spec fields() :: [String.t()]
  def fields, do: @fields

  @doc "The CI results a check may carry."
  @spec results() :: [String.t()]
  def results, do: @results

  @doc """
  The attestation of `check` (a check of `run`), or why it has none.

      {:attested, %{"commit_sha" => ..., "ci_run_id" => ..., "ci_result" => "pass", "environment" => "production"}}
      {:unattested, ["no CI run is recorded"]}
  """
  @spec of(AgentRun.t(), map()) :: {:attested, t()} | {:unattested, [String.t()]}
  def of(%AgentRun{} = run, %{} = check) do
    c = AgentRun.stringify(check)
    sha = c["commit_sha"]
    ci_run = text(c["ci_run_id"])
    result = c["ci_result"]
    env = text(c["environment"])

    reasons =
      [
        is_nil(sha) && "no commit is recorded",
        (sha != nil and not full_sha?(sha)) && "its commit is not a full SHA",
        (full_sha?(sha) and run_commit(run) != nil and sha != run_commit(run)) &&
          "it ran on #{short(sha)}, not the run's commit #{short(run_commit(run))}",
        is_nil(ci_run) && "no CI run is recorded",
        is_nil(result) && "no CI result is recorded",
        (result != nil and result not in @results) && "its CI result is not pass or fail",
        disagrees?(c, result) && "its CI result (#{result}) disagrees with its exit #{c["exit"]}",
        is_nil(env) && "no environment is recorded"
      ]
      |> Enum.filter(&is_binary/1)

    case reasons do
      [] ->
        {:attested,
         %{
           "commit_sha" => sha,
           "ci_run_id" => ci_run,
           "ci_result" => result,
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
  shapes only, not whether they are complete (`of/2`). `[]` when nothing.
  """
  @spec problems(map()) :: [String.t()]
  def problems(%{} = c) do
    [
      (c["commit_sha"] != nil and not full_sha?(c["commit_sha"])) &&
        "a check's commit_sha must be a full SHA",
      (c["ci_run_id"] != nil and is_nil(text(c["ci_run_id"]))) &&
        "a check's ci_run_id must be text or an integer",
      (c["ci_result"] != nil and c["ci_result"] not in @results) &&
        "a check's ci_result must be pass or fail",
      (c["environment"] != nil and is_nil(text(c["environment"]))) &&
        "a check's environment must be text"
    ]
    |> Enum.filter(&is_binary/1)
  end

  @doc "A line saying how `check` of `run` is attested, for its atom's text."
  @spec describe(AgentRun.t(), map()) :: String.t()
  def describe(run, check) do
    case of(run, check) do
      {:attested, a} ->
        "attested: commit #{short(a["commit_sha"])}, CI run #{a["ci_run_id"]} #{a["ci_result"]}, " <>
          "environment #{a["environment"]}"

      {:unattested, reasons} ->
        "not attested: " <> Enum.join(reasons, "; ")
    end
  end

  defp disagrees?(%{"kind" => kind, "exit" => exit}, result)
       when kind in ~w(compile test) and is_integer(exit) do
    (result == "pass" and exit != 0) or (result == "fail" and exit == 0)
  end

  defp disagrees?(_check, _result), do: false

  defp run_commit(%AgentRun{tree: %{"commit" => commit}}), do: commit
  defp run_commit(_run), do: nil

  defp full_sha?(sha) when is_binary(sha), do: AshJourneys.Manifest.full_sha?(sha)
  defp full_sha?(_sha), do: false

  defp text(value) when is_integer(value), do: Integer.to_string(value)

  defp text(value) when is_binary(value) do
    if String.trim(value) == "", do: nil, else: value
  end

  defp text(_value), do: nil

  defp short(sha) when is_binary(sha), do: String.slice(sha, 0, 12)
end
