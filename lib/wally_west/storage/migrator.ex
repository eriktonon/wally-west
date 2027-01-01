defmodule WallyWest.Storage.Migrator do
  @moduledoc """
  Migração online/offline idempotente `DETS -> PostgreSQL` do Wally West (`v1.0` Cluster HA).

  Preserva envelopes `AES-256-GCM` do Cofre (`wally-integrations.dets`) intactos sem
  descriptografar segredos em texto claro, sela `plugin-sts-keys.json` com `HKDF-SHA256` +
  `AES-256-GCM`, desduplica `audit.jsonl(.1)` por digest determinístico e valida contagens
  e `integrity_sha256` ao final.
  """

  require Logger

  alias WallyWest.Storage
  alias WallyWest.Storage.Postgres

  @chunk_bytes 65_536
  @sts_aad "plugin-sts-keys:v1"

  @doc """
  Executa a migração completa dos arquivos locais DETS/JSONL/artefatos para PostgreSQL.
  """
  @spec migrate_dets_to_postgres(keyword() | map()) :: {:ok, map()} | {:error, term()}
  def migrate_dets_to_postgres(opts \\ []) do
    started_ms = System.monotonic_time(:millisecond)
    norm_opts = normalize_opts(opts)
    paths = resolve_source_paths(norm_opts)

    maybe_flush_live_queue()

    with {:ok, conn_spec} <- acquire_target_connection(norm_opts) do
      try do
        :ok = Postgres.migrate!(conn_spec.conn)

        with {:ok, store_stats} <- migrate_queue_dets(conn_spec.conn, paths.store_path),
             {:ok, vault_stats} <-
               migrate_vault_dets(conn_spec.conn, paths.integrations_store_path),
             {:ok, runner_stats} <-
               migrate_runners_dets(conn_spec.conn, paths.runners_store_path),
             {:ok, audit_stats} <- migrate_audit_files(conn_spec.conn, paths.audit_path),
             {:ok, plugin_stats} <- migrate_plugins_and_sts(conn_spec.conn, paths.data_dir),
             {:ok, artifact_stats} <- migrate_artifacts_meta(conn_spec.conn, paths.artifact_dir),
             {:ok, verified?} <-
               verify_migration(
                 conn_spec.conn,
                 store_stats,
                 vault_stats,
                 runner_stats,
                 audit_stats,
                 artifact_stats
               ) do
          integrity_sha256 =
            compute_integrity_digest(
              store_stats,
              vault_stats,
              runner_stats,
              audit_stats,
              plugin_stats,
              artifact_stats
            )

          duration_ms = max(System.monotonic_time(:millisecond) - started_ms, 0)

          report = %{
            "status" => "migrated",
            "verified" => verified?,
            "pipelines_migrated" => store_stats.pipelines_count,
            "triggers_migrated" => store_stats.triggers_count,
            "jobs_migrated" => store_stats.jobs_count,
            "runners_migrated" => runner_stats.runners_count,
            "vault_entries_migrated" => vault_stats.entries_count,
            "audit_events_migrated" => audit_stats.events_count,
            "sts_keys_migrated" => plugin_stats.sts_keys_count,
            "artifacts_meta_migrated" => artifact_stats.artifacts_count,
            "integrity_sha256" => integrity_sha256,
            "duration_ms" => duration_ms
          }

          {:ok, report}
        end
      rescue
        error ->
          {:error, Exception.message(error)}
      after
        release_target_connection(conn_spec)
      end
    end
  end

  @doc """
  Entrypoint CLI para invocação offline via `bin/wally_west eval 'WallyWest.Storage.Migrator.cli_main()'`.
  Imprime o relatório JSON em `stdout` e encerra com código `0` (sucesso) ou `1` (erro).
  """
  @spec cli_main([String.t()]) :: :ok | {:error, term()} | no_return()
  def cli_main(argv \\ System.argv()) when is_list(argv) do
    _ = Application.ensure_all_started(:crypto)
    _ = Application.ensure_all_started(:ssl)
    _ = Application.ensure_all_started(:jason)
    _ = Application.ensure_all_started(:postgrex)

    {parsed, _rest, _invalid} =
      OptionParser.parse(argv,
        switches: [
          from: :string,
          to: :string,
          database_url: :string,
          store_path: :string,
          integrations_store_path: :string,
          runners_store_path: :string,
          audit_path: :string,
          data_dir: :string,
          artifact_dir: :string,
          no_halt: :boolean
        ]
      )

    from_drv = String.downcase(String.trim(Keyword.get(parsed, :from, "dets")))
    to_drv = String.downcase(String.trim(Keyword.get(parsed, :to, "postgres")))

    result =
      if from_drv == "dets" and to_drv in ["postgres", "postgresql"] do
        migrate_dets_to_postgres(parsed)
      else
        {:error, {:unsupported_migration_direction, from_drv, to_drv}}
      end

    no_halt? =
      Keyword.get(parsed, :no_halt, false) == true or
        (Code.ensure_loaded?(ExUnit.Server) and Process.whereis(ExUnit.Server) != nil)

    case result do
      {:ok, report} ->
        IO.puts(Jason.encode!(report))
        if no_halt?, do: :ok, else: System.halt(0)

      {:error, reason} ->
        err_payload = %{
          "status" => "error",
          "verified" => false,
          "error" => format_reason(reason)
        }

        IO.puts(Jason.encode!(err_payload))
        if no_halt?, do: {:error, reason}, else: System.halt(1)
    end
  end

  # --- Target Connection Management ---

  defp acquire_target_connection(opts) do
    explicit_url = opt_str(Keyword.get(opts, :database_url))
    pool_pid = Process.whereis(Postgres.pool_name())

    cond do
      is_binary(explicit_url) ->
        with {:ok, db_cfg} <- Storage.database_config(%{"WALLY_DATABASE_URL" => explicit_url}),
             {:ok, pid} <- Postgrex.start_link(Keyword.put(db_cfg, :pool_size, 2)) do
          {:ok, %{conn: pid, temporary?: true}}
        end

      is_pid(pool_pid) ->
        {:ok, %{conn: Postgres.pool_name(), temporary?: false}}

      true ->
        with {:ok, db_cfg} <- Storage.database_config(),
             {:ok, pid} <- Postgrex.start_link(Keyword.put(db_cfg, :pool_size, 2)) do
          {:ok, %{conn: pid, temporary?: true}}
        end
    end
  end

  defp release_target_connection(%{temporary?: true, conn: pid}) when is_pid(pid) do
    if Process.alive?(pid) do
      GenServer.stop(pid, :normal, 5_000)
    end

    :ok
  catch
    :exit, _ -> :ok
  end

  defp release_target_connection(_), do: :ok

  # --- Domain 1: Queue (`wally-west.dets`) ---

  defp migrate_queue_dets(conn, store_path) do
    with {:ok, rows} <- read_dets_rows(store_path) do
      {pipelines, triggers, jobs, upstreams, saved_total} =
        Enum.reduce(rows, {[], [], [], [], 0}, fn
          {{:pipeline, _id}, %{} = p}, {ps, ts, js, us, tot} ->
            {[p | ps], ts, js, us, tot}

          {{:trigger, _id}, %{} = t}, {ps, ts, js, us, tot} ->
            {ps, [t | ts], js, us, tot}

          {{:job, _id}, %{} = j}, {ps, ts, js, us, tot} ->
            {ps, ts, [j | js], us, tot}

          {{:meta, {:gitops_upstream, pid}}, origin_id}, {ps, ts, js, us, tot}
          when is_binary(pid) and is_binary(origin_id) ->
            {ps, ts, js, [{pid, origin_id} | us], tot}

          {{:meta, :total_runs_dispatched}, n}, {ps, ts, js, us, tot}
          when is_integer(n) and n >= 0 ->
            {ps, ts, js, us, max(tot, n)}

          _, acc ->
            acc
        end)

      run_triggers_count = Enum.count(triggers, &(Map.get(&1, :rule, false) != true))
      effective_total = max(saved_total, run_triggers_count)

      {:ok, :ok} =
        Postgres.transaction(
          fn tx ->
            Enum.each(pipelines, &Postgres.put_pipeline_conn(&1, tx))
            Enum.each(triggers, &Postgres.put_trigger_conn(&1, tx))
            Enum.each(jobs, &Postgres.put_job_conn(&1, tx))

            Enum.each(upstreams, fn {pid, origin_id} ->
              Postgres.put_meta_conn({:gitops_upstream, pid}, origin_id, tx)
            end)

            if effective_total > 0 do
              current_pg_total =
                case Postgrex.query!(
                       tx,
                       "SELECT int_value FROM wally_system_kv WHERE kv_key = 'counter:total_runs_dispatched' LIMIT 1",
                       []
                     ).rows do
                  [[n]] when is_integer(n) -> n
                  _ -> 0
                end

              Postgres.put_meta_conn(
                :total_runs_dispatched,
                max(effective_total, current_pg_total),
                tx
              )
            end

            :ok
          end,
          conn: conn,
          timeout: 60_000
        )

      {:ok,
       %{
         pipelines_count: length(pipelines),
         triggers_count: length(triggers),
         jobs_count: length(jobs),
         pipeline_ids: pipelines |> Enum.map(&to_string(&1.id)) |> Enum.sort(),
         trigger_ids: triggers |> Enum.map(&to_string(&1.id)) |> Enum.sort(),
         job_ids: jobs |> Enum.map(&to_string(&1.id)) |> Enum.sort()
       }}
    end
  end

  # --- Domain 2: Vault (`wally-integrations.dets` — Zero Plaintext Exposure) ---

  defp migrate_vault_dets(conn, integrations_path) do
    with {:ok, rows} <- read_dets_rows(integrations_path) do
      {:ok, :ok} =
        Postgres.transaction(
          fn tx ->
            Enum.each(rows, fn {term_key, term_val} ->
              Postgres.put_vault_entry_conn(term_key, term_val, tx)
            end)

            :ok
          end,
          conn: conn,
          timeout: 60_000
        )

      labels =
        rows
        |> Enum.map(fn {k, _v} -> inspect(k) end)
        |> Enum.sort()

      {:ok, %{entries_count: length(rows), key_labels: labels}}
    end
  end

  # --- Domain 3: Runners (`wally-runners.dets`) ---

  defp migrate_runners_dets(conn, runners_path) do
    with {:ok, rows} <- read_dets_rows(runners_path) do
      {runners, local_override} =
        Enum.reduce(rows, {[], nil}, fn
          {{:runner, id}, %{} = rec}, {rs, ov} when is_binary(id) ->
            {[{id, rec} | rs], ov}

          {{:local_override, "local"}, %{} = ov_map}, {rs, _ov} ->
            {rs, ov_map}

          _, acc ->
            acc
        end)

      {:ok, :ok} =
        Postgres.transaction(
          fn tx ->
            Enum.each(runners, fn {id, rec} ->
              Postgres.put_runner_conn(id, rec, tx)
            end)

            if is_map(local_override) do
              Postgres.put_local_runner_override_conn(local_override, tx)
            end

            :ok
          end,
          conn: conn,
          timeout: 60_000
        )

      {:ok,
       %{
         runners_count: length(runners),
         runner_ids: runners |> Enum.map(&elem(&1, 0)) |> Enum.sort()
       }}
    end
  end

  # --- Domain 4: Audit (`audit.jsonl.1` + `audit.jsonl`) ---

  defp migrate_audit_files(conn, audit_path) do
    files =
      if is_binary(audit_path) and audit_path != "" do
        [WallyWest.Audit.rotated_path(audit_path), audit_path]
      else
        []
      end

    {parsed_events, _seen} =
      Enum.reduce(files, {[], %{}}, fn path, {acc, seen_counts} ->
        case read_regular_file_bytes(path) do
          {:ok, bin} ->
            bin
            |> String.split("\n", trim: true)
            |> Enum.reduce({acc, seen_counts}, fn raw_line, {ev_acc, counts} ->
              trimmed = String.trim(raw_line)

              case Jason.decode(trimmed) do
                {:ok, map} when is_map(map) ->
                  occ = Map.get(counts, trimmed, 0) + 1
                  next_counts = Map.put(counts, trimmed, occ)
                  hash = "mig_" <> sha256_hex("#{occ}:#{trimmed}")
                  {[{hash, map} | ev_acc], next_counts}

                _ ->
                  {ev_acc, counts}
              end
            end)

          :missing ->
            {acc, seen_counts}
        end
      end)

    chronological = Enum.reverse(parsed_events)

    if chronological != [] do
      {:ok, :ok} =
        Postgres.transaction(
          fn tx ->
            Enum.each(chronological, fn {hash, ev} ->
              Postgres.insert_audit_event_conn(ev, hash, tx)
            end)

            :ok
          end,
          conn: conn,
          timeout: 60_000
        )
    end

    {:ok,
     %{
       events_count: length(chronological),
       event_hashes: chronological |> Enum.map(&elem(&1, 0)) |> Enum.sort()
     }}
  end

  # --- Domain 5: Plugin STS Keys (Sealed HKDF + AES-256-GCM), `plugins.json` & `.tgz` ---

  defp migrate_plugins_and_sts(conn, data_dir) when is_binary(data_dir) and data_dir != "" do
    sts_path = Path.join(data_dir, "plugin-sts-keys.json")
    plugins_json_path = Path.join(data_dir, "plugins.json")
    packages_dir = Path.join(data_dir, "plugin-packages")

    {sts_keys_count, sts_digest} =
      case read_regular_file_bytes(sts_path) do
        {:ok, raw_json} ->
          cnt =
            case Jason.decode(raw_json) do
              {:ok, %{"keys" => list}} when is_list(list) -> length(list)
              _ -> 0
            end

          sealed = Postgres.seal_system_secret(raw_json, @sts_aad)

          {:ok, :ok} =
            Postgres.transaction(
              fn tx ->
                Postgres.put_system_kv_conn("plugin-sts-keys.json", sealed, tx)
                Postgres.put_system_kv_conn("plugin-sts-keys", sealed, tx)
                :ok
              end,
              conn: conn
            )

          {cnt, sha256_hex(raw_json)}

        :missing ->
          {0, ""}
      end

    case read_regular_file_bytes(plugins_json_path) do
      {:ok, raw_plugins_json} ->
        Postgres.put_system_kv_conn("plugins.json", raw_plugins_json, conn)

      :missing ->
        :ok
    end

    pkg_names =
      case list_regular_dir_entries(packages_dir) do
        {:ok, entries} ->
          tgz_entries = Enum.filter(entries, &String.ends_with?(&1, ".tgz"))

          Enum.each(tgz_entries, fn fname ->
            full_path = Path.join(packages_dir, fname)

            case read_regular_file_bytes(full_path) do
              {:ok, tgz_bytes} ->
                Postgres.put_system_kv_conn("plugin-packages/" <> fname, tgz_bytes, conn)

              :missing ->
                :ok
            end
          end)

          Enum.sort(tgz_entries)

        :missing ->
          []
      end

    {:ok,
     %{
       sts_keys_count: sts_keys_count,
       sts_digest: sts_digest,
       packages: pkg_names
     }}
  end

  defp migrate_plugins_and_sts(_conn, _),
    do: {:ok, %{sts_keys_count: 0, sts_digest: "", packages: []}}

  # --- Domain 6: Local Artifacts Metadata (`<artifact_dir>/<trigger_id>/<step_key>/*`) ---

  defp migrate_artifacts_meta(conn, artifact_dir)
       when is_binary(artifact_dir) and artifact_dir != "" do
    backend = if WallyWest.ArtifactS3.enabled?(), do: "s3", else: "local"

    discovered =
      case list_dir_names(artifact_dir) do
        {:ok, trigger_dirs} ->
          trigger_dirs
          |> Enum.filter(&WallyWest.Artifacts.safe_segment?/1)
          |> Enum.sort()
          |> Enum.flat_map(fn tid ->
            run_path = Path.join(artifact_dir, tid)

            if regular_dir?(run_path) do
              collect_run_artifacts(run_path, tid)
            else
              []
            end
          end)

        :missing ->
          []
      end

    if discovered != [] do
      {:ok, :ok} =
        Postgres.transaction(
          fn tx ->
            Enum.each(discovered, fn {tid, skey, fname, size, sha} ->
              Postgres.put_artifact_meta_conn(tid, skey, fname, size, sha, backend, tx)
            end)

            :ok
          end,
          conn: conn,
          timeout: 60_000
        )
    end

    keys =
      discovered
      |> Enum.map(fn {tid, skey, fname, _sz, sha} -> "#{tid}/#{skey}/#{fname}:#{sha}" end)
      |> Enum.sort()

    {:ok, %{artifacts_count: length(discovered), artifact_keys: keys}}
  end

  defp migrate_artifacts_meta(_conn, _), do: {:ok, %{artifacts_count: 0, artifact_keys: []}}

  defp collect_run_artifacts(run_path, tid) do
    case list_dir_names(run_path) do
      {:ok, step_dirs} ->
        step_dirs
        |> Enum.filter(&WallyWest.Artifacts.safe_segment?/1)
        |> Enum.sort()
        |> Enum.flat_map(fn skey ->
          step_path = Path.join(run_path, skey)

          if regular_dir?(step_path) do
            collect_step_artifacts(step_path, tid, skey)
          else
            []
          end
        end)

      :missing ->
        []
    end
  end

  defp collect_step_artifacts(step_path, tid, skey) do
    case list_dir_names(step_path) do
      {:ok, files} ->
        files
        |> Enum.filter(fn name ->
          WallyWest.Artifacts.valid_artifact_name?(name) and
            not WallyWest.Artifacts.sidecar_name?(name)
        end)
        |> Enum.sort()
        |> Enum.flat_map(fn fname ->
          fpath = Path.join(step_path, fname)

          case lstat_regular_size(fpath) do
            {:ok, size} ->
              sha = read_sidecar_or_stream_sha256(fpath)
              [{tid, skey, fname, size, sha}]

            :skip ->
              []
          end
        end)

      :missing ->
        []
    end
  end

  # --- Post-Migration Verification & Integrity Digest ---

  defp verify_migration(conn, store_stats, vault_stats, runner_stats, audit_stats, artifact_stats) do
    [[pg_pipes, pg_trigs, pg_jobs, pg_runners, pg_vault, pg_audit, pg_arts]] =
      Postgres.query!(
        """
        SELECT
          (SELECT COUNT(*)::bigint FROM wally_pipelines),
          (SELECT COUNT(*)::bigint FROM wally_triggers),
          (SELECT COUNT(*)::bigint FROM wally_jobs),
          (SELECT COUNT(*)::bigint FROM wally_runners),
          (SELECT COUNT(*)::bigint FROM wally_vault_entries),
          (SELECT COUNT(*)::bigint FROM wally_audit_events),
          (SELECT COUNT(*)::bigint FROM wally_artifacts_meta)
        """,
        [],
        conn: conn
      ).rows

    counts_ok? =
      pg_pipes >= store_stats.pipelines_count and
        pg_trigs >= store_stats.triggers_count and
        pg_jobs >= store_stats.jobs_count and
        pg_runners >= runner_stats.runners_count and
        pg_vault >= vault_stats.entries_count and
        pg_audit >= audit_stats.events_count and
        pg_arts >= artifact_stats.artifacts_count

    ids_ok? =
      all_ids_present?(conn, "wally_pipelines", store_stats.pipeline_ids) and
        all_ids_present?(conn, "wally_triggers", store_stats.trigger_ids) and
        all_ids_present?(conn, "wally_jobs", store_stats.job_ids) and
        all_ids_present?(conn, "wally_runners", runner_stats.runner_ids)

    if counts_ok? and ids_ok? do
      {:ok, true}
    else
      {:error, :post_migration_verification_failed}
    end
  end

  defp all_ids_present?(_conn, _table, []), do: true

  defp all_ids_present?(conn, table, expected_ids)
       when table in ["wally_pipelines", "wally_triggers", "wally_jobs", "wally_runners"] do
    unique_expected = Enum.uniq(expected_ids)

    [[found_count]] =
      Postgres.query!(
        "SELECT COUNT(DISTINCT id)::bigint FROM #{table} WHERE id = ANY($1::text[])",
        [unique_expected],
        conn: conn
      ).rows

    found_count == length(unique_expected)
  end

  defp compute_integrity_digest(
         store_stats,
         vault_stats,
         runner_stats,
         audit_stats,
         plugin_stats,
         artifact_stats
       ) do
    canonical =
      [
        "pipelines:" <> Enum.join(store_stats.pipeline_ids, ","),
        "triggers:" <> Enum.join(store_stats.trigger_ids, ","),
        "jobs:" <> Enum.join(store_stats.job_ids, ","),
        "runners:" <> Enum.join(runner_stats.runner_ids, ","),
        "vault:" <> Enum.join(vault_stats.key_labels, ","),
        "audit:" <> Enum.join(audit_stats.event_hashes, ","),
        "sts:" <> plugin_stats.sts_digest,
        "packages:" <> Enum.join(plugin_stats.packages, ","),
        "artifacts:" <> Enum.join(artifact_stats.artifact_keys, ",")
      ]
      |> Enum.join("|")

    sha256_hex(canonical)
  end

  # --- Safe DETS & Filesystem Readers ---

  defp read_dets_rows(path) when not is_binary(path) or path == "", do: {:ok, []}

  defp read_dets_rows(file_path) when is_binary(file_path) do
    expanded = Path.expand(file_path)

    case find_already_open_dets_table(expanded) do
      {:ok, open_tab} ->
        _ = :dets.sync(open_tab)
        rows = :dets.foldl(fn row, acc -> [row | acc] end, [], open_tab)
        {:ok, rows}

      :none ->
        if regular_file?(expanded) do
          open_and_fold_dets_readonly(expanded)
        else
          {:ok, []}
        end
    end
  end

  defp find_already_open_dets_table(expanded_target) do
    found =
      Enum.find(:dets.all(), fn tab ->
        case :dets.info(tab, :filename) do
          fname when is_list(fname) ->
            Path.expand(List.to_string(fname)) == expanded_target

          _ ->
            false
        end
      end)

    if is_nil(found), do: :none, else: {:ok, found}
  end

  defp open_and_fold_dets_readonly(expanded_path) do
    temp_ref = {:wally_migrator_dets, System.unique_integer([:positive])}
    charlist = String.to_charlist(expanded_path)

    case :dets.open_file(temp_ref, [{:file, charlist}, {:type, :set}, {:access, :read}]) do
      {:ok, ^temp_ref} ->
        try do
          rows = :dets.foldl(fn row, acc -> [row | acc] end, [], temp_ref)
          {:ok, rows}
        after
          _ = :dets.close(temp_ref)
        end

      {:error, {:needs_repair, _}} ->
        open_repaired_temp_copy(expanded_path, temp_ref)

      {:error, reason} ->
        {:error, {:dets_read_failed, Path.basename(expanded_path), reason}}
    end
  end

  defp open_repaired_temp_copy(expanded_path, temp_ref) do
    tmp_copy =
      Path.join(
        System.tmp_dir!(),
        "wally-migrator-#{System.unique_integer([:positive])}.dets"
      )

    with {:ok, raw} <- read_regular_file_bytes(expanded_path),
         :ok <- :file.write_file(String.to_charlist(tmp_copy), raw),
         {:ok, ^temp_ref} <-
           :dets.open_file(temp_ref, [
             {:file, String.to_charlist(tmp_copy)},
             {:type, :set},
             {:repair, true}
           ]) do
      try do
        rows = :dets.foldl(fn row, acc -> [row | acc] end, [], temp_ref)
        {:ok, rows}
      after
        _ = :dets.close(temp_ref)
        _ = :file.delete(String.to_charlist(tmp_copy))
      end
    else
      err ->
        _ = :file.delete(String.to_charlist(tmp_copy))
        {:error, {:dets_repair_failed, err}}
    end
  end

  defp maybe_flush_live_queue do
    if Process.whereis(WallyWest.Queue) && Process.whereis(WallyWest.Queue) != self() do
      _ = WallyWest.Queue.flush()
    end

    :ok
  catch
    :exit, _ -> :ok
  end

  defp resolve_source_paths(opts) do
    store_path = Keyword.get(opts, :store_path) || WallyWest.Store.path()

    data_dir =
      cond do
        is_binary(opt_str(Keyword.get(opts, :data_dir))) ->
          opt_str(Keyword.get(opts, :data_dir))

        is_binary(opt_str(store_path)) ->
          Path.dirname(store_path)

        true ->
          WallyWest.Audit.data_dir()
      end

    integrations_path =
      Keyword.get(opts, :integrations_store_path) ||
        if(Keyword.has_key?(opts, :data_dir),
          do: Path.join(data_dir, "wally-integrations.dets"),
          else: WallyWest.Integrations.store_path()
        )

    runners_path =
      Keyword.get(opts, :runners_store_path) ||
        if(Keyword.has_key?(opts, :data_dir) or Keyword.has_key?(opts, :store_path),
          do: Path.join(data_dir, "wally-runners.dets"),
          else: WallyWest.Runners.store_path()
        )

    audit_path =
      Keyword.get(opts, :audit_path) ||
        if(Keyword.has_key?(opts, :data_dir) or Keyword.has_key?(opts, :store_path),
          do: Path.join(data_dir, "audit.jsonl"),
          else: WallyWest.Audit.path()
        )

    artifact_dir = Keyword.get(opts, :artifact_dir) || WallyWest.Artifacts.base_dir()

    %{
      store_path: store_path,
      integrations_store_path: integrations_path,
      runners_store_path: runners_path,
      audit_path: audit_path,
      data_dir: data_dir,
      artifact_dir: artifact_dir
    }
  end

  defp normalize_opts(opts) when is_list(opts), do: opts

  defp normalize_opts(opts) when is_map(opts) do
    known = [
      {:database_url, "database_url"},
      {:store_path, "store_path"},
      {:integrations_store_path, "integrations_store_path"},
      {:runners_store_path, "runners_store_path"},
      {:audit_path, "audit_path"},
      {:data_dir, "data_dir"},
      {:artifact_dir, "artifact_dir"}
    ]

    Enum.reduce(known, [], fn {atom_k, str_k}, acc ->
      cond do
        Map.has_key?(opts, atom_k) -> Keyword.put(acc, atom_k, Map.get(opts, atom_k))
        Map.has_key?(opts, str_k) -> Keyword.put(acc, atom_k, Map.get(opts, str_k))
        true -> acc
      end
    end)
  end

  defp normalize_opts(_), do: []

  defp regular_file?(path) when is_binary(path) do
    match?({:ok, _}, lstat_regular_size(path))
  end

  defp regular_dir?(path) when is_binary(path) do
    case :file.read_link_info(String.to_charlist(path)) do
      {:ok, info} when elem(info, 2) == :directory -> true
      _ -> false
    end
  end

  defp lstat_regular_size(path) when is_binary(path) do
    case :file.read_link_info(String.to_charlist(path)) do
      {:ok, info} when elem(info, 2) == :regular -> {:ok, elem(info, 1)}
      _ -> :skip
    end
  end

  defp read_regular_file_bytes(path) when is_binary(path) and path != "" do
    charlist = String.to_charlist(path)

    with {:ok, _size} <- lstat_regular_size(path),
         {:ok, bin} <- :file.read_file(charlist) do
      {:ok, bin}
    else
      _ -> :missing
    end
  end

  defp read_regular_file_bytes(_), do: :missing

  defp list_dir_names(dir) when is_binary(dir) and dir != "" do
    if regular_dir?(dir) do
      case :file.list_dir(String.to_charlist(dir)) do
        {:ok, entries} -> {:ok, Enum.map(entries, &List.to_string/1)}
        _ -> :missing
      end
    else
      :missing
    end
  end

  defp list_dir_names(_), do: :missing

  defp list_regular_dir_entries(dir) do
    with {:ok, names} <- list_dir_names(dir) do
      regulars =
        Enum.filter(names, fn name ->
          regular_file?(Path.join(dir, name))
        end)

      {:ok, regulars}
    end
  end

  defp read_sidecar_or_stream_sha256(file_path) do
    sidecar = Path.join(Path.dirname(file_path), "." <> Path.basename(file_path) <> ".sha256")

    case read_regular_file_bytes(sidecar) do
      {:ok, raw} ->
        candidate = raw |> String.trim() |> String.downcase()

        if Regex.match?(~r/\A[0-9a-f]{64}\z/, candidate) do
          candidate
        else
          stream_sha256(file_path)
        end

      :missing ->
        stream_sha256(file_path)
    end
  end

  defp stream_sha256(file_path) do
    {:ok, io} = :file.open(String.to_charlist(file_path), [:read, :raw, :binary])

    try do
      pump_sha256(io, :crypto.hash_init(:sha256))
    after
      _ = :file.close(io)
    end
  end

  defp pump_sha256(io, ctx) do
    case :file.read(io, @chunk_bytes) do
      {:ok, chunk} ->
        pump_sha256(io, :crypto.hash_update(ctx, chunk))

      :eof ->
        ctx |> :crypto.hash_final() |> Base.encode16(case: :lower)
    end
  end

  defp sha256_hex(bin) when is_binary(bin) do
    :crypto.hash(:sha256, bin) |> Base.encode16(case: :lower)
  end

  defp format_reason(reason) when is_binary(reason), do: reason
  defp format_reason(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp format_reason(reason), do: inspect(reason)

  defp opt_str(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp opt_str(_), do: nil
end
