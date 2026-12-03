# AshAcceptance

Acceptance criteria for Ash applications, declared in the vocabulary their
journeys ([AshJourneys](https://github.com/lukegalea/ash_journeys)) are written
in: persona roles, world fixtures, surfaces, A2UI tables, columns and row
actions, the interactions a journey step performs, and gettext msgids.

A criterion names no journey, and no journey names a criterion. Which journey
steps can evidence a criterion is computed from the words they share, and checked
in CI without a browser.

## A criterion

```elixir
defmodule MyApp.Acceptance.Offboarding do
  use AshAcceptance.Spec,
    # the SAME host modules the journeys are declared against
    surfaces: MyApp.Journeys.Surfaces,
    personas: MyApp.Journeys.Personas,
    world: MyApp.Journeys.World,
    gettext: MyAppWeb.Gettext

  item "OFF-1" do
    title "A leaver loses access"
    locales [:en, :fr]
    source "tracker:OFF-1"            # opaque
  end

  criterion :deactivating_marks_them_inactive do
    id "OFF-1/AC-1"                   # immutable once locked
    risk :high

    wording given: "a person is leaving",
            when: "an administrator deactivates them and confirms",
            then: "their row shows them inactive"

    as :tenant_admin                  # a role the personas module declares
    given fixtures: [{:member, "dana"}]   # fixtures the world declares
    act row_action: {:users, "table.deactivate"}

    observe do
      cell table: "table", row: "dana", column: :lifecycle_status, equals: t("Inactive")
      record "dana", lifecycle_status: :inactive
    end
  end

  criterion :they_are_signed_out do
    id "OFF-1/AC-2"
    risk :high
    wording given: "a person has been deactivated", when: "they next open the app",
            then: "they land on sign in"
    as :member
    given fixture: {:member, "dana"}
    act open: :launcher

    observe do
      lands_on :sign_in
    end
  end

  criterion :support_explains_it do
    id "OFF-1/AC-3"
    risk :low
    wording given: "a person has left", when: "their manager asks support",
            then: "support explains the sign-out"
    attested by: :qa, environment: :staging    # a person's attestation is the evidence
  end
end
```

### What a criterion says

| | |
|---|---|
| `id`, `version` | `"<item>/AC-<n>"`, never reused. Bump `version` when the wording or what it observes changes. |
| `risk` | `:low`, `:medium` or `:high`. |
| `wording` | `given:`, `when:`, `then:` prose. Part of the hash. |
| `as` | A persona role. |
| `given` | `fixture:` or `fixtures:` (`{kind, key}`, as a journey's `bind` writes them), and `clock:` (an instant, or `:relative`). |
| `act` | One interaction journeys can perform: `open: surface`, or `kind: {surface, id}` for `row_action`, `fill`, `submit`, `next_step`, `back` (a form id), `open_row`, `search` (a table id). |
| `locale` | The locale(s) it holds in; by default its item's. |
| `across stacks:` | Evidence must come from runs on every stack named. |
| `observe` | Observations on the screen `act` leaves the persona on, or `observe after: [...]` further interactions. `observe fixture: {...}` adds a fixture the block needs. |
| `attested by:` | A person's signed attestation is the evidence. |
| `retired "reason"` | It no longer counts. Its id stays in the lock for good. |

Observations: `rows` (a table's rows, of a fixture, how many), `cell` (a fixture's
cell `equals`, `includes` or `matches`), `text` (a row's or the screen's text
`includes`, `includes_all`, `excludes`), `untranslated :none`, `lands_on`,
`record` (a fixture's attributes), all deterministic; and `judged`, a `question`
answered over recorded evidence with a written reason, never a deterministic fact.
Inside `observe`, `t(msgid)` names a gettext msgid and `fixture(key, attribute)`
an attribute of a named fixture.

## Checked when it compiles

A criterion that gets itself wrong does not compile: a malformed or reused id, no
`observe` and no `attested`, an observed criterion with no `as` or `act`, an `act`
that is not exactly one interaction journeys know, an observation naming a
fixture the criterion does not, a `judged` with no `question`.

Every reference to the host is then checked against the modules the spec names,
and an error names what is unknown and what the host does declare: persona roles
(`AshJourneys.Persona.roles/0`), fixtures (`AshJourneys.World.fixtures/0`),
surfaces, row actions, forms, tables and columns (read through
`AshJourneys.SurfaceLookup`, as the journey verifiers read them), and msgids (the
gettext backend's catalogs). `roles/0` and `fixtures/0` are optional callbacks: a
host that does not implement one cannot have a role or fixture checked, so a
criterion naming one is refused rather than accepted unchecked. These are Spark
verifier errors, which fail `mix compile --warnings-as-errors`; every task below
runs them again and refuses a spec they reject.

## The plan

```
mix ash_acceptance.plan [--check] [--json PATH]
```

Matches every criterion of `config :ash_acceptance, specs: [...]` against the
journeys of `config :ash_journeys, journeys: [...]`. A step is a candidate when
its journey may evidence acceptance, it is taken as the criterion's role, its
world binds the criterion's fixtures (and clock), it performs the criterion's
`act`, any `observe after:` interactions follow it, and its journey runs in the
criterion's locales and stacks.

Each criterion is `reachable`, `partial` (some locale or stack has no candidate,
each listed), `unreachable` (no candidate; the report names the dimension where
they ran out), `attested` or `retired`. `--check` fails on `unreachable` and
`partial`. `--json` writes the report as JSON: the list of criteria no journey
can yet evidence.

Only journeys whose purposes include `:acceptance` may evidence a criterion
(`AshAcceptance.Journeys`, reading `AshJourneys.Purpose`); a journey that declares
no purpose is a documentation journey only, and is not a candidate. Journeys declare no stacks yet, so a criterion with
`across stacks:` reports every stack missing.

## The lock

```
mix ash_acceptance.lock [--check]
```

`priv/acceptance/acceptance.lock.json` pins each id to its version and IR hash.
A criterion changed at the same version, a lower version, a criterion deleted
while locked active, and a retired id declared again are refused. Retire a
criterion (`retired "reason"`) before deleting it. The hash is computed as
ash_journeys computes a journey's: SHA-256 over RFC 8785 canonical JSON of the
IR (`AshAcceptance.Ir`). Reordering blocks, options or set-like lists does not
change it; the criterion's name, module, item title and retirement are not part
of it.

## The `.sdlc` export

```
mix ash_acceptance.export --sdlc [--check] [--dir DIR]
```

Writes `.sdlc/acceptance/<ITEM>.yaml` (`item`, and per criterion `id`, `given`,
`when`, `then`, `verify`, `risk`, `test`) from the criteria, byte-stable, so tools
reading that format keep working while the DSL is the source. It names no
journey. `--check` fails when a file differs.

## Not here yet

Evaluating criteria against what journey runs recorded, judged observations and
certification are not in this package yet.

## Install

```elixir
{:ash_acceptance, github: "lukegalea/ash_acceptance"}
```

Add `:ash_acceptance` to `import_deps` in `.formatter.exs` so the DSL is written
without parentheses.
