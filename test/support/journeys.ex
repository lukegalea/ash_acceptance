defmodule AshAcceptance.Test.Journeys do
  @moduledoc """
  Fixture: the journeys the plan matches criteria against. They name no
  criterion, and each has `:acceptance` among its purposes, so each may evidence
  one.
  """

  use AshJourneys.Journeys,
    surfaces: AshAcceptance.Test.Surfaces,
    personas: AshAcceptance.Test.Personas,
    world: AshAcceptance.Test.World

  journey :revoke_a_leavers_access do
    version 1
    purpose [:docs, :acceptance]
    kind :how_to
    title "Revoke a leaver's access"
    goal "Their sign-in stops working."
    outcome "Their access is revoked."
    locales [:en, :fr]

    persona :admin, :tenant_admin
    persona :leaver, :member

    world bind: [admin: {:user, :admin}, leaver: {:user, "dana"}],
          clock: ~U[2026-03-02 09:00:00Z]

    step :find_the_person, as: :admin do
      open :people
      say "Open the people list."
    end

    step :deactivate, as: :admin do
      row_action "people.deactivate", on: :leaver, confirm: true
      say "Deactivate them."
      expect record: {:leaver, lifecycle_status: :inactive}
    end

    step :signed_out, as: :leaver do
      open :home
      expect lands_on: :sign_in
      say "They are sent to sign in."
    end
  end

  journey :add_a_person do
    version 1
    purpose [:docs, :acceptance, :regression]
    kind :tutorial
    title "Add a person"
    goal "They are listed."
    outcome "They are listed."
    locales [:en]

    persona :admin, :tenant_admin
    world bind: [admin: {:user, :admin}]

    step :add, as: :admin do
      open :people
      fill "form.create", email: "new@example.com"
      submit "form.create"
      say "Add them."
    end
  end
end
