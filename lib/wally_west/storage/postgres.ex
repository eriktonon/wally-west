defmodule WallyWest.Storage.Postgres do
  @moduledoc """
  Motor de persistência PostgreSQL 16+ / PgBouncer (`pool_mode = transaction`) do Wally West (`v1.0` Cluster HA).

  ## Garantias Arquiteturais & Planos de Execução (`EXPLAIN (ANALYZE, BUFFERS)`)

  1. **Lock-Free Runner Claiming (`FOR UPDATE SKIP LOCKED`)**:
     - `claim_for_runner/3` e `claim_next_local/2` combinam o índice parcial
       `idx_wally_jobs_ready_queue` (`WHERE status = 'queued' AND superseded = FALSE`)
       e o índice GIN `idx_wally_jobs_runs_on_gin` (`runs_on <@ $1::text[]`), evitando
       `Seq Scan` e eliminando contenção entre `2..N` controladores concorrentes:
       ```sql
       -- EXPLAIN (ANALYZE, BUFFERS)
       -- Limit -> LockRows (FOR UPDATE SKIP LOCKED)
       --   -> Index Scan using idx_wally_jobs_ready_queue on wally_jobs_YYYY_MM
       --        Filter: (runs_on <@ $1::text[])
       ```
  2. **PgBouncer Transaction-Pool Safe**:
     - `prepare: :unnamed` por padrão + `pg_advisory_xact_lock(83902026)` estritamente
       escopado à transação DDL de bootstrap (`migrate!/1`), zero vazamento de sessão.
  3. **Zero MVCC Bloat de Logs**:
     - Durante `status == "running"`, `wally_jobs.payload` grava `log: nil` (os deltas
       fluem via `WallyWest.PubSub` + ring buffer ETS `:wally_live_logs_ets`), hidratando
       automaticamente na leitura e gravando apenas metadados/offload `.log.gz` no `finish`.
  4. **Particionamento Nativo (`PARTITION BY RANGE`)**:
     - `wally_triggers`, `wally_jobs` e `wally_audit_events` possuem partições mensais
       automáticas (`YYYY_MM` para mês anterior, atual e próximo) + `DEFAULT` partition.
  """

  @behaviour WallyWest.Storage.Adapter

  use Supervisor
  require Logger

  @pool WallyWest.Storage.Postgres.Pool
  @advisory_lock_key 83_902_026
  @schema_version 1
  @atoms_loaded_pt_key {__MODULE__, :core_atoms_loaded}

  @dummy_runner_sha256 :crypto.hash(:sha256, "wally_rnr_dummy_constant_time_postgres_auth_v1")

  @hkdf_salt "wally-west:integrations:hkdf:v1"
  @hkdf_info "wally-west:system-kv:aes-256-gcm:v1"
  @dev_ikm_seed "wally-west:local-dev-vault-seed:v1"

  # --- Bootstrap Child Module ---

  defmodule Bootstrap do
    @moduledoc false
    use GenServer
    require Logger

    def start_link(opts) do
      GenServer.start_link(__MODULE__, opts)
    end

    @impl true
    def init(opts) do
      pool = Keyword.get(opts, :pool, WallyWest.Storage.Postgres.Pool)

      case run_with_retry(pool, 15) do
        :ok ->
          {:ok, %{pool: pool}}

        {:error, reason} ->
          Logger.error("postgres schema bootstrap failed: #{inspect(reason)}")
          {:stop, {:postgres_bootstrap_failed, reason}}
      end
    end

    defp run_with_retry(pool, attempts_left) do
      try do
        WallyWest.Storage.Postgres.migrate!(pool)
        :ok
      rescue
        error ->
          if attempts_left > 1 do
            Process.sleep(200)
            run_with_retry(pool, attempts_left - 1)
          else
            {:error, error}
          end
      catch
        :exit, reason ->
          if attempts_left > 1 do
            Process.sleep(200)
            run_with_retry(pool, attempts_left - 1)
          else
            {:error, reason}
          end
      end
    end
  end

  # --- Supervision & Low-Level Pool API ---

  @spec pool_name() :: atom()
  def pool_name, do: @pool

  def start_link(opts \\ []) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(opts) do
    cfg_result =
      case Keyword.get(opts, :database_config) do
        kw when is_list(kw) and kw != [] -> {:ok, kw}
        _ -> WallyWest.Storage.database_config()
      end

    case cfg_result do
      {:ok, db_opts} ->
        pool_opts = Keyword.put(db_opts, :name, @pool)

        children = [
          {Postgrex, pool_opts},
          {Bootstrap, [pool: @pool]}
        ]

        Supervisor.init(children, strategy: :rest_for_one)

      {:error, reason} ->
        {:stop, {:invalid_database_config, reason}}
    end
  end

  @impl WallyWest.Storage.Adapter
  @spec healthy?() :: boolean()
  def healthy? do
    case Process.whereis(@pool) do
      pid when is_pid(pid) ->
        case Postgrex.query(pid, "SELECT 1", [], timeout: 2_000) do
          {:ok, %Postgrex.Result{}} -> true
          _ -> false
        end

      nil ->
        false
    end
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  @spec query(iodata(), list(), keyword()) ::
          {:ok, Postgrex.Result.t()} | {:error, Exception.t()}
  def query(sql, params \\ [], opts \\ []) do
    {conn, pg_opts} = Keyword.pop(opts, :conn, @pool)
    Postgrex.query(conn, sql, params, pg_opts)
  end

  @spec query!(iodata(), list(), keyword()) :: Postgrex.Result.t()
  def query!(sql, params \\ [], opts \\ []) do
    {conn, pg_opts} = Keyword.pop(opts, :conn, @pool)
    Postgrex.query!(conn, sql, params, pg_opts)
  end

  @spec transaction((DBConnection.t() -> result), keyword()) ::
          {:ok, result} | {:error, any()}
        when result: var
  def transaction(fun, opts \\ []) when is_function(fun, 1) do
    {conn, pg_opts} = Keyword.pop(opts, :conn, @pool)
    Postgrex.transaction(conn, fun, pg_opts)
  end

  # --- Idempotent Migrations, Range Partitioning & Rollback ---

  @doc """
  Executa todas as migrações DDL de forma idempotente sob `pg_advisory_xact_lock(83902026)`,
  prevenindo corridas quando múltiplos pods iniciam simultaneamente.
  """
  @spec migrate!(DBConnection.conn()) :: :ok
  def migrate!(conn_or_pool \\ @pool) do
    ensure_core_atoms_loaded()

    {:ok, :ok} =
      Postgrex.transaction(
        conn_or_pool,
        fn tx ->
          Postgrex.query!(tx, "SELECT pg_advisory_xact_lock($1)", [@advisory_lock_key])

          Enum.each(ddl_statements(), fn stmt ->
            Postgrex.query!(tx, stmt, [])
          end)

          ensure_partitions_in_tx!(tx, DateTime.utc_now())

          if Code.ensure_loaded?(WallyWest.PluginStorage) and
               function_exported?(WallyWest.PluginStorage, :ensure_pg_table!, 1) do
            WallyWest.PluginStorage.ensure_pg_table!(tx)
          end

          Postgrex.query!(
            tx,
            """
            INSERT INTO wally_schema_migrations (version, name, applied_at)
            VALUES ($1, $2, NOW())
            ON CONFLICT (version) DO NOTHING
            """,
            [@schema_version, "v1_cluster_ha_baseline"]
          )

          :ok
        end,
        timeout: 60_000
      )

    :ok
  end

  @doc """
  Garante partições mensais `YYYY_MM` (mês anterior, atual e próximo) + `DEFAULT`
  para `wally_triggers`, `wally_jobs` e `wally_audit_events`.
  """
  @spec ensure_partitions!(DBConnection.conn(), DateTime.t()) :: :ok
  def ensure_partitions!(conn_or_pool \\ @pool, %DateTime{} = ref_dt \\ DateTime.utc_now()) do
    {:ok, :ok} =
      Postgrex.transaction(
        conn_or_pool,
        fn tx ->
          Postgrex.query!(tx, "SELECT pg_advisory_xact_lock($1)", [@advisory_lock_key])
          ensure_partitions_in_tx!(tx, ref_dt)
          :ok
        end,
        timeout: 30_000
      )

    :ok
  end

  @doc """
  Script de reversão (`down`) validado do schema `v1_cluster_ha_baseline`.
  """
  @spec rollback!(DBConnection.conn(), keyword()) :: :ok
  def rollback!(conn_or_pool \\ @pool, opts \\ []) do
    if Keyword.get(opts, :confirm, false) == true do
      {:ok, :ok} =
        Postgrex.transaction(
          conn_or_pool,
          fn tx ->
            Postgrex.query!(tx, "SELECT pg_advisory_xact_lock($1)", [@advisory_lock_key])

            Enum.each(rollback_ddl_statements(), fn stmt ->
              Postgrex.query!(tx, stmt, [])
            end)

            :ok
          end,
          timeout: 60_000
        )

      :ok
    else
      raise ArgumentError, "rollback!/2 requires explicit confirm: true"
    end
  end

  @doc """
  Trunca todas as tabelas operacionais do Wally West (`ExUnit` reset rápido).
  """
  @spec reset!() :: :ok
  def reset! do
    if Process.whereis(@pool) do
      if Code.ensure_loaded?(WallyWest.PluginStorage) and
           function_exported?(WallyWest.PluginStorage, :ensure_pg_table!, 1) do
        _ = WallyWest.PluginStorage.ensure_pg_table!(@pool)
      end

      query!(
        """
        TRUNCATE
          wally_pipelines,
          wally_triggers,
          wally_jobs,
          wally_runners,
          wally_vault_entries,
          wally_system_kv,
          wally_audit_events,
          wally_artifacts_meta,
          wally_scheduler_leases,
          wally_pubsub_overflow,
          wally_plugin_kv
        RESTART IDENTITY
        """,
        []
      )
    end

    if Code.ensure_loaded?(WallyWest.PubSub) and
         function_exported?(WallyWest.PubSub, :reset_live_logs, 0) do
      WallyWest.PubSub.reset_live_logs()
    end

    :ok
  end

  @doc false
  def ddl_statements do
    [
      """
      CREATE TABLE IF NOT EXISTS wally_schema_migrations (
        version INTEGER PRIMARY KEY,
        name TEXT NOT NULL,
        applied_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS wally_pipelines (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        origin TEXT NOT NULL DEFAULT 'studio',
        provider TEXT,
        repo TEXT,
        file_path TEXT,
        definition_hash TEXT,
        runs_on TEXT[] NOT NULL DEFAULT '{}'::text[],
        payload BYTEA NOT NULL,
        inserted_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
      )
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_pipelines_inserted_at
      ON wally_pipelines (inserted_at ASC, id ASC)
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_pipelines_provider_repo
      ON wally_pipelines (provider, lower(repo))
      WHERE provider IS NOT NULL AND repo IS NOT NULL
      """,
      """
      CREATE TABLE IF NOT EXISTS wally_triggers (
        id TEXT NOT NULL,
        pipeline_id TEXT NOT NULL,
        kind TEXT NOT NULL,
        rule BOOLEAN NOT NULL DEFAULT FALSE,
        next_fire_at TIMESTAMPTZ,
        concurrency_gate TEXT,
        downstream_fired BOOLEAN NOT NULL DEFAULT FALSE,
        revision TEXT,
        branch TEXT,
        event TEXT,
        payload BYTEA NOT NULL,
        inserted_at TIMESTAMPTZ NOT NULL,
        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
        PRIMARY KEY (id, inserted_at)
      ) PARTITION BY RANGE (inserted_at)
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_triggers_id
      ON wally_triggers (id)
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_triggers_pipeline_runs
      ON wally_triggers (pipeline_id, inserted_at ASC)
      WHERE rule = FALSE
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_triggers_due_rules
      ON wally_triggers (next_fire_at ASC)
      WHERE rule = TRUE AND next_fire_at IS NOT NULL
      """,
      """
      CREATE TABLE IF NOT EXISTS wally_jobs (
        id TEXT NOT NULL,
        pipeline_id TEXT NOT NULL,
        trigger_id TEXT NOT NULL,
        step_key TEXT NOT NULL,
        status TEXT NOT NULL,
        superseded BOOLEAN NOT NULL DEFAULT FALSE,
        attempt INTEGER NOT NULL DEFAULT 1,
        runs_on TEXT[] NOT NULL DEFAULT '{}'::text[],
        runner_id TEXT,
        lease_id TEXT,
        lease_epoch BIGINT NOT NULL DEFAULT 0,
        lease_expires_at BIGINT,
        approval_expires_at TIMESTAMPTZ,
        log_offloaded BOOLEAN NOT NULL DEFAULT FALSE,
        has_inline_log BOOLEAN NOT NULL DEFAULT FALSE,
        log_bytes BIGINT NOT NULL DEFAULT 0,
        log_lines BIGINT NOT NULL DEFAULT 0,
        log_sha256 TEXT,
        payload BYTEA NOT NULL,
        inserted_at TIMESTAMPTZ NOT NULL,
        started_at TIMESTAMPTZ,
        finished_at TIMESTAMPTZ,
        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
        PRIMARY KEY (id, inserted_at)
      ) PARTITION BY RANGE (inserted_at)
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_jobs_id
      ON wally_jobs (id)
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_jobs_trigger_id
      ON wally_jobs (trigger_id, inserted_at ASC, id ASC)
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_jobs_pipeline_id
      ON wally_jobs (pipeline_id)
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_jobs_lease_id
      ON wally_jobs (lease_id)
      WHERE lease_id IS NOT NULL
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_jobs_runs_on_gin
      ON wally_jobs USING GIN (runs_on)
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_jobs_ready_queue
      ON wally_jobs (inserted_at ASC, id ASC)
      WHERE status = 'queued' AND superseded = FALSE
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_jobs_running_runner
      ON wally_jobs (runner_id)
      WHERE status = 'running'
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_jobs_lease_expiry
      ON wally_jobs (lease_expires_at ASC)
      WHERE status = 'running' AND superseded = FALSE AND lease_id IS NOT NULL
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_jobs_gate_expiry
      ON wally_jobs (approval_expires_at ASC)
      WHERE status = 'waiting_approval' AND superseded = FALSE AND approval_expires_at IS NOT NULL
      """,
      """
      CREATE TABLE IF NOT EXISTS wally_runners (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        state TEXT NOT NULL DEFAULT 'active',
        ephemeral BOOLEAN NOT NULL DEFAULT FALSE,
        tags TEXT[] NOT NULL DEFAULT '{}'::text[],
        slots INTEGER NOT NULL DEFAULT 4,
        reported_busy_slots INTEGER NOT NULL DEFAULT 0,
        token_sha256 BYTEA UNIQUE,
        token_sha256_prefix TEXT,
        last_seen_unix_ms BIGINT,
        inserted_unix_us BIGINT NOT NULL,
        payload BYTEA NOT NULL,
        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
      )
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_runners_inserted_us
      ON wally_runners (inserted_unix_us ASC, id ASC)
      """,
      """
      CREATE TABLE IF NOT EXISTS wally_vault_entries (
        entry_key BYTEA PRIMARY KEY,
        key_label TEXT NOT NULL,
        payload BYTEA NOT NULL,
        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS wally_system_kv (
        kv_key TEXT PRIMARY KEY,
        kv_value BYTEA,
        int_value BIGINT,
        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS wally_audit_events (
        seq BIGSERIAL NOT NULL,
        event_hash TEXT NOT NULL,
        at TIMESTAMPTZ NOT NULL,
        at_iso TEXT NOT NULL,
        actor_id TEXT,
        actor_email TEXT,
        actor_text TEXT,
        action TEXT NOT NULL,
        resource TEXT NOT NULL,
        resource_id TEXT NOT NULL DEFAULT '',
        before_hash TEXT,
        after_hash TEXT,
        payload JSONB NOT NULL,
        PRIMARY KEY (event_hash, at)
      ) PARTITION BY RANGE (at)
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_audit_events_order
      ON wally_audit_events (at DESC, seq DESC)
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_audit_events_resource
      ON wally_audit_events (resource, resource_id, at DESC, seq DESC)
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_audit_events_actor_text
      ON wally_audit_events (actor_text, at DESC, seq DESC)
      WHERE actor_text IS NOT NULL
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_audit_events_actor_id
      ON wally_audit_events (actor_id, at DESC, seq DESC)
      WHERE actor_id IS NOT NULL
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_audit_events_actor_email
      ON wally_audit_events (actor_email, at DESC, seq DESC)
      WHERE actor_email IS NOT NULL
      """,
      """
      CREATE TABLE IF NOT EXISTS wally_artifacts_meta (
        trigger_id TEXT NOT NULL,
        step_key TEXT NOT NULL,
        name TEXT NOT NULL,
        size_bytes BIGINT NOT NULL CHECK (size_bytes >= 0),
        sha256 TEXT NOT NULL,
        storage_backend TEXT NOT NULL DEFAULT 's3',
        inserted_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
        PRIMARY KEY (trigger_id, step_key, name)
      )
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_artifacts_meta_trigger
      ON wally_artifacts_meta (trigger_id, step_key, name)
      """,
      """
      CREATE TABLE IF NOT EXISTS wally_scheduler_leases (
        lease_name TEXT PRIMARY KEY,
        holder_id TEXT NOT NULL,
        fencing_epoch BIGINT NOT NULL DEFAULT 1,
        expires_at_ms BIGINT NOT NULL,
        metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
        updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS wally_pubsub_overflow (
        id TEXT PRIMARY KEY,
        origin TEXT NOT NULL,
        event_type TEXT NOT NULL,
        payload_json TEXT NOT NULL,
        created_at_ms BIGINT NOT NULL
      )
      """,
      """
      CREATE INDEX IF NOT EXISTS idx_wally_pubsub_overflow_created
      ON wally_pubsub_overflow (created_at_ms)
      """
    ]
  end

  @doc false
  def rollback_ddl_statements do
    [
      "DROP TABLE IF EXISTS wally_pubsub_overflow CASCADE",
      "DROP TABLE IF EXISTS wally_scheduler_leases CASCADE",
      "DROP TABLE IF EXISTS wally_artifacts_meta CASCADE",
      "DROP TABLE IF EXISTS wally_audit_events CASCADE",
      "DROP TABLE IF EXISTS wally_system_kv CASCADE",
      "DROP TABLE IF EXISTS wally_vault_entries CASCADE",
      "DROP TABLE IF EXISTS wally_runners CASCADE",
      "DROP TABLE IF EXISTS wally_jobs CASCADE",
      "DROP TABLE IF EXISTS wally_triggers CASCADE",
      "DROP TABLE IF EXISTS wally_pipelines CASCADE",
      "DROP TABLE IF EXISTS wally_schema_migrations CASCADE"
    ]
  end

  defp ensure_partitions_in_tx!(tx, %DateTime{} = ref_dt) do
    utc_dt = normalize_dt(ref_dt)

    months = [
      shift_month(utc_dt.year, utc_dt.month, -1),
      {utc_dt.year, utc_dt.month},
      shift_month(utc_dt.year, utc_dt.month, 1)
    ]

    tables = ["wally_triggers", "wally_jobs", "wally_audit_events"]

    Enum.each(tables, fn base_table ->
      Enum.each(months, fn {year, month} ->
        {next_year, next_month} = shift_month(year, month, 1)
        suffix = format_year_month(year, month)
        part_name = "#{base_table}_#{suffix}"
        from_lit = format_month_start_iso(year, month)
        to_lit = format_month_start_iso(next_year, next_month)

        create_sql = """
        CREATE TABLE IF NOT EXISTS #{part_name}
        PARTITION OF #{base_table}
        FOR VALUES FROM ('#{from_lit}') TO ('#{to_lit}')
        """

        Postgrex.query!(tx, "SAVEPOINT sp_wally_part", [])

        case Postgrex.query(tx, create_sql, []) do
          {:ok, _} ->
            Postgrex.query!(tx, "RELEASE SAVEPOINT sp_wally_part", [])

          {:error, %Postgrex.Error{} = err} ->
            Logger.warning(
              "skipping monthly partition #{part_name} (covered by default): #{Exception.message(err)}"
            )

            Postgrex.query!(tx, "ROLLBACK TO SAVEPOINT sp_wally_part", [])
            Postgrex.query!(tx, "RELEASE SAVEPOINT sp_wally_part", [])
        end
      end)

      Postgrex.query!(
        tx,
        "CREATE TABLE IF NOT EXISTS #{base_table}_default PARTITION OF #{base_table} DEFAULT",
        []
      )
    end)

    :ok
  end

  # --- ETF Safe Serialization & System Secret Sealing ---

  @doc """
  Serializa um termo Elixir em `BYTEA` comprimido.
  """
  @spec encode_term(term()) :: binary()
  def encode_term(term) do
    :erlang.term_to_binary(term, [:compressed])
  end

  @doc """
  Serializa uma chave de termo Elixir de forma determinística (sem compressão) para uso como PK `BYTEA`.
  """
  @spec encode_key_term(term()) :: binary()
  def encode_key_term(term) do
    :erlang.term_to_binary(term)
  end

  @doc """
  Desserializa um `BYTEA` com `Plug.Crypto.non_executable_binary_to_term(bin, [:safe])`,
  garantindo carregamento prévio de todos os átomos dos módulos compilados de `:wally_west`
  e bloqueando qualquer termo executável (zero warnings `Sobelow.Misc.BinToTerm`).
  """
  @spec decode_term(binary()) :: term()
  def decode_term(bin) when is_binary(bin) do
    ensure_core_atoms_loaded()

    try do
      Plug.Crypto.non_executable_binary_to_term(bin, [:safe])
    rescue
      ArgumentError ->
        ensure_core_atoms_loaded(true)
        Plug.Crypto.non_executable_binary_to_term(bin, [:safe])
    end
  end

  @doc """
  Sela um binário sensível (ex.: `plugin-sts-keys.json`) com `HKDF-SHA256` + `AES-256-GCM`
  derivado de `WALLY_MASTER_KEY` (ou seed determinístico em `:dev`/`:test`).
  """
  @spec seal_system_secret(binary(), binary()) :: binary()
  def seal_system_secret(plaintext, aad \\ "wally_system_kv:v1")
      when is_binary(plaintext) and is_binary(aad) do
    key32 = derive_system_key32()
    iv = :crypto.strong_rand_bytes(12)

    {ct, tag} =
      :crypto.crypto_one_time_aead(:aes_256_gcm, key32, iv, plaintext, aad, 16, true)

    Jason.encode!(%{
      "v" => 1,
      "alg" => "AES-256-GCM",
      "iv" => Base.encode64(iv),
      "ct" => Base.encode64(ct),
      "tag" => Base.encode64(tag)
    })
  end

  @doc """
  Abre um binário selado por `seal_system_secret/2`.
  """
  @spec unseal_system_secret(binary(), binary()) :: {:ok, binary()} | :error
  def unseal_system_secret(sealed_bin, aad \\ "wally_system_kv:v1")
      when is_binary(sealed_bin) and is_binary(aad) do
    with {:ok,
          %{"v" => 1, "alg" => "AES-256-GCM", "iv" => iv_b64, "ct" => ct_b64, "tag" => tag_b64}} <-
           Jason.decode(sealed_bin),
         {:ok, iv} when byte_size(iv) == 12 <- Base.decode64(iv_b64),
         {:ok, ct} <- Base.decode64(ct_b64),
         {:ok, tag} when byte_size(tag) == 16 <- Base.decode64(tag_b64) do
      key32 = derive_system_key32()

      case :crypto.crypto_one_time_aead(:aes_256_gcm, key32, iv, ct, aad, tag, false) do
        pt when is_binary(pt) ->
          {:ok, pt}

        :error ->
          case derive_previous_system_key32() do
            prev when is_binary(prev) and byte_size(prev) == 32 ->
              case :crypto.crypto_one_time_aead(:aes_256_gcm, prev, iv, ct, aad, tag, false) do
                pt when is_binary(pt) -> {:ok, pt}
                :error -> :error
              end

            _ ->
              :error
          end
      end
    else
      _ -> :error
    end
  end

  # --- 1. Pipelines & Meta ---

  @impl WallyWest.Storage.Adapter
  def put_pipeline(%{} = pipeline) do
    put_pipeline_conn(pipeline, @pool)
  end

  @doc false
  def put_pipeline_conn(%{} = pipeline, conn) do
    inserted_at = normalize_dt(Map.get(pipeline, :inserted_at))
    normalized = Map.put(pipeline, :inserted_at, inserted_at)

    id = to_string(Map.fetch!(normalized, :id))
    name = to_string(Map.get(normalized, :name, id))
    origin = to_string(Map.get(normalized, :origin, :studio))
    provider = opt_str(Map.get(normalized, :provider))
    repo = opt_str(Map.get(normalized, :repo))
    file_path = opt_str(Map.get(normalized, :file_path))
    def_hash = opt_str(Map.get(normalized, :definition_hash))
    runs_on = normalize_tags(Map.get(normalized, :runs_on, []))
    payload = encode_term(normalized)

    query!(
      """
      INSERT INTO wally_pipelines (
        id, name, origin, provider, repo, file_path, definition_hash, runs_on, payload, inserted_at, updated_at
      )
      VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, NOW())
      ON CONFLICT (id) DO UPDATE SET
        name = EXCLUDED.name,
        origin = EXCLUDED.origin,
        provider = EXCLUDED.provider,
        repo = EXCLUDED.repo,
        file_path = EXCLUDED.file_path,
        definition_hash = EXCLUDED.definition_hash,
        runs_on = EXCLUDED.runs_on,
        payload = EXCLUDED.payload,
        updated_at = NOW()
      """,
      [id, name, origin, provider, repo, file_path, def_hash, runs_on, payload, inserted_at],
      conn: conn
    )

    normalized
  end

  @impl WallyWest.Storage.Adapter
  def get_pipeline(id) when is_binary(id) do
    case query!("SELECT payload FROM wally_pipelines WHERE id = $1 LIMIT 1", [id]).rows do
      [[bin]] -> decode_term(bin)
      _ -> nil
    end
  end

  def get_pipeline(_), do: nil

  @impl WallyWest.Storage.Adapter
  def list_pipelines do
    query!("SELECT payload FROM wally_pipelines ORDER BY inserted_at ASC, id ASC", []).rows
    |> Enum.map(fn [bin] -> decode_term(bin) end)
  end

  @impl WallyWest.Storage.Adapter
  def delete_pipeline(id) when is_binary(id) do
    {:ok, res} =
      transaction(fn tx ->
        case Postgrex.query!(tx, "SELECT id FROM wally_pipelines WHERE id = $1 FOR UPDATE", [id]).rows do
          [] ->
            {:error, :not_found}

          [[_]] ->
            busy? =
              case Postgrex.query!(
                     tx,
                     "SELECT 1 FROM wally_jobs WHERE pipeline_id = $1 AND status = 'running' LIMIT 1",
                     [id]
                   ).rows do
                [[1]] -> true
                _ -> false
              end

            if busy? do
              {:error, :pipeline_busy}
            else
              trigger_rows =
                Postgrex.query!(
                  tx,
                  """
                  SELECT id FROM wally_triggers WHERE pipeline_id = $1
                  UNION
                  SELECT DISTINCT trigger_id FROM wally_jobs WHERE pipeline_id = $1
                  """,
                  [id]
                ).rows

              trigger_ids =
                trigger_rows
                |> Enum.map(fn [tid] -> tid end)
                |> Enum.filter(&is_binary/1)

              job_rows =
                Postgrex.query!(tx, "SELECT id FROM wally_jobs WHERE pipeline_id = $1", [id]).rows

              Postgrex.query!(tx, "DELETE FROM wally_jobs WHERE pipeline_id = $1", [id])
              Postgrex.query!(tx, "DELETE FROM wally_triggers WHERE pipeline_id = $1", [id])
              Postgrex.query!(tx, "DELETE FROM wally_pipelines WHERE id = $1", [id])

              Postgrex.query!(
                tx,
                "DELETE FROM wally_system_kv WHERE kv_key = $1",
                [meta_kv_key({:gitops_upstream, id})]
              )

              if trigger_ids != [] do
                Postgrex.query!(
                  tx,
                  "DELETE FROM wally_artifacts_meta WHERE trigger_id = ANY($1::text[])",
                  [trigger_ids]
                )
              end

              {:ok, Enum.map(job_rows, fn [jid] -> jid end)}
            end
        end
      end)

    case res do
      {:ok, deleted_job_ids} ->
        Enum.each(deleted_job_ids, &clear_live_log_safe/1)
        {:ok, %{deleted: true, id: id}}

      {:error, _} = err ->
        err
    end
  end

  def delete_pipeline(_), do: {:error, :not_found}

  def put_meta(key, value) do
    put_meta_conn(key, value, @pool)
  end

  @doc false
  def put_meta_conn(key, value, conn) do
    kv_key = meta_kv_key(key)
    int_val = if is_integer(value), do: value, else: nil
    bin_val = encode_term(value)

    query!(
      """
      INSERT INTO wally_system_kv (kv_key, kv_value, int_value, updated_at)
      VALUES ($1, $2, $3, NOW())
      ON CONFLICT (kv_key) DO UPDATE SET
        kv_value = EXCLUDED.kv_value,
        int_value = EXCLUDED.int_value,
        updated_at = NOW()
      """,
      [kv_key, bin_val, int_val],
      conn: conn
    )

    :ok
  end

  def get_meta(key, default \\ nil) do
    kv_key = meta_kv_key(key)

    case query!(
           "SELECT int_value, kv_value FROM wally_system_kv WHERE kv_key = $1 LIMIT 1",
           [kv_key]
         ).rows do
      [[int_val, _]] when is_integer(int_val) -> int_val
      [[_, bin_val]] when is_binary(bin_val) -> decode_term(bin_val)
      _ -> default
    end
  end

  def delete_meta(key) do
    query!("DELETE FROM wally_system_kv WHERE kv_key = $1", [meta_kv_key(key)])
    :ok
  end

  def increment_counter(key, delta \\ 1) when is_integer(delta) do
    kv_key = counter_kv_key(key)

    [[next_val]] =
      query!(
        """
        INSERT INTO wally_system_kv (kv_key, kv_value, int_value, updated_at)
        VALUES ($1, NULL, $2, NOW())
        ON CONFLICT (kv_key) DO UPDATE SET
          int_value = COALESCE(wally_system_kv.int_value, 0) + EXCLUDED.int_value,
          kv_value = NULL,
          updated_at = NOW()
        RETURNING int_value
        """,
        [kv_key, delta]
      ).rows

    next_val
  end

  # --- 2. Triggers & Schedules ---

  @impl WallyWest.Storage.Adapter
  def put_trigger(%{} = trigger) do
    put_trigger_conn(trigger, @pool)
  end

  @doc false
  def put_trigger_conn(%{} = trigger, conn) do
    inserted_at = normalize_dt(Map.get(trigger, :inserted_at))
    normalized = Map.put(trigger, :inserted_at, inserted_at)

    id = to_string(Map.fetch!(normalized, :id))
    pipeline_id = to_string(Map.fetch!(normalized, :pipeline_id))
    kind = to_string(Map.get(normalized, :kind, "manual"))
    rule? = Map.get(normalized, :rule, false) == true
    next_fire_at = normalize_optional_dt(Map.get(normalized, :next_fire_at))
    concurrency_gate = opt_str(Map.get(normalized, :concurrency_gate))
    downstream_fired? = Map.get(normalized, :downstream_fired, false) == true
    revision = opt_str(Map.get(normalized, :revision))
    branch = opt_str(Map.get(normalized, :branch))
    event = opt_str(Map.get(normalized, :event))
    payload = encode_term(normalized)

    query!(
      """
      INSERT INTO wally_triggers (
        id, pipeline_id, kind, rule, next_fire_at, concurrency_gate, downstream_fired,
        revision, branch, event, payload, inserted_at, updated_at
      )
      VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, NOW())
      ON CONFLICT (id, inserted_at) DO UPDATE SET
        pipeline_id = EXCLUDED.pipeline_id,
        kind = EXCLUDED.kind,
        rule = EXCLUDED.rule,
        next_fire_at = EXCLUDED.next_fire_at,
        concurrency_gate = EXCLUDED.concurrency_gate,
        downstream_fired = EXCLUDED.downstream_fired,
        revision = EXCLUDED.revision,
        branch = EXCLUDED.branch,
        event = EXCLUDED.event,
        payload = EXCLUDED.payload,
        updated_at = NOW()
      """,
      [
        id,
        pipeline_id,
        kind,
        rule?,
        next_fire_at,
        concurrency_gate,
        downstream_fired?,
        revision,
        branch,
        event,
        payload,
        inserted_at
      ],
      conn: conn
    )

    normalized
  end

  @impl WallyWest.Storage.Adapter
  def get_trigger(id) when is_binary(id) do
    case query!("SELECT payload FROM wally_triggers WHERE id = $1 LIMIT 1", [id]).rows do
      [[bin]] -> decode_term(bin)
      _ -> nil
    end
  end

  def get_trigger(_), do: nil

  @impl WallyWest.Storage.Adapter
  def list_triggers do
    query!("SELECT payload FROM wally_triggers ORDER BY inserted_at ASC, id ASC", []).rows
    |> Enum.map(fn [bin] -> decode_term(bin) end)
  end

  def run_ids_for_pipeline(pipeline_id) when is_binary(pipeline_id) do
    query!(
      "SELECT id FROM wally_triggers WHERE pipeline_id = $1 AND rule = FALSE ORDER BY inserted_at ASC, id ASC",
      [pipeline_id]
    ).rows
    |> Enum.map(fn [id] -> id end)
  end

  def run_ids_for_pipeline(_), do: []

  def due_schedules(now_ref \\ System.system_time(:millisecond)) do
    cutoff_dt =
      case now_ref do
        ms when is_integer(ms) -> DateTime.from_unix!(ms, :millisecond)
        %DateTime{} = dt -> normalize_dt(dt)
        _ -> DateTime.utc_now()
      end

    query!(
      """
      SELECT payload
      FROM wally_triggers
      WHERE rule = TRUE
        AND next_fire_at IS NOT NULL
        AND next_fire_at <= $1
      ORDER BY next_fire_at ASC, inserted_at ASC
      """,
      [cutoff_dt]
    ).rows
    |> Enum.map(fn [bin] -> decode_term(bin) end)
  end

  def delete_trigger(id) when is_binary(id) do
    query!("DELETE FROM wally_triggers WHERE id = $1", [id])
    :ok
  end

  def delete_trigger(_), do: :ok

  def delete_triggers([]), do: :ok

  def delete_triggers(ids) when is_list(ids) do
    clean_ids = Enum.filter(ids, &is_binary/1)

    if clean_ids != [] do
      query!("DELETE FROM wally_triggers WHERE id = ANY($1::text[])", [clean_ids])
    end

    :ok
  end

  def delete_rules_for_pipeline(pipeline_id) when is_binary(pipeline_id) do
    query!("DELETE FROM wally_triggers WHERE pipeline_id = $1 AND rule = TRUE", [pipeline_id])
    :ok
  end

  def delete_rules_for_pipeline(_), do: :ok

  # --- 3. Jobs & Lock-Free Claims ---

  @impl WallyWest.Storage.Adapter
  def put_job(%{} = job) do
    put_job_conn(job, @pool)
  end

  @doc false
  def put_job_conn(%{} = job, conn) do
    inserted_at = normalize_dt(Map.get(job, :inserted_at))
    caller_job = Map.put(job, :inserted_at, inserted_at)
    stored_job = sanitize_job_for_storage(caller_job)
    upsert_job_row!(conn, stored_job)
    caller_job
  end

  def put_jobs([]), do: :ok

  def put_jobs(jobs) when is_list(jobs) do
    {:ok, :ok} =
      transaction(fn tx ->
        Enum.each(jobs, fn job ->
          put_job_conn(job, tx)
        end)

        :ok
      end)

    :ok
  end

  @impl WallyWest.Storage.Adapter
  def get_job(id) when is_binary(id) do
    case query!("SELECT payload FROM wally_jobs WHERE id = $1 LIMIT 1", [id]).rows do
      [[bin]] -> decode_job_payload(bin)
      _ -> nil
    end
  end

  def get_job(_), do: nil

  def get_job_by_lease(lease_id) when is_binary(lease_id) do
    case query!("SELECT payload FROM wally_jobs WHERE lease_id = $1 LIMIT 1", [lease_id]).rows do
      [[bin]] -> decode_job_payload(bin)
      _ -> nil
    end
  end

  def get_job_by_lease(_), do: nil

  @impl WallyWest.Storage.Adapter
  def list_jobs do
    query!("SELECT payload FROM wally_jobs ORDER BY inserted_at ASC, id ASC", []).rows
    |> Enum.map(fn [bin] -> decode_job_payload(bin) end)
  end

  @impl WallyWest.Storage.Adapter
  def list_jobs_for_trigger(trigger_id) when is_binary(trigger_id) do
    query!(
      "SELECT payload FROM wally_jobs WHERE trigger_id = $1 ORDER BY inserted_at ASC, id ASC",
      [trigger_id]
    ).rows
    |> Enum.map(fn [bin] -> decode_job_payload(bin) end)
  end

  def list_jobs_for_trigger(_), do: []

  def delete_job(id) when is_binary(id) do
    query!("DELETE FROM wally_jobs WHERE id = $1", [id])
    clear_live_log_safe(id)
    :ok
  end

  def delete_job(_), do: :ok

  def delete_jobs([]), do: :ok

  def delete_jobs(ids) when is_list(ids) do
    clean_ids = Enum.filter(ids, &is_binary/1)

    if clean_ids != [] do
      query!("DELETE FROM wally_jobs WHERE id = ANY($1::text[])", [clean_ids])
      Enum.each(clean_ids, &clear_live_log_safe/1)
    end

    :ok
  end

  def has_queued? do
    case query!(
           "SELECT EXISTS (SELECT 1 FROM wally_jobs WHERE status = 'queued' AND superseded = FALSE)",
           []
         ).rows do
      [[true]] -> true
      _ -> false
    end
  end

  def has_queued_for?(runner_tags) when is_list(runner_tags) do
    tags = normalize_tags(runner_tags)

    case query!(
           """
           SELECT EXISTS (
             SELECT 1
             FROM wally_jobs
             WHERE status = 'queued'
               AND superseded = FALSE
               AND runs_on <@ $1::text[]
           )
           """,
           [tags]
         ).rows do
      [[true]] -> true
      _ -> false
    end
  end

  def has_queued_for?(_), do: false

  def count_running_for_runner(runner_id) when is_binary(runner_id) do
    case query!(
           "SELECT COUNT(*)::bigint FROM wally_jobs WHERE status = 'running' AND runner_id = $1",
           [runner_id]
         ).rows do
      [[n]] when is_integer(n) and n >= 0 -> n
      _ -> 0
    end
  end

  def count_running_for_runner(_), do: 0

  def queued_demand_by_tags do
    query!(
      """
      SELECT
        COALESCE(ARRAY(SELECT DISTINCT t FROM unnest(runs_on) AS t ORDER BY t), '{}'::text[]) AS canonical_tags,
        COUNT(*)::bigint AS queued_count
      FROM wally_jobs
      WHERE status = 'queued' AND superseded = FALSE
      GROUP BY 1
      ORDER BY 2 DESC, 1 ASC
      """,
      []
    ).rows
    |> Enum.map(fn [tags, cnt] ->
      %{runs_on: tags || [], queued: cnt}
    end)
  end

  def storage_metrics do
    [[counter_runs, pipelines, runs, jobs, inline, offloaded]] =
      query!(
        """
        SELECT
          COALESCE((SELECT int_value FROM wally_system_kv WHERE kv_key = $1), 0)::bigint,
          (SELECT COUNT(*)::bigint FROM wally_pipelines),
          (SELECT COUNT(*)::bigint FROM wally_triggers WHERE rule = FALSE),
          COUNT(*)::bigint,
          COUNT(*) FILTER (WHERE has_inline_log = TRUE)::bigint,
          COUNT(*) FILTER (WHERE log_offloaded = TRUE)::bigint
        FROM wally_jobs
        """,
        [counter_kv_key(:total_runs_dispatched)]
      ).rows

    %{
      total_runs_dispatched: max(counter_runs || 0, runs || 0),
      stored_pipelines_count: pipelines || 0,
      stored_runs_count: runs || 0,
      stored_jobs_count: jobs || 0,
      inline_log_jobs_count: inline || 0,
      offloaded_log_jobs_count: offloaded || 0
    }
  end

  def claim_next do
    {:ok, result} =
      transaction(fn tx ->
        case Postgrex.query!(
               tx,
               """
               SELECT id, inserted_at, payload
               FROM wally_jobs
               WHERE status = 'queued' AND superseded = FALSE
               ORDER BY inserted_at ASC, id ASC
               FOR UPDATE SKIP LOCKED
               LIMIT 1
               """,
               []
             ).rows do
          [] ->
            :empty

          [[_id, inserted_at, payload_bin]] ->
            now_dt = normalize_dt(DateTime.utc_now())
            job = decode_job_payload(payload_bin)

            claimed =
              job
              |> Map.merge(%{
                status: "running",
                started_at: now_dt,
                inserted_at: inserted_at,
                schema_version: @schema_version
              })

            upsert_job_row!(tx, sanitize_job_for_storage(claimed))
            {:ok, claimed}
        end
      end)

    result
  end

  @impl WallyWest.Storage.Adapter
  def claim_next_local(local_runner, slot) when is_map(local_runner) do
    _ = WallyWest.Workspaces.list_workspaces()

    runner_tags =
      normalize_tags(Map.get(local_runner, :tags) || Map.get(local_runner, "tags") || [])

    {:ok, result} =
      transaction(fn tx ->
        candidates = pg_wfq_candidates(tx, runner_tags, local_runner)
        running_counts = pg_running_counts_by_workspace(tx)

        case pg_lock_next_fair_candidate(tx, candidates, running_counts) do
          :empty ->
            :empty

          {:ok, inserted_at, db_epoch, job} ->
            now_dt = normalize_dt(DateTime.utc_now())
            next_epoch = max(db_epoch || 0, Map.get(job, :lease_epoch, 0)) + 1

            claimed =
              job
              |> Map.merge(%{
                status: "running",
                started_at: now_dt,
                inserted_at: inserted_at,
                scheduler_slot: slot,
                runner_id: "local",
                runner_name:
                  Map.get(local_runner, :name) || Map.get(local_runner, "name") || "local",
                runner_oci_runtime:
                  Map.get(local_runner, :oci_runtime) || Map.get(local_runner, "oci_runtime"),
                lease_id: nil,
                lease_epoch: next_epoch,
                lease_expires_at: nil,
                schema_version: @schema_version
              })

            upsert_job_row!(tx, sanitize_job_for_storage(claimed))
            {:ok, claimed}
        end
      end)

    result
  end

  @impl WallyWest.Storage.Adapter
  def claim_for_runner(runner_rec, slot_index, lease_ttl_ms)
      when is_map(runner_rec) and is_integer(lease_ttl_ms) do
    _ = WallyWest.Workspaces.list_workspaces()
    runner_tags = normalize_tags(Map.get(runner_rec, :tags) || Map.get(runner_rec, "tags") || [])

    {:ok, result} =
      transaction(fn tx ->
        candidates = pg_wfq_candidates(tx, runner_tags, runner_rec)
        running_counts = pg_running_counts_by_workspace(tx)

        case pg_lock_next_fair_candidate(tx, candidates, running_counts) do
          :empty ->
            :empty

          {:ok, inserted_at, db_epoch, job} ->
            pipeline_id = job.pipeline_id
            trigger_id = job.trigger_id

            pipeline =
              case Postgrex.query!(
                     tx,
                     "SELECT payload FROM wally_pipelines WHERE id = $1 LIMIT 1",
                     [pipeline_id]
                   ).rows do
                [[pbin]] -> decode_term(pbin)
                _ -> nil
              end

            trigger =
              case Postgrex.query!(
                     tx,
                     "SELECT payload FROM wally_triggers WHERE id = $1 LIMIT 1",
                     [trigger_id]
                   ).rows do
                [[tbin]] -> decode_term(tbin)
                _ -> nil
              end

            if step_exists_in_records?(trigger, pipeline, job.step_key) do
              now_dt = normalize_dt(DateTime.utc_now())
              next_epoch = max(db_epoch || 0, Map.get(job, :lease_epoch, 0)) + 1
              lease_id = "lse_" <> WallyWest.Ids.new()
              expires_at = System.system_time(:millisecond) + max(lease_ttl_ms, 10)

              claimed =
                job
                |> Map.merge(%{
                  status: "running",
                  started_at: now_dt,
                  inserted_at: inserted_at,
                  scheduler_slot: slot_index,
                  runner_id: Map.get(runner_rec, :id) || Map.get(runner_rec, "id"),
                  runner_name: Map.get(runner_rec, :name) || Map.get(runner_rec, "name"),
                  runner_oci_runtime:
                    Map.get(runner_rec, :oci_runtime) || Map.get(runner_rec, "oci_runtime"),
                  lease_id: lease_id,
                  lease_epoch: next_epoch,
                  lease_expires_at: expires_at,
                  schema_version: @schema_version
                })

              upsert_job_row!(tx, sanitize_job_for_storage(claimed))
              {:ok, claimed, pipeline, trigger}
            else
              :empty
            end
        end
      end)

    result
  end

  defp pg_wfq_candidates(tx, runner_tags, runner_rec) do
    Postgrex.query!(
      tx,
      """
      SELECT id, inserted_at, lease_epoch, payload
      FROM wally_jobs
      WHERE status = 'queued'
        AND superseded = FALSE
        AND runs_on <@ $1::text[]
      ORDER BY inserted_at ASC, id ASC
      LIMIT 2048
      """,
      [runner_tags]
    ).rows
    |> Enum.flat_map(fn [id, inserted_at, db_epoch, payload_bin] ->
      job = decode_job_payload(payload_bin)
      ws = WallyWest.Workspaces.normalize_workspace_id(Map.get(job, :workspace_id))

      if WallyWest.Workspaces.runner_allowed_for_workspace?(runner_rec, ws) do
        [
          %{
            id: id,
            workspace_id: ws,
            priority: WallyWest.Workspaces.normalize_priority(Map.get(job, :priority)),
            inserted_at: inserted_at,
            db_epoch: db_epoch,
            job: job
          }
        ]
      else
        []
      end
    end)
  end

  defp pg_running_counts_by_workspace(tx) do
    Postgrex.query!(
      tx,
      "SELECT payload FROM wally_jobs WHERE status = 'running' AND superseded = FALSE",
      []
    ).rows
    |> Enum.reduce(%{}, fn [payload_bin], acc ->
      job = decode_job_payload(payload_bin)
      ws = WallyWest.Workspaces.normalize_workspace_id(Map.get(job, :workspace_id))
      Map.update(acc, ws, 1, &(&1 + 1))
    end)
  end

  defp pg_lock_next_fair_candidate(_tx, [], _running_counts), do: :empty

  defp pg_lock_next_fair_candidate(tx, candidates, running_counts) do
    case WallyWest.Workspaces.select_next_fair_job(candidates, running_counts) do
      nil ->
        :empty

      selected ->
        case Postgrex.query!(
               tx,
               """
               SELECT inserted_at, lease_epoch, payload
               FROM wally_jobs
               WHERE id = $1
                 AND status = 'queued'
                 AND superseded = FALSE
               FOR UPDATE SKIP LOCKED
               LIMIT 1
               """,
               [selected.id]
             ).rows do
          [[inserted_at, db_epoch, payload_bin]] ->
            {:ok, inserted_at, db_epoch, decode_job_payload(payload_bin)}

          [] ->
            rest = Enum.reject(candidates, &(&1.id == selected.id))
            pg_lock_next_fair_candidate(tx, rest, running_counts)
        end
    end
  end

  @impl WallyWest.Storage.Adapter
  def verify_lease(lease_id, runner_id, expected_epoch \\ nil)

  def verify_lease(lease_id, runner_id, expected_epoch) when is_binary(lease_id) do
    case query!(
           """
           SELECT runner_id, status, lease_epoch, payload
           FROM wally_jobs
           WHERE lease_id = $1
           LIMIT 1
           """,
           [lease_id]
         ).rows do
      [] ->
        {:error, :lease_not_found}

      [[owner_id, _status, _db_epoch, _bin]] when owner_id != runner_id ->
        {:error, :runner_unauthorized}

      [[_owner_id, _status, db_epoch, _bin]]
      when is_integer(expected_epoch) and db_epoch != expected_epoch ->
        {:error, :stale_lease}

      [[_owner_id, status, _db_epoch, _bin]] when status != "running" ->
        {:error, :stale_lease}

      [[_owner_id, "running", _db_epoch, bin]] ->
        {:ok, decode_job_payload(bin)}
    end
  end

  def verify_lease(_, _, _), do: {:error, :lease_not_found}

  @impl WallyWest.Storage.Adapter
  def renew_runner_leases(_runner_id, [], _lease_ttl_ms), do: []

  def renew_runner_leases(runner_id, active_lease_ids, lease_ttl_ms)
      when is_binary(runner_id) and is_list(active_lease_ids) and is_integer(lease_ttl_ms) do
    expires_at = System.system_time(:millisecond) + max(lease_ttl_ms, 10)

    {:ok, cancelled} =
      transaction(fn tx ->
        Enum.reduce(active_lease_ids, [], fn lid, acc ->
          if is_binary(lid) do
            case Postgrex.query!(
                   tx,
                   """
                   SELECT id, inserted_at, runner_id, status, payload
                   FROM wally_jobs
                   WHERE lease_id = $1
                   FOR UPDATE
                   """,
                   [lid]
                 ).rows do
              [[id, inserted_at, ^runner_id, "running", bin]] ->
                job =
                  bin
                  |> decode_term()
                  |> Map.put(:lease_expires_at, expires_at)
                  |> Map.put(:log, nil)

                Postgrex.query!(
                  tx,
                  """
                  UPDATE wally_jobs
                  SET lease_expires_at = $3,
                      payload = $4,
                      updated_at = NOW()
                  WHERE id = $1 AND inserted_at = $2
                  """,
                  [id, inserted_at, expires_at, encode_term(job)]
                )

                acc

              _ ->
                [lid | acc]
            end
          else
            [lid | acc]
          end
        end)
        |> Enum.reverse()
      end)

    cancelled
  end

  @impl WallyWest.Storage.Adapter
  def touch_lease_expiry(lease_id, runner_id, lease_epoch, lease_ttl_ms)
      when is_binary(lease_id) and is_integer(lease_ttl_ms) do
    expires_at = System.system_time(:millisecond) + max(lease_ttl_ms, 10)

    {:ok, result} =
      transaction(fn tx ->
        case Postgrex.query!(
               tx,
               """
               SELECT id, inserted_at, runner_id, status, lease_epoch, payload
               FROM wally_jobs
               WHERE lease_id = $1
               FOR UPDATE
               """,
               [lease_id]
             ).rows do
          [] ->
            {:error, :lease_not_found}

          [[_id, _ins, owner_id, _status, _epoch, _bin]] when owner_id != runner_id ->
            {:error, :runner_unauthorized}

          [[_id, _ins, _owner, _status, db_epoch, _bin]]
          when is_integer(lease_epoch) and db_epoch != lease_epoch ->
            {:error, :stale_lease}

          [[_id, _ins, _owner, status, _epoch, _bin]] when status != "running" ->
            {:error, :stale_lease}

          [[id, inserted_at, _owner, "running", _epoch, bin]] ->
            stored =
              bin
              |> decode_term()
              |> Map.put(:lease_expires_at, expires_at)
              |> Map.put(:log, nil)

            encoded = encode_term(stored)

            Postgrex.query!(
              tx,
              """
              UPDATE wally_jobs
              SET lease_expires_at = $3,
                  payload = $4,
                  updated_at = NOW()
              WHERE id = $1 AND inserted_at = $2
              """,
              [id, inserted_at, expires_at, encoded]
            )

            {:ok, decode_job_payload(encoded)}
        end
      end)

    result
  end

  def touch_lease_expiry(_, _, _, _), do: {:error, :lease_not_found}

  @impl WallyWest.Storage.Adapter
  def expire_due_leases(now_ms \\ System.system_time(:millisecond)) do
    eff_now_ms = if is_integer(now_ms), do: now_ms, else: System.system_time(:millisecond)
    now_dt = normalize_dt(DateTime.utc_now())

    {:ok, expired} =
      transaction(fn tx ->
        rows =
          Postgrex.query!(
            tx,
            """
            SELECT id, inserted_at, lease_epoch, payload
            FROM wally_jobs
            WHERE status = 'running'
              AND superseded = FALSE
              AND lease_id IS NOT NULL
              AND lease_expires_at IS NOT NULL
              AND lease_expires_at <= $1
            ORDER BY inserted_at ASC, id ASC
            FOR UPDATE SKIP LOCKED
            """,
            [eff_now_ms]
          ).rows

        Enum.map(rows, fn [_id, inserted_at, db_epoch, bin] ->
          job = decode_job_payload(bin)
          next_epoch = max(db_epoch || 1, Map.get(job, :lease_epoch, 1)) + 1

          next_log =
            append_stamped_note(job.log, "lease do runner expirado", job_log_limit(job), now_dt)

          persisted =
            job
            |> Map.merge(%{
              status: "failed",
              error: "RUNNER_LEASE_EXPIRED",
              exit_code: nil,
              inserted_at: inserted_at,
              lease_epoch: next_epoch,
              lease_expires_at: nil,
              log: next_log,
              finished_at: now_dt,
              schema_version: @schema_version
            })
            |> WallyWest.LogStore.offload_terminal_job()

          upsert_job_row!(tx, sanitize_job_for_storage(persisted))
          persisted
        end)
      end)

    Enum.each(expired, fn j -> clear_live_log_safe(j.id) end)
    expired
  end

  @impl WallyWest.Storage.Adapter
  def expire_due_gates(now_dt \\ WallyWest.Clock.utc_now()) do
    eff_now =
      if match?(%DateTime{}, now_dt),
        do: normalize_dt(now_dt),
        else: normalize_dt(WallyWest.Clock.utc_now())

    {:ok, expired} =
      transaction(fn tx ->
        rows =
          Postgrex.query!(
            tx,
            """
            SELECT id, inserted_at, payload
            FROM wally_jobs
            WHERE status = 'waiting_approval'
              AND superseded = FALSE
              AND approval_expires_at IS NOT NULL
              AND approval_expires_at <= $1
            ORDER BY inserted_at ASC, id ASC
            FOR UPDATE SKIP LOCKED
            """,
            [eff_now]
          ).rows

        Enum.map(rows, fn [_id, inserted_at, bin] ->
          job = decode_job_payload(bin)
          next_log = append_stamped_note(job.log, "gate expirado", job_log_limit(job), eff_now)

          persisted =
            job
            |> Map.merge(%{
              status: "failed",
              error: "GATE_EXPIRED",
              inserted_at: inserted_at,
              log: next_log,
              finished_at: eff_now,
              schema_version: @schema_version
            })
            |> WallyWest.LogStore.offload_terminal_job()

          upsert_job_row!(tx, sanitize_job_for_storage(persisted))
          persisted
        end)
      end)

    expired
  end

  # --- 4. Runners ---

  @impl WallyWest.Storage.Adapter
  def put_runner(id, %{} = rec) when is_binary(id) do
    put_runner_conn(id, rec, @pool)
  end

  @doc false
  def put_runner_conn(id, %{} = rec, conn) when is_binary(id) do
    normalized = Map.put(rec, :id, id)
    name = to_string(Map.get(normalized, :name, id))
    state = to_string(Map.get(normalized, :state, "active"))
    ephemeral? = Map.get(normalized, :ephemeral, false) == true
    tags = normalize_tags(Map.get(normalized, :tags, []))
    slots = Map.get(normalized, :slots, 4)
    busy = Map.get(normalized, :reported_busy_slots, 0)
    token_sha256 = Map.get(normalized, :token_sha256)
    token_prefix = opt_str(Map.get(normalized, :token_sha256_prefix))
    last_seen = Map.get(normalized, :last_seen_unix_ms)

    inserted_us =
      case Map.get(normalized, :inserted_unix_us) do
        n when is_integer(n) -> n
        _ -> System.system_time(:microsecond)
      end

    payload = encode_term(Map.put(normalized, :inserted_unix_us, inserted_us))

    query!(
      """
      INSERT INTO wally_runners (
        id, name, state, ephemeral, tags, slots, reported_busy_slots,
        token_sha256, token_sha256_prefix, last_seen_unix_ms, inserted_unix_us, payload, updated_at
      )
      VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, NOW())
      ON CONFLICT (id) DO UPDATE SET
        name = EXCLUDED.name,
        state = EXCLUDED.state,
        ephemeral = EXCLUDED.ephemeral,
        tags = EXCLUDED.tags,
        slots = EXCLUDED.slots,
        reported_busy_slots = EXCLUDED.reported_busy_slots,
        token_sha256 = EXCLUDED.token_sha256,
        token_sha256_prefix = EXCLUDED.token_sha256_prefix,
        last_seen_unix_ms = EXCLUDED.last_seen_unix_ms,
        inserted_unix_us = EXCLUDED.inserted_unix_us,
        payload = EXCLUDED.payload,
        updated_at = NOW()
      """,
      [
        id,
        name,
        state,
        ephemeral?,
        tags,
        slots,
        busy,
        token_sha256,
        token_prefix,
        last_seen,
        inserted_us,
        payload
      ],
      conn: conn
    )

    :ok
  end

  @impl WallyWest.Storage.Adapter
  def get_runner(id) when is_binary(id) do
    case query!("SELECT payload FROM wally_runners WHERE id = $1 LIMIT 1", [id]).rows do
      [[bin]] -> decode_term(bin)
      _ -> nil
    end
  end

  def get_runner(_), do: nil

  @impl WallyWest.Storage.Adapter
  def list_runners do
    query!("SELECT payload FROM wally_runners ORDER BY inserted_unix_us ASC, id ASC", []).rows
    |> Enum.map(fn [bin] -> decode_term(bin) end)
  end

  def delete_runner(id) when is_binary(id) do
    query!("DELETE FROM wally_runners WHERE id = $1", [id])
    :ok
  end

  def delete_runner(_), do: :ok

  @impl WallyWest.Storage.Adapter
  def authenticate_runner_sha256(sha256_bin)
      when is_binary(sha256_bin) and byte_size(sha256_bin) == 32 do
    case query!(
           "SELECT token_sha256, payload FROM wally_runners WHERE token_sha256 = $1 LIMIT 1",
           [sha256_bin]
         ).rows do
      [[db_hash, bin]]
      when is_binary(db_hash) and byte_size(db_hash) == 32 ->
        if Plug.Crypto.secure_compare(db_hash, sha256_bin) do
          {:ok, decode_term(bin)}
        else
          {:error, :runner_unauthorized}
        end

      _ ->
        _ = Plug.Crypto.secure_compare(@dummy_runner_sha256, sha256_bin)
        {:error, :runner_unauthorized}
    end
  end

  def authenticate_runner_sha256(_), do: {:error, :runner_unauthorized}

  def put_local_runner_override(nil) do
    delete_system_kv("runners:local_override")
  end

  def put_local_runner_override(%{} = override) do
    put_local_runner_override_conn(override, @pool)
  end

  @doc false
  def put_local_runner_override_conn(%{} = override, conn) do
    put_system_kv_conn("runners:local_override", encode_term(override), conn)
  end

  def get_local_runner_override do
    case get_system_kv("runners:local_override") do
      bin when is_binary(bin) -> decode_term(bin)
      nil -> nil
    end
  end

  # --- 5. Vault (Integrations AES-256-GCM Envelopes) ---

  @impl WallyWest.Storage.Adapter
  def put_vault_entry(term_key, term_val) do
    put_vault_entry_conn(term_key, term_val, @pool)
  end

  @doc false
  def put_vault_entry_conn(term_key, term_val, conn) do
    key_bin = encode_key_term(term_key)
    label = inspect(term_key)
    val_bin = encode_term(term_val)

    query!(
      """
      INSERT INTO wally_vault_entries (entry_key, key_label, payload, updated_at)
      VALUES ($1, $2, $3, NOW())
      ON CONFLICT (entry_key) DO UPDATE SET
        key_label = EXCLUDED.key_label,
        payload = EXCLUDED.payload,
        updated_at = NOW()
      """,
      [key_bin, label, val_bin],
      conn: conn
    )

    :ok
  end

  def put_vault_entries([]), do: :ok

  def put_vault_entries(rows) when is_list(rows) do
    {:ok, :ok} =
      transaction(fn tx ->
        Enum.each(rows, fn {k, v} -> put_vault_entry_conn(k, v, tx) end)
        :ok
      end)

    :ok
  end

  @impl WallyWest.Storage.Adapter
  def get_vault_entry(term_key) do
    key_bin = encode_key_term(term_key)

    case query!(
           "SELECT payload FROM wally_vault_entries WHERE entry_key = $1 LIMIT 1",
           [key_bin]
         ).rows do
      [[bin]] -> decode_term(bin)
      _ -> nil
    end
  end

  def delete_vault_entry(term_key) do
    key_bin = encode_key_term(term_key)
    query!("DELETE FROM wally_vault_entries WHERE entry_key = $1", [key_bin])
    :ok
  end

  @impl WallyWest.Storage.Adapter
  def list_vault_entries do
    query!("SELECT entry_key, payload FROM wally_vault_entries ORDER BY key_label ASC", []).rows
    |> Enum.map(fn [kbin, vbin] ->
      {decode_term(kbin), decode_term(vbin)}
    end)
  end

  def clear_vault_entries do
    query!("DELETE FROM wally_vault_entries", [])
    :ok
  end

  # --- 6. System KV (PluginSts, PluginHost, ScmPoller) ---

  @impl WallyWest.Storage.Adapter
  def put_system_kv(key_str, binary_val) when is_binary(key_str) and is_binary(binary_val) do
    put_system_kv_conn(key_str, binary_val, @pool)
  end

  @doc false
  def put_system_kv_conn(key_str, binary_val, conn)
      when is_binary(key_str) and is_binary(binary_val) do
    query!(
      """
      INSERT INTO wally_system_kv (kv_key, kv_value, int_value, updated_at)
      VALUES ($1, $2, NULL, NOW())
      ON CONFLICT (kv_key) DO UPDATE SET
        kv_value = EXCLUDED.kv_value,
        int_value = NULL,
        updated_at = NOW()
      """,
      [key_str, binary_val],
      conn: conn
    )

    :ok
  end

  @impl WallyWest.Storage.Adapter
  def get_system_kv(key_str) when is_binary(key_str) do
    case query!(
           "SELECT kv_value FROM wally_system_kv WHERE kv_key = $1 LIMIT 1",
           [key_str]
         ).rows do
      [[bin]] when is_binary(bin) -> bin
      _ -> nil
    end
  end

  @impl WallyWest.Storage.Adapter
  def delete_system_kv(key_str) when is_binary(key_str) do
    query!("DELETE FROM wally_system_kv WHERE kv_key = $1", [key_str])
    :ok
  end

  @impl WallyWest.Storage.Adapter
  def list_system_kv_prefix(prefix) when is_binary(prefix) do
    query!(
      """
      SELECT kv_key, kv_value
      FROM wally_system_kv
      WHERE starts_with(kv_key, $1) AND kv_value IS NOT NULL
      ORDER BY kv_key ASC
      """,
      [prefix]
    ).rows
    |> Enum.map(fn [k, v] -> {k, v} end)
  end

  # --- 7. Audit ---

  @impl WallyWest.Storage.Adapter
  def insert_audit_event(%{} = event) do
    insert_audit_event_conn(event, nil, @pool)
  end

  @doc false
  def insert_audit_event_conn(%{} = event, explicit_hash, conn) do
    normalized = normalize_audit_event_map(event)
    at_dt = parse_audit_at_dt(normalized["at"])

    event_hash =
      cond do
        is_binary(explicit_hash) and explicit_hash != "" ->
          explicit_hash

        is_binary(Map.get(event, "event_hash")) and Map.get(event, "event_hash") != "" ->
          Map.get(event, "event_hash")

        true ->
          "live_" <> WallyWest.Ids.new()
      end

    {actor_text, actor_id, actor_email} = extract_audit_actor_columns(normalized["actor"])

    query!(
      """
      INSERT INTO wally_audit_events (
        event_hash, at, at_iso, actor_id, actor_email, actor_text,
        action, resource, resource_id, before_hash, after_hash, payload
      )
      VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12)
      ON CONFLICT (event_hash, at) DO NOTHING
      """,
      [
        event_hash,
        at_dt,
        normalized["at"],
        actor_id,
        actor_email,
        actor_text,
        normalized["action"],
        normalized["resource"],
        normalized["resource_id"],
        normalized["before_hash"],
        normalized["after_hash"],
        normalized
      ],
      conn: conn
    )

    :ok
  end

  @impl WallyWest.Storage.Adapter
  def list_audit_events(params_map \\ %{}, opts \\ [])
      when is_map(params_map) and is_list(opts) do
    resource = opt_param(params_map, "resource", :resource)
    resource_id = opt_param(params_map, "resource_id", :resource_id)
    actor = opt_param(params_map, "actor", :actor)
    limit = parse_audit_limit(Map.get(params_map, "limit", Map.get(params_map, :limit)))

    auth_filter =
      case Keyword.get(opts, :filter) do
        fun when is_function(fun, 1) -> fun
        _ -> nil
      end

    sql_limit = if is_function(auth_filter, 1), do: min(limit * 10, 2_000), else: limit
    {where_sql, params, next_idx} = build_audit_where(resource, resource_id, actor)

    sql = """
    SELECT payload
    FROM wally_audit_events
    #{where_sql}
    ORDER BY at DESC, seq DESC
    LIMIT $#{next_idx}
    """

    rows =
      query!(sql, params ++ [sql_limit]).rows
      |> Enum.map(fn [payload_map] -> payload_map end)

    if is_function(auth_filter, 1) do
      rows
      |> Enum.filter(auth_filter)
      |> Enum.take(limit)
    else
      rows
    end
  end

  def clear_audit_events do
    query!("DELETE FROM wally_audit_events", [])
    :ok
  end

  # --- 8. Artifacts Meta ---

  @impl WallyWest.Storage.Adapter
  def put_artifact_meta(
        trigger_id,
        step_key,
        name,
        size_bytes,
        sha256,
        backend \\ "s3"
      )
      when is_binary(trigger_id) and is_binary(step_key) and is_binary(name) and
             is_integer(size_bytes) and size_bytes >= 0 and is_binary(sha256) and
             is_binary(backend) do
    put_artifact_meta_conn(trigger_id, step_key, name, size_bytes, sha256, backend, @pool)
  end

  @doc false
  def put_artifact_meta_conn(
        trigger_id,
        step_key,
        name,
        size_bytes,
        sha256,
        backend,
        conn
      ) do
    query!(
      """
      INSERT INTO wally_artifacts_meta (
        trigger_id, step_key, name, size_bytes, sha256, storage_backend, inserted_at, updated_at
      )
      VALUES ($1, $2, $3, $4, $5, $6, NOW(), NOW())
      ON CONFLICT (trigger_id, step_key, name) DO UPDATE SET
        size_bytes = EXCLUDED.size_bytes,
        sha256 = EXCLUDED.sha256,
        storage_backend = EXCLUDED.storage_backend,
        updated_at = NOW()
      """,
      [trigger_id, step_key, name, size_bytes, String.downcase(String.trim(sha256)), backend],
      conn: conn
    )

    :ok
  end

  @impl WallyWest.Storage.Adapter
  def list_artifacts_meta(trigger_id, step_key)
      when is_binary(trigger_id) and is_binary(step_key) do
    query!(
      """
      SELECT name, size_bytes, sha256
      FROM wally_artifacts_meta
      WHERE trigger_id = $1 AND step_key = $2
      ORDER BY name ASC
      """,
      [trigger_id, step_key]
    ).rows
    |> Enum.map(fn [name, size, sha] ->
      %{name: name, size_bytes: size, sha256: sha}
    end)
  end

  def list_artifacts_meta(_, _), do: []

  def count_artifacts_meta(trigger_id, step_key)
      when is_binary(trigger_id) and is_binary(step_key) do
    case query!(
           "SELECT COUNT(*)::bigint FROM wally_artifacts_meta WHERE trigger_id = $1 AND step_key = $2",
           [trigger_id, step_key]
         ).rows do
      [[n]] when is_integer(n) and n >= 0 -> n
      _ -> 0
    end
  end

  def count_artifacts_meta(_, _), do: 0

  def list_upstream_artifacts_meta(trigger_id, exclude_step_key \\ nil)

  def list_upstream_artifacts_meta(trigger_id, exclude_step_key)
      when is_binary(trigger_id) and is_binary(exclude_step_key) do
    query!(
      """
      SELECT step_key, name, size_bytes, sha256
      FROM wally_artifacts_meta
      WHERE trigger_id = $1 AND step_key <> $2
      ORDER BY step_key ASC, name ASC
      """,
      [trigger_id, exclude_step_key]
    ).rows
    |> Enum.map(fn [sk, name, size, sha] ->
      %{"step_key" => sk, "name" => name, "size_bytes" => size, "sha256" => sha}
    end)
  end

  def list_upstream_artifacts_meta(trigger_id, nil) when is_binary(trigger_id) do
    query!(
      """
      SELECT step_key, name, size_bytes, sha256
      FROM wally_artifacts_meta
      WHERE trigger_id = $1
      ORDER BY step_key ASC, name ASC
      """,
      [trigger_id]
    ).rows
    |> Enum.map(fn [sk, name, size, sha] ->
      %{"step_key" => sk, "name" => name, "size_bytes" => size, "sha256" => sha}
    end)
  end

  def list_upstream_artifacts_meta(_, _), do: []

  @impl WallyWest.Storage.Adapter
  def get_artifact_meta(trigger_id, step_key, name)
      when is_binary(trigger_id) and is_binary(step_key) and is_binary(name) do
    case query!(
           """
           SELECT size_bytes, sha256, storage_backend
           FROM wally_artifacts_meta
           WHERE trigger_id = $1 AND step_key = $2 AND name = $3
           LIMIT 1
           """,
           [trigger_id, step_key, name]
         ).rows do
      [[size, sha, backend]] ->
        %{
          trigger_id: trigger_id,
          step_key: step_key,
          name: name,
          size_bytes: size,
          sha256: sha,
          storage_backend: backend
        }

      _ ->
        nil
    end
  end

  def get_artifact_meta(_, _, _), do: nil

  def delete_run_artifacts_meta(trigger_id) when is_binary(trigger_id) do
    query!("DELETE FROM wally_artifacts_meta WHERE trigger_id = $1", [trigger_id])
    :ok
  end

  def delete_run_artifacts_meta(_), do: :ok

  # --- Private Helpers ---

  defp upsert_job_row!(conn, %{} = stored_job) do
    id = to_string(Map.fetch!(stored_job, :id))
    pipeline_id = to_string(Map.fetch!(stored_job, :pipeline_id))
    trigger_id = to_string(Map.fetch!(stored_job, :trigger_id))
    step_key = to_string(Map.fetch!(stored_job, :step_key))
    status = to_string(Map.fetch!(stored_job, :status))
    superseded? = Map.get(stored_job, :superseded, false) == true
    attempt = Map.get(stored_job, :attempt, 1)
    runs_on = normalize_tags(Map.get(stored_job, :runs_on, []))
    runner_id = opt_str(Map.get(stored_job, :runner_id))
    lease_id = opt_str(Map.get(stored_job, :lease_id))
    lease_epoch = Map.get(stored_job, :lease_epoch, 0) || 0
    lease_expires_at = Map.get(stored_job, :lease_expires_at)
    approval_expires_at = normalize_optional_dt(Map.get(stored_job, :approval_expires_at))
    log_offloaded? = Map.get(stored_job, :log_offloaded, false) == true
    raw_log = Map.get(stored_job, :log)
    has_inline_log? = is_binary(raw_log) and byte_size(raw_log) > 0

    log_bytes =
      case Map.get(stored_job, :log_bytes) do
        n when is_integer(n) and n >= 0 -> n
        _ -> if(is_binary(raw_log), do: byte_size(raw_log), else: 0)
      end

    log_lines =
      case Map.get(stored_job, :log_lines) do
        n when is_integer(n) and n >= 0 -> n
        _ -> if(is_binary(raw_log), do: WallyWest.Events.count_lines(raw_log), else: 0)
      end

    log_sha256 = opt_str(Map.get(stored_job, :log_sha256))
    inserted_at = normalize_dt(Map.get(stored_job, :inserted_at))
    started_at = normalize_optional_dt(Map.get(stored_job, :started_at))
    finished_at = normalize_optional_dt(Map.get(stored_job, :finished_at))
    payload = encode_term(Map.put(stored_job, :inserted_at, inserted_at))

    query!(
      """
      INSERT INTO wally_jobs (
        id, pipeline_id, trigger_id, step_key, status, superseded, attempt, runs_on,
        runner_id, lease_id, lease_epoch, lease_expires_at, approval_expires_at,
        log_offloaded, has_inline_log, log_bytes, log_lines, log_sha256,
        payload, inserted_at, started_at, finished_at, updated_at
      )
      VALUES (
        $1, $2, $3, $4, $5, $6, $7, $8,
        $9, $10, $11, $12, $13,
        $14, $15, $16, $17, $18,
        $19, $20, $21, $22, NOW()
      )
      ON CONFLICT (id, inserted_at) DO UPDATE SET
        status = EXCLUDED.status,
        superseded = EXCLUDED.superseded,
        attempt = EXCLUDED.attempt,
        runs_on = EXCLUDED.runs_on,
        runner_id = EXCLUDED.runner_id,
        lease_id = EXCLUDED.lease_id,
        lease_epoch = EXCLUDED.lease_epoch,
        lease_expires_at = EXCLUDED.lease_expires_at,
        approval_expires_at = EXCLUDED.approval_expires_at,
        log_offloaded = EXCLUDED.log_offloaded,
        has_inline_log = EXCLUDED.has_inline_log,
        log_bytes = EXCLUDED.log_bytes,
        log_lines = EXCLUDED.log_lines,
        log_sha256 = EXCLUDED.log_sha256,
        payload = EXCLUDED.payload,
        started_at = EXCLUDED.started_at,
        finished_at = EXCLUDED.finished_at,
        updated_at = NOW()
      """,
      [
        id,
        pipeline_id,
        trigger_id,
        step_key,
        status,
        superseded?,
        attempt,
        runs_on,
        runner_id,
        lease_id,
        lease_epoch,
        lease_expires_at,
        approval_expires_at,
        log_offloaded?,
        has_inline_log?,
        log_bytes,
        log_lines,
        log_sha256,
        payload,
        inserted_at,
        started_at,
        finished_at
      ],
      conn: conn
    )
  end

  defp sanitize_job_for_storage(%{} = job) do
    cond do
      Map.get(job, :status) == "running" ->
        Map.put(job, :log, nil)

      is_binary(Map.get(job, :log)) ->
        limit = job_log_limit(job)
        Map.put(job, :log, WallyWest.Queue.truncate_log(job.log, limit))

      true ->
        job
    end
  end

  defp decode_job_payload(bin) when is_binary(bin) do
    job = decode_term(bin)
    status = Map.get(job, :status)
    raw_log = Map.get(job, :log)

    cond do
      status == "running" and is_nil(raw_log) ->
        live =
          if Code.ensure_loaded?(WallyWest.PubSub) and
               function_exported?(WallyWest.PubSub, :get_live_log, 1) do
            WallyWest.PubSub.get_live_log(Map.get(job, :id))
          else
            nil
          end

        Map.put(job, :log, live || "")

      is_nil(raw_log) and Map.get(job, :log_offloaded) != true ->
        Map.put(job, :log, "")

      true ->
        job
    end
  end

  defp clear_live_log_safe(job_id) when is_binary(job_id) do
    if Code.ensure_loaded?(WallyWest.PubSub) and
         function_exported?(WallyWest.PubSub, :clear_live_log, 1) do
      WallyWest.PubSub.clear_live_log(job_id)
    end

    :ok
  end

  defp clear_live_log_safe(_), do: :ok

  defp job_log_limit(job) when is_map(job) do
    global = WallyWest.Queue.max_log_bytes()

    case Map.get(job, :max_log_bytes) do
      n when is_integer(n) and n > 0 -> min(n, global)
      _ -> global
    end
  end

  defp append_stamped_note(existing_log, note, limit, %DateTime{} = dt) do
    clock = Calendar.strftime(dt, "%H:%M:%S")
    stamped = "#{clock} #{note}"

    case to_string(existing_log || "") do
      "" ->
        WallyWest.Queue.truncate_log(stamped, limit)

      prev ->
        WallyWest.Queue.truncate_log(String.trim_trailing(prev, "\n") <> "\n" <> stamped, limit)
    end
  end

  defp step_exists_in_records?(trigger, pipeline, step_key) do
    steps =
      cond do
        is_map(trigger) and is_list(Map.get(trigger, :steps)) and trigger.steps != [] ->
          trigger.steps

        is_map(pipeline) and is_list(Map.get(pipeline, :steps)) ->
          pipeline.steps

        true ->
          []
      end

    Enum.any?(steps, fn step ->
      (Map.get(step, :key) || Map.get(step, "key")) == step_key
    end)
  end

  defp meta_kv_key(:total_runs_dispatched), do: "counter:total_runs_dispatched"
  defp meta_kv_key("total_runs_dispatched"), do: "counter:total_runs_dispatched"
  defp meta_kv_key({:meta, :total_runs_dispatched}), do: "counter:total_runs_dispatched"

  defp meta_kv_key({:gitops_upstream, pipeline_id}) when is_binary(pipeline_id),
    do: "meta:gitops_upstream:" <> pipeline_id

  defp meta_kv_key({:meta, {:gitops_upstream, pipeline_id}}) when is_binary(pipeline_id),
    do: "meta:gitops_upstream:" <> pipeline_id

  defp meta_kv_key(atom) when is_atom(atom), do: "meta:atom:" <> Atom.to_string(atom)
  defp meta_kv_key(bin) when is_binary(bin), do: "meta:str:" <> bin

  defp meta_kv_key(other),
    do: "meta:etf:" <> Base.encode16(encode_key_term(other), case: :lower)

  defp counter_kv_key(:total_runs_dispatched), do: "counter:total_runs_dispatched"
  defp counter_kv_key("total_runs_dispatched"), do: "counter:total_runs_dispatched"
  defp counter_kv_key(atom) when is_atom(atom), do: "counter:" <> Atom.to_string(atom)
  defp counter_kv_key(bin) when is_binary(bin), do: "counter:" <> bin

  defp normalize_audit_event_map(event) when is_map(event) do
    at_iso =
      case Map.get(event, "at") || Map.get(event, :at) do
        %DateTime{} = dt -> dt |> DateTime.truncate(:second) |> DateTime.to_iso8601()
        str when is_binary(str) and str != "" -> str
        _ -> WallyWest.Clock.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
      end

    actor = normalize_audit_actor(Map.get(event, "actor", Map.get(event, :actor)))
    action = to_string(Map.get(event, "action") || Map.get(event, :action) || "")
    resource = to_string(Map.get(event, "resource") || Map.get(event, :resource) || "")

    resource_id =
      case Map.get(event, "resource_id", Map.get(event, :resource_id)) do
        nil -> ""
        val -> to_string(val)
      end

    before_hash = opt_str(Map.get(event, "before_hash", Map.get(event, :before_hash)))
    after_hash = opt_str(Map.get(event, "after_hash", Map.get(event, :after_hash)))

    %{
      "at" => at_iso,
      "actor" => actor,
      "action" => action,
      "resource" => resource,
      "resource_id" => resource_id,
      "before_hash" => before_hash,
      "after_hash" => after_hash
    }
  end

  defp normalize_audit_actor(actor) when is_binary(actor) and actor != "", do: actor
  defp normalize_audit_actor(:system), do: "system"
  defp normalize_audit_actor(nil), do: "system"

  defp normalize_audit_actor(actor) when is_map(actor) do
    id = opt_str(actor["id"] || actor[:id] || actor["principal_id"] || actor[:principal_id])
    email = opt_str(actor["email"] || actor[:email])

    cond do
      is_nil(id) and is_nil(email) ->
        "system"

      true ->
        %{}
        |> maybe_put_map("id", id)
        |> maybe_put_map("email", email)
    end
  end

  defp normalize_audit_actor(_), do: "system"

  defp extract_audit_actor_columns(actor) when is_binary(actor), do: {actor, nil, nil}

  defp extract_audit_actor_columns(actor) when is_map(actor) do
    {nil, opt_str(actor["id"]), opt_str(actor["email"])}
  end

  defp extract_audit_actor_columns(_), do: {"system", nil, nil}

  defp parse_audit_at_dt(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _offset} -> normalize_dt(dt)
      _ -> normalize_dt(DateTime.utc_now())
    end
  end

  defp build_audit_where(resource, resource_id, actor) do
    clauses = []
    params = []
    idx = 1

    {clauses, params, idx} =
      if is_binary(resource) do
        {["resource = $#{idx}" | clauses], params ++ [resource], idx + 1}
      else
        {clauses, params, idx}
      end

    {clauses, params, idx} =
      if is_binary(resource_id) do
        {["resource_id = $#{idx}" | clauses], params ++ [resource_id], idx + 1}
      else
        {clauses, params, idx}
      end

    {clauses, params, idx} =
      if is_binary(actor) do
        clause = "(actor_text = $#{idx} OR actor_id = $#{idx} OR actor_email = $#{idx})"
        {[clause | clauses], params ++ [actor], idx + 1}
      else
        {clauses, params, idx}
      end

    where_sql =
      case Enum.reverse(clauses) do
        [] -> ""
        list -> "WHERE " <> Enum.join(list, " AND ")
      end

    {where_sql, params, idx}
  end

  defp parse_audit_limit(nil), do: 50
  defp parse_audit_limit(""), do: 50
  defp parse_audit_limit(n) when is_integer(n) and n >= 1, do: min(n, 200)
  defp parse_audit_limit(n) when is_integer(n), do: 50

  defp parse_audit_limit(raw) when is_binary(raw) do
    case Integer.parse(String.trim(raw)) do
      {n, ""} when n >= 1 -> min(n, 200)
      _ -> 50
    end
  end

  defp parse_audit_limit(_), do: 50

  defp opt_param(map, s_key, a_key) do
    opt_str(Map.get(map, s_key, Map.get(map, a_key)))
  end

  defp maybe_put_map(map, _k, nil), do: map
  defp maybe_put_map(map, k, v), do: Map.put(map, k, v)

  defp normalize_tags(list) when is_list(list) do
    list
    |> Enum.map(&to_string/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp normalize_tags(_), do: []

  defp normalize_dt(%DateTime{} = dt) do
    dt
    |> DateTime.to_unix(:microsecond)
    |> DateTime.from_unix!(:microsecond)
  end

  defp normalize_dt(%NaiveDateTime{} = ndt) do
    ndt
    |> DateTime.from_naive!("Etc/UTC")
    |> normalize_dt()
  end

  defp normalize_dt(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _} -> normalize_dt(dt)
      _ -> normalize_dt(DateTime.utc_now())
    end
  end

  defp normalize_dt(unix_ms) when is_integer(unix_ms) do
    unix_ms
    |> DateTime.from_unix!(:millisecond)
    |> normalize_dt()
  end

  defp normalize_dt(_), do: normalize_dt(DateTime.utc_now())

  defp normalize_optional_dt(nil), do: nil
  defp normalize_optional_dt(val), do: normalize_dt(val)

  defp opt_str(nil), do: nil

  defp opt_str(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp opt_str(val) when is_atom(val), do: Atom.to_string(val)
  defp opt_str(val), do: to_string(val)

  defp shift_month(year, month, delta) do
    total = year * 12 + (month - 1) + delta
    {div(total, 12), rem(total, 12) + 1}
  end

  defp format_year_month(year, month) do
    "#{year}_#{String.pad_leading(Integer.to_string(month), 2, "0")}"
  end

  defp format_month_start_iso(year, month) do
    "#{year}-#{String.pad_leading(Integer.to_string(month), 2, "0")}-01 00:00:00+00"
  end

  defp ensure_core_atoms_loaded(force? \\ false) do
    if force? or :persistent_term.get(@atoms_loaded_pt_key, false) != true do
      mods =
        (Application.spec(:wally_west, :modules) || []) ++
          [
            WallyWest,
            WallyWest.Contract,
            WallyWest.Queue,
            WallyWest.Store,
            WallyWest.Runners,
            WallyWest.Integrations,
            WallyWest.Audit,
            WallyWest.Gate,
            WallyWest.Cron,
            WallyWest.Scm,
            WallyWest.Artifacts,
            WallyWest.LogStore,
            WallyWest.TieredStorage,
            WallyWest.PluginHost,
            WallyWest.PluginSts,
            WallyWest.SystemUi,
            WallyWest.Mcp
          ]

      Enum.each(mods, fn mod -> _ = Code.ensure_loaded(mod) end)
      :persistent_term.put(@atoms_loaded_pt_key, true)
    end

    :ok
  end

  defp derive_system_key32 do
    case opt_str(System.get_env("WALLY_MASTER_KEY")) do
      master when is_binary(master) ->
        ikm = parse_master_ikm(master)
        hkdf_sha256(ikm, @hkdf_salt, @hkdf_info, 32)

      nil ->
        env_atom = Application.get_env(:wally_west, :env, :dev)
        ikm = :crypto.hash(:sha256, @dev_ikm_seed <> ":" <> Atom.to_string(env_atom))
        hkdf_sha256(ikm, @hkdf_salt, @hkdf_info, 32)
    end
  end

  defp derive_previous_system_key32 do
    case opt_str(System.get_env("WALLY_MASTER_KEY_PREVIOUS")) do
      prev when is_binary(prev) ->
        ikm = parse_master_ikm(prev)
        hkdf_sha256(ikm, @hkdf_salt, @hkdf_info, 32)

      nil ->
        nil
    end
  end

  defp parse_master_ikm(raw) do
    cond do
      byte_size(raw) == 64 and match?({:ok, _}, Base.decode16(raw, case: :mixed)) ->
        {:ok, bin} = Base.decode16(raw, case: :mixed)
        bin

      match?({:ok, bin} when byte_size(bin) == 32, Base.decode64(raw, padding: false)) ->
        {:ok, bin} = Base.decode64(raw, padding: false)
        bin

      match?({:ok, bin} when byte_size(bin) == 32, Base.url_decode64(raw, padding: false)) ->
        {:ok, bin} = Base.url_decode64(raw, padding: false)
        bin

      true ->
        :crypto.hash(:sha256, raw)
    end
  end

  defp hkdf_sha256(ikm, salt, info, len)
       when is_binary(ikm) and is_binary(salt) and is_binary(info) and len == 32 do
    prk = :crypto.mac(:hmac, :sha256, salt, ikm)
    :crypto.mac(:hmac, :sha256, prk, <<info::binary, 1::8>>)
  end
end
