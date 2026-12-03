# Changelog

## 0.1.0 (unreleased)

First version.

- Journeys are chosen by purpose: only a journey whose purposes include
  `:acceptance` (`AshJourneys.Purpose`) may evidence a criterion.
  `AshAcceptance.Vocabulary.journey_purpose?/0`, `Journeys.eligible?/2` and
  `Journeys.eligibility/1`, which let every journey through until ash_journeys had
  purposes, are removed.

- `AshAcceptance.Spec`: items and criteria (`id`, `version`, `risk`, `wording`,
  `as`, `given`, `act`, `locale`, `across`, `observe`, `attested`, `retired`),
  with the observations `rows`, `cell`, `text`, `untranslated`, `lands_on`,
  `record` and `judged`.
- Compile-time checks: structural faults are compile errors; every reference to
  the host (persona roles, fixtures, surfaces, tables, columns, row actions,
  forms, interactions, msgids) is checked against the modules the host's journeys
  use.
- `AshAcceptance.Ir`: the criterion IR and its content hash, computed as
  ash_journeys computes a journey's.
- `AshAcceptance.Lock` and `mix ash_acceptance.lock [--check]`.
- `AshAcceptance.Plan` and `mix ash_acceptance.plan [--check] [--json PATH]`.
- `AshAcceptance.Export` and `mix ash_acceptance.export --sdlc [--check]`.

Requires ash_journeys with the optional `AshJourneys.World.fixtures/0` and
`AshJourneys.Persona.roles/0` callbacks.
