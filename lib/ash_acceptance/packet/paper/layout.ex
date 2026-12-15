if Code.ensure_loaded?(AshPaper.Raster) do
  defmodule AshAcceptance.Packet.Paper.Layout do
    @moduledoc """
    Print-friendly AshPaper layout for a ceremony packet. Hosts register and lock
    it with `config :ash_paper, layouts: [...]`.
    """

    use AshPaper.Layout,
      key: :ash_acceptance_packet,
      version: 1,
      path: Path.expand("packet.typ", __DIR__)
  end
end
