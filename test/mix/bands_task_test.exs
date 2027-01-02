defmodule Mix.Tasks.AshAcceptanceBandsTest do
  @moduledoc "The bands task: writes the certified band table file, and refuses with why."

  # The task prints through the process-wide Mix shell.
  use ExUnit.Case, async: false

  setup do
    root =
      Path.join(
        System.tmp_dir!(),
        "ash_acceptance_bands_task_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(root)
    Mix.shell(Mix.Shell.Process)

    on_exit(fn ->
      Mix.shell(Mix.Shell.IO)
      File.rm_rf!(root)
    end)

    %{root: root, out: Path.join([root, "ceremony", "bands.json"])}
  end

  defp bands(args), do: Mix.Task.rerun("ash_acceptance.bands", args)

  defp args(out, extra \\ []),
    do:
      [
        "--version",
        "bt-1",
        "--by",
        "Hari (hsubramaniam)",
        "--family",
        "anthropic/claude-haiku-5.5",
        "--min-confidence",
        "0.5",
        "--out",
        out
      ] ++ extra

  test "writes the table, and certify's reader reads it back", %{out: out} do
    bands(args(out, ["--at", "2026-12-18T10:00:00Z"]))

    assert_received {:mix_shell, :info, [message]}

    assert message =~
             "band table bt-1 (family anthropic/claude-haiku-5.5, " <>
               "minimum confidence 0.5) certified by Hari"

    assert Jason.decode!(File.read!(out)) == %{
             "version" => "bt-1",
             "certified_by" => "Hari (hsubramaniam)",
             "certified_at" => "2026-12-18T10:00:00Z",
             "family" => "anthropic/claude-haiku-5.5",
             "min_confidence" => 0.5
           }

    assert {:ok, table} = AshAcceptance.Bands.load(out)
    assert AshAcceptance.Bands.certified?(table)
  end

  test "--instrument is written and named", %{out: out} do
    bands(args(out, ["--instrument", "chat-completions"]))
    assert_received {:mix_shell, :info, [message]}
    assert message =~ "(family anthropic/claude-haiku-5.5, instrument chat-completions, minimum"
    assert {:ok, %{instrument: "chat-completions"}} = AshAcceptance.Bands.load(out)
  end

  test "replaces the file: one file holds one table", %{out: out} do
    bands(args(out, ["--at", "2026-12-18T10:00:00Z"]))

    bands([
      "--version",
      "bt-2",
      "--by",
      "QA",
      "--family",
      "f",
      "--min-confidence",
      "1",
      "--out",
      out
    ])

    assert Jason.decode!(File.read!(out)) ==
             %{
               "version" => "bt-2",
               "certified_by" => "QA",
               "family" => "f",
               "min_confidence" => 1.0
             }
  end

  test "a blank field or a bad or future --at refuses, and nothing is written", %{out: out} do
    future = DateTime.utc_now() |> DateTime.add(3600) |> DateTime.to_iso8601()

    for {extra, why} <- [
          {["--by", " "], "must name who certified it"},
          {["--version", ""], "must name its version"},
          {["--family", ""], "must name the model family"},
          {["--min-confidence", "0"], "greater than 0 and at most 1"},
          {["--min-confidence", "1.5"], "greater than 0 and at most 1"},
          {["--at", "today"], "does not read as an ISO8601"},
          {["--at", future], "is later than now"}
        ] do
      # The later switch wins, so each case overrides one valid field.
      error = assert_raise Mix.Error, fn -> bands(args(out) ++ extra) end
      assert Exception.message(error) =~ why
      refute File.exists?(out)
    end
  end

  test "a missing switch or a leftover argument is a usage error", %{out: out} do
    assert_raise Mix.Error, ~r/usage: mix ash_acceptance.bands/, fn ->
      bands(["--version", "bt-1", "--by", "qa", "--out", out])
    end

    assert_raise Mix.Error, ~r/usage: mix ash_acceptance.bands/, fn ->
      bands(args(out) ++ ["extra"])
    end

    # The minimum confidence has no default: the person certifying states it.
    assert_raise Mix.Error, ~r/usage: mix ash_acceptance.bands/, fn ->
      bands(["--version", "bt-1", "--by", "qa", "--family", "f", "--out", out])
    end

    assert_raise Mix.Error, ~r/usage: mix ash_acceptance.bands/, fn ->
      bands(args(out) ++ ["--min-confidence", "high"])
    end

    refute File.exists?(out)
  end

  test "a refusal leaves an existing table as it was", %{out: out} do
    bands(args(out))
    before = File.read!(out)
    assert_raise Mix.Error, fn -> bands(args(out) ++ ["--at", "nope"]) end
    assert File.read!(out) == before
  end

  test "an --out that cannot be written refuses, and leaves no temporary file", %{root: root} do
    target = Path.join(root, "target")
    File.mkdir_p!(Path.join(target, "occupied"))

    error = assert_raise Mix.Error, fn -> bands(args(target)) end
    assert Exception.message(error) =~ "cannot write #{target}"
    assert File.ls!(root) == ["target"]
  end
end
