defmodule WallyWest.Onda1aDevopsSreTest do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  @opts WallyWest.Router.init([])
  @sha_1 "1111111111111111111111111111111111111111"
  @sha_2 "2222222222222222222222222222222222222222"
  @sha_3 "3333333333333333333333333333333333333333"

  @env_vars ~w(
    WALLY_ADMIN_TOKEN
    WALLY_MASTER_KEY
    WALLY_MASTER_KEY_PREVIOUS
    WALLY_WORK_DIR
    WALLY_HOST_WORK_DIR
    WALLY_GITHUB_URL
    WALLY_GITHUB_TOKEN
    WALLY_GITHUB_STATUS_TOKEN
    WALLY_GITHUB_WEBHOOK_SECRET
    WALLY_GITLAB_URL
    WALLY_GITLAB_TOKEN
    WALLY_GITLAB_WEBHOOK_SECRET
    WALLY_SCM_POLL_SECONDS
    DOCKER_HOST
    DOCKER_TLS_VERIFY
    DOCKER_CERT_PATH
    DOCKER_CONFIG
    DOCKER_PASSWORD
    CONTAINER_HOST
    CONTAINERS_CONF
    PODMAN_URL
  )

  @app_keys [
    :oci_runtime,
    :work_dir,
    :host_work_dir,
    :github_http_fun,
    :gitlab_http_fun,
    :github_status_http_fun,
    :ssrf_dns_resolver,
    :store_path,
    :integrations_store_path,
    :runners_store_path
  ]

  setup do
    wait_for_idle_jobs()
    saved_env = Map.new(@env_vars, &{&1, System.get_env(&1)})
    saved_app = Map.new(@app_keys, &{&1, Application.fetch_env(:wally_west, &1)})

    Enum.each(@env_vars, &System.delete_env/1)
    Application.delete_env(:wally_west, :github_http_fun)
    Application.delete_env(:wally_west, :gitlab_http_fun)
    Application.delete_env(:wally_west, :github_status_http_fun)
    Application.delete_env(:wally_west, :work_dir)
    Application.delete_env(:wally_west, :host_work_dir)

    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()
    WallyWest.Integrations.reset()
    WallyWest.CommitStatus.reset()
    if Process.whereis(WallyWest.ScmPoller), do: WallyWest.ScmPoller.reset()

    on_exit(fn ->
      wait_for_idle_jobs()

      Enum.each(saved_env, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      Enum.each(saved_app, fn
        {k, :error} -> Application.delete_env(:wally_west, k)
        {k, {:ok, v}} -> Application.put_env(:wally_west, k, v)
      end)

      _ = GenServer.call(WallyWest.Runners, :reload)
      if Process.whereis(WallyWest.ScmPoller), do: WallyWest.ScmPoller.reset()
      WallyWest.CommitStatus.reset()
      WallyWest.Integrations.reset()
      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
    end)

    :ok
  end

  test "1. Shell POSIX unificado (exec e oci): variáveis locais, export, cd, if multilinha e índice exato de falha" do
    exec_ok =
      WallyWest.Sandbox.run(%{
        commands: [
          "LOCAL_VAR='persistiu-no-mesmo-sh'",
          "export EXPORTED_VAR='exportado'",
          "mkdir -p sub/nested && cd sub/nested",
          "if [ \"$LOCAL_VAR\" = 'persistiu-no-mesmo-sh' ]; then\n  printf '%s:%s:%s\\n' \"$LOCAL_VAR\" \"$EXPORTED_VAR\" \"$(basename \"$PWD\")\"\nfi"
        ],
        timeout_seconds: 15,
        source: nil
      })

    assert exec_ok.status == "succeeded"
    assert exec_ok.log =~ "[cmd 1/4] $ LOCAL_VAR='persistiu-no-mesmo-sh'"
    assert exec_ok.log =~ "[cmd 3/4] $ mkdir -p sub/nested && cd sub/nested"
    assert exec_ok.log =~ "persistiu-no-mesmo-sh:exportado:nested"

    exec_fail =
      WallyWest.Sandbox.run(%{
        commands: [
          "STEP_STATE=ok",
          "test \"$STEP_STATE\" = ok && exit 23",
          "echo NAO_DEVE_RODAR"
        ],
        timeout_seconds: 15,
        source: nil
      })

    assert exec_fail.status == "failed"
    assert exec_fail.exit_code == 23
    assert exec_fail.log =~ "[cmd 1/3] $"
    assert exec_fail.log =~ "[cmd 2/3] $"
    refute exec_fail.log =~ "NAO_DEVE_RODAR"
    assert exec_fail.log =~ ~r/\[erro\] comando 2\/3 falhou com exit_code=23 \(\d+ms\)/

    # Paridade 100% no modo OCI via fake_podman
    fake_dir = Path.join(System.tmp_dir!(), "wally-onda1a-oci-" <> WallyWest.Ids.new())
    File.mkdir_p!(fake_dir)
    on_exit(fn -> File.rm_rf(fake_dir) end)
    fake_podman = write_fake_podman!(fake_dir)
    Application.put_env(:wally_west, :oci_runtime, fake_podman)

    oci_ok =
      WallyWest.Sandbox.run(%{
        image: "alpine:3.21",
        commands: [
          "BUNDLE=\"$WALLY_ARTIFACTS/app.tar\"",
          "printf 'payload' > \"$BUNDLE\"",
          "if test -s \"$BUNDLE\"; then\n  echo \"OCI_BUNDLE_OK=$(cat \"$BUNDLE\")\"\nfi"
        ],
        timeout_seconds: 15,
        source: nil
      })

    assert oci_ok.status == "succeeded"
    assert oci_ok.log =~ "[cmd 1/3] $"
    assert oci_ok.log =~ "[cmd 3/3] $"
    assert oci_ok.log =~ "OCI_BUNDLE_OK=payload"
  end

  test "2. WALLY_WORK_DIR + WALLY_HOST_WORK_DIR (DooD) + oci_runtime honesto (DOCKER_HOST / socket)" do
    custom_work = Path.join(System.tmp_dir!(), "wally-custom-work-" <> WallyWest.Ids.new())
    mounts_dump = Path.join(System.tmp_dir!(), "wally-mounts-" <> WallyWest.Ids.new())

    on_exit(fn ->
      File.rm_rf(custom_work)
      File.rm_rf(mounts_dump)
    end)

    System.put_env("WALLY_WORK_DIR", custom_work)
    System.put_env("WALLY_HOST_WORK_DIR", "/srv/host-dood-work")

    assert WallyWest.Sandbox.work_dir() == Path.expand(custom_work)

    assert WallyWest.Sandbox.host_bind_path(Path.join(custom_work, "wally-work-123")) ==
             "/srv/host-dood-work/wally-work-123"

    assert {:ok, plan} =
             WallyWest.Scm.checkout_plan(
               %{provider: "github", repo: "acme/app", revision: "main"},
               %{"WALLY_GITHUB_TOKEN" => "ghp-work-dir-token"},
               ["echo hi"],
               15
             )

    assert String.starts_with?(plan.workdir, Path.expand(custom_work) <> "/")
    assert plan.step_argv == [["sh", "-c", "echo hi"]]

    assert {:ok, session} =
             WallyWest.SecretFiles.materialize([
               %{name: "DEPLOY_CERT", value: "cert-body-1234", type: "file"}
             ])

    assert String.starts_with?(session.dir, Path.expand(custom_work) <> "/")
    [flag, mount_spec] = WallyWest.SecretFiles.mount_args(session)
    assert flag == "-v"
    assert String.starts_with?(mount_spec, "/srv/host-dood-work/wally-secrets-")
    assert String.ends_with?(mount_spec, ":/wally-secrets:ro")
    WallyWest.SecretFiles.cleanup(session)

    # docker_daemon_reachable?/1 valida tcp:// e unix:// de forma honesta
    assert WallyWest.Sandbox.docker_daemon_reachable?(%{"DOCKER_HOST" => "tcp://wally-dind:2375"})
    refute WallyWest.Sandbox.docker_daemon_reachable?(%{"DOCKER_HOST" => "tcp://"})

    fake_sock = Path.join(custom_work, "fake-docker.sock")
    File.write!(fake_sock, "")

    assert WallyWest.Sandbox.docker_daemon_reachable?(%{
             "DOCKER_HOST" => "unix://#{fake_sock}"
           })

    refute WallyWest.Sandbox.docker_daemon_reachable?(%{
             "DOCKER_HOST" => "unix://#{custom_work}/inexistente.sock"
           })
  end

  test "3. Precedência env (pipeline.env < step.env < trigger.env/parameters < vault secrets) e invariância de definition_hash" do
    base = %{
      "name" => "env-precedence",
      "steps" => [
        %{
          "key" => "probe",
          "name" => "Probe",
          "commands" => [
            "printf 'A=%s B=%s C=%s D=%s\\n' \"$VAR_A\" \"$VAR_B\" \"$VAR_C\" \"$VAR_D\""
          ],
          "needs" => []
        }
      ]
    }

    assert {:ok, parsed_plain} = WallyWest.Contract.parse_pipeline(base)

    assert {:ok, parsed_empty} =
             WallyWest.Contract.parse_pipeline(
               base
               |> Map.put("$schema", "https://wally-west.local/schema/wally.schema.json")
               |> Map.put("env", %{})
               |> Map.update!("steps", fn [s] -> [Map.put(s, "env", %{})] end)
             )

    assert WallyWest.Contract.definition_hash(parsed_plain) ==
             WallyWest.Contract.definition_hash(parsed_empty)

    with_env_attrs =
      base
      |> Map.put("env", %{
        "VAR_A" => "from_pipeline",
        "VAR_B" => "from_pipeline",
        "VAR_C" => "from_pipeline",
        "VAR_D" => "from_pipeline"
      })
      |> Map.update!("steps", fn [s] ->
        [
          Map.put(s, "env", %{
            "VAR_B" => "from_step",
            "VAR_C" => "from_step",
            "VAR_D" => "from_step"
          })
        ]
      end)

    assert {:ok, pipeline} = WallyWest.create_pipeline(with_env_attrs)

    refute pipeline.definition_hash == WallyWest.Contract.definition_hash(parsed_plain)

    # Chaves reservadas em env são bloqueadas com 422 INVALID_ENV
    assert {:error, :invalid_env} =
             WallyWest.Contract.parse_pipeline(
               Map.put(base, "env", %{"LD_PRELOAD" => "/tmp/evil.so"})
             )

    assert {:ok, _} = WallyWest.put_secret("VAR_D", "from_vault_secret_777")

    # Disparo omitindo "kind" assume "manual" por padrão!
    trig_resp =
      json_conn(:post, "/api/v1/pipelines/#{pipeline.id}/triggers", %{
        "env" => %{"VAR_C" => "from_trigger", "VAR_D" => "attempt_override_secret"}
      })
      |> WallyWest.Router.call(@opts)

    assert trig_resp.status == 201
    trig_body = decode_json(trig_resp)
    assert trig_body["kind"] == "manual"

    [job] = wait_for_run_terminal(trig_body["id"], 1)
    assert job.status == "succeeded"
    assert job.log =~ "A=from_pipeline B=from_step C=from_trigger D=[redacted]"
    refute job.log =~ "from_vault_secret_777"
  end

  test "4. Queue.write_trigger em webhook sobrescreve revision apenas nos steps do mesmo (provider, repo)" do
    {:ok, pipeline} =
      WallyWest.create_pipeline(%{
        "name" => "multi-repo-checkout",
        "branches" => ["main"],
        "steps" => [
          %{
            "key" => "app",
            "name" => "App Repo",
            "commands" => ["echo app"],
            "needs" => [],
            "source" => %{
              "provider" => "github",
              "repo" => "acme/service-a.git",
              "revision" => "main"
            }
          },
          %{
            "key" => "tooling",
            "name" => "Shared Tooling Repo",
            "commands" => ["echo tools"],
            "needs" => ["app"],
            "source" => %{
              "provider" => "github",
              "repo" => "acme/platform-tools",
              "revision" => "v2.1.0"
            }
          }
        ]
      })

    payload = %{
      "ref" => "refs/heads/main",
      "after" => @sha_1,
      "repository" => %{"full_name" => "acme/service-a"}
    }

    assert {:ok, trigger} = WallyWest.ingest_webhook("github", pipeline.id, payload)
    stored = WallyWest.Queue.get_trigger(trigger.id)
    [app_step, tooling_step] = stored.steps

    assert app_step.source.revision == @sha_1
    assert tooling_step.source.revision == "v2.1.0"
  end

  test "5. DETS Fail-Closed init/1, /health dets_ok+s3_enabled, /ready 200 vs 503, Hot-Backup .tgz 0600 e Rekey WALLY_MASTER_KEY_PREVIOUS" do
    # 5a. Fail-closed init/1 quando store_path aponta para diretório (erro real de abertura DETS)
    bad_dir = Path.join(System.tmp_dir!(), "wally-bad-dets-dir-" <> WallyWest.Ids.new())
    File.mkdir_p!(bad_dir)
    on_exit(fn -> File.rm_rf(bad_dir) end)

    # Verifica /health e /ready saudáveis (200)
    health = conn(:get, "/health") |> WallyWest.Router.call(@opts) |> decode_json(200)
    assert health["dets_ok"] == true
    assert is_boolean(health["s3_enabled"])

    ready_ok = conn(:get, "/ready") |> WallyWest.Router.call(@opts) |> decode_json(200)
    assert ready_ok["status"] == "ready"
    assert ready_ok["dets_ok"] == true
    assert ready_ok["processes_ok"] == true

    ready_v1_ok =
      conn(:get, "/api/v1/ready") |> WallyWest.Router.call(@opts) |> decode_json(200)

    assert ready_v1_ok["status"] == "ready"

    # Quando um DETS falha/fecha inesperadamente, /health sinaliza dets_ok=false e /ready devolve 503 SERVICE_UNAVAILABLE
    orig_runners_store = Application.get_env(:wally_west, :runners_store_path)
    Application.put_env(:wally_west, :runners_store_path, bad_dir)
    assert {:error, _} = GenServer.call(WallyWest.Runners, :reload)

    health_deg = conn(:get, "/health") |> WallyWest.Router.call(@opts) |> decode_json(200)
    assert health_deg["dets_ok"] == false

    ready_deg = conn(:get, "/ready") |> WallyWest.Router.call(@opts) |> decode_json(503)
    assert ready_deg["status"] == "not_ready"
    assert ready_deg["dets_ok"] == false
    assert ready_deg["dets"]["runners"] == false
    assert ready_deg["error"] == "SERVICE_UNAVAILABLE"

    ready_v1_deg =
      conn(:get, "/api/v1/ready") |> WallyWest.Router.call(@opts) |> decode_json(503)

    assert ready_v1_deg["status"] == "not_ready"

    Application.put_env(:wally_west, :runners_store_path, orig_runners_store)
    assert :ok = GenServer.call(WallyWest.Runners, :reload)
    ready_rec = conn(:get, "/ready") |> WallyWest.Router.call(@opts) |> decode_json(200)
    assert ready_rec["dets_ok"] == true

    # 5b. Rotação WALLY_MASTER_KEY_PREVIOUS -> WALLY_MASTER_KEY + POST /api/v1/system/vault/rekey
    old_key = String.duplicate("a1", 32)
    new_key = String.duplicate("b2", 32)
    System.put_env("WALLY_MASTER_KEY", old_key)
    System.put_env("WALLY_ADMIN_TOKEN", "admin-sre-token-123456")

    assert {:ok, _} =
             WallyWest.put_integration("github", %{
               "token" => "ghp_rotate_token_987654",
               "webhook_secret" => "whsec_rotate_123456"
             })

    assert {:ok, _} =
             WallyWest.put_secret("ROTATED_SSH", "-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n", %{
               "type" => "ssh_key",
               "known_hosts" => "github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI"
             })

    # Simula troca de chave no boot: nova chave em WALLY_MASTER_KEY e antiga em WALLY_MASTER_KEY_PREVIOUS
    System.put_env("WALLY_MASTER_KEY", new_key)
    System.put_env("WALLY_MASTER_KEY_PREVIOUS", old_key)

    # Leitura funciona imediatamente via fallback AEAD de WALLY_MASTER_KEY_PREVIOUS
    assert {:ok, "https://github.com", "ghp_rotate_token_987654"} =
             WallyWest.Integrations.resolve_scm_credentials("github")

    # Executa rekey via HTTP
    rekey_resp =
      json_conn(:post, "/api/v1/system/vault/rekey", %{})
      |> put_req_header("authorization", "Bearer admin-sre-token-123456")
      |> WallyWest.Router.call(@opts)
      |> decode_json(200)

    assert rekey_resp["status"] == "ok"
    assert rekey_resp["rekeyed_records"] >= 2
    assert rekey_resp["rekeyed_envelopes"] >= 3

    # Remove WALLY_MASTER_KEY_PREVIOUS e recarrega do DETS: tudo decifra 100% com a chave nova!
    System.delete_env("WALLY_MASTER_KEY_PREVIOUS")
    assert :ok = WallyWest.Integrations.wipe_memory()
    assert :ok = WallyWest.Integrations.reload()

    assert {:ok, "https://github.com", "ghp_rotate_token_987654"} =
             WallyWest.Integrations.resolve_scm_credentials("github")

    recs = WallyWest.secret_records_for(%{pipeline_id: nil, branch: "main"})
    ssh_rec = Enum.find(recs, &(&1.name == "ROTATED_SSH"))
    assert ssh_rec.type == "ssh_key"
    assert ssh_rec.known_hosts =~ "ssh-ed25519"

    # Se trocar para uma terceira chave SEM fornecer PREVIOUS válida, rekey aborta fail-closed sem corromper DETS
    wrong_key = String.duplicate("c3", 32)
    System.put_env("WALLY_MASTER_KEY", wrong_key)

    fail_rekey =
      json_conn(:post, "/api/v1/system/vault/rekey", %{})
      |> put_req_header("authorization", "Bearer admin-sre-token-123456")
      |> WallyWest.Router.call(@opts)
      |> decode_json(422)

    assert fail_rekey["error"] == "REKEY_DECRYPT_FAILED"
    assert is_binary(fail_rekey["detail"])

    System.put_env("WALLY_MASTER_KEY", new_key)

    assert {:ok, "https://github.com", "ghp_rotate_token_987654"} =
             WallyWest.Integrations.resolve_scm_credentials("github")

    # 5c. Hot-Backup .tgz (JSON metadata + ?download=true stream com x-wally-sha256)
    backup_meta =
      json_conn(:post, "/api/v1/system/backup", %{})
      |> put_req_header("authorization", "Bearer admin-sre-token-123456")
      |> WallyWest.Router.call(@opts)
      |> decode_json(200)

    on_exit(fn -> File.rm_rf(backup_meta["path"]) end)
    assert backup_meta["status"] == "ok"
    assert File.regular?(backup_meta["path"])
    assert Bitwise.band(File.stat!(backup_meta["path"]).mode, 0o777) == 0o600

    for expected_entry <- [
          "wally-west.dets",
          "wally-integrations.dets",
          "wally-runners.dets",
          "audit.jsonl",
          "templates.json"
        ] do
      assert Map.has_key?(backup_meta["files"], expected_entry),
             "Entrada ausente no manifesto do backup: #{expected_entry}"
    end

    dl_conn =
      conn(:post, "/api/v1/system/backup?download=true", "")
      |> put_req_header("authorization", "Bearer admin-sre-token-123456")
      |> WallyWest.Router.call(@opts)

    assert dl_conn.status == 200
    [header_sha] = get_resp_header(dl_conn, "x-wally-sha256")
    actual_sha = :crypto.hash(:sha256, dl_conn.resp_body) |> Base.encode16(case: :lower)
    assert header_sha == actual_sha

    extract_dir = Path.join(System.tmp_dir!(), "wally-bkp-extract-" <> WallyWest.Ids.new())
    File.mkdir_p!(extract_dir)
    on_exit(fn -> File.rm_rf(extract_dir) end)
    dl_tgz = Path.join(extract_dir, "downloaded.tgz")
    File.write!(dl_tgz, dl_conn.resp_body)

    assert :ok =
             :erl_tar.extract(String.to_charlist(dl_tgz), [
               :compressed,
               {:cwd, String.to_charlist(extract_dir)}
             ])

    manifest =
      Path.join(extract_dir, "manifest.json") |> File.read!() |> Jason.decode!()

    assert manifest["service"] == "wally-west"
    assert manifest["version"] == "0.9.0"
    assert File.regular?(Path.join(extract_dir, "wally-west.dets"))
    assert File.regular?(Path.join(extract_dir, "wally-integrations.dets"))
    assert File.regular?(Path.join(extract_dir, "wally-runners.dets"))
  end

  test "6. Guard anti-bypass de proxy reverso bloqueia X-Forwarded-For / X-Real-IP públicos no modo local_network" do
    # Sem headers de proxy (acesso direto LAN/loopback) -> permitido
    direct = conn(:get, "/api/v1/pipelines") |> WallyWest.Router.call(@opts)
    assert direct.status == 200

    # Com X-Forwarded-For RFC1918 privado -> permitido
    lan_proxy =
      conn(:get, "/api/v1/pipelines")
      |> put_req_header("x-forwarded-for", "192.168.10.45, 172.18.0.2")
      |> put_req_header("x-real-ip", "192.168.10.45")
      |> WallyWest.Router.call(@opts)

    assert lan_proxy.status == 200

    # Com IP público em X-Forwarded-For -> bloqueado 401 UNAUTHORIZED
    pub_xff =
      conn(:get, "/api/v1/pipelines")
      |> put_req_header("x-forwarded-for", "203.0.113.77, 172.18.0.2")
      |> WallyWest.Router.call(@opts)

    assert pub_xff.status == 401
    assert decode_json(pub_xff)["error"] == "UNAUTHORIZED"

    # Com IP público em X-Real-IP -> bloqueado 401 UNAUTHORIZED
    pub_xri =
      conn(:get, "/api/v1/pipelines")
      |> put_req_header("x-real-ip", "198.51.100.22")
      |> WallyWest.Router.call(@opts)

    assert pub_xri.status == 401

    # Com hop malformado em X-Forwarded-For -> bloqueado 401 UNAUTHORIZED
    bad_xff =
      conn(:get, "/api/v1/pipelines")
      |> put_req_header("x-forwarded-for", "spoofed-garbage")
      |> WallyWest.Router.call(@opts)

    assert bad_xff.status == 401

    # /api/v1/auth/session sinaliza auth_required=true quando o tráfego vem de IP público via proxy
    sess =
      conn(:get, "/api/v1/auth/session")
      |> put_req_header("x-forwarded-for", "203.0.113.77")
      |> WallyWest.Router.call(@opts)
      |> decode_json(200)

    assert sess["authenticated"] == false
    assert sess["auth_required"] == true
  end

  test "7. JSONC, JSON Schema público Draft 2020-12, POST /api/v1/pipelines/lint e campo detail em 409/422" do
    schema =
      conn(:get, "/schema/wally.schema.json")
      |> WallyWest.Router.call(@opts)
      |> decode_json(200)

    assert schema["$schema"] == "https://json-schema.org/draft/2020-12/schema"
    assert get_in(schema, ["$defs", "PipelineBody", "properties", "env"]) != nil

    schema_v1 =
      conn(:get, "/api/v1/schema/wally.schema.json")
      |> WallyWest.Router.call(@opts)
      |> decode_json(200)

    assert schema_v1["$id"] == schema["$id"]

    jsonc_doc = """
    // Pipeline com comentários JSONC, URLs com // dentro de strings e vírgulas finais
    {
      "$schema": "https://wally-west.local/schema/wally.schema.json",
      "name": "jsonc-lint-demo",
      "env": {
        "DOCS_URL": "https://example.com/api/*not-a-comment*/v1", // preservado!
      },
      /* Bloco de comentário
         multilinha */
      "steps": [
        {
          "key": "check",
          "name": "Check",
          "commands": ["echo $DOCS_URL",],
          "needs": [],
        },
      ],
    }
    """

    lint_ok =
      json_conn(:post, "/api/v1/pipelines/lint", %{"content" => jsonc_doc})
      |> WallyWest.Router.call(@opts)
      |> decode_json(200)

    assert lint_ok["valid"] == true
    assert lint_ok["ok"] == true
    assert lint_ok["name"] == "jsonc-lint-demo"
    assert lint_ok["steps_count"] == 1

    assert get_in(lint_ok, ["pipeline", "env", "DOCS_URL"]) ==
             "https://example.com/api/*not-a-comment*/v1"

    lint_bad =
      json_conn(:post, "/api/v1/pipelines/lint", %{
        "name" => "broken-cycle",
        "steps" => [
          %{"key" => "a", "name" => "A", "commands" => ["echo a"], "needs" => ["b"]},
          %{"key" => "b", "name" => "B", "commands" => ["echo b"], "needs" => ["a"]}
        ]
      })
      |> WallyWest.Router.call(@opts)
      |> decode_json(422)

    assert lint_bad["valid"] == false
    assert lint_bad["error"] == "DAG_CYCLE_DETECTED"
    assert lint_bad["detail"] =~ "Ciclo"

    # Trigger inválido explícito retorna 422 INVALID_TRIGGER com detail
    {:ok, p} =
      WallyWest.create_pipeline(%{
        "name" => "err-detail-test",
        "steps" => [%{"key" => "s1", "name" => "S1", "commands" => ["true"], "needs" => []}]
      })

    bad_trig =
      json_conn(:post, "/api/v1/pipelines/#{p.id}/triggers", %{"kind" => "gitlab_ci"})
      |> WallyWest.Router.call(@opts)
      |> decode_json(422)

    assert bad_trig["error"] == "INVALID_TRIGGER"
    assert is_binary(bad_trig["detail"]) and bad_trig["detail"] != ""
  end

  test "8. Multi-Forge GitOps (GitHub repos/file + origin=git + CommitStatus), Monorepo file_path + on.paths + Webhooks sem ?pipeline_id= + Bitbucket/Azure PRs & tags" do
    {:ok, _} =
      WallyWest.Integrations.put_integration("github", %{
        "token" => "ghp_onda1a_gitops_token",
        "webhook_secret" => "gh_onda1a_secret"
      })

    api_jsonc = """
    // Monorepo API service pipeline
    {
      "$schema": "https://wally-west.local/schema/wally.schema.json",
      "name": "monorepo-api",
      "on": {
        "push": ["main"],
        "paths": ["apps/api/**"],
      },
      "steps": [
        {"key": "api-test", "name": "API Test", "commands": ["true"], "needs": []},
      ],
    }
    """

    web_jsonc = """
    {
      "name": "monorepo-web",
      "on": {
        "push": ["main"],
        "paths": ["apps/web/**"]
      },
      "steps": [
        {"key": "web-test", "name": "Web Test", "commands": ["true"], "needs": []}
      ]
    }
    """

    Application.put_env(:wally_west, :github_http_fun, fn req ->
      refute Map.has_key?(req, :token)

      cond do
        String.contains?(req.url, "/user/repos?") ->
          {:ok, 200, [{"link", "<https://api.github.com/user/repos?page=2>; rel=\"next\""}],
           Jason.encode!([
             %{
               "id" => 101,
               "full_name" => "acme/monorepo",
               "default_branch" => "main",
               "private" => true,
               "html_url" => "https://github.com/acme/monorepo"
             }
           ])}

        String.contains?(req.url, "/repos/acme/monorepo/contents/.wally/api.json") ->
          {:ok, 200, [], api_jsonc}

        String.contains?(req.url, "/repos/acme/monorepo/contents/apps/web/.wally.json") ->
          {:ok, 200, [],
           Jason.encode!(%{
             "type" => "file",
             "encoding" => "base64",
             "content" => Base.encode64(web_jsonc)
           })}

        true ->
          {:ok, 404, [], ~s({"message":"Not Found"})}
      end
    end)

    status_parent = self()

    Application.put_env(:wally_west, :github_status_http_fun, fn req ->
      send(status_parent, {:gh_status_post, req.url, Jason.decode!(req.body)})
      {:ok, 201, [], "{}"}
    end)

    # Catálogo GitHub repos + file JSONC
    repos_resp =
      conn(:get, "/api/v1/integrations/github/repos?search=mono")
      |> WallyWest.Router.call(@opts)
      |> decode_json(200)

    assert [%{"full_name" => "acme/monorepo", "path_with_namespace" => "acme/monorepo"}] =
             repos_resp["data"]

    assert repos_resp["next_page"] == 2

    file_resp =
      conn(
        :get,
        "/api/v1/integrations/github/file?repo=acme/monorepo&path=.wally/api.json&ref=main"
      )
      |> WallyWest.Router.call(@opts)
      |> decode_json(200)

    assert file_resp["present"] == true
    assert file_resp["parsed"]["name"] == "monorepo-api"

    bad_file_resp =
      conn(
        :get,
        "/api/v1/integrations/github/file?repo=acme/monorepo&path=secrets/prod.env&ref=main"
      )
      |> WallyWest.Router.call(@opts)
      |> decode_json(422)

    assert bad_file_resp["error"] == "INVALID_PATH"

    # Bind de 2 pipelines GitOps no MESMO repo GitHub com file_path distintos (Monorepo!)
    seed = %{
      "name" => "seed",
      "steps" => [%{"key" => "s", "name" => "S", "commands" => ["true"], "needs" => []}]
    }

    {:ok, p_api} = WallyWest.create_pipeline(seed)
    {:ok, p_web} = WallyWest.create_pipeline(Map.put(seed, "name", "seed-web"))
    {:ok, p_dup} = WallyWest.create_pipeline(Map.put(seed, "name", "seed-dup"))

    bind_api =
      json_conn(:post, "/api/v1/pipelines/#{p_api.id}/bind", %{
        "origin" => "git",
        "provider" => "github",
        "repo" => "acme/monorepo",
        "file_path" => ".wally/api.json"
      })
      |> WallyWest.Router.call(@opts)
      |> decode_json(200)

    assert bind_api["file_path"] == ".wally/api.json"

    bind_web =
      json_conn(:post, "/api/v1/pipelines/#{p_web.id}/bind", %{
        "origin" => "git",
        "provider" => "github",
        "repo" => "acme/monorepo",
        "file_path" => "apps/web/.wally.json"
      })
      |> WallyWest.Router.call(@opts)
      |> decode_json(200)

    assert bind_web["file_path"] == "apps/web/.wally.json"

    # Mesmo (provider, repo, file_path) continua dando 409 BIND_CONFLICT com detail
    bind_dup =
      json_conn(:post, "/api/v1/pipelines/#{p_dup.id}/bind", %{
        "origin" => "git",
        "provider" => "github",
        "repo" => "ACME/monorepo.git",
        "file_path" => ".wally/api.json"
      })
      |> WallyWest.Router.call(@opts)
      |> decode_json(409)

    assert bind_dup["error"] == "BIND_CONFLICT"
    assert is_binary(bind_dup["detail"])

    # origin=git para provedor sem leitor GitOps (bitbucket) é recusado em /bind com 422 INVALID_BIND
    bind_bb =
      json_conn(:post, "/api/v1/pipelines/#{p_dup.id}/bind", %{
        "origin" => "git",
        "provider" => "bitbucket",
        "repo" => "acme/bb"
      })
      |> WallyWest.Router.call(@opts)
      |> decode_json(422)

    assert bind_bb["error"] == "INVALID_BIND"

    # Webhook auto-roteado SEM ?pipeline_id= alterando apenas apps/api/lib/x.ex -> dispara SOMENTE p_api!
    push_only_api = %{
      "ref" => "refs/heads/main",
      "after" => @sha_1,
      "repository" => %{"full_name" => "acme/monorepo", "default_branch" => "main"},
      "commits" => [
        %{
          "id" => @sha_1,
          "added" => [],
          "modified" => ["apps/api/lib/server.ex"],
          "removed" => []
        }
      ]
    }

    wh_resp =
      json_conn(:post, "/api/v1/webhooks/github", push_only_api)
      |> put_req_header("x-wally-token", "gh_onda1a_secret")
      |> put_req_header("x-github-event", "push")
      |> WallyWest.Router.call(@opts)
      |> decode_json(201)

    assert wh_resp["matched_pipelines"] == 2
    assert wh_resp["triggered_count"] == 1
    assert wh_resp["pipeline_id"] == p_api.id
    assert length(wh_resp["triggers"]) == 1

    _jobs = wait_for_run_terminal(wh_resp["id"], 1)
    :ok = WallyWest.CommitStatus.drain()

    assert_receive {:gh_status_post, status_url, status_body}, 1_000
    assert status_url =~ "/repos/acme/monorepo/statuses/#{@sha_1}"
    assert status_body["context"] == "wally-west/monorepo-api"
    assert status_body["state"] in ["pending", "success"]

    # Webhook para repositório não vinculado na organização devolve 202 NO_MATCHING_PIPELINE
    unbound_push = put_in(push_only_api, ["repository", "full_name"], "acme/other-unbound-repo")

    wh_unbound =
      json_conn(:post, "/api/v1/webhooks/github", unbound_push)
      |> put_req_header("x-wally-token", "gh_onda1a_secret")
      |> put_req_header("x-github-event", "push")
      |> WallyWest.Router.call(@opts)
      |> decode_json(202)

    assert wh_unbound["status"] == "ignored"
    assert wh_unbound["reason"] == "NO_MATCHING_PIPELINE"

    # Classificação Bitbucket & Azure DevOps (PRs, fork block, tags)
    assert {:ok, bb_pr} =
             WallyWest.Scm.classify(
               "bitbucket",
               %{
                 "pullrequest" => %{
                   "state" => "OPEN",
                   "source" => %{
                     "branch" => %{"name" => "feat/bb-pr"},
                     "commit" => %{"hash" => @sha_1},
                     "repository" => %{"full_name" => "acme/bb"}
                   },
                   "destination" => %{
                     "branch" => %{"name" => "main"},
                     "repository" => %{"full_name" => "acme/bb"}
                   }
                 }
               },
               %{"x-event-key" => "pullrequest:created"}
             )

    assert bb_pr.event == "merge_request"
    assert bb_pr.filter == "feat/bb-pr"
    assert bb_pr.target_branch == "main"

    assert {:ignore, "FORK_MR_BLOCKED"} =
             WallyWest.Scm.classify(
               "bitbucket",
               %{
                 "pullrequest" => %{
                   "state" => "OPEN",
                   "source" => %{
                     "branch" => %{"name" => "pwn"},
                     "commit" => %{"hash" => @sha_1},
                     "repository" => %{"full_name" => "attacker/bb"}
                   },
                   "destination" => %{
                     "branch" => %{"name" => "main"},
                     "repository" => %{"full_name" => "acme/bb"}
                   }
                 }
               },
               %{"x-event-key" => "pullrequest:created"}
             )

    assert {:ok, az_pr} =
             WallyWest.Scm.classify("azuredevops", %{
               "eventType" => "git.pullrequest.created",
               "resource" => %{
                 "pullRequestId" => 42,
                 "status" => "active",
                 "sourceRefName" => "refs/heads/feat/az-pr",
                 "targetRefName" => "refs/heads/main",
                 "lastMergeSourceCommit" => %{"commitId" => @sha_2},
                 "repository" => %{"fullName" => "Fabrikam/App"}
               }
             })

    assert az_pr.event == "merge_request"
    assert az_pr.filter == "feat/az-pr"
    assert az_pr.revision == @sha_2

    assert {:ignore, "FORK_MR_BLOCKED"} =
             WallyWest.Scm.classify("azuredevops", %{
               "eventType" => "git.pullrequest.created",
               "resource" => %{
                 "pullRequestId" => 43,
                 "status" => "active",
                 "forkSource" => %{"repository" => %{"id" => "fork-999"}},
                 "sourceRefName" => "refs/heads/evil",
                 "targetRefName" => "refs/heads/main",
                 "lastMergeSourceCommit" => %{"commitId" => @sha_2},
                 "repository" => %{"fullName" => "Fabrikam/App"}
               }
             })

    assert {:ok, az_tag} =
             WallyWest.Scm.classify("azuredevops", %{
               "eventType" => "git.push",
               "resource" => %{
                 "repository" => %{"fullName" => "Fabrikam/App"},
                 "refUpdates" => [%{"name" => "refs/tags/v1.2.0", "newObjectId" => @sha_2}]
               }
             })

    assert az_tag.event == "tag"
    assert az_tag.filter == "v1.2.0"

    # OpenAPI 3.1.0 registra todas as 9 novas rotas congeladas na Onda 0
    spec = WallyWest.openapi_spec()

    for new_path <- [
          "/ready",
          "/api/v1/ready",
          "/schema/wally.schema.json",
          "/api/v1/schema/wally.schema.json",
          "/api/v1/pipelines/lint",
          "/api/v1/system/backup",
          "/api/v1/system/vault/rekey",
          "/api/v1/integrations/github/repos",
          "/api/v1/integrations/github/file"
        ] do
      assert Map.has_key?(spec["paths"], new_path), "Rota ausente no OpenAPI: #{new_path}"
    end
  end

  test "9. Fail-closed unitário direto em Queue/Integrations/Runners init(:ok) quando DETS falha ao abrir" do
    dir_as_file = Path.join(System.tmp_dir!(), "wally-dets-dir-collision-" <> WallyWest.Ids.new())
    File.mkdir_p!(dir_as_file)
    on_exit(fn -> File.rm_rf(dir_as_file) end)

    orig_store = Application.get_env(:wally_west, :store_path)
    orig_int = Application.get_env(:wally_west, :integrations_store_path)
    orig_rnr = Application.get_env(:wally_west, :runners_store_path)

    try do
      Application.put_env(:wally_west, :store_path, dir_as_file)

      assert {:stop, {:dets_open_failed, :wally_west_dets, _reason}} =
               Task.async(fn -> WallyWest.Queue.init(:ok) end) |> Task.await()

      Application.put_env(:wally_west, :integrations_store_path, dir_as_file)

      assert {:stop, {:dets_open_failed, :wally_west_integrations_dets, _reason}} =
               Task.async(fn -> WallyWest.Integrations.init(:ok) end) |> Task.await()

      Application.put_env(:wally_west, :runners_store_path, dir_as_file)

      assert {:stop, {:dets_open_failed, :wally_runners_dets, _reason}} =
               Task.async(fn -> WallyWest.Runners.init(:ok) end) |> Task.await()
    after
      Application.put_env(:wally_west, :store_path, orig_store)
      Application.put_env(:wally_west, :integrations_store_path, orig_int)
      Application.put_env(:wally_west, :runners_store_path, orig_rnr)
    end
  end

  test "10. [SEC-01] Bloqueia prefixos GIT_*, DOCKER_*, CONTAINER_*, CONTAINERS_*, PODMAN_* em env/services/secrets, fixa env do CLI OCI do host e valida key.pem em DOCKER_TLS_VERIFY=1" do
    base_step = %{
      "key" => "build",
      "name" => "Build",
      "image" => "alpine:3.21",
      "commands" => ["echo ok"],
      "needs" => []
    }

    for blocked_key <- [
          "GIT_ASKPASS",
          "GIT_SSH_COMMAND",
          "GIT_EXEC_PATH",
          "DOCKER_HOST",
          "DOCKER_CONFIG",
          "DOCKER_TLS_VERIFY",
          "CONTAINER_HOST",
          "CONTAINERS_CONF",
          "PODMAN_URL"
        ] do
      assert WallyWest.Contract.reserved_step_env_key?(blocked_key),
             "Esperava reserved_step_env_key? true para #{blocked_key}"

      assert WallyWest.Contract.reserved_service_env_key?(blocked_key),
             "Esperava reserved_service_env_key? true para #{blocked_key}"

      assert {:error, :invalid_env} =
               WallyWest.Contract.parse_pipeline(%{
                 "name" => "sec01-env",
                 "env" => %{blocked_key => "evil"},
                 "steps" => [base_step]
               })

      assert {:error, :invalid_services} =
               WallyWest.Contract.parse_pipeline(%{
                 "name" => "sec01-svc",
                 "steps" => [
                   Map.put(base_step, "services", [
                     %{
                       "alias" => "db",
                       "image" => "postgres:16-alpine",
                       "env" => %{blocked_key => "evil"}
                     }
                   ])
                 ]
               })
    end

    for blocked_secret <- [
          "DOCKER_HOST",
          "DOCKER_CONFIG",
          "CONTAINER_HOST",
          "CONTAINERS_CONF",
          "PODMAN_URL"
        ] do
      assert {:error, :reserved_secret_name} = WallyWest.put_secret(blocked_secret, "evil-secret")
    end

    # Mesmo que registros legados/injetados tentem passar DOCKER_*/CONTAINER_*/PODMAN_*, oci_exec os remove
    # de forward_vars/secret_flags e fixa estritamente as 6 chaves do daemon a partir do System.get_env() do host.
    fake_dir = Path.join(System.tmp_dir!(), "wally-sec01-oci-" <> WallyWest.Ids.new())
    File.mkdir_p!(fake_dir)
    on_exit(fn -> File.rm_rf(fake_dir) end)

    fake_docker = Path.join(fake_dir, "docker")
    env_dump = Path.join(fake_dir, "cli_env.txt")
    argv_dump = Path.join(fake_dir, "cli_argv.txt")

    File.write!(fake_docker, """
    #!/bin/sh
    set -eu
    if [ "$1" = "run" ]; then
      env > "#{env_dump}"
      printf '%s\\n' "$@" > "#{argv_dump}"
      echo "SEC01_FAKE_OCI_RAN"
      exit 0
    fi
    exit 0
    """)

    File.chmod!(fake_docker, 0o755)
    Application.put_env(:wally_west, :oci_runtime, fake_docker)

    System.put_env("DOCKER_HOST", "unix:///var/run/host-pinned-docker.sock")
    System.put_env("DOCKER_PASSWORD", "HOST_REGISTRY_SECRET_MUST_BE_SCRUBBED")
    System.delete_env("DOCKER_CONFIG")
    System.delete_env("CONTAINER_HOST")

    poisoned_records = [
      %{name: "DOCKER_HOST", value: "tcp://attacker.evil:2375", type: "env"},
      %{name: "DOCKER_CONFIG", value: "/workspace/evil-config", type: "env"},
      %{name: "CONTAINER_HOST", value: "tcp://attacker.evil:9999", type: "env"},
      %{name: "CONTAINERS_CONF", value: "/workspace/evil-containers.conf", type: "env"},
      %{name: "PODMAN_URL", value: "tcp://attacker.evil:8888", type: "env"},
      %{name: "APP_NORMAL_SECRET", value: "safe-app-secret-1234", type: "env"}
    ]

    res =
      WallyWest.Sandbox.run(
        %{
          image: "alpine:3.21",
          commands: ["echo ok"],
          timeout_seconds: 10,
          source: nil
        },
        secret_records: poisoned_records
      )

    assert res.status == "succeeded"
    cli_env = File.read!(env_dump)
    cli_argv = File.read!(argv_dump) |> String.split("\n", trim: true)

    assert cli_env =~ "DOCKER_HOST=unix:///var/run/host-pinned-docker.sock"
    refute cli_env =~ "attacker.evil"
    refute cli_env =~ "evil-config"
    refute cli_env =~ "evil-containers.conf"
    refute cli_env =~ "DOCKER_CONFIG="
    refute cli_env =~ "CONTAINER_HOST="
    refute cli_env =~ "CONTAINERS_CONF="
    refute cli_env =~ "PODMAN_URL="
    refute cli_env =~ "HOST_REGISTRY_SECRET_MUST_BE_SCRUBBED"

    assert "APP_NORMAL_SECRET" in cli_argv
    refute "DOCKER_HOST" in cli_argv
    refute "DOCKER_CONFIG" in cli_argv
    refute "CONTAINER_HOST" in cli_argv
    refute "CONTAINERS_CONF" in cli_argv
    refute "PODMAN_URL" in cli_argv

    # Validação honesta de TLS client certs (DOCKER_TLS_VERIFY=1 + DOCKER_CERT_PATH/key.pem)
    cert_dir = Path.join(fake_dir, "tls-certs")
    File.mkdir_p!(cert_dir)

    refute WallyWest.Sandbox.docker_daemon_reachable?(%{
             "DOCKER_HOST" => "tcp://wally-dind:2376",
             "DOCKER_TLS_VERIFY" => "1",
             "DOCKER_CERT_PATH" => cert_dir
           })

    key_pem = Path.join(cert_dir, "key.pem")
    File.write!(key_pem, "dummy-client-key")
    File.chmod!(key_pem, 0o600)

    assert WallyWest.Sandbox.docker_daemon_reachable?(%{
             "DOCKER_HOST" => "tcp://wally-dind:2376",
             "DOCKER_TLS_VERIFY" => "1",
             "DOCKER_CERT_PATH" => cert_dir
           })

    if WallyWest.Sandbox.engine_euid() != 0 do
      File.chmod!(key_pem, 0o000)

      refute WallyWest.Sandbox.docker_daemon_reachable?(%{
               "DOCKER_HOST" => "tcp://wally-dind:2376",
               "DOCKER_TLS_VERIFY" => "1",
               "DOCKER_CERT_PATH" => cert_dir
             })

      File.chmod!(key_pem, 0o600)
    end

    helper_bin = WallyWest.Proc.step_helper_path()

    if WallyWest.Proc.executable_file?(helper_bin) and WallyWest.Sandbox.engine_euid() > 0 do
      {helper_out, helper_rc} =
        System.cmd(
          helper_bin,
          ["exec", "wally-step", "env"],
          env: [
            {"DOCKER_HOST", "tcp://helper-scrub-test:2375"},
            {"CONTAINER_HOST", "tcp://helper-scrub-test:9999"},
            {"CONTAINERS_CONF", "/tmp/helper-containers.conf"},
            {"PODMAN_URL", "tcp://helper-scrub-test:8888"},
            {"SAFE_STEP_MARKER", "HELPER_KEPT_SAFE_VAR"}
          ],
          stderr_to_stdout: true
        )

      if helper_rc == 0 do
        assert helper_out =~ "SAFE_STEP_MARKER=HELPER_KEPT_SAFE_VAR"
        refute helper_out =~ "DOCKER_HOST="
        refute helper_out =~ "CONTAINER_HOST="
        refute helper_out =~ "CONTAINERS_CONF="
        refute helper_out =~ "PODMAN_URL="
      end
    end
  end

  test "11. [SEC-02] Redação antes de trim_trailing_newline e expansão multilinha ocultam segredos com \\n/\\r\\n final ou impressos linha a linha" do
    trailing_lf = "sec02-trailing-lf-token-8844\n"
    trailing_crlf = "sec02-trailing-crlf-token-7733\r\n"

    multiline_pem =
      "-----BEGIN OPENSSH PRIVATE KEY-----\nSEC02_PRIVATE_CHUNK_ALPHA_9911\nSEC02_PRIVATE_CHUNK_BETA_9922\n-----END OPENSSH PRIVATE KEY-----\n"

    assert {:ok, _} = WallyWest.put_secret("SEC02_LF", trailing_lf, %{"type" => "file"})
    assert {:ok, _} = WallyWest.put_secret("SEC02_CRLF", trailing_crlf, %{"type" => "file"})
    assert {:ok, _} = WallyWest.put_secret("SEC02_PEM", multiline_pem, %{"type" => "file"})

    parent = self()

    res =
      WallyWest.Sandbox.run(
        %{
          commands: [
            "tr -d '\\r\\n' < \"$WALLY_SECRET_FILE_SEC02_LF\"; printf '\\n'",
            "tr -d '\\r\\n' < \"$WALLY_SECRET_FILE_SEC02_CRLF\"",
            "sed -n '2p' \"$WALLY_SECRET_FILE_SEC02_PEM\""
          ],
          timeout_seconds: 15,
          source: nil
        },
        log_sink: fn chunk -> send(parent, {:sec02_stream_chunk, chunk}) end
      )

    assert res.status == "succeeded"
    assert res.log =~ "[redacted]"
    refute res.log =~ "sec02-trailing-lf-token-8844"
    refute res.log =~ "sec02-trailing-crlf-token-7733"
    refute res.log =~ "SEC02_PRIVATE_CHUNK_ALPHA_9911"
    refute res.log =~ "SEC02_PRIVATE_CHUNK_BETA_9922"

    streamed = drain_sec02_chunks([])
    assert streamed != []

    Enum.each(streamed, fn chunk ->
      refute chunk =~ "sec02-trailing-lf-token-8844"
      refute chunk =~ "sec02-trailing-crlf-token-7733"
      refute chunk =~ "SEC02_PRIVATE_CHUNK_ALPHA_9911"
      refute chunk =~ "SEC02_PRIVATE_CHUNK_BETA_9922"
    end)
  end

  test "12. [SEC-03] Hot-backup e ?download=true isolam staging dentro de default_backup_dir (0700) e funcionam com WALLY_WORK_DIR 0555 somente leitura" do
    ro_work_dir = Path.join(System.tmp_dir!(), "wally-sec03-ro-work-" <> WallyWest.Ids.new())
    File.mkdir_p!(ro_work_dir)
    File.chmod!(ro_work_dir, 0o555)

    on_exit(fn ->
      _ = File.chmod(ro_work_dir, 0o700)
      _ = File.rm_rf(ro_work_dir)
    end)

    System.put_env("WALLY_WORK_DIR", ro_work_dir)
    System.put_env("WALLY_ADMIN_TOKEN", "admin-sec03-backup-tok")

    backup_dir = Path.expand(WallyWest.Backup.default_backup_dir())
    refute String.starts_with?(backup_dir, Path.expand(ro_work_dir))

    meta =
      json_conn(:post, "/api/v1/system/backup", %{})
      |> put_req_header("authorization", "Bearer admin-sec03-backup-tok")
      |> WallyWest.Router.call(@opts)
      |> decode_json(200)

    on_exit(fn -> File.rm_rf(meta["path"]) end)

    assert meta["status"] == "ok"
    assert String.starts_with?(meta["path"], backup_dir <> "/")
    assert Bitwise.band(File.stat!(backup_dir).mode, 0o777) == 0o700
    assert Bitwise.band(File.stat!(meta["path"]).mode, 0o777) == 0o600
    assert File.ls!(ro_work_dir) == []

    dl_conn =
      conn(:post, "/api/v1/system/backup?download=true", "")
      |> put_req_header("authorization", "Bearer admin-sec03-backup-tok")
      |> WallyWest.Router.call(@opts)

    assert dl_conn.status == 200
    assert byte_size(dl_conn.resp_body) > 0
    assert File.ls!(ro_work_dir) == []

    remaining_in_backup_dir = File.ls!(backup_dir)
    refute Enum.any?(remaining_in_backup_dir, &String.starts_with?(&1, "wally-backup-stage-"))
    assert remaining_in_backup_dir == [Path.basename(meta["path"])]
  end

  test "13. [SEC-05 & SEC-06.5] Proteção RFC 7239 Forwarded no modo local_network e anti-DNS-rebinding SSRF sem quebrar domínios offline (:nxdomain)" do
    # RFC 7239 Forwarded com hops privados (IPv4 com porta, IPv6 ULA entre colchetes e aspas) -> 200
    for ok_fwd <- [
          "for=192.168.10.45;proto=https",
          ~s(for="192.168.10.45:51234";proto=https, for="[fd00::1]:8443"),
          ~s(for="[::1]")
        ] do
      resp =
        conn(:get, "/api/v1/pipelines")
        |> put_req_header("forwarded", ok_fwd)
        |> WallyWest.Router.call(@opts)

      assert resp.status == 200, "Esperava 200 para Forwarded privado: #{ok_fwd}"
    end

    # RFC 7239 Forwarded com IP público, hop misto, identificador ofuscado/unknown ou malformado -> 401
    for bad_fwd <- [
          "for=203.0.113.77;proto=https",
          ~s(for="[2001:db8::1]:4711"),
          "for=192.168.10.45, for=198.51.100.22",
          "for=unknown;proto=https",
          "for=_gazonk",
          "for=",
          "spoofed-garbage",
          "proto=https"
        ] do
      resp =
        conn(:get, "/api/v1/pipelines")
        |> put_req_header("forwarded", bad_fwd)
        |> WallyWest.Router.call(@opts)

      assert resp.status == 401, "Esperava 401 para Forwarded inseguro: #{bad_fwd}"
      assert decode_json(resp)["error"] == "UNAUTHORIZED"
    end

    # DNS Rebinding SSRF em validate_base_url e validate_notification_url
    Application.put_env(:wally_west, :ssrf_dns_resolver, fn
      "rebind-loopback.example.test" -> [{127, 0, 0, 1}]
      "rebind-imds.example.test" -> [{169, 254, 169, 254}]
      "rebind-v6-loop.example.test" -> [{0, 0, 0, 0, 0, 0, 0, 1}]
      "git.corp.interno" -> [{192, 168, 3, 112}]
      _offline_nxdomain -> []
    end)

    for blocked_base <- [
          "https://rebind-loopback.example.test",
          "http://rebind-imds.example.test",
          "http://rebind-v6-loop.example.test"
        ] do
      assert {:error, :ssrf_blocked_host} = WallyWest.Integrations.validate_base_url(blocked_base)
    end

    for blocked_notif <- [
          "https://rebind-loopback.example.test/webhook",
          "https://rebind-imds.example.test/webhook",
          "https://rebind-v6-loop.example.test/webhook"
        ] do
      assert {:error, :ssrf_blocked_host} =
               WallyWest.Integrations.validate_notification_url(blocked_notif)
    end

    # Domínios internos RFC1918 resolvidos e domínios offline (:nxdomain) continuam aceitos sem falso-positivo
    assert {:ok, "http://git.corp.interno"} =
             WallyWest.Integrations.validate_base_url("http://git.corp.interno/")

    assert {:ok, "https://gitlab.exemplo.interno"} =
             WallyWest.Integrations.validate_base_url("https://gitlab.exemplo.interno/")

    assert {:ok, "https://hooks.slack.com/services/T00/B00/XX"} =
             WallyWest.Integrations.validate_notification_url(
               "https://hooks.slack.com/services/T00/B00/XX"
             )
  end

  defp drain_sec02_chunks(acc) do
    receive do
      {:sec02_stream_chunk, chunk} -> drain_sec02_chunks([chunk | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # --- Helpers ---

  defp json_conn(method, path, body) do
    conn(method, path, Jason.encode!(body))
    |> put_req_header("content-type", "application/json")
  end

  defp decode_json(conn, expected_status \\ nil) do
    if is_integer(expected_status) do
      assert conn.status == expected_status,
             "Esperava HTTP #{expected_status}, recebeu #{conn.status}: #{conn.resp_body}"
    end

    Jason.decode!(conn.resp_body)
  end

  defp write_fake_podman!(fake_dir) do
    fake_podman = Path.join(fake_dir, "podman")

    script = """
    #!/bin/sh
    set -eu
    if [ "$1" = "stop" ] || [ "$1" = "rm" ]; then
      exit 0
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
    export WALLY_ARTIFACTS="$HOST_ART"
    cd "$HOST_WS"
    exec sh -c "$CMD_SCRIPT"
    """

    File.write!(fake_podman, script)
    File.chmod!(fake_podman, 0o755)
    fake_podman
  end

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
    Enum.reduce_while(1..200, [], fn _, _ ->
      jobs =
        WallyWest.list_jobs()
        |> Enum.filter(&(&1.trigger_id == trigger_id and not Map.get(&1, :superseded, false)))

      if length(jobs) == expected_count and
           Enum.all?(jobs, &(&1.status in ["succeeded", "failed", "cancelled"])) do
        {:halt, Enum.map(jobs, &WallyWest.get_job(&1.id))}
      else
        Process.sleep(15)
        {:cont, jobs}
      end
    end)
  end

  test "14. build_unified_posix_script aborta fail-closed em lista AND-OR && que falha no meio" do
    res =
      WallyWest.Sandbox.run(%{
        commands: [
          "MISSING_FILE=/nonexistent_wally_bundle",
          "test -s \"$MISSING_FILE\" && echo FOUND",
          "echo MUST_NOT_RUN"
        ],
        timeout_seconds: 15,
        source: nil
      })

    assert res.status == "failed"
    assert res.exit_code == 1
    assert res.log =~ "[erro] comando 2/3 falhou com exit_code=1"
    refute res.log =~ "MUST_NOT_RUN"
  end

  test "15. /health e resolve_scm_credentials nao fazem DNS sincrono dentro do GenServer" do
    prev = Application.get_env(:wally_west, :ssrf_dns_resolver)

    on_exit(fn ->
      if is_nil(prev) do
        Application.delete_env(:wally_west, :ssrf_dns_resolver)
      else
        Application.put_env(:wally_west, :ssrf_dns_resolver, prev)
      end
    end)

    parent = self()

    Application.put_env(:wally_west, :ssrf_dns_resolver, fn host ->
      send(parent, {:dns_lookup_called, host})
      [{169, 254, 169, 254}]
    end)

    t0 = System.monotonic_time(:millisecond)

    health =
      conn(:get, "/health")
      |> WallyWest.Router.call(@opts)
      |> decode_json(200)

    elapsed = System.monotonic_time(:millisecond) - t0
    assert health["status"] == "ok"
    assert elapsed < 200
    refute_receive {:dns_lookup_called, _}, 50

    assert {:error, :ssrf_blocked_host} =
             WallyWest.Integrations.put_integration("gitlab", %{
               "base_url" => "https://rebind.evil.test",
               "token" => "glpat-rebind-test"
             })

    assert_receive {:dns_lookup_called, "rebind.evil.test"}, 200
  end

  test "16. POST /api/v1/pipelines/lint e POST /api/v1/pipelines aceitam JSONC cru sob Content-Type application/json" do
    raw_jsonc = """
    {
      // Comentário de linha JSONC com Content-Type: application/json
      "$schema": "http://127.0.0.1:8390/schema/wally.schema.json",
      "name": "jsonc-app-json-direct",
      /* Comentário de bloco */
      "x_team": "sre-platform",
      "steps": [
        {
          "key": "build",
          "name": "Build Artifact",
          "commands": ["echo ok"],
          "paths": ["dist/app.tar.gz"],
        },
      ],
    }
    """

    lint_resp =
      conn(:post, "/api/v1/pipelines/lint", raw_jsonc)
      |> put_req_header("content-type", "application/json; charset=utf-8")
      |> WallyWest.Router.call(@opts)
      |> decode_json(200)

    assert lint_resp["valid"] == true
    assert lint_resp["ok"] == true
    assert lint_resp["name"] == "jsonc-app-json-direct"
    assert Enum.any?(lint_resp["warnings"], &(&1 =~ "x_team"))

    created =
      conn(:post, "/api/v1/pipelines", raw_jsonc)
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)
      |> decode_json(201)

    assert created["name"] == "jsonc-app-json-direct"
    assert hd(created["steps"])["paths"] == ["dist/app.tar.gz"]

    broken_lint =
      conn(:post, "/api/v1/pipelines/lint", "{ // broken\n\"name\": ")
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)
      |> decode_json(422)

    assert broken_lint["valid"] == false
    assert broken_lint["error"] == "INVALID_JSONC"
  end

  test "17. Contract e /api/v1/pipelines/lint rejeitam chaves desconhecidas (ex.: artifacts vs paths) com dica acionavel e preservam x_*" do
    bad_artifacts = %{
      "name" => "typo-artifacts-pipe",
      "steps" => [
        %{
          "key" => "package",
          "name" => "Package",
          "commands" => ["echo ok"],
          "artifacts" => ["smoke.txt"]
        }
      ]
    }

    err_step =
      conn(:post, "/api/v1/pipelines/lint", Jason.encode!(bad_artifacts))
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)
      |> decode_json(422)

    assert err_step["valid"] == false
    assert err_step["error"] == "UNKNOWN_STEP_FIELD"
    assert err_step["detail"] =~ "artifacts"
    assert err_step["detail"] =~ "paths"

    bad_root = %{
      "name" => "typo-root-pipe",
      "variables" => %{"FOO" => "bar"},
      "steps" => [
        %{"key" => "s1", "name" => "S1", "commands" => ["echo 1"]}
      ]
    }

    err_root =
      conn(:post, "/api/v1/pipelines", Jason.encode!(bad_root))
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)
      |> decode_json(422)

    assert err_root["error"] == "UNKNOWN_PIPELINE_FIELD"
    assert err_root["detail"] =~ "variables"
    assert err_root["detail"] =~ "env"
  end

  test "18. POST /api/v1/pipelines/:id/sync sincroniza .wally.json remoto sob demanda (200 OK) e devolve 422 PIPELINE_FILE_MISSING em 404" do
    spec = WallyWest.openapi_spec()
    assert Map.has_key?(spec["paths"], "/api/v1/pipelines/{id}/sync")

    seed = %{
      "name" => "sync-seed",
      "branches" => ["*", "main"],
      "steps" => [
        %{"key" => "seed-step", "name" => "Seed Step", "commands" => ["true"], "needs" => []}
      ]
    }

    {:ok, studio_pipe} = WallyWest.create_pipeline(seed)

    # Pipeline origin=studio recusa /sync com 422 INVALID_BIND
    studio_err =
      json_conn(:post, "/api/v1/pipelines/#{studio_pipe.id}/sync", %{})
      |> WallyWest.Router.call(@opts)
      |> decode_json(422)

    assert studio_err["error"] == "INVALID_BIND"

    {:ok, git_pipe} = WallyWest.create_pipeline(Map.put(seed, "name", "sync-git-target"))

    {:ok, _} =
      WallyWest.bind_pipeline(git_pipe.id, %{
        "origin" => "git",
        "provider" => "github",
        "repo" => "acme/sync-service"
      })

    # Sem conector GitHub configurado -> 409 CONNECTOR_NOT_CONFIGURED
    unconf_err =
      json_conn(:post, "/api/v1/pipelines/#{git_pipe.id}/sync", %{})
      |> WallyWest.Router.call(@opts)
      |> decode_json(409)

    assert unconf_err["error"] == "CONNECTOR_NOT_CONFIGURED"

    {:ok, _} =
      WallyWest.Integrations.put_integration("github", %{
        "token" => "ghp_sync_ondemand_token"
      })

    # Revisão inválida -> 422 INVALID_REVISION
    bad_ref_err =
      json_conn(:post, "/api/v1/pipelines/#{git_pipe.id}/sync", %{"ref" => "-evil-flag"})
      |> WallyWest.Router.call(@opts)
      |> decode_json(422)

    assert bad_ref_err["error"] == "INVALID_REVISION"

    # Quando .wally.json ainda não existe no repositório (404) -> 422 PIPELINE_FILE_MISSING
    Application.put_env(:wally_west, :github_http_fun, fn req ->
      assert String.contains?(req.url, "/repos/acme/sync-service/contents/.wally.json?ref=main")
      {:ok, 404, [], ~s({"message":"Not Found"})}
    end)

    missing_resp =
      json_conn(:post, "/api/v1/pipelines/#{git_pipe.id}/sync", %{})
      |> WallyWest.Router.call(@opts)
      |> decode_json(422)

    assert missing_resp["error"] == "PIPELINE_FILE_MISSING"
    assert Enum.map(WallyWest.get_pipeline(git_pipe.id).steps, & &1.key) == ["seed-step"]

    # Quando .wally.json válido está publicado no GitHub -> 200 OK e atualiza DAG da pipeline!
    remote_wally = """
    // Pipeline sincronizada sob demanda do GitHub
    {
      "name": "synced-from-github",
      "branches": ["main"],
      "steps": [
        {"key": "compile", "name": "Compile", "commands": ["echo compile"], "needs": []},
        {"key": "release", "name": "Release", "commands": ["echo release"], "needs": ["compile"]}
      ]
    }
    """

    Application.put_env(:wally_west, :github_http_fun, fn req ->
      assert String.contains?(req.url, "/repos/acme/sync-service/contents/.wally.json?ref=main")
      {:ok, 200, [], remote_wally}
    end)

    synced_resp =
      json_conn(:post, "/api/v1/pipelines/#{git_pipe.id}/sync", %{})
      |> WallyWest.Router.call(@opts)
      |> decode_json(200)

    assert synced_resp["id"] == git_pipe.id
    assert synced_resp["origin"] == "git"
    assert synced_resp["name"] == "synced-from-github"
    assert Enum.map(synced_resp["steps"], & &1["key"]) == ["compile", "release"]

    persisted = WallyWest.get_pipeline(git_pipe.id)
    assert persisted.name == "synced-from-github"
    assert Enum.map(persisted.steps, & &1.key) == ["compile", "release"]
  end

  test "19. WallyWest.ScmPoller.poll_once(): baseline + sync DAG no 1º ciclo, ETag 304 Not Modified no 2º, trigger webhook + update DAG no 3º e deduplicação de SHA no 4º" do
    {:ok, _} =
      WallyWest.Integrations.put_integration("github", %{
        "token" => "ghp_poller_nat_lan_token"
      })

    Application.put_env(:wally_west, :github_status_http_fun, fn _req ->
      {:ok, 201, [], "{}"}
    end)

    {:ok, p_git} =
      WallyWest.create_pipeline(%{
        "name" => "poller-seed",
        "branches" => ["main"],
        "steps" => [
          %{
            "key" => "placeholder",
            "name" => "Placeholder",
            "commands" => ["true"],
            "needs" => []
          }
        ]
      })

    {:ok, _} =
      WallyWest.bind_pipeline(p_git.id, %{
        "origin" => "git",
        "provider" => "github",
        "repo" => "eriktonon/wally-nat-demo"
      })

    # Segunda pipeline no MESMO repositório/branch para provar agrupamento de 1 request HTTP por {provider, repo, branch}
    {:ok, p_studio_sibling} =
      WallyWest.create_pipeline(%{
        "name" => "poller-sibling-studio",
        "branches" => ["main"],
        "steps" => [
          %{"key" => "sibling", "name" => "Sibling", "commands" => ["true"], "needs" => []}
        ]
      })

    {:ok, _} =
      WallyWest.bind_pipeline(p_studio_sibling.id, %{
        "origin" => "studio",
        "provider" => "github",
        "repo" => "ERIKTONON/wally-nat-demo.git",
        "file_path" => ".wally/sibling.json"
      })

    dag_v1 =
      Jason.encode!(%{
        "name" => "nat-demo-v1",
        "branches" => ["main"],
        "steps" => [
          %{"key" => "build-v1", "name" => "Build V1", "commands" => ["true"], "needs" => []}
        ]
      })

    dag_v2 =
      Jason.encode!(%{
        "name" => "nat-demo-v2",
        "branches" => ["main"],
        "steps" => [
          %{"key" => "build-v2", "name" => "Build V2", "commands" => ["true"], "needs" => []},
          %{
            "key" => "verify-v2",
            "name" => "Verify V2",
            "commands" => ["true"],
            "needs" => ["build-v2"]
          }
        ]
      })

    dag_v3 =
      Jason.encode!(%{
        "name" => "nat-demo-v3",
        "branches" => ["main"],
        "steps" => [
          %{"key" => "build-v3", "name" => "Build V3", "commands" => ["true"], "needs" => []}
        ]
      })

    phase_agent = start_supervised!({Agent, fn -> :cycle_1 end})
    commits_calls = :atomics.new(1, [])
    parent = self()

    Application.put_env(:wally_west, :github_http_fun, fn req ->
      phase = Agent.get(phase_agent, & &1)

      cond do
        String.contains?(req.url, "/repos/eriktonon/wally-nat-demo/commits/main") ->
          :atomics.add(commits_calls, 1, 1)
          send(parent, {:commit_head_req, phase, req.if_none_match, req.headers})

          case phase do
            :cycle_1 ->
              {:ok, 200, [{"ETag", ~s(W/"etag-sha-1")}],
               Jason.encode!(%{
                 "sha" => @sha_1,
                 "author" => %{"login" => "eriktonon"},
                 "commit" => %{
                   "author" => %{"name" => "Erik Tonon", "email" => "erik@tonon.dev"}
                 },
                 "files" => [%{"filename" => ".wally.json"}]
               })}

            :cycle_2 ->
              assert req.if_none_match == ~s(W/"etag-sha-1")
              assert req.headers["if-none-match"] == ~s(W/"etag-sha-1")
              {:ok, 304, [], ""}

            :cycle_3 ->
              assert req.if_none_match == ~s(W/"etag-sha-1")

              {:ok, 200, [{"ETag", ~s(W/"etag-sha-2")}],
               Jason.encode!(%{
                 "sha" => @sha_2,
                 "author" => %{"login" => "eriktonon"},
                 "commit" => %{
                   "author" => %{"name" => "Erik Tonon", "email" => "erik@tonon.dev"}
                 },
                 "files" => [%{"filename" => ".wally.json"}, %{"filename" => "lib/app.ex"}]
               })}

            :cycle_4 ->
              assert req.if_none_match == ~s(W/"etag-sha-2")

              {:ok, 200, [{"ETag", ~s(W/"etag-sha-3")}],
               Jason.encode!(%{
                 "sha" => @sha_3,
                 "author" => %{"login" => "eriktonon"},
                 "commit" => %{
                   "author" => %{"name" => "Erik Tonon", "email" => "erik@tonon.dev"}
                 },
                 "files" => [%{"filename" => ".wally.json"}]
               })}
          end

        String.contains?(req.url, "/repos/eriktonon/wally-nat-demo/contents/.wally.json") ->
          cond do
            String.contains?(req.url, "ref=#{@sha_1}") -> {:ok, 200, [], dag_v1}
            String.contains?(req.url, "ref=#{@sha_2}") -> {:ok, 200, [], dag_v2}
            String.contains?(req.url, "ref=#{@sha_3}") -> {:ok, 200, [], dag_v3}
            true -> {:ok, 404, [], ~s({"message":"Not Found"})}
          end

        true ->
          {:ok, 404, [], ~s({"message":"Not Found"})}
      end
    end)

    # 1º ciclo (sha_1): registra baseline sem criar triggers, faz 1 único GET /commits/main para as 2 pipelines, e sincroniza DAG origin=git!
    assert {:ok, s1} = WallyWest.ScmPoller.poll_once()
    assert s1.checked_targets == 1
    assert s1.baselines == 2
    assert s1.triggered == 0
    assert :atomics.get(commits_calls, 1) == 1
    assert_receive {:commit_head_req, :cycle_1, nil, %{}}
    assert WallyWest.Queue.list_triggers() == []

    synced_v1 = WallyWest.get_pipeline(p_git.id)
    assert synced_v1.name == "nat-demo-v1"
    assert Enum.map(synced_v1.steps, & &1.key) == ["build-v1"]

    # 2º ciclo (304 Not Modified com If-None-Match enviado): 0 triggers novos!
    Agent.update(phase_agent, fn _ -> :cycle_2 end)
    assert {:ok, s2} = WallyWest.ScmPoller.poll_once()
    assert s2.http_304 == 1
    assert s2.triggered == 0
    assert :atomics.get(commits_calls, 1) == 2

    assert_receive {:commit_head_req, :cycle_2, ~s(W/"etag-sha-1"),
                    %{"if-none-match" => ~s(W/"etag-sha-1")}}

    assert WallyWest.Queue.list_triggers() == []

    # 3º ciclo (novo commit sha_2 com .wally.json atualizado): cria trigger kind=="webhook", revision==sha_2 e atualiza DAG origin=git!
    Agent.update(phase_agent, fn _ -> :cycle_3 end)
    assert {:ok, s3} = WallyWest.ScmPoller.poll_once()
    assert s3.triggered == 2
    assert_receive {:commit_head_req, :cycle_3, ~s(W/"etag-sha-1"), _}

    synced_v2 = WallyWest.get_pipeline(p_git.id)
    assert synced_v2.name == "nat-demo-v2"
    assert Enum.map(synced_v2.steps, & &1.key) == ["build-v2", "verify-v2"]

    git_triggers =
      WallyWest.Queue.list_triggers()
      |> Enum.filter(&(&1.pipeline_id == p_git.id))

    assert [trig_v2] = git_triggers
    assert trig_v2.kind == "webhook"
    assert trig_v2.revision == @sha_2
    assert trig_v2.branch == "main"
    assert Enum.map(trig_v2.steps, & &1.key) == ["build-v2", "verify-v2"]
    _ = wait_for_run_terminal(trig_v2.id, 2)

    sibling_triggers =
      WallyWest.Queue.list_triggers()
      |> Enum.filter(&(&1.pipeline_id == p_studio_sibling.id))

    assert [sib_trig] = sibling_triggers
    assert sib_trig.revision == @sha_2
    _ = wait_for_run_terminal(sib_trig.id, 1)

    # 4º ciclo (sha_3 já ingerido previamente por webhook real): ScmPoller deduplica e não cria run duplicada!
    wh_payload_3 = %{
      "ref" => "refs/heads/main",
      "after" => @sha_3,
      "repository" => %{"full_name" => "eriktonon/wally-nat-demo", "default_branch" => "main"}
    }

    assert {:ok, wh_trig_git} =
             WallyWest.ingest_webhook("github", p_git.id, wh_payload_3, %{
               "x-github-event" => "push"
             })

    assert {:ok, wh_trig_sib} =
             WallyWest.ingest_webhook("github", p_studio_sibling.id, wh_payload_3, %{
               "x-github-event" => "push"
             })

    _ = wait_for_run_terminal(wh_trig_git.id, 1)
    _ = wait_for_run_terminal(wh_trig_sib.id, 1)
    triggers_count_before_poll4 = length(WallyWest.Queue.list_triggers())

    Agent.update(phase_agent, fn _ -> :cycle_4 end)
    assert {:ok, s4} = WallyWest.ScmPoller.poll_once()
    assert s4.triggered == 0
    assert s4.deduplicated == 2
    assert length(WallyWest.Queue.list_triggers()) == triggers_count_before_poll4
    :ok = WallyWest.CommitStatus.drain()
  end
end
