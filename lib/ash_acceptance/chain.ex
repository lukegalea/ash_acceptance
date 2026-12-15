defmodule AshAcceptance.Chain do
  @moduledoc """
  Append-only hash links for certification statements and their review packet.

  An entry contains the source tree, candidate/signing/statement digests,
  optional packet digests, the prior entry hash and a sequence. Its `entry_hash`
  is SHA-256 over RFC 8785 canonical JSON without that field. `verify/1`
  detects changed, missing, reordered or spliced entries; it does not provide a
  trusted timestamp or a signature. `verify_statement/2` checks content links,
  not the host's approver records or a GitHub signature. Before appending,
  hosts must verify the statement against the persisted certification with
  `AshAcceptance.Certification.verify_statement/3` and independently verify the
  workflow artifact attestation. They must anchor the chain head in protected
  Git history or an independently verifiable artifact attestation.

  The statement is the in-toto Statement written by `AshAcceptance.Certification`.
  The packet map may contain `html_sha256`, `pdf_sha256` and `manifest_sha256`.
  No rendered document, personal information or secret is copied into the chain.
  """

  alias AshAcceptance.{Certification, Evidence}

  @format 1
  @sha ~r/\A[0-9a-f]{64}\z/
  @entry_keys ~w(format sequence previous tree candidate_sha256 signing_sha256 statement_sha256 verified_at packet entry_hash)

  @type entry :: %{String.t() => term()}

  @doc "The hash-chain entry format."
  @spec format() :: pos_integer()
  def format, do: @format

  @doc "The last entry hash, or nil for an empty chain."
  @spec head([entry()]) :: String.t() | nil
  def head([]), do: nil
  def head(entries), do: List.last(entries)["entry_hash"]

  @doc "Builds the next entry from a content-linked statement and packet digests."
  @spec append([entry()], map(), keyword()) :: {:ok, [entry()], entry()} | {:error, String.t()}
  def append(entries, statement, opts \\ []) when is_list(entries) do
    with :ok <- verify(entries),
         {:ok, body} <-
           body(statement, Keyword.get(opts, :packet, %{}), length(entries) + 1, head(entries)),
         entry <- Map.put(body, "entry_hash", digest(body)) do
      {:ok, entries ++ [entry], entry}
    end
  end

  @doc "Builds one entry when a caller is preparing an empty chain."
  @spec first(map(), keyword()) :: {:ok, entry()} | {:error, String.t()}
  def first(statement, opts \\ []) do
    with {:ok, body} <- body(statement, Keyword.get(opts, :packet, %{}), 1, nil) do
      {:ok, Map.put(body, "entry_hash", digest(body))}
    end
  end

  @doc "Verifies sequence, previous-hash links and every entry's own digest."
  @spec verify([entry()]) :: :ok | {:error, String.t()}
  def verify(entries) when is_list(entries) do
    Enum.reduce_while(Enum.with_index(entries, 1), {:ok, nil}, fn {entry, sequence},
                                                                  {:ok, previous} ->
      expected_previous = previous

      cond do
        not is_map(entry) ->
          {:halt, {:error, "chain entry #{sequence} is not an object"}}

        not valid_entry_shape?(entry) ->
          {:halt, {:error, "chain entry #{sequence} has an invalid shape or digest"}}

        entry["format"] != @format or entry["sequence"] != sequence ->
          {:halt, {:error, "chain entry #{sequence} has an unexpected format or sequence"}}

        entry["previous"] != expected_previous ->
          {:halt, {:error, "chain entry #{sequence} does not link to the previous entry"}}

        digest(Map.delete(entry, "entry_hash")) != entry["entry_hash"] ->
          {:halt, {:error, "chain entry #{sequence} does not hash to entry_hash"}}

        true ->
          {:cont, {:ok, entry["entry_hash"]}}
      end
    end)
    |> case do
      {:ok, _head} -> :ok
      error -> error
    end
  end

  def verify(_entries), do: {:error, "chain must be a list"}

  defp valid_entry_shape?(entry) do
    tree = entry["tree"]
    previous = entry["previous"]

    Enum.sort(Map.keys(entry)) == Enum.sort(@entry_keys) and
      is_integer(entry["sequence"]) and entry["sequence"] > 0 and
      valid_digest?(entry["entry_hash"]) and
      (is_nil(previous) or valid_digest?(previous)) and
      valid_digest?(entry["candidate_sha256"]) and
      valid_digest?(entry["signing_sha256"]) and
      valid_digest?(entry["statement_sha256"]) and
      is_binary(entry["verified_at"]) and
      is_map(tree) and Enum.sort(Map.keys(tree)) == ["commit", "id"] and
      valid_tree_sha?(tree["commit"]) and valid_tree_sha?(tree["id"]) and
      match?({:ok, _}, packet(entry["packet"]))
  end

  @doc "Verifies that an entry names this exact statement and its tree/candidate."
  @spec verify_statement(entry(), map()) :: :ok | {:error, String.t()}
  def verify_statement(entry, statement) when is_map(entry) and is_map(statement) do
    certification = get_in(statement, ["predicate", "certification"]) || %{}
    subject = List.first(statement["subject"] || []) || %{}
    tree = subject["digest"] || %{}

    with :ok <- statement_shape(statement, certification, tree) do
      cond do
        entry["statement_sha256"] != Certification.statement_digest(statement) ->
          {:error, "chain entry does not name this statement digest"}

        entry["candidate_sha256"] != certification["candidate"] ->
          {:error, "chain entry does not name this candidate digest"}

        entry["tree"] != %{"commit" => tree["gitCommit"], "id" => tree["gitTree"]} ->
          {:error, "chain entry does not name this statement's tree"}

        true ->
          :ok
      end
    end
  end

  def verify_statement(_entry, _statement), do: {:error, "entry and statement must be objects"}

  @doc "Verifies packet HTML/PDF bytes, candidate and manifest data against an entry's digests."
  @spec verify_packet(entry(), map()) :: :ok | {:error, String.t()}
  def verify_packet(entry, packet) when is_map(entry) and is_map(packet) do
    recorded = if is_map(entry["packet"]), do: entry["packet"], else: %{}
    required = ~w(html_sha256 pdf_sha256 manifest_sha256)

    missing =
      for key <- required,
          not valid_digest?(recorded[key]),
          do: "chain entry is missing packet #{key}"

    mismatched =
      for key <- required,
          expected = recorded[key],
          valid_digest?(expected),
          packet_digest(key, packet) != expected,
          do: "packet #{key} does not match the chain entry"

    manifest_mismatches =
      for {file_key, digest_key} <- [{"html", "html_sha256"}, {"pdf", "pdf_sha256"}],
          expected = get_in(packet, ["manifest", digest_key]),
          not valid_digest?(expected) or expected != packet_bytes_digest(packet[file_key]),
          do: "packet manifest #{digest_key} does not match packet #{file_key}"

    candidate_mismatch =
      get_in(packet, ["manifest", "candidate_sha256"]) != entry["candidate_sha256"]

    candidate_problems =
      if candidate_mismatch,
        do: ["packet candidate digest does not match the chain entry"],
        else: []

    problems = missing ++ mismatched ++ manifest_mismatches ++ candidate_problems

    case problems do
      [] -> :ok
      problems -> {:error, Enum.join(problems, "; ")}
    end
  end

  def verify_packet(_entry, _packet), do: {:error, "entry and packet must be objects"}

  defp packet_digest("html_sha256", packet), do: packet_bytes_digest(packet["html"])
  defp packet_digest("pdf_sha256", packet), do: packet_bytes_digest(packet["pdf"])

  defp packet_digest("manifest_sha256", %{"manifest" => manifest}) when is_map(manifest),
    do: digest(manifest)

  defp packet_digest(_key, _packet), do: nil

  defp packet_bytes_digest(bytes) when is_binary(bytes), do: Evidence.Atom.sha256(bytes)
  defp packet_bytes_digest(_bytes), do: nil

  @doc "The SHA-256 of canonical JSON for an entry body (excluding `entry_hash`)."
  @spec digest(map()) :: String.t()
  def digest(body) when is_map(body) do
    body
    |> AshJourneys.Ir.canonical_json()
    |> Evidence.Atom.sha256()
  end

  defp body(statement, packet, sequence, previous) do
    certification = get_in(statement, ["predicate", "certification"])
    subject = List.first(statement["subject"] || [])
    tree = subject && subject["digest"]

    with :ok <- statement_shape(statement, certification, tree),
         {:ok, packet} <- packet(packet) do
      {:ok,
       %{
         "format" => @format,
         "sequence" => sequence,
         "previous" => previous,
         "tree" => %{"commit" => tree["gitCommit"], "id" => tree["gitTree"]},
         "candidate_sha256" => certification["candidate"],
         "signing_sha256" => certification["signingDigest"],
         "statement_sha256" => Certification.statement_digest(statement),
         "verified_at" => get_in(statement, ["predicate", "timeVerified"]),
         "packet" => packet
       }}
    end
  end

  defp statement_shape(statement, certification, tree) do
    approvers = if is_map(certification), do: certification["approvers"], else: nil

    approver_ids =
      if is_list(approvers),
        do: Enum.map(approvers, fn approver -> if is_map(approver), do: approver["id"] end),
        else: []

    author = if is_map(certification), do: certification["author"], else: nil

    cond do
      statement["_type"] != Certification.statement_type() ->
        {:error, "expected an in-toto Statement v1"}

      get_in(statement, ["predicate", "verificationResult"]) != "PASSED" ->
        {:error, "statement is not a passed certification"}

      not is_map(certification) ->
        {:error, "statement has no certification predicate"}

      not valid_digest?(certification["candidate"]) ->
        {:error, "statement has no valid candidate digest"}

      not valid_digest?(certification["signingDigest"]) ->
        {:error, "statement has no valid signing digest"}

      length(Enum.uniq(approver_ids)) < 2 or nil in approver_ids ->
        {:error, "statement must record two distinct approvers"}

      author in approver_ids ->
        {:error, "the statement author cannot be an approver"}

      not is_map(tree) or not valid_tree_sha?(tree["gitCommit"]) or
          not valid_tree_sha?(tree["gitTree"]) ->
        {:error, "statement has no valid git commit/tree digests"}

      not is_binary(get_in(statement, ["predicate", "timeVerified"])) ->
        {:error, "statement has no verification time"}

      true ->
        :ok
    end
  end

  defp packet(packet) when is_map(packet) do
    allowed = ~w(html_sha256 pdf_sha256 manifest_sha256)

    problems =
      for {key, value} <- packet,
          key not in allowed or not valid_digest?(value),
          do:
            "packet digest #{inspect(key)} must be one of #{Enum.join(allowed, ", ")} and a SHA-256"

    if problems == [], do: {:ok, packet}, else: {:error, Enum.join(problems, "; ")}
  end

  defp packet(_packet), do: {:error, "packet digests must be an object"}

  defp valid_digest?(value), do: is_binary(value) and Regex.match?(@sha, value)

  defp valid_tree_sha?(value),
    do: is_binary(value) and Regex.match?(~r/\A[0-9a-f]{40,64}\z/, value)
end
