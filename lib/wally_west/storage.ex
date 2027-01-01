defmodule WallyWest.Storage do
  @moduledoc """
  Seletor e configuração do motor de armazenamento dual-mode do Wally West (`v1.0` Cluster HA):

    * `:dets` (padrão zero-config) — preserva boot `< 70 ms` em binário único sem dependências externas.
    * `:postgres` — ativa modo Cluster HA stateless (`replicas: 2..N`) sobre PostgreSQL 16+ / PgBouncer.
  """

  @default_pool_size 10
  @min_pool_size 1
  @max_pool_size 128
  @default_pg_port 5432

  @recommend_dets_usage_pct 50.0
  @recommend_runners_online 10
  @recommend_total_runs 5_000

  @type storage_driver :: :dets | :postgres

  @doc """
  Retorna o driver ativo (`:dets` ou `:postgres`).
  """
  @spec driver(map()) :: storage_driver()
  def driver(env \\ System.get_env()) when is_map(env) do
    case parse_driver(resolve_raw_driver(env)) do
      {:ok, drv} -> drv
      {:error, _} -> :dets
    end
  end

  @doc """
  Valida explicitamente o driver configurado, levantando `ArgumentError` para valores desconhecidos.
  Aceita um mapa de variáveis de ambiente ou o valor bruto (`binary` / `atom`).
  """
  @spec validate_driver!(term()) :: storage_driver()
  def validate_driver!(raw_or_env \\ System.get_env())

  def validate_driver!(env) when is_map(env) do
    env
    |> resolve_raw_driver()
    |> validate_driver_value!()
  end

  def validate_driver!(raw) do
    validate_driver_value!(raw)
  end

  @doc """
  Retorna `true` quando o nó atua no plano de controle (`role != "runner"`) com driver `:postgres`.
  """
  @spec postgres?(map()) :: boolean()
  def postgres?(env \\ System.get_env()) when is_map(env) do
    WallyWest.role() != "runner" and driver(env) == :postgres
  end

  @doc """
  Verifica a saúde do backend de armazenamento ativo (`PostgreSQL` ou `DETS`).
  """
  @spec healthy?() :: boolean()
  def healthy? do
    if postgres?() do
      WallyWest.Storage.Postgres.healthy?()
    else
      WallyWest.dets_ok?()
    end
  end

  @doc """
  Constrói a keyword list de conexão para `Postgrex` a partir de `WALLY_DATABASE_URL`,
  `:database_url` em `Application`, ou variáveis `WALLY_PG_HOST`/`PORT`/`USER`/`PASSWORD`/`DATABASE`.

  Por padrão configura `prepare: :unnamed` para compatibilidade transparente com `PgBouncer`
  em `pool_mode = transaction`.
  """
  @spec database_config(map()) :: {:ok, keyword()} | {:error, atom()}
  def database_config(env \\ System.get_env()) when is_map(env) do
    pool_size = resolve_pool_size(env)
    prepare = resolve_prepare_mode(env)

    case resolve_raw_database_url(env) do
      url when is_binary(url) and url != "" ->
        parse_database_url(url, env, pool_size, prepare)

      _ ->
        parse_pg_discrete_or_app_config(env, pool_size, prepare)
    end
  end

  @doc """
  Retorna opções de conexão limpas para `Postgrex.Notifications` (sem `:pool_size` e sem `:prepare`).
  """
  @spec notifications_config(map()) :: {:ok, keyword()} | {:error, atom()}
  def notifications_config(env \\ System.get_env()) when is_map(env) do
    effective_env =
      case non_blank(Map.get(env, "WALLY_DATABASE_DIRECT_URL")) ||
             non_blank(Application.get_env(:wally_west, :database_direct_url)) do
        direct_url when is_binary(direct_url) ->
          Map.put(env, "WALLY_DATABASE_URL", direct_url)

        _ ->
          env
      end

    with {:ok, cfg} <- database_config(effective_env) do
      clean =
        cfg
        |> Keyword.drop([:pool_size, :prepare, :pool, :queue_target, :queue_interval, :name])
        |> Keyword.put_new(:sync_connect, false)
        |> Keyword.put_new(:auto_reconnect, true)
        |> Keyword.put_new(:reconnect_backoff, 1_000)

      {:ok, clean}
    end
  end

  @doc """
  Calcula a recomendação de migração `dets -> postgres` para o `ScaleAdvisor` e `/api/v1/system/storage`.
  """
  @spec cluster_recommendation(map()) :: map()
  def cluster_recommendation(metrics_map \\ %{}) when is_map(metrics_map) do
    current = driver()
    pg_ready? = postgres?()

    dets_usage_pct = extract_dets_usage_pct(metrics_map)
    runners_online = extract_runners_online(metrics_map)
    total_runs = extract_total_runs(metrics_map)

    reasons =
      if current == :dets do
        []
        |> maybe_append_reason(
          dets_usage_pct >= @recommend_dets_usage_pct,
          "Uso do arquivo DETS (#{Float.round(dets_usage_pct * 1.0, 2)}%) atingiu o limiar de migração para PostgreSQL (#{@recommend_dets_usage_pct}%)."
        )
        |> maybe_append_reason(
          runners_online >= @recommend_runners_online,
          "Frota ativa de #{runners_online} runners online atingiu o limiar de Cluster HA (#{@recommend_runners_online} runners)."
        )
        |> maybe_append_reason(
          total_runs >= @recommend_total_runs,
          "Volume acumulado de #{total_runs} runs disparadas atingiu o limiar de migração para PostgreSQL (#{@recommend_total_runs} runs)."
        )
        |> Enum.reverse()
      else
        []
      end

    should_migrate? = current == :dets and reasons != []

    %{
      "current_driver" => Atom.to_string(current),
      "cluster_ready" => pg_ready?,
      "should_migrate_to_postgres" => should_migrate?,
      "reasons" => reasons,
      "thresholds" => %{
        "dets_usage_pct" => @recommend_dets_usage_pct,
        "runners_online" => @recommend_runners_online,
        "total_runs_dispatched" => @recommend_total_runs
      }
    }
  end

  @doc false
  @spec cluster_advisor_status(map()) :: map()
  def cluster_advisor_status(metrics_map \\ %{}) when is_map(metrics_map) do
    cluster_recommendation(metrics_map)
  end

  # --- Private Helpers ---

  defp resolve_raw_driver(env) when is_map(env) do
    env_has_explicit? = Map.has_key?(env, "WALLY_STORAGE_DRIVER")
    env_val = Map.get(env, "WALLY_STORAGE_DRIVER")
    app_val = Application.get_env(:wally_west, :storage_driver)

    cond do
      env_has_explicit? and is_binary(env_val) and String.trim(env_val) != "" ->
        env_val

      not is_nil(app_val) and app_val != "" ->
        app_val

      true ->
        env_val
    end
  end

  defp validate_driver_value!(raw) do
    case parse_driver(raw) do
      {:ok, drv} ->
        drv

      {:error, _} ->
        raise ArgumentError,
              "invalid WALLY_STORAGE_DRIVER: #{inspect(raw)} (expected \"dets\" or \"postgres\")"
    end
  end

  @doc false
  def parse_driver(nil), do: {:ok, :dets}
  def parse_driver(:dets), do: {:ok, :dets}
  def parse_driver(:postgres), do: {:ok, :postgres}
  def parse_driver(:postgresql), do: {:ok, :postgres}

  def parse_driver(raw) when is_binary(raw) do
    case raw |> String.trim() |> String.downcase() do
      "" -> {:ok, :dets}
      "dets" -> {:ok, :dets}
      "postgres" -> {:ok, :postgres}
      "postgresql" -> {:ok, :postgres}
      _ -> {:error, :invalid_storage_driver}
    end
  end

  def parse_driver(_), do: {:error, :invalid_storage_driver}

  defp resolve_raw_database_url(env) do
    cond do
      is_binary(non_blank(Map.get(env, "WALLY_DATABASE_URL"))) ->
        non_blank(Map.get(env, "WALLY_DATABASE_URL"))

      is_binary(non_blank(Application.get_env(:wally_west, :database_url))) ->
        non_blank(Application.get_env(:wally_west, :database_url))

      true ->
        nil
    end
  end

  defp parse_database_url(url, env, pool_size, prepare) do
    trimmed = String.trim(url)

    case URI.parse(trimmed) do
      %URI{scheme: scheme} = uri when scheme in ["postgres", "postgresql"] ->
        query_map = decode_query_params(uri.query)
        database = extract_database_name(uri.path)

        with {:ok, host_kw} <- extract_host_or_socket(uri.host, query_map),
             {:ok, port} <- extract_port(uri.port, Map.get(query_map, "port")),
             true <- is_binary(database) and database != "" do
          auth_kw = extract_auth(uri.userinfo, env)
          ssl_enabled? = resolve_ssl(env, Map.get(query_map, "sslmode"))

          cfg =
            host_kw
            |> Keyword.merge(auth_kw)
            |> Keyword.merge(
              port: port,
              database: database,
              pool_size: pool_size,
              prepare: prepare,
              ssl: ssl_enabled?
            )

          {:ok, cfg}
        else
          {:error, reason} -> {:error, reason}
          false -> {:error, :missing_database_name}
        end

      _ ->
        {:error, :invalid_database_url}
    end
  end

  defp parse_pg_discrete_or_app_config(env, pool_size, prepare) do
    app_cfg = Application.get_env(:wally_west, :database_config)
    pg_host = non_blank(Map.get(env, "WALLY_PG_HOST"))
    pg_db = non_blank(Map.get(env, "WALLY_PG_DATABASE"))

    cond do
      is_list(app_cfg) and app_cfg != [] ->
        ssl_default = Keyword.get(app_cfg, :ssl, false)
        ssl_val = resolve_ssl_override(env, ssl_default)

        cfg =
          app_cfg
          |> Keyword.put_new(:pool_size, pool_size)
          |> Keyword.put_new(:prepare, prepare)
          |> Keyword.put(:ssl, ssl_val)

        {:ok, cfg}

      is_binary(pg_host) or is_binary(pg_db) ->
        with {:ok, port} <- extract_port(nil, Map.get(env, "WALLY_PG_PORT")) do
          username = non_blank(Map.get(env, "WALLY_PG_USER")) || "postgres"
          password = Map.get(env, "WALLY_PG_PASSWORD")
          ssl_enabled? = resolve_ssl(env, nil)

          base = [
            hostname: pg_host || "127.0.0.1",
            port: port,
            database: pg_db || "wally_west",
            username: username,
            pool_size: pool_size,
            prepare: prepare,
            ssl: ssl_enabled?
          ]

          cfg =
            if is_binary(password) do
              Keyword.put(base, :password, password)
            else
              base
            end

          {:ok, cfg}
        end

      true ->
        {:error, :missing_database_url}
    end
  end

  defp decode_query_params(q) when is_binary(q) and q != "" do
    URI.decode_query(q)
  rescue
    _ -> %{}
  end

  defp decode_query_params(_), do: %{}

  defp extract_database_name(path) when is_binary(path) do
    cleaned =
      path
      |> String.trim_leading("/")
      |> String.trim()
      |> URI.decode()

    if cleaned != "" and not String.contains?(cleaned, "/") do
      cleaned
    else
      nil
    end
  end

  defp extract_database_name(_), do: nil

  defp extract_host_or_socket(host, _query_map) when is_binary(host) and host != "" do
    clean_host =
      host
      |> String.trim_leading("[")
      |> String.trim_trailing("]")

    if clean_host == "" do
      {:error, :invalid_database_url}
    else
      {:ok, [hostname: clean_host]}
    end
  end

  defp extract_host_or_socket(_, query_map) do
    case non_blank(Map.get(query_map, "host")) do
      sock when is_binary(sock) ->
        if String.starts_with?(sock, "/") do
          {:ok, [socket_dir: sock]}
        else
          {:ok, [hostname: sock]}
        end

      nil ->
        {:error, :invalid_database_url}
    end
  end

  defp extract_port(port, _raw_port) when is_integer(port) and port >= 1 and port <= 65_535 do
    {:ok, port}
  end

  defp extract_port(port, _raw_port) when is_integer(port), do: {:error, :invalid_database_port}

  defp extract_port(nil, raw_port) do
    case non_blank(raw_port) do
      nil ->
        {:ok, @default_pg_port}

      str ->
        case Integer.parse(str) do
          {n, ""} when n >= 1 and n <= 65_535 -> {:ok, n}
          _ -> {:error, :invalid_database_port}
        end
    end
  end

  defp extract_auth(userinfo, env) when is_binary(userinfo) and userinfo != "" do
    case String.split(userinfo, ":", parts: 2) do
      [raw_user, raw_pass] ->
        [username: URI.decode(raw_user), password: URI.decode(raw_pass)]

      [raw_user] ->
        base = [username: URI.decode(raw_user)]

        case Map.get(env, "WALLY_PG_PASSWORD") do
          pw when is_binary(pw) -> Keyword.put(base, :password, pw)
          _ -> base
        end
    end
  end

  defp extract_auth(_, env) do
    base =
      case non_blank(Map.get(env, "WALLY_PG_USER")) do
        u when is_binary(u) -> [username: u]
        nil -> []
      end

    case Map.get(env, "WALLY_PG_PASSWORD") do
      pw when is_binary(pw) -> Keyword.put(base, :password, pw)
      _ -> base
    end
  end

  defp resolve_pool_size(env) do
    raw =
      non_blank(Map.get(env, "WALLY_DATABASE_POOL_SIZE")) ||
        Application.get_env(:wally_west, :database_pool_size)

    case raw do
      n when is_integer(n) ->
        clamp_pool_size(n)

      str when is_binary(str) ->
        case Integer.parse(String.trim(str)) do
          {n, ""} -> clamp_pool_size(n)
          _ -> @default_pool_size
        end

      _ ->
        @default_pool_size
    end
  end

  defp clamp_pool_size(n) when is_integer(n) do
    n |> max(@min_pool_size) |> min(@max_pool_size)
  end

  defp resolve_prepare_mode(env) do
    raw =
      non_blank(Map.get(env, "WALLY_DATABASE_PREPARE")) ||
        Application.get_env(:wally_west, :database_prepare)

    case raw do
      :named ->
        :named

      str when is_binary(str) ->
        if String.downcase(String.trim(str)) == "named", do: :named, else: :unnamed

      _ ->
        :unnamed
    end
  end

  defp resolve_ssl(env, url_sslmode) do
    url_default =
      case is_binary(url_sslmode) && String.downcase(String.trim(url_sslmode)) do
        mode when mode in ["require", "verify-ca", "verify-full", "true", "1"] -> true
        mode when mode in ["disable", "false", "0"] -> false
        _ -> false
      end

    resolve_ssl_override(env, url_default)
  end

  defp resolve_ssl_override(env, fallback) do
    case parse_bool(Map.get(env, "WALLY_DATABASE_SSL")) do
      {:ok, val} ->
        val

      :unset ->
        case Application.get_env(:wally_west, :database_ssl) do
          b when is_boolean(b) -> b
          raw when is_binary(raw) -> match?({:ok, true}, parse_bool(raw))
          _ -> fallback
        end
    end
  end

  defp parse_bool(raw) when is_binary(raw) do
    case raw |> String.trim() |> String.downcase() do
      v when v in ["true", "1", "yes", "require"] -> {:ok, true}
      v when v in ["false", "0", "no", "disable"] -> {:ok, false}
      _ -> :unset
    end
  end

  defp parse_bool(b) when is_boolean(b), do: {:ok, b}
  defp parse_bool(_), do: :unset

  defp extract_dets_usage_pct(metrics_map) do
    case Map.get(metrics_map, "dets_usage_pct", Map.get(metrics_map, :dets_usage_pct)) do
      n when is_number(n) ->
        n * 1.0

      _ ->
        bytes = WallyWest.TieredStorage.dets_size_bytes()
        limit = WallyWest.TieredStorage.dets_limit_bytes()
        Float.round(bytes * 100.0 / max(limit, 1), 2)
    end
  end

  defp extract_runners_online(metrics_map) do
    case Map.get(metrics_map, "runners_online", Map.get(metrics_map, :runners_online)) do
      n when is_integer(n) and n >= 0 ->
        n

      _ ->
        if Process.whereis(WallyWest.Runners) do
          WallyWest.Runners.fleet_summary().runners_online
        else
          0
        end
    end
  end

  defp extract_total_runs(metrics_map) do
    case Map.get(
           metrics_map,
           "total_runs_dispatched",
           Map.get(metrics_map, :total_runs_dispatched)
         ) do
      n when is_integer(n) and n >= 0 ->
        n

      _ ->
        if Process.whereis(WallyWest.Queue) do
          WallyWest.Queue.storage_metrics().total_runs_dispatched
        else
          0
        end
    end
  end

  defp maybe_append_reason(acc, true, msg), do: [msg | acc]
  defp maybe_append_reason(acc, false, _msg), do: acc

  defp non_blank(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp non_blank(_), do: nil
end
