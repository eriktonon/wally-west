defmodule WallyWest.RunnerSocket do
  @moduledoc """
  Handler `WebSock` (Bandit 1.16 / `websock` 0.5.4) para o canal persistente multiplexado
  de runners em `/api/v1/runners/stream`.

  Substitui long-polling HTTP por sinalização reativa (`job.available`, `lease.cancel`),
  multiplexação de `heartbeat` e `claim`, e ingestão de `log.chunk` com controle de fluxo
  determinístico baseado em créditos (`max_credits: 16`, `max_chunk_bytes: 65_536`).
  """

  @behaviour WebSock

  @default_max_credits 16
  @default_max_chunk_bytes 65_536
  @default_alive_check_ms 15_000
  @max_slot_index 64

  @impl WebSock
  def init(arg) when is_map(arg) do
    runner_id = to_string(Map.fetch!(arg, :runner_id))
    runner_name = to_string(Map.get(arg, :runner_name, runner_id))
    tags = normalize_tags(Map.get(arg, :tags, []))
    claim_fn = Map.fetch!(arg, :claim_fn)

    max_credits = non_neg_int(Map.get(arg, :max_credits), @default_max_credits)
    max_chunk_bytes = pos_int(Map.get(arg, :max_chunk_bytes), @default_max_chunk_bytes)
    alive_check_ms = pos_int(Map.get(arg, :alive_check_ms), @default_alive_check_ms)

    WallyWest.RunnerStream.register_socket(runner_id, self(), tags)
    alive_timer = Process.send_after(self(), :check_runner_alive, alive_check_ms)

    state = %{
      runner_id: runner_id,
      runner_name: runner_name,
      tags: tags,
      claim_fn: claim_fn,
      max_credits: max_credits,
      credits: Map.get(arg, :credits, max_credits),
      in_flight_logs: non_neg_int(Map.get(arg, :in_flight_logs), 0),
      max_chunk_bytes: max_chunk_bytes,
      alive_check_ms: alive_check_ms,
      alive_timer: alive_timer
    }

    welcome = %{
      "type" => "welcome",
      "runner_id" => runner_id,
      "log_credits" => max_credits,
      "max_chunk_bytes" => max_chunk_bytes
    }

    {:push, {:text, Jason.encode!(welcome)}, state}
  end

  @impl WebSock
  def handle_in({raw, [opcode: :text]}, state) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{"type" => type} = msg} when is_binary(type) ->
        dispatch_frame(type, msg, state)

      {:ok, _other} ->
        push_json(%{"type" => "error", "code" => "invalid_frame"}, state)

      {:error, _} ->
        push_json(%{"type" => "error", "code" => "invalid_json"}, state)
    end
  end

  def handle_in({_raw, [opcode: :binary]}, state) do
    push_json(%{"type" => "error", "code" => "binary_frames_unsupported"}, state)
  end

  @impl WebSock
  def handle_control({_payload, [opcode: _opcode]}, state) do
    {:ok, state}
  end

  @impl WebSock
  def handle_info({:job_available, runs_on}, state) do
    push_json(%{"type" => "job.available", "runs_on" => normalize_tags(runs_on)}, state)
  end

  def handle_info({:lease_cancel, lease_id}, state) when is_binary(lease_id) do
    push_json(%{"type" => "lease.cancel", "lease_id" => lease_id}, state)
  end

  def handle_info(:check_runner_alive, state) do
    state = %{state | alive_timer: nil}

    if Process.whereis(WallyWest.Runners) != nil and state.runner_id != "local" do
      case WallyWest.Runners.get_runner_record(state.runner_id) do
        nil ->
          {:stop, :normal, {4001, "runner_revoked"}, state}

        rec ->
          next_state = maybe_refresh_tags(state, Map.get(rec, :tags))
          timer = Process.send_after(self(), :check_runner_alive, next_state.alive_check_ms)
          {:ok, %{next_state | alive_timer: timer}}
      end
    else
      timer = Process.send_after(self(), :check_runner_alive, state.alive_check_ms)
      {:ok, %{state | alive_timer: timer}}
    end
  end

  def handle_info(_other, state), do: {:ok, state}

  @impl WebSock
  def terminate(_reason, state) do
    if is_reference(Map.get(state, :alive_timer)) do
      Process.cancel_timer(state.alive_timer)
    end

    if is_binary(Map.get(state, :runner_id)) do
      WallyWest.RunnerStream.unregister_socket(state.runner_id, self())
    end

    :ok
  end

  # --- Frame Dispatch ---

  defp dispatch_frame("ping", _msg, state) do
    push_json(%{"type" => "pong", "ts" => System.system_time(:millisecond)}, state)
  end

  defp dispatch_frame("heartbeat", payload, state) do
    case WallyWest.Runners.record_heartbeat(state.runner_id, payload) do
      {:ok, ack} ->
        next_state = refresh_tags_from_store(state)

        push_json(
          %{
            "type" => "heartbeat.ack",
            "state" => ack["state"],
            "cancel_leases" => ack["cancel_leases"] || []
          },
          next_state
        )

      {:error, :runner_unauthorized} ->
        {:stop, :normal, {4001, "runner_unauthorized"}, state}

      {:error, reason} ->
        push_json(%{"type" => "error", "code" => to_string(reason)}, state)
    end
  end

  defp dispatch_frame("claim", payload, state) do
    case parse_slot_index(Map.get(payload, "slot_index")) do
      {:error, code} ->
        push_json(%{"type" => "error", "code" => code}, state)

      {:ok, slot_index} ->
        case touch_runner_activity(state.runner_id, payload) do
          {:error, :runner_unauthorized} ->
            {:stop, :normal, {4001, "runner_unauthorized"}, state}

          {:error, reason} ->
            push_json(%{"type" => "error", "code" => to_string(reason)}, state)

          {:ok, rec} ->
            next_state =
              if is_map(rec),
                do: maybe_refresh_tags(state, Map.get(rec, :tags)),
                else: state

            case invoke_claim_fn(next_state.claim_fn, next_state.runner_id, slot_index, payload) do
              {:ok, bundle} when is_map(bundle) ->
                push_json(
                  %{
                    "type" => "claim.bundle",
                    "slot_index" => slot_index,
                    "bundle" => bundle
                  },
                  next_state
                )

              :empty ->
                push_json(
                  %{
                    "type" => "claim.empty",
                    "slot_index" => slot_index
                  },
                  next_state
                )

              {:error, :runner_unauthorized} ->
                {:stop, :normal, {4001, "runner_unauthorized"}, next_state}

              {:error, reason} ->
                push_json(%{"type" => "error", "code" => to_string(reason)}, next_state)
            end
        end
    end
  end

  defp dispatch_frame("log.chunk", msg, state) do
    lid = Map.get(msg, "lease_id")
    ep = Map.get(msg, "lease_epoch")
    chunk = Map.get(msg, "chunk")
    seq = normalize_seq(Map.get(msg, "seq", 0))

    cond do
      not is_binary(lid) or lid == "" or not is_integer(ep) or ep < 1 ->
        push_json(%{"type" => "error", "code" => "invalid_lease", "seq" => seq}, state)

      not is_binary(chunk) or byte_size(chunk) > state.max_chunk_bytes ->
        push_json(
          %{
            "type" => "log.backpressure",
            "lease_id" => lid,
            "seq" => seq,
            "credits_granted" => 0,
            "reason" => "chunk_too_large"
          },
          state
        )

      state.in_flight_logs >= state.max_credits or
          Map.get(state, :credits, state.max_credits) <= 0 ->
        push_json(
          %{
            "type" => "log.backpressure",
            "lease_id" => lid,
            "seq" => seq,
            "credits_granted" => 0,
            "reason" => "no_credits"
          },
          state
        )

      true ->
        in_flight_state = %{
          state
          | in_flight_logs: state.in_flight_logs + 1,
            credits: max(Map.get(state, :credits, state.max_credits) - 1, 0)
        }

        result = WallyWest.Queue.append_lease_log(lid, in_flight_state.runner_id, ep, chunk)

        restored_state = %{
          in_flight_state
          | in_flight_logs: max(in_flight_state.in_flight_logs - 1, 0),
            credits: min(in_flight_state.credits + 1, in_flight_state.max_credits)
        }

        case result do
          {:ok, job} ->
            push_json(
              %{
                "type" => "log.ack",
                "lease_id" => lid,
                "seq" => seq,
                "credits_granted" => 1,
                "log_bytes" => byte_size(Map.get(job, :log) || "")
              },
              restored_state
            )

          {:error, :stale_lease} ->
            push_json(
              %{
                "type" => "lease.stale",
                "lease_id" => lid,
                "seq" => seq,
                "credits_granted" => 1
              },
              restored_state
            )

          {:error, :lease_not_found} ->
            push_json(
              %{
                "type" => "lease.not_found",
                "lease_id" => lid,
                "seq" => seq,
                "credits_granted" => 1
              },
              restored_state
            )

          {:error, :runner_unauthorized} ->
            {:stop, :normal, {4001, "runner_unauthorized"}, restored_state}

          {:error, reason} ->
            push_json(
              %{
                "type" => "error",
                "code" => to_string(reason),
                "lease_id" => lid,
                "seq" => seq,
                "credits_granted" => 1
              },
              restored_state
            )
        end
    end
  end

  defp dispatch_frame(other, _msg, state) do
    push_json(
      %{
        "type" => "error",
        "code" => "unsupported_frame_type",
        "frame_type" => to_string(other)
      },
      state
    )
  end

  # --- Helpers ---

  defp push_json(payload, state) do
    {:push, {:text, Jason.encode!(payload)}, state}
  end

  defp parse_slot_index(nil), do: {:ok, 0}

  defp parse_slot_index(idx) when is_integer(idx) and idx >= 0 and idx <= @max_slot_index do
    {:ok, idx}
  end

  defp parse_slot_index(_), do: {:error, "invalid_slot_index"}

  defp normalize_seq(seq) when is_integer(seq) and seq >= 0, do: seq
  defp normalize_seq(_), do: 0

  defp touch_runner_activity(runner_id, payload) do
    if Process.whereis(WallyWest.Runners) != nil do
      WallyWest.Runners.touch_activity(runner_id, payload)
    else
      {:ok, nil}
    end
  end

  defp invoke_claim_fn(fun, runner_id, slot_index, payload) when is_function(fun, 3) do
    fun.(runner_id, slot_index, payload)
  end

  defp invoke_claim_fn(fun, runner_id, slot_index, _payload) when is_function(fun, 2) do
    fun.(runner_id, slot_index)
  end

  defp refresh_tags_from_store(state) do
    if Process.whereis(WallyWest.Runners) != nil and state.runner_id != "local" do
      case WallyWest.Runners.get_runner_record(state.runner_id) do
        %{tags: store_tags} -> maybe_refresh_tags(state, store_tags)
        _ -> state
      end
    else
      state
    end
  end

  defp maybe_refresh_tags(state, raw_tags) when is_list(raw_tags) do
    clean = normalize_tags(raw_tags)

    if clean != state.tags do
      WallyWest.RunnerStream.register_socket(state.runner_id, self(), clean)
      %{state | tags: clean}
    else
      state
    end
  end

  defp maybe_refresh_tags(state, _), do: state

  defp normalize_tags(tags) when is_list(tags) do
    tags
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp normalize_tags(_), do: []

  defp pos_int(n, _default) when is_integer(n) and n >= 1, do: n
  defp pos_int(_, default), do: default

  defp non_neg_int(n, _default) when is_integer(n) and n >= 0, do: n
  defp non_neg_int(_, default), do: default
end
