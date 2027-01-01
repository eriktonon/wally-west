defmodule WallyWest.Cache do
  @moduledoc """
  Cache distribuído em duas camadas (Two-Tier L1 + L2) por lockfile com isolamento por escopo de branch:
    * **L1 (Disco Local)**: `<WALLY_CACHE_DIR>/<pipeline_id>/<escopo_hash>/` com zero latência de rede.
    * **L2 (S3 / MinIO `.tar.gz`)**: `cache/<pipeline_id>/<scope_id>/<hash>.tar.gz` + `.sha256`,
      operando tanto via `WallyWest.ArtifactS3` (modo embedded) quanto via `cache_presigner`
      (URLs pré-assinadas AWS SigV4 de 5 min em runners remotos/efêmeros sem chaves S3).

  A chave é o SHA-256 dos `key_files` com delimitadores explícitos de tamanho
  (`<<byte_size(rel)::32, rel::binary, 0, file_size::64, conteudo::binary>>`)
  seguido de `<<0, pipeline_id::binary>>`.

  `restore/4` tenta primeiro L1 (branch exata -> `"main"` -> `"master"` -> `:default`) e,
  em caso de miss local, consulta L2 S3 na mesma ordem de prioridade, hidratando o L1
  após validação criptográfica `SHA-256` e inspeção anti-symlink/anti-traversal do `.tar.gz`.
  Runs de `merge_request` nunca gravam cache (L1 nem L2).
  """

  @chunk_bytes 65_536
  @tar_block_bytes 512
  @tar_overhead_allowance_bytes 16 * 1024 * 1024
  @default_max_bytes 2 * 1024 * 1024 * 1024
  @marker ".wally-ready"
  @max_depth 256
  @entry_name_regex ~r/\A(?:b-[0-9a-f]{32}-)?[0-9a-f]{64}\z/
  @scope_id_regex ~r/\Ab-[0-9a-f]{32}\z/
  @hash_regex ~r/\A[0-9a-f]{64}\z/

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

  def normalize_scope(branch), do: normalize_branch_scope(branch)

  def scope_id(:default), do: "default"

  def scope_id({:branch, branch}) when is_binary(branch) do
    "b-" <> (:erlang.md5(branch) |> Base.encode16(case: :lower))
  end

  def scope_id(other), do: scope_id(normalize_branch_scope(other))

  def valid_scope_id?("default"), do: true
  def valid_scope_id?(sid) when is_binary(sid), do: Regex.match?(@scope_id_regex, sid)
  def valid_scope_id?(_), do: false

  def valid_hash?(hash) when is_binary(hash), do: Regex.match?(@hash_regex, hash)
  def valid_hash?(_), do: false

  def s3_object_key(pipeline_id, scope_or_id, hash)
      when is_binary(pipeline_id) and is_binary(hash) do
    sid =
      cond do
        is_binary(scope_or_id) and valid_scope_id?(scope_or_id) -> scope_or_id
        true -> scope_id(scope_or_id)
      end

    "cache/#{pipeline_id}/#{sid}/#{hash}.tar.gz"
  end

  def restore(step, workdir, pipeline_id, opts \\ [])

  def restore(step, workdir, pipeline_id, opts) when is_map(step) and is_list(opts) do
    case cache_spec(step) do
      nil ->
        :skip

      spec ->
        scope = normalize_branch_scope(Keyword.get(opts, :branch))
        with_lock(fn -> do_restore(spec, workdir, pipeline_id, scope, opts) end)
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
          with_lock(fn -> do_save(spec, workdir, pipeline_id, scope, opts) end)
      end
    end
  end

  def save(_, _, _, _), do: :skip

  def key_digest(workdir, key_files, pipeline_id)
      when is_binary(workdir) and is_list(key_files) and is_binary(pipeline_id) do
    hash_key(workdir, key_files, pipeline_id)
  end

  @doc """
  Empacota os itens do diretório de entrada L1 (exceto `.wally-ready`) em um arquivo `.tar.gz`.
  """
  def pack_cache_tar_gz(entry_dir, tar_path)
      when is_binary(entry_dir) and is_binary(tar_path) do
    if directory_no_symlink?(entry_dir) do
      case File.ls(entry_dir) do
        {:ok, names} ->
          files =
            names
            |> Enum.reject(&(&1 == @marker))
            |> Enum.sort()
            |> Enum.map(fn name ->
              {String.to_charlist(name), String.to_charlist(Path.join(entry_dir, name))}
            end)

          if files == [] do
            {:error, :empty}
          else
            case :erl_tar.create(String.to_charlist(tar_path), files, [:compressed]) do
              :ok -> :ok
              {:error, reason} -> {:error, reason}
            end
          end

        {:error, reason} ->
          {:error, reason}
      end
    else
      {:error, :symlink_escape}
    end
  end

  def pack_entry_tar_gz(entry_dir, tar_path), do: pack_cache_tar_gz(entry_dir, tar_path)

  @doc """
  Inspeciona um `.tar.gz` de cache L2 antes de extrair (`:erl_tar.table/2` + varredura em
  streaming dos headers USTAR/PAX/GNU e alvos de `:symlink`) e extrai com segurança para
  `dest_dir`.

  Rejeita com `{:error, :symlink_escape}` qualquer entrada com:
    * path absoluto (`/`), `\\`, byte nulo ou segmento `..`;
    * tipo `:device`, `:fifo`, `:char`, `:block` ou hardlink `:link`;
    * `:symlink` apontando para fora de `dest_dir` ou entrada que atravesse prefixo symlink;
    * soma de bytes declarados ou inflados acima de `max_bytes()`.
  """
  def unpack_cache_tar_gz(tar_path, dest_dir)
      when is_binary(tar_path) and is_binary(dest_dir) do
    max_cap = max_bytes()

    cond do
      not directory_no_symlink?(dest_dir) ->
        {:error, :symlink_escape}

      not match?({:ok, %File.Stat{type: :regular}}, File.lstat(tar_path)) ->
        {:error, :enoent}

      true ->
        with :ok <- inspect_tar_table(tar_path, max_cap),
             :ok <- verify_tar_stream_before_extract(tar_path, dest_dir, max_cap),
             :ok <- extract_verified_tar_stream(tar_path, dest_dir, max_cap),
             :ok <- verify_extracted_tree(dest_dir, dest_dir, 0) do
          if dir_bytes(dest_dir) <= max_cap do
            :ok
          else
            {:error, :symlink_escape}
          end
        end
    end
  end

  def unpack_cache_tar_gz(_, _), do: {:error, :symlink_escape}

  def unpack_tar_gz_safely(tar_path, dest_dir), do: unpack_cache_tar_gz(tar_path, dest_dir)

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

  defp do_restore(_spec, _workdir, pipeline_id, _scope, _opts)
       when not is_binary(pipeline_id) or pipeline_id == "" do
    WallyWest.Metrics.inc_cache(:miss)
    {:miss, :no_pipeline}
  end

  defp do_restore(spec, workdir, pipeline_id, scope, opts) do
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
        restore_ready(spec, workdir, pipeline_id, scope, opts)
    end
  end

  defp restore_ready(spec, workdir, pipeline_id, scope, opts) do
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
            WallyWest.Metrics.inc_cache(:l1_hit)
            {:hit, hash}

          {:error, :symlink_escape} ->
            {:error, :symlink_escape}

          :miss ->
            fallbacks =
              [{:branch, "main"}, {:branch, "master"}, :default]
              |> Enum.reject(&(&1 == scope))

            case restore_l1_fallbacks(fallbacks, spec, workdir, pipeline_id, hash) do
              {:hit_fallback, _} = hit_fb ->
                hit_fb

              {:error, :symlink_escape} ->
                {:error, :symlink_escape}

              :miss ->
                restore_from_l2(
                  [scope | fallbacks],
                  scope,
                  spec,
                  workdir,
                  pipeline_id,
                  hash,
                  opts
                )
            end
        end
    end
  end

  defp restore_l1_fallbacks([], _spec, _workdir, _pipeline_id, _hash), do: :miss

  defp restore_l1_fallbacks([fb_scope | rest], spec, workdir, pipeline_id, hash) do
    fb_entry = entry_dir(pipeline_id, fb_scope, hash)

    case try_restore_entry(fb_entry, spec, workdir) do
      :hit ->
        WallyWest.Metrics.inc_cache(:l1_hit)
        {:hit_fallback, hash}

      {:error, :symlink_escape} ->
        {:error, :symlink_escape}

      :miss ->
        restore_l1_fallbacks(rest, spec, workdir, pipeline_id, hash)
    end
  end

  defp restore_from_l2(all_scopes, primary_scope, spec, workdir, pipeline_id, hash, opts) do
    presigner = Keyword.get(opts, :cache_presigner)

    if not is_function(presigner, 1) and not WallyWest.ArtifactS3.enabled?() do
      WallyWest.Metrics.inc_cache(:miss)
      {:miss, :absent_entry}
    else
      tmp_tar =
        Path.join(System.tmp_dir!(), "wally-cache-l2-dl-" <> WallyWest.Ids.new() <> ".tar.gz")

      try do
        fetch_res =
          if is_function(presigner, 1) do
            fetch_l2_via_presigner(presigner, all_scopes, primary_scope, hash, tmp_tar)
          else
            fetch_l2_direct(all_scopes, pipeline_id, hash, tmp_tar)
          end

        case fetch_res do
          {:ok, matched_scope} ->
            hydrate_l1_and_restore(
              tmp_tar,
              matched_scope,
              primary_scope,
              spec,
              workdir,
              pipeline_id,
              hash
            )

          :miss ->
            WallyWest.Metrics.inc_cache(:miss)
            {:miss, :absent_entry}
        end
      after
        _ = File.rm(tmp_tar)
      end
    end
  end

  defp fetch_l2_via_presigner(presigner, all_scopes, primary_scope, hash, tmp_tar) do
    scope_ids = Enum.map(all_scopes, &scope_id/1)

    case presigner.({:restore, scope_ids, hash, tmp_tar}) do
      {:ok, matched_sid} when is_binary(matched_sid) ->
        matched_scope =
          Enum.find(all_scopes, primary_scope, fn sc -> scope_id(sc) == matched_sid end)

        if File.regular?(tmp_tar) do
          {:ok, matched_scope}
        else
          :miss
        end

      _ ->
        :miss
    end
  rescue
    _ -> :miss
  end

  defp fetch_l2_direct([], _pipeline_id, _hash, _tmp_tar), do: :miss

  defp fetch_l2_direct([cand_scope | rest], pipeline_id, hash, tmp_tar) do
    key = s3_object_key(pipeline_id, cand_scope, hash)

    case WallyWest.ArtifactS3.get_object(key <> ".sha256") do
      {:ok, raw_sha} when is_binary(raw_sha) ->
        expected_sha = raw_sha |> String.trim() |> String.downcase()

        if valid_hash?(expected_sha) do
          _ = File.rm(tmp_tar)

          case WallyWest.ArtifactS3.stream_get_to_file(key, tmp_tar, max_bytes()) do
            {:ok, %{sha256: ^expected_sha}} ->
              {:ok, cand_scope}

            _ ->
              _ = File.rm(tmp_tar)
              fetch_l2_direct(rest, pipeline_id, hash, tmp_tar)
          end
        else
          fetch_l2_direct(rest, pipeline_id, hash, tmp_tar)
        end

      _ ->
        fetch_l2_direct(rest, pipeline_id, hash, tmp_tar)
    end
  end

  defp hydrate_l1_and_restore(
         tmp_tar,
         matched_scope,
         primary_scope,
         spec,
         workdir,
         pipeline_id,
         hash
       ) do
    target_entry = entry_dir(pipeline_id, matched_scope, hash)
    staging = target_entry <> ".tmp"

    with :ok <- ensure_safe_cache_staging(staging),
         :ok <- unpack_cache_tar_gz(tmp_tar, staging) do
      File.write!(Path.join(staging, @marker), "ok")
      _ = File.rm_rf(target_entry)
      File.rename!(staging, target_entry)
      sweep_stray(Path.dirname(target_entry))

      case enforce_cap(target_entry) do
        :dropped ->
          WallyWest.Metrics.inc_cache(:miss)
          {:miss, :absent_entry}

        :ok ->
          case try_restore_entry(target_entry, spec, workdir) do
            :hit ->
              case File.stat(tmp_tar) do
                {:ok, %File.Stat{size: sz}} when sz > 0 -> WallyWest.Metrics.add_cache_bytes(sz)
                _ -> :ok
              end

              WallyWest.Metrics.inc_cache(:s3_hit)

              if matched_scope == primary_scope do
                {:hit, hash}
              else
                {:hit_fallback, hash}
              end

            {:error, :symlink_escape} ->
              {:error, :symlink_escape}

            :miss ->
              WallyWest.Metrics.inc_cache(:miss)
              {:miss, :absent_entry}
          end
      end
    else
      {:error, :symlink_escape} ->
        _ = File.rm_rf(staging)
        {:error, :symlink_escape}

      _ ->
        _ = File.rm_rf(staging)
        WallyWest.Metrics.inc_cache(:miss)
        {:miss, :absent_entry}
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

  defp do_save(_spec, _workdir, pipeline_id, _scope, _opts)
       when not is_binary(pipeline_id) or pipeline_id == "" do
    :miss
  end

  defp do_save(spec, workdir, pipeline_id, scope, opts) do
    cond do
      not WallyWest.Artifacts.safe_segment?(pipeline_id) ->
        :miss

      not is_binary(workdir) ->
        :miss

      not directory_no_symlink?(workdir) ->
        {:error, :symlink_escape}

      true ->
        save_ready(spec, workdir, pipeline_id, scope, opts)
    end
  end

  defp save_ready(spec, workdir, pipeline_id, scope, opts) do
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
                  :dropped ->
                    :dropped

                  :ok ->
                    _ = maybe_upload_l2_cache(entry, pipeline_id, scope, hash, opts)
                    :ok
                end
            end
        end
    end
  end

  defp maybe_upload_l2_cache(entry, pipeline_id, scope, hash, opts) do
    presigner = Keyword.get(opts, :cache_presigner)

    if is_function(presigner, 1) or WallyWest.ArtifactS3.enabled?() do
      tmp_tar =
        Path.join(System.tmp_dir!(), "wally-cache-l2-up-" <> WallyWest.Ids.new() <> ".tar.gz")

      try do
        with :ok <- pack_cache_tar_gz(entry, tmp_tar),
             {:ok, %File.Stat{type: :regular, size: size_bytes}} <- File.lstat(tmp_tar),
             true <- size_bytes <= max_bytes() do
          sha256 = sha256_file_hex(tmp_tar)

          if is_function(presigner, 1) do
            _ = presigner.({:save, scope_id(scope), hash, tmp_tar, size_bytes, sha256})
            :ok
          else
            key = s3_object_key(pipeline_id, scope, hash)

            case WallyWest.ArtifactS3.put_file(key, tmp_tar) do
              {:error, _} ->
                :ok

              _ ->
                _ = WallyWest.ArtifactS3.put_binary(key <> ".sha256", sha256 <> "\n")
                :ok
            end
          end
        else
          _ -> :ok
        end
      rescue
        _ -> :ok
      after
        _ = File.rm(tmp_tar)
      end
    else
      :ok
    end
  end

  defp sha256_file_hex(path) do
    path
    |> File.stream!(@chunk_bytes, [])
    |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
  end

  # --- Safe Streaming .tar.gz Inspection & Extraction ---

  defp inspect_tar_table(tar_path, max_cap) do
    case :erl_tar.table(String.to_charlist(tar_path), [:compressed, :verbose]) do
      {:ok, entries} when is_list(entries) ->
        validate_tar_table_entries(entries, 0, max_cap)

      _ ->
        {:error, :invalid_archive}
    end
  end

  defp validate_tar_table_entries([], _acc_bytes, _max_cap), do: :ok

  defp validate_tar_table_entries([entry | rest], acc_bytes, max_cap) do
    case parse_tar_table_tuple(entry) do
      {:ok, raw_name, type, size} ->
        cond do
          type not in [:regular, :directory, :symlink] ->
            {:error, :symlink_escape}

          not is_integer(size) or size < 0 or acc_bytes + size > max_cap ->
            {:error, :symlink_escape}

          true ->
            case sanitize_tar_member_path(raw_name, type) do
              {:ok, :root_dir} ->
                validate_tar_table_entries(rest, acc_bytes, max_cap)

              {:ok, _clean_rel} ->
                validate_tar_table_entries(rest, acc_bytes + size, max_cap)

              {:error, :symlink_escape} ->
                {:error, :symlink_escape}
            end
        end

      :error ->
        {:error, :symlink_escape}
    end
  end

  defp parse_tar_table_tuple({raw_name, type, size, _mtime, _mode, _uid, _gid}) do
    bin_name =
      cond do
        is_binary(raw_name) and String.valid?(raw_name) ->
          raw_name

        is_list(raw_name) ->
          try do
            case :unicode.characters_to_binary(raw_name) do
              s when is_binary(s) -> s
              _ -> nil
            end
          rescue
            _ -> nil
          end

        true ->
          nil
      end

    if is_binary(bin_name) do
      {:ok, bin_name, type, size}
    else
      :error
    end
  end

  defp parse_tar_table_tuple(_), do: :error

  defp sanitize_tar_member_path(raw_name, type) when is_binary(raw_name) do
    cond do
      raw_name == "" ->
        {:error, :symlink_escape}

      String.contains?(raw_name, <<0>>) or String.contains?(raw_name, "\\") ->
        {:error, :symlink_escape}

      String.starts_with?(raw_name, "/") ->
        {:error, :symlink_escape}

      type == :directory and raw_name in [".", "./"] ->
        {:ok, :root_dir}

      true ->
        trimmed =
          raw_name
          |> String.replace_prefix("./", "")
          |> String.trim_trailing("/")

        if trimmed == "" or trimmed == @marker or String.starts_with?(trimmed, "/") do
          {:error, :symlink_escape}
        else
          segments = String.split(trimmed, "/")

          if segments == [] or length(segments) > @max_depth or
               Enum.any?(segments, &(&1 in ["", ".", ".."])) do
            {:error, :symlink_escape}
          else
            {:ok, Enum.join(segments, "/")}
          end
        end
    end
  end

  defp verify_tar_stream_before_extract(tar_path, dest_dir, max_cap) do
    initial_state = %{
      phase: :verify,
      dest_dir: Path.expand(dest_dir),
      max_cap: max_cap,
      max_stream_bytes: max_cap + @tar_overhead_allowance_bytes,
      inflated_bytes: 0,
      payload_bytes: 0,
      buf: <<>>,
      mode: :header,
      pax_overrides: %{},
      gnu_longname: nil,
      gnu_longlink: nil,
      seen_symlinks: MapSet.new(),
      current: nil
    }

    run_zlib_tar_pipeline(tar_path, initial_state)
  end

  defp extract_verified_tar_stream(tar_path, dest_dir, max_cap) do
    initial_state = %{
      phase: :extract,
      dest_dir: Path.expand(dest_dir),
      max_cap: max_cap,
      max_stream_bytes: max_cap + @tar_overhead_allowance_bytes,
      inflated_bytes: 0,
      payload_bytes: 0,
      buf: <<>>,
      mode: :header,
      pax_overrides: %{},
      gnu_longname: nil,
      gnu_longlink: nil,
      seen_symlinks: MapSet.new(),
      current: nil
    }

    run_zlib_tar_pipeline(tar_path, initial_state)
  end

  defp run_zlib_tar_pipeline(tar_path, initial_state) do
    z = :zlib.open()

    try do
      :ok = :zlib.inflateInit(z, 31)

      res =
        tar_path
        |> File.stream!(@chunk_bytes, [])
        |> Enum.reduce_while({:ok, initial_state}, fn gz_chunk, {:ok, st} ->
          case inflate_and_feed_tar(z, gz_chunk, st, true) do
            {:ok, next_st} -> {:cont, {:ok, next_st}}
            {:error, _} = err -> {:halt, err}
          end
        end)

      case res do
        {:ok, final_st} ->
          close_open_tar_io(final_st)

          if final_st.mode == :eof or (final_st.mode == :header and final_st.buf == <<>>) do
            :ok
          else
            {:error, :invalid_archive}
          end

        {:error, _} = err ->
          err
      end
    rescue
      _ ->
        {:error, :invalid_archive}
    after
      _ =
        try do
          :zlib.inflateEnd(z)
        rescue
          _ -> :ok
        end

      _ =
        try do
          :zlib.close(z)
        rescue
          _ -> :ok
        end
    end
  end

  defp inflate_and_feed_tar(z, input, st, first?) do
    step =
      if first? do
        :zlib.safeInflate(z, input)
      else
        :zlib.safeInflate(z, [])
      end

    case step do
      {tag, iolist} when tag in [:continue, :more] ->
        chunk = IO.iodata_to_binary(iolist)
        next_inflated = st.inflated_bytes + byte_size(chunk)

        if next_inflated > st.max_stream_bytes do
          close_open_tar_io(st)
          {:error, :symlink_escape}
        else
          case consume_tar_bytes(%{st | inflated_bytes: next_inflated, buf: st.buf <> chunk}) do
            {:ok, next_st} ->
              if tag == :continue do
                inflate_and_feed_tar(z, <<>>, next_st, false)
              else
                {:ok, next_st}
              end

            {:error, _} = err ->
              close_open_tar_io(st)
              err
          end
        end

      {:finished, iolist} ->
        chunk = IO.iodata_to_binary(iolist)
        next_inflated = st.inflated_bytes + byte_size(chunk)

        if next_inflated > st.max_stream_bytes do
          close_open_tar_io(st)
          {:error, :symlink_escape}
        else
          case consume_tar_bytes(%{st | inflated_bytes: next_inflated, buf: st.buf <> chunk}) do
            {:ok, _} = ok ->
              ok

            {:error, _} = err ->
              close_open_tar_io(st)
              err
          end
        end
    end
  end

  defp consume_tar_bytes(%{mode: :eof} = st) do
    {:ok, %{st | buf: <<>>}}
  end

  defp consume_tar_bytes(%{mode: :header, buf: buf} = st)
       when byte_size(buf) < @tar_block_bytes do
    {:ok, st}
  end

  defp consume_tar_bytes(%{mode: :header, buf: buf} = st) do
    <<hdr::binary-size(@tar_block_bytes), rest::binary>> = buf

    if zero_tar_block?(hdr) do
      {:ok, %{st | mode: :eof, buf: <<>>}}
    else
      case parse_ustar_header(hdr) do
        {:error, _} = err ->
          err

        {:ok, meta} ->
          pad = rem(@tar_block_bytes - rem(meta.size, @tar_block_bytes), @tar_block_bytes)
          handle_tar_header_entry(%{st | buf: rest}, meta, pad)
      end
    end
  end

  defp consume_tar_bytes(%{mode: {:meta_body, kind, rem_bytes, pad, acc}, buf: buf} = st) do
    cond do
      rem_bytes > 0 and byte_size(buf) == 0 ->
        {:ok, st}

      rem_bytes > 0 ->
        take = min(rem_bytes, byte_size(buf))
        <<part::binary-size(take), rest::binary>> = buf

        consume_tar_bytes(%{
          st
          | buf: rest,
            mode: {:meta_body, kind, rem_bytes - take, pad, [part | acc]}
        })

      pad > 0 and byte_size(buf) < pad ->
        {:ok, st}

      true ->
        <<_pad_bytes::binary-size(pad), rest::binary>> = buf
        meta_bin = acc |> Enum.reverse() |> IO.iodata_to_binary()

        case apply_tar_meta_extension(st, kind, meta_bin) do
          {:ok, next_st} -> consume_tar_bytes(%{next_st | buf: rest, mode: :header})
          {:error, _} = err -> err
        end
    end
  end

  defp consume_tar_bytes(%{mode: {:skip_body, rem_bytes, pad}, buf: buf} = st) do
    total_skip = rem_bytes + pad

    cond do
      total_skip == 0 ->
        consume_tar_bytes(%{st | mode: :header})

      byte_size(buf) == 0 ->
        {:ok, st}

      byte_size(buf) >= total_skip ->
        <<_skipped::binary-size(total_skip), rest::binary>> = buf
        consume_tar_bytes(%{st | buf: rest, mode: :header})

      true ->
        avail = byte_size(buf)

        next_mode =
          if avail <= rem_bytes do
            {:skip_body, rem_bytes - avail, pad}
          else
            {:skip_body, 0, total_skip - avail}
          end

        {:ok, %{st | buf: <<>>, mode: next_mode}}
    end
  end

  defp consume_tar_bytes(
         %{mode: {:file_body, io, file_path, file_mode, rem_bytes, pad}, buf: buf} = st
       ) do
    cond do
      rem_bytes > 0 and byte_size(buf) == 0 ->
        {:ok, st}

      rem_bytes > 0 ->
        take = min(rem_bytes, byte_size(buf))
        <<chunk::binary-size(take), rest::binary>> = buf

        case :file.write(io, chunk) do
          :ok ->
            consume_tar_bytes(%{
              st
              | buf: rest,
                mode: {:file_body, io, file_path, file_mode, rem_bytes - take, pad}
            })

          {:error, _} ->
            _ = :file.close(io)
            {:error, :symlink_escape}
        end

      pad > 0 and byte_size(buf) < pad ->
        {:ok, st}

      true ->
        <<_pad_bytes::binary-size(pad), rest::binary>> = buf
        _ = :file.close(io)
        perm = if Bitwise.band(file_mode, 0o111) != 0, do: 0o755, else: 0o644
        _ = File.chmod(file_path, perm)
        consume_tar_bytes(%{st | buf: rest, current: nil, mode: :header})
    end
  end

  defp handle_tar_header_entry(st, %{typeflag: tf, size: size}, pad)
       when tf in [?x, ?g, ?L, ?K] do
    if size > 1_048_576 do
      {:error, :symlink_escape}
    else
      kind =
        case tf do
          ?x -> :pax
          ?g -> :pax_global
          ?L -> :gnu_longname
          ?K -> :gnu_longlink
        end

      consume_tar_bytes(%{st | mode: {:meta_body, kind, size, pad, []}})
    end
  end

  defp handle_tar_header_entry(st, meta, pad) do
    raw_name =
      st.gnu_longname ||
        Map.get(st.pax_overrides, "path") ||
        meta.name

    raw_link =
      st.gnu_longlink ||
        Map.get(st.pax_overrides, "linkpath") ||
        meta.linkname

    effective_size =
      case Map.get(st.pax_overrides, "size") do
        s when is_binary(s) ->
          case Integer.parse(String.trim(s)) do
            {n, ""} when n >= 0 -> n
            _ -> meta.size
          end

        _ ->
          meta.size
      end

    effective_pad =
      rem(@tar_block_bytes - rem(effective_size, @tar_block_bytes), @tar_block_bytes)

    _ = pad
    clean_st = %{st | pax_overrides: %{}, gnu_longname: nil, gnu_longlink: nil}

    entry_type =
      case meta.typeflag do
        t when t in [0, ?0] -> :regular
        ?5 -> :directory
        ?2 -> :symlink
        _ -> :forbidden
      end

    cond do
      entry_type == :forbidden ->
        {:error, :symlink_escape}

      not is_binary(raw_name) or not String.valid?(raw_name) ->
        {:error, :symlink_escape}

      clean_st.payload_bytes + effective_size > clean_st.max_cap ->
        {:error, :symlink_escape}

      true ->
        case sanitize_tar_member_path(raw_name, entry_type) do
          {:error, :symlink_escape} ->
            {:error, :symlink_escape}

          {:ok, :root_dir} ->
            consume_tar_bytes(%{clean_st | mode: {:skip_body, effective_size, effective_pad}})

          {:ok, clean_rel} ->
            if has_symlink_ancestor?(clean_rel, clean_st.seen_symlinks) do
              {:error, :symlink_escape}
            else
              next_st = %{clean_st | payload_bytes: clean_st.payload_bytes + effective_size}

              dispatch_tar_entry(
                next_st,
                entry_type,
                clean_rel,
                raw_link,
                meta.mode,
                effective_size,
                effective_pad
              )
            end
        end
    end
  end

  defp dispatch_tar_entry(st, :directory, clean_rel, _raw_link, _file_mode, size, pad) do
    if st.phase == :extract do
      target_dir = Path.join(st.dest_dir, clean_rel)

      case ensure_safe_dest_dir(st.dest_dir, target_dir) do
        :ok -> consume_tar_bytes(%{st | mode: {:skip_body, size, pad}})
        {:error, _} -> {:error, :symlink_escape}
      end
    else
      consume_tar_bytes(%{st | mode: {:skip_body, size, pad}})
    end
  end

  defp dispatch_tar_entry(st, :symlink, clean_rel, raw_link, _file_mode, size, pad) do
    with true <- is_binary(raw_link) and raw_link != "" and String.valid?(raw_link),
         false <- String.contains?(raw_link, [<<0>>, "\\"]),
         true <- Path.type(raw_link) == :relative and not String.starts_with?(raw_link, "/"),
         dst_item <- Path.join(st.dest_dir, clean_rel),
         true <- WallyWest.Artifacts.inside_root?(dst_item, st.dest_dir),
         resolved <- Path.expand(raw_link, Path.dirname(dst_item)),
         true <- WallyWest.Artifacts.inside_root?(resolved, st.dest_dir) do
      next_st = %{st | seen_symlinks: MapSet.put(st.seen_symlinks, clean_rel)}

      if next_st.phase == :extract do
        with :ok <- preflight_dest_segments(next_st.dest_dir, dst_item, :relink),
             :ok <- ensure_safe_dest_dir(next_st.dest_dir, Path.dirname(dst_item)),
             :ok <- File.ln_s(raw_link, dst_item) do
          consume_tar_bytes(%{next_st | mode: {:skip_body, size, pad}})
        else
          _ -> {:error, :symlink_escape}
        end
      else
        consume_tar_bytes(%{next_st | mode: {:skip_body, size, pad}})
      end
    else
      _ -> {:error, :symlink_escape}
    end
  end

  defp dispatch_tar_entry(st, :regular, clean_rel, _raw_link, file_mode, size, pad) do
    dst_file = Path.join(st.dest_dir, clean_rel)

    if not WallyWest.Artifacts.inside_root?(dst_file, st.dest_dir) do
      {:error, :symlink_escape}
    else
      if st.phase == :extract do
        with :ok <- preflight_dest_segments(st.dest_dir, dst_file, :regular),
             :ok <- ensure_safe_dest_dir(st.dest_dir, Path.dirname(dst_file)) do
          _ = File.rm(dst_file)

          case :file.open(dst_file, [:write, :raw, :exclusive, :binary]) do
            {:ok, io} ->
              consume_tar_bytes(%{
                st
                | current: io,
                  mode: {:file_body, io, dst_file, file_mode, size, pad}
              })

            {:error, _} ->
              {:error, :symlink_escape}
          end
        else
          _ -> {:error, :symlink_escape}
        end
      else
        consume_tar_bytes(%{st | mode: {:skip_body, size, pad}})
      end
    end
  end

  defp has_symlink_ancestor?(clean_rel, seen_symlinks) do
    segments = String.split(clean_rel, "/")
    check_ancestors(segments, nil, seen_symlinks)
  end

  defp check_ancestors([], _prefix, _seen_symlinks), do: false

  defp check_ancestors([seg | rest], prefix, seen_symlinks) do
    curr = if is_nil(prefix), do: seg, else: prefix <> "/" <> seg

    if MapSet.member?(seen_symlinks, curr) do
      true
    else
      check_ancestors(rest, curr, seen_symlinks)
    end
  end

  defp apply_tar_meta_extension(st, :gnu_longname, bin) do
    name = trim_cstring(bin)
    if String.valid?(name), do: {:ok, %{st | gnu_longname: name}}, else: {:error, :symlink_escape}
  end

  defp apply_tar_meta_extension(st, :gnu_longlink, bin) do
    link = trim_cstring(bin)
    if String.valid?(link), do: {:ok, %{st | gnu_longlink: link}}, else: {:error, :symlink_escape}
  end

  defp apply_tar_meta_extension(st, :pax, bin) do
    case parse_pax_records(bin, st.pax_overrides) do
      {:ok, merged} -> {:ok, %{st | pax_overrides: merged}}
      :error -> {:error, :symlink_escape}
    end
  end

  defp apply_tar_meta_extension(st, :pax_global, _bin), do: {:ok, st}

  defp parse_pax_records(<<>>, acc), do: {:ok, acc}

  defp parse_pax_records(bin, acc) do
    case :binary.split(bin, " ") do
      [len_str, rest] ->
        case Integer.parse(len_str) do
          {total_len, ""}
          when total_len > byte_size(len_str) + 1 and total_len <= byte_size(bin) ->
            payload_len = total_len - byte_size(len_str) - 1
            <<record::binary-size(payload_len), remaining::binary>> = rest
            clean_rec = String.trim_trailing(record, "\n")

            case :binary.split(clean_rec, "=") do
              [k, v] ->
                if String.valid?(k) and String.valid?(v) do
                  parse_pax_records(remaining, Map.put(acc, k, v))
                else
                  :error
                end

              _ ->
                :error
            end

          _ ->
            :error
        end

      _ ->
        :error
    end
  end

  defp zero_tar_block?(<<0::size(4096)>>), do: true
  defp zero_tar_block?(_), do: false

  defp parse_ustar_header(hdr) when byte_size(hdr) == @tar_block_bytes do
    raw_name = trim_cstring(binary_part(hdr, 0, 100))
    mode = parse_tar_octal(binary_part(hdr, 100, 8), 0o644)
    size = parse_tar_size(binary_part(hdr, 124, 12))
    <<typeflag::8>> = binary_part(hdr, 156, 1)
    linkname = trim_cstring(binary_part(hdr, 157, 100))
    magic = binary_part(hdr, 257, 5)
    prefix = if magic == "ustar", do: trim_cstring(binary_part(hdr, 345, 155)), else: ""

    full_name =
      if prefix != "" and raw_name != "" do
        prefix <> "/" <> raw_name
      else
        raw_name
      end

    if is_integer(size) and size >= 0 do
      {:ok,
       %{
         name: full_name,
         mode: mode,
         size: size,
         typeflag: typeflag,
         linkname: linkname
       }}
    else
      {:error, :invalid_archive}
    end
  end

  defp trim_cstring(bin) when is_binary(bin) do
    case :binary.split(bin, <<0>>) do
      [head | _] -> head
      [] -> ""
    end
  end

  defp parse_tar_octal(bin, default) do
    cleaned =
      bin
      |> trim_cstring()
      |> String.trim()

    if cleaned == "" do
      default
    else
      case Integer.parse(cleaned, 8) do
        {n, ""} when n >= 0 -> n
        _ -> default
      end
    end
  end

  defp parse_tar_size(<<first::8, rest::binary-size(11)>>) when Bitwise.band(first, 0x80) != 0 do
    hi = Bitwise.band(first, 0x7F)
    <<val::unsigned-big-integer-size(96)>> = <<hi::8, rest::binary>>
    val
  end

  defp parse_tar_size(bin) do
    cleaned =
      bin
      |> trim_cstring()
      |> String.trim()

    if cleaned == "" do
      0
    else
      case Integer.parse(cleaned, 8) do
        {n, ""} when n >= 0 -> n
        _ -> -1
      end
    end
  end

  defp close_open_tar_io(%{current: io}) when not is_nil(io) do
    _ = :file.close(io)
    :ok
  end

  defp close_open_tar_io(_), do: :ok

  defp verify_extracted_tree(_root, _curr, depth) when depth > @max_depth do
    {:error, :symlink_escape}
  end

  defp verify_extracted_tree(root, curr, depth) do
    case File.ls(curr) do
      {:ok, entries} ->
        Enum.reduce_while(entries, :ok, fn entry, :ok ->
          if unsafe_entry?(entry) do
            {:halt, {:error, :symlink_escape}}
          else
            item = Path.join(curr, entry)

            case File.lstat(item) do
              {:ok, %File.Stat{type: :regular}} ->
                {:cont, :ok}

              {:ok, %File.Stat{type: :directory}} ->
                case verify_extracted_tree(root, item, depth + 1) do
                  :ok -> {:cont, :ok}
                  err -> {:halt, err}
                end

              {:ok, %File.Stat{type: :symlink}} ->
                with {:ok, target} <- File.read_link(item),
                     true <- is_binary(target) and Path.type(target) == :relative,
                     false <- String.contains?(target, <<0>>),
                     dest <- Path.expand(target, Path.dirname(item)),
                     true <- WallyWest.Artifacts.inside_root?(dest, root) do
                  {:cont, :ok}
                else
                  _ -> {:halt, {:error, :symlink_escape}}
                end

              _ ->
                {:halt, {:error, :symlink_escape}}
            end
          end
        end)

      _ ->
        {:error, :symlink_escape}
    end
  end

  # --- L1 Staging & Copy Helpers ---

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
