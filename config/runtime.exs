import Config

raw_role =
  case System.get_env("WALLY_ROLE") do
    val when is_binary(val) -> String.downcase(String.trim(val))
    _ -> ""
  end

wally_role =
  case raw_role do
    "" -> "all"
    r when r in ["all", "controller", "runner"] -> r
    other -> raise "invalid WALLY_ROLE: #{inspect(other)} (expected all, controller, or runner)"
  end

raw_storage_driver =
  case System.get_env("WALLY_STORAGE_DRIVER") do
    val when is_binary(val) -> String.downcase(String.trim(val))
    _ -> ""
  end

storage_driver =
  case raw_storage_driver do
    "" ->
      :dets

    "dets" ->
      :dets

    pg when pg in ["postgres", "postgresql"] ->
      :postgres

    other ->
      raise "invalid WALLY_STORAGE_DRIVER: #{inspect(other)} (expected dets or postgres)"
  end

if config_env() == :prod and wally_role != "runner" do
  master_key =
    case System.get_env("WALLY_MASTER_KEY") do
      val when is_binary(val) -> String.trim(val)
      _ -> ""
    end

  if byte_size(master_key) < 16 do
    raise "WALLY_MASTER_KEY obrigatoria em producao (minimo 16 bytes; gere com: openssl rand -hex 32)"
  end

  if storage_driver == :postgres do
    db_url =
      case System.get_env("WALLY_DATABASE_URL") do
        val when is_binary(val) -> String.trim(val)
        _ -> ""
      end

    pg_host =
      case System.get_env("WALLY_PG_HOST") do
        val when is_binary(val) -> String.trim(val)
        _ -> ""
      end

    if db_url == "" and pg_host == "" do
      raise "WALLY_DATABASE_URL (ou WALLY_PG_HOST) obrigatoria em producao quando WALLY_STORAGE_DRIVER=postgres"
    end
  end
end

if config_env() == :prod do
  case System.get_env("WALLY_RUNNER_BOOTSTRAP_TOKEN") do
    val when is_binary(val) ->
      trimmed_boot = String.trim(val)

      if trimmed_boot != "" and byte_size(trimmed_boot) < 16 do
        raise "WALLY_RUNNER_BOOTSTRAP_TOKEN deve ter no minimo 16 bytes (gere com: openssl rand -hex 32)"
      end

    _ ->
      :ok
  end
end

