defmodule AshAcceptance.Lock do
  @moduledoc """
  The lock: which version and hash each criterion id is pinned to.

  `priv/acceptance/acceptance.lock.json` is written by `mix ash_acceptance.lock`
  and committed beside the specs. Its shape:

      {
        "format": 1,
        "criteria": {
          "OFF-1/AC-1": {"version": 1, "hash": "<IR hash>", "status": "active"},
          "OFF-1/AC-9": {"version": 2, "hash": "…", "status": "retired",
                         "retired_reason": "Covered by OFF-1/AC-10."}
        }
      }

  The rules, all enforced by `check/2`:

    * **An id is immutable.** A criterion whose hash changed at the same version
      is `changed`: its wording or what it observes moved without a new version.
      Refused.
    * A version below the locked one is `downgraded`. Refused.
    * **A deleted criterion is refused** (`deleted`) unless the lock records it
      retired: retire it with `retired "reason"` and lock that first. A retired
      id stays in the lock for good.
    * **A retired id is never reused**: declaring it again, not retired, is
      `reused`. Refused.
    * A new criterion (`new`), a bumped version (`bumped`), and a criterion being
      retired (`retiring`) are what writing the lock records. `mix
      ash_acceptance.lock --check` fails until it is written.

  Retirement is not part of a criterion's hash (`AshAcceptance.Ir`), so retiring
  needs no new version.
  """

  alias AshAcceptance.Specs

  @format 1
  @priv ["priv", "acceptance"]
  @file_name "acceptance.lock.json"

  @typedoc "One lock entry."
  @type entry :: %{
          version: pos_integer(),
          hash: String.t(),
          status: :active | :retired,
          retired_reason: String.t() | nil
        }

  @typedoc "A read lock: entries by criterion id."
  @type t :: %{String.t() => entry()}

  @typedoc "What `check/2` finds, each list sorted by id."
  @type status :: %{
          current: [String.t()],
          new: [String.t()],
          bumped: [String.t()],
          retiring: [String.t()],
          retired: [String.t()],
          changed: [{String.t(), String.t()}],
          downgraded: [{String.t(), String.t()}],
          deleted: [{String.t(), String.t()}],
          reused: [{String.t(), String.t()}]
        }

  @doc "The lock file's path under the project root `root`."
  @spec path(Path.t()) :: Path.t()
  def path(root), do: Path.join([root | @priv] ++ [@file_name])

  @doc "The lock under `root`; a missing file is an empty lock."
  @spec read(Path.t()) :: {:ok, t()} | {:error, [String.t()]}
  def read(root) do
    case File.read(path(root)) do
      {:ok, bytes} -> parse(bytes)
      {:error, :enoent} -> {:ok, %{}}
      {:error, reason} -> {:error, ["#{path(root)}: #{:file.format_error(reason)}"]}
    end
  end

  @doc "Parses a lock's bytes, collecting every problem."
  @spec parse(binary()) :: {:ok, t()} | {:error, [String.t()]}
  def parse(bytes) do
    with {:ok, map} <- decode(bytes) do
      problems =
        if(map["format"] == @format,
          do: [],
          else: ["lock: format must be #{@format}, got #{inspect(map["format"])}"]
        ) ++
          Enum.map(Map.keys(map) -- ["format", "criteria"], &"lock.#{&1}: unknown key")

      {entries, entry_problems} =
        case map["criteria"] do
          criteria when is_map(criteria) ->
            criteria
            |> Enum.map(fn {id, entry} -> {id, entry(entry, "lock.criteria.#{id}")} end)
            |> Enum.reduce({%{}, []}, fn {id, {entry, problems}}, {acc, all} ->
              {Map.put(acc, id, entry), all ++ problems}
            end)

          other ->
            {%{}, ["lock.criteria: expected an object, got #{inspect(other)}"]}
        end

      case problems ++ entry_problems do
        [] -> {:ok, entries}
        problems -> {:error, problems}
      end
    end
  end

  defp decode(bytes) do
    case Jason.decode(bytes) do
      {:ok, map} when is_map(map) -> {:ok, map}
      {:ok, _} -> {:error, ["lock: expected a JSON object"]}
      {:error, error} -> {:error, ["lock: not JSON (#{Exception.message(error)})"]}
    end
  end

  defp entry(%{} = e, path) do
    problems =
      Enum.map(
        Map.keys(e) -- ["version", "hash", "status", "retired_reason"],
        &"#{path}.#{&1}: unknown key"
      ) ++
        if(is_integer(e["version"]) and e["version"] >= 1,
          do: [],
          else: ["#{path}.version: expected an integer >= 1"]
        ) ++
        if(is_binary(e["hash"]) and e["hash"] =~ ~r/\A[0-9a-f]{64}\z/,
          do: [],
          else: ["#{path}.hash: expected a sha256"]
        ) ++
        if(e["status"] in ["active", "retired"],
          do: [],
          else: ["#{path}.status: expected active or retired"]
        ) ++
        if(
          e["status"] == "retired" and
            not (is_binary(e["retired_reason"]) and e["retired_reason"] != ""),
          do: ["#{path}.retired_reason: a retired criterion says why"],
          else: []
        )

    {%{
       version: e["version"],
       hash: e["hash"],
       status: if(e["status"] == "retired", do: :retired, else: :active),
       retired_reason: e["retired_reason"]
     }, problems}
  end

  defp entry(other, path), do: {nil, ["#{path}: expected an object, got #{inspect(other)}"]}

  @doc "Compares the declared criteria with the lock (see the moduledoc)."
  @spec check(t(), Specs.declared()) :: status()
  def check(lock, declared) do
    empty = %{
      current: [],
      new: [],
      bumped: [],
      retiring: [],
      retired: [],
      changed: [],
      downgraded: [],
      deleted: [],
      reused: []
    }

    ids = Enum.sort(Enum.uniq(Map.keys(lock) ++ Map.keys(declared)))

    ids
    |> Enum.map(&classify(&1, Map.get(lock, &1), Map.get(declared, &1)))
    |> Enum.reduce(empty, fn {kind, item}, acc -> Map.update!(acc, kind, &(&1 ++ [item])) end)
  end

  defp classify(id, nil, %{retired: retired}) when is_binary(retired), do: {:retiring, id}
  defp classify(id, nil, _declared), do: {:new, id}

  defp classify(id, %{status: :retired}, nil), do: {:retired, id}

  defp classify(id, %{status: :active}, nil),
    do:
      {:deleted,
       {id, "deleted while locked active; retire it (`retired \"reason\"`) and lock that instead"}}

  defp classify(id, %{status: :retired}, %{retired: nil}),
    do: {:reused, {id, "was retired; a retired id is never reused, give the criterion a new id"}}

  defp classify(id, locked, declared) do
    version = declared.ir["version"]

    cond do
      version < locked.version ->
        {:downgraded, {id, "version #{version} is below the locked version #{locked.version}"}}

      version == locked.version and declared.hash != locked.hash ->
        {:changed,
         {id,
          "changed at version #{version} (hash #{short(locked.hash)} -> #{short(declared.hash)}); bump its version"}}

      version > locked.version ->
        {:bumped, id}

      locked.status == :active and is_binary(declared.retired) ->
        {:retiring, id}

      true ->
        {:current, id}
    end
  end

  defp short(hash), do: String.slice(hash, 0, 12)

  @doc "The refusals in a status: changed, downgraded, deleted and reused ids, with why."
  @spec refused(status()) :: [{String.t(), String.t()}]
  def refused(status), do: status.changed ++ status.downgraded ++ status.deleted ++ status.reused

  @doc "Whether the lock records exactly the declared criteria: nothing refused or to write."
  @spec current?(status()) :: boolean()
  def current?(status),
    do:
      refused(status) == [] and status.new == [] and status.bumped == [] and status.retiring == []

  @doc """
  The lock that records `declared` over `lock`, or the refusals that stop it.
  Retired entries the declarations no longer hold are kept.
  """
  @spec update(t(), Specs.declared()) :: {:ok, t()} | {:error, [{String.t(), String.t()}]}
  def update(lock, declared) do
    case refused(check(lock, declared)) do
      [] ->
        {:ok,
         Enum.reduce(declared, lock, fn {id, d}, acc ->
           Map.put(acc, id, %{
             version: d.ir["version"],
             hash: d.hash,
             status: if(d.retired, do: :retired, else: :active),
             retired_reason: d.retired
           })
         end)}

      refused ->
        {:error, refused}
    end
  end

  @doc "The lock's JSON: sorted keys, a final newline."
  @spec encode(t()) :: String.t()
  def encode(lock) do
    criteria =
      Map.new(lock, fn {id, e} ->
        base = %{"version" => e.version, "hash" => e.hash, "status" => Atom.to_string(e.status)}

        {id,
         if(e.status == :retired,
           do: Map.put(base, "retired_reason", e.retired_reason),
           else: base
         )}
      end)

    AshAcceptance.Json.encode!(%{"format" => @format, "criteria" => criteria})
  end

  @doc "Writes the lock under `root`."
  @spec write(Path.t(), t()) :: :ok
  def write(root, lock) do
    File.mkdir_p!(Path.dirname(path(root)))
    File.write!(path(root), encode(lock))
  end
end
