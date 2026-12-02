defmodule AshAcceptance.Journeys do
  @moduledoc """
  What the plan reads from a journey's IR beyond the shared vocabulary: whether
  it may evidence acceptance, and which stacks it runs on. Both live here, behind
  one function each, because ash_journeys does not declare either yet.

    * `eligible?/1`. A journey evidences acceptance when its purposes include
      `:acceptance`. **Until ash_journeys declares a `purpose` (P6-J1), every
      journey is eligible**: `AshAcceptance.Vocabulary.journey_purpose?/0` reads
      whether its journey entity has the option. Once it does, a journey whose IR
      has no `"purpose"` has the default, `[:docs]`, and is not eligible.
    * `stacks/1`. The stacks a journey runs on, from its IR's `"stacks"`. No
      journey declares any yet, so a criterion with `across stacks:` finds every
      stack missing: reported, never read as covered.
  """

  alias AshAcceptance.Vocabulary

  @doc "Whether the journey whose IR is `ir` may evidence a criterion (see the moduledoc)."
  @spec eligible?(map()) :: boolean()
  def eligible?(ir), do: eligible?(ir, Vocabulary.journey_purpose?())

  @doc false
  def eligible?(_ir, false), do: true
  def eligible?(ir, true), do: "acceptance" in List.wrap(ir["purpose"] || ["docs"])

  @doc "The stacks the journey whose IR is `ir` runs on (see the moduledoc)."
  @spec stacks(map()) :: [String.t()]
  def stacks(ir), do: List.wrap(ir["stacks"])

  @doc "How journeys are chosen, in one sentence for a report."
  @spec eligibility() :: String.t()
  def eligibility, do: eligibility(Vocabulary.journey_purpose?())

  @doc false
  def eligibility(false),
    do: "every journey: ash_journeys declares no journey purpose yet, so none is excluded"

  def eligibility(true), do: "journeys whose purposes include acceptance"
end
