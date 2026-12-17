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

  alias AshAcceptance.{Attestation, Json, Specs}

  @switches [by: :string, at: :string, out: :string, specs: :string]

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
        "usage: mix ash_acceptance.attest CRITERION_ID --by NAME [--at ISO8601] --out FILE [--specs M1,M2]"
      )

  defp specs(nil), do: Specs.declared()
  defp specs(names), do: Specs.declared(modules(names))

  defp modules(names) do
    names
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(&module!/1)
  end

  defp module!(name) do
    if Regex.match?(~r/\A[A-Z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)*\z/, name),
      do: String.to_atom("Elixir." <> name),
      else: Mix.raise("ash_acceptance.attest: #{inspect(name)} is not a module name")
  end

  defp attest(id, opts) do
    Mix.Task.run("compile")
    Mix.Task.run("app.config")

    declared =
      case specs(opts[:specs]) do
        {:ok, declared} ->
          declared

        {:error, problems} ->
          Mix.AshAcceptance.refuse!("ash_acceptance.attest: the specs do not read", problems)
      end

    with {:ok, entry} <- Attestation.entry(declared, id, by: opts[:by], at: opts[:at]),
         {:ok, merged} <- Attestation.merge(opts[:out], %{id => entry}) do
      # Written atomically, so a signer never reads half a file.
      dir = Path.dirname(opts[:out])
      File.mkdir_p!(dir)

      tmp =
        Path.join(
          dir,
          "." <> Path.basename(opts[:out]) <> ".tmp#{System.unique_integer([:positive])}"
        )

      File.write!(tmp, Json.encode!(merged))
      File.rename!(tmp, opts[:out])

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
