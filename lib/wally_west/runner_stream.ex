defmodule WallyWest.RunnerStream do
  @moduledoc """
  Registro local em ETS (`:wally_runner_streams_ets`) e roteador de sinais em tempo real
  para canais de controle WebSocket persistentes de runners (`/api/v1/runners/stream`).

  - Armazena `{runner_id, socket_pid, tags_list, connected_at_ms}` em tabela ETS `:public`
    (`:bag`, `read_concurrency: true`, `write_concurrency: true`) para lookup $O(1)$ por
    `runner_id` em cancelamentos e varredura sub-milissegundo em wakeups de jobs.
  - Monitora cada `socket_pid` via `Process.monitor/1` para limpeza imediata em `:DOWN`.
  - Propaga sinais `"runner_job_available"` e `"runner_lease_cancel"` entre pods irmãos via
    `WallyWest.PubSub.broadcast_runner_signal/2` quando disponível.
  """

  use GenServer

  @ets_table :wally_runner_streams_ets

  # --- Public API ---

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @spec register_socket(String.t(), pid(), [String.t()]) :: :ok
  def register_socket(runner_id, socket_pid, tags \\ [])
      when is_binary(runner_id) and is_pid(socket_pid) do
    clean_tags = normalize_tags(tags)
    now_ms = System.system_time(:millisecond)

    if ensure_ets_ready?() do
      :ets.match_delete(@ets_table, {runner_id, socket_pid, :_, :_})
      :ets.insert(@ets_table, {runner_id, socket_pid, clean_tags, now_ms})
    end

    case Process.whereis(__MODULE__) do
      pid when is_pid(pid) and pid != self() ->
        GenServer.call(pid, {:monitor_socket, runner_id, socket_pid})

      _ ->
        :ok
    end
  rescue
    ArgumentError -> :ok
  end

  @spec update_socket_tags(String.t(), pid(), [String.t()]) :: :ok
  def update_socket_tags(runner_id, socket_pid, tags)
      when is_binary(runner_id) and is_pid(socket_pid) do
    register_socket(runner_id, socket_pid, tags)
  end

  @spec unregister_socket(String.t(), pid()) :: :ok
  def unregister_socket(runner_id, socket_pid)
      when is_binary(runner_id) and is_pid(socket_pid) do
    if ets_exists?() do
      :ets.match_delete(@ets_table, {runner_id, socket_pid, :_, :_})
    end

    case Process.whereis(__MODULE__) do
      pid when is_pid(pid) ->
        GenServer.cast(pid, {:demonitor_socket, runner_id, socket_pid})

      _ ->
        :ok
    end
  rescue
    ArgumentError -> :ok
  end

  def unregister_socket(_, _), do: :ok

  @spec connected_count() :: non_neg_integer()
  def connected_count do
    if ets_exists?() do
      case :ets.info(@ets_table, :size) do
        n when is_integer(n) and n >= 0 -> n
        _ -> 0
      end
    else
      0
    end
  rescue
    ArgumentError -> 0
  end

  @spec connected_runner_ids() :: [String.t()]
  def connected_runner_ids do
    if ets_exists?() do
      @ets_table
      |> :ets.tab2list()
      |> Enum.reduce(MapSet.new(), fn
        {runner_id, pid, _tags, _ts}, acc when is_binary(runner_id) and is_pid(pid) ->
          MapSet.put(acc, runner_id)

        _, acc ->
          acc
      end)
      |> MapSet.to_list()
      |> Enum.sort()
    else
      []
    end
  rescue
    ArgumentError -> []
  end

  @spec connected?(String.t()) :: boolean()
  def connected?(runner_id) when is_binary(runner_id) do
    if ets_exists?() do
      case :ets.lookup(@ets_table, runner_id) do
        [_ | _] -> true
        _ -> false
      end
    else
      false
    end
  rescue
    ArgumentError -> false
  end

  def connected?(_), do: false

  @spec reset() :: :ok
  def reset do
    if ets_exists?() do
      :ets.delete_all_objects(@ets_table)
    end

    case Process.whereis(__MODULE__) do
      pid when is_pid(pid) and pid != self() ->
        GenServer.call(pid, :reset)

      _ ->
        :ok
    end
  rescue
    ArgumentError -> :ok
  end

  @spec notify_local_job_queued([String.t()] | nil) :: :ok
  def notify_local_job_queued(runs_on \\ []) do
    required = normalize_tags(runs_on)

    if ets_exists?() do
      @ets_table
      |> :ets.tab2list()
      |> Enum.each(fn
        {_runner_id, socket_pid, runner_tags, _ts} when is_pid(socket_pid) ->
          if WallyWest.Runners.tags_match?(required, runner_tags) do
            send(socket_pid, {:job_available, required})
          end

        _ ->
          :ok
      end)
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  @spec notify_job_queued([String.t()] | nil) :: :ok
  def notify_job_queued(runs_on \\ []) do
    required = normalize_tags(runs_on)
    notify_local_job_queued(required)
    maybe_broadcast_pubsub("runner_job_available", %{"runs_on" => required})
    :ok
  end

  @doc false
  def broadcast_job_queued(runs_on \\ []), do: notify_job_queued(runs_on)

  @spec notify_local_lease_cancelled(String.t(), String.t()) :: :ok
  def notify_local_lease_cancelled(runner_id, lease_id)
      when is_binary(runner_id) and is_binary(lease_id) do
    if ets_exists?() and runner_id != "" and lease_id != "" do
      @ets_table
      |> :ets.lookup(runner_id)
      |> Enum.each(fn
        {^runner_id, socket_pid, _tags, _ts} when is_pid(socket_pid) ->
          send(socket_pid, {:lease_cancel, lease_id})

        _ ->
          :ok
      end)
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  def notify_local_lease_cancelled(_, _), do: :ok

  @spec notify_lease_cancelled(String.t(), String.t()) :: :ok
  def notify_lease_cancelled(runner_id, lease_id)
      when is_binary(runner_id) and is_binary(lease_id) do
    if runner_id != "" and lease_id != "" do
      notify_local_lease_cancelled(runner_id, lease_id)

      maybe_broadcast_pubsub("runner_lease_cancel", %{
        "runner_id" => runner_id,
        "lease_id" => lease_id
      })
    end

    :ok
  end

  def notify_lease_cancelled(_, _), do: :ok

  @doc false
  def handle_remote_signal(signal, payload) when is_map(payload) do
    case to_string(signal) do
      sig when sig in ["runner_job_available", "job_available"] ->
        runs_on = Map.get(payload, "runs_on") || Map.get(payload, :runs_on) || []
        notify_local_job_queued(runs_on)

      sig when sig in ["runner_lease_cancel", "lease_cancel"] ->
        runner_id = Map.get(payload, "runner_id") || Map.get(payload, :runner_id)
        lease_id = Map.get(payload, "lease_id") || Map.get(payload, :lease_id)
        notify_local_lease_cancelled(runner_id, lease_id)

      _ ->
        :ok
    end
  end

  def handle_remote_signal(_, _), do: :ok

  # --- GenServer Callbacks ---

  @impl true
  def init(_opts) do
    create_ets_table()
    {:ok, %{by_pid: %{}, by_ref: %{}}}
  end

  @impl true
  def handle_call({:monitor_socket, runner_id, socket_pid}, _from, state) do
    case Map.get(state.by_pid, socket_pid) do
      {existing_ref, prev_runner_id} ->
        if prev_runner_id != runner_id and ets_exists?() do
          :ets.match_delete(@ets_table, {prev_runner_id, socket_pid, :_, :_})
        end

        next_state = %{
          state
          | by_pid: Map.put(state.by_pid, socket_pid, {existing_ref, runner_id}),
            by_ref: Map.put(state.by_ref, existing_ref, {runner_id, socket_pid})
        }

        {:reply, :ok, next_state}

      nil ->
        ref = Process.monitor(socket_pid)

        next_state = %{
          state
          | by_pid: Map.put(state.by_pid, socket_pid, {ref, runner_id}),
            by_ref: Map.put(state.by_ref, ref, {runner_id, socket_pid})
        }

        {:reply, :ok, next_state}
    end
  end

  def handle_call(:reset, _from, state) do
    Enum.each(state.by_ref, fn {ref, _} ->
      Process.demonitor(ref, [:flush])
    end)

    {:reply, :ok, %{by_pid: %{}, by_ref: %{}}}
  end

  @impl true
  def handle_cast({:demonitor_socket, _runner_id, socket_pid}, state) do
    case Map.pop(state.by_pid, socket_pid) do
      {{ref, _rid}, next_by_pid} ->
        Process.demonitor(ref, [:flush])
        {:noreply, %{state | by_pid: next_by_pid, by_ref: Map.delete(state.by_ref, ref)}}

      {nil, _} ->
        {:noreply, state}
    end
  end

  @impl true
  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    {entry, next_by_ref} = Map.pop(state.by_ref, ref)
    next_by_pid = Map.delete(state.by_pid, pid)

    if ets_exists?() do
      case entry do
        {runner_id, ^pid} ->
          :ets.match_delete(@ets_table, {runner_id, pid, :_, :_})

        _ ->
          :ok
      end

      :ets.match_delete(@ets_table, {:_, pid, :_, :_})
    end

    {:noreply, %{state | by_pid: next_by_pid, by_ref: next_by_ref}}
  rescue
    ArgumentError ->
      {:noreply,
       %{state | by_pid: Map.delete(state.by_pid, pid), by_ref: Map.delete(state.by_ref, ref)}}
  end

  def handle_info(_other, state), do: {:noreply, state}

  # --- Internal Helpers ---

  defp create_ets_table do
    if :ets.whereis(@ets_table) == :undefined do
      :ets.new(@ets_table, [
        :named_table,
        :bag,
        :public,
        read_concurrency: true,
        write_concurrency: true
      ])
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  defp ets_exists? do
    :ets.whereis(@ets_table) != :undefined
  end

  defp ensure_ets_ready? do
    if ets_exists?() do
      true
    else
      create_ets_table()
      ets_exists?()
    end
  end

  defp normalize_tags(tags) when is_list(tags) do
    tags
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp normalize_tags(_), do: []

  defp maybe_broadcast_pubsub(signal, payload) do
    if Code.ensure_loaded?(WallyWest.PubSub) and
         function_exported?(WallyWest.PubSub, :broadcast_runner_signal, 2) do
      _ = apply(WallyWest.PubSub, :broadcast_runner_signal, [signal, payload])
    end

    :ok
  rescue
    _ -> :ok
  end
end
