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
| `check suite: :unit, test: "test/foo_test.exs::case name"` | A host test or CI result recorded by `AshAcceptance.ExUnitFormatter`; the plan reports `check`, not a journey. |
| `procedure ["Open …", "Choose …"]` | Human reproduction steps included in the packet and bound into the criterion hash. |
| `not_met "…"` | What current evidence does not establish. Included in the criterion hash, generated YAML and both packet formats; it never changes the verdict. |
| `deterministic true` | Decided by its deterministic observations alone: no `judged` observation, no judged contradiction search, and no judge needed to compile it. |
| `attested by:` | A person's signed attestation is the evidence. |
| `retired "reason"` | It no longer counts. Its id stays in the lock for good. |

Observations: `rows` (a table's rows, of a fixture, how many), `cell` (a fixture's
cell `equals`, `includes` or `matches`), `text` (a row's or the screen's text
`includes`, `includes_all`, `excludes`), `untranslated :none` (`except: [msgid]` leaves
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

## Evidence and verdicts

`AshAcceptance.Compile.run/4` reads the recorded runs of one source tree
(`AshJourneys.Manifest`, through `AshAcceptance.Evidence.Run`) and gives every
criterion a verdict, as one read-only, digested `AshAcceptance.Candidate`:

```elixir
{:ok, declared} = AshAcceptance.Specs.declared()
{:ok, journeys} = AshJourneys.Lock.declared()
runs = for dir <- run_dirs, do: elem(AshAcceptance.Evidence.Run.from_dir(dir), 1)

AshAcceptance.Compile.run(declared, journeys, runs,
  tree: %{commit: commit_sha, id: tree_sha},
  judge: AshAcceptance.Judge.load!(),
  world: MyApp.Acceptance.EvidenceWorld,
  checks: AshAcceptance.Checks.load!("_build/test/acceptance-checks.json"),
  attestations: %{
    "OFF-1/AC-4" => %{
      "by" => "qa",
      "at" => "2026-12-01T09:00:00Z",
      "version" => 1,
      "wording_hash" => AshAcceptance.Compile.wording_hash(wording)
    }
  }
)
#=> {:ok, %AshAcceptance.Candidate{}} | {:error, %AshAcceptance.Judge.Stop{}}
```

For host tests, register `AshAcceptance.ExUnitFormatter` beside `ExUnit.CLIFormatter`
when `ASH_ACCEPTANCE_CHECKS_OUT` names the result file, and set
`ASH_ACCEPTANCE_SUITE` (`unit`, `integration`, etc.). Results include only the
test file/name, `ac` tag, suite and status—never assertion output. A failed tagged
test is `not_met`; a missing or skipped result is `insufficient`.

Host-check criteria are compiled deterministically from the matching recorded
test results. A failed result is `not_met`; a missing or skipped result is
`insufficient`. Journey criteria continue through the evidence and judge stages
below; a check result never substitutes for a journey observation.


1. **Collect** (`AshAcceptance.Evidence.Collect`). Only runs that are evidence
   count: captured, of this tree, clean, a first attempt with no flaky step,
   of a journey declared at the version and hash it ran. Every other run is
   listed in `excluded` with its reasons. The steps of a used run become
   addressed atoms (`AshAcceptance.Evidence.Atom`: run, journey, locale,
   attempt, step, key), each with a digest.
2. **Facts** (`AshAcceptance.Compile.facts/4`, pure). `rows`, `cell`, `text`,
   `untranslated`, `lands_on`, `record`, `request`, `served`, `acknowledged` and
   `visible` are evaluated over the step each block reads, into ash_rules facts
   `in`, `out` or `unknown` (`AshAcceptance.Evidence.Observe`;
   `AshAcceptance.Rules` partitions them with ash_rules when it is a dependency).
   A `request` or `served` with `within:` compares only a duration the browser or
   backend recorded; `acknowledged within:` compares the runner's `ack_ms` from
   action dispatch to the first visible feedback. Missing timing is `unknown`,
   never a pass. A row absent from a snapshot that may be paginated is `unknown`,
   not `out`. `untranslated` compares what a reader hears with gettext catalogs'
   msgids, not a model. The same evidence gives the same facts, byte for byte.
3. **Judge** (`AshAcceptance.Cascade`). These are asked over the atoms that
   stage 0 matched by locale and step, never by a model:
   * each `judged` observation, per locale;
   * a contradiction search, per locale, except for a `deterministic`
     criterion;
   * each prose criterion no attestation settles.

  A compile in which nothing is asked of the judge (every observed criterion is
  deterministic, retired, attested, a host check or unreachable, and every prose
  one is attested) neither loads nor readies one: `judge:` may be `nil`, and the
  candidate's `versions` name no judge.

   The judge runs recall (BM25 fused with embeddings), then rerank, then a
   decision per atom (text only, used only to drop what is irrelevant at 0.85 or
   more), then a written verdict over a shortlist. The verdict reads figures
   with their transcription, and its citations are constrained to the
   shortlist. A citation outside the shortlist makes the result
   `insufficient`. The OpenAI-compatible verdicter asks again, up to three
   asks in all, a `supports` or `contradicts` that cites no atom (otherwise
   `insufficient`) and an `insufficient` with no reason. Every decision and
   verdict is written to the ledger (`AshAcceptance.Ledger`, over ash_judgments
   in the host) before it is used.
   **Every judged result is `review`** until a person certifies a band table
   (`AshAcceptance.Bands`). A prose criterion is always `review`.
4. **Verdict** (`AshAcceptance.Verdict`): `met`, `not_met`, `insufficient`,
   `review`, `attested`, `unreachable` or `retired`. `not_met` outranks
   `insufficient`, which outranks `review`, which outranks `met`. A
   contradiction in any first-attempt run dominates (except, for `rows`,
   `cell` and `text`, one that shows only on the snapshot of a step that goes
   on past the block's interaction: see the plan's accepted limit), and
   unknown is never a pass.

`AshAcceptance.Gate.check/2` reads a candidate and nothing else. It calls no
model and no network. `insufficient` passes only with a written waiver.
`plan --check` and the lock call nothing either.

The candidate (format 2) carries every atom its criteria cite (`atoms`, each with
its address, text, figure file and digest), and `Candidate.verify/1` refuses one
whose atoms, or whose evidence digests, do not match.

## Agent runs as evidence

An agent's work is evidence too. A host reads its own run rows into
`AshAcceptance.AgentRun` (through the `AshAcceptance.AgentRun.Source`
behaviour; `AshAcceptance.AgentRun.Records` reads rows shaped as a run, its
steps and its invocations, by field name), and the package depends on no agent
runtime.

An agent-run criterion is data, like a prose criterion, and every observation
in it is deterministic (`AshAcceptance.AgentRun.Observe`):

```elixir
%{
  "id" => "EXP-1/AC-1",
  "version" => 1,
  "wording" => "The export compiles cleanly, its tests pass, and only lib changes.",
  "agent" => "builder",
  "observe" => [
    %{"type" => "compile"},
    %{"type" => "test", "min_tests" => 1},
    %{"type" => "footprint", "within" => ["lib/**", "test/**"]},
    %{"type" => "prohibited_effect", "target" => "Deploy.Release.promote"}
  ]
}
```

| Kinds | Over |
|---|---|
| `tool_called`, `tool_not_called`, `args_match`, `prohibited_effect`, `approval_requested`, `calls_accepted`, `surface`, `proposal` | the calls the model made and the effects it requested |
| `max_steps`, `within_budget`, `schema_valid`, `output_matches`, `facts`, `cites` | the run and its answer |
| `compile`, `test`, `probe` | code checks the host ran on the result, outside the agent's tools, recorded on the run |
| `locator`, `footprint` | the answer's text, and the files it changed |
| `state_unchanged`, `state_count_delta`, `state_transition` | the records around the run's step, as the host read them before and after it (`state`) |

A field the run did not record is `unknown`, never `in` or `out`.

The state kinds compare two snapshots the host records on the run, each a map
of a record's key (its source key, as the host names it) to its attributes. A
criterion selects records by those keys, never by a resource name: a key, or a
prefix ending in `*`.

```elixir
"state" => %{
  "before" => %{"source=erp;stream=requests;external_id=REQ-1001" => %{"status" => "submitted"}},
  "after" => %{
    "source=erp;stream=requests;external_id=REQ-1001" => %{"status" => "approved"},
    "audit:42" => %{"action" => "approve"}
  }
}

%{"type" => "state_transition", "key" => "source=erp;stream=requests;external_id=REQ-1001",
  "attribute" => "status", "from" => "submitted", "to" => "approved"}
%{"type" => "state_count_delta", "keys" => ["audit:*"], "delta" => 1}
%{"type" => "state_unchanged", "keys" => ["source=erp;stream=requests;*"]}
```

A snapshot that was not recorded or cannot be read is `unknown`, and so is a
comparison over nothing (a selection that holds no record on either side).

* **In the loop**: `AshAcceptance.AgentRun.Criterion.verdict(criterion, runs)` is
  pure (no tree, no judge, no network): what a done-condition calls on a final
  answer. `not_met` names the failed observations, for a repair turn.
* **In a candidate**: `Compile.run/4` takes `agent: [criteria]` and
  `agent_runs: [runs]`. A run is used when it has finished and ran the tree
  being compiled; its atoms (`AshAcceptance.AgentRun.Atoms`) join the
  evidence, so prose criteria are judged over an agent's work as well. Each run
  is named in the candidate by its record's digest, and in a certification
  statement as `ash_acceptance:agent_run/<agent>/<id>`.

## Evidence records

Some criteria are met by a record a host already keeps, not by a run: a
control's collected evidence, say, observed at a time and valid for a window.
A host reads its rows into `AshAcceptance.EvidenceRecord` (through the
`AshAcceptance.EvidenceRecord.Source` behaviour), and the package depends on
no package that keeps them:

```elixir
{:ok, record} =
  AshAcceptance.EvidenceRecord.new(%{
    "id" => "ev-42",
    "source" => "controls",
    "observed_at" => collected_at,
    "valid_until" => DateTime.add(collected_at, 90, :day),
    "fields" => %{"mfa" => %{"enforced" => true}}
  })

AshAcceptance.Compile.run(declared, journeys, runs,
  tree: tree,
  judge: judge,
  now: DateTime.utc_now(),
  evidence_records: [record],
  record_criteria: [
    %{
      "id" => "SEC-1/AC-2",
      "version" => 1,
      "wording" => "Access to production requires multi-factor authentication.",
      "source" => "controls",
      "observe" => [
        %{"type" => "fresh"},
        %{"type" => "field_equals", "field" => "mfa.enforced", "value" => true}
      ]
    }
  ]
)
```

The observations (`AshAcceptance.EvidenceRecord.Observe`) are `fresh`,
`present`, `field_equals` and `field_matches`, each a fact `in`, `out` or
`unknown`. A record is fresh when it was observed no later than `now:` and its
window ends after it. **Stale or missing evidence is unknown, never `in`**: a
stale record, one with no window, one observed after `now:`, or fields the host
did not record make the criterion `insufficient`, never `met`. Each record's
atom joins the evidence, so prose criteria are judged over it too. The
candidate names each record by its digest and the time its freshness was
decided (`checked_at`), and a certification statement names it as
`ash_acceptance:evidence_record/<source>/<id>`; `verify_statement/3`, given
`manifests:` with `EvidenceRecord.digest/1` of each record as the host holds it
now, refuses a record that changed after the compile.

A compile needs no journey run. With only prose criteria and `runs: []` it
makes a **prose-only candidate**: each criterion is `insufficient` (there is
nothing for a person to review) until a run records evidence for it, a person
attests it, or a written waiver lets it through.

### Attesting a prose criterion

A prose criterion a person checked is attested, not waived. The attestation
goes in `attestations:` under the criterion's id, bound to its version and its
wording:

```elixir
AshAcceptance.Compile.run(declared, journeys, runs,
  tree: tree,
  judge: judge,
  prose: [%{"id" => "SEC-1/AC-1", "version" => 2, "wording" => wording}],
  attestations: %{
    "SEC-1/AC-1" => %{
      "by" => "qa-lead",
      "at" => "2026-12-04T09:00:00Z",
      "version" => 2,
      "wording_hash" => AshAcceptance.Compile.wording_hash(wording)
    }
  }
)
```

The criterion is then kind `attested`, verdict `attested`, and is not judged;
the gate passes it without a waiver, and the certification statement lists it
with its attester (`attestations`). An attestation that names no attester, no
version, no wording hash, or is for another version, other wording, or a time
that does not read as ISO8601 or is after the compile, is set aside: the
criterion stays as if there were none, and its reasons say why. Changing the
wording, or bumping the version, needs a new attestation. A criterion
declared `attested by:` is bound the same way, and is `attested` only when
the candidate's `attestations:` carries a full entry for it. `by` is free text: the package checks only that it is
written — who may attest is decided by the flow that produces the file (a
host's review, or its GitHub signing flow), not by the package.

#### Writing the entries: mix ash_acceptance.attest

To write an entry without hand-computing the hash, use the attest task. It
reads the declared criteria and fills in the criterion's current version and
`wording_hash` for you, merging into the file and keeping the other
criteria's entries:

```
mix ash_acceptance.attest CRITERION_ID --by NAME [--at ISO8601] --out FILE
```

A criterion that is not declared, or is not declared with `attested by:`,
refuses. The file it writes is what `mix ash_acceptance.certify
--attestations PATH` reads and what `AshAcceptance.Compile.run/4`'s
`attestations:` takes.

#### Certifying the band table: mix ash_acceptance.bands

A judged result is `review` until a person certifies a band table
(`AshAcceptance.Bands`): then a stage-4 `supports` or `contradicts` citing a
shortlisted atom is admitted as a fact, unless stage 3 answered the opposite
for a cited atom at 0.5 or more. A prose criterion's results stay `review`
under any table. The person who certifies it writes the table as a file:

```
mix ash_acceptance.bands --version V --by NAME --family F [--at ISO8601] --out FILE
```

and a certifying run names it:

```
mix ash_acceptance.certify RUNS_DIR ... --bands FILE
```

The file is exactly `{"version", "certified_by", "certified_at", "family"}`
(`certified_at` optional). `version` and `family` are one word each,
`certified_by` one line of text with no control character, `certified_at` an
ISO8601 time (`YYYY-MM-DDTHH:MM:SS` with `Z` or an offset) no later than now.
`family` is the model id the judge's decider and verdicter report as their
identity `"model"`: a table certified for another family refuses the compile
once the judge has read its identities, before anything is judged. A file
that breaks any of these, names any other key, or does not read at all,
refuses the compile and nothing is written; `Certify.compile/2`'s `bands:`
holds a `%Bands{}` struct to the same rules. `--bands` replaces any
`band_table` the judge configuration names, and only the table used is
recorded; there is no way to ask for no table when the configuration names
one.
The candidate records the table under `versions` → `judge` →
`band_table_certification` (each admitted decision in the ledger carries its
`band_table_version`), and the statement of a signed certification names it
(`bandTableCertification`), so what was signed says whose table admitted the
judged results. Like `--by` on an attestation, `certified_by` is free text:
who may certify a table is decided by the flow that produces the file.

## Certifying a candidate

A person reviews, decides, waives and signs; the host stores the rows and
decides who may act. The package holds the rules, as pure functions over the
candidate's JSON data and the rows the host passes in.

* **Review items** (`AshAcceptance.Review.items/1`): every model answer no
  certified band admitted, with the claim, the model's verdict and written
  reason, the cited and shortlisted atoms and their digests, and the item's own
  digest. Ids are stable (`"R"` and 12 hex digits).
* **Decisions** (`Review.check_decision/3`): a QA person answers an item
  `supports`, `contradicts` or `insufficient`, bound to the item's digest and to
  the candidate and tree they were shown. A stale decision, one on other
  evidence, or one after signing started is refused. `Review.effective/2`
  applies them: a model's `supports` is never `met` without a decision, and a
  decision never lifts `not_met`.
* **Waivers** (`Certification.check_waiver/3`): only an `insufficient`
  criterion, with a written reason. `not_met` can never be waived.
* **Signatures** (`Certification.check_signature/3`): two distinct QA people,
  neither the person who triggered the run, on a candidate whose effective
  verdicts pass with its waivers and whose every review item is decided. Each
  signature binds `Certification.signing_digest/3`: the candidate's digest
  (every verdict, evidence digest and model, prompt and band-table version), its
  tree, and every decision and waiver. Any change after the first signature
  leaves the signatures not matching, and the certification `invalidated`.
* **State** (`Certification.status/2`): `in_review`, `signing`, `signed`,
  `expired`, `revoked` or `invalidated`.
* **The statement** (`Certification.statement/2`): an in-toto Statement v1 with
  a SLSA Verification Summary predicate over the tree, naming the candidate and
  run manifests as input attestations, and a `certification` extension with the
  approvers, the author, each waiver (criterion, reason, by), each decision,
  every criterion's verdict, each attested criterion with its attester,
  every evidence digest, and the model, prompt and
  band-table versions. `Certification.verify_statement/3` checks it against the
  stored candidate, decisions, waivers and signatures (and the stored run
  manifests, when given). It is an export of the recorded approvals, not a
  cryptographic signature.
* **The release gate** (`Certification.gate/3`): a deploy of tree T passes only
  on a signed, unexpired, unrevoked certification of exactly T whose statement
  verifies. No certification is a refusal.

### The judge is configured per host

```elixir
# config/runtime.exs of one host
config :ash_acceptance, :judge,
  embedder: {AshAcceptance.Adapters.Voyage, model: "voyage-4", api_key_env: "VOYAGE_API_KEY", zero_day_retention: true},
  reranker: {AshAcceptance.Adapters.Voyage, model: "rerank-2.5", api_key_env: "VOYAGE_API_KEY", zero_day_retention: true},
  decider: {AshAcceptance.Adapters.Splash, base_url_env: "JUDGE_BASE_URL", model_env: "JUDGE_MODEL"},
  verdicter: {AshAcceptance.Adapters.Splash, base_url_env: "JUDGE_BASE_URL", model_env: "JUDGE_MODEL"},
  ledger: {MyApp.Acceptance.JudgmentLedger, []}
```

| Adapter | Implements | Wire |
|---|---|---|
| `Splash` | decider, verdicter | `/v1/judgments`: decision-mode option probabilities, text only. `/v1/chat/completions`: a `json_schema` verdict, with images |
| `Vllm` | decider, verdicter | `/v1/chat/completions` with top-20 logprobs, renormalised over the option letters, criterion first. The same verdict; `verdict_opts` (`max_tokens`, `extra`, `attempts`) shape it, e.g. reasoning off over a router |
| `Voyage` | embedder, reranker | `/v1/embeddings` and `/v1/rerank` |

A host writes its own module for any behaviour these do not cover:
`AshAcceptance.Judge.Embedder`, `Reranker`, `Decider`, `Verdicter`, plus
`AshAcceptance.Judge.Component` and `AshAcceptance.Ledger`.

A judge that is unavailable, when any criterion is asked of it, is a hard
stop: `AshAcceptance.Judge.Stop` names the stage and the reason, and no
candidate is written. The judge is unavailable when:

* it is not configured, or an environment variable is missing;
* Voyage is configured without `zero_day_retention: true` (`Judge.load!/1`
  stops the host from booting);
* an endpoint is down or times out;
* a pinned model digest differs, or cannot be read;
* the canary answers wrongly;
* the ledger fails.

Nothing falls back.

**Data stays with its host.** The package names no endpoint. Each host's
configuration sends that host's evidence only to the inference it names:

* ash_enterprise's evidence goes only to its homelab endpoints, and never to
  the other host's cloud GPUs (RunPod);
* the other host's evidence goes only to its own cloud GPUs, and is never
  routed to the homelab.

Voyage receives the claim and the text of the atoms that stage 0 matched. It
never receives a manifest or a figure's image.

CI runs every test with stubbed components. A live smoke test of the Splash
adapter is tagged `:live` and is excluded by default. Run it by hand, with the
endpoint's environment variables set:
`mix test --only live test/live`.


## Ceremony packet and tamper evidence

`mix ash_acceptance.packet --candidate candidate.json --runs journey-runs --out packet --pdf`
writes `candidate.json`, a self-contained `packet.html`, a content-addressed
`packet.json` manifest, and—when the host installs optional `ash_paper` and
configures `:packet_theme`—a read-back-verified `packet.pdf`. The HTML includes
every criterion, its verdict/reasons and procedure, the candidate's first-attempt
runs, inline screenshots, and trace links when a host configures `:trace_url`.
Missing candidate runs or changed figure bytes refuse the packet; they are never
silently omitted.

Before appending, the host must verify the statement against its persisted
certification with `AshAcceptance.Certification.verify_statement/3` and verify
the GitHub artifact attestation for the packet. The chain task checks the
statement's shape and content links; it cannot authenticate approver identities
or GitHub signatures on its own.

```
mix ash_acceptance.chain --append priv/acceptance/chain.json \
  --statement statement.json --packet packet/packet.json
mix ash_acceptance.chain --verify priv/acceptance/chain.json
```

Start a new chain with `{"format": 1, "head": null, "entries": []}`. The chain
links the in-toto statement and HTML/PDF/manifest digests. It is tamper-evident
only when its head is anchored independently: commit `chain.json` through
protected Git history and publish the packet with GitHub artifact attestation.
Do not treat an unanchored chain file as tamper-proof.

The HTML packet is the review surface; the deterministic PDF is the record. A
host registers the packet schema/layout in `config :ash_paper` and includes them
in `mix paper.lock --check`.

## Install

```elixir
{:ash_acceptance, github: "lukegalea/ash_acceptance"}
```

Add `:ash_acceptance` to `import_deps` in `.formatter.exs` so the DSL is written
without parentheses.
