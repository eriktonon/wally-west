defmodule WallyWest.Sandbox do
  @moduledoc """
  Roda os comandos do step fora do nó. O ambiente do filho não leva banco
  de outro produto, chave-mestra do cofre nem o token dos conectores de código.
  Segredos `env` entram via `env`. Segredos `file` e `ssh_key` viram arquivo 0600 no diretório efêmero do job; o step recebe só o caminho em `WALLY_SECRET_FILE_<NOME>`. O conteúdo nunca entra no argv de `sh -c`, `podman` ou `docker`.
  Step com `image` e `network: "egress"` fala com a internet só pelo proxy CONNECT do BEAM.
  Step com `services` sobe sidecars numa rede interna `wally-svc-*`; o alias resolve para o service.
  """

  @image_regex ~r/\A[A-Za-z0-9][A-Za-z0-9._\/:@-]{0,255}\z/

  @host_env_allowlist ~w(
    PATH
    LANG
    LC_ALL
    LC_CTYPE
    TERM
    TZ
    HOME
    TMPDIR
    TMP
    TEMP
  )

  def run(job, opts \\ []) do
    case Application.get_env(:wally_west, :sandbox_fun) do
      fun when is_function(fun, 1) ->
        case fun.(job) do
          {code, log, outputs} when is_map(outputs) ->
            outcome(code, log) |> Map.put(:outputs, outputs)

          {code, log} ->
            outcome(code, log)
        end

      _ ->
        step = step_of(job)
        effective_id = Keyword.get(opts, :job_id) || job_id(job)
        run_step(step, opts, effective_id)
    end
  end

  def child_env(env) do
    Enum.filter(env, fn {key, _value} -> key in @host_env_allowlist end)
  end

  @oci_pinned_daemon_env_keys ~w(
    DOCKER_HOST
    DOCKER_TLS_VERIFY
    DOCKER_CERT_PATH
    DOCKER_CONFIG
    CONTAINER_HOST
    CONTAINERS_CONF
  )

  defp oci_client_env_key?(key) when is_binary(key) do
    String.starts_with?(String.upcase(key), [
      "DOCKER_",
      "CONTAINER_",
      "CONTAINERS_",
      "PODMAN_"
    ])
  end

  defp oci_client_env_key?(_), do: false

  defp oci_stripped_key?(key) when is_binary(key) do
    key == "PGPASSWORD" or
      oci_client_env_key?(key) or
      String.starts_with?(key, "WALLY_") or
      String.starts_with?(key, "AEGIS_") or
      String.starts_with?(key, "SALUS_") or
      String.starts_with?(key, "OIDC_") or
      String.starts_with?(key, "IAM_") or
      String.starts_with?(key, "AWS_") or
      String.starts_with?(key, "MINIO_") or
      String.starts_with?(key, "DATABASE_URL") or
      String.starts_with?(key, "GIT_CONFIG_")
  end

  defp unset_oci_stripped(sys_env, allowed_names) do
    for {k, _} <- sys_env,
        oci_stripped_key?(k) and not MapSet.member?(allowed_names, k),
        do: {k, nil}
  end

  defp run_step(step, opts, job_id) do
    started_ms = System.monotonic_time(:millisecond)
    commands = Map.get(step, :commands, [])
    timeout = Map.get(step, :timeout_seconds, 60)
    source = Map.get(step, :source)

    scm_opts =
      [
        commands: commands,
        timeout_seconds: timeout,
        runner: Keyword.get(opts, :runner, &WallyWest.Scm.run_git/1)
      ]
      |> maybe_forward_opt(opts, :env)
      |> maybe_forward_opt(opts, :use_store)
      |> maybe_put_run_id(opts, job_id)

    scm_started_ms = System.monotonic_time(:millisecond)

    case WallyWest.Scm.materialize(source, scm_opts) do
      {:ok, %{source_status: nil}} ->
        run_backend(step, nil, job_id, [], started_ms, opts) |> Map.put(:source_status, nil)

      {:ok, %{source_status: "cloned", workdir: dir}} ->
        scm_ms = elapsed_ms(scm_started_ms)

        scm_line =
          "[scm] checkout #{source.provider} #{source.repo}@#{source.revision} -> cloned (#{scm_ms}ms)"

        try do
          run_backend(step, dir, job_id, [scm_line], started_ms, opts)
          |> Map.put(:source_status, "cloned")
        after
          File.rm_rf(dir)
        end

      {:error, {:clone_failed, log}} ->
        blocked("CLONE_FAILED", "failed", log)

      {:error, reason} ->
        code = WallyWest.Contract.error_code(reason)
        blocked(code, source_state(reason), code)
    end
  end

  defp maybe_forward_opt(acc, opts, key) do
    if Keyword.has_key?(opts, key) do
      Keyword.put(acc, key, Keyword.fetch!(opts, key))
    else
      acc
    end
  end

  defp maybe_put_run_id(acc, opts, job_id) do
    if Keyword.get(opts, :share_checkout, true) == false do
      acc
    else
      run_id =
        case Keyword.get(opts, :run_id) do
          id when is_binary(id) and id != "" -> id
          _ -> trigger_id_of(job_id)
        end

      if is_binary(run_id) and WallyWest.Artifacts.safe_segment?(run_id) do
        Keyword.put(acc, :run_id, run_id)
      else
        acc
      end
    end
  end

  defp trigger_id_of(job_id) when is_binary(job_id) do
    if Process.whereis(WallyWest.Queue) do
      case WallyWest.Queue.get_job(job_id) do
        %{trigger_id: tid} when is_binary(tid) and tid != "" -> tid
        _ -> nil
      end
    else
      nil
    end
  end

  defp trigger_id_of(_), do: nil

  defp blocked(error, source_status, log) do
    %{
      status: "failed",
      exit_code: nil,
      log: log,
      source_status: source_status,
      error: error,
      outputs: %{}
    }
  end

  defp source_state(:connector_not_configured), do: "open"
  defp source_state(_), do: "failed"

  defp run_backend(step, workdir, job_id, pre_lines, started_ms, opts) do
    image = Map.get(step, :image)
    has_image = is_binary(image) and image != ""

    cond do
      Map.get(step, :network) not in [nil, "none", "egress"] ->
        fail_step("INVALID_NETWORK")

      Map.get(step, :network) == "egress" and not has_image ->
        fail_step("NETWORK_REQUIRES_IMAGE")

      WallyWest.StepServices.present?(step) and not has_image ->
        fail_step("SERVICES_REQUIRE_IMAGE")

      has_image ->
        oci(step, workdir, image, job_id, pre_lines, started_ms, opts)

      true ->
        exec(step, workdir, job_id, pre_lines, started_ms, opts)
    end
  end

  defp fail_step(code) do
    %{
      status: "failed",
      exit_code: nil,
      log: code,
      error: code,
      source_status: nil,
      outputs: %{}
    }
  end

  @doc """
  Diretório base para workspaces efêmeros, staging de artefatos e segredos de step.
  Usa `WALLY_WORK_DIR` (ou `:work_dir`) quando configurado; caso contrário `System.tmp_dir!()`.
  """
  def work_dir do
    raw =
      case Application.get_env(:wally_west, :work_dir) do
        val when is_binary(val) and val != "" -> val
        _ -> System.get_env("WALLY_WORK_DIR")
      end

    case is_binary(raw) && String.trim(raw) do
      dir when is_binary(dir) and dir != "" ->
        expanded = Path.expand(dir)

        if not File.dir?(expanded) do
          _ = File.mkdir_p(expanded)
          _ = File.chmod(expanded, 0o755)
        end

        expanded

      _ ->
        System.tmp_dir!()
    end
  end

  def host_work_dir do
    raw =
      case Application.get_env(:wally_west, :host_work_dir) do
        val when is_binary(val) and val != "" -> val
        _ -> System.get_env("WALLY_HOST_WORK_DIR")
      end

    case is_binary(raw) && String.trim(raw) do
      dir when is_binary(dir) and dir != "" -> String.trim_trailing(dir, "/")
      _ -> nil
    end
  end

  def host_bind_path(local_path) when is_binary(local_path) do
    case host_work_dir() do
      nil ->
        local_path

      host_root ->
        local_root = String.trim_trailing(Path.expand(work_dir()), "/")
        expanded = Path.expand(local_path)

        cond do
          expanded == local_root ->
            host_root

          String.starts_with?(expanded, local_root <> "/") ->
            rel = String.replace_prefix(expanded, local_root <> "/", "")
            host_root <> "/" <> rel

          true ->
            local_path
        end
    end
  end

  def docker_daemon_reachable?(env \\ System.get_env()) when is_map(env) do
    case Map.get(env, "DOCKER_HOST") do
      raw when is_binary(raw) ->
        trimmed = String.trim(raw)

        cond do
          trimmed == "" ->
            File.exists?("/var/run/docker.sock")

          String.starts_with?(trimmed, "tcp://") ->
            rest = String.replace_prefix(trimmed, "tcp://", "")
            String.trim(rest) != "" and docker_tls_certs_readable?(env)

          String.starts_with?(trimmed, "unix://") ->
            sock_path = String.replace_prefix(trimmed, "unix://", "")
            sock_path != "" and File.exists?(sock_path)

          true ->
            false
        end

      _ ->
        File.exists?("/var/run/docker.sock")
    end
  end

  defp docker_tls_certs_readable?(env) when is_map(env) do
    tls_verify = env |> Map.get("DOCKER_TLS_VERIFY", "") |> to_string() |> String.trim()
    cert_path = env |> Map.get("DOCKER_CERT_PATH", "") |> to_string() |> String.trim()

    if tls_verify in ["1", "true"] and cert_path != "" do
      key_path = Path.join(cert_path, "key.pem")
      File.exists?(key_path) and file_readable?(key_path)
    else
      true
    end
  end

  defp file_readable?(path) when is_binary(path) do
    case :file.open(path, [:read, :raw, :binary]) do
      {:ok, io} ->
        _ = :file.close(io)
        true

      {:error, _} ->
        false
    end
  end

  @doc """
  Runtime OCI disponível: `podman`, depois `docker` (desde que o daemon Docker
  esteja acessível via `DOCKER_HOST` ou `/var/run/docker.sock`). `nil` se nenhum existir.
  `Application.put_env(:wally_west, :oci_runtime, :none)` força ausência (testes).
  """
  def oci_runtime do
    case Application.get_env(:wally_west, :oci_runtime, :auto) do
      :none ->
        nil

      :auto ->
        case System.find_executable("podman") do
          podman when is_binary(podman) ->
            podman

          nil ->
            case System.find_executable("docker") do
              docker when is_binary(docker) ->
                if docker_daemon_reachable?(), do: docker, else: nil

              nil ->
                nil
            end
        end

      path when is_binary(path) and path != "" ->
        if File.exists?(path), do: path, else: nil

      _ ->
        nil
    end
  end

  def oci_runtime_name do
    case oci_runtime() do
      path when is_binary(path) ->
        base = path |> Path.basename() |> String.downcase()

        if String.contains?(base, "docker") do
          "docker"
        else
          "podman"
        end

      nil ->
        nil
    end
  end

  @step_user_regex ~r/\A[a-z_][a-z0-9_-]{0,31}\z/
  @euid_key {:wally_west, :engine_euid}
  @egid_key {:wally_west, :engine_egid}

  def step_user do
    case Application.get_env(:wally_west, :step_user) || System.get_env("WALLY_STEP_USER") do
      val when is_binary(val) ->
        trimmed = String.trim(val)
        if trimmed == "", do: nil, else: trimmed

      _ ->
        nil
    end
  end

  def engine_euid do
    case Application.get_env(:wally_west, :euid_override) do
      uid when is_integer(uid) and uid >= 0 ->
        uid

      _ ->
        case :persistent_term.get(@euid_key, nil) do
          uid when is_integer(uid) ->
            uid

          nil ->
            uid = detect_euid()
            :persistent_term.put(@euid_key, uid)
            uid
        end
    end
  end

  defp detect_euid do
    case System.cmd("id", ["-u"], stderr_to_stdout: true) do
      {out, 0} ->
        case Integer.parse(String.trim(out)) do
          {uid, ""} when uid >= 0 -> uid
          _ -> -1
        end

      _ ->
        -1
    end
  rescue
    _ -> -1
  end

  def engine_egid do
    case Application.get_env(:wally_west, :egid_override) do
      gid when is_integer(gid) and gid >= 0 ->
        gid

      _ ->
        case :persistent_term.get(@egid_key, nil) do
          gid when is_integer(gid) ->
            gid

          nil ->
            gid = detect_egid()
            :persistent_term.put(@egid_key, gid)
            gid
        end
    end
  end

  defp detect_egid do
    case System.cmd("id", ["-g"], stderr_to_stdout: true) do
      {out, 0} ->
        case Integer.parse(String.trim(out)) do
          {gid, ""} when gid >= 0 -> gid
          _ -> -1
        end

      _ ->
        -1
    end
  rescue
    _ -> -1
  end

  def resolve_step_executor do
    case step_user() do
      nil ->
        {:ok, :direct, nil}

      user when is_binary(user) ->
        if Regex.match?(@step_user_regex, user) do
          select_isolation_launcher(user, engine_euid())
        else
          {:error, :step_isolation_unavailable}
        end
    end
  end

  defp select_isolation_launcher(user, 0) do
    case resolve_su_exec_path() do
      su_exec when is_binary(su_exec) ->
        {:ok, {:su_exec, su_exec, user}, user}

      nil ->
        select_helper_launcher(user)
    end
  end

  defp select_isolation_launcher(user, _non_root_uid) do
    select_helper_launcher(user)
  end

  defp select_helper_launcher(user) do
    helper = WallyWest.Proc.step_helper_path()

    if WallyWest.Proc.executable_file?(helper) do
      {:ok, {:helper, helper, user}, user}
    else
      {:error, :step_isolation_unavailable}
    end
  end

  defp resolve_su_exec_path do
    case Application.fetch_env(:wally_west, :su_exec_path) do
      {:ok, override} when is_binary(override) ->
        if WallyWest.Proc.executable_file?(override), do: override, else: nil

      {:ok, nil} ->
        nil

      :error ->
        System.find_executable("su-exec")
    end
  end

  defp exec(step, workdir, job_id, pre_lines, started_ms, opts) do
    case resolve_step_executor() do
      {:error, :step_isolation_unavailable} ->
        fail_isolation_unavailable(job_id, opts)

      {:ok, executor, isolated_user} ->
        exec_with_executor(
          step,
          workdir,
          job_id,
          pre_lines,
          started_ms,
          opts,
          executor,
          isolated_user
        )
    end
  end

  defp fail_isolation_unavailable(job_id, opts) do
    log = publish(job_id, "STEP_ISOLATION_UNAVAILABLE", opts)

    %{
      status: "failed",
      exit_code: nil,
      log: log,
      error: "STEP_ISOLATION_UNAVAILABLE",
      outputs: %{}
    }
  end

  defp exec_with_executor(
         step,
         workdir,
         job_id,
         pre_lines,
         started_ms,
         opts,
         executor,
         isolated_user
       ) do
    owns_workdir? = is_nil(workdir)
    dir = workdir || fresh_dir(job_id)
    staging_artifacts = fresh_staging_dir()
    canonical_artifacts = artifact_root(job_id, opts)

    try do
      File.mkdir_p!(dir)
      File.mkdir_p!(staging_artifacts)

      if (is_binary(job_id) or Keyword.has_key?(opts, :artifact_root)) and
           File.dir?(canonical_artifacts) do
        copy_regular_tree(canonical_artifacts, staging_artifacts)
      end

      case begin_cache(step, dir, job_id, opts) do
        {:refuse, cache_lines} ->
          refuse_cache(job_id, cache_lines, opts)

        {:ok, cache_lines, cache_mode} ->
          exec_prepared(
            step,
            dir,
            job_id,
            pre_lines,
            started_ms,
            opts,
            executor,
            isolated_user,
            staging_artifacts,
            canonical_artifacts,
            cache_lines,
            cache_mode
          )
      end
    after
      _ = File.rm_rf(staging_artifacts)
      if owns_workdir?, do: _ = File.rm_rf(dir)
    end
  end

  defp exec_prepared(
         step,
         dir,
         job_id,
         pre_lines,
         started_ms,
         opts,
         executor,
         isolated_user,
         staging_artifacts,
         canonical_artifacts,
         cache_lines,
         cache_mode
       ) do
    proc_opts = Keyword.take(opts, [:grace_ms, :poll_ms, :cancel_check, :timeout_ms])

    case resolve_step_workdir(dir, step) do
      {:error, :invalid_path} ->
        err_log = publish(job_id, "INVALID_PATH", opts)
        %{status: "failed", exit_code: nil, log: err_log, error: "INVALID_PATH", outputs: %{}}

      {:ok, exec_cd_dir, _rel_workdir} ->
        case prepare_step_dirs(isolated_user, [dir, staging_artifacts]) do
          {:error, :step_isolation_unavailable} ->
            fail_isolation_unavailable(job_id, opts)

          :ok ->
            with_materialized_secrets(step, job_id, isolated_user, opts, fn records, session ->
              commands = Map.get(step, :commands, [])
              timeout = Map.get(step, :timeout_seconds, 60)
              secrets = injection_pairs(records, session, :host)
              {oidc_env_map, oidc_redact_tokens} = resolve_oidc_step_env(step, job_id, opts)
              redact_with = redact_pairs(records, session) ++ oidc_redact_tokens
              secret_names = MapSet.new(secrets, &elem(&1, 0))

              effective_env =
                resolve_effective_step_env(
                  step,
                  job_id,
                  secrets,
                  secret_names,
                  opts,
                  oidc_env_map,
                  dir
                )

              output_file_host = prepare_step_output_file(dir, isolated_user, :host)

              {result, raw_outputs} =
                try do
                  sys_env = System.get_env()

                  user_env =
                    if is_binary(isolated_user) do
                      [{"HOME", dir}, {"USER", isolated_user}, {"LOGNAME", isolated_user}]
                    else
                      []
                    end

                  explicit_pairs =
                    user_env ++
                      effective_env ++
                      secrets ++
                      [
                        {"WALLY_ARTIFACTS", staging_artifacts},
                        {"WALLY_OUTPUT", output_file_host}
                      ]

                  allowed_names = MapSet.new(explicit_pairs, &elem(&1, 0))

                  base_env =
                    sys_env
                    |> child_env()
                    |> Enum.reject(fn {k, _v} -> MapSet.member?(allowed_names, k) end)

                  unsets =
                    for {k, _} <- sys_env,
                        k not in @host_env_allowlist and not MapSet.member?(allowed_names, k),
                        do: {k, nil}

                  env = unsets ++ base_env ++ explicit_pairs

                  step_line = "[step] runtime=sh timeout=#{timeout}s cmds=#{length(commands)}"

                  initial_acc =
                    (pre_lines ++ [step_line] ++ cache_lines)
                    |> Enum.reject(&(&1 in [nil, ""]))
                    |> Enum.join("\n")
                    |> redact(redact_with)

                  initial_acc = publish(job_id, initial_acc, opts)

                  raw_result =
                    run_commands(
                      commands,
                      timeout,
                      env,
                      exec_cd_dir,
                      job_id,
                      redact_with,
                      initial_acc,
                      proc_opts,
                      executor,
                      opts
                    )

                  res =
                    if raw_result.status == "cancelled" or cancelled?(job_id, opts) do
                      %{
                        status: "cancelled",
                        exit_code: nil,
                        log: raw_result.log,
                        error: nil,
                        outputs: %{}
                      }
                    else
                      raw_result
                    end

                  parsed_outputs =
                    if res.status == "cancelled" do
                      %{}
                    else
                      read_step_output_pairs(output_file_host)
                    end

                  {res, parsed_outputs}
                after
                  _ = File.rm_rf(output_file_host)
                end

              result = Map.put(result, :outputs, raw_outputs)

              artifact_lines =
                if result.status == "cancelled" do
                  []
                else
                  copy_regular_tree(staging_artifacts, canonical_artifacts)
                  archive(step, dir, canonical_artifacts, opts, exec_cd_dir)
                end

              cache_save_lines =
                if result.status == "succeeded" do
                  finish_cache(cache_mode, step, dir, job_id, opts)
                else
                  []
                end

              result = attach_reports(result, step, dir)
              result = maybe_attach_dynamic_child(result, step, dir, canonical_artifacts)

              total_ms = elapsed_ms(started_ms)
              end_line = summary_line(result, total_ms)

              final_log =
                ([result.log] ++ artifact_lines ++ cache_save_lines ++ [end_line])
                |> Enum.reject(&(&1 in [nil, ""]))
                |> Enum.join("\n")
                |> redact(redact_with)

              publish(job_id, final_log, opts)
              redact_outcome(%{result | log: final_log}, redact_with)
            end)
        end
    end
  end

  defp oci(step, workdir, image, job_id, pre_lines, started_ms, opts) do
    case oci_runtime() do
      nil ->
        %{
          status: "failed",
          exit_code: nil,
          log: "IMAGE_RUNTIME_UNAVAILABLE",
          error: "IMAGE_RUNTIME_UNAVAILABLE",
          source_status: nil,
          outputs: %{}
        }

      runtime_path ->
        oci_run(step, workdir, image, job_id, pre_lines, started_ms, opts, runtime_path)
    end
  end

  defp oci_run(step, workdir, image, job_id, pre_lines, started_ms, opts, runtime_path) do
    if not Regex.match?(@image_regex, image) or String.contains?(image, "..") do
      fail_step("INVALID_IMAGE")
    else
      owns_workdir? = is_nil(workdir)
      dir = workdir || fresh_dir(job_id)
      staging_artifacts = fresh_staging_dir()
      canonical_artifacts = artifact_root(job_id, opts)

      try do
        File.mkdir_p!(dir)
        File.mkdir_p!(staging_artifacts)

        if (is_binary(job_id) or Keyword.has_key?(opts, :artifact_root)) and
             File.dir?(canonical_artifacts) do
          copy_regular_tree(canonical_artifacts, staging_artifacts)
        end

        case begin_cache(step, dir, job_id, opts) do
          {:refuse, cache_lines} ->
            refuse_cache(job_id, cache_lines, opts)

          {:ok, cache_lines, cache_mode} ->
            Enum.each([dir, staging_artifacts], &chmod_tree_accessible(&1, 0))

            case precheck_egress_allowlist(step, opts) do
              {:error, reason} ->
                fail_step(WallyWest.Contract.error_code(reason))

              :ok ->
                case prepare_services(step, runtime_path, job_id) do
                  {:error, reason} ->
                    fail_step(service_error_code(reason))

                  {:ok, services} ->
                    case prepare_egress(step, runtime_path, services, job_id, opts) do
                      {:error, reason} ->
                        WallyWest.StepServices.stop(runtime_path, services)
                        fail_step(WallyWest.Contract.error_code(reason))

                      {:ok, egress} ->
                        try do
                          oci_exec(
                            step,
                            dir,
                            staging_artifacts,
                            canonical_artifacts,
                            image,
                            job_id,
                            pre_lines,
                            started_ms,
                            opts,
                            runtime_path,
                            egress,
                            cache_lines,
                            cache_mode,
                            services
                          )
                        after
                          WallyWest.StepServices.stop(runtime_path, services)
                          cleanup_egress(egress)
                        end
                    end
                end
            end
        end
      after
        _ = File.rm_rf(staging_artifacts)
        if owns_workdir?, do: _ = File.rm_rf(dir)
      end
    end
  end

  defp precheck_egress_allowlist(step, opts) do
    if Map.get(step, :network) == "egress" and effective_egress_allowlist(opts) == [] do
      {:error, :egress_allowlist_empty}
    else
      :ok
    end
  end

  defp prepare_egress(step, runtime_path, services, job_id, opts) do
    case Map.get(step, :network) do
      "egress" -> start_egress(runtime_path, services, job_id, opts)
      _ -> {:ok, :none}
    end
  end

  defp prepare_services(step, runtime_path, job_id) do
    if WallyWest.StepServices.present?(step) do
      WallyWest.StepServices.start(runtime_path, job_id, WallyWest.StepServices.list(step))
    else
      {:ok, :none}
    end
  end

  defp service_error_code({reason, _detail}) when is_atom(reason),
    do: WallyWest.Contract.error_code(reason)

  defp service_error_code(reason) when is_atom(reason),
    do: WallyWest.Contract.error_code(reason)

  defp service_error_code(_), do: "SERVICE_START_FAILED"

  defp effective_egress_allowlist(opts) do
    if Keyword.has_key?(opts, :egress_allowlist) do
      WallyWest.EgressProxy.parse_allowlist(Keyword.get(opts, :egress_allowlist))
    else
      WallyWest.EgressProxy.configured_allowlist()
    end
  end

  defp start_egress(runtime_path, services, job_id, opts) do
    case effective_egress_allowlist(opts) do
      [] ->
        {:error, :egress_allowlist_empty}

      allowlist ->
        svc_network =
          case services do
            %{network: net} when is_binary(net) and net != "" -> net
            _ -> nil
          end

        egress_opts = [network: svc_network, job_id: job_id]

        with {:ok, proxy} <-
               WallyWest.EgressProxy.open_for_runtime(runtime_path, allowlist, egress_opts),
             {:ok, proxy} <- write_proxy_env_file(proxy) do
          {:ok, proxy}
        else
          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  defp write_proxy_env_file(proxy) do
    dir = Path.join(work_dir(), "wally-egress-env-" <> WallyWest.Ids.new())
    path = Path.join(dir, "proxy.env")
    url = "http://wally:#{proxy.token}@#{proxy.advertise_host}:#{proxy.port}"

    body =
      ~w(http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY)
      |> Enum.map_join("", fn key -> key <> "=" <> url <> "\n" end)

    try do
      case :file.make_dir(dir) do
        :ok ->
          File.chmod!(dir, 0o700)

          case :file.open(path, [:write, :raw, :exclusive, :binary]) do
            {:ok, io} ->
              try do
                File.chmod!(path, 0o600)
                :ok = :file.write(io, body)
                {:ok, proxy |> Map.put(:env_file, path) |> Map.put(:env_dir, dir)}
              after
                _ = :file.close(io)
              end

            {:error, _} ->
              _ = File.rm_rf(dir)
              WallyWest.EgressProxy.stop(proxy)
              {:error, :egress_bind_unavailable}
          end

        {:error, _} ->
          WallyWest.EgressProxy.stop(proxy)
          {:error, :egress_bind_unavailable}
      end
    rescue
      _ ->
        _ = File.rm_rf(dir)
        WallyWest.EgressProxy.stop(proxy)
        {:error, :egress_bind_unavailable}
    end
  end

  defp cleanup_egress(:none), do: :ok

  defp cleanup_egress(proxy) do
    WallyWest.EgressProxy.stop(proxy)
    :ok
  end

  defp oci_exec(
         step,
         dir,
         staging_artifacts,
         canonical_artifacts,
         image,
         job_id,
         pre_lines,
         started_ms,
         opts,
         runtime_path,
         egress,
         cache_lines,
         cache_mode,
         services
       ) do
    proc_opts = Keyword.take(opts, [:grace_ms, :poll_ms, :cancel_check, :timeout_ms])
    runtime_bin = Path.basename(runtime_path)
    container = oci_container_name(job_id)
    script = build_unified_posix_script(step.commands)

    case resolve_step_workdir(dir, step) do
      {:error, :invalid_path} ->
        err_log = publish(job_id, "INVALID_PATH", opts)
        %{status: "failed", exit_code: nil, log: err_log, error: "INVALID_PATH", outputs: %{}}

      {:ok, exec_cd_dir, rel_workdir} ->
        if exec_cd_dir != dir, do: chmod_tree_accessible(exec_cd_dir, 0)

        container_workdir =
          if is_binary(rel_workdir), do: "/workspace/" <> rel_workdir, else: "/workspace"

        with_materialized_secrets(step, job_id, nil, opts, fn records, session ->
          sys_env = System.get_env()
          secrets = injection_pairs(records, session, :oci)
          {oidc_env_map, oidc_redact_tokens} = resolve_oidc_step_env(step, job_id, opts)
          redact_base = redact_pairs(records, session) ++ oidc_redact_tokens
          secret_names = MapSet.new(secrets, &elem(&1, 0))

          effective_env =
            resolve_effective_step_env(
              step,
              job_id,
              secrets,
              secret_names,
              opts,
              oidc_env_map,
              dir
            )

          output_file_host = prepare_step_output_file(dir, nil, :oci)

          {result, redact_with, raw_outputs} =
            try do
              forward_vars =
                (effective_env ++ secrets)
                |> Enum.reject(fn {k, _v} -> oci_client_env_key?(k) end)

              secret_flags = Enum.flat_map(forward_vars, fn {k, _v} -> ["-e", k] end)
              {network_args, env_file_args, proxy_token} = step_network_runtime(egress, services)

              secret_mounts = WallyWest.SecretFiles.mount_args(session)

              oci_user_args =
                if secret_mounts != [] and engine_euid() > 0 and engine_egid() >= 0 do
                  ["--user", "#{engine_euid()}:#{engine_egid()}"]
                else
                  []
                end

              mount =
                [
                  "-v",
                  "#{host_bind_path(dir)}:/workspace",
                  "-v",
                  "#{host_bind_path(staging_artifacts)}:/wally-artifacts"
                ] ++
                  secret_mounts ++
                  [
                    "-w",
                    container_workdir
                  ]

              args =
                [
                  "run",
                  "--rm",
                  "--name",
                  container
                ] ++
                  network_args ++
                  oci_user_args ++
                  [
                    "--cap-drop=ALL",
                    "--security-opt=no-new-privileges",
                    "--pids-limit=128",
                    "-e",
                    "WALLY_ARTIFACTS",
                    "-e",
                    "WALLY_OUTPUT"
                  ] ++
                  env_file_args ++
                  secret_flags ++
                  mount ++
                  [image, "sh", "-c", script]

              forward_names =
                forward_vars
                |> MapSet.new(&elem(&1, 0))
                |> MapSet.put("WALLY_ARTIFACTS")
                |> MapSet.put("WALLY_OUTPUT")

              pinned_names = MapSet.new(@oci_pinned_daemon_env_keys)
              unsets = unset_oci_stripped(sys_env, MapSet.union(forward_names, pinned_names))

              pinned_daemon_env =
                Enum.map(@oci_pinned_daemon_env_keys, fn k -> {k, Map.get(sys_env, k)} end)

              oci_env =
                unsets ++
                  [{"PATH", Map.get(sys_env, "PATH", "/usr/bin")}] ++
                  forward_vars ++
                  [
                    {"WALLY_ARTIFACTS", "/wally-artifacts"},
                    {"WALLY_OUTPUT", "/workspace/.wally_step_output"}
                  ] ++
                  pinned_daemon_env

              rw = if is_binary(proxy_token), do: redact_base ++ [proxy_token], else: redact_base

              step_line =
                "[step] runtime=oci bin=#{runtime_bin} image=#{image} #{network_label(egress, services)} timeout=#{step.timeout_seconds}s cmds=#{length(step.commands)}"

              initial =
                (pre_lines ++ [step_line] ++ cache_lines)
                |> Enum.reject(&(&1 in [nil, ""]))
                |> Enum.join("\n")
                |> redact(rw)

              _ = publish(job_id, initial, opts)

              cmd_started_ms = System.monotonic_time(:millisecond)
              oci_proc_opts = stream_proc_opts(proc_opts, initial, rw, job_id, opts)

              raw =
                run_one(
                  runtime_path,
                  args,
                  oci_env,
                  step.timeout_seconds,
                  nil,
                  job_id,
                  oci_proc_opts
                )

              step_ms = elapsed_ms(cmd_started_ms)
              _ = stop_oci_container(runtime_path, container)

              res =
                finalize_unified_result(
                  raw,
                  length(step.commands),
                  step_ms,
                  initial,
                  rw,
                  job_id,
                  opts
                )

              parsed_outputs =
                if res.status == "cancelled" do
                  %{}
                else
                  read_step_output_pairs(output_file_host)
                end

              {res, rw, parsed_outputs}
            after
              _ = File.rm_rf(output_file_host)
            end

          result = Map.put(result, :outputs, raw_outputs)

          artifact_lines =
            if result.status == "cancelled" do
              []
            else
              copy_regular_tree(staging_artifacts, canonical_artifacts)
              archive(step, dir, canonical_artifacts, opts, exec_cd_dir)
            end

          cache_save_lines =
            if result.status == "succeeded" do
              finish_cache(cache_mode, step, dir, job_id, opts)
            else
              []
            end

          result = attach_reports(result, step, dir)
          result = maybe_attach_dynamic_child(result, step, dir, canonical_artifacts)

          total_ms = elapsed_ms(started_ms)
          end_line = summary_line(result, total_ms)

          final_log =
            ([result.log] ++ artifact_lines ++ cache_save_lines ++ [end_line])
            |> Enum.reject(&(&1 in [nil, ""]))
            |> Enum.join("\n")
            |> redact(redact_with)

          _ = publish(job_id, final_log, opts)
          redact_outcome(%{result | log: final_log}, redact_with)
        end)
    end
  end

  defp egress_runtime(:none), do: {["--network=none"], [], nil}

  defp egress_runtime(%{network_args: args, env_file: path, token: token}) do
    {args, ["--env-file", path], token}
  end

  defp step_network_runtime(egress, :none), do: egress_runtime(egress)
  defp step_network_runtime(egress, nil), do: egress_runtime(egress)

  defp step_network_runtime(:none, services) do
    {WallyWest.StepServices.network_args(services), [], nil}
  end

  defp step_network_runtime(%{env_file: path, token: token}, services) do
    {WallyWest.StepServices.network_args(services), ["--env-file", path], token}
  end

  defp egress_label(:none), do: "network=none"

  defp egress_label(%{advertise_host: host, port: port}) do
    "network=egress proxy=#{host}:#{port}"
  end

  defp network_label(egress, :none), do: egress_label(egress)
  defp network_label(egress, nil), do: egress_label(egress)

  defp network_label(:none, %{network: network}) do
    "network=services net=#{network}"
  end

  defp network_label(%{advertise_host: host, port: port}, %{network: network}) do
    "network=services+egress net=#{network} proxy=#{host}:#{port}"
  end

  defp oci_container_name(job_id) when is_binary(job_id) and job_id != "" do
    safe = String.replace(job_id, ~r/[^A-Za-z0-9_.-]/, "")
    "wally-oci-" <> safe
  end

  defp oci_container_name(_), do: "wally-oci-" <> WallyWest.Ids.new()

  defp stop_oci_container(runtime_path, container) do
    _ =
      System.cmd(runtime_path, ["stop", "-t", "3", container], stderr_to_stdout: true)

    _ = System.cmd(runtime_path, ["rm", container], stderr_to_stdout: true)
    :ok
  rescue
    _ -> :ok
  end

  @self_out_cmd_regex ~r/\$\{outputs\.self\.([A-Za-z_][A-Za-z0-9_-]{0,63})\}/
  @upstream_out_cmd_regex ~r/\$\{outputs\.([a-z0-9][a-z0-9_-]{0,63})\.([A-Za-z_][A-Za-z0-9_-]{0,63})\}/

  def build_unified_posix_script([]), do: ":"

  def build_unified_posix_script(commands) when is_list(commands) do
    total = length(commands)

    header = [
      "__wally_self_out() { if [ -n \"${WALLY_OUTPUT:-}\" ] && [ -f \"$WALLY_OUTPUT\" ]; then __w_k=\"$1\"; __w_val=\"\"; while IFS= read -r __w_line || [ -n \"$__w_line\" ]; do case \"$__w_line\" in \"${__w_k}=\"*) __w_val=\"${__w_line#*=}\" ;; esac; done < \"$WALLY_OUTPUT\"; printf '%s' \"$__w_val\"; fi; }",
      "__wally_total=#{total}",
      "__wally_idx=1",
      "trap '__wally_rc=$?; if [ \"$__wally_rc\" -ne 0 ]; then printf \"%s\\n\" \"[erro] comando ${__wally_idx}/${__wally_total} falhou com exit_code=${__wally_rc}\"; fi; exit \"$__wally_rc\"' EXIT",
      "set -e"
    ]

    body =
      commands
      |> Enum.with_index(1)
      |> Enum.flat_map(fn {cmd, idx} ->
        banner = "[cmd #{idx}/#{total}] $ #{cmd}"
        exec_cmd = rewrite_posix_command_outputs(cmd)

        [
          "__wally_idx=#{idx}",
          "printf '%s\\n' #{posix_single_quote(banner)}",
          exec_cmd,
          "__wally_rc=$?; if [ \"$__wally_rc\" -ne 0 ]; then exit \"$__wally_rc\"; fi"
        ]
      end)

    Enum.join(header ++ body, "\n") <> "\n"
  end

  defp rewrite_posix_command_outputs(cmd) when is_binary(cmd) do
    cmd
    |> then(fn s ->
      Regex.replace(@self_out_cmd_regex, s, fn _full, key ->
        "$(__wally_self_out #{key})"
      end)
    end)
    |> then(fn s ->
      Regex.replace(@upstream_out_cmd_regex, s, fn full, step_k, out_k ->
        if step_k == "self" do
          full
        else
          "${#{WallyWest.Contract.wally_out_env_name(step_k, out_k)}}"
        end
      end)
    end)
  end

  defp posix_single_quote(text) when is_binary(text) do
    "'" <> String.replace(text, "'", "'\\''") <> "'"
  end

  defp run_commands(
         [],
         _timeout,
         _env,
         _workdir,
         _job_id,
         _secrets,
         initial_acc,
         _proc_opts,
         _executor,
         _opts
       ) do
    outcome(0, initial_acc)
  end

  defp run_commands(
         commands,
         timeout,
         env,
         workdir,
         job_id,
         secrets,
         initial_acc,
         proc_opts,
         executor,
         opts
       ) do
    if cancelled?(job_id, opts) do
      %{status: "cancelled", exit_code: nil, log: initial_acc, error: nil}
    else
      script = build_unified_posix_script(commands)
      {bin, args} = command_invocation(executor, script)
      cmd_started_ms = System.monotonic_time(:millisecond)
      step_proc_opts = stream_proc_opts(proc_opts, initial_acc, secrets, job_id, opts)
      res = run_one(bin, args, env, timeout, workdir, job_id, step_proc_opts)
      step_ms = elapsed_ms(cmd_started_ms)

      finalize_unified_result(
        res,
        length(commands),
        step_ms,
        initial_acc,
        secrets,
        job_id,
        opts
      )
    end
  end

  defp stream_proc_opts(proc_opts, initial_acc, secrets, job_id, opts) do
    has_sink? =
      is_function(Keyword.get(opts, :log_sink), 1) or
        (is_binary(job_id) and Process.whereis(WallyWest.Queue) != nil)

    if has_sink? do
      on_output = fn complete_out ->
        partial = complete_out |> redact(secrets) |> trim_trailing_newline()

        if partial != "" do
          acc = join_log(initial_acc, partial)
          _ = publish(job_id, redact(acc, secrets), opts)
        end
      end

      Keyword.put_new(proc_opts, :on_output, on_output)
    else
      proc_opts
    end
  end

  defp finalize_unified_result(
         raw,
         total_cmds,
         step_ms,
         initial_acc,
         secrets,
         job_id,
         opts
       ) do
    raw_out = (raw.log || "") |> redact(secrets) |> trim_trailing_newline()

    if raw.status == "cancelled" or cancelled?(job_id, opts) do
      cleaned_cancel =
        Regex.replace(
          ~r/\n?\[erro\] comando \d+\/\d+ falhou com exit_code=\d+\z/,
          raw_out,
          ""
        )

      acc = if cleaned_cancel != "", do: join_log(initial_acc, cleaned_cancel), else: initial_acc
      acc = publish(job_id, redact(acc, secrets), opts)
      %{status: "cancelled", exit_code: nil, log: acc, error: nil}
    else
      case raw do
        %{status: "succeeded"} ->
          acc = if raw_out != "", do: join_log(initial_acc, raw_out), else: initial_acc
          acc = publish(job_id, redact(acc, secrets), opts)
          outcome(0, acc)

        %{exit_code: code} ->
          enriched_out = ensure_unified_error_line(raw_out, total_cmds, code, step_ms)
          acc = if enriched_out != "", do: join_log(initial_acc, enriched_out), else: initial_acc
          acc = publish(job_id, redact(acc, secrets), opts)
          outcome(code, acc)
      end
    end
  end

  defp ensure_unified_error_line(out, total_cmds, code, step_ms) do
    total = max(total_cmds, 1)
    trap_regex = ~r/\[erro\] comando (\d+)\/(\d+) falhou com exit_code=(\d+)\z/

    if Regex.match?(trap_regex, out) do
      Regex.replace(trap_regex, out, fn full, _i, _t, _rc ->
        "#{full} (#{step_ms}ms)"
      end)
    else
      last_idx =
        case Regex.scan(~r/\[cmd (\d+)\/\d+\] \$/, out) do
          [] ->
            1

          matches ->
            [_, raw_idx] = List.last(matches)

            case Integer.parse(raw_idx) do
              {n, ""} when n >= 1 -> min(n, total)
              _ -> 1
            end
        end

      err_line = "[erro] comando #{last_idx}/#{total} falhou com exit_code=#{code} (#{step_ms}ms)"
      join_log(out, err_line)
    end
  end

  defp cancelled?(job_id, opts) do
    case Keyword.get(opts, :cancel_check) do
      fun when is_function(fun, 0) ->
        fun.() == true

      _ ->
        if is_binary(job_id) and Process.whereis(WallyWest.Queue) != nil do
          match?(%{status: "cancelled"}, WallyWest.Queue.get_job(job_id))
        else
          false
        end
    end
  end

  defp resolve_secret_records(step, job_id, opts) do
    raw_records =
      cond do
        Keyword.has_key?(opts, :secret_records) ->
          case Keyword.get(opts, :secret_records) do
            list when is_list(list) -> list
            _ -> []
          end

        Process.whereis(WallyWest.Integrations) != nil ->
          context = secret_context(step, job_id)
          WallyWest.Integrations.secret_records_for(context, System.get_env())

        true ->
          []
      end

    filter_allowed_secret_records(raw_records, Map.get(step, :allowed_secrets))
  end

  defp filter_allowed_secret_records(_records, :none), do: []
  defp filter_allowed_secret_records(_records, "none"), do: []
  defp filter_allowed_secret_records(records, nil), do: records
  defp filter_allowed_secret_records(records, :inherit), do: records
  defp filter_allowed_secret_records(records, "inherit"), do: records

  defp filter_allowed_secret_records(records, allowlist) when is_list(allowlist) do
    allowed_set = MapSet.new(allowlist, &to_string/1)
    Enum.filter(records, fn rec -> MapSet.member?(allowed_set, record_name(rec)) end)
  end

  defp filter_allowed_secret_records(records, _), do: records

  defp with_materialized_secrets(step, job_id, owner, opts, fun) when is_function(fun, 2) do
    records = resolve_secret_records(step, job_id, opts)

    case WallyWest.SecretFiles.materialize(records, job_id: job_id, owner: owner) do
      {:ok, session} ->
        try do
          fun.(records, session)
        after
          WallyWest.SecretFiles.cleanup(session)
        end

      {:error, reason} ->
        fail_step(WallyWest.Contract.error_code(reason))
    end
  end

  defp injection_pairs(records, session, view) do
    env_pairs =
      records
      |> Enum.filter(&(record_type(&1) == "env"))
      |> Enum.map(fn rec -> {record_name(rec), record_value(rec)} end)

    env_pairs ++ WallyWest.SecretFiles.env_vars(session, view)
  end

  defp redact_pairs(records, session) do
    env_pairs =
      records
      |> Enum.map(fn rec -> {record_name(rec), record_value(rec)} end)

    env_pairs ++ WallyWest.SecretFiles.redact_values(session)
  end

  defp record_name(%{name: name}) when is_binary(name), do: name
  defp record_name(%{"name" => name}) when is_binary(name), do: name
  defp record_name(_), do: ""

  defp record_type(%{type: type}) when is_binary(type), do: type
  defp record_type(%{"type" => type}) when is_binary(type), do: type
  defp record_type(_), do: "env"

  defp record_value(%{value: value}) when is_binary(value), do: value
  defp record_value(%{"value" => value}) when is_binary(value), do: value
  defp record_value(_), do: ""

  defp secret_context(step, nil) do
    raw_branch =
      case Map.get(step, :source) do
        %{revision: rev} when is_binary(rev) -> rev
        _ -> nil
      end

    %{
      pipeline_id: nil,
      pipeline_name: nil,
      branch: normalize_branch_ref(raw_branch),
      event: Map.get(step, :event)
    }
  end

  defp secret_context(step, job_id) when is_binary(job_id) do
    job = if Process.whereis(WallyWest.Queue), do: WallyWest.Queue.get_job(job_id), else: nil

    pipeline =
      if is_map(job) and is_binary(job.pipeline_id) do
        WallyWest.Queue.get_pipeline(job.pipeline_id)
      else
        nil
      end

    trigger =
      if is_map(job) and is_binary(job.trigger_id) do
        WallyWest.Queue.get_trigger(job.trigger_id)
      else
        nil
      end

    step_rev =
      case Map.get(step, :source) do
        %{revision: rev} when is_binary(rev) -> rev
        _ -> nil
      end

    raw_branch =
      (trigger && Map.get(trigger, :branch)) ||
        (trigger && Map.get(trigger, :revision)) ||
        step_rev

    event =
      (trigger && Map.get(trigger, :event)) ||
        (trigger && is_map(Map.get(trigger, :env)) && Map.get(trigger.env, "WALLY_EVENT"))

    %{
      workspace_id:
        WallyWest.Workspaces.normalize_workspace_id(pipeline && Map.get(pipeline, :workspace_id)),
      pipeline_id: job && job.pipeline_id,
      pipeline_name: pipeline && pipeline.name,
      branch: normalize_branch_ref(raw_branch),
      event: event
    }
  end

  defp normalize_branch_ref(val) when is_binary(val) do
    trimmed = val |> String.trim() |> String.replace_prefix("refs/heads/", "")
    if trimmed == "", do: nil, else: trimmed
  end

  defp normalize_branch_ref(_), do: nil

  defp resolve_effective_step_env(
         step,
         job_id,
         secret_pairs,
         secret_names,
         opts,
         oidc_env_map,
         workdir
       ) do
    {job, pipeline, trigger} = lookup_step_runtime_records(step, job_id, opts)
    git_head_sha = read_git_head_sha(workdir)

    builtin_opts =
      opts
      |> Keyword.put_new(:pipeline_id, pipeline_id_of(step, job_id, opts))
      |> Keyword.put_new(:run_id, (job && job.trigger_id) || Keyword.get(opts, :run_id))
      |> then(fn o ->
        if is_binary(git_head_sha) and is_nil(trigger && Map.get(trigger, :revision)) do
          Keyword.put(o, :git_head_sha, git_head_sha)
        else
          o
        end
      end)

    builtin_env =
      WallyWest.Contract.build_builtin_wally_env(pipeline, trigger, step, builtin_opts)

    builtin_env =
      if is_binary(git_head_sha) and
           not Regex.match?(~r/\A[0-9a-fA-F]{7,64}\z/, Map.get(builtin_env, "WALLY_SHA", "")) do
        builtin_env
        |> Map.put("WALLY_SHA", git_head_sha)
        |> Map.put("WALLY_SHORT_SHA", String.slice(git_head_sha, 0, 7))
      else
        builtin_env
      end

    outputs_by_step = resolve_upstream_outputs_map(job, trigger, opts)
    outputs_env = build_outputs_env_map(outputs_by_step)
    pipeline_env = resolve_pipeline_env_map(step, job_id, opts)
    raw_step_env = normalize_string_env_map(Map.get(step, :env) || Map.get(step, "env"))
    trigger_env = resolve_trigger_env_map(job_id, opts)
    secret_env_map = Map.new(secret_pairs, fn {k, v} -> {to_string(k), to_string(v)} end)

    base_lookup =
      builtin_env
      |> Map.merge(outputs_env)
      |> Map.merge(pipeline_env)
      |> Map.merge(trigger_env)
      |> Map.merge(secret_env_map)

    expanded_step_env =
      WallyWest.Contract.expand_runtime_env_map(raw_step_env, base_lookup, outputs_by_step)

    builtin_env
    |> Map.merge(outputs_env)
    |> Map.merge(pipeline_env)
    |> Map.merge(expanded_step_env)
    |> Map.merge(trigger_env)
    |> Map.merge(oidc_env_map)
    |> filter_effective_env_map(secret_names)
  end

  defp lookup_step_runtime_records(step, job_id, opts) do
    job =
      if is_binary(job_id) and Process.whereis(WallyWest.Queue) != nil do
        WallyWest.Queue.get_job(job_id)
      else
        nil
      end

    pid = (job && job.pipeline_id) || pipeline_id_of(step, job_id, opts)

    pipeline =
      if is_binary(pid) and Process.whereis(WallyWest.Queue) != nil do
        WallyWest.Queue.get_pipeline(pid)
      else
        nil
      end

    tid = (job && job.trigger_id) || Keyword.get(opts, :run_id)

    trigger =
      if is_binary(tid) and tid != "" and Process.whereis(WallyWest.Queue) != nil do
        WallyWest.Queue.get_trigger(tid)
      else
        nil
      end

    {job, pipeline, trigger}
  end

  defp resolve_upstream_outputs_map(job, trigger, opts) do
    case Keyword.get(opts, :upstream_outputs) do
      map when is_map(map) and not is_struct(map) ->
        normalize_outputs_by_step(map)

      _ ->
        tid = (job && job.trigger_id) || (trigger && trigger.id) || Keyword.get(opts, :run_id)

        if is_binary(tid) and tid != "" and Process.whereis(WallyWest.Queue) != nil do
          tid
          |> WallyWest.Queue.list_jobs_for_trigger()
          |> Enum.reject(&Map.get(&1, :superseded, false))
          |> Enum.filter(&(&1.status in ["succeeded", "failed"]))
          |> Enum.reduce(%{}, fn j, acc ->
            case Map.get(j, :outputs) do
              outs when is_map(outs) and map_size(outs) > 0 ->
                clean_outs = normalize_string_env_map(outs)
                Map.put(acc, j.step_key, clean_outs)

              _ ->
                acc
            end
          end)
        else
          %{}
        end
    end
  end

  defp normalize_outputs_by_step(raw) when is_map(raw) do
    Enum.reduce(raw, %{}, fn {sk, kv}, acc ->
      if is_map(kv) and not is_struct(kv) do
        Map.put(acc, to_string(sk), normalize_string_env_map(kv))
      else
        acc
      end
    end)
  end

  defp build_outputs_env_map(outputs_by_step) when is_map(outputs_by_step) do
    Enum.reduce(outputs_by_step, %{}, fn {step_k, kv_map}, acc ->
      Enum.reduce(kv_map, acc, fn {out_k, out_v}, inner_acc ->
        Map.put(inner_acc, WallyWest.Contract.wally_out_env_name(step_k, out_k), out_v)
      end)
    end)
  end

  defp read_git_head_sha(dir) when is_binary(dir) do
    head_path = Path.join([dir, ".git", "HEAD"])

    with {:ok, %File.Stat{type: :regular, size: sz}} when sz > 0 and sz <= 512 <-
           File.lstat(head_path),
         {:ok, raw} <- File.read(head_path) do
      trimmed = String.trim(raw)

      cond do
        Regex.match?(~r/\A[0-9a-fA-F]{40}\z/, trimmed) ->
          String.downcase(trimmed)

        String.starts_with?(trimmed, "ref: ") ->
          rel_ref = String.trim_leading(trimmed, "ref: ") |> String.trim()

          if WallyWest.Artifacts.relative_path?(rel_ref) do
            ref_path = Path.join([dir, ".git", rel_ref])

            with {:ok, %File.Stat{type: :regular, size: rsz}} when rsz > 0 and rsz <= 256 <-
                   File.lstat(ref_path),
                 {:ok, ref_sha} <- File.read(ref_path),
                 clean_sha = String.trim(ref_sha),
                 true <- Regex.match?(~r/\A[0-9a-fA-F]{40}\z/, clean_sha) do
              String.downcase(clean_sha)
            else
              _ -> nil
            end
          else
            nil
          end

        true ->
          nil
      end
    else
      _ -> nil
    end
  end

  defp read_git_head_sha(_), do: nil

  defp resolve_step_workdir(dir, step) when is_binary(dir) and is_map(step) do
    case Map.get(step, :workdir) || Map.get(step, "workdir") do
      nil ->
        {:ok, dir, nil}

      "" ->
        {:ok, dir, nil}

      "." ->
        {:ok, dir, nil}

      rel when is_binary(rel) ->
        trimmed = String.trim(rel)

        if WallyWest.Contract.valid_workdir?(trimmed) do
          root = Path.expand(dir)
          segments = trimmed |> String.split("/") |> Enum.reject(&(&1 in ["", "."]))

          case ensure_safe_workdir_segments(root, root, segments) do
            {:ok, target} -> {:ok, target, Enum.join(segments, "/")}
            :error -> {:error, :invalid_path}
          end
        else
          {:error, :invalid_path}
        end

      _ ->
        {:error, :invalid_path}
    end
  end

  defp ensure_safe_workdir_segments(_root, curr, []), do: {:ok, curr}

  defp ensure_safe_workdir_segments(root, curr, [seg | rest]) do
    next = Path.join(curr, seg)

    if not WallyWest.Artifacts.inside_root?(next, root) do
      :error
    else
      case File.lstat(next) do
        {:ok, %File.Stat{type: :directory}} ->
          ensure_safe_workdir_segments(root, next, rest)

        {:error, :enoent} ->
          case File.mkdir(next) do
            :ok -> ensure_safe_workdir_segments(root, next, rest)
            {:error, _} -> :error
          end

        _ ->
          :error
      end
    end
  end

  @max_step_output_keys 64
  @max_step_output_val_bytes 4096
  @max_step_output_file_bytes 524_288

  defp prepare_step_output_file(dir, isolated_user, mode) when is_binary(dir) do
    out_path = Path.join(dir, ".wally_step_output")
    _ = File.rm_rf(out_path)

    case :file.open(out_path, [:write, :raw, :exclusive, :binary]) do
      {:ok, io} ->
        _ = :file.close(io)
        _ = File.chmod(out_path, 0o600)

        if mode == :host and is_binary(isolated_user) do
          if engine_euid() == 0 do
            _ = System.cmd("chown", [isolated_user, out_path], stderr_to_stdout: true)
            _ = File.chmod(out_path, 0o600)
          else
            _ = File.chmod(out_path, 0o666)
          end
        end

        out_path

      {:error, _} ->
        out_path
    end
  end

  defp read_step_output_pairs(out_path) when is_binary(out_path) do
    case File.lstat(out_path) do
      {:ok, %File.Stat{type: :regular, size: size}} when size > 0 ->
        read_len = min(size, @max_step_output_file_bytes)

        case :file.open(out_path, [:read, :raw, :binary]) do
          {:ok, io} ->
            raw_bytes =
              try do
                case :file.read(io, read_len) do
                  {:ok, bin} -> bin
                  _ -> ""
                end
              after
                _ = :file.close(io)
              end

            parse_step_output_text(raw_bytes)

          {:error, _} ->
            %{}
        end

      _ ->
        %{}
    end
  end

  defp parse_step_output_text(raw_bytes) when is_binary(raw_bytes) do
    raw_bytes
    |> WallyWest.Queue.sanitize_utf8()
    |> String.replace(<<0>>, "")
    |> String.split(~r/\r?\n/)
    |> Enum.reduce(%{}, fn line, acc ->
      case String.split(line, "=", parts: 2) do
        [raw_k, raw_v] ->
          key = String.trim(raw_k)

          if WallyWest.Contract.valid_output_key?(key) and
               (Map.has_key?(acc, key) or map_size(acc) < @max_step_output_keys) do
            clean_v =
              truncate_utf8_bytes(String.trim_trailing(raw_v, "\r"), @max_step_output_val_bytes)

            Map.put(acc, key, clean_v)
          else
            acc
          end

        _ ->
          acc
      end
    end)
  end

  defp truncate_utf8_bytes(bin, max_bytes) when byte_size(bin) <= max_bytes, do: bin

  defp truncate_utf8_bytes(bin, max_bytes) do
    cut = rewind_utf8_cut(bin, max_bytes)
    binary_part(bin, 0, cut)
  end

  defp rewind_utf8_cut(_bin, 0), do: 0

  defp rewind_utf8_cut(bin, pos) do
    byte = :binary.at(bin, pos)

    if Bitwise.band(byte, 0b1100_0000) == 0b1000_0000 do
      rewind_utf8_cut(bin, pos - 1)
    else
      pos
    end
  end

  defp resolve_oidc_step_env(_step, job_id, opts) do
    cond do
      is_map(Keyword.get(opts, :oidc_env)) ->
        clean = normalize_string_env_map(Keyword.get(opts, :oidc_env))

        tokens =
          case Map.get(clean, "WALLY_ID_TOKEN_REQUEST_TOKEN") do
            t when is_binary(t) and t != "" -> [t]
            _ -> []
          end

        {clean, tokens}

      is_binary(job_id) and Process.whereis(WallyWest.Queue) != nil and
          Code.ensure_loaded?(WallyWest.WorkloadOidc) ->
        with job when is_map(job) <- WallyWest.Queue.get_job(job_id),
             trigger <- job.trigger_id && WallyWest.Queue.get_trigger(job.trigger_id),
             pipeline <- job.pipeline_id && WallyWest.Queue.get_pipeline(job.pipeline_id),
             {:ok, oidc_map} <- WallyWest.WorkloadOidc.mint_request_ticket(job, trigger, pipeline) do
          tokens =
            case Map.get(oidc_map, "WALLY_ID_TOKEN_REQUEST_TOKEN") do
              t when is_binary(t) and t != "" -> [t]
              _ -> []
            end

          {oidc_map, tokens}
        else
          _ -> {%{}, []}
        end

      true ->
        {%{}, []}
    end
  end

  defp resolve_pipeline_env_map(step, job_id, opts) do
    cond do
      Keyword.has_key?(opts, :pipeline_env) ->
        normalize_string_env_map(Keyword.get(opts, :pipeline_env))

      true ->
        pid = pipeline_id_of(step, job_id, opts)

        if is_binary(pid) and Process.whereis(WallyWest.Queue) != nil do
          case WallyWest.Queue.get_pipeline(pid) do
            %{env: env_map} when is_map(env_map) -> normalize_string_env_map(env_map)
            _ -> %{}
          end
        else
          %{}
        end
    end
  end

  defp resolve_trigger_env_map(job_id, opts) do
    if Keyword.has_key?(opts, :trigger_env) do
      normalize_string_env_map(Keyword.get(opts, :trigger_env))
    else
      with true <- is_binary(job_id) and Process.whereis(WallyWest.Queue) != nil,
           %{trigger_id: tid} when is_binary(tid) <- WallyWest.Queue.get_job(job_id),
           %{env: env_map} when is_map(env_map) <- WallyWest.Queue.get_trigger(tid) do
        normalize_string_env_map(env_map)
      else
        _ -> %{}
      end
    end
  end

  defp normalize_string_env_map(env_map) when is_map(env_map) and not is_struct(env_map) do
    Enum.reduce(env_map, %{}, fn {k, v}, acc ->
      key = to_string(k)
      if is_binary(v), do: Map.put(acc, key, v), else: acc
    end)
  end

  defp normalize_string_env_map(_), do: %{}

  defp filter_effective_env_map(env_map, secret_names) when is_map(env_map) do
    env_map
    |> Enum.filter(fn {k, v} ->
      is_binary(k) and is_binary(v) and
        (WallyWest.Contract.runtime_injected_env_key?(k) or
           WallyWest.Integrations.valid_secret_name?(k) or
           WallyWest.Contract.valid_step_env_key?(k)) and
        not MapSet.member?(secret_names, k)
    end)
    |> Enum.sort_by(&elem(&1, 0))
  end

  defp redact(log, secrets) when is_list(secrets) do
    values =
      Enum.flat_map(secrets, fn
        {_key, value} when is_binary(value) -> [value]
        value when is_binary(value) -> [value]
        _ -> []
      end)

    WallyWest.Scm.redact(log, values)
  end

  defp redact_outcome(result, secrets) do
    result
    |> Map.update(:log, "", &redact(&1, secrets))
    |> redact_outcome_outputs(secrets)
    |> redact_outcome_tests(secrets)
  end

  defp redact_outcome_outputs(%{outputs: outs} = result, secrets) when is_map(outs) do
    redacted =
      Map.new(outs, fn {k, v} ->
        {to_string(k), if(is_binary(v), do: redact(v, secrets), else: to_string(v))}
      end)

    Map.put(result, :outputs, redacted)
  end

  defp redact_outcome_outputs(result, _secrets), do: Map.put_new(result, :outputs, %{})

  defp redact_outcome_tests(%{tests: tests} = result, secrets) when is_map(tests) do
    cases = Map.get(tests, :failed_cases) || Map.get(tests, "failed_cases")

    clean_tests =
      if is_list(cases) do
        clean_cases =
          Enum.map(cases, fn
            item when is_map(item) ->
              item
              |> maybe_redact_test_field(:name, secrets)
              |> maybe_redact_test_field("name", secrets)
              |> maybe_redact_test_field(:classname, secrets)
              |> maybe_redact_test_field("classname", secrets)
              |> maybe_redact_test_field(:message, secrets)
              |> maybe_redact_test_field("message", secrets)

            other ->
              other
          end)

        key = if Map.has_key?(tests, "failed_cases"), do: "failed_cases", else: :failed_cases
        Map.put(tests, key, clean_cases)
      else
        tests
      end
      |> maybe_redact_test_field(:error, secrets)
      |> maybe_redact_test_field("error", secrets)

    Map.put(result, :tests, clean_tests)
  end

  defp redact_outcome_tests(result, _secrets), do: result

  defp maybe_redact_test_field(map, key, secrets) do
    case Map.get(map, key) do
      val when is_binary(val) and val != "" -> Map.put(map, key, redact(val, secrets))
      _ -> map
    end
  end

  defp command_invocation(:direct, command), do: {"sh", ["-c", command]}
  defp command_invocation({:su_exec, bin, user}, command), do: {bin, [user, "sh", "-c", command]}
  defp command_invocation({:helper, bin, user}, command), do: {bin, ["exec", user, command]}

  defp prepare_step_dirs(nil, _dirs), do: :ok

  defp prepare_step_dirs(user, dirs) when is_binary(user) and is_list(dirs) do
    if engine_euid() == 0 do
      Enum.reduce_while(dirs, :ok, fn dir, :ok ->
        case System.cmd("chown", ["-R", user, dir], stderr_to_stdout: true) do
          {_, 0} ->
            _ = File.chmod(dir, 0o700)
            {:cont, :ok}

          _ ->
            {:halt, {:error, :step_isolation_unavailable}}
        end
      end)
    else
      Enum.each(dirs, &chmod_tree_accessible(&1, 0))
      :ok
    end
  end

  defp chmod_tree_accessible(_path, depth) when depth > 8, do: :ok

  defp chmod_tree_accessible(path, depth) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :directory}} ->
        _ = File.chmod(path, 0o777)

        case File.ls(path) do
          {:ok, entries} ->
            Enum.each(entries, fn entry ->
              chmod_tree_accessible(Path.join(path, entry), depth + 1)
            end)

          _ ->
            :ok
        end

      {:ok, %File.Stat{type: :regular, mode: mode}} ->
        perm = if Bitwise.band(mode, 0o111) != 0, do: 0o777, else: 0o666
        _ = File.chmod(path, Bitwise.bor(Bitwise.band(mode, 0o777), perm))

      _ ->
        :ok
    end
  end

  defp fresh_dir(nil), do: Path.join(work_dir(), "wally-work-" <> WallyWest.Ids.new())

  defp fresh_dir(job_id),
    do: Path.join(work_dir(), "wally-work-#{job_id}-#{WallyWest.Ids.new()}")

  defp fresh_staging_dir do
    Path.join(work_dir(), "wally-step-art-" <> WallyWest.Ids.new())
  end

  defp artifact_root(job_id, opts) do
    case Keyword.get(opts, :artifact_root) do
      dir when is_binary(dir) and dir != "" ->
        dir

      _ ->
        artifact_root(job_id)
    end
  end

  defp artifact_root(nil), do: WallyWest.Artifacts.base_dir()

  defp artifact_root(job_id) do
    base = WallyWest.Artifacts.base_dir()

    if Process.whereis(WallyWest.Queue) do
      case WallyWest.Queue.get_job(job_id) do
        %{trigger_id: trigger} when is_binary(trigger) -> Path.join(base, trigger)
        _ -> Path.join(base, "loose")
      end
    else
      Path.join(base, "loose")
    end
  end

  defp begin_cache(step, dir, job_id, opts) do
    if is_nil(Map.get(step, :cache)) do
      {:ok, [], :skip}
    else
      pipeline_id = pipeline_id_of(step, job_id, opts)
      %{branch: branch, event: event} = cache_trigger_context(step, job_id, opts)
      save_mode = if event == "merge_request", do: :nosave, else: {:save, branch, event}

      restore_opts =
        [branch: branch]
        |> maybe_put_cache_presigner(opts)

      case WallyWest.Cache.restore(step, dir, pipeline_id, restore_opts) do
        :skip ->
          {:ok, [], :skip}

        {:hit, _hash} ->
          {:ok, ["[cache] hit"], :nosave}

        {:hit_fallback, _hash} ->
          {:ok, ["[cache] hit"], save_mode}

        {:miss, reason} when reason in [:absent_key, :no_pipeline] ->
          {:ok, ["[cache] miss"], :nosave}

        {:miss, _} ->
          {:ok, ["[cache] miss"], save_mode}

        {:error, :symlink_escape} ->
          {:refuse, ["[cache] recusado symlink fora do workspace"]}

        {:error, _} ->
          {:ok, ["[cache] miss"], :nosave}
      end
    end
  end

  defp finish_cache({:save, branch, event}, step, dir, job_id, opts)
       when event != "merge_request" do
    cache_opts =
      [branch: branch, event: event]
      |> maybe_put_cache_presigner(opts)

    case WallyWest.Cache.save(step, dir, pipeline_id_of(step, job_id, opts), cache_opts) do
      :ok -> ["[cache] gravado"]
      :dropped -> ["[cache] descartado teto"]
      {:error, :symlink_escape} -> ["[cache] recusado symlink fora do workspace"]
      _ -> []
    end
  end

  defp finish_cache(_, _, _, _, _), do: []

  defp maybe_put_cache_presigner(cache_opts, opts) do
    case Keyword.get(opts, :cache_presigner) do
      fun when is_function(fun, 1) -> Keyword.put(cache_opts, :cache_presigner, fun)
      _ -> cache_opts
    end
  end

  defp cache_trigger_context(step, job_id, opts) do
    trigger =
      if is_binary(job_id) and Process.whereis(WallyWest.Queue) != nil do
        case WallyWest.Queue.get_job(job_id) do
          %{trigger_id: tid} when is_binary(tid) -> WallyWest.Queue.get_trigger(tid)
          _ -> nil
        end
      else
        nil
      end

    raw_branch =
      Keyword.get(opts, :cache_branch) ||
        (trigger && Map.get(trigger, :branch)) ||
        Map.get(step, :branch)

    trigger_opt_event =
      case Keyword.get(opts, :trigger_env) do
        m when is_map(m) -> Map.get(m, "WALLY_EVENT")
        _ -> nil
      end

    event =
      Keyword.get(opts, :cache_event) ||
        (trigger && Map.get(trigger, :event)) ||
        (trigger && is_map(Map.get(trigger, :env)) && Map.get(trigger.env, "WALLY_EVENT")) ||
        trigger_opt_event ||
        Map.get(step, :event)

    %{
      branch: normalize_branch_ref(raw_branch),
      event: event
    }
  end

  defp refuse_cache(job_id, lines, opts) do
    log =
      lines
      |> Enum.join("\n")
      |> then(&publish(job_id, &1, opts))

    %{
      status: "failed",
      exit_code: nil,
      log: log,
      error: "CACHE_SYMLINK_REFUSED",
      source_status: nil,
      outputs: %{}
    }
  end

  defp pipeline_id_of(step, job_id, opts) do
    from_opt = Keyword.get(opts, :pipeline_id)
    from_step = Map.get(step, :pipeline_id)

    cond do
      is_binary(from_opt) and WallyWest.Artifacts.safe_segment?(from_opt) ->
        from_opt

      is_binary(from_step) and WallyWest.Artifacts.safe_segment?(from_step) ->
        from_step

      is_binary(job_id) and Process.whereis(WallyWest.Queue) != nil ->
        case WallyWest.Queue.get_job(job_id) do
          %{pipeline_id: id} when is_binary(id) ->
            if WallyWest.Artifacts.safe_segment?(id), do: id, else: nil

          _ ->
            nil
        end

      true ->
        nil
    end
  end

  defp archive(step, dir, canonical_artifacts, opts, exec_cd_dir) do
    paths = Map.get(step, :paths, [])
    dest_root = Path.join(canonical_artifacts, Map.get(step, :key, "step"))
    skip_persist? = Keyword.get(opts, :skip_persist_archived, false) == true

    if paths != [] do
      File.mkdir_p!(dest_root)
    end

    Enum.map(paths, fn relative ->
      resolved_source =
        case safe_regular_source(dir, relative) do
          {:ok, source} ->
            {:ok, source}

          :error ->
            if is_binary(exec_cd_dir) and exec_cd_dir != dir do
              safe_regular_source(exec_cd_dir, relative)
            else
              :error
            end
        end

      case resolved_source do
        {:ok, source} ->
          dest = Path.join(dest_root, Path.basename(relative))

          if safe_overwrite_dest?(dest) do
            File.cp!(source, dest)
            %File.Stat{size: byte_size} = File.lstat!(dest)
            hash_note = persist_artifact_hash(dest, skip_persist?)
            "[artefato] #{relative} arquivado (#{byte_size} B)#{hash_note}"
          else
            "[artefato] #{relative} nao encontrado"
          end

        :error ->
          "[artefato] #{relative} nao encontrado"
      end
    end)
  end

  defp persist_artifact_hash(dest, true) do
    hash =
      dest
      |> File.stream!(65_536, [])
      |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
      |> :crypto.hash_final()
      |> Base.encode16(case: :lower)

    " sha256=#{hash}"
  rescue
    _ -> ""
  end

  defp persist_artifact_hash(dest, false) do
    case WallyWest.Artifacts.persist_archived(dest) do
      {:ok, hash} -> " sha256=#{hash}"
      _ -> ""
    end
  end

  defp safe_regular_source(dir, relative) when is_binary(dir) and is_binary(relative) do
    root = Path.expand(dir)
    candidate = Path.expand(relative, root)

    if String.starts_with?(candidate, root <> "/") do
      rel = Path.relative_to(candidate, root)
      segments = Path.split(rel)

      if segments == [] or Enum.any?(segments, &(&1 in [".", ".."])) do
        :error
      else
        verify_lstat_segments(root, segments)
      end
    else
      :error
    end
  end

  defp safe_regular_source(_, _), do: :error

  defp verify_lstat_segments(curr, [leaf]) do
    target = Path.join(curr, leaf)

    case File.lstat(target) do
      {:ok, %File.Stat{type: :regular}} -> {:ok, target}
      _ -> :error
    end
  end

  defp verify_lstat_segments(curr, [dir_seg | rest]) do
    next = Path.join(curr, dir_seg)

    case File.lstat(next) do
      {:ok, %File.Stat{type: :directory}} -> verify_lstat_segments(next, rest)
      _ -> :error
    end
  end

  defp copy_regular_tree(src_dir, dst_dir, depth \\ 0)

  defp copy_regular_tree(_src_dir, _dst_dir, depth) when depth > 8, do: :ok

  defp copy_regular_tree(src_dir, dst_dir, depth) do
    case File.lstat(src_dir) do
      {:ok, %File.Stat{type: :directory}} ->
        case File.ls(src_dir) do
          {:ok, entries} ->
            Enum.each(entries, fn entry ->
              src_item = Path.join(src_dir, entry)
              dst_item = Path.join(dst_dir, entry)

              case File.lstat(src_item) do
                {:ok, %File.Stat{type: :regular}} ->
                  if WallyWest.Artifacts.sidecar_name?(entry) do
                    :ok
                  else
                    if safe_overwrite_dest?(dst_item) do
                      File.mkdir_p!(dst_dir)
                      File.cp!(src_item, dst_item)
                    end
                  end

                {:ok, %File.Stat{type: :directory}} ->
                  copy_regular_tree(src_item, dst_item, depth + 1)

                _ ->
                  :ok
              end
            end)

          _ ->
            :ok
        end

      _ ->
        :ok
    end
  end

  defp safe_overwrite_dest?(dst_item) do
    case File.lstat(dst_item) do
      {:error, :enoent} -> true
      {:ok, %File.Stat{type: :regular}} -> true
      _ -> false
    end
  end

  defp summary_line(%{status: "cancelled"}, total_ms) do
    "[fim] status=cancelled duracao=#{total_ms}ms"
  end

  defp summary_line(%{status: status, exit_code: exit_code}, total_ms) do
    label = if is_integer(exit_code), do: Integer.to_string(exit_code), else: "nil"
    "[fim] status=#{status} exit_code=#{label} duracao=#{total_ms}ms"
  end

  defp trim_trailing_newline(nil), do: ""

  defp trim_trailing_newline(text) when is_binary(text) do
    Regex.replace(~r/[\r\n]+\z/, text, "")
  end

  defp elapsed_ms(started_ms) do
    max(System.monotonic_time(:millisecond) - started_ms, 0)
  end

  defp publish(job_id, log, opts) do
    case Keyword.get(opts, :log_sink) do
      sink when is_function(sink, 1) ->
        sink.(log)
        log

      _ ->
        if is_binary(job_id) and Process.whereis(WallyWest.Queue) != nil do
          WallyWest.Queue.append_log(job_id, log)
        end

        log
    end
  end

  defp job_id(%{id: id}) when is_binary(id), do: id
  defp job_id(_), do: nil

  defp run_one(bin, args, env, timeout, workdir, job_id, proc_opts) do
    opts =
      [
        env: env,
        cd: workdir,
        timeout_seconds: timeout,
        job_id: job_id
      ]
      |> Keyword.merge(proc_opts)

    case WallyWest.Proc.run(bin, args, opts) do
      {:ok, log, code} ->
        outcome(code, log)

      {:timeout, partial_log, 124} ->
        trimmed = trim_trailing_newline(partial_log)
        outcome(124, join_log(trimmed, "timeout"))

      {:cancelled, partial_log} ->
        %{status: "cancelled", exit_code: nil, log: partial_log, error: nil, outputs: %{}}

      {:error, message} ->
        outcome(1, message)
    end
  end

  defp step_of(%{commands: _} = step), do: step

  defp step_of(%{step_key: key, pipeline_id: pipeline_id} = job) do
    trigger_id = Map.get(job, :trigger_id)

    steps =
      case is_binary(trigger_id) && WallyWest.Queue.get_trigger(trigger_id) do
        %{steps: trigger_steps} when is_list(trigger_steps) and trigger_steps != [] ->
          trigger_steps

        _ ->
          case WallyWest.Queue.get_pipeline(pipeline_id) do
            %{steps: pipe_steps} when is_list(pipe_steps) -> pipe_steps
            _ -> []
          end
      end

    Enum.find(steps, &(&1.key == key))
  end

  defp attach_reports(result, step, dir) do
    if result.status == "cancelled" do
      result
    else
      case WallyWest.Junit.collect(dir, Map.get(step, :reports)) do
        nil ->
          result

        tests ->
          line = report_log_line(tests)
          log = if line, do: join_log(result.log || "", line), else: result.log
          result |> Map.put(:tests, tests) |> Map.put(:log, log)
      end
    end
  end

  @max_dynamic_child_bytes 262_144

  defp maybe_attach_dynamic_child(%{status: "succeeded"} = result, step, dir, canonical_artifacts) do
    if Map.get(step, :allow_dynamic_steps) == true do
      candidates =
        [
          is_binary(dir) && Path.join(dir, ".wally.child.json"),
          is_binary(canonical_artifacts) && Path.join(canonical_artifacts, ".wally.child.json")
        ]
        |> Enum.filter(&is_binary/1)

      case Enum.find(candidates, fn path ->
             match?({:ok, %File.Stat{type: :regular}}, File.lstat(path))
           end) do
        nil ->
          result

        child_path ->
          case File.lstat(child_path) do
            {:ok, %File.Stat{type: :regular, size: size}}
            when size > 0 and size <= @max_dynamic_child_bytes ->
              case File.read(child_path) do
                {:ok, bin} -> Map.put(result, :dynamic_child_json, bin)
                _ -> result
              end

            {:ok, %File.Stat{type: :regular, size: size}} when size > @max_dynamic_child_bytes ->
              result
              |> Map.put(:status, "failed")
              |> Map.put(:exit_code, 1)
              |> Map.put(:error, "DYNAMIC_DAG_STEP_BUDGET_EXCEEDED")
              |> Map.update(
                :log,
                "",
                &join_log(&1, "[dynamic-dag] .wally.child.json excede 256 KiB")
              )

            _ ->
              result
          end
      end
    else
      result
    end
  end

  defp maybe_attach_dynamic_child(result, _step, _dir, _canonical_artifacts), do: result

  defp report_log_line(%{status: "invalid"} = tests) do
    "[relatorio] invalid #{tests.error || "XML ilegivel"}"
  end

  defp report_log_line(%{status: "error"} = tests) do
    "[relatorio] erro #{tests.error || "coleta recusada"}"
  end

  defp report_log_line(%{total: total, failed: failed, errors: errors, skipped: skipped}) do
    "[relatorio] junit total=#{total} failed=#{failed} errors=#{errors} skipped=#{skipped}"
  end

  defp report_log_line(_), do: nil

  defp outcome(0, log),
    do: %{status: "succeeded", exit_code: 0, log: log, error: nil, outputs: %{}}

  defp outcome(code, log),
    do: %{status: "failed", exit_code: code, log: log, error: nil, outputs: %{}}

  defp join_log("", log), do: log
  defp join_log(acc, log), do: acc <> "\n" <> log
end
