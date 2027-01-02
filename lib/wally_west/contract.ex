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
  @input_key_regex ~r/\A[A-Za-z][A-Za-z0-9_-]{0,63}\z/
  @output_key_regex ~r/\A[A-Za-z_][A-Za-z0-9_-]{0,63}\z/
  @wally_out_env_key ~r/\AWALLY_OUT_[A-Z0-9_]{1,128}\z/
  @builtin_wally_context_keys ~w(
    WALLY_PIPELINE WALLY_RUN_ID WALLY_STEP_KEY WALLY_EVENT WALLY_REPO
    WALLY_SHA WALLY_SHORT_SHA WALLY_BRANCH WALLY_BASE_BRANCH
    WALLY_PR_MERGED WALLY_TAG
  )
  @when_allowed_keys ~w(status event branch tag env outputs)
  @when_allowed_events ~w(
    push merge_request pull_request tag manual workflow_dispatch schedule pipeline
  )
  @known_pipeline_keys MapSet.new(~w(
    $schema name env steps jobs branches every_seconds schedule concurrency on
    parameters inputs keep_runs keep_days acl runs_on workspace_id priority id inserted_at
    created_at updated_at schema_version definition_hash origin provider repo
    file_path last_run next_fire_at action
  ))
  @known_step_keys MapSet.new(~w(
    key name commands run workdir when script args run_spec uses with approval needs
    timeout_seconds max_log_bytes image network services if continue_on_error paths
    cache retry reports runs_on env source strategy allow_dynamic_steps id_token
    permissions environment secrets matrix_group matrix_index matrix_total
    matrix_values matrix_fail_fast matrix_max_parallel dynamic_depth parent_step_key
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
      %{} = step ->
        cmds = Map.get(step, "commands", [])
        run_val = Map.get(step, "run")

        cmds_bad? =
          is_list(cmds) and Enum.any?(cmds, &(is_binary(&1) and String.contains?(&1, "${{")))

        run_bad? = term_contains_raw_interpolation?(run_val)
        cmds_bad? or run_bad?

      _ ->
        false
    end)
  end

  defp term_contains_raw_interpolation?(bin) when is_binary(bin),
    do: String.contains?(bin, "${{")

  defp term_contains_raw_interpolation?(list) when is_list(list),
    do: Enum.any?(list, &term_contains_raw_interpolation?/1)

  defp term_contains_raw_interpolation?(map) when is_map(map) and not is_struct(map),
    do: Enum.any?(map, fn {_k, v} -> term_contains_raw_interpolation?(v) end)

  defp term_contains_raw_interpolation?(_), do: false

  def parse_pipeline(%Jason.OrderedObject{} = ordered) do
    ordered
    |> ordered_root_to_pipeline_map(:root)
    |> parse_pipeline()
  end

  def parse_pipeline(raw_attrs) when is_map(raw_attrs) and not is_struct(raw_attrs) do
    attrs = maybe_unwrap_pipeline_envelope(raw_attrs)
    name = Map.get(attrs, "name", Map.get(attrs, :name))

    if is_binary(name) do
      with :ok <- pipeline_fields_ok(attrs),
           :ok <- schema_ref_ok(Map.get(attrs, "$schema", Map.get(attrs, :"$schema"))),
           :ok <- name_ok(name),
           {:ok, env} <- step_env_ok(raw_env(attrs)),
           {:ok, raw_steps} <- extract_pipeline_steps(attrs),
           {:ok, normalized} <- normalize_steps(raw_steps),
           :ok <- WallyWest.Dag.validate(normalized),
           {:ok, branches} <-
             branches_ok(Map.get(attrs, "branches", Map.get(attrs, :branches)) || []),
           {:ok, every} <-
             every_ok(Map.get(attrs, "every_seconds", Map.get(attrs, :every_seconds))),
           {:ok, schedule} <- WallyWest.Cron.parse_schedule(raw_schedule(attrs)),
           :ok <- exclusive_agenda(every, schedule),
           {:ok, concurrency} <- concurrency_ok(raw_concurrency(attrs)),
           {:ok, on} <- on_ok(raw_on(attrs)),
           {:ok, parameters} <- extract_pipeline_parameters(attrs),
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
    else
      {:error, :invalid_pipeline}
    end
  end

  def parse_pipeline(_), do: {:error, :invalid_pipeline}

  defp ordered_root_to_pipeline_map(%Jason.OrderedObject{values: values}, scope)
       when scope in [:root, :pipeline] do
    Enum.reduce(values, %{}, fn {k, v}, acc ->
      key = to_string(k)

      converted =
        cond do
          scope == :root and key == "pipeline" and match?(%Jason.OrderedObject{}, v) ->
            ordered_root_to_pipeline_map(v, :pipeline)

          key in ["jobs", "inputs"] and match?(%Jason.OrderedObject{}, v) ->
            %Jason.OrderedObject{values: inner_pairs} = v

            %Jason.OrderedObject{
              values:
                Enum.map(inner_pairs, fn {ik, iv} ->
                  {to_string(ik), WallyWest.Jsonc.ordered_to_plain(iv)}
                end)
            }

          true ->
            WallyWest.Jsonc.ordered_to_plain(v)
        end

      Map.put(acc, key, converted)
    end)
  end

  defp ordered_root_to_pipeline_map(other, _scope), do: WallyWest.Jsonc.ordered_to_plain(other)

  defp maybe_unwrap_pipeline_envelope(attrs) when is_map(attrs) and not is_struct(attrs) do
    has_name? = Map.has_key?(attrs, "name") or Map.has_key?(attrs, :name)
    inner = Map.get(attrs, "pipeline", Map.get(attrs, :pipeline))
    keys = attrs |> Map.keys() |> Enum.map(&to_string/1)

    if not has_name? and (is_map(inner) or match?(%Jason.OrderedObject{}, inner)) and
         Enum.all?(keys, &(&1 in ["$schema", "pipeline"] or String.starts_with?(&1, "x_"))) do
      plain_inner =
        case inner do
          %Jason.OrderedObject{} = ord -> ordered_root_to_pipeline_map(ord, :pipeline)
          m when is_map(m) -> m
        end

      outer_schema = Map.get(attrs, "$schema", Map.get(attrs, :"$schema"))

      if is_binary(outer_schema) and not Map.has_key?(plain_inner, "$schema") do
        Map.put(plain_inner, "$schema", outer_schema)
      else
        plain_inner
      end
    else
      attrs
    end
  end

  defp extract_pipeline_steps(attrs) when is_map(attrs) do
    raw_jobs = Map.get(attrs, "jobs", Map.get(attrs, :jobs))
    raw_steps = Map.get(attrs, "steps", Map.get(attrs, :steps))

    cond do
      not is_nil(raw_jobs) and not is_nil(raw_steps) ->
        {:error, :conflicting_jobs_and_steps}

      not is_nil(raw_jobs) ->
        desugar_jobs_to_steps(raw_jobs)

      is_list(raw_steps) ->
        {:ok, raw_steps}

      true ->
        {:error, :invalid_pipeline}
    end
  end

  defp desugar_jobs_to_steps(%Jason.OrderedObject{values: pairs}) when is_list(pairs) do
    if pairs == [] do
      {:error, :empty_steps}
    else
      Enum.reduce_while(pairs, {:ok, {[], MapSet.new()}}, fn {raw_k, raw_job},
                                                             {:ok, {acc, seen}} ->
        job_key = to_string(raw_k)

        if MapSet.member?(seen, job_key) do
          {:halt, {:error, :duplicate_step_key}}
        else
          case desugar_single_job(job_key, raw_job) do
            {:ok, step_map} ->
              {:cont, {:ok, {[step_map | acc], MapSet.put(seen, job_key)}}}

            {:error, _} = err ->
              {:halt, err}
          end
        end
      end)
      |> case do
        {:ok, {rev, _seen}} -> {:ok, Enum.reverse(rev)}
        {:error, _} = err -> err
      end
    end
  end

  defp desugar_jobs_to_steps(jobs_map) when is_map(jobs_map) and not is_struct(jobs_map) do
    if map_size(jobs_map) == 0 do
      {:error, :empty_steps}
    else
      entries =
        Map.new(jobs_map, fn {k, v} -> {to_string(k), WallyWest.Jsonc.ordered_to_plain(v)} end)

      ordered_keys = topological_job_keys(entries)

      Enum.reduce_while(ordered_keys, {:ok, []}, fn job_key, {:ok, acc} ->
        case desugar_single_job(job_key, Map.fetch!(entries, job_key)) do
          {:ok, step_map} -> {:cont, {:ok, [step_map | acc]}}
          {:error, _} = err -> {:halt, err}
        end
      end)
      |> case do
        {:ok, rev} -> {:ok, Enum.reverse(rev)}
        {:error, _} = err -> err
      end
    end
  end

  defp desugar_jobs_to_steps(_), do: {:error, :invalid_pipeline}

  defp desugar_single_job(job_key, raw_job) do
    plain = WallyWest.Jsonc.ordered_to_plain(raw_job)

    if is_map(plain) and not is_struct(plain) do
      stringified = Map.new(plain, fn {k, v} -> {to_string(k), v} end)
      explicit_key = Map.get(stringified, "key")

      cond do
        not is_nil(explicit_key) and to_string(explicit_key) != job_key ->
          {:error, :invalid_step_key}

        true ->
          {:ok, Map.put(stringified, "key", job_key)}
      end
    else
      {:error, :invalid_pipeline}
    end
  end

  defp topological_job_keys(entries) when is_map(entries) do
    all_keys = entries |> Map.keys() |> MapSet.new()

    deps_by_key =
      Map.new(entries, fn {k, v} ->
        raw_needs =
          if is_map(v) and not is_struct(v) do
            Map.get(v, "needs", Map.get(v, :needs, []))
          else
            []
          end

        valid_deps =
          if is_list(raw_needs) do
            raw_needs
            |> Enum.filter(&(is_binary(&1) and &1 != k and MapSet.member?(all_keys, &1)))
            |> MapSet.new()
          else
            MapSet.new()
          end

        {k, valid_deps}
      end)

    do_kahn_waves(all_keys, deps_by_key, [])
  end

  defp do_kahn_waves(remaining, deps_by_key, acc) do
    if MapSet.size(remaining) == 0 do
      acc
    else
      ready =
        remaining
        |> Enum.filter(fn k ->
          deps = Map.get(deps_by_key, k, MapSet.new())
          Enum.all?(deps, fn dep -> not MapSet.member?(remaining, dep) end)
        end)
        |> Enum.sort()

      if ready == [] do
        acc ++ Enum.sort(MapSet.to_list(remaining))
      else
        next_remaining = Enum.reduce(ready, remaining, &MapSet.delete(&2, &1))
        do_kahn_waves(next_remaining, deps_by_key, acc ++ ready)
      end
    end
  end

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
    raw_rev = Map.get(attrs, "revision") || Map.get(attrs, :revision)
    raw_branch = Map.get(attrs, "branch") || Map.get(attrs, :branch)
    raw_tag = Map.get(attrs, "tag") || Map.get(attrs, :tag)

    with {:ok, revision} <- parse_manual_revision(raw_rev || raw_branch),
         {:ok, explicit_branch} <- parse_manual_revision(raw_branch),
         {:ok, explicit_tag} <- parse_manual_revision(raw_tag),
         {:ok, env_map} <- parse_manual_env(attrs),
         {:ok, parameters} <- parse_trigger_parameters(attrs),
         {:ok, raw_inputs} <- parse_trigger_inputs(attrs) do
      base = %{
        kind: "manual",
        provider: nil,
        every_seconds: nil,
        repo: nil,
        revision: revision,
        branch: explicit_branch || revision,
        tag: explicit_tag,
        env: env_map,
        parameters: parameters
      }

      base =
        if map_size(raw_inputs) > 0 do
          Map.put(base, :inputs, raw_inputs)
        else
          base
        end

      {:ok, base}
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
      base_branch = extract_webhook_base_branch(classified, payload, event)
      pr_merged = extract_webhook_pr_merged(payload, event)
      tag_val = if event == "tag", do: clean_branch, else: nil

      {:ok,
       classified
       |> Map.put(:branch, clean_branch)
       |> Map.put(:tag, tag_val)
       |> Map.put(:base_branch, base_branch)
       |> Map.put(:pr_merged, pr_merged)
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

  defp extract_webhook_base_branch(classified, payload, "merge_request") do
    raw =
      Map.get(classified, :target_branch) ||
        get_in(payload, ["pull_request", "base", "ref"]) ||
        get_in(payload, ["object_attributes", "target_branch"])

    case raw do
      b when is_binary(b) ->
        trimmed = b |> String.trim() |> String.replace_prefix("refs/heads/", "")
        if trimmed == "", do: nil, else: trimmed

      _ ->
        nil
    end
  end

  defp extract_webhook_base_branch(_, _, _), do: nil

  defp extract_webhook_pr_merged(payload, "merge_request") when is_map(payload) do
    get_in(payload, ["pull_request", "merged"]) == true or
      get_in(payload, ["object_attributes", "state"]) == "merged" or
      get_in(payload, ["object_attributes", "action"]) == "merge"
  end

  defp extract_webhook_pr_merged(_, _), do: false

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
  def error_code(:conflicting_jobs_and_steps), do: "CONFLICTING_JOBS_AND_STEPS"
  def error_code(:conflicting_inputs_and_parameters), do: "CONFLICTING_INPUTS_AND_PARAMETERS"
  def error_code(:conflicting_run_and_commands), do: "CONFLICTING_RUN_AND_COMMANDS"
  def error_code(:invalid_when), do: "INVALID_WHEN"
  def error_code(:invalid_format_style), do: "INVALID_FORMAT_STYLE"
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

  def error_detail(:conflicting_jobs_and_steps),
    do: "A pipeline deve declarar 'jobs' (mapa) OU 'steps' (lista), nunca ambos simultaneamente."

  def error_detail(:conflicting_inputs_and_parameters),
    do:
      "A pipeline deve declarar 'inputs' (mapa) OU 'parameters' (lista), nunca ambos simultaneamente."

  def error_detail(:conflicting_run_and_commands),
    do:
      "O step/job deve declarar 'run', 'commands' ou 'script', nunca mais de um simultaneamente."

  def error_detail(:invalid_when),
    do:
      "Bloco 'when' inválido no step/job (chaves aceitas: status, event, branch, tag, env e outputs)."

  def error_detail(:invalid_format_style),
    do: "Parâmetro 'style' inválido (esperado 'jobs' ou 'steps')."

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
    submitted_params = trigger_parameters(parsed)
    submitted_inputs = trigger_inputs(parsed)
    env = trigger_env(parsed)

    cond do
      submitted_params == :invalid or submitted_inputs == :invalid ->
        {:error, :invalid_parameters}

      defs == [] and submitted_params == %{} and submitted_inputs == %{} ->
        {:ok, env}

      defs == [] and submitted_params == %{} ->
        case parse_manual_env_map(submitted_inputs) do
          {:ok, legacy_inputs_env} -> {:ok, Map.merge(legacy_inputs_env, env)}
          {:error, reason} -> {:error, reason}
        end

      defs == [] ->
        {:error, :invalid_parameters}

      true ->
        with {:ok, normalized_submitted} <-
               normalize_submitted_trigger_inputs(submitted_params, submitted_inputs) do
          bind_parameter_values(defs, normalized_submitted, env, pipeline, parsed)
        end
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

        allowed_runtime_input? =
          allow_plugin_inputs? and
            (plugin_input_env_key?(clean_key) or wally_out_env_key?(clean_key) or
               builtin_wally_context_key?(clean_key))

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

  def builtin_wally_context_key?(key) when is_binary(key) do
    key in @builtin_wally_context_keys
  end

  def builtin_wally_context_key?(_), do: false

  def wally_out_env_key?(key) when is_binary(key) do
    byte_size(key) <= 140 and Regex.match?(@wally_out_env_key, key)
  end

  def wally_out_env_key?(_), do: false

  def runtime_injected_env_key?(key) when is_binary(key) do
    builtin_wally_context_key?(key) or
      wally_out_env_key?(key) or
      plugin_input_env_key?(key) or
      key in ["WALLY_ID_TOKEN_REQUEST_URL", "WALLY_ID_TOKEN_REQUEST_TOKEN"]
  end

  def runtime_injected_env_key?(_), do: false

  def valid_output_key?(key) when is_binary(key) do
    Regex.match?(@output_key_regex, key)
  end

  def valid_output_key?(_), do: false

  def wally_out_env_name(step_key, output_key)
      when is_binary(step_key) and is_binary(output_key) do
    step_norm = normalize_env_ident_segment(step_key)
    key_norm = normalize_env_ident_segment(output_key)
    "WALLY_OUT_#{step_norm}_#{key_norm}"
  end

  defp normalize_env_ident_segment(raw) when is_binary(raw) do
    raw
    |> String.trim()
    |> String.upcase()
    |> String.replace(~r/[^A-Z0-9_]/, "_")
  end

  def valid_workdir?(path) when is_binary(path) do
    match?({:ok, wd} when is_binary(wd), workdir_ok(path))
  end

  def valid_workdir?(_), do: false

  @doc """
  Constrói o mapa das 11 variáveis built-in `WALLY_*` de contexto de execução
  (sempre com menor precedência que `pipeline.env`, `step.env`, `trigger.env` e segredos).
  """
  def build_builtin_wally_env(pipeline, trigger, step, opts \\ []) do
    pipeline_name =
      cond do
        is_map(pipeline) and is_binary(Map.get(pipeline, :name)) -> Map.get(pipeline, :name)
        is_map(pipeline) and is_binary(Map.get(pipeline, "name")) -> Map.get(pipeline, "name")
        is_binary(Keyword.get(opts, :pipeline_id)) -> Keyword.get(opts, :pipeline_id)
        is_map(pipeline) and is_binary(Map.get(pipeline, :id)) -> Map.get(pipeline, :id)
        true -> ""
      end

    run_id =
      cond do
        is_binary(Keyword.get(opts, :run_id)) and Keyword.get(opts, :run_id) != "" ->
          Keyword.get(opts, :run_id)

        is_map(trigger) and is_binary(Map.get(trigger, :id)) ->
          Map.get(trigger, :id)

        is_map(trigger) and is_binary(Map.get(trigger, "id")) ->
          Map.get(trigger, "id")

        true ->
          ""
      end

    step_key =
      cond do
        is_map(step) and is_binary(Map.get(step, :key)) -> Map.get(step, :key)
        is_map(step) and is_binary(Map.get(step, "key")) -> Map.get(step, "key")
        true -> ""
      end

    event = resolve_context_event(trigger, step, opts)
    step_src = if is_map(step), do: Map.get(step, :source) || Map.get(step, "source"), else: nil

    repo =
      first_non_blank([
        trigger && (Map.get(trigger, :repo) || Map.get(trigger, "repo")),
        pipeline && (Map.get(pipeline, :repo) || Map.get(pipeline, "repo")),
        is_map(step_src) && (Map.get(step_src, :repo) || Map.get(step_src, "repo"))
      ]) || ""

    raw_rev =
      first_non_blank([
        Keyword.get(opts, :git_head_sha),
        trigger && (Map.get(trigger, :revision) || Map.get(trigger, "revision")),
        is_map(step_src) && (Map.get(step_src, :revision) || Map.get(step_src, "revision"))
      ]) || ""

    clean_rev =
      raw_rev
      |> String.trim()
      |> String.replace_prefix("refs/heads/", "")
      |> String.replace_prefix("refs/tags/", "")

    tag = resolve_context_tag(trigger, event, raw_rev, opts)
    branch = resolve_context_branch(trigger, step, event, raw_rev, tag, opts)

    base_branch =
      first_non_blank([
        trigger &&
          (Map.get(trigger, :base_branch) || Map.get(trigger, "base_branch") ||
             Map.get(trigger, :target_branch) || Map.get(trigger, "target_branch"))
      ]) || ""

    pr_merged =
      if is_map(trigger) and
           (Map.get(trigger, :pr_merged) == true or Map.get(trigger, "pr_merged") == true) do
        "true"
      else
        "false"
      end

    short_sha = if clean_rev != "", do: String.slice(clean_rev, 0, 7), else: ""

    %{
      "WALLY_PIPELINE" => pipeline_name,
      "WALLY_RUN_ID" => run_id,
      "WALLY_STEP_KEY" => step_key,
      "WALLY_EVENT" => event,
      "WALLY_REPO" => repo,
      "WALLY_SHA" => clean_rev,
      "WALLY_SHORT_SHA" => short_sha,
      "WALLY_BRANCH" => branch,
      "WALLY_BASE_BRANCH" => base_branch,
      "WALLY_PR_MERGED" => pr_merged,
      "WALLY_TAG" => tag
    }
  end

  defp resolve_context_event(trigger, step, opts) do
    trig_env =
      if is_map(trigger) do
        Map.get(trigger, :env) || Map.get(trigger, "env")
      else
        nil
      end

    opt_trig_env = Keyword.get(opts, :trigger_env)

    first_non_blank([
      Keyword.get(opts, :cache_event),
      trigger && (Map.get(trigger, :event) || Map.get(trigger, "event")),
      is_map(trig_env) && Map.get(trig_env, "WALLY_EVENT"),
      is_map(opt_trig_env) && Map.get(opt_trig_env, "WALLY_EVENT"),
      trigger && (Map.get(trigger, :kind) || Map.get(trigger, "kind")),
      is_map(step) && (Map.get(step, :event) || Map.get(step, "event"))
    ]) || "manual"
  end

  defp resolve_context_tag(trigger, event, raw_rev, opts) do
    explicit_tag =
      first_non_blank([
        Keyword.get(opts, :tag),
        trigger && (Map.get(trigger, :tag) || Map.get(trigger, "tag"))
      ])

    cond do
      is_binary(explicit_tag) ->
        String.replace_prefix(explicit_tag, "refs/tags/", "")

      event == "tag" ->
        raw_branch =
          first_non_blank([
            Keyword.get(opts, :cache_branch),
            trigger && (Map.get(trigger, :branch) || Map.get(trigger, "branch")),
            raw_rev
          ]) || ""

        raw_branch
        |> String.trim()
        |> String.replace_prefix("refs/tags/", "")
        |> String.replace_prefix("refs/heads/", "")

      is_binary(raw_rev) and String.starts_with?(String.trim(raw_rev), "refs/tags/") ->
        raw_rev |> String.trim() |> String.replace_prefix("refs/tags/", "")

      true ->
        ""
    end
  end

  defp resolve_context_branch(trigger, step, event, raw_rev, tag, opts) do
    if event == "tag" do
      ""
    else
      step_src = if is_map(step), do: Map.get(step, :source) || Map.get(step, "source"), else: nil

      candidate =
        first_non_blank([
          Keyword.get(opts, :cache_branch),
          trigger && (Map.get(trigger, :branch) || Map.get(trigger, "branch")),
          raw_rev,
          is_map(step_src) && (Map.get(step_src, :revision) || Map.get(step_src, "revision"))
        ]) || ""

      cleaned =
        candidate
        |> String.trim()
        |> String.replace_prefix("refs/heads/", "")

      if String.starts_with?(cleaned, "refs/tags/") or (tag != "" and cleaned == tag) do
        ""
      else
        cleaned
      end
    end
  end

  defp first_non_blank(candidates) when is_list(candidates) do
    Enum.find_value(candidates, fn
      val when is_binary(val) ->
        trimmed = String.trim(val)
        if trimmed == "", do: nil, else: trimmed

      _ ->
        nil
    end)
  end

  @output_placeholder_regex ~r/\$\{outputs\.([a-z0-9][a-z0-9_-]{0,63})\.([A-Za-z_][A-Za-z0-9_-]{0,63})\}/
  @var_placeholder_regex ~r/\$\{([A-Za-z_][A-Za-z0-9_]{0,127})\}/

  @doc """
  Expande `${outputs.<step>.<key>}` e `${<VAR>}` em um valor string usando
  o mapa `lookup_env` e `outputs_by_step` (`%{"build" => %{"tag" => "1.0"}}`).
  Preserva `${outputs.self.<key>}` intacto para resolução durante o próprio step.
  """
  def expand_runtime_string(value, lookup_env, outputs_by_step \\ %{})

  def expand_runtime_string(value, lookup_env, outputs_by_step)
      when is_binary(value) and is_map(lookup_env) and is_map(outputs_by_step) do
    pass1 =
      Regex.replace(@output_placeholder_regex, value, fn full, step_k, out_k ->
        if step_k == "self" do
          full
        else
          case get_in(outputs_by_step, [step_k, out_k]) do
            v when is_binary(v) ->
              v

            _ ->
              Map.get(lookup_env, wally_out_env_name(step_k, out_k), "")
          end
        end
      end)

    Regex.replace(@var_placeholder_regex, pass1, fn _full, var_name ->
      case Map.fetch(lookup_env, var_name) do
        {:ok, v} when is_binary(v) -> v
        {:ok, v} -> to_string(v)
        :error -> ""
      end
    end)
  end

  def expand_runtime_string(other, _lookup_env, _outputs_by_step), do: other

  @doc """
  Expande `${outputs.<step>.<key>}` e `${<VAR>}` em todos os valores de `step_env`
  (incluindo `WALLY_INPUT_*` gerados por `uses`/`with`), em duas passagens determinísticas
  para permitir que `WALLY_INPUT_*` referencie chaves definidas em `step.env`.
  """
  def expand_runtime_env_map(step_env, base_lookup_env, outputs_by_step \\ %{})

  def expand_runtime_env_map(step_env, base_lookup_env, outputs_by_step)
      when is_map(step_env) and is_map(base_lookup_env) and is_map(outputs_by_step) do
    {plugin_entries, regular_entries} =
      step_env
      |> Enum.map(fn {k, v} -> {to_string(k), v} end)
      |> Enum.split_with(fn {k, _v} -> String.starts_with?(k, "WALLY_INPUT_") end)

    {expanded_regular, lookup_with_regular} =
      Enum.reduce(regular_entries, {%{}, base_lookup_env}, fn {k, v}, {acc, lkp} ->
        expanded_v =
          if is_binary(v), do: expand_runtime_string(v, lkp, outputs_by_step), else: v

        next_lkp = if is_binary(expanded_v), do: Map.put(lkp, k, expanded_v), else: lkp
        {Map.put(acc, k, expanded_v), next_lkp}
      end)

    expanded_plugins =
      Map.new(plugin_entries, fn {k, v} ->
        expanded_v =
          if is_binary(v),
            do: expand_runtime_string(v, lookup_with_regular, outputs_by_step),
            else: v

        {k, expanded_v}
      end)

    Map.merge(expanded_regular, expanded_plugins)
  end

  def expand_runtime_env_map(_, _, _), do: %{}

  @doc """
  Avalia declarativamente o bloco `when` de um step contra o contexto da run
  (`event`, `branch`, `tag`, `env` efetivo e `outputs` dos steps anteriores).
  Retorna `true` para executar ou `false` para marcar o job como `"skipped"`.
  """
  def evaluate_when(nil, _ctx), do: true
  def evaluate_when(when_map, _ctx) when when_map == %{}, do: true

  def evaluate_when(when_map, ctx) when is_map(when_map) and is_map(ctx) do
    actual_event = to_string(Map.get(ctx, :event, ""))
    actual_branch = to_string(Map.get(ctx, :branch, ""))
    actual_tag = to_string(Map.get(ctx, :tag, ""))
    env_map = Map.get(ctx, :env) || %{}
    outputs_by_step = Map.get(ctx, :outputs) || %{}

    event_ok? =
      case Map.get(when_map, "event", Map.get(when_map, :event)) do
        nil ->
          true

        expected ->
          expected
          |> List.wrap()
          |> Enum.any?(&when_event_matches?(to_string(&1), actual_event))
      end

    branch_ok? =
      case Map.get(when_map, "branch", Map.get(when_map, :branch)) do
        nil ->
          true

        patterns ->
          actual_branch != "" and when_ref_patterns_match?(List.wrap(patterns), actual_branch)
      end

    tag_ok? =
      case Map.get(when_map, "tag", Map.get(when_map, :tag)) do
        nil ->
          true

        patterns ->
          actual_tag != "" and when_ref_patterns_match?(List.wrap(patterns), actual_tag)
      end

    env_ok? =
      case Map.get(when_map, "env", Map.get(when_map, :env)) do
        m when is_map(m) and map_size(m) > 0 ->
          Enum.all?(m, fn {k, expected} ->
            actual_val = to_string(Map.get(env_map, to_string(k), ""))
            when_value_matches?(actual_val, expected)
          end)

        _ ->
          true
      end

    outputs_ok? =
      case Map.get(when_map, "outputs", Map.get(when_map, :outputs)) do
        m when is_map(m) and map_size(m) > 0 ->
          Enum.all?(m, fn {ref, expected} ->
            case String.split(to_string(ref), ".", parts: 2) do
              [sk, ok] ->
                actual_val =
                  case get_in(outputs_by_step, [sk, ok]) do
                    v when is_binary(v) -> v
                    _ -> to_string(Map.get(env_map, wally_out_env_name(sk, ok), ""))
                  end

                when_value_matches?(actual_val, expected)

              _ ->
                false
            end
          end)

        _ ->
          true
      end

    event_ok? and branch_ok? and tag_ok? and env_ok? and outputs_ok?
  end

  defp when_event_matches?(expected, actual) do
    norm_exp = canonical_when_event(expected)
    norm_act = canonical_when_event(actual)
    norm_exp != "" and norm_exp == norm_act
  end

  defp canonical_when_event("pull_request"), do: "merge_request"
  defp canonical_when_event("workflow_dispatch"), do: "manual"
  defp canonical_when_event(ev) when is_binary(ev), do: String.trim(ev)
  defp canonical_when_event(_), do: ""

  defp when_ref_patterns_match?(patterns, actual) when is_list(patterns) and is_binary(actual) do
    {negated, positive} =
      patterns
      |> Enum.map(&String.trim(to_string(&1)))
      |> Enum.reject(&(&1 == ""))
      |> Enum.split_with(&String.starts_with?(&1, "!"))

    neg_blocked? =
      Enum.any?(negated, fn "!" <> pat ->
        WallyWest.Scm.glob_match?(String.trim(pat), actual)
      end)

    pos_matched? =
      if positive == [] do
        negated != []
      else
        Enum.any?(positive, &WallyWest.Scm.glob_match?(&1, actual))
      end

    pos_matched? and not neg_blocked?
  end

  defp when_value_matches?(actual_str, expected) when is_boolean(expected) do
    String.downcase(String.trim(actual_str)) == to_string(expected)
  end

  defp when_value_matches?(actual_str, expected) when is_binary(expected) do
    cond do
      String.starts_with?(expected, "!") ->
        target = String.replace_prefix(expected, "!", "")

        if String.contains?(target, ["*", "?"]) do
          not WallyWest.Scm.glob_match?(target, actual_str)
        else
          actual_str != target
        end

      String.contains?(expected, ["*", "?"]) ->
        WallyWest.Scm.glob_match?(expected, actual_str)

      true ->
        actual_str == expected
    end
  end

  defp when_value_matches?(actual_str, expected) when is_list(expected) do
    Enum.any?(expected, &when_value_matches?(actual_str, &1))
  end

  defp when_value_matches?(_actual_str, _expected), do: false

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

  defp normalize_step(raw) when is_map(raw) and not is_struct(raw) do
    has_atom_keys? = Enum.any?(Map.keys(raw), &is_atom/1)
    stringified = if has_atom_keys?, do: stringify_template_value(raw), else: raw

    case Map.get(stringified, "key") do
      key when is_binary(key) ->
        normalize_step(stringified, has_persisted_runtime_meta?(raw))

      _ ->
        {:error, :invalid_step_key}
    end
  end

  defp normalize_step(_), do: {:error, :invalid_step_key}

  defp normalize_step(%{"key" => key} = raw, persisted_runtime?) when is_binary(key) do
    raw_name =
      if Map.has_key?(raw, "name") and not is_nil(raw["name"]), do: raw["name"], else: key

    raw_uses = step_field(raw, "uses") || Map.get(raw, "uses")
    raw_with = step_field(raw, "with") || Map.get(raw, "with")

    with :ok <- key_ok(key),
         :ok <- step_fields_ok(raw, key),
         :ok <- text_ok(raw_name),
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
         {:ok, cmds, run_spec} <-
           extract_step_commands_and_run_spec(raw, gate?(approval) or is_binary(uses)),
         {:ok, workdir} <- workdir_ok(step_field(raw, "workdir") || Map.get(raw, "workdir")),
         {:ok, when_map} <- when_ok(step_field(raw, "when") || Map.get(raw, "when")),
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
        name: String.trim(raw_name),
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
       |> maybe_put_workdir(workdir)
       |> maybe_put_when(when_map)
       |> maybe_put_run_spec(run_spec)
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
    unwrapped = maybe_unwrap_pipeline_envelope(WallyWest.Jsonc.ordered_to_plain(attrs))

    pipe_warns =
      unwrapped
      |> Map.keys()
      |> Enum.map(&to_string/1)
      |> Enum.sort()
      |> Enum.filter(&String.starts_with?(&1, "x_"))
      |> Enum.map(&"Campo de extensão '#{&1}' na raiz da pipeline é ignorado pelo motor.")

    step_warns =
      cond do
        is_list(Map.get(unwrapped, "steps") || Map.get(unwrapped, :steps)) ->
          steps = Map.get(unwrapped, "steps") || Map.get(unwrapped, :steps)

          Enum.flat_map(steps, fn
            step when is_map(step) ->
              sk = to_string(Map.get(step, "key") || Map.get(step, :key) || "?")
              step_extension_warnings_for(sk, step)

            _ ->
              []
          end)

        is_map(Map.get(unwrapped, "jobs") || Map.get(unwrapped, :jobs)) ->
          jobs =
            WallyWest.Jsonc.ordered_to_plain(
              Map.get(unwrapped, "jobs") || Map.get(unwrapped, :jobs)
            )

          jobs
          |> Enum.sort_by(fn {k, _} -> to_string(k) end)
          |> Enum.flat_map(fn {jk, job} ->
            if is_map(job), do: step_extension_warnings_for(to_string(jk), job), else: []
          end)

        true ->
          []
      end

    pipe_warns ++ step_warns
  end

  def extension_warnings(_), do: []

  defp step_extension_warnings_for(sk, step) when is_map(step) do
    step
    |> Map.keys()
    |> Enum.map(&to_string/1)
    |> Enum.sort()
    |> Enum.filter(&String.starts_with?(&1, "x_"))
    |> Enum.map(&"Campo de extensão '#{&1}' no step '#{sk}' é ignorado pelo motor.")
  end

  defp pipeline_field_typo_hint(field) when field in ["variables", "environment"],
    do: "Para variáveis da pipeline, use 'env': {\"CHAVE\": \"valor\"}."

  defp pipeline_field_typo_hint(field) when field in ["stages", "tasks"],
    do: "No Wally West, os nós da DAG são declarados em 'jobs': {...} ou 'steps': [...]."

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

  defp step_field_typo_hint(field) when field in ["cmd", "command"],
    do: "Para declarar comandos do step, use 'run' ou 'commands'."

  defp step_field_typo_hint(field)
       when field in ["depends_on", "requires", "after", "dependencies"],
       do: "Para declarar dependências na DAG, use 'needs': [\"step_anterior\"]."

  defp step_field_typo_hint(field) when field in ["timeout", "timeout_minutes"],
    do: "No step, use 'timeout_seconds' (inteiro >= #{@min_timeout})."

  defp step_field_typo_hint("variables"),
    do: "Para variáveis do step, use 'env': {\"CHAVE\": \"valor\"}."

  defp step_field_typo_hint("allow_failure"),
    do: "Para não interromper a pipeline em falha, use 'continue_on_error': true."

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

  defp maybe_put_workdir(step, nil), do: step
  defp maybe_put_workdir(step, wd) when is_binary(wd), do: Map.put(step, :workdir, wd)

  defp maybe_put_when(step, nil), do: step

  defp maybe_put_when(step, when_map) when is_map(when_map) and map_size(when_map) > 0,
    do: Map.put(step, :when, when_map)

  defp maybe_put_when(step, _), do: step

  defp maybe_put_run_spec(step, nil), do: step
  defp maybe_put_run_spec(step, spec), do: Map.put(step, :run_spec, spec)

  defp workdir_ok(nil), do: {:ok, nil}

  defp workdir_ok(raw) when is_binary(raw) do
    trimmed = String.trim(raw)

    cond do
      trimmed in ["", "."] ->
        {:ok, nil}

      byte_size(trimmed) > 255 or
        String.starts_with?(trimmed, ["/", "\\", "-"]) or
          String.contains?(trimmed, ["\\", <<0>>, "\r", "\n"]) ->
        {:error, :invalid_path}

      true ->
        segments =
          trimmed
          |> String.split("/")
          |> Enum.reject(&(&1 == "."))

        if segments == [] or
             Enum.any?(segments, fn seg ->
               seg in ["", ".."] or not Regex.match?(~r/\A[A-Za-z0-9._-]+\z/, seg)
             end) do
          {:error, :invalid_path}
        else
          {:ok, Enum.join(segments, "/")}
        end
    end
  end

  defp workdir_ok(_), do: {:error, :invalid_path}

  defp when_ok(nil), do: {:ok, nil}

  defp when_ok(raw) when is_map(raw) and not is_struct(raw) do
    stringified = Map.new(raw, fn {k, v} -> {to_string(k), v} end)

    if map_size(stringified) == 0 do
      {:ok, nil}
    else
      unknown? = Enum.any?(Map.keys(stringified), &(&1 not in @when_allowed_keys))

      if unknown? do
        {:error, :invalid_when}
      else
        with {:ok, acc0} <- validate_when_status(%{}, Map.get(stringified, "status")),
             {:ok, acc1} <- validate_when_events(acc0, Map.get(stringified, "event")),
             {:ok, acc2} <-
               validate_when_ref_filter(acc1, "branch", Map.get(stringified, "branch")),
             {:ok, acc3} <- validate_when_ref_filter(acc2, "tag", Map.get(stringified, "tag")),
             {:ok, acc4} <- validate_when_env_map(acc3, Map.get(stringified, "env")),
             {:ok, acc5} <- validate_when_outputs_map(acc4, Map.get(stringified, "outputs")) do
          if map_size(acc5) == 0, do: {:ok, nil}, else: {:ok, acc5}
        end
      end
    end
  end

  defp when_ok(_), do: {:error, :invalid_when}

  defp validate_when_status(acc, nil), do: {:ok, acc}

  defp validate_when_status(acc, st) when st in ["success", "failure", "always"] do
    {:ok, Map.put(acc, "status", st)}
  end

  defp validate_when_status(_acc, _), do: {:error, :invalid_when}

  defp validate_when_events(acc, nil), do: {:ok, acc}

  defp validate_when_events(acc, ev) when is_binary(ev) do
    trimmed = String.trim(ev)

    if trimmed in @when_allowed_events do
      {:ok, Map.put(acc, "event", trimmed)}
    else
      {:error, :invalid_when}
    end
  end

  defp validate_when_events(acc, list) when is_list(list) and list != [] and length(list) <= 32 do
    cleaned =
      Enum.map(list, fn
        item when is_binary(item) -> String.trim(item)
        _ -> :invalid
      end)

    if Enum.all?(cleaned, &(is_binary(&1) and &1 in @when_allowed_events)) do
      {:ok, Map.put(acc, "event", Enum.uniq(cleaned))}
    else
      {:error, :invalid_when}
    end
  end

  defp validate_when_events(_acc, _), do: {:error, :invalid_when}

  defp validate_when_ref_filter(acc, _field, nil), do: {:ok, acc}

  defp validate_when_ref_filter(acc, field, pat) when is_binary(pat) do
    case clean_when_ref_pattern(pat) do
      {:ok, clean} -> {:ok, Map.put(acc, field, clean)}
      :error -> {:error, :invalid_when}
    end
  end

  defp validate_when_ref_filter(acc, field, list)
       when is_list(list) and list != [] and length(list) <= 32 do
    Enum.reduce_while(list, {:ok, []}, fn item, {:ok, items} ->
      case clean_when_ref_pattern(item) do
        {:ok, clean} -> {:cont, {:ok, items ++ [clean]}}
        :error -> {:halt, {:error, :invalid_when}}
      end
    end)
    |> case do
      {:ok, cleaned} -> {:ok, Map.put(acc, field, Enum.uniq(cleaned))}
      err -> err
    end
  end

  defp validate_when_ref_filter(_acc, _field, _), do: {:error, :invalid_when}

  defp clean_when_ref_pattern(raw) when is_binary(raw) do
    trimmed = String.trim(raw)
    body = String.trim_leading(trimmed, "!")

    if body != "" and byte_size(trimmed) <= 128 and String.valid?(trimmed) and
         not String.contains?(trimmed, [<<0>>, "\r", "\n"]) do
      {:ok, trimmed}
    else
      :error
    end
  end

  defp clean_when_ref_pattern(_), do: :error

  defp validate_when_env_map(acc, nil), do: {:ok, acc}
  defp validate_when_env_map(acc, m) when m == %{}, do: {:ok, acc}

  defp validate_when_env_map(acc, m)
       when is_map(m) and not is_struct(m) and map_size(m) <= 32 do
    Enum.reduce_while(m, {:ok, %{}}, fn {k, v}, {:ok, inner} ->
      ks = to_string(k)

      with true <- Regex.match?(@step_env_key, ks),
           {:ok, clean_v} <- clean_when_match_value(v) do
        {:cont, {:ok, Map.put(inner, ks, clean_v)}}
      else
        _ -> {:halt, {:error, :invalid_when}}
      end
    end)
    |> case do
      {:ok, inner} -> {:ok, Map.put(acc, "env", inner)}
      err -> err
    end
  end

  defp validate_when_env_map(_acc, _), do: {:error, :invalid_when}

  defp validate_when_outputs_map(acc, nil), do: {:ok, acc}
  defp validate_when_outputs_map(acc, m) when m == %{}, do: {:ok, acc}

  defp validate_when_outputs_map(acc, m)
       when is_map(m) and not is_struct(m) and map_size(m) <= 32 do
    out_ref_regex = ~r/\A[a-z0-9][a-z0-9_-]{0,63}\.[A-Za-z_][A-Za-z0-9_-]{0,63}\z/

    Enum.reduce_while(m, {:ok, %{}}, fn {k, v}, {:ok, inner} ->
      ks = to_string(k)

      with true <- Regex.match?(out_ref_regex, ks),
           {:ok, clean_v} <- clean_when_match_value(v) do
        {:cont, {:ok, Map.put(inner, ks, clean_v)}}
      else
        _ -> {:halt, {:error, :invalid_when}}
      end
    end)
    |> case do
      {:ok, inner} -> {:ok, Map.put(acc, "outputs", inner)}
      err -> err
    end
  end

  defp validate_when_outputs_map(_acc, _), do: {:error, :invalid_when}

  defp clean_when_match_value(v) when is_boolean(v), do: {:ok, v}

  defp clean_when_match_value(v) when is_binary(v) do
    if byte_size(v) <= @max_trigger_env_val_bytes and String.valid?(v) and
         not String.contains?(v, <<0>>) do
      {:ok, v}
    else
      :error
    end
  end

  defp clean_when_match_value(list)
       when is_list(list) and list != [] and length(list) <= 32 do
    if Enum.all?(list, fn item ->
         is_binary(item) and byte_size(item) <= @max_trigger_env_val_bytes and
           String.valid?(item) and not String.contains?(item, <<0>>)
       end) do
      {:ok, list}
    else
      :error
    end
  end

  defp clean_when_match_value(_), do: :error

  defp extract_step_commands_and_run_spec(raw, exempt?) when is_map(raw) do
    has_run? = Map.has_key?(raw, "run") and not is_nil(raw["run"])

    raw_cmds = Map.get(raw, "commands")

    has_nonempty_cmds? =
      cond do
        is_nil(raw_cmds) or raw_cmds == [] -> false
        true -> true
      end

    has_script? = Map.has_key?(raw, "script") and not is_nil(raw["script"])
    has_args? = Map.has_key?(raw, "args") and not is_nil(raw["args"])
    persisted_run_spec = Map.get(raw, "run_spec")

    sources_count =
      Enum.count([has_run?, has_nonempty_cmds?, has_script?], &(&1 == true))

    cond do
      sources_count > 1 ->
        {:error, :conflicting_run_and_commands}

      has_args? and not has_script? ->
        {:error, :invalid_pipeline}

      exempt? and sources_count == 0 ->
        {:ok, [], nil}

      has_script? ->
        script_obj = %{"script" => raw["script"]}

        script_obj =
          if has_args?, do: Map.put(script_obj, "args", raw["args"]), else: script_obj

        compile_run_spec(script_obj)

      has_run? ->
        compile_run_spec(raw["run"])

      not is_nil(raw_cmds) ->
        with {:ok, cmds, compiled_spec} <- compile_commands_list(raw_cmds, exempt?) do
          effective_spec =
            cond do
              not is_nil(compiled_spec) ->
                compiled_spec

              not is_nil(persisted_run_spec) ->
                case validate_persisted_run_spec(persisted_run_spec) do
                  {:ok, valid_spec} -> valid_spec
                  :error -> nil
                end

              true ->
                nil
            end

          {:ok, cmds, effective_spec}
        end

      exempt? ->
        {:ok, [], nil}

      true ->
        {:error, :empty_commands}
    end
  end

  defp validate_persisted_run_spec(spec) do
    case compile_run_spec(spec) do
      {:ok, _cmds, clean_spec} when not is_nil(clean_spec) -> {:ok, clean_spec}
      _ -> :error
    end
  end

  defp compile_commands_list(_commands, true) do
    {:ok, [], nil}
  end

  defp compile_commands_list(commands, false) when is_list(commands) do
    filtered =
      Enum.reject(commands, fn
        s when is_binary(s) -> String.trim(s) == ""
        _ -> false
      end)

    if filtered == [] do
      {:error, :empty_commands}
    else
      compile_run_items_list(filtered)
    end
  end

  defp compile_commands_list(_, _), do: {:error, :empty_commands}

  defp compile_run_spec(str) when is_binary(str) do
    trimmed = String.trim(str)

    if trimmed == "" or not String.valid?(trimmed) or String.contains?(trimmed, <<0>>) do
      {:error, :empty_commands}
    else
      {:ok, [trimmed], nil}
    end
  end

  defp compile_run_spec(map) when is_map(map) and not is_struct(map) do
    with {:ok, compiled_cmd, clean_item, true} <- compile_single_run_item(map) do
      {:ok, [compiled_cmd], clean_item}
    end
  end

  defp compile_run_spec(list) when is_list(list) do
    if list == [] do
      {:error, :empty_commands}
    else
      # Distinguish an argv vector `["docker", "build", "."]` vs a list of commands!
      # Wait: in `"run": ["npm ci", "npm test"]`, each string is a POSIX shell command line!
      # Whereas in `"run": [["docker", "build", "-t", "tag", "."], "docker push tag"]`,
      # the inner list is an argv vector!
      # What if someone wrote `"run": ["docker", "build", "-t", "${TAG}", "."]` directly as a single argv?
      # Look at Schema `RunSpec` vs `RunItem`:
      # In `RunSpec`, `oneOf` is `string | array<RunItem> | {script} | {cmd}`.
      # In `array<RunItem>`, strings are POSIX shell commands (like `["npm ci", "npm test"]`),
      # and inner arrays `[["docker", "build", ...]]` are zero-escape argv vectors!
      compile_run_items_list(list)
    end
  end

  defp compile_run_spec(_), do: {:error, :empty_commands}

  defp compile_run_items_list(items) when is_list(items) do
    Enum.reduce_while(items, {:ok, {[], [], false}}, fn item,
                                                        {:ok, {cmds_acc, spec_acc, structured?}} ->
      case compile_single_run_item(item) do
        {:ok, cmd_str, clean_spec_item, item_structured?} ->
          {:cont,
           {:ok,
            {cmds_acc ++ [cmd_str], spec_acc ++ [clean_spec_item],
             structured? or item_structured?}}}

        {:error, _} = err ->
          {:halt, err}
      end
    end)
    |> case do
      {:ok, {[], _spec, _}} ->
        {:error, :empty_commands}

      {:ok, {cmds, spec_items, true}} ->
        {:ok, cmds, spec_items}

      {:ok, {cmds, _spec_items, false}} ->
        {:ok, cmds, nil}

      {:error, _} = err ->
        err
    end
  end

  defp compile_single_run_item(str) when is_binary(str) do
    trimmed = String.trim(str)

    if trimmed == "" or not String.valid?(trimmed) or String.contains?(trimmed, <<0>>) do
      {:error, :empty_commands}
    else
      {:ok, trimmed, trimmed, false}
    end
  end

  defp compile_single_run_item(argv) when is_list(argv) do
    with {:ok, clean_argv, compiled} <- compile_argv_vector(argv) do
      {:ok, compiled, clean_argv, true}
    end
  end

  defp compile_single_run_item(map) when is_map(map) and not is_struct(map) do
    stringified = Map.new(map, fn {k, v} -> {to_string(k), v} end)
    keys = Map.keys(stringified)

    cond do
      Map.has_key?(stringified, "script") and Enum.all?(keys, &(&1 in ["script", "args"])) ->
        compile_script_run_item(stringified["script"], Map.get(stringified, "args"))

      Map.has_key?(stringified, "cmd") and Enum.all?(keys, &(&1 in ["cmd", "args"])) ->
        compile_cmd_run_item(stringified["cmd"], Map.get(stringified, "args"))

      true ->
        {:error, :invalid_pipeline}
    end
  end

  defp compile_single_run_item(_), do: {:error, :empty_commands}

  defp compile_script_run_item(raw_script, raw_args) when is_binary(raw_script) do
    with {:ok, rel_script} <- validate_relative_script_path(raw_script),
         {:ok, clean_args} <- validate_argv_tail(raw_args) do
      exec_target = "./" <> rel_script
      quoted_script = posix_single_quote_literal(exec_target)

      args_suffix =
        case clean_args do
          [] -> ""
          list -> " " <> Enum.map_join(list, " ", &compile_argv_token/1)
        end

      compiled =
        "if [ -x #{quoted_script} ]; then #{quoted_script}#{args_suffix}; " <>
          "elif [ -f #{quoted_script} ]; then sh #{quoted_script}#{args_suffix}; " <>
          "else #{quoted_script}#{args_suffix}; fi"

      clean_obj =
        if clean_args == [] do
          %{"script" => rel_script}
        else
          %{"script" => rel_script, "args" => clean_args}
        end

      {:ok, compiled, clean_obj, true}
    end
  end

  defp compile_script_run_item(_, _), do: {:error, :invalid_path}

  defp validate_relative_script_path(raw) when is_binary(raw) do
    trimmed = String.trim(raw)

    cond do
      trimmed == "" or byte_size(trimmed) > 255 or
        String.starts_with?(trimmed, ["/", "\\", "-"]) or
          String.contains?(trimmed, ["\\", <<0>>, "\r", "\n"]) ->
        {:error, :invalid_path}

      true ->
        segments =
          trimmed
          |> String.split("/")
          |> Enum.reject(&(&1 == "."))

        if segments == [] or
             Enum.any?(segments, fn seg ->
               seg in ["", ".."] or not Regex.match?(~r/\A[A-Za-z0-9._-]+\z/, seg)
             end) do
          {:error, :invalid_path}
        else
          {:ok, Enum.join(segments, "/")}
        end
    end
  end

  defp compile_cmd_run_item(raw_cmd, raw_args) when is_binary(raw_cmd) do
    trimmed_cmd = String.trim(raw_cmd)

    with true <- trimmed_cmd != "" and valid_argv_element?(trimmed_cmd),
         {:ok, clean_args} <- validate_argv_tail(raw_args),
         {:ok, _argv, compiled} <- compile_argv_vector([trimmed_cmd | clean_args]) do
      clean_obj =
        if clean_args == [] do
          %{"cmd" => trimmed_cmd}
        else
          %{"cmd" => trimmed_cmd, "args" => clean_args}
        end

      {:ok, compiled, clean_obj, true}
    else
      {:error, _} = err -> err
      _ -> {:error, :empty_commands}
    end
  end

  defp compile_cmd_run_item(_, _), do: {:error, :empty_commands}

  defp validate_argv_tail(nil), do: {:ok, []}
  defp validate_argv_tail([]), do: {:ok, []}

  defp validate_argv_tail(args) when is_list(args) and length(args) <= 256 do
    if Enum.all?(args, &valid_argv_element?/1) do
      {:ok, args}
    else
      {:error, :invalid_pipeline}
    end
  end

  defp validate_argv_tail(_), do: {:error, :invalid_pipeline}

  defp compile_argv_vector([bin | rest]) when is_binary(bin) and length(rest) <= 256 do
    trimmed_bin = String.trim(bin)

    if trimmed_bin != "" and valid_argv_element?(trimmed_bin) and
         Enum.all?(rest, &valid_argv_element?/1) do
      clean_argv = [trimmed_bin | rest]
      compiled = Enum.map_join(clean_argv, " ", &compile_argv_token/1)
      {:ok, clean_argv, compiled}
    else
      {:error, :empty_commands}
    end
  end

  defp compile_argv_vector(_), do: {:error, :empty_commands}

  defp valid_argv_element?(val) when is_binary(val) do
    byte_size(val) <= @max_trigger_env_val_bytes and String.valid?(val) and
      not String.contains?(val, <<0>>)
  end

  defp valid_argv_element?(_), do: false

  @argv_expr_regex ~r/\$\{(?:outputs\.(?:self|[a-z0-9][a-z0-9_-]{0,63})\.[A-Za-z_][A-Za-z0-9_-]{0,63}|matrix\.[A-Za-z_][A-Za-z0-9_]{0,47}|[A-Za-z_][A-Za-z0-9_]{0,127})\}/

  @doc false
  def compile_argv_token(""), do: "''"

  def compile_argv_token(token) when is_binary(token) do
    matches = Regex.scan(@argv_expr_regex, token, return: :index)

    if matches == [] do
      posix_single_quote_literal(token)
    else
      {parts, last_pos} =
        Enum.reduce(matches, {[], 0}, fn [{start, len}], {acc, pos} ->
          acc =
            if start > pos do
              lit = binary_part(token, pos, start - pos)
              [posix_single_quote_literal(lit) | acc]
            else
              acc
            end

          expr = binary_part(token, start, len)

          [compile_argv_expr(expr) | acc]
          |> then(&{&1, start + len})
        end)

      parts =
        if last_pos < byte_size(token) do
          tail = binary_part(token, last_pos, byte_size(token) - last_pos)
          [posix_single_quote_literal(tail) | parts]
        else
          parts
        end

      parts |> Enum.reverse() |> IO.iodata_to_binary()
    end
  end

  defp compile_argv_expr("${outputs.self." <> rest) do
    key = String.trim_trailing(rest, "}")
    "\"$(__wally_self_out #{key})\""
  end

  defp compile_argv_expr("${outputs." <> rest) do
    inner = String.trim_trailing(rest, "}")
    [step_k, out_k] = String.split(inner, ".", parts: 2)
    "\"${#{wally_out_env_name(step_k, out_k)}}\""
  end

  defp compile_argv_expr("${matrix." <> rest) do
    axis = rest |> String.trim_trailing("}") |> String.upcase()
    "\"${WALLY_MATRIX_#{axis}}\""
  end

  defp compile_argv_expr("${" <> rest) do
    var = String.trim_trailing(rest, "}")
    "\"${#{var}}\""
  end

  defp posix_single_quote_literal(text) when is_binary(text) do
    "'" <> String.replace(text, "'", "'\\''") <> "'"
  end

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
        "workdir" -> :workdir
        "when" -> :when
        "run" -> :run
        "run_spec" -> :run_spec
        "script" -> :script
        "args" -> :args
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
        Map.has_key?(attrs, :env) -> Map.get(attrs, :env)
        true -> nil
      end

    parse_manual_env_map(raw_env)
  end

  defp parse_manual_env_map(nil), do: {:ok, %{}}

  defp parse_manual_env_map(raw_env)
       when is_map(raw_env) and not is_struct(raw_env) and
              map_size(raw_env) <= @max_trigger_env_entries do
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
  end

  defp parse_manual_env_map(_), do: {:error, :invalid_trigger_env}

  defp parse_trigger_inputs(attrs) when is_map(attrs) do
    raw =
      cond do
        Map.has_key?(attrs, "inputs") -> Map.get(attrs, "inputs")
        Map.has_key?(attrs, :inputs) -> Map.get(attrs, :inputs)
        true -> nil
      end

    cond do
      is_nil(raw) -> {:ok, %{}}
      is_map(raw) and not is_struct(raw) -> {:ok, stringify_parameter_keys(raw)}
      true -> {:error, :invalid_parameters}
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

  defp extract_pipeline_parameters(attrs) when is_map(attrs) do
    raw_inputs = Map.get(attrs, "inputs", Map.get(attrs, :inputs))
    raw_params = raw_parameters(attrs)

    cond do
      not is_nil(raw_inputs) and not is_nil(raw_params) ->
        {:error, :conflicting_inputs_and_parameters}

      not is_nil(raw_inputs) ->
        desugar_inputs_to_parameters(raw_inputs)

      true ->
        parameters_ok(raw_params)
    end
  end

  defp desugar_inputs_to_parameters(%Jason.OrderedObject{values: pairs}) when is_list(pairs) do
    desugar_input_pairs(pairs)
  end

  defp desugar_inputs_to_parameters(inputs_map)
       when is_map(inputs_map) and not is_struct(inputs_map) do
    pairs =
      inputs_map
      |> Enum.map(fn {k, v} -> {to_string(k), v} end)
      |> Enum.sort_by(&elem(&1, 0))

    desugar_input_pairs(pairs)
  end

  defp desugar_inputs_to_parameters(_), do: {:error, :invalid_parameters}

  defp desugar_input_pairs([]), do: {:ok, []}

  defp desugar_input_pairs(pairs) when length(pairs) > @max_parameters,
    do: {:error, :invalid_parameters}

  defp desugar_input_pairs(pairs) do
    Enum.reduce_while(pairs, {:ok, {[], MapSet.new()}}, fn {raw_key, raw_spec},
                                                           {:ok, {acc, seen_raw}} ->
      key_str = String.trim(to_string(raw_key))

      cond do
        MapSet.member?(seen_raw, key_str) ->
          {:halt, {:error, :invalid_parameters}}

        not Regex.match?(@input_key_regex, key_str) ->
          {:halt, {:error, :invalid_parameters}}

        true ->
          norm_name = normalize_input_param_name(key_str)

          case desugar_single_input_spec(norm_name, raw_spec) do
            {:ok, param_map} ->
              {:cont, {:ok, {[param_map | acc], MapSet.put(seen_raw, key_str)}}}

            {:error, _} = err ->
              {:halt, err}
          end
      end
    end)
    |> case do
      {:ok, {rev, _}} -> parameters_ok(Enum.reverse(rev))
      {:error, _} = err -> err
    end
  end

  defp normalize_input_param_name(key_str) when is_binary(key_str) do
    key_str
    |> String.trim()
    |> String.upcase()
    |> String.replace("-", "_")
  end

  defp desugar_single_input_spec(norm_name, val) when is_boolean(val) do
    {:ok,
     %{
       "name" => norm_name,
       "type" => "boolean",
       "default" => val,
       "required" => false
     }}
  end

  defp desugar_single_input_spec(norm_name, val) when is_binary(val) do
    {:ok,
     %{
       "name" => norm_name,
       "type" => "string",
       "default" => val,
       "required" => false
     }}
  end

  defp desugar_single_input_spec(norm_name, raw_spec)
       when is_map(raw_spec) and not is_struct(raw_spec) do
    plain = WallyWest.Jsonc.ordered_to_plain(raw_spec)
    stringified = Map.new(plain, fn {k, v} -> {to_string(k), v} end)
    allowed = ~w(type options choices default required description)

    unknown? =
      stringified
      |> Map.keys()
      |> Enum.any?(fn k -> k not in allowed and not String.starts_with?(k, "x_") end)

    has_options? = Map.has_key?(stringified, "options") and not is_nil(stringified["options"])
    has_choices? = Map.has_key?(stringified, "choices") and not is_nil(stringified["choices"])

    cond do
      unknown? ->
        {:error, :invalid_parameters}

      has_options? and has_choices? and stringified["options"] != stringified["choices"] ->
        {:error, :invalid_parameters}

      true ->
        effective_choices =
          cond do
            has_options? -> stringified["options"]
            has_choices? -> stringified["choices"]
            true -> nil
          end

        inferred_type =
          case Map.get(stringified, "type") do
            t when is_binary(t) and t != "" -> String.trim(t)
            nil -> infer_input_spec_type(effective_choices, Map.get(stringified, "default"))
            _ -> :invalid
          end

        if inferred_type == :invalid do
          {:error, :invalid_parameters}
        else
          param_map =
            %{"name" => norm_name, "type" => inferred_type}
            |> maybe_put_raw_param_field(
              "choices",
              effective_choices,
              not is_nil(effective_choices)
            )
            |> maybe_put_raw_param_field(
              "default",
              Map.get(stringified, "default"),
              Map.has_key?(stringified, "default") and not is_nil(stringified["default"])
            )
            |> maybe_put_raw_param_field(
              "required",
              Map.get(stringified, "required"),
              Map.has_key?(stringified, "required") and not is_nil(stringified["required"])
            )
            |> maybe_put_raw_param_field(
              "description",
              Map.get(stringified, "description"),
              Map.has_key?(stringified, "description") and not is_nil(stringified["description"])
            )

          {:ok, param_map}
        end
    end
  end

  defp desugar_single_input_spec(_norm_name, _), do: {:error, :invalid_parameters}

  defp infer_input_spec_type(choices, _default) when is_list(choices), do: "choice"
  defp infer_input_spec_type(_choices, default) when is_boolean(default), do: "boolean"
  defp infer_input_spec_type(_choices, _default), do: "string"

  defp maybe_put_raw_param_field(map, key, val, true), do: Map.put(map, key, val)
  defp maybe_put_raw_param_field(map, _key, _val, false), do: map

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
    raw_choices = resolve_raw_parameter_choices(raw)

    with {:ok, name} <- parameter_name_ok(name),
         {:ok, type} <- parameter_type_ok(type),
         {:ok, choices_val} <- raw_choices,
         {:ok, choices} <- parameter_choices_ok(type, choices_val),
         {:ok, default, has_default} <-
           parameter_default_ok(type, choices, raw),
         {:ok, required} <- parameter_required_ok(parameter_field(raw, "required"), has_default),
         {:ok, desc} <- parameter_description_ok(parameter_field(raw, "description")) do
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

      parsed =
        if is_binary(desc) and desc != "" do
          Map.put(parsed, :description, desc)
        else
          parsed
        end

      {:ok, parsed}
    end
  end

  defp normalize_parameter(_), do: {:error, :invalid_parameters}

  defp resolve_raw_parameter_choices(raw) when is_map(raw) do
    c = parameter_field(raw, "choices")
    o = parameter_field(raw, "options")

    cond do
      not is_nil(c) and not is_nil(o) and c != o -> {:error, :invalid_parameters}
      not is_nil(c) -> {:ok, c}
      not is_nil(o) -> {:ok, o}
      true -> {:ok, nil}
    end
  end

  defp parameter_description_ok(nil), do: {:ok, nil}

  defp parameter_description_ok(desc) when is_binary(desc) do
    trimmed = String.trim(desc)

    if String.length(trimmed) <= 256 and String.valid?(trimmed) and
         not String.contains?(trimmed, <<0>>) do
      {:ok, if(trimmed == "", do: nil, else: trimmed)}
    else
      {:error, :invalid_parameters}
    end
  end

  defp parameter_description_ok(_), do: {:error, :invalid_parameters}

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
        "options" -> :options
        "default" -> :default
        "required" -> :required
        "description" -> :description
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
        case parameter_field(item, "choices") || parameter_field(item, "options") do
          choices when is_list(choices) -> Map.put(parsed, :choices, choices)
          _ -> parsed
        end

      parsed =
        case parameter_field(item, "description") do
          desc when is_binary(desc) and desc != "" -> Map.put(parsed, :description, desc)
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

  defp trigger_inputs(parsed) when is_map(parsed) do
    case Map.get(parsed, :inputs) || Map.get(parsed, "inputs") do
      map when is_map(map) and not is_struct(map) -> stringify_parameter_keys(map)
      nil -> %{}
      _ -> :invalid
    end
  end

  defp normalize_submitted_trigger_inputs(submitted_params, submitted_inputs)
       when is_map(submitted_params) and is_map(submitted_inputs) do
    with {:ok, norm_p} <- normalize_one_submitted_map(submitted_params),
         {:ok, norm_i} <- normalize_one_submitted_map(submitted_inputs) do
      conflict? =
        Enum.any?(norm_i, fn {k, v} ->
          Map.has_key?(norm_p, k) and Map.get(norm_p, k) != v
        end)

      if conflict? do
        {:error, :invalid_parameters}
      else
        {:ok, Map.merge(norm_i, norm_p)}
      end
    end
  end

  defp normalize_one_submitted_map(raw_map) when is_map(raw_map) do
    Enum.reduce_while(raw_map, {:ok, %{}}, fn {raw_k, v}, {:ok, acc} ->
      trimmed = String.trim(to_string(raw_k))

      if Regex.match?(@input_key_regex, trimmed) do
        norm_k = normalize_input_param_name(trimmed)

        if Map.has_key?(acc, norm_k) do
          {:halt, {:error, :invalid_parameters}}
        else
          {:cont, {:ok, Map.put(acc, norm_k, v)}}
        end
      else
        {:halt, {:error, :invalid_parameters}}
      end
    end)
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

  @clean_readonly_pipeline_keys MapSet.new(~w(
    id inserted_at created_at updated_at schema_version definition_hash
    origin provider repo file_path last_run next_fire_at action
  ))

  @clean_root_known_keys MapSet.new(~w(
    $schema name on schedule every_seconds branches inputs parameters
    concurrency runs_on priority workspace_id keep_runs keep_days acl env
    jobs steps
  ))

  @clean_step_runtime_drop_keys MapSet.new(~w(
    run_spec matrix_group matrix_index matrix_total matrix_values
    matrix_fail_fast matrix_max_parallel dynamic_depth parent_step_key
    allowed_secrets
  ))

  @clean_step_known_keys MapSet.new(~w(
    key name needs when if runs_on image network services workdir source
    env uses with approval run commands paths cache reports retry strategy
    timeout_seconds max_log_bytes continue_on_error allow_dynamic_steps
    id_token permissions environment secrets
  ))

  @doc """
  Normaliza um pipeline ou documento `.wally.json` para um mapa Elixir limpo (`%{}`),
  omitindo todos os `null`, `[]`, `%{}` e defaults redundantes (`style: :jobs | :steps`,
  padrão `:jobs`).
  """
  def to_clean_wally_map(pipeline_or_attrs, opts \\ []) do
    pipeline_or_attrs
    |> to_clean_wally_ordered(opts)
    |> WallyWest.Jsonc.ordered_to_plain()
  end

  @doc """
  Formata um pipeline ou documento `.wally.json` em JSON indentado canônico (`pretty: true`)
  usando `%Jason.OrderedObject{}` para ordem top-down determinística das chaves
  (`style: :jobs | :steps`, padrão `:jobs`).
  """
  def format_clean_wally_json(pipeline_or_attrs, opts \\ []) do
    pipeline_or_attrs
    |> to_clean_wally_ordered(opts)
    |> Jason.encode!(pretty: true)
  end

  @doc false
  def to_clean_wally_ordered(pipeline_or_attrs, opts \\ []) do
    style =
      case Keyword.get(opts, :style, :jobs) do
        :steps -> :steps
        "steps" -> :steps
        _ -> :jobs
      end

    raw_doc =
      cond do
        is_binary(pipeline_or_attrs) ->
          case WallyWest.Jsonc.decode_ordered(pipeline_or_attrs) do
            {:ok, ord} -> ord
            _ -> %{}
          end

        true ->
          pipeline_or_attrs
      end

    root = unwrap_clean_root(raw_doc)
    raw_steps = extract_clean_raw_steps(root)
    param_entries = extract_clean_param_entries(root)
    every = clean_fetch(root, "every_seconds", :every_seconds)
    has_every? = is_integer(every) and every >= 1

    pairs =
      []
      |> maybe_append_clean_str("$schema", clean_fetch(root, "$schema", :"$schema"))
      |> maybe_append_clean_str("name", clean_fetch(root, "name", :name))
      |> maybe_append_clean_ordered("on", clean_ordered_on(clean_fetch(root, "on", :on)))
      |> then(fn acc ->
        if has_every? do
          acc ++ [{"every_seconds", every}]
        else
          maybe_append_clean_ordered(
            acc,
            "schedule",
            clean_ordered_schedule(clean_fetch(root, "schedule", :schedule))
          )
        end
      end)
      |> maybe_append_clean_str_list("branches", clean_fetch(root, "branches", :branches))
      |> maybe_append_clean_params(param_entries, style)
      |> maybe_append_clean_ordered(
        "concurrency",
        clean_ordered_concurrency(clean_fetch(root, "concurrency", :concurrency))
      )
      |> maybe_append_clean_str_list("runs_on", clean_fetch(root, "runs_on", :runs_on))
      |> maybe_append_clean_nondefault_str(
        "priority",
        clean_fetch(root, "priority", :priority),
        "normal"
      )
      |> maybe_append_clean_pos_int("keep_runs", clean_fetch(root, "keep_runs", :keep_runs))
      |> maybe_append_clean_pos_int("keep_days", clean_fetch(root, "keep_days", :keep_days))
      |> maybe_append_clean_ordered("acl", clean_ordered_acl(clean_fetch(root, "acl", :acl)))
      |> maybe_append_clean_ordered(
        "env",
        clean_ordered_generic_map(clean_fetch(root, "env", :env))
      )
      |> maybe_append_clean_nondefault_str(
        "workspace_id",
        clean_fetch(root, "workspace_id", :workspace_id),
        "default"
      )
      |> append_clean_extra_pairs(root, @clean_root_known_keys, @clean_readonly_pipeline_keys)
      |> append_clean_jobs_or_steps(raw_steps, style)

    %Jason.OrderedObject{values: pairs}
  end

  defp unwrap_clean_root(%Jason.OrderedObject{values: values} = ord) do
    has_name? = Enum.any?(values, fn {k, _} -> to_string(k) == "name" end)
    inner = Enum.find_value(values, fn {k, v} -> if to_string(k) == "pipeline", do: v end)

    if not has_name? and (is_map(inner) or match?(%Jason.OrderedObject{}, inner)) do
      outer_schema =
        Enum.find_value(values, fn {k, v} ->
          if to_string(k) == "$schema" and is_binary(v) and String.trim(v) != "",
            do: String.trim(v)
        end)

      attach_outer_schema(inner, outer_schema)
    else
      ord
    end
  end

  defp unwrap_clean_root(map) when is_map(map) and not is_struct(map) do
    maybe_unwrap_pipeline_envelope(map)
  end

  defp unwrap_clean_root(_), do: %{}

  defp attach_outer_schema(inner, nil), do: inner

  defp attach_outer_schema(%Jason.OrderedObject{values: values} = ord, schema) do
    if Enum.any?(values, fn {k, _} -> to_string(k) == "$schema" end) do
      ord
    else
      %Jason.OrderedObject{values: [{"$schema", schema} | values]}
    end
  end

  defp attach_outer_schema(map, schema) when is_map(map) do
    if Map.has_key?(map, "$schema") or Map.has_key?(map, :"$schema") do
      map
    else
      Map.put(map, "$schema", schema)
    end
  end

  defp clean_fetch(%Jason.OrderedObject{values: values}, str_key, _atom_key) do
    Enum.find_value(values, fn {k, v} ->
      if to_string(k) == str_key, do: v, else: nil
    end)
  end

  defp clean_fetch(map, str_key, atom_key) when is_map(map) and not is_struct(map) do
    cond do
      Map.has_key?(map, str_key) -> Map.get(map, str_key)
      not is_nil(atom_key) and Map.has_key?(map, atom_key) -> Map.get(map, atom_key)
      true -> nil
    end
  end

  defp clean_fetch(_, _, _), do: nil

  defp clean_has_key?(%Jason.OrderedObject{values: values}, str_key, _atom_key) do
    Enum.any?(values, fn {k, _v} -> to_string(k) == str_key end)
  end

  defp clean_has_key?(map, str_key, atom_key) when is_map(map) and not is_struct(map) do
    Map.has_key?(map, str_key) or (not is_nil(atom_key) and Map.has_key?(map, atom_key))
  end

  defp clean_has_key?(_, _, _), do: false

  defp clean_entries(%Jason.OrderedObject{values: values}) do
    Enum.map(values, fn {k, v} -> {to_string(k), v} end)
  end

  defp clean_entries(map) when is_map(map) and not is_struct(map) do
    map
    |> Enum.map(fn {k, v} -> {to_string(k), v} end)
    |> Enum.sort_by(&elem(&1, 0))
  end

  defp clean_entries(_), do: []

  defp extract_clean_raw_steps(root) do
    raw_jobs = clean_fetch(root, "jobs", :jobs)
    raw_steps = clean_fetch(root, "steps", :steps)

    cond do
      match?(%Jason.OrderedObject{}, raw_jobs) ->
        %Jason.OrderedObject{values: pairs} = raw_jobs

        Enum.flat_map(pairs, fn {jk, jv} ->
          plain_j = WallyWest.Jsonc.ordered_to_plain(jv)

          if is_map(plain_j) and not is_struct(plain_j) do
            key_str = String.trim(to_string(jk))
            name_val = Map.get(plain_j, "name") || key_str
            [plain_j |> Map.put("key", key_str) |> Map.put("name", name_val)]
          else
            []
          end
        end)

      is_map(raw_jobs) and not is_struct(raw_jobs) and map_size(raw_jobs) > 0 ->
        entries =
          Map.new(raw_jobs, fn {k, v} ->
            {String.trim(to_string(k)), WallyWest.Jsonc.ordered_to_plain(v)}
          end)

        ordered_keys = topological_job_keys(entries)

        Enum.flat_map(ordered_keys, fn jk ->
          plain_j = Map.get(entries, jk)

          if is_map(plain_j) and not is_struct(plain_j) do
            name_val = Map.get(plain_j, "name") || jk
            [plain_j |> Map.put("key", jk) |> Map.put("name", name_val)]
          else
            []
          end
        end)

      is_list(raw_steps) ->
        Enum.flat_map(raw_steps, fn item ->
          plain_s = WallyWest.Jsonc.ordered_to_plain(item)
          if is_map(plain_s) and not is_struct(plain_s), do: [plain_s], else: []
        end)

      true ->
        []
    end
  end

  defp extract_clean_param_entries(root) do
    raw_inputs = clean_fetch(root, "inputs", :inputs)
    raw_params = clean_fetch(root, "parameters", :parameters)

    cond do
      match?(%Jason.OrderedObject{}, raw_inputs) or
          (is_map(raw_inputs) and not is_struct(raw_inputs) and map_size(raw_inputs) > 0) ->
        raw_inputs
        |> clean_entries()
        |> Enum.flat_map(&clean_param_entry_from_input/1)

      is_list(raw_params) and raw_params != [] ->
        Enum.flat_map(raw_params, &clean_param_entry_from_parameter/1)

      true ->
        []
    end
  end

  defp clean_param_entry_from_input({raw_k, raw_spec}) do
    ik = String.trim(to_string(raw_k))

    if ik == "" do
      []
    else
      pname = normalize_input_param_name(ik)
      plain_spec = WallyWest.Jsonc.ordered_to_plain(raw_spec)

      cond do
        is_boolean(plain_spec) ->
          [
            %{
              input_key: ik,
              param_name: pname,
              type: "boolean",
              options: nil,
              has_default: true,
              default_val: plain_spec,
              required: false,
              description: nil,
              extra: []
            }
          ]

        is_binary(plain_spec) or is_number(plain_spec) ->
          sv = to_string(plain_spec)
          hd? = String.trim(sv) != ""

          [
            %{
              input_key: ik,
              param_name: pname,
              type: "string",
              options: nil,
              has_default: hd?,
              default_val: if(hd?, do: sv, else: nil),
              required: false,
              description: nil,
              extra: []
            }
          ]

        is_map(plain_spec) and not is_struct(plain_spec) ->
          opts =
            clean_str_list(Map.get(plain_spec, "options") || Map.get(plain_spec, "choices"))

          def_val = Map.get(plain_spec, "default")
          has_def? = Map.has_key?(plain_spec, "default") and not is_nil(def_val) and def_val != ""

          ptype =
            case Map.get(plain_spec, "type") do
              t when is_binary(t) and t != "" -> String.trim(t)
              _ -> infer_input_spec_type(if(opts != [], do: opts, else: nil), def_val)
            end

          req =
            case Map.get(plain_spec, "required") do
              b when is_boolean(b) -> b
              _ -> nil
            end

          desc =
            case Map.get(plain_spec, "description") do
              d when is_binary(d) ->
                td = String.trim(d)
                if td == "", do: nil, else: td

              _ ->
                nil
            end

          extra =
            plain_spec
            |> clean_entries()
            |> Enum.reject(fn {ek, _} ->
              ek in ~w(name type options choices default required description)
            end)
            |> Enum.flat_map(fn {ek, ev} ->
              case prune_clean_value(ev) do
                :omit -> []
                cv -> [{ek, cv}]
              end
            end)

          [
            %{
              input_key: ik,
              param_name: pname,
              type: ptype,
              options: if(opts != [], do: opts, else: nil),
              has_default: has_def?,
              default_val: if(has_def?, do: def_val, else: nil),
              required: req,
              description: desc,
              extra: extra
            }
          ]

        true ->
          []
      end
    end
  end

  defp clean_param_entry_from_parameter(raw_param) do
    plain = WallyWest.Jsonc.ordered_to_plain(raw_param)

    if is_map(plain) and not is_struct(plain) do
      nm =
        (Map.get(plain, "name") || Map.get(plain, :name) || "")
        |> to_string()
        |> String.trim()

      if nm == "" do
        []
      else
        opts =
          clean_str_list(
            Map.get(plain, "choices") || Map.get(plain, :choices) ||
              Map.get(plain, "options") || Map.get(plain, :options)
          )

        has_def_key? = Map.has_key?(plain, "default") or Map.has_key?(plain, :default)
        def_val = Map.get(plain, "default", Map.get(plain, :default))
        has_def? = has_def_key? and not is_nil(def_val) and def_val != ""

        ptype =
          case Map.get(plain, "type") || Map.get(plain, :type) do
            t when is_binary(t) and t != "" -> String.trim(t)
            _ -> infer_input_spec_type(if(opts != [], do: opts, else: nil), def_val)
          end

        req =
          case Map.get(plain, "required", Map.get(plain, :required)) do
            b when is_boolean(b) -> b
            _ -> nil
          end

        desc =
          case Map.get(plain, "description") || Map.get(plain, :description) do
            d when is_binary(d) ->
              td = String.trim(d)
              if td == "", do: nil, else: td

            _ ->
              nil
          end

        extra =
          plain
          |> clean_entries()
          |> Enum.reject(fn {ek, _} ->
            ek in ~w(name type options choices default required description)
          end)
          |> Enum.flat_map(fn {ek, ev} ->
            case prune_clean_value(ev) do
              :omit -> []
              cv -> [{ek, cv}]
            end
          end)

        [
          %{
            input_key: nm,
            param_name: normalize_input_param_name(nm),
            type: ptype,
            options: if(opts != [], do: opts, else: nil),
            has_default: has_def?,
            default_val: if(has_def?, do: def_val, else: nil),
            required: req,
            description: desc,
            extra: extra
          }
        ]
      end
    else
      []
    end
  end

  defp maybe_append_clean_params(acc, [], _style), do: acc

  defp maybe_append_clean_params(acc, entries, :steps) do
    items =
      Enum.map(entries, fn pe ->
        pairs =
          [{"name", pe.param_name}, {"type", pe.type}]
          |> then(&if(is_list(pe.options), do: &1 ++ [{"choices", pe.options}], else: &1))
          |> then(&if(pe.has_default, do: &1 ++ [{"default", pe.default_val}], else: &1))
          |> then(fn p ->
            if pe.required == true or (pe.required == false and not pe.has_default) do
              p ++ [{"required", pe.required}]
            else
              p
            end
          end)
          |> then(
            &if(is_binary(pe.description), do: &1 ++ [{"description", pe.description}], else: &1)
          )
          |> Kernel.++(pe.extra)

        %Jason.OrderedObject{values: pairs}
      end)

    acc ++ [{"parameters", items}]
  end

  defp maybe_append_clean_params(acc, entries, :jobs) do
    input_pairs =
      Enum.map(entries, fn pe ->
        spec_pairs =
          [{"type", pe.type}]
          |> then(&if(is_list(pe.options), do: &1 ++ [{"options", pe.options}], else: &1))
          |> then(&if(pe.has_default, do: &1 ++ [{"default", pe.default_val}], else: &1))
          |> then(fn p ->
            if pe.required == true or (pe.required == false and not pe.has_default) do
              p ++ [{"required", pe.required}]
            else
              p
            end
          end)
          |> then(
            &if(is_binary(pe.description), do: &1 ++ [{"description", pe.description}], else: &1)
          )
          |> Kernel.++(pe.extra)

        {pe.input_key, %Jason.OrderedObject{values: spec_pairs}}
      end)

    acc ++ [{"inputs", %Jason.OrderedObject{values: input_pairs}}]
  end

  defp append_clean_jobs_or_steps(acc, raw_steps, :steps) do
    formatted = Enum.map(raw_steps, &format_clean_step(&1, :steps))
    acc ++ [{"steps", formatted}]
  end

  defp append_clean_jobs_or_steps(acc, raw_steps, :jobs) do
    job_pairs =
      raw_steps
      |> Enum.with_index(1)
      |> Enum.flat_map(fn {step, idx} ->
        jk =
          (clean_fetch(step, "key", :key) || "step-#{idx}")
          |> to_string()
          |> String.trim()

        if jk == "" do
          []
        else
          [{jk, format_clean_step(Map.put(step, "key", jk), :jobs)}]
        end
      end)

    acc ++ [{"jobs", %Jason.OrderedObject{values: job_pairs}}]
  end

  defp format_clean_step(step, style) when is_map(step) do
    k = (clean_fetch(step, "key", :key) || "") |> to_string() |> String.trim()
    raw_name = (clean_fetch(step, "name", :name) || "") |> to_string() |> String.trim()
    nm = if raw_name != "", do: raw_name, else: k
    approval_val = clean_fetch(step, "approval", :approval)
    is_gate? = gate?(approval_val)

    pairs =
      case style do
        :steps ->
          []
          |> maybe_append_clean_str("key", k)
          |> maybe_append_clean_str("name", nm)

        :jobs ->
          if nm != "" and nm != k, do: [{"name", nm}], else: []
      end

    pairs =
      pairs
      |> maybe_append_clean_str_list("needs", clean_fetch(step, "needs", :needs))
      |> maybe_append_clean_ordered(
        "when",
        clean_ordered_when(clean_fetch(step, "when", :when))
      )
      |> maybe_append_clean_nondefault_str("if", clean_fetch(step, "if", :if), "success")
      |> maybe_append_clean_str_list("runs_on", clean_fetch(step, "runs_on", :runs_on))
      |> then(fn acc ->
        if is_gate? do
          acc
        else
          acc
          |> maybe_append_clean_str("image", clean_fetch(step, "image", :image))
          |> maybe_append_clean_nondefault_str(
            "network",
            clean_fetch(step, "network", :network),
            "none"
          )
        end
      end)
      |> maybe_append_clean_services(clean_fetch(step, "services", :services))
      |> then(fn acc ->
        if is_gate? do
          acc
        else
          maybe_append_clean_str(acc, "workdir", clean_fetch(step, "workdir", :workdir))
        end
      end)
      |> maybe_append_clean_ordered(
        "source",
        clean_ordered_source(clean_fetch(step, "source", :source))
      )
      |> maybe_append_clean_ordered(
        "env",
        clean_ordered_generic_map(clean_fetch(step, "env", :env))
      )
      |> maybe_append_clean_str("uses", clean_fetch(step, "uses", :uses))
      |> maybe_append_clean_ordered(
        "with",
        clean_ordered_generic_map(clean_fetch(step, "with", :with))
      )
      |> maybe_append_clean_approval(approval_val, is_gate?)
      |> maybe_append_clean_run_or_commands(step, style, is_gate?)
      |> maybe_append_clean_str_list("paths", clean_fetch(step, "paths", :paths))
      |> maybe_append_clean_ordered(
        "cache",
        clean_ordered_generic_map(clean_fetch(step, "cache", :cache))
      )
      |> maybe_append_clean_ordered(
        "reports",
        clean_ordered_generic_map(clean_fetch(step, "reports", :reports))
      )
      |> maybe_append_clean_ordered(
        "retry",
        clean_ordered_generic_map(clean_fetch(step, "retry", :retry))
      )
      |> maybe_append_clean_ordered(
        "strategy",
        clean_ordered_generic_map(clean_fetch(step, "strategy", :strategy))
      )
      |> maybe_append_clean_timeout(clean_fetch(step, "timeout_seconds", :timeout_seconds))
      |> maybe_append_clean_pos_int(
        "max_log_bytes",
        clean_fetch(step, "max_log_bytes", :max_log_bytes)
      )
      |> maybe_append_clean_true_flag(
        "continue_on_error",
        clean_fetch(step, "continue_on_error", :continue_on_error)
      )
      |> maybe_append_clean_true_flag(
        "allow_dynamic_steps",
        clean_fetch(step, "allow_dynamic_steps", :allow_dynamic_steps)
      )
      |> maybe_append_clean_nondefault_str(
        "id_token",
        clean_fetch(step, "id_token", :id_token),
        "none"
      )
      |> maybe_append_clean_ordered(
        "permissions",
        clean_ordered_generic_map(clean_fetch(step, "permissions", :permissions))
      )
      |> maybe_append_clean_str("environment", clean_fetch(step, "environment", :environment))
      |> maybe_append_clean_secrets(clean_fetch(step, "secrets", :secrets))
      |> append_clean_extra_pairs(step, @clean_step_known_keys, @clean_step_runtime_drop_keys)

    %Jason.OrderedObject{values: pairs}
  end

  defp maybe_append_clean_approval(acc, _val, false), do: acc

  defp maybe_append_clean_approval(acc, val, true) when is_map(val) and not is_struct(val) do
    pairs =
      []
      |> maybe_append_clean_str_list("roles", clean_fetch(val, "roles", :roles))
      |> maybe_append_clean_true_flag(
        "forbid_trigger_author",
        clean_fetch(val, "forbid_trigger_author", :forbid_trigger_author)
      )
      |> maybe_append_clean_pos_int(
        "timeout_minutes",
        clean_fetch(val, "timeout_minutes", :timeout_minutes)
      )

    if pairs == [] do
      acc ++ [{"approval", true}]
    else
      acc ++ [{"approval", %Jason.OrderedObject{values: pairs}}]
    end
  end

  defp maybe_append_clean_approval(acc, _val, true), do: acc ++ [{"approval", true}]

  defp maybe_append_clean_run_or_commands(acc, _step, _style, true), do: acc

  defp maybe_append_clean_run_or_commands(acc, step, style, false) do
    has_run? = clean_has_key?(step, "run", :run) and not is_nil(clean_fetch(step, "run", :run))
    raw_run = clean_fetch(step, "run", :run)
    run_spec = clean_fetch(step, "run_spec", :run_spec)
    raw_script = clean_fetch(step, "script", :script)
    raw_args = clean_fetch(step, "args", :args)
    raw_cmds = clean_fetch(step, "commands", :commands)

    effective_run =
      cond do
        has_run? ->
          raw_run

        is_binary(raw_script) and String.trim(raw_script) != "" ->
          if is_list(raw_args) and raw_args != [] do
            %{"script" => String.trim(raw_script), "args" => Enum.map(raw_args, &to_string/1)}
          else
            %{"script" => String.trim(raw_script)}
          end

        not is_nil(run_spec) ->
          run_spec

        true ->
          nil
      end

    case style do
      :jobs ->
        if not is_nil(effective_run) do
          case prune_clean_run_value(effective_run) do
            :omit -> acc
            cleaned -> acc ++ [{"run", cleaned}]
          end
        else
          cmds = clean_str_list(raw_cmds)
          if cmds != [], do: acc ++ [{"run", cmds}], else: acc
        end

      :steps ->
        cond do
          not is_nil(effective_run) and structured_run_value?(effective_run) ->
            case prune_clean_run_value(effective_run) do
              :omit -> acc
              cleaned -> acc ++ [{"run", cleaned}]
            end

          not is_nil(effective_run) ->
            cmds = clean_str_list(List.wrap(effective_run))
            if cmds != [], do: acc ++ [{"commands", cmds}], else: acc

          true ->
            cmds = clean_str_list(raw_cmds)
            if cmds != [], do: acc ++ [{"commands", cmds}], else: acc
        end
    end
  end

  defp structured_run_value?(val) when is_map(val), do: true

  defp structured_run_value?(list) when is_list(list) do
    Enum.any?(list, &(is_list(&1) or is_map(&1)))
  end

  defp structured_run_value?(_), do: false

  defp prune_clean_run_value(nil), do: :omit

  defp prune_clean_run_value(str) when is_binary(str) do
    if String.trim(str) == "", do: :omit, else: str
  end

  defp prune_clean_run_value(map) when is_map(map) do
    clean_ordered_run_item_map(map) || :omit
  end

  defp prune_clean_run_value(list) when is_list(list) do
    cleaned =
      Enum.flat_map(list, fn
        s when is_binary(s) ->
          if String.trim(s) == "", do: [], else: [s]

        argv when is_list(argv) ->
          if argv == [], do: [], else: [Enum.map(argv, &to_string/1)]

        m when is_map(m) ->
          case clean_ordered_run_item_map(m) do
            nil -> []
            ord -> [ord]
          end

        _ ->
          []
      end)

    if cleaned == [], do: :omit, else: cleaned
  end

  defp prune_clean_run_value(_), do: :omit

  defp clean_ordered_run_item_map(map) do
    plain = WallyWest.Jsonc.ordered_to_plain(map)

    if is_map(plain) do
      pairs =
        []
        |> maybe_append_clean_str("script", Map.get(plain, "script"))
        |> maybe_append_clean_str("cmd", Map.get(plain, "cmd"))
        |> then(fn acc ->
          case Map.get(plain, "args") do
            args when is_list(args) and args != [] ->
              acc ++ [{"args", Enum.map(args, &to_string/1)}]

            _ ->
              acc
          end
        end)

      if pairs == [], do: nil, else: %Jason.OrderedObject{values: pairs}
    else
      nil
    end
  end

  defp clean_ordered_on(nil), do: nil

  defp clean_ordered_on(on) when is_map(on) do
    pairs =
      []
      |> maybe_append_clean_str_list("push", clean_fetch(on, "push", :push))
      |> maybe_append_clean_str_list(
        "merge_request",
        clean_fetch(on, "merge_request", :merge_request)
      )
      |> maybe_append_clean_str_list("tag", clean_fetch(on, "tag", :tag))
      |> maybe_append_clean_str_list("paths", clean_fetch(on, "paths", :paths))
      |> maybe_append_clean_ordered(
        "pipeline",
        clean_ordered_generic_map(clean_fetch(on, "pipeline", :pipeline))
      )

    if pairs == [], do: nil, else: %Jason.OrderedObject{values: pairs}
  end

  defp clean_ordered_on(_), do: nil

  defp clean_ordered_schedule(nil), do: nil

  defp clean_ordered_schedule(sched) when is_map(sched) do
    pairs =
      []
      |> maybe_append_clean_str("cron", clean_fetch(sched, "cron", :cron))
      |> maybe_append_clean_str("timezone", clean_fetch(sched, "timezone", :timezone))

    if pairs == [], do: nil, else: %Jason.OrderedObject{values: pairs}
  end

  defp clean_ordered_schedule(_), do: nil

  defp clean_ordered_concurrency(nil), do: nil

  defp clean_ordered_concurrency(conc) when is_map(conc) do
    group = clean_fetch(conc, "group", :group)
    cancel = clean_fetch(conc, "cancel_in_progress", :cancel_in_progress)

    pairs =
      []
      |> maybe_append_clean_str("group", group)
      |> then(fn acc ->
        if is_boolean(cancel), do: acc ++ [{"cancel_in_progress", cancel}], else: acc
      end)

    if pairs == [], do: nil, else: %Jason.OrderedObject{values: pairs}
  end

  defp clean_ordered_concurrency(_), do: nil

  defp clean_ordered_acl(nil), do: nil

  defp clean_ordered_acl(acl) when is_map(acl) do
    pairs =
      []
      |> maybe_append_clean_str_list("read", clean_fetch(acl, "read", :read))
      |> maybe_append_clean_str_list("operate", clean_fetch(acl, "operate", :operate))

    if pairs == [], do: nil, else: %Jason.OrderedObject{values: pairs}
  end

  defp clean_ordered_acl(_), do: nil

  defp clean_ordered_source(nil), do: nil

  defp clean_ordered_source(src) when is_map(src) do
    pairs =
      []
      |> maybe_append_clean_str("provider", clean_fetch(src, "provider", :provider))
      |> maybe_append_clean_str("repo", clean_fetch(src, "repo", :repo))
      |> maybe_append_clean_str("revision", clean_fetch(src, "revision", :revision))

    if pairs == [], do: nil, else: %Jason.OrderedObject{values: pairs}
  end

  defp clean_ordered_source(_), do: nil

  defp clean_ordered_when(nil), do: nil

  defp clean_ordered_when(w) when is_map(w) do
    pairs =
      Enum.flat_map(@when_allowed_keys, fn wk ->
        val = clean_fetch(w, wk, nil)

        cond do
          wk == "status" and val == "success" ->
            []

          true ->
            case prune_clean_value(val) do
              :omit -> []
              cv -> [{wk, cv}]
            end
        end
      end)

    if pairs == [], do: nil, else: %Jason.OrderedObject{values: pairs}
  end

  defp clean_ordered_when(_), do: nil

  defp clean_ordered_generic_map(nil), do: nil

  defp clean_ordered_generic_map(map) when is_map(map) do
    pairs =
      map
      |> clean_entries()
      |> Enum.flat_map(fn {k, v} ->
        case prune_clean_value(v) do
          :omit -> []
          cv -> [{k, cv}]
        end
      end)

    if pairs == [], do: nil, else: %Jason.OrderedObject{values: pairs}
  end

  defp clean_ordered_generic_map(_), do: nil

  defp maybe_append_clean_services(acc, list) when is_list(list) and list != [] do
    cleaned =
      Enum.flat_map(list, fn svc ->
        if is_map(svc) or match?(%Jason.OrderedObject{}, svc) do
          pairs =
            []
            |> maybe_append_clean_str("alias", clean_fetch(svc, "alias", :alias))
            |> maybe_append_clean_str("image", clean_fetch(svc, "image", :image))
            |> maybe_append_clean_ordered(
              "env",
              clean_ordered_generic_map(clean_fetch(svc, "env", :env))
            )

          if pairs == [], do: [], else: [%Jason.OrderedObject{values: pairs}]
        else
          []
        end
      end)

    if cleaned == [], do: acc, else: acc ++ [{"services", cleaned}]
  end

  defp maybe_append_clean_services(acc, _), do: acc

  defp maybe_append_clean_secrets(acc, "inherit"), do: acc ++ [{"secrets", "inherit"}]
  defp maybe_append_clean_secrets(acc, :inherit), do: acc ++ [{"secrets", "inherit"}]

  defp maybe_append_clean_secrets(acc, list) when is_list(list) do
    maybe_append_clean_str_list(acc, "secrets", list)
  end

  defp maybe_append_clean_secrets(acc, _), do: acc

  defp maybe_append_clean_timeout(acc, n) when is_integer(n) and n > 0 and n != 60 do
    acc ++ [{"timeout_seconds", n}]
  end

  defp maybe_append_clean_timeout(acc, _), do: acc

  defp maybe_append_clean_pos_int(acc, key, n) when is_integer(n) and n > 0 do
    acc ++ [{key, n}]
  end

  defp maybe_append_clean_pos_int(acc, _key, _), do: acc

  defp maybe_append_clean_true_flag(acc, key, true), do: acc ++ [{key, true}]
  defp maybe_append_clean_true_flag(acc, _key, _), do: acc

  defp maybe_append_clean_str(acc, key, val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: acc, else: acc ++ [{key, trimmed}]
  end

  defp maybe_append_clean_str(acc, _key, _), do: acc

  defp maybe_append_clean_nondefault_str(acc, key, val, default_val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "" or trimmed == default_val, do: acc, else: acc ++ [{key, trimmed}]
  end

  defp maybe_append_clean_nondefault_str(acc, _key, _val, _default_val), do: acc

  defp maybe_append_clean_str_list(acc, key, list) do
    cleaned = clean_str_list(list)
    if cleaned == [], do: acc, else: acc ++ [{key, cleaned}]
  end

  defp clean_str_list(list) when is_list(list) do
    list
    |> Enum.flat_map(fn
      v when is_binary(v) ->
        t = String.trim(v)
        if t == "", do: [], else: [t]

      v when is_atom(v) and not is_nil(v) ->
        [Atom.to_string(v)]

      v when is_number(v) ->
        [to_string(v)]

      _ ->
        []
    end)
  end

  defp clean_str_list(_), do: []

  defp maybe_append_clean_ordered(acc, _key, nil), do: acc

  defp maybe_append_clean_ordered(acc, key, %Jason.OrderedObject{values: pairs} = ord)
       when pairs != [] do
    acc ++ [{key, ord}]
  end

  defp maybe_append_clean_ordered(acc, _key, _), do: acc

  defp append_clean_extra_pairs(acc, container, known_set, drop_set) do
    container
    |> clean_entries()
    |> Enum.flat_map(fn {k, v} ->
      if MapSet.member?(known_set, k) or MapSet.member?(drop_set, k) do
        []
      else
        case prune_clean_value(v) do
          :omit -> []
          cv -> [{k, cv}]
        end
      end
    end)
    |> then(&(acc ++ &1))
  end

  defp prune_clean_value(nil), do: :omit

  defp prune_clean_value(str) when is_binary(str) do
    if String.trim(str) == "", do: :omit, else: str
  end

  defp prune_clean_value(atom) when is_atom(atom) and atom not in [true, false, nil] do
    Atom.to_string(atom)
  end

  defp prune_clean_value(list) when is_list(list) do
    cleaned =
      Enum.flat_map(list, fn item ->
        case prune_clean_value(item) do
          :omit -> []
          cv -> [cv]
        end
      end)

    if cleaned == [], do: :omit, else: cleaned
  end

  defp prune_clean_value(%Jason.OrderedObject{} = ord) do
    clean_ordered_generic_map(ord) || :omit
  end

  defp prune_clean_value(map) when is_map(map) and not is_struct(map) do
    clean_ordered_generic_map(map) || :omit
  end

  defp prune_clean_value(other), do: other

  defp json(%DateTime{} = value), do: DateTime.to_iso8601(value)

  defp json(%Jason.OrderedObject{values: values}) when is_list(values) do
    %Jason.OrderedObject{
      values: Enum.map(values, fn {k, v} -> {to_string(k), json(v)} end)
    }
  end

  defp json(value) when is_struct(value), do: json(Map.from_struct(value))

  defp json(value) when is_map(value) do
    Map.new(value, fn {key, item} -> {to_string(key), json(item)} end)
  end

  defp json(value) when is_list(value), do: Enum.map(value, &json/1)

  defp json(value) when is_atom(value) and value not in [true, false, nil],
    do: Atom.to_string(value)

  defp json(value), do: value
end
