defmodule AshAcceptance.Gate do
  @moduledoc """
  Whether a certification candidate can be certified: a read of the candidate
  and nothing else. It calls no model, no embedding service and no network,
  and judges nothing: every judged result in it was banded when it was
  compiled.

      AshAcceptance.Gate.check(candidate, waivers)
      #=> {:ok, %{"certifiable" => true, "waived" => [...]}}
      #=> {:blocked, [%{"id" => ..., "verdict" => "insufficient", "reasons" => [...]}]}

  A criterion passes when it is `met` or `attested`; a `retired` one does not
  count. An `insufficient` one passes only with a waiver: `waivers` maps its id
  to `%{"by" => ..., "reason" => ...}`, a non-empty written reason (the QA team
  may waive an insufficient criterion; the waiver goes in what they sign).
  `not_met`, `review` and `unreachable` cannot be waived: a person decides a
  review item, which makes a new candidate. A candidate that is incomplete or
  does not hash to its digest is refused.
  """

  alias AshAcceptance.Candidate

  @doc "Checks `candidate` (a `AshAcceptance.Candidate` or its JSON data) with `waivers`."
  @spec check(Candidate.t() | map(), map()) ::
          {:ok, map()} | {:blocked, [map()]} | {:error, String.t()}
  def check(candidate, waivers \\ %{})

  def check(%Candidate{} = c, waivers), do: check(Candidate.to_json(c), waivers)

  def check(%{} = json, waivers) do
    with :ok <- Candidate.verify(json) do
      {blocking, waived} =
        Enum.reduce(json["criteria"], {[], []}, fn c, {blocking, waived} ->
          case {c["verdict"], waiver(waivers, c["id"])} do
            {v, _} when v in ["met", "attested", "retired"] ->
              {blocking, waived}

            {"insufficient", {:ok, w}} ->
              {blocking, waived ++ [%{"id" => c["id"], "waiver" => w}]}

            {v, _} ->
              {blocking ++ [%{"id" => c["id"], "verdict" => v, "reasons" => c["reasons"]}],
               waived}
          end
        end)

      if blocking == [],
        do: {:ok, %{"certifiable" => true, "digest" => json["digest"], "waived" => waived}},
        else: {:blocked, blocking}
    end
  end

  defp waiver(waivers, id) do
    case Map.get(waivers, id) do
      %{"reason" => reason} = w when is_binary(reason) ->
        if String.trim(reason) != "", do: {:ok, w}, else: :none

      _ ->
        :none
    end
  end
end