if config_env() != :test do
  if port = System.get_env("WALLY_HTTP_PORT") do
    trimmed_port = String.trim(port)

    if trimmed_port != "" do
      config :wally_west, http_port: String.to_integer(trimmed_port)
    end
  end

  if bind_host = System.get_env("WALLY_BIND_HOST") do
    trimmed_host = String.trim(bind_host)

    if trimmed_host != "" do
      case :inet.parse_address(String.to_charlist(trimmed_host)) do
        {:ok, ip_tuple} ->
          config :wally_west, http_ip: ip_tuple

        {:error, _} ->
          raise "invalid WALLY_BIND_HOST: #{inspect(trimmed_host)} (expected IPv4 or IPv6 literal)"
      end
    end
  end

  if step_user = System.get_env("WALLY_STEP_USER") do
    trimmed_user = String.trim(step_user)
    if trimmed_user != "", do: config(:wally_west, step_user: trimmed_user)
  end

  if slots = System.get_env("WALLY_SCHEDULER_SLOTS") do
    trimmed_slots = String.trim(slots)

    if trimmed_slots != "" do
      config :wally_west, scheduler_slots: String.to_integer(trimmed_slots)
    end
  end

  if max_log = System.get_env("WALLY_MAX_LOG_BYTES") do
    case Integer.parse(String.trim(max_log)) do
      {bytes, ""} when bytes > 0 -> config :wally_west, max_log_bytes: bytes
      _ -> :ok
    end
  end

  if max_step_timeout = System.get_env("WALLY_MAX_STEP_TIMEOUT") do
    case Integer.parse(String.trim(max_step_timeout)) do
      {seconds, ""} when seconds >= 3600 and seconds <= 86_400 ->
        config :wally_west, max_step_timeout: seconds

      _ ->
        :ok
    end
  end

  if ret_runs = System.get_env("WALLY_RETENTION_RUNS") do
    case Integer.parse(String.trim(ret_runs)) do
      {runs, ""} when runs >= 1 -> config :wally_west, retention_runs: runs
      {0, ""} -> config :wally_west, retention_runs: :infinity
      _ -> :ok
    end
  end

  if ret_days = System.get_env("WALLY_RETENTION_DAYS") do
    case Integer.parse(String.trim(ret_days)) do
      {days, ""} when days >= 1 -> config :wally_west, retention_days: days
      _ -> :ok
    end
  end

  store_path =
    case System.get_env("WALLY_STORE_PATH") do
      val when is_binary(val) ->
        trimmed = String.trim(val)
        if trimmed == "", do: "tmp/wally-west.dets", else: trimmed

      _ ->
        "tmp/wally-west.dets"
    end

  integrations_store_path =
    case System.get_env("WALLY_INTEGRATIONS_STORE_PATH") do
      val when is_binary(val) ->
        trimmed = String.trim(val)
        if trimmed == "", do: "tmp/wally-integrations.dets", else: trimmed

      _ ->
        "tmp/wally-integrations.dets"
    end

  artifact_dir =
    case System.get_env("WALLY_ARTIFACT_DIR") do
      val when is_binary(val) ->
        trimmed = String.trim(val)
        if trimmed == "", do: Path.join(Path.dirname(store_path), "artifacts"), else: trimmed

      _ ->
        Path.join(Path.dirname(store_path), "artifacts")
    end

  cache_dir =
    case System.get_env("WALLY_CACHE_DIR") do
      val when is_binary(val) ->
        trimmed = String.trim(val)
        if trimmed == "", do: Path.join(Path.dirname(store_path), "cache"), else: trimmed

      _ ->
        Path.join(Path.dirname(store_path), "cache")
    end

  cache_max_bytes =
    case System.get_env("WALLY_CACHE_MAX_BYTES") do
      val when is_binary(val) ->
        case Integer.parse(String.trim(val)) do
          {bytes, ""} when bytes > 0 -> bytes
          _ -> 2 * 1024 * 1024 * 1024
        end

      _ ->
        2 * 1024 * 1024 * 1024
    end

  scm_object_dir =
    case System.get_env("WALLY_SCM_OBJECT_DIR") do
      val when is_binary(val) ->
        trimmed = String.trim(val)

        if trimmed == "",
          do: Path.join(Path.dirname(store_path), "scm-objects"),
          else: trimmed

      _ ->
        Path.join(Path.dirname(store_path), "scm-objects")
    end

  runners_store_path =
    case System.get_env("WALLY_RUNNERS_STORE_PATH") do
      val when is_binary(val) ->
        trimmed = String.trim(val)

        if trimmed == "",
          do: Path.join(Path.dirname(store_path), "wally-runners.dets"),
          else: trimmed

      _ ->
        Path.join(Path.dirname(store_path), "wally-runners.dets")
    end

  config :wally_west,
    role: wally_role,
    storage_driver: storage_driver,
    store_path: store_path,
    integrations_store_path: integrations_store_path,
    runners_store_path: runners_store_path,
    artifact_dir: artifact_dir,
    cache_dir: cache_dir,
    cache_max_bytes: cache_max_bytes,
    scm_object_dir: scm_object_dir

  if db_url = System.get_env("WALLY_DATABASE_URL") do
    trimmed_db_url = String.trim(db_url)
    if trimmed_db_url != "", do: config(:wally_west, database_url: trimmed_db_url)
  end

  if db_pool = System.get_env("WALLY_DATABASE_POOL_SIZE") do
    case Integer.parse(String.trim(db_pool)) do
      {n, ""} when n >= 1 and n <= 256 -> config :wally_west, database_pool_size: n
      _ -> :ok
    end
  end

  if db_prepare = System.get_env("WALLY_DATABASE_PREPARE") do
    case String.downcase(String.trim(db_prepare)) do
      "" ->
        :ok

      "unnamed" ->
        config :wally_west, database_prepare: :unnamed

      "named" ->
        config :wally_west, database_prepare: :named

      other ->
        raise "invalid WALLY_DATABASE_PREPARE: #{inspect(other)} (expected unnamed or named)"
    end
  end

  if db_ssl = System.get_env("WALLY_DATABASE_SSL") do
    case String.downcase(String.trim(db_ssl)) do
      v when v in ["true", "1", "yes", "require"] -> config :wally_west, database_ssl: true
      v when v in ["false", "0", "no", "disable"] -> config :wally_west, database_ssl: false
      _ -> :ok
    end
  end

  if runner_once = System.get_env("WALLY_RUNNER_ONCE") do
    case String.downcase(String.trim(runner_once)) do
      v when v in ["true", "1", "yes"] -> config :wally_west, runner_once: true
      v when v in ["false", "0", "no"] -> config :wally_west, runner_once: false
      _ -> :ok
    end
  end

  if runner_idle = System.get_env("WALLY_RUNNER_IDLE_TIMEOUT_MS") do
    case Integer.parse(String.trim(runner_idle)) do
      {ms, ""} when ms >= 10 -> config :wally_west, runner_idle_timeout_ms: ms
      _ -> :ok
    end
  end

  if s3_pub_ep = System.get_env("WALLY_ARTIFACT_S3_PUBLIC_ENDPOINT") do
    trimmed_pub_ep = String.trim(s3_pub_ep)

    if trimmed_pub_ep != "" do
      config(:wally_west, artifact_s3_public_endpoint: trimmed_pub_ep)
    end
  end

  if controller_url = System.get_env("WALLY_CONTROLLER_URL") do
    trimmed_url = String.trim(controller_url)
    if trimmed_url != "", do: config(:wally_west, controller_url: trimmed_url)
  end

  if runner_token = System.get_env("WALLY_RUNNER_TOKEN") do
    trimmed_token = String.trim(runner_token)
    if trimmed_token != "", do: config(:wally_west, runner_token: trimmed_token)
  end

  if bootstrap_token = System.get_env("WALLY_RUNNER_BOOTSTRAP_TOKEN") do
    trimmed_bootstrap = String.trim(bootstrap_token)

    if trimmed_bootstrap != "" do
      config(:wally_west, runner_bootstrap_token: trimmed_bootstrap)
    end
  end

  if runner_name = System.get_env("WALLY_RUNNER_NAME") do
    trimmed_runner_name = String.trim(runner_name)
    if trimmed_runner_name != "", do: config(:wally_west, runner_name: trimmed_runner_name)
  end

  if runner_tags = System.get_env("WALLY_RUNNER_TAGS") do
    trimmed_tags = String.trim(runner_tags)
    if trimmed_tags != "", do: config(:wally_west, runner_tags: trimmed_tags)
  end

  if max_artifact = System.get_env("WALLY_MAX_ARTIFACT_BYTES") do
    case Integer.parse(String.trim(max_artifact)) do
      {bytes, ""} when bytes > 0 -> config :wally_west, max_artifact_bytes: bytes
      _ -> :ok
    end
  end

  if wally_role == "runner" do
    config :wally_west, start_http: false
  end

  # Embed / Headless (Aegis ADP e ferramentas S2S) deixa a console desligada com
  # WALLY_FRONTEND_ENABLED=false (ou alias retrocompativel WALLY_SERVE_UI=false).
  # O binario standalone exporta WALLY_FRONTEND_ENABLED=true / WALLY_SERVE_UI=true.
  # Variaveis lidas dinamicamente no Router / SystemUi:
  #   WALLY_FRONTEND_ENABLED, WALLY_FRONTEND_LOCKED, WALLY_CORS_ORIGINS,
  #   WALLY_COOKIE_AUTH_ENABLED, WALLY_METRICS_TOKEN.
  frontend_env =
    case System.get_env("WALLY_FRONTEND_ENABLED") do
      val when is_binary(val) ->
        trimmed = String.trim(val)
        if trimmed == "", do: System.get_env("WALLY_SERVE_UI"), else: trimmed

      _ ->
        System.get_env("WALLY_SERVE_UI")
    end

  case frontend_env && String.downcase(String.trim(frontend_env)) do
    v when v in ["true", "1", "yes"] -> config :wally_west, serve_ui: true
    v when v in ["false", "0", "no"] -> config :wally_west, serve_ui: false
    _ -> :ok
  end

  if oci_bin = System.get_env("WALLY_OCI_RUNTIME") do
    case String.trim(oci_bin) do
      "" -> :ok
      "auto" -> config :wally_west, oci_runtime: :auto
      "none" -> config :wally_west, oci_runtime: :none
      path -> config :wally_west, oci_runtime: path
    end
  end

  if work_dir = System.get_env("WALLY_WORK_DIR") do
    trimmed_work = String.trim(work_dir)
    if trimmed_work != "", do: config(:wally_west, work_dir: trimmed_work)
  end

  if host_work_dir = System.get_env("WALLY_HOST_WORK_DIR") do
    trimmed_host_work = String.trim(host_work_dir)
    if trimmed_host_work != "", do: config(:wally_west, host_work_dir: trimmed_host_work)
  end

  # Tiered Storage & Scale Advisor (Caminho A1 · Zero SQL, opcional; padrao desligado):
  if tiered_env = System.get_env("WALLY_TIERED_STORAGE_ENABLED") do
    case String.downcase(String.trim(tiered_env)) do
      v when v in ["true", "1", "yes"] -> config :wally_west, tiered_storage_enabled: true
      v when v in ["false", "0", "no"] -> config :wally_west, tiered_storage_enabled: false
      _ -> :ok
    end
  end

  if def_keep = System.get_env("WALLY_DEFAULT_PIPELINE_KEEP_RUNS") do
    case Integer.parse(String.trim(def_keep)) do
      {n, ""} when n >= 1 and n <= 200 -> config :wally_west, default_pipeline_keep_runs: n
      _ -> :ok
    end
  end

  if rec_runs = System.get_env("WALLY_TIERED_RECOMMEND_RUNS") do
    case Integer.parse(String.trim(rec_runs)) do
      {n, ""} when n >= 1 -> config :wally_west, tiered_recommend_runs: n
      _ -> :ok
    end
  end

  if rec_pipes = System.get_env("WALLY_TIERED_RECOMMEND_PIPELINES") do
    case Integer.parse(String.trim(rec_pipes)) do
      {n, ""} when n >= 1 -> config :wally_west, tiered_recommend_pipelines: n
      _ -> :ok
    end
  end

  if rec_dets_mb = System.get_env("WALLY_TIERED_RECOMMEND_DETS_MB") do
    case Integer.parse(String.trim(rec_dets_mb)) do
      {n, ""} when n >= 1 -> config :wally_west, tiered_recommend_dets_mb: n
      _ -> :ok
    end
  end
end
