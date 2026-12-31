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
  require Logger

  @chunk_bytes 65_536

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
      enroll_timer: nil,
      heartbeat_timer: nil,
      poll_timer: nil,
      idle_timer: idle_timer
    }

    cond do
      controller_url != "" and runner_token != "" ->
        send(self(), :heartbeat)
        send(self(), :poll)

      controller_url != "" and bootstrap_token != "" ->
        send(self(), :enroll)

      true ->
        Logger.warning("runner agent started without controller_url or runner_token")
    end

    {:ok, state}
  end

  @impl true
  def terminate(_reason, state) do
    cancel_all_timers(state)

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

            send(self(), :heartbeat)
            send(self(), :poll)

            {:noreply,
             %{
               state
               | runner_token: minted,
                 runner_id: get_in(resp, ["data", "id"]),
                 enrolled: true,
                 idle_timer: next_idle_timer
             }}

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

  def handle_info(:heartbeat, state) do
    state = %{state | heartbeat_timer: nil}

    if state.once_exiting do
      {:noreply, state}
    else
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

        {:noreply, %{state | claiming_ref: ref, claiming_pid: pid}}
    end
  end

  def handle_info(
        {:claim_done, pid, slot_index, result},
        %{claiming_pid: pid, claiming_ref: ref} = state
      ) do
    if is_reference(ref), do: Process.demonitor(ref, [:flush])
    base_state = %{state | claiming_ref: nil, claiming_pid: nil}

    case result do
      {:ok, 200, bundle} when is_map(bundle) ->
        {:noreply, accept_claimed_bundle(base_state, bundle, slot_index)}

      {:ok, 204, _} ->
        if base_state.once_claimed or base_state.once_exiting do
          {:noreply, base_state}
        else
          {:noreply, schedule_poll(base_state, base_state.poll_ms)}
        end

      _ ->
        if base_state.once_claimed or base_state.once_exiting do
          {:noreply, base_state}
        else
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

            base_state = %{state | claiming_ref: nil, claiming_pid: nil}
            {:noreply, accept_claimed_bundle(base_state, bundle, slot_index)}
        after
          0 ->
            if is_reference(state.claiming_ref),
              do: Process.demonitor(state.claiming_ref, [:flush])

            if is_pid(claiming_pid) and Process.alive?(claiming_pid) do
              Process.exit(claiming_pid, :kill)
            end

            cleaned = %{state | claiming_ref: nil, claiming_pid: nil}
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
        next_state = %{state | active: remaining}

        cond do
          next_state.once and next_state.once_claimed and map_size(remaining) == 0 ->
            finish_once_and_stop(next_state, :completed)

          not next_state.once_claimed and next_state.remote_state == "active" and
              is_nil(next_state.claiming_ref) ->
            {:noreply, schedule_poll(next_state, 0)}

          true ->
            {:noreply, next_state}
        end
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{claiming_ref: ref} = state) do
    next_state = %{state | claiming_ref: nil, claiming_pid: nil}

    if next_state.once_claimed or next_state.once_exiting do
      {:noreply, next_state}
    else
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
        next_state = %{state | active: remaining}

        if next_state.once and next_state.once_claimed and map_size(remaining) == 0 do
          finish_once_and_stop(next_state, :completed)
        else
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

    if not next_state.once_claimed and map_size(next_state.active) < next_state.slots and
         next_state.remote_state == "active" do
      schedule_poll(next_state, 0)
    else
      next_state
    end
  end

  defp finish_once_and_stop(state, reason) do
    cancel_all_timers(state)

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
    cancel_flag = :atomics.new(1, signed: false)
    parent = self()

    worker_cfg = %{
      controller_url: state.controller_url,
      runner_token: state.runner_token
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
        trigger_env = if is_map(bundle["env"]), do: bundle["env"], else: %{}
        egress_allowlist = bundle["egress_allowlist"]

        log_sink = fn snapshot ->
          ship_log_delta(cfg, lease_id, lease_epoch, job_id, snapshot, cancel_flag)
        end

        cache_presigner =
          build_cache_presigner(cfg, lease_id, lease_epoch, job_id, cancel_flag)

        outcome =
          WallyWest.Sandbox.run(step,
            job_id: job_id,
            run_id: trigger_id,
            pipeline_id: pipeline_id,
            share_checkout: false,
            use_store: false,
            env: scm_env,
            secret_records: scoped_secrets,
            trigger_env: trigger_env,
            egress_allowlist: egress_allowlist,
            artifact_root: ephemeral_art_root,
            skip_persist_archived: true,
            cache_branch: bundle["branch"],
            cache_event: bundle["event"],
            cache_presigner: cache_presigner,
            log_sink: log_sink,
            cancel_check: fn -> :atomics.get(cancel_flag, 1) == 1 end
          )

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
            trailing = compute_unsent_delta(lease_id, Map.get(outcome, :log) || "")

            finish_payload = %{
              "lease_epoch" => lease_epoch,
              "status" => outcome.status,
              "exit_code" => Map.get(outcome, :exit_code),
              "error" => Map.get(outcome, :error),
              "source_status" => Map.get(outcome, :source_status),
              "tests" => Map.get(outcome, :tests),
              "log" => if(trailing == "", do: nil, else: trailing)
            }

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
        WallyWest.Contract.plugin_input_env_key?(k) and valid_bundle_plugin_env_val?(v)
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

  defp stale_lease?(lease_id), do: Process.get({:rnr_stale_lease, lease_id}, false) == true

  defp mark_stale_and_kill!(lease_id, job_id, cancel_flag) do
    Process.put({:rnr_stale_lease, lease_id}, true)
    :atomics.put(cancel_flag, 1, 1)
    Task.start(fn -> WallyWest.Proc.kill_by_job(job_id, 200) end)
    :ok
  end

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

  defp next_free_slot(active_map, max_slots) do
    used =
      active_map
      |> Map.values()
      |> MapSet.new(& &1.slot_index)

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
