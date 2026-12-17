defmodule AshAcceptance.AttestationTest do
  @moduledoc """
  `AshAcceptance.Attestation.entry/3` fills in an attestation for a declared
  `attested` criterion as it stands now; `load/1` reads a file of them;
  `merge/2` merges entries into a file, keeping the others.
  """

  use ExUnit.Case, async: true

  alias AshAcceptance.{Attestation, Compile}

  @id "OFF-1/AC-4"
  # `AshAcceptance.Test.OffboardingSpec`'s wording of `@id`, from its IR.
  @wording AshAcceptance.Test.Evidence.declared()[@id].ir["wording"]

  defp entry(opts), do: Attestation.entry(AshAcceptance.Test.Evidence.declared(), @id, opts)

  test "entry names the attester, the version and the hash of the current wording" do
    {:ok, entry} = entry(by: "hari", at: "2026-12-17T09:00:00Z")

    assert entry == %{
             "by" => "hari",
             "at" => "2026-12-17T09:00:00Z",
             "version" => 1,
             "wording_hash" => Compile.wording_hash(@wording)
           }
  end

  test "an --at in the future refuses" do
    assert {:error, reason} = entry(by: "hari", at: "2100-01-01T00:00:00Z")
    assert reason =~ "--at must be an ISO8601 time not later than now"
  end

  test "entry without --at leaves the time out" do
    {:ok, entry} = entry(by: "hari")
    refute Map.has_key?(entry, "at")
    assert entry["version"] == 1
    assert entry["wording_hash"] == Compile.wording_hash(@wording)
  end

  test "an unknown id refuses" do
    assert {:error, reason} =
             Attestation.entry(AshAcceptance.Test.Evidence.declared(), "OFF-1/AC-9", by: "hari")

    assert reason =~ "OFF-1/AC-9"
    assert reason =~ "is declared"
  end

  test "a criterion not declared attested refuses" do
    {:ok, declared} = AshAcceptance.Specs.declared([AshAcceptance.Test.OffboardingSpec])

    observed = Enum.find(declared, fn {_id, e} -> is_nil(e.ir["attested"]) end)
    assert {_id, _entry} = observed

    assert {:error, reason} = Attestation.entry(declared, elem(observed, 0), by: "hari")
    assert reason =~ "not declared attested"
  end

  test "a blank attester refuses" do
    assert {:error, reason} = entry(by: "  ")
    assert reason =~ "by must name who attests"
  end

  test "load reads a file of entries and refuses one that does not read" do
    path = Path.join(System.tmp_dir!(), "attestations_#{System.unique_integer([:positive])}.json")

    File.write!(path, Jason.encode!(%{@id => %{"by" => "hari"}}))
    assert {:ok, %{@id => %{"by" => "hari"}}} = Attestation.load(path)

    File.write!(path, "{not json")
    assert {:error, reason} = Attestation.load(path)
    assert reason =~ "not valid JSON"

    File.write!(path, Jason.encode!([%{"by" => "hari"}]))
    assert {:error, reason} = Attestation.load(path)
    assert reason =~ "must be a JSON object"

    File.write!(path, Jason.encode!(%{@id => "hari"}))
    assert {:error, reason} = Attestation.load(path)
    assert reason =~ "must be a JSON object"

    # A duplicate key inside an entry is refused too, not silently resolved.
    File.write!(path, ~s({"#{@id}": {"by": "hari", "by": "mallory"}}))

    assert {:error, reason} = Attestation.load(path)
    assert reason =~ "more than once"

    File.rm!(path)
    assert {:error, reason} = Attestation.load(path)
    assert reason =~ "cannot be read"
  end

  test "merge keeps the file's entries and replaces only the named criterion" do
    root =
      Path.join(System.tmp_dir!(), "attestations_merge_#{System.unique_integer([:positive])}")

    File.mkdir_p!(root)
    path = Path.join(root, "attestations.json")

    File.write!(path, Jason.encode!(%{"OFF-1/AC-1" => %{"by" => "someone"}}))

    assert {:ok, merged} = Attestation.merge(path, %{@id => %{"by" => "hari"}})
    assert merged["OFF-1/AC-1"] == %{"by" => "someone"}
    assert merged[@id] == %{"by" => "hari"}

    assert {:ok, merged} = Attestation.merge(path, %{@id => %{"by" => "someone else"}})
    assert merged["OFF-1/AC-1"] == %{"by" => "someone"}
    assert merged[@id] == %{"by" => "someone else"}

    File.write!(path, "{not json")
    assert {:error, reason} = Attestation.merge(path, %{})
    assert reason =~ "not valid JSON"

    File.rm_rf!(root)

    assert {:ok, %{@id => %{"by" => "hari"}}} =
             Attestation.merge(path, %{@id => %{"by" => "hari"}})
  end
end
