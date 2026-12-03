defmodule AshAcceptance.Json do
  @moduledoc false
  # The JSON this package writes: sorted keys, two-space indentation, a final
  # newline, so a committed file's diff shows only what changed.

  @doc "Pretty JSON with sorted keys and a final newline."
  @spec encode!(term()) :: String.t()
  def encode!(data), do: data |> ordered() |> Jason.encode!(pretty: true) |> Kernel.<>("\n")

  defp ordered(map) when is_map(map) and not is_struct(map) do
    map
    |> Enum.sort_by(fn {key, _} -> key end)
    |> Enum.map(fn {key, value} -> {key, ordered(value)} end)
    |> Jason.OrderedObject.new()
  end

  defp ordered(list) when is_list(list), do: Enum.map(list, &ordered/1)
  defp ordered(value), do: value
end
