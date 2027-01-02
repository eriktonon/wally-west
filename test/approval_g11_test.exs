defmodule WallyWest.ApprovalG11Test do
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

    @sessions :g11_mock_salus_sessions
    @users :g11_mock_salus_users
    @tenant "0193cf80-0000-7000-8000-000000000000"

    def reset do
      ensure(@sessions)
      ensure(@users)
      :ets.delete_all_objects(@sessions)
      :ets.delete_all_objects(@users)

      [
        %{
          "principal_id" => "0193cf80-0011-7000-8000-000000000011",
          "email" => "author@example.internal",
          "display_name" => "Autor do disparo",
          "direct_roles" => ["wally:operator", "wally:release", "wally:pipelines:write"]
        },
        %{
          "principal_id" => "0193cf80-0012-7000-8000-000000000012",
          "email" => "reviewer@example.internal",
          "display_name" => "Revisor release",
          "direct_roles" => ["wally:operator", "wally:release"]
        },
        %{
          "principal_id" => "0193cf80-0013-7000-8000-000000000013",
          "email" => "operator@example.internal",
          "display_name" => "Operador sem release",
          "direct_roles" => ["wally:operator"]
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
    Application.delete_env(:wally_west, :now_fun)
    System.delete_env("WALLY_ADMIN_TOKEN")
    clear_salus_env()
    stop_jobs()
    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()
    WallyWest.Integrations.reset()
    Salus.reset_cache()

    on_exit(fn ->
      Application.delete_env(:wally_west, :sandbox_fun)
      Application.delete_env(:wally_west, :now_fun)
      clear_salus_env()
      stop_jobs()
      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
      WallyWest.Integrations.reset()
      Salus.reset_cache()
    end)

    :ok
  end

  test "approval true continua aprovavel por quem ja podia operar runs" do
    created = create_pipeline("gate-bool", [gate_step("gate", true)])
    trigger = trigger_manual(created["id"])
    job = wait_job(trigger["id"], "gate", "waiting_approval")

    approved =
      json_conn(:post, "/api/v1/jobs/#{job.id}/approve", %{"actor" => "plantao", "note" => "ok"})
      |> Router.call(@opts)

    assert approved.status == 200
    body = Jason.decode!(approved.resp_body)
    assert body["status"] == "succeeded"
    assert body["approved_by"] == "plantao"
  end

  test "objeto approval implica gate e GET devolve a politica" do
    created =
      create_pipeline("gate-obj", [
        gate_step("gate", %{
          "roles" => ["wally:release"],
          "forbid_trigger_author" => true,
          "timeout_minutes" => 120
        })
      ])

    assert created["steps"] |> hd() |> Map.get("approval") == %{
             "forbid_trigger_author" => true,
             "roles" => ["wally:release"],
             "timeout_minutes" => 120
           }

    trigger = trigger_manual(created["id"])
    job = wait_job(trigger["id"], "gate", "waiting_approval")
    assert is_binary(datetime_iso(job.approval_expires_at))
  end

  test "timeout_minutes fora de 1..10080 responde 422 INVALID_APPROVAL" do
    bad =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "prazo-ruim",
        "steps" => [gate_step("gate", %{"timeout_minutes" => 0})]
      })
      |> Router.call(@opts)

    assert bad.status == 422
    assert Jason.decode!(bad.resp_body)["error"] == "INVALID_APPROVAL"
  end

  test "forbid_trigger_author recusa o autor da sessao e outro papel aprova" do
    start_salus!()
    author = login_cookie("author@example.internal")
    reviewer = login_cookie("reviewer@example.internal")

    created =
      create_pipeline(
        "gate-autor",
        [
          gate_step("gate", %{
            "roles" => ["wally:release"],
            "forbid_trigger_author" => true
          })
        ],
        author
      )

    trigger = trigger_manual(created["id"], author)
    job = wait_job(trigger["id"], "gate", "waiting_approval")

    denied =
      json_conn(:post, "/api/v1/jobs/#{job.id}/approve", %{
        "actor" => "outra.pessoa",
        "note" => "tentativa"
      })
      |> put_req_header("cookie", author)
      |> Router.call(@opts)

    assert denied.status == 403
    assert Jason.decode!(denied.resp_body)["error"] == "FORBIDDEN"
    assert WallyWest.Queue.get_job(job.id).status == "waiting_approval"

    reject_denied =
      json_conn(:post, "/api/v1/jobs/#{job.id}/reject", %{"actor" => "author"})
      |> put_req_header("cookie", author)
      |> Router.call(@opts)

    assert reject_denied.status == 403

    approved =
      json_conn(:post, "/api/v1/jobs/#{job.id}/approve", %{"note" => "revisado"})
      |> put_req_header("cookie", reviewer)
      |> Router.call(@opts)

    assert approved.status == 200
    assert Jason.decode!(approved.resp_body)["status"] == "succeeded"
  end

  test "papel fora da lista recebe 403" do
    start_salus!()
    author = login_cookie("author@example.internal")
    outsider = login_cookie("operator@example.internal")

    created =
      create_pipeline(
        "gate-papel",
        [gate_step("gate", %{"roles" => ["wally:release"]})],
        author
      )

    trigger = trigger_manual(created["id"], author)
    job = wait_job(trigger["id"], "gate", "waiting_approval")

    denied =
      json_conn(:post, "/api/v1/jobs/#{job.id}/approve", %{})
      |> put_req_header("cookie", outsider)
      |> Router.call(@opts)

    assert denied.status == 403
    assert Jason.decode!(denied.resp_body)["error"] == "FORBIDDEN"
    assert WallyWest.Queue.get_job(job.id).status == "waiting_approval"
  end

  test "timeout_minutes 1 expira para GATE_EXPIRED e dispara if failure" do
    {:ok, clock} = Agent.start_link(fn -> ~U[2026-12-22 15:00:00Z] end)
    Application.put_env(:wally_west, :now_fun, fn -> Agent.get(clock, & &1) end)

    created =
      create_pipeline("gate-prazo", [
        gate_step("gate", %{"timeout_minutes" => 1}),
        %{
          "key" => "rollback",
          "name" => "Rollback",
          "needs" => ["gate"],
          "if" => "failure",
          "commands" => ["echo rolled-back"]
        }
      ])

    trigger = trigger_manual(created["id"])
    job = wait_job(trigger["id"], "gate", "waiting_approval")
    assert %DateTime{} = job.approval_expires_at

    WallyWest.Queue.flush()
    WallyWest.Queue.wipe_memory()
    assert :ok = WallyWest.Queue.reload()
    reloaded = WallyWest.Queue.get_job(job.id)
    assert reloaded.status == "waiting_approval"
    assert DateTime.compare(reloaded.approval_expires_at, job.approval_expires_at) == :eq

    Agent.update(clock, fn _ -> ~U[2026-12-22 15:01:01Z] end)
    assert :ok = WallyWest.Dispatcher.expire_gates(WallyWest.Clock.utc_now())

    expired = WallyWest.Queue.get_job(job.id)
    assert expired.status == "failed"
    assert expired.error == "GATE_EXPIRED"
    refute expired.status == "waiting_approval"

    wait_until(fn ->
      case job_for(trigger["id"], "rollback") do
        %{status: "succeeded"} -> true
        _ -> false
      end
    end)
  end

  test "OpenAPI, guia e cache do frontend documentam o objeto approval" do
    spec = WallyWest.openapi_spec()
    approval = get_in(spec, ["components", "schemas", "PipelineStep", "properties", "approval"])
    assert approval["oneOf"]
    encoded = Jason.encode!(approval)
    assert encoded =~ "timeout_minutes"
    assert encoded =~ "forbid_trigger_author"

    guide = File.read!("docs/03-guia-de-steps-e-dag/04-gate-aprovacao-manual.md")
    assert guide =~ "forbid_trigger_author"
    assert guide =~ "GATE_EXPIRED"
    assert guide =~ "timeout_minutes"

    index = File.read!("frontend/index.html")
    app = File.read!("frontend/app.js")
    assert index =~ "app.js?v=craft55"
    assert app =~ "approval_expires_at"
    assert app =~ "function isGateApproval"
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

  defp create_pipeline(name, steps, cookie \\ nil) do
    conn = json_conn(:post, "/api/v1/pipelines", %{"name" => name, "steps" => steps})
    conn = if cookie, do: put_req_header(conn, "cookie", cookie), else: conn
    created = Router.call(conn, @opts)
    assert created.status == 201
    Jason.decode!(created.resp_body)
  end

  defp trigger_manual(pipeline_id, cookie \\ nil) do
    conn =
      json_conn(:post, "/api/v1/pipelines/#{pipeline_id}/triggers", %{
        "kind" => "manual",
        "revision" => "main"
      })

    conn = if cookie, do: put_req_header(conn, "cookie", cookie), else: conn
    triggered = Router.call(conn, @opts)
    assert triggered.status == 201
    Jason.decode!(triggered.resp_body)
  end

  defp gate_step(key, approval) do
    %{"key" => key, "name" => "Gate", "approval" => approval, "needs" => []}
  end

  defp wait_job(trigger_id, step_key, status) do
    wait_until(fn ->
      case job_for(trigger_id, step_key) do
        %{status: ^status} -> true
        _ -> false
      end
    end)

    job_for(trigger_id, step_key)
  end

  defp job_for(trigger_id, step_key) do
    WallyWest.Queue.list_jobs()
    |> Enum.find(fn job ->
      job.trigger_id == trigger_id and job.step_key == step_key and
        not Map.get(job, :superseded, false)
    end)
  end

  defp datetime_iso(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp datetime_iso(value) when is_binary(value), do: value
  defp datetime_iso(_), do: nil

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

  defp wait_until(fun, attempts \\ 80) do
    cond do
      fun.() ->
        :ok

      attempts <= 0 ->
        flunk("condição não aconteceu")

      true ->
        Process.sleep(50)
        wait_until(fun, attempts - 1)
    end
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
