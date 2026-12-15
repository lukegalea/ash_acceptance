defmodule AshAcceptance.Test.CheckSpec do
  @moduledoc false

  use AshAcceptance.Spec,
    surfaces: AshAcceptance.Test.Surfaces,
    personas: AshAcceptance.Test.Personas,
    world: AshAcceptance.Test.World

  item "CHECK-1" do
    title "A host check is recorded"
    locales [:en]
  end

  criterion :host_test_passes do
    id "CHECK-1/AC-1"
    risk :high

    wording given: "a host test is configured",
            when: "the unit suite runs",
            then: "the named test passes"

    check suite: :unit, test: "test/check_test.exs::the host test"
    procedure ["Run the unit suite and inspect the named test result."]
    not_met("This unit check does not exercise the browser journey.")
  end
end
