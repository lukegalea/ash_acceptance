defmodule AshAcceptance.EvidenceRecordTest do
  @moduledoc """
  Evidence from records that are not runs: the record and its freshness, the
  observation vocabulary (stale or missing evidence is unknown, never in),
  evidence-record criteria in a compiled candidate, and a certification
  statement that names each record by URI and digest.
  """

  use ExUnit.Case, async: true

  import AshAcceptance.Test.Evidence

  alias AshAcceptance.{Candidate, Certification, Compile, EvidenceRecord, Gate, Judge, Review}
  alias AshAcceptance.EvidenceRecord.{Criterion, Observe, Source}
  alias AshAcceptance.Test.StubJudge

  @now ~U[2026-12-04 12:00:00Z]

  defp record(overrides \\ %{}) do
    %{
      "id" => "ev-42",
      "source" => "controls",
      "observed_at" => ~U[2026-11-20 09:00:00Z],
      "valid_until" => ~U[2027-02-18 09:00:00Z],
      "fields" => %{"control" => "AC-7", "mfa" => %{"enforced" => true, "method" => "totp"}}
    }
    |> Map.merge(overrides)
    |> EvidenceRecord.new!()
  end

  defp stale, do: record(%{"valid_until" => ~U[2026-12-01 00:00:00Z]})

  @mfa %{
    "id" => "SEC-1/AC-2",
    "version" => 1,
    "item" => "SEC-1",
    "risk" => "high",
    "wording" => "Access to production requires multi-factor authentication.",
    "source" => "controls",
    "observe" => [
      %{"type" => "fresh"},
      %{"type" => "field_equals", "field" => "mfa.enforced", "value" => true}
    ]
  }

  defp eval(observation, r \\ record()), do: Observe.evaluate("C", 0, observation, r, @now)

  describe "the record" do
    test "takes DateTimes or ISO 8601 text, and atom or string keys" do
      r =
        EvidenceRecord.new!(
          id: "ev-1",
          source: "controls",
          observed_at: "2026-11-20T09:00:00Z",
          valid_until: "2027-02-18T09:00:00Z",
          fields: %{mfa: %{enforced: true}}
        )

      assert r.observed_at == ~U[2026-11-20 09:00:00Z]
      assert r.fields == %{"mfa" => %{"enforced" => true}}
      assert r.locale == "und"
    end

    test "refuses a record that is missing what it needs, or has the wrong shape" do
      for {attrs, message} <- [
            {%{"id" => nil}, "needs an id"},
            {%{"source" => ""}, "needs its source"},
            {%{"observed_at" => nil}, "observed_at must be"},
            {%{"observed_at" => "yesterday"}, "observed_at must be"},
            {%{"valid_until" => "soon"}, "valid_until must be"},
            {%{"valid_until" => ~U[2026-11-20 09:00:00Z]}, "after observed_at"},
            {%{"fields" => ["mfa"]}, "fields must be a map"}
          ] do
        base = %{
          "id" => "ev-1",
          "source" => "controls",
          "observed_at" => ~U[2026-11-20 09:00:00Z],
          "valid_until" => ~U[2027-02-18 09:00:00Z]
        }

        assert {:error, problems} = EvidenceRecord.new(Map.merge(base, attrs))
        assert Enum.any?(problems, &(&1 =~ message)), "#{inspect(attrs)}: #{inspect(problems)}"
      end
    end

    test "is fresh only inside its window, observed no later than the compile time" do
      assert EvidenceRecord.freshness(record(), @now) == :fresh
      assert {:stale, why} = EvidenceRecord.freshness(stale(), @now)
      assert why =~ "stale"

      at_the_end = record(%{"valid_until" => @now})
      assert {:stale, _} = EvidenceRecord.freshness(at_the_end, @now)

      assert {:unknown, why} = EvidenceRecord.freshness(record(%{"valid_until" => nil}), @now)
      assert why =~ "no validity window"

      future =
        record(%{
          "observed_at" => ~U[2026-12-05 00:00:00Z],
          "valid_until" => ~U[2027-01-01 00:00:00Z]
        })

      assert {:unknown, why} = EvidenceRecord.freshness(future, @now)
      assert why =~ "after the compile time"
    end

    test "its digest and atom change with what it says" do
      changed =
        record(%{"fields" => %{"control" => "AC-7", "mfa" => %{"enforced" => false}}})

      refute EvidenceRecord.digest(record()) == EvidenceRecord.digest(changed)
      assert EvidenceRecord.atom(record()).id == EvidenceRecord.atom(changed).id
      refute EvidenceRecord.atom(record()).digest == EvidenceRecord.atom(changed).digest
      assert EvidenceRecord.atom(record()).kind == :evidence_record
      assert EvidenceRecord.uri(record()) == "ash_acceptance:evidence_record/controls/ev-42"
    end
  end

  describe "observations" do
    test "the vocabulary is closed, and each kind names what it needs" do
      assert Observe.problems(%{"type" => "nope"}) |> hd() =~ "not an evidence-record observation"
      assert Observe.problems(%{"type" => "present"}) |> hd() =~ "needs a field"
      assert Observe.problems(%{"type" => "present", "field" => ["a", ""]}) |> hd() =~ "field"
      assert Observe.problems(%{"type" => "field_equals", "field" => "a"}) |> hd() =~ "value"
      assert Observe.problems(%{"type" => "field_matches", "field" => "a"}) |> hd() =~ "pattern"

      assert Observe.problems(%{"type" => "field_matches", "field" => "a", "pattern" => "("})
             |> hd() =~ "does not compile"

      assert Observe.problems(%{"type" => "fresh"}) == []
      assert Observe.problems(%{"type" => "field_equals", "field" => "a", "value" => nil}) == []
      assert Observe.problems("fresh") |> hd() =~ "must be a map"
    end

    test "over a fresh record: in, out, or unknown when the record does not say" do
      assert eval(%{"type" => "fresh"}).partition == :in
      assert eval(%{"type" => "present", "field" => "mfa.method"}).partition == :in
      assert eval(%{"type" => "present", "field" => "mfa.webauthn"}).partition == :out
      assert eval(%{"type" => "present", "field" => ["mfa", "enforced"]}).partition == :in

      eq = %{"type" => "field_equals", "field" => "mfa.enforced"}
      assert eval(Map.put(eq, "value", true)).partition == :in
      assert eval(Map.put(eq, "value", false)).partition == :out

      assert eval(%{"type" => "field_equals", "field" => "mfa.webauthn", "value" => true}).partition ==
               :unknown

      assert eval(%{"type" => "field_equals", "field" => "mfa", "value" => true}).partition ==
               :unknown

      m = %{"type" => "field_matches", "field" => "mfa.method"}
      assert eval(Map.put(m, "pattern", "^(totp|webauthn)$")).partition == :in
      assert eval(Map.put(m, "pattern", "^sms$")).partition == :out

      assert eval(%{"type" => "field_matches", "field" => "nope", "pattern" => "."}).partition ==
               :unknown
    end

    test "a null field is present-out, and unknown to field_matches" do
      r = record(%{"fields" => %{"owner" => nil}})
      assert eval(%{"type" => "present", "field" => "owner"}, r).partition == :out

      assert eval(%{"type" => "field_matches", "field" => "owner", "pattern" => "."}, r).partition ==
               :unknown

      assert eval(%{"type" => "field_equals", "field" => "owner", "value" => nil}, r).partition ==
               :in
    end

    test "fields that were not recorded make every field observation unknown" do
      r = record(%{"fields" => nil})

      for o <- [
            %{"type" => "present", "field" => "mfa"},
            %{"type" => "field_equals", "field" => "mfa", "value" => true},
            %{"type" => "field_matches", "field" => "mfa", "pattern" => "."}
          ] do
        f = eval(o, r)
        assert f.partition == :unknown and f.reason =~ "not recorded"
      end

      assert eval(%{"type" => "fresh"}, r).partition == :in
    end

    test "stale, unwindowed or future evidence is unknown for every kind, never in or out" do
      unwindowed = record(%{"valid_until" => nil})

      future =
        record(%{
          "observed_at" => ~U[2026-12-05 00:00:00Z],
          "valid_until" => ~U[2027-01-01 00:00:00Z]
        })

      for r <- [stale(), unwindowed, future],
          o <- [
            %{"type" => "fresh"},
            %{"type" => "present", "field" => "mfa.webauthn"},
            %{"type" => "field_equals", "field" => "mfa.enforced", "value" => true},
            %{"type" => "field_equals", "field" => "mfa.enforced", "value" => false},
            %{"type" => "field_matches", "field" => "mfa.method", "pattern" => "totp"}
          ] do
        assert eval(o, r).partition == :unknown, "#{inspect(o)} over #{inspect(r.valid_until)}"
      end
    end

    test "a fact names its record and the atom it read" do
      f = eval(%{"type" => "fresh"})
      assert f.subject == "C#0@controls/ev-42"
      assert f.run == "ev-42" and f.journey == "evidence_record:controls"
      assert f.atoms == [EvidenceRecord.atom(record()).id]
    end
  end

  describe "a criterion over records" do
    test "a fresh record that says it is met; a stale one is insufficient" do
      assert %{"verdict" => "met"} = Criterion.verdict(@mfa, [record()], @now)

      assert %{"verdict" => "insufficient", "reasons" => reasons} =
               Criterion.verdict(@mfa, [stale()], @now)

      assert Enum.any?(reasons, &(&1 =~ "stale"))
    end

    test "a fresh record that says otherwise is not met" do
      off = record(%{"fields" => %{"mfa" => %{"enforced" => false}}})

      assert %{"verdict" => "not_met", "reasons" => [reason]} =
               Criterion.verdict(@mfa, [off], @now)

      assert reason =~ "mfa.enforced"
    end

    test "no record of its source is insufficient; another source's record is not evidence" do
      other = record(%{"source" => "tickets"})

      assert %{"verdict" => "insufficient", "reasons" => [r]} =
               Criterion.verdict(@mfa, [other], @now)

      assert r =~ "no evidence record"
      assert %{"verdict" => "insufficient"} = Criterion.verdict(@mfa, [], @now)
    end

    test "one stale record among fresh ones is insufficient: every selected record must hold" do
      fresh = record(%{"id" => "ev-43"})
      assert %{"verdict" => "insufficient"} = Criterion.verdict(@mfa, [fresh, stale()], @now)
    end

    test "record: selects one record of the source" do
      c = Map.put(@mfa, "record", "ev-43")
      fresh = record(%{"id" => "ev-43"})
      assert %{"verdict" => "met"} = Criterion.verdict(c, [fresh, stale()], @now)
    end

    test "problems are listed, and a criterion with problems is insufficient" do
      bad = %{@mfa | "observe" => [%{"type" => "nope"}]} |> Map.delete("source")
      problems = Criterion.problems(bad)
      assert Enum.any?(problems, &(&1 =~ "needs the source"))
      assert Enum.any?(problems, &(&1 =~ "not an evidence-record observation"))
      assert %{"verdict" => "insufficient"} = Criterion.verdict(bad, [record()], @now)
      assert Criterion.problems(%{@mfa | "observe" => []}) |> hd() =~ "at least one observation"
      assert Criterion.problems(:nope) |> hd() =~ "must be a map"
    end
  end

  describe "a source" do
    defmodule Records do
      @behaviour AshAcceptance.EvidenceRecord.Source

      @impl true
      def fetch("missing", _opts), do: {:error, :not_found}
      def fetch("wrong", _opts), do: {:ok, %{"id" => "wrong"}}

      def fetch(id, opts) do
        EvidenceRecord.new(%{
          "id" => id,
          "source" => opts[:source] || "controls",
          "observed_at" => ~U[2026-11-20 09:00:00Z],
          "valid_until" => ~U[2027-02-18 09:00:00Z],
          "fields" => %{}
        })
      end
    end

    test "fetches every record, or stops at the first that is missing or not a record" do
      assert {:ok, [%EvidenceRecord{id: "a"}, %EvidenceRecord{id: "b"}]} =
               Source.fetch_all(Records, ["a", "b"])

      assert {:error, {"missing", :not_found}} = Source.fetch_all(Records, ["a", "missing", "b"])

      assert {:error, {"wrong", {:not_an_evidence_record, _}}} =
               Source.fetch_all(Records, ["wrong"])
    end
  end

  describe "in a candidate" do
    defp judge(overrides \\ []) do
      {:ok, judge} = Judge.load(StubJudge.config(Keyword.put(overrides, :ledger, pid: self())))
      judge
    end

    defp compile(opts) do
      Compile.run(
        %{},
        %{},
        [],
        Keyword.merge([tree: tree(), judge: judge(), now: @now], opts)
      )
    end

    defp by_id(%Candidate{criteria: criteria}), do: Map.new(criteria, &{&1["id"], &1})

    test "a criterion over a fresh record is met, and its record is named by its digest" do
      {:ok, c} = compile(record_criteria: [@mfa], evidence_records: [record()])
      e = by_id(c)["SEC-1/AC-2"]

      assert e["kind"] == "evidence_record" and e["verdict"] == "met"
      assert e["hash"] == Criterion.hash(@mfa)
      assert e["checked_at"] == "2026-12-04T12:00:00Z"
      assert length(e["facts"]) == 2
      atom = EvidenceRecord.atom(record())
      assert e["evidence"] == %{atom.id => atom.digest}
      assert c.atoms[atom.id]["digest"] == atom.digest
      assert Candidate.verify(c) == :ok
      assert Review.items(c) == []
      assert {:ok, %{"certifiable" => true}} = Gate.check(c)

      assert [
               %{
                 "kind" => "evidence_record",
                 "source" => "controls",
                 "record_id" => "ev-42",
                 "checked_at" => "2026-12-04T12:00:00Z",
                 "record_sha256" => sha
               }
             ] = c.runs

      assert sha == EvidenceRecord.digest(record())
    end

    test "a criterion over a stale record is insufficient, and the gate blocks it" do
      {:ok, c} = compile(record_criteria: [@mfa], evidence_records: [stale()])
      assert by_id(c)["SEC-1/AC-2"]["verdict"] == "insufficient"
      assert {:blocked, [%{"id" => "SEC-1/AC-2", "verdict" => "insufficient"}]} = Gate.check(c)
    end

    test "freshness is decided at now:, so the same record goes stale later" do
      later = ~U[2027-03-01 00:00:00Z]
      {:ok, c} = compile(record_criteria: [@mfa], evidence_records: [record()], now: later)
      assert by_id(c)["SEC-1/AC-2"]["verdict"] == "insufficient"
    end

    test "prose criteria are judged over evidence records too" do
      prose = %{"id" => "SEC-1/AC-1", "version" => 1, "wording" => "Production access uses MFA."}
      {:ok, c} = compile(prose: [prose], evidence_records: [record()])
      p = by_id(c)["SEC-1/AC-1"]
      assert p["verdict"] == "review"
      assert [%{"locale" => "und", "stage0" => [_ | _]}] = p["judged"]
      assert Map.has_key?(p["evidence"], EvidenceRecord.atom(record()).id)
      assert Candidate.verify(c) == :ok
    end

    test "criteria and records are checked before anything is compiled" do
      assert {:error, msg} = compile(record_criteria: [%{@mfa | "observe" => [%{"type" => "x"}]}])
      assert msg =~ "not an evidence-record observation"

      assert {:error, msg} = compile(record_criteria: [@mfa, @mfa])
      assert msg =~ "share an id"

      prose = %{"id" => "SEC-1/AC-2", "version" => 1, "wording" => "x"}
      assert {:error, msg} = compile(record_criteria: [@mfa], prose: [prose])
      assert msg =~ "reuse"

      agent = %{
        "id" => "SEC-1/AC-2",
        "version" => 1,
        "wording" => "x",
        "observe" => [%{"type" => "within_budget"}]
      }

      assert {:error, msg} = compile(record_criteria: [@mfa], agent: [agent])
      assert msg =~ "reuse"

      assert {:error, msg} = compile(evidence_records: [record(), record()])
      assert msg =~ "share a source and id"

      assert {:error, msg} = compile(evidence_records: [%{"id" => "ev-42"}])
      assert msg =~ "EvidenceRecord structs"

      assert {:error, msg} = compile(now: "2026-12-04")
      assert msg =~ "now must be a DateTime"
    end

    test "without records, the candidate names none" do
      {:ok, c} = compile(record_criteria: [@mfa])
      assert c.runs == []
      assert by_id(c)["SEC-1/AC-2"]["verdict"] == "insufficient"
    end
  end

  describe "the certification statement" do
    defp signed_cert do
      {:ok, candidate} =
        Compile.run(%{}, %{}, [],
          tree: tree(),
          judge: judge(),
          now: @now,
          record_criteria: [@mfa],
          evidence_records: [record()]
        )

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

          %{cert | signatures: cert.signatures ++ [Map.put(sig, "at", "2026-12-04T12:30:00Z")]}
        end)

      {:ok, statement} =
        Certification.statement(cert,
          verifier: "https://example.test/acceptance",
          resource_uri: "git+https://example.test/app",
          time: ~U[2026-12-04 13:00:00Z]
        )

      %{cert | statement: statement}
    end

    @uri "ash_acceptance:evidence_record/controls/ev-42"

    test "names each record by URI and digest, and verifies against the record as stored" do
      cert = signed_cert()

      assert %{"uri" => @uri, "digest" => %{"sha256" => sha}} =
               Enum.find(cert.statement["predicate"]["inputAttestations"], &(&1["uri"] == @uri))

      assert sha == EvidenceRecord.digest(record())

      assert :ok =
               Certification.verify_statement(cert.statement, cert,
                 manifests: %{@uri => EvidenceRecord.digest(record())}
               )

      assert {:ok, _} =
               Certification.gate(cert, tree().commit,
                 now: ~U[2026-12-05 00:00:00Z],
                 manifests: %{@uri => EvidenceRecord.digest(record())}
               )
    end

    test "a record whose digest changed after the compile fails verification" do
      cert = signed_cert()
      changed = record(%{"fields" => %{"mfa" => %{"enforced" => false}}})

      assert {:error, [reason]} =
               Certification.verify_statement(cert.statement, cert,
                 manifests: %{@uri => EvidenceRecord.digest(changed)}
               )

      assert reason =~ @uri

      # A record the store no longer holds is not the one certified either.
      assert {:error, [reason]} =
               Certification.verify_statement(cert.statement, cert, manifests: %{})

      assert reason =~ @uri

      assert {:refused, _} =
               Certification.gate(cert, tree().commit,
                 now: ~U[2026-12-05 00:00:00Z],
                 manifests: %{@uri => EvidenceRecord.digest(changed)}
               )
    end
  end
end
