defmodule AshAcceptance.IrTest do
  @moduledoc "The criterion IR and its hash: golden, stable under reordering, moved by any claim."

  use ExUnit.Case, async: true

  import AshAcceptance.Test.SpecSource

  alias AshAcceptance.{Info, Ir}

  defp ir(module, id) do
    criterion = Info.criterion(module, id)
    Ir.build(criterion, Info.item_of(module, criterion))
  end

  # The IR and hash of criterion OFF-1/AC-1 declared with `body` in a fresh module.
  defp compiled(body) do
    module = fresh(__MODULE__)
    compile(module(module, body))
    ir = ir(module, "OFF-1/AC-1")
    {ir, Ir.hash(ir)}
  end

  @golden ~s({"act":{"surface":"home","target":null,"type":"open"},"as":"member","attested":null,"format":1,"given":{"clock":null,"fixtures":[["user","dana"]]},"id":"OFF-1/AC-2","item":"OFF-1","locales":["en","fr"],"observe":[{"after":[],"fixture":null,"observations":[{"surface":"sign_in","type":"lands_on"}]}],"risk":"high","stacks":[],"version":1,"wording":{"given":"a person has been deactivated","then":"they land on sign in","when":"they next open the app"}})

  test "golden: one criterion's canonical JSON and hash are pinned" do
    ir = ir(AshAcceptance.Test.OffboardingSpec, "OFF-1/AC-2")
    assert Ir.canonical_json(ir) == @golden
    assert Ir.hash(ir) == "51879aebce2b29039bfbec747da8fc8cded7ca24c7fb1af0318eb3284e423f2f"
  end

  test "golden: every fixture criterion's hash is pinned" do
    hashes =
      Map.new(Info.criteria(AshAcceptance.Test.OffboardingSpec), fn c ->
        {c.id, Ir.hash(ir(AshAcceptance.Test.OffboardingSpec, c.id))}
      end)

    assert hashes == %{
             "OFF-1/AC-1" => "e008aef6c112eec278ece5c018bba2a4f0b83f485d881c06bf5f49c7a3e00cd7",
             "OFF-1/AC-2" => "51879aebce2b29039bfbec747da8fc8cded7ca24c7fb1af0318eb3284e423f2f",
             "OFF-1/AC-3" => "03959bccc8cec2a1f9dece7f23e5bd5a8a19733a5eca2fb57351ad72d857610a",
             "OFF-1/AC-4" => "7fe4fc8f03d9ed21921db8df92df745b8d081f7b4ceb29d1243928fbb9d6e797"
           }
  end

  test "the IR round-trips through JSON" do
    ir = ir(AshAcceptance.Test.OffboardingSpec, "OFF-1/AC-3")
    assert ir |> Jason.encode!() |> Jason.decode!() == ir
  end

  @blocks """
  as :tenant_admin
  given fixtures: [{:user, :admin}, {:user, "dana"}]
  act row_action: {:people, "people.deactivate"}

  observe do
    record "dana", lifecycle_status: :inactive
    rows table: "people", of: "dana", count: 1
  end

  observe after: [open: :home] do
    lands_on :sign_in
  end
  """

  @reordered """
  observe after: [open: :home] do
    lands_on :sign_in
  end

  observe do
    rows table: "people", count: 1, of: "dana"
    record "dana", lifecycle_status: :inactive
  end

  act row_action: {:people, "people.deactivate"}
  given fixtures: [{:user, "dana"}, {:user, :admin}]
  as :tenant_admin
  """

  test "reordering a criterion's blocks, observations, options and fixtures keeps its hash" do
    {_ir, hash} = compiled(criterion(@blocks))
    assert {_ir, ^hash} = compiled(criterion(@reordered))
  end

  test "a wording change moves the hash" do
    {_ir, hash} = compiled(criterion(@blocks))

    {_ir, changed} =
      compiled(criterion(@blocks) |> String.replace("they are inactive", "they are gone"))

    refute changed == hash
  end

  test "an observation change moves the hash" do
    {_ir, hash} = compiled(criterion(@blocks))
    {_ir, changed} = compiled(criterion(String.replace(@blocks, "count: 1", "count: 2")))
    refute changed == hash
  end

  test "a version bump moves the hash" do
    {_ir, hash} = compiled(criterion(@blocks))
    {_ir, bumped} = compiled(criterion("version 2\n" <> @blocks))
    refute bumped == hash
  end

  test "the criterion's name and its retirement are not part of the hash" do
    {_ir, hash} = compiled(criterion(@blocks))
    assert {_ir, ^hash} = compiled(criterion(@blocks, name: "renamed"))
    assert {_ir, ^hash} = compiled(criterion(~s|retired "Superseded."\n| <> @blocks))
  end

  test "deterministic is in the IR and its hash only when set" do
    {ir, hash} = compiled(criterion(@blocks))
    refute Map.has_key?(ir, "deterministic")
    {ir, deterministic} = compiled(criterion("deterministic true\n" <> @blocks))
    assert ir["deterministic"] == true
    refute deterministic == hash
    assert {_ir, ^hash} = compiled(criterion("deterministic false\n" <> @blocks))
  end

  test "acknowledgement observations retain their deterministic threshold" do
    {ir, _hash} =
      compiled(
        criterion("""
        as :tenant_admin
        given fixtures: [{:user, :admin}, {:user, "dana"}]
        act row_action: {:people, "people.deactivate"}

        observe do
          acknowledged within: 100
        end
        """)
      )

    assert ir["observe"] == [
             %{
               "after" => [],
               "fixture" => nil,
               "observations" => [%{"type" => "acknowledged", "within" => 100}]
             }
           ]
  end

  test "a coverage limitation is hashed only when declared" do
    {_ir, original} = compiled(criterion(@blocks))

    {with_limitation, limited} =
      compiled(criterion("not_met \"the journey opens by URL, not from the hub\"\n" <> @blocks))

    assert with_limitation["not_met"] == "the journey opens by URL, not from the hub"
    refute limited == original
  end

  test "locales come from the item unless the criterion names its own" do
    {ir, _hash} = compiled(criterion(@blocks))
    assert ir["locales"] == ["en"]
    {ir, _hash} = compiled(criterion("locale [:fr, :en]\n" <> @blocks))
    assert ir["locales"] == ["en", "fr"]
  end
end
