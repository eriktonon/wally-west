defmodule WallyWest.Artifacts do
  @moduledoc """
  Listagem, contagem, hash SHA-256 em streaming e leitura segura em chunks (`64 KiB`)
  dos artefatos arquivados por job (`<artifact_dir>/<trigger_id>/<step_key>/<name>`).

  Valida cada segmento no filesystem com `File.ls/1` + `File.lstat/1` (`type == :regular`),
  bloqueando symlinks e path traversal sem depender de taint de parâmetros HTTP.
  """

  @chunk_bytes 65_536
  @default_max_artifact_bytes 268_435_456
  @artifact_name_regex ~r/\A[A-Za-z0-9][A-Za-z0-9._-]{0,199}\z/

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

  def count_for_job(%{trigger_id: tid, step_key: skey}) do
    with {:ok, run_path, step_path} <- step_dir(tid, skey),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(run_path),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(step_path),
         {:ok, entries} <- File.ls(step_path) do
      Enum.count(entries, fn entry ->
        valid_artifact_name?(entry) and
          match?({:ok, %File.Stat{type: :regular}}, File.lstat(Path.join(step_path, entry)))
      end)
    else
      _ -> 0
    end
  end

  def count_for_job(_), do: 0

  def list_for_job(job_id) when is_binary(job_id) do
    case lookup_job(job_id) do
      nil ->
        {:error, :not_found}

      %{trigger_id: tid, step_key: skey} ->
        items =
          with {:ok, run_path, step_path} <- step_dir(tid, skey),
               {:ok, %File.Stat{type: :directory}} <- File.lstat(run_path),
               {:ok, %File.Stat{type: :directory}} <- File.lstat(step_path),
               {:ok, entries} <- File.ls(step_path) do
            entries
            |> Enum.flat_map(fn entry ->
              file_path = Path.join(step_path, entry)

              case File.lstat(file_path) do
                {:ok, %File.Stat{type: :regular, size: size}} ->
                  if valid_artifact_name?(entry) do
                    [
                      %{
                        name: entry,
                        size_bytes: size,
                        sha256: fingerprint_for(file_path)
                      }
                    ]
                  else
                    []
                  end

                _ ->
                  []
              end
            end)
            |> Enum.sort_by(& &1.name)
          else
            _ -> []
          end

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
    with {:ok, run_path} <- run_dir(trigger_id),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(run_path),
         {:ok, step_entries} <- File.ls(run_path) do
      step_entries
      |> Enum.filter(&(safe_segment?(&1) and &1 != exclude_step_key))
      |> Enum.sort()
      |> Enum.flat_map(fn sk ->
        step_path = Path.join(run_path, sk)

        with {:ok, %File.Stat{type: :directory}} <- File.lstat(step_path),
             {:ok, files} <- File.ls(step_path) do
          files
          |> Enum.filter(&valid_artifact_name?/1)
          |> Enum.sort()
          |> Enum.flat_map(fn fname ->
            fpath = Path.join(step_path, fname)

            case File.lstat(fpath) do
              {:ok, %File.Stat{type: :regular, size: size}} ->
                [
                  %{
                    "step_key" => sk,
                    "name" => fname,
                    "size_bytes" => size,
                    "sha256" => fingerprint_for(fpath)
                  }
                ]

              _ ->
                []
            end
          end)
        else
          _ -> []
        end
      end)
    else
      _ -> []
    end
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
                  _ = maybe_upload(dest)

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

      Regex.match?(~r/\A[0-9a-f]{64}\z/, trimmed) and trimmed == actual ->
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
  envia o objeto. Sem variáveis S3 não há chamada de rede.
  """
  def persist_archived(file_path) when is_binary(file_path) do
    with true <- inside_root?(file_path, base_dir()),
         {:ok, %File.Stat{type: :regular}} <- File.lstat(file_path),
         hash when is_binary(hash) <- sha256_file(file_path),
         :ok <- write_sidecar(file_path, hash) do
      _ = maybe_upload(file_path)
      {:ok, hash}
    else
      _ -> {:error, :invalid_artifact}
    end
  end

  def persist_archived(_), do: {:error, :invalid_artifact}

  def sidecar_name?(name) when is_binary(name) do
    String.starts_with?(name, ".") and String.ends_with?(name, ".sha256")
  end

  def sidecar_name?(_), do: false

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

      with {:ok, body} <- WallyWest.ArtifactS3.get_object(key),
           {:ok, verified_hash} <- verify_s3_sha256(key, body),
           {:ok, run_path, step_path} <- step_dir(tid, skey),
           true <- inside_root?(Path.join(step_path, requested_name), base_dir()),
           true <- valid_artifact_name?(requested_name),
           :ok <- ensure_safe_step_dir(run_path, step_path) do
        dest = Path.join(step_path, requested_name)
        atomic_write_verified_artifact(dest, body, verified_hash)
      else
        {:error, :corrupt_artifact} -> {:error, :corrupt_artifact}
        _ -> {:error, :not_found}
      end
    else
      {:error, :disabled}
    end
  end

  defp verify_s3_sha256(key, body) when is_binary(key) and is_binary(body) do
    case WallyWest.ArtifactS3.get_object(key <> ".sha256") do
      {:ok, raw_hash} when is_binary(raw_hash) ->
        expected = raw_hash |> String.trim() |> String.downcase()

        if Regex.match?(~r/\A[0-9a-f]{64}\z/, expected) do
          actual = :crypto.hash(:sha256, body) |> Base.encode16(case: :lower)
          if actual == expected, do: {:ok, actual}, else: {:error, :corrupt_artifact}
        else
          {:error, :corrupt_artifact}
        end

      _ ->
        {:error, :corrupt_artifact}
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

  defp atomic_write_verified_artifact(dest, body, verified_hash) do
    if safe_dest_stat?(File.lstat(dest)) do
      tmp =
        Path.join(
          Path.dirname(dest),
          "." <> Path.basename(dest) <> ".tmp-" <> WallyWest.Ids.new()
        )

      case :file.open(tmp, [:write, :raw, :exclusive, :binary]) do
        {:ok, io} ->
          try do
            File.chmod!(tmp, 0o600)
            :ok = :file.write(io, body)
            :ok = :file.close(io)
            File.rename!(tmp, dest)
            _ = write_sidecar(dest, verified_hash)
            :ok
          rescue
            _ ->
              _ = :file.close(io)
              _ = File.rm(tmp)
              {:error, :not_found}
          end

        {:error, _} ->
          {:error, :not_found}
      end
    else
      {:error, :not_found}
    end
  end

  defp safe_dest_stat?({:error, :enoent}), do: true
  defp safe_dest_stat?({:ok, %File.Stat{type: :regular}}), do: true
  defp safe_dest_stat?(_), do: false

  defp maybe_upload(file_path) do
    if WallyWest.ArtifactS3.enabled?() do
      case object_key_from_path(file_path) do
        {:ok, key} ->
          _ = WallyWest.ArtifactS3.put_file(key, file_path)
          sidecar = sidecar_path(file_path)

          if File.regular?(sidecar) do
            _ = WallyWest.ArtifactS3.put_file(key <> ".sha256", sidecar)
          end

          :ok

        :error ->
          :ok
      end
    else
      :ok
    end
  end

  defp object_key(tid, skey, name), do: tid <> "/" <> skey <> "/" <> name

  defp object_key_from_path(file_path) do
    expanded = Path.expand(file_path)
    base = Path.expand(base_dir())

    if String.starts_with?(expanded, base <> "/") do
      rel = Path.relative_to(expanded, base)
      parts = Path.split(rel)

      if length(parts) == 3 and Enum.all?(parts, &safe_segment?/1) do
        {:ok, Enum.join(parts, "/")}
      else
        :error
      end
    else
      :error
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
            hash = raw |> String.trim() |> String.downcase()

            if Regex.match?(~r/\A[0-9a-f]{64}\z/, hash) do
              {:ok, hash}
            else
              :error
            end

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

  defp lookup_job(job_id) do
    if Process.whereis(WallyWest.Queue) do
      WallyWest.Queue.get_job(job_id)
    else
      nil
    end
  end
end
