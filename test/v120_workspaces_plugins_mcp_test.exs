defmodule WallyWest.V120WorkspacesPluginsMcpTest do
  @moduledoc """
  Deterministic Wave 3A Homologation Suite (`Wally West v1.2.0` — Issues `#10` & `#11`):
    1. Issue #10 — Multi-Tenant Workspaces (`"default"` Day-0), Weighted Fair-Queueing (`WFQ` 500-vs-1),
       Priority Classes (`critical-hotfix` > `normal` > `batch-nightly`), `max_concurrent_slots`,
       FinOps Monthly Quotas (`WORKSPACE_QUOTA_EXCEEDED`), AES-256-GCM AAD Vault Isolation,
       Dedicated Workspace Runners, Salus IAM Zanzibar + OIDC Group Claims, and Protected
       Deployment Environments (`allowed_branches`, `locked`/`freeze_until`, SoD auto-gate,
       and Deployment Ledger with `rollback_revision`).
    2. Issue #11 — Plugin SDK v1.0 Ed25519 Pre-Extraction Package Signature Verification,
       OCI Distribution v2 Pull (`@sha256:` digest pinning, Bearer challenge, 307 cross-host
       redirect stripping `Authorization`, anti-SSRF), `wally:plugins:install` RBAC,
       Quota-Bounded `plugin:storage` KV (`1 MiB`/value, `32 MiB`/plugin, `ETag` CAS `412`,
       cross-plugin `403`, PostgreSQL `wally_plugin_kv` persistence & `uninstall` purge),
       MCP Streamable HTTP SSE (`GET /api/v1/mcp`), and `wally_simulate_dag` in `read_only` mode.
  """

  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias WallyWest.Auth.Salus

  alias WallyWest.{
    Environments,
    Integrations,
    PluginHost,
    PluginOci,
    PluginStorage,
    Queue,
    Router,
    Runners,
    Workspaces
  }

  @opts Router.init([])
  @admin_token "wally-v120-wave3a-admin-token-secret"
  @consent_sha String.duplicate("c", 64)

  # --- Ephemeral Loopback Plugin Backend for real `Bearer wally_plg_*` issuance ---
  defmodule Wave3PluginBackendPlug do
    import Plug.Conn

    def init(opts), do: opts

    def call(conn, _opts) do
      case conn.request_path do
        "/healthz" ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(200, Jason.encode!(%{"ok" => true}))

        _ ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(200, Jason.encode!(%{"plugin_backend" => true}))
      end
    end
  end

  # --- Ephemeral Salus IAM Mock (Phantom Sessions + Bearer Introspection) ---
  defmodule Wave3SalusMockPlug do
    import Plug.Conn

    @principals %{
      "sid_ws_b_alice_author" => %{
        "principal_id" => "u_alice_101",
        "tenant_id" => "t_corp",
        "email" => "alice.author@corp.internal",
        "display_name" => "Alice Deploy Author",
        "amr" => ["pwd", "totp"],
        "mfa_totp_enabled" => true,
        "direct_roles" => [
          "wally:operator",
          "wally:workspace:workspace-b:write"
        ],
        "transport_pqc_suite" => "X25519MLKEM768"
      },
      "sid_ws_b_bob_approver" => %{
        "principal_id" => "u_bob_202",
        "tenant_id" => "t_corp",
        "email" => "bob.approver@corp.internal",
        "display_name" => "Bob Release Approver",
        "amr" => ["pwd", "totp"],
        "mfa_totp_enabled" => true,
        "direct_roles" => [
          "wally:operator",
          "wally:workspace:workspace-b:operator"
        ],
        "transport_pqc_suite" => "X25519MLKEM768"
      },
      "sid_zanzibar_u123" => %{
        "principal_id" => "u_123",
        "tenant_id" => "t_corp",
        "email" => "u123@corp.internal",
        "display_name" => "Zanzibar Tuple Operator",
        "amr" => ["pwd"],
        "mfa_totp_enabled" => false,
        "direct_roles" => ["wally:viewer"],
        "transport_pqc_suite" => "X25519MLKEM768"
      },
      "sid_outsider_no_tuple" => %{
        "principal_id" => "u_999",
        "tenant_id" => "t_corp",
        "email" => "outsider@corp.internal",
        "display_name" => "Unassigned Viewer",
        "amr" => ["pwd"],
        "mfa_totp_enabled" => false,
        "direct_roles" => ["wally:viewer"],
        "transport_pqc_suite" => "X25519MLKEM768"
      },
      "sid_plugin_installer_only" => %{
        "principal_id" => "u_pkg_installer",
        "tenant_id" => "t_corp",
        "email" => "plugin-ci@corp.internal",
        "display_name" => "Plugin Supply-Chain Publisher",
        "amr" => ["pwd"],
        "mfa_totp_enabled" => false,
        "direct_roles" => ["wally:plugins:install"],
        "transport_pqc_suite" => "X25519MLKEM768"
      },
      "sid_only_operator" => %{
        "principal_id" => "u_plain_operator",
        "tenant_id" => "t_corp",
        "email" => "operator@corp.internal",
        "display_name" => "Plain CI Operator",
        "amr" => ["pwd"],
        "mfa_totp_enabled" => false,
        "direct_roles" => ["wally:operator"],
        "transport_pqc_suite" => "X25519MLKEM768"
      }
    }

    def init(opts), do: opts

    def call(conn, _opts) do
      case {conn.method, conn.request_path, extract_sid_or_bearer(conn)} do
        {"GET", "/t/default/authn/me", token} when is_map_key(@principals, token) ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(200, Jason.encode!(Map.fetch!(@principals, token)))

        _ ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(401, Jason.encode!(%{"error" => "UNAUTHORIZED"}))
      end
    end

    defp extract_sid_or_bearer(conn) do
      auth = conn |> get_req_header("authorization") |> List.first() |> to_string()

      case String.split(String.trim(auth), ~r/\s+/, parts: 2) do
        [scheme, tok] when tok != "" ->
          if String.downcase(scheme) == "bearer", do: tok, else: extract_cookie_sid(conn)

        _ ->
          extract_cookie_sid(conn)
      end
    end

    defp extract_cookie_sid(conn) do
      conn
      |> get_req_header("cookie")
      |> List.first()
      |> to_string()
      |> String.split(";")
      |> Enum.map(&String.trim/1)
      |> Enum.find_value(fn
        "sovereign_iam_sid=" <> sid -> sid
        "wally_salus_sid=" <> sid -> sid
        _ -> nil
      end)
    end
  end

  setup do
    wait_idle_local_jobs()

    app_keys = [
      :role,
      :storage_driver,
      :database_url,
      :database_direct_url,
      :workspaces_path,
      :environments_path,
      :zanzibar_checker,
      :plugin_allow_private,
      :plugin_allow_loopback,
      :plugin_backend_allow,
      :plugin_http_adapter,
      :seed_bundled_plugins,
      :bundled_plugins_dir,
      :artifact_dir,
      :cache_dir,
      :scm_object_dir,
      :mcp_mode,
      :serve_ui
    ]

    saved_app = Map.new(app_keys, fn k -> {k, Application.fetch_env(:wally_west, k)} end)

    env_keys = [
      "WALLY_MASTER_KEY",
      "WALLY_MASTER_KEY_PREVIOUS",
      "WALLY_ADMIN_TOKEN",
      "WALLY_STORAGE_DRIVER",
      "WALLY_DATABASE_URL",
      "WALLY_IAM_PROVIDER",
      "WALLY_SALUS_ISSUER_URL",
      "WALLY_SALUS_CLIENT_ID",
      "WALLY_SALUS_CLIENT_SECRET",
      "WALLY_SALUS_AUDIENCE",
      "WALLY_SALUS_REQUIRED",
      "WALLY_PLUGIN_TRUSTED_PUBKEYS",
      "WALLY_PLUGIN_REQUIRE_SIGNATURE",
      "WALLY_PLUGIN_OCI_ALLOW_PRIVATE_REGISTRIES",
      "WALLY_PLUGIN_OCI_INSECURE_HTTP",
      "WALLY_PLUGIN_OCI_AUTH",
      "WALLY_PLUGIN_ALLOW_LOOPBACK",
      "WALLY_PLUGIN_ALLOW_PRIVATE_BACKENDS",
      "WALLY_PLUGIN_ALLOW_TRUSTED",
      "WALLY_PLUGINS_DISABLED",
      "WALLY_PLUGINS_INSTALL_ENABLED",
      "WALLY_SEED_BUNDLED_PLUGINS",
      "WALLY_MCP_MODE",
      "WALLY_MCP_MODE_LOCKED"
    ]

    saved_sys = Map.new(env_keys, fn k -> {k, System.get_env(k)} end)

    tmp_root = Path.join(System.tmp_dir!(), "wally-v120-wave3a-" <> WallyWest.Ids.new())
    art_dir = Path.join(tmp_root, "artifacts")
    cache_dir = Path.join(tmp_root, "cache")
    scm_dir = Path.join(tmp_root, "scm")
    ws_path = Path.join(tmp_root, "workspaces.json")
    env_path = Path.join(tmp_root, "environments.json")

    File.mkdir_p!(art_dir)
    File.mkdir_p!(cache_dir)
    File.mkdir_p!(scm_dir)

    Enum.each(env_keys, &System.delete_env/1)
    System.put_env("WALLY_MASTER_KEY", "wave3a-v120-master-key-minimum-32-bytes-ok!!")
    System.put_env("WALLY_ADMIN_TOKEN", @admin_token)

    Application.put_env(:wally_west, :role, "all")
    Application.put_env(:wally_west, :storage_driver, :dets)
    Application.put_env(:wally_west, :artifact_dir, art_dir)
    Application.put_env(:wally_west, :cache_dir, cache_dir)
    Application.put_env(:wally_west, :scm_object_dir, scm_dir)
    Application.put_env(:wally_west, :workspaces_path, ws_path)
    Application.put_env(:wally_west, :environments_path, env_path)
    Application.delete_env(:wally_west, :zanzibar_checker)
    Application.delete_env(:wally_west, :mcp_mode)

    Queue.reset()
    Integrations.reset()
    Runners.reset()
    WallyWest.RunnerStream.reset()
    WallyWest.Audit.reset()
    WallyWest.Capacity.reset()
    WallyWest.PubSub.reset_live_logs()
    Workspaces.reset_for_test!()
    Environments.reset_for_test!()
    PluginHost.reset()
    PluginStorage.reset_for_test!()
    WallyWest.PluginEvents.reset()
    Salus.reset_cache()

    on_exit(fn ->
      wait_idle_local_jobs()

      System.delete_env("WALLY_STORAGE_DRIVER")
      System.delete_env("WALLY_DATABASE_URL")
      Application.put_env(:wally_west, :storage_driver, :dets)

      if pg_sup = Process.whereis(WallyWest.Storage.Postgres) do
        try do
          Supervisor.stop(pg_sup, :normal, 5_000)
        catch
          :exit, _ -> :ok
        end
      end

      Enum.each(saved_app, fn
        {k, {:ok, v}} -> Application.put_env(:wally_west, k, v)
        {k, :error} -> Application.delete_env(:wally_west, k)
      end)

      Enum.each(saved_sys, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      Queue.reset()
      Integrations.reset()
      Runners.reset()
      WallyWest.RunnerStream.reset()
      WallyWest.Audit.reset()
      WallyWest.Capacity.reset()
      WallyWest.PubSub.reset_live_logs()
      Workspaces.reset_for_test!()
      Environments.reset_for_test!()
      PluginHost.reset()
      PluginStorage.reset_for_test!()
      WallyWest.PluginEvents.reset()
      Salus.reset_cache()
      _ = File.rm_rf(tmp_root)
    end)

    {:ok, tmp_root: tmp_root}
  end

  # ============================================================================
  # 1. ISSUE #10 — MULTI-TENANT WORKSPACES, WFQ 500-VS-1, VAULT AAD, ZANZIBAR & ENVIRONMENTS
  # ============================================================================

  describe "Issue #10 — Workspaces, WFQ, Vault & Environments" do
    test "10.1 Day-0 default workspace, 409 delete guard, CRUD & CSP sync" do
      list_resp =
        admin_conn(:get, "/api/v1/workspaces")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert [%{"slug" => "default", "weight" => 100} | _] = list_resp["data"]

      # Deleting reserved 'default' workspace is blocked with 409 CANNOT_DELETE_DEFAULT_WORKSPACE
      del_default =
        admin_conn(:delete, "/api/v1/workspaces/default")
        |> Router.call(@opts)
        |> decode_json!(409)

      assert del_default["error"] == "CANNOT_DELETE_DEFAULT_WORKSPACE"

      # Create workspace-a, workspace-b and ephemeral workspace-temp via POST /api/v1/workspaces
      ws_a =
        admin_json_conn(:post, "/api/v1/workspaces", %{
          "slug" => "workspace-a",
          "name" => "Payments Core",
          "weight" => 100
        })
        |> Router.call(@opts)
        |> decode_json!(201)

      assert ws_a["slug"] == "workspace-a"
      assert ws_a["weight"] == 100

      ws_b =
        admin_json_conn(:post, "/api/v1/workspaces", %{
          "slug" => "workspace-b",
          "name" => "Platform Release",
          "weight" => 100,
          "oidc_groups" => ["team-platform-release"]
        })
        |> Router.call(@opts)
        |> decode_json!(201)

      assert ws_b["slug"] == "workspace-b"
      assert ws_b["oidc_groups"] == ["team-platform-release"]

      # Duplicate creation fails with 409 WORKSPACE_ALREADY_EXISTS
      dup =
        admin_json_conn(:post, "/api/v1/workspaces", %{"slug" => "workspace-a"})
        |> Router.call(@opts)
        |> decode_json!(409)

      assert dup["error"] == "WORKSPACE_ALREADY_EXISTS"

      # Ephemeral workspace lifecycle (create -> patch -> delete)
      _ws_tmp =
        admin_json_conn(:post, "/api/v1/workspaces", %{"slug" => "workspace-temp"})
        |> Router.call(@opts)
        |> decode_json!(201)

      patched =
        admin_json_conn(:patch, "/api/v1/workspaces/workspace-temp", %{"weight" => 250})
        |> Router.call(@opts)
        |> decode_json!(200)

      assert patched["weight"] == 250

      deleted =
        admin_conn(:delete, "/api/v1/workspaces/workspace-temp")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert deleted["deleted"] == true

      slugs_after =
        admin_conn(:get, "/api/v1/workspaces")
        |> Router.call(@opts)
        |> decode_json!(200)
        |> Map.fetch!("data")
        |> Enum.map(& &1["slug"])

      assert slugs_after == ["default", "workspace-a", "workspace-b"]

      # Verify frontend/index.html inline boot script matches Router CSP sha256 hash
      index_html =
        Path.expand("../frontend/index.html", __DIR__)
        |> File.read!()

      [_, inline_boot_js] = Regex.run(~r/<script>(.*?)<\/script>/s, index_html)
      boot_sha256_b64 = :crypto.hash(:sha256, inline_boot_js) |> Base.encode64()

      health_conn = conn(:get, "/health") |> Router.call(@opts)
      [csp_hdr] = get_resp_header(health_conn, "content-security-policy")
      assert csp_hdr =~ "'sha256-#{boot_sha256_b64}'"
    end

    test "10.2 Anti-starvation 500-vs-1 WFQ, priorities, max_slots & FinOps quota" do
      Application.put_env(:wally_west, :role, "controller")

      for slug <- ["workspace-a", "workspace-b", "workspace-cap", "workspace-finops"] do
        admin_json_conn(:post, "/api/v1/workspaces", %{"slug" => slug, "weight" => 100})
        |> Router.call(@opts)
        |> decode_json!(201)
      end

      reg =
        admin_json_conn(:post, "/api/v1/runners", %{
          "name" => "wfq-shared-fleet",
          "tags" => ["wfq-fleet"],
          "slots" => 64
        })
        |> Router.call(@opts)
        |> decode_json!(201)

      runner_id = get_in(reg, ["data", "id"])
      runner_token = reg["token"]

      {:ok, pipe_a} =
        WallyWest.create_pipeline(%{
          "name" => "ws-a-noisy-batch",
          "workspace_id" => "workspace-a",
          "runs_on" => ["wfq-fleet"],
          "steps" => [
            %{"key" => "compile", "name" => "Compile", "commands" => ["echo a"], "needs" => []}
          ]
        })

      {:ok, pipe_b} =
        WallyWest.create_pipeline(%{
          "name" => "ws-b-urgent-deploy",
          "workspace_id" => "workspace-b",
          "runs_on" => ["wfq-fleet"],
          "steps" => [
            %{"key" => "deploy", "name" => "Deploy", "commands" => ["echo b"], "needs" => []}
          ]
        })

      step_a = hd(pipe_a.steps)
      step_b = hd(pipe_b.steps)

      # 1. Warm 1 active job in workspace-a, then enqueue 500 MORE jobs in workspace-a + 1 deploy job in workspace-b:
      #    Proves that on the VERY NEXT FREE SLOT, workspace-b is dispatched immediately without waiting for the 500 jobs!
      warm_trig =
        Queue.insert_trigger(
          pipe_a.id,
          manual_trigger_attrs("workspace-a")
        )

      warm_job = Queue.enqueue(pipe_a, warm_trig, step_a)

      first_bundle =
        runner_claim!(runner_token, 0)

      assert first_bundle["job_id"] == warm_job.id

      ws_a_500_jobs =
        for idx <- 1..500 do
          trig =
            Queue.insert_trigger(
              pipe_a.id,
              manual_trigger_attrs("workspace-a", %{
                env: %{"FLOOD_SEQ" => Integer.to_string(idx)}
              })
            )

          Queue.enqueue(pipe_a, trig, step_a)
        end

      assert length(ws_a_500_jobs) == 500

      trig_b =
        Queue.insert_trigger(
          pipe_b.id,
          manual_trigger_attrs("workspace-b", %{revision: "v1.2.0"})
        )

      job_b = Queue.enqueue(pipe_b, trig_b, step_b)

      # Immediately claim next free slot -> MUST dispatch workspace-b's single deploy job ahead of all 500 workspace-a jobs!
      next_slot_bundle = runner_claim!(runner_token, 1)

      assert next_slot_bundle["job_id"] == job_b.id,
             "Anti-starvation failure: expected workspace-b job #{job_b.id} on next free slot, got #{next_slot_bundle["job_id"]}"

      queued_ws_a_remaining =
        WallyWest.list_jobs()
        |> Enum.count(&(&1.pipeline_id == pipe_a.id and &1.status == "queued"))

      assert queued_ws_a_remaining == 500

      # Also verify cold-start 500-vs-1 directly on a fresh reset: workspace-b wins by at most slot #2 (never #501!)
      Queue.reset()
      Workspaces.create_workspace(%{"slug" => "workspace-a", "weight" => 100})
      Workspaces.create_workspace(%{"slug" => "workspace-b", "weight" => 100})

      {:ok, reg2} =
        Runners.register_runner(%{
          "name" => "wfq-cold-runner",
          "tags" => ["wfq-cold"],
          "slots" => 64
        })

      runner_rec2 = Runners.get_runner_record(reg2["data"]["id"])

      {:ok, pa2} =
        WallyWest.create_pipeline(%{
          "name" => "cold-a",
          "workspace_id" => "workspace-a",
          "runs_on" => ["wfq-cold"],
          "steps" => [%{"key" => "s", "name" => "S", "commands" => ["echo a"]}]
        })

      {:ok, pb2} =
        WallyWest.create_pipeline(%{
          "name" => "cold-b",
          "workspace_id" => "workspace-b",
          "runs_on" => ["wfq-cold"],
          "steps" => [%{"key" => "s", "name" => "S", "commands" => ["echo b"]}]
        })

      for _ <- 1..500 do
        ta = Queue.insert_trigger(pa2.id, manual_trigger_attrs("workspace-a"))
        Queue.enqueue(pa2, ta, hd(pa2.steps))
      end

      tb = Queue.insert_trigger(pb2.id, manual_trigger_attrs("workspace-b"))

      jb_cold = Queue.enqueue(pb2, tb, hd(pb2.steps))

      {:ok, c1, _, _, _} = Queue.claim_for_runner(runner_rec2, 0, 30_000)
      {:ok, c2, _, _, _} = Queue.claim_for_runner(runner_rec2, 1, 30_000)
      assert jb_cold.id in [c1.id, c2.id]

      # 2. Strict Priority Class Precedence: critical-hotfix > normal > batch-nightly
      Queue.reset()
      Workspaces.create_workspace(%{"slug" => "workspace-prio", "weight" => 100})

      {:ok, reg_p} =
        Runners.register_runner(%{
          "name" => "prio-runner",
          "tags" => ["prio-tag"],
          "slots" => 8
        })

      prio_runner = Runners.get_runner_record(reg_p["data"]["id"])

      {:ok, pipe_prio} =
        WallyWest.create_pipeline(%{
          "name" => "prio-pipe",
          "workspace_id" => "workspace-prio",
          "runs_on" => ["prio-tag"],
          "steps" => [%{"key" => "work", "name" => "Work", "commands" => ["echo prio"]}]
        })

      t_batch =
        Queue.insert_trigger(
          pipe_prio.id,
          manual_trigger_attrs("workspace-prio", %{priority: "batch-nightly"})
        )

      j_batch = Queue.enqueue(pipe_prio, t_batch, hd(pipe_prio.steps))

      t_norm =
        Queue.insert_trigger(
          pipe_prio.id,
          manual_trigger_attrs("workspace-prio", %{priority: "normal"})
        )

      j_norm = Queue.enqueue(pipe_prio, t_norm, hd(pipe_prio.steps))

      t_hotfix =
        Queue.insert_trigger(
          pipe_prio.id,
          manual_trigger_attrs("workspace-prio", %{priority: "critical-hotfix"})
        )

      j_hotfix = Queue.enqueue(pipe_prio, t_hotfix, hd(pipe_prio.steps))

      {:ok, p1, _, _, _} = Queue.claim_for_runner(prio_runner, 0, 30_000)
      {:ok, p2, _, _, _} = Queue.claim_for_runner(prio_runner, 1, 30_000)
      {:ok, p3, _, _, _} = Queue.claim_for_runner(prio_runner, 2, 30_000)

      assert [p1.id, p2.id, p3.id] == [j_hotfix.id, j_norm.id, j_batch.id]

      # 3. Per-workspace max_concurrent_slots enforcement
      Workspaces.create_workspace(%{
        "slug" => "workspace-cap",
        "weight" => 100,
        "max_concurrent_slots" => 2
      })

      {:ok, pipe_cap} =
        WallyWest.create_pipeline(%{
          "name" => "cap-pipe",
          "workspace_id" => "workspace-cap",
          "runs_on" => ["prio-tag"],
          "steps" => [%{"key" => "cap_step", "name" => "Cap", "commands" => ["echo cap"]}]
        })

      for _ <- 1..3 do
        tc = Queue.insert_trigger(pipe_cap.id, manual_trigger_attrs("workspace-cap"))
        Queue.enqueue(pipe_cap, tc, hd(pipe_cap.steps))
      end

      assert {:ok, cap_j1, _, _, _} = Queue.claim_for_runner(prio_runner, 3, 30_000)
      assert {:ok, _cap_j2, _, _, _} = Queue.claim_for_runner(prio_runner, 4, 30_000)
      # 3rd concurrent slot for workspace-cap MUST be throttled (:empty) while 2 are running!
      assert :empty = Queue.claim_for_runner(prio_runner, 5, 30_000)

      # Completing 1 running job frees a slot and allows the 3rd queued job to dispatch
      assert {:ok, _} =
               Queue.finish_lease(cap_j1.lease_id, prio_runner.id, cap_j1.lease_epoch, %{
                 status: "succeeded",
                 exit_code: 0,
                 error: nil,
                 log: "done"
               })

      assert {:ok, _cap_j3, _, _, _} = Queue.claim_for_runner(prio_runner, 5, 30_000)

      # 4. Monthly FinOps Quota (monthly_minutes_quota -> WORKSPACE_QUOTA_EXCEEDED) + critical-hotfix override
      Workspaces.create_workspace(%{
        "slug" => "workspace-finops",
        "monthly_minutes_quota" => 5.0,
        "allow_hotfix_over_quota" => true
      })

      {:ok, pipe_finops} =
        WallyWest.create_pipeline(%{
          "name" => "finops-bounded-pipe",
          "workspace_id" => "workspace-finops",
          "runs_on" => ["prio-tag"],
          "steps" => [%{"key" => "build", "name" => "Build", "commands" => ["echo finops"]}]
        })

      # Consume full 5.0 minutes (300_000 ms)
      assert {:ok, updated_finops_ws} =
               Workspaces.record_compute_duration_ms("workspace-finops", 300_000)

      assert updated_finops_ws.used_minutes_month >= 5.0

      quota_denied =
        admin_json_conn(:post, "/api/v1/pipelines/#{pipe_finops.id}/triggers", %{
          "kind" => "manual",
          "revision" => "main",
          "priority" => "normal"
        })
        |> Router.call(@opts)
        |> decode_json!(422)

      assert quota_denied["error"] == "WORKSPACE_QUOTA_EXCEEDED"

      # Emergency critical-hotfix is permitted when allow_hotfix_over_quota == true
      hotfix_ok =
        admin_json_conn(:post, "/api/v1/pipelines/#{pipe_finops.id}/triggers", %{
          "kind" => "manual",
          "revision" => "main",
          "priority" => "critical-hotfix"
        })
        |> Router.call(@opts)
        |> decode_json!(201)

      assert hotfix_ok["priority"] == "critical-hotfix"
      _ = runner_id
    end

    test "10.3 Vault AES-256-GCM AAD cross-workspace isolation & private runners" do
      Application.put_env(:wally_west, :role, "controller")

      for slug <- ["workspace-a", "workspace-b"] do
        admin_json_conn(:post, "/api/v1/workspaces", %{"slug" => slug})
        |> Router.call(@opts)
        |> decode_json!(201)
      end

      secret_val = "pg_super_secret_ws_a_only_998877"

      created_sec =
        admin_json_conn(:post, "/api/v1/workspaces/workspace-a/secrets", %{
          "name" => "DB_PASS",
          "value" => secret_val
        })
        |> Router.call(@opts)
        |> decode_json!(201)

      assert created_sec["name"] == "DB_PASS"
      assert created_sec["workspace_id"] == "workspace-a"

      # Visible in workspace-a metadata (never plaintext), invisible in workspace-b and default
      ws_a_list =
        admin_conn(:get, "/api/v1/workspaces/workspace-a/secrets")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert Enum.map(ws_a_list["data"], & &1["name"]) == ["DB_PASS"]

      ws_b_list =
        admin_conn(:get, "/api/v1/workspaces/workspace-b/secrets")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert ws_b_list["data"] == []

      default_list =
        admin_conn(:get, "/api/v1/workspaces/default/secrets")
        |> Router.call(@opts)
        |> decode_json!(200)

      refute Enum.any?(default_list["data"], &(&1["name"] == "DB_PASS"))

      # Cryptographic AEAD AAD proof #1: JSON envelope sealed under workspace-a AAD fails tag check under workspace-b & default
      aad_a = Workspaces.vault_secret_aad("workspace-a", "DB_PASS")
      aad_b = Workspaces.vault_secret_aad("workspace-b", "DB_PASS")
      aad_def = Workspaces.vault_secret_aad("default", "DB_PASS")

      json_env = Integrations.encrypt_json_envelope(secret_val, aad_a)
      assert {:ok, ^secret_val} = Integrations.decrypt_json_envelope(json_env, aad_a)
      assert :error = Integrations.decrypt_json_envelope(json_env, aad_b)
      assert :error = Integrations.decrypt_json_envelope(json_env, aad_def)

      # Cryptographic AEAD AAD proof #2: Direct Vault record transplant from workspace-a into workspace-b & default
      parent = self()

      :sys.replace_state(WallyWest.Integrations, fn st ->
        [{{:ws_secret, "workspace-a", "DB_PASS"}, raw_ws_a_rec}] =
          :ets.lookup(st.table, {:ws_secret, "workspace-a", "DB_PASS"})

        send(parent, {:raw_vault_ct, raw_ws_a_rec.value_env.ct})

        :ets.insert(
          st.table,
          {{:ws_secret, "workspace-b", "DB_PASS"}, %{raw_ws_a_rec | workspace_id: "workspace-b"}}
        )

        :ets.insert(st.table, {{:secret, "DB_PASS"}, %{raw_ws_a_rec | workspace_id: "default"}})
        st
      end)

      assert_received {:raw_vault_ct, raw_ct}
      refute :binary.match(raw_ct, secret_val) != :nomatch

      # Decryption in workspace-b and default MUST fail-closed on GCM tag mismatch (0 leaked secrets!)
      assert Integrations.secret_pairs_for(%{workspace_id: "workspace-b"}, %{}) == []
      assert Integrations.secret_pairs_for(%{workspace_id: "default"}, %{}) == []

      assert Integrations.secret_pairs_for(%{workspace_id: "workspace-a"}, %{}) == [
               {"DB_PASS", secret_val}
             ]

      :sys.replace_state(WallyWest.Integrations, fn st ->
        :ets.delete(st.table, {:ws_secret, "workspace-b", "DB_PASS"})
        :ets.delete(st.table, {:secret, "DB_PASS"})
        st
      end)

      # Dedicated Private Runner bound to workspace-b refuses workspace-a jobs
      priv_reg =
        admin_json_conn(:post, "/api/v1/runners", %{
          "name" => "dedicated-ws-b-runner",
          "tags" => ["dedicated-linux"],
          "workspace_id" => "workspace-b",
          "slots" => 2
        })
        |> Router.call(@opts)
        |> decode_json!(201)

      assert get_in(priv_reg, ["data", "workspace_id"]) == "workspace-b"
      priv_token = priv_reg["token"]

      pipe_ws_a =
        admin_json_conn(:post, "/api/v1/workspaces/workspace-a/pipelines", %{
          "name" => "ws-a-attempts-steal",
          "runs_on" => ["dedicated-linux"],
          "steps" => [%{"key" => "s1", "name" => "S1", "commands" => ["echo a"]}]
        })
        |> Router.call(@opts)
        |> decode_json!(201)

      admin_json_conn(:post, "/api/v1/pipelines/#{pipe_ws_a["id"]}/triggers", %{
        "kind" => "manual",
        "revision" => "main"
      })
      |> Router.call(@opts)
      |> decode_json!(201)

      # Runner registered to workspace-b gets 204 No Content (refuses workspace-a's queued job!)
      refused_conn =
        json_conn(:post, "/api/v1/runners/claim", %{"slot_index" => 0, "wait_ms" => 0})
        |> put_req_header("authorization", "Bearer #{priv_token}")
        |> Router.call(@opts)

      assert refused_conn.status == 204

      # Enqueue a job in workspace-b -> dedicated workspace-b runner claims it immediately!
      admin_json_conn(:post, "/api/v1/workspaces/workspace-b/secrets", %{
        "name" => "WS_B_ONLY",
        "value" => "ws_b_secret_token_777"
      })
      |> Router.call(@opts)
      |> decode_json!(201)

      pipe_ws_b =
        admin_json_conn(:post, "/api/v1/workspaces/workspace-b/pipelines", %{
          "name" => "ws-b-legit-job",
          "runs_on" => ["dedicated-linux"],
          "steps" => [%{"key" => "s1", "name" => "S1", "commands" => ["echo b"]}]
        })
        |> Router.call(@opts)
        |> decode_json!(201)

      trig_ws_b =
        admin_json_conn(:post, "/api/v1/pipelines/#{pipe_ws_b["id"]}/triggers", %{
          "kind" => "manual",
          "revision" => "main"
        })
        |> Router.call(@opts)
        |> decode_json!(201)

      claimed_b = runner_claim!(priv_token, 0)
      assert claimed_b["trigger_id"] == trig_ws_b["id"]

      secret_names_in_bundle = Enum.map(claimed_b["scoped_secrets"], & &1["name"])
      assert "WS_B_ONLY" in secret_names_in_bundle
      refute "DB_PASS" in secret_names_in_bundle
    end

    test "10.4 Salus IAM Zanzibar ReBAC tuples & OIDC workspace claims" do
      {:ok, _} =
        Workspaces.create_workspace(%{
          "slug" => "workspace-b",
          "oidc_groups" => ["team-payments-sre"]
        })

      # 1. Direct OIDC role claim: wally:workspace:workspace-b:operator
      oidc_role_ctx = %{
        method: "oidc_bearer",
        principal: %{
          "principal_id" => "u_oidc_role",
          "direct_roles" => ["wally:workspace:workspace-b:operator"]
        }
      }

      assert :ok = Workspaces.authorize(oidc_role_ctx, "workspace-b", :read, salus_http?: false)

      assert :ok =
               Workspaces.authorize(oidc_role_ctx, "workspace-b", :operate, salus_http?: false)

      assert {:error, :forbidden} =
               Workspaces.authorize(oidc_role_ctx, "workspace-b", :write, salus_http?: false)

      assert {:error, :forbidden} =
               Workspaces.authorize(oidc_role_ctx, "workspace-a", :read, salus_http?: false)

      # 2. OIDC group claim mapped via workspace.oidc_groups + global wally:operator role
      oidc_group_ctx = %{
        method: "oidc_bearer",
        principal: %{
          "principal_id" => "u_oidc_grp",
          "direct_roles" => ["wally:operator"],
          "groups" => ["/team-payments-sre"]
        }
      }

      assert :ok =
               Workspaces.authorize(oidc_group_ctx, "workspace-b", :operate, salus_http?: false)

      # 3. Salus IAM Zanzibar ReBAC tuple checker (`workspace:workspace-b#operator@user:u_123`)
      zanzibar_tuples = MapSet.new(["workspace:workspace-b#operator@user:u_123"])

      checker_1 = fn tuple_str ->
        MapSet.member?(zanzibar_tuples, tuple_str)
      end

      u123_ctx = %{
        method: "salus_session",
        principal: %{"principal_id" => "u_123", "direct_roles" => ["wally:viewer"]}
      }

      outsider_ctx = %{
        method: "salus_session",
        principal: %{"principal_id" => "u_999", "direct_roles" => ["wally:viewer"]}
      }

      assert :ok =
               Workspaces.authorize(u123_ctx, "workspace-b", :operate,
                 zanzibar_checker: checker_1
               )

      assert {:error, :forbidden} =
               Workspaces.authorize(outsider_ctx, "workspace-b", :read,
                 zanzibar_checker: checker_1
               )

      # 4. End-to-end HTTP enforcement through Router with Salus session + injected zanzibar_checker
      {salus_srv, salus_url} = start_plug_server!(Wave3SalusMockPlug)
      on_exit(fn -> stop_bandit(salus_srv) end)

      System.put_env("WALLY_SALUS_ISSUER_URL", "#{salus_url}/t/default")
      System.put_env("WALLY_SALUS_REQUIRED", "true")
      Salus.reset_cache()
      Application.put_env(:wally_west, :zanzibar_checker, checker_1)

      allowed_http =
        conn(:get, "/api/v1/workspaces/workspace-b")
        |> put_req_header("cookie", "sovereign_iam_sid=sid_zanzibar_u123")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert allowed_http["slug"] == "workspace-b"

      denied_http =
        conn(:get, "/api/v1/workspaces/workspace-b")
        |> put_req_header("cookie", "sovereign_iam_sid=sid_outsider_no_tuple")
        |> Router.call(@opts)
        |> decode_json!(403)

      assert denied_http["error"] == "FORBIDDEN"
    end

    test "10.5 Protected environments: branches, freeze, SoD gate & rollback ledger" do
      Application.put_env(:wally_west, :role, "controller")
      {salus_srv, salus_url} = start_plug_server!(Wave3SalusMockPlug)
      on_exit(fn -> stop_bandit(salus_srv) end)

      System.put_env("WALLY_SALUS_ISSUER_URL", "#{salus_url}/t/default")
      System.put_env("WALLY_SALUS_REQUIRED", "true")
      Salus.reset_cache()

      admin_json_conn(:post, "/api/v1/workspaces", %{"slug" => "workspace-b"})
      |> Router.call(@opts)
      |> decode_json!(201)

      runner_reg =
        admin_json_conn(:post, "/api/v1/runners", %{
          "name" => "prod-deploy-runner",
          "tags" => ["prod-k8s"],
          "workspace_id" => "workspace-b",
          "slots" => 2
        })
        |> Router.call(@opts)
        |> decode_json!(201)

      runner_tok = runner_reg["token"]

      # Register protected 'production' environment in workspace-b
      prod_env =
        salus_json_conn(
          :post,
          "/api/v1/workspaces/workspace-b/environments",
          "sid_ws_b_alice_author",
          %{
            "slug" => "production",
            "name" => "Production Cluster",
            "allowed_branches" => ["main", "v*"],
            "require_approval" => true,
            "forbid_trigger_author" => true,
            "locked" => false
          }
        )
        |> Router.call(@opts)
        |> decode_json!(201)

      assert prod_env["slug"] == "production"
      assert prod_env["allowed_branches"] == ["main", "v*"]
      assert prod_env["require_approval"] == true
      assert prod_env["forbid_trigger_author"] == true

      # Create pipeline targeting environment: "production" WITHOUT manual step.approval (environment auto-injects SoD gate!)
      deploy_pipe =
        salus_json_conn(
          :post,
          "/api/v1/workspaces/workspace-b/pipelines",
          "sid_ws_b_alice_author",
          %{
            "name" => "payments-prod-release",
            "runs_on" => ["prod-k8s"],
            "steps" => [
              %{
                "key" => "rollout_prod",
                "name" => "Rollout Production",
                "environment" => "production",
                "commands" => ["echo deploying"]
              }
            ]
          }
        )
        |> Router.call(@opts)
        |> decode_json!(201)

      pipe_id = deploy_pipe["id"]

      # 1. Disallowed branch 'feat/x' -> 422 ENVIRONMENT_BRANCH_FORBIDDEN
      branch_denied =
        salus_json_conn(
          :post,
          "/api/v1/pipelines/#{pipe_id}/triggers",
          "sid_ws_b_alice_author",
          %{"kind" => "manual", "revision" => "feat/x"}
        )
        |> Router.call(@opts)
        |> decode_json!(422)

      assert branch_denied["error"] == "ENVIRONMENT_BRANCH_FORBIDDEN"

      # 2. Freeze window (`freeze_until` in the future) -> 422 ENVIRONMENT_FROZEN
      future_freeze =
        DateTime.utc_now() |> DateTime.add(3_600, :second) |> DateTime.to_iso8601()

      salus_json_conn(
        :post,
        "/api/v1/workspaces/workspace-b/environments",
        "sid_ws_b_alice_author",
        %{
          "slug" => "production",
          "freeze_until" => future_freeze,
          "freeze_reason" => "Black Friday Change Freeze"
        }
      )
      |> Router.call(@opts)
      |> decode_json!(201)

      frozen_denied =
        salus_json_conn(
          :post,
          "/api/v1/pipelines/#{pipe_id}/triggers",
          "sid_ws_b_alice_author",
          %{"kind" => "manual", "revision" => "main"}
        )
        |> Router.call(@opts)
        |> decode_json!(422)

      assert frozen_denied["error"] == "ENVIRONMENT_FROZEN"

      # Unfreeze environment
      salus_json_conn(
        :post,
        "/api/v1/workspaces/workspace-b/environments",
        "sid_ws_b_alice_author",
        %{"slug" => "production", "locked" => false, "freeze_until" => nil}
      )
      |> Router.call(@opts)
      |> decode_json!(201)

      # 3. Deploy #1 (v1.0.0) triggered by Alice -> step automatically promoted to "waiting_approval" with SoD!
      trig_v100 =
        salus_json_conn(
          :post,
          "/api/v1/pipelines/#{pipe_id}/triggers",
          "sid_ws_b_alice_author",
          %{"kind" => "manual", "revision" => "v1.0.0"}
        )
        |> Router.call(@opts)
        |> decode_json!(201)

      [job_v100] = Queue.list_jobs_for_trigger(trig_v100["id"])
      assert job_v100.status == "waiting_approval"

      # SoD enforcement: Author Alice CANNOT self-approve her own production deployment (403 FORBIDDEN)
      self_approve =
        salus_json_conn(
          :post,
          "/api/v1/jobs/#{job_v100.id}/approve",
          "sid_ws_b_alice_author",
          %{"note" => "trying self-approval"}
        )
        |> Router.call(@opts)
        |> decode_json!(403)

      assert self_approve["error"] == "FORBIDDEN"

      # Peer Approver Bob approves -> job transitions to "queued", runner claims and finishes "succeeded"
      bob_approved =
        salus_json_conn(
          :post,
          "/api/v1/jobs/#{job_v100.id}/approve",
          "sid_ws_b_bob_approver",
          %{"note" => "GMUD-1001 peer approved"}
        )
        |> Router.call(@opts)
        |> decode_json!(200)

      assert bob_approved["status"] == "queued"

      bundle_v100 = runner_claim!(runner_tok, 0)
      assert bundle_v100["job_id"] == job_v100.id
      runner_finish_succeeded!(runner_tok, bundle_v100)

      # 4. Deploy #2 (v1.1.0) triggered by Alice, approved by Bob, finished succeeded -> ledger records rollback_revision == "v1.0.0"
      trig_v110 =
        salus_json_conn(
          :post,
          "/api/v1/pipelines/#{pipe_id}/triggers",
          "sid_ws_b_alice_author",
          %{"kind" => "manual", "revision" => "v1.1.0"}
        )
        |> Router.call(@opts)
        |> decode_json!(201)

      [job_v110] = Queue.list_jobs_for_trigger(trig_v110["id"])
      assert job_v110.status == "waiting_approval"

      salus_json_conn(
        :post,
        "/api/v1/jobs/#{job_v110.id}/approve",
        "sid_ws_b_bob_approver",
        %{"note" => "GMUD-1002 peer approved"}
      )
      |> Router.call(@opts)
      |> decode_json!(200)

      bundle_v110 = runner_claim!(runner_tok, 0)
      assert bundle_v110["job_id"] == job_v110.id
      runner_finish_succeeded!(runner_tok, bundle_v110)

      ledger =
        salus_conn(
          :get,
          "/api/v1/workspaces/workspace-b/environments/production/deployments",
          "sid_ws_b_bob_approver"
        )
        |> Router.call(@opts)
        |> decode_json!(200)

      assert ledger["rollback_revision"] == "v1.0.0"
      assert ledger["active_deployment"]["revision"] == "v1.1.0"
      assert ledger["active_deployment"]["status"] == "succeeded"
      assert ledger["active_deployment"]["rollback_revision"] == "v1.0.0"
      assert ledger["active_deployment"]["previous_revision"] == "v1.0.0"
      assert Enum.map(ledger["data"], & &1["revision"]) == ["v1.1.0", "v1.0.0"]
    end
  end

  # ============================================================================
  # 2. ISSUE #11 — PLUGIN SDK V1.0 ED25519 + OCI PULL, RBAC, PLUGIN:STORAGE & MCP SSE / SIMULATE_DAG
  # ============================================================================

  describe "Issue #11 — Plugin OCI/Ed25519, Storage & MCP" do
    test "11.1 Ed25519 pre-extraction verification & OCI v2 pull with 307 redirect" do
      {pub32, priv32} = :crypto.generate_key(:eddsa, :ed25519)
      {_other_pub32, untrusted_priv32} = :crypto.generate_key(:eddsa, :ed25519)

      System.put_env(
        "WALLY_PLUGIN_TRUSTED_PUBKEYS",
        "corp-root-ed25519:#{Base.encode64(pub32)}"
      )

      # 1. Fail-closed BEFORE decompression: corrupt non-gzip bytes with valid outer SHA-256 MUST fail on signature, NOT invalid_package!
      not_even_gzip = "NOT_A_VALID_GZIP_STREAM_PAYLOAD_AT_ALL"
      not_gzip_sha = sha256_hex(not_even_gzip)

      no_sig_resp =
        admin_conn(:post, "/api/v1/plugin-packages", not_even_gzip)
        |> put_req_header("content-type", "application/gzip")
        |> put_req_header("x-wally-package-sha256", not_gzip_sha)
        |> Router.call(@opts)
        |> decode_json!(422)

      assert no_sig_resp["error"] == "signature_required"

      wrong_sig = PluginOci.sign_package_for_test(not_gzip_sha, untrusted_priv32)

      bad_sig_resp =
        admin_conn(:post, "/api/v1/plugin-packages", not_even_gzip)
        |> put_req_header("content-type", "application/gzip")
        |> put_req_header("x-wally-package-sha256", not_gzip_sha)
        |> put_req_header("x-wally-package-signature", wrong_sig)
        |> Router.call(@opts)
        |> decode_json!(422)

      assert bad_sig_resp["error"] == "invalid_package_signature"

      # 2. Authentic Ed25519-signed .tgz package installs cleanly with signature_verified == true
      {tgz_signed, sha_signed} =
        build_plugin_tgz!(id: "signed-finops-guard", version: "1.0.0")

      valid_sig = PluginOci.sign_package_for_test(sha_signed, priv32)

      # Tampered signature (1 flipped byte) rejected with 422 invalid_package_signature
      <<first_byte, rest_sig::binary>> = Base.decode64!(valid_sig)
      tampered_sig = Base.encode64(<<Bitwise.bxor(first_byte, 0xFF), rest_sig::binary>>)

      tampered_resp =
        admin_conn(:post, "/api/v1/plugin-packages", tgz_signed)
        |> put_req_header("content-type", "application/gzip")
        |> put_req_header("x-wally-package-sha256", sha_signed)
        |> put_req_header("x-wally-package-signature", tampered_sig)
        |> Router.call(@opts)
        |> decode_json!(422)

      assert tampered_resp["error"] == "invalid_package_signature"

      installed =
        admin_conn(:post, "/api/v1/plugin-packages", tgz_signed)
        |> put_req_header("content-type", "application/gzip")
        |> put_req_header("x-wally-package-sha256", sha_signed)
        |> put_req_header("x-wally-package-signature", valid_sig)
        |> put_req_header("x-wally-package-key-id", "corp-root-ed25519")
        |> Router.call(@opts)
        |> decode_json!(201)

      assert installed["id"] == "signed-finops-guard"
      assert installed["signature_verified"] == true
      assert installed["signer_key_id"] == "corp-root-ed25519"

      # 3. OCI Reference Pinning & Anti-SSRF checks
      assert {:error, :unpinned_oci_digest} =
               PluginOci.parse_oci_ref("oci://ghcr.io/acme/oci-plugin:1.0.0")

      assert {:error, :oci_registry_blocked} =
               PluginOci.parse_oci_ref(
                 "oci://169.254.169.254/acme/oci-plugin@sha256:#{sha_signed}"
               )

      # 4. OCI Distribution Spec v2 Pull via PluginHost.install_from_oci with injected :http_fetcher
      {oci_tgz, oci_layer_sha} =
        build_plugin_tgz!(id: "oci-registry-plugin", version: "1.2.0")

      oci_sig = PluginOci.sign_package_for_test(oci_layer_sha, priv32)

      oci_manifest_json =
        Jason.encode!(%{
          "schemaVersion" => 2,
          "mediaType" => "application/vnd.oci.image.manifest.v1+json",
          "annotations" => %{
            "org.wallywest.plugin.signature.ed25519" => oci_sig,
            "org.wallywest.plugin.key_id" => "corp-root-ed25519"
          },
          "layers" => [
            %{
              "mediaType" => "application/vnd.wally.plugin.package.v1+tar+gzip",
              "digest" => "sha256:#{oci_layer_sha}",
              "size" => byte_size(oci_tgz)
            }
          ]
        })

      manifest_sha = sha256_hex(oci_manifest_json)
      oci_ref = "oci://ghcr.io/acme/oci-registry-plugin:1.2.0@sha256:#{manifest_sha}"
      parent = self()

      fetcher = fn :get, url, headers ->
        hdr_map =
          Map.new(headers, fn {k, v} -> {String.downcase(to_string(k)), to_string(v)} end)

        cond do
          url == "https://ghcr.io/v2/acme/oci-registry-plugin/manifests/sha256:#{manifest_sha}" and
              hdr_map["authorization"] == nil ->
            {:ok, 401,
             [
               {"www-authenticate",
                ~s(Bearer realm="https://ghcr.io/token",service="ghcr.io",scope="repository:acme/oci-registry-plugin:pull")}
             ], ""}

          String.starts_with?(url, "https://ghcr.io/token?") ->
            {:ok, 200, [{"content-type", "application/json"}],
             Jason.encode!(%{"token" => "gho_ephemeral_oci_pull_token"})}

          url == "https://ghcr.io/v2/acme/oci-registry-plugin/manifests/sha256:#{manifest_sha}" and
              hdr_map["authorization"] == "Bearer gho_ephemeral_oci_pull_token" ->
            {:ok, 200, [{"content-type", "application/vnd.oci.image.manifest.v1+json"}],
             oci_manifest_json}

          url == "https://ghcr.io/v2/acme/oci-registry-plugin/blobs/sha256:#{oci_layer_sha}" and
              hdr_map["authorization"] == "Bearer gho_ephemeral_oci_pull_token" ->
            {:ok, 307,
             [
               {"location",
                "https://pkg-containers.githubusercontent.com/ghcr1/blobs/sha256/#{oci_layer_sha}"}
             ], ""}

          url ==
              "https://pkg-containers.githubusercontent.com/ghcr1/blobs/sha256/#{oci_layer_sha}" ->
            send(parent, {:cdn_redirect_headers, hdr_map})
            {:ok, 200, [{"content-type", "application/octet-stream"}], oci_tgz}

          true ->
            {:ok, 404, [], "unexpected_url:#{url}"}
        end
      end

      assert {:ok, 201, oci_summary} =
               PluginHost.install_from_oci(oci_ref, %{method: "admin_token"},
                 http_fetcher: fetcher
               )

      assert_received {:cdn_redirect_headers, cdn_hdrs}
      refute Map.has_key?(cdn_hdrs, "authorization")

      assert oci_summary["id"] == "oci-registry-plugin"
      assert oci_summary["version"] == "1.2.0"
      assert oci_summary["signature_verified"] == true
      assert oci_summary["signer_key_id"] == "corp-root-ed25519"
      assert oci_summary["oci_ref"] == oci_ref
    end

    test "11.2 RBAC wally:plugins:install upload vs viewer/operator 403" do
      {salus_srv, salus_url} = start_plug_server!(Wave3SalusMockPlug)
      on_exit(fn -> stop_bandit(salus_srv) end)

      System.put_env("WALLY_SALUS_ISSUER_URL", "#{salus_url}/t/default")
      System.put_env("WALLY_SALUS_REQUIRED", "true")
      Salus.reset_cache()

      {tgz, sha} = build_plugin_tgz!(id: "rbac-install-demo", version: "1.0.0")

      # wally:viewer -> 403
      viewer_resp =
        conn(:post, "/api/v1/plugin-packages", tgz)
        |> put_req_header("authorization", "Bearer sid_outsider_no_tuple")
        |> put_req_header("content-type", "application/gzip")
        |> put_req_header("x-wally-package-sha256", sha)
        |> Router.call(@opts)

      assert viewer_resp.status == 403

      # wally:operator -> 403
      operator_resp =
        conn(:post, "/api/v1/plugin-packages", tgz)
        |> put_req_header("authorization", "Bearer sid_only_operator")
        |> put_req_header("content-type", "application/gzip")
        |> put_req_header("x-wally-package-sha256", sha)
        |> Router.call(@opts)

      assert operator_resp.status == 403

      # wally:plugins:install (without iam:admin) -> 201 Created!
      installer_resp =
        conn(:post, "/api/v1/plugin-packages", tgz)
        |> put_req_header("authorization", "Bearer sid_plugin_installer_only")
        |> put_req_header("content-type", "application/gzip")
        |> put_req_header("x-wally-package-sha256", sha)
        |> Router.call(@opts)
        |> decode_json!(201)

      assert installer_resp["id"] == "rbac-install-demo"
      assert installer_resp["state"] == "installed"

      # SoD check: wally:plugins:install CANNOT self-enable/grant permissions without iam:admin (403)
      enable_denied =
        json_conn(:post, "/api/v1/plugin-packages/rbac-install-demo/enable", %{
          "granted_permissions" => [],
          "consent_manifest_sha256" => @consent_sha
        })
        |> put_req_header("authorization", "Bearer sid_plugin_installer_only")
        |> Router.call(@opts)

      assert enable_denied.status == 403
    end

    test "11.3 Quota-bounded plugin:storage CAS, 1MiB/32MiB caps, 403 scope & purge" do
      System.put_env("WALLY_PLUGIN_ALLOW_LOOPBACK", "1")
      {backend_srv, backend_url} = start_plug_server!(Wave3PluginBackendPlug)
      on_exit(fn -> stop_bandit(backend_srv) end)
      backend_port = URI.parse(backend_url).port

      alpha_key =
        install_and_enable_storage_plugin!("storage-alpha", backend_url, backend_port)

      beta_key =
        install_and_enable_storage_plugin!("storage-beta", backend_url, backend_port)

      assert String.starts_with?(alpha_key, "wally_plg_")
      assert String.starts_with?(beta_key, "wally_plg_")

      # 1. Create with If-None-Match: "*" -> 200 created: true + strong ETag
      put1_conn =
        conn(:put, "/api/v1/plugins/storage-alpha/storage/checkpoint:cursor", ~s({"seq":1}))
        |> put_req_header("authorization", "Bearer #{alpha_key}")
        |> put_req_header("content-type", "application/json")
        |> put_req_header("if-none-match", "*")
        |> Router.call(@opts)

      put1 = decode_json!(put1_conn, 200)
      assert put1["created"] == true
      etag1 = put1["etag"]
      assert get_resp_header(put1_conn, "etag") == [etag1]

      # Duplicate If-None-Match: "*" when key already exists -> 412 etag_mismatch
      dup_create =
        conn(:put, "/api/v1/plugins/storage-alpha/storage/checkpoint:cursor", ~s({"seq":2}))
        |> put_req_header("authorization", "Bearer #{alpha_key}")
        |> put_req_header("content-type", "application/json")
        |> put_req_header("if-none-match", "*")
        |> Router.call(@opts)
        |> decode_json!(412)

      assert dup_create["error"] == "etag_mismatch"

      # 2. Valid CAS update with If-Match: etag1 -> 200 + new etag2
      put2 =
        conn(:put, "/api/v1/plugins/storage-alpha/storage/checkpoint:cursor", ~s({"seq":2}))
        |> put_req_header("authorization", "Bearer #{alpha_key}")
        |> put_req_header("content-type", "application/json")
        |> put_req_header("if-match", etag1)
        |> Router.call(@opts)
        |> decode_json!(200)

      etag2 = put2["etag"]
      assert etag2 != etag1

      # Stale concurrent update with old etag1 -> 412 etag_mismatch
      stale_put =
        conn(:put, "/api/v1/plugins/storage-alpha/storage/checkpoint:cursor", ~s({"seq":3}))
        |> put_req_header("authorization", "Bearer #{alpha_key}")
        |> put_req_header("content-type", "application/json")
        |> put_req_header("if-match", etag1)
        |> Router.call(@opts)
        |> decode_json!(412)

      assert stale_put["error"] == "etag_mismatch"

      # GET value + conditional GET 304 Not Modified
      got =
        conn(:get, "/api/v1/plugins/storage-alpha/storage/checkpoint:cursor")
        |> put_req_header("authorization", "Bearer #{alpha_key}")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert got["etag"] == etag2
      assert Jason.decode!(got["value"]) == %{"seq" => 2}

      not_mod =
        conn(:get, "/api/v1/plugins/storage-alpha/storage/checkpoint:cursor")
        |> put_req_header("authorization", "Bearer #{alpha_key}")
        |> put_req_header("if-none-match", etag2)
        |> Router.call(@opts)

      assert not_mod.status == 304

      # 3. Cross-plugin namespace isolation: storage-beta's token MUST get 403 on storage-alpha!
      cross_get =
        conn(:get, "/api/v1/plugins/storage-alpha/storage/checkpoint:cursor")
        |> put_req_header("authorization", "Bearer #{beta_key}")
        |> Router.call(@opts)
        |> decode_json!(403)

      assert cross_get["error"] == "plugin_scope_denied"

      cross_put =
        conn(:put, "/api/v1/plugins/storage-alpha/storage/evil", ~s({"hack":true}))
        |> put_req_header("authorization", "Bearer #{beta_key}")
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)
        |> decode_json!(403)

      assert cross_put["error"] == "plugin_scope_denied"

      # 4. Per-value 1 MiB limit (1_048_577 bytes -> 413 storage_value_too_large)
      over_1mib = :binary.copy("A", 1_048_577)

      too_big =
        conn(:put, "/api/v1/plugins/storage-alpha/storage/oversized", over_1mib)
        |> put_req_header("authorization", "Bearer #{alpha_key}")
        |> put_req_header("content-type", "text/plain")
        |> Router.call(@opts)
        |> decode_json!(413)

      assert too_big["error"] == "storage_value_too_large"

      # DELETE with stale ETag -> 412, then valid ETag -> 200, subsequent GET -> 404
      del_stale =
        conn(:delete, "/api/v1/plugins/storage-alpha/storage/checkpoint:cursor")
        |> put_req_header("authorization", "Bearer #{alpha_key}")
        |> put_req_header("if-match", etag1)
        |> Router.call(@opts)
        |> decode_json!(412)

      assert del_stale["error"] == "etag_mismatch"

      del_ok =
        conn(:delete, "/api/v1/plugins/storage-alpha/storage/checkpoint:cursor")
        |> put_req_header("authorization", "Bearer #{alpha_key}")
        |> put_req_header("if-match", etag2)
        |> Router.call(@opts)
        |> decode_json!(200)

      assert del_ok["deleted"] == true

      after_del =
        conn(:get, "/api/v1/plugins/storage-alpha/storage/checkpoint:cursor")
        |> put_req_header("authorization", "Bearer #{alpha_key}")
        |> Router.call(@opts)

      assert after_del.status == 404

      # 5. Per-plugin 32 MiB quota enforcement (32 * 1 MiB = 33_554_432 B OK; +16 B -> 413 plugin_storage_quota_exceeded)
      exact_1mib = :binary.copy("Q", 1_048_576)

      for idx <- 1..32 do
        chunk_resp =
          conn(:put, "/api/v1/plugins/storage-alpha/storage/chunk-#{idx}", exact_1mib)
          |> put_req_header("authorization", "Bearer #{alpha_key}")
          |> put_req_header("content-type", "text/plain")
          |> Router.call(@opts)

        assert chunk_resp.status == 200
      end

      quota_exceeded =
        conn(:put, "/api/v1/plugins/storage-alpha/storage/chunk-overflow", "overflow-16bytes")
        |> put_req_header("authorization", "Bearer #{alpha_key}")
        |> put_req_header("content-type", "text/plain")
        |> Router.call(@opts)
        |> decode_json!(413)

      assert quota_exceeded["error"] == "plugin_storage_quota_exceeded"

      listed_chunks =
        conn(:get, "/api/v1/plugins/storage-alpha/storage?prefix=chunk-")
        |> put_req_header("authorization", "Bearer #{alpha_key}")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert listed_chunks["count"] == 32
      assert listed_chunks["total_bytes"] == 33_554_432

      usage_before_uninstall =
        conn(:get, "/api/v1/plugins/storage-alpha/storage-usage")
        |> put_req_header("authorization", "Bearer #{alpha_key}")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert usage_before_uninstall["keys_count"] == 32
      assert usage_before_uninstall["used_bytes"] == 33_554_432

      # 6. Automatic KV purge on plugin uninstall
      uninst =
        admin_conn(:delete, "/api/v1/plugin-packages/storage-alpha")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert uninst["status"] == "uninstalled"
      assert {:ok, %{"keys_count" => 0, "used_bytes" => 0}} = PluginStorage.usage("storage-alpha")
    end

    test "11.4 MCP Streamable HTTP SSE & wally_simulate_dag in read_only mode" do
      # 1. GET /api/v1/mcp without Accept: text/event-stream returns 405 Method Not Allowed
      get_405 =
        admin_conn(:get, "/api/v1/mcp")
        |> Router.call(@opts)

      assert get_405.status == 405
      assert get_resp_header(get_405, "allow") == ["POST"]

      # 2. GET /api/v1/mcp?max_events=2 with Accept: text/event-stream streams JSON-RPC 2.0 notifications
      parent = self()

      sse_task =
        Task.async(fn ->
          # Subscribe & notify parent once inside Router SSE loop by firing events shortly after start
          send(parent, :sse_task_started)

          admin_conn(:get, "/api/v1/mcp?max_events=2")
          |> put_req_header("accept", "text/event-stream")
          |> Router.call(@opts)
        end)

      assert_receive :sse_task_started, 1_000
      Process.sleep(40)

      {:ok, sse_pipe} =
        WallyWest.create_pipeline(%{
          "name" => "mcp-sse-observable-pipe",
          "steps" => [
            %{
              "key" => "prod_gate",
              "name" => "Prod Gate",
              "approval" => %{"required" => true},
              "commands" => ["echo ok"]
            }
          ]
        })

      WallyWest.Events.broadcast("job_updated", %{
        "id" => "job_sse_gate_01",
        "trigger_id" => "run_sse_01",
        "pipeline_id" => sse_pipe.id,
        "workspace_id" => "default",
        "step_key" => "prod_gate",
        "step_name" => "Prod Gate",
        "environment" => "production",
        "status" => "waiting_approval",
        "approval" => %{"required" => true}
      })

      WallyWest.Events.broadcast("run_updated", %{
        "id" => "run_sse_01",
        "pipeline_id" => sse_pipe.id,
        "pipeline_name" => sse_pipe.name,
        "workspace_id" => "default",
        "status" => "succeeded",
        "kind" => "manual",
        "revision" => "main",
        "duration_ms" => 1_250
      })

      sse_conn = Task.await(sse_task, 5_000)
      assert sse_conn.status == 200
      [sse_ct] = get_resp_header(sse_conn, "content-type")
      assert sse_ct =~ "text/event-stream"

      sse_events =
        sse_conn.resp_body
        |> String.split("\n\n", trim: true)
        |> Enum.flat_map(fn frame ->
          case Regex.run(~r/^data:\s*(\{.*\})$/m, frame) do
            [_, json_line] -> [Jason.decode!(json_line)]
            _ -> []
          end
        end)

      methods = Enum.map(sse_events, & &1["method"])
      assert "notifications/wally/connected" in methods
      assert "notifications/wally/gate_waiting" in methods
      assert "notifications/wally/run_status" in methods
      assert Enum.all?(sse_events, &(&1["jsonrpc"] == "2.0" and not Map.has_key?(&1, "id")))

      # 3. POST /api/v1/mcp tools/call wally_simulate_dag under WALLY_MCP_MODE=read_only
      System.put_env("WALLY_MCP_MODE", "read_only")
      System.put_env("WALLY_MCP_MODE_LOCKED", "true")

      runs_before = length(WallyWest.list_runs())
      jobs_before = length(WallyWest.list_jobs())

      sim_pipeline = %{
        "name" => "matrix-dag-dry-run-sim",
        "steps" => [
          %{
            "key" => "test_matrix",
            "name" => "Matrix Test",
            "runs_on" => ["linux-x64"],
            "strategy" => %{
              "max_parallel" => 2,
              "matrix" => %{
                "os" => ["ubuntu", "alpine"],
                "otp" => ["27", "28"]
              }
            },
            "commands" => ["mix test"]
          },
          %{
            "key" => "gpu_benchmark",
            "name" => "GPU Benchmark",
            "needs" => ["test_matrix"],
            "runs_on" => ["nvidia-h100-unprovisioned"],
            "commands" => ["./bench --cuda"]
          }
        ]
      }

      # Register an online runner only for linux-x64 so nvidia-h100-unprovisioned is flagged in unmatched_runs_on
      assert {:ok, sim_reg} =
               Runners.register_runner(%{
                 "name" => "sim-linux-runner",
                 "tags" => ["linux-x64"],
                 "slots" => 4
               })

      assert {:ok, _} =
               Runners.record_heartbeat(sim_reg["data"]["id"], %{
                 "hostname" => "sim-linux-host-01",
                 "slots" => 4,
                 "busy_slots" => 0
               })

      rpc_resp =
        admin_json_conn(:post, "/api/v1/mcp", %{
          "jsonrpc" => "2.0",
          "id" => 77,
          "method" => "tools/call",
          "params" => %{
            "name" => "wally_simulate_dag",
            "arguments" => %{
              "pipeline" => sim_pipeline,
              "runner_cost_per_minute_usd" => 0.05
            }
          }
        })
        |> Router.call(@opts)
        |> decode_json!(200)

      result = rpc_resp["result"]
      assert result["isError"] == false
      [%{"type" => "text", "text" => report_json} | _] = result["content"]
      report = Jason.decode!(report_json)

      assert report["ok"] == true
      assert report["dry_run"] == true
      assert report["declared_steps_count"] == 2
      assert report["expanded_steps_count"] == 5
      assert report["waves_count"] == 2
      assert length(report["waves"]) == 2
      assert [%{"group" => "test_matrix"} = mg] = report["matrix_groups"]
      assert (mg["cells_count"] || mg["total_cells"] || length(mg["cells"] || [])) == 4
      assert is_number(report["critical_path_p50_ms"]) and report["critical_path_p50_ms"] > 0

      assert is_number(report["critical_path_p95_ms"]) and
               report["critical_path_p95_ms"] >= report["critical_path_p50_ms"]

      assert [
               %{
                 "step_key" => "gpu_benchmark",
                 "runs_on" => ["nvidia-h100-unprovisioned"]
               }
             ] = report["unmatched_runs_on"]

      assert is_number(report["estimated_cost_usd"]) and report["estimated_cost_usd"] > 0

      # Strict Zero Side-Effects Guarantee: ZERO runs and ZERO jobs created!
      assert length(WallyWest.list_runs()) == runs_before
      assert length(WallyWest.list_jobs()) == jobs_before
    end
  end

  # ============================================================================
  # 3. POSTGRESQL 16.16 REAL INTEGRATION FOR WAVE 3A (ACTIVE WHEN WALLY_TEST_POSTGRES_URL SET)
  # ============================================================================

  if System.get_env("WALLY_TEST_POSTGRES_URL") not in [nil, ""] do
    test "11.5 PostgreSQL 16.16 HA — Workspaces, PG WFQ & wally_plugin_kv CAS/purge" do
      pg_url = String.trim(System.fetch_env!("WALLY_TEST_POSTGRES_URL"))
      Application.put_env(:wally_west, :role, "controller")

      if Process.whereis(WallyWest.Storage.Postgres) == nil do
        {:ok, db_cfg} =
          WallyWest.Storage.database_config(%{
            "WALLY_DATABASE_URL" => pg_url,
            "WALLY_DATABASE_POOL_SIZE" => "10",
            "WALLY_DATABASE_PREPARE" => "unnamed"
          })

        {:ok, pid} = WallyWest.Storage.Postgres.start_link(database_config: db_cfg)
        Process.unlink(pid)
      end

      :ok = WallyWest.Storage.Postgres.migrate!()
      :ok = WallyWest.Storage.Postgres.reset!()

      Application.put_env(:wally_west, :storage_driver, :postgres)
      Application.put_env(:wally_west, :database_url, pg_url)
      assert WallyWest.Storage.postgres?() == true

      Workspaces.reset_for_test!()
      Environments.reset_for_test!()
      PluginHost.reset()
      PluginStorage.reset_for_test!()

      # 1. Persist Workspaces & Protected Environments in PostgreSQL 16 and verify reload from SQL
      assert {:ok, _} =
               Workspaces.create_workspace(%{"slug" => "pg-ws-a", "weight" => 100})

      assert {:ok, _} =
               Workspaces.create_workspace(%{"slug" => "pg-ws-b", "weight" => 100})

      assert {:ok, _} =
               Environments.upsert_environment("pg-ws-b", %{
                 "slug" => "production",
                 "allowed_branches" => ["main"],
                 "require_approval" => true
               })

      :ok = Workspaces.reload_from_storage()
      :ok = Environments.reload_from_storage()
      assert Workspaces.get_workspace("pg-ws-b").slug == "pg-ws-b"
      assert Environments.get_environment("pg-ws-b", "production").allowed_branches == ["main"]

      # 2. PostgreSQL WFQ anti-starvation on real wally_jobs table
      {:ok, p_a} =
        WallyWest.create_pipeline(%{
          "name" => "pg-wfq-a",
          "workspace_id" => "pg-ws-a",
          "runs_on" => ["pg-wfq"],
          "steps" => [%{"key" => "s", "name" => "S", "commands" => ["echo a"]}]
        })

      {:ok, p_b} =
        WallyWest.create_pipeline(%{
          "name" => "pg-wfq-b",
          "workspace_id" => "pg-ws-b",
          "runs_on" => ["pg-wfq"],
          "steps" => [%{"key" => "s", "name" => "S", "commands" => ["echo b"]}]
        })

      for _ <- 1..40 do
        ta = Queue.insert_trigger(p_a.id, manual_trigger_attrs("pg-ws-a"))
        Queue.enqueue(p_a, ta, hd(p_a.steps))
      end

      tb = Queue.insert_trigger(p_b.id, manual_trigger_attrs("pg-ws-b"))

      jb = Queue.enqueue(p_b, tb, hd(p_b.steps))

      {:ok, pg_reg} =
        Runners.register_runner(%{
          "name" => "pg-wfq-runner",
          "tags" => ["pg-wfq"],
          "slots" => 8
        })

      pg_runner = Runners.get_runner_record(pg_reg["data"]["id"])
      {:ok, pg_c1, _, _, _} = Queue.claim_for_runner(pg_runner, 0, 30_000)
      {:ok, pg_c2, _, _, _} = Queue.claim_for_runner(pg_runner, 1, 30_000)
      assert jb.id in [pg_c1.id, pg_c2.id]

      # 3. Real PostgreSQL 16 wally_plugin_kv persistence, advisory-locked CAS & uninstall SQL purge
      System.put_env("WALLY_PLUGIN_ALLOW_LOOPBACK", "1")
      {backend_srv, backend_url} = start_plug_server!(Wave3PluginBackendPlug)
      on_exit(fn -> stop_bandit(backend_srv) end)
      backend_port = URI.parse(backend_url).port

      pg_plg_key =
        install_and_enable_storage_plugin!("pg-kv-plugin", backend_url, backend_port)

      created =
        conn(:put, "/api/v1/plugins/pg-kv-plugin/storage/ledger:head", ~s({"epoch":42}))
        |> put_req_header("authorization", "Bearer #{pg_plg_key}")
        |> put_req_header("content-type", "application/json")
        |> put_req_header("if-none-match", "*")
        |> Router.call(@opts)
        |> decode_json!(200)

      pg_etag = created["etag"]

      # Verify physical row exists in PostgreSQL wally_plugin_kv
      rows =
        WallyWest.Storage.Postgres.query!(
          "SELECT plugin_id, kv_key, etag FROM wally_plugin_kv WHERE plugin_id = $1",
          ["pg-kv-plugin"]
        ).rows

      assert rows == [["pg-kv-plugin", "ledger:head", pg_etag]]

      # Stale CAS fails with 412 in PostgreSQL transaction
      stale_pg =
        conn(:put, "/api/v1/plugins/pg-kv-plugin/storage/ledger:head", ~s({"epoch":43}))
        |> put_req_header("authorization", "Bearer #{pg_plg_key}")
        |> put_req_header("content-type", "application/json")
        |> put_req_header("if-match", "\"sha256:" <> String.duplicate("0", 64) <> "\"")
        |> Router.call(@opts)

      assert stale_pg.status == 412

      # Uninstalling plugin automatically purges rows from PostgreSQL wally_plugin_kv
      admin_conn(:delete, "/api/v1/plugin-packages/pg-kv-plugin")
      |> Router.call(@opts)
      |> decode_json!(200)

      rows_after =
        WallyWest.Storage.Postgres.query!(
          "SELECT COUNT(*)::integer FROM wally_plugin_kv WHERE plugin_id = $1",
          ["pg-kv-plugin"]
        ).rows

      assert rows_after == [[0]]
    end
  end

  # ============================================================================
  # Test Helpers
  # ============================================================================

  defp install_and_enable_storage_plugin!(plugin_id, backend_url, backend_port) do
    {tgz, sha} =
      build_plugin_tgz!(
        id: plugin_id,
        version: "1.0.0",
        permissions: ["plugin:storage", "pipelines:read"],
        backend_url: backend_url
      )

    admin_conn(:post, "/api/v1/plugin-packages", tgz)
    |> put_req_header("content-type", "application/gzip")
    |> put_req_header("x-wally-package-sha256", sha)
    |> Router.call(@opts)
    |> decode_json!(201)

    enabled =
      admin_json_conn(:post, "/api/v1/plugin-packages/#{plugin_id}/enable", %{
        "grant" => ["plugin:storage", "pipelines:read"],
        "pipeline_scope" => "all",
        "consent_manifest_sha256" => @consent_sha,
        "backend_ack" => %{
          "host" => "127.0.0.1",
          "port" => backend_port,
          "ips" => ["127.0.0.1"]
        }
      })
      |> Router.call(@opts)
      |> decode_json!(200)

    get_in(enabled, ["credentials", "api_key"])
  end

  defp manual_trigger_attrs(workspace_id, extra \\ %{}) do
    Map.merge(
      %{
        kind: "manual",
        provider: nil,
        every_seconds: nil,
        repo: nil,
        revision: "main",
        branch: "main",
        workspace_id: workspace_id
      },
      extra
    )
  end

  defp runner_claim!(runner_token, slot_index) do
    json_conn(:post, "/api/v1/runners/claim", %{
      "slot_index" => slot_index,
      "wait_ms" => 0
    })
    |> put_req_header("authorization", "Bearer #{runner_token}")
    |> Router.call(@opts)
    |> decode_json!(200)
  end

  defp runner_finish_succeeded!(runner_token, bundle) do
    lease_id = bundle["lease_id"]
    lease_epoch = bundle["lease_epoch"]

    json_conn(:post, "/api/v1/runners/leases/#{lease_id}/finish", %{
      "lease_epoch" => lease_epoch,
      "status" => "succeeded",
      "exit_code" => 0,
      "log" => "deployed ok\n"
    })
    |> put_req_header("authorization", "Bearer #{runner_token}")
    |> Router.call(@opts)
    |> decode_json!(200)
  end

  defp admin_conn(method, path, body \\ nil) do
    conn(method, path, body)
    |> put_req_header("authorization", "Bearer #{@admin_token}")
  end

  defp admin_json_conn(method, path, body_map) do
    json_conn(method, path, body_map)
    |> put_req_header("authorization", "Bearer #{@admin_token}")
  end

  defp salus_conn(method, path, sid) do
    conn(method, path)
    |> put_req_header("cookie", "sovereign_iam_sid=#{sid}")
  end

  defp salus_json_conn(method, path, sid, body_map) do
    json_conn(method, path, body_map)
    |> put_req_header("cookie", "sovereign_iam_sid=#{sid}")
  end

  defp json_conn(method, path, body_map) do
    conn(method, path, Jason.encode!(body_map))
    |> put_req_header("content-type", "application/json")
  end

  defp decode_json!(conn, expected_status) do
    assert conn.status == expected_status,
           "Expected HTTP #{expected_status}, got #{conn.status}: #{conn.resp_body}"

    Jason.decode!(conn.resp_body)
  end

  defp sha256_hex(bin), do: :crypto.hash(:sha256, bin) |> Base.encode16(case: :lower)

  defp build_plugin_tgz!(opts) do
    id = Keyword.fetch!(opts, :id)
    version = Keyword.fetch!(opts, :version)
    permissions = Keyword.get(opts, :permissions, [])
    backend_url = Keyword.get(opts, :backend_url)

    entry_js =
      "WallyPluginSDK.definePlugin({id:'#{id}',extensions:{main:function(r){r.textContent='ok';}}});"

    manifest =
      %{
        "id" => id,
        "version" => version,
        "sdk" => "1",
        "title" => %{"pt-BR" => "Plugin #{id}", "en" => "Plugin #{id}"},
        "permissions" => permissions,
        "frontend" => %{
          "entry" => "entry.js",
          "sha256" => sha256_hex(entry_js),
          "isolation" => "sandboxed",
          "styles" => [],
          "assets" => []
        },
        "events" => [],
        "extensions" => [
          %{
            "point" => "page",
            "id" => "main",
            "title" => %{"pt-BR" => "Principal", "en" => "Main"},
            "icon" => "puzzle"
          }
        ]
      }
      |> then(fn m ->
        if is_binary(backend_url) do
          Map.put(m, "backend", %{
            "url" => backend_url,
            "health" => "/healthz",
            "events_path" => "/wally/events",
            "timeout_ms" => 5_000
          })
        else
          m
        end
      end)

    tar_bin =
      build_raw_tar_bytes!([
        {"wally-plugin.json", Jason.encode!(manifest)},
        {"entry.js", entry_js}
      ])

    tgz = :zlib.gzip(tar_bin)
    {tgz, sha256_hex(tgz)}
  end

  defp build_raw_tar_bytes!(entries) do
    blocks =
      Enum.map(entries, fn {name, content} ->
        size = byte_size(content)
        header = build_ustar_header(name, size)
        header <> pad_tar_512(content)
      end)

    IO.iodata_to_binary([blocks, :binary.copy(<<0>>, 1024)])
  end

  defp build_ustar_header(name, size) do
    name_f = pad_nul(name, 100)
    mode_f = pad_nul("0000644", 8)
    uid_f = pad_nul("0000000", 8)
    gid_f = pad_nul("0000000", 8)
    size_f = pad_nul(size |> Integer.to_string(8) |> String.pad_leading(11, "0"), 12)
    mtime_f = pad_nul("00000000000", 12)
    chksum_placeholder = "        "
    type_f = <<?0>>
    link_f = pad_nul("", 100)
    magic_f = "ustar\0"
    ver_f = "00"
    rest_f = :binary.copy(<<0>>, 247)

    raw =
      IO.iodata_to_binary([
        name_f,
        mode_f,
        uid_f,
        gid_f,
        size_f,
        mtime_f,
        chksum_placeholder,
        type_f,
        link_f,
        magic_f,
        ver_f,
        rest_f
      ])

    chksum = raw |> :binary.bin_to_list() |> Enum.sum()
    chksum_f = (chksum |> Integer.to_string(8) |> String.pad_leading(6, "0")) <> "\0 "
    <<prefix::binary-size(148), _::binary-size(8), suffix::binary>> = raw
    prefix <> chksum_f <> suffix
  end

  defp pad_nul(bin, len) do
    b = binary_part(bin, 0, min(byte_size(bin), len))
    b <> :binary.copy(<<0>>, len - byte_size(b))
  end

  defp pad_tar_512(bin) do
    rem_b = rem(byte_size(bin), 512)
    if rem_b == 0, do: bin, else: bin <> :binary.copy(<<0>>, 512 - rem_b)
  end

  defp start_plug_server!(plug_mod) do
    {:ok, srv} = Bandit.start_link(plug: plug_mod, ip: {127, 0, 0, 1}, port: 0, scheme: :http)
    Process.unlink(srv)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(srv)
    {srv, "http://127.0.0.1:#{port}"}
  end

  defp stop_bandit(srv) when is_pid(srv) do
    if Process.alive?(srv), do: Supervisor.stop(srv, :normal, 5_000)
  catch
    :exit, _ -> :ok
  end

  defp wait_idle_local_jobs do
    if Process.whereis(WallyWest.JobSupervisor) do
      Enum.reduce_while(1..100, :ok, fn _, :ok ->
        if DynamicSupervisor.count_children(WallyWest.JobSupervisor).active == 0 do
          {:halt, :ok}
        else
          Process.sleep(15)
          {:cont, :ok}
        end
      end)
    end
  end
end
