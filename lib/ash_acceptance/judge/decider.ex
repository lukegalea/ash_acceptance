defmodule AshAcceptance.Judge.Decider do
  @moduledoc """
  Stage 3 (decide): one constrained decision per candidate atom, with a
  probability: does this atom `supports`, `contradicts`, or is it `irrelevant`
  to the criterion? Text only: a figure is decided on its accessibility
  transcription (the image goes to stage 4). Also
  `AshAcceptance.Judge.Component`.

  `decide/3` gets the request (`AshAcceptance.Cascade.Prompts.decision/1`: the
  criterion first, so candidates share a prefix, then the options) and the
  candidates `[%{id:, text:}]`, and answers, in the same order, `%{answer:
  "supports" | "contradicts" | "irrelevant", probabilities: %{option =>
  p}}` with the probabilities summing to 1 over the three options. It may batch.

  A probability is a model's, never a band: until a person certifies a band
  table, nothing it says is admitted (`AshAcceptance.Bands`).
  """

  @options ~w(supports contradicts irrelevant)

  @doc "The options, in order."
  @spec options() :: [String.t()]
  def options, do: @options

  @callback decide(
              AshAcceptance.Judge.Component.config(),
              request :: map(),
              candidates :: [%{id: String.t(), text: String.t()}]
            ) ::
              {:ok, [%{answer: String.t(), probabilities: %{String.t() => float()}}]}
              | {:error, AshAcceptance.Judge.Component.error()}
end
