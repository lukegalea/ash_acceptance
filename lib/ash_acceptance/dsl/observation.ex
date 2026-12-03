defmodule AshAcceptance.Dsl.Observation do
  @moduledoc """
  One observation. `kind` is one of:

    * `:rows`: the rows of a table (`table`), optionally those of one fixture
      (`of`), and how many (`count`);
    * `:cell`: one cell of a fixture's row (`table`, `row`, `column`) that
      `equals`, `includes` or `matches` a value;
    * `:text`: the text of a fixture's row (`row: {table, fixture}`), or of the
      screen, `includes`, `includes_all` or `excludes` values;
    * `:untranslated`: the screen's text has no untranslated string (`:none`);
    * `:lands_on`: the surface the persona ends up on;
    * `:record`: a fixture's record has attributes;
    * `:judged`: a question a person or a calibrated model answers over recorded
      evidence (`from`), with a written reason.

  All but `:judged` are deterministic: a fact over what a run recorded, never a
  model's answer.
  """

  @fields [
    :surface,
    :table,
    :of,
    :count,
    :row,
    :column,
    :equals,
    :includes,
    :includes_all,
    :excludes,
    :matches,
    :expect,
    :fixture,
    :attributes,
    :name,
    :question,
    :from
  ]

  defstruct [:kind | @fields] ++ [__spark_metadata__: nil]

  @type kind :: :rows | :cell | :text | :untranslated | :lands_on | :record | :judged

  @type t :: %__MODULE__{kind: kind()}

  @doc "The option fields an observation can carry (every kind uses some of them)."
  @spec fields() :: [atom()]
  def fields, do: @fields

  @deterministic [:rows, :cell, :text, :untranslated, :lands_on, :record]

  @doc "The deterministic observation kinds."
  @spec deterministic() :: [kind()]
  def deterministic, do: @deterministic

  @doc "Every observation kind."
  @spec kinds() :: [kind()]
  def kinds, do: @deterministic ++ [:judged]
end
