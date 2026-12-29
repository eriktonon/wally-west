defmodule WallyWest.Scm do
  @moduledoc """
  Origem de código. O webhook normaliza repositório e revisão.
  Checkout real quando o step pede `source.provider`:

    * `gitlab` — UI override ou `WALLY_GITLAB_URL` + `WALLY_GITLAB_TOKEN`
    * `github` — UI override ou `WALLY_GITHUB_TOKEN` + `WALLY_GITHUB_URL` (padrão `https://github.com`)
    * `azuredevops` — UI override ou `WALLY_AZUREDEVOPS_URL` + `WALLY_AZUREDEVOPS_TOKEN`
    * `bitbucket` — UI override ou `WALLY_BITBUCKET_TOKEN` + `WALLY_BITBUCKET_URL` (padrão `https://bitbucket.org`)

  Sem URL ou token o estado é `open` (`CONNECTOR_NOT_CONFIGURED`).
  O clone não é simulado. O token vai exclusivamente no ambiente do `git`, nunca no
  argv de `sh -c` do step e nunca no log.
  Com `run_id`, há um `git fetch` de rede por `(run, provider, repo, revision)`.
  O step seguinte da mesma run clona o espelho local com `--no-hardlinks`, em workdir próprio.
  """

  @providers ~w(github bitbucket gitlab azuredevops)
  @checkout ~w(gitlab github azuredevops bitbucket)
  @health_connectors ~w(gitlab github azuredevops bitbucket)
  @repo ~r/\A[A-Za-z0-9][A-Za-z0-9._-]*(?:\/[A-Za-z0-9][A-Za-z0-9._-]*)*\z/
  @revision ~r/\A[A-Za-z0-9][A-Za-z0-9._\/-]{0,127}\z/

  def providers, do: @providers
  def checkout_providers, do: @checkout

  def normalize(provider, _payload) when provider not in @providers,
    do: {:error, :invalid_provider}

  def normalize("github", payload) when is_map(payload) do
    normalize_classified("github", payload, %{})
  end

  def normalize("bitbucket", payload) when is_map(payload) do
    normalize_classified("bitbucket", payload, %{})
  end

  def normalize("gitlab", payload) when is_map(payload) do
    normalize_classified("gitlab", payload, %{})
  end

  def normalize("azuredevops", payload) when is_map(payload) do
    normalize_classified("azuredevops", payload, %{})
  end

  def normalize(_, _), do: {:error, :invalid_webhook}

  def ref_ok?(repo, revision) when is_binary(repo) and is_binary(revision) do
    repo = String.trim(repo)
    revision = String.trim(revision)
    repo_ok?(repo) and revision_ok?(revision)
  end

  def ref_ok?(_, _), do: false

  def connector_status do
    sys_env = System.get_env()

    Map.new(@health_connectors, fn provider ->
      {provider, if(live_credentials(provider, sys_env) == :open, do: "open", else: "configured")}
    end)
  end

  def connector_status(env) when is_map(env) do
    Map.new(@health_connectors, fn provider ->
      {provider, if(credentials(provider, env) == :open, do: "open", else: "configured")}
    end)
  end

  def preview(nil), do: nil

  def preview(%{provider: provider}) do
    if live_credentials(provider, System.get_env()) == :open, do: "open", else: "pending"
  end

  def preview(_), do: nil

  def branch(provider, payload) when provider in ["github", "gitlab"] and is_map(payload) do
    branch(provider, payload, %{})
  end

  def branch(provider, payload)
      when provider in ["azuredevops", "bitbucket"] and is_map(payload) do
    raw_branch_from_payload(provider, payload)
  end

  def branch(_, _), do: nil

  def branch(provider, payload, headers)
      when provider in @providers and is_map(payload) do
    case classify(provider, payload, headers) do
      {:ok, %{filter: filter}} when is_binary(filter) and filter != "" -> filter
      _ -> raw_branch_from_payload(provider, payload) || payload_ref(payload)
    end
  end

  def branch(provider, payload, _headers), do: raw_branch_from_payload(provider, payload)

  defp raw_branch_from_payload("azuredevops", payload) when is_map(payload) do
    case get_in(payload, ["resource", "refUpdates"]) do
      [%{"name" => name} | _] when is_binary(name) -> name
      _ -> nil
    end
  end

  defp raw_branch_from_payload("bitbucket", payload) when is_map(payload) do
    get_in(payload, ["push", "changes"]) |> branch_name()
  end

  defp raw_branch_from_payload(_provider, payload) when is_map(payload) do
    payload_ref(payload)
  end

  defp raw_branch_from_payload(_, _), do: nil

  @doc """
  Classifica o webhook em `push`, `merge_request` ou `tag`.
  `{:ignore, reason}` vira HTTP 202 sem criar run. Push sem `object_kind`
  continua válido para não quebrar o contrato antigo.
  """
  def classify(provider, payload, headers \\ %{})

  def classify(provider, payload, headers)
      when provider in @providers and is_map(payload) do
    headers = normalize_headers(headers)
    event = detect_event(provider, payload, headers)

    case event do
      :ignore_mr ->
        {:ignore, "MR_CLOSED"}

      :ignore_fork_mr ->
        {:ignore, "FORK_MR_BLOCKED"}

      :ignore_tag ->
        {:ignore, "TAG_DELETED"}

      :ignore_event ->
        {:ignore, "EVENT_IGNORED"}

      event when event in ["push", "merge_request", "tag"] ->
        classify_known(provider, payload, event)

      _ ->
        {:error, :invalid_webhook}
    end
  end

  def classify(_, _, _), do: {:error, :invalid_webhook}

  def webhook_author("gitlab", payload) when is_map(payload) do
    raw_id = get_in(payload, ["user", "id"]) || payload["user_id"]

    raw_user =
      blank(get_in(payload, ["user", "username"])) ||
        blank(payload["user_username"]) ||
        blank(payload["user_name"])

    principal_id =
      cond do
        is_integer(raw_id) or (is_binary(raw_id) and String.trim(raw_id) != "") ->
          "gitlab:#{String.trim(to_string(raw_id))}"

        is_binary(raw_user) ->
          "gitlab:#{raw_user}"

        true ->
          nil
      end

    email =
      blank(get_in(payload, ["user", "email"])) ||
        blank(payload["user_email"]) ||
        blank(get_in(payload, ["object_attributes", "last_commit", "author", "email"]))

    build_webhook_author("gitlab", principal_id, email)
  end

  def webhook_author("github", payload) when is_map(payload) do
    raw_id = get_in(payload, ["sender", "id"])

    raw_login =
      blank(get_in(payload, ["sender", "login"])) ||
        blank(get_in(payload, ["pusher", "name"]))

    principal_id =
      cond do
        is_integer(raw_id) or (is_binary(raw_id) and String.trim(raw_id) != "") ->
          "github:#{String.trim(to_string(raw_id))}"

        is_binary(raw_login) ->
          "github:#{raw_login}"

        true ->
          nil
      end

    email =
      blank(get_in(payload, ["pusher", "email"])) ||
        blank(get_in(payload, ["head_commit", "author", "email"])) ||
        blank(get_in(payload, ["sender", "email"]))

    build_webhook_author("github", principal_id, email)
  end

  def webhook_author(provider, payload) when is_binary(provider) and is_map(payload) do
    raw_id =
      blank(get_in(payload, ["resource", "pushedBy", "id"])) ||
        blank(get_in(payload, ["actor", "account_id"])) ||
        blank(get_in(payload, ["actor", "nickname"]))

    principal_id = if is_binary(raw_id), do: "#{provider}:#{raw_id}", else: nil

    email =
      blank(get_in(payload, ["resource", "pushedBy", "uniqueName"])) ||
        blank(get_in(payload, ["actor", "emailAddress"]))

    build_webhook_author(provider, principal_id, email)
  end

  def webhook_author(_, _), do: nil

  defp build_webhook_author(_provider, nil, nil), do: nil

  defp build_webhook_author(provider, principal_id, email) do
    %{
      method: "webhook:#{provider}",
      principal_id: principal_id,
      email: if(is_binary(email), do: String.downcase(email), else: nil),
      roles: []
    }
  end

  def glob_match?(pattern, value) when is_binary(pattern) and is_binary(value) do
    regex =
      pattern
      |> Regex.escape()
      |> String.replace("\\*", ".*")
      |> String.replace("\\?", ".")

    Regex.match?(~r/\A#{regex}\z/, value)
  end

  def glob_match?(_, _), do: false

  def path_glob_match?(pattern, value) when is_binary(pattern) and is_binary(value) do
    clean_pat = pattern |> String.trim() |> String.trim_leading("./") |> String.trim_leading("/")
    clean_val = value |> String.trim() |> String.trim_leading("./") |> String.trim_leading("/")
    regex_src = compile_path_glob(clean_pat, [])
    Regex.match?(~r/\A#{regex_src}\z/, clean_val)
  end

  def path_glob_match?(_, _), do: false

  defp compile_path_glob(<<>>, acc), do: IO.iodata_to_binary(Enum.reverse(acc))

  defp compile_path_glob(<<"/**/", rest::binary>>, acc) do
    compile_path_glob(rest, ["(?:/|/.+/)" | acc])
  end

  defp compile_path_glob(<<"**/", rest::binary>>, [] = acc) do
    compile_path_glob(rest, ["(?:.+/)?" | acc])
  end

  defp compile_path_glob(<<"/**">>, acc) do
    compile_path_glob(<<>>, ["(?:/.*)?" | acc])
  end

  defp compile_path_glob(<<"**", rest::binary>>, acc) do
    compile_path_glob(rest, [".*" | acc])
  end

  defp compile_path_glob(<<"*", rest::binary>>, acc) do
    compile_path_glob(rest, ["[^/]*" | acc])
  end

  defp compile_path_glob(<<"?", rest::binary>>, acc) do
    compile_path_glob(rest, ["[^/]" | acc])
  end

  defp compile_path_glob(<<ch::utf8, rest::binary>>, acc) do
    compile_path_glob(rest, [Regex.escape(<<ch::utf8>>) | acc])
  end

  defp branch_name([%{"new" => %{"name" => name}} | _]) when is_binary(name), do: name
  defp branch_name(_), do: nil

  def materialize(source, opts \\ [])

  def materialize(nil, _opts), do: {:ok, %{source_status: nil, workdir: nil}}

  def materialize(source, opts) when is_map(source) do
    commands = Keyword.get(opts, :commands, [])
    timeout = Keyword.get(opts, :timeout_seconds, 60)
    runner = Keyword.get(opts, :runner, &run_git/1)
    explicit_env? = Keyword.has_key?(opts, :env)
    use_store? = Keyword.get(opts, :use_store, false) == true

    plan_result =
      if explicit_env? and not use_store? do
        checkout_plan(source, Keyword.fetch!(opts, :env), commands, timeout)
      else
        env = Keyword.get(opts, :env, System.get_env())
        checkout_plan_with_store(source, env, commands, timeout)
      end

    run_id = Keyword.get(opts, :run_id)

    case plan_result do
      {:error, reason} ->
        {:error, reason}

      {:ok, plan} ->
        if share_checkout?(run_id) do
          execute_shared(plan, runner, run_id)
        else
          execute_direct(plan, runner)
        end
    end
  end

  defp share_checkout?(run_id) do
    is_binary(run_id) and WallyWest.Artifacts.safe_segment?(run_id)
  end

  defp execute_direct(plan, runner) do
    case runner.(plan) do
      :ok ->
        {:ok, %{source_status: "cloned", workdir: plan.workdir}}

      {:error, log} ->
        File.rm_rf(plan.workdir)
        {:error, {:clone_failed, redact(to_string(log), secret_values(plan))}}
    end
  end

  defp execute_shared(plan, runner, run_id) do
    slot = object_slot(run_id, plan)
    repo = Path.join(slot, "repo")
    marker = Path.join(slot, "complete")
    lock = {{:wally_scm_checkout, run_id, plan.provider, plan.repo, plan.revision}, self()}

    fetched =
      :global.trans(
        lock,
        fn ->
          if File.regular?(marker) and directory?(repo) do
            :ready
          else
            _ = File.rm_rf(slot)
            File.mkdir_p!(slot)

            network =
              plan
              |> Map.put(:workdir, repo)
              |> Map.put(:git_invocations, git_invocations(plan.url, plan.revision, repo))
              |> Map.put(:phase, :populate)

            case runner.(network) do
              :ok ->
                File.write!(marker, "ok")
                :ready

              {:error, log} ->
                _ = File.rm_rf(slot)
                {:error, log}
            end
          end
        end,
        [node()]
      )

    case fetched do
      :ready ->
        local =
          plan
          |> Map.put(:git_invocations, local_clone_invocations(repo, plan.workdir))
          |> Map.put(:git_env, local_git_env())
          |> Map.put(:phase, :reuse)

        case runner.(local) do
          :ok ->
            {:ok, %{source_status: "cloned", workdir: plan.workdir}}

          {:error, log} ->
            File.rm_rf(plan.workdir)
            {:error, {:clone_failed, redact(to_string(log), secret_values(local))}}
        end

      {:error, log} ->
        File.rm_rf(plan.workdir)
        {:error, {:clone_failed, redact(to_string(log), secret_values(plan))}}

      :aborted ->
        File.rm_rf(plan.workdir)
        {:error, {:clone_failed, "checkout lock aborted"}}
    end
  end

  defp local_clone_invocations(repo, workdir) do
    [["clone", "--no-hardlinks", repo, workdir]]
  end

  @git_env_allowlist ~w(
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
    SSL_CERT_FILE
    SSL_CERT_DIR
    GIT_SSL_CAINFO
  )

  defp local_git_env do
    overrides = [
      {"PATH",
       System.get_env("PATH", "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin")},
      {"HOME", System.get_env("HOME", "/tmp")},
      {"GIT_TERMINAL_PROMPT", "0"}
    ]

    override_keys = MapSet.new(overrides, &elem(&1, 0))

    unsets =
      System.get_env()
      |> git_unsets()
      |> Enum.reject(fn {k, _} -> MapSet.member?(override_keys, k) end)

    unsets ++ overrides
  end

  defp object_slot(run_id, plan) do
    digest =
      :crypto.hash(:sha256, plan.provider <> "\0" <> plan.repo <> "\0" <> plan.revision)
      |> Base.encode16(case: :lower)

    Path.join([object_root(), run_id, digest])
  end

  def cleanup_run_objects(run_id) when is_binary(run_id) do
    trimmed = String.trim(run_id)

    if WallyWest.Artifacts.safe_segment?(trimmed) do
      root = Path.expand(object_root())
      candidate = Path.expand(trimmed, root)

      if String.starts_with?(candidate, root <> "/") and File.exists?(candidate) do
        _ = File.rm_rf(candidate)
      end
    end

    :ok
  rescue
    _ -> :ok
  end

  def cleanup_run_objects(_), do: :ok

  def sweep_orphan_run_objects(active_run_ids) do
    keep =
      active_run_ids
      |> Enum.filter(&is_binary/1)
      |> MapSet.new(&String.trim/1)

    root = Path.expand(object_root())

    case File.ls(root) do
      {:ok, entries} ->
        Enum.each(entries, fn entry ->
          if WallyWest.Artifacts.safe_segment?(entry) and not MapSet.member?(keep, entry) do
            candidate = Path.expand(entry, root)

            if String.starts_with?(candidate, root <> "/") do
              _ = File.rm_rf(candidate)
            end
          end
        end)

      _ ->
        :ok
    end

    :ok
  rescue
    _ -> :ok
  end

  defp object_root do
    case Application.get_env(:wally_west, :scm_object_dir) do
      dir when is_binary(dir) and dir != "" ->
        dir

      _ ->
        store = Application.get_env(:wally_west, :store_path, "tmp/wally-west.dets")
        Path.join(Path.dirname(store), "scm-objects")
    end
  end

  defp directory?(path) do
    match?({:ok, %File.Stat{type: :directory}}, File.lstat(path))
  end

  def checkout_plan(source, env, commands, timeout_seconds \\ 60)

  def checkout_plan(
        %{provider: provider, repo: repo, revision: revision},
        env,
        commands,
        timeout_seconds
      )
      when is_map(env) and is_list(commands) do
    build_plan(provider, repo, revision, commands, timeout_seconds, fn p ->
      credentials(p, env)
    end)
  end

  def checkout_plan(_, _, _, _), do: {:error, :invalid_source}

  defp checkout_plan_with_store(
         %{provider: provider, repo: repo, revision: revision},
         env,
         commands,
         timeout_seconds
       )
       when is_map(env) and is_list(commands) do
    build_plan(provider, repo, revision, commands, timeout_seconds, fn p ->
      live_credentials(p, env)
    end)
  end

  defp checkout_plan_with_store(_, _, _, _), do: {:error, :invalid_source}

  defp build_plan(provider, repo, revision, commands, timeout_seconds, cred_fun) do
    repo = repo |> String.trim() |> String.replace_suffix(".git", "")
    revision = String.trim(revision)

    if not ref_ok?(repo, revision) do
      {:error, :invalid_source}
    else
      case cred_fun.(provider) do
        :open ->
          {:error, :connector_not_configured}

        {:ok, base, token} ->
          url = clone_url(provider, base, repo)
          dir = Path.join(WallyWest.Sandbox.work_dir(), "wally-west-" <> random_id())

          {:ok,
           %{
             provider: provider,
             repo: repo,
             revision: revision,
             url: url,
             workdir: dir,
             git_invocations: git_invocations(url, revision, dir),
             git_env: git_env(provider, token, url),
             step_argv: Enum.map(commands, fn command -> ["sh", "-c", command] end),
             timeout_seconds: timeout_seconds,
             source_status: "configured"
           }}
      end
    end
  end

  def run_git(%{
        git_invocations: invocations,
        git_env: env,
        workdir: dir,
        timeout_seconds: timeout
      }) do
    result =
      Enum.reduce_while(invocations, :ok, fn args, :ok ->
        case git_exec(args, env, timeout) do
          {:ok, _} -> {:cont, :ok}
          {:error, log} -> {:halt, {:error, log}}
        end
      end)

    case result do
      :ok ->
        :ok

      {:error, log} ->
        File.rm_rf(dir)
        {:error, log}
    end
  end

  def redact(log, secrets) when is_binary(log) and is_list(secrets) do
    secrets
    |> Enum.flat_map(&expand_redact_candidates/1)
    |> Enum.filter(&(is_binary(&1) and byte_size(&1) >= 4 and String.length(&1) >= 4))
    |> Enum.uniq()
    |> Enum.sort_by(&(-byte_size(&1)))
    |> Enum.reduce(log, fn secret, acc ->
      String.replace(acc, secret, "[redacted]")
    end)
  end

  def redact(log, _), do: to_string(log)

  defp expand_redact_candidates(secret) when is_binary(secret) do
    base = [
      secret,
      String.trim_trailing(secret, "\n"),
      String.trim_trailing(secret, "\r\n"),
      Regex.replace(~r/[\r\n]+\z/, secret, "")
    ]

    lines =
      if String.contains?(secret, ["\n", "\r"]) do
        secret
        |> String.split(["\r\n", "\n", "\r"], trim: true)
        |> Enum.map(&String.trim/1)
        |> Enum.reject(fn line ->
          line == "" or byte_size(line) < 4 or pem_armor_boundary?(line)
        end)
      else
        []
      end

    base ++ lines
  end

  defp expand_redact_candidates(_), do: []

  defp pem_armor_boundary?(line) when is_binary(line) do
    (String.starts_with?(line, "-----BEGIN ") or String.starts_with?(line, "-----END ")) and
      String.ends_with?(line, "-----")
  end

  def git_process_argv(args) when is_list(args) do
    ["sh", "-c", "exec git \"$@\" </dev/null", "git" | args]
  end

  def git_exec(args, env, timeout) when is_list(args) and is_list(env) do
    parent = self()
    ref = make_ref()

    pid =
      spawn(fn ->
        send(parent, {ref, git_fetch(args, env)})
      end)

    receive do
      {^ref, result} -> result
    after
      timeout * 1_000 ->
        Process.exit(pid, :kill)
        {:error, "git timeout"}
    end
  end

  defp git_fetch(args, env) do
    [_bin | launcher] = git_process_argv(args)

    case System.cmd("sh", launcher, env: env, stderr_to_stdout: true) do
      {log, 0} -> {:ok, log}
      {log, _code} -> {:error, log}
    end
  rescue
    error -> {:error, Exception.message(error)}
  end

  defp git_invocations(url, revision, dir) do
    [
      ["init", "--quiet", dir],
      ["-C", dir, "remote", "add", "origin", url],
      ["-C", dir, "fetch", "--depth", "1", "origin", revision],
      ["-C", dir, "checkout", "--detach", "FETCH_HEAD"]
    ]
  end

  def git_env(provider, token, url \\ nil) do
    extraheader_key =
      case extraheader_origin(url) do
        {:ok, origin} -> "http.#{origin}/.extraheader"
        :error -> "http.extraheader"
      end

    overrides = [
      {"PATH",
       System.get_env("PATH", "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin")},
      {"HOME", System.get_env("HOME", "/tmp")},
      {"GIT_TERMINAL_PROMPT", "0"},
      {"GIT_CONFIG_COUNT", "2"},
      {"GIT_CONFIG_KEY_0", extraheader_key},
      {"GIT_CONFIG_VALUE_0", auth_header(provider, token)},
      {"GIT_CONFIG_KEY_1", "maintenance.auto"},
      {"GIT_CONFIG_VALUE_1", "false"}
    ]

    override_keys = MapSet.new(overrides, &elem(&1, 0))

    unsets =
      System.get_env()
      |> git_unsets()
      |> Enum.reject(fn {k, _} -> MapSet.member?(override_keys, k) end)

    unsets ++ overrides
  end

  defp extraheader_origin(url) when is_binary(url) and url != "" do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host, port: port}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        host_part = if String.contains?(host, ":"), do: "[#{host}]", else: host
        default_port = URI.default_port(scheme)

        port_part =
          if is_integer(port) and port != default_port do
            ":#{port}"
          else
            ""
          end

        {:ok, "#{scheme}://#{host_part}#{port_part}"}

      _ ->
        :error
    end
  end

  defp extraheader_origin(_), do: :error

  defp git_unsets(sys_env) when is_map(sys_env) do
    sys_env
    |> Map.keys()
    |> Enum.reject(&(&1 in @git_env_allowlist))
    |> Enum.sort()
    |> Enum.map(fn key -> {key, nil} end)
  end

  def auth_header("azuredevops", token) do
    "Authorization: Basic " <> Base.encode64(":" <> token)
  end

  def auth_header("github", token) do
    "Authorization: Basic " <> Base.encode64("x-access-token:" <> token)
  end

  def auth_header("bitbucket", token) do
    "Authorization: Basic " <> Base.encode64("x-token-auth:" <> token)
  end

  def auth_header(_provider, token) do
    "Authorization: Basic " <> Base.encode64("oauth2:" <> token)
  end

  defp live_credentials(provider, env) do
    if Process.whereis(WallyWest.Integrations) do
      WallyWest.Integrations.resolve_scm_credentials(provider, env)
    else
      credentials(provider, env)
    end
  end

  defp credentials("gitlab", env), do: pair(env, "WALLY_GITLAB_URL", "WALLY_GITLAB_TOKEN", nil)

  defp credentials("github", env),
    do: pair(env, "WALLY_GITHUB_URL", "WALLY_GITHUB_TOKEN", "https://github.com")

  defp credentials("azuredevops", env),
    do: pair(env, "WALLY_AZUREDEVOPS_URL", "WALLY_AZUREDEVOPS_TOKEN", nil)

  defp credentials("bitbucket", env),
    do: pair(env, "WALLY_BITBUCKET_URL", "WALLY_BITBUCKET_TOKEN", "https://bitbucket.org")

  defp credentials(_, _), do: :open

  defp pair(env, url_key, token_key, default_url) do
    token = blank(Map.get(env, token_key))
    url = blank(Map.get(env, url_key)) || default_url

    if is_binary(token) and is_binary(url) and valid_base?(url) do
      {:ok, String.trim_trailing(url, "/"), token}
    else
      :open
    end
  end

  defp valid_base?(url) do
    match?({:ok, _}, WallyWest.Integrations.validate_base_url(url))
  end

  def clone_url("azuredevops", base, repo) do
    case String.split(repo, "/", parts: 2) do
      [project, name] -> base <> "/" <> project <> "/_git/" <> name
      [name] -> base <> "/_git/" <> name
    end
  end

  def clone_url(_provider, base, repo), do: base <> "/" <> repo <> ".git"

  defp secret_values(plan) do
    case List.keyfind(plan.git_env, "GIT_CONFIG_VALUE_0", 0) do
      {_, value} -> [value | decoded_parts(value)]
      nil -> []
    end
  end

  defp decoded_parts("Authorization: Basic " <> encoded) do
    case Base.decode64(encoded) do
      {:ok, decoded} -> [encoded | String.split(decoded, ":")]
      :error -> [encoded]
    end
  end

  defp decoded_parts("Authorization: Bearer " <> token), do: [token]
  defp decoded_parts(_), do: []

  defp normalize_classified(provider, payload, headers) do
    case classify(provider, payload, headers) do
      {:ok, classified} -> {:ok, classified}
      {:ignore, _reason} -> {:error, :invalid_webhook}
      {:error, reason} -> {:error, reason}
    end
  end

  defp classify_known(provider, payload, event) do
    repo = event_repo(provider, payload)
    revision = event_revision(provider, payload, event)
    raw_filter = event_filter(provider, payload, event)
    project_id = event_project_id(payload)
    stripped = strip_ref(raw_filter)
    filter = stripped || raw_filter
    target_branch = event_target_branch(provider, payload, event)

    case pack(provider, repo, revision) do
      {:ok, packed} ->
        classified =
          packed
          |> Map.put(:event, event)
          |> Map.put(:filter, filter)
          |> Map.put(:branch, stripped || filter)
          |> Map.put(:project_id, project_id)
          |> Map.put(:changed_paths, extract_changed_paths(payload, event))
          |> maybe_put_target_branch(event, target_branch)

        {:ok, classified}

      error ->
        error
    end
  end

  defp maybe_put_target_branch(map, "merge_request", target_branch) do
    Map.put(map, :target_branch, target_branch)
  end

  defp maybe_put_target_branch(map, _event, _target_branch), do: map

  defp detect_event("gitlab", payload, headers) do
    header = header_value(headers, "x-gitlab-event")
    kind = payload["object_kind"] || payload["event_name"]

    cond do
      header in ["Merge Request Hook"] or kind in ["merge_request"] ->
        gitlab_mr_event(payload)

      header in ["Tag Push Hook"] or kind in ["tag_push"] ->
        gitlab_tag_event(payload)

      header in ["Push Hook"] or kind in ["push"] or is_nil(kind) ->
        gitlab_push_event(payload)

      is_binary(header) or is_binary(kind) ->
        :ignore_event

      true ->
        "push"
    end
  end

  defp detect_event("github", payload, headers) do
    header = header_value(headers, "x-github-event")

    cond do
      header == "pull_request" or is_map(payload["pull_request"]) ->
        github_pr_event(payload)

      header == "create" or payload["ref_type"] in ["tag", "branch"] ->
        github_create_event(payload)

      github_tag_push?(payload) ->
        github_tag_event(payload)

      header in [nil, "", "push"] ->
        "push"

      is_binary(header) ->
        :ignore_event

      true ->
        "push"
    end
  end

  defp detect_event("bitbucket", payload, headers) do
    header = header_value(headers, "x-event-key")

    cond do
      (is_binary(header) and String.starts_with?(header, "pullrequest:")) or
          is_map(payload["pullrequest"]) ->
        bitbucket_pr_event(payload, header)

      bitbucket_tag_event?(payload) ->
        bitbucket_tag_event(payload)

      header in [nil, "", "repo:push"] ->
        "push"

      is_binary(header) ->
        :ignore_event

      true ->
        "push"
    end
  end

  defp detect_event("azuredevops", payload, _headers) do
    event_type = blank(payload["eventType"])

    cond do
      (is_binary(event_type) and String.starts_with?(event_type, "git.pullrequest.")) or
          is_integer(get_in(payload, ["resource", "pullRequestId"])) ->
        azure_pr_event(payload, event_type)

      azure_tag_push?(payload) ->
        azure_tag_event(payload)

      event_type in [nil, "git.push"] ->
        "push"

      is_binary(event_type) ->
        :ignore_event

      true ->
        "push"
    end
  end

  defp gitlab_mr_event(payload) do
    action =
      get_in(payload, ["object_attributes", "action"]) || payload["action"] || ""

    cond do
      fork_mr?("gitlab", payload) ->
        :ignore_fork_mr

      action in ["close", "merge"] ->
        :ignore_mr

      true ->
        "merge_request"
    end
  end

  defp gitlab_tag_event(payload) do
    after_sha = payload["after"]

    if deleted_ref?(after_sha) do
      :ignore_tag
    else
      "tag"
    end
  end

  defp gitlab_push_event(payload) do
    ref = payload["ref"]

    cond do
      is_binary(ref) and String.starts_with?(ref, "refs/tags/") ->
        gitlab_tag_event(payload)

      true ->
        "push"
    end
  end

  defp github_pr_event(payload) do
    action = payload["action"] || ""
    merged = get_in(payload, ["pull_request", "merged"]) == true

    cond do
      fork_mr?("github", payload) ->
        :ignore_fork_mr

      action in ["closed"] or merged ->
        :ignore_mr

      true ->
        "merge_request"
    end
  end

  defp fork_mr?("gitlab", payload) when is_map(payload) do
    attrs =
      case payload["object_attributes"] do
        m when is_map(m) -> m
        _ -> %{}
      end

    src_id_present? =
      Map.has_key?(attrs, "source_project_id") or Map.has_key?(payload, "source_project_id")

    src_id = attrs["source_project_id"] || payload["source_project_id"]

    tgt_id =
      attrs["target_project_id"] || payload["target_project_id"] ||
        get_in(payload, ["project", "id"])

    src_map = attrs["source"] || payload["source"]
    tgt_map = attrs["target"] || payload["target"]

    src_ns = if is_map(src_map), do: blank(src_map["path_with_namespace"]), else: nil

    tgt_ns =
      if(is_map(tgt_map), do: blank(tgt_map["path_with_namespace"]), else: nil) ||
        blank(get_in(payload, ["project", "path_with_namespace"]))

    cond do
      src_id_present? and is_nil(src_id) and not is_nil(tgt_id) ->
        true

      not is_nil(src_id) and not is_nil(tgt_id) and to_string(src_id) != to_string(tgt_id) ->
        true

      Map.has_key?(attrs, "source") and is_nil(attrs["source"]) and is_map(tgt_map) ->
        true

      is_binary(src_ns) and is_binary(tgt_ns) and
          String.downcase(src_ns) != String.downcase(tgt_ns) ->
        true

      true ->
        false
    end
  end

  defp fork_mr?("github", payload) when is_map(payload) do
    pr =
      case payload["pull_request"] do
        m when is_map(m) -> m
        _ -> %{}
      end

    head = if is_map(pr["head"]), do: pr["head"], else: %{}
    base = if is_map(pr["base"]), do: pr["base"], else: %{}
    head_repo = head["repo"]
    base_repo = base["repo"]

    cond do
      is_map(head_repo) and head_repo["fork"] == true ->
        true

      Map.has_key?(head, "repo") and is_nil(head_repo) ->
        true

      is_nil(head_repo) and is_map(base_repo) ->
        true

      is_map(head_repo) and is_map(base_repo) ->
        head_id = head_repo["id"]
        base_id = base_repo["id"]
        head_name = blank(head_repo["full_name"])
        base_name = blank(base_repo["full_name"])

        id_mismatch? =
          (not is_nil(head_id) or not is_nil(base_id)) and
            to_string(head_id) != to_string(base_id)

        name_mismatch? =
          (not is_nil(head_name) or not is_nil(base_name)) and
            String.downcase(head_name || "") != String.downcase(base_name || "")

        id_mismatch? or name_mismatch?

      true ->
        false
    end
  end

  defp fork_mr?("bitbucket", payload) when is_map(payload) do
    pr = if is_map(payload["pullrequest"]), do: payload["pullrequest"], else: %{}
    source = if is_map(pr["source"]), do: pr["source"], else: %{}
    dest = if is_map(pr["destination"]), do: pr["destination"], else: %{}
    src_repo = source["repository"]
    dst_repo = dest["repository"] || payload["repository"]

    cond do
      Map.has_key?(source, "repository") and is_nil(src_repo) ->
        true

      is_nil(src_repo) and is_map(dst_repo) ->
        true

      is_map(src_repo) and is_map(dst_repo) ->
        src_name = blank(src_repo["full_name"])
        dst_name = blank(dst_repo["full_name"])
        src_uuid = blank(src_repo["uuid"])
        dst_uuid = blank(dst_repo["uuid"])

        name_mismatch? =
          (not is_nil(src_name) or not is_nil(dst_name)) and
            String.downcase(src_name || "") != String.downcase(dst_name || "")

        uuid_mismatch? =
          (not is_nil(src_uuid) or not is_nil(dst_uuid)) and
            String.downcase(src_uuid || "") != String.downcase(dst_uuid || "")

        name_mismatch? or uuid_mismatch?

      true ->
        false
    end
  end

  defp fork_mr?("azuredevops", payload) when is_map(payload) do
    res = if is_map(payload["resource"]), do: payload["resource"], else: %{}
    src_repo = res["sourceRepository"]
    dst_repo = res["repository"]

    cond do
      is_map(res["forkSource"]) ->
        true

      Map.has_key?(res, "forkSource") and not is_nil(res["forkSource"]) ->
        true

      is_map(src_repo) and is_map(dst_repo) ->
        src_id =
          blank(to_string(src_repo["id"] || src_repo["fullName"] || src_repo["name"] || ""))

        dst_id =
          blank(to_string(dst_repo["id"] || dst_repo["fullName"] || dst_repo["name"] || ""))

        src_id != dst_id

      true ->
        false
    end
  end

  defp fork_mr?(_, _), do: false

  defp bitbucket_pr_event(payload, header) do
    pr = if is_map(payload["pullrequest"]), do: payload["pullrequest"], else: %{}
    state = String.upcase(to_string(pr["state"] || ""))

    cond do
      fork_mr?("bitbucket", payload) ->
        :ignore_fork_mr

      header in ["pullrequest:fulfilled", "pullrequest:rejected"] or
          state in ["MERGED", "DECLINED", "SUPERSEDED"] ->
        :ignore_mr

      true ->
        "merge_request"
    end
  end

  defp bitbucket_tag_event?(payload) do
    case get_in(payload, ["push", "changes"]) do
      [%{"new" => %{"type" => "tag"}} | _] ->
        true

      [%{"new" => nil, "old" => %{"type" => "tag"}} | _] ->
        true

      [%{"new" => %{"name" => name}} | _] when is_binary(name) ->
        String.starts_with?(name, "refs/tags/")

      _ ->
        ref = payload["ref"]
        is_binary(ref) and String.starts_with?(ref, "refs/tags/")
    end
  end

  defp bitbucket_tag_event(payload) do
    case get_in(payload, ["push", "changes"]) do
      [%{"new" => nil} | _] ->
        :ignore_tag

      [%{"new" => new_map} | _] when is_map(new_map) ->
        hash = get_in(new_map, ["target", "hash"]) || new_map["hash"]
        if deleted_ref?(hash), do: :ignore_tag, else: "tag"

      _ ->
        if deleted_ref?(payload["after"]), do: :ignore_tag, else: "tag"
    end
  end

  defp azure_pr_event(payload, event_type) do
    res = if is_map(payload["resource"]), do: payload["resource"], else: %{}
    status = String.downcase(to_string(res["status"] || ""))

    cond do
      fork_mr?("azuredevops", payload) ->
        :ignore_fork_mr

      event_type in ["git.pullrequest.merged"] or status in ["completed", "abandoned"] ->
        :ignore_mr

      true ->
        "merge_request"
    end
  end

  defp azure_tag_push?(payload) do
    ref = raw_branch_from_payload("azuredevops", payload) || payload["ref"]
    is_binary(ref) and String.starts_with?(ref, "refs/tags/")
  end

  defp azure_tag_event(payload) do
    raw_obj = raw_first_object_id(get_in(payload, ["resource", "refUpdates"])) || payload["after"]

    if deleted_ref?(raw_obj) do
      :ignore_tag
    else
      "tag"
    end
  end

  defp github_create_event(payload) do
    case payload["ref_type"] do
      "tag" -> "tag"
      "branch" -> "push"
      _ -> :ignore_event
    end
  end

  defp github_tag_event(payload) do
    if deleted_ref?(payload["after"]) or payload["deleted"] == true do
      :ignore_tag
    else
      "tag"
    end
  end

  defp github_tag_push?(payload) do
    ref = payload["ref"]
    is_binary(ref) and String.starts_with?(ref, "refs/tags/")
  end

  defp event_repo("github", payload) do
    get_in(payload, ["repository", "full_name"]) || payload["repo"]
  end

  defp event_repo("gitlab", payload) do
    get_in(payload, ["project", "path_with_namespace"]) || payload["repo"]
  end

  defp event_repo("bitbucket", payload) do
    get_in(payload, ["pullrequest", "destination", "repository", "full_name"]) ||
      get_in(payload, ["repository", "full_name"]) ||
      payload["repo"]
  end

  defp event_repo("azuredevops", payload) do
    useful(get_in(payload, ["resource", "repository", "fullName"])) ||
      useful(get_in(payload, ["resource", "repository", "full_name"])) ||
      useful(get_in(payload, ["resource", "repository", "name"])) ||
      useful(get_in(payload, ["repository", "fullName"])) ||
      useful(get_in(payload, ["repository", "name"])) ||
      useful(payload["repo"])
  end

  defp event_revision("gitlab", payload, "merge_request") do
    useful(get_in(payload, ["object_attributes", "last_commit", "id"])) ||
      useful(get_in(payload, ["object_attributes", "last_commit_id"])) ||
      useful(payload["revision"])
  end

  defp event_revision("gitlab", payload, "tag") do
    useful(payload["checkout_sha"]) || useful(payload["after"]) || useful(payload["revision"])
  end

  defp event_revision("gitlab", payload, "push") do
    useful(payload["checkout_sha"]) || useful(payload["after"]) || useful(payload["revision"])
  end

  defp event_revision("github", payload, "merge_request") do
    useful(get_in(payload, ["pull_request", "head", "sha"])) || useful(payload["revision"])
  end

  defp event_revision("github", payload, "tag") do
    useful(payload["after"]) ||
      useful(get_in(payload, ["head_commit", "id"])) ||
      useful(payload["revision"]) ||
      useful(strip_ref(payload["ref"]))
  end

  defp event_revision("github", payload, "push") do
    useful(payload["after"]) ||
      useful(get_in(payload, ["head_commit", "id"])) ||
      useful(payload["revision"])
  end

  defp event_revision("bitbucket", payload, "merge_request") do
    useful(get_in(payload, ["pullrequest", "source", "commit", "hash"])) ||
      useful(payload["revision"])
  end

  defp event_revision("bitbucket", payload, "tag") do
    bitbucket_change_hash(get_in(payload, ["push", "changes"])) ||
      useful(payload["after"]) ||
      useful(payload["revision"])
  end

  defp event_revision("bitbucket", payload, "push") do
    bitbucket_change_hash(get_in(payload, ["push", "changes"])) ||
      useful(payload["revision"])
  end

  defp event_revision("azuredevops", payload, "merge_request") do
    useful(get_in(payload, ["resource", "lastMergeSourceCommit", "commitId"])) ||
      first_commit(get_in(payload, ["resource", "commits"])) ||
      useful(payload["revision"])
  end

  defp event_revision("azuredevops", payload, _push_or_tag) do
    first_commit(get_in(payload, ["resource", "commits"])) ||
      first_object(get_in(payload, ["resource", "refUpdates"])) ||
      useful(payload["revision"])
  end

  defp event_filter("gitlab", payload, "merge_request") do
    useful(get_in(payload, ["object_attributes", "source_branch"])) ||
      useful(payload["source_branch"])
  end

  defp event_filter("gitlab", payload, "tag") do
    strip_ref(payload["ref"])
  end

  defp event_filter("gitlab", payload, "push") do
    payload_ref(payload)
  end

  defp event_filter("github", payload, "merge_request") do
    useful(get_in(payload, ["pull_request", "head", "ref"]))
  end

  defp event_filter("github", payload, "tag") do
    strip_ref(payload["ref"])
  end

  defp event_filter("github", payload, "push") do
    payload_ref(payload)
  end

  defp event_filter("bitbucket", payload, "merge_request") do
    useful(get_in(payload, ["pullrequest", "source", "branch", "name"]))
  end

  defp event_filter("bitbucket", payload, "tag") do
    strip_ref(raw_branch_from_payload("bitbucket", payload) || payload["ref"])
  end

  defp event_filter("bitbucket", payload, "push") do
    raw_branch_from_payload("bitbucket", payload) || payload_ref(payload)
  end

  defp event_filter("azuredevops", payload, "merge_request") do
    strip_ref(get_in(payload, ["resource", "sourceRefName"]))
  end

  defp event_filter("azuredevops", payload, "tag") do
    strip_ref(raw_branch_from_payload("azuredevops", payload) || payload["ref"])
  end

  defp event_filter("azuredevops", payload, "push") do
    raw_branch_from_payload("azuredevops", payload) || payload_ref(payload)
  end

  defp event_target_branch("gitlab", payload, "merge_request") do
    strip_ref(get_in(payload, ["object_attributes", "target_branch"]) || payload["target_branch"])
  end

  defp event_target_branch("github", payload, "merge_request") do
    strip_ref(get_in(payload, ["pull_request", "base", "ref"]) || payload["target_branch"])
  end

  defp event_target_branch("bitbucket", payload, "merge_request") do
    strip_ref(
      get_in(payload, ["pullrequest", "destination", "branch", "name"]) ||
        payload["target_branch"]
    )
  end

  defp event_target_branch("azuredevops", payload, "merge_request") do
    strip_ref(get_in(payload, ["resource", "targetRefName"]) || payload["target_branch"])
  end

  defp event_target_branch(_, _, _), do: nil

  defp extract_changed_paths(payload, "push") when is_map(payload) do
    explicit_files =
      cond do
        is_list(payload["changed_files"]) ->
          {:known, clean_path_list(payload["changed_files"])}

        is_list(payload["commits"]) and payload["commits"] == [] ->
          {:known, []}

        is_list(payload["commits"]) and Enum.any?(payload["commits"], &commit_has_file_lists?/1) ->
          files =
            Enum.flat_map(payload["commits"], &extract_commit_files/1) ++
              extract_commit_files(payload["head_commit"])

          {:known, clean_path_list(files)}

        commit_has_file_lists?(payload["head_commit"]) ->
          {:known, clean_path_list(extract_commit_files(payload["head_commit"]))}

        true ->
          :unknown
      end

    explicit_files
  end

  defp extract_changed_paths(_payload, _event), do: :unknown

  defp commit_has_file_lists?(commit) when is_map(commit) do
    is_list(commit["added"]) or is_list(commit["modified"]) or is_list(commit["removed"])
  end

  defp commit_has_file_lists?(_), do: false

  defp extract_commit_files(commit) when is_map(commit) do
    List.wrap(commit["added"]) ++ List.wrap(commit["modified"]) ++ List.wrap(commit["removed"])
  end

  defp extract_commit_files(_), do: []

  defp clean_path_list(items) when is_list(items) do
    items
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&(&1 |> String.trim() |> String.trim_leading("/")))
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp event_project_id(payload) do
    case get_in(payload, ["project", "id"]) || payload["project_id"] do
      id when is_integer(id) and id > 0 ->
        id

      id when is_binary(id) ->
        case Integer.parse(String.trim(id)) do
          {n, ""} when n > 0 -> n
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp payload_ref(%{"ref" => ref}) when is_binary(ref), do: ref
  defp payload_ref(_), do: nil

  defp strip_ref(ref) when is_binary(ref) do
    ref
    |> String.trim()
    |> String.replace_prefix("refs/tags/", "")
    |> String.replace_prefix("refs/heads/", "")
    |> useful()
  end

  defp strip_ref(_), do: nil

  defp deleted_ref?(value) when is_binary(value) do
    trimmed = String.trim(value)
    trimmed != "" and String.match?(trimmed, ~r/\A0+\z/)
  end

  defp deleted_ref?(_), do: false

  defp normalize_headers(headers) when is_map(headers) do
    Map.new(headers, fn {k, v} -> {k |> to_string() |> String.downcase(), to_string(v || "")} end)
  end

  defp normalize_headers(headers) when is_list(headers) do
    Enum.reduce(headers, %{}, fn
      {k, v}, acc -> Map.put(acc, k |> to_string() |> String.downcase(), to_string(v || ""))
      _, acc -> acc
    end)
  end

  defp normalize_headers(_), do: %{}

  defp header_value(headers, name) when is_map(headers) and is_binary(name) do
    case Map.get(headers, name) do
      value when is_binary(value) ->
        trimmed = String.trim(value)
        if trimmed == "", do: nil, else: trimmed

      _ ->
        nil
    end
  end

  defp pack(provider, repo, revision) when is_binary(repo) and is_binary(revision) do
    repo = String.trim(repo)
    revision = String.trim(revision)

    if ref_ok?(repo, revision) do
      {:ok,
       %{
         kind: "webhook",
         provider: provider,
         every_seconds: nil,
         repo: repo,
         revision: revision,
         event: "push",
         filter: nil,
         project_id: nil
       }}
    else
      {:error, :invalid_webhook}
    end
  end

  defp pack(_, _, _), do: {:error, :invalid_webhook}

  defp repo_ok?(repo) do
    Regex.match?(@repo, repo) and not String.contains?(repo, "..")
  end

  defp revision_ok?(revision) do
    Regex.match?(@revision, revision) and not String.contains?(revision, "..") and
      revision != "HEAD"
  end

  defp useful(value) when is_binary(value) do
    trimmed = String.trim(value)

    cond do
      trimmed == "" -> nil
      String.match?(trimmed, ~r/\A0+\z/) -> nil
      true -> trimmed
    end
  end

  defp useful(_), do: nil

  defp bitbucket_change_hash([%{"new" => new_map} | rest]) when is_map(new_map) do
    useful(new_map["hash"]) || useful(get_in(new_map, ["target", "hash"])) ||
      bitbucket_change_hash(rest)
  end

  defp bitbucket_change_hash([_ | rest]), do: bitbucket_change_hash(rest)
  defp bitbucket_change_hash(_), do: nil

  defp raw_first_object_id([%{"newObjectId" => id} | _]) when is_binary(id), do: id
  defp raw_first_object_id(%{"newObjectId" => id}) when is_binary(id), do: id
  defp raw_first_object_id(_), do: nil

  defp first_commit([%{"commitId" => id} | rest]) do
    useful(id) || first_commit(rest)
  end

  defp first_commit([_ | rest]), do: first_commit(rest)
  defp first_commit(_), do: nil

  defp first_object(list) when is_list(list) do
    Enum.find_value(list, fn
      %{"newObjectId" => id} -> useful(id)
      _ -> nil
    end)
  end

  defp first_object(%{"newObjectId" => id}), do: useful(id)
  defp first_object(_), do: nil

  defp blank(nil), do: nil

  defp blank(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  defp blank(_), do: nil

  defp random_id do
    :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)
  end
end
