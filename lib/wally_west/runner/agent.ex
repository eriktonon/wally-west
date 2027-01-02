defmodule WallyWest.Runner.Agent do
  @moduledoc """
  Worker Data Plane desacoplado (`G-12` + `v1.0` Direct S3 / L2 Cache / Ephemeral `--once`).
  Opera 100% via HTTP Pull autenticado por `Bearer wally_rnr_*` (zero Distributed Erlang):
    1. Envia heartbeats periódicos (`POST /api/v1/runners/heartbeat`), toca `runner.ready`
       e encerra processos locais imediatamente quando `cancel_leases` acusa cancelamento.
    2. Reivindica jobs compatíveis (`POST /api/v1/runners/claim`), transfere `upstream_artifacts`,
       artefatos de saída e cache L2 `.tar.gz` diretamente com o S3/MinIO via URLs pré-assinadas
       AWS SigV4 de 5 min (zero chaves S3 no runner, fallback automático para o Controller quando
       S3 está desligado), executa no `WallyWest.Sandbox` com `SecretFiles 0600` efêmeros e
       finaliza (`POST .../finish`).
    3. Suporta ciclo de vida efêmero queue-driven (`WALLY_RUNNER_ONCE=true` / `once: true`):
       executa exatamente `1` job (ou encerra após `idle_timeout_ms` sem jobs), faz deregister
       imediato e encerra limpo para autoscaling KEDA Kubernetes Jobs (`scale-to-zero`).
    4. Qualquer resposta `409 STALE_LEASE` mata imediatamente o grupo de processos local (`Proc.kill_by_job`).
  """

  use GenServer
  import Bitwise
  require Logger

  alias WallyWest.Runner.WsClient

  @chunk_bytes 65_536
  @ws_frame_max_chunk_bytes 32_768
  @ws_log_buffer_max_bytes 262_144
  @ws_coalesce_marker "\n[runner log backpressure coalesced]\n"
  @ws_reconnect_base_ms 150
  @ws_reconnect_max_ms 5_000
  @ws_claim_timeout_ms 5_000
  @ws_initial_http_grace_ms 60

  def child_spec(opts) do
    id = Keyword.get(opts, :id, __MODULE__)
    restart = if once_enabled?(opts), do: :temporary, else: :permanent

    %{
      id: id,
      start: {__MODULE__, :start_link, [opts]},
      restart: restart,
      shutdown: 10_000,
      type: :worker
    }
  end

  def start_link(opts \\ []) when is_list(opts) do
    if Keyword.has_key?(opts, :name) do
      case Keyword.get(opts, :name) do
        nil -> GenServer.start_link(__MODULE__, opts)
        name -> GenServer.start_link(__MODULE__, opts, name: name)
      end
    else
      GenServer.start_link(__MODULE__, opts, name: __MODULE__)
    end
  end

  def status(server \\ __MODULE__) do
    GenServer.call(server, :status)
  end

  @doc false
  def coalesce_log_buffer(existing, delta, max_bytes \\ @ws_log_buffer_max_bytes)
      when is_binary(existing) and is_binary(delta) and is_integer(max_bytes) and max_bytes > 64 do
    combined = existing <> delta

    if byte_size(combined) <= max_bytes do
      combined
    else
      marker_len = byte_size(@ws_coalesce_marker)
      budget = max(max_bytes - marker_len, 16)
      head_budget = div(budget, 2)
      tail_budget = budget - head_budget

      case :binary.split(existing, @ws_coalesce_marker) do
        [existing_head, existing_tail] ->
          head = utf8_prefix(existing_head, head_budget)
          tail = utf8_suffix(existing_tail <> delta, tail_budget)
          head <> @ws_coalesce_marker <> tail

        [_no_marker] ->
          head = utf8_prefix(combined, head_budget)
          tail = utf8_suffix(combined, tail_budget)
          head <> @ws_coalesce_marker <> tail
      end
    end
  end

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    _ = Application.ensure_all_started(:inets)
    _ = Application.ensure_all_started(:ssl)

    controller_url =
      (Keyword.get(opts, :controller_url) ||
         Application.get_env(:wally_west, :controller_url) ||
         System.get_env("WALLY_CONTROLLER_URL") ||
         "")
      |> to_string()
      |> String.trim()
      |> String.trim_trailing("/")

    runner_token =
      (Keyword.get(opts, :runner_token) ||
         Application.get_env(:wally_west, :runner_token) ||
         System.get_env("WALLY_RUNNER_TOKEN") ||
         "")
      |> to_string()
      |> String.trim()

    bootstrap_token =
      (Keyword.get(opts, :bootstrap_token) ||
         Application.get_env(:wally_west, :runner_bootstrap_token) ||
         System.get_env("WALLY_RUNNER_BOOTSTRAP_TOKEN") ||
         "")
      |> to_string()
      |> String.trim()

    hostname = Keyword.get(opts, :hostname) || WallyWest.Runners.local_hostname()

    runner_name =
      case Keyword.get(opts, :runner_name) ||
             Application.get_env(:wally_west, :runner_name) ||
             System.get_env("WALLY_RUNNER_NAME") do
        val when is_binary(val) ->
          trimmed = String.trim(val)
          if trimmed == "", do: hostname, else: trimmed

        _ ->
          hostname
      end

    tags =
      case Keyword.get(opts, :tags) do
        list when is_list(list) -> list
        _ -> WallyWest.Runners.parse_env_tags()
      end

    once = once_enabled?(opts)

    idle_timeout_ms =
      pos_int(
        Keyword.get(opts, :idle_timeout_ms) ||
          Application.get_env(:wally_west, :runner_idle_timeout_ms) ||
          parse_env_int("WALLY_RUNNER_IDLE_TIMEOUT_MS"),
        30_000
      )

    on_once_exit =
      Keyword.get(
        opts,
        :on_once_exit,
        Keyword.get(opts, :on_once_complete, :halt_if_runner_role)
      )

    ephemeral = if once, do: true, else: Keyword.get(opts, :ephemeral, true) != false
    deregister_on_exit = Keyword.get(opts, :deregister_on_exit, nil)

    default_slots =
      if Process.whereis(WallyWest.Capacity),
        do: WallyWest.Capacity.slots(),
        else: System.schedulers_online()

    slots =
      if once do
        1
      else
        case Keyword.get(opts, :slots, default_slots) do
          n when is_integer(n) and n >= 1 and n <= 64 -> n
          _ -> max(min(default_slots, 64), 1)
        end
      end

    poll_ms = pos_int(Keyword.get(opts, :poll_ms), 200)
    heartbeat_ms = pos_int(Keyword.get(opts, :heartbeat_ms), 5_000)
    raw_wait_ms = non_neg_int(Keyword.get(opts, :wait_ms), 1_000)
    wait_ms = if once, do: min(raw_wait_ms, idle_timeout_ms), else: raw_wait_ms

    ready_file =
      if Keyword.has_key?(opts, :ready_file) do
        Keyword.get(opts, :ready_file)
      else
        tmp_root = System.get_env("RELEASE_TMP") || "/tmp/wally-ertstmp"
        Path.join(tmp_root, "runner.ready")
      end

    idle_timer =
      if once and controller_url != "" and (runner_token != "" or bootstrap_token != "") do
        Process.send_after(self(), :once_idle_timeout, idle_timeout_ms)
      else
        nil
      end

    ws_enabled = ws_enabled?(opts)
    ws_online_flag = :atomics.new(1, signed: false)

    ws_max_chunk_bytes =
      opts
      |> Keyword.get(:ws_max_chunk_bytes)
      |> pos_int(@ws_frame_max_chunk_bytes)
      |> min(@ws_frame_max_chunk_bytes)

    state = %{
      controller_url: controller_url,
      runner_token: runner_token,
      bootstrap_token: bootstrap_token,
      runner_id: nil,
      runner_name: runner_name,
      tags: tags,
      ephemeral: ephemeral,
      enrolled: false,
      deregister_on_exit: deregister_on_exit,
      once: once,
      once_claimed: false,
      once_exiting: false,
      idle_timeout_ms: idle_timeout_ms,
      on_once_exit: on_once_exit,
      slots: slots,
      poll_ms: poll_ms,
      heartbeat_ms: heartbeat_ms,
      wait_ms: wait_ms,
      ready_file: ready_file,
      hostname: hostname,
      oci_runtime: Keyword.get(opts, :oci_runtime, WallyWest.Sandbox.oci_runtime_name()),
      version: Keyword.get(opts, :version) || WallyWest.version(),
      remote_state: "active",
      active: %{},
      claiming_ref: nil,
      claiming_pid: nil,
      http_claiming_slot: nil,
      enroll_timer: nil,
      heartbeat_timer: nil,
      poll_timer: nil,
      idle_timer: idle_timer,
      ws_enabled: ws_enabled,
      ws_online_flag: ws_online_flag,
      ws_ssl_verify: Keyword.get(opts, :ws_ssl_verify, true) != false,
      ws_pid: nil,
      ws_mon_ref: nil,
      ws_connected?: false,
      ws_claiming?: false,
      ws_claim_timer: nil,
      ws_reconnect_attempts: 0,
      ws_reconnect_timer: nil,
      ws_reconnect_base_ms:
        pos_int(Keyword.get(opts, :ws_reconnect_base_ms), @ws_reconnect_base_ms),
      ws_reconnect_max_ms: pos_int(Keyword.get(opts, :ws_reconnect_max_ms), @ws_reconnect_max_ms),
      ws_credits: 16,
      ws_max_credits: 16,
      ws_max_chunk_bytes: ws_max_chunk_bytes,
      ws_log_buffer_max_bytes:
        pos_int(Keyword.get(opts, :ws_log_buffer_max_bytes), @ws_log_buffer_max_bytes),
      ws_log_buffers: %{}
    }

    next_state =
      cond do
        controller_url != "" and runner_token != "" ->
          bootstrap_control_channels(state)

        controller_url != "" and bootstrap_token != "" ->
          send(self(), :enroll)
          state

        true ->
          Logger.warning("runner agent started without controller_url or runner_token")
          state
      end

    {:ok, next_state}
  end

  @impl true
  def terminate(_reason, state) do
    cancel_all_timers(state)
    stop_ws_client(state)

    if is_pid(state.claiming_pid) and Process.alive?(state.claiming_pid) do
      Process.exit(state.claiming_pid, :kill)
    end

    Enum.each(state.active, fn {_lease_id, entry} ->
      :atomics.put(entry.cancel_flag, 1, 1)
      WallyWest.Proc.kill_by_job(entry.job_id, 500)

      if is_pid(entry.worker_pid) and Process.alive?(entry.worker_pid) do
        Process.exit(entry.worker_pid, :kill)
      end
    end)

    should_deregister? =
      not state.once_exiting and
        (state.deregister_on_exit == true or
           (is_nil(state.deregister_on_exit) and
              (state.once == true or (state.enrolled == true and state.ephemeral == true))))

    if should_deregister? and state.controller_url != "" and state.runner_token != "" and
         map_size(state.active) == 0 do
      _ =
        post_json(
          state.controller_url <> "/api/v1/runners/deregister",
          state.runner_token,
          %{},
          2_000
        )
    end

    if is_binary(state.ready_file) and state.ready_file != "" do
      _ = File.rm(state.ready_file)
    end

    :ok
  end

  @impl true
  def handle_call(:status, _from, state) do
    reply = %{
      runner_id: state.runner_id,
      remote_state: state.remote_state,
      ws_enabled: state.ws_enabled,
      ws_connected: state.ws_connected?,
      ws_credits: state.ws_credits,
      active_leases: Map.keys(state.active)
    }

    {:reply, reply, state}
  end

  def handle_call({:flush_lease_logs, lease_id}, _from, state) do
    case Map.pop(state.ws_log_buffers, lease_id) do
      {nil, _} ->
        {:reply, "", state}

      {entry, remaining} ->
        {:reply, entry.buffer || "", %{state | ws_log_buffers: remaining}}
    end
  end

  @impl true
  def handle_info(:enroll, state) do
    state = %{state | enroll_timer: nil}

    cond do
      state.once_exiting or state.runner_token != "" ->
        {:noreply, state}

      state.controller_url == "" or state.bootstrap_token == "" ->
        {:noreply, state}

      true ->
        payload = %{
          "name" => state.runner_name,
          "tags" => state.tags,
          "slots" => state.slots,
          "ephemeral" => state.ephemeral,
          "hostname" => state.hostname,
          "oci_runtime" => state.oci_runtime,
          "version" => state.version
        }

        case post_json(
               state.controller_url <> "/api/v1/runners/enroll",
               state.bootstrap_token,
               payload,
               5_000
             ) do
          {:ok, 201, %{"token" => minted} = resp} when is_binary(minted) and minted != "" ->
            touch_ready_file(state.ready_file)

            next_idle_timer =
              if state.once and not state.once_claimed do
                if is_reference(state.idle_timer), do: Process.cancel_timer(state.idle_timer)
                Process.send_after(self(), :once_idle_timeout, state.idle_timeout_ms)
              else
                state.idle_timer
              end

            enrolled_state = %{
              state
              | runner_token: minted,
                runner_id: get_in(resp, ["data", "id"]),
                enrolled: true,
                idle_timer: next_idle_timer
            }

            {:noreply, bootstrap_control_channels(enrolled_state)}

          {:ok, status, err_body} when status in [401, 403] ->
            Logger.warning(
              "runner bootstrap enrollment rejected (status=#{status}): #{inspect(err_body)}"
            )

            delay = min(state.heartbeat_ms, 5_000)
            timer = Process.send_after(self(), :enroll, delay)
            {:noreply, %{state | enroll_timer: timer}}

          _other ->
            delay = min(state.poll_ms * 2, 2_000)
            timer = Process.send_after(self(), :enroll, delay)
            {:noreply, %{state | enroll_timer: timer}}
        end
    end
  end

  def handle_info(:ws_connect, state) do
    state = %{state | ws_reconnect_timer: nil}

    if state.once_exiting or not state.ws_enabled or state.ws_connected? or is_pid(state.ws_pid) or
         state.controller_url == "" or state.runner_token == "" do
      {:noreply, state}
    else
      {:noreply, start_ws_connection(state)}
    end
  end

  def handle_info({:ws_connected, ws_pid, welcome}, %{ws_pid: ws_pid} = state)
      when is_map(welcome) do
    :atomics.put(state.ws_online_flag, 1, 1)
    touch_ready_file(state.ready_file)

    credits = pos_int(Map.get(welcome, "log_credits"), 16)

    max_chunk =
      welcome
      |> Map.get("max_chunk_bytes")
      |> pos_int(@chunk_bytes)
      |> min(@ws_frame_max_chunk_bytes)

    next_runner_id = non_empty_str(Map.get(welcome, "runner_id")) || state.runner_id

    connected_state =
      %{
        state
        | runner_id: next_runner_id,
          ws_connected?: true,
          ws_claiming?: false,
          ws_reconnect_attempts: 0,
          ws_credits: credits,
          ws_max_credits: credits,
          ws_max_chunk_bytes: max_chunk
      }
      |> cancel_ws_claim_timer()

    send_ws_heartbeat(connected_state)

    final_state =
      connected_state
      |> reschedule_heartbeat_timer()
      |> drain_ws_log_buffers()
      |> maybe_ws_claim()

    {:noreply, final_state}
  end

  def handle_info({:ws_frame, ws_pid, frame}, %{ws_pid: ws_pid} = state) when is_map(frame) do
    {:noreply, handle_ws_inbound_frame(frame, state)}
  end

  def handle_info({:ws_disconnected, ws_pid, reason}, %{ws_pid: ws_pid} = state) do
    {:noreply, handle_ws_lost(state, reason)}
  end

  def handle_info(:ws_claim_timeout, state) do
    next_state = %{state | ws_claim_timer: nil, ws_claiming?: false}

    if next_state.ws_connected? do
      {:noreply, maybe_ws_claim(next_state)}
    else
      {:noreply, schedule_poll(next_state, 0)}
    end
  end

  def handle_info({:worker_log_delta, lease_id, lease_epoch, delta}, state)
      when is_binary(lease_id) and is_binary(delta) do
    cond do
      delta == "" or not Map.has_key?(state.active, lease_id) ->
        {:noreply, state}

      state.ws_connected? and is_pid(state.ws_pid) ->
        prev_entry =
          Map.get(state.ws_log_buffers, lease_id, %{
            lease_epoch: lease_epoch,
            seq: 0,
            buffer: ""
          })

        coalesced =
          coalesce_log_buffer(prev_entry.buffer, delta, state.ws_log_buffer_max_bytes)

        updated_entry = %{prev_entry | lease_epoch: lease_epoch, buffer: coalesced}
        next_buffers = Map.put(state.ws_log_buffers, lease_id, updated_entry)
        {:noreply, drain_ws_log_buffers(%{state | ws_log_buffers: next_buffers})}

      true ->
        ship_buffered_delta_http_async(state, lease_id, lease_epoch, delta)
        {:noreply, state}
    end
  end

  def handle_info(:heartbeat, state) do
    state = %{state | heartbeat_timer: nil}

    cond do
      state.once_exiting ->
        {:noreply, state}

      state.ws_connected? and is_pid(state.ws_pid) ->
        send_ws_heartbeat(state)
        timer = Process.send_after(self(), :heartbeat, state.heartbeat_ms)
        {:noreply, %{state | heartbeat_timer: timer}}

      true ->
        next_state =
          case send_heartbeat(state) do
            {:ok, %{"state" => remote_st, "cancel_leases" => cancel_leases}} ->
              touch_ready_file(state.ready_file)
              kill_cancelled_leases(state.active, cancel_leases)
              st = %{state | remote_state: remote_st || "active"}

              if not st.once_claimed and st.remote_state == "active" and
                   map_size(st.active) < st.slots and is_nil(st.claiming_ref) do
                schedule_poll(st, 0)
              else
                st
              end

            _ ->
              state
          end

        timer = Process.send_after(self(), :heartbeat, next_state.heartbeat_ms)
        {:noreply, %{next_state | heartbeat_timer: timer}}
    end
  end

  def handle_info(:poll, state) do
    state = %{state | poll_timer: nil}

    cond do
      state.once_exiting or state.once_claimed ->
        {:noreply, state}

      state.controller_url == "" or state.runner_token == "" ->
        {:noreply, state}

      state.ws_connected? and is_pid(state.ws_pid) ->
        {:noreply, maybe_ws_claim(state)}

      not is_nil(state.claiming_ref) ->
        {:noreply, state}

      state.remote_state != "active" ->
        {:noreply, schedule_poll(state, state.poll_ms)}

      map_size(state.active) >= state.slots ->
        {:noreply, state}

      true ->
        slot_index = next_free_slot(state.active, state.slots)
        free_slots = max(state.slots - map_size(state.active), 1)
        parent = self()

        cfg = %{
          controller_url: state.controller_url,
          runner_token: state.runner_token,
          wait_ms: state.wait_ms,
          free_slots: free_slots,
          slot_index: slot_index,
          hostname: state.hostname,
          oci_runtime: state.oci_runtime,
          version: state.version
        }

        {pid, ref} =
          spawn_monitor(fn ->
            res = request_claim(cfg)
            send(parent, {:claim_done, self(), slot_index, res})
          end)

        {:noreply,
         %{state | claiming_ref: ref, claiming_pid: pid, http_claiming_slot: slot_index}}
    end
  end

  def handle_info(
        {:claim_done, pid, slot_index, result},
        %{claiming_pid: pid, claiming_ref: ref} = state
      ) do
    if is_reference(ref), do: Process.demonitor(ref, [:flush])
    base_state = %{state | claiming_ref: nil, claiming_pid: nil, http_claiming_slot: nil}

    case result do
      {:ok, 200, bundle} when is_map(bundle) ->
        {:noreply, accept_claimed_bundle(base_state, bundle, slot_index)}

      {:ok, 204, _} ->
        cond do
          base_state.once_claimed or base_state.once_exiting ->
            {:noreply, base_state}

          base_state.ws_connected? ->
            {:noreply, maybe_ws_claim(base_state)}

          true ->
            {:noreply, schedule_poll(base_state, base_state.poll_ms)}
        end

      _ ->
        cond do
          base_state.once_claimed or base_state.once_exiting ->
            {:noreply, base_state}

          base_state.ws_connected? ->
            {:noreply, maybe_ws_claim(base_state)}

          true ->
            {:noreply, schedule_poll(base_state, base_state.poll_ms)}
        end
    end
  end

  def handle_info(:once_idle_timeout, state) do
    state = %{state | idle_timer: nil}

    cond do
      not state.once or state.once_claimed or state.once_exiting or map_size(state.active) > 0 ->
        {:noreply, state}

      true ->
        claiming_pid = state.claiming_pid

        receive do
          {:claim_done, ^claiming_pid, slot_index, {:ok, 200, bundle}} when is_map(bundle) ->
            if is_reference(state.claiming_ref),
              do: Process.demonitor(state.claiming_ref, [:flush])

            base_state = %{state | claiming_ref: nil, claiming_pid: nil, http_claiming_slot: nil}
            {:noreply, accept_claimed_bundle(base_state, bundle, slot_index)}
        after
          0 ->
            if is_reference(state.claiming_ref),
              do: Process.demonitor(state.claiming_ref, [:flush])

            if is_pid(claiming_pid) and Process.alive?(claiming_pid) do
              Process.exit(claiming_pid, :kill)
            end

            cleaned = %{state | claiming_ref: nil, claiming_pid: nil, http_claiming_slot: nil}
            finish_once_and_stop(cleaned, :idle_timeout)
        end
    end
  end

  def handle_info({:lease_done, lease_id}, state) do
    case Map.pop(state.active, lease_id) do
      {nil, _} ->
        {:noreply, state}

      {entry, remaining} ->
        Process.demonitor(entry.mon_ref, [:flush])

        next_state = %{
          state
          | active: remaining,
            ws_log_buffers: Map.delete(state.ws_log_buffers, lease_id)
        }

        cond do
          next_state.once and next_state.once_claimed and map_size(remaining) == 0 ->
            finish_once_and_stop(next_state, :completed)

          not next_state.once_claimed and next_state.remote_state == "active" and
              next_state.ws_connected? ->
            {:noreply, maybe_ws_claim(next_state)}

          not next_state.once_claimed and next_state.remote_state == "active" and
              is_nil(next_state.claiming_ref) ->
            {:noreply, schedule_poll(next_state, 0)}

          true ->
            {:noreply, next_state}
        end
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{ws_mon_ref: ref} = state) do
    {:noreply, handle_ws_lost(state, reason)}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{claiming_ref: ref} = state) do
    next_state = %{state | claiming_ref: nil, claiming_pid: nil, http_claiming_slot: nil}

    cond do
      next_state.once_claimed or next_state.once_exiting ->
        {:noreply, next_state}

      next_state.ws_connected? ->
        {:noreply, maybe_ws_claim(next_state)}

      true ->
        {:noreply, schedule_poll(next_state, next_state.poll_ms)}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, state) do
    case Enum.find(state.active, fn {_lid, entry} -> entry.mon_ref == ref end) do
      {lease_id, entry} ->
        WallyWest.Proc.kill_by_job(entry.job_id, 500)
        WallyWest.SecretFiles.cleanup_job(entry.job_id)

        if reason != :normal do
          _ =
            post_json(
              state.controller_url <>
                "/api/v1/runners/leases/" <> URI.encode_www_form(lease_id) <> "/finish",
              state.runner_token,
              %{
                "lease_epoch" => entry.lease_epoch,
                "status" => "failed",
                "exit_code" => nil,
                "error" => "JOB_CRASHED",
                "log" => inspect(reason)
              },
              5_000
            )
        end

        remaining = Map.delete(state.active, lease_id)

        next_state = %{
          state
          | active: remaining,
            ws_log_buffers: Map.delete(state.ws_log_buffers, lease_id)
        }

        cond do
          next_state.once and next_state.once_claimed and map_size(remaining) == 0 ->
            finish_once_and_stop(next_state, :completed)

          next_state.ws_connected? ->
            {:noreply, maybe_ws_claim(next_state)}

          true ->
            {:noreply, schedule_poll(next_state, 0)}
        end

      nil ->
        {:noreply, state}
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp accept_claimed_bundle(base_state, bundle, slot_index) do
    state_after_claim =
      if base_state.once do
        if is_reference(base_state.idle_timer), do: Process.cancel_timer(base_state.idle_timer)
        if is_reference(base_state.poll_timer), do: Process.cancel_timer(base_state.poll_timer)
        %{base_state | once_claimed: true, idle_timer: nil, poll_timer: nil}
      else
        base_state
      end

    next_state = start_bundle_worker(state_after_claim, bundle, slot_index)

    cond do
      next_state.once_claimed or map_size(next_state.active) >= next_state.slots or
          next_state.remote_state != "active" ->
        next_state

      next_state.ws_connected? ->
        maybe_ws_claim(next_state)

      true ->
        schedule_poll(next_state, 0)
    end
  end

  defp finish_once_and_stop(state, reason) do
    cancel_all_timers(state)
    stop_ws_client(state)

    if is_pid(state.claiming_pid) and Process.alive?(state.claiming_pid) do
      Process.exit(state.claiming_pid, :kill)
    end

    if state.controller_url != "" and state.runner_token != "" do
      _ =
        post_json(
          state.controller_url <> "/api/v1/runners/deregister",
          state.runner_token,
          %{},
          2_000
        )
    end

    if is_binary(state.ready_file) and state.ready_file != "" do
      _ = File.rm(state.ready_file)
    end

    exited_state = %{
      state
      | once_exiting: true,
        claiming_ref: nil,
        claiming_pid: nil,
        http_claiming_slot: nil,
        ws_pid: nil,
        ws_mon_ref: nil,
        ws_connected?: false,
        ws_claiming?: false,
        ws_claim_timer: nil,
        ws_reconnect_timer: nil,
        enroll_timer: nil,
        heartbeat_timer: nil,
        poll_timer: nil,
        idle_timer: nil
    }

    notify_once_exit(exited_state.on_once_exit, reason)
    {:stop, :normal, exited_state}
  end

  defp cancel_all_timers(state) do
    if is_reference(state.enroll_timer), do: Process.cancel_timer(state.enroll_timer)
    if is_reference(state.heartbeat_timer), do: Process.cancel_timer(state.heartbeat_timer)
    if is_reference(state.poll_timer), do: Process.cancel_timer(state.poll_timer)
    if is_reference(Map.get(state, :idle_timer)), do: Process.cancel_timer(state.idle_timer)

    if is_reference(Map.get(state, :ws_claim_timer)),
      do: Process.cancel_timer(state.ws_claim_timer)

    if is_reference(Map.get(state, :ws_reconnect_timer)),
      do: Process.cancel_timer(state.ws_reconnect_timer)

    :ok
  end

  defp notify_once_exit(pid, reason) when is_pid(pid) do
    send(pid, {:runner_once_finished, reason})
    :ok
  end

  defp notify_once_exit(fun, reason) when is_function(fun, 1) do
    _ = fun.(reason)
    :ok
  rescue
    _ -> :ok
  end

  defp notify_once_exit(fun, _reason) when is_function(fun, 0) do
    _ = fun.()
    :ok
  rescue
    _ -> :ok
  end

  defp notify_once_exit(:halt_if_runner_role, _reason) do
    if WallyWest.role() == "runner" and Process.whereis(ExUnit.Server) == nil do
      System.stop(0)
    end

    :ok
  end

  defp notify_once_exit(_, _reason), do: :ok

  # --- Worker Spawn & Bundle Execution ---

  defp start_bundle_worker(state, bundle, slot_index) do
    lease_id = to_string(bundle["lease_id"] || "")
    lease_epoch = bundle["lease_epoch"] || 1
    job_id = to_string(bundle["job_id"] || "")
    cancel_flag = :atomics.new(2, signed: false)
    parent = self()

    worker_cfg = %{
      controller_url: state.controller_url,
      runner_token: state.runner_token,
      agent_pid: parent,
      ws_online_flag: state.ws_online_flag
    }

    {worker_pid, mon_ref} =
      spawn_monitor(fn ->
        try do
          run_claimed_bundle(worker_cfg, bundle, cancel_flag)
        after
          send(parent, {:lease_done, lease_id})
        end
      end)

    entry = %{
      lease_id: lease_id,
      lease_epoch: lease_epoch,
      job_id: job_id,
      slot_index: slot_index,
      worker_pid: worker_pid,
      mon_ref: mon_ref,
      cancel_flag: cancel_flag
    }

    %{state | active: Map.put(state.active, lease_id, entry)}
  end

  defp run_claimed_bundle(cfg, bundle, cancel_flag) do
    lease_id = to_string(bundle["lease_id"])
    lease_epoch = bundle["lease_epoch"]
    job_id = to_string(bundle["job_id"])
    pipeline_id = to_string(bundle["pipeline_id"] || "")
    trigger_id = to_string(bundle["trigger_id"] || "")
    ephemeral_art_root = fresh_runner_artifact_dir(job_id)
    Process.put({:rnr_shipped_log, lease_id}, "")
    Process.put({:rnr_stale_lease, lease_id}, false)
    Process.put({:rnr_cancel_flag, lease_id}, cancel_flag)

    try do
      File.mkdir_p!(ephemeral_art_root)

      with :ok <-
             download_upstream_artifacts(
               cfg,
               lease_id,
               lease_epoch,
               job_id,
               bundle["upstream_artifacts"] || [],
               ephemeral_art_root,
               cancel_flag
             ),
           {:ok, step} <- deserialize_bundle_step(bundle["step"]) do
        scm_env = build_scm_env(bundle["scm_credentials"])
        scoped_secrets = bundle["scoped_secrets"] || []

        raw_trigger_env =
          cond do
            is_map(bundle["trigger_env"]) -> bundle["trigger_env"]
            is_map(bundle["env"]) -> bundle["env"]
            true -> %{}
          end

        raw_pipeline_env =
          if is_map(bundle["pipeline_env"]), do: bundle["pipeline_env"], else: nil

        upstream_outputs =
          if is_map(bundle["upstream_outputs"]), do: bundle["upstream_outputs"], else: %{}

        oidc_env = sanitize_oidc_env(bundle["oidc_env"])
        trigger_env = Map.merge(raw_trigger_env, oidc_env)
        egress_allowlist = bundle["egress_allowlist"]

        log_sink = fn snapshot ->
          ship_log_delta(cfg, lease_id, lease_epoch, job_id, snapshot, cancel_flag)
        end

        cache_presigner =
          build_cache_presigner(cfg, lease_id, lease_epoch, job_id, cancel_flag)

        sandbox_opts =
          [
            job_id: job_id,
            run_id: trigger_id,
            pipeline_id: pipeline_id,
            share_checkout: false,
            use_store: false,
            env: scm_env,
            secret_records: scoped_secrets,
            trigger_env: trigger_env,
            upstream_outputs: upstream_outputs,
            egress_allowlist: egress_allowlist,
            artifact_root: ephemeral_art_root,
            skip_persist_archived: true,
            cache_branch: bundle["branch"],
            cache_event: bundle["event"],
            cache_presigner: cache_presigner,
            log_sink: log_sink,
            cancel_check: fn -> :atomics.get(cancel_flag, 1) == 1 end
          ]
          |> maybe_put_pipeline_env_opt(raw_pipeline_env)
          |> maybe_put_oidc_env_opt(oidc_env)

        outcome = WallyWest.Sandbox.run(step, sandbox_opts)

        if not stale_lease?(lease_id) do
          if outcome.status != "cancelled" and :atomics.get(cancel_flag, 1) == 0 do
            upload_step_artifacts(
              cfg,
              lease_id,
              lease_epoch,
              job_id,
              step.key,
              ephemeral_art_root,
              cancel_flag
            )
          end

          if not stale_lease?(lease_id) do
            flushed_ws_buf = flush_pending_ws_logs(cfg.agent_pid, lease_id)
            unsent_delta = compute_unsent_delta(lease_id, Map.get(outcome, :log) || "")
            trailing = combine_log_parts(flushed_ws_buf, unsent_delta)

            full_log = Map.get(outcome, :log)

            finish_payload =
              %{
                "lease_epoch" => lease_epoch,
                "status" => outcome.status,
                "exit_code" => Map.get(outcome, :exit_code),
                "error" => Map.get(outcome, :error),
                "source_status" => Map.get(outcome, :source_status),
                "tests" => Map.get(outcome, :tests),
                "outputs" => Map.get(outcome, :outputs) || %{},
                "log" => if(trailing == "", do: nil, else: trailing),
                "full_log" => if(is_binary(full_log) and full_log != "", do: full_log, else: nil)
              }
              |> maybe_put_dynamic_child_json(outcome)

            case post_json(
                   lease_url(cfg.controller_url, lease_id, "/finish"),
                   cfg.runner_token,
                   finish_payload,
                   10_000
                 ) do
              {:ok, 409, _} ->
                mark_stale_and_kill!(lease_id, job_id, cancel_flag)

              _ ->
                :ok
            end
          end
        end
      else
        {:error, :stale_lease} ->
          mark_stale_and_kill!(lease_id, job_id, cancel_flag)

        {:error, reason_code} ->
          if not stale_lease?(lease_id) do
            _ =
              post_json(
                lease_url(cfg.controller_url, lease_id, "/finish"),
                cfg.runner_token,
                %{
                  "lease_epoch" => lease_epoch,
                  "status" => "failed",
                  "exit_code" => nil,
                  "error" => to_string(reason_code),
                  "log" => to_string(reason_code)
                },
                10_000
              )
          end
      end
    after
      Process.delete({:rnr_shipped_log, lease_id})
      Process.delete({:rnr_stale_lease, lease_id})
      Process.delete({:rnr_cancel_flag, lease_id})
      WallyWest.Proc.kill_by_job(job_id, 500)
      WallyWest.SecretFiles.cleanup_job(job_id)
      _ = File.rm_rf(ephemeral_art_root)
    end
  end

  defp build_cache_presigner(cfg, lease_id, lease_epoch, job_id, cancel_flag) do
    fn
      {:restore, scope_ids, hash, dest_tar_path} ->
        if stale_lease?(lease_id) do
          :miss
        else
          case post_json(
                 lease_url(cfg.controller_url, lease_id, "/cache/presign"),
                 cfg.runner_token,
                 %{
                   "lease_epoch" => lease_epoch,
                   "op" => "restore",
                   "scopes" => scope_ids,
                   "hash" => hash
                 },
                 10_000
               ) do
            {:ok, 409, _} ->
              mark_stale_and_kill!(lease_id, job_id, cancel_flag)
              :miss

            {:ok, 200,
             %{
               "hit" => true,
               "download_url" => dl_url,
               "scope_id" => matched_sid,
               "sha256" => expected_sha
             }}
            when is_binary(dl_url) and dl_url != "" and is_binary(matched_sid) and
                   is_binary(expected_sha) and expected_sha != "" ->
              case download_presigned_s3_to_file(dl_url, dest_tar_path, expected_sha) do
                :ok -> {:ok, matched_sid}
                _ -> :miss
              end

            _ ->
              :miss
          end
        end

      {:save, scope_id, hash, tar_path, size_bytes, sha256} ->
        if stale_lease?(lease_id) do
          :skip
        else
          case post_json(
                 lease_url(cfg.controller_url, lease_id, "/cache/presign"),
                 cfg.runner_token,
                 %{
                   "lease_epoch" => lease_epoch,
                   "op" => "save",
                   "scope_id" => scope_id,
                   "hash" => hash,
                   "size_bytes" => size_bytes,
                   "sha256" => sha256
                 },
                 10_000
               ) do
            {:ok, 409, _} ->
              mark_stale_and_kill!(lease_id, job_id, cancel_flag)
              :skip

            {:ok, 200, %{"direct_s3" => true, "upload_url" => up_url}}
            when is_binary(up_url) and up_url != "" ->
              case stream_put_presigned_s3_file(up_url, tar_path, size_bytes) do
                :ok ->
                  case post_json(
                         lease_url(cfg.controller_url, lease_id, "/cache/commit"),
                         cfg.runner_token,
                         %{
                           "lease_epoch" => lease_epoch,
                           "scope_id" => scope_id,
                           "hash" => hash,
                           "size_bytes" => size_bytes,
                           "sha256" => sha256
                         },
                         10_000
                       ) do
                    {:ok, 200, _} ->
                      :ok

                    {:ok, 409, _} ->
                      mark_stale_and_kill!(lease_id, job_id, cancel_flag)
                      :skip

                    _ ->
                      :skip
                  end

                _ ->
                  :skip
              end

            _ ->
              :skip
          end
        end

      _ ->
        :skip
    end
  end

  defp deserialize_bundle_step(raw_step) when is_map(raw_step) do
    stringified =
      raw_step
      |> Map.new(fn {k, v} -> {to_string(k), v} end)
      |> Map.put("needs", [])

    {sanitized, plugin_env} = extract_bundle_plugin_env(stringified)

    case WallyWest.Contract.parse_pipeline(%{
           "name" => "runner-bundle",
           "steps" => [sanitized]
         }) do
      {:ok, %{steps: [parsed]}} ->
        merged_env = Map.merge(Map.get(parsed, :env, %{}), plugin_env)
        final = if map_size(merged_env) > 0, do: Map.put(parsed, :env, merged_env), else: parsed
        {:ok, final}

      {:error, reason} ->
        {:error, WallyWest.Contract.error_code(reason)}
    end
  end

  defp deserialize_bundle_step(_), do: {:error, "INVALID_STEP"}

  defp extract_bundle_plugin_env(%{"env" => raw_env} = step)
       when is_map(raw_env) and not is_struct(raw_env) do
    {plugin_pairs, remaining_pairs} =
      raw_env
      |> Enum.map(fn {k, v} -> {to_string(k), v} end)
      |> Enum.split_with(fn {k, v} ->
        (WallyWest.Contract.plugin_input_env_key?(k) or
           WallyWest.Contract.runtime_injected_env_key?(k)) and
          valid_bundle_plugin_env_val?(v)
      end)

    next_step =
      if remaining_pairs == [] do
        Map.delete(step, "env")
      else
        Map.put(step, "env", Map.new(remaining_pairs))
      end

    {next_step, Map.new(plugin_pairs)}
  end

  defp extract_bundle_plugin_env(step), do: {step, %{}}

  defp valid_bundle_plugin_env_val?(v) when is_binary(v) do
    byte_size(v) <= 4096 and String.valid?(v) and not String.contains?(v, <<0>>)
  end

  defp valid_bundle_plugin_env_val?(_), do: false

  defp build_scm_env(%{"provider" => provider, "base_url" => base_url, "token" => token})
       when is_binary(provider) and is_binary(base_url) and is_binary(token) do
    case provider do
      "gitlab" ->
        %{"WALLY_GITLAB_URL" => base_url, "WALLY_GITLAB_TOKEN" => token}

      "github" ->
        %{"WALLY_GITHUB_URL" => base_url, "WALLY_GITHUB_TOKEN" => token}

      "azuredevops" ->
        %{"WALLY_AZUREDEVOPS_URL" => base_url, "WALLY_AZUREDEVOPS_TOKEN" => token}

      "bitbucket" ->
        %{"WALLY_BITBUCKET_URL" => base_url, "WALLY_BITBUCKET_TOKEN" => token}

      _ ->
        %{}
    end
  end

  defp build_scm_env(_), do: %{}

  defp download_upstream_artifacts(
         _cfg,
         _lease_id,
         _lease_epoch,
         _job_id,
         [],
         _art_root,
         _cancel_flag
       ),
       do: :ok

  defp download_upstream_artifacts(
         cfg,
         lease_id,
         lease_epoch,
         job_id,
         items,
         art_root,
         cancel_flag
       )
       when is_list(items) do
    Enum.reduce_while(items, :ok, fn item, :ok ->
      sk = item["step_key"]
      fname = item["name"]
      expected_sha = item["sha256"]

      if WallyWest.Artifacts.safe_segment?(sk) and WallyWest.Artifacts.valid_artifact_name?(fname) do
        sk_dir = Path.join(art_root, sk)
        File.mkdir_p!(sk_dir)
        dest = Path.join(sk_dir, fname)

        case download_one_upstream_artifact(
               cfg,
               lease_id,
               lease_epoch,
               sk,
               fname,
               dest,
               expected_sha
             ) do
          :ok ->
            {:cont, :ok}

          {:error, :stale_lease} ->
            mark_stale_and_kill!(lease_id, job_id, cancel_flag)
            {:halt, {:error, :stale_lease}}

          {:error, reason} ->
            {:halt, {:error, reason}}
        end
      else
        {:halt, {:error, "INVALID_UPSTREAM_ARTIFACT"}}
      end
    end)
  end

  defp download_one_upstream_artifact(cfg, lease_id, lease_epoch, sk, fname, dest, expected_sha) do
    presign_url = lease_url(cfg.controller_url, lease_id, "/upstream-artifacts/presign")

    fallback_url =
      lease_url(
        cfg.controller_url,
        lease_id,
        "/upstream-artifacts/" <>
          URI.encode_www_form(sk) <> "/" <> URI.encode_www_form(fname)
      )

    case post_json(
           presign_url,
           cfg.runner_token,
           %{
             "lease_epoch" => lease_epoch,
             "step_key" => sk,
             "name" => fname
           },
           10_000
         ) do
      {:ok, 409, _} ->
        {:error, :stale_lease}

      {:ok, 200, %{"direct_s3" => true, "download_url" => s3_url} = resp}
      when is_binary(s3_url) and s3_url != "" ->
        effective_sha = non_empty_str(resp["sha256"]) || expected_sha
        download_presigned_s3_to_file(s3_url, dest, effective_sha)

      {:ok, 200, %{"direct_s3" => false}} ->
        download_binary_to_file(fallback_url, cfg.runner_token, lease_epoch, dest, expected_sha)

      {:ok, 404, _} ->
        download_binary_to_file(fallback_url, cfg.runner_token, lease_epoch, dest, expected_sha)

      _ ->
        {:error, "UPSTREAM_ARTIFACT_UNAVAILABLE"}
    end
  end

  defp download_presigned_s3_to_file(s3_url, dest, expected_sha) do
    case :httpc.request(
           :get,
           {String.to_charlist(s3_url), []},
           [timeout: 60_000, connect_timeout: 5_000, autoredirect: false],
           sync: false,
           stream: :self,
           body_format: :binary
         ) do
      {:ok, req_id} ->
        receive_streamed_download(req_id, dest, expected_sha)

      _ ->
        {:error, "UPSTREAM_ARTIFACT_UNAVAILABLE"}
    end
  end

  defp download_binary_to_file(url, token, lease_epoch, dest, expected_sha) do
    headers = [
      {~c"authorization", String.to_charlist("Bearer " <> token)},
      {~c"x-wally-lease-epoch", Integer.to_charlist(lease_epoch)}
    ]

    case :httpc.request(
           :get,
           {String.to_charlist(url), headers},
           [timeout: 60_000, connect_timeout: 5_000, autoredirect: false],
           sync: false,
           stream: :self,
           body_format: :binary
         ) do
      {:ok, req_id} ->
        receive_streamed_download(req_id, dest, expected_sha)

      _ ->
        {:error, "UPSTREAM_ARTIFACT_UNAVAILABLE"}
    end
  end

  defp receive_streamed_download(req_id, dest, expected_sha) do
    receive do
      {:http, {^req_id, :stream_start, _headers}} ->
        case :file.open(dest, [:write, :raw, :binary]) do
          {:ok, io} ->
            hash_ctx = :crypto.hash_init(:sha256)

            try do
              consume_download_chunks(req_id, io, hash_ctx, dest, expected_sha)
            after
              _ = :file.close(io)
            end

          {:error, _} ->
            _ = :httpc.cancel_request(req_id)
            {:error, "UPSTREAM_ARTIFACT_UNAVAILABLE"}
        end

      {:http, {^req_id, {{_ver, 200, _}, _resp_headers, body}}} when is_binary(body) ->
        verify_and_write_complete_download(dest, body, expected_sha)

      {:http, {^req_id, {{_ver, 409, _}, _resp_headers, _body}}} ->
        {:error, :stale_lease}

      {:http, {^req_id, _other}} ->
        {:error, "UPSTREAM_ARTIFACT_UNAVAILABLE"}
    after
      60_000 ->
        _ = :httpc.cancel_request(req_id)
        {:error, "UPSTREAM_ARTIFACT_UNAVAILABLE"}
    end
  end

  defp consume_download_chunks(req_id, io, hash_ctx, dest, expected_sha) do
    receive do
      {:http, {^req_id, :stream, chunk}} when is_binary(chunk) ->
        case :file.write(io, chunk) do
          :ok ->
            consume_download_chunks(
              req_id,
              io,
              :crypto.hash_update(hash_ctx, chunk),
              dest,
              expected_sha
            )

          {:error, _} ->
            _ = :httpc.cancel_request(req_id)
            _ = File.rm(dest)
            {:error, "UPSTREAM_ARTIFACT_UNAVAILABLE"}
        end

      {:http, {^req_id, :stream_end, _headers}} ->
        :ok = :file.close(io)
        actual_sha = hash_ctx |> :crypto.hash_final() |> Base.encode16(case: :lower)

        if is_binary(expected_sha) and expected_sha != "" and
             String.downcase(expected_sha) != actual_sha do
          _ = File.rm(dest)
          {:error, "CORRUPT_ARTIFACT"}
        else
          File.chmod!(dest, 0o644)
          :ok
        end

      {:http, {^req_id, {:error, _}}} ->
        _ = File.rm(dest)
        {:error, "UPSTREAM_ARTIFACT_UNAVAILABLE"}
    after
      60_000 ->
        _ = :httpc.cancel_request(req_id)
        _ = File.rm(dest)
        {:error, "UPSTREAM_ARTIFACT_UNAVAILABLE"}
    end
  end

  defp verify_and_write_complete_download(dest, body, expected_sha) do
    actual_sha = :crypto.hash(:sha256, body) |> Base.encode16(case: :lower)

    if is_binary(expected_sha) and expected_sha != "" and
         String.downcase(expected_sha) != actual_sha do
      {:error, "CORRUPT_ARTIFACT"}
    else
      File.write!(dest, body)
      File.chmod!(dest, 0o644)
      :ok
    end
  end

  defp upload_step_artifacts(
         cfg,
         lease_id,
         lease_epoch,
         job_id,
         step_key,
         art_root,
         cancel_flag
       ) do
    step_dir = Path.join(art_root, step_key)

    case File.ls(step_dir) do
      {:ok, entries} ->
        entries
        |> Enum.filter(&WallyWest.Artifacts.valid_artifact_name?/1)
        |> Enum.sort()
        |> Enum.reduce_while(:ok, fn fname, :ok ->
          fpath = Path.join(step_dir, fname)

          case File.lstat(fpath) do
            {:ok, %File.Stat{type: :regular, size: size}} ->
              case upload_one_artifact(cfg, lease_id, lease_epoch, fname, fpath, size) do
                :ok ->
                  {:cont, :ok}

                {:error, :stale_lease} ->
                  mark_stale_and_kill!(lease_id, job_id, cancel_flag)
                  {:halt, :stale}

                _ ->
                  {:cont, :ok}
              end

            _ ->
              {:cont, :ok}
          end
        end)

      _ ->
        :ok
    end
  end

  defp upload_one_artifact(cfg, lease_id, lease_epoch, fname, fpath, size) do
    sha256 =
      fpath
      |> File.stream!(@chunk_bytes)
      |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
      |> :crypto.hash_final()
      |> Base.encode16(case: :lower)

    presign_endpoint = lease_url(cfg.controller_url, lease_id, "/artifacts/presign")
    commit_endpoint = lease_url(cfg.controller_url, lease_id, "/artifacts/commit")

    fallback_url =
      lease_url(cfg.controller_url, lease_id, "/artifacts/" <> URI.encode_www_form(fname))

    meta_payload = %{
      "lease_epoch" => lease_epoch,
      "name" => fname,
      "size_bytes" => size,
      "sha256" => sha256
    }

    case post_json(presign_endpoint, cfg.runner_token, meta_payload, 10_000) do
      {:ok, 409, _} ->
        {:error, :stale_lease}

      {:ok, 200, %{"direct_s3" => true, "upload_url" => s3_url}}
      when is_binary(s3_url) and s3_url != "" ->
        with :ok <- stream_put_presigned_s3_file(s3_url, fpath, size),
             {:ok, status, _} <-
               post_json(commit_endpoint, cfg.runner_token, meta_payload, 10_000) do
          case status do
            200 -> :ok
            409 -> {:error, :stale_lease}
            _ -> {:error, :upload_failed}
          end
        else
          _ -> {:error, :upload_failed}
        end

      {:ok, 200, %{"direct_s3" => false}} ->
        stream_put_file(fallback_url, cfg.runner_token, lease_epoch, sha256, fpath, size)

      {:ok, 404, _} ->
        stream_put_file(fallback_url, cfg.runner_token, lease_epoch, sha256, fpath, size)

      _ ->
        {:error, :upload_failed}
    end
  end

  defp stream_put_presigned_s3_file(s3_url, fpath, size) do
    uri = URI.parse(s3_url)
    scheme = uri.scheme || "http"
    raw_host = uri.host || "127.0.0.1"
    connect_host = raw_host |> String.trim_leading("[") |> String.trim_trailing("]")
    default_port = URI.default_port(scheme)
    port = uri.port || default_port
    path = (uri.path || "/") <> if(is_binary(uri.query), do: "?" <> uri.query, else: "")

    formatted_host =
      if String.contains?(raw_host, ":") and not String.starts_with?(raw_host, "[") do
        "[#{raw_host}]"
      else
        raw_host
      end

    host_hdr = if port == default_port, do: formatted_host, else: "#{formatted_host}:#{port}"

    with {:ok, transport, sock} <- open_upload_socket(scheme, connect_host, port) do
      try do
        req_head = [
          "PUT ",
          path,
          " HTTP/1.1\r\n",
          "host: ",
          host_hdr,
          "\r\n",
          "content-type: application/octet-stream\r\n",
          "content-length: ",
          Integer.to_string(size),
          "\r\n",
          "connection: close\r\n\r\n"
        ]

        with :ok <- socket_send(transport, sock, req_head),
             :ok <- send_file_chunks(transport, sock, fpath, size),
             {:ok, status} <- read_http_status(transport, sock, "") do
          if status in 200..299 do
            :ok
          else
            {:error, :upload_failed}
          end
        else
          _ -> {:error, :upload_failed}
        end
      after
        close_upload_socket(transport, sock)
      end
    else
      _ -> {:error, :upload_failed}
    end
  end

  defp stream_put_file(url, token, lease_epoch, sha256, fpath, size) do
    uri = URI.parse(url)
    scheme = uri.scheme || "http"
    host = uri.host || "127.0.0.1"
    default_port = URI.default_port(scheme)
    port = uri.port || default_port
    path = (uri.path || "/") <> if(is_binary(uri.query), do: "?" <> uri.query, else: "")
    host_hdr = if port == default_port, do: host, else: "#{host}:#{port}"

    with {:ok, transport, sock} <- open_upload_socket(scheme, host, port) do
      try do
        req_head = [
          "PUT ",
          path,
          " HTTP/1.1\r\n",
          "host: ",
          host_hdr,
          "\r\n",
          "authorization: Bearer ",
          token,
          "\r\n",
          "content-type: application/octet-stream\r\n",
          "content-length: ",
          Integer.to_string(size),
          "\r\n",
          "x-wally-lease-epoch: ",
          Integer.to_string(lease_epoch),
          "\r\n",
          "x-wally-sha256: ",
          sha256,
          "\r\n",
          "connection: close\r\n\r\n"
        ]

        with :ok <- socket_send(transport, sock, req_head),
             :ok <- send_file_chunks(transport, sock, fpath, size),
             {:ok, status} <- read_http_status(transport, sock, "") do
          case status do
            200 -> :ok
            409 -> {:error, :stale_lease}
            _ -> {:error, :upload_failed}
          end
        else
          _ -> {:error, :upload_failed}
        end
      after
        close_upload_socket(transport, sock)
      end
    else
      _ -> {:error, :upload_failed}
    end
  end

  defp open_upload_socket("https", host, port) do
    ssl_opts =
      [
        :binary,
        {:active, false},
        {:packet, :raw},
        {:nodelay, true}
      ] ++ :httpc.ssl_verify_host_options(true)

    case :ssl.connect(String.to_charlist(host), port, ssl_opts, 5_000) do
      {:ok, sock} -> {:ok, :ssl, sock}
      error -> error
    end
  end

  defp open_upload_socket(_http, host, port) do
    tcp_opts = [
      :binary,
      {:active, false},
      {:packet, :raw},
      {:nodelay, true}
    ]

    case :gen_tcp.connect(String.to_charlist(host), port, tcp_opts, 5_000) do
      {:ok, sock} -> {:ok, :tcp, sock}
      error -> error
    end
  end

  defp close_upload_socket(:ssl, sock), do: _ = :ssl.close(sock)
  defp close_upload_socket(:tcp, sock), do: _ = :gen_tcp.close(sock)

  defp socket_send(:ssl, sock, data), do: :ssl.send(sock, data)
  defp socket_send(:tcp, sock, data), do: :gen_tcp.send(sock, data)

  defp socket_recv(:ssl, sock, len, timeout), do: :ssl.recv(sock, len, timeout)
  defp socket_recv(:tcp, sock, len, timeout), do: :gen_tcp.recv(sock, len, timeout)

  defp send_file_chunks(_transport, _sock, _fpath, 0), do: :ok

  defp send_file_chunks(transport, sock, fpath, _size) do
    case :file.open(fpath, [:read, :raw, :binary]) do
      {:ok, io} ->
        try do
          pump_file_to_socket(transport, sock, io)
        after
          _ = :file.close(io)
        end

      {:error, _} ->
        {:error, :unreadable}
    end
  end

  defp pump_file_to_socket(transport, sock, io) do
    case :file.read(io, @chunk_bytes) do
      {:ok, chunk} ->
        case socket_send(transport, sock, chunk) do
          :ok -> pump_file_to_socket(transport, sock, io)
          {:error, _} = err -> err
        end

      :eof ->
        :ok

      {:error, _} = err ->
        err
    end
  end

  defp read_http_status(transport, sock, acc) when byte_size(acc) < 8_192 do
    case :binary.split(acc, "\r\n") do
      [status_line, _rest] ->
        case Regex.run(~r/\AHTTP\/1\.[01]\s+(\d{3})\b/, status_line) do
          [_, code_str] -> {:ok, String.to_integer(code_str)}
          _ -> {:error, :bad_response}
        end

      [_incomplete] ->
        case socket_recv(transport, sock, 0, 30_000) do
          {:ok, chunk} -> read_http_status(transport, sock, acc <> chunk)
          {:error, _} = err -> err
        end
    end
  end

  defp read_http_status(_, _, _), do: {:error, :header_too_large}

  defp ship_log_delta(cfg, lease_id, lease_epoch, job_id, snapshot, cancel_flag)
       when is_binary(snapshot) do
    if not stale_lease?(lease_id) do
      delta = compute_unsent_delta(lease_id, snapshot)

      if delta != "" do
        if ws_streaming_online?(cfg) do
          Process.put({:rnr_shipped_log, lease_id}, snapshot)
          send(cfg.agent_pid, {:worker_log_delta, lease_id, lease_epoch, delta})
        else
          case post_json(
                 lease_url(cfg.controller_url, lease_id, "/log"),
                 cfg.runner_token,
                 %{"lease_epoch" => lease_epoch, "chunk" => delta},
                 5_000
               ) do
            {:ok, 200, _} ->
              Process.put({:rnr_shipped_log, lease_id}, snapshot)

            {:ok, 409, _} ->
              mark_stale_and_kill!(lease_id, job_id, cancel_flag)

            _ ->
              :ok
          end
        end
      end
    end
  end

  defp ws_streaming_online?(%{ws_online_flag: flag, agent_pid: pid})
       when is_pid(pid) do
    :atomics.get(flag, 1) == 1 and Process.alive?(pid)
  end

  defp ws_streaming_online?(_), do: false

  defp flush_pending_ws_logs(agent_pid, lease_id) when is_pid(agent_pid) do
    if Process.alive?(agent_pid) do
      GenServer.call(agent_pid, {:flush_lease_logs, lease_id}, 2_000)
    else
      ""
    end
  catch
    :exit, _ -> ""
  end

  defp flush_pending_ws_logs(_, _), do: ""

  defp combine_log_parts("", b), do: b
  defp combine_log_parts(a, ""), do: a

  defp combine_log_parts(a, b) do
    if String.ends_with?(a, "\n") or String.starts_with?(b, "\n") do
      a <> b
    else
      a <> "\n" <> b
    end
  end

  defp sanitize_oidc_env(raw) when is_map(raw) and not is_struct(raw) do
    Enum.reduce(raw, %{}, fn {k, v}, acc ->
      key = to_string(k)

      if is_binary(v) and v != "" and String.valid?(v) and not String.contains?(v, <<0>>) do
        Map.put(acc, key, v)
      else
        acc
      end
    end)
  end

  defp sanitize_oidc_env(_), do: %{}

  defp maybe_put_pipeline_env_opt(opts, pipe_env) when is_map(pipe_env) do
    Keyword.put(opts, :pipeline_env, pipe_env)
  end

  defp maybe_put_pipeline_env_opt(opts, _), do: opts

  defp maybe_put_oidc_env_opt(opts, oidc_env) when is_map(oidc_env) and map_size(oidc_env) > 0 do
    Keyword.put(opts, :oidc_env, oidc_env)
  end

  defp maybe_put_oidc_env_opt(opts, _), do: opts

  defp maybe_put_dynamic_child_json(payload, outcome) when is_map(outcome) do
    raw = Map.get(outcome, :dynamic_child_json) || Map.get(outcome, "dynamic_child_json")

    if is_binary(raw) and String.trim(raw) != "" do
      Map.put(payload, "dynamic_child_json", raw)
    else
      payload
    end
  end

  defp maybe_put_dynamic_child_json(payload, _), do: payload

  defp compute_unsent_delta(lease_id, snapshot) when is_binary(snapshot) do
    prev = Process.get({:rnr_shipped_log, lease_id}, "")

    cond do
      snapshot == "" or snapshot == prev ->
        ""

      prev == "" ->
        snapshot

      String.starts_with?(snapshot, prev <> "\n") ->
        start = byte_size(prev) + 1
        binary_part(snapshot, start, byte_size(snapshot) - start)

      String.starts_with?(snapshot, prev) ->
        start = byte_size(prev)
        binary_part(snapshot, start, byte_size(snapshot) - start)

      true ->
        snapshot
    end
  end

  defp stale_lease?(lease_id) do
    local_stale? = Process.get({:rnr_stale_lease, lease_id}, false) == true

    atomic_stale? =
      case Process.get({:rnr_cancel_flag, lease_id}) do
        nil -> false
        flag -> :atomics.get(flag, 2) == 1
      end

    local_stale? or atomic_stale?
  end

  defp mark_stale_and_kill!(lease_id, job_id, cancel_flag) do
    Process.put({:rnr_stale_lease, lease_id}, true)
    :atomics.put(cancel_flag, 2, 1)
    :atomics.put(cancel_flag, 1, 1)
    Task.start(fn -> WallyWest.Proc.kill_by_job(job_id, 200) end)
    :ok
  end

  # --- WebSocket Control Channel & Credit Backpressure ---

  defp bootstrap_control_channels(%{ws_enabled: true} = state) do
    state
    |> start_ws_connection()
    |> ensure_heartbeat_timer(@ws_initial_http_grace_ms)
    |> schedule_poll(@ws_initial_http_grace_ms)
  end

  defp bootstrap_control_channels(state) do
    send(self(), :heartbeat)
    send(self(), :poll)
    state
  end

  defp start_ws_connection(state) do
    if state.once_exiting or not state.ws_enabled or state.controller_url == "" or
         state.runner_token == "" do
      state
    else
      stop_ws_client(state)

      ws_opts = [
        owner_pid: self(),
        controller_url: state.controller_url,
        runner_token: state.runner_token,
        ssl_verify: state.ws_ssl_verify
      ]

      case WsClient.start(ws_opts) do
        {:ok, pid} ->
          mon_ref = Process.monitor(pid)
          %{state | ws_pid: pid, ws_mon_ref: mon_ref, ws_connected?: false, ws_claiming?: false}

        _ ->
          schedule_ws_reconnect(%{state | ws_pid: nil, ws_mon_ref: nil, ws_connected?: false})
      end
    end
  end

  defp stop_ws_client(state) do
    :atomics.put(state.ws_online_flag, 1, 0)

    if is_reference(state.ws_mon_ref) do
      Process.demonitor(state.ws_mon_ref, [:flush])
    end

    if is_pid(state.ws_pid) and Process.alive?(state.ws_pid) do
      WsClient.close(state.ws_pid)
    end

    :ok
  end

  defp handle_ws_inbound_frame(%{"type" => "job.available"} = frame, state) do
    runs_on = Map.get(frame, "runs_on")

    if not is_list(runs_on) or WallyWest.Runners.tags_match?(runs_on, state.tags) do
      maybe_ws_claim(state)
    else
      state
    end
  end

  defp handle_ws_inbound_frame(%{"type" => "claim.bundle", "bundle" => bundle} = frame, state)
       when is_map(bundle) do
    cleaned = cancel_ws_claim_timer(%{state | ws_claiming?: false})

    slot_index =
      case Map.get(frame, "slot_index") do
        idx when is_integer(idx) and idx >= 0 -> idx
        _ -> next_free_slot(cleaned.active, cleaned.slots, cleaned.http_claiming_slot)
      end

    if cleaned.once and cleaned.once_claimed do
      cleaned
    else
      accept_claimed_bundle(cleaned, bundle, slot_index)
    end
  end

  defp handle_ws_inbound_frame(%{"type" => "claim.empty"}, state) do
    cleaned = cancel_ws_claim_timer(%{state | ws_claiming?: false})
    reconcile_ms = min(max(cleaned.poll_ms * 5, 1_000), cleaned.heartbeat_ms)
    schedule_poll(cleaned, reconcile_ms)
  end

  defp handle_ws_inbound_frame(%{"type" => "heartbeat.ack"} = ack, state) do
    touch_ready_file(state.ready_file)
    cancel_leases = Map.get(ack, "cancel_leases") || []
    kill_cancelled_leases(state.active, cancel_leases)

    next_buffers =
      Enum.reduce(cancel_leases, state.ws_log_buffers, fn lid, acc ->
        Map.delete(acc, lid)
      end)

    next_state = %{
      state
      | remote_state: Map.get(ack, "state") || "active",
        ws_log_buffers: next_buffers
    }

    maybe_ws_claim(next_state)
  end

  defp handle_ws_inbound_frame(%{"type" => "lease.cancel", "lease_id" => lid}, state)
       when is_binary(lid) and lid != "" do
    kill_cancelled_leases(state.active, [lid])
    %{state | ws_log_buffers: Map.delete(state.ws_log_buffers, lid)}
  end

  defp handle_ws_inbound_frame(%{"type" => "log.ack"} = frame, state) do
    granted = non_neg_int(Map.get(frame, "credits_granted"), 1)
    next_credits = min(state.ws_max_credits, state.ws_credits + granted)
    drain_ws_log_buffers(%{state | ws_credits: next_credits})
  end

  defp handle_ws_inbound_frame(%{"type" => "log.backpressure"} = frame, state) do
    if Map.get(frame, "reason") == "no_credits" do
      %{state | ws_credits: 0}
    else
      state
    end
  end

  defp handle_ws_inbound_frame(%{"type" => "lease.stale", "lease_id" => lid} = frame, state)
       when is_binary(lid) do
    granted = non_neg_int(Map.get(frame, "credits_granted"), 1)
    next_credits = min(state.ws_max_credits, state.ws_credits + granted)

    case Map.get(state.active, lid) do
      %{job_id: job_id, cancel_flag: flag} ->
        mark_stale_and_kill!(lid, job_id, flag)

      _ ->
        :ok
    end

    state
    |> Map.put(:ws_credits, next_credits)
    |> Map.put(:ws_log_buffers, Map.delete(state.ws_log_buffers, lid))
    |> drain_ws_log_buffers()
  end

  defp handle_ws_inbound_frame(%{"type" => "lease.not_found"} = frame, state) do
    granted = non_neg_int(Map.get(frame, "credits_granted"), 1)
    next_credits = min(state.ws_max_credits, state.ws_credits + granted)
    drain_ws_log_buffers(%{state | ws_credits: next_credits})
  end

  defp handle_ws_inbound_frame(_other, state), do: state

  defp handle_ws_lost(state, _reason) do
    :atomics.put(state.ws_online_flag, 1, 0)

    if is_reference(state.ws_mon_ref) do
      Process.demonitor(state.ws_mon_ref, [:flush])
    end

    flush_all_ws_buffers_via_http(state)

    disconnected =
      %{
        state
        | ws_pid: nil,
          ws_mon_ref: nil,
          ws_connected?: false,
          ws_claiming?: false,
          ws_log_buffers: %{}
      }
      |> cancel_ws_claim_timer()

    if disconnected.once_exiting do
      disconnected
    else
      disconnected
      |> ensure_heartbeat_timer(0)
      |> schedule_poll(0)
      |> schedule_ws_reconnect()
    end
  end

  defp schedule_ws_reconnect(state) do
    cond do
      not state.ws_enabled or state.once_exiting ->
        state

      is_reference(state.ws_reconnect_timer) ->
        state

      true ->
        attempt = min(state.ws_reconnect_attempts, 6)
        base_ms = state.ws_reconnect_base_ms
        max_ms = max(state.ws_reconnect_max_ms, base_ms)
        exp_ms = min(base_ms * bsl(1, attempt), max_ms)
        jitter_cap = max(div(exp_ms, 3), 25)
        jitter = :rand.uniform(jitter_cap)
        delay_ms = max(base_ms, min(exp_ms + jitter, max_ms))
        timer = Process.send_after(self(), :ws_connect, delay_ms)

        %{
          state
          | ws_reconnect_attempts: state.ws_reconnect_attempts + 1,
            ws_reconnect_timer: timer
        }
    end
  end

  defp send_ws_heartbeat(state) do
    payload = %{
      "type" => "heartbeat",
      "hostname" => state.hostname,
      "oci_runtime" => state.oci_runtime,
      "version" => state.version,
      "slots" => state.slots,
      "busy_slots" => map_size(state.active),
      "active_leases" => Map.keys(state.active)
    }

    WsClient.send_json(state.ws_pid, payload)
  end

  defp maybe_ws_claim(state) do
    http_inflight = if is_nil(state.claiming_ref), do: 0, else: 1
    occupied = map_size(state.active) + http_inflight

    cond do
      state.once_exiting or state.once_claimed ->
        state

      not state.ws_connected? or not is_pid(state.ws_pid) ->
        state

      state.ws_claiming? ->
        state

      state.remote_state != "active" ->
        state

      occupied >= state.slots ->
        state

      true ->
        slot_index = next_free_slot(state.active, state.slots, state.http_claiming_slot)
        free_slots = max(state.slots - occupied, 1)

        payload = %{
          "type" => "claim",
          "slot_index" => slot_index,
          "free_slots" => free_slots,
          "hostname" => state.hostname,
          "oci_runtime" => state.oci_runtime,
          "version" => state.version
        }

        WsClient.send_json(state.ws_pid, payload)
        claim_timer = Process.send_after(self(), :ws_claim_timeout, @ws_claim_timeout_ms)
        %{state | ws_claiming?: true, ws_claim_timer: claim_timer}
    end
  end

  defp cancel_ws_claim_timer(%{ws_claim_timer: ref} = state) when is_reference(ref) do
    Process.cancel_timer(ref)
    %{state | ws_claim_timer: nil}
  end

  defp cancel_ws_claim_timer(state), do: %{state | ws_claim_timer: nil}

  defp ensure_heartbeat_timer(%{heartbeat_timer: ref} = state, _delay_ms)
       when is_reference(ref),
       do: state

  defp ensure_heartbeat_timer(state, 0) do
    send(self(), :heartbeat)
    state
  end

  defp ensure_heartbeat_timer(state, delay_ms) do
    ref = Process.send_after(self(), :heartbeat, delay_ms)
    %{state | heartbeat_timer: ref}
  end

  defp reschedule_heartbeat_timer(state) do
    if is_reference(state.heartbeat_timer), do: Process.cancel_timer(state.heartbeat_timer)
    ref = Process.send_after(self(), :heartbeat, state.heartbeat_ms)
    %{state | heartbeat_timer: ref}
  end

  defp drain_ws_log_buffers(%{ws_connected?: true, ws_pid: ws_pid} = state)
       when is_pid(ws_pid) do
    if state.ws_credits <= 0 or map_size(state.ws_log_buffers) == 0 do
      state
    else
      lease_ids = state.ws_log_buffers |> Map.keys() |> Enum.sort()
      do_drain_ws_logs(lease_ids, state)
    end
  end

  defp drain_ws_log_buffers(state), do: state

  defp do_drain_ws_logs(_lease_ids, %{ws_credits: credits} = state) when credits <= 0, do: state
  defp do_drain_ws_logs([], state), do: state

  defp do_drain_ws_logs([lease_id | rest], state) do
    case Map.get(state.ws_log_buffers, lease_id) do
      %{buffer: buf} = entry when is_binary(buf) and buf != "" ->
        {chunk, tail} = pop_utf8_chunk(buf, state.ws_max_chunk_bytes)
        next_seq = entry.seq + 1

        WsClient.send_json(state.ws_pid, %{
          "type" => "log.chunk",
          "lease_id" => lease_id,
          "lease_epoch" => entry.lease_epoch,
          "seq" => next_seq,
          "chunk" => chunk
        })

        next_buffers =
          if tail == "" do
            Map.delete(state.ws_log_buffers, lease_id)
          else
            Map.put(state.ws_log_buffers, lease_id, %{entry | seq: next_seq, buffer: tail})
          end

        next_state = %{
          state
          | ws_credits: max(state.ws_credits - 1, 0),
            ws_log_buffers: next_buffers
        }

        if tail != "" and next_state.ws_credits > 0 do
          do_drain_ws_logs(rest ++ [lease_id], next_state)
        else
          do_drain_ws_logs(rest, next_state)
        end

      _ ->
        do_drain_ws_logs(rest, %{
          state
          | ws_log_buffers: Map.delete(state.ws_log_buffers, lease_id)
        })
    end
  end

  defp flush_all_ws_buffers_via_http(state) do
    Enum.each(state.ws_log_buffers, fn {lease_id, entry} ->
      if is_binary(entry.buffer) and entry.buffer != "" and Map.has_key?(state.active, lease_id) do
        ship_buffered_delta_http_async(state, lease_id, entry.lease_epoch, entry.buffer)
      end
    end)
  end

  defp ship_buffered_delta_http_async(state, lease_id, lease_epoch, delta) do
    case Map.get(state.active, lease_id) do
      %{job_id: job_id, cancel_flag: cancel_flag} ->
        url = lease_url(state.controller_url, lease_id, "/log")
        token = state.runner_token

        Task.start(fn ->
          case post_json(url, token, %{"lease_epoch" => lease_epoch, "chunk" => delta}, 5_000) do
            {:ok, 409, _} ->
              mark_stale_and_kill!(lease_id, job_id, cancel_flag)

            _ ->
              :ok
          end
        end)

      _ ->
        :ok
    end
  end

  defp pop_utf8_chunk(bin, max_bytes) when byte_size(bin) <= max_bytes, do: {bin, ""}

  defp pop_utf8_chunk(bin, max_bytes) do
    chunk = utf8_prefix(bin, max_bytes)
    chunk_len = byte_size(chunk)

    if chunk_len == 0 do
      <<first, rest::binary>> = bin
      {<<first>>, rest}
    else
      {chunk, binary_part(bin, chunk_len, byte_size(bin) - chunk_len)}
    end
  end

  defp utf8_prefix(bin, max_bytes) when byte_size(bin) <= max_bytes, do: bin
  defp utf8_prefix(_bin, max_bytes) when max_bytes <= 0, do: ""

  defp utf8_prefix(bin, max_bytes) do
    find_valid_utf8_prefix(bin, max_bytes, 0)
  end

  defp find_valid_utf8_prefix(bin, len, trimmed) when len > 0 and trimmed <= 3 do
    candidate = binary_part(bin, 0, len)

    if String.valid?(candidate) do
      candidate
    else
      find_valid_utf8_prefix(bin, len - 1, trimmed + 1)
    end
  end

  defp find_valid_utf8_prefix(bin, len, _trimmed) when len > 0 do
    WallyWest.Queue.sanitize_utf8(binary_part(bin, 0, len))
  end

  defp find_valid_utf8_prefix(_bin, _len, _trimmed), do: ""

  defp utf8_suffix(bin, max_bytes) when byte_size(bin) <= max_bytes, do: bin
  defp utf8_suffix(_bin, max_bytes) when max_bytes <= 0, do: ""

  defp utf8_suffix(bin, max_bytes) do
    total = byte_size(bin)
    start = advance_past_utf8_continuation(bin, total - max_bytes, total, 0)
    candidate = binary_part(bin, start, total - start)

    if String.valid?(candidate) do
      candidate
    else
      WallyWest.Queue.sanitize_utf8(candidate)
    end
  end

  defp advance_past_utf8_continuation(bin, offset, total, steps)
       when offset < total and steps < 3 do
    byte = :binary.at(bin, offset)

    if band(byte, 0xC0) == 0x80 do
      advance_past_utf8_continuation(bin, offset + 1, total, steps + 1)
    else
      offset
    end
  end

  defp advance_past_utf8_continuation(_bin, offset, _total, _steps), do: offset

  # --- HTTP Control Calls ---

  defp send_heartbeat(state) do
    if state.controller_url == "" or state.runner_token == "" do
      {:error, :unconfigured}
    else
      payload = %{
        "hostname" => state.hostname,
        "oci_runtime" => state.oci_runtime,
        "version" => state.version,
        "slots" => state.slots,
        "busy_slots" => map_size(state.active),
        "active_leases" => Map.keys(state.active)
      }

      case post_json(
             state.controller_url <> "/api/v1/runners/heartbeat",
             state.runner_token,
             payload,
             5_000
           ) do
        {:ok, 200, decoded} when is_map(decoded) -> {:ok, decoded}
        other -> {:error, other}
      end
    end
  end

  defp request_claim(cfg) do
    payload = %{
      "wait_ms" => cfg.wait_ms,
      "free_slots" => cfg.free_slots,
      "slot_index" => cfg.slot_index,
      "hostname" => cfg.hostname,
      "oci_runtime" => cfg.oci_runtime,
      "version" => cfg.version
    }

    timeout_ms = cfg.wait_ms + 5_000

    post_json(
      cfg.controller_url <> "/api/v1/runners/claim",
      cfg.runner_token,
      payload,
      timeout_ms
    )
  end

  defp post_json(url, token, payload, timeout_ms) do
    headers = [
      {~c"authorization", String.to_charlist("Bearer " <> token)},
      {~c"accept", ~c"application/json"}
    ]

    body = Jason.encode!(payload)

    case :httpc.request(
           :post,
           {String.to_charlist(url), headers, ~c"application/json", body},
           [timeout: timeout_ms, connect_timeout: 3_000, autoredirect: false],
           body_format: :binary
         ) do
      {:ok, {{_ver, 204, _}, _hdrs, _resp_body}} ->
        {:ok, 204, nil}

      {:ok, {{_ver, status, _}, _hdrs, resp_body}} when is_binary(resp_body) ->
        case Jason.decode(resp_body) do
          {:ok, decoded} -> {:ok, status, decoded}
          _ -> {:ok, status, resp_body}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp lease_url(base_url, lease_id, suffix) do
    base_url <> "/api/v1/runners/leases/" <> URI.encode_www_form(lease_id) <> suffix
  end

  defp kill_cancelled_leases(active, cancel_leases) when is_list(cancel_leases) do
    Enum.each(cancel_leases, fn lid ->
      case Map.get(active, lid) do
        %{job_id: job_id, cancel_flag: flag} ->
          :atomics.put(flag, 1, 1)
          Task.start(fn -> WallyWest.Proc.kill_by_job(job_id, 300) end)

        _ ->
          :ok
      end
    end)
  end

  defp kill_cancelled_leases(_, _), do: :ok

  defp touch_ready_file(path) when is_binary(path) and path != "" do
    _ = File.mkdir_p(Path.dirname(path))
    _ = File.write(path, DateTime.to_iso8601(DateTime.utc_now()) <> "\n")
    :ok
  rescue
    _ -> :ok
  end

  defp touch_ready_file(_), do: :ok

  defp next_free_slot(active_map, max_slots, reserved_slot \\ nil) do
    base_used =
      active_map
      |> Map.values()
      |> MapSet.new(& &1.slot_index)

    used =
      if is_integer(reserved_slot) do
        MapSet.put(base_used, reserved_slot)
      else
        base_used
      end

    Enum.find(0..(max_slots - 1), 0, fn idx -> not MapSet.member?(used, idx) end)
  end

  defp schedule_poll(%{once_claimed: true} = state, _delay_ms), do: state
  defp schedule_poll(%{once_exiting: true} = state, _delay_ms), do: state
  defp schedule_poll(%{poll_timer: ref} = state, _delay_ms) when is_reference(ref), do: state

  defp schedule_poll(state, 0) do
    send(self(), :poll)
    state
  end

  defp schedule_poll(state, delay_ms) do
    ref = Process.send_after(self(), :poll, delay_ms)
    %{state | poll_timer: ref}
  end

  defp fresh_runner_artifact_dir(job_id) do
    safe = String.replace(job_id, ~r/[^A-Za-z0-9_-]/, "")
    Path.join(System.tmp_dir!(), "wally-rnr-art-#{safe}-#{WallyWest.Ids.new()}")
  end

  defp once_enabled?(opts) when is_list(opts) do
    case Keyword.fetch(opts, :once) do
      {:ok, val} ->
        truthy_val?(val)

      :error ->
        case Application.fetch_env(:wally_west, :runner_once) do
          {:ok, val} -> truthy_val?(val)
          :error -> truthy_env?("WALLY_RUNNER_ONCE")
        end
    end
  end

  defp ws_enabled?(opts) when is_list(opts) do
    case Keyword.fetch(opts, :ws_enabled) do
      {:ok, val} ->
        not falsy_val?(val)

      :error ->
        case Application.fetch_env(:wally_west, :runner_ws_enabled) do
          {:ok, val} ->
            not falsy_val?(val)

          :error ->
            case System.get_env("WALLY_RUNNER_WS_ENABLED") do
              nil -> true
              raw -> not falsy_val?(raw)
            end
        end
    end
  end

  defp falsy_val?(false), do: true
  defp falsy_val?(0), do: true

  defp falsy_val?(raw) when is_binary(raw) do
    String.downcase(String.trim(raw)) in ["0", "false", "no", "off"]
  end

  defp falsy_val?(_), do: false

  defp truthy_env?(name) when is_binary(name) do
    truthy_val?(System.get_env(name))
  end

  defp truthy_val?(true), do: true
  defp truthy_val?(1), do: true

  defp truthy_val?(raw) when is_binary(raw) do
    String.downcase(String.trim(raw)) in ["1", "true", "yes", "on"]
  end

  defp truthy_val?(_), do: false

  defp parse_env_int(name) when is_binary(name) do
    case System.get_env(name) do
      raw when is_binary(raw) ->
        case Integer.parse(String.trim(raw)) do
          {n, ""} -> n
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp non_empty_str(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp non_empty_str(_), do: nil

  defp pos_int(n, _default) when is_integer(n) and n >= 1, do: n
  defp pos_int(_, default), do: default

  defp non_neg_int(n, _default) when is_integer(n) and n >= 0, do: n
  defp non_neg_int(_, default), do: default
end
