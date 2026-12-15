defmodule AshAcceptance.Evidence.PerformanceTest do
  use ExUnit.Case, async: true

  alias AshAcceptance.Evidence.{Collect, Observe}
  alias AshJourneys.Manifest.Step

  @request %{
    "protocol" => "graphql",
    "operation" => "SaveContract",
    "operation_type" => "mutation"
  }

  defp step(request) do
    %Collect.Step{
      manifest: %{run_id: "ci-performance"},
      journey: "edit_contract",
      version: 1,
      locale: "en",
      attempt: 1,
      name: "save",
      step: %Step{requests: [request]},
      atoms: %{}
    }
  end

  defp env do
    %{criterion: %{"id" => "PERF-1/AC-1"}, registry: nil, catalog: nil, world: nil}
  end

  defp fact(type, request, within) do
    observation = %{"type" => type, "request" => @request, "within" => within}
    Observe.observation(env(), 0, 0, observation, step(request))
  end

  defp browser_request(duration_ms) do
    %{
      "app" => "main",
      "operation" => "SaveContract",
      "operation_type" => "mutation",
      "method" => "POST",
      "route" => "/graphql",
      "source" => "network",
      "status" => 200,
      "duration_ms" => duration_ms,
      "trace_id" => "0123456789abcdef0123456789abcdef",
      "server" => %{
        "trace_id" => "0123456789abcdef0123456789abcdef",
        "span_id" => "0123456789abcdef",
        "duration_ms" => duration_ms
      }
    }
  end

  test "request duration is enforced and an unmeasured duration is unknown" do
    assert %{partition: :in} = fact("request", browser_request(900), 1_000)
    assert %{partition: :out} = fact("request", browser_request(1_100), 1_000)

    assert %{partition: :unknown} =
             fact("request", Map.delete(browser_request(900), "duration_ms"), 1_000)
  end

  test "fractional browser request durations remain measured" do
    assert %{partition: :in} = fact("request", browser_request(999.5), 1_000)
    assert %{partition: :out} = fact("request", browser_request(1_000.5), 1_000)
  end

  test "served uses the server span duration and requires the request's own trace" do
    request = browser_request(900)
    assert %{partition: :in} = fact("served", request, 1_000)

    slow = put_in(request, ["server", "duration_ms"], 1_100)
    assert %{partition: :out} = fact("served", slow, 1_000)

    unmeasured = put_in(request, ["server", "duration_ms"], nil)
    assert %{partition: :unknown} = fact("served", unmeasured, 1_000)

    wrong_trace = put_in(request, ["server", "trace_id"], "ffffffffffffffffffffffffffffffff")
    assert %{partition: :unknown} = fact("served", wrong_trace, 1_000)
  end

  defp acknowledgement_fact(duration_ms, within) do
    reads = step(browser_request(900))

    reads = %{
      reads
      | step: Map.put(reads.step, :ack_ms, duration_ms),
        atoms: if(is_integer(duration_ms), do: %{"acknowledgement" => %{id: "A-ack"}}, else: %{})
    }

    Observe.observation(env(), 0, 0, %{"type" => "acknowledged", "within" => within}, reads)
  end

  test "acknowledgement timing is bounded and missing timing is unknown" do
    assert %{partition: :in, atoms: ["A-ack"]} = acknowledgement_fact(100, 100)
    assert %{partition: :out, atoms: ["A-ack"]} = acknowledgement_fact(101, 100)
    assert %{partition: :unknown, atoms: []} = acknowledgement_fact(nil, 100)
  end

  test "collection addresses the recorded acknowledgement duration" do
    run =
      AshAcceptance.Test.Evidence.revoke("en",
        step_overrides: %{"deactivate" => %{ack_ms: 73}}
      )

    {:ok, collected} =
      Collect.collect(
        [run],
        AshAcceptance.Test.Evidence.tree(),
        AshAcceptance.Test.Evidence.journeys()
      )

    acknowledgement =
      Enum.find(Map.values(collected.atoms), &(&1.key == "acknowledgement"))

    assert acknowledgement.kind == :acknowledgement
    assert acknowledgement.value == %{"duration_ms" => 73}
  end
end
