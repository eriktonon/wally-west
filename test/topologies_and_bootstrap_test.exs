defmodule WallyWest.TopologiesAndBootstrapTest do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias WallyWest.Router

  @opts Router.init([])

  @tracked_sys_envs [
    "WALLY_ROLE",
    "WALLY_MASTER_KEY",
    "WALLY_ADMIN_TOKEN",
    "WALLY_RUNNER_BOOTSTRAP_TOKEN",
    "WALLY_RUNNER_NAME",
    "WALLY_RUNNER_TAGS",
    "WALLY_SALUS_ISSUER_URL",
    "WALLY_SALUS_REQUIRED"
  ]

  setup do
    wait_idle_local_jobs()

    saved_sys = Map.new(@tracked_sys_envs, fn k -> {k, System.get_env(k)} end)
    Enum.each(@tracked_sys_envs, &System.delete_env/1)
    System.put_env("WALLY_MASTER_KEY", "test-master-key-topologies-v040-32bytes!!")

    saved_role = Application.fetch_env(:wally_west, :role)
    saved_boot = Application.fetch_env(:wally_west, :runner_bootstrap_token)
    saved_prune = Application.fetch_env(:wally_west, :ephemeral_prune_ms)
    saved_runner_ttl = Application.fetch_env(:wally_west, :runner_ttl_ms)
    saved_lease_ttl = Application.fetch_env(:wally_west, :lease_ttl_ms)

    Application.delete_env(:wally_west, :role)
    Application.delete_env(:wally_west, :runner_bootstrap_token)
    Application.delete_env(:wally_west, :ephemeral_prune_ms)

    WallyWest.Queue.reset()
    WallyWest.Integrations.reset()
    WallyWest.Runners.reset()
    WallyWest.Audit.reset()
    WallyWest.Capacity.reset()
    WallyWest.Auth.Provider.reset_all_caches()

    on_exit(fn ->
      wait_idle_local_jobs()

      Enum.each(saved_sys, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      restore_app_env(:role, saved_role)
      restore_app_env(:runner_bootstrap_token, saved_boot)
      restore_app_env(:ephemeral_prune_ms, saved_prune)
      restore_app_env(:runner_ttl_ms, saved_runner_ttl)
      restore_app_env(:lease_ttl_ms, saved_lease_ttl)

      WallyWest.Queue.reset()
      WallyWest.Integrations.reset()
      WallyWest.Runners.reset()
      WallyWest.Audit.reset()
      WallyWest.Capacity.reset()
      WallyWest.Auth.Provider.reset_all_caches()
    end)

    :ok
  end

  test "1. Topologias OneAll + Sem o Salus (LAN Aberta, LocalBearer WALLY_ADMIN_TOKEN e unplugging explícito via Cofre)" do
    # 1a. Modo OneAll + Sem o Salus (LAN aberta RFC1918/loopback)
    auth_status = conn(:get, "/api/v1/auth/status") |> Router.call(@opts) |> decode_json!(200)
    assert auth_status["iam_provider"] == "none"
    assert auth_status["iam_source"] == "none"
    assert auth_status["salus_configured"] == false

    health = conn(:get, "/health") |> Router.call(@opts) |> decode_json!(200)
    assert health["role"] == "all"
    assert health["runners_online"] == 1

    runners = conn(:get, "/api/v1/runners") |> Router.call(@opts) |> decode_json!(200)
    assert [%{"id" => "local", "kind" => "embedded", "ephemeral" => false}] = runners["data"]

    pipe =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "oneall-local-dag",
        "steps" => [
          %{
            "key" => "gen-art",
            "name" => "Gera Artefato",
            "commands" => ["printf 'oneall-ok' > hello.txt"],
            "paths" => ["hello.txt"],
            "needs" => []
          },
          %{
            "key" => "check-art",
            "name" => "Valida Artefato",
            "commands" => [
              "test \"$(cat \"$WALLY_ARTIFACTS/gen-art/hello.txt\")\" = 'oneall-ok'"
            ],
            "needs" => ["gen-art"]
          }
        ]
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    trig =
      json_conn(:post, "/api/v1/pipelines/#{pipe["id"]}/triggers", %{
        "kind" => "manual",
        "revision" => "main"
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    run =
      await_until!(5_000, fn ->
        r = conn(:get, "/api/v1/runs/#{trig["id"]}") |> Router.call(@opts) |> decode_json!(200)
        if r["status"] in ["succeeded", "failed", "cancelled"], do: r, else: false
      end)

    assert run["status"] == "succeeded"
    assert Enum.all?(run["steps"], &(&1["runner_id"] == "local"))

    # 1b. Sem o Salus com WALLY_ADMIN_TOKEN (LocalBearer estrito)
    admin_tok = "local-bearer-admin-token-32bytes-strong"
    System.put_env("WALLY_ADMIN_TOKEN", admin_tok)

    unauth = conn(:get, "/api/v1/pipelines") |> Router.call(@opts)
    assert unauth.status == 401

    authed =
      conn(:get, "/api/v1/pipelines")
      |> put_req_header("authorization", "Bearer " <> admin_tok)
      |> Router.call(@opts)
      |> decode_json!(200)

    assert length(authed["data"]) == 1

    # 1c. Unplugging explícito via Cofre (override UI provider="none" sobrepõe ENV WALLY_SALUS_ISSUER_URL residual)
    System.put_env("WALLY_SALUS_ISSUER_URL", "http://127.0.0.1:59999/t/residual")
    WallyWest.Auth.Provider.reset_all_caches()

    env_status = conn(:get, "/api/v1/auth/status") |> Router.call(@opts) |> decode_json!(200)
    assert env_status["iam_provider"] == "salus"
    assert env_status["iam_source"] == "env"

    unplugged =
      json_conn(:put, "/api/v1/integrations/iam", %{
        "provider" => "none",
        "enabled" => false
      })
      |> put_req_header("authorization", "Bearer " <> admin_tok)
      |> Router.call(@opts)
      |> decode_json!(200)

    assert unplugged["provider"] == "none"
    assert unplugged["source"] == "ui"

    after_unplug = conn(:get, "/api/v1/auth/status") |> Router.call(@opts) |> decode_json!(200)
    assert after_unplug["iam_provider"] == "none"
    assert after_unplug["iam_source"] == "ui"
  end

  test "2. Segurança Isolada de WALLY_RUNNER_BOOTSTRAP_TOKEN (403 disabled, 401 unauthorized e bloqueio total em rotas admin)" do
    # OpenAPI documenta /api/v1/runners/enroll, /api/v1/runners/deregister e Runner.ephemeral
    spec = WallyWest.openapi_spec()
    assert Map.has_key?(spec["paths"], "/api/v1/runners/enroll")
    assert Map.has_key?(spec["paths"], "/api/v1/runners/deregister")
    assert Map.has_key?(spec["components"]["schemas"]["Runner"]["properties"], "ephemeral")

    # 2a. Sem WALLY_RUNNER_BOOTSTRAP_TOKEN -> 403 RUNNER_BOOTSTRAP_DISABLED
    disabled_resp =
      json_conn(:post, "/api/v1/runners/enroll", %{"name" => "k8s-pod-1"})
      |> put_req_header("authorization", "Bearer any-token-at-all-32bytes")
      |> Router.call(@opts)

    assert decode_json!(disabled_resp, 403)["error"] == "RUNNER_BOOTSTRAP_DISABLED"

    # 2b. Com WALLY_RUNNER_BOOTSTRAP_TOKEN configurado
    boot_tok = "k8s-bootstrap-secret-token-32-bytes-ok!"
    System.put_env("WALLY_RUNNER_BOOTSTRAP_TOKEN", boot_tok)

    wrong_resp =
      json_conn(:post, "/api/v1/runners/enroll", %{"name" => "k8s-pod-1"})
      |> put_req_header("authorization", "Bearer wrong-bootstrap-token-value-0000")
      |> Router.call(@opts)

    assert decode_json!(wrong_resp, 401)["error"] == "RUNNER_BOOTSTRAP_UNAUTHORIZED"

    # Um token wally_rnr_* existente também é recusado em /enroll (401)
    static_reg =
      json_conn(:post, "/api/v1/runners", %{"name" => "static-rnr", "tags" => ["linux"]})
      |> Router.call(@opts)
      |> decode_json!(201)

    rnr_on_enroll =
      json_conn(:post, "/api/v1/runners/enroll", %{"name" => "clone-attempt"})
      |> put_req_header("authorization", "Bearer " <> static_reg["token"])
      |> Router.call(@opts)

    assert decode_json!(rnr_on_enroll, 401)["error"] == "RUNNER_BOOTSTRAP_UNAUTHORIZED"

    # 2c. Bootstrap token JAMAIS autentica rotas administrativas (mesmo se operador errar e repetir em WALLY_ADMIN_TOKEN!)
    for {method, path} <- [
          {:get, "/api/v1/pipelines"},
          {:get, "/api/v1/secrets"},
          {:post, "/api/v1/runners"},
          {:get, "/api/v1/integrations"},
          {:get, "/api/v1/system/ui"}
        ] do
      denied =
        conn(method, path)
        |> put_req_header("authorization", "Bearer " <> boot_tok)
        |> Router.call(@opts)

      assert denied.status == 401,
             "Esperava 401 com bootstrap token em #{method} #{path}, recebeu #{denied.status}"
    end

    System.put_env("WALLY_ADMIN_TOKEN", boot_tok)

    denied_same_tok =
      conn(:get, "/api/v1/secrets")
      |> put_req_header("authorization", "Bearer " <> boot_tok)
      |> Router.call(@opts)

    assert denied_same_tok.status == 401
    System.delete_env("WALLY_ADMIN_TOKEN")

    # 2d. Enroll válido nasce online e ephemeral=true, emitindo wally_rnr_* único
    enrolled =
      json_conn(:post, "/api/v1/runners/enroll", %{
        "hostname" => "wally-runner-7f9b8c-x2k9p",
        "tags" => ["k8s", "pool"],
        "slots" => 3
      })
      |> put_req_header("authorization", "Bearer " <> boot_tok)
      |> Router.call(@opts)
      |> decode_json!(201)

    assert String.starts_with?(enrolled["token"], "wally_rnr_")
    assert enrolled["data"]["name"] == "wally-runner-7f9b8c-x2k9p"
    assert enrolled["data"]["ephemeral"] == true
    assert enrolled["data"]["status"] == "online"
    assert enrolled["data"]["tags"] == ["k8s", "pool"]
    assert enrolled["data"]["slots"] == 3

    audit = conn(:get, "/api/v1/audit?resource=runner") |> Router.call(@opts) |> decode_json!(200)
    assert Enum.any?(audit["data"], &(&1["action"] == "runner.enroll"))
  end

  test "3. Topologia Larga Escala (WALLY_ROLE=controller + node-a dedicado + node-b dedicado + pool 2 réplicas auto-enrolled + drenagem/deregister/poda/failover)" do
    Application.put_env(:wally_west, :role, "controller")
    boot_tok = "scale-cluster-bootstrap-token-32bytes!!"
    System.put_env("WALLY_RUNNER_BOOTSTRAP_TOKEN", boot_tok)

    {srv, base_url} = start_bandit_controller!()
    on_exit(fn -> stop_bandit_controller(srv) end)

    # Controlador puro não possui runner "local"
    init_runners = conn(:get, "/api/v1/runners") |> Router.call(@opts) |> decode_json!(200)
    assert init_runners["data"] == []

    # Registra 2 nodes dedicados estáticos (ephemeral: false)
    reg_node_a =
      json_conn(:post, "/api/v1/runners", %{
        "name" => "worker-node-a",
        "tags" => ["linux", "dedicated", "node-a"],
        "slots" => 2
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    reg_node_b =
      json_conn(:post, "/api/v1/runners", %{
        "name" => "worker-node-b",
        "tags" => ["linux", "dedicated", "node-b"],
        "slots" => 2
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    assert reg_node_a["data"]["ephemeral"] == false
    assert reg_node_b["data"]["ephemeral"] == false

    # Sobe os 4 agentes reais: 2 dedicados com token fixo + 2 réplicas de pool via bootstrap_token (sem runner_token prévio!)
    agent_a =
      start_runner_agent!(
        controller_url: base_url,
        runner_token: reg_node_a["token"],
        hostname: "worker-node-a",
        slots: 2,
        poll_ms: 25,
        heartbeat_ms: 120,
        wait_ms: 50,
        ready_file: nil
      )

    agent_b =
      start_runner_agent!(
        controller_url: base_url,
        runner_token: reg_node_b["token"],
        hostname: "worker-node-b",
        slots: 2,
        poll_ms: 25,
        heartbeat_ms: 120,
        wait_ms: 50,
        ready_file: nil
      )

    agent_pool_1 =
      start_runner_agent!(
        controller_url: base_url,
        bootstrap_token: boot_tok,
        hostname: "worker-pool-1",
        tags: ["linux", "pool"],
        ephemeral: true,
        slots: 2,
        poll_ms: 25,
        heartbeat_ms: 40,
        wait_ms: 50,
        ready_file: nil
      )

    agent_pool_2 =
      start_runner_agent!(
        controller_url: base_url,
        bootstrap_token: boot_tok,
        hostname: "worker-pool-2",
        tags: ["linux", "pool"],
        ephemeral: true,
        slots: 2,
        poll_ms: 25,
        heartbeat_ms: 40,
        wait_ms: 50,
        ready_file: nil
      )

    on_exit(fn ->
      stop_runner_agent(agent_a)
      stop_runner_agent(agent_b)
      stop_runner_agent(agent_pool_1)
      stop_runner_agent(agent_pool_2)
    end)

    # Aguarda os 4 workers ficarem online na frota
    await_until!(4_000, fn ->
      online_names =
        WallyWest.list_runners()
        |> Enum.filter(&(&1["status"] == "online"))
        |> MapSet.new(& &1["name"])

      MapSet.subset?(
        MapSet.new(["worker-node-a", "worker-node-b", "worker-pool-1", "worker-pool-2"]),
        online_names
      )
    end)

    fleet_health = conn(:get, "/health") |> Router.call(@opts) |> decode_json!(200)
    assert fleet_health["role"] == "controller"
    assert fleet_health["runners_online"] == 4
    assert fleet_health["fleet_slots"] == 8

    # Executa DAG diamante de 4 jobs com delegação estrita de nodes e fan-out/fan-in de artefatos
    dag =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "diamond-node-delegation-dag",
        "steps" => [
          %{
            "key" => "stage-a",
            "name" => "Stage A Dedicated Node-A",
            "runs_on" => ["dedicated", "node-a"],
            "commands" => [
              "printf 'origin=node-a' > manifest.txt"
            ],
            "paths" => ["manifest.txt"],
            "needs" => []
          },
          %{
            "key" => "fanout-1",
            "name" => "Fanout Shard 1 on Pool",
            "runs_on" => ["pool"],
            "commands" => [
              "grep -q 'origin=node-a' \"$WALLY_ARTIFACTS/stage-a/manifest.txt\"",
              "printf 'shard=1' > shard1.txt"
            ],
            "paths" => ["shard1.txt"],
            "needs" => ["stage-a"]
          },
          %{
            "key" => "fanout-2",
            "name" => "Fanout Shard 2 on Pool",
            "runs_on" => ["pool"],
            "commands" => [
              "grep -q 'origin=node-a' \"$WALLY_ARTIFACTS/stage-a/manifest.txt\"",
              "printf 'shard=2' > shard2.txt"
            ],
            "paths" => ["shard2.txt"],
            "needs" => ["stage-a"]
          },
          %{
            "key" => "stage-b",
            "name" => "Stage B Dedicated Node-B",
            "runs_on" => ["dedicated", "node-b"],
            "commands" => [
              "grep -q 'origin=node-a' \"$WALLY_ARTIFACTS/stage-a/manifest.txt\"",
              "grep -q 'shard=1' \"$WALLY_ARTIFACTS/fanout-1/shard1.txt\"",
              "grep -q 'shard=2' \"$WALLY_ARTIFACTS/fanout-2/shard2.txt\"",
              "printf 'diamond-complete:node-a->pool->node-b' > final-bundle.txt"
            ],
            "paths" => ["final-bundle.txt"],
            "needs" => ["fanout-1", "fanout-2"]
          }
        ]
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    trig =
      json_conn(:post, "/api/v1/pipelines/#{dag["id"]}/triggers", %{
        "kind" => "manual",
        "revision" => "main"
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    run =
      await_until!(10_000, fn ->
        r = conn(:get, "/api/v1/runs/#{trig["id"]}") |> Router.call(@opts) |> decode_json!(200)
        if r["status"] in ["succeeded", "failed", "cancelled"], do: r, else: false
      end)

    assert run["status"] == "succeeded",
           "Esperava DAG diamante succeeded, recebeu: #{inspect(run)}"

    by_step = Map.new(run["steps"], &{&1["key"], &1})
    assert by_step["stage-a"]["runner_name"] == "worker-node-a"
    assert by_step["fanout-1"]["runner_name"] in ["worker-pool-1", "worker-pool-2"]
    assert by_step["fanout-2"]["runner_name"] in ["worker-pool-1", "worker-pool-2"]
    assert by_step["stage-b"]["runner_name"] == "worker-node-b"

    # Valida SHA-256 do artefato final consolidado em worker-node-b
    final_dl =
      conn(:get, "/api/v1/jobs/#{by_step["stage-b"]["job_id"]}/artifacts/final-bundle.txt")
      |> Router.call(@opts)

    assert final_dl.status == 200
    assert final_dl.resp_body == "diamond-complete:node-a->pool->node-b"

    expected_sha =
      :crypto.hash(:sha256, "diamond-complete:node-a->pool->node-b")
      |> Base.encode16(case: :lower)

    assert get_resp_header(final_dl, "x-wally-sha256") == [expected_sha]

    # --- Graceful Deregister (SIGTERM / scale-down do Pod worker-pool-1) ---
    pool1_entry = Enum.find(WallyWest.list_runners(), &(&1["name"] == "worker-pool-1"))
    assert pool1_entry["ephemeral"] == true

    json_conn(:patch, "/api/v1/runners/#{pool1_entry["id"]}", %{"state" => "draining"})
    |> Router.call(@opts)
    |> decode_json!(200)

    stop_runner_agent(agent_pool_1)

    await_until!(2_000, fn ->
      WallyWest.get_runner(pool1_entry["id"]) == nil
    end)

    audit = conn(:get, "/api/v1/audit?resource=runner") |> Router.call(@opts) |> decode_json!(200)
    assert Enum.any?(audit["data"], &(&1["action"] == "runner.deregister"))

    # --- Poda automática de Pods efêmeros mortos (SIGKILL) preservando runners estáticos e efêmeros ativos ---
    Application.put_env(:wally_west, :ephemeral_prune_ms, 250)

    dead_pod =
      json_conn(:post, "/api/v1/runners/enroll", %{
        "hostname" => "crashed-k8s-pod-99",
        "tags" => ["pool"],
        "ephemeral" => true
      })
      |> put_req_header("authorization", "Bearer " <> boot_tok)
      |> Router.call(@opts)
      |> decode_json!(201)

    Process.sleep(280)
    pruned_ids = WallyWest.Runners.prune_expired_ephemeral()
    Application.put_env(:wally_west, :ephemeral_prune_ms, 300_000)

    assert dead_pod["data"]["id"] in pruned_ids
    assert WallyWest.get_runner(dead_pod["data"]["id"]) == nil

    # Runners dedicados estáticos (ephemeral: false) e pods efêmeros saudáveis (worker-pool-2) permanecem intactos!
    assert WallyWest.get_runner(reg_node_a["data"]["id"]) != nil
    assert WallyWest.get_runner(reg_node_b["data"]["id"]) != nil
    pool2_entry = Enum.find(WallyWest.list_runners(), &(&1["name"] == "worker-pool-2"))
    assert pool2_entry != nil

    # --- Failover automático RUNNER_LEASE_EXPIRED + retry para outro runner saudável ---
    # Pausa temporariamente worker-pool-2 para que dying-pool-pod pegue a tentativa 1
    json_conn(:patch, "/api/v1/runners/#{pool2_entry["id"]}", %{"state" => "draining"})
    |> Router.call(@opts)
    |> decode_json!(200)

    Application.put_env(:wally_west, :lease_ttl_ms, 80)

    crashed_rnr =
      json_conn(:post, "/api/v1/runners/enroll", %{
        "hostname" => "dying-pool-pod",
        "tags" => ["pool"],
        "slots" => 1
      })
      |> put_req_header("authorization", "Bearer " <> boot_tok)
      |> Router.call(@opts)
      |> decode_json!(201)

    failover_pipe =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "failover-retry-pipe",
        "steps" => [
          %{
            "key" => "resilient-step",
            "name" => "Resilient Step",
            "runs_on" => ["pool"],
            "retry" => %{"max" => 1, "on" => ["timeout"]},
            "commands" => ["echo recovered-on-healthy-pod"],
            "needs" => []
          }
        ]
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    failover_trig =
      json_conn(:post, "/api/v1/pipelines/#{failover_pipe["id"]}/triggers", %{
        "kind" => "manual",
        "revision" => "main"
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    # dying-pool-pod faz claim da tentativa 1 e morre sem enviar finish/heartbeat
    attempt1_bundle =
      json_conn(:post, "/api/v1/runners/claim", %{"wait_ms" => 0})
      |> put_req_header("authorization", "Bearer " <> crashed_rnr["token"])
      |> Router.call(@opts)
      |> decode_json!(200)

    assert attempt1_bundle["lease_epoch"] == 1

    # Reativa worker-pool-2 saudável e aguarda expirar o lease da tentativa 1
    Application.put_env(:wally_west, :lease_ttl_ms, 30_000)

    json_conn(:patch, "/api/v1/runners/#{pool2_entry["id"]}", %{"state" => "active"})
    |> Router.call(@opts)
    |> decode_json!(200)

    Process.sleep(100)
    expired = WallyWest.Dispatcher.expire_leases()
    assert Enum.any?(expired, &(&1.id == attempt1_bundle["job_id"]))

    # worker-pool-2 assume automaticamente a tentativa 2 (retry) e conclui a run com sucesso!
    recovered_run =
      await_until!(5_000, fn ->
        r =
          conn(:get, "/api/v1/runs/#{failover_trig["id"]}")
          |> Router.call(@opts)
          |> decode_json!(200)

        if r["status"] == "succeeded", do: r, else: false
      end)

    [recovered_step] = recovered_run["steps"]
    assert recovered_step["attempt"] == 2
    assert recovered_step["runner_name"] == "worker-pool-2"
  end

  # --- Helpers ---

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

  defp await_until!(timeout_ms, fun) when is_integer(timeout_ms) and is_function(fun, 0) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_await_until!(deadline, fun)
  end

  defp do_await_until!(deadline, fun) do
    case fun.() do
      val when val in [false, nil] ->
        if System.monotonic_time(:millisecond) >= deadline do
          flunk("Timeout aguardando condição assíncrona em TopologiesAndBootstrapTest")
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
           "Esperava HTTP #{expected_status}, recebeu #{conn.status}: #{conn.resp_body}"

    Jason.decode!(conn.resp_body)
  end

  defp restore_app_env(key, {:ok, val}), do: Application.put_env(:wally_west, key, val)
  defp restore_app_env(key, :error), do: Application.delete_env(:wally_west, key)
end
