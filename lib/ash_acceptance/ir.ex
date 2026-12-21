defmodule AshAcceptance.Ir do
  @moduledoc """
  The criterion IR: a declared criterion as plain JSON data, and its content hash.

  The plan, the lock, the export and (later) the evidence compiler read the IR, not
  the DSL structs. The hash is computed exactly as `AshJourneys.Ir.hash/1` computes
  a journey's: the SHA-256, as lowercase hex, of the RFC 8785 (JCS) canonical JSON
  (`AshJourneys.Ir.canonical_json/1`). Canonical JSON sorts every object's keys, so
  the order options are written in does not matter. Observe blocks, the
  observations in each, and fixture, locale and stack lists are sorted too: they
  are sets, so reordering them does not change the hash. Anything a criterion
  claims does: its wording, its stated evidence limitation, who, given, act,
  locales, stacks, what it observes, host checks, procedure, whether it is
  deterministic and who attests it.

  Left out, so changing them needs no new version: the criterion's name in its
  module, the module, its item's title and source, source locations, and
  `retired` (the lock records retirement).

  ## Shape (format 1)

      %{
        "format" => 1,
        "id" => "OFF-1/AC-1",
        "version" => 1,
        "item" => "OFF-1",
        "risk" => "high",
        "wording" => %{"given" => "…", "when" => "…", "then" => "…"},
        "as" => "tenant_admin",
        "given" => %{"fixtures" => [["member", "dana"]], "clock" => nil},
        "act" => %{"type" => "row_action", "surface" => "users", "target" => "table.deactivate"},
        "locales" => ["en", "fr"],
        "stacks" => [],
        "observe" => [
          %{"after" => [], "fixture" => nil,
            "observations" => [%{"type" => "lands_on", "surface" => "sign_in"}]}
        ],
        "attested" => nil
      }

  A host-verified criterion carries `"check" => %{ "suite" => "unit", "test" => "…" }`;
  its optional `"procedure"` is a list of human reproduction steps, and its
  optional `"not_met"` states what the evidence does not establish. These keys
  are absent otherwise, so existing criterion hashes are unchanged.

  A `deterministic` criterion also has `"deterministic" => true`; the key is
  absent otherwise, so a criterion that does not set it hashes as it always did.

  In a spec about more than one app, a criterion about an app other than the
  spec's default has `"app" => name`, and an observe block observing in an app
  other than its criterion's has `"app" => name`; both are absent otherwise
  (`AshAcceptance.Transformers.CheckCriteria` settles them), so a criterion on
  the default app, and every criterion of a spec about one app, hashes as it
  did before apps existed. A step's `"app"` in the journeys IR follows the same
  rule, and the plan compares the two.

  A `request` or `served` observation's request is written as a journey's
  `expect request:` node is: `%{"protocol" => "graphql", "operation" => name,
  "operation_type" => type}` or `%{"protocol" => "http", "method" => "PATCH",
  "route" => route}`.

  An observation is `%{"type" => kind}` plus the options it was given, each as JSON
  data. A `t(msgid)` value is `%{"msgid" => msgid, "domain" => domain}`, and a
  `fixture(key, attribute)` value is `%{"fixture" => key, "attribute" => …,
  "opts" => %{…}}`. An `untranslated` observation's `"except"` is its sorted list of
  exempted msgid strings. `locales` are the criterion's own, else its item's, sorted;
  an empty list means any locale.
  """

  alias AshAcceptance.Dsl.{Criterion, Item, Observation, Observe}
  alias AshAcceptance.Helpers.{FixtureRef, Msg}

  @format 1

  @typedoc "A criterion's IR: JSON data with string keys."
  @type t :: %{String.t() => term()}

  @doc "The IR format version, bumped on any change to the IR's shape."
  @spec format() :: pos_integer()
  def format, do: @format

  @doc "The IR of `criterion` under `item`."
  @spec build(Criterion.t(), Item.t()) :: t()
  def build(%Criterion{} = c, %Item{} = item) do
    %{
      "format" => @format,
      "id" => c.id,
      "version" => c.version,
      "item" => item.id,
      "risk" => Atom.to_string(c.risk),
      "wording" => Map.new(c.wording, fn {key, text} -> {Atom.to_string(key), text} end),
      "as" => string(c.as),
      "given" => given(c),
      "act" => act(Criterion.act(c)),
      "locales" => locales(c, item),
      "stacks" => stacks(c),
      "observe" => c.observe |> Enum.map(&observe/1) |> sorted(),
      "attested" => attested(c.attested)
    }
    |> put_check(c.check)
    |> put_procedure(c.procedure)
    |> put_not_met(c.not_met)
    |> deterministic(c)
    |> put_app(c.app)
  end

  # Only when set: the transformer leaves a criterion on the default app, and a
  # block in its criterion's app, with no app.
  defp put_app(ir, nil), do: ir
  defp put_app(ir, app), do: Map.put(ir, "app", string(app))
  defp put_check(ir, nil), do: ir

  defp put_check(ir, check) do
    value = %{"suite" => string(check[:suite])}
    value = if check[:test], do: Map.put(value, "test", check[:test]), else: value
    Map.put(ir, "check", value)
  end

  defp put_procedure(ir, steps) when steps in [nil, []], do: ir
  defp put_procedure(ir, steps), do: Map.put(ir, "procedure", steps)

  defp put_not_met(ir, nil), do: ir
  defp put_not_met(ir, text), do: Map.put(ir, "not_met", text)

  # Only when set, so a criterion that does not set it keeps its hash.
  defp deterministic(ir, %Criterion{deterministic: true}), do: Map.put(ir, "deterministic", true)
  defp deterministic(ir, %Criterion{}), do: ir

  @doc "The RFC 8785 canonical JSON of an IR (`AshJourneys.Ir.canonical_json/1`)."
  @spec canonical_json(t()) :: String.t()
  def canonical_json(ir), do: AshJourneys.Ir.canonical_json(ir)

  @doc "The SHA-256 of the IR's canonical JSON, as lowercase hex (`AshJourneys.Ir.hash/1`)."
  @spec hash(t()) :: String.t()
  def hash(ir), do: AshJourneys.Ir.hash(ir)

  defp given(%Criterion{given: given} = c) do
    clock =
      case given && given[:clock] do
        nil -> nil
        :relative -> "relative"
        %DateTime{} = at -> DateTime.to_iso8601(at)
      end

    %{
      "fixtures" => c |> Criterion.fixtures() |> Enum.map(&fixture/1) |> sorted(),
      "clock" => clock
    }
  end

  defp act(nil), do: nil

  defp act({:open, surface}),
    do: %{"type" => "open", "surface" => string(surface), "target" => nil}

  defp act({kind, {surface, target}}),
    do: %{"type" => string(kind), "surface" => string(surface), "target" => target}

  defp locales(%Criterion{locale: nil}, %Item{locales: locales}),
    do: locales |> Enum.map(&string/1) |> Enum.sort() |> Enum.uniq()

  defp locales(%Criterion{locale: locale}, _item),
    do: locale |> List.wrap() |> Enum.map(&string/1) |> Enum.sort() |> Enum.uniq()

  defp stacks(%Criterion{across: nil}), do: []

  defp stacks(%Criterion{across: across}),
    do: across[:stacks] |> Enum.map(&string/1) |> Enum.sort() |> Enum.uniq()

  defp observe(%Observe{} = block) do
    %{
      "after" => Enum.map(block.after, &act/1),
      "fixture" => block.fixture && fixture(block.fixture),
      "observations" => block.observations |> Enum.map(&observation/1) |> sorted()
    }
    |> put_app(block.app)
  end

  defp observation(%Observation{kind: kind} = o) do
    Observation.fields()
    |> Enum.reject(&is_nil(Map.get(o, &1)))
    |> Map.new(fn
      :request -> {"request", request(o.request)}
      # A set of strings: the order they are written in does not change what is exempt.
      :except -> {"except", Enum.sort(o.except)}
      field -> {Atom.to_string(field), value(Map.get(o, field))}
    end)
    |> Map.put("type", Atom.to_string(kind))
  end

  defp request({:graphql, operation, type}),
    do: %{"protocol" => "graphql", "operation" => operation, "operation_type" => string(type)}

  defp request({:http, method, route}),
    do: %{
      "protocol" => "http",
      "method" => method |> to_string() |> String.upcase(),
      "route" => route
    }

  defp attested(nil), do: nil

  defp attested(attested),
    do: %{"by" => string(attested[:by]), "environment" => string(attested[:environment])}

  defp fixture({kind, key}), do: [string(kind), string(key)]

  defp value(%Msg{msgid: msgid, domain: domain}), do: %{"msgid" => msgid, "domain" => domain}

  defp value(%FixtureRef{} = ref),
    do: %{
      "fixture" => value(ref.fixture),
      "attribute" => string(ref.attribute),
      "opts" => value(ref.opts)
    }

  defp value({kind, key}) when is_atom(kind) and (is_atom(key) or is_binary(key)),
    do: [string(kind), string(key)]

  defp value(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> Enum.map(&value/1)
  defp value(%DateTime{} = at), do: DateTime.to_iso8601(at)
  defp value(%Date{} = date), do: Date.to_iso8601(date)
  defp value(%{__struct__: _} = struct), do: AshJourneys.Ir.json(struct)

  defp value(list) when is_list(list) do
    if list != [] and Keyword.keyword?(list),
      do: Map.new(list, fn {key, v} -> {Atom.to_string(key), value(v)} end),
      else: Enum.map(list, &value/1)
  end

  defp value(map) when is_map(map),
    do: Map.new(map, fn {key, v} -> {to_string(key), value(v)} end)

  defp value(other), do: AshJourneys.Ir.json(other)

  # A set's members, in the order of their canonical JSON.
  defp sorted(items), do: Enum.sort_by(items, &AshJourneys.Ir.canonical_json/1)

  defp string(nil), do: nil
  defp string(value) when is_atom(value), do: Atom.to_string(value)
  defp string(value) when is_binary(value), do: value
end
