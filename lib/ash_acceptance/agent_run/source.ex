defmodule AshAcceptance.AgentRun.Source do
  @moduledoc """
  Where a host's agent runs come from: a behaviour the host implements over its
  own rows, so this package never depends on an agent runtime.

      defmodule MyApp.Acceptance.AgentRuns do
        @behaviour AshAcceptance.AgentRun.Source

        @impl true
        def fetch(run_id, opts) do
          with {:ok, run} <- MyApp.Agents.get_run(run_id, load: [:steps, :invocations]) do
            AshAcceptance.AgentRun.Records.from_records(run, run.steps, run.invocations,
              tree: opts[:tree],
              checks: MyApp.Acceptance.checks_of(run),
              changes: MyApp.Acceptance.changes_of(run)
            )
          end
        end
      end

      {:ok, runs} = AshAcceptance.AgentRun.Source.fetch_all(MyApp.Acceptance.AgentRuns, ids, tree: tree)

  A source reads; it never writes, and it never runs a check. The code checks
  (`compile`, `test`, `probe`) are run by the host outside the agent's tools,
  and their results are recorded on the run (`AshAcceptance.AgentRun`'s
  `checks`): the agent cannot see, let alone influence, its own acceptance.
  """

  alias AshAcceptance.AgentRun

  @doc "The run with id `ref`, as evidence. `opts` are the host's own."
  @callback fetch(ref :: term(), opts :: keyword()) ::
              {:ok, AgentRun.t()} | {:error, term()}

  @doc """
  Every run of `refs` from `source`, in order. Stops at the first error: an
  evidence set with a run missing is not evidence.
  """
  @spec fetch_all(module(), [term()], keyword()) :: {:ok, [AgentRun.t()]} | {:error, term()}
  def fetch_all(source, refs, opts \\ []) do
    Enum.reduce_while(refs, {:ok, []}, fn ref, {:ok, acc} ->
      case source.fetch(ref, opts) do
        {:ok, %AgentRun{} = run} -> {:cont, {:ok, acc ++ [run]}}
        {:ok, other} -> {:halt, {:error, {ref, {:not_an_agent_run, other}}}}
        {:error, reason} -> {:halt, {:error, {ref, reason}}}
      end
    end)
  end
end

defmodule AshAcceptance.AgentRun.Records do
  @moduledoc """
  An agent run from rows shaped as a run, its steps and its invocations (the
  shape of ash_agent's `Run`, `Step` and `Invocation` fragments), read by field
  name only: structs or maps, with no dependency on the runtime that wrote them.

  | Read | From |
  |---|---|
  | `id`, `agent`, `version` | the run's `id`, `agent_key`, `agent_version_id` |
  | `status` | the run's `status` (`completed`, `failed`, ...) |
  | `step_count` | the run's `step_count` |
  | `budget_exhausted` | the run's `error_code` is `"token_budget"` or its `blocked_on` is `budget`; unknown (`nil`) when the row has neither field |
  | `answer` | the run's `output` |
  | `tool_calls` | each step's `tool_calls` (`id`, `name`), with the step's `seq`; a call's `target`, `args`, `ok` and approval come from the invocation whose `tool_call_id` is the call's `id` |
  | `invocations` | each invocation's `target`, `args`, `approval_mode`, `status` |

  `opts` carry what the rows do not: `tree` (`%{commit:, id:}`), `locale`,
  `records` (what it wrote, from the host's audit rows), `refs`, `checks`,
  `changes`, `state` (the before and after snapshots), `answer` to override the run's `output`, and `budget_exhausted` to
  override what the row says about its budget. `ok` is `true` for a
  call whose invocation succeeded, `false` for one that failed or was
  rejected, and absent when the call has no invocation (a read): pass
  `tool_results: %{call_id => ok?}` to supply it.

  ## The budget, read from the run row

  A row that carries neither `error_code` nor `blocked_on` (the keys are absent,
  not `nil`) says nothing about its budget, so `budget_exhausted` is `nil` and a
  `within_budget` observation is unknown, never met.

  The row is the run's current state, not its history: a run that waited on its
  budget and was then given more (ash_agent's `extend`) has `blocked_on` cleared,
  and its row reads as never having run out. Nothing on the row tells the two
  apart (`budget_limit` is raised in place). A host that records extensions
  (an audit row per `extend`) passes `budget_exhausted: true` for such a run.
  """

  alias AshAcceptance.AgentRun

  @doc "The run of `run`, `steps` and `invocations` (see the moduledoc)."
  @spec from_records(map(), [map()] | nil, [map()] | nil, keyword()) ::
          {:ok, AgentRun.t()} | {:error, [String.t()]}
  def from_records(run, steps, invocations, opts \\ []) do
    invocations = if is_list(invocations), do: Enum.sort_by(invocations, &order/1)
    by_call = Map.new(invocations || [], &{field(&1, :tool_call_id), &1})
    results = opts[:tool_results] || %{}

    tool_calls =
      if is_list(steps) do
        for step <- Enum.sort_by(steps, &field(&1, :seq)),
            call <- field(step, :tool_calls) || [] do
          id = field(call, :id)
          inv = id && by_call[id]

          %{
            "id" => id,
            "name" => field(call, :name),
            "step" => field(step, :seq),
            "target" => inv && field(inv, :target),
            "args" => inv && field(inv, :args),
            "ok" => Map.get(results, id, inv && ok?(field(inv, :status)))
          }
          |> Map.reject(fn {_k, v} -> is_nil(v) end)
        end
      end

    AgentRun.new(%{
      "id" => field(run, :id),
      "agent" => field(run, :agent_key) || field(run, :agent),
      "version" => field(run, :agent_version_id) || field(run, :version),
      "status" => field(run, :status),
      "locale" => opts[:locale],
      "tree" => opts[:tree],
      "step_count" => field(run, :step_count),
      "budget_exhausted" =>
        Keyword.get_lazy(opts, :budget_exhausted, fn -> budget_exhausted(run) end),
      "answer" => Keyword.get(opts, :answer, field(run, :output)),
      "tool_calls" => tool_calls,
      "invocations" =>
        invocations &&
          Enum.map(invocations, fn inv ->
            %{
              "target" => field(inv, :target),
              "args" => field(inv, :args) || %{},
              "approval_mode" => field(inv, :approval_mode),
              "status" => field(inv, :status)
            }
          end),
      "records" => opts[:records],
      "refs" => opts[:refs],
      "checks" => opts[:checks],
      "changes" => opts[:changes],
      "state" => opts[:state]
    })
  end

  # Unknown when the row has neither field: absent keys are not "never ran out".
  defp budget_exhausted(run) do
    if has_field?(run, :error_code) or has_field?(run, :blocked_on) do
      to_string(field(run, :error_code)) == "token_budget" or
        to_string(field(run, :blocked_on)) == "budget"
    end
  end

  defp ok?(status) when status in [:succeeded, "succeeded"], do: true
  defp ok?(status) when status in [:failed, :rejected, "failed", "rejected"], do: false
  defp ok?(_pending), do: nil

  defp order(inv), do: {field(inv, :step_seq) || 0, to_string(field(inv, :tool_call_id))}

  defp field(%{} = row, key) do
    case Map.fetch(row, key) do
      {:ok, value} -> value
      :error -> Map.get(row, Atom.to_string(key))
    end
  end

  defp field(_row, _key), do: nil

  defp has_field?(%{} = row, key),
    do: Map.has_key?(row, key) or Map.has_key?(row, Atom.to_string(key))

  defp has_field?(_row, _key), do: false
end
