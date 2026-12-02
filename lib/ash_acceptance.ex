defmodule AshAcceptance do
  @moduledoc """
  Acceptance criteria for Ash applications, declared in the vocabulary their
  journeys (`AshJourneys`) are written in.

  A criterion says who does what, in which world, and what must be observed. It
  names no journey, and no journey names it. The match is computed:

    * `AshAcceptance.Spec` declares criteria, and `AshAcceptance.Dsl` describes
      the DSL. Every persona role, fixture, surface, table, column, row action,
      interaction and msgid it names is checked against the same host modules the
      journeys use when the module compiles.
    * `AshAcceptance.Info` reads a spec, `AshAcceptance.Ir` turns a criterion into
      JSON data with a content hash, and `AshAcceptance.Specs` collects a host's
      specs.
    * `AshAcceptance.Lock` pins each criterion id to its version and hash
      (`mix ash_acceptance.lock`): a changed criterion needs a new version.
    * `AshAcceptance.Plan` matches criteria against the declared journeys' steps,
      statically (`mix ash_acceptance.plan --check`).
    * `AshAcceptance.Export` generates `.sdlc/acceptance` YAML from the criteria
      (`mix ash_acceptance.export --sdlc`).

  Evaluating criteria against what runs recorded is not in this package yet.
  """
end
