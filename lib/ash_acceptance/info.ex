defmodule AshAcceptance.Info do
  @moduledoc """
  Reads the items and criteria a spec module declares (`AshAcceptance.Spec`).

      AshAcceptance.Info.criteria(MyApp.Acceptance.Offboarding)
      AshAcceptance.Info.criterion(MyApp.Acceptance.Offboarding, "OFF-1/AC-1")
      AshAcceptance.Info.verify(MyApp.Acceptance.Offboarding)
  """

  use Spark.InfoGenerator, extension: AshAcceptance.Dsl, sections: [:items, :criteria]

  alias AshAcceptance.Dsl.{Criterion, Item}

  @doc "The criterion with id `id`, or `nil`."
  @spec criterion(module(), String.t()) :: Criterion.t() | nil
  def criterion(module, id), do: Enum.find(criteria(module), &(&1.id == id))

  @doc "The item with id `id`, or `nil`."
  @spec item(module(), String.t()) :: Item.t() | nil
  def item(module, id), do: Enum.find(items(module), &(&1.id == id))

  @doc "The item a criterion belongs to (its id's prefix)."
  @spec item_of(module(), Criterion.t()) :: Item.t()
  def item_of(module, %Criterion{id: id}) do
    [item, _ac] = String.split(id, "/", parts: 2)
    item(module, item)
  end

  @doc "The module's `AshJourneys.SurfaceRegistry` (its `surfaces:` option, or its default app's)."
  @spec surface_registry(module()) :: module()
  def surface_registry(module), do: Spark.Dsl.Extension.get_persisted(module, :surfaces)

  @doc """
  The registry of app `app` (an atom, or its name as the IR writes it); the
  default app's for `nil`. `nil` for an app the spec does not declare.
  """
  @spec surface_registry(module(), atom() | String.t() | nil) :: module() | nil
  def surface_registry(module, nil), do: surface_registry(module)

  def surface_registry(module, app) do
    Enum.find_value(apps(module), fn {name, registry} ->
      if name == app or Atom.to_string(name) == app, do: registry
    end)
  end

  @doc "The apps the spec's criteria are about, name to registry: `%{}` for a spec about one app."
  @spec apps(module()) :: %{atom() => module()}
  def apps(module), do: Spark.Dsl.Extension.get_persisted(module, :apps, %{})

  @doc "The app a criterion is about when it names none, or `nil` for a spec about one app."
  @spec default_app(module()) :: atom() | nil
  def default_app(module), do: Spark.Dsl.Extension.get_persisted(module, :default_app)

  @doc "The module's `AshJourneys.Persona` (its `personas:` option)."
  @spec persona_module(module()) :: module()
  def persona_module(module), do: Spark.Dsl.Extension.get_persisted(module, :personas)

  @doc "The module's `AshJourneys.World` (its `world:` option)."
  @spec world_module(module()) :: module()
  def world_module(module), do: Spark.Dsl.Extension.get_persisted(module, :world)

  @doc "The module's `Gettext.Backend` (its `gettext:` option), or `nil`."
  @spec gettext(module()) :: module() | nil
  def gettext(module), do: Spark.Dsl.Extension.get_persisted(module, :gettext)

  @doc "The module's `gettext_locales:`, as run locale => catalog locale (strings)."
  @spec gettext_locales(module()) :: %{String.t() => String.t()}
  def gettext_locales(module),
    do: Spark.Dsl.Extension.get_persisted(module, :gettext_locales, %{})

  @doc "Whether `module` is a spec (uses `AshAcceptance.Spec`)."
  @spec spec?(module()) :: boolean()
  def spec?(module) do
    Code.ensure_loaded?(module) and function_exported?(module, :spark_dsl_config, 0) and
      AshAcceptance.Dsl in Spark.extensions(module)
  end

  @doc """
  Runs the spec's verifiers again: `:ok`, or the errors they report. A verifier
  error is reported as a compile warning, so a host compiling without
  `--warnings-as-errors` still gets a module; every task calls this and refuses
  such a spec.
  """
  @spec verify(module()) :: :ok | {:error, [Exception.t()]}
  def verify(module) do
    config = module.spark_dsl_config()

    errors =
      for extension <- Spark.extensions(module),
          verifier <- extension.verifiers(),
          error <- verifier_errors(verifier, config),
          do: error

    if errors == [], do: :ok, else: {:error, errors}
  end

  defp verifier_errors(verifier, config) do
    case verifier.verify(config) do
      :ok -> []
      {:warn, _warnings} -> []
      {:error, errors} -> List.wrap(errors)
    end
  rescue
    e -> [e]
  end
end
