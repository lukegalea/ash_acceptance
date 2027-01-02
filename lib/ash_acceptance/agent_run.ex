defmodule AshAcceptance.AgentRun do
  @moduledoc """
  One agent run, as evidence: what the run recorded, normalized so that any
  agent runtime can be judged against acceptance criteria. The package does not
  depend on an agent runtime; a host reads its own rows and builds this record
  (`AshAcceptance.AgentRun.Source`, or `AshAcceptance.AgentRun.Records` for
  runtimes shaped as runs, steps and invocations).

      {:ok, run} =
        AshAcceptance.AgentRun.new(%{
          "id" => "run-1",
          "agent" => "triage",
          "status" => "completed",
          "tree" => %{"commit" => commit_sha, "id" => tree_sha},
          "answer" => %{"queue" => "billing"},
          "tool_calls" => [%{"name" => "read_ticket", "ok" => true}],
          "checks" => [%{"id" => "suite", "kind" => "test", "exit" => 0, "counts" => %{"tests" => 12, "failures" => 0}}]
        })

  | Field | What |
  |---|---|
  | `id`, `agent` | the run's id and the agent's key (required) |
  | `version` | the agent version that ran |
  | `status` | `completed`, `failed`, `cancelled`, `blocked`, `waiting`, `running` or `queued` (required) |
  | `locale` | the locale it ran in; `"und"` when it names none |
  | `tree` | `%{"commit", "id"}`: the source tree it ran on (full SHAs) |
  | `step_count` | the model calls it made |
  | `budget_exhausted` | whether it ran out of budget |
  | `answer` | its final answer |
  | `tool_calls` | every call the model made: `name`, and optionally `target`, `args`, `ok`, `surface`, `proposal`, `step` |
  | `invocations` | every effectful call it requested: `target`, `args`, `approval_mode`, `status` |
  | `records` | the records it wrote: `resource`, `id`, `action` |
  | `refs` | the references its tools returned (what an answer may cite) |
  | `checks` | code checks a host ran on its result, outside the agent's tools: `id`, `kind` (`compile`, `test`, `probe`), `command`, `exit`, `output`, `counts`, `results` (a `test` check's per-test results: the envelope `AshAcceptance.ExUnitFormatter` writes, read with `AshAcceptance.Checks.load/1`), and its attestation: `ci` (the CI job that ran it, as `AshJourneys.CiJob` records one) and `environment` (`test`, `staging` or `operated`) (`AshAcceptance.AgentRun.Attestation`) |
  | `changes` | the files it changed: `path`, `op` |
  | `state` | the records around the run's step, as the host read them before and after it: `%{"before" => snapshot, "after" => snapshot}`, a snapshot being a map of each record's key (its source key, as the host names it) to its attributes (`AshAcceptance.AgentRun.Observe`'s `state_*` kinds) |

  **Absent is not empty.** A field the host did not record is `nil`, and an
  observation that needs it is `unknown`, never `in` or `out`. `[]` means the
  host recorded that there were none.

  `digest/1` is the SHA-256 of the record's canonical JSON: the run's evidence
  digest in a candidate. A run with no `state` has no `state` key in its JSON,
  so its digest is the one it had before the field existed.
  """

  alias AshAcceptance.AgentRun.Attestation
  alias AshAcceptance.Evidence.Atom, as: EvAtom

  @statuses ~w(completed failed cancelled blocked waiting running queued)
  @finished ~w(completed failed cancelled)

  @lists ~w(tool_calls invocations records refs checks changes)a

  @enforce_keys [:id, :agent, :status]
  defstruct [
    :id,
    :agent,
    :version,
    :status,
    :tree,
    :step_count,
    :budget_exhausted,
    :answer,
    :tool_calls,
    :invocations,
    :records,
    :refs,
    :checks,
    :changes,
    :state,
    locale: "und"
  ]

  @type t :: %__MODULE__{
          id: String.t(),
          agent: String.t(),
          version: String.t() | nil,
          status: String.t(),
          locale: String.t(),
          tree: %{String.t() => String.t()} | nil,
          step_count: non_neg_integer() | nil,
          budget_exhausted: boolean() | nil,
          answer: term(),
          tool_calls: [map()] | nil,
          invocations: [map()] | nil,
          records: [map()] | nil,
          refs: [String.t()] | nil,
          checks: [map()] | nil,
          changes: [map()] | nil,
          state: %{String.t() => term()} | nil
        }

  @doc "The statuses a run may have."
  @spec statuses() :: [String.t()]
  def statuses, do: @statuses

  @doc "Whether the run has finished (`completed`, `failed` or `cancelled`)."
  @spec finished?(t()) :: boolean()
  def finished?(%__MODULE__{status: status}), do: status in @finished

  @doc """
  The run of `attrs` (a map with atom or string keys, see the moduledoc).
  Keys of nested maps are made strings, so a record reads the same however it
  was built, and bytes that are not valid UTF-8 (in a check's output, say) are
  replaced with U+FFFD. Two keys of one map that would then be the same key are
  refused, not merged. `{:error, problems}` when a required field is missing or
  a field has the wrong shape.
  """
  @spec new(map() | keyword()) :: {:ok, t()} | {:error, [String.t()]}
  def new(attrs) when is_list(attrs), do: attrs |> Map.new() |> new()

  def new(%{} = attrs) do
    case attrs |> stringify() |> clean() do
      {:ok, a} -> build(a)
      {:error, problem} -> {:error, [problem]}
    end
  end

  defp build(a) do
    run = %__MODULE__{
      id: a["id"] && to_string(a["id"]),
      agent: a["agent"] && to_string(a["agent"]),
      version: a["version"] && to_string(a["version"]),
      status: a["status"] && to_string(a["status"]),
      locale: to_string(a["locale"] || "und"),
      tree: a["tree"],
      step_count: a["step_count"],
      budget_exhausted: a["budget_exhausted"],
      answer: a["answer"],
      tool_calls: a["tool_calls"],
      invocations: a["invocations"],
      records: a["records"],
      refs: a["refs"],
      checks: a["checks"],
      changes: a["changes"],
      state: a["state"]
    }

    case problems(run) do
      [] -> {:ok, run}
      problems -> {:error, problems}
    end
  end

  @doc "As `new/1`, raising `ArgumentError` on a problem."
  @spec new!(map() | keyword()) :: t()
  def new!(attrs) do
    case new(attrs) do
      {:ok, run} -> run
      {:error, problems} -> raise ArgumentError, Enum.join(problems, "; ")
    end
  end

  defp problems(run) do
    [
      blank?(run.id) && "an agent run needs an id",
      blank?(run.agent) && "an agent run needs its agent",
      run.status not in @statuses &&
        "status must be one of #{Enum.join(@statuses, ", ")} (got #{inspect(run.status)})",
      not (is_nil(run.step_count) or (is_integer(run.step_count) and run.step_count >= 0)) &&
        "step_count must be a non-negative integer",
      not (is_nil(run.budget_exhausted) or is_boolean(run.budget_exhausted)) &&
        "budget_exhausted must be a boolean",
      not tree?(run.tree) && "tree must name a full commit SHA and a full tree SHA",
      not (is_nil(run.refs) or (is_list(run.refs) and Enum.all?(run.refs, &is_binary/1))) &&
        "refs must be a list of strings",
      # A snapshot inside it that cannot be read is not a problem of the run: the
      # state observations read it as unknown (`AshAcceptance.AgentRun.Observe`).
      not (is_nil(run.state) or is_map(run.state)) &&
        "state must be a map of the before and after snapshots"
    ]
    |> Kernel.++(
      for field <- @lists -- [:refs],
          value = Map.fetch!(run, field),
          not (is_nil(value) or (is_list(value) and Enum.all?(value, &is_map/1))),
          do: "#{field} must be a list of maps"
    )
    |> Kernel.++(
      for %{} = c <- run.checks || [],
          not (is_binary(c["id"]) and c["kind"] in ~w(compile test probe) and
                 is_integer(c["exit"])),
          do: "a check needs an id, a kind (compile, test or probe) and its exit status"
    )
    |> Kernel.++(
      # Each check becomes the atom `check.<id>`: a repeated id would collapse two
      # checks into one atom, so the evidence would not pin every check read.
      for {id, n} <- Enum.frequencies(for(%{"id" => id} <- run.checks || [], do: id)),
          n > 1,
          do: "check ids must be unique (#{inspect(id)} appears #{n} times)"
    )
    |> Kernel.++(for %{} = c <- run.checks || [], do: Attestation.problems(c))
    |> List.flatten()
    |> Kernel.++(
      for %{} = c <- run.changes || [],
          not is_binary(c["path"]),
          do: "a change needs its path"
    )
    |> Enum.filter(&is_binary/1)
  end

  defp tree?(nil), do: true

  defp tree?(%{"commit" => c, "id" => i}),
    do: AshJourneys.Manifest.full_sha?(c) and AshJourneys.Manifest.full_sha?(i)

  defp tree?(_other), do: false

  @doc "The run as JSON data."
  @spec to_json(t()) :: map()
  def to_json(%__MODULE__{} = run) do
    # `state` is written only when recorded, so a run without it keeps its digest.
    run
    |> Map.from_struct()
    |> then(fn m -> if is_nil(m.state), do: Map.delete(m, :state), else: m end)
    |> stringify()
    |> valid_text()
  end

  @doc "The SHA-256 of the run's canonical JSON: its evidence digest."
  @spec digest(t()) :: String.t()
  def digest(%__MODULE__{} = run) do
    run |> to_json() |> canonical() |> EvAtom.sha256()
  end

  @doc """
  The run as the candidate names it: `kind` `agent`, its id, agent, version,
  locale and `record_sha256` (`digest/1`).
  """
  @spec key(t()) :: map()
  def key(%__MODULE__{} = run) do
    %{
      "kind" => "agent",
      "run_id" => run.id,
      "agent" => run.agent,
      "version" => run.version,
      "locale" => run.locale,
      "record_sha256" => digest(run)
    }
  end

  @doc "The run's answer as text: itself when it is text, else its JSON."
  @spec answer_text(t()) :: String.t()
  def answer_text(%__MODULE__{answer: nil}), do: ""
  def answer_text(%__MODULE__{answer: answer}) when is_binary(answer), do: answer
  def answer_text(%__MODULE__{answer: answer}), do: canonical(answer)

  @doc false
  # Canonical JSON (RFC 8785) of plain data.
  def canonical(data),
    do: data |> Jason.encode!() |> Jason.decode!() |> AshJourneys.Ir.canonical_json()

  @doc false
  def stringify(%{__struct__: _} = struct) do
    # Dates, times and decimals read as their text; any other struct as its fields.
    if String.Chars.impl_for(struct),
      do: to_string(struct),
      else: struct |> Map.from_struct() |> stringify()
  end

  def stringify(%{} = map),
    do: Map.new(map, fn {key, value} -> {to_string(key), stringify(value)} end)

  def stringify(list) when is_list(list), do: Enum.map(list, &stringify/1)

  def stringify(atom) when is_atom(atom) and atom not in [nil, true, false],
    do: Atom.to_string(atom)

  def stringify(value), do: value

  @doc false
  # `data` with every text in it valid UTF-8. What is valid already is unchanged, so
  # digests over it are too. `new/1` does this; a run struct built by hand has not been
  # through it. Raises `ArgumentError` where `new/1` refuses.
  def valid_text(data) do
    case clean(data) do
      {:ok, data} -> data
      {:error, problem} -> raise ArgumentError, problem
    end
  end

  defp clean(data) do
    {:ok, valid(data)}
  catch
    {__MODULE__, :same_keys} ->
      {:error, "two keys of a map differ only in bytes that are not valid UTF-8"}
  end

  defp valid(%__MODULE__{} = run), do: struct(run, run |> Map.from_struct() |> valid())
  defp valid(%{__struct__: _} = struct), do: struct

  defp valid(%{} = map) do
    cleaned = Map.new(map, fn {key, value} -> {valid(key), valid(value)} end)
    if map_size(cleaned) == map_size(map), do: cleaned, else: throw({__MODULE__, :same_keys})
  end

  defp valid(list) when is_list(list), do: Enum.map(list, &valid/1)
  defp valid(text) when is_binary(text), do: String.replace_invalid(text)
  defp valid(value), do: value

  defp blank?(value), do: value in [nil, ""]
end
