defmodule AshAcceptance.Vocabulary do
  @moduledoc """
  The shared vocabulary, read from ash_journeys and the host modules a spec names.
  This is the one place this package reads it, so a criterion and a journey can
  only ever be checked against the same words.

    * `interaction_kinds/0`: the interactions a journey step can perform, read
      from `AshJourneys.Dsl` itself (its step body entities, less `figure` and
      `expect`), so a kind ash_journeys adds is known here without a release;
    * `roles/1` and `fixtures/1`: the host's declared persona roles and world
      fixtures (`AshJourneys.Persona.roles/0`, `AshJourneys.World.fixtures/0`),
      or `:undeclared`;
    * `msgids/1`: every msgid of a Gettext backend's catalogs, by domain;
    * `target/3`: whether an interaction's target exists on a surface, read
      through `AshJourneys.SurfaceLookup` exactly as the journey verifiers read it.
  """

  alias AshJourneys.SurfaceLookup

  # Step body entities that check, capture or wait, rather than act.
  @not_interactions [:figure, :expect, :await]

  # How each interaction ash_journeys knows today names its target in the journey
  # IR. A kind that is not here is matched by surface plus any of these fields.
  # `back` steps a wizard form back, or goes back in the browser's history through
  # an anchor, so either field names its target.
  @target_field %{
    open: nil,
    row_action: "id",
    fill: ["form", "anchor"],
    next_step: "form",
    back: ["form", "anchor"],
    submit: "form",
    open_row: "table",
    search: "table",
    primary_action: "anchor",
    reveal: "anchor",
    select_card: "anchor",
    tab: "anchor",
    sort: "anchor",
    page: "anchor",
    click: "anchor",
    select: "anchor"
  }

  # Interactions that act through a DOM anchor: the journeys' anchor provider
  # checks the anchor; here the surface must exist. `fill` names a form on a
  # surface drawn with A2UI, and an anchor on one that is not.
  @dom_kinds [:click, :select]

  @doc "The interaction kinds a journey step can perform."
  @spec interaction_kinds() :: [atom()]
  def interaction_kinds do
    step_entity()
    |> Map.fetch!(:entities)
    |> Keyword.fetch!(:body)
    |> Enum.map(& &1.name)
    |> Kernel.--(@not_interactions)
  end

  @doc """
  The IR field a journey node of interaction `kind` names its target in (`"id"`,
  `"form"`, `"table"`, `"anchor"`), the fields it may name it in (`back`: a wizard
  form, or a history anchor), `nil` for `:open` (its target is the surface), or
  `:unknown` for a kind this package has no shape for yet.
  """
  @spec target_field(atom()) :: String.t() | [String.t()] | nil | :unknown
  def target_field(kind), do: Map.get(@target_field, kind, :unknown)

  @doc "The IR fields an interaction may name its target in, for kinds of unknown shape."
  @spec target_fields() :: [String.t()]
  def target_fields,
    do: @target_field |> Map.values() |> List.flatten() |> Enum.reject(&is_nil/1) |> Enum.uniq()

  defp journey_entity do
    AshJourneys.Dsl.sections()
    |> Enum.find(&(&1.name == :journeys))
    |> Map.fetch!(:entities)
    |> Enum.find(&(&1.name == :journey))
  end

  defp step_entity do
    journey_entity()
    |> Map.fetch!(:entities)
    |> Keyword.fetch!(:steps)
    |> Enum.find(&(&1.name == :step))
  end

  @doc "The roles `personas` declares (`AshJourneys.Persona.roles/0`), or `:undeclared`."
  @spec roles(module()) :: {:ok, [atom()]} | :undeclared
  def roles(personas), do: declared(personas, :roles)

  @doc "The fixtures `world` declares (`AshJourneys.World.fixtures/0`), or `:undeclared`."
  @spec fixtures(module()) :: {:ok, [{atom(), atom() | String.t()}]} | :undeclared
  def fixtures(world), do: declared(world, :fixtures)

  defp declared(module, fun) do
    if Code.ensure_loaded?(module) and function_exported?(module, fun, 0),
      do: {:ok, apply(module, fun, [])},
      else: :undeclared
  end

  @doc """
  Every msgid in the catalogs (`.pot`, and each locale's `.po`) of the Gettext
  `backend`, by domain. The catalogs are read from the backend's `priv` directory,
  relative to the project being compiled, else in its application's directory.
  """
  @spec msgids(module()) :: {:ok, %{String.t() => MapSet.t(String.t())}} | {:error, String.t()}
  def msgids(backend) do
    with true <- Code.ensure_loaded?(backend) and function_exported?(backend, :__gettext__, 1),
         {:ok, dir} <- priv_dir(backend) do
      files =
        Path.wildcard(Path.join(dir, "*.pot")) ++
          Path.wildcard(Path.join(dir, "*/LC_MESSAGES/*.po"))

      {:ok,
       files
       |> Enum.map(&{Path.basename(Path.rootname(&1)), catalog_msgids(&1)})
       |> Enum.reduce(%{}, fn {domain, ids}, acc ->
         Map.update(acc, domain, ids, &MapSet.union(&1, ids))
       end)}
    else
      false -> {:error, "#{inspect(backend)} is not a Gettext backend"}
      {:error, _} = error -> error
    end
  end

  @doc "The directory a Gettext `backend`'s catalogs are read from (see `msgids/1`)."
  @spec catalog_dir(module()) :: {:ok, Path.t()} | {:error, String.t()}
  def catalog_dir(backend) do
    if Code.ensure_loaded?(backend) and function_exported?(backend, :__gettext__, 1),
      do: priv_dir(backend),
      else: {:error, "#{inspect(backend)} is not a Gettext backend"}
  end

  # The backend's `priv` is relative to its project: the working directory, the
  # Mix project being built (a task may run elsewhere), or its application's
  # directory, as a release ships it.
  defp priv_dir(backend) do
    priv = backend.__gettext__(:priv)

    [Path.expand(priv), project_dir(priv), app_dir(backend.__gettext__(:otp_app), priv)]
    |> Enum.find(&(&1 && File.dir?(&1)))
    |> case do
      nil -> {:error, "#{inspect(backend)}'s catalogs (#{priv}) are not found"}
      dir -> {:ok, dir}
    end
  end

  defp project_dir(priv) do
    if Code.ensure_loaded?(Mix.Project) and Mix.Project.get() do
      Path.join(Path.dirname(Mix.Project.project_file()), priv)
    end
  end

  defp app_dir(app, priv) do
    Application.app_dir(app, priv)
  rescue
    ArgumentError -> nil
  end

  defp catalog_msgids(file) do
    file
    |> Expo.PO.parse_file!()
    |> Map.fetch!(:messages)
    |> Enum.map(&IO.iodata_to_binary(&1.msgid))
    |> MapSet.new()
  end

  @doc """
  Checks that an interaction's target exists: `{:ok, surface}` for the surface the
  persona is on after it, or `{:error, reason}`. `registry` is the host's
  `AshJourneys.SurfaceRegistry`.

    * `open: surface`: the surface exists;
    * `row_action: {surface, id}`: the surface's manifest has the row action;
    * `fill`, `next_step`, `back`, `submit: {surface, form}`: it has the form;
    * `open_row`, `search: {surface, table}`: it has the table;
    * `primary_action`, `reveal`, `select_card`, `tab`, `sort`, `page:
      {surface, anchor}`: it has the anchor, of the kind the step needs
      (`AshJourneys.Dsl.anchored_kinds/0`);
    * `back: {surface, id}`: it has the form, or (in the browser's history, where
      `surface` is the one the persona goes back to) the history anchor;
    * any other kind journeys know, `{surface, id}`: the surface exists (its id is
      checked once this package knows the kind's shape).
  """
  @spec target(module(), atom(), term()) :: {:ok, atom()} | {:error, String.t()}
  def target(registry, :open, surface) when is_atom(surface), do: surface(registry, surface)

  def target(registry, kind, {surface, id}) when is_atom(surface) and is_binary(id) do
    with {:ok, surface} <- surface(registry, surface) do
      case target_field(kind) do
        _field when kind in @dom_kinds -> {:ok, surface}
        _field when kind == :fill -> fill_target(registry, surface, id)
        "id" -> on_manifest(registry, surface, &SurfaceLookup.row_action(&1, id, surface))
        "form" -> on_manifest(registry, surface, &SurfaceLookup.form(&1, id, surface))
        "table" -> on_manifest(registry, surface, &SurfaceLookup.table(&1, id, surface))
        "anchor" -> on_manifest(registry, surface, &anchor(&1, id, kind, surface))
        ["form", "anchor"] -> on_manifest(registry, surface, &form_or_history(&1, id, surface))
        _unknown -> {:ok, surface}
      end
    end
  end

  def target(_registry, :open, other),
    do: {:error, "open: expects a surface id, got #{inspect(other)}"}

  def target(_registry, kind, other),
    do: {:error, "#{kind}: expects {surface, id}, got #{inspect(other)}"}

  @doc "`{:ok, surface}` when the registry has it, else an error naming it."
  @spec surface(module(), atom()) :: {:ok, atom()} | {:error, String.t()}
  def surface(registry, surface) do
    if SurfaceLookup.known?(registry, surface),
      do: {:ok, surface},
      else: {:error, "#{inspect(surface)} is not a surface in #{inspect(registry)}"}
  end

  @doc """
  The table `table` of surface `surface`, as the surface declares it, or an error
  naming the tables it has.
  """
  @spec table(module(), atom(), String.t()) :: {:ok, map()} | {:error, String.t()}
  def table(registry, surface, table) do
    with {:ok, manifest} <- SurfaceLookup.declared(registry, surface) do
      SurfaceLookup.table(manifest, table, surface)
    end
  end

  @doc "The column `name` of a manifest table, or an error naming the columns it has."
  @spec column(map(), atom()) :: {:ok, map()} | {:error, String.t()}
  def column(%{id: id, columns: columns}, name) do
    case Enum.find(columns, &(&1.name == name)) do
      nil ->
        {:error,
         "table #{inspect(id)} has no column #{inspect(name)} (it has #{inspect(Enum.map(columns, & &1.name))})"}

      column ->
        {:ok, column}
    end
  end

  defp anchor(manifest, id, kind, surface) do
    SurfaceLookup.anchor(
      manifest,
      id,
      Map.fetch!(AshJourneys.Dsl.anchored_kinds(), kind),
      surface
    )
  end

  # A surface with no A2UI document is addressed by DOM anchors, which the
  # journeys' anchor provider checks.
  defp fill_target(registry, surface, id) do
    case registry.surface(surface) do
      %{ui: nil} -> {:ok, surface}
      _drawn -> on_manifest(registry, surface, &SurfaceLookup.form(&1, id, surface))
    end
  end

  defp form_or_history(manifest, id, surface) do
    with {:error, form} <- SurfaceLookup.form(manifest, id, surface),
         {:error, history} <- anchor(manifest, id, :back, surface) do
      {:error, "#{form}; and #{history}"}
    end
  end

  defp on_manifest(registry, surface, find) do
    with {:ok, manifest} <- SurfaceLookup.declared(registry, surface),
         {:ok, _item} <- find.(manifest) do
      {:ok, surface}
    end
  end
end
