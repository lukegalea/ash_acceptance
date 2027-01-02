defmodule AshAcceptance.Adapters.Vllm do
  @moduledoc """
  The judge's stages 3 and 4 on a vLLM OpenAI-compatible server:

    * `decide/3` (stage 3): one `POST <base>/chat/completions` per candidate
      atom with `max_tokens: 1`, `temperature: 0`, `logprobs: true`,
      `top_logprobs: 20`. The prompt puts the criterion and the options (as
      letters `A`, `B`, `C`) first and the atom last, so one criterion's
      requests share a prefix. The probabilities are the top-20 logprobs of
      the option letters, exponentiated and renormalised over the letters; a
      response with no letter among them is a bad response.
    * `verdict/2` (stage 4): `AshAcceptance.Adapters.OpenAICompatible`, with
      the adapter's `verdict_opts`.
    * `identity/1`: `GET <base>/models`, and the effective `verdict_opts`
      (`OpenAICompatible.effective_verdict_options/1`, as JSON under
      `"verdict_opts"`), so a candidate records how its verdicts were asked.

  Options as for `AshAcceptance.Adapters.Splash`: `base_url_env` or
  `base_url`, `model_env` or `model`, `api_key_env`, `timeout_ms`,
  `concurrency`, `digest`, `http`; and `verdict_opts`, the options of
  `OpenAICompatible.verdict/3` (`max_tokens`, `extra`; checked by
  `OpenAICompatible.verdict_options/1`). `extra` is recorded in the identity:
  put no secret in it. A router-hosted model that reasons
  by default (Claude over OpenRouter) spends the response budget on its
  reasoning and answers no content; turn reasoning off there with
  `verdict_opts: [max_tokens: 1024, extra: %{"reasoning" => %{"effort" => "none"}}]`.
  """

  @behaviour AshAcceptance.Judge.Component
  @behaviour AshAcceptance.Judge.Decider
  @behaviour AshAcceptance.Judge.Verdicter

  alias AshAcceptance.Adapters.{Config, Http, OpenAICompatible}

  @letters ["A", "B", "C"]
  @system "Apply the supplied criterion to the supplied evidence. Choose exactly one listed option. " <>
            "Respond with only its uppercase letter, with no explanation or reasoning."

  @impl AshAcceptance.Judge.Component
  def configure(opts) do
    with {:ok, base} <- Http.option_or_env(opts, :base_url, :base_url_env, "vLLM base URL"),
         {:ok, model} <- Http.option_or_env(opts, :model, :model_env, "vLLM model"),
         {:ok, key} <- api_key(opts),
         {:ok, verdict_opts} <- OpenAICompatible.verdict_options(opts[:verdict_opts] || []) do
      {:ok,
       %Config{
         base_url: String.trim_trailing(base, "/"),
         model: model,
         api_key: key,
         timeout_ms: opts[:timeout_ms] || 120_000,
         concurrency: opts[:concurrency] || 8,
         verdict_opts: verdict_opts,
         http: opts[:http]
       }}
    end
  end

  defp api_key(opts) do
    case opts[:api_key_env] do
      nil -> {:ok, nil}
      var -> Http.env(var, "vLLM API key", allow_empty: true)
    end
  end

  @impl AshAcceptance.Judge.Component
  def identity(conf) do
    with {:ok, identity} <- OpenAICompatible.identity(conf, "vllm") do
      opts = OpenAICompatible.effective_verdict_options(conf.verdict_opts)
      {:ok, Map.put(identity, "verdict_opts", Jason.encode!(opts))}
    end
  end

  @doc "The chat body of one decision (criterion first, the atom last)."
  @spec decision_body(String.t(), map(), %{id: String.t(), text: String.t()}) :: map()
  def decision_body(model, request, %{id: id, text: text}) do
    options =
      request["options"]
      |> Enum.zip(@letters)
      |> Enum.map_join("\n", fn {o, letter} -> "#{letter}. #{o["description"]}" end)

    %{
      "model" => model,
      "messages" => [
        %{"role" => "system", "content" => @system},
        %{
          "role" => "user",
          "content" =>
            "#{request["question"]}\n\nOptions:\n#{options}\n\n#{request["notes"]}\n\nEvidence:\n" <>
              Jason.encode!(%{"id" => id, "text" => text})
        }
      ],
      "max_tokens" => 1,
      "temperature" => 0,
      "logprobs" => true,
      "top_logprobs" => 20
    }
  end

  @impl AshAcceptance.Judge.Decider
  def decide(conf, request, candidates) do
    ids = Enum.map(request["options"], & &1["id"])

    candidates
    |> Task.async_stream(&decide_one(conf, request, ids, &1),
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

  defp decide_one(conf, request, ids, candidate) do
    with {:ok, response} <-
           Http.request(conf, %{
             method: :post,
             url: conf.base_url <> "/chat/completions",
             headers: Http.auth(conf.api_key),
             json: decision_body(conf.model, request, candidate),
             timeout_ms: conf.timeout_ms
           }) do
      probabilities(response, ids)
    end
  end

  @doc """
  The option probabilities of a logprobs response: the top logprobs of the
  first token whose stripped text is an option letter, exponentiated, summed
  per letter and renormalised over the letters.
  """
  @spec probabilities(term(), [String.t()]) :: {:ok, map()} | {:error, {atom(), String.t()}}
  def probabilities(
        %{"choices" => [%{"logprobs" => %{"content" => [%{"top_logprobs" => top} | _]}} | _]},
        ids
      )
      when is_list(top) do
    mass =
      Enum.reduce(top, Map.new(@letters, &{&1, 0.0}), fn
        %{"token" => token, "logprob" => lp}, acc when is_binary(token) and is_number(lp) ->
          letter = String.trim(token)
          if letter in @letters, do: Map.update!(acc, letter, &(&1 + :math.exp(lp))), else: acc

        _other, acc ->
          acc
      end)

    total = mass |> Map.values() |> Enum.sum()

    if total > 0 do
      p = ids |> Enum.zip(@letters) |> Map.new(fn {id, letter} -> {id, mass[letter] / total} end)
      {answer, _} = Enum.max_by(Enum.zip(ids, Enum.map(ids, &p[&1])), &elem(&1, 1))
      {:ok, %{answer: answer, probabilities: p}}
    else
      {:error, {:bad_response, "no option letter is among the top logprobs"}}
    end
  end

  def probabilities(_response, _ids),
    do: {:error, {:bad_response, "the response carries no top logprobs"}}

  @impl AshAcceptance.Judge.Verdicter
  def verdict(conf, request), do: OpenAICompatible.verdict(conf, request, conf.verdict_opts)
end
