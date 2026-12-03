defmodule AshAcceptance.Evidence.World do
  @moduledoc """
  What the compiler needs to know about the host's seeded world to read a
  fixture in a run's evidence. The host implements it beside its
  `AshJourneys.World`, and passes it to `AshAcceptance.Compile` as `world:`.

  Both callbacks answer for one run (`context`: its `journey`, `locale`,
  `run_id` and `stack`), so a world that seeds per-run values can say which.
  Either may answer `:unknown`; an observation that needs the answer is then
  unknown, never a pass. A compile given no world reads every fixture as
  `:unknown`.
  """

  @typedoc "A fixture as the IR writes it: `[kind, key]`."
  @type fixture :: [String.t()]

  @typedoc "The run a question is asked for."
  @type context :: %{
          journey: String.t(),
          locale: String.t(),
          run_id: String.t(),
          stack: String.t() | nil
        }

  @doc """
  How to find the fixture's record among a table's data-model records: the
  fields and values that identify it, e.g. `%{"email" => "dana@example.com"}` or
  `%{"id" => "…"}`. A record matches when each field equals the value given.
  """
  @callback row(fixture(), context()) :: {:ok, %{String.t() => term()}} | :unknown

  @doc """
  The value of a fixture's `attribute` as the run's page would show it, with the
  `opts` the criterion gave (`fixture(key, attribute, format: :date)`), e.g. a
  date formatted for the run's locale. A list is a list of values.
  """
  @callback attribute(fixture(), attribute :: String.t(), opts :: map(), context()) ::
              {:ok, term()} | :unknown
end
