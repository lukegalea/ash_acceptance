defmodule Mix.Tasks.AshAcceptance.Certify do
  @shortdoc "Compiles a certification candidate from recorded runs, with no database"
  @moduledoc """
  `mix ash_acceptance.certify RUNS_DIR --out DIR --commit SHA --tree-id SHA [--checks PATH] [--specs M1,M2] [--journeys J1,J2]`

  Reads every run manifest under `RUNS_DIR`, compiles the declared criteria
  against the declared journeys for the tree `--commit`/`--tree-id` name, with
  the judge in `config :ash_acceptance, :judge`, and writes into `--out`
  (`AshAcceptance.Certify.compile/2`):

    * `candidate.json` — the candidate, a person reviews and two sign;
    * `ledger.jsonl` — every model decision and verdict, recorded before it
      was used;
    * `runs/<run id>/<journey>/<locale>/` — each run the candidate used.

  `--checks PATH` names a file of recorded host-check results
  (`AshAcceptance.Checks`) that decides the criteria declared with `check:`.
  `--attestations PATH` names a file of attestations
  (`AshAcceptance.Attestation`): criterion id => who attests a criterion, as
  `mix ash_acceptance.attest` writes it. An attested criterion with an
  attestation for its current wording is `attested`; one set aside is named
  with why. A manifest, checks file or attestations file that does not read
  refuses the compile.
  `--specs` and `--journeys` override `config :ash_acceptance, specs:` and
  `config :ash_journeys, journeys:` with comma-separated module names.

  A run of another tree, a retried or flaky run, is listed in the candidate's
  `excluded` and printed, and not kept. A manifest, a checks file or an
  attestations file that does not read, a refusal (the output already holds
  a candidate or a ledger, a SHA that is not full), and an unavailable
  judge, each exit non-zero with
  why, and nothing is written.
  """

  use Mix.Task

  alias AshAcceptance.{Certify, Verdict}

  @switches [
    out: :string,
    commit: :string,
    tree_id: :string,
    checks: :string,
    attestations: :string,
    specs: :string,
    journeys: :string
  ]

  @impl true
  def run(args) do
    case OptionParser.parse(args, strict: @switches) do
      {opts, [runs_dir], []} ->
        if required?(opts), do: certify(runs_dir, opts), else: usage()

      _ ->
        usage()
    end
  end

  defp usage, do: Mix.raise(usage_message())

  defp required?(opts),
    do: is_binary(opts[:out]) and is_binary(opts[:commit]) and is_binary(opts[:tree_id])

  defp usage_message,
    do:
      "usage: mix ash_acceptance.certify RUNS_DIR --out DIR --commit SHA --tree-id SHA " <>
        "[--checks PATH] [--specs M1,M2] [--journeys J1,J2]"

  defp certify(runs_dir, opts) do
    Mix.Task.run("compile")
    Mix.Task.run("app.config")

    case Certify.compile(runs_dir,
           out: opts[:out],
           commit: opts[:commit],
           tree_id: opts[:tree_id],
           checks: opts[:checks],
           attestations: opts[:attestations],
           specs: modules(opts[:specs]),
           journeys: modules(opts[:journeys])
         ) do
      {:ok, result} ->
        Mix.shell().info(format(result))

      {:error, {:judge_unavailable, _} = refused} ->
        Mix.raise("ash_acceptance.certify: " <> Certify.describe(refused))

      {:error, message} ->
        Mix.raise("ash_acceptance.certify: " <> message)
    end
  end

  @doc false
  def format(%{candidate: candidate, out: out, used: used, excluded: excluded}) do
    kept = Enum.count(used, &Certify.journey_run?/1)

    ([
       "ash_acceptance.certify: #{verdicts(candidate.summary)} for commit " <>
         String.slice(candidate.tree["commit"], 0, 12),
       "ash_acceptance.certify: wrote candidate.json, ledger.jsonl and #{kept} runs in #{out}"
     ] ++ Enum.map(excluded, &excluded_line/1))
    |> Enum.join("\n")
  end

  defp verdicts(summary) do
    order = Verdict.verdicts()

    parts =
      summary
      |> Enum.sort_by(fn {verdict, _count} -> Enum.find_index(order, &(&1 == verdict)) end)
      |> Enum.reject(fn {_verdict, count} -> count == 0 end)
      |> Enum.map(fn {verdict, count} -> "#{count} #{verdict}" end)

    if parts == [], do: "no criteria", else: Enum.join(parts, ", ")
  end

  defp excluded_line(run) do
    codes = run["reasons"] |> Enum.map(& &1["code"]) |> Enum.join(", ")

    "ash_acceptance.certify: excluded #{run["run_id"]} #{run["journey"]} " <>
      "(#{run["locale"]}): #{codes}"
  end

  defp modules(nil), do: nil

  defp modules(names) do
    names
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(&module!/1)
  end

  defp module!(name) do
    if Regex.match?(~r/\A[A-Z][A-Za-z0-9_]*(\.[A-Z][A-Za-z0-9_]*)*\z/, name),
      # The `Elixir.` prefix: a bare `String.to_atom/1` would build the
      # unprefixed atom, which is never a module.
      do: String.to_atom("Elixir." <> name),
      else: Mix.raise("ash_acceptance.certify: #{inspect(name)} is not a module name")
  end
end
