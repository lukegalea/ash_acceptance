defmodule Mix.Tasks.AshAcceptance.Attest do
  @shortdoc "Writes an attestation entry for a declared attested criterion"
  @moduledoc """
  `mix ash_acceptance.attest CRITERION_ID --by NAME [--at ISO8601] --out FILE`

  Reads the declared criteria (`config :ash_acceptance, specs: [...]`) and
  writes, into `--out`, the attestation entry for `CRITERION_ID` as it stands
  now: who attests (`--by`), optionally when (`--at`), the criterion's current
  `version`, and the hash of its current wording
  (`AshAcceptance.Compile.wording_hash/1`) — everything
  `AshAcceptance.Compile.run/4`'s `attestations:` and
  `mix ash_acceptance.certify --attestations` need, without hand-computing
  hashes.

  `--out` is merged into, not replaced: entries already in the file for other
  criteria are kept, and only `CRITERION_ID`'s entry is written.

  A criterion that is not declared, a criterion not declared with
  `attested by:`, a blank `--by`, and an `--out` file that does not read,
  each refuse with why, and nothing is written.
  """

  use Mix.Task

  alias AshAcceptance.{Attestation, Json}

  @switches [by: :string, at: :string, out: :string]

  @impl true
  def run(args) do
    case OptionParser.parse(args, strict: @switches) do
      {opts, [id], []} ->
        if is_binary(opts[:by]) and is_binary(opts[:out]) do
          attest(id, opts)
        else
          usage()
        end

      _ ->
        usage()
    end
  end

  defp usage,
    do:
      Mix.raise(
        "usage: mix ash_acceptance.attest CRITERION_ID --by NAME [--at ISO8601] --out FILE"
      )

  defp attest(id, opts) do
    declared = Mix.AshAcceptance.declared!()

    with {:ok, entry} <- Attestation.entry(declared, id, by: opts[:by], at: opts[:at]),
         {:ok, merged} <- Attestation.merge(opts[:out], %{id => entry}) do
      File.mkdir_p!(Path.dirname(opts[:out]))
      File.write!(opts[:out], Json.encode!(merged))

      Mix.shell().info(
        "ash_acceptance.attest: #{id} attested by #{entry["by"]}" <>
          unless(entry["at"], do: "", else: " at #{entry["at"]}") <>
          " (version #{entry["version"]}) into #{opts[:out]}"
      )
    else
      {:error, reason} -> Mix.raise("ash_acceptance.attest: " <> reason)
    end
  end
end
