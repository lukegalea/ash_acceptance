# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshAcceptance.Adapters.Config do
  @moduledoc """
  What an adapter of this package is configured with once it is loaded
  (`AshAcceptance.Judge.Component.configure/1`). Inspecting it shows the model
  and the limits, and nothing else of it.
  """

  @derive {Inspect, only: [:model, :timeout_ms, :concurrency, :batch]}
  defstruct [
    :base_url,
    :root,
    :model,
    :api_key,
    :timeout_ms,
    :concurrency,
    :batch,
    :verdict_opts,
    :endpoint,
    :answer_models,
    :http
  ]

  @type t :: %__MODULE__{}
end
