defmodule AshAcceptance.Candidate do
  @moduledoc """
  The certification candidate of one source tree: every criterion's verdict
  with its reasons, the facts and judgments behind it, the evidence it read
  (each run's manifest digest and each atom's digest), and the versions it was
  compiled with (IR and plan formats, each model's identity, the prompts, the
  band table). A QA team reviews and signs it (P6-A3); nothing here changes it.

  It is read-only: built once, at the end of a compile that finished, with
  `complete: true` and its `digest`, the SHA-256 of its canonical JSON without
  the digest. There is no function that updates one, and `verify/1` refuses a
  candidate whose content no longer hashes to its digest. A compile that stopped
  builds none.
  """

  @format 1

  @enforce_keys [:tree, :criteria, :runs, :excluded, :versions, :summary, :digest]
  defstruct [
    :tree,
    :criteria,
    :runs,
    :excluded,
    :versions,
    :summary,
    :digest,
    format: @format,
    complete: true
  ]

  @type t :: %__MODULE__{
          format: pos_integer(),
          complete: true,
          tree: map(),
          criteria: [map()],
          runs: [map()],
          excluded: [map()],
          versions: map(),
          summary: map(),
          digest: String.t()
        }

  @doc "The candidate format version."
  @spec format() :: pos_integer()
  def format, do: @format

  @doc false
  # Only `AshAcceptance.Compile` builds one.
  @spec build(map()) :: t()
  def build(%{tree: tree, criteria: criteria, runs: runs, excluded: excluded, versions: versions}) do
    criteria = Enum.sort_by(criteria, & &1["id"])

    summary =
      Map.new(AshAcceptance.Verdict.verdicts(), fn v ->
        {v, Enum.count(criteria, &(&1["verdict"] == v))}
      end)

    body = %{
      "format" => @format,
      "complete" => true,
      "tree" => tree,
      "criteria" => criteria,
      "runs" => runs,
      "excluded" => excluded,
      "versions" => versions,
      "summary" => summary
    }

    %__MODULE__{
      tree: tree,
      criteria: criteria,
      runs: runs,
      excluded: excluded,
      versions: versions,
      summary: summary,
      digest: digest(body)
    }
  end

  @doc "The candidate as JSON data, its digest included."
  @spec to_json(t()) :: map()
  def to_json(%__MODULE__{} = c) do
    %{
      "format" => c.format,
      "complete" => c.complete,
      "tree" => c.tree,
      "criteria" => c.criteria,
      "runs" => c.runs,
      "excluded" => c.excluded,
      "versions" => c.versions,
      "summary" => c.summary,
      "digest" => c.digest
    }
  end

  @doc "The candidate as JSON text: sorted keys, a final newline."
  @spec encode(t()) :: String.t()
  def encode(%__MODULE__{} = c), do: AshAcceptance.Json.encode!(to_json(c))

  @doc "Whether a candidate (or its JSON data) is complete and hashes to its digest."
  @spec verify(t() | map()) :: :ok | {:error, String.t()}
  def verify(%__MODULE__{} = c), do: c |> to_json() |> verify()

  def verify(%{"digest" => digest, "complete" => true} = json) do
    if digest(Map.delete(json, "digest")) == digest,
      do: :ok,
      else: {:error, "the candidate does not hash to its digest"}
  end

  def verify(%{}), do: {:error, "the candidate is not complete"}

  defp digest(body) do
    body
    |> Jason.encode!()
    |> Jason.decode!()
    |> AshJourneys.Ir.canonical_json()
    |> AshAcceptance.Evidence.Atom.sha256()
  end
end
