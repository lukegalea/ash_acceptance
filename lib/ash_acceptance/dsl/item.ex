defmodule AshAcceptance.Dsl.Item do
  @moduledoc """
  A work item the criteria belong to: its id (the prefix of every criterion id
  under it), title, the locales its criteria must hold in, and an opaque `source`
  (where its wording came from). Nothing in this package reads `source`.
  """

  defstruct [:id, :title, :source, locales: [], __spark_metadata__: nil]

  @type t :: %__MODULE__{
          id: String.t(),
          title: String.t() | nil,
          source: String.t() | nil,
          locales: [atom()]
        }
end
