defmodule WallyWest.Runners do
  @moduledoc """
  Registro e estado da frota de runners (`G-12`):
    * Runner `"local"` (`kind: "embedded"`), presente quando `WALLY_ROLE=all`.
    * Runners remotos (`kind: "remote"`), autenticados exclusivamente via `Bearer wally_rnr_*`
      com token persistido apenas como `SHA-256` + prefixo de 12 hex chars em `wally-runners.dets`.
  """

  use GenServer

  @ets_table :wally_runners_ets
  @tokens_ets_table :wally_runner_tokens_ets
  @dets_table :wally_runners_dets
  @default_runner_ttl_ms 30_000
  @default_lease_ttl_ms 30_000
  @default_ephemeral_prune_ms 300_000
  @default_heartbeat_flush_ms 15_000
  @default_pg_heartbeat_sync_ms 5_000
  @default_remote_slots 4
  @max_slots 64
  @dummy_token_sha256 :crypto.hash(:sha256, "wally_rnr_dummy_constant_time_token_00000000")

  # --- Public API ---

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  def runner_ttl_ms do
    case Application.get_env(:wally_west, :runner_ttl_ms, @default_runner_ttl_ms) do
      n when is_integer(n) and n >= 10 -> n
      _ -> @default_runner_ttl_ms
    end
  end

  def lease_ttl_ms do
    case Application.get_env(:wally_west, :lease_ttl_ms, @default_lease_ttl_ms) do
      n when is_integer(n) and n >= 10 -> n
      _ -> @default_lease_ttl_ms
    end
  end

  def ephemeral_prune_ms do
    case Application.get_env(:wally_west, :ephemeral_prune_ms, @default_ephemeral_prune_ms) do
      n when is_integer(n) and n >= 50 -> n
      _ -> @default_ephemeral_prune_ms
    end
  end

  def bootstrap_token do
    raw =
      case Application.get_env(:wally_west, :runner_bootstrap_token) do
        val when is_binary(val) and val != "" -> val
        _ -> System.get_env("WALLY_RUNNER_BOOTSTRAP_TOKEN")
      end

    case raw do
      val when is_binary(val) ->
        trimmed = String.trim(val)

        if byte_size(trimmed) >= 16 and not String.starts_with?(trimmed, "wally_rnr_") do
          trimmed
        else
          nil
        end

      _ ->
        nil
    end
  end

  def verify_bootstrap_token(candidate) do
    case bootstrap_token() do
      nil ->
        {:error, :runner_bootstrap_disabled}

      expected ->
        trimmed = if is_binary(candidate), do: String.trim(candidate), else: ""

        if trimmed != "" and
             not String.starts_with?(trimmed, "wally_rnr_") and
             Plug.Crypto.secure_compare(
               :crypto.hash(:sha256, trimmed),
               :crypto.hash(:sha256, expected)
             ) and
             byte_size(trimmed) == byte_size(expected) do
          :ok
        else
          {:error, :runner_bootstrap_unauthorized}
        end
    end
  end

  def store_path do
    case Application.get_env(:wally_west, :runners_store_path) do
      p when is_binary(p) and p != "" ->
        p

      _ ->
        case WallyWest.Store.path() do
          sp when is_binary(sp) and sp != "" ->
            Path.join(Path.dirname(sp), "wally-runners.dets")

          _ ->
            nil
        end
    end
  end

  def reset do
    if Process.whereis(__MODULE__) && Process.whereis(__MODULE__) != self() do
      GenServer.call(__MODULE__, :reset)
    else
      :ok
    end
  end

  def wipe_memory do
    if Process.whereis(__MODULE__) && Process.whereis(__MODULE__) != self() do
      GenServer.call(__MODULE__, :wipe_memory)
    else
      :ok
    end
  end

  def reload do
    if Process.whereis(__MODULE__) && Process.whereis(__MODULE__) != self() do
      GenServer.call(__MODULE__, :reload)
    else
      :ok
    end
  end

  def reload_from_storage do
    if Process.whereis(__MODULE__) && Process.whereis(__MODULE__) != self() do
      GenServer.call(__MODULE__, :reload_from_storage)
    else
      :ok
    end
  end

  def reload_cache_from_storage, do: reload_from_storage()

  def flush_heartbeats do
    if Process.whereis(__MODULE__) && Process.whereis(__MODULE__) != self() do
      GenServer.call(__MODULE__, :flush_heartbeats)
    else
      :ok
    end
  end

  def heartbeat_flush_ms do
    case Application.get_env(:wally_west, :runner_heartbeat_flush_ms, @default_heartbeat_flush_ms) do
      n when is_integer(n) and n >= 10 -> n
      _ -> @default_heartbeat_flush_ms
    end
  end

  def list_runners do
    embedded =
      if WallyWest.role() == "all" do
        [local_runner_json()]
      else
        []
      end

    remotes =
      remote_records_source()
      |> Enum.sort_by(& &1.inserted_unix_us)
      |> Enum.map(&to_public_runner/1)

    embedded ++ remotes
  end

  def get_runner("local") do
    if WallyWest.role() == "all" do
      local_runner_json()
    else
      nil
    end
  end

  def get_runner(id) when is_binary(id) do
    case lookup_remote_source(id) do
      nil -> nil
      rec -> to_public_runner(rec)
    end
  end

  def get_runner(_), do: nil

  def get_runner_record(id) when is_binary(id), do: lookup_remote_source(id)
  def get_runner_record(_), do: nil

  def local_runner_spec do
    if WallyWest.role() == "all" do
      override = lookup_local_override_ets()
      state = Map.get(override, :state, "active")
      name = Map.get(override, :name) || "local"
      tags = Map.get(override, :tags) || default_local_tags()

      %{
        id: "local",
        name: name,
        kind: "embedded",
        state: state,
        tags: tags,
        oci_runtime: WallyWest.Sandbox.oci_runtime_name()
      }
    else
      nil
    end
  end

  def register_runner(attrs, opts \\ []) when is_map(attrs) and not is_struct(attrs) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:register_runner, attrs, opts})
    else
      {:error, :unprocessable}
    end
  end

  def enroll_runner(attrs, opts \\ []) when is_map(attrs) and not is_struct(attrs) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:enroll_runner, attrs, opts})
    else
      {:error, :unprocessable}
    end
  end

  def update_runner(id, attrs)
      when is_binary(id) and is_map(attrs) and not is_struct(attrs) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:update_runner, id, attrs})
    else
      {:error, :runner_not_found}
    end
  end

  def update_runner(_, _), do: {:error, :unprocessable}

  def delete_runner(id) when is_binary(id) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:delete_runner, id})
    else
      {:error, :runner_not_found}
    end
  end

  def delete_runner(_), do: {:error, :runner_not_found}

  def deregister_runner(runner_id) when is_binary(runner_id) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:deregister_runner, runner_id})
    else
      {:error, :runner_not_found}
    end
  end

  def deregister_runner(_), do: {:error, :runner_not_found}

  def prune_expired_ephemeral(now_ms \\ System.system_time(:millisecond)) do
    if Process.whereis(__MODULE__) && Process.whereis(__MODULE__) != self() do
      GenServer.call(__MODULE__, {:prune_expired_ephemeral, now_ms})
    else
      []
    end
  end

  def authenticate_token(raw_token) when is_binary(raw_token) do
    trimmed = String.trim(raw_token)

    if String.starts_with?(trimmed, "wally_rnr_") and byte_size(trimmed) >= 20 do
      candidate_hash = :crypto.hash(:sha256, trimmed)

      if WallyWest.Storage.postgres?() do
        WallyWest.Storage.Postgres.authenticate_runner_sha256(candidate_hash)
      else
        authenticate_token_ets(candidate_hash)
      end
    else
      {:error, :runner_unauthorized}
    end
  end

  def authenticate_token(_), do: {:error, :runner_unauthorized}

  defp authenticate_token_ets(candidate_hash) do
    with true <- :ets.whereis(@tokens_ets_table) != :undefined,
         [{^candidate_hash, runner_id}] <- :ets.lookup(@tokens_ets_table, candidate_hash),
         %{} = rec <- lookup_remote_ets(runner_id),
         true <-
           is_binary(rec.token_sha256) and
             byte_size(rec.token_sha256) == byte_size(candidate_hash) and
             Plug.Crypto.secure_compare(rec.token_sha256, candidate_hash) do
      {:ok, rec}
    else
      _ ->
        _ = Plug.Crypto.secure_compare(@dummy_token_sha256, candidate_hash)
        {:error, :runner_unauthorized}
    end
  rescue
    ArgumentError ->
      _ = Plug.Crypto.secure_compare(@dummy_token_sha256, candidate_hash)
      {:error, :runner_unauthorized}
  end

  def record_heartbeat(runner_id, attrs) when is_binary(runner_id) and is_map(attrs) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:record_heartbeat, runner_id, attrs})
    else
      {:error, :runner_unauthorized}
    end
  end

  def touch_activity(runner_id, attrs \\ %{}) when is_binary(runner_id) and is_map(attrs) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:touch_activity, runner_id, attrs})
    else
      {:error, :runner_unauthorized}
    end
  end

  def notify_lease_closed(runner_id) when is_binary(runner_id) and runner_id != "local" do
    if Process.whereis(__MODULE__) && Process.whereis(__MODULE__) != self() do
      GenServer.cast(__MODULE__, {:notify_lease_closed, runner_id})
    else
      :ok
    end
  end

  def notify_lease_closed(_), do: :ok

  def tags_match?([], _runner_tags), do: true
  def tags_match?(nil, _runner_tags), do: true

  def tags_match?(required, runner_tags) when is_list(required) and is_list(runner_tags) do
    MapSet.subset?(MapSet.new(required), MapSet.new(runner_tags))
  end

  def tags_match?(_, _), do: false

  def any_active_runner_matches?(required_runs_on) do
    tags =
      case required_runs_on do
        list when is_list(list) -> list
        _ -> []
      end

    list_runners()
    |> Enum.any?(fn runner ->
      runner["status"] == "online" and runner["state"] == "active" and
        tags_match?(tags, runner["tags"] || [])
    end)
  end

  def unmatched_job?(%{} = job) do
    status = Map.get(job, :status) || Map.get(job, "status")
    superseded? = (Map.get(job, :superseded) || Map.get(job, "superseded")) == true
    runs_on = Map.get(job, :runs_on) || Map.get(job, "runs_on") || []

    status == "queued" and not superseded? and not any_active_runner_matches?(runs_on)
  end

  def unmatched_job?(_), do: false

  def fleet_summary do
    case WallyWest.role() do
      "runner" ->
        slots =
          if Process.whereis(WallyWest.Capacity),
            do: WallyWest.Capacity.slots(),
            else: System.schedulers_online()

        busy =
          if Process.whereis(WallyWest.Capacity),
            do: WallyWest.Capacity.inflight(),
            else: 0

        %{runners_online: 1, fleet_slots: slots, fleet_busy_slots: busy}

      _ ->
        runners = list_runners()

        online_active =
          Enum.count(runners, &(&1["status"] == "online"))

        connected =
          Enum.filter(runners, &(&1["status"] in ["online", "draining"]))

        total_slots =
          Enum.reduce(connected, 0, fn r, acc -> acc + (r["slots"] || 0) end)

        busy_slots =
          Enum.reduce(connected, 0, fn r, acc -> acc + (r["busy_slots"] || 0) end)

        %{
          runners_online: online_active,
          fleet_slots: total_slots,
          fleet_busy_slots: busy_slots
        }
    end
  end

  def default_local_tags do
    (["local", arch_tag(), os_tag()] ++ parse_env_tags())
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
    |> Enum.uniq()
  end

  def local_hostname do
    case :inet.gethostname() do
      {:ok, chars} when is_list(chars) and chars != [] -> List.to_string(chars)
      _ -> "localhost"
    end
  end

  def dets_healthy? do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.healthy?()
    else
      not dets_enabled?() or open_dets?()
    end
  end

  def snapshot(dest_path) when is_binary(dest_path) and dest_path != "" do
    cond do
      WallyWest.Storage.postgres?() ->
        :disabled

      Process.whereis(__MODULE__) != nil ->
        GenServer.call(__MODULE__, {:snapshot, dest_path})

      true ->
        if dets_enabled?(), do: {:error, :store_not_open}, else: :disabled
    end
  end

  def snapshot(_), do: {:error, :invalid_path}

  # --- GenServer Callbacks ---

  @impl true
  def init(:ok) do
    Process.flag(:trap_exit, true)

    if WallyWest.Storage.postgres?() do
      table = :ets.new(@ets_table, [:named_table, :set, :protected, read_concurrency: true])
      ensure_tokens_ets_table()
      load_postgres_into_ets(table)

      {:ok,
       %{
         table: table,
         dets_open?: false,
         dirty_heartbeats: MapSet.new(),
         flush_timer: nil,
         last_pg_sync_ms: %{}
       }}
    else
      case open_dets() do
        {:error, reason} ->
          {:stop, {:dets_open_failed, @dets_table, reason}}

        status when status in [:ok, :disabled] ->
          table = :ets.new(@ets_table, [:named_table, :set, :protected, read_concurrency: true])
          ensure_tokens_ets_table()
          dets_open? = status == :ok
          load_dets_into_ets(table, dets_open?)

          {:ok,
           %{
             table: table,
             dets_open?: dets_open?,
             dirty_heartbeats: MapSet.new(),
             flush_timer: nil,
             last_pg_sync_ms: %{}
           }}
      end
    end
  end

  @impl true
  def terminate(_reason, state) do
    _state = flush_dirty_heartbeats_sync(state)
    if not WallyWest.Storage.postgres?(), do: close_dets()
    :ok
  end

  @impl true
  def handle_info(:flush_heartbeats, state) do
    next_state = flush_dirty_heartbeats_sync(%{state | flush_timer: nil})
    {:noreply, next_state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def handle_call(:flush_heartbeats, _from, state) do
    {:reply, :ok, flush_dirty_heartbeats_sync(state)}
  end

  def handle_call(:reset, _from, state) do
    state = cancel_heartbeat_flush_timer(state)
    :ets.delete_all_objects(state.table)
    clear_tokens_ets_table()

    if WallyWest.Storage.postgres?() do
      Enum.each(WallyWest.Storage.Postgres.list_runners(), fn rec ->
        _ = WallyWest.Storage.Postgres.delete_runner(rec.id)
      end)

      _ = WallyWest.Storage.Postgres.put_local_runner_override(nil)
      broadcast_runners_invalidation()
    else
      if open_dets?() do
        _ = :dets.delete_all_objects(@dets_table)
        _ = :dets.sync(@dets_table)
        enforce_permissions(store_path())
      end
    end

    {:reply, :ok, %{state | dirty_heartbeats: MapSet.new(), last_pg_sync_ms: %{}}}
  end

  def handle_call(:wipe_memory, _from, state) do
    state = cancel_heartbeat_flush_timer(state)
    :ets.delete_all_objects(state.table)
    clear_tokens_ets_table()
    {:reply, :ok, %{state | dirty_heartbeats: MapSet.new(), last_pg_sync_ms: %{}}}
  end

  def handle_call(:reload, _from, state) do
    state = flush_dirty_heartbeats_sync(state)
    :ets.delete_all_objects(state.table)
    clear_tokens_ets_table()

    if WallyWest.Storage.postgres?() do
      load_postgres_into_ets(state.table)
      {:reply, :ok, %{state | dets_open?: false, last_pg_sync_ms: %{}}}
    else
      close_dets()

      case open_dets() do
        {:error, reason} ->
          {:reply, {:error, reason}, %{state | dets_open?: false}}

        status ->
          dets_open? = status == :ok
          load_dets_into_ets(state.table, dets_open?)
          {:reply, :ok, %{state | dets_open?: dets_open?}}
      end
    end
  end

  def handle_call(:reload_from_storage, _from, state) do
    if WallyWest.Storage.postgres?() do
      :ets.delete_all_objects(state.table)
      clear_tokens_ets_table()
      load_postgres_into_ets(state.table)
      {:reply, :ok, state}
    else
      handle_call(:reload, nil, state)
    end
  end

  def handle_call({:snapshot, dest_path}, _from, state) do
    state = flush_dirty_heartbeats_sync(state)

    reply =
      cond do
        WallyWest.Storage.postgres?() or not dets_enabled?() ->
          :disabled

        open_dets?() ->
          _ = :dets.sync(@dets_table)

          with :ok <- File.mkdir_p(Path.dirname(dest_path)) do
            tmp = "#{dest_path}.snap.tmp.#{System.unique_integer([:positive])}"

            try do
              File.cp!(store_path(), tmp)
              File.chmod!(tmp, 0o600)
              File.rename!(tmp, dest_path)
              {:ok, dest_path}
            rescue
              error ->
                _ = File.rm_rf(tmp)
                {:error, Exception.message(error)}
            end
          end

        true ->
          {:error, :store_not_open}
      end

    {:reply, reply, state}
  end

  def handle_call({:register_runner, attrs, opts}, _from, state) do
    base_url = Keyword.get(opts, :base_url, "http://127.0.0.1:8390")
    raw_name = Map.get(attrs, "name", Map.get(attrs, :name))
    raw_tags = Map.get(attrs, "tags", Map.get(attrs, :tags))
    raw_slots = Map.get(attrs, "slots", Map.get(attrs, :slots))

    with {:ok, clean_name} <- validate_runner_name(raw_name),
         {:ok, clean_tags} <- WallyWest.Contract.parse_runs_on(raw_tags),
         {:ok, clean_slots} <- validate_slots(raw_slots, @default_remote_slots) do
      raw_token =
        "wally_rnr_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

      token_sha256 = :crypto.hash(:sha256, raw_token)

      token_prefix =
        token_sha256
        |> Base.encode16(case: :lower)
        |> binary_part(0, 12)

      now = DateTime.utc_now()
      id = "rnr_" <> WallyWest.Ids.new()

      rec = %{
        id: id,
        name: clean_name,
        tags: clean_tags,
        state: "active",
        ephemeral: Map.get(attrs, "ephemeral", Map.get(attrs, :ephemeral, false)) == true,
        workspace_id: normalize_runner_workspace(attrs),
        slots: clean_slots,
        reported_busy_slots: 0,
        hostname: nil,
        oci_runtime: nil,
        version: nil,
        token_sha256: token_sha256,
        token_sha256_prefix: token_prefix,
        last_seen_unix_ms: nil,
        last_heartbeat_iso: nil,
        inserted_unix_us: DateTime.to_unix(now, :microsecond)
      }

      persist_entry(state.table, {:runner, id}, rec)
      runner_json = to_public_runner(rec)
      WallyWest.Events.broadcast("runner_updated", runner_json)

      safe_base = String.replace(to_string(base_url), ~r/['"\\\s[:cntrl:]]/u, "")
      cmds = WallyWest.RunnerInstaller.build_commands(safe_base, raw_token, rec)

      {:reply,
       {:ok,
        %{
          "data" => runner_json,
          "token" => raw_token,
          "connect_command" => cmds["connect_command"],
          "install_commands" => cmds["install_commands"]
        }}, state}
    else
      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:enroll_runner, attrs, opts}, _from, state) do
    base_url = Keyword.get(opts, :base_url, "http://127.0.0.1:8390")
    clean_hostname = sanitize_meta_str(field(attrs, "hostname", :hostname), 128, nil)

    raw_name =
      case field(attrs, "name", :name) do
        val when is_binary(val) ->
          if String.trim(val) == "", do: clean_hostname, else: val

        nil ->
          clean_hostname

        other ->
          other
      end

    raw_tags = field(attrs, "tags", :tags)
    raw_slots = field(attrs, "slots", :slots)
    ephemeral? = Map.get(attrs, "ephemeral", Map.get(attrs, :ephemeral, true)) != false

    with {:ok, clean_name} <- validate_runner_name(raw_name),
         {:ok, clean_tags} <- WallyWest.Contract.parse_runs_on(raw_tags),
         {:ok, clean_slots} <- validate_slots(raw_slots, @default_remote_slots) do
      raw_token =
        "wally_rnr_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

      token_sha256 = :crypto.hash(:sha256, raw_token)

      token_prefix =
        token_sha256
        |> Base.encode16(case: :lower)
        |> binary_part(0, 12)

      now = DateTime.utc_now()
      now_ms = System.system_time(:millisecond)
      now_iso = utc_iso()
      id = "rnr_" <> WallyWest.Ids.new()

      rec = %{
        id: id,
        name: clean_name,
        tags: clean_tags,
        state: "active",
        ephemeral: ephemeral?,
        workspace_id: normalize_runner_workspace(attrs),
        slots: clean_slots,
        reported_busy_slots: 0,
        hostname: clean_hostname,
        oci_runtime: sanitize_meta_str(field(attrs, "oci_runtime", :oci_runtime), 32, nil),
        version: sanitize_meta_str(field(attrs, "version", :version), 32, nil),
        token_sha256: token_sha256,
        token_sha256_prefix: token_prefix,
        last_seen_unix_ms: now_ms,
        last_heartbeat_iso: now_iso,
        inserted_unix_us: DateTime.to_unix(now, :microsecond)
      }

      persist_entry(state.table, {:runner, id}, rec)
      runner_json = to_public_runner(rec)
      WallyWest.Events.broadcast("runner_updated", runner_json)

      safe_base = String.replace(to_string(base_url), ~r/['"\\\s[:cntrl:]]/u, "")
      cmds = WallyWest.RunnerInstaller.build_commands(safe_base, raw_token, rec)

      {:reply,
       {:ok,
        %{
          "data" => runner_json,
          "token" => raw_token,
          "connect_command" => cmds["connect_command"],
          "install_commands" => cmds["install_commands"]
        }}, state}
    else
      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:update_runner, "local", attrs}, _from, state) do
    if WallyWest.role() != "all" do
      {:reply, {:error, :runner_not_found}, state}
    else
      current = lookup_local_override_source(state.table)

      with {:ok, next_name} <-
             optional_runner_name(attrs, Map.get(current, :name) || "local"),
           {:ok, next_tags} <-
             optional_runner_tags(attrs, Map.get(current, :tags) || default_local_tags()),
           {:ok, next_state} <-
             optional_runner_state(attrs, Map.get(current, :state) || "active") do
        updated_override = %{
          name: next_name,
          tags: next_tags,
          state: next_state
        }

        persist_entry(state.table, {:local_override, "local"}, updated_override)
        runner_json = local_runner_json_from_override(updated_override)
        WallyWest.Events.broadcast("runner_updated", runner_json)

        if next_state == "active" and Process.whereis(WallyWest.Dispatcher) do
          WallyWest.Dispatcher.nudge()
        end

        {:reply, {:ok, runner_json}, state}
      else
        {:error, reason} ->
          {:reply, {:error, reason}, state}
      end
    end
  end

  def handle_call({:update_runner, id, attrs}, _from, state) do
    case lookup_runner_for_mutation(state.table, id) do
      nil ->
        {:reply, {:error, :runner_not_found}, state}

      rec ->
        with {:ok, next_name} <- optional_runner_name(attrs, rec.name),
             {:ok, next_tags} <- optional_runner_tags(attrs, rec.tags),
             {:ok, next_state} <- optional_runner_state(attrs, rec.state) do
          updated = %{
            rec
            | name: next_name,
              tags: next_tags,
              state: next_state
          }

          persist_entry(state.table, {:runner, id}, updated)
          next_dirty = MapSet.delete(state.dirty_heartbeats, id)
          runner_json = to_public_runner(updated)
          WallyWest.Events.broadcast("runner_updated", runner_json)
          {:reply, {:ok, runner_json}, %{state | dirty_heartbeats: next_dirty}}
        else
          {:error, reason} ->
            {:reply, {:error, reason}, state}
        end
    end
  end

  def handle_call({:delete_runner, "local"}, _from, state) do
    if WallyWest.role() == "all" do
      {:reply, {:error, :cannot_delete_embedded}, state}
    else
      {:reply, {:error, :runner_not_found}, state}
    end
  end

  def handle_call({:delete_runner, id}, _from, state) do
    case lookup_runner_for_mutation(state.table, id) do
      nil ->
        {:reply, {:error, :runner_not_found}, state}

      rec ->
        if running_leases_count(id) > 0 do
          {:reply, {:error, :runner_busy}, state}
        else
          before_json = to_public_runner(rec)
          delete_entry(state.table, {:runner, id}, rec)
          next_state = drop_runner_tracking(state, id)

          WallyWest.Events.broadcast("runner_updated", %{
            "id" => id,
            "deleted" => true
          })

          {:reply, {:ok, %{"deleted" => true, "id" => id}, before_json}, next_state}
        end
    end
  end

  def handle_call({:deregister_runner, "local"}, _from, state) do
    {:reply, {:error, :cannot_delete_embedded}, state}
  end

  def handle_call({:deregister_runner, runner_id}, _from, state) do
    case lookup_runner_for_mutation(state.table, runner_id) do
      nil ->
        {:reply, {:error, :runner_not_found}, state}

      rec ->
        if running_leases_count(runner_id) > 0 do
          {:reply, {:error, :runner_busy}, state}
        else
          before_json = to_public_runner(rec)
          delete_entry(state.table, {:runner, runner_id}, rec)
          next_state = drop_runner_tracking(state, runner_id)

          WallyWest.Events.broadcast("runner_updated", %{
            "id" => runner_id,
            "deleted" => true
          })

          {:reply, {:ok, %{"deleted" => true, "id" => runner_id}, before_json}, next_state}
        end
    end
  end

  def handle_call({:prune_expired_ephemeral, now_ms}, _from, state) do
    now_ms = if is_integer(now_ms), do: now_ms, else: System.system_time(:millisecond)
    cutoff_ms = ephemeral_prune_ms()

    candidates =
      if WallyWest.Storage.postgres?() do
        WallyWest.Storage.Postgres.list_runners()
      else
        :ets.select(state.table, [{{{:runner, :_}, :"$1"}, [], [:"$1"]}])
      end

    {pruned_ids, next_state} =
      Enum.reduce(candidates, {[], state}, fn rec, {acc, st} ->
        if Map.get(rec, :ephemeral, false) == true and
             is_integer(Map.get(rec, :last_seen_unix_ms)) and
             now_ms - rec.last_seen_unix_ms > cutoff_ms and
             running_leases_count(rec.id) == 0 do
          delete_entry(st.table, {:runner, rec.id}, rec)
          st2 = drop_runner_tracking(st, rec.id)

          WallyWest.Events.broadcast("runner_updated", %{
            "id" => rec.id,
            "deleted" => true
          })

          {[rec.id | acc], st2}
        else
          {acc, st}
        end
      end)

    {:reply, Enum.reverse(pruned_ids), next_state}
  end

  def handle_call({:record_heartbeat, runner_id, attrs}, _from, state) do
    case lookup_runner_for_mutation(state.table, runner_id) do
      nil ->
        {:reply, {:error, :runner_unauthorized}, state}

      rec ->
        with {:ok, next_slots} <- optional_heartbeat_slots(attrs, rec.slots),
             {:ok, next_busy} <- optional_heartbeat_busy(attrs, rec.reported_busy_slots),
             {:ok, active_leases} <- optional_active_leases(attrs) do
          was_online? = remote_online?(rec)
          now_ms = System.system_time(:millisecond)
          now_iso = utc_iso()

          updated = %{
            rec
            | hostname: sanitize_meta_str(field(attrs, "hostname", :hostname), 128, rec.hostname),
              oci_runtime:
                sanitize_meta_str(field(attrs, "oci_runtime", :oci_runtime), 32, rec.oci_runtime),
              version: sanitize_meta_str(field(attrs, "version", :version), 32, rec.version),
              slots: next_slots,
              reported_busy_slots: next_busy,
              last_seen_unix_ms: now_ms,
              last_heartbeat_iso: now_iso
          }

          sync_immediately? = not was_online? or rec.slots != next_slots

          next_state =
            coalesce_or_persist_heartbeat(state, runner_id, updated, now_ms, sync_immediately?)

          cancel_leases =
            if Process.whereis(WallyWest.Queue) do
              WallyWest.Queue.renew_runner_leases(runner_id, active_leases, lease_ttl_ms())
            else
              []
            end

          runner_json = to_public_runner(updated)

          if not was_online? or rec.slots != next_slots or rec.reported_busy_slots != next_busy do
            WallyWest.Events.broadcast("runner_updated", runner_json)
          end

          {:reply,
           {:ok,
            %{
              "status" => "ok",
              "state" => updated.state,
              "cancel_leases" => cancel_leases
            }}, next_state}
        else
          {:error, reason} ->
            {:reply, {:error, reason}, state}
        end
    end
  end

  def handle_call({:touch_activity, runner_id, attrs}, _from, state) do
    case lookup_runner_for_mutation(state.table, runner_id) do
      nil ->
        {:reply, {:error, :runner_unauthorized}, state}

      rec ->
        was_online? = remote_online?(rec)
        now_ms = System.system_time(:millisecond)
        now_iso = utc_iso()

        updated = %{
          rec
          | hostname: sanitize_meta_str(field(attrs, "hostname", :hostname), 128, rec.hostname),
            oci_runtime:
              sanitize_meta_str(field(attrs, "oci_runtime", :oci_runtime), 32, rec.oci_runtime),
            version: sanitize_meta_str(field(attrs, "version", :version), 32, rec.version),
            last_seen_unix_ms: now_ms,
            last_heartbeat_iso: now_iso
        }

        next_state =
          coalesce_or_persist_heartbeat(state, runner_id, updated, now_ms, not was_online?)

        if not was_online? do
          WallyWest.Events.broadcast("runner_updated", to_public_runner(updated))
        end

        {:reply, {:ok, updated}, next_state}
    end
  end

  @impl true
  def handle_cast({:notify_lease_closed, runner_id}, state) do
    case lookup_table(state.table, {:runner, runner_id}) do
      nil ->
        {:noreply, state}

      rec ->
        updated = %{rec | reported_busy_slots: 0}
        :ets.insert(state.table, {{:runner, runner_id}, updated})
        WallyWest.Events.broadcast("runner_updated", to_public_runner(updated))
        {:noreply, state}
    end
  end

  # --- Internal Helpers ---

  defp local_runner_json do
    local_runner_json_from_override(lookup_local_override_ets())
  end

  defp local_runner_json_from_override(override) do
    state = Map.get(override, :state, "active")
    name = Map.get(override, :name) || "local"
    tags = Map.get(override, :tags) || default_local_tags()

    slots =
      if Process.whereis(WallyWest.Capacity),
        do: WallyWest.Capacity.slots(),
        else: System.schedulers_online()

    busy =
      if Process.whereis(WallyWest.Capacity),
        do: WallyWest.Capacity.inflight(),
        else: 0

    %{
      "id" => "local",
      "name" => name,
      "kind" => "embedded",
      "status" => if(state == "draining", do: "draining", else: "online"),
      "state" => state,
      "ephemeral" => false,
      "tags" => tags,
      "slots" => slots,
      "busy_slots" => busy,
      "hostname" => local_hostname(),
      "oci_runtime" => WallyWest.Sandbox.oci_runtime_name(),
      "version" => WallyWest.version(),
      "token_sha256_prefix" => nil,
      "last_heartbeat_at" => utc_iso()
    }
  end

  defp to_public_runner(rec) when is_map(rec) do
    online? = remote_online?(rec)

    status =
      cond do
        not online? -> "offline"
        rec.state == "draining" -> "draining"
        true -> "online"
      end

    live_busy =
      if online? do
        max(running_leases_count(rec.id), Map.get(rec, :reported_busy_slots, 0))
        |> min(rec.slots)
      else
        0
      end

    %{
      "id" => rec.id,
      "name" => rec.name,
      "workspace_id" => Map.get(rec, :workspace_id) || "shared",
      "kind" => "remote",
      "status" => status,
      "state" => rec.state,
      "ephemeral" => Map.get(rec, :ephemeral, false) == true,
      "tags" => rec.tags,
      "slots" => rec.slots,
      "busy_slots" => live_busy,
      "hostname" => rec.hostname,
      "oci_runtime" => rec.oci_runtime,
      "version" => rec.version,
      "token_sha256_prefix" => rec.token_sha256_prefix,
      "last_heartbeat_at" => rec.last_heartbeat_iso
    }
  end

  defp remote_online?(rec) do
    case Map.get(rec, :last_seen_unix_ms) do
      ts when is_integer(ts) ->
        now_ms = System.system_time(:millisecond)
        now_ms - ts <= runner_ttl_ms()

      _ ->
        false
    end
  end

  defp running_leases_count(runner_id) do
    WallyWest.Queue.count_running_for_runner(runner_id)
  end

  defp remote_records_source do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.list_runners()
    else
      remote_records_from_ets()
    end
  end

  defp lookup_remote_source(id) when is_binary(id) do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.get_runner(id)
    else
      lookup_remote_ets(id)
    end
  end

  defp lookup_runner_for_mutation(table, id) when is_binary(id) do
    case lookup_table(table, {:runner, id}) do
      %{} = rec ->
        rec

      nil ->
        if WallyWest.Storage.postgres?() do
          case WallyWest.Storage.Postgres.get_runner(id) do
            %{} = rec ->
              insert_runner_ets(table, rec)
              rec

            _ ->
              nil
          end
        else
          nil
        end
    end
  end

  defp lookup_local_override_source(table) do
    if WallyWest.Storage.postgres?() do
      case WallyWest.Storage.Postgres.get_local_runner_override() do
        map when is_map(map) -> map
        _ -> lookup_local_override(table)
      end
    else
      lookup_local_override(table)
    end
  end

  defp remote_records_from_ets do
    if :ets.whereis(@ets_table) != :undefined do
      :ets.select(@ets_table, [{{{:runner, :_}, :"$1"}, [], [:"$1"]}])
    else
      []
    end
  rescue
    ArgumentError -> []
  end

  defp lookup_remote_ets(id) when is_binary(id) do
    if :ets.whereis(@ets_table) != :undefined do
      case :ets.lookup(@ets_table, {:runner, id}) do
        [{{:runner, ^id}, rec}] -> rec
        _ -> nil
      end
    else
      nil
    end
  rescue
    ArgumentError -> nil
  end

  defp lookup_local_override_ets do
    if WallyWest.Storage.postgres?() do
      case WallyWest.Storage.Postgres.get_local_runner_override() do
        map when is_map(map) -> map
        _ -> lookup_local_override_ets_only()
      end
    else
      lookup_local_override_ets_only()
    end
  rescue
    _ -> lookup_local_override_ets_only()
  end

  defp lookup_local_override_ets_only do
    if :ets.whereis(@ets_table) != :undefined do
      case :ets.lookup(@ets_table, {:local_override, "local"}) do
        [{{:local_override, "local"}, map}] when is_map(map) -> map
        _ -> %{}
      end
    else
      %{}
    end
  rescue
    ArgumentError -> %{}
  end

  defp lookup_local_override(table) do
    case lookup_table(table, {:local_override, "local"}) do
      map when is_map(map) -> map
      _ -> %{}
    end
  end

  defp lookup_table(table, key) do
    case :ets.lookup(table, key) do
      [{^key, val}] -> val
      _ -> nil
    end
  end

  defp ensure_tokens_ets_table do
    case :ets.whereis(@tokens_ets_table) do
      :undefined ->
        :ets.new(@tokens_ets_table, [:named_table, :set, :public, read_concurrency: true])

      tid ->
        tid
    end
  end

  defp clear_tokens_ets_table do
    if :ets.whereis(@tokens_ets_table) != :undefined do
      :ets.delete_all_objects(@tokens_ets_table)
    end

    :ok
  end

  defp index_runner_token(%{id: id, token_sha256: hash})
       when is_binary(id) and is_binary(hash) and byte_size(hash) == 32 do
    if :ets.whereis(@tokens_ets_table) != :undefined do
      :ets.insert(@tokens_ets_table, {hash, id})
    end

    :ok
  end

  defp index_runner_token(_), do: :ok

  defp unindex_runner_token(%{token_sha256: hash})
       when is_binary(hash) and byte_size(hash) == 32 do
    if :ets.whereis(@tokens_ets_table) != :undefined do
      :ets.delete(@tokens_ets_table, hash)
    end

    :ok
  end

  defp unindex_runner_token(_), do: :ok

  defp insert_runner_ets(table, %{id: id} = rec) when is_binary(id) do
    case lookup_table(table, {:runner, id}) do
      %{} = prev when prev.token_sha256 != rec.token_sha256 -> unindex_runner_token(prev)
      _ -> :ok
    end

    :ets.insert(table, {{:runner, id}, rec})
    index_runner_token(rec)
    :ok
  end

  defp persist_entry(table, {:runner, id} = key, value) do
    insert_runner_ets(table, value)

    if WallyWest.Storage.postgres?() do
      _ = WallyWest.Storage.Postgres.put_runner(id, value)
      broadcast_runners_invalidation()
      :ok
    else
      persist_dets(key, value)
    end
  end

  defp persist_entry(table, {:local_override, "local"} = key, value) do
    :ets.insert(table, {key, value})

    if WallyWest.Storage.postgres?() do
      _ = WallyWest.Storage.Postgres.put_local_runner_override(value)
      broadcast_runners_invalidation()
      :ok
    else
      persist_dets(key, value)
    end
  end

  defp persist_dets(key, value) do
    if open_dets?() do
      case :dets.insert(@dets_table, {key, value}) do
        :ok ->
          _ = :dets.sync(@dets_table)
          enforce_permissions(store_path())
          :ok

        {:error, _reason} ->
          :ok
      end
    else
      :ok
    end
  end

  defp delete_entry(table, {:runner, id} = key, rec) do
    old = rec || lookup_table(table, key)
    unindex_runner_token(old)
    :ets.delete(table, key)

    if WallyWest.Storage.postgres?() do
      _ = WallyWest.Storage.Postgres.delete_runner(id)
      broadcast_runners_invalidation()
    else
      if open_dets?() do
        _ = :dets.delete(@dets_table, key)
        _ = :dets.sync(@dets_table)
        enforce_permissions(store_path())
      end
    end

    :ok
  end

  defp drop_runner_tracking(state, runner_id) do
    next_dirty = MapSet.delete(state.dirty_heartbeats, runner_id)
    next_pg = Map.delete(state.last_pg_sync_ms, runner_id)

    if MapSet.size(next_dirty) == 0 do
      cancel_heartbeat_flush_timer(%{
        state
        | dirty_heartbeats: next_dirty,
          last_pg_sync_ms: next_pg
      })
    else
      %{state | dirty_heartbeats: next_dirty, last_pg_sync_ms: next_pg}
    end
  end

  defp coalesce_or_persist_heartbeat(state, runner_id, updated, now_ms, force_sync?) do
    insert_runner_ets(state.table, updated)

    if WallyWest.Storage.postgres?() do
      last_sync = Map.get(state.last_pg_sync_ms, runner_id, 0)

      if force_sync? or now_ms - last_sync >= @default_pg_heartbeat_sync_ms do
        _ = WallyWest.Storage.Postgres.put_runner(runner_id, updated)
        next_dirty = MapSet.delete(state.dirty_heartbeats, runner_id)
        next_pg = Map.put(state.last_pg_sync_ms, runner_id, now_ms)
        %{state | dirty_heartbeats: next_dirty, last_pg_sync_ms: next_pg}
      else
        next_dirty = MapSet.put(state.dirty_heartbeats, runner_id)
        timer = ensure_heartbeat_flush_timer(state.flush_timer)
        %{state | dirty_heartbeats: next_dirty, flush_timer: timer}
      end
    else
      if force_sync? do
        persist_dets({:runner, runner_id}, updated)
        next_dirty = MapSet.delete(state.dirty_heartbeats, runner_id)
        %{state | dirty_heartbeats: next_dirty}
      else
        next_dirty = MapSet.put(state.dirty_heartbeats, runner_id)
        timer = ensure_heartbeat_flush_timer(state.flush_timer)
        %{state | dirty_heartbeats: next_dirty, flush_timer: timer}
      end
    end
  end

  defp ensure_heartbeat_flush_timer(nil) do
    Process.send_after(self(), :flush_heartbeats, heartbeat_flush_ms())
  end

  defp ensure_heartbeat_flush_timer(ref) when is_reference(ref), do: ref

  defp cancel_heartbeat_flush_timer(state) do
    if is_reference(state.flush_timer) do
      _ = Process.cancel_timer(state.flush_timer)
    end

    drain_heartbeat_flush_messages()
    %{state | flush_timer: nil}
  end

  defp drain_heartbeat_flush_messages do
    receive do
      :flush_heartbeats -> drain_heartbeat_flush_messages()
    after
      0 -> :ok
    end
  end

  defp flush_dirty_heartbeats_sync(state) do
    state = cancel_heartbeat_flush_timer(state)

    if MapSet.size(state.dirty_heartbeats) == 0 do
      state
    else
      rows =
        Enum.flat_map(state.dirty_heartbeats, fn runner_id ->
          case lookup_table(state.table, {:runner, runner_id}) do
            %{} = rec -> [{{:runner, runner_id}, rec}]
            _ -> []
          end
        end)

      if WallyWest.Storage.postgres?() do
        now_ms = System.system_time(:millisecond)

        next_pg =
          Enum.reduce(rows, state.last_pg_sync_ms, fn {{:runner, id}, rec}, acc ->
            _ = WallyWest.Storage.Postgres.put_runner(id, rec)
            Map.put(acc, id, now_ms)
          end)

        %{state | dirty_heartbeats: MapSet.new(), last_pg_sync_ms: next_pg}
      else
        if rows != [] and open_dets?() do
          case :dets.insert(@dets_table, rows) do
            :ok ->
              _ = :dets.sync(@dets_table)
              enforce_permissions(store_path())

            {:error, _} ->
              :ok
          end
        end

        %{state | dirty_heartbeats: MapSet.new()}
      end
    end
  end

  defp load_postgres_into_ets(table) do
    Enum.each(WallyWest.Storage.Postgres.list_runners(), fn rec ->
      if is_map(rec) and is_binary(Map.get(rec, :id)) do
        insert_runner_ets(table, rec)
      end
    end)

    case WallyWest.Storage.Postgres.get_local_runner_override() do
      override when is_map(override) ->
        :ets.insert(table, {{:local_override, "local"}, override})

      _ ->
        :ok
    end

    :ok
  end

  defp broadcast_runners_invalidation do
    if Code.ensure_loaded?(WallyWest.PubSub) and
         function_exported?(WallyWest.PubSub, :broadcast_invalidation, 1) do
      _ = WallyWest.PubSub.broadcast_invalidation(:runners)
    end

    :ok
  end

  defp dets_enabled? do
    path = store_path()
    is_binary(path) and path != ""
  end

  defp normalize_runner_workspace(attrs) when is_map(attrs) do
    case Map.get(attrs, "workspace_id", Map.get(attrs, :workspace_id)) do
      val when is_binary(val) ->
        trimmed = String.trim(val)

        cond do
          trimmed in ["", "shared", "*"] ->
            "shared"

          match?({:ok, _}, WallyWest.Workspaces.validate_workspace_id(trimmed)) ->
            trimmed

          true ->
            "shared"
        end

      _ ->
        "shared"
    end
  end

  defp open_dets do
    case store_path() do
      path when is_binary(path) and path != "" ->
        case File.mkdir_p(Path.dirname(path)) do
          :ok ->
            enforce_permissions(path)

            case :dets.open_file(@dets_table, [
                   {:file, String.to_charlist(path)},
                   {:type, :set},
                   {:repair, true}
                 ]) do
              {:ok, _} ->
                enforce_permissions(path)
                :ok

              {:error, reason} ->
                {:error, reason}
            end

          {:error, reason} ->
            {:error, reason}
        end

      _ ->
        :disabled
    end
  end

  defp close_dets do
    if open_dets?() do
      _ = :dets.sync(@dets_table)
      _ = :dets.close(@dets_table)
    end

    :ok
  end

  defp open_dets? do
    is_binary(store_path()) and store_path() != "" and :dets.info(@dets_table) != :undefined
  end

  defp load_dets_into_ets(table, true) do
    if open_dets?() do
      :dets.foldl(
        fn
          {{:runner, id}, rec}, :ok when is_binary(id) and is_map(rec) ->
            insert_runner_ets(table, Map.put(rec, :id, id))
            :ok

          {{:local_override, "local"}, rec}, :ok when is_map(rec) ->
            :ets.insert(table, {{:local_override, "local"}, rec})
            :ok

          _, :ok ->
            :ok
        end,
        :ok,
        @dets_table
      )
    end

    :ok
  end

  defp load_dets_into_ets(_table, false), do: :ok

  defp enforce_permissions(file_path) when is_binary(file_path) do
    if File.exists?(file_path) do
      _ = File.chmod(file_path, 0o600)
    end

    :ok
  end

  defp enforce_permissions(_), do: :ok

  defp validate_runner_name(name) when is_binary(name) do
    cleaned =
      name
      |> String.replace(~r/[\r\n\x00]+/, " ")
      |> String.trim()

    if cleaned != "" and String.length(cleaned) <= 80 do
      {:ok, cleaned}
    else
      {:error, :unprocessable}
    end
  end

  defp validate_runner_name(_), do: {:error, :unprocessable}

  defp optional_runner_name(attrs, current) do
    if has_field?(attrs, "name", :name) do
      validate_runner_name(field(attrs, "name", :name))
    else
      {:ok, current}
    end
  end

  defp optional_runner_tags(attrs, current) do
    if has_field?(attrs, "tags", :tags) do
      WallyWest.Contract.parse_runs_on(field(attrs, "tags", :tags))
    else
      {:ok, current}
    end
  end

  defp optional_runner_state(attrs, current) do
    if has_field?(attrs, "state", :state) do
      case field(attrs, "state", :state) do
        s when s in ["active", "draining"] -> {:ok, s}
        _ -> {:error, :unprocessable}
      end
    else
      {:ok, current}
    end
  end

  defp validate_slots(nil, default), do: {:ok, default}

  defp validate_slots(n, _default) when is_integer(n) and n >= 1 and n <= @max_slots,
    do: {:ok, n}

  defp validate_slots(_, _default), do: {:error, :unprocessable}

  defp optional_heartbeat_slots(attrs, current) do
    if has_field?(attrs, "slots", :slots) do
      case field(attrs, "slots", :slots) do
        nil -> {:ok, current}
        n when is_integer(n) and n >= 1 and n <= @max_slots -> {:ok, n}
        _ -> {:error, :unprocessable}
      end
    else
      {:ok, current}
    end
  end

  defp optional_heartbeat_busy(attrs, current) do
    if has_field?(attrs, "busy_slots", :busy_slots) do
      case field(attrs, "busy_slots", :busy_slots) do
        nil -> {:ok, current}
        n when is_integer(n) and n >= 0 and n <= @max_slots -> {:ok, n}
        _ -> {:error, :unprocessable}
      end
    else
      {:ok, current}
    end
  end

  defp optional_active_leases(attrs) do
    if has_field?(attrs, "active_leases", :active_leases) do
      case field(attrs, "active_leases", :active_leases) do
        nil ->
          {:ok, []}

        list when is_list(list) and length(list) <= 128 ->
          if Enum.all?(list, &(is_binary(&1) and byte_size(&1) in 1..128)) do
            {:ok, list}
          else
            {:error, :unprocessable}
          end

        _ ->
          {:error, :unprocessable}
      end
    else
      {:ok, []}
    end
  end

  defp sanitize_meta_str(nil, _max, fallback), do: fallback

  defp sanitize_meta_str(val, max_chars, fallback) when is_binary(val) do
    cleaned =
      val
      |> String.replace(~r/[\r\n\x00]+/, "")
      |> String.trim()
      |> String.slice(0, max_chars)

    if cleaned == "", do: fallback, else: cleaned
  end

  defp sanitize_meta_str(_, _max, fallback), do: fallback

  defp has_field?(map, str_k, atom_k) do
    Map.has_key?(map, str_k) or Map.has_key?(map, atom_k)
  end

  defp field(map, str_k, atom_k) do
    cond do
      Map.has_key?(map, str_k) -> Map.get(map, str_k)
      Map.has_key?(map, atom_k) -> Map.get(map, atom_k)
      true -> nil
    end
  end

  defp arch_tag do
    raw =
      :erlang.system_info(:system_architecture)
      |> List.to_string()
      |> String.downcase()

    cond do
      String.contains?(raw, "aarch64") or String.contains?(raw, "arm64") -> "arm64"
      String.contains?(raw, "x86_64") or String.contains?(raw, "amd64") -> "x86_64"
      String.contains?(raw, "arm") -> "arm"
      true -> "cpu"
    end
  end

  defp os_tag do
    case :os.type() do
      {:unix, :linux} -> "linux"
      {:unix, :darwin} -> "macos"
      {:unix, :freebsd} -> "freebsd"
      {:win32, _} -> "windows"
      _ -> "unix"
    end
  end

  def parse_env_tags do
    raw =
      Application.get_env(:wally_west, :runner_tags) ||
        System.get_env("WALLY_RUNNER_TAGS")

    case raw do
      val when is_binary(val) ->
        candidates =
          val
          |> String.split(",")
          |> Enum.map(&String.downcase(String.trim(&1)))
          |> Enum.reject(&(&1 == ""))

        case WallyWest.Contract.parse_runs_on(candidates) do
          {:ok, valid} -> valid
          _ -> []
        end

      list when is_list(list) ->
        case WallyWest.Contract.parse_runs_on(list) do
          {:ok, valid} -> valid
          _ -> []
        end

      _ ->
        []
    end
  end

  defp utc_iso do
    DateTime.utc_now()
    |> DateTime.truncate(:second)
    |> DateTime.to_iso8601()
  end
end
