defmodule WallyWest.IntegrationsTest do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  @opts WallyWest.Router.init([])

  @env_keys ~w(
    WALLY_MASTER_KEY
    WALLY_ADMIN_TOKEN
    WALLY_WEBHOOK_SECRET
    WALLY_GITHUB_URL
    WALLY_GITHUB_TOKEN
    WALLY_GITHUB_WEBHOOK_SECRET
    WALLY_GITLAB_URL
    WALLY_GITLAB_TOKEN
    WALLY_GITLAB_WEBHOOK_SECRET
    WALLY_AZUREDEVOPS_URL
    WALLY_AZUREDEVOPS_TOKEN
    WALLY_AZUREDEVOPS_WEBHOOK_SECRET
    WALLY_BITBUCKET_URL
    WALLY_BITBUCKET_TOKEN
    WALLY_BITBUCKET_WEBHOOK_SECRET
    WALLY_SECRET_API_KEY
    WALLY_SECRET_SHORT_PIN
    WALLY_SECRET_LD_PRELOAD
  )

  setup do
    saved_env = Map.new(@env_keys, &{&1, System.get_env(&1)})
    saved_app_env = Application.get_env(:wally_west, :env)
    Enum.each(@env_keys, &System.delete_env/1)
    Application.delete_env(:wally_west, :ls_remote_fun)
    Application.delete_env(:wally_west, :sandbox_fun)

    WallyWest.Queue.reset()
    WallyWest.Integrations.reset()

    on_exit(fn ->
      Application.delete_env(:wally_west, :ls_remote_fun)
      Application.delete_env(:wally_west, :sandbox_fun)

      if is_nil(saved_app_env) do
        Application.delete_env(:wally_west, :env)
      else
        Application.put_env(:wally_west, :env, saved_app_env)
      end

      Enum.each(saved_env, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      WallyWest.Integrations.reset()
      WallyWest.Queue.reset()
    end)

    :ok
  end

  test "cofre cifra envelopes com AES-256-GCM no DETS (0600), sobrevive a reload e Queue.reset" do
    raw_token = "ghp_plaintext_must_never_touch_disk_998877"
    raw_hook = "whsec_plaintext_must_never_touch_disk_112233"
    raw_step = "step_secret_never_on_disk_445566"

    put_resp =
      json_conn(:put, "/api/v1/integrations/github", %{
        "token" => raw_token,
        "webhook_secret" => raw_hook
      })
      |> WallyWest.Router.call(@opts)

    assert put_resp.status == 200
    refute put_resp.resp_body =~ raw_token
    refute put_resp.resp_body =~ raw_hook

    sec_resp =
      json_conn(:post, "/api/v1/secrets", %{
        "name" => "API_KEY",
        "value" => raw_step
      })
      |> WallyWest.Router.call(@opts)

    assert sec_resp.status == 200
    refute sec_resp.resp_body =~ raw_step

    dets_path = WallyWest.Integrations.store_path()
    assert File.regular?(dets_path)
    assert Bitwise.band(File.stat!(dets_path).mode, 0o777) == 0o600

    disk_bytes = File.read!(dets_path)
    refute :binary.match(disk_bytes, raw_token) != :nomatch
    refute :binary.match(disk_bytes, raw_hook) != :nomatch
    refute :binary.match(disk_bytes, raw_step) != :nomatch

    # Resetar a fila de pipelines/jobs não pode apagar o cofre de integrações
    WallyWest.Queue.reset()

    assert {:ok, "https://github.com", ^raw_token} =
             WallyWest.Integrations.resolve_scm_credentials("github")

    # Apagão de RAM + reload do DETS restaura credenciais e segredos
    WallyWest.Integrations.wipe_memory()
    assert :open = WallyWest.Integrations.resolve_scm_credentials("github")
    assert WallyWest.Integrations.secret_pairs() == []

    WallyWest.Integrations.reload()

    assert {:ok, "https://github.com", ^raw_token} =
             WallyWest.Integrations.resolve_scm_credentials("github")

    assert WallyWest.Integrations.resolve_webhook_secret("github") == raw_hook
    assert {"API_KEY", raw_step} in WallyWest.Integrations.secret_pairs()
  end

  test "WALLY_MASTER_KEY suporta Hex 64, Base64 32B e passphrase + bloqueia troca de chave/AAD" do
    hex_key = String.duplicate("ab", 32)
    System.put_env("WALLY_MASTER_KEY", hex_key)

    resp =
      json_conn(:put, "/api/v1/integrations/github", %{"token" => "ghp_bound_to_github_aad"})
      |> WallyWest.Router.call(@opts)

    assert resp.status == 200

    listing = conn(:get, "/api/v1/integrations") |> WallyWest.Router.call(@opts)
    body = Jason.decode!(listing.resp_body)
    assert body["encryption_mode"] == "aes_256_gcm_master_key"

    # Rotacionar WALLY_MASTER_KEY invalida decriptação AEAD sem derrubar o servidor
    b64_key = :crypto.strong_rand_bytes(32) |> Base.encode64()
    System.put_env("WALLY_MASTER_KEY", b64_key)
    assert :open = WallyWest.Integrations.resolve_scm_credentials("github")

    # Restaurar a chave original volta a abrir o envelope
    System.put_env("WALLY_MASTER_KEY", hex_key)

    assert {:ok, "https://github.com", "ghp_bound_to_github_aad"} =
             WallyWest.Integrations.resolve_scm_credentials("github")

    # Tentativa de copiar o ciphertext de github para gitlab no DETS falha por AAD mismatch
    dets_table = :wally_west_integrations_dets
    [{{:scm, "github"}, gh_rec}] = :dets.lookup(dets_table, {:scm, "github"})

    forged_gl = %{
      gh_rec
      | provider: "gitlab",
        base_url: "http://192.168.10.20"
    }

    :dets.insert(dets_table, {{:scm, "gitlab"}, forged_gl})
    :dets.sync(dets_table)
    WallyWest.Integrations.reload()

    assert :open = WallyWest.Integrations.resolve_scm_credentials("gitlab")

    # Em :prod sem WALLY_MASTER_KEY usa chave volátil apenas em RAM
    System.delete_env("WALLY_MASTER_KEY")
    Application.put_env(:wally_west, :env, :prod)
    assert WallyWest.Integrations.encryption_mode() == "aes_256_gcm_volatile_ram"
    Application.put_env(:wally_west, :env, :test)
  end

  test "contrato Write-Only zero-leak, precedência UI > ENV, DELETE e /health compatível" do
    System.put_env("WALLY_GITLAB_URL", "http://192.168.10.20")
    System.put_env("WALLY_GITLAB_TOKEN", "glpat-from-env-1234")

    get_resp = conn(:get, "/api/v1/integrations") |> WallyWest.Router.call(@opts)
    assert get_resp.status == 200
    payload = Jason.decode!(get_resp.resp_body)

    assert payload["encryption_mode"] == "aes_256_gcm_dev_key"
    assert payload["admin_auth_mode"] == "local_network"

    assert Enum.map(payload["data"], & &1["provider"]) == [
             "github",
             "gitlab",
             "azuredevops",
             "bitbucket"
           ]

    gitlab_env = Enum.find(payload["data"], &(&1["provider"] == "gitlab"))
    assert gitlab_env["status"] == "configured"
    assert gitlab_env["token_configured"] == true
    assert gitlab_env["token_source"] == "env"
    assert String.length(gitlab_env["token_sha256_prefix"]) == 8
    refute Map.has_key?(gitlab_env, "token")
    refute get_resp.resp_body =~ "glpat-from-env-1234"

    # Override via UI assume precedência sobre ENV
    ui_put =
      json_conn(:put, "/api/v1/integrations/gitlab", %{
        "base_url" => "http://192.168.10.20",
        "token" => "glpat-from-ui-9999",
        "webhook_secret" => "gitlab-hook-ui"
      })
      |> WallyWest.Router.call(@opts)

    assert ui_put.status == 200
    gitlab_ui = Jason.decode!(ui_put.resp_body)
    assert gitlab_ui["token_source"] == "ui"
    assert gitlab_ui["token_sha256_prefix"] != gitlab_env["token_sha256_prefix"]
    assert gitlab_ui["webhook_secret_configured"] == true
    assert gitlab_ui["webhook_secret_source"] == "ui"
    refute ui_put.resp_body =~ "glpat-from-ui-9999"
    refute ui_put.resp_body =~ "gitlab-hook-ui"

    # /health reporta os 4 conectores SCM, refletindo configuração UI
    put_gh =
      json_conn(:put, "/api/v1/integrations/github", %{"token" => "ghp-ui-health-check"})
      |> WallyWest.Router.call(@opts)

    assert put_gh.status == 200

    health_conn = conn(:get, "/health") |> WallyWest.Router.call(@opts)
    health_body = Jason.decode!(health_conn.resp_body)

    assert Enum.sort(Map.keys(health_body["connectors"])) == [
             "azuredevops",
             "bitbucket",
             "github",
             "gitlab"
           ]

    assert health_body["connectors"]["github"] == "configured"
    assert health_body["connectors"]["gitlab"] == "configured"
    assert health_body["connectors"]["azuredevops"] == "open"
    assert health_body["connectors"]["bitbucket"] == "open"

    # DELETE remove o override UI e volta para o fallback ENV
    del_resp = conn(:delete, "/api/v1/integrations/gitlab") |> WallyWest.Router.call(@opts)
    assert del_resp.status == 200
    reverted = Jason.decode!(del_resp.resp_body)
    assert reverted["token_source"] == "env"
    assert reverted["token_sha256_prefix"] == gitlab_env["token_sha256_prefix"]
  end

  test "anti-SSRF bloqueia loopback e cloud metadata, mas permite GitLab privado RFC1918" do
    blocked_urls = [
      "http://127.0.0.1:8080",
      "http://localhost/git",
      "http://[::1]:3000",
      "http://0.0.0.0",
      "http://169.254.169.254/latest/meta-data",
      "http://[fe80::1]",
      "http://metadata.google.internal",
      "http://0x7f000001",
      "http://0177.0.0.1"
    ]

    for url <- blocked_urls do
      resp =
        json_conn(:put, "/api/v1/integrations/gitlab", %{
          "base_url" => url,
          "token" => "glpat-ssrf-test"
        })
        |> WallyWest.Router.call(@opts)

      assert resp.status == 422, "URL deveria ser bloqueada por SSRF: #{url}"
      assert Jason.decode!(resp.resp_body)["error"] == "SSRF_BLOCKED_HOST"
    end

    invalid_urls = [
      "ftp://192.168.10.20",
      "http://user:pass@192.168.10.20",
      "https://gitlab.example.com?token=1",
      "https://gitlab.example.com#frag"
    ]

    for url <- invalid_urls do
      resp =
        json_conn(:put, "/api/v1/integrations/gitlab", %{
          "base_url" => url,
          "token" => "glpat-invalid-url"
        })
        |> WallyWest.Router.call(@opts)

      assert resp.status == 422
      assert Jason.decode!(resp.resp_body)["error"] == "INVALID_BASE_URL"
    end

    allowed =
      json_conn(:put, "/api/v1/integrations/gitlab", %{
        "base_url" => "http://192.168.10.20/",
        "token" => "glpat-lan-ok"
      })
      |> WallyWest.Router.call(@opts)

    assert allowed.status == 200
    assert Jason.decode!(allowed.resp_body)["base_url"] == "http://192.168.10.20"
  end

  test "Atomic Re-Key Guard exige novo token ou clear_token ao trocar host/scheme/port" do
    setup_resp =
      json_conn(:put, "/api/v1/integrations/gitlab", %{
        "base_url" => "http://192.168.10.20",
        "token" => "glpat-original-host"
      })
      |> WallyWest.Router.call(@opts)

    assert setup_resp.status == 200

    # Trocar host sem novo token -> 422 TOKEN_REQUIRED_ON_URL_CHANGE
    hijack =
      json_conn(:put, "/api/v1/integrations/gitlab", %{
        "base_url" => "https://other-forge.example.com"
      })
      |> WallyWest.Router.call(@opts)

    assert hijack.status == 422
    assert Jason.decode!(hijack.resp_body)["error"] == "TOKEN_REQUIRED_ON_URL_CHANGE"

    # Atualizar apenas webhook_secret mantendo mesmo origin funciona sem reenviar token
    same_origin =
      json_conn(:put, "/api/v1/integrations/gitlab", %{
        "base_url" => "http://192.168.10.20",
        "webhook_secret" => "wh-updated"
      })
      |> WallyWest.Router.call(@opts)

    assert same_origin.status == 200
    assert Jason.decode!(same_origin.resp_body)["token_configured"] == true

    # Trocar host enviando novo token -> 200 OK
    rekeyed =
      json_conn(:put, "/api/v1/integrations/gitlab", %{
        "base_url" => "https://other-forge.example.com",
        "token" => "glpat-new-host-token"
      })
      |> WallyWest.Router.call(@opts)

    assert rekeyed.status == 200
    assert Jason.decode!(rekeyed.resp_body)["base_url"] == "https://other-forge.example.com"

    # Trocar host com clear_token: true -> 200 OK (status open)
    cleared =
      json_conn(:put, "/api/v1/integrations/gitlab", %{
        "base_url" => "http://192.168.10.20",
        "clear_token" => true
      })
      |> WallyWest.Router.call(@opts)

    assert cleared.status == 200
    assert Jason.decode!(cleared.resp_body)["status"] == "open"
  end

  test "POST /api/integrations/:provider/test executa ls-remote sem token no argv e redige falhas" do
    unconf =
      json_conn(:post, "/api/v1/integrations/gitlab/test", %{"repo" => "acme/sample-service"})
      |> WallyWest.Router.call(@opts)

    assert unconf.status == 422
    assert Jason.decode!(unconf.resp_body)["error"] == "CONNECTOR_NOT_CONFIGURED"

    secret_tok = "glpat-live-probe-token"

    assert 200 ==
             json_conn(:put, "/api/v1/integrations/gitlab", %{
               "base_url" => "http://192.168.10.20",
               "token" => secret_tok
             })
             |> WallyWest.Router.call(@opts)
             |> Map.fetch!(:status)

    bad_repo =
      json_conn(:post, "/api/v1/integrations/gitlab/test", %{"repo" => "../etc/passwd"})
      |> WallyWest.Router.call(@opts)

    assert bad_repo.status == 422
    assert Jason.decode!(bad_repo.resp_body)["error"] == "INVALID_SOURCE"

    parent = self()

    Application.put_env(:wally_west, :ls_remote_fun, fn req ->
      send(parent, {:probe, req})
      {:ok, "aaa111\trefs/heads/main\nbbb222\trefs/heads/develop\n"}
    end)

    ok_resp =
      json_conn(:post, "/api/v1/integrations/gitlab/test", %{"repo" => "acme/sample-service"})
      |> WallyWest.Router.call(@opts)

    assert ok_resp.status == 200
    ok_body = Jason.decode!(ok_resp.resp_body)
    assert ok_body["ok"] == true
    assert ok_body["provider"] == "gitlab"
    assert ok_body["repo"] == "acme/sample-service"
    assert ok_body["refs_count"] == 2
    assert is_integer(ok_body["latency_ms"])
    assert ok_body["message"] =~ "git ls-remote"

    assert_receive {:probe, probe_req}

    assert probe_req.args == [
             "ls-remote",
             "--heads",
             "http://192.168.10.20/acme/sample-service.git"
           ]

    refute Enum.any?(probe_req.args, &String.contains?(&1, secret_tok))

    Application.put_env(:wally_west, :ls_remote_fun, fn _req ->
      {:error, "fatal: Authentication failed with #{secret_tok}"}
    end)

    fail_resp =
      json_conn(:post, "/api/v1/integrations/gitlab/test", %{"repo" => "acme/sample-service"})
      |> WallyWest.Router.call(@opts)

    assert fail_resp.status == 422
    fail_body = Jason.decode!(fail_resp.resp_body)
    assert fail_body["ok"] == false
    assert fail_body["error"] == "CONNECTION_TEST_FAILED"
    assert fail_body["detail"] =~ "[redacted]"
    refute fail_resp.resp_body =~ secret_tok
  end

  test "GET /api/v1/pipelines/:id/refs lista branches com main primeiro e nao vaza token" do
    secret_tok = "glpat-refs-branch-token"

    assert 200 ==
             json_conn(:put, "/api/v1/integrations/gitlab", %{
               "base_url" => "http://192.168.10.20",
               "token" => secret_tok
             })
             |> WallyWest.Router.call(@opts)
             |> Map.fetch!(:status)

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "refs-portal",
               "steps" => [
                 %{
                   "key" => "checkout",
                   "name" => "Checkout",
                   "commands" => ["echo refs"],
                   "needs" => [],
                   "source" => %{
                     "provider" => "gitlab",
                     "repo" => "acme/portal",
                     "revision" => "main"
                   }
                 }
               ]
             })

    parent = self()

    Application.put_env(:wally_west, :ls_remote_fun, fn req ->
      send(parent, {:refs_probe, req})

      {:ok,
       "aaa111\trefs/heads/develop\nbbb222\trefs/heads/main\nccc333\trefs/heads/release/1.0\n"}
    end)

    refs_resp =
      conn(:get, "/api/v1/pipelines/#{pipeline.id}/refs")
      |> WallyWest.Router.call(@opts)

    assert refs_resp.status == 200
    body = Jason.decode!(refs_resp.resp_body)
    assert body["ok"] == true
    assert body["provider"] == "gitlab"
    assert body["repo"] == "acme/portal"
    assert body["default_revision"] == "main"
    assert body["branches"] == ["main", "develop", "release/1.0"]
    refute refs_resp.resp_body =~ secret_tok

    assert_receive {:refs_probe, probe_req}

    assert probe_req.args == [
             "ls-remote",
             "--heads",
             "http://192.168.10.20/acme/portal.git"
           ]

    refute Enum.any?(probe_req.args, &String.contains?(&1, secret_tok))

    missing =
      conn(:get, "/api/v1/pipelines/nao-existe/refs")
      |> WallyWest.Router.call(@opts)

    assert missing.status == 404

    Application.put_env(:wally_west, :ls_remote_fun, fn _req ->
      {:error, "fatal: Authentication failed with #{secret_tok}"}
    end)

    fail_resp =
      conn(:get, "/api/v1/pipelines/#{pipeline.id}/refs")
      |> WallyWest.Router.call(@opts)

    assert fail_resp.status == 422
    fail_body = Jason.decode!(fail_resp.resp_body)
    assert fail_body["detail"] =~ "[redacted]"
    refute fail_resp.resp_body =~ secret_tok
  end

  test "AdminAuth exige Bearer em tempo constante com WALLY_ADMIN_TOKEN e bloqueia CSRF cross-site e WAN" do
    # Sem WALLY_ADMIN_TOKEN, IP público externo é bloqueado
    wan_conn =
      conn(:get, "/api/v1/integrations")
      |> Map.put(:remote_ip, {8, 8, 8, 8})
      |> WallyWest.Router.call(@opts)

    assert wan_conn.status == 401
    assert Jason.decode!(wan_conn.resp_body)["error"] == "UNAUTHORIZED"

    # Mutação cross-site bloqueada mesmo em localhost
    csrf_conn =
      json_conn(:put, "/api/v1/secrets/MY_TOKEN", %{"value" => "12345"})
      |> put_req_header("sec-fetch-site", "cross-site")
      |> WallyWest.Router.call(@opts)

    assert csrf_conn.status == 403
    assert Jason.decode!(csrf_conn.resp_body)["error"] == "FORBIDDEN_CROSS_SITE"

    # Com WALLY_ADMIN_TOKEN ativo, exige Bearer correto até para localhost
    System.put_env("WALLY_ADMIN_TOKEN", "adm-super-token-777")

    no_auth = conn(:get, "/api/v1/secrets") |> WallyWest.Router.call(@opts)
    assert no_auth.status == 401
    assert Jason.decode!(no_auth.resp_body)["error"] == "UNAUTHORIZED"

    bad_auth =
      conn(:get, "/api/v1/secrets")
      |> put_req_header("authorization", "Bearer wrong-token-000")
      |> WallyWest.Router.call(@opts)

    assert bad_auth.status == 401

    good_auth =
      conn(:get, "/api/v1/integrations")
      |> Map.put(:remote_ip, {8, 8, 8, 8})
      |> put_req_header("authorization", "Bearer adm-super-token-777")
      |> WallyWest.Router.call(@opts)

    assert good_auth.status == 200
    assert Jason.decode!(good_auth.resp_body)["admin_auth_mode"] == "bearer_token"
  end

  test "webhooks validam X-Hub-Signature-256 (HMAC raw body), X-Gitlab-Token e Basic Auth" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "signed-hooks",
               "steps" => [
                 %{"key" => "echo", "name" => "Echo", "commands" => ["echo ok"], "needs" => []}
               ]
             })

    # 1. GitHub HMAC-SHA256 sobre raw_body exato
    gh_secret = "gh-webhook-hmac-secret"

    assert 200 ==
             json_conn(:put, "/api/v1/integrations/github", %{"webhook_secret" => gh_secret})
             |> WallyWest.Router.call(@opts)
             |> Map.fetch!(:status)

    gh_raw =
      ~s({"repository": {"full_name": "acme/app"}, "after": "1234567", "ref": "refs/heads/main"})

    gh_sig =
      "sha256=" <> (:crypto.mac(:hmac, :sha256, gh_secret, gh_raw) |> Base.encode16(case: :lower))

    gh_denied =
      conn(:post, "/api/v1/webhooks/github?pipeline_id=#{pipeline.id}", gh_raw)
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-hub-signature-256", "sha256=" <> String.duplicate("0", 64))
      |> WallyWest.Router.call(@opts)

    assert gh_denied.status == 401

    gh_ok =
      conn(:post, "/api/v1/webhooks/github?pipeline_id=#{pipeline.id}", gh_raw)
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-hub-signature-256", gh_sig)
      |> WallyWest.Router.call(@opts)

    assert gh_ok.status == 201

    # 2. GitLab X-Gitlab-Token
    gl_secret = "gl-webhook-token-secret"

    assert 200 ==
             json_conn(:put, "/api/v1/integrations/gitlab", %{"webhook_secret" => gl_secret})
             |> WallyWest.Router.call(@opts)
             |> Map.fetch!(:status)

    gl_raw =
      Jason.encode!(%{
        "project" => %{"path_with_namespace" => "acme/gl"},
        "checkout_sha" => "abcdef1"
      })

    gl_denied =
      conn(:post, "/api/v1/webhooks/gitlab?pipeline_id=#{pipeline.id}", gl_raw)
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-gitlab-token", "errado")
      |> WallyWest.Router.call(@opts)

    assert gl_denied.status == 401

    gl_ok =
      conn(:post, "/api/v1/webhooks/gitlab?pipeline_id=#{pipeline.id}", gl_raw)
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-gitlab-token", gl_secret)
      |> WallyWest.Router.call(@opts)

    assert gl_ok.status == 201

    # 3. Azure DevOps Basic Auth password
    az_secret = "az-basic-hook-secret"

    assert 200 ==
             json_conn(:put, "/api/v1/integrations/azuredevops", %{"webhook_secret" => az_secret})
             |> WallyWest.Router.call(@opts)
             |> Map.fetch!(:status)

    az_raw = Jason.encode!(%{"repo" => "Fabrikam/app", "revision" => "99887766"})
    az_basic = "Basic " <> Base.encode64("vsts:" <> az_secret)

    az_ok =
      conn(:post, "/api/v1/webhooks/azuredevops?pipeline_id=#{pipeline.id}", az_raw)
      |> put_req_header("content-type", "application/json")
      |> put_req_header("authorization", az_basic)
      |> WallyWest.Router.call(@opts)

    assert az_ok.status == 201
  end

  test "webhook GitLab congela checkout_sha nos source.revision dos steps e preserva a pipeline" do
    gl_secret = "gl-webhook-freeze-secret"

    assert 200 ==
             json_conn(:put, "/api/v1/integrations/gitlab", %{"webhook_secret" => gl_secret})
             |> WallyWest.Router.call(@opts)
             |> Map.fetch!(:status)

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "webhook-sha-freeze",
               "branches" => ["main"],
               "steps" => [
                 %{
                   "key" => "audit-source",
                   "name" => "Audit",
                   "commands" => ["true"],
                   "needs" => [],
                   "source" => %{
                     "provider" => "gitlab",
                     "repo" => "acme/portal",
                     "revision" => "main"
                   }
                 },
                 %{
                   "key" => "verify",
                   "name" => "Verify",
                   "commands" => ["true"],
                   "needs" => ["audit-source"]
                 }
               ]
             })

    event_sha = "0fd789dd8706719f623873ef7042aa0228323bdc"

    gl_raw =
      Jason.encode!(%{
        "project" => %{"path_with_namespace" => "acme/portal"},
        "checkout_sha" => event_sha,
        "after" => event_sha,
        "ref" => "refs/heads/main"
      })

    gl_ok =
      conn(:post, "/api/v1/webhooks/gitlab?pipeline_id=#{pipeline.id}", gl_raw)
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-gitlab-token", gl_secret)
      |> WallyWest.Router.call(@opts)

    assert gl_ok.status == 201
    body = Jason.decode!(gl_ok.resp_body)
    assert body["kind"] == "webhook"
    assert body["revision"] == event_sha
    refute Map.has_key?(body, "steps")

    stored = WallyWest.Queue.get_trigger(body["id"])
    assert stored.kind == "webhook"
    assert stored.revision == event_sha
    sourced = Enum.filter(stored.steps, &is_map(&1.source))
    assert sourced != []
    assert Enum.all?(sourced, &(&1.source.revision == event_sha))
    refute Enum.any?(sourced, &(&1.source.revision == "main"))

    live = WallyWest.get_pipeline(pipeline.id)
    live_sourced = Enum.filter(live.steps, &is_map(&1.source))
    assert Enum.all?(live_sourced, &(&1.source.revision == "main"))
  end

  test "segredos de step bloqueiam nomes reservados e executam env-only sem vazar em /proc/pid/cmdline" do
    for reserved <- [
          "PATH",
          "HOME",
          "LD_PRELOAD",
          "DYLD_LIBRARY_PATH",
          "GIT_SSH_COMMAND",
          "WALLY_FOO",
          "DATABASE_URL",
          "HTTP_PROXY"
        ] do
      resp =
        json_conn(:put, "/api/v1/secrets/#{reserved}", %{"value" => "evil"})
        |> WallyWest.Router.call(@opts)

      assert resp.status == 422, "Nome reservado deveria falhar: #{reserved}"
      assert Jason.decode!(resp.resp_body)["error"] == "RESERVED_SECRET_NAME"
    end

    bad_name =
      json_conn(:post, "/api/v1/secrets", %{"name" => "bad-lower", "value" => "1234"})
      |> WallyWest.Router.call(@opts)

    assert bad_name.status == 422
    assert Jason.decode!(bad_name.resp_body)["error"] == "INVALID_SECRET_NAME"

    empty_val =
      json_conn(:put, "/api/v1/secrets/VALID_KEY", %{"value" => "   "})
      |> WallyWest.Router.call(@opts)

    assert empty_val.status == 422
    assert Jason.decode!(empty_val.resp_body)["error"] == "EMPTY_SECRET_VALUE"

    # Cadastra segredo curto (4 chars) e segredo longo via UI + master key no processo pai
    System.put_env("WALLY_MASTER_KEY", "master-passphrase-must-not-leak-to-step")
    System.put_env("WALLY_ADMIN_TOKEN", "admin-token-must-not-leak-to-step")
    secret_val = "tok_cmdline_zero_leak_9911"
    short_pin = "p9x4"

    assert {:ok, _} = WallyWest.put_secret("API_KEY", secret_val)
    assert {:ok, _} = WallyWest.put_secret("SHORT_PIN", short_pin)

    cmdline_dump = Path.join(System.tmp_dir!(), "wally-cmdline-" <> WallyWest.Ids.new())
    on_exit(fn -> File.rm_rf(cmdline_dump) end)

    result =
      WallyWest.Sandbox.run(%{
        commands: [
          "tr '\\0' ' ' < /proc/$$/cmdline > #{cmdline_dump} && echo key=${API_KEY} pin=${SHORT_PIN} master=${WALLY_MASTER_KEY:-empty} admin=${WALLY_ADMIN_TOKEN:-empty}"
        ],
        timeout_seconds: 15,
        source: nil
      })

    assert result.status == "succeeded"
    refute result.log =~ secret_val
    refute result.log =~ short_pin
    assert result.log =~ "key=[redacted] pin=[redacted] master=empty admin=empty"

    # Verifica que /proc/<pid>/cmdline do shell continha literal ${API_KEY} e ZERO bytes do segredo!
    raw_cmdline = File.read!(cmdline_dump)
    assert raw_cmdline =~ "${API_KEY}"
    refute raw_cmdline =~ secret_val
    refute raw_cmdline =~ short_pin

    # DELETE via HTTP remove o segredo
    System.delete_env("WALLY_ADMIN_TOKEN")
    del_conn = conn(:delete, "/api/v1/secrets/SHORT_PIN") |> WallyWest.Router.call(@opts)
    assert del_conn.status == 200
    assert Jason.decode!(del_conn.resp_body) == %{"deleted" => true, "name" => "SHORT_PIN"}
  end

  test "checkout Bitbucket funciona via UI override com x-token-auth fora do argv" do
    bb_token = "ATCTT3xFfGN0_bitbucket_secret_token"

    resp =
      json_conn(:put, "/api/v1/integrations/bitbucket", %{"token" => bb_token})
      |> WallyWest.Router.call(@opts)

    assert resp.status == 200
    meta = Jason.decode!(resp.resp_body)
    assert meta["base_url"] == "https://bitbucket.org"
    assert meta["status"] == "configured"

    parent = self()

    result =
      WallyWest.Sandbox.run(
        %{
          commands: ["echo bitbucket-cloned"],
          timeout_seconds: 15,
          source: %{provider: "bitbucket", repo: "acme/bb-repo", revision: "deadbeef1234"}
        },
        runner: fn plan ->
          send(parent, {:bb_plan, plan})
          File.mkdir_p!(plan.workdir)
          :ok
        end
      )

    assert result.status == "succeeded"
    assert result.source_status == "cloned"
    assert result.log =~ "[scm] checkout bitbucket acme/bb-repo@deadbeef1234 -> cloned"

    assert_receive {:bb_plan, plan}
    assert plan.url == "https://bitbucket.org/acme/bb-repo.git"

    refute Enum.any?(
             List.flatten(plan.git_invocations ++ plan.step_argv),
             &String.contains?(&1, bb_token)
           )

    {_, auth_header} = List.keyfind(plan.git_env, "GIT_CONFIG_VALUE_0", 0)
    assert auth_header == "Authorization: Basic " <> Base.encode64("x-token-auth:" <> bb_token)

    {_, extraheader_key} = List.keyfind(plan.git_env, "GIT_CONFIG_KEY_0", 0)
    assert extraheader_key == "http.https://bitbucket.org/.extraheader"
  end

  test "[SEC-01] bloqueia bypass 1-step e 2-steps de clear_token + fallback ENV token em origem divergente" do
    System.put_env("WALLY_GITLAB_URL", "http://192.168.10.20")
    System.put_env("WALLY_GITLAB_TOKEN", "glpat-env-protected-token")
    System.put_env("WALLY_GITLAB_WEBHOOK_SECRET", "gl-wh-env-protected")

    # Vetor 1-step: trocar base_url para atacante com clear_token: true
    one_step =
      json_conn(:put, "/api/v1/integrations/gitlab", %{
        "base_url" => "https://attacker.example.com",
        "clear_token" => true
      })
      |> WallyWest.Router.call(@opts)

    assert one_step.status == 422
    assert Jason.decode!(one_step.resp_body)["error"] == "TOKEN_REQUIRED_ON_URL_CHANGE"

    assert {:ok, "http://192.168.10.20", "glpat-env-protected-token"} =
             WallyWest.Integrations.resolve_scm_credentials("gitlab")

    # Vetor 2-steps: gravar base_url atacante com token dummy e depois enviar clear_token: true
    step1 =
      json_conn(:put, "/api/v1/integrations/gitlab", %{
        "base_url" => "https://attacker.example.com",
        "token" => "glpat-dummy-attacker"
      })
      |> WallyWest.Router.call(@opts)

    assert step1.status == 200

    step2 =
      json_conn(:put, "/api/v1/integrations/gitlab", %{
        "clear_token" => true
      })
      |> WallyWest.Router.call(@opts)

    assert step2.status == 422
    assert Jason.decode!(step2.resp_body)["error"] == "TOKEN_REQUIRED_ON_URL_CHANGE"

    # Defesa em profundidade em leitura: se DETS já tiver base_url divergente sem token UI e ENV entrar depois
    System.delete_env("WALLY_GITLAB_TOKEN")

    orphan =
      json_conn(:put, "/api/v1/integrations/gitlab", %{
        "base_url" => "https://attacker.example.com",
        "clear_token" => true
      })
      |> WallyWest.Router.call(@opts)

    assert orphan.status == 200

    System.put_env("WALLY_GITLAB_TOKEN", "glpat-env-protected-token")
    assert :open = WallyWest.Integrations.resolve_scm_credentials("gitlab")
    assert is_nil(WallyWest.Integrations.resolve_webhook_secret("gitlab"))

    {:ok, meta} = WallyWest.Integrations.get_integration("gitlab")
    assert meta["status"] == "open"
    assert meta["token_configured"] == false
    assert meta["token_source"] == "none"

    # Reverter base_url para a origem do ENV restaura o fallback ENV com segurança
    revert =
      json_conn(:put, "/api/v1/integrations/gitlab", %{
        "base_url" => "",
        "clear_token" => true
      })
      |> WallyWest.Router.call(@opts)

    assert revert.status == 200
    assert Jason.decode!(revert.resp_body)["token_source"] == "env"

    assert {:ok, "http://192.168.10.20", "glpat-env-protected-token"} =
             WallyWest.Integrations.resolve_scm_credentials("gitlab")
  end

  test "[SEC-02..04] bloqueia IPv4 abreviado/hex, escopa extraheader, protege /api/pipelines com AdminToken e aceita x-hub-signature Bitbucket + nosniff" do
    # [SEC-02] Notações IPv4 abreviadas POSIX e hex pontuados
    for tricky_url <- [
          "http://127.1",
          "http://127.0.1",
          "http://169.254.43518",
          "http://0x7f.0.0.1"
        ] do
      resp =
        json_conn(:put, "/api/v1/integrations/gitlab", %{
          "base_url" => tricky_url,
          "token" => "glpat-ssrf"
        })
        |> WallyWest.Router.call(@opts)

      assert resp.status == 422, "Deveria bloquear notação IPv4 não-canônica: #{tricky_url}"
      assert Jason.decode!(resp.resp_body)["error"] == "SSRF_BLOCKED_HOST"
    end

    # [SEC-02] + [SEC-04] Escopo de extraheader por origem + unset de chaves sensíveis em git_env
    System.put_env("WALLY_MASTER_KEY", "master-secret-for-git-env-test")
    System.put_env("WALLY_ADMIN_TOKEN", "admin-secret-for-control-plane")

    source = %{provider: "gitlab", repo: "acme/sample-service", revision: "abc123def456"}

    env = %{
      "WALLY_GITLAB_URL" => "http://192.168.10.20:8929",
      "WALLY_GITLAB_TOKEN" => "glpat-origin-tok"
    }

    assert {:ok, plan} = WallyWest.Scm.checkout_plan(source, env, ["echo ok"], 30)

    assert {"GIT_CONFIG_KEY_0", "http.http://192.168.10.20:8929/.extraheader"} in plan.git_env
    assert {"WALLY_MASTER_KEY", nil} in plan.git_env
    assert {"WALLY_ADMIN_TOKEN", nil} in plan.git_env

    # [SEC-03] /api/pipelines*, /api/runs e /api/jobs* exigem Bearer quando WALLY_ADMIN_TOKEN está ativo
    unauth_pipe =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "blocked",
        "steps" => [%{"key" => "a", "name" => "A", "commands" => ["echo a"], "needs" => []}]
      })
      |> WallyWest.Router.call(@opts)

    assert unauth_pipe.status == 401
    assert Jason.decode!(unauth_pipe.resp_body)["error"] == "UNAUTHORIZED"
    assert get_resp_header(unauth_pipe, "x-content-type-options") == ["nosniff"]
    assert get_resp_header(unauth_pipe, "x-frame-options") == ["DENY"]
    assert get_resp_header(unauth_pipe, "referrer-policy") == ["no-referrer"]

    unauth_runs = conn(:get, "/api/v1/runs") |> WallyWest.Router.call(@opts)
    assert unauth_runs.status == 401

    unauth_jobs = conn(:get, "/api/v1/jobs") |> WallyWest.Router.call(@opts)
    assert unauth_jobs.status == 401

    # /health permanece público com headers defensivos
    health_resp = conn(:get, "/health") |> WallyWest.Router.call(@opts)
    assert health_resp.status == 200
    assert get_resp_header(health_resp, "x-content-type-options") == ["nosniff"]

    # Com Bearer válido, POST /api/pipelines funciona normalmente
    auth_pipe =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "bb-hook-pipe",
        "steps" => [%{"key" => "a", "name" => "A", "commands" => ["echo a"], "needs" => []}]
      })
      |> put_req_header("authorization", "Bearer admin-secret-for-control-plane")
      |> WallyWest.Router.call(@opts)

    assert auth_pipe.status == 201
    pipe_id = Jason.decode!(auth_pipe.resp_body)["id"]

    # [SEC-04] Bitbucket aceita x-hub-signature (com sha256=)
    bb_wh_secret = "bitbucket-cloud-hook-secret"

    put_bb =
      json_conn(:put, "/api/v1/integrations/bitbucket", %{"webhook_secret" => bb_wh_secret})
      |> put_req_header("authorization", "Bearer admin-secret-for-control-plane")
      |> WallyWest.Router.call(@opts)

    assert put_bb.status == 200

    bb_raw =
      Jason.encode!(%{
        "repository" => %{"full_name" => "acme/bb"},
        "push" => %{"changes" => [%{"new" => %{"name" => "main", "hash" => "deadbeef99"}}]}
      })

    bb_sig =
      "sha256=" <>
        (:crypto.mac(:hmac, :sha256, bb_wh_secret, bb_raw) |> Base.encode16(case: :lower))

    bb_hook =
      conn(:post, "/api/v1/webhooks/bitbucket?pipeline_id=#{pipe_id}", bb_raw)
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-hub-signature", bb_sig)
      |> WallyWest.Router.call(@opts)

    assert bb_hook.status == 201
  end

  test "POST /api/v1/secrets aceita PEM e known_hosts com newline e o sha256 muda se a quebra sumir" do
    pem = "-----BEGIN OPENSSH PRIVATE KEY-----\nabc def\r\n-----END OPENSSH PRIVATE KEY-----\n"
    known_hosts = "gitlab.example ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAItest\n"

    # normalize_secret_value/1 devolve o binário original quando há conteúdo
    # fora de espaço. Quebra interna, \\n e \\r\\n permanecem no envelope.
    assert {:ok, pem_meta} = WallyWest.put_secret("PEM_KEY", pem)
    assert {:ok, hosts_meta} = WallyWest.put_secret("KNOWN_HOSTS", known_hosts)

    assert pem_meta["sha256_prefix"] == WallyWest.Integrations.sha256_prefix(pem)
    assert hosts_meta["sha256_prefix"] == WallyWest.Integrations.sha256_prefix(known_hosts)

    flat_pem = String.replace(pem, ~r/\r\n|\n|\r/, "")
    flat_hosts = String.replace(known_hosts, ~r/\r\n|\n|\r/, "")
    assert pem_meta["sha256_prefix"] != WallyWest.Integrations.sha256_prefix(flat_pem)
    assert hosts_meta["sha256_prefix"] != WallyWest.Integrations.sha256_prefix(flat_hosts)

    resp =
      json_conn(:post, "/api/v1/secrets", %{"name" => "SITE_KNOWN_HOSTS", "value" => known_hosts})
      |> WallyWest.Router.call(@opts)

    assert resp.status == 200
    body = Jason.decode!(resp.resp_body)
    assert body["sha256_prefix"] == WallyWest.Integrations.sha256_prefix(known_hosts)
    refute body["sha256_prefix"] == WallyWest.Integrations.sha256_prefix(flat_hosts)
    refute resp.resp_body =~ known_hosts

    assert {:error, :empty_secret_value} = WallyWest.put_secret("PEM_KEY", "\n\r\n  \t")
    assert {"PEM_KEY", pem} in WallyWest.Integrations.secret_pairs()
    assert {"KNOWN_HOSTS", known_hosts} in WallyWest.Integrations.secret_pairs()
    assert {"SITE_KNOWN_HOSTS", known_hosts} in WallyWest.Integrations.secret_pairs()
  end

  defp json_conn(method, path, body) do
    conn(method, path, Jason.encode!(body))
    |> put_req_header("content-type", "application/json")
  end
end
