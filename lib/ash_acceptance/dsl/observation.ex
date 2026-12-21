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
      `except` lists msgids shown verbatim as user-authored data, which are not
      counted (matched by text, so interface text with the same wording is exempt
      too);
    * `:lands_on`: the surface the persona ends up on;
    * `:record`: a fixture's record has attributes;
    * `:request`: the step sent a request (`request`: a GraphQL operation or an
      HTTP route) to an app's API, and it was answered (`status`); an optional
      `within` bounds the browser-captured duration;
    * `:served`: the app's backend handled that request; an optional `within`
      bounds its backend span duration, which is read only from the request's
      own trace;
    * `:acknowledged`: the browser showed feedback for the step's action; `within`
      bounds `ack_ms` recorded from dispatch to first visible acknowledgement;
      a missing measurement is `unknown`;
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
    :except,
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
          | :acknowledged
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
    :acknowledged,
    :visible
  ]

  @doc "The deterministic observation kinds."
  @spec deterministic() :: [kind()]
  def deterministic, do: @deterministic

  @doc "Every observation kind."
  @spec kinds() :: [kind()]
  def kinds, do: @deterministic ++ [:judged]
end
