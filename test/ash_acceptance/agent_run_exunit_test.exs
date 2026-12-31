defmodule AshAcceptance.AgentRunExUnitTest do
  use ExUnit.Case, async: true

  alias AshAcceptance.{AgentRun, Checks, ExUnitFormatter}
  alias AshAcceptance.AgentRun.{Criterion, Observe}

  @tree %{"commit" => String.duplicate("a", 40), "id" => String.duplicate("b", 40)}
  @named %{"type" => "exunit", "suite" => "unit", "test" => "test/a_test.exs::adds"}
  @tagged %{"type" => "exunit", "suite" => "unit", "ac" => "X-1/AC-1"}

  defp result(name, status, extra \\ %{}),
    do:
      Map.merge(
        %{"file" => "test/a_test.exs", "name" => name, "suite" => "unit", "status" => status},
        extra
      )

  defp check(results, extra \\ %{}),
    do:
      Map.merge(
        %{
          "id" => "suite",
          "kind" => "test",
          "exit" => 0,
          "results" => %{"format" => 1, "checks" => results}
        },
        extra
      )

  defp run(checks),
    do:
      AgentRun.new!(%{
        "id" => "r1",
        "agent" => "builder",
        "status" => "completed",
        "tree" => @tree,
        "checks" => checks
      })

  defp read(o, checks) do
    fact = Observe.evaluate("X-1/AC-1", 0, o, run(checks))
    {fact.partition, fact.reason}
  end

  test "it is in the vocabulary, as a code kind" do
    assert "exunit" in Observe.vocabulary()
    assert "exunit" in Observe.code_kinds()
  end

  test "it names a suite and exactly one of a test and a tag" do
    assert Observe.problems(@named) == []
    assert Observe.problems(@tagged) == []

    for bad <- [
          Map.delete(@named, "suite"),
          Map.delete(@named, "test"),
          Map.put(@named, "ac", "X-1/AC-1"),
          %{@named | "test" => "adds"},
          %{@named | "test" => "test/a_test.exs::"},
          %{@named | "test" => "::adds"},
          %{@named | "test" => ""},
          %{@tagged | "ac" => ["X-1/AC-1"]},
          Map.put(@named, "check", 1),
          Map.put(@named, "attested", "yes")
        ] do
      assert [_ | _] = Observe.problems(bad)
      assert {:unknown, _} = read(bad, [check([result("adds", "passed")])])
    end
  end

  test "the named test decides, and another test's failure does not" do
    assert {:in, why} = read(@named, [check([result("adds", "passed")])])
    assert why =~ "test/a_test.exs::adds passed"

    others = [result("adds", "passed"), result("subtracts", "failed")]
    assert {:in, _} = read(@named, [check(others, %{"exit" => 2})])
    assert {:out, _} = read(@named, [check([result("adds", "failed")], %{"exit" => 2})])
    # A failed test is out even when the command claims success.
    assert {:out, _} = read(@named, [check([result("adds", "failed")])])
  end

  test "a tag reads every test that carries it" do
    tag = %{"tags" => %{"ac" => ["X-1/AC-1", "X-1/AC-2"]}}
    assert {:in, _} = read(@tagged, [check([result("one", "passed", tag)])])

    assert {:out, _} =
             read(@tagged, [
               check([result("one", "passed", tag), result("two", "failed", tag)], %{"exit" => 2})
             ])

    assert {:unknown, _} = read(@tagged, [check([result("X-1/AC-1", "passed")])])
  end

  test "a named test is not matched by the criterion's own tag or id" do
    other = result("other", "passed", %{"id" => "X-1/AC-1", "tags" => %{"ac" => "X-1/AC-1"}})
    assert {:unknown, _} = read(@named, [check([other])])
  end

  test "what the results do not show is unknown" do
    assert {:unknown, _} = read(@named, [check([result("adds", "skipped")])])
    assert {:unknown, _} = read(@named, [check([])])

    assert {:unknown, _} =
             read(@named, [check([result("adds", "passed", %{"suite" => "other"})])])

    assert {:unknown, _} = read(@named, [])
    assert {:unknown, _} = read(@named, nil)
    assert {:unknown, _} = read(@named, [Map.delete(check([]), "results")])

    for unreadable <- [%{"format" => 9, "checks" => []}, "text", [%{"status" => "green"}]] do
      assert {:unknown, why} = read(@named, [%{check([]) | "results" => unreadable}])
      assert why =~ "results"
    end
  end

  test "a broken test run is unknown, though the named test passed before it broke" do
    assert {:unknown, why} = read(@named, [check([result("adds", "passed")], %{"exit" => 1})])
    assert why =~ "exited 1"
  end

  test "of several checks, those that hold the test decide" do
    lint = %{"id" => "other", "kind" => "test", "exit" => 1}
    elsewhere = check([result("else", "passed")], %{"id" => "elsewhere"})
    passed = check([result("adds", "passed")])
    failed = check([result("adds", "failed")], %{"id" => "again", "exit" => 2})

    assert {:in, _} = read(@named, [lint, elsewhere, passed])
    assert {:out, _} = read(@named, [passed, failed])
    assert {:in, _} = read(Map.put(@named, "check", "suite"), [passed, failed])
    assert {:unknown, _} = read(Map.put(@named, "check", "elsewhere"), [passed, elsewhere])
    assert {:unknown, _} = read(@named, [%{passed | "kind" => "probe"}])
  end

  test "attested, it needs a CI job that vouches for the check" do
    assert {:unknown, _} =
             read(Map.put(@named, "attested", true), [check([result("adds", "passed")])])
  end

  test "the fact cites the check, so changed results change the evidence" do
    criterion = %{
      "id" => "X-1/AC-1",
      "version" => 1,
      "wording" => "It adds.",
      "observe" => [@named]
    }

    one = Criterion.verdict(criterion, [run([check([result("adds", "passed")])])])

    two =
      Criterion.verdict(criterion, [
        run([check([result("adds", "passed"), result("more", "passed")])])
      ])

    assert one["verdict"] == "met"
    assert map_size(one["evidence"]) == 1
    assert Map.keys(one["evidence"]) == Map.keys(two["evidence"])
    assert one["evidence"] != two["evidence"]
  end

  test "it reads what the formatter writes" do
    test = %ExUnit.Test{
      name: :"test sums adds",
      state: nil,
      tags: %{file: Path.join(File.cwd!(), "test/a_test.exs"), ac: "X-1/AC-1"}
    }

    envelope = fn t ->
      {:ok, e} = Checks.normalize([ExUnitFormatter.test_result(t, "unit")])
      e
    end

    named = %{@named | "test" => "test/a_test.exs::sums adds"}

    for o <- [named, @tagged] do
      assert {:in, _} = read(o, [%{check([]) | "results" => envelope.(test)}])

      failed = envelope.(%{test | state: {:failed, []}})
      assert {:out, _} = read(o, [%{check([], %{"exit" => 2}) | "results" => failed}])
    end
  end

  @tag :tmp_dir
  test "it reads a real ExUnit run", %{tmp_dir: dir} do
    script = Path.join(dir, "real_test.exs")
    out = Path.join(dir, "checks.json")

    File.write!(script, """
    ExUnit.start(autorun: false, exclude: [:left_out], formatters: [AshAcceptance.ExUnitFormatter])

    defmodule RealTest do
      use ExUnit.Case
      test "passes", do: assert(true)
      test "fails", do: assert(1 == 2)
      @tag :skip
      test "is skipped", do: :ok
      @tag :left_out
      test "is excluded", do: :ok
    end

    defmodule BrokenSetupTest do
      use ExUnit.Case
      setup_all do: raise("no")
      test "never runs", do: :ok
    end

    %{failures: failures} = ExUnit.run()
    System.halt(if failures == 0, do: 0, else: 2)
    """)

    paths = Enum.flat_map(:code.get_path(), &["-pa", to_string(&1)])

    {_output, exit} =
      System.cmd("elixir", paths ++ [script],
        env: [{"ASH_ACCEPTANCE_CHECKS_OUT", out}, {"ASH_ACCEPTANCE_SUITE", "unit"}],
        stderr_to_stdout: true
      )

    assert exit == 2
    recorded = %{check([], %{"exit" => exit}) | "results" => Checks.load!(out)}
    file = Path.relative_to(script, File.cwd!())
    named = &%{@named | "test" => "#{file}::#{&1}"}

    assert {:in, _} = read(named.("passes"), [recorded])
    assert {:out, _} = read(named.("fails"), [recorded])

    for name <- ["is skipped", "is excluded", "never runs", "is not there"] do
      assert {:unknown, _} = read(named.(name), [recorded])
    end
  end
end
