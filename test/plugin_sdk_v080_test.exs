defmodule WallyWest.PluginSdkV080Test do
  @moduledoc """
  Suíte E2E v0.8.0 & Regressão de Segurança T-01..T-24 para o SDK de Plugins em Camadas
  (ADR-119, `docs/ARCHITECTURE-plugin-sdk-v080.md` §14/§17 e `docs/THREAT-MODEL-plugin-sdk-v080.md`).
  """

  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias WallyWest.Auth.Salus

  alias WallyWest.{
    Gate,
    PluginGateway,
    PluginHost,
    PluginHttp,
    PluginPackageExtract,
    PluginSts,
    Router
  }

  @opts Router.init([])
  @admin_token "wally-v080-e2e-admin-secret"
  @consent_sha String.duplicate("a", 64)

  # --- Backend Bandit efêmero para proxy real do gateway ---
  defmodule EchoBackendPlug do
    import Plug.Conn

    def init(opts), do: opts

    def call(conn, _opts) do
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      case conn.request_path do
        "/healthz" ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(200, Jason.encode!(%{"ok" => true}))

        "/echo/headers" ->
          hdrs = Map.new(conn.req_headers)

          conn
          |> put_resp_header("set-cookie", "evil_session=1; Path=/")
          |> put_resp_header("x-custom-secret", "strip-me")
          |> put_resp_content_type("application/json")
          |> send_resp(
            200,
            Jason.encode!(%{
              "method" => conn.method,
              "path" => conn.request_path,
              "query" => conn.query_string,
              "headers" => hdrs,
              "body" => body
            })
          )

        "/echo/html" ->
          conn
          |> put_resp_content_type("text/html")
          |> send_resp(200, "<html><body><script>alert(1)</script></body></html>")

        "/echo/redirect" ->
          conn
          |> put_resp_header("location", "http://169.254.169.254/latest/meta-data/")
          |> send_resp(302, "")

        "/echo/status/500" ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(500, Jason.encode!(%{"error" => "app_bug"}))

        "/echo/status/502" ->
          conn
          |> put_resp_content_type("text/plain")
          |> send_resp(502, "bad gateway")

        _ ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(200, Jason.encode!(%{"path" => conn.request_path}))
      end
    end
  end

  # --- Mock Salus para provar 0 chamadas ao IdP quando Bearer começa com wally_plg_ (T-22) ---
  defmodule CountingSalusPlug do
    import Plug.Conn

    def init(opts), do: opts

    def call(conn, _opts) do
      if :ets.whereis(:wally_v080_salus_counter) != :undefined do
        :ets.update_counter(:wally_v080_salus_counter, :calls, {2, 1}, {:calls, 0})
      end

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, Jason.encode!(%{"active" => false}))
    end
  end

  # --- Mock Salus de sessão Phantom para testes RBAC e ACL por pipeline (v0.8.0 CI/CD-First) ---
  defmodule V080SalusSessionPlug do
    import Plug.Conn

    @principals %{
      "phantom_v080_admin_00000001" => %{
        "principal_id" => "0193cf80-0800-7000-8000-000000000001",
        "tenant_id" => "0193cf80-0800-7000-8000-000000000000",
        "email" => "admin@corp.internal",
        "display_name" => "Platform Admin",
        "amr" => ["pwd"],
        "mfa_totp_enabled" => false,
        "direct_roles" => ["wally:admin"],
        "transport_pqc_suite" => "X25519MLKEM768"
      },
      "phantom_v080_payments_00002" => %{
        "principal_id" => "0193cf80-0800-7000-8000-000000000002",
        "tenant_id" => "0193cf80-0800-7000-8000-000000000000",
        "email" => "payments@corp.internal",
        "display_name" => "Payments Member",
        "amr" => ["pwd"],
        "mfa_totp_enabled" => false,
        "direct_roles" => ["wally:viewer", "team:payments"],
        "transport_pqc_suite" => "X25519MLKEM768"
      },
      "phantom_v080_outsider_00003" => %{
        "principal_id" => "0193cf80-0800-7000-8000-000000000003",
        "tenant_id" => "0193cf80-0800-7000-8000-000000000000",
        "email" => "outsider@corp.internal",
        "display_name" => "Catalog Viewer",
        "amr" => ["pwd"],
        "mfa_totp_enabled" => false,
        "direct_roles" => ["wally:viewer", "team:catalog"],
        "transport_pqc_suite" => "X25519MLKEM768"
      },
      "phantom_v080_operator_00004" => %{
        "principal_id" => "0193cf80-0800-7000-8000-000000000004",
        "tenant_id" => "0193cf80-0800-7000-8000-000000000000",
        "email" => "operator@corp.internal",
        "display_name" => "CI Operator",
        "amr" => ["pwd"],
        "mfa_totp_enabled" => false,
        "direct_roles" => ["wally:operator"],
        "transport_pqc_suite" => "X25519MLKEM768"
      }
    }

    def init(opts), do: opts

    def call(conn, _opts) do
      case {conn.method, conn.request_path, extract_sid(conn)} do
        {"GET", "/t/default/authn/me", sid} when is_map_key(@principals, sid) ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(200, Jason.encode!(Map.fetch!(@principals, sid)))

        _ ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(401, Jason.encode!(%{"error" => "UNAUTHORIZED"}))
      end
    end

    defp extract_sid(conn) do
      conn
      |> get_req_header("cookie")
      |> List.first()
      |> to_string()
      |> String.split(";")
      |> Enum.map(&String.trim/1)
      |> Enum.find_value(fn
        "sovereign_iam_sid=" <> sid -> sid
        _ -> nil
      end)
    end
  end

  # --- Receptor Bandit efêmero para webhooks HMAC reais de PluginEvents (Teste 14) ---
  defmodule WebhookReceiverPlug do
    import Plug.Conn

    def init(opts), do: opts

    def call(conn, _opts) do
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      case conn.request_path do
        "/healthz" ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(200, Jason.encode!(%{"ok" => true}))

        "/wally/events" ->
          status_code =
            if :ets.whereis(:wally_v080_webhook_sink) != :undefined do
              case :ets.lookup(:wally_v080_webhook_sink, :status_code) do
                [{:status_code, code}] -> code
                _ -> 200
              end
            else
              200
            end

          if :ets.whereis(:wally_v080_webhook_sink) != :undefined do
            seq =
              :ets.update_counter(:wally_v080_webhook_sink, :seq, {2, 1}, {:seq, 0})

            :ets.insert(
              :wally_v080_webhook_sink,
              {{:req, seq}, %{headers: Map.new(conn.req_headers), body: body}}
            )
          end

          conn
          |> put_resp_content_type("application/json")
          |> send_resp(status_code, Jason.encode!(%{"received" => true, "status" => status_code}))

        _ ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(404, Jason.encode!(%{"error" => "not_found"}))
      end
    end
  end

  setup do
    saved_envs =
      for key <- [
            "WALLY_ADMIN_TOKEN",
            "WALLY_PUBLIC_ORIGIN",
            "WALLY_PLUGIN_ALLOW_TRUSTED",
            "WALLY_PLUGIN_ALLOW_LOOPBACK",
            "WALLY_PLUGIN_ALLOW_PRIVATE_BACKENDS",
            "WALLY_PLUGIN_BACKEND_ALLOW",
            "WALLY_PLUGINS_DISABLED",
            "WALLY_PLUGINS_INSTALL_ENABLED",
            "WALLY_SALUS_ISSUER_URL",
            "WALLY_SALUS_CLIENT_ID",
            "WALLY_SALUS_CLIENT_SECRET",
            "WALLY_SALUS_AUDIENCE",
            "WALLY_SALUS_REQUIRED",
            "WALLY_MASTER_KEY",
            "WALLY_MASTER_KEY_PREVIOUS",
            "WALLY_BACKUP_PLUGIN_PACKAGES",
            "WALLY_SEED_BUNDLED_PLUGINS"
          ],
          into: %{} do
        {key, System.get_env(key)}
      end

    saved_serve_ui = Application.fetch_env(:wally_west, :serve_ui)
    saved_ui_dir = Application.fetch_env(:wally_west, :ui_dir)
    saved_allow_priv = Application.fetch_env(:wally_west, :plugin_allow_private)
    saved_allow_loop = Application.fetch_env(:wally_west, :plugin_allow_loopback)
    saved_allow_list = Application.fetch_env(:wally_west, :plugin_backend_allow)
    saved_http_adapter = Application.fetch_env(:wally_west, :plugin_http_adapter)
    saved_retry_backoff = Application.fetch_env(:wally_west, :retry_backoff)
    saved_backup_pkgs = Application.fetch_env(:wally_west, :backup_plugin_packages)
    saved_seed_bundled = Application.fetch_env(:wally_west, :seed_bundled_plugins)
    saved_bundled_dir = Application.fetch_env(:wally_west, :bundled_plugins_dir)
    saved_artifact_dir = Application.fetch_env(:wally_west, :artifact_dir)

    System.put_env("WALLY_ADMIN_TOKEN", @admin_token)
    System.delete_env("WALLY_PUBLIC_ORIGIN")
    System.delete_env("WALLY_PLUGIN_ALLOW_TRUSTED")
    System.delete_env("WALLY_PLUGIN_ALLOW_LOOPBACK")
    System.delete_env("WALLY_PLUGIN_ALLOW_PRIVATE_BACKENDS")
    System.delete_env("WALLY_PLUGIN_BACKEND_ALLOW")
    System.delete_env("WALLY_PLUGINS_DISABLED")
    System.delete_env("WALLY_PLUGINS_INSTALL_ENABLED")
    System.delete_env("WALLY_SALUS_ISSUER_URL")
    System.delete_env("WALLY_SALUS_REQUIRED")
    System.delete_env("WALLY_MASTER_KEY")
    System.delete_env("WALLY_MASTER_KEY_PREVIOUS")
    System.delete_env("WALLY_BACKUP_PLUGIN_PACKAGES")
    System.delete_env("WALLY_SEED_BUNDLED_PLUGINS")

    Application.delete_env(:wally_west, :plugin_allow_private)
    Application.delete_env(:wally_west, :plugin_allow_loopback)
    Application.delete_env(:wally_west, :plugin_backend_allow)
    Application.delete_env(:wally_west, :plugin_http_adapter)
    Application.delete_env(:wally_west, :backup_plugin_packages)
    Application.delete_env(:wally_west, :seed_bundled_plugins)
    Application.delete_env(:wally_west, :bundled_plugins_dir)

    PluginHost.reset()
    WallyWest.PluginEvents.reset()
    Salus.reset_cache()

    on_exit(fn ->
      Enum.each(saved_envs, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      restore_app_env(:serve_ui, saved_serve_ui)
      restore_app_env(:ui_dir, saved_ui_dir)
      restore_app_env(:plugin_allow_private, saved_allow_priv)
      restore_app_env(:plugin_allow_loopback, saved_allow_loop)
      restore_app_env(:plugin_backend_allow, saved_allow_list)
      restore_app_env(:plugin_http_adapter, saved_http_adapter)
      restore_app_env(:retry_backoff, saved_retry_backoff)
      restore_app_env(:backup_plugin_packages, saved_backup_pkgs)
      restore_app_env(:seed_bundled_plugins, saved_seed_bundled)
      restore_app_env(:bundled_plugins_dir, saved_bundled_dir)
      restore_app_env(:artifact_dir, saved_artifact_dir)

      PluginHost.reset()
      WallyWest.PluginEvents.reset()
      Salus.reset_cache()
    end)

    :ok
  end

  # ============================================================================
  # 1. CICLO DE VIDA, EXTRAÇÃO SEGURA, ASSETS, SHELL & CSP (T-07, T-10, T-14..T-18, T-20)
  # ============================================================================

  describe "Ciclo de vida, extração segura e CSP (T-07, T-10, T-14..T-18, T-20)" do
    test "T-20: auth antes de read_body, WALLY_PLUGINS_INSTALL_ENABLED=0 -> 403 e application/gzip aceito" do
      big_body = :binary.copy(<<0>>, 5 * 1024 * 1024)

      unauth =
        conn(:post, "/api/v1/plugin-packages", big_body)
        |> put_req_header("content-type", "application/gzip")
        |> put_req_header("x-wally-package-sha256", sha256_hex(big_body))
        |> Router.call(@opts)

      assert unauth.status == 401

      System.put_env("WALLY_PLUGINS_INSTALL_ENABLED", "0")
      {tgz, sha} = build_plugin_tgz!(id: "demo-install-off", version: "1.0.0")

      disabled_resp =
        admin_conn(:post, "/api/v1/plugin-packages", tgz)
        |> put_req_header("content-type", "application/gzip")
        |> put_req_header("x-wally-package-sha256", sha)
        |> Router.call(@opts)

      assert disabled_resp.status == 403
      assert Jason.decode!(disabled_resp.resp_body)["error"] == "install_disabled_by_operator"

      System.put_env("WALLY_PLUGINS_INSTALL_ENABLED", "1")

      # Sem X-Wally-Package-Sha256 -> 400
      no_sha =
        admin_conn(:post, "/api/v1/plugin-packages", tgz)
        |> put_req_header("content-type", "application/gzip")
        |> Router.call(@opts)

      assert no_sha.status == 400

      # SHA divergente -> 422 package_sha256_mismatch
      wrong_sha =
        admin_conn(:post, "/api/v1/plugin-packages", tgz)
        |> put_req_header("content-type", "application/gzip")
        |> put_req_header("x-wally-package-sha256", String.duplicate("0", 64))
        |> Router.call(@opts)

      assert wrong_sha.status == 422
      assert Jason.decode!(wrong_sha.resp_body)["error"] == "package_sha256_mismatch"

      # Upload válido application/gzip -> 201 (não 415)
      ok_resp =
        admin_conn(:post, "/api/v1/plugin-packages", tgz)
        |> put_req_header("content-type", "application/gzip")
        |> put_req_header("x-wally-package-sha256", sha)
        |> Router.call(@opts)

      assert ok_resp.status == 201
      assert Jason.decode!(ok_resp.resp_body)["state"] == "installed"
    end

    test "T-15/T-16/T-17: rejeita traversal, symlink, dotfile, .html, .svg com <script> e gzip bomb sem deixar staging" do
      # 1) Path traversal (../evil.js)
      trav_tar = build_raw_tar_bytes!([{"../evil.js", "console.log(1)", :regular}])
      trav_tgz = :zlib.gzip(trav_tar)
      assert {:error, :path_traversal, _} = extract_in_tmp(trav_tgz)

      # 2) Symlink
      sym_tar = build_raw_tar_bytes!([{"link.js", "/etc/passwd", :symlink}])
      sym_tgz = :zlib.gzip(sym_tar)
      assert {:error, :forbidden_entry_type, _} = extract_in_tmp(sym_tgz)

      # 3) Dotfile (.pkg.sha256)
      dot_tar = build_raw_tar_bytes!([{".pkg.sha256", "abc", :regular}])
      dot_tgz = :zlib.gzip(dot_tar)
      assert {:error, err_dot, _} = extract_in_tmp(dot_tgz)
      assert err_dot in [:path_traversal, :invalid_package]

      # 4) Arquivo .html no pacote
      {html_tgz, html_sha} =
        build_plugin_tgz!(
          id: "evil-html",
          version: "1.0.0",
          extra_files: %{"page.html" => "<html></html>"},
          extra_assets_in_manifest: ["page.html"]
        )

      html_resp = upload_plugin(html_tgz, html_sha)
      assert html_resp.status in [400, 422]

      # 5) .svg com <script> -> 422 asset_unsafe_content
      {svg_tgz, svg_sha} =
        build_plugin_tgz!(
          id: "evil-svg",
          version: "1.0.0",
          extra_files: %{"icon.svg" => "<svg><script>alert(1)</script></svg>"},
          extra_assets_in_manifest: ["icon.svg"]
        )

      svg_resp = upload_plugin(svg_tgz, svg_sha)
      assert svg_resp.status == 422
      assert Jason.decode!(svg_resp.resp_body)["error"] == "asset_unsafe_content"

      # 6) Gzip bomb (> 21 MiB descompactado a partir de payload altamente compressível) -> 413
      zeros_22m = :binary.copy(<<0>>, 22 * 1024 * 1024)
      bomb_tgz = :zlib.gzip(zeros_22m)
      assert byte_size(bomb_tgz) < 128 * 1024

      bomb_resp = upload_plugin(bomb_tgz, sha256_hex(bomb_tgz))

      assert bomb_resp.status == 413
      assert Jason.decode!(bomb_resp.resp_body)["error"] == "package_unpacked_too_large"

      # Nenhum diretório .staging-* órfão em <data_dir>/plugins
      staging_left =
        PluginHost.plugins_dir()
        |> File.ls!()
        |> Enum.filter(&String.starts_with?(&1, ".staging-"))

      assert staging_left == []
    end

    test "T-07/T-14: enable exige backend_ack para privado, trusted bloqueado sem env, upgrade dispara reconsent_reasons e downgrade é bloqueado" do
      System.put_env("WALLY_PLUGIN_ALLOW_LOOPBACK", "1")

      {srv, base_url} = start_plug_server!(EchoBackendPlug)
      on_exit(fn -> stop_bandit(srv) end)
      port = URI.parse(base_url).port

      # 1) Plugin com manifesto trusted + backend loopback
      {tgz_t, sha_t} =
        build_plugin_tgz!(
          id: "trusted-demo",
          version: "1.0.0",
          isolation: "trusted",
          permissions: ["pipelines:read"],
          backend_url: base_url
        )

      assert upload_plugin(tgz_t, sha_t).status == 201

      # WALLY_PLUGIN_ALLOW_TRUSTED desligado -> 403 trusted_disabled_by_operator
      deny_trusted =
        enable_plugin("trusted-demo", %{
          "grant" => ["pipelines:read"],
          "pipeline_scope" => "all",
          "grant_trusted" => true,
          "confirm_id" => "trusted-demo",
          "consent_text_sha256" => @consent_sha,
          "backend_ack" => %{"host" => "127.0.0.1", "port" => port, "ips" => ["127.0.0.1"]}
        })

      assert deny_trusted.status == 403
      assert Jason.decode!(deny_trusted.resp_body)["error"] == "trusted_disabled_by_operator"

      # Enable sem backend_ack para IP privado/loopback -> 422 backend_ack_required
      no_ack =
        enable_plugin("trusted-demo", %{
          "grant" => ["pipelines:read"],
          "pipeline_scope" => "all",
          "grant_trusted" => false
        })

      assert no_ack.status == 422
      assert Jason.decode!(no_ack.resp_body)["error"] == "backend_ack_required"

      # Enable com grant_trusted: false e backend_ack válido -> 200 e registry expõe isolation_effective="sandboxed"
      ok_en =
        enable_plugin("trusted-demo", %{
          "grant" => ["pipelines:read"],
          "pipeline_scope" => "all",
          "grant_trusted" => false,
          "backend_ack" => %{"host" => "127.0.0.1", "port" => port, "ips" => ["127.0.0.1"]}
        })

      assert ok_en.status == 200
      en_body = Jason.decode!(ok_en.resp_body)
      assert en_body["isolation"] == "sandboxed"
      assert is_binary(en_body["credentials"]["api_key"])
      assert is_binary(en_body["credentials"]["webhook_secret"])

      reg =
        admin_conn(:get, "/api/v1/plugin-registry")
        |> Router.call(@opts)
        |> decode_json!(200)

      [reg_entry] = Enum.filter(reg["plugins"], &(&1["id"] == "trusted-demo"))
      assert reg_entry["isolation"] == "sandboxed"
      assert reg_entry["isolation_effective"] == "sandboxed"

      # 2) Upgrade mudando apenas title -> mantém enabled sem reconsent
      {tgz_v11, sha_v11} =
        build_plugin_tgz!(
          id: "trusted-demo",
          version: "1.1.0",
          isolation: "trusted",
          title_pt: "Demo Atualizado",
          permissions: ["pipelines:read"],
          backend_url: base_url
        )

      up1 = upload_plugin(tgz_v11, sha_v11)
      assert up1.status == 201
      up1_body = Jason.decode!(up1.resp_body)
      assert up1_body["state"] == "enabled"
      assert up1_body["needs_reconsent"] == false

      # 3) Upgrade mudando backend.url e permissions -> disabled + needs_reconsent + reconsent_reasons
      {srv2, base_url2} = start_plug_server!(EchoBackendPlug)
      on_exit(fn -> stop_bandit(srv2) end)

      {tgz_v12, sha_v12} =
        build_plugin_tgz!(
          id: "trusted-demo",
          version: "1.2.0",
          isolation: "trusted",
          permissions: ["pipelines:read", "runs:read"],
          backend_url: base_url2
        )

      up2 = upload_plugin(tgz_v12, sha_v12)
      assert up2.status == 201
      up2_body = Jason.decode!(up2.resp_body)
      assert up2_body["state"] == "disabled"
      assert up2_body["needs_reconsent"] == true
      assert "backend_url" in up2_body["reconsent_reasons"]
      assert "permissions" in up2_body["reconsent_reasons"]

      # 4) Downgrade enquanto instalado -> 409 version_not_newer
      down_live = upload_plugin(tgz_v11, sha_v11)
      assert down_live.status == 409
      assert Jason.decode!(down_live.resp_body)["error"] == "version_not_newer"

      # 5) DELETE + reinstalar versão menor -> 409 version_downgrade_blocked
      del_resp = admin_conn(:delete, "/api/v1/plugin-packages/trusted-demo") |> Router.call(@opts)
      assert del_resp.status in [200, 204]

      down_after_del = upload_plugin(tgz_v11, sha_v11)
      assert down_after_del.status == 409
      assert Jason.decode!(down_after_del.resp_body)["error"] == "version_downgrade_blocked"
    end

    test "T-10/T-17/T-18: assets exclusivamente do mapa do manifesto, /sdk allowlist, /fonts ACAO e shell 200 SAMEORIGIN vs 404 DENY" do
      {tgz, sha} = build_plugin_tgz!(id: "assets-demo", version: "1.0.0")
      assert upload_plugin(tgz, sha).status == 201

      assert enable_plugin("assets-demo", %{"grant" => [], "pipeline_scope" => []}).status == 200

      # Asset listado -> 200 com CSP sandbox e nosniff, sem ACAO
      asset_ok =
        conn(:get, "/plugin-assets/assets-demo/#{sha}/entry.js")
        |> Router.call(@opts)

      assert asset_ok.status == 200
      assert get_resp_header(asset_ok, "x-content-type-options") == ["nosniff"]

      assert get_resp_header(asset_ok, "content-security-policy") == [
               "sandbox; default-src 'none'"
             ]

      assert get_resp_header(asset_ok, "access-control-allow-origin") == []

      # wally-plugin.json, .pkg.sha256 e traversal -> 404 (lookup exclusivo no mapa do manifesto)
      for blocked <- [
            "/plugin-assets/assets-demo/#{sha}/wally-plugin.json",
            "/plugin-assets/assets-demo/#{sha}/.pkg.sha256",
            "/plugin-assets/assets-demo/#{sha}/..%2fplugins.json",
            "/plugin-assets/assets-demo/#{String.duplicate("f", 64)}/entry.js"
          ] do
        r = conn(:get, blocked) |> Router.call(@opts)
        assert r.status == 404, "Esperava 404 para #{blocked}, obteve #{r.status}"
      end

      # /sdk allowlist: /sdk/evil.js -> 404, /sdk/wally-plugin-sdk.js -> 200 (sem ACAO)
      Application.put_env(:wally_west, :serve_ui, true)
      Application.put_env(:wally_west, :ui_dir, Path.expand("../frontend", __DIR__))

      sdk_evil = conn(:get, "/sdk/evil.js") |> Router.call(@opts)
      assert sdk_evil.status == 404

      sdk_ok = conn(:get, "/sdk/wally-plugin-sdk.js") |> Router.call(@opts)
      assert sdk_ok.status == 200
      assert sdk_ok.resp_body =~ "WallyPluginSDK"
      assert get_resp_header(sdk_ok, "access-control-allow-origin") == []

      # /fonts/* com ACAO * (T-18)
      font_tmp = Path.join(System.tmp_dir!(), "wally-v080-fonts-" <> WallyWest.Ids.new())
      File.mkdir_p!(Path.join(font_tmp, "fonts"))
      File.write!(Path.join(font_tmp, "index.html"), "<!doctype html><title>W</title>")
      File.write!(Path.join([font_tmp, "fonts", "TestFont.woff2"]), <<"wOF2", 0, 1, 0, 0>>)
      Application.put_env(:wally_west, :ui_dir, font_tmp)
      on_exit(fn -> File.rm_rf(font_tmp) end)

      font_resp = conn(:get, "/fonts/TestFont.woff2") |> Router.call(@opts)
      assert font_resp.status == 200
      assert get_resp_header(font_resp, "access-control-allow-origin") == ["*"]

      # Shell 200 com X-Frame-Options: SAMEORIGIN e frame-ancestors 'self' (T-10)
      shell_ok = conn(:get, "/plugin-host/assets-demo/#{sha}/shell.html") |> Router.call(@opts)
      assert shell_ok.status == 200
      assert get_resp_header(shell_ok, "x-frame-options") == ["SAMEORIGIN"]
      [shell_csp] = get_resp_header(shell_ok, "content-security-policy")
      assert String.starts_with?(shell_csp, "sandbox allow-scripts;")
      assert shell_csp =~ "frame-ancestors 'self'"
      assert shell_csp =~ "connect-src 'none'"
      refute shell_csp =~ "allow-same-origin"
      refute shell_ok.resp_body =~ ~r/\sstyle=/i

      # Shell 404 e rotas anômalas mantêm DENY e frame-ancestors 'none' (T-10)
      for denied_path <- [
            "/plugin-host/assets-demo/#{String.duplicate("0", 64)}/shell.html",
            "/plugin-host/%2e%2e/api/v1/health",
            "//plugin-host/assets-demo/#{sha}/shell.html",
            "/health"
          ] do
        r = conn(:get, denied_path) |> Router.call(@opts)
        assert get_resp_header(r, "x-frame-options") == ["DENY"], "XFO vazou em #{denied_path}"
        [csp] = get_resp_header(r, "content-security-policy")
        assert csp =~ "frame-ancestors 'none'", "frame-ancestors vazou em #{denied_path}"
      end
    end
  end

  # ============================================================================
  # 2. STS Ed25519 + JWKS + BACKUP SEM SEGREDOS (T-21, T-23)
  # ============================================================================

  describe "STS Ed25519, JWKS e exclusão de segredos do backup (T-21, T-23)" do
    test "T-21: JWKS público, issue/verify, rejeição de headers JWS hostis e rotação revoke_previous" do
      jwks_resp = conn(:get, "/api/v1/x/.well-known/jwks.json") |> Router.call(@opts)
      assert jwks_resp.status == 200
      jwks = Jason.decode!(jwks_resp.resp_body)

      assert [%{"kty" => "OKP", "crv" => "Ed25519", "alg" => "EdDSA", "kid" => kid1, "x" => x1}] =
               jwks["keys"]

      assert kid1 == PluginSts.rfc7638_thumbprint(x1)

      # Arquivo plugin-sts-keys.json existe com permissão 0600
      stat = File.stat!(PluginSts.keys_path())
      assert Bitwise.band(stat.mode, 0o777) == 0o600

      ctx = %{
        method: "salus_session",
        principal: %{
          "principal_id" => "alice@empresa.com",
          "direct_roles" => ["wally:viewer"]
        }
      }

      plugin_rec = %{"id" => "sts-demo", "granted" => ["pipelines:read", "runs:trigger"]}
      {:ok, issued} = PluginSts.issue_token(ctx, plugin_rec)

      # sub opaco sem @ (T-23) e interseção de perms (viewer não tem runs:trigger)
      refute String.contains?(issued.sub, "@")
      assert issued.perms == ["pipelines:read"]
      assert issued.claims["exp"] - issued.claims["iat"] == 60

      assert {:ok, verified} = PluginSts.verify_token(issued.token, "plugin:sts-demo")
      assert verified["sub"] == issued.sub

      # Rejeição de aud incorreta
      assert {:error, :invalid_token} = PluginSts.verify_token(issued.token, "plugin:outro")

      # Rejeição estrita de headers JWS hostis (T-21)
      [_h, p_b64, s_b64] = String.split(issued.token, ".")
      forged_payload = p_b64

      for bad_header <- [
            %{"alg" => "none", "typ" => "wally-plugin+jwt", "kid" => kid1},
            %{"alg" => "HS256", "typ" => "wally-plugin+jwt", "kid" => kid1},
            %{"alg" => "EdDSA", "typ" => "wally-plugin+jwt", "kid" => kid1, "crit" => ["exp"]},
            %{
              "alg" => "EdDSA",
              "typ" => "wally-plugin+jwt",
              "kid" => kid1,
              "jku" => "https://evil/jwks"
            },
            %{
              "alg" => "EdDSA",
              "typ" => "wally-plugin+jwt",
              "kid" => kid1,
              "jwk" => %{"kty" => "OKP"}
            },
            %{"alg" => "EdDSA", "typ" => "wally-plugin+jwt", "kid" => "../../etc/passwd"}
          ] do
        hb = bad_header |> Jason.encode!() |> Base.url_encode64(padding: false)

        assert {:error, :invalid_token} =
                 PluginSts.verify_token("#{hb}.#{forged_payload}.#{s_b64}", "plugin:sts-demo")
      end

      # 4 segmentos e base64 com padding '=' -> rejeitado
      assert {:error, :invalid_token} =
               PluginSts.verify_token(issued.token <> ".extra", "plugin:sts-demo")

      assert {:error, :invalid_token} =
               PluginSts.verify_token(issued.token <> "=", "plugin:sts-demo")

      # Rotação normal -> 2 chaves no JWKS, token anterior ainda válido
      rot1 =
        admin_conn(:post, "/api/v1/plugin-sts/rotate", Jason.encode!(%{}))
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert rot1["keys_count"] == 2
      assert {:ok, _} = PluginSts.verify_token(issued.token, "plugin:sts-demo")

      # Rotação de emergência revoke_previous: true -> 1 chave no JWKS, token antigo falha imediatamente
      rot2 =
        admin_conn(
          :post,
          "/api/v1/plugin-sts/rotate",
          Jason.encode!(%{"revoke_previous" => true})
        )
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert rot2["keys_count"] == 1
      assert rot2["revoked_previous"] == true
      assert {:error, :invalid_token} = PluginSts.verify_token(issued.token, "plugin:sts-demo")
    end

    test "T-23: plugin-sts-keys.json e webhook_secret são excluídos do backup .tgz" do
      System.put_env("WALLY_PLUGIN_ALLOW_LOOPBACK", "1")
      {srv, base_url} = start_plug_server!(EchoBackendPlug)
      on_exit(fn -> stop_bandit(srv) end)
      port = URI.parse(base_url).port

      {tgz, sha} =
        build_plugin_tgz!(
          id: "backup-demo",
          version: "1.0.0",
          permissions: ["pipelines:read"],
          backend_url: base_url
        )

      assert upload_plugin(tgz, sha).status == 201

      en =
        enable_plugin("backup-demo", %{
          "grant" => ["pipelines:read"],
          "pipeline_scope" => "all",
          "backend_ack" => %{"host" => "127.0.0.1", "port" => port, "ips" => ["127.0.0.1"]}
        })
        |> decode_json!(200)

      webhook_secret = en["credentials"]["webhook_secret"]
      api_key = en["credentials"]["api_key"]
      assert is_binary(webhook_secret) and byte_size(webhook_secret) >= 32

      dl_resp =
        admin_conn(:post, "/api/v1/system/backup?download=true")
        |> Router.call(@opts)

      assert dl_resp.status == 200
      {:ok, entries} = :erl_tar.extract({:binary, dl_resp.resp_body}, [:compressed, :memory])
      files_by_name = Map.new(entries, fn {name, bin} -> {to_string(name), bin} end)

      refute Map.has_key?(files_by_name, "plugin-sts-keys.json")
      assert Map.has_key?(files_by_name, "plugins.json")

      plugins_json_raw = files_by_name["plugins.json"]
      refute String.contains?(plugins_json_raw, webhook_secret)
      refute String.contains?(plugins_json_raw, api_key)

      decoded = Jason.decode!(plugins_json_raw)
      [rec] = Enum.filter(decoded["plugins"], &(&1["id"] == "backup-demo"))
      assert rec["webhook_secret"] == nil
      assert rec["needs_credentials_rotate"] == true
    end
  end

  # ============================================================================
  # 3. GATEWAY, ANTI-SSRF, PROXY REAL & CIRCUIT BREAKER (T-01..T-06, T-19)
  # ============================================================================

  describe "Gateway, anti-SSRF, proxy real e circuit breaker (T-01..T-06, T-19)" do
    test "T-01..T-03: recodificação de path, bloqueio de CRLF/NUL/traversal e X-Wally-Hop -> 508" do
      # Segmentos válidos são recodificados em RFC 3986
      assert {:ok, "http://127.0.0.1:9999/items/caf%C3%A9?a=1"} =
               PluginGateway.build_target_url("http://127.0.0.1:9999", ["items", "café"], "a=1")

      # Segmentos hostis rejeitados
      for bad_seg <- [
            "..",
            ".",
            "",
            "a\r\nb",
            "a\nb",
            "a\0b",
            "a b",
            "a/b",
            "a\\b",
            "a%2eb",
            <<255, 254>>
          ] do
        assert {:error, :bad_request, _} =
                 PluginGateway.build_target_url("http://127.0.0.1:9999", [bad_seg], "")
      end

      # Query hostil com %0d/%0a/%00 rejeitada
      for bad_qs <- ["x=1%0d%0aY:2", "x=1%00", "x=1%ZZ"] do
        assert {:error, :bad_request, _} =
                 PluginGateway.build_target_url("http://127.0.0.1:9999", ["ok"], bad_qs)
      end

      # X-Wally-Hop na entrada -> 508 plugin_gateway_loop
      loop_resp =
        admin_conn(:get, "/api/v1/x/any-plugin/ping")
        |> put_req_header("x-wally-hop", "1")
        |> Router.call(@opts)

      assert loop_resp.status == 508
      assert Jason.decode!(loop_resp.resp_body)["error"] == "plugin_gateway_loop"
    end

    test "T-04..T-06: anti-SSRF bloqueia metadata, CGNAT, fd00:ec2, portas de infra, HTTP público e respeita WALLY_PLUGIN_BACKEND_ALLOW" do
      # Metadata, CGNAT, AWS IPv6 ULA, NAT64, 6to4, IPv4-mapped metadata -> bloqueados mesmo com allow_private: true
      for blocked_url <- [
            "http://169.254.169.254:8080",
            "http://100.100.100.200:8080",
            "http://[fd00:ec2::254]:8080",
            "http://[64:ff9b::a9fe:a9fe]:8080",
            "http://[2002:7f00:1::]:8080",
            "http://[::ffff:169.254.169.254]:8080",
            "http://0.0.0.0:8080"
          ] do
        assert {:error, _} = PluginHttp.resolve_backend(blocked_url, allow_private: true),
               "URL SSRF deveria ser bloqueada: #{blocked_url}"
      end

      # Portas de infra sempre bloqueadas mesmo em RFC 1918
      for infra_port <- [22, 2375, 5432, 6333, 6334, 6379, 8006, 8460, 8461] do
        url = "http://192.168.10.109:#{infra_port}"

        assert {:error, :backend_url_blocked} =
                 PluginHttp.resolve_backend(url, allow_private: true),
               "Porta de infra #{infra_port} deveria ser bloqueada"
      end

      # HTTP para destino público exige HTTPS (T-06)
      assert {:error, :https_required} =
               PluginHttp.resolve_backend("http://93.184.216.34:8080", allow_private: true)

      # WALLY_PLUGIN_BACKEND_ALLOW torna-se allowlist obrigatória
      Application.put_env(:wally_west, :plugin_backend_allow, ["10.10.0.0/16:9000"])

      assert {:error, :backend_url_blocked} =
               PluginHttp.resolve_backend("http://192.168.10.50:9000", allow_private: true)

      assert {:ok, _} =
               PluginHttp.resolve_backend("http://10.10.1.5:9000", allow_private: true)
    end

    test "T-02/T-03/T-19: proxy real Bandit remove Authorization/Cookie, envia X-Wally-Plugin-Token verificável e aplica circuit breaker" do
      System.put_env("WALLY_PLUGIN_ALLOW_LOOPBACK", "1")
      {srv, base_url} = start_plug_server!(EchoBackendPlug)
      on_exit(fn -> stop_bandit(srv) end)
      port = URI.parse(base_url).port

      {tgz, sha} =
        build_plugin_tgz!(
          id: "gw-demo",
          version: "1.0.0",
          permissions: ["pipelines:read"],
          backend_url: base_url
        )

      assert upload_plugin(tgz, sha).status == 201

      assert enable_plugin("gw-demo", %{
               "grant" => ["pipelines:read"],
               "pipeline_scope" => "all",
               "backend_ack" => %{"host" => "127.0.0.1", "port" => port, "ips" => ["127.0.0.1"]}
             }).status == 200

      # Proxy real: Authorization e Cookie do usuário NUNCA chegam; X-Wally-* spoofado descartado; token STS válido chega
      gw_resp =
        admin_conn(:get, "/api/v1/x/gw-demo/echo/headers?foo=bar")
        |> put_req_header("cookie", "wally_session=super_secret_cookie")
        |> put_req_header("x-wally-plugin-token", "forged.token.here")
        |> put_req_header("x-forwarded-for", "8.8.8.8")
        |> Router.call(@opts)

      assert gw_resp.status == 200
      assert get_resp_header(gw_resp, "set-cookie") == []
      assert get_resp_header(gw_resp, "x-content-type-options") == ["nosniff"]

      assert get_resp_header(gw_resp, "content-security-policy") == [
               "default-src 'none'; sandbox"
             ]

      echo = Jason.decode!(gw_resp.resp_body)
      hdrs = echo["headers"]
      refute Map.has_key?(hdrs, "authorization")
      refute Map.has_key?(hdrs, "cookie")
      assert hdrs["x-wally-plugin-id"] == "gw-demo"
      assert hdrs["x-wally-hop"] == "1"
      assert hdrs["x-forwarded-for"] == "127.0.0.1"
      assert is_binary(hdrs["x-wally-plugin-token"])
      assert hdrs["x-wally-plugin-token"] != "forged.token.here"

      assert {:ok, claims} =
               PluginSts.verify_token(hdrs["x-wally-plugin-token"], "plugin:gw-demo")

      assert claims["aud"] == "plugin:gw-demo"

      # Content-Type inválido no request -> 400
      bad_ct =
        admin_conn(:post, "/api/v1/x/gw-demo/echo/headers", "{}")
        |> put_req_header("content-type", "application/json\r\nX-Injected: 1")
        |> Router.call(@opts)

      assert bad_ct.status == 400

      # Resposta text/html do backend -> rebaixada para application/octet-stream + attachment
      html_resp = admin_conn(:get, "/api/v1/x/gw-demo/echo/html") |> Router.call(@opts)
      assert html_resp.status == 200
      assert get_resp_header(html_resp, "content-type") == ["application/octet-stream"]
      assert get_resp_header(html_resp, "content-disposition") == ["attachment"]

      # Redirect 302 do backend -> 502 plugin_backend_redirect_blocked
      redir_resp = admin_conn(:get, "/api/v1/x/gw-demo/echo/redirect") |> Router.call(@opts)
      assert redir_resp.status == 502
      assert Jason.decode!(redir_resp.resp_body)["error"] == "plugin_backend_redirect_blocked"

      # T-19 Circuit Breaker: 10 respostas 500 NÃO abrem o circuito
      for _ <- 1..10 do
        r500 = admin_conn(:get, "/api/v1/x/gw-demo/echo/status/500") |> Router.call(@opts)
        assert r500.status == 500
      end

      assert PluginHost.breaker_state("gw-demo").circuit == "closed"

      # 5 falhas de rede/502 de apenas 1 sub NÃO abrem; de 3 subs distintos ABREM o circuito
      for _ <- 1..5, do: PluginHost.breaker_record_failure("gw-demo", "sub_single")
      assert PluginHost.breaker_state("gw-demo").circuit == "closed"

      PluginHost.breaker_record_failure("gw-demo", "sub_a")
      PluginHost.breaker_record_failure("gw-demo", "sub_b")
      PluginHost.breaker_record_failure("gw-demo", "sub_c")
      PluginHost.breaker_record_failure("gw-demo", "sub_a")
      PluginHost.breaker_record_failure("gw-demo", "sub_b")
      assert PluginHost.breaker_state("gw-demo").circuit == "open"

      open_resp = admin_conn(:get, "/api/v1/x/gw-demo/echo/headers") |> Router.call(@opts)
      assert open_resp.status == 503
      assert Jason.decode!(open_resp.resp_body)["error"] == "plugin_backend_unavailable"
      assert get_resp_header(open_resp, "retry-after") != []
    end
  end

  # ============================================================================
  # 4. API KEY wally_plg_, OBO, SoD E ISOLAMENTO DO IDP (T-08, T-09, T-22, T-24)
  # ============================================================================

  describe "API Key wally_plg_, OBO, SoD e isolamento do Salus (T-08, T-09, T-22, T-24)" do
    test "T-22: prefixo wally_plg_ nunca chama Salus/OIDC (válida, inválida, SDK desligado) e aplica rate limit por IP" do
      if :ets.whereis(:wally_v080_salus_counter) == :undefined do
        :ets.new(:wally_v080_salus_counter, [:named_table, :public, :set])
      end

      :ets.insert(:wally_v080_salus_counter, {:calls, 0})

      {salus_srv, salus_url} = start_plug_server!(CountingSalusPlug)
      on_exit(fn -> stop_bandit(salus_srv) end)

      System.put_env("WALLY_SALUS_ISSUER_URL", "#{salus_url}/t/default")
      System.put_env("WALLY_SALUS_CLIENT_ID", "siam_wally")
      System.put_env("WALLY_SALUS_CLIENT_SECRET", "secret_ok")
      System.put_env("WALLY_SALUS_AUDIENCE", "wally-west-api")
      System.put_env("WALLY_SALUS_REQUIRED", "true")
      Salus.reset_cache()

      # Chave inválida com prefixo wally_plg_ -> 401 e 0 chamadas ao Salus
      inv =
        conn(:get, "/api/v1/pipelines")
        |> put_req_header("authorization", "Bearer wally_plg_deadbeef_invalidsecretvalue12345")
        |> Router.call(@opts)

      assert inv.status == 401
      assert :ets.lookup_element(:wally_v080_salus_counter, :calls, 2) == 0

      # Com WALLY_PLUGINS_DISABLED=1 -> 401 imediato e 0 chamadas ao Salus
      System.put_env("WALLY_PLUGINS_DISABLED", "1")

      dis =
        conn(:get, "/api/v1/pipelines")
        |> put_req_header("authorization", "Bearer wally_plg_deadbeef_invalidsecretvalue12345")
        |> Router.call(@opts)

      assert dis.status == 401
      assert :ets.lookup_element(:wally_v080_salus_counter, :calls, 2) == 0
      System.delete_env("WALLY_PLUGINS_DISABLED")

      # 20 falhas por IP -> 21ª retorna 429 rate_limited
      ip = {10, 99, 0, 77}

      for _ <- 1..20 do
        r =
          %{conn(:get, "/api/v1/pipelines") | remote_ip: ip}
          |> put_req_header("authorization", "Bearer wally_plg_11223344_wrongsecret")
          |> Router.call(@opts)

        assert r.status == 401
      end

      r21 =
        %{conn(:get, "/api/v1/pipelines") | remote_ip: ip}
        |> put_req_header("authorization", "Bearer wally_plg_11223344_wrongsecret")
        |> Router.call(@opts)

      assert r21.status == 429
      assert :ets.lookup_element(:wally_v080_salus_counter, :calls, 2) == 0
    end

    test "T-08/T-09/T-24: service nega trigger/logs, OBO preserva SoD, rejeita env/steps e uninstall invalida" do
      System.put_env("WALLY_PLUGIN_ALLOW_LOOPBACK", "1")
      {srv, base_url} = start_plug_server!(EchoBackendPlug)
      on_exit(fn -> stop_bandit(srv) end)
      port = URI.parse(base_url).port

      # Cria pipeline de teste com gate SoD (forbid_trigger_author: true)
      pipe_resp =
        admin_conn(
          :post,
          "/api/v1/pipelines",
          Jason.encode!(%{
            "name" => "plg-obo-pipe",
            "steps" => [
              %{
                "key" => "s1",
                "name" => "Step 1",
                "commands" => ["echo ok"],
                "approval" => %{"forbid_trigger_author" => true}
              }
            ]
          })
        )
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)
        |> decode_json!(201)

      pipe_id = pipe_resp["id"]

      {tgz, sha} =
        build_plugin_tgz!(
          id: "obo-demo",
          version: "1.0.0",
          permissions: ["pipelines:read", "runs:read", "runs:logs:read", "runs:trigger"],
          backend_url: base_url
        )

      assert upload_plugin(tgz, sha).status == 201

      en =
        enable_plugin("obo-demo", %{
          "grant" => ["pipelines:read", "runs:read", "runs:logs:read", "runs:trigger"],
          "pipeline_scope" => [pipe_id],
          "backend_ack" => %{"host" => "127.0.0.1", "port" => port, "ips" => ["127.0.0.1"]}
        })
        |> decode_json!(200)

      api_key = en["credentials"]["api_key"]
      assert String.starts_with?(api_key, "wally_plg_")

      # T-24: wally_plg_ NUNCA consegue :vault_manage nem :iam_admin (rotas proibidas -> 403)
      for forbidden_route <- [
            "/api/v1/secrets",
            "/api/v1/audit",
            "/api/v1/plugin-packages",
            "/api/v1/mcp/config"
          ] do
        r =
          conn(:get, forbidden_route)
          |> put_req_header("authorization", "Bearer #{api_key}")
          |> Router.call(@opts)

        assert r.status == 403, "Esperava 403 em #{forbidden_route}, obteve #{r.status}"
        assert Jason.decode!(r.resp_body)["error"] == "plugin_scope_denied"
      end

      # T-08: modo service (sem OBO) nega runs:trigger e runs:logs:read com 403 obo_required
      trig_no_obo =
        conn(:post, "/api/v1/pipelines/#{pipe_id}/triggers", Jason.encode!(%{}))
        |> put_req_header("content-type", "application/json")
        |> put_req_header("authorization", "Bearer #{api_key}")
        |> Router.call(@opts)

      assert trig_no_obo.status == 403
      assert Jason.decode!(trig_no_obo.resp_body)["error"] == "obo_required"

      log_no_obo =
        conn(:get, "/api/v1/jobs/job-fake-1/log")
        |> put_req_header("authorization", "Bearer #{api_key}")
        |> Router.call(@opts)

      assert log_no_obo.status == 403
      assert Jason.decode!(log_no_obo.resp_body)["error"] == "obo_required"

      # Emite token OBO em nome do operador humano alice
      human_ctx = %{
        method: "salus_session",
        principal: %{
          "principal_id" => "usr_alice_01",
          "email" => "alice@empresa.com",
          "direct_roles" => ["wally:operator"]
        }
      }

      {:ok, rec} = PluginHost.get_record("obo-demo")
      {:ok, issued} = PluginSts.issue_token(human_ctx, rec)

      :ok =
        PluginHost.record_delegation(issued.jti, "obo-demo", human_ctx, issued.perms, issued.exp)

      # T-08: corpo do trigger com env/steps/secrets -> 422 plugin_scope_denied
      for bad_body <- [
            %{"env" => %{"FOO" => "bar"}},
            %{"steps" => [%{"key" => "x", "command" => "id"}]},
            %{"secrets" => ["DB_PASS"]}
          ] do
        bad_trig =
          conn(:post, "/api/v1/pipelines/#{pipe_id}/triggers", Jason.encode!(bad_body))
          |> put_req_header("content-type", "application/json")
          |> put_req_header("authorization", "Bearer #{api_key}")
          |> put_req_header("x-wally-on-behalf-of", issued.token)
          |> Router.call(@opts)

        assert bad_trig.status == 422
        assert Jason.decode!(bad_trig.resp_body)["error"] == "plugin_scope_denied"
      end

      # Trigger válido com OBO cria run com triggered_by humano + via_plugin, preservando SoD
      ok_trig =
        conn(
          :post,
          "/api/v1/pipelines/#{pipe_id}/triggers",
          Jason.encode!(%{"revision" => "abc1234"})
        )
        |> put_req_header("content-type", "application/json")
        |> put_req_header("authorization", "Bearer #{api_key}")
        |> put_req_header("x-wally-on-behalf-of", issued.token)
        |> Router.call(@opts)

      assert ok_trig.status in [201, 202]
      trig_body = Jason.decode!(ok_trig.resp_body)
      trigger_id = trig_body["id"] || trig_body["trigger_id"]
      saved_trigger = WallyWest.Queue.get_trigger(trigger_id)

      assert saved_trigger.triggered_by.principal_id == "usr_alice_01"
      assert saved_trigger.via_plugin == "obo-demo"

      # AppSec A-01: X-Wally-Plugin-Id em rota with_iam_or_vault_manage (backup) -> 403 plugin_scope_denied
      backup_narrowed =
        conn(:post, "/api/v1/system/backup")
        |> put_req_header("authorization", "Bearer #{@admin_token}")
        |> put_req_header("x-wally-plugin-id", "obo-demo")
        |> Router.call(@opts)

      assert backup_narrowed.status == 403
      assert Jason.decode!(backup_narrowed.resp_body)["error"] == "plugin_scope_denied"

      # SoD: o mesmo usuário humano alice NÃO pode aprovar o próprio run disparado via plugin
      [job | _] = WallyWest.Queue.list_jobs() |> Enum.filter(&(&1.trigger_id == trigger_id))
      assert {:error, :forbidden} = Gate.authorize(job, human_ctx)

      # T-09: teto de 50 delegações por sub não expulsa delegação de outro sub
      bob_ctx = %{
        method: "salus_session",
        principal: %{"principal_id" => "usr_bob_02", "direct_roles" => ["wally:operator"]}
      }

      assert :ok = Gate.authorize(job, bob_ctx)

      {:ok, bob_tok} = PluginSts.issue_token(bob_ctx, rec)

      :ok =
        PluginHost.record_delegation(bob_tok.jti, "obo-demo", bob_ctx, bob_tok.perms, bob_tok.exp)

      for _ <- 1..55 do
        {:ok, t} = PluginSts.issue_token(human_ctx, rec)
        :ok = PluginHost.record_delegation(t.jti, "obo-demo", human_ctx, t.perms, t.exp)
      end

      assert {:ok, _} = PluginHost.lookup_delegation(bob_tok.token, "obo-demo")

      # Uninstall invalida API key e delegações OBO imediatamente
      del_obo = admin_conn(:delete, "/api/v1/plugin-packages/obo-demo") |> Router.call(@opts)
      assert del_obo.status in [200, 204]

      assert {:error, :invalid_obo} = PluginHost.lookup_delegation(bob_tok.token, "obo-demo")

      after_del =
        conn(:get, "/api/v1/pipelines")
        |> put_req_header("authorization", "Bearer #{api_key}")
        |> Router.call(@opts)

      assert after_del.status == 401
    end
  end

  # ============================================================================
  # 5. FRONTEND NODE VM: SANDBOX, MESSAGECHANNEL, JSON PURO, ALLOWLIST & ABAS (T-11..T-13)
  # ============================================================================

  describe "Frontend Node VM: plugin-host.js, wally-plugin-sdk.js e #/plugins (T-11, T-12, T-13)" do
    test "T-11/T-12/T-13: 2 abas CI/CD-First em #/plugins (sem dashboards), sandbox=allow-scripts, MessageChannel, JSON puro, api.fetch e sem style=" do
      node = System.find_executable("node") || flunk("node executable not found")
      frontend_dir = Path.expand("../frontend", __DIR__)

      # Verifica zero style= nos arquivos-fonte do SDK/plugin-host
      for rel <- ["sdk/wally-plugin-sdk.js", "ui/plugin-host.js", "ui/platform-extensions.js"] do
        src = File.read!(Path.join(frontend_dir, rel))
        refute src =~ ~r/\sstyle=/i, "Encontrado atributo style= inline em #{rel}"
      end

      runner = """
      const fs = require("fs");
      const vm = require("vm");

      const files = [
        #{Jason.encode!(Path.join(frontend_dir, "ui/language.js"))},
        #{Jason.encode!(Path.join(frontend_dir, "ui/marketplace-plugins.js"))},
        #{Jason.encode!(Path.join(frontend_dir, "sdk/wally-plugin-sdk.js"))},
        #{Jason.encode!(Path.join(frontend_dir, "ui/plugin-host.js"))},
        #{Jason.encode!(Path.join(frontend_dir, "ui/platform-extensions.js"))},
        #{Jason.encode!(Path.join(frontend_dir, "app.js"))}
      ];
      const code = files.map((f) => fs.readFileSync(f, "utf8")).join("\\n");

      const noop = () => {};
      const winListeners = {};
      const createEl = (tag) => {
        const attrs = {};
        const listeners = {};
        const el = {
          tagName: String(tag || "div").toUpperCase(),
          className: "",
          style: {},
          children: [],
          parentNode: null,
          textContent: "",
          innerHTML: "",
          src: "",
          contentWindow: {
            postCalls: [],
            postMessage: function(msg, targetOrigin, transfer) {
              this.postCalls.push({ msg, targetOrigin, transferCount: Array.isArray(transfer) ? transfer.length : 0 });
            }
          },
          setAttribute: (k, v) => { attrs[k] = String(v); },
          getAttribute: (k) => (Object.prototype.hasOwnProperty.call(attrs, k) ? attrs[k] : null),
          hasAttribute: (k) => Object.prototype.hasOwnProperty.call(attrs, k),
          removeAttribute: (k) => { delete attrs[k]; },
          addEventListener: (ev, fn) => { (listeners[ev] = listeners[ev] || []).push(fn); },
          dispatch: (ev) => { (listeners[ev] || []).forEach((fn) => fn()); },
          appendChild: function(child) { child.parentNode = this; this.children.push(child); return child; },
          removeChild: function(child) {
            const idx = this.children.indexOf(child);
            if (idx >= 0) this.children.splice(idx, 1);
            child.parentNode = null;
          },
          querySelector: function(sel) {
            if (sel === ".wph-body") return this._bodyEl || null;
            return null;
          },
          querySelectorAll: () => [],
          classList: { add: noop, remove: noop, toggle: noop, contains: () => false },
          focus: noop
        };
        return el;
      };

      class FakePort {
        constructor() { this.onmessage = null; this.sent = []; this.closed = false; this.peer = null; }
        postMessage(msg) { this.sent.push(msg); if (this.peer && typeof this.peer.onmessage === "function") this.peer.onmessage({ data: msg }); }
        start() {}
        close() { this.closed = true; }
      }
      class FakeMessageChannel {
        constructor() {
          this.port1 = new FakePort();
          this.port2 = new FakePort();
          this.port1.peer = this.port2;
          this.port2.peer = this.port1;
        }
      }

      const toastsEl = createEl("div");
      const sandbox = {
        console,
        Map, Set, Date, URL, URLSearchParams, Uint8Array, ArrayBuffer,
        MessageChannel: FakeMessageChannel,
        crypto: { getRandomValues: (arr) => { for (let i = 0; i < arr.length; i++) arr[i] = (i + 17) & 255; return arr; } },
        addEventListener: (ev, fn) => { (winListeners[ev] = winListeners[ev] || []).push(fn); },
        removeEventListener: noop,
        requestAnimationFrame: noop,
        scrollTo: noop,
        innerWidth: 1600,
        setTimeout: () => 1,
        clearTimeout: noop,
        setInterval: () => 1,
        clearInterval: noop,
        Blob: function() {},
        EventSource: function() { this.close = noop; this.addEventListener = noop; },
        AbortController: function() { this.abort = noop; this.signal = {}; },
        fetch: () => Promise.resolve({
          ok: true, status: 200,
          headers: { get: () => "application/json" },
          json: () => Promise.resolve({ data: [] }),
          text: () => Promise.resolve("{}")
        }),
        location: { hash: "#/plugins", pathname: "/", search: "", origin: "http://127.0.0.1:8390", href: "http://127.0.0.1:8390/#/plugins", replace: function(h){ this.hash = h; }, reload: noop },
        history: { replaceState: noop, pushState: noop },
        localStorage: { getItem: () => null, setItem: noop, removeItem: noop },
        sessionStorage: { getItem: () => null, setItem: noop, removeItem: noop },
        navigator: { language: "pt-BR", clipboard: { writeText: () => Promise.resolve() } },
        document: {
          title: "",
          addEventListener: noop,
          documentElement: { lang: "pt-BR", getAttribute: () => "light", setAttribute: noop },
          body: createEl("body"),
          head: createEl("head"),
          fonts: { ready: { then: noop } },
          getElementById: (id) => (id === "wph-toasts" ? toastsEl : createEl("div")),
          querySelector: () => null,
          querySelectorAll: () => [],
          createElement: createEl,
          activeElement: null
        }
      };
      sandbox.window = sandbox;
      sandbox.globalThis = sandbox;
      vm.createContext(sandbox);
      vm.runInContext(code, sandbox);

      const host = sandbox.WallyPluginHost;
      const sha = "a".repeat(64);
      const plugin = {
        id: "demo-plg",
        version: "1.0.0",
        pkg_sha256: sha,
        isolation: "sandboxed",
        title: { "pt-BR": "Demo Plugin", en: "Demo Plugin" },
        perms: ["pipelines:read", "runs:trigger"],
        shell_url: "/plugin-host/demo-plg/" + sha + "/shell.html",
        entry_url: "/plugin-assets/demo-plg/" + sha + "/entry.js"
      };
      const ext = { point: "page", id: "main", title: { "pt-BR": "Principal", en: "Main" } };

      // 1) Montagem do iframe: sandbox="allow-scripts" EXATO, allow="", referrerpolicy="no-referrer", nonce após #
      const slotEl = createEl("section");
      slotEl._bodyEl = createEl("div");
      host.mountSinglePluginSlot(slotEl, plugin, ext, { route: { path: "/" } });
      const entry = host.getActiveFrames().get("demo-plg:page:main");
      const iframe = entry.iframe;
      const sandboxAttr = iframe.getAttribute("sandbox");
      const allowAttr = iframe.getAttribute("allow");
      const refAttr = iframe.getAttribute("referrerpolicy");
      const iframeSrc = iframe.src;

      // 2) Handshake MessageChannel: origin != "null" ignorado; ready válido -> 1 init com "*"; 2º ready -> ignorado/violação
      host.handleWindowMessage({ origin: "https://evil.test", source: iframe.contentWindow, data: { v: 1, type: "ready", nonce: entry.nonce } });
      const postsAfterBadOrigin = iframe.contentWindow.postCalls.length;

      host.handleWindowMessage({ origin: "null", source: iframe.contentWindow, data: { v: 1, type: "ready", nonce: entry.nonce } });
      const postsAfterFirstReady = iframe.contentWindow.postCalls.length;
      const initMsg = iframe.contentWindow.postCalls[0];

      host.handleWindowMessage({ origin: "null", source: iframe.contentWindow, data: { v: 1, type: "ready", nonce: entry.nonce } });
      const postsAfterSecondReady = iframe.contentWindow.postCalls.length;
      const violationsAfterDupReady = entry.violations.length;

      // 3) Validação JSON pura: __proto__, constructor, Map, ciclo, profundidade > 8
      const protoObj = JSON.parse('{"__proto__":{"admin":true}}');
      const ctorObj = { constructor: { prototype: { admin: true } } };
      const cyclic = { a: 1 }; cyclic.self = cyclic;
      let deep = { v: 1 }; for (let i = 0; i < 10; i++) deep = { next: deep };

      const jsonChecks = {
        protoRejected: !host.validateAndClonePureJson(protoObj).ok,
        ctorRejected: !host.validateAndClonePureJson(ctorObj).ok,
        mapRejected: !host.validateAndClonePureJson(new Map()).ok,
        cycleRejected: !host.validateAndClonePureJson(cyclic).ok,
        depthRejected: !host.validateAndClonePureJson(deep).ok,
        validAccepted: host.validateAndClonePureJson({ v: 1, ok: true }).ok,
        noPollution: ({}).admin === undefined
      };

      // 4) api.fetch allowlist regex (incluindo runs:artifacts:read) e trigger body
      const fetchChecks = {
        pipelinesAllowed: host.checkApiFetchPermission(["pipelines:read"], "GET", "/api/v1/pipelines").ok,
        artifactsListAllowed: host.checkApiFetchPermission(["runs:artifacts:read"], "GET", "/api/v1/jobs/job-1/artifacts").ok,
        artifactsFileAllowed: host.checkApiFetchPermission(["runs:artifacts:read"], "GET", "/api/v1/jobs/job-1/artifacts/report.json").ok,
        artifactsDeniedWithoutPerm: !host.checkApiFetchPermission(["runs:read"], "GET", "/api/v1/jobs/job-1/artifacts").ok,
        vaultDenied: !host.checkApiFetchPermission(["pipelines:read"], "GET", "/api/v1/vault").ok,
        traversalDenied: !host.checkApiFetchPermission(["pipelines:read"], "GET", "/api/v1/../vault").ok,
        missingPermDenied: !host.checkApiFetchPermission(["pipelines:read"], "GET", "/api/v1/runs").ok,
        triggerEnvDenied: !host.validateTriggerBody({ env: { A: "1" } }).ok,
        triggerValidAllowed: host.validateTriggerBody({ ref: "main", params: { x: "1" } }).ok
      };

      // 5) entry_url hostil rejeitada (T-13)
      const urlChecks = {
        evilScheme: !host.isValidEntryUrl("https://evil/x.js"),
        evilProtoRel: !host.isValidEntryUrl("//evil/x.js"),
        evilTraversal: !host.isValidEntryUrl("/plugin-assets/demo-plg/" + sha + "/../x.js"),
        validEntry: host.isValidEntryUrl(plugin.entry_url)
      };

      // 6) Segundo load no iframe remove o iframe por segurança (T-11)
      iframe.dispatch("load");
      const activeAfterFirstLoad = host.getActiveFrames().has("demo-plg:page:main");
      iframe.dispatch("load");
      const activeAfterSecondLoad = host.getActiveFrames().has("demo-plg:page:main");

      // 7) 2 abas CI/CD-First em #/plugins (installed + develop, zero dashboards) e sem style= inline
      const extState = sandbox.ensurePlatformExtensionsState();
      extState.sdkPackagesLoaded = true;
      extState.bundledCatalogLoaded = true;
      extState.activeTab = "installed";
      const htmlInstalled = sandbox.platformExtensionsView();
      extState.activeTab = "develop";
      const htmlDevelop = sandbox.platformExtensionsView();
      extState.activeTab = "dashboards";
      sandbox.ensurePlatformExtensionsState();
      const normalizedFromDashboards = extState.activeTab;

      process.stdout.write(JSON.stringify({
        sandboxAttr, allowAttr, refAttr, iframeSrc,
        postsAfterBadOrigin, postsAfterFirstReady, postsAfterSecondReady, violationsAfterDupReady,
        initType: initMsg && initMsg.msg && initMsg.msg.type,
        initTransferCount: initMsg && initMsg.transferCount,
        jsonChecks, fetchChecks, urlChecks,
        activeAfterFirstLoad, activeAfterSecondLoad,
        normalizedFromDashboards,
        has2Tabs: htmlInstalled.includes("plg-tab-installed") && htmlInstalled.includes("plg-tab-develop"),
        noDashboardsTab: !htmlInstalled.includes("plg-tab-dashboards") && !htmlInstalled.includes("Dashboards") && !htmlDevelop.includes("plg-tab-dashboards"),
        noInlineStyle: !/\\sstyle=/i.test(htmlInstalled + htmlDevelop)
      }));
      """

      {stdout, status} = System.cmd(node, ["-e", runner], stderr_to_stdout: true)
      assert status == 0, "Node VM v0.8.0 falhou (status #{status}):\n#{stdout}"
      out = Jason.decode!(stdout)

      assert out["sandboxAttr"] == "allow-scripts"
      assert out["allowAttr"] == ""
      assert out["refAttr"] == "no-referrer"
      assert out["iframeSrc"] =~ ~r|^/plugin-host/demo-plg/[0-9a-f]{64}/shell\.html#n=|
      assert out["postsAfterBadOrigin"] == 0
      assert out["postsAfterFirstReady"] == 1
      assert out["postsAfterSecondReady"] == 1
      assert out["violationsAfterDupReady"] >= 1
      assert out["initType"] == "init"
      assert out["initTransferCount"] == 1
      assert out["activeAfterFirstLoad"] == true
      assert out["activeAfterSecondLoad"] == false

      assert out["jsonChecks"] == %{
               "protoRejected" => true,
               "ctorRejected" => true,
               "mapRejected" => true,
               "cycleRejected" => true,
               "depthRejected" => true,
               "validAccepted" => true,
               "noPollution" => true
             }

      assert out["fetchChecks"] == %{
               "pipelinesAllowed" => true,
               "artifactsListAllowed" => true,
               "artifactsFileAllowed" => true,
               "artifactsDeniedWithoutPerm" => true,
               "vaultDenied" => true,
               "traversalDenied" => true,
               "missingPermDenied" => true,
               "triggerEnvDenied" => true,
               "triggerValidAllowed" => true
             }

      assert out["urlChecks"] == %{
               "evilScheme" => true,
               "evilProtoRel" => true,
               "evilTraversal" => true,
               "validEntry" => true
             }

      assert out["normalizedFromDashboards"] == "installed"
      assert out["has2Tabs"] == true
      assert out["noDashboardsTab"] == true
      assert out["noInlineStyle"] == true
    end
  end

  # ============================================================================
  # 6. GAP-CLOSURE G4: CSP SEM PUBLIC_ORIGIN, WEBHOOK HMAC + 410 + METRICS, CLI E2E
  # ============================================================================

  describe "Gap-Closure G4: shell.html CSP, PluginEvents HMAC/410/metrics e CLI ./bin/wally" do
    test "Teste 13: shell.html CSP deriva origin do header Host quando WALLY_PUBLIC_ORIGIN não está definido" do
      System.delete_env("WALLY_PUBLIC_ORIGIN")

      {tgz, sha} = build_plugin_tgz!(id: "csp-host-demo", version: "1.0.0")
      assert upload_plugin(tgz, sha).status == 201

      assert enable_plugin("csp-host-demo", %{"grant" => [], "pipeline_scope" => []}).status ==
               200

      base_conn = conn(:get, "/plugin-host/csp-host-demo/#{sha}/shell.html")

      resp =
        %{
          base_conn
          | host: "192.168.10.232",
            port: 8390,
            req_headers: [{"host", "192.168.10.232:8390"} | base_conn.req_headers]
        }
        |> Router.call(@opts)

      assert resp.status == 200
      assert get_resp_header(resp, "x-frame-options") == ["SAMEORIGIN"]
      [csp] = get_resp_header(resp, "content-security-policy")

      expected_sdk = "http://192.168.10.232:8390/sdk/"
      expected_assets = "http://192.168.10.232:8390/plugin-assets/csp-host-demo/#{sha}/"

      assert csp =~ "sandbox allow-scripts"
      assert csp =~ "script-src #{expected_sdk} #{expected_assets}"
      assert csp =~ "style-src #{expected_sdk} #{expected_assets}"
      refute csp =~ "script-src 'self'"
      refute csp =~ "style-src 'self'"
      assert csp =~ "connect-src 'none'"
      assert csp =~ "frame-ancestors 'self'"

      tls_resp =
        %{
          base_conn
          | host: "wally.lab.exemplo.interno",
            port: 8390,
            req_headers: [
              {"host", "wally.lab.exemplo.interno"},
              {"x-forwarded-proto", "https"}
              | base_conn.req_headers
            ]
        }
        |> Router.call(@opts)

      assert tls_resp.status == 200
      [tls_csp] = get_resp_header(tls_resp, "content-security-policy")
      assert tls_csp =~ "script-src https://wally.lab.exemplo.interno/sdk/"
      assert tls_csp =~ "style-src https://wally.lab.exemplo.interno/sdk/"
    end

    test "Teste 14: PluginEvents webhook HMAC real, duration_ms em /api/v1/runs, 410 Gone pausa e /metrics Prometheus" do
      System.put_env("WALLY_PLUGIN_ALLOW_LOOPBACK", "1")
      Application.put_env(:wally_west, :retry_backoff, :zero)

      if :ets.whereis(:wally_v080_webhook_sink) != :undefined do
        :ets.delete(:wally_v080_webhook_sink)
      end

      :ets.new(:wally_v080_webhook_sink, [:named_table, :public, :set])
      :ets.insert(:wally_v080_webhook_sink, {:status_code, 200})
      :ets.insert(:wally_v080_webhook_sink, {:seq, 0})

      on_exit(fn ->
        if :ets.whereis(:wally_v080_webhook_sink) != :undefined do
          :ets.delete(:wally_v080_webhook_sink)
        end
      end)

      {wh_srv, wh_base_url} = start_plug_server!(WebhookReceiverPlug)
      on_exit(fn -> stop_bandit(wh_srv) end)
      wh_port = URI.parse(wh_base_url).port

      # 1) Cria pipeline real e instala/habilita plugin assinante de run_finished
      pipe =
        admin_conn(
          :post,
          "/api/v1/pipelines",
          Jason.encode!(%{
            "name" => "wh-hmac-metrics-pipe",
            "steps" => [
              %{
                "key" => "s1",
                "name" => "Echo OK",
                "commands" => ["echo webhook_hmac_ok"]
              }
            ]
          })
        )
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)
        |> decode_json!(201)

      pipe_id = pipe["id"]

      {tgz, sha} =
        build_plugin_tgz!(
          id: "wh-demo",
          version: "1.0.0",
          permissions: ["pipelines:read", "runs:read", "events:read"],
          events: ["run_finished"],
          backend_url: wh_base_url
        )

      assert upload_plugin(tgz, sha).status == 201

      en =
        enable_plugin("wh-demo", %{
          "grant" => ["pipelines:read", "runs:read", "events:read"],
          "pipeline_scope" => [pipe_id],
          "backend_ack" => %{
            "host" => "127.0.0.1",
            "port" => wh_port,
            "ips" => ["127.0.0.1"]
          }
        })
        |> decode_json!(200)

      webhook_secret = en["credentials"]["webhook_secret"]
      assert is_binary(webhook_secret) and byte_size(webhook_secret) >= 32

      # Chamada ao gateway para exercitar wally_plugin_gateway_requests_total
      gw_ok = admin_conn(:get, "/api/v1/x/wh-demo/healthz") |> Router.call(@opts)
      assert gw_ok.status == 200

      # 2) Dispara 1º run real e aguarda entrega de webhook run_finished
      trig1 =
        admin_conn(:post, "/api/v1/pipelines/#{pipe_id}/triggers", Jason.encode!(%{}))
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)
        |> decode_json!(201)

      run1_id = trig1["id"] || trig1["trigger_id"]

      deliveries1 =
        wait_until(
          fn ->
            resp =
              admin_conn(:get, "/api/v1/plugin-packages/wh-demo/deliveries")
              |> Router.call(@opts)
              |> decode_json!(200)

            list = resp["data"] || []

            if Enum.any?(list, &(&1["type"] == "run_finished" and &1["status"] == "delivered")) do
              list
            else
              nil
            end
          end,
          10_000
        )

      assert Enum.any?(
               deliveries1,
               &(&1["type"] == "run_finished" and &1["status"] == "delivered")
             )

      # Valida payload e assinatura HMAC-SHA256 recebidos no Bandit efêmero
      received_reqs =
        :ets.match_object(:wally_v080_webhook_sink, {{:req, :_}, :_})
        |> Enum.sort_by(fn {{:req, seq}, _} -> seq end)
        |> Enum.map(fn {_k, v} -> v end)

      assert [req1 | _] = received_reqs
      assert req1.headers["x-wally-event"] == "run_finished"

      assert is_binary(req1.headers["x-wally-delivery"]) and
               req1.headers["x-wally-delivery"] != ""

      sig_hdr = req1.headers["x-wally-signature"]
      assert is_binary(sig_hdr)

      assert [_, ts_str, v1_hex] = Regex.run(~r/^t=(\d+),v1=([0-9a-f]{64})$/, sig_hdr)

      expected_hmac =
        WallyWest.Notifications.hmac_sha256_hex(webhook_secret, "#{ts_str}.#{req1.body}")

      assert v1_hex == expected_hmac

      wh_payload = Jason.decode!(req1.body)
      assert wh_payload["type"] == "run_finished"
      assert wh_payload["data"]["pipeline_id"] == pipe_id
      assert wh_payload["data"]["run_id"] == run1_id
      assert wh_payload["data"]["status"] == "succeeded"
      assert is_integer(wh_payload["data"]["duration_ms"])

      # Confirma duration_ms inteiro em GET /api/v1/runs
      runs_body =
        admin_conn(:get, "/api/v1/runs")
        |> Router.call(@opts)
        |> decode_json!(200)

      run1_entry = Enum.find(runs_body["data"], &(&1["id"] == run1_id))
      assert is_map(run1_entry)
      assert is_integer(run1_entry["duration_ms"])

      # Confirma métricas Prometheus em GET /metrics
      metrics_resp = admin_conn(:get, "/metrics") |> Router.call(@opts)
      assert metrics_resp.status == 200
      m_body = metrics_resp.resp_body
      assert m_body =~ ~r/wally_plugins_total\{state="enabled"\}\s+[1-9]\d*/
      assert m_body =~ "wally_plugin_circuit_breaker_open "
      assert m_body =~ ~r/wally_plugin_gateway_requests_total\{status_class="2xx"\}\s+[1-9]\d*/
      assert m_body =~ ~r/wally_plugin_webhook_deliveries_total\{outcome="ok"\}\s+[1-9]\d*/

      # 3) Mock passa a retornar 410 Gone -> 2º run pausa webhooks do plugin
      :ets.insert(:wally_v080_webhook_sink, {:status_code, 410})

      _trig2 =
        admin_conn(:post, "/api/v1/pipelines/#{pipe_id}/triggers", Jason.encode!(%{}))
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)
        |> decode_json!(201)

      deliveries2 =
        wait_until(
          fn ->
            resp =
              admin_conn(:get, "/api/v1/plugin-packages/wh-demo/deliveries")
              |> Router.call(@opts)
              |> decode_json!(200)

            list = resp["data"] || []

            if Enum.any?(list, &String.contains?(to_string(&1["status"]), "paused")) do
              list
            else
              nil
            end
          end,
          10_000
        )

      assert Enum.any?(deliveries2, &(&1["status"] == "paused_410"))

      # Aguarda GenServer.cast(:pause_webhooks) refletir no registro do plugin
      paused_rec =
        wait_until(
          fn ->
            case PluginHost.get_record("wh-demo") do
              {:ok, %{"webhooks_paused" => true} = rec} -> rec
              _ -> nil
            end
          end,
          5_000
        )

      assert paused_rec["webhooks_paused"] == true

      metrics_after_410 = admin_conn(:get, "/metrics") |> Router.call(@opts)

      assert metrics_after_410.resp_body =~
               ~r/wally_plugin_webhook_deliveries_total\{outcome="paused"\}\s+[1-9]\d*/

      count_after_410 = :ets.lookup_element(:wally_v080_webhook_sink, :seq, 2)

      # 4) 3º run real termina com sucesso mas NÃO dispara mais webhook (pausado)
      trig3 =
        admin_conn(:post, "/api/v1/pipelines/#{pipe_id}/triggers", Jason.encode!(%{}))
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)
        |> decode_json!(201)

      run3_id = trig3["id"] || trig3["trigger_id"]

      wait_until(
        fn ->
          runs =
            admin_conn(:get, "/api/v1/runs")
            |> Router.call(@opts)
            |> decode_json!(200)

          r3 = Enum.find(runs["data"], &(&1["id"] == run3_id))
          if is_map(r3) and r3["status"] == "succeeded", do: r3, else: nil
        end,
        10_000
      )

      Process.sleep(150)
      assert :ets.lookup_element(:wally_v080_webhook_sink, :seq, 2) == count_after_410
    end

    test "Teste 15: CLI ./bin/wally plugin-packages E2E real contra Bandit (install, list, show, enable, rotate-key, rotate-webhook, disable, uninstall)" do
      System.put_env("WALLY_PLUGIN_ALLOW_LOOPBACK", "1")

      {backend_srv, backend_url} = start_plug_server!(EchoBackendPlug)
      on_exit(fn -> stop_bandit(backend_srv) end)
      backend_port = URI.parse(backend_url).port

      {ctrl_srv, ctrl_url} = start_plug_server!(Router)
      on_exit(fn -> stop_bandit(ctrl_srv) end)

      {tgz, sha} =
        build_plugin_tgz!(
          id: "cli-plg-demo",
          version: "1.0.0",
          permissions: ["pipelines:read"],
          backend_url: backend_url
        )

      tgz_path = Path.join(System.tmp_dir!(), "wally-cli-plg-#{WallyWest.Ids.new()}.tgz")
      File.write!(tgz_path, tgz)
      on_exit(fn -> File.rm(tgz_path) end)

      wally_bin = Path.expand("../bin/wally", __DIR__)
      cli_env = [{"WALLY_URL", ctrl_url}, {"WALLY_TOKEN", @admin_token}]

      run_cli = fn args ->
        {out, status} =
          System.cmd("bash", [wally_bin, "plugin-packages" | args],
            env: cli_env,
            stderr_to_stdout: true
          )

        assert status == 0, "CLI plugin-packages #{inspect(args)} falhou (#{status}):\n#{out}"
        Jason.decode!(out)
      end

      # 1) install
      installed = run_cli.(["install", tgz_path, "--sha256", sha])
      assert installed["id"] == "cli-plg-demo"
      assert installed["state"] == "installed"

      # 2) list
      listed = run_cli.(["list"])
      assert Enum.any?(listed["data"], &(&1["id"] == "cli-plg-demo"))

      # 3) show
      shown = run_cli.(["show", "cli-plg-demo"])
      assert shown["id"] == "cli-plg-demo"
      assert shown["version"] == "1.0.0"

      # 4) enable
      enabled =
        run_cli.([
          "enable",
          "cli-plg-demo",
          "--grant",
          "pipelines:read",
          "--pipeline-scope",
          "all",
          "--backend-ack",
          "127.0.0.1:#{backend_port}:127.0.0.1"
        ])

      assert enabled["state"] == "enabled"
      assert String.starts_with?(enabled["credentials"]["api_key"], "wally_plg_")
      assert is_binary(enabled["credentials"]["webhook_secret"])

      # 5) rotate-key
      rot_key = run_cli.(["rotate-key", "cli-plg-demo"])
      assert rot_key["kind"] == "api_key"
      assert String.starts_with?(rot_key["api_key"], "wally_plg_")
      assert rot_key["api_key"] != enabled["credentials"]["api_key"]

      # 6) rotate-webhook
      rot_wh = run_cli.(["rotate-webhook", "cli-plg-demo"])
      assert rot_wh["kind"] == "webhook_secret"
      assert is_binary(rot_wh["webhook_secret"])
      assert rot_wh["webhook_secret"] != enabled["credentials"]["webhook_secret"]

      # 7) disable
      disabled = run_cli.(["disable", "cli-plg-demo"])
      assert disabled["state"] == "disabled"

      # 8) uninstall
      uninstalled = run_cli.(["uninstall", "cli-plg-demo"])
      assert uninstalled["status"] == "uninstalled"
      assert uninstalled["id"] == "cli-plg-demo"
    end

    test "Teste 16: GET /api/v1/plugin-packages/:id pré-preenche backend_ack apenas para admin (zero leak para não-admin)" do
      System.put_env("WALLY_PLUGIN_ALLOW_LOOPBACK", "1")

      {backend_srv, backend_url} = start_plug_server!(EchoBackendPlug)
      on_exit(fn -> stop_bandit(backend_srv) end)
      backend_port = URI.parse(backend_url).port

      {tgz, sha} =
        build_plugin_tgz!(
          id: "consent-prefill-demo",
          version: "1.0.0",
          permissions: ["pipelines:read", "events:read"],
          events: ["run_finished"],
          backend_url: backend_url
        )

      assert upload_plugin(tgz, sha).status == 201

      # Admin recebe url, host, port e ips resolvidos para pré-preencher o modal de consentimento
      admin_detail =
        admin_conn(:get, "/api/v1/plugin-packages/consent-prefill-demo")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert admin_detail["backend"]["configured"] == true
      assert admin_detail["backend"]["url"] == backend_url
      assert admin_detail["backend"]["host"] == "127.0.0.1"
      assert admin_detail["backend"]["port"] == backend_port
      assert admin_detail["backend"]["ips"] == ["127.0.0.1"]
      refute Map.has_key?(admin_detail["backend"], "resolve_error")

      # Habilita o plugin e confirma que usuário não-admin NÃO recebe url/host/port/ips internos
      en =
        enable_plugin("consent-prefill-demo", %{
          "grant" => ["pipelines:read"],
          "pipeline_scope" => "all",
          "backend_ack" => %{
            "host" => "127.0.0.1",
            "port" => backend_port,
            "ips" => ["127.0.0.1"]
          }
        })
        |> decode_json!(200)

      assert en["state"] == "enabled"

      {:ok, non_admin_detail} = PluginHost.get("consent-prefill-demo", false)
      assert non_admin_detail["backend"]["configured"] == true
      refute Map.has_key?(non_admin_detail["backend"], "url")
      refute Map.has_key?(non_admin_detail["backend"], "host")
      refute Map.has_key?(non_admin_detail["backend"], "port")
      refute Map.has_key?(non_admin_detail["backend"], "ips")

      # Sem WALLY_PLUGIN_ALLOW_LOOPBACK, admin ainda recebe url + resolve_error diagnóstico
      System.delete_env("WALLY_PLUGIN_ALLOW_LOOPBACK")

      blocked_detail =
        admin_conn(:get, "/api/v1/plugin-packages/consent-prefill-demo")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert blocked_detail["backend"]["url"] == backend_url
      assert blocked_detail["backend"]["resolve_error"] == "backend_url_blocked"
    end

    test "Teste 17: AES-256-GCM em repouso no plugins.json, migração legado, rekey_vault, WALLY_BACKUP_PLUGIN_PACKAGES=0 e aliases CLI actions/plugin-package" do
      WallyWest.Integrations.reset()
      on_exit(fn -> WallyWest.Integrations.reset() end)

      System.put_env("WALLY_PLUGIN_ALLOW_LOOPBACK", "1")
      old_key = String.duplicate("a1", 32)
      new_key = String.duplicate("b2", 32)
      wrong_key = String.duplicate("c3", 32)
      System.put_env("WALLY_MASTER_KEY", old_key)

      {backend_srv, backend_url} = start_plug_server!(EchoBackendPlug)
      on_exit(fn -> stop_bandit(backend_srv) end)
      backend_port = URI.parse(backend_url).port

      {tgz, sha} =
        build_plugin_tgz!(
          id: "enc-hardening-demo",
          version: "1.0.0",
          permissions: ["pipelines:read", "events:read"],
          events: ["run_finished"],
          backend_url: backend_url
        )

      assert upload_plugin(tgz, sha).status == 201

      en =
        enable_plugin("enc-hardening-demo", %{
          "grant" => ["pipelines:read", "events:read"],
          "pipeline_scope" => "all",
          "backend_ack" => %{
            "host" => "127.0.0.1",
            "port" => backend_port,
            "ips" => ["127.0.0.1"]
          }
        })
        |> decode_json!(200)

      initial_secret = en["credentials"]["webhook_secret"]
      assert is_binary(initial_secret) and byte_size(initial_secret) >= 32

      # Rotaciona webhook_secret para popular também webhook_secret_prev em disco
      {:ok, %{"webhook_secret" => rotated_secret}} =
        PluginHost.rotate_credential("enc-hardening-demo", "webhook_secret", "test-admin")

      assert is_binary(rotated_secret) and rotated_secret != initial_secret

      # (a) plugins.json em disco NÃO contém texto plano, contém $enc aes_256_gcm_v1 e sobrevive a reload
      raw_disk = File.read!(PluginHost.plugins_json_path())
      refute String.contains?(raw_disk, rotated_secret)
      refute String.contains?(raw_disk, initial_secret)

      disk_decoded = Jason.decode!(raw_disk)
      [rec_disk] = Enum.filter(disk_decoded["plugins"], &(&1["id"] == "enc-hardening-demo"))
      assert rec_disk["webhook_secret"]["$enc"] == "aes_256_gcm_v1"
      assert is_binary(rec_disk["webhook_secret"]["iv"])
      assert is_binary(rec_disk["webhook_secret"]["ct"])
      assert is_binary(rec_disk["webhook_secret"]["tag"])
      assert rec_disk["webhook_secret_prev"]["$enc"] == "aes_256_gcm_v1"

      assert :ok = PluginHost.reload()
      {:ok, rec_reloaded} = PluginHost.get_record("enc-hardening-demo")
      assert rec_reloaded["state"] == "enabled"
      assert rec_reloaded["webhook_secret"] == rotated_secret
      assert rec_reloaded["webhook_secret_prev"] == initial_secret
      assert rec_reloaded["needs_credentials_rotate"] == false

      # (b) Registro legado com webhook_secret em texto plano em plugins.json é carregado e migrado para cifrado no disco
      legacy_secret = "legacy_plain_webhook_secret_v079_compat_0123456789"

      legacy_plugins =
        Enum.map(disk_decoded["plugins"], fn item ->
          if item["id"] == "enc-hardening-demo" do
            item
            |> Map.put("webhook_secret", legacy_secret)
            |> Map.put("webhook_secret_prev", nil)
            |> Map.put("webhook_prev_expires_at", nil)
          else
            item
          end
        end)

      File.write!(
        PluginHost.plugins_json_path(),
        Jason.encode!(Map.put(disk_decoded, "plugins", legacy_plugins), pretty: true) <> "\n"
      )

      assert String.contains?(File.read!(PluginHost.plugins_json_path()), legacy_secret)

      assert :ok = PluginHost.reload()
      {:ok, rec_legacy} = PluginHost.get_record("enc-hardening-demo")
      assert rec_legacy["state"] == "enabled"
      assert rec_legacy["webhook_secret"] == legacy_secret
      assert rec_legacy["needs_credentials_rotate"] == false

      migrated_raw = File.read!(PluginHost.plugins_json_path())
      refute String.contains?(migrated_raw, legacy_secret)
      migrated_decoded = Jason.decode!(migrated_raw)

      [rec_migrated] =
        Enum.filter(migrated_decoded["plugins"], &(&1["id"] == "enc-hardening-demo"))

      assert rec_migrated["webhook_secret"]["$enc"] == "aes_256_gcm_v1"
      ct_old_key = rec_migrated["webhook_secret"]["ct"]

      # (c) WallyWest.rekey_vault/1 com WALLY_MASTER_KEY_PREVIOUS -> WALLY_MASTER_KEY recifra plugins.json
      assert {:ok, _} = WallyWest.put_secret("PLUGIN_REKEY_SYNC_TEST", "vault_secret_value")

      System.put_env("WALLY_MASTER_KEY", new_key)
      System.put_env("WALLY_MASTER_KEY_PREVIOUS", old_key)

      # Decifragem do envelope antigo funciona via fallback WALLY_MASTER_KEY_PREVIOUS e exige AAD exato
      assert {:ok, ^legacy_secret} =
               WallyWest.Integrations.decrypt_json_envelope(
                 rec_migrated["webhook_secret"],
                 "wally:plugin_webhook_secret:enc-hardening-demo"
               )

      assert :error =
               WallyWest.Integrations.decrypt_json_envelope(
                 rec_migrated["webhook_secret"],
                 "wally:plugin_webhook_secret:other-plugin"
               )

      assert {:ok, report} = WallyWest.rekey_vault("test-admin")
      assert report["status"] == "ok"
      assert report["rekeyed_records"] >= 1
      assert report["rekeyed_envelopes"] >= 1
      assert report["plugin_secrets_reencrypted"] >= 1

      rekeyed_raw = File.read!(PluginHost.plugins_json_path())
      refute String.contains?(rekeyed_raw, legacy_secret)
      rekeyed_decoded = Jason.decode!(rekeyed_raw)
      [rec_rekeyed] = Enum.filter(rekeyed_decoded["plugins"], &(&1["id"] == "enc-hardening-demo"))
      assert rec_rekeyed["webhook_secret"]["$enc"] == "aes_256_gcm_v1"
      assert rec_rekeyed["webhook_secret"]["ct"] != ct_old_key

      # Reload apenas com a nova WALLY_MASTER_KEY (sem PREVIOUS) decifra com sucesso
      System.delete_env("WALLY_MASTER_KEY_PREVIOUS")
      assert :ok = PluginHost.reload()
      {:ok, rec_after_rekey} = PluginHost.get_record("enc-hardening-demo")
      assert rec_after_rekey["state"] == "enabled"
      assert rec_after_rekey["webhook_secret"] == legacy_secret
      assert rec_after_rekey["needs_credentials_rotate"] == false

      # Fail-closed com chave errada sem PREVIOUS -> disabled + needs_credentials_rotate + webhook_secret=nil
      System.put_env("WALLY_MASTER_KEY", wrong_key)
      assert :ok = PluginHost.reload()
      {:ok, rec_fail_closed} = PluginHost.get_record("enc-hardening-demo")
      assert rec_fail_closed["state"] == "disabled"
      assert rec_fail_closed["needs_credentials_rotate"] == true
      assert rec_fail_closed["webhook_secret"] == nil
      System.put_env("WALLY_MASTER_KEY", new_key)

      # (d) WALLY_BACKUP_PLUGIN_PACKAGES=0 omite plugin-packages/*.tgz mantendo plugins.json (e padrão inclui .tgz)
      System.delete_env("WALLY_BACKUP_PLUGIN_PACKAGES")
      {:ok, meta_default} = WallyWest.Backup.bundle()
      on_exit(fn -> File.rm_rf(meta_default["path"]) end)
      assert meta_default["plugin_packages_included"] == true

      {:ok, entries_default} =
        :erl_tar.extract(String.to_charlist(meta_default["path"]), [:compressed, :memory])

      files_default = Map.new(entries_default, fn {name, bin} -> {to_string(name), bin} end)
      assert Map.has_key?(files_default, "plugins.json")
      assert Map.has_key?(files_default, "plugin-packages/enc-hardening-demo-1.0.0.tgz")
      manifest_default = Jason.decode!(files_default["manifest.json"])
      assert manifest_default["plugin_packages_included"] == true

      System.put_env("WALLY_BACKUP_PLUGIN_PACKAGES", "0")
      {:ok, meta_no_pkgs} = WallyWest.Backup.bundle()
      on_exit(fn -> File.rm_rf(meta_no_pkgs["path"]) end)
      assert meta_no_pkgs["plugin_packages_included"] == false

      {:ok, entries_no_pkgs} =
        :erl_tar.extract(String.to_charlist(meta_no_pkgs["path"]), [:compressed, :memory])

      files_no_pkgs = Map.new(entries_no_pkgs, fn {name, bin} -> {to_string(name), bin} end)
      assert Map.has_key?(files_no_pkgs, "plugins.json")

      refute Enum.any?(
               Map.keys(files_no_pkgs),
               &String.starts_with?(&1, "plugin-packages/")
             )

      manifest_no_pkgs = Jason.decode!(files_no_pkgs["manifest.json"])
      assert manifest_no_pkgs["plugin_packages_included"] == false
      System.delete_env("WALLY_BACKUP_PLUGIN_PACKAGES")

      # (e) CLI ./bin/wally actions list e ./bin/wally plugin-package catalog contra Bandit real
      {ctrl_srv, ctrl_url} = start_plug_server!(Router)
      on_exit(fn -> stop_bandit(ctrl_srv) end)

      wally_bin = Path.expand("../bin/wally", __DIR__)
      cli_env = [{"WALLY_URL", ctrl_url}, {"WALLY_TOKEN", @admin_token}]

      {actions_out, actions_status} =
        System.cmd("bash", [wally_bin, "actions", "list"],
          env: cli_env,
          stderr_to_stdout: true
        )

      assert actions_status == 0, "CLI actions list falhou (#{actions_status}):\n#{actions_out}"
      actions_json = Jason.decode!(actions_out)
      assert is_list(actions_json["data"])

      {cat_out, cat_status} =
        System.cmd("bash", [wally_bin, "plugin-package", "catalog"],
          env: cli_env,
          stderr_to_stdout: true
        )

      assert cat_status == 0, "CLI plugin-package catalog falhou (#{cat_status}):\n#{cat_out}"
      cat_json = Jason.decode!(cat_out)

      assert Enum.map(cat_json["data"], & &1["id"]) == [
               "artifact-inspector",
               "dora-delivery",
               "finops-estimator"
             ]
    end
  end

  # ============================================================================
  # 7. UNIFICAÇÃO CI/CD-FIRST v0.8.0: runs:artifacts:read + OBO, pin_to_menu E CATÁLOGO BUNDLED
  # ============================================================================

  describe "Unificação CI/CD-First v0.8.0: runs:artifacts:read + OBO, pin_to_menu e Catálogo Nativo Bundled" do
    test "Teste 18: permissão runs:artifacts:read, X-Wally-Plugin-Id + ACL por pipeline, bloqueio de path traversal e OBO via wally_plg_" do
      System.put_env("WALLY_PLUGIN_ALLOW_LOOPBACK", "1")
      WallyWest.Queue.reset()
      on_exit(fn -> WallyWest.Queue.reset() end)

      art_dir = Path.join(System.tmp_dir!(), "wally-v080-art-" <> WallyWest.Ids.new())
      File.mkdir_p!(art_dir)
      Application.put_env(:wally_west, :artifact_dir, art_dir)
      on_exit(fn -> File.rm_rf(art_dir) end)

      {backend_srv, backend_url} = start_plug_server!(EchoBackendPlug)
      on_exit(fn -> stop_bandit(backend_srv) end)
      backend_port = URI.parse(backend_url).port

      {salus_srv, salus_url} = start_plug_server!(V080SalusSessionPlug)
      on_exit(fn -> stop_bandit(salus_srv) end)

      System.put_env("WALLY_SALUS_ISSUER_URL", "#{salus_url}/t/default")
      System.put_env("WALLY_SALUS_CLIENT_ID", "siam_wally")
      System.put_env("WALLY_SALUS_CLIENT_SECRET", "secret_ok")
      System.put_env("WALLY_SALUS_AUDIENCE", "wally-west-api")
      System.put_env("WALLY_SALUS_REQUIRED", "true")
      Salus.reset_cache()

      payments_cookie = "wally_salus_sid=phantom_v080_payments_00002"
      outsider_cookie = "wally_salus_sid=phantom_v080_outsider_00003"

      # 1) Manifesto wally-plugin.json com runs:artifacts:read é aceito
      {tgz, sha} =
        build_plugin_tgz!(
          id: "artifacts-reader-demo",
          version: "1.0.0",
          permissions: ["runs:read", "runs:artifacts:read"],
          backend_url: backend_url,
          extensions: [
            %{
              "point" => "run.panel",
              "id" => "job-artifacts",
              "title" => %{"pt-BR" => "Artefatos", "en" => "Artifacts"},
              "icon" => "shield"
            }
          ]
        )

      up_resp = upload_plugin(tgz, sha)
      assert up_resp.status == 201
      up_body = Jason.decode!(up_resp.resp_body)
      assert "runs:artifacts:read" in up_body["permissions_requested"]

      # 2) Cria pipeline pública + pipeline restrita (ACL team:payments) com artefatos reais
      {:ok, public_pipe} =
        WallyWest.create_pipeline(%{
          "name" => "pub-artifacts-pipe",
          "steps" => [%{"key" => "build", "name" => "Build", "approval" => true, "needs" => []}]
        })

      pub_trig =
        WallyWest.Queue.insert_trigger(public_pipe.id, %{
          kind: "manual",
          provider: nil,
          every_seconds: nil,
          repo: nil,
          revision: "main"
        })

      pub_job = WallyWest.Queue.enqueue(public_pipe, pub_trig, hd(public_pipe.steps))
      pub_art_dir = Path.join([art_dir, pub_trig.id, "build"])
      File.mkdir_p!(pub_art_dir)
      report_bytes = Jason.encode!(%{"sbom" => "cyclonedx", "vulns" => 0})
      report_sha = sha256_hex(report_bytes)
      File.write!(Path.join(pub_art_dir, "sbom-report.json"), report_bytes)

      restricted_pipe =
        admin_conn(
          :post,
          "/api/v1/pipelines",
          Jason.encode!(%{
            "name" => "payments-secret-artifacts",
            "acl" => %{
              "read" => ["team:payments"],
              "operate" => ["team:payments"]
            },
            "steps" => [
              %{"key" => "audit", "name" => "Audit", "approval" => true, "needs" => []}
            ]
          })
        )
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)
        |> decode_json!(201)

      {:ok, restricted_struct} = {:ok, WallyWest.get_pipeline(restricted_pipe["id"])}

      rest_trig =
        WallyWest.Queue.insert_trigger(restricted_struct.id, %{
          kind: "manual",
          provider: nil,
          every_seconds: nil,
          repo: nil,
          revision: "main"
        })

      rest_job =
        WallyWest.Queue.enqueue(restricted_struct, rest_trig, hd(restricted_struct.steps))

      rest_art_dir = Path.join([art_dir, rest_trig.id, "audit"])
      File.mkdir_p!(rest_art_dir)
      secret_art_bytes = ~s({"pci":"restricted"})
      secret_art_sha = sha256_hex(secret_art_bytes)
      File.write!(Path.join(rest_art_dir, "pci-evidence.json"), secret_art_bytes)

      # 3) Habilitado SEM runs:artifacts:read em granted -> 403 plugin_scope_denied via X-Wally-Plugin-Id
      en_without_art =
        enable_plugin("artifacts-reader-demo", %{
          "grant" => ["runs:read"],
          "pipeline_scope" => "all",
          "backend_ack" => %{
            "host" => "127.0.0.1",
            "port" => backend_port,
            "ips" => ["127.0.0.1"]
          }
        })
        |> decode_json!(200)

      api_key = en_without_art["credentials"]["api_key"]
      assert String.starts_with?(api_key, "wally_plg_")

      for denied_path <- [
            "/api/v1/jobs/#{pub_job.id}/artifacts",
            "/api/v1/jobs/#{pub_job.id}/artifacts/sbom-report.json"
          ] do
        denied =
          conn(:get, denied_path)
          |> put_req_header("cookie", payments_cookie)
          |> put_req_header("x-wally-plugin-id", "artifacts-reader-demo")
          |> Router.call(@opts)

        assert denied.status == 403
        assert Jason.decode!(denied.resp_body)["error"] == "plugin_scope_denied"
      end

      # 4) Re-enable concedendo runs:artifacts:read -> 200 com x-wally-sha256 e respeito à ACL por pipeline
      en_with_art =
        enable_plugin("artifacts-reader-demo", %{
          "grant" => ["runs:read", "runs:artifacts:read"],
          "pipeline_scope" => "all",
          "backend_ack" => %{
            "host" => "127.0.0.1",
            "port" => backend_port,
            "ips" => ["127.0.0.1"]
          }
        })
        |> decode_json!(200)

      assert "runs:artifacts:read" in en_with_art["permissions_granted"]

      list_ok =
        conn(:get, "/api/v1/jobs/#{pub_job.id}/artifacts")
        |> put_req_header("cookie", payments_cookie)
        |> put_req_header("x-wally-plugin-id", "artifacts-reader-demo")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert [%{"name" => "sbom-report.json", "sha256" => ^report_sha}] = list_ok["data"]

      dl_ok =
        conn(:get, "/api/v1/jobs/#{pub_job.id}/artifacts/sbom-report.json")
        |> put_req_header("cookie", payments_cookie)
        |> put_req_header("x-wally-plugin-id", "artifacts-reader-demo")
        |> Router.call(@opts)

      assert dl_ok.status == 200
      assert dl_ok.resp_body == report_bytes
      assert get_resp_header(dl_ok, "x-wally-sha256") == [report_sha]

      # Membro de team:payments acessa artefato da pipeline restrita (200), outsider recebe 404
      rest_ok =
        conn(:get, "/api/v1/jobs/#{rest_job.id}/artifacts/pci-evidence.json")
        |> put_req_header("cookie", payments_cookie)
        |> put_req_header("x-wally-plugin-id", "artifacts-reader-demo")
        |> Router.call(@opts)

      assert rest_ok.status == 200
      assert get_resp_header(rest_ok, "x-wally-sha256") == [secret_art_sha]

      for hidden_path <- [
            "/api/v1/jobs/#{rest_job.id}/artifacts",
            "/api/v1/jobs/#{rest_job.id}/artifacts/pci-evidence.json"
          ] do
        outsider_resp =
          conn(:get, hidden_path)
          |> put_req_header("cookie", outsider_cookie)
          |> put_req_header("x-wally-plugin-id", "artifacts-reader-demo")
          |> Router.call(@opts)

        assert outsider_resp.status == 404,
               "Esperava 404 para outsider em #{hidden_path}, obteve #{outsider_resp.status}"
      end

      # 5) Path traversal (.., /, \) em :filename bloqueado com 403 / 404
      for traversal_path <- [
            "/api/v1/jobs/#{pub_job.id}/artifacts/..",
            "/api/v1/jobs/#{pub_job.id}/artifacts/.",
            "/api/v1/jobs/#{pub_job.id}/artifacts/sub/sbom-report.json",
            "/api/v1/jobs/#{pub_job.id}/artifacts/evil\\sbom-report.json"
          ] do
        trav_resp =
          conn(:get, traversal_path)
          |> put_req_header("cookie", payments_cookie)
          |> put_req_header("x-wally-plugin-id", "artifacts-reader-demo")
          |> Router.call(@opts)

        assert trav_resp.status in [403, 404],
               "Traversal #{traversal_path} deveria ser bloqueado com 403/404, obteve #{trav_resp.status}"
      end

      # 6) Via Bearer wally_plg_...: sem OBO -> 403 obo_required; com OBO válido -> 200 (respeitando ACL)
      for no_obo_path <- [
            "/api/v1/jobs/#{pub_job.id}/artifacts",
            "/api/v1/jobs/#{pub_job.id}/artifacts/sbom-report.json"
          ] do
        no_obo =
          conn(:get, no_obo_path)
          |> put_req_header("authorization", "Bearer #{api_key}")
          |> Router.call(@opts)

        assert no_obo.status == 403
        assert Jason.decode!(no_obo.resp_body)["error"] == "obo_required"
      end

      payments_ctx = %{
        method: "salus_session",
        principal: %{
          "principal_id" => "0193cf80-0800-7000-8000-000000000002",
          "email" => "payments@corp.internal",
          "direct_roles" => ["wally:viewer", "team:payments"]
        }
      }

      outsider_ctx = %{
        method: "salus_session",
        principal: %{
          "principal_id" => "0193cf80-0800-7000-8000-000000000003",
          "email" => "outsider@corp.internal",
          "direct_roles" => ["wally:viewer", "team:catalog"]
        }
      }

      {:ok, rec} = PluginHost.get_record("artifacts-reader-demo")
      {:ok, payments_obo} = PluginSts.issue_token(payments_ctx, rec)
      assert "runs:artifacts:read" in payments_obo.perms

      :ok =
        PluginHost.record_delegation(
          payments_obo.jti,
          "artifacts-reader-demo",
          payments_ctx,
          payments_obo.perms,
          payments_obo.exp
        )

      obo_list =
        conn(:get, "/api/v1/jobs/#{pub_job.id}/artifacts")
        |> put_req_header("authorization", "Bearer #{api_key}")
        |> put_req_header("x-wally-on-behalf-of", payments_obo.token)
        |> Router.call(@opts)
        |> decode_json!(200)

      assert [%{"name" => "sbom-report.json", "sha256" => ^report_sha}] = obo_list["data"]

      obo_dl =
        conn(:get, "/api/v1/jobs/#{pub_job.id}/artifacts/sbom-report.json")
        |> put_req_header("authorization", "Bearer #{api_key}")
        |> put_req_header("x-wally-on-behalf-of", payments_obo.token)
        |> Router.call(@opts)

      assert obo_dl.status == 200
      assert obo_dl.resp_body == report_bytes
      assert get_resp_header(obo_dl, "x-wally-sha256") == [report_sha]

      {:ok, outsider_obo} = PluginSts.issue_token(outsider_ctx, rec)

      :ok =
        PluginHost.record_delegation(
          outsider_obo.jti,
          "artifacts-reader-demo",
          outsider_ctx,
          outsider_obo.perms,
          outsider_obo.exp
        )

      obo_hidden =
        conn(:get, "/api/v1/jobs/#{rest_job.id}/artifacts/pci-evidence.json")
        |> put_req_header("authorization", "Bearer #{api_key}")
        |> put_req_header("x-wally-on-behalf-of", outsider_obo.token)
        |> Router.call(@opts)

      assert obo_hidden.status == 404
    end

    test "Teste 19: proteção da sidebar (pin_to_menu: false por padrão) e atualização de pin_to_menu preservando api_key intacta" do
      System.put_env("WALLY_PLUGIN_ALLOW_LOOPBACK", "1")
      {backend_srv, backend_url} = start_plug_server!(EchoBackendPlug)
      on_exit(fn -> stop_bandit(backend_srv) end)
      backend_port = URI.parse(backend_url).port

      {tgz, sha} =
        build_plugin_tgz!(
          id: "sidebar-pin-guard",
          version: "1.0.0",
          permissions: ["pipelines:read"],
          backend_url: backend_url,
          extensions: [
            %{
              "point" => "page",
              "id" => "overview",
              "path" => "/overview",
              "menu" => true,
              "title" => %{"pt-BR" => "Visão Geral", "en" => "Overview"},
              "icon" => "chart"
            }
          ]
        )

      inst = upload_plugin(tgz, sha) |> decode_json!(201)
      assert inst["pin_to_menu"] == false

      # 1) Habilita sem enviar pin_to_menu -> pin_to_menu == false e menu == false no registry
      en1 =
        enable_plugin("sidebar-pin-guard", %{
          "grant" => ["pipelines:read"],
          "pipeline_scope" => "all",
          "backend_ack" => %{
            "host" => "127.0.0.1",
            "port" => backend_port,
            "ips" => ["127.0.0.1"]
          }
        })
        |> decode_json!(200)

      assert en1["state"] == "enabled"
      assert en1["pin_to_menu"] == false
      api_key = en1["credentials"]["api_key"]
      assert String.starts_with?(api_key, "wally_plg_")

      summary1 =
        admin_conn(:get, "/api/v1/plugin-packages/sidebar-pin-guard")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert summary1["pin_to_menu"] == false

      reg1 =
        admin_conn(:get, "/api/v1/plugin-registry")
        |> Router.call(@opts)
        |> decode_json!(200)

      [reg_entry1] = Enum.filter(reg1["plugins"], &(&1["id"] == "sidebar-pin-guard"))
      assert reg_entry1["pin_to_menu"] == false

      assert [%{"point" => "page", "id" => "overview", "menu" => false}] =
               reg_entry1["extensions"]

      # Confirma que a api_key emitida funciona
      auth_check1 =
        conn(:get, "/api/v1/pipelines")
        |> put_req_header("authorization", "Bearer #{api_key}")
        |> Router.call(@opts)

      assert auth_check1.status == 200

      # 2) Re-chama POST /api/v1/plugin-packages/:id/enable com pin_to_menu: true sobre o plugin já habilitado
      en2 =
        enable_plugin("sidebar-pin-guard", %{"pin_to_menu" => true})
        |> decode_json!(200)

      assert en2["state"] == "enabled"
      assert en2["pin_to_menu"] == true
      refute Map.has_key?(en2, "credentials")

      reg2 =
        admin_conn(:get, "/api/v1/plugin-registry")
        |> Router.call(@opts)
        |> decode_json!(200)

      [reg_entry2] = Enum.filter(reg2["plugins"], &(&1["id"] == "sidebar-pin-guard"))
      assert reg_entry2["pin_to_menu"] == true

      assert [%{"point" => "page", "id" => "overview", "menu" => true}] =
               reg_entry2["extensions"]

      # A api_key original permanece 100% intacta e funcional!
      auth_check2 =
        conn(:get, "/api/v1/pipelines")
        |> put_req_header("authorization", "Bearer #{api_key}")
        |> Router.call(@opts)

      assert auth_check2.status == 200
    end

    test "Teste 20: catálogo nativo bundled (priv/bundled-plugins/*.tgz), install :iam_admin 100% disabled e seed_bundled_plugins: true no Dia 0" do
      {salus_srv, salus_url} = start_plug_server!(V080SalusSessionPlug)
      on_exit(fn -> stop_bandit(salus_srv) end)

      System.put_env("WALLY_SALUS_ISSUER_URL", "#{salus_url}/t/default")
      System.put_env("WALLY_SALUS_CLIENT_ID", "siam_wally")
      System.put_env("WALLY_SALUS_CLIENT_SECRET", "secret_ok")
      System.put_env("WALLY_SALUS_AUDIENCE", "wally-west-api")
      System.put_env("WALLY_SALUS_REQUIRED", "true")
      Salus.reset_cache()

      operator_cookie = "wally_salus_sid=phantom_v080_operator_00004"

      # 1) GET /api/v1/plugin-packages/catalog lista os 3 pacotes reais com SHA-256 verificados
      cat_resp =
        admin_conn(:get, "/api/v1/plugin-packages/catalog")
        |> Router.call(@opts)
        |> decode_json!(200)

      catalog_items = cat_resp["data"]

      assert Enum.map(catalog_items, & &1["id"]) == [
               "artifact-inspector",
               "dora-delivery",
               "finops-estimator"
             ]

      bundled_dir = PluginHost.bundled_dir()

      for item <- catalog_items do
        assert item["installed"] == false
        assert item["state"] == "not_installed"
        assert is_map(item["title"])
        assert is_list(item["extensions"]) and item["extensions"] != []
        tgz_path = Path.join(bundled_dir, "#{item["id"]}-#{item["version"]}.tgz")
        assert File.regular?(tgz_path), "Arquivo bundled esperado em #{tgz_path}"
        assert item["pkg_sha256"] == sha256_hex(File.read!(tgz_path))
      end

      # 2) POST /api/v1/plugin-packages/catalog/artifact-inspector/install exige :iam_admin (403 para não-admin)
      non_admin_install =
        conn(:post, "/api/v1/plugin-packages/catalog/artifact-inspector/install", "{}")
        |> put_req_header("content-type", "application/json")
        |> put_req_header("cookie", operator_cookie)
        |> Router.call(@opts)

      assert non_admin_install.status == 403
      assert Jason.decode!(non_admin_install.resp_body)["error"] == "FORBIDDEN"

      # Admin instala o pacote real com state=disabled, bundled=true, pin_to_menu=false e registry vazio
      installed_resp =
        admin_conn(:post, "/api/v1/plugin-packages/catalog/artifact-inspector/install", "{}")
        |> put_req_header("content-type", "application/json")
        |> Router.call(@opts)
        |> decode_json!(201)

      installed_summary = installed_resp["data"]
      assert installed_summary["id"] == "artifact-inspector"
      assert installed_summary["state"] == "disabled"
      assert installed_summary["bundled"] == true
      assert installed_summary["pin_to_menu"] == false
      assert "runs:artifacts:read" in installed_summary["permissions_requested"]
      assert installed_summary["permissions_granted"] == []

      reg_after_install =
        admin_conn(:get, "/api/v1/plugin-registry")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert reg_after_install == %{"sdk" => "1", "plugins" => []}

      # 3) seed_bundled_plugins: true no reload/init com plugins.json ausente -> 3 plugins disabled, 0 ativos
      PluginHost.reset()
      refute File.exists?(PluginHost.plugins_json_path())

      Application.put_env(:wally_west, :seed_bundled_plugins, true)
      assert :ok = PluginHost.reload()
      assert File.regular?(PluginHost.plugins_json_path())

      seeded_list =
        admin_conn(:get, "/api/v1/plugin-packages")
        |> Router.call(@opts)
        |> decode_json!(200)

      seeded_items = seeded_list["data"]

      assert Enum.map(seeded_items, & &1["id"]) == [
               "artifact-inspector",
               "dora-delivery",
               "finops-estimator"
             ]

      for pkg <- seeded_items do
        assert pkg["state"] == "disabled"
        assert pkg["bundled"] == true
        assert pkg["pin_to_menu"] == false
        assert pkg["permissions_granted"] == []
      end

      reg_after_seed =
        admin_conn(:get, "/api/v1/plugin-registry")
        |> Router.call(@opts)
        |> decode_json!(200)

      assert reg_after_seed == %{"sdk" => "1", "plugins" => []}
    end
  end

  # ============================================================================
  # Helpers
  # ============================================================================

  defp admin_conn(method, path, body \\ nil) do
    conn(method, path, body)
    |> put_req_header("authorization", "Bearer #{@admin_token}")
  end

  defp upload_plugin(tgz, sha) do
    admin_conn(:post, "/api/v1/plugin-packages", tgz)
    |> put_req_header("content-type", "application/gzip")
    |> put_req_header("x-wally-package-sha256", sha)
    |> Router.call(@opts)
  end

  defp enable_plugin(id, payload) do
    admin_conn(:post, "/api/v1/plugin-packages/#{id}/enable", Jason.encode!(payload))
    |> put_req_header("content-type", "application/json")
    |> Router.call(@opts)
  end

  defp decode_json!(conn, expected_status) do
    assert conn.status == expected_status,
           "Esperava HTTP #{expected_status}, recebeu #{conn.status}: #{conn.resp_body}"

    Jason.decode!(conn.resp_body)
  end

  defp sha256_hex(bin), do: :crypto.hash(:sha256, bin) |> Base.encode16(case: :lower)

  defp build_plugin_tgz!(opts) do
    id = Keyword.fetch!(opts, :id)
    version = Keyword.fetch!(opts, :version)
    isolation = Keyword.get(opts, :isolation, "sandboxed")
    title_pt = Keyword.get(opts, :title_pt, "Plugin #{id}")
    permissions = Keyword.get(opts, :permissions, [])
    events = Keyword.get(opts, :events, [])
    backend_url = Keyword.get(opts, :backend_url)
    extra_files = Keyword.get(opts, :extra_files, %{})
    extra_assets = Keyword.get(opts, :extra_assets_in_manifest, [])

    default_extensions = [
      %{
        "point" => "page",
        "id" => "main",
        "title" => %{"pt-BR" => "Principal", "en" => "Main"},
        "icon" => "puzzle"
      }
    ]

    extensions = Keyword.get(opts, :extensions, default_extensions)

    entry_js =
      "WallyPluginSDK.definePlugin({id:'#{id}',extensions:{main:function(r){r.textContent='ok';}}});"

    files = Map.merge(%{"entry.js" => entry_js}, extra_files)

    assets =
      Enum.map(extra_assets, fn path ->
        %{"path" => path, "sha256" => sha256_hex(Map.fetch!(files, path))}
      end)

    manifest =
      %{
        "id" => id,
        "version" => version,
        "sdk" => "1",
        "title" => %{"pt-BR" => title_pt, "en" => "Plugin #{id}"},
        "permissions" => permissions,
        "frontend" => %{
          "entry" => "entry.js",
          "sha256" => sha256_hex(entry_js),
          "isolation" => isolation,
          "styles" => [],
          "assets" => assets
        },
        "events" => events,
        "extensions" => extensions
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

    manifest_json = Jason.encode!(manifest)
    tar_entries = [{"wally-plugin.json", manifest_json} | Map.to_list(files)]
    tar_bin = build_raw_tar_bytes!(Enum.map(tar_entries, fn {k, v} -> {k, v, :regular} end))
    tgz = :zlib.gzip(tar_bin)
    {tgz, sha256_hex(tgz)}
  end

  # Construtor mínimo de TAR POSIX ustar em memória (permite gerar traversal/symlinks para testes negativos)
  defp build_raw_tar_bytes!(entries) do
    blocks =
      Enum.map(entries, fn {name, content, type} ->
        {typeflag, size, linkname, payload} =
          case type do
            :regular ->
              {?0, byte_size(content), "", pad_tar_512(content)}

            :symlink ->
              {?2, 0, content, <<>>}
          end

        header = build_ustar_header(name, size, typeflag, linkname)
        header <> payload
      end)

    IO.iodata_to_binary([blocks, :binary.copy(<<0>>, 1024)])
  end

  defp build_ustar_header(name, size, typeflag, linkname) do
    name_f = pad_nul(name, 100)
    mode_f = pad_nul("0000644", 8)
    uid_f = pad_nul("0000000", 8)
    gid_f = pad_nul("0000000", 8)
    size_f = pad_nul(size |> Integer.to_string(8) |> String.pad_leading(11, "0"), 12)
    mtime_f = pad_nul("00000000000", 12)
    chksum_placeholder = "        "
    type_f = <<typeflag>>
    link_f = pad_nul(linkname, 100)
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

  defp extract_in_tmp(tgz) do
    dir = Path.join(System.tmp_dir!(), "wally-extract-test-" <> WallyWest.Ids.new())
    on_exit(fn -> File.rm_rf(dir) end)
    PluginPackageExtract.extract_and_validate(tgz, sha256_hex(tgz), dir)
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

  defp restore_app_env(key, :error), do: Application.delete_env(:wally_west, key)
  defp restore_app_env(key, {:ok, val}), do: Application.put_env(:wally_west, key, val)

  defp wait_until(fun, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_wait_until(fun, deadline)
  end

  defp do_wait_until(fun, deadline) do
    case fun.() do
      nil ->
        if System.monotonic_time(:millisecond) >= deadline do
          flunk("Timeout aguardando condição determinística no teste")
        else
          Process.sleep(50)
          do_wait_until(fun, deadline)
        end

      false ->
        if System.monotonic_time(:millisecond) >= deadline do
          flunk("Timeout aguardando condição determinística no teste")
        else
          Process.sleep(50)
          do_wait_until(fun, deadline)
        end

      val ->
        val
    end
  end
end
