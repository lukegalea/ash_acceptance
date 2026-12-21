defmodule AshAcceptance.Compile do
  @moduledoc """
  The evidence compiler: from the declared criteria, the declared journeys and
  the recorded runs of one source tree, every criterion's verdict, as one
  read-only `AshAcceptance.Candidate`.

      {:ok, runs} = ... # AshAcceptance.Evidence.Run.from_dir/1 for each run
      AshAcceptance.Compile.run(declared, journeys, runs,
        tree: %{commit: sha, id: tree_sha},
        judge: AshAcceptance.Judge.load!(),
        world: MyApp.Acceptance.EvidenceWorld,
        attestations: %{
          "OFF-1/AC-4" => %{
            "by" => "qa",
            "at" => "2026-12-01T09:00:00Z",
            "version" => 1,
            "wording_hash" => AshAcceptance.Compile.wording_hash(wording)
          },
          "IMP-1/AC-1" => %{
            "by" => "qa",
            "version" => 1,
            "wording_hash" => AshAcceptance.Compile.wording_hash("...")
          }
        },
        prose: [%{"id" => "IMP-1/AC-1", "version" => 1, "wording" => "...", "locales" => ["fr"]}]
      )
      #=> {:ok, %AshAcceptance.Candidate{}} | {:error, %AshAcceptance.Judge.Stop{}} | {:error, message}

  ## The stages

    1. **collect** (`AshAcceptance.Evidence.Collect`): the runs that are
       evidence for the tree, and their atoms.
    2. **facts** (`facts/4`, pure): the plan's candidate steps in each used run,
       each deterministic observation over the step it reads
       (`AshAcceptance.Evidence.Observe`), and the deterministic contradiction
       search: an `untranslated` observation is also evaluated on every other
       evidence step of the criterion's surfaces in its locales, so a run of any
       journey, an acceptance candidate or not, that shows untranslated text
       there contradicts it. Locale, stack and step are decided here; no model
       sees an atom from another locale or step.
    3. **judge** (`AshAcceptance.Cascade`): the judge is readied (identity,
       pinned digests, canary); each `judged` observation is asked once per
       locale over the atoms of the steps its block reads (`from:`: `:figure`,
       `:a11y_text` and `:data_model` are figure, text and record atoms); a
       contradiction search asks, per locale, whether any evidence atom of the
       criterion's persona and surfaces contradicts it; a prose criterion is
       asked per locale over every atom in it, never admitted.
    4. **verdict** (`AshAcceptance.Verdict`) per criterion, and the candidate.

  ## Agent runs

  `agent_runs:` (`AshAcceptance.AgentRun`) are evidence beside the journey
  runs. A run is used only when it has finished and ran the tree being
  compiled; any other is listed in `excluded` with its reasons. Its atoms
  (`AshAcceptance.AgentRun.Atoms`) join the evidence, so a prose criterion is
  judged over them too, and `agent:` criteria
  (`AshAcceptance.AgentRun.Criterion`) are decided by their deterministic facts
  over the runs of their agent (kind `agent` in the candidate).

  A compile needs no journey run: with only prose criteria and `runs: []` it
  makes a prose-only candidate, each criterion `insufficient` until some run
  records evidence for it.

  ## Evidence records

  `evidence_records:` (`AshAcceptance.EvidenceRecord`) are records that are not
  runs: what a host's own records say, observed at a time and valid for a
  window. Every one is used and named in the candidate by its digest; its atom
  joins the evidence, so a prose criterion is judged over it too, and
  `record_criteria:` (`AshAcceptance.EvidenceRecord.Criterion`) are decided by
  their deterministic facts over their source's records (kind
  `evidence_record`). Freshness is decided at `now:` (a `DateTime`, by default
  the time of the compile), which the candidate records as each record's
  `checked_at`: a record that is stale, or not known to be fresh, then is
  evidence of nothing, and its criterion is `insufficient`.

  ## Attested prose

  A prose criterion can be settled by a person instead of by a run: an
  attestation in `attestations:` under its id, bound to its `version` and to
  `wording_hash/1` of its wording, makes it kind `attested` with verdict
  `attested` (`AshAcceptance.Verdict.attested/1`), and it is not judged. An
  attestation that names no attester, no version, no wording hash, or is for
  another version, other wording, or a time that does not read as ISO8601 or
  is after the compile, does not apply: the criterion stays as if there were
  none, and its reasons say why the attestation was set aside. So changing a
  criterion's wording, or bumping its version, needs a new attestation.

  ## Stops

  A judge that is not configured, not ready, or that fails any call stops the
  compile with `{:error, %AshAcceptance.Judge.Stop{}}`, naming the stage and
  the reason. Nothing falls back, and no candidate is built: a compile that
  stopped has no partial candidate to mistake for a complete one.

  ## Deterministic criteria

  A criterion declared `deterministic true` is decided by its deterministic
  facts alone: it has no `judged` observation (refused when its module
  compiles), and the judge does not search the evidence for a contradiction of
  it. Its deterministic contradiction search (`untranslated` on the other
  evidence steps of its surfaces) still runs. When no criterion is asked of the
  judge (every observed one is deterministic, retired, attested, host-check or unreachable,
  and every prose one is attested), the compile neither loads nor readies the
  judge, `judge:` may be `nil`, and the candidate's `versions` name no judge.
  When any criterion is asked of it, the judge is required as above.
  """

  alias AshAcceptance.{
    AgentRun,
    Bands,
    Candidate,
    Cascade,
    Checks,
    EvidenceRecord,
    Info,
    Judge,
    Plan,
    Verdict
  }

  alias AshAcceptance.AgentRun.{Atoms, Criterion}
  alias AshAcceptance.Cascade.Prompts
  alias AshAcceptance.Evidence.{Catalog, Collect, Fact, Observe}
  alias AshAcceptance.Judge.Stop

  @judged_from %{"figure" => :figure, "a11y_text" => :text, "data_model" => :record}
  @contradiction_kinds [:text, :record, :figure]
  @prose_kinds [
    :evidence_record,
    :text,
    :record,
    :figure,
    :catalog,
    :agent,
    :answer,
    :tool_call,
    :effect,
    :check,
    :change
  ]

  @typedoc "The deterministic facts of one criterion (`facts/4`)."
  @type criterion_facts :: %{
          plan: map(),
          facts: [Fact.t()],
          contradiction_facts: [Fact.t()],
          exemptions: [map()],
          coverage: %{missing: [String.t()]},
          reads: [{non_neg_integer(), Collect.Step.t()}],
          settled: [{non_neg_integer(), Collect.Step.t()}]
        }

  # --- the deterministic facts --------------------------------------------------

  @doc """
  The deterministic facts of every declared criterion over `collected`
  (`AshAcceptance.Evidence.Collect.collect/3`), by criterion id. Pure: no
  judge, no network, no clock. `opts`: `world` (an
  `AshAcceptance.Evidence.World`, else every fixture is unknown).
  """
  @spec facts(AshAcceptance.Specs.declared(), map(), Collect.t(), keyword()) :: %{
          String.t() => criterion_facts()
        }
  def facts(declared, journeys, collected, opts \\ []) do
    plan = Plan.plan(declared, journeys)
    catalogs = catalogs(declared)
    by_run = collected.steps |> Enum.group_by(&run_key/1) |> Enum.sort()

    Map.new(plan["criteria"], fn entry ->
      entry_of = declared[entry["id"]]

      env = %{
        criterion: entry_of.ir,
        registry: Info.surface_registry(entry_of.module),
        registries:
          Map.new(Info.apps(entry_of.module), fn {app, r} -> {Atom.to_string(app), r} end),
        default_app: entry_of.module |> Info.default_app() |> app_name(),
        catalog: catalogs[Info.gettext(entry_of.module)],
        catalog_locales: Info.gettext_locales(entry_of.module),
        world: opts[:world]
      }

      {entry["id"], criterion_facts(entry, env, by_run, collected.steps)}
    end)
  end

  @doc "The facts as canonical JSON: the same evidence gives the same bytes."
  @spec facts_json(%{String.t() => criterion_facts()}) :: String.t()
  def facts_json(facts) do
    facts
    |> Map.new(fn {id, f} ->
      {id,
       %{
         "facts" => Enum.map(f.facts, &Fact.to_json/1),
         "contradiction_facts" => Enum.map(f.contradiction_facts, &Fact.to_json/1),
         "coverage" => %{"missing" => f.coverage.missing}
       }
       |> put_exemptions(f.exemptions)}
    end)
    |> AshJourneys.Ir.canonical_json()
  end

  # Only when an observation lists some, so the facts of a criterion without them are unchanged.
  defp put_exemptions(map, []), do: map
  defp put_exemptions(map, exemptions), do: Map.put(map, "exemptions", exemptions)

  defp catalogs(declared) do
    declared
    |> Enum.map(fn {_id, %{module: m}} -> Info.gettext(m) end)
    |> Enum.uniq()
    |> Enum.reject(&is_nil/1)
    |> Map.new(fn backend ->
      case Catalog.load(backend) do
        {:ok, catalog} -> {backend, catalog}
        {:error, _} -> {backend, nil}
      end
    end)
  end

  defp app_name(nil), do: nil
  defp app_name(app), do: Atom.to_string(app)

  defp run_key(step), do: {step.manifest.run_id, step.journey, step.locale, step.attempt}

  defp criterion_facts(%{"status" => status} = entry, env, by_run, all_steps)
       when status in ["reachable", "partial"] do
    ir = env.criterion

    blocks =
      for {_key, steps} <- by_run,
          run_steps = Map.new(steps, &{&1.name, &1}),
          first = hd(steps),
          wanted?(ir["locales"], first.locale) and wanted?(ir["stacks"], first.stack),
          c <- entry["candidates"],
          c["journey"] == first.journey,
          {block, bi} <- Enum.with_index(ir["observe"]),
          {:ok, at} <-
            [Observe.locate(ir, block, first.journey_ir, c["step"], env.default_app)] do
        reads = run_steps[at.reads] || placeholder(first, at.reads)
        performed = [at.act | at.after] ++ at.closing
        facts = Observe.block(env, bi, block, reads, performed, run_steps, at.ends_step)
        settled? = at.ends_step and Observe.performed(performed, run_steps) == :ok
        {bi, reads, Map.has_key?(run_steps, at.reads), facts, settled?}
      end

    facts =
      blocks
      |> Enum.flat_map(&elem(&1, 3))
      |> Enum.uniq_by(& &1.subject)
      |> Enum.sort_by(& &1.subject)

    # Every step a block reads gives the criterion its runs and locales
    # (coverage, the judged locales). Only a step that ends on the block's
    # screen is read as that screen: the judge reads its atoms, and the
    # contradiction search leaves it to the block. A step that goes on is, for
    # the block, any other step of the surface, so the contradiction search
    # reads it too.
    reads = for {bi, s, true, _, _} <- blocks, uniq: true, do: {bi, s}
    settled = for {bi, s, true, _, true} <- blocks, uniq: true, do: {bi, s}
    order = fn {bi, s} -> {bi, run_key(s), s.name} end
    searched = contradiction_search(env, settled, all_steps)

    %{
      plan: entry,
      facts: facts,
      contradiction_facts:
        for(%Fact{partition: :out} = f <- searched, do: %{f | contradiction?: true}),
      exemptions: exemptions(ir, facts ++ searched),
      coverage: %{missing: coverage(ir, blocks)},
      reads: Enum.sort_by(reads, order),
      settled: Enum.sort_by(settled, order)
    }
  end

  defp criterion_facts(entry, _env, _by_run, _all_steps),
    do: %{
      plan: entry,
      facts: [],
      contradiction_facts: [],
      exemptions: [],
      coverage: %{missing: []},
      reads: [],
      settled: []
    }

  defp wanted?([], _value), do: true
  defp wanted?(wanted, value), do: value in wanted

  # A step the block reads that is not evidence in this run: the gate in
  # `Observe.block/7` finds it missing and makes every observation unknown.
  defp placeholder(step, name), do: %{step | name: name, step: nil, ir: nil, atoms: %{}}

  # Every locale and stack the criterion names needs a first-attempt run of a
  # candidate journey; a criterion naming none needs one run at all.
  defp coverage(ir, blocks) do
    seen = for {_bi, s, _evidence?, _facts, _ends_step} <- blocks, do: s

    case {ir["locales"], ir["stacks"], seen} do
      {[], [], []} ->
        ["no first-attempt run of a candidate journey is evidence for this tree"]

      {locales, stacks, _} ->
        for(
          l <- locales,
          not Enum.any?(seen, &(&1.locale == l)),
          do: "no first-attempt run of a candidate journey in locale #{l}"
        ) ++
          for(
            s <- stacks,
            not Enum.any?(seen, &(&1.stack == s)),
            do: "no first-attempt run of a candidate journey on stack #{s}"
          )
    end
  end

  # `settled`: the reads whose step ends on the block's screen.
  defp contradiction_search(env, settled, all_steps) do
    ir = env.criterion
    read_keys = MapSet.new(settled, fn {_bi, s} -> {run_key(s), s.name} end)

    for {block, bi} <- Enum.with_index(ir["observe"]),
        {%{"type" => "untranslated"} = o, oi} <- Enum.with_index(block["observations"]),
        surfaces = for({^bi, s} <- settled, s.surface != nil, uniq: true, do: s.surface),
        s <- all_steps,
        s.surface in surfaces,
        wanted?(ir["locales"], s.locale),
        not MapSet.member?(read_keys, {run_key(s), s.name}),
        f <- [Observe.observation(env, bi, oi, o, s)] do
      f
    end
    |> Enum.uniq_by(& &1.subject)
    |> Enum.sort_by(& &1.subject)
  end

  # What each `untranslated ..., except: [...]` exempted, over every step it was
  # evaluated on against a catalog (the block's own and the contradiction search's):
  # the listed strings that exempted an untranslated string on some step, and those that
  # exempted nothing on any step (stale).
  defp exemptions(ir, facts) do
    for {block, bi} <- Enum.with_index(ir["observe"]),
        {%{"type" => "untranslated", "except" => [_ | _] = listed}, oi} <-
          Enum.with_index(block["observations"]),
        read =
          for(%Fact{block: ^bi, observation: ^oi, exempted: e} when is_list(e) <- facts, do: e),
        read != [] do
      shown = read |> Enum.concat() |> MapSet.new()

      %{
        "block" => bi,
        "observation" => oi,
        "exempted" => Enum.filter(listed, &MapSet.member?(shown, &1)),
        "stale" => Enum.reject(listed, &MapSet.member?(shown, &1))
      }
    end
  end

  # --- the compile ---------------------------------------------------------------

  @doc """
  Compiles a candidate (see the moduledoc). `opts`: `tree` (`%{commit:, id:}`,
  full SHAs; required), `judge` (an `AshAcceptance.Judge`, or its keyword
  configuration; required only when a judged result is needed), `world`,
  `attestations` (criterion id => an attestation: `%{"by" => ...}`,
  `"version"`, `"wording_hash"`, and optional `"at"`), `checks` (a format-1
  `AshAcceptance.Checks` envelope from the host's verification job), `prose`,
  `agent`, `agent_runs`, `record_criteria`, `evidence_records` and `now`.
  A malformed checks envelope refuses the compile; missing or skipped results
  remain `insufficient` rather than passing.

  """
  @spec run(AshAcceptance.Specs.declared(), map(), [AshAcceptance.Evidence.Run.t()], keyword()) ::
          {:ok, Candidate.t()} | {:error, Stop.t()} | {:error, String.t()}
  def run(declared, journeys, runs, opts) do
    tree = Keyword.fetch!(opts, :tree)
    prose = opts[:prose] || []
    agent = opts[:agent] || []
    record_criteria = opts[:record_criteria] || []
    check_results = opts[:checks] || []

    with {:ok, now} <- now(opts[:now]),
         judge_needed? = judge_needed?(declared, journeys, prose, opts[:attestations] || %{}, now),
         {:ok, checks} <- Checks.normalize(check_results),
         {:ok, judge} <- judge(opts[:judge], judge_needed?),
         :ok <- prose_ids(prose, declared),
         :ok <- agent_ids(agent, prose, declared),
         :ok <- record_criterion_ids(record_criteria, agent, prose, declared),
         {:ok, collected} <- Collect.collect(runs, tree, journeys),
         {:ok, agents} <- collect_agent_runs(opts[:agent_runs] || [], tree),
         {:ok, records} <- collect_evidence_records(opts[:evidence_records] || [], now),
         {:ok, judge} <- ready(judge),
         :ok <- band_family(judge) do
      facts = facts(declared, journeys, collected, opts)

      collected = %{
        collected
        | used: collected.used ++ agents.used ++ records.used,
          excluded: collected.excluded ++ agents.excluded,
          atoms: collected.atoms |> Map.merge(agents.atoms) |> Map.merge(records.atoms)
      }

      ctx = %{
        tree: %{"commit" => tree.commit, "id" => tree.id},
        figure: figure_reader(runs),
        never_admit: false,
        now: now
      }

      with {:ok, observed} <- judge_criteria(judge, declared, facts, collected, ctx, opts, checks),
           {:ok, prose} <- judge_prose(judge, prose, collected, ctx, opts[:attestations] || %{}) do
        criteria =
          observed ++
            prose ++
            agent_criteria(agent, agents.runs) ++
            record_criteria(record_criteria, records.records, now)

        versions = versions(judge, opts[:world])

        versions =
          if Enum.any?(declared, fn {_id, entry} -> entry.ir["check"] end),
            do: Map.put(versions, "checks_format", Checks.format()),
            else: versions

        {:ok,
         Candidate.build(%{
           tree: ctx.tree,
           criteria: criteria,
           runs: collected.used,
           excluded: collected.excluded,
           versions: versions,
           atoms: evidence_atoms(criteria, collected)
         })}
      end
    end
  end

  # A compile whose criteria are all decided without a judge neither loads nor
  # readies one, so it makes no call, and its candidate names no judge.
  defp judge(_judge, false), do: {:ok, nil}
  defp judge(%Judge{} = judge, true), do: {:ok, judge}
  defp judge(config, true) when is_list(config), do: Judge.load(config)

  defp judge(nil, true),
    do: {:error, Stop.new(:config, :not_configured, "no judge was given to the compile")}

  # A certified band table admits only the verdicts of the model family it was
  # certified for: checked once the judge's identities are read, before any
  # criterion is asked (nothing is recorded yet).
  defp band_family(nil), do: :ok

  defp band_family(%Judge{} = judge),
    do: Bands.judged_by_family(judge.band_table, judge.identities)

  defp ready(nil), do: {:ok, nil}
  defp ready(%Judge{} = judge), do: Judge.ready(judge)

  # Whether any criterion is asked of the judge: an observed one that is not
  # deterministic (retired, attested, unreachable and host-check criteria are not
  # asked), or a prose one no attestation settles.
  defp judge_needed?(declared, journeys, prose, attestations, now) do
    observed? =
      declared
      |> Plan.plan(journeys)
      |> Map.fetch!("criteria")
      |> Enum.any?(fn entry ->
        entry["status"] not in ["retired", "attested", "check", "unreachable"] and
          declared[entry["id"]].ir["deterministic"] != true
      end)

    observed? or
      Enum.any?(
        prose,
        &(not match?({:ok, _}, prose_attestation(&1, attestations[&1["id"]], now)))
      )
  end

  defp prose_ids(prose, declared) do
    ids = Enum.map(prose, & &1["id"])
    clash = Enum.filter(ids, &Map.has_key?(declared, &1))

    cond do
      Enum.any?(
        prose,
        &(not (is_binary(&1["id"]) and is_integer(&1["version"]) and &1["wording"] != nil))
      ) ->
        {:error, "a prose criterion needs an id, a version and its wording"}

      clash != [] ->
        {:error, "prose criteria #{inspect(clash)} reuse a declared criterion's id"}

      length(Enum.uniq(ids)) != length(ids) ->
        {:error, "two prose criteria share an id"}

      true ->
        :ok
    end
  end

  defp agent_ids(agent, prose, declared) do
    ids = Enum.map(agent, &Criterion.normalize(&1)["id"])
    taken = Map.keys(declared) ++ Enum.map(prose, & &1["id"])
    problems = Enum.flat_map(agent, &Criterion.problems/1)
    clash = Enum.filter(ids, &(&1 in taken))

    cond do
      problems != [] ->
        {:error, "agent-run criteria: " <> Enum.join(problems, "; ")}

      clash != [] ->
        {:error, "agent-run criteria #{inspect(clash)} reuse another criterion's id"}

      length(Enum.uniq(ids)) != length(ids) ->
        {:error, "two agent-run criteria share an id"}

      true ->
        :ok
    end
  end

  defp record_criterion_ids(criteria, agent, prose, declared) do
    ids = Enum.map(criteria, &EvidenceRecord.Criterion.normalize(&1)["id"])

    taken =
      Map.keys(declared) ++
        Enum.map(prose, & &1["id"]) ++ Enum.map(agent, &Criterion.normalize(&1)["id"])

    problems = Enum.flat_map(criteria, &EvidenceRecord.Criterion.problems/1)
    clash = Enum.filter(ids, &(&1 in taken))

    cond do
      problems != [] ->
        {:error, "evidence-record criteria: " <> Enum.join(problems, "; ")}

      clash != [] ->
        {:error, "evidence-record criteria #{inspect(clash)} reuse another criterion's id"}

      length(Enum.uniq(ids)) != length(ids) ->
        {:error, "two evidence-record criteria share an id"}

      true ->
        :ok
    end
  end

  defp now(nil), do: {:ok, DateTime.utc_now()}
  defp now(%DateTime{} = now), do: {:ok, now}
  defp now(other), do: {:error, "now must be a DateTime (got #{inspect(other)})"}

  # Every evidence record is used, each once; whether it is fresh is decided
  # per observation, so a stale one is named in the candidate and evidences nothing.
  defp collect_evidence_records(records, now) do
    keys = for %EvidenceRecord{} = r <- records, do: {r.source, r.id}

    cond do
      length(keys) != length(records) ->
        {:error, "evidence_records must be AshAcceptance.EvidenceRecord structs"}

      length(Enum.uniq(keys)) != length(keys) ->
        {:error,
         "two evidence records share a source and id: #{inspect(keys -- Enum.uniq(keys))}"}

      true ->
        records = Enum.sort_by(records, &{&1.source, &1.id})

        {:ok,
         %{
           records: records,
           used: Enum.map(records, &EvidenceRecord.key(&1, now)),
           atoms: records |> Enum.map(&EvidenceRecord.atom/1) |> Map.new(&{&1.id, &1})
         }}
    end
  end

  defp record_criteria(criteria, records, now) do
    for c <- Enum.sort_by(criteria, &EvidenceRecord.Criterion.normalize(&1)["id"]) do
      c = EvidenceRecord.Criterion.normalize(c)

      %{
        "id" => c["id"],
        "kind" => "evidence_record",
        "version" => c["version"],
        "hash" => EvidenceRecord.Criterion.hash(c),
        "item" => c["item"],
        "risk" => c["risk"],
        "status" => "evidence_record",
        "checked_at" => EvidenceRecord.iso(now),
        "contradiction_facts" => [],
        "judged" => [],
        "contradictions" => []
      }
      |> Map.merge(EvidenceRecord.Criterion.verdict(c, records, now))
    end
  end

  # The agent runs that are evidence for the tree: finished, of this tree, each once.
  defp collect_agent_runs(runs, tree) do
    ids = Enum.map(runs, & &1.id)

    if length(Enum.uniq(ids)) != length(ids) do
      {:error, "two agent runs share an id: #{inspect(ids -- Enum.uniq(ids))}"}
    else
      {used, excluded} =
        runs
        |> Enum.sort_by(& &1.id)
        |> Enum.map(&{&1, agent_run_reasons(&1, tree)})
        |> Enum.split_with(fn {_run, reasons} -> reasons == [] end)

      used = Enum.map(used, &elem(&1, 0))

      {:ok,
       %{
         runs: used,
         used: Enum.map(used, &AgentRun.key/1),
         excluded:
           for({run, reasons} <- excluded, do: Map.put(AgentRun.key(run), "reasons", reasons)),
         atoms:
           used
           |> Enum.flat_map(&Map.values(Atoms.of(&1)))
           |> Map.new(&{&1.id, &1})
       }}
    end
  end

  defp agent_run_reasons(run, tree) do
    [
      not AgentRun.finished?(run) &&
        %{"code" => "unfinished", "message" => "the run has not finished (#{run.status})"},
      run.tree != %{"commit" => tree.commit, "id" => tree.id} &&
        %{
          "code" => "other_tree",
          "message" => "the run is not of the tree being compiled (#{tree.commit})"
        }
    ]
    |> Enum.filter(&is_map/1)
  end

  defp agent_criteria(agent, runs) do
    for c <- Enum.sort_by(agent, &Criterion.normalize(&1)["id"]) do
      c = Criterion.normalize(c)

      %{
        "id" => c["id"],
        "kind" => "agent",
        "version" => c["version"],
        "hash" => Criterion.hash(c),
        "item" => c["item"],
        "risk" => c["risk"],
        "status" => "agent",
        "contradiction_facts" => [],
        "judged" => [],
        "contradictions" => []
      }
      |> Map.merge(Criterion.verdict(c, runs))
    end
  end

  defp figure_reader(runs) do
    by_key =
      Map.new(runs, fn r ->
        m = r.manifest
        {{m.run_id, m.journey, m.locale, m.retries + 1}, r}
      end)

    fn atom ->
      case by_key[{atom.run, atom.journey, atom.locale, atom.attempt}] do
        %{figures: read} when is_function(read, 1) -> read.(atom.figure.file)
        _ -> {:error, :figures_not_at_hand}
      end
    end
  end

  # `world` is the evidence world that placed the criteria's fixtures: another
  # world (or none) can give other facts over the same runs, so a candidate
  # names the one it was compiled with.
  defp versions(judge, world) do
    %{
      "candidate_format" => Candidate.format(),
      "ir_format" => AshAcceptance.Ir.format(),
      "plan_format" => Plan.plan_format(),
      "ash_acceptance" => to_string(Application.spec(:ash_acceptance, :vsn) || "dev"),
      "judge" => judge && Judge.versions(judge),
      "world" => world && inspect(world)
    }
  end

  defp judge_criteria(judge, declared, facts, collected, ctx, opts, checks) do
    attestations = opts[:attestations] || %{}

    facts
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.reduce_while({:ok, []}, fn {id, f}, {:ok, acc} ->
      case criterion(judge, id, declared[id], f, collected, ctx, attestations, checks) do
        {:ok, entry} -> {:cont, {:ok, acc ++ [entry]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp criterion(judge, id, declared, f, collected, ctx, attestations, checks) do
    ir = declared.ir

    base = %{
      "id" => id,
      "kind" => "observed",
      "version" => ir["version"],
      "hash" => declared.hash,
      "item" => ir["item"],
      "risk" => ir["risk"],
      "status" => f.plan["status"],
      "facts" => Enum.map(f.facts, &Fact.to_json/1),
      "contradiction_facts" => Enum.map(f.contradiction_facts, &Fact.to_json/1),
      "judged" => [],
      "contradictions" => []
    }

    base = put_exemptions(base, f.exemptions)

    case f.plan["status"] do
      "retired" ->
        {:ok,
         Map.merge(base, %{
           "kind" => "retired",
           "verdict" => "retired",
           "reasons" => [f.plan["retired_reason"]]
         })}

      "check" ->
        {:ok,
         base
         |> Map.put("kind", "check")
         |> Map.merge(Checks.verdict(ir, checks))
         |> Map.put_new("evidence", %{})}

      "attested" ->
        {:ok,
         base
         |> Map.put("kind", "attested")
         |> Map.merge(declared_attestation(ir, attestations[id], ctx.now))}

      "unreachable" ->
        {:ok, Map.merge(base, Verdict.observed(%{plan: f.plan}))}

      _observed ->
        with {:ok, judged} <- judged(judge, ir, f, ctx),
             {:ok, contradictions} <- judged_contradictions(judge, ir, f, collected, ctx) do
          verdict =
            Verdict.observed(%{
              plan: f.plan,
              ir: ir,
              facts: base["facts"],
              contradiction_facts: base["contradiction_facts"],
              exemptions: base["exemptions"] || [],
              judged: judged,
              contradictions: contradictions,
              coverage: f.coverage
            })

          entry = Map.merge(base, %{"judged" => judged, "contradictions" => contradictions})
          {:ok, entry |> Map.merge(verdict) |> Map.put("evidence", evidence(entry, collected))}
        end
    end
  end

  # Each judged observation, per locale (every step its block reads), over the
  # atoms of the steps that end on its screen: a locale whose steps all go on
  # has none, and its judged result is insufficient.
  defp judged(judge, ir, f, ctx) do
    asks =
      for {block, bi} <- Enum.with_index(ir["observe"]),
          {%{"type" => "judged"} = o, _oi} <- Enum.with_index(block["observations"]),
          locale <-
            f.reads
            |> Enum.filter(&(elem(&1, 0) == bi))
            |> Enum.map(&elem(&1, 1).locale)
            |> Enum.uniq()
            |> Enum.sort() do
        kinds = o |> Map.get("from", ["figure", "a11y_text"]) |> Enum.map(&@judged_from[&1])

        atoms =
          for {^bi, s} <- f.settled,
              s.locale == locale,
              a <- Map.values(s.atoms),
              a.kind in kinds,
              do: a

        {%{
           kind: :judged,
           criterion: ir["id"],
           version: ir["version"],
           observation: o["name"],
           claim: Prompts.claim(ir["wording"], o["question"]),
           locale: locale
         }, Enum.uniq_by(atoms, & &1.id)}
      end

    cascade_all(judge, asks, ctx)
  end

  # A deterministic criterion is decided by its facts: the judge searches for no
  # contradiction of it (the deterministic search, in its facts, still runs).
  defp judged_contradictions(_judge, %{"deterministic" => true}, _f, _collected, _ctx),
    do: {:ok, []}

  defp judged_contradictions(judge, ir, f, collected, ctx),
    do: contradictions(judge, ir, f, collected, ctx)

  # Per locale, the criterion's persona on its surfaces, in every evidence run.
  defp contradictions(judge, ir, f, collected, ctx) do
    surfaces =
      [ir["act"] && ir["act"]["surface"] | for({_bi, s} <- f.settled, do: s.surface)]
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    locales = for({_bi, s} <- f.reads, uniq: true, do: s.locale) |> Enum.sort()

    asks =
      for locale <- locales do
        atoms =
          for {_id, a} <- Enum.sort(collected.atoms),
              a.locale == locale,
              a.role == ir["as"],
              a.surface in surfaces,
              a.kind in @contradiction_kinds,
              do: a

        {%{
           kind: :contradiction,
           criterion: ir["id"],
           version: ir["version"],
           observation: "contradiction",
           claim: Prompts.claim(ir["wording"]),
           locale: locale
         }, atoms}
      end

    cascade_all(judge, asks, ctx)
  end

  defp cascade_all(judge, asks, ctx) do
    Enum.reduce_while(asks, {:ok, []}, fn {query, atoms}, {:ok, acc} ->
      case Cascade.run(judge, query, atoms, ctx) do
        {:ok, result} -> {:cont, {:ok, acc ++ [result]}}
        {:error, %Stop{}} = error -> {:halt, error}
      end
    end)
  end

  @doc """
  The SHA-256 of a prose criterion's wording, as canonical JSON: what an
  attestation of it binds (see the moduledoc).
  """
  @spec wording_hash(term()) :: String.t()
  def wording_hash(wording),
    do: AgentRun.canonical(wording) |> AshAcceptance.Evidence.Atom.sha256()

  defp judge_prose(judge, prose, collected, ctx, attestations) do
    prose
    |> Enum.sort_by(& &1["id"])
    |> Enum.reduce_while({:ok, []}, fn p, {:ok, acc} ->
      case prose_attestation(p, Map.get(attestations, p["id"]), ctx.now) do
        {:ok, attestation} ->
          {:cont, {:ok, acc ++ [attested_prose(p, attestation)]}}

        set_aside ->
          case judged_prose(judge, p, collected, ctx) do
            {:ok, entry} -> {:cont, {:ok, acc ++ [set_aside(entry, set_aside)]}}
            error -> {:halt, error}
          end
      end
    end)
  end

  # An attestation applies to a prose criterion only when it names who attests,
  # and is for the criterion's version and its wording as it stands.
  defp prose_attestation(_p, nil, _now), do: :none

  defp prose_attestation(p, %{} = attestation, now) do
    a = AgentRun.stringify(attestation)

    cond do
      not AshAcceptance.Gate.written?(a["by"]) ->
        {:set_aside, "the recorded attestation names no attester"}

      not is_integer(a["version"]) ->
        {:set_aside, "the recorded attestation names no version"}

      a["version"] != p["version"] ->
        {:set_aside,
         "the recorded attestation is for version #{a["version"]}, not version #{p["version"]}"}

      a["wording_hash"] != wording_hash(p["wording"]) ->
        {:set_aside, "the recorded attestation is for other wording than the criterion's"}

      reason = time_set_aside(a["at"], now) ->
        {:set_aside, reason}

      true ->
        {:ok,
         a
         |> Map.take(["by", "at", "version", "wording_hash"])
         |> Map.reject(fn {_k, v} -> is_nil(v) end)}
    end
  end

  defp prose_attestation(_p, other, _now),
    do: {:set_aside, "the recorded attestation is not a map (#{inspect(other)})"}

  # A declared `attested` criterion's attestation applies only when it names
  # who attests, the criterion's version, its wording's hash, and a time that
  # reads as ISO8601 and is not after the compile. Otherwise it is set aside
  # with the reason and the criterion stays insufficient: an attestation that
  # cannot say who vouched, or vouched for another version or other wording,
  # is no attestation. One that names a time which does not read, or a time
  # after the compile, does not apply either.
  defp declared_attestation(_ir, nil, _now), do: Verdict.attested(nil)

  defp declared_attestation(ir, %{} = attestation, now) do
    a = AgentRun.stringify(attestation)

    cond do
      not AshAcceptance.Gate.written?(a["by"]) ->
        set_aside_attestation("the recorded attestation names no attester")

      not is_integer(a["version"]) ->
        set_aside_attestation("the recorded attestation names no version")

      a["version"] != ir["version"] ->
        set_aside_attestation(
          "the recorded attestation is for version #{a["version"]}, not version #{ir["version"]}"
        )

      not AshAcceptance.Gate.written?(a["wording_hash"]) ->
        set_aside_attestation("the recorded attestation names no wording hash")

      a["wording_hash"] != wording_hash(ir["wording"]) ->
        set_aside_attestation(
          "the recorded attestation is for other wording than the criterion's"
        )

      reason = time_set_aside(a["at"], now) ->
        set_aside_attestation(reason)

      true ->
        a
        |> Verdict.attested()
        |> Map.put(
          "attestation",
          a
          |> Map.take(["by", "at", "version", "wording_hash"])
          |> Map.reject(fn {_k, v} -> is_nil(v) end)
        )
    end
  end

  defp declared_attestation(_ir, other, _now),
    do: set_aside_attestation("the recorded attestation is not a map (#{inspect(other)})")

  # An attestation may name when it was made (`at`). One whose time does not
  # read as ISO8601, or whose time is after the compile, does not apply.
  defp time_set_aside(nil, _now), do: nil

  defp time_set_aside(at, now) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, at, _} ->
        if DateTime.compare(at, now) == :gt,
          do: "the recorded attestation is dated after the compile"

      {:error, _} ->
        "the recorded attestation names a time that does not read as ISO8601"
    end
  end

  defp time_set_aside(_other, _now),
    do: "the recorded attestation names a time that does not read as ISO8601"

  defp set_aside_attestation(reason) do
    Map.update!(Verdict.attested(nil), "reasons", &(&1 ++ [reason <> ", so it does not apply"]))
  end

  defp attested_prose(p, attestation) do
    %{
      "id" => p["id"],
      "kind" => "attested",
      "version" => p["version"],
      "status" => "prose",
      "attestation" => attestation,
      "facts" => [],
      "contradiction_facts" => [],
      "judged" => [],
      "contradictions" => [],
      "evidence" => %{}
    }
    |> Map.merge(Verdict.attested(attestation))
  end

  defp set_aside(entry, :none), do: entry

  defp set_aside(entry, {:set_aside, reason}),
    do: Map.update!(entry, "reasons", &(&1 ++ [reason <> ", so it does not apply"]))

  defp judged_prose(judge, p, collected, ctx) do
    used_locales = collected.used |> Enum.map(& &1["locale"]) |> Enum.uniq() |> Enum.sort()
    locales = if (p["locales"] || []) == [], do: used_locales, else: Enum.sort(p["locales"])

    asks =
      for locale <- locales do
        atoms =
          for {_id, a} <- Enum.sort(collected.atoms),
              a.locale == locale,
              a.kind in @prose_kinds,
              do: a

        {%{
           kind: :prose,
           criterion: p["id"],
           version: p["version"],
           observation: "prose",
           claim: Prompts.claim(p["wording"]),
           locale: locale
         }, atoms}
      end

    with {:ok, results} <- cascade_all(judge, asks, %{ctx | never_admit: true}) do
      entry =
        %{
          "id" => p["id"],
          "kind" => "prose",
          "version" => p["version"],
          "status" => "prose",
          "facts" => [],
          "contradiction_facts" => [],
          "judged" => results,
          "contradictions" => []
        }
        |> Map.merge(Verdict.prose(results))

      {:ok, Map.put(entry, "evidence", evidence(entry, collected))}
    end
  end

  # Every atom some criterion's evidence names and every atom a decision judged, as
  # JSON data: a decision on an atom the candidate did not carry could only be
  # checked for shape against its ledger entry, never for content.
  defp evidence_atoms(criteria, collected) do
    for c <- criteria,
        id <- atom_ids(c),
        atom = collected.atoms[id],
        into: %{},
        do: {id, AshAcceptance.Evidence.Atom.to_json(atom)}
  end

  defp atom_ids(criterion) do
    named = for {id, _digest} <- criterion["evidence"] || %{}, do: id

    decided =
      for result <- (criterion["judged"] || []) ++ (criterion["contradictions"] || []),
          decision <- result["decisions"] || [],
          do: decision["atom"]

    Enum.uniq(named ++ decided)
  end

  # The digest of every atom a criterion's facts read or its judgments shortlisted.
  defp evidence(entry, collected) do
    ids =
      Enum.flat_map(entry["facts"] ++ entry["contradiction_facts"], & &1["atoms"]) ++
        Enum.flat_map(
          entry["judged"] ++ entry["contradictions"],
          &((&1["shortlist"] || []) ++ (&1["cited"] || []))
        )

    ids
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.flat_map(fn id ->
      case collected.atoms[id] do
        nil -> []
        a -> [{id, a.digest}]
      end
    end)
    |> Map.new()
  end
end
