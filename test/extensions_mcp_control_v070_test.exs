defmodule WallyWest.ExtensionsMcpControlV070Test do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias WallyWest.Auth.Salus
  alias WallyWest.Router

  @opts Router.init([])
  @salus_password "SalusPqc!2026"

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
    WALLY_SALUS_ISSUER_URL
    WALLY_SALUS_CLIENT_ID
    WALLY_SALUS_CLIENT_SECRET
    WALLY_SALUS_AUDIENCE
    WALLY_SALUS_REQUIRED
    WALLY_STEP_USER
    WALLY_TOKEN
    WALLY_URL
  )

  @app_keys [
    :mcp_mode,
    :oci_runtime,
    :role,
    :sandbox_fun,
    :seed_bundled_plugins,
    :ssrf_dns_resolver,
    :templates_path
  ]

  defmodule MockSalusPlug do
    use Plug.Router
    plug(:match)
    plug(Plug.Parsers, parsers: [:json], pass: ["application/json"], json_decoder: Jason)
    plug(:dispatch)

    @sessions :v070_mock_salus_sessions
    @users :v070_mock_salus_users
    @tenant "0193cf80-0700-7000-8000-000000000000"

    def reset do
      ensure(@sessions)
      ensure(@users)
      :ets.delete_all_objects(@sessions)
      :ets.delete_all_objects(@users)

      [
        %{
          "principal_id" => "0193cf80-0700-7000-8000-000000000001",
          "email" => "admin@corp.internal",
          "display_name" => "Platform Admin",
          "direct_roles" => ["wally:admin"]
        },
        %{
          "principal_id" => "0193cf80-0700-7000-8000-000000000002",
          "email" => "payments@corp.internal",
          "display_name" => "Payments Member",
          "direct_roles" => ["wally:viewer", "team:payments"]
        },
        %{
          "principal_id" => "0193cf80-0700-7000-8000-000000000003",
          "email" => "outsider@corp.internal",
          "display_name" => "Catalog Viewer",
          "direct_roles" => ["wally:viewer", "team:catalog"]
        },
        %{
          "principal_id" => "0193cf80-0700-7000-8000-000000000004",
          "email" => "author_no_vault@corp.internal",
          "display_name" => "Pipeline Author Without Vault",
          "direct_roles" => ["wally:pipelines:write"]
        },
        %{
          "principal_id" => "0193cf80-0700-7000-8000-000000000005",
          "email" => "alice@corp.internal",
          "display_name" => "Alice SRE Operator",
          "direct_roles" => ["wally:operator", "sre:operator", "sre:approver"]
        },
        %{
          "principal_id" => "0193cf80-0700-7000-8000-000000000006",
          "email" => "bob@corp.internal",
          "display_name" => "Bob SRE Approver",
          "direct_roles" => ["wally:runs:approve", "sre:approver"]
        }
      ]
      |> Enum.each(fn user ->
        full_user =
          user
          |> Map.put("tenant_id", @tenant)
          |> Map.put("status", "active")
          |> Map.put("mfa_totp_enabled", false)

        :ets.insert(@users, {full_user["principal_id"], full_user})
      end)

      :ok
    end

    post "/t/default/authn/login" do
      ensure(@sessions)
      ensure(@users)
      email = conn.body_params["email"]
      password = conn.body_params["password"]
      user = find_user(email)

      if password == "SalusPqc!2026" and is_map(user) do
        raw_sid = "phantom_" <> Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
        :ets.insert(@sessions, {raw_sid, user["principal_id"]})

        conn
        |> put_resp_header(
          "set-cookie",
          "sovereign_iam_sid=#{raw_sid}; Path=/; HttpOnly; SameSite=Strict; Max-Age=28800"
        )
        |> put_resp_content_type("application/json")
        |> send_resp(200, Jason.encode!(principal(user)))
      else
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(401, Jason.encode!(%{"error" => "UNAUTHORIZED"}))
      end
    end

    get "/t/default/authn/me" do
      ensure(@sessions)
      ensure(@users)

      with sid when is_binary(sid) <- sid_from(conn),
           [{^sid, pid}] <- :ets.lookup(@sessions, sid),
           [{^pid, user}] <- :ets.lookup(@users, pid) do
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(200, Jason.encode!(principal(user)))
      else
        _ ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(401, Jason.encode!(%{"error" => "UNAUTHORIZED"}))
      end
    end

    match _ do
      send_resp(conn, 404, "not found")
    end

    defp principal(user) do
      %{
        "principal_id" => user["principal_id"],
        "tenant_id" => user["tenant_id"],
        "email" => user["email"],
        "display_name" => user["display_name"],
        "amr" => ["pwd"],
        "mfa_totp_enabled" => false,
        "direct_roles" => user["direct_roles"],
        "transport_pqc_suite" => "X25519MLKEM768"
      }
    end

    defp find_user(email) do
      @users
      |> :ets.tab2list()
      |> Enum.find_value(fn {_id, user} -> if user["email"] == email, do: user end)
    end

    defp sid_from(conn) do
      conn
      |> get_req_header("cookie")
      |> List.first()
      |> to_string()
      |> String.split(";")
      |> Enum.map(&String.trim/1)
      |> Enum.find_value(fn
        "sovereign_iam_sid=" <> sid -> sid
        _ -> nil
      end)
    end

    defp ensure(table) do
      case :ets.whereis(table) do
        :undefined ->
          try do
            :ets.new(table, [:named_table, :public, :set])
          rescue
            ArgumentError -> table
          end

        tid ->
          tid
      end
    end
  end

  setup do
    wait_idle_local_jobs()

    saved_env = Map.new(@env_vars, &{&1, System.get_env(&1)})
    saved_app = Map.new(@app_keys, &{&1, Application.fetch_env(:wally_west, &1)})

    tmp_dir = Path.join(System.tmp_dir!(), "wally-v070-suite-" <> WallyWest.Ids.new())
    File.mkdir_p!(tmp_dir)

    Enum.each(@env_vars, &System.delete_env/1)
    System.put_env("WALLY_MASTER_KEY", "test-master-key-v070-suite-minimum-32-bytes!!")

    Enum.each(@app_keys, &Application.delete_env(:wally_west, &1))
    Application.put_env(:wally_west, :templates_path, Path.join(tmp_dir, "templates.json"))

    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()
    WallyWest.Integrations.reset()
    WallyWest.Runners.reset()
    WallyWest.Templates.reset()
    WallyWest.PluginHost.reset()
    WallyWest.Audit.reset()
    WallyWest.CommitStatus.reset()
    Salus.reset_cache()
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
      Salus.reset_cache()
      WallyWest.CommitStatus.reset()
      WallyWest.PluginHost.reset()
      WallyWest.Templates.reset()
      WallyWest.Runners.reset()
      WallyWest.Integrations.reset()
      WallyWest.Audit.reset()
      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
      _ = File.rm_rf(tmp_dir)
    end)

    :ok
  end

  describe "1. Aposentadoria da rota legada /api/v1/extensions e isolamento de Step Actions" do
    test "1.1 GET/POST /api/v1/extensions retornam 404 NOT_FOUND enquanto GET /api/v1/plugins preserva os 6 Step Actions" do
      for {method, legacy_path} <- [
            {:get, "/api/v1/extensions"},
            {:get, "/api/v1/extensions?lang=pt-BR"},
            {:get, "/api/v1/extensions/dora-delivery-insights"},
            {:get, "/api/v1/extensions/dora-delivery-insights/render?lang=en"},
            {:delete, "/api/v1/extensions/dora-delivery-insights"}
          ] do
        legacy_conn = conn(method, legacy_path) |> Router.call(@opts)
        assert legacy_conn.status == 404, "Esperava 404 em #{method} #{legacy_path}"
        assert Jason.decode!(legacy_conn.resp_body)["error"] == "NOT_FOUND"
      end

      legacy_post =
        json_conn(:post, "/api/v1/extensions", %{"slug" => "legacy-ext", "title" => "Legacy"})
        |> Router.call(@opts)
        |> decode_json!(404)

      assert legacy_post["error"] == "NOT_FOUND"

      step_plugins =
        conn(:get, "/api/v1/plugins")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert Enum.map(step_plugins["data"], & &1["ref"]) == @builtin_plugin_refs
    end
  end

  describe "2. MCP Control Plane (WallyWest.Mcp & /api/v1/mcp/config)" do
    test "2.1 GET/PUT /api/v1/mcp/config governa 3 modos, trava WALLY_MCP_MODE_LOCKED, expõe 4 esquemas de resources MCP sem wally://catalog/extensions e audita" do
      seed_pipe =
        json_conn(:post, "/api/v1/pipelines", %{
          "name" => "mcp-mode-seed-pipe",
          "steps" => [
            %{"key" => "s1", "name" => "S1", "commands" => ["echo ok"], "needs" => []}
          ]
        })
        |> Router.call(@opts)
        |> decode_json!(201)

      cfg_default =
        conn(:get, "/api/v1/mcp/config")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert cfg_default["mode"] == "full"
      assert cfg_default["locked"] == false
      assert cfg_default["tools_total"] == 15
      assert cfg_default["tools_enabled_count"] == 15
      assert Enum.map(cfg_default["tools"], & &1["name"]) == @expected_mcp_tools

      # resources/list expõe os 4 esquemas de resources MCP atuais sem wally://catalog/extensions
      res_list_rpc =
        json_conn(:post, "/api/v1/mcp", %{
          "jsonrpc" => "2.0",
          "id" => "res-list-1",
          "method" => "resources/list"
        })
        |> Router.call(@opts)
        |> decode_json!(200)

      resource_uris = Enum.map(res_list_rpc["result"]["resources"], & &1["uri"])
      assert "wally://schema/pipeline" in resource_uris
      assert "wally://catalog/plugins" in resource_uris
      assert "wally://catalog/marketplace" in resource_uris
      assert "wally://marketplace/aws-eks-gitops-deploy" in resource_uris
      refute "wally://catalog/extensions" in resource_uris

      res_templates_rpc =
        json_conn(:post, "/api/v1/mcp", %{
          "jsonrpc" => "2.0",
          "id" => "res-tpl-1",
          "method" => "resources/templates/list"
        })
        |> Router.call(@opts)
        |> decode_json!(200)

      assert Enum.map(res_templates_rpc["result"]["resourceTemplates"], & &1["uriTemplate"]) == [
               "wally://marketplace/{slug}"
             ]

      legacy_res_read =
        json_conn(:post, "/api/v1/mcp", %{
          "jsonrpc" => "2.0",
          "id" => "res-legacy-ext",
          "method" => "resources/read",
          "params" => %{"uri" => "wally://catalog/extensions"}
        })
        |> Router.call(@opts)
        |> decode_json!(200)

      assert Map.has_key?(legacy_res_read, "error")

      # 1) Modo read_only (10/14 tools): leitura funciona, autoria e operação bloqueadas com MCP_MODE_FORBIDDEN
      cfg_ro =
        json_conn(:put, "/api/v1/mcp/config", %{"mode" => "read_only"})
        |> Router.call(@opts)
        |> decode_json!(200)

      assert cfg_ro["mode"] == "read_only"
      assert cfg_ro["source"] == "ui_override"
      assert cfg_ro["tools_enabled_count"] == 11

      sys_ro = mcp_call_tool!("wally_system_status", %{})
      assert sys_ro["isError"] == false
      assert sys_ro["structuredContent"]["mcp"]["mode"] == "read_only"

      pipes_ro = mcp_call_tool!("wally_list_pipelines", %{})
      assert pipes_ro["isError"] == false
      assert pipes_ro["structuredContent"]["count"] == 1

      runs_ro = mcp_call_tool!("wally_list_runs", %{})
      assert runs_ro["isError"] == false
      assert runs_ro["structuredContent"]["count"] == 0

      save_blocked =
        mcp_call_tool!("wally_save_pipeline", %{
          "pipeline" => %{
            "name" => "blocked-in-readonly",
            "steps" => [%{"key" => "a", "name" => "A", "commands" => ["echo no"]}]
          }
        })

      assert save_blocked["isError"] == true
      assert save_blocked["structuredContent"]["status"] == 403
      assert save_blocked["structuredContent"]["error"] == "MCP_MODE_FORBIDDEN"

      trig_blocked_ro =
        mcp_call_tool!("wally_trigger_run", %{"pipeline_id" => seed_pipe["id"]})

      assert trig_blocked_ro["isError"] == true
      assert trig_blocked_ro["structuredContent"]["status"] == 403
      assert trig_blocked_ro["structuredContent"]["error"] == "MCP_MODE_FORBIDDEN"

      # 2) Modo author_only (11/14 tools): wally_save_pipeline funciona; trigger, cancel e decide_approval bloqueados
      cfg_ao =
        json_conn(:put, "/api/v1/mcp/config", %{"mode" => "author_only"})
        |> Router.call(@opts)
        |> decode_json!(200)

      assert cfg_ao["mode"] == "author_only"
      assert cfg_ao["tools_enabled_count"] == 12

      save_ok =
        mcp_call_tool!("wally_save_pipeline", %{
          "pipeline" => %{
            "name" => "created-in-author-only",
            "steps" => [%{"key" => "a", "name" => "A", "commands" => ["echo yes"]}]
          }
        })

      assert save_ok["isError"] == false
      assert save_ok["structuredContent"]["action"] == "created"

      for {op_tool, op_args} <- [
            {"wally_trigger_run", %{"pipeline_id" => seed_pipe["id"]}},
            {"wally_cancel_run", %{"run_id" => "run-any"}},
            {"wally_decide_approval", %{"job_id" => "job-any", "decision" => "approve"}}
          ] do
        blocked = mcp_call_tool!(op_tool, op_args)
        assert blocked["isError"] == true, "#{op_tool} deveria falhar em author_only"
        assert blocked["structuredContent"]["status"] == 403
        assert blocked["structuredContent"]["error"] == "MCP_MODE_FORBIDDEN"
      end

      # 3) Retorno para full e auditoria mcp_config.put
      cfg_full =
        json_conn(:put, "/api/v1/mcp/config", %{"mode" => "full"})
        |> Router.call(@opts)
        |> decode_json!(200)

      assert cfg_full["mode"] == "full"
      assert cfg_full["tools_enabled_count"] == 15

      mcp_audit =
        conn(:get, "/api/v1/audit?resource=mcp")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert length(Enum.filter(mcp_audit["data"], &(&1["action"] == "mcp_config.put"))) == 3

      # 4) Trava WALLY_MCP_MODE_LOCKED=true -> 409 MCP_MODE_LOCKED_BY_ENV
      System.put_env("WALLY_MCP_MODE", "read_only")
      System.put_env("WALLY_MCP_MODE_LOCKED", "true")

      locked_get =
        conn(:get, "/api/v1/mcp/config")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert locked_get["mode"] == "read_only"
      assert locked_get["locked"] == true
      assert locked_get["locked_by_env"] == true
      assert locked_get["source"] == "env_locked"

      locked_put =
        json_conn(:put, "/api/v1/mcp/config", %{"mode" => "full"})
        |> Router.call(@opts)
        |> decode_json!(409)

      assert locked_put["error"] == "MCP_MODE_LOCKED_BY_ENV"
    end

    test "2.2 Modo full: wally_list_runs 404 fora da ACL, SoD Alice vs Bob e wally_cancel_run" do
      start_salus!()
      admin_cookie = login_cookie("admin@corp.internal")
      alice_cookie = login_cookie("alice@corp.internal")
      bob_cookie = login_cookie("bob@corp.internal")

      # Pipeline restrita a team:payments (invisível para Alice e Bob)
      hidden_pipe =
        authed_json(:post, "/api/v1/pipelines", admin_cookie, %{
          "name" => "payments-only-ledger",
          "acl" => %{
            "read" => ["team:payments"],
            "operate" => ["team:payments"]
          },
          "steps" => [
            %{"key" => "pay", "name" => "Pay", "commands" => ["echo secret"], "needs" => []}
          ]
        })
        |> decode_json!(201)

      # wally_list_runs retorna 404 NOT_FOUND anti-enumeração para pipeline_id fora de acl.read
      hidden_runs_res =
        mcp_call_tool!(
          "wally_list_runs",
          %{"pipeline_id" => hidden_pipe["id"]},
          alice_cookie
        )

      assert hidden_runs_res["isError"] == true
      assert hidden_runs_res["structuredContent"]["status"] == 404
      assert hidden_runs_res["structuredContent"]["error"] == "NOT_FOUND"

      # Pipeline com gate SoD (forbid_trigger_author: true + roles: ["sre:approver"])
      sod_pipe =
        authed_json(:post, "/api/v1/pipelines", admin_cookie, %{
          "name" => "prod-sod-mcp-rollout",
          "steps" => [
            %{
              "key" => "preflight",
              "name" => "Preflight Check",
              "commands" => ["echo preflight_ok"],
              "needs" => []
            },
            %{
              "key" => "prod-gate",
              "name" => "Production SoD Gate",
              "approval" => %{
                "forbid_trigger_author" => true,
                "roles" => ["sre:approver"]
              },
              "needs" => ["preflight"]
            },
            %{
              "key" => "rollout",
              "name" => "Production Rollout",
              "commands" => ["echo rollout_succeeded"],
              "needs" => ["prod-gate"]
            }
          ]
        })
        |> decode_json!(201)

      # 1) Alice (alice@corp.internal, roles: ["wally:operator", "sre:operator", "sre:approver"])
      # dispara a run tentando forjar "triggered_by" => "mallory" e passando env sensível
      sensitive_trigger_env_val = "TriggerEnvSecret_NeverEchoInMcpResponse_7744!"

      alice_trig =
        mcp_call_tool!(
          "wally_trigger_run",
          %{
            "pipeline_id" => sod_pipe["id"],
            "triggered_by" => "mallory",
            "env" => %{"DEPLOY_TICKET_TOKEN" => sensitive_trigger_env_val}
          },
          alice_cookie
        )

      assert alice_trig["isError"] == false
      run_id = alice_trig["structuredContent"]["run_id"]
      assert is_binary(run_id)

      # Prova que o retorno NÃO expõe :env nem o valor passado em env
      returned_trigger = alice_trig["structuredContent"]["trigger"]
      refute Map.has_key?(returned_trigger, "env")
      assert returned_trigger["env_keys"] == ["DEPLOY_TICKET_TOKEN"]
      refute Jason.encode!(alice_trig) =~ sensitive_trigger_env_val

      # Prova que o motor ignorou "triggered_by" => "mallory" e fixou alice@corp.internal
      stored_trigger = WallyWest.Queue.get_trigger(run_id)
      assert stored_trigger.triggered_by.email == "alice@corp.internal"
      refute inspect(stored_trigger.triggered_by) =~ "mallory"

      # 2) Aguarda a run estacionar em waiting_approval no step prod-gate
      waiting_run =
        await_until!(6_000, fn ->
          r =
            authed_get("/api/v1/runs/#{run_id}", alice_cookie)
            |> decode_json!(200)

          gate_step = Enum.find(r["steps"], &(&1["key"] == "prod-gate"))

          if r["status"] == "waiting_approval" and gate_step["status"] == "waiting_approval" and
               is_binary(gate_step["job_id"]) do
            r
          else
            false
          end
        end)

      gate_job_id = Enum.find(waiting_run["steps"], &(&1["key"] == "prod-gate"))["job_id"]

      # Alice tenta auto-aprovar seu próprio disparo (mesmo possuindo sre:approver!) -> BLOQUEADA (403 FORBIDDEN) pelo SoD!
      alice_self_approve =
        mcp_call_tool!(
          "wally_decide_approval",
          %{
            "job_id" => gate_job_id,
            "decision" => "approve",
            "note" => "Tentativa de auto-aprovação"
          },
          alice_cookie
        )

      assert alice_self_approve["isError"] == true
      assert alice_self_approve["structuredContent"]["status"] == 403
      assert alice_self_approve["structuredContent"]["error"] == "FORBIDDEN"

      # Run permanece retida em waiting_approval
      still_waiting =
        authed_get("/api/v1/runs/#{run_id}", admin_cookie)
        |> decode_json!(200)

      assert still_waiting["status"] == "waiting_approval"

      # 3) Bob (bob@corp.internal, roles: ["wally:runs:approve", "sre:approver"]) aprova via MCP -> APROVADA!
      bob_approve =
        mcp_call_tool!(
          "wally_decide_approval",
          %{
            "job_id" => gate_job_id,
            "decision" => "approve",
            "note" => "Validado SRE"
          },
          bob_cookie
        )

      assert bob_approve["isError"] == false
      assert bob_approve["structuredContent"]["ok"] == true
      assert bob_approve["structuredContent"]["decision"] == "approve"

      completed_run = await_run_terminal!(run_id, 6_000, admin_cookie)
      assert completed_run["status"] == "succeeded"
      assert Enum.all?(completed_run["steps"], &(&1["status"] == "succeeded"))

      job_audit =
        authed_get("/api/v1/audit?resource=job", admin_cookie)
        |> decode_json!(200)

      assert Enum.any?(job_audit["data"], fn ev ->
               ev["action"] == "job.approve" and
                 ev["resource_id"] == gate_job_id and
                 Jason.encode!(ev["actor"]) =~ "bob@corp.internal"
             end)

      # 4) Testa wally_cancel_run cancelando uma run em espera e registrando run.cancel na auditoria
      cancel_trig =
        mcp_call_tool!(
          "wally_trigger_run",
          %{"pipeline_id" => sod_pipe["id"]},
          alice_cookie
        )

      assert cancel_trig["isError"] == false
      run_to_cancel = cancel_trig["structuredContent"]["run_id"]

      await_until!(6_000, fn ->
        r =
          authed_get("/api/v1/runs/#{run_to_cancel}", alice_cookie)
          |> decode_json!(200)

        r["status"] == "waiting_approval"
      end)

      cancel_res =
        mcp_call_tool!(
          "wally_cancel_run",
          %{"run_id" => run_to_cancel},
          alice_cookie
        )

      assert cancel_res["isError"] == false
      assert cancel_res["structuredContent"]["ok"] == true
      assert cancel_res["structuredContent"]["run"]["status"] == "cancelled"

      run_audit =
        authed_get("/api/v1/audit?resource=run", admin_cookie)
        |> decode_json!(200)

      assert Enum.any?(run_audit["data"], fn ev ->
               ev["action"] == "run.cancel" and ev["resource_id"] == run_to_cancel
             end)
    end
  end

  describe "3. Frontend Node VM (#/plugins, #/mcp e Modelos & Actions)" do
    test "3.1 Sidebar 11 estações, #/plugins unificado CI/CD-First (2 abas sem Dashboards/Backstage), #/mcp 14 tools e modal Studio 2 abas sem style=" do
      ext_js_src =
        Path.expand("../frontend/ui/platform-extensions.js", __DIR__)
        |> File.read!()

      refute ext_js_src =~ "/api/v1/extensions"
      refute ext_js_src =~ "plg-tab-dashboards"

      assert {:ok, 201, _} =
               WallyWest.PluginHost.install_bundled("finops-estimator", %{method: "admin_token"})

      sdk_packages = WallyWest.PluginHost.list(true)
      bundled_catalog = WallyWest.PluginHost.list_bundled_catalog()
      mcp_cfg = WallyWest.get_mcp_config()
      marketplace_items = WallyWest.list_marketplace(lang: "pt-BR")
      plugins_items = WallyWest.list_plugins()

      vm_out =
        run_frontend_v070_vm!(
          %{
            "sdk_packages" => sdk_packages,
            "bundled_catalog" => bundled_catalog,
            "mcp_config" => mcp_cfg,
            "marketplace" => marketplace_items,
            "plugins" => plugins_items
          },
          """
          const {
            nav,
            state,
            ensurePlatformExtensionsState,
            platformExtensionsView,
            pluginSdkModalsHtml,
            ensureMcpStationState,
            normalizeMcpConfigPayload,
            mcpStationView,
            ensureMarketplaceHubState,
            marketplaceHubModalHtml,
            switchMarketplaceHubTab,
            openMarketplaceHub
          } = sandbox.__v070;

          state.pipelines = [{ id: "pipe-1", name: "core-delivery" }];

          // 1) Estação unificada #/plugins CI/CD-First: estritamente 2 abas (Catálogo & Instalados · Desenvolver (SDK))
          const extState = ensurePlatformExtensionsState();
          extState.sdkPackages = seedData.sdk_packages;
          extState.sdkPackagesLoaded = true;
          extState.bundledCatalog = seedData.bundled_catalog;
          extState.bundledCatalogLoaded = true;

          extState.activeTab = "installed";
          sandbox.location.hash = "#/plugins";
          const pluginsInstalledHtml = platformExtensionsView();

          extState.activeTab = "develop";
          const pluginsDevelopHtml = platformExtensionsView();

          // Tab legado "dashboards" é normalizado automaticamente para "installed"
          extState.activeTab = "dashboards";
          ensurePlatformExtensionsState();
          const normalizedTabFromDashboards = extState.activeTab;

          extState.installModal.open = true;
          const installModalHtml = pluginSdkModalsHtml();
          extState.installModal.open = false;

          extState.consentModal.open = true;
          extState.consentModal.plugin = seedData.sdk_packages[0];
          const consentModalHtml = pluginSdkModalsHtml();
          extState.consentModal.open = false;

          // 2) Estação #/mcp com os 3 modos, 3 anéis, 14 tools e snippets de clientes LLM
          const mcpState = ensureMcpStationState();
          mcpState.config = normalizeMcpConfigPayload(seedData.mcp_config);
          mcpState.draftMode = mcpState.config.mode;
          mcpState.loaded = true;
          sandbox.location.hash = "#/mcp";
          const mcpStationHtml = mcpStationView();

          // 3) Modal do Studio "Modelos & Actions" com estritamente 2 abas e redirecionamento de "mcp" -> #/mcp
          const hub = ensureMarketplaceHubState();
          hub.marketplaceItems = seedData.marketplace;
          hub.loadedMarketplace = true;
          hub.pluginsItems = seedData.plugins;
          hub.loadedPlugins = true;
          hub.open = true;
          hub.tab = "marketplace";
          const hubMarketplaceHtml = marketplaceHubModalHtml();

          switchMarketplaceHubTab("plugins");
          const hubPluginsHtml = marketplaceHubModalHtml();

          openMarketplaceHub("mcp");
          const mcpRedirectHash = sandbox.location.hash;
          const hubOpenAfterMcpRedirect = hub.open;

          return {
            navCount: nav.length,
            navPages: nav.map((entry) => entry[2]),
            normalizedTabFromDashboards,
            pluginsInstalledHtml,
            pluginsDevelopHtml,
            installModalHtml,
            consentModalHtml,
            mcpStationHtml,
            hubMarketplaceHtml,
            hubPluginsHtml,
            mcpRedirectHash,
            hubOpenAfterMcpRedirect
          };
          """
        )

      # 1) Barra lateral com as 11 estações incluindo #/plugins e #/mcp
      assert vm_out["navCount"] == 11

      assert vm_out["navPages"] == [
               "inicio",
               "pipelines",
               "new",
               "jobs",
               "queue",
               "plugins",
               "mcp",
               "integracoes",
               "audit",
               "auth",
               "docs"
             ]

      plugins_installed_html = vm_out["pluginsInstalledHtml"]
      plugins_develop_html = vm_out["pluginsDevelopHtml"]
      install_modal_html = vm_out["installModalHtml"]
      consent_modal_html = vm_out["consentModalHtml"]
      mcp_html = vm_out["mcpStationHtml"]
      hub_mkt_html = vm_out["hubMarketplaceHtml"]
      hub_plg_html = vm_out["hubPluginsHtml"]

      for expected_nav_href <- [
            ~s(href="#/inicio"),
            ~s(href="#/pipelines"),
            ~s(href="#/pipelines/new"),
            ~s(href="#/jobs"),
            ~s(href="#/queue"),
            ~s(href="#/plugins"),
            ~s(href="#/mcp"),
            ~s(href="#/integracoes"),
            ~s(href="#/audit"),
            ~s(href="#/auth"),
            ~s(href="#/docs")
          ] do
        assert plugins_installed_html =~ expected_nav_href
        assert mcp_html =~ expected_nav_href
      end

      # 2) Estação #/plugins unificada: estritamente 2 abas (Catálogo & Instalados · Desenvolver (SDK)), zero Backstage/Dashboards
      assert vm_out["normalizedTabFromDashboards"] == "installed"
      assert plugins_installed_html =~ ~s(id="plugins-station")
      assert plugins_installed_html =~ ~s(id="plg-tab-installed")
      assert plugins_installed_html =~ ~s(id="plg-tab-develop")
      assert length(Regex.scan(~r/role="tab"/, plugins_installed_html)) == 2
      assert plugins_installed_html =~ "Catálogo & Instalados"
      assert plugins_installed_html =~ "Desenvolver (SDK)"
      assert plugins_installed_html =~ ~s(id="plg-panel-installed")
      assert plugins_installed_html =~ ~s(id="plg-bundled-catalog-heading")
      assert plugins_installed_html =~ "dora-delivery"
      assert plugins_installed_html =~ "artifact-inspector"
      assert plugins_installed_html =~ "finops-estimator"
      assert plugins_installed_html =~ ~s(data-action="plg-install-catalog")

      refute plugins_installed_html =~ "plg-tab-dashboards"
      refute plugins_installed_html =~ "Dashboards"
      refute plugins_installed_html =~ "/api/v1/extensions"

      assert plugins_develop_html =~ ~s(id="plg-panel-develop")
      assert plugins_develop_html =~ "wally-plugin.json"
      assert plugins_develop_html =~ "runs:artifacts:read"
      assert plugins_develop_html =~ "plugin-packages"
      refute plugins_develop_html =~ "plg-tab-dashboards"
      refute plugins_develop_html =~ "/api/v1/extensions"

      assert install_modal_html =~ ~s(id="plg-install-dialog")
      assert consent_modal_html =~ ~s(id="plg-consent-dialog")
      assert consent_modal_html =~ ~s(id="plg-pin-to-menu")

      # 3) Estação #/mcp renderiza seletor dos 3 modos WALLY_MCP_MODE, 3 anéis, 14 tools e snippets LLM
      assert mcp_html =~ ~s(id="mcp-station")
      assert mcp_html =~ "WALLY_MCP_MODE"
      assert mcp_html =~ ~s(data-mode="full")
      assert mcp_html =~ ~s(data-mode="author_only")
      assert mcp_html =~ ~s(data-mode="read_only")
      assert mcp_html =~ ~s(id="mcp-ring-title-1")
      assert mcp_html =~ ~s(id="mcp-ring-title-2")
      assert mcp_html =~ ~s(id="mcp-ring-title-3")

      for tool_name <- @expected_mcp_tools do
        assert mcp_html =~ tool_name
      end

      assert mcp_html =~ "claude mcp add"
      assert mcp_html =~ "wally mcp"
      assert mcp_html =~ ".vscode/mcp.json"
      assert mcp_html =~ "/api/v1/mcp"

      # 4) Modal Modelos & Actions possui estritamente 2 abas (marketplace e plugins), sem mkt-tab-mcp, e links #/plugins e #/mcp
      assert hub_mkt_html =~ ~s(id="marketplace-hub-dialog")
      assert hub_mkt_html =~ ~s(id="mkt-tab-marketplace")
      assert hub_mkt_html =~ ~s(id="mkt-tab-plugins")
      assert length(Regex.scan(~r/role="tab"/, hub_mkt_html)) == 2
      assert length(Regex.scan(~r/role="tab"/, hub_plg_html)) == 2
      refute hub_mkt_html =~ "mkt-tab-mcp"
      refute hub_plg_html =~ "mkt-tab-mcp"
      assert hub_mkt_html =~ ~s(href="#/plugins")
      assert hub_mkt_html =~ ~s(href="#/mcp")
      assert vm_out["mcpRedirectHash"] == "#/mcp"
      assert vm_out["hubOpenAfterMcpRedirect"] == false

      # 5) ZERO style= inline em todas as superfícies renderizadas
      for html_doc <- [
            plugins_installed_html,
            plugins_develop_html,
            install_modal_html,
            consent_modal_html,
            mcp_html,
            hub_mkt_html,
            hub_plg_html
          ] do
        refute html_doc =~ ~r/\sstyle=/i
      end
    end
  end

  # --- Helpers ---

  defp start_salus! do
    MockSalusPlug.reset()
    {server, base_url} = start_plug_server!(MockSalusPlug)
    on_exit(fn -> stop_bandit_controller(server) end)
    issuer = "#{base_url}/t/default"

    System.put_env("WALLY_SALUS_ISSUER_URL", issuer)
    System.put_env("WALLY_SALUS_CLIENT_ID", "siam_wally")
    System.put_env("WALLY_SALUS_CLIENT_SECRET", "secret_ok")
    System.put_env("WALLY_SALUS_AUDIENCE", "wally-west-api")
    System.put_env("WALLY_SALUS_REQUIRED", "true")
    Salus.reset_cache()
    issuer
  end

  defp login_cookie(email) do
    resp =
      json_conn(:post, "/api/v1/auth/login", %{"email" => email, "password" => @salus_password})
      |> Router.call(@opts)

    assert resp.status == 200
    [set_cookie] = get_resp_header(resp, "set-cookie")
    [pair | _] = String.split(set_cookie, ";")
    pair
  end

  defp authed_get(path, cookie) do
    conn(:get, path)
    |> put_req_header("cookie", cookie)
    |> Router.call(@opts)
  end

  defp authed_json(method, path, cookie, body) do
    json_conn(method, path, body)
    |> put_req_header("cookie", cookie)
    |> Router.call(@opts)
  end

  defp mcp_call_tool!(name, arguments, cookie \\ nil)
       when is_binary(name) and is_map(arguments) do
    req_payload = %{
      "jsonrpc" => "2.0",
      "id" => "tool-" <> name,
      "method" => "tools/call",
      "params" => %{
        "name" => name,
        "arguments" => arguments
      }
    }

    base_conn = json_conn(:post, "/api/v1/mcp", req_payload)

    req_conn =
      if is_binary(cookie) do
        put_req_header(base_conn, "cookie", cookie)
      else
        base_conn
      end

    resp =
      req_conn
      |> Router.call(@opts)
      |> decode_json!(200)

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

  defp start_plug_server!(plug_mod) do
    {:ok, srv} =
      Bandit.start_link(
        plug: plug_mod,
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

  defp await_run_terminal!(run_id, timeout_ms, cookie) do
    await_until!(timeout_ms, fn ->
      run =
        authed_get("/api/v1/runs/#{run_id}", cookie)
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
          flunk("Timeout aguardando condição assíncrona em ExtensionsMcpControlV070Test")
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

  defp run_frontend_v070_vm!(seed_data, body_js) do
    node = System.find_executable("node") || raise "node executable not found"
    frontend_dir = Path.expand("../frontend", __DIR__)
    language_path = Path.join(frontend_dir, "ui/language.js")
    mp_path = Path.join(frontend_dir, "ui/marketplace-plugins.js")
    ext_path = Path.join(frontend_dir, "ui/platform-extensions.js")
    plugin_host_path = Path.join(frontend_dir, "ui/plugin-host.js")
    mcp_path = Path.join(frontend_dir, "ui/mcp-station.js")
    app_path = Path.join(frontend_dir, "app.js")
    seed_json = Jason.encode!(seed_data)

    runner = """
    const fs = require("fs");
    const vm = require("vm");
    const code = [
      fs.readFileSync(#{Jason.encode!(language_path)}, "utf8"),
      fs.readFileSync(#{Jason.encode!(mp_path)}, "utf8"),
      fs.readFileSync(#{Jason.encode!(plugin_host_path)}, "utf8"),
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
      getBoundingClientRect: () => ({ left: 0, right: 100, top: 0, bottom: 40 }),
      scrollIntoView: noop,
      classList: { add: noop, remove: noop, toggle: noop, contains: () => false },
      querySelector: () => null,
      querySelectorAll: () => [],
      focus: noop,
      innerHTML: "",
      textContent: "",
      value: "",
      scrollWidth: 100,
      clientWidth: 100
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
        hash: "#/plugins",
        pathname: "/",
        search: "",
        origin: "http://127.0.0.1:8390",
        href: "http://127.0.0.1:8390/#/plugins",
        replace: function(h) { this.hash = h; }
      },
      history: { replaceState: noop, pushState: noop },
      localStorage: { getItem: () => null, setItem: noop, removeItem: noop },
      sessionStorage: { getItem: () => null, setItem: noop, removeItem: noop },
      navigator: { language: "pt-BR", clipboard: { writeText: () => Promise.resolve() } },
      document: {
        title: "",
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
      code + "\\n;globalThis.__v070 = { nav, state, ensurePlatformExtensionsState, platformExtensionsView, pluginSdkModalsHtml, ensureMcpStationState, normalizeMcpConfigPayload, mcpStationView, ensureMarketplaceHubState, marketplaceHubModalHtml, switchMarketplaceHubTab, openMarketplaceHub };",
      sandbox
    );
    const out = (function() {
      #{body_js}
    })();
    process.stdout.write(JSON.stringify(out));
    """

    {stdout, status} = System.cmd(node, ["-e", runner], stderr_to_stdout: true)
    assert status == 0, "Node VM runner v0.7.0 falhou (status #{status}):\n#{stdout}"
    Jason.decode!(stdout)
  end
end
