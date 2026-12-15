defmodule AshAcceptance.ChecksTest do
  use ExUnit.Case, async: true

  alias AshAcceptance.{Checks, ExUnitFormatter, Specs}
  alias AshAcceptance.Test.CheckSpec

  setup do
    {:ok, declared} = Specs.declared([CheckSpec])
    %{ir: declared["CHECK-1/AC-1"].ir}
  end

  test "an ExUnit acceptance tag supplies a passed result", %{ir: ir} do
    checks = %{
      "format" => 1,
      "checks" => [
        %{
          "suite" => "unit",
          "status" => "passed",
          "file" => "test/check_test.exs",
          "name" => "the host test",
          "tags" => %{"ac" => "CHECK-1/AC-1"}
        }
      ]
    }

    assert %{"verdict" => "met", "checks" => [_]} = Checks.verdict(ir, checks)
  end

  test "an exact file and test reference supplies a passed result", %{ir: ir} do
    checks = [
      %{
        "suite" => "unit",
        "status" => "passed",
        "file" => "test/check_test.exs",
        "name" => "the host test"
      }
    ]

    assert %{"verdict" => "met"} = Checks.verdict(ir, checks)
  end

  test "a failure dominates a pass and missing or skipped results are not passes", %{ir: ir} do
    passed = %{"id" => "CHECK-1/AC-1", "suite" => "unit", "status" => "passed"}
    failed = %{"id" => "CHECK-1/AC-1", "suite" => "unit", "status" => "failed"}
    skipped = %{"id" => "CHECK-1/AC-1", "suite" => "unit", "status" => "skipped"}

    assert %{"verdict" => "not_met"} = Checks.verdict(ir, [passed, failed])
    assert %{"verdict" => "insufficient"} = Checks.verdict(ir, [skipped])
    assert %{"verdict" => "insufficient"} = Checks.verdict(ir, [])
  end

  test "malformed checks are refused" do
    assert {:error, message} = Checks.normalize([%{"status" => "mystery"}])
    assert message =~ "status"
  end

  test "the ExUnit formatter records only stable test identifiers and outcome" do
    test =
      struct!(ExUnit.Test,
        name: :"test the host test",
        tags: %{file: Path.expand("test/check_test.exs"), ac: "CHECK-1/AC-1"},
        state: {:passed, 123}
      )

    assert ExUnitFormatter.test_result(test, "unit") == %{
             "file" => "test/check_test.exs",
             "name" => "the host test",
             "suite" => "unit",
             "status" => "passed",
             "tags" => %{"ac" => "CHECK-1/AC-1"}
           }
  end
end
