defmodule AshAcceptance.FileLedgerTest do
  @moduledoc "The file ledger: configured by path, one JSON object per line, durable."

  use ExUnit.Case, async: true

  alias AshAcceptance.FileLedger

  setup do
    dir =
      Path.join(System.tmp_dir!(), "ash_acceptance_ledger_#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    path = Path.join(dir, "ledger.jsonl")

    on_exit(fn -> File.rm_rf!(dir) end)

    %{dir: dir, path: path}
  end

  test "configure takes a path whose directory exists, and refuses anything else", %{
    dir: dir,
    path: path
  } do
    assert {:ok, %{path: ^path}} = FileLedger.configure(path: path)
    assert {:error, {:not_configured, message}} = FileLedger.configure([])
    assert message =~ "needs a path"
    assert {:error, {:not_configured, _}} = FileLedger.configure(path: "")

    assert {:error, {:invalid_config, _}} =
             FileLedger.configure(path: Path.join(dir, "no/ledger.jsonl"))
  end

  test "record appends one JSON object per line, and the file holds only entries", %{path: path} do
    {:ok, conf} = FileLedger.configure(path: path)

    assert :ok =
             FileLedger.record(conf, %{
               "question_id" => "ash_acceptance:OFF-1/AC-3#no_english_visible",
               "answer_kind" => "decision",
               "value" => %{"answer" => "supports", "probabilities" => [0.9, 0.05, 0.05]},
               "atom_ids" => ["A1", "A2"],
               "tree" => %{
                 "commit" => String.duplicate("a", 40),
                 "id" => String.duplicate("b", 40)
               }
             })

    assert :ok = FileLedger.record(conf, %{"question_id" => "ash_acceptance:OFF-1/AC-1#cell"})

    entries =
      path
      |> File.read!()
      |> String.split("\n", trim: true)
      |> Enum.map(&Jason.decode!/1)

    assert [
             %{
               "question_id" => "ash_acceptance:OFF-1/AC-3#no_english_visible",
               "answer_kind" => "decision"
             },
             %{"question_id" => "ash_acceptance:OFF-1/AC-1#cell"}
           ] = entries

    assert String.ends_with?(File.read!(path), "}\n")
  end

  test "a record that cannot be written is an error, not a raise", %{dir: dir} do
    {:ok, conf} = FileLedger.configure(path: dir)
    assert {:error, reason} = FileLedger.record(conf, %{"question_id" => "x"})
    assert is_atom(reason)
  end

  test "a record that cannot be encoded is an error, not a raise", %{path: path} do
    {:ok, conf} = FileLedger.configure(path: path)
    assert {:error, message} = FileLedger.record(conf, %{"question_id" => {:tuple, :not_json}})
    assert is_binary(message)
    refute File.exists?(path)
  end
end
