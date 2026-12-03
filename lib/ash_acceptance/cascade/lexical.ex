defmodule AshAcceptance.Cascade.Lexical do
  @moduledoc """
  The lexical half of stage 1's hybrid recall, and the fusion of the two halves.

    * `rank/2`: BM25 (k1 1.2, b 0.75) of each document against the query, over
      Unicode letter and digit tokens, case-folded. Deterministic.
    * `fuse/2`: reciprocal rank fusion (k = 60) of rankings, ties broken by the
      document's index, as ash_evidence's retrieval fuses its lexical and vector
      legs.
  """

  @k1 1.2
  @b 0.75
  @rrf 60

  @doc "Tokens of `text`."
  @spec tokens(String.t()) :: [String.t()]
  def tokens(text), do: for([t] <- Regex.scan(~r/[\p{L}\p{N}]+/u, String.downcase(text)), do: t)

  @doc "Document indexes, best first, with their BM25 scores (only those that score)."
  @spec rank(String.t(), [String.t()]) :: [{non_neg_integer(), float()}]
  def rank(query, documents) do
    docs = Enum.map(documents, &tokens/1)
    n = length(docs)
    avg = if n == 0, do: 0, else: Enum.sum(Enum.map(docs, &length/1)) / n
    q = query |> tokens() |> Enum.uniq()

    df = Map.new(q, fn t -> {t, Enum.count(docs, &(t in &1))} end)

    docs
    |> Enum.with_index()
    |> Enum.map(fn {doc, i} ->
      freq = Enum.frequencies(doc)
      len = length(doc)

      score =
        Enum.reduce(q, 0.0, fn t, acc ->
          f = Map.get(freq, t, 0)

          if f == 0 do
            acc
          else
            idf = :math.log(1 + (n - df[t] + 0.5) / (df[t] + 0.5))
            acc + idf * f * (@k1 + 1) / (f + @k1 * (1 - @b + @b * len / max(avg, 1)))
          end
        end)

      {i, score}
    end)
    |> Enum.filter(fn {_, s} -> s > 0 end)
    |> Enum.sort_by(fn {i, s} -> {-s, i} end)
  end

  @doc "Cosine similarity ranking of `vectors` against `query`, best first."
  @spec cosine_rank([number()], [[number()]]) :: [{non_neg_integer(), float()}]
  def cosine_rank(query, vectors) do
    vectors
    |> Enum.with_index()
    |> Enum.map(fn {v, i} -> {i, cosine(query, v)} end)
    |> Enum.sort_by(fn {i, s} -> {-s, i} end)
  end

  defp cosine(a, b) do
    dot = Enum.zip(a, b) |> Enum.reduce(0.0, fn {x, y}, acc -> acc + x * y end)
    na = :math.sqrt(Enum.reduce(a, 0.0, &(&1 * &1 + &2)))
    nb = :math.sqrt(Enum.reduce(b, 0.0, &(&1 * &1 + &2)))
    if na == 0 or nb == 0, do: 0.0, else: dot / (na * nb)
  end

  @doc "Reciprocal rank fusion of `rankings` (each `[{index, score}]`, best first): indexes, best first."
  @spec fuse([[{non_neg_integer(), number()}]], pos_integer()) :: [non_neg_integer()]
  def fuse(rankings, top) do
    rankings
    |> Enum.flat_map(fn ranking ->
      ranking |> Enum.with_index(1) |> Enum.map(fn {{i, _}, rank} -> {i, 1 / (@rrf + rank)} end)
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {i, scores} -> {i, Enum.sum(scores)} end)
    |> Enum.sort_by(fn {i, s} -> {-s, i} end)
    |> Enum.take(top)
    |> Enum.map(&elem(&1, 0))
  end
end
