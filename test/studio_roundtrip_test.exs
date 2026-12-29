defmodule WallyWest.StudioRoundtripTest do
  use ExUnit.Case, async: false

  setup do
    Application.delete_env(:wally_west, :sandbox_fun)
    System.delete_env("WALLY_STEP_USER")
    System.delete_env("WALLY_ADMIN_TOKEN")
    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()
    WallyWest.Templates.reset()
    WallyWest.Audit.reset()

    on_exit(fn ->
      Application.delete_env(:wally_west, :sandbox_fun)
      System.delete_env("WALLY_STEP_USER")
      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
      WallyWest.Templates.reset()
      WallyWest.Audit.reset()
    end)

    :ok
  end

  test "B-1: editar e salvar pipeline no Studio visual preserva schedule, concurrency, on, parameters, keep_*, acl, retry, services, reports, max_log_bytes, cache, uses/with e campos futuros" do
    assert {:ok, _tpl} =
             WallyWest.Templates.publish(%{
               "name" => "node-ci",
               "version" => 1,
               "steps" => [
                 %{
                   "key" => "run",
                   "name" => "Run",
                   "commands" => ["${{ with.script }}"],
                   "needs" => []
                 }
               ]
             })

    initial_attrs = %{
      "name" => "studio-roundtrip-full",
      "branches" => ["main", "release/*"],
      "schedule" => %{
        "cron" => "0 3 * * *",
        "timezone" => "America/Sao_Paulo"
      },
      "concurrency" => %{
        "group" => "ci-${branch}",
        "cancel_in_progress" => true
      },
      "on" => %{
        "push" => ["main", "release/*"],
        "merge_request" => ["main"],
        "tag" => ["v*"]
      },
      "parameters" => [
        %{
          "name" => "DEPLOY_ENV",
          "type" => "choice",
          "choices" => ["staging", "prod"],
          "default" => "staging",
          "required" => true,
          "description" => "Ambiente alvo"
        },
        %{
          "name" => "DRY_RUN",
          "type" => "boolean",
          "default" => true,
          "required" => false
        }
      ],
      "keep_runs" => 25,
      "keep_days" => 30,
      "acl" => %{
        "read" => ["wally:pipeline:sre:read"],
        "operate" => ["wally:pipeline:sre:operate"]
      },
      "steps" => [
        %{
          "key" => "test",
          "name" => "Suite Elixir",
          "image" => "elixir:1.18-alpine",
          "network" => "egress",
          "commands" => ["mix test --trace"],
          "needs" => [],
          "timeout_seconds" => 180,
          "max_log_bytes" => 65_536,
          "paths" => ["reports/junit.xml"],
          "cache" => %{
            "key_files" => ["mix.lock"],
            "paths" => ["deps", "_build"]
          },
          "retry" => %{
            "max" => 3,
            "on" => ["exit_code", "timeout"]
          },
          "services" => [
            %{
              "alias" => "postgres",
              "image" => "postgres:16-alpine",
              "env" => %{"POSTGRES_PASSWORD" => "secret"}
            }
          ],
          "reports" => %{
            "junit" => ["reports/*.xml"]
          }
        },
        %{
          "key" => "lint",
          "name" => "Lint Template",
          "uses" => "node-ci@1",
          "with" => %{"script" => "npm run lint"},
          "needs" => ["test"],
          "continue_on_error" => true
        },
        %{
          "key" => "gate",
          "name" => "Aprovacao SRE",
          "approval" => %{
            "roles" => ["sre:approver"],
            "forbid_trigger_author" => true,
            "timeout_minutes" => 45
          },
          "needs" => ["lint"]
        }
      ]
    }

    assert {:ok, created} = WallyWest.create_pipeline(initial_attrs, "sre@example.internal")

    # Simula payload exato de GET /api/v1/pipelines enriquecido com campos futuros desconhecidos
    server_pipeline =
      created
      |> WallyWest.Contract.to_json()
      |> Map.put("x_future_pipeline", %{"tier" => "critical", "flags" => ["canary", "fips"]})
      |> Map.update!("steps", fn [s1, s2, s3] ->
        [
          Map.put(s1, "x_future_step", %{"matrix" => ["amd64", "arm64"]}),
          Map.put(s2, "x_step_hint", "fast-lane"),
          s3
        ]
      end)

    result =
      run_studio_node!(server_pipeline, """
      const { state, draft, syncDraft, moveStep, readDoc } = sandbox.__studio;
      state.pipelines = [inputPipeline];
      sandbox.location.hash = "#/pipelines/" + inputPipeline.id;
      syncDraft();

      // Edicao visual no Studio: renomeia o step 0 e reordena step 1 antes do step 0
      draft.steps[0].name = "Suite Elixir Auditada";
      moveStep(1, -1);
      const editedPayload = readDoc();

      // Tambem valida que navegar para #/pipelines/new limpa extra de pipeline e steps
      sandbox.location.hash = "#/pipelines/new";
      syncDraft();
      const cleanNewPayload = readDoc();

      return { editedPayload, cleanNewPayload };
      """)

    edited = result["editedPayload"]
    clean_new = result["cleanNewPayload"]

    # Metadados somente-leitura do servidor nunca vazam no payload salvo pelo Studio
    for readonly_key <-
          ~w(id inserted_at created_at updated_at schema_version definition_hash origin provider repo last_run next_fire_at action) do
      refute Map.has_key?(edited, readonly_key)
    end

    # Campos desconhecidos futuros preservados intactos em pipeline e steps
    assert edited["x_future_pipeline"] == %{"tier" => "critical", "flags" => ["canary", "fips"]}
    assert Enum.map(edited["steps"], & &1["key"]) == ["lint", "test", "gate"]

    [lint_step, test_step, gate_step] = edited["steps"]
    assert lint_step["x_step_hint"] == "fast-lane"
    assert lint_step["uses"] == "node-ci@1"
    assert lint_step["with"] == %{"script" => "npm run lint"}
    refute Map.has_key?(lint_step, "commands")

    assert test_step["name"] == "Suite Elixir Auditada"
    assert test_step["x_future_step"] == %{"matrix" => ["amd64", "arm64"]}
    assert test_step["max_log_bytes"] == 65_536
    assert test_step["retry"] == %{"max" => 3, "on" => ["exit_code", "timeout"]}

    assert test_step["services"] == [
             %{
               "alias" => "postgres",
               "image" => "postgres:16-alpine",
               "env" => %{"POSTGRES_PASSWORD" => "secret"}
             }
           ]

    assert test_step["reports"] == %{"junit" => ["reports/*.xml"]}
    assert test_step["cache"] == %{"key_files" => ["mix.lock"], "paths" => ["deps", "_build"]}
    assert test_step["network"] == "egress"

    assert gate_step["approval"] == %{
             "roles" => ["sre:approver"],
             "forbid_trigger_author" => true,
             "timeout_minutes" => 45
           }

    # Submete o payload de readDoc() diretamente em WallyWest.update_pipeline/3
    assert {:ok, updated} = WallyWest.update_pipeline(created.id, edited, "sre@example.internal")
    updated_json = WallyWest.Contract.to_json(updated)

    assert updated_json["schedule"] == %{
             "cron" => "0 3 * * *",
             "timezone" => "America/Sao_Paulo"
           }

    assert is_nil(updated_json["every_seconds"])

    assert updated_json["concurrency"] == %{
             "group" => "ci-${branch}",
             "cancel_in_progress" => true
           }

    assert updated_json["on"] == %{
             "push" => ["main", "release/*"],
             "merge_request" => ["main"],
             "tag" => ["v*"]
           }

    assert length(updated_json["parameters"]) == 2
    assert updated_json["keep_runs"] == 25
    assert updated_json["keep_days"] == 30

    assert updated_json["acl"] == %{
             "read" => ["wally:pipeline:sre:read"],
             "operate" => ["wally:pipeline:sre:operate"]
           }

    [u_lint, u_test, u_gate] = updated_json["steps"]
    assert u_lint["uses"] == "node-ci@1"
    assert u_lint["with"] == %{"script" => "npm run lint"}
    assert u_lint["continue_on_error"] == true

    assert u_test["name"] == "Suite Elixir Auditada"
    assert u_test["max_log_bytes"] == 65_536
    assert u_test["timeout_seconds"] == 180
    assert u_test["retry"] == %{"max" => 3, "on" => ["exit_code", "timeout"]}

    assert u_test["services"] == [
             %{
               "alias" => "postgres",
               "image" => "postgres:16-alpine",
               "env" => %{"POSTGRES_PASSWORD" => "secret"}
             }
           ]

    assert u_test["reports"] == %{"junit" => ["reports/*.xml"]}
    assert u_test["cache"] == %{"key_files" => ["mix.lock"], "paths" => ["deps", "_build"]}

    assert u_gate["approval"] == %{
             "roles" => ["sre:approver"],
             "forbid_trigger_author" => true,
             "timeout_minutes" => 45
           }

    # #/pipelines/new nunca herda extra da pipeline editada anteriormente
    refute Map.has_key?(clean_new, "schedule")
    refute Map.has_key?(clean_new, "concurrency")
    refute Map.has_key?(clean_new, "acl")
    refute Map.has_key?(clean_new, "x_future_pipeline")
    assert Enum.all?(clean_new["steps"], &(not Map.has_key?(&1, "retry")))
    assert Enum.all?(clean_new["steps"], &(not Map.has_key?(&1, "x_future_step")))
  end

  test "B-1: preencher every_seconds explicitamente no Studio substitui schedule sem erro INVALID_SCHEDULE" do
    assert {:ok, created} =
             WallyWest.create_pipeline(
               %{
                 "name" => "studio-roundtrip-schedule-switch",
                 "schedule" => %{
                   "cron" => "0 3 * * *",
                   "timezone" => "America/Sao_Paulo"
                 },
                 "steps" => [
                   %{
                     "key" => "ping",
                     "name" => "Ping",
                     "commands" => ["echo ok"],
                     "needs" => []
                   }
                 ]
               },
               "sre@example.internal"
             )

    server_pipeline = WallyWest.Contract.to_json(created)

    payload =
      run_studio_node!(server_pipeline, """
      const { state, draft, syncDraft, readDoc } = sandbox.__studio;
      state.pipelines = [inputPipeline];
      sandbox.location.hash = "#/pipelines/" + inputPipeline.id;
      syncDraft();

      draft.every_seconds = "120";
      return readDoc();
      """)

    assert payload["every_seconds"] == 120
    refute Map.has_key?(payload, "schedule")

    assert {:ok, updated} = WallyWest.update_pipeline(created.id, payload, "sre@example.internal")
    assert updated.every_seconds == 120
    assert is_nil(updated.schedule)
  end

  test "C-1: Studio Progressive Disclosure (?v=craft48) unifica menu .wally.json, suprime URLs quebradas de webhook em Nova pipeline, preserva inputs nas gavetas recolhidas e exibe URLs reais em Editar pipeline" do
    assert {:ok, existing} =
             WallyWest.create_pipeline(
               %{
                 "name" => "progressive-disclosure-edit",
                 "branches" => ["main"],
                 "steps" => [
                   %{
                     "key" => "build",
                     "name" => "Build",
                     "commands" => ["echo build"],
                     "needs" => []
                   }
                 ]
               },
               "sre@example.internal"
             )

    server_existing = WallyWest.Contract.to_json(existing)

    res =
      run_studio_node!(server_existing, """
      const { state, draft, syncDraft, studioView, readDoc } = sandbox.__studio;
      state.health = {
        status: "ok",
        connectors: { github: "configured", gitlab: "configured" }
      };

      // 1) #/pipelines/new: sem URLs brutas de webhook nem placeholder <id>, vínculo Git recolhido e gavetas fechadas por padrão
      sandbox.location.hash = "#/pipelines/new";
      syncDraft();
      const newHtmlUnbound = studioView();

      // Selecionar GitHub expande os campos de repositório/manifesto/origem
      draft.bindProvider = "github";
      const newHtmlGithub = studioView();

      // Preencher campos que vivem dentro das gavetas recolhidas preserva 100% no readDoc()
      draft.name = "progressive-disclosure-new";
      draft.branches = "main, staging";
      draft.every_seconds = "300";
      draft.steps[0].image = "docker.io/library/alpine:3.21";
      draft.steps[0].timeout_seconds = "240";
      draft.steps[0].paths = "dist/app.tar.gz, reports/junit.xml";
      draft.steps[0].runs_on = "linux, oci";
      const newPayload = readDoc();

      // 2) #/pipelines/:id (Editar pipeline): gaveta de gatilhos contém URL auto-roteada e URL direta real sem <id>
      state.pipelines = [inputPipeline];
      state.webhookProvider = "github";
      sandbox.location.hash = "#/pipelines/" + inputPipeline.id;
      syncDraft();
      const editHtml = studioView();

      return { newHtmlUnbound, newHtmlGithub, newPayload, editHtml };
      """)

    new_html = res["newHtmlUnbound"]
    github_html = res["newHtmlGithub"]
    new_payload = res["newPayload"]
    edit_html = res["editHtml"]

    # Menu único .wally.json com Importar, Baixar e Copiar; zero botão duplicado de Catálogo no cabeçalho
    assert new_html =~ ~s(class="studio-file-menu")
    assert new_html =~ ~s(data-action="import-wally-json")
    assert new_html =~ ~s(data-action="export-wally-json")
    assert new_html =~ ~s(data-action="copy-wally-json")
    refute new_html =~ "Catálogo GitLab / GitHub"

    # Zero URL bruta de webhook ou ?pipeline_id=<id> na criação de Nova pipeline
    refute new_html =~ "/api/v1/webhooks/"
    refute new_html =~ "pipeline_id=&lt;id&gt;"
    refute new_html =~ "pipeline_id=<id>"

    # Vínculo Git começa recolhido (hidden) quando bindProvider == "" e abre ao escolher GitHub
    assert new_html =~ ~r/class="studio-bind-expanded"[^>]*hidden/
    refute github_html =~ ~r/class="studio-bind-expanded"[^>]*hidden/
    assert github_html =~ ~s(data-focus-id="open-bind-catalog")
    assert github_html =~ ~s(data-provider="github")

    # Gavetas de Gatilhos e Opções avançadas do step iniciam fechadas (hidden), mas mantêm os inputs montados no DOM
    assert new_html =~ ~r/id="studio-triggers-panel"[^>]*hidden/
    assert new_html =~ ~r/id="step-advanced-panel"[^>]*hidden/

    for mounted_id <-
          ~w(pipeline-branches every-seconds step-image step-timeout step-paths step-runs-on) do
      assert new_html =~ ~s(id="#{mounted_id}")
    end

    # Roundtrip completo dos campos das gavetas recolhidas
    assert {:ok, created_from_new} =
             WallyWest.create_pipeline(new_payload, "sre@example.internal")

    assert created_from_new.branches == ["main", "staging"]
    assert created_from_new.every_seconds == 300
    [step0 | _] = created_from_new.steps
    assert step0.image == "docker.io/library/alpine:3.21"
    assert step0.timeout_seconds == 240
    assert step0.paths == ["dist/app.tar.gz", "reports/junit.xml"]
    assert step0.runs_on == ["linux", "oci"]

    # Em Editar pipeline (#/pipelines/:id), as URLs reais de webhook existem dentro da gaveta sem placeholder quebrado
    assert edit_html =~ "/api/v1/webhooks/github"
    assert edit_html =~ "/api/v1/webhooks/github?pipeline_id=#{existing.id}"
    refute edit_html =~ "pipeline_id=&lt;id&gt;"
    refute edit_html =~ "pipeline_id=<id>"
  end

  defp run_studio_node!(input_pipeline, body_js) do
    node = System.find_executable("node") || raise "node executable not found"
    app_js_path = Path.expand("../frontend/app.js", __DIR__)
    input_json = Jason.encode!(input_pipeline)

    runner = """
    const fs = require("fs");
    const vm = require("vm");
    const appPath = #{Jason.encode!(app_js_path)};
    const languagePath = require("path").join(require("path").dirname(appPath), "ui/language.js");
    const code = fs.readFileSync(languagePath, "utf8") + "\\n" + fs.readFileSync(appPath, "utf8");
    const inputPipeline = #{input_json};
    const noop = () => {};
    const elStub = () => ({
      addEventListener: noop,
      setAttribute: noop,
      removeAttribute: noop,
      hasAttribute: () => false,
      classList: { add: noop, remove: noop, toggle: noop, contains: () => false },
      querySelector: () => null,
      querySelectorAll: () => [],
      focus: noop,
      innerHTML: "",
      textContent: "",
      value: ""
    });
    const sandbox = {
      console,
      addEventListener: noop,
      requestAnimationFrame: noop,
      scrollTo: noop,
      innerWidth: 1600,
      setTimeout: () => 1,
      clearTimeout: noop,
      setInterval: () => 1,
      clearInterval: noop,
      URLSearchParams,
      URL: { createObjectURL: () => "", revokeObjectURL: noop },
      Blob: function() {},
      EventSource: function() { this.close = noop; this.addEventListener = noop; },
      AbortController: function() { this.abort = noop; this.signal = {}; },
      fetch: () => Promise.resolve({
        ok: true,
        status: 200,
        headers: { get: () => "application/json" },
        json: () => Promise.resolve({}),
        text: () => Promise.resolve("{}")
      }),
      location: {
        hash: "#/pipelines",
        pathname: "/",
        search: "",
        origin: "http://localhost",
        href: "http://localhost/#/pipelines",
        replace: function(h) { this.hash = h; }
      },
      history: { replaceState: noop, pushState: noop },
      localStorage: { getItem: () => null, setItem: noop, removeItem: noop },
      sessionStorage: { getItem: () => null, setItem: noop, removeItem: noop },
      navigator: { language: "pt-BR", clipboard: { writeText: () => Promise.resolve() } },
      document: {
        addEventListener: noop,
        querySelector: () => elStub(),
        documentElement: { lang: "pt-BR", getAttribute: () => "light", setAttribute: noop },
        body: elStub(),
        fonts: { ready: { then: noop } },
        getElementById: () => elStub(),
        querySelector: () => null,
        querySelectorAll: () => [],
        createElement: () => elStub(),
        activeElement: null
      }
    };
    sandbox.window = sandbox;
    sandbox.globalThis = sandbox;
    vm.createContext(sandbox);
    vm.runInContext(
      code + "\\n;globalThis.__studio = { state, draft, writeDoc, readDoc, syncDraft, moveStep, defaultSteps, studioView };",
      sandbox
    );
    const out = (function() {
      #{body_js}
    })();
    process.stdout.write(JSON.stringify(out));
    """

    {stdout, status} = System.cmd(node, ["-e", runner], stderr_to_stdout: true)
    assert status == 0, "Node VM runner failed (status #{status}):\n#{stdout}"
    Jason.decode!(stdout)
  end
end
