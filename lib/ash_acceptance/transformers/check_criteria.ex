defmodule AshAcceptance.Transformers.CheckCriteria do
  @moduledoc """
  Refuses, when the module compiles, what a spec gets wrong on its own terms. Each
  is a compile error naming the criterion and the fault:

    * an item id that is not well formed (letters, digits, `.`, `_`, `-`, starting
      with a letter), or declared twice;
    * a criterion id that is not `"<item>/AC-<n>"` for an item this module declares,
      or that two criteria share;
    * a criterion with none, or more than one, of `observe`, `check` and `attested`;
    * an `act`, or an `observe after:` entry, that is not an interaction kind
      ash_journeys knows (`AshAcceptance.Vocabulary.interaction_kinds/0`), or an
      `act` naming other than exactly one;
    * an observation naming a fixture its criterion does not name, or a key two of
      its fixtures share;
    * a `deterministic` criterion that does not observe, or that has a `judged`
      observation;
    * a `cell` with other than exactly one of `equals`, `includes`, `matches`; a
      `text` with none of `includes`, `includes_all`, `excludes`; a `request` or
      `served` whose request is not a GraphQL operation (a name and `:query`,
      `:mutation` or `:subscription`) or an HTTP method and a route starting with
      `/`; two `judged` with one name; `across stacks: []`;
    * an `untranslated` observation whose `except:` is not a non-empty list of
      non-empty strings, or lists a string twice.

  It also settles each criterion's and block's app: a criterion naming the
  spec's default app names none, and a block naming its criterion's app names
  none, so the IR records an app only where it differs and a spec about one app
  keeps its hashes. Whether the app is one the spec declares is the verifier's.

  References to the host (roles, fixtures, surfaces, tables, msgids) are the
  verifier's (`AshAcceptance.Verifiers.VerifyVocabulary`).
  """

  use Spark.Dsl.Transformer

  alias AshAcceptance.Dsl.{Criterion, Observation, Observe}
  alias AshAcceptance.Helpers.FixtureRef
  alias AshAcceptance.Vocabulary
  alias Spark.Dsl.Transformer

  @http_methods ~w(GET HEAD POST PUT PATCH DELETE OPTIONS)
  @item_id ~r/\A[A-Za-z][A-Za-z0-9._-]*\z/

  @impl true
  def transform(dsl_state) do
    items = Transformer.get_entities(dsl_state, [:items])
    criteria = Transformer.get_entities(dsl_state, [:criteria])
    item_ids = Enum.map(items, & &1.id)
    kinds = Vocabulary.interaction_kinds()

    errors =
      items(items) ++
        duplicate_ids(criteria) ++
        Enum.flat_map(criteria, &criterion(&1, item_ids, kinds))

    case errors do
      [] ->
        {:ok, settle_apps(dsl_state, criteria)}

      [{entity, path, message} | _] ->
        {:error,
         Spark.Error.DslError.exception(
           module: Transformer.get_persisted(dsl_state, :module),
           path: path,
           message: message,
           location: entity && Spark.Dsl.Entity.anno(entity)
         )}
    end
  end

  defp settle_apps(dsl_state, criteria) do
    default = Transformer.get_persisted(dsl_state, :default_app)

    Enum.reduce(criteria, dsl_state, fn c, dsl ->
      app = if c.app == default, do: nil, else: c.app
      own = app || default

      observe =
        Enum.map(c.observe, fn block ->
          if block.app == own, do: %{block | app: nil}, else: block
        end)

      Transformer.replace_entity(dsl, [:criteria], %{c | app: app, observe: observe}, fn
        %Criterion{name: name} -> name == c.name
        _other -> false
      end)
    end)
  end

  defp items(items) do
    malformed =
      for item <- items, not (item.id =~ @item_id) do
        {item, [:items, :item],
         "item #{inspect(item.id)}: an item id is letters, digits, `.`, `_` and `-`, starting with a letter"}
      end

    duplicated =
      for {id, [_, second | _]} <- Enum.group_by(items, & &1.id) do
        {second, [:items, :item], "item #{inspect(id)} is declared twice"}
      end

    malformed ++ duplicated
  end

  defp duplicate_ids(criteria) do
    for {id, [first, second | _]} <- Enum.group_by(criteria, & &1.id) do
      {second, [:criteria, second.name],
       "criterion #{inspect(second.name)}: id #{inspect(id)} is already #{inspect(first.name)}'s; an id is never reused"}
    end
  end

  defp criterion(%Criterion{} = c, item_ids, kinds) do
    at = fn message ->
      {c, [:criteria, c.name], "criterion #{inspect(c.name)} (#{c.id}): " <> message}
    end

    [
      id(c, item_ids),
      evidenced(c),
      check(c),
      deterministic(c),
      matched(c),
      act(c, kinds),
      across(c)
    ]
    |> Enum.concat()
    |> Enum.map(at)
    |> Kernel.++(Enum.flat_map(c.observe, &observe(c, &1, kinds, at)))
  end

  defp id(%Criterion{id: id}, item_ids) do
    case Regex.run(~r/\A(.+)\/AC-[1-9][0-9]*\z/, id) do
      [_, item] ->
        if item in item_ids,
          do: [],
          else: [
            "its id names item #{inspect(item)}, which this module does not declare (it declares #{inspect(item_ids)})"
          ]

      nil ->
        ["its id must be \"<item>/AC-<n>\", e.g. \"OFF-1/AC-1\""]
    end
  end

  defp evidenced(%Criterion{} = c) do
    modes = Enum.count([c.observe != [], not is_nil(c.check), not is_nil(c.attested)], & &1)

    case modes do
      0 -> ["it has none of `observe`, `check` or `attested`, so nothing could ever evidence it"]
      1 -> []
      _ -> ["it must choose exactly one of `observe`, `check` or `attested`"]
    end
  end

  defp check(%Criterion{check: nil}), do: []

  defp check(%Criterion{check: check}) do
    if is_binary(check[:test]) and String.trim(check[:test]) == "",
      do: ["a host check's `test:` reference cannot be blank"],
      else: []
  end

  defp deterministic(%Criterion{deterministic: true, observe: []}),
    do: ["it is deterministic, so it needs `observe`: its observations are what decide it"]

  defp deterministic(%Criterion{deterministic: true, observe: blocks}) do
    for %{observations: observations} <- blocks,
        %Observation{kind: :judged, name: name} <- observations,
        do:
          "it is deterministic, so it cannot have `judged` #{inspect(name)}: a judged answer is not a deterministic fact"
  end

  defp deterministic(_criterion), do: []

  defp matched(%Criterion{observe: []}), do: []

  defp matched(%Criterion{} = c) do
    for {option, nil} <- [as: c.as, act: c.act],
        do: "it observes, so it needs `#{option}`: the plan matches journey steps by it"
  end

  defp act(%Criterion{act: nil}, _kinds), do: []

  defp act(%Criterion{act: [{kind, _target}]}, kinds) do
    if kind in kinds,
      do: [],
      else: [
        "act #{inspect(kind)} is not an interaction journeys know (they know #{inspect(kinds)})"
      ]
  end

  defp act(%Criterion{act: act}, _kinds),
    do: ["act must name exactly one interaction, got #{inspect(act)}"]

  defp across(%Criterion{across: [stacks: []]}),
    do: ["`across stacks: []` names no stack"]

  defp across(_criterion), do: []

  defp observe(%Criterion{} = c, %Observe{} = block, kinds, at) do
    fixtures = Criterion.all_fixtures(c)

    afters =
      for {kind, _target} <- block.after, kind not in kinds do
        at.(
          "observe after: #{inspect(kind)} is not an interaction journeys know (they know #{inspect(kinds)})"
        )
      end

    judged =
      for {name, [_, _ | _]} <-
            block.observations |> Enum.filter(&(&1.kind == :judged)) |> Enum.group_by(& &1.name) do
        at.("two `judged` observations are named #{inspect(name)}")
      end

    afters ++
      judged ++
      Enum.flat_map(block.observations, fn observation ->
        observation
        |> observation_errors(fixtures)
        |> Enum.map(fn message ->
          {observation, [:criteria, c.name, :observe],
           "criterion #{inspect(c.name)} (#{c.id}): #{observation.kind}: " <> message}
        end)
      end)
  end

  defp observation_errors(%Observation{} = o, fixtures) do
    shape(o) ++ Enum.flat_map(fixture_names(o), &fixture_name(&1, fixtures))
  end

  defp shape(%Observation{kind: :cell} = o) do
    case Enum.reject([:equals, :includes, :matches], &is_nil(Map.get(o, &1))) do
      [_one] -> []
      given -> ["needs exactly one of equals:, includes:, matches: (has #{inspect(given)})"]
    end
  end

  defp shape(%Observation{kind: :text} = o) do
    if Enum.all?([:includes, :includes_all, :excludes], &is_nil(Map.get(o, &1))),
      do: ["needs one of includes:, includes_all:, excludes:"],
      else: []
  end

  defp shape(%Observation{kind: kind, request: request}) when kind in [:request, :served] do
    case request do
      {:graphql, operation, type}
      when is_binary(operation) and operation != "" and
             type in [:query, :mutation, :subscription] ->
        []

      {:http, method, "/" <> _} when is_atom(method) or is_binary(method) ->
        if String.upcase(to_string(method)) in @http_methods,
          do: [],
          else: ["#{inspect(method)} is not an HTTP method"]

      other ->
        [
          "#{inspect(other)} is not {:graphql, operation, :query | :mutation | :subscription} or {:http, method, \"/route\"}"
        ]
    end
  end

  defp shape(%Observation{kind: :acknowledged, within: within})
       when is_integer(within) and within > 0,
       do: []

  defp shape(%Observation{kind: :acknowledged}), do: ["needs a positive within: threshold"]

  defp shape(%Observation{kind: :untranslated, except: nil}), do: []

  defp shape(%Observation{kind: :untranslated, except: except}) do
    cond do
      not (is_list(except) and except != [] and
               Enum.all?(except, &(is_binary(&1) and String.trim(&1) != ""))) ->
        [
          "except: must be a non-empty list of non-empty msgid strings, " <>
            ~s|as in `except: ["Coverage", "Notice"]` (got #{inspect(except)})|
        ]

      length(Enum.uniq(except)) != length(except) ->
        ["except: lists a msgid twice (#{inspect(except -- Enum.uniq(except))})"]

      true ->
        []
    end
  end

  defp shape(_observation), do: []

  # Every fixture an observation names: in `of`, `row`, a record, a text row, or a
  # `fixture(key, attribute)` value.
  defp fixture_names(%Observation{} = o) do
    direct =
      case o.kind do
        :rows -> List.wrap(o.of)
        :cell -> [o.row]
        :record -> [o.fixture]
        :text -> if o.row, do: [elem(o.row, 1)], else: []
        :visible -> [elem(o.visible, 1)]
        _other -> []
      end

    refs =
      for field <- [:equals, :includes, :matches, :includes_all, :excludes],
          %FixtureRef{fixture: name} <- refs(Map.get(o, field)),
          do: name

    direct ++ refs
  end

  defp refs(%FixtureRef{} = ref), do: [ref]
  defp refs(list) when is_list(list), do: Enum.flat_map(list, &refs/1)
  defp refs(_value), do: []

  @doc false
  # The fixture `name` (a key, or `{kind, key}`) names among `fixtures`.
  def resolve_fixture({_kind, _key} = fixture, fixtures),
    do: if(fixture in fixtures, do: {:ok, fixture}, else: :none)

  def resolve_fixture(key, fixtures) do
    case Enum.filter(fixtures, fn {_kind, k} -> k == key end) do
      [fixture] -> {:ok, fixture}
      [] -> :none
      several -> {:ambiguous, several}
    end
  end

  defp fixture_name(name, fixtures) do
    case resolve_fixture(name, fixtures) do
      {:ok, _fixture} ->
        []

      :none ->
        [
          "names fixture #{inspect(name)}, which the criterion does not name (it names [#{Enum.map_join(fixtures, ", ", &inspect/1)}])"
        ]

      {:ambiguous, several} ->
        [
          "fixture #{inspect(name)} is ambiguous ([#{Enum.map_join(several, ", ", &inspect/1)}]); name it as {kind, key}"
        ]
    end
  end
end
