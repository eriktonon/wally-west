defmodule WallyWest.RouterTest do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  @opts WallyWest.Router.init([])

  setup do
    Enum.reduce_while(1..100, :ok, fn _, :ok ->
      if DynamicSupervisor.count_children(WallyWest.JobSupervisor).active == 0 do
        {:halt, :ok}
      else
        Process.sleep(15)
        {:cont, :ok}
      end
    end)

    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()
    :ok
  end

  test "cria pipeline e trigger manual pela HTTP" do
    conn =
      conn(
        :post,
        "/api/v1/pipelines",
        Jason.encode!(%{
          "name" => "echo",
          "steps" => [
            %{
              "key" => "echo",
              "name" => "Echo",
              "image" => "alpine:3.21",
              "commands" => ["echo oi"],
              "needs" => []
            }
          ]
        })
      )
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert conn.status == 201
    body = Jason.decode!(conn.resp_body)
    assert body["name"] == "echo"
    refute Map.has_key?(body, "gitlab_project")

    triggered =
      conn(
        :post,
        "/api/v1/pipelines/#{body["id"]}/triggers",
        Jason.encode!(%{"kind" => "manual"})
      )
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert triggered.status == 201
    assert Jason.decode!(triggered.resp_body)["kind"] == "manual"

    listed =
      conn(:get, "/api/v1/jobs")
      |> WallyWest.Router.call(@opts)

    assert listed.status == 200
    assert Jason.decode!(listed.resp_body)["data"] |> length() == 1
  end

  test "ciclo devolve 422" do
    conn =
      conn(
        :post,
        "/api/v1/pipelines",
        Jason.encode!(%{
          "name" => "ciclo",
          "steps" => [
            %{"key" => "a", "name" => "A", "commands" => ["echo a"], "needs" => ["b"]},
            %{"key" => "b", "name" => "B", "commands" => ["echo b"], "needs" => ["a"]}
          ]
        })
      )
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert conn.status == 422
    assert Jason.decode!(conn.resp_body)["error"] == "DAG_CYCLE_DETECTED"
  end

  test "health aponta a fila ets e os quatro conectores" do
    conn = conn(:get, "/health") |> WallyWest.Router.call(@opts)
    assert conn.status == 200
    body = Jason.decode!(conn.resp_body)
    assert body["queue"] == "ets"
    assert body["redis"] == false
    assert body["serve_ui"] == false

    assert Enum.sort(Map.keys(body["connectors"])) == [
             "azuredevops",
             "bitbucket",
             "github",
             "gitlab"
           ]
  end

  test "aceita source github, gitlab e azuredevops" do
    conn =
      conn(
        :post,
        "/api/v1/pipelines",
        Jason.encode!(%{
          "name" => "fontes",
          "steps" => [
            %{
              "key" => "fetch",
              "name" => "Fetch",
              "commands" => ["echo fetch"],
              "needs" => [],
              "source" => %{
                "provider" => "azuredevops",
                "repo" => "Fabrikam/app",
                "revision" => "abc123def456"
              }
            }
          ]
        })
      )
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert conn.status == 201
    body = Jason.decode!(conn.resp_body)
    assert hd(body["steps"])["source"]["provider"] == "azuredevops"
  end

  test "console fica desligada sem a flag" do
    conn = conn(:get, "/") |> WallyWest.Router.call(@opts)
    assert conn.status == 404
    assert Jason.decode!(conn.resp_body)["error"] == "NOT_FOUND"
  end

  test "PUT substitui a pipeline e não aceita agenda inválida" do
    created =
      conn(
        :post,
        "/api/v1/pipelines",
        Jason.encode!(%{
          "name" => "echo",
          "steps" => [
            %{"key" => "echo", "name" => "Echo", "commands" => ["echo oi"], "needs" => []}
          ]
        })
      )
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert created.status == 201
    id = Jason.decode!(created.resp_body)["id"]

    updated =
      conn(
        :put,
        "/api/v1/pipelines/#{id}",
        Jason.encode!(%{
          "name" => "echo-2",
          "every_seconds" => 30,
          "steps" => [
            %{"key" => "outro", "name" => "Outro", "commands" => ["echo novo"], "needs" => []}
          ]
        })
      )
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert updated.status == 200
    body = Jason.decode!(updated.resp_body)
    assert body["id"] == id
    assert body["name"] == "echo-2"
    assert body["every_seconds"] == 30
    assert hd(body["steps"])["key"] == "outro"

    missing =
      conn(
        :put,
        "/api/v1/pipelines/nao-existe",
        Jason.encode!(%{
          "name" => "x",
          "steps" => [
            %{"key" => "echo", "name" => "Echo", "commands" => ["echo oi"], "needs" => []}
          ]
        })
      )
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert missing.status == 404

    invalid =
      conn(
        :put,
        "/api/v1/pipelines/#{id}",
        Jason.encode!(%{
          "name" => "echo-2",
          "every_seconds" => 0,
          "steps" => [
            %{"key" => "outro", "name" => "Outro", "commands" => ["echo novo"], "needs" => []}
          ]
        })
      )
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert invalid.status == 422
    assert Jason.decode!(invalid.resp_body)["error"] == "INVALID_SCHEDULE"

    listed = conn(:get, "/api/v1/pipelines/#{id}") |> WallyWest.Router.call(@opts)
    assert Jason.decode!(listed.resp_body)["name"] == "echo-2"
    assert Jason.decode!(listed.resp_body)["every_seconds"] == 30
  end

  test "runs começa sem disparos" do
    conn = conn(:get, "/api/v1/runs") |> WallyWest.Router.call(@opts)
    assert conn.status == 200
    assert Jason.decode!(conn.resp_body)["data"] == []
  end

  test "console liga quando a flag e o diretório existem" do
    Application.put_env(:wally_west, :serve_ui, true)
    on_exit(fn -> Application.put_env(:wally_west, :serve_ui, false) end)

    page = conn(:get, "/") |> WallyWest.Router.call(@opts)
    assert page.status == 200
    assert page.resp_body =~ "Wally West"
    refute page.resp_body =~ "192.168."

    script = conn(:get, "/app.js") |> WallyWest.Router.call(@opts)
    assert script.status == 200
    assert script.resp_body =~ "source_status"
  end

  test "D3 + CSP: /health expõe version 1.2.1, CSP estrito, /fonts/*.woff2 seguro e 404 nas rotas antigas /api/*" do
    expected_csp =
      "default-src 'self'; script-src 'self' 'sha256-uUdgBqmex6FS3C4gDnWBgUe2uaJnFSWSNqXwjLzkDDs='; style-src 'self'; img-src 'self' data:; font-src 'self'; connect-src 'self'; object-src 'none'; base-uri 'self'; frame-ancestors 'none'; form-action 'self'"

    health = conn(:get, "/health") |> WallyWest.Router.call(@opts)
    assert health.status == 200
    assert Jason.decode!(health.resp_body)["version"] == "1.2.1"
    assert get_resp_header(health, "content-security-policy") == [expected_csp]

    assert get_resp_header(health, "permissions-policy") == [
             "camera=(), microphone=(), geolocation=()"
           ]

    assert get_resp_header(health, "x-content-type-options") == ["nosniff"]
    assert get_resp_header(health, "x-frame-options") == ["DENY"]
    assert get_resp_header(health, "referrer-policy") == ["no-referrer"]

    v1_health = conn(:get, "/api/v1/health") |> WallyWest.Router.call(@opts)
    assert v1_health.status == 200
    assert Jason.decode!(v1_health.resp_body)["version"] == "1.2.1"

    for legacy <- [
          "/api/health",
          "/api/pipelines",
          "/api/runs",
          "/api/jobs",
          "/api/integrations",
          "/api/secrets"
        ] do
      old = conn(:get, legacy) |> WallyWest.Router.call(@opts)
      assert old.status == 404, "Rota legada sem /v1 deveria responder 404: #{legacy}"
      assert Jason.decode!(old.resp_body)["error"] == "NOT_FOUND"
    end

    ui_tmp = Path.join(System.tmp_dir!(), "wally-ui-fonts-" <> WallyWest.Ids.new())
    fonts_dir = Path.join(ui_tmp, "fonts")
    File.mkdir_p!(fonts_dir)
    File.write!(Path.join(ui_tmp, "index.html"), "<!doctype html><title>Wally West</title>")
    woff2_bytes = <<"wOF2", 0, 1, 0, 0, "ibm-plex-fixture">>
    File.write!(Path.join(fonts_dir, "IBMPlexSans-Regular.woff2"), woff2_bytes)
    :ok = File.ln_s("/etc/passwd", Path.join(fonts_dir, "Symlink.woff2"))

    Application.put_env(:wally_west, :ui_dir, ui_tmp)
    Application.put_env(:wally_west, :serve_ui, true)

    on_exit(fn ->
      Application.delete_env(:wally_west, :ui_dir)
      Application.put_env(:wally_west, :serve_ui, false)
      File.rm_rf(ui_tmp)
    end)

    font_ok = conn(:get, "/fonts/IBMPlexSans-Regular.woff2") |> WallyWest.Router.call(@opts)
    assert font_ok.status == 200
    assert font_ok.resp_body == woff2_bytes
    assert get_resp_header(font_ok, "content-type") == ["font/woff2"]
    assert get_resp_header(font_ok, "cache-control") == ["public, max-age=31536000, immutable"]
    assert get_resp_header(font_ok, "content-security-policy") == [expected_csp]

    for blocked <- [
          "/fonts/../../etc/passwd",
          "/fonts/..%2F..%2Fetc%2Fpasswd",
          "/fonts/..woff2",
          "/fonts/IBMPlexSans-Regular.ttf",
          "/fonts/Symlink.woff2",
          "/fonts/Ausente.woff2"
        ] do
      denied = conn(:get, blocked) |> WallyWest.Router.call(@opts)
      assert denied.status == 404, "Caminho de fonte deveria responder 404: #{blocked}"
    end
  end

  test "P0-5: webhooks operam fail-closed sem segredo, exceto loopback explícito com WALLY_WEBHOOK_ALLOW_UNSIGNED=true" do
    WallyWest.Integrations.reset()
    System.delete_env("WALLY_WEBHOOK_SECRET")
    System.delete_env("WALLY_GITHUB_WEBHOOK_SECRET")
    System.delete_env("WALLY_WEBHOOK_ALLOW_UNSIGNED")
    Application.delete_env(:wally_west, :http_ip)

    on_exit(fn ->
      System.delete_env("WALLY_WEBHOOK_ALLOW_UNSIGNED")
      Application.delete_env(:wally_west, :http_ip)
      WallyWest.Integrations.reset()
    end)

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "fail-closed-hook",
               "branches" => ["main"],
               "steps" => [
                 %{"key" => "echo", "name" => "Echo", "commands" => ["echo ok"], "needs" => []}
               ]
             })

    payload =
      Jason.encode!(%{
        "ref" => "refs/heads/main",
        "after" => "11223344",
        "repository" => %{"full_name" => "acme/app"}
      })

    # 1. Sem segredo configurado -> 401 INVALID_WEBHOOK
    no_secret =
      conn(:post, "/api/v1/webhooks/github?pipeline_id=#{pipeline.id}", payload)
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert no_secret.status == 401
    assert Jason.decode!(no_secret.resp_body)["error"] == "INVALID_WEBHOOK"

    # 2. WALLY_WEBHOOK_ALLOW_UNSIGNED=true mas bind não-loopback {0, 0, 0, 0} -> 401 INVALID_WEBHOOK
    System.put_env("WALLY_WEBHOOK_ALLOW_UNSIGNED", "true")
    Application.put_env(:wally_west, :http_ip, {0, 0, 0, 0})

    non_loopback_bind =
      conn(:post, "/api/v1/webhooks/github?pipeline_id=#{pipeline.id}", payload)
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert non_loopback_bind.status == 401
    assert Jason.decode!(non_loopback_bind.resp_body)["error"] == "INVALID_WEBHOOK"

    # 3. Bind loopback {127, 0, 0, 1}, mas peer remoto não-loopback -> 401 INVALID_WEBHOOK
    Application.put_env(:wally_west, :http_ip, {127, 0, 0, 1})

    non_loopback_peer =
      conn(:post, "/api/v1/webhooks/github?pipeline_id=#{pipeline.id}", payload)
      |> Map.put(:remote_ip, {192, 168, 10, 50})
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert non_loopback_peer.status == 401
    assert Jason.decode!(non_loopback_peer.resp_body)["error"] == "INVALID_WEBHOOK"

    # 4. Bind loopback {127, 0, 0, 1} + peer loopback 127.0.0.1 + WALLY_WEBHOOK_ALLOW_UNSIGNED=true -> 201 / 202
    allowed_loopback =
      conn(:post, "/api/v1/webhooks/github?pipeline_id=#{pipeline.id}", payload)
      |> Map.put(:remote_ip, {127, 0, 0, 1})
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert allowed_loopback.status == 201
    assert Jason.decode!(allowed_loopback.resp_body)["kind"] == "webhook"
  end

  test "DELETE /api/v1/pipelines/:id devolve 404 se ausente, 409 PIPELINE_BUSY se houver job running, e 200 com remoção em cascata persistente" do
    art_base = Path.join(System.tmp_dir!(), "wally-del-pipe-art-" <> WallyWest.Ids.new())
    saved_slots = Application.fetch_env(:wally_west, :scheduler_slots)
    Application.put_env(:wally_west, :artifact_dir, art_base)
    Application.put_env(:wally_west, :scheduler_slots, 1)
    WallyWest.Capacity.reset()
    assert {:ok, _held_slot} = WallyWest.Capacity.acquire()

    on_exit(fn ->
      System.delete_env("WALLY_ADMIN_TOKEN")
      Application.delete_env(:wally_west, :artifact_dir)

      case saved_slots do
        {:ok, val} -> Application.put_env(:wally_west, :scheduler_slots, val)
        :error -> Application.delete_env(:wally_west, :scheduler_slots)
      end

      WallyWest.Capacity.reset()
      File.rm_rf(art_base)
    end)

    # 1. Pipeline inexistente -> 404 NOT_FOUND
    missing =
      conn(:delete, "/api/v1/pipelines/nao-existe")
      |> WallyWest.Router.call(@opts)

    assert missing.status == 404
    assert Jason.decode!(missing.resp_body)["error"] == "NOT_FOUND"

    # 2. Cria pipeline alvo (com agenda rule: true) + pipeline vizinha (que não pode ser afetada)
    assert {:ok, target} =
             WallyWest.create_pipeline(%{
               "name" => "alvo-delete",
               "every_seconds" => 60,
               "steps" => [
                 %{"key" => "build", "name" => "Build", "commands" => ["echo ok"], "needs" => []},
                 %{"key" => "gate", "name" => "Gate", "approval" => true, "needs" => ["build"]}
               ]
             })

    assert {:ok, neighbor} =
             WallyWest.create_pipeline(%{
               "name" => "vizinha-intacta",
               "every_seconds" => 120,
               "steps" => [
                 %{"key" => "keep", "name" => "Keep", "commands" => ["echo keep"], "needs" => []}
               ]
             })

    target_run =
      WallyWest.Queue.insert_trigger(target.id, %{
        kind: "manual",
        provider: nil,
        every_seconds: nil,
        repo: nil,
        revision: nil
      })

    neighbor_run =
      WallyWest.Queue.insert_trigger(neighbor.id, %{
        kind: "manual",
        provider: nil,
        every_seconds: nil,
        repo: nil,
        revision: nil
      })

    [build_step, gate_step] = target.steps
    target_job = WallyWest.Queue.enqueue(target, target_run, build_step)
    assert {:ok, claimed} = WallyWest.Queue.claim_next()
    assert claimed.id == target_job.id
    assert claimed.status == "running"

    gate_job = WallyWest.Queue.enqueue(target, target_run, gate_step)
    neighbor_job = WallyWest.Queue.enqueue(neighbor, neighbor_run, hd(neighbor.steps))

    # Simula log sujo pendente de flush em dirty_jobs e artefatos em disco
    _ = WallyWest.Queue.append_log(gate_job.id, "aguardando aprovação")
    target_art_dir = Path.join(art_base, target_run.id)
    neighbor_art_dir = Path.join(art_base, neighbor_run.id)
    File.mkdir_p!(Path.join(target_art_dir, "build"))
    File.write!(Path.join([target_art_dir, "build", "bin.tar"]), "artifact-bytes")
    File.mkdir_p!(Path.join(neighbor_art_dir, "keep"))
    File.write!(Path.join([neighbor_art_dir, "keep", "keep.txt"]), "keep-bytes")

    # 3. Job em estado "running" -> 409 PIPELINE_BUSY (nada é apagado)

    busy_resp =
      conn(:delete, "/api/v1/pipelines/#{target.id}")
      |> WallyWest.Router.call(@opts)

    assert busy_resp.status == 409
    assert Jason.decode!(busy_resp.resp_body)["error"] == "PIPELINE_BUSY"
    assert WallyWest.get_pipeline(target.id) != nil
    assert WallyWest.get_job(target_job.id).status == "running"
    assert File.exists?(target_art_dir)

    # 4. Proteção with_admin (CSRF cross-site -> 403 e Bearer inválido com WALLY_ADMIN_TOKEN -> 401)
    csrf_resp =
      conn(:delete, "/api/v1/pipelines/#{target.id}")
      |> put_req_header("sec-fetch-site", "cross-site")
      |> WallyWest.Router.call(@opts)

    assert csrf_resp.status == 403
    assert Jason.decode!(csrf_resp.resp_body)["error"] == "FORBIDDEN_CROSS_SITE"

    System.put_env("WALLY_ADMIN_TOKEN", "delete-guard-token")

    unauth_resp =
      conn(:delete, "/api/v1/pipelines/#{target.id}")
      |> WallyWest.Router.call(@opts)

    assert unauth_resp.status == 401
    System.delete_env("WALLY_ADMIN_TOKEN")

    # 5. Após término do job running -> 200 OK com cascata completa (pipeline + triggers/regras + jobs + artefatos + DETS)
    _ =
      WallyWest.Queue.finish(target_job.id, %{
        status: "succeeded",
        exit_code: 0,
        log: "build concluido"
      })

    del_resp =
      conn(:delete, "/api/v1/pipelines/#{target.id}")
      |> WallyWest.Router.call(@opts)

    assert del_resp.status == 200
    assert Jason.decode!(del_resp.resp_body) == %{"deleted" => true, "id" => target.id}

    assert WallyWest.get_pipeline(target.id) == nil

    assert conn(:get, "/api/v1/pipelines/#{target.id}")
           |> WallyWest.Router.call(@opts)
           |> Map.fetch!(:status) == 404

    refute Enum.any?(WallyWest.list_triggers(), &(&1.pipeline_id == target.id))
    refute Enum.any?(WallyWest.list_runs(), &(&1.pipeline_id == target.id))
    refute Enum.any?(WallyWest.list_jobs(), &(&1.pipeline_id == target.id))
    refute File.exists?(target_art_dir)

    # Pipeline vizinha continua 100% íntegra
    assert WallyWest.get_pipeline(neighbor.id) != nil
    assert Enum.any?(WallyWest.list_triggers(), &(&1.pipeline_id == neighbor.id and &1.rule))
    assert WallyWest.get_job(neighbor_job.id) != nil
    assert File.regular?(Path.join([neighbor_art_dir, "keep", "keep.txt"]))

    # 6. Persistência no DETS: wipe_memory + reload não ressuscita nada da pipeline deletada
    WallyWest.Queue.wipe_memory()
    assert WallyWest.list_pipelines() == []
    assert :ok = WallyWest.Queue.reload()

    assert WallyWest.get_pipeline(target.id) == nil
    refute Enum.any?(WallyWest.list_triggers(), &(&1.pipeline_id == target.id))
    refute Enum.any?(WallyWest.list_jobs(), &(&1.pipeline_id == target.id))
    assert WallyWest.get_pipeline(neighbor.id) != nil
    assert WallyWest.get_job(neighbor_job.id) != nil
  end

  test "POST /api/v1/runs/:id/cancel cancela waiting_approval" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "cancel-run-http",
               "steps" => [
                 %{"key" => "gate", "name" => "Gate", "approval" => true, "needs" => []}
               ]
             })

    assert {:ok, trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    Enum.reduce_while(1..80, :ok, fn _, :ok ->
      job = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == trigger.id))

      if job && job.status == "waiting_approval" do
        {:halt, :ok}
      else
        Process.sleep(25)
        {:cont, :ok}
      end
    end)

    cancel_resp =
      conn(:post, "/api/v1/runs/#{trigger.id}/cancel")
      |> WallyWest.Router.call(@opts)

    assert cancel_resp.status == 200
    body = Jason.decode!(cancel_resp.resp_body)
    assert body["id"] == trigger.id
    assert body["status"] == "cancelled"

    gate = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == trigger.id))
    assert gate.status == "cancelled"

    again =
      conn(:post, "/api/v1/runs/#{trigger.id}/cancel")
      |> WallyWest.Router.call(@opts)

    assert again.status == 409
    assert Jason.decode!(again.resp_body)["error"] == "NOT_CANCELLABLE"
  end

  test "HEAD /health responde 200 com body vazio e HEAD /api/v1/events responde 404 imediato sem travar no SSE" do
    head_health = conn(:head, "/health") |> WallyWest.Router.call(@opts)
    assert head_health.status == 200
    assert head_health.resp_body == ""
    assert get_resp_header(head_health, "x-content-type-options") == ["nosniff"]
    assert [ct] = get_resp_header(head_health, "content-type")
    assert ct =~ "application/json"

    task =
      Task.async(fn ->
        r1 = conn(:head, "/api/v1/events") |> WallyWest.Router.call(@opts)
        r2 = conn(:head, "/api/v1/events/") |> WallyWest.Router.call(@opts)
        {r1, r2}
      end)

    {head_sse, head_sse_slash} = Task.await(task, 1_000)
    assert head_sse.status == 404
    assert head_sse_slash.status == 404
  end

  test "GET /ui/:file serve módulos JS regulares com CSP e no-store, bloqueando symlink, traversal, extensão inválida e serve_ui=false" do
    tmp_ui = Path.join(System.tmp_dir!(), "wally-ui-mods-" <> WallyWest.Ids.new())
    ui_subdir = Path.join(tmp_ui, "ui")
    File.mkdir_p!(ui_subdir)
    File.write!(Path.join(tmp_ui, "index.html"), "<!doctype html><title>Wally West</title>")
    js_body = "window.__wallyModLoaded = true;\n"
    File.write!(Path.join(ui_subdir, "mod.js"), js_body)
    File.write!(Path.join(ui_subdir, "runners-queue_01.js"), "export const ok = 1;\n")
    File.write!(Path.join(ui_subdir, "style.css"), "body{}")
    :ok = File.ln_s("/etc/passwd", Path.join(ui_subdir, "symlink.js"))

    saved_ui_dir = Application.fetch_env(:wally_west, :ui_dir)
    saved_serve_ui = Application.fetch_env(:wally_west, :serve_ui)
    Application.put_env(:wally_west, :ui_dir, tmp_ui)
    Application.put_env(:wally_west, :serve_ui, false)

    on_exit(fn ->
      case saved_ui_dir do
        {:ok, v} -> Application.put_env(:wally_west, :ui_dir, v)
        :error -> Application.delete_env(:wally_west, :ui_dir)
      end

      case saved_serve_ui do
        {:ok, v} -> Application.put_env(:wally_west, :serve_ui, v)
        :error -> Application.put_env(:wally_west, :serve_ui, false)
      end

      File.rm_rf(tmp_ui)
    end)

    # 1. Com serve_ui: false -> 404
    off = conn(:get, "/ui/mod.js") |> WallyWest.Router.call(@opts)
    assert off.status == 404
    assert Jason.decode!(off.resp_body)["error"] == "NOT_FOUND"

    # 2. Com serve_ui: true -> 200 em arquivo regular .js
    Application.put_env(:wally_west, :serve_ui, true)

    ok_resp = conn(:get, "/ui/mod.js") |> WallyWest.Router.call(@opts)
    assert ok_resp.status == 200
    assert ok_resp.resp_body == js_body
    assert [ct] = get_resp_header(ok_resp, "content-type")
    assert ct =~ "text/javascript"
    assert get_resp_header(ok_resp, "cache-control") == ["no-store"]
    assert get_resp_header(ok_resp, "x-content-type-options") == ["nosniff"]
    assert length(get_resp_header(ok_resp, "content-security-policy")) == 1

    head_mod = conn(:head, "/ui/runners-queue_01.js") |> WallyWest.Router.call(@opts)
    assert head_mod.status == 200
    assert head_mod.resp_body == ""

    # 3. Bloqueio de symlink, traversal, extensão inválida, maiúsculas e ausente
    for blocked <- [
          "/ui/symlink.js",
          "/ui/style.css",
          "/ui/mod.mjs",
          "/ui/MOD.js",
          "/ui/..js",
          "/ui/..%2Findex.html",
          "/ui/..%2F..%2Fetc%2Fpasswd",
          "/ui/../../etc/passwd",
          "/ui/missing.js"
        ] do
      denied = conn(:get, blocked) |> WallyWest.Router.call(@opts)
      assert denied.status == 404, "Módulo UI deveria responder 404: #{blocked}"
    end

    # 4. Se o diretório ui/ em si virar symlink -> 404
    File.rm_rf!(ui_subdir)
    :ok = File.ln_s("/tmp", ui_subdir)
    sym_dir_resp = conn(:get, "/ui/mod.js") |> WallyWest.Router.call(@opts)
    assert sym_dir_resp.status == 404
  end

  test "Contract.parse_pipeline suporta runs_on na raiz e no step, preserva definition_hash quando vazio e OpenAPI 3.1.0 congela rotas v0.4.0" do
    base_attrs = %{
      "name" => "runs-on-check",
      "steps" => [
        %{
          "key" => "build",
          "name" => "Build",
          "commands" => ["echo ok"],
          "needs" => []
        }
      ]
    }

    assert {:ok, plain} = WallyWest.Contract.parse_pipeline(base_attrs)
    assert plain.runs_on == []
    assert hd(plain.steps).runs_on == []

    # Pipeline legada sem chave :runs_on nem na raiz nem nos steps deve ter EXATAMENTE o mesmo SHA-256
    legacy_shape =
      plain
      |> Map.delete(:runs_on)
      |> Map.update!(:steps, fn steps -> Enum.map(steps, &Map.delete(&1, :runs_on)) end)

    legacy_hash = WallyWest.Contract.definition_hash(legacy_shape)
    assert WallyWest.Contract.definition_hash(plain) == legacy_hash

    assert {:ok, nil_runs_on} =
             WallyWest.Contract.parse_pipeline(
               base_attrs
               |> Map.put("runs_on", nil)
               |> Map.update!("steps", fn [s] -> [Map.put(s, "runs_on", nil)] end)
             )

    assert nil_runs_on.runs_on == []
    assert hd(nil_runs_on.steps).runs_on == []
    assert WallyWest.Contract.definition_hash(nil_runs_on) == legacy_hash

    assert {:ok, empty_runs_on} =
             WallyWest.Contract.parse_pipeline(
               base_attrs
               |> Map.put("runs_on", [])
               |> Map.update!("steps", fn [s] -> [Map.put(s, "runs_on", [])] end)
             )

    assert WallyWest.Contract.definition_hash(empty_runs_on) == legacy_hash

    # Deduplicação preservando ordem + mudança determinística do definition_hash quando não-vazio
    assert {:ok, with_root_tags} =
             WallyWest.Contract.parse_pipeline(
               Map.put(base_attrs, "runs_on", [
                 "linux",
                 "zone:node-01",
                 "linux",
                 "oci_podman-5.0"
               ])
             )

    assert with_root_tags.runs_on == ["linux", "zone:node-01", "oci_podman-5.0"]
    refute WallyWest.Contract.definition_hash(with_root_tags) == legacy_hash

    assert {:ok, with_step_tags} =
             WallyWest.Contract.parse_pipeline(
               Map.update!(base_attrs, "steps", fn [s] ->
                 [Map.put(s, "runs_on", ["gpu:cuda-12.4", "nvme", "gpu:cuda-12.4"])]
               end)
             )

    assert hd(with_step_tags.steps).runs_on == ["gpu:cuda-12.4", "nvme"]
    refute WallyWest.Contract.definition_hash(with_step_tags) == legacy_hash

    refute WallyWest.Contract.definition_hash(with_step_tags) ==
             WallyWest.Contract.definition_hash(with_root_tags)

    # Validação estrita de runs_on inválido (tipo errado, >16 itens, tag vazia/maiúscula/caractere proibido)
    too_many_tags = Enum.map(1..17, &"tag-#{&1}")

    for invalid_tags <- [
          "linux",
          123,
          false,
          %{},
          [""],
          ["UPPER"],
          ["-starts-with-dash"],
          ["bad/slash"],
          ["bad space"],
          ["trailing\n"],
          [String.duplicate("a", 33)],
          [123],
          too_many_tags
        ] do
      assert {:error, :invalid_runs_on} =
               WallyWest.Contract.parse_pipeline(Map.put(base_attrs, "runs_on", invalid_tags))

      assert {:error, :invalid_runs_on} =
               WallyWest.Contract.parse_pipeline(
                 Map.update!(base_attrs, "steps", fn [s] ->
                   [Map.put(s, "runs_on", invalid_tags)]
                 end)
               )
    end

    http_bad =
      conn(:post, "/api/v1/pipelines", Jason.encode!(Map.put(base_attrs, "runs_on", ["BAD_TAG"])))
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert http_bad.status == 422
    assert Jason.decode!(http_bad.resp_body)["error"] == "INVALID_RUNS_ON"

    # Novos error codes v0.4.0 congelados
    for {atom, code} <- [
          {:invalid_runs_on, "INVALID_RUNS_ON"},
          {:invalid_iam_provider, "INVALID_IAM_PROVIDER"},
          {:iam_probe_failed_before_enforce, "IAM_PROBE_FAILED_BEFORE_ENFORCE"},
          {:token_required_on_url_change, "TOKEN_REQUIRED_ON_URL_CHANGE"},
          {:frontend_mode_locked_by_env, "FRONTEND_MODE_LOCKED_BY_ENV"},
          {:ui_disable_lockout_risk, "UI_DISABLE_LOCKOUT_RISK"},
          {:runner_not_found, "RUNNER_NOT_FOUND"},
          {:runner_busy, "RUNNER_BUSY"},
          {:runner_unauthorized, "RUNNER_UNAUTHORIZED"},
          {:stale_lease, "STALE_LEASE"},
          {:lease_not_found, "LEASE_NOT_FOUND"},
          {:artifact_too_large, "ARTIFACT_TOO_LARGE"},
          {:artifact_sha256_mismatch, "ARTIFACT_SHA256_MISMATCH"}
        ] do
      assert WallyWest.Contract.error_code(atom) == code
    end

    # OpenAPI 3.1.0 expõe runs_on e os 11 paths congelados de v0.4.0
    spec = WallyWest.openapi_spec()
    schemas = spec["components"]["schemas"]
    assert Map.has_key?(schemas["PipelineInput"]["properties"], "runs_on")
    assert Map.has_key?(schemas["Pipeline"]["properties"], "runs_on")
    assert Map.has_key?(schemas["PipelineStep"]["properties"], "runs_on")

    for v040_path <- [
          "/api/v1/integrations/iam",
          "/api/v1/integrations/iam/test",
          "/api/v1/system/ui",
          "/api/v1/runners",
          "/api/v1/runners/{id}",
          "/api/v1/runners/heartbeat",
          "/api/v1/runners/claim",
          "/api/v1/runners/leases/{lease_id}/log",
          "/api/v1/runners/leases/{lease_id}/artifacts/{filename}",
          "/api/v1/runners/leases/{lease_id}/upstream-artifacts/{step_key}/{filename}",
          "/api/v1/runners/leases/{lease_id}/finish"
        ] do
      assert Map.has_key?(spec["paths"], v040_path),
             "OpenAPI 3.1.0 v0.4.0 ausente para path #{v040_path}"
    end
  end
end
