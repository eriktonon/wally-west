defmodule WallyWest.PluginStorage do
  @moduledoc """
  Armazenamento Key-Value (KV) isolado por namespace `{plugin_id, key}` para o SDK de Plugins v1.0
  (`Issue #11` — permissão `"plugin:storage"`).

  ## Garantias AppSec & Isolamento Multi-Pod
  - **Isolamento Estrito de Namespace**: `plugin_id` (`~r/\\A[a-z][a-z0-9-]{1,39}\\z/`) e `key`
    (`~r/\\A[A-Za-z0-9][A-Za-z0-9._:-]{0,127}\\z/`) validados na borda; um plugin jamais endereça
    chaves de outro `plugin_id`.
  - **Cotas Rígidas Anti-DoS**: valor individual `<= 1 MiB` (`1_048_576` bytes -> `:storage_value_too_large`)
    e soma total por `plugin_id` `<= 32 MiB` (`33_554_432` bytes -> `:plugin_storage_quota_exceeded`).
  - **Controle Otimista de Concorrência (CAS)**: `etag` forte `"\\"sha256:<hex64>\\""` com suporte a
    `opts[:if_match]` e `opts[:if_none_match] == "*"` (`:etag_mismatch` -> HTTP `412`).
  - **Persistência Dual (`:dets` / Disco Atômico `0600` + `:postgres`)**:
    - No modo `:dets`: arquivos atômicos `0600` nomeados por SHA-256 da chave sob
      `<PluginHost.data_dir()>/plugin-kv/<plugin_id>/` (`0700`), verificados contra symlinks via
      `File.lstat/1` e serializados por mutex ETS por `plugin_id` (zero path traversal e zero TOCTOU).
    - No modo `:postgres`: tabela `wally_plugin_kv` com transação atômica PgBouncer-safe
      (`pg_advisory_xact_lock` + `FOR UPDATE` + `COALESCE(SUM(byte_size), 0)`).
  """

  use GenServer

  @lock_table :wally_plugin_storage_locks
  @pg_ready_pt_key {__MODULE__, :pg_table_ready_pid}
  @pg_advisory_ns 21_311

  @max_value_bytes 1_048_576
  @max_plugin_quota_bytes 33_554_432
  @default_list_limit 500
  @max_list_limit 1_000
  @lock_timeout_ms 5_000

  @plugin_id_regex ~r/\A[a-z][a-z0-9-]{1,39}\z/
  @key_regex ~r/\A[A-Za-z0-9][A-Za-z0-9._:-]{0,127}\z/
  @content_type_regex ~r/\A[A-Za-z0-9!#$&^_.+-]+\/[A-Za-z0-9!#$&^_.+-]+(;\s*charset=[A-Za-z0-9_-]+)?\z/

  def max_value_bytes, do: @max_value_bytes
  def max_plugin_quota_bytes, do: @max_plugin_quota_bytes

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    ensure_lock_table()

    if WallyWest.Storage.postgres?() and WallyWest.Storage.Postgres.healthy?() do
      _ = safe_ensure_pg_table()
    end

    {:ok, %{}}
  end

  @doc """
  Valida se `plugin_id` está habilitado em `PluginHost` e possui `"plugin:storage"` em `granted`
  (além de validar as permissões efetivas da sessão/token quando `granted_perms` é informado).
  """
  def authorize_plugin_storage(plugin_id, granted_perms \\ nil) do
    with :ok <- validate_plugin_id(plugin_id) do
      cond do
        WallyWest.PluginHost.disabled_by_env?() ->
          {:error, :plugin_not_found}

        is_list(granted_perms) and "plugin:storage" not in granted_perms ->
          {:error, :permission_denied}

        true ->
          case WallyWest.PluginHost.get_record(plugin_id) do
            {:ok, %{"state" => "enabled", "granted" => rec_granted}}
            when is_list(rec_granted) ->
              if "plugin:storage" in rec_granted do
                :ok
              else
                {:error, :permission_denied}
              end

            {:ok, _rec} ->
              {:error, :plugin_not_enabled}

            :error ->
              {:error, :plugin_not_found}
          end
      end
    end
  end

  @doc """
  Cria idempotentemente a tabela `wally_plugin_kv` e índice secundário no PostgreSQL.
  """
  def ensure_pg_table!(conn_or_pool \\ WallyWest.Storage.Postgres.pool_name()) do
    pool_pid =
      if is_atom(conn_or_pool), do: Process.whereis(conn_or_pool), else: nil

    cached_pid = :persistent_term.get(@pg_ready_pt_key, nil)

    if is_pid(pool_pid) and cached_pid == pool_pid do
      :ok
    else
      WallyWest.Storage.Postgres.query!(
        """
        CREATE TABLE IF NOT EXISTS wally_plugin_kv (
          plugin_id TEXT NOT NULL,
          kv_key TEXT NOT NULL,
          value_text TEXT NOT NULL,
          content_type TEXT NOT NULL DEFAULT 'application/json',
          byte_size INTEGER NOT NULL,
          etag TEXT NOT NULL,
          updated_at_ms BIGINT NOT NULL,
          PRIMARY KEY (plugin_id, kv_key)
        )
        """,
        [],
        conn: conn_or_pool
      )

      WallyWest.Storage.Postgres.query!(
        """
        CREATE INDEX IF NOT EXISTS idx_wally_plugin_kv_plugin_updated
        ON wally_plugin_kv (plugin_id, updated_at_ms DESC)
        """,
        [],
        conn: conn_or_pool
      )

      if is_pid(pool_pid) do
        :persistent_term.put(@pg_ready_pt_key, pool_pid)
      end

      :ok
    end
  end

  @doc """
  Lista metadados das chaves armazenadas para `plugin_id` (sem retornar os corpos `value_text`).
  Suporta `opts[:prefix]` e `opts[:limit]` (`1..1000`, padrão `500`).
  """
  def list_keys(plugin_id, opts \\ []) when is_list(opts) do
    with :ok <- validate_plugin_id(plugin_id),
         :ok <- maybe_check_permission(plugin_id, opts) do
      prefix = normalize_prefix(Keyword.get(opts, :prefix))
      limit = clamp_limit(Keyword.get(opts, :limit))

      if WallyWest.Storage.postgres?() do
        pg_list_keys(plugin_id, prefix, limit)
      else
        with_plugin_lock(plugin_id, fn ->
          disk_list_keys(plugin_id, prefix, limit)
        end)
      end
    end
  end

  @doc """
  Lê o valor e os metadados de `{plugin_id, key}`.
  Retorna `{:ok, entry_map}`, `{:not_modified, etag}` (quando `opts[:if_none_match]` coincide)
  ou `{:error, :not_found | :invalid_plugin_id | :invalid_storage_key}`.
  """
  def get_value(plugin_id, key, opts \\ []) when is_list(opts) do
    with :ok <- validate_plugin_id(plugin_id),
         :ok <- validate_key(key),
         :ok <- maybe_check_permission(plugin_id, opts) do
      res =
        if WallyWest.Storage.postgres?() do
          pg_get_value(plugin_id, key)
        else
          with_plugin_lock(plugin_id, fn ->
            disk_get_value(plugin_id, key)
          end)
        end

      case res do
        {:ok, entry} ->
          if_none_match = Keyword.get(opts, :if_none_match)

          if is_binary(if_none_match) and String.trim(if_none_match) != "" and
               String.trim(if_none_match) != "*" and
               etag_matches?(entry["etag"], if_none_match) do
            {:not_modified, entry["etag"]}
          else
            {:ok, entry}
          end

        other ->
          other
      end
    end
  end

  @doc """
  Grava ou atualiza `{plugin_id, key}` respeitando limite de `1 MiB` por chave, quota de `32 MiB`
  por plugin e precondições CAS (`opts[:if_match]` e `opts[:if_none_match]`).
  """
  def put_value(plugin_id, key, value, opts \\ []) when is_list(opts) do
    with :ok <- validate_plugin_id(plugin_id),
         :ok <- validate_key(key),
         :ok <- maybe_check_permission(plugin_id, opts),
         {:ok, value_text, content_type} <- coerce_value(value, Keyword.get(opts, :content_type)) do
      byte_sz = byte_size(value_text)

      if byte_sz > @max_value_bytes do
        {:error, :storage_value_too_large}
      else
        etag = compute_etag(value_text)
        now_ms = System.system_time(:millisecond)

        if WallyWest.Storage.postgres?() do
          pg_put_value(plugin_id, key, value_text, content_type, byte_sz, etag, now_ms, opts)
        else
          with_plugin_lock(plugin_id, fn ->
            disk_put_value(plugin_id, key, value_text, content_type, byte_sz, etag, now_ms, opts)
          end)
        end
      end
    end
  end

  @doc """
  Remove `{plugin_id, key}` (validando `opts[:if_match]` caso informado).
  """
  def delete_value(plugin_id, key, opts \\ []) when is_list(opts) do
    with :ok <- validate_plugin_id(plugin_id),
         :ok <- validate_key(key),
         :ok <- maybe_check_permission(plugin_id, opts) do
      if WallyWest.Storage.postgres?() do
        pg_delete_value(plugin_id, key, opts)
      else
        with_plugin_lock(plugin_id, fn ->
          disk_delete_value(plugin_id, key, opts)
        end)
      end
    end
  end

  @doc """
  Retorna o consumo atual de armazenamento (`keys_count`, `used_bytes`, `quota_bytes`) de `plugin_id`.
  """
  def usage(plugin_id) do
    with :ok <- validate_plugin_id(plugin_id) do
      if WallyWest.Storage.postgres?() do
        pg_usage(plugin_id)
      else
        with_plugin_lock(plugin_id, fn ->
          disk_usage(plugin_id)
        end)
      end
    end
  end

  @doc """
  Remove todas as chaves persistidas de `plugin_id` (acionado automaticamente em `PluginHost.uninstall`).
  """
  def purge_plugin(plugin_id) do
    with :ok <- validate_plugin_id(plugin_id) do
      _ =
        with_plugin_lock(plugin_id, fn ->
          case safe_plugin_dir(plugin_id, false) do
            {:ok, dir} -> _ = File.rm_rf(dir)
            _ -> :ok
          end

          :ok
        end)

      if WallyWest.Storage.postgres?() and Process.whereis(WallyWest.Storage.Postgres.pool_name()) do
        ensure_pg_table!()

        _ =
          WallyWest.Storage.Postgres.query!(
            "DELETE FROM wally_plugin_kv WHERE plugin_id = $1",
            [plugin_id]
          )
      end

      :ok
    end
  end

  @doc """
  Limpa completamente o armazenamento KV de todos os plugins (exclusivo para suíte ExUnit).
  """
  def reset_for_test! do
    ensure_lock_table()
    :ets.delete_all_objects(@lock_table)
    _ = File.rm_rf(kv_root_dir())

    if Process.whereis(WallyWest.Storage.Postgres.pool_name()) do
      try do
        ensure_pg_table!()
        _ = WallyWest.Storage.Postgres.query!("TRUNCATE TABLE wally_plugin_kv", [])
      rescue
        _ -> :ok
      end
    end

    :ok
  end

  @doc """
  Calcula o `etag` forte canônico `"\\"sha256:<hex64>\\""` sobre os bytes UTF-8 do valor.
  """
  def compute_etag(raw_bytes) when is_binary(raw_bytes) do
    hex = :crypto.hash(:sha256, raw_bytes) |> Base.encode16(case: :lower)
    "\"sha256:" <> hex <> "\""
  end

  @doc """
  Compara em tempo constante um `etag` persistido com um cabeçalho `If-Match`/`If-None-Match`
  aceitando formato citado (`"sha256:<hex>"`), prefixado (`sha256:<hex>`) ou hex puro de 64 chars.
  """
  def etag_matches?(stored_etag, candidate)
      when is_binary(stored_etag) and is_binary(candidate) do
    case {normalize_etag_hex(stored_etag), normalize_etag_hex(candidate)} do
      {{:ok, h1}, {:ok, h2}} -> Plug.Crypto.secure_compare(h1, h2)
      _ -> false
    end
  end

  def etag_matches?(_, _), do: false

  def valid_plugin_id?(id) when is_binary(id), do: Regex.match?(@plugin_id_regex, id)
  def valid_plugin_id?(_), do: false

  def valid_key?(key) when is_binary(key), do: Regex.match?(@key_regex, key)
  def valid_key?(_), do: false

  # --- Validation & Coercion Helpers ---

  defp validate_plugin_id(id) when is_binary(id) do
    if Regex.match?(@plugin_id_regex, id), do: :ok, else: {:error, :invalid_plugin_id}
  end

  defp validate_plugin_id(_), do: {:error, :invalid_plugin_id}

  defp validate_key(key) when is_binary(key) do
    if Regex.match?(@key_regex, key), do: :ok, else: {:error, :invalid_storage_key}
  end

  defp validate_key(_), do: {:error, :invalid_storage_key}

  defp maybe_check_permission(plugin_id, opts) do
    if Keyword.get(opts, :check_permission, false) == true do
      authorize_plugin_storage(plugin_id, Keyword.get(opts, :granted_perms))
    else
      :ok
    end
  end

  defp coerce_value(raw, raw_ct) when is_binary(raw) do
    if String.valid?(raw) do
      ct =
        case sanitize_content_type(raw_ct) do
          {:ok, explicit} ->
            explicit

          :default ->
            case Jason.decode(raw) do
              {:ok, _} -> "application/json"
              _ -> "text/plain; charset=utf-8"
            end

          :error ->
            :invalid
        end

      if ct == :invalid do
        {:error, :invalid_content_type}
      else
        {:ok, raw, ct}
      end
    else
      {:error, :invalid_storage_value}
    end
  end

  defp coerce_value(term, raw_ct)
       when (is_map(term) and not is_struct(term)) or is_list(term) or is_number(term) or
              is_boolean(term) or is_nil(term) do
    case sanitize_content_type(raw_ct) do
      :error ->
        {:error, :invalid_content_type}

      ct_res ->
        ct =
          case ct_res do
            {:ok, explicit} -> explicit
            :default -> "application/json"
          end

        case Jason.encode(term) do
          {:ok, encoded} -> {:ok, encoded, ct}
          {:error, _} -> {:error, :invalid_storage_value}
        end
    end
  end

  defp coerce_value(_, _), do: {:error, :invalid_storage_value}

  defp sanitize_content_type(nil), do: :default
  defp sanitize_content_type(""), do: :default

  defp sanitize_content_type(ct) when is_binary(ct) do
    trimmed = String.trim(ct)

    cond do
      trimmed == "" ->
        :default

      byte_size(trimmed) <= 128 and Regex.match?(@content_type_regex, trimmed) ->
        {:ok, trimmed}

      true ->
        :error
    end
  end

  defp sanitize_content_type(_), do: :error

  defp normalize_etag_hex(raw) when is_binary(raw) do
    cleaned =
      raw
      |> String.trim()
      |> String.trim_leading("W/")
      |> String.trim_leading("w/")
      |> String.trim()
      |> String.trim("\"")
      |> String.trim_leading("sha256:")
      |> String.trim_leading("SHA256:")
      |> String.downcase()

    if Regex.match?(~r/\A[0-9a-f]{64}\z/, cleaned) do
      {:ok, cleaned}
    else
      :error
    end
  end

  defp check_cas_preconditions(current_etag_or_nil, opts) do
    if_match = non_blank(Keyword.get(opts, :if_match))
    if_none_match = non_blank(Keyword.get(opts, :if_none_match))

    cond do
      not is_nil(if_match) ->
        cond do
          is_nil(current_etag_or_nil) ->
            {:error, :etag_mismatch}

          if_match == "*" ->
            :ok

          etag_matches?(current_etag_or_nil, if_match) ->
            :ok

          true ->
            {:error, :etag_mismatch}
        end

      not is_nil(if_none_match) ->
        cond do
          if_none_match == "*" and not is_nil(current_etag_or_nil) ->
            {:error, :etag_mismatch}

          not is_nil(current_etag_or_nil) and etag_matches?(current_etag_or_nil, if_none_match) ->
            {:error, :etag_mismatch}

          true ->
            :ok
        end

      true ->
        :ok
    end
  end

  defp check_delete_cas(current_etag_or_nil, opts) do
    case non_blank(Keyword.get(opts, :if_match)) do
      nil ->
        if is_nil(current_etag_or_nil), do: {:error, :not_found}, else: :ok

      "*" ->
        if is_nil(current_etag_or_nil), do: {:error, :etag_mismatch}, else: :ok

      expected ->
        if not is_nil(current_etag_or_nil) and etag_matches?(current_etag_or_nil, expected) do
          :ok
        else
          {:error, :etag_mismatch}
        end
    end
  end

  # --- PostgreSQL Driver Implementation ---

  defp pg_list_keys(plugin_id, prefix, limit) do
    ensure_pg_table!()

    [[total_bytes]] =
      WallyWest.Storage.Postgres.query!(
        "SELECT COALESCE(SUM(byte_size), 0)::bigint FROM wally_plugin_kv WHERE plugin_id = $1",
        [plugin_id]
      ).rows

    rows =
      if is_binary(prefix) do
        escaped_prefix = escape_like_prefix(prefix) <> "%"

        WallyWest.Storage.Postgres.query!(
          """
          SELECT kv_key, byte_size, content_type, etag, updated_at_ms
          FROM wally_plugin_kv
          WHERE plugin_id = $1 AND kv_key LIKE $2 ESCAPE '\\'
          ORDER BY kv_key ASC
          LIMIT $3
          """,
          [plugin_id, escaped_prefix, limit]
        ).rows
      else
        WallyWest.Storage.Postgres.query!(
          """
          SELECT kv_key, byte_size, content_type, etag, updated_at_ms
          FROM wally_plugin_kv
          WHERE plugin_id = $1
          ORDER BY kv_key ASC
          LIMIT $2
          """,
          [plugin_id, limit]
        ).rows
      end

    items =
      Enum.map(rows, fn [k, b_sz, ct, etag, upd_ms] ->
        %{
          "key" => k,
          "byte_size" => b_sz,
          "content_type" => ct,
          "etag" => etag,
          "updated_at_ms" => upd_ms,
          "updated_at" => iso_from_ms(upd_ms)
        }
      end)

    {:ok,
     %{
       "plugin_id" => plugin_id,
       "items" => items,
       "count" => length(items),
       "total_bytes" => total_bytes || 0,
       "quota_bytes" => @max_plugin_quota_bytes
     }}
  end

  defp pg_get_value(plugin_id, key) do
    ensure_pg_table!()

    case WallyWest.Storage.Postgres.query!(
           """
           SELECT value_text, content_type, byte_size, etag, updated_at_ms
           FROM wally_plugin_kv
           WHERE plugin_id = $1 AND kv_key = $2
           LIMIT 1
           """,
           [plugin_id, key]
         ).rows do
      [[val_text, ct, b_sz, etag, upd_ms]] ->
        {:ok, format_full_entry(plugin_id, key, val_text, ct, b_sz, etag, upd_ms)}

      [] ->
        {:error, :not_found}
    end
  end

  defp pg_put_value(plugin_id, key, value_text, content_type, byte_sz, etag, now_ms, opts) do
    ensure_pg_table!()

    tx_res =
      WallyWest.Storage.Postgres.transaction(fn tx ->
        Postgrex.query!(
          tx,
          "SELECT pg_advisory_xact_lock($1::integer, hashtext($2::text))",
          [@pg_advisory_ns, plugin_id]
        )

        existing =
          case Postgrex.query!(
                 tx,
                 """
                 SELECT byte_size, etag
                 FROM wally_plugin_kv
                 WHERE plugin_id = $1 AND kv_key = $2
                 FOR UPDATE
                 """,
                 [plugin_id, key]
               ).rows do
            [[old_sz, old_etag]] -> %{byte_size: old_sz, etag: old_etag}
            [] -> nil
          end

        current_etag = if existing, do: existing.etag, else: nil
        old_bytes = if existing, do: existing.byte_size, else: 0

        case check_cas_preconditions(current_etag, opts) do
          {:error, _} = cas_err ->
            cas_err

          :ok ->
            [[sum_bytes]] =
              Postgrex.query!(
                tx,
                "SELECT COALESCE(SUM(byte_size), 0)::bigint FROM wally_plugin_kv WHERE plugin_id = $1",
                [plugin_id]
              ).rows

            next_total = (sum_bytes || 0) - old_bytes + byte_sz

            if next_total > @max_plugin_quota_bytes do
              {:error, :plugin_storage_quota_exceeded}
            else
              Postgrex.query!(
                tx,
                """
                INSERT INTO wally_plugin_kv (
                  plugin_id, kv_key, value_text, content_type, byte_size, etag, updated_at_ms
                )
                VALUES ($1, $2, $3, $4, $5, $6, $7)
                ON CONFLICT (plugin_id, kv_key) DO UPDATE SET
                  value_text = EXCLUDED.value_text,
                  content_type = EXCLUDED.content_type,
                  byte_size = EXCLUDED.byte_size,
                  etag = EXCLUDED.etag,
                  updated_at_ms = EXCLUDED.updated_at_ms
                """,
                [plugin_id, key, value_text, content_type, byte_sz, etag, now_ms]
              )

              {:ok,
               %{
                 "plugin_id" => plugin_id,
                 "key" => key,
                 "byte_size" => byte_sz,
                 "content_type" => content_type,
                 "etag" => etag,
                 "updated_at_ms" => now_ms,
                 "updated_at" => iso_from_ms(now_ms),
                 "total_bytes" => next_total,
                 "created" => is_nil(existing)
               }}
            end
        end
      end)

    case tx_res do
      {:ok, inner} -> inner
      {:error, reason} -> {:error, reason}
    end
  end

  defp pg_delete_value(plugin_id, key, opts) do
    ensure_pg_table!()

    tx_res =
      WallyWest.Storage.Postgres.transaction(fn tx ->
        Postgrex.query!(
          tx,
          "SELECT pg_advisory_xact_lock($1::integer, hashtext($2::text))",
          [@pg_advisory_ns, plugin_id]
        )

        current_etag =
          case Postgrex.query!(
                 tx,
                 """
                 SELECT etag
                 FROM wally_plugin_kv
                 WHERE plugin_id = $1 AND kv_key = $2
                 FOR UPDATE
                 """,
                 [plugin_id, key]
               ).rows do
            [[etag]] -> etag
            [] -> nil
          end

        case check_delete_cas(current_etag, opts) do
          {:error, _} = err ->
            err

          :ok ->
            Postgrex.query!(
              tx,
              "DELETE FROM wally_plugin_kv WHERE plugin_id = $1 AND kv_key = $2",
              [plugin_id, key]
            )

            {:ok, %{"plugin_id" => plugin_id, "key" => key, "deleted" => true}}
        end
      end)

    case tx_res do
      {:ok, inner} -> inner
      {:error, reason} -> {:error, reason}
    end
  end

  defp pg_usage(plugin_id) do
    ensure_pg_table!()

    [[cnt, sum_bytes]] =
      WallyWest.Storage.Postgres.query!(
        """
        SELECT COUNT(*)::bigint, COALESCE(SUM(byte_size), 0)::bigint
        FROM wally_plugin_kv
        WHERE plugin_id = $1
        """,
        [plugin_id]
      ).rows

    {:ok,
     %{
       "plugin_id" => plugin_id,
       "keys_count" => cnt || 0,
       "used_bytes" => sum_bytes || 0,
       "max_value_bytes" => @max_value_bytes,
       "quota_bytes" => @max_plugin_quota_bytes
     }}
  end

  defp safe_ensure_pg_table do
    ensure_pg_table!()
  rescue
    _ -> :ok
  end

  defp escape_like_prefix(prefix) do
    prefix
    |> String.replace("\\", "\\\\")
    |> String.replace("%", "\\%")
    |> String.replace("_", "\\_")
  end

  # --- Local DETS / Atomic 0600 Disk Driver Implementation ---

  defp kv_root_dir do
    Path.join(WallyWest.PluginHost.data_dir(), "plugin-kv")
  end

  defp safe_plugin_dir(plugin_id, create?) do
    root = kv_root_dir()

    with :ok <- ensure_safe_dir(root, create?),
         plugin_dir = Path.join(root, plugin_id),
         true <- within_root?(plugin_dir, root),
         :ok <- ensure_safe_dir(plugin_dir, create?) do
      {:ok, plugin_dir}
    else
      {:missing, _} -> {:missing, Path.join(root, plugin_id)}
      _ -> {:error, :storage_io_error}
    end
  end

  defp ensure_safe_dir(path, create?) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :directory}} ->
        :ok

      {:ok, %File.Stat{}} ->
        {:error, :symlink_or_non_dir_blocked}

      {:error, :enoent} when create? ->
        with :ok <- File.mkdir_p(path),
             :ok <- File.chmod(path, 0o700),
             {:ok, %File.Stat{type: :directory}} <- File.lstat(path) do
          :ok
        else
          _ -> {:error, :storage_io_error}
        end

      {:error, :enoent} ->
        {:missing, path}

      _ ->
        {:error, :storage_io_error}
    end
  end

  defp within_root?(candidate, root) do
    exp_root = Path.expand(root) <> "/"
    exp_cand = Path.expand(candidate)
    String.starts_with?(exp_cand <> "/", exp_root) and exp_cand != Path.expand(root)
  end

  defp key_file_name(key) do
    (:crypto.hash(:sha256, key) |> Base.encode16(case: :lower)) <> ".json"
  end

  defp disk_read_all_entries(plugin_id) do
    case safe_plugin_dir(plugin_id, false) do
      {:missing, _} ->
        {:ok, []}

      {:ok, dir} ->
        case File.ls(dir) do
          {:ok, names} ->
            entries =
              names
              |> Enum.filter(&String.ends_with?(&1, ".json"))
              |> Enum.flat_map(fn fname ->
                fpath = Path.join(dir, fname)

                case read_regular_entry(fpath, plugin_id) do
                  {:ok, entry} -> [entry]
                  :error -> []
                end
              end)

            {:ok, entries}

          {:error, :enoent} ->
            {:ok, []}

          _ ->
            {:error, :storage_io_error}
        end

      {:error, _} = err ->
        err
    end
  end

  defp read_regular_entry(fpath, expected_plugin_id) do
    with {:ok, %File.Stat{type: :regular}} <- File.lstat(fpath),
         {:ok, bin} <- File.read(fpath),
         {:ok, map} when is_map(map) <- Jason.decode(bin),
         ^expected_plugin_id <- map["plugin_id"],
         k when is_binary(k) <- map["key"],
         v when is_binary(v) <- map["value"],
         ct when is_binary(ct) <- map["content_type"],
         b_sz when is_integer(b_sz) and b_sz >= 0 <- map["byte_size"],
         etag when is_binary(etag) <- map["etag"],
         upd_ms when is_integer(upd_ms) <- map["updated_at_ms"] do
      {:ok,
       %{
         "plugin_id" => expected_plugin_id,
         "key" => k,
         "value" => v,
         "content_type" => ct,
         "byte_size" => b_sz,
         "etag" => etag,
         "updated_at_ms" => upd_ms
       }}
    else
      _ -> :error
    end
  end

  defp disk_list_keys(plugin_id, prefix, limit) do
    with {:ok, entries} <- disk_read_all_entries(plugin_id) do
      total_bytes = Enum.reduce(entries, 0, fn e, acc -> acc + e["byte_size"] end)

      items =
        entries
        |> Enum.filter(fn e ->
          is_nil(prefix) or String.starts_with?(e["key"], prefix)
        end)
        |> Enum.sort_by(& &1["key"])
        |> Enum.take(limit)
        |> Enum.map(fn e ->
          %{
            "key" => e["key"],
            "byte_size" => e["byte_size"],
            "content_type" => e["content_type"],
            "etag" => e["etag"],
            "updated_at_ms" => e["updated_at_ms"],
            "updated_at" => iso_from_ms(e["updated_at_ms"])
          }
        end)

      {:ok,
       %{
         "plugin_id" => plugin_id,
         "items" => items,
         "count" => length(items),
         "total_bytes" => total_bytes,
         "quota_bytes" => @max_plugin_quota_bytes
       }}
    end
  end

  defp disk_get_value(plugin_id, key) do
    case safe_plugin_dir(plugin_id, false) do
      {:missing, _} ->
        {:error, :not_found}

      {:ok, dir} ->
        fpath = Path.join(dir, key_file_name(key))

        case read_regular_entry(fpath, plugin_id) do
          {:ok, %{"key" => ^key} = e} ->
            {:ok,
             format_full_entry(
               plugin_id,
               key,
               e["value"],
               e["content_type"],
               e["byte_size"],
               e["etag"],
               e["updated_at_ms"]
             )}

          _ ->
            {:error, :not_found}
        end

      {:error, _} = err ->
        err
    end
  end

  defp disk_put_value(plugin_id, key, value_text, content_type, byte_sz, etag, now_ms, opts) do
    with {:ok, dir} <- safe_plugin_dir(plugin_id, true),
         {:ok, entries} <- disk_read_all_entries(plugin_id) do
      existing = Enum.find(entries, &(&1["key"] == key))
      current_etag = if existing, do: existing["etag"], else: nil
      old_bytes = if existing, do: existing["byte_size"], else: 0

      with :ok <- check_cas_preconditions(current_etag, opts) do
        sum_bytes = Enum.reduce(entries, 0, fn e, acc -> acc + e["byte_size"] end)
        next_total = sum_bytes - old_bytes + byte_sz

        if next_total > @max_plugin_quota_bytes do
          {:error, :plugin_storage_quota_exceeded}
        else
          fpath = Path.join(dir, key_file_name(key))

          record_json =
            Jason.encode!(%{
              "plugin_id" => plugin_id,
              "key" => key,
              "value" => value_text,
              "content_type" => content_type,
              "byte_size" => byte_sz,
              "etag" => etag,
              "updated_at_ms" => now_ms
            })

          with :ok <- write_atomic_0600(fpath, record_json) do
            {:ok,
             %{
               "plugin_id" => plugin_id,
               "key" => key,
               "byte_size" => byte_sz,
               "content_type" => content_type,
               "etag" => etag,
               "updated_at_ms" => now_ms,
               "updated_at" => iso_from_ms(now_ms),
               "total_bytes" => next_total,
               "created" => is_nil(existing)
             }}
          end
        end
      end
    end
  end

  defp disk_delete_value(plugin_id, key, opts) do
    case safe_plugin_dir(plugin_id, false) do
      {:missing, _} ->
        check_delete_cas(nil, opts)

      {:ok, dir} ->
        fpath = Path.join(dir, key_file_name(key))

        current_etag =
          case read_regular_entry(fpath, plugin_id) do
            {:ok, %{"key" => ^key, "etag" => et}} -> et
            _ -> nil
          end

        with :ok <- check_delete_cas(current_etag, opts) do
          _ = File.rm(fpath)
          {:ok, %{"plugin_id" => plugin_id, "key" => key, "deleted" => true}}
        end

      {:error, _} = err ->
        err
    end
  end

  defp disk_usage(plugin_id) do
    with {:ok, entries} <- disk_read_all_entries(plugin_id) do
      used = Enum.reduce(entries, 0, fn e, acc -> acc + e["byte_size"] end)

      {:ok,
       %{
         "plugin_id" => plugin_id,
         "keys_count" => length(entries),
         "used_bytes" => used,
         "max_value_bytes" => @max_value_bytes,
         "quota_bytes" => @max_plugin_quota_bytes
       }}
    end
  end

  defp write_atomic_0600(target_path, content) do
    case File.lstat(target_path) do
      {:ok, %File.Stat{type: :symlink}} ->
        {:error, :storage_io_error}

      _ ->
        tmp_path = "#{target_path}.tmp.#{System.unique_integer([:positive])}"

        case :file.open(tmp_path, [:write, :raw, :exclusive, :binary]) do
          {:ok, io} ->
            try do
              :ok = File.chmod(tmp_path, 0o600)
              :ok = :file.write(io, content)
              :ok = :file.sync(io)
            after
              _ = :file.close(io)
            end

            case File.rename(tmp_path, target_path) do
              :ok ->
                _ = File.chmod(target_path, 0o600)
                :ok

              _ ->
                _ = File.rm(tmp_path)
                {:error, :storage_io_error}
            end

          _ ->
            {:error, :storage_io_error}
        end
    end
  end

  defp format_full_entry(plugin_id, key, val_text, ct, b_sz, etag, upd_ms) do
    decoded_json =
      if String.starts_with?(String.downcase(ct), "application/json") do
        case Jason.decode(val_text) do
          {:ok, parsed} -> parsed
          _ -> nil
        end
      else
        nil
      end

    %{
      "plugin_id" => plugin_id,
      "key" => key,
      "value" => val_text,
      "json" => decoded_json,
      "content_type" => ct,
      "byte_size" => b_sz,
      "etag" => etag,
      "updated_at_ms" => upd_ms,
      "updated_at" => iso_from_ms(upd_ms)
    }
  end

  # --- Per-Plugin ETS Mutex ---

  defp with_plugin_lock(plugin_id, fun) do
    ensure_lock_table()
    deadline = System.monotonic_time(:millisecond) + @lock_timeout_ms
    acquire_plugin_lock(plugin_id, deadline, fun)
  end

  defp acquire_plugin_lock(plugin_id, deadline, fun) do
    lock_key = {:lock, plugin_id}

    case :ets.insert_new(@lock_table, {lock_key, self()}) do
      true ->
        try do
          fun.()
        after
          :ets.delete(@lock_table, lock_key)
        end

      false ->
        case :ets.lookup(@lock_table, lock_key) do
          [{^lock_key, owner_pid}] when is_pid(owner_pid) ->
            if not Process.alive?(owner_pid) do
              :ets.delete_object(@lock_table, {lock_key, owner_pid})
            end

          _ ->
            :ok
        end

        if System.monotonic_time(:millisecond) >= deadline do
          {:error, :storage_lock_timeout}
        else
          Process.sleep(2)
          acquire_plugin_lock(plugin_id, deadline, fun)
        end
    end
  end

  defp ensure_lock_table do
    case :ets.whereis(@lock_table) do
      :undefined ->
        try do
          :ets.new(@lock_table, [
            :named_table,
            :public,
            :set,
            write_concurrency: true,
            read_concurrency: true
          ])
        rescue
          ArgumentError -> :ok
        end

      _ ->
        :ok
    end
  end

  defp normalize_prefix(nil), do: nil

  defp normalize_prefix(p) when is_binary(p) do
    trimmed = String.trim(p)
    if trimmed == "", do: nil, else: trimmed
  end

  defp normalize_prefix(_), do: nil

  defp clamp_limit(n) when is_integer(n), do: n |> max(1) |> min(@max_list_limit)

  defp clamp_limit(s) when is_binary(s) do
    case Integer.parse(String.trim(s)) do
      {n, ""} -> clamp_limit(n)
      _ -> @default_list_limit
    end
  end

  defp clamp_limit(_), do: @default_list_limit

  defp non_blank(val) when is_binary(val) do
    t = String.trim(val)
    if t == "", do: nil, else: t
  end

  defp non_blank(_), do: nil

  defp iso_from_ms(ms) when is_integer(ms) do
    case DateTime.from_unix(ms, :millisecond) do
      {:ok, dt} -> DateTime.to_iso8601(dt)
      _ -> nil
    end
  end
end
