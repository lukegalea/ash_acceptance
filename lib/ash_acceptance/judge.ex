defmodule AshAcceptance.Judge do
  @moduledoc """
  The judge: the four cascade components, the ledger, and the cascade's
  settings, configured per host and nowhere else.

      # config/runtime.exs of ONE host. The env vars are named here; their
      # values never are.
      config :ash_acceptance, :judge,
        embedder: {AshAcceptance.Adapters.Voyage, model: "voyage-4", api_key_env: "VOYAGE_API_KEY", zero_day_retention: true},
        reranker: {AshAcceptance.Adapters.Voyage, model: "rerank-2.5", api_key_env: "VOYAGE_API_KEY", zero_day_retention: true},
        decider: {AshAcceptance.Adapters.Splash, base_url_env: "MY_JUDGE_BASE_URL", model_env: "MY_JUDGE_MODEL"},
        verdicter: {AshAcceptance.Adapters.Splash, base_url_env: "MY_JUDGE_BASE_URL", model_env: "MY_JUDGE_MODEL"},
        ledger: {MyApp.Acceptance.JudgmentLedger, []}

  Each component is `{module, opts}`; `opts` may pin the model's digest
  (`digest: "..."`). The settings: `timeout_ms` (each call, default 120 000),
  `recall_k` (stage 1, 50), `decide_k` (stage 3, 20), `shortlist_k` (stage 4,
  6), `drop_at` (stage 3 drops an `irrelevant` answer at this probability,
  0.85), `verdict_attempts` (stage 4 asks a malformed verdict again, up to
  this many asks in all, 3; 1 never asks again; each ask is a call with its own
  `timeout_ms`), `verdict_min_reason` (a `supports` or `contradicts` whose
  reason is shorter than this many characters is malformed, 12; an
  `insufficient` is exempt, so "None found." is an answer; 1 accepts any
  reason that is not blank or a placeholder; see `AshAcceptance.Cascade`),
  `band_table` (an `AshAcceptance.Bands` a person certified, else none; a
  certifying run may name one with `mix ash_acceptance.certify --bands PATH`,
  which replaces this one).

  **Data stays where its host puts it.** The package names no endpoint: a host
  routes its own data to the endpoints its own configuration names, so one
  host's evidence never reaches another host's inference.

  ## Unavailable is a hard stop

  `load/1` refuses a configuration that names no module for a component, or
  that a component refuses (`AshAcceptance.Judge.Component.configure/1`, e.g. a
  missing environment variable, or Voyage without zero-day retention
  confirmed): `load!/1` raises, so a host that calls it at boot does not boot.
  `ready/1`, when a compile starts, asks every component its identity, checks
  a pinned digest, and runs a canary decision and a canary verdict whose
  answers are known. Then every call goes through `call/4`: a timeout, an
  error or a raise is an `AshAcceptance.Judge.Stop` with its reason, and the
  compile stops. Nothing falls back to another model.
  """

  alias AshAcceptance.Judge.Stop

  @components [:embedder, :reranker, :decider, :verdicter]

  defstruct [
    :embedder,
    :reranker,
    :decider,
    :verdicter,
    :ledger,
    band_table: nil,
    timeout_ms: 120_000,
    recall_k: 50,
    decide_k: 20,
    shortlist_k: 6,
    drop_at: 0.85,
    verdict_attempts: 3,
    verdict_min_reason: 12,
    identities: %{},
    ready?: false
  ]

  @type component :: {module(), term()}

  @type t :: %__MODULE__{
          embedder: component(),
          reranker: component(),
          decider: component(),
          verdicter: component(),
          ledger: component(),
          band_table: AshAcceptance.Bands.t() | nil,
          timeout_ms: pos_integer(),
          recall_k: pos_integer(),
          decide_k: pos_integer(),
          shortlist_k: pos_integer(),
          drop_at: float(),
          verdict_attempts: pos_integer(),
          verdict_min_reason: pos_integer(),
          identities: map(),
          ready?: boolean()
        }

  @doc "The components a judge has."
  @spec components() :: [atom()]
  def components, do: @components

  @doc "Loads the judge from `config` (default: `config :ash_acceptance, :judge`). Calls nothing."
  @spec load(keyword() | nil) :: {:ok, t()} | {:error, Stop.t()}
  def load(config \\ Application.get_env(:ash_acceptance, :judge))

  def load(nil),
    do: {:error, Stop.new(:config, :not_configured, "config :ash_acceptance, :judge is not set")}

  def load(config) when is_list(config) do
    with {:ok, components} <- configure_all(config),
         {:ok, settings} <- settings(config) do
      {:ok, struct!(__MODULE__, Map.merge(settings, components))}
    end
  end

  @doc "`load/1`, raising `AshAcceptance.Judge.Stop`: for a host's boot."
  @spec load!(keyword() | nil) :: t()
  def load!(config \\ Application.get_env(:ash_acceptance, :judge)) do
    case load(config) do
      {:ok, judge} -> judge
      {:error, stop} -> raise stop
    end
  end

  defp configure_all(config) do
    Enum.reduce_while(@components ++ [:ledger], {:ok, %{}}, fn name, {:ok, acc} ->
      case config[name] do
        {module, opts} when is_atom(module) and is_list(opts) ->
          case configure(module, opts) do
            {:ok, conf} ->
              {:cont,
               {:ok,
                Map.put(
                  acc,
                  name,
                  {module, Keyword.take(opts, [:digest]) |> Map.new() |> Map.put(:config, conf)}
                )}}

            {:error, {reason, detail}} when is_atom(reason) ->
              {:halt, {:error, stop(name, reason, detail)}}

            {:error, %Stop{} = stop} ->
              {:halt, {:error, own_stop(name, stop)}}

            other ->
              {:halt, {:error, Stop.new(name, :invalid_config, odd_configure(module, other))}}
          end

        nil ->
          {:halt, {:error, Stop.new(name, :not_configured, "no #{name} is configured")}}

        _other ->
          {:halt,
           {:error,
            Stop.new(
              name,
              :invalid_config,
              "expected {module, opts}, a module and a keyword list"
            )}}
      end
    end)
  end

  defp configure(module, opts) do
    if Code.ensure_loaded?(module) and function_exported?(module, :configure, 1),
      do: module.configure(opts),
      else: {:error, {:invalid_config, "#{inspect(module)} has no configure/1"}}
  rescue
    e ->
      {:error,
       {:invalid_config, "#{inspect(module)}.configure/1 raised #{inspect(e.__struct__)}"}}
  catch
    kind, value ->
      {:error,
       {:invalid_config, "#{inspect(module)}.configure/1 stopped: #{raised({kind, value})}"}}
  end

  # The answer may hold the options, and so a key: it is named by its type.
  defp odd_configure(module, {:error, error}),
    do:
      "#{inspect(module)}.configure/1 answered an error that is #{type(error)}, " <>
        "not {reason, detail}, a named reason and text"

  defp odd_configure(module, other),
    do:
      "#{inspect(module)}.configure/1 answered #{type(other)}, " <>
        "not {:ok, config} or {:error, {reason, detail}}"

  # A stop a component built itself: used as it is when its fields are what a stop's are.
  defp own_stop(stage, %Stop{stage: own} = stop) when is_nil(own) or not is_atom(own),
    do: own_stop(stage, %{stop | stage: stage})

  defp own_stop(_stage, %Stop{reason: reason} = stop) when not is_atom(reason),
    do:
      Stop.new(
        stop.stage,
        :bad_response,
        "answered a stop whose reason is #{type(reason)}, not an atom"
      )

  defp own_stop(_stage, %Stop{} = stop), do: stop(stop.stage, stop.reason, stop.detail)

  defp stop(stage, reason, detail) when not (is_binary(detail) or is_nil(detail)),
    do: stop(stage, reason, "its detail is #{type(detail)}, not text")

  defp stop(stage, reason, detail) do
    if reason in Stop.reasons(),
      do: Stop.new(stage, reason, detail),
      else: Stop.new(stage, :invalid_config, "#{reason}: #{detail}")
  end

  defp settings(config) do
    settings = %{
      band_table: config[:band_table],
      timeout_ms: config[:timeout_ms] || 120_000,
      recall_k: config[:recall_k] || 50,
      decide_k: config[:decide_k] || 20,
      shortlist_k: config[:shortlist_k] || 6,
      drop_at: config[:drop_at] || 0.85,
      verdict_attempts: Keyword.get(config, :verdict_attempts, 3),
      verdict_min_reason: Keyword.get(config, :verdict_min_reason, 12)
    }

    cond do
      not (is_number(settings.drop_at) and settings.drop_at > 0.5 and settings.drop_at <= 1) ->
        {:error, Stop.new(:config, :invalid_config, "drop_at must be over 0.5 and at most 1")}

      not (is_integer(settings.verdict_attempts) and settings.verdict_attempts > 0) ->
        {:error,
         Stop.new(:config, :invalid_config, "verdict_attempts must be a positive integer")}

      not (is_integer(settings.verdict_min_reason) and settings.verdict_min_reason > 0) ->
        {:error,
         Stop.new(:config, :invalid_config, "verdict_min_reason must be a positive integer")}

      settings.band_table != nil and not match?(%AshAcceptance.Bands{}, settings.band_table) ->
        {:error, Stop.new(:config, :invalid_config, "band_table must be an AshAcceptance.Bands")}

      true ->
        {:ok, settings}
    end
  end

  @doc """
  Readies a loaded judge for one compile: each component's identity, its
  pinned digest, a canary decision and a canary verdict (`ready/1` in the
  moduledoc). `{:error, stop}` on the first that fails.
  """
  @spec ready(t()) :: {:ok, t()} | {:error, Stop.t()}
  def ready(%__MODULE__{} = judge) do
    with {:ok, identities} <- identities(judge),
         judge = %{judge | identities: identities},
         :ok <- AshAcceptance.Cascade.canary(judge) do
      {:ok, %{judge | ready?: true}}
    end
  end

  defp identities(judge) do
    Enum.reduce_while(@components, {:ok, %{}}, fn name, {:ok, acc} ->
      {module, %{config: conf} = opts} = Map.fetch!(judge, name)

      case call(judge, name, fn -> module.identity(conf) end) do
        {:ok, %{} = identity} ->
          pinned = opts[:digest]
          digest = identity["digest"]

          cond do
            pinned != nil and digest == nil ->
              {:halt,
               {:error,
                Stop.new(
                  :canary,
                  :digest_unavailable,
                  "#{name}: the endpoint reports no model digest, and one is pinned"
                )}}

            pinned != nil and pinned != digest ->
              {:halt,
               {:error,
                Stop.new(
                  :canary,
                  :digest_mismatch,
                  "#{name}: the endpoint's model digest is not the pinned one"
                )}}

            true ->
              {:cont, {:ok, Map.put(acc, name, Map.put(identity, "adapter", inspect(module)))}}
          end

        {:ok, other} ->
          {:halt,
           {:error, Stop.new(name, :bad_response, "identity answered #{type(other)}, not a map")}}

        {:error, stop} ->
          {:halt, {:error, stop}}
      end
    end)
  end

  @doc """
  Runs `fun` (a component's call) under the judge's timeout: `{:ok, value}`
  for `{:ok, value}`, else `{:error, %Stop{stage: stage}}`, for an error, a
  timeout, an exit or a raise. What was thrown, or answered in another shape, is
  named by its type and never quoted.
  """
  @spec call(t(), atom(), (-> term())) :: {:ok, term()} | {:error, Stop.t()}
  def call(%__MODULE__{timeout_ms: timeout}, stage, fun) do
    task =
      Task.async(fn ->
        try do
          {:returned, fun.()}
        rescue
          e -> {:raised, e}
        catch
          kind, value -> {:raised, {kind, value}}
        end
      end)

    case Task.yield(task, timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:returned, {:ok, value}}} ->
        {:ok, value}

      {:ok, {:returned, {:error, {reason, detail}}}} when is_atom(reason) ->
        {:error, stop(stage, reason, detail)}

      {:ok, {:returned, {:error, %Stop{} = stop}}} ->
        {:error, own_stop(stage, stop)}

      {:ok, {:returned, other}} ->
        {:error,
         Stop.new(
           stage,
           :bad_response,
           "answered #{type(other)}, not {:ok, value} or {:error, {reason, detail}}"
         )}

      {:ok, {:raised, e}} ->
        {:error, Stop.new(stage, :raised, raised(e))}

      {:exit, _reason} ->
        {:error, Stop.new(stage, :raised, "its process exited")}

      nil ->
        {:error, Stop.new(stage, :timeout, "no answer within #{timeout} ms")}
    end
  end

  defp raised(%{__exception__: true} = e), do: "#{inspect(e.__struct__)}"
  defp raised({kind, value}), do: "#{kind} of #{type(value)}"

  @doc false
  # What kind of term an unexpected value is. Never the value: it may hold evidence.
  def type(%module{}), do: "a #{inspect(module)}"
  def type(value) when is_map(value), do: "a map"
  def type(value) when is_list(value), do: "a list"
  def type(value) when is_tuple(value), do: "a tuple"
  def type(value) when is_binary(value), do: "text or bytes"
  def type(value) when is_bitstring(value), do: "bits that are not whole bytes"
  def type(value) when is_atom(value), do: "an atom"
  def type(value) when is_number(value), do: "a number"
  def type(_other), do: "another term"

  @doc "The module and config of `component`."
  @spec component(t(), atom()) :: {module(), term()}
  def component(judge, name) do
    {module, %{config: conf}} = Map.fetch!(judge, name)
    {module, conf}
  end

  @doc "What the candidate records of the judge: every identity and setting."
  @spec versions(t()) :: map()
  def versions(%__MODULE__{} = judge) do
    %{
      "components" => judge.identities,
      "ledger" => judge.ledger |> elem(0) |> inspect(),
      "settings" => %{
        "recall_k" => judge.recall_k,
        "decide_k" => judge.decide_k,
        "shortlist_k" => judge.shortlist_k,
        "drop_at" => judge.drop_at,
        "verdict_attempts" => judge.verdict_attempts,
        "verdict_min_reason" => judge.verdict_min_reason
      },
      "band_table" => AshAcceptance.Bands.version(judge.band_table),
      # Which table admitted the judged results, and who certified it when, for
      # which model family: the version alone names it but does not say whose
      # certification a signer is relying on.
      "band_table_certification" => AshAcceptance.Bands.record(judge.band_table),
      "prompts" => AshAcceptance.Cascade.Prompts.versions()
    }
  end
end

defimpl Inspect, for: AshAcceptance.Judge do
  import Inspect.Algebra

  # A component and the ledger by their module: how each is configured is redacted.
  def inspect(judge, opts) do
    fields =
      for {key, value} <- judge |> Map.from_struct() |> Enum.sort(),
          do:
            {key,
             if(key in [:ledger | AshAcceptance.Judge.components()],
               do: module(value),
               else: value
             )}

    concat(["#AshAcceptance.Judge<", to_doc(fields, opts), ">"])
  end

  defp module({module, _config}) when is_atom(module), do: module
  defp module(nil), do: nil
  defp module(_other), do: :redacted
end
