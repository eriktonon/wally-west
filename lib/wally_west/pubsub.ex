defmodule WallyWest.PubSub do
  @moduledoc """
  Barramento distribuído `LISTEN/NOTIFY` (`wally_events`) + ring buffer ETS `:public`
  de logs ao vivo (`:wally_live_logs_ets`) e invalidação cross-pod de caches em `< 20 ms`.

  - Respeita o limite de `8_000` bytes do `NOTIFY` do PostgreSQL com corte em `7_000` bytes
    e fallback automático para `wally_pubsub_overflow` (auto-expurgado após `60 s`).
  - Fatia deltas de logs ao vivo em quadros UTF-8 seguros `<= 4_096` bytes para replicação
    em tempo real entre pods sem executar `UPDATE wally_jobs SET log = ...`.
  - Degrada graciosamente sem derrubar o `Supervisor` caso o broker/PgBouncer rejeite `LISTEN`.
  """

  use GenServer
  require Logger

  @live_logs_table :wally_live_logs_ets
  @registry WallyWest.EventRegistry
  @stream_topic :stream
  @invalidation_topic :invalidations
  @pg_channel "wally_events"
  @notify_max_bytes 7_000
  @log_frame_max_bytes 4_096
  @overflow_ttl_ms 60_000
  @reconnect_retry_ms 3_000
  @node_id_pt_key {__MODULE__, :node_id}
  @truncation_marker "\n[log truncado]"

  # --- Public API ---

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Identificador único de boot deste pod/processo BEAM (armazenado em `:persistent_term`).
  """
  @spec node_id() :: String.t()
  def node_id do
    case :persistent_term.get(@node_id_pt_key, nil) do
      id when is_binary(id) and id != "" ->
        id

      _ ->
        generated = "pod_" <> WallyWest.Ids.new()
        :persistent_term.put(@node_id_pt_key, generated)
        generated
    end
  end

  @doc """
  Despacha evento SSE localmente em `WallyWest.EventRegistry` e, quando `:postgres`
  está ativo, propaga para todos os pods irmãos via `NOTIFY wally_events` (com overflow
  automático acima de `7_000` bytes).
  """
  @spec broadcast_event(String.t(), term()) :: :ok
  def broadcast_event(event_type, payload) when is_binary(event_type) do
    dispatch_local_registry(event_type, payload)

    if pg_pubsub_ready?() do
      publish_remote_event(event_type, payload)
    end

    :ok
  end

  @doc """
  Invalida caches `:ets` / `:persistent_term` nos pods irmãos para o domínio informado.
  """
  @spec broadcast_invalidation(atom() | String.t(), term()) :: :ok
  def broadcast_invalidation(domain, key \\ :all) do
    if pg_pubsub_ready?() do
      envelope = %{
        "origin" => node_id(),
        "kind" => "invalidation",
        "domain" => to_string(domain),
        "key" => encode_invalidation_key(key)
      }

      send_pg_notify_json(envelope)
    end

    :ok
  end

  @doc """
  Propaga sinais em tempo real do plano de dados de runners (`runner_job_available`,
  `runner_lease_cancel`) para pods irmãos via `NOTIFY wally_events`.
  """
  @spec broadcast_runner_signal(atom() | String.t(), map()) :: :ok
  def broadcast_runner_signal(signal, payload) when is_map(payload) do
    if pg_pubsub_ready?() do
      envelope = %{
        "origin" => node_id(),
        "kind" => "runner_signal",
        "signal" => to_string(signal),
        "payload" => to_json_safe(payload)
      }

      send_pg_notify_json(envelope)
    end

    :ok
  end

  @doc """
  Inscreve o processo chamador para notificações locais de invalidação (`{:wally_invalidation, domain, key}`).
  """
  @spec subscribe_invalidations() :: :ok | :disabled
  def subscribe_invalidations do
    if Process.whereis(@registry) do
      case Registry.register(@registry, @invalidation_topic, []) do
        {:ok, _} -> :ok
        {:error, {:already_registered, _}} -> :ok
        _ -> :ok
      end
    else
      :disabled
    end
  end

  @doc """
  Acrescenta um chunk ao ring buffer de logs ao vivo em `:wally_live_logs_ets` com
  truncamento UTF-8 seguro e replica frames `<= 4_096` bytes para pods irmãos.
  Retorna `{next_log, delta}`.
  """
  @spec append_live_log(String.t(), String.t() | nil, pos_integer()) :: {String.t(), String.t()}
  def append_live_log(job_id, chunk, max_bytes \\ WallyWest.Queue.max_log_bytes())

  def append_live_log(job_id, chunk, max_bytes)
      when is_binary(job_id) and is_integer(max_bytes) and max_bytes > 0 do
    ensure_live_logs_table()
    prev = get_live_log(job_id) || ""

    if chunk in [nil, ""] do
      {prev, ""}
    else
      clean_chunk = WallyWest.Queue.sanitize_utf8(to_string(chunk))
      next_log = WallyWest.Queue.truncate_log(prev <> clean_chunk, max_bytes)
      delta = compute_log_delta(prev, next_log)

      :ets.insert(@live_logs_table, {job_id, next_log, System.system_time(:millisecond)})

      if delta != "" and pg_pubsub_ready?() do
        replicate_live_log_frames(job_id, delta, max_bytes)
      end

      {next_log, delta}
    end
  end

  @doc false
  def put_live_log_chunk(job_id, chunk, max_bytes \\ WallyWest.Queue.max_log_bytes()) do
    append_live_log(job_id, chunk, max_bytes)
  end

  @doc """
  Lê o buffer atual de log ao vivo do `job_id` em `:wally_live_logs_ets` (ou `nil` se ausente).
  """
  @spec get_live_log(String.t() | nil) :: String.t() | nil
  def get_live_log(job_id) when is_binary(job_id) do
    if :ets.whereis(@live_logs_table) != :undefined do
      case :ets.lookup(@live_logs_table, job_id) do
        [{^job_id, log_bin, _ts}] when is_binary(log_bin) -> log_bin
        _ -> nil
      end
    else
      nil
    end
  rescue
    ArgumentError -> nil
  end

  def get_live_log(_), do: nil

  @doc """
  Remove o buffer de log ao vivo do `job_id` (ex.: após offload `.log.gz` na conclusão do job).
  """
  @spec clear_live_log(String.t() | nil) :: :ok
  def clear_live_log(job_id) when is_binary(job_id) do
    if :ets.whereis(@live_logs_table) != :undefined do
      :ets.delete(@live_logs_table, job_id)
    end

    if pg_pubsub_ready?() do
      send_pg_notify_json(%{
        "origin" => node_id(),
        "kind" => "live_log_clear",
        "job_id" => job_id
      })
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  def clear_live_log(_), do: :ok

  @doc false
  def delete_live_log(job_id), do: clear_live_log(job_id)

  @doc """
  Limpa todos os buffers de logs ao vivo em `:wally_live_logs_ets`.
  """
  @spec reset_live_logs() :: :ok
  def reset_live_logs do
    if :ets.whereis(@live_logs_table) != :undefined do
      :ets.delete_all_objects(@live_logs_table)
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  @doc """
   Fatia uma string UTF-8 em chunks de no máximo `max_chunk_bytes` sem quebrar codepoints multi-byte.
  """
  @spec slice_utf8_chunks(String.t(), pos_integer()) :: [String.t()]
  def slice_utf8_chunks(bin, max_chunk_bytes \\ @log_frame_max_bytes)
      when is_binary(bin) and is_integer(max_chunk_bytes) and max_chunk_bytes >= 4 do
    clean = WallyWest.Queue.sanitize_utf8(bin)
    do_slice_utf8(clean, max_chunk_bytes, [])
  end

  # --- GenServer Callbacks ---

  @impl true
  def init(_opts) do
    Process.flag(:trap_exit, true)
    _ = node_id()
    ensure_live_logs_table()

    state = %{
      notif_pid: nil,
      listen_ref: nil,
      retry_timer: nil,
      degraded_logged?: false
    }

    if WallyWest.Storage.postgres?() do
      {:ok, try_start_notifications(state)}
    else
      {:ok, state}
    end
  end

  @impl true
  def handle_info({:notification, _pid, _ref, @pg_channel, raw_payload}, state)
      when is_binary(raw_payload) do
    handle_remote_notification(raw_payload)
    {:noreply, state}
  end

  def handle_info({:EXIT, pid, reason}, %{notif_pid: pid} = state) when is_pid(pid) do
    state = maybe_log_degraded(state, reason)
    next_state = schedule_retry(%{state | notif_pid: nil, listen_ref: nil})
    {:noreply, next_state}
  end

  def handle_info({:EXIT, _other_pid, _reason}, state) do
    {:noreply, state}
  end

  def handle_info(:retry_notifications, state) do
    state = %{state | retry_timer: nil}

    if WallyWest.Storage.postgres?() and is_nil(state.notif_pid) do
      {:noreply, try_start_notifications(state)}
    else
      {:noreply, state}
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, %{notif_pid: pid}) when is_pid(pid) do
    if Process.alive?(pid) do
      Process.exit(pid, :shutdown)
    end

    :ok
  end

  def terminate(_reason, _state), do: :ok

  # --- Notifications Connection & Graceful Degradation ---

  defp try_start_notifications(state) do
    case WallyWest.Storage.notifications_config() do
      {:ok, notif_opts} ->
        case Postgrex.Notifications.start_link(notif_opts) do
          {:ok, pid} ->
            case safe_listen(pid, @pg_channel) do
              {:ok, ref} ->
                %{state | notif_pid: pid, listen_ref: ref, degraded_logged?: false}

              {:error, reason} ->
                _ = Process.exit(pid, :shutdown)

                state
                |> maybe_log_degraded(reason)
                |> schedule_retry()
            end

          {:error, reason} ->
            state
            |> maybe_log_degraded(reason)
            |> schedule_retry()
        end

      {:error, reason} ->
        maybe_log_degraded(state, reason)
    end
  end

  defp safe_listen(pid, channel) do
    case Postgrex.Notifications.listen(pid, channel, timeout: 3_000) do
      {:ok, ref} -> {:ok, ref}
      {:eventually, ref} -> {:ok, ref}
      other -> {:error, {:unexpected_listen_reply, other}}
    end
  rescue
    error -> {:error, error}
  catch
    :exit, reason -> {:error, reason}
  end

  defp schedule_retry(%{retry_timer: ref} = state) when is_reference(ref), do: state

  defp schedule_retry(state) do
    ref = Process.send_after(self(), :retry_notifications, @reconnect_retry_ms)
    %{state | retry_timer: ref}
  end

  defp maybe_log_degraded(%{degraded_logged?: true} = state, _reason), do: state

  defp maybe_log_degraded(state, reason) do
    Logger.warning(
      "WallyWest.PubSub LISTEN/NOTIFY degraded (will retry automatically): #{inspect(reason)}"
    )

    %{state | degraded_logged?: true}
  end

  # --- Remote Notification Dispatch ---

  @doc false
  def handle_remote_notification(raw_payload) when is_binary(raw_payload) do
    case Jason.decode(raw_payload) do
      {:ok, %{"origin" => origin} = msg} when origin != "" ->
        if origin != node_id() do
          route_remote_message(msg)
        end

      _ ->
        :ok
    end

    :ok
  rescue
    _ -> :ok
  end

  defp route_remote_message(%{"overflow_id" => overflow_id}) when is_binary(overflow_id) do
    hydrate_and_dispatch_overflow(overflow_id)
  end

  defp route_remote_message(%{
         "kind" => "live_log_chunk",
         "job_id" => job_id,
         "chunk" => chunk,
         "max_bytes" => max_bytes
       })
       when is_binary(job_id) and is_binary(chunk) and is_integer(max_bytes) and max_bytes > 0 do
    apply_remote_live_log_chunk(job_id, chunk, max_bytes)
  end

  defp route_remote_message(%{"kind" => "live_log_clear", "job_id" => job_id})
       when is_binary(job_id) do
    if :ets.whereis(@live_logs_table) != :undefined do
      :ets.delete(@live_logs_table, job_id)
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  defp route_remote_message(%{
         "kind" => "runner_signal",
         "signal" => signal,
         "payload" => payload
       })
       when is_binary(signal) and is_map(payload) do
    if Code.ensure_loaded?(WallyWest.RunnerStream) and
         function_exported?(WallyWest.RunnerStream, :handle_remote_signal, 2) do
      WallyWest.RunnerStream.handle_remote_signal(signal, payload)
    end

    :ok
  end

  defp route_remote_message(%{"kind" => "invalidation", "domain" => domain} = msg)
       when is_binary(domain) do
    key = Map.get(msg, "key", "all")
    apply_local_invalidation(domain, key)
    dispatch_invalidation_subscribers(domain, key)
  end

  defp route_remote_message(%{"type" => event_type, "payload" => payload})
       when is_binary(event_type) do
    dispatch_local_registry(event_type, payload)
  end

  defp route_remote_message(_), do: :ok

  defp hydrate_and_dispatch_overflow(overflow_id) do
    if pg_pubsub_ready?() do
      case WallyWest.Storage.Postgres.query(
             "SELECT event_type, payload_json FROM wally_pubsub_overflow WHERE id = $1 LIMIT 1",
             [overflow_id],
             timeout: 2_000
           ) do
        {:ok, %Postgrex.Result{rows: [[event_type, payload_json]]}} ->
          case Jason.decode(payload_json) do
            {:ok, decoded} -> dispatch_local_registry(event_type, decoded)
            _ -> :ok
          end

        _ ->
          :ok
      end
    end

    :ok
  end

  defp apply_remote_live_log_chunk(job_id, chunk, max_bytes) do
    ensure_live_logs_table()
    prev = get_live_log(job_id) || ""
    clean = WallyWest.Queue.sanitize_utf8(chunk)
    next_log = WallyWest.Queue.truncate_log(prev <> clean, max_bytes)
    :ets.insert(@live_logs_table, {job_id, next_log, System.system_time(:millisecond)})
    :ok
  rescue
    ArgumentError -> :ok
  end

  # --- Cross-Pod Cache Invalidation Handler ---

  @doc false
  def apply_local_invalidation(domain, _key \\ :all) do
    case to_string(domain) do
      "integrations" ->
        invoke_first_exported([
          {WallyWest.Integrations, :reload_cache_from_storage, []},
          {WallyWest.Integrations, :reload, []}
        ])

      "plugin_sts" ->
        invoke_first_exported([
          {WallyWest.PluginSts, :reload_from_storage, []},
          {WallyWest.PluginSts, :load_or_init!, []}
        ])

      "plugin_host" ->
        invoke_first_exported([
          {WallyWest.PluginHost, :reload_from_storage, []},
          {WallyWest.PluginHost, :reload, []}
        ])

      "tiered_storage" ->
        invoke_first_exported([
          {WallyWest.TieredStorage, :reload_from_storage, []},
          {WallyWest.Integrations, :reload_cache_from_storage, []},
          {WallyWest.Integrations, :reload, []}
        ])

      "system_ui" ->
        invoke_first_exported([
          {WallyWest.SystemUi, :reload_from_storage, []},
          {WallyWest.Integrations, :reload_cache_from_storage, []},
          {WallyWest.Integrations, :reload, []}
        ])

      "mcp" ->
        invoke_first_exported([
          {WallyWest.Mcp, :reload_from_storage, []},
          {WallyWest.Integrations, :reload_cache_from_storage, []},
          {WallyWest.Integrations, :reload, []}
        ])

      "runners" ->
        invoke_first_exported([
          {WallyWest.Runners, :reload_cache_from_storage, []},
          {WallyWest.Runners, :reload, []}
        ])

      "pipelines" ->
        invoke_first_exported([
          {WallyWest.Queue, :reload_cache_from_storage, []}
        ])

      "workload_oidc" ->
        invoke_first_exported([
          {WallyWest.WorkloadOidc, :reload_from_storage, []},
          {WallyWest.WorkloadOidc, :load_or_init!, []}
        ])

      "marketplace" ->
        invoke_first_exported([
          {WallyWest.Marketplace, :reload_from_storage, []}
        ])

      "workspaces" ->
        invoke_first_exported([
          {WallyWest.Workspaces, :reload_from_storage, []}
        ])

      "environments" ->
        invoke_first_exported([
          {WallyWest.Environments, :reload_from_storage, []}
        ])

      _ ->
        :ok
    end

    :ok
  end

  defp invoke_first_exported([]), do: :ok

  defp invoke_first_exported([{mod, fun, args} | rest]) do
    arity = length(args)

    if Code.ensure_loaded?(mod) and function_exported?(mod, fun, arity) do
      try do
        _ = apply(mod, fun, args)
        :ok
      rescue
        _ -> :ok
      catch
        :exit, _ -> :ok
      end
    else
      invoke_first_exported(rest)
    end
  end

  defp dispatch_invalidation_subscribers(domain, key) do
    if Process.whereis(@registry) do
      Registry.dispatch(@registry, @invalidation_topic, fn entries ->
        msg = {:wally_invalidation, domain, key}
        for {pid, _} <- entries, do: send(pid, msg)
      end)
    end

    :ok
  end

  # --- Outbound PG NOTIFY & Overflow Management ---

  defp publish_remote_event(event_type, payload) do
    safe_payload = to_json_safe(payload)

    envelope = %{
      "origin" => node_id(),
      "type" => event_type,
      "payload" => safe_payload
    }

    encoded = Jason.encode!(envelope)

    if byte_size(encoded) <= @notify_max_bytes do
      send_pg_notify_raw(encoded)
    else
      publish_overflow_event(event_type, safe_payload)
    end
  rescue
    _ -> :ok
  catch
    :exit, _ -> :ok
  end

  defp publish_overflow_event(event_type, safe_payload) do
    overflow_id = "ovf_" <> WallyWest.Ids.new()
    now_ms = System.system_time(:millisecond)
    cutoff_ms = now_ms - @overflow_ttl_ms
    payload_json = Jason.encode!(safe_payload)

    _ =
      WallyWest.Storage.Postgres.query(
        """
        INSERT INTO wally_pubsub_overflow (id, origin, event_type, payload_json, created_at_ms)
        VALUES ($1, $2, $3, $4, $5)
        """,
        [overflow_id, node_id(), event_type, payload_json, now_ms],
        timeout: 2_000
      )

    _ =
      WallyWest.Storage.Postgres.query(
        "DELETE FROM wally_pubsub_overflow WHERE created_at_ms < $1",
        [cutoff_ms],
        timeout: 2_000
      )

    pointer =
      Jason.encode!(%{
        "origin" => node_id(),
        "overflow_id" => overflow_id
      })

    send_pg_notify_raw(pointer)
  end

  defp replicate_live_log_frames(job_id, delta, max_bytes) do
    frames = slice_utf8_chunks(delta, @log_frame_max_bytes)

    Enum.each(frames, fn frame ->
      send_pg_notify_json(%{
        "origin" => node_id(),
        "kind" => "live_log_chunk",
        "job_id" => job_id,
        "chunk" => frame,
        "max_bytes" => max_bytes
      })
    end)
  end

  defp send_pg_notify_json(map) when is_map(map) do
    send_pg_notify_raw(Jason.encode!(map))
  rescue
    _ -> :ok
  end

  defp send_pg_notify_raw(encoded) when is_binary(encoded) do
    _ =
      WallyWest.Storage.Postgres.query(
        "SELECT pg_notify($1, $2)",
        [@pg_channel, encoded],
        timeout: 2_000
      )

    :ok
  rescue
    _ -> :ok
  catch
    :exit, _ -> :ok
  end

  defp dispatch_local_registry(event_type, payload) do
    if Process.whereis(@registry) do
      Registry.dispatch(@registry, @stream_topic, fn entries ->
        msg = {:wally_event, event_type, payload}
        for {pid, _} <- entries, do: send(pid, msg)
      end)
    end

    :ok
  end

  defp pg_pubsub_ready? do
    WallyWest.Storage.postgres?() and
      Process.whereis(WallyWest.Storage.Postgres.pool_name()) != nil
  end

  defp ensure_live_logs_table do
    case :ets.whereis(@live_logs_table) do
      :undefined ->
        try do
          :ets.new(@live_logs_table, [
            :named_table,
            :set,
            :public,
            read_concurrency: true,
            write_concurrency: true
          ])
        rescue
          ArgumentError -> @live_logs_table
        end

      tid ->
        tid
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
        prev_body = String.replace(prev, @truncation_marker, "")

        if prev_body != "" and String.starts_with?(curr, prev_body) do
          binary_part(curr, byte_size(prev_body), byte_size(curr) - byte_size(prev_body))
        else
          curr
        end
    end
  end

  defp do_slice_utf8("", _max_bytes, acc), do: Enum.reverse(acc)

  defp do_slice_utf8(bin, max_bytes, acc) when byte_size(bin) <= max_bytes do
    Enum.reverse([bin | acc])
  end

  defp do_slice_utf8(bin, max_bytes, acc) do
    cut = rewind_utf8_boundary(bin, max_bytes)
    cut = if cut <= 0, do: max_bytes, else: cut
    head = binary_part(bin, 0, cut)
    tail = binary_part(bin, cut, byte_size(bin) - cut)
    do_slice_utf8(tail, max_bytes, [head | acc])
  end

  defp rewind_utf8_boundary(_bin, 0), do: 0

  defp rewind_utf8_boundary(bin, pos) do
    byte = :binary.at(bin, pos)

    if Bitwise.band(byte, 0b1100_0000) == 0b1000_0000 do
      rewind_utf8_boundary(bin, pos - 1)
    else
      pos
    end
  end

  defp encode_invalidation_key(:all), do: "all"
  defp encode_invalidation_key(k) when is_binary(k), do: k
  defp encode_invalidation_key(k) when is_atom(k), do: Atom.to_string(k)
  defp encode_invalidation_key(k), do: inspect(k)

  defp to_json_safe(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  defp to_json_safe(%NaiveDateTime{} = ndt), do: NaiveDateTime.to_iso8601(ndt)
  defp to_json_safe(%MapSet{} = ms), do: ms |> MapSet.to_list() |> Enum.map(&to_json_safe/1)

  defp to_json_safe(map) when is_map(map) and not is_struct(map) do
    Map.new(map, fn {k, v} -> {to_string(k), to_json_safe(v)} end)
  end

  defp to_json_safe(struct) when is_struct(struct) do
    struct |> Map.from_struct() |> to_json_safe()
  end

  defp to_json_safe(list) when is_list(list), do: Enum.map(list, &to_json_safe/1)
  defp to_json_safe(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> to_json_safe()

  defp to_json_safe(val) when is_atom(val) and val not in [true, false, nil],
    do: Atom.to_string(val)

  defp to_json_safe(val), do: val
end
