defmodule AshAcceptance.Judge.Stop do
  @moduledoc """
  "Judge unavailable": a hard stop of the compile, with a named reason. There is
  no fallback model and no partial candidate: a compile that meets one returns
  `{:error, %Stop{}}` and writes nothing as complete.

    * `stage`: `:config`, `:embedder`, `:reranker`, `:decider`, `:verdicter`,
      `:ledger` or `:canary`;
    * `reason`: one of `reasons/0`;
    * `detail`: for a person; never a secret, a key or an endpoint's address.
  """

  defexception [:stage, :reason, :detail]

  @reasons [
    :not_configured,
    :invalid_config,
    :zero_day_retention_not_confirmed,
    :endpoint_down,
    :timeout,
    :http_error,
    :bad_response,
    :digest_mismatch,
    :digest_unavailable,
    :canary_failed,
    :figure_unavailable,
    :record_failed,
    :raised
  ]

  @type t :: %__MODULE__{stage: atom(), reason: atom(), detail: String.t() | nil}

  @doc "The reasons a judge stops."
  @spec reasons() :: [atom()]
  def reasons, do: @reasons

  @doc "A stop at `stage` for `reason`."
  @spec new(atom(), atom(), String.t() | nil) :: t()
  def new(stage, reason, detail \\ nil) when reason in @reasons,
    do: %__MODULE__{stage: stage, reason: reason, detail: detail}

  @impl true
  def message(%__MODULE__{stage: stage, reason: reason, detail: detail}),
    do: "judge unavailable: #{stage} #{reason}#{if detail, do: ": " <> detail, else: ""}"
end
