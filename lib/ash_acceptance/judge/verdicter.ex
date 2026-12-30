defmodule AshAcceptance.Judge.Verdicter do
  @moduledoc """
  Stage 4 (verdict): a written reason over the shortlist, figures included,
  citing only shortlisted atom ids. Also `AshAcceptance.Judge.Component`.

  `verdict/2` gets the request (`AshAcceptance.Cascade.Prompts.verdict/3`):
  the observation, and the shortlist `[%{id:, text:, image: binary | nil}]`
  (a figure's image always with its transcription, never alone), and, when
  the cascade asks a malformed answer again, `"rules"`: texts to put to the
  model after the shortlist. An adapter
  constrains `cited_ids` to an enum of the shortlist's ids. It answers
  `%{verdict: "supports" | "contradicts" | "insufficient", reason: text,
  cited_ids: [id]}`, and, when the instrument measures one, `confidence:`, a
  number from 0 to 1: how sure it is of that verdict. A certified band table
  admits no verdict without it (`AshAcceptance.Bands`), so an adapter that has
  none leaves it out and never makes one up. The compiler checks the citations again: one outside the
  shortlist makes the observation insufficient, whatever the adapter did.
  """

  @verdicts ~w(supports contradicts insufficient)

  @doc "The verdicts, in order."
  @spec verdicts() :: [String.t()]
  def verdicts, do: @verdicts

  @callback verdict(AshAcceptance.Judge.Component.config(), request :: map()) ::
              {:ok,
               %{
                 required(:verdict) => String.t(),
                 required(:reason) => String.t(),
                 required(:cited_ids) => [String.t()],
                 optional(:confidence) => number() | nil
               }}
              | {:error, AshAcceptance.Judge.Component.error()}
end
