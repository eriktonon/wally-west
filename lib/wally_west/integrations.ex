defmodule WallyWest.Integrations do
  @moduledoc """
  Cofre local AES-256-GCM (AEAD + HKDF-SHA256) para integrações SCM e segredos de step.
  Mantém tabela ETS `:private` isolada dentro do `GenServer` e persistência DETS dedicada,
  separada da fila de jobs para sobreviver a resets operacionais da fila.
  """

  use GenServer
  require Logger

  @dets_table :wally_west_integrations_dets
  @ordered_providers ~w(github gitlab azuredevops bitbucket)

  @hkdf_salt "wally-west:integrations:hkdf:v1"
  @hkdf_info "wally-west:aes-256-gcm:aead:v1"
  @dev_ikm_seed "wally-west:local-dev-vault-seed:v1"
  @json_envelope_alg "aes_256_gcm_v1"

  @secret_name_regex ~r/\A[A-Z][A-Z0-9_]{1,63}\z/
  @secret_types ~w(env file ssh_key)
  @file_secret_types ~w(file ssh_key)
  @secret_pipeline_scope_regex ~r/\A[A-Za-z0-9._-]{1,128}\z/
  @secret_branch_scope_regex ~r/\A[A-Za-z0-9._\/*-]{1,128}\z/
  @max_scope_items 64

  @reserved_secret_names ~w(
    PATH
    HOME
    USER
    SHELL
    PWD
    TMPDIR
    IFS
    ENV
    BASH_ENV
    DATABASE_URL
    PGPASSWORD
    HTTP_PROXY
    HTTPS_PROXY
    ALL_PROXY
    NO_PROXY
  )

  @reserved_secret_prefixes ~w(
    LD_
    DYLD_
    GIT_
    WALLY_
    MIX_
    ERL_
    ELIXIR_
    AEGIS_
    SSH_
    DOCKER_
    CONTAINER_
    CONTAINERS_
    PODMAN_
    HTTP_PROXY
    HTTPS_PROXY
    ALL_PROXY
    NO_PROXY
    SSL_
    CURL_
  )

  @blocked_ssrf_hosts ~w(
    localhost
    metadata.google.internal
    metadata.goog
    metadata
    instance-data
  )

  @notification_kinds ~w(webhook discord slack)
  @notification_events ~w(job.failed job.waiting_approval job.succeeded)
  @default_notification_events ~w(job.failed job.waiting_approval)
  @salus_internal_ports 8460..8463
  @notification_url_aad "notification:url:v1"
  @notification_secret_aad "notification:secret:v1"
  @iam_secret_aad_prefix "iam:client_secret:v1|"

  # --- Public API ---

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  def providers, do: @ordered_providers

  def store_path do
    Application.get_env(:wally_west, :integrations_store_path, "tmp/wally-integrations.dets")
  end

  def reset, do: GenServer.call(__MODULE__, :reset)
  def wipe_memory, do: GenServer.call(__MODULE__, :wipe_memory)
  def reload, do: GenServer.call(__MODULE__, :reload)
  def rekey, do: GenServer.call(__MODULE__, :rekey)

  def reload_cache_from_storage do
    if Process.whereis(__MODULE__) && Process.whereis(__MODULE__) != self() do
      GenServer.call(__MODULE__, :reload_cache_from_storage)
    else
      :ok
    end
  end

  def dets_healthy? do
    if WallyWest.Storage.postgres?() do
      WallyWest.Storage.Postgres.healthy?()
    else
      not dets_enabled?() or dets_open?()
    end
  end

  def snapshot(dest_path) when is_binary(dest_path) and dest_path != "" do
    cond do
      WallyWest.Storage.postgres?() ->
        :disabled

      Process.whereis(__MODULE__) != nil ->
        GenServer.call(__MODULE__, {:snapshot, dest_path})

      true ->
        if dets_enabled?(), do: {:error, :store_not_open}, else: :disabled
    end
  end

  def snapshot(_), do: {:error, :invalid_path}

  def encryption_mode do
    GenServer.call(__MODULE__, :encryption_mode)
  end

  def admin_auth_mode(env \\ System.get_env()) when is_map(env) do
    WallyWest.Auth.Salus.auth_mode(env)
  end

  defp pack_env_for_call(env) when is_map(env) do
    if env == System.get_env(), do: :system_env, else: {:custom_env, env}
  end

  defp unpack_env_from_call(:system_env), do: System.get_env()
  defp unpack_env_from_call({:custom_env, env}) when is_map(env), do: env
  defp unpack_env_from_call(env) when is_map(env), do: env

  def list_integrations(env \\ System.get_env()) when is_map(env) do
    GenServer.call(__MODULE__, {:list_integrations, pack_env_for_call(env)})
  end

  def get_integration(provider, env \\ System.get_env()) when is_map(env) do
    if provider in @ordered_providers do
      GenServer.call(__MODULE__, {:get_integration, provider, pack_env_for_call(env)})
    else
      {:error, :invalid_provider}
    end
  end

  def put_integration(provider, attrs, env \\ System.get_env())

  def put_integration(provider, attrs, env)
      when provider in @ordered_providers and is_map(attrs) and is_map(env) do
    with :ok <- prevalidate_base_url_attr(attrs) do
      GenServer.call(__MODULE__, {:put_integration, provider, attrs, pack_env_for_call(env)})
    end
  end

  def put_integration(provider, _attrs, _env) when provider not in @ordered_providers do
    {:error, :invalid_provider}
  end

  def put_integration(_provider, _attrs, _env) do
    {:error, :invalid_source}
  end

  defp prevalidate_base_url_attr(attrs) when is_map(attrs) do
    case Map.get(attrs, "base_url") do
      val when is_binary(val) ->
        raw = String.trim(val)

        if raw == "" or truthy?(Map.get(attrs, "clear_base_url")) do
          :ok
        else
          case validate_base_url(raw, check_dns?: true) do
            {:ok, _} -> :ok
            {:error, _} = err -> err
          end
        end

      _ ->
        :ok
    end
  end

  def delete_integration(provider, env \\ System.get_env())

  def delete_integration(provider, env)
      when provider in @ordered_providers and is_map(env) do
    GenServer.call(__MODULE__, {:delete_integration, provider, pack_env_for_call(env)})
  end

  def delete_integration(_provider, _env), do: {:error, :invalid_provider}

  def resolve_scm_credentials(provider, env \\ System.get_env())

  def resolve_scm_credentials(provider, env)
      when provider in @ordered_providers and is_map(env) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:resolve_scm_credentials, provider, pack_env_for_call(env)})
    else
      env_only_scm_credentials(provider, env)
    end
  end

  def resolve_scm_credentials(_provider, _env), do: :open

  def resolve_webhook_secret(provider, env \\ System.get_env()) when is_map(env) do
    if provider in @ordered_providers and Process.whereis(__MODULE__) != nil do
      GenServer.call(__MODULE__, {:resolve_webhook_secret, provider, pack_env_for_call(env)})
    else
      env_only_webhook_secret(provider, env)
    end
  end

  def test_connection(provider, attrs, env \\ System.get_env())

  def test_connection(provider, _attrs, _env) when provider not in @ordered_providers do
    {:error, :invalid_provider}
  end

  def test_connection(provider, attrs, env) when is_map(attrs) and is_map(env) do
    raw_repo = Map.get(attrs, "repo")

    repo =
      if is_binary(raw_repo) do
        raw_repo |> String.trim() |> String.replace_suffix(".git", "")
      else
        ""
      end

    if not WallyWest.Scm.ref_ok?(repo, "main") do
      {:error, :invalid_source}
    else
      case resolve_scm_credentials(provider, env) do
        :open ->
          {:error, :connector_not_configured}

        {:ok, base_url, token} ->
          run_ls_remote(provider, repo, base_url, token)
      end
    end
  end

  def test_connection(_provider, _attrs, _env), do: {:error, :invalid_source}

  def list_refs(provider, repo, env \\ System.get_env())

  def list_refs(provider, _repo, _env) when provider not in @ordered_providers do
    {:error, :invalid_provider}
  end

  def list_refs(provider, repo, env) when is_binary(repo) and is_map(env) do
    repo =
      repo
      |> String.trim()
      |> String.replace_suffix(".git", "")

    if not WallyWest.Scm.ref_ok?(repo, "main") do
      {:error, :invalid_source}
    else
      case resolve_scm_credentials(provider, env) do
        :open ->
          {:error, :connector_not_configured}

        {:ok, base_url, token} ->
          run_ls_remote_refs(provider, repo, base_url, token)
      end
    end
  end

  def list_refs(_provider, _repo, _env), do: {:error, :invalid_source}

  def list_secrets(env \\ System.get_env()) when is_map(env) do
    list_workspace_secrets("default", env)
  end

  def list_workspace_secrets(workspace_id, env \\ System.get_env())
      when is_binary(workspace_id) and is_map(env) do
    ws = WallyWest.Workspaces.normalize_workspace_id(workspace_id)
    GenServer.call(__MODULE__, {:list_secrets, ws, pack_env_for_call(env)})
  end

  def put_secret(name, value, scope \\ %{}) do
    attrs = if is_map(scope) and not is_struct(scope), do: scope, else: %{}
    raw_ws = Map.get(attrs, "workspace_id", Map.get(attrs, :workspace_id, "default"))
    put_workspace_secret(raw_ws, name, value, attrs)
  end

  def put_workspace_secret(workspace_id, name, value, scope \\ %{}) do
    attrs = if is_map(scope) and not is_struct(scope), do: scope, else: %{}

    with {:ok, ws} <- WallyWest.Workspaces.validate_workspace_id(workspace_id),
         {:ok, clean_val} <- normalize_secret_value(value),
         {:ok, norm_scope} <- normalize_secret_scope(attrs),
         {:ok, requested_type} <- parse_requested_secret_type(attrs),
         {:ok, known_hosts} <- parse_known_hosts_attr(attrs) do
      GenServer.call(
        __MODULE__,
        {:put_secret, ws, name, clean_val, norm_scope, requested_type, known_hosts}
      )
    end
  end

  def delete_secret(name) do
    with {:ok, meta} <- delete_workspace_secret("default", name) do
      {:ok, Map.delete(meta, "workspace_id")}
    end
  end

  def delete_workspace_secret(workspace_id, name) do
    with {:ok, ws} <- WallyWest.Workspaces.validate_workspace_id(workspace_id),
         {:ok, clean_name} <- normalize_secret_name_format(name) do
      GenServer.call(__MODULE__, {:delete_secret, ws, clean_name})
    end
  end

  def secret_pairs(env \\ System.get_env()) when is_map(env) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:secret_pairs, pack_env_for_call(env)})
    else
      env_secret_map(env) |> Map.to_list()
    end
  end

  def secret_pairs_for(context, env \\ System.get_env())
      when is_map(context) and is_map(env) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:secret_pairs_for, context, pack_env_for_call(env)})
    else
      env_secret_map(env) |> Map.to_list()
    end
  end

  def secret_records_for(context, env \\ System.get_env())
      when is_map(context) and is_map(env) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:secret_records_for, context, pack_env_for_call(env)})
    else
      env_secret_records(env)
    end
  end

  def resolve_global_env_secret(raw_name, env \\ System.get_env())

  def resolve_global_env_secret(raw_name, env)
      when is_binary(raw_name) and is_map(env) do
    case normalize_secret_name(raw_name, "env") do
      {:ok, clean_name} ->
        if Process.whereis(__MODULE__) do
          GenServer.call(
            __MODULE__,
            {:resolve_global_env_secret, clean_name, pack_env_for_call(env)}
          )
        else
          case Map.get(env_secret_map(env), clean_name) do
            val when is_binary(val) and val != "" -> {:ok, val}
            _ -> {:error, :invalid_extension_secret}
          end
        end

      {:error, _} ->
        {:error, :invalid_extension_secret}
    end
  end

  def resolve_global_env_secret(_, _), do: {:error, :invalid_extension_secret}

  def notification_configured? do
    if Process.whereis(__MODULE__) do
      Map.get(get_notification_meta(), "configured", false) == true
    else
      false
    end
  end

  def get_notification_meta do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, :get_notification_meta)
    else
      empty_notification_meta()
    end
  end

  def resolve_notification_config do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, :resolve_notification_config)
    else
      :unconfigured
    end
  end

  def put_notification(attrs) when is_map(attrs) and not is_struct(attrs) do
    GenServer.call(__MODULE__, {:put_notification, attrs})
  end

  def put_notification(_), do: {:error, :invalid_notification_config}

  def delete_notification do
    GenServer.call(__MODULE__, :delete_notification)
  end

  # --- IAM Plugável ({:iam, :primary}) & System UI ({:system, :ui_config}) ---

  def normalize_iam_provider(raw) when is_binary(raw) do
    case raw |> String.trim() |> String.downcase() do
      "salus" -> {:ok, "salus"}
      p when p in ["oidc", "generic_oidc"] -> {:ok, "oidc"}
      p when p in ["none", "local_bearer"] -> {:ok, "none"}
      _ -> {:error, :invalid_iam_provider}
    end
  end

  def normalize_iam_provider(_), do: {:error, :invalid_iam_provider}

  def validate_iam_url(url) when is_binary(url) do
    trimmed = String.trim(url)

    cond do
      trimmed == "" ->
        {:error, :invalid_base_url}

      String.match?(trimmed, ~r/[\s\x00-\x1f\x7f]/) ->
        {:error, :invalid_base_url}

      true ->
        case URI.parse(trimmed) do
          %URI{
            scheme: scheme,
            host: host,
            port: port,
            userinfo: nil,
            query: nil,
            fragment: nil
          }
          when scheme in ["http", "https"] and is_binary(host) and host != "" and
                 (is_nil(port) or (is_integer(port) and port >= 1 and port <= 65_535)) ->
            if iam_ssrf_blocked_host?(host) do
              {:error, :ssrf_blocked_host}
            else
              {:ok, String.trim_trailing(trimmed, "/")}
            end

          _ ->
            {:error, :invalid_base_url}
        end
    end
  end

  def validate_iam_url(_), do: {:error, :invalid_base_url}

  def resolve_iam_config(env \\ System.get_env()) when is_map(env) do
    case Process.whereis(__MODULE__) do
      pid when is_pid(pid) and pid != self() ->
        GenServer.call(__MODULE__, {:resolve_iam_config, pack_env_for_call(env)})

      _ ->
        :env_or_none
    end
  end

  def get_iam_meta(env \\ System.get_env()) when is_map(env) do
    case Process.whereis(__MODULE__) do
      pid when is_pid(pid) and pid != self() ->
        GenServer.call(__MODULE__, {:get_iam_meta, pack_env_for_call(env)})

      _ ->
        build_fallback_iam_meta(env)
    end
  end

  def put_iam(attrs, env \\ System.get_env())

  def put_iam(attrs, env) when is_map(attrs) and not is_struct(attrs) and is_map(env) do
    packed = pack_env_for_call(env)

    with {:ok, candidate} <- GenServer.call(__MODULE__, {:prepare_iam_put, attrs, packed}),
         :ok <- maybe_preflight_iam(candidate, env),
         {:ok, meta} <- GenServer.call(__MODULE__, {:commit_iam_put, candidate, packed}) do
      _ = WallyWest.Auth.Provider.reset_all_caches()
      {:ok, meta}
    end
  end

  def put_iam(_attrs, _env), do: {:error, :invalid_iam_provider}

  def delete_iam(env \\ System.get_env()) when is_map(env) do
    res = GenServer.call(__MODULE__, {:delete_iam, pack_env_for_call(env)})
    _ = WallyWest.Auth.Provider.reset_all_caches()
    res
  end

  def test_iam(attrs \\ %{}, env \\ System.get_env())

  def test_iam(attrs, env) when is_map(attrs) and not is_struct(attrs) and is_map(env) do
    has_draft_keys? =
      Enum.any?(
        ["provider", :provider, "issuer_url", :issuer_url, "jwks_url", :jwks_url],
        &Map.has_key?(attrs, &1)
      )

    if not has_draft_keys? do
      {:ok, WallyWest.Auth.Provider.check_connectivity(env: env, force?: true)}
    else
      packed = pack_env_for_call(env)

      with {:ok, draft_cfg} <- GenServer.call(__MODULE__, {:build_draft_iam_cfg, attrs, packed}) do
        {:ok, WallyWest.Auth.Provider.check_connectivity(cfg: draft_cfg, env: env, force?: true)}
      end
    end
  end

  def test_iam(_, _), do: {:error, :invalid_iam_provider}

  def put_system_ui_override(frontend_enabled, cookie_auth_enabled)
      when is_boolean(frontend_enabled) and is_boolean(cookie_auth_enabled) do
    GenServer.call(__MODULE__, {:put_system_ui_override, frontend_enabled, cookie_auth_enabled})
  end

  def clear_system_ui_override do
    GenServer.call(__MODULE__, :clear_system_ui_override)
  end

  def put_system_storage_override(
        tiered_enabled,
        cold_archive_enabled,
        default_pipeline_keep_runs
      )
      when is_boolean(tiered_enabled) and is_boolean(cold_archive_enabled) and
             is_integer(default_pipeline_keep_runs) and default_pipeline_keep_runs >= 1 and
             default_pipeline_keep_runs <= 200 do
    GenServer.call(
      __MODULE__,
      {:put_system_storage_override, tiered_enabled, cold_archive_enabled,
       default_pipeline_keep_runs}
    )
  end

  def clear_system_storage_override do
    GenServer.call(__MODULE__, :clear_system_storage_override)
  end

  def put_system_mcp_override(mode) when mode in ["full", "author_only", "read_only"] do
    GenServer.call(__MODULE__, {:put_system_mcp_override, mode})
  end

  def put_system_mcp_override(attrs) when is_map(attrs) and not is_struct(attrs) do
    mode = Map.get(attrs, "mode") || Map.get(attrs, :mode)

    if mode in ["full", "author_only", "read_only"] do
      GenServer.call(__MODULE__, {:put_system_mcp_override, mode})
    else
      {:error, :invalid_mcp_mode}
    end
  end

  def put_system_mcp_override(_), do: {:error, :invalid_mcp_mode}

  def get_system_mcp_override do
    WallyWest.Mcp.cached_override()
  end

  def clear_system_mcp_override do
    GenServer.call(__MODULE__, :clear_system_mcp_override)
  end

  def url_origin_changed?(old_url, next_url), do: origin_changed?(old_url, next_url)

  def validate_extension_url(url) when is_binary(url) do
    with {:ok, parsed} <- parse_extension_url_syntax(url) do
      if extension_ssrf_blocked_host?(parsed.raw_host, parsed.allow_loopback?) do
        {:error, :ssrf_blocked_host}
      else
        {:ok, parsed.clean_url}
      end
    end
  end

  def validate_extension_url(_), do: {:error, :invalid_base_url}

  def resolve_pinned_extension_url(url), do: resolve_pinned_extension_url(url, [])

  def resolve_pinned_extension_url(url, []) when is_binary(url) do
    with {:ok, parsed} <- parse_extension_url_syntax(url),
         {:ok, ip_tuple, is_ip_literal?} <-
           pin_safe_extension_ip(parsed.host, parsed.allow_loopback?, 2_000) do
      ip_str = ip_tuple |> :inet.ntoa() |> List.to_string()
      ip_host = if tuple_size(ip_tuple) == 8, do: "[#{ip_str}]", else: ip_str
      req_path = if is_binary(parsed.path) and parsed.path != "", do: parsed.path, else: "/"

      path_query =
        if is_binary(parsed.query) and parsed.query != "" do
          "#{req_path}?#{parsed.query}"
        else
          req_path
        end

      host_for_hdr =
        if String.contains?(parsed.host, ":") do
          "[#{parsed.host}]"
        else
          parsed.host
        end

      host_header =
        if parsed.eff_port == URI.default_port(parsed.scheme) do
          host_for_hdr
        else
          "#{host_for_hdr}:#{parsed.eff_port}"
        end

      {:ok,
       %{
         pinned_url: "#{parsed.scheme}://#{ip_host}:#{parsed.eff_port}#{path_query}",
         scheme: parsed.scheme,
         host: parsed.host,
         host_header: host_header,
         is_ip_literal?: is_ip_literal?
       }}
    end
  end

  def resolve_pinned_extension_url(url, opts) when is_binary(url) and is_list(opts) do
    allow_private? = Keyword.get(opts, :allow_private, false) == true
    allow_loopback? = Keyword.get(opts, :allow_loopback, false) == true
    deny_ports = Keyword.get(opts, :deny_ports, [])
    deny_local_listeners? = Keyword.get(opts, :deny_local_listeners, false) == true
    allow_list = Keyword.get(opts, :allow_list, [])
    require_https_public? = Keyword.get(opts, :require_https_public, false) == true
    strict_syntax? = Keyword.get(opts, :strict_syntax, false) == true
    timeout_ms = Keyword.get(opts, :timeout_ms, 2_000)

    resolver =
      Keyword.get(opts, :resolver) ||
        Application.get_env(:wally_west, :plugin_dns_resolver)

    parse_res =
      if strict_syntax? do
        parse_canonical_plugin_url(url)
      else
        parse_extension_url_syntax(url)
      end

    with {:ok, parsed} <- parse_res,
         :ok <- check_plugin_denied_ports(parsed.eff_port, deny_ports),
         {:ok, ips, is_ip_literal?} <-
           resolve_plugin_ips(parsed.host, allow_loopback?, timeout_ms, resolver),
         :ok <-
           validate_plugin_ip_set(
             ips,
             parsed.host,
             parsed.eff_port,
             allow_private: allow_private?,
             allow_loopback: allow_loopback?,
             deny_local_listeners: deny_local_listeners?,
             allow_list: allow_list
           ),
         all_priv_or_lo? = Enum.all?(ips, &plugin_private_or_loopback_ip?/1),
         :ok <- check_https_requirement(parsed.scheme, all_priv_or_lo?, require_https_public?) do
      ip_tuple = hd(ips)
      ip_str = ip_tuple |> :inet.ntoa() |> List.to_string()
      ip_strings = Enum.map(ips, fn ip -> ip |> :inet.ntoa() |> List.to_string() end)
      ip_host = if tuple_size(ip_tuple) == 8, do: "[#{ip_str}]", else: ip_str
      req_path = if is_binary(parsed.path) and parsed.path != "", do: parsed.path, else: "/"

      path_query =
        if is_binary(parsed.query) and parsed.query != "" do
          "#{req_path}?#{parsed.query}"
        else
          req_path
        end

      host_for_hdr =
        if String.contains?(parsed.host, ":") do
          "[#{parsed.host}]"
        else
          parsed.host
        end

      host_header =
        if parsed.eff_port == URI.default_port(parsed.scheme) do
          host_for_hdr
        else
          "#{host_for_hdr}:#{parsed.eff_port}"
        end

      {:ok,
       %{
         pinned_url: "#{parsed.scheme}://#{ip_host}:#{parsed.eff_port}#{path_query}",
         scheme: parsed.scheme,
         host: parsed.host,
         port: parsed.eff_port,
         ip_tuple: ip_tuple,
         ips: ips,
         ip_strings: ip_strings,
         host_header: host_header,
         is_ip_literal?: is_ip_literal?,
         all_private_or_loopback?: all_priv_or_lo?
       }}
    end
  end

  def resolve_pinned_extension_url(_, _), do: {:error, :invalid_base_url}

  @doc """
  Parser canônico para `backend.url` de plugins (ADR-119 §2.1(8), E-02, T-06).
  Rejeita `\\`, `%`, `?`, `#`, segmento `.`/`..`/vazio, host não-ASCII, ponto final,
  IPv4 não canônico (octal/hex/decimal) e userinfo.
  """
  def parse_canonical_plugin_url(url) when is_binary(url) do
    trimmed = String.trim(url)

    cond do
      trimmed == "" or byte_size(trimmed) > 256 ->
        {:error, :invalid_base_url}

      String.match?(trimmed, ~r/[\s\x00-\x1f\x7f\\#?%]/) ->
        {:error, :invalid_base_url}

      not ascii_only?(trimmed) ->
        {:error, :invalid_base_url}

      true ->
        case URI.parse(trimmed) do
          %URI{
            scheme: scheme,
            host: raw_host,
            port: port,
            path: path,
            query: nil,
            userinfo: nil,
            fragment: nil
          }
          when scheme in ["http", "https"] and is_binary(raw_host) and raw_host != "" and
                 (is_nil(port) or (is_integer(port) and port >= 1 and port <= 65_535)) ->
            norm_scheme = String.downcase(scheme)
            eff_port = port || URI.default_port(norm_scheme)

            cond do
              String.ends_with?(raw_host, ".") ->
                {:error, :invalid_base_url}

              String.contains?(raw_host, "@") ->
                {:error, :invalid_base_url}

              not valid_canonical_plugin_path?(path) ->
                {:error, :invalid_base_url}

              true ->
                host =
                  raw_host
                  |> String.downcase()
                  |> String.trim_leading("[")
                  |> String.trim_trailing("]")

                cond do
                  host == "" ->
                    {:error, :invalid_base_url}

                  not String.contains?(host, ":") and non_canonical_ipv4_notation?(host) ->
                    {:error, :backend_url_blocked}

                  eff_port in @salus_internal_ports ->
                    {:error, :backend_url_blocked}

                  true ->
                    norm_path = normalize_canonical_path(path)
                    host_out = if String.contains?(host, ":"), do: "[#{host}]", else: host

                    port_out =
                      if eff_port == URI.default_port(norm_scheme), do: "", else: ":#{eff_port}"

                    canonical = "#{norm_scheme}://#{host_out}#{port_out}#{norm_path}"

                    {:ok,
                     %{
                       clean_url: canonical,
                       canonical_url: canonical,
                       scheme: norm_scheme,
                       raw_host: raw_host,
                       host: host,
                       eff_port: eff_port,
                       path: norm_path,
                       query: nil,
                       allow_loopback?: false
                     }}
                end
            end

          _ ->
            {:error, :invalid_base_url}
        end
    end
  end

  def parse_canonical_plugin_url(_), do: {:error, :invalid_base_url}

  @doc """
  Validador puro de IPs para o gateway/health/webhooks de plugins (E-02, T-04).
  `allow_private: true` libera SOMENTE RFC 1918 (`10/8`, `172.16/12`, `192.168/16`)
  e ULA `fc00::/7` exceto `fd00:ec2::/32`.
  """
  def plugin_blocked_ip?(ip_tuple, opts \\ [])

  def plugin_blocked_ip?({0, 0, 0, 0, 0, 0xFFFF, hi, lo}, opts) do
    a = Bitwise.bsr(hi, 8)
    b = Bitwise.band(hi, 0xFF)
    c = Bitwise.bsr(lo, 8)
    d = Bitwise.band(lo, 0xFF)
    plugin_blocked_ip?({a, b, c, d}, opts)
  end

  # Loopback IPv4/IPv6
  def plugin_blocked_ip?({127, _, _, _}, opts),
    do: Keyword.get(opts, :allow_loopback, false) != true

  def plugin_blocked_ip?({0, 0, 0, 0, 0, 0, 0, 1}, opts),
    do: Keyword.get(opts, :allow_loopback, false) != true

  # Sempre bloqueados IPv4 (independente de qualquer flag)
  def plugin_blocked_ip?({0, _, _, _}, _opts), do: true
  def plugin_blocked_ip?({100, b, _, _}, _opts) when b >= 64 and b <= 127, do: true
  def plugin_blocked_ip?({169, 254, _, _}, _opts), do: true
  def plugin_blocked_ip?({168, 63, 129, 16}, _opts), do: true
  def plugin_blocked_ip?({192, 0, 0, _}, _opts), do: true
  def plugin_blocked_ip?({192, 88, 99, _}, _opts), do: true
  def plugin_blocked_ip?({198, b, _, _}, _opts) when b in [18, 19], do: true
  def plugin_blocked_ip?({a, _, _, _}, _opts) when a >= 224, do: true

  # RFC 1918 privados — permitidos apenas com allow_private: true
  def plugin_blocked_ip?({10, _, _, _}, opts),
    do: Keyword.get(opts, :allow_private, false) != true

  def plugin_blocked_ip?({172, b, _, _}, opts) when b >= 16 and b <= 31,
    do: Keyword.get(opts, :allow_private, false) != true

  def plugin_blocked_ip?({192, 168, _, _}, opts),
    do: Keyword.get(opts, :allow_private, false) != true

  # Qualquer outro IPv4 público (test-net também bloqueado por blocked_ip?)
  def plugin_blocked_ip?({192, 0, 2, _}, _opts), do: true
  def plugin_blocked_ip?({198, 51, 100, _}, _opts), do: true
  def plugin_blocked_ip?({203, 0, 113, _}, _opts), do: true
  def plugin_blocked_ip?({_, _, _, _}, _opts), do: false

  # Sempre bloqueados IPv6 (independente de qualquer flag)
  # :: e ::/96 (IPv4-compatible, exceto ::1 já tratado acima)
  def plugin_blocked_ip?({0, 0, 0, 0, 0, 0, _, _}, _opts), do: true
  # AWS IPv6 metadata fd00:ec2::/32
  def plugin_blocked_ip?({0xFD00, 0x0EC2, _, _, _, _, _, _}, _opts), do: true
  # NAT64 64:ff9b::/96 e 64:ff9b:1::/48
  def plugin_blocked_ip?({0x0064, 0xFF9B, 0, 0, 0, 0, _, _}, _opts), do: true
  def plugin_blocked_ip?({0x0064, 0xFF9B, 1, _, _, _, _, _}, _opts), do: true
  # 6to4 2002::/16
  def plugin_blocked_ip?({0x2002, _, _, _, _, _, _, _}, _opts), do: true
  # Teredo 2001:0000::/32
  def plugin_blocked_ip?({0x2001, 0x0000, _, _, _, _, _, _}, _opts), do: true
  # Link-local fe80::/10 e multicast ff00::/8
  def plugin_blocked_ip?({w1, _, _, _, _, _, _, _}, _opts)
      when Bitwise.band(w1, 0xFFC0) == 0xFE80 or Bitwise.band(w1, 0xFF00) == 0xFF00,
      do: true

  # ULA fc00::/7 (exceto fd00:ec2::/32 já bloqueado acima) — permitido apenas com allow_private: true
  def plugin_blocked_ip?({w1, _, _, _, _, _, _, _}, opts)
      when Bitwise.band(w1, 0xFE00) == 0xFC00,
      do: Keyword.get(opts, :allow_private, false) != true

  def plugin_blocked_ip?({_, _, _, _, _, _, _, _}, _opts), do: false
  def plugin_blocked_ip?(_, _opts), do: true

  defp plugin_private_or_loopback_ip?({0, 0, 0, 0, 0, 0xFFFF, hi, lo}) do
    plugin_private_or_loopback_ip?({
      Bitwise.bsr(hi, 8),
      Bitwise.band(hi, 0xFF),
      Bitwise.bsr(lo, 8),
      Bitwise.band(lo, 0xFF)
    })
  end

  defp plugin_private_or_loopback_ip?({127, _, _, _}), do: true
  defp plugin_private_or_loopback_ip?({10, _, _, _}), do: true
  defp plugin_private_or_loopback_ip?({172, b, _, _}) when b >= 16 and b <= 31, do: true
  defp plugin_private_or_loopback_ip?({192, 168, _, _}), do: true
  defp plugin_private_or_loopback_ip?({0, 0, 0, 0, 0, 0, 0, 1}), do: true

  defp plugin_private_or_loopback_ip?({w1, w2, _, _, _, _, _, _})
       when Bitwise.band(w1, 0xFE00) == 0xFC00 and not (w1 == 0xFD00 and w2 == 0x0EC2),
       do: true

  defp plugin_private_or_loopback_ip?(_), do: false

  defp check_plugin_denied_ports(port, deny_ports) do
    if port in @salus_internal_ports or port in deny_ports do
      {:error, :backend_url_blocked}
    else
      :ok
    end
  end

  defp check_https_requirement("https", _all_priv?, _req?), do: :ok
  defp check_https_requirement("http", _all_priv?, false), do: :ok
  defp check_https_requirement("http", true, true), do: :ok
  defp check_https_requirement("http", false, true), do: {:error, :https_required}

  defp resolve_plugin_ips(host, allow_loopback?, timeout_ms, resolver) do
    cond do
      host == "" ->
        {:error, :backend_url_blocked}

      host in ["metadata.google.internal", "metadata.goog", "metadata", "instance-data"] ->
        {:error, :backend_url_blocked}

      (host == "localhost" or String.ends_with?(host, ".localhost")) and not allow_loopback? ->
        {:error, :backend_url_blocked}

      not String.contains?(host, ":") and non_canonical_ipv4_notation?(host) ->
        {:error, :backend_url_blocked}

      true ->
        case :inet.parse_address(String.to_charlist(host)) do
          {:ok, ip_tuple} ->
            {:ok, [ip_tuple], true}

          {:error, _} ->
            localhost_name? = host == "localhost" or String.ends_with?(host, ".localhost")

            ips =
              cond do
                is_function(resolver, 1) ->
                  case resolver.(host) do
                    {:ok, list} when is_list(list) -> list
                    _ -> []
                  end

                true ->
                  case resolve_ssrf_host_ips(host, timeout_ms) do
                    [] when allow_loopback? and localhost_name? -> [{127, 0, 0, 1}]
                    list -> list
                  end
              end

            if ips == [] do
              {:error, :plugin_backend_unreachable}
            else
              {:ok, Enum.uniq(ips), false}
            end
        end
    end
  end

  defp validate_plugin_ip_set(ips, host, port, opts) do
    allow_private? = Keyword.get(opts, :allow_private, false)
    allow_loopback? = Keyword.get(opts, :allow_loopback, false)
    deny_local_listeners? = Keyword.get(opts, :deny_local_listeners, false)
    allow_list = Keyword.get(opts, :allow_list, [])

    local_ips = if deny_local_listeners?, do: local_interface_ips(), else: MapSet.new()
    listen_ports = if deny_local_listeners?, do: wally_listen_ports(), else: []

    cond do
      Enum.any?(
        ips,
        &plugin_blocked_ip?(&1, allow_private: allow_private?, allow_loopback: allow_loopback?)
      ) ->
        {:error, :backend_url_blocked}

      deny_local_listeners? and port in listen_ports and
          Enum.any?(ips, &MapSet.member?(local_ips, &1)) ->
        {:error, :backend_url_blocked}

      allow_list != [] and
          not Enum.all?(ips, &plugin_allowlist_match?(host, &1, port, allow_list)) ->
        {:error, :backend_url_blocked}

      true ->
        :ok
    end
  end

  defp local_interface_ips do
    case :inet.getifaddrs() do
      {:ok, ifaddrs} ->
        ifaddrs
        |> Enum.flat_map(fn {_name, opts} ->
          for {:addr, ip} <- opts, do: ip
        end)
        |> MapSet.new()

      _ ->
        MapSet.new()
    end
  end

  defp wally_listen_ports do
    http_port = Application.get_env(:wally_west, :http_port, 8390)
    Enum.uniq([http_port])
  end

  defp plugin_allowlist_match?(host, ip_tuple, port, entries) do
    Enum.any?(entries, fn entry ->
      case parse_allow_entry(entry) do
        {:cidr, net_ip, prefix, entry_port} ->
          (is_nil(entry_port) or entry_port == port) and ip_in_cidr?(ip_tuple, net_ip, prefix)

        {:host, allowed_host, entry_port} ->
          (is_nil(entry_port) or entry_port == port) and String.downcase(allowed_host) == host

        :invalid ->
          false
      end
    end)
  end

  defp parse_allow_entry(raw) when is_binary(raw) do
    trimmed = String.trim(raw)

    {target, entry_port} =
      cond do
        String.starts_with?(trimmed, "[") ->
          case String.split(trimmed, "]", parts: 2) do
            ["[" <> inside, ":" <> p_str] ->
              case Integer.parse(p_str) do
                {p, ""} when p >= 1 and p <= 65_535 -> {inside, p}
                _ -> {:invalid, nil}
              end

            ["[" <> inside, ""] ->
              {inside, nil}

            _ ->
              {:invalid, nil}
          end

        String.contains?(trimmed, "/") ->
          case String.split(trimmed, ":", parts: 2) do
            [cidr, p_str] ->
              if String.contains?(cidr, "/") do
                case Integer.parse(p_str) do
                  {p, ""} when p >= 1 and p <= 65_535 -> {cidr, p}
                  _ -> {:invalid, nil}
                end
              else
                {trimmed, nil}
              end

            [cidr] ->
              {cidr, nil}
          end

        true ->
          case String.split(trimmed, ":", parts: 2) do
            [h, p_str] ->
              case Integer.parse(p_str) do
                {p, ""} when p >= 1 and p <= 65_535 -> {h, p}
                _ -> {:invalid, nil}
              end

            [h] ->
              {h, nil}
          end
      end

    cond do
      target == :invalid or target == "" ->
        :invalid

      String.contains?(target, "/") ->
        case String.split(target, "/", parts: 2) do
          [ip_str, pref_str] ->
            with {:ok, net_ip} <- :inet.parse_address(String.to_charlist(ip_str)),
                 {pref, ""} <- Integer.parse(pref_str),
                 max_bits = if(tuple_size(net_ip) == 4, do: 32, else: 128),
                 true <- pref >= 0 and pref <= max_bits do
              {:cidr, net_ip, pref, entry_port}
            else
              _ -> :invalid
            end

          _ ->
            :invalid
        end

      true ->
        case :inet.parse_address(String.to_charlist(target)) do
          {:ok, net_ip} ->
            max_bits = if tuple_size(net_ip) == 4, do: 32, else: 128
            {:cidr, net_ip, max_bits, entry_port}

          {:error, _} ->
            {:host, target, entry_port}
        end
    end
  end

  defp parse_allow_entry(_), do: :invalid

  defp ip_in_cidr?(ip, net, prefix) when tuple_size(ip) == tuple_size(net) do
    bits = if tuple_size(ip) == 4, do: 32, else: 128
    ip_int = ip_to_int(ip)
    net_int = ip_to_int(net)

    if prefix == 0 do
      true
    else
      shift = bits - prefix
      Bitwise.bsr(ip_int, shift) == Bitwise.bsr(net_int, shift)
    end
  end

  defp ip_in_cidr?(_, _, _), do: false

  defp ip_to_int({a, b, c, d}) do
    Bitwise.bsl(a, 24) + Bitwise.bsl(b, 16) + Bitwise.bsl(c, 8) + d
  end

  defp ip_to_int({w1, w2, w3, w4, w5, w6, w7, w8}) do
    Bitwise.bsl(w1, 112) + Bitwise.bsl(w2, 96) + Bitwise.bsl(w3, 80) + Bitwise.bsl(w4, 64) +
      Bitwise.bsl(w5, 48) + Bitwise.bsl(w6, 32) + Bitwise.bsl(w7, 16) + w8
  end

  defp ascii_only?(bin) do
    bin
    |> :binary.bin_to_list()
    |> Enum.all?(&(&1 >= 0x20 and &1 <= 0x7E))
  end

  defp valid_canonical_plugin_path?(nil), do: true
  defp valid_canonical_plugin_path?(""), do: true
  defp valid_canonical_plugin_path?("/"), do: true

  defp valid_canonical_plugin_path?(path) when is_binary(path) do
    if String.starts_with?(path, "/") do
      trimmed = String.trim_trailing(path, "/")
      segments = trimmed |> String.trim_leading("/") |> String.split("/")

      length(segments) <= 8 and
        Enum.all?(segments, fn seg ->
          seg != "" and seg not in [".", ".."] and
            Regex.match?(~r/\A[A-Za-z0-9_-][A-Za-z0-9._-]*\z/, seg)
        end)
    else
      false
    end
  end

  defp normalize_canonical_path(nil), do: ""
  defp normalize_canonical_path(""), do: ""
  defp normalize_canonical_path("/"), do: ""
  defp normalize_canonical_path(path), do: String.trim_trailing(path, "/")

  defp parse_extension_url_syntax(url) when is_binary(url) do
    trimmed = String.trim(url)

    cond do
      trimmed == "" ->
        {:error, :invalid_base_url}

      String.match?(trimmed, ~r/[\s\x00-\x1f\x7f]/) ->
        {:error, :invalid_base_url}

      true ->
        case URI.parse(trimmed) do
          %URI{
            scheme: scheme,
            host: raw_host,
            port: port,
            path: path,
            query: query,
            userinfo: nil,
            fragment: nil
          }
          when scheme in ["http", "https"] and is_binary(raw_host) and raw_host != "" and
                 (is_nil(port) or (is_integer(port) and port >= 1 and port <= 65_535)) ->
            norm_scheme = String.downcase(scheme)
            eff_port = port || URI.default_port(norm_scheme)

            host =
              raw_host
              |> String.downcase()
              |> String.trim_leading("[")
              |> String.trim_trailing("]")
              |> String.trim_trailing(".")

            allow_loopback? =
              Application.get_env(:wally_west, :allow_loopback_extensions, false) == true

            if eff_port in @salus_internal_ports do
              {:error, :ssrf_blocked_host}
            else
              {:ok,
               %{
                 clean_url: trimmed,
                 scheme: norm_scheme,
                 raw_host: raw_host,
                 host: host,
                 eff_port: eff_port,
                 path: path,
                 query: query,
                 allow_loopback?: allow_loopback?
               }}
            end

          _ ->
            {:error, :invalid_base_url}
        end
    end
  end

  defp pin_safe_extension_ip(host, allow_loopback?, timeout_ms) do
    cond do
      host == "" ->
        {:error, :ssrf_blocked_host}

      host in ["metadata.google.internal", "metadata.goog", "metadata", "instance-data"] ->
        {:error, :ssrf_blocked_host}

      (host == "localhost" or String.ends_with?(host, ".localhost")) and not allow_loopback? ->
        {:error, :ssrf_blocked_host}

      not String.contains?(host, ":") and non_canonical_ipv4_notation?(host) ->
        {:error, :ssrf_blocked_host}

      true ->
        case :inet.parse_address(String.to_charlist(host)) do
          {:ok, ip_tuple} ->
            if extension_blocked_ip?(ip_tuple, allow_loopback?) do
              {:error, :ssrf_blocked_host}
            else
              {:ok, ip_tuple, true}
            end

          {:error, _} ->
            localhost_name? = host == "localhost" or String.ends_with?(host, ".localhost")

            ips =
              case resolve_ssrf_host_ips(host, timeout_ms) do
                [] when allow_loopback? and localhost_name? ->
                  [{127, 0, 0, 1}]

                list ->
                  list
              end

            cond do
              ips == [] ->
                {:error, :extension_upstream_unreachable}

              Enum.any?(ips, &extension_blocked_ip?(&1, allow_loopback?)) ->
                {:error, :ssrf_blocked_host}

              true ->
                {:ok, hd(ips), false}
            end
        end
    end
  end

  def validate_notification_url(url) when is_binary(url) do
    trimmed = String.trim(url)

    cond do
      trimmed == "" ->
        {:error, :invalid_base_url}

      String.match?(trimmed, ~r/[\s\x00-\x1f\x7f]/) ->
        {:error, :invalid_base_url}

      true ->
        case URI.parse(trimmed) do
          %URI{
            scheme: scheme,
            host: host,
            port: port,
            userinfo: nil,
            fragment: nil
          }
          when scheme in ["http", "https"] and is_binary(host) and host != "" and
                 (is_nil(port) or (is_integer(port) and port >= 1 and port <= 65_535)) ->
            eff_port = port || URI.default_port(scheme)

            allow_loopback? =
              Application.get_env(:wally_west, :allow_loopback_notifications, false) == true

            if eff_port in @salus_internal_ports or
                 notification_ssrf_blocked_host?(host, allow_loopback?) do
              {:error, :ssrf_blocked_host}
            else
              {:ok, trimmed}
            end

          _ ->
            {:error, :invalid_base_url}
        end
    end
  end

  def validate_notification_url(_), do: {:error, :invalid_base_url}

  def normalize_secret_scope(nil), do: {:ok, %{pipelines: [], branches: []}}

  def normalize_secret_scope(scope) when is_map(scope) and not is_struct(scope) do
    raw_pipelines = Map.get(scope, "pipelines", Map.get(scope, :pipelines, []))
    raw_branches = Map.get(scope, "branches", Map.get(scope, :branches, []))

    with {:ok, pipelines} <-
           validate_scope_list(raw_pipelines, @secret_pipeline_scope_regex, false),
         {:ok, branches} <- validate_scope_list(raw_branches, @secret_branch_scope_regex, true) do
      {:ok, %{pipelines: pipelines, branches: branches}}
    end
  end

  def normalize_secret_scope(_), do: {:error, :invalid_secret_scope}

  defp validate_scope_list(nil, _regex, _forbid_dotdot?), do: {:ok, []}

  defp validate_scope_list(items, regex, forbid_dotdot?)
       when is_list(items) and length(items) <= @max_scope_items do
    Enum.reduce_while(items, {:ok, []}, fn item, {:ok, acc} ->
      if is_binary(item) do
        trimmed = String.trim(item)

        valid? =
          trimmed != "" and
            Regex.match?(regex, trimmed) and
            (not forbid_dotdot? or not String.contains?(trimmed, ".."))

        if valid? do
          {:cont, {:ok, acc ++ [trimmed]}}
        else
          {:halt, {:error, :invalid_secret_scope}}
        end
      else
        {:halt, {:error, :invalid_secret_scope}}
      end
    end)
    |> case do
      {:ok, clean} -> {:ok, Enum.uniq(clean)}
      {:error, _} = err -> err
    end
  end

  defp validate_scope_list(_, _regex, _forbid_dotdot?), do: {:error, :invalid_secret_scope}

  # --- Validators & Crypto Helpers ---

  def valid_secret_name?(name) do
    match?({:ok, _}, normalize_secret_name(name))
  end

  @doc """
  Nome reservado de variável de ambiente/segredo (`PATH`, prefixos `WALLY_`, `SSH_`, etc.).
  Usado pelo contrato de parâmetros tipados da pipeline.
  """
  def reserved_env_name?(name) when is_binary(name) do
    reserved_secret_name?(String.trim(name), "env")
  end

  def reserved_env_name?(_), do: false

  def validate_secret_name(name) do
    case normalize_secret_name(name) do
      {:ok, _} -> :ok
      {:error, _} = err -> err
    end
  end

  def normalize_secret_name(name), do: normalize_secret_name(name, "env")

  def normalize_secret_name(name, type) when is_binary(name) do
    with {:ok, trimmed} <- normalize_secret_name_format(name),
         {:ok, clean_type} <- normalize_secret_type(type) do
      if reserved_secret_name?(trimmed, clean_type) do
        {:error, :reserved_secret_name}
      else
        {:ok, trimmed}
      end
    end
  end

  def normalize_secret_name(_, _), do: {:error, :invalid_secret_name}

  def normalize_secret_name_format(name) when is_binary(name) do
    trimmed = String.trim(name)

    if Regex.match?(@secret_name_regex, trimmed) do
      {:ok, trimmed}
    else
      {:error, :invalid_secret_name}
    end
  end

  def normalize_secret_name_format(_), do: {:error, :invalid_secret_name}

  def normalize_secret_type(nil), do: {:ok, "env"}
  def normalize_secret_type(""), do: {:ok, "env"}

  def normalize_secret_type(type) when is_binary(type) do
    cleaned = type |> String.trim() |> String.downcase()

    if cleaned in @secret_types do
      {:ok, cleaned}
    else
      {:error, :invalid_secret_type}
    end
  end

  def normalize_secret_type(_), do: {:error, :invalid_secret_type}

  def secret_types, do: @secret_types

  def validate_base_url(url, opts \\ [])

  def validate_base_url(url, opts) when is_binary(url) and is_list(opts) do
    trimmed = String.trim(url)
    check_dns? = Keyword.get(opts, :check_dns?, true)

    cond do
      trimmed == "" ->
        {:error, :invalid_base_url}

      String.match?(trimmed, ~r/[\s\x00-\x1f\x7f]/) ->
        {:error, :invalid_base_url}

      true ->
        case URI.parse(trimmed) do
          %URI{
            scheme: scheme,
            host: host,
            port: port,
            userinfo: nil,
            query: nil,
            fragment: nil
          }
          when scheme in ["http", "https"] and is_binary(host) and host != "" and
                 (is_nil(port) or (is_integer(port) and port >= 1 and port <= 65_535)) ->
            if ssrf_blocked_host?(host, check_dns?) do
              {:error, :ssrf_blocked_host}
            else
              {:ok, String.trim_trailing(trimmed, "/")}
            end

          _ ->
            {:error, :invalid_base_url}
        end
    end
  end

  def validate_base_url(_, _opts), do: {:error, :invalid_base_url}

  def hkdf_sha256(ikm, salt, info, length \\ 32)
      when is_binary(ikm) and is_binary(salt) and is_binary(info) and is_integer(length) and
             length > 0 and length <= 8160 do
    effective_salt = if byte_size(salt) == 0, do: :binary.copy(<<0>>, 32), else: salt
    prk = :crypto.mac(:hmac, :sha256, effective_salt, ikm)
    blocks = div(length + 31, 32)

    {okm, _last} =
      Enum.reduce(1..blocks, {<<>>, <<>>}, fn counter, {acc, prev} ->
        next = :crypto.mac(:hmac, :sha256, prk, <<prev::binary, info::binary, counter::8>>)
        {<<acc::binary, next::binary>>, next}
      end)

    binary_part(okm, 0, length)
  end

  def sha256_prefix(value) when is_binary(value) do
    :crypto.hash(:sha256, value)
    |> Base.encode16(case: :lower)
    |> binary_part(0, 8)
  end

  @doc """
  Cifra uma string arbitrária em formato JSON-serializável (`aes_256_gcm_v1`)
  reusando o keyring `WALLY_MASTER_KEY` / dev fallback + HKDF-SHA256 com AAD explícito.
  Deriva a chave de forma stateless (sem `GenServer.call`) para evitar deadlocks no boot.
  """
  def encrypt_json_envelope(plaintext, aad) when is_binary(plaintext) and is_binary(aad) do
    key32 = stateless_active_key32()
    %{iv: iv, ct: ct, tag: tag} = encrypt_envelope(key32, plaintext, aad)

    %{
      "$enc" => @json_envelope_alg,
      "iv" => Base.encode64(iv),
      "ct" => Base.encode64(ct),
      "tag" => Base.encode64(tag)
    }
  end

  @doc """
  Decifra um envelope JSON-serializável (`%{"$enc" => "aes_256_gcm_v1", ...}`) usando
  a chave ativa com fallback automático em `WALLY_MASTER_KEY_PREVIOUS`.
  Retorna `{:ok, plaintext}` ou `:error`.
  """
  def decrypt_json_envelope(
        %{"$enc" => @json_envelope_alg, "iv" => iv_b64, "ct" => ct_b64, "tag" => tag_b64},
        aad
      )
      when is_binary(iv_b64) and is_binary(ct_b64) and is_binary(tag_b64) and is_binary(aad) do
    with {:ok, iv} <- Base.decode64(iv_b64),
         12 <- byte_size(iv),
         {:ok, ct} <- Base.decode64(ct_b64),
         {:ok, tag} <- Base.decode64(tag_b64),
         16 <- byte_size(tag) do
      envelope = %{v: 1, alg: "AES-256-GCM", iv: iv, ct: ct, tag: tag}
      decrypt_envelope(stateless_active_key32(), envelope, aad)
    else
      _ -> :error
    end
  end

  def decrypt_json_envelope(_, _), do: :error

  @doc """
  Retorna `true` quando o valor representa um envelope JSON cifrado (`aes_256_gcm_v1`).
  """
  def encrypted_json_envelope?(%{"$enc" => @json_envelope_alg}), do: true
  def encrypted_json_envelope?(_), do: false

  def default_base_url("github"), do: "https://github.com"
  def default_base_url("bitbucket"), do: "https://bitbucket.org"
  def default_base_url("gitlab"), do: nil
  def default_base_url("azuredevops"), do: nil
  def default_base_url(_), do: nil

  # --- GenServer Callbacks ---

  @impl true
  def init(:ok) do
    Process.flag(:trap_exit, true)

    if WallyWest.Storage.postgres?() do
      table = :ets.new(:wally_west_integrations_ets, [:set, :private])
      volatile_key = :crypto.strong_rand_bytes(32)
      load_postgres_into(table)
      sync_system_ui_cache(table)
      sync_system_storage_cache(table)
      sync_system_mcp_cache(table)
      {:ok, %{table: table, volatile_key: volatile_key}}
    else
      case open_dets() do
        {:error, reason} ->
          {:stop, {:dets_open_failed, @dets_table, reason}}

        status when status in [:ok, :disabled] ->
          table = :ets.new(:wally_west_integrations_ets, [:set, :private])
          volatile_key = :crypto.strong_rand_bytes(32)
          load_dets_into(table)
          sync_system_ui_cache(table)
          sync_system_storage_cache(table)
          sync_system_mcp_cache(table)
          {:ok, %{table: table, volatile_key: volatile_key}}
      end
    end
  end

  @impl true
  def terminate(_reason, _state) do
    if not WallyWest.Storage.postgres?() and dets_open?(), do: :dets.close(@dets_table)
    :ok
  end

  @impl true
  def handle_call(:reset, _from, state) do
    if WallyWest.Storage.postgres?() do
      clear_postgres_vault(state.table)
      :ets.delete_all_objects(state.table)
      broadcast_vault_invalidation(:all)
    else
      :ets.delete_all_objects(state.table)
      clear_dets()
    end

    sync_system_ui_cache(state.table)
    sync_system_storage_cache(state.table)
    sync_system_mcp_cache(state.table)
    _ = WallyWest.Auth.Provider.reset_all_caches()
    {:reply, :ok, %{state | volatile_key: :crypto.strong_rand_bytes(32)}}
  end

  @impl true
  def handle_call(:wipe_memory, _from, state) do
    :ets.delete_all_objects(state.table)
    sync_system_ui_cache(state.table)
    sync_system_storage_cache(state.table)
    sync_system_mcp_cache(state.table)
    _ = WallyWest.Auth.Provider.reset_all_caches()
    {:reply, :ok, state}
  end

  @impl true
  def handle_call(:reload, _from, state) do
    do_reload_storage(state)
  end

  @impl true
  def handle_call(:reload_cache_from_storage, _from, state) do
    do_reload_storage(state)
  end

  def handle_call({:snapshot, dest_path}, _from, state) do
    reply =
      cond do
        WallyWest.Storage.postgres?() or not dets_enabled?() ->
          :disabled

        dets_open?() ->
          _ = :dets.sync(@dets_table)

          with :ok <- File.mkdir_p(Path.dirname(dest_path)) do
            tmp = "#{dest_path}.snap.tmp.#{System.unique_integer([:positive])}"

            try do
              File.cp!(store_path(), tmp)
              File.chmod!(tmp, 0o600)
              File.rename!(tmp, dest_path)
              {:ok, dest_path}
            rescue
              error ->
                _ = File.rm_rf(tmp)
                {:error, Exception.message(error)}
            end
          end

        true ->
          {:error, :store_not_open}
      end

    {:reply, reply, state}
  end

  def handle_call(:rekey, _from, state) do
    {mode, primary_key} = active_keyring(state)

    if mode == "aes_256_gcm_volatile_ram" do
      {:reply, {:error, :master_key_not_configured}, state}
    else
      rows = :ets.tab2list(state.table)

      case reencrypt_all_rows(rows, primary_key) do
        {:ok, next_rows, rekeyed_records, rekeyed_envelopes} ->
          Enum.each(next_rows, &:ets.insert(state.table, &1))

          persist_res =
            if WallyWest.Storage.postgres?() do
              persist_postgres_rows(next_rows)
            else
              persist_dets(state.table, mode)
            end

          case persist_res do
            :ok ->
              _ = WallyWest.Auth.Provider.reset_all_caches()

              {:reply,
               {:ok,
                %{
                  "status" => "ok",
                  "encryption_mode" => mode,
                  "rekeyed_records" => rekeyed_records,
                  "rekeyed_envelopes" => rekeyed_envelopes
                }}, state}

            {:error, reason} ->
              {:reply, {:error, reason}, state}
          end

        {:error, :rekey_decrypt_failed} ->
          {:reply, {:error, :rekey_decrypt_failed}, state}
      end
    end
  end

  def handle_call(:encryption_mode, _from, state) do
    {mode, _key} = active_keyring(state)
    {:reply, mode, state}
  end

  def handle_call({:list_integrations, raw_env}, _from, state) do
    env = unpack_env_from_call(raw_env)
    {mode, key} = active_keyring(state)

    items =
      Enum.map(@ordered_providers, fn provider ->
        build_provider_meta(state.table, key, provider, env)
      end)

    payload = %{
      "encryption_mode" => mode,
      "admin_auth_mode" => admin_auth_mode_from_table(state.table, key, env),
      "data" => items
    }

    {:reply, payload, state}
  end

  def handle_call({:get_integration, provider, raw_env}, _from, state) do
    env = unpack_env_from_call(raw_env)
    {_mode, key} = active_keyring(state)
    {:reply, {:ok, build_provider_meta(state.table, key, provider, env)}, state}
  end

  def handle_call({:put_integration, provider, attrs, raw_env}, _from, state) do
    env = unpack_env_from_call(raw_env)
    {mode, key} = active_keyring(state)
    existing = lookup_scm(state.table, provider)
    current_meta = build_provider_meta(state.table, key, provider, env)

    with {:ok, next_ui_base_url} <- parse_base_url_attr(attrs, existing.base_url),
         {:ok, new_token, clear_token?} <-
           parse_optional_secret_attr(attrs, "token", "clear_token"),
         {:ok, new_wh, clear_wh?} <-
           parse_optional_secret_attr(attrs, "webhook_secret", "clear_webhook_secret"),
         :ok <-
           enforce_rekey_guard(
             provider,
             current_meta,
             next_ui_base_url,
             new_token,
             clear_token?,
             env
           ) do
      next_token_env =
        cond do
          is_binary(new_token) ->
            encrypt_envelope(key, new_token, token_aad(provider))

          clear_token? ->
            nil

          true ->
            keep_valid_envelope(key, existing.token_env, token_aad(provider))
        end

      next_webhook_env =
        cond do
          is_binary(new_wh) ->
            encrypt_envelope(key, new_wh, webhook_aad(provider))

          clear_wh? ->
            nil

          true ->
            keep_valid_envelope(key, existing.webhook_env, webhook_aad(provider))
        end

      record = %{
        provider: provider,
        base_url: next_ui_base_url,
        token_env: next_token_env,
        webhook_env: next_webhook_env,
        updated_at: DateTime.utc_now()
      }

      persist_vault_put(state.table, mode, {:scm, provider}, record)

      {:reply, {:ok, build_provider_meta(state.table, key, provider, env)}, state}
    else
      {:error, _} = err ->
        {:reply, err, state}
    end
  end

  def handle_call({:delete_integration, provider, raw_env}, _from, state) do
    env = unpack_env_from_call(raw_env)
    {mode, key} = active_keyring(state)
    persist_vault_delete(state.table, mode, {:scm, provider})
    {:reply, {:ok, build_provider_meta(state.table, key, provider, env)}, state}
  end

  def handle_call({:resolve_scm_credentials, provider, raw_env}, _from, state) do
    env = unpack_env_from_call(raw_env)
    {_mode, key} = active_keyring(state)
    {:reply, resolve_scm_with_table(state.table, key, provider, env), state}
  end

  def handle_call({:resolve_webhook_secret, provider, raw_env}, _from, state) do
    env = unpack_env_from_call(raw_env)
    {_mode, key} = active_keyring(state)
    {:reply, resolve_webhook_with_table(state.table, key, provider, env), state}
  end

  def handle_call({:list_secrets, ws, raw_env}, _from, state) do
    env = unpack_env_from_call(raw_env)
    {_mode, key} = active_keyring(state)
    env_map = if ws == "default", do: env_secret_map(env), else: %{}
    ui_records = decrypted_workspace_ui_secrets(state.table, key, ws)
    ui_names = MapSet.new(Map.keys(ui_records))

    ui_items =
      Enum.map(ui_records, fn {name, rec} ->
        %{
          "name" => name,
          "workspace_id" => ws,
          "source" => "ui",
          "type" => rec.type,
          "known_hosts_configured" => is_binary(rec.known_hosts) and rec.known_hosts != "",
          "sha256_prefix" => sha256_prefix(rec.value),
          "pipelines" => rec.pipelines,
          "branches" => rec.branches,
          "updated_at" => rec.updated_at
        }
      end)

    env_items =
      env_map
      |> Enum.reject(fn {name, _val} -> MapSet.member?(ui_names, name) end)
      |> Enum.map(fn {name, value} ->
        %{
          "name" => name,
          "workspace_id" => "default",
          "source" => "env",
          "type" => "env",
          "known_hosts_configured" => false,
          "sha256_prefix" => sha256_prefix(value),
          "pipelines" => [],
          "branches" => [],
          "updated_at" => nil
        }
      end)

    sorted = Enum.sort_by(ui_items ++ env_items, & &1["name"])
    {:reply, sorted, state}
  end

  def handle_call(
        {:put_secret, ws, raw_name, value, %{pipelines: pipelines, branches: branches},
         requested_type, known_hosts_attr},
        _from,
        state
      ) do
    {mode, key} = active_keyring(state)
    existing = lookup_workspace_ui_secret(state.table, key, ws, raw_name)

    type_result =
      case requested_type do
        :keep ->
          {:ok, existing_type(existing)}

        type when is_binary(type) ->
          {:ok, type}
      end

    with {:ok, type} <- type_result,
         {:ok, name} <- normalize_secret_name(raw_name, type),
         {:ok, known_hosts} <-
           resolve_known_hosts_for_put(type, known_hosts_attr, existing) do
      now = DateTime.utc_now()
      suffix = WallyWest.Workspaces.scoped_aad_suffix(ws)
      aad = secret_aad_v3(name, type, pipelines, branches) <> suffix
      envelope = encrypt_envelope(key, value, aad)

      known_hosts_env =
        if type == "ssh_key" and is_binary(known_hosts) and known_hosts != "" do
          encrypt_envelope(key, known_hosts, known_hosts_aad(name) <> suffix)
        else
          nil
        end

      record = %{
        name: name,
        workspace_id: ws,
        value_env: envelope,
        known_hosts_env: known_hosts_env,
        scope_v: 3,
        type: type,
        pipelines: pipelines,
        branches: branches,
        updated_at: now
      }

      vault_key = if ws == "default", do: {:secret, name}, else: {:ws_secret, ws, name}
      persist_vault_put(state.table, mode, vault_key, record)

      meta = %{
        "name" => name,
        "workspace_id" => ws,
        "source" => "ui",
        "type" => type,
        "known_hosts_configured" => is_binary(known_hosts) and known_hosts != "",
        "sha256_prefix" => sha256_prefix(value),
        "pipelines" => pipelines,
        "branches" => branches,
        "updated_at" => now
      }

      {:reply, {:ok, meta}, state}
    else
      {:error, _} = err ->
        {:reply, err, state}
    end
  end

  def handle_call({:delete_secret, ws, name}, _from, state) do
    {mode, _key} = active_keyring(state)
    vault_key = if ws == "default", do: {:secret, name}, else: {:ws_secret, ws, name}
    persist_vault_delete(state.table, mode, vault_key)
    {:reply, {:ok, %{"deleted" => true, "name" => name, "workspace_id" => ws}}, state}
  end

  def handle_call({:secret_pairs, raw_env}, _from, state) do
    env = unpack_env_from_call(raw_env)
    {_mode, key} = active_keyring(state)
    env_map = env_secret_map(env)

    ui_map =
      decrypted_ui_secrets(state.table, key)
      |> Map.new(fn {name, %{value: val}} -> {name, val} end)

    merged = Map.merge(env_map, ui_map) |> Map.to_list()
    {:reply, merged, state}
  end

  def handle_call({:secret_pairs_for, context, raw_env}, _from, state) do
    env = unpack_env_from_call(raw_env)
    {_mode, key} = active_keyring(state)

    ws =
      WallyWest.Workspaces.normalize_workspace_id(
        Map.get(context, :workspace_id) || Map.get(context, "workspace_id")
      )

    ui_records = decrypted_workspace_ui_secrets(state.table, key, ws)
    base_env = if ws == "default", do: env_secret_map(env), else: %{}
    env_without_ui = Map.drop(base_env, Map.keys(ui_records))

    matching_ui =
      ui_records
      |> Enum.filter(fn {_name, rec} -> scope_matches?(rec, context) end)
      |> Map.new(fn {name, %{value: val}} -> {name, val} end)

    merged = Map.merge(env_without_ui, matching_ui) |> Map.to_list()
    {:reply, merged, state}
  end

  def handle_call({:secret_records_for, context, raw_env}, _from, state) do
    env = unpack_env_from_call(raw_env)
    {_mode, key} = active_keyring(state)

    ws =
      WallyWest.Workspaces.normalize_workspace_id(
        Map.get(context, :workspace_id) || Map.get(context, "workspace_id")
      )

    ui_records = decrypted_workspace_ui_secrets(state.table, key, ws)
    base_env = if ws == "default", do: env_secret_map(env), else: %{}
    env_without_ui = Map.drop(base_env, Map.keys(ui_records))

    matching_ui =
      ui_records
      |> Enum.filter(fn {_name, rec} -> scope_matches?(rec, context) end)
      |> Enum.map(fn {name, rec} ->
        %{
          name: name,
          value: rec.value,
          type: rec.type,
          known_hosts: rec.known_hosts
        }
      end)

    env_records =
      Enum.map(env_without_ui, fn {name, value} ->
        %{name: name, value: value, type: "env", known_hosts: nil}
      end)

    {:reply, matching_ui ++ env_records, state}
  end

  def handle_call({:resolve_global_env_secret, clean_name, raw_env}, _from, state) do
    env = unpack_env_from_call(raw_env)
    {_mode, key} = active_keyring(state)
    ui_records = decrypted_ui_secrets(state.table, key)

    reply =
      case Map.get(ui_records, clean_name) do
        %{type: "env", pipelines: [], branches: [], value: val}
        when is_binary(val) and val != "" ->
          {:ok, val}

        %{} ->
          {:error, :invalid_extension_secret}

        nil ->
          case Map.get(env_secret_map(env), clean_name) do
            val when is_binary(val) and val != "" -> {:ok, val}
            _ -> {:error, :invalid_extension_secret}
          end
      end

    {:reply, reply, state}
  end

  def handle_call(:get_notification_meta, _from, state) do
    {_mode, key} = active_keyring(state)
    {:reply, build_notification_meta(state.table, key), state}
  end

  def handle_call(:resolve_notification_config, _from, state) do
    {_mode, key} = active_keyring(state)
    {:reply, resolve_notification_with_table(state.table, key), state}
  end

  def handle_call({:put_notification, attrs}, _from, state) do
    {mode, key} = active_keyring(state)
    existing = lookup_notification(state.table)

    existing_url =
      case decrypt_envelope(key, existing.url_env, @notification_url_aad) do
        {:ok, u} when u != "" -> u
        _ -> nil
      end

    existing_secret =
      case decrypt_envelope(key, existing.secret_env, @notification_secret_aad) do
        {:ok, s} when s != "" -> s
        _ -> nil
      end

    with {:ok, clean_url} <- parse_notification_url_attr(attrs, existing_url),
         {:ok, clean_kind} <- parse_notification_kind_attr(attrs, existing.kind),
         {:ok, clean_events} <- parse_notification_events_attr(attrs, existing.events),
         {:ok, clean_enabled} <-
           parse_notification_enabled_attr(attrs, existing.enabled, is_binary(existing_url)),
         {:ok, new_secret, clear_secret?} <- parse_notification_secret_attr(attrs) do
      next_secret_env =
        cond do
          is_binary(new_secret) ->
            encrypt_envelope(key, new_secret, @notification_secret_aad)

          clear_secret? ->
            nil

          is_binary(existing_secret) ->
            encrypt_envelope(key, existing_secret, @notification_secret_aad)

          true ->
            nil
        end

      record = %{
        enabled: clean_enabled,
        kind: clean_kind,
        url_env: encrypt_envelope(key, clean_url, @notification_url_aad),
        secret_env: next_secret_env,
        events: clean_events,
        updated_at: DateTime.utc_now()
      }

      persist_vault_put(state.table, mode, {:notification, "default"}, record)
      {:reply, {:ok, build_notification_meta(state.table, key)}, state}
    else
      {:error, _} = err ->
        {:reply, err, state}
    end
  end

  def handle_call(:delete_notification, _from, state) do
    {mode, key} = active_keyring(state)
    persist_vault_delete(state.table, mode, {:notification, "default"})
    {:reply, {:ok, build_notification_meta(state.table, key)}, state}
  end

  def handle_call({:resolve_iam_config, _env}, _from, state) do
    {_mode, key} = active_keyring(state)

    case lookup_iam_decrypted(state.table, key) do
      nil -> {:reply, :env_or_none, state}
      rec -> {:reply, {:ui, rec}, state}
    end
  end

  def handle_call({:get_iam_meta, raw_env}, _from, state) do
    env = unpack_env_from_call(raw_env)
    {_mode, key} = active_keyring(state)
    {:reply, build_iam_meta(state.table, key, env), state}
  end

  def handle_call({:prepare_iam_put, attrs, _env}, _from, state) do
    {_mode, key} = active_keyring(state)
    existing = lookup_iam_decrypted(state.table, key)
    {:reply, prepare_iam_candidate(attrs, existing), state}
  end

  def handle_call({:commit_iam_put, candidate, raw_env}, _from, state) do
    env = unpack_env_from_call(raw_env)
    {mode, key} = active_keyring(state)

    secret_env =
      if candidate.provider in ["salus", "oidc"] and is_binary(candidate.client_secret) and
           candidate.client_secret != "" do
        aad = iam_secret_aad(candidate.provider, candidate.issuer_url || "")
        encrypt_envelope(key, candidate.client_secret, aad)
      else
        nil
      end

    record = %{
      provider: candidate.provider,
      enabled: candidate.enabled,
      required: candidate.required,
      display_name: candidate.display_name,
      issuer_url: candidate.issuer_url,
      audience: candidate.audience,
      control_plane_audience: candidate.control_plane_audience,
      tenant_slug: candidate.tenant_slug,
      client_id: candidate.client_id,
      client_secret_env: secret_env,
      jwks_url: candidate.jwks_url,
      roles_claim: candidate.roles_claim,
      updated_at: DateTime.utc_now()
    }

    persist_vault_put(state.table, mode, {:iam, :primary}, record)
    {:reply, {:ok, build_iam_meta(state.table, key, env)}, state}
  end

  def handle_call({:delete_iam, raw_env}, _from, state) do
    env = unpack_env_from_call(raw_env)
    {mode, key} = active_keyring(state)
    persist_vault_delete(state.table, mode, {:iam, :primary})
    {:reply, {:ok, build_iam_meta(state.table, key, env)}, state}
  end

  def handle_call({:build_draft_iam_cfg, attrs, raw_env}, _from, state) do
    env = unpack_env_from_call(raw_env)
    {_mode, key} = active_keyring(state)
    existing = lookup_iam_decrypted(state.table, key)
    {:reply, build_draft_iam_cfg_from_attrs(attrs, existing, env), state}
  end

  def handle_call({:put_system_ui_override, frontend_enabled, cookie_auth_enabled}, _from, state) do
    {mode, _key} = active_keyring(state)

    rec = %{
      frontend_enabled: frontend_enabled,
      cookie_auth_enabled: cookie_auth_enabled,
      updated_at: DateTime.utc_now()
    }

    persist_vault_put(state.table, mode, {:system, :ui_config}, rec)
    sync_system_ui_cache(state.table)
    {:reply, {:ok, rec}, state}
  end

  def handle_call(:clear_system_ui_override, _from, state) do
    {mode, _key} = active_keyring(state)
    persist_vault_delete(state.table, mode, {:system, :ui_config})
    sync_system_ui_cache(state.table)
    {:reply, :ok, state}
  end

  def handle_call(
        {:put_system_storage_override, tiered_enabled, cold_archive_enabled,
         default_pipeline_keep_runs},
        _from,
        state
      ) do
    {mode, _key} = active_keyring(state)

    rec = %{
      tiered_enabled: tiered_enabled,
      cold_archive_enabled: cold_archive_enabled,
      default_pipeline_keep_runs: default_pipeline_keep_runs,
      updated_at: DateTime.utc_now()
    }

    persist_vault_put(state.table, mode, {:system, :storage_config}, rec)
    sync_system_storage_cache(state.table)
    {:reply, {:ok, rec}, state}
  end

  def handle_call(:clear_system_storage_override, _from, state) do
    {mode, _key} = active_keyring(state)
    persist_vault_delete(state.table, mode, {:system, :storage_config})
    sync_system_storage_cache(state.table)
    {:reply, :ok, state}
  end

  def handle_call({:put_system_mcp_override, mcp_mode}, _from, state) do
    {mode, _key} = active_keyring(state)

    rec = %{
      mode: mcp_mode,
      updated_at: DateTime.utc_now()
    }

    persist_vault_put(state.table, mode, {:system, :mcp_config}, rec)
    sync_system_mcp_cache(state.table)
    {:reply, {:ok, rec}, state}
  end

  def handle_call(:clear_system_mcp_override, _from, state) do
    {mode, _key} = active_keyring(state)
    persist_vault_delete(state.table, mode, {:system, :mcp_config})
    sync_system_mcp_cache(state.table)
    {:reply, :ok, state}
  end

  # --- Internal Helpers ---

  defp active_keyring(state) do
    case blank(System.get_env("WALLY_MASTER_KEY")) do
      master when is_binary(master) ->
        ikm = parse_master_ikm(master)
        {"aes_256_gcm_master_key", hkdf_sha256(ikm, @hkdf_salt, @hkdf_info, 32)}

      nil ->
        case Application.get_env(:wally_west, :env, :dev) do
          :prod ->
            {"aes_256_gcm_volatile_ram", state.volatile_key}

          env_atom ->
            ikm = :crypto.hash(:sha256, @dev_ikm_seed <> ":" <> Atom.to_string(env_atom))
            {"aes_256_gcm_dev_key", hkdf_sha256(ikm, @hkdf_salt, @hkdf_info, 32)}
        end
    end
  end

  defp stateless_active_key32 do
    case blank(System.get_env("WALLY_MASTER_KEY")) do
      master when is_binary(master) ->
        ikm = parse_master_ikm(master)
        hkdf_sha256(ikm, @hkdf_salt, @hkdf_info, 32)

      nil ->
        case Application.get_env(:wally_west, :env, :dev) do
          :prod ->
            prod_volatile_fallback_key32()

          env_atom ->
            ikm = :crypto.hash(:sha256, @dev_ikm_seed <> ":" <> Atom.to_string(env_atom))
            hkdf_sha256(ikm, @hkdf_salt, @hkdf_info, 32)
        end
    end
  end

  defp prod_volatile_fallback_key32 do
    case :persistent_term.get({__MODULE__, :prod_volatile_fallback_key32}, nil) do
      key when is_binary(key) and byte_size(key) == 32 ->
        key

      _ ->
        key = :crypto.strong_rand_bytes(32)
        :persistent_term.put({__MODULE__, :prod_volatile_fallback_key32}, key)
        key
    end
  end

  defp parse_master_ikm(raw) do
    cond do
      byte_size(raw) == 64 and match?({:ok, _}, Base.decode16(raw, case: :mixed)) ->
        {:ok, bin} = Base.decode16(raw, case: :mixed)
        bin

      match?({:ok, bin} when byte_size(bin) == 32, Base.decode64(raw, padding: false)) ->
        {:ok, bin} = Base.decode64(raw, padding: false)
        bin

      match?({:ok, bin} when byte_size(bin) == 32, Base.url_decode64(raw, padding: false)) ->
        {:ok, bin} = Base.url_decode64(raw, padding: false)
        bin

      true ->
        :crypto.hash(:sha256, raw)
    end
  end

  defp previous_key32 do
    case blank(System.get_env("WALLY_MASTER_KEY_PREVIOUS")) do
      prev when is_binary(prev) ->
        ikm = parse_master_ikm(prev)
        hkdf_sha256(ikm, @hkdf_salt, @hkdf_info, 32)

      nil ->
        nil
    end
  end

  defp encrypt_envelope(key32, plaintext, aad)
       when is_binary(key32) and byte_size(key32) == 32 and is_binary(plaintext) and
              is_binary(aad) do
    iv = :crypto.strong_rand_bytes(12)

    {ciphertext, tag} =
      :crypto.crypto_one_time_aead(:aes_256_gcm, key32, iv, plaintext, aad, 16, true)

    %{v: 1, alg: "AES-256-GCM", iv: iv, ct: ciphertext, tag: tag}
  end

  defp decrypt_envelope(key32, %{v: 1, iv: iv, ct: ct, tag: tag} = envelope, aad)
       when is_binary(key32) and byte_size(key32) == 32 and is_binary(iv) and byte_size(iv) == 12 and
              is_binary(ct) and is_binary(tag) and byte_size(tag) == 16 and is_binary(aad) do
    case decrypt_envelope_raw(key32, envelope, aad) do
      {:ok, plaintext} ->
        {:ok, plaintext}

      :error ->
        case previous_key32() do
          prev_key when is_binary(prev_key) and byte_size(prev_key) == 32 and prev_key != key32 ->
            decrypt_envelope_raw(prev_key, envelope, aad)

          _ ->
            :error
        end
    end
  end

  defp decrypt_envelope(_key32, _other, _aad), do: :error

  defp decrypt_envelope_raw(key32, %{v: 1, iv: iv, ct: ct, tag: tag}, aad) do
    case :crypto.crypto_one_time_aead(:aes_256_gcm, key32, iv, ct, aad, tag, false) do
      plaintext when is_binary(plaintext) -> {:ok, plaintext}
      :error -> :error
    end
  end

  defp reencrypt_all_rows(rows, primary_key) do
    Enum.reduce_while(rows, {:ok, {[], 0, 0}}, fn row, {:ok, {acc, rec_cnt, env_cnt}} ->
      case reencrypt_row(row, primary_key) do
        {:ok, next_row, 0} ->
          {:cont, {:ok, {[next_row | acc], rec_cnt, env_cnt}}}

        {:ok, next_row, touched_envs} ->
          {:cont, {:ok, {[next_row | acc], rec_cnt + 1, env_cnt + touched_envs}}}

        {:error, :rekey_decrypt_failed} ->
          {:halt, {:error, :rekey_decrypt_failed}}
      end
    end)
    |> case do
      {:ok, {rev_rows, rec_cnt, env_cnt}} -> {:ok, Enum.reverse(rev_rows), rec_cnt, env_cnt}
      error -> error
    end
  end

  defp reencrypt_row({{:scm, provider} = key, rec}, primary_key) when is_map(rec) do
    with {:ok, tok_env, c1} <-
           reencrypt_optional_envelope(primary_key, Map.get(rec, :token_env), token_aad(provider)),
         {:ok, wh_env, c2} <-
           reencrypt_optional_envelope(
             primary_key,
             Map.get(rec, :webhook_env),
             webhook_aad(provider)
           ) do
      {:ok, {key, %{rec | token_env: tok_env, webhook_env: wh_env}}, c1 + c2}
    end
  end

  defp reencrypt_row({{:secret, name} = key, rec}, primary_key) when is_map(rec) do
    case decrypt_secret_record(primary_key, name, Map.get(rec, :value_env), rec) do
      {:ok, plaintext, pipelines, branches, type, _kh} ->
        next_aad = secret_aad_v3(name, type, pipelines, branches)
        next_val_env = encrypt_envelope(primary_key, plaintext, next_aad)

        case reencrypt_optional_envelope(
               primary_key,
               Map.get(rec, :known_hosts_env),
               known_hosts_aad(name)
             ) do
          {:ok, next_kh_env, c_kh} ->
            next_rec =
              rec
              |> Map.put(:value_env, next_val_env)
              |> Map.put(:known_hosts_env, next_kh_env)
              |> Map.put(:scope_v, 3)
              |> Map.put(:type, type)
              |> Map.put(:pipelines, pipelines)
              |> Map.put(:branches, branches)

            {:ok, {key, next_rec}, 1 + c_kh}

          {:error, _} = err ->
            err
        end

      :error ->
        {:error, :rekey_decrypt_failed}
    end
  end

  defp reencrypt_row({{:notification, "default"} = key, rec}, primary_key) when is_map(rec) do
    with {:ok, url_env, c1} <-
           reencrypt_optional_envelope(
             primary_key,
             Map.get(rec, :url_env),
             @notification_url_aad
           ),
         {:ok, sec_env, c2} <-
           reencrypt_optional_envelope(
             primary_key,
             Map.get(rec, :secret_env),
             @notification_secret_aad
           ) do
      {:ok, {key, %{rec | url_env: url_env, secret_env: sec_env}}, c1 + c2}
    end
  end

  defp reencrypt_row({{:iam, :primary} = key, rec}, primary_key) when is_map(rec) do
    provider = Map.get(rec, :provider, "none")
    issuer_url = Map.get(rec, :issuer_url) || ""
    aad = iam_secret_aad(provider, issuer_url)

    case reencrypt_optional_envelope(primary_key, Map.get(rec, :client_secret_env), aad) do
      {:ok, next_sec_env, cnt} ->
        {:ok, {key, Map.put(rec, :client_secret_env, next_sec_env)}, cnt}

      {:error, _} = err ->
        err
    end
  end

  defp reencrypt_row(other_row, _primary_key), do: {:ok, other_row, 0}

  defp reencrypt_optional_envelope(_primary_key, nil, _aad), do: {:ok, nil, 0}

  defp reencrypt_optional_envelope(primary_key, envelope, aad) do
    case decrypt_envelope(primary_key, envelope, aad) do
      {:ok, plaintext} -> {:ok, encrypt_envelope(primary_key, plaintext, aad), 1}
      :error -> {:error, :rekey_decrypt_failed}
    end
  end

  defp keep_valid_envelope(key32, envelope, aad) do
    case decrypt_envelope(key32, envelope, aad) do
      {:ok, plaintext} -> encrypt_envelope(key32, plaintext, aad)
      :error -> nil
    end
  end

  defp token_aad(provider), do: "scm:token:" <> provider
  defp webhook_aad(provider), do: "scm:webhook:" <> provider
  defp secret_aad(name), do: "secret:step:" <> name

  defp secret_aad_v2(name, pipelines, branches) do
    "secret:step:v2:#{name}:p=#{Enum.join(pipelines, ",")}:b=#{Enum.join(branches, ",")}"
  end

  defp secret_aad_v3(name, type, pipelines, branches) do
    "secret:step:v3:#{name}:t=#{type}:p=#{Enum.join(pipelines, ",")}:b=#{Enum.join(branches, ",")}"
  end

  defp known_hosts_aad(name), do: "secret:known_hosts:v1:" <> name

  defp lookup_scm(table, provider) do
    case :ets.lookup(table, {:scm, provider}) do
      [{{:scm, ^provider}, record}] when is_map(record) ->
        record

      _ ->
        %{
          provider: provider,
          base_url: nil,
          token_env: nil,
          webhook_env: nil,
          updated_at: nil
        }
    end
  end

  defp build_provider_meta(table, key32, provider, env) do
    record = lookup_scm(table, provider)
    base_url = effective_base_url(provider, record.base_url, env)

    {token_val, token_source} =
      resolve_token(key32, provider, record.base_url, record.token_env, env)

    {wh_val, wh_source} =
      resolve_webhook_pair(key32, provider, record.base_url, record.webhook_env, env)

    token_configured = is_binary(token_val)
    wh_configured = is_binary(wh_val)
    status = if token_configured and is_binary(base_url), do: "configured", else: "open"

    %{
      "provider" => provider,
      "label" => provider_label(provider),
      "capabilities" => ["checkout", "webhook"],
      "base_url" => base_url,
      "default_base_url" => default_base_url(provider),
      "status" => status,
      "token_configured" => token_configured,
      "token_source" => token_source,
      "token_sha256_prefix" => if(token_configured, do: sha256_prefix(token_val), else: nil),
      "webhook_secret_configured" => wh_configured,
      "webhook_secret_source" => wh_source,
      "webhook_secret_sha256_prefix" => if(wh_configured, do: sha256_prefix(wh_val), else: nil),
      "webhook_headers" => provider_webhook_headers(provider),
      "updated_at" => record.updated_at
    }
  end

  defp resolve_scm_with_table(table, key32, provider, env) do
    record = lookup_scm(table, provider)
    base_url = effective_base_url(provider, record.base_url, env)
    {token_val, _source} = resolve_token(key32, provider, record.base_url, record.token_env, env)

    if is_binary(base_url) and is_binary(token_val) do
      {:ok, base_url, token_val}
    else
      :open
    end
  end

  defp resolve_webhook_with_table(table, key32, provider, env) do
    record = lookup_scm(table, provider)

    {wh_val, _source} =
      resolve_webhook_pair(key32, provider, record.base_url, record.webhook_env, env)

    wh_val
  end

  defp env_only_scm_credentials(provider, env) do
    base_url = effective_base_url(provider, nil, env)
    token_val = blank(Map.get(env, env_token_key(provider)))

    if is_binary(base_url) and is_binary(token_val) do
      {:ok, base_url, token_val}
    else
      :open
    end
  end

  defp env_only_webhook_secret(provider, env) do
    provider_secret =
      if provider in @ordered_providers do
        blank(Map.get(env, env_webhook_key(provider)))
      else
        nil
      end

    provider_secret || blank(Map.get(env, "WALLY_WEBHOOK_SECRET"))
  end

  defp effective_base_url(provider, ui_base_url, env) do
    candidate =
      cond do
        is_binary(ui_base_url) and ui_base_url != "" ->
          ui_base_url

        is_binary(blank(Map.get(env, env_url_key(provider)))) ->
          blank(Map.get(env, env_url_key(provider)))

        true ->
          default_base_url(provider)
      end

    case candidate do
      url when is_binary(url) ->
        case validate_base_url(url, check_dns?: false) do
          {:ok, clean} -> clean
          {:error, _} -> nil
        end

      _ ->
        nil
    end
  end

  defp env_origin_compatible?(provider, ui_base_url, env) do
    if is_nil(ui_base_url) or ui_base_url == "" do
      true
    else
      env_base = effective_base_url(provider, nil, env)
      ui_effective = effective_base_url(provider, ui_base_url, env)
      not origin_changed?(env_base, ui_effective)
    end
  end

  defp resolve_token(key32, provider, ui_base_url, token_env, env) do
    case decrypt_envelope(key32, token_env, token_aad(provider)) do
      {:ok, ui_token} when ui_token != "" ->
        {ui_token, "ui"}

      _ ->
        if env_origin_compatible?(provider, ui_base_url, env) do
          case blank(Map.get(env, env_token_key(provider))) do
            env_token when is_binary(env_token) -> {env_token, "env"}
            nil -> {nil, "none"}
          end
        else
          {nil, "none"}
        end
    end
  end

  defp resolve_webhook_pair(key32, provider, ui_base_url, webhook_env, env) do
    case decrypt_envelope(key32, webhook_env, webhook_aad(provider)) do
      {:ok, ui_secret} when ui_secret != "" ->
        {ui_secret, "ui"}

      _ ->
        if env_origin_compatible?(provider, ui_base_url, env) do
          case env_only_webhook_secret(provider, env) do
            env_secret when is_binary(env_secret) -> {env_secret, "env"}
            nil -> {nil, "none"}
          end
        else
          {nil, "none"}
        end
    end
  end

  defp decrypted_ui_secrets(table, key32) do
    decrypted_workspace_ui_secrets(table, key32, "default")
  end

  defp lookup_workspace_ui_secret(table, key32, "default", raw_name) do
    lookup_ui_secret(table, key32, raw_name)
  end

  defp lookup_workspace_ui_secret(table, key32, ws, raw_name) when is_binary(ws) do
    case normalize_secret_name_format(raw_name) do
      {:ok, clean} -> Map.get(decrypted_workspace_ui_secrets(table, key32, ws), clean)
      _ -> nil
    end
  end

  defp decrypted_workspace_ui_secrets(table, key32, "default") do
    :ets.tab2list(table)
    |> Enum.reduce(%{}, fn
      {{:secret, name}, %{value_env: env_box, updated_at: updated_at} = rec}, acc ->
        with {:ok, ^name} <- normalize_secret_name_format(name),
             {:ok, plaintext, pipelines, branches, type, known_hosts} <-
               decrypt_secret_record(key32, name, env_box, rec),
             {:ok, ^type} <- normalize_secret_type(type),
             {:ok, ^name} <- normalize_secret_name(name, type),
             true <- plaintext != "" do
          Map.put(acc, name, %{
            value: plaintext,
            type: type,
            known_hosts: known_hosts,
            pipelines: pipelines,
            branches: branches,
            updated_at: updated_at
          })
        else
          _ -> acc
        end

      _, acc ->
        acc
    end)
  end

  defp decrypted_workspace_ui_secrets(table, key32, ws) when is_binary(ws) do
    suffix = WallyWest.Workspaces.scoped_aad_suffix(ws)

    :ets.tab2list(table)
    |> Enum.reduce(%{}, fn
      {{:ws_secret, ^ws, name}, %{value_env: env_box, updated_at: updated_at} = rec}, acc ->
        pipelines = Map.get(rec, :pipelines, [])
        branches = Map.get(rec, :branches, [])
        type = Map.get(rec, :type, "env")

        with {:ok, ^name} <- normalize_secret_name_format(name),
             true <- is_list(pipelines) and is_list(branches) and is_binary(type),
             {:ok, plaintext} <-
               decrypt_envelope(
                 key32,
                 env_box,
                 secret_aad_v3(name, type, pipelines, branches) <> suffix
               ),
             {:ok, ^type} <- normalize_secret_type(type),
             {:ok, ^name} <- normalize_secret_name(name, type),
             true <- plaintext != "" do
          kh =
            case {type, Map.get(rec, :known_hosts_env)} do
              {"ssh_key", kh_box} when is_map(kh_box) ->
                case decrypt_envelope(key32, kh_box, known_hosts_aad(name) <> suffix) do
                  {:ok, txt} -> txt
                  _ -> nil
                end

              _ ->
                nil
            end

          Map.put(acc, name, %{
            value: plaintext,
            type: type,
            known_hosts: kh,
            pipelines: pipelines,
            branches: branches,
            updated_at: updated_at
          })
        else
          _ -> acc
        end

      _, acc ->
        acc
    end)
  end

  defp decrypt_secret_record(key32, name, env_box, %{scope_v: 3} = rec) do
    pipelines = Map.get(rec, :pipelines, [])
    branches = Map.get(rec, :branches, [])
    type = Map.get(rec, :type, "env")

    if is_list(pipelines) and is_list(branches) and is_binary(type) do
      aad = secret_aad_v3(name, type, pipelines, branches)

      case decrypt_envelope(key32, env_box, aad) do
        {:ok, plaintext} ->
          {:ok, plaintext, pipelines, branches, type, decrypt_known_hosts(key32, name, rec, type)}

        :error ->
          :error
      end
    else
      :error
    end
  end

  defp decrypt_secret_record(key32, name, env_box, %{scope_v: 2} = rec) do
    pipelines = Map.get(rec, :pipelines, [])
    branches = Map.get(rec, :branches, [])

    if is_list(pipelines) and is_list(branches) do
      aad = secret_aad_v2(name, pipelines, branches)

      case decrypt_envelope(key32, env_box, aad) do
        {:ok, plaintext} -> {:ok, plaintext, pipelines, branches, "env", nil}
        :error -> :error
      end
    else
      :error
    end
  end

  defp decrypt_secret_record(key32, name, env_box, rec) do
    if is_nil(Map.get(rec, :scope_v)) or Map.get(rec, :scope_v) == 1 do
      case decrypt_envelope(key32, env_box, secret_aad(name)) do
        {:ok, plaintext} -> {:ok, plaintext, [], [], "env", nil}
        :error -> :error
      end
    else
      :error
    end
  end

  defp decrypt_known_hosts(key32, name, rec, "ssh_key") do
    case decrypt_envelope(key32, Map.get(rec, :known_hosts_env), known_hosts_aad(name)) do
      {:ok, kh} when is_binary(kh) and kh != "" -> kh
      _ -> nil
    end
  end

  defp decrypt_known_hosts(_key32, _name, _rec, _type), do: nil

  defp scope_matches?(%{pipelines: pipelines, branches: branches}, context) do
    pipeline_ok? =
      case pipelines do
        [] ->
          true

        list when is_list(list) ->
          pid = Map.get(context, :pipeline_id) || Map.get(context, "pipeline_id")
          pname = Map.get(context, :pipeline_name) || Map.get(context, "pipeline_name")

          (is_binary(pid) and pid != "" and pid in list) or
            (is_binary(pname) and pname != "" and pname in list)
      end

    event = Map.get(context, :event) || Map.get(context, "event")

    branch_ok? =
      case branches do
        [] ->
          true

        _list when event == "merge_request" ->
          false

        list when is_list(list) ->
          branch =
            case Map.get(context, :branch) || Map.get(context, "branch") do
              b when is_binary(b) -> String.replace_prefix(String.trim(b), "refs/heads/", "")
              _ -> nil
            end

          is_binary(branch) and branch != "" and
            Enum.any?(list, &branch_pattern_match?(&1, branch))
      end

    pipeline_ok? and branch_ok?
  end

  defp branch_pattern_match?("*", branch) when is_binary(branch) and branch != "", do: true

  defp branch_pattern_match?(pattern, branch)
       when is_binary(pattern) and is_binary(branch) do
    if String.ends_with?(pattern, "*") do
      prefix = String.trim_trailing(pattern, "*")
      prefix != "" and String.starts_with?(branch, prefix)
    else
      pattern == branch
    end
  end

  defp env_secret_map(env) do
    Enum.reduce(env, %{}, fn
      {"WALLY_SECRET_" <> raw_name, value}, acc when is_binary(value) and value != "" ->
        case normalize_secret_name(raw_name) do
          {:ok, clean_name} -> Map.put(acc, clean_name, value)
          {:error, _} -> acc
        end

      _, acc ->
        acc
    end)
  end

  defp env_secret_records(env) do
    env
    |> env_secret_map()
    |> Enum.map(fn {name, value} ->
      %{name: name, value: value, type: "env", known_hosts: nil}
    end)
  end

  defp reserved_secret_name?(name, type) when is_binary(name) and is_binary(type) do
    prefixes =
      if type in @file_secret_types do
        Enum.reject(@reserved_secret_prefixes, &(&1 == "SSH_"))
      else
        @reserved_secret_prefixes
      end

    name in @reserved_secret_names or Enum.any?(prefixes, &String.starts_with?(name, &1))
  end

  defp parse_requested_secret_type(attrs) when is_map(attrs) do
    has_type? = Map.has_key?(attrs, "type") or Map.has_key?(attrs, :type)
    raw = Map.get(attrs, "type", Map.get(attrs, :type))

    cond do
      not has_type? or is_nil(raw) ->
        {:ok, :keep}

      raw == "" ->
        {:ok, :keep}

      true ->
        normalize_secret_type(raw)
    end
  end

  defp parse_known_hosts_attr(attrs) when is_map(attrs) do
    has_kh? = Map.has_key?(attrs, "known_hosts") or Map.has_key?(attrs, :known_hosts)
    raw = Map.get(attrs, "known_hosts", Map.get(attrs, :known_hosts))

    cond do
      not has_kh? ->
        {:ok, :keep}

      is_nil(raw) or raw == "" ->
        {:ok, nil}

      is_binary(raw) ->
        if String.trim(raw) == "" do
          {:ok, nil}
        else
          {:ok, raw}
        end

      true ->
        {:error, :invalid_known_hosts}
    end
  end

  defp lookup_ui_secret(table, key32, raw_name) do
    case normalize_secret_name_format(raw_name) do
      {:ok, name} ->
        decrypted_ui_secrets(table, key32) |> Map.get(name)

      _ ->
        nil
    end
  end

  defp existing_type(%{type: type}) when is_binary(type), do: type
  defp existing_type(_), do: "env"

  defp resolve_known_hosts_for_put(type, known_hosts_attr, existing) do
    cond do
      type != "ssh_key" and known_hosts_attr not in [:keep, nil] ->
        {:error, :invalid_known_hosts}

      type != "ssh_key" ->
        {:ok, nil}

      known_hosts_attr == :keep ->
        {:ok, existing_known_hosts(existing)}

      true ->
        {:ok, known_hosts_attr}
    end
  end

  defp existing_known_hosts(%{known_hosts: kh}) when is_binary(kh), do: kh
  defp existing_known_hosts(_), do: nil

  defp parse_base_url_attr(attrs, current_ui_base_url) do
    cond do
      truthy?(Map.get(attrs, "clear_base_url")) ->
        {:ok, nil}

      not Map.has_key?(attrs, "base_url") ->
        {:ok, current_ui_base_url}

      is_nil(Map.get(attrs, "base_url")) ->
        {:ok, nil}

      is_binary(Map.get(attrs, "base_url")) ->
        raw = String.trim(Map.get(attrs, "base_url"))
        if raw == "", do: {:ok, nil}, else: validate_base_url(raw, check_dns?: false)

      true ->
        {:error, :invalid_base_url}
    end
  end

  defp parse_optional_secret_attr(attrs, key, clear_key) do
    clear? = truthy?(Map.get(attrs, clear_key))

    case Map.fetch(attrs, key) do
      :error ->
        {:ok, nil, clear?}

      {:ok, nil} ->
        {:ok, nil, clear?}

      {:ok, val} when is_binary(val) ->
        trimmed = String.trim(val)
        {:ok, if(trimmed == "", do: nil, else: trimmed), clear?}

      {:ok, _} ->
        {:error, :empty_secret_value}
    end
  end

  defp normalize_secret_value(value) when is_binary(value) do
    if String.trim(value) == "" do
      {:error, :empty_secret_value}
    else
      {:ok, value}
    end
  end

  defp normalize_secret_value(_), do: {:error, :empty_secret_value}

  defp enforce_rekey_guard(
         provider,
         current_meta,
         next_ui_base_url,
         new_token,
         clear_token?,
         env
       ) do
    had_token? = current_meta["token_configured"] == true
    old_effective = current_meta["base_url"]
    next_effective = effective_base_url(provider, next_ui_base_url, env)
    env_has_token? = is_binary(blank(Map.get(env, env_token_key(provider))))
    env_default_effective = effective_base_url(provider, nil, env)

    cond do
      is_binary(new_token) ->
        :ok

      env_has_token? and origin_changed?(env_default_effective, next_effective) ->
        {:error, :token_required_on_url_change}

      had_token? and not clear_token? and origin_changed?(old_effective, next_effective) ->
        {:error, :token_required_on_url_change}

      true ->
        :ok
    end
  end

  defp origin_changed?(nil, nil), do: false
  defp origin_changed?(nil, next) when is_binary(next), do: true
  defp origin_changed?(old, nil) when is_binary(old), do: false

  defp origin_changed?(old, next) when is_binary(old) and is_binary(next) do
    origin_tuple(old) != origin_tuple(next)
  end

  defp origin_tuple(url) do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(url)
    norm_scheme = String.downcase(scheme || "https")
    norm_host = String.downcase(host || "")
    norm_port = port || URI.default_port(norm_scheme)
    {norm_scheme, norm_host, norm_port}
  end

  defp run_ls_remote(provider, repo, base_url, token) do
    case invoke_ls_remote(provider, repo, base_url, token) do
      {:ok, output, latency_ms} when is_binary(output) ->
        count = output |> String.split("\n", trim: true) |> length()
        {:ok, ls_remote_ok_payload(provider, repo, latency_ms, count)}

      {:ok, count, latency_ms} when is_integer(count) and count >= 0 ->
        {:ok, ls_remote_ok_payload(provider, repo, latency_ms, count)}

      {:ok, :empty, latency_ms} ->
        {:ok, ls_remote_ok_payload(provider, repo, latency_ms, 0)}

      {:error, payload} ->
        {:conn_failed, payload}
    end
  end

  defp run_ls_remote_refs(provider, repo, base_url, token) do
    case invoke_ls_remote(provider, repo, base_url, token) do
      {:ok, output, latency_ms} when is_binary(output) ->
        branches = parse_head_branches(output)
        {:ok, ls_remote_refs_payload(provider, repo, latency_ms, branches)}

      {:ok, count, latency_ms} when is_integer(count) and count >= 0 ->
        {:ok, ls_remote_refs_payload(provider, repo, latency_ms, ["main"], count)}

      {:ok, :empty, latency_ms} ->
        {:ok, ls_remote_refs_payload(provider, repo, latency_ms, ["main"], 0)}

      {:error, payload} ->
        {:conn_failed, payload}
    end
  end

  defp invoke_ls_remote(provider, repo, base_url, token) do
    url = WallyWest.Scm.clone_url(provider, base_url, repo)
    git_env = WallyWest.Scm.git_env(provider, token, url)
    args = ["ls-remote", "--heads", url]
    started_ms = System.monotonic_time(:millisecond)

    raw_result =
      case Application.get_env(:wally_west, :ls_remote_fun) do
        fun when is_function(fun, 1) ->
          fun.(%{
            provider: provider,
            repo: repo,
            url: url,
            args: args,
            git_env: git_env,
            timeout_seconds: 10
          })

        fun when is_function(fun, 2) ->
          fun.(args, git_env)

        fun when is_function(fun, 3) ->
          fun.(args, git_env, 10)

        _ ->
          WallyWest.Scm.git_exec(args, git_env, 10)
      end

    latency_ms = max(System.monotonic_time(:millisecond) - started_ms, 0)

    case raw_result do
      {:ok, output} when is_binary(output) ->
        {:ok, output, latency_ms}

      {:ok, count} when is_integer(count) and count >= 0 ->
        {:ok, count, latency_ms}

      :ok ->
        {:ok, :empty, latency_ms}

      {:error, raw_err} ->
        auth_val = WallyWest.Scm.auth_header(provider, token)
        encoded_part = String.replace_prefix(auth_val, "Authorization: Basic ", "")

        redacted =
          WallyWest.Scm.redact(String.trim(to_string(raw_err)), [auth_val, encoded_part, token])

        {:error,
         %{
           "ok" => false,
           "error" => "CONNECTION_TEST_FAILED",
           "latency_ms" => latency_ms,
           "detail" => redacted
         }}
    end
  end

  defp parse_head_branches(output) when is_binary(output) do
    parsed =
      output
      |> String.split(["\r\n", "\n"], trim: true)
      |> Enum.flat_map(fn line ->
        case String.split(String.trim(line), ~r/\s+/, parts: 2) do
          [_sha, "refs/heads/" <> name] ->
            clean = String.trim(name)

            if clean != "" and not String.contains?(clean, "..") and
                 WallyWest.Scm.ref_ok?("repo", clean) do
              [clean]
            else
              []
            end

          _ ->
            []
        end
      end)
      |> Enum.uniq()

    ordered =
      parsed
      |> Enum.reject(&(&1 == "main"))
      |> Enum.sort()

    ["main" | ordered]
  end

  defp ls_remote_ok_payload(provider, repo, latency_ms, count) do
    %{
      "ok" => true,
      "provider" => provider,
      "repo" => repo,
      "latency_ms" => latency_ms,
      "refs_count" => count,
      "message" => "Conexão verificada via git ls-remote"
    }
  end

  defp ls_remote_refs_payload(provider, repo, latency_ms, branches, count \\ nil) do
    refs_count = if is_integer(count), do: count, else: length(branches)

    %{
      "ok" => true,
      "provider" => provider,
      "repo" => repo,
      "default_revision" => "main",
      "branches" => branches,
      "refs_count" => refs_count,
      "latency_ms" => latency_ms
    }
  end

  # --- Anti-SSRF Host Check ---

  defp ssrf_blocked_host?(raw_host, check_dns?) do
    allow_loopback? = allow_loopback_gitlab?()

    host =
      raw_host
      |> String.downcase()
      |> String.trim_leading("[")
      |> String.trim_trailing("]")
      |> String.trim_trailing(".")

    cond do
      host == "" ->
        true

      allow_loopback? and loopback_host?(host) ->
        false

      host in @blocked_ssrf_hosts ->
        true

      String.ends_with?(host, ".localhost") ->
        true

      not String.contains?(host, ":") and non_canonical_ipv4_notation?(host) ->
        true

      true ->
        case :inet.parse_address(String.to_charlist(host)) do
          {:ok, ip_tuple} ->
            notification_blocked_ip?(ip_tuple, allow_loopback?)

          {:error, _} ->
            if check_dns? do
              dns_rebinding_blocked?(host, &notification_blocked_ip?(&1, allow_loopback?))
            else
              false
            end
        end
    end
  end

  defp non_canonical_ipv4_notation?(host) do
    labels = String.split(host, ".")
    last_label = List.last(labels) || ""

    all_numeric_or_hex? =
      Enum.all?(labels, &Regex.match?(~r/\A(?:0x[0-9a-f]+|\d+)\z/i, &1))

    last_numeric_or_hex? =
      Regex.match?(~r/\A(?:0x[0-9a-f]+|\d+)\z/i, last_label)

    has_hex_or_octal_segment? =
      Enum.any?(labels, fn seg ->
        String.starts_with?(seg, "0x") or
          (Regex.match?(~r/\A\d+\z/, seg) and String.length(seg) > 1 and
             String.starts_with?(seg, "0"))
      end)

    cond do
      all_numeric_or_hex? and has_hex_or_octal_segment? ->
        true

      all_numeric_or_hex? and length(labels) != 4 ->
        true

      all_numeric_or_hex? ->
        not match?({:ok, {_, _, _, _}}, :inet.parse_address(String.to_charlist(host)))

      last_numeric_or_hex? ->
        true

      true ->
        false
    end
  end

  defp allow_loopback_gitlab? do
    Application.get_env(:wally_west, :allow_loopback_gitlab, false) == true
  end

  defp loopback_host?(host) when is_binary(host) do
    host in ["127.0.0.1", "::1"]
  end

  defp loopback_host?(_), do: false

  defp blocked_ip?({127, _, _, _}), do: true
  defp blocked_ip?({0, _, _, _}), do: true
  defp blocked_ip?({169, 254, _, _}), do: true
  defp blocked_ip?({100, 100, 100, 200}), do: true
  defp blocked_ip?({_a, _b, _c, _d}), do: false

  defp blocked_ip?({0, 0, 0, 0, 0, 0, 0, 0}), do: true
  defp blocked_ip?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp blocked_ip?({0xFD00, 0x0EC2, 0, 0, 0, 0, 0, 0x0254}), do: true

  defp blocked_ip?({0, 0, 0, 0, 0, 0xFFFF, hi, lo}) do
    a = Bitwise.bsr(hi, 8)
    b = Bitwise.band(hi, 0xFF)
    c = Bitwise.bsr(lo, 8)
    d = Bitwise.band(lo, 0xFF)
    blocked_ip?({a, b, c, d})
  end

  defp blocked_ip?({w1, _, _, _, _, _, _, _}) when Bitwise.band(w1, 0xFFC0) == 0xFE80, do: true
  defp blocked_ip?({_, _, _, _, _, _, _, _}), do: false

  defp notification_ssrf_blocked_host?(raw_host, allow_loopback?) do
    host =
      raw_host
      |> String.downcase()
      |> String.trim_leading("[")
      |> String.trim_trailing("]")
      |> String.trim_trailing(".")

    cond do
      host == "" ->
        true

      host in ["metadata.google.internal", "metadata.goog", "metadata", "instance-data"] ->
        true

      host == "localhost" or String.ends_with?(host, ".localhost") ->
        not allow_loopback?

      not String.contains?(host, ":") and non_canonical_ipv4_notation?(host) ->
        true

      true ->
        case :inet.parse_address(String.to_charlist(host)) do
          {:ok, ip_tuple} ->
            notification_blocked_ip?(ip_tuple, allow_loopback?)

          {:error, _} ->
            dns_rebinding_blocked?(host, &notification_blocked_ip?(&1, allow_loopback?))
        end
    end
  end

  defp notification_blocked_ip?({127, _, _, _}, allow_loopback?), do: not allow_loopback?

  defp notification_blocked_ip?({0, 0, 0, 0, 0, 0, 0, 1}, allow_loopback?),
    do: not allow_loopback?

  defp notification_blocked_ip?({0, 0, 0, 0, 0, 0xFFFF, hi, lo}, allow_loopback?) do
    a = Bitwise.bsr(hi, 8)
    b = Bitwise.band(hi, 0xFF)
    c = Bitwise.bsr(lo, 8)
    d = Bitwise.band(lo, 0xFF)
    notification_blocked_ip?({a, b, c, d}, allow_loopback?)
  end

  defp notification_blocked_ip?(ip_tuple, _allow_loopback?), do: blocked_ip?(ip_tuple)

  defp extension_ssrf_blocked_host?(raw_host, allow_loopback?) do
    host =
      raw_host
      |> String.downcase()
      |> String.trim_leading("[")
      |> String.trim_trailing("]")
      |> String.trim_trailing(".")

    cond do
      host == "" ->
        true

      host in ["metadata.google.internal", "metadata.goog", "metadata", "instance-data"] ->
        true

      host == "localhost" or String.ends_with?(host, ".localhost") ->
        not allow_loopback?

      not String.contains?(host, ":") and non_canonical_ipv4_notation?(host) ->
        true

      true ->
        case :inet.parse_address(String.to_charlist(host)) do
          {:ok, ip_tuple} ->
            extension_blocked_ip?(ip_tuple, allow_loopback?)

          {:error, _} ->
            dns_rebinding_blocked?(host, &extension_blocked_ip?(&1, allow_loopback?))
        end
    end
  end

  defp extension_blocked_ip?({127, _, _, _}, allow_loopback?), do: not allow_loopback?

  defp extension_blocked_ip?({0, 0, 0, 0, 0, 0, 0, 1}, allow_loopback?),
    do: not allow_loopback?

  defp extension_blocked_ip?({0, 0, 0, 0, 0, 0xFFFF, hi, lo}, allow_loopback?) do
    a = Bitwise.bsr(hi, 8)
    b = Bitwise.band(hi, 0xFF)
    c = Bitwise.bsr(lo, 8)
    d = Bitwise.band(lo, 0xFF)
    extension_blocked_ip?({a, b, c, d}, allow_loopback?)
  end

  defp extension_blocked_ip?({0, _, _, _}, _allow_loopback?), do: true
  defp extension_blocked_ip?({10, _, _, _}, _allow_loopback?), do: true

  defp extension_blocked_ip?({172, b, _, _}, _allow_loopback?) when b >= 16 and b <= 31,
    do: true

  defp extension_blocked_ip?({192, 168, _, _}, _allow_loopback?), do: true

  defp extension_blocked_ip?({100, b, _, _}, _allow_loopback?) when b >= 64 and b <= 127,
    do: true

  defp extension_blocked_ip?({169, 254, _, _}, _allow_loopback?), do: true
  defp extension_blocked_ip?({a, _, _, _}, _allow_loopback?) when a >= 224, do: true
  defp extension_blocked_ip?({0, 0, 0, 0, 0, 0, 0, 0}, _allow_loopback?), do: true

  defp extension_blocked_ip?({w1, _, _, _, _, _, _, _}, _allow_loopback?)
       when Bitwise.band(w1, 0xFFC0) == 0xFE80 or
              Bitwise.band(w1, 0xFE00) == 0xFC00 or
              Bitwise.band(w1, 0xFF00) == 0xFF00,
       do: true

  defp extension_blocked_ip?(ip_tuple, _allow_loopback?), do: blocked_ip?(ip_tuple)

  defp iam_ssrf_blocked_host?(raw_host) do
    host =
      raw_host
      |> String.downcase()
      |> String.trim_leading("[")
      |> String.trim_trailing("]")
      |> String.trim_trailing(".")

    cond do
      host == "" ->
        true

      host in ["metadata.google.internal", "metadata.goog", "metadata", "instance-data"] ->
        true

      not String.contains?(host, ":") and non_canonical_ipv4_notation?(host) ->
        true

      true ->
        case :inet.parse_address(String.to_charlist(host)) do
          {:ok, ip_tuple} -> iam_blocked_ip?(ip_tuple)
          {:error, _} -> dns_rebinding_blocked?(host, &iam_blocked_ip?/1)
        end
    end
  end

  defp dns_rebinding_blocked?(host, blocked_fun)
       when is_binary(host) and is_function(blocked_fun, 1) do
    host
    |> resolve_ssrf_host_ips()
    |> Enum.any?(blocked_fun)
  end

  defp resolve_ssrf_host_ips(host, timeout_ms \\ 500) when is_binary(host) do
    case Application.get_env(:wally_west, :ssrf_dns_resolver) do
      fun when is_function(fun, 1) ->
        case fun.(host) do
          {:ok, list} when is_list(list) -> list
          list when is_list(list) -> list
          _ -> []
        end

      _ ->
        charlist = String.to_charlist(host)

        v4 =
          case :inet.getaddrs(charlist, :inet, timeout_ms) do
            {:ok, list} -> list
            _ -> []
          end

        v6 =
          case :inet.getaddrs(charlist, :inet6, timeout_ms) do
            {:ok, list} -> list
            _ -> []
          end

        v4 ++ v6
    end
  end

  defp iam_blocked_ip?({0, _, _, _}), do: true
  defp iam_blocked_ip?({169, 254, _, _}), do: true
  defp iam_blocked_ip?({100, 100, 100, 200}), do: true
  defp iam_blocked_ip?({_a, _b, _c, _d}), do: false
  defp iam_blocked_ip?({0, 0, 0, 0, 0, 0, 0, 0}), do: true
  defp iam_blocked_ip?({0xFD00, 0x0EC2, 0, 0, 0, 0, 0, 0x0254}), do: true

  defp iam_blocked_ip?({0, 0, 0, 0, 0, 0xFFFF, hi, lo}) do
    a = Bitwise.bsr(hi, 8)
    b = Bitwise.band(hi, 0xFF)
    c = Bitwise.bsr(lo, 8)
    d = Bitwise.band(lo, 0xFF)
    iam_blocked_ip?({a, b, c, d})
  end

  defp iam_blocked_ip?({w1, _, _, _, _, _, _, _}) when Bitwise.band(w1, 0xFFC0) == 0xFE80,
    do: true

  defp iam_blocked_ip?({_, _, _, _, _, _, _, _}), do: false

  defp iam_secret_aad(provider, clean_issuer_url) do
    @iam_secret_aad_prefix <> to_string(provider) <> "|" <> to_string(clean_issuer_url)
  end

  defp admin_auth_mode_from_table(table, key32, env) do
    admin_tok? = is_binary(blank(Map.get(env, "WALLY_ADMIN_TOKEN")))

    case lookup_iam_decrypted(table, key32) do
      %{provider: "salus", enabled: true} = rec ->
        cfg = WallyWest.Auth.Provider.build_salus_cfg_from_record(rec, "ui", admin_tok?)
        WallyWest.Auth.Provider.auth_mode(cfg)

      %{provider: "oidc", enabled: true} = rec ->
        cfg = WallyWest.Auth.Provider.build_oidc_cfg_from_record(rec, "ui", admin_tok?)
        WallyWest.Auth.Provider.auth_mode(cfg)

      %{} ->
        if admin_tok?, do: "bearer_token", else: "local_network"

      nil ->
        salus_env = WallyWest.Auth.Salus.env_only_config(env)

        cond do
          salus_env.configured? and salus_env.required? -> "salus_iam_auth"
          salus_env.configured? -> "salus_iam_hybrid"
          admin_tok? -> "bearer_token"
          true -> "local_network"
        end
    end
  end

  defp sync_system_ui_cache(table) do
    case :ets.lookup(table, {:system, :ui_config}) do
      [{{:system, :ui_config}, rec}] when is_map(rec) ->
        WallyWest.SystemUi.put_cached_override(rec)

      _ ->
        WallyWest.SystemUi.put_cached_override(nil)
    end
  end

  defp sync_system_storage_cache(table) do
    case :ets.lookup(table, {:system, :storage_config}) do
      [{{:system, :storage_config}, rec}] when is_map(rec) ->
        WallyWest.TieredStorage.put_cached_override(rec)

      _ ->
        WallyWest.TieredStorage.put_cached_override(nil)
    end
  end

  defp sync_system_mcp_cache(table) do
    case :ets.lookup(table, {:system, :mcp_config}) do
      [{{:system, :mcp_config}, rec}] when is_map(rec) ->
        WallyWest.Mcp.put_cached_override(rec)

      _ ->
        WallyWest.Mcp.put_cached_override(nil)
    end
  end

  defp maybe_preflight_iam(%{enabled: true, required: true, provider: p} = candidate, env)
       when p in ["salus", "oidc"] do
    WallyWest.Auth.Provider.preflight_candidate(candidate, env)
  end

  defp maybe_preflight_iam(_candidate, _env), do: :ok

  defp lookup_iam_decrypted(table, key32) do
    case :ets.lookup(table, {:iam, :primary}) do
      [{{:iam, :primary}, rec}] when is_map(rec) ->
        provider = Map.get(rec, :provider, "none")
        issuer_url = Map.get(rec, :issuer_url)

        secret =
          case decrypt_envelope(
                 key32,
                 Map.get(rec, :client_secret_env),
                 iam_secret_aad(provider, issuer_url || "")
               ) do
            {:ok, s} when s != "" -> s
            _ -> nil
          end

        %{
          provider: provider,
          enabled: Map.get(rec, :enabled, provider != "none") == true,
          required: Map.get(rec, :required, false) == true,
          display_name: Map.get(rec, :display_name),
          issuer_url: issuer_url,
          audience: Map.get(rec, :audience) || "wally-west-api",
          control_plane_audience: Map.get(rec, :control_plane_audience) || "sovereign-iam-api",
          tenant_slug: Map.get(rec, :tenant_slug),
          client_id: Map.get(rec, :client_id),
          client_secret: secret,
          jwks_url: Map.get(rec, :jwks_url),
          roles_claim: Map.get(rec, :roles_claim),
          updated_at: Map.get(rec, :updated_at)
        }

      _ ->
        nil
    end
  end

  defp prepare_iam_candidate(attrs, existing) when is_map(attrs) do
    raw_provider =
      iam_attr(attrs, "provider", :provider) ||
        (existing && existing.provider) ||
        if(iam_attr(attrs, "enabled", :enabled) in [false, "false"], do: "none", else: nil)

    with {:ok, provider} <- normalize_iam_provider(raw_provider),
         {:ok, enabled} <- parse_iam_bool(attrs, "enabled", :enabled, provider != "none"),
         {:ok, required} <-
           parse_iam_bool(
             attrs,
             "required",
             :required,
             if(existing && existing.provider == provider, do: existing.required, else: false)
           ),
         {:ok, issuer_url} <-
           parse_iam_issuer(
             attrs,
             provider,
             enabled,
             if(existing && existing.provider == provider, do: existing.issuer_url, else: nil)
           ),
         {:ok, jwks_url} <-
           parse_iam_optional_url(
             attrs,
             "jwks_url",
             :jwks_url,
             if((provider == "oidc" and existing) && existing.provider == "oidc",
               do: existing.jwks_url,
               else: nil
             )
           ),
         {:ok, new_secret, clear_secret?} <- parse_iam_secret_attr(attrs),
         :ok <-
           enforce_iam_rekey_guard(
             existing,
             provider,
             issuer_url,
             new_secret,
             clear_secret?
           ) do
      effective_secret =
        cond do
          provider == "none" ->
            nil

          is_binary(new_secret) ->
            new_secret

          clear_secret? ->
            nil

          is_map(existing) and is_binary(existing.client_secret) and
            existing.provider == provider and existing.issuer_url == issuer_url ->
            existing.client_secret

          true ->
            nil
        end

      audience =
        parse_iam_string(
          attrs,
          "audience",
          :audience,
          (existing && existing.audience) || "wally-west-api"
        ) || "wally-west-api"

      control_plane_audience =
        parse_iam_string(
          attrs,
          "control_plane_audience",
          :control_plane_audience,
          (existing && existing.control_plane_audience) || "sovereign-iam-api"
        ) || "sovereign-iam-api"

      default_display =
        case provider do
          "salus" -> "Salus IAM"
          "oidc" -> "OIDC / JWKS"
          _ -> "Token Local / LAN"
        end

      display_name =
        parse_iam_string(
          attrs,
          "display_name",
          :display_name,
          if(existing && existing.provider == provider,
            do: existing.display_name,
            else: default_display
          )
        ) || default_display

      tenant_slug =
        if provider == "salus" do
          parse_iam_string(
            attrs,
            "tenant_slug",
            :tenant_slug,
            existing && existing.tenant_slug
          )
        else
          nil
        end

      client_id =
        if provider in ["salus", "oidc"] do
          parse_iam_string(
            attrs,
            "client_id",
            :client_id,
            if(existing && existing.provider == provider, do: existing.client_id, else: nil)
          )
        else
          nil
        end

      roles_claim =
        if provider == "oidc" do
          parse_iam_string(
            attrs,
            "roles_claim",
            :roles_claim,
            if(existing && existing.provider == "oidc", do: existing.roles_claim, else: nil)
          )
        else
          nil
        end

      {:ok,
       %{
         provider: provider,
         enabled: if(provider == "none", do: false, else: enabled),
         required: if(provider == "none" or not enabled, do: false, else: required),
         display_name: display_name,
         issuer_url: if(provider == "none", do: nil, else: issuer_url),
         audience: audience,
         control_plane_audience: control_plane_audience,
         tenant_slug: tenant_slug,
         client_id: client_id,
         client_secret: effective_secret,
         jwks_url: if(provider == "oidc", do: jwks_url, else: nil),
         roles_claim: roles_claim
       }}
    end
  end

  defp enforce_iam_rekey_guard(
         existing,
         next_provider,
         next_issuer_url,
         new_secret,
         clear_secret?
       ) do
    had_ui_secret? =
      is_map(existing) and is_binary(existing.client_secret) and existing.client_secret != ""

    cond do
      next_provider == "none" ->
        :ok

      not had_ui_secret? ->
        :ok

      is_binary(new_secret) or clear_secret? ->
        :ok

      existing.provider != next_provider or existing.issuer_url != next_issuer_url ->
        {:error, :token_required_on_url_change}

      true ->
        :ok
    end
  end

  defp build_draft_iam_cfg_from_attrs(attrs, existing, env) do
    raw_provider =
      iam_attr(attrs, "provider", :provider) ||
        (existing && existing.provider) ||
        if(is_binary(blank(Map.get(env, "WALLY_SALUS_ISSUER_URL"))), do: "salus", else: "none")

    with {:ok, provider} <- normalize_iam_provider(raw_provider),
         {:ok, issuer_url} <-
           parse_iam_issuer(
             attrs,
             provider,
             provider != "none",
             if(existing && existing.provider == provider, do: existing.issuer_url, else: nil)
           ),
         {:ok, jwks_url} <-
           parse_iam_optional_url(
             attrs,
             "jwks_url",
             :jwks_url,
             if((provider == "oidc" and existing) && existing.provider == "oidc",
               do: existing.jwks_url,
               else: nil
             )
           ),
         {:ok, new_secret, clear_secret?} <- parse_iam_secret_attr(attrs) do
      secret =
        cond do
          provider == "none" or clear_secret? ->
            nil

          is_binary(new_secret) ->
            new_secret

          is_map(existing) and existing.provider == provider and existing.issuer_url == issuer_url ->
            existing.client_secret

          true ->
            nil
        end

      admin_tok? = is_binary(blank(Map.get(env, "WALLY_ADMIN_TOKEN")))

      draft_rec = %{
        provider: provider,
        enabled: provider != "none",
        required: false,
        display_name: parse_iam_string(attrs, "display_name", :display_name, nil),
        issuer_url: issuer_url,
        audience:
          parse_iam_string(
            attrs,
            "audience",
            :audience,
            (existing && existing.audience) || "wally-west-api"
          ),
        control_plane_audience:
          parse_iam_string(
            attrs,
            "control_plane_audience",
            :control_plane_audience,
            (existing && existing.control_plane_audience) || "sovereign-iam-api"
          ),
        tenant_slug:
          parse_iam_string(attrs, "tenant_slug", :tenant_slug, existing && existing.tenant_slug),
        client_id:
          parse_iam_string(
            attrs,
            "client_id",
            :client_id,
            if(existing && existing.provider == provider, do: existing.client_id, else: nil)
          ),
        client_secret: secret,
        jwks_url: jwks_url,
        roles_claim: parse_iam_string(attrs, "roles_claim", :roles_claim, nil)
      }

      cfg =
        case provider do
          "salus" ->
            WallyWest.Auth.Provider.build_salus_cfg_from_record(draft_rec, "draft", admin_tok?)

          "oidc" ->
            WallyWest.Auth.Provider.build_oidc_cfg_from_record(draft_rec, "draft", admin_tok?)

          _ ->
            %{
              provider: "none",
              adapter: WallyWest.Auth.Providers.LocalBearer,
              configured?: false,
              admin_token_configured?: admin_tok?
            }
        end

      {:ok, cfg}
    end
  end

  defp build_iam_meta(table, key32, env) do
    cookie_ok? = WallyWest.SystemUi.cookie_auth_enabled?(env)
    admin_tok? = is_binary(blank(Map.get(env, "WALLY_ADMIN_TOKEN")))

    case lookup_iam_decrypted(table, key32) do
      %{provider: "salus", enabled: true} = rec ->
        cfg = WallyWest.Auth.Provider.build_salus_cfg_from_record(rec, "ui", admin_tok?)
        sec = rec.client_secret

        %{
          "provider" => "salus",
          "enabled" => true,
          "source" => "ui",
          "configured" => cfg.configured?,
          "required" => cfg.required?,
          "display_name" => cfg.display_name,
          "issuer_url" => cfg.issuer,
          "audience" => cfg.audience,
          "tenant_slug" => cfg.tenant_slug,
          "client_id" => cfg.client_id,
          "client_secret_configured" => is_binary(sec),
          "client_secret_sha256_prefix" => if(is_binary(sec), do: sha256_prefix(sec), else: nil),
          "jwks_url" => nil,
          "roles_claim" => nil,
          "capabilities" => WallyWest.Auth.Provider.capabilities(cfg, cookie_ok?),
          "updated_at" => rec.updated_at
        }

      %{provider: "oidc", enabled: true} = rec ->
        cfg = WallyWest.Auth.Provider.build_oidc_cfg_from_record(rec, "ui", admin_tok?)
        sec = rec.client_secret

        %{
          "provider" => "oidc",
          "enabled" => true,
          "source" => "ui",
          "configured" => cfg.configured?,
          "required" => cfg.required?,
          "display_name" => cfg.display_name,
          "issuer_url" => cfg.issuer,
          "audience" => cfg.audience,
          "tenant_slug" => nil,
          "client_id" => cfg.client_id,
          "client_secret_configured" => is_binary(sec),
          "client_secret_sha256_prefix" => if(is_binary(sec), do: sha256_prefix(sec), else: nil),
          "jwks_url" => cfg.jwks_url,
          "roles_claim" => cfg.roles_claim,
          "capabilities" => WallyWest.Auth.Provider.capabilities(cfg, cookie_ok?),
          "updated_at" => rec.updated_at
        }

      %{} = rec ->
        local_caps = WallyWest.Auth.Providers.LocalBearer.capabilities(%{}, cookie_ok?)

        %{
          "provider" => "none",
          "enabled" => false,
          "source" => "ui",
          "configured" => false,
          "required" => false,
          "display_name" => rec.display_name || "Token Local / LAN",
          "issuer_url" => nil,
          "audience" => rec.audience,
          "tenant_slug" => nil,
          "client_id" => nil,
          "client_secret_configured" => false,
          "client_secret_sha256_prefix" => nil,
          "jwks_url" => nil,
          "roles_claim" => nil,
          "capabilities" => local_caps,
          "updated_at" => rec.updated_at
        }

      nil ->
        build_fallback_iam_meta(env)
    end
  end

  defp build_fallback_iam_meta(env) do
    cookie_ok? = WallyWest.SystemUi.cookie_auth_enabled?(env)
    salus_env = WallyWest.Auth.Salus.env_only_config(env)

    if salus_env.configured? do
      sec = salus_env.client_secret

      cfg =
        salus_env
        |> Map.put(:provider, "salus")
        |> Map.put(:adapter, WallyWest.Auth.Providers.Salus)

      %{
        "provider" => "salus",
        "enabled" => true,
        "source" => "env",
        "configured" => true,
        "required" => salus_env.required?,
        "display_name" => "Salus IAM",
        "issuer_url" => salus_env.issuer,
        "audience" => salus_env.audience,
        "tenant_slug" => salus_env.tenant_slug,
        "client_id" => salus_env.client_id,
        "client_secret_configured" => is_binary(sec),
        "client_secret_sha256_prefix" => if(is_binary(sec), do: sha256_prefix(sec), else: nil),
        "jwks_url" => nil,
        "roles_claim" => nil,
        "capabilities" => WallyWest.Auth.Provider.capabilities(cfg, cookie_ok?),
        "updated_at" => nil
      }
    else
      local_caps = WallyWest.Auth.Providers.LocalBearer.capabilities(%{}, cookie_ok?)

      %{
        "provider" => "none",
        "enabled" => false,
        "source" => "none",
        "configured" => false,
        "required" => false,
        "display_name" => "Token Local / LAN",
        "issuer_url" => nil,
        "audience" => "wally-west-api",
        "tenant_slug" => nil,
        "client_id" => nil,
        "client_secret_configured" => false,
        "client_secret_sha256_prefix" => nil,
        "jwks_url" => nil,
        "roles_claim" => nil,
        "capabilities" => local_caps,
        "updated_at" => nil
      }
    end
  end

  defp iam_attr(attrs, s_key, a_key) do
    cond do
      Map.has_key?(attrs, s_key) -> Map.get(attrs, s_key)
      Map.has_key?(attrs, a_key) -> Map.get(attrs, a_key)
      true -> nil
    end
  end

  defp parse_iam_bool(attrs, s_key, a_key, default) do
    cond do
      not (Map.has_key?(attrs, s_key) or Map.has_key?(attrs, a_key)) ->
        {:ok, default}

      is_nil(iam_attr(attrs, s_key, a_key)) ->
        {:ok, default}

      iam_attr(attrs, s_key, a_key) in [true, "true"] ->
        {:ok, true}

      iam_attr(attrs, s_key, a_key) in [false, "false"] ->
        {:ok, false}

      true ->
        {:error, :unprocessable}
    end
  end

  defp parse_iam_issuer(_attrs, "none", _enabled, _fallback), do: {:ok, nil}

  defp parse_iam_issuer(attrs, _provider, enabled, fallback) do
    has_key? = Map.has_key?(attrs, "issuer_url") or Map.has_key?(attrs, :issuer_url)
    raw = iam_attr(attrs, "issuer_url", :issuer_url)

    cond do
      has_key? and is_binary(raw) and String.trim(raw) != "" ->
        validate_iam_url(raw)

      has_key? and (is_nil(raw) or (is_binary(raw) and String.trim(raw) == "")) ->
        if enabled, do: {:error, :invalid_base_url}, else: {:ok, nil}

      has_key? ->
        {:error, :invalid_base_url}

      is_binary(fallback) and fallback != "" ->
        validate_iam_url(fallback)

      enabled ->
        {:error, :invalid_base_url}

      true ->
        {:ok, nil}
    end
  end

  defp parse_iam_optional_url(attrs, s_key, a_key, fallback) do
    has_key? = Map.has_key?(attrs, s_key) or Map.has_key?(attrs, a_key)
    raw = iam_attr(attrs, s_key, a_key)

    cond do
      not has_key? ->
        {:ok, fallback}

      is_nil(raw) ->
        {:ok, nil}

      is_binary(raw) ->
        if String.trim(raw) == "", do: {:ok, nil}, else: validate_iam_url(raw)

      true ->
        {:error, :invalid_base_url}
    end
  end

  defp parse_iam_string(attrs, s_key, a_key, fallback) do
    has_key? = Map.has_key?(attrs, s_key) or Map.has_key?(attrs, a_key)
    raw = iam_attr(attrs, s_key, a_key)

    cond do
      not has_key? ->
        fallback

      is_nil(raw) ->
        nil

      is_binary(raw) ->
        trimmed = String.trim(raw)
        if trimmed == "", do: nil, else: trimmed

      true ->
        fallback
    end
  end

  defp parse_iam_secret_attr(attrs) do
    clear? =
      truthy?(iam_attr(attrs, "clear_client_secret", :clear_client_secret))

    has_key? = Map.has_key?(attrs, "client_secret") or Map.has_key?(attrs, :client_secret)
    raw = iam_attr(attrs, "client_secret", :client_secret)

    cond do
      not has_key? or is_nil(raw) ->
        {:ok, nil, clear?}

      is_binary(raw) ->
        trimmed = String.trim(raw)
        {:ok, if(trimmed == "", do: nil, else: trimmed), clear?}

      true ->
        {:error, :empty_secret_value}
    end
  end

  defp empty_notification_meta do
    %{
      "configured" => false,
      "enabled" => false,
      "kind" => "webhook",
      "target_host" => nil,
      "url_sha256_prefix" => nil,
      "signing_secret_configured" => false,
      "signing_secret_sha256_prefix" => nil,
      "events" => @default_notification_events,
      "updated_at" => nil
    }
  end

  defp lookup_notification(table) do
    case :ets.lookup(table, {:notification, "default"}) do
      [{{:notification, "default"}, record}] when is_map(record) ->
        record

      _ ->
        %{
          enabled: false,
          kind: "webhook",
          url_env: nil,
          secret_env: nil,
          events: @default_notification_events,
          updated_at: nil
        }
    end
  end

  defp build_notification_meta(table, key32) do
    record = lookup_notification(table)

    case decrypt_envelope(key32, record.url_env, @notification_url_aad) do
      {:ok, url} when url != "" ->
        secret_val =
          case decrypt_envelope(key32, record.secret_env, @notification_secret_aad) do
            {:ok, s} when s != "" -> s
            _ -> nil
          end

        secret_configured = is_binary(secret_val)
        parsed_uri = URI.parse(url)

        %{
          "configured" => true,
          "enabled" => record.enabled == true,
          "kind" => record.kind || "webhook",
          "target_host" => parsed_uri.host,
          "url_sha256_prefix" => sha256_prefix(url),
          "signing_secret_configured" => secret_configured,
          "signing_secret_sha256_prefix" =>
            if(secret_configured, do: sha256_prefix(secret_val), else: nil),
          "events" => record.events || @default_notification_events,
          "updated_at" => record.updated_at
        }

      _ ->
        empty_notification_meta()
    end
  end

  defp resolve_notification_with_table(table, key32) do
    record = lookup_notification(table)

    case decrypt_envelope(key32, record.url_env, @notification_url_aad) do
      {:ok, url} when url != "" ->
        secret_val =
          case decrypt_envelope(key32, record.secret_env, @notification_secret_aad) do
            {:ok, s} when s != "" -> s
            _ -> nil
          end

        {:ok,
         %{
           enabled: record.enabled == true,
           kind: record.kind || "webhook",
           url: url,
           secret: secret_val,
           events: record.events || @default_notification_events,
           updated_at: record.updated_at
         }}

      _ ->
        :unconfigured
    end
  end

  defp parse_notification_url_attr(attrs, existing_url) do
    has_key? = Map.has_key?(attrs, "url") or Map.has_key?(attrs, :url)
    raw = Map.get(attrs, "url", Map.get(attrs, :url))

    cond do
      has_key? and is_binary(raw) and String.trim(raw) != "" ->
        validate_notification_url(raw)

      has_key? and is_nil(raw) and is_binary(existing_url) ->
        validate_notification_url(existing_url)

      has_key? and raw == "" and is_binary(existing_url) ->
        validate_notification_url(existing_url)

      not has_key? and is_binary(existing_url) ->
        validate_notification_url(existing_url)

      true ->
        {:error, :invalid_base_url}
    end
  end

  defp parse_notification_kind_attr(attrs, existing_kind) do
    has_key? = Map.has_key?(attrs, "kind") or Map.has_key?(attrs, :kind)
    raw = Map.get(attrs, "kind", Map.get(attrs, :kind))

    cond do
      not has_key? or is_nil(raw) ->
        {:ok, existing_kind || "webhook"}

      is_binary(raw) ->
        cleaned = raw |> String.trim() |> String.downcase()

        if cleaned == "" do
          {:ok, existing_kind || "webhook"}
        else
          if cleaned in @notification_kinds do
            {:ok, cleaned}
          else
            {:error, :invalid_notification_kind}
          end
        end

      true ->
        {:error, :invalid_notification_kind}
    end
  end

  defp parse_notification_events_attr(attrs, existing_events) do
    has_key? = Map.has_key?(attrs, "events") or Map.has_key?(attrs, :events)
    raw = Map.get(attrs, "events", Map.get(attrs, :events))

    cond do
      not has_key? or is_nil(raw) ->
        {:ok, existing_events || @default_notification_events}

      is_list(raw) and raw != [] ->
        Enum.reduce_while(raw, {:ok, []}, fn item, {:ok, acc} ->
          if is_binary(item) do
            cleaned = String.trim(item)

            if cleaned in @notification_events do
              {:cont, {:ok, acc ++ [cleaned]}}
            else
              {:halt, {:error, :invalid_notification_events}}
            end
          else
            {:halt, {:error, :invalid_notification_events}}
          end
        end)
        |> case do
          {:ok, list} when list != [] -> {:ok, Enum.uniq(list)}
          _ -> {:error, :invalid_notification_events}
        end

      true ->
        {:error, :invalid_notification_events}
    end
  end

  defp parse_notification_enabled_attr(attrs, existing_enabled, has_existing?) do
    raw =
      cond do
        Map.has_key?(attrs, "enabled") -> {:present, Map.get(attrs, "enabled")}
        Map.has_key?(attrs, :enabled) -> {:present, Map.get(attrs, :enabled)}
        true -> :absent
      end

    case raw do
      :absent ->
        {:ok, if(has_existing?, do: existing_enabled == true, else: true)}

      {:present, nil} ->
        {:ok, if(has_existing?, do: existing_enabled == true, else: true)}

      {:present, true} ->
        {:ok, true}

      {:present, "true"} ->
        {:ok, true}

      {:present, false} ->
        {:ok, false}

      {:present, "false"} ->
        {:ok, false}

      {:present, _} ->
        {:error, :invalid_notification_config}
    end
  end

  defp parse_notification_secret_attr(attrs) do
    clear? =
      truthy?(Map.get(attrs, "clear_secret", Map.get(attrs, :clear_secret))) or
        truthy?(Map.get(attrs, "clear_signing_secret", Map.get(attrs, :clear_signing_secret)))

    raw =
      cond do
        Map.has_key?(attrs, "secret") -> {:ok, Map.get(attrs, "secret")}
        Map.has_key?(attrs, :secret) -> {:ok, Map.get(attrs, :secret)}
        Map.has_key?(attrs, "signing_secret") -> {:ok, Map.get(attrs, "signing_secret")}
        Map.has_key?(attrs, :signing_secret) -> {:ok, Map.get(attrs, :signing_secret)}
        true -> :error
      end

    case raw do
      :error ->
        {:ok, nil, clear?}

      {:ok, nil} ->
        {:ok, nil, clear?}

      {:ok, val} when is_binary(val) ->
        trimmed = String.trim(val)
        {:ok, if(trimmed == "", do: nil, else: trimmed), clear?}

      {:ok, _} ->
        {:error, :empty_secret_value}
    end
  end

  # --- Provider Metadata Helpers ---

  defp provider_label("github"), do: "GitHub"
  defp provider_label("gitlab"), do: "GitLab"
  defp provider_label("azuredevops"), do: "Azure DevOps"
  defp provider_label("bitbucket"), do: "Bitbucket"

  defp provider_webhook_headers("github"), do: ["x-hub-signature-256", "x-wally-token"]

  defp provider_webhook_headers("bitbucket"),
    do: ["x-hub-signature-256", "x-hub-signature", "x-wally-token"]

  defp provider_webhook_headers("gitlab"), do: ["x-gitlab-token", "x-wally-token"]

  defp provider_webhook_headers("azuredevops"),
    do: ["x-wally-token", "x-hub-signature-256", "authorization"]

  defp env_url_key(provider), do: "WALLY_#{String.upcase(provider)}_URL"
  defp env_token_key(provider), do: "WALLY_#{String.upcase(provider)}_TOKEN"
  defp env_webhook_key(provider), do: "WALLY_#{String.upcase(provider)}_WEBHOOK_SECRET"

  # --- DETS & PostgreSQL Dual-Mode Persistence ---

  defp do_reload_storage(state) do
    :ets.delete_all_objects(state.table)

    if WallyWest.Storage.postgres?() do
      load_postgres_into(state.table)
      sync_system_ui_cache(state.table)
      sync_system_storage_cache(state.table)
      sync_system_mcp_cache(state.table)
      _ = WallyWest.Auth.Provider.reset_all_caches()
      {:reply, :ok, state}
    else
      case open_dets() do
        {:error, reason} ->
          {:reply, {:error, reason}, state}

        _ ->
          load_dets_into(state.table)
          sync_system_ui_cache(state.table)
          sync_system_storage_cache(state.table)
          sync_system_mcp_cache(state.table)
          _ = WallyWest.Auth.Provider.reset_all_caches()
          {:reply, :ok, state}
      end
    end
  end

  defp persist_vault_put(table, mode, key, record) do
    :ets.insert(table, {key, record})

    cond do
      mode == "aes_256_gcm_volatile_ram" ->
        :ok

      WallyWest.Storage.postgres?() ->
        _ = WallyWest.Storage.Postgres.put_vault_entry(key, record)
        broadcast_vault_invalidation(key)
        :ok

      true ->
        persist_dets(table, mode)
    end
  end

  defp persist_vault_delete(table, mode, key) do
    :ets.delete(table, key)

    cond do
      mode == "aes_256_gcm_volatile_ram" ->
        :ok

      WallyWest.Storage.postgres?() ->
        _ = WallyWest.Storage.Postgres.delete_vault_entry(key)
        broadcast_vault_invalidation(key)
        :ok

      true ->
        persist_dets(table, mode)
    end
  end

  defp persist_postgres_rows(rows) when is_list(rows) do
    Enum.each(rows, fn {k, v} ->
      _ = WallyWest.Storage.Postgres.put_vault_entry(k, v)
    end)

    broadcast_vault_invalidation(:all)
    :ok
  rescue
    error -> {:error, Exception.message(error)}
  end

  defp load_postgres_into(table) do
    entries =
      case WallyWest.Storage.Postgres.list_vault_entries() do
        {:ok, list} when is_list(list) -> list
        list when is_list(list) -> list
        _ -> []
      end

    Enum.each(entries, fn
      {k, v} -> :ets.insert(table, {k, v})
      %{key: k, value: v} -> :ets.insert(table, {k, v})
      _ -> :ok
    end)

    :ok
  end

  defp clear_postgres_vault(table) do
    if Code.ensure_loaded?(WallyWest.Storage.Postgres) and
         function_exported?(WallyWest.Storage.Postgres, :clear_vault_entries, 0) do
      _ = apply(WallyWest.Storage.Postgres, :clear_vault_entries, [])
    else
      local_keys = :ets.tab2list(table) |> Enum.map(&elem(&1, 0))

      remote_keys =
        case WallyWest.Storage.Postgres.list_vault_entries() do
          {:ok, list} when is_list(list) ->
            Enum.flat_map(list, fn
              {k, _} -> [k]
              %{key: k} -> [k]
              _ -> []
            end)

          list when is_list(list) ->
            Enum.flat_map(list, fn
              {k, _} -> [k]
              %{key: k} -> [k]
              _ -> []
            end)

          _ ->
            []
        end

      (local_keys ++ remote_keys)
      |> Enum.uniq()
      |> Enum.each(fn k ->
        _ = WallyWest.Storage.Postgres.delete_vault_entry(k)
      end)
    end

    :ok
  end

  defp broadcast_vault_invalidation(key) do
    if Code.ensure_loaded?(WallyWest.PubSub) and
         function_exported?(WallyWest.PubSub, :broadcast_invalidation, 1) do
      _ = WallyWest.PubSub.broadcast_invalidation(:integrations)

      case key do
        {:system, :storage_config} ->
          _ = WallyWest.PubSub.broadcast_invalidation(:tiered_storage)

        {:system, :ui_config} ->
          _ = WallyWest.PubSub.broadcast_invalidation(:system_ui)

        {:system, :mcp_config} ->
          _ = WallyWest.PubSub.broadcast_invalidation(:mcp)

        :all ->
          _ = WallyWest.PubSub.broadcast_invalidation(:tiered_storage)
          _ = WallyWest.PubSub.broadcast_invalidation(:system_ui)
          _ = WallyWest.PubSub.broadcast_invalidation(:mcp)

        _ ->
          :ok
      end
    end

    :ok
  end

  defp dets_enabled? do
    path = store_path()
    is_binary(path) and path != ""
  end

  defp dets_open? do
    dets_enabled?() and :dets.info(@dets_table) != :undefined
  end

  defp open_dets do
    if dets_enabled?() do
      path = store_path()

      case File.mkdir_p(Path.dirname(path)) do
        :ok ->
          enforce_chmod_600(path)

          case :dets.open_file(@dets_table, [
                 {:file, String.to_charlist(path)},
                 {:type, :set},
                 {:repair, true}
               ]) do
            {:ok, _} ->
              enforce_chmod_600(path)
              :ok

            {:error, reason} ->
              {:error, reason}
          end

        {:error, reason} ->
          {:error, reason}
      end
    else
      :disabled
    end
  end

  defp persist_dets(_table, "aes_256_gcm_volatile_ram"), do: :ok

  defp persist_dets(table, _mode) do
    if dets_open?() do
      rows = :ets.tab2list(table)
      live_keys = MapSet.new(rows, &elem(&1, 0))

      case :dets.insert(@dets_table, rows) do
        :ok ->
          orphan_keys =
            :dets.foldl(
              fn {k, _v}, acc ->
                if MapSet.member?(live_keys, k), do: acc, else: [k | acc]
              end,
              [],
              @dets_table
            )

          Enum.each(orphan_keys, fn k -> _ = :dets.delete(@dets_table, k) end)

          case :dets.sync(@dets_table) do
            :ok ->
              enforce_chmod_600(store_path())
              :ok

            {:error, reason} ->
              Logger.error("integrations dets sync failed: #{inspect(reason)}")
              {:error, reason}
          end

        {:error, reason} ->
          Logger.error("integrations dets insert failed: #{inspect(reason)}")
          {:error, reason}
      end
    else
      :ok
    end
  end

  defp load_dets_into(table) do
    if dets_open?() do
      rows = :dets.foldl(fn row, acc -> [row | acc] end, [], @dets_table)
      Enum.each(rows, &:ets.insert(table, &1))
    end

    :ok
  end

  defp clear_dets do
    if dets_open?() do
      :dets.delete_all_objects(@dets_table)
      :dets.sync(@dets_table)
      enforce_chmod_600(store_path())
    end

    :ok
  end

  defp enforce_chmod_600(path) when is_binary(path) do
    dir = Path.dirname(path)
    expanded_dir = Path.expand(dir)

    shared_roots = [
      "/",
      "/tmp",
      "/var/tmp",
      Path.expand(System.tmp_dir!()),
      Path.expand(WallyWest.Sandbox.work_dir())
    ]

    if expanded_dir not in shared_roots and File.dir?(dir) do
      _ = File.chmod(dir, 0o700)
    end

    if File.exists?(path) do
      _ = File.chmod(path, 0o600)
    end

    :ok
  end

  defp truthy?(true), do: true
  defp truthy?("true"), do: true
  defp truthy?(_), do: false

  defp blank(nil), do: nil

  defp blank(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  defp blank(_), do: nil
end
