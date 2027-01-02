defmodule AshAcceptance.Test.Evidence do
  @moduledoc """
  Fixture: recorded runs of the test journeys, built as manifests, for the
  evidence compiler. Every value is hand-written so a test can compute its
  facts by hand.
  """

  alias AshAcceptance.Evidence.Run
  alias AshJourneys.Manifest

  @commit String.duplicate("a", 40)
  @tree_id String.duplicate("b", 40)
  @capture ~w(a11y audit data_model expectations interactions url)

  def tree, do: %{commit: @commit, id: @tree_id}

  def journeys do
    {:ok, journeys} =
      AshJourneys.Lock.declared([
        AshAcceptance.Test.Journeys,
        AshAcceptance.Test.RegressionJourneys
      ])

    journeys
  end

  def declared(modules \\ [AshAcceptance.Test.OffboardingSpec]) do
    {:ok, declared} = AshAcceptance.Specs.declared(modules)
    declared
  end

  # A full, bound attestation entry for a declared `attested` criterion, as
  # `mix ash_acceptance.attest` would write it.
  def attested_entry(id \\ "OFF-1/AC-4", by \\ "qa") do
    {:ok, entry} =
      AshAcceptance.Attestation.entry(declared(), id,
        by: by,
        at: "2026-12-01T09:00:00Z"
      )

    entry
  end

  # --- what a page showed ---------------------------------------------------------

  def a11y(text),
    do: %{"status" => "measured", "region" => "surface", "text" => text, "redacted" => 0}

  def unmeasured,
    do: %{"status" => "unmeasured", "reason" => "errored", "detail" => "the capture errored"}

  def url(path), do: %{"status" => "measured", "path" => path}

  def data_model(records, opts \\ []) do
    total = Keyword.get(opts, :total, length(records))

    %{
      "status" => "measured",
      "surface_id" => "people",
      "redacted" => 0,
      "value" => %{
        "records" => records,
        "query" => %{
          "hasMore" => Keyword.get(opts, :has_more, total > length(records)),
          "totalCount" => total,
          "page" => 1,
          "pageSize" => 25
        }
      }
    }
  end

  def person(id, email, status_shown, status) do
    %{
      "id" => id,
      "email" => email,
      "lifecycle_status" => status_shown,
      "_values" => %{"email" => email, "lifecycle_status" => status}
    }
  end

  def people("fr", dana_status \\ "inactive") do
    [
      person("u-admin", "admin@example.com", "Actif", "active"),
      person(
        "u-dana",
        "dana@example.com",
        if(dana_status == "inactive", do: "Inactif", else: "Actif"),
        dana_status
      )
    ]
  end

  def people_en(dana_status \\ "inactive") do
    [
      person("u-admin", "admin@example.com", "Active", "active"),
      person(
        "u-dana",
        "dana@example.com",
        if(dana_status == "inactive", do: "Inactive", else: "Active"),
        dana_status
      )
    ]
  end

  def people_text("fr"),
    do:
      ~s(- heading "Personnes" [level=1]\n- table "Personnes":\n  - row "admin@example.com Actif"\n  - row "dana@example.com Inactif")

  def people_text("en"),
    do:
      ~s(- heading "People" [level=1]\n- table "People":\n  - row "admin@example.com Active"\n  - row "dana@example.com Inactive")

  # --- steps and runs ---------------------------------------------------------------

  def step(name, actor, opts \\ []) do
    %Manifest.Step{
      name: name,
      actor: actor,
      status: Keyword.get(opts, :status, :passed),
      attempts: Keyword.get(opts, :attempts, 1),
      snapshot: %{
        "url" => url(Keyword.get(opts, :path, "/")),
        "a11y" => Keyword.get(opts, :a11y, unmeasured()),
        "data_model" => Keyword.get(opts, :data_model, unmeasured())
      },
      interactions: Keyword.get(opts, :interactions, []),
      expectations: Keyword.get(opts, :expectations, []),
      audit: [],
      figures: Keyword.get(opts, :figures, [])
    }
  end

  def manifest(journey, locale, steps, opts \\ []) do
    %{ir: ir, hash: hash} = journeys()[journey]

    %Manifest{
      run_id: Keyword.get(opts, :run_id, "ci-1"),
      commit: @commit,
      journey: journey,
      version: ir["version"],
      declaration_hash: Keyword.get(opts, :declaration_hash, hash),
      locale: locale,
      environment: :test,
      browser: %{name: "chromium", version: "1", executable: "chromium"},
      status: if(Enum.any?(steps, &(&1.status == :failed)), do: :failed, else: :passed),
      capture: @capture,
      tree: Keyword.get(opts, :tree, %{commit: @commit, id: @tree_id, clean: true}),
      stack: Keyword.get(opts, :stack),
      retries: Keyword.get(opts, :retries, 0),
      texts: Keyword.get(opts, :texts, %{}),
      steps: steps
    }
  end

  def run(manifest, opts \\ []) do
    Run.new(manifest,
      ref: AshAcceptance.Evidence.Atom.sha256(:erlang.term_to_binary(manifest)),
      figures: opts[:figures]
    )
  end

  @doc "A first-attempt run of the revoke journey in `locale`, every step passing."
  def revoke(locale, opts \\ []) do
    people = if locale == "fr", do: people("fr"), else: people_en()

    steps = [
      step("find_the_person", "admin",
        path: "/people",
        a11y: Keyword.get(opts, :find_a11y, a11y(people_text(locale))),
        data_model:
          data_model(if locale == "fr", do: people("fr", "active"), else: people_en("active")),
        interactions: [
          %{"node" => 0, "type" => "open", "surface" => "people", "status" => "performed"}
        ],
        figures: Keyword.get(opts, :figures, [])
      ),
      step("deactivate", "admin",
        path: "/people",
        a11y: a11y(people_text(locale)),
        data_model: Keyword.get(opts, :deactivate_data_model, data_model(people)),
        interactions: [
          %{
            "node" => 0,
            "type" => "row_action",
            "surface" => "people",
            "id" => "people.deactivate",
            "record" => "u-dana",
            "status" => Keyword.get(opts, :deactivate, "performed")
          }
        ],
        expectations: [
          %{
            "node" => 1,
            "type" => "expect",
            "status" => Keyword.get(opts, :record_expectation, "passed")
          }
        ]
      ),
      step("signed_out", "leaver",
        path: "/sign_in",
        a11y: a11y(~s(- heading "Sign in" [level=1])),
        interactions: [
          %{"node" => 0, "type" => "open", "surface" => "home", "status" => "performed"}
        ],
        expectations: [
          %{"node" => 1, "type" => "expect", "status" => Keyword.get(opts, :lands_on, "passed")}
        ]
      )
    ]

    steps =
      Enum.map(steps, &Map.merge(&1, Keyword.get(opts, :step_overrides, %{})[&1.name] || %{}))

    run(manifest("revoke_a_leavers_access", locale, steps, opts), opts)
  end

  @doc "A run of the regression-only journey in `locale`, showing `text`."
  def browse(locale, text, opts \\ []) do
    steps = [
      step("look", "admin",
        path: "/people",
        a11y: a11y(text),
        interactions: [
          %{"node" => 0, "type" => "open", "surface" => "people", "status" => "performed"}
        ]
      )
    ]

    run(manifest("browse_people", locale, steps, Keyword.put_new(opts, :run_id, "ci-regression")))
  end
