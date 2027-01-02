# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshAcceptance.Adapters.ChatCompletions do
  @moduledoc """
  The judge's stages 3 and 4 on a hosted chat-completions model (any
  OpenAI-compatible chat API: OpenRouter, a cloud vendor, a gateway):

    * `decide/3` (stage 3): one schema-constrained `POST <base>/chat/completions`
      per candidate atom, answering `answer` (an option id) and `confidence` (a
      number). A hosted model returns no token log-probabilities, so the
      probabilities are **stated**: the model's own number on the chosen option
      and the rest split evenly.
    * `verdict/2` (stage 4): `AshAcceptance.Adapters.OpenAICompatible`, with the
      adapter's `verdict_opts`, as for `Vllm`.
    * `identity/1`: `GET <base>/models`, the effective `verdict_opts` (as JSON
      under `"verdict_opts"`), the instrument (`"instrument"`,
      `"chat-completions"`) and the endpoint (`"endpoint"`).

  Options as for `AshAcceptance.Adapters.Vllm`: `base_url_env` or `base_url`,
  `model_env` or `model`, `api_key_env`, `timeout_ms`, `concurrency`, `digest`,
  `http`, and `verdict_opts` (the options of `OpenAICompatible.verdict/3`,
  checked by `OpenAICompatible.verdict_options/1`). Its `extra` goes into the
  requests of both stages, and into the identity: put no secret in it.

  `endpoint` is the host's own label for the endpoint (`"eu-gateway"`, one word
  of letters, digits, `.`, `_` and `-`), recorded in the identity. Without one the
  identity records a SHA-256 of the base URL without any user, password, query
  or fragment. The URL itself is never recorded.

  `answer_models` is a list of the other ids the endpoint may answer with, for one
  that lists the configured model as an alias and answers with a dated id
  (`model: "m-latest", answer_models: ["m-2027-01-01"]`). Each is the host's explicit
  choice: any id that is neither the configured one nor in the list is a bad
  response. The list is recorded in the identity (`"answer_models"`, as JSON). A band
  table's `family` stays the configured model's id, so a changed list needs a new
  certification.

  ## Limits

    * A stated confidence is the model's own number and not a measurement. Only
      a band table certified for this instrument covers it
      (`AshAcceptance.Bands`, `instrument`): under no such table `drop_at` drops
      nothing, and no verdict is admitted.
    * A confidence that is not a number from 0 to 1 is a bad response. It is not
      rounded or scaled.
    * A verdict carries no confidence, so every judged result is `review`, under
      any table.
    * A response counts only when it is whole and from the configured model:
      `finish_reason` is `stop`, there is no `refusal`, and `model` is the
      configured id or one of `answer_models`.
  """

  @behaviour AshAcceptance.Judge.Component
  @behaviour AshAcceptance.Judge.Decider
  @behaviour AshAcceptance.Judge.Verdicter

  alias AshAcceptance.Adapters.{Config, Http, OpenAICompatible}
  alias AshAcceptance.Bands

  @instrument "chat-completions"

  @system "Apply the supplied criterion to the supplied evidence. Choose exactly one option " <>
            "and state your confidence in it between 0 and 1. Judge only the evidence given."

  @impl AshAcceptance.Judge.Component
  def configure(opts) do
    with {:ok, base} <-
           Http.base_url(opts, "chat completions base URL"),
         {:ok, model} <- Http.option_or_env(opts, :model, :model_env, "chat completions model"),
         {:ok, key} <- api_key(opts),
         {:ok, endpoint} <- endpoint(opts[:endpoint], base),
         {:ok, answer_models} <- answer_models(opts[:answer_models]),
         {:ok, verdict_opts} <- OpenAICompatible.verdict_options(opts[:verdict_opts] || []) do
      {:ok,
       %Config{
         base_url: base,
         model: model,
         api_key: key,
         timeout_ms: opts[:timeout_ms] || 120_000,
         concurrency: opts[:concurrency] || 4,
         verdict_opts: verdict_opts,
         endpoint: endpoint,
         answer_models: answer_models,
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

  # What the identity says of the endpoint: the host's label, or a hash. Never the URL.
  defp endpoint(nil, base) do
    url =
      base
      |> URI.parse()
      |> Map.merge(%{userinfo: nil, authority: nil, query: nil, fragment: nil})
      |> URI.to_string()
      |> String.trim_trailing("/")

    {:ok, "sha256:" <> Base.encode16(:crypto.hash(:sha256, url), case: :lower)}
  end

  defp endpoint(label, _base) do
    if is_binary(label) and label =~ ~r/\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/,
      do: {:ok, label},
      else:
        {:error,
         {:invalid_config,
          "endpoint must be a label of at most 64 letters, digits, dots, underscores and hyphens"}}
  end

  defp answer_models(nil), do: {:ok, []}

  defp answer_models(ids) do
    if is_list(ids) and Enum.all?(ids, &(is_binary(&1) and String.trim(&1) != "")),
      do: {:ok, ids |> Enum.uniq() |> Enum.sort()},
      else: {:error, {:invalid_config, "answer_models must be a list of model ids"}}
  end

  @impl AshAcceptance.Judge.Component
  def identity(conf) do
    with {:ok, identity} <- OpenAICompatible.identity(conf, "chat-completions") do
      opts = OpenAICompatible.effective_verdict_options(conf.verdict_opts)

      {:ok,
       identity
       |> Map.put("verdict_opts", Jason.encode!(opts))
       |> Map.put("instrument", @instrument)
       |> Map.put("endpoint", conf.endpoint)
       |> put_answer_models(conf.answer_models)}
    end
  end

  defp put_answer_models(identity, []), do: identity

  defp put_answer_models(identity, ids),
    do: Map.put(identity, "answer_models", Jason.encode!(ids))

  @doc """
  The chat body of one decision (the criterion first, the atom last), with
  `extra` merged into it (`OpenAICompatible.put_extra/2`).
  """
  @spec decision_body(String.t(), map(), %{id: String.t(), text: String.t()}, map() | nil) ::
          map()
  def decision_body(model, request, %{id: id, text: text}, extra \\ nil) do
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
    |> OpenAICompatible.put_extra(extra)
  end

  @impl AshAcceptance.Judge.Decider
  def decide(conf, request, candidates) do
    ids = Enum.map(request["options"], & &1["id"])

    Http.decide_each(conf, candidates, &decide_one(conf, request, ids, &1))
  end

  defp decide_one(conf, request, ids, candidate) do
    body = decision_body(conf.model, request, candidate, conf.verdict_opts[:extra])

    with {:ok, response} <- OpenAICompatible.chat(conf, body),
         :ok <- whole(response, conf),
         do: parse_decision(response, ids)
  end

  # An answer counts only when a model the host configured gave it and finished it. What the
  # response holds instead is not repeated: it is the endpoint's text.
  defp whole(%{"choices" => [%{"message" => %{} = message} = choice | _]} = response, conf) do
    cond do
      message["refusal"] not in [nil, ""] ->
        bad("the model refused to answer")

      choice["finish_reason"] != "stop" ->
        bad("the model did not finish its answer (finish_reason is not stop)")

      response["model"] not in [conf.model | conf.answer_models] ->
        bad("the response names neither the configured model nor one of answer_models")

      true ->
        :ok
    end
  end

  defp whole(_response, _conf), do: bad("the chat response has no message")

  defp bad(detail), do: {:error, {:bad_response, detail}}

  @doc """
  Reads a decision response into `%{answer:, probabilities:}`: the stated
  confidence is the chosen option's probability, the rest split evenly (see the
  moduledoc). A confidence that is not a number from 0 to 1 is a bad response.
  """
  @spec parse_decision(term(), [String.t()]) :: {:ok, map()} | {:error, {atom(), String.t()}}
  def parse_decision(%{"choices" => [%{"message" => %{"content" => content}} | _]}, ids)
      when is_binary(content) do
    with {:ok, %{"answer" => answer, "confidence" => confidence}} <- Jason.decode(content),
         true <- answer in ids,
         p when p != nil <- Bands.confidence(confidence) do
      rest = (1.0 - p) / max(length(ids) - 1, 1)

      {:ok,
       %{
         answer: answer,
         probabilities: Map.new(ids, &{&1, if(&1 == answer, do: p * 1.0, else: rest)})
       }}
    else
      _other ->
        bad("the decision is not the JSON the schema asks for, with a confidence from 0 to 1")
    end
  end

  def parse_decision(_other, _ids),
    do: bad("the chat response has no message content")

  @impl AshAcceptance.Judge.Verdicter
  def verdict(conf, request) do
    body = OpenAICompatible.verdict_body(conf.model, request, conf.verdict_opts)

    with {:ok, response} <- OpenAICompatible.chat(conf, body),
         :ok <- whole(response, conf),
         do: OpenAICompatible.parse_verdict(response)
  end
end
