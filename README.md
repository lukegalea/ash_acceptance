# AshAcceptance

<!-- package-card:overview:start -->

Write acceptance criteria for an Ash application in the words its user journeys use, and see which the recorded runs meet. People review and sign the result.

- **Status:** early. 0.x and git only. The changelog marks 0.1.0 as unreleased.
- **On the [spectrum](https://github.com/lukegalea/ash_enterprise/blob/main/docs/manifesto/08-models-observe-declarations-decide.md#the-spectrum):** a typed, calibrated judgment. Plain checks decide what they can. A model answers the rest, and a person reviews it until a band table is certified.
- **Where it fits:** [the domain map](https://github.com/lukegalea/ash_enterprise/blob/main/docs/DOMAIN-MAP.md).

<!-- package-card:overview:end -->

## The idea in thirty seconds

A criterion says who does what, and what must then be seen. It uses the names your
[journeys](https://github.com/lukegalea/ash_journeys) use: persona roles, world fixtures, surfaces, table and row
action ids, and gettext msgids.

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
end
```

A criterion names no journey, and no journey names a criterion. `mix ash_acceptance.plan --check` works out which
journey steps can show each criterion from the words they share, without a browser. Recorded runs of those
journeys then give each criterion a verdict. Unknown is never a pass.

## Installation

Not on Hex. This package pins `ash_journeys` to one commit, so an application that declares journeys, which it must
to have any evidence, needs `override: true` on its own entry:

```elixir
{:ash_acceptance, github: "lukegalea/ash_acceptance"},
{:ash_journeys, github: "lukegalea/ash_journeys", override: true}
```

With the override you run the `ash_journeys` you locked, which may be newer than the pinned one this package's
tests use.

- Add `:ash_acceptance` to `import_deps` in `.formatter.exs`, so the DSL is written without parentheses.
- Elixir `~> 1.18`; CI runs 1.20.4 with OTP 27.3.4. This package needs no database.
- `ash_rules`, `req` (for the model adapters) and `ash_paper` (for the PDF packet) are optional. `ash_paper` is
  pinned to a commit, the same one `ash_journeys` pins; declaring another needs `override: true` too.

## Works with

<!-- package-card:works-with:start -->

| With | You get | How it arrives | Where they join |
|---|---|---|---|
| `ash_journeys` | Criteria use the journeys' own names, and recorded journey runs are the evidence. | required dependency | [code](lib/ash_acceptance/journeys.ex) |
| `ash_rules` | The deterministic facts are sorted into in, out and unknown by ash_rules. | optional dependency | [code](lib/ash_acceptance/rules.ex) |
| `req` | The shipped model adapters can call your endpoints. | optional dependency | [code](lib/ash_acceptance/adapters/http.ex) |
| `ash_paper` | The review packet is also written as a PDF that is read back. | optional dependency | [code](lib/ash_acceptance/packet/paper.ex) |
| `ash_judgments` | The judge ledger takes the field names of an ash_judgments ledger, so yours can record each model answer. | joined by the host, or by the other package | [code](lib/ash_acceptance/ledger.ex) |
| `ash_compliance` | A mission's decided runs become evidence for a control. | joined by the host, or by the other package | [code](lib/ash_acceptance/mission_evidence.ex) |

<!-- package-card:works-with:end -->

## What it adds

<!-- package-card:surfaces:start -->

| Surface | Kind |
|---|---|
| [`use AshAcceptance.Spec`](lib/ash_acceptance/spec.ex) | DSL: items and criteria |
| [`mix ash_acceptance.plan`, `.lock`, `.export`](lib/mix/tasks/ash_acceptance.plan.ex) | tasks: checks that need no browser and no model |
| [`AshAcceptance.Compile.run/4`](lib/ash_acceptance/compile.ex) | function: recorded runs to verdicts |
| [`AshAcceptance.Gate`, `Certification`](lib/ash_acceptance/certification.ex) | release gate and signed statements |
| [`mix ash_acceptance.packet`, `.chain`](lib/mix/tasks/ash_acceptance.packet.ex) | tasks: review packet and hash chain |
| [`Judge.Embedder`, `Reranker`, `Decider`, `Verdicter`](lib/ash_acceptance/judge/verdicter.ex) | behaviours for your own models |

<!-- package-card:surfaces:end -->

## See it working

<!-- package-card:journeys:start -->

- [Check an agent's mission](https://github.com/lukegalea/ash_enterprise/blob/main/docs/journeys/en/check_an_agents_mission.md)

A worked example that CI runs: [`test/ash_acceptance/compile_test.exs`](test/ash_acceptance/compile_test.exs).

<!-- package-card:journeys:end -->

[`examples/packet.html`](examples/packet.html) is an example review packet, with its
[manifest](examples/packet.json) and [candidate](examples/candidate.json).

## What it does not do

<!-- package-card:limits:start -->

- It runs no browser. Evidence comes from runs that `ash_browser_tests` or your own runner records.
- Journeys declare no stacks yet, so a criterion with `across stacks:` reports every stack missing.
- A judged result stays `review` until a person certifies a band table.
- A judge that is unavailable stops the compile. Nothing falls back.
- You supply the model endpoints and the ledger, and you decide who may attest or sign.
- The hash chain shows tampering only when its head is anchored somewhere else.

<!-- package-card:limits:end -->

## Guides

- [Criteria](documentation/topics/criteria.md): every field and observation, compile checks, the plan, the lock and
  the `.sdlc` export.
- [Evidence and verdicts](documentation/topics/evidence-and-verdicts.md): runs, facts, agent runs, evidence
  records and attestations.
- [The judge](documentation/topics/judge.md): adapters, configuration and when it stops.
- [Certifying](documentation/topics/certifying.md): review, signatures, band tables, the packet and the chain.
- [Usage rules](usage-rules.md): short rules for people and coding agents.
- [Changelog](CHANGELOG.md).

## Development

```sh
mix deps.get
mix test
```

CI also checks formatting, the Spark formatter and warnings as errors; see
[the workflow](.github/workflows/ci.yml). Tests tagged `:live` call a real model endpoint and are excluded by
default.

### Independent review

The `independent-review` check needs a review of exactly the pull request's head commit, by a person or a session that
did not write the change. It is recorded as a comment on the pull request by the repository owner's account, and the
comment's first line is exactly one of:

```
Independent review at <40-character sha>: pass
Independent review at <40-character sha>: changes needed
```

The sha is the full one of the head commit that was reviewed (`gh pr view <n> --json headRefOid`). Nothing else may
be on that line: no bold, quote, code block or short sha. What was checked goes below it. The status is pending until
there is a `pass` for the head commit, pending again after every push, and red after a later `changes needed`. A new
`pass` comment turns it green again; an edited or deleted comment is read again. A pull request that holds only
Dependabot's own commits, committed and signed by GitHub with no co-author, needs no review, unless it changes the
check's own workflow or script.

It stops accidents, not someone determined: whoever can comment as the owner can record a review that never happened.

- **Pull requests opened before the check existed** have no status until their next push or comment. Recording the
  review is enough.
- **A pull request from a fork, or with a merge conflict,** has no status after a push until there is a comment: GitHub
  gives the first a token that can only read, and runs nothing for the second. For a pull request
  from a fork, comment first: the status is set by a comment. Recording the review is enough.
- **A pull request moved to another base branch needs a new review,** of the same commit against the new base. The
  status belongs to the commit and does not change by itself, so do not merge on the old one.
- **`gh pr checks --watch` waits for the review too.** To wait for CI alone, use `gh run watch <run-id>`.
- **The status is `error`, or does not change after a comment.** Look at the newest run
  (`gh run list --workflow independent-review.yml`) and run it again (`gh run rerun <run-id>`). It reads the head commit
  and the comments afresh. A rerun uses the version of the check it first ran with; a new comment uses the one on `main`.
- **The check itself is broken.** Its script runs from `main`, so a pull request that fixes it cannot turn itself green. The
  owner takes `independent-review` off the required checks, the fix is reviewed and merged, and the owner puts it back.
  The required checks are in the repository's `main-guard` ruleset:

  ```bash
  # Take it off, saving the ruleset as it is now. Note the file's name, in case the shell is closed:
  saved="$(mktemp)" && echo "$saved"
  gh api repos/lukegalea/ash_acceptance/rulesets/29734750 \
    --jq '{name, target, enforcement, conditions, bypass_actors, rules}' > "$saved"
  jq '(.rules[] | select(.type == "required_status_checks").parameters.required_status_checks)
      |= map(select(.context != "independent-review"))' "$saved" |
    gh api -X PUT repos/lukegalea/ash_acceptance/rulesets/29734750 --input -
  # Put it back. This writes the whole ruleset as it was saved, so it undoes changes made to it in between:
  gh api -X PUT repos/lukegalea/ash_acceptance/rulesets/29734750 --input "$saved" && rm "$saved"
  ```

The rules are at the top of `.github/independent-review/independent_review.py`. The same script and workflow are in
several repositories: change them together.

## Licence

MIT. See [LICENSE](LICENSE).
