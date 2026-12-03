defmodule Mix.Tasks.AshAcceptanceNoNetworkTest do
  @moduledoc """
  `plan --check`, the lock and the gate call no judge component and no
  network: with a judge configured whose every component (and every HTTP
  call) raises, they still run.
  """

  # The tasks read the working directory and the application environment.
  use ExUnit.Case, async: false

  import AshAcceptance.Test.Evidence

  alias AshAcceptance.Test.RaisingJudge

  setup do
    root =
      Path.join(
        System.tmp_dir!(),
        "ash_acceptance_no_network_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(root)

    previous =
      for {app, key} <- [
            {:ash_acceptance, :specs},
            {:ash_journeys, :journeys},
            {:ash_acceptance, :judge}
          ],
          do: {app, key, Application.get_env(app, key)}

    raising_http = fn _request ->
      raise AshAcceptance.Test.NetworkCalled, "an HTTP request was sent"
    end

    Application.put_env(:ash_acceptance, :specs, [AshAcceptance.Test.OffboardingSpec])
    Application.put_env(:ash_journeys, :journeys, [AshAcceptance.Test.Journeys])

    Application.put_env(:ash_acceptance, :judge,
      embedder:
        {AshAcceptance.Adapters.Voyage,
         api_key_env: "AA_UNSET", zero_day_retention: true, http: raising_http},
      reranker: {RaisingJudge, []},
      decider:
        {AshAcceptance.Adapters.Splash,
         base_url: "http://judge.invalid/v1", model: "m", http: raising_http},
      verdicter: {RaisingJudge, []},
      ledger: {RaisingJudge, []}
    )

    Mix.shell(Mix.Shell.Process)
    cwd = File.cwd!()
    File.cd!(root)

    on_exit(fn ->
      File.cd!(cwd)
      Mix.shell(Mix.Shell.IO)

      for {app, key, value} <- previous do
        if value == nil,
          do: Application.delete_env(app, key),
          else: Application.put_env(app, key, value)
      end

      File.rm_rf!(root)
    end)

    :ok
  end

  test "plan --check, lock and lock --check call nothing" do
    Mix.Task.rerun("ash_acceptance.plan", ["--check"])
    Mix.Task.rerun("ash_acceptance.lock", [])
    Mix.Task.rerun("ash_acceptance.lock", ["--check"])
  end

  test "the gate and the deterministic facts call nothing" do
    {:ok, collected} =
      AshAcceptance.Evidence.Collect.collect([revoke("en"), revoke("fr")], tree(), journeys())

    facts =
      AshAcceptance.Compile.facts(declared(), journeys(), collected,
        world: AshAcceptance.Test.EvidenceWorld
      )

    assert facts["OFF-1/AC-2"].facts != []

    {:ok, judge} = AshAcceptance.Judge.load(AshAcceptance.Test.StubJudge.config())

    {:ok, candidate} =
      AshAcceptance.Compile.run(declared(), journeys(), [revoke("en"), revoke("fr")],
        tree: tree(),
        judge: judge
      )

    json = candidate |> AshAcceptance.Candidate.encode() |> Jason.decode!()

    # The gate reads the candidate alone, with the raising judge configured.
    assert {:blocked, _} = AshAcceptance.Gate.check(json)
  end
end
