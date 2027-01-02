defmodule WallyWest.AuditG19Test do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias WallyWest.Auth.Salus
  alias WallyWest.Router

  @opts Router.init([])
  @password "SalusPqc!2026"
  @secret_value "g19-secret-value-never-log-9f3a"

  defmodule MockSalusPlug do
    use Plug.Router
    plug(:match)
    plug(Plug.Parsers, parsers: [:json], pass: ["application/json"], json_decoder: Jason)
    plug(:dispatch)

    @sessions :g19_mock_salus_sessions
    @users :g19_mock_salus_users
    @tenant "0193cf80-0000-7000-8000-000000000000"

    def reset do
      ensure(@sessions)
      ensure(@users)
      :ets.delete_all_objects(@sessions)
      :ets.delete_all_objects(@users)

      [
        %{
          "principal_id" => "0193cf80-0019-7000-8000-000000000019",
          "email" => "author@example.internal",
          "display_name" => "Autor da pipeline",
          "direct_roles" => [
            "wally:operator",
            "wally:pipelines:write",
            "wally:vault:manage"
          ]
        },
        %{
          "principal_id" => "0193cf80-0020-7000-8000-000000000020",
          "email" => "viewer@example.internal",
          "display_name" => "Leitor",
          "direct_roles" => ["wally:viewer"]
        },
        %{
          "principal_id" => "0193cf80-0021-7000-8000-000000000021",
          "email" => "guest@example.internal",
          "display_name" => "Sem papel Wally",
          "direct_roles" => ["reports:read"]
        }
      ]
      |> Enum.each(fn user ->
        user =
          user
          |> Map.put("tenant_id", @tenant)
          |> Map.put("status", "active")
          |> Map.put("mfa_totp_enabled", false)

        :ets.insert(@users, {user["principal_id"], user})
      end)

      :ok
    end

    post "/t/default/authn/login" do
      ensure(@sessions)
      ensure(@users)
      email = conn.body_params["email"]
      password = conn.body_params["password"]
      user = find_user(email)

      if password == "SalusPqc!2026" and is_map(user) do
        raw_sid = "phantom_" <> Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
        :ets.insert(@sessions, {raw_sid, user["principal_id"]})

        conn
        |> put_resp_header(
          "set-cookie",
          "sovereign_iam_sid=#{raw_sid}; Path=/; HttpOnly; SameSite=Strict; Max-Age=28800"
        )
        |> put_resp_content_type("application/json")
        |> send_resp(200, Jason.encode!(principal(user)))
      else
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(401, Jason.encode!(%{"error" => "UNAUTHORIZED"}))
      end
    end

    get "/t/default/authn/me" do
      ensure(@sessions)
      ensure(@users)

      with sid when is_binary(sid) <- sid_from(conn),
           [{^sid, pid}] <- :ets.lookup(@sessions, sid),
           [{^pid, user}] <- :ets.lookup(@users, pid) do
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(200, Jason.encode!(principal(user)))
      else
        _ ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(401, Jason.encode!(%{"error" => "UNAUTHORIZED"}))
      end
    end

    match _ do
      send_resp(conn, 404, "not found")
    end

    defp principal(user) do
      %{
        "principal_id" => user["principal_id"],
        "tenant_id" => user["tenant_id"],
        "email" => user["email"],
        "display_name" => user["display_name"],
        "amr" => ["pwd"],
        "mfa_totp_enabled" => false,
        "direct_roles" => user["direct_roles"],
        "transport_pqc_suite" => "X25519MLKEM768"
      }
    end

    defp find_user(email) do
      @users
      |> :ets.tab2list()
      |> Enum.find_value(fn {_id, user} -> if user["email"] == email, do: user end)
    end

    defp sid_from(conn) do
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

    defp ensure(table) do
      case :ets.whereis(table) do
        :undefined ->
          try do
            :ets.new(table, [:named_table, :public, :set])
          rescue
            ArgumentError -> table
          end

        tid ->
          tid
      end
    end
  end

  setup do
    System.delete_env("WALLY_ADMIN_TOKEN")
    clear_salus_env()
    WallyWest.Queue.reset()
    WallyWest.Integrations.reset()
    WallyWest.Audit.reset()
    Salus.reset_cache()
    prev_allow_loopback = Application.get_env(:wally_west, :allow_loopback_notifications)

    on_exit(fn ->
      clear_salus_env()
      WallyWest.Queue.reset()
      WallyWest.Integrations.reset()
      WallyWest.Audit.reset()
      Salus.reset_cache()

      if is_nil(prev_allow_loopback) do
        Application.delete_env(:wally_west, :allow_loopback_notifications)
      else
        Application.put_env(:wally_west, :allow_loopback_notifications, prev_allow_loopback)
      end
    end)

    :ok
  end

  test "editar um step grava ator da sessao e definition_hash antigo e novo" do
    start_salus!()
    cookie = login_cookie("author@example.internal")

    created =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "g19-edit",
        "steps" => [echo_step("build", "echo um")]
      })
      |> put_req_header("cookie", cookie)
      |> Router.call(@opts)

    assert created.status == 201
    pipeline = Jason.decode!(created.resp_body)
    old_hash = pipeline["definition_hash"]

    updated =
      json_conn(:put, "/api/v1/pipelines/#{pipeline["id"]}", %{
        "name" => "g19-edit",
        "steps" => [echo_step("build", "echo dois")]
      })
      |> put_req_header("cookie", cookie)
      |> Router.call(@opts)

    assert updated.status == 200
    new_hash = Jason.decode!(updated.resp_body)["definition_hash"]
    refute new_hash == old_hash

    listed =
      conn(:get, "/api/v1/audit?resource=pipeline&resource_id=#{pipeline["id"]}")
      |> put_req_header("cookie", cookie)
      |> Router.call(@opts)

    assert listed.status == 200
    events = Jason.decode!(listed.resp_body)["data"]
    edit = Enum.find(events, &(&1["action"] == "pipeline.update"))
    assert edit["actor"]["id"] == "0193cf80-0019-7000-8000-000000000019"
    assert edit["actor"]["email"] == "author@example.internal"
    assert edit["before_hash"] == old_hash
    assert edit["after_hash"] == new_hash
    assert edit["resource"] == "pipeline"
    assert is_binary(edit["at"])
  end

  test "gravar segredo gera evento sem o valor no arquivo nem na resposta" do
    start_salus!()
    cookie = login_cookie("author@example.internal")

    saved =
      json_conn(:post, "/api/v1/secrets", %{
        "name" => "G19_TOKEN",
        "value" => @secret_value,
        "type" => "env"
      })
      |> put_req_header("cookie", cookie)
      |> Router.call(@opts)

    assert saved.status == 200
    refute saved.resp_body =~ @secret_value

    listed =
      conn(:get, "/api/v1/audit?resource=secret&resource_id=G19_TOKEN")
      |> put_req_header("cookie", cookie)
      |> Router.call(@opts)

    assert listed.status == 200
    refute listed.resp_body =~ @secret_value
    event = hd(Jason.decode!(listed.resp_body)["data"])
    assert event["action"] == "secret.put"
    assert event["resource"] == "secret"
    assert event["resource_id"] == "G19_TOKEN"
    assert is_binary(event["after_hash"])

    log = File.read!(WallyWest.Audit.path())
    refute log =~ @secret_value
    refute log =~ "g19-secret-value"
  end

  test "GET sem filtro devolve os mais recentes primeiro" do
    {:ok, first} =
      WallyWest.create_pipeline(%{
        "name" => "g19-primeiro",
        "steps" => [echo_step("a", "echo a")]
      })

    {:ok, second} =
      WallyWest.create_pipeline(%{
        "name" => "g19-segundo",
        "steps" => [echo_step("b", "echo b")]
      })

    listed = conn(:get, "/api/v1/audit") |> Router.call(@opts)
    assert listed.status == 200
    events = Jason.decode!(listed.resp_body)["data"]
    assert length(events) >= 2
    assert hd(events)["resource_id"] == second.id
    assert Enum.at(events, 1)["resource_id"] == first.id
    assert hd(events)["actor"] == "system"
  end

  test "GET audit exige o mesmo papel de leitura de pipelines e recusa quem nao tem papel" do
    start_salus!()
    viewer = login_cookie("viewer@example.internal")
    guest = login_cookie("guest@example.internal")

    ok =
      conn(:get, "/api/v1/audit")
      |> put_req_header("cookie", viewer)
      |> Router.call(@opts)

    assert ok.status == 200

    denied =
      conn(:get, "/api/v1/audit")
      |> put_req_header("cookie", guest)
      |> Router.call(@opts)

    assert denied.status == 403
    assert Jason.decode!(denied.resp_body)["error"] == "FORBIDDEN"
  end

  test "arquivo e append-only, bind, exclusao, integracao e notificacao entram na trilha, OpenAPI e console" do
    {:ok, pipeline} =
      WallyWest.create_pipeline(%{
        "name" => "g19-bind",
        "steps" => [echo_step("echo", "echo oi")]
      })

    path = WallyWest.Audit.path()
    first_snapshot = File.read!(path)
    first_size = byte_size(first_snapshot)

    assert {:ok, _} =
             WallyWest.bind_pipeline(pipeline.id, %{
               "origin" => "studio",
               "provider" => "gitlab",
               "repo" => "acme/g19-audit"
             })

    {:ok, _} = WallyWest.put_integration("gitlab", %{"token" => "glpat-g19-token-not-for-log"})
    Application.put_env(:wally_west, :allow_loopback_notifications, true)

    {:ok, _} =
      WallyWest.put_notifications(%{
        "url" => "https://example.com/hooks/g19",
        "kind" => "webhook",
        "enabled" => true
      })

    {:ok, _} = WallyWest.delete_secret("G19_MISSING")
    {:ok, _} = WallyWest.delete_pipeline(pipeline.id)

    after_log = File.read!(path)
    assert String.starts_with?(after_log, first_snapshot)
    assert byte_size(after_log) > first_size
    refute after_log =~ "glpat-g19-token-not-for-log"

    {:ok, events} = WallyWest.list_audit(%{"limit" => "200"})
    actions = Enum.map(events, & &1["action"])
    assert "pipeline.bind" in actions
    assert "pipeline.delete" in actions
    assert "integration.put" in actions
    assert "notification.put" in actions

    limited = conn(:get, "/api/v1/audit?limit=1") |> Router.call(@opts)
    assert length(Jason.decode!(limited.resp_body)["data"]) == 1

    capped = conn(:get, "/api/v1/audit?limit=999") |> Router.call(@opts)
    assert length(Jason.decode!(capped.resp_body)["data"]) <= 200

    spec = WallyWest.openapi_spec()
    assert Map.has_key?(spec["paths"], "/api/v1/audit")
    assert get_in(spec, ["components", "schemas", "AuditEvent"])

    guide = File.read!("docs/05-referencia-api-e-seguranca/contrato-http-api-v1-e-telemetria.md")
    assert guide =~ "GET /api/v1/audit"

    index = File.read!("frontend/index.html")
    app = File.read!("frontend/app.js")
    assert index =~ "app.js?v=craft54"
    assert app =~ "function auditView"
    assert app =~ "#/audit"
    refute app =~ "data-action=\"audit-edit\""
  end

  defp start_salus! do
    MockSalusPlug.reset()

    {:ok, server} =
      Bandit.start_link(plug: MockSalusPlug, ip: {127, 0, 0, 1}, port: 0, scheme: :http)

    on_exit(fn -> Process.exit(server, :normal) end)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    issuer = "http://127.0.0.1:#{port}/t/default"

    System.put_env("WALLY_SALUS_ISSUER_URL", issuer)
    System.put_env("WALLY_SALUS_CLIENT_ID", "siam_wally")
    System.put_env("WALLY_SALUS_CLIENT_SECRET", "secret_ok")
    System.put_env("WALLY_SALUS_AUDIENCE", "wally-west-api")
    System.put_env("WALLY_SALUS_REQUIRED", "true")
    Salus.reset_cache()
    issuer
  end

  defp login_cookie(email) do
    conn =
      json_conn(:post, "/api/v1/auth/login", %{"email" => email, "password" => @password})
      |> Router.call(@opts)

    assert conn.status == 200
    [set_cookie] = get_resp_header(conn, "set-cookie")
    [pair | _] = String.split(set_cookie, ";")
    pair
  end

  defp echo_step(key, command) do
    %{"key" => key, "name" => key, "commands" => [command], "needs" => []}
  end

  defp json_conn(method, path, body) do
    conn(method, path, Jason.encode!(body))
    |> put_req_header("content-type", "application/json")
  end

  defp clear_salus_env do
    Enum.each(
      [
        "WALLY_SALUS_ISSUER_URL",
        "WALLY_SALUS_CLIENT_ID",
        "WALLY_SALUS_CLIENT_SECRET",
        "WALLY_SALUS_AUDIENCE",
        "WALLY_SALUS_REQUIRED"
      ],
      &System.delete_env/1
    )
  end
end
