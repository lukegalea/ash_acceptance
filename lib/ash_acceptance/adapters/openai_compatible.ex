defmodule AshAcceptance.Adapters.OpenAICompatible do
  @moduledoc """
  The stage-4 verdict over an OpenAI-compatible `/chat/completions`, shared by
  the adapters whose runtime speaks it: a system message, the criterion, the
  shortlist (each atom as JSON text, a figure's image after its text as a
  `data:` URL), and a `json_schema` response format whose `cited_ids` items
  are an enum of the shortlist's ids and whose `verdict` is an enum of
  `AshAcceptance.Judge.Verdicter.verdicts/0`. Temperature 0.

  The schema lets `cited_ids` and `reason` be empty whatever the verdict is,
  and a model sometimes gives an answer that says nothing: `supports` or
  `contradicts` citing no atom (which the cascade records as `insufficient`),
  or `insufficient` with a blank reason. `verdict/3` asks such an answer
  again, with the missing part spelled out after the shortlist, up to
  `attempts` asks in all (3 by default, `attempts: 1` asks once). Any other
  answer is returned as the model gave it, and so is the last attempt's, so
  a model that keeps answering nothing is recorded as the same honest
  `insufficient`. The rules are `AshAcceptance.Cascade.Prompts.verdict_rules/0`,
  part of the verdict prompt version. The asks share the judge's `timeout_ms`.
  """

  alias AshAcceptance.Adapters.Http
  alias AshAcceptance.Cascade.Prompts
  alias AshAcceptance.Judge.Verdicter

  @attempts 3
  @max_tokens 600

  @verdict_options [:max_tokens, :extra, :attempts]

  @doc """
  Checks verdict options as a host configures them (an adapter's
  `verdict_opts`): a keyword list of `max_tokens` (a positive integer, 600 by
  default), `extra` (a map merged into the chat body, e.g.
  `%{"reasoning" => %{"effort" => "none"}}`, so it must encode as JSON) and
  `attempts` (a positive integer, 3 by default).
  """
  @spec verdict_options(term()) :: {:ok, keyword()} | {:error, {:invalid_config, String.t()}}
  def verdict_options(opts) do
    if Keyword.keyword?(opts) do
      case Enum.reject(opts, &valid_option?/1) do
        [] ->
          {:ok, opts}

        [{key, _} | _] when key in @verdict_options ->
          {:error, {:invalid_config, "verdict_opts #{key} #{option_rule(key)}"}}

        [{key, _} | _] ->
          {:error,
           {:invalid_config,
            "verdict_opts has no #{inspect(key)}; the options are #{inspect(@verdict_options)}"}}
      end
    else
      {:error, {:invalid_config, "verdict_opts must be a keyword list"}}
    end
  end

  defp valid_option?({key, value}) when key in [:max_tokens, :attempts],
    do: is_integer(value) and value > 0

  defp valid_option?({:extra, value}), do: is_map(value) and match?({:ok, _}, Jason.encode(value))
  defp valid_option?(_other), do: false

  defp option_rule(:extra), do: "must be a map that encodes as JSON"
  defp option_rule(_positive), do: "must be a positive integer"

  @doc """
  The verdict options `verdict/3` acts on, every default spelled out: what an
  adapter records in its identity, so two configurations that ask differently
  never record the same one.
  """
  @spec effective_verdict_options(keyword()) :: %{String.t() => term()}
  def effective_verdict_options(opts) do
    %{
      "attempts" => Keyword.get(opts, :attempts, @attempts),
      "max_tokens" => Keyword.get(opts, :max_tokens, @max_tokens),
      "extra" => Keyword.get(opts, :extra, %{})
    }
  end

  @doc """
  The chat request body for `model` and a verdict `request`. Options:
  `max_tokens` (600), `extra` (merged into the body last) and `rules` (texts
  spelled out after the shortlist, the ask-again rules of `verdict/3`).
  """
  @spec verdict_body(String.t(), map(), keyword()) :: map()
  def verdict_body(
        model,
        %{"system" => system, "criterion" => criterion, "shortlist" => shortlist},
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
        Enum.map(opts[:rules] || [], &%{"type" => "text", "text" => &1})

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
    |> Map.merge(Map.new(opts[:extra] || %{}))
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
  answer, asking again an answer that says nothing (see the moduledoc).
  Options as for `verdict_body/3` and `verdict_options/1`.
  """
  @spec verdict(map(), map(), keyword()) :: {:ok, map()} | {:error, {atom(), String.t()}}
  def verdict(conf, request, opts \\ []) do
    ask(conf, request, opts, Keyword.get(opts, :attempts, @attempts), [])
  end

  defp ask(conf, request, opts, left, rules) do
    case post_verdict(conf, verdict_body(conf.model, request, Keyword.put(opts, :rules, rules))) do
      {:ok, answer} = result when left > 1 ->
        case missing_rule(answer) do
          nil -> result
          rule -> ask(conf, request, opts, left - 1, Enum.uniq(rules ++ [rule]))
        end

      other ->
        other
    end
  end

  defp missing_rule(%{verdict: verdict, cited_ids: []})
       when verdict in ["supports", "contradicts"],
       do: Prompts.verdict_rules()[:cite]

  defp missing_rule(%{verdict: "insufficient", reason: reason}),
    do: if(String.trim(reason) == "", do: Prompts.verdict_rules()[:reason])

  defp missing_rule(_answer), do: nil

  defp post_verdict(conf, body) do
    with {:ok, response} <-
           Http.request(conf, %{
             method: :post,
             url: conf.base_url <> "/chat/completions",
             headers: Http.auth(conf[:api_key]),
             json: body,
             timeout_ms: conf.timeout_ms
           }) do
      parse_verdict(response)
    end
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
             headers: Http.auth(conf[:api_key]),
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
