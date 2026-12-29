defmodule WallyWest.Cache do
  @moduledoc """
  Cache de step por lockfile com isolamento por escopo de branch.

  A chave é o SHA-256 dos `key_files` com delimitadores explícitos de tamanho
  (`<<byte_size(rel)::32, rel::binary, 0, file_size::64, conteudo::binary>>`)
  seguido de `<<0, pipeline_id::binary>>`. As entradas residem em
  `<WALLY_CACHE_DIR>/<pipeline_id>/<escopo_hash>/`.

  `restore/4` tenta primeiro a branch exata do run e, em caso de miss, consulta em
  modo somente-leitura os fallbacks `"main"`, `"master"` e `:default`. Runs de
  `merge_request` nunca gravam cache. Antes de qualquer escrita no destino, todos
  os segmentos existentes são validados via `File.lstat/1` (fail-closed contra symlinks
  pré-existentes ou tipos incompatíveis).
  """

  @default_max_bytes 2 * 1024 * 1024 * 1024
  @marker ".wally-ready"
  @max_depth 256
  @entry_name_regex ~r/\A(?:b-[0-9a-f]{32}-)?[0-9a-f]{64}\z/

  def base_dir do
    case Application.get_env(:wally_west, :cache_dir) do
      dir when is_binary(dir) and dir != "" ->
        dir

      _ ->
        Path.join(data_dir(), "cache")
    end
  end

  def max_bytes do
    case Application.get_env(:wally_west, :cache_max_bytes) do
      bytes when is_integer(bytes) and bytes > 0 -> bytes
      _ -> @default_max_bytes
    end
  end

  def restore(step, workdir, pipeline_id, opts \\ [])

  def restore(step, workdir, pipeline_id, opts) when is_map(step) and is_list(opts) do
    case cache_spec(step) do
      nil ->
        :skip

      spec ->
        scope = normalize_branch_scope(Keyword.get(opts, :branch))
        with_lock(fn -> do_restore(spec, workdir, pipeline_id, scope) end)
    end
  end

  def restore(_, _, _, _), do: :skip

  def save(step, workdir, pipeline_id, opts \\ [])

  def save(step, workdir, pipeline_id, opts) when is_map(step) and is_list(opts) do
    if Keyword.get(opts, :event) == "merge_request" do
      :skip
    else
      case cache_spec(step) do
        nil ->
          :skip

        spec ->
          scope = normalize_branch_scope(Keyword.get(opts, :branch))
          with_lock(fn -> do_save(spec, workdir, pipeline_id, scope) end)
      end
    end
  end

  def save(_, _, _, _), do: :skip

  def key_digest(workdir, key_files, pipeline_id)
      when is_binary(workdir) and is_list(key_files) and is_binary(pipeline_id) do
    hash_key(workdir, key_files, pipeline_id)
  end

  defp cache_spec(%{cache: %{key_files: key_files, paths: paths}})
       when is_list(key_files) and is_list(paths) and key_files != [] and paths != [] do
    %{key_files: key_files, paths: paths}
  end

  defp cache_spec(_), do: nil

  defp normalize_branch_scope(nil), do: :default

  defp normalize_branch_scope(branch) when is_binary(branch) do
    cleaned =
      branch
      |> String.trim()
      |> String.replace_prefix("refs/heads/", "")
      |> String.trim()

    if cleaned == "" do
      :default
    else
      {:branch, cleaned}
    end
  end

  defp normalize_branch_scope(_), do: :default

  defp do_restore(_spec, _workdir, pipeline_id, _scope)
       when not is_binary(pipeline_id) or pipeline_id == "" do
    WallyWest.Metrics.inc_cache(:miss)
    {:miss, :no_pipeline}
  end

  defp do_restore(spec, workdir, pipeline_id, scope) do
    cond do
      not WallyWest.Artifacts.safe_segment?(pipeline_id) ->
        WallyWest.Metrics.inc_cache(:miss)
        {:miss, :no_pipeline}

      not is_binary(workdir) ->
        WallyWest.Metrics.inc_cache(:miss)
        {:miss, :absent_key}

      not directory_no_symlink?(workdir) ->
        {:error, :symlink_escape}

      true ->
        restore_ready(spec, workdir, pipeline_id, scope)
    end
  end

  defp restore_ready(spec, workdir, pipeline_id, scope) do
    case hash_key(workdir, spec.key_files, pipeline_id) do
      {:error, :symlink_escape} ->
        {:error, :symlink_escape}

      :miss ->
        WallyWest.Metrics.inc_cache(:miss)
        {:miss, :absent_key}

      {:ok, hash} ->
        primary_entry = entry_dir(pipeline_id, scope, hash)

        case try_restore_entry(primary_entry, spec, workdir) do
          :hit ->
            WallyWest.Metrics.inc_cache(:hit)
            {:hit, hash}

          {:error, :symlink_escape} ->
            {:error, :symlink_escape}

          :miss ->
            fallbacks =
              [{:branch, "main"}, {:branch, "master"}, :default]
              |> Enum.reject(&(&1 == scope))

            restore_fallbacks(fallbacks, spec, workdir, pipeline_id, hash)
        end
    end
  end

  defp restore_fallbacks([], _spec, _workdir, _pipeline_id, _hash) do
    WallyWest.Metrics.inc_cache(:miss)
    {:miss, :absent_entry}
  end

  defp restore_fallbacks([fb_scope | rest], spec, workdir, pipeline_id, hash) do
    fb_entry = entry_dir(pipeline_id, fb_scope, hash)

    case try_restore_entry(fb_entry, spec, workdir) do
      :hit ->
        WallyWest.Metrics.inc_cache(:hit)
        {:hit_fallback, hash}

      {:error, :symlink_escape} ->
        {:error, :symlink_escape}

      :miss ->
        restore_fallbacks(rest, spec, workdir, pipeline_id, hash)
    end
  end

  defp try_restore_entry(entry, spec, workdir) do
    if ready?(entry) do
      case copy_paths(entry, workdir, spec.paths, entry, workdir) do
        :ok ->
          _ = File.touch(entry)
          :hit

        :empty ->
          :miss

        {:error, :symlink_escape} ->
          {:error, :symlink_escape}

        {:error, _} ->
          :miss
      end
    else
      :miss
    end
  end

  defp do_save(_spec, _workdir, pipeline_id, _scope)
       when not is_binary(pipeline_id) or pipeline_id == "" do
    :miss
  end

  defp do_save(spec, workdir, pipeline_id, scope) do
    cond do
      not WallyWest.Artifacts.safe_segment?(pipeline_id) ->
        :miss

      not is_binary(workdir) ->
        :miss

      not directory_no_symlink?(workdir) ->
        {:error, :symlink_escape}

      true ->
        save_ready(spec, workdir, pipeline_id, scope)
    end
  end

  defp save_ready(spec, workdir, pipeline_id, scope) do
    case hash_key(workdir, spec.key_files, pipeline_id) do
      {:error, :symlink_escape} ->
        {:error, :symlink_escape}

      :miss ->
        :miss

      {:ok, hash} ->
        entry = entry_dir(pipeline_id, scope, hash)
        staging = entry <> ".tmp"

        case ensure_safe_cache_staging(staging) do
          {:error, :symlink_escape} ->
            {:error, :symlink_escape}

          :ok ->
            case copy_paths(workdir, staging, spec.paths, workdir, staging) do
              {:error, :symlink_escape} ->
                _ = File.rm_rf(staging)
                {:error, :symlink_escape}

              {:error, _} ->
                _ = File.rm_rf(staging)
                :miss

              :empty ->
                _ = File.rm_rf(staging)
                :miss

              :ok ->
                File.write!(Path.join(staging, @marker), "ok")
                _ = File.rm_rf(entry)
                File.rename!(staging, entry)
                sweep_stray(Path.dirname(entry))

                case enforce_cap(entry) do
                  :dropped -> :dropped
                  :ok -> :ok
                end
            end
        end
    end
  end

  defp ensure_safe_cache_staging(staging) do
    pipe_dir = Path.dirname(staging)
    root_dir = Path.dirname(pipe_dir)

    with :ok <- ensure_dir_not_symlink(root_dir),
         :ok <- ensure_dir_not_symlink(pipe_dir) do
      case File.lstat(staging) do
        {:ok, %File.Stat{type: :symlink}} ->
          {:error, :symlink_escape}

        _ ->
          _ = File.rm_rf(staging)

          case File.mkdir(staging) do
            :ok -> :ok
            {:error, _} -> {:error, :symlink_escape}
          end
      end
    end
  end

  defp ensure_dir_not_symlink(path) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :directory}} ->
        :ok

      {:ok, %File.Stat{type: :symlink}} ->
        {:error, :symlink_escape}

      {:ok, _} ->
        {:error, :symlink_escape}

      {:error, :enoent} ->
        File.mkdir_p!(path)
        if directory_no_symlink?(path), do: :ok, else: {:error, :symlink_escape}

      {:error, _} ->
        {:error, :symlink_escape}
    end
  end

  defp hash_key(workdir, key_files, pipeline_id) do
    case Enum.reduce_while(key_files, :crypto.hash_init(:sha256), fn relative, ctx ->
           case read_key(workdir, relative, ctx) do
             {:cont, next} -> {:cont, next}
             other -> {:halt, other}
           end
         end) do
      :miss ->
        :miss

      {:error, :symlink_escape} ->
        {:error, :symlink_escape}

      ctx ->
        digest =
          ctx
          |> :crypto.hash_update(<<0>> <> pipeline_id)
          |> :crypto.hash_final()
          |> Base.encode16(case: :lower)

        {:ok, digest}
    end
  end

  defp read_key(workdir, relative, ctx) when is_binary(relative) do
    clean_rel = String.trim(relative)

    case WallyWest.Artifacts.classify_workspace_path(workdir, clean_rel) do
      {:ok, :regular, path} ->
        case File.lstat(path) do
          {:ok, %File.Stat{type: :regular, size: file_size}}
          when is_integer(file_size) and file_size >= 0 ->
            header = <<byte_size(clean_rel)::32, clean_rel::binary, 0, file_size::64>>
            next_ctx = ctx |> :crypto.hash_update(header) |> hash_file(path)
            {:cont, next_ctx}

          _ ->
            {:error, :symlink_escape}
        end

      {:ok, :missing, _} ->
        :miss

      {:ok, :symlink, _} ->
        {:error, :symlink_escape}

      :escape ->
        {:error, :symlink_escape}

      _ ->
        :miss
    end
  end

  defp read_key(_, _, _), do: :miss

  defp hash_file(ctx, path) do
    path
    |> File.stream!(65_536, [])
    |> Enum.reduce(ctx, fn chunk, acc -> :crypto.hash_update(acc, chunk) end)
  end

  defp copy_paths(src_root, dst_root, paths, src_bound, dst_bound) do
    with :ok <- preflight_paths(src_root, dst_root, paths, src_bound, dst_bound) do
      Enum.reduce_while(paths, :empty, fn relative, acc ->
        case copy_declared(src_root, dst_root, relative, src_bound, dst_bound) do
          :skip ->
            {:cont, acc}

          :ok ->
            {:cont, :ok}

          {:error, reason} ->
            {:halt, {:error, reason}}
        end
      end)
    end
  end

  defp preflight_paths(src_root, dst_root, paths, src_bound, dst_bound) do
    if directory_no_symlink?(src_bound) and directory_no_symlink?(dst_bound) do
      Enum.reduce_while(paths, :ok, fn relative, :ok ->
        case preflight_declared(src_root, dst_root, relative, src_bound, dst_bound) do
          :ok -> {:cont, :ok}
          {:error, _} = err -> {:halt, err}
        end
      end)
    else
      {:error, :symlink_escape}
    end
  end

  defp preflight_declared(src_root, dst_root, relative, src_bound, dst_bound) do
    case WallyWest.Artifacts.classify_workspace_path(src_root, relative) do
      {:ok, :missing, _} ->
        dest = Path.join(dst_root, String.trim(relative))

        if WallyWest.Artifacts.inside_root?(dest, dst_bound) do
          case preflight_dest_segments(dst_bound, dest, :any_or_missing) do
            :ok -> :ok
            {:error, _} = err -> err
          end
        else
          {:error, :symlink_escape}
        end

      {:ok, :symlink, _} ->
        {:error, :symlink_escape}

      :escape ->
        {:error, :symlink_escape}

      {:ok, :regular, _source} ->
        dest = Path.join(dst_root, String.trim(relative))
        preflight_dest_segments(dst_bound, dest, :regular)

      {:ok, :directory, source} ->
        dest = Path.join(dst_root, String.trim(relative))

        with :ok <- preflight_dest_segments(dst_bound, dest, :directory) do
          preflight_tree(source, dest, src_bound, dst_bound, 0)
        end

      _ ->
        {:error, :symlink_escape}
    end
  end

  defp preflight_tree(_source, _dest, _src_bound, _dst_bound, depth) when depth > @max_depth do
    {:error, :too_deep}
  end

  defp preflight_tree(source, dest, src_bound, dst_bound, depth) do
    case File.ls(source) do
      {:ok, entries} ->
        Enum.reduce_while(entries, :ok, fn entry, :ok ->
          if unsafe_entry?(entry) do
            {:halt, {:error, :symlink_escape}}
          else
            src_item = Path.join(source, entry)
            dst_item = Path.join(dest, entry)

            case File.lstat(src_item) do
              {:ok, %File.Stat{type: :regular}} ->
                case preflight_dest_segments(dst_bound, dst_item, :regular) do
                  :ok -> {:cont, :ok}
                  err -> {:halt, err}
                end

              {:ok, %File.Stat{type: :directory}} ->
                with :ok <- preflight_dest_segments(dst_bound, dst_item, :directory),
                     :ok <- preflight_tree(src_item, dst_item, src_bound, dst_bound, depth + 1) do
                  {:cont, :ok}
                else
                  err -> {:halt, err}
                end

              {:ok, %File.Stat{type: :symlink}} ->
                with :ok <- preflight_relink(src_item, dst_item, src_bound, dst_bound) do
                  {:cont, :ok}
                else
                  err -> {:halt, err}
                end

              _ ->
                {:cont, :ok}
            end
          end
        end)

      _ ->
        {:error, :symlink_escape}
    end
  end

  defp preflight_relink(src_item, dst_item, src_bound, dst_bound) do
    with {:ok, target} <- File.read_link(src_item),
         true <- is_binary(target) and Path.type(target) == :relative,
         true <- not String.contains?(target, <<0>>),
         src_dest <- Path.expand(target, Path.dirname(src_item)),
         dst_dest <- Path.expand(target, Path.dirname(dst_item)),
         true <- WallyWest.Artifacts.inside_root?(src_dest, src_bound),
         true <- WallyWest.Artifacts.inside_root?(dst_dest, dst_bound),
         :ok <- preflight_dest_segments(dst_bound, dst_item, :relink) do
      :ok
    else
      _ -> {:error, :symlink_escape}
    end
  end

  defp preflight_dest_segments(dst_bound, dst_path, leaf_expectation)
       when is_binary(dst_bound) and is_binary(dst_path) do
    expanded_bound = Path.expand(dst_bound)
    expanded_target = Path.expand(dst_path)

    cond do
      not directory_no_symlink?(expanded_bound) ->
        {:error, :symlink_escape}

      not String.starts_with?(expanded_target, expanded_bound <> "/") ->
        {:error, :symlink_escape}

      true ->
        segments =
          expanded_target
          |> Path.relative_to(expanded_bound)
          |> Path.split()

        if segments == [] or Enum.any?(segments, &(&1 in ["", ".", ".."])) do
          {:error, :symlink_escape}
        else
          walk_dest_lstat(expanded_bound, segments, leaf_expectation)
        end
    end
  end

  defp walk_dest_lstat(curr, [leaf], leaf_expectation) do
    target = Path.join(curr, leaf)

    case {leaf_expectation, File.lstat(target)} do
      {_, {:error, :enoent}} ->
        :ok

      {_, {:ok, %File.Stat{type: :symlink}}} ->
        {:error, :symlink_escape}

      {:any_or_missing, {:ok, %File.Stat{type: type}}} when type in [:regular, :directory] ->
        :ok

      {:regular, {:ok, %File.Stat{type: :regular}}} ->
        :ok

      {:directory, {:ok, %File.Stat{type: :directory}}} ->
        :ok

      {:relink, _} ->
        {:error, :symlink_escape}

      _ ->
        {:error, :symlink_escape}
    end
  end

  defp walk_dest_lstat(curr, [dir_seg | rest], leaf_expectation) do
    next = Path.join(curr, dir_seg)

    case File.lstat(next) do
      {:ok, %File.Stat{type: :directory}} ->
        walk_dest_lstat(next, rest, leaf_expectation)

      {:error, :enoent} ->
        :ok

      {:ok, %File.Stat{type: :symlink}} ->
        {:error, :symlink_escape}

      _ ->
        {:error, :symlink_escape}
    end
  end

  defp ensure_safe_dest_dir(dst_bound, target_dir) do
    expanded_bound = Path.expand(dst_bound)
    expanded_dir = Path.expand(target_dir)

    cond do
      not directory_no_symlink?(expanded_bound) ->
        {:error, :symlink_escape}

      expanded_dir == expanded_bound ->
        :ok

      not String.starts_with?(expanded_dir, expanded_bound <> "/") ->
        {:error, :symlink_escape}

      true ->
        segments =
          expanded_dir
          |> Path.relative_to(expanded_bound)
          |> Path.split()

        if segments == [] or Enum.any?(segments, &(&1 in ["", ".", ".."])) do
          {:error, :symlink_escape}
        else
          mkdir_verified_segments(expanded_bound, segments)
        end
    end
  end

  defp mkdir_verified_segments(_curr, []), do: :ok

  defp mkdir_verified_segments(curr, [seg | rest]) do
    next = Path.join(curr, seg)

    case File.lstat(next) do
      {:ok, %File.Stat{type: :directory}} ->
        mkdir_verified_segments(next, rest)

      {:error, :enoent} ->
        case File.mkdir(next) do
          :ok -> mkdir_verified_segments(next, rest)
          {:error, _} -> {:error, :symlink_escape}
        end

      _ ->
        {:error, :symlink_escape}
    end
  end

  defp copy_declared(src_root, dst_root, relative, src_bound, dst_bound) do
    clean_rel = String.trim(relative)

    case WallyWest.Artifacts.classify_workspace_path(src_root, clean_rel) do
      {:ok, :missing, _} ->
        :skip

      {:ok, :symlink, _} ->
        {:error, :symlink_escape}

      :escape ->
        {:error, :symlink_escape}

      {:ok, :regular, source} ->
        dest = Path.join(dst_root, clean_rel)

        with :ok <- preflight_dest_segments(dst_bound, dest, :regular),
             :ok <- ensure_safe_dest_dir(dst_bound, Path.dirname(dest)) do
          File.cp!(source, dest)
          :ok
        end

      {:ok, :directory, source} ->
        dest = Path.join(dst_root, clean_rel)

        with :ok <- preflight_dest_segments(dst_bound, dest, :directory) do
          copy_tree(source, dest, src_bound, dst_bound, 0)
        end

      _ ->
        {:error, :symlink_escape}
    end
  end

  defp copy_tree(_source, _dest, _src_bound, _dst_bound, depth) when depth > @max_depth do
    {:error, :too_deep}
  end

  defp copy_tree(source, dest, src_bound, dst_bound, depth) do
    with :ok <- ensure_safe_dest_dir(dst_bound, dest) do
      case File.ls(source) do
        {:ok, entries} ->
          Enum.reduce_while(entries, :ok, fn entry, :ok ->
            if unsafe_entry?(entry) do
              {:halt, {:error, :symlink_escape}}
            else
              src_item = Path.join(source, entry)
              dst_item = Path.join(dest, entry)

              case File.lstat(src_item) do
                {:ok, %File.Stat{type: :regular}} ->
                  case preflight_dest_segments(dst_bound, dst_item, :regular) do
                    :ok ->
                      File.cp!(src_item, dst_item)
                      {:cont, :ok}

                    err ->
                      {:halt, err}
                  end

                {:ok, %File.Stat{type: :directory}} ->
                  case copy_tree(src_item, dst_item, src_bound, dst_bound, depth + 1) do
                    :ok -> {:cont, :ok}
                    other -> {:halt, other}
                  end

                {:ok, %File.Stat{type: :symlink}} ->
                  case relink(src_item, dst_item, src_bound, dst_bound) do
                    :ok -> {:cont, :ok}
                    other -> {:halt, other}
                  end

                _ ->
                  {:cont, :ok}
              end
            end
          end)

        _ ->
          {:error, :symlink_escape}
      end
    end
  end

  defp relink(src_item, dst_item, src_bound, dst_bound) do
    with {:ok, target} <- File.read_link(src_item),
         true <- is_binary(target) and Path.type(target) == :relative,
         true <- not String.contains?(target, <<0>>),
         src_dest <- Path.expand(target, Path.dirname(src_item)),
         dst_dest <- Path.expand(target, Path.dirname(dst_item)),
         true <- WallyWest.Artifacts.inside_root?(src_dest, src_bound),
         true <- WallyWest.Artifacts.inside_root?(dst_dest, dst_bound),
         :ok <- preflight_dest_segments(dst_bound, dst_item, :relink),
         :ok <- ensure_safe_dest_dir(dst_bound, Path.dirname(dst_item)) do
      case File.ln_s(target, dst_item) do
        :ok -> :ok
        {:error, _} -> {:error, :symlink_escape}
      end
    else
      _ -> {:error, :symlink_escape}
    end
  end

  defp unsafe_entry?(entry) do
    entry in ["", ".", ".."] or String.contains?(entry, "/") or String.contains?(entry, "\\") or
      String.contains?(entry, "..") or String.contains?(entry, <<0>>)
  end

  defp enforce_cap(protected) do
    protected_bytes = dir_bytes(protected)
    max = max_bytes()

    if protected_bytes > max do
      parent = Path.dirname(protected)
      _ = File.rm_rf(protected)
      remove_empty_dir(parent)
      :dropped
    else
      entries = list_entries()

      victims =
        entries
        |> Enum.reject(&(&1.path == protected))
        |> Enum.sort_by(& &1.mtime)

      total = Enum.reduce(entries, 0, fn entry, acc -> acc + entry.bytes end)
      drop_oldest(victims, total, max)
      :ok
    end
  end

  defp drop_oldest(_victims, total, max) when total <= max, do: :ok
  defp drop_oldest([], _total, _max), do: :ok

  defp drop_oldest([oldest | rest], total, max) do
    parent = Path.dirname(oldest.path)
    _ = File.rm_rf(oldest.path)
    remove_empty_dir(parent)
    drop_oldest(rest, total - oldest.bytes, max)
  end

  defp list_entries do
    base = base_dir()

    case File.ls(base) do
      {:ok, pipes} ->
        Enum.flat_map(pipes, fn pipe -> entries_for(base, pipe) end)

      _ ->
        []
    end
  end

  defp entries_for(base, pipe) do
    pipe_dir = Path.join(base, pipe)

    if WallyWest.Artifacts.safe_segment?(pipe) and directory_no_symlink?(pipe_dir) do
      case File.ls(pipe_dir) do
        {:ok, names} ->
          Enum.flat_map(names, fn name ->
            entry = Path.join(pipe_dir, name)

            if entry_name?(name) and directory_no_symlink?(entry) and ready?(entry) do
              [%{path: entry, mtime: mtime_of(entry), bytes: dir_bytes(entry)}]
            else
              []
            end
          end)

        _ ->
          []
      end
    else
      []
    end
  end

  defp sweep_stray(pipe_dir) do
    case File.ls(pipe_dir) do
      {:ok, names} ->
        Enum.each(names, fn name ->
          unless entry_name?(name), do: File.rm_rf(Path.join(pipe_dir, name))
        end)

      _ ->
        :ok
    end
  end

  defp dir_bytes(path) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :regular, size: size}} when is_integer(size) ->
        size

      {:ok, %File.Stat{type: :directory}} ->
        case File.ls(path) do
          {:ok, entries} ->
            Enum.reduce(entries, 0, fn entry, acc -> acc + dir_bytes(Path.join(path, entry)) end)

          _ ->
            0
        end

      _ ->
        0
    end
  end

  defp entry_name(:default, hash), do: hash

  defp entry_name({:branch, branch}, hash) do
    tag =
      :crypto.hash(:sha256, branch)
      |> Base.encode16(case: :lower)
      |> binary_part(0, 32)

    "b-" <> tag <> "-" <> hash
  end

  defp entry_dir(pipeline_id, scope, hash) do
    Path.join([base_dir(), pipeline_id, entry_name(scope, hash)])
  end

  defp ready?(entry) do
    directory_no_symlink?(entry) and
      match?({:ok, %File.Stat{type: :regular}}, File.lstat(Path.join(entry, @marker)))
  end

  defp entry_name?(name) when is_binary(name), do: Regex.match?(@entry_name_regex, name)
  defp entry_name?(_), do: false

  defp directory_no_symlink?(path) when is_binary(path) do
    match?({:ok, %File.Stat{type: :directory}}, File.lstat(path))
  end

  defp directory_no_symlink?(_), do: false

  defp mtime_of(path) do
    case File.lstat(path) do
      {:ok, %File.Stat{mtime: mtime}} -> mtime
      _ -> {{0, 1, 1}, {0, 0, 0}}
    end
  end

  defp remove_empty_dir(path) do
    if path != Path.expand(base_dir()) and directory_no_symlink?(path) do
      case File.ls(path) do
        {:ok, []} -> File.rmdir(path)
        _ -> :ok
      end
    else
      :ok
    end
  end

  defp data_dir do
    store = Application.get_env(:wally_west, :store_path, "tmp/wally-west.dets")
    Path.dirname(store)
  end

  defp with_lock(fun) do
    case :global.trans({{:wally_west_cache, :io}, self()}, fun, [node()]) do
      :aborted -> {:error, :aborted}
      other -> other
    end
  end
end
