# Certifying

[Back to the README](../../README.md)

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

## Certifying the band table: mix ash_acceptance.bands

A judged result is `review` until a person certifies a band table
(`AshAcceptance.Bands`): then a stage-4 `supports` or `contradicts` citing a
shortlisted atom, at a confidence of the table's `min_confidence` or more, is
admitted as a fact, unless stage 3 answered the opposite for a cited atom at
0.5 or more. A verdict below the minimum, or whose confidence is missing or is
not a number from 0 to 1, goes to a person, and its reason says so. A prose criterion's results stay `review`
under any table. The person who certifies it writes the table as a file:

```
mix ash_acceptance.bands --version V --by NAME --family F [--instrument I] --min-confidence P [--at ISO8601] --out FILE
```

and a certifying run names it:

```
mix ash_acceptance.certify RUNS_DIR ... --bands FILE
```

The file is exactly
`{"version", "certified_by", "certified_at", "family", "instrument", "min_confidence"}`
(`certified_at` and `instrument` optional). `min_confidence` is a number greater than 0 and at
most 1. It comes from the certification: the package has no default and suggests
none, a file without one refuses, and a configured `%Bands{}` without one admits
nothing. The confidence it is compared with is the one the verdicter answers
(`AshAcceptance.Judge.Verdicter`). The package's own
`AshAcceptance.Adapters.Vllm` answers none, so under it every judged result
stays `review`, whatever the table. `version` and `family` are one word each,
`certified_by` one line of text with no control character, `certified_at` an
ISO8601 time (`YYYY-MM-DDTHH:MM:SS` with `Z` or an offset) no later than now.
`family` is the model id the judge's decider and verdicter report as their
identity `"model"`: a table certified for another family refuses the compile
once the judge has read its identities, before anything is judged. `instrument`
is the `"instrument"` those identities name, one word: how the model's confidence
was read. A table covers only the instrument it was certified with. One that
names none covers only adapters that name none (`Splash`, `Vllm`): an existing
table keeps working with them, with the same record and digests, and needs a new
certification for any other. A file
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
judged results, and at which minimum confidence. A table changed after that
(its minimum too) makes another candidate, which the signatures and the
statement do not cover. Like `--by` on an attestation, `certified_by` is free text:
who may certify a table is decided by the flow that produces the file.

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
