defmodule Mix.Tasks.AshAcceptance.Chain do
  @shortdoc "Appends or verifies an acceptance certification hash chain"
  @moduledoc """
  `mix ash_acceptance.chain --verify PATH [--packet packet.json]`

  Checks an envelope written by `--append`: `{format: 1, head, entries}`. A
  bare `--verify` checks its sequence and hashes; it accepts the empty bootstrap
  chain. Passing `--packet` additionally requires a non-empty chain and verifies
  the packet's candidate, HTML, PDF and manifest against the current head.

  Appending requires `candidate.json`, `packet.json`, `packet.html` and the
  read-back-verified PDF from `mix ash_acceptance.packet --pdf`; the task
  verifies their content digests and binds the candidate, statement, HTML, PDF
  and packet manifest. It does not authenticate approver identities or
  signatures: the host must verify the statement against persisted
  certification with `AshAcceptance.Certification.verify_statement/3` before
  appending.

  mix ash_acceptance.chain --append priv/acceptance/chain.json \\
    --statement statement.json --packet ceremony/packet.json
  """

  use Mix.Task

  alias AshAcceptance.{Candidate, Chain, Json}

  @impl true
  def run(args) do
    opts =
      case OptionParser.parse(args,
             strict: [verify: :string, append: :string, statement: :string, packet: :string]
           ) do
        {opts, [], []} -> opts
        _other -> usage()
      end

    case {opts[:verify], opts[:append], opts[:statement], opts[:packet]} do
      {path, nil, nil, nil} when is_binary(path) ->
        verify!(path)

      {path, nil, nil, packet} when is_binary(path) and is_binary(packet) ->
        verify!(path, packet)

      {nil, path, statement, packet}
      when is_binary(path) and is_binary(statement) and is_binary(packet) ->
        append!(path, statement, packet)

      _other ->
        usage()
    end
  end

  defp verify!(path, packet_path \\ nil) do
    envelope = read_envelope!(path)

    if envelope["head"] != Chain.head(envelope["entries"]) do
      Mix.raise("ash_acceptance.chain: recorded head does not match the entries")
    end

    if packet_path, do: verify_current_packet!(envelope, packet_path)

    packet_note = if packet_path, do: "; packet matches the chain head", else: ""

    Mix.shell().info(
      "ash_acceptance.chain: #{length(envelope["entries"])} entries verified; head #{envelope["head"] || "empty"}#{packet_note}"
    )
  end

  defp verify_current_packet!(%{"entries" => []}, _packet_path) do
    Mix.raise(
      "ash_acceptance.chain: packet verification requires a non-empty certification chain"
    )
  end

  defp verify_current_packet!(envelope, packet_path) do
    entry = List.last(envelope["entries"])
    packet = read_json!(packet_path, "packet")
    manifest = packet["manifest"]

    cond do
      packet["format"] != 1 or not is_map(manifest) ->
        Mix.raise("ash_acceptance.chain: packet.json is not a format-1 packet envelope")

      not is_binary(packet["manifest_sha256"]) or
          Chain.digest(manifest) != packet["manifest_sha256"] ->
        Mix.raise("ash_acceptance.chain: packet manifest digest does not verify")

      not is_binary(manifest["pdf_sha256"]) ->
        Mix.raise("ash_acceptance.chain: packet manifest has no PDF digest")

      true ->
        validate_candidate!(packet_path, manifest["candidate_sha256"])
        packet_files = packet_files!(packet_path, manifest)

        case Chain.verify_packet(entry, packet_files) do
          :ok -> :ok
          {:error, reason} -> Mix.raise("ash_acceptance.chain: #{reason}")
        end
    end
  end

  defp append!(path, statement_path, packet_path) do
    chain =
      if File.exists?(path),
        do: read_envelope!(path),
        else: %{"format" => 1, "head" => nil, "entries" => []}

    statement = read_json!(statement_path, "statement")
    packet = read_json!(packet_path, "packet")
    manifest = packet["manifest"]

    cond do
      packet["format"] != 1 or not is_map(manifest) ->
        Mix.raise("ash_acceptance.chain: packet.json is not a format-1 packet envelope")

      not is_binary(manifest["pdf_sha256"]) ->
        Mix.raise("ash_acceptance.chain: a signed record requires the ash_paper PDF digest")

      Chain.digest(manifest) != packet["manifest_sha256"] ->
        Mix.raise("ash_acceptance.chain: packet manifest digest does not verify")

      chain["head"] != Chain.head(chain["entries"]) ->
        Mix.raise("ash_acceptance.chain: existing head does not match the entries")

      get_in(statement, ["predicate", "certification", "candidate"]) !=
          manifest["candidate_sha256"] ->
        Mix.raise("ash_acceptance.chain: statement and packet name different candidates")

      true ->
        validate_candidate!(packet_path, manifest["candidate_sha256"])

        packet_digests =
          manifest
          |> Map.take(["html_sha256", "pdf_sha256"])
          |> Map.put("manifest_sha256", packet["manifest_sha256"])

        packet_files = packet_files!(packet_path, manifest)

        case Chain.verify_packet(%{"packet" => packet_digests}, packet_files) do
          :ok ->
            case Chain.append(chain["entries"], statement, packet: packet_digests) do
              {:ok, entries, entry} ->
                envelope = %{"format" => 1, "head" => Chain.head(entries), "entries" => entries}
                File.mkdir_p!(Path.dirname(path))
                File.write!(path, Json.encode!(envelope))
                Mix.shell().info("ash_acceptance.chain: appended #{entry["entry_hash"]}")

              {:error, reason} ->
                Mix.raise("ash_acceptance.chain: #{reason}")
            end

          {:error, reason} ->
            Mix.raise("ash_acceptance.chain: #{reason}")
        end
    end
  end

  defp packet_files!(packet_path, manifest) do
    dir = Path.dirname(packet_path)

    %{
      "html" => read_packet_bytes!(Path.join(dir, "packet.html")),
      "pdf" => read_packet_bytes!(Path.join(dir, "packet.pdf")),
      "manifest" => manifest
    }
  end

  defp validate_candidate!(packet_path, expected_digest) do
    candidate = read_json!(Path.join(Path.dirname(packet_path), "candidate.json"), "candidate")

    case Candidate.verify(candidate) do
      :ok ->
        if candidate["digest"] == expected_digest,
          do: :ok,
          else:
            Mix.raise("ash_acceptance.chain: candidate.json digest differs from packet manifest")

      {:error, reason} ->
        Mix.raise("ash_acceptance.chain: candidate.json does not verify: #{reason}")
    end
  end

  defp read_packet_bytes!(path) do
    case File.read(path) do
      {:ok, bytes} ->
        bytes

      {:error, reason} ->
        Mix.raise(
          "ash_acceptance.chain: cannot read packet artifact #{path}: #{:file.format_error(reason)}"
        )
    end
  end

  defp read_envelope!(path) do
    envelope = read_json!(path, "chain")

    unless envelope["format"] == 1 and is_list(envelope["entries"]) do
      Mix.raise("ash_acceptance.chain: #{path} is not a format-1 chain envelope")
    end

    case Chain.verify(envelope["entries"]) do
      :ok -> envelope
      {:error, reason} -> Mix.raise("ash_acceptance.chain: #{path}: #{reason}")
    end
  end

  defp read_json!(path, label) do
    case File.read(path) do
      {:ok, bytes} ->
        case Jason.decode(bytes) do
          {:ok, map} when is_map(map) ->
            map

          {:ok, _other} ->
            Mix.raise("ash_acceptance.chain: #{label} must be a JSON object")

          {:error, error} ->
            Mix.raise(
              "ash_acceptance.chain: #{label} is invalid JSON: #{Exception.message(error)}"
            )
        end

      {:error, reason} ->
        Mix.raise(
          "ash_acceptance.chain: cannot read #{label} #{path}: #{:file.format_error(reason)}"
        )
    end
  end

  defp usage do
    Mix.raise(
      "usage: mix ash_acceptance.chain --verify PATH [--packet packet.json] | --append PATH --statement FILE --packet packet.json"
    )
  end
end
