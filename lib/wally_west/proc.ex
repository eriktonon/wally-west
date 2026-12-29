defmodule WallyWest.Proc do
  @moduledoc """
  Execução e rastreamento supervisionado de grupos de processos do SO via `Port`.

  No Erlang/OTP 27 (`erl_child_setup`), todo filho aberto por `Port.open({:spawn_executable, ...})`
  já nasce em nova sessão/grupo (`setsid(2)` em C: `PGID == SID == os_pid`), isolado do `beam.smp`.
  Este módulo registra todos os grupos ativos, encerra toda a árvore (`kill -TERM -<pgid>` -> espera ->
  `kill -KILL -<pgid>`) em timeout, cancelamento, queda do chamador ou shutdown (`SIGTERM`), e só
  retorna após confirmar que não resta processo vivo no grupo.
  """

  use GenServer
  require Logger

  @default_grace_ms 3_000
  @default_poll_ms 100
  @kill_poll_step_ms 20
  @post_kill_wait_ms 1_000

  # --- Public API ---

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  def active_groups do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, :active_groups)
    else
      []
    end
  end

  def cancel_job(job_id) when is_binary(job_id) do
    if Process.whereis(__MODULE__) do
      GenServer.cast(__MODULE__, {:cancel_job, job_id})
    end

    :ok
  end

  def cancel_job(_), do: :ok

  def kill_by_job(job_id, grace_ms \\ default_grace_ms())

  def kill_by_job(job_id, grace_ms) when is_binary(job_id) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:kill_by_job, job_id, grace_ms}, grace_ms + 5_000)
    else
      :ok
    end
  end

  def kill_by_job(_, _grace_ms), do: :ok

  @doc """
  Executa `bin` com `args` num grupo de processos próprio e bloqueia até o `exit_status`
  da porta e a confirmação de término do grupo.

  Retorna:
    * `{:ok, output, exit_code}`
    * `{:timeout, partial_output, 124}`
    * `{:cancelled, partial_output}`
    * `{:error, reason_binary}`
  """
  def run(bin, args, opts \\ []) when is_binary(bin) and is_list(args) and is_list(opts) do
    env = Keyword.get(opts, :env, [])
    workdir = Keyword.get(opts, :cd)
    timeout_ms = resolve_timeout_ms(opts)
    grace_ms = Keyword.get(opts, :grace_ms, default_grace_ms())
    poll_ms = Keyword.get(opts, :poll_ms, @default_poll_ms)
    job_id = Keyword.get(opts, :job_id)
    cancel_check = Keyword.get(opts, :cancel_check, fn -> job_cancelled?(job_id) end)
    on_output = Keyword.get(opts, :on_output)

    if cancel_check.() do
      {:cancelled, ""}
    else
      case resolve_executable(bin) do
        {:error, _} = err ->
          err

        {:ok, exec_path} ->
          execute_port(
            exec_path,
            args,
            env,
            workdir,
            timeout_ms,
            grace_ms,
            poll_ms,
            job_id,
            cancel_check,
            on_output
          )
      end
    end
  end

  # --- Telemetry & Structured Logging Helpers ---

  def emit_enqueue(%{id: job_id, pipeline_id: pipeline_id} = job) do
    step = Map.get(job, :step_key)
    trigger_id = Map.get(job, :trigger_id)
    status = Map.get(job, :status)

    Logger.info("job enqueued",
      job_id: job_id,
      pipeline_id: pipeline_id,
      step: step,
      status: status
    )

    :telemetry.execute(
      [:wally_west, :job, :enqueue],
      %{count: 1},
      %{
        job_id: job_id,
        pipeline_id: pipeline_id,
        trigger_id: trigger_id,
        step: step,
        status: status
      }
    )
  end

  def emit_start(%{id: job_id, pipeline_id: pipeline_id} = job, slot) do
    step = Map.get(job, :step_key)
    trigger_id = Map.get(job, :trigger_id)

    Logger.info("job started",
      job_id: job_id,
      pipeline_id: pipeline_id,
      step: step,
      scheduler_slot: slot
    )

    :telemetry.execute(
      [:wally_west, :job, :start],
      %{count: 1},
      %{
        job_id: job_id,
        pipeline_id: pipeline_id,
        trigger_id: trigger_id,
        step: step,
        scheduler_slot: slot
      }
    )
  end

  def emit_finish(%{id: job_id, pipeline_id: pipeline_id} = job, outcome, duration_ms) do
    step = Map.get(job, :step_key)
    trigger_id = Map.get(job, :trigger_id)
    status = Map.get(outcome, :status)
    exit_code = Map.get(outcome, :exit_code)
    error = Map.get(outcome, :error)

    Logger.info("job finished",
      job_id: job_id,
      pipeline_id: pipeline_id,
      step: step,
      status: status,
      exit_code: exit_code,
      duration_ms: duration_ms
    )

    :telemetry.execute(
      [:wally_west, :job, :finish],
      %{count: 1, duration_ms: duration_ms},
      %{
        job_id: job_id,
        pipeline_id: pipeline_id,
        trigger_id: trigger_id,
        step: step,
        status: status,
        exit_code: exit_code,
        error: error
      }
    )
  end

  def emit_cancel(
        %{id: job_id, pipeline_id: pipeline_id} = job,
        duration_ms,
        previous_status \\ "running"
      ) do
    step = Map.get(job, :step_key)
    trigger_id = Map.get(job, :trigger_id)

    Logger.info("job cancelled",
      job_id: job_id,
      pipeline_id: pipeline_id,
      step: step,
      previous_status: previous_status,
      duration_ms: duration_ms
    )

    :telemetry.execute(
      [:wally_west, :job, :cancel],
      %{count: 1, duration_ms: duration_ms},
      %{
        job_id: job_id,
        pipeline_id: pipeline_id,
        trigger_id: trigger_id,
        step: step,
        previous_status: previous_status
      }
    )
  end

  def notify_cancel(%{id: job_id} = job, status) when status in ["queued", "waiting_approval"] do
    cancel_job(job_id)
    emit_cancel(job, 0, status)
  end

  def notify_cancel(%{id: job_id}, _running_status) do
    cancel_job(job_id)
  end

  # --- OS Process Inspection ---

  def pid_alive?(pid) when is_integer(pid) and pid > 0 do
    case File.read("/proc/#{pid}/stat") do
      {:ok, stat} ->
        case parse_proc_stat(stat) do
          {:ok, state, _pgrp} -> state not in ["Z", "X", "x"]
          :error -> false
        end

      {:error, _} ->
        if File.dir?("/proc") do
          false
        else
          match?(
            {_, 0},
            System.cmd("kill", ["-0", Integer.to_string(pid)], stderr_to_stdout: true)
          )
        end
    end
  end

  def pid_alive?(_), do: false

  def group_alive?(pgid) when is_integer(pgid) and pgid > 1 do
    case File.ls("/proc") do
      {:ok, entries} ->
        Enum.any?(entries, fn entry ->
          case Integer.parse(entry) do
            {pid, ""} -> proc_in_alive_group?(pid, pgid)
            _ -> false
          end
        end)

      {:error, _} ->
        match?({_, 0}, System.cmd("kill", ["-0", "-#{pgid}"], stderr_to_stdout: true))
    end
  end

  def group_alive?(_), do: false

  def resolve_pgid(os_pid) when is_integer(os_pid) and os_pid > 1 do
    do_resolve_pgid(os_pid, beam_os_pid(), beam_os_pgid(), 10)
  end

  def resolve_pgid(_), do: nil

  defp do_resolve_pgid(os_pid, beam_pid, beam_pgrp, retries) do
    if os_pid <= 1 or os_pid in [beam_pid, beam_pgrp] do
      nil
    else
      case File.read("/proc/#{os_pid}/stat") do
        {:ok, stat} ->
          case parse_proc_stat_full(stat) do
            {:ok, _state, ppid, pgrp}
            when pgrp == ppid and pgrp != os_pid and retries > 0 ->
              Process.sleep(1)
              do_resolve_pgid(os_pid, beam_pid, beam_pgrp, retries - 1)

            {:ok, _state, ppid, pgrp}
            when is_integer(pgrp) and pgrp > 1 and pgrp not in [beam_pid, beam_pgrp, ppid] ->
              pgrp

            _ ->
              nil
          end

        {:error, _} ->
          if os_pid > 1 and os_pid not in [beam_pid, beam_pgrp], do: os_pid, else: nil
      end
    end
  end

  def parse_proc_stat(stat) when is_binary(stat) do
    case parse_proc_stat_full(stat) do
      {:ok, state, _ppid, pgrp} -> {:ok, state, pgrp}
      :error -> :error
    end
  end

  def parse_proc_stat_full(stat) when is_binary(stat) do
    case :binary.matches(stat, ") ") do
      [] ->
        :error

      matches ->
        {pos, 2} = List.last(matches)
        rest = binary_part(stat, pos + 2, byte_size(stat) - pos - 2)

        case String.split(rest, " ", parts: 5) do
          [state, ppid_str, pgrp_str | _] ->
            with {ppid, ""} <- Integer.parse(ppid_str),
                 {pgrp, ""} <- Integer.parse(pgrp_str) do
              {:ok, state, ppid, pgrp}
            else
              _ -> :error
            end

          _ ->
            :error
        end
    end
  end

  # --- GenServer Callbacks ---

  @impl true
  def init(:ok) do
    Process.flag(:trap_exit, true)
    {:ok, %{active: %{}}}
  end

  @impl true
  def handle_call({:register, ref, entry}, _from, state) do
    mon_ref = Process.monitor(entry.owner)
    stored = Map.put(entry, :mon_ref, mon_ref)
    {:reply, :ok, %{state | active: Map.put(state.active, ref, stored)}}
  end

  def handle_call({:unregister, ref}, _from, state) do
    case Map.pop(state.active, ref) do
      {nil, _} ->
        {:reply, :ok, state}

      {entry, next_active} ->
        Process.demonitor(entry.mon_ref, [:flush])
        {:reply, :ok, %{state | active: next_active}}
    end
  end

  def handle_call(:active_groups, _from, state) do
    groups =
      state.active
      |> Map.values()
      |> Enum.map(&Map.take(&1, [:pgid, :os_pid, :job_id, :owner]))

    {:reply, groups, state}
  end

  def handle_call({:kill_by_job, job_id, grace_ms}, _from, state) do
    {matching, remaining} =
      Enum.split_with(state.active, fn {_ref, entry} -> entry.job_id == job_id end)

    Enum.each(matching, fn {_ref, entry} ->
      Process.demonitor(entry.mon_ref, [:flush])
      send(entry.owner, {:proc_cancel, entry.ref})
      kill_and_await_group(entry.pgid, entry.os_pid, grace_ms)
    end)

    {:reply, :ok, %{state | active: Map.new(remaining)}}
  end

  @impl true
  def handle_cast({:cancel_job, job_id}, state) do
    Enum.each(state.active, fn {ref, entry} ->
      if entry.job_id == job_id do
        send(entry.owner, {:proc_cancel, ref})
      end
    end)

    {:noreply, state}
  end

  @impl true
  def handle_info({:DOWN, mon_ref, :process, _pid, _reason}, state) do
    case Enum.find(state.active, fn {_ref, entry} -> entry.mon_ref == mon_ref end) do
      {ref, entry} ->
        kill_and_await_group(entry.pgid, entry.os_pid, min(entry.grace_ms, 1_000))
        {:noreply, %{state | active: Map.delete(state.active, ref)}}

      nil ->
        {:noreply, state}
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    entries = Map.values(state.active)

    if entries != [] do
      grace_ms =
        entries
        |> Enum.map(& &1.grace_ms)
        |> Enum.max(fn -> @default_grace_ms end)
        |> min(@default_grace_ms)

      Enum.each(entries, fn entry ->
        Process.demonitor(entry.mon_ref, [:flush])
        signal_group(entry.pgid, entry.os_pid, "-TERM")
      end)

      deadline = System.monotonic_time(:millisecond) + grace_ms
      await_entries_dead(entries, deadline)

      survivors = Enum.filter(entries, &entry_alive?/1)

      if survivors != [] do
        Enum.each(survivors, fn entry ->
          signal_group(entry.pgid, entry.os_pid, "-KILL")
        end)

        await_entries_dead(survivors, System.monotonic_time(:millisecond) + @post_kill_wait_ms)
      end

      mark_interrupted_jobs(entries)
    end

    :ok
  end

  # --- Port Execution Internals ---

  defp execute_port(
         exec_path,
         args,
         env,
         workdir,
         timeout_ms,
         grace_ms,
         poll_ms,
         job_id,
         cancel_check,
         on_output
       ) do
    port_opts =
      [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        :hide,
        args: Enum.map(args, &to_string/1),
        env: encode_port_env(env)
      ]
      |> maybe_put_cd(workdir)

    port = Port.open({:spawn_executable, exec_path}, port_opts)
    os_pid = port_os_pid(port)
    pgid = resolve_pgid(os_pid)
    ref = make_ref()

    register_active(ref, %{
      ref: ref,
      pgid: pgid,
      os_pid: os_pid,
      job_id: job_id,
      owner: self(),
      grace_ms: grace_ms
    })

    now = System.monotonic_time(:millisecond)
    deadline_ms = now + timeout_ms
    cb = if is_function(on_output, 1), do: on_output, else: nil

    stream = %{
      on_output: cb,
      total: 0,
      complete: 0,
      flushed: 0,
      next_emit_ms: now
    }

    try do
      collect_loop(
        port,
        ref,
        pgid,
        os_pid,
        deadline_ms,
        poll_ms,
        grace_ms,
        cancel_check,
        now + poll_ms,
        [],
        stream
      )
    after
      unregister_active(ref)

      if group_alive?(pgid) or pid_alive?(os_pid) do
        kill_and_await_group(pgid, os_pid, min(grace_ms, 1_000))
      end

      safe_close_port(port)
    end
  rescue
    error -> {:error, Exception.message(error)}
  end

  defp collect_loop(
         port,
         ref,
         pgid,
         os_pid,
         deadline_ms,
         poll_ms,
         grace_ms,
         cancel_check,
         next_check_ms,
         chunks,
         stream
       ) do
    now = System.monotonic_time(:millisecond)

    cond do
      cancel_check.() ->
        abort_port(port, pgid, os_pid, grace_ms, chunks, :cancelled)

      now >= deadline_ms ->
        abort_port(port, pgid, os_pid, grace_ms, chunks, :timeout)

      true ->
        wait_ms = min(deadline_ms - now, poll_ms) |> max(1)

        receive do
          {:proc_cancel, ^ref} ->
            abort_port(port, pgid, os_pid, grace_ms, chunks, :cancelled)

          {^port, {:data, chunk}} ->
            next_chunks = [chunk | chunks]
            t = System.monotonic_time(:millisecond)
            next_stream = stream |> advance_stream(chunk) |> maybe_emit_stream(next_chunks, t)

            cond do
              t >= deadline_ms ->
                abort_port(port, pgid, os_pid, grace_ms, next_chunks, :timeout)

              t >= next_check_ms ->
                if cancel_check.() do
                  abort_port(port, pgid, os_pid, grace_ms, next_chunks, :cancelled)
                else
                  collect_loop(
                    port,
                    ref,
                    pgid,
                    os_pid,
                    deadline_ms,
                    poll_ms,
                    grace_ms,
                    cancel_check,
                    t + poll_ms,
                    next_chunks,
                    next_stream
                  )
                end

              true ->
                collect_loop(
                  port,
                  ref,
                  pgid,
                  os_pid,
                  deadline_ms,
                  poll_ms,
                  grace_ms,
                  cancel_check,
                  next_check_ms,
                  next_chunks,
                  next_stream
                )
            end

          {^port, {:exit_status, status}} ->
            final_chunks = drain_port_data(port, chunks)

            if group_alive?(pgid) do
              kill_and_await_group(pgid, os_pid, min(grace_ms, 500))
            end

            {:ok, chunks_to_binary(final_chunks), status}
        after
          wait_ms ->
            t = System.monotonic_time(:millisecond)
            next_stream = maybe_emit_stream(stream, chunks, t)

            collect_loop(
              port,
              ref,
              pgid,
              os_pid,
              deadline_ms,
              poll_ms,
              grace_ms,
              cancel_check,
              t + poll_ms,
              chunks,
              next_stream
            )
        end
    end
  end

  defp advance_stream(%{on_output: nil} = stream, _chunk), do: stream

  defp advance_stream(%{total: total} = stream, chunk) when is_binary(chunk) do
    next_total = total + byte_size(chunk)

    next_complete =
      case :binary.matches(chunk, "\n") do
        [] ->
          stream.complete

        matches ->
          {pos, 1} = List.last(matches)
          total + pos + 1
      end

    %{stream | total: next_total, complete: next_complete}
  end

  defp maybe_emit_stream(
         %{
           on_output: on_output,
           complete: complete,
           flushed: flushed,
           next_emit_ms: next_emit_ms
         } = stream,
         chunks,
         now
       )
       when is_function(on_output, 1) and complete > flushed and now >= next_emit_ms do
    bin = chunks_to_binary(chunks)
    prefix = binary_part(bin, 0, complete)

    try do
      on_output.(prefix)
    rescue
      _ -> :ok
    end

    %{stream | flushed: complete, next_emit_ms: now + 20}
  end

  defp maybe_emit_stream(stream, _chunks, _now), do: stream

  defp abort_port(port, pgid, os_pid, grace_ms, chunks, reason) do
    signal_group(pgid, os_pid, "-TERM")
    grace_deadline = System.monotonic_time(:millisecond) + grace_ms
    {chunks, exited?} = await_port_and_group(port, pgid, os_pid, grace_deadline, chunks, false)

    chunks =
      if not exited? or entry_alive?(%{pgid: pgid, os_pid: os_pid}) do
        signal_group(pgid, os_pid, "-KILL")
        kill_deadline = System.monotonic_time(:millisecond) + @post_kill_wait_ms

        {after_kill_chunks, _} =
          await_port_and_group(port, pgid, os_pid, kill_deadline, chunks, exited?)

        after_kill_chunks
      else
        chunks
      end

    safe_close_port(port)
    final_chunks = drain_port_data(port, chunks)
    output = chunks_to_binary(final_chunks)

    case reason do
      :timeout -> {:timeout, output, 124}
      :cancelled -> {:cancelled, output}
    end
  end

  defp await_port_and_group(port, pgid, os_pid, deadline_ms, chunks, port_exited?) do
    alive? = entry_alive?(%{pgid: pgid, os_pid: os_pid})
    now = System.monotonic_time(:millisecond)

    cond do
      not alive? and (port_exited? or Port.info(port) == nil) ->
        {chunks, true}

      now >= deadline_ms ->
        {chunks, port_exited?}

      true ->
        step_ms = min(deadline_ms - now, @kill_poll_step_ms) |> max(1)

        receive do
          {^port, {:data, chunk}} ->
            await_port_and_group(port, pgid, os_pid, deadline_ms, [chunk | chunks], port_exited?)

          {^port, {:exit_status, _status}} ->
            await_port_and_group(port, pgid, os_pid, deadline_ms, chunks, true)
        after
          step_ms ->
            await_port_and_group(port, pgid, os_pid, deadline_ms, chunks, port_exited?)
        end
    end
  end

  defp kill_and_await_group(pgid, os_pid, grace_ms) do
    if entry_alive?(%{pgid: pgid, os_pid: os_pid}) do
      signal_group(pgid, os_pid, "-TERM")

      await_entries_dead(
        [%{pgid: pgid, os_pid: os_pid}],
        System.monotonic_time(:millisecond) + grace_ms
      )

      if entry_alive?(%{pgid: pgid, os_pid: os_pid}) do
        signal_group(pgid, os_pid, "-KILL")

        await_entries_dead(
          [%{pgid: pgid, os_pid: os_pid}],
          System.monotonic_time(:millisecond) + @post_kill_wait_ms
        )
      end
    end

    :ok
  end

  defp await_entries_dead(entries, deadline_ms) do
    if Enum.any?(entries, &entry_alive?/1) and System.monotonic_time(:millisecond) < deadline_ms do
      Process.sleep(@kill_poll_step_ms)
      await_entries_dead(entries, deadline_ms)
    else
      :ok
    end
  end

  defp entry_alive?(%{pgid: pgid, os_pid: os_pid}) do
    group_alive?(pgid) or pid_alive?(os_pid)
  end

  defp signal_group(pgid, os_pid, sig) do
    beam_pid = beam_os_pid()
    beam_pgrp = beam_os_pgid()

    cond do
      is_integer(pgid) and pgid > 1 and pgid not in [beam_pid, beam_pgrp] and group_alive?(pgid) ->
        case System.cmd("kill", [sig, "-#{pgid}"], stderr_to_stdout: true) do
          {_, 0} -> :ok
          _ -> maybe_helper_kill(sig, pgid)
        end

      is_integer(os_pid) and os_pid > 1 and os_pid not in [beam_pid, beam_pgrp] and
          pid_alive?(os_pid) ->
        case System.cmd("kill", [sig, Integer.to_string(os_pid)], stderr_to_stdout: true) do
          {_, 0} -> :ok
          _ -> maybe_helper_kill(sig, os_pid)
        end

      true ->
        :ok
    end
  rescue
    _ -> :ok
  end

  defp maybe_helper_kill(sig, target_id)
       when sig in ["-TERM", "-KILL"] and is_integer(target_id) and target_id > 1 do
    helper = step_helper_path()

    if executable_file?(helper) do
      _ = System.cmd(helper, ["kill", sig, Integer.to_string(target_id)], stderr_to_stdout: true)
    end

    :ok
  end

  defp maybe_helper_kill(_, _), do: :ok

  def step_helper_path do
    Application.get_env(:wally_west, :step_helper_path, "/usr/local/bin/wally-step-helper")
  end

  def executable_file?(path) when is_binary(path) do
    case File.stat(path) do
      {:ok, %File.Stat{type: :regular, mode: mode}} ->
        Bitwise.band(mode, 0o111) != 0

      _ ->
        false
    end
  end

  def executable_file?(_), do: false

  defp mark_interrupted_jobs(entries) do
    if Process.whereis(WallyWest.Queue) do
      entries
      |> Enum.map(& &1.job_id)
      |> Enum.filter(&is_binary/1)
      |> Enum.uniq()
      |> Enum.each(fn job_id ->
        try do
          case WallyWest.Queue.get_job(job_id) do
            %{status: "running"} = job ->
              outcome = %{
                status: "failed",
                exit_code: nil,
                error: "INTERRUPTED",
                log: "interrompido: shutdown do motor"
              }

              WallyWest.Queue.finish(job_id, outcome)
              emit_finish(job, outcome, 0)

            _ ->
              :ok
          end
        catch
          _, _ -> :ok
        end
      end)
    end
  end

  defp register_active(ref, %{os_pid: os_pid} = entry) when is_integer(os_pid) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:register, ref, entry})
    else
      :ok
    end
  end

  defp register_active(_ref, _entry), do: :ok

  defp unregister_active(ref) do
    if Process.whereis(__MODULE__) do
      try do
        GenServer.call(__MODULE__, {:unregister, ref})
      catch
        _, _ -> :ok
      end
    else
      :ok
    end
  end

  defp proc_in_alive_group?(pid, target_pgid) do
    case File.read("/proc/#{pid}/stat") do
      {:ok, stat} ->
        case parse_proc_stat(stat) do
          {:ok, state, pgrp} -> pgrp == target_pgid and state not in ["Z", "X", "x"]
          :error -> false
        end

      {:error, _} ->
        false
    end
  end

  defp drain_port_data(port, chunks) do
    receive do
      {^port, {:data, chunk}} -> drain_port_data(port, [chunk | chunks])
    after
      0 -> chunks
    end
  end

  defp safe_close_port(port) do
    if Port.info(port) != nil do
      Port.close(port)
    end
  catch
    _, _ -> :ok
  end

  defp port_os_pid(port) do
    case Port.info(port, :os_pid) do
      {:os_pid, pid} when is_integer(pid) -> pid
      _ -> nil
    end
  end

  defp beam_os_pid do
    case Integer.parse(List.to_string(:os.getpid())) do
      {pid, ""} -> pid
      _ -> -1
    end
  end

  defp beam_os_pgid do
    case File.read("/proc/self/stat") do
      {:ok, stat} ->
        case parse_proc_stat_full(stat) do
          {:ok, _state, _ppid, pgrp} -> pgrp
          :error -> -1
        end

      {:error, _} ->
        -1
    end
  end

  defp resolve_executable(bin) do
    path =
      if String.contains?(bin, "/") do
        if File.regular?(bin), do: bin, else: nil
      else
        System.find_executable(bin)
      end

    if is_binary(path) do
      {:ok, path}
    else
      {:error, "executable not found: #{bin}"}
    end
  end

  defp encode_port_env(env) when is_list(env) do
    env
    |> Enum.reduce(%{}, fn
      {key, nil}, acc ->
        Map.put(acc, to_string(key), false)

      {key, false}, acc ->
        Map.put(acc, to_string(key), false)

      {key, val}, acc ->
        Map.put(acc, to_string(key), to_string(val))
    end)
    |> Enum.map(fn
      {key, false} ->
        {clean_charlist(key), false}

      {key, val} ->
        {clean_charlist(key), clean_charlist(val)}
    end)
  end

  defp clean_charlist(str) do
    str
    |> String.replace(<<0>>, "")
    |> String.to_charlist()
  end

  defp maybe_put_cd(opts, workdir) when is_binary(workdir) and workdir != "" do
    Keyword.put(opts, :cd, workdir)
  end

  defp maybe_put_cd(opts, _), do: opts

  defp resolve_timeout_ms(opts) do
    case Keyword.get(opts, :timeout_ms) do
      ms when is_integer(ms) and ms > 0 ->
        ms

      _ ->
        seconds = Keyword.get(opts, :timeout_seconds, 60)
        max(seconds * 1_000, 1)
    end
  end

  defp default_grace_ms do
    Application.get_env(:wally_west, :kill_grace_ms, @default_grace_ms)
  end

  defp job_cancelled?(nil), do: false

  defp job_cancelled?(job_id) do
    if Process.whereis(WallyWest.Queue) do
      match?(%{status: "cancelled"}, WallyWest.Queue.get_job(job_id))
    else
      false
    end
  end

  defp chunks_to_binary(chunks) do
    chunks
    |> Enum.reverse()
    |> IO.iodata_to_binary()
  end
end
