defmodule AshAcceptance.Dsl.Observe do
  @moduledoc """
  One block of observations, made on the screen the criterion's `act` leaves the
  persona on, or after the interactions `after` lists (in order). `fixture` adds a
  fixture the block alone needs. `app` is the app it observes in (and its `after`
  interactions are performed in), in a spec about more than one; the
  criterion's app when it names none.
  """

  defstruct [:scope, :fixture, :app, after: [], observations: [], __spark_metadata__: nil]

  @type t :: %__MODULE__{
          app: atom() | nil,
          after: keyword(),
          fixture: AshAcceptance.Dsl.Criterion.fixture() | nil,
          observations: [AshAcceptance.Dsl.Observation.t()]
        }

  @doc false
  # `observe after: [...] do … end` arrives with its keywords as `scope`.
  def transform(%__MODULE__{scope: scope} = observe) when is_list(scope) do
    {:ok,
     %{
       observe
       | after: Keyword.get(scope, :after, observe.after),
         fixture: Keyword.get(scope, :fixture, observe.fixture),
         app: Keyword.get(scope, :app, observe.app),
         scope: nil
     }}
  end

  def transform(observe), do: {:ok, observe}
end
