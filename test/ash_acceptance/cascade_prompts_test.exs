defmodule AshAcceptance.CascadePromptsTest do
  @moduledoc "The words the cascade puts to a model: the verdict system text follows the evidence source."
  use ExUnit.Case, async: true

  alias AshAcceptance.Cascade.Prompts

  @shortlist [%{id: "A1", text: "t", image: nil}]

  test "the verdict system text follows the evidence source" do
    journey = Prompts.verdict("The list is titled People.", @shortlist)
    agent = Prompts.verdict("The answer says done.", @shortlist, [], :agent)

    assert journey["system"] =~ "journey runs"
    refute journey["system"] =~ "agent run"
    assert agent["system"] =~ "agent run"
    refute agent["system"] =~ "journey runs"

    assert Prompts.verdict_system() == journey["system"]
    assert Prompts.verdict_system(:agent) == agent["system"]
    assert Prompts.verdict_system(:journey) == journey["system"]
  end

  test "an ask again keeps the source's system text and adds the rules" do
    request = Prompts.verdict("The answer says done.", @shortlist, [Prompts.verdict_rules()[:cite]], :agent)

    assert request["system"] == Prompts.verdict_system(:agent)
    assert request["rules"] == [Prompts.verdict_rules()[:cite]]
  end
end
