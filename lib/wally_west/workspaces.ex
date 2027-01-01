defmodule WallyWest.Workspaces do
  @moduledoc """
  Multi-Tenant Workspaces (`"default"` transparente no Dia 0), escalonador justo
  **Weighted Fair-Queueing (`WFQ` / Start-Time Fair Queueing)** com 3 classes de prioridade
  (`critical-hotfix`, `normal`, `batch-nightly`), tetos de concorrência (`max_concurrent_slots`),
  cotas mensais FinOps (`monthly_minutes_quota`), isolamento criptográfico de segredos via AAD
  (`AES-256-GCM`) e autorização nativa OIDC + **Salus IAM Zanzibar** (`workspace:<slug>#relation@user:<id>`).

  Mantém leitura `O(1)` em tabelas ETS `:public` (`:wally_workspaces_ets` e `:wally_wfq_vtime_ets`)
  com persistência dual:
    * `:dets` — `<data_dir()>/workspaces.json` (escrita atômica `0600`).
    * `:postgres` — `wally_system_kv["workspaces:registry_v1"]` com invalidação via `WallyWest.PubSub`.
  """

  @workspaces_ets :wally_workspaces_ets
  @vtime_ets :wally_wfq_vtime_ets
  @kv_registry_key "workspaces:registry_v1"

  @default_workspace "default"
  @workspace_id_regex ~r/\A[a-z0-9][a-z0-9-]{0,47}\z/

  @min_weight 1
  @max_weight 1_000
  @default_weight 100
  @max_slots_cap 100_000
  @allowed_runner_policies ~w(shared dedicated)
  @allowed_priorities ~w(critical-hotfix normal batch-nightly)
  @zanzibar_cache_ttl_ms 15_000

  # --- Day-0 Default & Workspace Slug Validation ---

  @spec default_workspace_id() :: String.t()
  def default_workspace_id, do: @default_workspace

  @spec normalize_workspace_id(term()) :: String.t()
  def normalize_workspace_id(nil), do: @default_workspace
  def normalize_workspace_id(""), do: @default_workspace
  def normalize_workspace_id(@default_workspace), do: @default_workspace
  def normalize_workspace_id(:default), do: @default_workspace

  def normalize_workspace_id(raw) when is_binary(raw) do
    trimmed = String.trim(raw)
    if trimmed == "", do: @default_workspace, else: trimmed
  end

  def normalize_workspace_id(raw) when is_atom(raw) do
    raw |> Atom.to_string() |> normalize_workspace_id()
  end

  def normalize_workspace_id(_), do: @default_workspace

  @spec validate_workspace_id(term()) :: {:ok, String.t()} | {:error, :invalid_workspace_id}
  def validate_workspace_id(raw) when is_binary(raw) do
    trimmed = String.trim(raw)

    if Regex.match?(@workspace_id_regex, trimmed) do
      {:ok, trimmed}
    else
      {:error, :invalid_workspace_id}
    end
  end

  def validate_workspace_id(_), do: {:error, :invalid_workspace_id}

  @doc """
  Normaliza `nil` ou `""` para `{:ok, "default"}` e valida slugs explícitos contra `@workspace_id_regex`.
  """
  @spec resolve_workspace_id(term()) :: {:ok, String.t()} | {:error, :invalid_workspace_id}
  def resolve_workspace_id(nil), do: {:ok, @default_workspace}
  def resolve_workspace_id(""), do: {:ok, @default_workspace}
  def resolve_workspace_id(:default), do: {:ok, @default_workspace}

  def resolve_workspace_id(raw) when is_binary(raw) do
    trimmed = String.trim(raw)
    if trimmed == "", do: {:ok, @default_workspace}, else: validate_workspace_id(trimmed)
  end

  def resolve_workspace_id(_), do: {:error, :invalid_workspace_id}

  # --- Storage Paths & Lifecycle ---

  @spec data_dir() :: String.t()
  def data_dir do
    cond do
      Code.ensure_loaded?(WallyWest.Storage) and
          function_exported?(WallyWest.Storage, :data_dir, 0) ->
        apply(WallyWest.Storage, :data_dir, [])

      true ->
        store = Application.get_env(:wally_west, :store_path)

        if is_binary(store) and store != "" do
          Path.dirname(store)
        else
          "tmp"
        end
    end
  end

  @spec workspaces_path() :: String.t()
  def workspaces_path do
    case Application.get_env(:wally_west, :workspaces_path) do
      custom when is_binary(custom) and custom != "" ->
        custom

      _ ->
        Path.join(data_dir(), "workspaces.json")
    end
  end

  @spec current_ym(DateTime.t()) :: String.t()
  def current_ym(%DateTime{} = now \\ DateTime.utc_now()) do
    month_str = now.month |> Integer.to_string() |> String.pad_leading(2, "0")
    "#{now.year}-#{month_str}"
  end

  @spec reload_from_storage() :: :ok
  def reload_from_storage do
    ensure_tables()
    tag = active_storage_tag()
    loaded = read_registry_from_storage()
    populate_ets_registry(tag, loaded)
    :ok
  end

  @spec reset_for_test!() :: :ok
  def reset_for_test! do
    with_mutation_lock(fn ->
      ensure_tables()

      if WallyWest.Storage.postgres?() do
        try do
          WallyWest.Storage.Postgres.delete_system_kv(@kv_registry_key)
        rescue
          _ -> :ok
        end
      else
        _ = File.rm(workspaces_path())
      end

      :ets.delete_all_objects(@workspaces_ets)
      :ets.delete_all_objects(@vtime_ets)
      populate_ets_registry(active_storage_tag(), %{})
      broadcast_invalidation()
      :ok
    end)
  end

  @doc false
  def reset, do: reset_for_test!()

  # --- CRUD Operations ---

  @spec list_workspaces() :: [map()]
  def list_workspaces do
    ensure_loaded()
    ym = current_ym()

    @workspaces_ets
    |> :ets.tab2list()
    |> Enum.flat_map(fn
      {{:ws, _slug}, ws} when is_map(ws) -> [apply_period_rollover(ws, ym)]
      _ -> []
    end)
    |> Enum.sort_by(fn ws -> {if(ws.slug == @default_workspace, do: 0, else: 1), ws.slug} end)
  end

  @spec visible_workspaces(map(), keyword()) :: [map()]
  def visible_workspaces(ctx, opts \\ []) do
    list_workspaces()
    |> Enum.filter(&(authorize(ctx, &1.slug, :read, opts) == :ok))
  end

  @spec get_workspace(term()) :: map() | nil
  def get_workspace(slug) when is_binary(slug) do
    trimmed = String.trim(slug)

    if trimmed == "" do
      nil
    else
      ensure_loaded()

      case :ets.lookup(@workspaces_ets, {:ws, trimmed}) do
        [{{:ws, ^trimmed}, ws}] when is_map(ws) ->
          apply_period_rollover(ws, current_ym())

        _ ->
          if trimmed == @default_workspace do
            default_workspace_record()
          else
            nil
          end
      end
    end
  end

  def get_workspace(:default), do: get_workspace(@default_workspace)
  def get_workspace(_), do: nil

  @spec fetch_workspace(term()) :: {:ok, map()} | {:error, :not_found}
  def fetch_workspace(slug) do
    case get_workspace(slug) do
      ws when is_map(ws) -> {:ok, ws}
      nil -> {:error, :not_found}
    end
  end

  @spec create_workspace(map(), term()) :: {:ok, map()} | {:error, atom()}
  def create_workspace(attrs, actor \\ "system")

  def create_workspace(attrs, actor) when is_map(attrs) and not is_struct(attrs) do
    raw_slug = opt_val(attrs, "slug", :slug) || opt_val(attrs, "id", :id)

    with {:ok, slug} <- validate_workspace_id(raw_slug) do
      with_mutation_lock(fn ->
        ensure_loaded()

        if slug == @default_workspace or match?([_], :ets.lookup(@workspaces_ets, {:ws, slug})) do
          {:error, :conflict}
        else
          now_iso = DateTime.utc_now() |> DateTime.to_iso8601()
          base = new_workspace_template(slug, now_iso)

          with {:ok, created} <- merge_and_validate_workspace(base, attrs, now_iso) do
            :ets.insert(@workspaces_ets, {{:ws, slug}, created})
            :ok = persist_current_ets_registry!()
            record_audit(actor, "workspace.create", slug, nil, created)
            broadcast_invalidation()
            {:ok, created}
          end
        end
      end)
    end
  end

  def create_workspace(_, _), do: {:error, :invalid_workspace}

  @spec update_workspace(term(), map(), term()) :: {:ok, map()} | {:error, atom()}
  def update_workspace(slug, attrs, actor \\ "system")

  def update_workspace(slug, attrs, actor)
      when is_binary(slug) and is_map(attrs) and not is_struct(attrs) do
    with {:ok, clean_slug} <- validate_workspace_id(slug) do
      with_mutation_lock(fn ->
        ensure_loaded()

        case lookup_raw_workspace(clean_slug) do
          nil ->
            {:error, :not_found}

          existing ->
            now_iso = DateTime.utc_now() |> DateTime.to_iso8601()
            rolled = apply_period_rollover(existing, current_ym())

            with {:ok, updated} <- merge_and_validate_workspace(rolled, attrs, now_iso) do
              :ets.insert(@workspaces_ets, {{:ws, clean_slug}, updated})
              :ok = persist_current_ets_registry!()
              record_audit(actor, "workspace.update", clean_slug, existing, updated)
              broadcast_invalidation()
              {:ok, updated}
            end
        end
      end)
    end
  end

  def update_workspace(_, _, _), do: {:error, :invalid_workspace}

  @spec delete_workspace(term(), term()) :: {:ok, map()} | {:error, atom()}
  def delete_workspace(slug, actor \\ "system")

  def delete_workspace(slug, actor) when is_binary(slug) do
    clean_slug = String.trim(slug)

    cond do
      clean_slug == @default_workspace ->
        {:error, :cannot_delete_default_workspace}

      not Regex.match?(@workspace_id_regex, clean_slug) ->
        {:error, :not_found}

      true ->
        with_mutation_lock(fn ->
          ensure_loaded()

          case :ets.lookup(@workspaces_ets, {:ws, clean_slug}) do
            [{{:ws, ^clean_slug}, existing}] ->
              :ets.delete(@workspaces_ets, {:ws, clean_slug})
              :ets.delete(@vtime_ets, {:vtime, clean_slug})
              :ok = persist_current_ets_registry!()
              record_audit(actor, "workspace.delete", clean_slug, existing, nil)
              broadcast_invalidation()
              {:ok, %{deleted: true, id: clean_slug, slug: clean_slug}}

            _ ->
              {:error, :not_found}
          end
        end)
    end
  end

  def delete_workspace(:default, _actor), do: {:error, :cannot_delete_default_workspace}
  def delete_workspace(_, _), do: {:error, :not_found}

  # --- Priority Classes, FinOps Quotas & Weighted Fair-Queueing (WFQ / SFQ) ---

  @spec normalize_priority(term()) :: String.t()
  def normalize_priority(nil), do: "normal"
  def normalize_priority(""), do: "normal"
  def normalize_priority("critical-hotfix"), do: "critical-hotfix"
  def normalize_priority(:critical_hotfix), do: "critical-hotfix"
  def normalize_priority(:"critical-hotfix"), do: "critical-hotfix"
  def normalize_priority("normal"), do: "normal"
  def normalize_priority(:normal), do: "normal"
  def normalize_priority("batch-nightly"), do: "batch-nightly"
  def normalize_priority(:batch_nightly), do: "batch-nightly"
  def normalize_priority(:"batch-nightly"), do: "batch-nightly"

  def normalize_priority(raw) when is_binary(raw) do
    case raw |> String.trim() |> String.downcase() do
      "critical-hotfix" -> "critical-hotfix"
      "normal" -> "normal"
      "batch-nightly" -> "batch-nightly"
      _ -> "normal"
    end
  end

  def normalize_priority(_), do: "normal"

  @spec validate_priority(term()) :: {:ok, String.t()} | {:error, :invalid_priority}
  def validate_priority(nil), do: {:ok, "normal"}
  def validate_priority(""), do: {:ok, "normal"}

  def validate_priority(raw) when is_binary(raw) do
    trimmed = raw |> String.trim() |> String.downcase()
    if trimmed in @allowed_priorities, do: {:ok, trimmed}, else: {:error, :invalid_priority}
  end

  def validate_priority(raw) when is_atom(raw) do
    raw |> Atom.to_string() |> String.replace("_", "-") |> validate_priority()
  end

  def validate_priority(_), do: {:error, :invalid_priority}

  @spec priority_rank(term()) :: 0 | 1 | 2
  def priority_rank(priority) do
    case normalize_priority(priority) do
      "critical-hotfix" -> 0
      "normal" -> 1
      "batch-nightly" -> 2
      _ -> 1
    end
  end

  @spec check_admission_quota(term(), term()) :: :ok | {:error, :workspace_quota_exceeded}
  def check_admission_quota(workspace_id, priority \\ "normal") do
    ws_id = normalize_workspace_id(workspace_id)
    ws = effective_workspace(ws_id)
    prio = normalize_priority(priority)
    quota = Map.get(ws, :monthly_minutes_quota)
    used = (Map.get(ws, :used_minutes_month) || 0.0) * 1.0
    allow_hotfix? = Map.get(ws, :allow_hotfix_over_quota, false) == true

    if is_number(quota) and quota > 0 and used >= quota do
      if prio == "critical-hotfix" and allow_hotfix? do
        :ok
      else
        {:error, :workspace_quota_exceeded}
      end
    else
      :ok
    end
  end

  @spec record_compute_duration_ms(term(), number()) :: {:ok, map()} | {:error, atom()}
  def record_compute_duration_ms(workspace_id, duration_ms) when is_number(duration_ms) do
    ws_id = normalize_workspace_id(workspace_id)
    safe_ms = max(duration_ms * 1.0, 0.0)
    delta_minutes = safe_ms / 60_000.0

    with_mutation_lock(fn ->
      ensure_loaded()
      ym = current_ym()
      now_iso = DateTime.utc_now() |> DateTime.to_iso8601()

      base_ws =
        case lookup_raw_workspace(ws_id) do
          ws when is_map(ws) -> ws
          nil -> new_workspace_template(ws_id, now_iso)
        end

      rolled = apply_period_rollover(base_ws, ym)
      next_used = Float.round((rolled.used_minutes_month || 0.0) + delta_minutes, 6)

      updated =
        rolled
        |> Map.put(:used_minutes_month, next_used)
        |> Map.put(:quota_period_ym, ym)
        |> Map.put(:updated_at, now_iso)

      :ets.insert(@workspaces_ets, {{:ws, ws_id}, updated})
      :ok = persist_current_ets_registry!()
      broadcast_invalidation()
      {:ok, updated}
    end)
  end

  def record_compute_duration_ms(_, _), do: {:error, :invalid_duration}

  @spec global_min_vtime() :: float()
  def global_min_vtime do
    ensure_tables()

    case :ets.lookup(@vtime_ets, {:__clock__, :global_min_vtime}) do
      [{{:__clock__, :global_min_vtime}, v}] when is_number(v) -> v * 1.0
      _ -> 0.0
    end
  end

  @spec virtual_time(term()) :: float()
  def virtual_time(workspace_id) do
    ensure_tables()
    ws_id = normalize_workspace_id(workspace_id)
    g_min = global_min_vtime()

    case :ets.lookup(@vtime_ets, {:vtime, ws_id}) do
      [{{:vtime, ^ws_id}, v}] when is_number(v) -> max(v * 1.0, g_min)
      _ -> g_min
    end
  end

  @doc """
  Avança atomicamente o relógio virtual WFQ/SFQ do `workspace_id`:
  `start_vtime = max(vtime[ws], global_min_vtime)` e
  `vtime[ws] = start_vtime + (100.0 / weight)`, atualizando o `global_min_vtime`
  para `start_vtime` (Start-Time Fair Queueing — impede que workspaces ociosos
  acumulem crédito infinito e garante entrada imediata `< vtime[active]` ao acordar).
  """
  @spec advance_virtual_time!(term()) :: float()
  def advance_virtual_time!(workspace_id) do
    with_vtime_lock(fn ->
      do_advance_virtual_time_locked!(normalize_workspace_id(workspace_id))
    end)
  end

  @doc """
  Seleciona o próximo job elegível respeitando:
  1. Teto `max_concurrent_slots` por workspace.
  2. Cota mensal FinOps (`check_admission_quota/2`).
  3. Estrita precedência de classe de prioridade (`critical-hotfix` < `normal` < `batch-nightly`).
  4. **Weighted Fair-Queueing (`WFQ` / SFQ)** entre workspaces ativos na mesma classe de prioridade,
     desempatando pelo `inserted_at` mais antigo e escolhendo FIFO dentro do workspace vencedor.
  """
  @spec select_next_fair_job([map()], map()) :: map() | nil
  def select_next_fair_job(candidate_jobs, running_counts_by_workspace \\ %{})

  def select_next_fair_job([], _running_counts_by_workspace), do: nil

  def select_next_fair_job(candidate_jobs, running_counts_by_workspace)
      when is_list(candidate_jobs) and is_map(running_counts_by_workspace) do
    ensure_loaded()

    annotated =
      candidate_jobs
      |> Enum.with_index()
      |> Enum.reduce([], fn {job, idx}, acc ->
        if is_map(job) do
          ws_id = normalize_workspace_id(map_field(job, :workspace_id, "workspace_id"))
          prio = normalize_priority(map_field(job, :priority, "priority"))
          ws = effective_workspace(ws_id)

          if slot_available?(ws, ws_id, running_counts_by_workspace) and
               check_admission_quota(ws_id, prio) == :ok do
            entry = %{
              job: job,
              ws_id: ws_id,
              rank: priority_rank(prio),
              ts_key: timestamp_sort_key(map_field(job, :inserted_at, "inserted_at")),
              idx: idx
            }

            [entry | acc]
          else
            acc
          end
        else
          acc
        end
      end)

    case annotated do
      [] ->
        nil

      entries ->
        min_rank = entries |> Enum.map(& &1.rank) |> Enum.min()
        same_rank = Enum.filter(entries, &(&1.rank == min_rank))
        by_ws = Enum.group_by(same_rank, & &1.ws_id)

        with_vtime_lock(fn ->
          g_min = global_min_vtime()

          {winning_ws, winning_entries} =
            by_ws
            |> Enum.map(fn {ws_id, ws_entries} ->
              fifo_sorted = Enum.sort_by(ws_entries, &{&1.ts_key, &1.idx})
              oldest = hd(fifo_sorted)
              eff_vtime = lookup_effective_vtime_locked(ws_id, g_min)
              {ws_id, fifo_sorted, eff_vtime, oldest.ts_key, oldest.idx}
            end)
            |> Enum.min_by(fn {ws_id, _list, eff_vtime, oldest_ts, oldest_idx} ->
              {eff_vtime, oldest_ts, oldest_idx, ws_id}
            end)
            |> then(fn {ws_id, fifo_sorted, _vtime, _ts, _idx} -> {ws_id, fifo_sorted} end)

          _ = do_advance_virtual_time_locked!(winning_ws)
          hd(winning_entries).job
        end)
    end
  end

  def select_next_fair_job(_, _), do: nil

  # --- Vault AAD & Runner Isolation Helpers ---

  @doc """
  Sufixo AAD retrocompatível: `""` para `"default"` (preservando 100% dos segredos
  existentes no cofre) e `"|ws:<slug>"` para demais workspaces (impedindo transplante
  cross-workspace de ciphertexts `AES-256-GCM`).
  """
  @spec scoped_aad_suffix(term()) :: String.t()
  def scoped_aad_suffix(workspace_id) do
    case normalize_workspace_id(workspace_id) do
      @default_workspace -> ""
      ws -> "|ws:" <> ws
    end
  end

  @spec vault_secret_aad(term(), String.t()) :: String.t()
  def vault_secret_aad(workspace_id, secret_name) when is_binary(secret_name) do
    "secret:step:" <> secret_name <> scoped_aad_suffix(workspace_id)
  end

  @spec vault_known_hosts_aad(term(), String.t()) :: String.t()
  def vault_known_hosts_aad(workspace_id, secret_name) when is_binary(secret_name) do
    "secret:known_hosts:v1:" <> secret_name <> scoped_aad_suffix(workspace_id)
  end

  @doc """
  Verifica se um runner pode executar jobs do `workspace_id`.
  Runners com `workspace_id` em `[nil, "", "shared", "*"]` são compartilhados;
  runners com `workspace_id == slug` atendem exclusivamente aquele workspace.
  """
  @spec runner_allowed_for_workspace?(map(), term()) :: boolean()
  def runner_allowed_for_workspace?(runner_map, workspace_id) when is_map(runner_map) do
    target_ws = normalize_workspace_id(workspace_id)
    raw_runner_ws = map_field(runner_map, :workspace_id, "workspace_id")

    clean_runner_ws =
      if is_binary(raw_runner_ws), do: String.trim(raw_runner_ws), else: raw_runner_ws

    cond do
      clean_runner_ws in [nil, "", "shared", "*"] -> true
      is_binary(clean_runner_ws) -> clean_runner_ws == target_ws
      true -> false
    end
  end

  def runner_allowed_for_workspace?(_, _), do: false

  # --- Salus IAM Zanzibar & OIDC Group Authorization ---

  @spec authorize(term(), term(), atom(), keyword()) :: :ok | {:error, :forbidden}
  def authorize(ctx, workspace_id, action, opts \\ [])

  def authorize(ctx, workspace_id, action, opts)
      when is_map(ctx) and action in [:read, :operate, :write, :admin, :iam_admin] and
             is_list(opts) do
    method = to_string_or_nil(map_field(ctx, :method, "method"))
    roles = extract_roles(ctx)
    ws = normalize_workspace_id(workspace_id)

    cond do
      method == "admin_token" ->
        :ok

      method == "local_network" ->
        if action == :iam_admin, do: {:error, :forbidden}, else: :ok

      action == :iam_admin ->
        if iam_admin_allowed?(method, roles), do: :ok, else: {:error, :forbidden}

      "iam:admin" in roles or "wally:admin" in roles ->
        :ok

      method == "plugin_key" ->
        authorize_plugin_key(ctx, ws, action, opts)

      ws == @default_workspace ->
        if default_workspace_allowed?(ctx, roles, action) or
             scoped_workspace_allowed?(ctx, roles, ws, action, opts) do
          :ok
        else
          {:error, :forbidden}
        end

      true ->
        if scoped_workspace_allowed?(ctx, roles, ws, action, opts) do
          :ok
        else
          {:error, :forbidden}
        end
    end
  end

  def authorize(_, _, _, _), do: {:error, :forbidden}

  @doc """
  Verifica tupla ReBAC Zanzibar `object#relation@user:sub` via `zanzibar_checker`
  injetável (`opts[:zanzibar_checker]`), função exportada em `WallyWest.Auth.Salus`,
  ou chamada S2S `/authz/check` no Salus IAM com cache ETS curto (`15s`).
  """
  @spec check_zanzibar_tuple(term(), String.t(), String.t(), keyword()) :: boolean()
  def check_zanzibar_tuple(sub, object, relation, opts \\ [])

  def check_zanzibar_tuple(sub, object, relation, opts)
      when is_binary(sub) and is_binary(object) and is_binary(relation) and is_list(opts) do
    clean_sub = String.trim(sub)
    clean_obj = String.trim(object)
    clean_rel = String.trim(relation)

    if clean_sub == "" or clean_obj == "" or clean_rel == "" do
      false
    else
      checker =
        Keyword.get(opts, :zanzibar_checker) ||
          Application.get_env(:wally_west, :zanzibar_checker)

      cond do
        is_function(checker, 3) ->
          invoke_zanzibar_checker(checker, clean_sub, clean_obj, clean_rel)

        is_function(checker, 1) ->
          user_sub = ensure_user_prefix(clean_sub)
          safe_bool_call(fn -> checker.("#{clean_obj}##{clean_rel}@#{user_sub}") end)

        Code.ensure_loaded?(WallyWest.Auth.Salus) and
            function_exported?(WallyWest.Auth.Salus, :check_zanzibar_tuple, 3) ->
          safe_bool_call(fn ->
            apply(WallyWest.Auth.Salus, :check_zanzibar_tuple, [clean_sub, clean_obj, clean_rel])
          end)

        Keyword.get(opts, :salus_http?, true) ->
          check_salus_http_zanzibar_cached(clean_sub, clean_obj, clean_rel, opts)

        true ->
          false
      end
    end
  end

  def check_zanzibar_tuple(_, _, _, _), do: false

  # --- Private: Authorization Helpers ---

  defp iam_admin_allowed?("salus_session", roles),
    do: "iam:admin" in roles or "wally:admin" in roles

  defp iam_admin_allowed?(method, roles) when method in ["salus_bearer", "oidc_bearer"],
    do: "iam:admin" in roles

  defp iam_admin_allowed?(_, _), do: false

  defp authorize_plugin_key(ctx, ws, action, opts) do
    perms =
      map_field(ctx, :obo_perms, "obo_perms") || get_principal_field(ctx, "perms", :perms) || []

    snapshot = map_field(ctx, :obo_snapshot, "obo_snapshot")

    perm_ok? =
      case action do
        :read ->
          Enum.any?(
            perms,
            &(&1 in [
                "pipelines:read",
                "runs:read",
                "runs:logs:read",
                "runs:artifacts:read",
                "runners:read",
                "events:read"
              ])
          )

        :operate ->
          "runs:trigger" in perms

        _ ->
          false
      end

    cond do
      not perm_ok? ->
        {:error, :forbidden}

      is_map(snapshot) ->
        authorize(snapshot, ws, action, opts)

      ws == @default_workspace and action == :read ->
        :ok

      true ->
        {:error, :forbidden}
    end
  end

  defp default_workspace_allowed?(_ctx, roles, :read) do
    Enum.any?(roles, &(String.starts_with?(&1, "wally:") or String.starts_with?(&1, "iam:")))
  end

  defp default_workspace_allowed?(_ctx, roles, :operate) do
    Enum.any?(
      roles,
      &(&1 in [
          "iam:admin",
          "wally:admin",
          "wally:operator",
          "wally:release",
          "wally:runs:trigger",
          "wally:runs:approve",
          "wally:pipelines:write"
        ])
    )
  end

  defp default_workspace_allowed?(_ctx, roles, :write) do
    Enum.any?(
      roles,
      &(&1 in ["iam:admin", "wally:admin", "wally:pipelines:write", "wally:vault:manage"])
    )
  end

  defp default_workspace_allowed?(_ctx, roles, :admin) do
    Enum.any?(roles, &(&1 in ["iam:admin", "wally:admin"]))
  end

  defp scoped_workspace_allowed?(ctx, roles, ws, action, opts) do
    ws_rec = effective_workspace(ws)
    ns = non_blank(Map.get(ws_rec, :salus_zanzibar_namespace)) || "workspace"

    claim_levels =
      collect_role_claim_levels(roles, ws, ns) ++
        collect_group_and_workspace_claim_levels(ctx, roles, ws, ns, ws_rec)

    if Enum.any?(claim_levels, &level_satisfies?(&1, action)) do
      true
    else
      sub = extract_subject(ctx)

      if is_binary(sub) and sub != "" do
        object = "#{ns}:#{ws}"

        relations_for_action(action)
        |> Enum.any?(fn rel ->
          check_zanzibar_tuple(sub, object, rel, opts) or
            (ns != "workspace" and check_zanzibar_tuple(sub, "workspace:#{ws}", rel, opts))
        end)
      else
        false
      end
    end
  end

  defp relations_for_action(:admin), do: ["admin"]
  defp relations_for_action(:write), do: ["admin", "writer", "write"]
  defp relations_for_action(:operate), do: ["admin", "writer", "operator"]
  defp relations_for_action(:read), do: ["admin", "writer", "operator", "viewer"]

  defp level_satisfies?(:admin, _action), do: true
  defp level_satisfies?(:write, action), do: action in [:write, :operate, :read]
  defp level_satisfies?(:operate, action), do: action in [:operate, :read]
  defp level_satisfies?(:read, :read), do: true
  defp level_satisfies?(_, _), do: false

  defp collect_role_claim_levels(roles, ws, ns) do
    Enum.flat_map(roles, fn raw_role ->
      role = String.trim(to_string(raw_role))
      parse_workspace_claim_token(role, ws, ns)
    end)
  end

  defp collect_group_and_workspace_claim_levels(ctx, global_roles, ws, ns, ws_rec) do
    principal = map_field(ctx, :principal, "principal") || %{}
    raw_groups = map_field(principal, :groups, "groups") || []
    raw_workspaces = map_field(principal, :workspaces, "workspaces")
    configured_oidc_groups = Map.get(ws_rec, :oidc_groups) || []
    fallback_member_level = global_role_to_member_level(global_roles)

    group_levels =
      if is_list(raw_groups) do
        Enum.flat_map(raw_groups, fn raw_g ->
          g = raw_g |> to_string() |> String.trim() |> String.trim_leading("/")

          explicit = parse_workspace_claim_token(g, ws, ns)

          cond do
            explicit != [] ->
              explicit

            g in [ws, "wally:#{ws}", "wally-#{ws}", "#{ns}:#{ws}", "workspace:#{ws}"] ->
              [fallback_member_level]

            g != "" and g in configured_oidc_groups ->
              [fallback_member_level]

            true ->
              []
          end
        end)
      else
        []
      end

    ws_claim_levels =
      cond do
        is_map(raw_workspaces) ->
          case fetch_workspace_map_entry(raw_workspaces, ws) do
            rel when is_binary(rel) or is_atom(rel) ->
              case relation_to_level(to_string(rel)) do
                nil -> [fallback_member_level]
                lvl -> [lvl]
              end

            true ->
              [fallback_member_level]

            list when is_list(list) ->
              Enum.flat_map(list, fn r ->
                case relation_to_level(to_string(r)) do
                  nil -> []
                  lvl -> [lvl]
                end
              end)

            _ ->
              []
          end

        is_list(raw_workspaces) ->
          Enum.flat_map(raw_workspaces, fn item ->
            token = item |> to_string() |> String.trim()
            explicit = parse_workspace_claim_token(token, ws, ns)

            cond do
              explicit != [] -> explicit
              token == ws -> [fallback_member_level]
              true -> []
            end
          end)

        true ->
          []
      end

    group_levels ++ ws_claim_levels
  end

  defp fetch_workspace_map_entry(map, ws) when is_map(map) do
    if Map.has_key?(map, ws) do
      Map.get(map, ws)
    else
      Enum.find_value(map, fn {k, v} ->
        if to_string(k) == ws, do: v, else: nil
      end)
    end
  end

  defp parse_workspace_claim_token(token, ws, ns) when is_binary(token) do
    base =
      case String.split(token, "@", parts: 2) do
        [left, _subj] -> left
        [left] -> left
      end

    prefixes =
      Enum.uniq([
        "wally:workspace:#{ws}:",
        "wally:#{ws}:",
        "#{ns}:#{ws}#",
        "#{ns}:#{ws}:",
        "workspace:#{ws}#",
        "workspace:#{ws}:",
        "#{ws}:",
        "#{ws}#",
        "wally-#{ws}-"
      ])

    Enum.flat_map(prefixes, fn prefix ->
      if String.starts_with?(base, prefix) do
        rel = String.replace_prefix(base, prefix, "")

        case relation_to_level(rel) do
          nil -> []
          lvl -> [lvl]
        end
      else
        []
      end
    end)
  end

  defp relation_to_level(rel) when is_binary(rel) do
    case String.downcase(String.trim(rel)) do
      r when r in ["admin", "owner", "manage"] -> :admin
      r when r in ["write", "writer", "editor", "maintainer"] -> :write
      r when r in ["operate", "operator", "trigger", "approver", "release"] -> :operate
      r when r in ["read", "viewer", "member", "auditor"] -> :read
      _ -> nil
    end
  end

  defp global_role_to_member_level(roles) do
    cond do
      Enum.any?(roles, &(&1 in ["wally:pipelines:write", "wally:vault:manage"])) ->
        :write

      Enum.any?(
        roles,
        &(&1 in ["wally:operator", "wally:runs:trigger", "wally:runs:approve", "wally:release"])
      ) ->
        :operate

      true ->
        :read
    end
  end

  defp extract_roles(ctx) when is_map(ctx) do
    principal = map_field(ctx, :principal, "principal") || %{}

    direct =
      cond do
        is_list(map_field(principal, :direct_roles, "direct_roles")) ->
          map_field(principal, :direct_roles, "direct_roles")

        is_list(map_field(principal, :roles, "roles")) ->
          map_field(principal, :roles, "roles")

        is_list(map_field(ctx, :roles, "roles")) ->
          map_field(ctx, :roles, "roles")

        true ->
          []
      end

    scope_tokens =
      case map_field(principal, :scope, "scope") do
        s when is_binary(s) -> String.split(s, ~r/\s+/, trim: true)
        _ -> []
      end

    (Enum.map(direct, &to_string/1) ++ scope_tokens)
    |> Enum.uniq()
  end

  defp extract_subject(ctx) when is_map(ctx) do
    principal = map_field(ctx, :principal, "principal") || %{}

    non_blank(map_field(principal, :principal_id, "principal_id")) ||
      non_blank(map_field(principal, :sub, "sub")) ||
      non_blank(map_field(principal, :id, "id")) ||
      non_blank(map_field(principal, :email, "email"))
  end

  defp get_principal_field(ctx, str_key, atom_key) do
    case map_field(ctx, :principal, "principal") do
      p when is_map(p) -> map_field(p, atom_key, str_key)
      _ -> nil
    end
  end

  defp invoke_zanzibar_checker(checker, sub, object, relation) do
    candidates =
      if String.starts_with?(sub, "user:") do
        [sub, String.replace_prefix(sub, "user:", "")]
      else
        [sub, "user:" <> sub]
      end

    Enum.any?(candidates, fn candidate_sub ->
      safe_bool_call(fn -> checker.(candidate_sub, object, relation) end)
    end)
  end

  defp safe_bool_call(fun) do
    fun.() == true
  rescue
    _ -> false
  catch
    _, _ -> false
  end

  defp ensure_user_prefix(sub) do
    if String.starts_with?(sub, "user:") or String.contains?(sub, ":"),
      do: sub,
      else: "user:" <> sub
  end

  defp check_salus_http_zanzibar_cached(sub, object, relation, opts) do
    ensure_tables()
    env = Keyword.get(opts, :env, System.get_env())
    cfg = Keyword.get(opts, :salus_cfg) || WallyWest.Auth.Salus.config(env)

    if is_map(cfg) and Map.get(cfg, :configured?) == true and
         Map.get(cfg, :s2s_configured?) == true do
      now_ms = System.monotonic_time(:millisecond)
      cache_key = {:zanzibar_check, cfg.issuer, sub, object, relation}

      case :ets.lookup(@workspaces_ets, cache_key) do
        [{^cache_key, allowed?, expires_at}] when is_boolean(allowed?) and expires_at > now_ms ->
          allowed?

        _ ->
          allowed? = perform_salus_http_zanzibar_check(cfg, env, sub, object, relation)
          :ets.insert(@workspaces_ets, {cache_key, allowed?, now_ms + @zanzibar_cache_ttl_ms})
          allowed?
      end
    else
      false
    end
  rescue
    _ -> false
  end

  defp perform_salus_http_zanzibar_check(cfg, env, sub, object, relation) do
    token_res =
      if function_exported?(WallyWest.Auth.Salus, :issue_token, 2) do
        apply(WallyWest.Auth.Salus, :issue_token, [
          %{
            "grant_type" => "client_credentials",
            "scope" => "iam:authz:check",
            "audience" => cfg.control_plane_audience
          },
          [env: env, cfg: cfg, use_default_s2s?: true]
        ])
      else
        {:error, :unsupported}
      end

    with {:ok, %{"access_token" => bearer}} when is_binary(bearer) and bearer != "" <- token_res do
      url = String.trim_trailing(cfg.issuer, "/") <> "/authz/check"
      user_sub = ensure_user_prefix(sub)

      {ns, obj_id} =
        case String.split(object, ":", parts: 2) do
          [n, id] -> {n, id}
          [id] -> {"workspace", id}
        end

      body =
        Jason.encode!(%{
          "namespace" => ns,
          "object" => obj_id,
          "resource" => object,
          "relation" => relation,
          "subject" => user_sub,
          "principal_id" => String.replace_prefix(sub, "user:", ""),
          "tuple" => "#{object}##{relation}@#{user_sub}"
        })

      headers = [
        {~c"accept", ~c"application/json"},
        {~c"content-type", ~c"application/json"},
        {~c"authorization", String.to_charlist("Bearer " <> bearer)}
      ]

      http_opts = WallyWest.Auth.Salus.http_opts_for_url(url, 2_500, 1_500)
      req = {String.to_charlist(url), headers, ~c"application/json", body}

      case :httpc.request(:post, req, http_opts, body_format: :binary) do
        {:ok, {{_http, 200, _}, _resp_headers, resp_body}} ->
          case Jason.decode(resp_body) do
            {:ok, %{"allowed" => true}} -> true
            {:ok, %{"authorized" => true}} -> true
            {:ok, %{"decision" => "allow"}} -> true
            {:ok, %{"ok" => true, "allowed" => flag}} -> flag == true
            _ -> false
          end

        _ ->
          false
      end
    else
      _ -> false
    end
  rescue
    _ -> false
  end

  # --- Private: WFQ & Quota Internals ---

  defp slot_available?(ws, ws_id, running_counts) do
    case Map.get(ws, :max_concurrent_slots) do
      cap when is_integer(cap) and cap >= 1 ->
        running = running_count_for(running_counts, ws_id)
        running < cap

      _ ->
        true
    end
  end

  defp running_count_for(running_counts, ws_id) when is_map(running_counts) do
    val =
      cond do
        Map.has_key?(running_counts, ws_id) ->
          Map.get(running_counts, ws_id)

        ws_id == @default_workspace and Map.has_key?(running_counts, nil) ->
          Map.get(running_counts, nil)

        true ->
          Enum.find_value(running_counts, 0, fn {k, v} ->
            if normalize_workspace_id(k) == ws_id, do: v, else: nil
          end)
      end

    if is_integer(val) and val > 0, do: val, else: 0
  end

  defp lookup_effective_vtime_locked(ws_id, g_min) do
    case :ets.lookup(@vtime_ets, {:vtime, ws_id}) do
      [{{:vtime, ^ws_id}, v}] when is_number(v) -> max(v * 1.0, g_min)
      _ -> g_min
    end
  end

  defp do_advance_virtual_time_locked!(ws_id) do
    ensure_tables()
    ws = effective_workspace(ws_id)
    weight = clamp_weight(Map.get(ws, :weight))
    g_min = global_min_vtime()
    start_vtime = lookup_effective_vtime_locked(ws_id, g_min)
    cost = 100.0 / weight
    finish_vtime = start_vtime + cost

    :ets.insert(@vtime_ets, {{:__clock__, :global_min_vtime}, max(g_min, start_vtime)})
    :ets.insert(@vtime_ets, {{:vtime, ws_id}, finish_vtime})
    finish_vtime
  end

  defp clamp_weight(w) when is_integer(w) and w >= @min_weight and w <= @max_weight, do: w
  defp clamp_weight(_), do: @default_weight

  defp timestamp_sort_key(%DateTime{} = dt), do: DateTime.to_unix(dt, :microsecond)

  defp timestamp_sort_key(%NaiveDateTime{} = ndt) do
    ndt |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_unix(:microsecond)
  end

  defp timestamp_sort_key(iso) when is_binary(iso) do
    case DateTime.from_iso8601(String.trim(iso)) do
      {:ok, dt, _} -> DateTime.to_unix(dt, :microsecond)
      _ -> 0
    end
  end

  defp timestamp_sort_key(n) when is_integer(n), do: n
  defp timestamp_sort_key(_), do: 0

  # --- Private: Validation & Normalization ---

  defp default_workspace_record do
    %{
      id: @default_workspace,
      slug: @default_workspace,
      name: "Default Workspace",
      description: "Default workspace (zero-config Day 0)",
      weight: @default_weight,
      max_concurrent_slots: nil,
      monthly_minutes_quota: nil,
      used_minutes_month: 0.0,
      quota_period_ym: current_ym(),
      allow_hotfix_over_quota: false,
      runner_policy: "shared",
      salus_zanzibar_namespace: "workspace",
      oidc_groups: [],
      inserted_at: "1970-01-01T00:00:00Z",
      updated_at: "1970-01-01T00:00:00Z"
    }
  end

  defp new_workspace_template(slug, now_iso) do
    %{
      id: slug,
      slug: slug,
      name: slug,
      description: nil,
      weight: @default_weight,
      max_concurrent_slots: nil,
      monthly_minutes_quota: nil,
      used_minutes_month: 0.0,
      quota_period_ym: current_ym(),
      allow_hotfix_over_quota: false,
      runner_policy: "shared",
      salus_zanzibar_namespace: "workspace",
      oidc_groups: [],
      inserted_at: now_iso,
      updated_at: now_iso
    }
  end

  defp effective_workspace(ws_id) do
    case get_workspace(ws_id) do
      ws when is_map(ws) -> ws
      nil -> new_workspace_template(ws_id, "1970-01-01T00:00:00Z")
    end
  end

  defp lookup_raw_workspace(slug) do
    case :ets.lookup(@workspaces_ets, {:ws, slug}) do
      [{{:ws, ^slug}, ws}] when is_map(ws) ->
        ws

      _ ->
        if slug == @default_workspace, do: default_workspace_record(), else: nil
    end
  end

  defp apply_period_rollover(ws, ym) when is_map(ws) do
    if Map.get(ws, :quota_period_ym) == ym do
      ws
    else
      ws
      |> Map.put(:used_minutes_month, 0.0)
      |> Map.put(:quota_period_ym, ym)
    end
  end

  defp merge_and_validate_workspace(base, attrs, now_iso) do
    with {:ok, name} <- parse_name(attrs, base.name),
         {:ok, description} <- parse_description(attrs, base.description),
         {:ok, weight} <- parse_weight(attrs, base.weight),
         {:ok, max_slots} <- parse_max_slots(attrs, base.max_concurrent_slots),
         {:ok, quota} <- parse_monthly_quota(attrs, base.monthly_minutes_quota),
         {:ok, used_minutes} <- parse_used_minutes(attrs, base.used_minutes_month),
         {:ok, allow_hotfix} <-
           parse_bool_attr(
             attrs,
             "allow_hotfix_over_quota",
             :allow_hotfix_over_quota,
             base.allow_hotfix_over_quota
           ),
         {:ok, runner_policy} <- parse_runner_policy(attrs, base.runner_policy),
         {:ok, zanzibar_ns} <- parse_zanzibar_ns(attrs, base.salus_zanzibar_namespace),
         {:ok, oidc_groups} <- parse_oidc_groups(attrs, base.oidc_groups) do
      {:ok,
       %{
         base
         | name: name,
           description: description,
           weight: weight,
           max_concurrent_slots: max_slots,
           monthly_minutes_quota: quota,
           used_minutes_month: used_minutes,
           quota_period_ym: current_ym(),
           allow_hotfix_over_quota: allow_hotfix,
           runner_policy: runner_policy,
           salus_zanzibar_namespace: zanzibar_ns,
           oidc_groups: oidc_groups,
           updated_at: now_iso
       }}
    end
  end

  defp parse_name(attrs, default) do
    if has_attr?(attrs, "name", :name) do
      case opt_val(attrs, "name", :name) do
        s when is_binary(s) ->
          trimmed = String.trim(s)

          if trimmed != "" and String.length(trimmed) <= 120 do
            {:ok, trimmed}
          else
            {:error, :invalid_workspace_name}
          end

        _ ->
          {:error, :invalid_workspace_name}
      end
    else
      {:ok, default}
    end
  end

  defp parse_description(attrs, default) do
    if has_attr?(attrs, "description", :description) do
      case opt_val(attrs, "description", :description) do
        nil ->
          {:ok, nil}

        s when is_binary(s) ->
          trimmed = String.trim(s)

          if String.length(trimmed) <= 500 do
            {:ok, if(trimmed == "", do: nil, else: trimmed)}
          else
            {:error, :invalid_workspace_description}
          end

        _ ->
          {:error, :invalid_workspace_description}
      end
    else
      {:ok, default}
    end
  end

  defp parse_weight(attrs, default) do
    if has_attr?(attrs, "weight", :weight) do
      case opt_val(attrs, "weight", :weight) do
        w when is_integer(w) and w >= @min_weight and w <= @max_weight ->
          {:ok, w}

        _ ->
          {:error, :invalid_weight}
      end
    else
      {:ok, default}
    end
  end

  defp parse_max_slots(attrs, default) do
    if has_attr?(attrs, "max_concurrent_slots", :max_concurrent_slots) do
      case opt_val(attrs, "max_concurrent_slots", :max_concurrent_slots) do
        nil ->
          {:ok, nil}

        n when is_integer(n) and n >= 1 and n <= @max_slots_cap ->
          {:ok, n}

        _ ->
          {:error, :invalid_max_concurrent_slots}
      end
    else
      {:ok, default}
    end
  end

  defp parse_monthly_quota(attrs, default) do
    if has_attr?(attrs, "monthly_minutes_quota", :monthly_minutes_quota) do
      case opt_val(attrs, "monthly_minutes_quota", :monthly_minutes_quota) do
        nil ->
          {:ok, nil}

        n when is_number(n) and n > 0 ->
          {:ok, n * 1.0}

        _ ->
          {:error, :invalid_monthly_minutes_quota}
      end
    else
      {:ok, default}
    end
  end

  defp parse_used_minutes(attrs, default) do
    cond do
      opt_val(attrs, "reset_quota_usage", :reset_quota_usage) == true ->
        {:ok, 0.0}

      has_attr?(attrs, "used_minutes_month", :used_minutes_month) ->
        case opt_val(attrs, "used_minutes_month", :used_minutes_month) do
          n when is_number(n) and n >= 0 -> {:ok, n * 1.0}
          _ -> {:error, :invalid_used_minutes_month}
        end

      true ->
        {:ok, default}
    end
  end

  defp parse_bool_attr(attrs, str_key, atom_key, default) do
    if has_attr?(attrs, str_key, atom_key) do
      case opt_val(attrs, str_key, atom_key) do
        b when is_boolean(b) -> {:ok, b}
        _ -> {:error, :invalid_workspace}
      end
    else
      {:ok, default}
    end
  end

  defp parse_runner_policy(attrs, default) do
    if has_attr?(attrs, "runner_policy", :runner_policy) do
      case opt_val(attrs, "runner_policy", :runner_policy) do
        p when is_binary(p) ->
          clean = String.downcase(String.trim(p))

          if clean in @allowed_runner_policies,
            do: {:ok, clean},
            else: {:error, :invalid_runner_policy}

        _ ->
          {:error, :invalid_runner_policy}
      end
    else
      {:ok, default}
    end
  end

  defp parse_zanzibar_ns(attrs, default) do
    if has_attr?(attrs, "salus_zanzibar_namespace", :salus_zanzibar_namespace) do
      case opt_val(attrs, "salus_zanzibar_namespace", :salus_zanzibar_namespace) do
        s when is_binary(s) ->
          clean = String.trim(s)

          if Regex.match?(~r/\A[a-z][a-z0-9_]{0,31}\z/, clean) do
            {:ok, clean}
          else
            {:error, :invalid_zanzibar_namespace}
          end

        _ ->
          {:error, :invalid_zanzibar_namespace}
      end
    else
      {:ok, default}
    end
  end

  defp parse_oidc_groups(attrs, default) do
    if has_attr?(attrs, "oidc_groups", :oidc_groups) do
      case opt_val(attrs, "oidc_groups", :oidc_groups) do
        list when is_list(list) ->
          if Enum.all?(list, &is_binary/1) do
            cleaned =
              list
              |> Enum.map(&(String.trim(&1) |> String.trim_leading("/")))
              |> Enum.reject(&(&1 == ""))
              |> Enum.uniq()

            {:ok, cleaned}
          else
            {:error, :invalid_oidc_groups}
          end

        _ ->
          {:error, :invalid_oidc_groups}
      end
    else
      {:ok, default}
    end
  end

  # --- Private: Dual-Mode Storage & ETS ---

  defp ensure_tables do
    ensure_named_ets(@workspaces_ets)
    ensure_named_ets(@vtime_ets)
    :ok
  end

  defp ensure_named_ets(name) do
    case :ets.whereis(name) do
      :undefined ->
        try do
          :ets.new(name, [
            :named_table,
            :public,
            :set,
            read_concurrency: true,
            write_concurrency: true
          ])
        rescue
          ArgumentError -> name
        end

      _tid ->
        name
    end
  end

  defp active_storage_tag do
    if WallyWest.Storage.postgres?() do
      {:postgres, @kv_registry_key}
    else
      {:dets, workspaces_path()}
    end
  end

  defp ensure_loaded do
    ensure_tables()
    tag = active_storage_tag()

    case :ets.lookup(@workspaces_ets, {:__meta__, :storage_tag}) do
      [{{:__meta__, :storage_tag}, ^tag}] ->
        :ok

      _ ->
        with_mutation_lock(fn ->
          case :ets.lookup(@workspaces_ets, {:__meta__, :storage_tag}) do
            [{{:__meta__, :storage_tag}, ^tag}] ->
              :ok

            _ ->
              loaded = read_registry_from_storage()
              populate_ets_registry(tag, loaded)
          end
        end)
    end
  end

  defp populate_ets_registry(tag, loaded_map) when is_map(loaded_map) do
    default_rec =
      case Map.get(loaded_map, @default_workspace) do
        persisted when is_map(persisted) -> Map.merge(default_workspace_record(), persisted)
        _ -> default_workspace_record()
      end

    merged = Map.put(loaded_map, @default_workspace, default_rec)

    existing_ws_keys =
      @workspaces_ets
      |> :ets.tab2list()
      |> Enum.flat_map(fn
        {{:ws, slug}, _} -> [slug]
        _ -> []
      end)

    Enum.each(existing_ws_keys -- Map.keys(merged), fn stale_slug ->
      :ets.delete(@workspaces_ets, {:ws, stale_slug})
    end)

    Enum.each(merged, fn {slug, ws} ->
      :ets.insert(@workspaces_ets, {{:ws, slug}, ws})
    end)

    :ets.insert(@workspaces_ets, {{:__meta__, :storage_tag}, tag})
    :ok
  end

  defp persist_current_ets_registry! do
    workspaces =
      @workspaces_ets
      |> :ets.tab2list()
      |> Enum.flat_map(fn
        {{:ws, _slug}, ws} when is_map(ws) -> [ws]
        _ -> []
      end)
      |> Enum.sort_by(& &1.slug)

    encoded =
      Jason.encode!(%{
        "schema_version" => 1,
        "workspaces" => workspaces
      })

    if WallyWest.Storage.postgres?() do
      :ok = WallyWest.Storage.Postgres.put_system_kv(@kv_registry_key, encoded)
    else
      write_atomic_0600!(workspaces_path(), encoded)
    end

    :ets.insert(@workspaces_ets, {{:__meta__, :storage_tag}, active_storage_tag()})
    :ok
  end

  defp write_atomic_0600!(file_path, encoded) when is_binary(file_path) and is_binary(encoded) do
    :ok = File.mkdir_p(Path.dirname(file_path))
    tmp = "#{file_path}.tmp.#{System.unique_integer([:positive])}"
    :ok = File.write(tmp, encoded)
    _ = File.chmod(tmp, 0o600)
    :ok = File.rename(tmp, file_path)
    _ = File.chmod(file_path, 0o600)
    :ok
  end

  defp read_registry_from_storage do
    raw =
      if WallyWest.Storage.postgres?() do
        try do
          case WallyWest.Storage.Postgres.get_system_kv(@kv_registry_key) do
            {:ok, bin} when is_binary(bin) -> bin
            bin when is_binary(bin) -> bin
            _ -> nil
          end
        rescue
          _ -> nil
        end
      else
        case File.read(workspaces_path()) do
          {:ok, bin} -> bin
          _ -> nil
        end
      end

    decode_persisted_workspaces(raw)
  end

  defp decode_persisted_workspaces(raw) when is_binary(raw) and raw != "" do
    case Jason.decode(raw) do
      {:ok, %{"workspaces" => list}} when is_list(list) ->
        hydrate_workspace_list(list)

      {:ok, list} when is_list(list) ->
        hydrate_workspace_list(list)

      _ ->
        %{}
    end
  rescue
    _ -> %{}
  end

  defp decode_persisted_workspaces(_), do: %{}

  defp hydrate_workspace_list(list) do
    Enum.reduce(list, %{}, fn item, acc ->
      with true <- is_map(item),
           raw_slug <- opt_val(item, "slug", :slug) || opt_val(item, "id", :id),
           {:ok, slug} <- validate_workspace_id(raw_slug) do
        now_iso = opt_val(item, "updated_at", :updated_at) || "1970-01-01T00:00:00Z"

        base =
          if slug == @default_workspace do
            default_workspace_record()
          else
            new_workspace_template(slug, opt_val(item, "inserted_at", :inserted_at) || now_iso)
          end

        quota_ym = opt_val(item, "quota_period_ym", :quota_period_ym) || current_ym()

        case merge_and_validate_workspace(base, item, now_iso) do
          {:ok, hydrated} ->
            hydrated =
              hydrated
              |> Map.put(:quota_period_ym, quota_ym)
              |> Map.put(
                :inserted_at,
                opt_val(item, "inserted_at", :inserted_at) || base.inserted_at
              )
              |> Map.put(:updated_at, now_iso)

            Map.put(acc, slug, hydrated)

          _ ->
            acc
        end
      else
        _ -> acc
      end
    end)
  end

  defp broadcast_invalidation do
    if Code.ensure_loaded?(WallyWest.PubSub) and
         function_exported?(WallyWest.PubSub, :broadcast_invalidation, 1) do
      _ = WallyWest.PubSub.broadcast_invalidation(:workspaces)
    end

    :ok
  end

  defp record_audit(actor, action, slug, before_map, after_map) do
    if Code.ensure_loaded?(WallyWest.Audit) and
         function_exported?(WallyWest.Audit, :record, 6) do
      before_hash = WallyWest.Audit.public_hash(before_map)
      after_hash = WallyWest.Audit.public_hash(after_map)
      _ = WallyWest.Audit.record(actor, action, "workspace", slug, before_hash, after_hash)
    end

    :ok
  end

  defp with_mutation_lock(fun) when is_function(fun, 0) do
    :global.trans({{__MODULE__, :mutate}, node()}, fun, [node()])
  end

  defp with_vtime_lock(fun) when is_function(fun, 0) do
    :global.trans({{__MODULE__, :vtime}, node()}, fun, [node()])
  end

  # --- Generic Map Helpers ---

  defp has_attr?(map, str_key, atom_key) when is_map(map) do
    Map.has_key?(map, str_key) or Map.has_key?(map, atom_key)
  end

  defp opt_val(map, str_key, atom_key) when is_map(map) do
    cond do
      Map.has_key?(map, str_key) -> Map.get(map, str_key)
      Map.has_key?(map, atom_key) -> Map.get(map, atom_key)
      true -> nil
    end
  end

  defp map_field(map, atom_key, str_key) when is_map(map) do
    cond do
      Map.has_key?(map, atom_key) -> Map.get(map, atom_key)
      Map.has_key?(map, str_key) -> Map.get(map, str_key)
      true -> nil
    end
  end

  defp map_field(_, _, _), do: nil

  defp non_blank(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp non_blank(_), do: nil

  defp to_string_or_nil(nil), do: nil
  defp to_string_or_nil(v) when is_binary(v), do: v
  defp to_string_or_nil(v) when is_atom(v), do: Atom.to_string(v)
  defp to_string_or_nil(v), do: to_string(v)
end
