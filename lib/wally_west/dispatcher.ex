defmodule WallyWest.Dispatcher do
  @moduledoc """
  Parte o grafo em jobs e ocupa no máximo uma vaga por scheduler.
  """

  use GenServer
  require Logger

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  def trigger(pipeline_id, attrs), do: GenServer.call(__MODULE__, {:trigger, pipeline_id, attrs})

  def fire_downstream(pipeline_id, parent) when is_map(parent),
    do: GenServer.call(__MODULE__, {:fire_downstream, pipeline_id, parent})

  def append_dynamic_steps(job_id, raw_json_or_map),
    do: GenServer.call(__MODULE__, {:append_dynamic_steps, job_id, raw_json_or_map})

  def step_finished(pipeline_id, trigger_id),
    do: GenServer.cast(__MODULE__, {:step_finished, pipeline_id, trigger_id})

  def expire_gates(now \\ WallyWest.Clock.utc_now()),
    do: GenServer.call(__MODULE__, {:expire_gates, now})

  def expire_leases(now_ms \\ System.system_time(:millisecond)),
    do: GenServer.call(__MODULE__, {:expire_leases, now_ms})

  def nudge, do: GenServer.cast(__MODULE__, :nudge)

  def fire_due(now \\ System.monotonic_time(:millisecond)),
    do: GenServer.call(__MODULE__, {:fire_due, now})

  @impl true
  def init(:ok) do
    _ =
      with_housekeeping_lease(fn _epoch ->
        expire_due_gates(WallyWest.Clock.utc_now())
        :ok
      end)

    schedule_tick()
    {:ok, %{}}
  end

  @impl true
  def handle_call({:trigger, pipeline_id, attrs}, _from, state) do
    reply =
      case WallyWest.Queue.get_pipeline(pipeline_id) do
        nil ->
          {:error, :not_found}

        pipeline ->
          case WallyWest.Contract.parse_trigger(attrs) do
            {:error, reason} ->
              {:error, reason}

            {:ok, parsed} ->
              live = WallyWest.Queue.get_pipeline(pipeline_id) || pipeline

              case WallyWest.Contract.apply_pipeline_parameters(live, parsed) do
                {:error, reason} ->
                  {:error, reason}

                {:ok, env} ->
                  parsed =
                    parsed
                    |> Map.put(:env, env)
                    |> attach_snapshot_steps(attrs)
                    |> attach_triggered_by(attrs)
                    |> attach_via_plugin(attrs)
                    |> attach_fork_flag(attrs)

                  live = WallyWest.Queue.get_pipeline(pipeline_id) || live

                  source_steps =
                    case Map.get(parsed, :steps) do
                      steps when is_list(steps) and steps != [] -> steps
                      _ -> live.steps
                    end

                  case WallyWest.Templates.expand_steps(source_steps) do
                    {:error, reason} ->
                      {:error, reason}

                    {:ok, expanded} ->
                      ws_id =
                        WallyWest.Workspaces.normalize_workspace_id(Map.get(live, :workspace_id))

                      prio =
                        WallyWest.Workspaces.normalize_priority(
                          Map.get(parsed, :priority) || Map.get(live, :priority)
                        )

                      with :ok <- check_trigger_quota(parsed, ws_id, prio),
                           {:ok, env_checked} <-
                             apply_protected_environments(parsed, ws_id, expanded) do
                        parsed =
                          parsed
                          |> Map.put(:workspace_id, ws_id)
                          |> Map.put(:priority, prio)
                          |> Map.put(:steps, env_checked)

                        trigger = WallyWest.Queue.insert_trigger(pipeline_id, parsed)
                        live = WallyWest.Queue.get_pipeline(pipeline_id) || live
                        unless trigger.rule, do: admit_trigger(live, trigger)
                        pump()

                        if not trigger.rule and active_jobs(trigger.id) == [] do
                          maybe_cleanup_finished_run(pipeline_id, trigger.id)
                          maybe_schedule_downstream(pipeline_id, trigger.id)
                        end

                        {:ok, WallyWest.Queue.get_trigger(trigger.id) || trigger}
                      end
                  end
              end
          end
      end

    {:reply, reply, state}
  end

  def handle_call({:fire_downstream, pipeline_id, parent}, _from, state) do
    {:reply, start_downstream(pipeline_id, parent), state}
  end

  def handle_call({:append_dynamic_steps, job_id, raw_json_or_map}, _from, state) do
    reply =
      with job when is_map(job) <- WallyWest.Queue.get_job(job_id),
           trigger when is_map(trigger) <- find_trigger(job.trigger_id),
           pipeline <- WallyWest.Queue.get_pipeline(job.pipeline_id),
           {:ok, child_steps} <-
             WallyWest.Matrix.parse_dynamic_child_steps(raw_json_or_map, job, trigger, pipeline),
           {:ok, _updated_trigger} <-
             WallyWest.Queue.append_trigger_steps(trigger.id, child_steps) do
        {:ok, child_steps}
      else
        nil -> {:error, :not_found}
        {:error, reason} -> {:error, reason}
      end

    {:reply, reply, state}
  end

  def handle_call({:fire_due, now}, _from, state) do
    fire_rules(now)
    expire_due_gates(WallyWest.Clock.utc_now())
    expire_due_leases(System.system_time(:millisecond))

    if Process.whereis(WallyWest.Runners) do
      _ = WallyWest.Runners.prune_expired_ephemeral(System.system_time(:millisecond))
    end

    pump()
    {:reply, :ok, state}
  end

  def handle_call({:expire_gates, now}, _from, state) do
    expire_due_gates(now)
    pump()
    {:reply, :ok, state}
  end

  def handle_call({:expire_leases, now_ms}, _from, state) do
    expired = expire_due_leases(now_ms)
    pump()
    {:reply, expired, state}
  end

  @impl true
  def handle_cast({:step_finished, pipeline_id, trigger_id}, state) do
    case {WallyWest.Queue.get_pipeline(pipeline_id), find_trigger(trigger_id)} do
      {pipeline, trigger} when is_map(pipeline) and is_map(trigger) ->
        enforce_matrix_fail_fast(pipeline, trigger)

        unless Map.get(trigger, :concurrency_gate) in ["held", "superseded"] do
          enqueue_ready(pipeline, trigger)
        end

      _ ->
        :ok
    end

    release_concurrency_waits()
    pump()
    maybe_cleanup_finished_run(pipeline_id, trigger_id)
    maybe_schedule_downstream(pipeline_id, trigger_id)
    {:noreply, state}
  end

  def handle_cast(:nudge, state) do
    pump()
    {:noreply, state}
  end

  @impl true
  def handle_info(:tick, state) do
    _ =
      with_housekeeping_lease(fn _epoch ->
        fire_rules(System.monotonic_time(:millisecond))
        expire_due_gates(WallyWest.Clock.utc_now())
        expire_due_leases(System.system_time(:millisecond))

        if Process.whereis(WallyWest.Runners) do
          _ = WallyWest.Runners.prune_expired_ephemeral(System.system_time(:millisecond))
        end

        :ok
      end)

    pump()
    schedule_tick()
    {:noreply, state}
  end

  defp with_housekeeping_lease(fun) when is_function(fun, 1) do
    if Code.ensure_loaded?(WallyWest.ClusterLease) and
         function_exported?(WallyWest.ClusterLease, :with_lease, 3) do
      WallyWest.ClusterLease.with_lease("dispatcher_housekeeping", 5_000, fun)
    else
      fun.(1)
    end
  end

  defp expire_due_gates(now) do
    WallyWest.Queue.expire_due_gates(now)
    |> Enum.each(fn job ->
      case {WallyWest.Queue.get_pipeline(job.pipeline_id), find_trigger(job.trigger_id)} do
        {pipeline, trigger} when is_map(pipeline) and is_map(trigger) ->
          unless Map.get(trigger, :concurrency_gate) in ["held", "superseded"] do
            enqueue_ready(pipeline, trigger)
          end

          maybe_cleanup_finished_run(job.pipeline_id, job.trigger_id)

        _ ->
          maybe_cleanup_finished_run(job.pipeline_id, job.trigger_id)
      end
    end)

    release_concurrency_waits()
  end

  defp expire_due_leases(now_ms) do
    expired = WallyWest.Queue.expire_due_leases(now_ms)

    Enum.each(expired, fn job ->
      outcome = %{status: "failed", exit_code: nil, error: "RUNNER_LEASE_EXPIRED"}
      retried? = WallyWest.Retry.maybe_retry(job.id, outcome)

      if not retried? do
        case {WallyWest.Queue.get_pipeline(job.pipeline_id), find_trigger(job.trigger_id)} do
          {pipeline, trigger} when is_map(pipeline) and is_map(trigger) ->
            unless Map.get(trigger, :concurrency_gate) in ["held", "superseded"] do
              enqueue_ready(pipeline, trigger)
            end

            maybe_cleanup_finished_run(job.pipeline_id, job.trigger_id)
            maybe_schedule_downstream(job.pipeline_id, job.trigger_id)

          _ ->
            maybe_cleanup_finished_run(job.pipeline_id, job.trigger_id)
        end
      end
    end)

    release_concurrency_waits()
    expired
  end

  defp fire_rules(now) do
    Enum.each(WallyWest.Queue.due_schedules(now), fn rule ->
      pipeline = WallyWest.Queue.get_pipeline(rule.pipeline_id)

      env =
        if is_map(pipeline) do
          case WallyWest.Contract.apply_pipeline_parameters(pipeline, %{
                 env: %{},
                 parameters: %{},
                 branch: nil,
                 revision: nil
               }) do
            {:ok, resolved} -> resolved
            {:error, _} -> :invalid
          end
        else
          %{}
        end

      if env != :invalid do
        case expand_schedule_steps(pipeline) do
          {:ok, expanded} ->
            occurrence = WallyWest.Queue.spawn_occurrence(rule, env, expanded)

            if is_map(occurrence) do
              admit_trigger(%{pipeline | steps: expanded}, occurrence)
            end

          {:error, _} ->
            :ok
        end
      end

      WallyWest.Queue.bump_schedule(rule, now)
    end)
  end

  @superseded_reason "SUPERSEDED_BY_NEWER_RUN"
  @active_job_statuses ["queued", "running", "waiting_approval"]

  defp admit_trigger(pipeline, trigger) do
    case effective_concurrency_policy(pipeline, trigger) do
      nil ->
        enqueue_ready(pipeline, trigger)

      {group, true} ->
        group
        |> runs_in_group()
        |> Enum.reject(&(&1.id == trigger.id))
        |> Enum.filter(fn run -> occupies?(run) or held?(run) end)
        |> Enum.each(&supersede_run/1)

        enqueue_ready(pipeline, trigger)

      {group, false} ->
        blocked? =
          group
          |> runs_in_group()
          |> Enum.reject(&(&1.id == trigger.id))
          |> Enum.any?(fn run -> occupies?(run) or held?(run) end)

        if blocked? do
          WallyWest.Queue.set_concurrency_gate(trigger.id, "held")
        else
          enqueue_ready(pipeline, trigger)
        end
    end
  end

  defp release_concurrency_waits do
    pipelines_by_id = Map.new(WallyWest.Queue.list_pipelines(), &{&1.id, &1})

    WallyWest.Queue.list_triggers()
    |> Enum.reject(&(&1.rule == true))
    |> Enum.filter(fn t -> held?(t) or occupies?(t) end)
    |> Enum.map(fn t ->
      case Map.get(pipelines_by_id, t.pipeline_id) do
        pipeline when is_map(pipeline) -> effective_concurrency_group(pipeline, t)
        _ -> nil
      end
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.each(&release_group/1)
  end

  defp release_group(group) do
    runs = runs_in_group(group)

    if not Enum.any?(runs, &occupies?/1) do
      case oldest_held(runs) do
        nil ->
          :ok

        trigger ->
          WallyWest.Queue.set_concurrency_gate(trigger.id, nil)
          pipeline = WallyWest.Queue.get_pipeline(trigger.pipeline_id)
          if is_map(pipeline), do: enqueue_ready(pipeline, trigger)
      end
    end
  end

  defp supersede_run(trigger) do
    jobs = active_jobs(trigger.id)

    if jobs == [] do
      materialize_superseded(trigger)
    else
      Enum.each(jobs, fn job ->
        _ = WallyWest.Queue.cancel(job.id, @superseded_reason)
      end)
    end

    _ = WallyWest.Queue.set_concurrency_gate(trigger.id, "superseded")
    _ = WallyWest.Scm.cleanup_run_objects(trigger.id)
  end

  defp materialize_superseded(trigger) do
    case WallyWest.Queue.get_pipeline(trigger.pipeline_id) do
      pipeline when is_map(pipeline) ->
        case graph_steps(trigger, pipeline) do
          [step | _] ->
            case WallyWest.Queue.enqueue_dispatched(pipeline.id, trigger.id, step) do
              {:ok, job} -> WallyWest.Queue.cancel(job.id, @superseded_reason)
              _ -> :ok
            end

          _ ->
            :ok
        end

      _ ->
        :ok
    end
  end

  defp effective_concurrency_policy(pipeline, trigger) do
    case Map.get(pipeline, :concurrency) do
      %{group: group, cancel_in_progress: flag} when is_binary(group) and is_boolean(flag) ->
        {resolve_group_name(group, trigger), flag}

      _ ->
        nil
    end
  end

  defp effective_concurrency_group(pipeline, trigger) do
    case effective_concurrency_policy(pipeline, trigger) do
      {group, _flag} -> group
      nil -> nil
    end
  end

  defp resolve_group_name(template, trigger) when is_binary(template) do
    if String.contains?(template, "${branch}") do
      raw_branch =
        (is_map(trigger) && (Map.get(trigger, :branch) || Map.get(trigger, :revision))) ||
          "default"

      String.replace(template, "${branch}", sanitize_group_branch(raw_branch))
    else
      template
    end
  end

  defp sanitize_group_branch(value) when is_binary(value) do
    cleaned =
      value
      |> String.trim()
      |> String.replace_prefix("refs/heads/", "")
      |> String.replace_prefix("refs/tags/", "")
      |> String.replace(~r/[^A-Za-z0-9._\/-]/, "_")

    if cleaned == "", do: "default", else: cleaned
  end

  defp sanitize_group_branch(_), do: "default"

  defp runs_in_group(group) when is_binary(group) do
    pipelines_by_id = Map.new(WallyWest.Queue.list_pipelines(), &{&1.id, &1})

    WallyWest.Queue.list_triggers()
    |> Enum.filter(fn trigger ->
      if trigger.rule == true do
        false
      else
        case Map.get(pipelines_by_id, trigger.pipeline_id) do
          pipeline when is_map(pipeline) ->
            effective_concurrency_group(pipeline, trigger) == group

          _ ->
            false
        end
      end
    end)
  end

  defp occupies?(trigger) do
    Map.get(trigger, :concurrency_gate) not in ["held", "superseded"] and
      active_jobs(trigger.id) != []
  end

  defp held?(trigger), do: Map.get(trigger, :concurrency_gate) == "held"

  defp oldest_held(runs) do
    runs
    |> Enum.filter(&held?/1)
    |> Enum.sort_by(& &1.inserted_at, DateTime)
    |> List.first()
  end

  defp active_jobs(trigger_id) do
    trigger_id
    |> WallyWest.Queue.list_jobs_for_trigger()
    |> Enum.filter(fn job ->
      not Map.get(job, :superseded, false) and
        job.status in @active_job_statuses
    end)
  end

  defp enqueue_ready(pipeline, trigger, depth \\ 0) do
    steps = graph_steps(trigger, pipeline)

    jobs =
      trigger.id
      |> WallyWest.Queue.list_jobs_for_trigger()
      |> Enum.reject(&Map.get(&1, :superseded, false))

    continued =
      MapSet.new(
        for job <- jobs, job.status == "failed" and continued?(steps, job), do: job.step_key
      )

    done =
      jobs
      |> Enum.filter(&(&1.status == "succeeded"))
      |> MapSet.new(& &1.step_key)
      |> MapSet.union(continued)

    failed =
      jobs
      |> Enum.filter(&(&1.status == "failed" and &1.step_key not in continued))
      |> MapSet.new(& &1.step_key)

    skipped =
      jobs
      |> Enum.filter(&(&1.status == "skipped"))
      |> MapSet.new(& &1.step_key)

    resolved =
      done
      |> MapSet.union(failed)
      |> MapSet.union(skipped)

    existing =
      jobs
      |> Enum.reject(&Map.get(&1, :superseded, false))
      |> MapSet.new(& &1.step_key)

    outputs_by_step = collect_trigger_outputs(jobs)
    outputs_env = build_trigger_outputs_env(outputs_by_step)

    failed_matrix_groups = failed_fail_fast_matrix_groups(steps, jobs, continued)
    active_by_group = active_matrix_group_counts(steps, jobs)

    {_final_groups, skipped_any?} =
      Enum.reduce(steps, {active_by_group, false}, fn step, {acc_groups, acc_skipped?} ->
        grp = Map.get(step, :matrix_group)
        cap = Map.get(step, :matrix_max_parallel)
        in_flight = if is_binary(grp), do: Map.get(acc_groups, grp, 0), else: 0

        blocked_by_fail_fast? = is_binary(grp) and MapSet.member?(failed_matrix_groups, grp)
        blocked_by_cap? = is_binary(grp) and is_integer(cap) and cap >= 1 and in_flight >= cap
        needs = Map.get(step, :needs, [])
        when_spec = Map.get(step, :when)
        all_needs_resolved? = Enum.all?(needs, &MapSet.member?(resolved, &1))

        cond do
          step.key in existing or blocked_by_fail_fast? or blocked_by_cap? ->
            {acc_groups, acc_skipped?}

          step_ready?(step, done, failed, skipped) ->
            if is_map(when_spec) and map_size(when_spec) > 0 and
                 not WallyWest.Contract.evaluate_when(
                   when_spec,
                   build_when_context(pipeline, trigger, step, outputs_by_step, outputs_env)
                 ) do
              _ =
                WallyWest.Queue.enqueue_skipped(
                  pipeline.id,
                  trigger.id,
                  step,
                  "[when] condição declarativa avaliada como false — step skipped"
                )

              {acc_groups, true}
            else
              WallyWest.Queue.enqueue_dispatched(pipeline.id, trigger.id, step)

              next_groups =
                if is_binary(grp), do: Map.put(acc_groups, grp, in_flight + 1), else: acc_groups

              {next_groups, acc_skipped?}
            end

          all_needs_resolved? and is_map(when_spec) and Map.get(when_spec, "status") == "failure" ->
            _ =
              WallyWest.Queue.enqueue_skipped(
                pipeline.id,
                trigger.id,
                step,
                "[when] status=failure não satisfeito — step skipped"
              )

            {acc_groups, true}

          all_needs_resolved? and not Enum.any?(needs, &MapSet.member?(failed, &1)) and
              Enum.any?(needs, &MapSet.member?(skipped, &1)) ->
            _ =
              WallyWest.Queue.enqueue_skipped(
                pipeline.id,
                trigger.id,
                step,
                "[when] step ignorado (dependência anterior skipped)"
              )

            {acc_groups, true}

          true ->
            {acc_groups, acc_skipped?}
        end
      end)

    if skipped_any? and depth < 32 do
      enqueue_ready(pipeline, trigger, depth + 1)
    else
      :ok
    end
  end

  defp collect_trigger_outputs(jobs) when is_list(jobs) do
    Enum.reduce(jobs, %{}, fn job, acc ->
      case Map.get(job, :outputs) do
        out when is_map(out) and map_size(out) > 0 ->
          Map.put(acc, job.step_key, out)

        _ ->
          acc
      end
    end)
  end

  defp build_trigger_outputs_env(outputs_by_step) when is_map(outputs_by_step) do
    Enum.reduce(outputs_by_step, %{}, fn {step_k, kv}, acc ->
      Enum.reduce(kv, acc, fn {out_k, out_v}, inner ->
        case WallyWest.Contract.wally_out_env_name(step_k, out_k) do
          name when is_binary(name) -> Map.put(inner, name, to_string(out_v))
          _ -> inner
        end
      end)
    end)
  end

  defp build_when_context(pipeline, trigger, step, outputs_by_step, outputs_env) do
    builtins = WallyWest.Contract.build_builtin_wally_env(pipeline, trigger, step)

    pipeline_env =
      case Map.get(pipeline, :env) do
        m when is_map(m) -> Map.new(m, fn {k, v} -> {to_string(k), to_string(v)} end)
        _ -> %{}
      end

    trigger_env =
      case Map.get(trigger, :env) do
        m when is_map(m) -> Map.new(m, fn {k, v} -> {to_string(k), to_string(v)} end)
        _ -> %{}
      end

    base_env =
      builtins
      |> Map.merge(outputs_env)
      |> Map.merge(pipeline_env)
      |> Map.merge(trigger_env)

    raw_step_env =
      case Map.get(step, :env) do
        m when is_map(m) -> Map.new(m, fn {k, v} -> {to_string(k), to_string(v)} end)
        _ -> %{}
      end

    expanded_step_env =
      WallyWest.Contract.expand_runtime_env_map(raw_step_env, base_env, outputs_by_step)

    effective_env =
      builtins
      |> Map.merge(outputs_env)
      |> Map.merge(pipeline_env)
      |> Map.merge(expanded_step_env)
      |> Map.merge(trigger_env)

    %{
      event: Map.get(effective_env, "WALLY_EVENT") || Map.get(builtins, "WALLY_EVENT", ""),
      branch: Map.get(effective_env, "WALLY_BRANCH") || Map.get(builtins, "WALLY_BRANCH", ""),
      tag: Map.get(effective_env, "WALLY_TAG") || Map.get(builtins, "WALLY_TAG", ""),
      env: effective_env,
      outputs: outputs_by_step
    }
  end

  defp enforce_matrix_fail_fast(pipeline, trigger) do
    steps = graph_steps(trigger, pipeline)

    jobs =
      trigger.id
      |> WallyWest.Queue.list_jobs_for_trigger()
      |> Enum.reject(&Map.get(&1, :superseded, false))

    continued =
      MapSet.new(
        for job <- jobs, job.status == "failed" and continued?(steps, job), do: job.step_key
      )

    failed_groups = failed_fail_fast_matrix_groups(steps, jobs, continued)

    if MapSet.size(failed_groups) > 0 do
      steps_by_key = Map.new(steps, &{&1.key, &1})

      Enum.each(jobs, fn job ->
        step = Map.get(steps_by_key, job.step_key)
        grp = step && Map.get(step, :matrix_group)

        if is_binary(grp) and MapSet.member?(failed_groups, grp) and
             job.status in @active_job_statuses do
          _ = WallyWest.Queue.cancel(job.id, "MATRIX_FAIL_FAST")
        end
      end)
    end
  end

  defp failed_fail_fast_matrix_groups(steps, jobs, continued) do
    steps_by_key = Map.new(steps, &{&1.key, &1})

    Enum.reduce(jobs, MapSet.new(), fn job, acc ->
      step = Map.get(steps_by_key, job.step_key)
      grp = step && Map.get(step, :matrix_group)

      if is_binary(grp) and job.status == "failed" and not MapSet.member?(continued, job.step_key) and
           Map.get(step, :matrix_fail_fast, true) == true do
        MapSet.put(acc, grp)
      else
        acc
      end
    end)
  end

  defp active_matrix_group_counts(steps, jobs) do
    steps_by_key = Map.new(steps, &{&1.key, &1})

    Enum.reduce(jobs, %{}, fn job, acc ->
      step = Map.get(steps_by_key, job.step_key)
      grp = step && Map.get(step, :matrix_group)

      if is_binary(grp) and job.status in @active_job_statuses do
        Map.update(acc, grp, 1, &(&1 + 1))
      else
        acc
      end
    end)
  end

  defp attach_snapshot_steps(parsed, attrs) when is_map(parsed) and is_map(attrs) do
    steps = Map.get(attrs, "snapshot_steps") || Map.get(attrs, :snapshot_steps)

    if is_list(steps) and steps != [] do
      Map.put(parsed, :steps, steps)
    else
      parsed
    end
  end

  defp attach_snapshot_steps(parsed, _), do: parsed

  defp expand_schedule_steps(pipeline) when is_map(pipeline) do
    WallyWest.Templates.expand_steps(pipeline.steps || [])
  end

  defp expand_schedule_steps(_), do: {:error, :invalid_pipeline}

  defp attach_triggered_by(parsed, attrs) when is_map(parsed) and is_map(attrs) do
    case Map.get(attrs, "triggered_by") || Map.get(attrs, :triggered_by) do
      nil -> parsed
      triggered_by -> Map.put(parsed, :triggered_by, triggered_by)
    end
  end

  defp attach_triggered_by(parsed, _), do: parsed

  defp attach_via_plugin(parsed, attrs) when is_map(parsed) and is_map(attrs) do
    case Map.get(attrs, "via_plugin") || Map.get(attrs, :via_plugin) do
      id when is_binary(id) and id != "" -> Map.put(parsed, :via_plugin, id)
      _ -> parsed
    end
  end

  defp attach_via_plugin(parsed, _), do: parsed

  defp check_trigger_quota(%{kind: "schedule"}, _ws_id, _prio), do: :ok

  defp check_trigger_quota(_parsed, ws_id, prio) do
    WallyWest.Workspaces.check_admission_quota(ws_id, prio)
  end

  defp apply_protected_environments(%{kind: "schedule"}, _ws_id, steps), do: {:ok, steps}

  defp apply_protected_environments(parsed, ws_id, steps) when is_list(steps) do
    now = WallyWest.Clock.utc_now()

    Enum.reduce_while(steps, {:ok, []}, fn step, {:ok, acc} ->
      case WallyWest.Environments.evaluate_step_gate(ws_id, step, parsed, now) do
        {:ok, enriched_step} ->
          {:cont, {:ok, [enriched_step | acc]}}

        {:deny, reason, _msg} ->
          {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, rev} -> {:ok, Enum.reverse(rev)}
      {:error, _} = err -> err
    end
  end

  defp attach_fork_flag(parsed, attrs) when is_map(parsed) and is_map(attrs) do
    if Map.get(attrs, "fork_mr") == true or Map.get(attrs, :fork_mr) == true do
      Map.put(parsed, :fork_mr, true)
    else
      parsed
    end
  end

  defp attach_fork_flag(parsed, _), do: parsed

  defp maybe_cleanup_finished_run(pipeline_id, trigger_id)
       when is_binary(trigger_id) and trigger_id != "" do
    trigger = find_trigger(trigger_id)
    pipeline = is_binary(pipeline_id) && WallyWest.Queue.get_pipeline(pipeline_id)

    cond do
      is_nil(trigger) ->
        _ = WallyWest.Scm.cleanup_run_objects(trigger_id)

      trigger.rule == true ->
        :ok

      active_jobs(trigger_id) != [] ->
        :ok

      Map.get(trigger, :concurrency_gate) == "held" ->
        :ok

      true ->
        jobs =
          trigger_id
          |> WallyWest.Queue.list_jobs_for_trigger()
          |> Enum.reject(&Map.get(&1, :superseded, false))

        steps =
          if is_map(pipeline) do
            graph_steps(trigger, pipeline)
          else
            Map.get(trigger, :steps) || []
          end

        status = WallyWest.Run.derive(%{steps: steps}, jobs)

        if jobs != [] and status in ["succeeded", "failed", "cancelled"] do
          _ = WallyWest.Scm.cleanup_run_objects(trigger_id)
        end
    end

    :ok
  end

  defp maybe_cleanup_finished_run(_, _), do: :ok

  defp maybe_schedule_downstream(pipeline_id, trigger_id) do
    trigger = find_trigger(trigger_id)
    pipeline = WallyWest.Queue.get_pipeline(pipeline_id)

    if is_map(trigger) and is_map(pipeline) and trigger.rule != true and
         Map.get(trigger, :downstream_fired) != true do
      jobs = WallyWest.Queue.list_jobs_for_trigger(trigger_id)

      status = WallyWest.Run.derive(%{steps: graph_steps(trigger, pipeline)}, jobs)

      if status == "succeeded" do
        case WallyWest.Queue.mark_downstream_fired(trigger_id) do
          {:ok, marked} ->
            parent = marked || trigger

            Task.start(fn ->
              fire_consumers(pipeline, parent)
            end)

          _ ->
            :ok
        end
      end
    end

    :ok
  end

  defp fire_consumers(pipeline, parent) do
    pipeline
    |> WallyWest.Upstream.consumers_of()
    |> Enum.each(fn consumer ->
      case fire_downstream(consumer.id, parent) do
        {:ok, _child} ->
          :ok

        {:error, reason} ->
          log_downstream_failure(parent, consumer, reason)

        other ->
          log_downstream_failure(parent, consumer, other)
      end
    end)
  rescue
    error ->
      log_downstream_failure(parent, pipeline, Exception.message(error))
  end

  defp start_downstream(pipeline_id, parent) when is_map(parent) do
    case WallyWest.Queue.get_pipeline(pipeline_id) do
      nil ->
        {:error, :not_found}

      pipeline ->
        parsed = %{
          kind: "pipeline",
          provider: Map.get(parent, :provider),
          every_seconds: nil,
          repo: Map.get(parent, :repo),
          revision: Map.get(parent, :revision),
          branch: Map.get(parent, :branch) || Map.get(parent, :revision),
          triggered_by: Map.get(parent, :triggered_by),
          env: %{"WALLY_EVENT" => "pipeline"},
          parameters: %{},
          event: "pipeline",
          upstream_trigger_id: Map.get(parent, :id),
          upstream_pipeline_id: Map.get(parent, :pipeline_id)
        }

        case WallyWest.Contract.apply_pipeline_parameters(pipeline, parsed) do
          {:error, reason} ->
            {:error, reason}

          {:ok, env} ->
            parsed = Map.put(parsed, :env, Map.merge(parsed.env, env))
            live = WallyWest.Queue.get_pipeline(pipeline_id) || pipeline

            case WallyWest.Templates.expand_steps(live.steps) do
              {:error, reason} ->
                {:error, reason}

              {:ok, expanded} ->
                parsed = Map.put(parsed, :steps, expanded)
                trigger = WallyWest.Queue.insert_trigger(pipeline_id, parsed)
                live = WallyWest.Queue.get_pipeline(pipeline_id) || live
                unless trigger.rule, do: admit_trigger(live, trigger)
                pump()
                {:ok, WallyWest.Queue.get_trigger(trigger.id) || trigger}
            end
        end
    end
  end

  defp start_downstream(_, _), do: {:error, :invalid_trigger}

  defp log_downstream_failure(parent, consumer, reason) do
    parent_id = Map.get(parent, :id)
    consumer_name = consumer_label(consumer)
    line = "[downstream] falha ao disparar #{consumer_name}: #{inspect(reason)}\n"

    Logger.error("downstream pipeline trigger failed",
      trigger_id: parent_id,
      pipeline_id: Map.get(parent, :pipeline_id),
      consumer: consumer_name,
      reason: inspect(reason)
    )

    parent_id
    |> parent_log_job()
    |> case do
      %{id: job_id} -> WallyWest.Queue.append_log(job_id, line)
      _ -> :ok
    end
  end

  defp consumer_label(%{name: name}) when is_binary(name), do: name
  defp consumer_label(%{id: id}) when is_binary(id), do: id
  defp consumer_label(_), do: "pipeline"

  defp parent_log_job(trigger_id) when is_binary(trigger_id) do
    trigger_id
    |> WallyWest.Queue.list_jobs_for_trigger()
    |> Enum.reject(&Map.get(&1, :superseded, false))
    |> Enum.sort_by(
      fn job ->
        case Map.get(job, :finished_at) do
          %DateTime{} = at -> DateTime.to_unix(at, :microsecond)
          _ -> 0
        end
      end,
      :desc
    )
    |> List.first()
  end

  defp parent_log_job(_), do: nil

  defp graph_steps(trigger, pipeline) do
    case Map.get(trigger, :steps) do
      steps when is_list(steps) and steps != [] -> steps
      _ -> pipeline.steps
    end
  end

  defp continued?(steps, job) when is_list(steps) do
    case Enum.find(steps, &(&1.key == job.step_key)) do
      %{continue_on_error: true} -> true
      _ -> false
    end
  end

  defp step_ready?(step, done, failed, skipped) do
    needs = Map.get(step, :needs, [])
    finished = done |> MapSet.union(failed) |> MapSet.union(skipped)

    effective_if =
      case Map.get(step, :when) do
        %{"status" => st} when is_binary(st) -> st
        _ -> Map.get(step, :if, "success")
      end

    case effective_if do
      "always" -> Enum.all?(needs, &MapSet.member?(finished, &1))
      "failure" -> needs != [] and Enum.any?(needs, &MapSet.member?(failed, &1))
      _ -> Enum.all?(needs, &MapSet.member?(done, &1))
    end
  end

  defp pump do
    with "all" <- WallyWest.role(),
         %{state: "active", tags: local_tags} = local <- WallyWest.Runners.local_runner_spec(),
         true <- Process.whereis(WallyWest.Capacity) != nil,
         true <- Process.whereis(WallyWest.JobSupervisor) != nil,
         true <- WallyWest.Queue.has_queued_for?(local_tags) do
      case WallyWest.Capacity.acquire() do
        :full ->
          :ok

        {:ok, slot} ->
          case WallyWest.Queue.claim_next_local(local, slot) do
            :empty ->
              WallyWest.Capacity.release(slot)

            {:ok, job} ->
              case DynamicSupervisor.start_child(WallyWest.JobSupervisor, {WallyWest.Job, job}) do
                {:ok, _pid} ->
                  pump()

                {:error, reason} ->
                  outcome = %{
                    status: "failed",
                    exit_code: nil,
                    log: inspect(reason)
                  }

                  Logger.error("failed to start job process",
                    job_id: job.id,
                    pipeline_id: job.pipeline_id,
                    step: job.step_key,
                    reason: inspect(reason)
                  )

                  WallyWest.Capacity.release(slot)
                  WallyWest.Queue.finish(job.id, outcome)
                  WallyWest.Proc.emit_finish(job, outcome, 0)
              end
          end
      end
    else
      _ -> :ok
    end
  end

  defp find_trigger(id) when is_binary(id) do
    WallyWest.Queue.get_trigger(id)
  end

  defp find_trigger(_), do: nil

  defp schedule_tick do
    Process.send_after(self(), :tick, Application.get_env(:wally_west, :tick_ms, 1_000))
  end
end
