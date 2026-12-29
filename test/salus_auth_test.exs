defmodule WallyWest.SalusAuthTest do
  use ExUnit.Case, async: false
  import Plug.Test
  import Plug.Conn

  alias WallyWest.Auth.Salus
  alias WallyWest.Router

  defmodule MockSalusPlug do
    use Plug.Router
    plug(:match)
    plug(Plug.Parsers, parsers: [:json], pass: ["application/json"], json_decoder: Jason)
    plug(:dispatch)

    @sessions_table :mock_salus_sessions
    @users_table :mock_salus_users
    @mock_tenant_id "0193cf80-0000-7000-8000-000000000000"

    def ensure_sessions_table do
      case :ets.whereis(@sessions_table) do
        :undefined ->
          try do
            :ets.new(@sessions_table, [:named_table, :public, :set])
          rescue
            ArgumentError -> @sessions_table
          end

        tid ->
          tid
      end
    end

    def ensure_users_table do
      case :ets.whereis(@users_table) do
        :undefined ->
          try do
            :ets.new(@users_table, [:named_table, :public, :set])
          rescue
            ArgumentError -> @users_table
          end

        tid ->
          tid
      end
    end

    def reset_sessions do
      ensure_sessions_table()
      ensure_users_table()
      :ets.delete_all_objects(@sessions_table)
      :ets.delete_all_objects(@users_table)

      seed_users = [
        %{
          "principal_id" => "0193cf80-0001-7000-8000-000000000001",
          "tenant_id" => @mock_tenant_id,
          "email" => "admin@example.internal",
          "display_name" => "Sovereign Admin",
          "status" => "active",
          "mfa_totp_enabled" => false,
          "direct_roles" => ["wally:admin", "iam:tenant:admin"]
        },
        %{
          "principal_id" => "0193cf80-0002-7000-8000-000000000002",
          "tenant_id" => @mock_tenant_id,
          "email" => "totp@example.internal",
          "display_name" => "MFA Admin",
          "status" => "active",
          "mfa_totp_enabled" => true,
          "direct_roles" => ["wally:admin"]
        },
        %{
          "principal_id" => "0193cf80-0003-7000-8000-000000000003",
          "tenant_id" => @mock_tenant_id,
          "email" => "viewer@example.internal",
          "display_name" => "Read Only Viewer",
          "status" => "active",
          "mfa_totp_enabled" => false,
          "direct_roles" => ["wally:viewer", "wally:pipelines:read"]
        },
        %{
          "principal_id" => "0193cf80-0004-7000-8000-000000000004",
          "tenant_id" => @mock_tenant_id,
          "email" => "operator@example.internal",
          "display_name" => "Pipeline Operator",
          "status" => "active",
          "mfa_totp_enabled" => false,
          "direct_roles" => ["wally:operator", "wally:runs:trigger"]
        }
      ]

      Enum.each(seed_users, fn u -> :ets.insert(@users_table, {u["principal_id"], u}) end)
      :ok
    end

    get "/health" do
      body = %{
        "status" => "ok",
        "service" => "sovereign-iam",
        "version" => "1.0.0",
        "pqc_kat_verified" => true,
        "active_suites" => ["Ed25519+ML-DSA-65", "X25519MLKEM768", "SLH-DSA-SHAKE-128f"]
      }

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, Jason.encode!(body))
    end

    get "/ready" do
      body = %{
        "ready" => true,
        "pqc_kat_verified" => true,
        "postgres_ok" => true,
        "vault_ok" => true,
        "outbox_lag_events" => 0
      }

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, Jason.encode!(body))
    end

    get "/t/default/.well-known/openid-configuration" do
      issuer =
        Application.get_env(:wally_west, :mock_salus_issuer, "http://127.0.0.1:8460/t/default")

      body = %{
        "issuer" => issuer,
        "authorization_endpoint" => issuer <> "/oauth2/authorize",
        "token_endpoint" => issuer <> "/oauth2/token",
        "pushed_authorization_request_endpoint" => issuer <> "/oauth2/par",
        "introspection_endpoint" => issuer <> "/oauth2/introspect",
        "revocation_endpoint" => issuer <> "/oauth2/revoke",
        "jwks_uri" => issuer <> "/.well-known/jwks.json",
        "pqc_jwks_uri" => issuer <> "/.well-known/pqc-jwks.json",
        "code_challenge_methods_supported" => ["S256"],
        "id_token_signing_alg_values_supported" => ["EdDSA"],
        "token_exchange_pqc_suites_supported" => ["Ed25519+ML-DSA-65"]
      }

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, Jason.encode!(body))
    end

    get "/t/default/.well-known/jwks.json" do
      if :ets.whereis(:mock_salus_jwks_hits) != :undefined do
        :ets.update_counter(:mock_salus_jwks_hits, :hits, {2, 1}, {:hits, 0})
      end

      keys =
        case Application.get_env(:wally_west, :mock_salus_jwks_keys) do
          list when is_list(list) ->
            list

          _ ->
            pub = Application.fetch_env!(:wally_west, :mock_salus_ed25519_pub)
            x_b64 = Base.url_encode64(pub, padding: false)

            [
              %{
                "kty" => "OKP",
                "crv" => "Ed25519",
                "alg" => "EdDSA",
                "use" => "sig",
                "kid" => "default-sig-01",
                "x" => x_b64
              }
            ]
        end

      body = %{"keys" => keys}

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, Jason.encode!(body))
    end

    get "/t/default/.well-known/pqc-jwks.json" do
      pub = Application.fetch_env!(:wally_west, :mock_salus_ed25519_pub)
      x_b64 = Base.url_encode64(pub, padding: false)

      body = %{
        "keys" => [
          %{
            "kid" => "default-pqc-01",
            "kty" => "PQC-COMPOSITE",
            "alg" => "Ed25519+ML-DSA-65",
            "suite_id" => "nist-l3-hybrid-v1",
            "status" => "active",
            "ed25519_pub_b64u" => x_b64,
            "mldsa65_pub_b64u" => "mldsa65_pub_fixture_b64u",
            "not_before" => "2026-01-01T00:00:00Z",
            "expires_at" => "2027-01-01T00:00:00Z"
          }
        ]
      }

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, Jason.encode!(body))
    end

    post "/api/v1/defense/challenge" do
      body = %{
        "challenge_id" => "0193cf91-1100-7000-9a00-001122334455",
        "required_tier" => "tier0_nonce",
        "nonce_b64u" => "nonce_tier0_fixture",
        "hmac_tag_b64u" => "hmac_tier0_fixture",
        "accessible_instructions" => "Verificacao automatica Tier 0.",
        "expires_at" => "2026-12-31T23:59:59Z"
      }

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, Jason.encode!(body))
    end

    post "/api/v1/defense/verify" do
      proof = conn.body_params["proof"] || %{}

      if proof["kind"] == "hmac_nonce_v1" and proof["nonce_b64u"] == "nonce_tier0_fixture" do
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(
          200,
          Jason.encode!(%{
            "attestation_token" => "sat_v1.valid_tier0_ticket",
            "verified_tier" => "tier0_nonce",
            "single_use" => true,
            "expires_at" => "2026-12-31T23:59:59Z"
          })
        )
      else
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(403, Jason.encode!(%{"error" => "FORBIDDEN"}))
      end
    end

    post "/t/default/authn/login" do
      ensure_sessions_table()
      ensure_users_table()
      params = conn.body_params
      email = params["email"]
      password = params["password"]
      totp_code = params["totp_code"]
      attestation = get_req_header(conn, "x-bot-attestation") |> List.first()

      cond do
        email == "locked@example.internal" ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(423, Jason.encode!(%{"error" => "ACCOUNT_LOCKED"}))

        email == "ratelimit@example.internal" ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(429, Jason.encode!(%{"error" => "RATE_LIMITED"}))

        email == "bothard@example.internal" ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(403, Jason.encode!(%{"error" => "BOT_ATTESTATION_REQUIRED"}))

        email == "botgate@example.internal" and attestation != "sat_v1.valid_tier0_ticket" ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(403, Jason.encode!(%{"error" => "BOT_ATTESTATION_REQUIRED"}))

        email == "totp@example.internal" and password == "SalusPqc!2026" and
            (not is_binary(totp_code) or String.trim(totp_code) == "") ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(
            401,
            Jason.encode!(%{
              "error" => "UNAUTHORIZED",
              "message" => "TOTP MFA code required for this principal"
            })
          )

        email == "totp@example.internal" and password == "SalusPqc!2026" and
            totp_code != "654321" ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(
            401,
            Jason.encode!(%{
              "error" => "UNAUTHORIZED",
              "message" => "invalid TOTP MFA code"
            })
          )

        password == "SalusPqc!2026" and
            (email == "botgate@example.internal" or find_user_by_email(email) != nil) ->
          user =
            find_user_by_email(email) ||
              %{
                "principal_id" => "0193cf80-0001-7000-8000-000000000001",
                "tenant_id" => @mock_tenant_id,
                "email" => email,
                "display_name" => "Sovereign Admin",
                "status" => "active",
                "mfa_totp_enabled" => false,
                "direct_roles" => ["wally:admin", "iam:tenant:admin"]
              }

          if user["status"] == "locked" do
            conn
            |> put_resp_content_type("application/json")
            |> send_resp(423, Jason.encode!(%{"error" => "ACCOUNT_LOCKED"}))
          else
            raw_sid =
              "phantom_" <> (:crypto.strong_rand_bytes(24) |> Base.url_encode64(padding: false))

            now = DateTime.utc_now()
            exp = DateTime.add(now, 28_800, :second)

            principal = %{
              "principal_id" => user["principal_id"],
              "tenant_id" => user["tenant_id"],
              "email" => user["email"],
              "display_name" => user["display_name"],
              "amr" => if(totp_code, do: ["pwd", "otp"], else: ["pwd"]),
              "mfa_totp_enabled" => user["mfa_totp_enabled"] == true,
              "direct_roles" => user["direct_roles"],
              "transport_pqc_suite" => "X25519MLKEM768"
            }

            :ets.insert(@sessions_table, {raw_sid, principal["principal_id"]})

            resp = %{
              "principal_id" => principal["principal_id"],
              "tenant_id" => principal["tenant_id"],
              "email" => principal["email"],
              "display_name" => principal["display_name"],
              "amr" => principal["amr"],
              "mfa_totp_enabled" => principal["mfa_totp_enabled"],
              "direct_roles" => principal["direct_roles"],
              "session" => %{
                "session_id" => "0193cf80-9999-7000-8000-000000000099",
                "issued_at" => DateTime.to_iso8601(now),
                "expires_at" => DateTime.to_iso8601(exp),
                "transport_pqc_suite" => "X25519MLKEM768"
              }
            }

            # Salus nativo emite "; Secure", reproduzindo o cenário real de produção!
            salus_cookie =
              "sovereign_iam_sid=#{raw_sid}; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=28800"

            conn
            |> put_resp_header("set-cookie", salus_cookie)
            |> put_resp_content_type("application/json")
            |> send_resp(200, Jason.encode!(resp))
          end

        true ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(401, Jason.encode!(%{"error" => "UNAUTHORIZED"}))
      end
    end

    get "/t/default/authn/me" do
      ensure_sessions_table()
      ensure_users_table()

      with sid when is_binary(sid) <- extract_sid_cookie(conn),
           [{^sid, pid}] <- :ets.lookup(@sessions_table, sid),
           [{^pid, user}] <- :ets.lookup(@users_table, pid),
           true <- user["status"] == "active" do
        principal = %{
          "principal_id" => user["principal_id"],
          "tenant_id" => user["tenant_id"],
          "email" => user["email"],
          "display_name" => user["display_name"],
          "amr" => if(user["mfa_totp_enabled"], do: ["pwd", "otp"], else: ["pwd"]),
          "mfa_totp_enabled" => user["mfa_totp_enabled"] == true,
          "direct_roles" => user["direct_roles"],
          "transport_pqc_suite" => "X25519MLKEM768"
        }

        conn
        |> put_resp_content_type("application/json")
        |> send_resp(200, Jason.encode!(principal))
      else
        _ ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(401, Jason.encode!(%{"error" => "UNAUTHORIZED"}))
      end
    end

    post "/t/default/authn/logout" do
      ensure_sessions_table()

      case extract_sid_cookie(conn) do
        sid when is_binary(sid) ->
          :ets.delete(@sessions_table, sid)

          conn
          |> put_resp_header(
            "set-cookie",
            "sovereign_iam_sid=; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=0"
          )
          |> send_resp(204, "")

        nil ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(401, Jason.encode!(%{"error" => "UNAUTHORIZED"}))
      end
    end

    post "/t/default/oauth2/token" do
      params = conn.body_params

      cond do
        params["client_id"] != "siam_wally" or params["client_secret"] != "secret_ok" ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(401, Jason.encode!(%{"error" => "invalid_client"}))

        params["grant_type"] == "urn:ietf:params:oauth:grant-type:token-exchange" ->
          resp = %{
            "access_token" => "hdr.pay.ed25519sig.mldsa65sig",
            "token_type" => "Bearer",
            "expires_in" => 300,
            "scope" => params["scope"] || "wally:api",
            "token_format" => "hybrid_pqc_mldsa65"
          }

          conn
          |> put_resp_content_type("application/json")
          |> send_resp(200, Jason.encode!(resp))

        params["grant_type"] == "client_credentials" ->
          req_type = params["requested_token_type"]

          {token, fmt, suite} =
            cond do
              params["scope"] == "iam:authz:check" ->
                {"introspect.service.token", "hybrid_pqc_mldsa65", "Ed25519+ML-DSA-65"}

              String.contains?(params["scope"] || "", "iam:admin") ->
                {"users.admin.service.token", "hybrid_pqc_mldsa65", "Ed25519+ML-DSA-65"}

              req_type in [
                "MLDSA65-Ed25519-SHA512",
                "urn:sovereign:params:oauth:token-type:pqc-composite-jws"
              ] ->
                hdr =
                  Base.url_encode64(
                    Jason.encode!(%{"alg" => "MLDSA65-Ed25519-SHA512", "typ" => "at+jwt"}),
                    padding: false
                  )

                {"#{hdr}.pay.rfc10073sig", nil, "MLDSA65-Ed25519-SHA512"}

              req_type in ["ML-DSA-65", "urn:sovereign:params:oauth:token-type:mldsa65-jws"] ->
                hdr =
                  Base.url_encode64(
                    Jason.encode!(%{"alg" => "ML-DSA-65", "typ" => "at+jwt"}),
                    padding: false
                  )

                {"#{hdr}.pay.mldsa65akpsig", nil, "ML-DSA-65"}

              true ->
                {"hdr.pay.ed25519sig.mldsa65sig", "hybrid_pqc_mldsa65", "Ed25519+ML-DSA-65"}
            end

          resp =
            %{
              "access_token" => token,
              "token_type" => "Bearer",
              "expires_in" => 600,
              "scope" => params["scope"] || "wally:api",
              "suite_id" => suite
            }
            |> then(fn m ->
              if is_binary(fmt), do: Map.put(m, "token_format", fmt), else: m
            end)

          conn
          |> put_resp_content_type("application/json")
          |> send_resp(200, Jason.encode!(resp))

        true ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(400, Jason.encode!(%{"error" => "unsupported_grant_type"}))
      end
    end

    post "/t/default/oauth2/introspect" do
      token = conn.body_params["token"]

      resp =
        cond do
          token == "hdr.pay.ed25519sig.mldsa65sig" ->
            %{
              "active" => true,
              "sub" => "siam_wally",
              "aud" => "wally-west-api",
              "scope" => "wally:api wally:pipelines:read",
              "token_format" => "hybrid_pqc_mldsa65"
            }

          token == "hdr.pay.otheraud.mldsa65sig" ->
            %{
              "active" => true,
              "sub" => "siam_other",
              "aud" => "other-api",
              "scope" => "wally:api",
              "token_format" => "hybrid_pqc_mldsa65"
            }

          token == "users.admin.service.token" ->
            %{
              "active" => true,
              "sub" => "siam_wally",
              "tenant_id" => @mock_tenant_id,
              "aud" => "sovereign-iam-api",
              "scope" => "iam:admin iam:users:read iam:users:write",
              "token_format" => "hybrid_pqc_mldsa65"
            }

          is_binary(Application.get_env(:wally_west, :mock_salus_mldsa_active_token)) and
              token == Application.get_env(:wally_west, :mock_salus_mldsa_active_token) ->
            %{
              "active" => true,
              "sub" => "siam_pqc_client",
              "aud" => "wally-west-api",
              "scope" => "wally:api wally:pipelines:read",
              "token_format" => "mldsa65_jwt"
            }

          true ->
            %{"active" => false}
        end

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, Jason.encode!(resp))
    end

    post "/t/default/oauth2/revoke" do
      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, Jason.encode!(%{"revoked" => true}))
    end

    get "/api/v1/tenants" do
      if mock_users_authorized?(conn) do
        body = %{
          "data" => [
            %{
              "id" => @mock_tenant_id,
              "slug" => "default",
              "display_name" => "Default Tenant",
              "bot_defense_mode" => "sovereign_lan_offline",
              "active_key_id" => "default-pqc-01"
            }
          ],
          "total" => 1,
          "page" => 1,
          "limit" => 20
        }

        conn
        |> put_resp_content_type("application/json")
        |> send_resp(200, Jason.encode!(body))
      else
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(401, Jason.encode!(%{"error" => "UNAUTHORIZED"}))
      end
    end

    get "/api/v1/tenants/:tenant_id/users" do
      ensure_users_table()

      cond do
        not mock_users_authorized?(conn) ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(403, Jason.encode!(%{"error" => "FORBIDDEN"}))

        tenant_id != @mock_tenant_id ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(404, Jason.encode!(%{"error" => "NOT_FOUND"}))

        true ->
          users =
            :ets.tab2list(@users_table)
            |> Enum.map(fn {_id, u} -> u end)
            |> Enum.sort_by(& &1["email"])

          conn
          |> put_resp_content_type("application/json")
          |> send_resp(200, Jason.encode!(%{"data" => users, "total" => length(users)}))
      end
    end

    post "/api/v1/tenants/:tenant_id/users" do
      ensure_users_table()
      params = conn.body_params
      email = String.trim(params["email"] || "")
      password = params["password"] || ""

      cond do
        not mock_users_authorized?(conn) ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(403, Jason.encode!(%{"error" => "FORBIDDEN"}))

        tenant_id != @mock_tenant_id ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(404, Jason.encode!(%{"error" => "NOT_FOUND"}))

        find_user_by_email(email) != nil ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(
            409,
            Jason.encode!(%{"error" => "CONFLICT", "message" => "email already registered"})
          )

        String.length(password) < 12 ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(
            422,
            Jason.encode!(%{
              "error" => "UNPROCESSABLE",
              "message" => "password must be at least 12 characters"
            })
          )

        true ->
          new_id = "0193cf80-0099-7000-8000-000000000099"

          user = %{
            "principal_id" => new_id,
            "tenant_id" => @mock_tenant_id,
            "email" => email,
            "display_name" => params["display_name"] || email,
            "status" => "active",
            "mfa_totp_enabled" => params["enable_totp"] == true,
            "direct_roles" => params["roles"] || params["direct_roles"] || ["wally:viewer"]
          }

          :ets.insert(@users_table, {new_id, user})

          resp =
            if user["mfa_totp_enabled"] do
              Map.put(
                user,
                "totp_provisioning_uri",
                "otpauth://totp/Salus:#{email}?secret=JBSWY3DPEHPK3PXP"
              )
            else
              user
            end

          conn
          |> put_resp_content_type("application/json")
          |> send_resp(201, Jason.encode!(resp))
      end
    end

    patch "/api/v1/tenants/:tenant_id/users/:principal_id" do
      ensure_users_table()
      params = conn.body_params

      cond do
        not mock_users_authorized?(conn) ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(403, Jason.encode!(%{"error" => "FORBIDDEN"}))

        tenant_id != @mock_tenant_id ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(404, Jason.encode!(%{"error" => "NOT_FOUND"}))

        true ->
          case :ets.lookup(@users_table, principal_id) do
            [{^principal_id, existing}] ->
              updated =
                existing
                |> Map.put("display_name", params["display_name"] || existing["display_name"])
                |> Map.put("status", params["status"] || existing["status"])
                |> Map.put(
                  "direct_roles",
                  params["roles"] || params["direct_roles"] || existing["direct_roles"]
                )

              :ets.insert(@users_table, {principal_id, updated})

              conn
              |> put_resp_content_type("application/json")
              |> send_resp(200, Jason.encode!(updated))

            [] ->
              conn
              |> put_resp_content_type("application/json")
              |> send_resp(404, Jason.encode!(%{"error" => "NOT_FOUND"}))
          end
      end
    end

    delete "/api/v1/tenants/:tenant_id/users/:principal_id" do
      ensure_users_table()
      ensure_sessions_table()

      cond do
        not mock_users_authorized?(conn) ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(403, Jason.encode!(%{"error" => "FORBIDDEN"}))

        tenant_id != @mock_tenant_id ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(404, Jason.encode!(%{"error" => "NOT_FOUND"}))

        true ->
          case :ets.lookup(@users_table, principal_id) do
            [{^principal_id, _existing}] ->
              :ets.delete(@users_table, principal_id)
              :ets.match_delete(@sessions_table, {:_, principal_id})
              send_resp(conn, 204, "")

            [] ->
              conn
              |> put_resp_content_type("application/json")
              |> send_resp(404, Jason.encode!(%{"error" => "NOT_FOUND"}))
          end
      end
    end

    defp find_user_by_email(email) when is_binary(email) do
      ensure_users_table()

      :ets.tab2list(@users_table)
      |> Enum.find_value(fn {_id, u} -> if u["email"] == email, do: u end)
    end

    defp find_user_by_email(_), do: nil

    defp mock_users_authorized?(conn) do
      ensure_sessions_table()
      ensure_users_table()
      auth = get_req_header(conn, "authorization") |> List.first()

      cond do
        auth == "Bearer users.admin.service.token" ->
          true

        true ->
          with sid when is_binary(sid) <- extract_sid_cookie(conn),
               [{^sid, pid}] <- :ets.lookup(@sessions_table, sid),
               [{^pid, user}] <- :ets.lookup(@users_table, pid) do
            roles = user["direct_roles"] || []
            "wally:admin" in roles or "iam:admin" in roles
          else
            _ -> false
          end
      end
    end

    defp extract_sid_cookie(conn) do
      conn
      |> get_req_header("cookie")
      |> Enum.flat_map(&String.split(&1, ";"))
      |> Enum.find_value(fn part ->
        case String.split(String.trim(part), "=", parts: 2) do
          ["sovereign_iam_sid", val] when val != "" -> String.trim(val)
          _ -> nil
        end
      end)
    end
  end

  setup do
    saved_env = %{
      "WALLY_SALUS_ISSUER_URL" => System.get_env("WALLY_SALUS_ISSUER_URL"),
      "WALLY_SALUS_TENANT_SLUG" => System.get_env("WALLY_SALUS_TENANT_SLUG"),
      "WALLY_SALUS_CLIENT_ID" => System.get_env("WALLY_SALUS_CLIENT_ID"),
      "WALLY_SALUS_CLIENT_SECRET" => System.get_env("WALLY_SALUS_CLIENT_SECRET"),
      "WALLY_SALUS_AUDIENCE" => System.get_env("WALLY_SALUS_AUDIENCE"),
      "WALLY_SALUS_REQUIRED" => System.get_env("WALLY_SALUS_REQUIRED"),
      "WALLY_ADMIN_TOKEN" => System.get_env("WALLY_ADMIN_TOKEN")
    }

    Salus.reset_cache()
    MockSalusPlug.reset_sessions()

    on_exit(fn ->
      Enum.each(saved_env, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      Application.delete_env(:wally_west, :mock_salus_issuer)
      Application.delete_env(:wally_west, :mock_salus_jwks_keys)
      Application.delete_env(:wally_west, :mock_salus_mldsa_active_token)
      Salus.reset_cache()
      MockSalusPlug.reset_sessions()
    end)

    :ok
  end

  test "GET /api/v1/auth/status exposes mode and BFF endpoints without secrets" do
    System.delete_env("WALLY_SALUS_ISSUER_URL")
    System.delete_env("WALLY_SALUS_CLIENT_SECRET")
    System.delete_env("WALLY_ADMIN_TOKEN")

    conn =
      conn(:get, "/api/v1/auth/status")
      |> Router.call(Router.init([]))

    assert conn.status == 200
    body = Jason.decode!(conn.resp_body)
    assert body["auth_mode"] == "local_network"
    assert body["salus_configured"] == false
    assert body["salus_base_url"] == nil
    assert body["salus_tenant_slug"] == "default"
    assert body["admin_token_configured"] == false
    assert body["token_endpoint"] == "/api/v1/auth/token"
    assert body["login_endpoint"] == "/api/v1/auth/login"
    assert body["logout_endpoint"] == "/api/v1/auth/logout"
    assert body["session_endpoint"] == "/api/v1/auth/session"
    assert body["connectivity_endpoint"] == "/api/v1/auth/connectivity"
    assert "Ed25519+ML-DSA-65" in body["pqc_suites_supported"]
    refute Map.has_key?(body, "client_secret")
    refute Map.has_key?(body, "salus_client_secret")
  end

  test "token endpoints fail-closed when Salus is unconfigured or cross-site" do
    System.delete_env("WALLY_SALUS_ISSUER_URL")

    c_cross =
      conn(:post, "/api/v1/auth/token", Jason.encode!(%{}))
      |> put_req_header("content-type", "application/json")
      |> put_req_header("sec-fetch-site", "cross-site")
      |> Router.call(Router.init([]))

    assert c_cross.status == 403
    assert Jason.decode!(c_cross.resp_body)["error"] == "FORBIDDEN_CROSS_SITE"

    c_unconf =
      conn(
        :post,
        "/api/v1/auth/token",
        Jason.encode!(%{"client_id" => "a", "client_secret" => "b"})
      )
      |> put_req_header("content-type", "application/json")
      |> Router.call(Router.init([]))

    assert c_unconf.status == 503
    assert Jason.decode!(c_unconf.resp_body)["error"] == "SALUS_NOT_CONFIGURED"

    c_missing_tok =
      conn(:post, "/api/v1/auth/token/introspect", Jason.encode!(%{}))
      |> put_req_header("content-type", "application/json")
      |> Router.call(Router.init([]))

    assert c_missing_tok.status == 400
    assert Jason.decode!(c_missing_tok.resp_body)["error"] == "TOKEN_REQUIRED"
  end

  test "full token API, EdDSA local JWKS verification, hybrid PQC introspection, and fail-closed mode" do
    {pub, priv} = :crypto.generate_key(:eddsa, :ed25519)
    Application.put_env(:wally_west, :mock_salus_ed25519_pub, pub)

    {:ok, server} =
      Bandit.start_link(plug: MockSalusPlug, ip: {127, 0, 0, 1}, port: 0, scheme: :http)

    on_exit(fn -> Process.exit(server, :normal) end)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    issuer = "http://127.0.0.1:#{port}/t/default"
    Application.put_env(:wally_west, :mock_salus_issuer, issuer)

    System.put_env("WALLY_SALUS_ISSUER_URL", issuer)
    System.put_env("WALLY_SALUS_CLIENT_ID", "siam_wally")
    System.put_env("WALLY_SALUS_CLIENT_SECRET", "secret_ok")
    System.put_env("WALLY_SALUS_AUDIENCE", "wally-west-api")
    System.put_env("WALLY_SALUS_REQUIRED", "true")
    System.delete_env("WALLY_ADMIN_TOKEN")

    # 1. Fail-closed: protected route rejects missing token when WALLY_SALUS_REQUIRED=true
    c_no_auth =
      conn(:get, "/api/v1/pipelines")
      |> Router.call(Router.init([]))

    assert c_no_auth.status == 401

    # 2. Mint 4-part hybrid PQC token via Wally West Token API
    c_mint =
      conn(
        :post,
        "/api/v1/auth/token",
        Jason.encode!(%{
          "grant_type" => "client_credentials",
          "client_id" => "siam_wally",
          "client_secret" => "secret_ok",
          "scope" => "wally:api wally:pipelines:read"
        })
      )
      |> put_req_header("content-type", "application/json")
      |> Router.call(Router.init([]))

    assert c_mint.status == 200
    assert get_resp_header(c_mint, "cache-control") == ["no-store"]
    minted = Jason.decode!(c_mint.resp_body)
    assert minted["access_token"] == "hdr.pay.ed25519sig.mldsa65sig"
    assert minted["token_format"] == "hybrid_pqc_mldsa65"

    # 3. Protected route accepts valid 4-part hybrid PQC token via Salus introspection
    c_ok_hybrid =
      conn(:get, "/api/v1/pipelines")
      |> put_req_header("authorization", "Bearer " <> minted["access_token"])
      |> Router.call(Router.init([]))

    assert c_ok_hybrid.status == 200

    # 4. Protected route rejects invalid 4-part token
    c_bad_hybrid =
      conn(:get, "/api/v1/pipelines")
      |> put_req_header("authorization", "Bearer hdr.pay.ed25519sig.tampered")
      |> Router.call(Router.init([]))

    assert c_bad_hybrid.status == 401

    # 5. RFC 8693 token exchange via Wally West Token API
    c_exch =
      conn(
        :post,
        "/api/v1/auth/token",
        Jason.encode!(%{
          "grant_type" => "urn:ietf:params:oauth:grant-type:token-exchange",
          "client_id" => "siam_wally",
          "client_secret" => "secret_ok",
          "subject_token" => minted["access_token"],
          "scope" => "wally:api"
        })
      )
      |> put_req_header("content-type", "application/json")
      |> Router.call(Router.init([]))

    assert c_exch.status == 200
    assert Jason.decode!(c_exch.resp_body)["token_format"] == "hybrid_pqc_mldsa65"

    # 6. Introspect & Revoke require admin auth (401 when anonymous under WALLY_SALUS_REQUIRED=true)
    assert conn(
             :post,
             "/api/v1/auth/token/introspect",
             Jason.encode!(%{"token" => minted["access_token"]})
           )
           |> put_req_header("content-type", "application/json")
           |> Router.call(Router.init([]))
           |> Map.fetch!(:status) == 401

    assert conn(
             :post,
             "/api/v1/auth/token/revoke",
             Jason.encode!(%{"token" => minted["access_token"]})
           )
           |> put_req_header("content-type", "application/json")
           |> Router.call(Router.init([]))
           |> Map.fetch!(:status) == 401

    # Sandbox allowlists host variables and strips WALLY_SALUS_* secrets from child step environments
    assert WallyWest.Sandbox.child_env([
             {"WALLY_SALUS_CLIENT_SECRET", "secret_ok"},
             {"WALLY_SALUS_CLIENT_ID", "siam_wally"},
             {"SAFE_STEP_VAR", "ok"},
             {"PATH", "/usr/bin"}
           ]) == [{"PATH", "/usr/bin"}]

    c_intro =
      conn(
        :post,
        "/api/v1/auth/token/introspect",
        Jason.encode!(%{"token" => minted["access_token"]})
      )
      |> put_req_header("content-type", "application/json")
      |> put_req_header("authorization", "Bearer " <> minted["access_token"])
      |> Router.call(Router.init([]))

    assert c_intro.status == 200
    assert Jason.decode!(c_intro.resp_body)["active"] == true

    # 7. Revoke endpoint (authenticated)
    c_rev =
      conn(
        :post,
        "/api/v1/auth/token/revoke",
        Jason.encode!(%{"token" => minted["access_token"]})
      )
      |> put_req_header("content-type", "application/json")
      |> put_req_header("authorization", "Bearer " <> minted["access_token"])
      |> Router.call(Router.init([]))

    assert c_rev.status == 200
    assert Jason.decode!(c_rev.resp_body)["revoked"] == true

    # 8. Local 3-part EdDSA JWT verification via JWKS cache
    now = System.system_time(:second)

    valid_jwt =
      sign_eddsa_jwt(priv, %{"iss" => issuer, "aud" => "wally-west-api", "exp" => now + 120})

    expired_jwt =
      sign_eddsa_jwt(priv, %{"iss" => issuer, "aud" => "wally-west-api", "exp" => now - 10})

    wrong_aud_jwt =
      sign_eddsa_jwt(priv, %{"iss" => issuer, "aud" => "other-api", "exp" => now + 120})

    # v0.8.0 hotfix RBAC: JWT valido porem sem roles/scope e fail-closed (403, nao 401).
    assert conn(:get, "/api/v1/pipelines")
           |> put_req_header("authorization", "Bearer " <> valid_jwt)
           |> Router.call(Router.init([]))
           |> Map.fetch!(:status) == 403

    assert conn(:get, "/api/v1/pipelines")
           |> put_req_header("authorization", "Bearer " <> expired_jwt)
           |> Router.call(Router.init([]))
           |> Map.fetch!(:status) == 401

    assert conn(:get, "/api/v1/pipelines")
           |> put_req_header("authorization", "Bearer " <> wrong_aud_jwt)
           |> Router.call(Router.init([]))
           |> Map.fetch!(:status) == 401
  end

  test "GET /api/v1/auth/session returns 200 (never 401) when unauthenticated with WALLY_SALUS_REQUIRED or WALLY_ADMIN_TOKEN" do
    System.delete_env("WALLY_SALUS_ISSUER_URL")
    System.put_env("WALLY_ADMIN_TOKEN", "local-admin-secret-123")

    c_admin_req =
      conn(:get, "/api/v1/auth/session")
      |> Router.call(Router.init([]))

    assert c_admin_req.status == 200
    assert get_resp_header(c_admin_req, "cache-control") == ["no-store"]
    b_admin = Jason.decode!(c_admin_req.resp_body)
    assert b_admin["authenticated"] == false
    assert b_admin["auth_required"] == true
    assert b_admin["auth_method"] == nil
    assert b_admin["principal"] == nil
    assert b_admin["admin_token_configured"] == true

    # Com Bearer WALLY_ADMIN_TOKEN válido, /api/v1/auth/session identifica admin_token
    c_admin_ok =
      conn(:get, "/api/v1/auth/session")
      |> put_req_header("authorization", "Bearer local-admin-secret-123")
      |> Router.call(Router.init([]))

    assert c_admin_ok.status == 200
    b_admin_ok = Jason.decode!(c_admin_ok.resp_body)
    assert b_admin_ok["authenticated"] == true
    assert b_admin_ok["auth_required"] == true
    assert b_admin_ok["auth_method"] == "admin_token"
    assert b_admin_ok["principal"]["email"] == "admin@wally.local"

    # Com WALLY_SALUS_REQUIRED=true e sem WALLY_ADMIN_TOKEN
    System.delete_env("WALLY_ADMIN_TOKEN")
    System.put_env("WALLY_SALUS_ISSUER_URL", "http://127.0.0.1:8460/t/default")
    System.put_env("WALLY_SALUS_REQUIRED", "true")

    c_salus_req =
      conn(:get, "/api/v1/auth/session")
      |> Router.call(Router.init([]))

    assert c_salus_req.status == 200
    b_salus = Jason.decode!(c_salus_req.resp_body)
    assert b_salus["authenticated"] == false
    assert b_salus["auth_required"] == true
    assert b_salus["salus_base_url"] == "http://127.0.0.1:8460"
    assert b_salus["salus_tenant_slug"] == "default"
  end

  test "BFF Phantom Cookie flow: login issues wally_salus_sid (HTTP LAN vs HTTPS), authorizes pipelines & default S2S token, and logout revokes" do
    {pub, _priv} = :crypto.generate_key(:eddsa, :ed25519)
    Application.put_env(:wally_west, :mock_salus_ed25519_pub, pub)

    {:ok, server} =
      Bandit.start_link(plug: MockSalusPlug, ip: {127, 0, 0, 1}, port: 0, scheme: :http)

    on_exit(fn -> Process.exit(server, :normal) end)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    issuer = "http://127.0.0.1:#{port}/t/default"
    Application.put_env(:wally_west, :mock_salus_issuer, issuer)

    # Reproduz ambiente de produção com WALLY_SALUS_REQUIRED=true + WALLY_ADMIN_TOKEN configurado
    System.put_env("WALLY_SALUS_ISSUER_URL", issuer)
    System.put_env("WALLY_SALUS_CLIENT_ID", "siam_wally")
    System.put_env("WALLY_SALUS_CLIENT_SECRET", "secret_ok")
    System.put_env("WALLY_SALUS_AUDIENCE", "wally-west-api")
    System.put_env("WALLY_SALUS_REQUIRED", "true")
    System.put_env("WALLY_ADMIN_TOKEN", "prod-admin-token-999")

    # 1. Validações de erro no login (CSRF, credenciais vazias, senha incorreta, conta bloqueada, rate limit, bot defense)
    assert conn(:post, "/api/v1/auth/login", Jason.encode!(%{"email" => "a", "password" => "b"}))
           |> put_req_header("content-type", "application/json")
           |> put_req_header("sec-fetch-site", "cross-site")
           |> Router.call(Router.init([]))
           |> Map.fetch!(:status) == 403

    c_empty =
      conn(:post, "/api/v1/auth/login", Jason.encode!(%{"email" => " ", "password" => ""}))
      |> put_req_header("content-type", "application/json")
      |> Router.call(Router.init([]))

    assert c_empty.status == 400
    assert Jason.decode!(c_empty.resp_body)["error"] == "CREDENTIALS_REQUIRED"

    c_wrong =
      conn(
        :post,
        "/api/v1/auth/login",
        Jason.encode!(%{"email" => "admin@example.internal", "password" => "errada"})
      )
      |> put_req_header("content-type", "application/json")
      |> Router.call(Router.init([]))

    assert c_wrong.status == 401
    assert Jason.decode!(c_wrong.resp_body)["error"] == "INVALID_CREDENTIALS"

    c_locked =
      conn(
        :post,
        "/api/v1/auth/login",
        Jason.encode!(%{"email" => "locked@example.internal", "password" => "x"})
      )
      |> put_req_header("content-type", "application/json")
      |> Router.call(Router.init([]))

    assert c_locked.status == 423
    assert Jason.decode!(c_locked.resp_body)["error"] == "ACCOUNT_LOCKED"

    c_rl =
      conn(
        :post,
        "/api/v1/auth/login",
        Jason.encode!(%{"email" => "ratelimit@example.internal", "password" => "x"})
      )
      |> put_req_header("content-type", "application/json")
      |> Router.call(Router.init([]))

    assert c_rl.status == 429
    assert Jason.decode!(c_rl.resp_body)["error"] == "RATE_LIMITED"

    c_bot_hard =
      conn(
        :post,
        "/api/v1/auth/login",
        Jason.encode!(%{"email" => "bothard@example.internal", "password" => "SalusPqc!2026"})
      )
      |> put_req_header("content-type", "application/json")
      |> Router.call(Router.init([]))

    assert c_bot_hard.status == 403
    assert Jason.decode!(c_bot_hard.resp_body)["error"] == "BOT_ATTESTATION_REQUIRED"

    # Ciclo automático Tier 0 BotDefense (403 -> /challenge -> /verify -> retry 200)
    c_bot_tier0 =
      conn(
        :post,
        "/api/v1/auth/login",
        Jason.encode!(%{"email" => "botgate@example.internal", "password" => "SalusPqc!2026"})
      )
      |> put_req_header("content-type", "application/json")
      |> Router.call(Router.init([]))

    assert c_bot_tier0.status == 200

    # 2. Login sobre HTTP LAN: emite cookie wally_salus_sid SEM "; Secure"
    c_login =
      conn(
        :post,
        "/api/v1/auth/login",
        Jason.encode!(%{
          "email" => "admin@example.internal",
          "password" => "SalusPqc!2026",
          "totp_code" => "123456"
        })
      )
      |> put_req_header("content-type", "application/json")
      |> Router.call(Router.init([]))

    assert c_login.status == 200
    assert get_resp_header(c_login, "cache-control") == ["no-store"]
    [set_cookie] = get_resp_header(c_login, "set-cookie")
    assert set_cookie =~ "wally_salus_sid=phantom_"
    assert set_cookie =~ "Path=/; HttpOnly; SameSite=Strict; Max-Age=28800"
    refute set_cookie =~ "Secure"

    login_body = Jason.decode!(c_login.resp_body)
    assert login_body["authenticated"] == true
    assert login_body["auth_method"] == "salus_session"
    assert login_body["principal"]["email"] == "admin@example.internal"
    assert login_body["principal"]["amr"] == ["pwd", "otp"]

    [cookie_pair | _] = String.split(set_cookie, ";")
    ["wally_salus_sid", raw_sid] = String.split(cookie_pair, "=", parts: 2)

    # Em proxy HTTPS (x-forwarded-proto: https), adiciona "; Secure"
    c_https_login =
      conn(
        :post,
        "/api/v1/auth/login",
        Jason.encode!(%{"email" => "admin@example.internal", "password" => "SalusPqc!2026"})
      )
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-forwarded-proto", "https")
      |> Router.call(Router.init([]))

    assert c_https_login.status == 200
    [https_cookie] = get_resp_header(c_https_login, "set-cookie")
    assert https_cookie =~ "; Secure"

    # 3. Sessão autenticada via cookie wally_salus_sid
    c_sess =
      conn(:get, "/api/v1/auth/session")
      |> put_req_header("cookie", "wally_salus_sid=" <> raw_sid)
      |> Router.call(Router.init([]))

    assert c_sess.status == 200
    sess_body = Jason.decode!(c_sess.resp_body)
    assert sess_body["authenticated"] == true
    assert sess_body["auth_required"] == true
    assert sess_body["auth_method"] == "salus_session"
    assert sess_body["principal"]["email"] == "admin@example.internal"

    # 4. Autoriza GET /api/v1/pipelines via cookie wally_salus_sid (hit ETS + miss ETS com fallback /authn/me)
    c_pipe_hit =
      conn(:get, "/api/v1/pipelines")
      |> put_req_header("cookie", "wally_salus_sid=" <> raw_sid)
      |> Router.call(Router.init([]))

    assert c_pipe_hit.status == 200

    Salus.reset_cache()

    c_pipe_miss =
      conn(:get, "/api/v1/pipelines")
      |> put_req_header("cookie", "wally_salus_sid=" <> raw_sid)
      |> Router.call(Router.init([]))

    assert c_pipe_miss.status == 200

    # 5. Admin autenticado via cookie wally_salus_sid emite token S2S default sem expor client_secret ao browser
    c_s2s =
      conn(:post, "/api/v1/auth/token", Jason.encode!(%{"scope" => "wally:api"}))
      |> put_req_header("content-type", "application/json")
      |> put_req_header("cookie", "wally_salus_sid=" <> raw_sid)
      |> Router.call(Router.init([]))

    assert c_s2s.status == 200
    assert Jason.decode!(c_s2s.resp_body)["access_token"] == "hdr.pay.ed25519sig.mldsa65sig"

    # 6. Logout revoga sessão no ETS e no Salus e limpa cookie -> GET /api/v1/pipelines volta a 401
    c_logout =
      conn(:post, "/api/v1/auth/logout", Jason.encode!(%{}))
      |> put_req_header("content-type", "application/json")
      |> put_req_header("cookie", "wally_salus_sid=" <> raw_sid)
      |> Router.call(Router.init([]))

    assert c_logout.status == 200
    assert Jason.decode!(c_logout.resp_body) == %{"logged_out" => true}
    [clear_cookie] = get_resp_header(c_logout, "set-cookie")
    assert clear_cookie == "wally_salus_sid=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0"

    c_after_logout =
      conn(:get, "/api/v1/pipelines")
      |> put_req_header("cookie", "wally_salus_sid=" <> raw_sid)
      |> Router.call(Router.init([]))

    assert c_after_logout.status == 401
  end

  test "GET /api/v1/auth/connectivity returns unconfigured when off and healthy with 6 probes without leaking secrets" do
    System.delete_env("WALLY_SALUS_ISSUER_URL")

    c_unconf =
      conn(:get, "/api/v1/auth/connectivity")
      |> Router.call(Router.init([]))

    assert c_unconf.status == 200
    b_unconf = Jason.decode!(c_unconf.resp_body)
    assert b_unconf["overall_status"] == "unconfigured"
    assert b_unconf["salus_configured"] == false
    assert b_unconf["probes"] == []

    {pub, _priv} = :crypto.generate_key(:eddsa, :ed25519)
    Application.put_env(:wally_west, :mock_salus_ed25519_pub, pub)

    {:ok, server} =
      Bandit.start_link(plug: MockSalusPlug, ip: {127, 0, 0, 1}, port: 0, scheme: :http)

    on_exit(fn -> Process.exit(server, :normal) end)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    issuer = "http://127.0.0.1:#{port}/t/default"
    Application.put_env(:wally_west, :mock_salus_issuer, issuer)

    System.put_env("WALLY_SALUS_ISSUER_URL", issuer)
    System.put_env("WALLY_SALUS_CLIENT_ID", "siam_wally")
    System.put_env("WALLY_SALUS_CLIENT_SECRET", "secret_ok")
    System.put_env("WALLY_SALUS_AUDIENCE", "wally-west-api")

    c_ok =
      conn(:get, "/api/v1/auth/connectivity")
      |> Router.call(Router.init([]))

    assert c_ok.status == 200
    assert get_resp_header(c_ok, "cache-control") == ["no-store"]

    # Garantia estrita de zero vazamento de client_secret ou access_token no payload bruto
    refute c_ok.resp_body =~ "secret_ok"
    refute c_ok.resp_body =~ "introspect.service.token"
    refute c_ok.resp_body =~ "hdr.pay.ed25519sig.mldsa65sig"

    body = Jason.decode!(c_ok.resp_body)
    assert body["overall_status"] == "healthy"
    assert body["salus_configured"] == true
    assert body["salus_base_url"] == "http://127.0.0.1:#{port}"
    assert body["salus_issuer"] == issuer
    assert body["salus_tenant_slug"] == "default"
    assert body["s2s_client_id"] == "siam_wally"
    assert body["s2s_client_configured"] == true
    assert is_integer(body["total_latency_ms"]) and body["total_latency_ms"] >= 0

    probes = body["probes"]
    assert length(probes) == 6

    assert Enum.map(probes, & &1["key"]) == [
             "liveness",
             "readiness",
             "oidc_discovery",
             "jwks_eddsa",
             "jwks_pqc",
             "s2s_handshake"
           ]

    assert Enum.all?(probes, fn p ->
             p["ok"] == true and p["http_status"] == 200 and is_integer(p["latency_ms"]) and
               is_binary(p["detail"]) and p["detail"] != ""
           end)
  end

  test "AppSec regressions: cross-service audience isolation, Same-Site/Origin CSRF, default S2S isolation, connectivity cache & HSTS" do
    {pub, priv} = :crypto.generate_key(:eddsa, :ed25519)
    Application.put_env(:wally_west, :mock_salus_ed25519_pub, pub)

    {:ok, server} =
      Bandit.start_link(plug: MockSalusPlug, ip: {127, 0, 0, 1}, port: 0, scheme: :http)

    on_exit(fn -> Process.exit(server, :normal) end)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    issuer = "http://127.0.0.1:#{port}/t/default"
    Application.put_env(:wally_west, :mock_salus_issuer, issuer)

    System.put_env("WALLY_SALUS_ISSUER_URL", issuer)
    System.put_env("WALLY_SALUS_CLIENT_ID", "siam_wally")
    System.put_env("WALLY_SALUS_CLIENT_SECRET", "secret_ok")
    System.put_env("WALLY_SALUS_AUDIENCE", "wally-west-api")
    System.put_env("WALLY_SALUS_REQUIRED", "true")
    System.delete_env("WALLY_ADMIN_TOKEN")

    # 1. Cross-service audience confusion: 4-part hybrid active token for other-api -> 401
    assert conn(:get, "/api/v1/pipelines")
           |> put_req_header("authorization", "Bearer hdr.pay.otheraud.mldsa65sig")
           |> Router.call(Router.init([]))
           |> Map.fetch!(:status) == 401

    # 3-part EdDSA JWT without aud, without iss, with control_plane aud ("sovereign-iam-api"), or future nbf -> 401
    now = System.system_time(:second)
    no_aud_jwt = sign_eddsa_jwt(priv, %{"iss" => issuer, "exp" => now + 120})
    no_iss_jwt = sign_eddsa_jwt(priv, %{"aud" => "wally-west-api", "exp" => now + 120})

    cp_aud_jwt =
      sign_eddsa_jwt(priv, %{"iss" => issuer, "aud" => "sovereign-iam-api", "exp" => now + 120})

    future_nbf_jwt =
      sign_eddsa_jwt(priv, %{
        "iss" => issuer,
        "aud" => "wally-west-api",
        "exp" => now + 120,
        "nbf" => now + 60
      })

    for bad_jwt <- [no_aud_jwt, no_iss_jwt, cp_aud_jwt, future_nbf_jwt] do
      assert conn(:get, "/api/v1/pipelines")
             |> put_req_header("authorization", "Bearer " <> bad_jwt)
             |> Router.call(Router.init([]))
             |> Map.fetch!(:status) == 401
    end

    # 2. Anti-CSRF: sec-fetch-site: same-site & Origin != Host on POST /api/v1/auth/logout -> 403
    c_samesite =
      conn(:post, "/api/v1/auth/logout", Jason.encode!(%{}))
      |> put_req_header("content-type", "application/json")
      |> put_req_header("sec-fetch-site", "same-site")
      |> Router.call(Router.init([]))

    assert c_samesite.status == 403
    assert Jason.decode!(c_samesite.resp_body)["error"] == "FORBIDDEN_CROSS_SITE"

    %Plug.Conn{} = base_logout_conn = conn(:post, "/api/v1/auth/logout", Jason.encode!(%{}))

    c_bad_origin =
      %Plug.Conn{base_logout_conn | host: "wally.local"}
      |> put_req_header("content-type", "application/json")
      |> put_req_header("origin", "http://evil.local")
      |> Router.call(Router.init([]))

    assert c_bad_origin.status == 403
    assert Jason.decode!(c_bad_origin.resp_body)["error"] == "FORBIDDEN_CROSS_SITE"

    %Plug.Conn{} =
      base_raw_hdr_conn =
      conn(:post, "/api/v1/auth/logout", Jason.encode!(%{}))
      |> put_req_header("content-type", "application/json")
      |> put_req_header("origin", "http://evil.local")

    c_bad_raw_host_hdr =
      %Plug.Conn{
        base_raw_hdr_conn
        | req_headers: [{"host", "wally.local"} | base_raw_hdr_conn.req_headers]
      }
      |> Router.call(Router.init([]))

    assert c_bad_raw_host_hdr.status == 403
    assert Jason.decode!(c_bad_raw_host_hdr.resp_body)["error"] == "FORBIDDEN_CROSS_SITE"

    %Plug.Conn{} = base_null_conn = conn(:post, "/api/v1/auth/logout", Jason.encode!(%{}))

    c_null_origin =
      %Plug.Conn{base_null_conn | host: "wally.local"}
      |> put_req_header("content-type", "application/json")
      |> put_req_header("origin", "null")
      |> Router.call(Router.init([]))

    assert c_null_origin.status == 403

    %Plug.Conn{} = base_good_conn = conn(:post, "/api/v1/auth/logout", Jason.encode!(%{}))

    c_good_origin =
      %Plug.Conn{
        base_good_conn
        | host: "wally.local",
          port: 8390
      }
      |> put_req_header("content-type", "application/json")
      |> put_req_header("sec-fetch-site", "same-origin")
      |> put_req_header("origin", "http://wally.local:8390")
      |> Router.call(Router.init([]))

    assert c_good_origin.status == 200

    # 3. Strict isolation of use_default_s2s? on POST /api/v1/auth/token
    # 3a. Anonymous local_network caller (even when WALLY_SALUS_REQUIRED=false and no WALLY_ADMIN_TOKEN) cannot mint default S2S tokens
    System.put_env("WALLY_SALUS_REQUIRED", "false")
    System.delete_env("WALLY_ADMIN_TOKEN")

    c_anon_s2s =
      conn(:post, "/api/v1/auth/token", Jason.encode!(%{"scope" => "wally:api"}))
      |> put_req_header("content-type", "application/json")
      |> Router.call(Router.init([]))

    assert c_anon_s2s.status == 401
    assert Jason.decode!(c_anon_s2s.resp_body)["error"] == "CLIENT_CREDENTIALS_REQUIRED"

    # 3b. Authenticated admin cannot request audience != "wally-west-api" nor mix partial client_id with default S2S secret
    System.put_env("WALLY_ADMIN_TOKEN", "strict-admin-tok")

    c_partial_creds =
      conn(:post, "/api/v1/auth/token", Jason.encode!(%{"client_id" => "other_client"}))
      |> put_req_header("content-type", "application/json")
      |> put_req_header("authorization", "Bearer strict-admin-tok")
      |> Router.call(Router.init([]))

    assert c_partial_creds.status == 401
    assert Jason.decode!(c_partial_creds.resp_body)["error"] == "CLIENT_CREDENTIALS_REQUIRED"

    c_bad_aud =
      conn(
        :post,
        "/api/v1/auth/token",
        Jason.encode!(%{"scope" => "iam:authz:check", "audience" => "sovereign-iam-api"})
      )
      |> put_req_header("content-type", "application/json")
      |> put_req_header("authorization", "Bearer strict-admin-tok")
      |> Router.call(Router.init([]))

    assert c_bad_aud.status == 403
    assert Jason.decode!(c_bad_aud.resp_body)["error"] == "FORBIDDEN_AUDIENCE"

    c_ok_s2s =
      conn(:post, "/api/v1/auth/token", Jason.encode!(%{"scope" => "wally:api"}))
      |> put_req_header("content-type", "application/json")
      |> put_req_header("authorization", "Bearer strict-admin-tok")
      |> Router.call(Router.init([]))

    assert c_ok_s2s.status == 200
    assert Jason.decode!(c_ok_s2s.resp_body)["audience"] == "wally-west-api"

    # 4. Short 3s ETS cache on check_connectivity/1 & conditional HSTS header on HTTPS
    Salus.reset_cache()
    rep1 = Salus.check_connectivity()
    Process.sleep(5)
    rep2 = Salus.check_connectivity()
    assert rep1["checked_at"] == rep2["checked_at"]

    Process.sleep(5)
    rep_forced = Salus.check_connectivity(force?: true)
    assert rep_forced["overall_status"] == "healthy"
    assert rep_forced["checked_at"] != rep1["checked_at"]

    c_http_hdr = conn(:get, "/health") |> Router.call(Router.init([]))
    assert get_resp_header(c_http_hdr, "strict-transport-security") == []

    c_https_hdr =
      conn(:get, "/health")
      |> put_req_header("x-forwarded-proto", "https")
      |> Router.call(Router.init([]))

    assert get_resp_header(c_https_hdr, "strict-transport-security") == [
             "max-age=31536000; includeSubDomains"
           ]
  end

  test "Dynamic TOTP MFA login signals, BFF Users & Permissions CRUD, UUID SSRF guard, and RBAC enforcement" do
    {pub, priv} = :crypto.generate_key(:eddsa, :ed25519)
    Application.put_env(:wally_west, :mock_salus_ed25519_pub, pub)

    {:ok, server} =
      Bandit.start_link(plug: MockSalusPlug, ip: {127, 0, 0, 1}, port: 0, scheme: :http)

    on_exit(fn -> Process.exit(server, :normal) end)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    issuer = "http://127.0.0.1:#{port}/t/default"
    Application.put_env(:wally_west, :mock_salus_issuer, issuer)

    System.put_env("WALLY_SALUS_ISSUER_URL", issuer)
    System.put_env("WALLY_SALUS_CLIENT_ID", "siam_wally")
    System.put_env("WALLY_SALUS_CLIENT_SECRET", "secret_ok")
    System.put_env("WALLY_SALUS_AUDIENCE", "wally-west-api")
    System.put_env("WALLY_SALUS_REQUIRED", "true")
    System.put_env("WALLY_ADMIN_TOKEN", "prod-admin-token-999")

    # 1. Dynamic TOTP MFA flow: missing TOTP -> 401 MFA_TOTP_REQUIRED + mfa_required: true; wrong TOTP -> 401 INVALID_TOTP_CODE; right TOTP -> 200
    c_mfa_req =
      conn(
        :post,
        "/api/v1/auth/login",
        Jason.encode!(%{"email" => "totp@example.internal", "password" => "SalusPqc!2026"})
      )
      |> put_req_header("content-type", "application/json")
      |> Router.call(Router.init([]))

    assert c_mfa_req.status == 401
    mfa_req_body = Jason.decode!(c_mfa_req.resp_body)
    assert mfa_req_body["error"] == "MFA_TOTP_REQUIRED"
    assert mfa_req_body["mfa_required"] == true

    c_mfa_bad =
      conn(
        :post,
        "/api/v1/auth/login",
        Jason.encode!(%{
          "email" => "totp@example.internal",
          "password" => "SalusPqc!2026",
          "totp_code" => "000000"
        })
      )
      |> put_req_header("content-type", "application/json")
      |> Router.call(Router.init([]))

    assert c_mfa_bad.status == 401
    assert Jason.decode!(c_mfa_bad.resp_body)["error"] == "INVALID_TOTP_CODE"

    c_mfa_ok =
      conn(
        :post,
        "/api/v1/auth/login",
        Jason.encode!(%{
          "email" => "totp@example.internal",
          "password" => "SalusPqc!2026",
          "totp_code" => "654321"
        })
      )
      |> put_req_header("content-type", "application/json")
      |> Router.call(Router.init([]))

    assert c_mfa_ok.status == 200
    mfa_ok_body = Jason.decode!(c_mfa_ok.resp_body)
    assert mfa_ok_body["principal"]["mfa_totp_enabled"] == true
    assert mfa_ok_body["principal"]["direct_roles"] == ["wally:admin"]

    admin_sid = extract_wally_cookie(c_mfa_ok)

    # 2. Cria pipeline real via admin para validar matriz RBAC contra viewer e operator
    c_create_pipe =
      conn(
        :post,
        "/api/v1/pipelines",
        Jason.encode!(%{
          "name" => "rbac-pipeline",
          "steps" => [
            %{"key" => "build", "name" => "Build", "commands" => ["echo ok"], "needs" => []}
          ]
        })
      )
      |> put_req_header("content-type", "application/json")
      |> put_req_header("cookie", "wally_salus_sid=" <> admin_sid)
      |> Router.call(Router.init([]))

    assert c_create_pipe.status == 201
    pipe_id = Jason.decode!(c_create_pipe.resp_body)["id"]

    # 3. Login como viewer ("wally:viewer", "wally:pipelines:read") -> lê pipelines, bloqueado em escrita/vault/users/token
    c_viewer_login =
      conn(
        :post,
        "/api/v1/auth/login",
        Jason.encode!(%{"email" => "viewer@example.internal", "password" => "SalusPqc!2026"})
      )
      |> put_req_header("content-type", "application/json")
      |> Router.call(Router.init([]))

    assert c_viewer_login.status == 200
    viewer_sid = extract_wally_cookie(c_viewer_login)

    assert conn(:get, "/api/v1/pipelines")
           |> put_req_header("cookie", "wally_salus_sid=" <> viewer_sid)
           |> Router.call(Router.init([]))
           |> Map.fetch!(:status) == 200

    for {method, path, payload} <- [
          {:delete, "/api/v1/pipelines/#{pipe_id}", nil},
          {:post, "/api/v1/pipelines/#{pipe_id}/triggers", %{"kind" => "manual"}},
          {:post, "/api/v1/secrets", %{"name" => "SEC_A", "value" => "123"}},
          {:get, "/api/v1/secrets", nil},
          {:get, "/api/v1/auth/users", nil},
          {:post, "/api/v1/auth/users",
           %{"email" => "x@example.internal", "password" => "SalusPqc!2026"}},
          {:post, "/api/v1/auth/token", %{"scope" => "wally:api"}}
        ] do
      req =
        if payload do
          conn(method, path, Jason.encode!(payload))
          |> put_req_header("content-type", "application/json")
        else
          conn(method, path)
        end

      resp =
        req
        |> put_req_header("cookie", "wally_salus_sid=" <> viewer_sid)
        |> Router.call(Router.init([]))

      assert resp.status == 403,
             "Esperado 403 para viewer em #{method} #{path}, obteve #{resp.status}"

      assert Jason.decode!(resp.resp_body)["error"] == "FORBIDDEN"
    end

    # 4. Login como operator ("wally:operator", "wally:runs:trigger") -> dispara trigger, mas bloqueado em delete pipeline/secrets/users
    c_op_login =
      conn(
        :post,
        "/api/v1/auth/login",
        Jason.encode!(%{"email" => "operator@example.internal", "password" => "SalusPqc!2026"})
      )
      |> put_req_header("content-type", "application/json")
      |> Router.call(Router.init([]))

    assert c_op_login.status == 200
    op_sid = extract_wally_cookie(c_op_login)

    assert conn(
             :post,
             "/api/v1/pipelines/#{pipe_id}/triggers",
             Jason.encode!(%{"kind" => "manual"})
           )
           |> put_req_header("content-type", "application/json")
           |> put_req_header("cookie", "wally_salus_sid=" <> op_sid)
           |> Router.call(Router.init([]))
           |> Map.fetch!(:status) == 201

    assert conn(:delete, "/api/v1/pipelines/#{pipe_id}")
           |> put_req_header("cookie", "wally_salus_sid=" <> op_sid)
           |> Router.call(Router.init([]))
           |> Map.fetch!(:status) == 403

    assert conn(:post, "/api/v1/auth/users", Jason.encode!(%{}))
           |> put_req_header("content-type", "application/json")
           |> put_req_header("cookie", "wally_salus_sid=" <> op_sid)
           |> Router.call(Router.init([]))
           |> Map.fetch!(:status) == 403

    # 5. Proxy BFF CRUD /api/v1/auth/users* (via cookie admin E via Bearer WALLY_ADMIN_TOKEN S2S)
    c_list_users =
      conn(:get, "/api/v1/auth/users")
      |> put_req_header("cookie", "wally_salus_sid=" <> admin_sid)
      |> Router.call(Router.init([]))

    assert c_list_users.status == 200
    assert Jason.decode!(c_list_users.resp_body)["total"] == 4

    c_list_via_admin_tok =
      conn(:get, "/api/v1/auth/users")
      |> put_req_header("authorization", "Bearer prod-admin-token-999")
      |> Router.call(Router.init([]))

    assert c_list_via_admin_tok.status == 200
    assert Jason.decode!(c_list_via_admin_tok.resp_body)["total"] == 4

    # 409 Conflict e 422 Unprocessable com message preservada
    c_dup =
      conn(
        :post,
        "/api/v1/auth/users",
        Jason.encode!(%{"email" => "viewer@example.internal", "password" => "SalusPqc!2026"})
      )
      |> put_req_header("content-type", "application/json")
      |> put_req_header("cookie", "wally_salus_sid=" <> admin_sid)
      |> Router.call(Router.init([]))

    assert c_dup.status == 409
    assert Jason.decode!(c_dup.resp_body)["error"] == "CONFLICT"

    c_weak_pw =
      conn(
        :post,
        "/api/v1/auth/users",
        Jason.encode!(%{"email" => "novo@example.internal", "password" => "curta"})
      )
      |> put_req_header("content-type", "application/json")
      |> put_req_header("cookie", "wally_salus_sid=" <> admin_sid)
      |> Router.call(Router.init([]))

    assert c_weak_pw.status == 422
    assert Jason.decode!(c_weak_pw.resp_body)["message"] =~ "12 characters"

    # Cria novo usuário com TOTP e roles
    c_created =
      conn(
        :post,
        "/api/v1/auth/users",
        Jason.encode!(%{
          "email" => "secops@example.internal",
          "display_name" => "SecOps Engineer",
          "password" => "SalusPqc!2026",
          "enable_totp" => true,
          "roles" => ["wally:vault:manage", "wally:pipelines:read"]
        })
      )
      |> put_req_header("content-type", "application/json")
      |> put_req_header("cookie", "wally_salus_sid=" <> admin_sid)
      |> Router.call(Router.init([]))

    assert c_created.status == 201
    created_user = Jason.decode!(c_created.resp_body)
    created_id = created_user["principal_id"]
    assert created_user["totp_provisioning_uri"] =~ "otpauth://totp/"

    # Rejeição estrita de UUID inválido (Path Traversal / SSRF guard)
    for bad_id <- ["not-a-uuid", "../tenants", "0193cf80-0099-7000-8000-00000000009Z"] do
      c_bad_patch =
        conn(:patch, "/api/v1/auth/users/#{URI.encode_www_form(bad_id)}", Jason.encode!(%{}))
        |> put_req_header("content-type", "application/json")
        |> put_req_header("cookie", "wally_salus_sid=" <> admin_sid)
        |> Router.call(Router.init([]))

      assert c_bad_patch.status == 400
      assert Jason.decode!(c_bad_patch.resp_body)["error"] == "INVALID_PRINCIPAL_ID"

      c_bad_del =
        conn(:delete, "/api/v1/auth/users/#{URI.encode_www_form(bad_id)}")
        |> put_req_header("cookie", "wally_salus_sid=" <> admin_sid)
        |> Router.call(Router.init([]))

      assert c_bad_del.status == 400
      assert Jason.decode!(c_bad_del.resp_body)["error"] == "INVALID_PRINCIPAL_ID"
    end

    # PATCH promove viewer para wally:vault:manage e invalida ETS :phantom_session na hora!
    c_promote =
      conn(
        :patch,
        "/api/v1/auth/users/0193cf80-0003-7000-8000-000000000003",
        Jason.encode!(%{"roles" => ["wally:vault:manage", "wally:pipelines:read"]})
      )
      |> put_req_header("content-type", "application/json")
      |> put_req_header("cookie", "wally_salus_sid=" <> admin_sid)
      |> Router.call(Router.init([]))

    assert c_promote.status == 200

    # Sem resetar cache manualmente, viewer_sid já enxerga a nova permissão wally:vault:manage
    assert conn(:get, "/api/v1/secrets")
           |> put_req_header("cookie", "wally_salus_sid=" <> viewer_sid)
           |> Router.call(Router.init([]))
           |> Map.fetch!(:status) == 200

    # DELETE remove o usuário criado e invalida cache ETS
    c_del_user =
      conn(:delete, "/api/v1/auth/users/#{created_id}")
      |> put_req_header("cookie", "wally_salus_sid=" <> admin_sid)
      |> Router.call(Router.init([]))

    assert c_del_user.status == 200
    assert Jason.decode!(c_del_user.resp_body)["deleted"] == true

    # AppSec regression: prevent Confused Deputy S2S escalation on /api/v1/auth/users* and fail-open scopeless Bearer mutations
    now = System.system_time(:second)

    wally_only_jwt =
      sign_eddsa_jwt(priv, %{
        "iss" => issuer,
        "aud" => "wally-west-api",
        "exp" => now + 120,
        "scope" => "wally:admin"
      })

    iam_admin_jwt =
      sign_eddsa_jwt(priv, %{
        "iss" => issuer,
        "aud" => "wally-west-api",
        "exp" => now + 120,
        "scope" => "iam:admin"
      })

    scopeless_jwt =
      sign_eddsa_jwt(priv, %{
        "iss" => issuer,
        "aud" => "wally-west-api",
        "exp" => now + 120
      })

    assert conn(:get, "/api/v1/auth/users")
           |> put_req_header("authorization", "Bearer " <> wally_only_jwt)
           |> Router.call(Router.init([]))
           |> Map.fetch!(:status) == 403

    assert conn(:get, "/api/v1/auth/users")
           |> put_req_header("authorization", "Bearer " <> iam_admin_jwt)
           |> Router.call(Router.init([]))
           |> Map.fetch!(:status) == 200

    # v0.8.0 hotfix RBAC: bearer sem roles/scope nao le mais (fail-closed).
    assert conn(:get, "/api/v1/pipelines")
           |> put_req_header("authorization", "Bearer " <> scopeless_jwt)
           |> Router.call(Router.init([]))
           |> Map.fetch!(:status) == 403

    assert conn(:get, "/api/v1/secrets")
           |> put_req_header("authorization", "Bearer " <> scopeless_jwt)
           |> Router.call(Router.init([]))
           |> Map.fetch!(:status) == 403

    assert conn(:delete, "/api/v1/pipelines/#{pipe_id}")
           |> put_req_header("authorization", "Bearer " <> scopeless_jwt)
           |> Router.call(Router.init([]))
           |> Map.fetch!(:status) == 403

    System.put_env("WALLY_SALUS_REQUIRED", "false")
    System.delete_env("WALLY_ADMIN_TOKEN")

    assert conn(:get, "/api/v1/auth/users")
           |> Router.call(Router.init([]))
           |> Map.fetch!(:status) == 403
  end

  test "RFC 9864: JWT 3-partes com alg Ed25519 é validado localmente em Salus.verify_bearer_token/2" do
    {pub, priv} = :crypto.generate_key(:eddsa, :ed25519)
    Application.put_env(:wally_west, :mock_salus_ed25519_pub, pub)

    server =
      start_supervised!({Bandit, plug: MockSalusPlug, ip: {127, 0, 0, 1}, port: 0, scheme: :http})

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    issuer = "http://127.0.0.1:#{port}/t/default"
    Application.put_env(:wally_west, :mock_salus_issuer, issuer)

    env = %{
      "WALLY_SALUS_ISSUER_URL" => issuer,
      "WALLY_SALUS_AUDIENCE" => "wally-west-api"
    }

    now = System.system_time(:second)

    jwt =
      sign_jwt_with_alg(priv, "Ed25519", "default-sig-01", %{
        "iss" => issuer,
        "aud" => "wally-west-api",
        "sub" => "rfc9864-ed25519-user",
        "exp" => now + 120,
        "scope" => "wally:pipelines:read"
      })

    assert {:ok, claims} = Salus.verify_bearer_token(jwt, env: env)
    assert claims["sub"] == "rfc9864-ed25519-user"
    assert claims["aud"] == "wally-west-api"

    # Assinatura adulterada deve falhar localmente
    [h, p, _s] = String.split(jwt, ".")
    tampered = "#{h}.#{p}.#{Base.url_encode64(:binary.copy(<<0>>, 64), padding: false)}"
    assert {:error, :unauthorized} = Salus.verify_bearer_token(tampered, env: env)
  end

  test "PQC: JWT 3-partes com alg ML-DSA-65 é roteado automaticamente para /oauth2/introspect" do
    {pub, _priv} = :crypto.generate_key(:eddsa, :ed25519)
    Application.put_env(:wally_west, :mock_salus_ed25519_pub, pub)

    server =
      start_supervised!({Bandit, plug: MockSalusPlug, ip: {127, 0, 0, 1}, port: 0, scheme: :http})

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    issuer = "http://127.0.0.1:#{port}/t/default"
    Application.put_env(:wally_west, :mock_salus_issuer, issuer)

    env = %{
      "WALLY_SALUS_ISSUER_URL" => issuer,
      "WALLY_SALUS_CLIENT_ID" => "siam_wally",
      "WALLY_SALUS_CLIENT_SECRET" => "secret_ok",
      "WALLY_SALUS_AUDIENCE" => "wally-west-api"
    }

    now = System.system_time(:second)

    hdr_b64 =
      Base.url_encode64(
        Jason.encode!(%{"alg" => "ML-DSA-65", "typ" => "JWT", "kid" => "pqc-mldsa-01"}),
        padding: false
      )

    pay_b64 =
      Base.url_encode64(
        Jason.encode!(%{
          "iss" => issuer,
          "aud" => "wally-west-api",
          "sub" => "siam_pqc_client",
          "exp" => now + 120
        }),
        padding: false
      )

    sig_b64 = Base.url_encode64("simulated_mldsa65_signature_bytes", padding: false)
    active_mldsa_jwt = "#{hdr_b64}.#{pay_b64}.#{sig_b64}"

    inactive_mldsa_jwt =
      "#{hdr_b64}.#{pay_b64}.#{Base.url_encode64("revoked_sig", padding: false)}"

    Application.put_env(:wally_west, :mock_salus_mldsa_active_token, active_mldsa_jwt)

    assert {:ok, claims} = Salus.verify_bearer_token(active_mldsa_jwt, env: env)
    assert claims["active"] == true
    assert claims["sub"] == "siam_pqc_client"
    assert claims["aud"] == "wally-west-api"
    assert claims["token_format"] == "mldsa65_jwt"

    assert {:error, :unauthorized} = Salus.verify_bearer_token(inactive_mldsa_jwt, env: env)
  end

  test "Rotação de chave JWKS: novo kid ausente no cache ETS aciona 1 refetch imediato sem esperar 300s" do
    {pub1, priv1} = :crypto.generate_key(:eddsa, :ed25519)
    {pub2, priv2} = :crypto.generate_key(:eddsa, :ed25519)

    jwk1 = %{
      "kty" => "OKP",
      "crv" => "Ed25519",
      "alg" => "Ed25519",
      "use" => "sig",
      "kid" => "rot-kid-01",
      "x" => Base.url_encode64(pub1, padding: false)
    }

    jwk2 = %{
      "kty" => "OKP",
      "crv" => "Ed25519",
      "alg" => "Ed25519",
      "use" => "sig",
      "kid" => "rot-kid-02",
      "x" => Base.url_encode64(pub2, padding: false)
    }

    if :ets.whereis(:mock_salus_jwks_hits) != :undefined do
      :ets.delete(:mock_salus_jwks_hits)
    end

    :ets.new(:mock_salus_jwks_hits, [:named_table, :public, :set])
    :ets.insert(:mock_salus_jwks_hits, {:hits, 0})

    on_exit(fn ->
      if :ets.whereis(:mock_salus_jwks_hits) != :undefined do
        :ets.delete(:mock_salus_jwks_hits)
      end
    end)

    Application.put_env(:wally_west, :mock_salus_ed25519_pub, pub1)
    Application.put_env(:wally_west, :mock_salus_jwks_keys, [jwk1])

    server =
      start_supervised!({Bandit, plug: MockSalusPlug, ip: {127, 0, 0, 1}, port: 0, scheme: :http})

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    issuer = "http://127.0.0.1:#{port}/t/default"
    Application.put_env(:wally_west, :mock_salus_issuer, issuer)

    env = %{
      "WALLY_SALUS_ISSUER_URL" => issuer,
      "WALLY_SALUS_AUDIENCE" => "wally-west-api"
    }

    now = System.system_time(:second)

    # 1) Aquece o cache ETS de 300s com rot-kid-01
    jwt1 =
      sign_jwt_with_alg(priv1, "Ed25519", "rot-kid-01", %{
        "iss" => issuer,
        "aud" => "wally-west-api",
        "sub" => "user-key-1",
        "exp" => now + 120
      })

    assert {:ok, %{"sub" => "user-key-1"}} = Salus.verify_bearer_token(jwt1, env: env)
    assert :ets.lookup_element(:mock_salus_jwks_hits, :hits, 2) == 1

    # 2) Rotaciona JWKS no mock para rot-kid-02 SEM limpar cache ETS
    Application.put_env(:wally_west, :mock_salus_jwks_keys, [jwk2])

    jwt2 =
      sign_jwt_with_alg(priv2, "Ed25519", "rot-kid-02", %{
        "iss" => issuer,
        "aud" => "wally-west-api",
        "sub" => "user-key-2",
        "exp" => now + 120
      })

    # Aciona 1 refetch forçado imediato e valida com sucesso!
    assert {:ok, %{"sub" => "user-key-2"}} = Salus.verify_bearer_token(jwt2, env: env)
    assert :ets.lookup_element(:mock_salus_jwks_hits, :hits, 2) == 2

    # 3) Cooldown de 15s impede flood de refetch para kid desconhecido
    jwt_unknown =
      sign_jwt_with_alg(priv2, "Ed25519", "rot-kid-unknown", %{
        "iss" => issuer,
        "aud" => "wally-west-api",
        "sub" => "user-unknown",
        "exp" => now + 120
      })

    assert {:error, :unauthorized} = Salus.verify_bearer_token(jwt_unknown, env: env)
    assert :ets.lookup_element(:mock_salus_jwks_hits, :hits, 2) == 2
  end

  test "HTTPS TLS peer verification & RFC 10073 / ML-DSA-65 requested_token_type support" do
    # 1) Verifica opções TLS (:verify_peer, SNI para DNS, :disable para IP e cacertfile customizado)
    dns_tls = Salus.build_tls_verify_opts("salus.example.internal", %{})
    assert Keyword.get(dns_tls, :verify) == :verify_peer
    assert Keyword.get(dns_tls, :server_name_indication) == ~c"salus.example.internal"
    assert is_list(Keyword.get(dns_tls, :cacerts))
    assert Keyword.has_key?(dns_tls, :customize_hostname_check)

    ip_tls =
      Salus.build_tls_verify_opts("127.0.0.1", %{
        "WALLY_SALUS_CACERTFILE" => "/etc/ssl/custom-salus-ca.pem"
      })

    assert Keyword.get(ip_tls, :verify) == :verify_peer
    assert Keyword.get(ip_tls, :server_name_indication) == :disable
    assert Keyword.get(ip_tls, :cacertfile) == ~c"/etc/ssl/custom-salus-ca.pem"

    # 2) Servidor Bandit :https real com CA gerada via :public_key.pkix_test_data/1
    {pub, _priv} = :crypto.generate_key(:eddsa, :ed25519)
    Application.put_env(:wally_west, :mock_salus_ed25519_pub, pub)

    tls_data =
      :public_key.pkix_test_data(%{
        server_chain: %{
          root: [{:key, {:namedCurve, :secp256r1}}, {:digest, :sha256}],
          intermediates: [],
          peer: [
            {:key, {:namedCurve, :secp256r1}},
            {:digest, :sha256},
            {:extensions,
             [
               {:Extension, {2, 5, 29, 17}, false,
                [iPAddress: <<127, 0, 0, 1>>, dNSName: ~c"localhost"]}
             ]}
          ]
        },
        client_chain: %{root: [], intermediates: [], peer: []}
      })

    tmp_dir =
      Path.join(System.tmp_dir!(), "wally_salus_tls_#{System.unique_integer([:positive])}")

    File.mkdir_p!(tmp_dir)
    ca_path = Path.join(tmp_dir, "ca.pem")
    cert_path = Path.join(tmp_dir, "server.pem")
    key_path = Path.join(tmp_dir, "server.key")

    [root_cacert_der | _] = Keyword.fetch!(tls_data.client_config, :cacerts)
    server_cert_der = Keyword.fetch!(tls_data.server_config, :cert)
    {key_asn1_type, key_der} = Keyword.fetch!(tls_data.server_config, :key)

    File.write!(
      ca_path,
      :public_key.pem_encode([{:Certificate, root_cacert_der, :not_encrypted}])
    )

    File.write!(
      cert_path,
      :public_key.pem_encode([{:Certificate, server_cert_der, :not_encrypted}])
    )

    File.write!(key_path, :public_key.pem_encode([{key_asn1_type, key_der, :not_encrypted}]))

    System.put_env("WALLY_SALUS_CACERTFILE", ca_path)

    on_exit(fn ->
      System.delete_env("WALLY_SALUS_CACERTFILE")
      File.rm_rf(tmp_dir)
    end)

    https_server =
      start_supervised!(
        {Bandit,
         plug: MockSalusPlug,
         ip: {127, 0, 0, 1},
         port: 0,
         scheme: :https,
         thousand_island_options: [
           transport_options: [certfile: cert_path, keyfile: key_path]
         ]}
      )

    {:ok, {_ip, https_port}} = ThousandIsland.listener_info(https_server)
    https_issuer = "https://127.0.0.1:#{https_port}/t/default"
    Application.put_env(:wally_west, :mock_salus_issuer, https_issuer)

    env = %{
      "WALLY_SALUS_ISSUER_URL" => https_issuer,
      "WALLY_SALUS_CLIENT_ID" => "siam_wally",
      "WALLY_SALUS_CLIENT_SECRET" => "secret_ok",
      "WALLY_SALUS_AUDIENCE" => "wally-west-api"
    }

    report = Salus.check_connectivity(env: env, force?: true)
    assert report["overall_status"] == "healthy"
    assert Enum.all?(report["probes"], &(&1["ok"] == true))

    liveness_probe = Enum.find(report["probes"], &(&1["key"] == "liveness"))
    assert String.contains?(liveness_probe["detail"], "tls_pqc=true")

    # 3) Emissão de tokens S2S PQC RFC 10073 (MLDSA65-Ed25519-SHA512) e FIPS 204 (ML-DSA-65) via HTTPS
    assert {:ok, rfc10073_tok} =
             Salus.issue_token(
               %{
                 "grant_type" => "client_credentials",
                 "requested_token_type" => "MLDSA65-Ed25519-SHA512"
               },
               env: env,
               use_default_s2s?: true
             )

    assert rfc10073_tok["token_format"] == "pqc_rfc10073_composite"
    assert rfc10073_tok["suite_id"] == "MLDSA65-Ed25519-SHA512"

    assert {:ok, mldsa_tok} =
             Salus.issue_token(
               %{
                 "grant_type" => "client_credentials",
                 "requested_token_type" => "ML-DSA-65"
               },
               env: env,
               use_default_s2s?: true
             )

    assert mldsa_tok["token_format"] == "pqc_mldsa65_akp"
    assert mldsa_tok["suite_id"] == "ML-DSA-65"

    # 4) Rejeição fail-closed em novo listener TLS quando a CA não confere (sem WALLY_SALUS_CACERTFILE)
    System.delete_env("WALLY_SALUS_CACERTFILE")
    Salus.reset_cache()

    untrusted_server =
      Supervisor.child_spec(
        {Bandit,
         plug: MockSalusPlug,
         ip: {127, 0, 0, 1},
         port: 0,
         scheme: :https,
         thousand_island_options: [
           transport_options: [certfile: cert_path, keyfile: key_path]
         ]},
        id: :untrusted_https_salus
      )
      |> start_supervised!()

    {:ok, {_ip, untrusted_port}} = ThousandIsland.listener_info(untrusted_server)

    untrusted_report =
      Salus.check_connectivity(
        env:
          Map.put(env, "WALLY_SALUS_ISSUER_URL", "https://127.0.0.1:#{untrusted_port}/t/default"),
        force?: true
      )

    assert untrusted_report["overall_status"] == "unreachable"
  end

  defp extract_wally_cookie(conn) do
    [set_cookie] = get_resp_header(conn, "set-cookie")
    [cookie_pair | _] = String.split(set_cookie, ";")
    ["wally_salus_sid", raw_sid] = String.split(cookie_pair, "=", parts: 2)
    raw_sid
  end

  defp sign_eddsa_jwt(priv, claims) do
    sign_jwt_with_alg(priv, "EdDSA", "default-sig-01", claims)
  end

  defp sign_jwt_with_alg(priv, alg, kid, claims) do
    hdr_b64 =
      Base.url_encode64(
        Jason.encode!(%{"alg" => alg, "typ" => "JWT", "kid" => kid}),
        padding: false
      )

    pay_b64 = Base.url_encode64(Jason.encode!(claims), padding: false)
    signing_input = hdr_b64 <> "." <> pay_b64
    sig = :crypto.sign(:eddsa, :none, signing_input, [priv, :ed25519])
    signing_input <> "." <> Base.url_encode64(sig, padding: false)
  end
end
