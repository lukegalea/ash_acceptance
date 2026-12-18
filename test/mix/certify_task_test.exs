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
end
