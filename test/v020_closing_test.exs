defmodule WallyWest.V020ClosingTest do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  @opts WallyWest.Router.init([])

  @tracked_envs ~w(
    WALLY_ADMIN_TOKEN
    WALLY_METRICS_TOKEN
    WALLY_CORS_ORIGINS
    WALLY_COOKIE_AUTH_ENABLED
    WALLY_SALUS_ISSUER_URL
    WALLY_SALUS_REQUIRED
  )

  setup do
    wait_for_idle_jobs()

    saved_envs = Map.new(@tracked_envs, fn k -> {k, System.get_env(k)} end)
    Enum.each(@tracked_envs, &System.delete_env/1)

    prev_serve_ui = Application.get_env(:wally_west, :serve_ui)
    prev_oci_runtime = Application.get_env(:wally_west, :oci_runtime)
    prev_allow_loopback = Application.get_env(:wally_west, :allow_loopback_notifications)

    WallyWest.Queue.reset()
    WallyWest.Integrations.reset()
    WallyWest.Capacity.reset()
    WallyWest.Metrics.reset()

    on_exit(fn ->
      wait_for_idle_jobs()

      Enum.each(saved_envs, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      restore_app_env(:serve_ui, prev_serve_ui)
      restore_app_env(:oci_runtime, prev_oci_runtime)
      restore_app_env(:allow_loopback_notifications, prev_allow_loopback)

      WallyWest.Queue.reset()
      WallyWest.Integrations.reset()
      WallyWest.Capacity.reset()
    end)

    :ok
  end

  test "1. Modo Headless (serve_ui: false) bloqueia assets estaticos com 404 JSON e expoe ui_mode + OpenAPI 3.1.0" do
    Application.put_env(:wally_west, :serve_ui, false)

    for ui_path <- [
          "/",
          "/app.js",
          "/app.css",
          "/fonts/IBMPlexSans-Regular.woff2",
          "/docs/img/a.png"
        ] do
      resp = conn(:get, ui_path) |> WallyWest.Router.call(@opts)
      assert resp.status == 404
      assert Jason.decode!(resp.resp_body)["error"] == "NOT_FOUND"
    end

    health_resp = conn(:get, "/health") |> WallyWest.Router.call(@opts)
    assert health_resp.status == 200
    health = Jason.decode!(health_resp.resp_body)
    assert health["status"] == "ok"
    assert health["version"] == "0.9.0"
    assert health["serve_ui"] == false
    assert health["ui_mode"] == "headless"
    assert Map.has_key?(health, "oci_runtime")
    assert health["notifications_configured"] == false

    assert Enum.sort(Map.keys(health["connectors"])) == [
             "azuredevops",
             "bitbucket",
             "github",
             "gitlab"
           ]

    openapi_resp = conn(:get, "/api/v1/openapi.json") |> WallyWest.Router.call(@opts)
    assert openapi_resp.status == 200
    spec = Jason.decode!(openapi_resp.resp_body)
    assert spec["openapi"] == "3.1.0"
    assert spec["x-wally-ui-mode"] == "headless"
    assert spec["info"]["version"] == "0.9.0"

    for expected_path <- [
          "/health",
          "/metrics",
          "/api/v1/openapi.json",
          "/api/v1/events",
          "/api/v1/pipelines",
          "/api/v1/pipelines/{id}/refs",
          "/api/v1/runs",
          "/api/v1/runs/{id}/cancel",
          "/api/v1/jobs",
          "/api/v1/integrations",
          "/api/v1/secrets",
          "/api/v1/notifications",
          "/api/v1/notifications/test",
          "/api/v1/webhooks/{provider}",
          "/api/v1/auth/login",
          "/api/v1/docs"
        ] do
      assert Map.has_key?(spec["paths"], expected_path),
             "OpenAPI ausente para rota #{expected_path}"
    end

    Application.put_env(:wally_west, :serve_ui, true)
    standalone_health = conn(:get, "/health") |> WallyWest.Router.call(@opts) |> decode_json()
    assert standalone_health["serve_ui"] == true
    assert standalone_health["ui_mode"] == "standalone"

    standalone_spec =
      conn(:get, "/api/v1/openapi.json") |> WallyWest.Router.call(@opts) |> decode_json()

    assert standalone_spec["x-wally-ui-mode"] == "standalone"
  end

  test "2. Anti-CSRF S2S/Proxy BFF: Bearer explicito aceita Origin cruzada enquanto local_network/cookie bloqueia com 403" do
    pipeline_payload = %{
      "name" => "adp-proxy-pipe",
      "steps" => [
        %{"key" => "build", "name" => "Build", "commands" => ["echo ok"], "needs" => []}
      ]
    }

    # Sem Bearer (caindo em local_network), Origin: http://localhost:5000 vs Host: 127.0.0.1:8390 -> 403
    blocked =
      json_conn(:post, "/api/v1/pipelines", pipeline_payload)
      |> with_host("127.0.0.1", 8390)
      |> put_req_header("origin", "http://localhost:5000")
      |> put_req_header("sec-fetch-site", "cross-site")
      |> WallyWest.Router.call(@opts)

    assert blocked.status == 403
    assert decode_json(blocked)["error"] == "FORBIDDEN_CROSS_SITE"

    # Com Authorization: Bearer explicito (ex.: Aegis ADP BFF), Origin cruzada passa com 201!
    System.put_env("WALLY_ADMIN_TOKEN", "adp-s2s-bearer-token-2026")

    allowed =
      json_conn(:post, "/api/v1/pipelines", pipeline_payload)
      |> with_host("127.0.0.1", 8390)
      |> put_req_header("origin", "http://localhost:5000")
      |> put_req_header("sec-fetch-site", "cross-site")
      |> put_req_header("authorization", "Bearer adp-s2s-bearer-token-2026")
      |> WallyWest.Router.call(@opts)

    assert allowed.status == 201
    assert decode_json(allowed)["name"] == "adp-proxy-pipe"

    # Com Bearer invalido e Origin cruzada -> 401 UNAUTHORIZED (nao 403)
    bad_bearer =
      json_conn(:post, "/api/v1/pipelines", pipeline_payload)
      |> with_host("127.0.0.1", 8390)
      |> put_req_header("origin", "http://localhost:5000")
      |> put_req_header("authorization", "Bearer wrong-token")
      |> WallyWest.Router.call(@opts)

    assert bad_bearer.status == 401
    assert decode_json(bad_bearer)["error"] == "UNAUTHORIZED"
  end

  test "3. CORS allowlist explicita (WALLY_CORS_ORIGINS) responde 204 no OPTIONS e emite headers apenas para origens autorizadas" do
    # Vazio por padrao -> zero headers CORS
    no_cors =
      conn(:get, "/health")
      |> put_req_header("origin", "http://localhost:5000")
      |> WallyWest.Router.call(@opts)

    assert get_resp_header(no_cors, "access-control-allow-origin") == []

    System.put_env("WALLY_CORS_ORIGINS", "http://localhost:5000, https://adp.example.internal")

    preflight_ok =
      conn(:options, "/api/v1/pipelines")
      |> put_req_header("origin", "http://localhost:5000")
      |> WallyWest.Router.call(@opts)

    assert preflight_ok.status == 204
    assert preflight_ok.resp_body == ""

    assert get_resp_header(preflight_ok, "access-control-allow-origin") == [
             "http://localhost:5000"
           ]

    assert get_resp_header(preflight_ok, "vary") == ["origin"]

    assert [methods] = get_resp_header(preflight_ok, "access-control-allow-methods")
    assert methods =~ "POST"
    assert methods =~ "OPTIONS"

    assert [headers] = get_resp_header(preflight_ok, "access-control-allow-headers")
    assert headers =~ "authorization"
    assert headers =~ "content-type"

    get_ok =
      conn(:get, "/api/v1/pipelines")
      |> put_req_header("origin", "HTTPS://ADP.EXAMPLE.INTERNAL")
      |> WallyWest.Router.call(@opts)

    assert get_ok.status == 200

    assert get_resp_header(get_ok, "access-control-allow-origin") == [
             "HTTPS://ADP.EXAMPLE.INTERNAL"
           ]

    preflight_denied =
      conn(:options, "/api/v1/pipelines")
      |> put_req_header("origin", "https://evil.example")
      |> WallyWest.Router.call(@opts)

    assert preflight_denied.status == 204
    assert get_resp_header(preflight_denied, "access-control-allow-origin") == []

    get_denied =
      conn(:get, "/api/v1/pipelines")
      |> put_req_header("origin", "https://evil.example")
      |> WallyWest.Router.call(@opts)

    assert get_resp_header(get_denied, "access-control-allow-origin") == []
  end

  test "4. WALLY_COOKIE_AUTH_ENABLED=false bloqueia login/logout por cookie com 403 HEADLESS_S2S_ONLY" do
    System.put_env("WALLY_COOKIE_AUTH_ENABLED", "false")

    login_resp =
      json_conn(:post, "/api/v1/auth/login", %{"email" => "a@b.c", "password" => "123"})
      |> WallyWest.Router.call(@opts)

    assert login_resp.status == 403
    assert decode_json(login_resp)["error"] == "HEADLESS_S2S_ONLY"

    logout_resp =
      json_conn(:post, "/api/v1/auth/logout", %{})
      |> WallyWest.Router.call(@opts)

    assert logout_resp.status == 403
    assert decode_json(logout_resp)["error"] == "HEADLESS_S2S_ONLY"
  end

  test "5. Runtime OCI image: tem paridade completa de workspace, $WALLY_ARTIFACTS, paths: e download HTTP" do
    fake_dir = Path.join(System.tmp_dir!(), "wally-fake-oci-" <> WallyWest.Ids.new())
    File.mkdir_p!(fake_dir)
    fake_podman = Path.join(fake_dir, "podman")

    script_content = """
    #!/bin/sh
    set -eu
    if [ "$1" = "stop" ] || [ "$1" = "rm" ]; then
      exit 0
    fi
    case "$*" in
      *OCI_VAULT_SUPER_SECRET_999*)
        echo "SECRET LEAKED IN ARGV" >&2
        exit 92
        ;;
    esac
    if [ "${WALLY_ARTIFACTS:-}" != "/wally-artifacts" ]; then
      echo "MISSING_WALLY_ARTIFACTS_ENV" >&2
      exit 91
    fi
    HOST_WS=""
    HOST_ART=""
    CMD_SCRIPT=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        -v)
          case "$2" in
            *:/workspace) HOST_WS="${2%:/workspace}" ;;
            *:/wally-artifacts) HOST_ART="${2%:/wally-artifacts}" ;;
          esac
          shift 2
          ;;
        sh)
          if [ "${2:-}" = "-c" ]; then
            CMD_SCRIPT="$3"
            break
          fi
          shift 1
          ;;
        *)
          shift 1
          ;;
      esac
    done
    if [ -z "$HOST_WS" ] || [ -z "$HOST_ART" ]; then
      echo "MISSING_MOUNTS" >&2
      exit 93
    fi
    export WALLY_ARTIFACTS="$HOST_ART"
    cd "$HOST_WS"
    exec sh -c "$CMD_SCRIPT"
    """

    File.write!(fake_podman, script_content)
    File.chmod!(fake_podman, 0o755)
    on_exit(fn -> File.rm_rf(fake_dir) end)

    Application.put_env(:wally_west, :oci_runtime, fake_podman)
    assert WallyWest.Sandbox.oci_runtime_name() == "podman"

    # Rejeita imagem contendo '..' com INVALID_IMAGE
    bad_img =
      WallyWest.Sandbox.run(%{
        commands: ["echo nope"],
        image: "registry.local/app/../evil:1.0",
        timeout_seconds: 10,
        source: nil
      })

    assert bad_img.status == "failed"
    assert bad_img.error == "INVALID_IMAGE"

    {:ok, _} = WallyWest.put_secret("OCI_SECRET", "OCI_VAULT_SUPER_SECRET_999")

    {:ok, pipeline} =
      WallyWest.create_pipeline(%{
        "name" => "oci-artifacts-dag",
        "steps" => [
          %{
            "key" => "step1",
            "name" => "Step 1 Produce",
            "image" => "alpine:3.21",
            "commands" => [
              "printf 'oci-bundle-ok' > bundle.txt",
              "echo \"tok=$OCI_SECRET\"",
              "mkdir -p \"$WALLY_ARTIFACTS/shared\" && printf 'direct-stage' > \"$WALLY_ARTIFACTS/shared/note.txt\""
            ],
            "paths" => ["bundle.txt"],
            "needs" => []
          },
          %{
            "key" => "step2",
            "name" => "Step 2 Consume",
            "image" => "alpine:3.21",
            "commands" => [
              "cat \"$WALLY_ARTIFACTS/step1/bundle.txt\" > combined.txt",
              "printf '+' >> combined.txt",
              "cat \"$WALLY_ARTIFACTS/shared/note.txt\" >> combined.txt"
            ],
            "paths" => ["combined.txt"],
            "needs" => ["step1"]
          }
        ]
      })

    {:ok, trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    jobs = wait_for_run_terminal(trigger.id, 2)
    step1_job = Enum.find(jobs, &(&1.step_key == "step1"))
    step2_job = Enum.find(jobs, &(&1.step_key == "step2"))

    assert step1_job.status == "succeeded"
    assert step1_job.log =~ "[artefato] bundle.txt arquivado"
    assert step1_job.log =~ "[redacted]"
    refute step1_job.log =~ "OCI_VAULT_SUPER_SECRET_999"

    assert step2_job.status == "succeeded"
    assert step2_job.log =~ "[artefato] combined.txt arquivado"

    dl1 =
      conn(:get, "/api/v1/jobs/#{step1_job.id}/artifacts/bundle.txt")
      |> WallyWest.Router.call(@opts)

    assert dl1.status == 200
    assert dl1.resp_body == "oci-bundle-ok"

    dl2 =
      conn(:get, "/api/v1/jobs/#{step2_job.id}/artifacts/combined.txt")
      |> WallyWest.Router.call(@opts)

    assert dl2.status == 200
    assert dl2.resp_body == "oci-bundle-ok+direct-stage"
  end

  test "6. GET /metrics expoe contadores :telemetry de baixa cardinalidade e respeita WALLY_METRICS_TOKEN" do
    Application.put_env(:wally_west, :serve_ui, false)
    WallyWest.Metrics.reset()

    {:ok, pipeline} =
      WallyWest.create_pipeline(%{
        "name" => "metrics-pipe",
        "steps" => [
          %{"key" => "s1", "name" => "S1", "commands" => ["echo metrics-ok"], "needs" => []}
        ]
      })

    {:ok, trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})
    _jobs = wait_for_run_terminal(trigger.id, 1)

    open_resp = conn(:get, "/metrics") |> WallyWest.Router.call(@opts)
    assert open_resp.status == 200

    assert [ct] = get_resp_header(open_resp, "content-type")
    assert ct =~ "text/plain; version=0.0.4"

    body = open_resp.resp_body
    assert body =~ ~s(wally_build_info{version="0.9.0",ui_mode="headless",)
    assert Regex.match?(~r/wally_job_events_total\{event="enqueue"\}\s+[1-9]\d*/, body)
    assert Regex.match?(~r/wally_job_events_total\{event="start"\}\s+[1-9]\d*/, body)
    assert Regex.match?(~r/wally_job_events_total\{event="finish"\}\s+[1-9]\d*/, body)
    assert Regex.match?(~r/wally_job_duration_milliseconds_count\s+[1-9]\d*/, body)
    assert Regex.match?(~r/wally_store_operations_total\{op="write"\}\s+[1-9]\d*/, body)
    assert body =~ ~s(wally_notifications_sent_total{result="ok"})

    # Ativa guarda WALLY_METRICS_TOKEN
    System.put_env("WALLY_METRICS_TOKEN", "prom-scrape-secret-888")

    unauth = conn(:get, "/metrics") |> WallyWest.Router.call(@opts)
    assert unauth.status == 401
    assert decode_json(unauth)["error"] == "UNAUTHORIZED"

    wrong =
      conn(:get, "/metrics")
      |> put_req_header("authorization", "Bearer wrong-metrics-token")
      |> WallyWest.Router.call(@opts)

    assert wrong.status == 401

    authed =
      conn(:get, "/metrics")
      |> put_req_header("authorization", "Bearer prom-scrape-secret-888")
      |> WallyWest.Router.call(@opts)

    assert authed.status == 200
    assert authed.resp_body =~ "wally_up 1"
  end

  test "7. WallyWest.Notifications: cofre AEAD sem vazamento, bloqueio Anti-SSRF e entrega HMAC verificada" do
    # Por padrao, loopback, IMDS e portas internas Salus (8460..8463) sao bloqueados
    Application.put_env(:wally_west, :allow_loopback_notifications, false)

    for blocked_url <- [
          "http://127.0.0.1:9999/hook",
          "http://localhost:9000/hook",
          "http://169.254.169.254/latest/meta-data/",
          "http://10.20.30.40:8460/salus-internal",
          "http://10.20.30.40:8463/salus-internal"
        ] do
      resp =
        json_conn(:put, "/api/v1/notifications", %{"url" => blocked_url})
        |> WallyWest.Router.call(@opts)

      assert resp.status == 422, "Esperava bloqueio SSRF para #{blocked_url}"
      assert decode_json(resp)["error"] == "SSRF_BLOCKED_HOST"
    end

    # Habilita loopback apenas para o receptor HTTP efemero do teste (IMDS e :8460 continuam bloqueados!)
    Application.put_env(:wally_west, :allow_loopback_notifications, true)

    assert (json_conn(:put, "/api/v1/notifications", %{
              "url" => "http://169.254.169.254/latest/meta-data"
            })
            |> WallyWest.Router.call(@opts)).status == 422

    assert (json_conn(:put, "/api/v1/notifications", %{
              "url" => "http://127.0.0.1:8460/hook"
            })
            |> WallyWest.Router.call(@opts)).status == 422

    {port, stop_server} = start_ephemeral_webhook_receiver(self())
    on_exit(stop_server)

    target_url = "http://127.0.0.1:#{port}/hooks/wally-secret-path?env=ci"
    signing_secret = "hmac-super-secret-notif-key-2026"

    put_resp =
      json_conn(:put, "/api/v1/notifications", %{
        "url" => target_url,
        "secret" => signing_secret,
        "kind" => "webhook",
        "events" => ["job.failed", "job.waiting_approval", "job.succeeded"],
        "enabled" => true
      })
      |> WallyWest.Router.call(@opts)

    assert put_resp.status == 200
    meta = decode_json(put_resp)
    assert meta["configured"] == true
    assert meta["enabled"] == true
    assert meta["kind"] == "webhook"
    assert meta["target_host"] == "127.0.0.1"
    assert byte_size(meta["url_sha256_prefix"]) == 8
    assert meta["signing_secret_configured"] == true
    assert byte_size(meta["signing_secret_sha256_prefix"]) == 8
    refute Map.has_key?(meta, "url")
    refute Map.has_key?(meta, "secret")
    refute put_resp.resp_body =~ "wally-secret-path"
    refute put_resp.resp_body =~ signing_secret

    # Binario DETS no disco nao contem URL nem segredo em texto claro
    raw_dets = File.read!(WallyWest.Integrations.store_path())
    refute :binary.match(raw_dets, "wally-secret-path") != :nomatch
    refute :binary.match(raw_dets, signing_secret) != :nomatch

    get_resp = conn(:get, "/api/v1/notifications") |> WallyWest.Router.call(@opts)
    assert get_resp.status == 200
    refute get_resp.resp_body =~ "wally-secret-path"
    refute get_resp.resp_body =~ signing_secret

    # Health reflete notifications_configured: true
    assert (conn(:get, "/health")
            |> WallyWest.Router.call(@opts)
            |> decode_json())[
             "notifications_configured"
           ] == true

    # Entrega sincrona de teste com verificacao HMAC-SHA256 real
    test_resp =
      json_conn(:post, "/api/v1/notifications/test", %{})
      |> WallyWest.Router.call(@opts)

    assert test_resp.status == 200
    assert decode_json(test_resp) == %{"ok" => true, "status_code" => 200}

    assert_receive {:webhook_received, "POST", "/hooks/wally-secret-path?env=ci", headers,
                    raw_body},
                   2_000

    assert headers["x-wally-event"] == "notification.test"

    expected_sig =
      "sha256=" <> WallyWest.Notifications.hmac_sha256_hex(signing_secret, raw_body)

    assert headers["x-wally-signature-256"] == expected_sig
    assert Jason.decode!(raw_body)["event"] == "notification.test"

    # Disparo real de pipeline com waiting_approval -> reject (failed)
    {:ok, pipe} =
      WallyWest.create_pipeline(%{
        "name" => "notif-gate-pipe",
        "steps" => [
          %{
            "key" => "gate",
            "name" => "Gate",
            "approval" => true,
            "commands" => [],
            "needs" => []
          }
        ]
      })

    {:ok, _trig} = WallyWest.create_trigger(pipe.id, %{"kind" => "manual"})

    assert_receive {:webhook_received, "POST", _, wait_headers, wait_body}, 2_000
    assert wait_headers["x-wally-event"] == "job.waiting_approval"

    assert wait_headers["x-wally-signature-256"] ==
             "sha256=" <> WallyWest.Notifications.hmac_sha256_hex(signing_secret, wait_body)

    gate_job_id = Jason.decode!(wait_body)["job"]["id"]

    rej_resp =
      json_conn(:post, "/api/v1/jobs/#{gate_job_id}/reject", %{"actor" => "secops"})
      |> WallyWest.Router.call(@opts)

    assert rej_resp.status == 200

    assert_receive {:webhook_received, "POST", _, fail_headers, fail_body}, 2_000
    assert fail_headers["x-wally-event"] == "job.failed"
    assert Jason.decode!(fail_body)["job"]["error"] == "GATE_REJECTED"

    # Formatos Discord e Slack
    discord_payload =
      WallyWest.Notifications.build_payload(
        "discord",
        "job.failed",
        %{id: "j1", step_key: "s1", status: "failed"},
        "pipe-a"
      )

    assert hd(discord_payload["embeds"])["color"] == 15_158_332

    slack_payload =
      WallyWest.Notifications.build_payload(
        "slack",
        "job.succeeded",
        %{id: "j2", step_key: "s2", status: "succeeded"},
        "pipe-b"
      )

    assert slack_payload["text"] =~ "job.succeeded"

    # DELETE limpa configuracao
    del_resp = conn(:delete, "/api/v1/notifications") |> WallyWest.Router.call(@opts)
    assert del_resp.status == 200
    assert decode_json(del_resp)["configured"] == false
  end

  # --- Helpers ---

  defp json_conn(method, path, body) do
    conn(method, path, Jason.encode!(body))
    |> put_req_header("content-type", "application/json")
  end

  defp with_host(%Plug.Conn{} = conn, host, port) do
    %Plug.Conn{
      conn
      | host: host,
        port: port,
        req_headers: [{"host", "#{host}:#{port}"} | conn.req_headers]
    }
  end

  defp decode_json(conn), do: Jason.decode!(conn.resp_body)

  defp restore_app_env(key, nil), do: Application.delete_env(:wally_west, key)
  defp restore_app_env(key, val), do: Application.put_env(:wally_west, key, val)

  defp wait_for_idle_jobs do
    Enum.reduce_while(1..150, :ok, fn _, :ok ->
      if DynamicSupervisor.count_children(WallyWest.JobSupervisor).active == 0 do
        {:halt, :ok}
      else
        Process.sleep(15)
        {:cont, :ok}
      end
    end)
  end

  defp wait_for_run_terminal(trigger_id, expected_count) do
    Enum.reduce_while(1..250, [], fn _, _acc ->
      jobs =
        WallyWest.list_jobs()
        |> Enum.filter(&(&1.trigger_id == trigger_id))

      if length(jobs) >= expected_count and
           Enum.all?(jobs, &(&1.status in ["succeeded", "failed", "cancelled"])) and
           DynamicSupervisor.count_children(WallyWest.JobSupervisor).active == 0 do
        {:halt, jobs}
      else
        Process.sleep(20)
        {:cont, jobs}
      end
    end)
  end

  defp start_ephemeral_webhook_receiver(test_pid) do
    {:ok, listen_sock} =
      :gen_tcp.listen(0, [
        :binary,
        packet: :raw,
        active: false,
        reuseaddr: true,
        ip: {127, 0, 0, 1}
      ])

    {:ok, port} = :inet.port(listen_sock)

    acceptor =
      spawn(fn ->
        accept_loop(listen_sock, test_pid)
      end)

    stop_fun = fn ->
      _ = :gen_tcp.close(listen_sock)
      if Process.alive?(acceptor), do: Process.exit(acceptor, :kill)
    end

    {port, stop_fun}
  end

  defp accept_loop(listen_sock, test_pid) do
    case :gen_tcp.accept(listen_sock) do
      {:ok, sock} ->
        spawn(fn -> handle_http_client(sock, test_pid) end)
        accept_loop(listen_sock, test_pid)

      {:error, _} ->
        :ok
    end
  end

  defp handle_http_client(sock, test_pid) do
    {header_block, rest} = read_until_headers(sock, "")
    [req_line | header_lines] = String.split(header_block, "\r\n", trim: true)
    [method, target | _] = String.split(req_line, " ", trim: true)

    headers =
      Enum.reduce(header_lines, %{}, fn line, acc ->
        case String.split(line, ":", parts: 2) do
          [k, v] -> Map.put(acc, String.downcase(String.trim(k)), String.trim(v))
          _ -> acc
        end
      end)

    content_len =
      case Integer.parse(Map.get(headers, "content-length", "0")) do
        {n, _} when n >= 0 -> n
        _ -> 0
      end

    body = read_exact_body(sock, rest, content_len)
    send(test_pid, {:webhook_received, method, target, headers, body})

    resp =
      "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 11\r\nConnection: close\r\n\r\n{\"ok\":true}"

    _ = :gen_tcp.send(sock, resp)
    _ = :gen_tcp.close(sock)
  end

  defp read_until_headers(sock, acc) do
    case :binary.split(acc, "\r\n\r\n") do
      [head, tail] ->
        {head, tail}

      [_incomplete] ->
        case :gen_tcp.recv(sock, 0, 3_000) do
          {:ok, chunk} -> read_until_headers(sock, acc <> chunk)
          {:error, _} -> {acc, ""}
        end
    end
  end

  defp read_exact_body(_sock, acc, needed) when byte_size(acc) >= needed do
    binary_part(acc, 0, needed)
  end

  defp read_exact_body(sock, acc, needed) do
    case :gen_tcp.recv(sock, needed - byte_size(acc), 3_000) do
      {:ok, chunk} -> read_exact_body(sock, acc <> chunk, needed)
      {:error, _} -> acc
    end
  end
end
