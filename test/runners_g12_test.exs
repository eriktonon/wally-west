defmodule WallyWest.RunnersG12Test do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias WallyWest.Router

  @opts Router.init([])

  setup do
    wait_idle_local_jobs()

    saved_role = Application.fetch_env(:wally_west, :role)
    saved_runner_ttl = Application.fetch_env(:wally_west, :runner_ttl_ms)
    saved_lease_ttl = Application.fetch_env(:wally_west, :lease_ttl_ms)
    saved_max_art = Application.fetch_env(:wally_west, :max_artifact_bytes)
    saved_master_key = System.get_env("WALLY_MASTER_KEY")
    saved_admin_token = System.get_env("WALLY_ADMIN_TOKEN")

    System.put_env("WALLY_MASTER_KEY", "test-master-key-runners-g12-minimum-32-bytes!!")
    System.delete_env("WALLY_ADMIN_TOKEN")

    WallyWest.Queue.reset()
    WallyWest.Integrations.reset()
    WallyWest.Runners.reset()
    WallyWest.Audit.reset()
    WallyWest.Capacity.reset()

    on_exit(fn ->
      wait_idle_local_jobs()
      restore_app_env(:role, saved_role)
      restore_app_env(:runner_ttl_ms, saved_runner_ttl)
      restore_app_env(:lease_ttl_ms, saved_lease_ttl)
      restore_app_env(:max_artifact_bytes, saved_max_art)
      restore_sys_env("WALLY_MASTER_KEY", saved_master_key)
      restore_sys_env("WALLY_ADMIN_TOKEN", saved_admin_token)

      WallyWest.Queue.reset()
      WallyWest.Integrations.reset()
      WallyWest.Runners.reset()
      WallyWest.Audit.reset()
      WallyWest.Capacity.reset()
    end)

    :ok
  end

  test "1. Registro de 2 runners remotos, listagem da frota, persistência DETS write-only e isolamento estrito de wally_rnr_*" do
    {srv, base_url} = start_bandit_controller!()
    on_exit(fn -> stop_bandit_controller(srv) end)

    # /health inicial reporta role="all" e o runner embedded "local"
    health0 = conn(:get, "/health") |> Router.call(@opts) |> decode_json!(200)
    assert health0["role"] == "all"
    assert health0["runners_online"] == 1
    assert health0["fleet_slots"] >= 1
    assert is_integer(health0["fleet_busy_slots"])

    # Registra runner-nodea e runner-gpu
    parsed_base = URI.parse(base_url)

    reg_nodea =
      json_conn(:post, "/api/v1/runners", %{
        "name" => "runner-nodea",
        "tags" => ["linux", "nodea"],
        "slots" => 2
      })
      |> Map.merge(%{host: parsed_base.host, port: parsed_base.port})
      |> Router.call(@opts)
      |> decode_json!(201)

    assert String.starts_with?(reg_nodea["token"], "wally_rnr_")
    assert reg_nodea["connect_command"] =~ "WALLY_ROLE=runner"
    assert reg_nodea["connect_command"] =~ "WALLY_CONTROLLER_URL='#{base_url}'"
    assert reg_nodea["data"]["name"] == "runner-nodea"
    assert reg_nodea["data"]["kind"] == "remote"
    assert reg_nodea["data"]["status"] == "offline"
    assert reg_nodea["data"]["state"] == "active"
    assert reg_nodea["data"]["tags"] == ["linux", "nodea"]
    assert reg_nodea["data"]["slots"] == 2
    assert byte_size(reg_nodea["data"]["token_sha256_prefix"]) == 12
    refute Map.has_key?(reg_nodea["data"], "token")

    reg_gpu =
      json_conn(:post, "/api/v1/runners", %{
        "name" => "runner-gpu",
        "tags" => ["linux", "gpu"],
        "slots" => 4
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    nodea_token = reg_nodea["token"]
    gpu_token = reg_gpu["token"]
    assert nodea_token != gpu_token

    # Listagem GET /api/v1/runners: local em 1º lugar + 2 remotos, sem vazar token bruto
    list_resp = conn(:get, "/api/v1/runners") |> Router.call(@opts)
    list_body = decode_json!(list_resp, 200)
    refute list_resp.resp_body =~ nodea_token
    refute list_resp.resp_body =~ gpu_token

    assert Enum.map(list_body["data"], & &1["name"]) == [
             "local",
             "runner-nodea",
             "runner-gpu"
           ]

    # Persistência no DETS wally-runners.dets sobrevive a wipe_memory + reload sem guardar token em claro
    if dets_file = WallyWest.Runners.store_path() do
      {:ok, raw_bytes} = File.read(dets_file)
      refute :binary.match(raw_bytes, nodea_token) != :nomatch
      refute :binary.match(raw_bytes, gpu_token) != :nomatch
    end

    WallyWest.Runners.wipe_memory()
    WallyWest.Runners.reload()
    assert {:ok, _} = WallyWest.Runners.authenticate_token(nodea_token)
    assert {:ok, _} = WallyWest.Runners.authenticate_token(gpu_token)

    # Isolamento Estrito: token wally_rnr_* JAMAIS autentica rotas de Control Plane / Cofre (mesmo em loopback!)
    for {method, path} <- [
          {:get, "/api/v1/secrets"},
          {:get, "/api/v1/pipelines"},
          {:get, "/api/v1/integrations"},
          {:get, "/api/v1/integrations/iam"},
          {:get, "/api/v1/system/ui"},
          {:post, "/api/v1/runners"}
        ] do
      denied =
        conn(method, path)
        |> put_req_header("authorization", "Bearer " <> nodea_token)
        |> Router.call(@opts)

      assert denied.status == 401,
             "Esperava 401 ao usar token de runner em #{method} #{path}, recebeu #{denied.status}"
    end

    # Mas autentica normalmente no Data Plane (/api/v1/runners/heartbeat)
    hb =
      json_conn(:post, "/api/v1/runners/heartbeat", %{
        "hostname" => "nodea-worker-01",
        "oci_runtime" => "podman",
        "version" => "1.2.0",
        "slots" => 2,
        "busy_slots" => 0,
        "active_leases" => []
      })
      |> put_req_header("authorization", "Bearer " <> nodea_token)
      |> Router.call(@opts)
      |> decode_json!(200)

    assert hb["status"] == "ok"
    assert hb["state"] == "active"
    assert hb["cancel_leases"] == []

    nodea_live =
      conn(:get, "/api/v1/runners/#{reg_nodea["data"]["id"]}")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert nodea_live["status"] == "online"
    assert nodea_live["hostname"] == "nodea-worker-01"
    assert nodea_live["oci_runtime"] == "podman"

    # Auditoria registrou runner.register
    audit =
      conn(:get, "/api/v1/audit?resource=runner")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert Enum.any?(audit["data"], &(&1["action"] == "runner.register"))
  end

  test "2. Pipeline DAG multi-host real sobre Bandit: step-build (nodea, segredo escopado + artefato) -> step-verify (gpu, consome $WALLY_ARTIFACTS cross-runner)" do
    {srv, base_url} = start_bandit_controller!()
    on_exit(fn -> stop_bandit_controller(srv) end)

    reg_nodea =
      json_conn(:post, "/api/v1/runners", %{
        "name" => "runner-nodea",
        "tags" => ["linux", "nodea"],
        "slots" => 2
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    reg_gpu =
      json_conn(:post, "/api/v1/runners", %{
        "name" => "runner-gpu",
        "tags" => ["linux", "gpu"],
        "slots" => 2
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    ready_nodea = Path.join(System.tmp_dir!(), "wally-ready-nodea-#{WallyWest.Ids.new()}")
    ready_gpu = Path.join(System.tmp_dir!(), "wally-ready-gpu-#{WallyWest.Ids.new()}")

    agent_nodea =
      start_runner_agent!(
        controller_url: base_url,
        runner_token: reg_nodea["token"],
        hostname: "node-nodea",
        slots: 2,
        poll_ms: 25,
        heartbeat_ms: 120,
        wait_ms: 60,
        ready_file: ready_nodea
      )

    agent_gpu =
      start_runner_agent!(
        controller_url: base_url,
        runner_token: reg_gpu["token"],
        hostname: "node-gpu",
        slots: 2,
        poll_ms: 25,
        heartbeat_ms: 120,
        wait_ms: 60,
        ready_file: ready_gpu
      )

    on_exit(fn ->
      stop_runner_agent(agent_nodea)
      stop_runner_agent(agent_gpu)
      _ = File.rm(ready_nodea)
      _ = File.rm(ready_gpu)
    end)

    # Aguarda os dois runners ficarem online e criarem o sentinela runner.ready
    await_until!(3_000, fn ->
      runners = WallyWest.list_runners()

      Enum.any?(runners, &(&1["name"] == "runner-nodea" and &1["status"] == "online")) and
        Enum.any?(runners, &(&1["name"] == "runner-gpu" and &1["status"] == "online")) and
        File.regular?(ready_nodea) and File.regular?(ready_gpu)
    end)

    # Cria pipeline DAG multi-host com step-build em nodea e step-verify em gpu
    pipe =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "dag-multihost-g12",
        "steps" => [
          %{
            "key" => "step-build",
            "name" => "Build no NodeA",
            "runs_on" => ["nodea"],
            "commands" => [
              "mkdir -p dist",
              "test -n \"$DEPLOY_SIGN_KEY\"",
              "printf 'artifact-from-nodea:%s' \"$BUILD_TAG\" > dist/bundle.txt",
              "echo \"assinado com $DEPLOY_SIGN_KEY\""
            ],
            "paths" => ["dist/bundle.txt"],
            "needs" => []
          },
          %{
            "key" => "step-verify",
            "name" => "Verify no GPU",
            "runs_on" => ["gpu"],
            "commands" => [
              "test -f \"$WALLY_ARTIFACTS/step-build/bundle.txt\"",
              "grep -q 'artifact-from-nodea:v0.4.0-rc1' \"$WALLY_ARTIFACTS/step-build/bundle.txt\"",
              "echo 'cross-runner-artifact-verified'"
            ],
            "needs" => ["step-build"]
          }
        ]
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    # Segredo escopado apenas para dag-multihost-g12 + segredo de outra pipeline que NÃO deve vazar
    json_conn(:post, "/api/v1/secrets", %{
      "name" => "DEPLOY_SIGN_KEY",
      "value" => "super-secret-signing-material-9988",
      "pipelines" => ["dag-multihost-g12"]
    })
    |> Router.call(@opts)
    |> decode_json!(200)

    json_conn(:post, "/api/v1/secrets", %{
      "name" => "OTHER_PIPELINE_SECRET",
      "value" => "must-never-enter-bundle-1122",
      "pipelines" => ["another-unrelated-pipeline"]
    })
    |> Router.call(@opts)
    |> decode_json!(200)

    # Dispara run manual com variável BUILD_TAG
    trig =
      json_conn(:post, "/api/v1/pipelines/#{pipe["id"]}/triggers", %{
        "kind" => "manual",
        "revision" => "main",
        "env" => %{"BUILD_TAG" => "v0.4.0-rc1"}
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    # Aguarda conclusão de toda a DAG
    run =
      await_until!(8_000, fn ->
        r =
          conn(:get, "/api/v1/runs/#{trig["id"]}")
          |> Router.call(@opts)
          |> decode_json!(200)

        if r["status"] in ["succeeded", "failed", "cancelled"], do: r, else: false
      end)

    assert run["status"] == "succeeded",
           "Esperava run succeeded, recebeu: #{inspect(run)}"

    step_build = Enum.find(run["steps"], &(&1["key"] == "step-build"))
    step_verify = Enum.find(run["steps"], &(&1["key"] == "step-verify"))

    assert step_build["runner_name"] == "runner-nodea"
    assert step_build["runs_on"] == ["nodea"]
    assert step_build["artifacts_count"] == 1
    assert step_build["unmatched_runs_on"] == false

    assert step_verify["runner_name"] == "runner-gpu"
    assert step_verify["runs_on"] == ["gpu"]
    assert step_verify["unmatched_runs_on"] == false

    # Verifica artefato transferido via streaming para o Controller + X-Wally-Sha256
    art_dl =
      conn(:get, "/api/v1/jobs/#{step_build["job_id"]}/artifacts/bundle.txt")
      |> Router.call(@opts)

    assert art_dl.status == 200
    assert art_dl.resp_body == "artifact-from-nodea:v0.4.0-rc1"

    expected_sha =
      :crypto.hash(:sha256, "artifact-from-nodea:v0.4.0-rc1")
      |> Base.encode16(case: :lower)

    assert get_resp_header(art_dl, "x-wally-sha256") == [expected_sha]

    # Verifica logs via API e redaction do segredo escopado
    build_log =
      conn(:get, "/api/v1/jobs/#{step_build["job_id"]}/log")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert build_log["text"] =~ "[redacted]"
    refute build_log["text"] =~ "super-secret-signing-material-9988"

    verify_log =
      conn(:get, "/api/v1/jobs/#{step_verify["job_id"]}/log")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert verify_log["text"] =~ "cross-runner-artifact-verified"
  end

  test "3. Detecção de unmatched_runs_on: true quando nenhum runner online ativo satisfaz runs_on" do
    pipe =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "unmatched-tags-pipe",
        "runs_on" => ["arm64-mac"],
        "steps" => [
          %{
            "key" => "ios-build",
            "name" => "iOS Build",
            "commands" => ["echo mac"],
            "needs" => []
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

    # EmbeddedRunner local não consome job com runs_on: ["arm64-mac"]
    Process.sleep(80)

    jobs_resp =
      conn(:get, "/api/v1/jobs")
      |> Router.call(@opts)
      |> decode_json!(200)

    [job] = Enum.filter(jobs_resp["data"], &(&1["trigger_id"] == trig["id"]))
    assert job["status"] == "queued"
    assert job["runs_on"] == ["arm64-mac"]
    assert job["unmatched_runs_on"] == true
    assert job["runner_id"] == nil

    run_resp =
      conn(:get, "/api/v1/runs/#{trig["id"]}")
      |> Router.call(@opts)
      |> decode_json!(200)

    [step_view] = run_resp["steps"]
    assert step_view["status"] == "queued"
    assert step_view["runs_on"] == ["arm64-mac"]
    assert step_view["unmatched_runs_on"] == true

    # Assim que um runner compatível registra e envia heartbeat ativo, unmatched_runs_on vira false
    reg_mac =
      json_conn(:post, "/api/v1/runners", %{
        "name" => "mac-mini-m4",
        "tags" => ["arm64-mac", "macos"],
        "slots" => 2
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    json_conn(:post, "/api/v1/runners/heartbeat", %{"hostname" => "mac-m4.local"})
    |> put_req_header("authorization", "Bearer " <> reg_mac["token"])
    |> Router.call(@opts)
    |> decode_json!(200)

    job_after =
      conn(:get, "/api/v1/jobs/#{job["id"]}")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert job_after["unmatched_runs_on"] == false
  end

  test "4. Fencing token lease_epoch + validação de artefatos: lease expirado incrementa epoch e bloqueia runner zumbi com 409 STALE_LEASE" do
    Application.put_env(:wally_west, :lease_ttl_ms, 60)
    Application.put_env(:wally_west, :max_artifact_bytes, 32)

    reg =
      json_conn(:post, "/api/v1/runners", %{
        "name" => "runner-zombie-test",
        "tags" => ["fencing"],
        "slots" => 1
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    token = reg["token"]

    pipe =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "fencing-pipe",
        "steps" => [
          %{
            "key" => "step-fenced",
            "name" => "Fenced Step",
            "runs_on" => ["fencing"],
            "commands" => ["echo fenced"],
            "needs" => []
          }
        ]
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    json_conn(:post, "/api/v1/pipelines/#{pipe["id"]}/triggers", %{
      "kind" => "manual",
      "revision" => "main"
    })
    |> Router.call(@opts)
    |> decode_json!(201)

    bundle =
      json_conn(:post, "/api/v1/runners/claim", %{"wait_ms" => 0, "slot_index" => 0})
      |> put_req_header("authorization", "Bearer " <> token)
      |> Router.call(@opts)
      |> decode_json!(200)

    lease_id = bundle["lease_id"]
    epoch1 = bundle["lease_epoch"]
    assert epoch1 == 1

    # Enquanto o lease está válido, testa validação de SHA-256 mismatch (422) e teto de bytes (413)
    bad_sha_resp =
      conn(:put, "/api/v1/runners/leases/#{lease_id}/artifacts/out.bin", "hello")
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("x-wally-lease-epoch", "1")
      |> put_req_header(
        "x-wally-sha256",
        "0000000000000000000000000000000000000000000000000000000000000000"
      )
      |> Router.call(@opts)

    assert decode_json!(bad_sha_resp, 422)["error"] == "ARTIFACT_SHA256_MISMATCH"

    too_big_payload = String.duplicate("A", 64)

    too_big_resp =
      conn(:put, "/api/v1/runners/leases/#{lease_id}/artifacts/huge.bin", too_big_payload)
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("x-wally-lease-epoch", "1")
      |> Router.call(@opts)

    assert decode_json!(too_big_resp, 413)["error"] == "ARTIFACT_TOO_LARGE"

    # Aguarda expirar lease_ttl_ms (60ms) e aciona reaper do Dispatcher
    Process.sleep(90)
    expired_jobs = WallyWest.Dispatcher.expire_leases()
    assert length(expired_jobs) == 1
    [expired_job] = expired_jobs
    assert expired_job.error == "RUNNER_LEASE_EXPIRED"
    assert expired_job.lease_epoch == 2

    # Heartbeat do runner zumbi acusa o lease expirado em cancel_leases
    hb_zombie =
      json_conn(:post, "/api/v1/runners/heartbeat", %{
        "active_leases" => [lease_id]
      })
      |> put_req_header("authorization", "Bearer " <> token)
      |> Router.call(@opts)
      |> decode_json!(200)

    assert hb_zombie["cancel_leases"] == [lease_id]

    # Qualquer tentativa tardia de log, upload de artefato ou finish com lease_epoch=1 recebe 409 STALE_LEASE
    stale_log =
      json_conn(:post, "/api/v1/runners/leases/#{lease_id}/log", %{
        "lease_epoch" => epoch1,
        "chunk" => "zombie late output"
      })
      |> put_req_header("authorization", "Bearer " <> token)
      |> Router.call(@opts)

    assert decode_json!(stale_log, 409)["error"] == "STALE_LEASE"

    valid_sha = :crypto.hash(:sha256, "ok") |> Base.encode16(case: :lower)

    stale_art =
      conn(:put, "/api/v1/runners/leases/#{lease_id}/artifacts/late.txt", "ok")
      |> put_req_header("content-type", "application/octet-stream")
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("x-wally-lease-epoch", Integer.to_string(epoch1))
      |> put_req_header("x-wally-sha256", valid_sha)
      |> Router.call(@opts)

    assert decode_json!(stale_art, 409)["error"] == "STALE_LEASE"

    stale_finish =
      json_conn(:post, "/api/v1/runners/leases/#{lease_id}/finish", %{
        "lease_epoch" => epoch1,
        "status" => "succeeded",
        "exit_code" => 0
      })
      |> put_req_header("authorization", "Bearer " <> token)
      |> Router.call(@opts)

    assert decode_json!(stale_finish, 409)["error"] == "STALE_LEASE"
  end

  test "5. Ciclo administrativo PATCH draining e DELETE runner (422 no local, 409 RUNNER_BUSY com lease ativo, 200 e revogação quando livre)" do
    # Proibido deletar runner embedded "local" (422)
    del_local = conn(:delete, "/api/v1/runners/local") |> Router.call(@opts)
    assert del_local.status == 422

    # Registra runner remoto
    reg =
      json_conn(:post, "/api/v1/runners", %{
        "name" => "runner-drain-lifecycle",
        "tags" => ["lifecycle"],
        "slots" => 2
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    runner_id = reg["data"]["id"]
    token = reg["token"]

    pipe =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "lifecycle-pipe",
        "steps" => [
          %{
            "key" => "job-a",
            "name" => "Job A",
            "runs_on" => ["lifecycle"],
            "commands" => ["echo a"],
            "needs" => []
          }
        ]
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    # Coloca em state="draining": claim devolve 204 imediato sem puxar job enfileirado!
    patched_draining =
      json_conn(:patch, "/api/v1/runners/#{runner_id}", %{"state" => "draining"})
      |> Router.call(@opts)
      |> decode_json!(200)

    assert patched_draining["state"] == "draining"

    json_conn(:post, "/api/v1/pipelines/#{pipe["id"]}/triggers", %{
      "kind" => "manual",
      "revision" => "main"
    })
    |> Router.call(@opts)
    |> decode_json!(201)

    claim_while_draining =
      json_conn(:post, "/api/v1/runners/claim", %{"wait_ms" => 50})
      |> put_req_header("authorization", "Bearer " <> token)
      |> Router.call(@opts)

    assert claim_while_draining.status == 204

    # Reativa state="active" -> agora claim reivindica o job (200)
    json_conn(:patch, "/api/v1/runners/#{runner_id}", %{"state" => "active"})
    |> Router.call(@opts)
    |> decode_json!(200)

    claimed =
      json_conn(:post, "/api/v1/runners/claim", %{"wait_ms" => 0})
      |> put_req_header("authorization", "Bearer " <> token)
      |> Router.call(@opts)
      |> decode_json!(200)

    # Com lease ativo em execução, DELETE /api/v1/runners/:id bloqueia com 409 RUNNER_BUSY
    busy_del = conn(:delete, "/api/v1/runners/#{runner_id}") |> Router.call(@opts)
    assert decode_json!(busy_del, 409)["error"] == "RUNNER_BUSY"

    # Finaliza o lease -> DELETE agora responde 200 e revoga o token imediatamente
    json_conn(:post, "/api/v1/runners/leases/#{claimed["lease_id"]}/finish", %{
      "lease_epoch" => claimed["lease_epoch"],
      "status" => "succeeded",
      "exit_code" => 0
    })
    |> put_req_header("authorization", "Bearer " <> token)
    |> Router.call(@opts)
    |> decode_json!(200)

    ok_del =
      conn(:delete, "/api/v1/runners/#{runner_id}")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert ok_del["deleted"] == true
    assert ok_del["id"] == runner_id

    # Token revogado recebe 401 RUNNER_UNAUTHORIZED
    revoked_hb =
      json_conn(:post, "/api/v1/runners/heartbeat", %{})
      |> put_req_header("authorization", "Bearer " <> token)
      |> Router.call(@opts)

    assert decode_json!(revoked_hb, 401)["error"] == "RUNNER_UNAUTHORIZED"
  end

  test "6. WALLY_ROLE=controller desativa execução local (EmbeddedRunner ausente) e aguarda claim remoto" do
    Application.put_env(:wally_west, :role, "controller")

    # Na topologia controller, "local" não aparece na listagem de runners
    list = conn(:get, "/api/v1/runners") |> Router.call(@opts) |> decode_json!(200)
    assert list["data"] == []

    health = conn(:get, "/health") |> Router.call(@opts) |> decode_json!(200)
    assert health["role"] == "controller"
    assert health["runners_online"] == 0

    # Mesmo um job sem runs_on fica queued aguardando runner remoto (não roda localmente!)
    pipe =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "controller-only-pipe",
        "steps" => [
          %{
            "key" => "remote-default",
            "name" => "Remote Default",
            "commands" => ["echo remote"],
            "needs" => []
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

    Process.sleep(80)

    [job] =
      WallyWest.list_jobs()
      |> Enum.filter(&(&1.trigger_id == trig["id"]))

    assert job.status == "queued"
    assert job.runner_id == nil
  end

  # --- Test Helpers ---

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
      false ->
        if System.monotonic_time(:millisecond) >= deadline do
          flunk("Timeout aguardando condição assíncrona em RunnersG12Test")
        else
          Process.sleep(25)
          do_await_until!(deadline, fun)
        end

      nil ->
        if System.monotonic_time(:millisecond) >= deadline do
          flunk("Timeout aguardando condição assíncrona em RunnersG12Test")
        else
          Process.sleep(25)
          do_await_until!(deadline, fun)
        end

      truthy ->
        truthy
    end
  end

  test "G-12+: instalador 1-comando GET /install-runner.sh, install_commands multi-modo e /runners/dist/* com SHA-256 e zero leak de token na URL" do
    tmp_dist =
      Path.join(
        System.tmp_dir!(),
        "wally_runner_dist_test_#{System.unique_integer([:positive])}"
      )

    prev_dist = System.get_env("WALLY_RUNNER_DIST_DIR")
    prev_self = System.get_env("WALLY_RUNNER_SELF_BUNDLE")

    on_exit(fn ->
      restore_sys_env("WALLY_RUNNER_DIST_DIR", prev_dist)
      restore_sys_env("WALLY_RUNNER_SELF_BUNDLE", prev_self)
      File.rm_rf(tmp_dist)
    end)

    File.mkdir_p!(tmp_dist)
    System.put_env("WALLY_RUNNER_DIST_DIR", tmp_dist)
    System.put_env("WALLY_RUNNER_SELF_BUNDLE", "false")

    ver = WallyWest.version()
    fake_tgz_name = "wally-west-#{ver}-linux-x86_64-gnu.tar.gz"
    fake_tgz_bytes = :zlib.gzip("fake-wally-runner-bundle-payload")
    expected_sha = :crypto.hash(:sha256, fake_tgz_bytes) |> Base.encode16(case: :lower)
    File.write!(Path.join(tmp_dist, fake_tgz_name), fake_tgz_bytes)

    reg =
      json_conn(:post, "/api/v1/runners", %{
        "name" => "pve1",
        "tags" => ["linux", "oci"],
        "slots" => 4
      })
      |> Map.merge(%{host: "wally.example.internal", port: 443, scheme: :https})
      |> put_req_header("x-forwarded-proto", "https")
      |> Router.call(@opts)
      |> decode_json!(201)

    tok = reg["token"]

    assert reg["connect_command"] =~
             "curl -fsSL 'https://wally.example.internal/install-runner.sh' | env WALLY_ROLE=runner"

    refute reg["connect_command"] =~ "install-runner.sh?"
    assert reg["connect_command"] =~ "WALLY_ROLE=runner"
    assert reg["connect_command"] =~ "WALLY_RUNNER_TOKEN='#{tok}'"
    assert reg["connect_command"] =~ "--name 'pve1' --tags 'linux,oci' --slots 4"

    cmds = reg["install_commands"]
    assert is_map(cmds)
    assert cmds["linux"] == reg["connect_command"]
    assert cmds["docker"] =~ "docker run -d --name wally-runner-pve1"
    assert cmds["docker"] =~ "0600"
    assert cmds["podman"] =~ "podman run -d --name wally-runner-pve1"
    assert cmds["binary"] =~ "/opt/wally-runner/release/bin/wally_west start"

    script_conn =
      conn(:get, "/install-runner.sh")
      |> Map.merge(%{host: "wally.example.internal", port: 443, scheme: :https})
      |> Router.call(@opts)

    assert script_conn.status == 200
    assert get_resp_header(script_conn, "x-content-type-options") == ["nosniff"]
    assert script_conn.resp_body =~ "#!/usr/bin/env bash"
    assert script_conn.resp_body =~ "RELEASE_DISTRIBUTION=none"
    assert script_conn.resp_body =~ "WALLY_OCI_RUNTIME=auto"
    assert script_conn.resp_body =~ "WALLY_SUDO_ESCALATED=1"
    assert script_conn.resp_body =~ "chmod 0600"

    script_tmp = Path.join(tmp_dist, "check-install.sh")
    File.write!(script_tmp, script_conn.resp_body)
    assert {_, 0} = System.cmd("bash", ["-n", script_tmp])

    man_json =
      conn(:get, "/runners/dist/manifest.json")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert [
             %{
               "filename" => ^fake_tgz_name,
               "arch" => "x86_64",
               "libc" => "gnu",
               "sha256" => ^expected_sha
             }
           ] =
             man_json["bundles"]

    man_txt = conn(:get, "/runners/dist/manifest.txt") |> Router.call(@opts)
    assert man_txt.status == 200
    assert man_txt.resp_body == "x86_64\tgnu\t#{expected_sha}\t#{fake_tgz_name}\n"

    dl_conn = conn(:get, "/runners/dist/#{fake_tgz_name}") |> Router.call(@opts)
    assert dl_conn.status == 200
    assert get_resp_header(dl_conn, "x-wally-sha256") == [expected_sha]
    assert dl_conn.resp_body == fake_tgz_bytes

    trav_conn = conn(:get, "/runners/dist/..%2Fsecret.tar.gz") |> Router.call(@opts)
    assert trav_conn.status == 404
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

  defp restore_sys_env(key, nil), do: System.delete_env(key)
  defp restore_sys_env(key, val), do: System.put_env(key, val)
end
