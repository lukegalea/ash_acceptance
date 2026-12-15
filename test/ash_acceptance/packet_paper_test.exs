if Code.ensure_loaded?(AshAcceptance.Packet.Paper) do
  defmodule AshAcceptance.Packet.PaperTest do
    use ExUnit.Case, async: true

    alias AshAcceptance.{Compile, Packet, Specs}
    alias AshAcceptance.Test.CheckSpec

    test "the PDF is rendered and read back before its digest is bound into the packet" do
      {:ok, declared} = Specs.declared([CheckSpec])

      {:ok, candidate} =
        Compile.run(declared, %{}, [],
          tree: %{commit: String.duplicate("a", 40), id: String.duplicate("b", 40)},
          checks: [%{"id" => "CHECK-1/AC-1", "suite" => "unit", "status" => "passed"}]
        )

      {:ok, packet} = Packet.build(candidate, declared, %{}, [], [])

      {:ok, theme} =
        AshPaper.Theme.new(%{
          key: "test-ceremony",
          version: 1,
          body_font: "Carlito",
          heading_font: "Carlito",
          body_size: 11,
          margin_x: 36,
          margin_y: 36,
          paper: "us-letter",
          accent: "#385b8a"
        })

      assert {:ok, rendered} = AshAcceptance.Packet.Paper.render(packet, theme)
      assert rendered.page_count > 0

      packet = Packet.with_pdf(packet, rendered)
      assert packet.manifest["pdf_sha256"] == rendered.digest
      assert Packet.verify(packet) == :ok
      assert Packet.verify_pdf(packet, rendered.bytes) == :ok
    end

    test "full-page figures above the old viewport pixel limit render to the PDF record" do
      width = 1280
      height = 3126
      rgba = :binary.copy(<<255, 255, 255, 255>>, width * height)
      raster = %AshJourneys.Raster{width: width, height: height, rgba: rgba}
      png = AshJourneys.Raster.encode(raster)
      digest = AshAcceptance.Evidence.Atom.sha256(png)

      packet = %Packet{
        html: "",
        manifest: %{},
        manifest_sha256: "",
        figures: %{digest => png},
        criteria: [],
        candidate: %{
          "digest" => String.duplicate("c", 64),
          "tree" => %{
            "commit" => String.duplicate("a", 40),
            "id" => String.duplicate("b", 40)
          }
        },
        runs: [
          %{
            "journey" => "full_page_capture",
            "locale" => "en",
            "stack" => nil,
            "status" => "passed",
            "run_id" => "full-page-test",
            "manifest_sha256" => String.duplicate("d", 64),
            "steps" => [
              %{
                "name" => "capture",
                "label" => "Full-page capture",
                "status" => "passed",
                "narration" => ["Review the complete contract page."],
                "trace_id" => nil,
                "trace_url" => nil,
                "ack_ms" => nil,
                "span_ids" => [],
                "requests" => [],
                "figures" => [
                  %{
                    "name" => "whole_page",
                    "sha256" => digest,
                    "raster_sha256" => AshJourneys.Raster.hash(raster),
                    "alt" => "Full-page screenshot"
                  }
                ]
              }
            ]
          }
        ]
      }

      {:ok, theme} =
        AshPaper.Theme.new(%{
          key: "test-full-page",
          version: 1,
          body_font: "Carlito",
          heading_font: "Carlito",
          body_size: 11,
          margin_x: 36,
          margin_y: 36,
          paper: "us-letter",
          accent: "#385b8a"
        })

      assert {:ok, rendered} = AshAcceptance.Packet.Paper.render(packet, theme)
      assert rendered.page_count > 0
    end
  end
end
