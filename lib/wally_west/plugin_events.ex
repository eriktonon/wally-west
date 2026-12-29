defmodule WallyWest.PluginEvents do
  @moduledoc """
  GenServer assinante de `WallyWest.Events` que traduz eventos de run/pipeline e
  entrega webhooks assinados via HMAC-SHA256 (`X-Wally-Signature: t=...,v1=...`)
  com retries, `pipeline_scope`, pausa em `410` e anel de 50 entregas (ADR-119 §9).
  """

  use GenServer

  @max_queue_per_plugin 1_000
  @max_concurrent_per_plugin 4
  @max_concurrent_global 64
  @max_deliveries_ring 50
  @max_payload_bytes 16_384
  @webhook_timeout_ms 5_000
  @max_last_error_chars 200

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  def list_deliveries(plugin_id) when is_binary(plugin_id) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:list_deliveries, plugin_id})
    else
      []
    end
  end

  def reset do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, :reset)
    else
      :ok
    end
  end

  @impl true
  def init(:ok) do
    _ = WallyWest.Events.subscribe()

    {:ok,
     %{
       queues: %{},
       inflight_by_plugin: %{},
       inflight_global: 0,
       deliveries: %{},
       run_statuses: %{}
     }}
  end

  @impl true
  def handle_call({:list_deliveries, plugin_id}, _from, state) do
    list = Map.get(state.deliveries, plugin_id, [])
    {:reply, list, state}
  end

  def handle_call(:reset, _from, _state) do
    {:reply, :ok,
     %{
       queues: %{},
       inflight_by_plugin: %{},
       inflight_global: 0,
       deliveries: %{},
       run_statuses: %{}
     }}
  end

  @impl true
  def handle_info({:wally_event, event_type, payload}, state)
      when event_type in ["run_updated", "pipeline_updated"] and is_map(payload) do
    if WallyWest.PluginHost.disabled_by_env?() do
      {:noreply, state}
    else
      {mapped_events, state} = translate_event(event_type, payload, state)

      state =
        Enum.reduce(mapped_events, state, fn {ev_type, ev_data, pipeline_id}, acc ->
          enqueue_for_matching_plugins(acc, ev_type, ev_data, pipeline_id)
        end)

      {:noreply, dispatch_ready(state)}
    end
  end

  def handle_info({:wally_event, _ignored, _payload}, state) do
    # job_log e job_updated NUNCA são enviados por webhook (§9.2)
    {:noreply, state}
  end

  def handle_info({:delivery_done, plugin_id, record}, state) do
    outcome =
      case Map.get(record, "status") do
        "delivered" -> "ok"
        "paused_410" -> "paused"
        _ -> "error"
      end

    :telemetry.execute(
      [:wally_west, :plugin_webhook, :delivery],
      %{count: 1},
      %{plugin_id: plugin_id, outcome: outcome}
    )

    inflight_p = max(Map.get(state.inflight_by_plugin, plugin_id, 1) - 1, 0)
    inflight_g = max(state.inflight_global - 1, 0)

    ring =
      [record | Map.get(state.deliveries, plugin_id, [])]
      |> Enum.take(@max_deliveries_ring)

    state = %{
      state
      | inflight_by_plugin: Map.put(state.inflight_by_plugin, plugin_id, inflight_p),
        inflight_global: inflight_g,
        deliveries: Map.put(state.deliveries, plugin_id, ring)
    }

    {:noreply, dispatch_ready(state)}
  end

  def handle_info(_, state), do: {:noreply, state}

  # --- Tradução de Eventos (§9.2) ---

  defp translate_event("pipeline_updated", payload, state) do
    pid = to_str(Map.get(payload, :id) || Map.get(payload, "id"))
    pname = to_str(Map.get(payload, :name) || Map.get(payload, "name"))

    data = %{
      "pipeline_id" => pid,
      "pipeline_name" => pname
    }

    {[{"pipeline_updated", data, pid}], state}
  end

  defp translate_event("run_updated", payload, state) do
    run_id =
      to_str(
        Map.get(payload, :id) || Map.get(payload, "id") || Map.get(payload, :trigger_id) ||
          Map.get(payload, "trigger_id")
      )

    pipeline_id = to_str(Map.get(payload, :pipeline_id) || Map.get(payload, "pipeline_id"))
    status = normalize_run_status(Map.get(payload, :status) || Map.get(payload, "status"))
    prev_status = Map.get(state.run_statuses, run_id)

    cond do
      is_nil(run_id) or is_nil(pipeline_id) ->
        {[], state}

      status == prev_status and not is_nil(prev_status) ->
        {[], state}

      true ->
        next_statuses =
          if is_binary(status) do
            Map.put(state.run_statuses, run_id, status)
          else
            state.run_statuses
          end

        ev_type = map_status_to_event(status)

        if is_nil(ev_type) do
          {[], %{state | run_statuses: next_statuses}}
        else
          pipeline_name = lookup_pipeline_name(pipeline_id)
          revision = to_str(Map.get(payload, :revision) || Map.get(payload, "revision"))
          duration_ms = Map.get(payload, :duration_ms) || Map.get(payload, "duration_ms")

          data = %{
            "pipeline_id" => pipeline_id,
            "pipeline_name" => pipeline_name,
            "run_id" => run_id,
            "status" => status,
            "revision" => revision,
            "duration_ms" => duration_ms
          }

          {[{ev_type, data, pipeline_id}], %{state | run_statuses: next_statuses}}
        end
    end
  end

  defp normalize_run_status(nil), do: "queued"
  defp normalize_run_status(s) when is_atom(s), do: Atom.to_string(s)
  defp normalize_run_status(s) when is_binary(s), do: s
  defp normalize_run_status(_), do: nil

  defp map_status_to_event("queued"), do: "run_created"
  defp map_status_to_event("running"), do: "run_started"
  defp map_status_to_event("waiting_approval"), do: "approval_pending"
  defp map_status_to_event(s) when s in ["succeeded", "failed", "cancelled"], do: "run_finished"
  defp map_status_to_event(_), do: nil

  # --- Enfileiramento & Dispatch ---

  defp enqueue_for_matching_plugins(state, ev_type, ev_data, pipeline_id) do
    WallyWest.PluginHost.enabled_records()
    |> Enum.reduce(state, fn rec, acc ->
      if eligible_for_webhook?(rec, ev_type, pipeline_id) do
        id = rec["id"]
        delivery_id = WallyWest.Ids.new()

        job = %{
          delivery_id: delivery_id,
          plugin_id: id,
          event_type: ev_type,
          data: ev_data,
          occurred_at: DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
        }

        q = Map.get(acc.queues, id, :queue.new())
        q_len = :queue.len(q)

        q =
          if q_len >= @max_queue_per_plugin do
            {_, q2} = :queue.out(q)

            :telemetry.execute([:wally_west, :plugin_webhook_dropped], %{count: 1}, %{
              plugin_id: id
            })

            :queue.in(job, q2)
          else
            :queue.in(job, q)
          end

        %{acc | queues: Map.put(acc.queues, id, q)}
      else
        acc
      end
    end)
  end

  defp eligible_for_webhook?(rec, ev_type, pipeline_id) do
    manifest = rec["manifest"] || %{}
    events = manifest["events"] || []
    granted = rec["granted"] || []
    scope = rec["pipeline_scope"]
    b_info = WallyWest.PluginHost.breaker_state(rec["id"])

    is_map(manifest["backend"]) and
      is_binary(rec["webhook_secret"]) and
      rec["webhooks_paused"] != true and
      b_info.circuit != "open" and
      ev_type in events and
      "events:read" in granted and
      pipeline_in_scope?(scope, pipeline_id)
  end

  defp pipeline_in_scope?("all", _pid), do: true
  defp pipeline_in_scope?(list, pid) when is_list(list) and is_binary(pid), do: pid in list
  defp pipeline_in_scope?(_, _), do: false

  defp dispatch_ready(state) do
    if state.inflight_global >= @max_concurrent_global or
         is_nil(Process.whereis(WallyWest.PluginTaskSupervisor)) do
      state
    else
      Enum.reduce_while(Map.keys(state.queues), state, fn plugin_id, acc ->
        if acc.inflight_global >= @max_concurrent_global do
          {:halt, acc}
        else
          {:cont, dispatch_plugin_queue(acc, plugin_id)}
        end
      end)
    end
  end

  defp dispatch_plugin_queue(state, plugin_id) do
    inflight_p = Map.get(state.inflight_by_plugin, plugin_id, 0)
    q = Map.get(state.queues, plugin_id, :queue.new())

    if inflight_p < @max_concurrent_per_plugin and state.inflight_global < @max_concurrent_global and
         not :queue.is_empty(q) do
      {{:value, job}, q2} = :queue.out(q)
      parent = self()

      {:ok, _pid} =
        Task.Supervisor.start_child(WallyWest.PluginTaskSupervisor, fn ->
          record = execute_delivery_with_retries(job)
          send(parent, {:delivery_done, plugin_id, record})
        end)

      next_state = %{
        state
        | queues: Map.put(state.queues, plugin_id, q2),
          inflight_by_plugin: Map.put(state.inflight_by_plugin, plugin_id, inflight_p + 1),
          inflight_global: state.inflight_global + 1
      }

      dispatch_plugin_queue(next_state, plugin_id)
    else
      state
    end
  end

  # --- Entrega HMAC + Retries (§9.4–§9.8) ---

  defp execute_delivery_with_retries(job) do
    case WallyWest.PluginHost.get_record(job.plugin_id) do
      {:ok, rec} ->
        payload = %{
          "v" => 1,
          "id" => job.delivery_id,
          "type" => job.event_type,
          "occurred_at" => job.occurred_at,
          "plugin" => job.plugin_id,
          "data" => job.data
        }

        body = Jason.encode!(payload)

        if byte_size(body) > @max_payload_bytes do
          delivery_record(job, "dropped", 0, "payload excede 16 KiB")
        else
          do_attempt(job, rec, body, 1)
        end

      :error ->
        delivery_record(job, "dropped", 0, "plugin removido")
    end
  end

  defp do_attempt(job, rec, body, attempt) do
    backend = rec["manifest"]["backend"]
    url = backend["url"] <> (backend["events_path"] || "/wally/events")
    ts = System.system_time(:second)
    sig_header = build_signature_header(rec, ts, body)
    allow_priv? = WallyWest.PluginHttp.allow_private_env?() and is_map(rec["backend_ack"])

    headers = [
      {"content-type", "application/json"},
      {"x-wally-event", job.event_type},
      {"x-wally-delivery", job.delivery_id},
      {"x-wally-signature", sig_header},
      {"user-agent", "wally-west/#{WallyWest.version()}"}
    ]

    res =
      WallyWest.PluginHttp.request(:post, url, headers, body,
        timeout_ms: @webhook_timeout_ms,
        connect_timeout_ms: 2_000,
        max_response_bytes: 16_384,
        allow_private: allow_priv?
      )

    case res do
      {:ok, %{status: status}} when status >= 200 and status < 300 ->
        delivery_record(job, "delivered", attempt, nil)

      {:ok, %{status: 410}} ->
        WallyWest.PluginHost.pause_webhooks(job.plugin_id, "system")
        delivery_record(job, "paused_410", attempt, "HTTP 410 Gone (entregas pausadas)")

      {:ok, %{status: status}} when status in [408, 425, 429] or status >= 500 ->
        maybe_retry(job, rec, body, attempt, "HTTP #{status}")

      {:ok, %{status: status}} ->
        delivery_record(job, "discarded", attempt, "HTTP #{status}")

      {:error, reason} ->
        maybe_retry(job, rec, body, attempt, to_string(reason))
    end
  end

  defp maybe_retry(job, _rec, body, attempt, err_text) when attempt < 3 do
    delay_ms = retry_delay_ms(attempt)
    if delay_ms > 0, do: Process.sleep(delay_ms)

    case WallyWest.PluginHost.get_record(job.plugin_id) do
      {:ok, %{"state" => "enabled"} = fresh_rec} ->
        if WallyWest.PluginHost.breaker_state(job.plugin_id).circuit == "open" do
          delivery_record(job, "failed", attempt, truncate_error("circuit_open: #{err_text}"))
        else
          do_attempt(job, fresh_rec, body, attempt + 1)
        end

      _ ->
        delivery_record(job, "failed", attempt, truncate_error(err_text))
    end
  end

  defp maybe_retry(job, _rec, _body, attempt, err_text) do
    delivery_record(job, "failed", attempt, truncate_error(err_text))
  end

  defp build_signature_header(rec, ts, body) do
    base = "#{ts}.#{body}"
    v1 = WallyWest.Notifications.hmac_sha256_hex(rec["webhook_secret"], base)
    prev = rec["webhook_secret_prev"]
    prev_exp = rec["webhook_prev_expires_at"]

    if is_binary(prev) and is_integer(prev_exp) and prev_exp > ts do
      v1_prev = WallyWest.Notifications.hmac_sha256_hex(prev, base)
      "t=#{ts},v1=#{v1},v1=#{v1_prev}"
    else
      "t=#{ts},v1=#{v1}"
    end
  end

  defp retry_delay_ms(attempt) do
    if Application.get_env(:wally_west, :retry_backoff) == :zero do
      0
    else
      base = if attempt == 1, do: 5_000, else: 30_000
      jitter = :rand.uniform(round(base * 0.4)) - round(base * 0.2)
      max(base + jitter, 100)
    end
  end

  defp delivery_record(job, status, attempts, last_error) do
    %{
      "id" => job.delivery_id,
      "type" => job.event_type,
      "status" => status,
      "attempts" => attempts,
      "last_error" => truncate_error(last_error),
      "at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
    }
  end

  defp truncate_error(nil), do: nil

  defp truncate_error(str) when is_binary(str) do
    str
    |> String.replace(~r/[\r\n]+/, " ")
    |> String.slice(0, @max_last_error_chars)
  end

  defp lookup_pipeline_name(pipeline_id) do
    case WallyWest.get_pipeline(pipeline_id) do
      %{name: name} when is_binary(name) -> name
      %{"name" => name} when is_binary(name) -> name
      _ -> nil
    end
  end

  defp to_str(nil), do: nil
  defp to_str(v) when is_binary(v), do: v
  defp to_str(v), do: to_string(v)
end
