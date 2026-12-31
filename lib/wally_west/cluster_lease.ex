defmodule WallyWest.ClusterLease do
  @moduledoc """
  Eleição de líder leve por lease com `fencing_epoch` monotônico sobre `wally_scheduler_leases`
  para schedulers periódicos (`Dispatcher`, `ScmPoller`) em modo Cluster HA Active-Active.

  - Em modo `:dets` (`not WallyWest.Storage.postgres?()`): executa em `O(1)` retornando `{:ok, 1}`.
  - Em modo `:postgres`: adquire ou renova atomicamente via `INSERT ... ON CONFLICT DO UPDATE WHERE`,
    incrementando `fencing_epoch` exclusivamente em troca de líder (`holder_id`) após expiração do TTL.
  """

  require Logger

  @doc """
  Tenta adquirir ou renovar o lease `lease_name` por `ttl_ms` milissegundos.
  Retorna `{:ok, fencing_epoch}` para o pod líder atual ou `:standby` para os demais pods.
  """
  @spec acquire_or_renew(String.t() | atom(), pos_integer(), keyword()) ::
          {:ok, pos_integer()} | :standby
  def acquire_or_renew(lease_name, ttl_ms, opts \\ [])
      when (is_binary(lease_name) or is_atom(lease_name)) and is_integer(ttl_ms) and ttl_ms > 0 and
             is_list(opts) do
    if not WallyWest.Storage.postgres?() do
      {:ok, 1}
    else
      name_str = to_string(lease_name)
      holder_id = to_string(Keyword.get(opts, :holder_id) || WallyWest.PubSub.node_id())
      now_ms = Keyword.get(opts, :now_ms) || System.system_time(:millisecond)
      expires_at_ms = now_ms + max(ttl_ms, 10)

      metadata =
        case Keyword.get(opts, :metadata) do
          m when is_map(m) -> m
          _ -> %{}
        end

      sql = """
      INSERT INTO wally_scheduler_leases (
        lease_name, holder_id, fencing_epoch, expires_at_ms, metadata, updated_at
      )
      VALUES ($1, $2, 1, $3, $5, NOW())
      ON CONFLICT (lease_name) DO UPDATE
      SET holder_id = EXCLUDED.holder_id,
          expires_at_ms = EXCLUDED.expires_at_ms,
          metadata = EXCLUDED.metadata,
          fencing_epoch = CASE
            WHEN wally_scheduler_leases.holder_id = EXCLUDED.holder_id
              THEN wally_scheduler_leases.fencing_epoch
            ELSE wally_scheduler_leases.fencing_epoch + 1
          END,
          updated_at = NOW()
      WHERE wally_scheduler_leases.holder_id = EXCLUDED.holder_id
         OR wally_scheduler_leases.expires_at_ms < $4
      RETURNING fencing_epoch
      """

      case WallyWest.Storage.Postgres.query(
             sql,
             [name_str, holder_id, expires_at_ms, now_ms, metadata],
             timeout: 3_000
           ) do
        {:ok, %Postgrex.Result{rows: [[epoch]]}} when is_integer(epoch) and epoch >= 1 ->
          {:ok, epoch}

        {:ok, %Postgrex.Result{rows: []}} ->
          :standby

        {:error, reason} ->
          Logger.warning("cluster lease #{name_str} acquire failed: #{inspect(reason)}")
          :standby
      end
    end
  rescue
    error ->
      Logger.warning("cluster lease #{lease_name} error: #{Exception.message(error)}")
      :standby
  catch
    :exit, reason ->
      Logger.warning("cluster lease #{lease_name} exit: #{inspect(reason)}")
      :standby
  end

  @doc """
  Executa `fun.(fencing_epoch)` apenas se este pod detiver ou conquistar o lease `lease_name`,
  retornando `{:ok, result}` ou `:standby`.
  """
  @spec with_lease(String.t() | atom(), pos_integer(), (pos_integer() -> result) | (-> result)) ::
          {:ok, result} | :standby
        when result: var
  def with_lease(lease_name, ttl_ms, fun) when is_function(fun, 1) do
    with_lease(lease_name, ttl_ms, [], fun)
  end

  def with_lease(lease_name, ttl_ms, fun) when is_function(fun, 0) do
    with_lease(lease_name, ttl_ms, [], fn _epoch -> fun.() end)
  end

  @spec with_lease(
          String.t() | atom(),
          pos_integer(),
          keyword(),
          (pos_integer() -> result) | (-> result)
        ) :: {:ok, result} | :standby
        when result: var
  def with_lease(lease_name, ttl_ms, opts, fun)
      when is_list(opts) and is_function(fun, 1) do
    case acquire_or_renew(lease_name, ttl_ms, opts) do
      {:ok, epoch} -> {:ok, fun.(epoch)}
      :standby -> :standby
    end
  end

  def with_lease(lease_name, ttl_ms, opts, fun)
      when is_list(opts) and is_function(fun, 0) do
    with_lease(lease_name, ttl_ms, opts, fn _epoch -> fun.() end)
  end

  @doc """
  Libera voluntariamente o lease `lease_name` caso pertença ao `holder_id` atual (ex.: graceful shutdown).
  """
  @spec release(String.t() | atom(), keyword()) :: :ok
  def release(lease_name, opts \\ [])
      when (is_binary(lease_name) or is_atom(lease_name)) and is_list(opts) do
    if WallyWest.Storage.postgres?() and
         Process.whereis(WallyWest.Storage.Postgres.pool_name()) != nil do
      name_str = to_string(lease_name)
      holder_id = to_string(Keyword.get(opts, :holder_id) || WallyWest.PubSub.node_id())

      _ =
        WallyWest.Storage.Postgres.query(
          "DELETE FROM wally_scheduler_leases WHERE lease_name = $1 AND holder_id = $2",
          [name_str, holder_id],
          timeout: 2_000
        )
    end

    :ok
  rescue
    _ -> :ok
  catch
    :exit, _ -> :ok
  end

  @doc """
  Inspeciona o titular atual do lease em `wally_scheduler_leases` (útil para diagnósticos e testes).
  """
  @spec get_lease(String.t() | atom()) :: map() | nil
  def get_lease(lease_name) when is_binary(lease_name) or is_atom(lease_name) do
    if WallyWest.Storage.postgres?() and
         Process.whereis(WallyWest.Storage.Postgres.pool_name()) != nil do
      case WallyWest.Storage.Postgres.query(
             """
             SELECT lease_name, holder_id, fencing_epoch, expires_at_ms, metadata
             FROM wally_scheduler_leases
             WHERE lease_name = $1
             LIMIT 1
             """,
             [to_string(lease_name)],
             timeout: 2_000
           ) do
        {:ok, %Postgrex.Result{rows: [[name, holder, epoch, exp, meta]]}} ->
          %{
            lease_name: name,
            holder_id: holder,
            fencing_epoch: epoch,
            expires_at_ms: exp,
            metadata: meta || %{}
          }

        _ ->
          nil
      end
    else
      nil
    end
  rescue
    _ -> nil
  catch
    :exit, _ -> nil
  end
end
