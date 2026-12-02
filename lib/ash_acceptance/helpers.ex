defmodule AshAcceptance.Helpers do
  @moduledoc """
  Values an observation can compare with, available inside `observe` blocks:

    * `t(msgid)` / `t(msgid, domain: "default")`: a gettext msgid of the spec's
      backend, resolved per locale when evidence is read. The msgid must exist in
      the backend's catalogs (checked when the spec compiles);
    * `fixture(key, attribute)` / `fixture(key, attribute, format: :date)`: an
      attribute of a fixture the criterion names, read from the seeded world;
    * `none()`: `:none`, what `untranslated` expects (`untranslated :none`).
  """

  defmodule Msg do
    @moduledoc "A gettext msgid an observation compares with (`AshAcceptance.Helpers.t/2`)."
    defstruct [:msgid, :domain]
    @type t :: %__MODULE__{msgid: String.t(), domain: String.t() | nil}
  end

  defmodule FixtureRef do
    @moduledoc "An attribute of a named fixture (`AshAcceptance.Helpers.fixture/3`)."
    defstruct [:fixture, :attribute, opts: []]

    @type t :: %__MODULE__{
            fixture: atom() | String.t() | {atom(), atom() | String.t()},
            attribute: atom(),
            opts: keyword()
          }
  end

  @doc "A gettext msgid of the spec's backend (see the moduledoc)."
  @spec t(String.t(), keyword()) :: Msg.t()
  def t(msgid, opts \\ []) when is_binary(msgid) and is_list(opts),
    do: %Msg{msgid: msgid, domain: opts[:domain]}

  @doc "An attribute of a fixture the criterion names (see the moduledoc)."
  @spec fixture(atom() | String.t() | tuple(), atom(), keyword()) :: FixtureRef.t()
  def fixture(fixture, attribute, opts \\ []) when is_atom(attribute) and is_list(opts),
    do: %FixtureRef{fixture: fixture, attribute: attribute, opts: opts}

  @doc "What `untranslated` expects: no untranslated text."
  @spec none() :: :none
  def none, do: :none
end
