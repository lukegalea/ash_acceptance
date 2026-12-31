defmodule AshAcceptance.ExUnitFormatter do
  @moduledoc """
  ExUnit formatter that writes a content-addressed input for `AshAcceptance.Checks`.

  Add it beside `ExUnit.CLIFormatter` only in the verification jobs that write
  `ASH_ACCEPTANCE_CHECKS_OUT`; set `ASH_ACCEPTANCE_SUITE` to the declared suite.
  The output contains test file/name, `ac` tags, suite and status only—never
  assertion output, process state or environment values.

      ExUnit.configure(formatters: [ExUnit.CLIFormatter, AshAcceptance.ExUnitFormatter])
  """

  use GenServer

  # ExUnit formatters are plain GenServers in current Elixir: `ExUnit.Formatter`
  # is no longer a behaviour to declare, so only GenServer's callbacks are
  # implemented here.
  @doc false
  @impl true
  def init(_opts) do
    {:ok,
     %{
       out: System.get_env("ASH_ACCEPTANCE_CHECKS_OUT"),
       suite: System.get_env("ASH_ACCEPTANCE_SUITE"),
       checks: []
     }}
  end

  @impl true
  def handle_cast({:test_finished, %ExUnit.Test{} = test}, state) do
    {:noreply, update_in(state.checks, &[test_result(test, state.suite) | &1])}
  end

  def handle_cast({:suite_finished, _times}, %{out: out} = state) when is_binary(out) do
    envelope = %{
      "format" => AshAcceptance.Checks.format(),
      "checks" => Enum.sort_by(state.checks, &{&1["file"] || "", &1["name"] || ""})
    }

    File.mkdir_p!(Path.dirname(out))
    File.write!(out, AshAcceptance.Json.encode!(envelope))
    {:noreply, state}
  end

  def handle_cast(_event, state), do: {:noreply, state}

  @doc false
  @spec test_result(ExUnit.Test.t(), String.t() | nil) :: map()
  def test_result(%ExUnit.Test{} = test, suite \\ nil) do
    tags = Map.get(test, :tags, %{})
    ac = Map.get(tags, :ac) || Map.get(tags, "ac")
    file = Map.get(tags, :file) || Map.get(tags, "file")
    name = test.name |> to_string() |> String.replace_prefix("test ", "")

    %{
      "file" => relative(file),
      "name" => name,
      "suite" => suite,
      "status" => status(test.state)
    }
    |> then(fn result ->
      if is_nil(ac), do: result, else: Map.put(result, "tags", %{"ac" => ac})
    end)
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp relative(file) when is_binary(file),
    do: file |> Path.relative_to(File.cwd!()) |> String.replace("\\", "/")

  defp relative(_file), do: nil

  # ExUnit gives a test that passed the state `nil`.
  defp status(nil), do: "passed"
  defp status({:failed, _}), do: "failed"
  defp status({:passed, _}), do: "passed"
  defp status(:passed), do: "passed"
  defp status({:skipped, _}), do: "skipped"
  defp status({:excluded, _}), do: "skipped"
  defp status(_other), do: "skipped"
end
