defmodule WallyWest.PluggableIamAndUiToggleTest do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias WallyWest.Router

  @opts Router.init([])

  @tracked_envs ~w(
    WALLY_ADMIN_TOKEN
    WALLY_SALUS_ISSUER_URL
    WALLY_SALUS_CLIENT_ID
    WALLY_SALUS_CLIENT_SECRET
    WALLY_SALUS_AUDIENCE
    WALLY_SALUS_REQUIRED
    WALLY_FRONTEND_ENABLED
    WALLY_FRONTEND_LOCKED
    WALLY_SERVE_UI
    WALLY_COOKIE_AUTH_ENABLED
  )

  defmodule MockSalusVaultPlug do
    use Plug.Router
    plug(:match)
    plug(Plug.Parsers, parsers: [:json], pass: ["application/json"], json_decoder: Jason)
    plug(:dispatch)

    get "/health" do
      send_json(conn, 200, %{
        "status" => "ok",
        "version" => "1.0.0",
        "pqc_kat_verified" => true
      })
    end

    get "/ready" do
      send_json(conn, 200, %{
        "ready" => true,
        "postgres_ok" => true,
        "vault_ok" => true,
        "outbox_lag_events" => 0
      })
    end

    get "/t/default/.well-known/openid-configuration" do
      issuer = Application.fetch_env!(:wally_west, :test_vault_salus_issuer)

      send_json(conn, 200, %{
        "issuer" => issuer,
        "jwks_uri" => issuer <> "/.well-known/jwks.json",
        "token_endpoint" => issuer <> "/oauth2/token"
      })
    end

    get "/t/default/.well-known/jwks.json" do
      pub = Application.fetch_env!(:wally_west, :test_vault_salus_pub)

      send_json(conn, 200, %{
        "keys" => [
          %{
            "kty" => "OKP",
            "crv" => "Ed25519",
            "alg" => "EdDSA",
            "use" => "sig",
            "kid" => "salus-vault-ed-1",
            "x" => Base.url_encode64(pub, padding: false)
          }
        ]
      })
    end

    get "/t/default/.well-known/pqc-jwks.json" do
      pub = Application.fetch_env!(:wally_west, :test_vault_salus_pub)

      send_json(conn, 200, %{
        "keys" => [
          %{
            "kid" => "salus-vault-pqc-1",
            "kty" => "PQC-COMPOSITE",
            "alg" => "Ed25519+ML-DSA-65",
            "ed25519_pub_b64u" => Base.url_encode64(pub, padding: false),
            "mldsa65_pub_b64u" => "mldsa65_fixture"
          }
        ]
      })
    end

    post "/t/default/oauth2/token" do
      expected_secret = Application.get_env(:wally_west, :test_vault_salus_secret, "vault-s2s-99")

      if conn.body_params["client_secret"] == expected_secret do
        send_json(conn, 200, %{
          "access_token" => "s2s.eddsa.token",
          "token_type" => "Bearer",
          "expires_in" => 300,
          "token_format" => "hybrid_pqc_mldsa65"
        })
      else
        send_json(conn, 401, %{"error" => "invalid_client"})
      end
    end

    post "/t/default/authn/login" do
      if conn.body_params["email"] == "ops@salus.internal" and
           conn.body_params["password"] == "Secret!2026" do
        conn
        |> put_resp_header(
          "set-cookie",
          "sovereign_iam_sid=phantom_vault_sid_01; Path=/; HttpOnly; SameSite=Strict; Max-Age=3600"
        )
        |> send_json(200, %{
          "principal_id" => "0193cf80-0099-7000-8000-000000000099",
          "email" => "ops@salus.internal",
          "display_name" => "Ops Salus Vault",
          "direct_roles" => ["wally:admin"],
          "amr" => ["pwd"]
        })
      else
        send_json(conn, 401, %{"error" => "INVALID_CREDENTIALS"})
      end
    end

    match _ do
      send_json(conn, 404, %{"error" => "NOT_FOUND"})
    end

    defp send_json(conn, status, map) do
      conn
      |> put_resp_content_type("application/json")
      |> send_resp(status, Jason.encode!(map))
    end
  end

  defmodule MockOidcPlug do
    use Plug.Router
    plug(:match)
    plug(:dispatch)

    get "/realms/corp/.well-known/openid-configuration" do
      issuer = Application.fetch_env!(:wally_west, :test_oidc_issuer)

      body = %{
        "issuer" => issuer,
        "jwks_uri" => issuer <> "/protocol/openid-connect/certs",
        "id_token_signing_alg_values_supported" => ["EdDSA", "RS256"]
      }

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, Jason.encode!(body))
    end

    get "/realms/corp/protocol/openid-connect/certs" do
      ed_pub = Application.fetch_env!(:wally_west, :test_oidc_ed25519_pub)
      [e_bin, n_bin] = Application.fetch_env!(:wally_west, :test_oidc_rsa_pub)

      body = %{
        "keys" => [
          %{
            "kty" => "OKP",
            "crv" => "Ed25519",
            "alg" => "EdDSA",
            "use" => "sig",
            "kid" => "oidc-ed-01",
            "x" => Base.url_encode64(ed_pub, padding: false)
          },
          %{
            "kty" => "RSA",
            "alg" => "RS256",
            "use" => "sig",
            "kid" => "oidc-rsa-01",
            "n" => Base.url_encode64(n_bin, padding: false),
            "e" => Base.url_encode64(e_bin, padding: false)
          }
        ]
      }

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, Jason.encode!(body))
    end

    match _ do
      send_resp(conn, 404, "not found")
    end
  end

  setup do
    saved_envs = Map.new(@tracked_envs, fn k -> {k, System.get_env(k)} end)
    Enum.each(@tracked_envs, &System.delete_env/1)

    saved_serve_ui = Application.fetch_env(:wally_west, :serve_ui)
    saved_ui_dir = Application.fetch_env(:wally_west, :ui_dir)

    WallyWest.Queue.reset()
    WallyWest.Integrations.reset()
    WallyWest.Audit.reset()
    WallyWest.Auth.Provider.reset_all_caches()

    on_exit(fn ->
      Enum.each(saved_envs, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      restore_app_env(:serve_ui, saved_serve_ui)
      restore_app_env(:ui_dir, saved_ui_dir)

      Application.delete_env(:wally_west, :test_vault_salus_issuer)
      Application.delete_env(:wally_west, :test_vault_salus_pub)
      Application.delete_env(:wally_west, :test_vault_salus_secret)
      Application.delete_env(:wally_west, :test_oidc_issuer)
      Application.delete_env(:wally_west, :test_oidc_ed25519_pub)
      Application.delete_env(:wally_west, :test_oidc_rsa_pub)

      WallyWest.Queue.reset()
      WallyWest.Integrations.reset()
      WallyWest.Audit.reset()
      WallyWest.Auth.Provider.reset_all_caches()
    end)

    :ok
  end

  test "1. Pilar 1 (Salus no Cofre AEAD): plugar/testar/desplugar via /api/v1/integrations/iam, zero vazamento de client_secret, rekey_guard, pre-flight e fallback ENV" do
    {ed_pub, ed_priv} = :crypto.generate_key(:eddsa, :ed25519)
    secret_plain = "salus-super-secret-aead-key-2026"
    Application.put_env(:wally_west, :test_vault_salus_pub, ed_pub)
    Application.put_env(:wally_west, :test_vault_salus_secret, secret_plain)

    {:ok, srv} =
      Bandit.start_link(plug: MockSalusVaultPlug, ip: {127, 0, 0, 1}, port: 0, scheme: :http)

    on_exit(fn -> Process.exit(srv, :normal) end)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(srv)
    issuer = "http://127.0.0.1:#{port}/t/default"
    Application.put_env(:wally_west, :test_vault_salus_issuer, issuer)

    # Estado inicial sem ENV e sem Cofre -> LocalBearer (none)
    init_meta = conn(:get, "/api/v1/integrations/iam") |> Router.call(@opts) |> decode_json!(200)
    assert init_meta["provider"] == "none"
    assert init_meta["source"] == "none"
    assert init_meta["capabilities"]["pqc_transport"] == false
    assert init_meta["capabilities"]["login_form"] == false

    # Bloqueio SSRF de metadados cloud/link-local e userinfo, mas permitindo loopback/LAN
    for {bad_url, expected_err} <- [
          {"http://169.254.169.254/latest/meta-data", "SSRF_BLOCKED_HOST"},
          {"http://metadata.google.internal/computeMetadata/v1", "SSRF_BLOCKED_HOST"},
          {"http://0.0.0.0:8460/t/default", "SSRF_BLOCKED_HOST"},
          {"http://[fe80::1]:8460/t/default", "SSRF_BLOCKED_HOST"},
          {"http://user:pass@127.0.0.1:#{port}/t/default", "INVALID_BASE_URL"}
        ] do
      bad_resp =
        json_conn(:put, "/api/v1/integrations/iam", %{
          "provider" => "salus",
          "issuer_url" => bad_url
        })
        |> Router.call(@opts)

      assert bad_resp.status == 422
      assert Jason.decode!(bad_resp.resp_body)["error"] == expected_err
    end

    # Pre-Flight Anti-Lockout: required=true contra endpoint offline falha com 422 IAM_PROBE_FAILED_BEFORE_ENFORCE sem persistir
    preflight_fail =
      json_conn(:put, "/api/v1/integrations/iam", %{
        "provider" => "salus",
        "enabled" => true,
        "required" => true,
        "issuer_url" => "http://127.0.0.1:1/t/unreachable"
      })
      |> Router.call(@opts)

    assert preflight_fail.status == 422
    assert Jason.decode!(preflight_fail.resp_body)["error"] == "IAM_PROBE_FAILED_BEFORE_ENFORCE"

    assert (conn(:get, "/api/v1/integrations/iam")
            |> Router.call(@opts)
            |> decode_json!(200))[
             "provider"
           ] == "none"

    # Teste pre-flight rascunho via POST /api/v1/integrations/iam/test (sem persistir)
    draft_test =
      json_conn(:post, "/api/v1/integrations/iam/test", %{
        "provider" => "salus",
        "issuer_url" => issuer,
        "client_id" => "wally-vault-client",
        "client_secret" => secret_plain
      })
      |> Router.call(@opts)

    assert draft_test.status == 200
    refute draft_test.resp_body =~ secret_plain
    draft_report = Jason.decode!(draft_test.resp_body)
    assert draft_report["ok"] == true
    assert draft_report["overall_status"] == "healthy"

    # Pluga Salus no Cofre AEAD com required=true (passa pre-flight!)
    put_ok =
      json_conn(:put, "/api/v1/integrations/iam", %{
        "provider" => "salus",
        "enabled" => true,
        "required" => true,
        "display_name" => "Salus PQC Vault",
        "issuer_url" => issuer,
        "audience" => "wally-west-api",
        "client_id" => "wally-vault-client",
        "client_secret" => secret_plain
      })
      |> Router.call(@opts)

    assert put_ok.status == 200
    refute put_ok.resp_body =~ secret_plain
    saved = Jason.decode!(put_ok.resp_body)
    assert saved["provider"] == "salus"
    assert saved["source"] == "ui"
    assert saved["configured"] == true
    assert saved["required"] == true
    assert saved["client_secret_configured"] == true
    assert byte_size(saved["client_secret_sha256_prefix"]) == 8
    assert saved["capabilities"]["pqc_transport"] == true
    assert saved["capabilities"]["login_form"] == true
    assert saved["capabilities"]["users_crud"] == true

    # Verifica cifragem AES-256-GCM no arquivo DETS bruto (zero texto claro!)
    raw_dets = File.read!(WallyWest.Integrations.store_path())
    refute :binary.match(raw_dets, secret_plain) != :nomatch

    # Survives wipe_memory + reload
    WallyWest.Integrations.wipe_memory()
    :ok = WallyWest.Integrations.reload()

    # Com required=true ativo pelo Cofre, chamada anônima em LAN recebe 401
    assert (conn(:get, "/api/v1/pipelines") |> Router.call(@opts)).status == 401

    # Login Phantom Cookie e Bearer EdDSA funcionam via config do Cofre (sem ENV!)
    login_resp =
      json_conn(:post, "/api/v1/auth/login", %{
        "email" => "ops@salus.internal",
        "password" => "Secret!2026"
      })
      |> Router.call(@opts)

    assert login_resp.status == 200

    salus_jwt =
      sign_eddsa_jwt(ed_priv, "salus-vault-ed-1", %{
        "sub" => "0193cf80-0099-7000-8000-000000000099",
        "email" => "ops@salus.internal",
        "iss" => issuer,
        "aud" => "wally-west-api",
        "exp" => System.system_time(:second) + 300,
        "direct_roles" => ["wally:admin"]
      })

    sess =
      conn(:get, "/api/v1/auth/session")
      |> put_req_header("authorization", "Bearer " <> salus_jwt)
      |> Router.call(@opts)
      |> decode_json!(200)

    assert sess["authenticated"] == true
    assert sess["auth_method"] == "salus_bearer"
    assert sess["iam_provider"] == "salus"
    assert sess["iam_source"] == "ui"
    assert sess["salus_configured"] == true

    # rekey_guard: trocar issuer_url ou provider sem reenviar client_secret -> 422 TOKEN_REQUIRED_ON_URL_CHANGE
    rekey_url_blocked =
      json_conn(:put, "/api/v1/integrations/iam", %{
        "provider" => "salus",
        "enabled" => true,
        "required" => false,
        "issuer_url" => "http://127.0.0.1:#{port}/t/other-tenant"
      })
      |> put_req_header("authorization", "Bearer " <> salus_jwt)
      |> Router.call(@opts)

    assert rekey_url_blocked.status == 422
    assert Jason.decode!(rekey_url_blocked.resp_body)["error"] == "TOKEN_REQUIRED_ON_URL_CHANGE"

    rekey_prov_blocked =
      json_conn(:put, "/api/v1/integrations/iam", %{
        "provider" => "oidc",
        "enabled" => true,
        "required" => false,
        "issuer_url" => issuer
      })
      |> put_req_header("authorization", "Bearer " <> salus_jwt)
      |> Router.call(@opts)

    assert rekey_prov_blocked.status == 422
    assert Jason.decode!(rekey_prov_blocked.resp_body)["error"] == "TOKEN_REQUIRED_ON_URL_CHANGE"

    # Precedência: define WALLY_SALUS_ISSUER_URL residual no ENV, despluga explicitamente na UI (provider: "none"),
    # depois executa DELETE /api/v1/integrations/iam voltando para ENV e, sem ENV, para LocalBearer!
    System.put_env("WALLY_SALUS_ISSUER_URL", issuer)

    unplug_ui =
      json_conn(:put, "/api/v1/integrations/iam", %{"provider" => "none"})
      |> put_req_header("authorization", "Bearer " <> salus_jwt)
      |> Router.call(@opts)
      |> decode_json!(200)

    assert unplug_ui["provider"] == "none"
    assert unplug_ui["source"] == "ui"
    assert unplug_ui["configured"] == false

    status_unplugged =
      conn(:get, "/api/v1/auth/status") |> Router.call(@opts) |> decode_json!(200)

    assert status_unplugged["iam_provider"] == "none"
    assert status_unplugged["iam_source"] == "ui"
    assert status_unplugged["salus_configured"] == false
    assert status_unplugged["capabilities"]["pqc_transport"] == false

    del_to_env =
      conn(:delete, "/api/v1/integrations/iam")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert del_to_env["provider"] == "salus"
    assert del_to_env["source"] == "env"
    assert del_to_env["configured"] == true

    System.delete_env("WALLY_SALUS_ISSUER_URL")

    del_to_local =
      conn(:delete, "/api/v1/integrations/iam")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert del_to_local["provider"] == "none"
    assert del_to_local["source"] == "none"
    assert del_to_local["configured"] == false

    # Trilha de auditoria gravou iam.put e iam.delete sem vazar segredo
    audit_resp =
      conn(:get, "/api/v1/audit?resource=iam")
      |> Router.call(@opts)

    assert audit_resp.status == 200
    refute audit_resp.resp_body =~ secret_plain
    actions = Enum.map(Jason.decode!(audit_resp.resp_body)["data"], & &1["action"])
    assert "iam.put" in actions
    assert "iam.delete" in actions
  end

  test "2. Pilar 1 (GenericOidc EdDSA & RS256 + Break-Glass + RBAC/G-20 ACL fail-closed)" do
    {ed_pub, ed_priv} = :crypto.generate_key(:eddsa, :ed25519)
    {rsa_pub, rsa_priv} = :crypto.generate_key(:rsa, {2048, 65_537})
    Application.put_env(:wally_west, :test_oidc_ed25519_pub, ed_pub)
    Application.put_env(:wally_west, :test_oidc_rsa_pub, rsa_pub)

    {:ok, oidc_srv} =
      Bandit.start_link(plug: MockOidcPlug, ip: {127, 0, 0, 1}, port: 0, scheme: :http)

    on_exit(fn -> Process.exit(oidc_srv, :normal) end)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(oidc_srv)
    issuer = "http://127.0.0.1:#{port}/realms/corp"
    Application.put_env(:wally_west, :test_oidc_issuer, issuer)

    System.put_env("WALLY_ADMIN_TOKEN", "break-glass-master-token-777")

    # Pluga GenericOidc com required=true (executa pre-flight real contra MockOidcPlug)
    oidc_meta =
      json_conn(:put, "/api/v1/integrations/iam", %{
        "provider" => "oidc",
        "enabled" => true,
        "required" => true,
        "display_name" => "Keycloak Corp OIDC",
        "issuer_url" => issuer,
        "audience" => "wally-oidc-aud"
      })
      |> put_req_header("authorization", "Bearer break-glass-master-token-777")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert oidc_meta["provider"] == "oidc"
    assert oidc_meta["source"] == "ui"
    assert oidc_meta["required"] == true
    assert oidc_meta["capabilities"]["oidc_jwks"] == true
    assert oidc_meta["capabilities"]["probes"] == true
    assert oidc_meta["capabilities"]["pqc_transport"] == false
    assert oidc_meta["capabilities"]["users_crud"] == false
    assert oidc_meta["capabilities"]["login_form"] == false

    # Sonda /api/v1/auth/connectivity reporta oidc healthy
    conn_report =
      conn(:get, "/api/v1/auth/connectivity") |> Router.call(@opts) |> decode_json!(200)

    assert conn_report["iam_provider"] == "oidc"
    assert conn_report["overall_status"] == "healthy"
    assert length(conn_report["probes"]) == 2

    # Cria pipelines aberta, restrita A e restrita B via Break-Glass WALLY_ADMIN_TOKEN
    pipe_open = create_pipeline!("open-pipe", nil, "break-glass-master-token-777")

    pipe_a =
      create_pipeline!(
        "team-a-pipe",
        %{"read" => ["wally:pipeline:a:read"], "operate" => ["wally:pipeline:a:operate"]},
        "break-glass-master-token-777"
      )

    pipe_b =
      create_pipeline!(
        "team-b-pipe",
        %{"read" => ["wally:pipeline:b:read"], "operate" => ["wally:pipeline:b:operate"]},
        "break-glass-master-token-777"
      )

    now = System.system_time(:second)

    # 1. JWT RS256 válido (groups: wally:admin) -> 200 vê todas as 3 pipelines
    rsa_admin_jwt =
      sign_rs256_jwt(rsa_priv, "oidc-rsa-01", %{
        "sub" => "oidc-admin-1",
        "email" => "admin@corp.internal",
        "iss" => issuer,
        "aud" => ["account", "wally-oidc-aud"],
        "exp" => now + 300,
        "nbf" => now - 5,
        "groups" => ["wally:admin"]
      })

    admin_list =
      conn(:get, "/api/v1/pipelines")
      |> put_req_header("authorization", "Bearer " <> rsa_admin_jwt)
      |> Router.call(@opts)
      |> decode_json!(200)

    admin_ids = Enum.map(admin_list["data"], & &1["id"])
    assert pipe_open["id"] in admin_ids
    assert pipe_a["id"] in admin_ids
    assert pipe_b["id"] in admin_ids

    # 2. JWT EdDSA válido com realm_access.roles para team A (dentro de skew 30s) -> vê open e A, 404 na B, 403 ao tentar disparar A
    ed_alice_jwt =
      sign_eddsa_jwt(ed_priv, "oidc-ed-01", %{
        "sub" => "oidc-alice",
        "preferred_username" => "alice@corp.internal",
        "iss" => issuer,
        "aud" => "wally-oidc-aud",
        "exp" => now - 10,
        "nbf" => now + 10,
        "realm_access" => %{"roles" => ["wally:viewer", "wally:pipeline:a:read"]}
      })

    alice_sess =
      conn(:get, "/api/v1/auth/session")
      |> put_req_header("authorization", "Bearer " <> ed_alice_jwt)
      |> Router.call(@opts)
      |> decode_json!(200)

    assert alice_sess["authenticated"] == true
    assert alice_sess["auth_method"] == "oidc_bearer"
    assert alice_sess["principal"]["transport_pqc_suite"] == "none"
    assert alice_sess["capabilities"]["pqc_transport"] == false
    assert alice_sess["capabilities"]["users_crud"] == false

    alice_ids =
      conn(:get, "/api/v1/pipelines")
      |> put_req_header("authorization", "Bearer " <> ed_alice_jwt)
      |> Router.call(@opts)
      |> decode_json!(200)
      |> Map.fetch!("data")
      |> Enum.map(& &1["id"])

    assert pipe_open["id"] in alice_ids
    assert pipe_a["id"] in alice_ids
    refute pipe_b["id"] in alice_ids

    assert (conn(:get, "/api/v1/pipelines/#{pipe_b["id"]}")
            |> put_req_header("authorization", "Bearer " <> ed_alice_jwt)
            |> Router.call(@opts)).status == 404

    assert (json_conn(:post, "/api/v1/pipelines/#{pipe_a["id"]}/triggers", %{"kind" => "manual"})
            |> put_req_header("authorization", "Bearer " <> ed_alice_jwt)
            |> Router.call(@opts)).status == 403

    # 3. JWT EdDSA sem roles (roles == []) -> G-20 fail-closed esconde pipe_a e pipe_b (404) e nega escrita (403)
    empty_roles_jwt =
      sign_eddsa_jwt(ed_priv, "oidc-ed-01", %{
        "sub" => "oidc-noroles",
        "iss" => issuer,
        "aud" => "wally-oidc-aud",
        "exp" => now + 300
      })

    # v0.8.0 hotfix RBAC: roles == [] em bearer e fail-closed (403 na listagem, antes 200 filtrado).
    assert (conn(:get, "/api/v1/pipelines")
            |> put_req_header("authorization", "Bearer " <> empty_roles_jwt)
            |> Router.call(@opts)).status == 403

    # v0.8.0 hotfix RBAC: 403 (antes 404) — o bearer sem roles nem chega ao ACL.
    assert (conn(:get, "/api/v1/pipelines/#{pipe_a["id"]}")
            |> put_req_header("authorization", "Bearer " <> empty_roles_jwt)
            |> Router.call(@opts)).status == 403

    assert (conn(:get, "/api/v1/integrations/iam")
            |> put_req_header("authorization", "Bearer " <> empty_roles_jwt)
            |> Router.call(@opts)).status == 403

    # 4. JWT expirado (> 30s skew), audience errada e issuer errado -> 401 UNAUTHORIZED
    expired_jwt =
      sign_eddsa_jwt(ed_priv, "oidc-ed-01", %{
        "sub" => "oidc-exp",
        "iss" => issuer,
        "aud" => "wally-oidc-aud",
        "exp" => now - 120,
        "direct_roles" => ["wally:admin"]
      })

    wrong_aud_jwt =
      sign_eddsa_jwt(ed_priv, "oidc-ed-01", %{
        "sub" => "oidc-aud",
        "iss" => issuer,
        "aud" => "wrong-audience",
        "exp" => now + 300,
        "direct_roles" => ["wally:admin"]
      })

    wrong_iss_jwt =
      sign_eddsa_jwt(ed_priv, "oidc-ed-01", %{
        "sub" => "oidc-iss",
        "iss" => "https://evil.idp.example",
        "aud" => "wally-oidc-aud",
        "exp" => now + 300,
        "direct_roles" => ["wally:admin"]
      })

    for bad_jwt <- [expired_jwt, wrong_aud_jwt, wrong_iss_jwt] do
      denied =
        conn(:get, "/api/v1/pipelines")
        |> put_req_header("authorization", "Bearer " <> bad_jwt)
        |> Router.call(@opts)

      assert denied.status == 401
      assert Jason.decode!(denied.resp_body)["error"] == "UNAUTHORIZED"
    end

    # 5. Break-Glass WALLY_ADMIN_TOKEN continua operacional mesmo se o servidor OIDC cair
    Process.unlink(oidc_srv)
    Supervisor.stop(oidc_srv, :normal)
    WallyWest.Auth.Provider.reset_all_caches()

    bg_ok =
      conn(:get, "/api/v1/integrations/iam")
      |> put_req_header("authorization", "Bearer break-glass-master-token-777")
      |> Router.call(@opts)

    assert bg_ok.status == 200
  end

  test "3. Pilar 2 (Frontend Ativável): WALLY_FRONTEND_ENABLED, anti-lockout 409 UI_DISABLE_LOCKOUT_RISK, toggle runtime 200 -> 404 -> 200 e WALLY_FRONTEND_LOCKED" do
    tmp_ui = Path.join(System.tmp_dir!(), "wally-sysui-" <> WallyWest.Ids.new())
    File.mkdir_p!(Path.join(tmp_ui, "ui"))
    File.write!(Path.join(tmp_ui, "index.html"), "<!doctype html><title>Wally Console</title>")
    File.write!(Path.join(tmp_ui, "app.js"), "console.log('boot');\n")
    File.write!(Path.join([tmp_ui, "ui", "auth-iam.js"]), "window.__iam = 1;\n")
    on_exit(fn -> File.rm_rf(tmp_ui) end)

    Application.put_env(:wally_west, :ui_dir, tmp_ui)
    Application.put_env(:wally_west, :serve_ui, true)

    # 1. WALLY_FRONTEND_ENABLED=false como variável canônica tem precedência sobre :serve_ui=true
    System.put_env("WALLY_FRONTEND_ENABLED", "false")
    assert (conn(:get, "/") |> Router.call(@opts)).status == 404
    sys_env = conn(:get, "/api/v1/system/ui") |> Router.call(@opts) |> decode_json!(200)
    assert sys_env["frontend_enabled"] == false
    assert sys_env["source"] == "env_default"
    System.delete_env("WALLY_FRONTEND_ENABLED")

    assert (conn(:get, "/") |> Router.call(@opts)).status == 200
    assert (conn(:get, "/ui/auth-iam.js") |> Router.call(@opts)).status == 200

    # 2. Sem credencial S2S / Bearer ativa -> PUT frontend_enabled=false bloqueia com 409 UI_DISABLE_LOCKOUT_RISK
    sys_open = conn(:get, "/api/v1/system/ui") |> Router.call(@opts) |> decode_json!(200)
    assert sys_open["frontend_enabled"] == true
    assert sys_open["s2s_ready"] == false

    lockout_resp =
      json_conn(:put, "/api/v1/system/ui", %{
        "frontend_enabled" => false,
        "confirm_headless" => "HEADLESS"
      })
      |> Router.call(@opts)

    assert lockout_resp.status == 409
    assert Jason.decode!(lockout_resp.resp_body)["error"] == "UI_DISABLE_LOCKOUT_RISK"
    assert (conn(:get, "/") |> Router.call(@opts)).status == 200

    # 3. Com S2S ativo (WALLY_ADMIN_TOKEN), exige confirm_headless="HEADLESS" e desliga UI em runtime com SSE + auditoria
    System.put_env("WALLY_ADMIN_TOKEN", "s2s-recovery-token-2026")
    :ok = WallyWest.Events.subscribe()

    missing_confirm =
      json_conn(:put, "/api/v1/system/ui", %{"frontend_enabled" => false})
      |> put_req_header("authorization", "Bearer s2s-recovery-token-2026")
      |> Router.call(@opts)

    assert missing_confirm.status == 422

    # Mesmo com WALLY_COOKIE_AUTH_ENABLED=true no ambiente (padrão do docker-compose.yml),
    # disable_cookie_auth=true desativa cookies em runtime enquanto não houver WALLY_FRONTEND_LOCKED=true.
    System.put_env("WALLY_COOKIE_AUTH_ENABLED", "true")

    disabled =
      json_conn(:put, "/api/v1/system/ui", %{
        "frontend_enabled" => false,
        "confirm_headless" => "HEADLESS",
        "disable_cookie_auth" => true
      })
      |> put_req_header("authorization", "Bearer s2s-recovery-token-2026")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert disabled["frontend_enabled"] == false
    assert disabled["ui_mode"] == "headless"
    assert disabled["source"] == "ui_override"
    assert disabled["cookie_auth_enabled"] == false
    assert disabled["s2s_ready"] == true
    assert disabled["reactivate_curl"] =~ "/api/v1/system/ui"

    assert_receive {:wally_event, "system_ui_updated", %{"frontend_enabled" => false}}, 1_000

    # Rotas de UI passam imediatamente para 404 e cookie login responde 403 HEADLESS_S2S_ONLY
    assert (conn(:get, "/") |> Router.call(@opts)).status == 404
    assert (conn(:get, "/app.js") |> Router.call(@opts)).status == 404
    assert (conn(:get, "/ui/auth-iam.js") |> Router.call(@opts)).status == 404

    cookie_login_blocked =
      json_conn(:post, "/api/v1/auth/login", %{"email" => "a@b.c", "password" => "x"})
      |> Router.call(@opts)

    assert cookie_login_blocked.status == 403
    assert Jason.decode!(cookie_login_blocked.resp_body)["error"] == "HEADLESS_S2S_ONLY"

    # Persistência no DETS sobrevive a wipe_memory + reload
    WallyWest.Integrations.wipe_memory()
    :ok = WallyWest.Integrations.reload()
    assert (conn(:get, "/") |> Router.call(@opts)).status == 404

    # 4. Reativação via Bearer API restaura / e /ui/*.js para 200
    reenabled =
      json_conn(:put, "/api/v1/system/ui", %{"frontend_enabled" => true})
      |> put_req_header("authorization", "Bearer s2s-recovery-token-2026")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert reenabled["frontend_enabled"] == true
    assert reenabled["ui_mode"] == "standalone"
    assert reenabled["cookie_auth_enabled"] == true
    assert (conn(:get, "/") |> Router.call(@opts)).status == 200
    assert (conn(:get, "/ui/auth-iam.js") |> Router.call(@opts)).status == 200

    # 5. WALLY_FRONTEND_LOCKED=true trava o modo e bloqueia PUT com 409 FRONTEND_MODE_LOCKED_BY_ENV
    System.put_env("WALLY_FRONTEND_ENABLED", "false")
    System.put_env("WALLY_FRONTEND_LOCKED", "true")

    locked_state =
      conn(:get, "/api/v1/system/ui")
      |> put_req_header("authorization", "Bearer s2s-recovery-token-2026")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert locked_state["locked"] == true
    assert locked_state["source"] == "env_locked"
    assert locked_state["frontend_enabled"] == false

    locked_put =
      json_conn(:put, "/api/v1/system/ui", %{"frontend_enabled" => true})
      |> put_req_header("authorization", "Bearer s2s-recovery-token-2026")
      |> Router.call(@opts)

    assert locked_put.status == 409
    assert Jason.decode!(locked_put.resp_body)["error"] == "FRONTEND_MODE_LOCKED_BY_ENV"

    # Auditoria registrou system_ui.put
    sys_audit =
      conn(:get, "/api/v1/audit?resource=system_ui")
      |> put_req_header("authorization", "Bearer s2s-recovery-token-2026")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert Enum.any?(sys_audit["data"], &(&1["action"] == "system_ui.put"))
  end

  # --- Helpers ---

  defp create_pipeline!(name, acl, bearer) do
    payload =
      %{
        "name" => name,
        "steps" => [
          %{"key" => "echo", "name" => "Echo", "commands" => ["echo ok"], "needs" => []}
        ]
      }
      |> then(fn p -> if is_map(acl), do: Map.put(p, "acl", acl), else: p end)

    json_conn(:post, "/api/v1/pipelines", payload)
    |> put_req_header("authorization", "Bearer " <> bearer)
    |> Router.call(@opts)
    |> decode_json!(201)
  end

  defp sign_eddsa_jwt(priv_bytes, kid, claims) do
    hdr =
      %{"alg" => "EdDSA", "typ" => "JWT", "kid" => kid}
      |> Jason.encode!()
      |> Base.url_encode64(padding: false)

    pay = claims |> Jason.encode!() |> Base.url_encode64(padding: false)
    input = hdr <> "." <> pay
    sig = :crypto.sign(:eddsa, :none, input, [priv_bytes, :ed25519])
    input <> "." <> Base.url_encode64(sig, padding: false)
  end

  defp sign_rs256_jwt(rsa_priv, kid, claims) do
    hdr =
      %{"alg" => "RS256", "typ" => "JWT", "kid" => kid}
      |> Jason.encode!()
      |> Base.url_encode64(padding: false)

    pay = claims |> Jason.encode!() |> Base.url_encode64(padding: false)
    input = hdr <> "." <> pay
    sig = :crypto.sign(:rsa, :sha256, input, rsa_priv)
    input <> "." <> Base.url_encode64(sig, padding: false)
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
