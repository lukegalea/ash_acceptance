if Code.ensure_loaded?(AshPaper.Raster) do
  defmodule AshAcceptance.Packet.Paper do
    @moduledoc """
    AshPaper PDF record for an `AshAcceptance.Packet`.

    The PDF is not the collaboration surface: the self-contained HTML packet is.
    This renderer is the deterministic, read-back-verified record. Hosts pass a
    typed `AshPaper.Theme`; the schema and layout are `AshAcceptance.Packet.Paper.Schema`
    and `.Layout` and must be registered with `AshPaper` so `mix paper.lock` pins them.
    """

    alias AshAcceptance.Packet
    alias AshAcceptance.Packet.Paper.{Layout, Schema}
    alias AshPaper.{Payload, Render, Theme, Verify}

    # 20 MP permits tall 1280px full-page captures while bounding decoded RGBA to about 80 MB.
    @limits [max_pages: 200, timeout_ms: 120_000, max_figure_pixels: 20_000_000]

    @doc "The host's configured packet theme, or a configuration error."
    @spec theme() :: {:ok, Theme.t()} | {:error, String.t()}
    def theme do
      case Application.get_env(:ash_acceptance, :packet_theme) do
        {module, function, args} when is_atom(module) and is_atom(function) and is_list(args) ->
          case apply(module, function, args) do
            %Theme{} = theme -> {:ok, theme}
            other -> {:error, "packet_theme returned #{inspect(other)}, not an AshPaper.Theme"}
          end

        nil ->
          {:error, "configure :ash_acceptance, :packet_theme as {module, function, args}"}

        other ->
          {:error, "packet_theme must be {module, function, args}, got #{inspect(other)}"}
      end
    end

    @doc "Renders the packet and refuses the PDF unless AshPaper read-back passes."
    @spec render(Packet.t(), Theme.t(), keyword()) ::
            {:ok, Render.Rendered.t()} | {:error, term()}
    def render(%Packet{} = packet, %Theme{} = theme, opts \\ []) do
      with {:ok, payload} <- payload(packet, theme),
           {:ok, rendered} <-
             Render.render(Layout, theme, payload, [], render_opts(packet, opts)),
           %{status: :passed} <-
             Verify.read_back(
               rendered.bytes,
               rendered.marks,
               payload,
               [],
               theme,
               max_figure_pixels:
                 Keyword.get(opts, :max_figure_pixels, @limits[:max_figure_pixels])
             ) do
        {:ok, rendered}
      else
        %{status: status, problems: problems} ->
          {:error, {:read_back, status, problems}}

        {:error, _reason} = error ->
          error
      end
    end

    @doc "The frozen AshPaper payload for a packet."
    @spec payload(Packet.t(), Theme.t() | nil) :: {:ok, Payload.t()} | {:error, term()}
    def payload(%Packet{} = packet, theme \\ nil) do
      source = %{
        candidate: packet.candidate["digest"],
        tree:
          "commit #{packet.candidate["tree"]["commit"]}; tree #{packet.candidate["tree"]["id"]}",
        criteria: Enum.map(packet.criteria, &criterion/1),
        journeys: Enum.map(packet.runs, &journey(&1, theme || theme!(), packet.figures))
      }

      Payload.build(Schema, source, title: "Acceptance ceremony", locale: :en)
    end

    # A full-page capture is taller than the page its width fills, and Typst does
    # not scale an image down: drawn at its natural ratio it runs off the sheet and
    # read-back can no longer find the image between its figure's marks. A figure
    # whose ratio would overrun the text height takes the width that fits instead.
    @fit_fraction 0.94
    @page_sizes %{
      "a0" => {841.89, 1190.55},
      "a1" => {594.27, 841.89},
      "a2" => {419.53, 594.27},
      "a3" => {841.89, 1190.55},
      "a4" => {595.28, 841.89},
      "a5" => {419.53, 595.28},
      "a6" => {297.64, 419.53},
      "iso-a0" => {841.89, 1190.55},
      "iso-a1" => {594.27, 841.89},
      "iso-a2" => {419.53, 594.27},
      "iso-a3" => {841.89, 1190.55},
      "iso-a4" => {595.28, 841.89},
      "iso-a5" => {419.53, 595.28},
      "iso-a6" => {297.64, 419.53},
      "us-letter" => {612.0, 792.0},
      "us-legal" => {612.0, 1008.0},
      "us-executive" => {522.0, 756.0}
    }

    defp journey(run, theme, figures) do
      steps =
        run["steps"]
        |> Enum.with_index(1)
        |> Enum.map(fn {step, index} ->
          %{
            step: "#{index}. #{step["label"] || step["name"]}",
            status: step["status"],
            what_happened:
              lines(step["narration"], "No narration recorded.") <>
                acknowledgement(step["ack_ms"]),
            trace: step["trace_url"] || step["trace_id"] || "No trace id recorded."
          }
        end)

      figures =
        for {step, step_index} <- Enum.with_index(run["steps"], 1),
            {figure, figure_index} <- Enum.with_index(step["figures"], 1) do
          %{
            key: "s#{step_index}-f#{figure_index}-#{slug(figure["name"])}",
            digest: figure["sha256"],
            # The manifest carries ash_journeys' raster hash; read-back compares
            # pixels by ash_paper's own definition, so it is recomputed from the
            # figure bytes the packet carries. With no bytes it keeps the
            # recorded hash and read-back reports the difference, never a guess.
            raster: paper_raster_hash(figure, figures),
            alt: value(figure["alt"]),
            width: figure_width(figure, theme, figures)
          }
        end

      %{
        heading: "#{run["journey"]} (#{run["locale"]})",
        run:
          "#{run["status"]}; run #{run["run_id"]}; manifest SHA-256 #{run["manifest_sha256"]}; stack #{run["stack"] || "not recorded"}",
        steps: steps,
        figures: figures
      }
    end

    # The width (percent of the text width) the figure takes: 100, or the fraction
    # of the text width whose drawn height stays inside one page of text.
    defp figure_width(figure, theme, figures) do
      case {page_text(theme), figure_size(figure, figures)} do
        {{text_width, text_height}, {px_width, px_height}} when px_width > 0 and px_height > 0 ->
          ratio = px_height / px_width

          if ratio * text_width > @fit_fraction * text_height do
            trunc(@fit_fraction * text_height / ratio / text_width * 100)
          else
            100
          end

        _unmeasurable ->
          100
      end
    end

    defp page_text(%Theme{} = theme) do
      case Map.fetch(@page_sizes, theme.paper) do
        {:ok, {width, height}} ->
          {width - 2 * theme.margin_x, height - 2 * theme.margin_y}

        # An unknown paper size keeps the old full-width drawing.
        :error ->
          nil
      end
    end

    defp page_text(_no_theme), do: nil

    defp figure_size(figure, figures) do
      with bytes when is_binary(bytes) <- Map.get(figures, figure["sha256"]),
           {:ok, raster} <- AshJourneys.Raster.decode(bytes) do
        {raster.width, raster.height}
      else
        _other -> nil
      end
    end

    defp paper_raster_hash(figure, figures) do
      case Map.get(figures, figure["sha256"]) do
        bytes when is_binary(bytes) ->
          case AshPaper.Raster.hash(bytes) do
            {:ok, hash} -> hash
            _unsupported -> figure["raster_sha256"]
          end

        _no_bytes ->
          figure["raster_sha256"]
      end
    end

    defp theme! do
      case theme() do
        {:ok, %Theme{} = theme} -> theme
        _unconfigured -> nil
      end
    end

    defp render_opts(packet, opts) do
      [
        figures: packet.figures,
        max_figure_pixels: Keyword.get(opts, :max_figure_pixels, @limits[:max_figure_pixels]),
        max_pages: Keyword.get(opts, :max_pages, @limits[:max_pages]),
        timeout_ms: Keyword.get(opts, :timeout_ms, @limits[:timeout_ms])
      ]
    end

    defp criterion(criterion) do
      procedure =
        case criterion["procedure"] do
          [] ->
            if criterion["check_suite"] == "manual" or criterion["status"] == "attested",
              do: "No reproducible procedure declared.",
              else: "See the host test reference or recorded journey evidence below."

          steps ->
            Enum.join(steps, "\n")
        end

      evidence = lines(criterion["reasons"], "No evidence was recorded.")

      evidence =
        if is_binary(criterion["not_met"]),
          do: evidence <> "\nNot established by the current evidence: " <> criterion["not_met"],
          else: evidence

      %{
        heading: "#{criterion["item_title"] || criterion["id"]} — #{criterion["verdict"]}",
        given: value(criterion["given"]),
        when: value(criterion["when"]),
        then: value(criterion["then"]),
        risk: value(criterion["risk"]),
        verdict: value(criterion["verdict"]),
        test_reference: value(criterion["test_reference"]),
        procedure: procedure,
        evidence: evidence
      }
    end

    defp lines([], fallback), do: fallback
    defp lines(values, _fallback) when is_list(values), do: Enum.join(values, "\n")
    defp lines(value, _fallback), do: to_string(value)

    defp acknowledgement(duration_ms) when is_integer(duration_ms) and duration_ms >= 0,
      do: "\nClient acknowledgement: #{duration_ms} ms."

    defp acknowledgement(_duration_ms), do: ""

    defp value(nil), do: "Not recorded."
    defp value(value) when is_binary(value), do: value
    defp value(value), do: inspect(value)

    defp slug(value) do
      value
      |> to_string()
      |> String.replace(~r/[^A-Za-z0-9_-]/, "_")
    end
  end
end
