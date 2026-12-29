defmodule WallyWest.Auth.Providers.LocalBearer do
  @moduledoc """
  Adaptador IAM desplugado (`provider: "none"`): opera exclusivamente via
  `WALLY_ADMIN_TOKEN` (break-glass / S2S local) e/ou rede privada local (`local_network`).
  """

  @behaviour WallyWest.Auth.Provider

  @impl true
  def provider_id, do: "none"

  @impl true
  def verify_bearer(_token, _cfg), do: {:error, :unauthorized}

  @impl true
  def check_connectivity(cfg, _opts \\ []) do
    checked_at = DateTime.utc_now() |> DateTime.to_iso8601()

    %{
      "ok" => true,
      "overall_status" => "unconfigured",
      "iam_provider" => "none",
      "iam_configured" => false,
      "salus_configured" => false,
      "admin_token_configured" => Map.get(cfg, :admin_token_configured?, false) == true,
      "checked_at" => checked_at,
      "total_latency_ms" => 0,
      "probes" => []
    }
  end

  @impl true
  def capabilities(_cfg, _cookie_auth_enabled?) do
    %{
      "login_form" => false,
      "bearer_input" => true,
      "oidc_jwks" => false,
      "users_crud" => false,
      "token_mint" => false,
      "token_introspect" => false,
      "probes" => false,
      "pqc_transport" => false
    }
  end
end
