defmodule AshAcceptance.Test.OffboardingSpec do
  @moduledoc "Fixture: a spec using every construct, verifying cleanly."

  use AshAcceptance.Spec,
    surfaces: AshAcceptance.Test.Surfaces,
    personas: AshAcceptance.Test.Personas,
    world: AshAcceptance.Test.World,
    gettext: AshAcceptance.Test.Gettext

  item "OFF-1" do
    title "A leaver loses access"
    locales [:en, :fr]
    source "tracker:OFF-1"
  end

  criterion :deactivating_marks_them_inactive do
    id "OFF-1/AC-1"
    risk :high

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
    id "OFF-1/AC-2"
    risk :high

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

  criterion :the_screen_is_in_french do
    id "OFF-1/AC-3"
    risk :medium

    wording given: "my language is French",
            when: "I open the people list",
            then: "every label is in French"

    as :tenant_admin
    act open: :people
    locale :fr

    observe do
      untranslated :none
      text includes: [t("People", domain: "a2ui_metadata")]

      judged :no_english_visible,
        from: [:figure, :a11y_text],
        question: "Is any label on this screen not in French?"
    end
  end

  criterion :signing_out_is_explained_in_person do
    id "OFF-1/AC-4"
    risk :low

    wording given: "a person has left",
            when: "their manager asks what happened",
            then: "support explains the sign-out"

    attested by: :qa, environment: :staging
  end
end
