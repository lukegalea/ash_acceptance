# Evidence and verdicts

[Back to the README](../../README.md)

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
   `insufficient`. The cascade asks a malformed verdict again, whatever the
   verdicter, with the rule it broke spelled out, up to the judge's
   `verdict_attempts` asks in all (3): an answer that is not the verdict's
   JSON, a `supports` or `contradicts` that cites no atom or cites outside the
   shortlist, and a reason that is blank or a schema placeholder (`placeholder`,
   `reason`, `string`, `n/a`, ...), or, for a `supports` or `contradicts`,
   shorter than `verdict_min_reason` characters (12). An `insufficient` with a
   real reason, however short ("None found."), is used as it is. A verdict never
   improves across asks: an earlier `contradicts` citing shortlisted atoms is
   kept over a later `supports` or `insufficient`, and a `contradicts` still
   without a usable reason at the last ask stays `contradicts`; either is
   `review`, never admitted, with a reason that says so. A contradiction the
   model asserted without a usable citation is `insufficient`: in a
   contradiction search it is still a review item, so the criterion is
   `review`, never `met`; on a judged observation the criterion is
   `insufficient`, with no review item (it blocks certification unless
   waived, and never passes). Any other answer still
   malformed at the last ask is `insufficient` (an unparsable one stops the
   compile). Every decision and verdict is written to the ledger
   (`AshAcceptance.Ledger`, over ash_judgments in the host) before it is used.
   Every ask is recorded: a verdict's ledger entry (`ledger.jsonl` of a
   certifying run) and its result in `candidate.json` carry `attempts` and
   `asks` (each ask's verdict, citations, reason, malformed kinds and which
   system text it was sent, `journey` or `agent`), and a
   criterion's reason naming a judged result or a contradiction says
   `(verdict after N asks)` when it took more than one.
   **Every judged result is `review`** until a person certifies a band table
   (`AshAcceptance.Bands`); under one, a verdict whose confidence is below the
   table's `min_confidence`, or missing, is still `review`. A prose criterion is
   always `review`.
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
| `compile`, `test`, `exunit`, `probe` | code checks the host ran on the result, outside the agent's tools, recorded on the run |
| `locator`, `footprint` | the answer's text, and the files it changed |
| `state_unchanged`, `state_count_delta`, `state_transition` | the records around the run's step, as the host read them before and after it (`state`) |

A field the run did not record is `unknown`, never `in` or `out`.

`test` reads a whole test run. `exunit` reads one test of it, by name or by its
`ac` tag, from the `test` check's `results`: the envelope
`AshAcceptance.ExUnitFormatter` writes. A test that was skipped, or that no
result names, is `unknown`.

```elixir
{:ok, results} = AshAcceptance.Checks.load(path)

"checks" => [%{"id" => "suite", "kind" => "test", "exit" => 0, "results" => results}]

%{"type" => "exunit", "suite" => "unit", "test" => "test/export_test.exs::writes a header"}
%{"type" => "exunit", "suite" => "unit", "ac" => "EXP-1/AC-2"}
```

The reason of a `probe` that did not hold quotes the end of what the probe
printed: at most 400 characters and 1,600 bytes, on one line, without control
or blank characters, labelled as untrusted program output. **Nothing is redacted.** The
excerpt is copied into the criterion's reasons, the review packet and whatever
the host builds from them, so a probe must not print a secret or personal data.
For a check whose content the agent must not see, put `"withhold_output" => true`
on the observation: the reason then says that the output is withheld, and the
verdict is the same. The run's `checks` and the check's atom still hold the
output, as evidence. A misspelling of the option, or the option on another kind,
is a problem of the criterion, which is then `insufficient`. Bytes that are not
valid UTF-8 are replaced with U+FFFD in the run and its atoms.

```elixir
%{"type" => "probe", "check" => "hidden-check", "withhold_output" => true}
```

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

## A mission's runs as compliance evidence

`AshAcceptance.MissionEvidence` makes one mission's decided runs an `ash_compliance` evidence producer, and
`AshAcceptance.MissionEvidence.Scheme` lets a control file name it as `mission:<goal item>`. This package does not
depend on `ash_compliance`: the generated module declares its behaviour when your application has it. The options
are in the module's documentation.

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

## Attesting a prose criterion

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

### Writing the entries: mix ash_acceptance.attest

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
