defmodule WallyWest.SystemUi do
  @moduledoc """
  Estado runtime governado da Console Web (`WALLY_FRONTEND_ENABLED`, alias `WALLY_SERVE_UI`,
  trava `WALLY_FRONTEND_LOCKED` e override persistido `{:system, :ui_config}` no DETS do Cofre).

  Mantém leitura `O(1)` em `:persistent_term` sincronizada com `WallyWest.Integrations`
  e hard-gate anti-lockout (`409 UI_DISABLE_LOCKOUT_RISK`) exigindo recuperação S2S ativa.
  """

  @pt_key {__MODULE__, :override}

  def put_cached_override(value) when is_nil(value) or is_map(value) do
    if :persistent_term.get(@pt_key, :unset) != value do
      :persistent_term.put(@pt_key, value)
    end

    :ok
  end

  def cached_override do
    :persistent_term.get(@pt_key, nil)
  end

  def serve_ui?(env \\ System.get_env()) when is_map(env) do
    resolve_state(env).frontend_enabled
  end

  def resolve_state(env \\ System.get_env()) when is_map(env) do
    has_ui_dir? = is_binary(WallyWest.ui_dir())
    locked? = truthy_env?(Map.get(env, "WALLY_FRONTEND_LOCKED"))
    override = cached_override()

    cond do
      locked? ->
        raw = locked_env_bool(env)

        %{
          frontend_enabled: raw and has_ui_dir?,
          configured_enabled: raw,
          source: "env_locked",
          locked: true,
          updated_at: nil
        }

      is_map(override) ->
        raw = Map.get(override, :frontend_enabled, false) == true

        %{
          frontend_enabled: raw and has_ui_dir?,
          configured_enabled: raw,
          source: "ui_override",
          locked: false,
          updated_at: Map.get(override, :updated_at)
        }

      match?({:ok, _}, parse_env_bool(Map.get(env, "WALLY_FRONTEND_ENABLED"))) ->
        {:ok, raw} = parse_env_bool(Map.get(env, "WALLY_FRONTEND_ENABLED"))

        %{
          frontend_enabled: raw and has_ui_dir?,
          configured_enabled: raw,
          source: "env_default",
          locked: false,
          updated_at: nil
        }

      true ->
        raw = Application.get_env(:wally_west, :serve_ui, false) == true

        source =
          if match?({:ok, _}, parse_env_bool(Map.get(env, "WALLY_SERVE_UI"))) do
            "env_default"
          else
            "default"
          end

        %{
          frontend_enabled: raw and has_ui_dir?,
          configured_enabled: raw,
          source: source,
          locked: false,
          updated_at: nil
        }
    end
  end

  def cookie_auth_enabled?(env \\ System.get_env()) when is_map(env) do
    env_disabled? =
      case blank(Map.get(env, "WALLY_COOKIE_AUTH_ENABLED")) do
        val when is_binary(val) -> String.downcase(val) in ["false", "0", "no"]
        nil -> false
      end

    cond do
      env_disabled? ->
        false

      not truthy_env?(Map.get(env, "WALLY_FRONTEND_LOCKED")) ->
        case cached_override() do
          %{cookie_auth_enabled: flag} when is_boolean(flag) -> flag
          _ -> true
        end

      true ->
        true
    end
  end

  def s2s_ready?(ctx \\ nil, env \\ System.get_env()) when is_map(env) do
    admin_token? = is_binary(blank(Map.get(env, "WALLY_ADMIN_TOKEN")))
    iam_cfg = WallyWest.Auth.Provider.active_config(env)

    salus_s2s? =
      iam_cfg.provider == "salus" and iam_cfg.configured? and
        Map.get(iam_cfg, :s2s_configured?, false) == true

    oidc_active? = iam_cfg.provider == "oidc" and iam_cfg.configured?

    caller_bearer? =
      is_map(ctx) and Map.get(ctx, :method) in ["admin_token", "salus_bearer", "oidc_bearer"]

    admin_token? or salus_s2s? or oidc_active? or caller_bearer?
  end

  def status_payload(opts \\ []) do
    env = Keyword.get(opts, :env, System.get_env())
    ctx = Keyword.get(opts, :ctx)
    base_url = Keyword.get(opts, :base_url, "http://127.0.0.1:8390")
    st = resolve_state(env)
    s2s = s2s_ready?(ctx, env)

    %{
      "frontend_enabled" => st.frontend_enabled,
      "ui_mode" => if(st.frontend_enabled, do: "standalone", else: "headless"),
      "source" => st.source,
      "locked" => st.locked,
      "locked_by_env" => st.locked,
      "cookie_auth_enabled" => cookie_auth_enabled?(env),
      "s2s_ready" => s2s,
      "s2s_recovery_ready" => s2s,
      "cors_origins" => cors_origins(env),
      "reactivate_curl" => reactivate_curl(base_url),
      "updated_at" => st.updated_at
    }
  end

  def reactivate_curl(base_url) when is_binary(base_url) do
    clean =
      base_url
      |> String.trim_trailing("/")
      |> String.replace(~r/['"\\\s[:cntrl:]]/u, "")

    ~s(curl -fsS -X PUT '#{clean}/api/v1/system/ui' -H "Authorization: Bearer $WALLY_TOKEN" -H "Content-Type: application/json" -d '{"frontend_enabled":true}')
  end

  defp locked_env_bool(env) do
    case parse_env_bool(Map.get(env, "WALLY_FRONTEND_ENABLED")) do
      {:ok, val} ->
        val

      :unset ->
        case parse_env_bool(Map.get(env, "WALLY_SERVE_UI")) do
          {:ok, val} -> val
          :unset -> Application.get_env(:wally_west, :serve_ui, false) == true
        end
    end
  end

  defp parse_env_bool(raw) when is_binary(raw) do
    case raw |> String.trim() |> String.downcase() do
      v when v in ["true", "1", "yes"] -> {:ok, true}
      v when v in ["false", "0", "no"] -> {:ok, false}
      _ -> :unset
    end
  end

  defp parse_env_bool(_), do: :unset

  defp truthy_env?(raw) do
    parse_env_bool(raw) == {:ok, true}
  end

  defp cors_origins(env) do
    case blank(Map.get(env, "WALLY_CORS_ORIGINS")) do
      nil ->
        []

      raw ->
        raw
        |> String.split(",")
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == ""))
    end
  end

  defp blank(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp blank(_), do: nil
end
