defmodule WallyWest.UpstreamG15Test do
  use ExUnit.Case, async: false

  import Plug.Test

  alias WallyWest.Router

  @opts Router.init([])
  @sha "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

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

  test "pipeline sem on.pipeline continua parseando push e nao dispara outra" do
    assert {:ok, parsed} =
             WallyWest.Contract.parse_pipeline(%{
               "name" => "g15-plain",
               "on" => %{"push" => ["main"]},
               "steps" => [echo_step("plain", "echo g15-plain")]
             })

    refute Map.has_key?(parsed.on, "pipeline")

    origin = create_pipeline!("lib-plain", "echo g15-origin-plain")
    other = create_pipeline!("nao-consome", "echo g15-other")

    assert {:ok, trigger} =
             WallyWest.create_trigger(origin.id, %{
               "kind" => "manual",
               "revision" => @sha
             })

    wait_run(trigger.id, "succeeded")
    Process.sleep(150)

    refute Enum.any?(WallyWest.list_runs(), &(&1.pipeline_id == other.id))
  end

  test "run verde de lib-x cria run da consumidora com o SHA de origem" do
    origin = create_pipeline!("lib-x", "echo g15-lib-x")

    consumer =
      create_pipeline!("app-x", "echo g15-app-x", %{
        "pipeline" => %{"id" => origin.id, "status" => "success"}
      })

    assert {:ok, parent} =
             WallyWest.create_trigger(origin.id, %{
               "kind" => "manual",
               "revision" => @sha
             })

    wait_run(parent.id, "succeeded")

    child = wait_child(consumer.id)
    assert child.revision == @sha
    assert child.upstream_trigger_id == parent.id
    assert child.upstream_pipeline_id == origin.id
    assert child.kind == "pipeline"

    stored = WallyWest.Queue.get_trigger(child.id)
    assert stored.revision == @sha
    assert stored.upstream_trigger_id == parent.id
    assert stored.upstream_pipeline_id == origin.id
  end

  test "run vermelho da origem nao cria run da consumidora" do
    origin = create_pipeline!("lib-x-fail", "exit 1")

    consumer =
      create_pipeline!("app-x-fail", "echo g15-should-not-run", %{
        "pipeline" => %{"id" => origin.id, "status" => "success"}
      })

    assert {:ok, parent} =
             WallyWest.create_trigger(origin.id, %{
               "kind" => "manual",
               "revision" => @sha
             })

    wait_run(parent.id, "failed")
    Process.sleep(150)

    refute Enum.any?(WallyWest.list_runs(), &(&1.pipeline_id == consumer.id))
    parent_run = WallyWest.get_run(parent.id)
    assert parent_run.status == "failed"
  end

  test "run cancelado da origem nao cria run da consumidora" do
    origin = create_pipeline!("lib-x-cancel", "sleep 3")

    consumer =
      create_pipeline!("app-x-cancel", "echo g15-cancel-child", %{
        "pipeline" => %{"id" => origin.id, "status" => "success"}
      })

    assert {:ok, parent} =
             WallyWest.create_trigger(origin.id, %{
               "kind" => "manual",
               "revision" => @sha
             })

    wait_until(fn ->
      job = job_for(parent.id)
      job && job.status == "running"
    end)

    assert {:ok, cancelled} = WallyWest.cancel_run(parent.id)
    assert cancelled.status == "cancelled"
    Process.sleep(150)

    refute Enum.any?(WallyWest.list_runs(), &(&1.pipeline_id == consumer.id))
  end

  test "ciclo A dispara B e B dispara A e recusado no save" do
    a = create_pipeline!("pipe-a", "echo a")

    b =
      create_pipeline!("pipe-b", "echo b", %{
        "pipeline" => %{"id" => a.id, "status" => "success"}
      })

    conn =
      conn(:put, "/api/v1/pipelines/#{a.id}", %{
        "name" => "pipe-a",
        "on" => %{"pipeline" => %{"id" => b.id, "status" => "success"}},
        "steps" => [echo_step("echo", "echo a")]
      })
      |> Router.call(@opts)

    assert conn.status == 422
    assert Jason.decode!(conn.resp_body)["error"] == "PIPELINE_CYCLE"
  end

  test "ciclo A dispara A e recusado no save" do
    self_pipe = create_pipeline!("pipe-self", "echo self")

    conn =
      conn(:put, "/api/v1/pipelines/#{self_pipe.id}", %{
        "name" => "pipe-self",
        "on" => %{"pipeline" => %{"id" => self_pipe.id, "status" => "success"}},
        "steps" => [echo_step("echo", "echo self")]
      })
      |> Router.call(@opts)

    assert conn.status == 422
    assert Jason.decode!(conn.resp_body)["error"] == "PIPELINE_CYCLE"
  end

  test "origem inexistente, nome em vez de id e status diferente de success respondem 422" do
    missing =
      conn(:post, "/api/v1/pipelines", %{
        "name" => "app-missing",
        "on" => %{"pipeline" => %{"id" => "nao-existe", "status" => "success"}},
        "steps" => [echo_step("echo", "echo missing")]
      })
      |> Router.call(@opts)

    assert missing.status == 422
    assert Jason.decode!(missing.resp_body)["error"] == "UNKNOWN_UPSTREAM"

    origin = create_pipeline!("lib-status", "echo status")

    by_name =
      conn(:post, "/api/v1/pipelines", %{
        "name" => "app-by-name",
        "on" => %{"pipeline" => %{"id" => origin.name, "status" => "success"}},
        "steps" => [echo_step("echo", "echo by-name")]
      })
      |> Router.call(@opts)

    assert by_name.status == 422
    assert Jason.decode!(by_name.resp_body)["error"] == "UNKNOWN_UPSTREAM"

    bad_status =
      conn(:post, "/api/v1/pipelines", %{
        "name" => "app-status",
        "on" => %{"pipeline" => %{"id" => origin.id, "status" => "failed"}},
        "steps" => [echo_step("echo", "echo status")]
      })
      |> Router.call(@opts)

    assert bad_status.status == 422
    assert Jason.decode!(bad_status.resp_body)["error"] == "INVALID_ON"
  end

  test "on com push continua valido junto com pipeline" do
    origin = create_pipeline!("lib-push", "echo push")

    conn =
      conn(:post, "/api/v1/pipelines", %{
        "name" => "app-push",
        "on" => %{
          "push" => ["main"],
          "pipeline" => %{"id" => origin.id, "status" => "success"}
        },
        "steps" => [echo_step("echo", "echo push-child")]
      })
      |> Router.call(@opts)

    assert conn.status == 201
    body = Jason.decode!(conn.resp_body)
    assert body["on"]["push"] == ["main"]
    assert body["on"]["pipeline"]["id"] == origin.id
    assert body["on"]["pipeline"]["status"] == "success"
  end

  test "cadeia de 3 dispara em sequencia e profundidade 9 e recusada" do
    a = create_pipeline!("chain-a", "echo chain-a")

    b =
      create_pipeline!("chain-b", "echo chain-b", %{
        "pipeline" => %{"id" => a.id, "status" => "success"}
      })

    c =
      create_pipeline!("chain-c", "echo chain-c", %{
        "pipeline" => %{"id" => b.id, "status" => "success"}
      })

    assert {:ok, parent} =
             WallyWest.create_trigger(a.id, %{"kind" => "manual", "revision" => @sha})

    wait_run(parent.id, "succeeded")
    child_b = wait_child(b.id)
    wait_run(child_b.id, "succeeded")
    child_c = wait_child(c.id)
    assert child_c.revision == @sha
    assert child_b.upstream_pipeline_id == a.id
    assert child_c.upstream_pipeline_id == b.id

    chain8_id =
      Enum.reduce(1..5, c.id, fn n, prev_id ->
        next =
          create_pipeline!("chain-#{n + 3}", "echo chain-#{n + 3}", %{
            "pipeline" => %{"id" => prev_id, "status" => "success"}
          })

        next.id
      end)

    deep =
      conn(:post, "/api/v1/pipelines", %{
        "name" => "chain-too-deep",
        "on" => %{"pipeline" => %{"id" => chain8_id, "status" => "success"}},
        "steps" => [echo_step("echo", "echo deep")]
      })
      |> Router.call(@opts)

    assert deep.status == 422
    assert Jason.decode!(deep.resp_body)["error"] == "PIPELINE_TOO_DEEP"
  end

  test "falha ao nascer o filho registra no log do pai e nao muda o status" do
    origin = create_pipeline!("lib-child-fail", "echo g15-parent-ok")

    assert {:ok, _consumer} =
             WallyWest.create_pipeline(%{
               "name" => "app-needs-param",
               "on" => %{"pipeline" => %{"id" => origin.id, "status" => "success"}},
               "parameters" => [
                 %{"name" => "NEED_ME", "type" => "string", "required" => true}
               ],
               "steps" => [echo_step("echo", "echo child")]
             })

    assert {:ok, parent} =
             WallyWest.create_trigger(origin.id, %{
               "kind" => "manual",
               "revision" => @sha
             })

    wait_run(parent.id, "succeeded")

    wait_until(fn ->
      job = job_for(parent.id)
      job && job.log =~ "[downstream]"
    end)

    parent_run = WallyWest.get_run(parent.id)
    assert parent_run.status == "succeeded"
    refute Enum.any?(WallyWest.list_runs(), &(&1.pipeline_name == "app-needs-param"))
  end

  test "OpenAPI e guia documentam on.pipeline" do
    spec = WallyWest.openapi_spec()
    pipeline = get_in(spec, ["components", "schemas", "PipelineOn", "properties", "pipeline"])
    assert pipeline["properties"]["id"]
    assert pipeline["properties"]["status"]["enum"] == ["success"]

    guide = File.read!("docs/03-guia-de-steps-e-dag/09-disparo-por-pipeline-upstream.md")
    assert guide =~ "on.pipeline"
    assert guide =~ "PIPELINE_CYCLE"
    assert guide =~ "upstream_trigger_id"
  end

  defp create_pipeline!(name, command, on_pipeline \\ nil) do
    attrs = %{
      "name" => name,
      "steps" => [echo_step("run", command)]
    }

    attrs =
      if is_map(on_pipeline) do
        Map.put(attrs, "on", on_pipeline)
      else
        attrs
      end

    assert {:ok, pipeline} = WallyWest.create_pipeline(attrs)
    pipeline
  end

  defp echo_step(key, command) do
    %{
      "key" => key,
      "name" => key,
      "commands" => [command],
      "needs" => [],
      "timeout_seconds" => 15
    }
  end

  defp wait_run(trigger_id, status) do
    wait_until(fn ->
      run = WallyWest.get_run(trigger_id)
      run && run.status == status
    end)
  end

  defp wait_child(pipeline_id) do
    wait_until(fn ->
      Enum.any?(WallyWest.list_runs(), &(&1.pipeline_id == pipeline_id))
    end)

    Enum.find(WallyWest.list_runs(), &(&1.pipeline_id == pipeline_id))
  end

  defp job_for(trigger_id) do
    WallyWest.list_jobs()
    |> Enum.filter(&(&1.trigger_id == trigger_id and not Map.get(&1, :superseded, false)))
    |> List.first()
  end

  defp stop_jobs do
    WallyWest.JobSupervisor
    |> DynamicSupervisor.which_children()
    |> Enum.each(fn {_, pid, _, _} ->
      if is_pid(pid), do: DynamicSupervisor.terminate_child(WallyWest.JobSupervisor, pid)
    end)
  end

  defp wait_until(fun, attempts \\ 160) do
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
