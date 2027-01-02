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
  | `exunit` | the named ExUnit test passed: the one `file::test name` of `test`, or every one tagged `ac` | `suite`, `test` or `ac`, `check`, `attested` |
  | `probe` | the probe exited `exit` (default 0), its output including `output_includes` | `check`, `exit`, `output_includes`, `withhold_output`, `attested` |
  | `locator` | its answer includes every `expected` text, or matches `matches` | `expected` or `matches` |
  | `footprint` | every changed path is under `within`, none under `never`, at most `max_files` | `within`, `never`, `max_files` |
  | `state_unchanged` | every record `keys` selects (every record, without `keys`) is the same after the step as before it | `keys` |
  | `state_count_delta` | the records `keys` selects number exactly `delta` more after the step than before it (negative: fewer) | `keys`, `delta` |
  | `state_transition` | the record `key` had `attribute` equal to `from` before the step, and to `to` after it | `key`, `attribute`, `from`, `to` |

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

  ## What a probe printed

  The reason of a probe that did not hold quotes the end of what the probe
  printed, so an agent's repair turn says what went wrong: at most 400
  characters and 1,600 bytes of it, on one line (a newline is written `\\n`),
  with control, format and blank characters removed, between quotation marks and
  labelled as untrusted program output. Double quotation marks inside it, curly
  and full-width ones too, are escaped with a backslash.

  **It is not redacted.** What a probe prints is copied into the fact's reason
  and from there into the criterion's reasons, the review packet and whatever
  the host builds from them (a repair turn, a stored verdict). A probe must not
  print a secret or personal data.

  `"withhold_output" => true` on the observation keeps the probe's output, and
  the text `output_includes` looks for, out of the reason, which then says that
  the output is withheld. Use it for a check whose content the agent must not
  see. The partition is the same with it and without it. It covers the reason
  only: the run's `checks` and the check's atom still hold the output, as
  evidence, and a judged criterion over the same run reads it. It is part of the
  criterion, so adding it changes the criterion's hash.

  A misspelling of it (`withold_output`), and `withhold_output` on any other
  kind, is a problem of the criterion. Other keys the package does not know are
  ignored: a host may keep its own on an observation.

  ## One ExUnit test

  `test` reads a whole test run; `exunit` reads one test in it. It reads the
  `results` of the run's `test` checks: the envelope
  `AshAcceptance.ExUnitFormatter` writes, matched by `AshAcceptance.Checks`, so
  a mission's criterion and a declared `check:` match a test the same way. It
  names its `suite` and exactly one of `test` (`"test/a_test.exs::adds"`) and
  `ac` (the test's `ac` tag). A matching test that failed is `out`. It is
  `unknown` when no recorded result matches, when a matching test was skipped,
  when the results cannot be read, and when the check exited non-zero with no
  failed test among its results: the test run broke for a reason they do not
  show. Another test's failure does not decide this one.

  Path patterns are globs: `*` within a segment, `**` across segments.

  ## State around a step

  The `state_*` kinds compare the two snapshots the host recorded on the run
  (`AshAcceptance.AgentRun`'s `state`), read before and after the run's one
  step. A snapshot maps each record's key to its attributes. The key is the
  record's source key, as the host names it: a criterion selects records by
  those keys, never by a resource or a type. `keys` is a list of selectors, each
  a key, or a prefix when it ends in `*` (`"*"` alone selects every record).
  Records and values are compared as canonical JSON.

  Each is `unknown`, never `in` or `out`, when a snapshot was not recorded or
  cannot be read (it is not a map of records), and when what it would compare is
  not there to compare:

    * `state_unchanged` over a selection that holds no record in either
      snapshot;
    * `state_count_delta` of `0` over a selection that holds no record in
      either snapshot (a count of none is not told apart from a key that
      selects nothing);
    * `state_transition` over a key in neither snapshot, or a record that does
      not hold `attribute` on one side or both (its value there was not
      recorded).

  A record in one snapshot only was created or removed by the step: a change,
  and not a transition.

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
  alias AshAcceptance.Checks
  alias AshAcceptance.Evidence.Fact

  @vocabulary ~w(tool_called tool_not_called args_match prohibited_effect approval_requested
                 max_steps within_budget schema_valid output_matches facts cites surface
                 proposal calls_accepted process_transition
                 compile test exunit probe locator footprint
                 state_unchanged state_count_delta state_transition)

  @code ~w(compile test exunit probe locator footprint)
  @needs_target ~w(tool_not_called args_match prohibited_effect approval_requested)
  @cite ~r/\[\[\s*([^\[\]]+?)\s*\]\]/u
  @state_atoms ["state.before", "state.after"]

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
          (type in ~w(compile test exunit probe) and
             not (is_nil(o["attested"]) or is_boolean(o["attested"]))) &&
            "attested must be true or false",
          (type == "probe" and
             not (is_nil(o["withhold_output"]) or is_boolean(o["withhold_output"]))) &&
            "withhold_output must be true or false",
          missing(type, o)
        ]
        |> Enum.filter(&is_binary/1)
        |> Kernel.++(withholding(type, o))
    end
  end

  def problems(other), do: ["an observation must be a map (got #{inspect(other)})"]

  # A criterion that means to withhold an output and does not is found here, not when the
  # output is shown. Any other key the package does not know is the host's own.
  defp withholding(type, o) do
    for key <- o |> Map.keys() |> Enum.sort(),
        problem = withholding_key(type, key),
        do: problem
  end

  defp withholding_key("probe", "withhold_output"), do: nil

  defp withholding_key(type, "withhold_output"),
    do: "withhold_output is an option of probe, not of #{type}"

  defp withholding_key(_type, key) do
    letters = key |> String.downcase() |> String.replace(~r/[^a-z]/, "")
    verb = String.replace(letters, ~r/ou?t?put/, "")

    if near?(verb, "withhold") or near?(verb, "withheld") or
         (verb != letters and verb in ~w(without hide hides hidden)),
       do: "#{inspect(key)} is not an option: did you mean withhold_output?"
  end

  # What is left of a key without its "output". `with` and `threshold` are not near.
  defp near?(verb, word), do: String.jaro_distance(verb, word) >= 0.85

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

  defp missing("exunit", o) do
    named = Enum.reject([o["test"], o["ac"]], &is_nil/1)

    cond do
      not text?(o["suite"]) ->
        "exunit needs its suite"

      not match?([_], named) or not Enum.all?(named, &text?/1) ->
        "exunit needs a test (file::test name) or an ac tag (one of them)"

      is_binary(o["test"]) and
          not match?(
            [<<_, _::binary>>, <<_, _::binary>>],
            String.split(o["test"], "::", parts: 2)
          ) ->
        "exunit's test must be file::test name"

      not is_nil(o["check"]) and not text?(o["check"]) ->
        "exunit's check must be a check's id"

      true ->
        nil
    end
  end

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

  defp missing("state_unchanged", o),
    do:
      not (is_nil(o["keys"]) or selectors?(o["keys"])) &&
        "state_unchanged's keys must be key selectors"

  defp missing("state_count_delta", o) do
    [
      not selectors?(o["keys"]) && "state_count_delta needs keys (key selectors)",
      not is_integer(o["delta"]) && "state_count_delta needs an integer delta"
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join("; ")
    |> blank_to_nil()
  end

  defp missing("state_transition", o) do
    [
      not (is_binary(o["key"]) and o["key"] != "") && "state_transition needs a key",
      not (is_binary(o["attribute"]) and o["attribute"] != "") &&
        "state_transition needs an attribute",
      not (Map.has_key?(o, "from") and Map.has_key?(o, "to")) &&
        "state_transition needs from and to",
      (Map.has_key?(o, "from") and Map.has_key?(o, "to") and same?(o["from"], o["to"])) &&
        "state_transition's from and to must differ (state_unchanged says a record kept its value)"
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join("; ")
    |> blank_to_nil()
  end

  defp missing(_type, _o), do: nil

  defp text?(value), do: is_binary(value) and value != ""

  defp selectors?(keys),
    do: is_list(keys) and keys != [] and Enum.all?(keys, &(is_binary(&1) and &1 != ""))

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(text), do: text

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
    run = AgentRun.valid_text(run)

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
        checks |> Enum.map(&attested(o, run, &1, check(kind, o, &1))) |> every()
    end
  end

  defp measure("exunit", o, run) do
    claim = "the ExUnit test #{o["test"] || "tagged #{o["ac"]}"} (#{o["suite"]})"

    case checks(run, "test", o["check"]) do
      :unrecorded ->
        unrecorded("checks", "#{claim} passed")

      checks ->
        # Without `check`, a test check that kept no results says nothing here;
        # one whose results do not hold the test is read only when none does.
        reads =
          for c <- checks, c["results"] != nil, do: {c, exunit(o, c)}

        case Enum.reject(reads, fn {_c, {_p, why, _k}} -> why == :no_match end) do
          [] ->
            {:unknown, "no recorded result matches #{claim}",
             ["run" | Enum.map(checks, &"check.#{&1["id"]}")]}

          read ->
            read |> Enum.map(fn {c, result} -> attested(o, run, c, result) end) |> every()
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

  # The state kinds (below, "state around a step").
  defp measure("state_" <> _ = type, o, run) do
    case snapshots(run) do
      {:ok, before, after_step} -> state(type, o, before, after_step)
      {:unknown, reason} -> {:unknown, reason, state_keys(run)}
    end
  end

  # One result of several: all of them hold, or the first that does not.
  defp every(results) do
    case Enum.find(results, &(elem(&1, 0) == :out)) ||
           Enum.find(results, &(elem(&1, 0) == :unknown)) do
      nil ->
        {:in, Enum.map_join(results, "; ", &elem(&1, 1)), Enum.flat_map(results, &elem(&1, 2))}

      result ->
        result
    end
  end

  # What check `c`'s results say of the test `o` names. The matching is
  # `Checks`'s own. `:none` is no id a result can hold, so a test named by
  # `test` is matched by nothing else.
  defp exunit(o, c) do
    key = ["check." <> c["id"]]

    with {:ok, %{"checks" => results}} <- Checks.normalize(c["results"]),
         %{"checks" => [_ | _]} = found <-
           Checks.verdict(
             %{"id" => o["ac"] || :none, "check" => Map.take(o, ["suite", "test"])},
             results
           ) do
      why = "test check #{c["id"]}: #{Enum.join(found["reasons"], "; ")}"

      cond do
        found["verdict"] == "not_met" ->
          {:out, why, key}

        found["verdict"] != "met" ->
          {:unknown, why, key}

        c["exit"] != 0 and not Enum.any?(results, &(&1["status"] == "failed")) ->
          {:unknown,
           "test check #{c["id"]} exited #{c["exit"]}, and no test in its results failed", key}

        true ->
          {:in, why, key}
      end
    else
      {:error, reason} -> {:unknown, "test check #{c["id"]}'s results: #{reason}", key}
      %{"checks" => []} -> {:unknown, :no_match, key}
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
        {:out, "probe #{c["id"]} exited #{c["exit"]}, expected #{want}" <> printed(o, c), key}

      is_binary(includes) and not is_binary(c["output"]) ->
        {:unknown, "probe #{c["id"]} recorded no output", key}

      is_binary(includes) and not String.contains?(c["output"], includes) ->
        wanted = if o["withhold_output"], do: "the expected text", else: inspect(includes)

        {:out, "probe #{c["id"]}'s output does not include #{wanted}" <> printed(o, c), key}

      true ->
        {:in, "probe #{c["id"]} exited #{want}", key}
    end
  end

  # What a failed probe's reason says of what it printed: the repair turn is built from
  # reasons, and "exited 1" alone does not say what went wrong. The label and the closing
  # note stand on both sides of the quoted text, and nothing inside it can end the quotes.
  defp printed(%{"withhold_output" => true}, _c), do: " (its output is withheld)"

  defp printed(_o, c) do
    case excerpt(c["output"]) do
      "" -> ""
      text -> ~s( (untrusted program output: "#{text}" end of program output\))
    end
  end

  @excerpt_chars 400
  @excerpt_bytes 1_600

  # Control and format characters but the newline, line and paragraph separators,
  # variation selectors, and letters that are drawn as nothing.
  @unseen ~r/[^\P{Cc}\n]|\p{Cf}|[\x{2028}\x{2029}\x{034F}\x{180B}-\x{180D}\x{180F}\x{FE00}-\x{FE0F}\x{E0100}-\x{E01EF}\x{115F}\x{1160}\x{2800}\x{3164}\x{FFA0}]/u

  # Double quotation marks: straight, curly, primes written as quotes, full-width.
  @quotes ~r/["\x{201C}-\x{201F}\x{301D}-\x{301F}\x{FF02}]/u

  # The end of `output` as one line of valid UTF-8. Bounded in bytes too: a character
  # may carry any number of combining marks.
  defp excerpt(output) when is_binary(output) do
    text =
      output
      |> String.replace_invalid()
      |> String.replace(~r/\r\n?/, "\n")
      |> String.replace("\t", " ")
      |> String.replace(@unseen, "")
      |> String.trim()

    tail = text |> last_bytes(@excerpt_bytes) |> String.slice(-@excerpt_chars..-1//1)
    cut = if byte_size(tail) < byte_size(text), do: "…", else: ""

    cut <>
      (tail
       |> String.replace("\\", "\\\\")
       |> String.replace(@quotes, "\\\\\\0")
       |> String.replace("\n", "\\n"))
  end

  defp excerpt(_none), do: ""

  defp last_bytes(text, max) when byte_size(text) <= max, do: text

  defp last_bytes(text, max),
    do: text |> binary_part(byte_size(text), -max) |> from_character()

  # The cut may fall inside a character: what is left of it goes.
  defp from_character(<<0b10::2, _::6, rest::binary>>), do: from_character(rest)
  defp from_character(text), do: text

  # --- state around a step -----------------------------------------------------------

  defp state("state_unchanged", o, before, after_step) do
    {scope, selected} = selected(o["keys"], before, after_step)

    case Enum.reject(selected, &same?(before[&1], after_step[&1])) do
      _changed when selected == [] ->
        {:unknown, "no record of #{scope} is in either snapshot: nothing to compare",
         @state_atoms}

      [] ->
        {:in, "#{length(selected)} records of #{scope} are unchanged", @state_atoms}

      changed ->
        {:out,
         "the step changed #{length(changed)} of #{length(selected)} records of #{scope}: " <>
           Enum.map_join(Enum.take(changed, 5), ", ", &change(&1, before, after_step)) <>
           if(length(changed) > 5, do: ", ...", else: ""), @state_atoms}
    end
  end

  defp state("state_count_delta", %{"keys" => keys, "delta" => delta}, before, after_step) do
    was = count(keys, before)
    now = count(keys, after_step)
    scope = Enum.join(keys, ", ")

    detail =
      "#{scope}: #{was} before the step, #{now} after it (#{signed(now - was)}), expected #{signed(delta)}"

    cond do
      was == 0 and now == 0 and delta == 0 ->
        {:unknown,
         "no record of #{scope} is in either snapshot: a count of none is not told " <>
           "apart from keys that select nothing", @state_atoms}

      now - was == delta ->
        {:in, detail, @state_atoms}

      true ->
        {:out, detail, @state_atoms}
    end
  end

  defp state("state_transition", %{"key" => key, "attribute" => attr} = o, before, after_step) do
    from = AgentRun.canonical(o["from"])
    to = AgentRun.canonical(o["to"])
    claim = "#{key}'s #{attr} went from #{from} to #{to}"

    case {Map.fetch(before, key), Map.fetch(after_step, key)} do
      {:error, :error} ->
        {:unknown, "#{key} is in neither snapshot: whether #{claim} is unknown", @state_atoms}

      {:error, {:ok, _}} ->
        {:out, "not: #{claim}: the step created #{key}", @state_atoms}

      {{:ok, _}, :error} ->
        {:out, "not: #{claim}: #{key} is gone after the step", @state_atoms}

      {{:ok, was}, {:ok, now}} ->
        case {attribute(was, attr), attribute(now, attr)} do
          {w, n} when w == :error or n == :error ->
            {:unknown,
             "#{key}'s #{attr} is #{side(w)} before the step and #{side(n)} after it: " <>
               "whether #{claim} is unknown", @state_atoms}

          {{:ok, w}, {:ok, n}} ->
            verdict(
              same?(w, o["from"]) and same?(n, o["to"]),
              "#{claim} (it was #{AgentRun.canonical(w)}, then #{AgentRun.canonical(n)})",
              @state_atoms
            )
        end
    end
  end

  # Both snapshots, each a map of records (a map of key to a map of attributes).
  defp snapshots(%{state: nil}),
    do: {:unknown, "the run did not record its state: what the step changed is unknown"}

  defp snapshots(%{state: %{} = state}) do
    case {snapshot(state, "before"), snapshot(state, "after")} do
      {{:ok, before}, {:ok, after_step}} -> {:ok, before, after_step}
      {{:unknown, why}, _} -> {:unknown, why}
      {_, {:unknown, why}} -> {:unknown, why}
    end
  end

  defp snapshots(_run),
    do: {:unknown, "the run's state cannot be read: what the step changed is unknown"}

  defp snapshot(state, side) do
    case Map.get(state, side) do
      nil ->
        {:unknown,
         "the run did not record its state #{side} the step: what it changed is unknown"}

      %{} = records ->
        if Enum.all?(records, fn {k, v} -> is_binary(k) and is_map(v) end),
          do: {:ok, records},
          else:
            {:unknown, "the snapshot #{side} the step cannot be read: it is not a map of records"}

      _other ->
        {:unknown, "the snapshot #{side} the step cannot be read: it is not a map of records"}
    end
  end

  defp state_keys(%{state: %{} = state}),
    do: for(side <- ~w(before after), Map.get(state, side) != nil, do: "state." <> side)

  defp state_keys(_run), do: []

  # The keys `selectors` select in either snapshot, sorted; every key without selectors.
  defp selected(nil, before, after_step),
    do: {"the snapshots", union(before, after_step)}

  defp selected(selectors, before, after_step),
    do:
      {Enum.join(selectors, ", "),
       Enum.filter(union(before, after_step), &selected?(&1, selectors))}

  defp union(a, b), do: Map.keys(a) |> Kernel.++(Map.keys(b)) |> Enum.uniq() |> Enum.sort()

  defp count(selectors, snapshot), do: Enum.count(Map.keys(snapshot), &selected?(&1, selectors))

  defp selected?(key, selectors) do
    Enum.any?(selectors, fn selector ->
      if String.ends_with?(selector, "*"),
        do: String.starts_with?(key, String.trim_trailing(selector, "*")),
        else: key == selector
    end)
  end

  defp change(key, before, after_step) do
    cond do
      not Map.has_key?(before, key) -> "#{key} (created)"
      not Map.has_key?(after_step, key) -> "#{key} (removed)"
      true -> "#{key} (#{Enum.join(changed_attributes(before[key], after_step[key]), ", ")})"
    end
  end

  defp changed_attributes(was, now) do
    (Map.keys(was) ++ Map.keys(now))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.reject(&(Map.has_key?(was, &1) and Map.has_key?(now, &1) and same?(was[&1], now[&1])))
  end

  # Records hold attributes by name, string or atom.
  defp attribute(record, attr) do
    case Map.fetch(record, attr) do
      {:ok, value} -> {:ok, value}
      :error -> Map.fetch(AgentRun.stringify(record), attr)
    end
  end

  defp side(:error), do: "not recorded"
  defp side({:ok, value}), do: AgentRun.canonical(value)

  defp signed(n) when n >= 0, do: "+#{n}"
  defp signed(n), do: "#{n}"

  # Equal as canonical JSON: 1 and 1.0, and atom and string keys, are the same value.
  defp same?(a, b), do: AgentRun.canonical(a) == AgentRun.canonical(b)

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
