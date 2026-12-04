defmodule AshAcceptance.Test.DeterministicSpec do
  @moduledoc "Fixture: criteria decided by their deterministic observations alone."

  use AshAcceptance.Spec,
    surfaces: AshAcceptance.Test.Surfaces,
    personas: AshAcceptance.Test.Personas,
    world: AshAcceptance.Test.World,
    gettext: AshAcceptance.Test.Gettext

  item "DET-1" do
    title "A leaver loses access, decided by facts"
    locales [:en, :fr]
  end

  criterion :deactivating_marks_them_inactive do
    id "DET-1/AC-1"
    risk :high
    deterministic(true)

    wording given: "a person is leaving",
            when: "an administrator deactivates them and confirms",
            then: "their row shows them inactive"

    as :tenant_admin
    given fixtures: [{:user, :admin}, {:user, "dana"}], clock: ~U[2026-03-02 09:00:00Z]
    act row_action: {:people, "people.deactivate"}

    observe do
      cell table: "people", row: "dana", column: :lifecycle_status, equals: t("Inactive")
      record "dana", lifecycle_status: :inactive
      rows table: "people", of: "dana", count: 1
    end
  end

  criterion :they_are_signed_out do
    id "DET-1/AC-2"
    risk :high
    deterministic(true)

    wording given: "a person has been deactivated",
            when: "they next open the app",
            then: "they land on sign in"

    as :member
    given fixture: {:user, "dana"}
    act open: :home

    observe do
      lands_on :sign_in
    end
  end
end
