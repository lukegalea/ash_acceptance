defmodule AshAcceptance.EvidenceRecord.Source do
  @moduledoc """
  Where a host's evidence records come from: a behaviour the host implements
  over its own rows, so this package never depends on the package that keeps
  them.

      defmodule MyApp.Acceptance.ControlEvidence do
        @behaviour AshAcceptance.EvidenceRecord.Source

        @impl true
        def fetch(id, _opts) do
          with {:ok, row} <- MyApp.Compliance.get_evidence(id) do
            AshAcceptance.EvidenceRecord.new(%{
              "id" => row.id,
              "source" => "controls",
              "observed_at" => row.collected_at,
              "valid_until" => DateTime.add(row.collected_at, row.freshness_days, :day),
              "fields" => row.attributes
            })
          end
        end
      end

      {:ok, records} =
        AshAcceptance.EvidenceRecord.Source.fetch_all(MyApp.Acceptance.ControlEvidence, ids)

  A source reads; it never writes. It reports when the record was observed and
  until when it is valid; the compile, not the source, decides whether it is
  fresh.
  """

  alias AshAcceptance.EvidenceRecord

  @doc "The record with id `ref`, as evidence. `opts` are the host's own."
  @callback fetch(ref :: term(), opts :: keyword()) ::
              {:ok, EvidenceRecord.t()} | {:error, term()}

  @doc """
  Every record of `refs` from `source`, in order. Stops at the first error: an
  evidence set with a record missing is not evidence.
  """
  @spec fetch_all(module(), [term()], keyword()) ::
          {:ok, [EvidenceRecord.t()]} | {:error, term()}
  def fetch_all(source, refs, opts \\ []) do
    Enum.reduce_while(refs, {:ok, []}, fn ref, {:ok, acc} ->
      case source.fetch(ref, opts) do
        {:ok, %EvidenceRecord{} = record} -> {:cont, {:ok, acc ++ [record]}}
        {:ok, other} -> {:halt, {:error, {ref, {:not_an_evidence_record, other}}}}
        {:error, reason} -> {:halt, {:error, {ref, reason}}}
      end
    end)
  end
end
