defmodule AshAcceptance.Bands do
  @moduledoc """
  The band table: which judged results are admitted as facts, and which a
  person decides. A model's answer, at any probability, is advisory until a
  band admits it.

  **With no certified band table, every judged result is `review`** (and an
  `insufficient` verdict is `insufficient`): a `supports` at probability 0.999
  is still `review`. A table is certified when it names its `version` and the
  person who certified it (`certified_by`); one that does not is no table.

  Under a certified table, a stage-4 verdict of `supports` or `contradicts`
  that cites at least one shortlisted atom is `admitted`, unless stage 3
  answered the opposite for a cited atom at 0.5 or more (then `review`). Stage
  3 can only hold a verdict back, never admit one: its one other use is to drop
  an atom it found irrelevant (`drop_at`). The table's `family` names the
  model family its certification measured; this rule is provisional, for the
  person certifying the table to confirm.

  Else it is `review`. An admitted result carries the table's `version`
  (`band_table_version`), recorded on the decision in the ledger: admission
  without a recorded version cannot happen. A prose criterion's results, and
  every result a caller marks `never_admit`, are `review` whatever the table.

  Locale and step identity are not banded: stage 0 decided them before any
  model saw an atom, so a judged atom is always of the right locale and step.
  """

  @enforce_keys [:version, :certified_by]
  defstruct [:version, :certified_by, :certified_at, :family]

  @type t :: %__MODULE__{
          version: String.t(),
          certified_by: String.t(),
          certified_at: String.t() | nil,
          family: String.t() | nil
        }

  @type band :: :admitted | :review | :insufficient

  @doc "Whether `table` is a certified band table."
  @spec certified?(t() | nil) :: boolean()
  def certified?(%__MODULE__{version: v, certified_by: by})
      when is_binary(v) and v != "" and is_binary(by) and by != "",
      do: true

  def certified?(_table), do: false

  @doc "The version recorded for `table`: its version when certified, else `nil`."
  @spec version(t() | nil) :: String.t() | nil
  def version(table), do: if(certified?(table), do: table.version)

  @doc """
  The band of a stage-4 `verdict` (`"supports"`, `"contradicts"` or
  `"insufficient"`) citing `cited`, given stage 3's `decisions` (atom id =>
  `%{answer:, probabilities:}`): `{band, band_table_version}`.
  """
  @spec band(String.t(), [String.t()], map(), t() | nil, keyword()) :: {band(), String.t() | nil}
  def band(verdict, cited, decisions, table, opts \\ [])

  def band("insufficient", _cited, _decisions, _table, _opts), do: {:insufficient, nil}

  def band(verdict, cited, decisions, table, opts) when verdict in ["supports", "contradicts"] do
    opposite = if verdict == "supports", do: "contradicts", else: "supports"

    disagree? =
      Enum.any?(cited, fn id ->
        case decisions[id] do
          %{probabilities: p} -> (p[opposite] || 0) >= 0.5
          _ -> false
        end
      end)

    if certified?(table) and not Keyword.get(opts, :never_admit, false) and cited != [] and
         not disagree?,
       do: {:admitted, table.version},
       else: {:review, nil}
  end
end
