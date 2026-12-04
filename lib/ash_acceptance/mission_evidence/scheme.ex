defmodule AshAcceptance.MissionEvidence.Scheme do
  @moduledoc """
  The `mission:` reference scheme of an `ash_compliance` control file
  (`AshCompliance.Ownership.ReferenceScheme`): `mission:<goal item>` names the
  mission whose decided runs evidence a control, through the producer that
  `use AshAcceptance.MissionEvidence` declared for it.

      defmodule MyApp.Evidence.Missions do
        use AshAcceptance.MissionEvidence.Scheme,
          producers: [MyApp.Evidence.ReleaseNotesMission]
      end

      config :ash_compliance, reference_schemes: %{"mission" => MyApp.Evidence.Missions}

  `resolve/2` holds when one of the listed producers is the mission's, and is on
  the code path. `proves_producer/2` holds when that producer declares the
  criterion among its controls. Both answer from compiled code alone, as the
  scheme contract asks: nothing is started and no database is read.
  """

  defmacro __using__(opts) do
    quote bind_quoted: [opts: opts] do
      @mission_producers Keyword.fetch!(opts, :producers)

      if Code.ensure_loaded?(AshCompliance.Ownership.ReferenceScheme) do
        @behaviour AshCompliance.Ownership.ReferenceScheme
      end

      @doc "Whether `mission:<value>` names a mission with an evidence producer."
      def resolve(value, _root),
        do: AshAcceptance.MissionEvidence.Scheme.resolve(@mission_producers, value)

      @doc "Whether the producer of `mission:<value>` records evidence for `criterion`."
      def proves_producer(value, criterion),
        do:
          AshAcceptance.MissionEvidence.Scheme.proves_producer(
            @mission_producers,
            value,
            criterion
          )
    end
  end

  @doc "`resolve/2` over `producers` (see the moduledoc)."
  @spec resolve([module()], String.t()) :: :ok | {:error, String.t()}
  def resolve(producers, value) do
    case find(producers, value) do
      {:ok, _producer} -> :ok
      error -> error
    end
  end

  @doc "`proves_producer/2` over `producers` (see the moduledoc)."
  @spec proves_producer([module()], String.t(), String.t()) :: :ok | {:error, String.t()}
  def proves_producer(producers, value, criterion) do
    with {:ok, producer} <- find(producers, value) do
      if criterion in producer.evidence_controls(),
        do: :ok,
        else:
          {:error, "mission #{value} does not declare that it records evidence for #{criterion}"}
    end
  end

  defp find(producers, value) do
    found =
      Enum.find(producers, fn producer ->
        Code.ensure_loaded?(producer) and function_exported?(producer, :__mission_evidence__, 0) and
          producer.__mission_evidence__().mission == value
      end)

    case found do
      nil -> {:error, "no evidence producer is declared for mission #{value}"}
      producer -> {:ok, producer}
    end
  end
end
