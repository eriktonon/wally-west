defmodule WallyWest.Artifacts do
  @moduledoc """
  Listagem, contagem, hash SHA-256 em streaming, leitura segura em chunks (`64 KiB`)
  e plano de dados direto S3 (AWS SigV4 Pre-Signed PUT/GET + Commit) dos artefatos
  arquivados por job (`<artifact_dir>/<trigger_id>/<step_key>/<name>`).

  Valida cada segmento no filesystem com `File.ls/1` + `File.lstat/1` (`type == :regular`),
  bloqueando symlinks e path traversal sem depender de taint de parâmetros HTTP.
  Em modo cluster (`WallyWest.Storage.postgres?()`), mantém metadados coerentes entre
  múltiplos controladores stateless via `WallyWest.Storage.Postgres` (`wally_artifacts_meta`).
  """

  @chunk_bytes 65_536
  @default_max_artifact_bytes 268_435_456
  @presign_ttl_seconds 300
  @artifact_name_regex ~r/\A[A-Za-z0-9][A-Za-z0-9._-]{0,199}\z/
  @sha256_hex_regex ~r/\A[0-9a-f]{64}\z/

  def max_artifact_bytes do
    case Application.get_env(:wally_west, :max_artifact_bytes) do
      n when is_integer(n) and n > 0 ->
        n

      _ ->
        case System.get_env("WALLY_MAX_ARTIFACT_BYTES") do
          raw when is_binary(raw) ->
            case Integer.parse(String.trim(raw)) do
              {n, ""} when n > 0 -> n
              _ -> @default_max_artifact_bytes
            end

          _ ->
            @default_max_artifact_bytes
        end
    end
  end

  def base_dir do
    Application.get_env(
      :wally_west,
      :artifact_dir,
      Path.join(System.tmp_dir!(), "wally-west-artifacts")
    )
  end

  def valid_artifact_name?(name) when is_binary(name) do
    not String.contains?(name, "..") and Regex.match?(@artifact_name_regex, name)
  end

  def valid_artifact_name?(_), do: false

  def safe_segment?(seg) when is_binary(seg) do
    trimmed = String.trim(seg)

    trimmed != "" and
      trimmed == seg and
      trimmed not in [".", "..", "loose"] and
      not String.contains?(trimmed, "/") and
      not String.contains?(trimmed, "\\") and
      not String.contains?(trimmed, "..") and
      not String.contains?(trimmed, <<0>>)
  end

  def safe_segment?(_), do: false

  @doc """
  Mesma regra de `paths` de artefato: relativo, não vazio, sem `..` e sem raiz absoluta.
  """
  def relative_path?(path) when is_binary(path) do
    trimmed = String.trim(path)

    trimmed != "" and not String.contains?(trimmed, "..") and
      not String.starts_with?(trimmed, "/")
  end

  def relative_path?(_), do: false

  @doc """
  Classifica `relative` dentro de `root` com `File.lstat/1` em cada segmento.
  Não segue symlink. Segmento que sai de `root` devolve `:escape`.
  """
  def classify_workspace_path(root, relative) when is_binary(root) and is_binary(relative) do
    if not relative_path?(relative) do
      :escape
    else
      expanded_root = Path.expand(root)
      rel = String.trim(relative)
      segments = rel |> Path.split() |> Enum.reject(&(&1 == "."))

      cond do
        segments == [] ->
          :escape

        Enum.any?(segments, &(&1 in ["", ".."])) ->
          :escape

        true ->
          walk_workspace(expanded_root, expanded_root, segments)
      end
    end
  end

  def classify_workspace_path(_, _), do: :escape

  def inside_root?(path, root) when is_binary(path) and is_binary(root) do
    expanded = Path.expand(path)
    expanded_root = Path.expand(root)
    expanded == expanded_root or String.starts_with?(expanded, expanded_root <> "/")
  end

  def inside_root?(_, _), do: false

  defp walk_workspace(root, curr, [leaf]) do
    target = Path.join(curr, leaf)

    if not inside_root?(target, root) do
      :escape
    else
      case File.lstat(target) do
        {:ok, %File.Stat{type: :regular}} ->
          {:ok, :regular, target}

        {:ok, %File.Stat{type: :directory}} ->
          {:ok, :directory, target}

        {:ok, %File.Stat{type: :symlink}} ->
          if symlink_stays_inside?(target, root), do: {:ok, :symlink, target}, else: :escape

        {:error, :enoent} ->
          {:ok, :missing, target}

        _ ->
          :escape
      end
    end
  end

  defp walk_workspace(root, curr, [segment | rest]) do
    next = Path.join(curr, segment)

    cond do
      not inside_root?(next, root) ->
        :escape

      true ->
        case File.lstat(next) do
          {:ok, %File.Stat{type: :directory}} ->
            walk_workspace(root, next, rest)

          {:ok, %File.Stat{type: :symlink}} ->
            :escape

          {:error, :enoent} ->
            {:ok, :missing, next}

          _ ->
            :escape
        end
    end
  end

  defp symlink_stays_inside?(link, root) do
    case File.read_link(link) do
      {:ok, target} ->
        dest = expand_link_target(link, target)
        is_binary(dest) and inside_root?(dest, root)

      _ ->
        false
    end
  end

  defp expand_link_target(_link, target) when not is_binary(target), do: nil

  defp expand_link_target(link, target) do
    cond do
      String.contains?(target, <<0>>) ->
        nil

      Path.type(target) == :absolute ->
        Path.expand(target)

      true ->
        Path.expand(target, Path.dirname(link))
    end
  end

  def run_dir(trigger_id) do
    if safe_segment?(trigger_id) do
      expanded_base = Path.expand(base_dir())
      candidate = Path.expand(trigger_id, expanded_base)

      if String.starts_with?(candidate, expanded_base <> "/") do
        {:ok, candidate}
      else
        :error
      end
    else
      :error
    end
  end

  def step_dir(trigger_id, step_key) do
    with {:ok, run_path} <- run_dir(trigger_id),
         true <- safe_segment?(step_key) do
      candidate = Path.expand(step_key, run_path)

      if String.starts_with?(candidate, run_path <> "/") do
        {:ok, run_path, candidate}
      else
        :error
      end
    else
      _ -> :error
    end
  end

  def count_for_job(%{trigger_id: tid, step_key: skey})
      when is_binary(tid) and is_binary(skey) do
    local_names = local_step_artifact_names(tid, skey)

    if storage_postgres?() do
      if MapSet.size(local_names) == 0 do
        pg_count_artifacts_meta(tid, skey)
      else
        pg_names =
          tid
          |> pg_list_artifacts_meta(skey)
          |> MapSet.new(& &1.name)

        local_names
        |> MapSet.union(pg_names)
        |> MapSet.size()
      end
    else
      MapSet.size(local_names)
    end
  end

  def count_for_job(_), do: 0

  def list_for_job(job_id) when is_binary(job_id) do
    case lookup_job(job_id) do
      nil ->
        {:error, :not_found}

      %{trigger_id: tid, step_key: skey} ->
        local_map = local_step_items_map(tid, skey)

        merged_map =
          if storage_postgres?() do
            tid
            |> pg_list_artifacts_meta(skey)
            |> Enum.reduce(local_map, fn item, acc ->
              Map.put_new(acc, item.name, item)
            end)
          else
            local_map
          end

        items =
          merged_map
          |> Map.values()
          |> Enum.sort_by(& &1.name)

        {:ok, items}
    end
  end

  def list_for_job(_), do: {:error, :not_found}

  def open_stream_for_job(job_id, requested_name) when is_binary(job_id) do
    if not valid_artifact_name?(requested_name) do
      {:error, :invalid_artifact_name}
    else
      case lookup_job(job_id) do
        nil ->
          {:error, :not_found}

        %{trigger_id: tid, step_key: skey} ->
          case open_local_or_s3(tid, skey, requested_name) do
            {:ok, _} = ok -> ok
            {:error, :corrupt_artifact} -> {:error, :corrupt_artifact}
            _ -> {:error, :not_found}
          end
      end
    end
  end

  def open_stream_for_job(_, _), do: {:error, :not_found}

  def list_upstream_for_trigger(trigger_id, exclude_step_key \\ nil)

  def list_upstream_for_trigger(trigger_id, exclude_step_key) when is_binary(trigger_id) do
    local_map = local_upstream_items_map(trigger_id, exclude_step_key)

    merged_map =
      if storage_postgres?() do
        trigger_id
        |> pg_list_upstream_artifacts_meta(exclude_step_key)
        |> Enum.reduce(local_map, fn item, acc ->
          sk = item["step_key"]
          fname = item["name"]

          if sk != exclude_step_key and safe_segment?(sk) and valid_artifact_name?(fname) do
            Map.put_new(acc, {sk, fname}, item)
          else
            acc
          end
        end)
      else
        local_map
      end

    merged_map
    |> Map.values()
    |> Enum.sort_by(fn item -> {item["step_key"], item["name"]} end)
  end

  def list_upstream_for_trigger(_, _), do: []

  def open_upstream_stream(trigger_id, step_key, requested_name)
      when is_binary(trigger_id) and is_binary(step_key) do
    cond do
      not valid_artifact_name?(requested_name) ->
        {:error, :invalid_artifact_name}

      not safe_segment?(trigger_id) or not safe_segment?(step_key) ->
        {:error, :not_found}

      true ->
        case open_local_or_s3(trigger_id, step_key, requested_name) do
          {:ok, _} = ok -> ok
          {:error, :corrupt_artifact} -> {:error, :corrupt_artifact}
          _ -> {:error, :not_found}
        end
    end
  end

  def open_upstream_stream(_, _, _), do: {:error, :not_found}

  @doc """
  Emite URL pré-assinada `PUT` (300s) para upload direto do Runner ao S3 quando
  `WallyWest.ArtifactS3.enabled?()` for `true`, ou `%{"direct_s3" => false}` caso contrário.
  """
  def presign_lease_upload(
        %{trigger_id: tid, step_key: skey},
        requested_name,
        size_bytes,
        sha256
      )
      when is_binary(tid) and is_binary(skey) do
    max_bytes = max_artifact_bytes()

    cond do
      not safe_segment?(tid) or not safe_segment?(skey) ->
        {:error, :invalid_artifact_name}

      not valid_artifact_name?(requested_name) ->
        {:error, :invalid_artifact_name}

      not is_integer(size_bytes) or size_bytes < 0 ->
        {:error, :unprocessable}

      size_bytes > max_bytes ->
        {:error, :artifact_too_large}

      not valid_sha256_hex?(sha256) ->
        {:error, :artifact_sha256_mismatch}

      WallyWest.ArtifactS3.enabled?() ->
        key = object_key(tid, skey, requested_name)

        case WallyWest.ArtifactS3.presign_url(:put, key, expires_in: @presign_ttl_seconds) do
          {:ok, %{"url" => upload_url, "expires_in" => ttl}} ->
            {:ok,
             %{
               "direct_s3" => true,
               "upload_url" => upload_url,
               "object_key" => key,
               "expires_in" => ttl,
               "max_bytes" => max_bytes
             }}

          _ ->
            {:ok, %{"direct_s3" => false, "max_bytes" => max_bytes}}
        end

      true ->
        {:ok, %{"direct_s3" => false, "max_bytes" => max_bytes}}
    end
  end

  def presign_lease_upload(_, _, _, _), do: {:error, :invalid_artifact_name}

  @doc """
  Confirma upload direto ao S3: valida via `HEAD` que o objeto existe no S3 com tamanho exato,
  grava o sidecar `<key>.sha256` no S3 e persiste o metadado (em PostgreSQL `wally_artifacts_meta`
  e/ou manifesto leve local `.<name>.meta.json` em modo `:dets`).
  """
  def commit_lease_upload(
        %{trigger_id: tid, step_key: skey},
        requested_name,
        size_bytes,
        sha256
      )
      when is_binary(tid) and is_binary(skey) do
    max_bytes = max_artifact_bytes()

    cond do
      not safe_segment?(tid) or not safe_segment?(skey) ->
        {:error, :invalid_artifact_name}

      not valid_artifact_name?(requested_name) ->
        {:error, :invalid_artifact_name}

      not is_integer(size_bytes) or size_bytes < 0 ->
        {:error, :unprocessable}

      size_bytes > max_bytes ->
        {:error, :artifact_too_large}

      not valid_sha256_hex?(sha256) ->
        {:error, :artifact_sha256_mismatch}

      not WallyWest.ArtifactS3.enabled?() ->
        {:error, :service_unavailable}

      true ->
        clean_sha = normalize_sha256(sha256)
        key = object_key(tid, skey, requested_name)

        case WallyWest.ArtifactS3.head_object(key) do
          {:error, :not_found} ->
            {:error, :not_found}

          {:ok, %{size_bytes: actual_size}} when actual_size > max_bytes ->
            {:error, :artifact_too_large}

          {:ok, %{size_bytes: actual_size}} when actual_size != size_bytes ->
            {:error, :unprocessable}

          {:ok, %{size_bytes: ^size_bytes}} ->
            case WallyWest.ArtifactS3.put_binary(key <> ".sha256", clean_sha <> "\n") do
              {:error, _reason} ->
                {:error, :service_unavailable}

              _ ->
                if storage_postgres?() do
                  _ = pg_put_artifact_meta(tid, skey, requested_name, size_bytes, clean_sha, "s3")
                else
                  _ = write_local_s3_manifest(tid, skey, requested_name, size_bytes, clean_sha)
                end

                {:ok,
                 %{
                   "name" => requested_name,
                   "size_bytes" => size_bytes,
                   "sha256" => clean_sha,
                   "storage" => "s3"
                 }}
            end

          {:error, _reason} ->
            {:error, :service_unavailable}
        end
    end
  end

  def commit_lease_upload(_, _, _, _), do: {:error, :invalid_artifact_name}

  @doc """
  Emite URL pré-assinada `GET` (300s) + `sha256` esperado para download direto de
  `upstream_artifacts` pelo Runner quando o objeto está disponível no S3.
  """
  def presign_upstream_download(trigger_id, step_key, requested_name)
      when is_binary(trigger_id) and is_binary(step_key) do
    cond do
      not valid_artifact_name?(requested_name) ->
        {:error, :invalid_artifact_name}

      not safe_segment?(trigger_id) or not safe_segment?(step_key) ->
        {:error, :not_found}

      WallyWest.ArtifactS3.enabled?() ->
        key = object_key(trigger_id, step_key, requested_name)

        with {:ok, %{size_bytes: size}} <- WallyWest.ArtifactS3.head_object(key),
             {:ok, expected_sha} <- resolve_expected_sha256(trigger_id, step_key, requested_name),
             {:ok, %{"url" => dl_url, "expires_in" => ttl}} <-
               WallyWest.ArtifactS3.presign_url(:get, key, expires_in: @presign_ttl_seconds) do
          {:ok,
           %{
             "direct_s3" => true,
             "download_url" => dl_url,
             "sha256" => expected_sha,
             "size_bytes" => size,
             "expires_in" => ttl
           }}
        else
          _ ->
            {:ok, %{"direct_s3" => false}}
        end

      true ->
        {:ok, %{"direct_s3" => false}}
    end
  end

  def presign_upstream_download(_, _, _), do: {:error, :not_found}

  def receive_lease_artifact(
        %{trigger_id: tid, step_key: skey},
        requested_name,
        expected_sha256,
        max_bytes,
        reader_state,
        reader_fun
      )
      when is_binary(tid) and is_binary(skey) and is_integer(max_bytes) and max_bytes > 0 and
             is_function(reader_fun, 1) do
    if not valid_artifact_name?(requested_name) do
      {:error, :invalid_artifact_name, reader_state}
    else
      with {:ok, run_path, step_path} <- step_dir(tid, skey),
           dest = Path.join(step_path, requested_name),
           true <- inside_root?(dest, base_dir()),
           :ok <- ensure_safe_step_dir(run_path, step_path),
           true <- safe_dest_stat?(File.lstat(dest)) do
        stream_to_verified_dest(
          tid,
          skey,
          dest,
          requested_name,
          expected_sha256,
          max_bytes,
          reader_state,
          reader_fun
        )
      else
        _ -> {:error, :invalid_artifact_name, reader_state}
      end
    end
  end

  def receive_lease_artifact(_, _, _, _, reader_state, _),
    do: {:error, :invalid_artifact_name, reader_state}

  defp stream_to_verified_dest(
         tid,
         skey,
         dest,
         safe_name,
         expected_sha256,
         max_bytes,
         reader_state,
         reader_fun
       ) do
    tmp =
      Path.join(
        Path.dirname(dest),
        "." <> safe_name <> ".tmp-" <> WallyWest.Ids.new()
      )

    case :file.open(tmp, [:write, :raw, :exclusive, :binary]) do
      {:ok, io} ->
        _ = :file.change_mode(String.to_charlist(tmp), 0o600)
        hash_ctx = :crypto.hash_init(:sha256)

        case pump_artifact_chunks(io, hash_ctx, 0, max_bytes, reader_state, reader_fun) do
          {:ok, final_hash_ctx, total_bytes, next_state} ->
            _ = :file.close(io)

            actual_sha256 =
              final_hash_ctx
              |> :crypto.hash_final()
              |> Base.encode16(case: :lower)

            case verify_expected_header_sha256(expected_sha256, actual_sha256) do
              :ok ->
                if safe_dest_stat?(File.lstat(dest)) and
                     :file.rename(String.to_charlist(tmp), String.to_charlist(dest)) == :ok do
                  _ = :file.change_mode(String.to_charlist(dest), 0o644)
                  _ = write_sidecar(dest, actual_sha256)
                  _ = maybe_upload(dest, actual_sha256)
                  _ = maybe_record_pg_meta(tid, skey, safe_name, total_bytes, actual_sha256)

                  {:ok,
                   %{
                     "name" => safe_name,
                     "size_bytes" => total_bytes,
                     "sha256" => actual_sha256
                   }, next_state}
                else
                  _ = :file.delete(String.to_charlist(tmp))
                  {:error, :invalid_artifact_name, next_state}
                end

              {:error, :artifact_sha256_mismatch} ->
                _ = :file.delete(String.to_charlist(tmp))
                {:error, :artifact_sha256_mismatch, next_state}
            end

          {:error, reason, next_state} ->
            _ = :file.close(io)
            _ = :file.delete(String.to_charlist(tmp))
            {:error, reason, next_state}
        end

      {:error, _} ->
        {:error, :invalid_artifact_name, reader_state}
    end
  end

  defp pump_artifact_chunks(io, hash_ctx, acc_bytes, max_bytes, state, reader_fun) do
    case reader_fun.(state) do
      {:more, chunk, next_state} when is_binary(chunk) ->
        next_bytes = acc_bytes + byte_size(chunk)

        if next_bytes > max_bytes do
          {:error, :artifact_too_large, next_state}
        else
          case :file.write(io, chunk) do
            :ok ->
              next_hash = :crypto.hash_update(hash_ctx, chunk)
              pump_artifact_chunks(io, next_hash, next_bytes, max_bytes, next_state, reader_fun)

            {:error, _} ->
              {:error, :invalid_artifact_name, next_state}
          end
        end

      {:done, chunk, next_state} when is_binary(chunk) ->
        next_bytes = acc_bytes + byte_size(chunk)

        if next_bytes > max_bytes do
          {:error, :artifact_too_large, next_state}
        else
          case :file.write(io, chunk) do
            :ok ->
              next_hash = :crypto.hash_update(hash_ctx, chunk)
              {:ok, next_hash, next_bytes, next_state}

            {:error, _} ->
              {:error, :invalid_artifact_name, next_state}
          end
        end

      {:error, _reason, next_state} ->
        {:error, :invalid_artifact_name, next_state}
    end
  end

  defp verify_expected_header_sha256(nil, _actual), do: :ok

  defp verify_expected_header_sha256(raw, actual) when is_binary(raw) do
    trimmed = raw |> String.trim() |> String.downcase()

    cond do
      trimmed == "" ->
        :ok

      Regex.match?(@sha256_hex_regex, trimmed) and trimmed == actual ->
        :ok

      true ->
        {:error, :artifact_sha256_mismatch}
    end
  end

  defp verify_expected_header_sha256(_, _actual), do: {:error, :artifact_sha256_mismatch}

  def read_for_job(job_id, requested_name) do
    with {:ok, %{name: name, size_bytes: size, stream: stream}} <-
           open_stream_for_job(job_id, requested_name) do
      binary = Enum.into(stream, <<>>)
      {:ok, %{name: name, size_bytes: size, data: binary}}
    end
  end

  @doc """
  Grava o SHA-256 do artefato recém-copiado e, se o backend S3 estiver ligado,
  envia o objeto em streaming. Sem variáveis S3 não há chamada de rede.
  """
  def persist_archived(file_path) when is_binary(file_path) do
    with true <- inside_root?(file_path, base_dir()),
         {:ok, %File.Stat{type: :regular, size: size}} <- File.lstat(file_path),
         hash when is_binary(hash) <- sha256_file(file_path),
         :ok <- write_sidecar(file_path, hash) do
      _ = maybe_upload(file_path, hash)

      case parse_artifact_path_parts(file_path) do
        {:ok, tid, skey, name} ->
          _ = maybe_record_pg_meta(tid, skey, name, size, hash)

        :error ->
          :ok
      end

      {:ok, hash}
    else
      _ -> {:error, :invalid_artifact}
    end
  end

  def persist_archived(_), do: {:error, :invalid_artifact}

  def sidecar_name?(name) when is_binary(name) do
    String.starts_with?(name, ".") and
      (String.ends_with?(name, ".sha256") or String.ends_with?(name, ".meta.json"))
  end

  def sidecar_name?(_), do: false

  # --- Local + Manifest + S3 Resolution ---

  defp local_step_artifact_names(tid, skey) do
    with {:ok, run_path, step_path} <- step_dir(tid, skey),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(run_path),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(step_path),
         {:ok, entries} <- File.ls(step_path) do
      Enum.reduce(entries, MapSet.new(), fn entry, acc ->
        cond do
          valid_artifact_name?(entry) and
              match?({:ok, %File.Stat{type: :regular}}, File.lstat(Path.join(step_path, entry))) ->
            MapSet.put(acc, entry)

          true ->
            case parse_meta_filename(entry) do
              {:ok, art_name} ->
                if match?(
                     {:ok, %File.Stat{type: :regular}},
                     File.lstat(Path.join(step_path, entry))
                   ) do
                  MapSet.put(acc, art_name)
                else
                  acc
                end

              :error ->
                acc
            end
        end
      end)
    else
      _ -> MapSet.new()
    end
  end

  defp local_step_items_map(tid, skey) do
    with {:ok, run_path, step_path} <- step_dir(tid, skey),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(run_path),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(step_path),
         {:ok, entries} <- File.ls(step_path) do
      regular_map =
        Enum.reduce(entries, %{}, fn entry, acc ->
          if valid_artifact_name?(entry) do
            file_path = Path.join(step_path, entry)

            case File.lstat(file_path) do
              {:ok, %File.Stat{type: :regular, size: size}} ->
                Map.put(acc, entry, %{
                  name: entry,
                  size_bytes: size,
                  sha256: fingerprint_for(file_path)
                })

              _ ->
                acc
            end
          else
            acc
          end
        end)

      Enum.reduce(entries, regular_map, fn entry, acc ->
        case parse_meta_filename(entry) do
          {:ok, art_name} ->
            if Map.has_key?(acc, art_name) do
              acc
            else
              case read_meta_manifest(Path.join(step_path, entry), art_name) do
                {:ok, item} -> Map.put(acc, art_name, item)
                :error -> acc
              end
            end

          :error ->
            acc
        end
      end)
    else
      _ -> %{}
    end
  end

  defp local_upstream_items_map(trigger_id, exclude_step_key) do
    with {:ok, run_path} <- run_dir(trigger_id),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(run_path),
         {:ok, step_entries} <- File.ls(run_path) do
      step_entries
      |> Enum.filter(&(safe_segment?(&1) and &1 != exclude_step_key))
      |> Enum.sort()
      |> Enum.reduce(%{}, fn sk, acc ->
        tid_items = local_step_items_map(trigger_id, sk)

        Enum.reduce(tid_items, acc, fn {fname, meta}, inner_acc ->
          Map.put(inner_acc, {sk, fname}, %{
            "step_key" => sk,
            "name" => fname,
            "size_bytes" => meta.size_bytes,
            "sha256" => meta.sha256
          })
        end)
      end)
    else
      _ -> %{}
    end
  end

  defp parse_meta_filename(entry) when is_binary(entry) do
    if String.starts_with?(entry, ".") and String.ends_with?(entry, ".meta.json") and
         byte_size(entry) > 11 do
      art_name = binary_part(entry, 1, byte_size(entry) - 11)
      if valid_artifact_name?(art_name), do: {:ok, art_name}, else: :error
    else
      :error
    end
  end

  defp read_meta_manifest(meta_path, expected_name) do
    with {:ok, %File.Stat{type: :regular, size: sz}} when sz > 0 and sz <= 4096 <-
           File.lstat(meta_path),
         {:ok, raw} <- File.read(meta_path),
         {:ok, decoded} when is_map(decoded) <- Jason.decode(raw),
         name when name == expected_name <- decoded["name"] || expected_name,
         size when is_integer(size) and size >= 0 <- decoded["size_bytes"],
         sha when is_binary(sha) <- decoded["sha256"],
         true <- valid_sha256_hex?(sha) do
      {:ok, %{name: expected_name, size_bytes: size, sha256: normalize_sha256(sha)}}
    else
      _ -> :error
    end
  end

  defp write_local_s3_manifest(tid, skey, requested_name, size_bytes, clean_sha) do
    with {:ok, run_path, step_path} <- step_dir(tid, skey),
         dest = Path.join(step_path, requested_name),
         true <- inside_root?(dest, base_dir()),
         :ok <- ensure_safe_step_dir(run_path, step_path) do
      meta_path = Path.join(step_path, "." <> requested_name <> ".meta.json")

      payload =
        Jason.encode!(%{
          "name" => requested_name,
          "size_bytes" => size_bytes,
          "sha256" => clean_sha,
          "s3_only" => true
        })

      if inside_root?(meta_path, base_dir()) do
        _ = File.write(meta_path, payload <> "\n")
      end

      _ = write_sidecar(dest, clean_sha)
      :ok
    else
      _ -> :ok
    end
  end

  defp resolve_expected_sha256(tid, skey, requested_name) do
    from_pg =
      if storage_postgres?() do
        case pg_get_artifact_meta(tid, skey, requested_name) do
          %{sha256: sha} when is_binary(sha) ->
            if valid_sha256_hex?(sha), do: {:ok, normalize_sha256(sha)}, else: :error

          _ ->
            :error
        end
      else
        :error
      end

    case from_pg do
      {:ok, _} = ok ->
        ok

      :error ->
        case resolve_local_expected_sha256(tid, skey, requested_name) do
          {:ok, _} = ok ->
            ok

          :error ->
            fetch_s3_sidecar_sha256(object_key(tid, skey, requested_name))
        end
    end
  end

  defp resolve_local_expected_sha256(tid, skey, requested_name) do
    with {:ok, _run_path, step_path} <- step_dir(tid, skey),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(step_path) do
      dest = Path.join(step_path, requested_name)
      meta_path = Path.join(step_path, "." <> requested_name <> ".meta.json")

      case read_sidecar(dest) do
        {:ok, sha} ->
          {:ok, sha}

        :error ->
          case read_meta_manifest(meta_path, requested_name) do
            {:ok, %{sha256: sha}} ->
              {:ok, sha}

            :error ->
              case File.lstat(dest) do
                {:ok, %File.Stat{type: :regular}} -> {:ok, sha256_file(dest)}
                _ -> :error
              end
          end
      end
    else
      _ -> :error
    end
  end

  defp fetch_s3_sidecar_sha256(key) do
    case WallyWest.ArtifactS3.get_object(key <> ".sha256") do
      {:ok, raw_hash} when is_binary(raw_hash) ->
        expected = normalize_sha256(raw_hash)
        if valid_sha256_hex?(expected), do: {:ok, expected}, else: :error

      _ ->
        :error
    end
  end

  defp open_local_or_s3(tid, skey, requested_name) do
    case open_local(tid, skey, requested_name) do
      {:ok, _} = ok ->
        ok

      _ ->
        with :ok <- fetch_from_s3(tid, skey, requested_name) do
          open_local(tid, skey, requested_name)
        end
    end
  end

  defp open_local(tid, skey, requested_name) do
    with {:ok, run_path, step_path} <- step_dir(tid, skey),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(run_path),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(step_path),
         {:ok, entries} <- File.ls(step_path),
         disk_entry when is_binary(disk_entry) <-
           Enum.find(entries, &(&1 == requested_name)),
         file_path = Path.join(step_path, disk_entry),
         {:ok, %File.Stat{type: :regular, size: size}} <- File.lstat(file_path) do
      {:ok,
       %{
         name: disk_entry,
         size_bytes: size,
         sha256: fingerprint_for(file_path),
         stream: File.stream!(file_path, @chunk_bytes)
       }}
    else
      _ -> {:error, :not_found}
    end
  end

  defp fetch_from_s3(tid, skey, requested_name) do
    if WallyWest.ArtifactS3.enabled?() do
      key = object_key(tid, skey, requested_name)

      with {:ok, run_path, step_path} <- step_dir(tid, skey),
           dest = Path.join(step_path, requested_name),
           true <- inside_root?(dest, base_dir()),
           true <- valid_artifact_name?(requested_name),
           :ok <- ensure_safe_step_dir(run_path, step_path),
           true <- safe_dest_stat?(File.lstat(dest)) do
        tmp_dest = Path.join(step_path, "." <> requested_name <> ".tmp-" <> WallyWest.Ids.new())

        case WallyWest.ArtifactS3.stream_get_to_file(key, tmp_dest, max_artifact_bytes()) do
          {:ok, %{sha256: actual_sha}} ->
            case resolve_s3_verification_sha(tid, skey, requested_name, key) do
              {:ok, ^actual_sha} ->
                if safe_dest_stat?(File.lstat(dest)) and
                     :file.rename(String.to_charlist(tmp_dest), String.to_charlist(dest)) == :ok do
                  _ = :file.change_mode(String.to_charlist(dest), 0o644)
                  _ = write_sidecar(dest, actual_sha)
                  :ok
                else
                  _ = File.rm(tmp_dest)
                  {:error, :not_found}
                end

              _ ->
                _ = File.rm(tmp_dest)
                {:error, :corrupt_artifact}
            end

          {:error, :too_large} ->
            _ = File.rm(tmp_dest)
            {:error, :corrupt_artifact}

          {:error, _} ->
            _ = File.rm(tmp_dest)
            {:error, :not_found}
        end
      else
        _ -> {:error, :not_found}
      end
    else
      {:error, :disabled}
    end
  end

  defp resolve_s3_verification_sha(tid, skey, requested_name, key) do
    case fetch_s3_sidecar_sha256(key) do
      {:ok, _} = ok ->
        ok

      :error ->
        if storage_postgres?() do
          case pg_get_artifact_meta(tid, skey, requested_name) do
            %{sha256: sha} when is_binary(sha) ->
              if valid_sha256_hex?(sha), do: {:ok, normalize_sha256(sha)}, else: :error

            _ ->
              :error
          end
        else
          :error
        end
    end
  end

  defp ensure_safe_step_dir(run_path, step_path) do
    with :ok <- check_dir_or_absent(run_path),
         :ok <- check_dir_or_absent(step_path),
         :ok <- File.mkdir_p(step_path),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(run_path),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(step_path) do
      :ok
    else
      _ -> {:error, :invalid_artifact}
    end
  end

  defp check_dir_or_absent(path) do
    case File.lstat(path) do
      {:error, :enoent} -> :ok
      {:ok, %File.Stat{type: :directory}} -> :ok
      _ -> {:error, :invalid_artifact}
    end
  end

  defp safe_dest_stat?({:error, :enoent}), do: true
  defp safe_dest_stat?({:ok, %File.Stat{type: :regular}}), do: true
  defp safe_dest_stat?(_), do: false

  defp maybe_upload(file_path, sha256) do
    if WallyWest.ArtifactS3.enabled?() do
      case object_key_from_path(file_path) do
        {:ok, key} ->
          _ = WallyWest.ArtifactS3.put_file(key, file_path)
          _ = WallyWest.ArtifactS3.put_binary(key <> ".sha256", sha256 <> "\n")
          :ok

        :error ->
          :ok
      end
    else
      :ok
    end
  end

  defp object_key(tid, skey, name), do: tid <> "/" <> skey <> "/" <> name

  defp parse_artifact_path_parts(file_path) do
    expanded = Path.expand(file_path)
    base = Path.expand(base_dir())

    if String.starts_with?(expanded, base <> "/") do
      rel = Path.relative_to(expanded, base)

      case Path.split(rel) do
        [tid, skey, name] ->
          if safe_segment?(tid) and safe_segment?(skey) and valid_artifact_name?(name) do
            {:ok, tid, skey, name}
          else
            :error
          end

        _ ->
          :error
      end
    else
      :error
    end
  end

  defp object_key_from_path(file_path) do
    case parse_artifact_path_parts(file_path) do
      {:ok, tid, skey, name} -> {:ok, object_key(tid, skey, name)}
      :error -> :error
    end
  end

  defp fingerprint_for(file_path) do
    case read_sidecar(file_path) do
      {:ok, hash} -> hash
      :error -> sha256_file(file_path)
    end
  end

  defp read_sidecar(file_path) do
    sidecar = sidecar_path(file_path)

    case File.lstat(sidecar) do
      {:ok, %File.Stat{type: :regular}} ->
        case File.read(sidecar) do
          {:ok, raw} ->
            hash = normalize_sha256(raw)
            if valid_sha256_hex?(hash), do: {:ok, hash}, else: :error

          _ ->
            :error
        end

      _ ->
        :error
    end
  end

  defp write_sidecar(file_path, hash) do
    sidecar = sidecar_path(file_path)

    if inside_root?(sidecar, base_dir()) do
      File.write(sidecar, hash <> "\n")
    else
      {:error, :escape}
    end
  end

  defp sidecar_path(file_path) do
    Path.join(Path.dirname(file_path), "." <> Path.basename(file_path) <> ".sha256")
  end

  defp sha256_file(file_path) do
    file_path
    |> File.stream!(@chunk_bytes)
    |> Enum.reduce(:crypto.hash_init(:sha256), fn chunk, ctx ->
      :crypto.hash_update(ctx, chunk)
    end)
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
  end

  defp valid_sha256_hex?(sha) when is_binary(sha) do
    Regex.match?(@sha256_hex_regex, normalize_sha256(sha))
  end

  defp valid_sha256_hex?(_), do: false

  defp normalize_sha256(sha) when is_binary(sha) do
    sha |> String.trim() |> String.downcase()
  end

  defp lookup_job(job_id) do
    if Process.whereis(WallyWest.Queue) do
      WallyWest.Queue.get_job(job_id)
    else
      nil
    end
  end

  # --- Storage.Postgres Multi-Controller Metadata Bridge ---

  defp storage_postgres? do
    Code.ensure_loaded?(WallyWest.Storage) and
      function_exported?(WallyWest.Storage, :postgres?, 0) and
      WallyWest.Storage.postgres?()
  rescue
    _ -> false
  end

  defp maybe_record_pg_meta(tid, skey, name, size_bytes, sha256) do
    if storage_postgres?() do
      backend = if WallyWest.ArtifactS3.enabled?(), do: "s3", else: "local"
      pg_put_artifact_meta(tid, skey, name, size_bytes, sha256, backend)
    else
      :ok
    end
  end

  defp pg_put_artifact_meta(tid, skey, name, size_bytes, sha256, backend) do
    pg = WallyWest.Storage.Postgres

    if Code.ensure_loaded?(pg) do
      cond do
        function_exported?(pg, :put_artifact_meta, 6) ->
          apply(pg, :put_artifact_meta, [tid, skey, name, size_bytes, sha256, backend])

        function_exported?(pg, :put_artifact_meta, 5) ->
          apply(pg, :put_artifact_meta, [tid, skey, name, size_bytes, sha256])

        function_exported?(pg, :put_artifact_meta, 4) ->
          apply(pg, :put_artifact_meta, [
            tid,
            skey,
            name,
            %{size_bytes: size_bytes, sha256: sha256, storage_backend: backend}
          ])

        function_exported?(pg, :put_artifact_meta, 1) ->
          apply(pg, :put_artifact_meta, [
            %{
              trigger_id: tid,
              step_key: skey,
              name: name,
              size_bytes: size_bytes,
              sha256: sha256,
              storage_backend: backend
            }
          ])

        true ->
          :ok
      end
    else
      :ok
    end
  rescue
    _ -> :ok
  end

  defp pg_get_artifact_meta(tid, skey, name) do
    pg = WallyWest.Storage.Postgres

    if Code.ensure_loaded?(pg) and function_exported?(pg, :get_artifact_meta, 3) do
      case apply(pg, :get_artifact_meta, [tid, skey, name]) do
        {:ok, %{} = m} -> normalize_pg_step_item(m)
        %{} = m -> normalize_pg_step_item(m)
        _ -> nil
      end
    else
      nil
    end
  rescue
    _ -> nil
  end

  defp pg_list_artifacts_meta(tid, skey) do
    pg = WallyWest.Storage.Postgres

    if Code.ensure_loaded?(pg) and function_exported?(pg, :list_artifacts_meta, 2) do
      raw =
        case apply(pg, :list_artifacts_meta, [tid, skey]) do
          {:ok, list} when is_list(list) -> list
          list when is_list(list) -> list
          _ -> []
        end

      Enum.flat_map(raw, fn item ->
        case normalize_pg_step_item(item) do
          %{} = norm -> [norm]
          nil -> []
        end
      end)
    else
      []
    end
  rescue
    _ -> []
  end

  defp pg_count_artifacts_meta(tid, skey) do
    pg = WallyWest.Storage.Postgres

    if Code.ensure_loaded?(pg) and function_exported?(pg, :count_artifacts_meta, 2) do
      case apply(pg, :count_artifacts_meta, [tid, skey]) do
        {:ok, n} when is_integer(n) and n >= 0 -> n
        n when is_integer(n) and n >= 0 -> n
        _ -> length(pg_list_artifacts_meta(tid, skey))
      end
    else
      length(pg_list_artifacts_meta(tid, skey))
    end
  rescue
    _ -> 0
  end

  defp pg_list_upstream_artifacts_meta(tid, exclude_step_key) do
    pg = WallyWest.Storage.Postgres

    raw =
      cond do
        Code.ensure_loaded?(pg) and function_exported?(pg, :list_upstream_artifacts_meta, 2) ->
          case apply(pg, :list_upstream_artifacts_meta, [tid, exclude_step_key]) do
            {:ok, list} when is_list(list) -> list
            list when is_list(list) -> list
            _ -> []
          end

        Code.ensure_loaded?(pg) and function_exported?(pg, :list_upstream_artifacts_meta, 1) ->
          case apply(pg, :list_upstream_artifacts_meta, [tid]) do
            {:ok, list} when is_list(list) -> list
            list when is_list(list) -> list
            _ -> []
          end

        true ->
          []
      end

    Enum.flat_map(raw, fn item ->
      case normalize_pg_upstream_item(item) do
        %{} = norm -> [norm]
        nil -> []
      end
    end)
  rescue
    _ -> []
  end

  defp normalize_pg_step_item(m) when is_map(m) do
    name = Map.get(m, :name) || Map.get(m, "name")
    size = Map.get(m, :size_bytes) || Map.get(m, "size_bytes")
    sha = Map.get(m, :sha256) || Map.get(m, "sha256")

    if valid_artifact_name?(name) and is_integer(size) and size >= 0 and valid_sha256_hex?(sha) do
      %{name: name, size_bytes: size, sha256: normalize_sha256(sha)}
    else
      nil
    end
  end

  defp normalize_pg_step_item(_), do: nil

  defp normalize_pg_upstream_item(m) when is_map(m) do
    sk = Map.get(m, :step_key) || Map.get(m, "step_key")
    name = Map.get(m, :name) || Map.get(m, "name")
    size = Map.get(m, :size_bytes) || Map.get(m, "size_bytes")
    sha = Map.get(m, :sha256) || Map.get(m, "sha256")

    if safe_segment?(sk) and valid_artifact_name?(name) and is_integer(size) and size >= 0 and
         valid_sha256_hex?(sha) do
      %{
        "step_key" => sk,
        "name" => name,
        "size_bytes" => size,
        "sha256" => normalize_sha256(sha)
      }
    else
      nil
    end
  end

  defp normalize_pg_upstream_item(_), do: nil
end
