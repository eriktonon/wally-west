defmodule WallyWest.Events do
  @moduledoc """
  Barramento leve em memória baseado em `Registry` (`:duplicate`) para streaming SSE
  em tempo real (`job_updated`, `job_log`, `pipeline_updated`, `run_updated`) e
  enriquecimento de metadados de jobs (`log_bytes`, `log_lines`, `artifacts_count`).
  """

  @registry WallyWest.EventRegistry
  @topic :stream

  def subscribe do
    if Process.whereis(@registry) do
      case Registry.register(@registry, @topic, []) do
        {:ok, _} -> :ok
        {:error, {:already_registered, _}} -> :ok
        _ -> :ok
      end
    else
      :disabled
    end
  end

  def broadcast(event_type, payload) when is_binary(event_type) do
    if Code.ensure_loaded?(WallyWest.PubSub) and
         function_exported?(WallyWest.PubSub, :broadcast_event, 2) do
      WallyWest.PubSub.broadcast_event(event_type, payload)
    else
      dispatch_local(event_type, payload)
    end
  end

  def dispatch_local(event_type, payload) when is_binary(event_type) do
    if Process.whereis(@registry) do
      Registry.dispatch(@registry, @topic, fn entries ->
        msg = {:wally_event, event_type, payload}
        for {pid, _} <- entries, do: send(pid, msg)
      end)
    end

    :ok
  end

  def enrich_job(job, opts \\ [hydrate_log: true])

  def enrich_job(%{} = job, opts) when is_list(opts) do
    hydrate? = Keyword.get(opts, :hydrate_log, true) == true
    runs_on = Map.get(job, :runs_on) || []

    {hydrated_log, log_bytes, log_lines} =
      if hydrate? do
        raw_log = resolve_job_log(job)
        {raw_log, byte_size(raw_log), count_lines(raw_log)}
      else
        inline =
          case Map.get(job, :log) do
            bin when is_binary(bin) and bin != "" ->
              bin

            _ ->
              if Map.get(job, :status) == "running" do
                live_log_for_job(Map.get(job, :id))
              else
                Map.get(job, :log)
              end
          end

        bytes =
          case Map.get(job, :log_bytes) do
            n when is_integer(n) and n >= 0 -> n
            _ -> if(is_binary(inline), do: byte_size(inline), else: 0)
          end

        lines =
          case Map.get(job, :log_lines) do
            n when is_integer(n) and n >= 0 -> n
            _ -> if(is_binary(inline), do: count_lines(inline), else: 0)
          end

        {nil, bytes, lines}
      end

    base =
      job
      |> Map.delete(:lease_expires_at)
      |> Map.merge(%{
        runs_on: runs_on,
        runner_id: Map.get(job, :runner_id),
        runner_name: Map.get(job, :runner_name),
        runner_oci_runtime: Map.get(job, :runner_oci_runtime),
        unmatched_runs_on: WallyWest.Runners.unmatched_job?(job),
        log_bytes: log_bytes,
        log_lines: log_lines,
        artifacts_count: WallyWest.Artifacts.count_for_job(job)
      })

    if hydrate? do
      Map.put(base, :log, hydrated_log)
    else
      Map.delete(base, :log)
    end
  end

  def job_summary(%{} = job) do
    enrich_job(job, hydrate_log: false)
  end

  defp resolve_job_log(%{} = job) do
    case Map.get(job, :log) do
      bin when is_binary(bin) and bin != "" ->
        bin

      _ ->
        live_log_for_job(Map.get(job, :id)) || WallyWest.LogStore.resolve_log(job)
    end
  end

  defp live_log_for_job(job_id) when is_binary(job_id) and job_id != "" do
    if Code.ensure_loaded?(WallyWest.PubSub) and
         function_exported?(WallyWest.PubSub, :get_live_log, 1) do
      case WallyWest.PubSub.get_live_log(job_id) do
        bin when is_binary(bin) and bin != "" -> bin
        _ -> nil
      end
    else
      nil
    end
  end

  defp live_log_for_job(_), do: nil

  def count_lines(nil), do: 0
  def count_lines(""), do: 0

  def count_lines(log) when is_binary(log) do
    trimmed = String.trim_trailing(log, "\n")

    if trimmed == "" do
      0
    else
      length(:binary.matches(trimmed, "\n")) + 1
    end
  end
end
