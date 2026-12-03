defmodule Mix.Tasks.AshAcceptanceTasksTest do
  # The tasks read the working directory and the application environment.
  use ExUnit.Case, async: false

  @journeys [AshAcceptance.Test.Journeys]

  setup do
    root =
      Path.join(System.tmp_dir!(), "ash_acceptance_tasks_#{System.unique_integer([:positive])}")

    File.mkdir_p!(root)

    previous =
      {Application.get_env(:ash_acceptance, :specs),
       Application.get_env(:ash_journeys, :journeys)}

    Application.put_env(:ash_acceptance, :specs, [AshAcceptance.Test.OffboardingSpec])
    Application.put_env(:ash_journeys, :journeys, @journeys)
    Mix.shell(Mix.Shell.Process)
    cwd = File.cwd!()
    File.cd!(root)

    on_exit(fn ->
      File.cd!(cwd)
      Mix.shell(Mix.Shell.IO)
      {specs, journeys} = previous
      restore(:ash_acceptance, :specs, specs)
      restore(:ash_journeys, :journeys, journeys)
      File.rm_rf!(root)
    end)

    %{root: root}
  end

  defp restore(app, key, nil), do: Application.delete_env(app, key)
  defp restore(app, key, value), do: Application.put_env(app, key, value)

  defp output do
    receive do
      {:mix_shell, :info, [message]} -> message
    after
      0 -> flunk("the task printed nothing")
    end
  end

  describe "mix ash_acceptance.plan" do
    test "--check passes when every observed criterion is reachable, and writes the JSON report",
         %{root: root} do
      Mix.Task.rerun("ash_acceptance.plan", ["--check", "--json", "plan.json"])
      assert output() =~ "3 reachable, 0 partial, 0 unreachable, 1 attested"
      report = root |> Path.join("plan.json") |> File.read!() |> Jason.decode!()
      assert report["summary"]["reachable"] == 3
    end

    test "--check fails on an unreachable criterion, naming it and printing the report" do
      Application.put_env(:ash_acceptance, :specs, [
        AshAcceptance.Test.OffboardingSpec,
        AshAcceptance.Test.UnreachableSpec
      ])

      error = assert_raise Mix.Error, fn -> Mix.Task.rerun("ash_acceptance.plan", ["--check"]) end
      assert Exception.message(error) =~ "OFF-2/AC-1 (unreachable)"
      report = output()
      assert report =~ "unreachable OFF-2/AC-1"

      assert report =~
               "missing interaction: no step taken as role tenant_admin performs search people on people"
    end

    test "without --check an unreachable criterion is reported and passes" do
      Application.put_env(:ash_acceptance, :specs, [AshAcceptance.Test.UnreachableSpec])
      Mix.Task.rerun("ash_acceptance.plan", [])
      assert output() =~ "0 reachable, 0 partial, 1 unreachable"
    end
  end

  describe "mix ash_acceptance.lock" do
    test "writes the lock, then --check passes", %{root: root} do
      error = assert_raise Mix.Error, fn -> Mix.Task.rerun("ash_acceptance.lock", ["--check"]) end
      assert Exception.message(error) =~ "the lock is not up to date"
      assert output() =~ "new         OFF-1/AC-1"

      Mix.Task.rerun("ash_acceptance.lock", [])
      _report = output()
      assert output() =~ "wrote priv/acceptance/acceptance.lock.json"
      assert File.exists?(Path.join(root, "priv/acceptance/acceptance.lock.json"))

      Mix.Task.rerun("ash_acceptance.lock", ["--check"])
      assert output() =~ "current     OFF-1/AC-4"
    end

    test "--check fails on a criterion changed without a version bump", %{root: root} do
      Mix.Task.rerun("ash_acceptance.lock", [])
      _report = output()
      _wrote = output()
      path = Path.join(root, "priv/acceptance/acceptance.lock.json")
      # The locked hash no longer matches the declaration at the same version.
      tampered =
        String.replace(
          File.read!(path),
          ~r/"hash": "e008aef6[0-9a-f]+"/,
          ~s("hash": "#{String.duplicate("0", 64)}")
        )

      File.write!(path, tampered)

      error = assert_raise Mix.Error, fn -> Mix.Task.rerun("ash_acceptance.lock", ["--check"]) end
      assert Exception.message(error) =~ "1 criteria refused"
      assert output() =~ "changed     OFF-1/AC-1: changed at version 1"
    end
  end

  describe "mix ash_acceptance.export --sdlc" do
    test "writes byte-stable YAML that names no journey, and --check fails on drift", %{
      root: root
    } do
      Mix.Task.rerun("ash_acceptance.export", ["--sdlc"])
      assert output() =~ "wrote 1 file(s) to .sdlc/acceptance"
      path = Path.join(root, ".sdlc/acceptance/OFF-1.yaml")
      yaml = File.read!(path)

      assert yaml =~ ~s(item: "OFF-1")
      assert yaml =~ ~s(  - id: "OFF-1/AC-1")
      assert yaml =~ ~s(    verify: "e2e")
      assert yaml =~ ~s(    verify: "eval")
      assert yaml =~ ~s(    verify: "manual")
      assert yaml =~ ~s(    test: "ash_acceptance:OFF-1/AC-4")
      for journey <- ["revoke_a_leavers_access", "add_a_person"], do: refute(yaml =~ journey)

      Mix.Task.rerun("ash_acceptance.export", ["--sdlc"])
      _ = output()
      assert File.read!(path) == yaml

      Mix.Task.rerun("ash_acceptance.export", ["--sdlc", "--check"])
      assert output() =~ "1 file(s) up to date"

      File.write!(path, yaml <> "# edited\n")

      error =
        assert_raise Mix.Error, fn ->
          Mix.Task.rerun("ash_acceptance.export", ["--sdlc", "--check"])
        end

      assert Exception.message(error) =~ "out of date: .sdlc/acceptance/OFF-1.yaml"
    end

    test "--check fails when a file is missing" do
      error =
        assert_raise Mix.Error, fn ->
          Mix.Task.rerun("ash_acceptance.export", ["--sdlc", "--check"])
        end

      assert Exception.message(error) =~ "out of date"
    end
  end

  test "a spec its verifiers reject stops every task" do
    module = Module.concat(__MODULE__, "Rejected#{System.unique_integer([:positive])}")

    source =
      AshAcceptance.Test.SpecSource.module(
        module,
        AshAcceptance.Test.SpecSource.criterion(
          "as :auditor\nact open: :people\nobserve do\n  lands_on :people\nend"
        )
      )

    # Compiled without --warnings-as-errors, the module exists; the tasks still refuse it.
    ExUnit.CaptureIO.capture_io(:stderr, fn -> AshAcceptance.Test.SpecSource.compile(source) end)
    Application.put_env(:ash_acceptance, :specs, [module])

    for task <- ["ash_acceptance.plan", "ash_acceptance.lock"] do
      error = assert_raise Mix.Error, fn -> Mix.Task.rerun(task, []) end
      assert Exception.message(error) =~ "is rejected by its verifiers"
      assert Exception.message(error) =~ "persona role :auditor"
    end
  end
end
