defmodule AshAcceptance.Evidence.Atom do
  @moduledoc """
  One addressed atom of a recorded run: the smallest piece of evidence the
  compiler reads, cites, retrieves and sends to a model.

  An atom is addressed by its **run** (run id, journey, locale, attempt), its
  **step** (the step's name, or `nil` for a run-level atom such as a catalog
  text) and its **key** within the step:

  | key | kind | what |
  |---|---|---|
  | `step` | `:step` | the step's record: name, persona, status, attempts |
  | `url` | `:url` | the page path the step ended on |
  | `a11y` | `:text` | the accessibility snapshot of the step's surface region |
  | `data_model.record.<id>` | `:record` | one record of the surface's data model |
  | `interaction.<node>` | `:interaction` | an interaction the step attempted |
  | `expectation.<node>` | `:expectation` | an expectation the step checked |
  | `audit.<n>` | `:audit` | an audit entry the step proved |
  | `request.<n>` | `:request` | a request the step sent to an app's API, as the runner captured it |
  | `await.<n>` | `:await` | an `await` of the step, as the run measured it |
  | `figure.<name>` | `:figure` | a figure, with its accessibility snapshot as its text |
  | `texts.<key>` | `:catalog` | a text the run showed, as resolved in its locale |

  An agent run's atoms (`AshAcceptance.AgentRun.Atoms`) are addressed the same
  way, with `journey` `"agent:<agent>"` and no step, and are of the kinds
  `:agent`, `:answer`, `:tool_call`, `:effect`, `:record`, `:check`, `:change`
  and `:state`.
  An evidence record's one atom (`AshAcceptance.EvidenceRecord.atom/1`) has
  `run` the record's id, `journey` `"evidence_record:<source>"`, the key
  `record` and the kind `:evidence_record`.

  A step of a journey walking more than one app is addressed with its `app` too
  (the journey IR's `"app"`: absent for the default app), so evidence is keyed
  by the app it was recorded in. The key is written only when present, so the
  atoms of a run on one app keep their digests.

  `id` is derived from the address alone (`"A"` and 12 hex digits of its
  SHA-256), so the same run yields the same ids on every compile, and a citation
  is a short, checkable string. `digest` is the SHA-256 of the atom's canonical
  JSON (address, kind, text, value): two atoms with the same digest hold the
  same evidence.

  ## Why not `AshEvidence.AddressedAtom`

  ash_evidence's atom is a Postgres resource, addressed by `seq` within a
  stored document version, with foreign keys to its parse run. The compiler is
  pure: it reads manifests a host fetched (`AshJourneys.RunStore`) and keeps
  everything in memory, so a check or a re-run never needs a database. The
  addressing is the same (a run's stored manifest is the document version; the
  key is the atom's place in it), so a host that keeps runs as ash_evidence
  document versions can store these atoms as addressed atoms under that version
  without changing an id.

  Only text travels to a model or an embedding service: `text`, and for a
  figure its image bytes, fetched from the run when stage 4 needs them. A
  manifest is never sent.
  """

  @enforce_keys [:id, :run, :journey, :locale, :key, :kind, :text]
  defstruct [
    :id,
    :run,
    :journey,
    :version,
    :locale,
    :attempt,
    :stack,
    :step,
    :app,
    :role,
    :surface,
    :key,
    :kind,
    :text,
    :value,
    :figure,
    :digest
  ]

  @typedoc "What an atom is of (see the moduledoc)."
  @type kind ::
          :step
          | :url
          | :text
          | :record
          | :interaction
          | :expectation
          | :audit
          | :request
          | :await
          | :acknowledgement
          | :figure
          | :catalog
          | :agent
          | :answer
          | :tool_call
          | :effect
          | :check
          | :change
          | :state
          | :evidence_record

  @type t :: %__MODULE__{
          id: String.t(),
          run: String.t(),
          journey: String.t(),
          version: pos_integer() | nil,
          locale: String.t(),
          attempt: pos_integer() | nil,
          stack: String.t() | nil,
          step: String.t() | nil,
          app: String.t() | nil,
          role: String.t() | nil,
          surface: String.t() | nil,
          key: String.t(),
          kind: kind(),
          text: String.t(),
          value: term(),
          figure: %{file: String.t(), file_sha256: String.t()} | nil,
          digest: String.t()
        }

  @doc """
  An atom at `address` (`run`, `journey`, `locale`, `attempt`, `step`, `key` and
  the step's `role`, `surface`, `version` and `stack`), of `kind`, with its
  `text` and structured `value`. Its id and digest are computed here.
  """
  @spec new(map(), kind(), String.t(), term(), keyword()) :: t()
  def new(address, kind, text, value, opts \\ []) do
    atom = %__MODULE__{
      id: id(address),
      run: address.run,
      journey: address.journey,
      version: address[:version],
      locale: address.locale,
      attempt: address[:attempt],
      stack: address[:stack],
      step: address[:step],
      app: address[:app],
      role: address[:role],
      surface: address[:surface],
      key: address.key,
      kind: kind,
      text: text,
      value: value,
      figure: opts[:figure]
    }

    %{atom | digest: digest(atom)}
  end

  @doc "The atom id of an address: `\"A\"` and the first 12 hex digits of its SHA-256."
  @spec id(map()) :: String.t()
  def id(address) do
    parts = [
      address.run,
      address.journey,
      address.locale,
      address[:attempt],
      address[:step],
      address.key
    ]

    "A" <> binary_part(sha256(Jason.encode!(parts)), 0, 12)
  end

  @doc "The atom's address as JSON data (`app` only when the step names one)."
  @spec address(t()) :: map()
  def address(%__MODULE__{} = atom) do
    address = %{
      "run" => atom.run,
      "journey" => atom.journey,
      "locale" => atom.locale,
      "attempt" => atom.attempt,
      "step" => atom.step,
      "key" => atom.key
    }

    if atom.app, do: Map.put(address, "app", atom.app), else: address
  end

  @doc "The atom as JSON data: its address, kind, text, value and digest."
  @spec to_json(t()) :: map()
  def to_json(%__MODULE__{} = atom) do
    atom
    |> address()
    |> Map.merge(%{
      "id" => atom.id,
      "kind" => Atom.to_string(atom.kind),
      "text" => atom.text,
      "value" => atom.value,
      "figure" =>
        atom.figure && %{"file" => atom.figure.file, "file_sha256" => atom.figure.file_sha256},
      "digest" => atom.digest
    })
  end

  defp digest(atom), do: atom |> to_json() |> json_digest()

  @doc """
  The digest an atom's JSON data (`to_json/1`, or the same data read back from
  storage) hashes to: its address, kind, text, value and figure, without its id
  and digest. An atom whose stored `"digest"` differs from this was changed.
  """
  @spec json_digest(map()) :: String.t()
  def json_digest(%{} = json) do
    json
    |> Jason.encode!()
    |> Jason.decode!()
    |> Map.drop(["digest", "id"])
    |> AshJourneys.Ir.canonical_json()
    |> sha256()
  end

  @doc false
  def sha256(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
end
