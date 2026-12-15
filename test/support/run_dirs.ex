defmodule AshAcceptance.Test.RunDirs do
  @moduledoc """
  Fixture: recorded runs written as directories a certifying run reads, each
  with its `manifest.json` (`AshJourneys.Manifest.write!/2`) and its figure
  files.
  """

  alias AshAcceptance.Evidence.Run
  alias AshJourneys.Manifest

  @doc """
  Writes `run`'s manifest into `root` (under
  `<run id>/<journey>/<locale>/`), with `files` beside it, and returns the
  run's directory.
  """
  @spec write(Path.t(), Run.t(), %{String.t() => binary()}) :: Path.t()
  def write(root, %Run{manifest: manifest} = _run, files \\ %{}) do
    dir = Path.join([root, manifest.run_id, manifest.journey, manifest.locale])
    Manifest.write!(manifest, dir)

    Enum.each(files, fn {name, bytes} -> File.write!(Path.join(dir, name), bytes) end)

    dir
  end
end
