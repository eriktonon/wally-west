defmodule WallyWest.Phase2OpsTest do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  @opts WallyWest.Router.init([])

  @app_keys [
    :artifact_dir,
    :sandbox_fun,
    :sse_keepalive_ms
  ]

  @env_keys ~w(
    WALLY_ADMIN_TOKEN
    WALLY_MASTER_KEY
    WALLY_GITHUB_TOKEN
  )

  setup do
    saved_app = Map.new(@app_keys, &{&1, Application.fetch_env(:wally_west, &1)})
    saved_env = Map.new(@env_keys, &{&1, System.get_env(&1)})

    Enum.each(@app_keys, &Application.delete_env(:wally_west, &1))
    Enum.each(@env_keys, &System.delete_env/1)

    art_dir = Path.join(System.tmp_dir!(), "wally-f2-art-" <> WallyWest.Ids.new())
    File.mkdir_p!(art_dir)
    Application.put_env(:wally_west, :artifact_dir, art_dir)

    stop_jobs()
    WallyWest.Queue.reset()
    WallyWest.Integrations.reset()
    WallyWest.Capacity.reset()

    on_exit(fn ->
      stop_jobs()

      Enum.each(saved_app, fn
        {k, :error} -> Application.delete_env(:wally_west, k)
        {k, {:ok, v}} -> Application.put_env(:wally_west, k, v)
      end)

      Enum.each(saved_env, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      File.rm_rf(art_dir)
      WallyWest.Integrations.reset()
      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
    end)

    {:ok, art_dir: art_dir}
  end

  test "GET /api/v1/jobs?include_log=false omite log mantendo contadores, e GET /api/v1/jobs/:id/log?offset=... fatia bytes exatos" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "log-slices",
               "steps" => [
                 %{
                   "key" => "emit",
                   "name" => "Emit",
                   "commands" => [
                     "printf 'artefato-ok' > out.txt",
                     "echo 'primeira linha áéíóú'"
                   ],
                   "paths" => ["out.txt"],
                   "needs" => []
                 }
               ]
             })

    assert {:ok, _} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait(fn ->
      job = Enum.find(WallyWest.list_jobs(), &(&1.step_key == "emit"))
      job && job.status == "succeeded"
    end)

    [job] = WallyWest.list_jobs()

    # Default mantém log completo + métricas enriquecidas
    full_resp = conn(:get, "/api/v1/jobs") |> WallyWest.Router.call(@opts)
    assert full_resp.status == 200
    [full_item] = Jason.decode!(full_resp.resp_body)["data"]
    assert is_binary(full_item["log"]) and full_item["log"] =~ "primeira linha áéíóú"
    assert full_item["log_bytes"] == byte_size(full_item["log"])
    assert full_item["log_lines"] >= 4
    assert full_item["artifacts_count"] == 1

    # include_log=false remove o campo log preservando log_bytes, log_lines e artifacts_count
    compact_resp = conn(:get, "/api/v1/jobs?include_log=false") |> WallyWest.Router.call(@opts)
    assert compact_resp.status == 200
    [compact_item] = Jason.decode!(compact_resp.resp_body)["data"]
    refute Map.has_key?(compact_item, "log")
    assert compact_item["log_bytes"] == full_item["log_bytes"]
    assert compact_item["log_lines"] == full_item["log_lines"]
    assert compact_item["artifacts_count"] == 1

    # GET /api/v1/jobs/:id também retorna métricas enriquecidas
    single_resp = conn(:get, "/api/v1/jobs/#{job.id}") |> WallyWest.Router.call(@opts)
    assert single_resp.status == 200
    assert Jason.decode!(single_resp.resp_body)["artifacts_count"] == 1

    # Leitura incremental por offset em bytes
    slice0_resp =
      conn(:get, "/api/v1/jobs/#{job.id}/log?offset=0") |> WallyWest.Router.call(@opts)

    assert slice0_resp.status == 200
    slice0 = Jason.decode!(slice0_resp.resp_body)
    assert slice0["offset"] == 0
    assert slice0["next_offset"] == full_item["log_bytes"]
    assert slice0["total_bytes"] == full_item["log_bytes"]
    assert slice0["text"] == full_item["log"]

    # Sem novos bytes, offset=next_offset devolve string vazia
    empty_slice =
      conn(:get, "/api/v1/jobs/#{job.id}/log?offset=#{slice0["next_offset"]}")
      |> WallyWest.Router.call(@opts)
      |> Map.fetch!(:resp_body)
      |> Jason.decode!()

    assert empty_slice["text"] == ""
    assert empty_slice["offset"] == slice0["next_offset"]

    # Acrescentando nova linha, apenas o delta pós-offset retorna
    _ = WallyWest.Queue.append_log(job.id, full_item["log"] <> "\nlinha incremental final ⚡")

    delta_slice =
      conn(:get, "/api/v1/jobs/#{job.id}/log?offset=#{slice0["next_offset"]}")
      |> WallyWest.Router.call(@opts)
      |> Map.fetch!(:resp_body)
      |> Jason.decode!()

    assert delta_slice["offset"] == slice0["next_offset"]
    assert delta_slice["next_offset"] > slice0["next_offset"]
    assert delta_slice["text"] =~ "linha incremental final ⚡"
    assert slice0["text"] <> delta_slice["text"] == WallyWest.get_job(job.id).log

    # Offset acima do total faz clamp seguro sem erro; job inexistente devolve 404
    clamped =
      conn(:get, "/api/v1/jobs/#{job.id}/log?offset=9999999")
      |> WallyWest.Router.call(@opts)
      |> Map.fetch!(:resp_body)
      |> Jason.decode!()

    assert clamped["offset"] == delta_slice["next_offset"]
    assert clamped["text"] == ""

    assert conn(:get, "/api/v1/jobs/inexistente/log")
           |> WallyWest.Router.call(@opts)
           |> Map.fetch!(:status) == 404
  end

  test "GET /api/v1/events transmite SSE real-time (ready, pipeline_updated, job_updated, job_log, keepalive) sob AdminAuth" do
    System.put_env("WALLY_ADMIN_TOKEN", "sse-bearer-token-77")

    denied = conn(:get, "/api/v1/events?max_events=0") |> WallyWest.Router.call(@opts)
    assert denied.status == 401
    assert Jason.decode!(denied.resp_body)["error"] == "UNAUTHORIZED"

    ready_only =
      conn(:get, "/api/v1/events?max_events=0")
      |> put_req_header("authorization", "Bearer sse-bearer-token-77")
      |> WallyWest.Router.call(@opts)

    assert ready_only.status == 200
    assert get_resp_header(ready_only, "content-type") == ["text/event-stream; charset=utf-8"]
    assert get_resp_header(ready_only, "cache-control") == ["no-cache"]
    assert get_resp_header(ready_only, "x-accel-buffering") == ["no"]
    assert ready_only.resp_body == "event: ready\ndata: {\"status\":\"ok\"}\n\n"

    System.delete_env("WALLY_ADMIN_TOKEN")
    Application.put_env(:wally_west, :sse_keepalive_ms, 40)

    sse_task =
      Task.async(fn ->
        conn(:get, "/api/v1/events?max_events=4")
        |> WallyWest.Router.call(@opts)
      end)

    wait(fn -> Registry.lookup(WallyWest.EventRegistry, :stream) != [] end)
    # Aguarda pelo menos 1 ciclo de keepalive antes dos 4 eventos de domínio
    Process.sleep(65)

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "sse-live",
               "steps" => [
                 %{"key" => "gate", "name" => "Gate", "approval" => true, "needs" => []}
               ]
             })

    job = WallyWest.Queue.enqueue(pipeline, %{id: "trg-sse"}, hd(pipeline.steps))
    _ = WallyWest.Queue.append_log(job.id, "telemetria ao vivo")
    assert {:ok, _} = WallyWest.Queue.approve(job.id, %{"actor" => "ops"})

    sse_conn = Task.await(sse_task, 5_000)
    assert sse_conn.status == 200
    assert sse_conn.resp_body =~ "event: ready\n"
    assert sse_conn.resp_body =~ ": keepalive\n\n"
    assert sse_conn.resp_body =~ "event: pipeline_updated\n"
    assert sse_conn.resp_body =~ "event: job_updated\n"
    assert sse_conn.resp_body =~ "event: job_log\n"
    assert sse_conn.resp_body =~ "telemetria ao vivo"
  end

  test "GET /api/v1/jobs/:id/artifacts lista SHA-256 exato e faz streaming multi-chunk (>64 KiB) bloqueando traversal e symlinks",
       %{art_dir: art_dir} do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "artifacts-http",
               "steps" => [
                 %{"key" => "pkg", "name" => "Pkg", "approval" => true, "needs" => []}
               ]
             })

    trigger =
      WallyWest.Queue.insert_trigger(pipeline.id, %{
        kind: "manual",
        provider: nil,
        every_seconds: nil,
        repo: nil,
        revision: nil
      })

    job = WallyWest.Queue.enqueue(pipeline, trigger, hd(pipeline.steps))

    step_art_dir = Path.join([art_dir, trigger.id, "pkg"])
    File.mkdir_p!(step_art_dir)

    # Artefato binário de 150 KiB (> 2 chunks de 64 KiB) + artefato vazio (0 B) + symlink malicioso
    payload_bin = :crypto.strong_rand_bytes(153_600)
    expected_sha = :crypto.hash(:sha256, payload_bin) |> Base.encode16(case: :lower)
    File.write!(Path.join(step_art_dir, "release-bundle.tar.gz"), payload_bin)
    File.write!(Path.join(step_art_dir, "empty.marker"), "")
    :ok = File.ln_s("/etc/passwd", Path.join(step_art_dir, "evil-symlink.txt"))

    list_resp = conn(:get, "/api/v1/jobs/#{job.id}/artifacts") |> WallyWest.Router.call(@opts)
    assert list_resp.status == 200
    items = Jason.decode!(list_resp.resp_body)["data"]

    assert Enum.map(items, & &1["name"]) == ["empty.marker", "release-bundle.tar.gz"]
    bundle_meta = Enum.find(items, &(&1["name"] == "release-bundle.tar.gz"))
    assert bundle_meta["size_bytes"] == 153_600
    assert bundle_meta["sha256"] == expected_sha

    # Download binário em streaming com SHA-256 bit-a-bit idêntico
    dl_resp =
      conn(:get, "/api/v1/jobs/#{job.id}/artifacts/release-bundle.tar.gz")
      |> WallyWest.Router.call(@opts)

    assert dl_resp.status == 200
    assert get_resp_header(dl_resp, "content-type") == ["application/octet-stream"]

    assert get_resp_header(dl_resp, "content-disposition") == [
             ~s(attachment; filename="release-bundle.tar.gz")
           ]

    assert get_resp_header(dl_resp, "content-length") == ["153600"]
    assert byte_size(dl_resp.resp_body) == 153_600
    assert :crypto.hash(:sha256, dl_resp.resp_body) |> Base.encode16(case: :lower) == expected_sha

    # Artefato de 0 bytes também responde 200 limpo
    zero_resp =
      conn(:get, "/api/v1/jobs/#{job.id}/artifacts/empty.marker")
      |> WallyWest.Router.call(@opts)

    assert zero_resp.status == 200
    assert zero_resp.resp_body == ""
    assert get_resp_header(zero_resp, "content-length") == ["0"]

    # Symlink e arquivos inexistentes -> 404 NOT_FOUND
    for missing_or_sym <- ["evil-symlink.txt", "nao-existe.bin"] do
      resp =
        conn(:get, "/api/v1/jobs/#{job.id}/artifacts/#{missing_or_sym}")
        |> WallyWest.Router.call(@opts)

      assert resp.status == 404
    end

    # Nomes inválidos / path traversal -> 422 INVALID_ARTIFACT_NAME
    for bad_name <- ["..%2Fsecret.txt", "a..b.tar", ".hidden", "bad$char.bin"] do
      resp =
        conn(:get, "/api/v1/jobs/#{job.id}/artifacts/#{bad_name}")
        |> WallyWest.Router.call(@opts)

      assert resp.status == 422,
             "Esperava 422 para nome inválido #{bad_name}, veio #{resp.status}"

      assert Jason.decode!(resp.resp_body)["error"] == "INVALID_ARTIFACT_NAME"
    end

    assert conn(:get, "/api/v1/jobs/job-inexistente/artifacts")
           |> WallyWest.Router.call(@opts)
           |> Map.fetch!(:status) == 404
  end

  test "F3: trigger manual aceita revision e env validados, congela source.revision no run e preserva precedência dos segredos do cofre" do
    assert {:ok, _} = WallyWest.put_secret("VAULT_GUARDED", "from-vault-immutable")

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "param-trigger",
               "steps" => [
                 %{
                   "key" => "deploy",
                   "name" => "Deploy",
                   "commands" => [
                     "printf 'TARGET=%s\\n' \"$DEPLOY_TARGET\" > report.txt",
                     "if [ \"$VAULT_GUARDED\" = 'from-vault-immutable' ]; then echo 'VAULT_WINS=yes' >> report.txt; else echo 'VAULT_WINS=no' >> report.txt; fi",
                     "cat report.txt"
                   ],
                   "paths" => ["report.txt"],
                   "needs" => [],
                   "source" => %{
                     "provider" => "github",
                     "repo" => "acme/service",
                     "revision" => "main"
                   }
                 }
               ]
             })

    # Rejeita revisions perigosas (argument injection e traversal)
    for bad_rev <- ["-upload-pack=evil", "--config=a=b", "main..evil", "HEAD@{0}"] do
      resp =
        json_conn(:post, "/api/v1/pipelines/#{pipeline.id}/triggers", %{
          "kind" => "manual",
          "revision" => bad_rev
        })
        |> WallyWest.Router.call(@opts)

      assert resp.status == 422, "Revision inválida deveria falhar: #{bad_rev}"
      assert Jason.decode!(resp.resp_body)["error"] == "INVALID_REVISION"
    end

    # Rejeita nomes reservados e inválidos no env do trigger
    for {bad_env, expected_err} <- [
          {%{"LD_PRELOAD" => "/tmp/x.so"}, "RESERVED_SECRET_NAME"},
          {%{"PATH" => "/tmp"}, "RESERVED_SECRET_NAME"},
          {%{"WALLY_MASTER_KEY" => "leak"}, "RESERVED_SECRET_NAME"},
          {%{"GIT_SSH_COMMAND" => "id"}, "RESERVED_SECRET_NAME"},
          {%{"lowercase_var" => "1"}, "INVALID_SECRET_NAME"},
          {%{"VALID_KEY" => 123}, "INVALID_TRIGGER_ENV"}
        ] do
      resp =
        json_conn(:post, "/api/v1/pipelines/#{pipeline.id}/triggers", %{
          "kind" => "manual",
          "env" => bad_env
        })
        |> WallyWest.Router.call(@opts)

      assert resp.status == 422
      assert Jason.decode!(resp.resp_body)["error"] == expected_err
    end

    # Disparo válido com revision customizada e tentativa de sobrescrever VAULT_GUARDED via env manual
    trig_resp =
      json_conn(:post, "/api/v1/pipelines/#{pipeline.id}/triggers", %{
        "kind" => "manual",
        "revision" => "release/2.4.0",
        "env" => %{
          "DEPLOY_TARGET" => "canary-eu",
          "VAULT_GUARDED" => "attacker-attempt"
        }
      })
      |> WallyWest.Router.call(@opts)

    assert trig_resp.status == 201
    trig_body = Jason.decode!(trig_resp.resp_body)
    assert trig_body["revision"] == "release/2.4.0"
    assert trig_body["env_keys"] == ["DEPLOY_TARGET", "VAULT_GUARDED"]
    refute trig_resp.resp_body =~ "canary-eu"
    refute trig_resp.resp_body =~ "attacker-attempt"

    # Pipeline original permanece com revision "main", mas trigger congelou "release/2.4.0"
    assert hd(WallyWest.get_pipeline(pipeline.id).steps).source.revision == "main"
    stored_trigger = WallyWest.Queue.get_trigger(trig_body["id"])
    assert hd(stored_trigger.steps).source.revision == "release/2.4.0"

    # Aguarda o Dispatcher falhar o job automático inicial (sem token GitHub) e testa execução real no Sandbox com runner mockado
    wait(fn ->
      job = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == trig_body["id"]))
      job && job.status == "failed"
    end)

    [dispatched_job] = Enum.filter(WallyWest.list_jobs(), &(&1.trigger_id == trig_body["id"]))
    parent = self()

    sandbox_res =
      WallyWest.Sandbox.run(dispatched_job,
        env: %{"WALLY_GITHUB_TOKEN" => "ghp-trigger-test-tok"},
        runner: fn plan ->
          send(parent, {:cloned_plan, plan})
          File.mkdir_p!(plan.workdir)
          :ok
        end
      )

    assert sandbox_res.status == "succeeded"
    assert_receive {:cloned_plan, plan}
    assert List.flatten(plan.git_invocations) |> Enum.member?("release/2.4.0")
    assert sandbox_res.log =~ "TARGET=canary-eu"
    assert sandbox_res.log =~ "VAULT_WINS=yes"
    refute sandbox_res.log =~ "from-vault-immutable"
  end

  test "F3: trigger manual com revision=main congela o nome da branch, nao um SHA inventado" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "manual-main-freeze",
               "steps" => [
                 %{
                   "key" => "checkout",
                   "name" => "Checkout",
                   "commands" => ["true"],
                   "needs" => [],
                   "source" => %{
                     "provider" => "gitlab",
                     "repo" => "acme/portal",
                     "revision" => "main"
                   }
                 }
               ]
             })

    trig_resp =
      json_conn(:post, "/api/v1/pipelines/#{pipeline.id}/triggers", %{
        "kind" => "manual",
        "revision" => "main"
      })
      |> WallyWest.Router.call(@opts)

    assert trig_resp.status == 201
    trig_body = Jason.decode!(trig_resp.resp_body)
    stored_trigger = WallyWest.Queue.get_trigger(trig_body["id"])
    assert stored_trigger.kind == "manual"
    assert stored_trigger.revision == "main"
    assert hd(stored_trigger.steps).source.revision == "main"
    assert hd(WallyWest.get_pipeline(pipeline.id).steps).source.revision == "main"
  end

  test "F7: segredos com escopo pipelines/branches (wildcard release/*), proteção AEAD contra adulteração de escopo e retrocompatibilidade v1" do
    # Escopo inválido retorna 422 INVALID_SECRET_SCOPE
    bad_scope =
      json_conn(:post, "/api/v1/secrets", %{
        "name" => "BAD_SCOPED",
        "value" => "secret123",
        "pipelines" => ["invalid/slash"]
      })
      |> WallyWest.Router.call(@opts)

    assert bad_scope.status == 422
    assert Jason.decode!(bad_scope.resp_body)["error"] == "INVALID_SECRET_SCOPE"

    assert {:ok, prod_pipe} =
             WallyWest.create_pipeline(%{
               "name" => "deploy-prod",
               "steps" => [
                 %{
                   "key" => "probe",
                   "name" => "Probe",
                   "commands" => [
                     "printf 'G=%s|P=%s|B=%s|V1=%s\\n' \"${GLOBAL_KEY:+set}\" \"${PROD_REL_KEY:+set}\" \"${ID_SCOPED_KEY:+set}\" \"${LEGACY_V1_KEY:+set}\""
                   ],
                   "needs" => []
                 }
               ]
             })

    assert {:ok, other_pipe} =
             WallyWest.create_pipeline(%{
               "name" => "ci-sandbox",
               "steps" => [
                 %{
                   "key" => "probe",
                   "name" => "Probe",
                   "commands" => [
                     "printf 'G=%s|P=%s|B=%s|V1=%s\\n' \"${GLOBAL_KEY:+set}\" \"${PROD_REL_KEY:+set}\" \"${ID_SCOPED_KEY:+set}\" \"${LEGACY_V1_KEY:+set}\""
                   ],
                   "needs" => []
                 }
               ]
             })

    # 1. Segredo global + segredo restrito por nome+wildcard + segredo restrito por ID+branch
    assert 200 ==
             json_conn(:post, "/api/v1/secrets", %{
               "name" => "GLOBAL_KEY",
               "value" => "global-val-1111"
             })
             |> WallyWest.Router.call(@opts)
             |> Map.fetch!(:status)

    scoped_resp =
      json_conn(:post, "/api/v1/secrets", %{
        "name" => "PROD_REL_KEY",
        "value" => "prod-release-val-2222",
        "pipelines" => ["deploy-prod"],
        "branches" => ["release/*"]
      })
      |> WallyWest.Router.call(@opts)

    assert scoped_resp.status == 200
    scoped_meta = Jason.decode!(scoped_resp.resp_body)
    assert scoped_meta["pipelines"] == ["deploy-prod"]
    assert scoped_meta["branches"] == ["release/*"]

    put_resp =
      json_conn(:put, "/api/v1/secrets/ID_SCOPED_KEY", %{
        "value" => "id-main-val-3333",
        "pipelines" => [prod_pipe.id],
        "branches" => ["main", "release/*"]
      })
      |> WallyWest.Router.call(@opts)

    assert put_resp.status == 200

    # 2. Injeta envelope legado v1 direto no DETS (sem :scope_v, com AAD "secret:step:LEGACY_V1_KEY")
    System.put_env("WALLY_MASTER_KEY", String.duplicate("cd", 32))
    {:ok, _} = WallyWest.put_secret("GLOBAL_KEY", "global-val-1111")

    {:ok, _} =
      WallyWest.put_secret("PROD_REL_KEY", "prod-release-val-2222", %{
        "pipelines" => ["deploy-prod"],
        "branches" => ["release/*"]
      })

    {:ok, _} =
      WallyWest.put_secret("ID_SCOPED_KEY", "id-main-val-3333", %{
        "pipelines" => [prod_pipe.id],
        "branches" => ["main", "release/*"]
      })

    {:ok, raw_ikm} = Base.decode16(String.duplicate("cd", 32), case: :lower)

    v1_key =
      WallyWest.Integrations.hkdf_sha256(
        raw_ikm,
        "wally-west:integrations:hkdf:v1",
        "wally-west:aes-256-gcm:aead:v1",
        32
      )

    v1_iv = :crypto.strong_rand_bytes(12)

    {v1_ct, v1_tag} =
      :crypto.crypto_one_time_aead(
        :aes_256_gcm,
        v1_key,
        v1_iv,
        "legacy-v1-val-4444",
        "secret:step:LEGACY_V1_KEY",
        16,
        true
      )

    v1_record = %{
      name: "LEGACY_V1_KEY",
      value_env: %{v: 1, alg: "AES-256-GCM", iv: v1_iv, ct: v1_ct, tag: v1_tag},
      updated_at: DateTime.utc_now()
    }

    :dets.insert(:wally_west_integrations_dets, {{:secret, "LEGACY_V1_KEY"}, v1_record})
    :dets.sync(:wally_west_integrations_dets)
    WallyWest.Integrations.reload()

    listed =
      conn(:get, "/api/v1/secrets")
      |> WallyWest.Router.call(@opts)
      |> Map.fetch!(:resp_body)
      |> Jason.decode!()
      |> Map.fetch!("data")

    legacy_meta = Enum.find(listed, &(&1["name"] == "LEGACY_V1_KEY"))
    assert legacy_meta["pipelines"] == []
    assert legacy_meta["branches"] == []

    # Caso A: deploy-prod em release/1.2 -> recebe TODOS os 4 segredos
    {:ok, t_match} =
      WallyWest.create_trigger(prod_pipe.id, %{"kind" => "manual", "revision" => "release/1.2"})

    wait(fn ->
      j = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == t_match.id))
      j && j.status == "succeeded"
    end)

    j_match = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == t_match.id))
    assert j_match.log =~ "G=set|P=set|B=set|V1=set"

    # Caso B: deploy-prod em feature/login -> recebe GLOBAL_KEY e LEGACY_V1_KEY, mas NÃO recebe PROD_REL_KEY nem ID_SCOPED_KEY
    {:ok, t_feat} =
      WallyWest.create_trigger(prod_pipe.id, %{"kind" => "manual", "revision" => "feature/login"})

    wait(fn ->
      j = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == t_feat.id))
      j && j.status == "succeeded"
    end)

    j_feat = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == t_feat.id))
    assert j_feat.log =~ "G=set|P=|B=|V1=set"

    # Caso C: ci-sandbox em release/1.2 -> recebe apenas globais, isolado dos segredos de deploy-prod
    {:ok, t_other} =
      WallyWest.create_trigger(other_pipe.id, %{"kind" => "manual", "revision" => "release/1.2"})

    wait(fn ->
      j = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == t_other.id))
      j && j.status == "succeeded"
    end)

    j_other = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == t_other.id))
    assert j_other.log =~ "G=set|P=|B=|V1=set"

    # 3. Adulterar pipelines=[] no DETS de PROD_REL_KEY invalida a tag AEAD v2 (não abre escopo!)
    [{{:secret, "PROD_REL_KEY"}, prod_rec}] =
      :dets.lookup(:wally_west_integrations_dets, {:secret, "PROD_REL_KEY"})

    tampered = %{prod_rec | pipelines: [], branches: []}
    :dets.insert(:wally_west_integrations_dets, {{:secret, "PROD_REL_KEY"}, tampered})
    :dets.sync(:wally_west_integrations_dets)
    WallyWest.Integrations.reload()

    pairs_after_tamper =
      WallyWest.Integrations.secret_pairs_for(%{
        pipeline_id: other_pipe.id,
        pipeline_name: "ci-sandbox",
        branch: "release/1.2"
      })

    refute List.keymember?(pairs_after_tamper, "PROD_REL_KEY", 0)
  end

  test "F7: POST /api/v1/jobs/:id/approve e /reject gravam auditoria actor/note e reject dispara downstream if: failure" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "gate-audit-flow",
               "steps" => [
                 %{"key" => "gate", "name" => "GMUD Gate", "approval" => true, "needs" => []},
                 %{
                   "key" => "ship",
                   "name" => "Ship",
                   "commands" => ["echo shipped-ok"],
                   "needs" => ["gate"],
                   "if" => "success"
                 },
                 %{
                   "key" => "on_reject",
                   "name" => "On Reject",
                   "commands" => ["echo gate-rejected-handler"],
                   "needs" => ["gate"],
                   "if" => "failure"
                 }
               ]
             })

    # Fluxo 1: Aprovação auditada com actor + note
    assert {:ok, t1} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})
    gate1 = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == t1.id and &1.step_key == "gate"))
    assert gate1.status == "waiting_approval"

    app_resp =
      json_conn(:post, "/api/v1/jobs/#{gate1.id}/approve", %{
        "actor" => "ana.silva",
        "note" => "GMUD-901 validada"
      })
      |> WallyWest.Router.call(@opts)

    assert app_resp.status == 200
    app_job = Jason.decode!(app_resp.resp_body)
    assert app_job["status"] == "succeeded"
    assert app_job["approved_by"] == "ana.silva"
    assert app_job["approval_note"] == "GMUD-901 validada"
    assert app_job["log"] =~ "aprovado por ana.silva — GMUD-901 validada"

    wait(fn ->
      ship = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == t1.id and &1.step_key == "ship"))
      ship && ship.status == "succeeded"
    end)

    refute Enum.any?(
             WallyWest.list_jobs(),
             &(&1.trigger_id == t1.id and &1.step_key == "on_reject")
           )

    # Rejeitar job já aprovado retorna 409 NOT_APPROVABLE
    conflict =
      json_conn(:post, "/api/v1/jobs/#{gate1.id}/reject", %{"actor" => "late"})
      |> WallyWest.Router.call(@opts)

    assert conflict.status == 409
    assert Jason.decode!(conflict.resp_body)["error"] == "NOT_APPROVABLE"

    # Fluxo 2: Rejeição auditada marca GATE_REJECTED e aciona step downstream if: failure
    assert {:ok, t2} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})
    gate2 = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == t2.id and &1.step_key == "gate"))
    assert gate2.status == "waiting_approval"

    rej_resp =
      json_conn(:post, "/api/v1/jobs/#{gate2.id}/reject", %{
        "actor" => "secops.reviewer",
        "note" => "Bloqueado por janela de freeze"
      })
      |> WallyWest.Router.call(@opts)

    assert rej_resp.status == 200
    rej_job = Jason.decode!(rej_resp.resp_body)
    assert rej_job["status"] == "failed"
    assert rej_job["error"] == "GATE_REJECTED"
    assert rej_job["rejected_by"] == "secops.reviewer"
    assert rej_job["approval_note"] == "Bloqueado por janela de freeze"
    assert rej_job["log"] =~ "gate rejeitado por secops.reviewer — Bloqueado por janela de freeze"

    wait(fn ->
      handler =
        Enum.find(
          WallyWest.list_jobs(),
          &(&1.trigger_id == t2.id and &1.step_key == "on_reject")
        )

      handler && handler.status == "succeeded" && handler.log =~ "gate-rejected-handler"
    end)

    refute Enum.any?(WallyWest.list_jobs(), &(&1.trigger_id == t2.id and &1.step_key == "ship"))

    run2 = Enum.find(WallyWest.list_runs(), &(&1.id == t2.id))
    assert run2.status == "failed"
    gate2_step = Enum.find(run2.steps, &(&1.key == "gate"))
    assert gate2_step.rejected_by == "secops.reviewer"
    assert gate2_step.error == "GATE_REJECTED"
  end

  defp json_conn(method, path, body) do
    conn(method, path, Jason.encode!(body))
    |> put_req_header("content-type", "application/json")
  end

  defp stop_jobs do
    WallyWest.JobSupervisor
    |> DynamicSupervisor.which_children()
    |> Enum.each(fn {_, pid, _, _} ->
      if is_pid(pid), do: DynamicSupervisor.terminate_child(WallyWest.JobSupervisor, pid)
    end)
  end

  defp wait(fun, attempts \\ 120) do
    cond do
      fun.() ->
        :ok

      attempts <= 0 ->
        flunk("condição não aconteceu dentro do prazo")

      true ->
        Process.sleep(25)
        wait(fun, attempts - 1)
    end
  end
end
