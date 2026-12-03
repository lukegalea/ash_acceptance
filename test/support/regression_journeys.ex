defmodule AshAcceptance.Test.RegressionJourneys do
  @moduledoc """
  Fixture: a journey kept for regression only. It may never evidence a
  criterion, but its runs are still evidence that can contradict one.
  """

  use AshJourneys.Journeys,
    surfaces: AshAcceptance.Test.Surfaces,
    personas: AshAcceptance.Test.Personas,
    world: AshAcceptance.Test.World

  journey :browse_people do
    version 1
    purpose [:regression]
    kind :how_to
    title "Browse people"
    goal "The list is shown."
    outcome "The list is shown."
    locales [:en, :fr]

    persona :admin, :tenant_admin
    world bind: [admin: {:user, :admin}]

    step :look, as: :admin do
      open :people
      say "Open the people list."
    end
  end
end
