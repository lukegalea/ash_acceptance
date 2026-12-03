defmodule AshAcceptance.Judge.Reranker do
  @moduledoc """
  Stage 2 (rerank): orders the recalled atoms' texts by relevance to the query.
  Also `AshAcceptance.Judge.Component`.

  `rerank/4` answers `%{index: i, score: s}` for the documents it ranks, best
  first, `index` into the list given, at most `top_k` of them.
  """

  @callback rerank(
              AshAcceptance.Judge.Component.config(),
              query :: String.t(),
              documents :: [String.t()],
              top_k :: pos_integer()
            ) ::
              {:ok, [%{index: non_neg_integer(), score: number()}]}
              | {:error, AshAcceptance.Judge.Component.error()}
end
