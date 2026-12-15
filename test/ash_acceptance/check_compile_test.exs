defmodule AshAcceptance.CheckCompileTest do
  use ExUnit.Case, async: true

  alias AshAcceptance.{Candidate, Checks, Compile, Specs}
  alias AshAcceptance.Test.CheckSpec

  test "a check criterion compiles without a judge and binds recorded test results" do
    {:ok, declared} = Specs.declared([CheckSpec])

    assert {:ok, candidate} =
             Compile.run(declared, %{}, [],
               tree: %{commit: String.duplicate("a", 40), id: String.duplicate("b", 40)},
               checks: %{
                 "format" => 1,
                 "checks" => [%{"id" => "CHECK-1/AC-1", "suite" => "unit", "status" => "passed"}]
               }
             )

    assert Candidate.verify(candidate) == :ok
    assert candidate.versions["checks_format"] == Checks.format()

    assert [%{"kind" => "check", "status" => "check", "verdict" => "met"}] =
             candidate.criteria
  end
end
