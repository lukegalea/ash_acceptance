defmodule Mix.Tasks.AshAcceptanceAttestationFlowTest do
  @moduledoc """
  End to end, as a signer drives it: `mix ash_acceptance.attest` writes an
  entry for the criterion as it stands, `mix ash_acceptance.certify
  --attestations` reads it — `attested` while the wording and version are the
  ones attested, set aside with the reason once they are not — and the
  certification statement lists the attester.
  """

  # The tasks read the application environment and the working directory.
  use ExUnit.Case, async: false

  import AshAcceptance.Test.Evidence

  alias AshAcceptance.Test.{RunDirs, SpecSource}

  setup do
    root =
      Path.join(
        System.tmp_dir!(),
        "ash_acceptance_attest_flow_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(root)

    previous =
      {Application.get_env(:ash_acceptance, :specs), Application.get_env(:ash_acceptance, :judge)}

    Application.put_env(:ash_acceptance, :specs, [AshAcceptance.Test.OffboardingSpec])
    Application.put_env(:ash_acceptance, :judge, AshAcceptance.Test.StubJudge.config())
    Mix.shell(Mix.Shell.Process)
    cwd = File.cwd!()
    File.cd!(root)

    on_exit(fn ->
      File.cd!(cwd)
      Mix.shell(Mix.Shell.IO)
      {specs, judge} = previous
      restore(specs)
      restore_judge(judge)
      File.rm_rf!(root)
    end)

    %{root: root, runs: Path.join(root, "journey-runs"), out: Path.join(root, "certified")}
  end

  defp restore(nil), do: Application.delete_env(:ash_acceptance, :specs)
  defp restore(specs), do: Application.put_env(:ash_acceptance, :specs, specs)

  defp restore_judge(nil), do: Application.delete_env(:ash_acceptance, :judge)
  defp restore_judge(judge), do: Application.put_env(:ash_acceptance, :judge, judge)

  defp output do
    receive do
      {:mix_shell, :info, [message]} -> message
    after
      0 -> flunk("the task printed nothing")
    end
  end

  defp certify(runs, out, attestations, specs \\ nil) do
    args =
      [
        runs,
        "--out",
        out,
        "--commit",
        tree().commit,
        "--tree-id",
        tree().id,
        "--journeys",
        "AshAcceptance.Test.Journeys"
      ] ++
        if specs,
          do: ["--specs", inspect(specs)],
          else: ["--specs", "AshAcceptance.Test.OffboardingSpec"]

    Mix.Task.rerun("ash_acceptance.certify", args ++ ["--attestations", attestations])
  end

  defp attest(id, out, specs \\ nil) do
    args =
      [id, "--by", "hari", "--at", "2026-12-01T09:00:00Z", "--out", out] ++
        if(specs, do: ["--specs", inspect(specs)], else: [])

    Mix.Task.rerun("ash_acceptance.attest", args)
    output()
  end

  defp criterion(out, id),
    do:
      out
      |> Path.join("candidate.json")
      |> File.read!()
      |> Jason.decode!()
      |> then(&Enum.find(&1["criteria"], fn c -> c["id"] == id end))

  # A variant of the spec's attested criterion with the same id.
  defp variant(body) do
    lines = "id \"OFF-1/AC-4\"\n" <> body
    module = SpecSource.fresh(AshAcceptance.Test.AttestFlowSpec)

    path =
      System.tmp_dir!()
      |> Path.join("#{module |> to_string() |> String.split(".") |> List.last()}.ex")

    File.write!(
      path,
      SpecSource.module(module, SpecSource.criterion(lines, id: "OFF-1/AC-4", header: false))
    )

    modules = SpecSource.compile(File.read!(path))
    on_exit(fn -> File.rm(path) end)
    hd(modules)
  end

  test "attest then certify turns the criterion attested, and the statement lists the attester",
       %{
         runs: runs,
         out: out,
         root: root
       } do
    RunDirs.write(runs, revoke("en"))
    attestations = Path.join(root, "attestations.json")

    assert attest("OFF-1/AC-4", attestations) =~ "OFF-1/AC-4 attested by hari"
    certify(runs, out, attestations)

    c = criterion(out, "OFF-1/AC-4")
    assert c["verdict"] == "attested"

    expected_hash =
      AshAcceptance.Compile.wording_hash(
        AshAcceptance.Test.Evidence.declared()["OFF-1/AC-4"].ir["wording"]
      )

    assert %{
             "by" => "hari",
             "at" => "2026-12-01T09:00:00Z",
             "version" => 1,
             "wording_hash" => ^expected_hash
           } = c["attestation"]
  end

  test "a criterion whose wording changed since the attestation is set aside, with the reason", %{
    runs: runs,
    out: out,
    root: root
  } do
    RunDirs.write(runs, revoke("en"))
    attestations = Path.join(root, "attestations.json")
    attest("OFF-1/AC-4", attestations)

    changed =
      variant("""
      risk :low

      wording given: "a person has left",
              when: "their manager asks what happened",
              then: "support explains the sign-out in writing"

      attested by: :qa, environment: :staging
      """)

    certify(runs, out, attestations, changed)

    c = criterion(out, "OFF-1/AC-4")
    assert c["verdict"] == "insufficient"
    assert Enum.any?(c["reasons"], &String.contains?(&1, "is for other wording"))
  end

  test "a version bump alone sets the attestation aside, with the reason", %{
    runs: runs,
    out: out,
    root: root
  } do
    RunDirs.write(runs, revoke("en"))
    attestations = Path.join(root, "attestations.json")
    attest("OFF-1/AC-4", attestations)

    bumped =
      variant("""
      risk :low
      version 2

      wording given: "a person has left",
              when: "their manager asks what happened",
              then: "support explains the sign-out"

      attested by: :qa, environment: :staging
      """)

    certify(runs, out, attestations, bumped)

    c = criterion(out, "OFF-1/AC-4")
    assert c["verdict"] == "insufficient"
    assert Enum.any?(c["reasons"], &String.contains?(&1, "is for version 1, not version 2"))
  end

  test "an entry missing version and wording hash is set aside", %{
    runs: runs,
    out: out,
    root: root
  } do
    RunDirs.write(runs, revoke("en"))
    attestations = Path.join(root, "attestations.json")
    File.write!(attestations, Jason.encode!(%{"OFF-1/AC-4" => %{"by" => "hari"}}))

    certify(runs, out, attestations)

    c = criterion(out, "OFF-1/AC-4")
    assert c["verdict"] == "insufficient"
    assert Enum.any?(c["reasons"], &String.contains?(&1, "names no version"))
  end
end
