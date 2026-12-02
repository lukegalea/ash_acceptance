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

  A host that does not implement `roles/0` or `fixtures/0` cannot have a role or a
  fixture checked, so a criterion naming one is refused, not accepted unchecked.

  `AshAcceptance.Dsl` describes the DSL and `AshAcceptance.Info` reads it.
  """

  use Spark.Dsl,
    default_extensions: [extensions: [AshAcceptance.Dsl]],
    opt_schema: [
      surfaces: [type: :atom, required: true, doc: "The host's `AshJourneys.SurfaceRegistry`."],
      personas: [type: :atom, required: true, doc: "The host's `AshJourneys.Persona`."],
      world: [type: :atom, required: true, doc: "The host's `AshJourneys.World`."],
      gettext: [type: :atom, doc: "The host's `Gettext.Backend`."]
    ]

  @impl Spark.Dsl
  def handle_opts(opts) do
    quote bind_quoted: [
            surfaces: opts[:surfaces],
            personas: opts[:personas],
            world: opts[:world],
            gettext: opts[:gettext]
          ] do
      @persist {:surfaces, surfaces}
      @persist {:personas, personas}
      @persist {:world, world}
      @persist {:gettext, gettext}
    end
  end
end
