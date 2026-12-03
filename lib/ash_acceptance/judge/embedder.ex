defmodule AshAcceptance.Judge.Embedder do
  @moduledoc """
  Stage 1 (recall): embeds texts, so candidate atoms can be ranked by their
  cosine similarity to the query, fused with a lexical ranking
  (`AshAcceptance.Cascade.Lexical`). Also `AshAcceptance.Judge.Component`.

  `embed/3` gets the texts to embed (an atom's `text`, or the query; never a
  manifest) and whether they are the `:query` or `:document`s, and answers one
  vector per text, in order.
  """

  @callback embed(
              AshAcceptance.Judge.Component.config(),
              texts :: [String.t()],
              :query | :document
            ) ::
              {:ok, [[number()]]} | {:error, AshAcceptance.Judge.Component.error()}
end
