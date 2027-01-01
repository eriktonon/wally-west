defmodule WallyWest.WorkloadOidc do
  @moduledoc """
  Identidade Federada Nativa de Workloads OIDC 1.0 (`id_token: "write"` — Slice 2.2 / Issue #8).

  Emite JWTs OIDC efêmeros (`RS256` por padrão para compatibilidade universal com AWS IAM OIDC,
  GCP Workload Identity, Azure AD e Sigstore Fulcio; `EdDSA` Ed25519 para Vault, Kubernetes,
  Cosign e Salus IAM) estritamente vinculados ao lease ativo do job em execução.

  ## Garantias Criptográficas & Zero-Trust
  - **Isolamento de Chaves**: Keyring 100% separado de `WallyWest.PluginSts`, selado em repouso
    com `HKDF-SHA256` (`info: "wally-workload-oidc-keystore-v1"`) + `AES-256-GCM`
    (`aad: "wally:workload_oidc:v1"`).
  - **Opt-In Estrito & Bloqueio de Fork PRs**: `id_token` assume `"none"` por padrão e recusa
    emissão/troca em qualquer trigger oriundo de Fork PR/MR (`fork_mr`, `is_fork`, `WALLY_FORK_PR`).
  - **Request Ticket Vinculado ao Lease**: `WALLY_ID_TOKEN_REQUEST_TOKEN` é assinado via
    `HMAC-SHA256` (`info: "wally-workload-oidc-ticket-v1"`) e validado contra `job.status == "running"`
    e `job.lease_epoch` no momento da troca (`exchange_id_token/3`).
  """

  require Record

  Record.defrecordp(
    :rsa_private_key,
    :RSAPrivateKey,
    Record.extract(:RSAPrivateKey, from_lib: "public_key/include/public_key.hrl")
  )

  Record.defrecordp(
    :rsa_public_key,
    :RSAPublicKey,
    Record.extract(:RSAPublicKey, from_lib: "public_key/include/public_key.hrl")
  )

  @pt_key {__MODULE__, :keys}
  @kv_keys_v1 "workload_oidc:keys_v1"
  @keystore_hkdf_salt "wally-west:workload-oidc:hkdf:v1"
  @keystore_hkdf_info "wally-workload-oidc-keystore-v1"
  @keystore_aad "wally:workload_oidc:v1"
  @keystore_enc_alg "wally_workload_oidc_aes_256_gcm_v1"
  @ticket_hkdf_info "wally-workload-oidc-ticket-v1"
  @ticket_prefix "wwoidc_t1"
  @dev_ikm_seed "wally-west:local-dev-vault-seed:v1:dev"

  @default_issuer_fallback "http://127.0.0.1:8390"
  @default_overlap_seconds 3_600
  @default_token_ttl_seconds 300
  @min_token_ttl_seconds 60
  @max_token_ttl_seconds 900
  @max_retained_generations 4
  @max_audience_bytes 256
  @max_ticket_bytes 4_096

  @supported_algs ["RS256", "EdDSA"]
  @claims_supported [
    "iss",
    "sub",
    "aud",
    "exp",
    "nbf",
    "iat",
    "jti",
    "pipeline_id",
    "pipeline_name",
    "trigger_id",
    "job_id",
    "step_key",
    "repository",
    "provider",
    "ref",
    "sha",
    "environment",
    "runner_id",
    "actor",
    "event_name"
  ]

  # --- Storage Paths & Configuration ---

  @spec data_dir() :: String.t()
  def data_dir do
    cond do
      Code.ensure_loaded?(WallyWest.Storage) and
          function_exported?(WallyWest.Storage, :data_dir, 0) ->
        apply(WallyWest.Storage, :data_dir, [])

      true ->
        store = Application.get_env(:wally_west, :store_path)

        if is_binary(store) and store != "" do
          Path.dirname(store)
        else
          "tmp"
        end
    end
  end

  @spec keys_path() :: String.t()
  def keys_path do
    case Application.get_env(:wally_west, :workload_oidc_keys_path) do
      custom when is_binary(custom) and custom != "" ->
        custom

      _ ->
        Path.join(data_dir(), "workload-oidc-keys.enc")
    end
  end

  @spec issuer_url(String.t() | nil) :: String.t()
  def issuer_url(fallback_base_url \\ @default_issuer_fallback) do
    configured = non_blank(System.get_env("WALLY_OIDC_ISSUER_URL"))

    raw =
      cond do
        is_binary(configured) -> configured
        is_binary(non_blank(fallback_base_url)) -> non_blank(fallback_base_url)
        true -> @default_issuer_fallback
      end

    String.trim_trailing(raw, "/")
  end

  @spec openid_configuration(String.t() | nil) :: map()
  def openid_configuration(base_url \\ nil) do
    iss = issuer_url(base_url || @default_issuer_fallback)

    %{
      "issuer" => iss,
      "jwks_uri" => "#{iss}/.well-known/jwks.json",
      "token_endpoint" => "#{iss}/api/v1/oidc/token",
      "response_types_supported" => ["id_token"],
      "subject_types_supported" => ["public"],
      "id_token_signing_alg_values_supported" => @supported_algs,
      "claims_supported" => @claims_supported
    }
  end

  # --- Key Lifecycle & Persistence (:dets + :postgres + :persistent_term) ---

  @spec load_or_init!() :: {:ok, [map()]}
  def load_or_init! do
    now = now_unix()

    if WallyWest.Storage.postgres?() do
      load_or_init_postgres!(now)
    else
      path = keys_path()

      generations =
        case read_keys_file(path) do
          {:ok, list} when list != [] ->
            prune_expired_generations(list, now)

          _ ->
            [generate_generation(now)]
        end

      generations =
        if generations == [], do: [generate_generation(now)], else: generations

      :ok = persist_keys_file!(path, generations)
      publish_generations(generations)
      {:ok, generations}
    end
  end

  @spec reload_from_storage() :: :ok
  def reload_from_storage do
    now = now_unix()

    source =
      if WallyWest.Storage.postgres?() do
        read_keys_postgres()
      else
        read_keys_file(keys_path())
      end

    case source do
      {:ok, list} when list != [] ->
        generations = prune_expired_generations(list, now)

        if generations != [] do
          publish_generations(generations)
        else
          {:ok, _} = load_or_init!()
        end

        :ok

      _ ->
        :ok
    end
  end

  @spec reset_for_test!() :: :ok
  def reset_for_test! do
    _ = File.rm(keys_path())

    if WallyWest.Storage.postgres?() do
      try do
        _ = WallyWest.Storage.Postgres.delete_system_kv(@kv_keys_v1)
      rescue
        _ -> :ok
      catch
        :exit, _ -> :ok
      end
    end

    _ = :persistent_term.erase(@pt_key)
    {:ok, _} = load_or_init!()
    :ok
  end

  @spec rotate!(keyword()) :: {:ok, map()}
  def rotate!(opts \\ []) when is_list(opts) do
    now = Keyword.get(opts, :now, now_unix())
    revoke_previous? = Keyword.get(opts, :revoke_previous, false) == true
    overlap_seconds = resolve_overlap_seconds(opts)

    current = ensure_generations!(now)
    fresh = generate_generation(now)

    next_generations =
      if revoke_previous? or overlap_seconds == 0 do
        [fresh]
      else
        retiring =
          current
          |> Enum.map(fn gen ->
            existing_exp = gen["expires_at"]
            target_exp = now + overlap_seconds

            next_exp =
              if is_integer(existing_exp) do
                min(existing_exp, target_exp)
              else
                target_exp
              end

            Map.put(gen, "expires_at", next_exp)
          end)
          |> prune_expired_generations(now)

        [fresh | retiring]
        |> Enum.take(@max_retained_generations)
      end

    if WallyWest.Storage.postgres?() do
      :ok = persist_keys_postgres!(next_generations)
      publish_generations(next_generations)
      broadcast_oidc_invalidation()
    else
      :ok = persist_keys_file!(keys_path(), next_generations)
      publish_generations(next_generations)
    end

    public_keys = jwks(now)["keys"]

    {:ok,
     %{
       active_kid: fresh["rs256"]["kid"],
       active_rs256_kid: fresh["rs256"]["kid"],
       active_eddsa_kid: fresh["eddsa"]["kid"],
       keys_count: length(public_keys),
       generations_count: length(next_generations),
       overlap_seconds: if(revoke_previous?, do: 0, else: overlap_seconds),
       revoked_previous: revoke_previous?
     }}
  end

  @spec current_generations() :: [map()]
  def current_generations do
    case :persistent_term.get(@pt_key, nil) do
      %{generations: list} when is_list(list) -> list
      _ -> []
    end
  end

  @spec jwks(integer()) :: map()
  def jwks(now \\ now_unix()) when is_integer(now) do
    keys =
      ensure_generations!(now)
      |> prune_expired_generations(now)
      |> Enum.take(@max_retained_generations)
      |> Enum.flat_map(fn gen ->
        rs = gen["rs256"]
        ed = gen["eddsa"]

        [
          %{
            "alg" => "RS256",
            "kty" => "RSA",
            "use" => "sig",
            "kid" => rs["kid"],
            "n" => rs["n"],
            "e" => rs["e"]
          },
          %{
            "alg" => "EdDSA",
            "kty" => "OKP",
            "crv" => "Ed25519",
            "use" => "sig",
            "kid" => ed["kid"],
            "x" => ed["x"]
          }
        ]
      end)

    %{"keys" => keys}
  end

  # --- Zero-Trust Opt-In & Fork PR Guards ---

  @spec fork_trigger?(term()) :: boolean()
  def fork_trigger?(trigger) when is_map(trigger) do
    truthy_flag?(Map.get(trigger, :fork_mr)) or
      truthy_flag?(Map.get(trigger, "fork_mr")) or
      truthy_flag?(Map.get(trigger, :is_fork)) or
      truthy_flag?(Map.get(trigger, "is_fork")) or
      truthy_flag?(Map.get(trigger, :fork_pr)) or
      truthy_flag?(Map.get(trigger, "fork_pr")) or
      truthy_flag?(trigger_env_value(trigger, "WALLY_FORK_PR")) or
      truthy_flag?(trigger_env_value(trigger, "WALLY_FORK_MR"))
  end

  def fork_trigger?(_), do: false

  @spec step_enabled?(term(), term()) :: boolean()
  def step_enabled?(step, trigger \\ %{})

  def step_enabled?(step, trigger) when is_map(step) do
    step_permission_write?(step) and not fork_trigger?(trigger)
  end

  def step_enabled?(_, _), do: false

  # --- Lease-Bound Request Ticket & OIDC Token Exchange ---

  @spec mint_request_ticket(map(), map() | nil, map() | nil, String.t() | nil) ::
          {:ok, map()} | :disabled
  def mint_request_ticket(job, trigger, pipeline, base_url \\ nil)

  def mint_request_ticket(job, trigger, pipeline, base_url) when is_map(job) do
    step = step_of(job, trigger, pipeline)
    job_id = field(job, :id, "id")

    if is_binary(job_id) and job_id != "" and step_enabled?(step, trigger) do
      now = now_unix()
      step_timeout = step_timeout_seconds(step)
      ttl = max(step_timeout, 300)

      payload = %{
        "v" => 1,
        "job_id" => job_id,
        "trigger_id" => field(job, :trigger_id, "trigger_id") || field(trigger, :id, "id"),
        "pipeline_id" => field(job, :pipeline_id, "pipeline_id") || field(pipeline, :id, "id"),
        "step_key" => field(job, :step_key, "step_key"),
        "lease_id" => field(job, :lease_id, "lease_id"),
        "lease_epoch" => field(job, :lease_epoch, "lease_epoch") || 0,
        "iat" => now,
        "exp" => now + ttl,
        "nonce" => Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)
      }

      ticket = sign_ticket(payload)
      iss = issuer_url(base_url)

      {:ok,
       %{
         "WALLY_ID_TOKEN_REQUEST_URL" => "#{iss}/api/v1/oidc/token",
         "WALLY_ID_TOKEN_REQUEST_TOKEN" => ticket
       }}
    else
      :disabled
    end
  end

  def mint_request_ticket(_, _, _, _), do: :disabled

  @spec exchange_id_token(term(), term(), keyword()) :: {:ok, map()} | {:error, atom()}
  def exchange_id_token(request_token, requested_aud \\ nil, opts \\ [])

  def exchange_id_token(request_token, requested_aud, opts) when is_list(opts) do
    now = Keyword.get(opts, :now, now_unix())

    with {:ok, ticket} <- verify_ticket(request_token, now),
         {:ok, job, trigger, pipeline, step} <- validate_live_job_state(ticket),
         {:ok, aud} <- validate_audience(requested_aud),
         {:ok, alg} <- validate_signing_alg(Keyword.get(opts, :alg, "RS256")),
         {:ok, active_gen} <- fetch_active_generation(now) do
      ttl = resolve_token_ttl_seconds(opts)
      iss = issuer_url(Keyword.get(opts, :base_url))

      pipeline_id = to_string(field(pipeline, :id, "id") || ticket["pipeline_id"])
      pipeline_name = to_string(non_blank(field(pipeline, :name, "name")) || pipeline_id)
      trigger_id = to_string(field(trigger, :id, "id") || ticket["trigger_id"])
      job_id = to_string(field(job, :id, "id"))
      step_key = to_string(field(job, :step_key, "step_key"))

      repo =
        non_blank(field(trigger, :repo, "repo")) ||
          non_blank(field(pipeline, :repo, "repo")) ||
          "local/#{pipeline_id}"

      provider =
        non_blank(field(trigger, :provider, "provider")) ||
          non_blank(field(pipeline, :provider, "provider")) ||
          "wally"

      ref = normalize_full_ref(trigger)
      sha = to_string(field(trigger, :revision, "revision") || "")
      step_env_name = non_blank(field(step, :environment, "environment")) || "default"
      runner_id = non_blank(field(job, :runner_id, "runner_id")) || "local"
      actor = trigger_actor(trigger)

      event_name =
        non_blank(field(trigger, :event, "event")) ||
          non_blank(field(trigger, :kind, "kind")) ||
          "manual"

      sub =
        "repo:" <>
          sanitize_sub_component(provider) <>
          "/" <>
          sanitize_sub_component(repo) <>
          ":ref:" <>
          sanitize_sub_component(ref) <>
          ":environment:" <>
          sanitize_sub_component(step_env_name)

      claims = %{
        "iss" => iss,
        "sub" => sub,
        "aud" => aud,
        "iat" => now,
        "nbf" => now,
        "exp" => now + ttl,
        "jti" => "oidc_" <> WallyWest.Ids.new(),
        "pipeline_id" => pipeline_id,
        "pipeline_name" => pipeline_name,
        "trigger_id" => trigger_id,
        "job_id" => job_id,
        "step_key" => step_key,
        "repository" => repo,
        "provider" => provider,
        "ref" => ref,
        "sha" => sha,
        "environment" => step_env_name,
        "runner_id" => runner_id,
        "actor" => actor,
        "event_name" => event_name
      }

      {jwt, kid} = sign_oidc_jwt(alg, claims, active_gen)

      {:ok,
       %{
         "value" => jwt,
         "token" => jwt,
         "expires_in" => ttl,
         "alg" => alg,
         "kid" => kid
       }}
    end
  end

  def exchange_id_token(_, _, _), do: {:error, :invalid_oidc_ticket}

  # --- Pure-OTP Cryptographic JWT Verifier ---

  @spec verify_id_token(term(), term(), keyword() | integer()) ::
          {:ok, map()} | {:error, atom()}
  def verify_id_token(jwt, expected_aud, opts_or_now \\ [])

  def verify_id_token(jwt, expected_aud, now) when is_integer(now) do
    verify_id_token(jwt, expected_aud, now: now)
  end

  def verify_id_token(jwt, expected_aud, opts)
      when is_binary(jwt) and is_binary(expected_aud) and is_list(opts) do
    now = Keyword.get(opts, :now, now_unix())
    expected_iss = Keyword.get(opts, :issuer) || issuer_url(Keyword.get(opts, :base_url))

    with {:ok, [h_b64, p_b64, s_b64]} <- split_jws_segments(jwt),
         {:ok, h_json} <- strict_b64url_decode(h_b64),
         {:ok, p_json} <- strict_b64url_decode(p_b64),
         {:ok, sig_bin} <- strict_b64url_decode(s_b64),
         {:ok, header} <- decode_oidc_header(h_json),
         {:ok, jwk} <- find_published_jwk(header["kid"], header["alg"], now),
         :ok <- verify_jws_signature(header["alg"], jwk, h_b64 <> "." <> p_b64, sig_bin),
         {:ok, claims} <- decode_claims_map(p_json),
         :ok <- validate_verified_claims(claims, expected_iss, expected_aud, now) do
      {:ok, claims}
    end
  end

  def verify_id_token(_, _, _), do: {:error, :invalid_token}

  # --- Keystore AES-256-GCM Sealing (HKDF-SHA256) ---

  @spec seal_keystore_json(binary()) :: binary()
  def seal_keystore_json(plaintext_json) when is_binary(plaintext_json) do
    key32 = derive_keystore_key32(active_master_ikm())
    iv = :crypto.strong_rand_bytes(12)

    {ct, tag} =
      :crypto.crypto_one_time_aead(
        :aes_256_gcm,
        key32,
        iv,
        plaintext_json,
        @keystore_aad,
        16,
        true
      )

    Jason.encode!(%{
      "$enc" => @keystore_enc_alg,
      "iv" => Base.url_encode64(iv, padding: false),
      "tag" => Base.url_encode64(tag, padding: false),
      "ct" => Base.url_encode64(ct, padding: false)
    }) <> "\n"
  end

  @spec unseal_keystore_blob(term()) :: {:ok, binary()} | :error
  def unseal_keystore_blob(sealed_blob) when is_binary(sealed_blob) do
    case Jason.decode(sealed_blob) do
      {:ok,
       %{
         "$enc" => @keystore_enc_alg,
         "iv" => iv_b64,
         "tag" => tag_b64,
         "ct" => ct_b64
       }} ->
        with {:ok, iv} <- Base.url_decode64(iv_b64, padding: false),
             {:ok, tag} <- Base.url_decode64(tag_b64, padding: false),
             {:ok, ct} <- Base.url_decode64(ct_b64, padding: false),
             true <- byte_size(iv) == 12 and byte_size(tag) == 16 and byte_size(ct) > 0 do
          decrypt_with_candidate_keys(iv, ct, tag)
        else
          _ -> :error
        end

      _ ->
        unseal_raw_binary_envelope(sealed_blob)
    end
  end

  def unseal_keystore_blob(_), do: :error

  defp unseal_raw_binary_envelope(<<1, iv::binary-12, tag::binary-16, ct::binary>>)
       when byte_size(ct) > 0 do
    decrypt_with_candidate_keys(iv, ct, tag)
  end

  defp unseal_raw_binary_envelope(_), do: :error

  defp decrypt_with_candidate_keys(iv, ct, tag) do
    Enum.find_value(candidate_master_ikms(), :error, fn ikm ->
      key32 = derive_keystore_key32(ikm)

      case :crypto.crypto_one_time_aead(
             :aes_256_gcm,
             key32,
             iv,
             ct,
             @keystore_aad,
             tag,
             false
           ) do
        plaintext when is_binary(plaintext) -> {:ok, plaintext}
        :error -> nil
      end
    end)
  end

  # --- Private Key Generation & Serialization ---

  defp generate_generation(now) when is_integer(now) do
    rsa_priv = :public_key.generate_key({:rsa, 2048, 65537})
    modulus = rsa_private_key(rsa_priv, :modulus)
    pub_exp = rsa_private_key(rsa_priv, :publicExponent)
    rsa_priv_der = :public_key.der_encode(:RSAPrivateKey, rsa_priv)

    n_b64 = modulus |> :binary.encode_unsigned(:big) |> Base.url_encode64(padding: false)
    e_b64 = pub_exp |> :binary.encode_unsigned(:big) |> Base.url_encode64(padding: false)
    rs_kid = "wally-oidc-rs256-" <> binary_part(rsa_jwk_thumbprint(e_b64, n_b64), 0, 16)

    {ed_pub, ed_priv} = :crypto.generate_key(:eddsa, :ed25519)
    x_b64 = Base.url_encode64(ed_pub, padding: false)
    d_b64 = Base.url_encode64(ed_priv, padding: false)
    ed_kid = "wally-oidc-eddsa-" <> binary_part(ed25519_jwk_thumbprint(x_b64), 0, 16)

    %{
      "created_at" => now,
      "expires_at" => nil,
      "rs256" => %{
        "kid" => rs_kid,
        "n" => n_b64,
        "e" => e_b64,
        "priv_der" => Base.url_encode64(rsa_priv_der, padding: false),
        "rsa_priv_key" => rsa_priv
      },
      "eddsa" => %{
        "kid" => ed_kid,
        "x" => x_b64,
        "d" => d_b64,
        "x_bin" => ed_pub,
        "d_bin" => ed_priv
      }
    }
  end

  defp rsa_jwk_thumbprint(e_b64, n_b64) do
    canonical = ~s({"e":"#{e_b64}","kty":"RSA","n":"#{n_b64}"})
    :crypto.hash(:sha256, canonical) |> Base.url_encode64(padding: false)
  end

  defp ed25519_jwk_thumbprint(x_b64) do
    canonical = ~s({"crv":"Ed25519","kty":"OKP","x":"#{x_b64}"})
    :crypto.hash(:sha256, canonical) |> Base.url_encode64(padding: false)
  end

  defp encode_generations_json(generations) when is_list(generations) do
    serializable =
      Enum.map(generations, fn gen ->
        rs = gen["rs256"]
        ed = gen["eddsa"]

        %{
          "created_at" => gen["created_at"],
          "expires_at" => gen["expires_at"],
          "rs256" => %{
            "kid" => rs["kid"],
            "n" => rs["n"],
            "e" => rs["e"],
            "priv_der" => rs["priv_der"]
          },
          "eddsa" => %{
            "kid" => ed["kid"],
            "x" => ed["x"],
            "d" => ed["d"]
          }
        }
      end)

    Jason.encode!(%{"v" => 1, "generations" => serializable})
  end

  defp decode_generations_json(raw_json) when is_binary(raw_json) do
    case Jason.decode(raw_json) do
      {:ok, %{"v" => 1, "generations" => list}} when is_list(list) ->
        hydrated = Enum.flat_map(list, &hydrate_generation/1)

        if hydrated != [] do
          {:ok, hydrated}
        else
          :error
        end

      _ ->
        :error
    end
  end

  defp hydrate_generation(
         %{
           "rs256" => %{"kid" => rs_kid, "n" => n, "e" => e, "priv_der" => der_b64},
           "eddsa" => %{"kid" => ed_kid, "x" => x, "d" => d}
         } = gen
       )
       when is_binary(rs_kid) and is_binary(n) and is_binary(e) and is_binary(der_b64) and
              is_binary(ed_kid) and is_binary(x) and is_binary(d) do
    with {:ok, der_bin} <- Base.url_decode64(der_b64, padding: false),
         {:ok, x_bin} <- Base.url_decode64(x, padding: false),
         {:ok, d_bin} <- Base.url_decode64(d, padding: false),
         true <- byte_size(x_bin) == 32 and byte_size(d_bin) == 32,
         rsa_priv <- :public_key.der_decode(:RSAPrivateKey, der_bin),
         true <- is_integer(rsa_private_key(rsa_priv, :modulus)) do
      [
        %{
          "created_at" => gen["created_at"] || now_unix(),
          "expires_at" => gen["expires_at"],
          "rs256" => %{
            "kid" => rs_kid,
            "n" => n,
            "e" => e,
            "priv_der" => der_b64,
            "rsa_priv_key" => rsa_priv
          },
          "eddsa" => %{
            "kid" => ed_kid,
            "x" => x,
            "d" => d,
            "x_bin" => x_bin,
            "d_bin" => d_bin
          }
        }
      ]
    else
      _ -> []
    end
  rescue
    _ -> []
  end

  defp hydrate_generation(_), do: []

  defp prune_expired_generations(generations, now) when is_list(generations) do
    Enum.filter(generations, fn gen ->
      exp = gen["expires_at"]
      is_nil(exp) or (is_integer(exp) and exp > now)
    end)
  end

  defp publish_generations(generations) when is_list(generations) do
    :persistent_term.put(@pt_key, %{generations: generations})
    :ok
  end

  defp ensure_generations!(now) do
    case current_generations() do
      [_ | _] = list ->
        pruned = prune_expired_generations(list, now)

        if pruned != [] do
          pruned
        else
          {:ok, fresh} = load_or_init!()
          fresh
        end

      [] ->
        {:ok, fresh} = load_or_init!()
        fresh
    end
  end

  defp fetch_active_generation(now) do
    case ensure_generations!(now) do
      [active | _] -> {:ok, active}
      _ -> {:error, :oidc_keys_unavailable}
    end
  end

  # --- Disk & PostgreSQL Storage Helpers ---

  defp read_keys_file(path) do
    with {:ok, sealed} <- File.read(path),
         {:ok, json_str} <- unseal_keystore_blob(sealed),
         {:ok, generations} <- decode_generations_json(json_str) do
      {:ok, generations}
    else
      _ -> :error
    end
  end

  defp persist_keys_file!(path, generations) do
    dir = Path.dirname(path)
    :ok = File.mkdir_p(dir)
    _ = File.chmod(dir, 0o700)

    sealed = generations |> encode_generations_json() |> seal_keystore_json()
    tmp = "#{path}.tmp.#{System.unique_integer([:positive])}"

    {:ok, io} = :file.open(tmp, [:write, :raw, :exclusive, :binary])

    try do
      :ok = File.chmod(tmp, 0o600)
      :ok = :file.write(io, sealed)
      :ok = :file.sync(io)
    after
      _ = :file.close(io)
    end

    :ok = File.rename(tmp, path)
    :ok = File.chmod(path, 0o600)
    :ok
  end

  defp load_or_init_postgres!(now) do
    case read_keys_postgres() do
      {:ok, list} when list != [] ->
        pruned = prune_expired_generations(list, now)
        generations = if pruned == [], do: [generate_generation(now)], else: pruned

        if generations != list do
          :ok = persist_keys_postgres!(generations)
          broadcast_oidc_invalidation()
        end

        publish_generations(generations)
        {:ok, generations}

      _ ->
        _ =
          WallyWest.ClusterLease.with_lease("workload_oidc_init", 10_000, fn _epoch ->
            case read_keys_postgres() do
              {:ok, existing} when existing != [] ->
                :ok

              _ ->
                initial = [generate_generation(now)]
                :ok = persist_keys_postgres!(initial)
                broadcast_oidc_invalidation()
                :ok
            end
          end)

        generations =
          case read_keys_postgres() do
            {:ok, loaded} when loaded != [] ->
              pruned = prune_expired_generations(loaded, now)
              if pruned == [], do: [generate_generation(now)], else: pruned

            _ ->
              initial = [generate_generation(now)]
              :ok = persist_keys_postgres!(initial)
              broadcast_oidc_invalidation()
              initial
          end

        publish_generations(generations)
        {:ok, generations}
    end
  end

  defp read_keys_postgres do
    raw_blob =
      case WallyWest.Storage.Postgres.get_system_kv(@kv_keys_v1) do
        {:ok, val} when is_binary(val) and val != "" -> val
        val when is_binary(val) and val != "" -> val
        _ -> nil
      end

    with true <- is_binary(raw_blob),
         {:ok, json_str} <- unseal_keystore_blob(raw_blob),
         {:ok, generations} <- decode_generations_json(json_str) do
      {:ok, generations}
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  defp persist_keys_postgres!(generations) do
    sealed = generations |> encode_generations_json() |> seal_keystore_json()
    :ok = WallyWest.Storage.Postgres.put_system_kv(@kv_keys_v1, sealed)
    :ok
  end

  defp broadcast_oidc_invalidation do
    if Code.ensure_loaded?(WallyWest.PubSub) and
         function_exported?(WallyWest.PubSub, :broadcast_invalidation, 1) do
      _ = WallyWest.PubSub.broadcast_invalidation(:workload_oidc)
    end

    :ok
  end

  # --- HKDF-SHA256 Master Key Derivation ---

  defp active_master_ikm do
    derive_ikm_from_secret(System.get_env("WALLY_MASTER_KEY"))
  end

  defp candidate_master_ikms do
    primary = active_master_ikm()

    case non_blank(System.get_env("WALLY_MASTER_KEY_PREVIOUS")) do
      prev when is_binary(prev) ->
        prev_ikm = derive_ikm_from_secret(prev)
        if prev_ikm == primary, do: [primary], else: [primary, prev_ikm]

      _ ->
        [primary]
    end
  end

  defp derive_ikm_from_secret(val) when is_binary(val) do
    trimmed = String.trim(val)

    cond do
      trimmed == "" ->
        :crypto.hash(:sha256, @dev_ikm_seed)

      byte_size(trimmed) == 64 and match?({:ok, _}, Base.decode16(trimmed, case: :mixed)) ->
        {:ok, bin} = Base.decode16(trimmed, case: :mixed)
        bin

      true ->
        :crypto.hash(:sha256, trimmed)
    end
  end

  defp derive_ikm_from_secret(_), do: :crypto.hash(:sha256, @dev_ikm_seed)

  defp derive_keystore_key32(ikm) when is_binary(ikm) do
    WallyWest.Integrations.hkdf_sha256(ikm, @keystore_hkdf_salt, @keystore_hkdf_info, 32)
  end

  defp derive_ticket_mac_key32(ikm) when is_binary(ikm) do
    WallyWest.Integrations.hkdf_sha256(ikm, @keystore_hkdf_salt, @ticket_hkdf_info, 32)
  end

  # --- Request Ticket HMAC Signing & Verification ---

  defp sign_ticket(payload_map) when is_map(payload_map) do
    payload_b64 = payload_map |> Jason.encode!() |> Base.url_encode64(padding: false)
    signing_input = @ticket_prefix <> "." <> payload_b64
    mac_key = derive_ticket_mac_key32(active_master_ikm())
    mac = :crypto.mac(:hmac, :sha256, mac_key, signing_input)
    signing_input <> "." <> Base.url_encode64(mac, padding: false)
  end

  defp verify_ticket(token, now)
       when is_binary(token) and byte_size(token) > 0 and byte_size(token) <= @max_ticket_bytes do
    with [@ticket_prefix, payload_b64, mac_b64] <- String.split(token, "."),
         {:ok, payload_json} <- strict_b64url_decode(payload_b64),
         {:ok, provided_mac} <- strict_b64url_decode(mac_b64),
         true <- byte_size(provided_mac) == 32,
         signing_input = @ticket_prefix <> "." <> payload_b64,
         true <- valid_ticket_hmac?(signing_input, provided_mac),
         {:ok, payload} <- Jason.decode(payload_json),
         true <- valid_ticket_shape?(payload) do
      if payload["exp"] > now do
        {:ok, payload}
      else
        {:error, :expired_oidc_ticket}
      end
    else
      _ -> {:error, :invalid_oidc_ticket}
    end
  end

  defp verify_ticket(_, _), do: {:error, :invalid_oidc_ticket}

  defp valid_ticket_hmac?(signing_input, provided_mac) do
    Enum.any?(candidate_master_ikms(), fn ikm ->
      mac_key = derive_ticket_mac_key32(ikm)
      expected_mac = :crypto.mac(:hmac, :sha256, mac_key, signing_input)
      :crypto.hash_equals(expected_mac, provided_mac)
    end)
  end

  defp valid_ticket_shape?(payload) when is_map(payload) do
    is_binary(payload["job_id"]) and payload["job_id"] != "" and
      is_binary(payload["trigger_id"]) and payload["trigger_id"] != "" and
      is_binary(payload["pipeline_id"]) and payload["pipeline_id"] != "" and
      is_binary(payload["step_key"]) and payload["step_key"] != "" and
      is_integer(payload["exp"]) and is_integer(payload["lease_epoch"])
  end

  defp valid_ticket_shape?(_), do: false

  # --- Live Job, Lease & Policy Validation ---

  defp validate_live_job_state(ticket) do
    job = WallyWest.Queue.get_job(ticket["job_id"])
    trigger = WallyWest.Queue.get_trigger(ticket["trigger_id"])
    pipeline = WallyWest.Queue.get_pipeline(ticket["pipeline_id"])

    cond do
      not is_map(job) ->
        {:error, :job_not_running}

      field(job, :status, "status") != "running" or
          field(job, :superseded, "superseded") == true ->
        {:error, :job_not_running}

      field(job, :trigger_id, "trigger_id") != ticket["trigger_id"] or
        field(job, :pipeline_id, "pipeline_id") != ticket["pipeline_id"] or
          field(job, :step_key, "step_key") != ticket["step_key"] ->
        {:error, :invalid_oidc_ticket}

      stale_lease?(job, ticket) ->
        {:error, :stale_lease}

      fork_trigger?(trigger) ->
        {:error, :fork_oidc_forbidden}

      not is_map(trigger) or not is_map(pipeline) ->
        {:error, :job_not_running}

      true ->
        step = step_of(job, trigger, pipeline)

        if is_map(step) and step_permission_write?(step) do
          {:ok, job, trigger, pipeline, step}
        else
          {:error, :oidc_permission_denied}
        end
    end
  end

  defp stale_lease?(job, ticket) do
    ticket_lease_id = ticket["lease_id"]
    ticket_epoch = ticket["lease_epoch"] || 0
    job_lease_id = field(job, :lease_id, "lease_id")
    job_epoch = field(job, :lease_epoch, "lease_epoch") || 0

    cond do
      is_binary(ticket_lease_id) and ticket_lease_id != "" ->
        job_epoch != ticket_epoch or (is_binary(job_lease_id) and job_lease_id != ticket_lease_id)

      true ->
        job_epoch != ticket_epoch
    end
  end

  defp validate_audience(requested_aud) do
    candidate =
      if requested_aud in [nil, ""] do
        System.get_env("WALLY_OIDC_DEFAULT_AUDIENCE")
      else
        requested_aud
      end

    cond do
      not is_binary(candidate) ->
        {:error, :invalid_audience}

      byte_size(candidate) < 1 or byte_size(candidate) > @max_audience_bytes ->
        {:error, :invalid_audience}

      not String.valid?(candidate) or String.trim(candidate) == "" ->
        {:error, :invalid_audience}

      has_control_chars?(candidate) ->
        {:error, :invalid_audience}

      true ->
        {:ok, candidate}
    end
  end

  defp has_control_chars?(bin) when is_binary(bin) do
    bin
    |> :binary.bin_to_list()
    |> Enum.any?(fn byte -> byte <= 0x1F or byte == 0x7F end)
  end

  defp validate_signing_alg(nil), do: {:ok, "RS256"}
  defp validate_signing_alg("RS256"), do: {:ok, "RS256"}
  defp validate_signing_alg(:RS256), do: {:ok, "RS256"}
  defp validate_signing_alg("EdDSA"), do: {:ok, "EdDSA"}
  defp validate_signing_alg(:EdDSA), do: {:ok, "EdDSA"}
  defp validate_signing_alg(_), do: {:error, :unsupported_alg}

  # --- JWT Signing & Verification Internals ---

  defp sign_oidc_jwt("RS256", claims, gen) do
    rs = gen["rs256"]
    kid = rs["kid"]
    header = %{"alg" => "RS256", "typ" => "JWT", "kid" => kid}
    signing_input = encode_jws_signing_input(header, claims)
    sig = :public_key.sign(signing_input, :sha256, rs["rsa_priv_key"])
    jwt = signing_input <> "." <> Base.url_encode64(sig, padding: false)
    {jwt, kid}
  end

  defp sign_oidc_jwt("EdDSA", claims, gen) do
    ed = gen["eddsa"]
    kid = ed["kid"]
    header = %{"alg" => "EdDSA", "typ" => "JWT", "kid" => kid}
    signing_input = encode_jws_signing_input(header, claims)
    sig = :crypto.sign(:eddsa, :none, signing_input, [ed["d_bin"], :ed25519])
    jwt = signing_input <> "." <> Base.url_encode64(sig, padding: false)
    {jwt, kid}
  end

  defp encode_jws_signing_input(header, claims) do
    h_b64 = header |> Jason.encode!() |> Base.url_encode64(padding: false)
    p_b64 = claims |> Jason.encode!() |> Base.url_encode64(padding: false)
    h_b64 <> "." <> p_b64
  end

  defp split_jws_segments(jwt) when is_binary(jwt) do
    case String.split(jwt, ".") do
      [h, p, s] when h != "" and p != "" and s != "" -> {:ok, [h, p, s]}
      _ -> {:error, :malformed_jwt}
    end
  end

  defp decode_oidc_header(h_json) do
    case Jason.decode(h_json) do
      {:ok, %{"alg" => alg, "kid" => kid} = hdr}
      when alg in @supported_algs and is_binary(kid) and byte_size(kid) > 0 and
             byte_size(kid) <= 128 ->
        forbidden_keys = ["crit", "jku", "jwk", "x5u", "x5c"]

        cond do
          Enum.any?(forbidden_keys, &Map.has_key?(hdr, &1)) ->
            {:error, :forbidden_jwt_header}

          Map.has_key?(hdr, "typ") and hdr["typ"] not in ["JWT", "openid-id-token+jwt", "at+jwt"] ->
            {:error, :invalid_jwt_typ}

          true ->
            {:ok, hdr}
        end

      {:ok, %{"alg" => _}} ->
        {:error, :unsupported_alg}

      _ ->
        {:error, :invalid_jwt_header}
    end
  end

  defp find_published_jwk(kid, alg, now) do
    case Enum.find(jwks(now)["keys"], fn k -> k["kid"] == kid and k["alg"] == alg end) do
      %{} = jwk -> {:ok, jwk}
      nil -> {:error, :unknown_kid}
    end
  end

  defp verify_jws_signature("RS256", %{"kty" => "RSA", "n" => n_b64, "e" => e_b64}, input, sig) do
    with {:ok, n_bin} <- strict_b64url_decode(n_b64),
         {:ok, e_bin} <- strict_b64url_decode(e_b64),
         true <- byte_size(n_bin) >= 256 and byte_size(e_bin) >= 1,
         true <- byte_size(sig) == byte_size(n_bin) do
      rsa_pub =
        rsa_public_key(
          modulus: :binary.decode_unsigned(n_bin, :big),
          publicExponent: :binary.decode_unsigned(e_bin, :big)
        )

      if :public_key.verify(input, :sha256, sig, rsa_pub) do
        :ok
      else
        {:error, :invalid_signature}
      end
    else
      _ -> {:error, :invalid_signature}
    end
  end

  defp verify_jws_signature(
         "EdDSA",
         %{"kty" => "OKP", "crv" => "Ed25519", "x" => x_b64},
         input,
         sig
       ) do
    with {:ok, x_bin} <- strict_b64url_decode(x_b64),
         true <- byte_size(x_bin) == 32 and byte_size(sig) == 64,
         true <- :crypto.verify(:eddsa, :none, input, sig, [x_bin, :ed25519]) do
      :ok
    else
      _ -> {:error, :invalid_signature}
    end
  end

  defp verify_jws_signature(_, _, _, _), do: {:error, :invalid_signature}

  defp decode_claims_map(p_json) do
    case Jason.decode(p_json) do
      {:ok, claims} when is_map(claims) -> {:ok, claims}
      _ -> {:error, :invalid_claims_json}
    end
  end

  defp validate_verified_claims(claims, expected_iss, expected_aud, now) do
    cond do
      claims["iss"] != expected_iss ->
        {:error, :invalid_issuer}

      claims["aud"] != expected_aud ->
        {:error, :invalid_audience}

      not is_binary(claims["sub"]) or claims["sub"] == "" ->
        {:error, :invalid_subject}

      not is_binary(claims["jti"]) or claims["jti"] == "" ->
        {:error, :invalid_jti}

      not is_integer(claims["iat"]) or not is_integer(claims["nbf"]) or
          not is_integer(claims["exp"]) ->
        {:error, :invalid_timestamps}

      claims["exp"] <= now ->
        {:error, :token_expired}

      claims["nbf"] > now ->
        {:error, :token_not_yet_valid}

      true ->
        :ok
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

  # --- Step, Trigger & Claim Normalization Helpers ---

  defp step_permission_write?(step) when is_map(step) do
    Map.get(step, :id_token) == "write" or
      Map.get(step, "id_token") == "write" or
      get_in_perm(step) == "write"
  end

  defp step_permission_write?(_), do: false

  defp get_in_perm(step) when is_map(step) do
    case Map.get(step, :permissions) || Map.get(step, "permissions") do
      perms when is_map(perms) ->
        Map.get(perms, "id_token") || Map.get(perms, :id_token)

      _ ->
        nil
    end
  end

  defp step_of(job, trigger, pipeline) when is_map(job) do
    step_key = field(job, :step_key, "step_key")

    trigger_steps =
      if is_map(trigger), do: field(trigger, :steps, "steps"), else: nil

    pipeline_steps =
      if is_map(pipeline), do: field(pipeline, :steps, "steps"), else: nil

    find_step_in_list(trigger_steps, step_key) ||
      find_step_in_list(pipeline_steps, step_key) ||
      inline_job_step(job, step_key)
  end

  defp find_step_in_list(steps, step_key) when is_list(steps) and is_binary(step_key) do
    Enum.find(steps, fn
      s when is_map(s) -> field(s, :key, "key") == step_key
      _ -> false
    end)
  end

  defp find_step_in_list(_, _), do: nil

  defp inline_job_step(job, step_key) do
    case field(job, :step, "step") do
      %{} = s ->
        k = field(s, :key, "key")
        if is_nil(k) or k == step_key, do: s, else: nil

      _ ->
        nil
    end
  end

  defp step_timeout_seconds(step) when is_map(step) do
    case field(step, :timeout_seconds, "timeout_seconds") do
      n when is_integer(n) and n > 0 -> n
      _ -> 300
    end
  end

  defp step_timeout_seconds(_), do: 300

  defp normalize_full_ref(trigger) when is_map(trigger) do
    explicit_ref = non_blank(field(trigger, :ref, "ref"))
    tag = non_blank(field(trigger, :tag, "tag"))
    branch = non_blank(field(trigger, :branch, "branch"))
    event = non_blank(field(trigger, :event, "event"))
    kind = non_blank(field(trigger, :kind, "kind"))

    cond do
      is_binary(explicit_ref) and String.starts_with?(explicit_ref, "refs/") ->
        explicit_ref

      is_binary(explicit_ref) ->
        "refs/heads/" <> String.trim_leading(explicit_ref, "/")

      is_binary(tag) and String.starts_with?(tag, "refs/") ->
        tag

      is_binary(tag) ->
        "refs/tags/" <> String.trim_leading(tag, "/")

      is_binary(branch) and String.starts_with?(branch, "refs/") ->
        branch

      is_binary(branch) and (event in ["tag", "tag_push", "release"] or kind == "tag") ->
        "refs/tags/" <> String.trim_leading(branch, "/")

      is_binary(branch) ->
        "refs/heads/" <> String.trim_leading(branch, "/")

      true ->
        "refs/heads/main"
    end
  end

  defp normalize_full_ref(_), do: "refs/heads/main"

  defp trigger_actor(trigger) when is_map(trigger) do
    case non_blank(field(trigger, :actor, "actor")) do
      actor when is_binary(actor) ->
        actor

      nil ->
        case field(trigger, :triggered_by, "triggered_by") do
          s when is_binary(s) ->
            non_blank(s) || "system"

          m when is_map(m) ->
            non_blank(field(m, :email, "email")) ||
              non_blank(field(m, :login, "login")) ||
              non_blank(field(m, :username, "username")) ||
              non_blank(field(m, :principal_id, "principal_id")) ||
              non_blank(field(m, :display_name, "display_name")) ||
              non_blank(field(m, :method, "method")) ||
              "system"

          _ ->
            "system"
        end
    end
  end

  defp trigger_actor(_), do: "system"

  defp sanitize_sub_component(value) when is_binary(value) do
    value
    |> String.replace(["\r", "\n", <<0>>], "")
    |> String.replace(":", "%3A")
  end

  defp trigger_env_value(trigger, env_key) when is_map(trigger) and is_binary(env_key) do
    case Map.get(trigger, :env) || Map.get(trigger, "env") do
      env when is_map(env) -> Map.get(env, env_key)
      _ -> nil
    end
  end

  defp truthy_flag?(true), do: true

  defp truthy_flag?(val) when is_binary(val) do
    String.downcase(String.trim(val)) in ["true", "1", "yes"]
  end

  defp truthy_flag?(_), do: false

  defp resolve_overlap_seconds(opts) do
    case Keyword.get(opts, :overlap_seconds, @default_overlap_seconds) do
      n when is_integer(n) and n >= 0 -> n
      _ -> @default_overlap_seconds
    end
  end

  defp resolve_token_ttl_seconds(opts) do
    case Keyword.get(opts, :ttl_seconds) do
      n when is_integer(n) ->
        clamp_ttl(n)

      _ ->
        case System.get_env("WALLY_OIDC_TOKEN_TTL_SECONDS") do
          raw when is_binary(raw) ->
            case Integer.parse(String.trim(raw)) do
              {n, ""} when n > 0 -> clamp_ttl(n)
              _ -> @default_token_ttl_seconds
            end

          _ ->
            @default_token_ttl_seconds
        end
    end
  end

  defp clamp_ttl(n) when is_integer(n) do
    n |> max(@min_token_ttl_seconds) |> min(@max_token_ttl_seconds)
  end

  defp field(map, atom_key, str_key) when is_map(map) do
    cond do
      Map.has_key?(map, atom_key) -> Map.get(map, atom_key)
      Map.has_key?(map, str_key) -> Map.get(map, str_key)
      true -> nil
    end
  end

  defp field(_, _, _), do: nil

  defp non_blank(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp non_blank(_), do: nil

  defp now_unix, do: System.system_time(:second)
end
