defmodule AshAcceptance.Adapters.Voyage do
  @moduledoc """
  The judge's stages 1 and 2 on Voyage AI's API: `embed/3` with
  `POST /v1/embeddings` (`input_type` `"query"` or `"document"`) and
  `rerank/4` with `POST /v1/rerank`. This is the only module that sends
  anything to Voyage.

  What it sends is what the cascade gives it: the claim, and the text of the
  atoms of the steps stage 0 matched (an accessibility snapshot, a record's
  shown fields, a figure's transcription). Never a manifest, a figure's image,
  or another step's atoms.

  **Zero-day retention is required.** A host configures it only after its
  Voyage organisation has zero-day retention enabled, and says so with
  `zero_day_retention: true`; without it, `configure/1` refuses
  (`:zero_day_retention_not_confirmed`), so `AshAcceptance.Judge.load!/1`
  stops the host from booting.

  Options: `api_key_env` (required), `model` (`"voyage-4"` for embeddings,
  `"rerank-2.5"` for reranking, by default), `base_url`
  (`"https://api.voyageai.com/v1"`), `batch` (texts per embedding request,
  128), `timeout_ms`, `digest`, `http` (a stub, for tests).
  """

  @behaviour AshAcceptance.Judge.Component
  @behaviour AshAcceptance.Judge.Embedder
  @behaviour AshAcceptance.Judge.Reranker

  alias AshAcceptance.Adapters.{Config, Http}

  @base "https://api.voyageai.com/v1"

  @impl AshAcceptance.Judge.Component
  def configure(opts) do
    with :ok <- zero_day(opts),
         {:ok, key} <- Http.env(opts[:api_key_env], "Voyage API key") do
      {:ok,
       %Config{
         base_url: opts |> Keyword.get(:base_url, @base) |> String.trim_trailing("/"),
         model: opts[:model],
         api_key: key,
         batch: opts[:batch] || 128,
         timeout_ms: opts[:timeout_ms] || 60_000,
         http: opts[:http]
       }}
    end
  end

  defp zero_day(opts) do
    if opts[:zero_day_retention] == true,
      do: :ok,
      else:
        {:error,
         {:zero_day_retention_not_confirmed,
          "set zero_day_retention: true once the Voyage organisation has it enabled"}}
  end

  @impl AshAcceptance.Judge.Component
  def identity(conf), do: {:ok, %{"model" => conf.model, "digest" => nil, "runtime" => "voyage"}}

  @impl AshAcceptance.Judge.Embedder
  def embed(conf, texts, input_type) when input_type in [:query, :document] do
    texts
    |> Enum.chunk_every(conf.batch)
    |> Enum.reduce_while({:ok, []}, fn chunk, {:ok, acc} ->
      body = %{
        "input" => chunk,
        "model" => conf.model || "voyage-4",
        "input_type" => Atom.to_string(input_type)
      }

      case post(conf, "/embeddings", body) do
        {:ok, %{"data" => data}} when is_list(data) and length(data) == length(chunk) ->
          vectors = data |> Enum.sort_by(& &1["index"]) |> Enum.map(& &1["embedding"])
          {:cont, {:ok, acc ++ vectors}}

        {:ok, _other} ->
          {:halt, {:error, {:bad_response, "/embeddings did not answer one embedding per input"}}}

        error ->
          {:halt, error}
      end
    end)
  end

  @impl AshAcceptance.Judge.Reranker
  def rerank(conf, query, documents, top_k) do
    body = %{
      "query" => query,
      "documents" => documents,
      "model" => conf.model || "rerank-2.5",
      "top_k" => top_k
    }

    case post(conf, "/rerank", body) do
      {:ok, %{"data" => data}} when is_list(data) ->
        {:ok,
         data
         |> Enum.map(&%{index: &1["index"], score: &1["relevance_score"]})
         |> Enum.sort_by(&{-(&1.score || 0), &1.index})}

      {:ok, _other} ->
        {:error, {:bad_response, "/rerank did not answer a ranking"}}

      error ->
        error
    end
  end

  defp post(conf, path, body) do
    Http.request(conf, %{
      method: :post,
      url: conf.base_url <> path,
      headers: Http.auth(conf.api_key),
      json: body,
      timeout_ms: conf.timeout_ms
    })
  end
end
