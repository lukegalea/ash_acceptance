defmodule Mix.Tasks.AshAcceptanceAttestTest do
  @moduledoc "The attest task: writes one entry into the file, and refuses with why."

  # The task reads the application environment and the working directory.
  use ExUnit.Case, async: false

  alias AshAcceptance.{Compile, Test.Evidence, Test.SpecSource}

  setup do
    root =
      Path.join(
        System.tmp_dir!(),
        "ash_acceptance_attest_task_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(root)

    previous = Application.get_env(:ash_acceptance, :specs)
    Application.put_env(:ash_acceptance, :specs, [AshAcceptance.Test.OffboardingSpec])
    Mix.shell(Mix.Shell.Process)
    cwd = File.cwd!()
    File.cd!(root)

    on_exit(fn ->
      File.cd!(cwd)
      Mix.shell(Mix.Shell.IO)
      restore(previous)
      File.rm_rf!(root)
    end)

    %{root: root, out: Path.join(root, "attestations.json")}
  end

  defp restore(nil), do: Application.delete_env(:ash_acceptance, :specs)
  defp restore(specs), do: Application.put_env(:ash_acceptance, :specs, specs)

  defp output do
    receive do
      {:mix_shell, :info, [message]} -> message
    after
      0 -> flunk("the task printed nothing")
    end
  end

  defp attest(args), do: Mix.Task.rerun("ash_acceptance.attest", args)

  defp read(path), do: path |> File.read!() |> Jason.decode!()

  test "writes the entry for the criterion's current wording, with version and hash", %{
    out: out
  } do
    attest(["OFF-1/AC-4", "--by", "hari", "--at", "2026-12-17T09:00:00Z", "--out", out])

    assert output() =~ "OFF-1/AC-4 attested by hari at 2026-12-17T09:00:00Z"

    wording = Evidence.declared()["OFF-1/AC-4"].ir["wording"]

    assert read(out) == %{
             "OFF-1/AC-4" => %{
               "by" => "hari",
               "at" => "2026-12-17T09:00:00Z",
               "version" => 1,
               "wording_hash" => Compile.wording_hash(wording)
             }
           }
  end

  test "merges into the file, keeping the other criteria's entries", %{out: out} do
    File.write!(out, Jason.encode!(%{"OFF-1/AC-1" => %{"by" => "someone"}}))

    attest(["OFF-1/AC-4", "--by", "hari", "--out", out])

    attestations = read(out)
    assert attestations["OFF-1/AC-1"] == %{"by" => "someone"}
    assert attestations["OFF-1/AC-4"]["by"] == "hari"
    refute Map.has_key?(attestations["OFF-1/AC-4"], "at")
  end

  test "an unknown criterion refuses, and nothing is written", %{root: root, out: out} do
    error = assert_raise Mix.Error, fn -> attest(["OFF-1/AC-9", "--by", "hari", "--out", out]) end

    assert Exception.message(error) =~ "OFF-1/AC-9"
    assert Exception.message(error) =~ "is declared"
    refute File.exists?(out)
    assert File.ls!(root) == []
  end

  test "a criterion not declared attested refuses, and nothing is written", %{
    root: root,
    out: out
  } do
    {:ok, declared} = AshAcceptance.Specs.declared([AshAcceptance.Test.OffboardingSpec])
    {id, _} = Enum.find(declared, fn {_id, e} -> is_nil(e.ir["attested"]) end)

    error = assert_raise Mix.Error, fn -> attest([id, "--by", "hari", "--out", out]) end

    assert Exception.message(error) =~ "not declared attested"
    refute File.exists?(out)
    assert File.ls!(root) == []
  end

  test "a file that does not read refuses, and leaves it as it was", %{out: out} do
    File.write!(out, "{not json")

    error =
      assert_raise Mix.Error, fn ->
        attest(["OFF-1/AC-4", "--by", "hari", "--out", out])
      end

    assert Exception.message(error) =~ "not valid JSON"
    assert File.read!(out) == "{not json"
  end

  test "a leftover argument is a usage error" do
    error =
      assert_raise Mix.Error, fn ->
        attest(["OFF-1/AC-4", "--by", "hari", "--out", "/tmp/attestations.json", "extra"])
      end

    assert Exception.message(error) =~ "usage: mix ash_acceptance.attest"
  end

  test "missing --by is a usage error", %{out: out} do
    error =
      assert_raise Mix.Error, fn ->
        attest(["OFF-1/AC-4", "--out", out])
      end

    assert Exception.message(error) =~ "usage: mix ash_acceptance.attest"
    refute File.exists?(out)
  end

  test "missing --out is a usage error" do
    error =
      assert_raise Mix.Error, fn ->
        attest(["OFF-1/AC-4", "--by", "hari"])
      end

    assert Exception.message(error) =~ "usage: mix ash_acceptance.attest"
  end

  test "a retired criterion refuses", %{root: root, out: out} do
    module = retired_spec()

    error =
      assert_raise Mix.Error, fn ->
        attest(["OFF-1/AC-9", "--by", "hari", "--out", out, "--specs", inspect(module)])
      end

    assert Exception.message(error) =~ "OFF-1/AC-9 is retired"
    refute File.exists?(out)
    assert File.ls!(root) == []
  end

  # A spec holding one retired criterion, compiled from source.
  defp retired_spec do
    module = SpecSource.fresh(AshAcceptance.Test.AttestRetiredSpec)

    path =
      System.tmp_dir!()
      |> Path.join("#{module |> to_string() |> String.split(".") |> List.last()}.ex")

    File.write!(
      path,
      SpecSource.module(
        module,
        SpecSource.criterion(~s(retired "superseded"
    attested by: :qa),
          id: "OFF-1/AC-9"
        )
      )
    )

    SpecSource.compile(File.read!(path))
    on_exit(fn -> File.rm(path) end)
    module
  end
end
