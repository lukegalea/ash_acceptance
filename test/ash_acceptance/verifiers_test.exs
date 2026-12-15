defmodule AshAcceptance.VerifiersTest do
  @moduledoc """
  Every compile-time refusal, each with a spec that breaks it. A structural fault
  is a compile error (`AshAcceptance.Transformers.CheckCriteria`); a reference the
  host does not declare is a located verifier error naming it
  (`AshAcceptance.Verifiers.VerifyVocabulary`), collected with `Spark.Test`.
  """

  use ExUnit.Case, async: true

  import Spark.Test
  import AshAcceptance.Test.SpecSource

  @observed """
  as :tenant_admin
  given fixtures: [{:user, "dana"}]
  act row_action: {:people, "people.deactivate"}

  observe do
    record "dana", lifecycle_status: :inactive
  end
  """

  # Compiles one spec with `body` and returns {source, verifier errors}.
  defp verify(body, opts \\ []) do
    module = fresh(__MODULE__)
    source = module(module, body, opts)

    errors =
      case dsl_errors(do: compile(source)) do
        [{^module, errors}] -> errors
        [] -> []
      end

    {source, errors}
  end

  # Asserts exactly one verifier error matching `pattern`, at the line holding `marker`.
  defp assert_located(body, pattern, marker, opts \\ []) do
    {source, errors} = verify(body, opts)
    assert [%Spark.Error.DslError{message: message, location: location}] = errors
    assert message =~ pattern
    assert location, "the error carries no location"
    assert :erl_anno.line(location) == line_of(source, marker)
    message
  end

  # Asserts the spec does not compile, with a message matching `pattern`.
  defp assert_refused(body, pattern, opts \\ []) do
    source = module(fresh(__MODULE__), body, opts)
    error = assert_raise Spark.Error.DslError, fn -> compile(source) end
    message = Exception.message(error)
    assert message =~ pattern
    message
  end

  test "a spec that keeps every rule verifies cleanly" do
    assert {_source, []} = verify(criterion(@observed))
  end

  test "the fixture spec, using every construct, verifies cleanly" do
    assert AshAcceptance.Info.verify(AshAcceptance.Test.OffboardingSpec) == :ok
  end

  describe "the host's vocabulary (verifier errors, located and named)" do
    test "an unknown persona role names it and the declared roles" do
      body = criterion(String.replace(@observed, "as :tenant_admin", "as :auditor"))
      message = assert_located(body, "persona role :auditor is not a role", "criterion :sample")
      assert message =~ "[:tenant_admin, :member]"
    end

    test "a role is refused when the personas module declares no roles" do
      message =
        assert_located(criterion(@observed), "cannot be checked", "criterion :sample",
          personas: "AshAcceptance.Test.BarePersonas"
        )

      assert message =~ "AshJourneys.Persona.roles/0"
    end

    test "an unknown fixture names it and the declared list" do
      body =
        criterion(
          String.replace(@observed, ~s|"dana"}]|, ~s|"robin"}]|)
          |> String.replace(~s|record "dana"|, ~s|record "robin"|)
        )

      message = assert_located(body, ~s|fixture {:user, "robin"} is not one|, "criterion :sample")
      assert message =~ ~s|{:user, "dana"}|
      assert message =~ "{:team, :platform}"
    end

    test "a fixture is refused when the world declares no fixtures" do
      message =
        assert_located(criterion(@observed), "cannot be checked", "criterion :sample",
          world: "AshAcceptance.Test.BareWorld"
        )

      assert message =~ "AshJourneys.World.fixtures/0"
    end

    test "an unknown surface names it" do
      body = criterion(String.replace(@observed, "{:people, ", "{:staff, "))

      assert_located(
        body,
        ":staff is not a surface in AshAcceptance.Test.Surfaces",
        "criterion :sample"
      )
    end

    test "an unknown row action names it and the ones the surface has" do
      body = criterion(String.replace(@observed, "people.deactivate", "people.archive"))
      message = assert_located(body, ~s|no row action "people.archive"|, "criterion :sample")
      assert message =~ "people.deactivate"
    end

    test "an unknown table names it and the ones the surface has" do
      body =
        criterion(
          String.replace(
            @observed,
            ~s|record "dana", lifecycle_status: :inactive|,
            ~s|rows table: "ghosts", of: "dana"|
          )
        )

      message = assert_located(body, ~s|no table "ghosts"|, "rows table:")
      assert message =~ ~s|"people"|
    end

    test "an unknown column names it and the table's columns" do
      body =
        criterion(
          String.replace(
            @observed,
            ~s|record "dana", lifecycle_status: :inactive|,
            ~s|cell table: "people", row: "dana", column: :shoe_size, equals: "9"|
          )
        )

      message = assert_located(body, "no column :shoe_size", "cell table:")
      assert message =~ ":lifecycle_status"
    end

    test "an unknown surface a persona lands on names it" do
      body =
        criterion(
          String.replace(
            @observed,
            ~s|record "dana", lifecycle_status: :inactive|,
            "lands_on :nowhere"
          )
        )

      assert_located(body, "lands_on: :nowhere is not a surface", "lands_on :nowhere")
    end

    test "an unknown msgid names it" do
      body =
        criterion(
          String.replace(
            @observed,
            ~s|record "dana", lifecycle_status: :inactive|,
            ~s|cell table: "people", row: "dana", column: :lifecycle_status, equals: t("Deactivated")|
          )
        )

      assert_located(
        body,
        ~s|msgid "Deactivated" is not in AshAcceptance.Test.Gettext's catalogs|,
        "criterion :sample"
      )
    end

    test "a msgid in another domain than the one named is unknown" do
      body =
        criterion(
          String.replace(
            @observed,
            ~s|record "dana", lifecycle_status: :inactive|,
            ~s|text includes: [t("People", domain: "journeys")]|
          )
        )

      assert_located(body, ~s|msgid "People" is not in domain "journeys"|, "criterion :sample")
    end

    test "a msgid with no gettext backend is refused" do
      body =
        criterion(
          String.replace(
            @observed,
            ~s|record "dana", lifecycle_status: :inactive|,
            ~s|text includes: [t("People")]|
          )
        )

      assert_located(body, "names no gettext: backend", "criterion :sample", gettext: nil)
    end

    test "msgids whose catalogs cannot be found are refused, not passed" do
      body =
        criterion(
          String.replace(
            @observed,
            ~s|record "dana", lifecycle_status: :inactive|,
            ~s|text includes: [t("People")]|
          )
        )

      message =
        assert_located(body, "its msgids cannot be checked", "criterion :sample",
          gettext: "AshAcceptance.Test.LostGettext"
        )

      assert message =~ "are not found"
    end

    test "a host module that does not implement its behaviour is refused" do
      {_source, errors} = verify(criterion(@observed), personas: "String")
      assert [%Spark.Error.DslError{message: message}] = errors
      assert message =~ "personas: String must be a module implementing AshJourneys.Persona"
    end

    test "a gettext: option that is not a Gettext backend is refused" do
      {_source, errors} = verify(criterion(@observed), gettext: "String")
      assert [%Spark.Error.DslError{message: message}] = errors
      assert message =~ "gettext: String must be a Gettext backend"
    end

    test "an unknown interaction after the act names its target" do
      body =
        criterion("""
        as :tenant_admin
        act open: :people

        observe after: [row_action: {:people, "people.archive"}] do
          lands_on :people
        end
        """)

      assert_located(
        body,
        ~s|observe after: row_action: surface :people has no row action "people.archive"|,
        "observe after:"
      )
    end
  end

  describe "the spec on its own terms (compile errors)" do
    test "an interaction journeys do not know is refused, naming it and the known ones" do
      message =
        assert_refused(
          criterion(String.replace(@observed, "act row_action:", "act teleport:")),
          "act :teleport is not an interaction journeys know"
        )

      assert message =~ ":row_action"
      assert message =~ ":open"
    end

    test "an act naming two interactions is refused" do
      body =
        criterion(
          String.replace(
            @observed,
            "act row_action: {:people, \"people.deactivate\"}",
            "act open: :people, open_row: {:people, \"people\"}"
          )
        )

      assert_refused(body, "act must name exactly one interaction")
    end

    test "a duplicate id is refused" do
      body = criterion(@observed, name: "first") <> criterion(@observed, name: "second")
      assert_refused(body, ~s|criterion :second: id "OFF-1/AC-1" is already :first's|)
    end

    test "a malformed id is refused" do
      assert_refused(criterion(@observed, id: "OFF-1-AC-1"), ~s|its id must be "<item>/AC-<n>"|)
    end

    test "an id naming an item the module does not declare is refused" do
      assert_refused(
        criterion(@observed, id: "PAY-2/AC-1"),
        ~s|names item "PAY-2", which this module does not declare|
      )
    end

    test "a criterion with neither observe nor attested is refused" do
      assert_refused(
        criterion("as :tenant_admin\nact open: :people"),
        "none of `observe`, `check` or `attested`"
      )
    end

    test "a deterministic criterion with a judged observation is refused" do
      body =
        criterion(
          "deterministic true\n" <>
            String.replace(
              @observed,
              "record \"dana\", lifecycle_status: :inactive",
              "record \"dana\", lifecycle_status: :inactive\n    judged :looks_right, question: \"Does it?\""
            )
        )

      assert_refused(body, "it is deterministic, so it cannot have `judged` :looks_right")
    end

    test "a deterministic criterion that only attests is refused" do
      assert_refused(
        criterion("deterministic true\nattested by: :qa"),
        "it is deterministic, so it needs `observe`"
      )
    end

    test "a deterministic criterion with deterministic observations verifies cleanly" do
      assert {_source, []} = verify(criterion("deterministic true\n" <> @observed))
    end

    test "an attested criterion needs no observe" do
      assert {_source, []} = verify(criterion("attested by: :qa, environment: :staging"))
    end

    test "an observed criterion with no act is refused" do
      body =
        criterion(
          String.replace(@observed, "act row_action: {:people, \"people.deactivate\"}", "")
        )

      assert_refused(body, "it observes, so it needs `act`")
    end

    test "judged without a question is refused, naming it" do
      body =
        criterion("""
        as :tenant_admin
        act open: :people

        observe do
          judged :looks_right, from: [:figure]
        end
        """)

      assert_refused(body, ~r/question/)
    end

    test "a criterion without wording is refused" do
      assert_refused(
        criterion(~s|id "OFF-1/AC-1"\nrisk :low\nattested by: :qa|, header: false),
        ~r/wording/
      )
    end

    test "an observation naming a fixture the criterion does not is refused" do
      body = criterion(String.replace(@observed, ~s|record "dana"|, ~s|record "sam"|))
      assert_refused(body, ~s|names fixture "sam", which the criterion does not name|)
    end

    test "a cell with two comparisons is refused" do
      body =
        criterion(
          String.replace(
            @observed,
            ~s|record "dana", lifecycle_status: :inactive|,
            ~s|cell table: "people", row: "dana", column: :email, equals: "a", includes: "b"|
          )
        )

      assert_refused(body, "needs exactly one of equals:, includes:, matches:")
    end
  end
end
