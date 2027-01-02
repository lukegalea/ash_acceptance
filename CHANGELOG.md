# Changelog

## 0.1.0 (unreleased)

First version.
- Added `AshAcceptance.Adapters.ChatCompletions`: the judge's stages 3 and 4 on a hosted
  chat-completions model that gives no token log-probabilities. The model states its confidence;
  one that is not a number from 0 to 1 is a bad response. So is an answer that was refused, is not
  finished, or names neither the configured model nor one of the host's `answer_models`. Its
  identity names the instrument (`"chat-completions"`), the `answer_models`, and the endpoint, by
  the host's `endpoint` label or a hash, never the URL.
- A certified band table can name the `instrument` it was certified with
  (`mix ash_acceptance.bands --instrument I`) and covers only that one: a compile under a table for
  another instrument refuses, and an agent run's judged criterion is `review`. A table without one
  keeps working for adapters that name none, with the same record and digests, and covers nothing
  else. `drop_at` drops an answer of an adapter that names an instrument only under a table that
  covers it.
- `AshAcceptance.AgentRun.Judged` also admits nothing under a table whose `family` is not the
  judge's model, and needs a judge that is `Judge.ready/1`, whatever the table names: a table
  without a family or an instrument covers nothing else.
- In `ChatCompletions`, `Vllm` and `Splash`, a failing request function is an error of that
  decision. A stopped judge's reason names the type of an unexpected value and does not quote
  it. A ledger's error is named the same way, unless its reason is an atom (`:enospc`), which is
  shown. A component's error whose detail is not text is named by its type too: an atom, a number
  or a charlist was shown as text before, and a tuple or a map raised. So is the detail of an
  `AshAcceptance.Judge.Stop` the component built itself.
- A component or ledger whose `configure/1` throws, exits, or answers something other than
  `{:ok, config}` or `{:error, {reason, detail}}` stops the load with `invalid_config`, and the
  reason names the answer's type; it raised, quoting the answer, which can hold a key.
- A ledger entry names the `instrument` of the component that answered, when its identity names
  one. An entry of a component that names none is unchanged, and has no such key; no candidate
  changes. **A host that checks an entry's keys must accept `instrument`, and its absence, before
  it takes this version with an adapter that names one** (`ChatCompletions`).
- `ChatCompletions`, `Vllm` and `Splash` refuse a base URL without `http://` or `https://`.
- A loaded judge's configuration is redacted when inspected.
- The `extra` of `verdict_opts` may not name `model` or `messages`.
- `AgentRun.new/1` refuses a map with two keys that differ only in bytes that are not valid UTF-8;
  it merged them. The check for a misspelt `withhold_output` accepts `with_output` and
  `threshold_output`, and finds `hide_output` and `output_withheld`.
- A failed `probe`'s reason quotes the end of its output as one line between quotation marks,
  labelled as untrusted program output, without control, format or blank characters, as valid
  UTF-8, and bounded at 1,600 bytes as well as 400 characters. Double quotation marks in it, curly
  and full-width ones too, are escaped. The output is not redacted: it reaches the
  criterion's reasons and the review packet. `"withhold_output" => true` on the observation keeps
  the output, and the text `output_includes` looks for, out of the reason; the verdict is the same.
  A misspelling of it, or `withhold_output` on another kind, is a problem of the criterion.
