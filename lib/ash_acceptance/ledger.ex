defmodule AshAcceptance.Ledger do
  @moduledoc """
  Where every stage-3 decision and stage-4 verdict is recorded, before it is
  used: a model answer that is not recorded is a rumour.

  The host implements it over its ash_judgments ledger (the
  `AshJudgments.Ledger.Fragment` resource it owns), whose `:record` action
  accepts every field as input; this package does not depend on ash_judgments.
  An entry is JSON data with the ledger's names:

    * `question_id` (`"ash_acceptance:<criterion>#<observation>"`, or
      `#contradiction`, `#prose`), `question_hash`, `question_version` (the
      criterion's version), `family` (`"ash_acceptance"`), `subject_type`
      (`"criterion"`), `subject_id`, `predicate_id` (the observation key);
    * `answer_kind` (`"decision"` or `"verdict"`), `value`, `probabilities`,
      `confidence`, `reason`, `cited_ids`, `atom_ids`, `state_digest` (the
      SHA-256 of the atoms' digests, in order);
    * `model_version`, `model_digest`, `runtime_version`, `profile`
      (`"decision"` or `"generative"`), `prompt_version`;
    * `instrument`: the one the identity of the component that answered names
      (`"chat-completions"`). The entry has no such key when it names none, so a
      reader must accept an entry with it and one without;
    * `band` (`"admitted"`, `"review"`, `"dropped"`, `"kept"`,
      `"insufficient"`), `band_table_version` (set only when a certified band
      table admitted it), `run_ids`, `tree`;
    * `confidence`: a decision's is its answer's probability; a verdict's is the
      one the verdicter answered (`nil` when it gave none);
    * a verdict only: `attempts` (how many times the verdicter was asked) and
      `asks`, every ask in order: `%{"verdict", "cited_ids", "reason",
      "malformed", "system"}` (`malformed` its kinds, `[]` when well-formed;
      `system` the system text it was sent, `"journey"` or `"agent"`; an
      unparsable ask has a nil `verdict` and an `error`). `value`, `reason`
      and `cited_ids` are what the asks settled to (`AshAcceptance.Cascade`),
      so a first ask's `contradicts` stays visible after a later answer.

  `record/2` must answer `:ok` only once the entry is durable. Any other answer
  stops the compile (`AshAcceptance.Judge.Stop`, stage `:ledger`). The stop shows
  an error's reason when it is an atom (`{:error, :enospc}`). Any other reason is named
  by its type and not quoted, since it may hold the entry.
  """

  @callback configure(opts :: keyword()) :: {:ok, term()} | {:error, {atom(), String.t() | nil}}
  @callback record(config :: term(), entry :: map()) :: :ok | {:error, term()}
end
