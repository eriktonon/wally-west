defmodule WallyWest.ColdArchive do
  @moduledoc """
  Arquivo frio comprimido (`0600`, `.jsonl.gz`) para runs podadas pela política de
  retenção (`archive/runs/YYYY-MM.jsonl.gz`) e segmentos rotacionados da trilha de
  auditoria (`archive/audit/audit-<YYYYMMDDTHHMMSSZ>-<sha256_12>.jsonl.gz`).

  Compatível com `:zlib.gunzip/1` nativo da OTP (mantém cada `.jsonl.gz` como stream
  GZIP único regravado atomicamente via arquivo temporário + `File.rename`, rotacionando
  novos chunks mensais acima de `8 MiB` descomprimidos).
  """

  @max_chunk_uncompressed_bytes 8 * 1024 * 1024
  @default_limit 50
  @max_limit 200
  @run_chunk_regex ~r/\A(\d{4}-\d{2})(?:-p(\d{4}))?\.jsonl\.gz\z/
  @audit_segment_regex ~r/\Aaudit-\d{8}T\d{6}Z-([0-9a-f]{12})\.jsonl\.gz\z/
  @stats_cache_key {__MODULE__, :runs_count_cache}

  def archive_root do
    Path.join(WallyWest.Audit.data_dir(), "archive")
  end

  def runs_dir do
    Path.join(archive_root(), "runs")
  end

  def audit_dir do
    Path.join(archive_root(), "audit")
  end

  def reset do
    root = archive_root()

    case File.lstat(root) do
      {:ok, %File.Stat{type: :directory}} ->
        _ = File.rm_rf(root)

      _ ->
        :ok
    end

    :persistent_term.put(@stats_cache_key, nil)
    :ok
  end

  def archive_runs([], _pipelines_by_id), do: :ok

  def archive_runs(entries, pipelines_by_id)
      when is_list(entries) and is_map(pipelines_by_id) do
    with :ok <- ensure_secure_dir(archive_root()),
         :ok <- ensure_secure_dir(runs_dir()) do
      archived_at = utc_iso()

      entries
      |> Enum.group_by(fn entry ->
        ref = Map.get(entry, :ref_at) || WallyWest.Clock.utc_now()
        Calendar.strftime(ref, "%Y-%m")
      end)
      |> Enum.each(fn {ym, month_entries} ->
        lines =
          month_entries
          |> Enum.sort_by(fn e -> {Map.get(e, :inserted_unix_us, 0), e.run_id} end, :asc)
          |> Enum.map(fn entry ->
            entry
            |> build_run_record(pipelines_by_id, archived_at)
            |> Jason.encode!()
          end)
          |> Enum.join("\n")
          |> Kernel.<>("\n")

        append_monthly_chunk(ym, lines)
      end)

      :persistent_term.put(@stats_cache_key, nil)
      :ok
    else
      _ -> :ok
    end
  end

  def list_archived_runs(opts \\ []) when is_list(opts) do
    wanted_pipeline = blank_to_nil(Keyword.get(opts, :pipeline_id))
    limit = normalize_limit(Keyword.get(opts, :limit))

    filter_fn =
      case Keyword.get(opts, :filter) do
        fun when is_function(fun, 1) -> fun
        _ -> fn _ -> true end
      end

    dir = runs_dir()

    chunks =
      dir
      |> list_run_chunk_files()
      |> Enum.sort_by(fn {ym, part, _name} -> {ym, part} end, :desc)

    {collected, _seen} =
      Enum.reduce_while(chunks, {[], MapSet.new()}, fn {_ym, _part, filename}, {acc, seen} ->
        path = Path.join(dir, filename)
        lines = read_gzip_lines(path)

        {next_acc, next_seen} =
          lines
          |> Enum.reverse()
          |> Enum.reduce_while({acc, seen}, fn line, {items, seen_ids} ->
            case decode_map(line) do
              {:ok, item} ->
                run_id = item["run_id"]

                matches_pipeline? =
                  is_nil(wanted_pipeline) or item["pipeline_id"] == wanted_pipeline

                if is_binary(run_id) and not MapSet.member?(seen_ids, run_id) and
                     matches_pipeline? and filter_fn.(item) do
                  updated_items = [item | items]
                  updated_seen = MapSet.put(seen_ids, run_id)

                  if length(updated_items) >= limit do
                    {:halt, {updated_items, updated_seen}}
                  else
                    {:cont, {updated_items, updated_seen}}
                  end
                else
                  {:cont, {items, seen_ids}}
                end

              :error ->
                {:cont, {items, seen_ids}}
            end
          end)

        if length(next_acc) >= limit do
          {:halt, {next_acc, next_seen}}
        else
          {:cont, {next_acc, next_seen}}
        end
      end)

    Enum.reverse(collected)
  end

  def archive_audit_segment(source_file) when is_binary(source_file) do
    max_audit_bytes = WallyWest.LogStore.max_uncompressed_bytes()

    case File.lstat(source_file) do
      {:ok, %File.Stat{type: :regular, size: size}} when size > 0 and size <= max_audit_bytes ->
        with {:ok, raw_bytes} <- File.read(source_file),
             true <- byte_size(raw_bytes) > 0,
             :ok <- ensure_secure_dir(archive_root()),
             :ok <- ensure_secure_dir(audit_dir()) do
          sha12 =
            :crypto.hash(:sha256, raw_bytes)
            |> Base.encode16(case: :lower)
            |> binary_part(0, 12)

          if audit_hash_already_sealed?(sha12) do
            :ok
          else
            ts = Calendar.strftime(WallyWest.Clock.utc_now(), "%Y%m%dT%H%M%SZ")
            filename = "audit-#{ts}-#{sha12}.jsonl.gz"
            final_path = Path.join(audit_dir(), filename)

            tmp_path =
              Path.join(audit_dir(), ".#{filename}.tmp.#{System.unique_integer([:positive])}")

            gz = :zlib.gzip(raw_bytes)

            case write_atomic_regular(tmp_path, final_path, gz) do
              :ok ->
                if WallyWest.ArtifactS3.enabled?() do
                  _ = WallyWest.ArtifactS3.put_file("archive/audit/" <> filename, final_path)
                end

                :ok

              _ ->
                :ok
            end
          end
        else
          _ -> :ok
        end

      _ ->
        :ok
    end
  end

  def archive_audit_segment(_), do: :ok

  def stats do
    %{
      archived_runs_count: count_archived_runs(),
      archived_audit_segments_count: count_archived_audit_segments()
    }
  end

  # --- Internal Helpers ---

  defp build_run_record(entry, pipelines_by_id, archived_at) do
    trigger = Map.get(entry, :trigger)
    jobs = Map.get(entry, :jobs) || []
    active_jobs = Enum.reject(jobs, &(Map.get(&1, :superseded, false) == true))
    pipeline_id = Map.get(entry, :pipeline_id)
    pipeline = Map.get(pipelines_by_id, pipeline_id)
    steps = WallyWest.Run.graph_steps(trigger, pipeline, jobs)
    status = WallyWest.Run.derive(%{steps: steps}, jobs)
    by_key = Map.new(active_jobs, &{&1.step_key, &1})

    started_dt =
      earliest_dt(Enum.map(active_jobs, &Map.get(&1, :started_at))) ||
        (trigger && Map.get(trigger, :inserted_at)) ||
        earliest_dt(Enum.map(active_jobs, &Map.get(&1, :inserted_at)))

    finished_dt =
      latest_dt(Enum.map(active_jobs, &Map.get(&1, :finished_at))) ||
        Map.get(entry, :ref_at)

    duration_ms =
      if match?(%DateTime{}, started_dt) and match?(%DateTime{}, finished_dt) do
        max(DateTime.diff(finished_dt, started_dt, :millisecond), 0)
      else
        nil
      end

    steps_summary =
      Enum.map(steps, fn step ->
        job = Map.get(by_key, step.key)

        %{
          "key" => step.key,
          "status" => (job && job.status) || "skipped",
          "exit_code" => job && Map.get(job, :exit_code),
          "duration_ms" => if(job, do: WallyWest.Queue.duration_ms(job), else: nil),
          "runner_name" => job && Map.get(job, :runner_name)
        }
      end)

    %{
      "run_id" => entry.run_id,
      "pipeline_id" => pipeline_id,
      "pipeline_name" => (pipeline && Map.get(pipeline, :name)) || pipeline_id,
      "status" => status,
      "kind" => trigger && Map.get(trigger, :kind),
      "branch" => trigger && (Map.get(trigger, :branch) || Map.get(trigger, :revision)),
      "revision" => trigger && Map.get(trigger, :revision),
      "triggered_by" => sanitize_triggered_by(trigger && Map.get(trigger, :triggered_by)),
      "started_at" => iso_or_nil(started_dt),
      "finished_at" => iso_or_nil(finished_dt),
      "duration_ms" => duration_ms,
      "jobs_count" => length(active_jobs),
      "steps_summary" => steps_summary,
      "archived_at" => archived_at
    }
  end

  defp append_monthly_chunk(ym, new_lines) do
    dir = runs_dir()

    month_chunks =
      dir
      |> list_run_chunk_files()
      |> Enum.filter(fn {chunk_ym, _part, _name} -> chunk_ym == ym end)
      |> Enum.sort_by(fn {_ym, part, _name} -> part end, :desc)

    {target_filename, existing_plain} =
      case month_chunks do
        [{^ym, part, latest_name} | _] ->
          latest_path = Path.join(dir, latest_name)
          existing = read_gzip_raw(latest_path)

          if byte_size(existing) > 0 and
               byte_size(existing) + byte_size(new_lines) > @max_chunk_uncompressed_bytes do
            next_name = "#{ym}-p#{pad4(part + 1)}.jsonl.gz"
            {next_name, ""}
          else
            {latest_name, existing}
          end

        [] ->
          {"#{ym}.jsonl.gz", ""}
      end

    combined =
      if existing_plain == "" or String.ends_with?(existing_plain, "\n") do
        existing_plain <> new_lines
      else
        existing_plain <> "\n" <> new_lines
      end

    final_path = Path.join(dir, target_filename)
    tmp_path = Path.join(dir, ".#{target_filename}.tmp.#{System.unique_integer([:positive])}")
    gz = :zlib.gzip(combined)

    case write_atomic_regular(tmp_path, final_path, gz) do
      :ok ->
        if WallyWest.ArtifactS3.enabled?() do
          _ = WallyWest.ArtifactS3.put_file("archive/runs/" <> target_filename, final_path)
        end

        :ok

      _ ->
        :ok
    end
  end

  defp list_run_chunk_files(dir) do
    case File.ls(dir) do
      {:ok, entries} ->
        Enum.flat_map(entries, fn name ->
          case Regex.run(@run_chunk_regex, name) do
            [_, ym] ->
              maybe_regular_chunk(dir, name, ym, 1)

            [_, ym, "", _] ->
              maybe_regular_chunk(dir, name, ym, 1)

            [_, ym, part_str] ->
              case Integer.parse(part_str) do
                {p, ""} when p >= 1 -> maybe_regular_chunk(dir, name, ym, p)
                _ -> []
              end

            _ ->
              []
          end
        end)

      _ ->
        []
    end
  end

  defp maybe_regular_chunk(dir, name, ym, part) do
    path = Path.join(dir, name)

    case File.lstat(path) do
      {:ok, %File.Stat{type: :regular}} -> [{ym, part, name}]
      _ -> []
    end
  end

  defp count_archived_runs do
    dir = runs_dir()
    chunks = list_run_chunk_files(dir)

    if chunks == [] do
      0
    else
      fingerprint =
        Enum.map(chunks, fn {_ym, _part, name} ->
          path = Path.join(dir, name)

          case File.lstat(path) do
            {:ok, %File.Stat{size: sz, mtime: mt}} -> {name, sz, mt}
            _ -> {name, 0, nil}
          end
        end)
        |> Enum.sort()

      case :persistent_term.get(@stats_cache_key, nil) do
        {^fingerprint, cached_count} when is_integer(cached_count) ->
          cached_count

        _ ->
          total =
            Enum.reduce(chunks, 0, fn {_ym, _part, name}, acc ->
              acc + length(read_gzip_lines(Path.join(dir, name)))
            end)

          :persistent_term.put(@stats_cache_key, {fingerprint, total})
          total
      end
    end
  end

  defp count_archived_audit_segments do
    dir = audit_dir()

    case File.ls(dir) do
      {:ok, entries} ->
        Enum.count(entries, fn name ->
          Regex.match?(@audit_segment_regex, name) and
            match?({:ok, %File.Stat{type: :regular}}, File.lstat(Path.join(dir, name)))
        end)

      _ ->
        0
    end
  end

  defp audit_hash_already_sealed?(sha12) do
    dir = audit_dir()

    case File.ls(dir) do
      {:ok, entries} ->
        Enum.any?(entries, fn name ->
          case Regex.run(@audit_segment_regex, name) do
            [_, ^sha12] ->
              match?({:ok, %File.Stat{type: :regular}}, File.lstat(Path.join(dir, name)))

            _ ->
              false
          end
        end)

      _ ->
        false
    end
  end

  defp read_gzip_raw(path) do
    max_in = WallyWest.LogStore.max_compressed_bytes()

    case File.lstat(path) do
      {:ok, %File.Stat{type: :regular, size: sz}} when sz > 0 and sz <= max_in ->
        case File.read(path) do
          {:ok, gz} -> WallyWest.LogStore.safe_gunzip(gz)
          _ -> ""
        end

      _ ->
        ""
    end
  end

  defp read_gzip_lines(path) do
    raw = read_gzip_raw(path)
    if raw == "", do: [], else: String.split(raw, "\n", trim: true)
  end

  defp decode_map(line) do
    case Jason.decode(line) do
      {:ok, map} when is_map(map) -> {:ok, map}
      _ -> :error
    end
  end

  defp sanitize_triggered_by(nil), do: nil

  defp sanitize_triggered_by(%{} = tb) do
    %{
      "method" => tb[:method] || tb["method"],
      "principal_id" => tb[:principal_id] || tb["principal_id"],
      "email" => tb[:email] || tb["email"],
      "roles" => List.wrap(tb[:roles] || tb["roles"] || []) |> Enum.map(&to_string/1)
    }
  end

  defp sanitize_triggered_by(_), do: nil

  defp earliest_dt(dts) do
    dts
    |> Enum.filter(&match?(%DateTime{}, &1))
    |> Enum.sort(DateTime)
    |> List.first()
  end

  defp latest_dt(dts) do
    dts
    |> Enum.filter(&match?(%DateTime{}, &1))
    |> Enum.sort({:desc, DateTime})
    |> List.first()
  end

  defp iso_or_nil(%DateTime{} = dt), do: dt |> DateTime.truncate(:second) |> DateTime.to_iso8601()
  defp iso_or_nil(_), do: nil

  defp utc_iso do
    WallyWest.Clock.utc_now()
    |> DateTime.truncate(:second)
    |> DateTime.to_iso8601()
  end

  defp pad4(n) when is_integer(n) do
    n |> Integer.to_string() |> String.pad_leading(4, "0")
  end

  defp normalize_limit(nil), do: @default_limit
  defp normalize_limit(""), do: @default_limit
  defp normalize_limit(n) when is_integer(n) and n >= 1, do: min(n, @max_limit)
  defp normalize_limit(n) when is_integer(n), do: @default_limit

  defp normalize_limit(raw) when is_binary(raw) do
    case Integer.parse(String.trim(raw)) do
      {n, ""} when n >= 1 -> min(n, @max_limit)
      _ -> @default_limit
    end
  end

  defp normalize_limit(_), do: @default_limit

  defp blank_to_nil(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp blank_to_nil(_), do: nil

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