- Fixed: a recorded byte that is not valid UTF-8 (in a check's output, say) made
  `AgentRun.Criterion.verdict/2` raise. It is now replaced with U+FFFD in the run and its atoms;
  the digests of valid text are unchanged.
- Each ask of a stage-4 verdict records `system`, the system text it was sent (`"journey"` or
  `"agent"`), in the result's `asks` and the ledger entry's.
- Fixed: a `text` observation with `excludes` checked only that list, so a criterion was `met`
  over a screen showing none of its `includes` or `includes_all` values; and `includes` hid
  `includes_all`. Every list given is now checked: one that fails is `out`, and `in` needs all of
  them. No declaration or hash changes; a criterion that combines lists can now compile to
  another verdict.
- Fixed: `AshAcceptance.ExUnitFormatter` wrote every passing test as `skipped` (ExUnit's state
  for a test that passed is `nil`), so a `check:` criterion read from its file was
  `insufficient` and never `met`. A passing test is now `passed`; a failed, skipped, excluded or
  never-run one is recorded as before.
- An agent-run criterion can name one ExUnit test: the observation `exunit` (`suite`, and
  `test` as `file::test name` or `ac`, the test's tag) reads the `results` of the run's `test`
  checks, the envelope `AshAcceptance.ExUnitFormatter` writes, with `AshAcceptance.Checks`'s own
  matching. A failed match is `out`; a skipped one, none at all, results that cannot be read, or
  a check that exited non-zero with no failed test in its results is `unknown`. Existing
  observations read as before, and a check with no `results` keeps its digest.
- A certified band table states the minimum verdict confidence it admits at, `min_confidence`
  (a number greater than 0 and at most 1; `mix ash_acceptance.bands --min-confidence P`,
  required, with no default). A `supports` or `contradicts` below it, or whose confidence is
  missing or not a number from 0 to 1, is `review`, and the criterion's reasons and the review
  item say why; before, a certified table admitted a verdict at any confidence. A table file
  without a minimum refuses; a configured `%Bands{}` without one admits nothing. The minimum is
  recorded with the table (`band_table_certification`), so it is in the candidate's digest and
  the signed statement. `AshAcceptance.Judge.Verdicter` may answer `confidence:`, recorded on
  the result, its asks and the ledger entry; `AshAcceptance.Adapters.Vllm` answers none, so its
  verdicts always go to a person. `AshAcceptance.Bands.band/5` takes `confidence:` and answers
  `{band, version, why}`. With no certified table, banding is unchanged.
- Agent runs record the state around their step: `AshAcceptance.AgentRun`'s `state`, the
  host's `before` and `after` snapshots, each a map of a record's source key to its attributes
  (`AgentRun.Records.from_records/4` takes `state:`). Three deterministic observations compare
  them: `state_unchanged` (every record `keys` selects, or every record, is the same after the
  step), `state_count_delta` (the selected records number exactly `delta` more, or fewer) and
  `state_transition` (record `key`'s `attribute` went from `from` to `to`). Records are
  selected by key (a key, or a prefix ending in `*`), never by a resource name. A snapshot not
  recorded or not readable is `unknown`, and so is a comparison over nothing: a selection with
  no record on either side, a delta of 0 over no records, a transition of a key in neither
  snapshot or of an attribute a side does not hold. Each snapshot is an atom (`state.before`,
  `state.after`, kind `:state`) that the facts cite; it is not shown to the prose judge. A run
  with no `state` writes no `state` key, so its JSON and digest are unchanged.
- `AshAcceptance.Adapters.Vllm` takes `verdict_opts` (`max_tokens`, `extra`),
  passed to `OpenAICompatible.verdict/3`, so `config :ash_acceptance, :judge` can turn reasoning
  off for a verdicter served by an OpenAI-compatible router: `verdict_opts: [max_tokens: 1024,
  extra: %{"reasoning" => %{"effort" => "none"}}]`. Without it, a model that reasons by default
  (Claude over OpenRouter) spends the 600-token budget on its reasoning and the verdict stops
  `bad_response: the chat response has no message content`. Options that are not these, or not
  a positive integer (`max_tokens`) or a map that encodes as JSON (`extra`), are
  `invalid_config` at load (`attempts` names the judge's `verdict_attempts`, below).
  `OpenAICompatible.verdict_options/1` is the check. `Vllm.identity/1`
  records the effective options, every default spelled out
  (`OpenAICompatible.effective_verdict_options/1`), as JSON under `"verdict_opts"`, e.g.
  `{"extra":{},"max_tokens":600}` with none set: two configurations that ask
  differently record different `components` in `Judge.versions/1`, and a certification made
  under one does not pass the version check of a candidate compiled under the other. Every
  `Vllm` component, the decider too, now has this key, so its identity differs from before.
- The cascade asks a malformed stage-4 verdict again, for every verdicter (the package's
  adapters and a host's own), up to the judge's `verdict_attempts` asks in all (3; 1 never asks
  again; each ask is its own `Judge.call/3` with its own `timeout_ms`) (#49). Malformed, by
  kind: `unparsable` (the verdicter answers `bad_response`, or a verdict outside
  `Verdicter.verdicts/0` or lacking a field), `uncited` (a `supports` or `contradicts` citing no
  atom), `outside_shortlist` (a citation of an id not in the shortlist), `blank_reason`,
  `placeholder_reason` (the reason, trimmed of spaces, punctuation and case, is nothing or one
  of `Cascade.placeholder_words/0`: `placeholder`, `reason`, `string`, `text`, `n/a`, ...: a
  model echoing its schema, as a ceremony's `insufficient: placeholder` did) and
  `short_reason` (a `supports` or `contradicts` shorter than the judge's
  `verdict_min_reason`, 12 characters; a short `insufficient`, "None found.", is an answer).
  The ask again carries the rules the answer broke in the request's `"rules"`
  (`Prompts.verdict/3`), which `OpenAICompatible.verdict_body/3` spells out after the
  shortlist. A well-formed answer is used as it is: an `insufficient` with a real reason is
  never asked again. A verdict never improves across asks (`contradicts` over `insufficient`
  over `supports`): an earlier `contradicts` citing shortlisted atoms is kept over a later
  `supports` or `insufficient`, and an earlier `contradicts` citing nothing usable, or an
  `insufficient` malformed for more than its reason, holds the result at `insufficient`; the
  reason names the ask kept and the answer it was kept over. Still malformed at the last ask,
  an `unparsable` answer stops the compile (`bad_response`, its detail naming the asks), a
  `contradicts` citing shortlisted atoms stays `contradicts` (`contradiction asserted without
  a usable reason (placeholder_reason) in 3 asks: "placeholder"`), and any other is
  `insufficient`, even a `supports` citing atoms (`no usable reason in 3 asks
  (placeholder_reason): "placeholder"`). A `contradicts` kept either way is banded `review`,
  never admitted, so a person decides it. A contradiction the model asserted without a usable
  citation (none, or one wholly or partly outside the shortlist), at the last ask or an earlier
  one, settles to `insufficient` with `model_verdict` `contradicts`
  (`Cascade.unanchored_contradiction?/1`) and a reason saying so (`contradiction asserted
  without a usable citation ...`). Before, a contradiction search read such a result as none
  found and the criterion could be `met`; now `Verdict` and `Review.items/1` make it a review
  item and the criterion `review` (only for a result that records its `asks`: a candidate
  compiled before keeps its verdicts and review items). On a judged observation it makes the
  criterion `insufficient`, as before, with no review item. A reason of invisible format characters (a zero-width
  space) is blank. Every ask is recorded: a stage-4 result (in
  `candidate.json`) and its ledger entry (`ledger.jsonl`) carry `attempts` and `asks` (each
  ask's `verdict`, `cited_ids`, `reason` and `malformed` kinds, in order), and a criterion's
  reason that names a judged result or a contradiction (review, insufficient, not met) says
  `(verdict after N asks)` when it took more than one; the packet shows those reasons, and the
  asks themselves are in the ledger and the candidate (the packet does not read the ledger).
  `verdict_attempts` and `verdict_min_reason` must be positive integers
  (`invalid_config` at load) and are recorded in `Judge.versions/1`'s `settings`.
  `OpenAICompatible.verdict/3` now asks once; its `attempts` option is gone (a host that set
  `verdict_opts: [attempts: n]` sets `verdict_attempts: n` on the judge).
  The four rules are `AshAcceptance.Cascade.Prompts.verdict_rules/0` (`cite`, `shortlist`,
  `reason`, `json`) and are part of the verdict prompt version, now `verdict-v3`:
  `Prompts.versions()["verdict"]` is the SHA-256 of the system text, the rules and
  `verdict-v3`. The ledger's `prompt_version` of a verdict and the `prompts` of
  `Judge.versions/1` change with it, so a certification made under an earlier version no longer
  matches a candidate compiled now (`it does not name the candidate's model, prompt and
  band-table versions`): recompile and certify again. That is intended, a changed prompt
  invalidates what was certified under the old one. A first ask's request and body are the same
  as before, byte for byte; only a malformed answer is asked again.
- `untranslated :none, except: ["Coverage", "Notice"]` leaves the listed msgids (matched
  verbatim) out of what counts as untranslated, for that observation only: text a user wrote
  that happens to equal a catalog msgid, shown as it is. `except:` must be a non-empty list of
  distinct, non-empty strings, or the module does not compile. Matching is by text, so every
  occurrence of a listed string on the screens the observation reads is exempt, interface text
  with the same wording included: the check cannot tell them apart. The exemption is visible:
  the criterion's reasons and the packet list the exempted strings ("exempted by the spec's
  except: list; matches by text, ..."), the fact's reason and `Fact.exempted` name them per
  step, and the candidate records them (`exemptions`). A listed string that exempted no
  untranslated string on any step the observation was read on (never shown, not a msgid, or
  already translated) is a stale exemption: it is named in the reasons and makes the criterion
  `insufficient` (the verdict for a check that could not be evaluated) rather than `met`.
  Without `except:` nothing changes: a criterion's IR, hash, facts and candidate are as before.
- `mix ash_acceptance.certify --bands PATH` (and `Certify.compile/2`'s `bands:`, a path or an
  `AshAcceptance.Bands`) hands the judge the band table a person certified, in place of any
  configured `band_table`; before, a certifying run could only take its table from
  `config :ash_acceptance, :judge`, so a table certified for one ceremony could not be named for
  it. A file that does not read, names another key or a key twice, lacks `version`,
  `certified_by` or `family`, or has a `certified_at` that does not read or is later than the
  compile's now, refuses the compile and nothing is written; so does a value with a control
  character, a version or family with a space, a `certified_at` outside
  `YYYY-MM-DDTHH:MM:SS(Z|±HH:MM)` or before year 1, and a `%Bands{}` struct that breaks the
  same rules. A certified table's `family` must be the judge's decider and verdicter model
  (identity `"model"`), checked after `Judge.ready/1` and before anything is judged or
  recorded (`Bands.judged_by_family/2`); this applies to a configured table too, so a
  configured table must now name its `family`. The table is recorded in the
  candidate (`versions.judge.band_table_certification`: version, certified_by, certified_at,
  family), printed by the task, shown in the packet (and its manifest's `band_table`), and named
  by the certification statement (`bandTableCertification`, checked by `verify_statement/3`).
- `mix ash_acceptance.bands --version V --by NAME --family F [--at ISO8601] --out FILE` writes
  that file atomically, replacing it; a blank field or a bad or future `--at` refuses, and
  nothing is written; a write that fails (an `--out` that is a directory) refuses with why and
  leaves no temporary file. `AshAcceptance.Bands.load/2`, `from_json/2`, `record/1` and
  `to_json/1` are the reader and writer both use.
- The packet names a candidate's table by version alone when the candidate predates the
  recorded certification.
- `AshAcceptance.Bands.certified?/1` no longer counts a whitespace-only `version` or
  `certified_by` as naming one.
- `mix ash_acceptance.attest CRITERION_ID --by NAME [--at ISO8601] --out FILE [--specs M1,M2]`
  writes the attestation entry for a declared `attested` criterion as it stands now — attester,
  the criterion's current version and `Compile.wording_hash/1` of its current wording — merging
  into `--out` atomically and keeping the other criteria's entries. An unknown id, a criterion
  not declared `attested by:`, a retired criterion, a blank attester, a `--at` that is not
  ISO8601 and an `--out` file that does not read each refuse, and nothing is written. The file
  it reads may not name a criterion twice.
- `use AshAcceptance.Spec, gettext_locales: [fr: "fr_CA"]` maps a run's locale to the catalog it
  is filed in, as `use AshJourneys.Journeys`' option of the same name does (an atom key and a
  string value, else the spec does not compile; each target must be a locale the backend's
  catalogs hold and not its source locale, a verifier error otherwise). Before, a run in `fr`
  against catalogs filed as `fr_CA` read every `t(msgid)` as having no translation (`unknown`),
  and `untranslated` found nothing untranslated in a locale the catalogs do not hold: a
  vacuous `in`. That locale is now `unknown` for `untranslated` (the criterion is
  `insufficient`). Reasons name the catalog locale read ("fr (catalog fr_CA)").
- `untranslated` counts a msgid whose `msgstr` is missing or empty as untranslated, as the
  catalog's moduledoc always said: a `for` filter dropped them, so an untranslated string with
  an empty `msgstr`, shown in English, read as `in`.
- A msgid with more than one translation by context (`msgctxt`), or a context left
  untranslated, is `unknown` for `t(msgid)` (the catalog was keyed by msgid, and the last
  context in the file won); `untranslated` counts it unless some context translates it as
  itself.
- A step that goes on past the interaction an observe block observes after is no longer read as
  that screen. The step's snapshot is taken when the step ends: a step that searched and then
  clicked through to a record was read as the search's results, which gave false `out` facts
  (and could give false `in` ones). Now:
  - the act and each `after` interaction are still the first match, in order, and an `after`
    interaction is matched only in a step taken as the criterion's role (before, another
    persona's later step could be the one read);
  - a block reads a step that "ends on its screen" when the last interaction the step performs
    is the block's last one (the act, with no `after`; a later repeat of it counts, and is
    checked as performed too: `open, fill, open` with the second `open` failed is `out`);
  - in a step that goes on, a failed act or `after` interaction is still `out`, but `rows`,
    `cell`, `text` and `untranslated` are `unknown` there, and the block's `judged`
    observations are not asked over that step's atoms (a locale whose steps all go on is
    `insufficient` for them). Expectation-backed observations are unaffected;
  - such a step is, for the rest of the compile, any other step of its surface: the
    `untranslated` contradiction search and the judge's contradiction search read it, so
    untranslated text on it is still `not_met`;
  - accepted limit: for `rows`, `cell` and `text`, a contradiction that shows only on the
    snapshot of a step that goes on is not seen, and another run that ends on the screen and
    passes makes the criterion `met`. That snapshot cannot be told from the false `out` this
    removes. The same holds for a step whose closing repeat (or `after` interaction) was never
    attempted: its observations are `unknown`, and a clean run makes the criterion `met`; such
    a step, like one that goes on, is read by the contradiction searches and not by the judge
    for the block (untranslated text on it is still `not_met`);
  - the plan reports, per candidate and block, the step read and whether it ends on the
    block's screen (`reads`, `ends_step`), and its format is 2 (`Plan.plan_format/0`, the
    candidate's `versions.plan_format`), so candidates compiled under the old rule are told
    apart;
  - a plan whose blocks are each located after some candidate, but none after all, is
    `unreachable` (`missing after`), where it raised before.
- `mix ash_acceptance.certify --world MODULE` passes the host's `AshAcceptance.Evidence.World`
  through to the compile (`Certify.compile/2`'s `world:` already took it; the task had no way
  to name one, so a certifying run from the task read every fixture as unknown and every
  criterion observing one was `insufficient`). A module that is not loaded or does not define
  `row/2` and `attribute/4` and declare the behaviour refuses the compile before anything is
  written. The candidate's `versions` name the world (`"world"`, `nil` when none was given):
  another world can place fixtures elsewhere and give other facts over the same runs.
- `mix ash_acceptance.certify --attestations PATH` and `Certify.compile/2`'s `attestations:`
  (a path or a map) take that file: an attested criterion whose attestation applies is
  `attested`, with the attestation recorded in the candidate; one set aside is `insufficient`
  with the reason. A file that does not read refuses the compile and nothing is written.
- A declared `attested` criterion's attestation is now bound like a prose one: it must name
  who attests, the criterion's `version` and its wording's `wording_hash`, and may name an
  `at` — which must read as ISO8601 and be no later than the compile. Anything else is set
  aside with the reason, and the criterion stays `insufficient`. Prose attestations are
  held to the same time rules: a prose attestation that does not apply no longer reads as
  settled, so a compile that would have judged it still needs its judge. The old
  date-only example (`%{"by" => "qa", "at" => "2026-12-01"}` with no version or wording
  hash) is now set aside.
- Host check criteria (`check suite:`) backed by recorded ExUnit formatter output,
  and criterion `procedure:` steps exported with generated `.sdlc` YAML. A missing
  check result is `insufficient`; a failure is `not_met`.
- `request`/`served` observations accept `within:` bounds using captured browser
  duration or the backend span duration. Missing timing is `unknown`.
- `AshAcceptance.Packet` builds a self-contained HTML ceremony packet with all
  criteria, recorded first-attempt runs, inline figures and optional trace links.
  Optional ash_paper rendering produces a PDF that must pass read-back.
  The raster budget is 20 million pixels per figure so full-page captures remain renderable.
- `AshAcceptance.Chain` links signed in-toto statements and packet digests with
  canonical SHA-256 entries; its head must be anchored externally (protected Git
  history and GitHub artifact attestation), not treated as a signature by itself.
  `mix ash_acceptance.chain --verify PATH --packet packet.json` checks the downloaded candidate and packet bytes against
  the latest chain entry; bare `--verify` remains a structural check for the pre-certification run.
- `acknowledged within:` reads the runner's optional step `ack_ms` from action dispatch to first
  visible feedback. Missing timing is `unknown` and cannot clear the criterion.
- `AshAcceptance.Certify.compile/2` and `mix ash_acceptance.certify` compile recorded runs for one full
  source tree, refuse unreadable manifests/checks, keep only the candidate's used run files, and write
  `candidate.json` beside an append-only `FileLedger`. A failed ledger write stops the compile.
- Criteria may declare `not_met:` to preserve coverage limitations in generated YAML and both
  review-packet formats without changing the criterion's verdict.

- More than one app: a spec gives `apps:` and `default_app:` (as the journeys
  do) instead of `surfaces:`; a criterion names the app its act is in with
  `app`, and an observe block the app it observes in with `observe app:`. The
  IR records an app only where it is not the default (a block's, where it is
  not its criterion's), so a spec about one app keeps its hashes. The plan
  matches only steps walking the criterion's app, and `after:` interactions
  only in the block's app; a criterion whose act is only performed in another
  app is `unreachable` on the `app` dimension. Atoms of a step in another app
  carry its `app` in their address, and each fact names the app of the step it
  read. DOM interactions (`click`, `select`, and `fill` on a surface not drawn
  with A2UI) are in the vocabulary; `await` is not an interaction.
- `request` (the step sent a request and it was answered: decided by the
  browser's capture), `served` (the app's backend handled it: decided only by
  the span the backend recorded for the request in the request's own trace,
  never by the capture alone, so a capture-only `served` is `unknown`), and
  `visible` (a bound record became visible to the step's app within a bound,
  as the step's `await` measured it; a timed-out, failed or unrecorded await
  is `unknown`). A run whose evidence step recorded an await that did not see
  its record within its bound is not evidence (`await_not_visible`). Needs
  ash_journeys with requests' `trace_id` and `server` span (1554c7e).

- Deterministic criteria: `deterministic true` on a criterion declares it
  decided by its deterministic observations alone. It may have no `judged`
  observation and must observe (both refused at compile time), the judge does
  not search for a contradiction of it, and its `met` reason says so. The IR
  carries `"deterministic" => true` only when set, so other criteria keep
  their hashes. `Compile.run/4` loads and readies the judge only when some
  criterion is asked of it; otherwise `judge:` may be `nil` and the
  candidate's `versions` name no judge.

Require ash 3.39.1 and update dependencies so `mix hex.audit` is clean: ash (EEF-CVE-2026-126333, EEF-CVE-2026-135701, EEF-CVE-2026-137159, EEF-CVE-2026-140867) and EEF-CVE-2026-140436.

- Evidence records that are not runs: `AshAcceptance.EvidenceRecord` (an id,
  a source, an observed-at time, a validity window and fields; `freshness/2`,
  `digest/1`, `uri/1`, `atom/1`), the `EvidenceRecord.Source` behaviour, the
  observations `fresh`, `present`, `field_equals` and `field_matches`
  (`EvidenceRecord.Observe`: stale or missing evidence is `unknown`, never
  `in`), and `EvidenceRecord.Criterion` with `Verdict.evidence_records/1`.
  `Compile.run/4` takes `record_criteria:`, `evidence_records:` and `now:`;
  prose criteria are judged over evidence records too. A certification
  statement names each record by URI and digest, and `verify_statement/3`
  checks it when given. No new dependency.

- A declared `attested` criterion is settled only by an attestation that
  names its attester (`"by"`, written text) and, when it names a
  `"version"`, is for the criterion's version. An attestation with no or a
  blank attester, a version that is not a number or another version, or one
  that is not a map, is set aside with the reason, and the criterion stays
  `insufficient`. Before, any non-empty map settled it.

- Attested prose criteria: `Compile.run/4`'s `attestations:` applies to prose
  criteria too. An attestation bound to the criterion's `version` and
  `Compile.wording_hash/1` of its wording makes it kind `attested`, verdict
  `attested`, unjudged; one that names no attester or is for another version
  or other wording is set aside, with the reason. The certification statement
  lists attested prose criteria with their attesters (`attestations`), and
  `verify_statement/3` checks them.

- Agent runs as evidence:
  - `AshAcceptance.AgentRun`: one agent run, normalized (absent is not empty);
    `AgentRun.Source`, the behaviour a host reads its runs through, and
    `AgentRun.Records`, which reads rows shaped as a run, its steps and its
    invocations, with no dependency on an agent runtime.
  - `AgentRun.Observe`: deterministic observation kinds over a run (the calls,
    effects, approvals, budget and answer, and the code kinds `compile`,
    `test`, `probe`, `locator` and `footprint`), into facts `in`, `out` or
    `unknown`. `AgentRun.Atoms`: a run's addressed atoms.
  - `AgentRun.Criterion`: agent-run criteria as data, and the pure
    `verdict/2` a done-condition calls. `Verdict.agent/1` is new.
  - `Compile.run/4` takes `agent:` and `agent_runs:`; prose criteria are judged
    over agent atoms too. A certification statement names an agent run's
    record, and `verify_statement/3` checks it when given.
  - The prose-only candidate: a compile with no run. A prose criterion with no
    evidence atom is now `insufficient`, not `review`, and has no review item.

- Certifying a candidate:
  - `AshAcceptance.Candidate` is format 2: it carries the atoms its criteria
    cite (`atoms`), and `verify/1` checks each atom's digest and every
    criterion's evidence against them. `Candidate.evidence/1` is new.
    `Evidence.Atom.json_digest/1` is new; an atom's digest is unchanged.
  - `AshAcceptance.Review`: review items, decisions and effective verdicts.
  - `AshAcceptance.Certification`: waivers, two-person signing, state, the
    in-toto statement (a SLSA Verification Summary) and its verifier, and the
    release gate.
  - `AshAcceptance.Gate.assess/2` and `Gate.written?/1` are new; `check/2` is
    unchanged.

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
