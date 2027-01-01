defmodule AshAcceptance.Dsl do
  @moduledoc """
  The acceptance-criteria DSL. A module uses it through `AshAcceptance.Spec`.

  A criterion is written in the vocabulary the application's journeys are written
  in (`AshJourneys`): persona roles, world fixtures, surfaces, A2UI tables, columns
  and row actions, the interactions a journey step can perform, gettext msgids.
  It names no journey, and no journey names it. `AshAcceptance.Plan` computes
  which journey steps can evidence each criterion.

  When the module compiles:

    * a transformer refuses what the module gets wrong on its own terms: an
      item or criterion id that is not well formed, an id used twice, a
      criterion with neither `observe` nor `attested`, an observed criterion with
      no `as` or no `act`, an `act` that is not exactly one interaction journeys
      know (`AshAcceptance.Vocabulary.interaction_kinds/0`), an observation naming
      a fixture the criterion does not name. These fail compilation.
    * the verifiers check every reference against the host modules the spec
      names (`AshAcceptance.Verifiers.VerifyVocabulary`): persona roles
      (`AshJourneys.Persona.roles/0`), fixtures (`AshJourneys.World.fixtures/0`),
      surfaces, tables, columns, row actions and forms
      (`AshJourneys.SurfaceLookup`), and gettext msgids. Like every Spark
      verifier, they report when the module is verified and fail
      `mix compile --warnings-as-errors`; `AshAcceptance.Info.verify/1` runs them
      again, and every task refuses a spec they reject.
  """

  alias AshAcceptance.Dsl

  import AshAcceptance.Dsl.Entities, only: [observation: 6]

  @fixture {:tuple, [:atom, {:or, [:atom, :string]}]}
  @fixture_name {:or, [:atom, :string, @fixture]}
  @value_doc "A value, a `t(msgid)`, or a `fixture(key, attribute)`."

  @item %Spark.Dsl.Entity{
    name: :item,
    describe: """
    A work item: its id prefixes every criterion id under it (`"<item>/AC-<n>"`).
    `locales` are the locales its criteria must hold in unless one names its own.
    `source` is opaque (where the wording came from); nothing here reads it.
    """,
    examples: [
      """
      item "OFF-1" do
        title "A leaver loses access"
        locales [:en, :fr]
        source "tracker:OFF-1"
      end
      """
    ],
    target: Dsl.Item,
    args: [:id],
    schema: [
      id: [type: :string, required: true, doc: "The item id, e.g. `\"OFF-1\"`."],
      title: [type: :string, doc: "What the item is about."],
      locales: [type: {:list, :atom}, default: [], doc: "The locales its criteria hold in."],
      source: [type: :string, doc: "Opaque: where the item's wording came from."]
    ]
  }

  @surface_opt [type: :atom, doc: "The surface it is on; by default the one `act` names."]

  @rows observation(
          :rows,
          :rows,
          "The rows of a table: all of them, or those of one fixture (`of`), and how many.",
          ~S|rows table: "people", of: "dana", count: 1|,
          [],
          table: [type: :string, required: true, doc: "The table's A2UI manifest id."],
          of: [type: @fixture_name, doc: "The fixture whose rows are counted."],
          count: [type: :non_neg_integer, doc: "How many rows."],
          surface: @surface_opt
        )

  @cell observation(
          :cell,
          :cell,
          "One cell of a fixture's row, which `equals`, `includes` or `matches` a value.",
          ~S|cell table: "people", row: "dana", column: :lifecycle_status, equals: t("Inactive")|,
          [],
          table: [type: :string, required: true, doc: "The table's A2UI manifest id."],
          row: [type: @fixture_name, required: true, doc: "The fixture whose row it is."],
          column: [type: :atom, required: true, doc: "The column's name in the manifest."],
          equals: [type: :any, doc: @value_doc],
          includes: [type: :any, doc: @value_doc],
          matches: [type: :any, doc: @value_doc <> " A msgid's placeholders match anything."],
          surface: @surface_opt
        )

  @text observation(
          :text,
          :text,
          """
          Text, as a reader hears it: of a fixture's row (`row: {table, fixture}`), or
          else of the whole screen. Every list given (`includes`, `includes_all`,
          `excludes`) must hold.
          """,
          ~S|text row: {"people", "dana"}, includes: [t("Inactive")]|,
          [],
          row: [
            type: {:tuple, [:string, @fixture_name]},
            doc: "`{table, fixture}`: the text of that row only."
          ],
          includes: [type: :any, doc: "Values the text includes (any of them, each)."],
          includes_all: [type: :any, doc: "Values the text includes, all of them."],
          excludes: [type: :any, doc: "Values the text does not include."],
          surface: @surface_opt
        )

  @untranslated observation(
                  :untranslated,
                  :untranslated,
                  """
                  The screen's text holds no string the backend has no translation of in
                  the run's locale. `except:` names msgids the screen shows verbatim because
                  they are user-authored data, not interface text. It matches by text: every
                  occurrence of a listed string is exempt, interface text with the same
                  wording included.
                  """,
                  [
                    "untranslated :none",
                    ~S|untranslated :none, except: ["Coverage", "Notice"]|
                  ],
                  [:expect],
                  expect: [type: {:in, [:none]}, required: true, doc: "`:none`."],
                  except: [
                    type: :any,
                    doc: """
                    A list of distinct, non-empty msgid strings, matched verbatim, that are not
                    counted as untranslated in this observation only: text a user wrote that
                    happens to equal a catalog msgid. The check cannot tell user data from
                    interface text: every occurrence of a listed string on the screen (and on the
                    surface's other steps the contradiction search reads) is exempt, interface
                    text with the same wording included. The packet lists what was exempted; a
                    listed string that exempted nothing on any step (never shown, not an
                    untranslated msgid) is a stale exemption and leaves the criterion
                    `insufficient`.
                    """
                  ]
                )

  @lands_on observation(
              :lands_on,
              :lands_on,
              "The surface the persona ends up on.",
              "lands_on :sign_in",
              [:surface],
              surface: [type: :atom, required: true, doc: "The surface id."]
            )

  @record observation(
            :record,
            :record,
            "A fixture's record has these attribute values afterwards.",
            ~S|record "dana", lifecycle_status: :inactive|,
            [:fixture, {:optional, :attributes, []}],
            fixture: [type: @fixture_name, required: true, doc: "The fixture."],
            attributes: [type: :keyword_list, default: [], doc: "Attribute to value."]
          )

  @request_shape {:tuple, [{:in, [:graphql, :http]}, :any, :any]}
  @request_doc """
  `{:graphql, operation, :query | :mutation | :subscription}`, or `{:http, method,
  "/route/:id"}`, as a journey's `expect request:` names it.
  """

  @request observation(
             :request,
             :request,
             """
             The step sent this request to an app's API and it was answered: a claim
             about the client. The browser's capture decides status; `within:` can
             bound its recorded `duration_ms`. A missing capture or duration is
             `unknown`, and a capture that missed a request is not proof of absence.
             """,
             ~S|request {:graphql, "UpdateItem", :mutation}|,
             [:request],
             request: [type: @request_shape, required: true, doc: @request_doc],
             status: [type: :pos_integer, doc: "The status it must be answered with."],
             within: [
               type: :pos_integer,
               doc: "At most this many milliseconds from the browser capture."
             ],
             app: [type: :atom, doc: "The app whose API it is; by default the step's app."]
           )

  @served observation(
            :served,
            :served,
            """
            The app's backend handled the request: a claim about the server. The
            run must record a backend span for it in the request's own trace. A
            `within:` bound reads that span's `duration_ms`; a missing span or
            duration is `unknown`. A request answered with 400 or more is `out`.
            Prove what the server stored with `record`.
            """,
            ~S|served {:graphql, "UpdateItem", :mutation}|,
            [:request],
            request: [type: @request_shape, required: true, doc: @request_doc],
            within: [
              type: :pos_integer,
              doc: "At most this many milliseconds in the server span."
            ],
            app: [type: :atom, doc: "The app whose backend it is; by default the step's app."]
          )
  @acknowledged observation(
                  :acknowledged,
                  :acknowledged,
                  """
                  The browser showed feedback for the step's action. The runner records `ack_ms`
                  from dispatch to first feedback; a missing measurement is `unknown`.
                  """,
                  ~S|acknowledged within: 100|,
                  [],
                  within: [
                    type: :pos_integer,
                    required: true,
                    doc: "At most this many milliseconds to the first visible acknowledgement."
                  ]
                )

  @visible observation(
             :visible,
             :visible,
             """
             The record bound to a fixture became visible to the app the step walks,
             as the step's `await visible:` measured it, within `within` milliseconds
             (the await's own bound when omitted). An await that timed out or failed,
             or none recorded, is `unknown`, never `in`; one that took longer is `out`.
             """,
             ~S|visible {:item, "lamp"}, within: 5_000|,
             [:visible],
             visible: [
               type: {:tuple, [:atom, @fixture_name]},
               required: true,
               doc: "`{kind, fixture}`: the probe's kind and the fixture whose record it is."
             ],
             within: [type: :pos_integer, doc: "At most this many milliseconds."]
           )

  @judged observation(
            :judged,
            :judged,
            """
            A question answered over the recorded evidence (`from`), with a written
            reason. It is never a deterministic fact: until a calibrated band admits
            it, a person decides it.
            """,
            ~S|judged :no_english_visible, from: [:figure, :a11y_text], question: "Is any label not in French?"|,
            [:name],
            name: [
              type: :atom,
              required: true,
              doc: "The judgment's name, unique in the criterion."
            ],
            question: [type: :string, required: true, doc: "The question, as asked."],
            from: [
              type: {:list, {:in, [:figure, :a11y_text, :data_model]}},
              default: [:figure, :a11y_text],
              doc: "The recorded evidence it is asked over."
            ]
          )

  @observe %Spark.Dsl.Entity{
    name: :observe,
    describe: """
    What must be observed, on the screen `act` leaves the persona on, or after
    the interactions `after` lists. `fixture` adds a fixture this block alone needs.
    """,
    examples: [
      """
      observe do
        lands_on :sign_in
      end
      """,
      """
      observe after: [row_action: {:users, "table.deactivate"}] do
        record "dana", lifecycle_status: :inactive
      end
      """
    ],
    target: Dsl.Observe,
    # Optional so that `observe after: [...] do … end`, whose keywords Elixir passes
    # apart from the `do` block, reaches the entity at all.
    args: [{:optional, :scope}],
    transform: {Dsl.Observe, :transform, []},
    imports: [AshAcceptance.Helpers],
    entities: [
      observations: [
        @rows,
        @cell,
        @text,
        @untranslated,
        @lands_on,
        @record,
        @request,
        @served,
        @acknowledged,
        @visible,
        @judged
      ]
    ],
    schema: [
      scope: [
        type:
          {:keyword_list,
           [
             after: [type: :keyword_list, doc: "Interactions, in order, before observing."],
             fixture: [type: @fixture, doc: "A fixture this block needs."],
             app: [type: :atom, doc: "The app it observes in; by default the criterion's."]
           ]},
        doc: "`after:`, `fixture:` and `app:`."
      ],
      after: [type: :keyword_list, default: [], doc: "Interactions, in order, before observing."],
      fixture: [type: @fixture, doc: "A fixture this block needs."],
      app: [type: :atom, doc: "The app it observes in; by default the criterion's."]
    ]
  }

  @criterion %Spark.Dsl.Entity{
    name: :criterion,
    describe: "One acceptance criterion, under an item.",
    examples: [
      """
      criterion :deactivating_asks_first do
        id "OFF-1/AC-1"
        risk :high
        wording given: "a person is leaving",
                when: "an administrator deactivates them",
                then: "they are asked to confirm first"
        as :tenant_admin
        given fixtures: [{:member, "dana"}]
        act row_action: {:users, "table.deactivate"}

        observe do
          text includes: [t("Deactivate")]
        end
      end
      """
    ],
    target: Dsl.Criterion,
    args: [:name],
    identifier: :name,
    entities: [observe: [@observe]],
    schema: [
      name: [type: :atom, required: true, doc: "The criterion's name in this module."],
      id: [
        type: :string,
        required: true,
        doc: "`\"<item>/AC-<n>\"`. Immutable once locked; never reused."
      ],
      version: [
        type: :pos_integer,
        default: 1,
        doc: "Bumped whenever its wording or what it observes changes."
      ],
      risk: [
        type: {:in, [:low, :medium, :high]},
        required: true,
        doc: "How much is at stake if it does not hold."
      ],
      wording: [
        type:
          {:keyword_list,
           [
             given: [type: :string, required: true],
             when: [type: :string, required: true],
             then: [type: :string, required: true]
           ]},
        required: true,
        doc: "`given:`, `when:` and `then:` prose. Part of its hash."
      ],
      as: [type: :atom, doc: "The persona role it is taken as (`AshJourneys.Persona.roles/0`)."],
      app: [
        type: :atom,
        doc:
          "The app its `act` is in, in a spec about more than one (`apps:`); by default its `default_app`."
      ],
      given: [
        type:
          {:keyword_list,
           [
             fixture: [type: @fixture, doc: "One fixture, `{kind, key}`."],
             fixtures: [type: {:list, @fixture}, doc: "Fixtures, each `{kind, key}`."],
             clock: [
               type: {:or, [{:struct, DateTime}, {:in, [:relative]}]},
               doc:
                 "A pinned instant the world's clock must be, or `:relative`: the world pins no clock."
             ]
           ]},
        doc: "The world it needs: fixtures from `AshJourneys.World.fixtures/0`, and a clock."
      ],
      act: [
        type: :keyword_list,
        doc: """
        The one interaction it is about, as `kind: target`: `open: surface`, or
        `kind: {surface, id}` (a row action, form or table id on that surface).
        """
      ],
      locale: [
        type: {:or, [:atom, {:list, :atom}]},
        doc: "The locale(s) it holds in; by default its item's."
      ],
      across: [
        type: {:keyword_list, [stacks: [type: {:list, :atom}, required: true]]},
        doc: "`stacks:`: evidence must come from runs on every one."
      ],
      deterministic: [
        type: :boolean,
        default: false,
        doc: """
        `true`: it is decided by its deterministic observations alone. It may have
        no `judged` observation, the judge does not search the evidence for a
        contradiction of it, and a compile whose every criterion is deterministic
        needs no judge. Part of its hash.
        """
      ],
      check: [
        type:
          {:keyword_list,
           [
             suite: [
               type: {:in, [:unit, :integration, :static, :script, :manual, :ci]},
               required: true,
               doc: "The host verification suite."
             ],
             test: [
               type: :string,
               doc: "An exact host test reference, such as `test/path_test.exs::case name`."
             ]
           ]},
        doc: "A recorded host check instead of a journey observation or human attestation."
      ],
      procedure: [
        type: {:list, :string},
        default: [],
        doc:
          "Human reproduction steps shown in the ceremony packet, in order. Part of the criterion hash."
      ],
      not_met: [
        type: :string,
        doc: "What the current criterion's evidence does not establish. Part of its hash."
      ],
      attested: [
        type:
          {:keyword_list,
           [
             by: [type: :atom, required: true, doc: "Who attests (a role)."],
             environment: [type: :atom, doc: "Where."]
           ]},
        doc: "`by:` a person's signed attestation is its evidence."
      ],
      retired: [
        type: :string,
        doc: "Why it no longer counts. A retired criterion keeps its id forever."
      ]
    ]
  }

  @items %Spark.Dsl.Section{
    name: :items,
    top_level?: true,
    describe: "The work items this module's criteria belong to.",
    entities: [@item]
  }

  @criteria %Spark.Dsl.Section{
    name: :criteria,
    top_level?: true,
    describe: "The criteria this module declares.",
    entities: [@criterion]
  }

  use Spark.Dsl.Extension,
    sections: [@items, @criteria],
    transformers: [AshAcceptance.Transformers.CheckCriteria],
    verifiers: [AshAcceptance.Verifiers.VerifyVocabulary]
end
