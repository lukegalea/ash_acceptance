defmodule AshAcceptance.Adapters.OpenAICompatible do
  @moduledoc """
  The stage-4 verdict over an OpenAI-compatible `/chat/completions`, shared by
  the adapters whose runtime speaks it: a system message, the criterion, the
  shortlist (each atom as JSON text, a figure's image after its text as a
  `data:` URL), and a `json_schema` response format whose `cited_ids` items
  are an enum of the shortlist's ids and whose `verdict` is an enum of
  `AshAcceptance.Judge.Verdicter.verdicts/0`. Temperature 0, no reasoning.
  """

  alias AshAcceptance.Adapters.Http
  alias AshAcceptance.Judge.Verdicter

  @doc "The chat request body for `model` and a verdict `request`."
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
        [%{"type" => "text", "text" => "Answer as JSON: reason, cited_ids, verdict."}]

    %{
      "model" => model,
      "messages" => [
        %{"role" => "system", "content" => system},
        %{"role" => "user", "content" => content}
      ],
      "max_tokens" => opts[:max_tokens] || 600,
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

  @doc "Posts the verdict request to `base_url <> \"/chat/completions\"` and reads the answer."
  @spec verdict(map(), map(), keyword()) :: {:ok, map()} | {:error, {atom(), String.t()}}
  def verdict(conf, request, opts \\ []) do
    body = verdict_body(conf.model, request, opts)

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
