defmodule WallyWest do
  @moduledoc """
  API do Wally West. A fila padrão é ETS. Redis não entra neste processo.
  """

  def version do
    case Application.spec(:wally_west, :vsn) do
      vsn when is_list(vsn) and vsn != [] -> List.to_string(vsn)
      vsn when is_binary(vsn) and vsn != "" -> vsn
      _ -> "1.2.2"
    end
  end

  def role do
    raw =
      case Application.get_env(:wally_west, :role) do
        val when is_binary(val) and val != "" -> val
        _ -> System.get_env("WALLY_ROLE")
      end

    case is_binary(raw) && String.downcase(String.trim(raw)) do
      "controller" -> "controller"
      "runner" -> "runner"
      _ -> "all"
    end
  end

  def health do
    serve_ui = serve_ui?()
    current_role = role()
    fleet = WallyWest.Runners.fleet_summary()

    local_slots =
      if Process.whereis(WallyWest.Capacity) do
        WallyWest.Capacity.slots()
      else
        0
      end

    %{
      status: "ok",
      service: "wally-west",
      version: version(),
      role: current_role,
      queue: "ets",
      scheduler_slots: local_slots,
      runners_online: fleet.runners_online,
      fleet_slots: fleet.fleet_slots,
      fleet_busy_slots: fleet.fleet_busy_slots,
      redis: false,
      serve_ui: serve_ui,
      ui_mode: if(serve_ui, do: "standalone", else: "headless"),
      storage_driver: Atom.to_string(WallyWest.Storage.driver()),
      cluster_mode: WallyWest.Storage.postgres?(),
      postgres_ok:
        if(WallyWest.Storage.postgres?(), do: WallyWest.Storage.Postgres.healthy?(), else: nil),
      storage_mode: if(WallyWest.TieredStorage.enabled?(), do: "tiered", else: "inline"),
      storage_recommended: WallyWest.TieredStorage.recommended?(),
      dets_ok: dets_ok?(),
      s3_enabled: WallyWest.ArtifactS3.enabled?(),
      oci_runtime: WallyWest.Sandbox.oci_runtime_name(),
      notifications_configured: WallyWest.Notifications.configured?(),
      connectors: WallyWest.Scm.connector_status()
    }
  end

  def dets_status do
    cond do
      role() == "runner" ->
        %{"queue" => true, "integrations" => true, "runners" => true}

      WallyWest.Storage.postgres?() ->
        pg_ok = WallyWest.Storage.Postgres.healthy?()

        %{
          "queue" => Process.whereis(WallyWest.Queue) != nil and pg_ok,
          "integrations" => Process.whereis(WallyWest.Integrations) != nil and pg_ok,
          "runners" => Process.whereis(WallyWest.Runners) != nil and pg_ok
        }

      true ->
        %{
          "queue" => Process.whereis(WallyWest.Queue) != nil and WallyWest.Store.healthy?(),
          "integrations" =>
            Process.whereis(WallyWest.Integrations) != nil and
              WallyWest.Integrations.dets_healthy?(),
          "runners" =>
            Process.whereis(WallyWest.Runners) != nil and WallyWest.Runners.dets_healthy?()
        }
    end
  end

  def dets_ok? do
    dets_status()
    |> Map.values()
    |> Enum.all?(&(&1 == true))
  end

  def ready do
    current_role = role()
    pg_mode? = WallyWest.Storage.postgres?()
    pg_ok = if pg_mode?, do: WallyWest.Storage.Postgres.healthy?(), else: nil
    dets = dets_status()
    dets_healthy = Enum.all?(Map.values(dets), &(&1 == true))
    procs_healthy = role_processes_alive?(current_role)
    ok? = dets_healthy and procs_healthy

    base = %{
      status: if(ok?, do: "ready", else: "not_ready"),
      service: "wally-west",
      version: version(),
      role: current_role,
      storage_driver: Atom.to_string(WallyWest.Storage.driver()),
      cluster_mode: pg_mode?,
      postgres_ok: pg_ok,
      dets_ok: dets_healthy,
      dets: dets,
      processes_ok: procs_healthy,
      s3_enabled: WallyWest.ArtifactS3.enabled?()
    }

    if ok? do
      {:ok, base}
    else
      {:error, Map.put(base, :error, "SERVICE_UNAVAILABLE")}
    end
  end

  defp role_processes_alive?("runner") do
    Enum.all?(
      [
        WallyWest.PubSub,
        WallyWest.Capacity,
        WallyWest.Proc,
        WallyWest.JobSupervisor,
        WallyWest.Runner.Agent
      ],
      &(Process.whereis(&1) != nil)
    )
  end

  defp role_processes_alive?("controller") do
    extra = if WallyWest.Storage.postgres?(), do: [WallyWest.Storage.Postgres], else: []

    Enum.all?(
      extra ++
        [
          WallyWest.PubSub,
          WallyWest.Integrations,
          WallyWest.Audit,
          WallyWest.Templates,
          WallyWest.Runners,
          WallyWest.Queue,
          WallyWest.Dispatcher
        ],
      &(Process.whereis(&1) != nil)
    )
  end

  defp role_processes_alive?(_all) do
    extra = if WallyWest.Storage.postgres?(), do: [WallyWest.Storage.Postgres], else: []

    Enum.all?(
      extra ++
        [
          WallyWest.PubSub,
          WallyWest.Capacity,
          WallyWest.Integrations,
          WallyWest.Audit,
          WallyWest.Templates,
          WallyWest.Runners,
          WallyWest.Queue,
          WallyWest.Proc,
          WallyWest.JobSupervisor,
          WallyWest.Dispatcher
        ],
      &(Process.whereis(&1) != nil)
    )
  end

  def lint_pipeline(input) do
    with {:ok, candidate} <- extract_lint_candidate(input),
         {:ok, parsed} <- WallyWest.Contract.parse_pipeline(candidate),
         :ok <- WallyWest.Templates.assert_pipeline_steps(parsed.steps) do
      {:ok,
       %{
         "valid" => true,
         "ok" => true,
         "name" => parsed.name,
         "steps_count" => length(parsed.steps),
         "definition_hash" => WallyWest.Contract.definition_hash(parsed),
         "warnings" => WallyWest.Contract.extension_warnings(candidate),
         "pipeline" => WallyWest.Contract.to_json(parsed)
       }}
    else
      {:error, reason} ->
        {:error, reason}
    end
  end

  defp extract_lint_candidate(raw) when is_binary(raw) do
    case WallyWest.Jsonc.decode_pipeline(raw) do
      {:ok, decoded} when is_map(decoded) -> extract_lint_candidate(decoded)
      _ -> {:error, :invalid_jsonc}
    end
  end

  defp extract_lint_candidate(%{"raw" => raw} = map)
       when is_binary(raw) and not is_map_key(map, "steps") and not is_map_key(map, "jobs") do
    extract_lint_candidate(raw)
  end

  defp extract_lint_candidate(%{raw: raw} = map)
       when is_binary(raw) and not is_map_key(map, :steps) and not is_map_key(map, :jobs) do
    extract_lint_candidate(raw)
  end

  defp extract_lint_candidate(%{"content" => raw} = map)
       when is_binary(raw) and not is_map_key(map, "steps") and not is_map_key(map, "jobs") do
    extract_lint_candidate(raw)
  end

  defp extract_lint_candidate(%{content: raw} = map)
       when is_binary(raw) and not is_map_key(map, :steps) and not is_map_key(map, :jobs) do
    extract_lint_candidate(raw)
  end

  defp extract_lint_candidate(%Jason.OrderedObject{} = ordered) do
    {:ok, ordered}
  end

  defp extract_lint_candidate(decoded) when is_map(decoded) and not is_struct(decoded) do
    {:ok, unwrap_pipeline_envelope(decoded)}
  end

  defp extract_lint_candidate(_), do: {:error, :invalid_pipeline}

  defp unwrap_pipeline_envelope(decoded) when is_map(decoded) do
    inner = decoded["pipeline"]

    if is_map(inner) and
         (is_list(Map.get(inner, "steps")) or is_map(Map.get(inner, "jobs"))) do
      inner
    else
      decoded
    end
  end

  def serve_ui? do
    WallyWest.SystemUi.serve_ui?()
  end

  def ui_dir do
    root = File.cwd!()

    candidates =
      case Application.get_env(:wally_west, :ui_dir) do
        dir when is_binary(dir) and dir != "" -> [dir]
        _ -> []
      end ++
        [
          Path.join(root, "frontend"),
          Path.join(root, "priv/static"),
          Application.app_dir(:wally_west, "priv/static")
        ]

    Enum.find(candidates, fn dir -> File.regular?(Path.join(dir, "index.html")) end)
  end

  def create_pipeline(attrs, actor \\ "system") do
    with {:ok, parsed} <- WallyWest.Contract.parse_pipeline(attrs),
         :ok <- WallyWest.Templates.assert_pipeline_steps(parsed.steps),
         :ok <- WallyWest.Upstream.assert_save(nil, parsed.name, parsed.on) do
      pipeline = WallyWest.Queue.put_pipeline(parsed)
      sync_schedule(pipeline)

      WallyWest.Audit.record(
        actor,
        "pipeline.create",
        "pipeline",
        pipeline.id,
        nil,
        WallyWest.Audit.pipeline_hash(pipeline)
      )

      {:ok, pipeline}
    end
  end

  def update_pipeline(id, attrs, actor \\ "system") do
    case WallyWest.Queue.get_pipeline(id) do
      nil ->
        {:error, :not_found}

      current ->
        if pipeline_gitops?(current) do
          {:error, :gitops_readonly}
        else
          with {:ok, parsed} <- WallyWest.Contract.parse_pipeline(attrs),
               :ok <- WallyWest.Templates.assert_pipeline_steps(parsed.steps),
               parsed = preserve_omitted_schedule(attrs, current, parsed),
               parsed = preserve_omitted_concurrency(attrs, current, parsed),
               parsed = preserve_omitted_on(attrs, current, parsed),
               parsed = preserve_omitted_parameters(attrs, current, parsed),
               parsed = preserve_omitted_keep(attrs, current, parsed, "keep_runs", :keep_runs),
               parsed = preserve_omitted_keep(attrs, current, parsed, "keep_days", :keep_days),
               parsed = preserve_omitted_acl(attrs, current, parsed),
               parsed = preserve_omitted_runs_on(attrs, current, parsed),
               parsed = preserve_omitted_env(attrs, current, parsed),
               :ok <- WallyWest.Upstream.assert_save(id, parsed.name, parsed.on),
               {:ok, updated} <- WallyWest.Queue.replace_pipeline(id, parsed) do
            sync_schedule(updated)

            WallyWest.Audit.record(
              actor,
              "pipeline.update",
              "pipeline",
              updated.id,
              WallyWest.Audit.pipeline_hash(current),
              WallyWest.Audit.pipeline_hash(updated)
            )

            {:ok, updated}
          end
        end
    end
  end

  def bind_pipeline(id, attrs, actor \\ "system") do
    case WallyWest.Queue.get_pipeline(id) do
      nil ->
        {:error, :not_found}

      current ->
        with {:ok, parsed} <- WallyWest.Contract.parse_bind(attrs),
             {:ok, bound} <- WallyWest.Queue.bind_pipeline(id, parsed) do
          WallyWest.Audit.record(
            actor,
            "pipeline.bind",
            "pipeline",
            bound.id,
            WallyWest.Audit.bind_hash(current),
            WallyWest.Audit.bind_hash(bound)
          )

          {:ok, bound}
        end
    end
  end

  def sync_gitops_pipeline(id, attrs \\ %{}, actor \\ "system")

  def sync_gitops_pipeline(id, attrs, actor) when is_map(attrs) and not is_struct(attrs) do
    case get_pipeline(id) do
      nil ->
        {:error, :not_found}

      pipeline ->
        provider = blank_to_nil(Map.get(pipeline, :provider))
        repo = blank_to_nil(Map.get(pipeline, :repo))

        if pipeline_gitops?(pipeline) and provider in ["github", "gitlab"] and is_binary(repo) do
          raw_ref =
            cond do
              Map.has_key?(attrs, "ref") -> Map.get(attrs, "ref")
              Map.has_key?(attrs, :ref) -> Map.get(attrs, :ref)
              true -> nil
            end

          if not is_nil(raw_ref) and not is_binary(raw_ref) do
            {:error, :invalid_revision}
          else
            ref = blank_to_nil(raw_ref) || default_sync_ref(pipeline)

            if valid_sync_ref?(repo, ref) do
              file_path = WallyWest.Contract.effective_file_path(Map.get(pipeline, :file_path))

              with {:ok, dag} <- fetch_git_dag(provider, repo, file_path, ref) do
                maybe_upsert_git_dag(pipeline, dag, actor)
              end
            else
              {:error, :invalid_revision}
            end
          end
        else
          {:error, :invalid_bind}
        end
    end
  end

  def sync_gitops_pipeline(_id, _attrs, _actor), do: {:error, :invalid_revision}

  defp default_sync_ref(pipeline) when is_map(pipeline) do
    on = Map.get(pipeline, :on) || Map.get(pipeline, "on")

    push_branches =
      if is_map(on) do
        Map.get(on, "push") || Map.get(on, :push) || []
      else
        []
      end

    branches = Map.get(pipeline, :branches) || Map.get(pipeline, "branches") || []

    candidates =
      if(is_list(push_branches), do: push_branches, else: []) ++
        if(is_list(branches), do: branches, else: [])

    Enum.find_value(candidates, "main", fn item ->
      case blank_to_nil(item) do
        b when is_binary(b) ->
          clean = String.replace_prefix(b, "refs/heads/", "")

          if clean != "" and not String.contains?(clean, ["*", "?"]) and
               WallyWest.Scm.ref_ok?("repo", clean) do
            clean
          else
            nil
          end

        _ ->
          nil
      end
    end)
  end

  defp valid_sync_ref?(repo, ref) when is_binary(repo) and is_binary(ref) do
    trimmed = String.trim(ref)

    trimmed != "" and
      not String.starts_with?(trimmed, "-") and
      not String.contains?(trimmed, ["..", "@{"]) and
      WallyWest.Scm.ref_ok?(repo, trimmed)
  end

  defp valid_sync_ref?(_, _), do: false

  defp pipeline_gitops?(pipeline) when is_map(pipeline) do
    Map.get(pipeline, :origin) in [:git, "git"]
  end

  defp pipeline_gitops?(_), do: false

  def list_pipelines, do: WallyWest.Queue.list_pipelines()
  def get_pipeline(id), do: WallyWest.Queue.get_pipeline(id)

  def delete_pipeline(id, actor \\ "system") do
    current = WallyWest.Queue.get_pipeline(id)

    case WallyWest.Queue.delete_pipeline(id) do
      {:ok, payload} ->
        if is_map(current) do
          WallyWest.Audit.record(
            actor,
            "pipeline.delete",
            "pipeline",
            id,
            WallyWest.Audit.pipeline_hash(current),
            nil
          )
        end

        {:ok, payload}

      other ->
        other
    end
  end

  def list_pipeline_refs(id) when is_binary(id) do
    case get_pipeline(id) do
      nil ->
        {:error, :not_found}

      pipeline ->
        case pipeline_scm_source(pipeline) do
          {:ok, provider, repo} -> WallyWest.Integrations.list_refs(provider, repo)
          {:error, reason} -> {:error, reason}
        end
    end
  end

  def list_pipeline_refs(_), do: {:error, :not_found}

  def create_trigger(pipeline_id, attrs) do
    WallyWest.Dispatcher.trigger(pipeline_id, attrs)
  end

  def cancel_job(id) do
    case WallyWest.Queue.cancel(id) do
      {:ok, job} = ok ->
        WallyWest.Dispatcher.step_finished(job.pipeline_id, job.trigger_id)
        ok

      other ->
        other
    end
  end

  def cancel_run(id) when is_binary(id) do
    trigger = WallyWest.Queue.get_trigger(id)

    jobs =
      id
      |> WallyWest.Queue.list_jobs_for_trigger()
      |> Enum.reject(&(Map.get(&1, :superseded, false) == true))

    cond do
      is_nil(trigger) and jobs == [] ->
        {:error, :not_found}

      is_map(trigger) and Map.get(trigger, :rule) == true ->
        {:error, :not_cancellable}

      true ->
        cancellable =
          Enum.filter(jobs, &(&1.status in ["queued", "running", "waiting_approval"]))

        if cancellable == [] do
          {:error, :not_cancellable}
        else
          Enum.each(cancellable, fn job ->
            _ = WallyWest.Queue.cancel(job.id)
          end)

          pipeline_id =
            cond do
              is_map(trigger) -> trigger.pipeline_id
              jobs != [] -> hd(jobs).pipeline_id
              true -> nil
            end

          if is_binary(pipeline_id) do
            WallyWest.Dispatcher.step_finished(pipeline_id, id)
          end

          case Enum.find(WallyWest.Run.list(), &(&1.id == id)) do
            run when is_map(run) -> {:ok, run}
            _ -> {:error, :not_found}
          end
        end
    end
  end

  def cancel_run(_), do: {:error, :not_found}

  defp preserve_omitted_schedule(attrs, current, parsed)
       when is_map(attrs) and is_map(parsed) do
    has_schedule? = Map.has_key?(attrs, "schedule") or Map.has_key?(attrs, :schedule)

    has_every? =
      Map.has_key?(attrs, "every_seconds") or Map.has_key?(attrs, :every_seconds)

    if has_schedule? or has_every? do
      parsed
    else
      Map.put(parsed, :schedule, Map.get(current, :schedule))
    end
  end

  defp preserve_omitted_concurrency(attrs, current, parsed)
       when is_map(attrs) and is_map(parsed) do
    if Map.has_key?(attrs, "concurrency") or Map.has_key?(attrs, :concurrency) do
      parsed
    else
      Map.put(parsed, :concurrency, Map.get(current, :concurrency))
    end
  end

  defp preserve_omitted_on(attrs, current, parsed) when is_map(attrs) and is_map(parsed) do
    if Map.has_key?(attrs, "on") or Map.has_key?(attrs, :on) do
      parsed
    else
      Map.put(parsed, :on, Map.get(current, :on))
    end
  end

  defp preserve_omitted_parameters(attrs, current, parsed)
       when is_map(attrs) and is_map(parsed) do
    if Map.has_key?(attrs, "parameters") or Map.has_key?(attrs, :parameters) do
      parsed
    else
      Map.put(parsed, :parameters, Map.get(current, :parameters) || [])
    end
  end

  defp preserve_omitted_keep(attrs, current, parsed, string_key, atom_key)
       when is_map(attrs) and is_map(parsed) do
    if Map.has_key?(attrs, string_key) or Map.has_key?(attrs, atom_key) do
      parsed
    else
      Map.put(parsed, atom_key, Map.get(current, atom_key))
    end
  end

  defp preserve_omitted_acl(attrs, current, parsed) when is_map(attrs) and is_map(parsed) do
    if Map.has_key?(attrs, "acl") or Map.has_key?(attrs, :acl) do
      parsed
    else
      Map.put(parsed, :acl, Map.get(current, :acl))
    end
  end

  defp preserve_omitted_runs_on(attrs, current, parsed) when is_map(attrs) and is_map(parsed) do
    if Map.has_key?(attrs, "runs_on") or Map.has_key?(attrs, :runs_on) do
      parsed
    else
      Map.put(parsed, :runs_on, Map.get(current, :runs_on) || [])
    end
  end

  defp preserve_omitted_env(attrs, current, parsed) when is_map(attrs) and is_map(parsed) do
    if Map.has_key?(attrs, "env") or Map.has_key?(attrs, :env) do
      parsed
    else
      Map.put(parsed, :env, Map.get(current, :env) || %{})
    end
  end

  defp pipeline_scm_source(%{steps: steps}) when is_list(steps) do
    source =
      Enum.find_value(steps, fn step ->
        src = Map.get(step, :source) || Map.get(step, "source")

        provider = src && (Map.get(src, :provider) || Map.get(src, "provider"))
        repo = src && (Map.get(src, :repo) || Map.get(src, "repo"))

        if is_binary(provider) and provider != "" and is_binary(repo) and repo != "" do
          {provider, repo}
        else
          nil
        end
      end)

    case source do
      {provider, repo} -> {:ok, provider, repo}
      _ -> {:error, :invalid_source}
    end
  end

  defp pipeline_scm_source(_), do: {:error, :invalid_source}

  def approve_job(id, audit \\ %{}, ctx \\ :internal) do
    decide_gate(id, audit, ctx, :approve)
  end

  def reject_job(id, audit \\ %{}, ctx \\ :internal) do
    decide_gate(id, audit, ctx, :reject)
  end

  defp decide_gate(id, audit, ctx, action) do
    case WallyWest.Queue.get_job(id) do
      %{status: "waiting_approval"} = job ->
        if WallyWest.Gate.due?(job, WallyWest.Clock.utc_now()) do
          _ = WallyWest.Dispatcher.expire_gates(WallyWest.Clock.utc_now())
          {:error, :not_approvable}
        else
          case authorize_gate(job, ctx) do
            :ok ->
              result =
                case action do
                  :approve -> WallyWest.Queue.approve(id, audit)
                  :reject -> WallyWest.Queue.reject(id, audit)
                end

              case result do
                {:ok, decided} = ok ->
                  if decided.status == "queued" do
                    WallyWest.Dispatcher.nudge()
                  else
                    WallyWest.Dispatcher.step_finished(decided.pipeline_id, decided.trigger_id)
                  end

                  ok

                other ->
                  other
              end

            {:error, reason} ->
              {:error, reason}
          end
        end

      _ ->
        {:error, :not_approvable}
    end
  end

  defp authorize_gate(_job, :internal), do: :ok
  defp authorize_gate(job, ctx), do: WallyWest.Gate.authorize(job, ctx)

  def retry_job(id) do
    case WallyWest.Queue.get_job(id) do
      %{status: status, pipeline_id: pipeline_id, trigger_id: trigger_id, step_key: key} = job
      when status in ["failed", "cancelled"] ->
        if Map.get(job, :superseded, false) do
          {:error, :not_retriable}
        else
          with {:ok, _} <- WallyWest.Queue.supersede(id),
               pipeline when is_map(pipeline) <- WallyWest.Queue.get_pipeline(pipeline_id),
               step when is_map(step) <-
                 Enum.find(run_graph(trigger_id, pipeline), &(&1.key == key)) do
            next_attempt = Map.get(job, :attempt, 1) + 1

            job =
              WallyWest.Queue.enqueue(pipeline, %{id: trigger_id}, step, attempt: next_attempt)

            WallyWest.Dispatcher.step_finished(pipeline_id, trigger_id)
            {:ok, job}
          else
            _ -> {:error, :not_retriable}
          end
        end

      _ ->
        {:error, :not_retriable}
    end
  end

  def ingest_webhook(provider, pipeline_id, payload, headers \\ %{})

  def ingest_webhook(provider, pipeline_id, payload, headers) when is_map(payload) do
    case get_pipeline(pipeline_id) do
      nil ->
        {:error, :not_found}

      pipeline ->
        ingest_webhook_pipeline(provider, pipeline, payload, headers)
    end
  end

  def ingest_webhook(_, _, _, _), do: {:error, :invalid_webhook}

  def ingest_webhook_by_payload(provider, payload, headers \\ %{})

  def ingest_webhook_by_payload(provider, payload, headers) when is_map(payload) do
    case WallyWest.Scm.classify(provider, payload, headers) do
      {:ignore, reason} ->
        {:ok, :ignored, %{status: "ignored", reason: reason}}

      {:error, reason} ->
        {:error, reason}

      {:ok, classified} ->
        target_repo = Map.get(classified, :repo)

        matching =
          list_pipelines()
          |> Enum.filter(fn pipeline ->
            blank_to_nil(Map.get(pipeline, :provider)) == provider and
              repos_equal?(blank_to_nil(Map.get(pipeline, :repo)), target_repo)
          end)

        if matching == [] do
          {:ok, :ignored,
           %{
             status: "ignored",
             reason: "NO_MATCHING_PIPELINE",
             provider: provider,
             repo: target_repo,
             matched_pipelines: 0,
             triggered_count: 0,
             data: []
           }}
        else
          {triggers, ignored, errors} =
            Enum.reduce(matching, {[], [], []}, fn pipeline, {acc_t, acc_i, acc_e} ->
              case ingest_webhook_classified(provider, pipeline, payload, headers, classified) do
                {:ok, %{status: "ignored"} = ig} ->
                  {acc_t, acc_i ++ [ig], acc_e}

                {:ok, trigger} ->
                  {acc_t ++ [trigger], acc_i, acc_e}

                {:error, reason} ->
                  {acc_t, acc_i, acc_e ++ [reason]}
              end
            end)

          cond do
            triggers != [] ->
              {:ok, :triggered,
               %{
                 provider: provider,
                 repo: target_repo,
                 matched_pipelines: length(matching),
                 triggers: triggers
               }}

            errors != [] ->
              {:error, hd(errors)}

            true ->
              first_reason =
                case ignored do
                  [%{reason: r} | _] -> r
                  _ -> "BRANCH_FILTER"
                end

              {:ok, :ignored,
               %{
                 status: "ignored",
                 reason: first_reason,
                 provider: provider,
                 repo: target_repo,
                 matched_pipelines: length(matching),
                 triggered_count: 0,
                 data: []
               }}
          end
        end
    end
  end

  def ingest_webhook_by_payload(_, _, _), do: {:error, :invalid_webhook}

  defp ingest_webhook_pipeline(provider, pipeline, payload, headers) do
    case WallyWest.Scm.classify(provider, payload, headers) do
      {:ignore, reason} ->
        {:ok, %{status: "ignored", reason: reason}}

      {:error, reason} ->
        {:error, reason}

      {:ok, classified} ->
        ingest_webhook_classified(provider, pipeline, payload, headers, classified)
    end
  end

  defp ingest_webhook_classified(provider, pipeline, payload, headers, classified) do
    with :ok <- bind_payload_repo(pipeline, provider, classified) do
      default_branch = payload_default_branch(payload)
      classified_branch = Map.get(classified, :branch) || Map.get(classified, :filter)

      if Map.get(classified, :event) == "push" and classified_branch == default_branch do
        with {:ok, dag} <- resolve_webhook_dag(pipeline, classified),
             {:ok, live} <- maybe_upsert_git_dag(pipeline, dag) do
          case check_webhook_filters(live, classified) do
            :ok ->
              create_trigger(live.id, %{
                "kind" => "webhook",
                "provider" => provider,
                "payload" => payload,
                "headers" => headers,
                "snapshot_steps" => dag.steps
              })

            {:ignore, reason} ->
              {:ok, %{status: "ignored", reason: reason}}
          end
        end
      else
        case check_webhook_filters(pipeline, classified) do
          :ok ->
            with {:ok, dag} <- resolve_webhook_dag(pipeline, classified) do
              case check_webhook_filters(dag, classified) do
                :ok ->
                  create_trigger(pipeline.id, %{
                    "kind" => "webhook",
                    "provider" => provider,
                    "payload" => payload,
                    "headers" => headers,
                    "snapshot_steps" => dag.steps
                  })

                {:ignore, reason} ->
                  {:ok, %{status: "ignored", reason: reason}}
              end
            end

          {:ignore, reason} ->
            {:ok, %{status: "ignored", reason: reason}}
        end
      end
    end
  end

  defp payload_default_branch(payload) when is_map(payload) do
    raw =
      blank_to_nil(get_in(payload, ["project", "default_branch"])) ||
        blank_to_nil(get_in(payload, ["repository", "default_branch"])) ||
        "main"

    raw
    |> String.replace_prefix("refs/heads/", "")
    |> blank_to_nil() || "main"
  end

  defp bind_payload_repo(pipeline, provider, normalized) do
    bound_provider = blank_to_nil(Map.get(pipeline, :provider))
    bound_repo = blank_to_nil(Map.get(pipeline, :repo))

    cond do
      is_nil(bound_provider) and is_nil(bound_repo) ->
        :ok

      is_binary(bound_provider) and bound_provider != provider ->
        {:error, :pipeline_repo_mismatch}

      repos_equal?(bound_repo, Map.get(normalized, :repo)) ->
        :ok

      true ->
        {:error, :pipeline_repo_mismatch}
    end
  end

  defp resolve_webhook_dag(pipeline, normalized) do
    if pipeline_gitops?(pipeline) do
      load_git_dag(pipeline, Map.get(normalized, :revision))
    else
      {:ok, pipeline}
    end
  end

  defp load_git_dag(pipeline, sha) do
    repo = blank_to_nil(Map.get(pipeline, :repo))
    provider = blank_to_nil(Map.get(pipeline, :provider))
    file_path = WallyWest.Contract.effective_file_path(Map.get(pipeline, :file_path))

    cond do
      provider not in ["gitlab", "github"] or is_nil(repo) ->
        {:error, :pipeline_file_missing}

      not commit_sha?(sha) ->
        {:error, :pipeline_file_missing}

      true ->
        fetch_git_dag(provider, repo, file_path, sha)
    end
  end

  defp fetch_git_dag(provider, repo, file_path, sha) do
    params = %{
      "repo" => repo,
      "path" => file_path,
      "ref" => sha
    }

    raw_result =
      case provider do
        "gitlab" -> WallyWest.GitlabApi.read_blob(params)
        "github" -> WallyWest.GithubApi.read_file(params)
      end

    case raw_result do
      {:ok, %{"present" => false}} ->
        {:error, :pipeline_file_missing}

      {:ok, %{"error" => "WALLY_JSON_TOO_LARGE"}} ->
        {:error, :pipeline_file_too_large}

      {:ok, %{"error" => "INVALID_WALLY_JSON"}} ->
        {:error, :pipeline_file_invalid}

      {:ok, %{"present" => true, "content" => body}} when is_binary(body) ->
        parse_git_dag_body(body)

      {:ok, %{"present" => true}} ->
        {:error, :pipeline_file_invalid}

      {:error, :wally_json_too_large} ->
        {:error, :pipeline_file_too_large}

      {:error, :invalid_revision} ->
        {:error, :pipeline_file_missing}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp parse_git_dag_body(body) when is_binary(body) do
    case WallyWest.Jsonc.decode_pipeline(body) do
      {:ok, decoded} when is_map(decoded) ->
        inner = decoded["pipeline"]

        candidate =
          if is_map(inner) and
               (is_list(Map.get(inner, "steps")) or is_map(Map.get(inner, "jobs"))) do
            inner
          else
            decoded
          end

        explicit_acl? = Map.has_key?(candidate, "acl") or Map.has_key?(candidate, :acl)

        case WallyWest.Contract.parse_pipeline(candidate) do
          {:ok, parsed} ->
            case WallyWest.Templates.assert_pipeline_steps(parsed.steps) do
              :ok -> {:ok, Map.put(parsed, :git_explicit_acl, explicit_acl?)}
              {:error, _} -> {:error, :pipeline_file_invalid}
            end

          {:error, _} ->
            {:error, :pipeline_file_invalid}
        end

      _ ->
        {:error, :pipeline_file_invalid}
    end
  end

  defp maybe_upsert_git_dag(pipeline, dag, actor \\ "system") do
    if pipeline_gitops?(pipeline) do
      explicit_acl? = Map.get(dag, :git_explicit_acl, false)
      dag_acl = Map.get(dag, :acl)
      current_acl = Map.get(pipeline, :acl)

      cond do
        (dag_acl != nil or explicit_acl?) and dag_acl != current_acl ->
          {:error, :pipeline_file_invalid}

        true ->
          clean_dag = Map.delete(dag, :git_explicit_acl)

          case WallyWest.Upstream.assert_gitops_save(pipeline, clean_dag) do
            {:error, reason} ->
              {:error, reason}

            :ok ->
              upsert_git_dag(pipeline, clean_dag, actor)
          end
      end
    else
      {:ok, pipeline}
    end
  end

  defp upsert_git_dag(pipeline, dag, actor) do
    if pipeline_gitops?(pipeline) do
      case WallyWest.Queue.upsert_gitops_pipeline(pipeline.id, dag) do
        {:ok, updated} ->
          sync_schedule(updated)

          if WallyWest.Audit.pipeline_hash(pipeline) != WallyWest.Audit.pipeline_hash(updated) do
            audit_actor = if actor != "system", do: actor, else: "system"

            WallyWest.Audit.record(
              audit_actor,
              "pipeline.update",
              "pipeline",
              updated.id,
              WallyWest.Audit.pipeline_hash(pipeline),
              WallyWest.Audit.pipeline_hash(updated)
            )
          end

          {:ok, updated}

        {:error, reason} ->
          {:error, reason}
      end
    else
      {:ok, pipeline}
    end
  end

  defp commit_sha?(sha) when is_binary(sha) do
    String.match?(sha, ~r/\A[0-9a-fA-F]{7,64}\z/)
  end

  defp commit_sha?(_), do: false

  defp repos_equal?(left, right) when is_binary(left) and is_binary(right) do
    canonical_repo(left) == canonical_repo(right) and canonical_repo(left) != ""
  end

  defp repos_equal?(_, _), do: false

  defp canonical_repo(repo) when is_binary(repo) do
    repo |> String.trim() |> String.replace_suffix(".git", "") |> String.downcase()
  end

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  defp blank_to_nil(_), do: nil

  defp check_webhook_filters(pipeline, classified) when is_map(pipeline) and is_map(classified) do
    cond do
      not event_allowed?(pipeline, classified) ->
        {:ignore, "BRANCH_FILTER"}

      not push_paths_allowed?(pipeline, classified) ->
        {:ignore, "PATH_FILTER"}

      true ->
        :ok
    end
  end

  defp event_allowed?(pipeline, classified) when is_map(pipeline) and is_map(classified) do
    event = Map.get(classified, :event) || "push"
    filter = Map.get(classified, :filter)
    on = Map.get(pipeline, :on)

    cond do
      is_map(on) and event == "push" and not Map.has_key?(on, "push") and
        Map.has_key?(on, "paths") and Map.keys(on) == ["paths"] ->
        branch_allowed?(Map.get(pipeline, :branches, []), filter)

      is_map(on) ->
        patterns = Map.get(on, event) || []
        is_binary(filter) and patterns != [] and glob_any?(patterns, filter)

      event != "push" ->
        false

      true ->
        branch_allowed?(Map.get(pipeline, :branches, []), filter)
    end
  end

  defp push_paths_allowed?(pipeline, classified) do
    event = Map.get(classified, :event) || "push"
    on = Map.get(pipeline, :on)
    path_globs = if is_map(on), do: Map.get(on, "paths") || Map.get(on, :paths), else: nil

    cond do
      event != "push" ->
        true

      not is_list(path_globs) or path_globs == [] ->
        true

      true ->
        case Map.get(classified, :changed_paths, :unknown) do
          {:known, files} when is_list(files) ->
            Enum.any?(files, fn file ->
              Enum.any?(path_globs, &WallyWest.Scm.path_glob_match?(&1, file))
            end)

          _ ->
            true
        end
    end
  end

  defp glob_any?(patterns, value) when is_list(patterns) and is_binary(value) do
    Enum.any?(patterns, &WallyWest.Scm.glob_match?(&1, value))
  end

  defp glob_any?(_, _), do: false

  defp branch_allowed?([], _branch), do: true
  defp branch_allowed?(_branches, nil), do: false

  defp branch_allowed?(branches, ref) do
    name =
      ref
      |> String.replace_prefix("refs/heads/", "")
      |> String.replace_prefix("refs/tags/", "")

    name in branches or ref in branches
  end

  def list_jobs, do: WallyWest.Queue.list_jobs()

  def get_job(id) do
    case WallyWest.Queue.get_job(id) do
      nil ->
        nil

      %{} = job ->
        hydrated = WallyWest.LogStore.hydrate_job(job)

        if Map.get(hydrated, :status) == "running" and Map.get(hydrated, :log) in [nil, ""] and
             Code.ensure_loaded?(WallyWest.PubSub) and
             function_exported?(WallyWest.PubSub, :get_live_log, 1) do
          case WallyWest.PubSub.get_live_log(hydrated.id) do
            live when is_binary(live) and live != "" -> %{hydrated | log: live}
            _ -> %{hydrated | log: Map.get(hydrated, :log) || ""}
          end
        else
          hydrated
        end
    end
  end

  def list_triggers, do: WallyWest.Queue.list_triggers()

  def derive_run_status(pipeline, jobs), do: WallyWest.Run.derive(pipeline, jobs)

  def list_runs, do: WallyWest.Run.list()

  def get_run(id) when is_binary(id) do
    Enum.find(list_runs(), &(&1.id == id or &1.trigger_id == id))
  end

  def get_run(_), do: nil

  def list_integrations, do: WallyWest.Integrations.list_integrations()

  def put_integration(provider, attrs, actor \\ "system") do
    before = integration_meta(provider)

    case WallyWest.Integrations.put_integration(provider, attrs) do
      {:ok, meta} = ok ->
        WallyWest.Audit.record(
          actor,
          "integration.put",
          "integration",
          provider,
          WallyWest.Audit.public_hash(before),
          WallyWest.Audit.public_hash(meta)
        )

        ok

      other ->
        other
    end
  end

  def delete_integration(provider, actor \\ "system") do
    before = integration_meta(provider)

    case WallyWest.Integrations.delete_integration(provider) do
      {:ok, meta} = ok ->
        WallyWest.Audit.record(
          actor,
          "integration.delete",
          "integration",
          provider,
          WallyWest.Audit.public_hash(before),
          WallyWest.Audit.public_hash(meta)
        )

        ok

      other ->
        other
    end
  end

  def test_integration(provider, attrs),
    do: WallyWest.Integrations.test_connection(provider, attrs)

  def list_integration_refs(provider, repo),
    do: WallyWest.Integrations.list_refs(provider, repo)

  def list_gitlab_projects(params), do: WallyWest.GitlabApi.list_projects(params)
  def read_gitlab_blob(params), do: WallyWest.GitlabApi.read_blob(params)
  def list_github_repos(params), do: WallyWest.GithubApi.list_repos(params)
  def read_github_file(params), do: WallyWest.GithubApi.read_file(params)

  def create_system_backup(dest_path \\ nil, actor \\ "system") do
    case WallyWest.Backup.bundle(dest_path) do
      {:ok, meta} = ok ->
        WallyWest.Audit.record(
          actor,
          "system.backup",
          "system_backup",
          meta["filename"],
          nil,
          meta["sha256"]
        )

        ok

      other ->
        other
    end
  end

  def rekey_vault(actor \\ "system") do
    case WallyWest.Integrations.rekey() do
      {:ok, report} ->
        {:ok, plugin_secrets_count} = WallyWest.PluginHost.rekey_secrets()
        full_report = Map.put(report, "plugin_secrets_reencrypted", plugin_secrets_count)

        WallyWest.Audit.record(
          actor,
          "vault.rekey",
          "vault",
          "primary",
          nil,
          WallyWest.Audit.public_hash(full_report)
        )

        {:ok, full_report}

      other ->
        other
    end
  end

  def list_secrets, do: WallyWest.Integrations.list_secrets()

  def put_secret(name, value, scope \\ %{}, actor \\ "system") do
    before = secret_meta(name)

    case WallyWest.Integrations.put_secret(name, value, scope) do
      {:ok, meta} = ok ->
        WallyWest.Audit.record(
          actor,
          "secret.put",
          "secret",
          meta["name"] || name,
          WallyWest.Audit.secret_hash(before),
          WallyWest.Audit.secret_hash(meta)
        )

        ok

      other ->
        other
    end
  end

  def secret_records_for(context, env \\ System.get_env()),
    do: WallyWest.Integrations.secret_records_for(context, env)

  def delete_secret(name, actor \\ "system") do
    before = secret_meta(name)

    case WallyWest.Integrations.delete_secret(name) do
      {:ok, payload} ->
        WallyWest.Audit.record(
          actor,
          "secret.delete",
          "secret",
          name,
          WallyWest.Audit.secret_hash(before),
          nil
        )

        {:ok, payload}

      other ->
        other
    end
  end

  def get_notifications, do: WallyWest.Notifications.get_config()

  def put_notifications(attrs, actor \\ "system") do
    before = WallyWest.Notifications.get_config()

    case WallyWest.Notifications.put_config(attrs) do
      {:ok, meta} = ok ->
        WallyWest.Audit.record(
          actor,
          "notification.put",
          "notification",
          "default",
          WallyWest.Audit.public_hash(before),
          WallyWest.Audit.public_hash(meta)
        )

        ok

      other ->
        other
    end
  end

  def delete_notifications(actor \\ "system") do
    before = WallyWest.Notifications.get_config()

    case WallyWest.Notifications.delete_config() do
      {:ok, meta} = ok ->
        WallyWest.Audit.record(
          actor,
          "notification.delete",
          "notification",
          "default",
          WallyWest.Audit.public_hash(before),
          WallyWest.Audit.public_hash(meta)
        )

        ok

      other ->
        other
    end
  end

  def test_notifications, do: WallyWest.Notifications.test_delivery()

  def get_iam_integration, do: WallyWest.Integrations.get_iam_meta()

  def put_iam_integration(attrs, actor \\ "system") do
    before = WallyWest.Integrations.get_iam_meta()

    case WallyWest.Integrations.put_iam(attrs) do
      {:ok, meta} = ok ->
        WallyWest.Audit.record(
          actor,
          "iam.put",
          "iam",
          "primary",
          WallyWest.Audit.public_hash(before),
          WallyWest.Audit.public_hash(meta)
        )

        ok

      other ->
        other
    end
  end

  def delete_iam_integration(actor \\ "system") do
    before = WallyWest.Integrations.get_iam_meta()

    case WallyWest.Integrations.delete_iam() do
      {:ok, meta} = ok ->
        WallyWest.Audit.record(
          actor,
          "iam.delete",
          "iam",
          "primary",
          WallyWest.Audit.public_hash(before),
          WallyWest.Audit.public_hash(meta)
        )

        ok

      other ->
        other
    end
  end

  def test_iam_integration(attrs \\ %{}), do: WallyWest.Integrations.test_iam(attrs)

  def get_system_ui(opts \\ []), do: WallyWest.SystemUi.status_payload(opts)

  def put_system_ui(attrs, opts \\ [], actor \\ "system")

  def put_system_ui(attrs, opts, actor) when is_map(attrs) and not is_struct(attrs) do
    env = Keyword.get(opts, :env, System.get_env())
    ctx = Keyword.get(opts, :ctx)
    base_url = Keyword.get(opts, :base_url, "http://127.0.0.1:8390")
    st = WallyWest.SystemUi.resolve_state(env)

    if st.locked do
      {:error, :frontend_mode_locked_by_env}
    else
      raw_fe =
        cond do
          Map.has_key?(attrs, "frontend_enabled") -> {:ok, Map.get(attrs, "frontend_enabled")}
          Map.has_key?(attrs, :frontend_enabled) -> {:ok, Map.get(attrs, :frontend_enabled)}
          true -> :error
        end

      case raw_fe do
        {:ok, frontend_enabled} when is_boolean(frontend_enabled) ->
          s2s_ok? = WallyWest.SystemUi.s2s_ready?(ctx, env)

          confirm =
            Map.get(attrs, "confirm_headless", Map.get(attrs, :confirm_headless))

          cond do
            frontend_enabled == false and not s2s_ok? ->
              {:error, :ui_disable_lockout_risk}

            frontend_enabled == false and confirm != "HEADLESS" ->
              {:error, :unprocessable}

            true ->
              before_payload =
                WallyWest.SystemUi.status_payload(env: env, ctx: ctx, base_url: base_url)

              disable_cookie =
                Map.get(attrs, "disable_cookie_auth", Map.get(attrs, :disable_cookie_auth))

              explicit_cookie =
                Map.get(attrs, "cookie_auth_enabled", Map.get(attrs, :cookie_auth_enabled))

              cookie_enabled =
                cond do
                  disable_cookie in [true, "true"] -> false
                  is_boolean(explicit_cookie) -> explicit_cookie
                  true -> true
                end

              {:ok, _} =
                WallyWest.Integrations.put_system_ui_override(frontend_enabled, cookie_enabled)

              after_payload =
                WallyWest.SystemUi.status_payload(env: env, ctx: ctx, base_url: base_url)

              WallyWest.Audit.record(
                actor,
                "system_ui.put",
                "system_ui",
                "primary",
                WallyWest.Audit.public_hash(before_payload),
                WallyWest.Audit.public_hash(after_payload)
              )

              WallyWest.Events.broadcast("system_ui_updated", after_payload)
              {:ok, after_payload}
          end

        _ ->
          {:error, :unprocessable}
      end
    end
  end

  def put_system_ui(_, _, _), do: {:error, :unprocessable}

  def get_system_storage(opts \\ []), do: WallyWest.TieredStorage.status_payload(opts)

  def put_system_storage(attrs, opts \\ [], actor \\ "system")

  def put_system_storage(attrs, opts, actor) when is_map(attrs) and not is_struct(attrs) do
    env = Keyword.get(opts, :env, System.get_env())
    st = WallyWest.TieredStorage.resolve_state(env)

    if st.locked do
      {:error, :storage_mode_locked_by_env}
    else
      with {:ok, tiered_enabled, cold_archive_enabled, default_keep_runs, compact_existing?} <-
             parse_system_storage_attrs(attrs, st) do
        before_payload = WallyWest.TieredStorage.status_payload(env: env)

        {:ok, _} =
          WallyWest.TieredStorage.sync_override(
            tiered_enabled,
            cold_archive_enabled,
            default_keep_runs
          )

        if tiered_enabled and compact_existing? and Process.whereis(WallyWest.Queue) do
          _ = WallyWest.Queue.compact_inline_logs()
        end

        after_payload = WallyWest.TieredStorage.status_payload(env: env)

        WallyWest.Audit.record(
          actor,
          "system_storage.put",
          "system_storage",
          "primary",
          WallyWest.Audit.public_hash(before_payload),
          WallyWest.Audit.public_hash(after_payload)
        )

        WallyWest.Events.broadcast("system_storage_updated", after_payload)
        {:ok, after_payload}
      end
    end
  end

  def put_system_storage(_, _, _), do: {:error, :unprocessable}

  def compact_system_storage(opts \\ [], actor \\ "system") do
    env = Keyword.get(opts, :env, System.get_env())
    before_payload = WallyWest.TieredStorage.status_payload(env: env)

    {:ok, %{compacted_jobs: compacted, freed_bytes: freed}} =
      if Process.whereis(WallyWest.Queue) do
        WallyWest.Queue.compact_inline_logs()
      else
        {:ok, %{compacted_jobs: 0, freed_bytes: 0}}
      end

    after_payload = WallyWest.TieredStorage.status_payload(env: env)

    WallyWest.Audit.record(
      actor,
      "system_storage.compact",
      "system_storage",
      "primary",
      WallyWest.Audit.public_hash(before_payload),
      WallyWest.Audit.public_hash(after_payload)
    )

    WallyWest.Events.broadcast("system_storage_updated", after_payload)

    {:ok,
     %{
       "compacted_jobs" => compacted,
       "freed_bytes" => freed,
       "storage" => after_payload
     }}
  end

  def list_archived_runs(opts \\ []), do: WallyWest.ColdArchive.list_archived_runs(opts)

  def migrate_storage(opts \\ [], actor \\ "system") when is_list(opts) do
    case WallyWest.Storage.Migrator.migrate_dets_to_postgres(opts) do
      {:ok, _report} = ok ->
        WallyWest.Audit.record(
          actor,
          "system.storage.migrate",
          "system",
          "storage",
          "dets",
          "postgres"
        )

        ok

      other ->
        other
    end
  end

  defp parse_system_storage_attrs(attrs, st) do
    has_tiered? = Map.has_key?(attrs, "tiered_enabled") or Map.has_key?(attrs, :tiered_enabled)

    has_cold? =
      Map.has_key?(attrs, "cold_archive_enabled") or Map.has_key?(attrs, :cold_archive_enabled)

    has_keep? =
      Map.has_key?(attrs, "default_pipeline_keep_runs") or
        Map.has_key?(attrs, :default_pipeline_keep_runs)

    if not (has_tiered? or has_cold? or has_keep?) do
      {:error, :unprocessable}
    else
      raw_tiered =
        if has_tiered?,
          do: Map.get(attrs, "tiered_enabled", Map.get(attrs, :tiered_enabled)),
          else: st.tiered_enabled

      raw_cold =
        if has_cold?,
          do: Map.get(attrs, "cold_archive_enabled", Map.get(attrs, :cold_archive_enabled)),
          else: st.cold_archive_enabled

      raw_keep =
        if has_keep?,
          do:
            Map.get(
              attrs,
              "default_pipeline_keep_runs",
              Map.get(attrs, :default_pipeline_keep_runs)
            ),
          else: st.default_pipeline_keep_runs

      raw_compact =
        Map.get(attrs, "compact_existing", Map.get(attrs, :compact_existing, false))

      cond do
        not is_boolean(raw_tiered) ->
          {:error, :unprocessable}

        not is_boolean(raw_cold) ->
          {:error, :unprocessable}

        not is_boolean(raw_compact) ->
          {:error, :unprocessable}

        not WallyWest.TieredStorage.valid_keep_runs?(raw_keep) ->
          {:error, :invalid_keep_runs}

        true ->
          {:ok, raw_tiered, raw_cold, raw_keep, raw_compact}
      end
    end
  end

  def list_runners, do: WallyWest.Runners.list_runners()
  def get_runner(id), do: WallyWest.Runners.get_runner(id)

  def register_runner(attrs, opts \\ [], actor \\ "system") do
    case WallyWest.Runners.register_runner(attrs, opts) do
      {:ok, %{"data" => runner_json} = payload} ->
        WallyWest.Audit.record(
          actor,
          "runner.register",
          "runner",
          runner_json["id"],
          nil,
          WallyWest.Audit.public_hash(runner_json)
        )

        {:ok, payload}

      other ->
        other
    end
  end

  def update_runner(id, attrs, actor \\ "system") do
    before = WallyWest.Runners.get_runner(id)

    case WallyWest.Runners.update_runner(id, attrs) do
      {:ok, runner_json} ->
        WallyWest.Audit.record(
          actor,
          "runner.update",
          "runner",
          id,
          WallyWest.Audit.public_hash(before),
          WallyWest.Audit.public_hash(runner_json)
        )

        {:ok, runner_json}

      other ->
        other
    end
  end

  def delete_runner(id, actor \\ "system") do
    case WallyWest.Runners.delete_runner(id) do
      {:ok, payload, before_json} ->
        WallyWest.Audit.record(
          actor,
          "runner.delete",
          "runner",
          id,
          WallyWest.Audit.public_hash(before_json),
          nil
        )

        {:ok, payload}

      other ->
        other
    end
  end

  def enroll_runner(attrs, opts \\ []) do
    case WallyWest.Runners.enroll_runner(attrs, opts) do
      {:ok, %{"data" => runner_json} = payload} ->
        WallyWest.Audit.record(
          "runner-bootstrap",
          "runner.enroll",
          "runner",
          runner_json["id"],
          nil,
          WallyWest.Audit.public_hash(runner_json)
        )

        {:ok, payload}

      other ->
        other
    end
  end

  def deregister_runner(id) when is_binary(id) do
    case WallyWest.Runners.deregister_runner(id) do
      {:ok, payload, before_json} ->
        WallyWest.Audit.record(
          "runner:" <> id,
          "runner.deregister",
          "runner",
          id,
          WallyWest.Audit.public_hash(before_json),
          nil
        )

        {:ok, payload}

      other ->
        other
    end
  end

  def list_audit(params \\ %{}, opts \\ []), do: WallyWest.Audit.list(params, opts)

  def publish_template(attrs, actor \\ "system"), do: WallyWest.Templates.publish(attrs, actor)
  def list_templates, do: WallyWest.Templates.list()
  def get_template(name, version), do: WallyWest.Templates.get(name, version)

  def publish_plugin(attrs, actor \\ "system"), do: WallyWest.Plugins.publish(attrs, actor)
  def list_plugins(opts \\ []), do: WallyWest.Plugins.list(opts)
  def get_plugin(name, version), do: WallyWest.Plugins.get(name, version)

  def list_marketplace(opts \\ []), do: WallyWest.Marketplace.list(opts)

  def get_marketplace_blueprint(slug, lang \\ "pt-BR"),
    do: WallyWest.Marketplace.get(slug, lang)

  def instantiate_marketplace_blueprint(slug, attrs \\ %{}, actor \\ "system"),
    do: WallyWest.Marketplace.instantiate(slug, attrs, actor)

  def handle_mcp(payload, ctx), do: WallyWest.Mcp.handle(payload, ctx)
  def get_mcp_config(opts \\ []), do: WallyWest.Mcp.config_payload(opts)

  def put_mcp_config(attrs, opts \\ [], actor \\ "system"),
    do: WallyWest.Mcp.put_config(attrs, opts, actor)

  def openapi_spec, do: WallyWest.OpenApi.spec()

  def list_job_artifacts(job_id), do: WallyWest.Artifacts.list_for_job(job_id)

  def open_job_artifact(job_id, filename),
    do: WallyWest.Artifacts.open_stream_for_job(job_id, filename)

  def docs_dir, do: WallyWest.Docs.docs_dir()
  def list_docs(lang \\ "pt-BR"), do: WallyWest.Docs.list_docs(lang)
  def get_doc(slug, lang \\ "pt-BR"), do: WallyWest.Docs.get_doc(slug, lang)
  def read_doc_image(file), do: WallyWest.Docs.read_image(file)

  defp sync_schedule(%{id: id} = pipeline) do
    spec = schedule_spec(pipeline)

    rules =
      WallyWest.Queue.list_triggers()
      |> Enum.filter(&(&1.pipeline_id == id and &1.rule))

    case {spec, rules} do
      {nil, _} ->
        WallyWest.Queue.delete_rules(id)

      {attrs, []} ->
        WallyWest.Queue.insert_trigger(id, attrs)

      {attrs, [rule | extra]} ->
        WallyWest.Queue.reschedule_rule(rule.id, attrs)
        Enum.each(extra, &WallyWest.Queue.delete_trigger(&1.id))
    end

    :ok
  end

  defp secret_meta(name) when is_binary(name) do
    Enum.find(WallyWest.Integrations.list_secrets(), fn item ->
      item["name"] == name
    end)
  end

  defp secret_meta(_), do: nil

  defp integration_meta(provider) do
    case WallyWest.Integrations.get_integration(provider) do
      {:ok, meta} -> meta
      _ -> nil
    end
  end

  defp schedule_spec(%{schedule: schedule}) when is_map(schedule) do
    %{
      kind: "schedule",
      provider: nil,
      every_seconds: nil,
      schedule: schedule,
      repo: nil,
      revision: nil
    }
  end

  defp schedule_spec(%{every_seconds: seconds})
       when is_integer(seconds) and seconds >= 1 do
    %{
      kind: "schedule",
      provider: nil,
      every_seconds: seconds,
      schedule: nil,
      repo: nil,
      revision: nil
    }
  end

  defp schedule_spec(_), do: nil

  defp run_graph(trigger_id, pipeline) do
    case WallyWest.Queue.get_trigger(trigger_id) do
      %{steps: steps} when is_list(steps) and steps != [] -> steps
      _ -> pipeline.steps
    end
  end
end
