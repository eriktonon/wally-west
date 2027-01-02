defmodule WallyWest.JunitG13Test do
  use ExUnit.Case, async: false

  import Plug.Conn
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

    on_exit(fn ->
      Application.delete_env(:wally_west, :sandbox_fun)
      System.delete_env("WALLY_STEP_USER")
      stop_jobs()
      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
    end)

    :ok
  end

  test "XML com um caso falho: GET do run devolve nome e mensagem" do
    xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <testsuite name="demo" tests="1" failures="1">
      <testcase classname="Demo.Math" name="soma falha">
        <failure message="esperava 2">stack omitido</failure>
      </testcase>
    </testsuite>
    """

    command = "cat > junit.xml <<'EOF'\n#{xml}EOF\nexit 1"

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "g13-falha",
               "steps" => [
                 %{
                   "key" => "junit",
                   "name" => "JUnit",
                   "commands" => [command],
                   "needs" => [],
                   "timeout_seconds" => 15,
                   "reports" => %{"junit" => ["**/junit.xml"]}
                 }
               ]
             })

    assert hd(pipeline.steps).reports == %{junit: ["**/junit.xml"]}
    assert {:ok, trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait_until(fn ->
      job = active_job(trigger.id, "junit")
      job && job.status in ["succeeded", "failed"]
    end)

    job = active_job(trigger.id, "junit")
    assert job.status == "failed"
    assert is_map(job.tests)
    assert job.tests.failed == 1

    conn = conn(:get, "/api/v1/runs/#{trigger.id}") |> Router.call(@opts)
    assert conn.status == 200
    body = Jason.decode!(conn.resp_body)
    assert body["tests"]["total"] == 1
    assert body["tests"]["failed"] == 1
    assert body["tests"]["errors"] == 0
    assert body["tests"]["skipped"] == 0

    failed = hd(body["failed_cases"])
    assert failed["name"] =~ "soma falha"
    assert failed["message"] =~ "esperava 2"
  end

  test "step sem reports nao le XML" do
    xml = """
    <?xml version="1.0"?>
    <testsuite>
      <testcase classname="Hidden" name="nao deve aparecer">
        <failure message="segredo do xml"/>
      </testcase>
    </testsuite>
    """

    command = "cat > junit.xml <<'EOF'\n#{xml}EOF\n"

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "g13-sem-reports",
               "steps" => [
                 %{
                   "key" => "plain",
                   "name" => "Plain",
                   "commands" => [command],
                   "needs" => [],
                   "timeout_seconds" => 15
                 }
               ]
             })

    refute Map.has_key?(hd(pipeline.steps), :reports)
    assert {:ok, trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait_until(fn ->
      job = active_job(trigger.id, "plain")
      job && job.status == "succeeded"
    end)

    job = active_job(trigger.id, "plain")
    assert job.tests in [nil, %{}]
    refute job.log =~ "[relatorio]"

    conn = conn(:get, "/api/v1/runs/#{trigger.id}") |> Router.call(@opts)
    body = Jason.decode!(conn.resp_body)
    assert body["tests"]["total"] == 0
    assert body["failed_cases"] == []
  end

  test "glob com .. e recusado no contrato" do
    assert {:error, :invalid_reports} =
             WallyWest.Contract.parse_pipeline(%{
               "name" => "g13-dotdot",
               "steps" => [
                 %{
                   "key" => "bad",
                   "name" => "Bad",
                   "commands" => ["true"],
                   "needs" => [],
                   "reports" => %{"junit" => ["../junit.xml"]}
                 }
               ]
             })

    conn =
      conn(
        :post,
        "/api/v1/pipelines",
        Jason.encode!(%{
          "name" => "g13-dotdot-http",
          "steps" => [
            %{
              "key" => "bad",
              "name" => "Bad",
              "commands" => ["true"],
              "needs" => [],
              "reports" => %{"junit" => ["../junit.xml"]}
            }
          ]
        })
      )
      |> put_req_header("content-type", "application/json")
      |> Router.call(@opts)

    assert conn.status == 422
    assert Jason.decode!(conn.resp_body)["error"] == "INVALID_REPORTS"
  end

  test "XML ilegivel marca relatorio invalid e nao muda status do step" do
    command = "printf 'isto nao e xml' > junit.xml"

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "g13-invalid",
               "steps" => [
                 %{
                   "key" => "badxml",
                   "name" => "BadXml",
                   "commands" => [command],
                   "needs" => [],
                   "timeout_seconds" => 15,
                   "reports" => %{"junit" => ["junit.xml"]}
                 }
               ]
             })

    assert {:ok, trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait_until(fn ->
      job = active_job(trigger.id, "badxml")
      job && job.status in ["succeeded", "failed"]
    end)

    job = active_job(trigger.id, "badxml")
    assert job.status == "succeeded"
    assert job.tests.status == "invalid"

    run = WallyWest.get_run(trigger.id)
    assert run.status == "succeeded"
    assert run.tests.status == "invalid"
  end

  test "OpenAPI, guia e console publicam o resumo JUnit" do
    spec = WallyWest.openapi_spec()
    assert Map.has_key?(spec["paths"], "/api/v1/runs/{id}")

    reports = get_in(spec, ["components", "schemas", "PipelineStep", "properties", "reports"])
    assert reports["required"] == ["junit"]
    assert reports["properties"]["junit"]["maxItems"] == 16

    guide = File.read!("docs/03-guia-de-steps-e-dag/01-criando-pipeline-e-step-shell.md")
    assert guide =~ "reports.junit"

    index = File.read!("frontend/index.html")
    app = File.read!("frontend/app.js")
    assert index =~ "app.js?v=craft55"
    assert app =~ "function runTestsHtml"
    assert app =~ "id=\"run-tests\""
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
