defmodule Mix.Tasks.AshAcceptance.Plan do
  @shortdoc "Reports, or checks, which journey steps can evidence each acceptance criterion"
  @moduledoc """
  `mix ash_acceptance.plan [--check] [--json PATH]`

  Matches every criterion of the specs in `config :ash_acceptance, specs: [...]`
  against the journeys in `config :ash_journeys, journeys: [...]`, statically:
  no browser, no run (`AshAcceptance.Plan`). It prints one line per criterion,
  `reachable`, `partial`, `unreachable`, `attested` or `retired`, with its
  candidate steps or what is missing.

    * `--json PATH` also writes the report as JSON (`-` for standard output
      instead of the lines). It is the to-do list of criteria no journey can yet
      evidence.
    * `--check` exits non-zero when any criterion is `unreachable` or `partial`.

  A spec its verifiers reject, or an id two specs declare, stops the task.
  """

  use Mix.Task

  alias AshAcceptance.Plan

  @impl true
  def run(args) do
    opts =
      case OptionParser.parse(args, strict: [check: :boolean, json: :string]) do
        {opts, [], []} -> opts
        _ -> Mix.raise("usage: mix ash_acceptance.plan [--check] [--json PATH]")
      end

    criteria = Mix.AshAcceptance.declared!()
    report = Plan.plan(criteria, Mix.AshAcceptance.journeys!())

    case opts[:json] do
      "-" ->
        IO.write(Plan.encode(report))

      nil ->
        Mix.shell().info(Plan.format(report))

      path ->
        File.mkdir_p!(Path.dirname(path))
        File.write!(path, Plan.encode(report))
        Mix.shell().info(Plan.format(report))
    end

    failing = Plan.failing(report)

    if opts[:check] && failing != [] do
      Mix.raise(
        "ash_acceptance.plan: #{length(failing)} criteria no declared journey can fully evidence: " <>
          Enum.map_join(failing, ", ", &"#{&1["id"]} (#{&1["status"]})")
      )
    end
  end
end
