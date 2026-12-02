defmodule AshAcceptance.LockTest do
  @moduledoc """
  The lock's rules: ids are immutable, a changed criterion needs a new version, a
  deleted one must be retired first, and a retired id is never reused.
  """

  use ExUnit.Case, async: true

  import AshAcceptance.Test.SpecSource

  alias AshAcceptance.{Lock, Specs}

  @body """
  as :tenant_admin
  act open: :people

  observe do
    lands_on :people
  end
  """

  defp declared(criteria) do
    module = fresh(__MODULE__)
    compile(module(module, criteria))
    {:ok, declared} = Specs.declared([module])
    declared
  end

  defp locked(criteria) do
    {:ok, lock} = Lock.update(%{}, declared(criteria))
    lock
  end

  test "a new criterion is new, and writing the lock makes it current" do
    declared = declared(criterion(@body))
    status = Lock.check(%{}, declared)
    assert status.new == ["OFF-1/AC-1"]
    refute Lock.current?(status)

    {:ok, lock} = Lock.update(%{}, declared)
    assert Lock.check(lock, declared).current == ["OFF-1/AC-1"]
    assert Lock.current?(Lock.check(lock, declared))
  end

  test "a changed criterion without a version bump is refused" do
    lock = locked(criterion(@body))
    changed = declared(criterion(String.replace(@body, "lands_on :people", "lands_on :home")))

    status = Lock.check(lock, changed)
    assert [{"OFF-1/AC-1", why}] = status.changed
    assert why =~ "changed at version 1"
    assert why =~ "bump its version"
    assert {:error, [{"OFF-1/AC-1", _}]} = Lock.update(lock, changed)
  end

  test "a changed wording without a version bump is refused" do
    lock = locked(criterion(@body))
    reworded = declared(criterion(@body) |> String.replace("they are inactive", "they are gone"))
    assert [{"OFF-1/AC-1", _}] = Lock.check(lock, reworded).changed
  end

  test "a changed criterion with a version bump is recorded" do
    lock = locked(criterion(@body))

    bumped =
      declared(
        criterion("version 2\n" <> String.replace(@body, "lands_on :people", "lands_on :home"))
      )

    status = Lock.check(lock, bumped)
    assert status.bumped == ["OFF-1/AC-1"]
    refute Lock.current?(status)
    assert {:ok, %{"OFF-1/AC-1" => %{version: 2}}} = Lock.update(lock, bumped)
  end

  test "a lower version than the locked one is refused" do
    lock = locked(criterion("version 3\n" <> @body))

    assert [{"OFF-1/AC-1", why}] =
             Lock.check(lock, declared(criterion("version 2\n" <> @body))).downgraded

    assert why =~ "below the locked version 3"
  end

  test "a deleted criterion is refused unless retired first" do
    lock = locked(criterion(@body) <> criterion(@body, name: "other", id: "OFF-1/AC-2"))
    only_one = declared(criterion(@body))

    assert [{"OFF-1/AC-2", why}] = Lock.check(lock, only_one).deleted
    assert why =~ "retire it"
    assert {:error, _} = Lock.update(lock, only_one)

    retiring =
      declared(
        criterion(@body) <>
          criterion(~s|retired "Covered by AC-1."\n| <> @body, name: "other", id: "OFF-1/AC-2")
      )

    assert Lock.check(lock, retiring).retiring == ["OFF-1/AC-2"]
    {:ok, retired_lock} = Lock.update(lock, retiring)
    assert retired_lock["OFF-1/AC-2"].status == :retired

    status = Lock.check(retired_lock, only_one)
    assert status.retired == ["OFF-1/AC-2"]
    assert Lock.current?(status)
  end

  test "a retired id is never reused" do
    lock = locked(criterion(~s|retired "Gone."\n| <> @body))
    assert [{"OFF-1/AC-1", why}] = Lock.check(lock, declared(criterion(@body))).reused
    assert why =~ "never reused"
  end

  test "an id two spec modules both declare is refused" do
    [a, b] =
      for _ <- 1..2 do
        module = fresh(__MODULE__)
        compile(module(module, criterion(@body)))
        module
      end

    assert {:error, [problem]} = Specs.declared([a, b])
    assert problem =~ ~s|criterion id "OFF-1/AC-1" is declared by|
  end

  test "a module that is not a spec is refused" do
    assert {:error, [problem]} = Specs.declared([String])
    assert problem =~ "does not use AshAcceptance.Spec"
  end

  test "the lock round-trips through its file, keys sorted" do
    lock =
      locked(
        criterion(@body) <>
          criterion(~s|retired "Gone."\n| <> @body, name: "old", id: "OFF-1/AC-2")
      )

    json = Lock.encode(lock)
    assert {:ok, ^lock} = Lock.parse(json)
    assert json =~ ~s|"format": 1|
    assert json =~ ~s|"retired_reason": "Gone."|
    assert String.ends_with?(json, "\n")
  end

  test "a malformed lock is reported whole" do
    bytes =
      ~s|{"format": 2, "criteria": {"X-1/AC-1": {"version": 0, "hash": "abc", "status": "retired", "extra": 1}}}|

    assert {:error, problems} = Lock.parse(bytes)
    assert "lock: format must be 1, got 2" in problems
    assert Enum.any?(problems, &(&1 =~ "version: expected an integer >= 1"))
    assert Enum.any?(problems, &(&1 =~ "hash: expected a sha256"))
    assert Enum.any?(problems, &(&1 =~ "retired_reason: a retired criterion says why"))
    assert Enum.any?(problems, &(&1 =~ "extra: unknown key"))
  end

  test "a missing lock file is an empty lock" do
    dir =
      Path.join(System.tmp_dir!(), "ash_acceptance_lock_#{System.unique_integer([:positive])}")

    assert Lock.read(dir) == {:ok, %{}}
  end
end
