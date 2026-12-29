defmodule WallyWest.ProcTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  setup do
    Application.delete_env(:wally_west, :sandbox_fun)
    Application.delete_env(:wally_west, :kill_grace_ms)
    stop_jobs()
    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()

    on_exit(fn ->
      Application.delete_env(:wally_west, :sandbox_fun)
      Application.delete_env(:wally_west, :kill_grace_ms)
      stop_jobs()
      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
    end)

    :ok
  end

  test "timeout de 10s mata pai, filhos e netos (sleep 60 & sleep 60; wait) em <= 12s com exit_code=124" do
    pid_file = temp_path("timeout-pids")
    on_exit(fn -> File.rm_rf(pid_file) end)

    cmd =
      "echo $$ >> #{pid_file}; " <>
        "sleep 60 & echo $! >> #{pid_file}; " <>
        "sh -c 'echo $$ >> #{pid_file}; sleep 60 & echo $! >> #{pid_file}; wait' & " <>
        "sleep 60; wait"

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "timeout-group-kill",
               "steps" => [
                 %{
                   "key" => "hang",
                   "name" => "Hang",
                   "timeout_seconds" => 10,
                   "commands" => [cmd],
                   "needs" => []
                 }
               ]
             })

    started_ms = System.monotonic_time(:millisecond)
    assert {:ok, _trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait_until(fn -> length(read_pids(pid_file)) >= 4 end, 80)
    pids = read_pids(pid_file)
    assert length(pids) >= 4
    assert Enum.all?(pids, &WallyWest.Proc.pid_alive?/1)

    wait_until(
      fn ->
        case Enum.find(WallyWest.list_jobs(), &(&1.step_key == "hang")) do
          %{status: "failed"} -> true
          _ -> false
        end
      end,
      520
    )

    elapsed_ms = System.monotonic_time(:millisecond) - started_ms
    assert elapsed_ms <= 12_000

    job = Enum.find(WallyWest.list_jobs(), &(&1.step_key == "hang"))
    assert job.status == "failed"
    assert job.exit_code == 124
    assert job.log =~ "timeout"
    assert job.log =~ "[erro] comando 1/1 falhou com exit_code=124"
    assert job.log =~ "[fim] status=failed exit_code=124"

    Enum.each(pids, fn pid ->
      refute WallyWest.Proc.pid_alive?(pid), "PID #{pid} continuou vivo após timeout!"

      assert {_, code} =
               System.cmd("kill", ["-0", Integer.to_string(pid)], stderr_to_stdout: true)

      assert code != 0
    end)

    assert WallyWest.Proc.active_groups() == []
    assert WallyWest.Capacity.inflight() == 0
  end

  test "cancelamento durante sleep mata grupo inteiro em <= 2s, marca cancelled e não roda comando seguinte" do
    pid_file = temp_path("cancel-pids")
    on_exit(fn -> File.rm_rf(pid_file) end)

    cmd =
      "echo $$ >> #{pid_file}; " <>
        "sleep 60 & echo $! >> #{pid_file}; " <>
        "sh -c 'echo $$ >> #{pid_file}; sleep 60 & echo $! >> #{pid_file}; wait' & " <>
        "sleep 60; wait"

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "cancel-mid-sleep",
               "steps" => [
                 %{
                   "key" => "sleeper",
                   "name" => "Sleeper",
                   "timeout_seconds" => 60,
                   "commands" => [cmd, "echo SENTINEL_AFTER_CANCEL"],
                   "needs" => []
                 }
               ]
             })

    assert {:ok, _trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait_until(fn -> length(read_pids(pid_file)) >= 4 end, 80)
    pids = read_pids(pid_file)
    assert Enum.all?(pids, &WallyWest.Proc.pid_alive?/1)

    job = Enum.find(WallyWest.list_jobs(), &(&1.step_key == "sleeper"))
    cancel_started_ms = System.monotonic_time(:millisecond)
    assert {:ok, _} = WallyWest.cancel_job(job.id)

    wait_until(
      fn ->
        current = WallyWest.get_job(job.id)

        Enum.all?(pids, &(not WallyWest.Proc.pid_alive?(&1))) and
          WallyWest.Capacity.inflight() == 0 and
          is_map(current) and (current.log || "") =~ "[fim] status=cancelled"
      end,
      80
    )

    cancel_elapsed_ms = System.monotonic_time(:millisecond) - cancel_started_ms
    assert cancel_elapsed_ms <= 2_000

    final_job = WallyWest.get_job(job.id)
    assert final_job.status == "cancelled"
    assert final_job.exit_code == nil
    refute final_job.log =~ "SENTINEL_AFTER_CANCEL"
    assert final_job.log =~ "[fim] status=cancelled"
    assert WallyWest.Proc.active_groups() == []
  end

  test "slot do scheduler só volta ao pool após a morte confirmada do grupo (escalonamento TERM -> KILL)" do
    Application.put_env(:wally_west, :kill_grace_ms, 500)
    pid_file = temp_path("sticky-pid")
    ready_file = temp_path("sticky-ready")

    on_exit(fn ->
      File.rm_rf(pid_file)
      File.rm_rf(ready_file)
    end)

    sticky_cmd =
      "trap '' TERM; echo $$ > #{pid_file}; printf ready > #{ready_file}; sleep 60"

    next_cmd =
      "if kill -0 $(cat #{pid_file}) 2>/dev/null; then printf 'VERDICT=%s_%s\\n' OVERLAP BUG; else printf 'VERDICT=%s_%s\\n' SLOT SAFE; fi"

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "slot-guard",
               "steps" => [
                 %{
                   "key" => "sticky",
                   "name" => "Sticky",
                   "timeout_seconds" => 30,
                   "commands" => [sticky_cmd],
                   "needs" => []
                 },
                 %{
                   "key" => "next",
                   "name" => "Next",
                   "timeout_seconds" => 30,
                   "commands" => [next_cmd],
                   "needs" => []
                 }
               ]
             })

    assert {:ok, _trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait_until(fn -> File.regular?(ready_file) end, 80)
    [sticky_pid] = read_pids(pid_file)
    assert WallyWest.Proc.pid_alive?(sticky_pid)
    assert WallyWest.Capacity.inflight() == 1

    jobs = WallyWest.list_jobs()
    sticky_job = Enum.find(jobs, &(&1.step_key == "sticky"))
    next_job = Enum.find(jobs, &(&1.step_key == "next"))
    assert next_job.status == "queued"

    assert {:ok, _} = WallyWest.cancel_job(sticky_job.id)

    # Durante a janela de graça de 500ms (processo ignorou SIGTERM), o slot NÃO pode ter voltado!
    Process.sleep(120)
    assert WallyWest.Proc.pid_alive?(sticky_pid)
    assert WallyWest.Capacity.inflight() == 1
    assert WallyWest.Capacity.acquire() == :full
    assert WallyWest.get_job(next_job.id).status == "queued"

    # Após escalar para SIGKILL (~500ms), sticky_pid morre e só então next_job ocupa o slot
    wait_until(
      fn ->
        WallyWest.get_job(next_job.id).status == "succeeded"
      end,
      120
    )

    refute WallyWest.Proc.pid_alive?(sticky_pid)
    finished_next = WallyWest.get_job(next_job.id)
    assert finished_next.log =~ "VERDICT=SLOT_SAFE"
    refute finished_next.log =~ "VERDICT=OVERLAP_BUG"
    assert WallyWest.Capacity.inflight() == 0
  end

  test "exit_code real é propagado (exit 7 -> 7) e shutdown/queda de worker mata grupo e marca INTERRUPTED" do
    assert {:ok, output, 7} =
             WallyWest.Proc.run("sh", ["-c", "echo stdout-ok; echo stderr-ok >&2; exit 7"])

    assert output =~ "stdout-ok"
    assert output =~ "stderr-ok"

    # resolve_pgid recusa PID <= 1 e o próprio PID/PGID da VM BEAM
    {beam_pid, ""} = Integer.parse(List.to_string(:os.getpid()))
    assert WallyWest.Proc.resolve_pgid(0) == nil
    assert WallyWest.Proc.resolve_pgid(1) == nil
    assert WallyWest.Proc.resolve_pgid(beam_pid) == nil

    # Queda/terminate do worker WallyWest.Job (ex.: SIGTERM / shutdown do supervisor)
    pid_file = temp_path("shutdown-pids")
    on_exit(fn -> File.rm_rf(pid_file) end)

    cmd =
      "echo $$ >> #{pid_file}; sleep 60 & echo $! >> #{pid_file}; sleep 60; wait"

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "shutdown-drain",
               "steps" => [
                 %{
                   "key" => "drain",
                   "name" => "Drain",
                   "timeout_seconds" => 60,
                   "commands" => [cmd],
                   "needs" => []
                 }
               ]
             })

    assert {:ok, _trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait_until(fn -> length(read_pids(pid_file)) >= 2 end, 80)
    pids = read_pids(pid_file)
    assert Enum.all?(pids, &WallyWest.Proc.pid_alive?/1)

    stop_jobs()

    wait_until(fn -> Enum.all?(pids, &(not WallyWest.Proc.pid_alive?(&1))) end, 80)

    job = Enum.find(WallyWest.list_jobs(), &(&1.step_key == "drain"))
    assert job.status == "failed"
    assert job.error == "INTERRUPTED"
    assert WallyWest.Capacity.inflight() == 0
  end

  test "Logger emite metadados (job_id, pipeline_id, step) e :telemetry dispara enqueue, start, finish e cancel" do
    parent = self()
    handler_id = "proc-test-telemetry-#{System.unique_integer([:positive])}"

    events = [
      [:wally_west, :job, :enqueue],
      [:wally_west, :job, :start],
      [:wally_west, :job, :finish],
      [:wally_west, :job, :cancel]
    ]

    :ok =
      :telemetry.attach_many(
        handler_id,
        events,
        &__MODULE__.relay_telemetry/4,
        parent
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    pid_file = temp_path("telemetry-cancel-pid")
    on_exit(fn -> File.rm_rf(pid_file) end)

    log_output =
      capture_log(fn ->
        # 1) Job que conclui com sucesso -> enqueue, start, finish
        assert {:ok, p1} =
                 WallyWest.create_pipeline(%{
                   "name" => "tel-ok",
                   "steps" => [
                     %{
                       "key" => "build",
                       "name" => "Build",
                       "commands" => ["echo built"],
                       "needs" => []
                     }
                   ]
                 })

        assert {:ok, _} = WallyWest.create_trigger(p1.id, %{"kind" => "manual"})

        wait_until(fn ->
          Enum.any?(
            WallyWest.list_jobs(),
            &(&1.pipeline_id == p1.id and &1.status == "succeeded")
          )
        end)

        # 2) Job cancelado em execução -> enqueue, start, cancel
        assert {:ok, p2} =
                 WallyWest.create_pipeline(%{
                   "name" => "tel-cancel",
                   "steps" => [
                     %{
                       "key" => "deploy",
                       "name" => "Deploy",
                       "commands" => ["echo $$ > #{pid_file}; sleep 60"],
                       "needs" => []
                     }
                   ]
                 })

        assert {:ok, _} = WallyWest.create_trigger(p2.id, %{"kind" => "manual"})
        wait_until(fn -> length(read_pids(pid_file)) >= 1 end, 80)

        j2 = Enum.find(WallyWest.list_jobs(), &(&1.pipeline_id == p2.id))
        assert {:ok, _} = WallyWest.cancel_job(j2.id)

        wait_until(fn ->
          WallyWest.get_job(j2.id).status == "cancelled" and WallyWest.Capacity.inflight() == 0
        end)
      end)

    assert_receive {:telemetry_event, [:wally_west, :job, :enqueue], %{count: 1},
                    %{job_id: j1_id, pipeline_id: p1_id, step: "build"}}

    assert_receive {:telemetry_event, [:wally_west, :job, :start], %{count: 1},
                    %{job_id: ^j1_id, pipeline_id: ^p1_id, step: "build"}}

    assert_receive {:telemetry_event, [:wally_west, :job, :finish],
                    %{count: 1, duration_ms: finish_ms},
                    %{
                      job_id: ^j1_id,
                      pipeline_id: ^p1_id,
                      step: "build",
                      status: "succeeded",
                      exit_code: 0
                    }}

    assert is_integer(finish_ms) and finish_ms >= 0

    assert_receive {:telemetry_event, [:wally_west, :job, :enqueue], %{count: 1},
                    %{job_id: j2_id, pipeline_id: p2_id, step: "deploy"}}

    assert_receive {:telemetry_event, [:wally_west, :job, :start], %{count: 1},
                    %{job_id: ^j2_id, pipeline_id: ^p2_id, step: "deploy"}}

    assert_receive {:telemetry_event, [:wally_west, :job, :cancel],
                    %{count: 1, duration_ms: cancel_ms},
                    %{job_id: ^j2_id, pipeline_id: ^p2_id, step: "deploy"}}

    assert is_integer(cancel_ms) and cancel_ms >= 0

    assert log_output =~ "job_id=#{j1_id}"
    assert log_output =~ "pipeline_id=#{p1_id}"
    assert log_output =~ "step=build"
    assert log_output =~ "job_id=#{j2_id}"
    assert log_output =~ "step=deploy"
  end

  def relay_telemetry(event, measurements, metadata, recipient) do
    send(recipient, {:telemetry_event, event, measurements, metadata})
  end

  defp temp_path(prefix) do
    Path.join(System.tmp_dir!(), "wally-#{prefix}-#{WallyWest.Ids.new()}")
  end

  defp read_pids(path) do
    case File.read(path) do
      {:ok, content} ->
        content
        |> String.split(~r/\s+/, trim: true)
        |> Enum.flat_map(fn token ->
          case Integer.parse(token) do
            {pid, ""} when pid > 1 -> [pid]
            _ -> []
          end
        end)
        |> Enum.uniq()

      {:error, _} ->
        []
    end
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
        flunk("condição não aconteceu a tempo")

      true ->
        Process.sleep(25)
        wait_until(fun, attempts - 1)
    end
  end
end
