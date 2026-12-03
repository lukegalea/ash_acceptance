defmodule AshAcceptance.Test.UnreachableSpec do
  @moduledoc "Fixture: a criterion no declared journey can evidence (no journey searches people)."

  use AshAcceptance.Spec,
    surfaces: AshAcceptance.Test.Surfaces,
    personas: AshAcceptance.Test.Personas,
    world: AshAcceptance.Test.World

  item "OFF-2" do
    locales [:en]
  end

  criterion :finding_a_person do
    id "OFF-2/AC-1"
    risk :low

    wording given: "many people are listed",
            when: "an administrator searches for one",
            then: "only their row is shown"

    as :tenant_admin
    given fixture: {:user, "dana"}
    act search: {:people, "people"}

    observe do
      rows table: "people", of: "dana", count: 1
    end
  end
end
