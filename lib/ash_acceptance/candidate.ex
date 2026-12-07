defmodule AshAcceptance.Candidate do
  @moduledoc """
  The certification candidate of one source tree: every criterion's verdict
  with its reasons, the facts and judgments behind it, the evidence it read
  (each run's manifest digest and each atom's digest), and the versions it was
  compiled with (IR and plan formats, each model's identity, the prompts, the
  band table). A person reviews it and two sign it (`AshAcceptance.Certification`);
  nothing here changes it.

  `atoms` holds every atom a criterion's `evidence` names and every atom a
  stage-3 decision judged, as `AshAcceptance.Evidence.Atom.to_json/1` gives it:
  its address, kind, text, value, figure (file and `file_sha256`) and digest. It
  is what a reviewer reads as the cited evidence, what a certification
  statement's evidence digests are checked against, and what a host's ledger
  import checks each decision row against, so no decision is bound by shape
  alone.

  It is read-only: built once, at the end of a compile that finished, with
  `complete: true` and its `digest`, the SHA-256 of its canonical JSON without
  the digest. There is no function that updates one, and `verify/1` refuses a
  candidate whose content no longer hashes to its digest. A compile that stopped
  builds none.
  """

  @format 2

  @enforce_keys [:tree, :criteria, :runs, :excluded, :versions, :summary, :digest]
  defstruct [
    :tree,
    :criteria,
    :runs,
    :excluded,
    :versions,
    :summary,
    :digest,
    atoms: %{},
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
          atoms: %{String.t() => map()},
          digest: String.t()
        }

  @doc "The candidate format version."
  @spec format() :: pos_integer()
  def format, do: @format

  @doc false
  # Only `AshAcceptance.Compile` builds one.
  @spec build(map()) :: t()
  def build(
        %{tree: tree, criteria: criteria, runs: runs, excluded: excluded, versions: versions} =
          input
      ) do
    criteria = Enum.sort_by(criteria, & &1["id"])
    atoms = Map.get(input, :atoms, %{})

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
      "summary" => summary,
      "atoms" => atoms
    }

    %__MODULE__{
      tree: tree,
      criteria: criteria,
      runs: runs,
      excluded: excluded,
      versions: versions,
      summary: summary,
      atoms: atoms,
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
      "atoms" => c.atoms,
      "digest" => c.digest
    }
  end

  @doc "The candidate as JSON text: sorted keys, a final newline."
  @spec encode(t()) :: String.t()
  def encode(%__MODULE__{} = c), do: AshAcceptance.Json.encode!(to_json(c))

  @doc """
  Whether a candidate (or its JSON data) is complete and hashes to its digest,
  and, from format 2, whether every atom hashes to its own digest and every
  criterion's `evidence` names an atom it carries, with that atom's digest.
  """
  @spec verify(t() | map()) :: :ok | {:error, String.t()}
  def verify(%__MODULE__{} = c), do: c |> to_json() |> verify()

  def verify(%{"digest" => digest, "complete" => true} = json) do
    cond do
      digest(Map.delete(json, "digest")) != digest ->
        {:error, "the candidate does not hash to its digest"}

      (json["format"] || 1) < 2 ->
        :ok

      true ->
        verify_atoms(json)
    end
  end

  def verify(%{}), do: {:error, "the candidate is not complete"}

  @doc """
  Every atom digest the candidate's criteria cite as evidence, by atom id: what a
  certification statement names.
  """
  @spec evidence(t() | map()) :: %{String.t() => String.t()}
  def evidence(%__MODULE__{} = c), do: c |> to_json() |> evidence()

  def evidence(%{"criteria" => criteria}) do
    criteria
    |> Enum.flat_map(&Map.to_list(&1["evidence"] || %{}))
    |> Map.new()
  end

  defp verify_atoms(json) do
    atoms = json["atoms"] || %{}

    bad_atom =
      Enum.find(atoms, fn {id, atom} ->
        not is_map(atom) or atom["id"] != id or
          AshAcceptance.Evidence.Atom.json_digest(atom) != atom["digest"]
      end)

    bad_evidence =
      Enum.find(evidence(json), fn {id, d} -> get_in(atoms, [id, "digest"]) != d end)

    cond do
      bad_atom ->
        {:error, "atom #{elem(bad_atom, 0)} does not hash to its digest"}

      bad_evidence ->
        {:error,
         "the evidence of atom #{elem(bad_evidence, 0)} is not the atom the candidate carries"}

      true ->
        :ok
    end
  end

  defp digest(body) do
    body
    |> Jason.encode!()
    |> Jason.decode!()
    |> AshJourneys.Ir.canonical_json()
    |> AshAcceptance.Evidence.Atom.sha256()
  end
end
