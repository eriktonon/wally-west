defmodule WallyWest.Queue do
  @moduledoc """
  Fila viva em ETS com índices secundários `O(1)` / `O(log N)` (`:wally_ready_jobs_ets`,
  `:wally_trigger_jobs_ets`, `:wally_running_runner_jobs_ets`) e persistência dual-mode:
  `:dets` (zero-config single-binary) ou `:postgres` (Cluster HA Active-Active stateless
  com `FOR UPDATE SKIP LOCKED` + `WallyWest.PubSub` live-log ring buffer).
  """

  use GenServer

  @table :wally_west_ets
  @pipeline_runs_table :wally_pipeline_runs_ets
  @ready_jobs_table :wally_ready_jobs_ets
  @trigger_jobs_table :wally_trigger_jobs_ets
  @running_runner_jobs_table :wally_running_runner_jobs_ets
  @running_workspace_jobs_table :wally_running_workspace_jobs_ets
  @total_runs_counter_key {:wally_west, :total_runs_dispatched_counter}
  @schema_version 1
  @default_max_log_bytes 1_048_576
  @default_log_flush_ms 500
  @default_retention_runs 200
  @truncation_marker "\n[log truncado]"

  # --- Public API ---

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  def reload_cache_from_storage, do: :ok

  def reset do
    if WallyWest.Storage.postgres?() do
      pg_reset()
    else
      GenServer.call(__MODULE__, :reset)
    end
  end

  def put_pipeline(pipeline) do
    if WallyWest.Storage.postgres?() do
      pg_put_pipeline(pipeline)
    else
      GenServer.call(__MODULE__, {:put_pipeline, pipeline})
    end
  end

  def get_pipeline(id) do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.get_pipeline(id)
    else
      GenServer.call(__MODULE__, {:get, {:pipeline, id}})
    end
  end

  def list_pipelines do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.list_pipelines()
    else
      GenServer.call(__MODULE__, {:list, :pipeline})
    end
  end

  def insert_trigger(pipeline_id, attrs) do
    if WallyWest.Storage.postgres?() do
      pg_insert_trigger(pipeline_id, attrs)
    else
      GenServer.call(__MODULE__, {:insert_trigger, pipeline_id, attrs})
    end
  end

  def list_triggers do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.list_triggers()
    else
      GenServer.call(__MODULE__, {:list, :trigger})
    end
  end

  def enqueue(pipeline, trigger, step, opts \\ [])

  def enqueue(pipeline, trigger, step, opts) when is_list(opts) do
    if WallyWest.Storage.postgres?() do
      pg_enqueue(pipeline, trigger, step, opts)
    else
      GenServer.call(__MODULE__, {:enqueue, pipeline, trigger, step, opts})
    end
  end

  def enqueue_dispatched(pipeline_id, trigger_id, step) do
    if WallyWest.Storage.postgres?() do
      pg_enqueue_dispatched(pipeline_id, trigger_id, step)
    else
      GenServer.call(__MODULE__, {:enqueue_dispatched, pipeline_id, trigger_id, step})
    end
  end

  def enqueue_skipped(pipeline_id, trigger_id, step, reason \\ nil) do
    if WallyWest.Storage.postgres?() do
      pg_enqueue_skipped(pipeline_id, trigger_id, step, reason)
    else
      GenServer.call(__MODULE__, {:enqueue_skipped, pipeline_id, trigger_id, step, reason})
    end
  end

  def has_queued? do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.has_queued?()
    else
      GenServer.call(__MODULE__, :has_queued)
    end
  end

  def has_queued_for?(runner_tags) when is_list(runner_tags) do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.has_queued_for?(runner_tags)
    else
      has_queued_for_ets?(runner_tags)
    end
  end

  def count_running_for_runner(runner_id) when is_binary(runner_id) do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.count_running_for_runner(runner_id)
    else
      if :ets.whereis(@running_runner_jobs_table) != :undefined do
        length(:ets.lookup(@running_runner_jobs_table, runner_id))
      else
        0
      end
    end
  rescue
    ArgumentError -> 0
  end

  def count_running_for_runner(_), do: 0

  @spec queued_demand_by_tags() :: [%{runs_on: [String.t()], queued: non_neg_integer()}]
  def queued_demand_by_tags do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.queued_demand_by_tags()
    else
      queued_demand_by_tags_ets()
    end
  end

  def effective_runs_on(pipeline, step) do
    step_tags =
      case step do
        %{} -> Map.get(step, :runs_on) || Map.get(step, "runs_on") || []
        _ -> []
      end

    if is_list(step_tags) and step_tags != [] do
      step_tags
    else
      case pipeline do
        %{} -> Map.get(pipeline, :runs_on) || Map.get(pipeline, "runs_on") || []
        _ -> []
      end
    end
  end

  def list_jobs do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.list_jobs()
    else
      GenServer.call(__MODULE__, {:list, :job})
    end
  end

  def list_jobs_for_trigger(trigger_id) when is_binary(trigger_id) and trigger_id != "" do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.list_jobs_for_trigger(trigger_id)
    else
      lookup_jobs_for_trigger_ets(@table, trigger_id)
    end
  end

  def list_jobs_for_trigger(_), do: []

  def get_job(id) do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.get_job(id)
    else
      GenServer.call(__MODULE__, {:get, {:job, id}})
    end
  end

  def claim_next do
    if WallyWest.Storage.postgres?() do
      pg_claim_next()
    else
      GenServer.call(__MODULE__, :claim_next)
    end
  end

  def claim_next_local(local_runner, slot) do
    if WallyWest.Storage.postgres?() do
      pg_claim_next_local(local_runner, slot)
    else
      GenServer.call(__MODULE__, {:claim_next_local, local_runner, slot})
    end
  end

  def claim_for_runner(runner_rec, slot_index, lease_ttl_ms) do
    if WallyWest.Storage.postgres?() do
      pg_claim_for_runner(runner_rec, slot_index, lease_ttl_ms)
    else
      GenServer.call(__MODULE__, {:claim_for_runner, runner_rec, slot_index, lease_ttl_ms})
    end
  end

  def verify_lease(lease_id, runner_id, lease_epoch \\ nil) do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.verify_lease(lease_id, runner_id, lease_epoch)
    else
      GenServer.call(__MODULE__, {:verify_lease, lease_id, runner_id, lease_epoch})
    end
  end

  def renew_runner_leases(runner_id, active_leases, lease_ttl_ms) do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.renew_runner_leases(runner_id, active_leases, lease_ttl_ms)
    else
      GenServer.call(__MODULE__, {:renew_runner_leases, runner_id, active_leases, lease_ttl_ms})
    end
  end

  def append_lease_log(lease_id, runner_id, lease_epoch, chunk) do
    if WallyWest.Storage.postgres?() do
      pg_append_lease_log(lease_id, runner_id, lease_epoch, chunk)
    else
      GenServer.call(__MODULE__, {:append_lease_log, lease_id, runner_id, lease_epoch, chunk})
    end
  end

  def finish_lease(lease_id, runner_id, lease_epoch, outcome) do
    if WallyWest.Storage.postgres?() do
      pg_finish_lease(lease_id, runner_id, lease_epoch, outcome)
    else
      GenServer.call(__MODULE__, {:finish_lease, lease_id, runner_id, lease_epoch, outcome})
    end
  end

  def expire_due_leases(now_ms \\ System.system_time(:millisecond)) do
    if WallyWest.Storage.postgres?() do
      pg_expire_due_leases(now_ms)
    else
      GenServer.call(__MODULE__, {:expire_due_leases, now_ms})
    end
  end

  def attach_slot(id, slot) do
    if WallyWest.Storage.postgres?() do
      pg_attach_slot(id, slot)
    else
      GenServer.call(__MODULE__, {:attach_slot, id, slot})
    end
  end

  def finish(id, outcome) do
    if WallyWest.Storage.postgres?() do
      pg_finish(id, outcome)
    else
      GenServer.call(__MODULE__, {:finish, id, outcome})
    end
  end

  def finish_job(id, outcome), do: finish(id, outcome)

  def append_log(id, log) do
    if WallyWest.Storage.postgres?() do
      pg_append_log(id, log)
    else
      GenServer.call(__MODULE__, {:append_log, id, log})
    end
  end

  def flush do
    if WallyWest.Storage.postgres?() do
      :ok
    else
      GenServer.call(__MODULE__, :flush)
    end
  end

  def prune_retention(now \\ DateTime.utc_now()) do
    if WallyWest.Storage.postgres?() do
      {:ok, pg_prune_retention(now, MapSet.new())}
    else
      GenServer.call(__MODULE__, {:prune_retention, now})
    end
  end

  def snapshot(dest_path) do
    if WallyWest.Storage.postgres?() do
      {:error, :store_not_open}
    else
      GenServer.call(__MODULE__, {:snapshot, dest_path})
    end
  end

  def restore(src_path) do
    if WallyWest.Storage.postgres?() do
      {:error, :store_not_open}
    else
      GenServer.call(__MODULE__, {:restore, src_path})
    end
  end

  @doc """
  Milissegundos entre `finished_at` e `started_at`.
  Sem os dois instantes, devolve nil. Não estima.
  """
  def duration_ms(%{started_at: %DateTime{} = started, finished_at: %DateTime{} = finished}) do
    DateTime.diff(finished, started, :millisecond)
  end

  def duration_ms(_job), do: nil

  def due_schedules(now) do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.due_schedules(DateTime.utc_now())
    else
      GenServer.call(__MODULE__, {:due_schedules, now})
    end
  end

  def spawn_occurrence(rule), do: spawn_occurrence(rule, %{})

  def spawn_occurrence(rule, env) when is_map(env) and not is_struct(env),
    do: spawn_occurrence(rule, env, nil)

  def spawn_occurrence(rule, env, steps)
      when is_map(env) and not is_struct(env) and (is_nil(steps) or is_list(steps)) do
    if WallyWest.Storage.postgres?() do
      pg_spawn_occurrence(rule, env, steps)
    else
      GenServer.call(__MODULE__, {:spawn_occurrence, rule, env, steps})
    end
  end

  def bump_schedule(rule, now) do
    if WallyWest.Storage.postgres?() do
      pg_bump_schedule(rule)
    else
      GenServer.call(__MODULE__, {:bump_schedule, rule, now})
    end
  end

  def force_due(id) do
    if WallyWest.Storage.postgres?() do
      pg_force_due(id)
    else
      GenServer.call(__MODULE__, {:force_due, id})
    end
  end

  def cancel(id, reason \\ nil)

  def cancel(id, reason) when is_binary(id) and (is_nil(reason) or is_binary(reason)) do
    if WallyWest.Storage.postgres?() do
      pg_cancel(id, reason)
    else
      GenServer.call(__MODULE__, {:cancel, id, reason})
    end
  end

  def set_concurrency_gate(id, gate)
      when is_binary(id) and gate in [nil, "held", "superseded"] do
    if WallyWest.Storage.postgres?() do
      pg_set_concurrency_gate(id, gate)
    else
      GenServer.call(__MODULE__, {:set_concurrency_gate, id, gate})
    end
  end

  def mark_downstream_fired(id) when is_binary(id) do
    if WallyWest.Storage.postgres?() do
      pg_mark_downstream_fired(id)
    else
      GenServer.call(__MODULE__, {:mark_downstream_fired, id})
    end
  end

  def append_trigger_steps(trigger_id, child_steps)
      when is_binary(trigger_id) and is_list(child_steps) do
    if WallyWest.Storage.postgres?() do
      pg_append_trigger_steps(trigger_id, child_steps)
    else
      GenServer.call(__MODULE__, {:append_trigger_steps, trigger_id, child_steps})
    end
  end

  def approve(id, audit \\ %{}) do
    if WallyWest.Storage.postgres?() do
      pg_approve(id, audit)
    else
      GenServer.call(__MODULE__, {:approve, id, audit})
    end
  end

  def reject(id, audit \\ %{}) do
    if WallyWest.Storage.postgres?() do
      pg_reject(id, audit)
    else
      GenServer.call(__MODULE__, {:reject, id, audit})
    end
  end

  def expire_due_gates(now \\ WallyWest.Clock.utc_now()) do
    if WallyWest.Storage.postgres?() do
      pg_expire_due_gates(now)
    else
      GenServer.call(__MODULE__, {:expire_due_gates, now})
    end
  end

  def supersede(id) do
    if WallyWest.Storage.postgres?() do
      pg_supersede(id)
    else
      GenServer.call(__MODULE__, {:supersede, id})
    end
  end

  def get_trigger(id) do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.get_trigger(id)
    else
      GenServer.call(__MODULE__, {:get, {:trigger, id}})
    end
  end

  def replace_pipeline(id, attrs) do
    if WallyWest.Storage.postgres?() do
      pg_replace_pipeline(id, attrs)
    else
      GenServer.call(__MODULE__, {:replace_pipeline, id, attrs})
    end
  end

  def upsert_gitops_pipeline(id, attrs) do
    if WallyWest.Storage.postgres?() do
      pg_upsert_gitops_pipeline(id, attrs)
    else
      GenServer.call(__MODULE__, {:upsert_gitops_pipeline, id, attrs})
    end
  end

  def gitops_authorized_upstream(pipeline_id) when is_binary(pipeline_id) do
    if WallyWest.Storage.postgres?() do
      case WallyWest.Storage.Postgres.get_meta({:gitops_upstream, pipeline_id}) do
        origin_id when is_binary(origin_id) -> origin_id
        _ -> nil
      end
    else
      case :ets.lookup(@table, {:meta, {:gitops_upstream, pipeline_id}}) do
        [{_, origin_id}] when is_binary(origin_id) -> origin_id
        _ -> nil
      end
    end
  rescue
    ArgumentError -> nil
  end

  def gitops_authorized_upstream(_), do: nil

  def bind_pipeline(id, attrs) do
    if WallyWest.Storage.postgres?() do
      pg_bind_pipeline(id, attrs)
    else
      GenServer.call(__MODULE__, {:bind_pipeline, id, attrs})
    end
  end

  def delete_pipeline(id) do
    if WallyWest.Storage.postgres?() do
      pg_delete_pipeline(id)
    else
      GenServer.call(__MODULE__, {:delete_pipeline, id})
    end
  end

  def delete_rules(pipeline_id) do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.delete_rules_for_pipeline(pipeline_id)
    else
      GenServer.call(__MODULE__, {:delete_rules, pipeline_id})
    end
  end

  def delete_trigger(id) do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.delete_trigger(id)
    else
      GenServer.call(__MODULE__, {:delete_trigger, id})
    end
  end

  def reschedule(id, seconds) do
    if WallyWest.Storage.postgres?() do
      pg_reschedule_rule(id, %{every_seconds: seconds, schedule: nil})
    else
      GenServer.call(__MODULE__, {:reschedule, id, seconds})
    end
  end

  def reschedule_rule(id, attrs) when is_map(attrs) do
    if WallyWest.Storage.postgres?() do
      pg_reschedule_rule(id, attrs)
    else
      GenServer.call(__MODULE__, {:reschedule_rule, id, attrs})
    end
  end

  def wipe_memory do
    if WallyWest.Storage.postgres?() do
      if Code.ensure_loaded?(WallyWest.PubSub) and
           function_exported?(WallyWest.PubSub, :reset_live_logs, 0) do
        WallyWest.PubSub.reset_live_logs()
      end

      :ok
    else
      GenServer.call(__MODULE__, :wipe_memory)
    end
  end

  def reload do
    if WallyWest.Storage.postgres?() do
      :ok
    else
      GenServer.call(__MODULE__, :reload)
    end
  end

  def compact_inline_logs do
    if WallyWest.Storage.postgres?() do
      pg_compact_inline_logs()
    else
      GenServer.call(__MODULE__, :compact_inline_logs, 60_000)
    end
  end

  def run_ids_for_pipeline(pipeline_id) when is_binary(pipeline_id) do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.run_ids_for_pipeline(pipeline_id)
    else
      if :ets.whereis(@pipeline_runs_table) != :undefined do
        @pipeline_runs_table
        |> :ets.lookup(pipeline_id)
        |> Enum.map(fn {_pid, trigger_id} -> trigger_id end)
      else
        []
      end
    end
  rescue
    ArgumentError -> []
  end

  def run_ids_for_pipeline(_), do: []

  def storage_metrics do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.storage_metrics()
    else
      storage_metrics_ets()
    end
  end

  defp storage_metrics_ets do
    dispatched = read_total_runs_dispatched()

    if :ets.whereis(@table) != :undefined do
      pipelines = :ets.select_count(@table, [{{{:pipeline, :_}, :_}, [], [true]}])
      runs = :ets.select_count(@table, [{{{:trigger, :_}, %{rule: false}}, [], [true]}])
      jobs = :ets.select_count(@table, [{{{:job, :_}, :_}, [], [true]}])
      offloaded = :ets.select_count(@table, [{{{:job, :_}, %{log_offloaded: true}}, [], [true]}])

      inline =
        :ets.select_count(@table, [
          {{{:job, :_}, %{log: :"$1"}}, [{:is_binary, :"$1"}, {:>, {:byte_size, :"$1"}, 0}],
           [true]}
        ])

      %{
        total_runs_dispatched: max(dispatched, runs),
        stored_pipelines_count: pipelines,
        stored_runs_count: runs,
        stored_jobs_count: jobs,
        inline_log_jobs_count: inline,
        offloaded_log_jobs_count: offloaded
      }
    else
      %{
        total_runs_dispatched: dispatched,
        stored_pipelines_count: 0,
        stored_runs_count: 0,
        stored_jobs_count: 0,
        inline_log_jobs_count: 0,
        offloaded_log_jobs_count: 0
      }
    end
  rescue
    ArgumentError ->
      %{
        total_runs_dispatched: read_total_runs_dispatched(),
        stored_pipelines_count: 0,
        stored_runs_count: 0,
        stored_jobs_count: 0,
        inline_log_jobs_count: 0,
        offloaded_log_jobs_count: 0
      }
  end

  # --- Dynamic Config & UTF-8 Log Truncation ---

  def max_log_bytes do
    case Application.get_env(:wally_west, :max_log_bytes) do
      n when is_integer(n) and n > 0 ->
        n

      _ ->
        parse_pos_int_env("WALLY_MAX_LOG_BYTES") || @default_max_log_bytes
    end
  end

  def log_flush_ms do
    case Application.get_env(:wally_west, :log_flush_ms) do
      n when is_integer(n) and n >= 1 -> n
      _ -> @default_log_flush_ms
    end
  end

  def retention_runs do
    case Application.get_env(:wally_west, :retention_runs) do
      n when is_integer(n) and n >= 1 ->
        n

      disabled when disabled in [:infinity, 0, false] ->
        nil

      _ ->
        case System.get_env("WALLY_RETENTION_RUNS") do
          nil ->
            @default_retention_runs

          raw ->
            case Integer.parse(String.trim(raw)) do
              {n, ""} when n >= 1 -> n
              {0, ""} -> nil
              _ -> @default_retention_runs
            end
        end
    end
  end

  def retention_days do
    case Application.get_env(:wally_west, :retention_days) do
      n when is_integer(n) and n >= 1 ->
        n

      disabled when disabled in [:infinity, 0, false] ->
        nil

      _ ->
        parse_pos_int_env("WALLY_RETENTION_DAYS")
    end
  end

  def truncate_log(bin, limit \\ max_log_bytes())

  def truncate_log(nil, _limit), do: ""

  def truncate_log(bin, limit) when is_binary(bin) and is_integer(limit) and limit > 0 do
    clean = sanitize_utf8(bin)
    was_truncated? = has_truncation_marker?(clean)

    if not was_truncated? and byte_size(clean) <= limit do
      clean
    else
      body = strip_truncation_markers(clean)
      marker_size = byte_size(@truncation_marker)

      cond do
        not was_truncated? and byte_size(body) <= limit ->
          body

        limit <= marker_size ->
          utf8_prefix(body, limit)

        true ->
          budget = limit - marker_size
          utf8_prefix(body, budget) <> @truncation_marker
      end
    end
  end

  def sanitize_utf8(bin) when is_binary(bin) do
    if String.valid?(bin) do
      bin
    else
      bin
      |> String.chunk(:valid)
      |> Enum.map(fn chunk -> if String.valid?(chunk), do: chunk, else: "\uFFFD" end)
      |> IO.iodata_to_binary()
    end
  end

  # --- GenServer Callbacks ---

  @impl true
  def init(:ok) do
    Process.flag(:trap_exit, true)

    if WallyWest.Storage.postgres?() do
      table = :ets.new(@table, [:named_table, :set, :protected, read_concurrency: true])
      ensure_secondary_tables()
      {:ok, %{table: table, dirty_jobs: MapSet.new(), flush_timer: nil}}
    else
      case WallyWest.Store.open() do
        {:error, reason} ->
          {:stop, {:dets_open_failed, WallyWest.Store.table_name(), reason}}

        status when status in [:ok, :disabled] ->
          table = :ets.new(@table, [:named_table, :set, :protected, read_concurrency: true])
          ensure_secondary_tables()

          case load_into(table) do
            :ok ->
              {:ok, %{table: table, dirty_jobs: MapSet.new(), flush_timer: nil}}

            {:error, reason} ->
              WallyWest.Store.close()
              :ets.delete(table)
              {:stop, reason}
          end
      end
    end
  end

  @impl true
  def terminate(_reason, state) do
    if not WallyWest.Storage.postgres?() do
      _state = flush_dirty_sync(state)
      WallyWest.Store.close()
    end

    :ok
  end

  @impl true
  def handle_info(:flush_logs, state) do
    next_state = flush_dirty_sync(%{state | flush_timer: nil})
    {:noreply, next_state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def handle_call(:flush, _from, state) do
    {:reply, :ok, flush_dirty_sync(state)}
  end

  def handle_call({:prune_retention, now}, _from, state) do
    state = flush_dirty_sync(state)
    {pruned, state} = do_prune_retention(state, now, MapSet.new())
    {:reply, {:ok, pruned}, state}
  end

  def handle_call({:snapshot, dest_path}, _from, state) do
    state = flush_dirty_sync(state)
    {:reply, WallyWest.Store.snapshot(dest_path), state}
  end

  def handle_call({:restore, src_path}, _from, state) do
    state = flush_dirty_sync(state)

    case WallyWest.Store.restore(src_path) do
      :ok ->
        :ets.delete_all_objects(state.table)
        clear_secondary_indexes()

        case load_into(state.table) do
          :ok ->
            {:reply, :ok, %{state | dirty_jobs: MapSet.new(), flush_timer: nil}}

          {:error, _} = err ->
            {:reply, err, %{state | dirty_jobs: MapSet.new(), flush_timer: nil}}
        end

      {:error, _} = err ->
        {:reply, err, state}
    end
  end

  def handle_call(:reset, _from, state) do
    state = cancel_flush_timer(state)
    :ets.delete_all_objects(state.table)
    clear_secondary_indexes()
    put_total_runs_dispatched(0)
    WallyWest.Store.clear()
    WallyWest.LogStore.reset()
    WallyWest.ColdArchive.reset()
    WallyWest.CommitStatus.reset()
    WallyWest.Runners.reset()
    WallyWest.Workspaces.reset_for_test!()
    WallyWest.Environments.reset_for_test!()
    {:reply, :ok, %{state | dirty_jobs: MapSet.new()}}
  end

  def handle_call(:wipe_memory, _from, state) do
    state = cancel_flush_timer(state)
    :ets.delete_all_objects(state.table)
    clear_secondary_indexes()
    put_total_runs_dispatched(0)
    {:reply, :ok, %{state | dirty_jobs: MapSet.new()}}
  end

  def handle_call(:reload, _from, state) do
    state = flush_dirty_sync(state)
    :ets.delete_all_objects(state.table)
    clear_secondary_indexes()

    case load_into(state.table) do
      :ok -> {:reply, :ok, state}
      {:error, _} = err -> {:reply, err, state}
    end
  end

  def handle_call(:compact_inline_logs, _from, state) do
    state = flush_dirty_sync(state)

    {rows, compacted_count, freed_bytes} =
      state.table
      |> list_kind(:job)
      |> Enum.reduce({[], 0, 0}, fn job, {acc_rows, cnt, bytes} ->
        raw = Map.get(job, :log)

        if job.status in ["succeeded", "failed", "cancelled", "skipped"] and is_binary(raw) and
             byte_size(raw) > 0 do
          before_len = byte_size(raw)
          compacted = WallyWest.LogStore.compact_job(job)

          if Map.get(compacted, :log_offloaded) == true and is_nil(compacted.log) do
            key = {:job, job.id}
            put_job_ets(state.table, compacted)
            {[{key, compacted} | acc_rows], cnt + 1, bytes + before_len}
          else
            {acc_rows, cnt, bytes}
          end
        else
          {acc_rows, cnt, bytes}
        end
      end)

    if rows != [] do
      WallyWest.Store.put_many(rows)
      WallyWest.Store.sync()
    end

    {:reply, {:ok, %{compacted_jobs: compacted_count, freed_bytes: freed_bytes}}, state}
  end

  def handle_call({:put_pipeline, attrs}, _from, state) do
    pipeline =
      %{
        id: WallyWest.Ids.new(),
        name: attrs.name,
        env: Map.get(attrs, :env, %{}),
        steps: attrs.steps,
        branches: Map.get(attrs, :branches, []),
        every_seconds: Map.get(attrs, :every_seconds),
        schedule: Map.get(attrs, :schedule),
        concurrency: Map.get(attrs, :concurrency),
        on: Map.get(attrs, :on),
        origin: :studio,
        provider: nil,
        repo: nil,
        file_path: nil,
        parameters: Map.get(attrs, :parameters, []),
        keep_runs: Map.get(attrs, :keep_runs),
        keep_days: Map.get(attrs, :keep_days),
        acl: Map.get(attrs, :acl),
        runs_on: Map.get(attrs, :runs_on, []),
        workspace_id: WallyWest.Workspaces.normalize_workspace_id(Map.get(attrs, :workspace_id)),
        priority: WallyWest.Workspaces.normalize_priority(Map.get(attrs, :priority)),
        inserted_at: DateTime.utc_now(),
        schema_version: @schema_version
      }
      |> put_definition_hash()

    key = {:pipeline, pipeline.id}
    :ets.insert(state.table, {key, pipeline})
    WallyWest.Store.put(key, pipeline)
    record_authorized_upstream(state.table, pipeline.id, pipeline.on)
    WallyWest.Store.sync()
    WallyWest.Events.broadcast("pipeline_updated", Map.put(pipeline, :action, "created"))
    {:reply, pipeline, state}
  end

  def handle_call({:get, key}, _from, state) do
    {:reply, lookup(state.table, key), state}
  end

  def handle_call({:list, kind}, _from, state) when kind in [:pipeline, :trigger, :job] do
    rows =
      list_kind(state.table, kind)
      |> Enum.sort_by(fn row -> DateTime.to_unix(row.inserted_at, :microsecond) end)

    {:reply, rows, state}
  end

  def handle_call({:insert_trigger, pipeline_id, attrs}, _from, state) do
    trigger = write_trigger(state.table, pipeline_id, attrs, attrs.kind == "schedule")
    {:reply, trigger, state}
  end

  def handle_call({:enqueue, pipeline, trigger, step}, from, state) do
    handle_call({:enqueue, pipeline, trigger, step, []}, from, state)
  end

  def handle_call({:enqueue, pipeline, trigger, step, opts}, _from, state) do
    runs_on = effective_runs_on(pipeline, step)
    job = build_job(pipeline.id, trigger.id, step, attempt_from(opts), runs_on, pipeline, trigger)
    key = {:job, job.id}
    put_job_ets(state.table, job)
    WallyWest.Store.put(key, job)
    WallyWest.Proc.emit_enqueue(job)
    WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(job))
    broadcast_run_updated_for_job(state.table, job)

    if job.status == "waiting_approval" do
      maybe_notify_job(state.table, "job.waiting_approval", job)
    end

    if job.status == "queued" do
      WallyWest.RunnerStream.notify_job_queued(job.runs_on || [])
    end

    WallyWest.CommitStatus.enqueue(job.trigger_id)
    {:reply, job, state}
  end

  def handle_call({:enqueue_dispatched, pipeline_id, trigger_id, step}, _from, state) do
    with pipeline when is_map(pipeline) <- lookup(state.table, {:pipeline, pipeline_id}),
         trigger when is_map(trigger) <- lookup(state.table, {:trigger, trigger_id}),
         false <- active_step_exists?(state.table, trigger_id, step.key) do
      runs_on = effective_runs_on(pipeline, step)
      job = build_job(pipeline.id, trigger.id, step, 1, runs_on, pipeline, trigger)
      key = {:job, job.id}
      put_job_ets(state.table, job)
      WallyWest.Store.put(key, job)
      WallyWest.Proc.emit_enqueue(job)
      WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(job))
      broadcast_run_updated_for_job(state.table, job)

      if job.status == "waiting_approval" do
        maybe_notify_job(state.table, "job.waiting_approval", job)
      end

      if job.status == "queued" do
        WallyWest.RunnerStream.notify_job_queued(job.runs_on || [])
      end

      WallyWest.CommitStatus.enqueue(job.trigger_id)
      {:reply, {:ok, job}, state}
    else
      _ ->
        {:reply, :discarded, state}
    end
  end

  def handle_call({:enqueue_skipped, pipeline_id, trigger_id, step, reason}, _from, state) do
    with pipeline when is_map(pipeline) <- lookup(state.table, {:pipeline, pipeline_id}),
         trigger when is_map(trigger) <- lookup(state.table, {:trigger, trigger_id}),
         false <- active_step_exists?(state.table, trigger_id, step.key) do
      runs_on = effective_runs_on(pipeline, step)
      base_job = build_job(pipeline.id, trigger.id, step, 1, runs_on, pipeline, trigger)
      now = DateTime.utc_now()

      note =
        if is_binary(reason) and reason != "",
          do: reason,
          else: "[when] step ignorado (when=false)"

      skipped_log = stamp_merge("", note, job_log_limit(base_job))

      job =
        base_job
        |> Map.merge(%{
          status: "skipped",
          exit_code: nil,
          outputs: %{},
          log: skipped_log,
          approval_expires_at: nil,
          started_at: now,
          finished_at: now,
          schema_version: @schema_version
        })

      key = {:job, job.id}
      put_job_ets(state.table, job)
      WallyWest.Store.put(key, job)
      WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(job))
      broadcast_run_updated_for_job(state.table, job)
      WallyWest.CommitStatus.enqueue(job.trigger_id)
      {:reply, {:ok, job}, state}
    else
      _ ->
        {:reply, :discarded, state}
    end
  end

  def handle_call(:has_queued, _from, state) do
    queued? =
      :ets.whereis(@ready_jobs_table) != :undefined and
        :ets.first(@ready_jobs_table) != :"$end_of_table"

    {:reply, queued?, state}
  end

  def handle_call(:claim_next, _from, state) do
    next = find_first_ready_job(state.table, fn _runs_on, _job -> true end)

    reply =
      case next do
        nil ->
          :empty

        job ->
          claimed =
            %{
              job
              | status: "running",
                started_at: DateTime.utc_now()
            }
            |> Map.put(:schema_version, @schema_version)

          key = {:job, job.id}
          put_job_ets(state.table, claimed)
          WallyWest.Store.put(key, claimed)
          WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(claimed))
          broadcast_run_updated_for_job(state.table, claimed)
          WallyWest.CommitStatus.enqueue(claimed.trigger_id)
          {:ok, claimed}
      end

    {:reply, reply, state}
  end

  def handle_call({:claim_next_local, local_runner, slot}, _from, state) do
    runner_tags = Map.get(local_runner, :tags, [])

    next =
      find_first_ready_job(state.table, fn runs_on, job ->
        ws = WallyWest.Workspaces.normalize_workspace_id(Map.get(job, :workspace_id))

        WallyWest.Runners.tags_match?(runs_on, runner_tags) and
          WallyWest.Workspaces.runner_allowed_for_workspace?(local_runner, ws)
      end)

    reply =
      case next do
        nil ->
          :empty

        job ->
          next_epoch = Map.get(job, :lease_epoch, 0) + 1

          claimed =
            job
            |> Map.merge(%{
              status: "running",
              started_at: DateTime.utc_now(),
              scheduler_slot: slot,
              runner_id: "local",
              runner_name: Map.get(local_runner, :name, "local"),
              runner_oci_runtime: Map.get(local_runner, :oci_runtime),
              lease_id: nil,
              lease_epoch: next_epoch,
              lease_expires_at: nil,
              schema_version: @schema_version
            })

          key = {:job, job.id}
          put_job_ets(state.table, claimed)
          WallyWest.Store.put(key, claimed)
          WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(claimed))
          broadcast_run_updated_for_job(state.table, claimed)
          WallyWest.CommitStatus.enqueue(claimed.trigger_id)
          {:ok, claimed}
      end

    {:reply, reply, state}
  end

  def handle_call({:claim_for_runner, runner_rec, slot_index, lease_ttl_ms}, _from, state) do
    runner_tags = Map.get(runner_rec, :tags, [])

    matched =
      find_first_ready_job_bundle(state.table, runner_tags, runner_rec)

    reply =
      case matched do
        nil ->
          :empty

        {job, pipeline, trigger, step} ->
          next_epoch = Map.get(job, :lease_epoch, 0) + 1
          lease_id = "lse_" <> WallyWest.Ids.new()
          expires_at = System.system_time(:millisecond) + max(lease_ttl_ms, 10)

          claimed =
            job
            |> Map.merge(%{
              status: "running",
              started_at: DateTime.utc_now(),
              scheduler_slot: slot_index,
              runner_id: runner_rec.id,
              runner_name: runner_rec.name,
              runner_oci_runtime: runner_rec.oci_runtime,
              lease_id: lease_id,
              lease_epoch: next_epoch,
              lease_expires_at: expires_at,
              schema_version: @schema_version
            })

          key = {:job, job.id}
          put_job_ets(state.table, claimed)
          :ets.insert(state.table, {{:lease, lease_id}, job.id})
          WallyWest.Store.put(key, claimed)
          WallyWest.Proc.emit_start(claimed, slot_index)
          WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(claimed))
          WallyWest.Events.broadcast("job_started", WallyWest.Events.job_summary(claimed))
          broadcast_run_updated_for_job(state.table, claimed)
          WallyWest.CommitStatus.enqueue(claimed.trigger_id)
          {:ok, claimed, pipeline, trigger, step}
      end

    {:reply, reply, state}
  end

  def handle_call({:verify_lease, lease_id, runner_id, lease_epoch}, _from, state) do
    {:reply, verify_lease_in_table(state.table, lease_id, runner_id, lease_epoch), state}
  end

  def handle_call({:renew_runner_leases, runner_id, active_leases, lease_ttl_ms}, _from, state) do
    expires_at = System.system_time(:millisecond) + max(lease_ttl_ms, 10)

    cancel_leases =
      Enum.reduce(active_leases, [], fn lid, acc ->
        case lookup_job_by_lease(state.table, lid) do
          %{runner_id: ^runner_id, status: "running"} = job ->
            updated = Map.put(job, :lease_expires_at, expires_at)
            put_job_ets(state.table, updated)
            acc

          _ ->
            [lid | acc]
        end
      end)
      |> Enum.reverse()

    {:reply, cancel_leases, state}
  end

  def handle_call({:append_lease_log, lease_id, runner_id, lease_epoch, chunk}, _from, state) do
    case verify_lease_in_table(state.table, lease_id, runner_id, lease_epoch) do
      {:error, reason} ->
        {:reply, {:error, reason}, state}

      {:ok, job} ->
        expires_at = System.system_time(:millisecond) + WallyWest.Runners.lease_ttl_ms()

        if chunk in [nil, ""] do
          updated = Map.put(job, :lease_expires_at, expires_at)
          put_job_ets(state.table, updated)
          {:reply, {:ok, updated}, state}
        else
          next_log = append_incremental_log(job.log, chunk, job_log_limit(job))
          delta = compute_log_delta(job.log, next_log)

          updated =
            %{job | log: next_log}
            |> Map.put(:lease_expires_at, expires_at)
            |> Map.put(:schema_version, @schema_version)

          put_job_ets(state.table, updated)
          dirty = MapSet.put(state.dirty_jobs, job.id)
          timer = ensure_flush_timer(state.flush_timer)
          maybe_broadcast_job_log(updated, delta)
          {:reply, {:ok, updated}, %{state | dirty_jobs: dirty, flush_timer: timer}}
        end
    end
  end

  def handle_call({:finish_lease, lease_id, runner_id, lease_epoch, outcome}, _from, state) do
    case lookup_job_by_lease(state.table, lease_id) do
      nil ->
        {:reply, {:error, :lease_not_found}, state}

      %{runner_id: owner_id} when owner_id != runner_id ->
        {:reply, {:error, :runner_unauthorized}, state}

      %{lease_epoch: current_epoch} when current_epoch != lease_epoch ->
        {:reply, {:error, :stale_lease}, state}

      %{status: "cancelled"} = job ->
        {:reply, {:ok, job}, state}

      %{status: status} when status != "running" ->
        {:reply, {:error, :stale_lease}, state}

      job ->
        trailing_chunk = Map.get(outcome, :log)
        full_log = Map.get(outcome, :full_log)
        limit = job_log_limit(job)

        base_next =
          if is_binary(trailing_chunk) and trailing_chunk != "" do
            append_incremental_log(job.log, trailing_chunk, limit)
          else
            job.log || ""
          end

        next_log =
          if is_binary(full_log) and byte_size(full_log) > byte_size(base_next) do
            append_incremental_log("", full_log, limit)
          else
            base_next
          end

        delta = compute_log_delta(job.log, next_log)
        now = DateTime.utc_now()

        duration_ms =
          case job.started_at do
            %DateTime{} = st -> max(DateTime.diff(now, st, :millisecond), 0)
            _ -> 0
          end

        updated =
          %{
            job
            | status: outcome.status,
              exit_code: Map.get(outcome, :exit_code),
              log: next_log,
              source_status: source_status(outcome, job),
              error: Map.get(outcome, :error, job.error),
              finished_at: now
          }
          |> Map.put(:lease_expires_at, nil)
          |> maybe_put_job_tests(outcome)
          |> maybe_put_job_outputs(outcome)
          |> Map.put(:schema_version, @schema_version)

        maybe_broadcast_job_log(updated, delta)
        persisted = WallyWest.LogStore.offload_terminal_job(updated)
        put_job_ets(state.table, persisted)
        state = %{state | dirty_jobs: MapSet.put(state.dirty_jobs, job.id)} |> flush_dirty_sync()

        record_terminal_workspace_and_env(
          persisted,
          duration_ms,
          lookup(state.table, {:pipeline, persisted.pipeline_id}),
          lookup(state.table, {:trigger, persisted.trigger_id})
        )

        {_pruned, state} = do_prune_retention(state, now, MapSet.new([job.id]))
        WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(persisted))
        broadcast_run_updated_for_job(state.table, persisted)

        if persisted.status == "cancelled" do
          WallyWest.Proc.emit_cancel(persisted, duration_ms, "running")
        else
          WallyWest.Proc.emit_finish(persisted, outcome, duration_ms)
        end

        case persisted.status do
          "failed" -> maybe_notify_job(state.table, "job.failed", persisted)
          "succeeded" -> maybe_notify_job(state.table, "job.succeeded", persisted)
          _ -> :ok
        end

        WallyWest.CommitStatus.enqueue(persisted.trigger_id)
        WallyWest.Runners.notify_lease_closed(runner_id)
        {:reply, {:ok, persisted}, state}
    end
  end

  def handle_call({:expire_due_leases, now_ms}, _from, state) do
    now_ms = if is_integer(now_ms), do: now_ms, else: System.system_time(:millisecond)
    now_dt = DateTime.utc_now()

    {expired, state} =
      list_kind(state.table, :job)
      |> Enum.filter(fn job ->
        job.status == "running" and not Map.get(job, :superseded, false) and
          is_binary(Map.get(job, :lease_id)) and
          is_integer(Map.get(job, :lease_expires_at)) and
          job.lease_expires_at <= now_ms
      end)
      |> Enum.reduce({[], state}, fn job, {acc, st} ->
        {updated, next_st} = expire_lease_job(st, job, now_dt)
        {[updated | acc], next_st}
      end)

    {:reply, Enum.reverse(expired), state}
  end

  def handle_call({:attach_slot, id, slot}, _from, state) do
    case lookup(state.table, {:job, id}) do
      nil ->
        {:reply, :error, state}

      job ->
        updated =
          %{job | scheduler_slot: slot}
          |> Map.put(:schema_version, @schema_version)

        key = {:job, id}
        put_job_ets(state.table, updated)
        WallyWest.Store.put(key, updated)
        WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(updated))
        {:reply, updated, state}
    end
  end

  def handle_call({:append_log, id, log}, _from, state) do
    case lookup(state.table, {:job, id}) do
      nil ->
        {:reply, :error, state}

      job ->
        next_log = stamp_merge(job.log, log, job_log_limit(job))
        delta = compute_log_delta(job.log, next_log)

        updated =
          %{job | log: next_log}
          |> Map.put(:schema_version, @schema_version)

        put_job_ets(state.table, updated)
        dirty = MapSet.put(state.dirty_jobs, id)
        timer = ensure_flush_timer(state.flush_timer)
        maybe_broadcast_job_log(updated, delta)
        {:reply, updated, %{state | dirty_jobs: dirty, flush_timer: timer}}
    end
  end

  def handle_call({:finish, id, outcome}, _from, state) do
    case lookup(state.table, {:job, id}) do
      nil ->
        {:reply, :error, state}

      job ->
        next_log = stamp_merge(job.log, outcome.log || "", job_log_limit(job))
        delta = compute_log_delta(job.log, next_log)

        updated =
          %{
            job
            | status: outcome.status,
              exit_code: outcome.exit_code,
              log: next_log,
              source_status: source_status(outcome, job),
              error: Map.get(outcome, :error, job.error),
              finished_at: DateTime.utc_now()
          }
          |> maybe_put_job_tests(outcome)
          |> maybe_put_job_outputs(outcome)
          |> Map.put(:schema_version, @schema_version)

        maybe_broadcast_job_log(updated, delta)
        persisted = WallyWest.LogStore.offload_terminal_job(updated)
        put_job_ets(state.table, persisted)
        state = %{state | dirty_jobs: MapSet.put(state.dirty_jobs, id)} |> flush_dirty_sync()
        dur_ms = job_duration_ms(persisted)

        record_terminal_workspace_and_env(
          persisted,
          dur_ms,
          lookup(state.table, {:pipeline, persisted.pipeline_id}),
          lookup(state.table, {:trigger, persisted.trigger_id})
        )

        {_pruned, state} = do_prune_retention(state, DateTime.utc_now(), MapSet.new())
        WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(persisted))
        broadcast_run_updated_for_job(state.table, persisted)

        case persisted.status do
          "failed" -> maybe_notify_job(state.table, "job.failed", persisted)
          "succeeded" -> maybe_notify_job(state.table, "job.succeeded", persisted)
          _ -> :ok
        end

        WallyWest.CommitStatus.enqueue(persisted.trigger_id)

        {:reply, persisted, state}
    end
  end

  def handle_call({:approve, id, audit}, _from, state) do
    case lookup(state.table, {:job, id}) do
      %{status: "waiting_approval"} = job ->
        {actor, note} = parse_gate_audit(audit)
        approve_line = format_gate_audit_line("aprovado", actor, note)
        next_log = append_audit_line(job.log, approve_line, job_log_limit(job))
        delta = compute_log_delta(job.log, next_log)
        pipeline = lookup(state.table, {:pipeline, job.pipeline_id})
        trigger = lookup(state.table, {:trigger, job.trigger_id})
        step = find_step_in_records(trigger, pipeline, job.step_key)

        if step_has_executable_work?(step) do
          updated =
            job
            |> Map.merge(%{
              status: "queued",
              approved_by: actor,
              approval_note: note,
              approval_expires_at: nil,
              log: next_log,
              schema_version: @schema_version
            })

          maybe_broadcast_job_log(updated, delta)
          put_job_ets(state.table, updated)
          state = %{state | dirty_jobs: MapSet.put(state.dirty_jobs, id)} |> flush_dirty_sync()
          WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(updated))
          broadcast_run_updated_for_job(state.table, updated)
          WallyWest.RunnerStream.notify_job_queued(updated.runs_on || [])
          WallyWest.CommitStatus.enqueue(updated.trigger_id)
          {:reply, {:ok, updated}, state}
        else
          updated =
            job
            |> Map.merge(%{
              status: "succeeded",
              approved_by: actor,
              approval_note: note,
              log: next_log,
              finished_at: DateTime.utc_now(),
              schema_version: @schema_version
            })

          maybe_broadcast_job_log(updated, delta)
          persisted = WallyWest.LogStore.offload_terminal_job(updated)
          put_job_ets(state.table, persisted)
          state = %{state | dirty_jobs: MapSet.put(state.dirty_jobs, id)} |> flush_dirty_sync()
          record_terminal_workspace_and_env(persisted, 0, pipeline, trigger)
          {_pruned, state} = do_prune_retention(state, DateTime.utc_now(), MapSet.new())
          WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(persisted))
          broadcast_run_updated_for_job(state.table, persisted)
          maybe_notify_job(state.table, "job.succeeded", persisted)
          WallyWest.CommitStatus.enqueue(persisted.trigger_id)
          {:reply, {:ok, persisted}, state}
        end

      _ ->
        {:reply, {:error, :not_approvable}, state}
    end
  end

  def handle_call({:expire_due_gates, now}, _from, state) do
    now = if match?(%DateTime{}, now), do: now, else: WallyWest.Clock.utc_now()

    {expired, state} =
      list_kind(state.table, :job)
      |> Enum.filter(fn job ->
        job.status == "waiting_approval" and not Map.get(job, :superseded, false) and
          WallyWest.Gate.due?(job, now)
      end)
      |> Enum.reduce({[], state}, fn job, {acc, state} ->
        {updated, state} = expire_gate_job(state, job, now)
        {[updated | acc], state}
      end)

    {:reply, Enum.reverse(expired), state}
  end

  def handle_call({:reject, id, audit}, _from, state) do
    case lookup(state.table, {:job, id}) do
      %{status: "waiting_approval"} = job ->
        {actor, note} = parse_gate_audit(audit)
        reject_line = format_gate_audit_line("gate rejeitado", actor, note)
        next_log = append_audit_line(job.log, reject_line, job_log_limit(job))
        delta = compute_log_delta(job.log, next_log)

        updated =
          job
          |> Map.merge(%{
            status: "failed",
            error: "GATE_REJECTED",
            rejected_by: actor,
            approval_note: note,
            log: next_log,
            finished_at: DateTime.utc_now(),
            schema_version: @schema_version
          })

        maybe_broadcast_job_log(updated, delta)
        persisted = WallyWest.LogStore.offload_terminal_job(updated)
        put_job_ets(state.table, persisted)
        state = %{state | dirty_jobs: MapSet.put(state.dirty_jobs, id)} |> flush_dirty_sync()
        {_pruned, state} = do_prune_retention(state, DateTime.utc_now(), MapSet.new())
        WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(persisted))
        broadcast_run_updated_for_job(state.table, persisted)
        maybe_notify_job(state.table, "job.failed", persisted)
        WallyWest.CommitStatus.enqueue(persisted.trigger_id)
        {:reply, {:ok, persisted}, state}

      _ ->
        {:reply, {:error, :not_approvable}, state}
    end
  end

  def handle_call({:supersede, id}, _from, state) do
    case lookup(state.table, {:job, id}) do
      %{status: status} = job when status in ["failed", "cancelled"] ->
        updated =
          %{job | superseded: true}
          |> Map.put(:schema_version, @schema_version)

        put_job_ets(state.table, updated)
        state = %{state | dirty_jobs: MapSet.put(state.dirty_jobs, id)} |> flush_dirty_sync()
        WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(updated))
        {:reply, {:ok, updated}, state}

      _ ->
        {:reply, {:error, :not_retriable}, state}
    end
  end

  def handle_call({:cancel, id, reason}, _from, state) do
    case lookup(state.table, {:job, id}) do
      %{status: status} = job when status in ["queued", "running", "waiting_approval"] ->
        error = if is_binary(reason) and reason != "", do: reason, else: job.error

        updated =
          %{job | status: "cancelled", error: error, finished_at: DateTime.utc_now()}
          |> Map.put(:schema_version, @schema_version)
          |> WallyWest.LogStore.offload_terminal_job()

        put_job_ets(state.table, updated)
        state = %{state | dirty_jobs: MapSet.put(state.dirty_jobs, id)} |> flush_dirty_sync()

        exclude =
          if status == "running", do: MapSet.new([id]), else: MapSet.new()

        {_pruned, state} = do_prune_retention(state, DateTime.utc_now(), exclude)
        WallyWest.Proc.notify_cancel(updated, status)

        if status == "running" and is_binary(Map.get(job, :runner_id)) and
             is_binary(Map.get(job, :lease_id)) do
          WallyWest.RunnerStream.notify_lease_cancelled(job.runner_id, job.lease_id)
        end

        WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(updated))
        broadcast_run_updated_for_job(state.table, updated)
        WallyWest.CommitStatus.enqueue(updated.trigger_id)
        {:reply, {:ok, updated}, state}

      _ ->
        {:reply, {:error, :not_cancellable}, state}
    end
  end

  def handle_call({:mark_downstream_fired, id}, _from, state) do
    case lookup(state.table, {:trigger, id}) do
      nil ->
        {:reply, {:error, :not_found}, state}

      trigger ->
        if Map.get(trigger, :downstream_fired) == true do
          {:reply, {:error, :already_fired}, state}
        else
          updated =
            trigger
            |> Map.put(:downstream_fired, true)
            |> Map.put(:schema_version, @schema_version)

          key = {:trigger, id}
          :ets.insert(state.table, {key, updated})
          WallyWest.Store.put(key, updated)
          WallyWest.Store.sync()
          {:reply, {:ok, updated}, state}
        end
    end
  end

  def handle_call({:append_trigger_steps, trigger_id, child_steps}, _from, state) do
    case lookup(state.table, {:trigger, trigger_id}) do
      nil ->
        {:reply, {:error, :not_found}, state}

      trigger ->
        pipeline = lookup(state.table, {:pipeline, trigger.pipeline_id})

        base_steps =
          case Map.get(trigger, :steps) do
            s when is_list(s) and s != [] -> s
            _ -> (is_map(pipeline) && Map.get(pipeline, :steps)) || []
          end

        existing_keys = MapSet.new(base_steps, & &1.key)

        if Enum.any?(child_steps, &MapSet.member?(existing_keys, &1.key)) do
          {:reply, {:error, :duplicate_step_key}, state}
        else
          updated =
            trigger
            |> Map.put(:steps, base_steps ++ child_steps)
            |> Map.put(:schema_version, @schema_version)

          key = {:trigger, trigger_id}
          :ets.insert(state.table, {key, updated})
          WallyWest.Store.put(key, updated)
          WallyWest.Store.sync()
          {:reply, {:ok, updated}, state}
        end
    end
  end

  def handle_call({:set_concurrency_gate, id, gate}, _from, state) do
    case lookup(state.table, {:trigger, id}) do
      nil ->
        {:reply, {:error, :not_found}, state}

      trigger ->
        updated =
          trigger
          |> Map.put(:concurrency_gate, gate)
          |> Map.put(:schema_version, @schema_version)

        key = {:trigger, id}
        :ets.insert(state.table, {key, updated})
        WallyWest.Store.put(key, updated)
        WallyWest.Store.sync()
        {:reply, {:ok, updated}, state}
    end
  end

  def handle_call({:due_schedules, _now}, _from, state) do
    now = DateTime.utc_now()

    due =
      list_kind(state.table, :trigger)
      |> Enum.filter(fn trigger ->
        fire = Map.get(trigger, :next_fire_at)
        trigger.rule and match?(%DateTime{}, fire) and DateTime.compare(fire, now) != :gt
      end)

    {:reply, due, state}
  end

  def handle_call({:spawn_occurrence, rule, env, steps}, _from, state) do
    if lookup(state.table, {:pipeline, rule.pipeline_id}) != nil and
         lookup(state.table, {:trigger, rule.id}) != nil do
      attrs = %{
        kind: "schedule",
        provider: nil,
        every_seconds: rule.every_seconds,
        schedule: Map.get(rule, :schedule),
        repo: nil,
        revision: nil,
        env: env
      }

      attrs =
        if is_list(steps) and steps != [] do
          Map.put(attrs, :steps, steps)
        else
          attrs
        end

      occurrence = write_trigger(state.table, rule.pipeline_id, attrs, false)

      {:reply, occurrence, state}
    else
      {:reply, nil, state}
    end
  end

  def handle_call({:bump_schedule, rule, _now}, _from, state) do
    case lookup(state.table, {:trigger, rule.id}) do
      current when is_map(current) ->
        updated =
          current
          |> Map.put(:next_fire_at, next_fire_after(current, DateTime.utc_now()))
          |> Map.put(:schema_version, @schema_version)

        key = {:trigger, current.id}
        :ets.insert(state.table, {key, updated})
        WallyWest.Store.put(key, updated)
        WallyWest.Store.sync()
        {:reply, updated, state}

      nil ->
        {:reply, nil, state}
    end
  end

  def handle_call({:replace_pipeline, id, attrs}, _from, state) do
    case lookup(state.table, {:pipeline, id}) do
      nil ->
        {:reply, {:error, :not_found}, state}

      current ->
        if pipeline_origin(current) == :git do
          {:reply, {:error, :gitops_readonly}, state}
        else
          updated =
            current
            |> Map.put(:name, attrs.name)
            |> Map.put(:env, Map.get(attrs, :env, %{}))
            |> Map.put(:steps, attrs.steps)
            |> Map.put(:branches, Map.get(attrs, :branches, []))
            |> Map.put(:every_seconds, Map.get(attrs, :every_seconds))
            |> Map.put(:schedule, Map.get(attrs, :schedule))
            |> Map.put(:concurrency, Map.get(attrs, :concurrency))
            |> Map.put(:on, Map.get(attrs, :on))
            |> Map.put(:parameters, Map.get(attrs, :parameters, []))
            |> Map.put(:keep_runs, Map.get(attrs, :keep_runs))
            |> Map.put(:keep_days, Map.get(attrs, :keep_days))
            |> Map.put(:acl, Map.get(attrs, :acl))
            |> Map.put(:runs_on, Map.get(attrs, :runs_on, []))
            |> Map.put_new(:origin, :studio)
            |> Map.put_new(:provider, nil)
            |> Map.put_new(:repo, nil)
            |> Map.put_new(:file_path, nil)
            |> Map.put(:schema_version, @schema_version)
            |> put_definition_hash()

          key = {:pipeline, id}
          :ets.insert(state.table, {key, updated})
          WallyWest.Store.put(key, updated)
          record_authorized_upstream(state.table, id, updated.on)
          WallyWest.Store.sync()
          WallyWest.Events.broadcast("pipeline_updated", Map.put(updated, :action, "updated"))
          {:reply, {:ok, updated}, state}
        end
    end
  end

  def handle_call({:upsert_gitops_pipeline, id, attrs}, _from, state) do
    case lookup(state.table, {:pipeline, id}) do
      nil ->
        {:reply, {:error, :not_found}, state}

      current ->
        if pipeline_origin(current) != :git do
          {:reply, {:error, :gitops_readonly}, state}
        else
          updated =
            current
            |> Map.put(:name, attrs.name)
            |> Map.put(:env, Map.get(attrs, :env, %{}))
            |> Map.put(:steps, attrs.steps)
            |> Map.put(:branches, Map.get(attrs, :branches, []))
            |> Map.put(:every_seconds, Map.get(attrs, :every_seconds))
            |> Map.put(:schedule, Map.get(attrs, :schedule))
            |> Map.put(:concurrency, Map.get(attrs, :concurrency))
            |> Map.put(:on, Map.get(attrs, :on))
            |> Map.put(:parameters, Map.get(attrs, :parameters, []))
            |> Map.put(:keep_runs, Map.get(attrs, :keep_runs))
            |> Map.put(:keep_days, Map.get(attrs, :keep_days))
            |> Map.put(:acl, Map.get(current, :acl))
            |> Map.put(:runs_on, Map.get(attrs, :runs_on, []))
            |> Map.put(:origin, :git)
            |> Map.put(:provider, Map.get(current, :provider))
            |> Map.put(:repo, Map.get(current, :repo))
            |> Map.put(:file_path, Map.get(current, :file_path))
            |> Map.put(:id, id)
            |> Map.put(:schema_version, @schema_version)
            |> put_definition_hash()

          key = {:pipeline, id}
          :ets.insert(state.table, {key, updated})
          WallyWest.Store.put(key, updated)
          prune_stale_authorized_upstream(state.table, id, updated.on)
          WallyWest.Store.sync()
          WallyWest.Events.broadcast("pipeline_updated", Map.put(updated, :action, "updated"))
          {:reply, {:ok, updated}, state}
        end
    end
  end

  def handle_call({:bind_pipeline, id, attrs}, _from, state) do
    case lookup(state.table, {:pipeline, id}) do
      nil ->
        {:reply, {:error, :not_found}, state}

      current ->
        provider = Map.get(attrs, :provider)
        repo = Map.get(attrs, :repo)
        file_path = Map.get(attrs, :file_path)

        if bind_conflict?(state.table, id, provider, repo, file_path) do
          {:reply, {:error, :bind_conflict}, state}
        else
          updated =
            current
            |> Map.put(:origin, Map.get(attrs, :origin, :studio))
            |> Map.put(:provider, provider)
            |> Map.put(:repo, repo)
            |> Map.put(:file_path, file_path)
            |> Map.put_new(:env, %{})
            |> Map.put_new(:branches, [])
            |> Map.put_new(:every_seconds, nil)
            |> Map.put_new(:schedule, nil)
            |> Map.put_new(:on, nil)
            |> Map.put(:schema_version, @schema_version)
            |> put_definition_hash()

          key = {:pipeline, id}
          :ets.insert(state.table, {key, updated})
          WallyWest.Store.put(key, updated)

          if pipeline_origin(current) != :git do
            record_authorized_upstream(state.table, id, updated.on)
          end

          WallyWest.Store.sync()
          WallyWest.Events.broadcast("pipeline_updated", Map.put(updated, :action, "bound"))
          {:reply, {:ok, updated}, state}
        end
    end
  end

  def handle_call({:delete_pipeline, id}, _from, state) when is_binary(id) do
    case lookup(state.table, {:pipeline, id}) do
      nil ->
        {:reply, {:error, :not_found}, state}

      _pipeline ->
        jobs =
          list_kind(state.table, :job)
          |> Enum.filter(&(&1.pipeline_id == id))

        if Enum.any?(jobs, &(&1.status == "running")) do
          {:reply, {:error, :pipeline_busy}, state}
        else
          triggers =
            list_kind(state.table, :trigger)
            |> Enum.filter(&(&1.pipeline_id == id))

          keys_to_delete =
            [{:pipeline, id}, {:meta, {:gitops_upstream, id}}] ++
              Enum.map(triggers, &{:trigger, &1.id}) ++
              Enum.map(jobs, &{:job, &1.id})

          deleted_job_ids = MapSet.new(jobs, & &1.id)

          trigger_ids_for_artifacts =
            (Enum.map(triggers, & &1.id) ++ Enum.map(jobs, & &1.trigger_id))
            |> Enum.filter(&is_binary/1)
            |> Enum.uniq()

          Enum.each(jobs, fn j ->
            unindex_job_secondary(j)
            if lid = Map.get(j, :lease_id), do: :ets.delete(state.table, {:lease, lid})
          end)

          Enum.each(keys_to_delete, &:ets.delete(state.table, &1))
          delete_pipeline_runs_index(id)
          WallyWest.Store.delete_many(keys_to_delete)
          WallyWest.Store.sync()
          Enum.each(trigger_ids_for_artifacts, &purge_run_artifacts/1)

          next_dirty = MapSet.difference(state.dirty_jobs, deleted_job_ids)

          next_state =
            if MapSet.size(next_dirty) == 0 do
              cancel_flush_timer(%{state | dirty_jobs: next_dirty})
            else
              %{state | dirty_jobs: next_dirty}
            end

          WallyWest.Events.broadcast("pipeline_updated", %{
            id: id,
            deleted: true,
            action: "deleted"
          })

          {:reply, {:ok, %{deleted: true, id: id}}, next_state}
        end
    end
  end

  def handle_call({:delete_pipeline, _id}, _from, state) do
    {:reply, {:error, :not_found}, state}
  end

  def handle_call({:delete_rules, pipeline_id}, _from, state) do
    keys =
      list_kind(state.table, :trigger)
      |> Enum.filter(&(&1.pipeline_id == pipeline_id and &1.rule))
      |> Enum.map(&{:trigger, &1.id})

    if keys != [] do
      Enum.each(keys, &:ets.delete(state.table, &1))
      WallyWest.Store.delete_many(keys)
      WallyWest.Store.sync()
    end

    {:reply, :ok, state}
  end

  def handle_call({:delete_trigger, id}, _from, state) do
    key = {:trigger, id}
    :ets.delete(state.table, key)
    unindex_trigger_run(id)
    WallyWest.Store.delete(key)
    WallyWest.Store.sync()
    {:reply, :ok, state}
  end

  def handle_call({:reschedule, id, seconds}, _from, state) do
    handle_call(
      {:reschedule_rule, id, %{every_seconds: seconds, schedule: nil}},
      nil,
      state
    )
  end

  def handle_call({:reschedule_rule, id, attrs}, _from, state) do
    case lookup(state.table, {:trigger, id}) do
      %{rule: true} = trigger ->
        updated =
          trigger
          |> Map.put(:every_seconds, Map.get(attrs, :every_seconds))
          |> Map.put(:schedule, Map.get(attrs, :schedule))
          |> Map.put(:next_fire_at, initial_next_fire(attrs, DateTime.utc_now()))
          |> Map.put(:schema_version, @schema_version)

        key = {:trigger, id}
        :ets.insert(state.table, {key, updated})
        WallyWest.Store.put(key, updated)
        WallyWest.Store.sync()
        {:reply, {:ok, updated}, state}

      _ ->
        {:reply, {:error, :not_found}, state}
    end
  end

  def handle_call({:force_due, id}, _from, state) do
    case lookup(state.table, {:trigger, id}) do
      nil ->
        {:reply, :error, state}

      trigger ->
        updated =
          trigger
          |> Map.put(:next_fire_at, DateTime.add(DateTime.utc_now(), -1, :second))
          |> Map.put(:schema_version, @schema_version)

        key = {:trigger, id}
        :ets.insert(state.table, {key, updated})
        WallyWest.Store.put(key, updated)
        WallyWest.Store.sync()
        {:reply, updated, state}
    end
  end

  # --- Builders & Batch Flush ---

  defp attempt_from(opts) when is_list(opts) do
    case Keyword.get(opts, :attempt, 1) do
      n when is_integer(n) and n >= 1 -> n
      _ -> 1
    end
  end

  defp attempt_from(_), do: 1

  defp build_job(pipeline_id, trigger_id, step, attempt, runs_on, pipeline, trigger) do
    ws_id =
      WallyWest.Workspaces.normalize_workspace_id(
        (is_map(trigger) && Map.get(trigger, :workspace_id)) ||
          (is_map(pipeline) && Map.get(pipeline, :workspace_id))
      )

    prio =
      WallyWest.Workspaces.normalize_priority(
        (is_map(trigger) && Map.get(trigger, :priority)) ||
          (is_map(pipeline) && Map.get(pipeline, :priority))
      )

    job = %{
      id: WallyWest.Ids.new(),
      pipeline_id: pipeline_id,
      trigger_id: trigger_id,
      workspace_id: ws_id,
      priority: prio,
      step_key: step.key,
      status: if(WallyWest.Contract.gate_step?(step), do: "waiting_approval", else: "queued"),
      superseded: false,
      attempt: attempt,
      scheduler_slot: nil,
      runs_on: if(is_list(runs_on), do: runs_on, else: []),
      runner_id: nil,
      runner_name: nil,
      runner_oci_runtime: nil,
      lease_id: nil,
      lease_epoch: 0,
      lease_expires_at: nil,
      exit_code: nil,
      log: "",
      source_status: WallyWest.Scm.preview(step.source),
      error: nil,
      approved_by: nil,
      rejected_by: nil,
      approval_note: nil,
      approval_expires_at: approval_expires_at(step),
      inserted_at: DateTime.utc_now(),
      started_at: nil,
      finished_at: nil,
      tests: nil,
      outputs: %{},
      schema_version: @schema_version
    }

    case Map.get(step, :max_log_bytes) do
      n when is_integer(n) and n >= 1024 -> Map.put(job, :max_log_bytes, n)
      _ -> job
    end
  end

  defp approval_expires_at(step) do
    if WallyWest.Contract.gate_step?(step) do
      case WallyWest.Contract.approval_policy(step).timeout_minutes do
        minutes when is_integer(minutes) and minutes >= 1 ->
          DateTime.add(WallyWest.Clock.utc_now(), minutes * 60, :second)

        _ ->
          nil
      end
    else
      nil
    end
  end

  defp active_step_exists?(table, trigger_id, step_key) do
    lookup_jobs_for_trigger_ets(table, trigger_id)
    |> Enum.any?(fn job ->
      job.step_key == step_key and not Map.get(job, :superseded, false)
    end)
  end

  defp write_trigger(table, pipeline_id, attrs, rule?) do
    pipeline = lookup(table, {:pipeline, pipeline_id})

    raw_steps =
      cond do
        rule? ->
          nil

        is_list(Map.get(attrs, :steps)) and Map.get(attrs, :steps) != [] ->
          attrs.steps

        true ->
          pipeline && pipeline.steps
      end

    revision = Map.get(attrs, :revision)

    frozen_steps =
      if freeze_source_revision?(rule?, attrs.kind, revision, raw_steps) do
        Enum.map(raw_steps, fn step ->
          case Map.get(step, :source) do
            source when is_map(source) ->
              if should_override_step_revision?(source, attrs.provider, attrs.repo) do
                %{step | source: %{source | revision: revision}}
              else
                step
              end

            _ ->
              step
          end
        end)
      else
        raw_steps
      end

    trigger_env =
      case Map.get(attrs, :env) do
        m when is_map(m) -> m
        _ -> %{}
      end

    trigger = %{
      id: WallyWest.Ids.new(),
      pipeline_id: pipeline_id,
      workspace_id:
        WallyWest.Workspaces.normalize_workspace_id(
          Map.get(attrs, :workspace_id) || (is_map(pipeline) && Map.get(pipeline, :workspace_id))
        ),
      priority:
        WallyWest.Workspaces.normalize_priority(
          Map.get(attrs, :priority) || (is_map(pipeline) && Map.get(pipeline, :priority))
        ),
      kind: attrs.kind,
      provider: attrs.provider,
      every_seconds: Map.get(attrs, :every_seconds),
      schedule: Map.get(attrs, :schedule),
      repo: attrs.repo,
      revision: revision,
      branch: Map.get(attrs, :branch) || revision,
      base_branch: Map.get(attrs, :base_branch),
      pr_merged: Map.get(attrs, :pr_merged) == true or Map.get(attrs, "pr_merged") == true,
      tag: Map.get(attrs, :tag),
      env: trigger_env,
      fork_mr: Map.get(attrs, :fork_mr) == true or Map.get(attrs, "fork_mr") == true,
      event: Map.get(attrs, :event),
      project_id: Map.get(attrs, :project_id),
      triggered_by:
        normalize_triggered_by(Map.get(attrs, :triggered_by) || Map.get(attrs, "triggered_by")),
      via_plugin:
        normalize_via_plugin(Map.get(attrs, :via_plugin) || Map.get(attrs, "via_plugin")),
      rule: rule?,
      steps: frozen_steps,
      next_fire_at: if(rule?, do: initial_next_fire(attrs, DateTime.utc_now()), else: nil),
      concurrency_gate: nil,
      upstream_trigger_id: Map.get(attrs, :upstream_trigger_id),
      upstream_pipeline_id: Map.get(attrs, :upstream_pipeline_id),
      downstream_fired: false,
      inserted_at: DateTime.utc_now(),
      schema_version: @schema_version
    }

    key = {:trigger, trigger.id}
    :ets.insert(table, {key, trigger})

    if rule? do
      WallyWest.Store.put(key, trigger)
    else
      index_pipeline_run(pipeline_id, trigger.id)
      next_total = bump_total_runs_dispatched()
      WallyWest.Store.put_many([{key, trigger}, {{:meta, :total_runs_dispatched}, next_total}])
    end

    WallyWest.Store.sync()

    WallyWest.Events.broadcast("run_updated", %{
      id: trigger.id,
      trigger_id: trigger.id,
      pipeline_id: trigger.pipeline_id,
      pipeline_name: pipeline && Map.get(pipeline, :name),
      status: "queued",
      kind: trigger.kind,
      rule: trigger.rule,
      revision: trigger.revision,
      duration_ms: 0
    })

    unless rule?, do: WallyWest.CommitStatus.enqueue(trigger.id)

    trigger
  end

  defp ensure_flush_timer(nil) do
    Process.send_after(self(), :flush_logs, log_flush_ms())
  end

  defp ensure_flush_timer(ref) when is_reference(ref), do: ref

  defp cancel_flush_timer(state) do
    if is_reference(state.flush_timer) do
      _ = Process.cancel_timer(state.flush_timer)
    end

    drain_flush_messages()
    %{state | flush_timer: nil}
  end

  defp drain_flush_messages do
    receive do
      :flush_logs -> drain_flush_messages()
    after
      0 -> :ok
    end
  end

  defp flush_dirty_sync(state) do
    state = cancel_flush_timer(state)

    if MapSet.size(state.dirty_jobs) == 0 do
      state
    else
      rows =
        state.dirty_jobs
        |> Enum.flat_map(fn job_id ->
          case lookup(state.table, {:job, job_id}) do
            job when is_map(job) -> [{{:job, job_id}, job}]
            nil -> []
          end
        end)

      if rows != [] do
        WallyWest.Store.put_many(rows)
        WallyWest.Store.sync()
      end

      %{state | dirty_jobs: MapSet.new()}
    end
  end

  # --- Schema Migration (v0 -> v1) & Boot Reconciliation ---

  defp load_into(table) do
    ensure_secondary_tables()
    clear_secondary_indexes()
    raw_rows = WallyWest.Store.load()
    saved_total = extract_meta_total_runs(raw_rows)

    case extract_meta_version(raw_rows) do
      {:error, _} = err ->
        err

      {:ok, meta_version} ->
        meta_ok? = meta_version == @schema_version

        {migrated_map, existing_runs_count} =
          Enum.reduce(raw_rows, {%{}, 0}, fn
            {{:meta, {:gitops_upstream, _} = sub}, val}, {acc, rcnt} when is_binary(val) ->
              :ets.insert(table, {{:meta, sub}, val})
              {acc, rcnt}

            {{:meta, _}, _val}, {acc, rcnt} ->
              {acc, rcnt}

            {{kind, _id} = key, record}, {acc, rcnt}
            when kind in [:pipeline, :trigger, :job] and is_map(record) ->
              normalized = normalize_v1(kind, record)

              if kind == :job do
                put_job_ets(table, normalized)
              else
                :ets.insert(table, {key, normalized})
              end

              next_rcnt =
                if kind == :trigger and normalized.rule != true do
                  index_pipeline_run(normalized.pipeline_id, normalized.id)
                  rcnt + 1
                else
                  rcnt
                end

              if kind == :job and is_binary(Map.get(normalized, :lease_id)) do
                :ets.insert(table, {{:lease, normalized.lease_id}, normalized.id})
              end

              next_acc =
                if normalized == record do
                  acc
                else
                  Map.put(acc, key, normalized)
                end

              {next_acc, next_rcnt}

            _other, {acc, rcnt} ->
              {acc, rcnt}
          end)

        initial_total = max(saved_total || 0, existing_runs_count)
        put_total_runs_dispatched(initial_total)

        reconciled_map = reconcile(table)
        dirty_map = Map.merge(migrated_map, reconciled_map)
        rows_to_persist = Map.to_list(dirty_map)

        rows_to_persist =
          if not meta_ok? and WallyWest.Store.enabled?() do
            base_rows = [{{:meta, :schema_version}, @schema_version} | rows_to_persist]

            if initial_total > 0 do
              [{{:meta, :total_runs_dispatched}, initial_total} | base_rows]
            else
              base_rows
            end
          else
            rows_to_persist
          end

        if rows_to_persist != [] do
          WallyWest.Store.put_many(rows_to_persist)
          WallyWest.Store.sync()
        end

        {_pruned, _tmp_state} =
          do_prune_retention(
            %{table: table, dirty_jobs: MapSet.new(), flush_timer: nil},
            DateTime.utc_now(),
            MapSet.new()
          )

        sweep_inactive_scm_objects(table)

        :ok
    end
  end

  defp extract_meta_version(raw_rows) do
    case Enum.find(raw_rows, fn
           {{:meta, :schema_version}, _} -> true
           _ -> false
         end) do
      nil ->
        {:ok, nil}

      {{:meta, :schema_version}, v} when is_integer(v) and v <= @schema_version ->
        {:ok, v}

      {{:meta, :schema_version}, v} ->
        {:error, {:unsupported_schema_version, v}}
    end
  end

  defp normalize_v1(:pipeline, p) do
    p
    |> Map.put_new(:env, %{})
    |> Map.put_new(:branches, [])
    |> Map.put_new(:every_seconds, nil)
    |> Map.put_new(:schedule, nil)
    |> Map.put_new(:concurrency, nil)
    |> Map.put_new(:on, nil)
    |> Map.put_new(:parameters, [])
    |> Map.put_new(:runs_on, [])
    |> Map.put_new(:origin, :studio)
    |> Map.put_new(:provider, nil)
    |> Map.put_new(:repo, nil)
    |> Map.put_new(:file_path, nil)
    |> coerce_pipeline_origin()
    |> ensure_definition_hash()
    |> Map.put(:schema_version, @schema_version)
  end

  defp normalize_v1(:trigger, t) do
    t
    |> Map.put_new(:provider, nil)
    |> Map.put_new(:every_seconds, nil)
    |> Map.put_new(:schedule, nil)
    |> Map.put_new(:repo, nil)
    |> Map.put_new(:revision, nil)
    |> Map.put_new(:branch, Map.get(t, :revision))
    |> Map.put_new(:base_branch, nil)
    |> Map.put_new(:pr_merged, false)
    |> Map.put_new(:tag, nil)
    |> Map.put_new(:env, %{})
    |> Map.put_new(:event, nil)
    |> Map.put_new(:project_id, nil)
    |> Map.put_new(:triggered_by, nil)
    |> Map.put_new(:via_plugin, nil)
    |> Map.put_new(:rule, false)
    |> Map.put_new(:steps, nil)
    |> Map.put_new(:next_fire_at, nil)
    |> Map.put_new(:concurrency_gate, nil)
    |> Map.put_new(:upstream_trigger_id, nil)
    |> Map.put_new(:upstream_pipeline_id, nil)
    |> Map.put_new(:downstream_fired, false)
    |> Map.put(:schema_version, @schema_version)
  end

  defp normalize_v1(:job, j) do
    j
    |> Map.put_new(:superseded, false)
    |> Map.put_new(:attempt, 1)
    |> Map.put_new(:scheduler_slot, nil)
    |> Map.put_new(:runs_on, [])
    |> Map.put_new(:runner_id, nil)
    |> Map.put_new(:runner_name, nil)
    |> Map.put_new(:runner_oci_runtime, nil)
    |> Map.put_new(:lease_id, nil)
    |> Map.put_new(:lease_epoch, 0)
    |> Map.put_new(:lease_expires_at, nil)
    |> Map.put_new(:exit_code, nil)
    |> Map.put_new(:log, "")
    |> Map.put_new(:source_status, nil)
    |> Map.put_new(:error, nil)
    |> Map.put_new(:approved_by, nil)
    |> Map.put_new(:rejected_by, nil)
    |> Map.put_new(:approval_note, nil)
    |> Map.put_new(:approval_expires_at, nil)
    |> Map.put_new(:started_at, nil)
    |> Map.put_new(:finished_at, nil)
    |> Map.put_new(:tests, nil)
    |> Map.put_new(:outputs, %{})
    |> Map.put(:schema_version, @schema_version)
  end

  defp maybe_put_job_tests(job, outcome) when is_map(job) and is_map(outcome) do
    case Map.get(outcome, :tests) do
      tests when is_map(tests) -> Map.put(job, :tests, tests)
      _ -> job
    end
  end

  defp maybe_put_job_tests(job, _), do: job

  defp maybe_put_job_outputs(job, outcome) when is_map(job) and is_map(outcome) do
    if Map.get(outcome, :status) == "cancelled" do
      Map.put(job, :outputs, %{})
    else
      case Map.get(outcome, :outputs) do
        outputs when is_map(outputs) ->
          Map.put(job, :outputs, sanitize_job_outputs(outputs))

        _ ->
          Map.put_new(job, :outputs, %{})
      end
    end
  end

  defp maybe_put_job_outputs(job, _), do: Map.put_new(job, :outputs, %{})

  defp sanitize_job_outputs(outputs) when is_map(outputs) do
    outputs
    |> Enum.reduce([], fn {k, v}, acc ->
      key = String.trim(to_string(k))

      if length(acc) < 64 and WallyWest.Contract.valid_output_key?(key) and
           (is_binary(v) or is_number(v) or is_boolean(v)) do
        str_val = sanitize_utf8(to_string(v))

        bounded =
          if byte_size(str_val) > 4096 do
            sanitize_utf8(binary_part(str_val, 0, 4096))
          else
            str_val
          end

        if String.contains?(bounded, <<0>>) do
          acc
        else
          [{key, bounded} | acc]
        end
      else
        acc
      end
    end)
    |> Map.new()
  end

  defp sanitize_job_outputs(_), do: %{}

  defp coerce_pipeline_origin(pipeline) do
    case Map.get(pipeline, :origin) do
      :git -> pipeline
      :studio -> pipeline
      "git" -> Map.put(pipeline, :origin, :git)
      "studio" -> Map.put(pipeline, :origin, :studio)
      _ -> Map.put(pipeline, :origin, :studio)
    end
  end

  defp ensure_definition_hash(pipeline) do
    case Map.get(pipeline, :definition_hash) do
      hash when is_binary(hash) and hash != "" -> pipeline
      _ -> put_definition_hash(pipeline)
    end
  end

  defp put_definition_hash(pipeline) do
    Map.put(pipeline, :definition_hash, WallyWest.Contract.definition_hash(pipeline))
  end

  defp pipeline_origin(pipeline) do
    case Map.get(pipeline, :origin, :studio) do
      :git -> :git
      "git" -> :git
      _ -> :studio
    end
  end

  defp record_authorized_upstream(table, pipeline_id, on) when is_binary(pipeline_id) do
    meta_key = {:meta, {:gitops_upstream, pipeline_id}}

    case WallyWest.Upstream.spec_from_on(on) do
      %{id: origin_id} when is_binary(origin_id) and origin_id != "" ->
        :ets.insert(table, {meta_key, origin_id})
        WallyWest.Store.put(meta_key, origin_id)

      _ ->
        :ets.delete(table, meta_key)
        WallyWest.Store.delete(meta_key)
    end
  end

  defp prune_stale_authorized_upstream(table, pipeline_id, on) when is_binary(pipeline_id) do
    meta_key = {:meta, {:gitops_upstream, pipeline_id}}

    current_auth =
      case :ets.lookup(table, meta_key) do
        [{^meta_key, val}] when is_binary(val) -> val
        _ -> nil
      end

    next_ref =
      case WallyWest.Upstream.spec_from_on(on) do
        %{id: origin_id} -> origin_id
        _ -> nil
      end

    if is_binary(current_auth) and current_auth != next_ref do
      :ets.delete(table, meta_key)
      WallyWest.Store.delete(meta_key)
    end
  end

  defp bind_conflict?(_table, _id, provider, repo, _file_path)
       when provider in [nil, ""] or repo in [nil, ""],
       do: false

  defp bind_conflict?(table, id, provider, repo, file_path) do
    target_repo = canonical_repo(repo)
    target_path = WallyWest.Contract.effective_file_path(file_path)

    list_kind(table, :pipeline)
    |> Enum.any?(fn pipeline ->
      pipeline.id != id and
        Map.get(pipeline, :provider) == provider and
        is_binary(Map.get(pipeline, :repo)) and
        canonical_repo(Map.get(pipeline, :repo)) == target_repo and
        WallyWest.Contract.effective_file_path(Map.get(pipeline, :file_path)) == target_path
    end)
  end

  defp should_override_step_revision?(_source, _trigger_provider, trigger_repo)
       when trigger_repo in [nil, ""],
       do: true

  defp should_override_step_revision?(source, trigger_provider, trigger_repo)
       when is_map(source) and is_binary(trigger_repo) do
    src_provider = Map.get(source, :provider) || Map.get(source, "provider")
    src_repo = Map.get(source, :repo) || Map.get(source, "repo")

    provider_matches? =
      trigger_provider in [nil, ""] or src_provider == trigger_provider

    provider_matches? and is_binary(src_repo) and
      canonical_repo(src_repo) == canonical_repo(trigger_repo)
  end

  defp canonical_repo(repo) when is_binary(repo) do
    repo
    |> String.trim()
    |> String.replace_suffix(".git", "")
    |> String.downcase()
  end

  defp reconcile(table) do
    now = DateTime.utc_now()

    reconciled_jobs =
      Enum.reduce(list_kind(table, :job), %{}, fn job, acc ->
        if job.status == "running" do
          note = "interrompido: o processo reiniciou"
          clock = Calendar.strftime(now, "%H:%M:%S")
          raw_base = to_string(job.log)
          had_marker? = has_truncation_marker?(raw_base)
          base = strip_truncation_markers(raw_base)
          note_line = clock <> " " <> note

          merged =
            if String.trim(base) == "" do
              note_line
            else
              String.trim_trailing(base) <> "\n" <> note_line
            end

          merged = if had_marker?, do: merged <> @truncation_marker, else: merged
          log = truncate_log(merged, job_log_limit(job))

          updated =
            %{
              job
              | status: "failed",
                error: "INTERRUPTED",
                exit_code: nil,
                scheduler_slot: nil,
                finished_at: now,
                log: log
            }
            |> Map.put(:schema_version, @schema_version)
            |> WallyWest.LogStore.offload_terminal_job()

          key = {:job, job.id}
          put_job_ets(table, updated)
          Map.put(acc, key, updated)
        else
          acc
        end
      end)

    Enum.reduce(list_kind(table, :trigger), reconciled_jobs, fn trigger, acc ->
      if trigger.rule and not match?(%DateTime{}, Map.get(trigger, :next_fire_at)) and
           agenda?(trigger) do
        updated =
          trigger
          |> Map.put(:next_fire_at, initial_next_fire(trigger, now))
          |> Map.put(:schema_version, @schema_version)

        key = {:trigger, trigger.id}
        :ets.insert(table, {key, updated})
        Map.put(acc, key, updated)
      else
        acc
      end
    end)
  end

  # --- Configurable Retention Pruning ---

  defp do_prune_retention(state, now, exclude_job_ids) do
    max_runs = retention_runs()
    max_days = retention_days()
    tiered_active? = WallyWest.TieredStorage.enabled?()
    pipelines_by_id = Map.new(list_kind(state.table, :pipeline), &{&1.id, &1})

    any_pipeline_keep? =
      Enum.any?(pipelines_by_id, fn {_id, pipeline} ->
        is_integer(pipeline_keep_runs(pipeline)) or is_integer(pipeline_keep_days(pipeline))
      end)

    if is_nil(max_runs) and is_nil(max_days) and not any_pipeline_keep? and not tiered_active? do
      {0, state}
    else
      all_triggers = list_kind(state.table, :trigger)
      rule_ids = all_triggers |> Enum.filter(&(&1.rule == true)) |> MapSet.new(& &1.id)
      run_triggers = Enum.reject(all_triggers, &(&1.rule == true))
      triggers_by_id = Map.new(run_triggers, &{&1.id, &1})

      jobs = list_kind(state.table, :job)
      jobs_by_trigger = Enum.group_by(jobs, & &1.trigger_id)

      candidate_ids =
        (Map.keys(triggers_by_id) ++ Map.keys(jobs_by_trigger))
        |> Enum.reject(&(is_nil(&1) or MapSet.member?(rule_ids, &1)))
        |> Enum.uniq()

      eligible_runs =
        Enum.flat_map(candidate_ids, fn run_id ->
          trigger = Map.get(triggers_by_id, run_id)
          run_jobs = Map.get(jobs_by_trigger, run_id, [])

          case evaluate_run_for_retention(
                 run_id,
                 trigger,
                 run_jobs,
                 pipelines_by_id,
                 exclude_job_ids
               ) do
            {:eligible, entry} -> [entry]
            :keep -> []
          end
        end)

      to_prune = select_runs_to_prune(eligible_runs, pipelines_by_id, max_runs, max_days, now)

      if to_prune == [] do
        {0, state}
      else
        if WallyWest.TieredStorage.cold_archive_enabled?() do
          _ = WallyWest.ColdArchive.archive_runs(to_prune, pipelines_by_id)
        end

        keys_to_delete =
          Enum.flat_map(to_prune, fn entry ->
            trigger_keys = if is_map(entry.trigger), do: [{:trigger, entry.run_id}], else: []
            job_keys = Enum.map(entry.jobs, &{:job, &1.id})
            trigger_keys ++ job_keys
          end)

        pruned_job_ids =
          to_prune
          |> Enum.flat_map(fn entry -> Enum.map(entry.jobs, & &1.id) end)
          |> MapSet.new()

        Enum.each(to_prune, fn entry ->
          unindex_pipeline_run(entry.pipeline_id, entry.run_id)

          Enum.each(entry.jobs, fn j ->
            unindex_job_secondary(j)
            if lid = Map.get(j, :lease_id), do: :ets.delete(state.table, {:lease, lid})
          end)
        end)

        Enum.each(keys_to_delete, &:ets.delete(state.table, &1))
        WallyWest.Store.delete_many(keys_to_delete)
        WallyWest.Store.sync()
        Enum.each(to_prune, &purge_run_artifacts(&1.run_id))

        next_dirty = MapSet.difference(state.dirty_jobs, pruned_job_ids)
        {length(to_prune), %{state | dirty_jobs: next_dirty}}
      end
    end
  end

  defp evaluate_run_for_retention(run_id, trigger, run_jobs, pipelines_by_id, exclude_job_ids) do
    active_jobs = Enum.reject(run_jobs, &(Map.get(&1, :superseded, false) == true))

    pipeline_id =
      cond do
        is_map(trigger) -> trigger.pipeline_id
        run_jobs != [] -> hd(run_jobs).pipeline_id
        true -> nil
      end

    pipeline = Map.get(pipelines_by_id, pipeline_id)
    steps = WallyWest.Run.graph_steps(trigger, pipeline, run_jobs)
    derived_status = WallyWest.Run.derive(%{steps: steps}, run_jobs)

    excluded? = Enum.any?(run_jobs, &MapSet.member?(exclude_job_ids, &1.id))

    has_active_job? =
      Enum.any?(active_jobs, &(&1.status in ["queued", "running", "waiting_approval"]))

    cond do
      excluded? ->
        :keep

      has_active_job? ->
        :keep

      derived_status not in ["succeeded", "failed", "cancelled"] ->
        :keep

      WallyWest.Run.has_pending_ready_step?(steps, active_jobs) ->
        :keep

      true ->
        inserted_at = run_inserted_at(trigger, run_jobs)
        max_finished = run_max_finished_at(run_jobs)
        ref_at = max_finished || inserted_at

        {:eligible,
         %{
           run_id: run_id,
           pipeline_id: pipeline_id,
           trigger: trigger,
           jobs: run_jobs,
           inserted_unix_us: DateTime.to_unix(inserted_at, :microsecond),
           ref_at: ref_at
         }}
    end
  end

  defp select_runs_to_prune(eligible_runs, pipelines_by_id, max_runs, max_days, now) do
    tiered_active? = WallyWest.TieredStorage.enabled?()

    default_keep =
      if tiered_active? do
        WallyWest.TieredStorage.default_pipeline_keep_runs()
      else
        nil
      end

    {pipeline_prunes, global_pool} =
      eligible_runs
      |> Enum.group_by(& &1.pipeline_id)
      |> Enum.reduce({[], []}, fn {pipeline_id, runs}, {prunes, globals} ->
        pipeline = Map.get(pipelines_by_id, pipeline_id)
        keep_runs = pipeline_keep_runs(pipeline) || default_keep
        keep_days = pipeline_keep_days(pipeline)
        sorted = sort_runs_newest(runs)

        if is_integer(keep_runs) or is_integer(keep_days) do
          effective_days = if tiered_active?, do: keep_days || max_days, else: keep_days
          {prunes ++ prune_by_limits(sorted, keep_runs, effective_days, now), globals}
        else
          {prunes, globals ++ runs}
        end
      end)

    global_prunes = prune_by_limits(sort_runs_newest(global_pool), max_runs, max_days, now)

    (pipeline_prunes ++ global_prunes)
    |> Enum.uniq_by(& &1.run_id)
  end

  defp sort_runs_newest(runs) do
    Enum.sort_by(runs, fn entry -> {entry.inserted_unix_us, entry.run_id} end, :desc)
  end

  defp prune_by_limits(sorted_newest, max_runs, max_days, now) do
    excess_by_count =
      if is_integer(max_runs) and max_runs >= 1 do
        Enum.drop(sorted_newest, max_runs)
      else
        []
      end

    expired_by_age =
      if is_integer(max_days) and max_days >= 1 do
        cutoff = DateTime.add(now, -max_days * 86_400, :second)

        Enum.filter(sorted_newest, fn entry ->
          DateTime.compare(entry.ref_at, cutoff) == :lt
        end)
      else
        []
      end

    excess_by_count ++ expired_by_age
  end

  defp pipeline_keep_runs(pipeline) when is_map(pipeline) do
    case Map.get(pipeline, :keep_runs) || Map.get(pipeline, "keep_runs") do
      n when is_integer(n) and n >= 1 and n <= 200 -> n
      _ -> nil
    end
  end

  defp pipeline_keep_runs(_), do: nil

  defp pipeline_keep_days(pipeline) when is_map(pipeline) do
    case Map.get(pipeline, :keep_days) || Map.get(pipeline, "keep_days") do
      n when is_integer(n) and n >= 1 and n <= 365 -> n
      _ -> nil
    end
  end

  defp pipeline_keep_days(_), do: nil

  defp run_inserted_at(%{inserted_at: %DateTime{} = at}, _jobs), do: at

  defp run_inserted_at(_trigger, jobs) do
    jobs
    |> Enum.map(&Map.get(&1, :inserted_at))
    |> Enum.filter(&match?(%DateTime{}, &1))
    |> Enum.sort(DateTime)
    |> List.first() || ~U[1970-01-01 00:00:00Z]
  end

  defp run_max_finished_at(jobs) do
    jobs
    |> Enum.map(&Map.get(&1, :finished_at))
    |> Enum.filter(&match?(%DateTime{}, &1))
    |> Enum.sort({:desc, DateTime})
    |> List.first()
  end

  defp purge_run_artifacts(trigger_id) when is_binary(trigger_id) do
    trimmed = String.trim(trigger_id)

    case WallyWest.Artifacts.run_dir(trimmed) do
      {:ok, candidate} ->
        if File.exists?(candidate) do
          _ = File.rm_rf(candidate)
        end

      :error ->
        :ok
    end

    if WallyWest.Storage.postgres?() do
      _ = WallyWest.Storage.Postgres.delete_run_artifacts_meta(trimmed)
    end

    _ = WallyWest.ArtifactS3.delete_run(trimmed)
    _ = WallyWest.LogStore.delete_run(trimmed)
    _ = WallyWest.Scm.cleanup_run_objects(trimmed)
    :ok
  end

  defp purge_run_artifacts(_), do: :ok

  defp sweep_inactive_scm_objects(table) do
    active_job_runs =
      list_kind(table, :job)
      |> Enum.filter(fn job ->
        not Map.get(job, :superseded, false) and
          job.status in ["queued", "running", "waiting_approval"] and
          is_binary(job.trigger_id)
      end)
      |> MapSet.new(& &1.trigger_id)

    held_runs =
      list_kind(table, :trigger)
      |> Enum.filter(fn t ->
        t.rule != true and Map.get(t, :concurrency_gate) == "held" and is_binary(t.id)
      end)
      |> MapSet.new(& &1.id)

    WallyWest.Scm.sweep_orphan_run_objects(MapSet.union(active_job_runs, held_runs))
  end

  defp maybe_notify_job(table, event, job) do
    pipeline_name =
      case lookup(table, {:pipeline, Map.get(job, :pipeline_id)}) do
        %{name: name} when is_binary(name) -> name
        _ -> Map.get(job, :pipeline_id)
      end

    WallyWest.Notifications.notify_job_async(event, job, pipeline_name)
  end

  defp expire_gate_job(state, job, now) do
    expire_line = "gate expirado"
    next_log = append_audit_line(job.log, expire_line, job_log_limit(job))
    delta = compute_log_delta(job.log, next_log)

    updated =
      job
      |> Map.merge(%{
        status: "failed",
        error: "GATE_EXPIRED",
        log: next_log,
        finished_at: now,
        schema_version: @schema_version
      })

    maybe_broadcast_job_log(updated, delta)
    persisted = WallyWest.LogStore.offload_terminal_job(updated)
    put_job_ets(state.table, persisted)
    state = %{state | dirty_jobs: MapSet.put(state.dirty_jobs, job.id)} |> flush_dirty_sync()
    {_pruned, state} = do_prune_retention(state, now, MapSet.new())
    WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(persisted))
    broadcast_run_updated_for_job(state.table, persisted)
    maybe_notify_job(state.table, "job.failed", persisted)
    WallyWest.CommitStatus.enqueue(persisted.trigger_id)
    {persisted, state}
  end

  defp expire_lease_job(state, job, now_dt) do
    next_epoch = Map.get(job, :lease_epoch, 1) + 1
    expire_line = "lease do runner expirado"
    next_log = append_audit_line(job.log, expire_line, job_log_limit(job))
    delta = compute_log_delta(job.log, next_log)

    duration_ms =
      case job.started_at do
        %DateTime{} = st -> max(DateTime.diff(now_dt, st, :millisecond), 0)
        _ -> 0
      end

    outcome = %{
      status: "failed",
      exit_code: nil,
      error: "RUNNER_LEASE_EXPIRED",
      log: expire_line
    }

    updated =
      job
      |> Map.merge(%{
        status: "failed",
        error: "RUNNER_LEASE_EXPIRED",
        exit_code: nil,
        lease_epoch: next_epoch,
        lease_expires_at: nil,
        log: next_log,
        finished_at: now_dt,
        schema_version: @schema_version
      })

    maybe_broadcast_job_log(updated, delta)
    persisted = WallyWest.LogStore.offload_terminal_job(updated)
    put_job_ets(state.table, persisted)
    state = %{state | dirty_jobs: MapSet.put(state.dirty_jobs, job.id)} |> flush_dirty_sync()
    {_pruned, state} = do_prune_retention(state, now_dt, MapSet.new([job.id]))
    WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(persisted))
    broadcast_run_updated_for_job(state.table, persisted)
    WallyWest.Proc.emit_finish(persisted, outcome, duration_ms)
    maybe_notify_job(state.table, "job.failed", persisted)
    WallyWest.CommitStatus.enqueue(persisted.trigger_id)
    WallyWest.Runners.notify_lease_closed(Map.get(job, :runner_id))
    {persisted, state}
  end

  defp lookup_job_by_lease(table, lease_id) when is_binary(lease_id) do
    case lookup(table, {:lease, lease_id}) do
      job_id when is_binary(job_id) -> lookup(table, {:job, job_id})
      _ -> nil
    end
  end

  defp lookup_job_by_lease(_table, _), do: nil

  defp verify_lease_in_table(table, lease_id, runner_id, lease_epoch) do
    case lookup_job_by_lease(table, lease_id) do
      nil ->
        {:error, :lease_not_found}

      %{runner_id: owner_id} when owner_id != runner_id ->
        {:error, :runner_unauthorized}

      %{lease_epoch: current_epoch}
      when is_integer(lease_epoch) and current_epoch != lease_epoch ->
        {:error, :stale_lease}

      %{status: status} when status != "running" ->
        {:error, :stale_lease}

      job ->
        {:ok, job}
    end
  end

  defp find_step_in_records(trigger, pipeline, step_key) do
    steps =
      cond do
        is_map(trigger) and is_list(Map.get(trigger, :steps)) and trigger.steps != [] ->
          trigger.steps

        is_map(pipeline) and is_list(Map.get(pipeline, :steps)) ->
          pipeline.steps

        true ->
          []
      end

    Enum.find(steps, &(&1.key == step_key))
  end

  defp append_incremental_log(existing, chunk, limit) when is_binary(chunk) do
    trimmed_chunk = String.trim_trailing(chunk, "\n")

    if trimmed_chunk == "" do
      to_string(existing || "")
    else
      stamped = stamp_merge("", trimmed_chunk, limit)

      case to_string(existing || "") do
        "" -> stamped
        prev -> truncate_log(String.trim_trailing(prev, "\n") <> "\n" <> stamped, limit)
      end
    end
  end

  defp normalize_triggered_by(nil), do: nil

  defp normalize_triggered_by(identity) when is_map(identity) and not is_struct(identity) do
    %{
      method: stringify_identity(Map.get(identity, :method) || Map.get(identity, "method")),
      principal_id:
        stringify_identity(Map.get(identity, :principal_id) || Map.get(identity, "principal_id")),
      email: stringify_identity(Map.get(identity, :email) || Map.get(identity, "email")),
      roles: identity_roles(Map.get(identity, :roles) || Map.get(identity, "roles"))
    }
  end

  defp normalize_triggered_by(_), do: nil

  defp normalize_via_plugin(id) when is_binary(id) do
    trimmed = String.trim(id)
    if trimmed == "", do: nil, else: trimmed
  end

  defp normalize_via_plugin(_), do: nil

  defp stringify_identity(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  defp stringify_identity(_), do: nil

  defp identity_roles(roles) when is_list(roles), do: Enum.map(roles, &to_string/1)
  defp identity_roles(_), do: []

  defp parse_gate_audit(audit) when is_map(audit) do
    actor = sanitize_audit_field(Map.get(audit, "actor", Map.get(audit, :actor)), 64)
    note = sanitize_audit_field(Map.get(audit, "note", Map.get(audit, :note)), 280)
    {actor, note}
  end

  defp parse_gate_audit(_), do: {nil, nil}

  defp sanitize_audit_field(val, max_chars) when is_binary(val) do
    cleaned =
      val
      |> String.replace(~r/[\r\n\x00]+/, " ")
      |> String.trim()
      |> String.slice(0, max_chars)
      |> String.trim()

    if cleaned == "", do: nil, else: cleaned
  end

  defp sanitize_audit_field(_, _max_chars), do: nil

  defp format_gate_audit_line(prefix, nil, nil), do: prefix
  defp format_gate_audit_line(prefix, actor, nil), do: "#{prefix} por #{actor}"
  defp format_gate_audit_line(prefix, nil, note), do: "#{prefix} — #{note}"
  defp format_gate_audit_line(prefix, actor, note), do: "#{prefix} por #{actor} — #{note}"

  defp append_audit_line(existing, msg, limit) do
    stamped = stamp_merge("", msg, limit)

    case to_string(existing || "") do
      "" -> stamped
      prev -> truncate_log(String.trim_trailing(prev, "\n") <> "\n" <> stamped, limit)
    end
  end

  defp compute_log_delta(old_log, new_log) do
    prev = to_string(old_log || "")
    curr = to_string(new_log || "")

    cond do
      curr == "" or curr == prev ->
        ""

      prev == "" ->
        curr

      String.starts_with?(curr, prev) ->
        binary_part(curr, byte_size(prev), byte_size(curr) - byte_size(prev))

      true ->
        prev_body = strip_truncation_markers(prev)

        if prev_body != "" and String.starts_with?(curr, prev_body) do
          binary_part(curr, byte_size(prev_body), byte_size(curr) - byte_size(prev_body))
        else
          curr
        end
    end
  end

  defp broadcast_run_updated_for_job(table, %{trigger_id: trigger_id, pipeline_id: pipeline_id})
       when is_binary(trigger_id) and is_binary(pipeline_id) do
    case lookup(table, {:trigger, trigger_id}) do
      %{rule: true} ->
        :ok

      trigger when is_map(trigger) ->
        pipeline = lookup(table, {:pipeline, pipeline_id})

        run_jobs = lookup_jobs_for_trigger_ets(table, trigger_id)

        steps =
          cond do
            is_list(Map.get(trigger, :steps)) and Map.get(trigger, :steps) != [] ->
              trigger.steps

            is_map(pipeline) and is_list(Map.get(pipeline, :steps)) ->
              pipeline.steps

            true ->
              []
          end

        status = WallyWest.Run.derive(%{steps: steps}, run_jobs)

        total_ms =
          run_jobs
          |> Enum.reject(&(Map.get(&1, :superseded, false) == true))
          |> Enum.reduce(0, fn j, acc ->
            case duration_ms(j) do
              ms when is_integer(ms) and ms > 0 -> acc + ms
              _ -> acc
            end
          end)

        WallyWest.Events.broadcast("run_updated", %{
          id: trigger_id,
          trigger_id: trigger_id,
          pipeline_id: pipeline_id,
          pipeline_name: pipeline && Map.get(pipeline, :name),
          status: status,
          revision: Map.get(trigger, :revision),
          duration_ms: total_ms
        })

      _ ->
        :ok
    end
  end

  defp broadcast_run_updated_for_job(_table, _job), do: :ok

  defp maybe_broadcast_job_log(_job, ""), do: :ok

  defp maybe_broadcast_job_log(job, delta) when is_binary(delta) do
    bytes =
      case Map.get(job, :log_bytes) do
        n when is_integer(n) and n >= 0 -> n
        _ -> byte_size(job.log || "")
      end

    WallyWest.Events.broadcast("job_log", %{
      id: job.id,
      pipeline_id: job.pipeline_id,
      trigger_id: job.trigger_id,
      step_key: job.step_key,
      status: job.status,
      log_bytes: bytes,
      delta: delta
    })
  end

  # --- Log Stamping & UTF-8 Boundary Helpers ---

  defp source_status(outcome, job) do
    if Map.has_key?(outcome, :source_status), do: outcome.source_status, else: job.source_status
  end

  defp stamp_merge(_existing, incoming, _limit) when incoming in [nil, ""], do: ""

  defp stamp_merge(existing, incoming, limit) do
    clock = Calendar.strftime(DateTime.utc_now(), "%H:%M:%S")
    clean_existing = sanitize_utf8(to_string(existing || ""))
    clean_incoming = sanitize_utf8(to_string(incoming))
    had_marker? = has_truncation_marker?(clean_existing) or has_truncation_marker?(clean_incoming)

    previous =
      clean_existing
      |> strip_truncation_markers()
      |> String.split("\n")

    incoming_lines =
      clean_incoming
      |> strip_truncation_markers()
      |> String.split("\n")

    {lines, _rest} =
      Enum.map_reduce(incoming_lines, previous, fn line, prev ->
        apply_stamp(line, prev, clock)
      end)

    joined = Enum.join(lines, "\n")
    joined = if had_marker?, do: joined <> @truncation_marker, else: joined
    truncate_log(joined, limit)
  end

  defp job_log_limit(job) when is_map(job) do
    global = max_log_bytes()

    case Map.get(job, :max_log_bytes) do
      n when is_integer(n) and n > 0 -> min(n, global)
      _ -> global
    end
  end

  defp has_truncation_marker?(text) when is_binary(text) do
    String.contains?(text, "[log truncado]")
  end

  defp strip_truncation_markers(text) when is_binary(text) do
    Regex.replace(~r/\n?(?:\d{2}:\d{2}:\d{2} )?\[log truncado\]/, text, "")
  end

  defp utf8_prefix(_bin, budget) when budget <= 0, do: ""

  defp utf8_prefix(bin, budget) when byte_size(bin) <= budget, do: bin

  defp utf8_prefix(bin, budget) do
    cut = rewind_utf8_continuation(bin, budget)
    binary_part(bin, 0, cut)
  end

  defp rewind_utf8_continuation(_bin, 0), do: 0

  defp rewind_utf8_continuation(bin, pos) do
    byte = :binary.at(bin, pos)

    if Bitwise.band(byte, 0b1100_0000) == 0b1000_0000 do
      rewind_utf8_continuation(bin, pos - 1)
    else
      pos
    end
  end

  defp apply_stamp(line, [head | tail], clock) do
    same = unstamp(line) == unstamp(head)

    cond do
      same and stamped?(head) ->
        {head, tail}

      same and stamped?(line) ->
        {line, tail}

      same ->
        {stamp_line(line, clock), tail}

      stamped?(line) ->
        {line, [head | tail]}

      true ->
        {stamp_line(line, clock), [head | tail]}
    end
  end

  defp apply_stamp(line, [], clock) do
    {if(stamped?(line), do: line, else: stamp_line(line, clock)), []}
  end

  defp stamp_line("", _clock), do: ""
  defp stamp_line(line, clock), do: clock <> " " <> line

  defp stamped?(line), do: Regex.match?(~r/^\d{2}:\d{2}:\d{2} /, line)

  defp unstamp(line) do
    case Regex.run(~r/^\d{2}:\d{2}:\d{2} (.*)$/, line) do
      [_, rest] -> rest
      _ -> line
    end
  end

  defp lookup(table, key) do
    case :ets.lookup(table, key) do
      [{^key, value}] -> value
      [] -> nil
    end
  end

  defp list_kind(table, kind) when kind in [:pipeline, :trigger, :job] do
    :ets.select(table, [{{{kind, :_}, :"$1"}, [], [:"$1"]}])
  end

  # Manual may pin a branch name (`main`) or a SHA. Webhook must pin the event
  # SHA (`checkout_sha` / `after`) so concurrent pushes cannot race on `@main`.
  defp freeze_source_revision?(true, _kind, _revision, _steps), do: false

  defp freeze_source_revision?(false, kind, revision, steps)
       when kind in ["manual", "webhook", "pipeline"] and is_binary(revision) and revision != "" and
              is_list(steps),
       do: true

  defp freeze_source_revision?(_rule?, _kind, _revision, _steps), do: false

  defp agenda?(trigger) when is_map(trigger) do
    is_map(Map.get(trigger, :schedule)) or
      (is_integer(Map.get(trigger, :every_seconds)) and Map.get(trigger, :every_seconds) >= 1)
  end

  defp initial_next_fire(attrs, %DateTime{} = now) when is_map(attrs) do
    schedule = Map.get(attrs, :schedule)
    seconds = Map.get(attrs, :every_seconds)

    cond do
      is_map(schedule) ->
        WallyWest.Cron.next_after(schedule, now)

      is_integer(seconds) and seconds >= 1 ->
        DateTime.add(now, seconds, :second)

      true ->
        nil
    end
  end

  defp next_fire_after(rule, %DateTime{} = now) when is_map(rule) do
    initial_next_fire(rule, now)
  end

  defp parse_pos_int_env(var_name) do
    case System.get_env(var_name) do
      val when is_binary(val) ->
        case Integer.parse(String.trim(val)) do
          {n, ""} when n > 0 -> n
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp extract_meta_total_runs(raw_rows) do
    case Enum.find(raw_rows, fn
           {{:meta, :total_runs_dispatched}, _} -> true
           _ -> false
         end) do
      {{:meta, :total_runs_dispatched}, n} when is_integer(n) and n >= 0 -> n
      _ -> nil
    end
  end

  defp total_runs_counter_ref do
    case :persistent_term.get(@total_runs_counter_key, nil) do
      nil ->
        ref = :atomics.new(1, signed: false)
        :persistent_term.put(@total_runs_counter_key, ref)
        ref

      ref ->
        ref
    end
  end

  defp read_total_runs_dispatched do
    :atomics.get(total_runs_counter_ref(), 1)
  end

  defp put_total_runs_dispatched(n) when is_integer(n) and n >= 0 do
    :atomics.put(total_runs_counter_ref(), 1, n)
    :ok
  end

  defp bump_total_runs_dispatched do
    :atomics.add_get(total_runs_counter_ref(), 1, 1)
  end

  defp ensure_pipeline_runs_table do
    case :ets.whereis(@pipeline_runs_table) do
      :undefined ->
        :ets.new(@pipeline_runs_table, [
          :named_table,
          :bag,
          :protected,
          read_concurrency: true
        ])

      tid ->
        tid
    end
  end

  defp clear_pipeline_runs_index do
    if :ets.whereis(@pipeline_runs_table) != :undefined do
      :ets.delete_all_objects(@pipeline_runs_table)
    end

    :ok
  end

  defp index_pipeline_run(pipeline_id, trigger_id)
       when is_binary(pipeline_id) and is_binary(trigger_id) do
    if :ets.whereis(@pipeline_runs_table) != :undefined do
      :ets.insert(@pipeline_runs_table, {pipeline_id, trigger_id})
    end

    :ok
  end

  defp index_pipeline_run(_, _), do: :ok

  defp delete_pipeline_runs_index(pipeline_id) when is_binary(pipeline_id) do
    if :ets.whereis(@pipeline_runs_table) != :undefined do
      :ets.delete(@pipeline_runs_table, pipeline_id)
    end

    :ok
  end

  defp unindex_pipeline_run(pipeline_id, trigger_id)
       when is_binary(pipeline_id) and is_binary(trigger_id) do
    if :ets.whereis(@pipeline_runs_table) != :undefined do
      :ets.delete_object(@pipeline_runs_table, {pipeline_id, trigger_id})
    end

    :ok
  end

  defp unindex_pipeline_run(_, trigger_id) when is_binary(trigger_id) do
    unindex_trigger_run(trigger_id)
  end

  defp unindex_pipeline_run(_, _), do: :ok

  defp unindex_trigger_run(trigger_id) when is_binary(trigger_id) do
    if :ets.whereis(@pipeline_runs_table) != :undefined do
      :ets.match_delete(@pipeline_runs_table, {:_, trigger_id})
    end

    :ok
  end

  # --- O(1) / O(log N) Secondary ETS Indexes (:dets mode) ---

  defp ensure_secondary_tables do
    ensure_pipeline_runs_table()
    ensure_ready_jobs_table()
    ensure_trigger_jobs_table()
    ensure_running_runner_jobs_table()
    ensure_running_workspace_jobs_table()
    :ok
  end

  defp ensure_ready_jobs_table do
    case :ets.whereis(@ready_jobs_table) do
      :undefined ->
        :ets.new(@ready_jobs_table, [
          :named_table,
          :ordered_set,
          :public,
          read_concurrency: true
        ])

      tid ->
        tid
    end
  end

  defp ensure_trigger_jobs_table do
    case :ets.whereis(@trigger_jobs_table) do
      :undefined ->
        :ets.new(@trigger_jobs_table, [
          :named_table,
          :bag,
          :public,
          read_concurrency: true
        ])

      tid ->
        tid
    end
  end

  defp ensure_running_runner_jobs_table do
    case :ets.whereis(@running_runner_jobs_table) do
      :undefined ->
        :ets.new(@running_runner_jobs_table, [
          :named_table,
          :bag,
          :public,
          read_concurrency: true
        ])

      tid ->
        tid
    end
  end

  defp ensure_running_workspace_jobs_table do
    case :ets.whereis(@running_workspace_jobs_table) do
      :undefined ->
        :ets.new(@running_workspace_jobs_table, [
          :named_table,
          :set,
          :public,
          read_concurrency: true
        ])

      tid ->
        tid
    end
  end

  defp clear_secondary_indexes do
    clear_pipeline_runs_index()

    Enum.each(
      [
        @ready_jobs_table,
        @trigger_jobs_table,
        @running_runner_jobs_table,
        @running_workspace_jobs_table
      ],
      fn tbl ->
        if :ets.whereis(tbl) != :undefined do
          :ets.delete_all_objects(tbl)
        end
      end
    )

    :ok
  end

  defp job_inserted_unix_us(%{inserted_at: %DateTime{} = dt}) do
    DateTime.to_unix(dt, :microsecond)
  end

  defp job_inserted_unix_us(_), do: 0

  defp put_job_ets(table, %{id: job_id} = new_job) when is_binary(job_id) do
    old_job = lookup(table, {:job, job_id})
    :ets.insert(table, {{:job, job_id}, new_job})
    sync_job_secondary_indexes(old_job, new_job)
    :ok
  end

  defp sync_job_secondary_indexes(nil, new_job) when is_map(new_job) do
    index_job_secondary(new_job)
  end

  defp sync_job_secondary_indexes(old_job, new_job) when is_map(old_job) and is_map(new_job) do
    same_index_fields? =
      old_job.status == new_job.status and
        Map.get(old_job, :superseded, false) == Map.get(new_job, :superseded, false) and
        Map.get(old_job, :runner_id) == Map.get(new_job, :runner_id) and
        Map.get(old_job, :workspace_id) == Map.get(new_job, :workspace_id) and
        Map.get(old_job, :trigger_id) == Map.get(new_job, :trigger_id) and
        Map.get(old_job, :runs_on) == Map.get(new_job, :runs_on) and
        job_inserted_unix_us(old_job) == job_inserted_unix_us(new_job)

    if same_index_fields? do
      :ok
    else
      unindex_job_secondary(old_job)
      index_job_secondary(new_job)
    end
  end

  defp index_job_secondary(%{id: job_id} = job) when is_binary(job_id) do
    if is_binary(Map.get(job, :trigger_id)) and :ets.whereis(@trigger_jobs_table) != :undefined do
      :ets.insert(@trigger_jobs_table, {job.trigger_id, job_id})
    end

    if job.status == "queued" and not Map.get(job, :superseded, false) and
         :ets.whereis(@ready_jobs_table) != :undefined do
      ready_key = {job_inserted_unix_us(job), job_id}
      runs_on = Map.get(job, :runs_on) || []
      :ets.insert(@ready_jobs_table, {ready_key, runs_on})
    end

    if job.status == "running" and not Map.get(job, :superseded, false) and
         :ets.whereis(@running_workspace_jobs_table) != :undefined do
      ws = WallyWest.Workspaces.normalize_workspace_id(Map.get(job, :workspace_id))
      :ets.insert(@running_workspace_jobs_table, {job_id, ws})
    end

    runner_id = Map.get(job, :runner_id)

    if job.status == "running" and is_binary(runner_id) and runner_id != "" and
         :ets.whereis(@running_runner_jobs_table) != :undefined do
      :ets.insert(@running_runner_jobs_table, {runner_id, job_id})
    end

    :ok
  end

  defp unindex_job_secondary(%{id: job_id} = job) when is_binary(job_id) do
    if :ets.whereis(@ready_jobs_table) != :undefined do
      :ets.delete(@ready_jobs_table, {job_inserted_unix_us(job), job_id})
    end

    if :ets.whereis(@running_workspace_jobs_table) != :undefined do
      :ets.delete(@running_workspace_jobs_table, job_id)
    end

    if is_binary(Map.get(job, :trigger_id)) and :ets.whereis(@trigger_jobs_table) != :undefined do
      :ets.delete_object(@trigger_jobs_table, {job.trigger_id, job_id})
    end

    runner_id = Map.get(job, :runner_id)

    if is_binary(runner_id) and runner_id != "" and
         :ets.whereis(@running_runner_jobs_table) != :undefined do
      :ets.delete_object(@running_runner_jobs_table, {runner_id, job_id})
    end

    :ok
  end

  defp unindex_job_secondary(_), do: :ok

  defp has_queued_for_ets?(runner_tags) when is_list(runner_tags) do
    if :ets.whereis(@ready_jobs_table) != :undefined do
      walk_ready_tags(:ets.first(@ready_jobs_table), runner_tags)
    else
      false
    end
  rescue
    ArgumentError -> false
  end

  defp walk_ready_tags(:"$end_of_table", _runner_tags), do: false

  defp walk_ready_tags(key, runner_tags) do
    case :ets.lookup(@ready_jobs_table, key) do
      [{^key, runs_on}] ->
        if WallyWest.Runners.tags_match?(runs_on, runner_tags) do
          true
        else
          walk_ready_tags(:ets.next(@ready_jobs_table, key), runner_tags)
        end

      [] ->
        walk_ready_tags(:ets.next(@ready_jobs_table, key), runner_tags)
    end
  end

  defp find_first_ready_job(table, predicate) when is_function(predicate, 2) do
    if :ets.whereis(@ready_jobs_table) != :undefined do
      candidates = collect_ready_jobs(:ets.first(@ready_jobs_table), table, predicate, [])
      running_counts = ets_running_counts_by_workspace(table)

      case WallyWest.Workspaces.select_next_fair_job(candidates, running_counts) do
        %{job: job} -> job
        _ -> nil
      end
    else
      nil
    end
  end

  defp collect_ready_jobs(:"$end_of_table", _table, _predicate, acc), do: Enum.reverse(acc)

  defp collect_ready_jobs({_ts, job_id} = key, table, predicate, acc) do
    next_key = :ets.next(@ready_jobs_table, key)

    case :ets.lookup(@ready_jobs_table, key) do
      [{^key, runs_on}] ->
        case lookup(table, {:job, job_id}) do
          %{status: "queued"} = job ->
            if Map.get(job, :superseded, false) do
              :ets.delete(@ready_jobs_table, key)
              collect_ready_jobs(next_key, table, predicate, acc)
            else
              if predicate.(runs_on, job) do
                cand = %{
                  id: job.id,
                  workspace_id:
                    WallyWest.Workspaces.normalize_workspace_id(Map.get(job, :workspace_id)),
                  priority: WallyWest.Workspaces.normalize_priority(Map.get(job, :priority)),
                  inserted_at: job.inserted_at,
                  job: job
                }

                collect_ready_jobs(next_key, table, predicate, [cand | acc])
              else
                collect_ready_jobs(next_key, table, predicate, acc)
              end
            end

          _ ->
            :ets.delete(@ready_jobs_table, key)
            collect_ready_jobs(next_key, table, predicate, acc)
        end

      [] ->
        collect_ready_jobs(next_key, table, predicate, acc)
    end
  end

  defp find_first_ready_job_bundle(table, runner_tags, runner_rec) do
    if :ets.whereis(@ready_jobs_table) != :undefined do
      candidates =
        collect_ready_bundles(:ets.first(@ready_jobs_table), table, runner_tags, runner_rec, [])

      running_counts = ets_running_counts_by_workspace(table)

      case WallyWest.Workspaces.select_next_fair_job(candidates, running_counts) do
        %{bundle: bundle} -> bundle
        _ -> nil
      end
    else
      nil
    end
  end

  defp collect_ready_bundles(:"$end_of_table", _table, _runner_tags, _runner_rec, acc),
    do: Enum.reverse(acc)

  defp collect_ready_bundles({_ts, job_id} = key, table, runner_tags, runner_rec, acc) do
    next_key = :ets.next(@ready_jobs_table, key)

    case :ets.lookup(@ready_jobs_table, key) do
      [{^key, runs_on}] ->
        if WallyWest.Runners.tags_match?(runs_on, runner_tags) do
          case lookup(table, {:job, job_id}) do
            %{status: "queued"} = job ->
              ws = WallyWest.Workspaces.normalize_workspace_id(Map.get(job, :workspace_id))

              cond do
                Map.get(job, :superseded, false) ->
                  :ets.delete(@ready_jobs_table, key)
                  collect_ready_bundles(next_key, table, runner_tags, runner_rec, acc)

                not WallyWest.Workspaces.runner_allowed_for_workspace?(runner_rec, ws) ->
                  collect_ready_bundles(next_key, table, runner_tags, runner_rec, acc)

                true ->
                  pipeline = lookup(table, {:pipeline, job.pipeline_id})
                  trigger = lookup(table, {:trigger, job.trigger_id})
                  step = find_step_in_records(trigger, pipeline, job.step_key)

                  if is_nil(step) do
                    collect_ready_bundles(next_key, table, runner_tags, runner_rec, acc)
                  else
                    cand = %{
                      id: job.id,
                      workspace_id: ws,
                      priority: WallyWest.Workspaces.normalize_priority(Map.get(job, :priority)),
                      inserted_at: job.inserted_at,
                      bundle: {job, pipeline, trigger, step}
                    }

                    collect_ready_bundles(next_key, table, runner_tags, runner_rec, [cand | acc])
                  end
              end

            _ ->
              :ets.delete(@ready_jobs_table, key)
              collect_ready_bundles(next_key, table, runner_tags, runner_rec, acc)
          end
        else
          collect_ready_bundles(next_key, table, runner_tags, runner_rec, acc)
        end

      [] ->
        collect_ready_bundles(next_key, table, runner_tags, runner_rec, acc)
    end
  end

  defp ets_running_counts_by_workspace(table) do
    if :ets.whereis(@running_workspace_jobs_table) != :undefined do
      :ets.foldl(
        fn {_job_id, ws}, acc -> Map.update(acc, ws, 1, &(&1 + 1)) end,
        %{},
        @running_workspace_jobs_table
      )
    else
      table
      |> list_kind(:job)
      |> Enum.reduce(%{}, fn job, acc ->
        if job.status == "running" and not Map.get(job, :superseded, false) do
          ws = WallyWest.Workspaces.normalize_workspace_id(Map.get(job, :workspace_id))
          Map.update(acc, ws, 1, &(&1 + 1))
        else
          acc
        end
      end)
    end
  end

  defp job_duration_ms(job) when is_map(job) do
    case {Map.get(job, :started_at), Map.get(job, :finished_at)} do
      {%DateTime{} = st, %DateTime{} = ft} -> max(DateTime.diff(ft, st, :millisecond), 0)
      _ -> 0
    end
  end

  defp record_terminal_workspace_and_env(job, duration_ms, pipeline, trigger) when is_map(job) do
    ws =
      WallyWest.Workspaces.normalize_workspace_id(
        Map.get(job, :workspace_id) ||
          (is_map(trigger) && Map.get(trigger, :workspace_id)) ||
          (is_map(pipeline) && Map.get(pipeline, :workspace_id))
      )

    if is_integer(duration_ms) and duration_ms > 0 do
      _ = WallyWest.Workspaces.record_compute_duration_ms(ws, duration_ms)
    end

    step = find_step_in_records(trigger, pipeline, job.step_key)
    env_slug = step && Map.get(step, :environment)

    if is_binary(env_slug) and env_slug != "" do
      _ = WallyWest.Environments.record_deployment(ws, env_slug, job, trigger, job.status)
    end

    :ok
  end

  defp lookup_jobs_for_trigger_ets(table, trigger_id) when is_binary(trigger_id) do
    if :ets.whereis(@trigger_jobs_table) != :undefined and :ets.whereis(table) != :undefined do
      @trigger_jobs_table
      |> :ets.lookup(trigger_id)
      |> Enum.reduce([], fn {_tid, job_id}, acc ->
        case lookup(table, {:job, job_id}) do
          %{} = job -> [job | acc]
          _ -> acc
        end
      end)
      |> Enum.uniq_by(& &1.id)
      |> Enum.sort_by(fn row -> {job_inserted_unix_us(row), row.id} end)
    else
      []
    end
  rescue
    ArgumentError -> []
  end

  defp queued_demand_by_tags_ets do
    if :ets.whereis(@ready_jobs_table) != :undefined do
      :ets.foldl(
        fn {_key, runs_on}, acc ->
          canonical =
            if is_list(runs_on) do
              runs_on
              |> Enum.map(&to_string/1)
              |> Enum.uniq()
              |> Enum.sort()
            else
              []
            end

          Map.update(acc, canonical, 1, &(&1 + 1))
        end,
        %{},
        @ready_jobs_table
      )
      |> Enum.map(fn {tags, count} -> %{runs_on: tags, queued: count} end)
      |> Enum.sort_by(fn %{runs_on: tags, queued: cnt} -> {-cnt, tags} end)
    else
      []
    end
  rescue
    ArgumentError -> []
  end

  # --- Stateless Active-Active PostgreSQL Helpers (:postgres mode) ---

  defp pg_reset do
    WallyWest.Storage.Postgres.reset!()

    if Code.ensure_loaded?(WallyWest.PubSub) and
         function_exported?(WallyWest.PubSub, :reset_live_logs, 0) do
      WallyWest.PubSub.reset_live_logs()
    end

    put_total_runs_dispatched(0)
    WallyWest.LogStore.reset()
    WallyWest.ColdArchive.reset()
    WallyWest.CommitStatus.reset()
    WallyWest.Runners.reset()
    WallyWest.Workspaces.reset_for_test!()
    WallyWest.Environments.reset_for_test!()
    :ok
  end

  defp pg_put_pipeline(attrs) do
    pipeline =
      %{
        id: WallyWest.Ids.new(),
        name: attrs.name,
        env: Map.get(attrs, :env, %{}),
        steps: attrs.steps,
        branches: Map.get(attrs, :branches, []),
        every_seconds: Map.get(attrs, :every_seconds),
        schedule: Map.get(attrs, :schedule),
        concurrency: Map.get(attrs, :concurrency),
        on: Map.get(attrs, :on),
        origin: :studio,
        provider: nil,
        repo: nil,
        file_path: nil,
        parameters: Map.get(attrs, :parameters, []),
        keep_runs: Map.get(attrs, :keep_runs),
        keep_days: Map.get(attrs, :keep_days),
        acl: Map.get(attrs, :acl),
        runs_on: Map.get(attrs, :runs_on, []),
        workspace_id: WallyWest.Workspaces.normalize_workspace_id(Map.get(attrs, :workspace_id)),
        priority: WallyWest.Workspaces.normalize_priority(Map.get(attrs, :priority)),
        inserted_at: DateTime.utc_now(),
        schema_version: @schema_version
      }
      |> put_definition_hash()
      |> WallyWest.Storage.Postgres.put_pipeline()

    pg_record_authorized_upstream(pipeline.id, pipeline.on)
    WallyWest.Events.broadcast("pipeline_updated", Map.put(pipeline, :action, "created"))
    pg_broadcast_pipelines_invalidation(pipeline.id)
    pipeline
  end

  defp pg_replace_pipeline(id, attrs) do
    case WallyWest.Storage.Postgres.get_pipeline(id) do
      nil ->
        {:error, :not_found}

      current ->
        if pipeline_origin(current) == :git do
          {:error, :gitops_readonly}
        else
          updated =
            current
            |> Map.put(:name, attrs.name)
            |> Map.put(:env, Map.get(attrs, :env, %{}))
            |> Map.put(:steps, attrs.steps)
            |> Map.put(:branches, Map.get(attrs, :branches, []))
            |> Map.put(:every_seconds, Map.get(attrs, :every_seconds))
            |> Map.put(:schedule, Map.get(attrs, :schedule))
            |> Map.put(:concurrency, Map.get(attrs, :concurrency))
            |> Map.put(:on, Map.get(attrs, :on))
            |> Map.put(:parameters, Map.get(attrs, :parameters, []))
            |> Map.put(:keep_runs, Map.get(attrs, :keep_runs))
            |> Map.put(:keep_days, Map.get(attrs, :keep_days))
            |> Map.put(:acl, Map.get(attrs, :acl))
            |> Map.put(:runs_on, Map.get(attrs, :runs_on, []))
            |> Map.put_new(:origin, :studio)
            |> Map.put_new(:provider, nil)
            |> Map.put_new(:repo, nil)
            |> Map.put_new(:file_path, nil)
            |> Map.put(:schema_version, @schema_version)
            |> put_definition_hash()
            |> WallyWest.Storage.Postgres.put_pipeline()

          pg_record_authorized_upstream(id, updated.on)
          WallyWest.Events.broadcast("pipeline_updated", Map.put(updated, :action, "updated"))
          pg_broadcast_pipelines_invalidation(id)
          {:ok, updated}
        end
    end
  end

  defp pg_upsert_gitops_pipeline(id, attrs) do
    case WallyWest.Storage.Postgres.get_pipeline(id) do
      nil ->
        {:error, :not_found}

      current ->
        if pipeline_origin(current) != :git do
          {:error, :gitops_readonly}
        else
          updated =
            current
            |> Map.put(:name, attrs.name)
            |> Map.put(:env, Map.get(attrs, :env, %{}))
            |> Map.put(:steps, attrs.steps)
            |> Map.put(:branches, Map.get(attrs, :branches, []))
            |> Map.put(:every_seconds, Map.get(attrs, :every_seconds))
            |> Map.put(:schedule, Map.get(attrs, :schedule))
            |> Map.put(:concurrency, Map.get(attrs, :concurrency))
            |> Map.put(:on, Map.get(attrs, :on))
            |> Map.put(:parameters, Map.get(attrs, :parameters, []))
            |> Map.put(:keep_runs, Map.get(attrs, :keep_runs))
            |> Map.put(:keep_days, Map.get(attrs, :keep_days))
            |> Map.put(:acl, Map.get(current, :acl))
            |> Map.put(:runs_on, Map.get(attrs, :runs_on, []))
            |> Map.put(:origin, :git)
            |> Map.put(:provider, Map.get(current, :provider))
            |> Map.put(:repo, Map.get(current, :repo))
            |> Map.put(:file_path, Map.get(current, :file_path))
            |> Map.put(:id, id)
            |> Map.put(:schema_version, @schema_version)
            |> put_definition_hash()
            |> WallyWest.Storage.Postgres.put_pipeline()

          pg_prune_stale_authorized_upstream(id, updated.on)
          WallyWest.Events.broadcast("pipeline_updated", Map.put(updated, :action, "updated"))
          pg_broadcast_pipelines_invalidation(id)
          {:ok, updated}
        end
    end
  end

  defp pg_bind_pipeline(id, attrs) do
    case WallyWest.Storage.Postgres.get_pipeline(id) do
      nil ->
        {:error, :not_found}

      current ->
        provider = Map.get(attrs, :provider)
        repo = Map.get(attrs, :repo)
        file_path = Map.get(attrs, :file_path)

        if pg_bind_conflict?(id, provider, repo, file_path) do
          {:error, :bind_conflict}
        else
          updated =
            current
            |> Map.put(:origin, Map.get(attrs, :origin, :studio))
            |> Map.put(:provider, provider)
            |> Map.put(:repo, repo)
            |> Map.put(:file_path, file_path)
            |> Map.put_new(:env, %{})
            |> Map.put_new(:branches, [])
            |> Map.put_new(:every_seconds, nil)
            |> Map.put_new(:schedule, nil)
            |> Map.put_new(:on, nil)
            |> Map.put(:schema_version, @schema_version)
            |> put_definition_hash()
            |> WallyWest.Storage.Postgres.put_pipeline()

          if pipeline_origin(current) != :git do
            pg_record_authorized_upstream(id, updated.on)
          end

          WallyWest.Events.broadcast("pipeline_updated", Map.put(updated, :action, "bound"))
          pg_broadcast_pipelines_invalidation(id)
          {:ok, updated}
        end
    end
  end

  defp pg_delete_pipeline(id) when is_binary(id) do
    trigger_ids = WallyWest.Storage.Postgres.run_ids_for_pipeline(id)

    case WallyWest.Storage.Postgres.delete_pipeline(id) do
      {:ok, payload} ->
        Enum.each(trigger_ids, &purge_run_artifacts/1)

        WallyWest.Events.broadcast("pipeline_updated", %{
          id: id,
          deleted: true,
          action: "deleted"
        })

        pg_broadcast_pipelines_invalidation(id)
        {:ok, payload}

      {:error, _} = err ->
        err
    end
  end

  defp pg_delete_pipeline(_), do: {:error, :not_found}

  defp pg_record_authorized_upstream(pipeline_id, on) when is_binary(pipeline_id) do
    case WallyWest.Upstream.spec_from_on(on) do
      %{id: origin_id} when is_binary(origin_id) and origin_id != "" ->
        WallyWest.Storage.Postgres.put_meta({:gitops_upstream, pipeline_id}, origin_id)

      _ ->
        WallyWest.Storage.Postgres.delete_meta({:gitops_upstream, pipeline_id})
    end
  end

  defp pg_prune_stale_authorized_upstream(pipeline_id, on) when is_binary(pipeline_id) do
    current_auth = WallyWest.Storage.Postgres.get_meta({:gitops_upstream, pipeline_id})

    next_ref =
      case WallyWest.Upstream.spec_from_on(on) do
        %{id: origin_id} -> origin_id
        _ -> nil
      end

    if is_binary(current_auth) and current_auth != next_ref do
      WallyWest.Storage.Postgres.delete_meta({:gitops_upstream, pipeline_id})
    end
  end

  defp pg_bind_conflict?(_id, provider, repo, _file_path)
       when provider in [nil, ""] or repo in [nil, ""],
       do: false

  defp pg_bind_conflict?(id, provider, repo, file_path) do
    target_repo = canonical_repo(repo)
    target_path = WallyWest.Contract.effective_file_path(file_path)

    WallyWest.Storage.Postgres.list_pipelines()
    |> Enum.any?(fn pipeline ->
      pipeline.id != id and
        Map.get(pipeline, :provider) == provider and
        is_binary(Map.get(pipeline, :repo)) and
        canonical_repo(Map.get(pipeline, :repo)) == target_repo and
        WallyWest.Contract.effective_file_path(Map.get(pipeline, :file_path)) == target_path
    end)
  end

  defp pg_broadcast_pipelines_invalidation(key) do
    if Code.ensure_loaded?(WallyWest.PubSub) and
         function_exported?(WallyWest.PubSub, :broadcast_invalidation, 2) do
      _ = WallyWest.PubSub.broadcast_invalidation(:pipelines, key)
    end

    :ok
  end

  defp pg_insert_trigger(pipeline_id, attrs) do
    pg_write_trigger(pipeline_id, attrs, attrs.kind == "schedule")
  end

  defp pg_write_trigger(pipeline_id, attrs, rule?) do
    pipeline = WallyWest.Storage.Postgres.get_pipeline(pipeline_id)

    raw_steps =
      cond do
        rule? ->
          nil

        is_list(Map.get(attrs, :steps)) and Map.get(attrs, :steps) != [] ->
          attrs.steps

        true ->
          pipeline && pipeline.steps
      end

    revision = Map.get(attrs, :revision)

    frozen_steps =
      if freeze_source_revision?(rule?, attrs.kind, revision, raw_steps) do
        Enum.map(raw_steps, fn step ->
          case Map.get(step, :source) do
            source when is_map(source) ->
              if should_override_step_revision?(source, attrs.provider, attrs.repo) do
                %{step | source: %{source | revision: revision}}
              else
                step
              end

            _ ->
              step
          end
        end)
      else
        raw_steps
      end

    trigger_env =
      case Map.get(attrs, :env) do
        m when is_map(m) -> m
        _ -> %{}
      end

    trigger =
      %{
        id: WallyWest.Ids.new(),
        pipeline_id: pipeline_id,
        kind: attrs.kind,
        provider: attrs.provider,
        every_seconds: Map.get(attrs, :every_seconds),
        schedule: Map.get(attrs, :schedule),
        repo: attrs.repo,
        revision: revision,
        branch: Map.get(attrs, :branch) || revision,
        base_branch: Map.get(attrs, :base_branch),
        pr_merged: Map.get(attrs, :pr_merged) == true or Map.get(attrs, "pr_merged") == true,
        tag: Map.get(attrs, :tag),
        env: trigger_env,
        fork_mr: Map.get(attrs, :fork_mr) == true or Map.get(attrs, "fork_mr") == true,
        event: Map.get(attrs, :event),
        project_id: Map.get(attrs, :project_id),
        triggered_by:
          normalize_triggered_by(Map.get(attrs, :triggered_by) || Map.get(attrs, "triggered_by")),
        via_plugin:
          normalize_via_plugin(Map.get(attrs, :via_plugin) || Map.get(attrs, "via_plugin")),
        rule: rule?,
        steps: frozen_steps,
        next_fire_at: if(rule?, do: initial_next_fire(attrs, DateTime.utc_now()), else: nil),
        concurrency_gate: nil,
        upstream_trigger_id: Map.get(attrs, :upstream_trigger_id),
        upstream_pipeline_id: Map.get(attrs, :upstream_pipeline_id),
        downstream_fired: false,
        inserted_at: DateTime.utc_now(),
        schema_version: @schema_version
      }
      |> WallyWest.Storage.Postgres.put_trigger()

    unless rule? do
      _ = WallyWest.Storage.Postgres.increment_counter(:total_runs_dispatched, 1)
    end

    WallyWest.Events.broadcast("run_updated", %{
      id: trigger.id,
      trigger_id: trigger.id,
      pipeline_id: trigger.pipeline_id,
      pipeline_name: pipeline && Map.get(pipeline, :name),
      status: "queued",
      kind: trigger.kind,
      rule: trigger.rule,
      revision: trigger.revision,
      duration_ms: 0
    })

    unless rule?, do: WallyWest.CommitStatus.enqueue(trigger.id)

    trigger
  end

  defp pg_spawn_occurrence(rule, env, steps) do
    if WallyWest.Storage.Postgres.get_pipeline(rule.pipeline_id) != nil and
         WallyWest.Storage.Postgres.get_trigger(rule.id) != nil do
      attrs = %{
        kind: "schedule",
        provider: nil,
        every_seconds: rule.every_seconds,
        schedule: Map.get(rule, :schedule),
        repo: nil,
        revision: nil,
        env: env
      }

      attrs =
        if is_list(steps) and steps != [] do
          Map.put(attrs, :steps, steps)
        else
          attrs
        end

      pg_write_trigger(rule.pipeline_id, attrs, false)
    else
      nil
    end
  end

  defp pg_bump_schedule(rule) do
    case WallyWest.Storage.Postgres.get_trigger(rule.id) do
      current when is_map(current) ->
        current
        |> Map.put(:next_fire_at, next_fire_after(current, DateTime.utc_now()))
        |> Map.put(:schema_version, @schema_version)
        |> WallyWest.Storage.Postgres.put_trigger()

      nil ->
        nil
    end
  end

  defp pg_reschedule_rule(id, attrs) do
    case WallyWest.Storage.Postgres.get_trigger(id) do
      %{rule: true} = trigger ->
        updated =
          trigger
          |> Map.put(:every_seconds, Map.get(attrs, :every_seconds))
          |> Map.put(:schedule, Map.get(attrs, :schedule))
          |> Map.put(:next_fire_at, initial_next_fire(attrs, DateTime.utc_now()))
          |> Map.put(:schema_version, @schema_version)
          |> WallyWest.Storage.Postgres.put_trigger()

        {:ok, updated}

      _ ->
        {:error, :not_found}
    end
  end

  defp pg_force_due(id) do
    case WallyWest.Storage.Postgres.get_trigger(id) do
      nil ->
        :error

      trigger ->
        trigger
        |> Map.put(:next_fire_at, DateTime.add(DateTime.utc_now(), -1, :second))
        |> Map.put(:schema_version, @schema_version)
        |> WallyWest.Storage.Postgres.put_trigger()
    end
  end

  defp pg_set_concurrency_gate(id, gate) do
    {:ok, res} =
      WallyWest.Storage.Postgres.transaction(fn tx ->
        case Postgrex.query!(
               tx,
               "SELECT payload FROM wally_triggers WHERE id = $1 FOR UPDATE LIMIT 1",
               [id]
             ).rows do
          [] ->
            {:error, :not_found}

          [[bin]] ->
            updated =
              bin
              |> WallyWest.Storage.Postgres.decode_term()
              |> Map.put(:concurrency_gate, gate)
              |> Map.put(:schema_version, @schema_version)
              |> WallyWest.Storage.Postgres.put_trigger_conn(tx)

            {:ok, updated}
        end
      end)

    res
  end

  defp pg_mark_downstream_fired(id) do
    {:ok, res} =
      WallyWest.Storage.Postgres.transaction(fn tx ->
        case Postgrex.query!(
               tx,
               "SELECT payload FROM wally_triggers WHERE id = $1 FOR UPDATE LIMIT 1",
               [id]
             ).rows do
          [] ->
            {:error, :not_found}

          [[bin]] ->
            trigger = WallyWest.Storage.Postgres.decode_term(bin)

            if Map.get(trigger, :downstream_fired) == true do
              {:error, :already_fired}
            else
              updated =
                trigger
                |> Map.put(:downstream_fired, true)
                |> Map.put(:schema_version, @schema_version)
                |> WallyWest.Storage.Postgres.put_trigger_conn(tx)

              {:ok, updated}
            end
        end
      end)

    res
  end

  defp pg_append_trigger_steps(trigger_id, child_steps) do
    {:ok, res} =
      WallyWest.Storage.Postgres.transaction(fn tx ->
        case Postgrex.query!(
               tx,
               "SELECT payload FROM wally_triggers WHERE id = $1 FOR UPDATE LIMIT 1",
               [trigger_id]
             ).rows do
          [] ->
            {:error, :not_found}

          [[bin]] ->
            trigger = WallyWest.Storage.Postgres.decode_term(bin)

            base_steps =
              case Map.get(trigger, :steps) do
                s when is_list(s) and s != [] ->
                  s

                _ ->
                  case Postgrex.query!(
                         tx,
                         "SELECT payload FROM wally_pipelines WHERE id = $1 LIMIT 1",
                         [trigger.pipeline_id]
                       ).rows do
                    [[pbin]] ->
                      p = WallyWest.Storage.Postgres.decode_term(pbin)
                      Map.get(p, :steps) || []

                    _ ->
                      []
                  end
              end

            existing_keys = MapSet.new(base_steps, & &1.key)

            if Enum.any?(child_steps, &MapSet.member?(existing_keys, &1.key)) do
              {:error, :duplicate_step_key}
            else
              updated =
                trigger
                |> Map.put(:steps, base_steps ++ child_steps)
                |> Map.put(:schema_version, @schema_version)
                |> WallyWest.Storage.Postgres.put_trigger_conn(tx)

              {:ok, updated}
            end
        end
      end)

    res
  end

  defp pg_enqueue(pipeline, trigger, step, opts) do
    runs_on = effective_runs_on(pipeline, step)

    job =
      build_job(pipeline.id, trigger.id, step, attempt_from(opts), runs_on, pipeline, trigger)
      |> WallyWest.Storage.Postgres.put_job()

    WallyWest.Proc.emit_enqueue(job)
    WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(job))
    broadcast_run_updated_for_job_pg(job)

    if job.status == "waiting_approval" do
      maybe_notify_job_pg("job.waiting_approval", job)
    end

    if job.status == "queued" do
      WallyWest.RunnerStream.notify_job_queued(job.runs_on || [])
    end

    WallyWest.CommitStatus.enqueue(job.trigger_id)
    job
  end

  defp pg_enqueue_dispatched(pipeline_id, trigger_id, step) do
    {:ok, tx_res} =
      WallyWest.Storage.Postgres.transaction(fn tx ->
        pipeline_row =
          Postgrex.query!(
            tx,
            "SELECT payload FROM wally_pipelines WHERE id = $1 LIMIT 1",
            [pipeline_id]
          ).rows

        trigger_row =
          Postgrex.query!(
            tx,
            "SELECT payload FROM wally_triggers WHERE id = $1 FOR UPDATE LIMIT 1",
            [trigger_id]
          ).rows

        case {pipeline_row, trigger_row} do
          {[[pbin]], [[tbin]]} ->
            existing_rows =
              Postgrex.query!(
                tx,
                """
                SELECT 1
                FROM wally_jobs
                WHERE trigger_id = $1
                  AND step_key = $2
                  AND superseded = FALSE
                LIMIT 1
                """,
                [trigger_id, step.key]
              ).rows

            if existing_rows != [] do
              :discarded
            else
              pipeline = WallyWest.Storage.Postgres.decode_term(pbin)
              trigger = WallyWest.Storage.Postgres.decode_term(tbin)
              runs_on = effective_runs_on(pipeline, step)

              job =
                build_job(pipeline.id, trigger.id, step, 1, runs_on, pipeline, trigger)
                |> WallyWest.Storage.Postgres.put_job_conn(tx)

              {:ok, job}
            end

          _ ->
            :discarded
        end
      end)

    case tx_res do
      {:ok, job} ->
        WallyWest.Proc.emit_enqueue(job)
        WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(job))
        broadcast_run_updated_for_job_pg(job)

        if job.status == "waiting_approval" do
          maybe_notify_job_pg("job.waiting_approval", job)
        end

        if job.status == "queued" do
          WallyWest.RunnerStream.notify_job_queued(job.runs_on || [])
        end

        WallyWest.CommitStatus.enqueue(job.trigger_id)
        {:ok, job}

      :discarded ->
        :discarded
    end
  end

  defp pg_enqueue_skipped(pipeline_id, trigger_id, step, reason) do
    {:ok, tx_res} =
      WallyWest.Storage.Postgres.transaction(fn tx ->
        pipeline_row =
          Postgrex.query!(
            tx,
            "SELECT payload FROM wally_pipelines WHERE id = $1 LIMIT 1",
            [pipeline_id]
          ).rows

        trigger_row =
          Postgrex.query!(
            tx,
            "SELECT payload FROM wally_triggers WHERE id = $1 FOR UPDATE LIMIT 1",
            [trigger_id]
          ).rows

        case {pipeline_row, trigger_row} do
          {[[pbin]], [[tbin]]} ->
            existing_rows =
              Postgrex.query!(
                tx,
                """
                SELECT 1
                FROM wally_jobs
                WHERE trigger_id = $1
                  AND step_key = $2
                  AND superseded = FALSE
                LIMIT 1
                """,
                [trigger_id, step.key]
              ).rows

            if existing_rows != [] do
              :discarded
            else
              pipeline = WallyWest.Storage.Postgres.decode_term(pbin)
              trigger = WallyWest.Storage.Postgres.decode_term(tbin)
              runs_on = effective_runs_on(pipeline, step)
              base_job = build_job(pipeline.id, trigger.id, step, 1, runs_on, pipeline, trigger)
              now = DateTime.utc_now()

              note =
                if is_binary(reason) and reason != "",
                  do: reason,
                  else: "[when] step ignorado (when=false)"

              skipped_log = stamp_merge("", note, job_log_limit(base_job))

              job =
                base_job
                |> Map.merge(%{
                  status: "skipped",
                  exit_code: nil,
                  outputs: %{},
                  log: skipped_log,
                  approval_expires_at: nil,
                  started_at: now,
                  finished_at: now,
                  schema_version: @schema_version
                })
                |> WallyWest.Storage.Postgres.put_job_conn(tx)

              {:ok, job}
            end

          _ ->
            :discarded
        end
      end)

    case tx_res do
      {:ok, job} ->
        WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(job))
        broadcast_run_updated_for_job_pg(job)
        WallyWest.CommitStatus.enqueue(job.trigger_id)
        {:ok, job}

      :discarded ->
        :discarded
    end
  end

  defp pg_claim_next do
    case WallyWest.Storage.Postgres.claim_next() do
      :empty ->
        :empty

      {:ok, claimed} ->
        WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(claimed))
        broadcast_run_updated_for_job_pg(claimed)
        WallyWest.CommitStatus.enqueue(claimed.trigger_id)
        {:ok, claimed}
    end
  end

  defp pg_claim_next_local(local_runner, slot) do
    case WallyWest.Storage.Postgres.claim_next_local(local_runner, slot) do
      :empty ->
        :empty

      {:ok, claimed} ->
        WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(claimed))
        broadcast_run_updated_for_job_pg(claimed)
        WallyWest.CommitStatus.enqueue(claimed.trigger_id)
        {:ok, claimed}
    end
  end

  defp pg_claim_for_runner(runner_rec, slot_index, lease_ttl_ms) do
    case WallyWest.Storage.Postgres.claim_for_runner(runner_rec, slot_index, lease_ttl_ms) do
      :empty ->
        :empty

      {:ok, claimed, pipeline, trigger} ->
        step = find_step_in_records(trigger, pipeline, claimed.step_key)

        if is_nil(step) do
          :empty
        else
          WallyWest.Proc.emit_start(claimed, slot_index)
          WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(claimed))
          WallyWest.Events.broadcast("job_started", WallyWest.Events.job_summary(claimed))
          broadcast_run_updated_for_job_pg(claimed)
          WallyWest.CommitStatus.enqueue(claimed.trigger_id)
          {:ok, claimed, pipeline, trigger, step}
        end

      {:ok, claimed, pipeline, trigger, step} ->
        WallyWest.Proc.emit_start(claimed, slot_index)
        WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(claimed))
        WallyWest.Events.broadcast("job_started", WallyWest.Events.job_summary(claimed))
        broadcast_run_updated_for_job_pg(claimed)
        WallyWest.CommitStatus.enqueue(claimed.trigger_id)
        {:ok, claimed, pipeline, trigger, step}
    end
  end

  defp pg_append_lease_log(lease_id, runner_id, lease_epoch, chunk) do
    case WallyWest.Storage.Postgres.touch_lease_expiry(
           lease_id,
           runner_id,
           lease_epoch,
           WallyWest.Runners.lease_ttl_ms()
         ) do
      {:error, reason} ->
        {:error, reason}

      {:ok, job} ->
        if chunk in [nil, ""] do
          {:ok, job}
        else
          limit = job_log_limit(job)
          prev_log = WallyWest.PubSub.get_live_log(job.id) || ""
          stamped_next = append_incremental_log(prev_log, chunk, limit)
          stamped_delta = compute_log_delta(prev_log, stamped_next)
          {next_log, delta} = WallyWest.PubSub.append_live_log(job.id, stamped_delta, limit)

          updated =
            %{job | log: next_log}
            |> Map.put(:log_bytes, byte_size(next_log))
            |> Map.put(:schema_version, @schema_version)

          maybe_broadcast_job_log(updated, delta)
          {:ok, updated}
        end
    end
  end

  defp pg_finish_lease(lease_id, runner_id, lease_epoch, outcome) do
    case WallyWest.Storage.Postgres.get_job_by_lease(lease_id) do
      nil ->
        {:error, :lease_not_found}

      %{runner_id: owner_id} when owner_id != runner_id ->
        {:error, :runner_unauthorized}

      %{lease_epoch: current_epoch} when current_epoch != lease_epoch ->
        {:error, :stale_lease}

      %{status: "cancelled"} = job ->
        {:ok, job}

      %{status: status} when status != "running" ->
        {:error, :stale_lease}

      job ->
        live_log = WallyWest.PubSub.get_live_log(job.id) || job.log || ""
        trailing_chunk = Map.get(outcome, :log)
        full_log = Map.get(outcome, :full_log)
        limit = job_log_limit(job)

        base_next =
          if is_binary(trailing_chunk) and trailing_chunk != "" do
            append_incremental_log(live_log, trailing_chunk, limit)
          else
            live_log
          end

        next_log =
          if is_binary(full_log) and byte_size(full_log) > byte_size(base_next) do
            append_incremental_log("", full_log, limit)
          else
            base_next
          end

        delta = compute_log_delta(live_log, next_log)
        now = DateTime.utc_now()

        duration_ms =
          case job.started_at do
            %DateTime{} = st -> max(DateTime.diff(now, st, :millisecond), 0)
            _ -> 0
          end

        updated =
          %{
            job
            | status: outcome.status,
              exit_code: Map.get(outcome, :exit_code),
              log: next_log,
              source_status: source_status(outcome, job),
              error: Map.get(outcome, :error, job.error),
              finished_at: now
          }
          |> Map.put(:lease_expires_at, nil)
          |> maybe_put_job_tests(outcome)
          |> maybe_put_job_outputs(outcome)
          |> Map.put(:schema_version, @schema_version)

        maybe_broadcast_job_log(updated, delta)
        persisted = WallyWest.LogStore.compact_job(updated)
        persisted = WallyWest.Storage.Postgres.put_job(persisted)
        WallyWest.PubSub.clear_live_log(job.id)

        record_terminal_workspace_and_env(
          persisted,
          duration_ms,
          WallyWest.Storage.Postgres.get_pipeline(persisted.pipeline_id),
          WallyWest.Storage.Postgres.get_trigger(persisted.trigger_id)
        )

        _ = pg_prune_retention(now, MapSet.new([job.id]))

        WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(persisted))
        broadcast_run_updated_for_job_pg(persisted)

        if persisted.status == "cancelled" do
          WallyWest.Proc.emit_cancel(persisted, duration_ms, "running")
        else
          WallyWest.Proc.emit_finish(persisted, outcome, duration_ms)
        end

        case persisted.status do
          "failed" -> maybe_notify_job_pg("job.failed", persisted)
          "succeeded" -> maybe_notify_job_pg("job.succeeded", persisted)
          _ -> :ok
        end

        WallyWest.CommitStatus.enqueue(persisted.trigger_id)
        WallyWest.Runners.notify_lease_closed(runner_id)
        {:ok, persisted}
    end
  end

  defp pg_attach_slot(id, slot) do
    case WallyWest.Storage.Postgres.get_job(id) do
      nil ->
        :error

      job ->
        updated =
          %{job | scheduler_slot: slot}
          |> Map.put(:schema_version, @schema_version)
          |> WallyWest.Storage.Postgres.put_job()

        WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(updated))
        updated
    end
  end

  defp pg_append_log(id, log) do
    case WallyWest.Storage.Postgres.get_job(id) do
      nil ->
        :error

      %{status: status} = job when status in ["succeeded", "failed", "cancelled", "skipped"] ->
        prev = WallyWest.LogStore.resolve_log(job)
        next_log = stamp_merge(prev, log, job_log_limit(job))
        delta = compute_log_delta(prev, next_log)

        updated =
          %{job | log: next_log}
          |> Map.put(:schema_version, @schema_version)

        maybe_broadcast_job_log(updated, delta)

        updated
        |> WallyWest.LogStore.compact_job()
        |> WallyWest.Storage.Postgres.put_job()

      job ->
        limit = job_log_limit(job)
        prev_log = WallyWest.PubSub.get_live_log(id) || job.log || ""
        stamped_next = stamp_merge(prev_log, log, limit)
        stamped_delta = compute_log_delta(prev_log, stamped_next)
        {next_log, delta} = WallyWest.PubSub.append_live_log(id, stamped_delta, limit)

        updated =
          %{job | log: next_log}
          |> Map.put(:log_bytes, byte_size(next_log))
          |> Map.put(:schema_version, @schema_version)

        maybe_broadcast_job_log(updated, delta)
        updated
    end
  end

  defp pg_finish(id, outcome) do
    case WallyWest.Storage.Postgres.get_job(id) do
      nil ->
        :error

      job ->
        live_log = WallyWest.PubSub.get_live_log(id) || job.log || ""
        next_log = stamp_merge(live_log, outcome.log || "", job_log_limit(job))
        delta = compute_log_delta(live_log, next_log)

        updated =
          %{
            job
            | status: outcome.status,
              exit_code: outcome.exit_code,
              log: next_log,
              source_status: source_status(outcome, job),
              error: Map.get(outcome, :error, job.error),
              finished_at: DateTime.utc_now()
          }
          |> maybe_put_job_tests(outcome)
          |> maybe_put_job_outputs(outcome)
          |> Map.put(:schema_version, @schema_version)

        maybe_broadcast_job_log(updated, delta)
        persisted = WallyWest.LogStore.compact_job(updated)
        persisted = WallyWest.Storage.Postgres.put_job(persisted)
        WallyWest.PubSub.clear_live_log(id)
        dur_ms = job_duration_ms(persisted)

        record_terminal_workspace_and_env(
          persisted,
          dur_ms,
          WallyWest.Storage.Postgres.get_pipeline(persisted.pipeline_id),
          WallyWest.Storage.Postgres.get_trigger(persisted.trigger_id)
        )

        _ = pg_prune_retention(DateTime.utc_now(), MapSet.new())

        WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(persisted))
        broadcast_run_updated_for_job_pg(persisted)

        case persisted.status do
          "failed" -> maybe_notify_job_pg("job.failed", persisted)
          "succeeded" -> maybe_notify_job_pg("job.succeeded", persisted)
          _ -> :ok
        end

        WallyWest.CommitStatus.enqueue(persisted.trigger_id)
        persisted
    end
  end

  defp pg_approve(id, audit) do
    case WallyWest.Storage.Postgres.get_job(id) do
      %{status: "waiting_approval"} = job ->
        {actor, note} = parse_gate_audit(audit)
        approve_line = format_gate_audit_line("aprovado", actor, note)
        base_log = job.log || ""
        next_log = append_audit_line(base_log, approve_line, job_log_limit(job))
        delta = compute_log_delta(base_log, next_log)
        pipeline = WallyWest.Storage.Postgres.get_pipeline(job.pipeline_id)
        trigger = WallyWest.Storage.Postgres.get_trigger(job.trigger_id)
        step = find_step_in_records(trigger, pipeline, job.step_key)

        if step_has_executable_work?(step) do
          updated =
            job
            |> Map.merge(%{
              status: "queued",
              approved_by: actor,
              approval_note: note,
              approval_expires_at: nil,
              log: next_log,
              schema_version: @schema_version
            })

          maybe_broadcast_job_log(updated, delta)
          persisted = WallyWest.Storage.Postgres.put_job(updated)
          WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(persisted))
          broadcast_run_updated_for_job_pg(persisted)
          WallyWest.RunnerStream.notify_job_queued(persisted.runs_on || [])
          WallyWest.CommitStatus.enqueue(persisted.trigger_id)
          {:ok, persisted}
        else
          updated =
            job
            |> Map.merge(%{
              status: "succeeded",
              approved_by: actor,
              approval_note: note,
              log: next_log,
              finished_at: DateTime.utc_now(),
              schema_version: @schema_version
            })

          maybe_broadcast_job_log(updated, delta)
          persisted = WallyWest.LogStore.compact_job(updated)
          persisted = WallyWest.Storage.Postgres.put_job(persisted)
          record_terminal_workspace_and_env(persisted, 0, pipeline, trigger)
          _ = pg_prune_retention(DateTime.utc_now(), MapSet.new())

          WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(persisted))
          broadcast_run_updated_for_job_pg(persisted)
          maybe_notify_job_pg("job.succeeded", persisted)
          WallyWest.CommitStatus.enqueue(persisted.trigger_id)
          {:ok, persisted}
        end

      _ ->
        {:error, :not_approvable}
    end
  end

  defp step_has_executable_work?(step) when is_map(step) do
    cmds = Map.get(step, :commands) || Map.get(step, "commands") || []
    uses = Map.get(step, :uses) || Map.get(step, "uses")
    (is_list(cmds) and cmds != []) or (is_binary(uses) and String.trim(uses) != "")
  end

  defp step_has_executable_work?(_), do: false

  defp pg_reject(id, audit) do
    case WallyWest.Storage.Postgres.get_job(id) do
      %{status: "waiting_approval"} = job ->
        {actor, note} = parse_gate_audit(audit)
        reject_line = format_gate_audit_line("gate rejeitado", actor, note)
        base_log = job.log || ""
        next_log = append_audit_line(base_log, reject_line, job_log_limit(job))
        delta = compute_log_delta(base_log, next_log)

        updated =
          job
          |> Map.merge(%{
            status: "failed",
            error: "GATE_REJECTED",
            rejected_by: actor,
            approval_note: note,
            log: next_log,
            finished_at: DateTime.utc_now(),
            schema_version: @schema_version
          })

        maybe_broadcast_job_log(updated, delta)
        persisted = WallyWest.LogStore.compact_job(updated)
        persisted = WallyWest.Storage.Postgres.put_job(persisted)
        _ = pg_prune_retention(DateTime.utc_now(), MapSet.new())

        WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(persisted))
        broadcast_run_updated_for_job_pg(persisted)
        maybe_notify_job_pg("job.failed", persisted)
        WallyWest.CommitStatus.enqueue(persisted.trigger_id)
        {:ok, persisted}

      _ ->
        {:error, :not_approvable}
    end
  end

  defp pg_supersede(id) do
    case WallyWest.Storage.Postgres.get_job(id) do
      %{status: status} = job when status in ["failed", "cancelled"] ->
        updated =
          %{job | superseded: true}
          |> Map.put(:schema_version, @schema_version)
          |> WallyWest.Storage.Postgres.put_job()

        WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(updated))
        {:ok, updated}

      _ ->
        {:error, :not_retriable}
    end
  end

  defp pg_cancel(id, reason) do
    case WallyWest.Storage.Postgres.get_job(id) do
      %{status: status} = job when status in ["queued", "running", "waiting_approval"] ->
        error = if is_binary(reason) and reason != "", do: reason, else: job.error
        live_log = WallyWest.PubSub.get_live_log(id) || job.log || ""

        updated =
          %{
            job
            | status: "cancelled",
              error: error,
              log: live_log,
              finished_at: DateTime.utc_now()
          }
          |> Map.put(:schema_version, @schema_version)
          |> WallyWest.LogStore.compact_job()
          |> WallyWest.Storage.Postgres.put_job()

        WallyWest.PubSub.clear_live_log(id)
        exclude = if status == "running", do: MapSet.new([id]), else: MapSet.new()
        _ = pg_prune_retention(DateTime.utc_now(), exclude)

        WallyWest.Proc.notify_cancel(updated, status)

        if status == "running" and is_binary(Map.get(job, :runner_id)) and
             is_binary(Map.get(job, :lease_id)) do
          WallyWest.RunnerStream.notify_lease_cancelled(job.runner_id, job.lease_id)
        end

        WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(updated))
        broadcast_run_updated_for_job_pg(updated)
        WallyWest.CommitStatus.enqueue(updated.trigger_id)
        {:ok, updated}

      _ ->
        {:error, :not_cancellable}
    end
  end

  defp pg_expire_due_leases(now_ms) do
    now_dt = DateTime.utc_now()
    expired = WallyWest.Storage.Postgres.expire_due_leases(now_ms)

    Enum.map(expired, fn job ->
      persisted =
        if is_binary(Map.get(job, :log)) and byte_size(job.log) > 0 do
          job
          |> WallyWest.LogStore.compact_job()
          |> WallyWest.Storage.Postgres.put_job()
        else
          job
        end

      duration_ms =
        case persisted.started_at do
          %DateTime{} = st -> max(DateTime.diff(now_dt, st, :millisecond), 0)
          _ -> 0
        end

      outcome = %{
        status: "failed",
        exit_code: nil,
        error: "RUNNER_LEASE_EXPIRED",
        log: "lease do runner expirado"
      }

      _ = pg_prune_retention(now_dt, MapSet.new([persisted.id]))
      WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(persisted))
      broadcast_run_updated_for_job_pg(persisted)
      WallyWest.Proc.emit_finish(persisted, outcome, duration_ms)
      maybe_notify_job_pg("job.failed", persisted)
      WallyWest.CommitStatus.enqueue(persisted.trigger_id)
      WallyWest.Runners.notify_lease_closed(Map.get(persisted, :runner_id))
      persisted
    end)
  end

  defp pg_expire_due_gates(now) do
    eff_now = if match?(%DateTime{}, now), do: now, else: WallyWest.Clock.utc_now()
    expired = WallyWest.Storage.Postgres.expire_due_gates(eff_now)

    Enum.map(expired, fn job ->
      persisted =
        if is_binary(Map.get(job, :log)) and byte_size(job.log) > 0 do
          job
          |> WallyWest.LogStore.compact_job()
          |> WallyWest.Storage.Postgres.put_job()
        else
          job
        end

      _ = pg_prune_retention(eff_now, MapSet.new())
      WallyWest.Events.broadcast("job_updated", WallyWest.Events.job_summary(persisted))
      broadcast_run_updated_for_job_pg(persisted)
      maybe_notify_job_pg("job.failed", persisted)
      WallyWest.CommitStatus.enqueue(persisted.trigger_id)
      persisted
    end)
  end

  defp pg_compact_inline_logs do
    {rows, compacted_count, freed_bytes} =
      WallyWest.Storage.Postgres.list_jobs()
      |> Enum.reduce({[], 0, 0}, fn job, {acc, cnt, bytes} ->
        raw = Map.get(job, :log)

        if job.status in ["succeeded", "failed", "cancelled", "skipped"] and is_binary(raw) and
             byte_size(raw) > 0 do
          before_len = byte_size(raw)
          compacted = WallyWest.LogStore.compact_job(job)

          if Map.get(compacted, :log_offloaded) == true and is_nil(compacted.log) do
            {[compacted | acc], cnt + 1, bytes + before_len}
          else
            {acc, cnt, bytes}
          end
        else
          {acc, cnt, bytes}
        end
      end)

    if rows != [] do
      WallyWest.Storage.Postgres.put_jobs(rows)
    end

    {:ok, %{compacted_jobs: compacted_count, freed_bytes: freed_bytes}}
  end

  defp pg_prune_retention(now, exclude_job_ids) do
    max_runs = retention_runs()
    max_days = retention_days()
    tiered_active? = WallyWest.TieredStorage.enabled?()
    pipelines = WallyWest.Storage.Postgres.list_pipelines()
    pipelines_by_id = Map.new(pipelines, &{&1.id, &1})

    any_pipeline_keep? =
      Enum.any?(pipelines_by_id, fn {_id, pipeline} ->
        is_integer(pipeline_keep_runs(pipeline)) or is_integer(pipeline_keep_days(pipeline))
      end)

    if is_nil(max_runs) and is_nil(max_days) and not any_pipeline_keep? and not tiered_active? do
      0
    else
      all_triggers = WallyWest.Storage.Postgres.list_triggers()
      rule_ids = all_triggers |> Enum.filter(&(&1.rule == true)) |> MapSet.new(& &1.id)
      run_triggers = Enum.reject(all_triggers, &(&1.rule == true))
      triggers_by_id = Map.new(run_triggers, &{&1.id, &1})

      jobs = WallyWest.Storage.Postgres.list_jobs()
      jobs_by_trigger = Enum.group_by(jobs, & &1.trigger_id)

      candidate_ids =
        (Map.keys(triggers_by_id) ++ Map.keys(jobs_by_trigger))
        |> Enum.reject(&(is_nil(&1) or MapSet.member?(rule_ids, &1)))
        |> Enum.uniq()

      eligible_runs =
        Enum.flat_map(candidate_ids, fn run_id ->
          trigger = Map.get(triggers_by_id, run_id)
          run_jobs = Map.get(jobs_by_trigger, run_id, [])

          case evaluate_run_for_retention(
                 run_id,
                 trigger,
                 run_jobs,
                 pipelines_by_id,
                 exclude_job_ids
               ) do
            {:eligible, entry} -> [entry]
            :keep -> []
          end
        end)

      to_prune = select_runs_to_prune(eligible_runs, pipelines_by_id, max_runs, max_days, now)

      if to_prune == [] do
        0
      else
        if WallyWest.TieredStorage.cold_archive_enabled?() do
          _ = WallyWest.ColdArchive.archive_runs(to_prune, pipelines_by_id)
        end

        trigger_ids =
          to_prune
          |> Enum.flat_map(fn entry -> if is_map(entry.trigger), do: [entry.run_id], else: [] end)

        job_ids =
          to_prune
          |> Enum.flat_map(fn entry -> Enum.map(entry.jobs, & &1.id) end)

        WallyWest.Storage.Postgres.delete_jobs(job_ids)
        WallyWest.Storage.Postgres.delete_triggers(trigger_ids)
        Enum.each(to_prune, &purge_run_artifacts(&1.run_id))
        length(to_prune)
      end
    end
  end

  defp maybe_notify_job_pg(event, job) do
    pipeline_name =
      case WallyWest.Storage.Postgres.get_pipeline(Map.get(job, :pipeline_id)) do
        %{name: name} when is_binary(name) -> name
        _ -> Map.get(job, :pipeline_id)
      end

    WallyWest.Notifications.notify_job_async(event, job, pipeline_name)
  end

  defp broadcast_run_updated_for_job_pg(%{trigger_id: trigger_id, pipeline_id: pipeline_id})
       when is_binary(trigger_id) and is_binary(pipeline_id) do
    case WallyWest.Storage.Postgres.get_trigger(trigger_id) do
      %{rule: true} ->
        :ok

      trigger when is_map(trigger) ->
        pipeline = WallyWest.Storage.Postgres.get_pipeline(pipeline_id)
        run_jobs = WallyWest.Storage.Postgres.list_jobs_for_trigger(trigger_id)

        steps =
          cond do
            is_list(Map.get(trigger, :steps)) and Map.get(trigger, :steps) != [] ->
              trigger.steps

            is_map(pipeline) and is_list(Map.get(pipeline, :steps)) ->
              pipeline.steps

            true ->
              []
          end

        status = WallyWest.Run.derive(%{steps: steps}, run_jobs)

        total_ms =
          run_jobs
          |> Enum.reject(&(Map.get(&1, :superseded, false) == true))
          |> Enum.reduce(0, fn j, acc ->
            case duration_ms(j) do
              ms when is_integer(ms) and ms > 0 -> acc + ms
              _ -> acc
            end
          end)

        WallyWest.Events.broadcast("run_updated", %{
          id: trigger_id,
          trigger_id: trigger_id,
          pipeline_id: pipeline_id,
          pipeline_name: pipeline && Map.get(pipeline, :name),
          status: status,
          revision: Map.get(trigger, :revision),
          duration_ms: total_ms
        })

      _ ->
        :ok
    end
  end

  defp broadcast_run_updated_for_job_pg(_), do: :ok
end
