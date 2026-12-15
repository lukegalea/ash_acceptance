if Code.ensure_loaded?(AshPaper.Raster) do
  defmodule AshAcceptance.Packet.Paper.Schema do
    @moduledoc """
    AshPaper schema for the acceptance ceremony record. A section per criterion,
    followed by one section per journey run and its reproduced steps/figures.
    Hosts add this schema to `config :ash_paper, schemas: [...]` to lock it.
    """

    use AshPaper.Schema

    paper do
      key :ash_acceptance_packet
      version 1

      field :candidate, :text, label: "Candidate SHA-256"
      field :tree, :text, label: "Source tree"

      section :criteria do
        heading [:heading]
        field :given, :text, label: "Given"
        field :when, :text, label: "When"
        field :then, :text, label: "Then"
        field :risk, :text, label: "Risk"
        field :verdict, :text, label: "Verdict"
        field :test_reference, :text, label: "Host test reference"
        field :procedure, :text, label: "Reproduce"
        field :evidence, :text, label: "Evidence"
      end

      section :journeys do
        heading [:heading]
        field :run, :text, label: "Run"
        figures([:figures])

        table :steps do
          field :step, :text, label: "Step"
          field :status, :text, label: "Status"
          field :what_happened, :text, label: "What happened"
          field :trace, :text, label: "Trace"
        end
      end
    end
  end
end