end

defmodule AshAcceptance.Test.EvidenceWorld do
  @moduledoc false
  @behaviour AshAcceptance.Evidence.World

  @emails %{"admin" => "admin@example.com", "dana" => "dana@example.com"}

  @impl true
  def row(["user", key], _context) do
    case @emails[key] do
      nil -> :unknown
      email -> {:ok, %{"email" => email}}
    end
  end

  def row(_fixture, _context), do: :unknown

  @impl true
  def attribute(["user", key], "email", _opts, _context),
    do: Map.fetch(@emails, key) |> ok_or_unknown()

  def attribute(_fixture, _attribute, _opts, _context), do: :unknown

  defp ok_or_unknown({:ok, v}), do: {:ok, v}
  defp ok_or_unknown(:error), do: :unknown
end

defmodule AshAcceptance.Test.MemoryLedger do
  @moduledoc "Fixture: a ledger that sends each entry to a process, or fails."
  @behaviour AshAcceptance.Ledger

  @impl true
  def configure(opts), do: {:ok, Map.new(opts)}

  @impl true
  def record(%{fail: true}, _entry), do: {:error, :disk_full}

  def record(conf, entry) do
    if pid = conf[:pid], do: send(pid, {:ledger, entry})
    :ok
  end
end

defmodule AshAcceptance.Test.StubJudge do
  @moduledoc """
  Fixture: every judge component, answering from its options. `fail:` names a
  call (`:embed`, `:rerank`, `:decide`, `:verdict`, `:identity`) that answers
  `{reason, detail}`; `decide:` maps a candidate's text to `{answer, p}`;
  `verdict:` maps the request to the verdict (or to `{:error, {reason,
  detail}}`, answered as it is); `sleep:` delays every call.
  """

  @behaviour AshAcceptance.Judge.Component
  @behaviour AshAcceptance.Judge.Embedder
  @behaviour AshAcceptance.Judge.Reranker
  @behaviour AshAcceptance.Judge.Decider
  @behaviour AshAcceptance.Judge.Verdicter

  @impl AshAcceptance.Judge.Component
  def configure(opts) do
    case opts[:configure] do
      nil -> {:ok, Map.new(opts)}
      error -> {:error, error}
    end
  end

  @impl AshAcceptance.Judge.Component
  def identity(conf) do
    with :ok <- fail(conf, :identity),
         do:
           {:ok,
            Map.merge(
              %{
                "model" => conf[:model] || "stub",
                "digest" => conf[:reports_digest],
                "runtime" => "stub"
              },
              if(conf[:instrument], do: %{"instrument" => conf[:instrument]}, else: %{})
            )}
  end

  @impl AshAcceptance.Judge.Embedder
  def embed(conf, texts, _type) do
    with :ok <- fail(conf, :embed) do
      {:ok, Enum.map(texts, &vector/1)}
    end
  end

  # A bag of letters: enough to rank by overlap, and deterministic.
  defp vector(text) do
    counts = text |> String.downcase() |> String.to_charlist() |> Enum.frequencies()
    Enum.map(?a..?z, &((counts[&1] || 0) + 0.01))
  end

  @impl AshAcceptance.Judge.Reranker
  def rerank(conf, query, documents, top_k) do
    with :ok <- fail(conf, :rerank) do
      words = words(query)

      {:ok,
       documents
       |> Enum.with_index()
       |> Enum.map(fn {d, i} ->
         %{index: i, score: MapSet.size(MapSet.intersection(words, words(d)))}
       end)
       |> Enum.sort_by(&{-&1.score, &1.index})
       |> Enum.take(top_k)}
    end
  end

  defp words(text),
    do: ~r/\w+/u |> Regex.scan(String.downcase(text)) |> List.flatten() |> MapSet.new()

  @impl AshAcceptance.Judge.Decider
  def decide(conf, _request, candidates) do
    with :ok <- fail(conf, :decide) do
      decide = conf[:decide] || fn _text -> {"supports", 0.9} end

      {:ok,
       Enum.map(candidates, fn %{text: text} ->
         {answer, p} = decide.(text)
         rest = (1 - p) / 2

         probabilities =
           Map.new(
             ~w(supports contradicts irrelevant),
             &{&1, if(&1 == answer, do: p, else: rest)}
           )

         %{answer: answer, probabilities: probabilities}
       end)}
    end
  end

  @impl AshAcceptance.Judge.Verdicter
  def verdict(conf, request) do
    with :ok <- fail(conf, :verdict) do
      if pid = conf[:pid], do: send(pid, {:verdict_request, request})

      case conf[:verdict] do
        nil ->
          [first | _] = request["shortlist"]

          {:ok,
           %{
             verdict: "supports",
             reason: "the shortlist shows it",
             cited_ids: [first.id],
             confidence: 0.9
           }}

        fun ->
          case fun.(request) do
            {:error, _} = error -> error
            answer -> {:ok, answer}
          end
      end
    end
  end

  defp fail(conf, call) do
    if s = conf[:sleep], do: Process.sleep(s)

    case conf[:fail] do
      {^call, {reason, detail}} -> {:error, {reason, detail}}
      _ -> :ok
    end
  end

  @doc "A judge configuration of stubs, `overrides` per component."
  def config(overrides \\ []) do
    base = Keyword.get(overrides, :all, [])

    [
      embedder: {__MODULE__, base ++ Keyword.get(overrides, :embedder, [])},
      reranker: {__MODULE__, base ++ Keyword.get(overrides, :reranker, [])},
      decider: {__MODULE__, base ++ Keyword.get(overrides, :decider, [])},
      verdicter: {__MODULE__, base ++ Keyword.get(overrides, :verdicter, [])},
      ledger: {AshAcceptance.Test.MemoryLedger, Keyword.get(overrides, :ledger, [])}
    ] ++ Keyword.get(overrides, :settings, [])
  end
