defmodule AshAcceptance.Verifiers.VerifyVocabulary do
  @moduledoc """
  Checks every reference a spec makes to the host, against the same modules the
  host's journeys are declared against. Each error names what is unknown and what
  the host does declare:

    * the `surfaces:`, `personas:` and `world:` options name modules implementing
      `AshJourneys.SurfaceRegistry`, `AshJourneys.Persona` and `AshJourneys.World`,
      and `gettext:`, when given, a Gettext backend;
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
      given).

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
        [:surfaces, :personas, :world, :gettext],
        &{&1, Spark.Dsl.Verifier.get_persisted(dsl_state, &1)}
      )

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
          module = host[option],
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

    implemented ++ gettext
  end

  # Read once per spec, and only when a criterion names a msgid.
  defp msgids(nil, _criteria), do: nil

  defp msgids(backend, criteria) do
    if Enum.any?(criteria, &(msgs(&1) != [])), do: Vocabulary.msgids(backend), else: nil
  end

  defp criterion(%Criterion{} = c, host) do
    at = fn entity, message ->
      {entity, [:criteria, c.name], "criterion #{inspect(c.name)} (#{c.id}): " <> message}
    end

    act_surface = act_surface(c, host.surfaces)

    role(c, host.personas, at) ++
      fixtures(c, host.world, at) ++
      act(c, act_surface, at) ++
      Enum.flat_map(c.observe, &observe(c, &1, act_surface, host, at)) ++
      msgid_errors(c, host, at)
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

  defp observe(%Criterion{}, %Observe{} = block, act_surface, host, at) do
    {surface, after_errors} =
      Enum.reduce(block.after, {act_surface, []}, fn {kind, target}, {surface, errors} ->
        case Vocabulary.target(host.surfaces, kind, target) do
          {:ok, next} ->
            {{:ok, next}, errors}

          {:error, reason} ->
            {surface, errors ++ [at.(block, "observe after: #{kind}: " <> reason)]}
        end
      end)

    after_errors ++
      Enum.flat_map(block.observations, &observation(&1, surface, host.surfaces, at))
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
