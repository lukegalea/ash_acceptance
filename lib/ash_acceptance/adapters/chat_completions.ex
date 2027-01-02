# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshAcceptance.Adapters.ChatCompletions do
  @moduledoc """
  The judge's stages 3 and 4 on a hosted chat-completions model (any
  OpenAI-compatible chat API: OpenRouter, a cloud vendor, a gateway):

    * `decide/3` (stage 3): one schema-constrained `POST <base>/chat/completions`
      per candidate atom, answering `answer` (an option id) and `confidence` (a
      number). A hosted model returns no token log-probabilities, so the
      probabilities are **verbalised**: the stated confidence on the chosen option
      and the rest split evenly. They are the model's words, not a calibrated
      measure; whether anything they say is admitted is the band table's decision.
    * `verdict/2` (stage 4): `AshAcceptance.Adapters.OpenAICompatible`, with the
      adapter's `verdict_opts`, as for `Vllm`.
    * `identity/1`: `GET <base>/models`, the effective `verdict_opts` (as JSON
      under `"verdict_opts"`) and the instrument name (`"chat-completions"`).

  Options as for `AshAcceptance.Adapters.Vllm`: `base_url_env` or `base_url`,
  `model_env` or `model`, `api_key_env`, `timeout_ms`, `concurrency`, `digest`,
  `http`, and `verdict_opts` (the options of `OpenAICompatible.verdict/3`,
  checked by `OpenAICompatible.verdict_options/1`).
  """

  @behaviour AshAcceptance.Judge.Component
  @behaviour AshAcceptance.Judge.Decider
  @behaviour AshAcceptance.Judge.Verdicter

  alias AshAcceptance.Adapters.{Http, OpenAICompatible}

  @system "Apply the supplied criterion to the supplied evidence. Choose exactly one option " <>
            "and state your confidence in it between 0 and 1. Judge only the evidence given."

  @impl AshAcceptance.Judge.Component
  def configure(opts) do
    with {:ok, base} <-
           Http.option_or_env(opts, :base_url, :base_url_env, "chat completions base URL"),
         {:ok, model} <- Http.option_or_env(opts, :model, :model_env, "chat completions model"),
         {:ok, key} <- api_key(opts),
         {:ok, verdict_opts} <- OpenAICompatible.verdict_options(opts[:verdict_opts] || []) do
      {:ok,
       %{
         base_url: String.trim_trailing(base, "/"),
         model: model,
         api_key: key,
         timeout_ms: opts[:timeout_ms] || 120_000,
         concurrency: opts[:concurrency] || 4,
         verdict_opts: verdict_opts,
         http: opts[:http]
       }}
    end
  end

  defp api_key(opts) do
    case opts[:api_key_env] do
      nil -> {:ok, nil}
      var -> Http.env(var, "chat completions API key", allow_empty: true)
    end
  end

  @impl AshAcceptance.Judge.Component
  def identity(conf) do
    with {:ok, identity} <- OpenAICompatible.identity(conf, "chat-completions") do
      opts = OpenAICompatible.effective_verdict_options(conf.verdict_opts)

      {:ok,
       identity
       |> Map.put("verdict_opts", Jason.encode!(opts))
       |> Map.put("instrument", "chat-completions")}
    end
  end

  @doc "The chat body of one decision (the criterion first, the atom last)."
  @spec decision_body(String.t(), map(), %{id: String.t(), text: String.t()}) :: map()
  def decision_body(model, request, %{id: id, text: text}) do
    ids = Enum.map(request["options"], & &1["id"])
    options = Enum.map_join(request["options"], "\n", &"- #{&1["id"]}: #{&1["description"]}")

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
      "max_tokens" => 400,
      "temperature" => 0,
      "response_format" => %{
        "type" => "json_schema",
        "json_schema" => %{
          "name" => "decision",
          "strict" => true,
          "schema" => %{
            "type" => "object",
            "properties" => %{
              "answer" => %{"type" => "string", "enum" => ids},
              "confidence" => %{"type" => "number"}
            },
            "required" => ["answer", "confidence"],
            "additionalProperties" => false
          }
        }
      }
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
      parse_decision(response, ids)
    end
  end

  @doc """
  Reads a decision response into `%{answer:, probabilities:}`: the stated
  confidence is the chosen option's probability, the rest split evenly (see the
  moduledoc). A confidence outside 0..1 is clamped to `1/length(options)..0.99`.
  """
  @spec parse_decision(term(), [String.t()]) :: {:ok, map()} | {:error, {atom(), String.t()}}
  def parse_decision(%{"choices" => [%{"message" => %{"content" => content}} | _]}, ids)
      when is_binary(content) do
    with {:ok, %{"answer" => answer, "confidence" => confidence}} <- Jason.decode(content),
         true <- answer in ids and is_number(confidence) do
      p = min(max(confidence * 1.0, 1 / length(ids)), 0.99)
      rest = (1.0 - p) / (length(ids) - 1)

      {:ok,
       %{answer: answer, probabilities: Map.new(ids, &{&1, if(&1 == answer, do: p, else: rest)})}}
    else
      _other -> {:error, {:bad_response, "the decision is not the JSON the schema asks for"}}
    end
  end

  def parse_decision(_other, _ids),
    do: {:error, {:bad_response, "the chat response has no message content"}}

  @impl AshAcceptance.Judge.Verdicter
  def verdict(conf, request),
    do: OpenAICompatible.verdict(conf, request, conf.verdict_opts)
end
