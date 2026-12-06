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
    * `:request`: the step sent a request (`request`: a GraphQL operation or an
      HTTP route) to an app's API, and it was answered (`status`); a claim about
      the client, which the browser's capture of the request can decide;
    * `:served`: the app's backend handled that request; a claim about the
      server, which the browser's capture alone never decides: it needs the
      span the backend recorded for the request, in the request's own trace;
    * `:visible`: a record bound to a fixture became visible to the app the
      step walks (`visible: {kind, fixture}`), as the step's `await` measured it,
      within `within` milliseconds;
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
    :from,
    :request,
    :status,
    :app,
    :visible,
    :within
  ]

  defstruct [:kind | @fields] ++ [__spark_metadata__: nil]

  @type kind ::
          :rows
          | :cell
          | :text
          | :untranslated
          | :lands_on
          | :record
          | :request
          | :served
          | :visible
          | :judged

  @type t :: %__MODULE__{kind: kind()}

  @doc "The option fields an observation can carry (every kind uses some of them)."
  @spec fields() :: [atom()]
  def fields, do: @fields

  @deterministic [
    :rows,
    :cell,
    :text,
    :untranslated,
    :lands_on,
    :record,
    :request,
    :served,
    :visible
  ]

  @doc "The deterministic observation kinds."
  @spec deterministic() :: [kind()]
  def deterministic, do: @deterministic

  @doc "Every observation kind."
  @spec kinds() :: [kind()]
  def kinds, do: @deterministic ++ [:judged]
end
