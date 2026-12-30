defmodule Mix.Tasks.AshAcceptance.Certify do
  @shortdoc "Compiles a certification candidate from recorded runs, with no database"
  @moduledoc """
  `mix ash_acceptance.certify RUNS_DIR --out DIR --commit SHA --tree-id SHA [--world MODULE] [--checks PATH] [--attestations PATH] [--bands PATH] [--specs M1,M2] [--journeys J1,J2]`

  Reads every run manifest under `RUNS_DIR`, compiles the declared criteria
  against the declared journeys for the tree `--commit`/`--tree-id` name, with
  the judge in `config :ash_acceptance, :judge`, and writes into `--out`
  (`AshAcceptance.Certify.compile/2`):

    * `candidate.json` — the candidate, a person reviews and two sign;
    * `ledger.jsonl` — every model decision and verdict, recorded before it
      was used;
    * `runs/<run id>/<journey>/<locale>/` — each run the candidate used.

  `--world MODULE` names the host's `AshAcceptance.Evidence.World`, which
  places a criterion's fixtures in a run's evidence (the row a `rows of:`,
  `cell row:` or `text row:` reads, a `fixture(key, attr)` value). Without
  it every observation that needs a fixture's place is `unknown`, so its
  criterion is `insufficient`, never `met`. A module that is not loaded or
  does not implement the behaviour refuses the compile.
  `--checks PATH` names a file of recorded host-check results
  (`AshAcceptance.Checks`) that decides the criteria declared with `check:`.
  `--attestations PATH` names a file of attestations
  (`AshAcceptance.Attestation`): criterion id => who attests a criterion, as
  `mix ash_acceptance.attest` writes it. An attested criterion with an
  attestation for its current wording is `attested`; one set aside is named
  with why. `--bands PATH` names the band table a person certified
  (`AshAcceptance.Bands`, as `mix ash_acceptance.bands` writes it), handed to
  the judge as its band table in place of any configured one: a judged result
  it admits is a fact; without a certified table every judged result is
  `review`. The candidate's `versions` record the table, and the statement
  of a signed certification names it. A manifest, checks file, attestations
  file or band table file that does not read (or is not a certified table)
  refuses the compile.
  `--specs` and `--journeys` override `config :ash_acceptance, specs:` and
  `config :ash_journeys, journeys:` with comma-separated module names.

  A run of another tree, a retried or flaky run, is listed in the candidate's
  `excluded` and printed, and not kept. A manifest, a checks file, an
  attestations file or a band table file that does not read, a refusal (the output already holds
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
    world: :string,
    checks: :string,
    attestations: :string,
    bands: :string,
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
        "[--world MODULE] [--checks PATH] [--attestations PATH] [--bands PATH] " <>
        "[--specs M1,M2] [--journeys J1,J2]"

  defp certify(runs_dir, opts) do
    Mix.Task.run("compile")
    Mix.Task.run("app.config")

    case Certify.compile(runs_dir,
           out: opts[:out],
           commit: opts[:commit],
           tree_id: opts[:tree_id],
           world: world(opts[:world]),
           checks: opts[:checks],
           attestations: opts[:attestations],
           bands: opts[:bands],
           specs: Mix.AshAcceptance.modules(opts[:specs]),
           journeys: Mix.AshAcceptance.modules(opts[:journeys])
         ) do
      {:ok, result} ->
        Mix.shell().info(format(result))

      {:error, {:judge_unavailable, _} = refused} ->
        Mix.raise("ash_acceptance.certify: " <> Certify.describe(refused))

      {:error, message} ->
        Mix.raise("ash_acceptance.certify: " <> message)
    end
  end

  defp world(nil), do: nil

  defp world(name) do
    case Mix.AshAcceptance.modules(name) do
      [module] -> module
      _ -> Mix.raise("ash_acceptance.certify: --world names one module (got #{inspect(name)})")
    end
  end

  @doc false
  def format(%{candidate: candidate, out: out, used: used, excluded: excluded}) do
    kept = Enum.count(used, &Certify.journey_run?/1)

    ([
       "ash_acceptance.certify: #{verdicts(candidate.summary)} for commit " <>
         String.slice(candidate.tree["commit"], 0, 12),
       "ash_acceptance.certify: " <> band_table(candidate.versions["judge"]),
       "ash_acceptance.certify: wrote candidate.json, ledger.jsonl and #{kept} runs in #{out}"
     ] ++ Enum.map(excluded, &excluded_line/1))
    |> Enum.join("\n")
  end

  defp band_table(nil), do: "no criterion was judged"

  defp band_table(judge) do
    case judge["band_table_certification"] do
      %{"version" => version, "certified_by" => by} = t ->
        "judged results banded under band table #{version} certified by #{by}" <>
          if(t["certified_at"], do: " at #{t["certified_at"]}", else: "") <>
          if(t["family"], do: " (family #{t["family"]})", else: "") <> minimum(t)

      nil ->
        "no certified band table: every judged result is review"
    end
  end

  defp minimum(%{"min_confidence" => min}) when is_number(min),
    do: ", at verdict confidence #{min} or more"

  defp minimum(_table),
    do: "; it states no minimum verdict confidence, so it admits nothing"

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
end
