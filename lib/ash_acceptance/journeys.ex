defmodule AshAcceptance.Journeys do
  @moduledoc """
  What the plan reads from a journey's IR beyond the shared vocabulary: whether
  it may evidence acceptance, and which stacks it runs on, behind one function
  each.

    * `eligible?/1`. A journey evidences acceptance when its purposes include
      `:acceptance`, read with `AshJourneys.Purpose.of/1`. A journey that declares
      no purpose has the default, `[:docs]`, and is not eligible.
    * `stacks/1`. The stacks a journey runs on, from its IR's `"stacks"`. No
      journey declares any yet, so a criterion with `across stacks:` finds every
      stack missing: reported, never read as covered.
  """

  @doc "Whether the journey whose IR is `ir` may evidence a criterion (see the moduledoc)."
  @spec eligible?(map()) :: boolean()
  def eligible?(ir), do: :acceptance in AshJourneys.Purpose.of(ir)

  @doc "The stacks the journey whose IR is `ir` runs on (see the moduledoc)."
  @spec stacks(map()) :: [String.t()]
  def stacks(ir), do: List.wrap(ir["stacks"])

  @doc "How journeys are chosen, in one sentence for a report."
  @spec eligibility() :: String.t()
  def eligibility, do: "journeys whose purposes include acceptance"
end
