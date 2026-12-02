defmodule AshAcceptance.Dsl.Entities do
  @moduledoc false
  # Builds the observation entities of `AshAcceptance.Dsl`, which all share a target.

  @doc false
  def observation(name, kind, describe, example, args, schema) do
    %Spark.Dsl.Entity{
      name: name,
      describe: describe,
      examples: List.wrap(example),
      target: AshAcceptance.Dsl.Observation,
      args: args,
      auto_set_fields: [kind: kind],
      imports: [AshAcceptance.Helpers],
      schema: schema
    }
  end
end
