defmodule AshAcceptance.Test.PurposeJourneys do
  @moduledoc """
  Fixture: journeys that walk the same steps for other purposes. Only the one with
  `:acceptance` among its purposes may evidence a criterion.
  """

  use AshJourneys.Journeys,
    surfaces: AshAcceptance.Test.Surfaces,
    personas: AshAcceptance.Test.Personas,
    world: AshAcceptance.Test.World

  # The default purpose, [:docs]: documentation only.
  journey :see_people_docs do
    version 1
    kind :how_to
    title "See the people list"
    goal "They are listed."
    outcome "They are listed."
    locales [:en]

    persona :admin, :tenant_admin
    world bind: [admin: {:user, :admin}]

    step :see, as: :admin do
      open :people
      say "Open the people list."
    end
  end

  journey :see_people_for_regression do
    version 1
    purpose [:regression]
    title "See the people list"
    goal "They are listed."
    outcome "They are listed."
    locales [:en]

    persona :admin, :tenant_admin
    world bind: [admin: {:user, :admin}]

    step :see, as: :admin do
      open :people
    end
  end

  # Acceptance only: no kind, no narration.
  journey :see_people_for_acceptance do
    version 1
    purpose [:acceptance]
    title "See the people list"
    goal "They are listed."
    outcome "They are listed."
    locales [:en]

    persona :admin, :tenant_admin
    world bind: [admin: {:user, :admin}]

    step :see, as: :admin do
      open :people
    end
  end
end
