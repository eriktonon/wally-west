defmodule WallyWest.ConcurrencyG08Test do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  @opts WallyWest.Router.init([])
  @group "deploy-portal"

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

  test "pipeline sem concurrency continua permitindo dois runs ao mesmo tempo" do
    assert {:ok, pipeline} = gate_pipeline("sem-grupo")
    assert pipeline.concurrency == nil

    assert {:ok, first} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})
    assert {:ok, second} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    assert first.concurrency_gate == nil
    assert second.concurrency_gate == nil
    assert job_for(first.id).status == "waiting_approval"
    assert job_for(second.id).status == "waiting_approval"
  end

  test "cancel_in_progress true grava SUPERSEDED_BY_NEWER_RUN no run anterior" do
    assert {:ok, pipeline} = gate_pipeline("cancela", cancel: true)
    assert {:ok, first} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})
    assert job_for(first.id).status == "waiting_approval"

    assert {:ok, second} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    assert job_for(first.id).status == "cancelled"
    assert job_for(first.id).error == "SUPERSEDED_BY_NEWER_RUN"
    assert WallyWest.Queue.get_trigger(first.id).concurrency_gate == "superseded"
    assert job_for(second.id).status == "waiting_approval"
    assert WallyWest.Queue.get_trigger(second.id).concurrency_gate == nil
  end

  test "cancel_in_progress false segura o segundo run e libera em FIFO" do
    assert {:ok, pipeline} = gate_pipeline("espera", cancel: false)
    assert {:ok, first} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})
    assert {:ok, second} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})
    assert {:ok, third} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    assert job_for(first.id).status == "waiting_approval"
    assert WallyWest.Queue.get_trigger(second.id).concurrency_gate == "held"
    assert WallyWest.Queue.get_trigger(third.id).concurrency_gate == "held"
    assert jobs_for(second.id) == []
    assert jobs_for(third.id) == []

    assert {:ok, _} = WallyWest.approve_job(job_for(first.id).id)

    wait_until(fn ->
      WallyWest.Queue.get_trigger(second.id).concurrency_gate == nil and
        job_for(second.id) != nil
    end)

    assert job_for(second.id).status == "waiting_approval"
    assert WallyWest.Queue.get_trigger(third.id).concurrency_gate == "held"
    assert jobs_for(third.id) == []
  end

  test "o mesmo group vale entre pipelines e o recém-chegado com cancel true derruba a espera" do
    assert {:ok, holder} = gate_pipeline("holder", cancel: false)
    assert {:ok, waiter} = gate_pipeline("waiter", cancel: false)
    assert {:ok, cutter} = gate_pipeline("cutter", cancel: true)

    assert {:ok, holding} = WallyWest.create_trigger(holder.id, %{"kind" => "manual"})
    assert {:ok, waiting} = WallyWest.create_trigger(waiter.id, %{"kind" => "manual"})
    assert WallyWest.Queue.get_trigger(waiting.id).concurrency_gate == "held"

    assert {:ok, cutting} = WallyWest.create_trigger(cutter.id, %{"kind" => "manual"})

    assert job_for(holding.id).error == "SUPERSEDED_BY_NEWER_RUN"
    assert job_for(waiting.id).error == "SUPERSEDED_BY_NEWER_RUN"
    assert job_for(waiting.id).status == "cancelled"
    assert job_for(cutting.id).status == "waiting_approval"
  end

  test "group aceita ${branch}, rejeita outras interpolações ${...} e o booleano ausente vale false" do
    assert {:ok, branch_pipe} =
             gate_pipeline("interpola-ok",
               raw: %{"group" => "deploy-${branch}", "cancel_in_progress" => true}
             )

    assert branch_pipe.concurrency == %{group: "deploy-${branch}", cancel_in_progress: true}

    assert {:error, :invalid_concurrency} =
             gate_pipeline("interpola-bad",
               raw: %{"group" => "deploy-${sha}", "cancel_in_progress" => true}
             )

    resp =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "interpola-http",
        "concurrency" => %{"group" => "deploy-${sha}", "cancel_in_progress" => true},
        "steps" => [gate_step()]
      })
      |> WallyWest.Router.call(@opts)

    assert resp.status == 422
    assert Jason.decode!(resp.resp_body)["error"] == "INVALID_CONCURRENCY"

    assert {:ok, pipeline} =
             gate_pipeline("default-false", raw: %{"group" => " deploy-portal "})

    assert pipeline.concurrency == %{group: @group, cancel_in_progress: false}
  end

  test "PUT sem a chave preserva concurrency e null remove" do
    assert {:ok, pipeline} = gate_pipeline("preserva", cancel: true)
    steps = [%{"key" => "gate", "name" => "Gate 2", "approval" => true, "needs" => []}]

    assert {:ok, renamed} =
             WallyWest.update_pipeline(pipeline.id, %{"name" => "preserva-2", "steps" => steps})

    assert renamed.concurrency == %{group: @group, cancel_in_progress: true}
    assert renamed.definition_hash != pipeline.definition_hash
    assert renamed.definition_hash == WallyWest.Contract.definition_hash(renamed)

    assert {:ok, cleared} =
             WallyWest.update_pipeline(pipeline.id, %{
               "name" => "preserva-2",
               "steps" => steps,
               "concurrency" => nil
             })

    assert cleared.concurrency == nil
  end

  test "definition_hash antigo não muda quando concurrency é nil e o OpenAPI publica o campo" do
    {:ok, plain} =
      WallyWest.Contract.parse_pipeline(%{"name" => "hash", "steps" => [gate_step()]})

    {:ok, grouped} =
      WallyWest.Contract.parse_pipeline(%{
        "name" => "hash",
        "steps" => [gate_step()],
        "concurrency" => %{"group" => @group, "cancel_in_progress" => true}
      })

    assert WallyWest.Contract.definition_hash(plain) ==
             WallyWest.Contract.definition_hash(Map.put(plain, :concurrency, nil))

    assert WallyWest.Contract.definition_hash(plain) !=
             WallyWest.Contract.definition_hash(grouped)

    spec = WallyWest.openapi_spec()

    assert get_in(spec, ["components", "schemas", "PipelineInput", "properties", "concurrency"])
    assert get_in(spec, ["components", "schemas", "Pipeline", "properties", "concurrency"])

    created =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "hash-http",
        "concurrency" => %{"group" => @group, "cancel_in_progress" => true},
        "steps" => [gate_step()]
      })
      |> WallyWest.Router.call(@opts)

    assert created.status == 201
    body = Jason.decode!(created.resp_body)
    assert body["concurrency"] == %{"group" => @group, "cancel_in_progress" => true}
  end

  test "agenda no mesmo group espera enquanto o gate manual ocupa a vaga" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "agenda-grupo",
               "every_seconds" => 60,
               "concurrency" => %{"group" => "agenda-group", "cancel_in_progress" => false},
               "steps" => [gate_step()]
             })

    assert {:ok, _manual} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    rule =
      WallyWest.list_triggers()
      |> Enum.find(&(&1.pipeline_id == pipeline.id and &1.rule))

    assert is_map(rule)
    WallyWest.Queue.force_due(rule.id)
    assert :ok = WallyWest.Dispatcher.fire_due()

    runs =
      WallyWest.list_triggers()
      |> Enum.filter(&(&1.pipeline_id == pipeline.id and not &1.rule))

    assert length(runs) == 2
    assert Enum.count(runs, &(&1.concurrency_gate == "held")) == 1
    assert length(WallyWest.list_jobs()) == 1
  end

  test "cancel_in_progress true mata o PGID do run anterior com o motivo estável" do
    System.put_env("WALLY_STEP_USER", "wally-step")
    pid_file = Path.join(System.tmp_dir!(), "wally-g08-" <> WallyWest.Ids.new())
    File.write!(pid_file, "")
    File.chmod!(pid_file, 0o666)
    on_exit(fn -> File.rm_rf(pid_file) end)

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "pgid-grupo",
               "concurrency" => %{"group" => @group, "cancel_in_progress" => true},
               "steps" => [
                 %{
                   "key" => "hold",
                   "name" => "Hold",
                   "commands" => [
                     "echo $$ >> '#{pid_file}'; sleep 30 & echo $! >> '#{pid_file}'; wait"
                   ],
                   "needs" => [],
                   "timeout_seconds" => 20
                 }
               ]
             })

    assert {:ok, first} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait_until(fn ->
      pid_file |> File.read!() |> String.split("\n", trim: true) |> length() >= 2
    end)

    old_pids =
      pid_file
      |> File.read!()
      |> String.split("\n", trim: true)
      |> Enum.map(&String.to_integer/1)

    assert {:ok, second} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait_until(fn ->
      current = WallyWest.get_job(job_for(first.id).id)

      current.status == "cancelled" and current.error == "SUPERSEDED_BY_NEWER_RUN" and
        Enum.all?(old_pids, &(not WallyWest.Proc.pid_alive?(&1))) and
        job_for(second.id) != nil
    end)

    assert job_for(second.id).status in ["queued", "running"]
  end

  defp gate_pipeline(name, opts \\ []) do
    attrs = %{"name" => name, "steps" => [gate_step()]}

    attrs =
      cond do
        Keyword.has_key?(opts, :raw) ->
          Map.put(attrs, "concurrency", Keyword.fetch!(opts, :raw))

        Keyword.has_key?(opts, :cancel) ->
          Map.put(attrs, "concurrency", %{
            "group" => @group,
            "cancel_in_progress" => Keyword.fetch!(opts, :cancel)
          })

        true ->
          attrs
      end

    WallyWest.create_pipeline(attrs)
  end

  defp gate_step do
    %{"key" => "gate", "name" => "Gate", "approval" => true, "needs" => []}
  end

  defp job_for(trigger_id) do
    WallyWest.list_jobs()
    |> Enum.filter(&(&1.trigger_id == trigger_id))
    |> List.first()
  end

  defp jobs_for(trigger_id) do
    Enum.filter(WallyWest.list_jobs(), &(&1.trigger_id == trigger_id))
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

  defp wait_until(fun, attempts \\ 80) do
    cond do
      fun.() ->
        :ok

      attempts <= 0 ->
        flunk("condição não aconteceu")

      true ->
        Process.sleep(25)
        wait_until(fun, attempts - 1)
    end
  end
end
