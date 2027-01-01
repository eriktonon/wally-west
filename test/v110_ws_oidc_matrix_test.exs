defmodule WallyWest.V110WsOidcMatrixTest do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias WallyWest.Router
  alias WallyWest.Runner.WsClient

  @opts Router.init([])

  setup do
    wait_idle_local_jobs()

    app_keys = [
      :role,
      :storage_driver,
      :database_url,
      :database_direct_url,
      :runner_ttl_ms,
      :lease_ttl_ms,
      :runner_bootstrap_token,
      :runner_heartbeat_flush_ms,
      :retention_runs,
      :artifact_dir,
      :cache_dir,
      :scm_object_dir,
      :workload_oidc_keys_path,
      :marketplace_catalogs_path,
      :max_matrix_cells,
      :max_run_steps,
      :github_http_fun,
      :gitlab_http_fun
    ]

    saved_app = Map.new(app_keys, fn k -> {k, Application.fetch_env(:wally_west, k)} end)

    env_keys = [
      "WALLY_MASTER_KEY",
      "WALLY_MASTER_KEY_PREVIOUS",
      "WALLY_ADMIN_TOKEN",
      "WALLY_STORAGE_DRIVER",
      "WALLY_DATABASE_URL",
      "WALLY_OIDC_ISSUER_URL",
      "WALLY_OIDC_DEFAULT_AUDIENCE",
      "WALLY_OIDC_TOKEN_TTL_SECONDS",
      "WALLY_MAX_MATRIX_CELLS",
      "WALLY_MAX_RUN_STEPS",
      "WALLY_RUNNER_WS_ENABLED"
    ]

    saved_sys = Map.new(env_keys, fn k -> {k, System.get_env(k)} end)

    tmp_root = Path.join(System.tmp_dir!(), "wally-v110-wave2-" <> WallyWest.Ids.new())
    art_dir = Path.join(tmp_root, "artifacts")
    cache_dir = Path.join(tmp_root, "cache")
    scm_dir = Path.join(tmp_root, "scm-objects")
    oidc_keys_path = Path.join(tmp_root, "workload-oidc-keys.enc")
    catalogs_path = Path.join(tmp_root, "marketplace-catalogs.json")

    File.mkdir_p!(art_dir)
    File.mkdir_p!(cache_dir)
    File.mkdir_p!(scm_dir)

    Enum.each(env_keys, &System.delete_env/1)
    System.put_env("WALLY_MASTER_KEY", "test-master-key-wave2-v110-minimum-32-bytes-ok!")

    Application.put_env(:wally_west, :role, "all")
    Application.put_env(:wally_west, :storage_driver, :dets)
    Application.put_env(:wally_west, :artifact_dir, art_dir)
    Application.put_env(:wally_west, :cache_dir, cache_dir)
    Application.put_env(:wally_west, :scm_object_dir, scm_dir)
    Application.put_env(:wally_west, :workload_oidc_keys_path, oidc_keys_path)
    Application.put_env(:wally_west, :marketplace_catalogs_path, catalogs_path)
    Application.delete_env(:wally_west, :max_matrix_cells)
    Application.delete_env(:wally_west, :max_run_steps)

    WallyWest.Queue.reset()
    WallyWest.Integrations.reset()
    WallyWest.Runners.reset()
    WallyWest.RunnerStream.reset()
    WallyWest.Audit.reset()
    WallyWest.Capacity.reset()
    WallyWest.PubSub.reset_live_logs()
    WallyWest.WorkloadOidc.reset_for_test!()
    WallyWest.Marketplace.reset_remote_catalogs()
    WallyWest.ReusableWorkflow.clear_cache()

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

      WallyWest.Queue.reset()
      WallyWest.Integrations.reset()
      WallyWest.Runners.reset()
      WallyWest.RunnerStream.reset()
      WallyWest.Audit.reset()
      WallyWest.Capacity.reset()
      WallyWest.PubSub.reset_live_logs()
      WallyWest.WorkloadOidc.reset_for_test!()
      WallyWest.Marketplace.reset_remote_catalogs()
      WallyWest.ReusableWorkflow.clear_cache()
      _ = File.rm_rf(tmp_root)
    end)

    {:ok, tmp_root: tmp_root, art_dir: art_dir}
  end

  # ============================================================================
  # 1. Issue #7 — Multiplexed WebSocket Runner Control Channel & Backpressure
  # ============================================================================

  test "Issue #7 (1/3) — WsClient welcome (16 credits), ping/pong, heartbeat, sub-50ms claim & sub-50ms lease.cancel" do
    Application.put_env(:wally_west, :role, "controller")
    {ctrl_srv, ctrl_url} = start_bandit_controller!()
    on_exit(fn -> stop_bandit(ctrl_srv) end)

    # Rejects unauthorized WebSocket upgrade with 401
    {:ok, bad_ws} =
      WsClient.start(
        url: ctrl_url,
        runner_token: "wally_rnr_invalid_unauthorized_token_00000"
      )

    assert_receive {:ws_disconnected, ^bad_ws, {:http_rejected, 401}}, 2_000

    # Register authentic runner
    reg =
      json_conn(:post, "/api/v1/runners", %{
        "name" => "ws-control-runner-1",
        "tags" => ["ws-fast", "linux"],
        "slots" => 2
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    runner_id = get_in(reg, ["data", "id"])
    runner_token = reg["token"]
    assert String.starts_with?(runner_token, "wally_rnr_")

    {:ok, ws_pid} = WsClient.start(url: ctrl_url, runner_token: runner_token)
    on_exit(fn -> WsClient.close(ws_pid) end)

    assert_receive {:ws_connected, ^ws_pid, welcome}, 2_000
    assert welcome["type"] == "welcome"
    assert welcome["runner_id"] == runner_id
    assert welcome["log_credits"] == 16
    assert welcome["max_chunk_bytes"] == 65_536
    assert WallyWest.RunnerStream.connected?(runner_id) == true

    # Ping -> Pong
    WsClient.send_json(ws_pid, %{"type" => "ping"})
    assert_receive {:ws_frame, ^ws_pid, %{"type" => "pong", "ts" => ts}}, 1_000
    assert is_integer(ts)

    # Heartbeat -> Heartbeat Ack
    WsClient.send_json(ws_pid, %{
      "type" => "heartbeat",
      "hostname" => "ws-fast-host-01",
      "slots" => 2,
      "busy_slots" => 0
    })

    assert_receive {:ws_frame, ^ws_pid,
                    %{
                      "type" => "heartbeat.ack",
                      "state" => "active",
                      "cancel_leases" => []
                    }},
                   1_000

    # Sub-50ms reactive push job.available + claim -> claim.bundle
    {:ok, pipeline} =
      WallyWest.create_pipeline(%{
        "name" => "ws-reactive-claim-bench",
        "steps" => [
          %{
            "key" => "fast_step",
            "name" => "Fast Step",
            "runs_on" => ["ws-fast"],
            "commands" => ["echo ws-fast"],
            "needs" => []
          }
        ]
      })

    trigger =
      WallyWest.Queue.insert_trigger(pipeline.id, %{
        kind: "manual",
        provider: nil,
        every_seconds: nil,
        repo: nil,
        revision: "main",
        branch: "main"
      })

    step = hd(pipeline.steps)
    t_enqueue_us = System.monotonic_time(:microsecond)
    queued_job = WallyWest.Queue.enqueue(pipeline, trigger, step)

    assert_receive {:ws_frame, ^ws_pid,
                    %{
                      "type" => "job.available",
                      "runs_on" => ["ws-fast"]
                    }},
                   1_000

    WsClient.send_json(ws_pid, %{"type" => "claim", "slot_index" => 0})

    assert_receive {:ws_frame, ^ws_pid,
                    %{
                      "type" => "claim.bundle",
                      "slot_index" => 0,
                      "bundle" => bundle
                    }},
                   1_000

    claim_latency_ms = (System.monotonic_time(:microsecond) - t_enqueue_us) / 1_000.0
    assert claim_latency_ms < 50.0, "Expected WS push+claim < 50ms, got #{claim_latency_ms}ms"

    assert bundle["job_id"] == queued_job.id
    assert bundle["lease_epoch"] == 1
    lease_id = bundle["lease_id"]
    assert is_binary(lease_id) and lease_id != ""

    # Sub-50ms reactive in-flight cancellation push
    t_cancel_us = System.monotonic_time(:microsecond)
    assert {:ok, cancelled_job} = WallyWest.Queue.cancel(queued_job.id)
    assert cancelled_job.status == "cancelled"

    assert_receive {:ws_frame, ^ws_pid,
                    %{
                      "type" => "lease.cancel",
                      "lease_id" => ^lease_id
                    }},
                   1_000

    cancel_latency_ms = (System.monotonic_time(:microsecond) - t_cancel_us) / 1_000.0
    assert cancel_latency_ms < 50.0, "Expected WS lease.cancel < 50ms, got #{cancel_latency_ms}ms"
  end

  test "Issue #7 (2/3) — Credit-based log backpressure (> 64 KiB rejection, no_credits & normal burst log.ack)" do
    Application.put_env(:wally_west, :role, "controller")
    {ctrl_srv, ctrl_url} = start_bandit_controller!()
    on_exit(fn -> stop_bandit(ctrl_srv) end)

    reg =
      json_conn(:post, "/api/v1/runners", %{
        "name" => "ws-bp-runner",
        "tags" => ["ws-bp"],
        "slots" => 1
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    {:ok, ws_pid} = WsClient.start(url: ctrl_url, runner_token: reg["token"])
    on_exit(fn -> WsClient.close(ws_pid) end)
    assert_receive {:ws_connected, ^ws_pid, %{"log_credits" => 16}}, 2_000

    {:ok, pipeline} =
      WallyWest.create_pipeline(%{
        "name" => "ws-backpressure-suite",
        "steps" => [
          %{
            "key" => "log_burst",
            "name" => "Log Burst",
            "runs_on" => ["ws-bp"],
            "commands" => ["echo burst"],
            "needs" => []
          }
        ]
      })

    trigger =
      WallyWest.Queue.insert_trigger(pipeline.id, %{
        kind: "manual",
        provider: nil,
        every_seconds: nil,
        repo: nil,
        revision: "main",
        branch: "main"
      })

    job = WallyWest.Queue.enqueue(pipeline, trigger, hd(pipeline.steps))
    assert_receive {:ws_frame, ^ws_pid, %{"type" => "job.available"}}, 1_000

    WsClient.send_json(ws_pid, %{"type" => "claim", "slot_index" => 0})

    assert_receive {:ws_frame, ^ws_pid,
                    %{
                      "type" => "claim.bundle",
                      "bundle" => %{"lease_id" => lease_id, "lease_epoch" => lease_epoch}
                    }},
                   1_000

    # 1. Oversized chunk (> 65_536 bytes) triggers log.backpressure with credits_granted == 0
    oversized_chunk = String.duplicate("X", 70_000)

    WsClient.send_json(ws_pid, %{
      "type" => "log.chunk",
      "lease_id" => lease_id,
      "lease_epoch" => lease_epoch,
      "seq" => 1,
      "chunk" => oversized_chunk
    })

    assert_receive {:ws_frame, ^ws_pid,
                    %{
                      "type" => "log.backpressure",
                      "lease_id" => ^lease_id,
                      "seq" => 1,
                      "credits_granted" => 0,
                      "reason" => "chunk_too_large"
                    }},
                   2_000

    assert Process.alive?(Process.whereis(WallyWest.Queue))
    assert (WallyWest.Queue.get_job(job.id).log || "") == ""

    # 2. Deterministic credit exhaustion guard on RunnerSocket when credits == 0
    {:push, {:text, welcome_raw}, zero_credit_state} =
      WallyWest.RunnerSocket.init(%{
        runner_id: "unit_rnr_zero",
        tags: [],
        claim_fn: fn _, _ -> :empty end,
        credits: 0
      })

    assert Jason.decode!(welcome_raw)["log_credits"] == 16

    {:push, {:text, no_cred_raw}, _} =
      WallyWest.RunnerSocket.handle_in(
        {Jason.encode!(%{
           "type" => "log.chunk",
           "lease_id" => lease_id,
           "lease_epoch" => lease_epoch,
           "seq" => 99,
           "chunk" => "blocked-when-zero-credits\n"
         }), [opcode: :text]},
        zero_credit_state
      )

    assert %{
             "type" => "log.backpressure",
             "credits_granted" => 0,
             "reason" => "no_credits",
             "seq" => 99
           } = Jason.decode!(no_cred_raw)

    # 3. Normal burst of 20 chunks returns log.ack with credits_granted == 1
    for seq <- 2..21 do
      line = "chunk-seq-#{seq}-" <> String.duplicate("a", 1_024) <> "\n"

      WsClient.send_json(ws_pid, %{
        "type" => "log.chunk",
        "lease_id" => lease_id,
        "lease_epoch" => lease_epoch,
        "seq" => seq,
        "chunk" => line
      })
    end

    for seq <- 2..21 do
      assert_receive {:ws_frame, ^ws_pid,
                      %{
                        "type" => "log.ack",
                        "lease_id" => ^lease_id,
                        "seq" => ^seq,
                        "credits_granted" => 1
                      }},
                     2_000
    end

    persisted_log = WallyWest.Queue.get_job(job.id).log
    assert persisted_log =~ "chunk-seq-2-"
    assert persisted_log =~ "chunk-seq-21-"
    assert Process.alive?(Process.whereis(WallyWest.Queue))

    # Bounded agent-side log buffer coalescing under backpressure
    coalesced =
      WallyWest.Runner.Agent.coalesce_log_buffer(
        String.duplicate("H", 200),
        String.duplicate("T", 200),
        256
      )

    assert byte_size(coalesced) <= 256
    assert coalesced =~ "[runner log backpressure coalesced]"
  end

  test "Issue #7 (3/3) — End-to-end Runner.Agent over WebSocket + transparent HTTP fallback when WS drops" do
    Application.put_env(:wally_west, :role, "controller")
    {ctrl_srv, ctrl_url} = start_bandit_controller!()
    on_exit(fn -> stop_bandit(ctrl_srv) end)

    reg =
      json_conn(:post, "/api/v1/runners", %{
        "name" => "ws-e2e-agent",
        "tags" => ["ws-agent"],
        "slots" => 1
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    runner_id = get_in(reg, ["data", "id"])

    agent =
      start_runner_agent!(
        controller_url: ctrl_url,
        runner_token: reg["token"],
        tags: ["ws-agent"],
        hostname: "ws-agent-worker",
        slots: 1,
        poll_ms: 30,
        heartbeat_ms: 120,
        wait_ms: 40,
        ws_reconnect_base_ms: 5_000,
        ws_reconnect_max_ms: 5_000,
        ready_file: nil
      )

    on_exit(fn -> stop_runner_agent(agent) end)

    await_until!(3_000, fn ->
      WallyWest.Runner.Agent.status(agent).ws_connected == true and
        WallyWest.RunnerStream.connected?(runner_id) == true
    end)

    {:ok, ws_pipe} =
      WallyWest.create_pipeline(%{
        "name" => "ws-agent-live-exec",
        "steps" => [
          %{
            "key" => "run_ws",
            "name" => "Run Over WS",
            "runs_on" => ["ws-agent"],
            "commands" => ["echo WS_CHANNEL_EXEC_SUCCESS"],
            "needs" => []
          }
        ]
      })

    {:ok, trig_ws} = WallyWest.Dispatcher.trigger(ws_pipe.id, %{})

    ws_job =
      await_until!(5_000, fn ->
        case WallyWest.Queue.list_jobs_for_trigger(trig_ws.id) do
          [%{status: "succeeded"} = j] -> j
          _ -> nil
        end
      end)

    assert ws_job.log =~ "WS_CHANNEL_EXEC_SUCCESS"

    # Drop WebSocket and block reconnect to force transparent HTTP long-poll fallback
    ws_client_pid = :sys.get_state(agent).ws_pid
    assert is_pid(ws_client_pid)
    :sys.replace_state(agent, fn st -> %{st | ws_enabled: false} end)
    Process.exit(ws_client_pid, :kill)

    await_until!(2_000, fn ->
      WallyWest.Runner.Agent.status(agent).ws_connected == false
    end)

    {:ok, http_pipe} =
      WallyWest.create_pipeline(%{
        "name" => "ws-agent-http-fallback-exec",
        "steps" => [
          %{
            "key" => "run_http_fallback",
            "name" => "Run Over HTTP Fallback",
            "runs_on" => ["ws-agent"],
            "commands" => ["echo HTTP_FALLBACK_EXEC_SUCCESS"],
            "needs" => []
          }
        ]
      })

    {:ok, trig_http} = WallyWest.Dispatcher.trigger(http_pipe.id, %{})

    http_job =
      await_until!(5_000, fn ->
        case WallyWest.Queue.list_jobs_for_trigger(trig_http.id) do
          [%{status: "succeeded"} = j] -> j
          _ -> nil
        end
      end)

    assert http_job.log =~ "HTTP_FALLBACK_EXEC_SUCCESS"
    assert WallyWest.Runner.Agent.status(agent).ws_connected == false
  end

  # ============================================================================
  # 2. Issue #8 — Native OIDC Workload Identity & Dual-Algorithm JWKS
  # ============================================================================

  test "Issue #8 (1/2) — Public OIDC discovery, isolated RS256+EdDSA JWKS, opt-in ticket exchange, crypto verification & stdout redaction" do
    # Public discovery & JWKS without auth headers
    disc =
      conn(:get, "/.well-known/openid-configuration")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert disc["id_token_signing_alg_values_supported"] == ["RS256", "EdDSA"]
    assert String.ends_with?(disc["jwks_uri"], "/.well-known/jwks.json")
    assert String.ends_with?(disc["token_endpoint"], "/api/v1/oidc/token")

    jwks =
      conn(:get, "/.well-known/jwks.json")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert length(jwks["keys"]) == 2
    rs_jwk = Enum.find(jwks["keys"], &(&1["alg"] == "RS256"))
    ed_jwk = Enum.find(jwks["keys"], &(&1["alg"] == "EdDSA"))
    assert rs_jwk["kty"] == "RSA" and is_binary(rs_jwk["n"]) and is_binary(rs_jwk["e"])
    assert ed_jwk["kty"] == "OKP" and ed_jwk["crv"] == "Ed25519" and is_binary(ed_jwk["x"])

    # Keyring isolation from PluginSts
    oidc_kids = MapSet.new(jwks["keys"], & &1["kid"])
    sts_kids = MapSet.new(WallyWest.PluginSts.jwks()["keys"], & &1["kid"])
    assert MapSet.disjoint?(oidc_kids, sts_kids)

    # Live step execution with real HTTP OIDC token exchange
    {ctrl_srv, ctrl_url} = start_bandit_controller!()
    on_exit(fn -> stop_bandit(ctrl_srv) end)
    System.put_env("WALLY_OIDC_ISSUER_URL", ctrl_url)

    {:ok, pipeline} =
      WallyWest.create_pipeline(%{
        "name" => "oidc-workload-e2e",
        "steps" => [
          %{
            "key" => "default_no_oidc",
            "name" => "Default Step Without id_token",
            "commands" => [
              ~S(if [ -n "${WALLY_ID_TOKEN_REQUEST_TOKEN:-}" ]; then echo "UNEXPECTED_OIDC_TOKEN"; exit 1; fi),
              "echo DEFAULT_NONE_OK"
            ],
            "needs" => []
          },
          %{
            "key" => "cloud_exchange",
            "name" => "OIDC Exchange & Redaction Check",
            "needs" => ["default_no_oidc"],
            "id_token" => "write",
            "environment" => "production",
            "paths" => ["rs256.json", "eddsa.json"],
            "commands" => [
              ~S(echo "ATTEMPT_TOKEN_ECHO=${WALLY_ID_TOKEN_REQUEST_TOKEN}"),
              ~S(curl -fsS -H "Authorization: Bearer ${WALLY_ID_TOKEN_REQUEST_TOKEN}" "${WALLY_ID_TOKEN_REQUEST_URL}?audience=sts.amazonaws.com" -o rs256.json),
              ~S(curl -fsS -H "Authorization: Bearer ${WALLY_ID_TOKEN_REQUEST_TOKEN}" "${WALLY_ID_TOKEN_REQUEST_URL}?audience=vault.lab&alg=EdDSA" -o eddsa.json)
            ]
          }
        ]
      })

    sha = "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678"
    {:ok, trigger} = WallyWest.Dispatcher.trigger(pipeline.id, %{"revision" => sha})

    jobs_by_key = await_run_settled!(trigger.id, 10_000)
    no_oidc_job = Map.fetch!(jobs_by_key, "default_no_oidc")
    oidc_job = Map.fetch!(jobs_by_key, "cloud_exchange")

    assert no_oidc_job.status == "succeeded"
    assert no_oidc_job.log =~ "DEFAULT_NONE_OK"

    assert oidc_job.status == "succeeded"
    assert oidc_job.log =~ "ATTEMPT_TOKEN_ECHO="
    refute oidc_job.log =~ "wwoidc_t1."

    rs_resp =
      conn(:get, "/api/v1/jobs/#{oidc_job.id}/artifacts/rs256.json")
      |> Router.call(@opts)
      |> decode_json!(200)

    ed_resp =
      conn(:get, "/api/v1/jobs/#{oidc_job.id}/artifacts/eddsa.json")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert rs_resp["alg"] == "RS256"
    assert rs_resp["expires_in"] == 300
    assert ed_resp["alg"] == "EdDSA"
    assert ed_resp["expires_in"] == 300

    assert {:ok, rs_claims} =
             WallyWest.WorkloadOidc.verify_id_token(
               rs_resp["value"],
               "sts.amazonaws.com",
               issuer: ctrl_url
             )

    assert rs_claims["aud"] == "sts.amazonaws.com"
    assert rs_claims["iss"] == ctrl_url
    assert rs_claims["sub"] =~ ":ref:refs/heads/"
    assert rs_claims["sub"] =~ ":environment:production"
    assert is_binary(rs_claims["repository"]) and rs_claims["repository"] != ""
    assert rs_claims["ref"] == "refs/heads/#{sha}"
    assert rs_claims["sha"] == sha
    assert rs_claims["runner_id"] == "local"
    assert rs_claims["exp"] - rs_claims["iat"] == 300

    assert {:ok, ed_claims} =
             WallyWest.WorkloadOidc.verify_id_token(
               ed_resp["value"],
               "vault.lab",
               issuer: ctrl_url
             )

    assert ed_claims["aud"] == "vault.lab"
    assert ed_claims["sub"] == rs_claims["sub"]

    # Audience mismatch is deterministically rejected
    assert {:error, :invalid_audience} =
             WallyWest.WorkloadOidc.verify_id_token(
               rs_resp["value"],
               "sts.wrong-audience.example",
               issuer: ctrl_url
             )
  end

  test "Issue #8 (2/2) — Zero-Trust Fork PR 403 block, JWKS rotation (overlap & revoke_previous) & cosign-attest@1" do
    Application.put_env(:wally_west, :role, "controller")

    write_step = %{key: "sign", name: "Sign", id_token: "write", commands: ["echo ok"], needs: []}
    assert WallyWest.WorkloadOidc.step_enabled?(write_step, %{fork_mr: true}) == false

    assert WallyWest.WorkloadOidc.step_enabled?(write_step, %{
             env: %{"WALLY_FORK_PR" => "true"}
           }) == false

    {:ok, pipeline} =
      WallyWest.create_pipeline(%{
        "name" => "oidc-fork-and-rotation",
        "steps" => [
          %{
            "key" => "sign",
            "name" => "Sign",
            "runs_on" => ["oidc-remote"],
            "id_token" => "write",
            "commands" => ["echo ok"],
            "needs" => []
          }
        ]
      })

    {:ok, reg} =
      WallyWest.Runners.register_runner(%{
        "name" => "oidc-remote-runner",
        "tags" => ["oidc-remote"],
        "slots" => 2
      })

    runner_rec = WallyWest.Runners.get_runner_record(reg["data"]["id"])

    # 1. Fork trigger denies ticket minting AND denies HTTP /api/v1/oidc/token with 403
    fork_trigger =
      WallyWest.Queue.insert_trigger(pipeline.id, %{
        kind: "manual",
        provider: "github",
        every_seconds: nil,
        repo: "acme/repo",
        revision: "pr-branch",
        branch: "pr-branch",
        fork_mr: true,
        env: %{"WALLY_FORK_PR" => "true"}
      })

    _fork_queued = WallyWest.Queue.enqueue(pipeline, fork_trigger, hd(pipeline.steps))

    {:ok, fork_running, _p, stored_fork_trig, _s} =
      WallyWest.Queue.claim_for_runner(runner_rec, 0, 30_000)

    assert WallyWest.WorkloadOidc.mint_request_ticket(fork_running, stored_fork_trig, pipeline) ==
             :disabled

    # Mint a structurally valid HMAC ticket for that job_id (simulating pre-fork or forged attempt)
    {:ok, %{"WALLY_ID_TOKEN_REQUEST_TOKEN" => forged_fork_ticket}} =
      WallyWest.WorkloadOidc.mint_request_ticket(fork_running, %{fork_mr: false}, pipeline)

    fork_conn =
      conn(:get, "/api/v1/oidc/token?audience=sts.amazonaws.com")
      |> put_req_header("authorization", "Bearer " <> forged_fork_ticket)
      |> Router.call(@opts)

    fork_err = decode_json!(fork_conn, 403)
    assert fork_err["error"] == "FORK_OIDC_FORBIDDEN"

    # 2. Normal running job exchanges Gen-1 JWT, survives overlap rotation, and fails after revoke_previous: true
    normal_trigger =
      WallyWest.Queue.insert_trigger(pipeline.id, %{
        kind: "manual",
        provider: "github",
        every_seconds: nil,
        repo: "acme/repo",
        revision: "main",
        branch: "main"
      })

    _normal_queued = WallyWest.Queue.enqueue(pipeline, normal_trigger, hd(pipeline.steps))

    {:ok, normal_running, _p2, stored_norm_trig, _s2} =
      WallyWest.Queue.claim_for_runner(runner_rec, 1, 30_000)

    {:ok, %{"WALLY_ID_TOKEN_REQUEST_TOKEN" => norm_ticket}} =
      WallyWest.WorkloadOidc.mint_request_ticket(
        normal_running,
        stored_norm_trig,
        pipeline,
        "http://www.example.com"
      )

    tok_resp =
      conn(:get, "/api/v1/oidc/token?audience=sts.amazonaws.com")
      |> put_req_header("authorization", "Bearer " <> norm_ticket)
      |> Router.call(@opts)
      |> decode_json!(200)

    gen1_jwt = tok_resp["value"]

    assert {:ok, _} =
             WallyWest.WorkloadOidc.verify_id_token(
               gen1_jwt,
               "sts.amazonaws.com",
               issuer: "http://www.example.com"
             )

    # Rotate WITH overlap: previous generation remains in JWKS
    rot_overlap =
      json_conn(:post, "/api/v1/oidc/rotate", %{"overlap_seconds" => 3_600})
      |> Router.call(@opts)
      |> decode_json!(200)

    assert rot_overlap["revoked_previous"] == false
    assert rot_overlap["generations_count"] == 2
    assert rot_overlap["keys_count"] == 4

    jwks_overlap =
      conn(:get, "/.well-known/jwks.json")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert length(jwks_overlap["keys"]) == 4

    assert {:ok, _} =
             WallyWest.WorkloadOidc.verify_id_token(
               gen1_jwt,
               "sts.amazonaws.com",
               issuer: "http://www.example.com"
             )

    # Rotate WITH revoke_previous: true -> previous generation immediately evicted
    rot_revoke =
      json_conn(:post, "/api/v1/oidc/rotate", %{"revoke_previous" => true})
      |> Router.call(@opts)
      |> decode_json!(200)

    assert rot_revoke["revoked_previous"] == true
    assert rot_revoke["generations_count"] == 1
    assert rot_revoke["keys_count"] == 2

    assert {:error, :unknown_kid} =
             WallyWest.WorkloadOidc.verify_id_token(
               gen1_jwt,
               "sts.amazonaws.com",
               issuer: "http://www.example.com"
             )

    # 3. Built-in supply-chain Step Action cosign-attest@1
    cosign = WallyWest.Plugins.get_builtin("cosign-attest", 1)
    assert is_map(cosign)
    assert cosign.category == "supply-chain"

    digest =
      "ghcr.io/acme/payments@sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

    assert {:ok, %{"valid" => true}} =
             WallyWest.lint_pipeline(%{
               "name" => "cosign-attest-lint-check",
               "steps" => [
                 %{
                   "key" => "attest_oci",
                   "name" => "Attest OCI Digest",
                   "uses" => "cosign-attest@1",
                   "id_token" => "write",
                   "with" => %{
                     "image_digest" => digest,
                     "oidc_audience" => "sigstore",
                     "predicate_type" => "slsaprovenance"
                   }
                 }
               ]
             })
  end

  # ============================================================================
  # 3. Issue #9 — Matrix, Dynamic Child DAGs, Cross-Repo Workflows & Federation
  # ============================================================================

  test "Issue #9 (1/5) — strategy.matrix include/exclude, zero shell interpolation in Sandbox, downstream fan-in & >256 MATRIX_TOO_LARGE",
       %{tmp_root: tmp_root} do
    pwn_marker = Path.join(tmp_root, "shell-injection-must-not-exist")
    injection_literal = "$(touch #{pwn_marker}); echo INJECTED"

    {:ok, pipeline} =
      WallyWest.create_pipeline(%{
        "name" => "matrix-cartesian-e2e",
        "steps" => [
          %{
            "key" => "test_cell",
            "name" => "Matrix Cell",
            "strategy" => %{
              "matrix" => %{
                "os" => ["linux", "alpine"],
                "otp" => ["27", "28"]
              },
              "exclude" => [
                %{"os" => "alpine", "otp" => "27"}
              ],
              "include" => [
                %{"os" => "linux", "otp" => "27", "payload" => injection_literal}
              ]
            },
            "paths" => ["cell-report.txt"],
            "commands" => [
              ~S(printenv WALLY_MATRIX_OS > cell-report.txt),
              ~S(printenv WALLY_MATRIX_OTP >> cell-report.txt),
              ~S(printenv WALLY_MATRIX_PAYLOAD >> cell-report.txt || true)
            ],
            "needs" => []
          },
          %{
            "key" => "fan_in_gate",
            "name" => "Downstream Fan-In",
            "needs" => ["test_cell"],
            "commands" => ["echo ALL_CELLS_DONE"]
          }
        ]
      })

    {:ok, trigger} = WallyWest.Dispatcher.trigger(pipeline.id, %{})
    jobs_by_key = await_run_settled!(trigger.id, 10_000)

    # 2x2 - 1 excluded = 3 matrix cells + 1 fan-in step = 4 jobs
    assert map_size(jobs_by_key) == 4
    refute File.exists?(pwn_marker)

    stored_trigger = WallyWest.Queue.get_trigger(trigger.id)
    fan_in_step = Enum.find(stored_trigger.steps, &(&1.key == "fan_in_gate"))

    matrix_keys =
      stored_trigger.steps
      |> Enum.filter(&(Map.get(&1, :matrix_group) == "test_cell"))
      |> Enum.map(& &1.key)

    assert length(matrix_keys) == 3
    assert Enum.sort(fan_in_step.needs) == Enum.sort(matrix_keys)

    fan_in_job = Map.fetch!(jobs_by_key, "fan_in_gate")
    assert fan_in_job.status == "succeeded"
    assert fan_in_job.log =~ "ALL_CELLS_DONE"

    # Verify literal shell-injection payload was read cleanly via environment without shell evaluation
    linux_27_step =
      Enum.find(stored_trigger.steps, fn s ->
        Map.get(s, :matrix_group) == "test_cell" and
          get_in(s, [:matrix_values, "os"]) == "linux" and
          get_in(s, [:matrix_values, "otp"]) == "27"
      end)

    linux_27_job = Map.fetch!(jobs_by_key, linux_27_step.key)
    assert linux_27_job.status == "succeeded"

    report_conn =
      conn(:get, "/api/v1/jobs/#{linux_27_job.id}/artifacts/cell-report.txt")
      |> Router.call(@opts)

    assert report_conn.status == 200
    assert String.contains?(report_conn.resp_body, injection_literal)

    # Deterministic rejection above 256 cells (17 * 16 = 272 > 256)
    too_large_manifest = %{
      "name" => "matrix-overflow-272",
      "steps" => [
        %{
          "key" => "huge",
          "name" => "Huge Matrix",
          "strategy" => %{
            "matrix" => %{
              "a" => Enum.map(1..17, &"a#{&1}"),
              "b" => Enum.map(1..16, &"b#{&1}")
            }
          },
          "commands" => ["echo nope"]
        }
      ]
    }

    assert {:error, :matrix_too_large} = WallyWest.lint_pipeline(too_large_manifest)

    err_resp =
      json_conn(:post, "/api/v1/pipelines", too_large_manifest)
      |> Router.call(@opts)
      |> decode_json!(422)

    assert err_resp["error"] == "MATRIX_TOO_LARGE"
  end

  test "Issue #9 (2/5) — strategy.matrix fail_fast: true (MATRIX_FAIL_FAST) & max_parallel: 1 serialization",
       %{tmp_root: tmp_root} do
    # 1. fail_fast: true cancels sibling cells with MATRIX_FAIL_FAST
    {:ok, ff_pipe} =
      WallyWest.create_pipeline(%{
        "name" => "matrix-fail-fast-suite",
        "steps" => [
          %{
            "key" => "ff_group",
            "name" => "Fail Fast Matrix",
            "strategy" => %{
              "fail_fast" => true,
              "matrix" => %{
                "role" => ["boom", "sibling_a", "sibling_b"]
              }
            },
            "commands" => [
              ~S(if [ "$WALLY_MATRIX_ROLE" = "boom" ]; then exit 1; else sleep 8; fi)
            ]
          }
        ]
      })

    t0_ms = System.monotonic_time(:millisecond)
    {:ok, ff_trig} = WallyWest.Dispatcher.trigger(ff_pipe.id, %{})
    ff_jobs_by_key = await_run_settled!(ff_trig.id, 6_000)
    elapsed_ms = System.monotonic_time(:millisecond) - t0_ms

    assert elapsed_ms < 5_000

    ff_jobs = Map.values(ff_jobs_by_key)
    assert Enum.any?(ff_jobs, &(&1.status == "failed"))

    sibling_jobs = Enum.reject(ff_jobs, &(&1.status == "failed"))
    assert sibling_jobs != []

    Enum.each(sibling_jobs, fn sib ->
      assert sib.status == "cancelled"
      assert sib.error == "MATRIX_FAIL_FAST"
    end)

    # 2. max_parallel: 1 strictly serializes matrix cells
    serial_log = Path.join(tmp_root, "serial-order.log")

    {:ok, serial_pipe} =
      WallyWest.create_pipeline(%{
        "name" => "matrix-max-parallel-1",
        "env" => %{"SERIAL_LOG_FILE" => serial_log},
        "steps" => [
          %{
            "key" => "serial_cell",
            "name" => "Serial Cell",
            "strategy" => %{
              "max_parallel" => 1,
              "matrix" => %{
                "seq" => ["1", "2", "3"]
              }
            },
            "commands" => [
              ~S(printf "START_%s\n" "$WALLY_MATRIX_SEQ" >> "$SERIAL_LOG_FILE"),
              "sleep 0.12",
              ~S(printf "END_%s\n" "$WALLY_MATRIX_SEQ" >> "$SERIAL_LOG_FILE")
            ]
          }
        ]
      })

    {:ok, serial_trig} = WallyWest.Dispatcher.trigger(serial_pipe.id, %{})
    serial_jobs = await_run_settled!(serial_trig.id, 10_000)
    assert map_size(serial_jobs) == 3
    assert Enum.all?(Map.values(serial_jobs), &(&1.status == "succeeded"))

    events =
      serial_log
      |> File.read!()
      |> String.split("\n", trim: true)

    assert events == ["START_1", "END_1", "START_2", "END_2", "START_3", "END_3"]
  end

  test "Issue #9 (3/5) — Bounded Dynamic Child DAGs (.wally.child.json auto-attach, opt-in ignore, max_depth: 2 & fork PR block)" do
    # 1. allow_dynamic_steps: true -> writes .wally.child.json -> auto-attaches and runs child DAG
    {:ok, dyn_pipe} =
      WallyWest.create_pipeline(%{
        "name" => "dynamic-child-dag-ok",
        "steps" => [
          %{
            "key" => "discover",
            "name" => "Discover Packages",
            "allow_dynamic_steps" => true,
            "commands" => [
              ~S"""
              cat <<'EOF' > .wally.child.json
              {
                "steps": [
                  {
                    "key": "dyn_compile",
                    "name": "Dynamic Compile",
                    "commands": ["echo DYN_COMPILE_OK"]
                  },
                  {
                    "key": "dyn_verify",
                    "name": "Dynamic Verify",
                    "needs": ["dyn_compile"],
                    "commands": ["echo DYN_VERIFY_OK"]
                  }
                ]
              }
              EOF
              """
            ]
          }
        ]
      })

    {:ok, dyn_trig} = WallyWest.Dispatcher.trigger(dyn_pipe.id, %{})
    dyn_jobs = await_run_settled!(dyn_trig.id, 10_000)

    assert Map.keys(dyn_jobs) |> Enum.sort() == ["discover", "dyn_compile", "dyn_verify"]
    assert dyn_jobs["discover"].status == "succeeded"
    assert dyn_jobs["dyn_compile"].status == "succeeded"
    assert dyn_jobs["dyn_compile"].log =~ "DYN_COMPILE_OK"
    assert dyn_jobs["dyn_verify"].status == "succeeded"
    assert dyn_jobs["dyn_verify"].log =~ "DYN_VERIFY_OK"

    # 2. Step WITHOUT allow_dynamic_steps: true ignores .wally.child.json
    {:ok, ignored_pipe} =
      WallyWest.create_pipeline(%{
        "name" => "dynamic-child-ignored",
        "steps" => [
          %{
            "key" => "plain_step",
            "name" => "Plain Step",
            "commands" => [
              ~S(printf '{"steps":[{"key":"rogue","name":"Rogue","commands":["echo NOPE"]}]}' > .wally.child.json),
              "echo PLAIN_DONE"
            ]
          }
        ]
      })

    {:ok, ignored_trig} = WallyWest.Dispatcher.trigger(ignored_pipe.id, %{})
    ignored_jobs = await_run_settled!(ignored_trig.id, 5_000)
    assert Map.keys(ignored_jobs) == ["plain_step"]
    assert ignored_jobs["plain_step"].status == "succeeded"

    # 3. Exceeding max_depth: 2 (depth 0 -> depth 1 -> depth 2 -> attempts depth 3) fails with DYNAMIC_DAG_TOO_DEEP
    {:ok, deep_pipe} =
      WallyWest.create_pipeline(%{
        "name" => "dynamic-child-max-depth-guard",
        "steps" => [
          %{
            "key" => "d0",
            "name" => "Depth 0",
            "allow_dynamic_steps" => true,
            "commands" => [
              ~S"""
              cat <<'EOF' > .wally.child.json
              {
                "steps": [
                  {
                    "key": "d1",
                    "name": "Depth 1",
                    "allow_dynamic_steps": true,
                    "commands": [
                      "printf '%s' '{\"steps\":[{\"key\":\"d2\",\"name\":\"Depth 2\",\"allow_dynamic_steps\":true,\"commands\":[\"printf %s {\\\"steps\\\":[{\\\"key\\\":\\\"d3\\\",\\\"name\\\":\\\"Depth 3\\\",\\\"commands\\\":[\\\"echo nope\\\"]}]} > .wally.child.json\"]}]}' > .wally.child.json"
                    ]
                  }
                ]
              }
              EOF
              """
            ]
          }
        ]
      })

    {:ok, deep_trig} = WallyWest.Dispatcher.trigger(deep_pipe.id, %{})
    deep_jobs = await_run_settled!(deep_trig.id, 10_000)
    assert deep_jobs["d0"].status == "succeeded"
    assert deep_jobs["d1"].status == "succeeded"
    assert deep_jobs["d2"].status == "failed"
    assert deep_jobs["d2"].error == "DYNAMIC_DAG_TOO_DEEP"
    refute Map.has_key?(deep_jobs, "d3")

    # 4. Fork PR (fork_mr: true / WALLY_FORK_PR=true) deterministically fails dynamic steps
    {:ok, fork_trig} = WallyWest.Dispatcher.trigger(dyn_pipe.id, %{"fork_mr" => true})
    fork_jobs = await_run_settled!(fork_trig.id, 6_000)
    assert fork_jobs["discover"].status == "failed"
    assert fork_jobs["discover"].error == "FORK_DYNAMIC_STEPS_FORBIDDEN"
    refute Map.has_key?(fork_jobs, "dyn_compile")
  end

  test "Issue #9 (4/5) — Cross-Repo Reusable Workflows (immutable ref pinning & Zero-Trust secret isolation)" do
    # 1. Mutable refs rejected with :unpinned_reusable_workflow; 40-hex SHA and semver tag pass
    assert {:error, :unpinned_reusable_workflow} =
             WallyWest.ReusableWorkflow.parse_ref("github:org/repo/.wally.json@main")

    assert {:error, :unpinned_reusable_workflow} =
             WallyWest.ReusableWorkflow.parse_ref("gitlab:org/repo/ci.wally.json@develop")

    assert {:error, :unpinned_reusable_workflow} =
             WallyWest.ReusableWorkflow.parse_ref("github:org/repo/.wally.json")

    sha40 = "0123456789abcdef0123456789abcdef01234567"

    assert {:ok,
            %{
              provider: "github",
              repo: "org/repo",
              file_path: ".wally.json",
              ref: ^sha40
            }} = WallyWest.ReusableWorkflow.parse_ref("github:org/repo/.wally.json@#{sha40}")

    assert {:ok,
            %{
              provider: "github",
              repo: "org/repo",
              file_path: ".wally.json",
              ref: "v1.0.0"
            }} = WallyWest.ReusableWorkflow.parse_ref("github:org/repo/.wally.json@v1.0.0")

    # 2. Seed caller secrets in Vault
    json_conn(:post, "/api/v1/secrets", %{
      "name" => "ALLOWED_KEY",
      "value" => "allowed_secret_payload_999"
    })
    |> Router.call(@opts)
    |> decode_json!(200)

    json_conn(:post, "/api/v1/secrets", %{
      "name" => "CALLER_ONLY_SECRET",
      "value" => "caller_private_vault_777"
    })
    |> Router.call(@opts)
    |> decode_json!(200)

    remote_manifest =
      Jason.encode!(%{
        "name" => "shared-security-scan",
        "steps" => [
          %{
            "key" => "probe",
            "name" => "Probe Secrets & Inputs",
            "commands" => [
              ~S(if [ -n "${ALLOWED_KEY:-}" ]; then echo "ALLOWED_PRESENT=yes"; else echo "ALLOWED_PRESENT=no"; fi),
              ~S(if [ -n "${CALLER_ONLY_SECRET:-}" ]; then echo "CALLER_PRESENT=yes"; else echo "CALLER_PRESENT=no"; fi),
              ~S(echo "TARGET_INPUT=${WALLY_INPUT_TARGET:-missing}")
            ]
          }
        ]
      })

    fetcher = fn %{provider: "github", repo: "org/repo", file_path: ".wally.json", ref: "v1.0.0"} ->
      {:ok, remote_manifest}
    end

    # Case A: Default secrets policy (allowed_secrets == :none -> ZERO caller secrets leaked!)
    {:ok, parsed_default} =
      WallyWest.Contract.parse_pipeline(%{
        "name" => "caller-default-no-secrets",
        "steps" => [
          %{
            "key" => "shared",
            "name" => "Call Shared Workflow",
            "uses" => "github:org/repo/.wally.json@v1.0.0",
            "with" => %{"target" => "payments-service"}
          }
        ]
      })

    assert {:ok, [expanded_default]} =
             WallyWest.Templates.expand_steps(parsed_default.steps, fetcher: fetcher)

    assert expanded_default.key == "shared__probe"
    assert expanded_default.allowed_secrets == :none

    res_default = WallyWest.Sandbox.run(expanded_default)
    assert res_default.status == "succeeded"
    assert res_default.log =~ "ALLOWED_PRESENT=no"
    assert res_default.log =~ "CALLER_PRESENT=no"
    assert res_default.log =~ "TARGET_INPUT=payments-service"

    # Case B: Explicit allowlist secrets: ["ALLOWED_KEY"] -> injects ONLY ALLOWED_KEY!
    {:ok, parsed_allow} =
      WallyWest.Contract.parse_pipeline(%{
        "name" => "caller-allowlisted-secret",
        "steps" => [
          %{
            "key" => "shared_allow",
            "name" => "Call Shared Workflow With Allowlist",
            "uses" => "github:org/repo/.wally.json@v1.0.0",
            "secrets" => ["ALLOWED_KEY"],
            "with" => %{"target" => "ledger-core"}
          }
        ]
      })

    assert {:ok, [expanded_allow]} =
             WallyWest.Templates.expand_steps(parsed_allow.steps, fetcher: fetcher)

    assert expanded_allow.allowed_secrets == ["ALLOWED_KEY"]

    res_allow = WallyWest.Sandbox.run(expanded_allow)
    assert res_allow.status == "succeeded"
    assert res_allow.log =~ "ALLOWED_PRESENT=yes"
    assert res_allow.log =~ "CALLER_PRESENT=no"
    assert res_allow.log =~ "TARGET_INPUT=ledger-core"
  end

  test "Issue #9 (5/5) — Read-Only Marketplace Federation (register_remote_catalog, GET ?source=org_catalog & DELETE)" do
    remote_catalog_json =
      Jason.encode!(%{
        "blueprints" => [
          %{
            "slug" => "acme-golden-elixir-service",
            "version" => "1.1.0",
            "category" => "org-golden",
            "title" => "Acme Golden Elixir CI",
            "summary" => "Curated org-wide Elixir OTP pipeline",
            "tags" => ["elixir", "otp", "golden"],
            "required_secrets" => [],
            "pipeline" => %{
              "name" => "acme-golden-elixir",
              "steps" => [
                %{
                  "key" => "compile_test",
                  "name" => "Compile & Test",
                  "commands" => ["echo GOLDEN_OK"]
                }
              ]
            }
          }
        ]
      })

    fetcher = fn %{
                   provider: "github",
                   repo: "acme/platform-blueprints",
                   file_path: "wally-marketplace.json",
                   ref: "v1.0.0"
                 } ->
      {:ok, remote_catalog_json}
    end

    assert {:ok, catalog} =
             WallyWest.Marketplace.register_remote_catalog(
               %{
                 "id" => "acme-platform",
                 "name" => "Acme Platform Catalog",
                 "provider" => "github",
                 "repo" => "acme/platform-blueprints",
                 "file_path" => "wally-marketplace.json",
                 "ref" => "v1.0.0"
               },
               fetcher: fetcher
             )

    assert catalog["id"] == "acme-platform"
    assert catalog["blueprints_count"] == 1

    # GET /api/v1/marketplace?source=org_catalog returns only federated blueprints
    org_list =
      conn(:get, "/api/v1/marketplace?source=org_catalog")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert [%{"slug" => "acme-golden-elixir-service", "source" => "org_catalog"} = bp] =
             org_list["data"]

    assert bp["catalog_id"] == "acme-platform"

    # GET /api/v1/marketplace/catalogs lists the registered catalog
    cats_resp =
      conn(:get, "/api/v1/marketplace/catalogs")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert [%{"id" => "acme-platform"}] = cats_resp["data"]

    # Federated blueprint can be instantiated cleanly
    inst_resp =
      json_conn(:post, "/api/v1/marketplace/acme-golden-elixir-service/instantiate", %{
        "name" => "instantiated-acme-golden"
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    assert inst_resp["name"] == "instantiated-acme-golden"

    # DELETE /api/v1/marketplace/catalogs/:id removes the catalog cleanly
    del_resp =
      conn(:delete, "/api/v1/marketplace/catalogs/acme-platform")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert del_resp == %{"deleted" => true, "id" => "acme-platform"}

    empty_org =
      conn(:get, "/api/v1/marketplace?source=org_catalog")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert empty_org["data"] == []
  end

  if System.get_env("WALLY_TEST_POSTGRES_URL") not in [nil, ""] do
    test "PostgreSQL 16.16 Wave 2 HA — OIDC AES-256-GCM keyring rotation, federated catalogs & dynamic child DAGs in Postgres" do
      pg_url = String.trim(System.fetch_env!("WALLY_TEST_POSTGRES_URL"))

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

      # 1. OIDC Workload Identity keyring persists sealed in wally_system_kv & rotates cleanly
      WallyWest.WorkloadOidc.reset_for_test!()
      assert length(WallyWest.WorkloadOidc.jwks()["keys"]) == 2
      assert {:ok, rot} = WallyWest.WorkloadOidc.rotate!(overlap_seconds: 1_800)
      assert rot.keys_count == 4
      :ok = WallyWest.WorkloadOidc.reload_from_storage()
      assert length(WallyWest.WorkloadOidc.jwks()["keys"]) == 4

      # 2. Marketplace federated catalog persists in wally_system_kv
      cat_payload =
        Jason.encode!(%{
          "blueprints" => [
            %{
              "slug" => "pg16-federated-bp",
              "title" => "PG16 Federated Blueprint",
              "pipeline" => %{
                "name" => "pg16-fed-pipe",
                "steps" => [%{"key" => "s1", "name" => "S1", "commands" => ["echo pg16"]}]
              }
            }
          ]
        })

      assert {:ok, _} =
               WallyWest.Marketplace.register_remote_catalog(
                 %{
                   "id" => "pg16-org-cat",
                   "name" => "PG16 Org Catalog",
                   "provider" => "github",
                   "repo" => "acme/pg16-cat",
                   "ref" => "v1.0.0"
                 },
                 fetcher: fn _ -> {:ok, cat_payload} end
               )

      :ok = WallyWest.Marketplace.reload_from_storage()

      assert [%{"slug" => "pg16-federated-bp"}] =
               WallyWest.Marketplace.list(source: "org_catalog")

      # 3. Dynamic child DAG execution persists via pg_append_trigger_steps on PostgreSQL 16
      {:ok, dyn_pipe} =
        WallyWest.create_pipeline(%{
          "name" => "pg16-dynamic-dag",
          "steps" => [
            %{
              "key" => "root_gen",
              "name" => "Root Generator",
              "allow_dynamic_steps" => true,
              "commands" => [
                ~S(printf '{"steps":[{"key":"pg_child","name":"PG Child","commands":["echo PG16_CHILD_OK"]}]}' > .wally.child.json)
              ]
            }
          ]
        })

      {:ok, dyn_trig} = WallyWest.Dispatcher.trigger(dyn_pipe.id, %{})
      pg_jobs = await_run_settled!(dyn_trig.id, 10_000)
      assert pg_jobs["root_gen"].status == "succeeded"
      assert pg_jobs["pg_child"].status == "succeeded"
      full_pg_child = WallyWest.get_job(pg_jobs["pg_child"].id)
      assert full_pg_child.log =~ "PG16_CHILD_OK"
    end
  end

  # ============================================================================
  # Test Helpers
  # ============================================================================

  defp await_run_settled!(trigger_id, timeout_ms) do
    await_until!(timeout_ms, fn ->
      trigger = WallyWest.Queue.get_trigger(trigger_id)
      pipeline = trigger && WallyWest.Queue.get_pipeline(trigger.pipeline_id)
      jobs = WallyWest.Queue.list_jobs_for_trigger(trigger_id)
      steps = WallyWest.Run.graph_steps(trigger, pipeline, jobs)
      status = WallyWest.Run.derive(%{steps: steps}, jobs)

      if jobs != [] and status in ["succeeded", "failed", "cancelled"] and
           not Enum.any?(jobs, &(&1.status in ["queued", "running", "waiting_approval"])) do
        Map.new(jobs, &{&1.step_key, &1})
      else
        nil
      end
    end)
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

  defp stop_bandit(srv) when is_pid(srv) do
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

  defp await_until!(timeout_ms, fun) when is_integer(timeout_ms) and is_function(fun, 0) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_await_until!(deadline, fun)
  end

  defp do_await_until!(deadline, fun) do
    case fun.() do
      val when val in [false, nil] ->
        if System.monotonic_time(:millisecond) >= deadline do
          flunk("Timeout waiting for condition in V110WsOidcMatrixTest")
        else
          Process.sleep(20)
          do_await_until!(deadline, fun)
        end

      truthy ->
        truthy
    end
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

  defp json_conn(method, path, body) do
    conn(method, path, Jason.encode!(body))
    |> put_req_header("content-type", "application/json")
  end

  defp decode_json!(conn, expected_status) do
    assert conn.status == expected_status,
           "Expected HTTP #{expected_status}, got #{conn.status}: #{conn.resp_body}"

    Jason.decode!(conn.resp_body)
  end
end
