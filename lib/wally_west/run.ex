defmodule WallyWest.Run do
  @moduledoc false

  def derive(pipeline, jobs) when is_list(jobs) do
    steps =
      case pipeline do
        %{steps: steps} when is_list(steps) -> steps
        _ -> []
      end

    active = Enum.reject(jobs, &(Map.get(&1, :superseded, false) == true))

    cond do
      Enum.any?(active, &(&1.status == "running")) ->
        "running"

      Enum.any?(active, &(&1.status == "waiting_approval")) ->
        "waiting_approval"

      blocking?(steps, active) ->
        "failed"

      Enum.any?(active, &(&1.status == "queued")) ->
        "queued"

      Enum.any?(active, &(&1.status == "cancelled")) ->
        "cancelled"

      steps != [] and settled?(steps, active) ->
        "succeeded"

      steps == [] and active != [] and
          Enum.all?(active, &(&1.status in ["succeeded", "skipped"])) ->
        "succeeded"

      true ->
        "queued"
    end
  end

  def list do
    jobs = WallyWest.Queue.list_jobs()
    pipelines = Map.new(WallyWest.Queue.list_pipelines(), &{&1.id, &1})

    records =
      WallyWest.Queue.list_triggers()
      |> Enum.reject(& &1.rule)
      |> Map.new(&{&1.id, &1})

    by_trigger = Enum.group_by(jobs, & &1.trigger_id)

    (Map.keys(records) ++ Map.keys(by_trigger))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.map(&build(&1, Map.get(records, &1), Map.get(by_trigger, &1, []), pipelines))
    |> Enum.sort_by(&stamp/1, :desc)
  end

  defp build(id, trigger, jobs, pipelines) do
    pipeline_id =
      cond do
        is_map(trigger) -> trigger.pipeline_id
        jobs != [] -> hd(jobs).pipeline_id
        true -> nil
      end

    pipeline = Map.get(pipelines, pipeline_id)
    steps = graph_steps(trigger, pipeline, jobs)
    active = Enum.reject(jobs, &(Map.get(&1, :superseded, false) == true))
    by_key = Map.new(active, &{&1.step_key, &1})

    env_keys =
      case trigger && Map.get(trigger, :env) do
        m when is_map(m) -> m |> Map.keys() |> Enum.map(&to_string/1) |> Enum.sort()
        _ -> []
      end

    tests = WallyWest.Junit.aggregate(active)

    run_outputs =
      Enum.reduce(steps, %{}, fn step, acc ->
        case Map.get(by_key, step.key) do
          %{outputs: out} when is_map(out) and map_size(out) > 0 ->
            Map.put(acc, step.key, out)

          _ ->
            acc
        end
      end)

    %{
      id: id,
      trigger_id: id,
      pipeline_id: pipeline_id,
      pipeline_name: pipeline && pipeline.name,
      kind: trigger && Map.get(trigger, :kind),
      provider: trigger && Map.get(trigger, :provider),
      repo: trigger && Map.get(trigger, :repo),
      revision: trigger && Map.get(trigger, :revision),
      upstream_trigger_id: trigger && Map.get(trigger, :upstream_trigger_id),
      upstream_pipeline_id: trigger && Map.get(trigger, :upstream_pipeline_id),
      env_keys: env_keys,
      outputs: run_outputs,
      status: derive(%{steps: steps}, jobs),
      inserted_at: inserted(trigger, jobs),
      tests: %{
        total: tests.total,
        failed: tests.failed,
        errors: tests.errors,
        skipped: tests.skipped,
        status: tests.status,
        error: tests.error
      },
      failed_cases: tests.failed_cases,
      steps:
        Enum.map(steps, fn step ->
          job = Map.get(by_key, step.key)

          view = %{
            key: step.key,
            name: Map.get(step, :name, step.key),
            continue_on_error: Map.get(step, :continue_on_error, false),
            needs: Map.get(step, :needs, []),
            if: Map.get(step, :if, "success"),
            kind: step_kind(step),
            commands: Map.get(step, :commands, []),
            image: Map.get(step, :image),
            timeout_seconds: Map.get(step, :timeout_seconds, 60),
            paths: Map.get(step, :paths, []),
            approval: Map.get(step, :approval, false),
            approval_expires_at: job && Map.get(job, :approval_expires_at),
            source: public_source(Map.get(step, :source)),
            job_id: job && job.id,
            status: job && job.status,
            exit_code: job && Map.get(job, :exit_code),
            scheduler_slot: job && Map.get(job, :scheduler_slot),
            runs_on:
              if(job,
                do: Map.get(job, :runs_on) || [],
                else: WallyWest.Queue.effective_runs_on(pipeline, step)
              ),
            runner_id: job && Map.get(job, :runner_id),
            runner_name: job && Map.get(job, :runner_name),
            runner_oci_runtime: job && Map.get(job, :runner_oci_runtime),
            unmatched_runs_on: if(job, do: WallyWest.Runners.unmatched_job?(job), else: false),
            attempt: job && Map.get(job, :attempt),
            error: job && Map.get(job, :error),
            source_status: job && Map.get(job, :source_status),
            approved_by: job && Map.get(job, :approved_by),
            rejected_by: job && Map.get(job, :rejected_by),
            approval_note: job && Map.get(job, :approval_note),
            log_bytes: if(job, do: byte_size(Map.get(job, :log) || ""), else: 0),
            artifacts_count: if(job, do: WallyWest.Artifacts.count_for_job(job), else: 0),
            tests: job && Map.get(job, :tests),
            outputs: (job && Map.get(job, :outputs)) || %{},
            workdir: Map.get(step, :workdir),
            when: Map.get(step, :when),
            environment: Map.get(step, :environment),
            matrix_group: Map.get(step, :matrix_group),
            matrix_index: Map.get(step, :matrix_index),
            matrix_total: Map.get(step, :matrix_total),
            matrix_values: Map.get(step, :matrix_values),
            dynamic_depth: Map.get(step, :dynamic_depth, 0),
            parent_step_key: Map.get(step, :parent_step_key)
          }

          case public_cache(Map.get(step, :cache)) do
            nil -> view
            cache -> Map.put(view, :cache, cache)
          end
        end)
    }
  end

  defp public_cache(%{key_files: key_files, paths: paths})
       when is_list(key_files) and is_list(paths) do
    %{key_files: key_files, paths: paths}
  end

  defp public_cache(_), do: nil

  defp public_source(%{provider: provider, repo: repo, revision: revision}) do
    %{provider: provider, repo: repo, revision: revision}
  end

  defp public_source(%{} = source) do
    Map.take(source, [:provider, :repo, :revision])
  end

  defp public_source(_), do: nil

  def graph_steps(trigger, pipeline, jobs) when is_list(jobs) do
    cond do
      is_map(trigger) and is_list(Map.get(trigger, :steps)) and trigger.steps != [] ->
        trigger.steps

      is_map(pipeline) and is_list(Map.get(pipeline, :steps)) and pipeline.steps != [] ->
        pipeline.steps

      true ->
        jobs
        |> Enum.reject(&(Map.get(&1, :superseded, false) == true))
        |> Enum.uniq_by(& &1.step_key)
        |> Enum.map(fn job ->
          %{
            key: job.step_key,
            name: job.step_key,
            continue_on_error: false,
            needs: [],
            if: "success"
          }
        end)
    end
  end

  def has_pending_ready_step?(steps, jobs) when is_list(steps) and is_list(jobs) do
    active = Enum.reject(jobs, &(Map.get(&1, :superseded, false) == true))
    existing = MapSet.new(active, & &1.step_key)
    {done, failed, skipped_set} = classify(steps, active)

    Enum.any?(steps, fn step ->
      not MapSet.member?(existing, step.key) and step_ready?(step, done, failed, skipped_set)
    end)
  end

  defp inserted(trigger, jobs) do
    cond do
      is_map(trigger) and match?(%DateTime{}, Map.get(trigger, :inserted_at)) ->
        trigger.inserted_at

      true ->
        jobs
        |> Enum.map(&Map.get(&1, :inserted_at))
        |> Enum.filter(&match?(%DateTime{}, &1))
        |> Enum.sort(DateTime)
        |> List.first()
    end
  end

  defp stamp(%{inserted_at: %DateTime{} = at}), do: DateTime.to_unix(at, :microsecond)
  defp stamp(_), do: 0

  defp blocking?(steps, jobs) do
    Enum.any?(jobs, fn job ->
      job.status == "failed" and not continue?(steps, job.step_key)
    end)
  end

  defp continue?(steps, key) do
    case Enum.find(steps, &(&1.key == key)) do
      %{continue_on_error: true} -> true
      _ -> false
    end
  end

  defp settled?(steps, jobs) do
    by_key = Map.new(jobs, &{&1.step_key, &1})
    {done, failed, skipped_set} = classify(steps, jobs)
    Enum.all?(steps, &step_ok?(&1, steps, by_key, done, failed, skipped_set))
  end

  defp classify(steps, jobs) do
    continued =
      MapSet.new(
        for job <- jobs,
            job.status == "failed" and continue?(steps, job.step_key),
            do: job.step_key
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

    skipped_set =
      jobs
      |> Enum.filter(&(&1.status == "skipped"))
      |> MapSet.new(& &1.step_key)

    {done, failed, skipped_set}
  end

  defp step_ok?(step, steps, by_key, done, failed, skipped_set) do
    case Map.get(by_key, step.key) do
      %{status: "succeeded"} -> true
      %{status: "skipped"} -> true
      %{status: "failed"} -> Map.get(step, :continue_on_error, false) == true
      nil -> skipped?(step, steps, by_key, done, failed, skipped_set, MapSet.new())
      _ -> false
    end
  end

  defp skipped?(step, steps, by_key, done, failed, skipped_set, stack) do
    if MapSet.member?(stack, step.key) do
      false
    else
      stack = MapSet.put(stack, step.key)
      needs = Map.get(step, :needs, [])

      resolved =
        Enum.all?(needs, fn need ->
          case Map.get(by_key, need) do
            %{status: status} when status in ["succeeded", "failed", "cancelled", "skipped"] ->
              true

            %{} ->
              false

            nil ->
              case Enum.find(steps, &(&1.key == need)) do
                nil -> false
                dep -> skipped?(dep, steps, by_key, done, failed, skipped_set, stack)
              end
          end
        end)

      resolved and not step_ready?(step, done, failed, skipped_set)
    end
  end

  defp step_kind(step) do
    cond do
      WallyWest.Contract.gate_step?(step) -> "gate"
      is_binary(Map.get(step, :image)) and Map.get(step, :image) != "" -> "imagem"
      is_map(Map.get(step, :source)) -> "fonte"
      true -> "comando"
    end
  end

  defp step_ready?(step, done, failed, skipped_set) do
    needs = Map.get(step, :needs, [])
    finished = done |> MapSet.union(failed) |> MapSet.union(skipped_set)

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
end
