defmodule AshAcceptance.Evidence.Collect do
  @moduledoc """
  Stage "collect": which recorded runs are evidence for one source tree, and
  the addressed atoms (`AshAcceptance.Evidence.Atom`) of their steps.

  A run is used only when every one of these holds; otherwise it is listed in
  `excluded`, with every reason that applies, and none of its atoms exist:

    * it is evidence (`AshJourneys.RunEvidence.classify/1`): captured, from a
      known clean tree, a first attempt, no flaky step, not errored;
    * it ran the tree being compiled (`tree.commit` and `tree.id` equal);
    * its journey is declared, at the version and declaration hash it ran;
    * every `await` its evidence steps recorded saw its record visible within
      its bound. A runner errors a step whose await timed out or failed, so a
      step recorded as passed or failed with such an await is a run that
      contradicts itself, and none of it is read.

  Of a used run, only `AshJourneys.RunEvidence.evidence_steps/1` are atomised:
  steps that passed or failed on their first attempt. A step that passed on a
  retry makes the whole run not evidence, so nothing it recorded is ever read.

  Two runs with one key (`AshJourneys.RunEvidence.key/1`) are refused: a
  replayed run never stands in for, or doubles, the one recorded.
  """

  alias AshAcceptance.Evidence.{Run}
  alias AshAcceptance.Evidence.Atom, as: EvAtom
  alias AshJourneys.Manifest.Measurement
  alias AshJourneys.RunEvidence

  defmodule Step do
    @moduledoc """
    One evidence step of a used run, with what the compiler reads of it: the
    manifest's step, the IR step it ran, and its atoms by key.
    """
    defstruct [
      :run,
      :manifest,
      :journey,
      :version,
      :locale,
      :stack,
      :attempt,
      :name,
      :app,
      :role,
      :surface,
      :step,
      :ir,
      :journey_ir,
      atoms: %{}
    ]

    @type t :: %__MODULE__{}
  end

  @typedoc "What `collect/3` returns."
  @type t :: %{
          tree: %{commit: String.t(), id: String.t()},
          used: [map()],
          excluded: [map()],
          steps: [Step.t()],
          atoms: %{String.t() => EvAtom.t()}
        }

  @doc """
  Collects `runs` for `tree` (`%{commit:, id:}`, full SHAs) against `journeys`
  (`AshJourneys.Lock.declared/1`). `{:error, message}` when two runs share a
  key or the tree is not two full SHAs.
  """
  @spec collect([Run.t()], %{commit: String.t(), id: String.t()}, map()) ::
          {:ok, t()} | {:error, String.t()}
  def collect(runs, %{commit: commit, id: id} = tree, journeys) do
    cond do
      not (AshJourneys.Manifest.full_sha?(commit) and AshJourneys.Manifest.full_sha?(id)) ->
        {:error, "the tree to compile must name a full commit SHA and a full tree SHA"}

      (dups = duplicates(runs)) != [] ->
        {:error,
         "two runs share a key (run id, journey, locale, attempt): " <>
           Enum.map_join(dups, "; ", &inspect/1)}

      true ->
        {used, excluded} =
          runs
          |> Enum.sort_by(&run_sort/1)
          |> Enum.map(&{&1, reasons(&1, tree, journeys)})
          |> Enum.split_with(fn {_run, reasons} -> reasons == [] end)

        steps =
          Enum.flat_map(used, fn {run, []} -> steps(run, journeys[run.manifest.journey]) end)

        atoms =
          steps
          |> Enum.flat_map(&Map.values(&1.atoms))
          |> Kernel.++(catalog_atoms(used, journeys))

        {:ok,
         %{
           tree: %{commit: commit, id: id},
           used: Enum.map(used, fn {run, _} -> run_json(run) end),
           excluded:
             Enum.map(excluded, fn {run, reasons} ->
               Map.put(run_json(run), "reasons", Enum.map(reasons, &reason_json/1))
             end),
           steps: steps,
           atoms: Map.new(atoms, &{&1.id, &1})
         }}
    end
  end

  defp run_sort(%Run{manifest: m}), do: {m.run_id, m.journey, m.locale, m.retries}

  defp duplicates(runs) do
    runs
    |> Enum.map(&Run.key/1)
    |> Enum.frequencies()
    |> Enum.filter(fn {_key, n} -> n > 1 end)
    |> Enum.map(&elem(&1, 0))
    |> Enum.sort()
  end

  defp run_json(%Run{manifest: m, ref: ref} = run) do
    run
    |> Run.key()
    |> Map.merge(%{"manifest_sha256" => ref, "stack" => m.stack, "version" => m.version})
  end

  defp reason_json({code, message}), do: %{"code" => Atom.to_string(code), "message" => message}

  defp reasons(%Run{manifest: m}, tree, journeys) do
    evidence = RunEvidence.classify(m).reasons

    other_tree =
      case m.tree do
        %{commit: c, id: i} when c == tree.commit and i == tree.id ->
          []

        _other ->
          [{:other_tree, "the run is not of the tree being compiled (#{tree.commit})"}]
      end

    declared =
      case journeys[m.journey] do
        nil ->
          [{:undeclared_journey, "journey #{m.journey} is not declared"}]

        %{ir: ir, hash: hash} ->
          cond do
            ir["version"] != m.version ->
              [
                {:stale_declaration,
                 "the run is of #{m.journey} v#{m.version}; v#{ir["version"]} is declared"}
              ]

            hash != m.declaration_hash ->
              [{:stale_declaration, "the run's declaration hash is not the declared journey's"}]

            true ->
              []
          end
      end

    evidence ++ other_tree ++ declared ++ awaits(m)
  end

  defp awaits(m) do
    evidence = MapSet.new(RunEvidence.evidence_steps(m), & &1.name)

    for step <- m.steps,
        MapSet.member?(evidence, step.name),
        a <- step.awaits || [],
        not visible_within?(a) do
      {:await_not_visible,
       "step #{step.name} recorded its await of #{a["kind"]} #{a["binding"]} as #{await_text(a)}, " <>
         "yet the step is #{step.status}: an await that did not see its record is an errored step"}
    end
  end

  @doc false
  # An await that saw its record within its own bound.
  def visible_within?(%{"status" => "visible", "waited_ms" => waited, "within" => within})
      when is_integer(waited) and is_integer(within),
      do: waited <= within

  def visible_within?(_await), do: false

  @doc false
  def await_text(%{"status" => "visible"} = a), do: "visible after #{a["waited_ms"]} ms"

  def await_text(%{"status" => "timeout"} = a) do
    stalled = if a["stalled_at"], do: ", stalled at #{a["stalled_at"]}", else: ""
    "timed out after #{a["waited_ms"]} ms#{stalled}"
  end

  def await_text(%{"status" => "error"} = a), do: "failed: #{a["reason"] || "no reason given"}"
  def await_text(a), do: "#{inspect(a["status"])}"

  defp steps(%Run{manifest: m} = run, %{ir: journey_ir}) do
    roles = Map.new(journey_ir["personas"], &{&1["name"], &1["role"]})
    irs = Map.new(journey_ir["steps"], &{&1["name"], &1})
    evidence = MapSet.new(RunEvidence.evidence_steps(m), & &1.name)

    for step <- m.steps, MapSet.member?(evidence, step.name), ir = irs[step.name], ir != nil do
      base = %Step{
        run: run,
        manifest: m,
        journey: m.journey,
        version: m.version,
        locale: m.locale,
        stack: m.stack,
        attempt: m.retries + 1,
        name: step.name,
        app: ir["app"],
        role: roles[ir["as"]],
        surface: ir["surface"],
        step: step,
        ir: ir,
        journey_ir: journey_ir
      }

      %{base | atoms: step_atoms(base)}
    end
  end

  defp address(%Step{} = s, key) do
    %{
      run: s.manifest.run_id,
      journey: s.journey,
      version: s.version,
      locale: s.locale,
      attempt: s.attempt,
      stack: s.stack,
      step: s.name,
      app: s.app,
      role: s.role,
      surface: s.surface,
      key: key
    }
  end

  defp step_atoms(%Step{step: step} = s) do
    snapshot = step.snapshot || %{}

    record =
      EvAtom.new(
        address(s, "step"),
        :step,
        "Step #{step.name} of journey #{s.journey} (#{s.locale}), as #{step.actor} " <>
          "(role #{s.role}): #{step.status} on attempt #{step.attempts}.",
        %{"name" => step.name, "actor" => step.actor, "status" => Atom.to_string(step.status)}
      )

    acknowledgement =
      case Map.get(step, :ack_ms) do
        duration_ms when is_integer(duration_ms) and duration_ms >= 0 ->
          EvAtom.new(
            address(s, "acknowledgement"),
            :acknowledgement,
            "The browser showed the step's first acknowledgement in #{duration_ms} ms.",
            %{"duration_ms" => duration_ms}
          )

        _other ->
          nil
      end

    url =
      measured(snapshot["url"], fn m ->
        EvAtom.new(address(s, "url"), :url, "Page: #{m["path"]}", %{"path" => m["path"]})
      end)

    a11y =
      measured(snapshot["a11y"], fn m ->
        EvAtom.new(address(s, "a11y"), :text, m["text"], %{"region" => m["region"]})
      end)

    records =
      case snapshot["data_model"] do
        %{"status" => "measured", "value" => value} -> record_atoms(s, value)
        _other -> []
      end

    interactions =
      for i <- step.interactions || [] do
        EvAtom.new(
          address(s, "interaction.#{i["node"]}"),
          :interaction,
          "Interaction: #{i["type"]} on #{i["surface"]}#{target_text(i)}: #{i["status"]}.",
          i
        )
      end

    expectations =
      for e <- step.expectations || [] do
        EvAtom.new(
          address(s, "expectation.#{e["node"]}"),
          :expectation,
          "Expectation #{e["type"]} (#{describe_node(s.ir, e["node"])}): #{e["status"]}.",
          e
        )
      end

    audit =
      for {a, n} <- Enum.with_index(step.audit || []) do
        EvAtom.new(
          address(s, "audit.#{n}"),
          :audit,
          "Audit: #{a["action"]} on #{a["resource"]} record #{a["record"]}: #{a["status"]}.",
          a
        )
      end

    requests =
      for {r, n} <- Enum.with_index(step.requests || []) do
        EvAtom.new(address(s, "request.#{n}"), :request, request_text(r), r)
      end

    awaits =
      for {a, n} <- Enum.with_index(step.awaits || []) do
        EvAtom.new(
          address(s, "await.#{n}"),
          :await,
          "Await: #{a["kind"]} #{a["binding"]} in app #{a["app"]}: #{await_text(a)} " <>
            "(bound #{a["within"]} ms, #{a["attempts"]} asks).",
          a
        )
      end

    figures =
      for f <- step.figures do
        transcription =
          case Measurement.presence(f.a11y) do
            :measured -> f.a11y["text"]
            _other -> ""
          end

        EvAtom.new(
          address(s, "figure.#{f.name}"),
          :figure,
          transcription,
          %{"name" => f.name, "a11y" => Atom.to_string(Measurement.presence(f.a11y))},
          figure: %{file: f.file, file_sha256: f.file_sha256}
        )
      end

    [
      record,
      acknowledgement,
      url,
      a11y
      | records ++ interactions ++ expectations ++ audit ++ requests ++ awaits ++ figures
    ]
    |> Enum.reject(&is_nil/1)
    |> Map.new(&{&1.key, &1})
  end

  defp request_text(r) do
    what =
      case r do
        %{"operation" => op} when is_binary(op) ->
          "GraphQL #{r["operation_type"] || "operation"} #{op} (#{r["method"]} #{r["route"]})"

        _http ->
          "#{r["method"]} #{r["route"]}"
      end

    status = if r["status"], do: "answered #{r["status"]}", else: "no answer seen"

    server =
      case r["server"] do
        %{"span_id" => span} -> "; server span #{span}"
        _none -> "; no server span recorded"
      end

    "Request to app #{r["app"]}: #{what}, #{status} (seen by #{r["source"]})#{server}."
  end

  defp measured(%{"status" => "measured"} = m, fun) do
    if Measurement.presence(m) == :measured, do: fun.(m)
  end

  defp measured(_other, _fun), do: nil

  # One atom per data-model record of the surface: the fields a person sees
  # (keys not starting with "_"), with its id.
  defp record_atoms(s, value) do
    value
    |> records_lists()
    |> Enum.flat_map(fn {path, records} ->
      for %{"id" => id} = record <- records do
        shown =
          record
          |> Enum.reject(fn {k, _} -> String.starts_with?(k, "_") end)
          |> Enum.sort()

        EvAtom.new(
          address(s, "data_model#{path}/#{id}"),
          :record,
          "Record #{id}: " <> Enum.map_join(shown, ", ", fn {k, v} -> "#{k}: #{text(v)}" end),
          Map.new(shown)
        )
      end
    end)
  end

  @doc false
  # Every list of records (maps with an "id") in a data model, by JSON pointer.
  def records_lists(value, path \\ "")

  def records_lists(%{} = map, path) do
    map
    |> Enum.sort()
    |> Enum.flat_map(fn {key, v} -> records_lists(v, path <> "/" <> to_string(key)) end)
  end

  def records_lists([%{"id" => _} | _] = list, path) do
    if Enum.all?(list, &match?(%{"id" => _}, &1)), do: [{path, list}], else: []
  end

  def records_lists(_value, _path), do: []

  defp text(v) when is_binary(v), do: v
  defp text(v), do: Jason.encode!(v)

  defp target_text(i) do
    target = i["id"] || i["form"] || i["table"]
    if target, do: " #{target}", else: ""
  end

  defp describe_node(ir, node) do
    case Enum.at(ir["body"], node) do
      nil ->
        "node #{node}"

      n ->
        n
        |> Enum.reject(fn {k, v} -> k == "type" or v in [nil, false, [], %{}] end)
        |> Enum.sort()
        |> Enum.map_join(", ", fn {k, v} -> "#{k} #{text(v)}" end)
    end
  end

  # The texts a used run showed (title, narration, ui labels), resolved in its
  # locale: run-level atoms, or of the step their key names.
  defp catalog_atoms(used, journeys) do
    Enum.flat_map(used, fn {%Run{manifest: m}, []} ->
      ir = journeys[m.journey].ir
      names = MapSet.new(ir["steps"], & &1["name"])

      for {key, text} <- Enum.sort(m.texts), is_binary(text), text != "" do
        step = key |> String.split(".") |> hd()
        step = if MapSet.member?(names, step), do: step

        EvAtom.new(
          %{
            run: m.run_id,
            journey: m.journey,
            version: m.version,
            locale: m.locale,
            attempt: m.retries + 1,
            stack: m.stack,
            step: step,
            key: "texts.#{key}"
          },
          :catalog,
          text,
          %{"key" => key}
        )
      end
    end)
  end
end
