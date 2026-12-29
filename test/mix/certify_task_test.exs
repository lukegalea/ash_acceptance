defmodule Mix.Tasks.AshAcceptanceCertifyTest do
  @moduledoc "The certify task: compiles into --out, and refuses with why."

  # The task reads the application environment and the working directory.
  use ExUnit.Case, async: false

  import AshAcceptance.Test.Evidence

  alias AshAcceptance.Test.{RunDirs, StubJudge}

  setup do
    root =
      Path.join(
        System.tmp_dir!(),
        "ash_acceptance_certify_task_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(root)

    previous = Application.get_env(:ash_acceptance, :judge)
    Application.put_env(:ash_acceptance, :judge, StubJudge.config())
    Mix.shell(Mix.Shell.Process)
    cwd = File.cwd!()
    File.cd!(root)

    on_exit(fn ->
      File.cd!(cwd)
      Mix.shell(Mix.Shell.IO)
      restore(previous)
      File.rm_rf!(root)
    end)

    %{root: root, runs: Path.join(root, "journey-runs"), out: Path.join(root, "certified")}
  end

  defp restore(nil), do: Application.delete_env(:ash_acceptance, :judge)
  defp restore(judge), do: Application.put_env(:ash_acceptance, :judge, judge)

  defp output do
    lines = collect([])

    if lines == [], do: flunk("the task printed nothing"), else: Enum.join(lines, "\n")
  end

  defp collect(acc) do
    receive do
      {:mix_shell, :info, [message]} -> collect(acc ++ [message])
    after
      0 -> acc
    end
  end

  defp args(runs, out),
    do: [
      runs,
      "--out",
      out,
      "--commit",
      tree().commit,
      "--tree-id",
      tree().id,
      "--specs",
      "AshAcceptance.Test.OffboardingSpec",
      "--journeys",
      "AshAcceptance.Test.Journeys"
    ]

  defp restore_specs(nil), do: Application.delete_env(:ash_acceptance, :specs)
  defp restore_specs(specs), do: Application.put_env(:ash_acceptance, :specs, specs)

  defp kept_run_dir(out, locale),
    do: Path.join([out, "runs", "ci-1", "revoke_a_leavers_access", locale])

  test "compiles into --out and prints what it wrote", %{runs: runs, out: out} do
    RunDirs.write(runs, revoke("en"))
    RunDirs.write(runs, revoke("fr"))

    Mix.Task.rerun("ash_acceptance.certify", args(runs, out))

    # The task prints its summary and what it wrote as one joined line.
    printed = output()
    assert printed =~ "1 met, 2 insufficient, 1 review for commit"
    assert printed =~ "wrote candidate.json, ledger.jsonl and 2 runs in #{out}"
    assert File.exists?(Path.join(out, "candidate.json"))
    assert File.exists?(Path.join(out, "ledger.jsonl"))
    assert File.exists?(kept_run_dir(out, "en"))
    assert File.exists?(kept_run_dir(out, "fr"))
  end

  test "--world places the criteria's fixtures, so an observation of one can be met",
       %{root: root, runs: runs} do
    RunDirs.write(runs, revoke("en"))
    RunDirs.write(runs, revoke("fr"))
    without = Path.join(root, "without-world")
    with_world = Path.join(root, "with-world")

    Mix.Task.rerun("ash_acceptance.certify", args(runs, without))
    _ = output()

    Mix.Task.rerun(
      "ash_acceptance.certify",
      args(runs, with_world) ++ ["--world", "AshAcceptance.Test.EvidenceWorld"]
    )

    _ = output()

    verdicts = fn out ->
      out
      |> Path.join("candidate.json")
      |> File.read!()
      |> Jason.decode!()
      |> Map.fetch!("criteria")
      |> Map.new(&{&1["id"], &1["verdict"]})
    end

    # The criterion whose rows are of a fixture: unknown with no world to
    # place it, met with one.
    assert verdicts.(without)["OFF-1/AC-1"] == "insufficient"
    assert verdicts.(with_world)["OFF-1/AC-1"] == "met"
  end

  test "--world naming a module that is no evidence world exits non-zero, and nothing is written",
       %{runs: runs, out: out} do
    RunDirs.write(runs, revoke("en"))

    error =
      assert_raise Mix.Error, fn ->
        Mix.Task.rerun(
          "ash_acceptance.certify",
          args(runs, out) ++ ["--world", "AshAcceptance.Test.World"]
        )
      end

    assert Exception.message(error) =~
             "the world AshAcceptance.Test.World is not an AshAcceptance.Evidence.World"

    refute File.exists?(out)
  end

  test "a run of another tree is printed as excluded and not kept", %{runs: runs, out: out} do
    RunDirs.write(runs, revoke("en"))

    RunDirs.write(
      runs,
      revoke("fr",
        tree: %{commit: String.duplicate("c", 40), id: String.duplicate("d", 40), clean: true}
      )
    )

    Mix.Task.rerun("ash_acceptance.certify", args(runs, out))

    assert output() =~ "excluded ci-1 revoke_a_leavers_access (fr): unknown_tree, other_tree"
    refute File.exists?(kept_run_dir(out, "fr"))
  end

  test "a manifest that does not read exits non-zero, naming the directory", %{
    runs: runs,
    out: out
  } do
    broken = Path.join([runs, "broken", "revoke_a_leavers_access", "en"])
    File.mkdir_p!(broken)
    File.write!(Path.join(broken, "manifest.json"), "{not json")

    error =
      assert_raise Mix.Error, fn -> Mix.Task.rerun("ash_acceptance.certify", args(runs, out)) end

    assert Exception.message(error) =~ "run manifests that do not read"
    assert Exception.message(error) =~ "broken"
    refute File.exists?(out)
  end

  test "an unavailable judge exits non-zero with the stop", %{runs: runs, out: out} do
    RunDirs.write(runs, revoke("en"))
    Application.put_env(:ash_acceptance, :judge, nil)

    error =
      assert_raise Mix.Error, fn -> Mix.Task.rerun("ash_acceptance.certify", args(runs, out)) end

    assert Exception.message(error) =~ "JUDGE_UNAVAILABLE stage=config reason=not_configured"
  end

  test "--checks loads the host-check results, and a file that does not read exits non-zero",
       %{root: root, runs: runs, out: out} do
    RunDirs.write(runs, revoke("en"))
    checks = Path.join(root, "checks.json")
    File.write!(checks, Jason.encode!(%{"format" => 1, "checks" => []}))

    Mix.Task.rerun("ash_acceptance.certify", args(runs, out) ++ ["--checks", checks])
    assert output() =~ "wrote candidate.json, ledger.jsonl"

    # The checks file is read before anything is written, so the second run is
    # refused for the file, not for the output the first run left behind.
    File.write!(checks, "{bad")

    error =
      assert_raise Mix.Error, fn ->
        Mix.Task.rerun("ash_acceptance.certify", args(runs, out) ++ ["--checks", checks])
      end

    assert Exception.message(error) =~ "the checks file does not read"
  end

  test "missing --out, or a leftover argument, is a usage error", %{runs: runs, out: out} do
    RunDirs.write(runs, revoke("en"))

    assert_raise Mix.Error, ~r/usage: mix ash_acceptance.certify/, fn ->
      Mix.Task.rerun("ash_acceptance.certify", [
        runs,
        "--commit",
        tree().commit,
        "--tree-id",
        tree().id
      ])
    end

    assert_raise Mix.Error, ~r/usage: mix ash_acceptance.certify/, fn ->
      Mix.Task.rerun("ash_acceptance.certify", args(runs, out) ++ ["extra"])
    end
  end

  test "--attestations turns the attested criterion attested, and lists the attester in the candidate",
       %{root: root, runs: runs, out: out} do
    RunDirs.write(runs, revoke("en"))
    attestations = Path.join(root, "attestations.json")

    # Written by the attest task, the way a signer produces the file: the
    # specs come from the application environment.
    previous = Application.get_env(:ash_acceptance, :specs)

    Application.put_env(:ash_acceptance, :specs, [AshAcceptance.Test.OffboardingSpec])

    Mix.Task.rerun("ash_acceptance.attest", [
      "OFF-1/AC-4",
      "--by",
      "hari",
      "--at",
      "2026-12-01T09:00:00Z",
      "--out",
      attestations
    ])

    on_exit(fn -> restore_specs(previous) end)

    Mix.Task.rerun("ash_acceptance.certify", args(runs, out) ++ ["--attestations", attestations])

    candidate =
      out |> Path.join("candidate.json") |> File.read!() |> Jason.decode!()

    criterion = Enum.find(candidate["criteria"], &(&1["id"] == "OFF-1/AC-4"))
    assert criterion["verdict"] == "attested"
    assert criterion["reasons"] == ["attested by hari"]
    assert criterion["attestation"]["by"] == "hari"

    assert criterion["attestation"]["wording_hash"] ==
             AshAcceptance.Compile.wording_hash(
               AshAcceptance.Test.Evidence.declared()["OFF-1/AC-4"].ir["wording"]
             )
  end

  test "an attestation for other wording is set aside with the reason shown", %{
    root: root,
    runs: runs,
    out: out
  } do
    RunDirs.write(runs, revoke("en"))
    attestations = Path.join(root, "attestations.json")

    File.write!(
      attestations,
      Jason.encode!(%{
        "OFF-1/AC-4" => %{
          "by" => "hari",
          "version" => 1,
          "wording_hash" => String.duplicate("0", 64)
        }
      })
    )

    Mix.Task.rerun("ash_acceptance.certify", args(runs, out) ++ ["--attestations", attestations])

    candidate =
      out |> Path.join("candidate.json") |> File.read!() |> Jason.decode!()

    criterion = Enum.find(candidate["criteria"], &(&1["id"] == "OFF-1/AC-4"))
    assert criterion["verdict"] == "insufficient"
    assert Enum.any?(criterion["reasons"], &String.contains?(&1, "is for other wording"))
  end

  test "an attestation whose at is not text is set aside, without a crash", %{
    root: root,
    runs: runs,
    out: out
  } do
    RunDirs.write(runs, revoke("en"))
    attestations = Path.join(root, "attestations.json")

    wording_hash =
      AshAcceptance.Compile.wording_hash(
        AshAcceptance.Test.Evidence.declared()["OFF-1/AC-4"].ir["wording"]
      )

    File.write!(
      attestations,
      Jason.encode!(%{
        "OFF-1/AC-4" => %{
          "by" => "hari",
          "version" => 1,
          "wording_hash" => wording_hash,
          "at" => 5
        }
      })
    )

    Mix.Task.rerun("ash_acceptance.certify", args(runs, out) ++ ["--attestations", attestations])

    candidate =
      out |> Path.join("candidate.json") |> File.read!() |> Jason.decode!()

    criterion = Enum.find(candidate["criteria"], &(&1["id"] == "OFF-1/AC-4"))
    assert criterion["verdict"] == "insufficient"
    assert Enum.any?(criterion["reasons"], &String.contains?(&1, "does not read as ISO8601"))
  end

  test "an attestations file that does not read exits non-zero, and nothing is written",
       %{root: root, runs: runs, out: out} do
    RunDirs.write(runs, revoke("en"))
    attestations = Path.join(root, "attestations.json")
    File.write!(attestations, "{bad")

    error =
      assert_raise Mix.Error, fn ->
        Mix.Task.rerun(
          "ash_acceptance.certify",
          args(runs, out) ++ ["--attestations", attestations]
        )
      end

    assert Exception.message(error) =~ "the attestations file does not read"
    refute File.exists?(out)
  end

  describe "--bands" do
    defp write_bands(root, json) do
      path = Path.join(root, "bands-#{System.unique_integer([:positive])}.json")
      File.write!(path, Jason.encode!(json))
      path
    end

    defp table(overrides \\ %{}),
      do:
        Map.merge(
          %{
            "version" => "bt-1",
            "certified_by" => "Hari (hsubramaniam)",
            "certified_at" => "2026-12-18T10:00:00Z",
            "family" => "stub",
            "min_confidence" => 0.5
          },
          overrides
        )

    defp candidate(out), do: out |> Path.join("candidate.json") |> File.read!() |> Jason.decode!()

    defp criterion(out, id), do: Enum.find(candidate(out)["criteria"], &(&1["id"] == id))

    defp ledger_verdicts(out) do
      out
      |> Path.join("ledger.jsonl")
      |> File.stream!()
      |> Enum.map(&Jason.decode!/1)
      |> Enum.filter(&(&1["answer_kind"] == "verdict"))
    end

    test "with no table the judged criterion is review; under a certified one it is met, and the table is recorded",
         %{root: root, runs: runs} do
      RunDirs.write(runs, revoke("en"))
      RunDirs.write(runs, revoke("fr"))
      without = Path.join(root, "without-bands")
      with_bands = Path.join(root, "with-bands")

      Mix.Task.rerun("ash_acceptance.certify", args(runs, without))
      assert output() =~ "no certified band table: every judged result is review"

      Mix.Task.rerun(
        "ash_acceptance.certify",
        args(runs, with_bands) ++ ["--bands", write_bands(root, table())]
      )

      assert output() =~
               "judged results banded under band table bt-1 certified by Hari (hsubramaniam) " <>
                 "at 2026-12-18T10:00:00Z (family stub), at verdict confidence 0.5 or more"

      # OFF-1/AC-3 is the judged observation: the stub's supports cites the
      # first shortlisted atom.
      assert criterion(without, "OFF-1/AC-3")["verdict"] == "review"

      assert [%{"band" => "review", "band_table_version" => nil}] =
               criterion(without, "OFF-1/AC-3")["judged"]

      assert criterion(with_bands, "OFF-1/AC-3")["verdict"] == "met"

      assert [%{"band" => "admitted", "band_table_version" => "bt-1"}] =
               criterion(with_bands, "OFF-1/AC-3")["judged"]

      judge = candidate(with_bands)["versions"]["judge"]
      assert judge["band_table"] == "bt-1"
      assert judge["band_table_certification"] == table()
      assert candidate(without)["versions"]["judge"]["band_table_certification"] == nil

      # Every verdict the ledger recorded carries the version it was admitted under.
      assert Enum.all?(ledger_verdicts(with_bands), &(&1["band_table_version"] == "bt-1"))
      assert Enum.all?(ledger_verdicts(without), &(&1["band_table_version"] == nil))
    end

    test "a configured table that states no minimum admits nothing, and the task says so",
         %{runs: runs, out: out} do
      RunDirs.write(runs, revoke("en"))
      RunDirs.write(runs, revoke("fr"))
      table = %AshAcceptance.Bands{version: "bt-1", certified_by: "qa", family: "stub"}

      Application.put_env(
        :ash_acceptance,
        :judge,
        StubJudge.config(settings: [band_table: table])
      )

      Mix.Task.rerun("ash_acceptance.certify", args(runs, out))
      assert output() =~ "it states no minimum verdict confidence, so it admits nothing"
      ac3 = criterion(out, "OFF-1/AC-3")
      assert ac3["verdict"] == "review"
      assert Enum.any?(ac3["reasons"], &(&1 =~ "states no usable minimum verdict confidence"))
    end

    test "stage 3 answering the opposite at 0.5 holds the verdict back, even under the table",
         %{root: root, runs: runs, out: out} do
      RunDirs.write(runs, revoke("en"))
      RunDirs.write(runs, revoke("fr"))

      # Stage 3 says contradicts at exactly 0.5 for every atom of the runs
      # (the canary's own atom still answers supports, so the judge readies);
      # the verdict still says supports, citing one of them.
      decide = fn text ->
        if text == ~s(- heading "People" [level=1]),
          do: {"supports", 0.9},
          else: {"contradicts", 0.5}
      end

      Application.put_env(:ash_acceptance, :judge, StubJudge.config(decider: [decide: decide]))

      Mix.Task.rerun(
        "ash_acceptance.certify",
        args(runs, out) ++ ["--bands", write_bands(root, table())]
      )

      _ = output()

      ac3 = criterion(out, "OFF-1/AC-3")
      assert ac3["verdict"] == "review"

      assert Enum.all?(
               ac3["judged"],
               &(&1["band"] == "review" and &1["band_table_version"] == nil)
             )
    end

    test "a configured table without certified_by is no table: judged results stay review",
         %{runs: runs, out: out} do
      RunDirs.write(runs, revoke("en"))
      RunDirs.write(runs, revoke("fr"))

      Application.put_env(
        :ash_acceptance,
        :judge,
        StubJudge.config(
          settings: [band_table: %AshAcceptance.Bands{version: "bt-1", certified_by: ""}]
        )
      )

      Mix.Task.rerun("ash_acceptance.certify", args(runs, out))
      assert output() =~ "no certified band table"
      assert criterion(out, "OFF-1/AC-3")["verdict"] == "review"
      assert candidate(out)["versions"]["judge"]["band_table"] == nil
    end

    test "replaces the configured table", %{root: root, runs: runs, out: out} do
      RunDirs.write(runs, revoke("en"))
      RunDirs.write(runs, revoke("fr"))

      configured = %AshAcceptance.Bands{
        version: "bt-config",
        certified_by: "someone",
        family: "stub",
        min_confidence: 0.5
      }

      Application.put_env(
        :ash_acceptance,
        :judge,
        StubJudge.config(settings: [band_table: configured])
      )

      Mix.Task.rerun(
        "ash_acceptance.certify",
        args(runs, out) ++ ["--bands", write_bands(root, table())]
      )

      _ = output()

      assert candidate(out)["versions"]["judge"]["band_table"] == "bt-1"
      assert [%{"band_table_version" => "bt-1"}] = criterion(out, "OFF-1/AC-3")["judged"]
    end

    test "a file that is not a certified table refuses, and nothing is written",
         %{root: root, runs: runs, out: out} do
      RunDirs.write(runs, revoke("en"))
      future = DateTime.utc_now() |> DateTime.add(3600) |> DateTime.to_iso8601()

      cases = [
        {write_bands(root, Map.delete(table(), "certified_by")), "must name who certified it"},
        {write_bands(root, Map.delete(table(), "version")), "must name its version"},
        {write_bands(root, Map.delete(table(), "min_confidence")),
         "must state the minimum verdict confidence"},
        {write_bands(root, table(%{"certified_at" => future})), "is later than now"},
        {write_bands(root, table(%{"certified_at" => "18 Dec"})), "does not read as an ISO8601"},
        {write_bands(root, table(%{"admit_at" => "0.4"})), ~s(names "admit_at")},
        {Path.join(root, "missing.json"), "cannot be read"}
      ]

      broken = Path.join(root, "broken.json")
      File.write!(broken, "{not json")

      for {path, why} <- cases ++ [{broken, "not valid JSON"}] do
        error =
          assert_raise Mix.Error, fn ->
            Mix.Task.rerun("ash_acceptance.certify", args(runs, out) ++ ["--bands", path])
          end

        assert Exception.message(error) =~ "the band table file does not read"
        assert Exception.message(error) =~ why
        refute File.exists?(out)
      end
    end

    test "a table certified for another model family refuses before anything is judged",
         %{root: root, runs: runs, out: out} do
      RunDirs.write(runs, revoke("en"))
      RunDirs.write(runs, revoke("fr"))

      error =
        assert_raise Mix.Error, fn ->
          Mix.Task.rerun(
            "ash_acceptance.certify",
            args(runs, out) ++
              ["--bands", write_bands(root, table(%{"family" => "openai/gpt-x"}))]
          )
        end

      assert Exception.message(error) =~
               ~s(band table bt-1 was certified for model family "openai/gpt-x", but the judge's decider is "stub" and verdicter is "stub")

      refute File.exists?(Path.join(out, "candidate.json"))
      refute File.exists?(Path.join(out, "ledger.jsonl"))

      # A judge whose verdicter is another model than its decider is under no
      # one family's table.
      Application.put_env(:ash_acceptance, :judge, StubJudge.config(verdicter: [model: "other"]))

      error =
        assert_raise Mix.Error, fn ->
          Mix.Task.rerun(
            "ash_acceptance.certify",
            args(runs, out) ++ ["--bands", write_bands(root, table())]
          )
        end

      assert Exception.message(error) =~ ~s(verdicter is "other")
      refute File.exists?(Path.join(out, "candidate.json"))
    end

    test "the bands task writes what certify reads", %{root: root, runs: runs, out: out} do
      RunDirs.write(runs, revoke("en"))
      RunDirs.write(runs, revoke("fr"))
      path = Path.join(root, "bands.json")

      Mix.Task.rerun("ash_acceptance.bands", [
        "--version",
        "bt-7",
        "--by",
        "Hari (hsubramaniam)",
        "--family",
        "stub",
        "--min-confidence",
        "0.5",
        "--at",
        "2026-12-18T10:00:00Z",
        "--out",
        path
      ])

      Mix.Task.rerun("ash_acceptance.certify", args(runs, out) ++ ["--bands", path])
      _ = output()

      assert criterion(out, "OFF-1/AC-3")["verdict"] == "met"
      assert candidate(out)["versions"]["judge"]["band_table_certification"]["version"] == "bt-7"
    end
  end
end
