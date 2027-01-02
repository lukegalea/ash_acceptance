defmodule AshAcceptance.Cascade.Prompts do
  @moduledoc """
  The words the cascade puts to a model, in one place, each versioned by the
  SHA-256 of its text (`versions/0`): a candidate records the versions it was
  compiled with, and a changed prompt is a new version.

  The decision request puts the criterion first and the atom last, so the
  candidates of one criterion share a prefix (a runtime's prefix cache serves
  it once). The verdict request names the shortlist and asks for citations of
  it only.

  The verdict version also covers the rules `verdict_rules/0`, which the
  cascade puts in the request (`"rules"`) when it asks a malformed verdict
  again (`AshAcceptance.Cascade`): a verdict that may have been asked again is
  a different prompt from one that never could be.
  """

  @notes "Each evidence atom names its journey, locale and step. Judge only the evidence given; " <>
           "a masked region shows nothing. Evidence from another step or another locale says " <>
           "nothing about a claim on a different one."

  @options [
    %{"id" => "supports", "description" => "Supports: the evidence shows the criterion holds."},
    %{
      "id" => "contradicts",
      "description" => "Contradicts: the evidence shows the criterion does not hold."
    },
    %{
      "id" => "irrelevant",
      "description" => "Irrelevant: the evidence does not settle whether the criterion holds."
    }
  ]

  @verdict_system "You check acceptance evidence recorded by automated journey runs of a web " <>
                    "application. You get one criterion and a shortlist of evidence atoms, each " <>
                    "with an id. Decide whether the shortlist supports the criterion, contradicts " <>
                    "it, or is insufficient to decide. Write a short reason that refers to what " <>
                    "the atoms show, cite only the ids of the atoms your verdict rests on (none " <>
                    "when insufficient), and never cite an id that is not in the shortlist. " <>
                    @notes

  @verdict_system_agent "You check acceptance evidence recorded by an agent run (its tool " <>
                          "calls, checks, answer and changes). You get one criterion and a " <>
                          "shortlist of evidence atoms, each with an id. Decide whether the " <>
                          "shortlist supports the criterion, contradicts it, or is insufficient to " <>
                          "decide. Write a short reason that refers to what the atoms show, cite " <>
                          "only the ids of the atoms your verdict rests on (none when " <>
                          "insufficient), and never cite an id that is not in the shortlist. " <>
                          @notes

  @cite_rule "A supports or contradicts verdict must cite, in cited_ids, the id of every atom it rests on. " <>
               "If no atom supports or contradicts the criterion, answer insufficient with an empty cited_ids."

  @reason_rule "Give the reason in one or two sentences: which atoms you read and what they show. " <>
                 "If they do not settle the criterion, say what is missing in the reason; " <>
                 "a verdict with no reason, or a placeholder for one, is not an answer."

  @shortlist_rule "Cite only ids that are in the shortlist, exactly as they are written there."

  @json_rule "Answer with only the JSON object the response format asks for: " <>
               "reason (a string), cited_ids (shortlist ids) and verdict " <>
               "(supports, contradicts or insufficient)."

  @doc "The decision options, in order."
  @spec options() :: [map()]
  def options, do: @options

  @doc """
  The verdict system text. It follows the evidence source: `:journey` (the
  default) for journey runs, `:agent` for an agent run's atoms (`journey`
  `"agent:<agent>"`).
  """
  @spec verdict_system(:journey | :agent) :: String.t()
  def verdict_system(source \\ :journey)
  def verdict_system(:agent), do: @verdict_system_agent
  def verdict_system(_), do: @verdict_system

  @doc """
  The rules spelled out when a malformed verdict is asked again
  (`AshAcceptance.Cascade`): `:cite` for a `supports` or `contradicts` that
  cites no atom, `:shortlist` for a citation outside the shortlist, `:reason`
  for a reason that is blank, a placeholder or too short, and `:json` for an
  answer that is not the verdict's JSON. Part of the verdict version.
  """
  @spec verdict_rules() :: [
          cite: String.t(),
          shortlist: String.t(),
          reason: String.t(),
          json: String.t()
        ]
  def verdict_rules,
    do: [cite: @cite_rule, shortlist: @shortlist_rule, reason: @reason_rule, json: @json_rule]

  @doc "The notes every request carries."
  @spec notes() :: String.t()
  def notes, do: @notes

  @doc "A criterion's text for a model: its `then` (with `given` and `when`), and a question when there is one."
  @spec claim(map(), String.t() | nil) :: String.t()
  def claim(wording, question \\ nil) do
    base =
      case wording do
        %{"then" => t} = w ->
          "Given #{w["given"]}, when #{w["when"]}, then #{t}."

        text when is_binary(text) ->
          text
      end

    if question, do: base <> " Question: " <> question, else: base
  end

  @doc "The stage-3 request for `claim`."
  @spec decision(String.t()) :: map()
  def decision(claim) do
    %{
      "criterion" => claim,
      "notes" => @notes,
      "question" =>
        "Criterion: #{claim}\nDoes the evidence support the criterion, contradict it, or is it irrelevant to it?",
      "options" => @options
    }
  end

  @doc """
  The stage-4 request for `claim` over `shortlist` (`[%{id:, text:, image:}]`).
  `rules` (texts of `verdict_rules/0`) are what an ask again spells out after
  the shortlist, under `"rules"`; a first ask has none and no `"rules"` key.
  `source` picks the system text (`:journey` by default, `:agent` for an
  agent run's evidence).
  """
  @spec verdict(String.t(), [map()], [String.t()], :journey | :agent) :: map()
  def verdict(claim, shortlist, rules \\ [], source \\ :journey)

  def verdict(claim, shortlist, [], source),
    do: %{"system" => verdict_system(source), "criterion" => claim, "shortlist" => shortlist}

  def verdict(claim, shortlist, rules, source),
    do: Map.put(verdict(claim, shortlist, [], source), "rules", rules)

  @doc "The prompt versions."
  @spec versions() :: %{String.t() => String.t()}
  def versions do
    %{
      "decision" => sha([@notes, Jason.encode!(@options), "decision-v1"]),
      "verdict" =>
        sha([
          @verdict_system,
          @verdict_system_agent,
          @cite_rule,
          @shortlist_rule,
          @reason_rule,
          @json_rule,
          "verdict-v3"
        ])
    }
  end

  defp sha(parts), do: AshAcceptance.Evidence.Atom.sha256(Enum.join(parts, "\n"))
end
