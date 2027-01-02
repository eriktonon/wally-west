defmodule WallyWest.EventsG04StatusG02Test do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  @opts WallyWest.Router.init([])
  @mr_sha "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  @tag_sha "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  @push_sha "cccccccccccccccccccccccccccccccccccccccc"
  @secret "gl-g04-webhook-secret"
  @status_token "gl-status-token-value"
  @read_token "gl-read-token-value"

  setup do
    stop_jobs()
    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()
    WallyWest.Integrations.reset()
    WallyWest.CommitStatus.reset()

    saved = %{
      url: System.get_env("WALLY_GITLAB_URL"),
      token: System.get_env("WALLY_GITLAB_TOKEN"),
      status: System.get_env("WALLY_GITLAB_STATUS_TOKEN"),
      public: System.get_env("WALLY_PUBLIC_URL")
    }

    System.delete_env("WALLY_GITLAB_STATUS_TOKEN")
    System.delete_env("WALLY_PUBLIC_URL")
    Application.put_env(:wally_west, :allow_loopback_gitlab, false)

    {:ok, _} =
      WallyWest.Integrations.put_integration("gitlab", %{"webhook_secret" => @secret})

    on_exit(fn ->
      restore_env("WALLY_GITLAB_URL", saved.url)
      restore_env("WALLY_GITLAB_TOKEN", saved.token)
      restore_env("WALLY_GITLAB_STATUS_TOKEN", saved.status)
      restore_env("WALLY_PUBLIC_URL", saved.public)
      Application.put_env(:wally_west, :allow_loopback_gitlab, false)
      stop_jobs()
      WallyWest.CommitStatus.reset()
      WallyWest.Queue.reset()
      WallyWest.Integrations.reset()
    end)

    :ok
  end

  test "MR GitLab de prova gera run com WALLY_EVENT=merge_request e o SHA do MR" do
    pipeline = create_on_pipeline("g04-mr")

    resp = post_gitlab(pipeline.id, mr_payload("open"), "Merge Request Hook")
    assert resp.status == 201
    body = Jason.decode!(resp.resp_body)
    assert body["revision"] == @mr_sha
    assert body["env_keys"] == ["WALLY_EVENT"]

    trigger = WallyWest.Queue.get_trigger(body["id"])
    assert trigger.event == "merge_request"
    assert trigger.revision == @mr_sha
    assert trigger.env["WALLY_EVENT"] == "merge_request"
    assert trigger.branch == "feat/g04"

    wait_until(fn ->
      job = job_for(trigger.id)
      job && job.status in ["succeeded", "failed"]
    end)

    job = job_for(trigger.id)
    assert job.status == "succeeded"
    assert job.log =~ "WALLY_EVENT=merge_request"
  end

  test "tag v1.0.0 gera run com WALLY_EVENT=tag" do
    pipeline = create_on_pipeline("g04-tag")

    resp = post_gitlab(pipeline.id, tag_payload("v1.0.0", @tag_sha), "Tag Push Hook")
    assert resp.status == 201
    body = Jason.decode!(resp.resp_body)
    trigger = WallyWest.Queue.get_trigger(body["id"])
    assert trigger.event == "tag"
    assert trigger.revision == @tag_sha
    assert trigger.env["WALLY_EVENT"] == "tag"
    assert trigger.branch == "v1.0.0"
  end

  test "push em branch fora do filtro devolve 202" do
    pipeline = create_on_pipeline("g04-push-filter")

    resp =
      post_gitlab(
        pipeline.id,
        push_payload("refs/heads/develop", @push_sha),
        "Push Hook"
      )

    assert resp.status == 202
    assert Jason.decode!(resp.resp_body)["reason"] == "BRANCH_FILTER"
    assert WallyWest.Queue.list_triggers() |> Enum.reject(& &1.rule) == []
  end

  test "pipeline sem on ignora MR" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "legacy-push-only",
               "branches" => ["main"],
               "steps" => [echo_step()]
             })

    resp = post_gitlab(pipeline.id, mr_payload("open"), "Merge Request Hook")
    assert resp.status == 202
    assert Jason.decode!(resp.resp_body)["status"] == "ignored"
    assert WallyWest.Queue.list_triggers() |> Enum.reject(& &1.rule) == []
  end

  test "MR close e tag apagada devolvem 202 sem criar run" do
    pipeline = create_on_pipeline("g04-ignore")

    closed = post_gitlab(pipeline.id, mr_payload("close"), "Merge Request Hook")
    assert closed.status == 202
    assert Jason.decode!(closed.resp_body)["reason"] == "MR_CLOSED"

    deleted =
      post_gitlab(
        pipeline.id,
        tag_payload("v1.0.0", "0000000000000000000000000000000000000000"),
        "Tag Push Hook"
      )

    assert deleted.status == 202
    assert Jason.decode!(deleted.resp_body)["reason"] == "TAG_DELETED"
    assert WallyWest.Queue.list_triggers() |> Enum.reject(& &1.rule) == []
  end

  test "token do webhook continua fail-closed" do
    pipeline = create_on_pipeline("g04-auth")

    denied =
      conn(
        :post,
        "/api/v1/webhooks/gitlab?pipeline_id=#{pipeline.id}",
        Jason.encode!(mr_payload("open"))
      )
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-gitlab-token", "errado")
      |> put_req_header("x-gitlab-event", "Merge Request Hook")
      |> WallyWest.Router.call(@opts)

    assert denied.status == 401
  end

  test "mudanca de estado enfileira status; token ausente nao chama a API" do
    {:ok, server} = start_fake_gitlab()
    on_exit(fn -> stop_fake_gitlab(server) end)

    Application.put_env(:wally_west, :allow_loopback_gitlab, true)
    System.put_env("WALLY_GITLAB_URL", server.base)
    System.put_env("WALLY_GITLAB_TOKEN", @read_token)
    System.delete_env("WALLY_GITLAB_STATUS_TOKEN")

    {:ok, _} =
      WallyWest.Integrations.put_integration("gitlab", %{
        "base_url" => server.base,
        "token" => @read_token,
        "webhook_secret" => @secret
      })

    pipeline = create_on_pipeline("g02-no-token")
    resp = post_gitlab(pipeline.id, mr_payload("open"), "Merge Request Hook")
    assert resp.status == 201
    WallyWest.CommitStatus.drain()
    assert fake_posts(server) == []

    System.put_env("WALLY_GITLAB_STATUS_TOKEN", @status_token)
    WallyWest.CommitStatus.reset()
    trigger_id = Jason.decode!(resp.resp_body)["id"]
    WallyWest.CommitStatus.enqueue(trigger_id)
    WallyWest.CommitStatus.drain()

    posts = fake_posts(server)
    assert posts != []
    last = List.last(posts)
    assert last.token == @status_token
    refute last.token == @read_token
    assert last.sha == @mr_sha
    assert last.body["name"] == "wally-west/g02-no-token"
    assert last.body["state"] in ["pending", "running", "success"]
    assert last.body["target_url"] == "http://127.0.0.1:8390/#/jobs/" <> trigger_id
    refute last.body["target_url"] =~ "/#/pipelines/"
  end

  test "target_url usa WALLY_PUBLIC_URL e o trigger_id da run" do
    {:ok, server} = start_fake_gitlab([])
    on_exit(fn -> stop_fake_gitlab(server) end)

    Application.put_env(:wally_west, :allow_loopback_gitlab, true)
    System.put_env("WALLY_GITLAB_URL", server.base)
    System.put_env("WALLY_GITLAB_TOKEN", @read_token)
    System.put_env("WALLY_GITLAB_STATUS_TOKEN", @status_token)
    System.put_env("WALLY_PUBLIC_URL", "https://wally.example.test/")

    {:ok, _} =
      WallyWest.Integrations.put_integration("gitlab", %{
        "base_url" => server.base,
        "token" => @read_token,
        "webhook_secret" => @secret
      })

    pipeline = create_on_pipeline("g02-target-url")
    resp = post_gitlab(pipeline.id, mr_payload("open"), "Merge Request Hook")
    assert resp.status == 201
    trigger_id = Jason.decode!(resp.resp_body)["id"]
    WallyWest.CommitStatus.drain()

    posts = fake_posts(server)
    assert posts != []
    last = List.last(posts)
    assert last.body["target_url"] == "https://wally.example.test/#/jobs/" <> trigger_id
    refute last.body["target_url"] =~ pipeline.id

    index = File.read!("frontend/index.html")
    app = File.read!("frontend/app.js")
    assert index =~ "app.js?v=craft55"
    assert app =~ ~S"^\/(?:jobs|runs)(?:\/[^/]+)?$"
    assert app =~ "function jobsTriggerId()"
    assert app =~ "#/jobs"
  end

  test "project.id do payload evita lookup; falha de status nao falha o run" do
    {:ok, server} = start_fake_gitlab(fail_status: true)
    on_exit(fn -> stop_fake_gitlab(server) end)

    Application.put_env(:wally_west, :allow_loopback_gitlab, true)
    System.put_env("WALLY_GITLAB_URL", server.base)
    System.put_env("WALLY_GITLAB_TOKEN", @read_token)
    System.put_env("WALLY_GITLAB_STATUS_TOKEN", @status_token)

    {:ok, _} =
      WallyWest.Integrations.put_integration("gitlab", %{
        "base_url" => server.base,
        "token" => @read_token,
        "webhook_secret" => @secret
      })

    pipeline = create_on_pipeline("g02-fail-open")
    resp = post_gitlab(pipeline.id, mr_payload("open"), "Merge Request Hook")
    assert resp.status == 201
    trigger_id = Jason.decode!(resp.resp_body)["id"]

    wait_until(fn ->
      job = job_for(trigger_id)
      job && job.status == "succeeded"
    end)

    WallyWest.CommitStatus.drain()
    assert job_for(trigger_id).status == "succeeded"
    assert Enum.any?(fake_posts(server), &(&1.project == "42"))
    assert fake_gets(server) == []
  end

  test "OpenAPI, env example e o guia GitLab documentam eventos e status" do
    spec = WallyWest.openapi_spec()
    on = get_in(spec, ["components", "schemas", "PipelineOn"])
    assert on["properties"]["merge_request"]
    webhook = get_in(spec, ["paths", "/api/v1/webhooks/{provider}", "post", "summary"])
    assert webhook =~ "Merge Request"

    env_example = File.read!(".env.example")
    assert env_example =~ "WALLY_GITLAB_STATUS_TOKEN="
    assert env_example =~ "WALLY_PUBLIC_URL="

    guide = File.read!("docs/04-integracoes-e-cofre/02-conector-gitlab.md")
    assert guide =~ "WALLY_GITLAB_STATUS_TOKEN"
    assert guide =~ "merge_request"
    assert guide =~ "WALLY_EVENT"
  end

  defp create_on_pipeline(name) do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => name,
               "on" => %{
                 "push" => ["main"],
                 "merge_request" => ["*"],
                 "tag" => ["v*"]
               },
               "steps" => [echo_step()]
             })

    pipeline
  end

  defp echo_step do
    %{
      "key" => "echo",
      "name" => "Echo",
      "commands" => ["echo WALLY_EVENT=$WALLY_EVENT"],
      "needs" => []
    }
  end

  defp post_gitlab(pipeline_id, payload, event) do
    conn(:post, "/api/v1/webhooks/gitlab?pipeline_id=#{pipeline_id}", Jason.encode!(payload))
    |> put_req_header("content-type", "application/json")
    |> put_req_header("x-gitlab-token", @secret)
    |> put_req_header("x-gitlab-event", event)
    |> WallyWest.Router.call(@opts)
  end

  defp mr_payload(action) do
    %{
      "object_kind" => "merge_request",
      "project" => %{"id" => 42, "path_with_namespace" => "acme/app"},
      "object_attributes" => %{
        "action" => action,
        "source_branch" => "feat/g04",
        "target_branch" => "main",
        "last_commit" => %{"id" => @mr_sha}
      }
    }
  end

  defp tag_payload(tag, sha) do
    %{
      "object_kind" => "tag_push",
      "ref" => "refs/tags/" <> tag,
      "checkout_sha" => sha,
      "after" => sha,
      "project" => %{"id" => 42, "path_with_namespace" => "acme/app"}
    }
  end

  defp push_payload(ref, sha) do
    %{
      "object_kind" => "push",
      "ref" => ref,
      "checkout_sha" => sha,
      "after" => sha,
      "project" => %{"id" => 42, "path_with_namespace" => "acme/app"}
    }
  end

  defp job_for(trigger_id) do
    WallyWest.Queue.list_jobs()
    |> Enum.find(&(&1.trigger_id == trigger_id))
  end

  defp wait_until(fun, attempts \\ 80) do
    Enum.reduce_while(1..attempts, false, fn _, _ ->
      if fun.() do
        {:halt, true}
      else
        Process.sleep(25)
        {:cont, false}
      end
    end)
  end

  defp stop_jobs do
    Enum.reduce_while(1..80, :ok, fn _, :ok ->
      if DynamicSupervisor.count_children(WallyWest.JobSupervisor).active == 0 do
        {:halt, :ok}
      else
        Process.sleep(15)
        {:cont, :ok}
      end
    end)
  end

  defp restore_env(key, nil), do: System.delete_env(key)
  defp restore_env(key, value), do: System.put_env(key, value)

  defp start_fake_gitlab(opts \\ []) do
    {:ok, sock} = :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(sock)
    :ok = :gen_tcp.close(sock)

    table = :ets.new(:fake_gitlab_g02, [:named_table, :public, :duplicate_bag])
    fail? = Keyword.get(opts, :fail_status, false)
    parent = self()

    {:ok, pid} =
      Bandit.start_link(
        plug: {WallyWest.FakeGitlabStatusPlug, %{table: table, fail?: fail?, parent: parent}},
        port: port,
        ip: {127, 0, 0, 1},
        startup_log: false
      )

    {:ok, %{pid: pid, port: port, table: table, base: "http://127.0.0.1:#{port}"}}
  end

  defp stop_fake_gitlab(%{pid: pid, table: table}) do
    Process.exit(pid, :normal)

    try do
      :ets.delete(table)
    rescue
      ArgumentError -> :ok
    end
  end

  defp fake_posts(%{table: table}) do
    table
    |> :ets.tab2list()
    |> Enum.filter(fn {kind, _} -> kind == :post end)
    |> Enum.map(fn {:post, row} -> row end)
  end

  defp fake_gets(%{table: table}) do
    table
    |> :ets.tab2list()
    |> Enum.filter(fn {kind, _} -> kind == :get end)
  end
end

defmodule WallyWest.FakeGitlabStatusPlug do
  use Plug.Router

  plug(:match)

  plug(Plug.Parsers,
    parsers: [:json],
    pass: ["application/json"],
    json_decoder: Jason
  )

  plug(:dispatch)

  post "/api/v4/projects/:id/statuses/:sha" do
    opts = conn.private[:wally_fake] || %{}
    token = conn |> get_req_header("private-token") |> List.first()
    body = conn.body_params

    if table = opts[:table] do
      :ets.insert(table, {:post, %{project: id, sha: sha, token: token, body: body}})
    end

    status = if opts[:fail?], do: 500, else: 201

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(%{ok: status == 201}))
  end

  get "/api/v4/projects/:id" do
    opts = conn.private[:wally_fake] || %{}

    if table = opts[:table] do
      :ets.insert(table, {:get, id})
    end

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(200, Jason.encode!(%{"id" => 42, "path_with_namespace" => "acme/app"}))
  end

  match _ do
    send_resp(conn, 404, "missing")
  end

  def init(opts), do: opts

  def call(conn, opts) do
    conn = Plug.Conn.put_private(conn, :wally_fake, opts)
    super(conn, opts)
  end
end
