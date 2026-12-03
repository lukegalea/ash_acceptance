defmodule AshAcceptance.Judge.Component do
  @moduledoc """
  What every judge component (`AshAcceptance.Judge.Embedder`, `Reranker`,
  `Decider`, `Verdicter`) implements besides its own call:

    * `configure/1`, at load (a host calls `AshAcceptance.Judge.load!/1` when it
      boots): reads its options and the environment variables they name, and
      refuses a configuration it cannot run with. Nothing is called.
    * `identity/1`, when a compile starts: asks the endpoint which model and
      runtime it serves, `%{"model" => ..., "digest" => ... | nil, "runtime"
      => ...}`. A digest pinned in the options (`digest:`) must equal it.

  An error is `{reason, detail}`, `reason` one of
  `AshAcceptance.Judge.Stop.reasons/0`. Never put a key or an endpoint address in
  a detail.
  """

  @type config :: term()
  @type error :: {atom(), String.t() | nil}

  @callback configure(opts :: keyword()) :: {:ok, config()} | {:error, error()}
  @callback identity(config()) :: {:ok, %{String.t() => String.t() | nil}} | {:error, error()}
end
