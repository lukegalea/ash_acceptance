defmodule AshAcceptance.ChainTest do
  use ExUnit.Case, async: true

  alias AshAcceptance.{Chain, Certification}

  defp statement(commit \\ String.duplicate("a", 40)) do
    %{
      "_type" => Certification.statement_type(),
      "subject" => [
        %{
          "name" => "git+https://example.test/repo",
          "digest" => %{"gitCommit" => commit, "gitTree" => String.duplicate("b", 40)}
        }
      ],
      "predicate" => %{
        "timeVerified" => "2026-12-15T12:00:00Z",
        "verificationResult" => "PASSED",
        "certification" => %{
          "candidate" => String.duplicate("c", 64),
          "signingDigest" => String.duplicate("d", 64),
          "author" => "builder",
          "approvers" => [%{"id" => "qa-1"}, %{"id" => "qa-2"}]
        }
      }
    }
  end

  test "entries link by sequence and hash and bind packet digests" do
    html = "<html>review packet</html>"
    pdf = <<"pdf-bytes">>

    manifest = %{
      "format" => 1,
      "candidate_sha256" => String.duplicate("c", 64),
      "html_sha256" => AshAcceptance.Evidence.Atom.sha256(html)
    }

    packet_digests = %{
      "html_sha256" => AshAcceptance.Evidence.Atom.sha256(html),
      "pdf_sha256" => AshAcceptance.Evidence.Atom.sha256(pdf),
      "manifest_sha256" => Chain.digest(manifest)
    }

    assert {:ok, first} = Chain.first(statement(), packet: packet_digests)
    assert {:ok, chain, second} = Chain.append([first], statement(String.duplicate("e", 40)))
    assert second["sequence"] == 2
    assert second["previous"] == first["entry_hash"]
    assert Chain.verify(chain) == :ok
    assert Chain.verify_statement(first, statement()) == :ok

    assert Chain.verify_packet(first, %{"html" => html, "pdf" => pdf, "manifest" => manifest}) ==
             :ok

    wrong_candidate =
      put_in(
        %{"manifest" => manifest},
        ["manifest", "candidate_sha256"],
        String.duplicate("f", 64)
      )

    assert {:error, message} =
             Chain.verify_packet(
               first,
               Map.merge(wrong_candidate, %{"html" => html, "pdf" => pdf})
             )

    assert message =~ "candidate digest does not match"
    wrong_manifest = Map.put(manifest, "html_sha256", String.duplicate("f", 64))
    wrong_manifest_packet = %{"html" => html, "pdf" => pdf, "manifest" => wrong_manifest}
    assert {:error, message} = Chain.verify_packet(first, wrong_manifest_packet)
    assert message =~ "packet manifest html_sha256 does not match packet html"
  end

  test "packet verification refuses an entry without packet digests" do
    {:ok, entry} = Chain.first(statement())
    packet = %{"manifest" => %{"candidate_sha256" => String.duplicate("c", 64)}}

    assert {:error, message} = Chain.verify_packet(entry, packet)
    assert message =~ "missing packet html_sha256"
    assert message =~ "missing packet pdf_sha256"
    assert message =~ "missing packet manifest_sha256"
  end

  test "changed, reordered and spliced entries are rejected" do
    {:ok, first} = Chain.first(statement())
    {:ok, chain, second} = Chain.append([first], statement(String.duplicate("e", 40)))

    assert {:error, message} = Chain.verify([Map.put(first, "verified_at", "changed"), second])
    assert message =~ "does not hash"

    assert {:error, message} = Chain.verify(Enum.reverse(chain))
    assert message =~ "sequence"

    assert {:error, message} =
             Chain.verify([first, Map.put(second, "previous", String.duplicate("f", 64))])

    assert message =~ "does not link"
  end

  test "a recomputed hash cannot legitimize an unknown chain field" do
    {:ok, entry} = Chain.first(statement())
    body = entry |> Map.delete("entry_hash") |> Map.put("unreviewed", "value")
    entry = Map.put(body, "entry_hash", Chain.digest(body))

    assert {:error, message} = Chain.verify([entry])
    assert message =~ "invalid shape"
  end

  test "a statement with a different tree cannot verify against an entry" do
    {:ok, entry} = Chain.first(statement())

    assert {:error, message} = Chain.verify_statement(entry, statement(String.duplicate("e", 40)))
    assert message =~ "statement digest"
  end

  test "a chain refuses an unsigned or self-approved statement" do
    one_approver =
      put_in(statement(), ["predicate", "certification", "approvers"], [%{"id" => "qa-1"}])

    self_approved = put_in(statement(), ["predicate", "certification", "author"], "qa-1")

    assert {:error, "statement must record two distinct approvers"} = Chain.first(one_approver)
    assert {:error, "the statement author cannot be an approver"} = Chain.first(self_approved)
  end
end
