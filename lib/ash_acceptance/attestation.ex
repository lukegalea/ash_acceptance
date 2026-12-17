defmodule AshAcceptance.Attestation do
  @moduledoc """
  A person's attestation of a criterion, as `AshAcceptance.Compile.run/4`'s
  `attestations:` takes it: under the criterion's id, naming who attests
  (`"by"`), optionally when (`"at"`), and — filled in for you by
  `entry/3` — the criterion's current `version` and the `wording_hash/1` of
  its current wording, so changing the wording or the version needs a new
  attestation.

  A file of them, `{"<criterion id>": {...}}`, is what
  `AshAcceptance.Certify.compile/2` reads (`attestations:`, a path) and what
  `mix ash_acceptance.attest` writes: one entry per criterion, merged into
  the file, never overwriting another criterion's entry.
  """

  alias AshAcceptance.{Compile, Specs}
  alias AshAcceptance.Gate

  @doc """
  Loads an attestations file: a JSON object of criterion id => attestation
  (`AshAcceptance.Certify.compile/2` reads it). A file that does not read,
  or is not an object of objects, refuses with why.
  """
  @spec load(Path.t()) :: {:ok, %{String.t() => map()}} | {:error, String.t()}
  def load(path) do
    with {:ok, bytes} <- File.read(path),
         {:ok, entries} <- decode(bytes) do
      {:ok, entries}
    else
      {:error, %Jason.DecodeError{} = error} ->
        {:error, "attestations file is not valid JSON: #{Exception.message(error)}"}

      {:error, reason} when is_atom(reason) ->
        {:error, "attestations file cannot be read: #{:file.format_error(reason)}"}

      {:error, message} when is_binary(message) ->
        {:error, message}
    end
  end

  # A JSON object may name the same criterion twice; Jason keeps the last, so
  # a signer would not see it. Read it once with the keys' order kept and
  # refuse a duplicate, then read it plainly.
  defp decode(bytes) do
    case Jason.decode(bytes, objects: :ordered_objects) do
      {:ok, %Jason.OrderedObject{values: pairs}} ->
        with :ok <- duplicates(pairs),
             {:ok, entries} <- Jason.decode(bytes),
             :ok <- entries(entries) do
          {:ok, entries}
        end

      {:ok, _other} ->
        {:error, "attestations file must be a JSON object of criterion id => attestation"}

      error ->
        error
    end
  end

  defp duplicates(pairs) do
    case Enum.frequencies_by(pairs, fn {key, _} -> key end)
         |> Enum.find(fn {_key, count} -> count > 1 end) do
      nil ->
        :ok

      {key, _count} ->
        {:error, "attestations file names criterion #{inspect(key)} more than once"}
    end
  end

  defp entries(json) when is_map(json) do
    if Enum.all?(json, fn {_id, entry} ->
         is_map(entry) or is_struct(entry, Jason.OrderedObject)
       end),
       do: :ok,
       else: {:error, "attestations file must be a JSON object of criterion id => attestation"}
  end

  defp entries(_other),
    do: {:error, "attestations file must be a JSON object of criterion id => attestation"}

  @doc """
  The attestation entry for criterion `id` of the declared criteria
  `declared` (`AshAcceptance.Specs.declared/1`), as it stands now: `by:`
  (required, written text), `at:` (optional), the criterion's current
  `version`, and `AshAcceptance.Compile.wording_hash/1` of its current
  wording. An unknown id, a criterion not declared `attested by:`, and a
  blank attester, each refuse with why.
  """
  @spec entry(Specs.declared(), String.t(), keyword()) :: {:ok, map()} | {:error, String.t()}
  def entry(declared, id, opts) do
    case Map.fetch(declared, id) do
      :error ->
        {:error, "no criterion #{inspect(id)} is declared"}

      {:ok, entry} ->
        ir = entry.ir

        cond do
          entry.retired ->
            {:error, "criterion #{id} is retired: #{entry.retired}"}

          is_nil(ir["attested"]) ->
            {:error, "criterion #{id} is not declared attested; there is nothing to attest"}

          not Gate.written?(opts[:by]) ->
            {:error, "--by must name who attests"}

          bad_at?(opts[:at]) ->
            {:error, "--at must be an ISO8601 time (got #{inspect(opts[:at])})"}

          true ->
            {:ok,
             %{
               "by" => opts[:by],
               "at" => opts[:at],
               "version" => ir["version"],
               "wording_hash" => Compile.wording_hash(ir["wording"])
             }
             |> Map.reject(fn {_k, v} -> is_nil(v) end)}
        end
    end
  end

  defp bad_at?(nil), do: false

  defp bad_at?(at),
    do: not match?({:ok, _, _}, DateTime.from_iso8601(at))

  @doc """
  Merges `entries` into the attestations file at `path`: entries already in
  the file are kept, each entry named by its criterion id replaces only that
  id's entry. A missing file merges into an empty map; a file that does not
  read refuses with why.
  """
  @spec merge(Path.t(), %{String.t() => map()}) ::
          {:ok, %{String.t() => map()}} | {:error, String.t()}
  def merge(path, entries) do
    existing =
      if File.exists?(path) do
        load(path)
      else
        {:ok, %{}}
      end

    case existing do
      {:ok, existing} -> {:ok, Map.merge(existing, entries)}
      {:error, _reason} = error -> error
    end
  end
end
