defmodule WallyWest.ParametersG10Test do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  @opts WallyWest.Router.init([])

  @sample_parameters [
    %{
      "name" => "TARGET",
      "type" => "choice",
      "choices" => ["homolog", "prod"],
      "default" => "homolog"
    },
    %{"name" => "DRY_RUN", "type" => "boolean", "default" => false},
    %{"name" => "NOTE", "type" => "string", "default" => ""}
  ]

  setup do
    Application.delete_env(:wally_west, :sandbox_fun)
    System.delete_env("WALLY_ADMIN_TOKEN")
    stop_jobs()
    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()
    WallyWest.Integrations.reset()

    on_exit(fn ->
      Application.delete_env(:wally_west, :sandbox_fun)
      stop_jobs()
      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
      WallyWest.Integrations.reset()
    end)

    :ok
  end

  test "pipeline sem parameters dispara como hoje e o GET devolve lista vazia" do
    created =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "sem-params",
        "steps" => [echo_step("plain")]
      })
      |> WallyWest.Router.call(@opts)

    assert created.status == 201
    body = Jason.decode!(created.resp_body)
    assert body["parameters"] == []

    listed =
      json_conn(:get, "/api/v1/pipelines", nil)
      |> WallyWest.Router.call(@opts)

    assert listed.status == 200
    item = Enum.find(Jason.decode!(listed.resp_body)["data"], &(&1["id"] == body["id"]))
    assert item["parameters"] == []

    triggered =
      json_conn(:post, "/api/v1/pipelines/#{body["id"]}/triggers", %{
        "kind" => "manual",
        "revision" => "main",
        "env" => %{"BUILD_PROFILE" => "staging"}
      })
      |> WallyWest.Router.call(@opts)

    assert triggered.status == 201
    trigger = Jason.decode!(triggered.resp_body)
    stored = WallyWest.Queue.get_trigger(trigger["id"])
    assert stored.env["BUILD_PROFILE"] == "staging"
    refute Map.has_key?(stored.env, "TARGET")
  end

  test "GET da pipeline devolve os parameters declarados" do
    created =
      json_conn(:post, "/api/v1/pipelines", pipeline_with_parameters("com-params"))
      |> WallyWest.Router.call(@opts)

    assert created.status == 201
    body = Jason.decode!(created.resp_body)
    assert length(body["parameters"]) == 3
    target = Enum.find(body["parameters"], &(&1["name"] == "TARGET"))
    assert target["type"] == "choice"
    assert target["choices"] == ["homolog", "prod"]
    assert target["default"] == "homolog"
    assert target["required"] == false

    dry = Enum.find(body["parameters"], &(&1["name"] == "DRY_RUN"))
    assert dry["type"] == "boolean"
    assert dry["default"] == false

    shown =
      json_conn(:get, "/api/v1/pipelines/#{body["id"]}", nil)
      |> WallyWest.Router.call(@opts)

    assert shown.status == 200
    fetched = Jason.decode!(shown.resp_body)
    assert fetched["parameters"] == body["parameters"]
  end

  test "default e aplicado quando o campo nao vem no disparo" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(pipeline_with_parameters("defaults"))

    assert {:ok, trigger} =
             WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    stored = WallyWest.Queue.get_trigger(trigger.id)
    assert stored.env["TARGET"] == "homolog"
    assert stored.env["DRY_RUN"] == "false"
    assert stored.env["NOTE"] == ""
  end

  test "choice fora da lista responde 422 e nao cria run" do
    created =
      json_conn(:post, "/api/v1/pipelines", pipeline_with_parameters("choice-422"))
      |> WallyWest.Router.call(@opts)

    assert created.status == 201
    id = Jason.decode!(created.resp_body)["id"]
    before = WallyWest.Queue.list_triggers() |> Enum.reject(& &1.rule)

    refused =
      json_conn(:post, "/api/v1/pipelines/#{id}/triggers", %{
        "kind" => "manual",
        "parameters" => %{"TARGET" => "staging"}
      })
      |> WallyWest.Router.call(@opts)

    assert refused.status == 422
    assert Jason.decode!(refused.resp_body)["error"] == "INVALID_PARAMETER_VALUE"
    after_runs = WallyWest.Queue.list_triggers() |> Enum.reject(& &1.rule)
    assert length(after_runs) == length(before)
  end

  test "boolean aceita so JSON true/false e o valor entra no env do run" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "bool-env",
               "parameters" => @sample_parameters,
               "steps" => [
                 %{
                   "key" => "echo",
                   "name" => "Echo",
                   "commands" => ["echo target=$TARGET dry=$DRY_RUN note=$NOTE"],
                   "needs" => []
                 }
               ]
             })

    refused =
      json_conn(:post, "/api/v1/pipelines/#{pipeline.id}/triggers", %{
        "kind" => "manual",
        "parameters" => %{"DRY_RUN" => "true"}
      })
      |> WallyWest.Router.call(@opts)

    assert refused.status == 422
    assert Jason.decode!(refused.resp_body)["error"] == "INVALID_PARAMETER_VALUE"

    assert {:ok, trigger} =
             WallyWest.create_trigger(pipeline.id, %{
               "kind" => "manual",
               "parameters" => %{
                 "TARGET" => "prod",
                 "DRY_RUN" => true,
                 "NOTE" => "lote-g10"
               }
             })

    stored = WallyWest.Queue.get_trigger(trigger.id)
    assert stored.env["TARGET"] == "prod"
    assert stored.env["DRY_RUN"] == "true"
    assert stored.env["NOTE"] == "lote-g10"

    wait_until(fn ->
      job = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == trigger.id))
      job && job.status == "succeeded"
    end)

    job = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == trigger.id))
    assert job.log =~ "target=prod"
    assert job.log =~ "dry=true"
    assert job.log =~ "note=lote-g10"
  end

  test "parametro com o mesmo nome de segredo e recusado e o run nao nasce" do
    assert {:ok, _} = WallyWest.put_secret("TARGET", "vault-target-secret")

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(pipeline_with_parameters("secret-wins"))

    before = WallyWest.Queue.list_triggers() |> Enum.reject(& &1.rule)

    refused =
      json_conn(:post, "/api/v1/pipelines/#{pipeline.id}/triggers", %{
        "kind" => "manual",
        "parameters" => %{"TARGET" => "prod"}
      })
      |> WallyWest.Router.call(@opts)

    assert refused.status == 422
    assert Jason.decode!(refused.resp_body)["error"] == "PARAMETER_SECRET_CONFLICT"
    after_runs = WallyWest.Queue.list_triggers() |> Enum.reject(& &1.rule)
    assert length(after_runs) == length(before)
  end

  test "nome reservado, tipo invalido e OpenAPI/guia/modal documentam o contrato" do
    reserved =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "reservado",
        "parameters" => [%{"name" => "PATH", "type" => "string", "default" => "/tmp"}],
        "steps" => [echo_step("x")]
      })
      |> WallyWest.Router.call(@opts)

    assert reserved.status == 422
    assert Jason.decode!(reserved.resp_body)["error"] == "RESERVED_SECRET_NAME"

    bad_type =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "tipo-ruim",
        "parameters" => [%{"name" => "COUNT", "type" => "integer", "default" => "1"}],
        "steps" => [echo_step("x")]
      })
      |> WallyWest.Router.call(@opts)

    assert bad_type.status == 422
    assert Jason.decode!(bad_type.resp_body)["error"] == "INVALID_PARAMETERS"

    spec = WallyWest.openapi_spec()
    assert get_in(spec, ["components", "schemas", "Pipeline", "properties", "parameters"])
    assert get_in(spec, ["components", "schemas", "PipelineInput", "properties", "parameters"])
    assert get_in(spec, ["components", "schemas", "TriggerInput", "properties", "parameters"])

    guide = File.read!("docs/03-guia-de-steps-e-dag/01-criando-pipeline-e-step-shell.md")
    assert guide =~ "parameters` tipados"

    index = File.read!("frontend/index.html")
    app = File.read!("frontend/app.js")
    assert index =~ "app.js?v=craft55"
    assert app =~ "function triggerParametersHtml"
    assert app =~ "id=\"trigger-modal\""
    assert app =~ "data-trigger-param"
  end

  defp pipeline_with_parameters(name) do
    %{
      "name" => name,
      "parameters" => @sample_parameters,
      "steps" => [echo_step("ok")]
    }
  end

  defp echo_step(label) do
    %{
      "key" => "echo",
      "name" => "Echo",
      "commands" => ["echo #{label}"],
      "needs" => []
    }
  end

  defp json_conn(:get, path, _body), do: conn(:get, path)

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
end
