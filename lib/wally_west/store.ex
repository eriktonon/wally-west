defmodule WallyWest.Store do
  @moduledoc """
  Persistência incremental em DETS da fila viva em ETS.
  Grava apenas os objetos alterados (`put` / `put_many` / `delete` / `delete_many`),
  mantém contadores atômicos lock-free (`:atomics`) para auditoria de I/O e suporta
  snapshot/restore atômicos com pré-validação read-only.
  """

  require Logger

  @table :wally_west_dets
  @counters_key {:wally_west, :store_counters}

  def table_name, do: @table

  def enabled?, do: is_binary(path()) and path() != ""

  def healthy?, do: not enabled?() or open_table?()

  def path, do: Application.get_env(:wally_west, :store_path)

  def open do
    if enabled?() do
      file_path = path()

      case File.mkdir_p(Path.dirname(file_path)) do
        :ok ->
          enforce_permissions(file_path)

          case :dets.open_file(@table, [
                 {:file, String.to_charlist(file_path)},
                 {:type, :set},
                 {:repair, true}
               ]) do
            {:ok, _} ->
              enforce_permissions(file_path)
              :ok

            {:error, reason} ->
              {:error, reason}
          end

        {:error, reason} ->
          {:error, reason}
      end
    else
      :disabled
    end
  end

  def close do
    if open_table?() do
      _ = :dets.sync(@table)
      _ = :dets.close(@table)
    end

    :ok
  end

  def put(key, value) do
    if open_table?() do
      case :dets.insert(@table, {key, value}) do
        :ok ->
          :atomics.add(counters_ref(), 1, 1)
          :telemetry.execute([:wally_west, :store, :write], %{objects: 1}, %{op: :put})
          :ok

        {:error, reason} ->
          Logger.error("store dets put failed: #{inspect(reason)}")
          {:error, reason}
      end
    else
      :ok
    end
  end

  def put_many([]), do: :ok

  def put_many(rows) when is_list(rows) do
    if open_table?() do
      count = length(rows)

      case :dets.insert(@table, rows) do
        :ok ->
          :atomics.add(counters_ref(), 1, count)
          :telemetry.execute([:wally_west, :store, :write], %{objects: count}, %{op: :put_many})
          :ok

        {:error, reason} ->
          Logger.error("store dets put_many failed: #{inspect(reason)}")
          {:error, reason}
      end
    else
      :ok
    end
  end

  def delete(key) do
    if open_table?() do
      case :dets.delete(@table, key) do
        :ok ->
          :atomics.add(counters_ref(), 2, 1)
          :telemetry.execute([:wally_west, :store, :delete], %{objects: 1}, %{op: :delete})
          :ok

        {:error, reason} ->
          Logger.error("store dets delete failed: #{inspect(reason)}")
          {:error, reason}
      end
    else
      :ok
    end
  end

  def delete_many([]), do: :ok

  def delete_many(keys) when is_list(keys) do
    if open_table?() do
      count = length(keys)

      Enum.each(keys, fn key ->
        case :dets.delete(@table, key) do
          :ok -> :ok
          {:error, reason} -> Logger.error("store dets delete_many failed: #{inspect(reason)}")
        end
      end)

      :atomics.add(counters_ref(), 2, count)
      :telemetry.execute([:wally_west, :store, :delete], %{objects: count}, %{op: :delete_many})
    end

    :ok
  end

  def sync do
    if open_table?() do
      case :dets.sync(@table) do
        :ok ->
          :atomics.add(counters_ref(), 3, 1)
          enforce_permissions(path())
          :ok

        {:error, reason} ->
          Logger.error("store dets sync failed: #{inspect(reason)}")
          {:error, reason}
      end
    else
      :ok
    end
  end

  def clear do
    if open_table?() do
      _ = :dets.delete_all_objects(@table)
      _ = :dets.insert(@table, {{:meta, :schema_version}, 1})
      _ = :dets.sync(@table)
      enforce_permissions(path())
    end

    :ok
  end

  def load do
    if open_table?(), do: :dets.foldl(fn row, acc -> [row | acc] end, [], @table), else: []
  end

  def lookup_raw(key) do
    if open_table?() do
      case :dets.lookup(@table, key) do
        [{^key, value}] -> {:ok, value}
        [] -> :error
      end
    else
      :error
    end
  end

  def snapshot(dest_path) when is_binary(dest_path) and dest_path != "" do
    if open_table?() do
      _ = :dets.sync(@table)

      with :ok <- File.mkdir_p(Path.dirname(dest_path)) do
        tmp = sibling_tmp(dest_path, "snap")

        try do
          File.cp!(path(), tmp)
          File.chmod!(tmp, 0o600)
          File.rename!(tmp, dest_path)
          {:ok, dest_path}
        rescue
          error ->
            _ = File.rm_rf(tmp)
            {:error, Exception.message(error)}
        end
      end
    else
      {:error, :store_not_open}
    end
  end

  def snapshot(_), do: {:error, :invalid_path}

  def restore(src_path) when is_binary(src_path) do
    cond do
      not File.regular?(src_path) ->
        {:error, :enoent}

      not enabled?() ->
        {:error, :store_disabled}

      true ->
        dest = path()
        File.mkdir_p!(Path.dirname(dest))
        tmp = sibling_tmp(dest, "restore")

        try do
          File.cp!(src_path, tmp)
          File.chmod!(tmp, 0o600)

          case validate_dets_file(tmp) do
            :ok ->
              close()
              File.rename!(tmp, dest)
              enforce_permissions(dest)
              open()

            {:error, _} = err ->
              _ = File.rm_rf(tmp)
              err
          end
        rescue
          error ->
            _ = File.rm_rf(tmp)
            {:error, Exception.message(error)}
        end
    end
  end

  def restore(_), do: {:error, :enoent}

  def stats do
    ref = counters_ref()

    %{
      objects_written: :atomics.get(ref, 1),
      objects_deleted: :atomics.get(ref, 2),
      sync_calls: :atomics.get(ref, 3)
    }
  end

  def reset_stats do
    ref = counters_ref()
    :atomics.put(ref, 1, 0)
    :atomics.put(ref, 2, 0)
    :atomics.put(ref, 3, 0)
    :ok
  end

  defp validate_dets_file(file_path) do
    temp_ref = make_ref()
    charlist = String.to_charlist(file_path)

    case :dets.open_file(temp_ref, [{:file, charlist}, {:type, :set}, {:access, :read}]) do
      {:ok, ^temp_ref} ->
        meta_check =
          case :dets.lookup(temp_ref, {:meta, :schema_version}) do
            [{{:meta, :schema_version}, v}] when is_integer(v) and v > 1 ->
              {:error, {:unsupported_schema_version, v}}

            _ ->
              :ok
          end

        _ = :dets.close(temp_ref)
        meta_check

      {:error, reason} ->
        {:error, {:invalid_dets, reason}}
    end
  end

  defp sibling_tmp(target_path, tag) do
    "#{target_path}.#{tag}.tmp.#{System.unique_integer([:positive])}"
  end

  defp counters_ref do
    case :persistent_term.get(@counters_key, nil) do
      nil ->
        ref = :atomics.new(3, signed: false)
        :persistent_term.put(@counters_key, ref)
        ref

      ref ->
        ref
    end
  end

  defp open_table? do
    enabled?() and :dets.info(@table) != :undefined
  end

  defp enforce_permissions(file_path) when is_binary(file_path) do
    dir = Path.dirname(file_path)
    expanded_dir = Path.expand(dir)

    shared_roots = [
      "/",
      "/tmp",
      "/var/tmp",
      Path.expand(System.tmp_dir!()),
      Path.expand(WallyWest.Sandbox.work_dir())
    ]

    if expanded_dir not in shared_roots and File.dir?(dir) do
      _ = File.chmod(dir, 0o700)
    end

    if File.exists?(file_path) do
      _ = File.chmod(file_path, 0o600)
    end

    :ok
  end
end
