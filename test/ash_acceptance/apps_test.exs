defmodule AshAcceptance.AppsTest do
  @moduledoc """
  Criteria about more than one app: the app is part of the vocabulary, evidence
  is keyed by app, a request the browser captured never proves on its own what
  the server did, and an await that did not see its record is never a pass.

  The cases where data is missing or errored come first: each was, somewhere,
  read as a pass.
  """

  use ExUnit.Case, async: true

  import Spark.Test
  alias AshAcceptance.Test.SpecSource

  alias AshAcceptance.{Candidate, Compile, Plan}
  alias AshAcceptance.Evidence.{Collect, Run}
  alias AshJourneys.Manifest

  @commit String.duplicate("a", 40)
  @tree_id String.duplicate("b", 40)
  @trace "4bf92f3577b34da6a3ce929d0e0e4736"
  @other_trace "0af7651916cd43dd8448eb211c80319c"
  @span "00f067aa0ba902b7"

  defp journeys do
    {:ok, journeys} = AshJourneys.Lock.declared([AshAcceptance.Test.AppJourneys])
    journeys
  end

  defp declared do
    {:ok, declared} = AshAcceptance.Specs.declared([AshAcceptance.Test.AppsSpec])
    declared
  end

  defp tree, do: %{commit: @commit, id: @tree_id}

  defp request(overrides \\ %{}) do
    Map.merge(
      %{
        "app" => "second",
        "method" => "POST",
        "route" => "/graphql",
        "operation" => "UpdateItem",
        "operation_type" => "mutation",
        "status" => 200,
        "source" => "network",
        "node" => 3
      },
      overrides
    )
  end

  defp await(overrides \\ %{}) do
    Map.merge(
      %{
        "node" => 0,
        "kind" => "user",
        "binding" => "person",
        "app" => "main",
        "status" => "visible",
        "within" => 5_000,
        "waited_ms" => 0,
        "attempts" => 1
      },
      overrides
    )
  end

  defp step(name, opts) do
    %Manifest.Step{
      name: name,
      actor: "admin",
      status: Keyword.get(opts, :status, :passed),
      attempts: 1,
      snapshot: %{
        "url" => %{"status" => "measured", "path" => "/"},
        "a11y" => %{"status" => "unmeasured", "reason" => "errored", "detail" => "none"},
        "data_model" => %{"status" => "unmeasured", "reason" => "errored", "detail" => "none"}
      },
      interactions: Keyword.get(opts, :interactions, []),
      expectations: Keyword.get(opts, :expectations, []),
      audit: [],
      figures: [],
      requests: Keyword.get(opts, :requests, []),
      awaits: Keyword.get(opts, :awaits, [])
    }
  end

  defp performed(node, type, surface, extra \\ %{}),
    do:
      Map.merge(
        %{"node" => node, "type" => type, "surface" => surface, "status" => "performed"},
        extra
      )

  # A first-attempt run of the two-app journey; `opts` set what the edit step
  # captured and what the await measured.
  defp run(opts \\ []) do
    %{ir: ir, hash: hash} = journeys()["edit_in_the_second_app"]

    steps = [
      step("find", interactions: [performed(0, "open", "people")]),
      step("edit",
        interactions: [
          performed(0, "open", "item"),
          performed(1, "fill", "item", %{"anchor" => "item.title"}),
          performed(2, "click", "item", %{"anchor" => "item.save"})
        ],
        expectations: [%{"node" => 3, "type" => "request", "status" => "passed"}],
        requests: Keyword.get(opts, :requests, [request()])
      ),
      step("seen",
        status: Keyword.get(opts, :seen_status, :passed),
        interactions: [performed(1, "open", "people")],
        awaits: Keyword.get(opts, :awaits, [await()])
      )
    ]

    status =
      cond do
        Enum.any?(steps, &(&1.status == :errored)) -> :errored
        Enum.any?(steps, &(&1.status == :failed)) -> :failed
        true -> :passed
      end

    manifest = %Manifest{
      run_id: Keyword.get(opts, :run_id, "ci-apps"),
      commit: @commit,
      journey: "edit_in_the_second_app",
      version: ir["version"],
      declaration_hash: hash,
      locale: "en",
      environment: :test,
      browser: %{name: "chromium", version: "1", executable: "chromium"},
      status: status,
      capture: ~w(a11y audit data_model expectations interactions url),
      tree: %{commit: @commit, id: @tree_id, clean: true},
      steps: steps
    }

    Run.new(manifest, ref: AshAcceptance.Evidence.Atom.sha256(:erlang.term_to_binary(manifest)))
  end

  defp compile_runs(runs) do
    {:ok, candidate} = Compile.run(declared(), journeys(), runs, tree: tree(), judge: nil)
    candidate
  end

  defp verdict_of(candidate, id), do: Enum.find(candidate.criteria, &(&1["id"] == id))

  defp facts(runs, id) do
    {:ok, collected} = Collect.collect(runs, tree(), journeys())
    Compile.facts(declared(), journeys(), collected)[id].facts
  end

  describe "a claim about the server, evidenced only by the browser's capture" do
    test "a request the browser saw answered 200, with no server span, is unknown, never met" do
      assert [fact] = facts([run()], "APP-1/AC-2")
      assert fact.partition == :unknown
      assert fact.reason =~ "only the browser's capture"
      assert fact.app == "second"

      assert verdict_of(compile_runs([run()]), "APP-1/AC-2")["verdict"] == "insufficient"
    end

    test "a page-recorded request with a trace id but no server span is unknown" do
      runs = [run(requests: [request(%{"source" => "page", "trace_id" => @trace})])]
      assert [%{partition: :unknown}] = facts(runs, "APP-1/AC-2")
      assert verdict_of(compile_runs(runs), "APP-1/AC-2")["verdict"] == "insufficient"
    end

    test "a server span of another trace does not count" do
      runs = [
        run(
          requests: [
            request(%{
              "trace_id" => @trace,
              "server" => %{"trace_id" => @other_trace, "span_id" => @span}
            })
          ]
        )
      ]

      assert [fact] = facts(runs, "APP-1/AC-2")
      assert fact.partition == :unknown
      assert fact.reason =~ "not in the request's own trace"
      assert verdict_of(compile_runs(runs), "APP-1/AC-2")["verdict"] == "insufficient"
    end

    test "a server span with no trace id on the request does not count" do
      runs = [
        run(requests: [request(%{"server" => %{"trace_id" => @trace, "span_id" => @span}})])
      ]

      assert [%{partition: :unknown}] = facts(runs, "APP-1/AC-2")
    end

    test "a span the backend recorded but no answer seen is unknown" do
      runs = [
        run(
          requests: [
            request(%{
              "trace_id" => @trace,
              "server" => %{"trace_id" => @trace, "span_id" => @span}
            })
            |> Map.delete("status")
          ]
        )
      ]

      assert [%{partition: :unknown}] = facts(runs, "APP-1/AC-2")
    end

    test "no request captured is unknown, not a refusal" do
      assert [fact] = facts([run(requests: [])], "APP-1/AC-2")
      assert fact.partition == :unknown
      assert fact.reason =~ "not proof it was not sent"
    end

    test "the backend's span in the request's own trace makes it met" do
      runs = [
        run(
          requests: [
            request(%{
              "trace_id" => @trace,
              "server" => %{"trace_id" => @trace, "span_id" => @span}
            })
          ]
        )
      ]

      assert [fact] = facts(runs, "APP-1/AC-2")
      assert fact.partition == :in
      assert fact.reason =~ @span

      candidate = compile_runs(runs)
      assert verdict_of(candidate, "APP-1/AC-2")["verdict"] == "met"
      assert Candidate.verify(candidate) == :ok
    end

    test "an answer of 400 or more is not met, span or not" do
      runs = [
        run(
          requests: [
            request(%{
              "status" => 500,
              "trace_id" => @trace,
              "server" => %{"trace_id" => @trace, "span_id" => @span}
            })
          ]
        )
      ]

      assert [%{partition: :out}] = facts(runs, "APP-1/AC-2")
      assert verdict_of(compile_runs(runs), "APP-1/AC-2")["verdict"] == "not_met"
    end
  end

  describe "a claim about the client" do
    test "no request captured is unknown, never met and never not met" do
      assert [%{partition: :unknown}] = facts([run(requests: [])], "APP-1/AC-1")

      assert verdict_of(compile_runs([run(requests: [])]), "APP-1/AC-1")["verdict"] ==
               "insufficient"
    end

    test "a request with no answer seen is unknown" do
      runs = [run(requests: [Map.delete(request(), "status")])]
      assert [%{partition: :unknown}] = facts(runs, "APP-1/AC-1")
    end

    test "a request to another app's API does not count" do
      runs = [run(requests: [request(%{"app" => "main"})])]
      assert [%{partition: :unknown}] = facts(runs, "APP-1/AC-1")
    end

    test "the capture decides it: answered 200 is met, answered 500 is not" do
      assert verdict_of(compile_runs([run()]), "APP-1/AC-1")["verdict"] == "met"

      runs = [run(requests: [request(%{"status" => 500})])]
      assert verdict_of(compile_runs(runs), "APP-1/AC-1")["verdict"] == "not_met"
    end
  end

  describe "an await" do
    test "a timeout recorded on a step that says it passed makes the run not evidence" do
      runs = [
        run(
          awaits: [
            await(%{
              "status" => "timeout",
              "waited_ms" => 5_003,
              "stalled_at" => "awaiting_receipt"
            })
          ]
        )
      ]

      {:ok, collected} = Collect.collect(runs, tree(), journeys())
      assert collected.used == []
      assert [%{"reasons" => reasons}] = collected.excluded
      assert Enum.any?(reasons, &(&1["code"] == "await_not_visible"))

      assert verdict_of(compile_runs(runs), "APP-1/AC-3")["verdict"] == "insufficient"
    end

    test "a step the runner errored on its await is not evidence" do
      runs = [
        run(
          seen_status: :errored,
          awaits: [await(%{"status" => "timeout", "waited_ms" => 5_003})]
        )
      ]

      {:ok, collected} = Collect.collect(runs, tree(), journeys())
      assert collected.used == []
      assert verdict_of(compile_runs(runs), "APP-1/AC-3")["verdict"] == "insufficient"
    end

    test "a probe error, and a visible beyond the await's own bound, are not evidence either" do
      for a <- [
            await(%{"status" => "error", "reason" => "unknown_phase"}),
            await(%{"waited_ms" => 6_000})
          ] do
        {:ok, collected} = Collect.collect([run(awaits: [a])], tree(), journeys())
        assert collected.used == [], inspect(a)
      end
    end

    test "no await recorded is unmeasured: unknown, never met" do
      assert [fact] = facts([run(awaits: [])], "APP-1/AC-3")
      assert fact.partition == :unknown
      assert fact.reason =~ "unmeasured"

      assert verdict_of(compile_runs([run(awaits: [])]), "APP-1/AC-3")["verdict"] ==
               "insufficient"
    end

    test "visible within the criterion's bound is met, in the app that saw it" do
      runs = [run(awaits: [await(%{"waited_ms" => 120, "attempts" => 4})])]
      assert [fact] = facts(runs, "APP-1/AC-3")
      assert fact.partition == :in
      assert fact.app == "main"
      assert verdict_of(compile_runs(runs), "APP-1/AC-3")["verdict"] == "met"
    end
  end

  describe "the app in the vocabulary" do
    test "a criterion on the default app writes no app, so a spec about one app keeps its hashes" do
      d = declared()
      refute Map.has_key?(d["APP-1/AC-4"].ir, "app")
      assert d["APP-1/AC-1"].ir["app"] == "second"
      [block] = d["APP-1/AC-3"].ir["observe"]
      assert block["app"] == "main"
    end

    test "the plan matches only steps walking the criterion's app" do
      report = Plan.plan(declared(), journeys())
      by_id = Map.new(report["criteria"], &{&1["id"], &1})

      assert by_id["APP-1/AC-1"]["status"] == "reachable"
      assert [%{"step" => "edit"}] = by_id["APP-1/AC-1"]["candidates"]
      assert by_id["APP-1/AC-3"]["status"] == "reachable"

      # The same act in the default app is another app's act.
      main =
        put_in(declared()["APP-1/AC-1"], [Access.key(:ir), "app"], nil)
        |> then(&Map.put(declared(), "APP-1/AC-1", &1))

      report = Plan.plan(main, journeys())
      entry = Enum.find(report["criteria"], &(&1["id"] == "APP-1/AC-1"))
      assert entry["status"] == "unreachable"
      assert [%{"dimension" => "app"}] = entry["missing"]
    end

    test "an observe block's after interactions must be in its app" do
      d = declared()
      [block] = d["APP-1/AC-3"].ir["observe"]

      d =
        Map.update!(d, "APP-1/AC-3", fn entry ->
          put_in(entry, [Access.key(:ir), "observe"], [Map.put(block, "app", "second")])
        end)

      entry = Enum.find(Plan.plan(d, journeys())["criteria"], &(&1["id"] == "APP-1/AC-3"))
      assert entry["status"] == "unreachable"
      assert [%{"dimension" => "after"}] = entry["missing"]
    end

    test "atoms of a step in another app are keyed by it; the default app's are not" do
      {:ok, collected} = Collect.collect([run()], tree(), journeys())
      edit = Enum.find(collected.steps, &(&1.name == "edit"))
      seen = Enum.find(collected.steps, &(&1.name == "seen"))

      assert %{"app" => "second"} = AshAcceptance.Evidence.Atom.address(edit.atoms["step"])
      refute Map.has_key?(AshAcceptance.Evidence.Atom.address(seen.atoms["step"]), "app")
      assert edit.atoms["request.0"].kind == :request
      assert seen.atoms["await.0"].kind == :await
    end
  end

  describe "refused when the spec compiles" do
    defp spec_errors(body, opts) do
      module = SpecSource.fresh(__MODULE__)

      case dsl_errors(do: compile_source(SpecSource.module(module, body, opts))) do
        [{^module, errors}] -> Enum.map(errors, &Exception.message/1)
        [] -> []
      end
    end

    defp compile_source(source), do: Code.compile_string(source)

    @apps "apps: [main: [surfaces: AshAcceptance.Test.Surfaces], second: [surfaces: AshAcceptance.Test.SecondSurfaces]], default_app: :main"

    test "an app the spec does not declare" do
      body =
        SpecSource.criterion("""
        as :tenant_admin
        app :third
        given fixtures: [{:user, "dana"}]
        act open: :people
        observe do
          lands_on :people
        end
        """)

      assert [message] = spec_errors(body, surfaces: @apps)
      assert message =~ "app :third is not one the spec declares"
    end

    test "an app named in a spec about one app" do
      body =
        SpecSource.criterion("""
        as :tenant_admin
        app :second
        given fixtures: [{:user, "dana"}]
        act open: :people
        observe do
          lands_on :people
        end
        """)

      assert [message] = spec_errors(body, [])
      assert message =~ "the spec is about one app"
    end

    test "a block in another app with no after interactions there" do
      body =
        SpecSource.criterion("""
        as :tenant_admin
        app :second
        given fixtures: [{:user, "dana"}]
        act click: {:item, "item.save"}
        observe app: :main do
          lands_on :people
        end
        """)

      assert [message] = spec_errors(body, surfaces: @apps)
      assert message =~ "names no `after:` interactions"
    end

    test "a request that is neither a GraphQL operation nor an HTTP route" do
      body =
        SpecSource.criterion("""
        as :tenant_admin
        given fixtures: [{:user, "dana"}]
        act open: :people
        observe do
          served {:http, :fetch, "/api/items"}
        end
        """)

      assert_raise Spark.Error.DslError, ~r/not an HTTP method/, fn ->
        Code.compile_string(SpecSource.module(SpecSource.fresh(__MODULE__), body, []))
      end
    end
  end
end
