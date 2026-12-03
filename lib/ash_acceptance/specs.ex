defmodule AshAcceptance.Specs do
  @moduledoc """
  The criteria a host declares: every criterion of the spec modules it names in

      config :ash_acceptance, specs: [MyApp.Acceptance.Offboarding]

  by id, with its IR and hash. Every task reads this.

  A module that is not a spec, a spec its verifiers reject (`AshAcceptance.Info.verify/1`),
  and an id two modules both declare are problems, and no task runs past them.
  """

  alias AshAcceptance.{Info, Ir}

  @typedoc "One declared criterion."
  @type entry :: %{
          module: module(),
          criterion: AshAcceptance.Dsl.Criterion.t(),
          ir: Ir.t(),
          hash: String.t(),
          retired: String.t() | nil
        }

  @typedoc "Declared criteria by id."
  @type declared :: %{String.t() => entry()}

  @doc "The criteria the modules in `config :ash_acceptance, specs: [...]` declare."
  @spec declared() :: {:ok, declared()} | {:error, [String.t()]}
  def declared, do: declared(Application.get_env(:ash_acceptance, :specs, []))

  @doc "The criteria `modules` declare, by id (see the moduledoc)."
  @spec declared([module()]) :: {:ok, declared()} | {:error, [String.t()]}
  def declared(modules) do
    {entries, problems} =
      Enum.flat_map_reduce(modules, [], fn module, problems ->
        cond do
          not Info.spec?(module) ->
            {[], problems ++ ["#{inspect(module)} does not use AshAcceptance.Spec"]}

          match?({:error, _}, Info.verify(module)) ->
            {:error, errors} = Info.verify(module)

            {[],
             problems ++
               Enum.map(
                 errors,
                 &"#{inspect(module)} is rejected by its verifiers: #{message(&1)}"
               )}

          true ->
            {Enum.map(Info.criteria(module), &entry(module, &1)), problems}
        end
      end)

    duplicates =
      for {id, [_, _ | _] = same} <- Enum.group_by(entries, &elem(&1, 0), &elem(&1, 1).module) do
        "criterion id #{inspect(id)} is declared by #{same |> Enum.map(&inspect/1) |> Enum.join(" and ")}; an id is never reused"
      end

    case problems ++ duplicates do
      [] -> {:ok, Map.new(entries)}
      problems -> {:error, problems}
    end
  end

  defp message(%Spark.Error.DslError{message: message}), do: message
  defp message(error), do: Exception.message(error)

  defp entry(module, criterion) do
    ir = Ir.build(criterion, Info.item_of(module, criterion))

    {criterion.id,
     %{
       module: module,
       criterion: criterion,
       ir: ir,
       hash: Ir.hash(ir),
       retired: criterion.retired
     }}
  end
end
