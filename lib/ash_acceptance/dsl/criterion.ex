defmodule AshAcceptance.Dsl.Criterion do
  @moduledoc """
  One acceptance criterion. `id` is immutable once locked; `version` is bumped
  when its wording or what it observes changes (`AshAcceptance.Lock`).

  It names who (`as`, a persona role), what world (`given`), what they do (`act`,
  an interaction journeys can perform) and in which app (`app`, in a spec about
  more than one), where (`locale`, `across stacks:`), and how it is evidenced:
  `observe` blocks, a host `check`, or `attested by:` a person. It never names a
  journey: `AshAcceptance.Plan` computes which journey steps can evidence it.

  A `deterministic` criterion is decided by its deterministic observations alone:
  no `judged` observation, and no judged contradiction search.
  """

  defstruct [
    :name,
    :id,
    :risk,
    :wording,
    :as,
    :given,
    :act,
    :locale,
    :across,
    :attested,
    :check,
    :procedure,
    :not_met,
    :retired,
    :app,
    :__identifier__,
    version: 1,
    deterministic: false,
    observe: [],
    __spark_metadata__: nil
  ]

  @type fixture :: {atom(), atom() | String.t()}

  @type t :: %__MODULE__{
          name: atom(),
          id: String.t(),
          version: pos_integer(),
          risk: :low | :medium | :high,
          wording: keyword(),
          as: atom() | nil,
          given: keyword() | nil,
          act: keyword() | nil,
          locale: atom() | [atom()] | nil,
          across: keyword() | nil,
          observe: [AshAcceptance.Dsl.Observe.t()],
          deterministic: boolean(),
          attested: keyword() | nil,
          check: keyword() | nil,
          procedure: [String.t()] | nil,
          not_met: String.t() | nil,
          retired: String.t() | nil,
          app: atom() | nil
        }

  @doc "The fixtures the criterion's `given` names, each `{kind, key}`."
  @spec fixtures(t()) :: [fixture()]
  def fixtures(%__MODULE__{given: nil}), do: []

  def fixtures(%__MODULE__{given: given}) do
    List.wrap(given[:fixture]) ++ (given[:fixtures] || [])
  end

  @doc "Every fixture the criterion needs: its `given` ones and its observe blocks' own."
  @spec all_fixtures(t()) :: [fixture()]
  def all_fixtures(%__MODULE__{observe: observe} = criterion) do
    Enum.uniq(fixtures(criterion) ++ Enum.flat_map(observe, &List.wrap(&1.fixture)))
  end

  @doc "The act as `{kind, target}`, or `nil` when the criterion has none."
  @spec act(t()) :: {atom(), term()} | nil
  def act(%__MODULE__{act: [{kind, target}]}), do: {kind, target}
  def act(%__MODULE__{}), do: nil
end
