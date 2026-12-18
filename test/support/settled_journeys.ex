defmodule AshAcceptance.Test.SettledJourneys do
  @moduledoc """
  Fixture: a step that fills a form and then goes on to submit it, so its
  snapshot is not the filled form's screen. `fill_then_fill_again` also fills
  it in a later step that ends there; `fill_then_submit` does not.
  """

  use AshJourneys.Journeys,
    surfaces: AshAcceptance.Test.Surfaces,
    personas: AshAcceptance.Test.Personas,
    world: AshAcceptance.Test.World

  journey :fill_then_fill_again do
    version 1
    purpose [:acceptance]
    kind :how_to
    title "Add a person, then fill the form again"
    goal "They are listed."
    outcome "They are listed."
    locales [:en]

    persona :admin, :tenant_admin
    world bind: [admin: {:user, :admin}]

    step :fill_and_submit, as: :admin do
      open :people
      fill "form.create", email: "new@example.com"
      submit "form.create"
      say "Add them."
    end

    step :fill_again, as: :admin do
      fill "form.create", email: "other@example.com"
      say "Fill the form again."
    end
  end

  journey :fill_then_submit do
    version 1
    purpose [:acceptance]
    kind :how_to
    title "Add a person"
    goal "They are listed."
    outcome "They are listed."
    locales [:en]

    persona :admin, :tenant_admin
    world bind: [admin: {:user, :admin}]

    step :fill_and_submit, as: :admin do
      open :people
      fill "form.create", email: "new@example.com"
      submit "form.create"
      say "Add them."
    end
  end
end
