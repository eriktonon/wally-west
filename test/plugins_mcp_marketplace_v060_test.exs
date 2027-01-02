defmodule WallyWest.PluginsMcpMarketplaceV060Test do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias WallyWest.Router

  @opts Router.init([])

  @builtin_plugin_refs [
    "secops-cve-scan@1",
    "sbom-cyclonedx@1",
    "oci-hardened-build@1",
    "eks-rollout@1",
    "aks-rollout@1",
    "aks-deploy@1",
    "node-ci-guard@1",
    "cosign-attest@1"
  ]

  @marketplace_slugs [
    "aws-eks-gitops-deploy",
    "azure-aks-acr-deploy",
    "nodejs-typescript-ci",
    "rust-microservice-hardened",
    "go-microservice-distroless",
    "secops-cve-sbom-gate"
  ]

  @expected_mcp_tools [
    "wally_get_schema",
    "wally_lint_pipeline",
    "wally_list_plugins",
    "wally_list_marketplace",
    "wally_get_marketplace_blueprint",
    "wally_list_secret_names",
    "wally_diagnose_run",
    "wally_save_pipeline",
    "wally_system_status",
    "wally_list_pipelines",
    "wally_list_runs",
    "wally_trigger_run",
    "wally_cancel_run",
    "wally_decide_approval",
    "wally_simulate_dag"
  ]

  @env_vars ~w(
    WALLY_ADMIN_TOKEN
    WALLY_MASTER_KEY
    WALLY_MASTER_KEY_PREVIOUS
    WALLY_MCP_MODE
    WALLY_MCP_MODE_LOCKED
    WALLY_STEP_USER
    WALLY_TOKEN
    WALLY_URL
  )

  @app_keys [
    :sandbox_fun,
    :oci_runtime,
    :role,
    :templates_path
  ]

  setup do
    wait_idle_local_jobs()

    saved_env = Map.new(@env_vars, &{&1, System.get_env(&1)})
    saved_app = Map.new(@app_keys, &{&1, Application.fetch_env(:wally_west, &1)})

    tmp_tpl_dir = Path.join(System.tmp_dir!(), "wally-v060-tpl-" <> WallyWest.Ids.new())
    File.mkdir_p!(tmp_tpl_dir)

    Enum.each(@env_vars, &System.delete_env/1)
    System.put_env("WALLY_MASTER_KEY", "test-master-key-v060-suite-minimum-32-bytes!!")
    Application.delete_env(:wally_west, :sandbox_fun)
    Application.delete_env(:wally_west, :oci_runtime)
    Application.delete_env(:wally_west, :role)
    Application.put_env(:wally_west, :templates_path, Path.join(tmp_tpl_dir, "templates.json"))

    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()
    WallyWest.Integrations.reset()
    WallyWest.Runners.reset()
    WallyWest.Templates.reset()
    WallyWest.Audit.reset()
    WallyWest.CommitStatus.reset()
    if Process.whereis(WallyWest.ScmPoller), do: WallyWest.ScmPoller.reset()

    on_exit(fn ->
      wait_idle_local_jobs()

      Enum.each(saved_env, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      Enum.each(saved_app, fn
        {k, :error} -> Application.delete_env(:wally_west, k)
        {k, {:ok, v}} -> Application.put_env(:wally_west, k, v)
      end)

      if Process.whereis(WallyWest.ScmPoller), do: WallyWest.ScmPoller.reset()
      WallyWest.CommitStatus.reset()
      WallyWest.Templates.reset()
      WallyWest.Runners.reset()
      WallyWest.Integrations.reset()
      WallyWest.Audit.reset()
      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
      _ = File.rm_rf(tmp_tpl_dir)
    end)

    :ok
  end

  describe "1. Step Plugins (WallyWest.Plugins, /api/v1/plugins, WALLY_INPUT_* e C11/Runner)" do
    test "1.1 GET /api/v1/plugins lista os 6 built-ins, filtra por category e source, isola /api/v1/templates e publica plugin customizado auditado" do
      templates_0 =
        conn(:get, "/api/v1/templates")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert templates_0["data"] == []

      all_plugins =
        conn(:get, "/api/v1/plugins")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert Enum.map(all_plugins["data"], & &1["ref"]) == @builtin_plugin_refs

      assert Enum.all?(
               all_plugins["data"],
               &(&1["kind"] == "plugin" and &1["source"] == "builtin")
             )

      secops_only =
        conn(:get, "/api/v1/plugins?category=secops")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert Enum.map(secops_only["data"], & &1["ref"]) == [
               "secops-cve-scan@1",
               "sbom-cyclonedx@1"
             ]

      custom_empty =
        conn(:get, "/api/v1/plugins?source=custom")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert custom_empty["data"] == []

      single_builtin =
        conn(:get, "/api/v1/plugins/secops-cve-scan/1")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert single_builtin["ref"] == "secops-cve-scan@1"
      assert Enum.any?(single_builtin["inputs"], &(&1["env"] == "WALLY_INPUT_TARGET"))

      custom_payload = %{
        "name" => "sre-canary-probe",
        "version" => 1,
        "title" => "SRE Canary Probe",
        "description" => "Valida contrato tipado WALLY_INPUT_* sem interpolação shell.",
        "category" => "secops",
        "tags" => ["sre", "canary", "appsec"],
        "inputs" => [
          %{
            "name" => "service_slug",
            "type" => "string",
            "required" => true,
            "pattern" => "^[a-z0-9-]{2,40}$",
            "description" => "Identificador do serviço monitorado."
          },
          %{
            "name" => "mode",
            "type" => "choice",
            "choices" => ["fast", "strict"],
            "default" => "strict"
          },
          %{
            "name" => "retries",
            "type" => "integer",
            "default" => 2
          },
          %{
            "name" => "enforce_gate",
            "type" => "boolean",
            "default" => true
          }
        ],
        "steps" => [
          %{
            "key" => "probe",
            "name" => "Canary Probe",
            "commands" => [
              "printf '%s:%s:%s:%s\\n' \"$WALLY_INPUT_SERVICE_SLUG\" \"$WALLY_INPUT_MODE\" \"$WALLY_INPUT_RETRIES\" \"$WALLY_INPUT_ENFORCE_GATE\""
            ],
            "needs" => []
          }
        ]
      }

      created_custom =
        json_conn(:post, "/api/v1/plugins", custom_payload)
        |> Router.call(@opts)
        |> decode_json!(201)

      assert created_custom["ref"] == "sre-canary-probe@1"
      assert created_custom["source"] == "custom"
      assert created_custom["kind"] == "plugin"

      # Duplicata do mesmo plugin customizado -> 409 PLUGIN_VERSION_EXISTS
      dup_custom =
        json_conn(:post, "/api/v1/plugins", custom_payload)
        |> Router.call(@opts)
        |> decode_json!(409)

      assert dup_custom["error"] == "PLUGIN_VERSION_EXISTS"

      # Tentativa de sobrescrever built-in imutável -> 409 PLUGIN_VERSION_EXISTS
      dup_builtin =
        json_conn(
          :post,
          "/api/v1/plugins",
          Map.merge(custom_payload, %{"name" => "secops-cve-scan", "version" => 1})
        )
        |> Router.call(@opts)
        |> decode_json!(409)

      assert dup_builtin["error"] == "PLUGIN_VERSION_EXISTS"

      # Filtros ?source=builtin e ?source=custom + ?category=secops
      builtins_after =
        conn(:get, "/api/v1/plugins?source=builtin")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert Enum.map(builtins_after["data"], & &1["ref"]) == @builtin_plugin_refs

      customs_after =
        conn(:get, "/api/v1/plugins?source=custom")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert Enum.map(customs_after["data"], & &1["ref"]) == ["sre-canary-probe@1"]

      secops_merged =
        conn(:get, "/api/v1/plugins?category=secops")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert Enum.map(secops_merged["data"], & &1["ref"]) == [
               "secops-cve-scan@1",
               "sbom-cyclonedx@1",
               "sre-canary-probe@1"
             ]

      # /api/v1/templates continua 100% isolado ([])
      templates_after =
        conn(:get, "/api/v1/templates")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert templates_after["data"] == []

      # Trilha de auditoria contém plugin.publish
      audit =
        conn(:get, "/api/v1/audit?resource=plugin")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert Enum.any?(audit["data"], fn entry ->
               entry["action"] == "plugin.publish" and
                 entry["resource_id"] == "sre-canary-probe@1"
             end)
    end

    test "1.2 Blindagem AppSec: bloqueio de ${{ with.x }}, anti-spoofing de WALLY_INPUT_*, inputs desconhecidos/ausentes e metacaracteres de shell" do
      # 1) Plugin customizado tentando interpolar ${{ with.x }} -> 422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN
      raw_interp_plugin = %{
        "name" => "unsafe-raw-plugin",
        "version" => 1,
        "inputs" => [%{"name" => "x", "type" => "string", "required" => true}],
        "steps" => [
          %{
            "key" => "boom",
            "name" => "Boom",
            "commands" => ["echo ${{ with.x }}"],
            "needs" => []
          }
        ]
      }

      err_raw =
        json_conn(:post, "/api/v1/plugins", raw_interp_plugin)
        |> Router.call(@opts)
        |> decode_json!(422)

      assert err_raw["error"] == "PLUGIN_RAW_INTERPOLATION_FORBIDDEN"

      # Encadeamento de plugin para template bruto também é proibido com 422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN
      assert {:ok, _} =
               WallyWest.publish_template(%{
                 "name" => "legacy-tpl",
                 "version" => 1,
                 "steps" => [
                   %{
                     "key" => "raw",
                     "name" => "Raw",
                     "commands" => ["echo ${{ with.msg }}"],
                     "needs" => []
                   }
                 ]
               })

      chain_raw_err =
        json_conn(:post, "/api/v1/plugins", %{
          "name" => "plugin-chaining-raw",
          "version" => 1,
          "steps" => [
            %{
              "key" => "delegate",
              "name" => "Delegate",
              "uses" => "legacy-tpl@1",
              "with" => %{"msg" => "hi"},
              "needs" => []
            }
          ]
        })
        |> Router.call(@opts)
        |> decode_json!(422)

      assert chain_raw_err["error"] == "PLUGIN_RAW_INTERPOLATION_FORBIDDEN"

      # 2) Tentativa autoral de declarar WALLY_INPUT_TARGET em pipeline.env -> 422 INVALID_ENV
      spoof_pipe_env = %{
        "name" => "spoof-pipeline-env",
        "env" => %{"WALLY_INPUT_TARGET" => "/etc/shadow"},
        "steps" => [
          %{"key" => "s1", "name" => "S1", "commands" => ["echo hi"], "needs" => []}
        ]
      }

      err_pipe_env =
        json_conn(:post, "/api/v1/pipelines", spoof_pipe_env)
        |> Router.call(@opts)
        |> decode_json!(422)

      assert err_pipe_env["error"] == "INVALID_ENV"

      err_pipe_lint =
        json_conn(:post, "/api/v1/pipelines/lint", spoof_pipe_env)
        |> Router.call(@opts)
        |> decode_json!(422)

      assert err_pipe_lint["error"] == "INVALID_ENV"

      # 3) Tentativa autoral de declarar WALLY_INPUT_TARGET em step.env -> 422 INVALID_ENV
      spoof_step_env = %{
        "name" => "spoof-step-env",
        "steps" => [
          %{
            "key" => "s1",
            "name" => "S1",
            "env" => %{"WALLY_INPUT_TARGET" => "/etc/passwd"},
            "commands" => ["echo hi"],
            "needs" => []
          }
        ]
      }

      err_step_env =
        json_conn(:post, "/api/v1/pipelines", spoof_step_env)
        |> Router.call(@opts)
        |> decode_json!(422)

      assert err_step_env["error"] == "INVALID_ENV"

      # 4) Chave desconhecida em with -> 422 UNKNOWN_PLUGIN_INPUT
      unknown_with_pipe = %{
        "name" => "unknown-with-key",
        "steps" => [
          %{
            "key" => "scan",
            "name" => "Scan",
            "uses" => "secops-cve-scan@1",
            "with" => %{"target" => ".", "undeclared_flag" => "evil"},
            "needs" => []
          }
        ]
      }

      err_unknown_with =
        json_conn(:post, "/api/v1/pipelines", unknown_with_pipe)
        |> Router.call(@opts)
        |> decode_json!(422)

      assert err_unknown_with["error"] == "UNKNOWN_PLUGIN_INPUT"

      # 5) Campo obrigatório ausente -> 422 MISSING_PLUGIN_INPUT
      missing_req_pipe = %{
        "name" => "missing-required-input",
        "steps" => [
          %{
            "key" => "deploy",
            "name" => "Deploy EKS",
            "uses" => "eks-rollout@1",
            "with" => %{
              "deployment" => "payments-api",
              "container" => "payments-api",
              "image_uri" => "123456789012.dkr.ecr.us-east-1.amazonaws.com/payments:v1"
            },
            "needs" => []
          }
        ]
      }

      err_missing_req =
        json_conn(:post, "/api/v1/pipelines", missing_req_pipe)
        |> Router.call(@opts)
        |> decode_json!(422)

      assert err_missing_req["error"] == "MISSING_PLUGIN_INPUT"

      # 6) Metacaracteres de shell em target do secops-cve-scan@1 -> 422 INVALID_PLUGIN_INPUT
      for malicious_target <- [
            ".; id",
            "; id",
            "$(whoami)",
            "reports\nid",
            "`uname -a`",
            "dir | cat /etc/passwd"
          ] do
        inj_pipe = %{
          "name" => "shell-injection-attempt",
          "steps" => [
            %{
              "key" => "scan",
              "name" => "Scan",
              "uses" => "secops-cve-scan@1",
              "with" => %{"target" => malicious_target},
              "needs" => []
            }
          ]
        }

        err_inj =
          json_conn(:post, "/api/v1/pipelines", inj_pipe)
          |> Router.call(@opts)
          |> decode_json!(422)

        assert err_inj["error"] == "INVALID_PLUGIN_INPUT",
               "target malicioso #{inspect(malicious_target)} deveria falhar com INVALID_PLUGIN_INPUT"
      end
    end

    test "1.3 Execução real E2E de pipeline com secops-cve-scan@1 e sbom-cyclonedx@1 + pass-through C11 de WALLY_INPUT_*" do
      # Prova determinística no código C11 (c_src/wally_step_helper.c) que scrub_step_environ preserva WALLY_INPUT_<NOME>
      # e limpa WALLY_MASTER_KEY, WALLY_ADMIN_TOKEN, WALLY_INPUT_ (sufixo vazio) e AWS_SECRET_ACCESS_KEY
      if gcc = System.find_executable("gcc") do
        c_dir = Path.join(System.tmp_dir!(), "wally-c11-plugin-env-" <> WallyWest.Ids.new())
        File.mkdir_p!(c_dir)
        on_exit(fn -> File.rm_rf(c_dir) end)

        helper_src = Path.expand("../c_src/wally_step_helper.c", __DIR__)
        probe_src = Path.join(c_dir, "probe_scrub.c")
        probe_bin = Path.join(c_dir, "probe_scrub")

        File.write!(probe_src, """
        #define main wally_helper_orig_main
        #include #{Jason.encode!(helper_src)}
        #undef main

        int main(void) {
            if (scrub_step_environ() != 0) return 2;
            const char *t = getenv("WALLY_INPUT_TARGET");
            const char *s = getenv("WALLY_INPUT_SEVERITY");
            if (!t || strcmp(t, "./services/api") != 0) return 10;
            if (!s || strcmp(s, "CRITICAL") != 0) return 11;
            if (getenv("WALLY_INPUT_") != NULL) return 12;
            if (getenv("WALLY_MASTER_KEY") != NULL) return 13;
            if (getenv("WALLY_ADMIN_TOKEN") != NULL) return 14;
            if (getenv("AWS_SECRET_ACCESS_KEY") != NULL) return 15;
            printf("C11_SCRUB_OK:%s:%s\\n", t, s);
            return 0;
        }
        """)

        {gcc_out, gcc_rc} =
          System.cmd(
            gcc,
            ["-std=c11", "-O2", "-Wall", "-Wextra", "-Werror", probe_src, "-o", probe_bin],
            stderr_to_stdout: true
          )

        assert gcc_rc == 0, "Falha ao compilar probe C11 de wally_step_helper.c: #{gcc_out}"

        {probe_out, probe_rc} =
          System.cmd(
            probe_bin,
            [],
            env: [
              {"WALLY_INPUT_TARGET", "./services/api"},
              {"WALLY_INPUT_SEVERITY", "CRITICAL"},
              {"WALLY_INPUT_", "must-be-scrubbed"},
              {"WALLY_MASTER_KEY", "must-be-scrubbed-key"},
              {"WALLY_ADMIN_TOKEN", "must-be-scrubbed-token"},
              {"AWS_SECRET_ACCESS_KEY", "must-be-scrubbed-aws"}
            ],
            stderr_to_stdout: true
          )

        assert probe_rc == 0, "Probe C11 retornou rc=#{probe_rc}: #{probe_out}"
        assert String.trim(probe_out) == "C11_SCRUB_OK:./services/api:CRITICAL"
      end

      pipe =
        json_conn(:post, "/api/v1/pipelines", %{
          "name" => "e2e-secops-plugins-v060",
          "steps" => [
            %{
              "key" => "cve-step",
              "name" => "Run CVE Scan Plugin",
              "uses" => "secops-cve-scan@1",
              "with" => %{
                "target" => ".",
                "severity" => "CRITICAL",
                "fail_on_vuln" => false,
                "output_file" => "reports/cve-scan.json"
              },
              "paths" => ["reports/cve-scan.json"],
              "needs" => []
            },
            %{
              "key" => "sbom-step",
              "name" => "Run SBOM CycloneDX Plugin",
              "uses" => "sbom-cyclonedx@1",
              "with" => %{
                "target" => ".",
                "format" => "cyclonedx-json",
                "output_file" => "reports/sbom.cdx.json"
              },
              "paths" => ["reports/sbom.cdx.json"],
              "needs" => []
            },
            %{
              "key" => "verify-reports",
              "name" => "Verify Downstream Plugin Artifacts",
              "commands" => [
                "test -s \"$WALLY_ARTIFACTS/cve-step/cve-scan.json\"",
                "test -s \"$WALLY_ARTIFACTS/sbom-step/sbom.cdx.json\"",
                "echo REPORTS_VERIFIED_OK"
              ],
              "needs" => ["cve-step", "sbom-step"]
            }
          ]
        })
        |> Router.call(@opts)
        |> decode_json!(201)

      trig =
        json_conn(:post, "/api/v1/pipelines/#{pipe["id"]}/triggers", %{"kind" => "manual"})
        |> Router.call(@opts)
        |> decode_json!(201)

      run = await_run_terminal!(trig["id"], 8_000)
      assert run["status"] == "succeeded", "Run falhou inesperadamente: #{inspect(run)}"

      cve_step = Enum.find(run["steps"], &(&1["key"] == "cve-step"))
      sbom_step = Enum.find(run["steps"], &(&1["key"] == "sbom-step"))
      verify_step = Enum.find(run["steps"], &(&1["key"] == "verify-reports"))

      assert cve_step["status"] == "succeeded"
      assert sbom_step["status"] == "succeeded"
      assert verify_step["status"] == "succeeded"

      cve_dl =
        conn(:get, "/api/v1/jobs/#{cve_step["job_id"]}/artifacts/cve-scan.json")
        |> Router.call(@opts)

      assert cve_dl.status == 200
      cve_report = Jason.decode!(cve_dl.resp_body)
      assert is_map(cve_report)

      if cve_report["scanner"] == "posix-manifest-audit" do
        assert cve_report["schema"] == "wally.secops.cve-scan.v1"
        assert cve_report["target"] == "."
        assert cve_report["severity"] == "CRITICAL"
        assert cve_report["fail_on_vuln"] == false
        assert is_list(cve_report["vulnerabilities"])
      end

      sbom_dl =
        conn(:get, "/api/v1/jobs/#{sbom_step["job_id"]}/artifacts/sbom.cdx.json")
        |> Router.call(@opts)

      assert sbom_dl.status == 200
      sbom_report = Jason.decode!(sbom_dl.resp_body)
      assert sbom_report["bomFormat"] == "CycloneDX"
      assert is_binary(sbom_report["specVersion"])
      assert is_list(sbom_report["components"])
    end

    test "1.4 WallyWest.Runner.Agent remoto preserva WALLY_INPUT_* no bundle de claim e executa plugin tipado E2E" do
      {srv, base_url} = start_bandit_controller!()
      on_exit(fn -> stop_bandit_controller(srv) end)

      reg =
        json_conn(:post, "/api/v1/runners", %{
          "name" => "runner-plugin-e2e",
          "tags" => ["remote-plugin"],
          "slots" => 2
        })
        |> Router.call(@opts)
        |> decode_json!(201)

      assert {:ok, _} =
               WallyWest.publish_plugin(%{
                 "name" => "remote-env-echo",
                 "version" => 1,
                 "title" => "Remote Env Echo",
                 "category" => "secops",
                 "inputs" => [
                   %{
                     "name" => "service_tag",
                     "type" => "string",
                     "required" => true,
                     "pattern" => "^[a-z0-9._-]+$"
                   },
                   %{
                     "name" => "threshold",
                     "type" => "integer",
                     "default" => 95
                   }
                 ],
                 "steps" => [
                   %{
                     "key" => "emit",
                     "name" => "Emit JSON",
                     "commands" => [
                       "mkdir -p out",
                       "printf '{\"service_tag\":\"%s\",\"threshold\":%s}\\n' \"$WALLY_INPUT_SERVICE_TAG\" \"$WALLY_INPUT_THRESHOLD\" > out/remote-plugin.json"
                     ],
                     "paths" => ["out/remote-plugin.json"],
                     "needs" => []
                   }
                 ]
               })

      # 1º: Valida diretamente a estrutura do bundle serializado em POST /api/v1/runners/claim
      claim_pipe =
        json_conn(:post, "/api/v1/pipelines", %{
          "name" => "bundle-inspect-pipe",
          "steps" => [
            %{
              "key" => "inspect-plugin",
              "name" => "Inspect Bundle",
              "runs_on" => ["claim-only"],
              "uses" => "remote-env-echo@1",
              "with" => %{"service_tag" => "payments-v060", "threshold" => 99},
              "needs" => []
            }
          ]
        })
        |> Router.call(@opts)
        |> decode_json!(201)

      reg_claim_only =
        json_conn(:post, "/api/v1/runners", %{
          "name" => "runner-claim-inspector",
          "tags" => ["claim-only"],
          "slots" => 1
        })
        |> Router.call(@opts)
        |> decode_json!(201)

      json_conn(:post, "/api/v1/pipelines/#{claim_pipe["id"]}/triggers", %{"kind" => "manual"})
      |> Router.call(@opts)
      |> decode_json!(201)

      bundle =
        json_conn(:post, "/api/v1/runners/claim", %{"wait_ms" => 0, "slot_index" => 0})
        |> put_req_header("authorization", "Bearer " <> reg_claim_only["token"])
        |> Router.call(@opts)
        |> decode_json!(200)

      assert bundle["env"]["WALLY_INPUT_SERVICE_TAG"] == "payments-v060"
      assert bundle["env"]["WALLY_INPUT_THRESHOLD"] == "99"
      assert bundle["step"]["env"]["WALLY_INPUT_SERVICE_TAG"] == "payments-v060"
      assert bundle["step"]["env"]["WALLY_INPUT_THRESHOLD"] == "99"

      # Finaliza o lease inspecionado para liberar a fila limpa
      json_conn(
        :post,
        "/api/v1/runners/leases/#{bundle["lease_id"]}/finish",
        %{"lease_epoch" => bundle["lease_epoch"], "status" => "succeeded", "exit_code" => 0}
      )
      |> put_req_header("authorization", "Bearer " <> reg_claim_only["token"])
      |> Router.call(@opts)
      |> decode_json!(200)

      # 2º: Executa de ponta a ponta no WallyWest.Runner.Agent real via HTTP Pull
      ready_file = Path.join(System.tmp_dir!(), "wally-ready-v060-" <> WallyWest.Ids.new())

      agent_pid =
        start_runner_agent!(
          controller_url: base_url,
          runner_token: reg["token"],
          hostname: "worker-v060-remote",
          slots: 2,
          poll_ms: 25,
          heartbeat_ms: 120,
          wait_ms: 60,
          ready_file: ready_file
        )

      on_exit(fn ->
        stop_runner_agent(agent_pid)
        _ = File.rm(ready_file)
      end)

      await_until!(3_000, fn ->
        Enum.any?(
          WallyWest.list_runners(),
          &(&1["name"] == "runner-plugin-e2e" and &1["status"] == "online")
        )
      end)

      remote_pipe =
        json_conn(:post, "/api/v1/pipelines", %{
          "name" => "remote-runner-plugin-e2e",
          "steps" => [
            %{
              "key" => "remote-echo",
              "name" => "Remote Plugin Step",
              "runs_on" => ["remote-plugin"],
              "uses" => "remote-env-echo@1",
              "with" => %{"service_tag" => "ledger-core-v1", "threshold" => 88},
              "needs" => []
            },
            %{
              "key" => "remote-cve",
              "name" => "Remote SecOps CVE",
              "runs_on" => ["remote-plugin"],
              "uses" => "secops-cve-scan@1",
              "with" => %{
                "target" => ".",
                "severity" => "HIGH,CRITICAL",
                "fail_on_vuln" => false,
                "output_file" => "reports/remote-cve.json"
              },
              "paths" => ["reports/remote-cve.json"],
              "needs" => ["remote-echo"]
            }
          ]
        })
        |> Router.call(@opts)
        |> decode_json!(201)

      remote_trig =
        json_conn(:post, "/api/v1/pipelines/#{remote_pipe["id"]}/triggers", %{"kind" => "manual"})
        |> Router.call(@opts)
        |> decode_json!(201)

      remote_run = await_run_terminal!(remote_trig["id"], 8_000)

      assert remote_run["status"] == "succeeded",
             "Run remota no Runner.Agent falhou: #{inspect(remote_run)}"

      echo_step = Enum.find(remote_run["steps"], &(&1["key"] == "remote-echo"))
      cve_step = Enum.find(remote_run["steps"], &(&1["key"] == "remote-cve"))

      assert echo_step["runner_name"] == "runner-plugin-e2e"
      assert cve_step["runner_name"] == "runner-plugin-e2e"

      art_resp =
        conn(:get, "/api/v1/jobs/#{echo_step["job_id"]}/artifacts/remote-plugin.json")
        |> Router.call(@opts)

      assert art_resp.status == 200

      assert Jason.decode!(art_resp.resp_body) == %{
               "service_tag" => "ledger-core-v1",
               "threshold" => 88
             }

      remote_cve_resp =
        conn(:get, "/api/v1/jobs/#{cve_step["job_id"]}/artifacts/remote-cve.json")
        |> Router.call(@opts)

      assert remote_cve_resp.status == 200
      assert is_map(Jason.decode!(remote_cve_resp.resp_body))
    end
  end

  describe "2. Servidor MCP Nativo (POST/GET /api/v1/mcp e bridge CLI ./bin/wally mcp)" do
    test "2.1 Guard de autenticação (401 com WALLY_ADMIN_TOKEN) e GET /api/v1/mcp (405 com allow: POST e metadados mcp)" do
      System.put_env("WALLY_ADMIN_TOKEN", "mcp-secret-admin-token-060")

      unauth_get = conn(:get, "/api/v1/mcp") |> Router.call(@opts)
      assert unauth_get.status == 401

      unauth_post =
        json_conn(:post, "/api/v1/mcp", %{"jsonrpc" => "2.0", "id" => 1, "method" => "ping"})
        |> Router.call(@opts)

      assert unauth_post.status == 401

      wrong_post =
        json_conn(:post, "/api/v1/mcp", %{"jsonrpc" => "2.0", "id" => 1, "method" => "ping"})
        |> put_req_header("authorization", "Bearer wrong-token")
        |> Router.call(@opts)

      assert wrong_post.status == 401

      authed_get =
        conn(:get, "/api/v1/mcp")
        |> put_req_header("authorization", "Bearer mcp-secret-admin-token-060")
        |> Router.call(@opts)

      assert authed_get.status == 405
      assert get_resp_header(authed_get, "allow") == ["POST"]
      info = Jason.decode!(authed_get.resp_body)
      assert info["error"] == "METHOD_NOT_ALLOWED"
      assert info["mcp"]["server"] == "wally-west"
      assert info["mcp"]["version"] == WallyWest.version()
      assert info["mcp"]["transport"] == "streamable-http"
      assert info["mcp"]["protocol_versions"] == ["2025-03-26", "2024-11-05"]
    end

    test "2.2 Sessão JSON-RPC 2.0 completa: initialize (2025-03-26 e 2024-11-05), notifications/initialized (202), ping, tools/list, resources, prompts, batch e -32700" do
      # initialize 2025-03-26
      init_2025 =
        mcp_rpc!(%{
          "jsonrpc" => "2.0",
          "id" => 1,
          "method" => "initialize",
          "params" => %{
            "protocolVersion" => "2025-03-26",
            "capabilities" => %{},
            "clientInfo" => %{"name" => "claude-code", "version" => "1.0"}
          }
        })

      assert init_2025["id"] == 1
      assert init_2025["result"]["protocolVersion"] == "2025-03-26"
      assert init_2025["result"]["serverInfo"]["name"] == "wally-west"
      assert is_map(init_2025["result"]["capabilities"]["tools"])
      assert is_map(init_2025["result"]["capabilities"]["resources"])
      assert is_map(init_2025["result"]["capabilities"]["prompts"])

      # initialize 2024-11-05
      init_2024 =
        mcp_rpc!(%{
          "jsonrpc" => "2.0",
          "id" => 2,
          "method" => "initialize",
          "params" => %{"protocolVersion" => "2024-11-05"}
        })

      assert init_2024["result"]["protocolVersion"] == "2024-11-05"

      # notifications/initialized sem id -> HTTP 202 com corpo vazio
      notif_conn =
        json_conn(:post, "/api/v1/mcp", %{
          "jsonrpc" => "2.0",
          "method" => "notifications/initialized"
        })
        |> Router.call(@opts)

      assert notif_conn.status == 202
      assert notif_conn.resp_body == ""

      # ping
      ping_resp = mcp_rpc!(%{"jsonrpc" => "2.0", "id" => "ping-1", "method" => "ping"})
      assert ping_resp == %{"jsonrpc" => "2.0", "id" => "ping-1", "result" => %{}}

      # tools/list (14 tools)
      tools_resp = mcp_rpc!(%{"jsonrpc" => "2.0", "id" => 3, "method" => "tools/list"})
      tools = tools_resp["result"]["tools"]
      assert length(tools) == 15
      assert Enum.map(tools, & &1["name"]) == @expected_mcp_tools

      # resources/list + resources/templates/list + resources/read nas 4 URIs
      res_list = mcp_rpc!(%{"jsonrpc" => "2.0", "id" => 4, "method" => "resources/list"})
      uris = Enum.map(res_list["result"]["resources"], & &1["uri"])
      assert "wally://schema/pipeline" in uris
      assert "wally://catalog/plugins" in uris
      assert "wally://catalog/marketplace" in uris
      assert "wally://marketplace/aws-eks-gitops-deploy" in uris

      tpl_list =
        mcp_rpc!(%{"jsonrpc" => "2.0", "id" => 5, "method" => "resources/templates/list"})

      assert [
               %{"uriTemplate" => "wally://marketplace/{slug}"}
             ] =
               Enum.map(tpl_list["result"]["resourceTemplates"], &Map.take(&1, ["uriTemplate"]))

      for uri <- [
            "wally://schema/pipeline",
            "wally://catalog/plugins",
            "wally://catalog/marketplace",
            "wally://marketplace/aws-eks-gitops-deploy"
          ] do
        read_resp =
          mcp_rpc!(%{
            "jsonrpc" => "2.0",
            "id" => "read-" <> uri,
            "method" => "resources/read",
            "params" => %{"uri" => uri}
          })

        [content] = read_resp["result"]["contents"]
        assert content["uri"] == uri
        assert content["mimeType"] == "application/json"
        decoded = Jason.decode!(content["text"])
        assert is_map(decoded)
      end

      missing_res =
        mcp_rpc!(%{
          "jsonrpc" => "2.0",
          "id" => 6,
          "method" => "resources/read",
          "params" => %{"uri" => "wally://marketplace/nao-existe"}
        })

      assert missing_res["error"]["code"] == -32_002

      # prompts/list + prompts/get
      prompts_list = mcp_rpc!(%{"jsonrpc" => "2.0", "id" => 7, "method" => "prompts/list"})
      prompt_names = Enum.map(prompts_list["result"]["prompts"], & &1["name"])

      assert prompt_names == [
               "author_ci_pipeline",
               "harden_pipeline_secops",
               "troubleshoot_failed_run"
             ]

      for {pname, pargs} <- [
            {"author_ci_pipeline", %{"stack" => "elixir", "deploy_target" => "eks"}},
            {"harden_pipeline_secops", %{"pipeline_id" => "payments-ci"}},
            {"troubleshoot_failed_run", %{"run_id" => "run-123"}}
          ] do
        pget =
          mcp_rpc!(%{
            "jsonrpc" => "2.0",
            "id" => "prompt-" <> pname,
            "method" => "prompts/get",
            "params" => %{"name" => pname, "arguments" => pargs}
          })

        assert is_binary(pget["result"]["description"])
        [msg] = pget["result"]["messages"]
        assert msg["role"] == "user"
        assert is_binary(msg["content"]["text"]) and msg["content"]["text"] != ""
      end

      # Batch JSON-RPC [...] misturando requests com id e notificação sem id
      batch_payload = [
        %{"jsonrpc" => "2.0", "id" => 101, "method" => "ping"},
        %{"jsonrpc" => "2.0", "method" => "notifications/initialized"},
        %{"jsonrpc" => "2.0", "id" => 102, "method" => "tools/list"}
      ]

      batch_resp =
        conn(:post, "/api/v1/mcp", Jason.encode!(batch_payload))
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert is_list(batch_resp)
      assert length(batch_resp) == 2
      assert Enum.map(batch_resp, & &1["id"]) == [101, 102]

      # Batch contendo apenas notificações -> 202 sem corpo
      notif_only_batch =
        conn(
          :post,
          "/api/v1/mcp",
          Jason.encode!([%{"jsonrpc" => "2.0", "method" => "notifications/initialized"}])
        )
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)

      assert notif_only_batch.status == 202
      assert notif_only_batch.resp_body == ""

      # JSON malformado -> -32700 Parse error
      malformed =
        conn(:post, "/api/v1/mcp", "{ \"jsonrpc\": \"2.0\", broken_json")
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert malformed["jsonrpc"] == "2.0"
      assert malformed["id"] == nil
      assert malformed["error"]["code"] == -32_700
    end

    test "2.3 Execução das 8 tools MCP, prova Zero-Leak de segredos/sha256_prefix, RCA redatado e bloqueio GITOPS_READONLY" do
      # 1) wally_get_schema
      schema_res = mcp_call_tool!("wally_get_schema", %{})
      assert schema_res["isError"] == false
      assert schema_res["structuredContent"]["$schema"] =~ "2020-12"

      assert is_map(
               get_in(schema_res, [
                 "structuredContent",
                 "$defs",
                 "PipelineBody",
                 "properties",
                 "steps"
               ])
             )

      # 2) wally_lint_pipeline: JSONC válido + typo UNKNOWN_STEP_FIELD + validação de plugin
      valid_jsonc = """
      {
        // Pipeline JSONC validada via MCP
        "name": "mcp-jsonc-valid",
        "steps": [
          {
            "key": "cve",
            "name": "CVE Gate",
            "uses": "secops-cve-scan@1",
            "with": { "target": ".", "severity": "CRITICAL", "fail_on_vuln": false },
          },
        ],
      }
      """

      lint_ok = mcp_call_tool!("wally_lint_pipeline", %{"content" => valid_jsonc})
      assert lint_ok["isError"] == false
      assert lint_ok["structuredContent"]["valid"] == true
      assert lint_ok["structuredContent"]["name"] == "mcp-jsonc-valid"

      lint_typo =
        mcp_call_tool!("wally_lint_pipeline", %{
          "pipeline" => %{
            "name" => "mcp-typo-pipe",
            "steps" => [
              %{
                "key" => "build",
                "name" => "Build",
                "commands" => ["echo ok"],
                "artifacts" => ["dist/app.tar.gz"]
              }
            ]
          }
        })

      assert lint_typo["structuredContent"]["valid"] == false
      assert lint_typo["structuredContent"]["error"] == "UNKNOWN_STEP_FIELD"

      lint_plugin_err =
        mcp_call_tool!("wally_lint_pipeline", %{
          "pipeline" => %{
            "name" => "mcp-bad-plugin-input",
            "steps" => [
              %{
                "key" => "cve",
                "name" => "CVE",
                "uses" => "secops-cve-scan@1",
                "with" => %{"target" => "$(whoami)"}
              }
            ]
          }
        })

      assert lint_plugin_err["structuredContent"]["valid"] == false
      assert lint_plugin_err["structuredContent"]["error"] == "INVALID_PLUGIN_INPUT"

      # 3) wally_list_plugins
      plugins_tool =
        mcp_call_tool!("wally_list_plugins", %{"category" => "secops", "source" => "builtin"})

      assert plugins_tool["isError"] == false
      assert plugins_tool["structuredContent"]["count"] == 2

      assert Enum.map(plugins_tool["structuredContent"]["data"], & &1["ref"]) == [
               "secops-cve-scan@1",
               "sbom-cyclonedx@1"
             ]

      # 4) wally_list_marketplace
      mp_tool = mcp_call_tool!("wally_list_marketplace", %{"lang" => "en"})
      assert mp_tool["isError"] == false
      assert mp_tool["structuredContent"]["count"] == 6
      assert mp_tool["structuredContent"]["lang"] == "en"

      # 5) wally_get_marketplace_blueprint
      bp_tool =
        mcp_call_tool!("wally_get_marketplace_blueprint", %{
          "slug" => "aws-eks-gitops-deploy",
          "lang" => "en"
        })

      assert bp_tool["isError"] == false
      assert bp_tool["structuredContent"]["slug"] == "aws-eks-gitops-deploy"
      assert bp_tool["structuredContent"]["pipeline"]["name"] == "aws-eks-gitops-deploy"

      # 6) wally_save_pipeline (criação origin=studio + bloqueio 409 GITOPS_READONLY em origin=git)
      save_create =
        mcp_call_tool!("wally_save_pipeline", %{
          "pipeline" => %{
            "name" => "mcp-studio-created",
            "branches" => ["main"],
            "steps" => [
              %{
                "key" => "fail-step",
                "name" => "Fail For RCA",
                "commands" => [
                  "echo \"usando segredo: $MCP_VAULT_CROWN_JEWEL\"",
                  "exit 42"
                ],
                "needs" => []
              }
            ]
          }
        })

      assert save_create["isError"] == false
      assert save_create["structuredContent"]["action"] == "created"
      created_pipe = save_create["structuredContent"]["pipeline"]
      assert created_pipe["origin"] == "studio"
      pipe_id = created_pipe["id"]

      # 7) wally_list_secret_names — cadastra segredo REAL no cofre Integrations e prova ausência total
      # tanto do valor em claro quanto de sha256_prefix (chave e valor hex!) no payload MCP bruto!
      raw_secret_value = "CrownJewel_SuperSecret_Token_Value_2026_998877!"

      assert {:ok, vault_meta} =
               WallyWest.put_secret(
                 "MCP_VAULT_CROWN_JEWEL",
                 raw_secret_value,
                 %{"pipelines" => ["mcp-studio-created"], "branches" => ["main"]}
               )

      secret_sha_prefix = vault_meta["sha256_prefix"]
      assert is_binary(secret_sha_prefix) and byte_size(secret_sha_prefix) == 8

      raw_secret_conn =
        json_conn(:post, "/api/v1/mcp", %{
          "jsonrpc" => "2.0",
          "id" => "sec-check-1",
          "method" => "tools/call",
          "params" => %{
            "name" => "wally_list_secret_names",
            "arguments" => %{"pipeline_id" => pipe_id}
          }
        })
        |> Router.call(@opts)

      assert raw_secret_conn.status == 200
      raw_mcp_body = raw_secret_conn.resp_body

      refute String.contains?(raw_mcp_body, raw_secret_value)
      refute String.contains?(raw_mcp_body, "sha256_prefix")
      refute String.contains?(raw_mcp_body, secret_sha_prefix)

      sec_rpc = Jason.decode!(raw_mcp_body)
      sec_result = sec_rpc["result"]
      assert sec_result["isError"] == false
      assert sec_result["structuredContent"]["count"] == 1
      [projected_secret] = sec_result["structuredContent"]["data"]

      assert Enum.sort(Map.keys(projected_secret)) == ["branches", "name", "pipelines", "type"]

      assert projected_secret == %{
               "name" => "MCP_VAULT_CROWN_JEWEL",
               "type" => "env",
               "pipelines" => ["mcp-studio-created"],
               "branches" => ["main"]
             }

      # 8) wally_diagnose_run — dispara a pipeline com segredo e exit 42, verifica RCA + redaction
      trig =
        json_conn(:post, "/api/v1/pipelines/#{pipe_id}/triggers", %{
          "kind" => "manual",
          "revision" => "main"
        })
        |> Router.call(@opts)
        |> decode_json!(201)

      failed_run = await_run_terminal!(trig["id"], 8_000)
      assert failed_run["status"] == "failed"

      diag_conn =
        json_conn(:post, "/api/v1/mcp", %{
          "jsonrpc" => "2.0",
          "id" => "diag-1",
          "method" => "tools/call",
          "params" => %{
            "name" => "wally_diagnose_run",
            "arguments" => %{"run_id" => trig["id"]}
          }
        })
        |> Router.call(@opts)

      assert diag_conn.status == 200
      refute String.contains?(diag_conn.resp_body, raw_secret_value)

      diag_res = Jason.decode!(diag_conn.resp_body)["result"]
      assert diag_res["isError"] == false
      diag_data = diag_res["structuredContent"]
      assert diag_data["run_id"] == trig["id"]
      assert diag_data["status"] == "failed"
      assert [failed_step] = diag_data["failed_steps"]
      assert failed_step["key"] == "fail-step"
      assert failed_step["exit_code"] == 42
      assert failed_step["log_tail"] =~ "[redacted]"
      assert is_list(diag_data["summary_hints"]) and diag_data["summary_hints"] != []

      # Agora vincula a pipeline como origin=git e prova bloqueio 409 GITOPS_READONLY no wally_save_pipeline
      assert {:ok, _} =
               WallyWest.bind_pipeline(pipe_id, %{
                 "origin" => "git",
                 "provider" => "github",
                 "repo" => "acme/gitops-locked"
               })

      gitops_blocked =
        mcp_call_tool!("wally_save_pipeline", %{
          "id" => pipe_id,
          "pipeline" => %{
            "name" => "mcp-studio-created",
            "steps" => [
              %{"key" => "override", "name" => "Override", "commands" => ["echo nope"]}
            ]
          }
        })

      assert gitops_blocked["isError"] == true
      assert gitops_blocked["structuredContent"]["status"] == 409
      assert gitops_blocked["structuredContent"]["error"] == "GITOPS_READONLY"
    end

    test "2.4 Bridge CLI ./bin/wally mcp contra Bandit real: initialize + notifications/initialized + tools/call produzem exatamente 2 linhas JSON-RPC no stdout" do
      System.put_env("WALLY_ADMIN_TOKEN", "cli-mcp-bridge-token-060")
      {srv, base_url} = start_bandit_controller!()
      on_exit(fn -> stop_bandit_controller(srv) end)

      tmp_dir = Path.join(System.tmp_dir!(), "wally-cli-mcp-" <> WallyWest.Ids.new())
      File.mkdir_p!(tmp_dir)
      on_exit(fn -> File.rm_rf(tmp_dir) end)

      stdin_file = Path.join(tmp_dir, "mcp_stdin.jsonl")
      wally_bin = Path.expand("../bin/wally", __DIR__)

      lines_in = [
        Jason.encode!(%{
          "jsonrpc" => "2.0",
          "id" => 1,
          "method" => "initialize",
          "params" => %{
            "protocolVersion" => "2025-03-26",
            "capabilities" => %{},
            "clientInfo" => %{"name" => "wally-cli-e2e", "version" => "0.6.0"}
          }
        }),
        Jason.encode!(%{
          "jsonrpc" => "2.0",
          "method" => "notifications/initialized"
        }),
        Jason.encode!(%{
          "jsonrpc" => "2.0",
          "id" => 2,
          "method" => "tools/call",
          "params" => %{
            "name" => "wally_list_plugins",
            "arguments" => %{"category" => "secops"}
          }
        })
      ]

      File.write!(stdin_file, Enum.join(lines_in, "\n") <> "\n")

      {stdout, rc} =
        System.cmd(
          "bash",
          ["-c", ~S(exec "$1" mcp --url "$2" < "$3"), "--", wally_bin, base_url, stdin_file],
          env: [
            {"WALLY_TOKEN", "cli-mcp-bridge-token-060"},
            {"WALLY_URL", base_url}
          ]
        )

      assert rc == 0, "wally mcp retornou exit_code=#{rc}, stdout=#{stdout}"

      out_lines =
        stdout
        |> String.split("\n", trim: true)

      assert length(out_lines) == 2,
             "Esperava exatamente 2 linhas JSON-RPC no stdout, recebeu #{length(out_lines)}: #{inspect(out_lines)}"

      [resp_1, resp_2] = Enum.map(out_lines, &Jason.decode!/1)

      assert resp_1["jsonrpc"] == "2.0"
      assert resp_1["id"] == 1
      assert resp_1["result"]["protocolVersion"] == "2025-03-26"
      assert resp_1["result"]["serverInfo"]["name"] == "wally-west"

      assert resp_2["jsonrpc"] == "2.0"
      assert resp_2["id"] == 2
      assert resp_2["result"]["isError"] == false
      assert resp_2["result"]["structuredContent"]["count"] == 2
    end
  end

  describe "3. Marketplace de Pipelines (/api/v1/marketplace*, ./bin/wally e Frontend Node VM)" do
    test "3.1 Todos os 6 blueprints oficiais em pt-BR e en (12 variantes) passam em lint_pipeline e instanciam 201 Created" do
      for lang <- ["pt-BR", "en"] do
        list_conn =
          conn(:get, "/api/v1/marketplace?lang=#{lang}")
          |> Router.call(@opts)

        assert list_conn.status == 200
        assert get_resp_header(list_conn, "content-language") == [lang]
        items = Jason.decode!(list_conn.resp_body)["data"]
        assert Enum.map(items, & &1["slug"]) == @marketplace_slugs

        for slug <- @marketplace_slugs do
          show_conn =
            conn(:get, "/api/v1/marketplace/#{slug}?lang=#{lang}")
            |> Router.call(@opts)

          assert show_conn.status == 200
          assert get_resp_header(show_conn, "content-language") == [lang]
          bp = Jason.decode!(show_conn.resp_body)
          assert bp["slug"] == slug
          assert bp["lang"] == lang
          assert is_map(bp["pipeline"])

          assert {:ok, lint_report} = WallyWest.lint_pipeline(bp["pipeline"])
          assert lint_report["valid"] == true, "Falha de lint em #{slug} (#{lang})"

          inst_name =
            "#{slug}-#{String.downcase(String.replace(lang, "-", ""))}"
            |> String.slice(0, 80)

          inst_conn =
            json_conn(:post, "/api/v1/marketplace/#{slug}/instantiate", %{
              "lang" => lang,
              "name" => inst_name
            })
            |> Router.call(@opts)

          created = decode_json!(inst_conn, 201)
          assert created["name"] == inst_name
          assert created["origin"] == "studio"
          assert is_list(created["steps"]) and created["steps"] != []
        end
      end

      assert length(WallyWest.list_pipelines()) == 12
    end

    test "3.2 CLI ./bin/wally plugins (list/get) e ./bin/wally marketplace (list/show/init -o <tmpfile>)" do
      System.put_env("WALLY_ADMIN_TOKEN", "cli-marketplace-token-060")
      {srv, base_url} = start_bandit_controller!()
      on_exit(fn -> stop_bandit_controller(srv) end)

      tmp_dir = Path.join(System.tmp_dir!(), "wally-cli-mp-" <> WallyWest.Ids.new())
      File.mkdir_p!(tmp_dir)
      on_exit(fn -> File.rm_rf(tmp_dir) end)

      wally_bin = Path.expand("../bin/wally", __DIR__)
      cli_env = [{"WALLY_URL", base_url}, {"WALLY_TOKEN", "cli-marketplace-token-060"}]

      # 1) ./bin/wally plugins list
      {p_list_out, 0} = System.cmd("bash", [wally_bin, "plugins", "list"], env: cli_env)
      p_list = Jason.decode!(p_list_out)
      assert Enum.map(p_list["data"], & &1["ref"]) == @builtin_plugin_refs

      # 2) ./bin/wally plugins get secops-cve-scan@1
      {p_get_out, 0} =
        System.cmd("bash", [wally_bin, "plugins", "get", "secops-cve-scan@1"], env: cli_env)

      p_get = Jason.decode!(p_get_out)
      assert p_get["ref"] == "secops-cve-scan@1"
      assert p_get["name"] == "secops-cve-scan"
      assert p_get["version"] == 1

      # 3) ./bin/wally marketplace list
      {m_list_out, 0} = System.cmd("bash", [wally_bin, "marketplace", "list"], env: cli_env)
      m_list = Jason.decode!(m_list_out)
      assert Enum.map(m_list["data"], & &1["slug"]) == @marketplace_slugs

      # 4) ./bin/wally marketplace show aws-eks-gitops-deploy
      {m_show_out, 0} =
        System.cmd("bash", [wally_bin, "marketplace", "show", "aws-eks-gitops-deploy"],
          env: cli_env
        )

      m_show = Jason.decode!(m_show_out)
      assert m_show["slug"] == "aws-eks-gitops-deploy"
      assert m_show["steps_count"] == 5

      # 5) ./bin/wally marketplace init nodejs-typescript-ci -o <tmpfile>
      init_target = Path.join(tmp_dir, "nodejs-ci.wally.json")

      {m_init_out, 0} =
        System.cmd(
          "bash",
          [wally_bin, "marketplace", "init", "nodejs-typescript-ci", "-o", init_target],
          env: cli_env
        )

      assert String.trim(m_init_out) == init_target
      assert File.regular?(init_target)

      written_json = File.read!(init_target) |> Jason.decode!()
      assert written_json["name"] == "nodejs-typescript-ci"
      assert {:ok, %{"valid" => true}} = WallyWest.lint_pipeline(written_json)

      {offline_out, 0} =
        System.cmd("bash", [wally_bin, "lint", "--offline", init_target], env: cli_env)

      assert Jason.decode!(offline_out)["valid"] == true
    end

    test "3.3 Frontend Node VM renderiza modal Modelos & Actions com 2 abas (sem mkt-tab-mcp) e editor uses/with" do
      marketplace_items = WallyWest.list_marketplace(lang: "pt-BR")
      plugins_items = WallyWest.list_plugins()

      vm_result =
        run_frontend_hub_vm!(
          %{
            "marketplace" => marketplace_items,
            "plugins" => plugins_items
          },
          """
          const {
            draft,
            syncDraft,
            readDoc,
            stepInspectorHtml,
            marketplaceHubModalHtml,
            switchMarketplaceHubTab,
            applyPluginToStudioStep,
            updateStepWithEntry,
            ensureMarketplaceHubState
          } = sandbox.__v060;

          const hub = ensureMarketplaceHubState();
          hub.marketplaceItems = seedData.marketplace;
          hub.loadedMarketplace = true;
          hub.pluginsItems = seedData.plugins;
          hub.loadedPlugins = true;

          // Abre o Hub Modal Modelos & Actions e renderiza as 2 abas dedicadas à autoria de DAG
          hub.open = true;
          hub.tab = "marketplace";
          const tabMarketplaceHtml = marketplaceHubModalHtml();

          switchMarketplaceHubTab("plugins");
          const tabPluginsHtml = marketplaceHubModalHtml();

          // Navega para o Studio (#/pipelines/new), aplica secops-cve-scan@1 no Step #1 e edita inputs tipados
          sandbox.location.hash = "#/pipelines/new";
          syncDraft();
          draft.name = "studio-typed-plugin-vm";
          applyPluginToStudioStep("secops-cve-scan@1", false);
          const inspectorInitialHtml = stepInspectorHtml();

          updateStepWithEntry(draft.steps[0], "severity", "choice", { value: "CRITICAL" });
          updateStepWithEntry(draft.steps[0], "fail_on_vuln", "boolean", { checked: false });
          updateStepWithEntry(draft.steps[0], "output_file", "string", { value: "reports/vm-cve.json" });

          const inspectorUpdatedHtml = stepInspectorHtml();
          const finalDoc = readDoc();

          return {
            tabMarketplaceHtml,
            tabPluginsHtml,
            inspectorInitialHtml,
            inspectorUpdatedHtml,
            finalDoc
          };
          """
        )

      mkt_html = vm_result["tabMarketplaceHtml"]
      plg_html = vm_result["tabPluginsHtml"]
      insp_initial = vm_result["inspectorInitialHtml"]
      insp_updated = vm_result["inspectorUpdatedHtml"]
      final_doc = vm_result["finalDoc"]

      # Modal Modelos & Actions: estritamente 2 abas (sem mkt-tab-mcp) e links para #/plugins e #/mcp
      assert mkt_html =~ ~s(id="marketplace-hub-dialog")
      assert mkt_html =~ ~s(id="mkt-tab-marketplace")
      assert mkt_html =~ ~s(id="mkt-tab-plugins")
      refute mkt_html =~ "mkt-tab-mcp"
      refute plg_html =~ "mkt-tab-mcp"
      assert length(Regex.scan(~r/role="tab"/, mkt_html)) == 2
      assert mkt_html =~ ~s(href="#/plugins")
      assert mkt_html =~ ~s(href="#/mcp")

      for slug <- @marketplace_slugs do
        assert mkt_html =~ slug
      end

      # Aba 2: Step Actions (uses + WALLY_INPUT_*)
      assert plg_html =~ "WALLY_INPUT_*"
      assert plg_html =~ "WALLY_INPUT_TARGET"
      assert plg_html =~ "WALLY_INPUT_CLUSTER_NAME"

      for ref <- @builtin_plugin_refs do
        assert plg_html =~ ref
      end

      # Zero atributos inline style= nas 2 abas e no inspector
      for html_fragment <- [mkt_html, plg_html, insp_initial, insp_updated] do
        refute html_fragment =~ ~r/\sstyle=/i
      end

      # #step-inspector renderiza editor tipado uses/with com controles específicos por tipo
      assert insp_initial =~ ~s(id="step-inspector")
      assert insp_initial =~ ~s(class="step-plugin-box")
      assert insp_initial =~ ~s(id="step-uses")
      assert insp_initial =~ ~s(value="secops-cve-scan@1")
      assert insp_initial =~ ~s(id="step-with-severity")
      assert insp_initial =~ ~s(data-step-with-type="choice")
      assert insp_initial =~ ~s(id="step-with-fail_on_vuln")
      assert insp_initial =~ ~s(data-step-with-type="boolean")
      assert insp_initial =~ ~s(id="step-with-target")
      assert insp_initial =~ ~s(data-step-with-type="string")
      assert insp_initial =~ "WALLY_INPUT_SEVERITY"
      assert insp_updated =~ ~s(value="reports/vm-cve.json")

      # O documento gerado por readDoc() passa integralmente no linter do motor BEAM
      assert [step_0 | _rest] = final_doc["steps"]
      assert step_0["uses"] == "secops-cve-scan@1"

      assert step_0["with"] == %{
               "target" => ".",
               "severity" => "CRITICAL",
               "fail_on_vuln" => false,
               "output_file" => "reports/vm-cve.json"
             }

      assert {:ok, %{"valid" => true}} = WallyWest.lint_pipeline(final_doc)
    end
  end

  describe "4. AppSec Red-Team Regression (ACHADO-01/02/03 & 415)" do
    test "4.1 Bloqueia /*, -* e .. em plugins built-in, impede anchor-breakout e ReDoS em pattern, bloqueia Content-Type de formulário no MCP e redata segredos em JUnit failed_cases" do
      # ACHADO-01: caminhos absolutos /*, flags -* e traversal .. recusados com 422 INVALID_PLUGIN_INPUT
      for {plugin_ref, bad_with} <- [
            {"secops-cve-scan@1", %{"target" => "/etc/passwd"}},
            {"secops-cve-scan@1", %{"target" => "--privileged"}},
            {"secops-cve-scan@1", %{"target" => "../etc/passwd"}},
            {"oci-hardened-build@1",
             %{"image_tag" => "app:1.0", "context" => "/var/lib/wally-west"}},
            {"oci-hardened-build@1", %{"image_tag" => "app:1.0", "dockerfile" => "-f"}},
            {"node-ci-guard@1", %{"working_dir" => "/etc"}},
            {"eks-rollout@1",
             %{
               "cluster_name" => "--help",
               "deployment" => "api",
               "container" => "api",
               "image_uri" => "app:1.0"
             }}
          ] do
        bad_resp =
          json_conn(:post, "/api/v1/pipelines", %{
            "name" => "appsec-bad-input",
            "steps" => [
              %{
                "key" => "scan",
                "name" => "Scan",
                "uses" => plugin_ref,
                "with" => bad_with,
                "needs" => []
              }
            ]
          })
          |> Router.call(@opts)

        assert bad_resp.status == 422,
               "Esperava 422 para #{plugin_ref} com #{inspect(bad_with)}, obteve #{bad_resp.status}"

        assert Jason.decode!(bad_resp.resp_body)["error"] == "INVALID_PLUGIN_INPUT"
      end

      # ACHADO-02 (A): Group-breakout anchor bypass recusado na publicação do plugin
      breakout_resp =
        json_conn(:post, "/api/v1/plugins", %{
          "name" => "bad-anchor-plugin",
          "version" => 1,
          "inputs" => [
            %{"name" => "arg", "type" => "string", "pattern" => "safe)|(?:end"}
          ],
          "steps" => [
            %{"key" => "run", "name" => "Run", "commands" => ["echo ok"], "needs" => []}
          ]
        })
        |> Router.call(@opts)

      assert breakout_resp.status == 422
      assert Jason.decode!(breakout_resp.resp_body)["error"] == "INVALID_PLUGIN"

      # ACHADO-02 (B): match_limit PCRE2 corta backtracking exponencial sem travar schedulers BEAM
      assert json_conn(:post, "/api/v1/plugins", %{
               "name" => "redos-probe-plugin",
               "version" => 1,
               "inputs" => [
                 %{"name" => "payload", "type" => "string", "pattern" => "(a|aa)+b"}
               ],
               "steps" => [
                 %{"key" => "run", "name" => "Run", "commands" => ["echo ok"], "needs" => []}
               ]
             })
             |> Router.call(@opts)
             |> Map.fetch!(:status) == 201

      t0 = System.monotonic_time(:millisecond)

      redos_lint =
        mcp_call_tool!("wally_lint_pipeline", %{
          "pipeline" => %{
            "name" => "redos-lint-check",
            "steps" => [
              %{
                "key" => "probe",
                "name" => "Probe",
                "uses" => "redos-probe-plugin@1",
                "with" => %{"payload" => String.duplicate("a", 120) <> "c"},
                "needs" => []
              }
            ]
          }
        })

      elapsed_ms = System.monotonic_time(:millisecond) - t0
      assert redos_lint["structuredContent"]["valid"] == false
      assert redos_lint["structuredContent"]["error"] == "INVALID_PLUGIN_INPUT"
      assert elapsed_ms < 250

      # Media-Type Guard 415 contra simple-request form CSRF em POST /api/v1/mcp
      form_mcp =
        conn(:post, "/api/v1/mcp", ~s({"jsonrpc":"2.0","id":1,"method":"ping"}))
        |> put_req_header("content-type", "text/plain")
        |> Router.call(@opts)

      assert form_mcp.status == 415
      assert Jason.decode!(form_mcp.resp_body)["error"] == "UNSUPPORTED_MEDIA_TYPE"

      # ACHADO-03: Segredo impresso em JUnit XML <failure message="..."> é redatado antes de persistir e no wally_diagnose_run
      secret_val = "junit-super-secret-token-99887766"

      assert {:ok, _} =
               WallyWest.put_secret("JUNIT_TEST_SECRET", secret_val, %{
                 "type" => "env",
                 "pipelines" => [],
                 "branches" => []
               })

      junit_pipe =
        json_conn(:post, "/api/v1/pipelines", %{
          "name" => "junit-secret-redaction-e2e",
          "steps" => [
            %{
              "key" => "leak-xml",
              "name" => "Leak XML",
              "commands" => [
                "mkdir -p reports",
                ~S|printf '<testsuite tests="1" failures="1"><testcase classname="AuthSpec" name="token_check"><failure message="token=%s">boom %s</failure></testcase></testsuite>\n' "$JUNIT_TEST_SECRET" "$JUNIT_TEST_SECRET" > reports/junit.xml|,
                "exit 1"
              ],
              "reports" => %{"junit" => ["reports/*.xml"]},
              "needs" => []
            }
          ]
        })
        |> Router.call(@opts)
        |> decode_json!(201)

      junit_trig =
        json_conn(:post, "/api/v1/pipelines/#{junit_pipe["id"]}/triggers", %{"kind" => "manual"})
        |> Router.call(@opts)
        |> decode_json!(201)

      failed_run = await_run_terminal!(junit_trig["id"], 6_000)
      assert failed_run["status"] == "failed"
      refute Jason.encode!(failed_run) =~ secret_val

      diag = mcp_call_tool!("wally_diagnose_run", %{"run_id" => junit_trig["id"]})
      assert diag["isError"] == false
      refute Jason.encode!(diag) =~ secret_val
    end
  end

  # --- Helpers ---

  defp mcp_rpc!(payload) when is_map(payload) do
    json_conn(:post, "/api/v1/mcp", payload)
    |> Router.call(@opts)
    |> decode_json!(200)
  end

  defp mcp_call_tool!(name, arguments) when is_binary(name) and is_map(arguments) do
    resp =
      mcp_rpc!(%{
        "jsonrpc" => "2.0",
        "id" => "tool-" <> name,
        "method" => "tools/call",
        "params" => %{
          "name" => name,
          "arguments" => arguments
        }
      })

    assert Map.has_key?(resp, "result"), "Chamada MCP #{name} retornou erro RPC: #{inspect(resp)}"
    resp["result"]
  end

  defp json_conn(method, path, body) do
    conn(method, path, Jason.encode!(body))
    |> put_req_header("content-type", "application/json")
  end

  defp decode_json!(conn, expected_status) do
    assert conn.status == expected_status,
           "Esperava HTTP #{expected_status}, recebeu #{conn.status}: #{conn.resp_body}"

    Jason.decode!(conn.resp_body)
  end

  defp start_bandit_controller! do
    {:ok, srv} =
      Bandit.start_link(
        plug: WallyWest.Router,
        ip: {127, 0, 0, 1},
        port: 0,
        scheme: :http
      )

    Process.unlink(srv)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(srv)
    {srv, "http://127.0.0.1:#{port}"}
  end

  defp stop_bandit_controller(srv) when is_pid(srv) do
    if Process.alive?(srv) do
      Supervisor.stop(srv, :normal, 5_000)
    end
  catch
    :exit, _ -> :ok
  end

  defp start_runner_agent!(opts) do
    {:ok, pid} = WallyWest.Runner.Agent.start_link([{:name, nil} | opts])
    Process.unlink(pid)
    pid
  end

  defp stop_runner_agent(pid) when is_pid(pid) do
    if Process.alive?(pid) do
      GenServer.stop(pid, :normal, 5_000)
    end
  catch
    :exit, _ -> :ok
  end

  defp await_run_terminal!(run_id, timeout_ms) do
    await_until!(timeout_ms, fn ->
      run =
        conn(:get, "/api/v1/runs/#{run_id}")
        |> Router.call(@opts)
        |> decode_json!(200)

      if run["status"] in ["succeeded", "failed", "cancelled"], do: run, else: false
    end)
  end

  defp await_until!(timeout_ms, fun) when is_integer(timeout_ms) and is_function(fun, 0) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_await_until!(deadline, fun)
  end

  defp do_await_until!(deadline, fun) do
    case fun.() do
      val when val in [false, nil] ->
        if System.monotonic_time(:millisecond) >= deadline do
          flunk("Timeout aguardando condição assíncrona em PluginsMcpMarketplaceV060Test")
        else
          Process.sleep(25)
          do_await_until!(deadline, fun)
        end

      truthy ->
        truthy
    end
  end

  defp wait_idle_local_jobs do
    if Process.whereis(WallyWest.JobSupervisor) do
      Enum.reduce_while(1..120, :ok, fn _, :ok ->
        if DynamicSupervisor.count_children(WallyWest.JobSupervisor).active == 0 do
          {:halt, :ok}
        else
          Process.sleep(15)
          {:cont, :ok}
        end
      end)
    end
  end

  defp run_frontend_hub_vm!(seed_data, body_js) do
    node = System.find_executable("node") || raise "node executable not found"
    frontend_dir = Path.expand("../frontend", __DIR__)
    language_path = Path.join(frontend_dir, "ui/language.js")
    mp_path = Path.join(frontend_dir, "ui/marketplace-plugins.js")
    ext_path = Path.join(frontend_dir, "ui/platform-extensions.js")
    mcp_path = Path.join(frontend_dir, "ui/mcp-station.js")
    app_path = Path.join(frontend_dir, "app.js")
    seed_json = Jason.encode!(seed_data)

    runner = """
    const fs = require("fs");
    const vm = require("vm");
    const code = [
      fs.readFileSync(#{Jason.encode!(language_path)}, "utf8"),
      fs.readFileSync(#{Jason.encode!(mp_path)}, "utf8"),
      fs.readFileSync(#{Jason.encode!(ext_path)}, "utf8"),
      fs.readFileSync(#{Jason.encode!(mcp_path)}, "utf8"),
      fs.readFileSync(#{Jason.encode!(app_path)}, "utf8")
    ].join("\\n");
    const seedData = #{seed_json};
    const noop = () => {};
    const elStub = () => ({
      addEventListener: noop,
      setAttribute: noop,
      removeAttribute: noop,
      hasAttribute: () => false,
      closest: () => null,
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
        json: () => Promise.resolve({ data: [] }),
        text: () => Promise.resolve("{}")
      }),
      location: {
        hash: "#/pipelines",
        pathname: "/",
        search: "",
        origin: "http://127.0.0.1:8390",
        href: "http://127.0.0.1:8390/#/pipelines",
        replace: function(h) { this.hash = h; }
      },
      history: { replaceState: noop, pushState: noop },
      localStorage: { getItem: () => null, setItem: noop, removeItem: noop },
      sessionStorage: { getItem: () => null, setItem: noop, removeItem: noop },
      navigator: { language: "pt-BR", clipboard: { writeText: () => Promise.resolve() } },
      document: {
        addEventListener: noop,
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
      code + "\\n;globalThis.__v060 = { state, draft, syncDraft, readDoc, stepInspectorHtml, marketplaceHubModalHtml, switchMarketplaceHubTab, applyPluginToStudioStep, updateStepWithEntry, ensureMarketplaceHubState };",
      sandbox
    );
    const out = (function() {
      #{body_js}
    })();
    process.stdout.write(JSON.stringify(out));
    """

    {stdout, status} = System.cmd(node, ["-e", runner], stderr_to_stdout: true)
    assert status == 0, "Node VM runner falhou (status #{status}):\n#{stdout}"
    Jason.decode!(stdout)
  end
end
