defmodule AshAcceptance.AgentRun.Atoms do
  @moduledoc """
  An agent run's addressed atoms (`AshAcceptance.Evidence.Atom`): what a fact
  reads, a judge is shown and a candidate cites, with the same ids and digests
  as a journey run's.

  The address is the run (`run` its id, `journey` `"agent:<agent>"`, its
  locale, no attempt and no step) and a key:

  | key | kind | what |
  |---|---|---|
  | `run` | `:agent` | status, model calls, budget, the tools it called |
  | `answer` | `:answer` | its final answer |
  | `tool_call.<n>` | `:tool_call` | the n-th call the model made |
  | `invocation.<n>` | `:effect` | the n-th effectful call it requested |
  | `record.<n>` | `:record` | the n-th record it wrote |
  | `check.<id>` | `:check` | a code check the host ran on its result |
  | `change.<n>` | `:change` | the n-th file it changed |
  | `state.before`, `state.after` | `:state` | the snapshot the host read before or after the run's step |

  `n` counts from 1, in the order the run recorded them. A field the run did
  not record has no atoms. A snapshot is evidence for the state observations
  only: it is not shown to the prose judge (`AshAcceptance.Compile`), which
  is never asked about record-level state.

  Bytes the run recorded that are not valid UTF-8 (a check's output, say) are
  replaced with U+FFFD, so an atom always has a digest. Valid text is unchanged.
  """

  alias AshAcceptance.AgentRun
  alias AshAcceptance.AgentRun.Attestation
  alias AshAcceptance.Evidence.Atom, as: EvAtom

  @doc "The run's atoms by key."
  @spec of(AgentRun.t()) :: %{String.t() => EvAtom.t()}
  def of(%AgentRun{} = run) do
    run = AgentRun.valid_text(run)

    [
      {"run", :agent, run_text(run), run_value(run)},
      run.answer != nil && {"answer", :answer, AgentRun.answer_text(run), run.answer}
    ]
    |> Kernel.++(numbered(run.tool_calls, "tool_call", :tool_call, &call_text/1))
    |> Kernel.++(numbered(run.invocations, "invocation", :effect, &invocation_text/1))
    |> Kernel.++(numbered(run.records, "record", :record, &record_text/1))
    |> Kernel.++(
      for c <- run.checks || [], do: {"check." <> c["id"], :check, check_text(run, c), c}
    )
    |> Kernel.++(
      numbered(run.changes, "change", :change, &"#{&1["op"] || "changed"} #{&1["path"]}")
    )
    |> Kernel.++(state(run.state))
    |> Enum.filter(&is_tuple/1)
    |> Map.new(fn {key, kind, text, value} ->
      {key, EvAtom.new(address(run, key), kind, nonblank(text, key), value)}
    end)
  end

  @doc "The id of the atom of `run` at `key`."
  @spec id(AgentRun.t(), String.t()) :: String.t()
  def id(%AgentRun{} = run, key),
    do: run |> address(key) |> AgentRun.valid_text() |> EvAtom.id()

  @doc "The key of the `n`-th (from 1) item of a list field: `\"tool_call.3\"`."
  @spec key(String.t(), pos_integer()) :: String.t()
  def key(prefix, n), do: "#{prefix}.#{n}"

  defp address(run, key),
    do: %{run: run.id, journey: "agent:" <> run.agent, locale: run.locale, key: key}

  defp numbered(nil, _prefix, _kind, _text), do: []

  defp numbered(list, prefix, kind, text) do
    for {item, n} <- Enum.with_index(list, 1), do: {key(prefix, n), kind, text.(item), item}
  end

  defp run_value(run) do
    %{
      "status" => run.status,
      "version" => run.version,
      "step_count" => run.step_count,
      "budget_exhausted" => run.budget_exhausted,
      "tools" =>
        run.tool_calls && run.tool_calls |> Enum.map(&tool/1) |> Enum.uniq() |> Enum.sort()
    }
  end

  defp run_text(run) do
    tools =
      case run.tool_calls do
        nil -> "tool calls not recorded"
        [] -> "no tool calls"
        calls -> "called " <> (calls |> Enum.map(&tool/1) |> Enum.uniq() |> Enum.join(", "))
      end

    steps =
      if run.step_count, do: "#{run.step_count} model calls", else: "model calls not recorded"

    "agent #{run.agent} run #{run.id}: #{run.status}, #{steps}, #{tools}"
  end

  defp tool(call), do: to_string(call["target"] || call["name"])

  defp call_text(call) do
    args = if call["args"], do: " " <> AgentRun.canonical(call["args"]), else: ""

    ok =
      case call["ok"] do
        true -> " (accepted)"
        false -> " (refused)"
        _ -> ""
      end

    "called #{call["name"] || call["target"]}#{args}#{ok}"
  end

  defp invocation_text(inv) do
    "requested #{inv["target"]} #{AgentRun.canonical(inv["args"] || %{})}" <>
      " (#{inv["status"] || "status not recorded"}, approval #{inv["approval_mode"] || "none"})"
  end

  defp record_text(r), do: "wrote #{r["resource"]} #{r["id"]} (#{r["action"] || "write"})"

  defp check_text(run, c) do
    head =
      "#{c["kind"]} check #{c["id"]}: #{c["command"] || "(command not recorded)"} exited #{c["exit"]}"

    counts = if c["counts"], do: " " <> AgentRun.canonical(c["counts"]), else: ""
    attestation = "\n" <> Attestation.describe(run, c)
    output = if is_binary(c["output"]) and c["output"] != "", do: "\n" <> c["output"], else: ""
    head <> counts <> attestation <> output
  end

  defp state(%{} = state) do
    for side <- ~w(before after), snapshot = state[side], snapshot != nil do
      {"state." <> side, :state, state_text(side, snapshot), snapshot}
    end
  end

  defp state(_none), do: []

  defp state_text(side, %{} = snapshot) do
    "the records #{side} the step (#{map_size(snapshot)}): " <> AgentRun.canonical(snapshot)
  end

  defp state_text(side, _unreadable), do: "the snapshot #{side} the step is not a map of records"

  defp nonblank("", key), do: "(#{key} is empty)"
  defp nonblank(text, _key), do: text
end
