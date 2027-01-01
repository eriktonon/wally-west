defmodule WallyWest.Environments do
  @moduledoc """
  Ambientes Protegidos de Deploy (`staging`, `production`, `eu-prod`) escopados por
  `{workspace_id, slug}` com:
    * Restrição declarativa de branches/tags permitidas (`allowed_branches` via globs `main`, `release/*`, `v*`).
    * Janelas de congelamento (`locked`, `freeze_until` ISO-8601, `freeze_reason`).
    * Cooldown pós-deploy (`cooldown_seconds`).
    * Enriquecimento automático de gate de aprovação manual com Segregação de Funções estrita
      (`require_approval`, `required_roles`, `forbid_trigger_author: true`).
    * Ledger auditável dos últimos `50` deployments (`active_deployment`, `deployments`,
      `previous_revision` / `rollback_revision` apontando sempre para o último deploy `succeeded`).

  Persistência dual sincronizada com cache ETS `:public` (`:wally_environments_ets`):
    * `:dets` — `<data_dir()>/environments.json` (escrita atômica `0600`).
    * `:postgres` — `wally_system_kv["environments:registry_v1"]` com invalidação via `WallyWest.PubSub`.
  """

  @environments_ets :wally_environments_ets
  @kv_registry_key "environments:registry_v1"
  @slug_regex ~r/\A[a-z0-9][a-z0-9._-]{0,63}\z/
  @max_deployments_history 50
  @default_gate_timeout_seconds 86_400

  # --- Storage Paths & Lifecycle ---

  @spec data_dir() :: String.t()
  def data_dir do
    WallyWest.Workspaces.data_dir()
  end

  @spec environments_path() :: String.t()
  def environments_path do
    case Application.get_env(:wally_west, :environments_path) do
      custom when is_binary(custom) and custom != "" ->
        custom

      _ ->
        Path.join(data_dir(), "environments.json")
    end
  end

  @spec validate_slug(term()) :: {:ok, String.t()} | {:error, :invalid_environment}
  def validate_slug(raw) when is_binary(raw) do
    trimmed = String.trim(raw)

    if Regex.match?(@slug_regex, trimmed) do
      {:ok, trimmed}
    else
      {:error, :invalid_environment}
    end
  end

  def validate_slug(_), do: {:error, :invalid_environment}

  @spec reload_from_storage() :: :ok
  def reload_from_storage do
    ensure_table()
    tag = active_storage_tag()
    loaded = read_registry_from_storage()
    populate_ets_registry(tag, loaded)
    :ok
  end

  @spec reset_for_test!() :: :ok
  def reset_for_test! do
    with_mutation_lock(fn ->
      ensure_table()

      if WallyWest.Storage.postgres?() do
        try do
          WallyWest.Storage.Postgres.delete_system_kv(@kv_registry_key)
        rescue
          _ -> :ok
        end
      else
        _ = File.rm(environments_path())
      end

      :ets.delete_all_objects(@environments_ets)
      :ets.insert(@environments_ets, {{:__meta__, :storage_tag}, active_storage_tag()})
      broadcast_invalidation()
      :ok
    end)
  end

  @doc false
  def reset, do: reset_for_test!()

  # --- CRUD Operations ---

  @spec list_environments(term()) :: [map()]
  def list_environments(workspace_id \\ "default") do
    ensure_loaded()
    ws_id = WallyWest.Workspaces.normalize_workspace_id(workspace_id)

    @environments_ets
    |> :ets.tab2list()
    |> Enum.flat_map(fn
      {{:env, ^ws_id, _slug}, env} when is_map(env) -> [env]
      _ -> []
    end)
    |> Enum.sort_by(& &1.slug)
  end

  @spec get_environment(term(), term()) :: map() | nil
  def get_environment(workspace_id, slug) when is_binary(slug) do
    ensure_loaded()
    ws_id = WallyWest.Workspaces.normalize_workspace_id(workspace_id)
    clean_slug = String.trim(slug)

    if clean_slug == "" do
      nil
    else
      case :ets.lookup(@environments_ets, {:env, ws_id, clean_slug}) do
        [{{:env, ^ws_id, ^clean_slug}, env}] when is_map(env) -> env
        _ -> nil
      end
    end
  end

  def get_environment(_, _), do: nil

  @spec fetch_environment(term(), term()) :: {:ok, map()} | {:error, :not_found}
  def fetch_environment(workspace_id, slug) do
    case get_environment(workspace_id, slug) do
      env when is_map(env) -> {:ok, env}
      nil -> {:error, :not_found}
    end
  end

  @spec upsert_environment(term(), map(), term()) :: {:ok, map()} | {:error, atom()}
  def upsert_environment(workspace_id, attrs, actor \\ "system")

  def upsert_environment(workspace_id, attrs, actor)
      when is_map(attrs) and not is_struct(attrs) do
    raw_ws = WallyWest.Workspaces.normalize_workspace_id(workspace_id)
    raw_slug = opt_val(attrs, "slug", :slug) || opt_val(attrs, "id", :id)

    with {:ok, ws_id} <- WallyWest.Workspaces.validate_workspace_id(raw_ws),
         {:ok, slug} <- validate_slug(raw_slug) do
      with_mutation_lock(fn ->
        ensure_loaded()
        now_iso = DateTime.utc_now() |> DateTime.to_iso8601()

        existing =
          case :ets.lookup(@environments_ets, {:env, ws_id, slug}) do
            [{{:env, ^ws_id, ^slug}, env}] when is_map(env) -> env
            _ -> nil
          end

        base = existing || new_environment_template(ws_id, slug, now_iso)

        with {:ok, merged} <- merge_and_validate_environment(base, attrs, now_iso) do
          :ets.insert(@environments_ets, {{:env, ws_id, slug}, merged})
          :ok = persist_current_ets_registry!()

          action_name = if existing, do: "environment.update", else: "environment.create"
          record_audit(actor, action_name, "#{ws_id}/#{slug}", existing, merged)
          broadcast_invalidation()
          {:ok, merged}
        end
      end)
    end
  end

  def upsert_environment(_, _, _), do: {:error, :invalid_environment}

  @spec delete_environment(term(), term(), term()) :: {:ok, map()} | {:error, atom()}
  def delete_environment(workspace_id, slug, actor \\ "system")

  def delete_environment(workspace_id, slug, actor) when is_binary(slug) do
    ws_id = WallyWest.Workspaces.normalize_workspace_id(workspace_id)
    clean_slug = String.trim(slug)

    if clean_slug == "" do
      {:error, :not_found}
    else
      with_mutation_lock(fn ->
        ensure_loaded()

        case :ets.lookup(@environments_ets, {:env, ws_id, clean_slug}) do
          [{{:env, ^ws_id, ^clean_slug}, existing}] ->
            :ets.delete(@environments_ets, {:env, ws_id, clean_slug})
            :ok = persist_current_ets_registry!()
            record_audit(actor, "environment.delete", "#{ws_id}/#{clean_slug}", existing, nil)
            broadcast_invalidation()
            {:ok, %{deleted: true, workspace_id: ws_id, slug: clean_slug}}

          _ ->
            {:error, :not_found}
        end
      end)
    end
  end

  def delete_environment(_, _, _), do: {:error, :not_found}

  # --- Step Gate Evaluation & Deployment Ledger ---

  @doc """
  Avalia políticas de proteção de ambiente para um `step` antes de seu enfileiramento/execução:
    1. Se `step.environment` for `nil` ou não estiver cadastrado em `Environments` -> `{:ok, step}`.
    2. Se `locked == true` ou `freeze_until > now` -> `{:deny, :environment_frozen, reason}`.
    3. Se `allowed_branches != []` e a branch/tag do `trigger` não casar com nenhum glob ->
       `{:deny, :environment_branch_forbidden, "ENVIRONMENT_BRANCH_FORBIDDEN"}`.
    4. Se `cooldown_seconds > 0` e último deploy `succeeded` ocorreu há menos de `cooldown_seconds` ->
       `{:deny, :environment_cooldown_active, "ENVIRONMENT_COOLDOWN_ACTIVE"}`.
    5. Se `require_approval == true`: enriquece `step` com política `approval` restritiva (`SoD`).
  """
  @spec evaluate_step_gate(term(), map(), map() | nil, DateTime.t() | String.t()) ::
          {:ok, map()}
          | {:deny, :environment_frozen, String.t()}
          | {:deny, :environment_branch_forbidden, String.t()}
          | {:deny, :environment_cooldown_active, String.t()}
  def evaluate_step_gate(workspace_id, step, trigger, now \\ DateTime.utc_now())

  def evaluate_step_gate(workspace_id, step, trigger, now) when is_map(step) do
    ws_id = WallyWest.Workspaces.normalize_workspace_id(workspace_id)
    now_dt = coerce_datetime(now)

    case extract_step_environment_slug(step) do
      nil ->
        {:ok, step}

      env_slug ->
        case get_environment(ws_id, env_slug) do
          nil ->
            {:ok, step}

          env ->
            cond do
              frozen?(env, now_dt) ->
                {:deny, :environment_frozen, non_blank(env.freeze_reason) || "ENVIRONMENT_FROZEN"}

              not branch_allowed?(env.allowed_branches, trigger) ->
                {:deny, :environment_branch_forbidden, "ENVIRONMENT_BRANCH_FORBIDDEN"}

              cooldown_active?(env, now_dt) ->
                {:deny, :environment_cooldown_active, "ENVIRONMENT_COOLDOWN_ACTIVE"}

              env.require_approval == true ->
                {:ok, enrich_step_approval(step, env)}

              true ->
                {:ok, step}
            end
        end
    end
  end

  def evaluate_step_gate(_workspace_id, step, _trigger, _now), do: {:ok, step}

  @doc """
  Registra um deployment no ledger do ambiente (`deployments`, máx. `50` entradas)
  e atualiza `active_deployment`, preservando `previous_revision` e `rollback_revision`
  apontando para o último `revision` com `status == "succeeded"`.
  """
  @spec record_deployment(
          term(),
          term(),
          map() | nil,
          map() | nil,
          term(),
          DateTime.t() | String.t()
        ) ::
          {:ok, map() | nil} | {:error, atom()}
  def record_deployment(
        workspace_id,
        env_slug,
        job,
        trigger,
        status,
        now \\ DateTime.utc_now()
      )

  def record_deployment(workspace_id, env_slug, job, trigger, status, now)
      when is_binary(env_slug) do
    ws_id = WallyWest.Workspaces.normalize_workspace_id(workspace_id)
    clean_slug = String.trim(env_slug)
    now_dt = coerce_datetime(now)
    now_iso = DateTime.to_iso8601(now_dt)
    status_str = status |> to_string() |> String.trim()

    with_mutation_lock(fn ->
      ensure_loaded()

      case :ets.lookup(@environments_ets, {:env, ws_id, clean_slug}) do
        [{{:env, ^ws_id, ^clean_slug}, env}] when is_map(env) ->
          job_id = extract_id(job, :id, "id") || extract_id(job, :job_id, "job_id")

          trigger_id =
            extract_id(trigger, :id, "id") || extract_id(job, :trigger_id, "trigger_id")

          pipeline_id =
            extract_id(job, :pipeline_id, "pipeline_id") ||
              extract_id(trigger, :pipeline_id, "pipeline_id")

          revision =
            non_blank(map_field(trigger, :revision, "revision")) ||
              non_blank(map_field(job, :revision, "revision"))

          branch = extract_primary_branch(trigger) || revision

          deployed_by =
            extract_actor_label(
              map_field(trigger, :triggered_by, "triggered_by") ||
                map_field(job, :deployed_by, "deployed_by")
            )

          approved_by = extract_actor_label(map_field(job, :approved_by, "approved_by"))

          existing_history = Map.get(env, :deployments) || []

          {prior_entry, history_without_same_job} =
            pop_existing_job_deployment(existing_history, job_id)

          prev_succeeded_rev =
            find_last_succeeded_revision(history_without_same_job, revision, status_str)

          deployment_id =
            (prior_entry && Map.get(prior_entry, :deployment_id)) ||
              "dep_" <> WallyWest.Ids.new()

          entry = %{
            deployment_id: deployment_id,
            workspace_id: ws_id,
            environment: clean_slug,
            trigger_id: trigger_id,
            job_id: job_id,
            pipeline_id: pipeline_id,
            revision: revision,
            branch: branch,
            status: status_str,
            deployed_by: deployed_by,
            approved_by: approved_by,
            previous_revision: prev_succeeded_rev,
            rollback_revision: prev_succeeded_rev,
            deployed_at: now_iso
          }

          next_deployments =
            [entry | history_without_same_job]
            |> Enum.take(@max_deployments_history)

          active_rollback_rev =
            if status_str == "succeeded" do
              prev_succeeded_rev
            else
              find_any_last_succeeded_revision(history_without_same_job)
            end

          next_active =
            entry
            |> Map.put(:rollback_revision, active_rollback_rev)
            |> Map.put(:previous_revision, prev_succeeded_rev)

          updated =
            env
            |> Map.put(:active_deployment, next_active)
            |> Map.put(:rollback_revision, active_rollback_rev)
            |> Map.put(:deployments, next_deployments)
            |> Map.put(:updated_at, now_iso)

          :ets.insert(@environments_ets, {{:env, ws_id, clean_slug}, updated})
          :ok = persist_current_ets_registry!()
          broadcast_invalidation()
          {:ok, updated}

        _ ->
          {:ok, nil}
      end
    end)
  end

  def record_deployment(_, _, _, _, _, _), do: {:error, :invalid_environment}

  # --- Private: Gate Evaluation Helpers ---

  defp extract_step_environment_slug(step) when is_map(step) do
    case map_field(step, :environment, "environment") do
      s when is_binary(s) ->
        non_blank(s)

      m when is_map(m) ->
        non_blank(map_field(m, :slug, "slug")) || non_blank(map_field(m, :name, "name"))

      _ ->
        nil
    end
  end

  defp frozen?(env, %DateTime{} = now_dt) do
    cond do
      Map.get(env, :locked) == true ->
        true

      is_binary(Map.get(env, :freeze_until)) ->
        case DateTime.from_iso8601(env.freeze_until) do
          {:ok, freeze_dt, _} -> DateTime.compare(freeze_dt, now_dt) == :gt
          _ -> false
        end

      true ->
        false
    end
  end

  defp branch_allowed?(allowed_branches, _trigger)
       when not is_list(allowed_branches) or allowed_branches == [],
       do: true

  defp branch_allowed?(allowed_branches, trigger) do
    candidates = extract_trigger_refs(trigger)

    if candidates == [] do
      false
    else
      Enum.any?(candidates, fn ref_val ->
        Enum.any?(allowed_branches, &WallyWest.Scm.glob_match?(&1, ref_val))
      end)
    end
  end

  defp extract_trigger_refs(trigger) when is_map(trigger) do
    env_map =
      case map_field(trigger, :env, "env") do
        m when is_map(m) -> m
        _ -> %{}
      end

    [
      map_field(trigger, :branch, "branch"),
      map_field(trigger, :tag, "tag"),
      map_field(trigger, :ref, "ref"),
      map_field(env_map, :WALLY_BRANCH, "WALLY_BRANCH"),
      map_field(env_map, :WALLY_TAG, "WALLY_TAG"),
      map_field(trigger, :revision, "revision")
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&clean_git_ref/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp extract_trigger_refs(_), do: []

  defp extract_primary_branch(trigger) when is_map(trigger) do
    extract_trigger_refs(trigger) |> List.first()
  end

  defp extract_primary_branch(_), do: nil

  defp clean_git_ref(ref) when is_binary(ref) do
    ref
    |> String.trim()
    |> String.replace_prefix("refs/heads/", "")
    |> String.replace_prefix("refs/tags/", "")
  end

  defp cooldown_active?(%{cooldown_seconds: cooldown} = env, %DateTime{} = now_dt)
       when is_integer(cooldown) and cooldown > 0 do
    case latest_succeeded_deployment_time(Map.get(env, :deployments) || []) do
      %DateTime{} = last_dt ->
        DateTime.diff(now_dt, last_dt, :second) < cooldown

      nil ->
        false
    end
  end

  defp cooldown_active?(_env, _now_dt), do: false

  defp latest_succeeded_deployment_time(deployments) when is_list(deployments) do
    Enum.find_value(deployments, fn dep ->
      status = map_field(dep, :status, "status")

      raw_ts =
        map_field(dep, :deployed_at, "deployed_at") || map_field(dep, :recorded_at, "recorded_at")

      if status == "succeeded" and is_binary(raw_ts) do
        case DateTime.from_iso8601(raw_ts) do
          {:ok, dt, _} -> dt
          _ -> nil
        end
      else
        nil
      end
    end)
  end

  defp enrich_step_approval(step, env) do
    existing = map_field(step, :approval, "approval")

    {existing_forbid?, existing_roles, existing_timeout_s} =
      parse_existing_step_approval(existing)

    merged_forbid? = existing_forbid? or Map.get(env, :forbid_trigger_author, true) == true
    env_roles = Map.get(env, :required_roles) || []
    merged_roles = merge_restrictive_roles(existing_roles, env_roles)

    merged_timeout_s =
      case existing_timeout_s do
        s when is_integer(s) and s > 0 -> min(s, @default_gate_timeout_seconds)
        _ -> @default_gate_timeout_seconds
      end

    merged_timeout_min = max(div(merged_timeout_s + 59, 60), 1)

    approval_obj = %{
      required: true,
      forbid_trigger_author: merged_forbid?,
      roles: merged_roles,
      timeout_seconds: merged_timeout_s,
      timeout_minutes: merged_timeout_min
    }

    if string_keyed_step?(step) do
      Map.put(step, "approval", WallyWest.Contract.to_json(approval_obj))
    else
      Map.put(step, :approval, approval_obj)
    end
  end

  defp parse_existing_step_approval(approval) when is_map(approval) and not is_struct(approval) do
    forbid? = map_field(approval, :forbid_trigger_author, "forbid_trigger_author") == true

    roles =
      case map_field(approval, :roles, "roles") do
        list when is_list(list) ->
          list |> Enum.map(&to_string/1) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

        _ ->
          []
      end

    timeout_s =
      cond do
        is_integer(map_field(approval, :timeout_seconds, "timeout_seconds")) and
            map_field(approval, :timeout_seconds, "timeout_seconds") > 0 ->
          map_field(approval, :timeout_seconds, "timeout_seconds")

        is_integer(map_field(approval, :timeout_minutes, "timeout_minutes")) and
            map_field(approval, :timeout_minutes, "timeout_minutes") > 0 ->
          map_field(approval, :timeout_minutes, "timeout_minutes") * 60

        true ->
          nil
      end

    {forbid?, roles, timeout_s}
  end

  defp parse_existing_step_approval(_), do: {false, [], nil}

  # Never weaken a non-empty `env_roles` allowlist into `[]` (which `WallyWest.Gate` treats as unrestricted!).
  defp merge_restrictive_roles([], env_roles), do: env_roles
  defp merge_restrictive_roles(step_roles, []), do: step_roles

  defp merge_restrictive_roles(step_roles, env_roles) do
    intersection = Enum.filter(env_roles, &(&1 in step_roles))
    if intersection != [], do: intersection, else: env_roles
  end

  defp string_keyed_step?(step) do
    not Map.has_key?(step, :key) and not Map.has_key?(step, :environment) and
      (Map.has_key?(step, "key") or Map.has_key?(step, "environment"))
  end

  # --- Private: Deployment Ledger Helpers ---

  defp pop_existing_job_deployment(history, job_id)
       when is_list(history) and is_binary(job_id) and job_id != "" do
    case Enum.split_with(history, &(map_field(&1, :job_id, "job_id") == job_id)) do
      {[found | _], rest} -> {found, rest}
      {[], rest} -> {nil, rest}
    end
  end

  defp pop_existing_job_deployment(history, _job_id), do: {nil, history}

  defp find_last_succeeded_revision(history, current_rev, "succeeded") when is_list(history) do
    distinct =
      Enum.find_value(history, fn dep ->
        rev = non_blank(map_field(dep, :revision, "revision"))

        if map_field(dep, :status, "status") == "succeeded" and is_binary(rev) and
             rev != current_rev do
          rev
        else
          nil
        end
      end)

    distinct || find_any_last_succeeded_revision(history)
  end

  defp find_last_succeeded_revision(history, _current_rev, _other_status) do
    find_any_last_succeeded_revision(history)
  end

  defp find_any_last_succeeded_revision(history) when is_list(history) do
    Enum.find_value(history, fn dep ->
      rev = non_blank(map_field(dep, :revision, "revision"))
      if map_field(dep, :status, "status") == "succeeded" and is_binary(rev), do: rev, else: nil
    end)
  end

  defp extract_id(map, atom_key, str_key) when is_map(map) do
    non_blank(to_string_or_nil(map_field(map, atom_key, str_key)))
  end

  defp extract_id(_, _, _), do: nil

  defp extract_actor_label(nil), do: nil
  defp extract_actor_label(s) when is_binary(s), do: non_blank(s)

  defp extract_actor_label(m) when is_map(m) do
    non_blank(map_field(m, :email, "email")) ||
      non_blank(map_field(m, :principal_id, "principal_id")) ||
      non_blank(map_field(m, :id, "id")) ||
      non_blank(map_field(m, :display_name, "display_name"))
  end

  defp extract_actor_label(other), do: non_blank(to_string(other))

  # --- Private: Validation & Normalization ---

  defp new_environment_template(ws_id, slug, now_iso) do
    %{
      workspace_id: ws_id,
      slug: slug,
      name: slug,
      allowed_branches: [],
      require_approval: slug == "production",
      required_roles: [],
      forbid_trigger_author: true,
      locked: false,
      freeze_until: nil,
      freeze_reason: nil,
      cooldown_seconds: 0,
      active_deployment: nil,
      rollback_revision: nil,
      deployments: [],
      inserted_at: now_iso,
      updated_at: now_iso
    }
  end

  defp merge_and_validate_environment(base, attrs, now_iso) do
    with {:ok, name} <- parse_name(attrs, base.name),
         {:ok, allowed_branches} <-
           parse_string_list(
             attrs,
             "allowed_branches",
             :allowed_branches,
             base.allowed_branches,
             :invalid_allowed_branches
           ),
         {:ok, require_approval} <-
           parse_bool(attrs, "require_approval", :require_approval, base.require_approval),
         {:ok, required_roles} <-
           parse_string_list(
             attrs,
             "required_roles",
             :required_roles,
             base.required_roles,
             :invalid_required_roles
           ),
         {:ok, forbid_author} <-
           parse_bool(
             attrs,
             "forbid_trigger_author",
             :forbid_trigger_author,
             base.forbid_trigger_author
           ),
         {:ok, locked} <- parse_bool(attrs, "locked", :locked, base.locked),
         {:ok, freeze_until} <- parse_freeze_until(attrs, base.freeze_until),
         {:ok, freeze_reason} <- parse_freeze_reason(attrs, base.freeze_reason),
         {:ok, cooldown_seconds} <- parse_cooldown(attrs, base.cooldown_seconds) do
      {:ok,
       %{
         base
         | name: name,
           allowed_branches: allowed_branches,
           require_approval: require_approval,
           required_roles: required_roles,
           forbid_trigger_author: forbid_author,
           locked: locked,
           freeze_until: freeze_until,
           freeze_reason: freeze_reason,
           cooldown_seconds: cooldown_seconds,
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
            {:error, :invalid_environment_name}
          end

        _ ->
          {:error, :invalid_environment_name}
      end
    else
      {:ok, default}
    end
  end

  defp parse_string_list(attrs, str_key, atom_key, default, err_atom) do
    if has_attr?(attrs, str_key, atom_key) do
      case opt_val(attrs, str_key, atom_key) do
        list when is_list(list) ->
          if Enum.all?(list, &is_binary/1) do
            cleaned =
              list
              |> Enum.map(&String.trim/1)
              |> Enum.reject(&(&1 == ""))
              |> Enum.uniq()

            {:ok, cleaned}
          else
            {:error, err_atom}
          end

        _ ->
          {:error, err_atom}
      end
    else
      {:ok, default}
    end
  end

  defp parse_bool(attrs, str_key, atom_key, default) do
    if has_attr?(attrs, str_key, atom_key) do
      case opt_val(attrs, str_key, atom_key) do
        b when is_boolean(b) -> {:ok, b}
        _ -> {:error, :invalid_environment}
      end
    else
      {:ok, default}
    end
  end

  defp parse_freeze_until(attrs, default) do
    if has_attr?(attrs, "freeze_until", :freeze_until) do
      case opt_val(attrs, "freeze_until", :freeze_until) do
        nil ->
          {:ok, nil}

        "" ->
          {:ok, nil}

        %DateTime{} = dt ->
          {:ok, DateTime.to_iso8601(dt)}

        iso when is_binary(iso) ->
          trimmed = String.trim(iso)

          if trimmed == "" do
            {:ok, nil}
          else
            case DateTime.from_iso8601(trimmed) do
              {:ok, dt, _} -> {:ok, DateTime.to_iso8601(dt)}
              _ -> {:error, :invalid_freeze_until}
            end
          end

        _ ->
          {:error, :invalid_freeze_until}
      end
    else
      {:ok, default}
    end
  end

  defp parse_freeze_reason(attrs, default) do
    if has_attr?(attrs, "freeze_reason", :freeze_reason) do
      case opt_val(attrs, "freeze_reason", :freeze_reason) do
        nil ->
          {:ok, nil}

        s when is_binary(s) ->
          trimmed = String.trim(s)

          if String.length(trimmed) <= 500 do
            {:ok, if(trimmed == "", do: nil, else: trimmed)}
          else
            {:error, :invalid_freeze_reason}
          end

        _ ->
          {:error, :invalid_freeze_reason}
      end
    else
      {:ok, default}
    end
  end

  defp parse_cooldown(attrs, default) do
    if has_attr?(attrs, "cooldown_seconds", :cooldown_seconds) do
      case opt_val(attrs, "cooldown_seconds", :cooldown_seconds) do
        n when is_integer(n) and n >= 0 and n <= 2_592_000 ->
          {:ok, n}

        _ ->
          {:error, :invalid_cooldown_seconds}
      end
    else
      {:ok, default}
    end
  end

  defp coerce_datetime(%DateTime{} = dt), do: dt

  defp coerce_datetime(iso) when is_binary(iso) do
    case DateTime.from_iso8601(String.trim(iso)) do
      {:ok, dt, _} -> dt
      _ -> DateTime.utc_now()
    end
  end

  defp coerce_datetime(_), do: DateTime.utc_now()

  # --- Private: Dual-Mode Storage & ETS ---

  defp ensure_table do
    case :ets.whereis(@environments_ets) do
      :undefined ->
        try do
          :ets.new(@environments_ets, [
            :named_table,
            :public,
            :set,
            read_concurrency: true,
            write_concurrency: true
          ])
        rescue
          ArgumentError -> @environments_ets
        end

      _tid ->
        @environments_ets
    end
  end

  defp active_storage_tag do
    if WallyWest.Storage.postgres?() do
      {:postgres, @kv_registry_key}
    else
      {:dets, environments_path()}
    end
  end

  defp ensure_loaded do
    ensure_table()
    tag = active_storage_tag()

    case :ets.lookup(@environments_ets, {:__meta__, :storage_tag}) do
      [{{:__meta__, :storage_tag}, ^tag}] ->
        :ok

      _ ->
        with_mutation_lock(fn ->
          case :ets.lookup(@environments_ets, {:__meta__, :storage_tag}) do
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
    existing_keys =
      @environments_ets
      |> :ets.tab2list()
      |> Enum.flat_map(fn
        {{:env, ws_id, slug}, _} -> [{ws_id, slug}]
        _ -> []
      end)

    Enum.each(existing_keys -- Map.keys(loaded_map), fn {ws_id, slug} ->
      :ets.delete(@environments_ets, {:env, ws_id, slug})
    end)

    Enum.each(loaded_map, fn {{ws_id, slug}, env} ->
      :ets.insert(@environments_ets, {{:env, ws_id, slug}, env})
    end)

    :ets.insert(@environments_ets, {{:__meta__, :storage_tag}, tag})
    :ok
  end

  defp persist_current_ets_registry! do
    environments =
      @environments_ets
      |> :ets.tab2list()
      |> Enum.flat_map(fn
        {{:env, _ws_id, _slug}, env} when is_map(env) -> [env]
        _ -> []
      end)
      |> Enum.sort_by(&{&1.workspace_id, &1.slug})

    encoded =
      Jason.encode!(%{
        "schema_version" => 1,
        "environments" => environments
      })

    if WallyWest.Storage.postgres?() do
      :ok = WallyWest.Storage.Postgres.put_system_kv(@kv_registry_key, encoded)
    else
      write_atomic_0600!(environments_path(), encoded)
    end

    :ets.insert(@environments_ets, {{:__meta__, :storage_tag}, active_storage_tag()})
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
        case File.read(environments_path()) do
          {:ok, bin} -> bin
          _ -> nil
        end
      end

    decode_persisted_environments(raw)
  end

  defp decode_persisted_environments(raw) when is_binary(raw) and raw != "" do
    case Jason.decode(raw) do
      {:ok, %{"environments" => list}} when is_list(list) ->
        hydrate_environment_list(list)

      {:ok, list} when is_list(list) ->
        hydrate_environment_list(list)

      _ ->
        %{}
    end
  rescue
    _ -> %{}
  end

  defp decode_persisted_environments(_), do: %{}

  defp hydrate_environment_list(list) do
    Enum.reduce(list, %{}, fn item, acc ->
      with true <- is_map(item),
           raw_ws <-
             WallyWest.Workspaces.normalize_workspace_id(
               opt_val(item, "workspace_id", :workspace_id)
             ),
           {:ok, ws_id} <- WallyWest.Workspaces.validate_workspace_id(raw_ws),
           raw_slug <- opt_val(item, "slug", :slug),
           {:ok, slug} <- validate_slug(raw_slug) do
        now_iso = opt_val(item, "updated_at", :updated_at) || "1970-01-01T00:00:00Z"
        ins_iso = opt_val(item, "inserted_at", :inserted_at) || now_iso
        base = new_environment_template(ws_id, slug, ins_iso)

        case merge_and_validate_environment(base, item, now_iso) do
          {:ok, hydrated} ->
            deployments =
              (opt_val(item, "deployments", :deployments) || [])
              |> Enum.filter(&is_map/1)
              |> Enum.take(@max_deployments_history)
              |> Enum.map(&hydrate_deployment_entry(&1, ws_id, slug))

            active_dep =
              case opt_val(item, "active_deployment", :active_deployment) do
                m when is_map(m) -> hydrate_deployment_entry(m, ws_id, slug)
                _ -> nil
              end

            rollback_rev =
              non_blank(opt_val(item, "rollback_revision", :rollback_revision)) ||
                (active_dep && Map.get(active_dep, :rollback_revision))

            final =
              hydrated
              |> Map.put(:deployments, deployments)
              |> Map.put(:active_deployment, active_dep)
              |> Map.put(:rollback_revision, rollback_rev)
              |> Map.put(:inserted_at, ins_iso)
              |> Map.put(:updated_at, now_iso)

            Map.put(acc, {ws_id, slug}, final)

          _ ->
            acc
        end
      else
        _ -> acc
      end
    end)
  end

  defp hydrate_deployment_entry(dep, ws_id, slug) when is_map(dep) do
    prev_rev =
      non_blank(opt_val(dep, "previous_revision", :previous_revision)) ||
        non_blank(opt_val(dep, "rollback_revision", :rollback_revision))

    rollback_rev =
      non_blank(opt_val(dep, "rollback_revision", :rollback_revision)) || prev_rev

    %{
      deployment_id:
        non_blank(opt_val(dep, "deployment_id", :deployment_id)) || "dep_" <> WallyWest.Ids.new(),
      workspace_id: non_blank(opt_val(dep, "workspace_id", :workspace_id)) || ws_id,
      environment: non_blank(opt_val(dep, "environment", :environment)) || slug,
      trigger_id: non_blank(opt_val(dep, "trigger_id", :trigger_id)),
      job_id: non_blank(opt_val(dep, "job_id", :job_id)),
      pipeline_id: non_blank(opt_val(dep, "pipeline_id", :pipeline_id)),
      revision: non_blank(opt_val(dep, "revision", :revision)),
      branch: non_blank(opt_val(dep, "branch", :branch)),
      status: non_blank(opt_val(dep, "status", :status)) || "unknown",
      deployed_by: non_blank(opt_val(dep, "deployed_by", :deployed_by)),
      approved_by: non_blank(opt_val(dep, "approved_by", :approved_by)),
      previous_revision: prev_rev,
      rollback_revision: rollback_rev,
      deployed_at: non_blank(opt_val(dep, "deployed_at", :deployed_at))
    }
  end

  defp broadcast_invalidation do
    if Code.ensure_loaded?(WallyWest.PubSub) and
         function_exported?(WallyWest.PubSub, :broadcast_invalidation, 1) do
      _ = WallyWest.PubSub.broadcast_invalidation(:environments)
    end

    :ok
  end

  defp record_audit(actor, action, resource_id, before_map, after_map) do
    if Code.ensure_loaded?(WallyWest.Audit) and
         function_exported?(WallyWest.Audit, :record, 6) do
      before_hash = WallyWest.Audit.public_hash(before_map)
      after_hash = WallyWest.Audit.public_hash(after_map)

      _ =
        WallyWest.Audit.record(actor, action, "environment", resource_id, before_hash, after_hash)
    end

    :ok
  end

  defp with_mutation_lock(fun) when is_function(fun, 0) do
    :global.trans({{__MODULE__, :mutate}, node()}, fun, [node()])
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
