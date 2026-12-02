defmodule Mix.AshAcceptance do
  @moduledoc false
  # What the ash_acceptance tasks share: the declared criteria and journeys.

  alias AshAcceptance.Specs

  @doc "Compiles and reads `config :ash_acceptance, specs: [...]`. Starts nothing."
  @spec declared!() :: Specs.declared()
  def declared! do
    Mix.Task.run("compile")
    Mix.Task.run("app.config")

    case Specs.declared() do
      {:ok, declared} -> declared
      {:error, problems} -> refuse!("ash_acceptance: the specs do not read", problems)
    end
  end

  @doc "The journeys in `config :ash_journeys, journeys: [...]` (after `declared!/0`)."
  @spec journeys!() :: %{String.t() => map()}
  def journeys! do
    case AshJourneys.Lock.declared() do
      {:ok, journeys} -> journeys
      {:error, problems} -> refuse!("ash_acceptance: the journeys do not read", problems)
    end
  end

  @doc "Raises with every problem, one per line, under `heading`."
  @spec refuse!(String.t(), [String.t()]) :: no_return()
  def refuse!(heading, problems),
    do: Mix.raise(Enum.join([heading | Enum.map(problems, &("  " <> &1))], "\n"))
end
