defmodule AshAcceptance.FileLedger do
  @moduledoc """
  The ledger a certifying run records every model decision and verdict in
  (`AshAcceptance.Ledger`), before the compile uses it: one JSON object per
  line, in a file beside the candidate, written with `O_SYNC`, so `record/2`
  answers `:ok` only once the line is on disk.

  A certifying run may hold no database (`AshAcceptance.Certify.compile/2`
  always records in this ledger), so the ledger travels with the candidate as
  a file: `ledger.jsonl` beside `candidate.json` in the run's output
  directory. A write that fails stops the compile
  (`AshAcceptance.Judge.Stop`, stage `:ledger`), and the stop shows the file system's
  code (`:enospc` for a full disk), never the path: a model answer that is not
  recorded is not used. A host that ingests the candidate reads the file back,
  checking every line against the candidate it stands behind.

  Options: `path` (required), the file to append to; its directory must
  exist.
  """

  @behaviour AshAcceptance.Ledger

  @doc "The file a certifying run's output directory keeps this ledger in."
  @spec file_name() :: String.t()
  def file_name, do: "ledger.jsonl"

  @impl true
  def configure(opts) do
    case opts[:path] do
      path when is_binary(path) and path != "" ->
        if File.dir?(Path.dirname(path)),
          do: {:ok, %{path: path}},
          else: {:error, {:invalid_config, "the ledger's directory does not exist: #{path}"}}

      _ ->
        {:error, {:not_configured, "the file ledger needs a path"}}
    end
  end

  @impl true
  def record(%{path: path}, entry) when is_map(entry) do
    line = [Jason.encode!(entry), ?\n]

    case File.open(path, [:append, :binary, :sync]) do
      {:ok, io} ->
        try do
          IO.binwrite(io, line)
        after
          File.close(io)
        end

      {:error, reason} ->
        {:error, reason}
    end
  rescue
    # How a failed write arrives: a full disk is found here, not when the file opens.
    e in ErlangError ->
      {:error, if(is_atom(e.original), do: e.original, else: Exception.message(e))}

    e ->
      {:error, Exception.message(e)}
  end
end
