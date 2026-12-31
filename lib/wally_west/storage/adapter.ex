defmodule WallyWest.Storage.Adapter do
  @moduledoc """
  Contrato hexagonal (`@behaviour`) para backends de persistência do Wally West (`v1.0` Cluster HA).

  Implementado por `WallyWest.Storage.Postgres` para operação stateless Active-Active
  com múltiplos controladores atrás de load balancer e `PgBouncer` (`pool_mode = transaction`).
  """

  # --- Saúde ---
  @callback healthy?() :: boolean()

  # --- Pipelines ---
  @callback put_pipeline(pipeline :: map()) :: map()
  @callback get_pipeline(id :: String.t()) :: map() | nil
  @callback list_pipelines() :: [map()]
  @callback delete_pipeline(id :: String.t()) :: {:ok, map()} | {:error, atom()}

  # --- Triggers & Schedules ---
  @callback put_trigger(trigger :: map()) :: map()
  @callback get_trigger(id :: String.t()) :: map() | nil
  @callback list_triggers() :: [map()]

  # --- Jobs & Claims Lock-Free ---
  @callback put_job(job :: map()) :: map()
  @callback get_job(id :: String.t()) :: map() | nil
  @callback list_jobs() :: [map()]
  @callback list_jobs_for_trigger(trigger_id :: String.t()) :: [map()]
  @callback claim_for_runner(
              runner_rec :: map(),
              slot_index :: non_neg_integer(),
              lease_ttl_ms :: pos_integer()
            ) :: {:ok, map(), map() | nil, map() | nil} | :empty
  @callback claim_next_local(local_runner :: map(), slot :: non_neg_integer()) ::
              {:ok, map()} | :empty

  # --- Runners ---
  @callback put_runner(id :: String.t(), rec :: map()) :: :ok
  @callback get_runner(id :: String.t()) :: map() | nil
  @callback list_runners() :: [map()]
  @callback authenticate_runner_sha256(sha256_bin :: binary()) ::
              {:ok, map()} | {:error, :runner_unauthorized}

  # --- Cofre AES-256-GCM (Integrations) ---
  @callback put_vault_entry(term_key :: term(), term_val :: term()) :: :ok
  @callback get_vault_entry(term_key :: term()) :: term() | nil
  @callback list_vault_entries() :: [{term(), term()}]

  # --- Auditoria ---
  @callback insert_audit_event(event :: map()) :: :ok
  @callback list_audit_events(params_map :: map(), opts :: keyword()) :: [map()]

  # --- Extensões Opcionais (Leases, System KV, Artifacts Meta) ---
  @callback verify_lease(
              lease_id :: String.t(),
              runner_id :: String.t(),
              expected_epoch :: integer() | nil
            ) :: {:ok, map()} | {:error, :lease_not_found | :runner_unauthorized | :stale_lease}
  @callback renew_runner_leases(
              runner_id :: String.t(),
              active_lease_ids :: [String.t()],
              lease_ttl_ms :: pos_integer()
            ) :: [String.t()]
  @callback touch_lease_expiry(
              lease_id :: String.t(),
              runner_id :: String.t(),
              lease_epoch :: integer() | nil,
              lease_ttl_ms :: pos_integer()
            ) :: {:ok, map()} | {:error, atom()}
  @callback expire_due_leases(now_ms :: integer()) :: [map()]
  @callback expire_due_gates(now_dt :: DateTime.t()) :: [map()]
  @callback put_system_kv(key_str :: String.t(), binary_val :: binary()) :: :ok
  @callback get_system_kv(key_str :: String.t()) :: binary() | nil
  @callback delete_system_kv(key_str :: String.t()) :: :ok
  @callback list_system_kv_prefix(prefix :: String.t()) :: [{String.t(), binary()}]
  @callback put_artifact_meta(
              trigger_id :: String.t(),
              step_key :: String.t(),
              name :: String.t(),
              size_bytes :: non_neg_integer(),
              sha256 :: String.t(),
              backend :: String.t()
            ) :: :ok
  @callback list_artifacts_meta(trigger_id :: String.t(), step_key :: String.t()) :: [map()]
  @callback get_artifact_meta(
              trigger_id :: String.t(),
              step_key :: String.t(),
              name :: String.t()
            ) :: map() | nil

  @optional_callbacks [
    verify_lease: 3,
    renew_runner_leases: 3,
    touch_lease_expiry: 4,
    expire_due_leases: 1,
    expire_due_gates: 1,
    put_system_kv: 2,
    get_system_kv: 1,
    delete_system_kv: 1,
    list_system_kv_prefix: 1,
    put_artifact_meta: 6,
    list_artifacts_meta: 2,
    get_artifact_meta: 3
  ]
end