end

defmodule AshAcceptance.Test.NetworkCalled do
  defexception message: "a component was called"
end

defmodule AshAcceptance.Test.RaisingJudge do
  @moduledoc "Fixture: every component raises when called, so a test proves nothing called one."

  @behaviour AshAcceptance.Judge.Component
  @behaviour AshAcceptance.Judge.Embedder
  @behaviour AshAcceptance.Judge.Reranker
  @behaviour AshAcceptance.Judge.Decider
  @behaviour AshAcceptance.Judge.Verdicter

  alias AshAcceptance.Test.NetworkCalled

  @impl AshAcceptance.Judge.Component
  def configure(_opts), do: raise(NetworkCalled, "configure was called")
  @impl AshAcceptance.Judge.Component
  def identity(_conf), do: raise(NetworkCalled, "identity was called")
  @impl AshAcceptance.Judge.Embedder
  def embed(_conf, _texts, _type), do: raise(NetworkCalled, "embed was called")
  @impl AshAcceptance.Judge.Reranker
  def rerank(_conf, _query, _documents, _top_k), do: raise(NetworkCalled, "rerank was called")
  @impl AshAcceptance.Judge.Decider
  def decide(_conf, _request, _candidates), do: raise(NetworkCalled, "decide was called")
  @impl AshAcceptance.Judge.Verdicter
  def verdict(_conf, _request), do: raise(NetworkCalled, "verdict was called")
end
