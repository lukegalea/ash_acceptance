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

  @doc "Comma-separated module names, as the tasks' `--specs` and `--journeys` take."
  @spec modules(String.t() | nil) :: [module()] | nil
  def modules(nil), do: nil

  def modules(names) do
    names
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(&module!/1)
  end

  defp module!(name) do
    if Regex.match?(~r/\A[A-Z][A-Za-z0-9_]*(\.[A-Z][A-Za-z0-9_]*)*\z/, name),
      # The `Elixir.` prefix: a bare `String.to_atom/1` would build the
      # unprefixed atom, which is never a module.
      do: String.to_atom("Elixir." <> name),
      else: Mix.raise("ash_acceptance: #{inspect(name)} is not a module name")
  end
end
