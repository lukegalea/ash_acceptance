defmodule AshAcceptance.ProseAttestationTest do
  @moduledoc """
  A prose criterion compiled at run time, settled by a person's attestation:
  bound to its version and wording, passing the gate without a waiver, and
  named with its attester in the certification statement. An attestation that
  does not fit is set aside, never taken as evidence.
  """

  use ExUnit.Case, async: true

  import AshAcceptance.Test.Evidence

  alias AshAcceptance.{AgentRun, Candidate, Certification, Compile, Gate, Judge, Review}
  alias AshAcceptance.Test.StubJudge

  @world AshAcceptance.Test.EvidenceWorld
  @wording "Access to production requires multi-factor authentication."
  @prose %{"id" => "SEC-1/AC-1", "version" => 2, "wording" => @wording}

  defp judge do
    {:ok, judge} = Judge.load(StubJudge.config(ledger: [pid: self()], verdicter: [pid: self()]))
    judge
  end

  defp compile(runs, opts) do
    {:ok, c} =
      Compile.run(
        %{},
        %{},
        runs,
        Keyword.merge([tree: tree(), judge: judge(), world: @world, prose: [@prose]], opts)
      )

    c
  end

  defp attestation(overrides \\ %{}) do
    Map.merge(
      %{
        "by" => "qa-lead",
        "at" => "2026-12-04T09:00:00Z",
        "version" => 2,
        "wording_hash" => Compile.wording_hash(@wording)
      },
      overrides
    )
  end

  defp attested(overrides \\ %{}), do: %{"SEC-1/AC-1" => attestation(overrides)}

  defp agent_run do
    AgentRun.new!(%{
      "id" => "run-1",
      "agent" => "builder",
      "status" => "completed",
      "tree" => %{"commit" => tree().commit, "id" => tree().id},
      "answer" => "Production sign-in now asks for a second factor."
    })
  end

  defp by_id(%Candidate{criteria: criteria}), do: Map.new(criteria, &{&1["id"], &1})

  describe "an attestation for the criterion as it stands" do
    test "makes it attested, with its attester, and the gate passes it without a waiver" do
      c = compile([], attestations: attested())
      p = by_id(c)["SEC-1/AC-1"]

      assert p["kind"] == "attested"
      assert p["status"] == "prose"
      assert p["verdict"] == "attested"
      assert p["reasons"] == ["attested by qa-lead"]

      assert p["attestation"] == %{
               "by" => "qa-lead",
               "at" => "2026-12-04T09:00:00Z",
               "version" => 2,
               "wording_hash" => Compile.wording_hash(@wording)
             }

      assert p["judged"] == [] and p["evidence"] == %{}
      assert Candidate.verify(c) == :ok
      assert Review.items(c) == []
      assert {:ok, %{"certifiable" => true, "waived" => []}} = Gate.check(c)
      assert [%{"verdict" => "attested"}] = Review.effective(c, [])
    end

    test "is not judged, even when there is evidence to judge it over" do
      c = compile([], attestations: attested(), agent_runs: [agent_run()])
      p = by_id(c)["SEC-1/AC-1"]

      assert p["verdict"] == "attested"
      assert p["judged"] == []
      assert Review.items(c) == []
      # The judge's readiness canary asks its own question; this one is never asked.
      refute_received {:verdict_request, %{"criterion" => @wording}}

      # Without the attestation, the same evidence is put to the judge.
      _ = compile([], agent_runs: [agent_run()])
      assert_received {:verdict_request, %{"criterion" => @wording}}
    end

    test "takes atom keys, as a host may build it" do
      att = %{by: "qa-lead", version: 2, wording_hash: Compile.wording_hash(@wording)}
      c = compile([], attestations: %{"SEC-1/AC-1" => att})
      assert by_id(c)["SEC-1/AC-1"]["verdict"] == "attested"
    end

    test "the wording hash is of the wording's canonical JSON" do
      wording = %{"given" => "a", "when" => "b", "then" => "c"}
      reordered = %{"then" => "c", "given" => "a", "when" => "b"}
      assert Compile.wording_hash(wording) == Compile.wording_hash(reordered)
      refute Compile.wording_hash(wording) == Compile.wording_hash(Map.put(wording, "then", "d"))
      assert Compile.wording_hash("x") =~ ~r/\A[0-9a-f]{64}\z/
    end
  end

  describe "an attestation that does not fit is set aside" do
    for {name, overrides, reason} <- [
          {"an older version", %{"version" => 1}, "is for version 1, not version 2"},
          {"other wording", %{"wording_hash" => String.duplicate("0", 64)}, "other wording"},
          {"no wording hash", %{"wording_hash" => nil}, "other wording"},
          {"no version", %{"version" => nil}, "names no version"},
          {"a version that is not a number", %{"version" => "2"}, "names no version"},
          {"no attester", %{"by" => nil}, "names no attester"},
          {"a blank attester", %{"by" => "  "}, "names no attester"},
          {"an at that is not ISO8601", %{"at" => "yesterday"}, "does not read as ISO8601"},
          {"an at that is not text", %{"at" => 5}, "does not read as ISO8601"},
          {"an at after the compile",
           %{
             "at" => "2030-01-01T00:00:00Z",
             "version" => 2,
             "wording_hash" => Compile.wording_hash(@wording)
           }, "dated after the compile"}
        ] do
      test "#{name}: the criterion stays insufficient and says why" do
        c = compile([], attestations: attested(unquote(Macro.escape(overrides))))
        p = by_id(c)["SEC-1/AC-1"]

        assert p["kind"] == "prose"
        assert p["verdict"] == "insufficient"
        refute Map.has_key?(p, "attestation")
        assert List.last(p["reasons"]) =~ unquote(reason)
        assert List.last(p["reasons"]) =~ "does not apply"
        assert Review.items(c) == []
        assert {:blocked, [%{"verdict" => "insufficient"}]} = Gate.check(c)
      end
    end

    test "an attestation that is not a map" do
      c = compile([], attestations: %{"SEC-1/AC-1" => "qa-lead"})
      p = by_id(c)["SEC-1/AC-1"]
      assert p["verdict"] == "insufficient"
      assert List.last(p["reasons"]) =~ "not a map"
    end

    test "with evidence, a set-aside attestation leaves the criterion for a person to review" do
      c = compile([], attestations: attested(%{"version" => 1}), agent_runs: [agent_run()])
      p = by_id(c)["SEC-1/AC-1"]
      assert p["verdict"] == "review"
      assert List.last(p["reasons"]) =~ "is for version 1"
      assert [%{"kind" => "prose"}] = Review.items(c)
    end

    test "an attestation of another criterion does not apply to this one" do
      c = compile([], attestations: %{"SEC-1/AC-9" => attestation()})
      p = by_id(c)["SEC-1/AC-1"]
      assert p["verdict"] == "insufficient"
      refute Enum.any?(p["reasons"], &(&1 =~ "attestation"))
    end
  end

  test "with neither evidence nor attestation it stays insufficient, with no review item" do
    c = compile([], [])
    p = by_id(c)["SEC-1/AC-1"]
    assert p["kind"] == "prose" and p["verdict"] == "insufficient"
    assert hd(p["reasons"]) =~ "no evidence"
    assert Review.items(c) == []
  end

  describe "the certification statement" do
    defp signed(candidate) do
      c = Review.json(candidate)

      cert = %{
        candidate: c,
        decisions: [],
        waivers: [],
        signatures: [],
        author: "author-1",
        statement: nil,
        revoked: nil,
        expires_at: ~U[2027-01-03 00:00:00Z]
      }

      cert =
        Enum.reduce(["qa-1", "qa-2"], cert, fn by, cert ->
          {:ok, sig} =
            Certification.check_signature(c, by,
              qa?: true,
              author: cert.author,
              signatures: cert.signatures
            )

          %{cert | signatures: cert.signatures ++ [Map.put(sig, "at", "2026-12-04T10:00:00Z")]}
        end)

      {:ok, statement} =
        Certification.statement(cert,
          verifier: "https://example.test/acceptance",
          resource_uri: "git+https://example.test/app",
          time: ~U[2026-12-04 11:00:00Z]
        )

      %{cert | statement: statement}
    end

    test "lists each attested prose criterion with its attester, and verifies" do
      cert = signed(compile([], attestations: attested()))
      ext = cert.statement["predicate"]["certification"]

      assert ext["attestations"] == [
               %{
                 "criterion" => "SEC-1/AC-1",
                 "version" => 2,
                 "wording_hash" => Compile.wording_hash(@wording),
                 "by" => "qa-lead",
                 "at" => "2026-12-04T09:00:00Z"
               }
             ]

      assert [%{"id" => "SEC-1/AC-1", "verdict" => "attested"}] = ext["criteria"]
      assert ext["waivers"] == []
      assert Certification.verify_statement(cert.statement, cert) == :ok
      assert {:ok, _} = Certification.gate(cert, tree().commit, now: ~U[2026-12-05 00:00:00Z])
    end

    test "a statement whose attestations were changed, or dropped, does not verify" do
      cert = signed(compile([], attestations: attested()))

      for change <- [
            &put_in(&1, ["predicate", "certification", "attestations"], []),
            &update_in(&1, ["predicate", "certification"], fn c ->
              Map.delete(c, "attestations")
            end),
            &put_in(
              &1,
              ["predicate", "certification", "attestations", Access.at(0), "by"],
              "someone-else"
            )
          ] do
        assert {:error, reasons} = Certification.verify_statement(change.(cert.statement), cert)
        assert Enum.any?(reasons, &(&1 =~ "attestations"))
      end
    end

    test "a candidate with no attested prose writes an empty list, and an older statement without it still verifies" do
      run_cert = signed(compile([], prose: [], agent_runs: [agent_run()]))
      assert run_cert.statement["predicate"]["certification"]["attestations"] == []

      older =
        update_in(
          run_cert.statement,
          ["predicate", "certification"],
          &Map.delete(&1, "attestations")
        )

      assert Certification.verify_statement(older, run_cert) == :ok
    end
  end
end
