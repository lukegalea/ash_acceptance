# Changelog

## 0.1.0 (unreleased)

First version.

- The evidence compiler (`AshAcceptance.Compile`):
  - `Evidence.Collect`, `Evidence.Atom` and `Evidence.Run` read the runs of
    one tree and turn them into addressed atoms;
  - `Evidence.Observe` gives deterministic facts `in`, `out` or `unknown`;
  - `AshAcceptance.Rules` partitions those facts with ash_rules, an optional
    dependency;
  - the cascade (`AshAcceptance.Cascade`) runs behind the behaviours
    `Judge.Embedder`, `Judge.Reranker`, `Judge.Decider` and `Judge.Verdicter`,
    writes to the `AshAcceptance.Ledger` behaviour, and is banded by
    `AshAcceptance.Bands`;
  - verdicts (`AshAcceptance.Verdict`) go into a read-only, digested
    `AshAcceptance.Candidate`;
  - `AshAcceptance.Gate` checks a candidate without calling anything.
- Adapters: `Adapters.Splash`, `Adapters.Vllm` and `Adapters.Voyage`. They
  call HTTP through `Req`, an optional dependency.
- `AshAcceptance.Plan.performs?/2` is now public, and
  `AshAcceptance.Vocabulary.catalog_dir/1` is new.
- ash_journeys is pinned to a commit that has run evidence
  (`AshJourneys.RunEvidence`).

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
