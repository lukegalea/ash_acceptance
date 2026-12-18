defmodule AshAcceptance.Plan do
  @moduledoc """
  The static plan: for each criterion, the declared journey steps that can
  evidence it. No browser, no run, no model: it reads the criteria IR
  (`AshAcceptance.Ir`) and the journeys IR (`AshJourneys.Ir`) only, and neither
  names the other. The match is computed from the shared vocabulary.

  A journey step is a **candidate** for a criterion when, in order:

    1. `purpose`: its journey may evidence acceptance (`AshAcceptance.Journeys.eligible?/1`);
    2. `persona`: the step is taken by a persona whose role is the criterion's `as`;
    3. `fixtures`: its journey's world binds every fixture the criterion names
       (`given`, and every observe block's own);
    4. `clock`: a criterion pinned to an instant needs that world clock; one
       given `clock: :relative` needs a world that pins none;
    5. `interaction`: the step performs the criterion's `act` (same kind, surface
       and target), as that persona;
    6. `app`: the step walks the criterion's app (the IRs' `"app"`, absent for
       the default app on both sides);
    7. `after`: each observe block's `after` interactions follow it, in order, in
       the same journey, each in a step walking the block's app and taken as the
       criterion's role (`AshAcceptance.Evidence.Observe.locate/5`). Each
       candidate names, per block, the step it reads and whether that step ends
       on the block's screen (`reads`); where it does not, the block's
       snapshot-reading observations are `unknown` in that run;
    8. `locale` and `stack`: its journey runs in at least one of the criterion's
       locales and stacks (when it names any).

  Each criterion gets a status:

    * `reachable`: candidates cover every locale and stack it names;
    * `partial`: candidates exist, but some locale or stack has none; each
      missing one is listed, never skipped;
    * `unreachable`: no candidate. `missing` names the first dimension where the
      candidates ran out, and what was wanted;
    * `attested`: it has no `observe`, only `attested by:`. It is planned as
      attested, never as covered;
    * `check`: a host test or verification step supplies the evidence;
    * `retired`: it no longer counts.

  `mix ash_acceptance.plan --check` fails on `unreachable` and `partial`: unknown
  is not pass.
  """

  alias AshAcceptance.{Journeys, Specs, Vocabulary}
  alias AshAcceptance.Evidence.Observe

  # 2: candidates name the step each block reads and whether that step ends
  # on the block's screen (`reads`); `after` interactions match only in steps
  # taken as the criterion's role.
  @format 2

  @typedoc "The report: JSON data with string keys."
  @type report :: %{String.t() => term()}

  @statuses ~w(reachable partial unreachable attested check retired)

  @doc "The report format this module writes (`format` in the report, `plan_format` in a candidate's versions)."
  @spec plan_format() :: pos_integer()
  def plan_format, do: @format

  @doc "The plan of `criteria` (`AshAcceptance.Specs.declared/0`) against `journeys` (`AshJourneys.Lock.declared/0`)."
  @spec plan(Specs.declared(), %{String.t() => %{ir: map()}}) :: report()
  def plan(criteria, journeys) do
    all = journeys |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(fn {_id, %{ir: ir}} -> ir end)
    eligible = Enum.filter(all, &Journeys.eligible?/1)

    entries =
      criteria
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map(fn {id, entry} ->
        id
        |> criterion(entry, eligible)
        |> Map.merge(%{"id" => id, "item" => entry.ir["item"], "module" => inspect(entry.module)})
      end)

    %{
      "format" => @format,
      "eligibility" => Journeys.eligibility(),
      "journeys" => %{"declared" => length(all), "eligible" => length(eligible)},
      "criteria" => entries,
      "summary" => Map.new(@statuses, fn s -> {s, Enum.count(entries, &(&1["status"] == s))} end)
    }
  end

  @doc "The criteria a report fails `--check` on: unreachable and partial."
  @spec failing(report()) :: [map()]
  def failing(report),
    do: Enum.filter(report["criteria"], &(&1["status"] in ["unreachable", "partial"]))

  defp criterion(_id, %{retired: reason}, _journeys) when is_binary(reason),
    do: %{"status" => "retired", "candidates" => [], "missing" => [], "retired_reason" => reason}

  defp criterion(_id, %{ir: %{"check" => _}}, _journeys),
    do: %{"status" => "check", "candidates" => [], "missing" => []}

  defp criterion(_id, %{ir: %{"observe" => []}}, _journeys),
    do: %{"status" => "attested", "candidates" => [], "missing" => []}

  defp criterion(_id, %{ir: ir} = entry, journeys) do
    case match(ir, journeys, default_app(entry)) do
      {:missing, dimension} ->
        %{"status" => "unreachable", "candidates" => [], "missing" => [dimension]}

      {:ok, candidates} ->
        spread(ir, candidates)
    end
  end

  # Steps 1-6: the candidates, or the first dimension where they ran out.
  defp match(ir, journeys, default) do
    fixtures = needed_fixtures(ir)

    with {:ok, journeys} <-
           stage(journeys, "purpose", "acceptance", "no declared journey may evidence acceptance"),
         {:ok, journeys} <-
           stage(
             Enum.filter(journeys, &plays?(&1, ir["as"])),
             "persona",
             ir["as"],
             "no eligible journey has a step taken as role #{ir["as"]}"
           ),
         {:ok, journeys} <- fixtures(journeys, fixtures),
         {:ok, journeys} <- clock(journeys, ir["given"]["clock"]),
         {:ok, candidates} <- interaction(journeys, ir),
         {:ok, candidates} <- app(candidates, ir) do
      afters(candidates, ir, default)
    end
  end

  @doc false
  # The spec's default app, as the IR names it: `nil` for a spec about one app.
  def default_app(%{module: module}) when is_atom(module) and module != nil do
    case AshAcceptance.Info.default_app(module) do
      nil -> nil
      app -> Atom.to_string(app)
    end
  end

  def default_app(_entry), do: nil

  defp stage([], dimension, value, detail), do: {:missing, missing(dimension, value, detail)}
  defp stage(journeys, _dimension, _value, _detail), do: {:ok, journeys}

  defp missing(dimension, value, detail),
    do: %{"dimension" => dimension, "value" => value, "detail" => detail}

  defp roles(journey), do: Map.new(journey["personas"], &{&1["name"], &1["role"]})

  defp plays?(journey, role) do
    roles = roles(journey)
    Enum.any?(journey["steps"], &(roles[&1["as"]] == role))
  end

  defp needed_fixtures(ir) do
    blocks = for %{"fixture" => f} <- ir["observe"], f != nil, do: f
    Enum.uniq(ir["given"]["fixtures"] ++ blocks)
  end

  defp bound(journey),
    do: journey |> Map.get("world") |> Kernel.||(%{}) |> Map.get("bind", %{}) |> Map.values()

  defp fixtures(journeys, []), do: {:ok, journeys}

  defp fixtures(journeys, needed) do
    case Enum.filter(journeys, fn j -> needed -- bound(j) == [] end) do
      [] ->
        unbound = Enum.reject(needed, fn f -> Enum.any?(journeys, &(f in bound(&1))) end)
        value = if unbound == [], do: needed, else: unbound

        {:missing,
         missing(
           "fixtures",
           value,
           "no journey taken as that role binds #{Enum.map_join(value, ", ", &fixture_text/1)}#{if unbound == [], do: " together", else: ""}"
         )}

      matched ->
        {:ok, matched}
    end
  end

  defp fixture_text([kind, key]), do: "{#{kind}, #{key}}"

  defp clock(journeys, nil), do: {:ok, journeys}

  defp clock(journeys, wanted) do
    keep =
      Enum.filter(journeys, fn j ->
        pinned = j["world"] && j["world"]["clock"]
        if wanted == "relative", do: pinned == nil, else: pinned == wanted
      end)

    detail =
      if wanted == "relative",
        do:
          "every matching journey's world pins a clock; the criterion needs one relative to the run",
        else: "no matching journey's world pins its clock to #{wanted}"

    stage(keep, "clock", wanted, detail)
  end

  # Every node of a journey with the role of the step it is in, in order.
  defp nodes(journey) do
    roles = roles(journey)

    for step <- journey["steps"], node <- step["body"] do
      %{
        journey: journey,
        step: step["name"],
        role: roles[step["as"]],
        app: step["app"],
        node: node
      }
    end
    |> Enum.with_index()
  end

  defp app(candidates, ir) do
    stage(
      Enum.filter(candidates, fn {at, _index} -> at.app == ir["app"] end),
      "app",
      ir["app"] || "default",
      "every step performing the act walks another app than #{app_text(ir["app"])}"
    )
  end

  defp app_text(nil), do: "the default app"
  defp app_text(app), do: "app #{app}"

  @doc """
  The app an observe block of criterion IR `ir` observes in, as a journey step's
  IR writes it: the block's `"app"`, else the criterion's, with `nil` for the
  spec's default app `default` (whose name a block in it does write, when its
  criterion is about another app).
  """
  @spec block_app(map(), map(), String.t() | nil) :: String.t() | nil
  def block_app(ir, block, default) do
    case block["app"] || ir["app"] do
      ^default -> nil
      app -> app
    end
  end

  defp interaction(journeys, %{"act" => act, "as" => role}) do
    candidates =
      for journey <- journeys,
          {%{role: ^role, node: node} = at, index} <- nodes(journey),
          performs?(node, act),
          do: {at, index}

    stage(
      candidates,
      "interaction",
      act,
      "no step taken as role #{role} performs #{act_text(act)} (in a journey binding its fixtures)"
    )
  end

  @doc """
  Whether journey IR node `node` performs the criterion IR's `act` (same kind,
  surface and target). The evidence compiler finds the act, and each `after`
  interaction, in a run with it.
  """
  @spec performs?(map(), map()) :: boolean()
  def performs?(node, %{"type" => type, "surface" => surface, "target" => target}) do
    node["type"] == type and acts_on(node) == surface and target?(node, type, target)
  end

  # A back in the browser's history acts through the history anchor of the surface
  # it goes back to (`Vocabulary.target/3` checks it there).
  defp acts_on(%{"type" => "back", "to" => to}), do: to
  defp acts_on(node), do: node["surface"]

  defp target?(_node, _type, nil), do: true

  defp target?(node, type, target) do
    case type |> String.to_existing_atom() |> Vocabulary.target_field() do
      :unknown -> Enum.any?(Vocabulary.target_fields(), &(node[&1] == target))
      nil -> true
      fields when is_list(fields) -> Enum.any?(fields, &(node[&1] == target))
      field -> node[field] == target
    end
  end

  defp act_text(%{"type" => type, "surface" => surface, "target" => nil}),
    do: "#{type} #{surface}"

  defp act_text(%{"type" => type, "surface" => surface, "target" => target}),
    do: "#{type} #{target} on #{surface}"

  # Each block located after the candidate as the evidence compiler locates it
  # (`Observe.locate/5`); the candidate keeps where each block reads.
  defp afters(candidates, ir, default) do
    blocks = Enum.with_index(ir["observe"])

    located =
      for {at, index} <- candidates do
        reads =
          for {block, bi} <- blocks do
            {bi, Observe.locate(ir, block, at.journey, at.step, default)}
          end

        {at, index, reads}
      end

    keep =
      for {at, index, reads} <- located,
          Enum.all?(reads, &match?({_, {:ok, _}}, &1)),
          do: {Map.put(at, :reads, for({bi, {:ok, l}} <- reads, do: {bi, l})), index}

    case keep do
      [] ->
        # Some block no candidate locates, or (each located somewhere) none
        # that every block is located after.
        bi =
          Enum.find_value(blocks, fn {_block, bi} ->
            if Enum.all?(located, fn {_, _, reads} ->
                 elem(List.keyfind(reads, bi, 0), 1) == :error
               end),
               do: bi
          end)

        {:missing, after_missing(ir["observe"], bi)}

      keep ->
        {:ok, keep}
    end
  end

  defp after_missing(observe, nil) do
    sequences = for %{"after" => [_ | _] = sequence} <- observe, do: sequence

    missing(
      "after",
      sequences,
      "no candidate step is followed, in its journey, by every block's interactions: " <>
        Enum.map_join(sequences, "; ", fn s -> Enum.map_join(s, ", then ", &act_text/1) end) <>
        " (each is, after a different step)"
    )
  end

  defp after_missing(observe, bi) do
    sequence = Enum.at(observe, bi)["after"]

    missing(
      "after",
      sequence,
      "no candidate step is followed, in its journey, by " <>
        Enum.map_join(sequence, ", then ", &act_text/1) <>
        " in a step taken as the criterion's role"
    )
  end

  # Step 7: locales and stacks, each missing one reported.
  defp spread(ir, candidates) do
    steps =
      candidates
      |> Enum.map(fn {%{journey: journey, step: step} = at, _index} ->
        %{
          "journey" => journey["id"],
          "version" => journey["version"],
          "step" => step,
          "locales" => journey["locales"],
          "stacks" => Journeys.stacks(journey),
          "reads" =>
            for(
              {bi, l} <- at.reads,
              do: %{"block" => bi, "step" => l.reads, "ends_step" => l.ends_step}
            )
        }
      end)
      |> Enum.uniq()

    keep =
      Enum.filter(steps, fn s ->
        overlaps?(ir["locales"], s["locales"]) and overlaps?(ir["stacks"], s["stacks"])
      end)

    # Each locale and stack is looked for among every candidate, so one missing
    # dimension does not hide, or report, the other.
    missing =
      for {dimension, wanted, field} <- [
            {"locale", ir["locales"], "locales"},
            {"stack", ir["stacks"], "stacks"}
          ],
          value <- wanted,
          not Enum.any?(steps, &(value in &1[field])) do
        missing(dimension, value, missing_detail(dimension, value))
      end

    missing =
      if keep == [] and missing == [],
        do: [
          missing(
            "locale and stack",
            %{"locales" => ir["locales"], "stacks" => ir["stacks"]},
            "no candidate journey runs in one of its locales on one of its stacks"
          )
        ],
        else: missing

    status =
      cond do
        keep == [] -> "unreachable"
        missing != [] -> "partial"
        true -> "reachable"
      end

    %{"status" => status, "candidates" => keep, "missing" => missing}
  end

  defp overlaps?([], _have), do: true
  defp overlaps?(wanted, have), do: Enum.any?(wanted, &(&1 in have))

  defp missing_detail("locale", locale), do: "no candidate journey runs in #{locale}"

  defp missing_detail("stack", stack),
    do: "no candidate journey runs on stack #{stack} (journeys declare no stacks yet)"

  @doc "The report as JSON: sorted keys, a final newline."
  @spec encode(report()) :: String.t()
  def encode(report), do: AshAcceptance.Json.encode!(report)

  # Only what differs from "every block reads the candidate step, which ends on
  # it" is written out.
  defp reads_text(candidate, reads) do
    parts =
      for r <- reads,
          r["step"] != candidate or not r["ends_step"],
          do:
            "block #{r["block"]} reads #{r["step"]}" <>
              if(r["ends_step"], do: "", else: " (the step goes on past it)")

    if parts == [], do: "", else: "; " <> Enum.join(parts, ", ")
  end

  @doc "The report as lines for a person."
  @spec format(report()) :: String.t()
  def format(report) do
    s = report["summary"]

    header = [
      "ash_acceptance.plan: #{length(report["criteria"])} criteria; journeys: #{report["eligibility"]} " <>
        "(#{report["journeys"]["eligible"]} of #{report["journeys"]["declared"]})",
      "  #{s["reachable"]} reachable, #{s["partial"]} partial, #{s["unreachable"]} unreachable, " <>
        "#{s["check"]} check, #{s["attested"]} attested, #{s["retired"]} retired"
    ]

    lines =
      Enum.flat_map(report["criteria"], fn c ->
        head = String.pad_trailing(c["status"], 12) <> c["id"]

        candidates =
          for s <- c["candidates"],
              do:
                "              <- #{s["journey"]} v#{s["version"]} step #{s["step"]} (#{Enum.join(s["locales"], ", ")})" <>
                  reads_text(s["step"], s["reads"] || [])

        missing =
          for m <- c["missing"], do: "              missing #{m["dimension"]}: #{m["detail"]}"

        [head | candidates ++ missing]
      end)

    Enum.join(header ++ lines, "\n")
  end
end
