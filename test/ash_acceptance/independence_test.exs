defmodule AshAcceptance.IndependenceTest do
  @moduledoc """
  The judged cascade is behaviours of this package, and `ash_judgments` is one
  implementation of them. The dependency points that way only: this package
  builds and is tested without it.
  """

  use ExUnit.Case, async: true

  test "ash_judgments is not a dependency, direct or transitive" do
    refute Map.has_key?(Mix.Dep.Lock.read(), :ash_judgments)
    refute Code.ensure_loaded?(AshJudgments.Acceptance)
  end
end
