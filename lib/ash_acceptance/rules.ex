if Code.ensure_loaded?(AshRules.Evaluator.Set) do
  defmodule AshAcceptance.Rules do
    @moduledoc """
    The compiler's deterministic facts, partitioned by ash_rules' own set
    evaluator (`AshRules.membership/4`), compiled only when ash_rules is a
    dependency of the host.

    The fact schema has two predicates: `acceptance_holds` (boolean, `missing:
    :unknown`: an observation with no deciding fact is unknown, never false) and
    `acceptance_observed` (every fact, so each observation is in the set). The
    partition is the subjects with `acceptance_holds == true` (`in`), `false`
    (`out`), and neither (`unknown`); it equals `AshAcceptance.Evidence.Fact`'s
    own `partition`, which a test holds it to.
    """

    alias AshAcceptance.Evidence.Fact
    alias AshRules.Ir.{FactSchema, Predicate, Var}

    @doc "The fact schema the triples are written against."
    @spec schema() :: FactSchema.t()
    def schema do
      FactSchema.new([
        %AshRules.Ir.Fact{
          name: :acceptance_holds,
          type: :boolean,
          cardinality: :one,
          missing: :unknown,
          description: "the acceptance observation holds in this run's evidence",
          dependencies: [],
          sensitive?: false,
          tenant_scoped?: false
        },
        %AshRules.Ir.Fact{
          name: :acceptance_observed,
          type: :boolean,
          cardinality: :one,
          missing: :no_fact,
          description: "the acceptance observation was evaluated in this run",
          dependencies: [],
          sensitive?: false,
          tenant_scoped?: false
        }
      ])
    end

    @doc "The `in` / `out` / `unknown` partition of `facts`' subjects, by ash_rules."
    @spec partition([Fact.t()]) ::
            {:ok, %{in: [String.t()], out: [String.t()], unknown: [String.t()]}}
            | {:error, term()}
    def partition(facts) do
      predicate = Predicate.new(:has, Var.new(:observation), :acceptance_holds, true)

      with {:ok, membership} <- AshRules.membership(schema(), [predicate], Fact.triples(facts)) do
        {:ok, %{in: membership.in, out: membership.out, unknown: membership.unknown}}
      end
    end
  end
end
