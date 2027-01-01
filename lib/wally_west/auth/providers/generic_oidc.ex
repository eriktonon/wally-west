defmodule WallyWest.Auth.Providers.GenericOidc do
  @moduledoc """
  Adaptador OIDC / JWKS padrão (zero dependências Hex extras) para provedores como
  Keycloak, Microsoft Entra ID, Okta, Auth0, Dex ou instâncias OAuth 2.1 / OIDC compatíveis.

  Valida Bearer JWTs assinados com `EdDSA` (`Ed25519`) ou `RS256` (`RSA SHA-256`) usando
  `:crypto` nativo do OTP 27, com descoberta `/.well-known/openid-configuration`, cache ETS
  de 300s, tolerância de clock skew de 30s (`exp`/`nbf`) e extração normalizada de papéis em
  `principal["direct_roles"]`.
  """

  @behaviour WallyWest.Auth.Provider

  @table :wally_oidc_cache
  @cache_ttl_ms 300_000
  @clock_skew_s 30
  @http_timeout_ms 5_000
  @supported_algs ~w(EdDSA RS256)

  @impl true
  def provider_id, do: "oidc"

  def reset_cache do
    ensure_table()
    :ets.delete_all_objects(@table)
    :ok
  end

  @impl true
  def capabilities(cfg, _cookie_auth_enabled?) do
    active? = Map.get(cfg, :configured?, false) == true

    %{
      "login_form" => false,
      "bearer_input" => true,
      "oidc_jwks" => active?,
      "users_crud" => false,
      "token_mint" => false,
      "token_introspect" => false,
      "probes" => active?,
      "pqc_transport" => false
    }
  end

  @impl true
  def verify_bearer(token, cfg) when is_binary(token) and is_map(cfg) do
    if not (Map.get(cfg, :configured?, false) == true and is_binary(Map.get(cfg, :issuer))) do
      {:error, :unauthorized}
    else
      with [hdr_b64, payload_b64, sig_b64] <- String.split(token, "."),
           {:ok, hdr_json} <- Base.url_decode64(hdr_b64, padding: false),
           {:ok, hdr} when is_map(hdr) <- Jason.decode(hdr_json),
           alg when alg in @supported_algs <- hdr["alg"],
           {:ok, sig_bytes} <- Base.url_decode64(sig_b64, padding: false),
           signing_input = hdr_b64 <> "." <> payload_b64,
           :ok <- verify_jws_signature(cfg, alg, hdr["kid"], signing_input, sig_bytes),
           {:ok, payload_json} <- Base.url_decode64(payload_b64, padding: false),
           {:ok, claims} when is_map(claims) <- Jason.decode(payload_json),
           :ok <- validate_claims(claims, cfg) do
        {:ok, claims_to_principal(claims, cfg)}
      else
        _ -> {:error, :unauthorized}
      end
    end
  end

  def verify_bearer(_token, _cfg), do: {:error, :unauthorized}

  @impl true
  def check_connectivity(cfg, opts \\ []) when is_map(cfg) do
    _ = opts
    checked_at = DateTime.utc_now() |> DateTime.to_iso8601()
    issuer = blank(Map.get(cfg, :issuer))

    if not is_binary(issuer) do
      %{
        "ok" => false,
        "overall_status" => "unconfigured",
        "iam_provider" => "oidc",
        "iam_configured" => false,
        "salus_configured" => false,
        "issuer_url" => nil,
        "audience" => Map.get(cfg, :audience),
        "jwks_url" => Map.get(cfg, :jwks_url),
        "checked_at" => checked_at,
        "total_latency_ms" => 0,
        "probes" => []
      }
    else
      t0 = System.monotonic_time(:millisecond)
      clean_issuer = String.trim_trailing(issuer, "/")
      explicit_jwks = blank(Map.get(cfg, :jwks_url))

      {discovery_probe, discovered_jwks_uri} = run_discovery_probe(clean_issuer)

      target_jwks_url =
        explicit_jwks || discovered_jwks_uri || clean_issuer <> "/.well-known/jwks.json"

      jwks_probe = run_jwks_probe(target_jwks_url)

      total_latency_ms = max(System.monotonic_time(:millisecond) - t0, 0)
      probes = [discovery_probe, jwks_probe]

      ok? =
        jwks_probe["ok"] == true and
          (discovery_probe["ok"] == true or is_binary(explicit_jwks))

      overall_status =
        cond do
          not jwks_probe["ok"] -> "unreachable"
          discovery_probe["ok"] -> "healthy"
          is_binary(explicit_jwks) -> "degraded"
          true -> "degraded"
        end

      %{
        "ok" => ok?,
        "overall_status" => overall_status,
        "iam_provider" => "oidc",
        "iam_configured" => true,
        "salus_configured" => false,
        "issuer_url" => clean_issuer,
        "audience" => Map.get(cfg, :audience),
        "jwks_url" => target_jwks_url,
        "checked_at" => checked_at,
        "total_latency_ms" => total_latency_ms,
        "probes" => probes
      }
    end
  end

  def preflight_ok?(cfg) when is_map(cfg) do
    report = check_connectivity(cfg, force?: true)
    report["ok"] == true
  end

  # --- JWS Signature & JWKS Resolution ---

  defp verify_jws_signature(cfg, alg, kid, signing_input, sig_bytes) do
    with {:ok, keys, jwks_url} <- fetch_jwks_keys(cfg, false) do
      case verify_against_keys(keys, alg, kid, signing_input, sig_bytes) do
        :ok ->
          :ok

        :key_mismatch ->
          with {:ok, fresh_keys, _} <- fetch_jwks_keys(cfg, true, jwks_url),
               :ok <- verify_against_keys(fresh_keys, alg, kid, signing_input, sig_bytes) do
            :ok
          else
            _ -> {:error, :invalid_signature}
          end

        :invalid_signature ->
          {:error, :invalid_signature}
      end
    end
  end

  defp verify_against_keys(keys, alg, kid, signing_input, sig_bytes) when is_list(keys) do
    candidates =
      keys
      |> Enum.filter(&jwk_matches?(&1, alg, kid))
      |> Enum.take(4)

    if candidates == [] do
      :key_mismatch
    else
      verified? =
        Enum.any?(candidates, fn jwk ->
          verify_with_jwk(jwk, alg, signing_input, sig_bytes)
        end)

      if verified?, do: :ok, else: :invalid_signature
    end
  end

  defp jwk_matches?(jwk, "EdDSA", kid) when is_map(jwk) do
    use_ok? = jwk["use"] in [nil, "sig"]
    alg_ok? = jwk["alg"] in [nil, "EdDSA"]
    kty_ok? = jwk["kty"] == "OKP" and jwk["crv"] == "Ed25519"
    kid_ok? = if is_binary(kid) and kid != "", do: jwk["kid"] == kid, else: true
    use_ok? and alg_ok? and kty_ok? and kid_ok?
  end

  defp jwk_matches?(jwk, "RS256", kid) when is_map(jwk) do
    use_ok? = jwk["use"] in [nil, "sig"]
    alg_ok? = jwk["alg"] in [nil, "RS256"]
    kty_ok? = jwk["kty"] == "RSA"
    kid_ok? = if is_binary(kid) and kid != "", do: jwk["kid"] == kid, else: true
    use_ok? and alg_ok? and kty_ok? and kid_ok?
  end

  defp jwk_matches?(_, _, _), do: false

  defp verify_with_jwk(%{"x" => x_b64}, "EdDSA", signing_input, sig_bytes)
       when is_binary(x_b64) do
    case Base.url_decode64(x_b64, padding: false) do
      {:ok, pub_bytes} when byte_size(pub_bytes) == 32 ->
        :crypto.verify(:eddsa, :none, signing_input, sig_bytes, [pub_bytes, :ed25519])

      _ ->
        false
    end
  rescue
    _ -> false
  end

  defp verify_with_jwk(%{"n" => n_b64, "e" => e_b64}, "RS256", signing_input, sig_bytes)
       when is_binary(n_b64) and is_binary(e_b64) do
    with {:ok, raw_n} <- Base.url_decode64(n_b64, padding: false),
         {:ok, raw_e} <- Base.url_decode64(e_b64, padding: false),
         n_bin = trim_leading_zeros(raw_n),
         e_bin = trim_leading_zeros(raw_e),
         true <- byte_size(n_bin) >= 256 and byte_size(e_bin) in 1..16 do
      :crypto.verify(:rsa, :sha256, signing_input, sig_bytes, [e_bin, n_bin])
    else
      _ -> false
    end
  rescue
    _ -> false
  end

  defp verify_with_jwk(_, _, _, _), do: false

  defp trim_leading_zeros(<<0, rest::binary>>) when byte_size(rest) > 0,
    do: trim_leading_zeros(rest)

  defp trim_leading_zeros(bin), do: bin

  defp fetch_jwks_keys(cfg, force_refresh?, resolved_url \\ nil) do
    ensure_table()
    now_ms = System.monotonic_time(:millisecond)

    with {:ok, jwks_url} <- resolve_jwks_url(cfg, force_refresh?, resolved_url) do
      cache_key = {:jwks, jwks_url}

      case :ets.lookup(@table, cache_key) do
        [{^cache_key, cached_keys, expires_at, fetched_at}]
        when not force_refresh? and expires_at > now_ms ->
          _ = fetched_at
          {:ok, cached_keys, jwks_url}

        [{^cache_key, cached_keys, expires_at, fetched_at}]
        when force_refresh? and expires_at > now_ms and now_ms - fetched_at < 2_000 ->
          {:ok, cached_keys, jwks_url}

        _ ->
          case http_get_json(jwks_url) do
            {:ok, 200, %{"keys" => keys}} when is_list(keys) ->
              :ets.insert(@table, {cache_key, keys, now_ms + @cache_ttl_ms, now_ms})
              {:ok, keys, jwks_url}

            _ ->
              {:error, :jwks_unreachable}
          end
      end
    end
  end

  defp resolve_jwks_url(_cfg, _force?, url) when is_binary(url) and url != "", do: {:ok, url}

  defp resolve_jwks_url(cfg, force?, nil) do
    case blank(Map.get(cfg, :jwks_url)) do
      explicit when is_binary(explicit) ->
        case WallyWest.Integrations.validate_iam_url(explicit) do
          {:ok, _} -> {:ok, explicit}
          {:error, _} = err -> err
        end

      nil ->
        issuer = String.trim_trailing(cfg.issuer, "/")
        discover_jwks_url(issuer, force?)
    end
  end

  defp discover_jwks_url(clean_issuer, force?) do
    ensure_table()
    now_ms = System.monotonic_time(:millisecond)
    cache_key = {:discovery, clean_issuer}

    case :ets.lookup(@table, cache_key) do
      [{^cache_key, jwks_url, expires_at}] when not force? and expires_at > now_ms ->
        {:ok, jwks_url}

      _ ->
        fallback = clean_issuer <> "/.well-known/jwks.json"

        resolved =
          case http_get_json(clean_issuer <> "/.well-known/openid-configuration") do
            {:ok, 200, %{"jwks_uri" => uri}} when is_binary(uri) ->
              trimmed_uri = String.trim(uri)

              case WallyWest.Integrations.validate_iam_url(trimmed_uri) do
                {:ok, _} -> trimmed_uri
                {:error, _} -> fallback
              end

            _ ->
              fallback
          end

        :ets.insert(@table, {cache_key, resolved, now_ms + @cache_ttl_ms})
        {:ok, resolved}
    end
  end

  # --- Claims & Principal ---

  defp validate_claims(claims, cfg) when is_map(claims) do
    now = System.system_time(:second)
    exp = claims["exp"]
    nbf = claims["nbf"]
    iss = claims["iss"]
    aud = claims["aud"]
    sub = blank(claims["sub"] || claims["principal_id"])

    expected_iss = String.trim_trailing(cfg.issuer, "/")
    expected_aud = blank(Map.get(cfg, :audience))

    exp_ok? = is_integer(exp) and exp + @clock_skew_s > now
    nbf_ok? = is_nil(nbf) or (is_integer(nbf) and nbf - @clock_skew_s <= now)
    iss_ok? = is_binary(iss) and String.trim_trailing(iss, "/") == expected_iss
    aud_ok? = if is_binary(expected_aud), do: audience_matches?(aud, expected_aud), else: true
    sub_ok? = is_binary(sub)

    if exp_ok? and nbf_ok? and iss_ok? and aud_ok? and sub_ok? do
      :ok
    else
      {:error, :invalid_claims}
    end
  end

  defp audience_matches?(aud, expected) when is_binary(aud) and is_binary(expected),
    do: aud == expected

  defp audience_matches?(aud, expected) when is_list(aud) and is_binary(expected),
    do: Enum.any?(aud, &(is_binary(&1) and &1 == expected))

  defp audience_matches?(_aud, _expected), do: false

  defp claims_to_principal(claims, cfg) do
    roles = extract_claims_roles(claims, Map.get(cfg, :roles_claim))

    amr =
      case claims["amr"] do
        list when is_list(list) -> Enum.map(list, &to_string/1)
        _ -> ["bearer"]
      end

    sub = to_string(claims["sub"] || claims["principal_id"])
    email = blank(claims["email"]) || blank(claims["preferred_username"]) || sub

    mfa_totp_enabled =
      cond do
        is_boolean(claims["mfa_totp_enabled"]) -> claims["mfa_totp_enabled"]
        "otp" in amr or "totp" in amr or "mfa" in amr -> true
        true -> false
      end

    %{
      "principal_id" => sub,
      "tenant_id" => claims["tenant_id"],
      "email" => email,
      "display_name" =>
        blank(claims["display_name"]) || blank(claims["name"]) ||
          blank(claims["preferred_username"]) || email,
      "amr" => amr,
      "mfa_totp_enabled" => mfa_totp_enabled,
      "direct_roles" => roles,
      "groups" =>
        if(is_list(claims["groups"]), do: Enum.map(claims["groups"], &to_string/1), else: []),
      "workspaces" => claims["workspaces"],
      "transport_pqc_suite" => "none"
    }
  end

  def extract_claims_roles(claims, custom_claim \\ nil) when is_map(claims) do
    custom_roles(claims, custom_claim) ||
      non_empty_role_list(claims["direct_roles"]) ||
      non_empty_role_list(claims["roles"]) ||
      non_empty_role_list(claims["groups"]) ||
      non_empty_role_list(get_in(claims, ["realm_access", "roles"])) ||
      scope_fallback_roles(claims["scope"]) ||
      []
  end

  # v0.8.0 hotfix RBAC: scope só vira papel via allowlist explícita (nunca papel literal arbitrário).
  @scope_role_allowlist ~w(
    wally:api wally:viewer wally:operator wally:release wally:admin
    wally:pipelines:read wally:pipelines:write wally:runners:read
    wally:runs:trigger wally:runs:approve wally:vault:manage wally:plugins:install
    iam:admin iam:authz:check iam:users:read iam:users:write
  )

  defp scope_fallback_roles(scope) do
    case non_empty_role_list(scope) do
      nil -> nil
      list -> non_empty_role_list(Enum.filter(list, &(&1 in @scope_role_allowlist)))
    end
  end

  defp custom_roles(_claims, nil), do: nil
  defp custom_roles(_claims, ""), do: nil

  defp custom_roles(claims, path) when is_binary(path) do
    segments = String.split(String.trim(path), ".", trim: true)
    value = get_in_map(claims, segments)
    non_empty_role_list(value)
  end

  defp get_in_map(val, []), do: val
  defp get_in_map(map, [k | rest]) when is_map(map), do: get_in_map(Map.get(map, k), rest)
  defp get_in_map(_, _), do: nil

  defp non_empty_role_list(list) when is_list(list) do
    cleaned =
      list
      |> Enum.map(&to_string/1)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    if cleaned == [], do: nil, else: cleaned
  end

  defp non_empty_role_list(str) when is_binary(str) do
    cleaned =
      str
      |> String.split(~r/\s+/, trim: true)
      |> Enum.uniq()

    if cleaned == [], do: nil, else: cleaned
  end

  defp non_empty_role_list(_), do: nil

  # --- Probes & HTTP ---

  defp run_discovery_probe(clean_issuer) do
    t_start = System.monotonic_time(:millisecond)
    url = clean_issuer <> "/.well-known/openid-configuration"

    {ok?, status, detail, jwks_uri} =
      case http_get_json(url) do
        {:ok, 200, %{"issuer" => iss} = doc} when is_binary(iss) and iss != "" ->
          norm_iss = String.trim_trailing(iss, "/")

          valid_jwks_uri =
            case blank(doc["jwks_uri"]) do
              u when is_binary(u) ->
                case WallyWest.Integrations.validate_iam_url(u) do
                  {:ok, _} -> String.trim(u)
                  {:error, _} -> nil
                end

              _ ->
                nil
            end

          if norm_iss == clean_issuer do
            {true, 200, "issuer=#{iss}", valid_jwks_uri}
          else
            {false, 200, "issuer divergente (#{iss} != #{clean_issuer})", valid_jwks_uri}
          end

        {:ok, code, _} ->
          {false, code, "Metadados OIDC ausentes ou inválidos (HTTP #{code})", nil}

        {:error, reason} ->
          {false, nil, "Inacessível (#{inspect(reason)})", nil}
      end

    latency_ms = max(System.monotonic_time(:millisecond) - t_start, 0)

    probe = %{
      "key" => "oidc_discovery",
      "label" => "OIDC Discovery (/.well-known/openid-configuration)",
      "ok" => ok?,
      "http_status" => status,
      "latency_ms" => latency_ms,
      "detail" => detail
    }

    {probe, jwks_uri}
  end

  defp run_jwks_probe(jwks_url) do
    t_start = System.monotonic_time(:millisecond)

    {ok?, status, detail} =
      case WallyWest.Integrations.validate_iam_url(jwks_url) do
        {:error, reason} ->
          {false, nil, "URL JWKS bloqueada (#{reason})"}

        {:ok, _} ->
          case http_get_json(jwks_url) do
            {:ok, 200, %{"keys" => keys}} when is_list(keys) and keys != [] ->
              usable =
                Enum.count(keys, fn k ->
                  is_map(k) and
                    ((k["kty"] == "OKP" and k["crv"] == "Ed25519" and is_binary(k["x"])) or
                       (k["kty"] == "RSA" and is_binary(k["n"]) and is_binary(k["e"])))
                end)

              if usable > 0 do
                {true, 200, "#{usable} chave(s) de assinatura OIDC válida(s) (EdDSA/RS256)"}
              else
                {false, 200, "Nenhuma chave EdDSA/RS256 utilizável em keys"}
              end

            {:ok, 200, _} ->
              {false, 200, "0 chaves publicadas no JWKS"}

            {:ok, code, _} ->
              {false, code, "Falha HTTP ao consultar JWKS (HTTP #{code})"}

            {:error, reason} ->
              {false, nil, "Inacessível (#{inspect(reason)})"}
          end
      end

    latency_ms = max(System.monotonic_time(:millisecond) - t_start, 0)

    %{
      "key" => "jwks_keys",
      "label" => "JWKS Assinatura OIDC (EdDSA / RS256)",
      "ok" => ok?,
      "http_status" => status,
      "latency_ms" => latency_ms,
      "detail" => detail
    }
  end

  defp http_get_json(url) do
    req = {String.to_charlist(url), [{~c"accept", ~c"application/json"}]}
    http_opts = WallyWest.Auth.Salus.http_opts_for_url(url, @http_timeout_ms, 3_000)

    case :httpc.request(:get, req, http_opts, body_format: :binary) do
      {:ok, {{_http, status, _reason}, _headers, body}} when is_binary(body) ->
        case Jason.decode(body) do
          {:ok, map} when is_map(map) -> {:ok, status, map}
          _ -> {:ok, status, %{"raw" => body}}
        end

      {:error, reason} ->
        {:error, reason}
    end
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

  defp blank(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp blank(_), do: nil
end
