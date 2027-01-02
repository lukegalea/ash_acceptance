defmodule Mix.Tasks.AshAcceptance.Bands do
  @shortdoc "Writes a certified band table file"
  @moduledoc """
  `mix ash_acceptance.bands --version V --by NAME --family F [--instrument I] --min-confidence P [--at ISO8601] --out FILE`

  Writes into `--out` the band table a person certifies
  (`AshAcceptance.Bands`): its `version`, who certified it (`--by`, recorded
  as `certified_by`), the model family its certification measured
  (`--family`), the least verdict confidence it admits at
  (`--min-confidence`, recorded as `min_confidence`), and optionally when (`--at`, recorded as `certified_at`) —
  the file `mix ash_acceptance.certify --bands PATH` reads. Under a certified
  table, a judged result the table admits is a fact; without one, every
  judged result is `review`.

  `--out` is replaced, not merged: a file holds one table. It is written
  atomically, so a reader never sees half a file.

  `--by` is free text: the package checks only that it is one line of
  written text. Who may certify a table is decided by the flow that calls
  this task (a host's review, or its GitHub signing flow), not here.
  `--family` must be the model id the judge's decider and verdicter report
  (their identity `"model"`): `certify --bands` refuses a table certified for
  another family. `--instrument` is the `"instrument"` those identities name;
  leave it out when they name none. A table covers only the instrument it was
  certified with.

  `--min-confidence` has no default and the package suggests none: it is the
  number the certification measured, greater than 0 and at most 1. A verdict
  below it, or with no confidence, goes to a person.

  A blank `--version`, `--by` or `--family`, a version or family with a
  space, a value with a control character, a minimum out of range, and a `--at` that is not ISO8601
  or is later than now, each refuse with why, and nothing is written. The
  table is checked with the reader's own rules (`AshAcceptance.Bands.from_json/2`),
  so a file this task writes is one `certify --bands` reads.
  """

  use Mix.Task

  alias AshAcceptance.{Bands, Json}

  @switches [
    version: :string,
    by: :string,
    family: :string,
    instrument: :string,
    min_confidence: :float,
    at: :string,
    out: :string
  ]

  @impl true
  def run(args) do
    case OptionParser.parse(args, strict: @switches) do
      {opts, [], []} ->
        if Enum.all?(
             [:version, :by, :family, :min_confidence, :out],
             &Keyword.has_key?(opts, &1)
           ),
           do: write(opts),
           else: usage()

      _ ->
        usage()
    end
  end

  defp usage,
    do:
      Mix.raise(
        "usage: mix ash_acceptance.bands --version V --by NAME --family F [--instrument I] " <>
          "--min-confidence P [--at ISO8601] --out FILE"
      )

  defp write(opts) do
    json =
      %{
        "version" => opts[:version],
        "certified_by" => opts[:by],
        "family" => opts[:family],
        "instrument" => opts[:instrument],
        "min_confidence" => opts[:min_confidence],
        "certified_at" => opts[:at]
      }
      |> Map.reject(fn {_k, v} -> is_nil(v) end)

    case Bands.from_json(json) do
      {:ok, table} ->
        out = opts[:out]
        write!(out, Json.encode!(Bands.to_json(table)))

        Mix.shell().info(
          "ash_acceptance.bands: band table #{table.version} (family #{table.family}, " <>
            if(table.instrument, do: "instrument #{table.instrument}, ", else: "") <>
            "minimum confidence #{table.min_confidence}) " <>
            "certified by #{table.certified_by}" <>
            if(table.certified_at, do: " at #{table.certified_at}", else: "") <>
            " into #{out}"
        )

      {:error, reason} ->
        Mix.raise("ash_acceptance.bands: " <> reason)
    end
  end

  # Atomically: a temporary file beside `out`, renamed over it. A failure
  # removes the temporary file and refuses with why.
  defp write!(out, bytes) do
    dir = Path.dirname(out)
    tmp = Path.join(dir, "." <> Path.basename(out) <> ".tmp#{System.unique_integer([:positive])}")

    with :ok <- File.mkdir_p(dir),
         :ok <- File.write(tmp, bytes),
         :ok <- File.rename(tmp, out) do
      :ok
    else
      {:error, reason} ->
        File.rm(tmp)
        Mix.raise("ash_acceptance.bands: cannot write #{out}: #{:file.format_error(reason)}")
    end
  end
end
