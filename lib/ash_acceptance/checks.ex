defmodule AshAcceptance.Checks do
  @moduledoc """
  Recorded host-test results used by criteria with `check:`.

  A result may identify a criterion with its `id`, with the ExUnit `ac` tag,
  or by the exact `file::test name` reference in the criterion. Missing or
  skipped results are `insufficient`; a failure is `not_met`; only one or more
  passed matching checks with no failures is `met`.

  The input is a JSON object with `format: 1` and a `checks` list. Each entry
  records only `file`, `name`, `suite`, `status` and optional `tags`, so test
  output and secrets never enter the candidate. The candidate digest covers
  every result it uses.
  """

  @format 1
  @statuses ~w(passed failed skipped)

  @doc "The checks-file format version."
  @spec format() :: pos_integer()
  def format, do: @format

  @doc "Loads and validates a checks file written by `AshAcceptance.ExUnitFormatter`."
  @spec load(Path.t()) :: {:ok, map()} | {:error, String.t()}
  def load(path) do
    with {:ok, bytes} <- File.read(path),
         {:ok, json} <- Jason.decode(bytes),
         {:ok, normalized} <- normalize(json) do
      {:ok, normalized}
    else
      {:error, %Jason.DecodeError{} = error} ->
        {:error, "checks file is not valid JSON: #{Exception.message(error)}"}

      {:error, reason} when is_atom(reason) ->
        {:error, "checks file cannot be read: #{:file.format_error(reason)}"}

      {:error, message} when is_binary(message) ->
        {:error, message}
    end
  end

  @doc "As `load/1`, raising `ArgumentError` when the report cannot be read."
  @spec load!(Path.t()) :: map()
  def load!(path) do
    case load(path) do
      {:ok, checks} -> checks
      {:error, reason} -> raise ArgumentError, "checks file #{path}: #{reason}"
    end
  end

  @doc "Normalizes a checks envelope or list and refuses malformed entries."
  @spec normalize(map() | [map()] | nil) :: {:ok, map()} | {:error, String.t()}
  def normalize(nil), do: {:ok, %{"format" => @format, "checks" => []}}

  def normalize(checks) when is_list(checks),
    do: normalize(%{"format" => @format, "checks" => checks})

  def normalize(%{"format" => @format, "checks" => checks} = envelope) when is_list(checks) do
    unknown = Map.keys(envelope) -- ["format", "checks"]

    problems =
      if(unknown == [], do: [], else: ["checks envelope has unknown keys: #{inspect(unknown)}"]) ++
        (checks
         |> Enum.with_index()
         |> Enum.flat_map(fn {check, index} -> check_problems(check, index) end))

    if problems == [], do: {:ok, envelope}, else: {:error, Enum.join(problems, "; ")}
  end

  def normalize(%{"format" => version}),
    do: {:error, "checks format #{inspect(version)} is not supported (expected #{@format})"}

  def normalize(_other), do: {:error, "checks must be a format-#{@format} envelope or a list"}

  @doc "The verdict and matching recorded results for one check criterion IR."
  @spec verdict(map(), map() | [map()] | nil) :: map()
  def verdict(%{"id" => id, "check" => check}, checks) do
    case normalize(checks) do
      {:ok, normalized} -> verdict_for(id, check, normalized["checks"])
      {:error, reason} -> %{"verdict" => "insufficient", "reasons" => [reason], "checks" => []}
    end
  end

  defp verdict_for(id, criterion_check, checks) do
    matching = Enum.filter(checks, &matches?(&1, id, criterion_check))
    failed = Enum.filter(matching, &(&1["status"] == "failed"))
    unresolved = Enum.reject(matching, &(&1["status"] == "passed"))

    cond do
      failed != [] ->
        %{
          "verdict" => "not_met",
          "reasons" => Enum.map(failed, &"#{label(&1)} failed"),
          "checks" => matching
        }

      matching == [] ->
        %{
          "verdict" => "insufficient",
          "reasons" => ["no recorded result matches the declared host check"],
          "checks" => []
        }

      unresolved != [] ->
        %{
          "verdict" => "insufficient",
          "reasons" => Enum.map(unresolved, &"#{label(&1)} did not pass (#{&1["status"]})"),
          "checks" => matching
        }

      true ->
        %{
          "verdict" => "met",
          "reasons" => Enum.map(matching, &"#{label(&1)} passed"),
          "checks" => matching
        }
    end
  end

  defp matches?(result, id, criterion_check) do
    suite_matches?(result, criterion_check["suite"]) and
      (result_id?(result, id) or result_tag?(result, id) or
         result_test?(result, criterion_check["test"]))
  end

  defp suite_matches?(result, suite), do: result["suite"] in [nil, suite]

  defp result_id?(%{"id" => id}, id), do: true
  defp result_id?(_result, _id), do: false

  defp result_tag?(%{"tags" => tags}, id) when is_map(tags) do
    tags
    |> Map.get("ac")
    |> List.wrap()
    |> Enum.any?(&(to_string(&1) == id))
  end

  defp result_tag?(_result, _id), do: false

  defp result_test?(_result, nil), do: false

  defp result_test?(%{"file" => file, "name" => name}, reference) do
    case String.split(reference, "::", parts: 2) do
      [wanted_file, wanted_name] ->
        normalize_file(file) == normalize_file(wanted_file) and
          normalize_name(name) == normalize_name(wanted_name)

      _other ->
        false
    end
  end

  defp result_test?(_result, _reference), do: false

  defp normalize_file(file) when is_binary(file), do: String.replace(file, "\\", "/")
  defp normalize_file(_file), do: nil

  defp normalize_name(name) when is_binary(name), do: String.replace_prefix(name, "test ", "")
  defp normalize_name(_name), do: nil

  defp label(result) do
    [result["file"], result["name"]]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("::")
    |> case do
      "" -> result["id"] || "host check"
      value -> value
    end
  end

  defp check_problems(check, index) when is_map(check) do
    path = "checks[#{index}]"
    unknown = Map.keys(check) -- ~w(id file name suite status tags)

    [
      unknown != [] && "#{path} has unknown keys: #{inspect(unknown)}",
      not (is_binary(check["status"]) and check["status"] in @statuses) &&
        "#{path}.status must be one of #{Enum.join(@statuses, ", ")}",
      not optional_string?(check["id"]) && "#{path}.id must be text",
      not optional_string?(check["file"]) && "#{path}.file must be text",
      not optional_string?(check["name"]) && "#{path}.name must be text",
      not optional_string?(check["suite"]) && "#{path}.suite must be text",
      not tags_valid?(check["tags"]) &&
        "#{path}.tags must be an object containing only an optional text `ac` tag"
    ]
    |> Enum.filter(&is_binary/1)
  end

  defp check_problems(_check, index), do: ["checks[#{index}] must be an object"]

  defp tags_valid?(nil), do: true

  defp tags_valid?(tags) when is_map(tags) do
    Map.keys(tags) -- ["ac"] == [] and
      case tags["ac"] do
        nil -> true
        value when is_binary(value) -> true
        values when is_list(values) -> Enum.all?(values, &is_binary/1)
        _other -> false
      end
  end

  defp tags_valid?(_tags), do: false

  defp optional_string?(nil), do: true
  defp optional_string?(value), do: is_binary(value)
end
