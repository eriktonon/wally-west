defmodule WallyWest.LogStore do
  @moduledoc """
  Offload transparente de logs terminais em arquivos comprimidos GZIP (`0600`)
  fora do DETS (`<data_dir>/logs/<safe_trigger_id>/<safe_job_id>.log.gz`), com
  espelhamento S3/MinIO opcional via `WallyWest.ArtifactS3`.

  - Zero path traversal / symlink following: valida IDs via regex estrita
    `\\A[A-Za-z0-9_-]{1,80}\\z` e verifica `File.lstat/1` (`type == :directory` / `:regular`).
  - Hidratação sob demanda transparente para `GET /api/v1/jobs/:id` e `GET /api/v1/jobs/:id/log`.
  """

  @safe_id_regex ~r/\A[A-Za-z0-9_-]{1,80}\z/
  @terminal_statuses ~w(succeeded failed cancelled)
  @max_compressed_bytes 16 * 1024 * 1024
  @min_max_uncompressed_bytes 32 * 1024 * 1024
  @hard_max_uncompressed_bytes 128 * 1024 * 1024

  def base_dir do
    Path.join(WallyWest.Audit.data_dir(), "logs")
  end

  def valid_id?(id) when is_binary(id) do
    not String.contains?(id, "..") and Regex.match?(@safe_id_regex, id)
  end

  def valid_id?(_), do: false

  def s3_key(trigger_id, job_id) do
    "logs/#{trigger_id}/#{job_id}.log.gz"
  end

  def job_log_path(trigger_id, job_id) do
    if valid_id?(trigger_id) and valid_id?(job_id) do
      {:ok, Path.join([base_dir(), trigger_id, job_id <> ".log.gz"])}
    else
      :error
    end
  end

  def put(trigger_id, job_id, raw_log)
      when is_binary(trigger_id) and is_binary(job_id) and is_binary(raw_log) do
    if valid_id?(trigger_id) and valid_id?(job_id) do
      with :ok <- ensure_secure_dir(base_dir()),
           run_dir = Path.join(base_dir(), trigger_id),
           :ok <- ensure_secure_dir(run_dir) do
        gz = :zlib.gzip(raw_log)
        final_path = Path.join(run_dir, job_id <> ".log.gz")
        tmp_path = Path.join(run_dir, ".#{job_id}.tmp.#{System.unique_integer([:positive])}")

        case write_atomic_regular(tmp_path, final_path, gz) do
          :ok ->
            maybe_replicate_s3(trigger_id, job_id, final_path)
            :ok

          {:error, _} = err ->
            err
        end
      end
    else
      {:error, :invalid_id}
    end
  end

  def put(_, _, _), do: {:error, :invalid_id}

  def read(trigger_id, job_id) when is_binary(trigger_id) and is_binary(job_id) do
    if valid_id?(trigger_id) and valid_id?(job_id) do
      case read_local(trigger_id, job_id) do
        {:ok, gz_bytes} ->
          safe_gunzip(gz_bytes)

        :missing ->
          read_s3_fallback(trigger_id, job_id)
      end
    else
      ""
    end
  end

  def read(_, _), do: ""

  def resolve_log(%{} = job) do
    case Map.get(job, :log) do
      bin when is_binary(bin) ->
        bin

      nil ->
        if Map.get(job, :log_offloaded) == true do
          read(Map.get(job, :trigger_id), Map.get(job, :id))
        else
          ""
        end

      _ ->
        ""
    end
  end

  def resolve_log(_), do: ""

  def hydrate_job(nil), do: nil

  def hydrate_job(%{} = job) do
    if Map.get(job, :log_offloaded) == true and is_nil(Map.get(job, :log)) do
      %{job | log: read(Map.get(job, :trigger_id), Map.get(job, :id))}
    else
      job
    end
  end

  def offload_terminal_job(%{} = job) do
    if WallyWest.TieredStorage.enabled?() do
      compact_job(job)
    else
      job
    end
  end

  def compact_job(%{} = job) do
    status = Map.get(job, :status)
    raw_log = Map.get(job, :log)
    trigger_id = Map.get(job, :trigger_id)
    job_id = Map.get(job, :id)

    if status in @terminal_statuses and is_binary(raw_log) and byte_size(raw_log) > 0 and
         valid_id?(trigger_id) and valid_id?(job_id) do
      bytes = byte_size(raw_log)
      lines = WallyWest.Events.count_lines(raw_log)
      sha = :crypto.hash(:sha256, raw_log) |> Base.encode16(case: :lower)

      case put(trigger_id, job_id, raw_log) do
        :ok ->
          Map.merge(job, %{
            log: nil,
            log_offloaded: true,
            log_bytes: bytes,
            log_lines: lines,
            log_sha256: sha
          })

        _ ->
          job
      end
    else
      job
    end
  end

  def delete_run(trigger_id) when is_binary(trigger_id) do
    trimmed = String.trim(trigger_id)

    if valid_id?(trimmed) do
      root = base_dir()

      case find_dir_entry(root, trimmed) do
        {:ok, run_dir} ->
          case File.lstat(run_dir) do
            {:ok, %File.Stat{type: :directory}} ->
              _ = File.rm_rf(run_dir)
              :ok

            _ ->
              :ok
          end

        :missing ->
          :ok
      end

      if WallyWest.ArtifactS3.enabled?() do
        _ = WallyWest.ArtifactS3.delete_run("logs/" <> trimmed)
      end
    end

    :ok
  end

  def delete_run(_), do: :ok

  def reset do
    root = base_dir()

    case File.lstat(root) do
      {:ok, %File.Stat{type: :directory}} ->
        _ = File.rm_rf(root)
        :ok

      _ ->
        :ok
    end
  end

  def max_uncompressed_bytes do
    configured = WallyWest.Queue.max_log_bytes() + 1_048_576

    configured
    |> max(@min_max_uncompressed_bytes)
    |> min(@hard_max_uncompressed_bytes)
  end

  def max_compressed_bytes(max_out \\ max_uncompressed_bytes())
      when is_integer(max_out) and max_out > 0 do
    max(@max_compressed_bytes, div(max_out, 2))
  end

  def safe_gunzip(gz_bytes, max_out \\ max_uncompressed_bytes())

  def safe_gunzip(gz_bytes, max_out)
      when is_binary(gz_bytes) and is_integer(max_out) and max_out > 0 do
    max_in = max_compressed_bytes(max_out)

    if byte_size(gz_bytes) == 0 or byte_size(gz_bytes) > max_in do
      ""
    else
      z = :zlib.open()

      try do
        :ok = :zlib.inflateInit(z, 31)
        inflate_bounded(z, gz_bytes, [], 0, max_out)
      rescue
        _ -> ""
      catch
        _, _ -> ""
      after
        _ = :zlib.close(z)
      end
    end
  end

  def safe_gunzip(_, _), do: ""

  defp inflate_bounded(z, input, acc, total, max_out) do
    case :zlib.safeInflate(z, input) do
      {:continue, chunk} ->
        len = IO.iodata_length(chunk)
        next_total = total + len

        if next_total > max_out or (input == [] and len == 0) do
          ""
        else
          inflate_bounded(z, [], [acc, chunk], next_total, max_out)
        end

      {:finished, chunk} ->
        next_total = total + IO.iodata_length(chunk)

        if next_total > max_out do
          ""
        else
          :ok = :zlib.inflateEnd(z)
          IO.iodata_to_binary([acc, chunk])
        end
    end
  end

  defp read_local(trigger_id, job_id) do
    root = base_dir()
    wanted_file = job_id <> ".log.gz"
    max_in = max_compressed_bytes()

    with {:ok, run_dir} <- find_dir_entry(root, trigger_id),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(run_dir),
         {:ok, file_path} <- find_dir_entry(run_dir, wanted_file),
         {:ok, %File.Stat{type: :regular, size: sz}} when sz > 0 and sz <= max_in <-
           File.lstat(file_path),
         {:ok, bytes} <- File.read(file_path) do
      {:ok, bytes}
    else
      _ -> :missing
    end
  end

  defp read_s3_fallback(trigger_id, job_id) do
    if WallyWest.ArtifactS3.enabled?() do
      case WallyWest.ArtifactS3.get_object(s3_key(trigger_id, job_id)) do
        {:ok, gz_bytes} when is_binary(gz_bytes) -> safe_gunzip(gz_bytes)
        _ -> ""
      end
    else
      ""
    end
  end

  defp maybe_replicate_s3(trigger_id, job_id, local_path) do
    if WallyWest.ArtifactS3.enabled?() do
      _ = WallyWest.ArtifactS3.put_file(s3_key(trigger_id, job_id), local_path)
    end

    :ok
  end

  defp find_dir_entry(dir, wanted) do
    case File.ls(dir) do
      {:ok, entries} ->
        case Enum.find(entries, &(&1 == wanted)) do
          match when is_binary(match) -> {:ok, Path.join(dir, match)}
          nil -> :missing
        end

      _ ->
        :missing
    end
  end

  defp ensure_secure_dir(dir) do
    case File.lstat(dir) do
      {:ok, %File.Stat{type: :directory}} ->
        _ = File.chmod(dir, 0o700)
        :ok

      {:ok, _other} ->
        {:error, :not_a_directory}

      {:error, :enoent} ->
        case File.mkdir_p(dir) do
          :ok ->
            _ = File.chmod(dir, 0o700)
            :ok

          {:error, _} = err ->
            err
        end

      {:error, _} = err ->
        err
    end
  end

  defp write_atomic_regular(tmp_path, final_path, bytes) do
    case File.lstat(final_path) do
      {:ok, %File.Stat{type: type}} when type != :regular ->
        {:error, :refusing_non_regular_target}

      _ ->
        case File.write(tmp_path, bytes) do
          :ok ->
            _ = File.chmod(tmp_path, 0o600)

            case File.rename(tmp_path, final_path) do
              :ok ->
                _ = File.chmod(final_path, 0o600)
                :ok

              {:error, _} = err ->
                _ = File.rm(tmp_path)
                err
            end

          {:error, _} = err ->
            _ = File.rm(tmp_path)
            err
        end
    end
  end
end
