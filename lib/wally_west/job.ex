defmodule WallyWest.Job do
  @moduledoc """
  Um processo supervisionado por job ativo.
  A vaga do scheduler só volta ao pool após a morte confirmada do grupo de processos do SO.
  """

  use GenServer

  def child_spec(job) do
    %{
      id: {__MODULE__, Map.fetch!(job, :id)},
      start: {__MODULE__, :start_link, [job]},
      restart: :temporary,
      shutdown: 10_000,
      type: :worker
    }
  end

  def start_link(job) do
    GenServer.start_link(__MODULE__, job)
  end

  @impl true
  def init(job) do
    Process.flag(:trap_exit, true)
    set_logger_meta(job)

    started_ms = System.monotonic_time(:millisecond)
    slot = job.scheduler_slot
    WallyWest.Proc.emit_start(job, slot)

    parent = self()

    {worker_pid, worker_ref} =
      spawn_monitor(fn ->
        set_logger_meta(job)
        outcome = safe_run_sandbox(job)
        send(parent, {:job_outcome, self(), outcome})
      end)

    state = %{
      job: job,
      slot: slot,
      started_ms: started_ms,
      worker_pid: worker_pid,
      worker_ref: worker_ref,
      released: false
    }

    {:ok, state}
  end

  @impl true
  def handle_info(
        {:job_outcome, worker_pid, raw_outcome},
        %{worker_pid: worker_pid, released: false} = state
      ) do
    Process.demonitor(state.worker_ref, [:flush])
    WallyWest.Proc.kill_by_job(state.job.id)

    outcome = reconcile_cancellation(state.job.id, raw_outcome)
    complete_and_release(state, outcome)

    {:stop, :normal, %{state | released: true, worker_pid: nil, worker_ref: nil}}
  end

  def handle_info(
        {:DOWN, ref, :process, pid, reason},
        %{worker_ref: ref, worker_pid: pid, released: false} = state
      ) do
    WallyWest.Proc.kill_by_job(state.job.id)

    raw_outcome = %{
      status: "failed",
      exit_code: nil,
      log: inspect(reason),
      error: "JOB_CRASHED",
      source_status: "failed"
    }

    outcome = reconcile_cancellation(state.job.id, raw_outcome)
    complete_and_release(state, outcome)

    {:stop, :normal, %{state | released: true, worker_pid: nil, worker_ref: nil}}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, %{released: true}), do: :ok

  def terminate(reason, %{released: false} = state) do
    WallyWest.Proc.kill_by_job(state.job.id)

    if is_reference(state.worker_ref), do: Process.demonitor(state.worker_ref, [:flush])

    if is_pid(state.worker_pid) and Process.alive?(state.worker_pid) do
      Process.exit(state.worker_pid, :kill)
    end

    fallback_outcome = %{
      status: "failed",
      exit_code: nil,
      log: "interrompido: #{inspect(reason)}",
      error: "INTERRUPTED"
    }

    outcome = reconcile_cancellation(state.job.id, fallback_outcome)
    complete_and_release(state, outcome, not shutdown_reason?(reason))
    :ok
  end

  defp shutdown_reason?(:normal), do: true
  defp shutdown_reason?(:shutdown), do: true
  defp shutdown_reason?({:shutdown, _}), do: true
  defp shutdown_reason?(_), do: false

  defp safe_run_sandbox(job) do
    WallyWest.Sandbox.run(job)
  rescue
    error ->
      %{
        status: "failed",
        exit_code: nil,
        log: Exception.message(error),
        error: "JOB_CRASHED",
        source_status: "failed"
      }
  after
    WallyWest.SecretFiles.cleanup_job(job.id)
  end

  defp reconcile_cancellation(job_id, outcome) do
    if Process.whereis(WallyWest.Queue) == nil do
      outcome
    else
      case WallyWest.Queue.get_job(job_id) do
        %{status: "cancelled", error: "SUPERSEDED_BY_NEWER_RUN"} ->
          Map.merge(outcome, %{
            status: "cancelled",
            exit_code: nil,
            error: "SUPERSEDED_BY_NEWER_RUN"
          })

        %{status: "cancelled"} ->
          Map.merge(outcome, %{status: "cancelled", exit_code: nil, error: nil})

        _ ->
          outcome
      end
    end
  end

  defp complete_and_release(
         %{job: job, slot: slot, started_ms: started_ms},
         outcome,
         notify_dispatcher? \\ true
       ) do
    duration_ms = max(System.monotonic_time(:millisecond) - started_ms, 0)

    if Process.whereis(WallyWest.Capacity) do
      WallyWest.Capacity.release(slot)
    end

    if Process.whereis(WallyWest.Queue) do
      WallyWest.Queue.finish(job.id, outcome)
    end

    if outcome.status == "cancelled" do
      WallyWest.Proc.emit_cancel(job, duration_ms, "running")
    else
      WallyWest.Proc.emit_finish(job, outcome, duration_ms)
    end

    retried? =
      notify_dispatcher? and Process.whereis(WallyWest.Queue) != nil and
        WallyWest.Retry.maybe_retry(job.id, outcome)

    if notify_dispatcher? and not retried? and Process.whereis(WallyWest.Dispatcher) do
      WallyWest.Dispatcher.step_finished(job.pipeline_id, job.trigger_id)
    end
  end

  defp set_logger_meta(job) do
    Logger.metadata(
      job_id: Map.get(job, :id),
      pipeline_id: Map.get(job, :pipeline_id),
      step: Map.get(job, :step_key)
    )
  end
end
