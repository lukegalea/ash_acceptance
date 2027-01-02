# The judge

[Back to the README](../../README.md)

## Configuring the judge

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
| `Vllm` | decider, verdicter | `/v1/chat/completions` with top-20 logprobs, renormalised over the option letters, criterion first. The same verdict; `verdict_opts` (`max_tokens`, `extra`) shape it, e.g. reasoning off over a router |
| `ChatCompletions` | decider, verdicter | `/v1/chat/completions` of a hosted model without log-probabilities: a `json_schema` decision with the confidence the model states, and the same verdict |
| `Voyage` | embedder, reranker | `/v1/embeddings` and `/v1/rerank` |

The `extra` of `verdict_opts` is recorded in the judge's identity: put no secret
in it. It may not name `model` or `messages`.

### Chat completions: the limits

A confidence that a model states is its own number, not a measurement. So
`AshAcceptance.Adapters.ChatCompletions` names its instrument,
`"chat-completions"`, in its identity, and only a band table certified for that
instrument covers it ([certifying](certifying.md)). Under no such table:

* `drop_at` drops nothing, so more atoms reach stage 4;
* every judged result is `review`. Its verdicts carry no confidence, so they
  stay `review` under a table too.

A confidence that is not a number from 0 to 1 stops the judge as a bad
response. So does an answer that the model refused, did not finish
(`finish_reason` other than `stop`), or that names a model the host did not
configure. `extra` goes into the requests of both stages.

Some endpoints list an alias and answer with a dated id. Name each id you accept:
`model: "m-latest", answer_models: ["m-2027-01-01"]`. The list is recorded in the
identity. A band table's `family` is still the configured id, so a changed list
needs a new certification.

The identity also names the endpoint: the host's label (`endpoint: "eu-gateway"`),
or a SHA-256 of the base URL. It never holds the URL.

A host's own adapter whose confidence is stated by the model should name an
`"instrument"` in its identity too.

The base URL of `Splash`, `Vllm` and `ChatCompletions` must start with `http://` or
`https://`. In all three a failing request function is an error of that decision: the
judge stops, and the reason names the kind of failure, not what was sent or answered.
This does not cover a process that a host's own `http` function links to itself: its
crash still ends the caller, so start it unlinked.

A host writes its own module for any behaviour these do not cover:
`AshAcceptance.Judge.Embedder`, `Reranker`, `Decider`, `Verdicter`, plus
`AshAcceptance.Judge.Component` and `AshAcceptance.Ledger`.

The cascade, not the adapter, asks a malformed verdict again, so a host's own
verdicter gets it too: `verdict_attempts` (asks in all, 3) and
`verdict_min_reason` (characters, 12) are judge settings beside `timeout_ms`.
A verdicter should spell out the request's `"rules"` after the shortlist; one
that ignores them is still asked again, with the same words.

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

**Where evidence goes is your configuration.** The package names no endpoint. Each host's configuration sends that
host's evidence only to the inference it names.

Voyage receives the claim and the text of the atoms that stage 0 matched. It
never receives a manifest or a figure's image.

CI runs every test with stubbed components. A live smoke test of the Splash
adapter is tagged `:live` and is excluded by default. Run it by hand, with the
endpoint's environment variables set:
`mix test --only live test/live`.
