defmodule WallyWest.RbacHotfixWallyApiTest do
  # v0.8.0 hotfix RBAC: `wally:api` sozinho nao e mais quase-admin; roles == [] e fail-closed;
  # `scope` so vira papel via allowlist.
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias WallyWest.Auth.Salus
  alias WallyWest.Router

  @opts Router.init([])
  @password "SalusPqc!2026"
  @tenant "0193cf80-0000-7000-8000-000000000000"
  @step %{"key" => "noop", "name" => "Noop", "commands" => ["true"], "needs" => []}

  defmodule MockSalus do
    use Plug.Router
    plug(:match)
    plug(Plug.Parsers, parsers: [:json], pass: ["application/json"], json_decoder: Jason)
    plug(:dispatch)

    @users %{
      "admin@example.internal" => ["wally:admin"],
      "none@example.internal" => [],
      "api@example.internal" => ["wally:api"],
      "pw@example.internal" => ["wally:pipelines:write"],
      "op@example.internal" => ["wally:operator"]
    }

    # token -> {direct_roles | nil, scope | nil}
    @tokens %{
      "t.none.s.s" => {[], nil},
      "t.api.s.s" => {["wally:api"], nil},
      "t.pw.s.s" => {["wally:pipelines:write"], nil},
      "t.op.s.s" => {["wally:operator"], nil},
      "t.admin.s.s" => {["wally:admin"], nil},
      "t.scopeapi.s.s" => {nil, "wally:api"},
      "t.scopeadmin.s.s" => {nil, "bogus:admin wally:admin:all iam:root foo:vault:manage"},
      "t.scopeunknown.s.s" => {nil, "foo:bar"},
      "t.scopeexplicit.s.s" => {nil, "wally:pipelines:write"}
    }

    post "/t/default/authn/login" do
      user = Map.get(@users, conn.body_params["email"])

      if conn.body_params["password"] == "SalusPqc!2026" and not is_nil(user) do
        sid = "phantom_" <> Base.url_encode64(conn.body_params["email"], padding: false)

        conn
        |> put_resp_header("set-cookie", "sovereign_iam_sid=#{sid}; Path=/; HttpOnly")
        |> put_resp_content_type("application/json")
        |> send_resp(200, Jason.encode!(principal(conn.body_params["email"])))
      else
        send_resp(conn, 401, Jason.encode!(%{"error" => "UNAUTHORIZED"}))
      end
    end

    get "/t/default/authn/me" do
      sid =
        conn
        |> get_req_header("cookie")
        |> List.first()
        |> to_string()
        |> String.split(";")
        |> Enum.map(&String.trim/1)
        |> Enum.find_value(fn
          "sovereign_iam_sid=phantom_" <> enc -> enc
          _ -> nil
        end)

      with enc when is_binary(enc) <- sid,
           {:ok, email} <- Base.url_decode64(enc, padding: false),
           true <- Map.has_key?(@users, email) do
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(200, Jason.encode!(principal(email)))
      else
        _ -> send_resp(conn, 401, Jason.encode!(%{"error" => "UNAUTHORIZED"}))
      end
    end

    post "/t/default/oauth2/token" do
      resp = %{
        "access_token" => "introspect.service.token",
        "token_type" => "Bearer",
        "expires_in" => 600,
        "scope" => conn.body_params["scope"] || "iam:authz:check"
      }

      conn |> put_resp_content_type("application/json") |> send_resp(200, Jason.encode!(resp))
    end

    post "/t/default/oauth2/introspect" do
      resp =
        case Map.get(@tokens, conn.body_params["token"]) do
          nil ->
            %{"active" => false}

          {roles, scope} ->
            base = %{
              "active" => true,
              "sub" => "svc-" <> conn.body_params["token"],
              "tenant_id" => "0193cf80-0000-7000-8000-000000000000",
              "aud" => "wally-west-api"
            }

            base
            |> then(&if roles, do: Map.put(&1, "direct_roles", roles), else: &1)
            |> then(&if scope, do: Map.put(&1, "scope", scope), else: &1)
        end

      conn |> put_resp_content_type("application/json") |> send_resp(200, Jason.encode!(resp))
    end

    match _ do
      send_resp(conn, 404, "not found")
    end

    defp principal(email) do
      %{
        "principal_id" => "pid-" <> email,
        "tenant_id" => "0193cf80-0000-7000-8000-000000000000",
        "email" => email,
        "display_name" => email,
        "amr" => ["pwd"],
        "mfa_totp_enabled" => false,
        "direct_roles" => Map.fetch!(@users, email),
        "transport_pqc_suite" => "X25519MLKEM768"
      }
    end
  end

  @env_keys ~w(WALLY_ADMIN_TOKEN WALLY_SALUS_ISSUER_URL WALLY_SALUS_CLIENT_ID
    WALLY_SALUS_CLIENT_SECRET WALLY_SALUS_AUDIENCE WALLY_SALUS_REQUIRED)

  setup do
    saved = Map.new(@env_keys, &{&1, System.get_env(&1)})
    Enum.each(@env_keys, &System.delete_env/1)
    WallyWest.Queue.reset()
    Salus.reset_cache()

    {:ok, server} =
      Bandit.start_link(plug: MockSalus, ip: {127, 0, 0, 1}, port: 0, scheme: :http)

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    System.put_env("WALLY_SALUS_ISSUER_URL", "http://127.0.0.1:#{port}/t/default")
    System.put_env("WALLY_SALUS_CLIENT_ID", "siam_wally")
    System.put_env("WALLY_SALUS_CLIENT_SECRET", "secret_ok")
    System.put_env("WALLY_SALUS_AUDIENCE", "wally-west-api")
    System.put_env("WALLY_SALUS_REQUIRED", "true")
    Salus.reset_cache()

    on_exit(fn ->
      Process.exit(server, :normal)

      Enum.each(saved, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      WallyWest.Queue.reset()
      Salus.reset_cache()
    end)

    :ok
  end

  defp ctx(method, roles),
    do: %{method: method, principal: %{"principal_id" => "p", "direct_roles" => roles}}

  defp perms(ctx) do
    %{
      read: Router.can_read?(ctx),
      write: Router.can_write_pipelines?(ctx),
      vault: Router.can_manage_vault?(ctx),
      operate: Router.can_operate?(ctx)
    }
  end

  describe "matriz principal x permissao (salus_bearer, oidc_bearer, salus_session)" do
    @none %{read: false, write: false, vault: false, operate: false}
    @api_only %{read: true, write: false, vault: false, operate: false}
    @pw %{read: true, write: true, vault: false, operate: true}
    @op %{read: true, write: false, vault: false, operate: true}
    @admin %{read: true, write: true, vault: true, operate: true}

    for method <- ["salus_bearer", "oidc_bearer", "salus_session"] do
      test "#{method}: [] / [wally:api] / pipelines:write / operator / admin" do
        m = unquote(method)
        assert perms(ctx(m, [])) == @none
        assert perms(ctx(m, ["wally:api"])) == @api_only
        assert perms(ctx(m, ["wally:pipelines:write"])) == @pw
        assert perms(ctx(m, ["wally:operator"])) == @op
        assert perms(ctx(m, ["wally:admin"])) == @admin
        assert perms(ctx(m, ["wally:vault:manage"])).vault
        assert perms(ctx(m, ["iam:admin"])) == @admin
        refute perms(ctx(m, ["wally:api", "wally:viewer"])).write
        assert perms(ctx(m, ["wally:runs:trigger"])).operate
        assert perms(ctx(m, ["wally:runs:approve"])).operate
      end
    end
  end

  defp bearer_req(method, path, token, body \\ nil) do
    c = if body, do: conn(method, path, Jason.encode!(body)), else: conn(method, path)

    c
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer " <> token)
    |> Router.call(@opts)
  end

  defp session_cookie(email) do
    c =
      conn(
        :post,
        "/api/v1/auth/login",
        Jason.encode!(%{"email" => email, "password" => @password})
      )
      |> put_req_header("content-type", "application/json")
      |> Router.call(@opts)

    assert c.status == 200
    [set_cookie] = get_resp_header(c, "set-cookie")
    hd(String.split(set_cookie, ";"))
  end

  defp cookie_req(method, path, cookie, body \\ nil) do
    c = if body, do: conn(method, path, Jason.encode!(body)), else: conn(method, path)

    c
    |> put_req_header("content-type", "application/json")
    |> put_req_header("cookie", cookie)
    |> Router.call(@opts)
  end

  defp new_pipeline!(admin_token) do
    c =
      bearer_req(:post, "/api/v1/pipelines", admin_token, %{
        "name" => "hotfix-#{System.unique_integer([:positive])}",
        "steps" => [@step]
      })

    assert c.status == 201
    Jason.decode!(c.resp_body)
  end

  describe "rotas reais via bearer Salus" do
    test "roles == [] => 403 em tudo (fail-closed)" do
      pipe = new_pipeline!("t.admin.s.s")

      assert bearer_req(:get, "/api/v1/pipelines", "t.none.s.s").status == 403
      assert bearer_req(:post, "/api/v1/pipelines", "t.none.s.s", %{"name" => "x"}).status == 403

      assert bearer_req(:post, "/api/v1/pipelines/#{pipe["id"]}/triggers", "t.none.s.s", %{}).status ==
               403
    end

    test "wally:api sozinho: le, mas nao escreve pipeline, nao opera, nao gerencia vault/sistema" do
      pipe = new_pipeline!("t.admin.s.s")

      assert bearer_req(:get, "/api/v1/pipelines", "t.api.s.s").status == 200

      assert bearer_req(:post, "/api/v1/pipelines", "t.api.s.s", %{"name" => "x", "steps" => []}).status ==
               403

      assert bearer_req(:post, "/api/v1/pipelines/#{pipe["id"]}/triggers", "t.api.s.s", %{}).status ==
               403

      assert bearer_req(:put, "/api/v1/integrations/iam", "t.api.s.s", %{}).status == 403
      assert bearer_req(:put, "/api/v1/system/storage", "t.api.s.s", %{}).status == 403
    end

    test "papeis explicitos continuam funcionando" do
      pipe = new_pipeline!("t.admin.s.s")

      assert bearer_req(:get, "/api/v1/pipelines", "t.pw.s.s").status == 200

      c =
        bearer_req(:post, "/api/v1/pipelines", "t.pw.s.s", %{
          "name" => "pw-ok",
          "steps" => [@step]
        })

      assert c.status == 201

      assert bearer_req(:post, "/api/v1/pipelines/#{pipe["id"]}/triggers", "t.op.s.s", %{}).status !=
               403

      assert bearer_req(:post, "/api/v1/pipelines", "t.op.s.s", %{"name" => "x", "steps" => []}).status ==
               403

      assert bearer_req(:put, "/api/v1/system/storage", "t.admin.s.s", %{}).status != 403
    end

    test "scope sem roles: wally:api = so leitura; scope desconhecido/admin nao concede nada privilegiado" do
      assert bearer_req(:get, "/api/v1/pipelines", "t.scopeapi.s.s").status == 200

      assert bearer_req(:post, "/api/v1/pipelines", "t.scopeapi.s.s", %{
               "name" => "x",
               "steps" => []
             }).status ==
               403

      assert bearer_req(:put, "/api/v1/system/storage", "t.scopeapi.s.s", %{}).status == 403

      # scope desconhecido => sem papeis => fail-closed
      assert bearer_req(:get, "/api/v1/pipelines", "t.scopeunknown.s.s").status == 403

      # scopes admin-like DESCONHECIDOS (fora da allowlist) NUNCA viram papel
      assert bearer_req(:get, "/api/v1/pipelines", "t.scopeadmin.s.s").status == 403
      assert bearer_req(:put, "/api/v1/system/storage", "t.scopeadmin.s.s", %{}).status == 403
      assert bearer_req(:put, "/api/v1/integrations/iam", "t.scopeadmin.s.s", %{}).status == 403

      # scope explicito da allowlist continua valendo (default_scopes de clients de plugin)
      assert bearer_req(
               :post,
               "/api/v1/pipelines",
               "t.scopeexplicit.s.s",
               %{
                 "name" => "scope-pw",
                 "steps" => [@step]
               }
             ).status == 201
    end
  end

  describe "rotas reais via salus_session" do
    test "wally:api sozinho nao escreve/opera/vault; sem papeis => 403; admin ok" do
      none = session_cookie("none@example.internal")
      api = session_cookie("api@example.internal")
      admin = session_cookie("admin@example.internal")
      pipe = new_pipeline!("t.admin.s.s")

      assert cookie_req(:get, "/api/v1/pipelines", none).status == 403
      assert cookie_req(:get, "/api/v1/pipelines", api).status == 200

      assert cookie_req(:post, "/api/v1/pipelines", api, %{"name" => "x", "steps" => []}).status ==
               403

      assert cookie_req(:post, "/api/v1/pipelines/#{pipe["id"]}/triggers", api, %{}).status == 403
      assert cookie_req(:put, "/api/v1/system/storage", api, %{}).status == 403

      assert cookie_req(:get, "/api/v1/pipelines", admin).status == 200
      assert cookie_req(:put, "/api/v1/system/storage", admin, %{}).status != 403
    end
  end

  test "tenant constante referenciada (sanity do mock)" do
    assert is_binary(@tenant)
  end
end
