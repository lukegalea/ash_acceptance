# Criteria, the plan, the lock and the export

[Back to the README](../../README.md)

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
| `check suite: :unit, test: "test/foo_test.exs::case name"` | A host test or CI result recorded by `AshAcceptance.ExUnitFormatter`; the plan reports `check`, not a journey. |
| `procedure ["Open …", "Choose …"]` | Human reproduction steps included in the packet and bound into the criterion hash. |
| `not_met "…"` | What current evidence does not establish. Included in the criterion hash, generated YAML and both packet formats; it never changes the verdict. |
| `deterministic true` | Decided by its deterministic observations alone: no `judged` observation, no judged contradiction search, and no judge needed to compile it. |
| `attested by:` | A person's signed attestation is the evidence. |
| `retired "reason"` | It no longer counts. Its id stays in the lock for good. |

Observations: `rows` (a table's rows, of a fixture, how many), `cell` (a fixture's
cell `equals`, `includes` or `matches`), `text` (a row's or the screen's text
`includes`, `includes_all`, `excludes`; every list given must hold), `untranslated :none` (`except: [msgid]` leaves
out user-authored data shown verbatim; see below), `lands_on`,
`record` (a fixture's attributes), `request` (the browser sent a request; optional
`within:` bounds its captured duration), `served` (the backend handled the request;
optional `within:` bounds the recorded server-span duration), `acknowledged`
(`within:` bounds the browser's first feedback from action dispatch), and `visible`
(a bound record became visible to the step's app within a bound), all deterministic;
and `judged`, a question answered over recorded evidence with a written reason.
Missing timing is `unknown`; a request over its bound is `out`.

`untranslated :none` counts every string a locale's step shows that is a catalog
msgid without a translation there. A page that shows text a user wrote (a clause
label "Coverage" that is also the msgid of "Couverture") would fail it, so
`untranslated :none, except: ["Coverage", "Notice"]` leaves those exact strings
(verbatim, case and accents counting) out of that one observation. `except:` must
be a non-empty list of distinct, non-empty strings, or the module does not compile.
Matching is by text: every occurrence of a listed string on the screen (and on the
surface's other steps the contradiction search reads) is exempt, interface text with
the same wording included, because the check cannot tell them apart. The exemption
is never silent: the criterion's reasons, the packet and the fact's reason list what
was exempted ("exempted by the spec's except: list; matches by text, ..."), and a
listed string that exempted no untranslated string on any step the observation was
read on (never shown, not a msgid, or already translated) is a stale exemption,
named in the reasons and leaving the criterion `insufficient` (the same verdict as
any check that could not be evaluated), never `met`.

Inside `observe`, `t(msgid)` names a gettext msgid and `fixture(key, attribute)`
an attribute of a named fixture.

## More than one app

A journey can walk more than one app (`use AshJourneys.Journeys, apps: [...]`),
and so can a criterion. The spec names the same apps and default:

```elixir
use AshAcceptance.Spec,
  apps: [main: [surfaces: MyApp.Journeys.Surfaces],
         other: [surfaces: MyApp.Journeys.OtherSurfaces]],
  default_app: :main,
  personas: MyApp.Journeys.Personas,
  world: MyApp.Journeys.World

criterion :an_edit_there_is_seen_here do
  id "SYNC-1/AC-1"
  risk :high
  deterministic true
  wording given: "an item", when: "an admin renames it in the other app",
          then: "the other app's server stores it and the main app sees it"
  as :tenant_admin
  app :other                                   # the act is in the other app
  given fixtures: [{:item, "lamp"}]
  act click: {:item, "item.save"}

  observe do
    request {:graphql, "UpdateItem", :mutation}  # the browser sent it, answered
    served {:graphql, "UpdateItem", :mutation}   # the other app's backend handled it
  end

  observe app: :main, after: [open: :items] do
    visible {:item, "lamp"}, within: 5_000      # as the journey's await measured it
  end
end
```

The plan matches a criterion only to steps walking its app, and a block's `after`
interactions only in the block's app. Evidence is keyed by app: the atoms of a
step in another app carry its `app`, and every fact names the app of the step
it read.

**What a browser saw is not what a server did.** `request` is a claim about the
client, and the browser's capture of the request decides it. `served` is a claim
about the server, and the capture never decides it alone: it is `in` only when
the run recorded the span the app's backend wrote for that request, in the
request's own trace (`AshJourneys.Manifest.Step`'s `trace_id` and `server`). A
span of another trace, a request with no trace id, or no span at all leaves it
`unknown`, so the criterion is `insufficient`, never `met`. Prove what the server
stored with `record`.

**A wait that did not finish is not a pass.** `visible` reads the step's `await`
as the run measured it. A timed-out, failed or unrecorded await is `unknown`; a
slower one than the criterion allows is `out`. A run whose evidence step recorded
an await that did not see its record within its bound is not evidence at all
(`await_not_visible`): the runner errors such a step, so a manifest saying
otherwise contradicts itself.

## Checked when it compiles

A criterion that gets itself wrong does not compile: a malformed or reused id, no
`observe` and no `attested`, an observed criterion with no `as` or `act`, an `act`
that is not exactly one interaction journeys know, an observation naming a
fixture the criterion does not, a `judged` with no `question`, a `deterministic`
criterion with no `observe` or with a `judged` observation.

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
criterion's locales and stacks. The act and each `after` interaction are the
first match, in order; an `after` interaction is matched only in a step taken as
the criterion's role, never another persona's.

Each candidate names, per observe block, the step it reads and whether that
step ends on the block's screen (`reads`, `ends_step`): whether the last
interaction the step performs is the block's last one (the act, with no
`after`; a later repeat of it counts, and must have been performed too). A step
that searches and then clicks through to a record has a snapshot of the record,
not of the search. In a step that goes on:

* the act and `after` interactions are still checked: one recorded as failed
  makes the block `out`;
* the block's `rows`, `cell`, `text` and `untranslated` observations are
  `unknown` there, and its `judged` observations are not asked over that
  step's atoms (a locale where every such step goes on has a judged result of
  `insufficient`): the snapshot is not the block's screen;
* for the rest of the compile the step is any other step of its surface: the
  `untranslated` contradiction search and the judge's contradiction search
  read it, so untranslated text on it is still found.

**Accepted limit.** For `rows`, `cell` and `text`, a contradiction that shows
only on the snapshot of a step that goes on is not seen: when another run's
step ends on the screen and passes, the criterion is `met`. The snapshot cannot
tell that contradiction from the false `out` this rule removes (a later screen
read as the block's). The same holds for a step whose closing repeat was never
attempted (`open, fill, open` where the `fill` failed and the second `open`
did not run): its observations are `unknown` (the interaction is unproven), and
a clean run makes the criterion `met`. Such a step is not the block's screen
for the judge either, and the contradiction searches read it. A criterion's snapshot observation is `met` in a locale
only through a step that ends on its screen; end a journey step on the screen a
criterion reads. Expectation-backed observations (`lands_on`, `record`,
`request`, `served`, `visible`, `acknowledged`) read the step's own
expectations and captures, and are unaffected.

Each criterion is `reachable`, `partial` (some locale or stack has no candidate,
each listed), `unreachable` (no candidate; the report names the dimension where
they ran out), `check` (evidenced by a host verification result), `attested` or
`retired`. `--check` fails on `unreachable` and `partial`; it never marks a host
check as journey coverage.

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
`when`, `then`, `verify`, `risk`, `test`, and `procedure` when declared) from the criteria, byte-stable, so tools
reading that format keep working while the DSL is the source. It names no
journey. `--check` fails when a file differs.
