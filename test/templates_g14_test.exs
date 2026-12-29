defmodule WallyWest.TemplatesG14Test do
  use ExUnit.Case, async: false

  import Plug.Test

  alias WallyWest.Router

  @opts Router.init([])

  setup do
    Application.delete_env(:wally_west, :sandbox_fun)
    System.delete_env("WALLY_STEP_USER")
    System.delete_env("WALLY_ADMIN_TOKEN")
    stop_jobs()
    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()
    WallyWest.Templates.reset()
    WallyWest.Audit.reset()

    on_exit(fn ->
      Application.delete_env(:wally_west, :sandbox_fun)
      System.delete_env("WALLY_STEP_USER")
      stop_jobs()
      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
      WallyWest.Templates.reset()
      WallyWest.Audit.reset()
    end)

    :ok
  end

  test "step sem uses continua exigindo comando e dispara como antes" do
    assert {:error, :empty_commands} =
             WallyWest.Contract.parse_pipeline(%{
               "name" => "g14-plain-vazio",
               "steps" => [
                 %{"key" => "plain", "name" => "Plain", "commands" => [], "needs" => []}
               ]
             })

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "g14-plain",
               "steps" => [
                 %{
                   "key" => "plain",
                   "name" => "Plain",
                   "commands" => ["echo g14-plain-ok"],
                   "needs" => [],
                   "timeout_seconds" => 15
                 }
               ]
             })

    refute Map.has_key?(hd(pipeline.steps), :uses)
    assert {:ok, trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait_until(fn ->
      job = active_job(trigger.id, "plain")
      job && job.status == "succeeded"
    end)

    job = active_job(trigger.id, "plain")
    assert job.log =~ "g14-plain-ok"
  end

  test "pipeline com node-ci@1 roda a versao 1 depois de publicar a versao 2" do
    publish_node_ci(1, "${{ with.script }}")

    conn =
      conn(:post, "/api/v1/pipelines", %{
        "name" => "g14-pin-v1",
        "steps" => [
          %{
            "key" => "test",
            "name" => "Testes",
            "uses" => "node-ci@1",
            "with" => %{"script" => "echo NODE_CI_V1"},
            "needs" => []
          }
        ]
      })
      |> Router.call(@opts)

    assert conn.status == 201
    pipeline = Jason.decode!(conn.resp_body)
    assert hd(pipeline["steps"])["uses"] == "node-ci@1"

    publish_node_ci(2, "echo NODE_CI_V2")

    trigger_conn =
      conn(:post, "/api/v1/pipelines/#{pipeline["id"]}/triggers", %{"kind" => "manual"})
      |> Router.call(@opts)

    assert trigger_conn.status == 201
    trigger = Jason.decode!(trigger_conn.resp_body)

    wait_until(fn ->
      job = active_job(trigger["id"], "test")
      job && job.status in ["succeeded", "failed"]
    end)

    job = active_job(trigger["id"], "test")
    assert job.status == "succeeded"
    assert job.log =~ "NODE_CI_V1"
    refute job.log =~ "NODE_CI_V2"
  end

  test "republicar versao 1 responde 409 e GET lista versoes" do
    publish_node_ci(1, "echo NODE_CI_V1")

    conn =
      conn(:post, "/api/v1/templates", %{
        "name" => "node-ci",
        "version" => 1,
        "steps" => [
          %{
            "key" => "run",
            "name" => "Run",
            "commands" => ["echo again"],
            "needs" => []
          }
        ]
      })
      |> Router.call(@opts)

    assert conn.status == 409
    assert Jason.decode!(conn.resp_body)["error"] == "TEMPLATE_VERSION_EXISTS"

    list = conn(:get, "/api/v1/templates") |> Router.call(@opts)
    assert list.status == 200
    data = Jason.decode!(list.resp_body)["data"]
    item = Enum.find(data, &(&1["name"] == "node-ci"))
    assert item["versions"] == [1]

    show = conn(:get, "/api/v1/templates/node-ci/1") |> Router.call(@opts)
    assert show.status == 200
    body = Jason.decode!(show.resp_body)
    assert body["name"] == "node-ci"
    assert body["version"] == 1
    assert hd(body["steps"])["commands"] == ["echo NODE_CI_V1"]
  end

  test "uses desconhecido responde 422 no save da pipeline" do
    conn =
      conn(:post, "/api/v1/pipelines", %{
        "name" => "g14-missing",
        "steps" => [
          %{
            "key" => "test",
            "name" => "Testes",
            "uses" => "node-ci@1",
            "needs" => []
          }
        ]
      })
      |> Router.call(@opts)

    assert conn.status == 422
    assert Jason.decode!(conn.resp_body)["error"] == "UNKNOWN_TEMPLATE"
  end

  test "placeholder ausente recusa o save sem criar pipeline" do
    conn =
      conn(:post, "/api/v1/templates", %{
        "name" => "node-ci",
        "version" => 1,
        "steps" => [
          %{
            "key" => "run",
            "name" => "Run",
            "commands" => ["${{ with.script }}"],
            "needs" => []
          }
        ]
      })
      |> Router.call(@opts)

    assert conn.status == 201

    save =
      conn(:post, "/api/v1/pipelines", %{
        "name" => "g14-missing-with",
        "steps" => [
          %{
            "key" => "test",
            "name" => "Testes",
            "uses" => "node-ci@1",
            "needs" => []
          }
        ]
      })
      |> Router.call(@opts)

    assert save.status == 422
    assert Jason.decode!(save.resp_body)["error"] == "MISSING_TEMPLATE_INPUT"
    assert WallyWest.list_pipelines() == []
  end

  test "publicar template gera evento de auditoria sem segredo" do
    secret = "g14-secret-never-log-aa11"

    conn =
      conn(:post, "/api/v1/templates", %{
        "name" => "node-ci",
        "version" => 1,
        "steps" => [
          %{
            "key" => "run",
            "name" => "Run",
            "commands" => ["echo ok"],
            "needs" => []
          }
        ]
      })
      |> Router.call(@opts)

    assert conn.status == 201

    audit = conn(:get, "/api/v1/audit?resource=template") |> Router.call(@opts)
    assert audit.status == 200
    events = Jason.decode!(audit.resp_body)["data"]
    event = Enum.find(events, &(&1["action"] == "template.publish"))
    assert event["resource"] == "template"
    assert event["resource_id"] == "node-ci@1"
    refute inspect(event) =~ secret
    refute File.read!(WallyWest.Audit.path()) =~ secret
  end

  test "OpenAPI, guia e Studio publicam uses e o cache craft38" do
    spec = WallyWest.openapi_spec()
    assert Map.has_key?(spec["paths"], "/api/v1/templates")
    assert Map.has_key?(spec["paths"], "/api/v1/templates/{name}/{version}")
    assert get_in(spec, ["components", "schemas", "PipelineStep", "properties", "uses"])

    guide = File.read!("docs/03-guia-de-steps-e-dag/08-templates-de-step-uses.md")
    assert guide =~ "nome@versao"
    assert guide =~ "${{ with.script }}"

    index = File.read!("frontend/index.html")
    app = File.read!("frontend/app.js")
    assert index =~ "app.js?v=craft53"
    assert app =~ "uses: ${esc(step.uses)}"
  end

  defp publish_node_ci(version, command) do
    conn =
      conn(:post, "/api/v1/templates", %{
        "name" => "node-ci",
        "version" => version,
        "steps" => [
          %{
            "key" => "run",
            "name" => "Run",
            "commands" => [command],
            "needs" => []
          }
        ]
      })
      |> Router.call(@opts)

    assert conn.status == 201
    Jason.decode!(conn.resp_body)
  end

  defp active_job(trigger_id, step_key) do
    WallyWest.list_jobs()
    |> Enum.filter(&(&1.trigger_id == trigger_id and &1.step_key == step_key))
    |> Enum.reject(&Map.get(&1, :superseded, false))
    |> List.first()
  end

  defp stop_jobs do
    WallyWest.JobSupervisor
    |> DynamicSupervisor.which_children()
    |> Enum.each(fn {_, pid, _, _} ->
      if is_pid(pid), do: DynamicSupervisor.terminate_child(WallyWest.JobSupervisor, pid)
    end)
  end

  defp wait_until(fun, attempts \\ 120) do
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
end
