defmodule AshAcceptance.CertificationTest do
  @moduledoc """
  Review items, decisions, waivers, two signatures, the statement and the
  release gate, over candidates the compiler built from the fixture runs. Every
  refusal in the certification contract has a test here.
  """

  use ExUnit.Case, async: true

  import AshAcceptance.Test.Evidence

  alias AshAcceptance.{Bands, Candidate, Certification, Compile, Judge, Review}
  alias AshAcceptance.Test.StubJudge

  @world AshAcceptance.Test.EvidenceWorld
  @author "author-1"
  @opts [
    verifier: "https://example.test/acceptance",
    resource_uri: "git+https://example.test/app"
  ]

  defp judge(overrides \\ []) do
    {:ok, judge} = Judge.load(StubJudge.config(Keyword.put(overrides, :ledger, pid: self())))
    judge
  end

  defp compile(runs, opts \\ []) do
    {:ok, candidate} =
      Compile.run(
        Keyword.get(opts, :declared, declared()),
        journeys(),
        runs,
        Keyword.merge(
          [tree: tree(), judge: judge(), world: @world],
          Keyword.delete(opts, :declared)
        )
      )

    Review.json(candidate)
  end

  # AC-1 and AC-2 met, AC-3 review (judged, in French), AC-4 attested.
  defp reviewable, do: compile([revoke("en"), revoke("fr")], attestations: attested())
  # The same, with AC-4 insufficient: no attestation.
  defp unattested, do: compile([revoke("en"), revoke("fr")])
  # AC-3 not met: a French run shows English.
  defp contradicted,
    do:
      compile([revoke("fr"), browse("fr", ~s(- heading "People" [level=1]))],
        attestations: attested()
      )

  defp attested, do: %{"OFF-1/AC-4" => attested_entry()}

  defp seen(c), do: %{"candidate" => c["digest"], "tree" => c["tree"]["id"]}

  defp decision(item, value, by \\ "qa-1"),
    do: %{
      "item" => item["id"],
      "item_digest" => item["digest"],
      "decision" => value,
      "by" => by,
      "reason" => "read the figure"
    }

  defp decide_all(c, value \\ "supports"), do: Enum.map(Review.items(c), &decision(&1, value))

  # The candidate as someone who rewrote it and re-hashed it would leave it.
  defp rehash(json) do
    digest =
      json
      |> Map.delete("digest")
      |> Jason.encode!()
      |> Jason.decode!()
      |> AshJourneys.Ir.canonical_json()
      |> AshAcceptance.Evidence.Atom.sha256()

    Map.put(json, "digest", digest)
  end

  defp update_criterion(c, id, fun),
    do: %{c | "criteria" => Enum.map(c["criteria"], &if(&1["id"] == id, do: fun.(&1), else: &1))}

  defp sign(cert, by) do
    {:ok, sig} =
      Certification.check_signature(cert.candidate, by,
        qa?: true,
        author: cert.author,
        decisions: cert.decisions,
        waivers: cert.waivers,
        signatures: cert.signatures
      )

    %{cert | signatures: cert.signatures ++ [Map.put(sig, "at", "2026-12-03T10:00:00Z")]}
  end

  defp cert(c, decisions, waivers \\ []),
    do: %{
      candidate: c,
      decisions: decisions,
      waivers: waivers,
      signatures: [],
      author: @author,
      statement: nil,
      revoked: nil,
      expires_at: ~U[2027-01-03 00:00:00Z]
    }

  defp signed(c \\ reviewable()) do
    cert = c |> cert(decide_all(c)) |> sign("qa-1") |> sign("qa-2")

    {:ok, statement} =
      Certification.statement(cert, Keyword.put(@opts, :time, ~U[2026-12-03 11:00:00Z]))

    %{cert | statement: statement}
  end

  describe "the candidate carries its evidence atoms" do
    test "every evidence digest is an atom it carries, and each atom hashes to its digest" do
      c = reviewable()
      assert c["format"] == 2
      assert Candidate.verify(c) == :ok
      evidence = Candidate.evidence(c)
      assert map_size(evidence) > 0
      assert Enum.all?(evidence, fn {id, d} -> c["atoms"][id]["digest"] == d end)
    end

    test "a changed atom, or evidence naming another digest, fails verification" do
      c = reviewable()
      {id, _} = c["atoms"] |> Enum.sort() |> hd()

      tampered = rehash(put_in(c, ["atoms", id, "text"], "something else"))
      assert {:error, msg} = Candidate.verify(tampered)
      assert msg =~ "does not hash to its digest"

      c2 =
        update_criterion(c, "OFF-1/AC-1", fn ac ->
          %{
            ac
            | "evidence" =>
                Map.new(ac["evidence"], fn {k, _} -> {k, String.duplicate("0", 64)} end)
          }
        end)

      assert {:error, msg} = Candidate.verify(rehash(c2))
      assert msg =~ "not the atom the candidate carries"
    end
  end

  describe "review items" do
    test "a judged result no band admitted is an item, per locale, with its evidence digests" do
      c = reviewable()
      items = Review.items(c)
      assert [%{"locale" => "fr"}] = items

      for i <- items do
        assert i["criterion"] == "OFF-1/AC-3"
        assert i["kind"] == "judged"
        assert i["model_verdict"] == "supports"
        assert i["band"] == "review"
        assert is_binary(i["reason"])
        assert i["cited"] != []
        assert i["id"] =~ ~r/^R[0-9a-f]{12}$/
        assert Enum.all?(i["cited"], &Map.has_key?(i["evidence"], &1))
        assert Enum.all?(i["evidence"], fn {id, d} -> c["atoms"][id]["digest"] == d end)
        assert Review.intact?(i)
      end

      # The same candidate gives the same ids and digests.
      assert Review.items(reviewable()) == items
    end

    test "under a certified band table the admitted result is no item" do
      table = %Bands{
        version: "bt-1",
        certified_by: "qa lead",
        family: "stub",
        min_confidence: 0.5
      }

      c = compile([revoke("en"), revoke("fr")], judge: judge(settings: [band_table: table]))
      assert Review.items(c) == []
    end

    test "a contradiction the search found and no band admitted is an item" do
      contradicts = fn text ->
        if text =~ "Actif", do: {"contradicts", 0.95}, else: {"supports", 0.9}
      end

      verdict = fn %{"shortlist" => [first | _]} ->
        if first.text =~ "Actif",
          do: %{verdict: "contradicts", reason: "dana is still active", cited_ids: [first.id]},
          else: %{verdict: "supports", reason: "ok", cited_ids: [first.id]}
      end

      c =
        compile([revoke("en"), revoke("fr")],
          judge: judge(decider: [decide: contradicts], verdicter: [verdict: verdict])
        )

      assert Enum.any?(
               Review.items(c),
               &(&1["kind"] == "contradiction" and &1["criterion"] == "OFF-1/AC-1")
             )

      # Confirming the contradiction makes the criterion not met.
      decisions =
        for i <- Review.items(c),
            do: decision(i, if(i["kind"] == "contradiction", do: "contradicts", else: "supports"))

      ac1 = c |> Review.effective(decisions) |> Enum.find(&(&1["id"] == "OFF-1/AC-1"))
      assert ac1["verdict"] == "not_met"
    end

    test "every result of a prose criterion is an item" do
      prose = [
        %{
          "id" => "IMP-1/AC-1",
          "version" => 1,
          "wording" => "The list is in French.",
          "locales" => ["fr"]
        }
      ]

      c = compile([revoke("fr")], prose: prose)

      assert [%{"criterion" => "IMP-1/AC-1", "locale" => "fr"}] =
               Enum.filter(Review.items(c), &(&1["kind"] == "prose"))
    end
  end

  describe "effective verdicts" do
    test "a model's supports is never met without a person's decision" do
      c = reviewable()
      ac3 = c |> Review.effective([]) |> Enum.find(&(&1["id"] == "OFF-1/AC-3"))
      assert ac3["candidate_verdict"] == "review"
      assert ac3["verdict"] == "insufficient"
      assert length(ac3["undecided"]) == 1
    end

    test "all supports is met; one contradicts is not met; one insufficient is insufficient" do
      c = reviewable()

      verdict = fn ds ->
        c |> Review.effective(ds) |> Enum.find(&(&1["id"] == "OFF-1/AC-3")) |> Map.get("verdict")
      end

      [fr] = Review.items(c)

      assert verdict.(decide_all(c)) == "met"
      assert verdict.([decision(fr, "contradicts")]) == "not_met"
      assert verdict.([decision(fr, "insufficient")]) == "insufficient"
    end

    test "a decision on other evidence than the item's does not count" do
      c = reviewable()
      decisions = Enum.map(decide_all(c), &Map.put(&1, "item_digest", String.duplicate("a", 64)))
      ac3 = c |> Review.effective(decisions) |> Enum.find(&(&1["id"] == "OFF-1/AC-3"))
      assert ac3["verdict"] == "insufficient"
    end

    test "a decision never lifts not met" do
      c = contradicted()
      ac3 = c |> Review.effective(decide_all(c)) |> Enum.find(&(&1["id"] == "OFF-1/AC-3"))
      assert ac3["candidate_verdict"] == "not_met"
      assert ac3["verdict"] == "not_met"
    end
  end

  describe "decisions" do
    setup do
      c = reviewable()
      %{c: c, item: hd(Review.items(c))}
    end

    test "a QA person's decision on the item they were shown is accepted", %{c: c, item: item} do
      assert :ok = Review.check_decision(c, decision(item, "supports"), qa?: true, seen: seen(c))
    end

    test "is refused for anyone without the QA role", %{c: c, item: item} do
      assert {:refused, msg} =
               Review.check_decision(c, decision(item, "supports"), qa?: false, seen: seen(c))

      assert msg =~ "QA role"
    end

    test "is refused on a stale candidate: another candidate, or the tree changed", %{
      c: c,
      item: item
    } do
      for stale <- [
            %{seen(c) | "candidate" => String.duplicate("b", 64)},
            %{seen(c) | "tree" => String.duplicate("c", 40)}
          ] do
        assert {:refused, msg} =
                 Review.check_decision(c, decision(item, "supports"), qa?: true, seen: stale)

        assert msg =~ "stale"
      end
    end

    test "is refused when the item's evidence is not what was decided on", %{c: c, item: item} do
      d = %{decision(item, "supports") | "item_digest" => String.duplicate("d", 64)}
      assert {:refused, msg} = Review.check_decision(c, d, qa?: true, seen: seen(c))
      assert msg =~ "evidence"
    end

    test "is refused for an unknown item, an unknown answer, no author, or a second decision", %{
      c: c,
      item: item
    } do
      assert {:refused, _} =
               Review.check_decision(c, %{decision(item, "supports") | "item" => "R000000000000"},
                 qa?: true,
                 seen: seen(c)
               )

      assert {:refused, _} =
               Review.check_decision(c, decision(item, "met"), qa?: true, seen: seen(c))

      assert {:refused, _} =
               Review.check_decision(c, decision(item, "supports", ""), qa?: true, seen: seen(c))

      assert {:refused, msg} =
               Review.check_decision(c, decision(item, "supports"),
                 qa?: true,
                 seen: seen(c),
                 decided: [decision(item, "supports")]
               )

      assert msg =~ "already decided"
    end

    test "is refused once signing has started", %{c: c, item: item} do
      assert {:refused, msg} =
               Review.check_decision(c, decision(item, "supports"),
                 qa?: true,
                 seen: seen(c),
                 signatures: [%{"by" => "qa-1"}]
               )

      assert msg =~ "signing has started"
    end

    test "is refused on a candidate that does not verify", %{c: c, item: item} do
      tampered = update_criterion(c, "OFF-1/AC-1", &Map.put(&1, "verdict", "not_met"))

      assert {:refused, msg} =
               Review.check_decision(tampered, decision(item, "supports"),
                 qa?: true,
                 seen: seen(c)
               )

      assert msg =~ "does not verify"
    end
  end

  describe "waivers" do
    defp waiver(
           reason \\ "it is attested on paper, filed with the release",
           criterion \\ "OFF-1/AC-4"
         ),
         do: %{"criterion" => criterion, "reason" => reason, "by" => "qa-1"}

    test "an insufficient criterion can be waived with a written reason" do
      assert :ok = Certification.check_waiver(unattested(), waiver(), qa?: true)
    end

    test "is refused without a written reason" do
      for reason <- [nil, "", "   "] do
        assert {:refused, msg} =
                 Certification.check_waiver(unattested(), waiver(reason), qa?: true)

        assert msg =~ "written reason"
      end
    end

    test "can never be applied to not met" do
      assert {:refused, msg} =
               Certification.check_waiver(contradicted(), waiver("x", "OFF-1/AC-3"), qa?: true)

      assert msg =~ "cannot be applied to not met"
    end

    test "is refused for met and for review, which a person decides instead" do
      c = reviewable()
      assert {:refused, msg} = Certification.check_waiver(c, waiver("x", "OFF-1/AC-1"), qa?: true)
      assert msg =~ "only an insufficient criterion"
      # AC-3 is effectively insufficient until decided, and may then be waived;
      # once its items are decided supports it is met and may not.
      assert {:refused, _} =
               Certification.check_waiver(c, waiver("x", "OFF-1/AC-3"),
                 qa?: true,
                 decisions: decide_all(c)
               )
    end

    test "is refused for an unknown criterion, without the QA role, once signing started, or twice" do
      c = unattested()
      assert {:refused, _} = Certification.check_waiver(c, waiver("x", "NOPE-1/AC-1"), qa?: true)
      assert {:refused, msg} = Certification.check_waiver(c, waiver(), qa?: false)
      assert msg =~ "QA role"

      assert {:refused, msg} =
               Certification.check_waiver(c, waiver(), qa?: true, signatures: [%{"by" => "qa-1"}])

      assert msg =~ "signing has started"

      assert {:refused, msg} =
               Certification.check_waiver(c, waiver(), qa?: true, waivers: [waiver()])

      assert msg =~ "already waived"
    end
  end

  describe "signing" do
    test "two distinct QA people sign; the state goes in review, signing, signed" do
      c = reviewable()
      cert = cert(c, decide_all(c))
      assert Certification.status(cert) == "in_review"
      cert = sign(cert, "qa-1")
      assert Certification.status(cert) == "signing"
      cert = sign(cert, "qa-2")
      assert Certification.status(cert, ~U[2026-12-04 00:00:00Z]) == "signed"
      assert Certification.status(cert, ~U[2027-01-03 00:00:00Z]) == "expired"
      assert Certification.status(%{cert | revoked: %{"reason" => "a bad run"}}) == "revoked"
    end

    test "is refused for one person signing twice, the author, anyone without the QA role, and a third signer" do
      c = reviewable()
      cert = c |> cert(decide_all(c)) |> sign("qa-1")

      check = fn by, extra ->
        Certification.check_signature(
          c,
          by,
          Keyword.merge(
            [qa?: true, author: @author, decisions: cert.decisions, signatures: cert.signatures],
            extra
          )
        )
      end

      assert {:refused, msg} = check.("qa-1", [])
      assert msg =~ "two different people"
      assert {:refused, msg} = check.(@author, [])
      assert msg =~ "triggered"
      assert {:refused, msg} = check.("qa-2", qa?: false)
      assert msg =~ "QA role"

      cert = sign(cert, "qa-2")
      assert {:refused, msg} = check.("qa-3", signatures: cert.signatures)
      assert msg =~ "already signed"
    end

    test "a candidate with a not met criterion cannot be signed" do
      c = contradicted()

      assert {:refused, msg} =
               Certification.check_signature(c, "qa-1",
                 qa?: true,
                 author: @author,
                 decisions: decide_all(c)
               )

      assert msg =~ "OFF-1/AC-3 is not_met"
    end

    test "an insufficient criterion blocks signing until it is waived with a written reason" do
      c = unattested()
      decisions = decide_all(c)

      assert {:refused, msg} =
               Certification.check_signature(c, "qa-1",
                 qa?: true,
                 author: @author,
                 decisions: decisions
               )

      assert msg =~ "OFF-1/AC-4 is insufficient"

      blank = %{"criterion" => "OFF-1/AC-4", "reason" => " ", "by" => "qa-1"}

      assert {:refused, _} =
               Certification.check_signature(c, "qa-1",
                 qa?: true,
                 author: @author,
                 decisions: decisions,
                 waivers: [blank]
               )

      written = %{blank | "reason" => "attested on paper"}

      assert {:ok, _} =
               Certification.check_signature(c, "qa-1",
                 qa?: true,
                 author: @author,
                 decisions: decisions,
                 waivers: [written]
               )
    end

    test "an undecided review item blocks signing" do
      c = reviewable()

      assert {:refused, msg} =
               Certification.check_signature(c, "qa-1", qa?: true, author: @author)

      assert msg =~ "is not decided"
    end

    test "an unreachable criterion blocks signing" do
      c =
        compile([revoke("fr")],
          declared:
            declared([AshAcceptance.Test.OffboardingSpec, AshAcceptance.Test.UnreachableSpec])
        )

      assert Enum.any?(c["criteria"], &(&1["verdict"] == "unreachable"))

      assert {:refused, msg} =
               Certification.check_signature(c, "qa-1",
                 qa?: true,
                 author: @author,
                 decisions: decide_all(c)
               )

      assert msg =~ "unreachable"
    end

    test "a format 1 candidate, without evidence atoms, cannot be signed" do
      c = reviewable() |> Map.put("format", 1) |> Map.delete("atoms") |> rehash()
      assert Candidate.verify(c) == :ok

      assert {:refused, msg} =
               Certification.check_signature(c, "qa-1",
                 qa?: true,
                 author: @author,
                 decisions: decide_all(c)
               )

      assert msg =~ "no evidence atoms"
    end
  end

  describe "immutable once signing starts" do
    setup do
      c = reviewable()
      %{cert: c |> cert(decide_all(c)) |> sign("qa-1")}
    end

    test "every signature binds what was signed", %{cert: cert} do
      assert Certification.signatures_valid?(cert)
    end

    test "a changed verdict, evidence digest, model or band-table version invalidates the signatures",
         %{cert: cert} do
      c = cert.candidate
      {atom_id, _} = c["atoms"] |> Enum.sort() |> hd()

      changes = %{
        verdict: update_criterion(c, "OFF-1/AC-1", &Map.put(&1, "verdict", "review")),
        evidence:
          c
          |> put_in(["atoms", atom_id, "text"], "else")
          |> then(fn c ->
            put_in(
              c,
              ["atoms", atom_id, "digest"],
              AshAcceptance.Evidence.Atom.json_digest(c["atoms"][atom_id])
            )
          end)
          |> then(fn c ->
            d = c["atoms"][atom_id]["digest"]

            %{
              c
              | "criteria" =>
                  Enum.map(c["criteria"], fn cr ->
                    if Map.has_key?(cr["evidence"] || %{}, atom_id),
                      do: put_in(cr, ["evidence", atom_id], d),
                      else: cr
                  end)
            }
          end),
        model:
          put_in(c, ["versions", "judge", "components", "decider", "model"], "another-model"),
        band_table: put_in(c, ["versions", "judge", "band_table"], "bt-forged"),
        min_confidence:
          put_in(c, ["versions", "judge", "band_table_certification"], %{
            "version" => "bt-1",
            "min_confidence" => 0.1
          })
      }

      for {what, changed} <- changes do
        # Unhashed, the candidate no longer verifies; re-hashed, it is another candidate.
        for candidate <- [changed, rehash(changed)] do
          tampered = %{cert | candidate: candidate}
          refute Certification.signatures_valid?(tampered), "#{what} did not invalidate"
          assert Certification.status(tampered) == "invalidated"

          assert {:refused, msg} =
                   Certification.check_signature(candidate, "qa-2",
                     qa?: true,
                     author: @author,
                     decisions: cert.decisions,
                     signatures: cert.signatures
                   )

          assert msg =~ ~r/changed after signing started|does not hash/
        end
      end
    end

    test "a decision or waiver added after the first signature invalidates them", %{cert: cert} do
      [first | rest] = cert.decisions
      changed = %{cert | decisions: [%{first | "decision" => "insufficient"} | rest]}
      assert Certification.status(changed) == "invalidated"

      waived = %{
        cert
        | waivers: [%{"criterion" => "OFF-1/AC-4", "reason" => "x", "by" => "qa-1"}]
      }

      assert Certification.status(waived) == "invalidated"
    end
  end

  describe "the statement" do
    test "is an in-toto statement, a SLSA verification summary, over the candidate's evidence digests" do
      cert = signed()
      s = cert.statement
      assert s["_type"] == "https://in-toto.io/Statement/v1"
      assert s["predicateType"] == "https://slsa.dev/verification_summary/v1"
      assert [%{"digest" => %{"gitCommit" => commit, "gitTree" => tree_id}}] = s["subject"]
      assert commit == tree().commit and tree_id == tree().id

      p = s["predicate"]
      assert p["verificationResult"] == "PASSED"
      c = p["certification"]
      assert c["evidence"] == Candidate.evidence(cert.candidate)
      assert Enum.map(c["approvers"], & &1["id"]) == ["qa-1", "qa-2"]
      assert c["author"] == @author
      assert c["candidate"] == cert.candidate["digest"]

      # The declared attested criterion's attester is listed, bound to the
      # version and wording the person attested.
      assert [
               %{
                 "criterion" => "OFF-1/AC-4",
                 "by" => "qa",
                 "at" => "2026-12-01T09:00:00Z",
                 "version" => 1,
                 "wording_hash" => wordhash
               }
             ] = c["attestations"]

      assert wordhash ==
               Compile.wording_hash(declared()["OFF-1/AC-4"].ir["wording"])

      assert %{"ash_acceptance:candidate" => _} =
               Map.new(p["inputAttestations"], &{&1["uri"], &1["digest"]["sha256"]})

      # It names the model, prompt and band-table versions.
      judge = cert.candidate["versions"]["judge"]
      assert c["versions"]["models"] == judge["components"]
      assert c["versions"]["models"]["verdicter"]["model"] == "stub"
      assert c["versions"]["prompts"] == judge["prompts"]
      assert Map.has_key?(c["versions"], "bandTable")

      assert :ok = Certification.verify_statement(s, cert)
    end

    test "names the band table its judged results were admitted under, and who certified it" do
      table = %Bands{
        version: "bt-9",
        certified_by: "Hari (hsubramaniam)",
        certified_at: "2026-12-18T10:00:00Z",
        family: "stub",
        min_confidence: 0.5
      }

      c =
        compile([revoke("en"), revoke("fr")],
          attestations: attested(),
          judge: judge(settings: [band_table: table])
        )

      cert = c |> cert(decide_all(c)) |> sign("qa-1") |> sign("qa-2")
      {:ok, s} = Certification.statement(cert, @opts)
      versions = s["predicate"]["certification"]["versions"]
      assert versions["bandTable"] == "bt-9"

      assert versions["bandTableCertification"] == %{
               "version" => "bt-9",
               "certified_by" => "Hari (hsubramaniam)",
               "certified_at" => "2026-12-18T10:00:00Z",
               "family" => "stub",
               "min_confidence" => 0.5
             }

      assert :ok = Certification.verify_statement(s, cert)

      for tampered <- [
            put_in(
              s,
              [
                "predicate",
                "certification",
                "versions",
                "bandTableCertification",
                "certified_by"
              ],
              "someone else"
            ),
            # The minimum confidence is part of what was signed.
            put_in(
              s,
              [
                "predicate",
                "certification",
                "versions",
                "bandTableCertification",
                "min_confidence"
              ],
              0.4
            ),
            update_in(
              s,
              ["predicate", "certification", "versions"],
              &Map.delete(&1, "bandTableCertification")
            )
          ] do
        assert {:error, reasons} = Certification.verify_statement(tampered, cert)
        assert Enum.any?(reasons, &(&1 =~ "who certified the candidate's band table"))
      end
    end

    test "records each waiver by criterion, reason and its author" do
      c = unattested()
      waiver = %{"criterion" => "OFF-1/AC-4", "reason" => "attested on paper", "by" => "qa-1"}
      cert = c |> cert(decide_all(c), [waiver]) |> sign("qa-1") |> sign("qa-2")
      {:ok, s} = Certification.statement(cert, @opts)
      assert s["predicate"]["certification"]["waivers"] == [waiver]
      assert :ok = Certification.verify_statement(s, cert)
    end

    test "a tampered digest fails verification" do
      cert = signed()
      [{atom_id, _} | _] = Enum.sort(cert.statement["predicate"]["certification"]["evidence"])

      for path <- [
            ["predicate", "certification", "evidence", atom_id],
            ["predicate", "certification", "candidate"],
            ["predicate", "certification", "signingDigest"],
            ["subject", Access.at(0), "digest", "gitCommit"]
          ] do
        tampered = put_in(cert.statement, path, String.duplicate("e", 64))
        assert {:error, [_ | _]} = Certification.verify_statement(tampered, cert), inspect(path)
      end

      dropped =
        update_in(
          cert.statement,
          ["predicate", "certification", "waivers"],
          &[%{"criterion" => "OFF-1/AC-2", "reason" => "x", "by" => "qa-1"} | &1]
        )

      assert {:error, reasons} = Certification.verify_statement(dropped, cert)
      assert Enum.any?(reasons, &(&1 =~ "waivers"))
    end

    test "a stored manifest that differs from a run's digest fails verification" do
      cert = signed()

      manifests =
        for %{"uri" => "ash_journeys:" <> _ = uri} <-
              cert.statement["predicate"]["inputAttestations"],
            into: %{},
            do: {uri, String.duplicate("f", 64)}

      assert {:error, reasons} =
               Certification.verify_statement(cert.statement, cert, manifests: manifests)

      assert Enum.any?(reasons, &(&1 =~ "evidence store"))
    end

    test "is refused unless the certification is signed" do
      c = reviewable()
      cert = c |> cert(decide_all(c)) |> sign("qa-1")
      assert {:error, msg} = Certification.statement(cert, @opts)
      assert msg =~ "signing"
    end
  end

  describe "the release gate" do
    test "a deploy of tree T passes on a signed certification of exactly T" do
      cert = signed()

      assert {:ok, summary} =
               Certification.gate(cert, tree().commit, now: ~U[2026-12-04 00:00:00Z])

      assert summary["approvers"] == ["qa-1", "qa-2"]

      assert {:ok, _} =
               Certification.gate(cert, %{"commit" => tree().commit, "id" => tree().id},
                 now: ~U[2026-12-04 00:00:00Z]
               )
    end

    test "no certification fails closed" do
      assert {:refused, [msg]} = Certification.gate(nil, tree().commit)
      assert msg =~ "no certification"
    end

    test "an unsigned or half-signed candidate never passes" do
      c = reviewable()
      unsigned = cert(c, decide_all(c))
      assert {:refused, [msg]} = Certification.gate(unsigned, tree().commit)
      assert msg =~ "in_review"
      assert {:refused, [msg]} = Certification.gate(sign(unsigned, "qa-1"), tree().commit)
      assert msg =~ "signing"
    end

    test "a certification of another tree, or a tree that is not a full commit, is refused" do
      cert = signed()

      assert {:refused, [msg]} =
               Certification.gate(cert, String.duplicate("1", 40), now: ~U[2026-12-04 00:00:00Z])

      assert msg =~ "not #{String.duplicate("1", 40)}"

      assert {:refused, _} =
               Certification.gate(cert, String.slice(tree().commit, 0, 7),
                 now: ~U[2026-12-04 00:00:00Z]
               )

      assert {:refused, _} =
               Certification.gate(
                 cert,
                 %{"commit" => tree().commit, "id" => String.duplicate("2", 40)},
                 now: ~U[2026-12-04 00:00:00Z]
               )
    end

    test "an expired or revoked certification is refused" do
      cert = signed()

      assert {:refused, [msg]} =
               Certification.gate(cert, tree().commit, now: ~U[2027-02-01 00:00:00Z])

      assert msg =~ "expired"

      revoked = %{cert | revoked: %{"by" => "qa-1", "reason" => "the run was on the wrong data"}}

      assert {:refused, [msg]} =
               Certification.gate(revoked, tree().commit, now: ~U[2026-12-04 00:00:00Z])

      assert msg =~ "revoked: the run was on the wrong data"
    end

    test "a signed certification whose statement is missing or tampered is refused" do
      cert = signed()
      now = ~U[2026-12-04 00:00:00Z]

      assert {:refused, [msg]} =
               Certification.gate(%{cert | statement: nil}, tree().commit, now: now)

      assert msg =~ "no statement"

      tampered =
        put_in(cert.statement, ["predicate", "certification", "approvers"], [
          %{"id" => "qa-1"},
          %{"id" => "qa-9"}
        ])

      assert {:refused, reasons} =
               Certification.gate(%{cert | statement: tampered}, tree().commit, now: now)

      assert Enum.any?(reasons, &(&1 =~ "approvers"))
    end

    test "a signed certification whose candidate changed is refused" do
      cert = signed()

      changed =
        update_criterion(cert.candidate, "OFF-1/AC-2", &Map.put(&1, "verdict", "insufficient"))
        |> rehash()

      assert {:refused, [msg]} =
               Certification.gate(%{cert | candidate: changed}, tree().commit,
                 now: ~U[2026-12-04 00:00:00Z]
               )

      assert msg =~ "invalidated"
    end
  end
end
