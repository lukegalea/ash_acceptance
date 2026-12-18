defmodule AshAcceptance.Json do
  @moduledoc false
  # The JSON this package writes: sorted keys, two-space indentation, a final
  # newline, so a committed file's diff shows only what changed.

  @doc "Pretty JSON with sorted keys and a final newline."
  @spec encode!(term()) :: String.t()
  def encode!(data), do: data |> ordered() |> Jason.encode!(pretty: true) |> Kernel.<>("\n")

  @doc """
  Decodes `bytes`, refusing an object that names the same key twice at any
  level: Jason keeps the first of a duplicated key, so a person reading the
  file would see a value the reader ignores. `{:error, {:duplicate_key, key}}`
  names the key; a decode error is Jason's.
  """
  @spec decode_unique(binary()) ::
          {:ok, term()} | {:error, {:duplicate_key, String.t()}} | {:error, Jason.DecodeError.t()}
  def decode_unique(bytes) do
    with {:ok, ordered} <- Jason.decode(bytes, objects: :ordered_objects),
         :ok <- no_duplicate_keys(ordered) do
      Jason.decode(bytes)
    end
  end

  defp no_duplicate_keys(%Jason.OrderedObject{values: pairs}) do
    pairs
    |> Enum.frequencies_by(fn {key, _} -> key end)
    |> Enum.find(fn {_key, count} -> count > 1 end)
    |> case do
      nil -> Enum.find_value(pairs, :ok, fn {_key, value} -> nested(value) end)
      {key, _count} -> {:error, {:duplicate_key, key}}
    end
  end

  defp no_duplicate_keys(list) when is_list(list),
    do: Enum.find_value(list, :ok, &nested/1)

  defp no_duplicate_keys(_other), do: :ok

  defp nested(value) do
    case no_duplicate_keys(value) do
      :ok -> nil
      error -> error
    end
  end

  defp ordered(map) when is_map(map) and not is_struct(map) do
    map
    |> Enum.sort_by(fn {key, _} -> key end)
    |> Enum.map(fn {key, value} -> {key, ordered(value)} end)
    |> Jason.OrderedObject.new()
  end

  defp ordered(list) when is_list(list), do: Enum.map(list, &ordered/1)
  defp ordered(value), do: value
end
