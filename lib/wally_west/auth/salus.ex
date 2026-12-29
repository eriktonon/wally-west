defmodule WallyWest.Auth.Salus do
  @moduledoc """
  Integração nativa (zero dependências Hex extras) com a API **Salus IAM Auth**
  (runtime `sovereign-iam`, OAuth 2.1 / OIDC `EdDSA` + PQC composto `Ed25519+ML-DSA-65`).

  Responsabilidades:
  1. Cache ETS de JWKS (`/.well-known/jwks.json`) para verificação local `Ed25519` (`:crypto`).
  2. Verificação de tokens S2S compostos 4-partes (`SovereignHybridPQC`) via introspecção
     fail-closed no Salus (`/oauth2/introspect`) com cache curto de token de serviço.
  3. Proxy/emissão de tokens (`client_credentials` e RFC 8693 `token-exchange`),
     revogação e verificação para a API de token exposta pelo Wally West (`/api/v1/auth/*`).
  4. BFF de sessão Phantom Cookie (`login_user/2`, `verify_phantom_session/2`, `logout_session/2`)
     com cache ETS de 15s indexado por `SHA-256(raw_sid)` e diagnóstico das 6 sondas (`check_connectivity/1`).
  """

  use GenServer

  @table :wally_salus_cache
  @jwks_ttl_ms 300_000
  @jwks_refetch_cooldown_ms 15_000
  @phantom_ttl_ms 15_000
  @connectivity_ttl_ms 3_000
  @default_session_ttl_s 28_800
  @http_timeout_ms 5_000
  @default_scopes "wally:api wally:pipelines:read wally:pipelines:write wally:runs:trigger"
  @users_admin_scopes "iam:admin iam:users:read iam:users:write"
  @uuid_regex ~r/\A[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z/

  # --- Supervision & Cache ---

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  @impl true
  def init(:ok) do
    _ = ensure_table()
    {:ok, %{}}
  end

  defp ensure_table do
    case :ets.whereis(@table) do
      :undefined ->
        try do
          :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
        rescue
          ArgumentError -> @table
        end

      tid ->
        tid
    end
  end

  def reset_cache do
    ensure_table()
    :ets.delete_all_objects(@table)
    :ok
  end

  # --- Configuração ---

  def config(env \\ System.get_env()) when is_map(env) do
    admin_token_configured? = is_binary(blank(Map.get(env, "WALLY_ADMIN_TOKEN")))

    case WallyWest.Integrations.resolve_iam_config(env) do
      {:ui, %{provider: "salus", enabled: true} = rec} ->
        WallyWest.Auth.Provider.build_salus_cfg_from_record(rec, "ui", admin_token_configured?)

      {:ui, _other} ->
        %{
          configured?: false,
          required?: false,
          issuer: nil,
          base_url: nil,
          tenant_slug: "default",
          audience: "wally-west-api",
          control_plane_audience: "sovereign-iam-api",
          client_id: nil,
          client_secret: nil,
          s2s_configured?: false,
          admin_token_configured?: admin_token_configured?
        }

      :env_or_none ->
        env_only_config(env)
    end
  end

  def env_only_config(env \\ System.get_env()) when is_map(env) do
    raw_issuer = blank(Map.get(env, "WALLY_SALUS_ISSUER_URL"))
    clean_issuer = raw_issuer && String.trim_trailing(raw_issuer, "/")
    {base_url, parsed_slug} = parse_issuer_parts(clean_issuer)
    tenant_slug = parsed_slug || blank(Map.get(env, "WALLY_SALUS_TENANT_SLUG")) || "default"

    client_id = blank(Map.get(env, "WALLY_SALUS_CLIENT_ID"))
    client_secret = blank(Map.get(env, "WALLY_SALUS_CLIENT_SECRET"))
    audience = blank(Map.get(env, "WALLY_SALUS_AUDIENCE")) || "wally-west-api"
    admin_token_configured? = is_binary(blank(Map.get(env, "WALLY_ADMIN_TOKEN")))

    control_plane_aud =
      blank(Map.get(env, "WALLY_SALUS_CONTROL_PLANE_AUDIENCE")) || "sovereign-iam-api"

    required? =
      String.downcase(Map.get(env, "WALLY_SALUS_REQUIRED", "false") || "false") in [
        "true",
        "1",
        "yes"
      ]

    %{
      configured?: is_binary(clean_issuer),
      required?: required?,
      issuer: clean_issuer,
      base_url: base_url,
      tenant_slug: tenant_slug,
      audience: audience,
      control_plane_audience: control_plane_aud,
      client_id: client_id,
      client_secret: client_secret,
      s2s_configured?:
        is_binary(clean_issuer) and is_binary(client_id) and is_binary(client_secret),
      admin_token_configured?: admin_token_configured?
    }
  end

  def parse_issuer_parts(nil), do: {nil, nil}

  def parse_issuer_parts(clean_issuer) when is_binary(clean_issuer) do
    case String.split(clean_issuer, "/t/", parts: 2) do
      [prefix, rest] when prefix != "" and rest != "" ->
        slug = rest |> String.split("/", parts: 2) |> List.first() |> blank()
        {String.trim_trailing(prefix, "/"), slug}

      _ ->
        uri = URI.parse(clean_issuer)

        origin =
          if is_binary(uri.scheme) and is_binary(uri.host) do
            default_port = URI.default_port(uri.scheme)

            port_part =
              if is_integer(uri.port) and uri.port != default_port do
                ":#{uri.port}"
              else
                ""
              end

            "#{uri.scheme}://#{uri.host}#{port_part}"
          else
            clean_issuer
          end

        {origin, nil}
    end
  end

  def configured?(env \\ System.get_env()), do: config(env).configured?
  def required?(env \\ System.get_env()), do: config(env).required?

  def status(env \\ System.get_env()) when is_map(env) do
    WallyWest.Auth.Provider.status(env: env)
  end

  def auth_mode(env \\ System.get_env()) when is_map(env) do
    WallyWest.Auth.Provider.auth_mode(WallyWest.Auth.Provider.active_config(env))
  end

  # --- BFF Phantom Session (Login, Sessão, Logout & Conectividade) ---

  @doc """
  Autentica credenciais humanas no Salus IAM (`/authn/login`), captura o cookie
  Phantom `sovereign_iam_sid`, armazena `principal` em cache ETS por 15s sob
  `{:phantom_session, sha256(raw_sid)}` e retorna metadados para emissão do cookie
  same-origin `wally_salus_sid`.
  """
  def login_user(params, opts \\ [])

  def login_user(params, opts) when is_map(params) do
    env = Keyword.get(opts, :env, System.get_env())
    cfg = Keyword.get(opts, :cfg) || config(env)

    email = blank(params["email"])
    raw_password = params["password"]

    password_valid? =
      is_binary(raw_password) and String.trim(raw_password) != ""

    cond do
      not is_binary(email) or not password_valid? ->
        {:error, :credentials_required}

      not cfg.configured? ->
        {:error, :salus_not_configured}

      true ->
        base_payload = %{"email" => email, "password" => raw_password}
        totp = blank(params["totp_code"])

        payload =
          case totp do
            nil -> base_payload
            code -> Map.put(base_payload, "totp_code", code)
          end

        do_salus_login(cfg, payload, [], true, is_binary(totp))
    end
  end

  def login_user(_other, _opts), do: {:error, :credentials_required}

  defp do_salus_login(cfg, payload, extra_headers, allow_bot_retry?, has_totp?) do
    case http_post_json_with_headers(cfg.issuer <> "/authn/login", payload, extra_headers) do
      {:ok, 200, resp_headers, resp} ->
        case extract_salus_cookie(resp_headers, resp) do
          {:ok, raw_sid, ttl_seconds} ->
            principal = normalize_principal(resp)
            cache_phantom_session(raw_sid, principal)

            {:ok,
             %{
               raw_sid: raw_sid,
               principal: principal,
               session: resp["session"],
               max_age: ttl_seconds
             }}

          :error ->
            {:error, {:salus_upstream_error, 200}}
        end

      {:ok, 401, _headers, resp} ->
        {:error, classify_login_401(resp, has_totp?)}

      {:ok, 403, _headers, resp} ->
        if resp["error"] == "BOT_ATTESTATION_REQUIRED" do
          if allow_bot_retry? do
            case obtain_tier0_bot_attestation(cfg) do
              {:ok, attestation_token} ->
                do_salus_login(
                  cfg,
                  payload,
                  [{"x-bot-attestation", attestation_token}],
                  false,
                  has_totp?
                )

              :error ->
                {:error, :bot_attestation_required}
            end
          else
            {:error, :bot_attestation_required}
          end
        else
          {:error, :invalid_credentials}
        end

      {:ok, 423, _headers, _resp} ->
        {:error, :account_locked}

      {:ok, 429, _headers, _resp} ->
        {:error, :rate_limited}

      {:ok, status, _headers, _resp} ->
        {:error, {:salus_upstream_error, status}}

      {:error, reason} ->
        {:error, {:salus_unreachable, reason}}
    end
  end

  defp classify_login_401(resp, has_totp?) when is_map(resp) do
    err_code = to_string(resp["error"] || "")
    msg = String.downcase(to_string(resp["message"] || resp["error_description"] || ""))

    cond do
      not has_totp? and
          (err_code == "MFA_TOTP_REQUIRED" or
             String.contains?(msg, "totp mfa code required") or
             String.contains?(msg, "totp required")) ->
        :mfa_totp_required

      has_totp? and
          (err_code == "INVALID_TOTP_CODE" or
             String.contains?(msg, "invalid totp")) ->
        :invalid_totp_code

      err_code == "MFA_TOTP_REQUIRED" ->
        :mfa_totp_required

      err_code == "INVALID_TOTP_CODE" ->
        :invalid_totp_code

      true ->
        :invalid_credentials
    end
  end

  defp obtain_tier0_bot_attestation(cfg) do
    challenge_url = cfg.base_url <> "/api/v1/defense/challenge"
    verify_url = cfg.base_url <> "/api/v1/defense/verify"

    challenge_req = %{
      "tenant_slug" => cfg.tenant_slug,
      "action" => "authn_login",
      "client_capabilities" => ["hmac_nonce_v1"]
    }

    with {:ok, 200, ch} <- http_post_json(challenge_url, challenge_req, []),
         cid when is_binary(cid) <- blank(ch["challenge_id"]),
         nonce when is_binary(nonce) <- blank(ch["nonce_b64u"]),
         verify_req = %{
           "challenge_id" => cid,
           "tenant_slug" => cfg.tenant_slug,
           "action" => "authn_login",
           "proof" => %{
             "kind" => "hmac_nonce_v1",
             "nonce_b64u" => nonce,
             "hmac_tag_b64u" => ch["hmac_tag_b64u"] || ""
           }
         },
         {:ok, 200, ver} <- http_post_json(verify_url, verify_req, []),
         tok when is_binary(tok) <- blank(ver["attestation_token"]) do
      {:ok, tok}
    else
      _ -> :error
    end
  end

  @doc """
  Valida uma sessão Phantom (`raw_sid`) consultando o cache ETS `{:phantom_session, sha256(raw_sid)}`
  (TTL 15s) ou fazendo fallback para `GET {issuer}/authn/me`.
  """
  def verify_phantom_session(raw_sid, opts \\ [])

  def verify_phantom_session(raw_sid, opts) when is_binary(raw_sid) do
    env = Keyword.get(opts, :env, System.get_env())
    cfg = Keyword.get(opts, :cfg) || config(env)
    trimmed = String.trim(raw_sid)

    if not cfg.configured? or not safe_cookie_token?(trimmed) do
      {:error, :unauthorized}
    else
      ensure_table()
      now_ms = System.monotonic_time(:millisecond)
      cache_key = {:phantom_session, sid_hash(trimmed)}

      case :ets.lookup(@table, cache_key) do
        [{^cache_key, cached_principal, expires_at}] when expires_at > now_ms ->
          {:ok, cached_principal}

        _ ->
          case http_get_json_with_headers(cfg.issuer <> "/authn/me", [
                 {"cookie", "sovereign_iam_sid=" <> trimmed}
               ]) do
            {:ok, 200, resp} when is_map(resp) ->
              principal = normalize_principal(resp)
              :ets.insert(@table, {cache_key, principal, now_ms + @phantom_ttl_ms})
              {:ok, principal}

            _ ->
              :ets.delete(@table, cache_key)
              {:error, :unauthorized}
          end
      end
    end
  end

  def verify_phantom_session(_other, _opts), do: {:error, :unauthorized}

  @doc """
  Revoga a sessão Phantom localmente no ETS e best-effort no Salus (`/authn/logout`).
  """
  def logout_session(raw_sid, opts \\ [])

  def logout_session(raw_sid, opts) when is_binary(raw_sid) do
    env = Keyword.get(opts, :env, System.get_env())
    cfg = Keyword.get(opts, :cfg) || config(env)
    trimmed = String.trim(raw_sid)

    ensure_table()

    if trimmed != "" do
      :ets.delete(@table, {:phantom_session, sid_hash(trimmed)})

      if cfg.configured? and safe_cookie_token?(trimmed) do
        _ =
          http_post_json(
            cfg.issuer <> "/authn/logout",
            %{},
            [{"cookie", "sovereign_iam_sid=" <> trimmed}]
          )
      end
    end

    :ok
  end

  def logout_session(_other, _opts), do: :ok

  # --- Proxy BFF de Gestão de Usuários & Permissões (Salus IAM Tenants Users API) ---

  @doc """
  Lista usuários e roles do tenant ativo no Salus IAM (`GET /api/v1/tenants/{tenant_id}/users`).
  """
  def list_users(opts \\ []) do
    env = Keyword.get(opts, :env, System.get_env())
    cfg = config(env)

    with true <- cfg.configured? || {:error, :salus_not_configured},
         {:ok, tenant_id, auth_headers} <- resolve_users_upstream(cfg, env, opts) do
      url =
        "#{cfg.base_url}/api/v1/tenants/#{URI.encode_www_form(tenant_id)}/users" <>
          build_users_query(Keyword.get(opts, :query_params, %{}))

      case http_get_json_with_headers(url, auth_headers) do
        {:ok, 200, resp} -> {:ok, 200, resp}
        {:ok, status, resp} -> {:error, {:salus_http, status, resp}}
        {:error, reason} -> {:error, {:salus_unreachable, reason}}
      end
    end
  end

  @doc """
  Cria usuário e atribui roles no tenant ativo (`POST /api/v1/tenants/{tenant_id}/users`).
  """
  def create_user(params, opts \\ []) when is_map(params) do
    env = Keyword.get(opts, :env, System.get_env())
    cfg = config(env)

    with true <- cfg.configured? || {:error, :salus_not_configured},
         {:ok, tenant_id, auth_headers} <- resolve_users_upstream(cfg, env, opts) do
      url = "#{cfg.base_url}/api/v1/tenants/#{URI.encode_www_form(tenant_id)}/users"

      case http_post_json(url, params, auth_headers) do
        {:ok, status, resp} when status in [200, 201] -> {:ok, status, resp}
        {:ok, status, resp} -> {:error, {:salus_http, status, resp}}
        {:error, reason} -> {:error, {:salus_unreachable, reason}}
      end
    end
  end

  @doc """
  Atualiza roles, status, display_name ou senha/MFA de um usuário (`PATCH /api/v1/tenants/{tenant_id}/users/{id}`)
  e invalida entradas `:phantom_session` no ETS para efeito RBAC imediato.
  """
  def update_user(principal_id, params, opts \\ []) when is_map(params) do
    env = Keyword.get(opts, :env, System.get_env())
    cfg = config(env)

    with true <- valid_uuid?(principal_id) || {:error, :invalid_principal_id},
         true <- cfg.configured? || {:error, :salus_not_configured},
         {:ok, tenant_id, auth_headers} <- resolve_users_upstream(cfg, env, opts) do
      url =
        "#{cfg.base_url}/api/v1/tenants/#{URI.encode_www_form(tenant_id)}/users/#{URI.encode_www_form(principal_id)}"

      case http_patch_json(url, params, auth_headers) do
        {:ok, status, resp} when status in [200, 201] ->
          purge_phantom_sessions()
          {:ok, 200, resp}

        {:ok, status, resp} ->
          {:error, {:salus_http, status, resp}}

        {:error, reason} ->
          {:error, {:salus_unreachable, reason}}
      end
    end
  end

  @doc """
  Desativa/remove um usuário do tenant (`DELETE /api/v1/tenants/{tenant_id}/users/{id}`)
  e invalida entradas `:phantom_session` no ETS.
  """
  def delete_user(principal_id, opts \\ []) do
    env = Keyword.get(opts, :env, System.get_env())
    cfg = config(env)

    with true <- valid_uuid?(principal_id) || {:error, :invalid_principal_id},
         true <- cfg.configured? || {:error, :salus_not_configured},
         {:ok, tenant_id, auth_headers} <- resolve_users_upstream(cfg, env, opts) do
      url =
        "#{cfg.base_url}/api/v1/tenants/#{URI.encode_www_form(tenant_id)}/users/#{URI.encode_www_form(principal_id)}"

      case http_delete_json(url, auth_headers) do
        {:ok, status, resp} when status in [200, 204] ->
          purge_phantom_sessions()

          payload =
            if status == 204 or Map.has_key?(resp, "raw") do
              %{"deleted" => true, "principal_id" => principal_id}
            else
              resp
            end

          {:ok, 200, payload}

        {:ok, status, resp} ->
          {:error, {:salus_http, status, resp}}

        {:error, reason} ->
          {:error, {:salus_unreachable, reason}}
      end
    end
  end

  def valid_uuid?(val) when is_binary(val), do: Regex.match?(@uuid_regex, val)
  def valid_uuid?(_), do: false

  defp purge_phantom_sessions do
    ensure_table()
    :ets.match_delete(@table, {{:phantom_session, :_}, :_, :_})
    :ok
  end

  defp build_users_query(qp) when is_map(qp) do
    filtered =
      qp
      |> Map.take(["page", "limit"])
      |> Enum.reject(fn {_k, v} -> blank(to_string(v || "")) == nil end)
      |> Map.new()

    if map_size(filtered) == 0, do: "", else: "?" <> URI.encode_query(filtered)
  end

  defp build_users_query(_), do: ""

  defp resolve_users_upstream(cfg, env, opts) do
    raw_sid = blank(Keyword.get(opts, :raw_sid))
    opt_tid = blank(Keyword.get(opts, :tenant_id)) || blank(Map.get(env, "WALLY_SALUS_TENANT_ID"))

    if is_binary(raw_sid) and safe_cookie_token?(raw_sid) do
      headers = [{"cookie", "sovereign_iam_sid=" <> raw_sid}]

      tid =
        if valid_uuid?(opt_tid) do
          opt_tid
        else
          case verify_phantom_session(raw_sid, env: env) do
            {:ok, p} -> blank(p["tenant_id"])
            _ -> nil
          end
        end

      if valid_uuid?(tid) do
        {:ok, tid, headers}
      else
        resolve_tenant_id_from_api(cfg, headers)
      end
    else
      resolve_s2s_users_upstream(cfg, env, opts, opt_tid)
    end
  end

  defp resolve_s2s_users_upstream(cfg, env, opts, opt_tid) do
    caller_bearer = blank(Keyword.get(opts, :bearer_token))

    service_token_res =
      if cfg.s2s_configured? do
        get_service_bearer(cfg, env, @users_admin_scopes)
      else
        if is_binary(caller_bearer),
          do: {:ok, caller_bearer},
          else: {:error, :client_credentials_required}
      end

    case service_token_res do
      {:ok, bearer} ->
        headers = [{"authorization", "Bearer " <> bearer}]

        tid =
          cond do
            valid_uuid?(opt_tid) ->
              opt_tid

            valid_uuid?(extract_jwt_claim(bearer, "tenant_id")) ->
              extract_jwt_claim(bearer, "tenant_id")

            is_binary(caller_bearer) and
                valid_uuid?(extract_jwt_claim(caller_bearer, "tenant_id")) ->
              extract_jwt_claim(caller_bearer, "tenant_id")

            true ->
              nil
          end

        if valid_uuid?(tid) do
          {:ok, tid, headers}
        else
          resolve_tenant_id_via_introspect_or_tenants(cfg, bearer, headers)
        end

      {:error, {:salus_rejected, status, code}} ->
        {:error, {:salus_http, status, %{"error" => code}}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp resolve_tenant_id_via_introspect_or_tenants(cfg, bearer, headers) do
    ensure_table()
    now_ms = System.monotonic_time(:millisecond)
    cache_key = {:resolved_tenant_id, cfg.issuer}

    case :ets.lookup(@table, cache_key) do
      [{^cache_key, cached_tid, expires_at}] when expires_at > now_ms ->
        {:ok, cached_tid, headers}

      _ ->
        introspected_tid =
          case http_post_json(cfg.issuer <> "/oauth2/introspect", %{"token" => bearer}, headers) do
            {:ok, 200, %{"tenant_id" => tid}} when is_binary(tid) ->
              if valid_uuid?(tid), do: tid, else: nil

            _ ->
              nil
          end

        if valid_uuid?(introspected_tid) do
          :ets.insert(@table, {cache_key, introspected_tid, now_ms + @jwks_ttl_ms})
          {:ok, introspected_tid, headers}
        else
          resolve_tenant_id_from_api(cfg, headers)
        end
    end
  end

  defp resolve_tenant_id_from_api(cfg, headers) do
    ensure_table()
    now_ms = System.monotonic_time(:millisecond)
    cache_key = {:resolved_tenant_id, cfg.issuer}

    case http_get_json_with_headers(cfg.base_url <> "/api/v1/tenants", headers) do
      {:ok, 200, %{"data" => list}} when is_list(list) ->
        matched =
          Enum.find(list, &(&1["slug"] == cfg.tenant_slug)) || List.first(list)

        tid = is_map(matched) && (matched["id"] || matched["tenant_id"])

        if valid_uuid?(tid) do
          :ets.insert(@table, {cache_key, tid, now_ms + @jwks_ttl_ms})
          {:ok, tid, headers}
        else
          {:error, {:salus_http, 404, %{"error" => "NOT_FOUND"}}}
        end

      {:ok, status, resp} ->
        {:error, {:salus_http, status, resp}}

      {:error, reason} ->
        {:error, {:salus_unreachable, reason}}
    end
  end

  defp extract_jwt_claim(token, claim_key) when is_binary(token) do
    case String.split(token, ".") do
      [_hdr, payload_b64 | rest] when rest != [] ->
        with {:ok, json} <- Base.url_decode64(payload_b64, padding: false),
             {:ok, map} when is_map(map) <- Jason.decode(json) do
          map[claim_key]
        else
          _ -> nil
        end

      _ ->
        nil
    end
  end

  @doc """
  Executa diagnóstico ativo de conectividade com as 6 sondas do Salus IAM Auth,
  sem jamais expor `client_secret` ou `access_token`.
  """
  def check_connectivity(opts \\ []) do
    env = Keyword.get(opts, :env, System.get_env())
    force? = Keyword.get(opts, :force?, false)
    cfg = Keyword.get(opts, :cfg) || config(env)
    checked_at = DateTime.utc_now() |> DateTime.to_iso8601()

    if not cfg.configured? do
      %{
        "overall_status" => "unconfigured",
        "checked_at" => checked_at,
        "total_latency_ms" => 0,
        "salus_configured" => false,
        "salus_base_url" => cfg.base_url,
        "salus_issuer" => cfg.issuer,
        "salus_tenant_slug" => cfg.tenant_slug,
        "salus_audience" => cfg.audience,
        "s2s_client_id" => cfg.client_id,
        "s2s_client_configured" => false,
        "probes" => []
      }
    else
      ensure_table()
      now_ms = System.monotonic_time(:millisecond)
      cache_key = {:connectivity, cfg.issuer}

      case :ets.lookup(@table, cache_key) do
        [{^cache_key, cached_report, expires_at}] when not force? and expires_at > now_ms ->
          cached_report

        _ ->
          report = run_connectivity_probes(cfg, env, checked_at)

          :ets.insert(
            @table,
            {cache_key, report, System.monotonic_time(:millisecond) + @connectivity_ttl_ms}
          )

          report
      end
    end
  end

  defp run_connectivity_probes(cfg, env, checked_at) do
    t0 = System.monotonic_time(:millisecond)

    liveness =
      run_timed_probe("liveness", "Liveness & KATs PQC (/health)", fn ->
        case http_get_json(cfg.base_url <> "/health") do
          {:ok, 200, %{"status" => "ok"} = b} ->
            tls_detail =
              case b["active_suites"] do
                suites when is_list(suites) ->
                  tls_pqc? =
                    Enum.any?(suites, fn s ->
                      is_binary(s) and
                        (String.contains?(s, "ML-KEM") or String.contains?(s, "MLKEM"))
                    end)

                  ", tls_pqc=#{inspect(tls_pqc?)}"

                _ ->
                  ""
              end

            {true, 200,
             "version=#{b["version"] || "n/a"}, pqc_kat_verified=#{inspect(b["pqc_kat_verified"])}#{tls_detail}"}

          {:ok, status, b} ->
            {false, status, "status=#{inspect(b["status"])} (HTTP #{status})"}

          {:error, reason} ->
            {false, nil, "Inacessível (#{format_reason(reason)})"}
        end
      end)

    readiness =
      run_timed_probe("readiness", "Readiness PG16 & Vault (/ready)", fn ->
        case http_get_json(cfg.base_url <> "/ready") do
          {:ok, 200, %{"ready" => true} = b} ->
            {true, 200,
             "postgres_ok=#{inspect(b["postgres_ok"])}, vault_ok=#{inspect(b["vault_ok"])}, outbox_lag_events=#{inspect(b["outbox_lag_events"] || 0)}"}

          {:ok, status, b} ->
            {false, status,
             "ready=#{inspect(b["ready"])}, postgres_ok=#{inspect(b["postgres_ok"])}, vault_ok=#{inspect(b["vault_ok"])}"}

          {:error, reason} ->
            {false, nil, "Inacessível (#{format_reason(reason)})"}
        end
      end)

    oidc_discovery =
      run_timed_probe(
        "oidc_discovery",
        "OIDC Discovery (/.well-known/openid-configuration)",
        fn ->
          case http_get_json(cfg.issuer <> "/.well-known/openid-configuration") do
            {:ok, 200, %{"issuer" => iss}} when is_binary(iss) and iss != "" ->
              {true, 200, "issuer=#{iss}"}

            {:ok, status, _b} ->
              {false, status, "Metadados OIDC ausentes ou inválidos (HTTP #{status})"}

            {:error, reason} ->
              {false, nil, "Inacessível (#{format_reason(reason)})"}
          end
        end
      )

    jwks_eddsa =
      run_timed_probe("jwks_eddsa", "JWKS EdDSA (/.well-known/jwks.json)", fn ->
        case http_get_json(cfg.issuer <> "/.well-known/jwks.json") do
          {:ok, 200, %{"keys" => keys}} when is_list(keys) and keys != [] ->
            {true, 200, "#{length(keys)} chave(s) EdDSA ativa(s)"}

          {:ok, 200, %{"keys" => []}} ->
            {false, 200, "0 chaves EdDSA publicadas"}

          {:ok, status, _b} ->
            {false, status, "Falha ao carregar JWKS EdDSA (HTTP #{status})"}

          {:error, reason} ->
            {false, nil, "Inacessível (#{format_reason(reason)})"}
        end
      end)

    jwks_pqc =
      run_timed_probe("jwks_pqc", "JWKS PQC Composto (/.well-known/pqc-jwks.json)", fn ->
        case http_get_json(cfg.issuer <> "/.well-known/pqc-jwks.json") do
          {:ok, 200, %{"keys" => keys}} when is_list(keys) and keys != [] ->
            suites =
              keys
              |> Enum.map(&(&1["alg"] || &1["suite_id"] || &1["kty"]))
              |> Enum.reject(&is_nil/1)
              |> Enum.uniq()
              |> Enum.join(", ")

            {true, 200, "#{length(keys)} chave(s) PQC (#{suites})"}

          {:ok, 200, %{"keys" => []}} ->
            {false, 200, "0 chaves PQC publicadas"}

          {:ok, status, _b} ->
            {false, status, "Falha ao carregar PQC JWKS (HTTP #{status})"}

          {:error, reason} ->
            {false, nil, "Inacessível (#{format_reason(reason)})"}
        end
      end)

    s2s_handshake =
      if cfg.s2s_configured? do
        run_timed_probe("s2s_handshake", "Handshake S2S PQC (client_credentials)", fn ->
          case issue_token(
                 %{
                   "grant_type" => "client_credentials",
                   "scope" => "iam:authz:check",
                   "audience" => cfg.control_plane_audience
                 },
                 env: env,
                 cfg: cfg,
                 use_default_s2s?: true
               ) do
            {:ok, %{"access_token" => tok} = resp} when is_binary(tok) and tok != "" ->
              {true, 200,
               "format=#{resp["token_format"]}, expires_in=#{resp["expires_in"] || "n/a"}s"}

            {:error, {:salus_rejected, status, code}} ->
              {false, status, "Credenciais S2S rejeitadas (#{code})"}

            {:error, {:salus_upstream_error, status}} ->
              {false, status, "Erro upstream no token endpoint (HTTP #{status})"}

            {:error, {:salus_unreachable, reason}} ->
              {false, nil, "Inacessível (#{format_reason(reason)})"}

            {:error, reason} ->
              {false, nil, "Falha S2S (#{format_reason(reason)})"}
          end
        end)
      else
        %{
          "key" => "s2s_handshake",
          "label" => "Handshake S2S PQC (client_credentials)",
          "ok" => false,
          "http_status" => nil,
          "latency_ms" => 0,
          "detail" => "Credenciais S2S não configuradas"
        }
      end

    probes = [liveness, readiness, oidc_discovery, jwks_eddsa, jwks_pqc, s2s_handshake]
    total_latency_ms = max(System.monotonic_time(:millisecond) - t0, 0)

    overall_status =
      cond do
        not liveness["ok"] -> "unreachable"
        Enum.all?(probes, &(&1["ok"] == true)) -> "healthy"
        true -> "degraded"
      end

    %{
      "overall_status" => overall_status,
      "checked_at" => checked_at,
      "total_latency_ms" => total_latency_ms,
      "salus_configured" => true,
      "salus_base_url" => cfg.base_url,
      "salus_issuer" => cfg.issuer,
      "salus_tenant_slug" => cfg.tenant_slug,
      "salus_audience" => cfg.audience,
      "s2s_client_id" => cfg.client_id,
      "s2s_client_configured" => cfg.s2s_configured?,
      "probes" => probes
    }
  end

  defp run_timed_probe(key, label, fun) do
    t_start = System.monotonic_time(:millisecond)
    {ok?, http_status, detail} = fun.()
    latency_ms = max(System.monotonic_time(:millisecond) - t_start, 0)

    %{
      "key" => key,
      "label" => label,
      "ok" => ok?,
      "http_status" => http_status,
      "latency_ms" => latency_ms,
      "detail" => detail
    }
  end

  defp format_reason(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp format_reason(reason) when is_binary(reason), do: reason
  defp format_reason(reason), do: inspect(reason)

  defp cache_phantom_session(raw_sid, principal) do
    ensure_table()
    now_ms = System.monotonic_time(:millisecond)

    :ets.insert(
      @table,
      {{:phantom_session, sid_hash(raw_sid)}, principal, now_ms + @phantom_ttl_ms}
    )

    :ok
  end

  defp sid_hash(raw_sid) when is_binary(raw_sid) do
    :crypto.hash(:sha256, raw_sid) |> Base.encode16(case: :lower)
  end

  defp safe_cookie_token?(sid) when is_binary(sid) do
    sid != "" and byte_size(sid) <= 512 and
      not String.contains?(sid, [";", "\r", "\n", <<0>>])
  end

  defp safe_cookie_token?(_), do: false

  defp extract_salus_cookie(resp_headers, resp_map) when is_list(resp_headers) do
    set_cookies =
      for {k, v} <- resp_headers,
          String.downcase(to_string(k)) == "set-cookie",
          do: to_string(v)

    Enum.find_value(set_cookies, :error, fn header_val ->
      [first_part | attrs] = String.split(header_val, ";")

      case String.split(String.trim(first_part), "=", parts: 2) do
        ["sovereign_iam_sid", raw_val] ->
          sid = String.trim(raw_val)

          if safe_cookie_token?(sid) do
            {:ok, sid, resolve_cookie_ttl(attrs, resp_map)}
          else
            nil
          end

        _ ->
          nil
      end
    end)
  end

  defp resolve_cookie_ttl(attrs, resp_map) do
    header_max_age =
      Enum.find_value(attrs, fn attr ->
        case String.split(String.trim(attr), "=", parts: 2) do
          [k, v] ->
            if String.downcase(String.trim(k)) == "max-age" do
              case Integer.parse(String.trim(v)) do
                {n, ""} when n > 0 -> n
                _ -> nil
              end
            end

          _ ->
            nil
        end
      end)

    cond do
      is_integer(header_max_age) ->
        header_max_age

      is_map(resp_map) and is_map(resp_map["session"]) and
          is_binary(resp_map["session"]["expires_at"]) ->
        case DateTime.from_iso8601(resp_map["session"]["expires_at"]) do
          {:ok, exp_dt, _offset} ->
            max(DateTime.diff(exp_dt, DateTime.utc_now(), :second), 60)

          _ ->
            @default_session_ttl_s
        end

      true ->
        @default_session_ttl_s
    end
  end

  defp normalize_principal(resp) when is_map(resp) do
    src =
      case resp["principal"] do
        p when is_map(p) -> Map.merge(resp, p)
        _ -> resp
      end

    session =
      case resp["session"] do
        s when is_map(s) -> s
        _ -> %{}
      end

    pid = src["principal_id"] || src["sub"]
    email = src["email"]
    amr = normalize_str_list(src["amr"])

    mfa_totp_enabled =
      cond do
        is_boolean(src["mfa_totp_enabled"]) -> src["mfa_totp_enabled"]
        "otp" in amr or "totp" in amr -> true
        true -> false
      end

    %{
      "principal_id" => pid,
      "tenant_id" => src["tenant_id"],
      "email" => email,
      "display_name" => src["display_name"] || src["name"] || email || pid,
      "amr" => amr,
      "mfa_totp_enabled" => mfa_totp_enabled,
      "direct_roles" => normalize_str_list(src["direct_roles"] || src["roles"] || src["scope"]),
      "transport_pqc_suite" =>
        src["transport_pqc_suite"] || session["transport_pqc_suite"] || "http_lan"
    }
  end

  defp normalize_str_list(v) when is_list(v), do: Enum.map(v, &to_string/1)
  defp normalize_str_list(v) when is_binary(v), do: String.split(v, ~r/\s+/, trim: true)
  defp normalize_str_list(_), do: []

  # --- Emissão, Troca e Revogação de Tokens ---

  @doc """
  Emite ou troca um token via Salus IAM Auth (`/oauth2/token`).
  Aceita `client_credentials` (usando credenciais enviadas ou, quando `use_default_s2s?: true`,
  as credenciais S2S configuradas no ambiente do Wally West) e RFC 8693 `token-exchange`.
  """
  def issue_token(params, opts \\ []) when is_map(params) do
    env = Keyword.get(opts, :env, System.get_env())
    cfg = Keyword.get(opts, :cfg) || config(env)
    use_default_s2s? = Keyword.get(opts, :use_default_s2s?, false)

    if not cfg.configured? do
      {:error, :salus_not_configured}
    else
      grant_type =
        blank(params["grant_type"]) || "client_credentials"

      client_id =
        blank(params["client_id"]) || if(use_default_s2s?, do: cfg.client_id, else: nil)

      client_secret =
        blank(params["client_secret"]) || if(use_default_s2s?, do: cfg.client_secret, else: nil)

      scope = blank(params["scope"]) || @default_scopes
      audience = blank(params["audience"]) || cfg.audience

      if not is_binary(client_id) or not is_binary(client_secret) do
        {:error, :client_credentials_required}
      else
        payload =
          build_token_payload(grant_type, client_id, client_secret, scope, audience, params)

        case payload do
          {:ok, body} ->
            case http_post_json(cfg.issuer <> "/oauth2/token", body, []) do
              {:ok, 200, resp} ->
                base_issued = %{
                  "access_token" => resp["access_token"],
                  "token_type" => resp["token_type"] || "Bearer",
                  "expires_in" => resp["expires_in"],
                  "scope" => resp["scope"] || scope,
                  "token_format" =>
                    resp["token_format"] || detect_token_format(resp["access_token"]),
                  "issuer" => cfg.issuer,
                  "audience" => audience
                }

                enriched =
                  base_issued
                  |> maybe_put_non_nil("issued_token_type", blank(resp["issued_token_type"]))
                  |> maybe_put_non_nil("suite_id", blank(resp["suite_id"]))

                {:ok, enriched}

              {:ok, status, resp} when status in [400, 401, 403] ->
                {:error, {:salus_rejected, status, resp["error"] || "unauthorized"}}

              {:ok, status, _resp} ->
                {:error, {:salus_upstream_error, status}}

              {:error, reason} ->
                {:error, {:salus_unreachable, reason}}
            end

          {:error, reason} ->
            {:error, reason}
        end
      end
    end
  end

  defp build_token_payload(
         "client_credentials",
         client_id,
         client_secret,
         scope,
         audience,
         params
       ) do
    base = %{
      "grant_type" => "client_credentials",
      "client_id" => client_id,
      "client_secret" => client_secret,
      "scope" => scope,
      "audience" => audience
    }

    {:ok, maybe_put_non_nil(base, "requested_token_type", blank(params["requested_token_type"]))}
  end

  defp build_token_payload(
         "urn:ietf:params:oauth:grant-type:token-exchange",
         client_id,
         client_secret,
         scope,
         audience,
         params
       ) do
    case blank(params["subject_token"]) do
      token when is_binary(token) ->
        base = %{
          "grant_type" => "urn:ietf:params:oauth:grant-type:token-exchange",
          "client_id" => client_id,
          "client_secret" => client_secret,
          "subject_token" => token,
          "subject_token_type" =>
            blank(params["subject_token_type"]) ||
              "urn:ietf:params:oauth:token-type:access_token",
          "scope" => scope,
          "audience" => audience
        }

        {:ok,
         maybe_put_non_nil(base, "requested_token_type", blank(params["requested_token_type"]))}

      nil ->
        {:error, :subject_token_required}
    end
  end

  defp build_token_payload(_unsupported, _cid, _csec, _scope, _aud, _params) do
    {:error, :unsupported_grant_type}
  end

  defp maybe_put_non_nil(map, _key, nil), do: map
  defp maybe_put_non_nil(map, key, val), do: Map.put(map, key, val)

  @doc """
  Introspecção via Salus IAM Auth (`/oauth2/introspect`).
  """
  def introspect_token(token, opts \\ []) when is_binary(token) do
    env = Keyword.get(opts, :env, System.get_env())
    cfg = Keyword.get(opts, :cfg) || config(env)

    with true <- cfg.configured? || {:error, :salus_not_configured},
         {:ok, service_bearer} <- get_introspect_bearer(cfg, env),
         {:ok, 200, resp} <-
           http_post_json(
             cfg.issuer <> "/oauth2/introspect",
             %{"token" => token},
             [{"authorization", "Bearer " <> service_bearer}]
           ) do
      {:ok, enrich_active_introspection(resp, token)}
    else
      {:ok, status, _resp} -> {:error, {:salus_upstream_error, status}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp enrich_active_introspection(%{"active" => true} = resp, token) when is_binary(token) do
    case String.split(token, ".") do
      [_hdr_b64, payload_b64 | rest] when length(rest) in [1, 2] ->
        signed_claims = decode_jwt_payload_map(payload_b64)

        Enum.reduce(["aud", "iss", "nbf", "iat", "jti", "sub", "scope"], resp, fn key, acc ->
          if is_nil(Map.get(acc, key)) and not is_nil(Map.get(signed_claims, key)) do
            Map.put(acc, key, Map.get(signed_claims, key))
          else
            acc
          end
        end)

      _ ->
        resp
    end
  end

  defp enrich_active_introspection(resp, _token), do: resp

  defp decode_jwt_payload_map(payload_b64) when is_binary(payload_b64) do
    with {:ok, raw} <- Base.url_decode64(payload_b64, padding: false),
         {:ok, map} when is_map(map) <- Jason.decode(raw) do
      map
    else
      _ -> %{}
    end
  end

  @doc """
  Revoga um token no Salus IAM Auth (`/oauth2/revoke`).
  """
  def revoke_token(token, opts \\ []) when is_binary(token) do
    env = Keyword.get(opts, :env, System.get_env())
    cfg = Keyword.get(opts, :cfg) || config(env)

    with true <- cfg.configured? || {:error, :salus_not_configured},
         {:ok, service_bearer} <- get_introspect_bearer(cfg, env),
         {:ok, status, _resp} when status in [200, 204] <-
           http_post_json(
             cfg.issuer <> "/oauth2/revoke",
             %{"token" => token},
             [{"authorization", "Bearer " <> service_bearer}]
           ) do
      :ok
    else
      {:ok, status, _resp} -> {:error, {:salus_upstream_error, status}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Valida um Bearer token recebido por endpoints protegidos do Wally West:
  - 3-partes (`EdDSA` OIDC): verifica assinatura `Ed25519` localmente via JWKS em cache ETS.
  - 4-partes (`Ed25519+ML-DSA-65` composto): introspecção fail-closed no Salus IAM Auth.
  """
  def verify_bearer_token(token, opts \\ []) when is_binary(token) do
    env = Keyword.get(opts, :env, System.get_env())
    cfg = Keyword.get(opts, :cfg) || config(env)

    if not cfg.configured? do
      {:error, :salus_not_configured}
    else
      case String.split(token, ".") do
        [hdr_b64, payload_b64, sig_b64] ->
          verify_jwt_3part(token, cfg, env, hdr_b64, payload_b64, sig_b64)

        [_hdr, _payload, _ed_sig, _mldsa_sig] ->
          verify_hybrid_via_introspect(token, cfg, env)

        _ ->
          {:error, :invalid_token_format}
      end
    end
  end

  defp verify_jwt_3part(token, cfg, env, hdr_b64, payload_b64, sig_b64) do
    with {:ok, hdr_json} <- Base.url_decode64(hdr_b64, padding: false),
         {:ok, hdr} when is_map(hdr) <- Jason.decode(hdr_json) do
      alg = hdr["alg"]

      cond do
        alg in ["EdDSA", "Ed25519"] ->
          verify_eddsa_local(cfg, hdr, hdr_b64, payload_b64, sig_b64)

        is_binary(alg) and (String.contains?(alg, "ML-DSA") or String.contains?(alg, "MLDSA")) ->
          verify_hybrid_via_introspect(token, cfg, env)

        true ->
          {:error, :unauthorized}
      end
    else
      _ -> {:error, :unauthorized}
    end
  end

  defp verify_eddsa_local(cfg, hdr, hdr_b64, payload_b64, sig_b64) do
    with kid when is_binary(kid) <- hdr["kid"],
         {:ok, pub_bytes} <- fetch_ed25519_jwk(cfg, kid),
         {:ok, sig_bytes} <- Base.url_decode64(sig_b64, padding: false),
         true <-
           :crypto.verify(:eddsa, :none, hdr_b64 <> "." <> payload_b64, sig_bytes, [
             pub_bytes,
             :ed25519
           ]),
         {:ok, payload_json} <- Base.url_decode64(payload_b64, padding: false),
         {:ok, claims} <- Jason.decode(payload_json),
         :ok <- validate_claims(claims, cfg) do
      {:ok, claims}
    else
      _ -> {:error, :unauthorized}
    end
  end

  def preflight_oidc_jwks_ok?(%{configured?: true, issuer: issuer}) when is_binary(issuer) do
    disc_ok? =
      case http_get_json(issuer <> "/.well-known/openid-configuration") do
        {:ok, 200, %{"issuer" => iss}} when is_binary(iss) and iss != "" -> true
        _ -> false
      end

    jwks_ok? =
      case http_get_json(issuer <> "/.well-known/jwks.json") do
        {:ok, 200, %{"keys" => keys}} when is_list(keys) and keys != [] -> true
        _ -> false
      end

    disc_ok? and jwks_ok?
  end

  def preflight_oidc_jwks_ok?(_), do: false

  defp verify_hybrid_via_introspect(token, cfg, env) do
    case introspect_token(token, env: env, cfg: cfg) do
      {:ok, %{"active" => true} = claims} ->
        case validate_introspected_claims(claims, cfg) do
          :ok -> {:ok, claims}
          {:error, _} -> {:error, :unauthorized}
        end

      _ ->
        {:error, :unauthorized}
    end
  end

  defp validate_introspected_claims(claims, cfg) when is_map(claims) do
    now = System.system_time(:second)
    exp = claims["exp"]
    nbf = claims["nbf"]
    iss = claims["iss"]
    aud = claims["aud"]

    exp_ok? = not is_integer(exp) or exp > now
    nbf_ok? = not is_integer(nbf) or nbf <= now
    iss_ok? = not is_binary(iss) or iss == cfg.issuer
    aud_ok? = audience_matches?(aud, cfg.audience)

    if exp_ok? and nbf_ok? and iss_ok? and aud_ok?, do: :ok, else: {:error, :invalid_claims}
  end

  defp validate_claims(claims, cfg) when is_map(claims) do
    now = System.system_time(:second)
    exp = claims["exp"]
    nbf = claims["nbf"]
    iss = claims["iss"]
    aud = claims["aud"]

    exp_ok? = is_integer(exp) and exp > now
    nbf_ok? = not is_integer(nbf) or nbf <= now
    iss_ok? = is_binary(iss) and iss == cfg.issuer
    aud_ok? = audience_matches?(aud, cfg.audience)

    if exp_ok? and nbf_ok? and iss_ok? and aud_ok?, do: :ok, else: {:error, :invalid_claims}
  end

  defp audience_matches?(aud, expected) when is_binary(aud) and is_binary(expected),
    do: aud == expected

  defp audience_matches?(aud, expected) when is_list(aud) and is_binary(expected),
    do: Enum.any?(aud, &(is_binary(&1) and &1 == expected))

  defp audience_matches?(_aud, _expected), do: false

  defp fetch_ed25519_jwk(cfg, kid) do
    ensure_table()
    now_ms = System.monotonic_time(:millisecond)
    cache_key = {:jwks, cfg.issuer}

    {keys, from_cache?} =
      case :ets.lookup(@table, cache_key) do
        [{^cache_key, cached_keys, expires_at}] when expires_at > now_ms ->
          {cached_keys, true}

        _ ->
          {fetch_and_cache_jwks(cfg.issuer, cache_key, now_ms), false}
      end

    case find_ed25519_key(keys, kid) do
      {:ok, pub_bytes} ->
        {:ok, pub_bytes}

      {:error, :jwk_not_found} when from_cache? ->
        maybe_refetch_jwks_for_kid(cfg.issuer, cache_key, kid, now_ms)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp fetch_and_cache_jwks(issuer, cache_key, now_ms) do
    case http_get_json(issuer <> "/.well-known/jwks.json") do
      {:ok, 200, %{"keys" => list}} when is_list(list) ->
        :ets.insert(@table, {cache_key, list, now_ms + @jwks_ttl_ms})
        list

      _ ->
        []
    end
  end

  defp maybe_refetch_jwks_for_kid(issuer, cache_key, kid, now_ms) do
    refetch_key = {:jwks_refetch_at, issuer}

    allowed? =
      case :ets.lookup(@table, refetch_key) do
        [{^refetch_key, last_at}] when is_integer(last_at) ->
          now_ms - last_at >= @jwks_refetch_cooldown_ms

        _ ->
          true
      end

    if allowed? do
      :ets.insert(@table, {refetch_key, now_ms})
      fresh_keys = fetch_and_cache_jwks(issuer, cache_key, now_ms)
      find_ed25519_key(fresh_keys, kid)
    else
      {:error, :jwk_not_found}
    end
  end

  defp find_ed25519_key(keys, kid) when is_list(keys) do
    case Enum.find(keys, &(&1["kid"] == kid and &1["kty"] == "OKP" and &1["crv"] == "Ed25519")) do
      %{"x" => x_b64} when is_binary(x_b64) -> Base.url_decode64(x_b64, padding: false)
      _ -> {:error, :jwk_not_found}
    end
  end

  defp get_introspect_bearer(cfg, env) do
    get_service_bearer(cfg, env, "iam:authz:check")
  end

  defp get_service_bearer(cfg, env, scope) do
    ensure_table()
    now_ms = System.monotonic_time(:millisecond)
    cache_key = {:service_token, cfg.issuer, cfg.client_id, scope}

    case :ets.lookup(@table, cache_key) do
      [{^cache_key, token, expires_at}] when expires_at > now_ms ->
        {:ok, token}

      _ ->
        case issue_token(
               %{
                 "grant_type" => "client_credentials",
                 "scope" => scope,
                 "audience" => cfg.control_plane_audience
               },
               env: env,
               cfg: cfg,
               use_default_s2s?: true
             ) do
          {:ok, %{"access_token" => tok, "expires_in" => exp_s}} when is_binary(tok) ->
            ttl_ms = max(if(is_integer(exp_s), do: exp_s - 30, else: 60) * 1_000, 10_000)
            :ets.insert(@table, {cache_key, tok, now_ms + ttl_ms})
            {:ok, tok}

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  @doc false
  def detect_token_format(token) when is_binary(token) do
    case String.split(token, ".") do
      [_h, _p, _ed, _mldsa] ->
        "hybrid_pqc_mldsa65"

      [hdr_b64, _p, _sig] ->
        case decode_jwt_payload_map(hdr_b64)["alg"] do
          alg
          when alg in [
                 "MLDSA65-Ed25519-SHA512",
                 "id-MLDSA65-Ed25519-SHA512",
                 "IdMldsa65Ed25519-SHA512"
               ] ->
            "pqc_rfc10073_composite"

          "ML-DSA-65" ->
            "pqc_mldsa65_akp"

          _ ->
            "eddsa_jwt"
        end

      _ ->
        "opaque"
    end
  end

  def detect_token_format(_), do: "unknown"

  # --- HTTP Client Nativo (:httpc) ---

  @doc false
  def build_tls_verify_opts(host, env \\ System.get_env())
      when is_binary(host) and is_map(env) do
    ca_opt =
      case blank(Map.get(env, "WALLY_SALUS_CACERTFILE")) ||
             blank(Map.get(env, "WALLY_CA_CERT_FILE")) do
        ca_path when is_binary(ca_path) ->
          [cacertfile: String.to_charlist(ca_path)]

        nil ->
          [cacerts: :public_key.cacerts_get()]
      end

    sni_opt =
      case :inet.parse_address(String.to_charlist(host)) do
        {:ok, _ip_tuple} -> [server_name_indication: :disable]
        {:error, _} -> [server_name_indication: String.to_charlist(host)]
      end

    [
      verify: :verify_peer,
      depth: 4,
      customize_hostname_check: [
        match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
      ]
    ] ++ sni_opt ++ ca_opt
  end

  @doc false
  def http_opts_for_url(url, timeout_ms \\ @http_timeout_ms, connect_timeout_ms \\ 3_000)
      when is_binary(url) do
    base = [timeout: timeout_ms, connect_timeout: connect_timeout_ms, autoredirect: false]

    case URI.parse(url) do
      %URI{scheme: "https", host: host} when is_binary(host) and host != "" ->
        base ++ [ssl: build_tls_verify_opts(host)]

      _ ->
        base
    end
  end

  defp http_get_json(url) do
    http_get_json_with_headers(url, [])
  end

  defp http_get_json_with_headers(url, extra_headers) do
    headers =
      [{~c"accept", ~c"application/json"}] ++
        Enum.map(extra_headers, fn {k, v} -> {String.to_charlist(k), String.to_charlist(v)} end)

    req = {String.to_charlist(url), headers}
    http_opts = http_opts_for_url(url)

    case :httpc.request(:get, req, http_opts, body_format: :binary) do
      {:ok, {{_http, status, _reason}, _headers, body}} ->
        decode_json_response(status, body)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp http_post_json(url, payload, extra_headers) do
    case http_body_json_with_headers(:post, url, payload, extra_headers) do
      {:ok, status, _headers, resp_map} -> {:ok, status, resp_map}
      {:error, reason} -> {:error, reason}
    end
  end

  defp http_patch_json(url, payload, extra_headers) do
    case http_body_json_with_headers(:patch, url, payload, extra_headers) do
      {:ok, status, _headers, resp_map} -> {:ok, status, resp_map}
      {:error, reason} -> {:error, reason}
    end
  end

  defp http_delete_json(url, extra_headers) do
    headers =
      [{~c"accept", ~c"application/json"}] ++
        Enum.map(extra_headers, fn {k, v} -> {String.to_charlist(k), String.to_charlist(v)} end)

    req = {String.to_charlist(url), headers}
    http_opts = http_opts_for_url(url)

    case :httpc.request(:delete, req, http_opts, body_format: :binary) do
      {:ok, {{_http, status, _reason}, _headers, body}} ->
        decode_json_response(status, body)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp http_post_json_with_headers(url, payload, extra_headers) do
    http_body_json_with_headers(:post, url, payload, extra_headers)
  end

  defp http_body_json_with_headers(method, url, payload, extra_headers)
       when method in [:post, :patch, :put] do
    headers =
      [{~c"accept", ~c"application/json"}, {~c"content-type", ~c"application/json"}] ++
        Enum.map(extra_headers, fn {k, v} -> {String.to_charlist(k), String.to_charlist(v)} end)

    body = Jason.encode!(payload)
    req = {String.to_charlist(url), headers, ~c"application/json", body}
    http_opts = http_opts_for_url(url)

    case :httpc.request(method, req, http_opts, body_format: :binary) do
      {:ok, {{_http, status, _reason}, resp_headers, resp_body}} ->
        {:ok, ^status, decoded} = decode_json_response(status, resp_body)
        {:ok, status, resp_headers, decoded}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp decode_json_response(status, body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, map} when is_map(map) -> {:ok, status, map}
      _ -> {:ok, status, %{"raw" => body}}
    end
  end

  defp blank(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp blank(_), do: nil
end
