defmodule AshAcceptance.Evidence.Run do
  @moduledoc """
  One recorded run, as the compiler takes it: the run's manifest
  (`AshJourneys.Manifest`), its reference (the SHA-256 of the manifest's bytes,
  as `AshJourneys.RunStore` keys it), and where its figures are, for stage 4.

      AshAcceptance.Evidence.Run.from_dir("tmp/journeys/runs/ci-1/revoke/fr")
      AshAcceptance.Evidence.Run.new(manifest, ref: sha, figures: fn file -> ... end)

  A run is read, never trusted: whether it is evidence at all is
  `AshJourneys.RunEvidence.classify/1`'s answer, and only its
  `AshJourneys.RunEvidence.evidence_steps/1` are atomised.
  """

  alias AshJourneys.Manifest

  @enforce_keys [:manifest, :ref]
  defstruct [:manifest, :ref, :figures]

  @typedoc "Reads a figure's bytes by its file name in the run."
  @type figures :: (String.t() -> {:ok, binary()} | {:error, term()}) | nil

  @type t :: %__MODULE__{manifest: Manifest.t(), ref: String.t(), figures: figures()}

  @doc """
  A run of `manifest`. `ref` is the SHA-256 of the manifest's bytes (required:
  it is the run's evidence digest in the candidate); `figures` reads a figure's
  bytes by file name, or is `nil` when the run's figures are not at hand (stage
  4 then refuses to judge a figure it cannot show).
  """
  @spec new(Manifest.t(), keyword()) :: t()
  def new(%Manifest{} = manifest, opts) do
    ref = Keyword.fetch!(opts, :ref)
    %__MODULE__{manifest: manifest, ref: ref, figures: opts[:figures]}
  end

  @doc """
  The run whose `manifest.json` and figures are in `dir`. The manifest is read
  with `AshJourneys.Manifest.decode/1`, so one that does not read is refused
  with its problems.
  """
  @spec from_dir(Path.t()) :: {:ok, t()} | {:error, term()}
  def from_dir(dir) do
    path = Path.join(dir, Manifest.file_name())

    with {:ok, bytes} <- File.read(path),
         {:ok, manifest} <- Manifest.decode(bytes) do
      {:ok,
       %__MODULE__{
         manifest: manifest,
         ref: AshAcceptance.Evidence.Atom.sha256(bytes),
         figures: fn file -> read_figure(dir, file) end
       }}
    end
  end

  # A figure's file name is a plain name beside the manifest, never a path.
  defp read_figure(dir, file) do
    if Path.basename(file) == file and file not in [".", ".."],
      do: File.read(Path.join(dir, file)),
      else: {:error, :not_a_file_name}
  end

  @doc "The run's key (`AshJourneys.RunEvidence.key/1`) as JSON data."
  @spec key(t()) :: map()
  def key(%__MODULE__{manifest: m}) do
    %{
      "run_id" => m.run_id,
      "journey" => m.journey,
      "locale" => m.locale,
      "attempt" => m.retries + 1
    }
  end
end
