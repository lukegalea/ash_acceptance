defmodule AshAcceptance.AdaptersTest do
  @moduledoc """
  The adapters against stubbed HTTP: what each sends, what it reads back, and
  how each failure becomes a stop. No test here reaches a network.
  """

  # Environment variables are process-global.
  use ExUnit.Case, async: false

  import AshAcceptance.Test.Evidence

  alias AshAcceptance.Adapters.{ChatCompletions, Http, OpenAICompatible, Splash, Vllm, Voyage}
  alias AshAcceptance.{Compile, Judge}
  alias AshAcceptance.Cascade.Prompts
  alias AshAcceptance.Judge.Stop

  setup do
    vars = ~w(AA_TEST_JUDGE_URL AA_TEST_JUDGE_MODEL AA_TEST_JUDGE_KEY AA_TEST_VOYAGE_KEY)
    on_exit(fn -> Enum.each(vars, &System.delete_env/1) end)
    :ok
  end

  # A stub endpoint: sends each request to the test, answers with `answer`.
  defp http(answer) do
    test = self()

    fn request ->
      send(test, {:request, request})
      answer.(request)
    end
  end

  defp ok(body), do: {:ok, %{status: 200, body: body}}

  defp received do
    receive do
      {:request, r} -> r
    after
      0 -> flunk("no request was sent")
    end
  end

  describe "configuration" do
    test "an unset environment variable is not configured, naming the variable and never a value" do
      assert {:error, {:not_configured, detail}} =
               Splash.configure(base_url_env: "AA_TEST_JUDGE_URL", model: "m")

      assert detail =~ "AA_TEST_JUDGE_URL"

      System.put_env("AA_TEST_JUDGE_URL", "http://10.9.8.7:1234/v1")

      assert {:error, {:not_configured, detail}} =
               Splash.configure(
                 base_url_env: "AA_TEST_JUDGE_URL",
                 model_env: "AA_TEST_JUDGE_MODEL"
               )

      refute detail =~ "10.9.8.7"

      assert {:ok, %{root: "http://10.9.8.7:1234", base_url: "http://10.9.8.7:1234/v1"}} =
               Splash.configure(base_url_env: "AA_TEST_JUDGE_URL", model: "m")
    end

    test "a loaded judge's configuration is redacted when inspected" do
      System.put_env("AA_TEST_JUDGE_KEY", "the-key")
      base = [base_url: "http://user:the-key@judge.test/v1", model: "m"]
      opts = base ++ [api_key_env: "AA_TEST_JUDGE_KEY"]
      voyage = [api_key_env: "AA_TEST_JUDGE_KEY", zero_day_retention: true]

      for adapter <- [Splash, Vllm, ChatCompletions] do
        config =
          AshAcceptance.Test.StubJudge.config(ledger: [token: "the-key"])
          |> Keyword.merge(
            embedder: {Voyage, voyage},
            reranker: {AshAcceptance.Test.StubJudge, token: "the-key"},
            decider: {adapter, opts},
            verdicter: {adapter, opts}
          )

        assert {:ok, judge} = Judge.load(config)
        assert inspect(judge) =~ "decider: #{inspect(adapter)}"

        for term <- [judge, %{judge: judge}, Judge.component(judge, :decider), judge.embedder] do
          refute inspect(term, limit: :infinity) =~ "the-key"
        end

        assert {_, %{api_key: "the-key"}} = Judge.component(judge, :verdicter)
      end

      assert {:error, stop} =
               AshAcceptance.Test.StubJudge.config()
               |> Keyword.put(:decider, {Vllm, %{api_key: "the-key"}})
               |> Judge.load()

      refute inspect(stop) =~ "the-key"
    end

    test "a base URL without http or https is refused, and not quoted" do
      for adapter <- [Splash, Vllm, ChatCompletions] do
        for bad <- [
              "judge.test/v1",
              "judge.test:4000/v1",
              "ftp://judge.test",
              "http://",
              "//judge.test"
            ] do
          assert {:error, {:invalid_config, why}} = adapter.configure(base_url: bad, model: "m")
          assert why =~ "must be an http:// or https:// URL"
          refute why =~ "judge.test"
        end

        for good <- ["http://judge.test/v1", "https://judge.test", "HTTPS://judge.test/v1/"] do
          assert {:ok, _} = adapter.configure(base_url: good, model: "m")
        end
      end
    end

    test "an unconfigured adapter is judge unavailable: the load stops" do
      config =
        AshAcceptance.Test.StubJudge.config()
        |> Keyword.put(:decider, {Splash, base_url_env: "AA_TEST_JUDGE_URL", model: "m"})

      assert {:error, %Stop{stage: :decider, reason: :not_configured}} = Judge.load(config)
    end

    test "Voyage requires zero-day retention, and its key" do
      System.put_env("AA_TEST_VOYAGE_KEY", "test-key")

      assert {:error, {:zero_day_retention_not_confirmed, _}} =
               Voyage.configure(api_key_env: "AA_TEST_VOYAGE_KEY")

      assert {:error, {:zero_day_retention_not_confirmed, _}} =
               Voyage.configure(api_key_env: "AA_TEST_VOYAGE_KEY", zero_day_retention: "yes")

      assert {:error, {:not_configured, _}} =
               Voyage.configure(api_key_env: "AA_TEST_MISSING", zero_day_retention: true)

      assert {:ok, %{base_url: "https://api.voyageai.com/v1"}} =
               Voyage.configure(api_key_env: "AA_TEST_VOYAGE_KEY", zero_day_retention: true)

      config =
        AshAcceptance.Test.StubJudge.config()
        |> Keyword.put(:embedder, {Voyage, api_key_env: "AA_TEST_VOYAGE_KEY"})

      assert {:error, %Stop{stage: :embedder, reason: :zero_day_retention_not_confirmed}} =
               Judge.load(config)

      assert_raise Stop, fn -> Judge.load!(config) end
    end
  end

  describe "the HTTP seam" do
    @req %{
      method: :post,
      url: "http://10.9.8.7:1234/v1/judgments?k=v",
      headers: [],
      json: %{},
      timeout_ms: 5
    }

    test "maps failures to stop reasons, with no host in the detail" do
      cases = [
        {{:error, %{reason: :econnrefused}}, :endpoint_down},
        {{:error, %{reason: :timeout}}, :timeout},
        {{:error, :nxdomain}, :endpoint_down},
        {{:ok, %{status: 503, body: "secret body"}}, :http_error}
      ]

      for {answer, reason} <- cases do
        assert {:error, {^reason, detail}} = Http.request(%{http: fn _ -> answer end}, @req)
        refute detail =~ "10.9.8.7"
        refute detail =~ "secret body"
        refute detail =~ "k=v"
      end
    end

    test "an answer in another shape is a bad response that is not quoted" do
      for answer <- [:ok, "SECRET", {:ok, "SECRET"}, {:ok, %{status: "SECRET", body: 1}}, nil] do
        assert {:error, {:bad_response, detail}} = Http.request(%{http: fn _ -> answer end}, @req)
        refute detail =~ "SECRET"
      end
    end

    test "no more decisions run at once than the configured concurrency" do
      test = self()

      http = fn _ ->
        send(test, {:asked, self()})
        receive do: (:answer -> {:error, :closed})
      end

      candidates = for n <- 1..5, do: %{id: "A#{n}", text: "t"}

      for adapter <- [Splash, Vllm, ChatCompletions] do
        {:ok, conf} =
          adapter.configure(
            base_url: "http://judge.test/v1",
            model: "m",
            concurrency: 2,
            http: http
          )

        deciding =
          Task.async(fn -> adapter.decide(conf, Prompts.decision("c"), candidates) end)

        assert_receive {:asked, first}, 1_000
        assert_receive {:asked, second}, 1_000
        refute_receive {:asked, _}, 50

        for worker <- [first, second], do: send(worker, :answer)
        assert {:error, {:endpoint_down, _}} = Task.await(deciding)
        flush_asked()
      end
    end

    # A third may have been asked before the first error stopped the rest.
    defp flush_asked do
      receive do
        {:asked, _} -> flush_asked()
      after
        0 -> :ok
      end
    end

    test "a failing HTTP function is an error of that decision: the caller lives, nothing is logged" do
      candidates = for n <- 1..3, do: %{id: "A#{n}", text: "EVIDENCE TEXT"}

      failures = [
        {fn r -> raise ArgumentError, inspect(r) end, "ArgumentError"},
        {fn r -> exit({:failed, r}) end, "exit of a tuple"},
        {fn r -> throw(r) end, "throw of a map"},
        {fn r -> {:unexpected, r} end, "answered a tuple"},
        {fn r -> Map.fetch!(%{judge: 1}, inspect(r)) end, "KeyError"}
      ]

      for adapter <- [Splash, Vllm, ChatCompletions], {fun, type} <- failures do
        {:ok, conf} = adapter.configure(base_url: "http://judge.test/v1", model: "m", http: fun)

        {result, log} =
          ExUnit.CaptureLog.with_log(fn ->
            adapter.decide(conf, Prompts.decision("c"), candidates)
          end)

        assert {:error, {:bad_response, detail}} = result
        assert detail =~ type
        refute detail =~ "EVIDENCE"
        assert log == ""
      end
    end
  end

  describe "Splash" do
    defp splash(answer) do
      {:ok, conf} =
        Splash.configure(base_url: "http://judge.test/v1", model: "the-model", http: http(answer))

      conf
    end

    test "decides each atom on /v1/judgments, text only, with option probabilities" do
      conf =
        splash(fn _ ->
          ok(%{
            "option_ids" => ["supports", "contradicts", "irrelevant"],
            "probabilities" => [0.7, 0.2, 0.1]
          })
        end)

      request = Prompts.decision("Given a, when b, then c.")

      assert {:ok,
              [
                %{
                  answer: "supports",
                  probabilities: %{"supports" => 0.7, "contradicts" => 0.2, "irrelevant" => 0.1}
                }
              ]} =
               Splash.decide(conf, request, [%{id: "A1", text: "- heading \"People\""}])

      r = received()
      assert r.url == "http://judge.test/v1/judgments"
      assert r.json["id"] == "A1"
      assert r.json["state"]["evidence"] == %{"id" => "A1", "text" => "- heading \"People\""}
      assert Enum.map(r.json["options"], & &1["id"]) == ~w(supports contradicts irrelevant)
      assert r.json["question"] =~ "Given a, when b, then c."
      refute Map.has_key?(r.json, "image")
    end

    test "a malformed decision is a bad response" do
      conf = splash(fn _ -> ok(%{"option_ids" => ["supports"], "probabilities" => []}) end)

      assert {:error, {:bad_response, _}} =
               Splash.decide(conf, Prompts.decision("c"), [%{id: "A1", text: "t"}])
    end

    test "the verdict constrains citations to the shortlist and sends a figure with its text" do
      answer = %{
        "verdict" => "supports",
        "reason" => "the heading reads People",
        "cited_ids" => ["A1"]
      }

      conf =
        splash(fn _ ->
          ok(%{"choices" => [%{"message" => %{"content" => Jason.encode!(answer)}}]})
        end)

      shortlist = [
        %{id: "A1", text: "- heading \"People\"", kind: "text", image: nil},
        %{id: "A2", text: "- table \"People\"", kind: "figure", image: <<137, 80, 78, 71>>}
      ]

      assert {:ok, %{verdict: "supports", cited_ids: ["A1"]}} =
               Splash.verdict(conf, Prompts.verdict("The list is titled People.", shortlist))

      r = received()
      assert r.url == "http://judge.test/v1/chat/completions"
      assert r.json["model"] == "the-model"
      assert r.json["temperature"] == 0
      assert r.json["reasoning_effort"] == "none"
      schema = r.json["response_format"]["json_schema"]["schema"]
      assert schema["properties"]["cited_ids"]["items"]["enum"] == ["A1", "A2"]
      assert schema["properties"]["verdict"]["enum"] == ~w(supports contradicts insufficient)

      [_system, %{"content" => content}] = r.json["messages"]
      kinds = Enum.map(content, & &1["type"])
      image_at = Enum.find_index(kinds, &(&1 == "image_url"))
      # The image follows its atom's text, never alone.
      assert Enum.at(content, image_at - 2)["text"] =~ ~s("id":"A2")
      assert Enum.at(content, image_at)["image_url"]["url"] =~ "data:image/png;base64,"
    end

    test "an unparseable verdict is a bad response" do
      conf = splash(fn _ -> ok(%{"choices" => [%{"message" => %{"content" => "not json"}}]}) end)

      assert {:error, {:bad_response, _}} =
               Splash.verdict(conf, Prompts.verdict("c", [%{id: "A1", text: "t", image: nil}]))
    end

    test "identity lists the model, and a model the endpoint does not serve is not configured" do
      conf =
        splash(fn _ -> ok(%{"data" => [%{"id" => "the-model", "digest" => "sha256:abc"}]}) end)

      assert {:ok, %{"model" => "the-model", "digest" => "sha256:abc", "runtime" => "splash"}} =
               Splash.identity(conf)

      assert received().url == "http://judge.test/v1/models"

      conf = splash(fn _ -> ok(%{"data" => [%{"id" => "another"}]}) end)
      assert {:error, {:not_configured, _}} = Splash.identity(conf)
    end
  end

  describe "vLLM" do
    test "renormalises the top-20 logprobs over the option letters" do
      top = [
        %{"token" => "A", "logprob" => :math.log(0.6)},
        %{"token" => " B", "logprob" => :math.log(0.1)},
        %{"token" => "C", "logprob" => :math.log(0.1)},
        %{"token" => "The", "logprob" => :math.log(0.2)}
      ]

      response = %{"choices" => [%{"logprobs" => %{"content" => [%{"top_logprobs" => top}]}}]}

      assert {:ok, %{answer: "supports", probabilities: p}} =
               Vllm.probabilities(response, ~w(supports contradicts irrelevant))

      assert_in_delta p["supports"], 0.75, 1.0e-9
      assert_in_delta p["contradicts"], 0.125, 1.0e-9
      assert_in_delta p["irrelevant"], 0.125, 1.0e-9

      assert {:error, {:bad_response, _}} =
               Vllm.probabilities(
                 %{
                   "choices" => [
                     %{
                       "logprobs" => %{
                         "content" => [%{"top_logprobs" => [%{"token" => "x", "logprob" => 0}]}]
                       }
                     }
                   ]
                 },
                 ~w(a b c)
               )
    end

    test "asks for one token with top-20 logprobs, the criterion first and the atom last" do
      top = [%{"token" => "B", "logprob" => -0.1}]

      {:ok, conf} =
        Vllm.configure(
          base_url: "http://vllm.test/v1",
          model: "m",
          http:
            http(fn _ ->
              ok(%{"choices" => [%{"logprobs" => %{"content" => [%{"top_logprobs" => top}]}}]})
            end)
        )

      assert {:ok, [%{answer: "contradicts"}]} =
               Vllm.decide(conf, Prompts.decision("Given a, when b, then c."), [
                 %{id: "A1", text: "EVIDENCE TEXT"}
               ])

      r = received()
      assert r.url == "http://vllm.test/v1/chat/completions"

      assert %{"max_tokens" => 1, "temperature" => 0, "logprobs" => true, "top_logprobs" => 20} =
               r.json

      [_system, %{"content" => user}] = r.json["messages"]
      assert String.starts_with?(user, "Criterion: Given a, when b, then c.")
      assert String.ends_with?(user, ~s({"id":"A1","text":"EVIDENCE TEXT"}))
    end

    test "verdict_opts reach the verdict body: tokens and reasoning set by the host" do
      answer = %{"verdict" => "supports", "reason" => "the heading", "cited_ids" => ["A1"]}

      reply = fn _ ->
        ok(%{"choices" => [%{"message" => %{"content" => Jason.encode!(answer)}}]})
      end

      request =
        Prompts.verdict("The list is titled People.", [%{id: "A1", text: "t", image: nil}])

      {:ok, conf} =
        Vllm.configure(
          base_url: "http://vllm.test/v1",
          model: "m",
          http: http(reply),
          verdict_opts: [max_tokens: 1024, extra: %{"reasoning" => %{"effort" => "none"}}]
        )

      assert {:ok, %{verdict: "supports", cited_ids: ["A1"]}} = Vllm.verdict(conf, request)
      r = received()
      assert r.json["max_tokens"] == 1024
      assert r.json["reasoning"] == %{"effort" => "none"}

      {:ok, conf} = Vllm.configure(base_url: "http://vllm.test/v1", model: "m", http: http(reply))
      assert {:ok, _} = Vllm.verdict(conf, request)
      r = received()
      assert r.json["max_tokens"] == 600
      refute Map.has_key?(r.json, "reasoning")
    end

    test "verdict_opts that are not the verdict's options are an invalid config" do
      for bad <- [
            [max_tokens: 0],
            [attempts: 3],
            [extra: [reasoning: :none]],
            [extra: %{"pid" => self()}],
            [temperature: 1],
            %{max_tokens: 10}
          ] do
        assert {:error, {:invalid_config, _}} =
                 Vllm.configure(base_url: "http://vllm.test/v1", model: "m", verdict_opts: bad)
      end

      config =
        AshAcceptance.Test.StubJudge.config()
        |> Keyword.put(
          :verdicter,
          {Vllm, base_url: "http://vllm.test/v1", model: "m", verdict_opts: [max_tokens: -1]}
        )

      assert {:error, %Stop{stage: :verdicter, reason: :invalid_config}} = Judge.load(config)
    end

    test "without verdict_opts the verdict body is the one it was before verdict_opts" do
      answer = %{"verdict" => "supports", "reason" => "the heading", "cited_ids" => ["A1"]}

      {:ok, conf} =
        Vllm.configure(
          base_url: "http://vllm.test/v1",
          model: "m",
          http:
            http(fn _ ->
              ok(%{"choices" => [%{"message" => %{"content" => Jason.encode!(answer)}}]})
            end)
        )

      request =
        Prompts.verdict("The list is titled People.", [
          %{id: "A1", text: "People", image: nil},
          %{id: "A2", text: "a figure", kind: "figure", image: <<1, 2>>}
        ])

      assert {:ok, %{verdict: "supports"}} = Vllm.verdict(conf, request)

      assert received().json == %{
               "model" => "m",
               "messages" => [
                 %{"role" => "system", "content" => Prompts.verdict_system()},
                 %{
                   "role" => "user",
                   "content" => [
                     %{
                       "type" => "text",
                       "text" => "Criterion: The list is titled People.\n\nShortlist (2 atoms):"
                     },
                     %{"type" => "text", "text" => ~s({"id":"A1","kind":null,"text":"People"})},
                     %{
                       "type" => "text",
                       "text" => ~s({"id":"A2","kind":"figure","text":"a figure"})
                     },
                     %{"type" => "text", "text" => "Image of atom A2:"},
                     %{
                       "type" => "image_url",
                       "image_url" => %{"url" => "data:image/png;base64,AQI="}
                     },
                     %{"type" => "text", "text" => "Answer as JSON: reason, cited_ids, verdict."}
                   ]
                 }
               ],
               "max_tokens" => 600,
               "temperature" => 0,
               "response_format" => %{
                 "type" => "json_schema",
                 "json_schema" => %{
                   "name" => "verdict",
                   "strict" => true,
                   "schema" => %{
                     "type" => "object",
                     "properties" => %{
                       "reason" => %{"type" => "string"},
                       "cited_ids" => %{
                         "type" => "array",
                         "items" => %{"type" => "string", "enum" => ["A1", "A2"]}
                       },
                       "verdict" => %{
                         "type" => "string",
                         "enum" => ["supports", "contradicts", "insufficient"]
                       }
                     },
                     "required" => ["reason", "cited_ids", "verdict"],
                     "additionalProperties" => false
                   }
                 }
               }
             }

      refute_received {:request, _}
    end

    test "identity records the effective verdict_opts: configs that ask differently differ" do
      identity = fn verdict_opts ->
        {:ok, conf} =
          Vllm.configure(
            base_url: "http://vllm.test/v1",
            model: "m",
            verdict_opts: verdict_opts,
            http: http(fn _ -> ok(%{"data" => [%{"id" => "m", "digest" => "sha256:abc"}]}) end)
          )

        {:ok, identity} = Vllm.identity(conf)
        identity
      end

      default = identity.([])

      assert %{"model" => "m", "digest" => "sha256:abc", "runtime" => "vllm"} = default

      assert Jason.decode!(default["verdict_opts"]) == %{"max_tokens" => 600, "extra" => %{}}

      # Spelling out the defaults asks the same way, so it records the same.
      assert identity.(max_tokens: 600, extra: %{}) == default

      reasoning_off = identity.(max_tokens: 1024, extra: %{"reasoning" => %{"effort" => "none"}})

      assert Jason.decode!(reasoning_off["verdict_opts"]) == %{
               "max_tokens" => 1024,
               "extra" => %{"reasoning" => %{"effort" => "none"}}
             }

      assert reasoning_off != default
      assert Map.delete(reasoning_off, "verdict_opts") == Map.delete(default, "verdict_opts")
    end

    test "verdict_opts attempts points at the judge's verdict_attempts" do
      assert {:error, {:invalid_config, message}} =
               Vllm.configure(
                 base_url: "http://vllm.test/v1",
                 model: "m",
                 verdict_opts: [attempts: 3]
               )

      assert message =~ "verdict_attempts"
    end

    test "the verdict asks once, and spells out the request's rules after the shortlist" do
      answer = %{"verdict" => "insufficient", "reason" => "placeholder", "cited_ids" => []}

      {:ok, conf} =
        Vllm.configure(
          base_url: "http://vllm.test/v1",
          model: "m",
          http:
            http(fn _ ->
              ok(%{"choices" => [%{"message" => %{"content" => Jason.encode!(answer)}}]})
            end)
        )

      rules = Prompts.verdict_rules()
      shortlist = [%{id: "A1", text: "t", image: nil}]
      request = Prompts.verdict("The list is titled People.", shortlist, [rules[:reason]])

      # The adapter returns the answer as given: asking again is the cascade's.
      assert {:ok, %{verdict: "insufficient", reason: "placeholder"}} =
               Vllm.verdict(conf, request)

      r = received()
      refute_received {:request, _}
      [_system, %{"content" => content}] = r.json["messages"]
      texts = Enum.map(content, & &1["text"])

      assert Enum.take(texts, -2) == [
               "Answer as JSON: reason, cited_ids, verdict.",
               rules[:reason]
             ]
    end
  end

  describe "chat completions" do
    # A whole response of model "m", `changes` merged into it or its choice.
    defp said(content, changes \\ %{}) do
      {choice, body} = Map.split(changes, ["finish_reason", "message"])

      choice =
        Map.merge(%{"finish_reason" => "stop", "message" => %{"content" => content}}, choice)

      ok(Map.merge(%{"model" => "m", "choices" => [choice]}, body))
    end

    defp chat(answer, opts \\ []) do
      {:ok, conf} =
        ChatCompletions.configure(
          [base_url: "http://chat.test/v1", model: "m", http: http(answer)] ++ opts
        )

      conf
    end

    defp decided(answer),
      do:
        ChatCompletions.decide(chat(answer), Prompts.decision("c"), [
          %{id: "A1", text: "EVIDENCE TEXT"}
        ])

    test "decisions come back in the order of their candidates, whichever finishes first" do
      test = self()
      answers = %{"one" => "supports", "two" => "contradicts", "three" => "irrelevant"}

      http = fn %{json: %{"messages" => [_, %{"content" => content}]}} ->
        text = Enum.find(Map.keys(answers), &(content =~ ~s("text":"#{&1}")))
        send(test, {:asked, text, self()})
        receive do: (:answer -> said(~s({"answer":"#{answers[text]}","confidence":0.9})))
      end

      conf = %{chat(& &1) | http: http}
      candidates = for text <- ["one", "two", "three"], do: %{id: text, text: text}

      deciding =
        Task.async(fn -> ChatCompletions.decide(conf, Prompts.decision("c"), candidates) end)

      # The last candidate is answered, and its worker gone, before the first.
      for text <- ["three", "two", "one"] do
        assert_receive {:asked, ^text, worker}, 1_000
        ref = Process.monitor(worker)
        send(worker, :answer)
        assert_receive {:DOWN, ^ref, _, _, _}, 1_000
      end

      assert {:ok, decisions} = Task.await(deciding)
      assert Enum.map(decisions, & &1.answer) == ["supports", "contradicts", "irrelevant"]
    end

    test "a confidence that is not a number from 0 to 1 is a bad response" do
      huge = String.duplicate("9", 400)

      for bad <- [
            "95",
            "1.01",
            "-0.1",
            "-1",
            huge,
            "-" <> huge,
            "1e999",
            ~s("0.9"),
            "null",
            "true"
          ] do
        log =
          ExUnit.CaptureLog.capture_log(fn ->
            assert {:error, {:bad_response, detail}} =
                     decided(fn _ -> said(~s({"answer":"irrelevant","confidence":#{bad}})) end)

            refute detail =~ "EVIDENCE"
          end)

        refute log =~ "EVIDENCE"
      end

      for {stated, p} <- [{"0", 0.0}, {"1", 1.0}, {"1.0", 1.0}, {"0.95", 0.95}, {"0.1", 0.1}] do
        assert {:ok, [%{answer: "irrelevant", probabilities: probabilities}]} =
                 decided(fn _ -> said(~s({"answer":"irrelevant","confidence":#{stated}})) end)

        assert probabilities["irrelevant"] === p
        assert_in_delta Enum.sum(Map.values(probabilities)), 1.0, 1.0e-9
      end
    end

    test "an answer that is refused, unfinished or another model's is a bad response in both stages" do
      request = Prompts.verdict("c", [%{id: "A1", text: "t", image: nil}])
      decision = ~s({"answer":"supports","confidence":0.9})
      verdict = ~s({"verdict":"supports","reason":"the heading","cited_ids":["A1"]})

      assert {:ok, _} =
               decided(fn _ ->
                 said(decision, %{"message" => %{"content" => decision, "refusal" => nil}})
               end)

      for {changes, why} <- [
            {%{"finish_reason" => "length"}, "did not finish"},
            {%{"finish_reason" => "content_filter"}, "did not finish"},
            {%{"finish_reason" => nil}, "did not finish"},
            {%{"model" => "other"}, "names neither the configured model"},
            {%{"model" => nil}, "names neither the configured model"},
            {%{"choices" => []}, "no message"}
          ] do
        assert {:error, {:bad_response, detail}} = decided(fn _ -> said(decision, changes) end)
        assert detail =~ why

        assert {:error, {:bad_response, ^detail}} =
                 ChatCompletions.verdict(chat(fn _ -> said(verdict, changes) end), request)
      end

      for content <- [decision, verdict, nil] do
        refused = %{"message" => %{"content" => content, "refusal" => "I cannot."}}
        assert {:error, {:bad_response, why}} = decided(fn _ -> said("", refused) end)
        assert why =~ "refused"

        assert {:error, {:bad_response, ^why}} =
                 ChatCompletions.verdict(chat(fn _ -> said("", refused) end), request)
      end
    end

    test "another id is accepted only when the host names it, and the identity records it" do
      decision = ~s({"answer":"supports","confidence":0.9})
      verdict = ~s({"verdict":"supports","reason":"the heading","cited_ids":["A1"]})
      request = Prompts.verdict("c", [%{id: "A1", text: "t", image: nil}])

      ask = fn model, opts ->
        decide =
          ChatCompletions.decide(
            chat(fn _ -> said(decision, %{"model" => model}) end, opts),
            Prompts.decision("c"),
            [%{id: "A1", text: "t"}]
          )

        answer =
          ChatCompletions.verdict(
            chat(fn _ -> said(verdict, %{"model" => model}) end, opts),
            request
          )

        {elem(decide, 0), elem(answer, 0)}
      end

      named = [answer_models: ["m-2027-01-01"]]
      assert ask.("m-2027-01-01", named) == {:ok, :ok}
      assert ask.("m", named) == {:ok, :ok}
      assert ask.("m-2027-01-01", []) == {:error, :error}
      assert ask.("m-2027-02-02", named) == {:error, :error}
      assert ask.(nil, named) == {:error, :error}

      models = fn _ -> ok(%{"data" => [%{"id" => "m"}]}) end
      listed = [answer_models: ["m-b", "m-a", "m-b"]]
      assert {:ok, sorted} = ChatCompletions.identity(chat(models, listed))
      assert sorted["answer_models"] == ~s(["m-a","m-b"])

      assert {:ok, identity} = ChatCompletions.identity(chat(models, named))
      assert %{"model" => "m", "answer_models" => ~s(["m-2027-01-01"])} = identity
      assert {:ok, plain} = ChatCompletions.identity(chat(models))
      refute Map.has_key?(plain, "answer_models")

      for bad <- ["m-2027-01-01", [nil], [""], [:m], %{}] do
        assert {:error, {:invalid_config, "answer_models must be a list of model ids"}} =
                 ChatCompletions.configure(
                   base_url: "http://x/v1",
                   model: "m",
                   answer_models: bad
                 )
      end
    end

    test "extra names neither the model nor the messages, in any adapter" do
      for adapter <- [ChatCompletions, Vllm],
          extra <- [%{"model" => "x"}, %{messages: []}, %{model: "x"}] do
        assert {:error, {:invalid_config, why}} =
                 adapter.configure(
                   base_url: "http://x/v1",
                   model: "m",
                   verdict_opts: [extra: extra]
                 )

        assert why =~ "neither model nor messages"
      end

      body = OpenAICompatible.put_extra(%{"model" => "m"}, %{model: "x", top_p: 1})
      assert body == %{"model" => "m", "top_p" => 1}
    end

    test "the identity names the instrument, and the endpoint by its label or a hash" do
      models = fn _ -> ok(%{"data" => [%{"id" => "m"}]}) end

      identity = fn opts ->
        {:ok, conf} = ChatCompletions.configure([model: "m", http: http(models)] ++ opts)
        {:ok, identity} = ChatCompletions.identity(conf)
        identity
      end

      assert %{"instrument" => "chat-completions", "endpoint" => "sha256:" <> hash} =
               plain = identity.(base_url: "http://chat.test/v1")

      assert byte_size(hash) == 64
      refute inspect(plain) =~ "chat.test"

      # What may hold a credential is not in the hash.
      assert identity.(base_url: "http://user:pass@chat.test/v1/") == plain
      assert identity.(base_url: "http://chat.test/v1?key=k") == plain
      refute identity.(base_url: "http://other.test/v1") == plain

      assert %{"endpoint" => "eu-gateway"} =
               identity.(base_url: "http://chat.test/v1", endpoint: "eu-gateway")

      for bad <- ["http://chat.test/v1", "user@host", "two words", "", :eu] do
        assert {:error, {:invalid_config, why}} =
                 ChatCompletions.configure(base_url: "http://x/v1", model: "m", endpoint: bad)

        assert why =~ "endpoint must be a label"
      end
    end

    test "reads the stated confidence as the option's probability and the rest split evenly" do
      response = %{
        "choices" => [
          %{"message" => %{"content" => ~s({"answer":"contradicts","confidence":0.8})}}
        ]
      }

      assert {:ok, %{answer: "contradicts", probabilities: p}} =
               ChatCompletions.parse_decision(response, ~w(supports contradicts irrelevant))

      assert_in_delta Enum.sum(Map.values(p)), 1.0, 1.0e-9
      assert_in_delta p["contradicts"], 0.8, 1.0e-9
      assert_in_delta p["supports"], 0.1, 1.0e-9

      assert {:error, {:bad_response, _}} =
               ChatCompletions.parse_decision(
                 %{
                   "choices" => [
                     %{"message" => %{"content" => ~s({"answer":"maybe","confidence":1})}}
                   ]
                 },
                 ~w(supports contradicts irrelevant)
               )

      assert {:error, {:bad_response, _}} =
               ChatCompletions.parse_decision(%{"choices" => []}, ~w(supports))
    end

    test "asks with a json-schema answer, the criterion first and the atom last" do
      content = ~s({"answer":"contradicts","confidence":0.7})

      {:ok, conf} =
        ChatCompletions.configure(
          base_url: "http://chat.test/v1",
          model: "m",
          endpoint: "eu-gateway",
          verdict_opts: [extra: %{"reasoning" => %{"effort" => "none"}}],
          http: http(fn _ -> said(content) end)
        )

      assert {:ok, [%{answer: "contradicts"}]} =
               ChatCompletions.decide(conf, Prompts.decision("Given a, when b, then c."), [
                 %{id: "A1", text: "EVIDENCE TEXT"}
               ])

      r = received()
      assert r.url == "http://chat.test/v1/chat/completions"

      assert %{
               "model" => "m",
               "reasoning" => %{"effort" => "none"},
               "temperature" => 0,
               "response_format" => %{
                 "type" => "json_schema",
                 "json_schema" => %{
                   "name" => "decision",
                   "schema" => %{
                     "properties" => %{
                       "answer" => %{"enum" => ["supports", "contradicts", "irrelevant"]},
                       "confidence" => %{"type" => "number"}
                     }
                   }
                 }
               }
             } = r.json

      [_system, %{"content" => user}] = r.json["messages"]
      assert String.starts_with?(user, "Criterion: Given a, when b, then c.")
      assert String.ends_with?(user, ~s({"id":"A1","text":"EVIDENCE TEXT"}))
    end

    test "verdict_opts reach the verdict body, and an unset base URL names the variable" do
      answer = %{"verdict" => "supports", "reason" => "the heading", "cited_ids" => ["A1"]}

      reply = fn _ -> said(Jason.encode!(answer)) end

      request =
        Prompts.verdict("The list is titled People.", [%{id: "A1", text: "t", image: nil}])

      {:ok, conf} =
        ChatCompletions.configure(
          base_url: "http://chat.test/v1",
          model: "m",
          http: http(reply),
          verdict_opts: [max_tokens: 1024, extra: %{"reasoning" => %{"effort" => "none"}}]
        )

      assert {:ok, %{verdict: "supports", cited_ids: ["A1"]}} =
               ChatCompletions.verdict(conf, request)

      r = received()
      assert r.json["max_tokens"] == 1024
      assert r.json["reasoning"] == %{"effort" => "none"}

      assert {:error, {:not_configured, detail}} =
               ChatCompletions.configure(base_url_env: "AA_TEST_JUDGE_URL", model: "m")

      assert detail =~ "AA_TEST_JUDGE_URL"
    end
  end

  describe "Voyage" do
    defp voyage(answer, opts \\ []) do
      System.put_env("AA_TEST_VOYAGE_KEY", "test-key")

      {:ok, conf} =
        Voyage.configure(
          [api_key_env: "AA_TEST_VOYAGE_KEY", zero_day_retention: true, http: http(answer)] ++
            opts
        )

      conf
    end

    test "embeds in batches, in order, with the input type" do
      conf =
        voyage(
          fn %{json: %{"input" => input}} ->
            ok(%{
              "data" =>
                input
                |> Enum.with_index()
                |> Enum.reverse()
                |> Enum.map(fn {t, i} -> %{"index" => i, "embedding" => [String.length(t)]} end)
            })
          end,
          batch: 2
        )

      assert {:ok, [[1], [2], [3]]} = Voyage.embed(conf, ["a", "bb", "ccc"], :document)
      r1 = received()
      r2 = received()
      assert r1.url == "https://api.voyageai.com/v1/embeddings"

      assert r1.json == %{
               "input" => ["a", "bb"],
               "model" => "voyage-4",
               "input_type" => "document"
             }

      assert r2.json["input"] == ["ccc"]
      assert {"authorization", "Bearer test-key"} in r1.headers
    end

    test "reranks, best first" do
      conf =
        voyage(fn _ ->
          ok(%{
            "data" => [
              %{"index" => 1, "relevance_score" => 0.2},
              %{"index" => 0, "relevance_score" => 0.9}
            ]
          })
        end)

      assert {:ok, [%{index: 0, score: 0.9}, %{index: 1, score: 0.2}]} =
               Voyage.rerank(conf, "q", ["x", "y"], 2)

      assert %{"query" => "q", "documents" => ["x", "y"], "model" => "rerank-2.5", "top_k" => 2} =
               received().json
    end

    test "a compile sends Voyage only the claim and the matched atoms' texts, never a manifest" do
      System.put_env("AA_TEST_VOYAGE_KEY", "test-key")
      test = self()

      stub = fn %{url: url, json: json} = _request ->
        send(test, {:voyage, url, json})

        cond do
          String.ends_with?(url, "/embeddings") ->
            ok(%{
              "data" =>
                json["input"]
                |> Enum.with_index()
                |> Enum.map(fn {t, i} ->
                  %{"index" => i, "embedding" => [String.length(t) + 1.0, 1.0]}
                end)
            })

          String.ends_with?(url, "/rerank") ->
            ok(%{
              "data" =>
                json["documents"]
                |> Enum.with_index()
                |> Enum.map(fn {_d, i} -> %{"index" => i, "relevance_score" => 1.0 / (i + 1)} end)
            })
        end
      end

      voyage_opts = [api_key_env: "AA_TEST_VOYAGE_KEY", zero_day_retention: true, http: stub]

      config =
        AshAcceptance.Test.StubJudge.config()
        |> Keyword.put(:embedder, {Voyage, voyage_opts})
        |> Keyword.put(:reranker, {Voyage, voyage_opts})

      runs = [revoke("fr"), browse("fr", ~s(- heading "Personnes" [level=1]))]
      {:ok, collected} = AshAcceptance.Evidence.Collect.collect(runs, tree(), journeys())

      {:ok, _candidate} =
        Compile.run(declared(), journeys(), runs,
          tree: tree(),
          judge: config,
          world: AshAcceptance.Test.EvidenceWorld
        )

      sent = collect_voyage([])
      assert sent != []
      atom_texts = collected.atoms |> Map.values() |> MapSet.new(& &1.text)
      claims = for {_id, %{ir: ir}} <- declared(), do: Prompts.claim(ir["wording"])

      texts =
        for {_url, json} <- sent,
            t <-
              List.wrap(json["input"]) ++ List.wrap(json["documents"]) ++ List.wrap(json["query"]),
            do: t

      for t <- texts do
        assert MapSet.member?(atom_texts, t) or Enum.any?(claims, &String.starts_with?(t, &1)) or
                 t =~ ~r/heading "People"|button "Save"|main heading reads People/,
               "sent something that is not an atom's text or a claim: #{inspect(t)}"
      end

      for {_url, json} <- sent do
        assert Map.keys(json) -- ~w(input model input_type query documents top_k) == []
        refute Jason.encode!(json) =~ ~s("steps")
        refute Jason.encode!(json) =~ tree().commit
      end
    end

    defp collect_voyage(acc) do
      receive do
        {:voyage, url, json} -> collect_voyage([{url, json} | acc])
      after
        0 -> Enum.reverse(acc)
      end
    end
  end

  test "the shared verdict schema names the shortlist only" do
    assert OpenAICompatible.schema(["A1"])["json_schema"]["strict"] == true
  end
end
