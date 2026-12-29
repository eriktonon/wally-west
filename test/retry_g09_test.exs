defmodule WallyWest.RetryG09Test do
  use ExUnit.Case, async: false

  setup do
    Application.delete_env(:wally_west, :sandbox_fun)
    Application.put_env(:wally_west, :retry_backoff, :zero)
    System.delete_env("WALLY_STEP_USER")
    System.delete_env("WALLY_ADMIN_TOKEN")
    stop_jobs()
    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()

    on_exit(fn ->
      Application.delete_env(:wally_west, :sandbox_fun)
      Application.put_env(:wally_west, :retry_backoff, :zero)
      System.delete_env("WALLY_STEP_USER")
      stop_jobs()
      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
    end)

    :ok
  end

  test "step sem retry nao retenta sozinho e o retry manual continua" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "sem-retry",
               "steps" => [
                 %{"key" => "boom", "name" => "Boom", "commands" => ["exit 1"], "needs" => []}
               ]
             })

    refute Map.has_key?(hd(pipeline.steps), :retry)
    assert {:ok, trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait_until(fn ->
      job = active_job(trigger.id, "boom")
      job && job.status == "failed"
    end)

    jobs = jobs_for(trigger.id, "boom")
    assert length(jobs) == 1
    assert hd(jobs).attempt == 1
    refute hd(jobs).superseded

    assert {:ok, retried} = WallyWest.retry_job(hd(jobs).id)
    assert retried.attempt == 2
    assert WallyWest.get_job(hd(jobs).id).superseded
  end

  test "falha uma vez e passa na segunda deixa a run succeeded com as duas tentativas" do
    marker = marker_path()
    on_exit(fn -> File.rm_rf(marker) end)

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "flaky",
               "steps" => [
                 %{
                   "key" => "flaky",
                   "name" => "Flaky",
                   "commands" => [
                     "if [ -f '#{marker}' ]; then echo recovered; exit 0; else touch '#{marker}'; exit 1; fi"
                   ],
                   "needs" => [],
                   "retry" => %{"max" => 2, "on" => ["exit_code", "timeout"]}
                 }
               ]
             })

    assert hd(pipeline.steps).retry == %{max: 2, on: ["exit_code", "timeout"]}
    assert {:ok, trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait_until(
      fn ->
        jobs = jobs_for(trigger.id, "flaky")
        run = run_for(trigger.id)

        ((length(jobs) == 2 and run) && run.status == "succeeded") and
          Enum.any?(jobs, &(&1.attempt == 2 and &1.status == "succeeded" and not &1.superseded))
      end,
      160
    )

    jobs = jobs_for(trigger.id, "flaky") |> Enum.sort_by(& &1.attempt)
    assert Enum.map(jobs, & &1.attempt) == [1, 2]
    assert hd(jobs).status == "failed"
    assert hd(jobs).superseded
    assert List.last(jobs).status == "succeeded"
    refute List.last(jobs).superseded
    assert run_for(trigger.id).status == "succeeded"
  end

  test "on vazio nao retenta" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "on-vazio",
               "steps" => [
                 %{
                   "key" => "boom",
                   "name" => "Boom",
                   "commands" => ["exit 1"],
                   "needs" => [],
                   "retry" => %{"max" => 2, "on" => []}
                 }
               ]
             })

    assert {:ok, trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait_until(fn ->
      job = active_job(trigger.id, "boom")
      job && job.status == "failed"
    end)

    Process.sleep(80)
    jobs = jobs_for(trigger.id, "boom")
    assert length(jobs) == 1
    assert hd(jobs).attempt == 1
    refute hd(jobs).superseded
    assert run_for(trigger.id).status == "failed"
  end

  test "estourar max continua failed" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "max-1",
               "steps" => [
                 %{
                   "key" => "boom",
                   "name" => "Boom",
                   "commands" => ["exit 7"],
                   "needs" => [],
                   "retry" => %{"max" => 1, "on" => ["exit_code"]}
                 }
               ]
             })

    assert {:ok, trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait_until(
      fn ->
        jobs = jobs_for(trigger.id, "boom")
        active = active_job(trigger.id, "boom")
        ((length(jobs) == 2 and active) && active.status == "failed") and active.attempt == 2
      end,
      160
    )

    jobs = jobs_for(trigger.id, "boom") |> Enum.sort_by(& &1.attempt)
    assert Enum.map(jobs, & &1.attempt) == [1, 2]
    assert Enum.all?(jobs, &(&1.status == "failed"))
    assert hd(jobs).superseded
    refute List.last(jobs).superseded
    assert run_for(trigger.id).status == "failed"
  end

  test "timeout nao retenta se on so tem exit_code" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "timeout-sem-retry",
               "steps" => [
                 %{
                   "key" => "slow",
                   "name" => "Slow",
                   "commands" => ["sleep 25"],
                   "needs" => [],
                   "timeout_seconds" => 10,
                   "retry" => %{"max" => 2, "on" => ["exit_code"]}
                 }
               ]
             })

    assert {:ok, trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait_until(
      fn ->
        job = active_job(trigger.id, "slow")
        (job && job.status == "failed") and job.exit_code == 124
      end,
      500
    )

    Process.sleep(80)
    jobs = jobs_for(trigger.id, "slow")
    assert length(jobs) == 1
    assert hd(jobs).attempt == 1
    refute hd(jobs).superseded
    assert hd(jobs).log =~ "timeout"
    assert run_for(trigger.id).status == "failed"
  end

  test "cancelamento humano nao retenta" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "cancel-sem-retry",
               "steps" => [
                 %{
                   "key" => "hold",
                   "name" => "Hold",
                   "commands" => ["sleep 20"],
                   "needs" => [],
                   "timeout_seconds" => 30,
                   "retry" => %{"max" => 2, "on" => ["exit_code", "timeout"]}
                 }
               ]
             })

    assert {:ok, trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait_until(fn ->
      job = active_job(trigger.id, "hold")
      job && job.status == "running"
    end)

    job = active_job(trigger.id, "hold")
    assert {:ok, _} = WallyWest.cancel_job(job.id)

    wait_until(fn ->
      current = WallyWest.get_job(job.id)
      current && current.status == "cancelled"
    end)

    Process.sleep(80)
    jobs = jobs_for(trigger.id, "hold")
    assert length(jobs) == 1
    assert hd(jobs).status == "cancelled"
    refute hd(jobs).superseded
  end

  test "gate rejeitado nao retenta" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "gate-sem-retry",
               "steps" => [
                 %{
                   "key" => "approve",
                   "name" => "Approve",
                   "approval" => true,
                   "needs" => [],
                   "retry" => %{"max" => 2, "on" => ["exit_code", "timeout"]}
                 }
               ]
             })

    assert {:ok, trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})
    job = active_job(trigger.id, "approve")
    assert job.status == "waiting_approval"
    assert {:ok, rejected} = WallyWest.reject_job(job.id)
    assert rejected.status == "failed"
    assert rejected.error == "GATE_REJECTED"

    Process.sleep(80)
    jobs = jobs_for(trigger.id, "approve")
    assert length(jobs) == 1
    refute hd(jobs).superseded
  end

  test "SUPERSEDED_BY_NEWER_RUN nao retenta" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "grupo-retry",
               "concurrency" => %{"group" => "g09-retry", "cancel_in_progress" => true},
               "steps" => [
                 %{
                   "key" => "hold",
                   "name" => "Hold",
                   "commands" => ["sleep 20"],
                   "needs" => [],
                   "timeout_seconds" => 30,
                   "retry" => %{"max" => 2, "on" => ["exit_code", "timeout"]}
                 }
               ]
             })

    assert {:ok, first} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait_until(fn ->
      job = active_job(first.id, "hold")
      job && job.status == "running"
    end)

    assert {:ok, _second} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait_until(fn ->
      job =
        Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == first.id and &1.step_key == "hold"))

      (job && job.status == "cancelled") and job.error == "SUPERSEDED_BY_NEWER_RUN"
    end)

    Process.sleep(80)
    first_jobs = jobs_for(first.id, "hold")
    assert length(first_jobs) == 1
    refute hd(first_jobs).superseded
  end

  test "contrato rejeita on desconhecido e max fora de 0..5" do
    base = %{
      "name" => "contrato",
      "steps" => [
        %{
          "key" => "lint",
          "name" => "Lint",
          "commands" => ["echo ok"],
          "needs" => []
        }
      ]
    }

    assert {:error, :invalid_retry} =
             WallyWest.Contract.parse_pipeline(
               put_in(base, ["steps", Access.at(0), "retry"], %{
                 "max" => 2,
                 "on" => ["signal"]
               })
             )

    assert {:error, :invalid_retry} =
             WallyWest.Contract.parse_pipeline(
               put_in(base, ["steps", Access.at(0), "retry"], %{
                 "max" => 6,
                 "on" => ["exit_code"]
               })
             )

    assert WallyWest.Contract.error_code(:invalid_retry) == "INVALID_RETRY"
    assert WallyWest.Retry.backoff_ms(1) == 1_000
    assert WallyWest.Retry.backoff_ms(2) == 2_000
    assert WallyWest.Retry.backoff_ms(3) == 4_000
    assert WallyWest.Retry.backoff_ms(5) == 4_000
  end

  test "OpenAPI e o guia documentam o retry aditivo" do
    spec = WallyWest.openapi_spec()

    retry =
      get_in(spec, ["components", "schemas", "PipelineStep", "properties", "retry"])

    assert retry["required"] == ["max", "on"]
    assert retry["properties"]["max"]["maximum"] == 5
    assert retry["properties"]["on"]["items"]["enum"] == ["exit_code", "timeout"]

    guide = File.read!("docs/03-guia-de-steps-e-dag/06-timeout-cancelamento-retry-e-logs.md")
    assert guide =~ "Sem o campo `retry` o step não tenta de novo sozinho"
    assert guide =~ ~s("retry": {"max": 2, "on": ["exit_code", "timeout"]})
  end

  defp marker_path do
    Path.join(System.tmp_dir!(), "wally-g09-" <> WallyWest.Ids.new())
  end

  defp jobs_for(trigger_id, step_key) do
    WallyWest.list_jobs()
    |> Enum.filter(&(&1.trigger_id == trigger_id and &1.step_key == step_key))
  end

  defp active_job(trigger_id, step_key) do
    jobs_for(trigger_id, step_key)
    |> Enum.reject(&Map.get(&1, :superseded, false))
    |> List.first()
  end

  defp run_for(trigger_id) do
    Enum.find(WallyWest.list_runs(), &(&1.id == trigger_id or &1.trigger_id == trigger_id))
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
