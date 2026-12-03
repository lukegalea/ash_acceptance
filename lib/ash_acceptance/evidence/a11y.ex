defmodule AshAcceptance.Evidence.A11y do
  @moduledoc """
  Reading an accessibility snapshot (`AshJourneys.Manifest.Measurement` of kind
  `text`: Playwright's ARIA snapshot) as text: the strings a reader hears, the
  block of one table row, and whether a value is in a text.

  A value is **in** a text when it occurs bounded by non-letters and
  non-digits on both sides, so `"Actif"` is not in `"Inactif"`. Comparison is
  exact otherwise (case and accents count).
  """

  @doc """
  The strings of a snapshot a reader hears, each once, in order: every quoted
  accessible name (`button "Désactiver"`) and every inline text
  (`- text: Rechercher`, `- paragraph: ...`), trimmed. `/url:` values are not
  text.
  """
  @spec strings(String.t()) :: [String.t()]
  def strings(text) do
    text
    |> String.split("\n")
    |> Enum.flat_map(&line_strings/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp line_strings(line) do
    line = String.trim_leading(line)

    cond do
      String.starts_with?(line, "- /url:") ->
        []

      true ->
        quoted = for [_, name] <- Regex.scan(~r/"((?:[^"\\]|\\.)*)"/u, line), do: unescape(name)

        inline =
          case Regex.run(
                 ~r/^-\s+[\w-]+(?:\s+"(?:[^"\\]|\\.)*")?(?:\s+\[[^\]]*\])*:\s+(.+)$/u,
                 line
               ) do
            [_, rest] -> [rest]
            nil -> []
          end

        quoted ++ inline
    end
  end

  defp unescape(name), do: String.replace(name, ~r/\\(.)/u, "\\1")

  @doc """
  The blocks of the snapshot's table rows: each `- row "<name>":` line with
  the lines indented under it, as one text.
  """
  @spec rows(String.t()) :: [String.t()]
  def rows(text) do
    lines = String.split(text, "\n")

    lines
    |> Enum.with_index()
    |> Enum.filter(fn {line, _} -> Regex.match?(~r/^\s*- row(\s|:|$)/u, line) end)
    |> Enum.map(fn {line, index} ->
      depth = indent(line)

      under =
        lines
        |> Enum.drop(index + 1)
        |> Enum.take_while(&(String.trim(&1) == "" or indent(&1) > depth))

      Enum.join([line | under], "\n")
    end)
  end

  defp indent(line), do: byte_size(line) - byte_size(String.trim_leading(line))

  @doc "Whether `value` occurs in `text`, bounded by non-letters and non-digits."
  @spec contains?(String.t(), String.t()) :: boolean()
  def contains?(text, value) when is_binary(text) and is_binary(value) do
    value = String.trim(value)

    value != "" and
      Regex.match?(~r/(?<![\p{L}\p{N}])#{Regex.escape(value)}(?![\p{L}\p{N}])/u, text)
  end
end
