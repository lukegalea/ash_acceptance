defmodule AshAcceptance.Adapters.OpenAICompatible do
  @moduledoc """
  The stage-4 verdict over an OpenAI-compatible `/chat/completions`, shared by
  the adapters whose runtime speaks it: a system message, the criterion, the
  shortlist (each atom as JSON text, a figure's image after its text as a
  `data:` URL), and a `json_schema` response format whose `cited_ids` items
  are an enum of the shortlist's ids and whose `verdict` is an enum of
  `AshAcceptance.Judge.Verdicter.verdicts/0`. Temperature 0.

  `verdict/3` asks once and returns the answer as the model gave it. The
  schema lets `cited_ids` and `reason` be empty whatever the verdict is; the
  cascade (`AshAcceptance.Cascade`) asks a malformed answer again, for every
  verdicter, and the rules it spells out arrive in the request's `"rules"`,
  each a text after the shortlist.
  """

  alias AshAcceptance.Adapters.Http
  alias AshAcceptance.Judge.Verdicter

  @max_tokens 600

  @verdict_options [:max_tokens, :extra]

  # What a request asks, and of which model: never an option.
  @asked ["model", "messages"]

  @doc """
  Checks verdict options as a host configures them (an adapter's
  `verdict_opts`): a keyword list of `max_tokens` (a positive integer, 600 by
  default) and `extra` (a map merged into the chat body, e.g.
  `%{"reasoning" => %{"effort" => "none"}}`, so it must encode as JSON; it may
  not name `model` or `messages`). `extra` is recorded in the judge's identity:
  put no secret in it. How
  often a verdict is asked is the judge's `verdict_attempts`, not an option
  here.
  """
  @spec verdict_options(term()) :: {:ok, keyword()} | {:error, {:invalid_config, String.t()}}
  def verdict_options(opts) do
    if Keyword.keyword?(opts) do
      case Enum.reject(opts, &valid_option?/1) do
        [] ->
          {:ok, opts}

        [{key, _} | _] when key in @verdict_options ->
          {:error, {:invalid_config, "verdict_opts #{key} #{option_rule(key)}"}}

        [{:attempts, _} | _] ->
          {:error,
           {:invalid_config,
            "verdict_opts has no :attempts; set the judge's verdict_attempts (asks in all)"}}

        [{key, _} | _] ->
          {:error,
           {:invalid_config,
            "verdict_opts has no #{inspect(key)}; the options are #{inspect(@verdict_options)}"}}
      end
    else
      {:error, {:invalid_config, "verdict_opts must be a keyword list"}}
    end
  end

  defp valid_option?({:max_tokens, value}), do: is_integer(value) and value > 0

  defp valid_option?({:extra, value}) do
    is_map(value) and not is_struct(value) and match?({:ok, _}, Jason.encode(value)) and
      not Enum.any?(Map.keys(value), &(to_string(&1) in @asked))
  end

  defp valid_option?(_other), do: false

  defp option_rule(:extra),
    do: "must be a map that encodes as JSON and names neither model nor messages"

  defp option_rule(_positive), do: "must be a positive integer"

  @doc """
  The verdict options `verdict/3` acts on, every default spelled out: what an
  adapter records in its identity, so two configurations that ask differently
  never record the same one.
  """
  @spec effective_verdict_options(keyword()) :: %{String.t() => term()}
  def effective_verdict_options(opts) do
    %{
      "max_tokens" => Keyword.get(opts, :max_tokens, @max_tokens),
      "extra" => Keyword.get(opts, :extra, %{})
    }
  end

  @doc """
  The chat request body for `model` and a verdict `request`, its `"rules"`
  (the cascade's ask-again rules) spelled out after the shortlist. Options:
  `max_tokens` (600) and `extra` (`put_extra/2`).
  """
  @spec verdict_body(String.t(), map(), keyword()) :: map()
  def verdict_body(
        model,
        %{"system" => system, "criterion" => criterion, "shortlist" => shortlist} = request,
        opts \\ []
      ) do
    ids = Enum.map(shortlist, &to_string(&1.id))

    content =
      [
        %{
          "type" => "text",
          "text" => "Criterion: #{criterion}\n\nShortlist (#{length(shortlist)} atoms):"
        }
      ] ++
        Enum.flat_map(shortlist, &atom_content/1) ++
        [%{"type" => "text", "text" => "Answer as JSON: reason, cited_ids, verdict."}] ++
        Enum.map(request["rules"] || [], &%{"type" => "text", "text" => &1})

    %{
      "model" => model,
      "messages" => [
        %{"role" => "system", "content" => system},
        %{"role" => "user", "content" => content}
      ],
      "max_tokens" => opts[:max_tokens] || @max_tokens,
      "temperature" => 0,
      "response_format" => schema(ids)
    }
    |> put_extra(opts[:extra])
  end

  @doc """
  `body` with `extra` merged into it last, its keys as text. `model` and
  `messages` stay `body`'s own.
  """
  @spec put_extra(map(), map() | nil) :: map()
  def put_extra(body, extra) do
    extra = Map.new(extra || %{}, fn {key, value} -> {to_string(key), value} end)
    Map.merge(body, Map.drop(extra, @asked))
  end

  defp atom_content(%{id: id, text: text} = atom) do
    item = %{
      "type" => "text",
      "text" => Jason.encode!(%{"id" => id, "kind" => atom[:kind], "text" => text})
    }

    case atom[:image] do
      bytes when is_binary(bytes) ->
        [
          item,
          %{"type" => "text", "text" => "Image of atom #{id}:"},
          %{
            "type" => "image_url",
            "image_url" => %{"url" => "data:image/png;base64," <> Base.encode64(bytes)}
          }
        ]

      nil ->
        [item]
    end
  end

  @doc "The `json_schema` response format over `ids`."
  @spec schema([String.t()]) :: map()
  def schema(ids) do
    %{
      "type" => "json_schema",
      "json_schema" => %{
        "name" => "verdict",
        "strict" => true,
        "schema" => %{
          "type" => "object",
          "properties" => %{
            "reason" => %{"type" => "string"},
            "cited_ids" => %{"type" => "array", "items" => %{"type" => "string", "enum" => ids}},
            "verdict" => %{"type" => "string", "enum" => Verdicter.verdicts()}
          },
          "required" => ["reason", "cited_ids", "verdict"],
          "additionalProperties" => false
        }
      }
    }
  end

  @doc """
  Posts the verdict request to `base_url <> "/chat/completions"` and reads the
  answer. Options as for `verdict_body/3` and `verdict_options/1`.
  """
  @spec verdict(map(), map(), keyword()) :: {:ok, map()} | {:error, {atom(), String.t()}}
  def verdict(conf, request, opts \\ []) do
    with {:ok, response} <- chat(conf, verdict_body(conf.model, request, opts)),
         do: parse_verdict(response)
  end

  @doc false
  # The raw response to one chat request.
  def chat(conf, body) do
    Http.request(conf, %{
      method: :post,
      url: conf.base_url <> "/chat/completions",
      headers: Http.auth(Map.get(conf, :api_key)),
      json: body,
      timeout_ms: conf.timeout_ms
    })
  end

  @doc "Reads a chat response holding the verdict JSON."
  @spec parse_verdict(term()) :: {:ok, map()} | {:error, {atom(), String.t()}}
  def parse_verdict(%{"choices" => [%{"message" => %{"content" => content}} | _]})
      when is_binary(content) do
    case Jason.decode(content) do
      {:ok, %{"verdict" => v, "reason" => r, "cited_ids" => ids}}
      when is_binary(r) and is_list(ids) ->
        {:ok, %{verdict: v, reason: r, cited_ids: ids}}

      _ ->
        {:error, {:bad_response, "the verdict is not the JSON the schema asks for"}}
    end
  end

  def parse_verdict(_other),
    do: {:error, {:bad_response, "the chat response has no message content"}}

  @doc "The identity of `model` from the runtime's `/models`: its id, and a digest when the runtime reports one."
  @spec identity(map(), String.t()) :: {:ok, map()} | {:error, {atom(), String.t()}}
  def identity(conf, runtime) do
    with {:ok, body} <-
           Http.request(conf, %{
             method: :get,
             url: conf.base_url <> "/models",
             headers: Http.auth(Map.get(conf, :api_key)),
             json: nil,
             timeout_ms: conf.timeout_ms
           }) do
      case body do
        %{"data" => models} when is_list(models) ->
          case Enum.find(models, &(&1["id"] == conf.model)) do
            nil ->
              {:error, {:not_configured, "the endpoint does not serve the configured model"}}

            m ->
              {:ok,
               %{"model" => m["id"], "digest" => m["digest"] || m["sha256"], "runtime" => runtime}}
          end

        _ ->
          {:error, {:bad_response, "/models did not list models"}}
      end
    end
  end
end
