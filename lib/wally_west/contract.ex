defmodule WallyWest.Contract do
  @moduledoc """
  Contrato em memória do Wally West: pipeline, trigger e job.
  Provedor de código: github, gitlab, azuredevops e bitbucket (webhook).
  Não há tipo de CI de forge.
  """

  @providers ~w(github bitbucket gitlab azuredevops)
  @gitops_providers ~w(github gitlab)
  @default_wally_file_path ".wally.json"
  @key ~r/^[a-z0-9][a-z0-9_-]{0,63}$/
  @max_steps 64
  @max_depth 16
  @min_timeout 10
  @default_max_timeout 3600
  @hard_max_timeout 86_400
  @min_step_log_bytes 1024
  @manual_revision_regex ~r/\A[A-Za-z0-9._\/-]{1,128}\z/
  @max_trigger_env_entries 32
  @max_step_env_entries 64
  @max_trigger_env_val_bytes 4096
  @step_env_key ~r/\A[A-Za-z_][A-Za-z0-9_]{0,63}\z/
  @parameter_name ~r/\A[A-Z][A-Z0-9_]{0,63}\z/
  @max_parameters 32
  @max_parameter_choices 32
  @parameter_types ~w(string choice boolean)
  @approval_role ~r/\A[A-Za-z0-9:_-]{1,64}\z/
  @max_approval_roles 32
  @acl_role ~r/\A[A-Za-z0-9:_-]{1,64}\z/
  @max_acl_roles 16
  @min_approval_timeout_minutes 1
  @max_approval_timeout_minutes 10_080
  @max_junit_globs 16
  @template_name ~r/\A[a-z][a-z0-9-]{0,63}\z/
  @uses_ref ~r/\A([a-z][a-z0-9-]{0,63})@([1-9][0-9]*)\z/
  @with_key ~r/\A[a-z][a-z0-9_]{0,63}\z/
  @max_with_entries 32
  @max_with_value_bytes 4096
  @plugin_input_env_key ~r/\A(?:WALLY_INPUT_[A-Z][A-Z0-9_]*|WALLY_MATRIX_[A-Z_][A-Z0-9_]*)\z/
  @service_alias ~r/\A[a-z][a-z0-9-]{0,31}\z/
  @max_services 4
  @max_service_env_entries 32
  @service_env_key ~r/\A[A-Za-z_][A-Za-z0-9_]*\z/
  @image_regex ~r/\A[A-Za-z0-9][A-Za-z0-9._\/:@-]{0,255}\z/
  @runs_on_tag ~r/\A[a-z0-9][a-z0-9._:-]{0,31}\z/
  @matrix_runs_on_tag ~r/\A[a-z0-9][a-z0-9._:-]{0,47}\z/
  @max_runs_on 16
  @environment_slug ~r/\A[a-z0-9][a-z0-9._-]{0,63}\z/
  @step_secret_name ~r/\A[A-Z][A-Z0-9_]{0,63}\z/
  @max_step_secrets 64
  @known_pipeline_keys MapSet.new(~w(
    $schema name env steps branches every_seconds schedule concurrency on
    parameters keep_runs keep_days acl runs_on workspace_id priority id inserted_at
    created_at updated_at schema_version definition_hash origin provider repo
    file_path last_run next_fire_at action
  ))
  @known_step_keys MapSet.new(~w(
    key name commands uses with approval needs timeout_seconds max_log_bytes
    image network services if continue_on_error paths cache retry reports
    runs_on env source strategy allow_dynamic_steps id_token permissions
    environment secrets matrix_group matrix_index matrix_total matrix_values
    matrix_fail_fast matrix_max_parallel dynamic_depth parent_step_key
    allowed_secrets
  ))

  def providers, do: @providers
  def gitops_providers, do: @gitops_providers
  def default_wally_file_path, do: @default_wally_file_path
  def max_steps, do: @max_steps
  def max_depth, do: @max_depth
  def max_runs_on, do: @max_runs_on
  def default_max_timeout, do: @default_max_timeout
  def hard_max_timeout, do: @hard_max_timeout
  def min_step_log_bytes, do: @min_step_log_bytes

  @doc """
  Teto efetivo de `timeout_seconds`. Ausente, inválido, abaixo de 3600 ou acima
  de 86400 mantém 3600. O operador só sobe o teto no intervalo 3600..86400.
  """
  def max_step_timeout do
    case Application.get_env(:wally_west, :max_step_timeout) do
      n when is_integer(n) ->
        parse_max_step_timeout(n)

      _ ->
        parse_max_step_timeout(System.get_env("WALLY_MAX_STEP_TIMEOUT"))
    end
  end

  def parse_uses(uses) when is_binary(uses) do
    case Regex.run(@uses_ref, String.trim(uses)) do
      [_, name, version] ->
        case Integer.parse(version) do
          {n, ""} when n >= 1 -> {:ok, name, n}
          _ -> {:error, :invalid_uses}
        end

      _ ->
        {:error, :invalid_uses}
    end
  end

  def parse_uses(_), do: {:error, :invalid_uses}

  def parse_template(%{"name" => name, "version" => version, "steps" => steps} = attrs)
      when is_binary(name) and is_list(steps) do
    _ = attrs

    with {:ok, clean_name} <- template_name_ok(name),
         {:ok, clean_version} <- template_version_ok(version),
         {:ok, normalized} <- normalize_steps(steps),
         :ok <- WallyWest.Dag.validate(normalized) do
      {:ok, %{name: clean_name, version: clean_version, steps: normalized}}
    end
  end

  def parse_template(%{name: name, version: version, steps: steps} = attrs)
      when is_binary(name) and is_list(steps) do
    parse_template(%{
      "name" => name,
      "version" => version,
      "steps" => stringify_template_steps(steps),
      "ignored" => attrs
    })
  end

  def parse_template(_), do: {:error, :invalid_template}

  def parse_plugin_steps(steps) when is_list(steps) do
    stringified = stringify_template_steps(steps)

    if raw_steps_contain_interpolation?(stringified) do
      {:error, :plugin_raw_interpolation_forbidden}
    else
      with {:ok, normalized} <- normalize_steps(stringified),
           :ok <- WallyWest.Dag.validate(normalized) do
        {:ok, normalized}
      end
    end
  end

  def parse_plugin_steps(_), do: {:error, :invalid_plugin}

  defp raw_steps_contain_interpolation?(steps) when is_list(steps) do
    Enum.any?(steps, fn
      %{"commands" => cmds} when is_list(cmds) ->
        Enum.any?(cmds, &(is_binary(&1) and String.contains?(&1, "${{")))

      _ ->
        false
    end)
  end

  def parse_pipeline(%{"name" => name, "steps" => steps} = attrs)
      when is_binary(name) and is_list(steps) do
    with :ok <- pipeline_fields_ok(attrs),
         :ok <- schema_ref_ok(Map.get(attrs, "$schema")),
         :ok <- name_ok(name),
         {:ok, env} <- step_env_ok(raw_env(attrs)),
         {:ok, normalized} <- normalize_steps(steps),
         :ok <- WallyWest.Dag.validate(normalized),
         {:ok, branches} <- branches_ok(Map.get(attrs, "branches") || []),
         {:ok, every} <- every_ok(Map.get(attrs, "every_seconds")),
         {:ok, schedule} <- WallyWest.Cron.parse_schedule(raw_schedule(attrs)),
         :ok <- exclusive_agenda(every, schedule),
         {:ok, concurrency} <- concurrency_ok(raw_concurrency(attrs)),
         {:ok, on} <- on_ok(raw_on(attrs)),
         {:ok, parameters} <- parameters_ok(raw_parameters(attrs)),
         {:ok, keep_runs} <- keep_runs_ok(raw_keep(attrs, "keep_runs", :keep_runs)),
         {:ok, keep_days} <- keep_days_ok(raw_keep(attrs, "keep_days", :keep_days)),
         {:ok, acl} <- acl_ok(raw_acl(attrs)),
         {:ok, runs_on} <- runs_on_ok(raw_runs_on(attrs)),
         {:ok, workspace_id} <- parse_optional_workspace_id(attrs),
         {:ok, priority} <- parse_optional_priority(attrs) do
      base_pipeline = %{
        name: String.trim(name),
        env: env,
        steps: normalized,
        branches: branches,
        every_seconds: every,
        schedule: schedule,
        concurrency: concurrency,
        on: on,
        parameters: parameters,
        keep_runs: keep_runs,
        keep_days: keep_days,
        acl: acl,
        runs_on: runs_on
      }

      base_pipeline =
        if workspace_id != "default",
          do: Map.put(base_pipeline, :workspace_id, workspace_id),
          else: base_pipeline

      base_pipeline =
        if priority != "normal",
          do: Map.put(base_pipeline, :priority, priority),
          else: base_pipeline

      {:ok, base_pipeline}
    end
  end

  def parse_pipeline(_), do: {:error, :invalid_pipeline}

  @doc """
  Valida o corpo de `POST /api/v1/pipelines/:id/bind`.
  `origin=git` exige `provider` (`github` ou `gitlab`), `repo` e `file_path` (padrão `.wally.json`).
  `origin=studio` aceita o par + `file_path` opcional, ou bind vazio.
  """
  def parse_bind(attrs) when is_map(attrs) and not is_struct(attrs) do
    origin_raw = bind_field(attrs, "origin")
    provider_raw = bind_field(attrs, "provider")
    repo_raw = bind_field(attrs, "repo")
    file_path_raw = bind_field(attrs, "file_path")

    with {:ok, origin} <- parse_origin(origin_raw),
         {:ok, provider, repo, file_path} <-
           parse_bind_target(origin, provider_raw, repo_raw, file_path_raw) do
      {:ok, %{origin: origin, provider: provider, repo: repo, file_path: file_path}}
    end
  end

  def parse_bind(_), do: {:error, :invalid_bind}

  def effective_file_path(path) when is_binary(path) do
    trimmed = String.trim(path)
    if trimmed == "", do: @default_wally_file_path, else: trimmed
  end

  def effective_file_path(_), do: @default_wally_file_path

  @doc """
  Valida o caminho de `.wally.json` contra a allowlist de monorepo:
  `.wally.json`, `.wally/*.json`, `**/.wally.json`, `**/*.wally.json`.
  """
  def parse_wally_file_path(nil), do: {:ok, @default_wally_file_path}

  def parse_wally_file_path(raw) when is_binary(raw) do
    trimmed = String.trim(raw)

    cond do
      trimmed == "" ->
        {:ok, @default_wally_file_path}

      byte_size(trimmed) > 255 or
        String.starts_with?(trimmed, "/") or
        String.ends_with?(trimmed, "/") or
          String.contains?(trimmed, ["\\", "%", <<0>>]) ->
        {:error, :invalid_path}

      true ->
        segments = String.split(trimmed, "/")

        if segments == [] or
             Enum.any?(segments, fn seg ->
               seg in ["", ".", ".."] or not Regex.match?(~r/\A[A-Za-z0-9._-]+\z/, seg)
             end) do
          {:error, :invalid_path}
        else
          if allowed_wally_segments?(segments) do
            {:ok, trimmed}
          else
            {:error, :invalid_path}
          end
        end
    end
  end

  def parse_wally_file_path(_), do: {:error, :invalid_path}

  defp allowed_wally_segments?([".wally.json"]), do: true

  defp allowed_wally_segments?([".wally", file]) do
    String.ends_with?(file, ".json") and byte_size(file) > byte_size(".json")
  end

  defp allowed_wally_segments?(segments) when is_list(segments) do
    file = List.last(segments)

    (length(segments) >= 2 and file == ".wally.json") or
      (String.ends_with?(file, ".wally.json") and byte_size(file) > byte_size(".wally.json"))
  end

  @doc """
  SHA-256 hex lowercase do JSON canônico de `{name, steps, branches, every_seconds}`.
  `concurrency`, `on`, `schedule`, `parameters`, `keep_runs`, `keep_days` e `acl`
  entram no payload só quando o campo está definido, e `runs_on` entra na pipeline
  e nos steps somente quando `runs_on != []`. Pipeline antiga mantém o hash idêntico.
  Chaves ordenadas em todos os níveis; átomos viram strings.
  """
  def definition_hash(pipeline) when is_map(pipeline) do
    payload = %{
      "branches" => bind_field(pipeline, "branches") || [],
      "every_seconds" => bind_field(pipeline, "every_seconds"),
      "name" => bind_field(pipeline, "name"),
      "steps" => steps_canonical(bind_field(pipeline, "steps") || [])
    }

    payload =
      case concurrency_canonical(pipeline) do
        nil -> payload
        concurrency -> Map.put(payload, "concurrency", concurrency)
      end

    payload =
      case on_canonical(pipeline) do
        nil -> payload
        on -> Map.put(payload, "on", on)
      end

    payload =
      case schedule_canonical(pipeline) do
        nil -> payload
        schedule -> Map.put(payload, "schedule", schedule)
      end

    payload =
      case parameters_canonical(pipeline) do
        nil -> payload
        parameters -> Map.put(payload, "parameters", parameters)
      end

    payload =
      case keep_canonical(pipeline, :keep_runs, "keep_runs") do
        nil -> payload
        keep_runs -> Map.put(payload, "keep_runs", keep_runs)
      end

    payload =
      case keep_canonical(pipeline, :keep_days, "keep_days") do
        nil -> payload
        keep_days -> Map.put(payload, "keep_days", keep_days)
      end

    payload =
      case acl_canonical(pipeline) do
        nil -> payload
        acl -> Map.put(payload, "acl", acl)
      end

    payload =
      case runs_on_canonical(pipeline) do
        nil -> payload
        runs_on -> Map.put(payload, "runs_on", runs_on)
      end

    payload =
      case env_canonical(pipeline) do
        nil -> payload
        env -> Map.put(payload, "env", env)
      end

    payload
    |> canonical_json()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  def definition_hash(_), do: definition_hash(%{})

  @doc """
  SHA-256 hex lowercase do JSON canônico do termo. Usado pela trilha de
  auditoria depois de remover valores secretos do recurso.
  """
  def canonical_hash(value) do
    value
    |> canonical_json()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  def parse_trigger(attrs) when is_map(attrs) and not is_struct(attrs) do
    raw_kind =
      cond do
        Map.has_key?(attrs, "kind") -> Map.get(attrs, "kind")
        Map.has_key?(attrs, :kind) -> Map.get(attrs, :kind)
        true -> nil
      end

    normalized_kind =
      cond do
        is_nil(raw_kind) ->
          "manual"

        is_binary(raw_kind) ->
          trimmed = String.trim(raw_kind)
          if trimmed == "", do: "manual", else: trimmed

        true ->
          :invalid
      end

    case do_parse_trigger(normalized_kind, attrs) do
      {:ok, parsed} ->
        case parse_optional_priority(attrs) do
          {:ok, "normal"} -> {:ok, parsed}
          {:ok, prio} -> {:ok, Map.put(parsed, :priority, prio)}
          {:error, reason} -> {:error, reason}
        end

      other ->
        other
    end
  end

  def parse_trigger(_), do: {:error, :invalid_trigger}

  defp parse_optional_workspace_id(attrs) when is_map(attrs) do
    raw = Map.get(attrs, "workspace_id", Map.get(attrs, :workspace_id))

    cond do
      is_nil(raw) or raw == "" ->
        {:ok, "default"}

      is_binary(raw) ->
        WallyWest.Workspaces.validate_workspace_id(raw)

      true ->
        {:error, :invalid_workspace_id}
    end
  end

  defp parse_optional_priority(attrs) when is_map(attrs) do
    raw = Map.get(attrs, "priority", Map.get(attrs, :priority))

    cond do
      is_nil(raw) or raw == "" ->
        {:ok, "normal"}

      is_binary(raw) and String.trim(raw) in ["critical-hotfix", "normal", "batch-nightly"] ->
        {:ok, String.trim(raw)}

      true ->
        {:error, :invalid_priority}
    end
  end

  defp do_parse_trigger("manual", attrs) do
    with {:ok, revision} <-
           parse_manual_revision(Map.get(attrs, "revision") || Map.get(attrs, :revision)),
         {:ok, env_map} <- parse_manual_env(attrs),
         {:ok, parameters} <- parse_trigger_parameters(attrs) do
      {:ok,
       %{
         kind: "manual",
         provider: nil,
         every_seconds: nil,
         repo: nil,
         revision: revision,
         branch: revision,
         env: env_map,
         parameters: parameters
       }}
    end
  end

  defp do_parse_trigger("schedule", %{"every_seconds" => seconds})
       when is_integer(seconds) and seconds >= 1 do
    {:ok,
     %{
       kind: "schedule",
       provider: nil,
       every_seconds: seconds,
       repo: nil,
       revision: nil,
       branch: nil,
       env: %{},
       parameters: %{}
     }}
  end

  defp do_parse_trigger("webhook", %{"provider" => provider, "payload" => payload} = attrs)
       when is_map(payload) do
    headers = Map.get(attrs, "headers") || Map.get(attrs, :headers) || %{}

    with {:ok, classified} <- WallyWest.Scm.classify(provider, payload, headers) do
      raw_branch = classified.filter || WallyWest.Scm.branch(provider, payload, headers)

      clean_branch =
        if is_binary(raw_branch) do
          trimmed =
            raw_branch
            |> String.trim()
            |> String.replace_prefix("refs/heads/", "")
            |> String.replace_prefix("refs/tags/", "")

          if trimmed == "", do: nil, else: trimmed
        else
          nil
        end

      event = classified.event || "push"
      author = WallyWest.Scm.webhook_author(provider, payload)

      {:ok,
       classified
       |> Map.put(:branch, clean_branch)
       |> Map.put(:event, event)
       |> Map.put(:project_id, classified.project_id)
       |> Map.put(:triggered_by, author)
       |> Map.put(:env, %{"WALLY_EVENT" => event})
       |> Map.put(:parameters, %{})}
    else
      {:ignore, _reason} -> {:error, :invalid_webhook}
      {:error, reason} -> {:error, reason}
    end
  end

  defp do_parse_trigger(_, _), do: {:error, :invalid_trigger}

  def error_code(:cycle), do: "DAG_CYCLE_DETECTED"
  def error_code(:unknown_dependency), do: "DAG_UNKNOWN_DEPENDENCY"
  def error_code(:too_deep), do: "DAG_TOO_DEEP"
  def error_code(:too_many_steps), do: "DAG_TOO_MANY_STEPS"
  def error_code(:empty_steps), do: "DAG_EMPTY"
  def error_code(:invalid_step_key), do: "INVALID_STEP_KEY"
  def error_code(:duplicate_step_key), do: "DUPLICATE_STEP_KEY"
  def error_code(:empty_commands), do: "EMPTY_COMMANDS"
  def error_code(:invalid_timeout), do: "INVALID_TIMEOUT"
  def error_code(:invalid_approval), do: "INVALID_APPROVAL"
  def error_code(:invalid_max_log_bytes), do: "INVALID_MAX_LOG_BYTES"
  def error_code(:invalid_retry), do: "INVALID_RETRY"
  def error_code(:invalid_reports), do: "INVALID_REPORTS"
  def error_code(:invalid_uses), do: "INVALID_USES"
  def error_code(:unknown_template), do: "UNKNOWN_TEMPLATE"
  def error_code(:invalid_template), do: "INVALID_TEMPLATE"
  def error_code(:template_version_exists), do: "TEMPLATE_VERSION_EXISTS"
  def error_code(:missing_template_input), do: "MISSING_TEMPLATE_INPUT"
  def error_code(:template_cycle), do: "TEMPLATE_CYCLE"
  def error_code(:invalid_with), do: "INVALID_WITH"
  def error_code(:invalid_plugin), do: "INVALID_PLUGIN"
  def error_code(:plugin_version_exists), do: "PLUGIN_VERSION_EXISTS"

  def error_code(:plugin_raw_interpolation_forbidden),
    do: "PLUGIN_RAW_INTERPOLATION_FORBIDDEN"

  def error_code(:missing_plugin_input), do: "MISSING_PLUGIN_INPUT"
  def error_code(:invalid_plugin_input), do: "INVALID_PLUGIN_INPUT"
  def error_code(:unknown_plugin_input), do: "UNKNOWN_PLUGIN_INPUT"
  def error_code(:invalid_provider), do: "INVALID_SOURCE_PROVIDER"
  def error_code(:invalid_source), do: "INVALID_SOURCE"
  def error_code(:invalid_if), do: "INVALID_IF"
  def error_code(:invalid_path), do: "INVALID_PATH"
  def error_code(:cache_symlink_refused), do: "CACHE_SYMLINK_REFUSED"
  def error_code(:branch_filter), do: "BRANCH_FILTER"
  def error_code(:not_cancellable), do: "NOT_CANCELLABLE"
  def error_code(:not_approvable), do: "NOT_APPROVABLE"
  def error_code(:not_retriable), do: "NOT_RETRIABLE"
  def error_code(:pipeline_busy), do: "PIPELINE_BUSY"
  def error_code(:invalid_pipeline), do: "INVALID_PIPELINE"
  def error_code(:invalid_network), do: "INVALID_NETWORK"
  def error_code(:network_requires_image), do: "NETWORK_REQUIRES_IMAGE"
  def error_code(:invalid_services), do: "INVALID_SERVICES"
  def error_code(:services_require_image), do: "SERVICES_REQUIRE_IMAGE"
  def error_code(:invalid_service_alias), do: "INVALID_SERVICE_ALIAS"
  def error_code(:duplicate_service_alias), do: "DUPLICATE_SERVICE_ALIAS"
  def error_code(:too_many_services), do: "TOO_MANY_SERVICES"
  def error_code(:invalid_image), do: "INVALID_IMAGE"
  def error_code(:service_start_failed), do: "SERVICE_START_FAILED"
  def error_code(:network_create_failed), do: "SERVICE_NETWORK_FAILED"
  def error_code(:egress_allowlist_empty), do: "EGRESS_ALLOWLIST_EMPTY"
  def error_code(:egress_bind_unavailable), do: "EGRESS_BIND_UNAVAILABLE"
  def error_code(:invalid_concurrency), do: "INVALID_CONCURRENCY"
  def error_code(:invalid_on), do: "INVALID_ON"
  def error_code(:pipeline_cycle), do: "PIPELINE_CYCLE"
  def error_code(:unknown_upstream), do: "UNKNOWN_UPSTREAM"
  def error_code(:pipeline_too_deep), do: "PIPELINE_TOO_DEEP"
  def error_code(:invalid_schedule), do: "INVALID_SCHEDULE"
  def error_code(:invalid_trigger), do: "INVALID_TRIGGER"
  def error_code(:invalid_webhook), do: "INVALID_WEBHOOK"
  def error_code(:connector_not_configured), do: "CONNECTOR_NOT_CONFIGURED"
  def error_code(:clone_failed), do: "CLONE_FAILED"
  def error_code(:not_found), do: "NOT_FOUND"
  def error_code(:unauthorized), do: "UNAUTHORIZED"
  def error_code(:forbidden_cross_site), do: "FORBIDDEN_CROSS_SITE"
  def error_code(:invalid_base_url), do: "INVALID_BASE_URL"
  def error_code(:ssrf_blocked_host), do: "SSRF_BLOCKED_HOST"
  def error_code(:token_required_on_url_change), do: "TOKEN_REQUIRED_ON_URL_CHANGE"
  def error_code(:connection_test_failed), do: "CONNECTION_TEST_FAILED"
  def error_code(:invalid_secret_name), do: "INVALID_SECRET_NAME"
  def error_code(:reserved_secret_name), do: "RESERVED_SECRET_NAME"
  def error_code(:empty_secret_value), do: "EMPTY_SECRET_VALUE"
  def error_code(:step_isolation_unavailable), do: "STEP_ISOLATION_UNAVAILABLE"
  def error_code(:docs_unavailable), do: "DOCS_UNAVAILABLE"
  def error_code(:invalid_revision), do: "INVALID_REVISION"
  def error_code(:invalid_trigger_env), do: "INVALID_TRIGGER_ENV"
  def error_code(:invalid_parameters), do: "INVALID_PARAMETERS"
  def error_code(:invalid_parameter_value), do: "INVALID_PARAMETER_VALUE"
  def error_code(:missing_parameter), do: "MISSING_PARAMETER"
  def error_code(:parameter_secret_conflict), do: "PARAMETER_SECRET_CONFLICT"
  def error_code(:invalid_artifact_name), do: "INVALID_ARTIFACT_NAME"
  def error_code(:corrupt_artifact), do: "CORRUPT_ARTIFACT"
  def error_code(:invalid_keep_runs), do: "INVALID_KEEP_RUNS"
  def error_code(:invalid_keep_days), do: "INVALID_KEEP_DAYS"
  def error_code(:invalid_acl), do: "INVALID_ACL"
  def error_code(:invalid_secret_scope), do: "INVALID_SECRET_SCOPE"
  def error_code(:invalid_secret_type), do: "INVALID_SECRET_TYPE"
  def error_code(:invalid_known_hosts), do: "INVALID_KNOWN_HOSTS"
  def error_code(:secret_file_unavailable), do: "SECRET_FILE_UNAVAILABLE"
  def error_code(:salus_not_configured), do: "SALUS_NOT_CONFIGURED"
  def error_code(:salus_unreachable), do: "SALUS_UNREACHABLE"
  def error_code(:salus_upstream_error), do: "SALUS_UPSTREAM_ERROR"
  def error_code(:client_credentials_required), do: "CLIENT_CREDENTIALS_REQUIRED"
  def error_code(:subject_token_required), do: "SUBJECT_TOKEN_REQUIRED"
  def error_code(:unsupported_grant_type), do: "UNSUPPORTED_GRANT_TYPE"
  def error_code(:token_required), do: "TOKEN_REQUIRED"
  def error_code(:credentials_required), do: "CREDENTIALS_REQUIRED"
  def error_code(:invalid_credentials), do: "INVALID_CREDENTIALS"
  def error_code(:account_locked), do: "ACCOUNT_LOCKED"
  def error_code(:rate_limited), do: "RATE_LIMITED"
  def error_code(:bot_attestation_required), do: "BOT_ATTESTATION_REQUIRED"
  def error_code(:forbidden_audience), do: "FORBIDDEN_AUDIENCE"
  def error_code(:mfa_totp_required), do: "MFA_TOTP_REQUIRED"
  def error_code(:invalid_totp_code), do: "INVALID_TOTP_CODE"
  def error_code(:invalid_principal_id), do: "INVALID_PRINCIPAL_ID"
  def error_code(:forbidden), do: "FORBIDDEN"
  def error_code(:unprocessable), do: "UNPROCESSABLE"
  def error_code(:conflict), do: "CONFLICT"
  def error_code(:headless_s2s_only), do: "HEADLESS_S2S_ONLY"
  def error_code(:invalid_notification_kind), do: "INVALID_NOTIFICATION_KIND"
  def error_code(:invalid_notification_events), do: "INVALID_NOTIFICATION_EVENTS"
  def error_code(:invalid_notification_config), do: "INVALID_NOTIFICATION_CONFIG"
  def error_code(:notifications_not_configured), do: "NOTIFICATIONS_NOT_CONFIGURED"
  def error_code(:notification_delivery_failed), do: "NOTIFICATION_DELIVERY_FAILED"
  def error_code(:gitops_readonly), do: "GITOPS_READONLY"
  def error_code(:bind_conflict), do: "BIND_CONFLICT"
  def error_code(:invalid_origin), do: "INVALID_ORIGIN"
  def error_code(:invalid_bind), do: "INVALID_BIND"
  def error_code(:token_scope_insufficient), do: "TOKEN_SCOPE_INSUFFICIENT"
  def error_code(:wally_json_too_large), do: "WALLY_JSON_TOO_LARGE"
  def error_code(:invalid_wally_json), do: "INVALID_WALLY_JSON"
  def error_code(:gitlab_unreachable), do: "GITLAB_UNREACHABLE"
  def error_code(:gitlab_redirect_blocked), do: "GITLAB_REDIRECT_BLOCKED"
  def error_code(:pipeline_file_missing), do: "PIPELINE_FILE_MISSING"
  def error_code(:pipeline_file_invalid), do: "PIPELINE_FILE_INVALID"
  def error_code(:pipeline_file_too_large), do: "PIPELINE_FILE_TOO_LARGE"
  def error_code(:pipeline_repo_mismatch), do: "PIPELINE_REPO_MISMATCH"
  def error_code(:invalid_runs_on), do: "INVALID_RUNS_ON"
  def error_code(:invalid_iam_provider), do: "INVALID_IAM_PROVIDER"
  def error_code(:iam_probe_failed_before_enforce), do: "IAM_PROBE_FAILED_BEFORE_ENFORCE"
  def error_code(:frontend_mode_locked_by_env), do: "FRONTEND_MODE_LOCKED_BY_ENV"
  def error_code(:storage_mode_locked_by_env), do: "STORAGE_MODE_LOCKED_BY_ENV"
  def error_code(:ui_disable_lockout_risk), do: "UI_DISABLE_LOCKOUT_RISK"
  def error_code(:runner_not_found), do: "RUNNER_NOT_FOUND"
  def error_code(:runner_busy), do: "RUNNER_BUSY"
  def error_code(:runner_unauthorized), do: "RUNNER_UNAUTHORIZED"
  def error_code(:runner_bootstrap_disabled), do: "RUNNER_BOOTSTRAP_DISABLED"
  def error_code(:runner_bootstrap_unauthorized), do: "RUNNER_BOOTSTRAP_UNAUTHORIZED"
  def error_code(:stale_lease), do: "STALE_LEASE"
  def error_code(:lease_not_found), do: "LEASE_NOT_FOUND"
  def error_code(:artifact_too_large), do: "ARTIFACT_TOO_LARGE"
  def error_code(:artifact_sha256_mismatch), do: "ARTIFACT_SHA256_MISMATCH"
  def error_code(:runner_lease_expired), do: "RUNNER_LEASE_EXPIRED"
  def error_code(:invalid_env), do: "INVALID_ENV"
  def error_code(:invalid_jsonc), do: "INVALID_JSONC"
  def error_code(:service_unavailable), do: "SERVICE_UNAVAILABLE"
  def error_code(:backup_failed), do: "BACKUP_FAILED"
  def error_code(:master_key_not_configured), do: "MASTER_KEY_NOT_CONFIGURED"
  def error_code(:rekey_decrypt_failed), do: "REKEY_DECRYPT_FAILED"
  def error_code(:github_unreachable), do: "GITHUB_UNREACHABLE"
  def error_code(:github_redirect_blocked), do: "GITHUB_REDIRECT_BLOCKED"
  def error_code(:invalid_extension), do: "INVALID_EXTENSION"
  def error_code(:extension_exists), do: "EXTENSION_EXISTS"
  def error_code(:builtin_extension_immutable), do: "BUILTIN_EXTENSION_IMMUTABLE"
  def error_code(:invalid_extension_secret), do: "INVALID_EXTENSION_SECRET"
  def error_code(:invalid_extension_action), do: "INVALID_EXTENSION_ACTION"

  def error_code(:extension_upstream_redirect_blocked),
    do: "EXTENSION_UPSTREAM_REDIRECT_BLOCKED"

  def error_code(:extension_response_too_large), do: "EXTENSION_RESPONSE_TOO_LARGE"
  def error_code(:extension_upstream_unreachable), do: "EXTENSION_UPSTREAM_UNREACHABLE"
  def error_code(:extension_upstream_invalid_json), do: "EXTENSION_UPSTREAM_INVALID_JSON"
  def error_code(:extension_upstream_error), do: "EXTENSION_UPSTREAM_ERROR"
  def error_code(:mcp_mode_locked_by_env), do: "MCP_MODE_LOCKED_BY_ENV"
  def error_code(:mcp_mode_forbidden), do: "MCP_MODE_FORBIDDEN"
  def error_code(:invalid_mcp_mode), do: "INVALID_MCP_MODE"
  def error_code(:invalid_matrix), do: "INVALID_MATRIX"
  def error_code(:matrix_empty), do: "MATRIX_EMPTY"
  def error_code(:matrix_too_large), do: "MATRIX_TOO_LARGE"
  def error_code(:unpinned_reusable_workflow), do: "UNPINNED_REUSABLE_WORKFLOW"
  def error_code(:reusable_workflow_fetch_failed), do: "REUSABLE_WORKFLOW_FETCH_FAILED"
  def error_code(:dynamic_steps_not_allowed), do: "DYNAMIC_STEPS_NOT_ALLOWED"
  def error_code(:fork_dynamic_steps_forbidden), do: "FORK_DYNAMIC_STEPS_FORBIDDEN"
  def error_code(:dynamic_dag_too_deep), do: "DYNAMIC_DAG_TOO_DEEP"
  def error_code(:dynamic_dag_step_budget_exceeded), do: "DYNAMIC_DAG_STEP_BUDGET_EXCEEDED"
  def error_code(:invalid_id_token_permission), do: "INVALID_ID_TOKEN_PERMISSION"
  def error_code(:invalid_environment), do: "INVALID_ENVIRONMENT"
  def error_code(:invalid_step_secrets), do: "INVALID_STEP_SECRETS"
  def error_code(:invalid_catalog), do: "INVALID_CATALOG"
  def error_code(:catalog_sync_failed), do: "CATALOG_SYNC_FAILED"
  def error_code(:invalid_oidc_ticket), do: "INVALID_OIDC_TICKET"
  def error_code(:expired_oidc_ticket), do: "EXPIRED_OIDC_TICKET"
  def error_code(:fork_oidc_forbidden), do: "FORK_OIDC_FORBIDDEN"
  def error_code(:oidc_permission_denied), do: "OIDC_PERMISSION_DENIED"
  def error_code(:job_not_running), do: "JOB_NOT_RUNNING"
  def error_code(:invalid_audience), do: "INVALID_AUDIENCE"
  def error_code(:unsupported_alg), do: "UNSUPPORTED_ALG"
  def error_code(:oidc_keys_unavailable), do: "OIDC_KEYS_UNAVAILABLE"
  def error_code(:invalid_workspace_id), do: "INVALID_WORKSPACE_ID"
  def error_code(:invalid_priority), do: "INVALID_PRIORITY"
  def error_code(:workspace_quota_exceeded), do: "WORKSPACE_QUOTA_EXCEEDED"
  def error_code(:cannot_delete_default_workspace), do: "CANNOT_DELETE_DEFAULT_WORKSPACE"
  def error_code(:workspace_already_exists), do: "WORKSPACE_ALREADY_EXISTS"
  def error_code(:environment_frozen), do: "ENVIRONMENT_FROZEN"
  def error_code(:environment_branch_forbidden), do: "ENVIRONMENT_BRANCH_FORBIDDEN"
  def error_code(:environment_cooldown_active), do: "ENVIRONMENT_COOLDOWN_ACTIVE"
  def error_code(:unpinned_oci_digest), do: "UNPINNED_OCI_DIGEST"
  def error_code(:signature_required), do: "SIGNATURE_REQUIRED"
  def error_code(:invalid_package_signature), do: "INVALID_PACKAGE_SIGNATURE"
  def error_code(:invalid_storage_key), do: "INVALID_STORAGE_KEY"
  def error_code(:storage_value_too_large), do: "STORAGE_VALUE_TOO_LARGE"
  def error_code(:plugin_storage_quota_exceeded), do: "PLUGIN_STORAGE_QUOTA_EXCEEDED"
  def error_code(:etag_mismatch), do: "ETAG_MISMATCH"
  def error_code({:unknown_pipeline_field, _}), do: "UNKNOWN_PIPELINE_FIELD"
  def error_code({:unknown_step_field, _, _}), do: "UNKNOWN_STEP_FIELD"
  def error_code(other), do: "INVALID_#{other |> to_string() |> String.upcase()}"

  @doc """
  Mensagem diagnóstica humana correspondente a cada átomo de erro (`409` / `422`).
  """
  def error_detail(:cycle), do: "Ciclo detectado nas dependências needs[] da DAG."

  def error_detail(:unknown_dependency),
    do: "Um step referencia em needs[] uma chave de step inexistente."

  def error_detail(:too_deep),
    do: "Profundidade da DAG excede o limite máximo de #{@max_depth} níveis."

  def error_detail(:too_many_steps),
    do: "A pipeline excede o limite máximo de #{@max_steps} steps."

  def error_detail(:empty_steps), do: "A pipeline precisa declarar ao menos 1 step em steps[]."

  def error_detail(:invalid_step_key),
    do: "Step sem key/name válidos ou key fora do padrão ^[a-z0-9][a-z0-9_-]{0,63}$."

  def error_detail(:duplicate_step_key),
    do: "Chave de step duplicada em steps[]; cada key deve ser única."

  def error_detail(:empty_commands),
    do: "Step executável (sem approval ou uses) exige ao menos 1 comando não vazio em commands[]."

  def error_detail(:invalid_timeout),
    do: "timeout_seconds deve ser inteiro entre #{@min_timeout} e max_step_timeout."

  def error_detail(:invalid_approval),
    do:
      "Política approval inválida (esperado boolean ou objeto {roles, forbid_trigger_author, timeout_minutes})."

  def error_detail(:invalid_max_log_bytes),
    do: "max_log_bytes deve ser inteiro entre #{@min_step_log_bytes} e WALLY_MAX_LOG_BYTES."

  def error_detail(:invalid_retry),
    do: "Configuração retry inválida (max: 0..5, on: [\"exit_code\", \"timeout\"])."

  def error_detail(:invalid_reports),
    do: "Bloco reports inválido (esperado {\"junit\": [\"glob1\", ...]} com caminhos relativos)."

  def error_detail(:invalid_uses),
    do: "Referência uses inválida (esperado <template>@<versao_inteira>)."

  def error_detail(:unknown_template),
    do: "Template referenciado em uses não está publicado no catálogo."

  def error_detail(:invalid_template),
    do: "Definição de template inválida (verifique name, version >= 1 e steps)."

  def error_detail(:template_version_exists),
    do: "Esta versão de template já foi publicada e é imutável."

  def error_detail(:missing_template_input),
    do: "Placeholder ${{ with.<chave> }} do template não foi preenchido no step."

  def error_detail(:template_cycle),
    do: "Ciclo ou profundidade excessiva na expansão de templates uses."

  def error_detail(:invalid_with),
    do:
      "Mapa with inválido (só permitido junto de uses, com chaves ^[a-z][a-z0-9_]{0,63}$ e valores string, number ou boolean)."

  def error_detail(:invalid_plugin),
    do: "Definição de plugin inválida (verifique name, version >= 1, inputs tipados e steps)."

  def error_detail(:plugin_version_exists),
    do: "Esta versão de plugin já existe no catálogo (built-in ou publicada) e é imutável."

  def error_detail(:plugin_raw_interpolation_forbidden),
    do:
      "Plugins (kind='plugin') proíbem interpolação textual '${{' em commands ou encadeamento para templates brutos; consuma variáveis $WALLY_INPUT_* no shell."

  def error_detail(:missing_plugin_input),
    do: "Input obrigatório do plugin em with não foi informado e não possui default."

  def error_detail(:invalid_plugin_input),
    do:
      "Valor de input em with incompatível com o tipo, choices ou pattern declarados pelo plugin."

  def error_detail(:unknown_plugin_input),
    do: "Chave em with não existe no schema de inputs declarado pelo plugin."

  def error_detail(:invalid_provider),
    do: "Provedor SCM inválido (esperado github, gitlab, bitbucket ou azuredevops)."

  def error_detail(:invalid_source),
    do: "Bloco source ou parâmetro repo inválido (verifique provider, repo e revision sem '..')."

  def error_detail(:invalid_if),
    do: "Condição if inválida no step (esperado 'success', 'always' ou 'failure')."

  def error_detail(:invalid_path),
    do:
      "Caminho inválido ou fora da allowlist permitida (.wally.json, .wally/*.json, **/.wally.json, **/*.wally.json, sem '..')."

  def error_detail(:invalid_env),
    do:
      "Bloco env inválido (esperado mapa de até 64 strings UTF-8 <= 4 KiB sem chaves reservadas do sistema)."

  def error_detail(:invalid_jsonc),
    do: "Conteúdo JSON/JSONC malformado (verifique sintaxe, aspas ou comentários não fechados)."

  def error_detail(:not_cancellable),
    do: "O job ou run já está em estado terminal e não pode ser cancelado."

  def error_detail(:not_approvable),
    do: "O job não está aguardando aprovação manual (waiting_approval) ou o prazo expirou."

  def error_detail(:not_retriable),
    do: "Apenas jobs ativos em estado failed ou cancelled podem receber retry."

  def error_detail(:pipeline_busy),
    do: "A pipeline possui jobs em execução (running); cancele-os antes de excluir."

  def error_detail(:invalid_pipeline),
    do: "Definição de pipeline inválida (verifique name <= 80 chars, steps[] e tipos dos campos)."

  def error_detail(:invalid_network),
    do: "Campo network inválido no step (esperado 'none' ou 'egress')."

  def error_detail(:network_requires_image),
    do: "network='egress' exige que o step declare uma imagem OCI em image."

  def error_detail(:invalid_services),
    do: "Bloco services inválido no step (verifique alias, image e env dos sidecars)."

  def error_detail(:services_require_image),
    do: "Sidecars em services[] exigem que o step principal declare uma imagem OCI em image."

  def error_detail(:invalid_image),
    do: "Nome de imagem OCI inválido ou contendo '..'."

  def error_detail(:invalid_concurrency),
    do:
      "Bloco concurrency inválido (exige group não vazio <= 80 chars e cancel_in_progress booleano)."

  def error_detail(:invalid_on),
    do:
      "Filtro de eventos on inválido (chaves aceitas: push, merge_request, tag, paths e pipeline)."

  def error_detail(:invalid_schedule),
    do:
      "Agendamento inválido (defina apenas schedule.cron válido OU every_seconds >= 1, nunca ambos)."

  def error_detail(:invalid_trigger),
    do:
      "Disparo inválido (kind aceita 'manual' como padrão quando omitido, 'schedule' ou 'webhook')."

  def error_detail(:invalid_webhook),
    do: "Payload ou assinatura de webhook inválida para o provedor informado."

  def error_detail(:connector_not_configured),
    do:
      "Conector SCM aberto/não configurado; cadastre URL e token em Integrações ou variáveis WALLY_*."

  def error_detail(:gitops_readonly),
    do:
      "Pipeline vinculada com origin='git' é somente leitura na API/Studio; altere o arquivo .wally.json no repositório."

  def error_detail(:bind_conflict),
    do:
      "Conflito de bind: já existe outra pipeline vinculada ao mesmo (provider, repo, file_path)."

  def error_detail(:invalid_origin),
    do: "Campo origin inválido no bind (esperado 'studio' ou 'git')."

  def error_detail(:invalid_bind),
    do:
      "Bind inválido: origin='git' exige provider ('github' ou 'gitlab') e repo válidos; origin='studio' aceita par completo ou vazio."

  def error_detail(:pipeline_file_missing),
    do:
      "Arquivo de pipeline (.wally.json ou file_path vinculado) não encontrado no commit do repositório."

  def error_detail(:pipeline_file_invalid),
    do:
      "Arquivo de pipeline no repositório contém JSON/JSONC inválido ou viola o contrato da DAG."

  def error_detail(:pipeline_file_too_large),
    do: "Arquivo de pipeline no repositório excede o limite máximo de 64 KiB."

  def error_detail(:pipeline_repo_mismatch),
    do:
      "O repositório do payload do webhook não corresponde ao repositório vinculado na pipeline."

  def error_detail(:invalid_runs_on),
    do: "Lista runs_on inválida (esperado até 16 tags no formato ^[a-z0-9][a-z0-9._:-]{0,31}$)."

  def error_detail(:invalid_revision),
    do: "Revisão Git inválida (não pode iniciar com '-' nem conter '..' ou '@{')."

  def error_detail(:invalid_trigger_env),
    do: "Mapa env do disparo inválido (máx. 32 entradas com valores string UTF-8 <= 4 KiB)."

  def error_detail(:invalid_parameters),
    do: "Parâmetros declarados ou enviados são inválidos para esta pipeline."

  def error_detail(:invalid_parameter_value),
    do: "Valor de parâmetro incompatível com o tipo ou choices declarados na pipeline."

  def error_detail(:missing_parameter),
    do: "Parâmetro obrigatório sem default não foi informado no disparo."

  def error_detail(:parameter_secret_conflict),
    do: "Parâmetro colide com nome de segredo ativo no cofre para este escopo."

  def error_detail(:master_key_not_configured),
    do: "WALLY_MASTER_KEY não está configurada; defina a nova chave antes de executar o rekey."

  def error_detail(:rekey_decrypt_failed),
    do:
      "Falha ao decifrar um ou mais registros do cofre com WALLY_MASTER_KEY / WALLY_MASTER_KEY_PREVIOUS; rotação abortada sem alterar dados."

  def error_detail(:backup_failed),
    do: "Falha ao gerar o pacote atômico de hot-backup (.tgz) dos stores DETS."

  def error_detail(:invalid_extension),
    do:
      "Definição de extensão inválida (verifique slug, title, category, icon, data_source, widgets 1..12, hrefs '#/...' e actions 0..8)."

  def error_detail(:extension_exists),
    do: "Já existe uma extensão cadastrada com este slug."

  def error_detail(:builtin_extension_immutable),
    do: "Extensões built-in são imutáveis e não podem ser sobrescritas ou removidas."

  def error_detail(:invalid_extension_secret),
    do:
      "Segredo auth_secret inválido: exige segredo global existente no cofre com type='env', pipelines=[] e branches=[]."

  def error_detail(:invalid_extension_action),
    do: "Ação da extensão inválida ou inputs incompatíveis com o schema declarado."

  def error_detail(:extension_upstream_redirect_blocked),
    do: "Redirecionamento HTTP (3xx) do upstream da extensão bloqueado pela política anti-SSRF."

  def error_detail(:extension_response_too_large),
    do: "Resposta do upstream da extensão excedeu o limite máximo de 256 KiB (262144 bytes)."

  def error_detail(:extension_upstream_unreachable),
    do: "Falha de conexão ou timeout (4s) ao consultar o upstream HTTP da extensão."

  def error_detail(:extension_upstream_invalid_json),
    do: "O upstream HTTP da extensão retornou corpo JSON inválido."

  def error_detail(:extension_upstream_error),
    do: "O upstream HTTP da extensão respondeu com status fora da faixa 2xx."

  def error_detail(:mcp_mode_locked_by_env),
    do:
      "O modo operacional do servidor MCP está travado por WALLY_MCP_MODE_LOCKED=true no ambiente."

  def error_detail(:mcp_mode_forbidden),
    do:
      "Esta tool MCP requer um anel operacional superior ao WALLY_MCP_MODE ativo (read_only < author_only < full)."

  def error_detail(:invalid_mcp_mode),
    do: "Modo MCP inválido (esperado 'full', 'author_only' ou 'read_only')."

  def error_detail(:token_required_on_url_change),
    do:
      "Alteração de origin (scheme://host:port) da URL exige reenvio explícito da credencial/auth_secret."

  def error_detail(:invalid_matrix),
    do:
      "Bloco strategy.matrix inválido (verifique eixos ^[A-Za-z_][A-Za-z0-9_]{0,47}$, listas escalares, include/exclude, fail_fast booleano e max_parallel >= 1)."

  def error_detail(:matrix_empty),
    do: "A combinação efetiva de strategy.matrix após exclude/include resultou em 0 células."

  def error_detail(:matrix_too_large),
    do:
      "A expansão de strategy.matrix excede o limite de células (WALLY_MAX_MATRIX_CELLS) ou de steps por execução (WALLY_MAX_RUN_STEPS)."

  def error_detail(:unpinned_reusable_workflow),
    do:
      "Reusable workflow cross-repo exige ref imutável (@<sha_40_hex> ou @vX.Y.Z); branches mutáveis como @main ou @HEAD são proibidas."

  def error_detail(:reusable_workflow_fetch_failed),
    do: "Falha ao buscar o manifesto remoto do reusable workflow cross-repo no conector SCM."

  def error_detail(:dynamic_steps_not_allowed),
    do: "Emissão de .wally.child.json recusada: o step pai não declarou allow_dynamic_steps=true."

  def error_detail(:fork_dynamic_steps_forbidden),
    do:
      "Emissão dinâmica de child DAGs (.wally.child.json) é proibida em Merge/Pull Requests de fork."

  def error_detail(:dynamic_dag_too_deep),
    do: "Profundidade máxima de child DAGs dinâmicas excedida (limite: 2 níveis)."

  def error_detail(:dynamic_dag_step_budget_exceeded),
    do: "Orçamento máximo de steps acumulados por execução excedido (WALLY_MAX_RUN_STEPS)."

  def error_detail(:invalid_id_token_permission),
    do: "Permissão OIDC id_token inválida no step (esperado 'none' ou 'write')."

  def error_detail(:invalid_environment),
    do: "Campo environment inválido no step (esperado slug ^[a-z0-9][a-z0-9._-]{0,63}$)."

  def error_detail(:invalid_step_secrets),
    do:
      "Campo secrets inválido no step (esperado 'inherit' ou lista de nomes de segredos válidos)."

  def error_detail(:invalid_catalog),
    do: "Catálogo remoto de Marketplace inválido ou contendo blueprints malformados."

  def error_detail(:catalog_sync_failed),
    do: "Falha ao sincronizar o arquivo wally-marketplace.json do catálogo organizacional."

  def error_detail(:invalid_oidc_ticket),
    do: "Ticket de requisição OIDC ausente, malformado ou com assinatura inválida."

  def error_detail(:expired_oidc_ticket),
    do: "Ticket de requisição OIDC expirado."

  def error_detail(:fork_oidc_forbidden),
    do: "Emissão de id_token OIDC bloqueada por política Zero-Trust em execuções de Fork PR/MR."

  def error_detail(:oidc_permission_denied),
    do: "O step não declarou permissão id_token: 'write'."

  def error_detail(:job_not_running),
    do: "O job vinculado ao ticket OIDC não está mais em estado running."

  def error_detail(:invalid_audience),
    do: "Parâmetro audience OIDC ausente ou inválido (1..256 bytes UTF-8 limpos)."

  def error_detail(:unsupported_alg),
    do: "Algoritmo de assinatura OIDC não suportado (esperado RS256 ou EdDSA)."

  def error_detail(:oidc_keys_unavailable),
    do: "Chaves de assinatura OIDC temporariamente indisponíveis."

  def error_detail({:unknown_pipeline_field, field}) do
    hint = pipeline_field_typo_hint(field)

    "Campo desconhecido '#{field}' na raiz da pipeline." <>
      if(hint == "",
        do: " Campos customizados de extensão devem iniciar com 'x_'.",
        else: " " <> hint
      )
  end

  def error_detail({:unknown_step_field, step_key, field}) do
    hint = step_field_typo_hint(field)

    "Campo desconhecido '#{field}' no step '#{step_key}'." <>
      if(hint == "",
        do: " Campos customizados de extensão devem iniciar com 'x_'.",
        else: " " <> hint
      )
  end

  def error_detail(reason) do
    "Falha de validação ou estado (" <> error_code(reason) <> ")."
  end

  def to_json(value), do: json(value)

  @doc """
  Aplica os parâmetros tipados da pipeline no env do disparo.
  Pipeline sem `parameters` ignora o campo e devolve o env original.
  Valor inválido, default ausente em campo obrigatório ou colisão com segredo
  recusa o disparo. Segredo de mesmo nome vence e o parâmetro não entra no env.
  """
  def apply_pipeline_parameters(pipeline, parsed)
      when is_map(pipeline) and is_map(parsed) do
    defs = stored_parameters(pipeline)
    submitted = trigger_parameters(parsed)
    env = trigger_env(parsed)

    cond do
      defs == [] and submitted == %{} ->
        {:ok, env}

      defs == [] ->
        {:error, :invalid_parameters}

      not is_map(submitted) or is_struct(submitted) ->
        {:error, :invalid_parameters}

      true ->
        bind_parameter_values(defs, submitted, env, pipeline, parsed)
    end
  end

  def apply_pipeline_parameters(_, _), do: {:error, :invalid_parameters}

  @concurrency_group ~r/\A[A-Za-z0-9][A-Za-z0-9._\/-]{0,79}\z/

  defp raw_concurrency(attrs) when is_map(attrs) do
    cond do
      Map.has_key?(attrs, "concurrency") -> Map.get(attrs, "concurrency")
      Map.has_key?(attrs, :concurrency) -> Map.get(attrs, :concurrency)
      true -> nil
    end
  end

  defp concurrency_ok(nil), do: {:ok, nil}

  defp concurrency_ok(raw) when is_map(raw) and not is_struct(raw) do
    group = concurrency_field(raw, "group")

    cancel =
      case concurrency_field(raw, "cancel_in_progress") do
        nil -> false
        other -> other
      end

    with {:ok, group} <- concurrency_group_ok(group),
         true <- is_boolean(cancel) do
      {:ok, %{group: group, cancel_in_progress: cancel}}
    else
      _ -> {:error, :invalid_concurrency}
    end
  end

  defp concurrency_ok(_), do: {:error, :invalid_concurrency}

  def parse_acl_input(attrs) when is_map(attrs) do
    acl_ok(raw_acl(attrs))
  end

  def parse_runs_on(raw), do: runs_on_ok(raw)

  defp concurrency_group_ok(group) when is_binary(group) do
    trimmed = String.trim(group)
    probe = String.replace(trimmed, "${branch}", "branch")

    if byte_size(trimmed) in 1..80 and Regex.match?(@concurrency_group, probe) do
      {:ok, trimmed}
    else
      {:error, :invalid_concurrency}
    end
  end

  defp concurrency_group_ok(_), do: {:error, :invalid_concurrency}

  defp concurrency_field(map, key) when is_map(map) and is_binary(key) do
    atom =
      case key do
        "group" -> :group
        "cancel_in_progress" -> :cancel_in_progress
        _ -> nil
      end

    cond do
      Map.has_key?(map, key) -> Map.get(map, key)
      atom != nil and Map.has_key?(map, atom) -> Map.get(map, atom)
      true -> nil
    end
  end

  defp concurrency_canonical(pipeline) when is_map(pipeline) do
    case raw_concurrency(pipeline) do
      %{group: group, cancel_in_progress: flag} when is_binary(group) and is_boolean(flag) ->
        %{"cancel_in_progress" => flag, "group" => group}

      %{"group" => group, "cancel_in_progress" => flag}
      when is_binary(group) and is_boolean(flag) ->
        %{"cancel_in_progress" => flag, "group" => group}

      _ ->
        nil
    end
  end

  defp schema_ref_ok(nil), do: :ok
  defp schema_ref_ok(val) when is_binary(val) and byte_size(val) <= 512, do: :ok
  defp schema_ref_ok(_), do: {:error, :invalid_pipeline}

  defp raw_env(attrs) when is_map(attrs) do
    cond do
      Map.has_key?(attrs, "env") -> Map.get(attrs, "env")
      Map.has_key?(attrs, :env) -> Map.get(attrs, :env)
      true -> nil
    end
  end

  defp step_env_ok(nil), do: {:ok, %{}}
  defp step_env_ok(env) when env == %{}, do: {:ok, %{}}

  defp step_env_ok(env) when is_map(env) and not is_struct(env) do
    step_env_ok(env, false)
  end

  defp step_env_ok(_), do: {:error, :invalid_env}

  defp step_env_ok(nil, _allow_plugin_inputs?), do: {:ok, %{}}
  defp step_env_ok(env, _allow_plugin_inputs?) when env == %{}, do: {:ok, %{}}

  defp step_env_ok(env, allow_plugin_inputs?) when is_map(env) and not is_struct(env) do
    if map_size(env) > @max_step_env_entries do
      {:error, :invalid_env}
    else
      Enum.reduce_while(env, {:ok, %{}}, fn {key, value}, {:ok, acc} ->
        clean_key = to_string(key)
        allowed_runtime_input? = allow_plugin_inputs? and plugin_input_env_key?(clean_key)

        cond do
          not Regex.match?(@step_env_key, clean_key) or
              (reserved_step_env_key?(clean_key) and not allowed_runtime_input?) ->
            {:halt, {:error, :invalid_env}}

          not is_binary(value) ->
            {:halt, {:error, :invalid_env}}

          byte_size(value) > @max_trigger_env_val_bytes or not String.valid?(value) or
              String.contains?(value, <<0>>) ->
            {:halt, {:error, :invalid_env}}

          true ->
            {:cont, {:ok, Map.put(acc, clean_key, value)}}
        end
      end)
    end
  end

  defp step_env_ok(_, _allow_plugin_inputs?), do: {:error, :invalid_env}

  def reserved_step_env_key?(key) when is_binary(key) do
    up = String.upcase(key)

    up in [
      "PATH",
      "HOME",
      "USER",
      "LOGNAME",
      "SHELL",
      "PWD",
      "TMPDIR",
      "IFS",
      "ENV",
      "BASH_ENV",
      "PROMPT_COMMAND",
      "DATABASE_URL",
      "PGPASSWORD",
      "HTTP_PROXY",
      "HTTPS_PROXY",
      "ALL_PROXY",
      "NO_PROXY"
    ] or
      String.starts_with?(up, [
        "LD_",
        "DYLD_",
        "WALLY_",
        "AEGIS_",
        "SALUS_",
        "GIT_",
        "DOCKER_",
        "CONTAINER_",
        "CONTAINERS_",
        "PODMAN_",
        "SSH_",
        "HTTP_PROXY",
        "HTTPS_PROXY",
        "ALL_PROXY",
        "NO_PROXY",
        "SSL_",
        "CURL_"
      ])
  end

  def reserved_step_env_key?(_), do: true

  def valid_step_env_key?(key) when is_binary(key) do
    Regex.match?(@step_env_key, key) and not reserved_step_env_key?(key)
  end

  def valid_step_env_key?(_), do: false

  def plugin_input_env_key?(key) when is_binary(key) do
    byte_size(key) <= 64 and Regex.match?(@plugin_input_env_key, key)
  end

  def plugin_input_env_key?(_), do: false

  defp env_canonical(map) when is_map(map) do
    case raw_env(map) do
      env when is_map(env) and not is_struct(env) and map_size(env) > 0 ->
        Map.new(env, fn {k, v} -> {to_string(k), v} end)

      _ ->
        nil
    end
  end

  defp maybe_put_env(step, env) when is_map(env) and map_size(env) > 0 do
    Map.put(step, :env, env)
  end

  defp maybe_put_env(step, _), do: step

  defp name_ok(name) do
    trimmed = String.trim(name)
    if trimmed != "" and String.length(trimmed) <= 80, do: :ok, else: {:error, :invalid_pipeline}
  end

  defp normalize_steps([]), do: {:error, :empty_steps}
  defp normalize_steps(steps) when length(steps) > @max_steps, do: {:error, :too_many_steps}

  defp normalize_steps(steps) do
    Enum.reduce_while(steps, {:ok, []}, fn step, {:ok, acc} ->
      case normalize_step(step) do
        {:ok, normalized} -> {:cont, {:ok, acc ++ [normalized]}}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  @doc """
  Re-hidrata um step expandido persistido (preservando `WALLY_INPUT_*`, `WALLY_MATRIX_*`
  e metadados internos de matrix, child DAG e isolamento de segredos).
  """
  def hydrate_persisted_step(raw) when is_map(raw) and not is_struct(raw) do
    stringified = stringify_template_value(raw)
    needs_backup = Map.get(stringified, "needs") || []
    probe = Map.put(stringified, "needs", [])

    with {:ok, step} <- normalize_step(probe, true),
         {:ok, needs} <- needs_ok(needs_backup) do
      {:ok, Map.put(step, :needs, needs)}
    end
  end

  def hydrate_persisted_step(_), do: {:error, :invalid_step_key}

  defp normalize_step(%{key: key, name: name} = raw) when is_binary(key) and is_binary(name) do
    normalize_step(stringify_template_value(raw), has_persisted_runtime_meta?(raw))
  end

  defp normalize_step(%{"key" => key, "name" => _name} = raw) when is_binary(key) do
    normalize_step(raw, has_persisted_runtime_meta?(raw))
  end

  defp normalize_step(_), do: {:error, :invalid_step_key}

  defp normalize_step(%{"key" => key, "name" => name} = raw, persisted_runtime?)
       when is_binary(key) do
    commands = Map.get(raw, "commands", [])
    raw_uses = step_field(raw, "uses") || Map.get(raw, "uses")
    raw_with = step_field(raw, "with") || Map.get(raw, "with")

    with :ok <- key_ok(key),
         :ok <- step_fields_ok(raw, key),
         :ok <- text_ok(name),
         {:ok, uses} <- uses_ok(raw_uses),
         {:ok, with_map} <- with_ok(uses, raw_with),
         {:ok, strategy} <- WallyWest.Matrix.parse_strategy(step_field(raw, "strategy")),
         {:ok, allow_dynamic} <- allow_dynamic_steps_ok(step_field(raw, "allow_dynamic_steps")),
         {:ok, id_token, permissions} <-
           id_token_permissions_ok(step_field(raw, "id_token"), step_field(raw, "permissions")),
         {:ok, environment} <- environment_ok(step_field(raw, "environment")),
         {:ok, secrets} <- step_secrets_ok(step_field(raw, "secrets")),
         {:ok, runtime_meta} <- persisted_runtime_meta_ok(raw),
         {:ok, approval} <- approval_ok(Map.get(raw, "approval", false)),
         {:ok, cmds} <- commands_ok(commands, gate?(approval) or is_binary(uses)),
         {:ok, needs} <- needs_ok(raw["needs"] || []),
         {:ok, timeout} <- timeout_ok(raw["timeout_seconds"] || 60),
         {:ok, max_log_bytes} <- max_log_bytes_ok(step_field(raw, "max_log_bytes")),
         {:ok, image} <- image_ok(Map.get(raw, "image")),
         {:ok, network} <- network_ok(Map.get(raw, "network"), image),
         {:ok, services} <-
           services_ok(step_field(raw, "services") || Map.get(raw, "services"), image),
         {:ok, run_if} <- if_ok(raw["if"] || "success"),
         {:ok, continue} <- flag_ok(raw["continue_on_error"] || false),
         {:ok, paths} <- paths_ok(raw["paths"] || []),
         {:ok, cache} <- cache_ok(Map.get(raw, "cache")),
         {:ok, retry} <- retry_ok(Map.get(raw, "retry")),
         {:ok, reports} <- reports_ok(step_field(raw, "reports") || Map.get(raw, "reports")),
         {:ok, runs_on} <- step_runs_on_ok(raw_runs_on(raw), strategy, persisted_runtime?),
         {:ok, step_env} <- step_env_ok(raw_env(raw), persisted_runtime?),
         {:ok, source} <- source_ok(raw["source"]) do
      step = %{
        key: key,
        name: String.trim(name),
        image: image,
        commands: cmds,
        needs: needs,
        timeout_seconds: timeout,
        source: source,
        if: run_if,
        continue_on_error: continue,
        paths: paths,
        approval: approval,
        runs_on: runs_on
      }

      {:ok,
       step
       |> maybe_put_env(step_env)
       |> maybe_put_network(network)
       |> maybe_put_services(services)
       |> maybe_put_cache(cache)
       |> maybe_put_retry(retry)
       |> maybe_put_max_log_bytes(max_log_bytes)
       |> maybe_put_reports(reports)
       |> maybe_put_uses(uses, with_map)
       |> maybe_put_strategy(strategy)
       |> maybe_put_allow_dynamic_steps(allow_dynamic)
       |> maybe_put_id_token_permissions(id_token, permissions)
       |> maybe_put_environment(environment)
       |> maybe_put_step_secrets(secrets)
       |> Map.merge(runtime_meta)}
    end
  end

  defp normalize_step(_, _), do: {:error, :invalid_step_key}

  defp key_ok(key) do
    if Regex.match?(@key, key), do: :ok, else: {:error, :invalid_step_key}
  end

  defp pipeline_fields_ok(attrs) when is_map(attrs) do
    attrs
    |> Map.keys()
    |> Enum.map(&to_string/1)
    |> Enum.sort()
    |> Enum.find(fn k ->
      not MapSet.member?(@known_pipeline_keys, k) and not String.starts_with?(k, "x_")
    end)
    |> case do
      nil -> :ok
      unknown -> {:error, {:unknown_pipeline_field, unknown}}
    end
  end

  defp step_fields_ok(raw, step_key) when is_map(raw) do
    raw
    |> Map.keys()
    |> Enum.map(&to_string/1)
    |> Enum.sort()
    |> Enum.find(fn k ->
      not MapSet.member?(@known_step_keys, k) and not String.starts_with?(k, "x_")
    end)
    |> case do
      nil -> :ok
      unknown -> {:error, {:unknown_step_field, step_key, unknown}}
    end
  end

  @doc """
  Retorna avisos informativos para chaves de extensão `x_*` presentes no documento.
  """
  def extension_warnings(attrs) when is_map(attrs) do
    pipe_warns =
      attrs
      |> Map.keys()
      |> Enum.map(&to_string/1)
      |> Enum.sort()
      |> Enum.filter(&String.starts_with?(&1, "x_"))
      |> Enum.map(&"Campo de extensão '#{&1}' na raiz da pipeline é ignorado pelo motor.")

    step_warns =
      case Map.get(attrs, "steps") || Map.get(attrs, :steps) do
        steps when is_list(steps) ->
          Enum.flat_map(steps, fn
            step when is_map(step) ->
              sk = to_string(Map.get(step, "key") || Map.get(step, :key) || "?")

              step
              |> Map.keys()
              |> Enum.map(&to_string/1)
              |> Enum.sort()
              |> Enum.filter(&String.starts_with?(&1, "x_"))
              |> Enum.map(&"Campo de extensão '#{&1}' no step '#{sk}' é ignorado pelo motor.")

            _ ->
              []
          end)

        _ ->
          []
      end

    pipe_warns ++ step_warns
  end

  def extension_warnings(_), do: []

  defp pipeline_field_typo_hint(field) when field in ["variables", "environment"],
    do: "Para variáveis da pipeline, use 'env': {\"CHAVE\": \"valor\"}."

  defp pipeline_field_typo_hint(field) when field in ["jobs", "stages", "tasks"],
    do: "No Wally West, os nós da DAG são declarados em 'steps': [...]."

  defp pipeline_field_typo_hint(field) when field in ["trigger", "triggers", "events"],
    do: "Para gatilhos automáticos, use 'on', 'schedule' ou 'every_seconds'."

  defp pipeline_field_typo_hint(field) when field in ["tags", "runner", "runners"],
    do: "Para rotear para runners específicos, use 'runs_on': [\"tag\"]."

  defp pipeline_field_typo_hint(field) when field in ["retention", "history"],
    do: "Para retenção de execuções, use 'keep_runs' e/ou 'keep_days'."

  defp pipeline_field_typo_hint(_), do: ""

  defp step_field_typo_hint(field)
       when field in ["artifacts", "artifact", "artifact_paths", "outputs"],
       do: "Para arquivar artefatos entre steps, use 'paths': [\"caminho/relativo\"]."

  defp step_field_typo_hint(field) when field in ["script", "run", "cmd", "command"],
    do: "Para declarar comandos shell do step, use 'commands': [\"...\"]."

  defp step_field_typo_hint(field)
       when field in ["depends_on", "requires", "after", "dependencies"],
       do: "Para declarar dependências na DAG, use 'needs': [\"step_anterior\"]."

  defp step_field_typo_hint(field) when field in ["timeout", "timeout_minutes"],
    do: "No step, use 'timeout_seconds' (inteiro >= #{@min_timeout})."

  defp step_field_typo_hint("variables"),
    do: "Para variáveis do step, use 'env': {\"CHAVE\": \"valor\"}."

  defp step_field_typo_hint("allow_failure"),
    do: "Para não interromper a pipeline em falha, use 'continue_on_error': true."

  defp step_field_typo_hint("when"),
    do: "Para condição de execução do step, use 'if': \"success\" | \"always\" | \"failure\"."

  defp step_field_typo_hint(field) when field in ["tags", "runner", "runners"],
    do: "Para rotear o step por tags de runner, use 'runs_on': [\"tag\"]."

  defp step_field_typo_hint(_), do: ""

  defp text_ok(name) when is_binary(name) do
    trimmed = String.trim(name)
    if trimmed != "" and String.length(trimmed) <= 80, do: :ok, else: {:error, :invalid_pipeline}
  end

  defp text_ok(_), do: {:error, :invalid_pipeline}

  @doc """
  `approval: true` ou objeto de política marcam o step como gate.
  """
  def gate?(true), do: true
  def gate?(approval) when is_map(approval) and not is_struct(approval), do: true
  def gate?(_), do: false

  def gate_step?(step) when is_map(step) do
    gate?(Map.get(step, :approval, Map.get(step, "approval", false)))
  end

  def gate_step?(_), do: false

  def default_approval_policy do
    %{roles: [], forbid_trigger_author: false, timeout_minutes: nil}
  end

  def approval_policy(step) when is_map(step) do
    case Map.get(step, :approval, Map.get(step, "approval", false)) do
      true ->
        default_approval_policy()

      approval when is_map(approval) and not is_struct(approval) ->
        stored_approval_policy(approval)

      _ ->
        default_approval_policy()
    end
  end

  def approval_policy(_), do: default_approval_policy()

  defp commands_ok(_commands, true), do: {:ok, []}

  defp commands_ok(commands, false) when is_list(commands) do
    cmds = Enum.filter(commands, &(is_binary(&1) and String.trim(&1) != ""))
    if cmds == [], do: {:error, :empty_commands}, else: {:ok, Enum.map(cmds, &String.trim/1)}
  end

  defp commands_ok(_, _), do: {:error, :empty_commands}

  defp needs_ok(needs) when is_list(needs) do
    if Enum.all?(needs, &is_binary/1), do: {:ok, needs}, else: {:error, :unknown_dependency}
  end

  defp needs_ok(_), do: {:error, :unknown_dependency}

  defp timeout_ok(seconds) when is_integer(seconds) do
    max = max_step_timeout()

    if seconds >= @min_timeout and seconds <= max do
      {:ok, seconds}
    else
      {:error, :invalid_timeout}
    end
  end

  defp timeout_ok(_), do: {:error, :invalid_timeout}

  defp parse_max_step_timeout(n)
       when is_integer(n) and n >= @default_max_timeout and n <= @hard_max_timeout,
       do: n

  defp parse_max_step_timeout(raw) when is_binary(raw) do
    case Integer.parse(String.trim(raw)) do
      {n, ""} -> parse_max_step_timeout(n)
      _ -> @default_max_timeout
    end
  end

  defp parse_max_step_timeout(_), do: @default_max_timeout

  defp max_log_bytes_ok(nil), do: {:ok, nil}

  defp max_log_bytes_ok(n) when is_integer(n) do
    global = WallyWest.Queue.max_log_bytes()

    if n >= @min_step_log_bytes and n <= global do
      {:ok, n}
    else
      {:error, :invalid_max_log_bytes}
    end
  end

  defp max_log_bytes_ok(_), do: {:error, :invalid_max_log_bytes}

  defp step_field(map, key) when is_map(map) and is_binary(key) do
    atom =
      case key do
        "max_log_bytes" -> :max_log_bytes
        "reports" -> :reports
        "uses" -> :uses
        "with" -> :with
        "services" -> :services
        "strategy" -> :strategy
        "allow_dynamic_steps" -> :allow_dynamic_steps
        "id_token" -> :id_token
        "permissions" -> :permissions
        "environment" -> :environment
        "secrets" -> :secrets
        "matrix_group" -> :matrix_group
        "matrix_index" -> :matrix_index
        "matrix_total" -> :matrix_total
        "matrix_values" -> :matrix_values
        "matrix_fail_fast" -> :matrix_fail_fast
        "matrix_max_parallel" -> :matrix_max_parallel
        "dynamic_depth" -> :dynamic_depth
        "parent_step_key" -> :parent_step_key
        "allowed_secrets" -> :allowed_secrets
        _ -> nil
      end

    cond do
      Map.has_key?(map, key) -> Map.get(map, key)
      atom != nil and Map.has_key?(map, atom) -> Map.get(map, atom)
      true -> nil
    end
  end

  defp image_ok(nil), do: {:ok, nil}
  defp image_ok(""), do: {:ok, nil}

  defp image_ok(image) when is_binary(image) do
    trimmed = String.trim(image)
    if trimmed == "", do: {:ok, nil}, else: {:ok, trimmed}
  end

  defp image_ok(_), do: {:error, :invalid_pipeline}

  defp network_ok(nil, _image), do: {:ok, nil}
  defp network_ok("", _image), do: {:ok, nil}

  defp network_ok(value, image) when is_binary(value) do
    case String.trim(value) do
      "" ->
        {:ok, nil}

      "none" ->
        {:ok, nil}

      "egress" ->
        if is_binary(image) and image != "",
          do: {:ok, "egress"},
          else: {:error, :network_requires_image}

      _ ->
        {:error, :invalid_network}
    end
  end

  defp network_ok(_, _), do: {:error, :invalid_network}

  defp maybe_put_network(step, "egress"), do: Map.put(step, :network, "egress")
  defp maybe_put_network(step, _), do: step

  defp maybe_put_services(step, nil), do: step
  defp maybe_put_services(step, []), do: step
  defp maybe_put_services(step, services), do: Map.put(step, :services, services)

  defp services_ok(nil, _image), do: {:ok, nil}
  defp services_ok([], _image), do: {:ok, nil}

  defp services_ok(list, image) when is_list(list) do
    cond do
      not (is_binary(image) and image != "") ->
        {:error, :services_require_image}

      length(list) > @max_services ->
        {:error, :too_many_services}

      true ->
        parse_service_list(list)
    end
  end

  defp services_ok(_, _), do: {:error, :invalid_services}

  defp parse_service_list(list) do
    Enum.reduce_while(list, {:ok, {[], MapSet.new()}}, fn item, {:ok, {acc, seen}} ->
      case normalize_service(item) do
        {:ok, parsed} ->
          if MapSet.member?(seen, parsed.alias) do
            {:halt, {:error, :duplicate_service_alias}}
          else
            {:cont, {:ok, {acc ++ [parsed], MapSet.put(seen, parsed.alias)}}}
          end

        {:error, _} = err ->
          {:halt, err}
      end
    end)
    |> case do
      {:ok, {parsed, _seen}} -> {:ok, parsed}
      error -> error
    end
  end

  defp normalize_service(raw) when is_map(raw) and not is_struct(raw) do
    alias_name = service_field(raw, "alias")
    image = service_field(raw, "image")
    env = service_field(raw, "env")

    with {:ok, alias_name} <- service_alias_ok(alias_name),
         {:ok, image} <- service_image_ok(image),
         {:ok, env} <- service_env_ok(env) do
      parsed = %{alias: alias_name, image: image}

      if env == %{} do
        {:ok, parsed}
      else
        {:ok, Map.put(parsed, :env, env)}
      end
    end
  end

  defp normalize_service(_), do: {:error, :invalid_services}

  defp service_alias_ok(name) when is_binary(name) do
    trimmed = String.trim(name)

    if Regex.match?(@service_alias, trimmed) do
      {:ok, trimmed}
    else
      {:error, :invalid_service_alias}
    end
  end

  defp service_alias_ok(_), do: {:error, :invalid_service_alias}

  defp service_image_ok(image) when is_binary(image) do
    trimmed = String.trim(image)

    if trimmed != "" and Regex.match?(@image_regex, trimmed) and
         not String.contains?(trimmed, "..") do
      {:ok, trimmed}
    else
      {:error, :invalid_image}
    end
  end

  defp service_image_ok(_), do: {:error, :invalid_image}

  defp service_env_ok(nil), do: {:ok, %{}}
  defp service_env_ok(env) when env == %{}, do: {:ok, %{}}

  defp service_env_ok(env) when is_map(env) and not is_struct(env) do
    if map_size(env) > @max_service_env_entries do
      {:error, :invalid_services}
    else
      Enum.reduce_while(env, {:ok, %{}}, fn {key, value}, {:ok, acc} ->
        clean_key = to_string(key)

        cond do
          not Regex.match?(@service_env_key, clean_key) or
              reserved_service_env_key?(clean_key) ->
            {:halt, {:error, :invalid_services}}

          not is_binary(value) ->
            {:halt, {:error, :invalid_services}}

          byte_size(value) > @max_trigger_env_val_bytes or not String.valid?(value) or
              String.contains?(value, ["\r", "\n", <<0>>]) ->
            {:halt, {:error, :invalid_services}}

          true ->
            {:cont, {:ok, Map.put(acc, clean_key, value)}}
        end
      end)
    end
  end

  defp service_env_ok(_), do: {:error, :invalid_services}

  def reserved_service_env_key?(key) when is_binary(key) do
    up = String.upcase(key)

    up in ["PATH", "BASH_ENV", "ENV", "PROMPT_COMMAND"] or
      String.starts_with?(up, [
        "LD_",
        "DYLD_",
        "WALLY_",
        "AEGIS_",
        "SALUS_",
        "GIT_",
        "DOCKER_",
        "CONTAINER_",
        "CONTAINERS_",
        "PODMAN_"
      ])
  end

  def reserved_service_env_key?(_), do: true

  defp service_field(map, key) when is_map(map) and is_binary(key) do
    atom =
      case key do
        "alias" -> :alias
        "image" -> :image
        "env" -> :env
        _ -> nil
      end

    cond do
      Map.has_key?(map, key) -> Map.get(map, key)
      atom != nil and Map.has_key?(map, atom) -> Map.get(map, atom)
      true -> nil
    end
  end

  defp maybe_put_cache(step, nil), do: step
  defp maybe_put_cache(step, cache), do: Map.put(step, :cache, cache)

  defp maybe_put_retry(step, nil), do: step
  defp maybe_put_retry(step, retry), do: Map.put(step, :retry, retry)

  defp maybe_put_max_log_bytes(step, nil), do: step
  defp maybe_put_max_log_bytes(step, n), do: Map.put(step, :max_log_bytes, n)

  defp maybe_put_reports(step, nil), do: step
  defp maybe_put_reports(step, reports), do: Map.put(step, :reports, reports)

  defp maybe_put_uses(step, nil, _with_map), do: step

  defp maybe_put_uses(step, uses, with_map) when is_binary(uses) do
    step = Map.put(step, :uses, uses)

    if is_map(with_map) and map_size(with_map) > 0 do
      Map.put(step, :with, with_map)
    else
      step
    end
  end

  defp maybe_put_strategy(step, nil), do: step

  defp maybe_put_strategy(step, strategy) when is_map(strategy),
    do: Map.put(step, :strategy, strategy)

  defp maybe_put_allow_dynamic_steps(step, true), do: Map.put(step, :allow_dynamic_steps, true)
  defp maybe_put_allow_dynamic_steps(step, _), do: step

  defp maybe_put_id_token_permissions(step, id_token, permissions) do
    step =
      if id_token == "write" do
        Map.put(step, :id_token, "write")
      else
        step
      end

    if is_map(permissions) and Map.get(permissions, "id_token") == "write" do
      Map.put(step, :permissions, permissions)
    else
      step
    end
  end

  defp maybe_put_environment(step, nil), do: step

  defp maybe_put_environment(step, env_name) when is_binary(env_name),
    do: Map.put(step, :environment, env_name)

  defp maybe_put_step_secrets(step, nil), do: step
  defp maybe_put_step_secrets(step, secrets), do: Map.put(step, :secrets, secrets)

  defp allow_dynamic_steps_ok(nil), do: {:ok, false}
  defp allow_dynamic_steps_ok(flag) when is_boolean(flag), do: {:ok, flag}
  defp allow_dynamic_steps_ok(_), do: {:error, :invalid_pipeline}

  defp id_token_permissions_ok(raw_id_token, raw_permissions) do
    with {:ok, direct_val, has_direct?} <- parse_id_token_val(raw_id_token),
         {:ok, perm_val, perm_map, has_perm?} <- parse_permissions_map(raw_permissions) do
      if has_direct? and has_perm? and direct_val != perm_val do
        {:error, :invalid_id_token_permission}
      else
        effective =
          cond do
            direct_val == "write" or perm_val == "write" -> "write"
            true -> "none"
          end

        {:ok, effective, perm_map}
      end
    end
  end

  defp parse_id_token_val(nil), do: {:ok, "none", false}
  defp parse_id_token_val("none"), do: {:ok, "none", true}
  defp parse_id_token_val("write"), do: {:ok, "write", true}
  defp parse_id_token_val(_), do: {:error, :invalid_id_token_permission}

  defp parse_permissions_map(nil), do: {:ok, "none", nil, false}

  defp parse_permissions_map(raw) when is_map(raw) and not is_struct(raw) do
    keys = raw |> Map.keys() |> Enum.map(&to_string/1)

    if Enum.any?(keys, &(&1 != "id_token")) do
      {:error, :invalid_id_token_permission}
    else
      val =
        cond do
          Map.has_key?(raw, "id_token") -> Map.get(raw, "id_token")
          Map.has_key?(raw, :id_token) -> Map.get(raw, :id_token)
          true -> "none"
        end

      case val do
        v when v in ["none", "write"] ->
          {:ok, v, %{"id_token" => v},
           Map.has_key?(raw, "id_token") or Map.has_key?(raw, :id_token)}

        _ ->
          {:error, :invalid_id_token_permission}
      end
    end
  end

  defp parse_permissions_map(_), do: {:error, :invalid_id_token_permission}

  defp environment_ok(nil), do: {:ok, nil}

  defp environment_ok(raw) when is_binary(raw) do
    trimmed = String.trim(raw)

    cond do
      trimmed == "" -> {:ok, nil}
      Regex.match?(@environment_slug, trimmed) -> {:ok, trimmed}
      true -> {:error, :invalid_environment}
    end
  end

  defp environment_ok(_), do: {:error, :invalid_environment}

  defp step_secrets_ok(nil), do: {:ok, nil}
  defp step_secrets_ok("inherit"), do: {:ok, "inherit"}
  defp step_secrets_ok(:inherit), do: {:ok, "inherit"}
  defp step_secrets_ok([]), do: {:ok, []}

  defp step_secrets_ok(list) when is_list(list) and length(list) <= @max_step_secrets do
    Enum.reduce_while(list, {:ok, []}, fn
      item, {:ok, acc} when is_binary(item) ->
        trimmed = String.trim(item)

        if Regex.match?(@step_secret_name, trimmed) and
             not WallyWest.Integrations.reserved_env_name?(trimmed) do
          {:cont, {:ok, [trimmed | acc]}}
        else
          {:halt, {:error, :invalid_step_secrets}}
        end

      _, _ ->
        {:halt, {:error, :invalid_step_secrets}}
    end)
    |> case do
      {:ok, rev} -> {:ok, rev |> Enum.reverse() |> Enum.uniq()}
      err -> err
    end
  end

  defp step_secrets_ok(_), do: {:error, :invalid_step_secrets}

  defp has_persisted_runtime_meta?(raw) when is_map(raw) do
    Enum.any?(
      ~w(matrix_group matrix_index matrix_total matrix_values dynamic_depth parent_step_key allowed_secrets),
      fn k -> not is_nil(step_field(raw, k)) end
    )
  end

  defp persisted_runtime_meta_ok(raw) when is_map(raw) do
    with {:ok, m_group} <- opt_key_meta_ok(step_field(raw, "matrix_group")),
         {:ok, m_idx} <- opt_non_neg_int_ok(step_field(raw, "matrix_index")),
         {:ok, m_tot} <- opt_pos_int_ok(step_field(raw, "matrix_total")),
         {:ok, m_vals} <- opt_matrix_values_ok(step_field(raw, "matrix_values")),
         {:ok, m_ff} <- opt_bool_ok(step_field(raw, "matrix_fail_fast")),
         {:ok, m_mp} <- opt_pos_int_ok(step_field(raw, "matrix_max_parallel")),
         {:ok, d_depth} <- opt_non_neg_int_ok(step_field(raw, "dynamic_depth")),
         {:ok, p_key} <- opt_key_meta_ok(step_field(raw, "parent_step_key")),
         {:ok, allowed_sec} <- opt_allowed_secrets_ok(step_field(raw, "allowed_secrets")) do
      meta =
        %{}
        |> maybe_put_meta(:matrix_group, m_group)
        |> maybe_put_meta(:matrix_index, m_idx)
        |> maybe_put_meta(:matrix_total, m_tot)
        |> maybe_put_meta(:matrix_values, m_vals)
        |> maybe_put_meta(:matrix_fail_fast, m_ff)
        |> maybe_put_meta(:matrix_max_parallel, m_mp)
        |> maybe_put_meta(:dynamic_depth, d_depth)
        |> maybe_put_meta(:parent_step_key, p_key)
        |> maybe_put_meta(:allowed_secrets, allowed_sec)

      {:ok, meta}
    end
  end

  defp maybe_put_meta(map, _key, nil), do: map
  defp maybe_put_meta(map, key, val), do: Map.put(map, key, val)

  defp opt_key_meta_ok(nil), do: {:ok, nil}

  defp opt_key_meta_ok(k) when is_binary(k) do
    if Regex.match?(@key, k), do: {:ok, k}, else: {:error, :invalid_step_key}
  end

  defp opt_key_meta_ok(_), do: {:error, :invalid_step_key}

  defp opt_non_neg_int_ok(nil), do: {:ok, nil}
  defp opt_non_neg_int_ok(n) when is_integer(n) and n >= 0, do: {:ok, n}
  defp opt_non_neg_int_ok(_), do: {:error, :invalid_pipeline}

  defp opt_pos_int_ok(nil), do: {:ok, nil}
  defp opt_pos_int_ok(n) when is_integer(n) and n >= 1, do: {:ok, n}
  defp opt_pos_int_ok(_), do: {:error, :invalid_pipeline}

  defp opt_bool_ok(nil), do: {:ok, nil}
  defp opt_bool_ok(b) when is_boolean(b), do: {:ok, b}
  defp opt_bool_ok(_), do: {:error, :invalid_pipeline}

  defp opt_matrix_values_ok(nil), do: {:ok, nil}

  defp opt_matrix_values_ok(m) when is_map(m) and not is_struct(m) do
    if map_size(m) <= 64 and
         Enum.all?(m, fn {k, v} ->
           ks = to_string(k)
           ks != "" and is_binary(v) and String.valid?(v) and not String.contains?(v, <<0>>)
         end) do
      {:ok, Map.new(m, fn {k, v} -> {to_string(k), v} end)}
    else
      {:error, :invalid_matrix}
    end
  end

  defp opt_matrix_values_ok(_), do: {:error, :invalid_matrix}

  defp opt_allowed_secrets_ok(nil), do: {:ok, nil}
  defp opt_allowed_secrets_ok(:none), do: {:ok, :none}
  defp opt_allowed_secrets_ok("none"), do: {:ok, :none}
  defp opt_allowed_secrets_ok(:inherit), do: {:ok, :inherit}
  defp opt_allowed_secrets_ok("inherit"), do: {:ok, :inherit}

  defp opt_allowed_secrets_ok(list) when is_list(list) do
    case step_secrets_ok(list) do
      {:ok, []} -> {:ok, :none}
      {:ok, cleaned} -> {:ok, cleaned}
      {:error, _} = err -> err
    end
  end

  defp opt_allowed_secrets_ok(_), do: {:error, :invalid_step_secrets}

  defp uses_ok(nil), do: {:ok, nil}
  defp uses_ok(""), do: {:ok, nil}

  defp uses_ok(uses) when is_binary(uses) do
    trimmed = String.trim(uses)

    cond do
      trimmed == "" ->
        {:ok, nil}

      WallyWest.ReusableWorkflow.cross_repo_ref?(trimmed) ->
        case WallyWest.ReusableWorkflow.parse_ref(trimmed) do
          {:ok, _} -> {:ok, trimmed}
          {:error, _} = err -> err
        end

      true ->
        case parse_uses(trimmed) do
          {:ok, name, version} -> {:ok, "#{name}@#{version}"}
          {:error, _} = err -> err
        end
    end
  end

  defp uses_ok(_), do: {:error, :invalid_uses}

  defp with_ok(nil, nil), do: {:ok, %{}}
  defp with_ok(nil, with_map) when with_map == %{}, do: {:ok, %{}}
  defp with_ok(nil, _), do: {:error, :invalid_with}

  defp with_ok(uses, nil) when is_binary(uses), do: {:ok, %{}}

  defp with_ok(uses, with_map)
       when is_binary(uses) and is_map(with_map) and not is_struct(with_map) do
    if map_size(with_map) > @max_with_entries do
      {:error, :invalid_with}
    else
      Enum.reduce_while(with_map, {:ok, %{}}, fn {key, value}, {:ok, acc} ->
        clean_key = to_string(key)

        cond do
          not Regex.match?(@with_key, clean_key) ->
            {:halt, {:error, :invalid_with}}

          not valid_with_value?(value) ->
            {:halt, {:error, :invalid_with}}

          true ->
            {:cont, {:ok, Map.put(acc, clean_key, value)}}
        end
      end)
    end
  end

  defp with_ok(_, _), do: {:error, :invalid_with}

  defp valid_with_value?(value) when is_binary(value) do
    byte_size(value) <= @max_with_value_bytes and String.valid?(value) and
      not String.contains?(value, <<0>>)
  end

  defp valid_with_value?(value) when is_boolean(value), do: true
  defp valid_with_value?(value) when is_integer(value), do: true
  defp valid_with_value?(value) when is_float(value), do: true
  defp valid_with_value?(_), do: false

  defp template_name_ok(name) when is_binary(name) do
    trimmed = String.trim(name)

    if Regex.match?(@template_name, trimmed) do
      {:ok, trimmed}
    else
      {:error, :invalid_template}
    end
  end

  defp template_version_ok(version) when is_integer(version) and version >= 1, do: {:ok, version}

  defp template_version_ok(version) when is_binary(version) do
    case Integer.parse(String.trim(version)) do
      {n, ""} when n >= 1 -> {:ok, n}
      _ -> {:error, :invalid_template}
    end
  end

  defp template_version_ok(_), do: {:error, :invalid_template}

  defp stringify_template_steps(steps) do
    Enum.map(steps, fn
      step when is_map(step) ->
        Map.new(step, fn {k, v} -> {to_string(k), stringify_template_value(v)} end)

      other ->
        other
    end)
  end

  defp stringify_template_value(value) when is_map(value) and not is_struct(value) do
    Map.new(value, fn {k, v} -> {to_string(k), stringify_template_value(v)} end)
  end

  defp stringify_template_value(value) when is_list(value),
    do: Enum.map(value, &stringify_template_value/1)

  defp stringify_template_value(value), do: value

  defp reports_ok(nil), do: {:ok, nil}

  defp reports_ok(raw) when is_map(raw) and not is_struct(raw) do
    keys =
      raw
      |> Map.keys()
      |> Enum.map(&to_string/1)
      |> Enum.uniq()

    junit = Map.get(raw, "junit") || Map.get(raw, :junit)

    cond do
      keys != ["junit"] ->
        {:error, :invalid_reports}

      not is_list(junit) or junit == [] or length(junit) > @max_junit_globs ->
        {:error, :invalid_reports}

      true ->
        cleaned =
          junit
          |> Enum.filter(&is_binary/1)
          |> Enum.map(&String.trim/1)

        if length(cleaned) == length(junit) and Enum.all?(cleaned, &junit_glob_ok?/1) do
          {:ok, %{junit: cleaned}}
        else
          {:error, :invalid_reports}
        end
    end
  end

  defp reports_ok(_), do: {:error, :invalid_reports}

  defp junit_glob_ok?(glob) when is_binary(glob) do
    glob != "" and WallyWest.Artifacts.relative_path?(glob) and
      not String.contains?(glob, <<0>>) and not String.starts_with?(glob, "\\")
  end

  defp junit_glob_ok?(_), do: false

  defp retry_ok(nil), do: {:ok, nil}

  defp retry_ok(raw) when is_map(raw) and not is_struct(raw) do
    max = retry_field(raw, "max")
    on = retry_field(raw, "on")

    with true <- is_integer(max) and max >= 0 and max <= 5,
         true <- is_list(on),
         true <- Enum.all?(on, &(&1 in ["exit_code", "timeout"])) do
      {:ok, %{max: max, on: Enum.uniq(on)}}
    else
      _ -> {:error, :invalid_retry}
    end
  end

  defp retry_ok(_), do: {:error, :invalid_retry}

  defp retry_field(map, "max") do
    cond do
      Map.has_key?(map, "max") -> Map.get(map, "max")
      Map.has_key?(map, :max) -> Map.get(map, :max)
      true -> nil
    end
  end

  defp retry_field(map, "on") do
    cond do
      Map.has_key?(map, "on") -> Map.get(map, "on")
      Map.has_key?(map, :on) -> Map.get(map, :on)
      true -> nil
    end
  end

  defp cache_ok(nil), do: {:ok, nil}

  defp cache_ok(%{"key_files" => key_files, "paths" => paths}) do
    with {:ok, key_files} <- paths_ok(key_files),
         {:ok, paths} <- paths_ok(paths),
         true <- key_files != [] and paths != [] do
      {:ok, %{key_files: key_files, paths: paths}}
    else
      _ -> {:error, :invalid_path}
    end
  end

  defp cache_ok(_), do: {:error, :invalid_path}

  defp if_ok(value) when value in ["success", "always", "failure"], do: {:ok, value}
  defp if_ok(_), do: {:error, :invalid_if}

  defp flag_ok(true), do: {:ok, true}
  defp flag_ok(false), do: {:ok, false}
  defp flag_ok(_), do: {:error, :invalid_pipeline}

  defp approval_ok(nil), do: {:ok, false}
  defp approval_ok(false), do: {:ok, false}
  defp approval_ok(true), do: {:ok, true}

  defp approval_ok(raw) when is_map(raw) and not is_struct(raw) do
    with {:ok, roles} <- approval_roles_ok(approval_field(raw, "roles")),
         {:ok, forbid} <- approval_forbid_ok(approval_field(raw, "forbid_trigger_author")),
         {:ok, timeout} <- approval_timeout_ok(approval_field(raw, "timeout_minutes")) do
      policy = %{roles: roles, forbid_trigger_author: forbid}

      policy =
        if is_integer(timeout) do
          Map.put(policy, :timeout_minutes, timeout)
        else
          policy
        end

      {:ok, policy}
    end
  end

  defp approval_ok(_), do: {:error, :invalid_approval}

  defp approval_roles_ok(nil), do: {:ok, []}
  defp approval_roles_ok([]), do: {:ok, []}

  defp approval_roles_ok(roles) when is_list(roles) do
    cleaned =
      roles
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&String.trim/1)

    if length(cleaned) == length(roles) and length(cleaned) <= @max_approval_roles and
         Enum.all?(cleaned, &Regex.match?(@approval_role, &1)) do
      {:ok, Enum.uniq(cleaned)}
    else
      {:error, :invalid_approval}
    end
  end

  defp approval_roles_ok(_), do: {:error, :invalid_approval}

  defp approval_forbid_ok(nil), do: {:ok, false}
  defp approval_forbid_ok(true), do: {:ok, true}
  defp approval_forbid_ok(false), do: {:ok, false}
  defp approval_forbid_ok(_), do: {:error, :invalid_approval}

  defp approval_timeout_ok(nil), do: {:ok, nil}

  defp approval_timeout_ok(minutes)
       when is_integer(minutes) and minutes >= @min_approval_timeout_minutes and
              minutes <= @max_approval_timeout_minutes,
       do: {:ok, minutes}

  defp approval_timeout_ok(_), do: {:error, :invalid_approval}

  defp approval_field(map, key) when is_map(map) and is_binary(key) do
    atom =
      case key do
        "roles" -> :roles
        "forbid_trigger_author" -> :forbid_trigger_author
        "timeout_minutes" -> :timeout_minutes
        _ -> nil
      end

    cond do
      Map.has_key?(map, key) -> Map.get(map, key)
      atom != nil and Map.has_key?(map, atom) -> Map.get(map, atom)
      true -> nil
    end
  end

  defp stored_approval_policy(approval) when is_map(approval) do
    roles =
      case approval_field(approval, "roles") do
        list when is_list(list) -> Enum.map(list, &to_string/1)
        _ -> []
      end

    timeout =
      case approval_field(approval, "timeout_minutes") do
        n when is_integer(n) -> n
        _ -> nil
      end

    %{
      roles: roles,
      forbid_trigger_author: approval_field(approval, "forbid_trigger_author") == true,
      timeout_minutes: timeout
    }
  end

  defp paths_ok(paths) when is_list(paths) do
    if Enum.all?(paths, &path_ok?/1),
      do: {:ok, Enum.map(paths, &String.trim/1)},
      else: {:error, :invalid_path}
  end

  defp paths_ok(_), do: {:error, :invalid_path}

  defp path_ok?(path), do: WallyWest.Artifacts.relative_path?(path)

  defp every_ok(nil), do: {:ok, nil}
  defp every_ok(seconds) when is_integer(seconds) and seconds >= 1, do: {:ok, seconds}
  defp every_ok(_), do: {:error, :invalid_schedule}

  defp exclusive_agenda(every, schedule) when is_integer(every) and is_map(schedule),
    do: {:error, :invalid_schedule}

  defp exclusive_agenda(_, _), do: :ok

  defp raw_schedule(attrs) when is_map(attrs) do
    cond do
      Map.has_key?(attrs, "schedule") -> Map.get(attrs, "schedule")
      Map.has_key?(attrs, :schedule) -> Map.get(attrs, :schedule)
      true -> nil
    end
  end

  defp schedule_canonical(pipeline) when is_map(pipeline) do
    case raw_schedule(pipeline) do
      schedule when is_map(schedule) and not is_struct(schedule) ->
        cron = Map.get(schedule, :cron) || Map.get(schedule, "cron")
        timezone = Map.get(schedule, :timezone) || Map.get(schedule, "timezone")

        if is_binary(cron) and cron != "" do
          %{
            "cron" => cron,
            "timezone" =>
              if(is_binary(timezone) and timezone != "",
                do: timezone,
                else: WallyWest.Cron.default_timezone()
              )
          }
        else
          nil
        end

      _ ->
        nil
    end
  end

  defp branches_ok(branches) when is_list(branches) do
    if Enum.all?(branches, &is_binary/1),
      do: {:ok, Enum.map(branches, &String.trim/1)},
      else: {:error, :invalid_pipeline}
  end

  defp branches_ok(_), do: {:error, :invalid_pipeline}

  @on_events ~w(push merge_request tag)
  @on_keys ~w(push merge_request tag paths pipeline)
  @max_on_patterns 32
  @pipeline_on_status "success"

  defp raw_on(attrs) when is_map(attrs) do
    cond do
      Map.has_key?(attrs, "on") -> Map.get(attrs, "on")
      Map.has_key?(attrs, :on) -> Map.get(attrs, :on)
      true -> nil
    end
  end

  defp on_ok(nil), do: {:ok, nil}

  defp on_ok(raw) when is_map(raw) and not is_struct(raw) do
    keys =
      raw
      |> Map.keys()
      |> Enum.map(&to_string/1)

    if keys == [] or Enum.any?(keys, &(&1 not in @on_keys)) do
      {:error, :invalid_on}
    else
      Enum.reduce_while(@on_events, {:ok, %{}}, fn event, {:ok, acc} ->
        case on_patterns(raw, event) do
          :missing ->
            {:cont, {:ok, acc}}

          {:ok, patterns} ->
            {:cont, {:ok, Map.put(acc, event, patterns)}}

          :error ->
            {:halt, {:error, :invalid_on}}
        end
      end)
      |> put_paths_on(raw)
      |> put_pipeline_on(raw)
      |> case do
        {:ok, parsed} when map_size(parsed) > 0 -> {:ok, parsed}
        {:ok, _} -> {:error, :invalid_on}
        error -> error
      end
    end
  end

  defp on_ok(_), do: {:error, :invalid_on}

  defp on_patterns(raw, event) do
    atom =
      case event do
        "push" -> :push
        "merge_request" -> :merge_request
        "tag" -> :tag
      end

    cond do
      Map.has_key?(raw, event) -> parse_on_patterns(Map.get(raw, event))
      Map.has_key?(raw, atom) -> parse_on_patterns(Map.get(raw, atom))
      true -> :missing
    end
  end

  defp parse_on_patterns(patterns) when is_list(patterns) do
    cleaned =
      patterns
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    if length(cleaned) == length(patterns) and length(cleaned) <= @max_on_patterns and
         Enum.all?(cleaned, &on_pattern_ok?/1) do
      {:ok, cleaned}
    else
      :error
    end
  end

  defp parse_on_patterns(_), do: :error

  defp on_pattern_ok?(pattern) do
    String.length(pattern) <= 128 and not String.contains?(pattern, "..") and
      Regex.match?(~r/\A[A-Za-z0-9*][A-Za-z0-9._\/*?-]{0,127}\z/, pattern)
  end

  defp put_paths_on({:error, _} = error, _raw), do: error

  defp put_paths_on({:ok, parsed}, raw) do
    cond do
      Map.has_key?(raw, "paths") ->
        case parse_on_path_patterns(Map.get(raw, "paths")) do
          {:ok, patterns} -> {:ok, Map.put(parsed, "paths", patterns)}
          :error -> {:error, :invalid_on}
        end

      Map.has_key?(raw, :paths) ->
        case parse_on_path_patterns(Map.get(raw, :paths)) do
          {:ok, patterns} -> {:ok, Map.put(parsed, "paths", patterns)}
          :error -> {:error, :invalid_on}
        end

      true ->
        {:ok, parsed}
    end
  end

  defp parse_on_path_patterns(patterns) when is_list(patterns) do
    cleaned =
      patterns
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    if cleaned != [] and length(cleaned) == length(patterns) and
         length(cleaned) <= @max_on_patterns and Enum.all?(cleaned, &on_path_pattern_ok?/1) do
      {:ok, cleaned}
    else
      :error
    end
  end

  defp parse_on_path_patterns(_), do: :error

  defp on_path_pattern_ok?(pattern) do
    String.length(pattern) <= 128 and
      not String.starts_with?(pattern, "/") and
      not String.contains?(pattern, ["..", "\\", <<0>>]) and
      Regex.match?(~r/\A[A-Za-z0-9._*?-][A-Za-z0-9._\/*?-]{0,127}\z/, pattern)
  end

  defp put_pipeline_on({:error, _} = error, _raw), do: error

  defp put_pipeline_on({:ok, parsed}, raw) do
    case pipeline_on(raw) do
      :missing -> {:ok, parsed}
      {:ok, pipeline_on} -> {:ok, Map.put(parsed, "pipeline", pipeline_on)}
      :error -> {:error, :invalid_on}
    end
  end

  defp pipeline_on(raw) do
    cond do
      Map.has_key?(raw, "pipeline") -> parse_pipeline_on(Map.get(raw, "pipeline"))
      Map.has_key?(raw, :pipeline) -> parse_pipeline_on(Map.get(raw, :pipeline))
      true -> :missing
    end
  end

  defp parse_pipeline_on(raw) when is_map(raw) and not is_struct(raw) do
    keys =
      raw
      |> Map.keys()
      |> Enum.map(&to_string/1)
      |> Enum.uniq()

    id = pipeline_on_field(raw, "id")
    status = pipeline_on_field(raw, "status")

    cond do
      keys -- ["id", "status"] != [] ->
        :error

      not is_binary(id) or String.trim(id) == "" or String.length(String.trim(id)) > 80 ->
        :error

      status != @pipeline_on_status ->
        :error

      true ->
        {:ok, %{"id" => String.trim(id), "status" => @pipeline_on_status}}
    end
  end

  defp parse_pipeline_on(_), do: :error

  defp pipeline_on_field(map, "id") do
    cond do
      Map.has_key?(map, "id") -> Map.get(map, "id")
      Map.has_key?(map, :id) -> Map.get(map, :id)
      true -> nil
    end
  end

  defp pipeline_on_field(map, "status") do
    cond do
      Map.has_key?(map, "status") -> Map.get(map, "status")
      Map.has_key?(map, :status) -> Map.get(map, :status)
      true -> nil
    end
  end

  defp on_canonical(pipeline) when is_map(pipeline) do
    case raw_on(pipeline) do
      on when is_map(on) and not is_struct(on) ->
        events =
          on
          |> Enum.map(fn {k, v} -> {to_string(k), v} end)
          |> Enum.filter(fn {k, v} -> (k in @on_events or k == "paths") and is_list(v) end)
          |> Map.new()

        parsed =
          case WallyWest.Upstream.spec_from_on(on) do
            %{id: id, status: status} ->
              Map.put(events, "pipeline", %{"id" => id, "status" => status})

            _ ->
              events
          end

        case parsed do
          empty when map_size(empty) == 0 -> nil
          value -> value
        end

      _ ->
        nil
    end
  end

  defp source_ok(nil), do: {:ok, nil}

  defp source_ok(%{"provider" => provider, "repo" => repo, "revision" => revision})
       when provider in @providers and is_binary(repo) and is_binary(revision) do
    repo = String.trim(repo)
    revision = String.trim(revision)

    if WallyWest.Scm.ref_ok?(repo, revision) do
      {:ok, %{provider: provider, repo: repo, revision: revision}}
    else
      {:error, :invalid_source}
    end
  end

  defp source_ok(%{"provider" => provider}) when provider not in @providers,
    do: {:error, :invalid_provider}

  defp source_ok(_), do: {:error, :invalid_source}

  defp parse_manual_revision(nil), do: {:ok, nil}

  defp parse_manual_revision(raw) when is_binary(raw) do
    trimmed = String.trim(raw)

    cond do
      trimmed == "" ->
        {:ok, nil}

      String.starts_with?(trimmed, "-") ->
        {:error, :invalid_revision}

      String.contains?(trimmed, "..") or String.contains?(trimmed, "@{") ->
        {:error, :invalid_revision}

      Regex.match?(@manual_revision_regex, trimmed) ->
        {:ok, trimmed}

      true ->
        {:error, :invalid_revision}
    end
  end

  defp parse_manual_revision(_), do: {:error, :invalid_revision}

  defp parse_manual_env(attrs) when is_map(attrs) do
    raw_env =
      cond do
        Map.has_key?(attrs, "env") -> Map.get(attrs, "env")
        Map.has_key?(attrs, "inputs") -> Map.get(attrs, "inputs")
        true -> nil
      end

    cond do
      is_nil(raw_env) ->
        {:ok, %{}}

      is_map(raw_env) and not is_struct(raw_env) and map_size(raw_env) <= @max_trigger_env_entries ->
        Enum.reduce_while(raw_env, {:ok, %{}}, fn {k, v}, {:ok, acc} ->
          case WallyWest.Integrations.normalize_secret_name(k) do
            {:ok, clean_key} ->
              if is_binary(v) and byte_size(v) <= @max_trigger_env_val_bytes and
                   String.valid?(v) and not String.contains?(v, <<0>>) do
                {:cont, {:ok, Map.put(acc, clean_key, v)}}
              else
                {:halt, {:error, :invalid_trigger_env}}
              end

            {:error, reason} ->
              {:halt, {:error, reason}}
          end
        end)

      true ->
        {:error, :invalid_trigger_env}
    end
  end

  defp raw_keep(attrs, string_key, atom_key) when is_map(attrs) do
    cond do
      Map.has_key?(attrs, string_key) -> Map.get(attrs, string_key)
      Map.has_key?(attrs, atom_key) -> Map.get(attrs, atom_key)
      true -> nil
    end
  end

  defp keep_runs_ok(nil), do: {:ok, nil}

  defp keep_runs_ok(n) when is_integer(n) and n >= 1 and n <= 200, do: {:ok, n}

  defp keep_runs_ok(_), do: {:error, :invalid_keep_runs}

  defp keep_days_ok(nil), do: {:ok, nil}

  defp keep_days_ok(n) when is_integer(n) and n >= 1 and n <= 365, do: {:ok, n}

  defp keep_days_ok(_), do: {:error, :invalid_keep_days}

  defp keep_canonical(pipeline, atom_key, string_key) when is_map(pipeline) do
    value = Map.get(pipeline, atom_key) || Map.get(pipeline, string_key)

    if is_integer(value) and value >= 1 do
      value
    else
      nil
    end
  end

  defp raw_acl(attrs) when is_map(attrs) do
    cond do
      Map.has_key?(attrs, "acl") -> Map.get(attrs, "acl")
      Map.has_key?(attrs, :acl) -> Map.get(attrs, :acl)
      true -> nil
    end
  end

  defp acl_ok(nil), do: {:ok, nil}

  defp acl_ok(acl) when is_map(acl) and not is_struct(acl) do
    with {:ok, read} <- acl_roles_ok(acl_field(acl, "read", :read)),
         {:ok, operate} <- acl_roles_ok(acl_field(acl, "operate", :operate)) do
      if is_nil(read) and is_nil(operate) do
        {:ok, nil}
      else
        {:ok, %{read: read, operate: operate}}
      end
    end
  end

  defp acl_ok(_), do: {:error, :invalid_acl}

  defp acl_field(acl, string_key, atom_key) do
    cond do
      Map.has_key?(acl, string_key) -> Map.get(acl, string_key)
      Map.has_key?(acl, atom_key) -> Map.get(acl, atom_key)
      true -> nil
    end
  end

  defp acl_roles_ok(nil), do: {:ok, nil}

  defp acl_roles_ok(roles) when is_list(roles) and length(roles) <= @max_acl_roles do
    cleaned =
      Enum.map(roles, fn
        role when is_binary(role) -> String.trim(role)
        _ -> :invalid
      end)

    if Enum.any?(cleaned, &(&1 == :invalid or not Regex.match?(@acl_role, &1))) do
      {:error, :invalid_acl}
    else
      {:ok, Enum.uniq(cleaned)}
    end
  end

  defp acl_roles_ok(_), do: {:error, :invalid_acl}

  defp acl_canonical(pipeline) when is_map(pipeline) do
    acl = Map.get(pipeline, :acl) || Map.get(pipeline, "acl")

    case acl do
      acl when is_map(acl) and not is_struct(acl) ->
        read = acl_list(acl, :read, "read")
        operate = acl_list(acl, :operate, "operate")

        payload =
          %{}
          |> maybe_put_acl_list("read", read)
          |> maybe_put_acl_list("operate", operate)

        if payload == %{}, do: nil, else: payload

      _ ->
        nil
    end
  end

  defp acl_list(acl, atom_key, string_key) do
    case Map.get(acl, atom_key) || Map.get(acl, string_key) do
      list when is_list(list) -> list
      _ -> nil
    end
  end

  defp maybe_put_acl_list(payload, _key, nil), do: payload
  defp maybe_put_acl_list(payload, key, list) when is_list(list), do: Map.put(payload, key, list)

  defp raw_runs_on(attrs) when is_map(attrs) do
    cond do
      Map.has_key?(attrs, "runs_on") -> Map.get(attrs, "runs_on")
      Map.has_key?(attrs, :runs_on) -> Map.get(attrs, :runs_on)
      true -> nil
    end
  end

  defp step_runs_on_ok(raw, nil, false), do: runs_on_ok(raw)

  defp step_runs_on_ok(nil, _strategy, _persisted?), do: {:ok, []}
  defp step_runs_on_ok([], _strategy, _persisted?), do: {:ok, []}

  defp step_runs_on_ok(tags, nil, true)
       when is_list(tags) and length(tags) <= @max_runs_on do
    if Enum.all?(tags, &(is_binary(&1) and Regex.match?(@matrix_runs_on_tag, &1))) do
      {:ok, Enum.uniq(tags)}
    else
      {:error, :invalid_runs_on}
    end
  end

  defp step_runs_on_ok(tags, strategy, _persisted?)
       when is_list(tags) and length(tags) <= @max_runs_on and is_map(strategy) do
    if Enum.any?(tags, &WallyWest.Matrix.contains_matrix_placeholder?/1) do
      with true <- Enum.all?(tags, &is_binary/1),
           {:ok, cells} <- WallyWest.Matrix.compute_cells(strategy),
           :ok <-
             Enum.reduce_while(cells, :ok, fn cell, :ok ->
               case WallyWest.Matrix.resolve_cell_runs_on(tags, cell) do
                 {:ok, _} -> {:cont, :ok}
                 {:error, _} = err -> {:halt, err}
               end
             end) do
        {:ok, Enum.uniq(tags)}
      else
        {:error, _} = err -> err
        _ -> {:error, :invalid_runs_on}
      end
    else
      runs_on_ok(tags)
    end
  end

  defp step_runs_on_ok(_, _strategy, _persisted?), do: {:error, :invalid_runs_on}

  defp runs_on_ok(nil), do: {:ok, []}
  defp runs_on_ok([]), do: {:ok, []}

  defp runs_on_ok(tags) when is_list(tags) and length(tags) <= @max_runs_on do
    if Enum.all?(tags, &(is_binary(&1) and Regex.match?(@runs_on_tag, &1))) do
      {:ok, Enum.uniq(tags)}
    else
      {:error, :invalid_runs_on}
    end
  end

  defp runs_on_ok(_), do: {:error, :invalid_runs_on}

  defp runs_on_canonical(pipeline) when is_map(pipeline) do
    case raw_runs_on(pipeline) do
      list when is_list(list) and list != [] -> list
      _ -> nil
    end
  end

  defp steps_canonical(steps) when is_list(steps) do
    Enum.map(steps, fn
      step when is_map(step) and not is_struct(step) ->
        runs_on = raw_runs_on(step)
        step_env = env_canonical(step)
        base = Map.drop(step, [:runs_on, "runs_on", :env, "env"])

        base =
          if is_list(runs_on) and runs_on != [] do
            Map.put(base, "runs_on", runs_on)
          else
            base
          end

        if is_map(step_env) and map_size(step_env) > 0 do
          Map.put(base, "env", step_env)
        else
          base
        end

      other ->
        other
    end)
  end

  defp steps_canonical(_), do: []

  defp raw_parameters(attrs) when is_map(attrs) do
    cond do
      Map.has_key?(attrs, "parameters") -> Map.get(attrs, "parameters")
      Map.has_key?(attrs, :parameters) -> Map.get(attrs, :parameters)
      true -> nil
    end
  end

  defp parameters_ok(nil), do: {:ok, []}
  defp parameters_ok([]), do: {:ok, []}

  defp parameters_ok(list) when is_list(list) do
    if length(list) > @max_parameters do
      {:error, :invalid_parameters}
    else
      Enum.reduce_while(list, {:ok, {[], MapSet.new()}}, fn item, {:ok, {acc, seen}} ->
        case normalize_parameter(item) do
          {:ok, parsed} ->
            if MapSet.member?(seen, parsed.name) do
              {:halt, {:error, :invalid_parameters}}
            else
              {:cont, {:ok, {acc ++ [parsed], MapSet.put(seen, parsed.name)}}}
            end

          {:error, _} = err ->
            {:halt, err}
        end
      end)
      |> case do
        {:ok, {parsed, _seen}} -> {:ok, parsed}
        error -> error
      end
    end
  end

  defp parameters_ok(_), do: {:error, :invalid_parameters}

  defp normalize_parameter(raw) when is_map(raw) and not is_struct(raw) do
    name = parameter_field(raw, "name")
    type = parameter_field(raw, "type")

    with {:ok, name} <- parameter_name_ok(name),
         {:ok, type} <- parameter_type_ok(type),
         {:ok, choices} <- parameter_choices_ok(type, parameter_field(raw, "choices")),
         {:ok, default, has_default} <-
           parameter_default_ok(type, choices, raw),
         {:ok, required} <- parameter_required_ok(parameter_field(raw, "required"), has_default) do
      parsed = %{name: name, type: type, required: required}

      parsed =
        if type == "choice" do
          Map.put(parsed, :choices, choices)
        else
          parsed
        end

      parsed =
        if has_default do
          Map.put(parsed, :default, default)
        else
          parsed
        end

      {:ok, parsed}
    end
  end

  defp normalize_parameter(_), do: {:error, :invalid_parameters}

  defp parameter_name_ok(name) when is_binary(name) do
    trimmed = String.trim(name)

    cond do
      not Regex.match?(@parameter_name, trimmed) ->
        {:error, :invalid_parameters}

      WallyWest.Integrations.reserved_env_name?(trimmed) ->
        {:error, :reserved_secret_name}

      true ->
        {:ok, trimmed}
    end
  end

  defp parameter_name_ok(_), do: {:error, :invalid_parameters}

  defp parameter_type_ok(type) when type in @parameter_types, do: {:ok, type}
  defp parameter_type_ok(_), do: {:error, :invalid_parameters}

  defp parameter_choices_ok("choice", choices) when is_list(choices) do
    cleaned =
      choices
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&String.trim/1)

    if length(cleaned) == length(choices) and cleaned != [] and
         length(cleaned) <= @max_parameter_choices and
         Enum.all?(cleaned, &(&1 != "" and byte_size(&1) <= @max_trigger_env_val_bytes)) do
      {:ok, cleaned}
    else
      {:error, :invalid_parameters}
    end
  end

  defp parameter_choices_ok("choice", _), do: {:error, :invalid_parameters}

  defp parameter_choices_ok(_type, nil), do: {:ok, []}
  defp parameter_choices_ok(_type, _), do: {:error, :invalid_parameters}

  defp parameter_default_ok(type, choices, raw) do
    has_default = Map.has_key?(raw, "default") or Map.has_key?(raw, :default)

    if has_default do
      value = parameter_field(raw, "default")

      case coerce_parameter_value(type, choices, value) do
        {:ok, coerced} -> {:ok, coerced, true}
        {:error, _} -> {:error, :invalid_parameters}
      end
    else
      {:ok, nil, false}
    end
  end

  defp parameter_required_ok(nil, true), do: {:ok, false}
  defp parameter_required_ok(nil, false), do: {:ok, true}
  defp parameter_required_ok(true, _), do: {:ok, true}
  defp parameter_required_ok(false, _), do: {:ok, false}
  defp parameter_required_ok(_, _), do: {:error, :invalid_parameters}

  defp parameter_field(map, key) when is_map(map) and is_binary(key) do
    atom =
      case key do
        "name" -> :name
        "type" -> :type
        "choices" -> :choices
        "default" -> :default
        "required" -> :required
        _ -> nil
      end

    cond do
      Map.has_key?(map, key) -> Map.get(map, key)
      atom != nil and Map.has_key?(map, atom) -> Map.get(map, atom)
      true -> nil
    end
  end

  defp parameters_canonical(pipeline) when is_map(pipeline) do
    case stored_parameters(pipeline) do
      [] ->
        nil

      defs ->
        Enum.map(defs, &parameter_canonical_item/1)
    end
  end

  defp parameter_canonical_item(item) when is_map(item) do
    name = Map.get(item, :name) || Map.get(item, "name")
    type = Map.get(item, :type) || Map.get(item, "type")
    required = Map.get(item, :required)
    required = if is_boolean(required), do: required, else: Map.get(item, "required")

    base = %{
      "name" => name,
      "required" => required == true,
      "type" => type
    }

    base =
      case Map.get(item, :choices) || Map.get(item, "choices") do
        choices when is_list(choices) and choices != [] -> Map.put(base, "choices", choices)
        _ -> base
      end

    if Map.has_key?(item, :default) or Map.has_key?(item, "default") do
      Map.put(base, "default", Map.get(item, :default, Map.get(item, "default")))
    else
      base
    end
  end

  defp stored_parameters(pipeline) when is_map(pipeline) do
    case raw_parameters(pipeline) do
      list when is_list(list) ->
        Enum.map(list, &stored_parameter_item/1)
        |> Enum.reject(&is_nil/1)

      _ ->
        []
    end
  end

  defp stored_parameter_item(item) when is_map(item) and not is_struct(item) do
    name = parameter_field(item, "name")
    type = parameter_field(item, "type")

    if is_binary(name) and type in @parameter_types do
      required =
        case parameter_field(item, "required") do
          flag when is_boolean(flag) -> flag
          _ -> not (Map.has_key?(item, :default) or Map.has_key?(item, "default"))
        end

      parsed = %{name: name, type: type, required: required}

      parsed =
        case parameter_field(item, "choices") do
          choices when is_list(choices) -> Map.put(parsed, :choices, choices)
          _ -> parsed
        end

      if Map.has_key?(item, :default) or Map.has_key?(item, "default") do
        Map.put(parsed, :default, parameter_field(item, "default"))
      else
        parsed
      end
    else
      nil
    end
  end

  defp stored_parameter_item(_), do: nil

  defp parse_trigger_parameters(attrs) when is_map(attrs) do
    raw =
      cond do
        Map.has_key?(attrs, "parameters") -> Map.get(attrs, "parameters")
        Map.has_key?(attrs, :parameters) -> Map.get(attrs, :parameters)
        true -> nil
      end

    cond do
      is_nil(raw) -> {:ok, %{}}
      is_map(raw) and not is_struct(raw) -> {:ok, stringify_parameter_keys(raw)}
      true -> {:error, :invalid_parameters}
    end
  end

  defp stringify_parameter_keys(map) do
    Map.new(map, fn {key, value} -> {to_string(key), value} end)
  end

  defp trigger_parameters(parsed) when is_map(parsed) do
    case Map.get(parsed, :parameters) || Map.get(parsed, "parameters") do
      map when is_map(map) and not is_struct(map) -> stringify_parameter_keys(map)
      nil -> %{}
      _ -> :invalid
    end
  end

  defp trigger_env(parsed) when is_map(parsed) do
    case Map.get(parsed, :env) || Map.get(parsed, "env") do
      map when is_map(map) and not is_struct(map) -> map
      _ -> %{}
    end
  end

  defp bind_parameter_values(defs, submitted, env, pipeline, parsed) do
    declared = MapSet.new(defs, & &1.name)
    submitted_keys = submitted |> Map.keys() |> MapSet.new()
    env_keys = env |> Map.keys() |> Enum.map(&to_string/1) |> MapSet.new()

    cond do
      not MapSet.subset?(submitted_keys, declared) ->
        {:error, :invalid_parameters}

      MapSet.size(MapSet.intersection(env_keys, declared)) > 0 ->
        {:error, :invalid_parameters}

      true ->
        secret_names = parameter_secret_names(pipeline, parsed)

        Enum.reduce_while(defs, {:ok, env}, fn definition, {:ok, acc} ->
          case resolve_parameter_value(definition, submitted) do
            {:ok, :omit} ->
              {:cont, {:ok, acc}}

            {:ok, value} ->
              if MapSet.member?(secret_names, definition.name) do
                {:halt, {:error, :parameter_secret_conflict}}
              else
                {:cont, {:ok, Map.put(acc, definition.name, parameter_env_value(value))}}
              end

            {:error, _} = err ->
              {:halt, err}
          end
        end)
    end
  end

  defp resolve_parameter_value(definition, submitted) do
    name = definition.name
    has_submitted = Map.has_key?(submitted, name)

    cond do
      has_submitted ->
        coerce_parameter_value(
          definition.type,
          Map.get(definition, :choices) || [],
          Map.get(submitted, name)
        )
        |> case do
          {:ok, value} -> {:ok, value}
          {:error, _} -> {:error, :invalid_parameter_value}
        end

      Map.has_key?(definition, :default) ->
        {:ok, definition.default}

      definition.required == true ->
        {:error, :missing_parameter}

      true ->
        {:ok, :omit}
    end
  end

  defp coerce_parameter_value("boolean", _choices, value) when is_boolean(value), do: {:ok, value}

  defp coerce_parameter_value("boolean", _choices, _), do: {:error, :invalid_parameter_value}

  defp coerce_parameter_value("choice", choices, value) when is_binary(value) do
    if value in choices do
      {:ok, value}
    else
      {:error, :invalid_parameter_value}
    end
  end

  defp coerce_parameter_value("choice", _choices, _), do: {:error, :invalid_parameter_value}

  defp coerce_parameter_value("string", _choices, value) when is_binary(value) do
    if byte_size(value) <= @max_trigger_env_val_bytes and String.valid?(value) and
         not String.contains?(value, <<0>>) do
      {:ok, value}
    else
      {:error, :invalid_parameter_value}
    end
  end

  defp coerce_parameter_value("string", _choices, _), do: {:error, :invalid_parameter_value}

  defp coerce_parameter_value(_, _, _), do: {:error, :invalid_parameter_value}

  defp parameter_env_value(true), do: "true"
  defp parameter_env_value(false), do: "false"
  defp parameter_env_value(value) when is_binary(value), do: value
  defp parameter_env_value(value), do: to_string(value)

  defp parameter_secret_names(pipeline, parsed) do
    pipeline_id = Map.get(pipeline, :id) || Map.get(pipeline, "id")

    branch =
      Map.get(parsed, :branch) || Map.get(parsed, "branch") || Map.get(parsed, :revision) ||
        Map.get(parsed, "revision")

    context = %{pipeline_id: pipeline_id, branch: branch}

    WallyWest.Integrations.secret_pairs_for(context)
    |> Enum.map(&elem(&1, 0))
    |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  defp parse_origin("studio"), do: {:ok, :studio}
  defp parse_origin("git"), do: {:ok, :git}
  defp parse_origin(:studio), do: {:ok, :studio}
  defp parse_origin(:git), do: {:ok, :git}
  defp parse_origin(_), do: {:error, :invalid_origin}

  defp parse_bind_target(:git, provider_raw, repo_raw, file_path_raw) do
    with {:ok, provider} <- required_gitops_provider(provider_raw),
         {:ok, repo} <- required_repo(repo_raw),
         {:ok, file_path} <- parse_wally_file_path(file_path_raw) do
      {:ok, provider, repo, file_path}
    else
      {:error, :invalid_path} -> {:error, :invalid_path}
      _ -> {:error, :invalid_bind}
    end
  end

  defp parse_bind_target(:studio, provider_raw, repo_raw, file_path_raw) do
    provider = blank_bind(provider_raw)
    repo = blank_bind(repo_raw)

    cond do
      is_nil(provider) and is_nil(repo) ->
        if is_nil(file_path_raw) or file_path_raw == "" do
          {:ok, nil, nil, nil}
        else
          case parse_wally_file_path(file_path_raw) do
            {:ok, _} -> {:ok, nil, nil, nil}
            {:error, :invalid_path} -> {:error, :invalid_path}
          end
        end

      is_binary(provider) and is_binary(repo) ->
        with {:ok, clean_provider} <- required_provider(provider),
             {:ok, clean_repo} <- required_repo(repo),
             {:ok, clean_file_path} <- parse_wally_file_path(file_path_raw) do
          {:ok, clean_provider, clean_repo, clean_file_path}
        else
          {:error, :invalid_path} -> {:error, :invalid_path}
          _ -> {:error, :invalid_bind}
        end

      true ->
        {:error, :invalid_bind}
    end
  end

  defp required_gitops_provider(provider) when is_binary(provider) do
    trimmed = String.trim(provider)
    if trimmed in @gitops_providers, do: {:ok, trimmed}, else: {:error, :invalid_bind}
  end

  defp required_gitops_provider(_), do: {:error, :invalid_bind}

  defp required_provider(provider) when is_binary(provider) do
    trimmed = String.trim(provider)
    if trimmed in @providers, do: {:ok, trimmed}, else: {:error, :invalid_bind}
  end

  defp required_repo(repo) when is_binary(repo) do
    trimmed = String.trim(repo)

    if trimmed != "" and WallyWest.Scm.ref_ok?(trimmed, "main") do
      {:ok, trimmed}
    else
      {:error, :invalid_bind}
    end
  end

  defp required_repo(_), do: {:error, :invalid_bind}

  defp bind_field(map, key) when is_map(map) and is_binary(key) do
    atom_key = bind_atom_key(key)

    cond do
      Map.has_key?(map, key) -> Map.get(map, key)
      atom_key != nil and Map.has_key?(map, atom_key) -> Map.get(map, atom_key)
      true -> nil
    end
  end

  defp bind_atom_key("origin"), do: :origin
  defp bind_atom_key("provider"), do: :provider
  defp bind_atom_key("repo"), do: :repo
  defp bind_atom_key("file_path"), do: :file_path
  defp bind_atom_key("branches"), do: :branches
  defp bind_atom_key("every_seconds"), do: :every_seconds
  defp bind_atom_key("schedule"), do: :schedule
  defp bind_atom_key("name"), do: :name
  defp bind_atom_key("steps"), do: :steps
  defp bind_atom_key(_), do: nil

  defp blank_bind(nil), do: nil

  defp blank_bind(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  defp blank_bind(_), do: :invalid

  defp canonical_json(value) when is_map(value) and not is_struct(value) do
    value
    |> Enum.map(fn {key, item} -> {canonical_key(key), item} end)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(fn {key, item} -> Jason.encode!(key) <> ":" <> canonical_json(item) end)
    |> then(&("{" <> Enum.join(&1, ",") <> "}"))
  end

  defp canonical_json(value) when is_list(value) do
    "[" <> Enum.map_join(value, ",", &canonical_json/1) <> "]"
  end

  defp canonical_json(value) when is_binary(value), do: Jason.encode!(value)
  defp canonical_json(value) when is_integer(value), do: Integer.to_string(value)
  defp canonical_json(value) when is_float(value), do: Jason.encode!(value)
  defp canonical_json(true), do: "true"
  defp canonical_json(false), do: "false"
  defp canonical_json(nil), do: "null"
  defp canonical_json(value) when is_atom(value), do: Jason.encode!(Atom.to_string(value))
  defp canonical_json(%DateTime{} = value), do: Jason.encode!(DateTime.to_iso8601(value))
  defp canonical_json(value) when is_struct(value), do: canonical_json(Map.from_struct(value))
  defp canonical_json(value), do: Jason.encode!(to_string(value))

  defp canonical_key(key) when is_binary(key), do: key
  defp canonical_key(key) when is_atom(key), do: Atom.to_string(key)
  defp canonical_key(key), do: to_string(key)

  defp json(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp json(value) when is_struct(value), do: json(Map.from_struct(value))

  defp json(value) when is_map(value) do
    Map.new(value, fn {key, item} -> {to_string(key), json(item)} end)
  end

  defp json(value) when is_list(value), do: Enum.map(value, &json/1)

  defp json(value) when is_atom(value) and value not in [true, false, nil],
    do: Atom.to_string(value)

  defp json(value), do: value
end
