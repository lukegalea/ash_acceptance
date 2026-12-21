defmodule AshAcceptance.Evidence.Fact do
  @moduledoc """
  One deterministic observation, evaluated over one run's evidence: an ash_rules
  fact that the observation holds (`in`), does not hold (`out`), or that the
  evidence does not decide (`unknown`). No model is involved.

    * `subject`: the observation in that run, `"<criterion>#<block>.<n>@<run>/<locale>/<attempt>/<step>"`;
    * `criterion`, `block`, `observation` (its index in the IR's sorted
      block), `type`: which observation;
    * `partition`: `:in`, `:out` or `:unknown`;
    * `reason`: why, for a person;
    * `atoms`: the ids of the atoms it read;
    * `run`, `locale`, `stack`, `journey`, `step`: where; `app`, the app the
      step it read walks, in a spec about more than one (`nil` otherwise);
    * `contradiction?`: found by the contradiction search (a run that is not a
      candidate of the criterion), not by the plan's candidates;
    * `exempted`: for an `untranslated` observation that lists `except:` strings
      and was read against a catalog, the listed strings this step showed that
      would otherwise have counted as untranslated (matched by text, so interface
      text with the same wording is exempted too); `nil` otherwise.

  `unknown` is never folded into `in` or `out`: an observation over something
  absent, unmeasured or empty, over a fixture the world cannot place, or over a
  row the snapshot does not hold, is unknown.

  `triples/1` writes facts as ash_rules `{subject, predicate, value}` triples:
  `{subject, :acceptance_observed, true}` for every fact (so an unknown one is in
  the set), and `{subject, :acceptance_holds, in?}` for each decided one.
  `AshAcceptance.Rules` partitions them with ash_rules' own set evaluator.
  """

  @enforce_keys [:subject, :criterion, :type, :partition, :reason]
  defstruct [
    :subject,
    :criterion,
    :block,
    :observation,
    :type,
    :partition,
    :reason,
    :run,
    :locale,
    :stack,
    :journey,
    :step,
    :app,
    atoms: [],
    contradiction?: false,
    exempted: nil
  ]

  @type partition :: :in | :out | :unknown

  @type t :: %__MODULE__{
          subject: String.t(),
          criterion: String.t(),
          block: non_neg_integer() | nil,
          observation: non_neg_integer() | nil,
          type: String.t(),
          partition: partition(),
          reason: String.t(),
          run: String.t() | nil,
          locale: String.t() | nil,
          stack: String.t() | nil,
          journey: String.t() | nil,
          step: String.t() | nil,
          app: String.t() | nil,
          atoms: [String.t()],
          contradiction?: boolean(),
          exempted: [String.t()] | nil
        }

  @doc "The fact as JSON data (`app` only when it has one, `exempted` only when it was read)."
  @spec to_json(t()) :: map()
  def to_json(%__MODULE__{app: app} = f) when is_binary(app),
    do: f |> Map.put(:app, nil) |> to_json() |> Map.put("app", app)

  def to_json(%__MODULE__{exempted: exempted} = f) when is_list(exempted),
    do: f |> Map.put(:exempted, nil) |> to_json() |> Map.put("exempted", exempted)

  def to_json(%__MODULE__{} = f) do
    %{
      "subject" => f.subject,
      "criterion" => f.criterion,
      "block" => f.block,
      "observation" => f.observation,
      "type" => f.type,
      "partition" => Atom.to_string(f.partition),
      "reason" => f.reason,
      "run" => f.run,
      "locale" => f.locale,
      "stack" => f.stack,
      "journey" => f.journey,
      "step" => f.step,
      "atoms" => f.atoms,
      "contradiction" => f.contradiction?
    }
  end

  @doc "The facts as ash_rules triples (see the moduledoc)."
  @spec triples([t()]) :: [{String.t(), atom(), boolean()}]
  def triples(facts) do
    Enum.flat_map(facts, fn %__MODULE__{subject: s, partition: p} ->
      case p do
        :in -> [{s, :acceptance_observed, true}, {s, :acceptance_holds, true}]
        :out -> [{s, :acceptance_observed, true}, {s, :acceptance_holds, false}]
        :unknown -> [{s, :acceptance_observed, true}]
      end
    end)
  end
end
