defmodule WallyWest.AclG20Test do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias WallyWest.Auth.Salus
  alias WallyWest.Router

  @opts Router.init([])
  @password "SalusPqc!2026"

  defmodule MockSalusPlug do
    use Plug.Router
    plug(:match)
    plug(Plug.Parsers, parsers: [:json], pass: ["application/json"], json_decoder: Jason)
    plug(:dispatch)

    @sessions :g20_mock_salus_sessions
    @users :g20_mock_salus_users
    @tenant "0193cf80-0000-7000-8000-000000000000"

    def reset do
      ensure(@sessions)
      ensure(@users)
      :ets.delete_all_objects(@sessions)
      :ets.delete_all_objects(@users)

      [
        %{
          "principal_id" => "0193cf80-0020-7000-8000-000000000020",
          "email" => "admin@example.internal",
          "display_name" => "Admin Wally",
          "direct_roles" => ["wally:admin"]
        },
        %{
          "principal_id" => "0193cf80-0021-7000-8000-000000000021",
          "email" => "alice@example.internal",
          "display_name" => "Operadora A",
          "direct_roles" => [
            "wally:viewer",
            "wally:pipeline:a:read",
            "wally:pipeline:a:operate"
          ]
        },
        %{
          "principal_id" => "0193cf80-0022-7000-8000-000000000022",
          "email" => "bob@example.internal",
          "display_name" => "Leitor B",
          "direct_roles" => ["wally:viewer", "wally:pipeline:b:read"]
        },
        %{
          "principal_id" => "0193cf80-0023-7000-8000-000000000023",
          "email" => "viewer@example.internal",
          "display_name" => "Leitor global",
          "direct_roles" => ["wally:viewer"]
        },
        %{
          "principal_id" => "0193cf80-0024-7000-8000-000000000024",
          "email" => "iam@example.internal",
          "display_name" => "IAM admin",
          "direct_roles" => ["iam:admin"]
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
    Application.delete_env(:wally_west, :sandbox_fun)
    Application.put_env(:wally_west, :sandbox_fun, fn _job -> {0, "ok"} end)
    System.delete_env("WALLY_ADMIN_TOKEN")
    clear_salus_env()
    stop_jobs()
    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()
    WallyWest.Integrations.reset()
    WallyWest.Audit.reset()
    Salus.reset_cache()

    on_exit(fn ->
      Application.delete_env(:wally_west, :sandbox_fun)
      System.delete_env("WALLY_ADMIN_TOKEN")
      clear_salus_env()
      stop_jobs()
      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
      WallyWest.Integrations.reset()
      WallyWest.Audit.reset()
      Salus.reset_cache()
    end)

    :ok
  end

  test "pipeline sem acl aparece para quem ja via e mantem o hash" do
    plain = pipeline_attrs("plain")
    assert {:ok, parsed} = WallyWest.Contract.parse_pipeline(plain)
    assert parsed.acl == nil

    hashed = Map.drop(parsed, [:acl])

    assert WallyWest.Contract.definition_hash(parsed) ==
             WallyWest.Contract.definition_hash(hashed)

    created = create_pipeline_local(plain)
    listed = json_get("/api/v1/pipelines")
    ids = Enum.map(listed["data"], & &1["id"])
    assert created["id"] in ids

    shown = json_get("/api/v1/pipelines/#{created["id"]}")
    assert shown["id"] == created["id"]
    refute Map.has_key?(shown, "acl") and is_map(shown["acl"])
  end

  test "acl invalida responde 422 INVALID_ACL" do
    too_many = Enum.map(1..17, &"wally:pipeline:x#{&1}:read")

    bad =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "acl-ruim",
        "steps" => [step()],
        "acl" => %{"read" => too_many}
      })
      |> Router.call(@opts)

    assert bad.status == 422
    assert Jason.decode!(bad.resp_body)["error"] == "INVALID_ACL"
  end

  test "usuario so com papel da pipeline A nao ve nem dispara a B; admin ve A e B" do
    start_salus!()
    admin = login_cookie("admin@example.internal")
    alice = login_cookie("alice@example.internal")
    bob = login_cookie("bob@example.internal")
    viewer = login_cookie("viewer@example.internal")
    iam = login_cookie("iam@example.internal")

    plain = create_pipeline(admin, pipeline_attrs("plain-global"))
    pipe_a = create_pipeline(admin, pipeline_with_acl("pipe-a", "a"))
    pipe_b = create_pipeline(admin, pipeline_with_acl("pipe-b", "b"))

    viewer_ids = list_ids(viewer)
    assert plain["id"] in viewer_ids
    refute pipe_a["id"] in viewer_ids
    refute pipe_b["id"] in viewer_ids

    alice_ids = list_ids(alice)
    assert plain["id"] in alice_ids
    assert pipe_a["id"] in alice_ids
    refute pipe_b["id"] in alice_ids

    hidden = authed_get("/api/v1/pipelines/#{pipe_b["id"]}", alice)
    assert hidden.status == 404
    assert Jason.decode!(hidden.resp_body)["error"] == "NOT_FOUND"

    denied_trigger =
      json_conn(:post, "/api/v1/pipelines/#{pipe_b["id"]}/triggers", %{
        "kind" => "manual",
        "revision" => "main"
      })
      |> put_req_header("cookie", alice)
      |> Router.call(@opts)

    assert denied_trigger.status == 404

    allowed =
      json_conn(:post, "/api/v1/pipelines/#{pipe_a["id"]}/triggers", %{
        "kind" => "manual",
        "revision" => "main"
      })
      |> put_req_header("cookie", alice)
      |> Router.call(@opts)

    assert allowed.status == 201

    bob_ids = list_ids(bob)
    assert pipe_b["id"] in bob_ids
    refute pipe_a["id"] in bob_ids

    bob_trigger =
      json_conn(:post, "/api/v1/pipelines/#{pipe_b["id"]}/triggers", %{
        "kind" => "manual",
        "revision" => "main"
      })
      |> put_req_header("cookie", bob)
      |> Router.call(@opts)

    assert bob_trigger.status == 403
    assert Jason.decode!(bob_trigger.resp_body)["error"] == "FORBIDDEN"

    admin_ids = list_ids(admin)
    assert pipe_a["id"] in admin_ids
    assert pipe_b["id"] in admin_ids
    assert plain["id"] in admin_ids

    iam_ids = list_ids(iam)
    assert pipe_a["id"] in iam_ids
    assert pipe_b["id"] in iam_ids
  end

  test "webhook assinado da pipeline B ainda cria run" do
    start_salus!()
    admin = login_cookie("admin@example.internal")
    pipe_b = create_pipeline(admin, pipeline_with_acl("pipe-b-hook", "b"))

    {:ok, _} =
      WallyWest.Integrations.put_integration("gitlab", %{
        "base_url" => "http://192.168.10.20",
        "token" => "glpat-g20-test-token",
        "webhook_secret" => "gl-g20-webhook-secret"
      })

    payload = %{
      "project" => %{"path_with_namespace" => "acme/gl"},
      "checkout_sha" => "abcdef1",
      "ref" => "refs/heads/main"
    }

    hooked =
      conn(
        :post,
        "/api/v1/webhooks/gitlab?pipeline_id=#{pipe_b["id"]}",
        Jason.encode!(payload)
      )
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-gitlab-token", "gl-g20-webhook-secret")
      |> put_req_header("x-gitlab-event", "Push Hook")
      |> Router.call(@opts)

    assert hooked.status == 201
    body = Jason.decode!(hooked.resp_body)
    assert body["pipeline_id"] == pipe_b["id"]
    assert WallyWest.Queue.list_triggers() |> Enum.any?(&(&1.pipeline_id == pipe_b["id"]))
  end

  test "token admin local continua vendo pipeline com acl" do
    created = create_pipeline_local(pipeline_with_acl("token-acl", "a"))
    System.put_env("WALLY_ADMIN_TOKEN", "g20-admin-token-lab")

    listed =
      conn(:get, "/api/v1/pipelines")
      |> put_req_header("authorization", "Bearer g20-admin-token-lab")
      |> Router.call(@opts)

    assert listed.status == 200
    ids = Enum.map(Jason.decode!(listed.resp_body)["data"], & &1["id"])
    assert created["id"] in ids

    shown =
      conn(:get, "/api/v1/pipelines/#{created["id"]}")
      |> put_req_header("authorization", "Bearer g20-admin-token-lab")
      |> Router.call(@opts)

    assert shown.status == 200
  end

  test "mudar acl gera evento de auditoria e PUT omitido preserva acl" do
    created = create_pipeline_local(pipeline_attrs("audit-acl"))
    WallyWest.Audit.reset()

    updated =
      json_conn(:put, "/api/v1/pipelines/#{created["id"]}", pipeline_with_acl("audit-acl", "a"))
      |> Router.call(@opts)

    assert updated.status == 200
    body = Jason.decode!(updated.resp_body)
    assert body["acl"]["read"] == ["wally:pipeline:a:read"]

    {:ok, events} = WallyWest.list_audit(%{"resource_id" => created["id"], "limit" => "50"})
    assert Enum.any?(events, &(&1["action"] == "pipeline.update"))
    assert Enum.any?(events, fn event -> event["before_hash"] != event["after_hash"] end)

    preserved =
      json_conn(:put, "/api/v1/pipelines/#{created["id"]}", pipeline_attrs("audit-acl"))
      |> Router.call(@opts)

    assert preserved.status == 200
    assert Jason.decode!(preserved.resp_body)["acl"]["operate"] == ["wally:pipeline:a:operate"]
  end

  test "OpenAPI e guia curto publicam acl" do
    spec = WallyWest.openapi_spec()
    assert get_in(spec, ["components", "schemas", "PipelineAcl"])
    encoded = Jason.encode!(spec)
    assert encoded =~ "acl.read"
    assert encoded =~ "404"

    guide = File.read!("docs/03-guia-de-steps-e-dag/12-acl-por-pipeline.md")
    assert guide =~ "acl.read"
    assert guide =~ "404"
    assert guide =~ "Webhook"

    api = File.read!("docs/05-referencia-api-e-seguranca/contrato-http-api-v1-e-telemetria.md")
    assert api =~ "acl.read"

    assert api =~ "Webhook assinado não exige papel" or
             (api =~ "/api/v1/webhooks/:provider" and api =~ "Segredo SCM")
  end

  defp pipeline_attrs(name) do
    %{"name" => name, "steps" => [step()]}
  end

  defp pipeline_with_acl(name, key) do
    %{
      "name" => name,
      "steps" => [step()],
      "acl" => %{
        "read" => ["wally:pipeline:#{key}:read"],
        "operate" => ["wally:pipeline:#{key}:operate"]
      }
    }
  end

  defp step do
    %{"key" => "noop", "name" => "Noop", "commands" => ["true"], "needs" => []}
  end

  defp create_pipeline_local(attrs) do
    created = json_conn(:post, "/api/v1/pipelines", attrs) |> Router.call(@opts)
    assert created.status == 201
    Jason.decode!(created.resp_body)
  end

  defp create_pipeline(cookie, attrs) do
    created =
      json_conn(:post, "/api/v1/pipelines", attrs)
      |> put_req_header("cookie", cookie)
      |> Router.call(@opts)

    assert created.status == 201
    Jason.decode!(created.resp_body)
  end

  defp json_get(path) do
    conn = conn(:get, path) |> Router.call(@opts)
    assert conn.status == 200
    Jason.decode!(conn.resp_body)
  end

  defp authed_get(path, cookie) do
    conn(:get, path)
    |> put_req_header("cookie", cookie)
    |> Router.call(@opts)
  end

  defp list_ids(cookie) do
    listed = authed_get("/api/v1/pipelines", cookie)
    assert listed.status == 200
    Enum.map(Jason.decode!(listed.resp_body)["data"], & &1["id"])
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
