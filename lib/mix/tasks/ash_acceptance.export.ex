defmodule Mix.Tasks.AshAcceptance.Export do
  @shortdoc "Generates, or checks, the .sdlc/acceptance YAML from the criteria"
  @moduledoc """
  `mix ash_acceptance.export --sdlc [--check] [--dir DIR]`

  Writes one `<ITEM>.yaml` per item into `DIR` (default `.sdlc/acceptance`), from
  the declared criteria (`AshAcceptance.Export`). With `--check` it writes nothing
  and exits non-zero when any file is missing or differs from what it would
  write. Files for items no spec declares are left alone.
  """

  use Mix.Task

  @impl true
  def run(args) do
    opts =
      case OptionParser.parse(args, strict: [sdlc: :boolean, check: :boolean, dir: :string]) do
        {opts, [], []} -> if opts[:sdlc], do: opts, else: usage()
        _ -> usage()
      end

    dir = opts[:dir] || ".sdlc/acceptance"
    files = AshAcceptance.Export.files(Mix.AshAcceptance.declared!())

    if opts[:check] do
      drifted =
        for {name, bytes} <- Enum.sort(files),
            path = Path.join(dir, name),
            File.read(path) != {:ok, bytes},
            do: path

      if drifted == [],
        do: Mix.shell().info("ash_acceptance.export: #{map_size(files)} file(s) up to date"),
        else:
          Mix.raise(
            "ash_acceptance.export: out of date: #{Enum.join(drifted, ", ")}; run mix ash_acceptance.export --sdlc"
          )
    else
      File.mkdir_p!(dir)
      for {name, bytes} <- files, do: File.write!(Path.join(dir, name), bytes)
      Mix.shell().info("ash_acceptance.export: wrote #{map_size(files)} file(s) to #{dir}")
    end
  end

  defp usage, do: Mix.raise("usage: mix ash_acceptance.export --sdlc [--check] [--dir DIR]")
end
