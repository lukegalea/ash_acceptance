defmodule AshAcceptance.Adapters.Http do
  @moduledoc """
  The one HTTP seam the adapters share: a JSON request, answered with the
  decoded body of a 2xx response, or an error whose reason is one of
  `AshAcceptance.Judge.Stop.reasons/0` (`:endpoint_down`, `:timeout`,
  `:http_error`, `:bad_response`). The detail never holds a key, an endpoint
  address or a response body.

  An adapter's config may carry `http: fun`, called as `fun.(request)` with
  `%{method:, url:, headers:, json:, timeout_ms:}` and answering
  `{:ok, %{status: integer, body: term}}` or `{:error, term}` (any other answer is
  a `:bad_response`, and so is a raise, an exit or a throw in a decision): tests pass a stub
  there, so CI calls no endpoint. Without one, the request goes through `Req`
  (an optional dependency of this package; a host that configures an adapter
  depends on it), with no retry: a failure is a stop, not a second try.
  """

  alias AshAcceptance.Judge

  @type request :: %{
          method: :get | :post,
          url: String.t(),
          headers: [{String.t(), String.t()}],
          json: map() | nil,
          timeout_ms: pos_integer()
        }

  @doc "Sends `request` with `conf.http`, or with Req."
  @spec request(map(), request()) :: {:ok, term()} | {:error, {atom(), String.t()}}
  def request(conf, request) do
    send = Map.get(conf, :http) || (&req/1)

    case send.(request) do
      {:ok, %{status: status, body: body}} when status in 200..299 ->
        {:ok, body}

      {:ok, %{status: status}} when is_integer(status) ->
        {:error, {:http_error, "#{path(request.url)} answered HTTP #{status}"}}

      {:error, reason} ->
        {:error, transport(reason, request)}

      other ->
        {:error,
         {:bad_response,
          "the HTTP function answered #{Judge.type(other)}, not a status and body, or an error"}}
    end
  end

  @doc """
  Runs `decide` (answering `{:ok, decision}` or `{:error, {reason, detail}}`) for each
  of `candidates`, `conf.concurrency` at a time: every decision in order, or the first
  error. A raise, an exit or a throw in one is that decision's `:bad_response`, named by
  its type: a worker that died would take the caller with it and log its candidate.

  A process that `http` links to itself is the host's to guard: when it crashes, its exit
  signal still ends the worker and the caller. Start it unlinked (`spawn_monitor/1`,
  `Task.Supervisor.async_nolink/2`).
  """
  @spec decide_each(map(), [map()], (map() -> {:ok, map()} | {:error, {atom(), String.t()}})) ::
          {:ok, [map()]} | {:error, {atom(), String.t()}}
  def decide_each(conf, candidates, decide) do
    candidates
    |> Task.async_stream(&guarded(decide, &1),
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

  defp guarded(decide, candidate) do
    decide.(candidate)
  rescue
    e -> {:error, {:bad_response, "the decision failed: #{inspect(e.__struct__)}"}}
  catch
    kind, value ->
      {:error, {:bad_response, "the decision failed: #{kind} of #{Judge.type(value)}"}}
  end

  @doc "The value of environment variable `var`, or an error naming the variable (never its value)."
  @spec env(String.t() | nil, String.t(), keyword()) ::
          {:ok, String.t()} | {:error, {atom(), String.t()}}
  def env(var, what, opts \\ [])

  def env(nil, what, _opts),
    do: {:error, {:not_configured, "no environment variable is named for the #{what}"}}

  def env(var, what, opts) when is_binary(var) do
    case System.get_env(var) do
      nil ->
        {:error, {:not_configured, "environment variable #{var} (the #{what}) is not set"}}

      "" ->
        if opts[:allow_empty],
          do: {:ok, ""},
          else: {:error, {:not_configured, "environment variable #{var} (the #{what}) is empty"}}

      value ->
        {:ok, value}
    end
  end

  @doc "The option `key`, or the environment variable `key_env` names."
  @spec option_or_env(keyword(), atom(), atom(), String.t(), keyword()) ::
          {:ok, String.t()} | {:error, {atom(), String.t()}}
  def option_or_env(opts, key, key_env, what, env_opts \\ []) do
    case opts[key] do
      value when is_binary(value) and value != "" -> {:ok, value}
      nil -> env(opts[key_env], what, env_opts)
      _other -> {:error, {:invalid_config, "#{key} must be a non-empty string"}}
    end
  end

  @doc """
  The option `base_url`, or the environment variable `base_url_env` names, without its
  last `/`. One without `http://` or `https://` and a host is refused, and not quoted.
  """
  @spec base_url(keyword(), String.t()) :: {:ok, String.t()} | {:error, {atom(), String.t()}}
  def base_url(opts, what) do
    with {:ok, base} <- option_or_env(opts, :base_url, :base_url_env, what) do
      case URI.parse(base) do
        %URI{scheme: scheme, host: host}
        when scheme in ["http", "https"] and is_binary(host) and host != "" ->
          {:ok, String.trim_trailing(base, "/")}

        _other ->
          {:error, {:invalid_config, "the #{what} must be an http:// or https:// URL"}}
      end
    end
  end

  @doc "The bearer header for `key`, none for an empty key."
  @spec auth(String.t() | nil) :: [{String.t(), String.t()}]
  def auth(key) when is_binary(key) and key != "", do: [{"authorization", "Bearer " <> key}]
  def auth(_none), do: []

  defp req(request) do
    if Code.ensure_loaded?(Req) do
      opts = [
        method: request.method,
        url: request.url,
        headers: request.headers,
        receive_timeout: request.timeout_ms,
        retry: false
      ]

      opts = if request.json, do: Keyword.put(opts, :json, request.json), else: opts

      case apply(Req, :request, [opts]) do
        {:ok, %{status: status, body: body}} -> {:ok, %{status: status, body: body}}
        {:error, e} -> {:error, e}
      end
    else
      {:error, :req_not_loaded}
    end
  end

  defp transport(:req_not_loaded, _request),
    do: {:not_configured, "the Req dependency is not loaded, so no adapter can call its endpoint"}

  defp transport(reason, request) do
    reason = if is_map(reason) and Map.has_key?(reason, :reason), do: reason.reason, else: reason

    case reason do
      :timeout ->
        {:timeout, "#{path(request.url)} gave no answer within #{request.timeout_ms} ms"}

      atom when is_atom(atom) ->
        {:endpoint_down, "#{path(request.url)}: #{atom}"}

      _other ->
        {:endpoint_down, "#{path(request.url)} could not be reached"}
    end
  end

  # Only the path of a URL goes in a detail: never its host or a query string.
  defp path(url) do
    case URI.parse(url) do
      %URI{path: path} when is_binary(path) -> path
      _ -> "the endpoint"
    end
  end
end
