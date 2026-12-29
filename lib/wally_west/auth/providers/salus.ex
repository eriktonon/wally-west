defmodule WallyWest.Auth.Providers.Salus do
  @moduledoc """
  Adaptador `WallyWest.Auth.Provider` para o **Salus IAM Auth** (`sovereign-iam`),
  suportando configuração tanto pelo Cofre AES-256-GCM (`{:iam, :primary}`) quanto
  por variáveis de ambiente `WALLY_SALUS_*`.
  """

  @behaviour WallyWest.Auth.Provider

  @impl true
  def provider_id, do: "salus"

  @impl true
  def capabilities(cfg, cookie_auth_enabled?) do
    active? = Map.get(cfg, :configured?, false) == true

    %{
      "login_form" => active? and cookie_auth_enabled? == true,
      "bearer_input" => true,
      "oidc_jwks" => active?,
      "users_crud" => active?,
      "token_mint" => active?,
      "token_introspect" => active?,
      "probes" => active?,
      "pqc_transport" => active?
    }
  end

  @impl true
  def verify_bearer(token, cfg) when is_binary(token) and is_map(cfg) do
    case WallyWest.Auth.Salus.verify_bearer_token(token, cfg: cfg) do
      {:ok, claims} ->
        {:ok, claims_to_principal(claims)}

      {:error, :invalid_token_format} ->
        WallyWest.Auth.Salus.verify_phantom_session(token, cfg: cfg)

      {:error, reason} ->
        {:error, reason}
    end
  end

  @impl true
  def check_connectivity(cfg, opts \\ []) when is_map(cfg) do
    report = WallyWest.Auth.Salus.check_connectivity(Keyword.put(opts, :cfg, cfg))
    probes = Map.get(report, "probes", [])

    oidc_ok? =
      Enum.any?(probes, &(&1["key"] == "oidc_discovery" and &1["ok"] == true))

    jwks_ok? =
      Enum.any?(probes, &(&1["key"] == "jwks_eddsa" and &1["ok"] == true))

    report
    |> Map.put("iam_provider", "salus")
    |> Map.put("iam_configured", Map.get(cfg, :configured?, false) == true)
    |> Map.put("ok", Map.get(cfg, :configured?, false) == true and oidc_ok? and jwks_ok?)
  end

  def preflight_ok?(cfg) when is_map(cfg) do
    WallyWest.Auth.Salus.preflight_oidc_jwks_ok?(cfg)
  end

  def claims_to_principal(claims) when is_map(claims) do
    roles =
      cond do
        is_list(claims["direct_roles"]) -> Enum.map(claims["direct_roles"], &to_string/1)
        is_list(claims["roles"]) -> Enum.map(claims["roles"], &to_string/1)
        is_binary(claims["scope"]) -> String.split(claims["scope"], ~r/\s+/, trim: true)
        true -> []
      end

    amr =
      if is_list(claims["amr"]) do
        Enum.map(claims["amr"], &to_string/1)
      else
        ["bearer"]
      end

    sub = claims["principal_id"] || claims["sub"]
    email = claims["email"] || sub

    mfa_totp_enabled =
      cond do
        is_boolean(claims["mfa_totp_enabled"]) -> claims["mfa_totp_enabled"]
        "otp" in amr or "totp" in amr -> true
        true -> false
      end

    %{
      "principal_id" => sub,
      "tenant_id" => claims["tenant_id"],
      "email" => email,
      "display_name" => claims["display_name"] || claims["name"] || email || "Salus Bearer",
      "amr" => amr,
      "mfa_totp_enabled" => mfa_totp_enabled,
      "direct_roles" => roles,
      "transport_pqc_suite" =>
        claims["transport_pqc_suite"] || claims["suite_id"] || claims["token_format"] || "EdDSA"
    }
  end
end
