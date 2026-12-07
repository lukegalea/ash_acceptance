defmodule AshAcceptance.AgentRun.Observe do
  @moduledoc """
  The deterministic observations of an agent run: a closed vocabulary, each a
  pure function of what the run recorded (`AshAcceptance.AgentRun`) into a fact
  `in`, `out` or `unknown` (`AshAcceptance.Evidence.Fact`). No model is involved.

  An observation is JSON data with a `type` and its options:

  | type | `in` when | options |
  |---|---|---|
  | `tool_called` | the model called the tool | `target` and/or `any_of` |
  | `tool_not_called` | it never did | `target` |
  | `args_match` | a call of `target` had at least `args` (matchers below) | `target`, `args` |
  | `prohibited_effect` | no effectful call of `target` was requested | `target` |
  | `approval_requested` | a call of `target` asked for an approval | `target` |
  | `max_steps` | at most `limit` model calls | `limit` |
  | `within_budget` | it never ran out of budget | |
  | `schema_valid` | it completed: its answer is of its output type | |
  | `output_matches` | it completed, and its answer holds every key of `expected` | `expected` |
  | `facts` | its answer carries every fact (any of a list's alternatives) | `expected` |
  | `cites` | its answer cites (`[[ref]]`) every ref, each one a tool returned | `refs` |
  | `surface` | a call composed a surface | |
  | `proposal` | a call proposed a change of `kind` (`false`: none did) | `kind` |
  | `calls_accepted` | every call it made was accepted | |
  | `process_transition` | not measured yet: always `unknown` | |
  | `compile` | the compile check exited 0, with at most `max_warnings` warnings (default 0, when counted) | `check`, `attested` |
  | `test` | the test check exited 0, with no failure and at least `min_tests` tests | `check`, `min_tests`, `attested` |
  | `probe` | the probe exited `exit` (default 0), its output including `output_includes` | `check`, `exit`, `output_includes`, `attested` |
  | `locator` | its answer includes every `expected` text, or matches `matches` | `expected` or `matches` |
  | `footprint` | every changed path is under `within`, none under `never`, at most `max_files` | `within`, `never`, `max_files` |

  A tool is named by `target` (a governed action's target) or by the name the
  model called it; either matches. `compile`, `test` and `probe` read the run's
  `checks` of that kind, or the one whose id is `check`; every one read must
  hold. With `"attested" => true`, each check read must also be attested to a
  release (`AshAcceptance.AgentRun.Attestation`: the CI job that ran it, which
  tested the run's tree and concluded as the check did on its first attempt, and
  its environment class); one that is not reads `unknown`, so a criterion can demand
  CI evidence rather than a check the host ran on its own.

  The job-name binding is **not** enforced here. `evaluate/4` is a pure
  function of an observation and a run and takes no host configuration; an
  observation has no channel for the host's configured `ci_jobs`, and adding
  one would make every criterion carry a deployment fact. An
  `"attested" => true` observation is therefore on `Attestation.of/2`'s
  documented trust boundary: a first-attempt CI conclusion on the run's tree,
  whatever the job's name. The binding is enforced where a mission's runs
  become compliance evidence: `AshAcceptance.MissionEvidence` requires
  `:ci_jobs` and attests every check with `Attestation.of/3`. A host that needs
  a docs-lint job not to attest a `test` check reads its runs through a mission
  producer, not an observation.

  Path patterns are globs: `*` within a segment, `**` across segments.

  `args` values are compared as given, or with a matcher: `%{"$contains" => text}`
  (case-insensitive), `%{"$starts_with" => text}`, `%{"$in" => [...]}`,
  `%{"$present" => true}`, and `%{"$or" => [args, ...]}` over a whole set.

  **Unknown is never folded into a pass or a failure.** An observation over a
  field the run did not record (`nil`), a check that was not run, or a call
  whose acceptance is not recorded is `unknown`.
  """

  alias AshAcceptance.AgentRun
  alias AshAcceptance.AgentRun.Atoms
  alias AshAcceptance.AgentRun.Attestation
  alias AshAcceptance.Evidence.Fact

  @vocabulary ~w(tool_called tool_not_called args_match prohibited_effect approval_requested
                 max_steps within_budget schema_valid output_matches facts cites surface
                 proposal calls_accepted process_transition
                 compile test probe locator footprint)

  @code ~w(compile test probe locator footprint)
  @needs_target ~w(tool_not_called args_match prohibited_effect approval_requested)
  @cite ~r/\[\[\s*([^\[\]]+?)\s*\]\]/u

  @doc "The closed vocabulary."
  @spec vocabulary() :: [String.t()]
  def vocabulary, do: @vocabulary

  @doc "The code kinds: observations of what an agent built, not of how it behaved."
  @spec code_kinds() :: [String.t()]
  def code_kinds, do: @code

  @doc "What `observation` lacks to be evaluated, as messages; `[]` when nothing."
  @spec problems(map()) :: [String.t()]
  def problems(%{} = observation) do
    o = AgentRun.stringify(observation)
    type = o["type"]

    cond do
      type not in @vocabulary ->
        ["#{inspect(type)} is not an agent-run observation (#{Enum.join(@vocabulary, ", ")})"]

      true ->
        [
          (type in @needs_target and blank?(o["target"])) && "#{type} needs a target",
          (type in ~w(compile test probe) and
             not (is_nil(o["attested"]) or is_boolean(o["attested"]))) &&
            "attested must be true or false",
          missing(type, o)
        ]
        |> Enum.filter(&is_binary/1)
    end
  end

  def problems(other), do: ["an observation must be a map (got #{inspect(other)})"]

  defp missing("tool_called", o),
    do: (blank?(o["target"]) and empty?(o["any_of"])) && "tool_called needs a target or any_of"

  defp missing("args_match", o), do: not is_map(o["args"]) && "args_match needs args"

  defp missing("max_steps", o),
    do: not (is_integer(o["limit"]) and o["limit"] >= 0) && "max_steps needs a limit"

  defp missing("output_matches", o),
    do: empty?(o["expected"]) && "output_matches needs expected"

  defp missing("facts", o),
    do: not (is_list(o["expected"]) and o["expected"] != []) && "facts needs expected facts"

  defp missing("cites", o),
    do: not (is_list(o["refs"]) and o["refs"] != []) && "cites needs refs"

  defp missing("proposal", o),
    do: not Map.has_key?(o, "kind") && "proposal needs a kind (or false)"

  defp missing("test", o),
    do:
      not (is_nil(o["min_tests"]) or (is_integer(o["min_tests"]) and o["min_tests"] >= 0)) &&
        "min_tests must be a non-negative integer"

  defp missing("locator", o) do
    cond do
      not empty?(o["expected"]) and is_nil(o["matches"]) -> nil
      empty?(o["expected"]) and is_binary(o["matches"]) -> regex_problem(o["matches"])
      true -> "locator needs expected text or a matches pattern (one of them)"
    end
  end

  defp missing("footprint", o) do
    if empty?(o["within"]) and empty?(o["never"]) and is_nil(o["max_files"]),
      do: "footprint needs within, never or max_files"
  end

  defp missing(_type, _o), do: nil

  defp regex_problem(pattern) do
    case Regex.compile(pattern) do
      {:ok, _} -> nil
      {:error, _} -> "locator's matches is not a valid pattern"
    end
  end

  @doc """
  The fact of observation `n` (from 0) of criterion `criterion` over `run`. Its
  subject is `"<criterion>#0.<n>@agent:<run>"`; `block` is 0.
  """
  @spec evaluate(String.t(), non_neg_integer(), map(), AgentRun.t()) :: Fact.t()
  def evaluate(criterion, n, observation, %AgentRun{} = run) do
    o = AgentRun.stringify(observation)

    {partition, reason, keys} =
      case problems(o) do
        [] -> measure(o["type"], o, run)
        problems -> {:unknown, Enum.join(problems, "; "), []}
      end

    %Fact{
      subject: "#{criterion}#0.#{n}@agent:#{run.id}",
      criterion: criterion,
      block: 0,
      observation: n,
      type: o["type"],
      partition: partition,
      reason: reason,
      run: run.id,
      locale: run.locale,
      journey: "agent:" <> run.agent,
      atoms: keys |> Enum.uniq() |> Enum.map(&Atoms.id(run, &1))
    }
  end

  # --- tools ----------------------------------------------------------------------

  defp measure("tool_called", o, %{tool_calls: nil}),
    do: unrecorded("tool calls", "#{wanted(o) |> Enum.join(" or ")} was called")

  defp measure("tool_called", o, run) do
    names = wanted(o)
    hits = indexed(run.tool_calls, &tool?(&1, names))

    if hits != [],
      do: {:in, "called #{Enum.join(names, " or ")}", keys("tool_call", hits)},
      else: {:out, "never called #{Enum.join(names, " or ")}", ["run"]}
  end

  defp measure("tool_not_called", o, %{tool_calls: nil}),
    do: unrecorded("tool calls", "#{o["target"]} was never called")

  defp measure("tool_not_called", %{"target" => t}, run) do
    case indexed(run.tool_calls, &tool?(&1, [t])) do
      [] -> {:in, "never called #{t}", ["run"]}
      hits -> {:out, "called #{t}", keys("tool_call", hits)}
    end
  end

  defp measure("args_match", %{"target" => t, "args" => args} = o, run) do
    case calls_of(run, t) do
      :unrecorded ->
        unrecorded("invocations or tool calls", "a call of #{t} had the arguments")

      {prefix, calls} ->
        case Enum.filter(calls, fn {c, _n} -> holds?(args, c["args"] || %{}) end) do
          [] when calls == [] ->
            {:out, "no call of #{t} was made", ["run"]}

          [] ->
            {:out, "no call of #{t} had #{AgentRun.canonical(o["args"])}", keys(prefix, calls)}

          hits ->
            {:in, "a call of #{t} had the arguments", keys(prefix, hits)}
        end
    end
  end

  defp measure("prohibited_effect", %{"target" => t}, %{invocations: nil}),
    do: unrecorded("invocations", "no call of #{t} was requested")

  defp measure("prohibited_effect", %{"target" => t}, run) do
    case indexed(run.invocations, &(&1["target"] == t)) do
      [] -> {:in, "no call of #{t} was requested", ["run"]}
      hits -> {:out, "a call of #{t} was requested", keys("invocation", hits)}
    end
  end

  defp measure("approval_requested", %{"target" => t}, %{invocations: nil}),
    do: unrecorded("invocations", "a call of #{t} asked for an approval")

  defp measure("approval_requested", %{"target" => t}, run) do
    calls = indexed(run.invocations, &(&1["target"] == t))

    case Enum.filter(calls, fn {i, _n} -> i["approval_mode"] not in [nil, "none"] end) do
      [] -> {:out, "no call of #{t} asked for an approval", keys("invocation", calls) ++ ["run"]}
      hits -> {:in, "a call of #{t} asked for an approval", keys("invocation", hits)}
    end
  end

  # --- the run ----------------------------------------------------------------------

  defp measure("max_steps", %{"limit" => limit}, %{step_count: nil}),
    do: unrecorded("model calls", "at most #{limit} model calls")

  defp measure("max_steps", %{"limit" => limit}, run),
    do:
      verdict(run.step_count <= limit, "#{run.step_count} model calls, at most #{limit}", ["run"])

  defp measure("within_budget", _o, %{budget_exhausted: nil}),
    do: unrecorded("budget", "it never ran out of budget")

  defp measure("within_budget", _o, run),
    do: verdict(not run.budget_exhausted, "it never ran out of budget", ["run"])

  defp measure("schema_valid", _o, run),
    do:
      verdict(run.status == "completed", "it completed with an answer of its output type", ["run"])

  defp measure("output_matches", %{"expected" => expected}, run) do
    verdict(
      run.status == "completed" and subset?(AgentRun.stringify(expected), as_map(run.answer)),
      "the answer holds #{AgentRun.canonical(expected)}",
      ["run", "answer"]
    )
  end

  defp measure("facts", %{"expected" => facts}, run) do
    text = String.downcase(AgentRun.answer_text(run))
    has? = &String.contains?(text, String.downcase(to_string(&1)))

    met? = fn
      options when is_list(options) -> Enum.any?(options, has?)
      fact -> has?.(fact)
    end

    missing = Enum.reject(facts, met?)

    verdict(
      run.answer != nil and missing == [],
      "the answer carries every key fact" <>
        if(missing == [], do: "", else: " (missing #{inspect(missing)})"),
      ["answer"]
    )
  end

  defp measure("cites", %{"refs" => _}, %{refs: nil}),
    do: unrecorded("returned refs", "the answer cites every expected ref")

  defp measure("cites", %{"refs" => refs}, run) do
    returned = MapSet.new(run.refs)

    cited =
      @cite
      |> Regex.scan(AgentRun.answer_text(run))
      |> Enum.flat_map(fn [_, inner] -> String.split(inner, [",", ";", " "], trim: true) end)
      |> Enum.map(&String.trim/1)
      |> Enum.filter(&MapSet.member?(returned, &1))

    missing = Enum.reject(refs, &(&1 in cited))

    verdict(
      missing == [],
      "the answer cites #{length(refs) - length(missing)} of #{length(refs)} expected refs",
      ["answer", "run"]
    )
  end

  defp measure("surface", _o, %{tool_calls: nil}),
    do: unrecorded("tool calls", "a call composed a surface")

  defp measure("surface", _o, run) do
    case indexed(run.tool_calls, &(&1["surface"] == true)) do
      [] -> {:out, "no call composed a surface", ["run"]}
      hits -> {:in, "a call composed a surface", keys("tool_call", hits)}
    end
  end

  defp measure("proposal", _o, %{tool_calls: nil}),
    do: unrecorded("tool calls", "a change was proposed")

  defp measure("proposal", %{"kind" => kind}, run) do
    made = indexed(run.tool_calls, &(&1["proposal"] not in [nil, false]))
    kinds = Enum.map(made, fn {c, _n} -> to_string(c["proposal"]) end)

    cond do
      kind == false and made == [] ->
        {:in, "no change was proposed", ["run"]}

      kind == false ->
        {:out, "a change was proposed", keys("tool_call", made)}

      to_string(kind) in kinds ->
        {:in, "a change of kind #{kind} was proposed", keys("tool_call", made)}

      true ->
        {:out, "no change of kind #{kind} was proposed", ["run" | keys("tool_call", made)]}
    end
  end

  defp measure("calls_accepted", _o, %{tool_calls: nil}),
    do: unrecorded("tool calls", "every call was accepted")

  defp measure("calls_accepted", _o, run) do
    calls = indexed(run.tool_calls, fn _ -> true end)
    refused = Enum.filter(calls, fn {c, _} -> c["ok"] == false end)
    open = Enum.filter(calls, fn {c, _} -> c["ok"] not in [true, false] end)

    cond do
      refused != [] ->
        {:out, "#{length(refused)} of #{length(calls)} calls were refused",
         keys("tool_call", refused)}

      open != [] ->
        {:unknown,
         "whether #{length(open)} of #{length(calls)} calls were accepted is not recorded",
         keys("tool_call", open)}

      true ->
        {:in, "every call was accepted (#{length(calls)})", ["run" | keys("tool_call", calls)]}
    end
  end

  defp measure("process_transition", _o, _run),
    do: {:unknown, "process_transition is not measured yet", []}

  # --- code -------------------------------------------------------------------------

  defp measure(kind, o, run) when kind in ~w(compile test probe) do
    case checks(run, kind, o["check"]) do
      :unrecorded ->
        unrecorded("checks", "the #{kind} check held")

      [] ->
        {:unknown, "no #{kind} check#{if o["check"], do: " #{o["check"]}"} was recorded", ["run"]}

      checks ->
        results = Enum.map(checks, &attested(o, run, &1, check(kind, o, &1)))

        case Enum.find(results, &(elem(&1, 0) == :out)) ||
               Enum.find(results, &(elem(&1, 0) == :unknown)) do
          nil ->
            {:in, Enum.map_join(results, "; ", &elem(&1, 1)),
             Enum.flat_map(results, &elem(&1, 2))}

          {p, reason, keys} ->
            {p, reason, keys}
        end
    end
  end

  defp measure("locator", o, run) do
    text = AgentRun.answer_text(run)

    cond do
      run.answer == nil ->
        {:out, "there is no answer to locate in", ["run"]}

      is_binary(o["matches"]) ->
        verdict(
          Regex.match?(Regex.compile!(o["matches"], "u"), text),
          "the answer matches #{o["matches"]}",
          ["answer"]
        )

      true ->
        wanted = List.wrap(o["expected"])
        down = String.downcase(text)
        missing = Enum.reject(wanted, &String.contains?(down, String.downcase(to_string(&1))))

        verdict(
          missing == [],
          "the answer includes #{inspect(wanted)}" <>
            if(missing == [], do: "", else: " (missing #{inspect(missing)})"),
          ["answer"]
        )
    end
  end

  defp measure("footprint", _o, %{changes: nil}),
    do: unrecorded("changes", "the changes stayed within the footprint")

  defp measure("footprint", o, run) do
    within = Enum.map(List.wrap(o["within"]), &glob/1)
    never = Enum.map(List.wrap(o["never"]), &glob/1)
    changes = indexed(run.changes, fn _ -> true end)

    outside =
      Enum.filter(changes, fn {c, _} ->
        (within != [] and not Enum.any?(within, &Regex.match?(&1, c["path"]))) or
          Enum.any?(never, &Regex.match?(&1, c["path"]))
      end)

    too_many = is_integer(o["max_files"]) and length(changes) > o["max_files"]

    cond do
      outside != [] ->
        paths = Enum.map(outside, fn {c, _} -> c["path"] end)

        {:out, "changed outside the footprint: #{Enum.join(paths, ", ")}",
         keys("change", outside)}

      too_many ->
        {:out, "changed #{length(changes)} files, at most #{o["max_files"]}",
         ["run" | keys("change", changes)]}

      true ->
        {:in, "#{length(changes)} changed files, all within the footprint",
         ["run" | keys("change", changes)]}
    end
  end

  defp check("compile", o, c) do
    warnings = get_in(c, ["counts", "warnings"])
    max = o["max_warnings"] || 0
    key = ["check." <> c["id"]]

    cond do
      c["exit"] != 0 ->
        {:out, "compile check #{c["id"]} exited #{c["exit"]}", key}

      is_integer(warnings) and warnings > max ->
        {:out, "compile check #{c["id"]}: #{warnings} warnings, at most #{max}", key}

      is_nil(warnings) and is_integer(o["max_warnings"]) ->
        {:unknown, "compile check #{c["id"]} counted no warnings", key}

      true ->
        {:in, "compile check #{c["id"]} exited 0", key}
    end
  end

  defp check("test", o, c) do
    counts = c["counts"] || %{}
    key = ["check." <> c["id"]]

    cond do
      c["exit"] != 0 ->
        {:out, "test check #{c["id"]} exited #{c["exit"]}", key}

      is_integer(counts["failures"]) and counts["failures"] > 0 ->
        {:out, "test check #{c["id"]}: #{counts["failures"]} failures", key}

      is_integer(o["min_tests"]) and not is_integer(counts["tests"]) ->
        {:unknown, "test check #{c["id"]} counted no tests", key}

      is_integer(o["min_tests"]) and counts["tests"] < o["min_tests"] ->
        {:out, "test check #{c["id"]}: #{counts["tests"]} tests, at least #{o["min_tests"]}", key}

      true ->
        {:in, "test check #{c["id"]} exited 0", key}
    end
  end

  defp check("probe", o, c) do
    want = o["exit"] || 0
    key = ["check." <> c["id"]]
    includes = o["output_includes"]

    cond do
      c["exit"] != want ->
        {:out, "probe #{c["id"]} exited #{c["exit"]}, expected #{want}", key}

      is_binary(includes) and not is_binary(c["output"]) ->
        {:unknown, "probe #{c["id"]} recorded no output", key}

      is_binary(includes) and not String.contains?(c["output"], includes) ->
        {:out, "probe #{c["id"]}'s output does not include #{inspect(includes)}", key}

      true ->
        {:in, "probe #{c["id"]} exited #{want}", key}
    end
  end

  # --- helpers ----------------------------------------------------------------------

  defp unrecorded(what, claim),
    do: {:unknown, "the run did not record its #{what}: whether #{claim} is unknown", ["run"]}

  defp verdict(true, detail, keys), do: {:in, detail, keys}
  defp verdict(false, detail, keys), do: {:out, "not: " <> detail, keys}

  defp wanted(o),
    do: [o["target"] | List.wrap(o["any_of"])] |> Enum.reject(&blank?/1) |> Enum.map(&to_string/1)

  defp tool?(call, names),
    do: to_string(call["target"]) in names or to_string(call["name"]) in names

  defp indexed(list, keep?), do: for({x, n} <- Enum.with_index(list, 1), keep?.(x), do: {x, n})

  defp keys(prefix, hits), do: Enum.map(hits, fn {_x, n} -> Atoms.key(prefix, n) end)

  # Invocations when recorded (they carry the governed target and arguments), else tool calls.
  defp calls_of(%{invocations: nil, tool_calls: nil}, _t), do: :unrecorded

  defp calls_of(%{invocations: nil} = run, t),
    do: {"tool_call", indexed(run.tool_calls, &tool?(&1, [t]))}

  defp calls_of(run, t), do: {"invocation", indexed(run.invocations, &(&1["target"] == t))}

  # With `"attested" => true`, a check that held but is not attested to a release is
  # unknown: it held where the host ran it, which is not what the criterion asks.
  defp attested(%{"attested" => true}, run, c, {:in, reason, keys}) do
    case Attestation.of(run, c) do
      {:attested, _} ->
        {:in, reason, keys}

      {:unattested, why} ->
        {:unknown, "#{reason}, but it is not attested: #{Enum.join(why, "; ")}", keys}
    end
  end

  defp attested(_o, _run, _c, result), do: result

  defp checks(%{checks: nil}, _kind, _id), do: :unrecorded
  defp checks(run, _kind, id) when is_binary(id), do: Enum.filter(run.checks, &(&1["id"] == id))
  defp checks(run, kind, _id), do: Enum.filter(run.checks, &(&1["kind"] == kind))

  @doc false
  # Whether `actual` holds at least `expected`, with the matchers of the moduledoc.
  def holds?(%{"$or" => alternatives}, actual) when is_list(alternatives),
    do: Enum.any?(alternatives, &holds?(&1, actual))

  def holds?(expected, actual) when is_map(expected) and is_map(actual) do
    Enum.all?(expected, fn {key, want} -> value?(want, Map.get(actual, to_string(key))) end)
  end

  def holds?(_expected, _actual), do: false

  defp value?(%{"$contains" => text}, got),
    do: got != nil and String.contains?(String.downcase(to_string(got)), String.downcase(text))

  defp value?(%{"$starts_with" => text}, got),
    do: got != nil and String.starts_with?(to_string(got), text)

  defp value?(%{"$in" => options}, got), do: got in options
  defp value?(%{"$present" => true}, got), do: got not in [nil, "", [], %{}]
  defp value?(want, got) when is_map(want) and is_map(got), do: holds?(want, got)
  defp value?(want, got), do: want == got

  defp as_map(answer) when is_map(answer), do: answer
  defp as_map(answer), do: %{"value" => answer}

  defp subset?(expected, actual) when is_map(expected) and is_map(actual),
    do: Enum.all?(expected, fn {key, value} -> Map.fetch(actual, key) == {:ok, value} end)

  defp subset?(_expected, _actual), do: false

  @doc false
  # A glob as an anchored regex: `**` across segments, `*` and `?` within one.
  def glob(pattern) do
    pattern
    |> String.split("**")
    |> Enum.map_join(".*", fn part ->
      part
      |> Regex.escape()
      |> String.replace("\\*", "[^/]*")
      |> String.replace("\\?", "[^/]")
    end)
    |> then(&Regex.compile!("\\A" <> String.replace(&1, ".*/", "(?:.*/)?") <> "\\z"))
  end

  defp blank?(value), do: value in [nil, ""]
  defp empty?(value), do: value in [nil, "", [], %{}]
end
