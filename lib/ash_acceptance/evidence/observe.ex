defmodule AshAcceptance.Evidence.Observe do
  @moduledoc """
  The deterministic observations (`rows`, `cell`, `text`, `untranslated`,
  `lands_on`, `record`), each evaluated over one evidence step of one run into
  an `AshAcceptance.Evidence.Fact`: `in`, `out` or `unknown`. No model, no
  network, no clock: the same evidence gives the same facts, byte for byte.

  ## Where an observation reads

  An observe block reads the step that leaves the persona on the screen it
  observes: the plan's candidate step (the one performing the criterion's
  `act`), or, for `observe after: [...]`, the step holding the last of those
  interactions, found in order after the act in the same journey. It reads that
  step's snapshot: the surface's A2UI data model and its accessibility text,
  taken once the step's last entry was done, and the step's own expectation
  results.

  The act, and each `after` interaction, must have been performed in that run:
  one recorded as failed makes every observation of the block `out` (a first
  attempt that failed is evidence against the criterion); one not recorded
  makes them `unknown`.

  ## Each kind

    * `rows table:, of:, count:`: the table's records in the data model (the
      table's `records_path` in the surface's manifest), those of the fixture
      `of` when given. As many as `count`: `in`. More: `out`. Fewer: `out` only
      when the data model says the listing is complete (`/query` says no more
      pages and its `totalCount` is the records shown); else `unknown`, because a
      row absent from the snapshot may be on another page.
    * `cell table:, row:, column:, equals/includes/matches:`: the fixture's
      record in the table, its `column` as shown. `equals` compares with the
      shown value, or for a literal with the raw value (`_values`); `includes`
      needs every value in the shown text; `matches` reads a msgid's
      `%{placeholders}` as any text. A record the snapshot does not hold, or a
      column it lacks, is `unknown`, never `out`.
    * `text row: {table, fixture}` or the whole screen: the accessibility text,
      or the block of the one row holding every value the world identifies the
      fixture by (none or two such rows: `unknown`). `includes` and
      `includes_all` need every value given (a list-valued fixture attribute is
      each of its values); `excludes` needs none.
    * `untranslated :none`: no string a reader hears on the step's surface (its
      accessibility text and its figures') is a msgid that would be untranslated
      in the run's locale (`AshAcceptance.Evidence.Catalog.untranslated/2`). In
      the catalog's source locale it holds by definition.
    * `lands_on: surface`: the step's own `expect lands_on:` for that surface:
      passed `in`, failed `out`, not run `unknown`. With no such expectation it
      is `unknown`: a page path is not mapped to a surface here.
    * `record fixture, attrs`: the step's own `expect record:` on a binding of
      that fixture with those attributes, else the fixture's record in the
      surface's data model (`_values` first). Absent: `unknown`.

  A value compared with is resolved per run: `t(msgid)` in the run's locale
  from the spec's catalogs (no translation: `unknown`), `fixture(key, attr)`
  from the host's `AshAcceptance.Evidence.World` (`:unknown`: `unknown`).
  Anything absent, unmeasured or empty in the snapshot is `unknown`.
  """

  alias AshAcceptance.Evidence.{A11y, Catalog, Collect, Fact}
  alias AshJourneys.Manifest.Measurement

  @typedoc "What an evaluation needs beyond the step: the criterion and the host's modules."
  @type env :: %{
          criterion: map(),
          registry: module() | nil,
          catalog: Catalog.t() | nil,
          world: module() | nil
        }

  # --- locating the step a block reads --------------------------------------------

  @doc """
  Where observe block `block` of criterion IR `ir` reads, in journey IR
  `journey` from candidate step `step`: `{:ok, %{act: {step, node}, after:
  [{step, node}], reads: step}}`, or `:error` when the act or an `after`
  interaction is not found in order.
  """
  @spec locate(map(), map(), map(), String.t()) :: {:ok, map()} | :error
  def locate(ir, block, journey, step) do
    nodes =
      for s <- journey["steps"], {node, index} <- Enum.with_index(s["body"]) do
        %{step: s["name"], index: index, node: node}
      end

    with at when at != nil <-
           Enum.find_index(
             nodes,
             &(&1.step == step and AshAcceptance.Plan.performs?(&1.node, ir["act"]))
           ),
         {:ok, afters} <- follow(block["after"] || [], Enum.drop(nodes, at + 1), []) do
      act = Enum.at(nodes, at)

      reads =
        case List.last(afters) do
          nil -> act.step
          {s, _} -> s
        end

      {:ok, %{act: {act.step, act.index}, after: afters, reads: reads}}
    else
      _ -> :error
    end
  end

  defp follow([], _nodes, acc), do: {:ok, Enum.reverse(acc)}
  defp follow(_wanted, [], _acc), do: :error

  defp follow([act | rest] = wanted, [n | nodes], acc) do
    if AshAcceptance.Plan.performs?(n.node, act),
      do: follow(rest, nodes, [{n.step, n.index} | acc]),
      else: follow(wanted, nodes, acc)
  end

  # --- evaluating ------------------------------------------------------------------

  @doc """
  The facts of block `block_index` of a criterion over the evidence steps of
  one run: `reads` is the step it reads (`Collect.Step`), `performed` the
  `{step, node}` interactions that must have been performed, with the run's
  evidence steps by name to check them in.
  """
  @spec block(
          env(),
          non_neg_integer(),
          map(),
          Collect.Step.t(),
          [{String.t(), non_neg_integer()}],
          %{
            String.t() => Collect.Step.t()
          }
        ) :: [Fact.t()]
  def block(env, block_index, block, reads, performed, run_steps) do
    gate = performed(performed, run_steps)

    block["observations"]
    |> Enum.with_index()
    |> Enum.reject(fn {o, _} -> o["type"] == "judged" end)
    |> Enum.map(fn {o, index} ->
      {partition, reason, atoms} =
        case gate do
          :ok -> evaluate(o, reads, env)
          {partition, reason, atoms} -> {partition, reason, atoms}
        end

      fact(env, block_index, index, o, reads, partition, reason, atoms)
    end)
  end

  @doc "One deterministic observation over the evidence step `reads`, contradiction search included."
  @spec observation(
          env(),
          non_neg_integer() | nil,
          non_neg_integer() | nil,
          map(),
          Collect.Step.t()
        ) ::
          Fact.t()
  def observation(env, block_index, index, o, reads) do
    {partition, reason, atoms} = evaluate(o, reads, env)
    fact(env, block_index, index, o, reads, partition, reason, atoms)
  end

  defp fact(env, block_index, index, o, reads, partition, reason, atoms) do
    %Fact{
      subject:
        "#{env.criterion["id"]}##{block_index}.#{index}@#{reads.manifest.run_id}/#{reads.locale}/#{reads.attempt}/#{reads.name}",
      criterion: env.criterion["id"],
      block: block_index,
      observation: index,
      type: o["type"],
      partition: partition,
      reason: reason,
      run: reads.manifest.run_id,
      locale: reads.locale,
      stack: reads.stack,
      journey: reads.journey,
      step: reads.name,
      atoms: atoms |> Enum.reject(&is_nil/1) |> Enum.uniq() |> Enum.sort()
    }
  end

  defp performed(performed, run_steps) do
    Enum.reduce_while(performed, :ok, fn {step, node}, :ok ->
      case run_steps[step] do
        nil ->
          {:halt,
           {:unknown,
            "step #{step} of this run is not evidence, so #{interaction(step, node)} is unproven",
            []}}

        s ->
          case Measurement.presence(s.step.interactions) do
            :measured ->
              case Enum.find(s.step.interactions, &(&1["node"] == node)) do
                %{"status" => "performed"} ->
                  {:cont, :ok}

                %{"status" => "failed"} ->
                  {:halt,
                   {:out, "#{interaction(step, node)} failed on the run's first attempt",
                    [atom_id(s, "interaction.#{node}")]}}

                _ ->
                  {:halt,
                   {:unknown, "#{interaction(step, node)} was not attempted in this run", []}}
              end

            presence ->
              {:halt, {:unknown, "the run's interactions of step #{step} are #{presence}", []}}
          end
      end
    end)
  end

  defp interaction(step, node), do: "the interaction at node #{node} of step #{step}"

  defp atom_id(step, key), do: step.atoms[key] && step.atoms[key].id

  defp evaluate(%{"type" => "rows"} = o, s, env) do
    with {:ok, records, path} <- records(s, env, o["table"]),
         {:ok, _fixture, matched} <- rows_of(records, o["of"], s, env) do
      count = length(matched)
      expected = o["count"]
      atoms = record_atoms(s, path, matched)

      cond do
        expected == nil and count > 0 ->
          {:in, "#{count} row(s) of #{rows_text(o)} are shown", atoms}

        expected == nil ->
          if complete?(s, path),
            do: {:out, "no row of #{rows_text(o)} is shown, and the listing is complete", atoms},
            else:
              {:unknown,
               "no row of #{rows_text(o)} is in the snapshot; it may be on another page", atoms}

        count == expected ->
          {:in, "#{count} row(s) of #{rows_text(o)}, as expected", atoms}

        count > expected ->
          {:out, "#{count} row(s) of #{rows_text(o)}, #{expected} expected", atoms}

        complete?(s, path) ->
          {:out,
           "#{count} row(s) of #{rows_text(o)}, #{expected} expected, and the listing is complete",
           atoms}

        true ->
          {:unknown,
           "#{count} row(s) of #{rows_text(o)} in the snapshot, #{expected} expected; a row absent from the snapshot is unknown, not out",
           atoms}
      end
    end
    |> unknown_or()
  end

  defp evaluate(%{"type" => "cell"} = o, s, env) do
    with {:ok, records, path} <- records(s, env, o["table"]),
         {:ok, fixture} <- fixture(env, o["row"]),
         {:ok, record} <- record_of(records, fixture, s, env),
         atom = record_atom(s, path, record),
         {:ok, shown, raw} <- column(record, o["column"], atom) do
      cond do
        Map.has_key?(o, "equals") ->
          with {:ok, value} <- expected(o["equals"], s, env, [atom]) do
            if shown == text(value) or (literal?(o["equals"]) and raw == text(value)),
              do: {:in, "#{o["column"]} shows #{inspect(shown)}", [atom]},
              else:
                {:out, "#{o["column"]} shows #{inspect(shown)}, not #{inspect(text(value))}",
                 [atom]}
          end

        Map.has_key?(o, "includes") ->
          with {:ok, values} <- expected_list(o["includes"], s, env, [atom]) do
            missing = Enum.reject(values, &A11y.contains?(shown, &1))

            if missing == [],
              do: {:in, "#{o["column"]} shows #{inspect(shown)}", [atom]},
              else:
                {:out, "#{o["column"]} shows #{inspect(shown)}, without #{inspect(missing)}",
                 [atom]}
          end

        Map.has_key?(o, "matches") ->
          with {:ok, value} <- expected(o["matches"], s, env, [atom]) do
            if Regex.match?(pattern(text(value)), shown),
              do: {:in, "#{o["column"]} shows #{inspect(shown)}", [atom]},
              else:
                {:out,
                 "#{o["column"]} shows #{inspect(shown)}, which does not match #{inspect(text(value))}",
                 [atom]}
          end

        true ->
          {:unknown, "the cell observation compares with nothing", [atom]}
      end
    end
    |> unknown_or()
  end

  defp evaluate(%{"type" => "text"} = o, s, env) do
    with {:ok, text, atoms} <- text_of(o["row"], s, env) do
      cond do
        Map.has_key?(o, "excludes") ->
          with {:ok, values} <- expected_list(o["excludes"], s, env, atoms) do
            case Enum.filter(values, &A11y.contains?(text, &1)) do
              [] -> {:in, "the text shows none of #{inspect(values)}", atoms}
              found -> {:out, "the text shows #{inspect(found)}", atoms}
            end
          end

        true ->
          wanted =
            (o["includes"] && {"includes", o["includes"]}) || {"includes_all", o["includes_all"]}

          case wanted do
            {_, nil} ->
              {:unknown, "the text observation compares with nothing", atoms}

            {_, value} ->
              with {:ok, values} <- expected_list(value, s, env, atoms) do
                case Enum.reject(values, &A11y.contains?(text, &1)) do
                  [] -> {:in, "the text shows every one of #{inspect(values)}", atoms}
                  missing -> {:out, "the text does not show #{inspect(missing)}", atoms}
                end
              end
          end
      end
    end
    |> unknown_or()
  end

  defp evaluate(%{"type" => "untranslated"}, s, env) do
    with {:ok, catalog} <-
           need(
             env.catalog,
             "the spec names no gettext backend, so untranslated text cannot be found"
           ),
         {:ok, text, atoms} <- screen(s) do
      figure_texts =
        for {"figure." <> _, a} <- s.atoms, a.text != "", do: a

      strings = A11y.strings(Enum.join([text | Enum.map(figure_texts, & &1.text)], "\n"))
      atoms = atoms ++ Enum.map(figure_texts, & &1.id)

      if s.locale == catalog.source do
        {:in, "#{s.locale} is the catalog's source locale: its msgids are its text", atoms}
      else
        untranslated = Catalog.untranslated(catalog, s.locale)

        case Enum.filter(strings, &MapSet.member?(untranslated, &1)) do
          [] -> {:in, "no string shown is untranslated in #{s.locale}", atoms}
          found -> {:out, "untranslated in #{s.locale}: #{inspect(Enum.take(found, 10))}", atoms}
        end
      end
    end
    |> unknown_or()
  end

  defp evaluate(%{"type" => "lands_on", "surface" => surface}, s, _env) do
    nodes =
      for {%{"type" => "expect", "lands_on" => ^surface}, node} <- Enum.with_index(s.ir["body"]),
          do: node

    expectation(
      s,
      nodes,
      "lands on #{surface}",
      "no expectation of step #{s.name} checks that the persona lands on #{surface}"
    )
  end

  defp evaluate(%{"type" => "record", "fixture" => ref} = o, s, env) do
    attributes = o["attributes"] || %{}

    with {:ok, fixture} <- fixture(env, ref) do
      bindings =
        for {name, f} <- (s.journey_ir["world"] || %{})["bind"] || %{}, f == fixture, do: name

      nodes =
        for {%{"type" => "expect", "record" => %{"binding" => b, "attributes" => attrs}}, node} <-
              Enum.with_index(s.ir["body"]),
            b in bindings,
            Enum.all?(attributes, fn {k, v} -> text(attrs[k]) == text(v) end),
            do: node

      if nodes != [] do
        expectation(s, nodes, "record #{inspect(fixture)} has #{inspect(attributes)}", nil)
      else
        record_in_data_model(fixture, attributes, s, env)
      end
    end
    |> unknown_or()
  end

  defp evaluate(%{"type" => type}, _s, _env),
    do: {:unknown, "#{type} is not a deterministic observation", []}

  defp unknown_or({:unknown, reason}), do: {:unknown, reason, []}
  defp unknown_or({:unknown, reason, atoms}), do: {:unknown, reason, atoms}
  defp unknown_or(result), do: result

  defp expectation(s, nodes, what, none) do
    case nodes do
      [] ->
        {:unknown, none, []}

      nodes ->
        case Measurement.presence(s.step.expectations) do
          :measured ->
            results =
              for n <- nodes,
                  e = Enum.find(s.step.expectations, &(&1["node"] == n)),
                  e != nil,
                  do: {n, e["status"]}

            atoms = for {n, _} <- results, do: atom_id(s, "expectation.#{n}")

            cond do
              Enum.any?(results, &(elem(&1, 1) == "failed")) ->
                {:out, "the step's expectation that it #{what} failed", atoms}

              results != [] and Enum.all?(results, &(elem(&1, 1) == "passed")) ->
                {:in, "the step's expectation that it #{what} passed", atoms}

              true ->
                {:unknown, "the step's expectation that it #{what} did not run", atoms}
            end

          presence ->
            {:unknown, "the step's expectations are #{presence}", []}
        end
    end
  end

  defp record_in_data_model(fixture, attributes, s, env) do
    with {:ok, value} <- data_model(s) do
      lists = Collect.records_lists(value)

      found =
        Enum.find_value(lists, fn {path, records} ->
          case record_of(records, fixture, s, env) do
            {:ok, record} -> {path, record}
            _ -> nil
          end
        end)

      case found do
        nil ->
          {:unknown, "no record of #{inspect(fixture)} is in the snapshot", []}

        {path, record} ->
          atom = record_atom(s, path, record)
          raw = Map.merge(Map.drop(record, ["_values"]), record["_values"] || %{})

          missing = for {k, _} <- attributes, not Map.has_key?(raw, k), do: k

          wrong =
            for {k, v} <- attributes,
                Map.has_key?(raw, k),
                text(raw[k]) != text(v),
                do: {k, raw[k]}

          cond do
            wrong != [] -> {:out, "the record shows #{inspect(wrong)}", [atom]}
            missing != [] -> {:unknown, "the snapshot does not show #{inspect(missing)}", [atom]}
            true -> {:in, "the record shows #{inspect(attributes)}", [atom]}
          end
      end
    end
  end

  # --- reading the snapshot ----------------------------------------------------------

  defp data_model(s) do
    case (s.step.snapshot || %{})["data_model"] do
      %{"status" => "measured", "value" => value} = m ->
        if Measurement.presence(m) == :measured,
          do: {:ok, value},
          else: {:unknown, "the step's data model is empty"}

      %{"status" => "unmeasured", "reason" => reason} ->
        {:unknown, "the step's data model is unmeasured (#{reason})"}

      _ ->
        {:unknown, "the step's data model is absent"}
    end
  end

  defp screen(s) do
    case (s.step.snapshot || %{})["a11y"] do
      %{"status" => "measured", "text" => text} = m ->
        if Measurement.presence(m) == :measured,
          do: {:ok, text, [atom_id(s, "a11y")]},
          else: {:unknown, "the step's accessibility text is empty"}

      %{"status" => "unmeasured", "reason" => reason} ->
        {:unknown, "the step's accessibility text is unmeasured (#{reason})"}

      _ ->
        {:unknown, "the step's accessibility text is absent"}
    end
  end

  defp records(s, env, table) do
    with {:ok, value} <- data_model(s),
         {:ok, path} <- records_path(env, s.surface, table) do
      case pointer(value, path) do
        list when is_list(list) -> {:ok, Enum.filter(list, &is_map/1), path}
        _ -> {:unknown, "the data model holds no records at #{path} for table #{table}"}
      end
    end
  end

  defp records_path(%{registry: nil}, _surface, table),
    do: {:unknown, "no surface registry to find table #{table}'s records in"}

  defp records_path(%{registry: registry}, surface, table) do
    with {:ok, surface} <- existing_atom(surface),
         {:ok, %{records_path: path}} <- AshAcceptance.Vocabulary.table(registry, surface, table) do
      {:ok, path}
    else
      _ -> {:unknown, "surface #{surface} declares no table #{table}"}
    end
  end

  defp existing_atom(name) when is_binary(name) do
    {:ok, String.to_existing_atom(name)}
  rescue
    ArgumentError -> :error
  end

  defp existing_atom(_), do: :error

  defp pointer(value, "/" <> path) do
    path
    |> String.split("/")
    |> Enum.reduce_while(value, fn key, acc ->
      case acc do
        %{} -> {:cont, Map.get(acc, key)}
        _ -> {:halt, nil}
      end
    end)
  end

  defp pointer(_value, _path), do: nil

  defp complete?(s, "/records") do
    case data_model(s) do
      {:ok, %{"records" => records, "query" => %{"hasMore" => false, "totalCount" => total}}}
      when is_list(records) and total == length(records) ->
        true

      _ ->
        false
    end
  end

  defp complete?(_s, _path), do: false

  defp rows_of(records, nil, _s, _env), do: {:ok, nil, records}

  defp rows_of(records, ref, s, env) do
    with {:ok, fixture} <- fixture(env, ref),
         {:ok, match} <- row_match(fixture, s, env) do
      {:ok, fixture, Enum.filter(records, &matches?(&1, match))}
    end
  end

  defp rows_text(%{"table" => table, "of" => nil}), do: "table #{table}"

  defp rows_text(%{"table" => table, "of" => of}) when of != nil,
    do: "#{inspect(of)} in table #{table}"

  defp rows_text(%{"table" => table}), do: "table #{table}"

  defp record_of(records, fixture, s, env) do
    with {:ok, match} <- row_match(fixture, s, env) do
      case Enum.filter(records, &matches?(&1, match)) do
        [record] -> {:ok, record}
        [] -> {:unknown, "no record of #{inspect(fixture)} is in the snapshot (unknown, not out)"}
        _many -> {:unknown, "more than one record matches #{inspect(fixture)}"}
      end
    end
  end

  defp matches?(record, match) do
    Enum.all?(match, fn {k, v} ->
      raw = (record["_values"] || %{})[k]
      text(record[k]) == text(v) or (raw != nil and text(raw) == text(v))
    end)
  end

  defp record_atom(s, path, record), do: atom_id(s, "data_model#{path}/#{record["id"]}")
  defp record_atoms(s, path, records), do: Enum.map(records, &record_atom(s, path, &1))

  defp column(record, column, atom) do
    case Map.fetch(record, column) do
      {:ok, shown} when shown != nil ->
        raw = Map.get(record["_values"] || %{}, column, shown)
        {:ok, text(shown), text(raw)}

      _ ->
        {:unknown, "the record does not show column #{column}", [atom]}
    end
  end

  defp text_of(nil, s, _env), do: screen(s)

  defp text_of([_table, ref], s, env) do
    with {:ok, text, atoms} <- screen(s),
         {:ok, fixture} <- fixture(env, ref),
         {:ok, match} <- row_match(fixture, s, env) do
      values = match |> Map.values() |> Enum.map(&text/1)

      case Enum.filter(A11y.rows(text), fn row -> Enum.all?(values, &A11y.contains?(row, &1)) end) do
        [row] ->
          {:ok, row, atoms}

        [] ->
          {:unknown, "no row of the accessibility text shows #{inspect(fixture)}", atoms}

        _ ->
          {:unknown, "more than one row of the accessibility text shows #{inspect(fixture)}",
           atoms}
      end
    end
  end

  # --- fixtures and values -----------------------------------------------------------

  defp fixture(_env, [kind, key]) when is_binary(kind) and is_binary(key), do: {:ok, [kind, key]}

  defp fixture(env, key) when is_binary(key) do
    case Enum.filter(needed(env.criterion), fn [_kind, k] -> k == key end) do
      [fixture] -> {:ok, fixture}
      [] -> {:unknown, "the criterion names no fixture #{key}"}
      _ -> {:unknown, "more than one fixture of the criterion is keyed #{key}"}
    end
  end

  defp fixture(_env, other), do: {:unknown, "#{inspect(other)} is not a fixture"}

  defp needed(ir) do
    blocks = for %{"fixture" => f} <- ir["observe"], f != nil, do: f
    Enum.uniq(ir["given"]["fixtures"] ++ blocks)
  end

  defp context(s),
    do: %{journey: s.journey, locale: s.locale, run_id: s.manifest.run_id, stack: s.stack}

  defp row_match(_fixture, _s, %{world: nil}),
    do: {:unknown, "no world was given to place fixtures in the evidence"}

  defp row_match(fixture, s, %{world: world}) do
    case world.row(fixture, context(s)) do
      {:ok, match} when is_map(match) and map_size(match) > 0 -> {:ok, match}
      _ -> {:unknown, "the world cannot place #{inspect(fixture)} in this run"}
    end
  end

  defp need(nil, reason), do: {:unknown, reason}
  defp need(value, _reason), do: {:ok, value}

  defp literal?(%{"msgid" => _}), do: false
  defp literal?(%{"fixture" => _}), do: false
  defp literal?(_), do: true

  defp expected(%{"msgid" => msgid} = msg, s, env, atoms) do
    case env.catalog && Catalog.translate(env.catalog, s.locale, msg["domain"], msgid) do
      {:ok, text} -> {:ok, text}
      nil -> {:unknown, "the spec names no gettext backend to resolve #{inspect(msgid)}", atoms}
      :unknown -> {:unknown, "#{inspect(msgid)} has no #{s.locale} translation", atoms}
    end
  end

  defp expected(%{"fixture" => ref, "attribute" => attribute} = f, s, env, atoms) do
    with {:ok, fixture} <- fixture(env, ref) do
      case env.world && env.world.attribute(fixture, attribute, f["opts"] || %{}, context(s)) do
        {:ok, value} ->
          {:ok, value}

        _ ->
          {:unknown, "the world cannot give #{inspect(fixture)}'s #{attribute} in this run",
           atoms}
      end
    end
  end

  defp expected(value, _s, _env, _atoms), do: {:ok, value}

  defp expected_list(values, s, env, atoms) do
    values
    |> List.wrap()
    |> Enum.reduce_while({:ok, []}, fn v, {:ok, acc} ->
      case expected(v, s, env, atoms) do
        {:ok, list} when is_list(list) -> {:cont, {:ok, acc ++ Enum.map(list, &text/1)}}
        {:ok, value} -> {:cont, {:ok, acc ++ [text(value)]}}
        other -> {:halt, other}
      end
    end)
  end

  defp pattern(text) do
    parts = Regex.split(~r/%\{[^}]+\}/u, text)
    ~r/^#{Enum.map_join(parts, ".+", &Regex.escape/1)}$/u
  end

  defp text(nil), do: ""
  defp text(v) when is_binary(v), do: String.trim(v)
  defp text(v) when is_atom(v) or is_number(v), do: to_string(v)
  defp text(v), do: Jason.encode!(v)
end
