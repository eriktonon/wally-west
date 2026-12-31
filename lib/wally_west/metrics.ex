defmodule WallyWest.Metrics do
  @moduledoc """
  Exposição Prometheus (`text/plain; version=0.0.4`) com gauges do motor e contadores
  acumulados via `:telemetry` em tabela ETS `:public` com `write_concurrency: true`.
  Baixa cardinalidade estrita: sem logs, tokens, IDs de jobs ou payloads.
  """

  @table :wally_west_metrics_ets
  @handler_id "wally-west-prometheus-metrics"

  @job_statuses ~w(queued running succeeded failed cancelled waiting_approval superseded)
  @job_events ~w(enqueue start finish cancel)
  @store_ops ~w(write delete)
  @notification_results ~w(ok error)
  @cache_counters ~w(hit l1_hit s3_hit miss bytes_transferred)
  @plugin_states ~w(installed enabled disabled invalid)
  @plugin_gateway_status_classes ~w(2xx 4xx 5xx err)
  @plugin_webhook_outcomes ~w(ok error paused)

  @telemetry_events [
    [:wally_west, :job, :enqueue],
    [:wally_west, :job, :start],
    [:wally_west, :job, :finish],
    [:wally_west, :job, :cancel],
    [:wally_west, :store, :write],
    [:wally_west, :store, :delete],
    [:wally_west, :plugin_gateway, :request],
    [:wally_west, :plugin_webhook, :delivery],
    [:wally_west, :plugin_webhook_dropped]
  ]

  def setup do
    ensure_table()
    seed_zero_counters()

    case :telemetry.attach_many(
           @handler_id,
           @telemetry_events,
           &__MODULE__.handle_telemetry/4,
           nil
         ) do
      :ok -> :ok
      {:error, :already_exists} -> :ok
    end
  end

  def reset do
    setup()
    :ets.insert(@table, initial_counter_rows())
    :ok
  end

  def inc_notification(:ok), do: add_counter({:notification, "ok"}, 1)
  def inc_notification(:error), do: add_counter({:notification, "error"}, 1)
  def inc_notification(_), do: :ok

  def inc_cache(:hit), do: add_counter({:cache, "hit"}, 1)

  def inc_cache(:l1_hit) do
    add_counter({:cache, "hit"}, 1)
    add_counter({:cache, "l1_hit"}, 1)
  end

  def inc_cache(:s3_hit) do
    add_counter({:cache, "hit"}, 1)
    add_counter({:cache, "s3_hit"}, 1)
  end

  def inc_cache(:miss), do: add_counter({:cache, "miss"}, 1)
  def inc_cache(_), do: :ok

  def add_cache_bytes(bytes) when is_integer(bytes) and bytes > 0 do
    add_counter({:cache, "bytes_transferred"}, bytes)
  end

  def add_cache_bytes(_), do: :ok

  def handle_telemetry([:wally_west, :job, action], measurements, _metadata, _config)
      when action in [:enqueue, :start, :finish, :cancel] do
    count =
      case Map.get(measurements, :count) do
        n when is_integer(n) and n > 0 -> n
        _ -> 1
      end

    add_counter({:job_event, Atom.to_string(action)}, count)

    if action == :finish do
      case Map.get(measurements, :duration_ms) do
        ms when is_integer(ms) and ms >= 0 ->
          add_counter(:job_duration_ms_sum, ms)
          add_counter(:job_duration_ms_count, 1)

        _ ->
          :ok
      end
    end

    :ok
  end

  def handle_telemetry([:wally_west, :store, op], _measurements, _metadata, _config)
      when op in [:write, :delete] do
    add_counter({:store_op, Atom.to_string(op)}, 1)
    :ok
  end

  def handle_telemetry([:wally_west, :plugin_gateway, :request], _measurements, metadata, _config) do
    raw_cls = to_string(Map.get(metadata || %{}, :status_class, "err"))

    cls =
      if raw_cls in @plugin_gateway_status_classes do
        raw_cls
      else
        "err"
      end

    add_counter({:plugin_gateway_req, cls}, 1)
    :ok
  end

  def handle_telemetry([:wally_west, :plugin_webhook, :delivery], measurements, metadata, _config) do
    count = positive_count(measurements)
    raw_outcome = to_string(Map.get(metadata || %{}, :outcome, "error"))

    outcome =
      if raw_outcome in @plugin_webhook_outcomes do
        raw_outcome
      else
        "error"
      end

    add_counter({:plugin_webhook_delivery, outcome}, count)
    :ok
  end

  def handle_telemetry([:wally_west, :plugin_webhook_dropped], measurements, _metadata, _config) do
    add_counter(:plugin_webhook_dropped, positive_count(measurements))
    :ok
  end

  def handle_telemetry(_event, _measurements, _metadata, _config), do: :ok

  def render do
    jobs = safe_jobs()
    counts = count_by_status(jobs)
    queued = Map.get(counts, "queued", 0)
    demand_buckets = safe_queued_demand_buckets(jobs)
    storage_driver = safe_storage_driver()
    slots = safe_slots()
    inflight = safe_inflight()
    version = sanitize_label(WallyWest.version())
    ui_mode = if(WallyWest.serve_ui?(), do: "standalone", else: "headless")
    oci_runtime = WallyWest.Sandbox.oci_runtime_name() || "none"
    plugins = safe_plugins()
    plugin_counts = count_plugins_by_state(plugins)
    open_breakers = count_open_plugin_breakers(plugins)

    lines =
      [
        "# HELP wally_up 1 se o motor responde.",
        "# TYPE wally_up gauge",
        "wally_up 1",
        "# HELP wally_build_info Metadados de build e modo de execucao.",
        "# TYPE wally_build_info gauge",
        ~s(wally_build_info{version="#{version}",ui_mode="#{ui_mode}",oci_runtime="#{oci_runtime}"} 1),
        "# HELP wally_storage_driver_info Driver de persistencia ativo do control plane.",
        "# TYPE wally_storage_driver_info gauge",
        ~s(wally_storage_driver_info{driver="#{storage_driver}"} 1),
        "# HELP wally_jobs Jobs persistidos por estado.",
        "# TYPE wally_jobs gauge"
      ] ++
        Enum.map(@job_statuses, fn status ->
          ~s(wally_jobs{status="#{status}"} #{Map.get(counts, status, 0)})
        end) ++
        [
          "# HELP wally_queue_depth Jobs queued ainda nao claimed.",
          "# TYPE wally_queue_depth gauge",
          "wally_queue_depth #{queued}",
          "# HELP wally_queue_jobs_queued Jobs na fila aguardando runner agrupados por runs_on.",
          "# TYPE wally_queue_jobs_queued gauge"
        ] ++
        Enum.map(Enum.sort_by(demand_buckets, &elem(&1, 0)), fn {runs_on_label, cnt} ->
          ~s(wally_queue_jobs_queued{runs_on="#{runs_on_label}"} #{cnt})
        end) ++
        [
          "# HELP wally_scheduler_slots Slots maximos do scheduler.",
          "# TYPE wally_scheduler_slots gauge",
          "wally_scheduler_slots #{slots}",
          "# HELP wally_scheduler_inflight Slots ocupados agora.",
          "# TYPE wally_scheduler_inflight gauge",
          "wally_scheduler_inflight #{inflight}",
          "# HELP wally_pipelines Pipelines persistidas.",
          "# TYPE wally_pipelines gauge",
          "wally_pipelines #{safe_pipeline_count()}",
          "# HELP wally_job_events_total Total acumulado de eventos de jobs via telemetry.",
          "# TYPE wally_job_events_total counter"
        ] ++
        Enum.map(@job_events, fn ev ->
          ~s(wally_job_events_total{event="#{ev}"} #{read_counter({:job_event, ev})})
        end) ++
        [
          "# HELP wally_job_duration_milliseconds_sum Soma acumulada da duracao de jobs finalizados em ms.",
          "# TYPE wally_job_duration_milliseconds_sum counter",
          "wally_job_duration_milliseconds_sum #{read_counter(:job_duration_ms_sum)}",
          "# HELP wally_job_duration_milliseconds_count Contagem acumulada de jobs finalizados com duracao.",
          "# TYPE wally_job_duration_milliseconds_count counter",
          "wally_job_duration_milliseconds_count #{read_counter(:job_duration_ms_count)}",
          "# HELP wally_store_operations_total Total acumulado de operacoes no DETS.",
          "# TYPE wally_store_operations_total counter"
        ] ++
        Enum.map(@store_ops, fn op ->
          ~s(wally_store_operations_total{op="#{op}"} #{read_counter({:store_op, op})})
        end) ++
        [
          "# HELP wally_notifications_sent_total Total acumulado de entregas outbound de notificacao.",
          "# TYPE wally_notifications_sent_total counter"
        ] ++
        Enum.map(@notification_results, fn res ->
          ~s(wally_notifications_sent_total{result="#{res}"} #{read_counter({:notification, res})})
        end) ++
        [
          "# HELP wally_cache_hits_total Restores de cache de step que reaproveitaram a chave.",
          "# TYPE wally_cache_hits_total counter",
          "wally_cache_hits_total #{read_counter({:cache, "hit"})}",
          "# HELP wally_cache_l1_hits_total Restores de cache de step atendidos pelo disco local L1.",
          "# TYPE wally_cache_l1_hits_total counter",
          "wally_cache_l1_hits_total #{read_counter({:cache, "l1_hit"})}",
          "# HELP wally_cache_s3_hits_total Restores de cache de step atendidos pelo bucket S3 L2.",
          "# TYPE wally_cache_s3_hits_total counter",
          "wally_cache_s3_hits_total #{read_counter({:cache, "s3_hit"})}",
          "# HELP wally_cache_misses_total Restores de cache de step sem entrada reaproveitavel.",
          "# TYPE wally_cache_misses_total counter",
          "wally_cache_misses_total #{read_counter({:cache, "miss"})}",
          "# HELP wally_cache_bytes_transferred_total Total acumulado de bytes transferidos na camada L2 S3 de cache.",
          "# TYPE wally_cache_bytes_transferred_total counter",
          "wally_cache_bytes_transferred_total #{read_counter({:cache, "bytes_transferred"})}",
          "# HELP wally_dets_size_bytes Tamanho atual em bytes do banco DETS principal da fila.",
          "# TYPE wally_dets_size_bytes gauge",
          "wally_dets_size_bytes #{WallyWest.TieredStorage.dets_size_bytes()}",
          "# HELP wally_total_runs_dispatched Contador monotonico de runs disparadas na instalacao.",
          "# TYPE wally_total_runs_dispatched gauge",
          "wally_total_runs_dispatched #{WallyWest.Queue.storage_metrics().total_runs_dispatched}",
          "# HELP wally_tiered_storage_enabled 1 se Tiered Storage esta ativo, 0 se inline.",
          "# TYPE wally_tiered_storage_enabled gauge",
          "wally_tiered_storage_enabled #{if WallyWest.TieredStorage.enabled?(), do: 1, else: 0}",
          "# HELP wally_tiered_storage_recommended 1 se o Scale Advisor recomenda ativar Tiered Storage.",
          "# TYPE wally_tiered_storage_recommended gauge",
          "wally_tiered_storage_recommended #{if WallyWest.TieredStorage.recommended?(), do: 1, else: 0}",
          "# HELP wally_plugins_total Plugins instalados por estado.",
          "# TYPE wally_plugins_total gauge"
        ] ++
        Enum.map(@plugin_states, fn st ->
          ~s(wally_plugins_total{state="#{st}"} #{Map.get(plugin_counts, st, 0)})
        end) ++
        [
          "# HELP wally_plugin_circuit_breaker_open Quantidade de plugins com circuit breaker aberto.",
          "# TYPE wally_plugin_circuit_breaker_open gauge",
          "wally_plugin_circuit_breaker_open #{open_breakers}",
          "# HELP wally_plugin_gateway_requests_total Total acumulado de requisicoes ao gateway de plugins por classe de status.",
          "# TYPE wally_plugin_gateway_requests_total counter"
        ] ++
        Enum.map(@plugin_gateway_status_classes, fn cls ->
          ~s(wally_plugin_gateway_requests_total{status_class="#{cls}"} #{read_counter({:plugin_gateway_req, cls})})
        end) ++
        [
          "# HELP wally_plugin_webhook_deliveries_total Total acumulado de entregas de webhook de plugins por resultado.",
          "# TYPE wally_plugin_webhook_deliveries_total counter"
        ] ++
        Enum.map(@plugin_webhook_outcomes, fn outcome ->
          ~s(wally_plugin_webhook_deliveries_total{outcome="#{outcome}"} #{read_counter({:plugin_webhook_delivery, outcome})})
        end) ++
        [
          "# HELP wally_plugin_webhook_dropped_total Total acumulado de webhooks de plugins descartados por fila cheia.",
          "# TYPE wally_plugin_webhook_dropped_total counter",
          "wally_plugin_webhook_dropped_total #{read_counter(:plugin_webhook_dropped)}"
        ]

    Enum.join(lines, "\n") <> "\n"
  end

  defp ensure_table do
    case :ets.whereis(@table) do
      :undefined ->
        try do
          :ets.new(@table, [
            :named_table,
            :public,
            :set,
            read_concurrency: true,
            write_concurrency: true
          ])
        rescue
          ArgumentError -> @table
        end

      tid ->
        tid
    end
  end

  defp seed_zero_counters do
    Enum.each(initial_counter_rows(), fn row ->
      :ets.insert_new(@table, row)
    end)
  end

  defp initial_counter_rows do
    Enum.map(@job_events, &{{:job_event, &1}, 0}) ++
      [
        {:job_duration_ms_sum, 0},
        {:job_duration_ms_count, 0}
      ] ++
      Enum.map(@store_ops, &{{:store_op, &1}, 0}) ++
      Enum.map(@notification_results, &{{:notification, &1}, 0}) ++
      Enum.map(@cache_counters, &{{:cache, &1}, 0}) ++
      Enum.map(@plugin_gateway_status_classes, &{{:plugin_gateway_req, &1}, 0}) ++
      Enum.map(@plugin_webhook_outcomes, &{{:plugin_webhook_delivery, &1}, 0}) ++
      [{:plugin_webhook_dropped, 0}]
  end

  defp positive_count(measurements) when is_map(measurements) do
    case Map.get(measurements, :count) do
      n when is_integer(n) and n > 0 -> n
      _ -> 1
    end
  end

  defp positive_count(_), do: 1

  defp add_counter(key, delta) when is_integer(delta) and delta >= 0 do
    if :ets.whereis(@table) != :undefined do
      _ = :ets.update_counter(@table, key, {2, delta}, {key, 0})
    end

    :ok
  rescue
    _ -> :ok
  end

  defp read_counter(key) do
    if :ets.whereis(@table) != :undefined do
      case :ets.lookup(@table, key) do
        [{^key, val}] when is_integer(val) -> val
        _ -> 0
      end
    else
      0
    end
  rescue
    _ -> 0
  end

  defp sanitize_label(value) do
    value
    |> to_string()
    |> String.replace(["\\", "\"", "\n", "\r"], "")
  end

  defp safe_storage_driver do
    drv =
      if Code.ensure_loaded?(WallyWest.Storage) and
           function_exported?(WallyWest.Storage, :driver, 0) do
        WallyWest.Storage.driver()
      else
        :dets
      end

    drv
    |> Atom.to_string()
    |> sanitize_label()
  rescue
    _ -> "dets"
  end

  defp safe_queued_demand_buckets(fallback_jobs) do
    raw =
      if Process.whereis(WallyWest.Queue) != nil and
           Code.ensure_loaded?(WallyWest.Queue) and
           function_exported?(WallyWest.Queue, :queued_demand_by_tags, 0) do
        apply(WallyWest.Queue, :queued_demand_by_tags, [])
      else
        demand_from_jobs(fallback_jobs)
      end

    normalized = normalize_demand_map(raw)
    Map.put_new(normalized, "any", 0)
  rescue
    _ -> %{"any" => 0}
  end

  defp demand_from_jobs(jobs) when is_list(jobs) do
    Enum.reduce(jobs, %{}, fn job, acc ->
      status = Map.get(job, :status) || Map.get(job, "status")
      superseded? = (Map.get(job, :superseded) || Map.get(job, "superseded")) == true

      if status == "queued" and not superseded? do
        runs_on = Map.get(job, :runs_on) || Map.get(job, "runs_on") || []
        label = format_runs_on_label(runs_on)
        Map.update(acc, label, 1, &(&1 + 1))
      else
        acc
      end
    end)
  end

  defp normalize_demand_map(raw) when is_map(raw) do
    Enum.reduce(raw, %{}, fn {k, v}, acc ->
      if is_integer(v) and v >= 0 do
        label = format_runs_on_label(k)

        if v > 0 or label == "any" do
          Map.update(acc, label, v, &(&1 + v))
        else
          acc
        end
      else
        acc
      end
    end)
  end

  defp normalize_demand_map(raw) when is_list(raw) do
    Enum.reduce(raw, %{}, fn
      %{} = item, acc ->
        runs_on = Map.get(item, :runs_on) || Map.get(item, "runs_on") || []

        cnt =
          Map.get(item, :count) || Map.get(item, "count") || Map.get(item, :queued) ||
            Map.get(item, "queued") || 0

        if is_integer(cnt) and cnt > 0 do
          label = format_runs_on_label(runs_on)
          Map.update(acc, label, cnt, &(&1 + cnt))
        else
          acc
        end

      _, acc ->
        acc
    end)
  end

  defp normalize_demand_map(_), do: %{}

  defp format_runs_on_label(nil), do: "any"
  defp format_runs_on_label([]), do: "any"
  defp format_runs_on_label(:any), do: "any"
  defp format_runs_on_label("any"), do: "any"
  defp format_runs_on_label(""), do: "any"

  defp format_runs_on_label(list) when is_list(list) do
    tags =
      list
      |> Enum.map(fn t -> t |> to_string() |> String.trim() |> sanitize_label() end)
      |> Enum.reject(&(&1 in ["", "any"]))
      |> Enum.uniq()
      |> Enum.sort()

    if tags == [], do: "any", else: Enum.join(tags, ",")
  end

  defp format_runs_on_label(raw) when is_binary(raw) do
    raw
    |> String.split(",")
    |> format_runs_on_label()
  end

  defp format_runs_on_label(other) do
    other |> to_string() |> format_runs_on_label()
  end

  defp count_by_status(jobs) do
    Enum.reduce(jobs, %{}, fn job, acc ->
      status = Map.get(job, :status) || "unknown"
      Map.update(acc, status, 1, &(&1 + 1))
    end)
  end

  defp safe_jobs do
    if Process.whereis(WallyWest.Queue), do: WallyWest.Queue.list_jobs(), else: []
  rescue
    _ -> []
  end

  defp safe_slots do
    if Process.whereis(WallyWest.Capacity), do: WallyWest.Capacity.slots(), else: 0
  rescue
    _ -> 0
  end

  defp safe_inflight do
    if Process.whereis(WallyWest.Capacity), do: WallyWest.Capacity.inflight(), else: 0
  rescue
    _ -> 0
  end

  defp safe_pipeline_count do
    if Process.whereis(WallyWest.Queue), do: length(WallyWest.Queue.list_pipelines()), else: 0
  rescue
    _ -> 0
  end

  defp safe_plugins do
    if Process.whereis(WallyWest.PluginHost), do: WallyWest.PluginHost.list(true), else: []
  rescue
    _ -> []
  end

  defp count_plugins_by_state(plugins) do
    Enum.reduce(plugins, %{}, fn p, acc ->
      st = Map.get(p, "state") || "invalid"
      Map.update(acc, st, 1, &(&1 + 1))
    end)
  end

  defp count_open_plugin_breakers(plugins) do
    Enum.count(plugins, fn p ->
      get_in(p, ["backend", "circuit"]) == "open"
    end)
  end
end
