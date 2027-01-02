defmodule AshAcceptance.Adapters.Splash do
  @moduledoc """
  The judge's stages 3 and 4 on a Splash runtime (OpenAI-compatible, with a
  decision endpoint):

    * `decide/3` (stage 3): `POST <root>/v1/judgments` per candidate atom,
      text only: `%{id, state: %{notes, evidence}, question, options}`,
      answered with `option_ids` and `probabilities` (option probabilities
      from the model's decision mode, not sampled, no logprobs).
    * `verdict/2` (stage 4): `POST <base>/chat/completions` with a
      `json_schema` response format, figures as images
      (`AshAcceptance.Adapters.OpenAICompatible`), `reasoning_effort: "none"`.
    * `identity/1`: `GET <base>/models`.

  Options: `base_url_env` (the environment variable holding the
  OpenAI-compatible base URL, ending in `/v1`) or `base_url`; `model_env` or
  `model`; `api_key_env` (may be empty); `timeout_ms` (120 000);
  `concurrency` (decisions in flight, 4); `digest` (pinned, checked by
  `AshAcceptance.Judge.ready/1`); `http` (a stub, for tests).
  """

  @behaviour AshAcceptance.Judge.Component
  @behaviour AshAcceptance.Judge.Decider
  @behaviour AshAcceptance.Judge.Verdicter

  alias AshAcceptance.Adapters.{Config, Http, OpenAICompatible}

  @impl AshAcceptance.Judge.Component
  def configure(opts) do
    with {:ok, base} <- Http.option_or_env(opts, :base_url, :base_url_env, "Splash base URL"),
         {:ok, model} <- Http.option_or_env(opts, :model, :model_env, "Splash model"),
         {:ok, key} <- api_key(opts) do
      base = String.trim_trailing(base, "/")

      {:ok,
       %Config{
         base_url: base,
         root: String.replace_suffix(base, "/v1", ""),
         model: model,
         api_key: key,
         timeout_ms: opts[:timeout_ms] || 120_000,
         concurrency: opts[:concurrency] || 4,
         http: opts[:http]
       }}
    end
  end

  defp api_key(opts) do
    case opts[:api_key_env] do
      nil -> {:ok, nil}
      var -> Http.env(var, "Splash API key", allow_empty: true)
    end
  end

  @impl AshAcceptance.Judge.Component
  def identity(conf), do: OpenAICompatible.identity(conf, "splash")

  @impl AshAcceptance.Judge.Decider
  def decide(conf, request, candidates) do
    candidates
    |> Task.async_stream(&decide_one(conf, request, &1),
      max_concurrency: conf.concurrency,
      timeout: :infinity,
      ordered: true
    )
    |> Enum.reduce_while({:ok, []}, fn
      {:ok, {:ok, d}}, {:ok, acc} -> {:cont, {:ok, [d | acc]}}
      {:ok, {:error, _} = error}, _acc -> {:halt, error}
    end)
    |> case do
      {:ok, ds} -> {:ok, Enum.reverse(ds)}
      error -> error
    end
  end

  defp decide_one(conf, request, %{id: id, text: text}) do
    body = %{
      "id" => id,
      "state" => %{"notes" => request["notes"], "evidence" => %{"id" => id, "text" => text}},
      "question" => request["question"],
      "options" => request["options"]
    }

    with {:ok, response} <-
           Http.request(conf, %{
             method: :post,
             url: conf.root <> "/v1/judgments",
             headers: Http.auth(conf.api_key),
             json: body,
             timeout_ms: conf.timeout_ms
           }) do
      case response do
        %{"option_ids" => ids, "probabilities" => ps}
        when is_list(ids) and length(ids) == length(ps) ->
          p = Map.new(Enum.zip(ids, ps))
          {answer, _} = Enum.max_by(p, fn {_id, v} -> v end)
          {:ok, %{answer: answer, probabilities: p}}

        _ ->
          {:error, {:bad_response, "/v1/judgments did not answer option_ids and probabilities"}}
      end
    end
  end

  @impl AshAcceptance.Judge.Verdicter
  def verdict(conf, request),
    do: OpenAICompatible.verdict(conf, request, extra: %{"reasoning_effort" => "none"})
end
