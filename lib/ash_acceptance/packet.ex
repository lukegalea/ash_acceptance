defmodule AshAcceptance.Packet do
  @moduledoc """
  A self-contained, content-addressed HTML review packet for one candidate.

  It contains every criterion and its wording/verdict, declared reproduction steps,
  the first-attempt journey runs the candidate used, inline screenshots, and optional
  trace links. A candidate's runs are never silently omitted: the caller must provide
  the exact manifests whose digests the candidate records. The HTML embeds figures
  as data URIs, so it remains reviewable after the Actions artifact is downloaded.

  `build/4` is pure apart from reading figure bytes through each run's figure reader.
  The returned manifest pins the candidate, run manifests, figure bytes and HTML. A
  PDF renderer may use `figures/1` and the same packet manifest; the chain entry binds
  both artifact digests after rendering.
  """

  alias AshAcceptance.{Candidate, Chain, Evidence, Info, Plan, Specs}
  alias AshAcceptance.Evidence.Run
  alias AshJourneys.Raster
  alias AshJourneys.Manifest.Measurement

  @enforce_keys [:html, :manifest, :manifest_sha256, :figures]
  defstruct [:html, :manifest, :manifest_sha256, :figures, :criteria, :runs, :candidate]

  @type t :: %__MODULE__{
          html: binary(),
          manifest: map(),
          manifest_sha256: String.t(),
          figures: %{String.t() => binary()},
          criteria: [map()],
          runs: [map()],
          candidate: map()
        }

  @doc "Builds the packet for a verified candidate, using its declared specs, journeys and runs."
  @spec build(Candidate.t() | map(), Specs.declared(), map(), [Run.t()], keyword()) ::
          {:ok, t()} | {:error, String.t()}
  def build(candidate, declared, journeys, runs, opts \\ []) do
    candidate =
      if match?(%Candidate{}, candidate), do: Candidate.to_json(candidate), else: candidate

    with :ok <- Candidate.verify(candidate),
         {:ok, used_runs} <- used_runs(candidate, runs, journeys),
         {:ok, figures} <- collect_figures(used_runs),
         {:ok, criteria} <- criteria(candidate, declared, journeys),
         run_views <- Enum.map(used_runs, &run_view(&1, figures, opts)),
         criteria <- link_evidence(criteria, run_views),
         html <- render_html(candidate, criteria, run_views),
         manifest <- manifest(candidate, criteria, run_views, html),
         manifest_sha256 <- Chain.digest(manifest) do
      {:ok,
       %__MODULE__{
         html: html,
         manifest: manifest,
         manifest_sha256: manifest_sha256,
         figures: figures,
         criteria: criteria,
         runs: run_views,
         candidate: candidate
       }}
    end
  end

  @doc "Rechecks the packet's HTML and manifest digests before storage or signing."
  @spec verify(t()) :: :ok | {:error, String.t()}
  def verify(%__MODULE__{} = packet) do
    cond do
      Evidence.Atom.sha256(packet.html) != packet.manifest["html_sha256"] ->
        {:error, "packet HTML does not match its manifest"}

      Chain.digest(packet.manifest) != packet.manifest_sha256 ->
        {:error, "packet manifest does not match manifest_sha256"}

      true ->
        :ok
    end
  end

  @doc "Adds an AshPaper render's identity and digest, then re-hashes the manifest."
  @spec with_pdf(t(), map()) :: t()
  def with_pdf(%__MODULE__{} = packet, rendered) when is_map(rendered) do
    manifest =
      Map.merge(packet.manifest, %{
        "pdf_sha256" => Map.fetch!(rendered, :digest),
        "pdf_document_id" => Map.fetch!(rendered, :document_id),
        "pdf_pages" => Map.fetch!(rendered, :page_count),
        "pdf_layout_hash" => Map.fetch!(rendered, :layout_hash),
        "pdf_theme_hash" => Map.fetch!(rendered, :theme_hash),
        "pdf_pins" => Map.fetch!(rendered, :pins)
      })

    %{packet | manifest: manifest, manifest_sha256: Chain.digest(manifest)}
  end

  @doc "Checks the stored PDF bytes against the digest in a packet manifest."
  @spec verify_pdf(t(), binary()) :: :ok | {:error, String.t()}
  def verify_pdf(%__MODULE__{} = packet, bytes) when is_binary(bytes) do
    if Evidence.Atom.sha256(bytes) == packet.manifest["pdf_sha256"],
      do: :ok,
      else: {:error, "packet PDF does not match its manifest"}
  end

  @doc "The inline figure assets keyed by their verified file SHA-256."
  @spec figures(t()) :: %{String.t() => binary()}
  def figures(%__MODULE__{figures: figures}), do: figures

  defp used_runs(candidate, runs, journeys) do
    wanted =
      candidate["runs"]
      |> Enum.filter(&is_binary(&1["manifest_sha256"]))
      |> Map.new(fn run -> {run_key(run), run["manifest_sha256"]} end)

    supplied =
      Enum.reduce(runs, %{}, fn
        %Run{manifest: manifest, ref: ref} = run, acc ->
          Map.put(acc, run_key(manifest), {ref, run})

        _other, acc ->
          acc
      end)

    missing = Map.keys(wanted) -- Map.keys(supplied)

    bad_digest =
      Enum.find(wanted, fn {key, digest} ->
        case supplied[key] do
          {^digest, _run} -> false
          _other -> true
        end
      end)

    cond do
      missing != [] ->
        {:error,
         "packet is missing candidate run(s): #{Enum.map_join(missing, ", ", &inspect/1)}"}

      bad_digest != nil ->
        {key, expected} = bad_digest
        {actual, _run} = supplied[key]

        {:error,
         "run #{inspect(key)} manifest digest is #{actual}, candidate records #{expected}"}

      true ->
        selected =
          wanted
          |> Map.keys()
          |> Enum.sort()
          |> Enum.map(fn key -> supplied[key] |> elem(1) end)

        validate_run_declarations(selected, journeys)
    end
  end

  defp validate_run_declarations(runs, journeys) do
    Enum.reduce_while(runs, {:ok, []}, fn %Run{manifest: manifest} = run, {:ok, acc} ->
      journey_id = Map.get(manifest, :journey, Map.get(manifest, "journey"))
      journey_version = Map.get(manifest, :version, Map.get(manifest, "version"))

      declaration_hash =
        Map.get(manifest, :declaration_hash, Map.get(manifest, "declaration_hash"))

      case journeys[journey_id] do
        %{hash: ^declaration_hash, ir: %{"version" => ^journey_version}} ->
          {:cont, {:ok, [run | acc]}}

        _ ->
          {:halt,
           {:error,
            "run #{inspect(run_key(manifest))} does not match the current journey declaration"}}
      end
    end)
    |> case do
      {:ok, runs} -> {:ok, Enum.reverse(runs)}
      error -> error
    end
  end

  defp run_key(%{
         "run_id" => run_id,
         "journey" => journey,
         "locale" => locale,
         "attempt" => attempt
       }),
       do: {run_id, journey, locale, attempt}

  defp run_key(%{run_id: run_id, journey: journey, locale: locale, retries: retries}),
    do: {run_id, journey, locale, retries + 1}

  defp collect_figures(runs) do
    Enum.reduce_while(runs, {:ok, %{}}, fn %Run{} = run, {:ok, assets} ->
      manifest = run.manifest

      Enum.reduce_while(manifest.steps, {:ok, assets}, fn step, {:ok, assets} ->
        Enum.reduce_while(step.figures, {:ok, assets}, fn figure, {:ok, assets} ->
          with {:ok, bytes} <- read_figure(run, figure.file),
               true <- Evidence.Atom.sha256(bytes) == figure.file_sha256,
               {:ok, raster} <- Raster.decode(bytes),
               true <- Raster.hash(raster) == figure.raster_sha256 do
            {:cont, {:ok, Map.put(assets, figure.file_sha256, bytes)}}
          else
            false ->
              {:halt,
               {:error, "figure #{figure.file} does not match its recorded file or raster digest"}}

            {:error, reason} ->
              {:halt, {:error, "figure #{figure.file} could not be verified: #{inspect(reason)}"}}
          end
        end)
        |> case do
          {:ok, assets} -> {:cont, {:ok, assets}}
          error -> {:halt, error}
        end
      end)
      |> case do
        {:ok, assets} -> {:cont, {:ok, assets}}
        error -> {:halt, error}
      end
    end)
  end

  defp read_figure(%Run{figures: reader}, file) when is_function(reader, 1), do: reader.(file)
  defp read_figure(_run, _file), do: {:error, :figures_not_at_hand}

  defp criteria(candidate, declared, journeys) do
    with {:ok, specs} <-
           Specs.declared(Map.values(declared) |> Enum.map(& &1.module) |> Enum.uniq()),
         :ok <- validate_criteria_declarations(candidate["criteria"], specs) do
      plan = Plan.plan(specs, journeys)
      planned = Map.new(plan["criteria"], &{&1["id"], &1})

      {:ok,
       Enum.map(candidate["criteria"], fn result ->
         entry = specs[result["id"]]
         ir = entry && entry.ir
         plan_entry = planned[result["id"]]
         item_title = if entry, do: Info.item_of(entry.module, entry.criterion).title

         %{
           "id" => result["id"],
           "item" => result["item"],
           "item_title" => item_title,
           "risk" => result["risk"],
           "version" => result["version"],
           "verdict" => result["verdict"],
           "status" => result["status"],
           "given" => get_in(ir, ["wording", "given"]) || result["claim"],
           "when" => get_in(ir, ["wording", "when"]),
           "then" => get_in(ir, ["wording", "then"]),
           "not_met" => ir["not_met"],
           "procedure" => procedure(ir, plan_entry),
           "check_suite" => get_in(ir, ["check", "suite"]),
           "test_reference" => get_in(ir, ["check", "test"]),
           "reasons" => result["reasons"] || [],
           "journeys" => (plan_entry && plan_entry["candidates"]) || [],
           "checks" => result["checks"] || []
         }
       end)}
    end
  end

  defp validate_criteria_declarations(criteria, specs) do
    Enum.reduce_while(criteria, :ok, fn result, :ok ->
      entry = specs[result["id"]]

      cond do
        result["kind"] in ["observed", "check", "attested", "retired"] and is_nil(entry) ->
          {:halt, {:error, "candidate criterion #{result["id"]} no longer has a declaration"}}

        entry && entry.hash != result["hash"] ->
          {:halt,
           {:error, "candidate criterion #{result["id"]} differs from its current declaration"}}

        true ->
          {:cont, :ok}
      end
    end)
  end

  defp procedure(%{"procedure" => steps}, _plan) when is_list(steps) and steps != [], do: steps

  defp procedure(_ir, %{"candidates" => [_ | _] = candidates}) do
    for candidate <- candidates,
        do: "Follow journey #{candidate["journey"]}, step #{candidate["step"]}."
  end

  defp procedure(_ir, _plan), do: []

  defp link_evidence(criteria, runs) do
    Enum.map(criteria, fn criterion ->
      steps =
        for candidate <- criterion["journeys"],
            run <- runs,
            run["journey"] == candidate["journey"],
            step <- run["steps"],
            step["name"] == candidate["step"],
            do: %{
              "journey" => run["journey"],
              "step" => step["name"],
              "locale" => run["locale"],
              "anchor" => step["anchor"]
            }

      Map.put(criterion, "evidence_steps", steps)
    end)
  end

  defp run_view(%Run{manifest: manifest} = run, figures, opts) do
    steps =
      Enum.map(manifest.steps, fn step ->
        narration =
          manifest.texts
          |> Enum.filter(fn {key, _text} ->
            String.starts_with?(key, step.name <> ".narration.")
          end)
          |> Enum.sort_by(fn {key, _text} -> key end)
          |> Enum.map(&elem(&1, 1))

        %{
          "anchor" => step_anchor(manifest.run_id, manifest.journey, manifest.locale, step.name),
          "name" => step.name,
          "label" => step.label,
          "status" => to_string(step.status),
          "narration" => narration,
          "trace_id" => Map.get(step, :trace_id),
          "trace_url" => trace_url(Map.get(step, :trace_id), step, opts),
          "ack_ms" => Map.get(step, :ack_ms),
          "span_ids" => step.span_ids,
          "requests" => step.requests,
          "figures" =>
            Enum.map(step.figures, fn figure ->
              a11y =
                case Measurement.presence(figure.a11y) do
                  :measured -> figure.a11y["text"]
                  _other -> nil
                end

              %{
                "name" => figure.name,
                "file" => figure.file,
                "sha256" => figure.file_sha256,
                "raster_sha256" => figure.raster_sha256,
                "alt" => a11y || List.first(narration) || figure.name,
                "data_uri" =>
                  "data:image/png;base64," <> Base.encode64(figures[figure.file_sha256])
              }
            end)
        }
      end)

    %{
      "run_id" => manifest.run_id,
      "journey" => manifest.journey,
      "locale" => manifest.locale,
      "stack" => manifest.stack,
      "status" => to_string(manifest.status),
      "manifest_sha256" => run.ref,
      "steps" => steps
    }
  end

  defp step_anchor(run_id, journey, locale, step),
    do: anchor(Enum.join([run_id, journey, locale, step], ":"))

  defp trace_url(nil, _step, _opts), do: nil

  defp trace_url(trace_id, step, opts) do
    target =
      case Keyword.get(opts, :trace_url) do
        fun when is_function(fun, 2) -> fun.(trace_id, step)
        fun when is_function(fun, 1) -> fun.(trace_id)
        template when is_binary(template) -> String.replace(template, "%{trace_id}", trace_id)
        _none -> nil
      end

    if safe_url?(target), do: target
  end

  defp safe_url?(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host, userinfo: nil}
      when scheme in ["https", "http"] and is_binary(host) ->
        true

      _other ->
        false
    end
  end

  defp safe_url?(_url), do: false

  defp manifest(candidate, criteria, runs, html) do
    %{
      "format" => 1,
      "tree" => candidate["tree"],
      "candidate_sha256" => candidate["digest"],
      "criteria" =>
        Enum.map(criteria, fn criterion ->
          Map.take(criterion, [
            "id",
            "item",
            "item_title",
            "verdict",
            "status",
            "risk",
            "version",
            "given",
            "when",
            "then",
            "not_met",
            "procedure",
            "test_reference",
            "check_suite",
            "reasons",
            "journeys",
            "evidence_steps",
            "checks"
          ])
        end),
      "runs" =>
        Enum.map(runs, &Map.take(&1, ["run_id", "journey", "locale", "stack", "manifest_sha256"])),
      "figures" =>
        for(
          run <- runs,
          step <- run["steps"],
          figure <- step["figures"],
          do: Map.take(figure, ["name", "sha256", "raster_sha256"])
        ),
      "band_table" => band_table(candidate),
      "html_sha256" => Evidence.Atom.sha256(html)
    }
  end

  # The band table the candidate's judged results were banded under, as the
  # candidate records it (`AshAcceptance.Bands.record/1`): `nil` with no
  # certified table, or when nothing was judged. A candidate compiled before
  # the certification was recorded names only the version.
  defp band_table(candidate) do
    case get_in(candidate, ["versions", "judge"]) do
      %{"band_table_certification" => table} -> table
      %{"band_table" => version} when is_binary(version) -> %{"version" => version}
      _ -> nil
    end
  end

  defp render_html(candidate, criteria, runs) do
    summary = candidate["summary"] || %{}

    [
      "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">",
      "<title>Acceptance ceremony — ",
      escape(candidate["tree"]["commit"]),
      "</title>",
      "<style>",
      stylesheet(),
      "</style></head><body>",
      "<header><p class=\"eyebrow\">Acceptance ceremony</p><h1>",
      escape(candidate["tree"]["commit"]),
      "</h1>",
      "<p>Candidate SHA-256: <code>",
      escape(candidate["digest"]),
      "</code></p>",
      "<p><a href=\"candidate.json\">Download the verified candidate JSON</a></p>",
      "<p class=\"summary\">",
      summary_text(summary),
      "</p>",
      band_table_html(candidate),
      "</header>",
      "<nav><h2>Acceptance criteria</h2><ol>",
      Enum.map(criteria, &criterion_link/1),
      "</ol><h2>Journey runs</h2><ol>",
      Enum.map(runs, &run_link/1),
      "</ol></nav><main><section><h2>Criteria</h2>",
      Enum.map(criteria, &criterion_html/1),
      "</section><section><h2>Journey evidence</h2>",
      Enum.map(runs, &run_html/1),
      "</section></main><footer><p>Generated from the candidate and recorded first-attempt evidence. The repository declarations remain authoritative.</p></footer></body></html>"
    ]
    |> IO.iodata_to_binary()
  end

  defp criterion_link(criterion) do
    [
      "<li><a href=\"#criterion-",
      anchor(criterion["id"]),
      "\">",
      escape(criterion["id"]),
      "</a> <span class=\"verdict ",
      escape(criterion["verdict"]),
      "\">",
      escape(criterion["verdict"]),
      "</span></li>"
    ]
  end

  defp run_link(run) do
    id = run_anchor(run)

    [
      "<li><a href=\"#run-",
      id,
      "\">",
      escape(run["journey"]),
      " (",
      escape(run["locale"]),
      ")</a></li>"
    ]
  end

  defp criterion_html(criterion) do
    procedure =
      case criterion["procedure"] do
        [] ->
          if criterion["check_suite"] == "manual" or criterion["status"] == "attested",
            do: "<p class=\"missing\">No reproducible procedure is declared.</p>",
            else: ""

        steps ->
          ["<h4>Reproduce</h4><ol>", Enum.map(steps, &["<li>", escape(&1), "</li>"]), "</ol>"]
      end

    check_reference =
      if is_binary(criterion["test_reference"]) do
        [
          "<p>Host check (",
          escape(criterion["check_suite"]),
          "): <code>",
          escape(criterion["test_reference"]),
          "</code></p>"
        ]
      else
        ""
      end

    evidence_steps =
      case criterion["evidence_steps"] do
        [] ->
          if criterion["journeys"] == [],
            do: "",
            else: "<p class=\"missing\">No recorded journey run matches the planned step.</p>"

        steps ->
          [
            "<h4>Recorded journey evidence</h4><ul>",
            Enum.map(steps, fn step ->
              [
                "<li><a href=\"#step-",
                step["anchor"],
                "\">",
                escape(step["journey"] <> " / " <> step["step"] <> " (" <> step["locale"] <> ")"),
                "</a></li>"
              ]
            end),
            "</ul>"
          ]
      end

    [
      "<article class=\"criterion\" id=\"criterion-",
      anchor(criterion["id"]),
      "\">",
      "<h3>",
      escape(criterion["item_title"] || criterion["id"]),
      " — ",
      escape(criterion["verdict"]),
      "</h3>",
      "<p class=\"id\"><code>",
      escape(criterion["id"]),
      "</code>; risk: ",
      escape(criterion["risk"]),
      "; plan: ",
      escape(criterion["status"]),
      "</p>",
      definition("Given", criterion["given"]),
      definition("When", criterion["when"]),
      definition("Then", criterion["then"]),
      definition("Evidence limitations", criterion["not_met"]),
      procedure,
      check_reference,
      evidence_steps,
      if(criterion["reasons"] == [],
        do: "",
        else: [
          "<h4>Evidence / reasons</h4><ul>",
          Enum.map(criterion["reasons"], &["<li>", escape(&1), "</li>"]),
          "</ul>"
        ]
      ),
      "</article>"
    ]
  end

  defp definition(_label, nil), do: ""
  defp definition(label, text), do: ["<p><strong>", label, ":</strong> ", escape(text), "</p>"]

  defp run_html(run) do
    [
      "<article class=\"run\" id=\"run-",
      run_anchor(run),
      "\"><h3>",
      escape(run["journey"]),
      " — ",
      escape(run["locale"]),
      "</h3>",
      "<p>Status: ",
      escape(run["status"]),
      "; manifest SHA-256: <code>",
      escape(run["manifest_sha256"]),
      "</code></p>",
      Enum.map(run["steps"], &step_html/1),
      "</article>"
    ]
  end

  defp step_html(step) do
    trace =
      if is_binary(step["trace_url"]) and is_binary(step["trace_id"]) do
        [
          "<p><a href=\"",
          escape(step["trace_url"]),
          "\" rel=\"noopener noreferrer\">Open trace ",
          escape(step["trace_id"]),
          "</a></p>"
        ]
      else
        if is_binary(step["trace_id"]),
          do: ["<p>Trace ID: <code>", escape(step["trace_id"]), "</code></p>"],
          else: ""
      end

    acknowledgement =
      case step["ack_ms"] do
        duration_ms when is_integer(duration_ms) ->
          ["<p>Client acknowledgement: ", Integer.to_string(duration_ms), " ms</p>"]

        _other ->
          ""
      end

    [
      "<section class=\"step\" id=\"step-",
      step["anchor"],
      "\"><h4>",
      escape(step["label"] || step["name"]),
      " <small>",
      escape(step["status"]),
      "</small></h4>",
      if(step["narration"] == [],
        do: "",
        else: [
          "<ol class=\"narration\">",
          Enum.map(step["narration"], &["<li>", escape(&1), "</li>"]),
          "</ol>"
        ]
      ),
      trace,
      acknowledgement,
      Enum.map(step["figures"], &figure_html/1),
      request_table(step["requests"]),
      "</section>"
    ]
  end

  defp figure_html(figure) do
    [
      "<figure><img src=\"",
      figure["data_uri"],
      "\" alt=\"",
      escape(figure["alt"]),
      "\"><figcaption>",
      escape(figure["name"]),
      " · SHA-256 <code>",
      escape(figure["sha256"]),
      "</code></figcaption></figure>"
    ]
  end

  defp request_table([]), do: ""

  defp request_table(requests) do
    [
      "<details><summary>Recorded requests</summary><ul>",
      Enum.map(requests, fn request ->
        [
          "<li>",
          escape(request["method"] || ""),
          " ",
          escape(request["route"] || ""),
          " — HTTP ",
          escape(to_string(request["status"] || "unanswered")),
          if(is_integer(request["duration_ms"]),
            do: [" in ", Integer.to_string(request["duration_ms"]), " ms"],
            else: ""
          ),
          if(is_map(request["server"]),
            do: [" · server span ", escape(request["server"]["span_id"] || "")],
            else: ""
          ),
          "</li>"
        ]
      end),
      "</ul></details>"
    ]
  end

  defp band_table_html(candidate) do
    judged? = get_in(candidate, ["versions", "judge"]) != nil

    case band_table(candidate) do
      %{"version" => version, "certified_by" => by} = table ->
        [
          "<p class=\"band-table\"><strong>Band table ",
          escape(version),
          "</strong>, certified by ",
          escape(by),
          if(table["certified_at"], do: [" at ", escape(table["certified_at"])], else: ""),
          if(table["family"], do: [" for model family ", escape(table["family"])], else: ""),
          if(table["instrument"],
            do: [" read by instrument ", escape(table["instrument"])],
            else: ""
          ),
          minimum(table),
          ". A judged result it admits is a fact; any other judged result is review.</p>"
        ]

      %{"version" => version} ->
        [
          "<p class=\"band-table\"><strong>Band table ",
          escape(version),
          "</strong> (who certified it was not recorded in this candidate). ",
          "A judged result it admits is a fact; any other judged result is review.</p>"
        ]

      nil when judged? ->
        "<p class=\"band-table\"><strong>No certified band table.</strong> Every judged result is review until a person certifies one.</p>"

      nil ->
        ""
    end
  end

  # A candidate compiled before the minimum was certified does not record one.
  defp minimum(%{"min_confidence" => min}) when is_number(min),
    do: ", at verdict confidence #{min} or more"

  defp minimum(%{"min_confidence" => nil}),
    do: "; it states no minimum verdict confidence, so it admits nothing"

  defp minimum(_table), do: ""

  defp summary_text(summary) do
    Enum.map_join(
      ~w(met not_met insufficient review attested unreachable retired),
      " · ",
      fn verdict ->
        "#{Map.get(summary, verdict, 0)} #{verdict}"
      end
    )
  end

  defp run_anchor(run), do: anchor(Enum.join([run["run_id"], run["journey"], run["locale"]], ":"))

  defp anchor(value), do: value |> Evidence.Atom.sha256() |> String.slice(0, 12)

  defp escape(nil), do: ""

  defp escape(value) do
    value
    |> to_string()
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&#39;")
  end

  defp stylesheet do
    "body{font:16px/1.5 system-ui,sans-serif;max-width:1200px;margin:0 auto;padding:2rem;color:#17212b}" <>
      "header{border-bottom:1px solid #ccd3d9;padding-bottom:1rem;margin-bottom:2rem}.eyebrow{letter-spacing:.08em;text-transform:uppercase}" <>
      "nav{background:#f4f6f7;padding:1rem 1.5rem;margin-bottom:2rem}main{display:grid;grid-template-columns:1fr;gap:2rem}" <>
      "article{border:1px solid #ccd3d9;border-radius:8px;padding:1rem;margin:1rem 0;break-inside:avoid}.criterion{break-inside:avoid}" <>
      ".verdict{font-weight:700}.met{color:#17643a}.not_met,.missing{color:#9e2727}.insufficient,.review{color:#795600}figure{margin:1rem 0}img{max-width:100%;height:auto;border:1px solid #ccd3d9}figcaption,small{color:#5d6872}code{overflow-wrap:anywhere}footer{margin-top:3rem;color:#5d6872}" <>
      "@media print{body{max-width:none;padding:0}nav{break-after:page}a{color:inherit;text-decoration:none}article{break-inside:avoid}}"
  end
end
