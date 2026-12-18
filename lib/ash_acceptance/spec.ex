defmodule AshAcceptance.Spec do
  @moduledoc """
  Declares acceptance criteria in a module:

      defmodule MyApp.Acceptance.Offboarding do
        use AshAcceptance.Spec,
          surfaces: MyApp.Journeys.Surfaces,
          personas: MyApp.Journeys.Personas,
          world: MyApp.Journeys.World,
          gettext: MyAppWeb.Gettext

        item "OFF-1" do
          title "A leaver loses access"
          locales [:en, :fr]
        end

        criterion :they_are_signed_out do
          id "OFF-1/AC-2"
          risk :high
          wording given: "a person has been deactivated",
                  when: "they next open the app",
                  then: "they land on sign in"
          as :member
          given fixtures: [{:member, "dana"}]
          act open: :launcher

          observe do
            lands_on :sign_in
          end
        end
      end

  The options name the SAME host modules the application's journeys are declared
  against (`AshJourneys.Journeys`), so a typo or a rename fails the build on both
  sides:

    * `surfaces` implements `AshJourneys.SurfaceRegistry`;
    * `personas` implements `AshJourneys.Persona`. A criterion's `as` is checked
      against its optional `roles/0`;
    * `world` implements `AshJourneys.World`. Fixtures are checked against its
      optional `fixtures/0`;
    * `gettext` is the host's `Gettext.Backend`; every `t(msgid)` must exist in
      its catalogs.
    * `gettext_locales` maps a run's locale to the catalog it is filed in
      (`[fr: "fr_CA"]`), as ash_journeys' `use AshJourneys.Journeys` option
      does: a run in `fr` reads its translations from `fr_CA`.

  A spec whose criteria are about more than one app gives `apps:` and
  `default_app:` instead of `surfaces:`, with the same app names and the same
  default as the journeys (`use AshJourneys.Journeys, apps: …`):

      use AshAcceptance.Spec,
        apps: [main: [surfaces: MyApp.Journeys.Surfaces],
               other: [surfaces: MyApp.Journeys.OtherSurfaces]],
        default_app: :main,
        personas: MyApp.Journeys.Personas,
        world: MyApp.Journeys.World

  A criterion then names the app its `act` is in with `app :other` (the default
  app when it names none), and an observe block the app it observes in with
  `observe app: :other, after: [...]` (the criterion's app when it names none).
  Each app's options other than `surfaces:` are ignored here.

  A host that does not implement `roles/0` or `fixtures/0` cannot have a role or a
  fixture checked, so a criterion naming one is refused, not accepted unchecked.

  `AshAcceptance.Dsl` describes the DSL and `AshAcceptance.Info` reads it.
  """

  use Spark.Dsl,
    default_extensions: [extensions: [AshAcceptance.Dsl]],
    opt_schema: [
      surfaces: [
        type: :atom,
        doc: "The host's `AshJourneys.SurfaceRegistry`, for a spec about one app."
      ],
      apps: [
        type: :keyword_list,
        doc: "The apps its criteria are about, by name: each `[surfaces: registry]`."
      ],
      default_app: [
        type: :atom,
        doc: "The app a criterion is about when it names none. The first of `apps` by default."
      ],
      personas: [type: :atom, required: true, doc: "The host's `AshJourneys.Persona`."],
      world: [type: :atom, required: true, doc: "The host's `AshJourneys.World`."],
      gettext: [type: :atom, doc: "The host's `Gettext.Backend`."],
      gettext_locales: [
        type: {:list, {:tuple, [:atom, :string]}},
        default: [],
        doc:
          "How a run's locale is filed in the backend's catalogs, as ash_journeys' option of the same name: `[fr: \"fr_CA\"]` reads a `fr` run's `t(msgid)` and `untranslated` from `fr_CA`. A locale not named is its own."
      ]
    ]

  @impl Spark.Dsl
  def handle_opts(opts) do
    quote bind_quoted: [
            surfaces: opts[:surfaces],
            apps: opts[:apps],
            default_app: opts[:default_app],
            personas: opts[:personas],
            world: opts[:world],
            gettext: opts[:gettext],
            gettext_locales: opts[:gettext_locales] || []
          ] do
      {apps, default_app} = AshAcceptance.Spec.apps!(surfaces, apps, default_app)
      @persist {:apps, apps}
      @persist {:default_app, default_app}
      @persist {:surfaces, if(default_app, do: apps[default_app], else: surfaces)}
      @persist {:personas, personas}
      @persist {:world, world}
      @persist {:gettext, gettext}
      @persist {:gettext_locales,
                Map.new(gettext_locales, fn {k, v} -> {Atom.to_string(k), v} end)}
    end
  end

  @doc false
  # The `surfaces:`/`apps:`/`default_app:` options as `{%{app => registry}, default}`.
  # A spec about one app has no apps and no default: its criteria and evidence
  # name no app, exactly as before apps existed.
  def apps!(surfaces, apps, default_app) do
    case {surfaces, apps} do
      {nil, nil} ->
        raise ArgumentError,
              "use AshAcceptance.Spec: give `surfaces:` (one app) or `apps:` (one or more)"

      {_surfaces, nil} ->
        if default_app,
          do: raise(ArgumentError, "use AshAcceptance.Spec: `default_app:` needs `apps:`")

        {%{}, nil}

      {nil, []} ->
        raise ArgumentError, "use AshAcceptance.Spec: `apps:` names no app"

      {nil, apps} ->
        registries =
          Map.new(apps, fn
            {name, opts} when is_atom(name) and is_list(opts) ->
              case opts[:surfaces] do
                registry when is_atom(registry) and registry != nil ->
                  {name, registry}

                _other ->
                  raise ArgumentError,
                        "use AshAcceptance.Spec: app #{inspect(name)} names no `surfaces:`"
              end

            other ->
              raise ArgumentError,
                    "use AshAcceptance.Spec: #{inspect(other)} is not `name: [surfaces: registry]`"
          end)

        default = default_app || apps |> hd() |> elem(0)

        if Map.has_key?(registries, default),
          do: {registries, default},
          else:
            raise(
              ArgumentError,
              "use AshAcceptance.Spec: default_app #{inspect(default)} is not one of the apps " <>
                inspect(Keyword.keys(apps))
            )

      {_surfaces, _apps} ->
        raise ArgumentError,
              "use AshAcceptance.Spec: give `surfaces:` or `apps:`, not both; " <>
                "with `apps:` each app names its own `surfaces:`"
    end
  end
end
