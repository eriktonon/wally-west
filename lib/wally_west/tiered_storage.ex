defmodule WallyWest.TieredStorage do
  @moduledoc """
  Governança runtime do módulo opcional `Tiered Storage & Scale Advisor` (Caminho A1 · Zero SQL):

  - Variáveis de ambiente:
    - `WALLY_TIERED_STORAGE_ENABLED` (default `false`)
    - `WALLY_TIERED_STORAGE_LOCKED` (default `false`; trava `PUT /api/v1/system/storage` com `409 STORAGE_MODE_LOCKED_BY_ENV`)
    - `WALLY_DEFAULT_PIPELINE_KEEP_RUNS` (`1..200`, default `20` quando Tiered Storage está ativo)
    - `WALLY_TIERED_RECOMMEND_RUNS` (`>= 1`, default `500`)
    - `WALLY_TIERED_RECOMMEND_PIPELINES` (`>= 1`, default `100`)
    - `WALLY_TIERED_RECOMMEND_DETS_MB` (`>= 1`, default `256` -> `268_435_456` bytes)
  - Override persistido no DETS do Cofre (`WallyWest.Integrations` chave `{:system, :storage_config}`),
    cacheado em `:persistent_term` (`O(1)`).
  """

  @pt_key {__MODULE__, :override}
  @dets_limit_bytes 2_147_483_648
  @default_keep_runs 20
  @default_recommend_runs 500
  @default_recommend_pipelines 100
  @default_recommend_dets_mb 256
  @mib 1_048_576

  def dets_limit_bytes, do: @dets_limit_bytes

  def put_cached_override(value) when is_nil(value) or is_map(value) do
    if :persistent_term.get(@pt_key, :unset) != value do
      :persistent_term.put(@pt_key, value)
    end

    :ok
  end

  def cached_override do
    :persistent_term.get(@pt_key, nil)
  end

  def reload_from_storage do
    if Code.ensure_loaded?(WallyWest.Integrations) and
         function_exported?(WallyWest.Integrations, :reload_cache_from_storage, 0) do
      WallyWest.Integrations.reload_cache_from_storage()
    else
      :ok
    end
  end

  def sync_override(tiered_enabled, cold_archive_enabled, default_pipeline_keep_runs) do
    res =
      WallyWest.Integrations.put_system_storage_override(
        tiered_enabled,
        cold_archive_enabled,
        default_pipeline_keep_runs
      )

    if WallyWest.Storage.postgres?() and
         Code.ensure_loaded?(WallyWest.PubSub) and
         function_exported?(WallyWest.PubSub, :broadcast_invalidation, 1) do
      _ = WallyWest.PubSub.broadcast_invalidation(:tiered_storage)
    end

    res
  end

  def enabled?(env \\ System.get_env()) when is_map(env) do
    resolve_state(env).tiered_enabled
  end

  def cold_archive_enabled?(env \\ System.get_env()) when is_map(env) do
    st = resolve_state(env)
    st.tiered_enabled and st.cold_archive_enabled
  end

  def default_pipeline_keep_runs(env \\ System.get_env()) when is_map(env) do
    resolve_state(env).default_pipeline_keep_runs
  end

  def valid_keep_runs?(n) when is_integer(n) and n >= 1 and n <= 200, do: true
  def valid_keep_runs?(_), do: false

  def resolve_state(env \\ System.get_env()) when is_map(env) do
    locked? = truthy_env?(Map.get(env, "WALLY_TIERED_STORAGE_LOCKED"))
    override = cached_override()
    env_keep = env_default_keep_runs(env)

    cond do
      locked? ->
        raw = locked_env_bool(env)

        %{
          tiered_enabled: raw,
          cold_archive_enabled: true,
          default_pipeline_keep_runs: env_keep,
          source: "env_locked",
          locked: true,
          updated_at: nil
        }

      is_map(override) ->
        raw = Map.get(override, :tiered_enabled, false) == true
        cold = Map.get(override, :cold_archive_enabled, true) != false

        keep =
          case Map.get(override, :default_pipeline_keep_runs) do
            n when is_integer(n) and n >= 1 and n <= 200 -> n
            _ -> env_keep
          end

        %{
          tiered_enabled: raw,
          cold_archive_enabled: cold,
          default_pipeline_keep_runs: keep,
          source: "ui_override",
          locked: false,
          updated_at: format_updated_at(Map.get(override, :updated_at))
        }

      match?({:ok, _}, parse_env_bool(Map.get(env, "WALLY_TIERED_STORAGE_ENABLED"))) ->
        {:ok, raw} = parse_env_bool(Map.get(env, "WALLY_TIERED_STORAGE_ENABLED"))

        %{
          tiered_enabled: raw,
          cold_archive_enabled: true,
          default_pipeline_keep_runs: env_keep,
          source: "env_default",
          locked: false,
          updated_at: nil
        }

      true ->
        raw = Application.get_env(:wally_west, :tiered_storage_enabled, false) == true

        %{
          tiered_enabled: raw,
          cold_archive_enabled: true,
          default_pipeline_keep_runs: env_keep,
          source: "default",
          locked: false,
          updated_at: nil
        }
    end
  end

  def thresholds(env \\ System.get_env()) when is_map(env) do
    rec_runs =
      parse_pos_int(Map.get(env, "WALLY_TIERED_RECOMMEND_RUNS")) ||
        app_pos_int(:tiered_recommend_runs) ||
        @default_recommend_runs

    rec_pipes =
      parse_pos_int(Map.get(env, "WALLY_TIERED_RECOMMEND_PIPELINES")) ||
        app_pos_int(:tiered_recommend_pipelines) ||
        @default_recommend_pipelines

    rec_mb =
      parse_pos_int(Map.get(env, "WALLY_TIERED_RECOMMEND_DETS_MB")) ||
        app_pos_int(:tiered_recommend_dets_mb) ||
        @default_recommend_dets_mb

    rec_bytes =
      app_pos_int(:tiered_recommend_dets_bytes) ||
        rec_mb * @mib

    %{
      recommend_runs: rec_runs,
      recommend_pipelines: rec_pipes,
      recommend_dets_mb: rec_mb,
      recommend_dets_bytes: rec_bytes
    }
  end

  def dets_size_bytes do
    case Application.get_env(:wally_west, :tiered_mock_dets_size_bytes) do
      n when is_integer(n) and n >= 0 ->
        n

      _ ->
        case WallyWest.Store.path() do
          path when is_binary(path) and path != "" ->
            case File.stat(path) do
              {:ok, %File.Stat{type: :regular, size: size}} when size >= 0 -> size
              _ -> 0
            end

          _ ->
            0
        end
    end
  end

  def recommended?(env \\ System.get_env()) when is_map(env) do
    st = resolve_state(env)

    if st.tiered_enabled do
      false
    else
      qm = WallyWest.Queue.storage_metrics()
      dets_bytes = dets_size_bytes()
      th = thresholds(env)

      qm.total_runs_dispatched >= th.recommend_runs or
        qm.stored_pipelines_count >= th.recommend_pipelines or
        dets_bytes >= th.recommend_dets_bytes
    end
  end

  def status_payload(opts \\ []) do
    env = Keyword.get(opts, :env, System.get_env())
    st = resolve_state(env)
    th = thresholds(env)
    qm = WallyWest.Queue.storage_metrics()
    arch = WallyWest.ColdArchive.stats()
    dets_bytes = dets_size_bytes()
    dets_pct = Float.round(dets_bytes * 100.0 / @dets_limit_bytes, 2)
    driver = WallyWest.Storage.driver(env)
    cluster_mode = WallyWest.Storage.postgres?(env)
    fleet = WallyWest.Runners.fleet_summary()

    cluster_metrics = %{
      storage_driver: driver,
      cluster_mode: cluster_mode,
      dets_size_bytes: dets_bytes,
      dets_limit_bytes: @dets_limit_bytes,
      dets_usage_pct: dets_pct,
      runners_online: fleet.runners_online,
      fleet_slots: fleet.fleet_slots,
      total_runs_dispatched: qm.total_runs_dispatched,
      stored_pipelines_count: qm.stored_pipelines_count,
      stored_runs_count: qm.stored_runs_count,
      stored_jobs_count: qm.stored_jobs_count
    }

    triggered_reasons = build_reasons(qm, dets_bytes, th)
    should_enable = not st.tiered_enabled and triggered_reasons != []

    %{
      "storage_driver" => Atom.to_string(driver),
      "cluster_mode" => cluster_mode,
      "tiered_enabled" => st.tiered_enabled,
      "storage_mode" => if(st.tiered_enabled, do: "tiered", else: "inline"),
      "source" => st.source,
      "locked" => st.locked,
      "locked_by_env" => st.locked,
      "cold_archive_enabled" => st.cold_archive_enabled,
      "default_pipeline_keep_runs" => st.default_pipeline_keep_runs,
      "s3_configured" => WallyWest.ArtifactS3.enabled?(),
      "dets_size_bytes" => dets_bytes,
      "dets_limit_bytes" => @dets_limit_bytes,
      "dets_usage_pct" => dets_pct,
      "total_runs_dispatched" => qm.total_runs_dispatched,
      "stored_pipelines_count" => qm.stored_pipelines_count,
      "stored_runs_count" => qm.stored_runs_count,
      "stored_jobs_count" => qm.stored_jobs_count,
      "inline_log_jobs_count" => qm.inline_log_jobs_count,
      "offloaded_log_jobs_count" => qm.offloaded_log_jobs_count,
      "archived_runs_count" => arch.archived_runs_count,
      "archived_audit_segments_count" => arch.archived_audit_segments_count,
      "updated_at" => st.updated_at,
      "recommendation" => %{
        "should_enable" => should_enable,
        "reasons" => if(st.tiered_enabled, do: [], else: triggered_reasons),
        "thresholds" => %{
          "recommend_runs" => th.recommend_runs,
          "recommend_pipelines" => th.recommend_pipelines,
          "recommend_dets_bytes" => th.recommend_dets_bytes,
          "recommend_dets_mb" => th.recommend_dets_mb
        }
      },
      "cluster_recommendation" => resolve_cluster_recommendation(cluster_metrics, env)
    }
  end

  defp resolve_cluster_recommendation(metrics, env) do
    _ = Code.ensure_loaded(WallyWest.Storage)

    cond do
      function_exported?(WallyWest.Storage, :cluster_recommendation, 2) ->
        apply(WallyWest.Storage, :cluster_recommendation, [metrics, env])

      function_exported?(WallyWest.Storage, :cluster_recommendation, 1) ->
        apply(WallyWest.Storage, :cluster_recommendation, [metrics])

      function_exported?(WallyWest.Storage, :cluster_advisor_status, 2) ->
        apply(WallyWest.Storage, :cluster_advisor_status, [metrics, env])

      function_exported?(WallyWest.Storage, :cluster_advisor_status, 1) ->
        apply(WallyWest.Storage, :cluster_advisor_status, [metrics])

      true ->
        fallback_cluster_recommendation(metrics)
    end
  end

  defp fallback_cluster_recommendation(metrics) do
    if metrics.storage_driver == :postgres do
      %{
        "should_migrate_to_postgres" => false,
        "reasons" => []
      }
    else
      reasons =
        []
        |> maybe_add_reason(
          metrics.dets_usage_pct >= 50.0,
          "Uso do arquivo DETS (#{metrics.dets_usage_pct}%) atingiu >= 50% do limite físico de 2 GiB."
        )
        |> maybe_add_reason(
          metrics.runners_online >= 10,
          "Frota com #{metrics.runners_online} runners online (>= 10) beneficia-se do modo Cluster HA PostgreSQL."
        )
        |> maybe_add_reason(
          metrics.total_runs_dispatched >= 5_000,
          "Volume acumulado de #{metrics.total_runs_dispatched} runs (>= 5000) recomenda migração para PostgreSQL."
        )
        |> Enum.reverse()

      %{
        "should_migrate_to_postgres" => reasons != [],
        "reasons" => reasons
      }
    end
  end

  defp build_reasons(qm, dets_bytes, th) do
    []
    |> maybe_add_reason(
      qm.total_runs_dispatched >= th.recommend_runs,
      "Volume acumulado de #{qm.total_runs_dispatched} runs disparadas atingiu o limiar recomendado (#{th.recommend_runs})."
    )
    |> maybe_add_reason(
      qm.stored_pipelines_count >= th.recommend_pipelines,
      "Total de #{qm.stored_pipelines_count} pipelines cadastradas atingiu o limiar recomendado (#{th.recommend_pipelines})."
    )
    |> maybe_add_reason(
      dets_bytes >= th.recommend_dets_bytes,
      "Tamanho do arquivo DETS (#{format_mb(dets_bytes)} MiB) atingiu o limiar preventivo (#{th.recommend_dets_mb} MiB de 2048 MiB)."
    )
    |> Enum.reverse()
  end

  defp maybe_add_reason(acc, true, text), do: [text | acc]
  defp maybe_add_reason(acc, false, _text), do: acc

  defp format_mb(bytes) when is_integer(bytes) do
    Float.round(bytes / @mib, 2)
  end

  defp env_default_keep_runs(env) do
    raw =
      parse_pos_int(Map.get(env, "WALLY_DEFAULT_PIPELINE_KEEP_RUNS")) ||
        app_pos_int(:default_pipeline_keep_runs)

    case raw do
      n when is_integer(n) and n >= 1 and n <= 200 -> n
      _ -> @default_keep_runs
    end
  end

  defp locked_env_bool(env) do
    case parse_env_bool(Map.get(env, "WALLY_TIERED_STORAGE_ENABLED")) do
      {:ok, val} -> val
      :unset -> Application.get_env(:wally_west, :tiered_storage_enabled, false) == true
    end
  end

  defp parse_env_bool(raw) when is_binary(raw) do
    case raw |> String.trim() |> String.downcase() do
      v when v in ["true", "1", "yes"] -> {:ok, true}
      v when v in ["false", "0", "no"] -> {:ok, false}
      _ -> :unset
    end
  end

  defp parse_env_bool(_), do: :unset

  defp truthy_env?(raw) do
    parse_env_bool(raw) == {:ok, true}
  end

  defp parse_pos_int(raw) when is_binary(raw) do
    case Integer.parse(String.trim(raw)) do
      {n, ""} when n >= 1 -> n
      _ -> nil
    end
  end

  defp parse_pos_int(n) when is_integer(n) and n >= 1, do: n
  defp parse_pos_int(_), do: nil

  defp app_pos_int(key) do
    case Application.get_env(:wally_west, key) do
      n when is_integer(n) and n >= 1 -> n
      _ -> nil
    end
  end

  defp format_updated_at(%DateTime{} = dt) do
    dt |> DateTime.truncate(:second) |> DateTime.to_iso8601()
  end

  defp format_updated_at(bin) when is_binary(bin), do: bin
  defp format_updated_at(_), do: nil
end
