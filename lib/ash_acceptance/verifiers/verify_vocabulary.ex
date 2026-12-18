defmodule AshAcceptance.Verifiers.VerifyVocabulary do
  @moduledoc """
  Checks every reference a spec makes to the host, against the same modules the
  host's journeys are declared against. Each error names what is unknown and what
  the host does declare:

    * the `surfaces:`, `personas:` and `world:` options name modules implementing
      `AshJourneys.SurfaceRegistry`, `AshJourneys.Persona` and `AshJourneys.World`,
      and `gettext:`, when given, a Gettext backend, and each `gettext_locales:`
      target a locale its catalogs hold that is not its source locale;
    * each `as` is a role the personas module declares (`roles/0`). A personas
      module that declares none cannot have a role checked, so naming one is an
      error;
    * each fixture (`given`, and each observe block's `fixture`) is one the world
      declares (`fixtures/0`), with the same rule;
    * each `act` and `observe after:` target exists: the surface, and the row
      action, form or table on it (`AshAcceptance.Vocabulary.target/3`);
    * each table a `rows`, `cell` or `text row:` names is on the surface the
      observation is made on (its `surface:`, else where the block's interactions
      leave the persona), and each `cell` column is one of the table's columns;
    * each `lands_on` surface exists;
    * each `t(msgid)` is in the gettext backend's catalogs (in its `domain:` when
      given);
    * in a spec about more than one app (`apps:`), each criterion's and observe
      block's `app` is one it declares, and each target, table and surface is
      checked in that app's registry; a spec about one app names no app.

  It runs after the module compiles, so reading the registry and building
  manifests adds no compile-time dependency.
  """

  use Spark.Dsl.Verifier

  alias AshAcceptance.Dsl.{Criterion, Observation, Observe}
  alias AshAcceptance.Helpers.Msg
  alias AshAcceptance.{Info, Vocabulary}

  @hosts [
    surfaces: AshJourneys.SurfaceRegistry,
    personas: AshJourneys.Persona,
    world: AshJourneys.World
  ]

  @impl true
  def verify(dsl_state) do
    module = Spark.Dsl.Verifier.get_persisted(dsl_state, :module)

    host =
      Map.new(
        [:surfaces, :personas, :world, :gettext, :gettext_locales, :apps, :default_app],
        &{&1, Spark.Dsl.Verifier.get_persisted(dsl_state, &1)}
      )
      |> Map.update!(:apps, &(&1 || %{}))

    case hosts(host) do
      [] ->
        criteria = Info.criteria(dsl_state)
        host = Map.put(host, :msgids, msgids(host.gettext, criteria))

        criteria
        |> Enum.flat_map(&criterion(&1, host))
        |> Enum.map(&error(module, &1))
        |> result()

      messages ->
        messages |> Enum.map(&error(module, {nil, [], &1})) |> result()
    end
  end

  defp result([]), do: :ok
  defp result(errors), do: {:error, errors}

  defp error(module, {entity, path, message}) do
    Spark.Error.DslError.exception(
      module: module,
      path: path,
      message: message,
      location: entity && Spark.Dsl.Entity.anno(entity)
    )
  end

  defp hosts(host) do
    implemented =
      for {option, behaviour} <- @hosts,
          module <- modules(host, option),
          not (Code.ensure_loaded?(module) and Spark.implements_behaviour?(module, behaviour)) do
        "#{option}: #{inspect(module)} must be a module implementing #{inspect(behaviour)}"
      end

    gettext =
      case host.gettext do
        nil ->
          []

        backend ->
          if Code.ensure_loaded?(backend) and function_exported?(backend, :__gettext__, 1),
            do: [],
            else: ["gettext: #{inspect(backend)} must be a Gettext backend"]
      end

    implemented ++ gettext ++ gettext_locales(host, gettext)
  end

  # Each `gettext_locales:` target is a locale the backend's catalogs hold, and
  # not its source locale (whose msgids are their own text): a typo would make
  # every observation of the run's locale unknown, the source locale would read
  # untranslated English as French.
  defp gettext_locales(%{gettext_locales: map}, _errors) when map in [nil, %{}], do: []

  defp gettext_locales(%{gettext: nil}, _errors),
    do: ["gettext_locales: names catalog locales, but the spec names no gettext: backend"]

  defp gettext_locales(_host, [_ | _]), do: []

  defp gettext_locales(%{gettext: backend, gettext_locales: map}, []) do
    case AshAcceptance.Evidence.Catalog.load(backend) do
      {:ok, catalog} ->
        for {locale, target} <- Enum.sort(map),
            problem = locale_problem(catalog, target),
            do: "gettext_locales: #{locale}: #{inspect(target)} #{problem}"

      {:error, reason} ->
        ["gettext_locales: #{inspect(backend)}'s catalogs cannot be read: #{reason}"]
    end
  end

  defp locale_problem(%{source: target}, target),
    do: "is the source locale, whose msgids are their own text"

  defp locale_problem(catalog, target) do
    if Map.has_key?(catalog.locales, target),
      do: nil,
      else:
        "is not a locale of the catalogs (they hold #{inspect(catalog.locales |> Map.keys() |> Enum.sort())})"
  end

  # Every app's registry is a surfaces module.
  defp modules(host, :surfaces),
    do:
      Enum.uniq(List.wrap(host.surfaces) ++ (host.apps |> Enum.sort() |> Enum.map(&elem(&1, 1))))

  defp modules(host, option), do: List.wrap(host[option])

  # Read once per spec, and only when a criterion names a msgid.
  defp msgids(nil, _criteria), do: nil

  defp msgids(backend, criteria) do
    if Enum.any?(criteria, &(msgs(&1) != [])), do: Vocabulary.msgids(backend), else: nil
  end

  defp criterion(%Criterion{} = c, host) do
    at = fn entity, message ->
      {entity, [:criteria, c.name], "criterion #{inspect(c.name)} (#{c.id}): " <> message}
    end

    case registry(host, c.app) do
      {:ok, registry} ->
        act_surface = act_surface(c, registry)

        role(c, host.personas, at) ++
          fixtures(c, host.world, at) ++
          act(c, act_surface, at) ++
          Enum.flat_map(c.observe, &observe(c, &1, act_surface, host, at)) ++
          msgid_errors(c, host, at)

      {:error, reason} ->
        [at.(c, reason)]
    end
  end

  # The registry an app's targets are checked in: `nil` is the default app (or
  # the one app of a spec that declares none).
  defp registry(host, nil), do: {:ok, host.surfaces}

  defp registry(%{apps: apps}, app) when map_size(apps) == 0,
    do:
      {:error,
       "names app #{inspect(app)}, but the spec is about one app (give `apps:` to name more)"}

  defp registry(%{apps: apps}, app) do
    case Map.fetch(apps, app) do
      {:ok, registry} ->
        {:ok, registry}

      :error ->
        {:error,
         "app #{inspect(app)} is not one the spec declares (it declares #{inspect(apps |> Map.keys() |> Enum.sort())})"}
    end
  end

  defp role(%Criterion{as: nil}, _personas, _at), do: []

  defp role(%Criterion{as: role} = c, personas, at) do
    case Vocabulary.roles(personas) do
      {:ok, roles} ->
        if role in roles,
          do: [],
          else: [
            at.(
              c,
              "persona role #{inspect(role)} is not a role #{inspect(personas)} declares (it declares #{inspect(roles)})"
            )
          ]

      :undeclared ->
        [
          at.(
            c,
            "persona role #{inspect(role)} cannot be checked: #{inspect(personas)} declares no roles (implement AshJourneys.Persona.roles/0)"
          )
        ]
    end
  end

  defp fixtures(%Criterion{} = c, world, at) do
    case Criterion.all_fixtures(c) do
      [] ->
        []

      named ->
        case Vocabulary.fixtures(world) do
          {:ok, declared} ->
            for fixture <- named, fixture not in declared do
              at.(
                c,
                "fixture #{inspect(fixture)} is not one #{inspect(world)} declares (it declares #{tuples(declared)})"
              )
            end

          :undeclared ->
            [
              at.(
                c,
                "fixtures #{tuples(named)} cannot be checked: #{inspect(world)} declares no fixtures (implement AshJourneys.World.fixtures/0)"
              )
            ]
        end
    end
  end

  defp tuples(fixtures), do: "[" <> Enum.map_join(fixtures, ", ", &inspect/1) <> "]"

  defp act_surface(%Criterion{} = c, registry) do
    case Criterion.act(c) do
      nil -> {:error, nil}
      {kind, target} -> Vocabulary.target(registry, kind, target)
    end
  end

  defp act(%Criterion{} = c, {:error, reason}, at) when is_binary(reason),
    do: [at.(c, "act #{inspect(c.act)}: " <> reason)]

  defp act(_criterion, _surface, _at), do: []

  defp observe(%Criterion{} = c, %Observe{app: nil} = block, act_surface, host, at),
    do: observe_in(block, act_surface, elem(registry(host, c.app), 1), at)

  defp observe(%Criterion{}, %Observe{app: app, after: []} = block, _act_surface, _host, at),
    do: [
      at.(
        block,
        "observe app: #{inspect(app)} names no `after:` interactions in that app, so the screen it observes is the act's, in another app"
      )
    ]

  defp observe(%Criterion{}, %Observe{app: app} = block, _act_surface, host, at) do
    case registry(host, app) do
      # Another app: the act's surface is not where its observations are made.
      {:ok, registry} -> observe_in(block, {:error, nil}, registry, at)
      {:error, reason} -> [at.(block, "observe: " <> reason)]
    end
  end

  defp observe_in(%Observe{} = block, act_surface, registry, at) do
    {surface, after_errors} =
      Enum.reduce(block.after, {act_surface, []}, fn {kind, target}, {surface, errors} ->
        case Vocabulary.target(registry, kind, target) do
          {:ok, next} ->
            {{:ok, next}, errors}

          {:error, reason} ->
            {surface, errors ++ [at.(block, "observe after: #{kind}: " <> reason)]}
        end
      end)

    after_errors ++
      Enum.flat_map(block.observations, &observation(&1, surface, registry, at))
  end

  defp observation(%Observation{kind: :lands_on, surface: surface} = o, _on, registry, at) do
    case Vocabulary.surface(registry, surface) do
      {:ok, _} -> []
      {:error, reason} -> [at.(o, "lands_on: " <> reason)]
    end
  end

  defp observation(%Observation{kind: kind} = o, on, registry, at)
       when kind in [:rows, :cell, :text] do
    table = if kind == :text, do: o.row && elem(o.row, 0), else: o.table

    case {table, surface_of(o, on)} do
      {nil, _} ->
        []

      {_table, {:error, nil}} ->
        []

      {_table, {:error, reason}} ->
        [at.(o, "#{kind}: #{reason}")]

      {table, {:ok, surface}} ->
        case Vocabulary.table(registry, surface, table) do
          {:ok, manifest_table} -> column(o, manifest_table, at)
          {:error, reason} -> [at.(o, "#{kind}: " <> reason)]
        end
    end
  end

  defp observation(_observation, _on, _registry, _at), do: []

  defp surface_of(%Observation{surface: nil}, on), do: on
  defp surface_of(%Observation{surface: surface}, _on), do: {:ok, surface}

  defp column(%Observation{kind: :cell, column: name} = o, table, at) do
    case Vocabulary.column(table, name) do
      {:ok, _} -> []
      {:error, reason} -> [at.(o, "cell: " <> reason)]
    end
  end

  defp column(_observation, _table, _at), do: []

  defp msgid_errors(%Criterion{} = c, host, at) do
    case {msgs(c), host.gettext, host.msgids} do
      {[], _, _} ->
        []

      {[%Msg{msgid: msgid} | _], nil, _} ->
        [at.(c, "names msgid #{inspect(msgid)}, but the spec names no gettext: backend")]

      {_msgs, backend, {:error, reason}} ->
        [at.(c, "its msgids cannot be checked against #{inspect(backend)}: #{reason}")]

      {msgs, backend, {:ok, catalogs}} ->
        for %Msg{msgid: msgid, domain: domain} <- msgs, not known?(catalogs, msgid, domain) do
          where = if domain, do: "domain #{inspect(domain)} of ", else: ""
          at.(c, "msgid #{inspect(msgid)} is not in #{where}#{inspect(backend)}'s catalogs")
        end
    end
  end

  defp known?(catalogs, msgid, nil), do: Enum.any?(catalogs, fn {_d, ids} -> msgid in ids end)
  defp known?(catalogs, msgid, domain), do: msgid in Map.get(catalogs, domain, MapSet.new())

  @doc false
  # Every msgid a criterion's observations compare with.
  def msgs(%Criterion{observe: observe}) do
    for %Observe{observations: observations} <- observe,
        o <- observations,
        field <- [:equals, :includes, :matches, :includes_all, :excludes],
        msg <- find_msgs(Map.get(o, field)),
        do: msg
  end

  defp find_msgs(%Msg{} = msg), do: [msg]
  defp find_msgs(list) when is_list(list), do: Enum.flat_map(list, &find_msgs/1)
  defp find_msgs(_value), do: []
end
