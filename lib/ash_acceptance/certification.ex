defmodule AshAcceptance.Certification do
  @moduledoc """
  Certifying a candidate: the rules for waivers and signatures, the state a
  certification is in, the statement written when it is signed, that
  statement's verifier, and the release gate. Pure functions over data the
  host stores; the host owns the rows, the people and who may call what.

  A **certification** is a map the host builds from its rows:

      %{
        candidate: candidate_json,   # AshAcceptance.Candidate.to_json/1, format 2
        decisions: [%{"item", "item_digest", "decision", "by", "reason"}],
        waivers: [%{"criterion", "reason", "by"}],
        signatures: [%{"by", "signing_digest", "at"}],
        author: "who triggered the certifying run",
        statement: map() | nil,      # written when the last signature lands
        revoked: %{"by", "reason", "at"} | nil,
        expires_at: DateTime.t() | nil
      }

  ## The rules

    * **Decisions** are `AshAcceptance.Review.check_decision/3`'s.
    * **Waivers.** Only a criterion whose effective verdict
      (`AshAcceptance.Review.effective/2`) is `insufficient` can be waived, by a
      QA person, with a written reason. `not_met` can never be waived, nor can
      `review` (a person decides its items instead) or `unreachable`.
    * **Signatures.** Two distinct people who hold the QA role sign
      (`required/0`); the person who triggered the run (`author`) cannot; one
      person signs once. A candidate can be signed only when its effective
      verdicts pass `AshAcceptance.Gate.assess/2` with its waivers and every
      review item is decided.
    * **Immutable once signing starts.** A signature binds the signing digest
      (`signing_digest/3`): the SHA-256 of the candidate's digest (which covers
      every verdict, evidence digest and model, prompt and band-table version),
      its tree, and every decision and waiver. After the first signature no
      decision or waiver is taken, and any change to what a signature covers
      leaves the signatures not matching: the certification is `invalidated`,
      and the gate refuses it.

  ## States (`status/2`)

  `in_review` (no signature) → `signing` (fewer than two valid signatures) →
  `signed`; a signed certification is `expired` after `expires_at`, and any
  certification can be `revoked`. A certification whose signatures no longer
  match its content, or whose candidate no longer verifies, is `invalidated`.

  ## The statement

  `statement/2` writes an in-toto Statement v1 whose predicate is shaped like
  a SLSA Verification Summary (`https://slsa.dev/verification_summary/v1`):
  the subject is the source tree (`gitCommit`, `gitTree`); the input
  attestations are the candidate and each run manifest, agent-run record and
  evidence record it used, by digest;
  `verificationResult` is `PASSED`; and a `certification` extension names the
  approvers, the author, every waiver (criterion, reason, by) and decision,
  every criterion's verdict, every attested prose criterion with its attester
  (`attestations`), every evidence atom's digest, and the model, prompt and
  band-table versions with the band table's certification (who certified it,
  when, for which model family: `bandTableCertification`). It carries no
  cryptographic signature: the
  approvals are the host's recorded signatures, and the statement is the
  export of them, checked by `verify_statement/3`.

  ## The gate

  `gate/3` decides whether a deploy of tree T may go ahead: only a signed,
  unexpired, unrevoked certification of exactly T whose statement verifies
  against its candidate. No certification is a refusal. It calls nothing.
  """

  alias AshAcceptance.{Candidate, Gate, Review}
  alias AshAcceptance.Evidence.Atom, as: EvAtom

  @required 2
  @statement_type "https://in-toto.io/Statement/v1"
  @predicate_type "https://slsa.dev/verification_summary/v1"
  @policy_uri "https://github.com/lukegalea/ash_acceptance/certification/v1"
  @level "ACCEPTANCE_CERTIFIED"
  @content_format 1

  @type certification :: %{
          required(:candidate) => map(),
          optional(:decisions) => [map()],
          optional(:waivers) => [map()],
          optional(:signatures) => [map()],
          optional(:author) => String.t() | nil,
          optional(:statement) => map() | nil,
          optional(:revoked) => map() | nil,
          optional(:expires_at) => DateTime.t() | nil
        }

  @doc "How many distinct people sign a certification."
  @spec required() :: pos_integer()
  def required, do: @required

  @doc "The statement's `_type`."
  @spec statement_type() :: String.t()
  def statement_type, do: @statement_type

  @doc "The statement's `predicateType`."
  @spec predicate_type() :: String.t()
  def predicate_type, do: @predicate_type

  # --- what a signature covers ---------------------------------------------------

  @doc """
  What a signature covers: the candidate's digest and tree, and every decision
  and waiver, in a fixed order.
  """
  @spec content(map(), [map()], [map()]) :: map()
  def content(candidate, decisions, waivers) do
    candidate = Review.json(candidate)

    %{
      "format" => @content_format,
      "candidate" => candidate["digest"],
      "tree" => candidate["tree"],
      "decisions" =>
        decisions
        |> Enum.map(&Map.take(&1, ["item", "item_digest", "decision", "by", "reason"]))
        |> Enum.sort_by(& &1["item"]),
      "waivers" =>
        waivers
        |> Enum.map(&Map.take(&1, ["criterion", "reason", "by"]))
        |> Enum.sort_by(& &1["criterion"])
    }
  end

  @doc "The SHA-256 of `content/3`: what each signature binds."
  @spec signing_digest(map(), [map()], [map()]) :: String.t()
  def signing_digest(candidate, decisions, waivers),
    do: candidate |> content(decisions, waivers) |> sha256()

  # --- waivers ---------------------------------------------------------------------

  @doc """
  Checks a waiver (`%{"criterion", "reason", "by"}`) before a host stores it.
  `opts`: `qa?` (required), `decisions`, `waivers` and `signatures` already
  stored. Returns `:ok` or `{:refused, reason}`.
  """
  @spec check_waiver(map(), map(), keyword()) :: :ok | {:refused, String.t()}
  def check_waiver(candidate, waiver, opts) do
    candidate = Review.json(candidate)
    decisions = Keyword.get(opts, :decisions, [])

    effective =
      candidate
      |> Review.effective(decisions)
      |> Enum.find(&(&1["id"] == waiver["criterion"]))

    cond do
      Keyword.fetch!(opts, :qa?) != true ->
        {:refused, "only a person who holds the QA role may waive a criterion"}

      Keyword.get(opts, :signatures, []) != [] ->
        {:refused, "signing has started: the candidate takes no more waivers"}

      match?({:error, _}, Candidate.verify(candidate)) ->
        {:refused, "the candidate does not verify"}

      is_nil(effective) ->
        {:refused, "#{inspect(waiver["criterion"])} is not a criterion of this candidate"}

      effective["verdict"] == "not_met" ->
        {:refused, "#{waiver["criterion"]} is not met: a waiver cannot be applied to not met"}

      effective["verdict"] != "insufficient" ->
        {:refused,
         "#{waiver["criterion"]} is #{effective["verdict"]}: only an insufficient criterion can be waived"}

      not Gate.written?(waiver["reason"]) ->
        {:refused, "a waiver needs a written reason"}

      not Gate.written?(waiver["by"]) ->
        {:refused, "a waiver names the person who made it"}

      Enum.any?(Keyword.get(opts, :waivers, []), &(&1["criterion"] == waiver["criterion"])) ->
        {:refused, "#{waiver["criterion"]} is already waived"}

      true ->
        :ok
    end
  end

  # --- signing -------------------------------------------------------------------------

  @doc """
  Whether the candidate, with its decisions and waivers, may be signed: every
  review item decided, and every effective verdict passing
  `AshAcceptance.Gate.assess/2`. `{:ok, waived}` or `{:blocked, reasons}`.
  """
  @spec certifiable(map(), [map()], [map()]) ::
          {:ok, [map()]} | {:blocked, [String.t()]} | {:error, String.t()}
  def certifiable(candidate, decisions, waivers) do
    candidate = Review.json(candidate)

    with :ok <- verified(candidate) do
      effective = Review.effective(candidate, decisions)

      undecided =
        for c <- effective,
            id <- c["undecided"],
            do: "review item #{id} of #{c["id"]} is not decided"

      case {undecided, Gate.assess(effective, waiver_map(waivers))} do
        {[], {[], waived}} ->
          {:ok, waived}

        {undecided, {blocking, _}} ->
          {:blocked,
           undecided ++
             Enum.map(
               blocking,
               &"#{&1["id"]} is #{&1["verdict"]}: #{Enum.join(&1["reasons"] || [], "; ")}"
             )}
      end
    end
  end

  @doc """
  Checks a signature by `signer` before a host stores it. `opts`: `qa?`
  (required), and the certification's `decisions`, `waivers`, `signatures`
  and `author`. Returns `{:ok, %{"by" => signer, "signing_digest" => digest}}`
  or `{:refused, reason}`.
  """
  @spec check_signature(map(), String.t(), keyword()) ::
          {:ok, map()} | {:refused, String.t()}
  def check_signature(candidate, signer, opts) do
    candidate = Review.json(candidate)
    decisions = Keyword.get(opts, :decisions, [])
    waivers = Keyword.get(opts, :waivers, [])
    signatures = Keyword.get(opts, :signatures, [])
    digest = signing_digest(candidate, decisions, waivers)

    cond do
      Keyword.fetch!(opts, :qa?) != true ->
        {:refused, "only a person who holds the QA role may sign"}

      not Gate.written?(signer) ->
        {:refused, "a signature names the person who signs"}

      signer == Keyword.get(opts, :author) ->
        {:refused, "the person who triggered the certifying run cannot sign it"}

      Enum.any?(signatures, &(&1["by"] == signer)) ->
        {:refused, "one person signs once: two different people must sign"}

      length(signatures) >= @required ->
        {:refused, "the candidate is already signed"}

      Enum.any?(signatures, &(&1["signing_digest"] != digest)) ->
        {:refused,
         "the candidate changed after signing started: its signatures no longer match it"}

      true ->
        case certifiable(candidate, decisions, waivers) do
          {:ok, _waived} -> {:ok, %{"by" => signer, "signing_digest" => digest}}
          {:blocked, reasons} -> {:refused, "it cannot be signed: " <> Enum.join(reasons, "; ")}
          {:error, reason} -> {:refused, reason}
        end
    end
  end

  # --- state ---------------------------------------------------------------------------

  @doc """
  The state of `certification` at `now`: `"in_review"`, `"signing"`,
  `"signed"`, `"expired"`, `"revoked"` or `"invalidated"` (see the moduledoc).
  """
  @spec status(certification(), DateTime.t()) :: String.t()
  def status(cert, now \\ DateTime.utc_now()) do
    signatures = cert[:signatures] || []

    cond do
      cert[:revoked] ->
        "revoked"

      signatures != [] and not signatures_valid?(cert) ->
        "invalidated"

      signers(cert) >= @required ->
        if expired?(cert, now), do: "expired", else: "signed"

      signatures != [] ->
        "signing"

      true ->
        "in_review"
    end
  end

  @doc """
  Whether every signature matches the certification as it stands: the
  candidate verifies and each signature's `signing_digest` is the digest of its
  current content, from a distinct person who is not the author.
  """
  @spec signatures_valid?(certification()) :: boolean()
  def signatures_valid?(cert) do
    signatures = cert[:signatures] || []
    digest = signing_digest(cert.candidate, cert[:decisions] || [], cert[:waivers] || [])
    bys = Enum.map(signatures, & &1["by"])

    verified(cert.candidate) == :ok and
      Enum.all?(signatures, &(&1["signing_digest"] == digest)) and
      length(Enum.uniq(bys)) == length(bys) and cert[:author] not in bys
  end

  defp signers(cert),
    do: cert |> Map.get(:signatures, []) |> Enum.map(& &1["by"]) |> Enum.uniq() |> length()

  defp expired?(cert, now) do
    case cert[:expires_at] do
      %DateTime{} = at -> DateTime.compare(now, at) != :lt
      _none -> false
    end
  end

  # --- the statement -------------------------------------------------------------------

  @doc """
  The in-toto statement of a signed certification (see the moduledoc). `opts`:
  `verifier` (the URI of the host that verified, required), `resource_uri`
  (the source tree's URI, required), `time` (a `DateTime`, default now),
  `version` (the host's version map, default `%{}`). Refused unless the
  certification is `signed`.
  """
  @spec statement(certification(), keyword()) :: {:ok, map()} | {:error, String.t()}
  def statement(cert, opts) do
    candidate = Review.json(cert.candidate)
    cert = %{cert | candidate: candidate}
    time = Keyword.get(opts, :time, DateTime.utc_now())

    case status(cert, time) do
      "signed" ->
        with {:ok, _waived} <-
               certifiable(candidate, cert[:decisions] || [], cert[:waivers] || []) do
          {:ok, cert |> build_statement(opts, time) |> Jason.encode!() |> Jason.decode!()}
        else
          {:blocked, reasons} -> {:error, "it cannot be certified: " <> Enum.join(reasons, "; ")}
          {:error, _} = error -> error
        end

      other ->
        {:error, "the certification is #{other}, not signed"}
    end
  end

  defp build_statement(cert, opts, time) do
    candidate = cert.candidate
    decisions = cert[:decisions] || []
    waivers = cert[:waivers] || []
    content = content(candidate, decisions, waivers)
    items = Map.new(Review.items(candidate), &{&1["id"], &1})
    judge = get_in(candidate, ["versions", "judge"]) || %{}

    %{
      "_type" => @statement_type,
      "subject" => [
        %{
          "name" => Keyword.fetch!(opts, :resource_uri),
          "digest" => %{
            "gitCommit" => candidate["tree"]["commit"],
            "gitTree" => candidate["tree"]["id"]
          }
        }
      ],
      "predicateType" => @predicate_type,
      "predicate" => %{
        "verifier" => %{
          "id" => Keyword.fetch!(opts, :verifier),
          "version" => Map.merge(Keyword.get(opts, :version, %{}), %{"ash_acceptance" => vsn()})
        },
        "timeVerified" => DateTime.to_iso8601(time),
        "resourceUri" => Keyword.fetch!(opts, :resource_uri),
        "policy" => %{"uri" => @policy_uri, "digest" => %{"sha256" => criteria_digest(candidate)}},
        "inputAttestations" => input_attestations(candidate),
        "verificationResult" => "PASSED",
        "verifiedLevels" => [@level],
        "certification" => %{
          "format" => @content_format,
          "candidate" => candidate["digest"],
          "tree" => candidate["tree"],
          "signingDigest" => sha256(content),
          "author" => cert[:author],
          "approvers" =>
            cert
            |> Map.get(:signatures, [])
            |> Enum.map(&%{"id" => &1["by"], "signedAt" => &1["at"]})
            |> Enum.sort_by(& &1["id"]),
          "decisions" =>
            Enum.map(content["decisions"], fn d ->
              Map.put(d, "criterion", get_in(items, [d["item"], "criterion"]))
            end),
          "waivers" => content["waivers"],
          "criteria" =>
            candidate
            |> Review.effective(decisions)
            |> Enum.map(&Map.take(&1, ["id", "version", "hash", "candidate_verdict", "verdict"])),
          "attestations" => attestations(candidate),
          "evidence" => Candidate.evidence(candidate),
          "versions" => %{
            "models" => judge["components"],
            "prompts" => judge["prompts"],
            "bandTable" => judge["band_table"],
            "bandTableCertification" => judge["band_table_certification"],
            "candidate" => Map.delete(candidate["versions"] || %{}, "judge")
          }
        }
      }
    }
  end

  # Every criterion a person attested: who, when, and the version and wording
  # they attested — `AshAcceptance.Compile`'s attested prose and its declared
  # `attested` criteria alike. Both carry the attestation on the candidate's
  # criterion.
  defp attestations(candidate) do
    for %{"verdict" => "attested", "attestation" => %{} = a} = c <- candidate["criteria"] do
      %{
        "criterion" => c["id"],
        "version" => a["version"],
        "wording_hash" => a["wording_hash"],
        "by" => a["by"],
        "at" => a["at"]
      }
    end
    |> Enum.sort_by(& &1["criterion"])
  end

  defp input_attestations(candidate) do
    [%{"uri" => "ash_acceptance:candidate", "digest" => %{"sha256" => candidate["digest"]}}] ++
      (candidate["runs"]
       |> Enum.map(&run_attestation/1)
       |> Enum.sort_by(& &1["uri"]))
  end

  defp run_attestation(%{"kind" => "agent"} = run),
    do: %{
      "uri" => "ash_acceptance:agent_run/#{run["agent"]}/#{run["run_id"]}",
      "digest" => %{"sha256" => run["record_sha256"]}
    }

  defp run_attestation(%{"kind" => "evidence_record"} = record),
    do: %{
      "uri" => AshAcceptance.EvidenceRecord.uri(record),
      "digest" => %{"sha256" => record["record_sha256"]}
    }

  defp run_attestation(run),
    do: %{
      "uri" => "ash_journeys:run/#{run["run_id"]}/#{run["journey"]}/#{run["locale"]}",
      "digest" => %{"sha256" => run["manifest_sha256"]}
    }

  defp criteria_digest(candidate) do
    candidate["criteria"]
    |> Enum.map(&Map.take(&1, ["id", "version", "hash"]))
    |> Enum.sort_by(& &1["id"])
    |> sha256()
  end

  @doc "The SHA-256 of a statement's canonical JSON."
  @spec statement_digest(map()) :: String.t()
  def statement_digest(statement), do: sha256(statement)

  @doc """
  Verifies `statement` against `certification` as stored: the candidate
  verifies; the subject is its tree; its candidate and run digests are the
  candidate's; every evidence digest is the candidate's (none missing, none
  added, none changed); its decisions, waivers and signing digest are the
  stored ones, and every stored signature binds that digest; its attested
  prose criteria and their attesters are the candidate's; there are at
  least two distinct approvers, none of them the author; and it names the
  candidate's model, prompt and band-table versions and the band table's
  certification. `opts`: `manifests`, a
  map of run uri (as in `inputAttestations`) to the SHA-256 of the manifest
  the host stores (for an agent run, of its record, `AshAcceptance.AgentRun.digest/1`;
  for an evidence record, `AshAcceptance.EvidenceRecord.digest/1` of the record
  as the host holds it now, so a record changed since the compile fails),
  checked when given.

  Returns `:ok` or `{:error, reasons}`.
  """
  @spec verify_statement(map(), certification(), keyword()) :: :ok | {:error, [String.t()]}
  def verify_statement(statement, cert, opts \\ []) do
    candidate = Review.json(cert.candidate)

    case verified(candidate) do
      {:error, reason} -> {:error, [reason]}
      :ok -> statement_problems(statement, %{cert | candidate: candidate}, opts)
    end
  end

  defp statement_problems(statement, cert, opts) do
    candidate = cert.candidate
    p = statement["predicate"] || %{}
    c = p["certification"] || %{}
    decisions = cert[:decisions] || []
    waivers = cert[:waivers] || []
    content = content(candidate, decisions, waivers)
    digest = sha256(content)
    judge = get_in(candidate, ["versions", "judge"]) || %{}
    approvers = Enum.map(c["approvers"] || [], & &1["id"])

    attested =
      Map.new(p["inputAttestations"] || [], &{&1["uri"], get_in(&1, ["digest", "sha256"])})

    expected = Map.new(input_attestations(candidate), &{&1["uri"], &1["digest"]["sha256"]})

    problems = [
      {statement["_type"] != @statement_type, "it is not an in-toto Statement v1"},
      {statement["predicateType"] != @predicate_type,
       "its predicate is not a verification summary"},
      {p["verificationResult"] != "PASSED", "its verification result is not PASSED"},
      {get_in(statement, ["subject", Access.at(0), "digest"]) !=
         %{"gitCommit" => candidate["tree"]["commit"], "gitTree" => candidate["tree"]["id"]},
       "its subject is not the candidate's tree"},
      {c["candidate"] != candidate["digest"] or c["tree"] != candidate["tree"],
       "it names another candidate"},
      {attested != expected, "its input attestations are not the candidate and the runs it used"},
      {c["evidence"] != Candidate.evidence(candidate),
       "its evidence digests are not the candidate's"},
      {Enum.map(c["decisions"] || [], &Map.delete(&1, "criterion")) != content["decisions"],
       "its decisions are not the recorded ones"},
      {c["waivers"] != content["waivers"], "its waivers are not the recorded ones"},
      # A statement written before attested prose existed has no `attestations`;
      # its candidate cannot have any either.
      {Map.get(c, "attestations", []) != attestations(candidate),
       "its attestations are not the candidate's attested criteria"},
      {c["signingDigest"] != digest, "its signing digest is not the digest of what was signed"},
      {Enum.any?(cert[:signatures] || [], &(&1["signing_digest"] != digest)) or
         Enum.sort(approvers) != Enum.sort(Enum.map(cert[:signatures] || [], & &1["by"])),
       "its approvers are not the recorded signatures"},
      {length(Enum.uniq(approvers)) < @required or
         length(Enum.uniq(approvers)) != length(approvers),
       "it needs #{@required} distinct approvers"},
      {c["author"] != cert[:author] or cert[:author] in approvers,
       "the author is not named, or approved their own run"},
      {get_in(c, ["versions", "models"]) != judge["components"] or
         get_in(c, ["versions", "prompts"]) != judge["prompts"] or
         get_in(c, ["versions", "bandTable"]) != judge["band_table"],
       "it does not name the candidate's model, prompt and band-table versions"},
      # A statement written before the certification was recorded has none; its
      # candidate cannot have one either.
      {get_in(c, ["versions", "bandTableCertification"]) != judge["band_table_certification"],
       "it does not name who certified the candidate's band table, or what they certified"}
    ]

    manifests =
      case opts[:manifests] do
        nil ->
          []

        stored ->
          for {uri, sha} <- expected,
              String.starts_with?(uri, [
                "ash_journeys:run/",
                "ash_acceptance:agent_run/",
                "ash_acceptance:evidence_record/"
              ]),
              stored[uri] != sha,
              do: "the manifest of #{uri} is not the one the evidence store holds"
      end

    case for({true, reason} <- problems, do: reason) ++ manifests do
      [] -> :ok
      reasons -> {:error, reasons}
    end
  end

  # --- the gate --------------------------------------------------------------------

  @doc """
  The release gate for a deploy of `tree` (a full commit SHA, or `%{"commit",
  "id"}`): `cert` is the certification the host found for it, or `nil`.
  `opts`: `now`, and `manifests` (see `verify_statement/3`).

  `{:ok, summary}` only when `cert` certifies exactly that tree, is `signed`
  (two valid signatures, not expired, not revoked), and its statement verifies.
  Otherwise `{:refused, reasons}`; no certification is a refusal.
  """
  @spec gate(certification() | nil, String.t() | map(), keyword()) ::
          {:ok, map()} | {:refused, [String.t()]}
  def gate(cert, tree, opts \\ [])

  def gate(nil, tree, _opts),
    do: {:refused, ["no certification is recorded for tree #{commit(tree)}"]}

  def gate(cert, tree, opts) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    candidate = Review.json(cert.candidate)
    cert = %{cert | candidate: candidate}
    certified = candidate["tree"] || %{}

    cond do
      not same_tree?(certified, tree) ->
        {:refused, ["the certification is for tree #{certified["commit"]}, not #{commit(tree)}"]}

      (state = status(cert, now)) != "signed" ->
        {:refused, ["the certification is #{state}#{state_detail(state, cert)}"]}

      is_nil(cert[:statement]) ->
        {:refused, ["the signed certification has no statement"]}

      true ->
        with :ok <- verify_statement(cert.statement, cert, opts),
             {:ok, _waived} <-
               certifiable(candidate, cert[:decisions] || [], cert[:waivers] || []) do
          {:ok,
           %{
             "tree" => certified,
             "candidate" => candidate["digest"],
             "statement" => statement_digest(cert.statement),
             "approvers" => Enum.map(cert[:signatures] || [], & &1["by"]) |> Enum.sort(),
             "waived" => Enum.map(cert[:waivers] || [], & &1["criterion"]) |> Enum.sort()
           }}
        else
          {:error, reasons} when is_list(reasons) -> {:refused, reasons}
          {:error, reason} -> {:refused, [reason]}
          {:blocked, reasons} -> {:refused, reasons}
        end
    end
  end

  defp same_tree?(certified, tree) when is_binary(tree),
    do: full_sha?(tree) and certified["commit"] == tree

  defp same_tree?(certified, %{} = tree) do
    commit = tree["commit"] || tree[:commit]
    id = tree["id"] || tree[:id]
    full_sha?(commit) and certified["commit"] == commit and (is_nil(id) or certified["id"] == id)
  end

  defp same_tree?(_certified, _tree), do: false

  defp full_sha?(sha), do: is_binary(sha) and sha =~ ~r/\A[0-9a-f]{40}\z/

  defp commit(tree) when is_binary(tree), do: tree
  defp commit(%{} = tree), do: tree["commit"] || tree[:commit]
  defp commit(tree), do: inspect(tree)

  defp state_detail("revoked", cert), do: ": #{cert.revoked["reason"]}"
  defp state_detail("expired", cert), do: " since #{DateTime.to_iso8601(cert.expires_at)}"

  defp state_detail("invalidated", _cert),
    do: ": what was signed changed, so its signatures no longer match"

  defp state_detail(_state, cert),
    do: " (#{length(cert[:signatures] || [])} of #{@required} signatures)"

  # --- helpers ---------------------------------------------------------------------------

  defp verified(candidate) do
    cond do
      (candidate["format"] || 1) < 2 ->
        {:error, "the candidate carries no evidence atoms (format #{candidate["format"] || 1})"}

      true ->
        Candidate.verify(candidate)
    end
  end

  defp waiver_map(waivers), do: Map.new(waivers, &{&1["criterion"], &1})

  defp sha256(data),
    do:
      data
      |> Jason.encode!()
      |> Jason.decode!()
      |> AshJourneys.Ir.canonical_json()
      |> EvAtom.sha256()

  defp vsn, do: to_string(Application.spec(:ash_acceptance, :vsn) || "dev")
end
