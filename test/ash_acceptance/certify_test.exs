defmodule AshAcceptance.CertifyTest do
  @moduledoc """
  The certifying run: from recorded runs on disk to candidate.json,
  ledger.jsonl and the used runs — and every way it refuses.
  """

  use ExUnit.Case, async: true

  import AshAcceptance.Test.Evidence

  alias AshAcceptance.{Candidate, Certify}
  alias AshAcceptance.Judge.Stop
  alias AshAcceptance.Test.RunDirs
  alias AshAcceptance.Test.StubJudge

  @world AshAcceptance.Test.EvidenceWorld
  @png "\x89PNG fake bytes"

  setup do
    root =
      Path.join(System.tmp_dir!(), "ash_acceptance_certify_#{System.unique_integer([:positive])}")

    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)

    %{root: root, runs: Path.join(root, "journey-runs"), out: Path.join(root, "certified")}
  end

  defp figure,
    do: %AshJourneys.Manifest.Figure{
      name: "people",
      file: "people.png",
      file_sha256: AshAcceptance.Evidence.Atom.sha256(@png),
      a11y: a11y(~s(- heading "Personnes" [level=1]))
    }

  defp certify(runs, out, opts \\ []) do
    Certify.compile(
      runs,
      Keyword.merge(
        [
          out: out,
          commit: tree().commit,
          tree_id: tree().id,
          judge: StubJudge.config(),
          specs: [AshAcceptance.Test.OffboardingSpec],
          journeys: [AshAcceptance.Test.Journeys, AshAcceptance.Test.RegressionJourneys],
          world: @world
        ],
        opts
      )
    )
  end

  defp run_file(dir, name), do: Path.join([dir, "runs", "ci-1", "revoke_a_leavers_access", name])

  test "a certifying run writes candidate.json, ledger.jsonl and the used runs, byte for byte",
       %{runs: runs, out: out} do
    en_dir = RunDirs.write(runs, revoke("en"))
    fr_dir = RunDirs.write(runs, revoke("fr", figures: [figure()]), %{"people.png" => @png})

    assert {:ok, result} = certify(runs, out)
    assert %{candidate: candidate, out: ^out, used: used, excluded: []} = result
    assert length(used) == 2
    assert Candidate.verify(candidate) == :ok

    # candidate.json is the candidate, digest included.
    json = out |> Path.join("candidate.json") |> File.read!() |> Jason.decode!()
    assert Candidate.verify(json) == :ok
    assert json["digest"] == candidate.digest
    assert json["tree"] == %{"commit" => tree().commit, "id" => tree().id}
    assert json["summary"]["met"] == 2

    # ledger.jsonl holds every decision and verdict beside the candidate.
    entries =
      out
      |> Path.join("ledger.jsonl")
      |> File.read!()
      |> String.split("\n", trim: true)
      |> Enum.map(&Jason.decode!/1)

    assert Enum.any?(entries, &(&1["answer_kind"] == "decision"))
    assert Enum.any?(entries, &(&1["answer_kind"] == "verdict"))

    assert Enum.all?(
             entries,
             &(&1["family"] == "ash_acceptance" and
                 &1["tree"] == %{"commit" => tree().commit, "id" => tree().id})
           )

    # Only the used runs are kept, their manifests and figures byte for byte.
    kept = Enum.filter(used, &Certify.journey_run?/1)
    assert Enum.map(kept, & &1["locale"]) |> Enum.sort() == ["en", "fr"]

    for {dir, locale} <- [{en_dir, "en"}, {fr_dir, "fr"}] do
      kept_dir = Certify.run_dir(out, Enum.find(kept, &(&1["locale"] == locale)))

      assert File.read!(Path.join(kept_dir, "manifest.json")) ==
               File.read!(Path.join(dir, "manifest.json"))
    end

    assert File.read!(run_file(out, "fr/people.png")) == @png
  end

  test "the candidate's versions name the world it was compiled with, or none",
       %{root: root, runs: runs} do
    RunDirs.write(runs, revoke("en"))

    assert {:ok, %{candidate: with_world}} = certify(runs, Path.join(root, "with"))
    assert with_world.versions["world"] == "AshAcceptance.Test.EvidenceWorld"

    assert {:ok, %{candidate: without}} = certify(runs, Path.join(root, "without"), world: nil)
    assert without.versions["world"] == nil
  end

  test "a world that is not loaded, not an evidence world, or not a module refuses, and nothing is written",
       %{runs: runs, out: out} do
    RunDirs.write(runs, revoke("en"))

    assert {:error, message} = certify(runs, out, world: AshAcceptance.Test.NoSuchWorld)

    assert message =~
             "the world AshAcceptance.Test.NoSuchWorld is not an AshAcceptance.Evidence.World"

    # Defines no row/2 and does not declare the behaviour.
    assert {:error, message} = certify(runs, out, world: AshAcceptance.Test.World)
    assert message =~ "the world AshAcceptance.Test.World is not an AshAcceptance.Evidence.World"

    assert {:error, message} = certify(runs, out, world: "AshAcceptance.Test.EvidenceWorld")
    assert message =~ "world must be an AshAcceptance.Evidence.World module"

    refute File.exists?(out)
  end

  describe "bands:" do
    test "a struct is held to the file's rules, and nothing is written", %{runs: runs, out: out} do
      RunDirs.write(runs, revoke("en"))

      for {table, why} <- [
            {%AshAcceptance.Bands{version: "bt-s", certified_by: "x"},
             "must name the model family"},
            {%AshAcceptance.Bands{
               version: "bt-s",
               certified_by: "x",
               family: "stub",
               min_confidence: 0.5,
               certified_at: "2999-01-01T00:00:00Z"
             }, "is later than now"},
            {%AshAcceptance.Bands{
               version: "bt-s",
               certified_by: "x\ny",
               family: "stub",
               min_confidence: 0.5
             }, "must be one line"},
            {%AshAcceptance.Bands{version: "bt-s", certified_by: "x", family: "stub"},
             "must state the minimum verdict confidence"}
          ] do
        assert {:error, message} = certify(runs, out, bands: table)
        assert message =~ "the band table is not a certified table"
        assert message =~ why
        refute File.exists?(out)
      end
    end

    test "certified_at is checked against the compile's now", %{root: root, runs: runs, out: out} do
      RunDirs.write(runs, revoke("en"))
      path = Path.join(root, "bands.json")

      File.write!(
        path,
        Jason.encode!(%{
          "version" => "bt-1",
          "certified_by" => "qa",
          "family" => "stub",
          "min_confidence" => 0.5,
          "certified_at" => "2026-12-18T10:00:00Z"
        })
      )

      assert {:error, message} = certify(runs, out, bands: path, now: ~U[2026-12-18 09:59:59Z])
      assert message =~ "is later than now"
      refute File.exists?(out)

      assert {:error, "now must be a DateTime" <> _} =
               certify(runs, out, bands: path, now: "today")

      assert {:ok, %{candidate: candidate}} =
               certify(runs, out, bands: path, now: ~U[2026-12-18 10:00:00Z])

      assert candidate.versions["judge"]["band_table_certification"]["certified_at"] ==
               "2026-12-18T10:00:00Z"
    end
  end

  test "a run of another tree is excluded with its reasons, and not kept", %{runs: runs, out: out} do
    RunDirs.write(runs, revoke("en"))

    RunDirs.write(
      runs,
      revoke("fr",
        tree: %{commit: String.duplicate("c", 40), id: String.duplicate("d", 40), clean: true}
      )
    )

    assert {:ok, result} = certify(runs, out)
    assert length(Enum.filter(result.used, &Certify.journey_run?/1)) == 1

    assert [%{"run_id" => "ci-1", "locale" => "fr", "reasons" => reasons}] = result.excluded
    assert Enum.any?(reasons, &(&1["code"] == "other_tree"))
    refute File.exists?(run_file(out, "fr"))
  end

  test "a manifest that does not read refuses the whole compile, and nothing is written",
       %{runs: runs, out: out} do
    RunDirs.write(runs, revoke("en"))

    broken = Path.join([runs, "broken", "revoke_a_leavers_access", "en"])
    File.mkdir_p!(broken)
    File.write!(Path.join(broken, "manifest.json"), "{not json")

    assert {:error, message} = certify(runs, out)
    assert message =~ "run manifests that do not read"
    assert message =~ "broken"
    refute File.exists?(out)
  end

  test "a directory with no run manifest is refused", %{runs: runs, out: out} do
    assert {:error, message} = certify(runs, out)
    assert message == "no run manifest under #{runs}"
    refute File.exists?(out)
  end

  test "the commit and its tree must both be full SHAs", %{runs: runs, out: out} do
    RunDirs.write(runs, revoke("en"))

    assert {:error, message} = certify(runs, out, commit: "abc123")
    assert message =~ "full SHAs"
    refute File.exists?(out)
  end

  test "nothing is written over an output that already holds a candidate or a ledger",
       %{runs: runs, out: out} do
    RunDirs.write(runs, revoke("en"))
    assert {:ok, _} = certify(runs, out)

    assert {:error, message} = certify(runs, out)
    assert message =~ "already holds a candidate"

    File.rm!(Path.join(out, "candidate.json"))
    assert {:error, message} = certify(runs, out)
    assert message =~ "already holds a ledger"
  end

  test "a judge that does not load stops the compile, and nothing is written",
       %{runs: runs, out: out} do
    RunDirs.write(runs, revoke("en"))

    judge =
      StubJudge.config(embedder: [configure: {:zero_day_retention_not_confirmed, "x"}])

    assert {:error, {:judge_unavailable, %Stop{stage: :embedder} = stop}} =
             certify(runs, out, judge: judge)

    assert stop.reason == :zero_day_retention_not_confirmed
    assert Certify.describe({:judge_unavailable, stop}) =~ "JUDGE_UNAVAILABLE stage=embedder"
    refute File.exists?(Path.join(out, "candidate.json"))
    refute File.exists?(Path.join(out, "ledger.jsonl"))
  end

  test "a judge that fails mid-compile stops it, and no candidate is written",
       %{runs: runs, out: out} do
    RunDirs.write(runs, revoke("en"))

    judge = StubJudge.config(verdicter: [fail: {:verdict, {:canary_failed, "no"}}])

    assert {:error, {:judge_unavailable, %Stop{reason: :canary_failed}}} =
             certify(runs, out, judge: judge)

    refute File.exists?(Path.join(out, "candidate.json"))
    refute File.exists?(Path.join(out, "ledger.jsonl"))
  end

  test "a ledger that cannot write stops the compile", %{runs: runs, out: out} do
    RunDirs.write(runs, revoke("en"))
    File.mkdir_p!(out)
    File.chmod!(out, 0o500)

    on_exit(fn -> File.chmod!(out, 0o700) end)

    assert {:error, {:judge_unavailable, %Stop{stage: :ledger, reason: :record_failed}}} =
             certify(runs, out)

    refute File.exists?(Path.join(out, "candidate.json"))
  end

  test "a run of an undeclared journey is excluded with its reason", %{runs: runs, out: out} do
    RunDirs.write(runs, revoke("en"))
    RunDirs.write(runs, browse("fr", ~s(- heading "Personnes" [level=1])))

    assert {:ok, result} = certify(runs, out, journeys: [AshAcceptance.Test.Journeys])

    assert %{"reasons" => reasons} =
             Enum.find(result.excluded, &(&1["run_id"] == "ci-regression"))

    assert Enum.any?(reasons, &(&1["code"] == "undeclared_journey"))
  end

  test "a checks file decides a check criterion", %{root: root, runs: runs, out: out} do
    RunDirs.write(runs, revoke("en"))

    checks = Path.join(root, "checks.json")

    File.write!(
      checks,
      Jason.encode!(%{
        "format" => 1,
        "checks" => [
          %{
            "file" => "test/check_test.exs",
            "name" => "the host test",
            "suite" => "unit",
            "status" => "passed"
          }
        ]
      })
    )

    assert {:ok, result} =
             certify(runs, out,
               specs: [AshAcceptance.Test.CheckSpec],
               journeys: [AshAcceptance.Test.Journeys],
               checks: checks
             )

    assert [%{"verdict" => "met", "checks" => [%{"status" => "passed"}]}] =
             Enum.filter(result.candidate.criteria, &(&1["id"] == "CHECK-1/AC-1"))
  end

  test "a checks file that does not read refuses the compile", %{root: root, runs: runs, out: out} do
    RunDirs.write(runs, revoke("en"))
    checks = Path.join(root, "checks.json")
    File.write!(checks, "{bad json")

    assert {:error, message} = certify(runs, out, checks: checks)
    assert message =~ "the checks file does not read"
    refute File.exists?(out)
  end
end
