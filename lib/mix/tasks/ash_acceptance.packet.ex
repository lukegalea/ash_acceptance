defmodule Mix.Tasks.AshAcceptance.Packet do
  @shortdoc "Builds the self-contained HTML ceremony packet and optional PDF record"
  @moduledoc """
  `mix ash_acceptance.packet --candidate PATH --out DIR [--runs DIR] [--pdf] [--trace_url URL]`

  Reads a verified candidate, its recorded journey manifests and figures, then
  writes `candidate.json`, `packet.html` and a content-addressed `packet.json`
  under `DIR`. The HTML embeds figures and links traces when
  `config :ash_acceptance, :trace_url` supplies a URL or callback.

  `--pdf` also renders `packet.pdf` through the optional `ash_paper` dependency.
  Configure `:packet_theme` as `{module, function, args}`; register
  `AshAcceptance.Packet.Paper.Schema` and `.Layout` in `config :ash_paper` so the
  host's `mix paper.lock --check` pins them. The PDF is written only after
  ash_paper's read-back passes.
  """

  use Mix.Task

  alias AshAcceptance.{Evidence, Json, Packet}
  @compile {:no_warn_undefined, AshAcceptance.Packet.Paper}

  @impl true
  def run(args) do
    opts =
      case OptionParser.parse(args,
             strict: [
               candidate: :string,
               runs: :string,
               out: :string,
               pdf: :boolean,
               trace_url: :string
             ]
           ) do
        {opts, [], []} ->
          if is_binary(opts[:candidate]) and is_binary(opts[:out]), do: opts, else: usage()

        _other ->
          usage()
      end

    Mix.Task.run("app.config")
    candidate = read_json!(opts[:candidate], "candidate")
    runs = read_runs!(opts[:runs])
    declared = Mix.AshAcceptance.declared!()
    journeys = Mix.AshAcceptance.journeys!()
    trace_url = opts[:trace_url] || Application.get_env(:ash_acceptance, :trace_url)

    case Packet.build(candidate, declared, journeys, runs, trace_url: trace_url) do
      {:ok, packet} ->
        {packet, pdf_bytes} = if opts[:pdf], do: with_pdf!(packet), else: {packet, nil}
        :ok = Packet.verify(packet)
        if is_binary(pdf_bytes), do: :ok = Packet.verify_pdf(packet, pdf_bytes)
        write!(opts[:out], packet, pdf_bytes)

      {:error, reason} ->
        Mix.raise("ash_acceptance.packet: #{reason}")
    end
  end

  defp with_pdf!(packet) do
    unless Code.ensure_loaded?(AshAcceptance.Packet.Paper) do
      Mix.raise("ash_acceptance.packet: --pdf requires ash_paper in the host's dependencies")
    end

    case AshAcceptance.Packet.Paper.theme() do
      {:ok, theme} ->
        case AshAcceptance.Packet.Paper.render(packet, theme) do
          {:ok, rendered} ->
            {Packet.with_pdf(packet, rendered), rendered.bytes}

          {:error, reason} ->
            Mix.raise("ash_acceptance.packet: PDF render/read-back failed: #{inspect(reason)}")
        end

      {:error, reason} ->
        Mix.raise("ash_acceptance.packet: #{reason}")
    end
  end

  defp write!(dir, packet, pdf_bytes) do
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "candidate.json"), Json.encode!(packet.candidate))
    File.write!(Path.join(dir, "packet.html"), packet.html)

    envelope = %{
      "format" => 1,
      "manifest" => packet.manifest,
      "manifest_sha256" => packet.manifest_sha256
    }

    File.write!(Path.join(dir, "packet.json"), Json.encode!(envelope))
    if is_binary(pdf_bytes), do: File.write!(Path.join(dir, "packet.pdf"), pdf_bytes)

    Mix.shell().info(
      "ash_acceptance.packet: wrote candidate.json, packet.html and packet.json (manifest SHA-256 #{packet.manifest_sha256})" <>
        if(Map.has_key?(packet.manifest, "pdf_sha256"),
          do: "; packet.pdf SHA-256 #{packet.manifest["pdf_sha256"]}",
          else: ""
        )
    )
  end

  defp read_json!(path, label) do
    case File.read(path) do
      {:ok, bytes} ->
        case Jason.decode(bytes) do
          {:ok, map} when is_map(map) ->
            map

          {:ok, _other} ->
            Mix.raise("ash_acceptance.packet: #{label} must be a JSON object")

          {:error, error} ->
            Mix.raise(
              "ash_acceptance.packet: #{label} is invalid JSON: #{Exception.message(error)}"
            )
        end

      {:error, reason} ->
        Mix.raise(
          "ash_acceptance.packet: cannot read #{label} #{path}: #{:file.format_error(reason)}"
        )
    end
  end

  defp read_runs!(nil), do: []

  defp read_runs!(dir) do
    manifests =
      if File.regular?(Path.join(dir, AshJourneys.Manifest.file_name())) do
        [Path.join(dir, AshJourneys.Manifest.file_name())]
      else
        Path.wildcard(Path.join(dir, "**/#{AshJourneys.Manifest.file_name()}"))
      end

    for path <- Enum.sort(manifests) do
      case Evidence.Run.from_dir(Path.dirname(path)) do
        {:ok, run} ->
          run

        {:error, problems} ->
          Mix.raise(
            "ash_acceptance.packet: unreadable run #{Path.dirname(path)}: #{inspect(problems)}"
          )
      end
    end
  end

  defp usage do
    Mix.raise(
      "usage: mix ash_acceptance.packet --candidate PATH --out DIR [--runs DIR] [--pdf] [--trace_url URL]"
    )
  end
end
