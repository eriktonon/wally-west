defmodule WallyWest.PluginSts do
  @moduledoc """
  STS interno Ed25519 (JWS EdDSA + JWKS RFC 7638) para o salto gateway → backend
  e verificação estrita de tokens OBO (ADR-119 §6, Emenda E-13).
  Módulo sem processo; estado de chaves mantido em `:persistent_term` pelo `PluginHost`.
  """

  @pt_key {__MODULE__, :keys}
  @token_ttl_seconds 60
  @retire_window_seconds 86_400
  @max_published_keys 3
  @default_rotate_days 30
  @issuer "wally-west"
  @typ "wally-plugin+jwt"

  @read_perms ~w(pipelines:read runs:read runs:logs:read runs:artifacts:read runners:read events:read)

  def keys_path do
    Path.join(WallyWest.PluginHost.data_dir(), "plugin-sts-keys.json")
  end

  def rotate_days do
    case System.get_env("WALLY_PLUGIN_STS_ROTATE_DAYS") do
      val when is_binary(val) ->
        case Integer.parse(String.trim(val)) do
          {n, ""} when n >= 1 and n <= 365 -> n
          _ -> @default_rotate_days
        end

      _ ->
        @default_rotate_days
    end
  end

  @doc """
  Carrega chaves de `<data_dir>/plugin-sts-keys.json` ou gera o par inicial Ed25519.
  Garante criação com modo `0600` antes de gravar qualquer conteúdo (E-13).
  """
  def load_or_init! do
    path = keys_path()

    keys =
      case read_keys_file(path) do
        {:ok, list} when list != [] ->
          prune_retired(list, now_unix())

        _ ->
          [generate_key_entry(now_unix())]
      end

    keys = if keys == [], do: [generate_key_entry(now_unix())], else: keys
    :ok = persist_keys!(path, keys)
    publish_keys(keys)
    {:ok, keys}
  end

  @doc """
  Rotaciona a chave ativa. Se `revoke_previous: true`, remove imediatamente
  todas as chaves anteriores do JWKS (rotação de emergência, E-13).
  """
  def rotate!(opts \\ []) do
    now = Keyword.get(opts, :now, now_unix())
    revoke_previous? = Keyword.get(opts, :revoke_previous, false) == true
    current = current_keys()
    new_key = generate_key_entry(now)

    next_keys =
      if revoke_previous? do
        [new_key]
      else
        retired =
          current
          |> Enum.map(fn k ->
            if is_nil(k["retire_at"]) do
              Map.put(k, "retire_at", now + @retire_window_seconds)
            else
              k
            end
          end)
          |> prune_retired(now)

        [new_key | retired] |> Enum.take(@max_published_keys)
      end

    :ok = persist_keys!(keys_path(), next_keys)
    publish_keys(next_keys)

    {:ok,
     %{
       active_kid: new_key["kid"],
       keys_count: length(next_keys),
       revoked_previous: revoke_previous?
     }}
  end

  @doc """
  Rotação automática se a chave mais nova excedeu `WALLY_PLUGIN_STS_ROTATE_DAYS`,
  e remoção de chaves aposentadas cuja janela de 24h expirou.
  """
  def maybe_auto_rotate!(now \\ now_unix()) do
    keys = current_keys()

    case keys do
      [] ->
        load_or_init!()

      [newest | _] ->
        age_seconds = now - (newest["created_at"] || now)
        max_age = rotate_days() * 86_400

        cond do
          age_seconds >= max_age ->
            rotate!(now: now, revoke_previous: false)

          true ->
            pruned = prune_retired(keys, now)

            if length(pruned) != length(keys) do
              :ok = persist_keys!(keys_path(), pruned)
              publish_keys(pruned)
            end

            :ok
        end
    end
  end

  def jwks do
    now = now_unix()

    keys =
      current_keys()
      |> prune_retired(now)
      |> Enum.take(@max_published_keys)
      |> Enum.map(fn k ->
        %{
          "kty" => "OKP",
          "crv" => "Ed25519",
          "x" => k["x"],
          "kid" => k["kid"],
          "use" => "sig",
          "alg" => "EdDSA"
        }
      end)

    %{"keys" => keys}
  end

  def current_keys do
    case :persistent_term.get(@pt_key, nil) do
      %{list: list} when is_list(list) -> list
      _ -> []
    end
  end

  def active_key do
    case current_keys() do
      [newest | _] -> {:ok, newest}
      _ -> {:error, :sts_not_initialized}
    end
  end

  @doc """
  Emite um JWS EdDSA de 60s para o salto gateway → backend (função pura sobre
  `(ctx, plugin_record, now)` + chave ativa).
  """
  def issue_token(ctx, plugin_record, now \\ now_unix())
      when is_map(ctx) and is_map(plugin_record) and is_integer(now) do
    with {:ok, key} <- active_key(),
         {:ok, perms} <- effective_perms(ctx, plugin_record) do
      plugin_id = Map.get(plugin_record, "id") || Map.get(plugin_record, :id)
      jti = Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
      sub = opaque_sub(ctx)
      method = Map.get(ctx, :method) || Map.get(ctx, "method") || "unknown"

      header = %{
        "alg" => "EdDSA",
        "typ" => @typ,
        "kid" => key["kid"]
      }

      claims = %{
        "iss" => @issuer,
        "aud" => "plugin:#{plugin_id}",
        "sub" => sub,
        "act" => %{"sub" => @issuer, "method" => to_string(method)},
        "perms" => perms,
        "iat" => now,
        "nbf" => now,
        "exp" => now + @token_ttl_seconds,
        "jti" => jti
      }

      token = sign_jws(header, claims, key["d_bin"])

      {:ok,
       %{
         token: token,
         jti: jti,
         sub: sub,
         perms: perms,
         exp: now + @token_ttl_seconds,
         claims: claims
       }}
    end
  end

  @doc """
  Verificação estrita de JWS EdDSA (E-13 / T-21).
  Rejeita `crit`, `jku`, `jwk`, `x5u`, `x5c`, `alg != "EdDSA"`, `kid` desconhecido,
  base64url não canônico, != 3 segmentos, cabeçalho diferente de exatamente `{alg,typ,kid}`
  e assinatura != 64 bytes.
  """
  def verify_token(token, expected_aud, now \\ now_unix())

  def verify_token(token, expected_aud, now)
      when is_binary(token) and is_binary(expected_aud) and is_integer(now) do
    with [h_b64, p_b64, s_b64] <- String.split(token, "."),
         {:ok, h_json} <- strict_b64url_decode(h_b64),
         {:ok, p_json} <- strict_b64url_decode(p_b64),
         {:ok, sig_bin} <- strict_b64url_decode(s_b64),
         true <- byte_size(sig_bin) == 64,
         {:ok, header} <- decode_strict_header(h_json),
         {:ok, key} <- fetch_key_by_kid(header["kid"], now),
         signing_input = h_b64 <> "." <> p_b64,
         true <- :crypto.verify(:eddsa, :none, signing_input, sig_bin, [key["x_bin"], :ed25519]),
         {:ok, claims} <- Jason.decode(p_json),
         true <- is_map(claims),
         :ok <- verify_claims(claims, expected_aud, now) do
      {:ok, claims}
    else
      _ -> {:error, :invalid_token}
    end
  end

  def verify_token(_, _, _), do: {:error, :invalid_token}

  def effective_perms(ctx, plugin_record) do
    granted = Map.get(plugin_record, "granted") || Map.get(plugin_record, :granted) || []

    if can_read_ctx?(ctx) do
      user_effective =
        if can_operate_ctx?(ctx) do
          @read_perms ++ ["runs:trigger"]
        else
          @read_perms
        end

      perms =
        granted
        |> Enum.filter(&(&1 in user_effective))
        |> Enum.uniq()
        |> Enum.sort()

      {:ok, perms}
    else
      {:error, :forbidden}
    end
  end

  def opaque_sub(%{method: "local_network"}), do: "local-network"
  def opaque_sub(%{method: "admin_token"}), do: "admin-token"

  def opaque_sub(%{principal: p}) when is_map(p) do
    pid = p["principal_id"] || p[:principal_id] || p["sub"] || p[:sub]

    cond do
      is_binary(pid) and String.trim(pid) != "" and not String.contains?(pid, "@") ->
        String.trim(pid)

      is_binary(pid) and String.trim(pid) != "" ->
        "sub_" <>
          (:crypto.hash(:sha256, String.trim(pid))
           |> Base.url_encode64(padding: false)
           |> binary_part(0, 22))

      true ->
        "anonymous"
    end
  end

  def opaque_sub(_), do: "anonymous"

  defp can_read_ctx?(%{method: m}) when m in ["admin_token", "local_network"], do: true

  defp can_read_ctx?(%{method: m, principal: %{"direct_roles" => roles}})
       when m in ["salus_session", "salus_bearer", "oidc_bearer"] and is_list(roles) do
    Enum.any?(roles, fn r ->
      s = to_string(r)
      String.starts_with?(s, "wally:") or String.starts_with?(s, "iam:")
    end)
  end

  defp can_read_ctx?(_), do: false

  defp can_operate_ctx?(%{method: m}) when m in ["admin_token", "local_network"], do: true

  defp can_operate_ctx?(%{method: m, principal: %{"direct_roles" => roles}})
       when m in ["salus_session", "salus_bearer", "oidc_bearer"] and is_list(roles) do
    role_strs = Enum.map(roles, &to_string/1)

    Enum.any?(
      role_strs,
      &(&1 in [
          "iam:admin",
          "wally:admin",
          "wally:operator",
          "wally:runs:trigger",
          "wally:runs:approve",
          "wally:pipelines:write"
        ])
    )
  end

  defp can_operate_ctx?(_), do: false

  defp decode_strict_header(h_json) do
    case Jason.decode(h_json) do
      {:ok, %{"alg" => "EdDSA", "typ" => @typ, "kid" => kid} = hdr}
      when is_binary(kid) and map_size(hdr) == 3 and byte_size(kid) > 0 and byte_size(kid) <= 128 ->
        {:ok, hdr}

      _ ->
        {:error, :invalid_header}
    end
  end

  defp verify_claims(claims, expected_aud, now) do
    iss = claims["iss"]
    aud = claims["aud"]
    iat = claims["iat"]
    nbf = claims["nbf"]
    exp = claims["exp"]
    jti = claims["jti"]

    cond do
      iss != @issuer -> {:error, :invalid_iss}
      aud != expected_aud -> {:error, :invalid_aud}
      not is_binary(jti) or jti == "" -> {:error, :invalid_jti}
      not is_integer(iat) or not is_integer(nbf) or not is_integer(exp) -> {:error, :invalid_time}
      nbf > now + 5 -> {:error, :not_yet_valid}
      exp <= now -> {:error, :expired}
      true -> :ok
    end
  end

  defp strict_b64url_decode(str) when is_binary(str) do
    if String.contains?(str, "=") do
      {:error, :non_canonical_b64}
    else
      case Base.url_decode64(str, padding: false) do
        {:ok, bin} ->
          if Base.url_encode64(bin, padding: false) == str do
            {:ok, bin}
          else
            {:error, :non_canonical_b64}
          end

        :error ->
          {:error, :invalid_b64}
      end
    end
  end

  defp sign_jws(header, claims, priv_bin) do
    h_b64 = header |> Jason.encode!() |> Base.url_encode64(padding: false)
    p_b64 = claims |> Jason.encode!() |> Base.url_encode64(padding: false)
    signing_input = h_b64 <> "." <> p_b64
    sig = :crypto.sign(:eddsa, :none, signing_input, [priv_bin, :ed25519])
    s_b64 = Base.url_encode64(sig, padding: false)
    signing_input <> "." <> s_b64
  end

  defp generate_key_entry(now) do
    {pub, priv} = :crypto.generate_key(:eddsa, :ed25519)
    x = Base.url_encode64(pub, padding: false)
    d = Base.url_encode64(priv, padding: false)
    kid = rfc7638_thumbprint(x)

    %{
      "kid" => kid,
      "created_at" => now,
      "retire_at" => nil,
      "d" => d,
      "x" => x,
      "d_bin" => priv,
      "x_bin" => pub
    }
  end

  def rfc7638_thumbprint(x_b64url) when is_binary(x_b64url) do
    canonical = ~s({"crv":"Ed25519","kty":"OKP","x":"#{x_b64url}"})
    :crypto.hash(:sha256, canonical) |> Base.url_encode64(padding: false)
  end

  defp fetch_key_by_kid(kid, now) do
    case :persistent_term.get(@pt_key, nil) do
      %{by_kid: by_kid} when is_map(by_kid) ->
        case Map.fetch(by_kid, kid) do
          {:ok, key} ->
            if is_nil(key["retire_at"]) or key["retire_at"] > now do
              {:ok, key}
            else
              {:error, :key_retired}
            end

          :error ->
            {:error, :unknown_kid}
        end

      _ ->
        {:error, :sts_not_initialized}
    end
  end

  defp prune_retired(keys, now) do
    Enum.filter(keys, fn k ->
      is_nil(k["retire_at"]) or k["retire_at"] > now
    end)
  end

  defp publish_keys(keys) do
    by_kid = Map.new(keys, fn k -> {k["kid"], k} end)
    :persistent_term.put(@pt_key, %{list: keys, by_kid: by_kid})
    :ok
  end

  defp read_keys_file(path) do
    with {:ok, raw} <- File.read(path),
         {:ok, %{"v" => 1, "keys" => list}} when is_list(list) <- Jason.decode(raw) do
      hydrated =
        Enum.flat_map(list, fn k ->
          with x when is_binary(x) <- k["x"],
               d when is_binary(d) <- k["d"],
               kid when is_binary(kid) <- k["kid"],
               {:ok, x_bin} <- Base.url_decode64(x, padding: false),
               {:ok, d_bin} <- Base.url_decode64(d, padding: false),
               true <- byte_size(x_bin) == 32 and byte_size(d_bin) == 32 do
            [Map.merge(k, %{"x_bin" => x_bin, "d_bin" => d_bin})]
          else
            _ -> []
          end
        end)

      {:ok, hydrated}
    else
      _ -> :error
    end
  end

  defp persist_keys!(path, keys) do
    dir = Path.dirname(path)
    :ok = File.mkdir_p(dir)
    _ = File.chmod(dir, 0o700)

    serializable =
      Enum.map(keys, fn k ->
        %{
          "kid" => k["kid"],
          "created_at" => k["created_at"],
          "retire_at" => k["retire_at"],
          "d" => k["d"],
          "x" => k["x"]
        }
      end)

    payload = Jason.encode!(%{"v" => 1, "keys" => serializable}, pretty: true) <> "\n"
    tmp = "#{path}.tmp.#{System.unique_integer([:positive])}"

    # E-13: criar o arquivo vazio e aplicar chmod 0600 ANTES de escrever o conteúdo privado.
    {:ok, io} = :file.open(tmp, [:write, :raw, :exclusive, :binary])

    try do
      :ok = File.chmod(tmp, 0o600)
      :ok = :file.write(io, payload)
      :ok = :file.sync(io)
    after
      _ = :file.close(io)
    end

    :ok = File.rename(tmp, path)
    :ok = File.chmod(path, 0o600)
    :ok
  end

  defp now_unix, do: System.system_time(:second)
end
