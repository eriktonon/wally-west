defmodule WallyWest.Auth.Provider do
  @moduledoc """
  Behaviour e fachada de resolução do **IAM Plugável** do Wally West (`v0.4.0`).

  Ordem de precedência determinística:
  1. Cofre UI AES-256-GCM (`{:iam, :primary}` em `WallyWest.Integrations`):
     - `provider == "none"` ou `enabled == false` ➔ `Providers.LocalBearer` (desplugado pela UI).
     - `provider == "salus"` ➔ `Providers.Salus`.
     - `provider == "oidc"` ➔ `Providers.GenericOidc`.
  2. Variável de ambiente `WALLY_SALUS_ISSUER_URL` ➔ `Providers.Salus` (`source: "env"`).
  3. Padrão sem IAM externo ➔ `Providers.LocalBearer` (`provider: "none"`, `source: "none"`).

  Em todos os modos, `WALLY_ADMIN_TOKEN` permanece ativo como credencial *break-glass* local.
  """

  alias WallyWest.Auth.Providers.{GenericOidc, LocalBearer, Salus}

  @callback provider_id() :: String.t()
  @callback verify_bearer(token :: String.t(), cfg :: map()) ::
              {:ok, map()} | {:error, term()}
  @callback check_connectivity(cfg :: map(), opts :: keyword()) :: map()
  @callback capabilities(cfg :: map(), cookie_auth_enabled? :: boolean()) :: map()

  def reset_all_caches do
    _ = WallyWest.Auth.Salus.reset_cache()
    _ = GenericOidc.reset_cache()
    :ok
  end

  def active_config(env \\ System.get_env()) when is_map(env) do
    admin_token_configured? = is_binary(blank(Map.get(env, "WALLY_ADMIN_TOKEN")))

    case WallyWest.Integrations.resolve_iam_config(env) do
      {:ui, %{provider: "none"} = rec} ->
        %{
          provider: "none",
          adapter: LocalBearer,
          source: "ui",
          enabled?: false,
          configured?: false,
          required?: false,
          display_name: rec.display_name || "Token Local / LAN",
          issuer: nil,
          base_url: nil,
          tenant_slug: "default",
          audience: rec.audience || "wally-west-api",
          control_plane_audience: "sovereign-iam-api",
          client_id: nil,
          client_secret: nil,
          jwks_url: nil,
          roles_claim: nil,
          s2s_configured?: false,
          admin_token_configured?: admin_token_configured?
        }

      {:ui, %{enabled: false} = rec} ->
        %{
          provider: "none",
          adapter: LocalBearer,
          source: "ui",
          enabled?: false,
          configured?: false,
          required?: false,
          display_name: rec.display_name || "Token Local / LAN",
          issuer: nil,
          base_url: nil,
          tenant_slug: "default",
          audience: rec.audience || "wally-west-api",
          control_plane_audience: "sovereign-iam-api",
          client_id: nil,
          client_secret: nil,
          jwks_url: nil,
          roles_claim: nil,
          s2s_configured?: false,
          admin_token_configured?: admin_token_configured?
        }

      {:ui, %{provider: "salus"} = rec} ->
        build_salus_cfg_from_record(rec, "ui", admin_token_configured?)

      {:ui, %{provider: "oidc"} = rec} ->
        build_oidc_cfg_from_record(rec, "ui", admin_token_configured?)

      :env_or_none ->
        salus_env = WallyWest.Auth.Salus.env_only_config(env)

        if salus_env.configured? do
          salus_env
          |> Map.put(:provider, "salus")
          |> Map.put(:adapter, Salus)
          |> Map.put(:source, "env")
          |> Map.put(:enabled?, true)
          |> Map.put(:display_name, "Salus IAM")
          |> Map.put(:jwks_url, nil)
          |> Map.put(:roles_claim, nil)
        else
          %{
            provider: "none",
            adapter: LocalBearer,
            source: "none",
            enabled?: false,
            configured?: false,
            required?: false,
            display_name: "Token Local / LAN",
            issuer: nil,
            base_url: nil,
            tenant_slug: "default",
            audience: "wally-west-api",
            control_plane_audience: "sovereign-iam-api",
            client_id: nil,
            client_secret: nil,
            jwks_url: nil,
            roles_claim: nil,
            s2s_configured?: false,
            admin_token_configured?: admin_token_configured?
          }
        end
    end
  end

  def build_salus_cfg_from_record(rec, source, admin_token_configured?) when is_map(rec) do
    clean_issuer = rec.issuer_url && String.trim_trailing(rec.issuer_url, "/")
    {base_url, parsed_slug} = WallyWest.Auth.Salus.parse_issuer_parts(clean_issuer)
    tenant_slug = blank(rec.tenant_slug) || parsed_slug || "default"
    client_id = blank(rec.client_id)
    client_secret = blank(rec.client_secret)
    audience = blank(rec.audience) || "wally-west-api"
    control_plane_aud = blank(rec.control_plane_audience) || "sovereign-iam-api"
    configured? = is_binary(clean_issuer)

    %{
      provider: "salus",
      adapter: Salus,
      source: source,
      enabled?: rec.enabled != false,
      configured?: configured?,
      required?: configured? and rec.required == true,
      display_name: blank(rec.display_name) || "Salus IAM",
      issuer: clean_issuer,
      base_url: base_url,
      tenant_slug: tenant_slug,
      audience: audience,
      control_plane_audience: control_plane_aud,
      client_id: client_id,
      client_secret: client_secret,
      jwks_url: nil,
      roles_claim: nil,
      s2s_configured?: configured? and is_binary(client_id) and is_binary(client_secret),
      admin_token_configured?: admin_token_configured?
    }
  end

  def build_oidc_cfg_from_record(rec, source, admin_token_configured?) when is_map(rec) do
    clean_issuer = rec.issuer_url && String.trim_trailing(rec.issuer_url, "/")
    configured? = is_binary(clean_issuer)

    %{
      provider: "oidc",
      adapter: GenericOidc,
      source: source,
      enabled?: rec.enabled != false,
      configured?: configured?,
      required?: configured? and rec.required == true,
      display_name: blank(rec.display_name) || "OIDC / JWKS",
      issuer: clean_issuer,
      base_url: clean_issuer,
      tenant_slug: nil,
      audience: blank(rec.audience) || "wally-west-api",
      control_plane_audience: nil,
      client_id: blank(rec.client_id),
      client_secret: blank(rec.client_secret),
      jwks_url: blank(rec.jwks_url),
      roles_claim: blank(rec.roles_claim),
      s2s_configured?: false,
      admin_token_configured?: admin_token_configured?
    }
  end

  def capabilities(cfg \\ active_config(), cookie_auth_enabled? \\ nil) when is_map(cfg) do
    cookie_ok? =
      if is_boolean(cookie_auth_enabled?) do
        cookie_auth_enabled?
      else
        WallyWest.SystemUi.cookie_auth_enabled?()
      end

    cfg.adapter.capabilities(cfg, cookie_ok?)
  end

  def auth_mode(cfg) when is_map(cfg) do
    cond do
      cfg.provider == "salus" and cfg.configured? and cfg.required? -> "salus_iam_auth"
      cfg.provider == "salus" and cfg.configured? -> "salus_iam_hybrid"
      cfg.provider == "oidc" and cfg.configured? and cfg.required? -> "oidc_jwt_auth"
      cfg.provider == "oidc" and cfg.configured? -> "oidc_jwt_hybrid"
      cfg.admin_token_configured? -> "bearer_token"
      true -> "local_network"
    end
  end

  def status(opts \\ []) do
    env = Keyword.get(opts, :env, System.get_env())
    cfg = active_config(env)

    cookie_ok? =
      case Keyword.get(opts, :cookie_auth_enabled?) do
        flag when is_boolean(flag) -> flag
        _ -> WallyWest.SystemUi.cookie_auth_enabled?(env)
      end

    caps = capabilities(cfg, cookie_ok?)
    salus_active? = cfg.provider == "salus" and cfg.configured?

    %{
      "auth_mode" => auth_mode(cfg),
      "iam_provider" => cfg.provider,
      "iam_source" => cfg.source,
      "iam_display_name" => cfg.display_name,
      "iam_issuer" => cfg.issuer,
      "iam_audience" => cfg.audience,
      "iam_required" => cfg.required?,
      "capabilities" => caps,
      "salus_configured" => salus_active?,
      "salus_required" => salus_active? and cfg.required?,
      "salus_issuer" => if(salus_active?, do: cfg.issuer, else: nil),
      "salus_base_url" => if(salus_active?, do: cfg.base_url, else: nil),
      "salus_tenant_slug" => if(salus_active?, do: cfg.tenant_slug, else: "default"),
      "salus_client_id" => if(salus_active?, do: cfg.client_id, else: nil),
      "salus_audience" => cfg.audience,
      "s2s_client_configured" => salus_active? and cfg.s2s_configured?,
      "admin_token_configured" => cfg.admin_token_configured?,
      "token_endpoint" => "/api/v1/auth/token",
      "introspect_endpoint" => "/api/v1/auth/token/introspect",
      "revoke_endpoint" => "/api/v1/auth/token/revoke",
      "login_endpoint" => "/api/v1/auth/login",
      "logout_endpoint" => "/api/v1/auth/logout",
      "session_endpoint" => "/api/v1/auth/session",
      "connectivity_endpoint" => "/api/v1/auth/connectivity",
      "users_endpoint" => "/api/v1/auth/users",
      "pqc_suites_supported" => [
        "Ed25519+ML-DSA-65",
        "MLDSA65-Ed25519-SHA512",
        "ML-DSA-65",
        "X25519+ML-KEM-768+AES-256-GCM",
        "EdDSA"
      ]
    }
  end

  def check_connectivity(opts \\ []) do
    env = Keyword.get(opts, :env, System.get_env())
    cfg = Keyword.get(opts, :cfg) || active_config(env)
    cfg.adapter.check_connectivity(cfg, opts)
  end

  def preflight_candidate(candidate_record, env \\ System.get_env())
      when is_map(candidate_record) and is_map(env) do
    admin_tok? = is_binary(blank(Map.get(env, "WALLY_ADMIN_TOKEN")))

    case candidate_record.provider do
      "salus" ->
        cfg = build_salus_cfg_from_record(candidate_record, "ui", admin_tok?)
        if Salus.preflight_ok?(cfg), do: :ok, else: {:error, :iam_probe_failed_before_enforce}

      "oidc" ->
        cfg = build_oidc_cfg_from_record(candidate_record, "ui", admin_tok?)

        if GenericOidc.preflight_ok?(cfg),
          do: :ok,
          else: {:error, :iam_probe_failed_before_enforce}

      _ ->
        :ok
    end
  end

  defp blank(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp blank(_), do: nil
end
