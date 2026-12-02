defmodule Mix.Tasks.AshAcceptance.Lock do
  @shortdoc "Writes, or checks, the acceptance lock"
  @moduledoc """
  `mix ash_acceptance.lock [--check]`

  Compares every declared criterion with `priv/acceptance/acceptance.lock.json`
  (`AshAcceptance.Lock`) and prints one line each: `current`, `new`, `bumped`,
  `retiring`, `retired`, or a refusal (`changed`, `downgraded`, `deleted`,
  `reused`) with why.

  Without `--check` it writes the lock, unless anything is refused: then it writes
  nothing and exits non-zero. With `--check` it never writes, and exits non-zero
  unless the lock records exactly the declared criteria.
  """

  use Mix.Task

  alias AshAcceptance.Lock

  @impl true
  def run(args) do
    check? =
      case OptionParser.parse(args, strict: [check: :boolean]) do
        {opts, [], []} -> opts[:check] || false
        _ -> Mix.raise("usage: mix ash_acceptance.lock [--check]")
      end

    declared = Mix.AshAcceptance.declared!()
    root = File.cwd!()

    lock =
      case Lock.read(root) do
        {:ok, lock} ->
          lock

        {:error, problems} ->
          Mix.AshAcceptance.refuse!("ash_acceptance.lock: the lock does not read", problems)
      end

    status = Lock.check(lock, declared)
    Mix.shell().info(format(status))
    refused = Lock.refused(status)

    cond do
      refused != [] ->
        Mix.raise("ash_acceptance.lock: #{length(refused)} criteria refused; nothing written")

      check? and not Lock.current?(status) ->
        Mix.raise("ash_acceptance.lock: the lock is not up to date; run mix ash_acceptance.lock")

      check? ->
        :ok

      true ->
        {:ok, updated} = Lock.update(lock, declared)
        Lock.write(root, updated)
        Mix.shell().info("ash_acceptance.lock: wrote #{Path.relative_to_cwd(Lock.path(root))}")
    end
  end

  @doc false
  def format(status) do
    plain =
      for kind <- [:current, :new, :bumped, :retiring, :retired],
          id <- status[kind],
          do: line(kind, id)

    refused =
      for kind <- [:changed, :downgraded, :deleted, :reused],
          {id, why} <- status[kind],
          do: line(kind, "#{id}: #{why}")

    Enum.join(["ash_acceptance.lock:" | plain ++ refused], "\n")
  end

  defp line(kind, text), do: String.pad_trailing(Atom.to_string(kind), 12) <> text
end
