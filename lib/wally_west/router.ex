defmodule WallyWest.Router do
  @moduledoc false

  use Plug.Router

  plug(:head_plug)
  plug(:cors_plug)
  plug(:match)
  plug(:pipeline_jsonc_body_plug)
  plug(:parse_body_plug)
  plug(:dispatch)

  @parsers_opts Plug.Parsers.init(
                  parsers: [:json],
                  pass: [
                    "application/json",
                    "application/octet-stream",
                    "text/plain",
                    "application/jsonc",
                    "application/gzip"
                  ],
                  body_reader: {WallyWest.RawBodyReader, :read_body, []},
                  length: 1_048_576,
                  json_decoder: Jason
                )

  defp parse_body_plug(
         %{method: "POST", path_info: ["api", "v1", "plugin-packages"]} = conn,
         _opts
       ),
       do: conn

  defp parse_body_plug(
         %{method: "PUT", path_info: ["api", "v1", "plugins", _, "storage", _]} = conn,
         _opts
       ),
       do: conn

  defp parse_body_plug(%{path_info: ["api", "v1", "x" | _]} = conn, _opts), do: conn

  defp parse_body_plug(conn, _opts) do
    Plug.Parsers.call(conn, @parsers_opts)
  end

  get "/health" do
    send_json(conn, 200, WallyWest.health())
  end

  get "/api/v1/health" do
    send_json(conn, 200, WallyWest.health())
  end

  get "/ready" do
    send_ready(conn)
  end

  get "/api/v1/ready" do
    send_ready(conn)
  end

  get "/schema/wally.schema.json" do
    send_json(conn, 200, WallyWest.Schema.pipeline_schema())
  end

  get "/api/v1/schema/wally.schema.json" do
    send_json(conn, 200, WallyWest.Schema.pipeline_schema())
  end

  # --- Runner One-Liner Auto-Installer & Self-Hosted Binary Bundles ---

  get "/install-runner.sh" do
    send_runner_install_script(conn)
  end

  get "/api/v1/runners/install.sh" do
    send_runner_install_script(conn)
  end

  get "/runners/dist/manifest.json" do
    ip_str = conn.remote_ip |> :inet.ntoa() |> List.to_string()

    if WallyWest.PluginHost.allow_rate?({:runner_dist_ip, ip_str}, 120, 60) do
      base = request_base_url(conn)
      send_json_no_store(conn, 200, WallyWest.RunnerInstaller.dist_manifest(base))
    else
      conn
      |> put_resp_header("retry-after", "60")
      |> send_error(429, :rate_limited)
    end
  end

  get "/runners/dist/manifest.txt" do
    ip_str = conn.remote_ip |> :inet.ntoa() |> List.to_string()

    if WallyWest.PluginHost.allow_rate?({:runner_dist_ip, ip_str}, 120, 60) do
      body = WallyWest.RunnerInstaller.dist_manifest_tsv()

      conn
      |> put_security_headers()
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_content_type("text/plain")
      |> send_resp(200, body)
    else
      conn
      |> put_resp_header("retry-after", "60")
      |> send_error(429, :rate_limited)
    end
  end

  get "/runners/dist/:filename" do
    ip_str = conn.remote_ip |> :inet.ntoa() |> List.to_string()

    if WallyWest.PluginHost.allow_rate?({:runner_dist_dl_ip, ip_str}, 30, 60) do
      case WallyWest.RunnerInstaller.resolve_bundle(filename) do
        {:ok, bundle} ->
          stream = File.stream!(bundle.abs_path, 65_536)

          conn =
            conn
            |> put_security_headers()
            |> put_resp_content_type("application/gzip", nil)
            |> put_resp_header(
              "content-disposition",
              ~s(attachment; filename="#{bundle.filename}")
            )
            |> put_resp_header("content-length", Integer.to_string(bundle.size_bytes))
            |> put_resp_header("cache-control", "private, no-store")
            |> put_resp_header("x-wally-sha256", bundle.sha256)
            |> send_chunked(200)

          Enum.reduce_while(stream, conn, fn bytes, acc_conn ->
            case chunk(acc_conn, bytes) do
              {:ok, next_conn} -> {:cont, next_conn}
              {:error, _} -> {:halt, acc_conn}
            end
          end)

        :error ->
          send_error(conn, 404, :not_found)
      end
    else
      conn
      |> put_resp_header("retry-after", "60")
      |> send_error(429, :rate_limited)
    end
  end

  # --- Native OIDC Workload Identity Discovery, JWKS & Token Exchange (Issue #8) ---

  get "/.well-known/openid-configuration" do
    base = request_base_url(conn)

    conn
    |> put_security_headers()
    |> put_resp_header("cache-control", "public, max-age=300")
    |> put_resp_content_type("application/json")
    |> send_resp(200, Jason.encode!(WallyWest.WorkloadOidc.openid_configuration(base)))
  end

  get "/.well-known/jwks.json" do
    ip_str = conn.remote_ip |> :inet.ntoa() |> List.to_string()

    if WallyWest.PluginHost.allow_rate?({:oidc_jwks_ip, ip_str}, 120, 60) do
      conn
      |> put_security_headers()
      |> put_resp_header("cache-control", "public, max-age=300")
      |> put_resp_content_type("application/json")
      |> send_resp(200, Jason.encode!(WallyWest.WorkloadOidc.jwks()))
    else
      conn
      |> put_resp_header("retry-after", "60")
      |> send_error(429, :rate_limited)
    end
  end

  get "/api/v1/oidc/token" do
    handle_oidc_token_exchange(conn)
  end

  post "/api/v1/oidc/token" do
    handle_oidc_token_exchange(conn)
  end

  post "/api/v1/oidc/rotate" do
    with_permission(conn, :vault_manage, fn ctx ->
      body = map_body(conn)
      revoke? = body["revoke_previous"] == true
      overlap = body["overlap_seconds"]

      opts =
        [revoke_previous: revoke?] ++
          if(is_integer(overlap), do: [overlap_seconds: overlap], else: [])

      {:ok, meta} = WallyWest.WorkloadOidc.rotate!(opts)
      actor = WallyWest.Audit.actor_from_ctx(ctx)
      WallyWest.Audit.record(actor, "oidc.keys_rotated", "oidc", "workload_oidc", nil, nil)
      send_json_no_store(conn, 200, meta)
    end)
  end

  get "/api/v1/openapi.json" do
    with_permission(conn, :read, fn ->
      send_json(conn, 200, WallyWest.openapi_spec())
    end)
  end

  get "/metrics" do
    if metrics_allowed?(conn) do
      conn
      |> put_security_headers()
      |> put_resp_header("content-type", "text/plain; version=0.0.4; charset=utf-8")
      |> send_resp(200, WallyWest.Metrics.render())
    else
      send_error(conn, 401, :unauthorized)
    end
  end

  # --- Salus IAM Auth BFF & Token API (Phantom Session + S2S / PQC) ---

  get "/api/v1/auth/status" do
    send_json_no_store(
      conn,
      200,
      WallyWest.Auth.Provider.status(cookie_auth_enabled?: cookie_auth_enabled?())
    )
  end

  get "/api/v1/auth/session" do
    iam_cfg = WallyWest.Auth.Provider.active_config()
    admin_token = blank_env("WALLY_ADMIN_TOKEN")

    auth_required =
      iam_cfg.required? or is_binary(admin_token) or not local_network_fallback_allowed?(conn)

    session_fields =
      case resolve_auth_context(conn) do
        {:ok, ctx} ->
          %{
            "authenticated" => true,
            "auth_required" => auth_required,
            "auth_method" => ctx.method,
            "principal" => ctx.principal
          }

        {:error, _status, _reason} ->
          %{
            "authenticated" => false,
            "auth_required" => auth_required,
            "auth_method" => nil,
            "principal" => nil
          }
      end

    base_status =
      WallyWest.Auth.Provider.status(cookie_auth_enabled?: cookie_auth_enabled?())

    send_json_no_store(conn, 200, Map.merge(base_status, session_fields))
  end

  post "/api/v1/auth/login" do
    cond do
      not cookie_auth_enabled?() ->
        send_error(conn, 403, :headless_s2s_only)

      cross_site_mutation?(conn) ->
        send_error(conn, 403, :forbidden_cross_site)

      true ->
        case WallyWest.Auth.Salus.login_user(map_body(conn)) do
          {:ok, %{raw_sid: raw_sid, principal: principal, session: session, max_age: max_age}} ->
            conn
            |> put_resp_header("set-cookie", build_session_cookie(conn, raw_sid, max_age))
            |> send_json_no_store(200, %{
              "authenticated" => true,
              "auth_method" => "salus_session",
              "principal" => principal,
              "session" => session
            })

          {:error, :credentials_required} ->
            send_error(conn, 400, :credentials_required)

          {:error, :salus_not_configured} ->
            send_error(conn, 503, :salus_not_configured)

          {:error, :invalid_credentials} ->
            send_error(conn, 401, :invalid_credentials)

          {:error, :mfa_totp_required} ->
            send_json_no_store(conn, 401, %{error: "MFA_TOTP_REQUIRED", mfa_required: true})

          {:error, :invalid_totp_code} ->
            send_error(conn, 401, :invalid_totp_code)

          {:error, :bot_attestation_required} ->
            send_error(conn, 403, :bot_attestation_required)

          {:error, :account_locked} ->
            send_error(conn, 423, :account_locked)

          {:error, :rate_limited} ->
            send_error(conn, 429, :rate_limited)

          {:error, {:salus_upstream_error, _status}} ->
            send_error(conn, 502, :salus_upstream_error)

          {:error, {:salus_unreachable, _reason}} ->
            send_error(conn, 503, :salus_unreachable)
        end
    end
  end

  post "/api/v1/auth/logout" do
    cond do
      not cookie_auth_enabled?() ->
        send_error(conn, 403, :headless_s2s_only)

      cross_site_mutation?(conn) ->
        send_error(conn, 403, :forbidden_cross_site)

      true ->
        cookie_sid = extract_session_cookie(conn)
        :ok = WallyWest.Auth.Salus.logout_session(cookie_sid)

        conn
        |> put_resp_header("set-cookie", build_clear_session_cookie(conn))
        |> send_json_no_store(200, %{"logged_out" => true})
    end
  end

  get "/api/v1/auth/connectivity" do
    send_json_no_store(conn, 200, WallyWest.Auth.Provider.check_connectivity())
  end

  get "/api/v1/auth/users" do
    with_permission(conn, :iam_admin, fn ctx ->
      conn = fetch_query_params(conn)
      opts = salus_users_opts(conn, ctx) |> Keyword.put(:query_params, conn.query_params)
      handle_salus_users_result(conn, WallyWest.Auth.Salus.list_users(opts))
    end)
  end

  post "/api/v1/auth/users" do
    with_permission(conn, :iam_admin, fn ctx ->
      opts = salus_users_opts(conn, ctx)
      handle_salus_users_result(conn, WallyWest.Auth.Salus.create_user(map_body(conn), opts))
    end)
  end

  patch "/api/v1/auth/users/:id" do
    with_permission(conn, :iam_admin, fn ctx ->
      opts = salus_users_opts(conn, ctx)
      handle_salus_users_result(conn, WallyWest.Auth.Salus.update_user(id, map_body(conn), opts))
    end)
  end

  delete "/api/v1/auth/users/:id" do
    with_permission(conn, :iam_admin, fn ctx ->
      opts = salus_users_opts(conn, ctx)
      handle_salus_users_result(conn, WallyWest.Auth.Salus.delete_user(id, opts))
    end)
  end

  post "/api/v1/auth/token" do
    if match?(:error, bearer_token(req_header(conn, "authorization"))) and
         cross_site_mutation?(conn) do
      send_error(conn, 403, :forbidden_cross_site)
    else
      body = map_body(conn)

      missing_both_creds? =
        blank_param(body["client_id"]) == nil and blank_param(body["client_secret"]) == nil

      case evaluate_token_route_caller(conn, missing_both_creds?) do
        {:error, :forbidden} ->
          send_error(conn, 403, :forbidden)

        {:ok, use_default_s2s?} ->
          salus_cfg = WallyWest.Auth.Salus.config()
          requested_aud = blank_param(body["audience"])

          if use_default_s2s? and is_binary(requested_aud) and requested_aud != salus_cfg.audience do
            send_error(conn, 403, :forbidden_audience)
          else
            effective_body =
              if use_default_s2s? do
                Map.put(body, "audience", salus_cfg.audience)
              else
                body
              end

            case WallyWest.Auth.Salus.issue_token(
                   effective_body,
                   use_default_s2s?: use_default_s2s?
                 ) do
              {:ok, token_payload} ->
                send_json_no_store(conn, 200, token_payload)

              {:error, :salus_not_configured} ->
                send_error(conn, 503, :salus_not_configured)

              {:error, :client_credentials_required} ->
                send_error(conn, 401, :client_credentials_required)

              {:error, :subject_token_required} ->
                send_error(conn, 422, :subject_token_required)

              {:error, :unsupported_grant_type} ->
                send_error(conn, 422, :unsupported_grant_type)

              {:error, {:salus_rejected, status, _code}} ->
                send_error(conn, status, :unauthorized)

              {:error, {:salus_upstream_error, _status}} ->
                send_error(conn, 502, :salus_upstream_error)

              {:error, {:salus_unreachable, _reason}} ->
                send_error(conn, 503, :salus_unreachable)
            end
          end
      end
    end
  end

  post "/api/v1/auth/token/introspect" do
    with_permission(conn, :token_api, fn ->
      body = map_body(conn)

      token =
        blank_param(body["token"]) ||
          case bearer_token(req_header(conn, "authorization")) do
            {:ok, t} -> t
            :error -> nil
          end

      if is_binary(token) do
        case WallyWest.Auth.Salus.introspect_token(token) do
          {:ok, payload} ->
            send_json_no_store(conn, 200, payload)

          {:error, :salus_not_configured} ->
            send_error(conn, 503, :salus_not_configured)

          {:error, _reason} ->
            send_json_no_store(conn, 200, %{"active" => false})
        end
      else
        send_error(conn, 400, :token_required)
      end
    end)
  end

  post "/api/v1/auth/token/revoke" do
    with_permission(conn, :token_api, fn ->
      body = map_body(conn)

      token =
        blank_param(body["token"]) ||
          case bearer_token(req_header(conn, "authorization")) do
            {:ok, t} -> t
            :error -> nil
          end

      if is_binary(token) do
        case WallyWest.Auth.Salus.revoke_token(token) do
          :ok -> send_json_no_store(conn, 200, %{"revoked" => true})
          {:error, :salus_not_configured} -> send_error(conn, 503, :salus_not_configured)
          {:error, _reason} -> send_error(conn, 502, :salus_upstream_error)
        end
      else
        send_error(conn, 400, :token_required)
      end
    end)
  end

  post "/api/v1/pipelines/lint" do
    with_permission(conn, :read, fn _ctx ->
      {input, next_conn} = extract_lint_input(conn)

      case WallyWest.lint_pipeline(input) do
        {:ok, report} ->
          send_json(next_conn, 200, report)

        {:error, reason} ->
          send_json(next_conn, 422, %{
            "valid" => false,
            "ok" => false,
            "error" => WallyWest.Contract.error_code(reason),
            "detail" => WallyWest.Contract.error_detail(reason)
          })
      end
    end)
  end

  post "/api/v1/pipelines/format" do
    with_permission(conn, :read, fn _ctx ->
      conn = fetch_query_params(conn)
      {input, next_conn} = extract_lint_input(conn)

      case format_pipeline_request(input, next_conn.query_params["style"]) do
        {:ok, payload} ->
          send_json(next_conn, 200, payload)

        {:error, reason} ->
          send_json(next_conn, 422, %{
            "valid" => false,
            "ok" => false,
            "error" => WallyWest.Contract.error_code(reason),
            "detail" => WallyWest.Contract.error_detail(reason)
          })
      end
    end)
  end

  post "/api/v1/pipelines" do
    with_permission(conn, :pipelines_write, fn ctx ->
      body = map_body(conn)

      cond do
        acl_create_forbidden?(ctx, body) ->
          send_error(conn, 403, :forbidden)

        true ->
          case authorize_upstream_input(ctx, body) do
            {:error, status, reason} ->
              send_error(conn, status, reason)

            :ok ->
              case WallyWest.create_pipeline(body, WallyWest.Audit.actor_from_ctx(ctx)) do
                {:ok, pipeline} -> send_json(conn, 201, pipeline)
                {:error, reason} -> send_error(conn, 422, reason)
              end
          end
      end
    end)
  end

  get "/api/v1/pipelines" do
    with_permission(conn, :read, fn ctx ->
      send_json(conn, 200, %{data: WallyWest.Acl.visible_pipelines(ctx)})
    end)
  end

  get "/api/v1/pipelines/:id/refs" do
    with_permission(conn, :read, fn ctx ->
      case WallyWest.Acl.readable_pipeline(ctx, id) do
        {:error, :not_found} ->
          send_error(conn, 404, :not_found)

        {:ok, _pipeline} ->
          case WallyWest.list_pipeline_refs(id) do
            {:ok, payload} -> send_json(conn, 200, payload)
            {:conn_failed, payload} -> send_json(conn, 422, payload)
            {:error, :not_found} -> send_error(conn, 404, :not_found)
            {:error, reason} -> send_error(conn, 422, reason)
          end
      end
    end)
  end

  post "/api/v1/pipelines/:id/bind" do
    with_permission(conn, :pipelines_write, fn ctx ->
      with_pipeline_operate(conn, ctx, id, fn ->
        case WallyWest.bind_pipeline(id, map_body(conn), WallyWest.Audit.actor_from_ctx(ctx)) do
          {:ok, pipeline} -> send_json(conn, 200, pipeline)
          {:error, :not_found} -> send_error(conn, 404, :not_found)
          {:error, :bind_conflict} -> send_error(conn, 409, :bind_conflict)
          {:error, reason} -> send_error(conn, 422, reason)
        end
      end)
    end)
  end

  post "/api/v1/pipelines/:id/sync" do
    with_permission(conn, :pipelines_write, fn ctx ->
      with_pipeline_operate(conn, ctx, id, fn ->
        case WallyWest.sync_gitops_pipeline(
               id,
               map_body(conn),
               WallyWest.Audit.actor_from_ctx(ctx)
             ) do
          {:ok, pipeline} ->
            send_json(conn, 200, pipeline)

          {:error, :not_found} ->
            send_error(conn, 404, :not_found)

          {:error, :connector_not_configured} ->
            send_error(conn, 409, :connector_not_configured)

          {:error, :token_scope_insufficient} ->
            send_error(conn, 502, :token_scope_insufficient)

          {:error, reason} when reason in [:github_unreachable, :gitlab_unreachable] ->
            send_error(conn, 502, reason)

          {:error, reason} ->
            send_error(conn, 422, reason)
        end
      end)
    end)
  end

  get "/api/v1/pipelines/:id" do
    with_permission(conn, :read, fn ctx ->
      case WallyWest.Acl.readable_pipeline(ctx, id) do
        {:ok, pipeline} -> send_json(conn, 200, pipeline)
        {:error, :not_found} -> send_error(conn, 404, :not_found)
      end
    end)
  end

  put "/api/v1/pipelines/:id" do
    with_permission(conn, :pipelines_write, fn ctx ->
      case WallyWest.get_pipeline(id) do
        nil ->
          send_error(conn, 404, :not_found)

        current ->
          case WallyWest.Acl.authorize_operate(ctx, current) do
            {:error, :not_found} ->
              send_error(conn, 404, :not_found)

            {:error, :forbidden} ->
              send_error(conn, 403, :forbidden)

            :ok ->
              body = map_body(conn)

              if acl_update_forbidden?(ctx, body, current) do
                send_error(conn, 403, :forbidden)
              else
                case authorize_upstream_input(ctx, body) do
                  {:error, status, reason} ->
                    send_error(conn, status, reason)

                  :ok ->
                    case WallyWest.update_pipeline(
                           id,
                           body,
                           WallyWest.Audit.actor_from_ctx(ctx)
                         ) do
                      {:ok, pipeline} -> send_json(conn, 200, pipeline)
                      {:error, :not_found} -> send_error(conn, 404, :not_found)
                      {:error, :gitops_readonly} -> send_error(conn, 409, :gitops_readonly)
                      {:error, reason} -> send_error(conn, 422, reason)
                    end
                end
              end
          end
      end
    end)
  end

  delete "/api/v1/pipelines/:id" do
    with_permission(conn, :pipelines_write, fn ctx ->
      with_pipeline_operate(conn, ctx, id, fn ->
        case WallyWest.delete_pipeline(id, WallyWest.Audit.actor_from_ctx(ctx)) do
          {:ok, payload} -> send_json(conn, 200, payload)
          {:error, :not_found} -> send_error(conn, 404, :not_found)
          {:error, :pipeline_busy} -> send_error(conn, 409, :pipeline_busy)
          {:error, reason} -> send_error(conn, 422, reason)
        end
      end)
    end)
  end

  post "/api/v1/templates" do
    with_permission(conn, :pipelines_write, fn ctx ->
      case WallyWest.publish_template(map_body(conn), WallyWest.Audit.actor_from_ctx(ctx)) do
        {:ok, template} -> send_json(conn, 201, template)
        {:error, :template_version_exists} -> send_error(conn, 409, :template_version_exists)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  get "/api/v1/templates" do
    with_permission(conn, :read, fn ->
      send_json(conn, 200, %{data: WallyWest.list_templates()})
    end)
  end

  get "/api/v1/templates/:name/:version" do
    with_permission(conn, :read, fn ->
      case Integer.parse(version) do
        {n, ""} when n >= 1 ->
          case WallyWest.get_template(name, n) do
            nil -> send_error(conn, 404, :not_found)
            template -> send_json(conn, 200, template)
          end

        _ ->
          send_error(conn, 422, :invalid_template)
      end
    end)
  end

  get "/api/v1/plugins" do
    with_permission(conn, :read, fn ->
      conn = fetch_query_params(conn)
      send_json(conn, 200, %{data: WallyWest.list_plugins(conn.query_params)})
    end)
  end

  # --- Quota-Bounded Plugin KV Storage (plugin:storage — Issue #11; MUST precede /api/v1/plugins/:name/:version) ---

  get "/api/v1/plugins/:plugin_id/storage" do
    with_plugin_storage_auth(conn, plugin_id, fn ->
      conn = fetch_query_params(conn)
      prefix = conn.query_params["prefix"]

      case WallyWest.PluginStorage.list_keys(plugin_id, prefix: prefix) do
        {:ok, payload} -> send_json_no_store(conn, 200, payload)
        {:error, reason} -> send_plugin_storage_error(conn, reason)
      end
    end)
  end

  get "/api/v1/plugins/:plugin_id/storage-usage" do
    with_plugin_storage_auth(conn, plugin_id, fn ->
      case WallyWest.PluginStorage.usage(plugin_id) do
        {:ok, usage} -> send_json_no_store(conn, 200, usage)
        {:error, reason} -> send_plugin_storage_error(conn, reason)
      end
    end)
  end

  get "/api/v1/plugins/:plugin_id/storage/:key" do
    with_plugin_storage_auth(conn, plugin_id, fn ->
      if_none_match = blank_param(req_header(conn, "if-none-match"))
      opts = if is_binary(if_none_match), do: [if_none_match: if_none_match], else: []

      case WallyWest.PluginStorage.get_value(plugin_id, key, opts) do
        {:ok, entry} ->
          conn
          |> put_resp_header("etag", entry["etag"])
          |> send_json_no_store(200, entry)

        {:not_modified, etag} ->
          conn
          |> put_security_headers()
          |> put_resp_header("cache-control", "no-store")
          |> put_resp_header("etag", etag)
          |> send_resp(304, "")

        {:error, :not_found} ->
          send_plugin_error(conn, 404, "not_found", "chave não encontrada em plugin:storage")

        {:error, reason} ->
          send_plugin_storage_error(conn, reason)
      end
    end)
  end

  put "/api/v1/plugins/:plugin_id/storage/:key" do
    with_plugin_storage_auth(conn, plugin_id, fn ->
      if_match = blank_param(req_header(conn, "if-match"))
      if_none_match = blank_param(req_header(conn, "if-none-match"))
      ctype = blank_param(req_header(conn, "content-type")) || "application/json"

      case Plug.Conn.read_body(conn, length: 1_048_577, read_length: 65_536) do
        {:ok, raw_bytes, conn} ->
          opts =
            [content_type: ctype]
            |> then(fn o ->
              if is_binary(if_match), do: Keyword.put(o, :if_match, if_match), else: o
            end)
            |> then(fn o ->
              if is_binary(if_none_match),
                do: Keyword.put(o, :if_none_match, if_none_match),
                else: o
            end)

          case WallyWest.PluginStorage.put_value(plugin_id, key, raw_bytes, opts) do
            {:ok, meta} ->
              conn
              |> put_resp_header("etag", meta["etag"])
              |> send_json_no_store(200, meta)

            {:error, reason} ->
              send_plugin_storage_error(conn, reason)
          end

        {:more, _partial, conn} ->
          send_plugin_error(conn, 413, "storage_value_too_large", "valor excede 1 MiB")

        {:error, _} ->
          send_plugin_error(conn, 400, "bad_request", "falha ao ler corpo do valor")
      end
    end)
  end

  delete "/api/v1/plugins/:plugin_id/storage/:key" do
    with_plugin_storage_auth(conn, plugin_id, fn ->
      if_match = blank_param(req_header(conn, "if-match"))
      opts = if is_binary(if_match), do: [if_match: if_match], else: []

      case WallyWest.PluginStorage.delete_value(plugin_id, key, opts) do
        {:ok, meta} -> send_json_no_store(conn, 200, meta)
        {:error, :not_found} -> send_plugin_error(conn, 404, "not_found", "chave não encontrada")
        {:error, reason} -> send_plugin_storage_error(conn, reason)
      end
    end)
  end

  get "/api/v1/plugins/:name/:version" do
    with_permission(conn, :read, fn ->
      case Integer.parse(version) do
        {n, ""} when n >= 1 ->
          case WallyWest.get_plugin(name, n) do
            nil -> send_error(conn, 404, :not_found)
            plugin -> send_json(conn, 200, plugin)
          end

        _ ->
          send_error(conn, 422, :invalid_plugin)
      end
    end)
  end

  post "/api/v1/plugins" do
    with_permission(conn, :pipelines_write, fn ctx ->
      case WallyWest.publish_plugin(map_body(conn), WallyWest.Audit.actor_from_ctx(ctx)) do
        {:ok, plugin} -> send_json(conn, 201, plugin)
        {:error, :plugin_version_exists} -> send_error(conn, 409, :plugin_version_exists)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  get "/api/v1/marketplace" do
    with_permission(conn, :read, fn ->
      conn = fetch_query_params(conn)
      lang = WallyWest.Marketplace.normalize_lang(conn.query_params["lang"])
      items = WallyWest.list_marketplace(conn.query_params)

      conn
      |> put_resp_header("content-language", lang)
      |> send_json(200, %{data: items})
    end)
  end

  get "/api/v1/marketplace/catalogs" do
    with_permission(conn, :read, fn ->
      send_json_no_store(conn, 200, %{"data" => WallyWest.Marketplace.list_remote_catalogs()})
    end)
  end

  post "/api/v1/marketplace/catalogs" do
    with_permission(conn, :pipelines_write, fn ctx ->
      body = map_body(conn)

      case WallyWest.Marketplace.register_remote_catalog(body) do
        {:ok, catalog} ->
          actor = WallyWest.Audit.actor_from_ctx(ctx)

          WallyWest.Audit.record(
            actor,
            "marketplace.catalog_registered",
            "marketplace_catalog",
            catalog["id"],
            nil,
            nil
          )

          send_json_no_store(conn, 201, catalog)

        {:error, reason} ->
          send_error(conn, 422, reason)
      end
    end)
  end

  post "/api/v1/marketplace/catalogs/:id/sync" do
    with_permission(conn, :pipelines_write, fn ctx ->
      case WallyWest.Marketplace.sync_remote_catalog(id) do
        {:ok, catalog} ->
          actor = WallyWest.Audit.actor_from_ctx(ctx)

          WallyWest.Audit.record(
            actor,
            "marketplace.catalog_synced",
            "marketplace_catalog",
            id,
            nil,
            nil
          )

          send_json_no_store(conn, 200, catalog)

        {:error, :not_found} ->
          send_error(conn, 404, :not_found)

        {:error, reason} ->
          send_error(conn, 422, reason)
      end
    end)
  end

  delete "/api/v1/marketplace/catalogs/:id" do
    with_permission(conn, :pipelines_write, fn ctx ->
      case WallyWest.Marketplace.remove_remote_catalog(id) do
        {:ok, _removed} ->
          actor = WallyWest.Audit.actor_from_ctx(ctx)

          WallyWest.Audit.record(
            actor,
            "marketplace.catalog_removed",
            "marketplace_catalog",
            id,
            nil,
            nil
          )

          send_json_no_store(conn, 200, %{"deleted" => true, "id" => id})

        {:error, :not_found} ->
          send_error(conn, 404, :not_found)
      end
    end)
  end

  get "/api/v1/marketplace/:slug" do
    with_permission(conn, :read, fn ->
      conn = fetch_query_params(conn)
      lang = WallyWest.Marketplace.normalize_lang(conn.query_params["lang"])

      case WallyWest.get_marketplace_blueprint(slug, lang) do
        {:ok, bp} ->
          conn
          |> put_resp_header("content-language", lang)
          |> send_json(200, bp)

        {:error, :not_found} ->
          send_error(conn, 404, :not_found)
      end
    end)
  end

  post "/api/v1/marketplace/:slug/instantiate" do
    with_permission(conn, :pipelines_write, fn ctx ->
      conn = fetch_query_params(conn)
      body = map_body(conn)
      lang = WallyWest.Marketplace.normalize_lang(body["lang"] || conn.query_params["lang"])

      case WallyWest.Marketplace.build_pipeline_attrs(slug, body, lang) do
        {:error, :not_found} ->
          send_error(conn, 404, :not_found)

        {:error, reason} ->
          send_error(conn, 422, reason)

        {:ok, candidate} ->
          if acl_create_forbidden?(ctx, candidate) do
            send_error(conn, 403, :forbidden)
          else
            case authorize_upstream_input(ctx, candidate) do
              {:error, status, reason} ->
                send_error(conn, status, reason)

              :ok ->
                actor = WallyWest.Audit.actor_from_ctx(ctx)

                case WallyWest.create_pipeline(candidate, actor) do
                  {:ok, pipeline} -> send_json(conn, 201, pipeline)
                  {:error, reason} -> send_error(conn, 422, reason)
                end
            end
          end
      end
    end)
  end

  get "/api/v1/mcp/config" do
    with_permission(conn, :read, fn _ctx ->
      send_json_no_store(conn, 200, WallyWest.get_mcp_config())
    end)
  end

  put "/api/v1/mcp/config" do
    with_iam_or_vault_manage(conn, fn ctx ->
      case WallyWest.put_mcp_config(
             map_body(conn),
             [],
             WallyWest.Audit.actor_from_ctx(ctx)
           ) do
        {:ok, payload} ->
          send_json_no_store(conn, 200, payload)

        {:error, :mcp_mode_locked_by_env} ->
          send_error(conn, 409, :mcp_mode_locked_by_env)

        {:error, reason} ->
          send_error(conn, 422, reason)
      end
    end)
  end

  get "/api/v1/mcp" do
    with_permission(conn, :read, fn ctx ->
      accept = req_header(conn, "accept") |> to_string() |> String.downcase()

      if String.contains?(accept, "text/event-stream") do
        send_mcp_sse_stream(conn, ctx)
      else
        conn
        |> put_resp_header("allow", "POST")
        |> send_json_no_store(405, WallyWest.Mcp.info_payload())
      end
    end)
  end

  post "/api/v1/mcp" do
    with_permission(conn, :read, fn ctx ->
      cond do
        ctx.method == "salus_session" and cross_site_mutation?(conn) ->
          send_error(conn, 403, :forbidden_cross_site)

        not mcp_json_content_type_allowed?(conn) ->
          send_json_no_store(conn, 415, %{
            error: "UNSUPPORTED_MEDIA_TYPE",
            detail: "POST /api/v1/mcp exige Content-Type: application/json."
          })

        Map.get(conn.assigns, :mcp_parse_error) == true ->
          send_json_no_store(conn, 200, WallyWest.Mcp.parse_error_response())

        true ->
          case WallyWest.handle_mcp(map_body(conn), ctx) do
            :notification ->
              conn
              |> put_security_headers()
              |> put_resp_header("cache-control", "no-store")
              |> put_resp_header("pragma", "no-cache")
              |> send_resp(202, "")

            {:reply, response} ->
              send_json_no_store(conn, 200, response)
          end
      end
    end)
  end

  # --- Multi-Tenant Workspaces & Protected Deployment Environments (Issue #10) ---

  get "/api/v1/workspaces" do
    with_permission(conn, :read, fn ctx ->
      items = WallyWest.Workspaces.visible_workspaces(ctx)
      send_json_no_store(conn, 200, %{"data" => items})
    end)
  end

  post "/api/v1/workspaces" do
    with_permission(conn, :iam_admin, fn ctx ->
      actor = WallyWest.Audit.actor_from_ctx(ctx)

      case WallyWest.Workspaces.create_workspace(map_body(conn), actor) do
        {:ok, ws} ->
          send_json_no_store(conn, 201, ws)

        {:error, reason} when reason in [:conflict, :workspace_already_exists] ->
          send_error(conn, 409, :workspace_already_exists)

        {:error, reason} ->
          send_error(conn, 422, reason)
      end
    end)
  end

  get "/api/v1/workspaces/:slug" do
    with_permission(conn, :read, fn ctx ->
      with :ok <- authorize_workspace_route(ctx, slug, :read),
           {:ok, ws} <- WallyWest.Workspaces.fetch_workspace(slug) do
        send_json_no_store(conn, 200, ws)
      else
        {:error, :forbidden} -> send_error(conn, 403, :forbidden)
        {:error, :not_found} -> send_error(conn, 404, :not_found)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  patch "/api/v1/workspaces/:slug" do
    with_permission(conn, :iam_admin, fn ctx ->
      actor = WallyWest.Audit.actor_from_ctx(ctx)

      case WallyWest.Workspaces.update_workspace(slug, map_body(conn), actor) do
        {:ok, ws} -> send_json_no_store(conn, 200, ws)
        {:error, :not_found} -> send_error(conn, 404, :not_found)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  delete "/api/v1/workspaces/:slug" do
    with_permission(conn, :iam_admin, fn ctx ->
      actor = WallyWest.Audit.actor_from_ctx(ctx)

      case WallyWest.Workspaces.delete_workspace(slug, actor) do
        {:ok, res} ->
          send_json_no_store(conn, 200, res)

        :ok ->
          send_json_no_store(conn, 200, %{"deleted" => true, "id" => slug})

        {:error, :cannot_delete_default_workspace} ->
          send_error(conn, 409, :cannot_delete_default_workspace)

        {:error, :not_found} ->
          send_error(conn, 404, :not_found)

        {:error, reason} ->
          send_error(conn, 422, reason)
      end
    end)
  end

  get "/api/v1/workspaces/:slug/pipelines" do
    with_permission(conn, :read, fn ctx ->
      case authorize_workspace_route(ctx, slug, :read) do
        :ok ->
          ws = WallyWest.Workspaces.normalize_workspace_id(slug)

          items =
            WallyWest.list_pipelines()
            |> Enum.filter(fn p ->
              WallyWest.Workspaces.normalize_workspace_id(Map.get(p, :workspace_id)) == ws and
                readable_pipeline_id?(ctx, p.id)
            end)
            |> Enum.map(&WallyWest.Contract.to_json/1)

          send_json_no_store(conn, 200, %{"data" => items})

        {:error, :forbidden} ->
          send_error(conn, 403, :forbidden)
      end
    end)
  end

  post "/api/v1/workspaces/:slug/pipelines" do
    with_permission(conn, :read, fn ctx ->
      case authorize_workspace_route(ctx, slug, :write) do
        :ok ->
          actor = WallyWest.Audit.actor_from_ctx(ctx)
          attrs = Map.put(map_body(conn), "workspace_id", slug)

          case WallyWest.create_pipeline(attrs, actor) do
            {:ok, pipeline} -> send_json_no_store(conn, 201, pipeline)
            {:error, reason} -> send_error(conn, 422, reason)
          end

        {:error, :forbidden} ->
          send_error(conn, 403, :forbidden)
      end
    end)
  end

  get "/api/v1/workspaces/:slug/secrets" do
    with_permission(conn, :read, fn ctx ->
      case authorize_workspace_route(ctx, slug, :read) do
        :ok ->
          send_json_no_store(conn, 200, %{
            "data" => WallyWest.Integrations.list_workspace_secrets(slug)
          })

        {:error, :forbidden} ->
          send_error(conn, 403, :forbidden)
      end
    end)
  end

  post "/api/v1/workspaces/:slug/secrets" do
    with_permission(conn, :read, fn ctx ->
      case authorize_workspace_route(ctx, slug, :write) do
        :ok ->
          body = map_body(conn)
          name = body["name"] || ""
          val = body["value"] || ""

          case WallyWest.Integrations.put_workspace_secret(slug, name, val, body) do
            {:ok, meta} -> send_json_no_store(conn, 201, meta)
            {:error, reason} -> send_error(conn, 422, reason)
          end

        {:error, :forbidden} ->
          send_error(conn, 403, :forbidden)
      end
    end)
  end

  delete "/api/v1/workspaces/:slug/secrets/:name" do
    with_permission(conn, :read, fn ctx ->
      case authorize_workspace_route(ctx, slug, :write) do
        :ok ->
          case WallyWest.Integrations.delete_workspace_secret(slug, name) do
            {:ok, meta} -> send_json_no_store(conn, 200, meta)
            {:error, reason} -> send_error(conn, 422, reason)
          end

        {:error, :forbidden} ->
          send_error(conn, 403, :forbidden)
      end
    end)
  end

  get "/api/v1/workspaces/:slug/environments" do
    with_permission(conn, :read, fn ctx ->
      case authorize_workspace_route(ctx, slug, :read) do
        :ok ->
          send_json_no_store(conn, 200, %{
            "data" => WallyWest.Environments.list_environments(slug)
          })

        {:error, :forbidden} ->
          send_error(conn, 403, :forbidden)
      end
    end)
  end

  post "/api/v1/workspaces/:slug/environments" do
    with_permission(conn, :read, fn ctx ->
      case authorize_workspace_route(ctx, slug, :write) do
        :ok ->
          actor = WallyWest.Audit.actor_from_ctx(ctx)

          case WallyWest.Environments.upsert_environment(slug, map_body(conn), actor) do
            {:ok, env} -> send_json_no_store(conn, 201, env)
            {:error, reason} -> send_error(conn, 422, reason)
          end

        {:error, :forbidden} ->
          send_error(conn, 403, :forbidden)
      end
    end)
  end

  get "/api/v1/workspaces/:slug/environments/:env_slug" do
    with_permission(conn, :read, fn ctx ->
      with :ok <- authorize_workspace_route(ctx, slug, :read),
           {:ok, env} <- WallyWest.Environments.fetch_environment(slug, env_slug) do
        send_json_no_store(conn, 200, env)
      else
        {:error, :forbidden} -> send_error(conn, 403, :forbidden)
        {:error, :not_found} -> send_error(conn, 404, :not_found)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  get "/api/v1/workspaces/:slug/environments/:env_slug/deployments" do
    with_permission(conn, :read, fn ctx ->
      with :ok <- authorize_workspace_route(ctx, slug, :read),
           {:ok, env} <- WallyWest.Environments.fetch_environment(slug, env_slug) do
        send_json_no_store(conn, 200, %{
          "workspace_id" => Map.get(env, :workspace_id) || Map.get(env, "workspace_id") || slug,
          "environment" => Map.get(env, :slug) || Map.get(env, "slug") || env_slug,
          "rollback_revision" =>
            Map.get(env, :rollback_revision) || Map.get(env, "rollback_revision"),
          "active_deployment" =>
            Map.get(env, :active_deployment) || Map.get(env, "active_deployment"),
          "data" => Map.get(env, :deployments) || Map.get(env, "deployments") || []
        })
      else
        {:error, :forbidden} -> send_error(conn, 403, :forbidden)
        {:error, :not_found} -> send_error(conn, 404, :not_found)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  delete "/api/v1/workspaces/:slug/environments/:env_slug" do
    with_permission(conn, :read, fn ctx ->
      case authorize_workspace_route(ctx, slug, :write) do
        :ok ->
          actor = WallyWest.Audit.actor_from_ctx(ctx)

          case WallyWest.Environments.delete_environment(slug, env_slug, actor) do
            {:ok, res} -> send_json_no_store(conn, 200, res)
            :ok -> send_json_no_store(conn, 200, %{"deleted" => true, "slug" => env_slug})
            {:error, :not_found} -> send_error(conn, 404, :not_found)
            {:error, reason} -> send_error(conn, 422, reason)
          end

        {:error, :forbidden} ->
          send_error(conn, 403, :forbidden)
      end
    end)
  end

  get "/api/v1/audit" do
    with_permission(conn, :read, fn ctx ->
      conn = fetch_query_params(conn)
      filter = audit_filter_for(ctx)

      case WallyWest.list_audit(conn.query_params, filter: filter) do
        {:ok, events} -> send_json(conn, 200, %{data: events})
        _ -> send_json(conn, 200, %{data: []})
      end
    end)
  end

  post "/api/v1/pipelines/:id/triggers" do
    with_operate(conn, fn ctx ->
      with_pipeline_operate(conn, ctx, id, fn ->
        raw_body = map_body(conn)

        body_res =
          if WallyWest.PluginPlug.plugin_triggered_request?(conn, ctx) do
            pipeline = WallyWest.get_pipeline(id)
            WallyWest.PluginPlug.validate_trigger_body(raw_body, pipeline)
          else
            {:ok, raw_body}
          end

        case body_res do
          {:ok, clean_body} ->
            body =
              clean_body
              |> Map.drop(["triggered_by", :triggered_by, "via_plugin", :via_plugin])
              |> Map.put("triggered_by", WallyWest.Gate.identity(ctx))
              |> then(fn m ->
                case WallyWest.PluginPlug.plugin_id_from_request(conn, ctx) do
                  pid when is_binary(pid) -> Map.put(m, "via_plugin", pid)
                  _ -> m
                end
              end)

            case WallyWest.create_trigger(id, body) do
              {:ok, trigger} -> send_json(conn, 201, public_trigger(trigger))
              {:error, :not_found} -> send_error(conn, 404, :not_found)
              {:error, reason} -> send_error(conn, 422, reason)
            end

          {:error, :plugin_scope_denied, msg} ->
            send_plugin_error(conn, 422, "plugin_scope_denied", msg)
        end
      end)
    end)
  end

  get "/api/v1/events" do
    with_permission(conn, :read, fn ctx ->
      send_sse_stream(conn, ctx)
    end)
  end

  get "/api/v1/runs" do
    with_permission(conn, :read, fn ctx ->
      jobs_by_trigger =
        WallyWest.list_jobs()
        |> Enum.group_by(& &1.trigger_id)

      visible_runs =
        WallyWest.list_runs()
        |> Enum.filter(&readable_pipeline_id?(ctx, WallyWest.Acl.pipeline_id_of(&1)))

      secret_cache =
        visible_runs
        |> Enum.map(&WallyWest.Acl.pipeline_id_of/1)
        |> build_pipeline_secret_values_cache()

      runs =
        Enum.map(visible_runs, fn r ->
          secrets = Map.get(secret_cache, WallyWest.Acl.pipeline_id_of(r), [])
          enrich_run_duration(r, Map.get(jobs_by_trigger, r.id, []), secrets)
        end)

      send_json(conn, 200, %{data: runs})
    end)
  end

  get "/api/v1/runs/archive" do
    with_permission(conn, :read, fn ctx ->
      conn = fetch_query_params(conn)
      pipeline_id = blank_param(conn.query_params["pipeline_id"])
      limit = conn.query_params["limit"]

      items =
        if is_binary(pipeline_id) and not readable_pipeline_id?(ctx, pipeline_id) do
          []
        else
          WallyWest.list_archived_runs(
            pipeline_id: pipeline_id,
            limit: limit,
            filter: fn item -> readable_pipeline_id?(ctx, item["pipeline_id"]) end
          )
        end

      send_json(conn, 200, %{data: items})
    end)
  end

  get "/api/v1/runs/:id" do
    with_permission(conn, :read, fn ctx ->
      case WallyWest.get_run(id) do
        nil ->
          send_error(conn, 404, :not_found)

        run ->
          if readable_pipeline_id?(ctx, WallyWest.Acl.pipeline_id_of(run)) do
            run_jobs =
              WallyWest.list_jobs()
              |> Enum.filter(&(&1.trigger_id == run.id))

            secrets = pipeline_secret_values(WallyWest.Acl.pipeline_id_of(run))
            send_json(conn, 200, enrich_run_duration(run, run_jobs, secrets))
          else
            send_error(conn, 404, :not_found)
          end
      end
    end)
  end

  post "/api/v1/runs/:id/cancel" do
    with_operate(conn, fn ctx ->
      with_run_operate(conn, ctx, id, fn ->
        case WallyWest.cancel_run(id) do
          {:ok, run} -> send_json(conn, 200, run)
          {:error, :not_found} -> send_error(conn, 404, :not_found)
          {:error, reason} -> send_error(conn, 409, reason)
        end
      end)
    end)
  end

  get "/api/v1/jobs" do
    with_permission(conn, :read, fn ctx ->
      conn = fetch_query_params(conn)

      jobs =
        WallyWest.list_jobs()
        |> Enum.filter(&readable_pipeline_id?(ctx, WallyWest.Acl.pipeline_id_of(&1)))

      secret_cache =
        jobs
        |> Enum.map(&WallyWest.Acl.pipeline_id_of/1)
        |> build_pipeline_secret_values_cache()

      data =
        if conn.query_params["include_log"] == "false" do
          Enum.map(jobs, fn job ->
            secrets = Map.get(secret_cache, WallyWest.Acl.pipeline_id_of(job), [])
            job |> WallyWest.Events.job_summary() |> redact_job_view_outputs(secrets)
          end)
        else
          Enum.map(jobs, fn job ->
            secrets = Map.get(secret_cache, WallyWest.Acl.pipeline_id_of(job), [])
            job |> WallyWest.Events.enrich_job() |> redact_job_view_outputs(secrets)
          end)
        end

      send_json(conn, 200, %{data: data})
    end)
  end

  get "/api/v1/jobs/:id" do
    with_permission(conn, :read, fn ctx ->
      with_readable_job(conn, ctx, id, fn job ->
        secrets = pipeline_secret_values(WallyWest.Acl.pipeline_id_of(job))

        send_json(
          conn,
          200,
          job |> WallyWest.Events.enrich_job() |> redact_job_view_outputs(secrets)
        )
      end)
    end)
  end

  get "/api/v1/jobs/:id/log" do
    with_permission(conn, :read, fn ctx ->
      with_readable_job(conn, ctx, id, fn job ->
        conn = fetch_query_params(conn)
        requested = parse_non_neg_int(conn.query_params["offset"], 0)
        raw_log = WallyWest.LogStore.resolve_log(job)
        total = byte_size(raw_log)
        safe_offset = min(requested, total)
        slice = binary_part(raw_log, safe_offset, total - safe_offset)

        send_json(conn, 200, %{
          id: job.id,
          status: job.status,
          offset: safe_offset,
          next_offset: total,
          total_bytes: total,
          text: WallyWest.Queue.sanitize_utf8(slice)
        })
      end)
    end)
  end

  get "/api/v1/jobs/:id/artifacts" do
    with_permission(conn, :read, fn ctx ->
      with_readable_job(conn, ctx, id, fn _job ->
        case WallyWest.list_job_artifacts(id) do
          {:ok, list} -> send_json(conn, 200, %{data: list})
          {:error, :not_found} -> send_error(conn, 404, :not_found)
        end
      end)
    end)
  end

  get "/api/v1/jobs/:id/artifacts/:filename" do
    with_permission(conn, :read, fn ctx ->
      with_readable_job(conn, ctx, id, fn job ->
        conn = fetch_query_params(conn)

        if conn.query_params["redirect"] == "presign" do
          case WallyWest.Artifacts.presign_upstream_download(
                 job.trigger_id,
                 job.step_key,
                 filename
               ) do
            {:ok, %{"direct_s3" => true, "download_url" => url} = meta}
            when is_binary(url) and url != "" ->
              conn =
                conn
                |> put_security_headers()
                |> put_resp_header("cache-control", "no-store")
                |> put_resp_header("location", url)

              conn =
                case meta["sha256"] do
                  sha when is_binary(sha) and sha != "" ->
                    put_resp_header(conn, "x-wally-sha256", sha)

                  _ ->
                    conn
                end

              send_resp(conn, 307, "")

            _ ->
              send_job_artifact(conn, id, filename)
          end
        else
          send_job_artifact(conn, id, filename)
        end
      end)
    end)
  end

  post "/api/v1/jobs/:id/cancel" do
    with_operate(conn, fn ctx ->
      with_job_operate(conn, ctx, id, fn ->
        case WallyWest.cancel_job(id) do
          {:ok, job} -> send_json(conn, 200, WallyWest.Events.enrich_job(job))
          {:error, reason} -> send_error(conn, 409, reason)
        end
      end)
    end)
  end

  post "/api/v1/jobs/:id/approve" do
    with_operate(conn, fn ctx ->
      with_job_operate(conn, ctx, id, fn ->
        case WallyWest.approve_job(id, map_body(conn), ctx) do
          {:ok, job} -> send_json(conn, 200, WallyWest.Events.enrich_job(job))
          {:error, :forbidden} -> send_error(conn, 403, :forbidden)
          {:error, reason} -> send_error(conn, 409, reason)
        end
      end)
    end)
  end

  post "/api/v1/jobs/:id/reject" do
    with_operate(conn, fn ctx ->
      with_job_operate(conn, ctx, id, fn ->
        case WallyWest.reject_job(id, map_body(conn), ctx) do
          {:ok, job} -> send_json(conn, 200, WallyWest.Events.enrich_job(job))
          {:error, :forbidden} -> send_error(conn, 403, :forbidden)
          {:error, reason} -> send_error(conn, 409, reason)
        end
      end)
    end)
  end

  post "/api/v1/jobs/:id/retry" do
    with_operate(conn, fn ctx ->
      with_job_operate(conn, ctx, id, fn ->
        case WallyWest.retry_job(id) do
          {:ok, job} -> send_json(conn, 200, WallyWest.Events.enrich_job(job))
          {:error, reason} -> send_error(conn, 409, reason)
        end
      end)
    end)
  end

  get "/api/v1/integrations/gitlab/projects" do
    with_permission(conn, :pipelines_write, fn ->
      conn = fetch_query_params(conn)

      case WallyWest.list_gitlab_projects(conn.query_params) do
        {:ok, payload} -> send_json(conn, 200, payload)
        {:error, reason} -> send_gitlab_error(conn, reason)
      end
    end)
  end

  get "/api/v1/integrations/gitlab/blob" do
    with_permission(conn, :pipelines_write, fn ->
      conn = fetch_query_params(conn)

      case WallyWest.read_gitlab_blob(conn.query_params) do
        {:ok, payload} -> send_json(conn, 200, payload)
        {:error, reason} -> send_gitlab_error(conn, reason)
      end
    end)
  end

  get "/api/v1/integrations/github/repos" do
    with_permission(conn, :pipelines_write, fn ->
      conn = fetch_query_params(conn)

      case WallyWest.list_github_repos(conn.query_params) do
        {:ok, payload} -> send_json(conn, 200, payload)
        {:error, reason} -> send_github_error(conn, reason)
      end
    end)
  end

  get "/api/v1/integrations/github/file" do
    with_permission(conn, :pipelines_write, fn ->
      conn = fetch_query_params(conn)

      case WallyWest.read_github_file(conn.query_params) do
        {:ok, payload} -> send_json(conn, 200, payload)
        {:error, reason} -> send_github_error(conn, reason)
      end
    end)
  end

  get "/api/v1/integrations/iam" do
    with_iam_or_vault_manage(conn, fn _ctx ->
      send_json_no_store(conn, 200, WallyWest.get_iam_integration())
    end)
  end

  put "/api/v1/integrations/iam" do
    with_iam_or_vault_manage(conn, fn ctx ->
      case WallyWest.put_iam_integration(map_body(conn), WallyWest.Audit.actor_from_ctx(ctx)) do
        {:ok, meta} -> send_json_no_store(conn, 200, meta)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  delete "/api/v1/integrations/iam" do
    with_iam_or_vault_manage(conn, fn ctx ->
      case WallyWest.delete_iam_integration(WallyWest.Audit.actor_from_ctx(ctx)) do
        {:ok, meta} -> send_json_no_store(conn, 200, meta)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  post "/api/v1/integrations/iam/test" do
    with_iam_or_vault_manage(conn, fn _ctx ->
      case WallyWest.test_iam_integration(map_body(conn)) do
        {:ok, report} -> send_json_no_store(conn, 200, report)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  get "/api/v1/system/ui" do
    with_iam_or_vault_manage(conn, fn ctx ->
      send_json_no_store(
        conn,
        200,
        WallyWest.get_system_ui(ctx: ctx, base_url: request_base_url(conn))
      )
    end)
  end

  put "/api/v1/system/ui" do
    with_iam_or_vault_manage(conn, fn ctx ->
      case WallyWest.put_system_ui(
             map_body(conn),
             [ctx: ctx, base_url: request_base_url(conn)],
             WallyWest.Audit.actor_from_ctx(ctx)
           ) do
        {:ok, payload} ->
          send_json_no_store(conn, 200, payload)

        {:error, :frontend_mode_locked_by_env} ->
          send_error(conn, 409, :frontend_mode_locked_by_env)

        {:error, :ui_disable_lockout_risk} ->
          send_error(conn, 409, :ui_disable_lockout_risk)

        {:error, reason} ->
          send_error(conn, 422, reason)
      end
    end)
  end

  get "/api/v1/system/storage" do
    with_iam_or_vault_manage(conn, fn _ctx ->
      send_json_no_store(conn, 200, WallyWest.get_system_storage())
    end)
  end

  put "/api/v1/system/storage" do
    with_iam_or_vault_manage(conn, fn ctx ->
      case WallyWest.put_system_storage(
             map_body(conn),
             [],
             WallyWest.Audit.actor_from_ctx(ctx)
           ) do
        {:ok, payload} ->
          send_json_no_store(conn, 200, payload)

        {:error, :storage_mode_locked_by_env} ->
          send_error(conn, 409, :storage_mode_locked_by_env)

        {:error, reason} ->
          send_error(conn, 422, reason)
      end
    end)
  end

  post "/api/v1/system/storage/compact" do
    with_iam_or_vault_manage(conn, fn ctx ->
      {:ok, payload} =
        WallyWest.compact_system_storage([], WallyWest.Audit.actor_from_ctx(ctx))

      send_json_no_store(conn, 200, payload)
    end)
  end

  post "/api/v1/system/storage/migrate" do
    with_iam_or_vault_manage(conn, fn ctx ->
      case parse_storage_migrate_opts(map_body(conn)) do
        {:ok, opts} ->
          actor = WallyWest.Audit.actor_from_ctx(ctx)

          case WallyWest.migrate_storage(opts, actor) do
            {:ok, report} ->
              send_json_no_store(conn, 200, report)

            {:error, reason} when is_atom(reason) ->
              send_error(conn, 422, reason)

            {:error, detail} ->
              send_json_no_store(conn, 422, %{
                "error" => "STORAGE_MIGRATION_FAILED",
                "detail" => format_migration_error(detail)
              })
          end

        {:error, reason} ->
          send_error(conn, 422, reason)
      end
    end)
  end

  post "/api/v1/system/backup" do
    with_iam_or_vault_manage(conn, fn ctx ->
      conn = fetch_query_params(conn)
      actor = WallyWest.Audit.actor_from_ctx(ctx)

      if conn.query_params["download"] in ["true", "1"] do
        send_system_backup_download(conn, actor)
      else
        case WallyWest.create_system_backup(nil, actor) do
          {:ok, meta} -> send_json_no_store(conn, 200, meta)
          {:error, reason} -> send_error(conn, 500, reason)
        end
      end
    end)
  end

  post "/api/v1/system/vault/rekey" do
    with_permission(conn, :vault_manage, fn ctx ->
      case WallyWest.rekey_vault(WallyWest.Audit.actor_from_ctx(ctx)) do
        {:ok, report} -> send_json_no_store(conn, 200, report)
        {:error, :master_key_not_configured} -> send_error(conn, 409, :master_key_not_configured)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  # --- Runners Data Plane (RunnerBearerAuth wally_rnr_* & Bootstrap Enroll) ---

  post "/api/v1/runners/enroll" do
    provided =
      case bearer_token(req_header(conn, "authorization")) do
        {:ok, t} -> t
        :error -> ""
      end

    case WallyWest.Runners.verify_bootstrap_token(provided) do
      :ok ->
        case WallyWest.enroll_runner(map_body(conn), base_url: request_base_url(conn)) do
          {:ok, payload} -> send_json_no_store(conn, 201, payload)
          {:error, reason} -> send_error(conn, 422, reason)
        end

      {:error, :runner_bootstrap_disabled} ->
        send_error(conn, 403, :runner_bootstrap_disabled)

      {:error, :runner_bootstrap_unauthorized} ->
        send_error(conn, 401, :runner_bootstrap_unauthorized)
    end
  end

  post "/api/v1/runners/deregister" do
    with_runner_auth(conn, fn runner ->
      case WallyWest.deregister_runner(runner.id) do
        {:ok, payload} -> send_json_no_store(conn, 200, payload)
        {:error, :runner_not_found} -> send_error(conn, 404, :runner_not_found)
        {:error, :runner_busy} -> send_error(conn, 409, :runner_busy)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  post "/api/v1/runners/heartbeat" do
    with_runner_auth(conn, fn runner ->
      case WallyWest.Runners.record_heartbeat(runner.id, map_body(conn)) do
        {:ok, payload} ->
          send_json_no_store(conn, 200, payload)

        {:error, :runner_unauthorized} ->
          send_error(conn, 401, :runner_unauthorized)

        {:error, reason} ->
          send_error(conn, 422, reason)
      end
    end)
  end

  get "/api/v1/runners/stream" do
    with_runner_auth(conn, fn runner ->
      base_url = request_base_url(conn)

      claim_fn = fn r_id, slot_idx, _payload ->
        claim_runner_job_loop(r_id, slot_idx, 0, base_url)
      end

      ws_state = %{
        runner_id: runner.id,
        runner_name: runner.name,
        tags: runner.tags,
        claim_fn: claim_fn
      }

      Plug.Conn.upgrade_adapter(
        conn,
        :websocket,
        {WallyWest.RunnerSocket, ws_state, [timeout: 60_000, max_frame_size: 262_144]}
      )
    end)
  end

  post "/api/v1/runners/claim" do
    with_runner_auth(conn, fn runner ->
      body = map_body(conn)
      base_url = request_base_url(conn)

      with {:ok, wait_ms} <- parse_claim_wait_ms(body),
           {:ok, slot_index} <- parse_claim_slot_index(body),
           :ok <- validate_claim_free_slots(body),
           {:ok, _} <- WallyWest.Runners.touch_activity(runner.id, body) do
        case claim_runner_job_loop(runner.id, slot_index, wait_ms, base_url) do
          {:ok, bundle} ->
            send_json_no_store(conn, 200, bundle)

          :empty ->
            conn
            |> put_security_headers()
            |> put_resp_header("cache-control", "no-store")
            |> send_resp(204, "")

          {:error, :runner_unauthorized} ->
            send_error(conn, 401, :runner_unauthorized)
        end
      else
        {:error, :runner_unauthorized} ->
          send_error(conn, 401, :runner_unauthorized)

        {:error, reason} ->
          send_error(conn, 422, reason)
      end
    end)
  end

  post "/api/v1/runners/leases/:lease_id/log" do
    with_runner_auth(conn, fn runner ->
      body = map_body(conn)
      epoch = body["lease_epoch"]
      chunk = body["chunk"]

      if is_integer(epoch) and epoch >= 1 and is_binary(chunk) do
        case WallyWest.Queue.append_lease_log(lease_id, runner.id, epoch, chunk) do
          {:ok, job} ->
            send_json_no_store(conn, 200, %{
              "status" => "ok",
              "log_bytes" => byte_size(job.log || "")
            })

          {:error, :lease_not_found} ->
            send_error(conn, 404, :lease_not_found)

          {:error, :runner_unauthorized} ->
            send_error(conn, 401, :runner_unauthorized)

          {:error, :stale_lease} ->
            send_error(conn, 409, :stale_lease)
        end
      else
        send_error(conn, 422, :unprocessable)
      end
    end)
  end

  post "/api/v1/runners/leases/:lease_id/artifacts/presign" do
    with_verified_runner_lease(conn, lease_id, fn _runner, job, body ->
      handle_lease_artifact_presign(conn, job, body)
    end)
  end

  post "/api/v1/runners/leases/:lease_id/artifacts/commit" do
    with_verified_runner_lease(conn, lease_id, fn _runner, job, body ->
      handle_lease_artifact_commit(conn, job, body)
    end)
  end

  put "/api/v1/runners/leases/:lease_id/artifacts/:filename" do
    with_runner_auth(conn, fn runner ->
      handle_lease_artifact_upload(conn, runner, lease_id, filename)
    end)
  end

  post "/api/v1/runners/leases/:lease_id/upstream-artifacts/presign" do
    with_verified_runner_lease(conn, lease_id, fn _runner, job, body ->
      handle_lease_upstream_artifact_presign(conn, job, body)
    end)
  end

  get "/api/v1/runners/leases/:lease_id/upstream-artifacts/:step_key/:filename" do
    with_runner_auth(conn, fn runner ->
      case parse_optional_lease_epoch(conn) do
        :invalid ->
          send_error(conn, 422, :unprocessable)

        epoch_or_nil ->
          case WallyWest.Queue.verify_lease(lease_id, runner.id, epoch_or_nil) do
            {:ok, job} ->
              send_upstream_artifact(conn, job.trigger_id, step_key, filename)

            {:error, :lease_not_found} ->
              send_error(conn, 404, :lease_not_found)

            {:error, :runner_unauthorized} ->
              send_error(conn, 401, :runner_unauthorized)

            {:error, :stale_lease} ->
              send_error(conn, 409, :stale_lease)
          end
      end
    end)
  end

  post "/api/v1/runners/leases/:lease_id/cache/presign" do
    with_verified_runner_lease(conn, lease_id, fn _runner, job, body ->
      handle_lease_cache_presign(conn, job, body)
    end)
  end

  post "/api/v1/runners/leases/:lease_id/cache/commit" do
    with_verified_runner_lease(conn, lease_id, fn _runner, job, body ->
      handle_lease_cache_commit(conn, job, body)
    end)
  end

  post "/api/v1/runners/leases/:lease_id/finish" do
    with_runner_auth(conn, fn runner ->
      body = map_body(conn)
      epoch = body["lease_epoch"]
      status = body["status"]

      with true <- is_integer(epoch) and epoch >= 1,
           true <- status in ["succeeded", "failed", "cancelled"],
           {:ok, base_outcome} <- build_lease_finish_outcome(body, status) do
        base_outcome = redact_lease_outcome_outputs(lease_id, runner.id, epoch, base_outcome)

        outcome =
          maybe_ingest_remote_dynamic_children(
            lease_id,
            runner.id,
            epoch,
            base_outcome,
            body["dynamic_child_json"]
          )

        case WallyWest.Queue.finish_lease(lease_id, runner.id, epoch, outcome) do
          {:ok, finished_job} ->
            retried? = WallyWest.Retry.maybe_retry(finished_job.id, outcome)

            if not retried? and Process.whereis(WallyWest.Dispatcher) do
              WallyWest.Dispatcher.step_finished(
                finished_job.pipeline_id,
                finished_job.trigger_id
              )
            end

            secrets = pipeline_secret_values(finished_job.pipeline_id)

            send_json_no_store(
              conn,
              200,
              finished_job |> WallyWest.Events.job_summary() |> redact_job_view_outputs(secrets)
            )

          {:error, :lease_not_found} ->
            send_error(conn, 404, :lease_not_found)

          {:error, :runner_unauthorized} ->
            send_error(conn, 401, :runner_unauthorized)

          {:error, :stale_lease} ->
            send_error(conn, 409, :stale_lease)
        end
      else
        _ ->
          send_error(conn, 422, :unprocessable)
      end
    end)
  end

  # --- Runners Control Plane (Admin / Read Fleet API) ---

  get "/api/v1/runners/autoscaler/demand" do
    with_autoscaler_demand_auth(conn, fn ->
      buckets = safe_queued_demand_by_tags()
      total = compute_demand_total(buckets)
      driver = Atom.to_string(safe_storage_driver_atom())

      send_json_no_store(conn, 200, %{
        "total_queued" => total,
        "buckets" => sanitize_demand_buckets_for_json(buckets),
        "storage_driver" => driver
      })
    end)
  end

  get "/api/v1/runners" do
    with_permission(conn, :read, fn _ctx ->
      send_json_no_store(conn, 200, %{"data" => WallyWest.list_runners()})
    end)
  end

  post "/api/v1/runners" do
    with_iam_or_vault_manage(conn, fn ctx ->
      case WallyWest.register_runner(
             map_body(conn),
             [base_url: request_base_url(conn)],
             WallyWest.Audit.actor_from_ctx(ctx)
           ) do
        {:ok, payload} ->
          send_json_no_store(conn, 201, payload)

        {:error, reason} ->
          send_error(conn, 422, reason)
      end
    end)
  end

  get "/api/v1/runners/:id" do
    with_permission(conn, :read, fn _ctx ->
      case WallyWest.get_runner(id) do
        nil -> send_error(conn, 404, :runner_not_found)
        runner -> send_json_no_store(conn, 200, runner)
      end
    end)
  end

  patch "/api/v1/runners/:id" do
    with_iam_or_vault_manage(conn, fn ctx ->
      case WallyWest.update_runner(
             id,
             map_body(conn),
             WallyWest.Audit.actor_from_ctx(ctx)
           ) do
        {:ok, runner} ->
          send_json_no_store(conn, 200, runner)

        {:error, :runner_not_found} ->
          send_error(conn, 404, :runner_not_found)

        {:error, reason} ->
          send_error(conn, 422, reason)
      end
    end)
  end

  delete "/api/v1/runners/:id" do
    with_iam_or_vault_manage(conn, fn ctx ->
      case WallyWest.delete_runner(id, WallyWest.Audit.actor_from_ctx(ctx)) do
        {:ok, payload} ->
          send_json_no_store(conn, 200, payload)

        {:error, :runner_not_found} ->
          send_error(conn, 404, :runner_not_found)

        {:error, :runner_busy} ->
          send_error(conn, 409, :runner_busy)

        {:error, :cannot_delete_embedded} ->
          send_error(conn, 422, :unprocessable)

        {:error, reason} ->
          send_error(conn, 422, reason)
      end
    end)
  end

  get "/api/v1/integrations" do
    with_permission(conn, :vault_manage, fn ->
      send_json(conn, 200, WallyWest.list_integrations())
    end)
  end

  put "/api/v1/integrations/:provider" do
    with_permission(conn, :vault_manage, fn ctx ->
      case WallyWest.put_integration(
             provider,
             map_body(conn),
             WallyWest.Audit.actor_from_ctx(ctx)
           ) do
        {:ok, meta} -> send_json(conn, 200, meta)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  delete "/api/v1/integrations/:provider" do
    with_permission(conn, :vault_manage, fn ctx ->
      case WallyWest.delete_integration(provider, WallyWest.Audit.actor_from_ctx(ctx)) do
        {:ok, meta} -> send_json(conn, 200, meta)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  post "/api/v1/integrations/:provider/test" do
    with_permission(conn, :vault_manage, fn ->
      case WallyWest.test_integration(provider, map_body(conn)) do
        {:ok, payload} -> send_json(conn, 200, payload)
        {:conn_failed, payload} -> send_json(conn, 422, payload)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  get "/api/v1/secrets" do
    with_permission(conn, :vault_manage, fn ->
      send_json(conn, 200, %{data: WallyWest.list_secrets()})
    end)
  end

  post "/api/v1/secrets" do
    with_permission(conn, :vault_manage, fn ctx ->
      body = map_body(conn)
      attrs = Map.take(body, ["pipelines", "branches", "type", "known_hosts"])

      case WallyWest.put_secret(
             body["name"],
             body["value"],
             attrs,
             WallyWest.Audit.actor_from_ctx(ctx)
           ) do
        {:ok, meta} -> send_json(conn, 200, meta)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  put "/api/v1/secrets/:name" do
    with_permission(conn, :vault_manage, fn ctx ->
      body = map_body(conn)
      attrs = Map.take(body, ["pipelines", "branches", "type", "known_hosts"])

      case WallyWest.put_secret(name, body["value"], attrs, WallyWest.Audit.actor_from_ctx(ctx)) do
        {:ok, meta} -> send_json(conn, 200, meta)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  delete "/api/v1/secrets/:name" do
    with_permission(conn, :vault_manage, fn ctx ->
      case WallyWest.delete_secret(name, WallyWest.Audit.actor_from_ctx(ctx)) do
        {:ok, payload} -> send_json(conn, 200, payload)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  get "/api/v1/notifications" do
    with_permission(conn, :vault_manage, fn ->
      send_json(conn, 200, WallyWest.get_notifications())
    end)
  end

  put "/api/v1/notifications" do
    with_permission(conn, :vault_manage, fn ctx ->
      case WallyWest.put_notifications(map_body(conn), WallyWest.Audit.actor_from_ctx(ctx)) do
        {:ok, meta} -> send_json(conn, 200, meta)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  delete "/api/v1/notifications" do
    with_permission(conn, :vault_manage, fn ctx ->
      case WallyWest.delete_notifications(WallyWest.Audit.actor_from_ctx(ctx)) do
        {:ok, meta} -> send_json(conn, 200, meta)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  post "/api/v1/notifications/test" do
    with_permission(conn, :vault_manage, fn ->
      case WallyWest.test_notifications() do
        {:ok, payload} -> send_json(conn, 200, payload)
        {:delivery_failed, payload} -> send_json(conn, 422, payload)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    end)
  end

  get "/api/v1/docs" do
    send_docs(conn, &WallyWest.list_docs/1)
  end

  get "/api/v1/docs/:slug" do
    send_docs(conn, &WallyWest.get_doc(slug, &1))
  end

  defp send_docs(conn, fetch) do
    with_permission(conn, :read, fn ->
      conn = fetch_query_params(conn)
      lang = if conn.query_params["lang"] == "en", do: "en", else: "pt-BR"

      case fetch.(lang) do
        {:ok, body} ->
          conn
          |> put_resp_header("content-language", lang)
          |> send_json(200, body)

        {:error, _} ->
          send_error(conn, 404, :not_found)
      end
    end)
  end

  post "/api/v1/webhooks/:provider" do
    if webhook_allowed?(conn, provider) do
      accept_webhook(conn, provider)
    else
      send_error(conn, 401, :invalid_webhook)
    end
  end

  defp accept_webhook(conn, provider) do
    conn = fetch_query_params(conn)
    pipeline_id = blank_param(conn.query_params["pipeline_id"])
    payload = map_body(conn) |> Map.delete("pipeline_id")

    headers = %{
      "x-gitlab-event" => req_header(conn, "x-gitlab-event"),
      "x-github-event" => req_header(conn, "x-github-event"),
      "x-event-key" => req_header(conn, "x-event-key")
    }

    if is_binary(pipeline_id) do
      case WallyWest.ingest_webhook(provider, pipeline_id, payload, headers) do
        {:ok, %{status: "ignored"} = ignored} -> send_json(conn, 202, ignored)
        {:ok, trigger} -> send_json(conn, 201, public_trigger(trigger))
        {:error, :not_found} -> send_error(conn, 404, :not_found)
        {:error, reason} -> send_error(conn, 422, reason)
      end
    else
      case WallyWest.ingest_webhook_by_payload(provider, payload, headers) do
        {:ok, :ignored, ignored} ->
          send_json(conn, 202, ignored)

        {:ok, :triggered, %{triggers: triggers} = summary} ->
          pub_triggers = Enum.map(triggers, &public_trigger/1)
          first = hd(pub_triggers)

          response =
            first
            |> Map.merge(%{
              status: "triggered",
              provider: summary.provider,
              repo: summary.repo,
              matched_pipelines: summary.matched_pipelines,
              triggered_count: length(pub_triggers),
              triggers: pub_triggers,
              data: pub_triggers
            })

          send_json(conn, 201, response)

        {:error, reason} ->
          send_error(conn, 422, reason)
      end
    end
  end

  # --- Plugin SDK v0.8.0 (ADR-119 §5.1) ---

  post "/api/v1/plugin-packages" do
    with_permission(conn, :plugins_install, fn ctx ->
      cond do
        WallyWest.PluginHost.disabled_by_env?() ->
          send_plugin_error(conn, 404, "plugin_not_found", "SDK de plugins desabilitado")

        not WallyWest.PluginHost.install_enabled?() ->
          send_plugin_error(
            conn,
            403,
            "install_disabled_by_operator",
            "instalação de plugins desabilitada por WALLY_PLUGINS_INSTALL_ENABLED=0"
          )

        not valid_gzip_content_type?(conn) ->
          send_plugin_error(conn, 415, "bad_request", "Content-Type deve ser application/gzip")

        true ->
          sha_hdr = req_header(conn, "x-wally-package-sha256") |> String.trim()

          if sha_hdr == "" do
            send_plugin_error(
              conn,
              400,
              "bad_request",
              "cabeçalho X-Wally-Package-Sha256 obrigatório"
            )
          else
            conn = fetch_query_params(conn)
            force_downgrade? = conn.query_params["force_downgrade"] in ["1", "true"]
            claimed_actor = blank_param(req_header(conn, "x-wally-actor"))
            sig_hdr = blank_param(req_header(conn, "x-wally-package-signature"))
            kid_hdr = blank_param(req_header(conn, "x-wally-package-key-id"))

            case read_plugin_package_body(conn) do
              {:ok, tgz_bytes, conn} ->
                case WallyWest.PluginHost.install_package(tgz_bytes, sha_hdr, ctx,
                       force_downgrade: force_downgrade?,
                       claimed_actor: claimed_actor,
                       signature: sig_hdr,
                       key_id: kid_hdr,
                       signer_key_id: kid_hdr
                     ) do
                  {:ok, status, summary} ->
                    send_json_no_store(conn, status, summary)

                  {:error, status, code, msg, details} ->
                    extra = if details != [], do: %{"details" => details}, else: %{}
                    send_plugin_error(conn, status, to_string(code), msg, extra)
                end

              {:error, :package_too_large} ->
                send_plugin_error(conn, 413, "package_too_large", "pacote .tgz excede 5 MiB")

              {:error, :timeout} ->
                send_plugin_error(conn, 408, "bad_request", "timeout ao ler pacote .tgz")

              {:error, _} ->
                send_plugin_error(conn, 400, "invalid_package", "falha ao ler corpo do pacote")
            end
          end
      end
    end)
  end

  post "/api/v1/plugin-packages/oci" do
    with_permission(conn, :plugins_install, fn ctx ->
      body = map_body(conn)
      oci_ref = body["oci_ref"] || ""
      force_downgrade? = body["force_downgrade"] == true
      claimed_actor = blank_param(req_header(conn, "x-wally-actor")) || blank_param(body["actor"])

      sig =
        blank_param(body["signature"]) ||
          blank_param(req_header(conn, "x-wally-package-signature"))

      kid =
        blank_param(body["signer_key_id"]) ||
          blank_param(req_header(conn, "x-wally-package-key-id"))

      case WallyWest.PluginHost.install_from_oci(oci_ref, ctx,
             force_downgrade: force_downgrade?,
             claimed_actor: claimed_actor,
             signature: sig,
             key_id: kid,
             signer_key_id: kid
           ) do
        {:ok, status, summary} ->
          send_json_no_store(conn, status, summary)

        {:error, status, code, msg, details} ->
          extra = if details != [], do: %{"details" => details}, else: %{}
          send_plugin_error(conn, status, to_string(code), msg, extra)
      end
    end)
  end

  get "/api/v1/plugin-packages" do
    with_permission(conn, :read, fn ctx ->
      is_admin? = permission_allowed?(ctx, :iam_admin)
      send_json_no_store(conn, 200, %{"data" => WallyWest.PluginHost.list(is_admin?)})
    end)
  end

  get "/api/v1/plugin-packages/catalog" do
    with_permission(conn, :read, fn _ctx ->
      send_json_no_store(conn, 200, %{"data" => WallyWest.PluginHost.list_bundled_catalog()})
    end)
  end

  post "/api/v1/plugin-packages/catalog/:id/install" do
    with_permission(conn, :plugins_install, fn ctx ->
      cond do
        WallyWest.PluginHost.disabled_by_env?() ->
          send_plugin_error(conn, 404, "plugin_not_found", "SDK de plugins desabilitado")

        not WallyWest.PluginHost.install_enabled?() ->
          send_plugin_error(
            conn,
            403,
            "install_disabled_by_operator",
            "instalação de plugins desabilitada por WALLY_PLUGINS_INSTALL_ENABLED=0"
          )

        true ->
          conn = fetch_query_params(conn)
          body = map_body(conn)

          force_downgrade? =
            conn.query_params["force_downgrade"] in ["1", "true"] or
              Map.get(body, "force_downgrade") == true

          claimed_actor = blank_param(req_header(conn, "x-wally-actor"))

          case WallyWest.PluginHost.install_bundled(id, ctx,
                 force_downgrade: force_downgrade?,
                 claimed_actor: claimed_actor
               ) do
            {:ok, status, summary} ->
              send_json_no_store(conn, status, %{"data" => summary})

            {:error, status, code, msg, details} ->
              extra = if details != [], do: %{"details" => details}, else: %{}
              send_plugin_error(conn, status, to_string(code), msg, extra)
          end
      end
    end)
  end

  get "/api/v1/plugin-packages/:id" do
    with_permission(conn, :read, fn ctx ->
      is_admin? = permission_allowed?(ctx, :iam_admin)

      case WallyWest.PluginHost.get(id, is_admin?) do
        {:ok, summary} ->
          send_json_no_store(conn, 200, summary)

        {:error, :plugin_not_found} ->
          send_plugin_error(conn, 404, "plugin_not_found", "plugin não encontrado")
      end
    end)
  end

  post "/api/v1/plugin-packages/:id/enable" do
    with_permission(conn, :iam_admin, fn ctx ->
      actor = plugin_audit_actor(conn, ctx)

      case WallyWest.PluginHost.enable(id, map_body(conn), actor) do
        {:ok, resp} -> send_json_no_store(conn, 200, resp)
        {:error, status, code, msg} -> send_plugin_error(conn, status, to_string(code), msg)
      end
    end)
  end

  post "/api/v1/plugin-packages/:id/disable" do
    with_permission(conn, :iam_admin, fn ctx ->
      actor = plugin_audit_actor(conn, ctx)

      case WallyWest.PluginHost.disable(id, actor) do
        {:ok, resp} -> send_json_no_store(conn, 200, resp)
        {:error, status, code, msg} -> send_plugin_error(conn, status, to_string(code), msg)
      end
    end)
  end

  delete "/api/v1/plugin-packages/:id" do
    with_permission(conn, :iam_admin, fn ctx ->
      actor = plugin_audit_actor(conn, ctx)

      case WallyWest.PluginHost.uninstall(id, actor) do
        :ok -> send_json_no_store(conn, 200, %{"status" => "uninstalled", "id" => id})
        {:error, status, code, msg} -> send_plugin_error(conn, status, to_string(code), msg)
      end
    end)
  end

  post "/api/v1/plugin-packages/:id/credentials/rotate" do
    with_permission(conn, :iam_admin, fn ctx ->
      actor = plugin_audit_actor(conn, ctx)
      kind = Map.get(map_body(conn), "kind")

      case WallyWest.PluginHost.rotate_credential(id, kind, actor) do
        {:ok, resp} -> send_json_no_store(conn, 200, resp)
        {:error, status, code, msg} -> send_plugin_error(conn, status, to_string(code), msg)
      end
    end)
  end

  delete "/api/v1/plugin-packages/:id/credentials/api_key" do
    with_permission(conn, :iam_admin, fn ctx ->
      actor = plugin_audit_actor(conn, ctx)

      case WallyWest.PluginHost.revoke_api_key(id, actor) do
        :ok -> send_json_no_store(conn, 200, %{"status" => "revoked", "id" => id})
        {:error, status, code, msg} -> send_plugin_error(conn, status, to_string(code), msg)
      end
    end)
  end

  get "/api/v1/plugin-packages/:id/deliveries" do
    with_permission(conn, :iam_admin, fn _ctx ->
      case WallyWest.PluginHost.get_record(id) do
        {:ok, _} ->
          send_json_no_store(conn, 200, %{"data" => WallyWest.PluginEvents.list_deliveries(id)})

        :error ->
          send_plugin_error(conn, 404, "plugin_not_found", "plugin não encontrado")
      end
    end)
  end

  post "/api/v1/plugin-sts/rotate" do
    with_permission(conn, :iam_admin, fn ctx ->
      actor = plugin_audit_actor(conn, ctx)
      revoke_prev? = Map.get(map_body(conn), "revoke_previous") == true

      {:ok, res} = WallyWest.PluginHost.rotate_sts([revoke_previous: revoke_prev?], actor)
      send_json_no_store(conn, 200, res)
    end)
  end

  get "/api/v1/plugin-registry" do
    with_permission(conn, :read, fn _ctx ->
      send_json_no_store(conn, 200, WallyWest.PluginHost.registry())
    end)
  end

  # JWKS MUST ser casada ANTES da rota genérica /api/v1/x/:id/*path (§5.1)
  get "/api/v1/x/.well-known/jwks.json" do
    ip_str = conn.remote_ip |> :inet.ntoa() |> List.to_string()

    if WallyWest.PluginHost.allow_rate?({:jwks_ip, ip_str}, 60, 60) do
      conn
      |> put_security_headers()
      |> put_resp_header("cache-control", "public, max-age=300")
      |> put_resp_content_type("application/json")
      |> send_resp(200, Jason.encode!(WallyWest.PluginSts.jwks()))
    else
      conn
      |> put_resp_header("retry-after", "60")
      |> send_plugin_error(429, "rate_limited", "limite de requisições ao JWKS excedido")
    end
  end

  match "/api/v1/x/:id/*path" do
    cond do
      conn.method in ["GET", "HEAD"] ->
        with_permission(conn, :read, fn ctx ->
          WallyWest.PluginGateway.forward(conn, ctx, id, path)
        end)

      conn.method in ["POST", "PUT", "PATCH", "DELETE"] ->
        with_operate(conn, fn ctx ->
          WallyWest.PluginGateway.forward(conn, ctx, id, path)
        end)

      true ->
        send_plugin_error(conn, 405, "method_not_allowed", "método HTTP não permitido no gateway")
    end
  end

  get "/plugin-assets/:id/:sha/*path" do
    send_plugin_asset(conn, id, sha, path)
  end

  match "/plugin-assets/:id/:sha/*path" do
    send_plugin_error(
      conn,
      405,
      "method_not_allowed",
      "somente GET/HEAD permitidos em /plugin-assets"
    )
  end

  get "/plugin-host/:id/:sha/shell.html" do
    send_plugin_shell(conn, id, sha)
  end

  get "/sdk/:file" do
    send_sdk_asset(conn, file)
  end

  get "/" do
    send_ui(conn, "index.html")
  end

  get "/app.css" do
    send_ui(conn, "app.css")
  end

  get "/app.js" do
    send_ui(conn, "app.js")
  end

  get "/ui/:file" do
    send_ui_module(conn, file)
  end

  get "/fonts/:file" do
    send_font(conn, file)
  end

  get "/docs/img/:file" do
    send_doc_image(conn, file)
  end

  match _ do
    send_error(conn, 404, :not_found)
  end

  # --- Admin Auth, RBAC & Anti-CSRF ---

  def admin_allowed?(conn), do: admin_check(conn) == :ok

  defp with_permission(conn, permission, fun) when is_function(fun, 0) do
    with_permission(conn, permission, fn _ctx -> fun.() end)
  end

  defp with_permission(conn, permission, fun) when is_function(fun, 1) do
    case resolve_auth_context(conn) do
      {:ok, ctx} ->
        case WallyWest.PluginPlug.enforce(conn, ctx) do
          :ok ->
            if permission_allowed?(ctx, permission) do
              fun.(ctx)
            else
              send_error(conn, 403, :forbidden)
            end

          {:error, status, code, msg} ->
            send_plugin_error(conn, status, code, msg)
        end

      {:error, status, reason} ->
        send_auth_error(conn, status, reason)
    end
  end

  defp with_iam_or_vault_manage(conn, fun) when is_function(fun, 1) do
    case resolve_auth_context(conn) do
      {:ok, ctx} ->
        case WallyWest.PluginPlug.enforce(conn, ctx) do
          :ok ->
            if permission_allowed?(ctx, :vault_manage) or permission_allowed?(ctx, :iam_admin) do
              fun.(ctx)
            else
              send_error(conn, 403, :forbidden)
            end

          {:error, status, code, msg} ->
            send_plugin_error(conn, status, code, msg)
        end

      {:error, status, reason} ->
        send_error(conn, status, reason)
    end
  end

  defp with_operate(conn, fun) when is_function(fun, 1) do
    case resolve_auth_context(conn) do
      {:ok, ctx} ->
        case WallyWest.PluginPlug.enforce(conn, ctx) do
          :ok ->
            if permission_allowed?(ctx, :runs_operate) or WallyWest.Acl.listed_operate_role?(ctx) do
              fun.(ctx)
            else
              send_error(conn, 403, :forbidden)
            end

          {:error, status, code, msg} ->
            send_plugin_error(conn, status, code, msg)
        end

      {:error, status, reason} ->
        send_auth_error(conn, status, reason)
    end
  end

  defp with_pipeline_operate(conn, ctx, pipeline_id, fun) when is_function(fun, 0) do
    case WallyWest.get_pipeline(pipeline_id) do
      nil ->
        send_error(conn, 404, :not_found)

      pipeline ->
        case WallyWest.Acl.authorize_operate(ctx, pipeline) do
          :ok -> fun.()
          {:error, :not_found} -> send_error(conn, 404, :not_found)
          {:error, :forbidden} -> send_error(conn, 403, :forbidden)
        end
    end
  end

  defp with_run_operate(conn, ctx, run_id, fun) when is_function(fun, 0) do
    case WallyWest.get_run(run_id) do
      nil ->
        send_error(conn, 404, :not_found)

      run ->
        with_pipeline_operate(conn, ctx, WallyWest.Acl.pipeline_id_of(run), fun)
    end
  end

  defp with_job_operate(conn, ctx, job_id, fun) when is_function(fun, 0) do
    case WallyWest.get_job(job_id) do
      nil ->
        fun.()

      job ->
        with_pipeline_operate(conn, ctx, WallyWest.Acl.pipeline_id_of(job), fun)
    end
  end

  defp with_readable_job(conn, ctx, job_id, fun) when is_function(fun, 1) do
    case WallyWest.Queue.get_job(job_id) do
      nil ->
        send_error(conn, 404, :not_found)

      job ->
        if readable_pipeline_id?(ctx, WallyWest.Acl.pipeline_id_of(job)) do
          fun.(job)
        else
          send_error(conn, 404, :not_found)
        end
    end
  end

  defp readable_pipeline_id?(ctx, pipeline_id) when is_binary(pipeline_id) do
    case WallyWest.Acl.readable_pipeline(ctx, pipeline_id) do
      {:ok, _} -> true
      _ -> false
    end
  end

  defp readable_pipeline_id?(_ctx, _), do: false

  def can_read?(ctx), do: permission_allowed?(ctx, :read)
  def can_write_pipelines?(ctx), do: permission_allowed?(ctx, :pipelines_write)
  def can_manage_vault?(ctx), do: permission_allowed?(ctx, :vault_manage)

  def can_manage_system?(ctx),
    do: permission_allowed?(ctx, :vault_manage) or permission_allowed?(ctx, :iam_admin)

  def can_operate?(ctx),
    do: permission_allowed?(ctx, :runs_operate) or WallyWest.Acl.listed_operate_role?(ctx)

  def acl_create_forbidden?(ctx, body) when is_map(body) do
    has_non_nil_acl? =
      (Map.has_key?(body, "acl") and not is_nil(body["acl"])) or
        (Map.has_key?(body, :acl) and not is_nil(body[:acl]))

    has_non_nil_acl? and not WallyWest.Acl.bypass?(ctx)
  end

  def acl_update_forbidden?(ctx, body, current) when is_map(body) and is_map(current) do
    has_acl_key? = Map.has_key?(body, "acl") or Map.has_key?(body, :acl)

    if has_acl_key? and not WallyWest.Acl.bypass?(ctx) do
      case WallyWest.Contract.parse_acl_input(body) do
        {:ok, parsed_acl} -> parsed_acl != Map.get(current, :acl)
        {:error, _} -> true
      end
    else
      false
    end
  end

  def acl_update_forbidden?(_, _, _), do: false

  def authorize_upstream_input(ctx, body) when is_map(body) do
    case WallyWest.Contract.parse_pipeline(body) do
      {:error, _} ->
        :ok

      {:ok, parsed} ->
        case WallyWest.Upstream.spec_from_on(parsed.on) do
          nil ->
            :ok

          %{id: ref} ->
            case WallyWest.Upstream.resolve(ref) do
              nil ->
                :ok

              origin ->
                cond do
                  not WallyWest.Acl.can_read?(ctx, origin) ->
                    {:error, 422, :unknown_upstream}

                  not WallyWest.Acl.can_operate?(ctx, origin) ->
                    {:error, 403, :forbidden}

                  true ->
                    :ok
                end
            end
        end
    end
  end

  defp permission_allowed?(%{method: "admin_token"}, _permission), do: true

  defp permission_allowed?(%{method: "local_network"}, :iam_admin), do: false
  defp permission_allowed?(%{method: "local_network"}, :plugins_install), do: false
  defp permission_allowed?(%{method: "local_network"}, _permission), do: true

  defp permission_allowed?(%{method: method} = ctx, :plugins_install)
       when method in ["salus_session", "salus_bearer", "oidc_bearer"] do
    roles = extract_roles(ctx)
    Enum.any?(roles, &(&1 in ["iam:admin", "wally:admin", "wally:plugins:install"]))
  end

  defp permission_allowed?(%{method: "salus_session"} = ctx, :iam_admin) do
    roles = extract_roles(ctx)
    "iam:admin" in roles or "wally:admin" in roles
  end

  defp permission_allowed?(%{method: method} = ctx, :iam_admin)
       when method in ["salus_bearer", "oidc_bearer"] do
    "iam:admin" in extract_roles(ctx)
  end

  defp permission_allowed?(%{method: method} = ctx, :token_api)
       when method in ["salus_session", "salus_bearer", "oidc_bearer"] do
    roles = extract_roles(ctx)

    permission_allowed?(ctx, :iam_admin) or
      (method in ["salus_bearer", "oidc_bearer"] and "wally:api" in roles and
         "wally:viewer" not in roles and "wally:operator" not in roles)
  end

  defp permission_allowed?(%{method: method} = ctx, :vault_manage)
       when method in ["salus_session", "salus_bearer", "oidc_bearer"] do
    roles = extract_roles(ctx)

    # v0.8.0 hotfix RBAC: `wally:api` sozinho NAO concede vault_manage.
    Enum.any?(roles, &(&1 in ["iam:admin", "wally:admin", "wally:vault:manage"]))
  end

  defp permission_allowed?(%{method: method} = ctx, :pipelines_write)
       when method in ["salus_session", "salus_bearer", "oidc_bearer"] do
    roles = extract_roles(ctx)

    # v0.8.0 hotfix RBAC: `wally:api` sozinho NAO concede pipelines_write.
    Enum.any?(roles, &(&1 in ["iam:admin", "wally:admin", "wally:pipelines:write"]))
  end

  defp permission_allowed?(%{method: method} = ctx, :runs_operate)
       when method in ["salus_session", "salus_bearer", "oidc_bearer"] do
    roles = extract_roles(ctx)

    # v0.8.0 hotfix RBAC: `wally:api` sozinho NAO concede runs_operate.
    Enum.any?(
      roles,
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

  defp permission_allowed?(%{method: "salus_session"} = ctx, :read) do
    roles = extract_roles(ctx)
    Enum.any?(roles, &(String.starts_with?(&1, "wally:") or String.starts_with?(&1, "iam:")))
  end

  defp permission_allowed?(%{method: method} = ctx, :read)
       when method in ["salus_bearer", "oidc_bearer"] do
    roles = extract_roles(ctx)

    # v0.8.0 hotfix RBAC: bearer sem papeis e fail-closed (antes `roles == []` lia tudo).
    Enum.any?(roles, &(String.starts_with?(&1, "wally:") or String.starts_with?(&1, "iam:")))
  end

  defp permission_allowed?(%{method: "plugin_key"} = ctx, :read) do
    perms = Map.get(ctx, :obo_perms) || get_in(ctx, [:principal, "perms"]) || []

    Enum.any?(
      perms,
      &(&1 in [
          "pipelines:read",
          "runs:read",
          "runs:logs:read",
          "runs:artifacts:read",
          "runners:read",
          "events:read"
        ])
    )
  end

  defp permission_allowed?(%{method: method} = ctx, :runners_read)
       when method in ["salus_session", "salus_bearer", "oidc_bearer"] do
    permission_allowed?(ctx, :read)
  end

  defp permission_allowed?(%{method: "plugin_key"} = ctx, :runners_read) do
    perms = Map.get(ctx, :obo_perms) || get_in(ctx, [:principal, "perms"]) || []
    "runners:read" in perms
  end

  defp permission_allowed?(%{method: "plugin_key"} = ctx, :runs_operate) do
    perms = Map.get(ctx, :obo_perms) || get_in(ctx, [:principal, "perms"]) || []
    is_map(Map.get(ctx, :obo_snapshot)) and "runs:trigger" in perms
  end

  defp permission_allowed?(_ctx, _permission), do: false

  defp extract_roles(%{principal: %{"direct_roles" => roles}}) when is_list(roles) do
    Enum.map(roles, &to_string/1)
  end

  defp extract_roles(_), do: []

  defp evaluate_token_route_caller(conn, missing_both_creds?) do
    case resolve_auth_context(conn) do
      {:ok, %{method: m} = ctx} when m in ["salus_session", "salus_bearer", "oidc_bearer"] ->
        if permission_allowed?(ctx, :iam_admin) do
          {:ok, missing_both_creds?}
        else
          {:error, :forbidden}
        end

      {:ok, %{method: "admin_token"}} ->
        {:ok, missing_both_creds?}

      _ ->
        {:ok, false}
    end
  end

  defp salus_users_opts(conn, ctx) do
    tenant_id =
      case ctx.principal do
        %{"tenant_id" => tid} when is_binary(tid) -> tid
        _ -> nil
      end

    bearer =
      case bearer_token(req_header(conn, "authorization")) do
        {:ok, t} -> t
        :error -> nil
      end

    [
      raw_sid: extract_session_cookie(conn),
      tenant_id: tenant_id,
      auth_method: ctx.method,
      bearer_token: bearer
    ]
  end

  defp handle_salus_users_result(conn, result) do
    case result do
      {:ok, status, payload} when status in [200, 201] ->
        send_json_no_store(conn, status, payload)

      {:error, :invalid_principal_id} ->
        send_error(conn, 400, :invalid_principal_id)

      {:error, :salus_not_configured} ->
        send_error(conn, 503, :salus_not_configured)

      {:error, :client_credentials_required} ->
        send_error(conn, 401, :client_credentials_required)

      {:error, {:salus_http, 400, resp}} ->
        send_upstream_error(conn, 400, resp, "VALIDATION_ERROR")

      {:error, {:salus_http, 401, _resp}} ->
        send_error(conn, 401, :unauthorized)

      {:error, {:salus_http, 403, _resp}} ->
        send_error(conn, 403, :forbidden)

      {:error, {:salus_http, 404, _resp}} ->
        send_error(conn, 404, :not_found)

      {:error, {:salus_http, 409, resp}} ->
        send_upstream_error(conn, 409, resp, WallyWest.Contract.error_code(:conflict))

      {:error, {:salus_http, 422, resp}} ->
        send_upstream_error(conn, 422, resp, WallyWest.Contract.error_code(:unprocessable))

      {:error, {:salus_http, _status, _resp}} ->
        send_error(conn, 502, :salus_upstream_error)

      {:error, {:salus_unreachable, _reason}} ->
        send_error(conn, 503, :salus_unreachable)
    end
  end

  defp send_upstream_error(conn, status, resp, fallback_code) do
    code =
      case is_map(resp) && blank_param(resp["error"]) do
        c when is_binary(c) -> c
        _ -> fallback_code
      end

    msg = is_map(resp) && blank_param(resp["message"])

    payload =
      if is_binary(msg) do
        %{error: code, message: msg}
      else
        %{error: code}
      end

    send_json_no_store(conn, status, payload)
  end

  defp admin_check(conn) do
    case resolve_auth_context(conn) do
      {:ok, _ctx} -> :ok
      {:error, status, reason} -> {:error, status, reason}
    end
  end

  defp resolve_auth_context(conn) do
    admin_token = blank_env("WALLY_ADMIN_TOKEN")
    iam_cfg = WallyWest.Auth.Provider.active_config()
    auth_header = req_header(conn, "authorization")

    case bearer_token(auth_header) do
      {:ok, provided} ->
        cond do
          String.starts_with?(provided, "wally_rnr_") ->
            {:error, 401, :unauthorized}

          WallyWest.Runners.verify_bootstrap_token(provided) == :ok ->
            {:error, 401, :unauthorized}

          is_binary(admin_token) and secure_eq?(provided, admin_token) ->
            {:ok,
             %{
               method: "admin_token",
               principal: %{
                 "email" => "admin@wally.local",
                 "display_name" => "Token Admin Local",
                 "amr" => ["bearer"],
                 "direct_roles" => ["wally:admin"],
                 "transport_pqc_suite" => "local"
               }
             }}

          # E-14: prefixo wally_plg_ resolvido EXCLUSIVAMENTE aqui (0 chamadas ao Salus/OIDC)
          String.starts_with?(provided, "wally_plg_") ->
            resolve_plugin_key_auth(conn, provided)

          iam_cfg.provider == "salus" and iam_cfg.configured? ->
            case verify_salus_bearer_or_phantom(provided) do
              {:ok, principal} -> {:ok, %{method: "salus_bearer", principal: principal}}
              {:error, _} -> {:error, 401, :unauthorized}
            end

          iam_cfg.provider == "oidc" and iam_cfg.configured? ->
            case WallyWest.Auth.Providers.GenericOidc.verify_bearer(provided, iam_cfg) do
              {:ok, principal} -> {:ok, %{method: "oidc_bearer", principal: principal}}
              {:error, _} -> {:error, 401, :unauthorized}
            end

          true ->
            {:error, 401, :unauthorized}
        end

      :error ->
        if cross_site_mutation?(conn) do
          {:error, 403, :forbidden_cross_site}
        else
          resolve_cookie_or_local_context(conn, iam_cfg, admin_token)
        end
    end
  end

  defp resolve_cookie_or_local_context(conn, iam_cfg, admin_token) do
    cookie_sid = if cookie_auth_enabled?(), do: extract_session_cookie(conn), else: nil

    with true <- iam_cfg.provider == "salus" and iam_cfg.configured? and is_binary(cookie_sid),
         {:ok, principal} <- WallyWest.Auth.Salus.verify_phantom_session(cookie_sid) do
      {:ok, %{method: "salus_session", principal: principal}}
    else
      _ ->
        if not iam_cfg.required? and not is_binary(admin_token) and
             local_network_fallback_allowed?(conn) do
          {:ok, %{method: "local_network", principal: nil}}
        else
          {:error, 401, :unauthorized}
        end
    end
  end

  defp local_network_fallback_allowed?(conn) do
    local_or_private_ip?(conn.remote_ip) and
      forwarded_headers_all_private?(conn)
  end

  defp forwarded_headers_all_private?(conn) do
    xff_list = get_req_header(conn, "x-forwarded-for")
    xri_list = get_req_header(conn, "x-real-ip")
    fwd_list = get_req_header(conn, "forwarded")

    xff_ok? =
      Enum.all?(xff_list, fn raw ->
        hops = String.split(raw, ",")
        hops != [] and Enum.all?(hops, &private_ip_hop?/1)
      end)

    xri_ok? = Enum.all?(xri_list, &private_ip_hop?/1)
    fwd_ok? = rfc7239_forwarded_all_private?(fwd_list, xff_list != [] or xri_list != [])

    xff_ok? and xri_ok? and fwd_ok?
  end

  defp rfc7239_forwarded_all_private?([], _has_other_ip_header?), do: true

  defp rfc7239_forwarded_all_private?(fwd_list, has_other_ip_header?) when is_list(fwd_list) do
    parsed =
      Enum.reduce_while(fwd_list, {:ok, 0}, fn raw, {:ok, for_count} ->
        trimmed = String.trim(raw)

        if trimmed == "" do
          {:halt, :error}
        else
          elements = String.split(trimmed, ",")

          case check_rfc7239_elements(elements, for_count) do
            {:ok, next_count} -> {:cont, {:ok, next_count}}
            :error -> {:halt, :error}
          end
        end
      end)

    case parsed do
      {:ok, total_for} -> total_for > 0 or has_other_ip_header?
      :error -> false
    end
  end

  defp check_rfc7239_elements(elements, initial_count) do
    Enum.reduce_while(elements, {:ok, initial_count}, fn elem_raw, {:ok, acc_count} ->
      elem_trimmed = String.trim(elem_raw)

      if elem_trimmed == "" do
        {:halt, :error}
      else
        pairs = String.split(elem_trimmed, ";")

        case check_rfc7239_pairs(pairs, acc_count) do
          {:ok, next_count} -> {:cont, {:ok, next_count}}
          :error -> {:halt, :error}
        end
      end
    end)
  end

  defp check_rfc7239_pairs(pairs, initial_count) do
    Enum.reduce_while(pairs, {:ok, initial_count}, fn pair_raw, {:ok, acc_count} ->
      case String.split(String.trim(pair_raw), "=", parts: 2) do
        [raw_key, raw_val] ->
          key = raw_key |> String.trim() |> String.downcase()

          cond do
            not Regex.match?(~r/\A[a-z0-9!#$%&'*+.^_`|~-]+\z/, key) ->
              {:halt, :error}

            key == "for" ->
              if rfc7239_for_private?(raw_val) do
                {:cont, {:ok, acc_count + 1}}
              else
                {:halt, :error}
              end

            String.trim(raw_val) == "" ->
              {:halt, :error}

            true ->
              {:cont, {:ok, acc_count}}
          end

        _ ->
          {:halt, :error}
      end
    end)
  end

  defp rfc7239_for_private?(raw_val) when is_binary(raw_val) do
    with {:ok, unquoted} <- unquote_rfc7239_value(String.trim(raw_val)),
         {:ok, ip_str} <- strip_rfc7239_node_port(unquoted),
         {:ok, ip_tuple} <- :inet.parse_strict_address(String.to_charlist(ip_str)) do
      local_or_private_ip?(ip_tuple)
    else
      _ -> false
    end
  end

  defp unquote_rfc7239_value(val) when is_binary(val) do
    cond do
      val == "" ->
        :error

      String.starts_with?(val, "\"") ->
        if byte_size(val) >= 2 and String.ends_with?(val, "\"") do
          inner = binary_part(val, 1, byte_size(val) - 2)
          if inner == "" or String.contains?(inner, ["\"", "\\"]), do: :error, else: {:ok, inner}
        else
          :error
        end

      String.contains?(val, ["\"", "\\"]) ->
        :error

      true ->
        {:ok, val}
    end
  end

  defp strip_rfc7239_node_port(node) when is_binary(node) do
    cond do
      String.starts_with?(node, "[") ->
        case Regex.run(~r/\A\[([^\[\]]+)\](?::(\d{1,5}))?\z/, node) do
          [_, ipv6] ->
            if String.contains?(ipv6, ":"), do: {:ok, ipv6}, else: :error

          [_, ipv6, port_str] ->
            if String.contains?(ipv6, ":") and valid_port_str?(port_str),
              do: {:ok, ipv6},
              else: :error

          _ ->
            :error
        end

      true ->
        case String.split(node, ":") do
          [ipv4] ->
            {:ok, ipv4}

          [ipv4, port_str] ->
            if String.contains?(ipv4, ".") and valid_port_str?(port_str),
              do: {:ok, ipv4},
              else: :error

          _ ->
            {:ok, node}
        end
    end
  end

  defp valid_port_str?(port_str) when is_binary(port_str) do
    case Integer.parse(port_str) do
      {port, ""} when port >= 1 and port <= 65_535 -> true
      _ -> false
    end
  end

  defp private_ip_hop?(raw) when is_binary(raw) do
    trimmed = String.trim(raw)

    unbracketed =
      if String.starts_with?(trimmed, "[") and String.ends_with?(trimmed, "]") do
        trimmed |> String.trim_leading("[") |> String.trim_trailing("]")
      else
        trimmed
      end

    if unbracketed == "" do
      false
    else
      case :inet.parse_strict_address(String.to_charlist(unbracketed)) do
        {:ok, ip_tuple} -> local_or_private_ip?(ip_tuple)
        {:error, _} -> false
      end
    end
  end

  defp cookie_auth_enabled? do
    WallyWest.SystemUi.cookie_auth_enabled?()
  end

  defp request_base_url(conn) do
    scheme = if https_request?(conn), do: "https", else: "http"
    host = effective_request_host(conn)
    if host == "", do: "http://127.0.0.1:8390", else: "#{scheme}://#{host}"
  end

  defp send_runner_install_script(conn) do
    ip_str = conn.remote_ip |> :inet.ntoa() |> List.to_string()

    if WallyWest.PluginHost.allow_rate?({:runner_script_ip, ip_str}, 60, 60) do
      script = WallyWest.RunnerInstaller.render_script(request_base_url(conn))

      conn
      |> put_security_headers()
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("content-disposition", ~s(inline; filename="install-runner.sh"))
      |> put_resp_content_type("text/plain")
      |> send_resp(200, script)
    else
      conn
      |> put_resp_header("retry-after", "60")
      |> send_error(429, :rate_limited)
    end
  end

  defp metrics_allowed?(conn) do
    case blank_env("WALLY_METRICS_TOKEN") do
      nil ->
        true

      metrics_token ->
        case bearer_token(req_header(conn, "authorization")) do
          {:ok, provided} ->
            secure_eq?(provided, metrics_token) or explicit_read_auth?(conn)

          :error ->
            explicit_read_auth?(conn)
        end
    end
  end

  defp explicit_read_auth?(conn) do
    case resolve_auth_context(conn) do
      {:ok, %{method: method} = ctx} when method != "local_network" ->
        permission_allowed?(ctx, :read)

      _ ->
        false
    end
  end

  defp head_plug(conn, _opts) do
    if conn.method == "HEAD" and conn.request_path != "/api/v1/events" and
         conn.path_info != ["api", "v1", "events"] do
      Plug.Head.call(conn, [])
    else
      conn
    end
  end

  defp cors_plug(conn, _opts) do
    allowed = cors_allowed_origins()

    if allowed == [] do
      conn
    else
      req_origin = conn |> req_header("origin") |> String.trim()

      matched_origin =
        if req_origin != "" and
             Enum.any?(allowed, &(String.downcase(&1) == String.downcase(req_origin))) do
          req_origin
        else
          nil
        end

      conn =
        if is_binary(matched_origin) do
          put_cors_headers(conn, matched_origin)
        else
          conn
        end

      if conn.method == "OPTIONS" and cors_preflight_path?(conn.request_path) do
        conn =
          if is_nil(matched_origin) do
            put_resp_header(conn, "vary", "origin")
          else
            conn
          end

        conn
        |> put_security_headers()
        |> send_resp(204, "")
        |> halt()
      else
        conn
      end
    end
  end

  defp cors_allowed_origins do
    case blank_env("WALLY_CORS_ORIGINS") do
      nil ->
        []

      raw ->
        raw
        |> String.split(",")
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == ""))
    end
  end

  defp cors_preflight_path?(path) when is_binary(path) do
    path in ["/health", "/ready", "/schema/wally.schema.json", "/metrics", "/api"] or
      String.starts_with?(path, "/api/")
  end

  defp cors_preflight_path?(_), do: false

  defp put_cors_headers(conn, origin) do
    conn
    |> put_resp_header("access-control-allow-origin", origin)
    |> put_resp_header("vary", "origin")
    |> put_resp_header("access-control-allow-methods", "GET, POST, PUT, PATCH, DELETE, OPTIONS")
    |> put_resp_header(
      "access-control-allow-headers",
      "authorization, content-type, x-wally-lease-epoch, x-wally-sha256"
    )
    |> put_resp_header("access-control-max-age", "600")
  end

  defp verify_salus_bearer_or_phantom(provided) do
    case WallyWest.Auth.Salus.verify_bearer_token(provided) do
      {:ok, claims} ->
        {:ok, claims_to_principal(claims)}

      {:error, :invalid_token_format} ->
        WallyWest.Auth.Salus.verify_phantom_session(provided)

      {:error, reason} ->
        {:error, reason}
    end
  end

  # v0.8.0 hotfix RBAC: `scope` so vira papel via allowlist de scopes conhecidos
  # (wally:* e iam:*). Scope desconhecido (ex.: `foo:admin`) nunca concede nada.
  @scope_role_allowlist ~w(
    wally:api wally:viewer wally:operator wally:release wally:admin
    wally:pipelines:read wally:pipelines:write wally:runners:read
    wally:runs:trigger wally:runs:approve wally:vault:manage wally:plugins:install
    iam:admin iam:authz:check iam:users:read iam:users:write
  )

  defp scope_to_roles(scope) do
    scope
    |> String.split(~r/\s+/, trim: true)
    |> Enum.filter(&(&1 in @scope_role_allowlist))
  end

  defp claims_to_principal(claims) when is_map(claims) do
    roles =
      cond do
        is_list(claims["direct_roles"]) -> Enum.map(claims["direct_roles"], &to_string/1)
        is_list(claims["roles"]) -> Enum.map(claims["roles"], &to_string/1)
        is_binary(claims["scope"]) -> scope_to_roles(claims["scope"])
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
      "groups" =>
        if(is_list(claims["groups"]), do: Enum.map(claims["groups"], &to_string/1), else: []),
      "workspaces" => claims["workspaces"],
      "transport_pqc_suite" =>
        claims["transport_pqc_suite"] || claims["suite_id"] || claims["token_format"] || "EdDSA"
    }
  end

  defp extract_session_cookie(conn) do
    cookies =
      conn
      |> get_req_header("cookie")
      |> Enum.flat_map(&String.split(&1, ";"))
      |> Enum.reduce(%{}, fn pair, acc ->
        case String.split(String.trim(pair), "=", parts: 2) do
          [k, v] ->
            clean_k = String.trim(k)
            clean_v = String.trim(v)
            if clean_k != "" and clean_v != "", do: Map.put_new(acc, clean_k, clean_v), else: acc

          _ ->
            acc
        end
      end)

    blank_param(cookies["wally_salus_sid"]) || blank_param(cookies["sovereign_iam_sid"])
  end

  defp https_request?(conn) do
    conn.scheme == :https or
      String.downcase(String.trim(req_header(conn, "x-forwarded-proto"))) == "https"
  end

  defp build_session_cookie(conn, raw_sid, max_age) do
    base = "wally_salus_sid=#{raw_sid}; Path=/; HttpOnly; SameSite=Strict; Max-Age=#{max_age}"
    if https_request?(conn), do: base <> "; Secure", else: base
  end

  defp build_clear_session_cookie(conn) do
    base = "wally_salus_sid=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0"
    if https_request?(conn), do: base <> "; Secure", else: base
  end

  defp cross_site_mutation?(conn) do
    if conn.method in ["PUT", "POST", "PATCH", "DELETE"] do
      sfs = conn |> req_header("sec-fetch-site") |> String.trim() |> String.downcase()
      origin = conn |> req_header("origin") |> String.trim()
      host = effective_request_host(conn)

      bad_sfs? = sfs != "" and sfs not in ["same-origin", "none"]
      bad_origin? = origin != "" and not origin_matches_host?(origin, host)

      bad_sfs? or bad_origin?
    else
      false
    end
  end

  defp effective_request_host(conn) do
    hdr_host = conn |> req_header("host") |> String.trim()

    cond do
      hdr_host != "" ->
        hdr_host

      is_binary(conn.host) and String.trim(conn.host) != "" ->
        clean_host = String.trim(conn.host)
        scheme_str = if https_request?(conn), do: "https", else: "http"
        default_port = URI.default_port(scheme_str)

        if is_integer(conn.port) and conn.port > 0 and conn.port != default_port do
          "#{clean_host}:#{conn.port}"
        else
          clean_host
        end

      true ->
        ""
    end
  end

  defp origin_matches_host?(origin, host) do
    case parse_origin_authority(origin) do
      {:ok, origin_authority, scheme, port} ->
        if host == "" do
          true
        else
          down_host = String.downcase(host)
          default_port = URI.default_port(scheme)

          down_host == origin_authority or
            (port == default_port and down_host == "#{origin_authority}:#{default_port}") or
            origin_authority == "#{down_host}:#{default_port}"
        end

      :error ->
        false
    end
  end

  defp parse_origin_authority(origin) when is_binary(origin) do
    uri = URI.parse(origin)

    with true <- uri.scheme in ["http", "https"],
         true <- is_binary(uri.host) and uri.host != "",
         true <- is_nil(uri.userinfo),
         true <- uri.path in [nil, ""],
         true <- is_nil(uri.query) and is_nil(uri.fragment),
         true <- is_integer(uri.port) and uri.port > 0 and uri.port <= 65_535,
         [_, authority] <- Regex.run(~r/\Ahttps?:\/\/([^\/?#@]+)\z/i, origin) do
      {:ok, String.downcase(authority), uri.scheme, uri.port}
    else
      _ -> :error
    end
  end

  defp blank_param(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp blank_param(_), do: nil

  defp bearer_token(header) when is_binary(header) do
    case String.split(String.trim(header), ~r/\s+/, parts: 2) do
      [scheme, token] when token != "" ->
        if String.downcase(scheme) == "bearer", do: {:ok, token}, else: :error

      _ ->
        :error
    end
  end

  defp local_or_private_ip?({127, _, _, _}), do: true
  defp local_or_private_ip?({10, _, _, _}), do: true
  defp local_or_private_ip?({172, b, _, _}) when b >= 16 and b <= 31, do: true
  defp local_or_private_ip?({192, 168, _, _}), do: true
  defp local_or_private_ip?({0, 0, 0, 0, 0, 0, 0, 1}), do: true

  defp local_or_private_ip?({w1, _, _, _, _, _, _, _})
       when Bitwise.band(w1, 0xFE00) == 0xFC00 or Bitwise.band(w1, 0xFFC0) == 0xFE80,
       do: true

  defp local_or_private_ip?({0, 0, 0, 0, 0, 0xFFFF, hi, lo}) do
    a = Bitwise.bsr(hi, 8)
    b = Bitwise.band(hi, 0xFF)
    c = Bitwise.bsr(lo, 8)
    d = Bitwise.band(lo, 0xFF)
    local_or_private_ip?({a, b, c, d})
  end

  defp local_or_private_ip?(_), do: false

  # --- Provider Webhook Signature Verification ---

  defp webhook_allowed?(conn, provider) do
    case WallyWest.Integrations.resolve_webhook_secret(provider, System.get_env()) do
      secret when is_binary(secret) and secret != "" ->
        verify_provider_webhook(conn, provider, secret)

      _ ->
        allow_unsigned_loopback_webhook?(conn)
    end
  end

  defp allow_unsigned_loopback_webhook?(conn) do
    System.get_env("WALLY_WEBHOOK_ALLOW_UNSIGNED") == "true" and
      loopback_ip?(Application.get_env(:wally_west, :http_ip, {0, 0, 0, 0})) and
      loopback_ip?(conn.remote_ip)
  end

  defp loopback_ip?({127, _, _, _}), do: true
  defp loopback_ip?({0, 0, 0, 0, 0, 0, 0, 1}), do: true

  defp loopback_ip?({0, 0, 0, 0, 0, 0xFFFF, hi, _lo}) when Bitwise.bsr(hi, 8) == 127,
    do: true

  defp loopback_ip?(_), do: false

  defp verify_provider_webhook(conn, "github", secret) do
    valid_hmac_256?(conn, secret, ["x-hub-signature-256"]) or valid_wally_token?(conn, secret)
  end

  defp verify_provider_webhook(conn, "bitbucket", secret) do
    valid_hmac_256?(conn, secret, ["x-hub-signature-256", "x-hub-signature"]) or
      valid_wally_token?(conn, secret)
  end

  defp verify_provider_webhook(conn, "gitlab", secret) do
    valid_gitlab_token?(conn, secret) or valid_wally_token?(conn, secret)
  end

  defp verify_provider_webhook(conn, "azuredevops", secret) do
    valid_wally_token?(conn, secret) or
      valid_hmac_256?(conn, secret, ["x-hub-signature-256"]) or
      valid_basic_password?(conn, secret)
  end

  defp verify_provider_webhook(conn, _other, secret) do
    valid_wally_token?(conn, secret)
  end

  defp valid_hmac_256?(conn, secret, header_names) when is_list(header_names) do
    raw_body = Map.get(conn.assigns, :raw_body) || ""

    expected =
      "sha256=" <>
        (:crypto.mac(:hmac, :sha256, secret, raw_body) |> Base.encode16(case: :lower))

    Enum.any?(header_names, fn header ->
      sig = String.downcase(req_header(conn, header))
      secure_eq?(sig, expected)
    end)
  end

  defp valid_wally_token?(conn, secret) do
    secure_eq?(req_header(conn, "x-wally-token"), secret)
  end

  defp valid_gitlab_token?(conn, secret) do
    secure_eq?(req_header(conn, "x-gitlab-token"), secret)
  end

  defp valid_basic_password?(conn, secret) do
    header = req_header(conn, "authorization")

    with [scheme, encoded] <- String.split(String.trim(header), ~r/\s+/, parts: 2),
         true <- String.downcase(scheme) == "basic",
         {:ok, decoded} <- Base.decode64(String.trim(encoded)),
         [_user, password] <- String.split(decoded, ":", parts: 2) do
      secure_eq?(password, secret)
    else
      _ -> false
    end
  end

  defp secure_eq?(a, b) when is_binary(a) and is_binary(b) do
    if byte_size(a) > 0 and byte_size(b) > 0 do
      hash_a = :crypto.hash(:sha256, a)
      hash_b = :crypto.hash(:sha256, b)
      Plug.Crypto.secure_compare(hash_a, hash_b) and byte_size(a) == byte_size(b)
    else
      false
    end
  end

  defp secure_eq?(_, _), do: false

  defp req_header(conn, name) do
    conn |> get_req_header(name) |> List.first() || ""
  end

  defp blank_env(key) do
    case System.get_env(key) do
      val when is_binary(val) ->
        trimmed = String.trim(val)
        if trimmed == "", do: nil, else: trimmed

      _ ->
        nil
    end
  end

  defp map_body(%{body_params: params}) when is_map(params) and not is_struct(params), do: params
  defp map_body(_), do: %{}

  def public_trigger(trigger) when is_map(trigger) do
    env_keys =
      case Map.get(trigger, :env) do
        m when is_map(m) -> m |> Map.keys() |> Enum.map(&to_string/1) |> Enum.sort()
        _ -> []
      end

    trigger
    |> Map.drop([:steps, :env, :triggered_by])
    |> Map.put(:env_keys, env_keys)
  end

  def public_trigger(other), do: other

  @csp_header Enum.join(
                [
                  "default-src 'self'",
                  "script-src 'self' 'sha256-uUdgBqmex6FS3C4gDnWBgUe2uaJnFSWSNqXwjLzkDDs='",
                  "style-src 'self'",
                  "img-src 'self' data:",
                  "font-src 'self'",
                  "connect-src 'self'",
                  "object-src 'none'",
                  "base-uri 'self'",
                  "frame-ancestors 'none'",
                  "form-action 'self'"
                ],
                "; "
              )

  defp put_security_headers(conn) do
    conn =
      conn
      |> put_resp_header("content-security-policy", @csp_header)
      |> put_resp_header("permissions-policy", "camera=(), microphone=(), geolocation=()")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("x-frame-options", "DENY")
      |> put_resp_header("referrer-policy", "no-referrer")

    if https_request?(conn) do
      put_resp_header(conn, "strict-transport-security", "max-age=31536000; includeSubDomains")
    else
      conn
    end
  end

  defp send_json(conn, status, body) do
    conn
    |> put_security_headers()
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(WallyWest.Contract.to_json(body)))
  end

  defp send_json_no_store(conn, status, body) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("pragma", "no-cache")
    |> send_json(status, body)
  end

  defp send_ready(conn) do
    case WallyWest.ready() do
      {:ok, payload} -> send_json_no_store(conn, 200, payload)
      {:error, payload} -> send_json_no_store(conn, 503, payload)
    end
  end

  defp extract_lint_input(conn) do
    parsed = map_body(conn)

    if map_size(parsed) > 0 do
      {parsed, conn}
    else
      case Map.get(conn.assigns, :raw_body) do
        raw when is_binary(raw) and raw != "" ->
          {raw, conn}

        _ ->
          case Plug.Conn.read_body(conn, length: 1_048_576) do
            {:ok, raw, next_conn} when is_binary(raw) and raw != "" -> {raw, next_conn}
            _ -> {parsed, conn}
          end
      end
    end
  end

  defp pipeline_jsonc_body_plug(conn, _opts) do
    cond do
      not match?(%Plug.Conn.Unfetched{}, conn.body_params) ->
        conn

      conn.method == "POST" and conn.path_info == ["api", "v1", "mcp"] ->
        decode_mcp_json_body(conn)

      conn.method == "POST" and
        conn.path_info in [
          ["api", "v1", "pipelines", "lint"],
          ["api", "v1", "pipelines", "format"]
        ] and
          json_req_content_type?(conn) ->
        Plug.Conn.put_req_header(conn, "content-type", "application/jsonc")

      conn.method in ["POST", "PUT", "PATCH"] and
        pipeline_definition_route?(conn.path_info) and
          json_or_jsonc_req_content_type?(conn) ->
        decode_pipeline_jsonc_body(conn)

      true ->
        conn
    end
  end

  defp pipeline_definition_route?(["api", "v1", "pipelines"]), do: true

  defp pipeline_definition_route?(["api", "v1", "pipelines", id])
       when id not in ["lint", "format"],
       do: true

  defp pipeline_definition_route?(["api", "v1", "workspaces", _slug, "pipelines"]), do: true
  defp pipeline_definition_route?(_), do: false

  defp json_req_content_type?(conn) do
    case req_header(conn, "content-type") do
      ct when is_binary(ct) ->
        media = ct |> String.split(";", parts: 2) |> hd() |> String.trim() |> String.downcase()
        media == "application/json" or String.ends_with?(media, "+json")

      _ ->
        false
    end
  end

  defp mcp_json_content_type_allowed?(conn) do
    case req_header(conn, "content-type") do
      nil ->
        true

      "" ->
        true

      ct when is_binary(ct) ->
        media = ct |> String.split(";", parts: 2) |> hd() |> String.trim() |> String.downcase()
        media == "application/json" or String.ends_with?(media, "+json")
    end
  end

  defp json_or_jsonc_req_content_type?(conn) do
    case req_header(conn, "content-type") do
      ct when is_binary(ct) ->
        media = ct |> String.split(";", parts: 2) |> hd() |> String.trim() |> String.downcase()

        media in ["application/json", "application/jsonc"] or
          String.ends_with?(media, "+json")

      _ ->
        false
    end
  end

  defp decode_pipeline_jsonc_body(conn) do
    case read_bounded_raw_body(conn, 1_048_576) do
      {:more, next_conn} ->
        _ = next_conn
        raise Plug.Parsers.RequestTooLargeError

      {:error, reason} ->
        raise Plug.BadRequestError, message: "failed to read body: #{inspect(reason)}"

      {:ok, "", next_conn} ->
        conn_with_parsed_body(next_conn, %{})

      {:ok, raw, next_conn} ->
        decoded = WallyWest.Jsonc.decode_pipeline(raw)

        case decoded do
          {:ok, map} when is_map(map) ->
            conn_with_parsed_body(next_conn, map)

          {:ok, other} ->
            conn_with_parsed_body(next_conn, %{"_json" => other})

          {:error, %Jason.DecodeError{} = ex} ->
            raise Plug.Parsers.ParseError, exception: ex

          {:error, reason} ->
            raise Plug.Parsers.ParseError,
              exception: %Jason.DecodeError{data: raw, position: 0, token: inspect(reason)}
        end
    end
  end

  defp decode_mcp_json_body(conn) do
    case read_bounded_raw_body(conn, 1_048_576) do
      {:more, next_conn} ->
        _ = next_conn
        raise Plug.Parsers.RequestTooLargeError

      {:error, reason} ->
        raise Plug.BadRequestError, message: "failed to read body: #{inspect(reason)}"

      {:ok, raw, next_conn} ->
        if String.trim(raw) == "" do
          next_conn
          |> Plug.Conn.assign(:mcp_parse_error, true)
          |> conn_with_parsed_body(%{})
        else
          case Jason.decode(raw) do
            {:ok, map} when is_map(map) ->
              conn_with_parsed_body(next_conn, map)

            {:ok, other} ->
              conn_with_parsed_body(next_conn, %{"_json" => other})

            {:error, _} ->
              next_conn
              |> Plug.Conn.assign(:mcp_parse_error, true)
              |> conn_with_parsed_body(%{})
          end
        end
    end
  end

  defp conn_with_parsed_body(conn, body_map) when is_map(body_map) do
    conn = Plug.Conn.fetch_query_params(conn)
    %{conn | body_params: body_map, params: Map.merge(conn.query_params, body_map)}
  end

  defp read_bounded_raw_body(conn, max_len) do
    do_read_bounded_raw_body(conn, max_len, [])
  end

  defp do_read_bounded_raw_body(conn, remaining, acc) when remaining >= 0 do
    case WallyWest.RawBodyReader.read_body(conn, length: remaining) do
      {:ok, chunk, next_conn} ->
        {:ok, IO.iodata_to_binary(Enum.reverse([chunk | acc])), next_conn}

      {:more, chunk, next_conn} ->
        next_rem = remaining - byte_size(chunk)

        if next_rem < 0 do
          {:more, next_conn}
        else
          do_read_bounded_raw_body(next_conn, next_rem, [chunk | acc])
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp send_system_backup_download(conn, actor) do
    _ = WallyWest.Backup.ensure_backup_dir()

    tmp_dest =
      Path.join(
        WallyWest.Backup.default_backup_dir(),
        "wally-backup-" <> WallyWest.Ids.new() <> ".tgz"
      )

    try do
      case WallyWest.create_system_backup(tmp_dest, actor) do
        {:ok, meta} ->
          stream = File.stream!(tmp_dest, 65_536, [])

          conn =
            conn
            |> put_security_headers()
            |> put_resp_content_type("application/gzip", nil)
            |> put_resp_header(
              "content-disposition",
              ~s(attachment; filename="#{meta["filename"]}")
            )
            |> put_resp_header("content-length", Integer.to_string(meta["size_bytes"]))
            |> put_resp_header("cache-control", "private, no-store")
            |> put_resp_header("x-wally-sha256", meta["sha256"])
            |> send_chunked(200)

          Enum.reduce_while(stream, conn, fn bytes, acc_conn ->
            case chunk(acc_conn, bytes) do
              {:ok, next_conn} -> {:cont, next_conn}
              {:error, _} -> {:halt, acc_conn}
            end
          end)

        {:error, reason} ->
          send_error(conn, 500, reason)
      end
    after
      _ = File.rm_rf(tmp_dest)
    end
  end

  defp send_gitlab_error(conn, :token_scope_insufficient),
    do: send_error(conn, 403, :token_scope_insufficient)

  defp send_gitlab_error(conn, :gitlab_unreachable),
    do: send_error(conn, 502, :gitlab_unreachable)

  defp send_gitlab_error(conn, reason), do: send_error(conn, 422, reason)

  defp send_github_error(conn, :token_scope_insufficient),
    do: send_error(conn, 403, :token_scope_insufficient)

  defp send_github_error(conn, :github_unreachable),
    do: send_error(conn, 502, :github_unreachable)

  defp send_github_error(conn, reason), do: send_error(conn, 422, reason)

  defp send_error(conn, status, reason) when status in [409, 422] do
    send_json(conn, status, %{
      error: WallyWest.Contract.error_code(reason),
      detail: WallyWest.Contract.error_detail(reason)
    })
  end

  defp send_error(conn, status, reason) do
    send_json(conn, status, %{error: WallyWest.Contract.error_code(reason)})
  end

  defp send_ui(conn, name) do
    dir = WallyWest.ui_dir()

    if WallyWest.serve_ui?() and is_binary(dir) do
      case File.read(Path.join(dir, name)) do
        {:ok, body} ->
          conn
          |> put_security_headers()
          |> put_resp_content_type(ui_mime(name))
          |> put_resp_header("cache-control", "no-store")
          |> send_resp(200, body)

        _ ->
          send_error(conn, 404, :not_found)
      end
    else
      send_error(conn, 404, :not_found)
    end
  end

  defp send_ui_module(conn, file) when is_binary(file) do
    dir = WallyWest.ui_dir()

    with true <- WallyWest.serve_ui?() and is_binary(dir),
         true <-
           Regex.match?(~r/\A[a-z0-9_-]+\.js\z/, file) and
             not String.contains?(file, ".."),
         ui_subdir = Path.join(dir, "ui"),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(ui_subdir),
         mod_path = Path.join([dir, "ui", file]),
         {:ok, %File.Stat{type: :regular}} <- File.lstat(mod_path),
         {:ok, body} <- File.read(mod_path) do
      conn
      |> put_security_headers()
      |> put_resp_content_type("text/javascript")
      |> put_resp_header("cache-control", "no-store")
      |> send_resp(200, body)
    else
      _ -> send_error(conn, 404, :not_found)
    end
  end

  defp send_font(conn, file) when is_binary(file) do
    dir = WallyWest.ui_dir()

    with true <- WallyWest.serve_ui?() and is_binary(dir),
         true <-
           Regex.match?(~r/^[A-Za-z0-9._-]+\.woff2$/, file) and
             not String.contains?(file, ".."),
         fonts_dir = Path.join(dir, "fonts"),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(fonts_dir),
         font_path = Path.join(fonts_dir, file),
         {:ok, %File.Stat{type: :regular}} <- File.lstat(font_path),
         {:ok, body} <- File.read(font_path) do
      conn
      |> put_security_headers()
      |> put_resp_header("access-control-allow-origin", "*")
      |> put_resp_content_type("font/woff2", nil)
      |> put_resp_header("cache-control", "public, max-age=31536000, immutable")
      |> send_resp(200, body)
    else
      _ -> send_error(conn, 404, :not_found)
    end
  end

  defp send_doc_image(conn, file) when is_binary(file) do
    with true <- WallyWest.serve_ui?(),
         {:ok, mime, body} <- WallyWest.read_doc_image(file) do
      conn
      |> put_security_headers()
      |> put_resp_content_type(mime, nil)
      |> put_resp_header("cache-control", "public, max-age=3600")
      |> send_resp(200, body)
    else
      _ -> send_error(conn, 404, :not_found)
    end
  end

  defp put_artifact_hash_header(conn, %{sha256: hash}) when is_binary(hash) and hash != "" do
    put_resp_header(conn, "x-wally-sha256", hash)
  end

  defp put_artifact_hash_header(conn, _), do: conn

  defp send_job_artifact(conn, job_id, filename) do
    case WallyWest.open_job_artifact(job_id, filename) do
      {:ok, %{name: safe_name, size_bytes: 0} = artifact} ->
        conn
        |> put_security_headers()
        |> put_resp_content_type("application/octet-stream", nil)
        |> put_resp_header("content-disposition", ~s(attachment; filename="#{safe_name}"))
        |> put_resp_header("content-length", "0")
        |> put_resp_header("cache-control", "private, no-store")
        |> put_artifact_hash_header(artifact)
        |> send_resp(200, "")

      {:ok, %{name: safe_name, size_bytes: size, stream: stream} = artifact} ->
        conn =
          conn
          |> put_security_headers()
          |> put_resp_content_type("application/octet-stream", nil)
          |> put_resp_header("content-disposition", ~s(attachment; filename="#{safe_name}"))
          |> put_resp_header("content-length", Integer.to_string(size))
          |> put_resp_header("cache-control", "private, no-store")
          |> put_artifact_hash_header(artifact)
          |> send_chunked(200)

        Enum.reduce_while(stream, conn, fn bytes, acc_conn ->
          case chunk(acc_conn, bytes) do
            {:ok, next_conn} -> {:cont, next_conn}
            {:error, _} -> {:halt, acc_conn}
          end
        end)

      {:error, :invalid_artifact_name} ->
        send_error(conn, 422, :invalid_artifact_name)

      {:error, :corrupt_artifact} ->
        send_error(conn, 502, :corrupt_artifact)

      {:error, :not_found} ->
        send_error(conn, 404, :not_found)
    end
  end

  def audit_filter_for(ctx) do
    if WallyWest.Acl.bypass?(ctx) do
      fn _ -> true end
    else
      can_vault? = permission_allowed?(ctx, :vault_manage)
      can_write_pipes? = permission_allowed?(ctx, :pipelines_write)
      pipelines_by_id = Map.new(WallyWest.list_pipelines(), &{&1.id, &1})

      fn event ->
        case event["resource"] do
          res
          when res in [
                 "secret",
                 "integration",
                 "notification",
                 "iam",
                 "system_ui",
                 "system_storage",
                 "system_backup",
                 "vault",
                 "runner",
                 "mcp"
               ] ->
            can_vault?

          "pipeline" ->
            case Map.get(pipelines_by_id, event["resource_id"]) do
              pipeline when is_map(pipeline) -> WallyWest.Acl.can_read?(ctx, pipeline)
              nil -> can_write_pipes?
            end

          "run" ->
            case WallyWest.get_run(event["resource_id"]) do
              run when is_map(run) ->
                case Map.get(pipelines_by_id, WallyWest.Acl.pipeline_id_of(run)) do
                  pipeline when is_map(pipeline) -> WallyWest.Acl.can_read?(ctx, pipeline)
                  nil -> can_write_pipes?
                end

              nil ->
                can_write_pipes?
            end

          "job" ->
            case WallyWest.Queue.get_job(event["resource_id"]) do
              job when is_map(job) ->
                case Map.get(pipelines_by_id, WallyWest.Acl.pipeline_id_of(job)) do
                  pipeline when is_map(pipeline) -> WallyWest.Acl.can_read?(ctx, pipeline)
                  nil -> can_write_pipes?
                end

              nil ->
                can_write_pipes?
            end

          res when res in ["template", "plugin", "extension"] ->
            true

          _ ->
            false
        end
      end
    end
  end

  defp authorize_workspace_route(ctx, slug, action) do
    case WallyWest.Workspaces.authorize(ctx, slug, action) do
      :ok -> :ok
      {:error, _} -> {:error, :forbidden}
    end
  end

  defp with_plugin_storage_auth(conn, plugin_id, fun) when is_function(fun, 0) do
    case resolve_auth_context(conn) do
      {:error, status, reason} ->
        send_error(conn, status, reason)

      {:ok, %{method: "plugin_key"} = ctx} ->
        caller_pid = get_in(ctx, [:principal, "plugin_id"])
        hdr_pid = blank_param(req_header(conn, "x-wally-plugin-id"))
        effective_perms = Map.get(ctx, :obo_perms) || get_in(ctx, [:principal, "perms"]) || []

        cond do
          not WallyWest.PluginStorage.valid_plugin_id?(plugin_id) ->
            send_plugin_error(conn, 422, "invalid_plugin_id", "plugin_id inválido")

          caller_pid != plugin_id or (is_binary(hdr_pid) and hdr_pid != caller_pid) ->
            send_plugin_error(
              conn,
              403,
              "plugin_scope_denied",
              "token pertence a outro plugin_id"
            )

          true ->
            case WallyWest.PluginStorage.authorize_plugin_storage(plugin_id, effective_perms) do
              :ok ->
                fun.()

              {:error, :plugin_not_found} ->
                send_plugin_error(conn, 404, "plugin_not_found", "plugin não encontrado")

              {:error, code} ->
                send_plugin_error(conn, 403, to_string(code), "acesso negado ao plugin:storage")
            end
        end

      {:ok, ctx} ->
        if permission_allowed?(ctx, :iam_admin) do
          case WallyWest.PluginStorage.authorize_plugin_storage(plugin_id) do
            :ok ->
              fun.()

            {:error, :invalid_plugin_id} ->
              send_plugin_error(conn, 422, "invalid_plugin_id", "plugin_id inválido")

            {:error, :plugin_not_found} ->
              send_plugin_error(conn, 404, "plugin_not_found", "plugin não encontrado")

            {:error, code} ->
              send_plugin_error(conn, 403, to_string(code), "acesso negado ao plugin:storage")
          end
        else
          send_plugin_error(conn, 403, "forbidden", "acesso negado ao plugin:storage")
        end
    end
  end

  defp send_plugin_storage_error(conn, :etag_mismatch),
    do: send_plugin_error(conn, 412, "etag_mismatch", "precondição ETag falhou")

  defp send_plugin_storage_error(conn, :storage_value_too_large),
    do: send_plugin_error(conn, 413, "storage_value_too_large", "valor excede 1 MiB")

  defp send_plugin_storage_error(conn, :plugin_storage_quota_exceeded),
    do:
      send_plugin_error(
        conn,
        413,
        "plugin_storage_quota_exceeded",
        "quota de 32 MiB do plugin excedida"
      )

  defp send_plugin_storage_error(conn, :invalid_storage_key),
    do: send_plugin_error(conn, 422, "invalid_storage_key", "chave inválida em plugin:storage")

  defp send_plugin_storage_error(conn, :not_found),
    do: send_plugin_error(conn, 404, "not_found", "chave não encontrada")

  defp send_plugin_storage_error(conn, reason),
    do: send_plugin_error(conn, 422, to_string(reason), "operação recusada em plugin:storage")

  defp send_mcp_sse_stream(conn, ctx) do
    conn = fetch_query_params(conn)
    max_events = parse_optional_max_events(conn.query_params["max_events"])
    keepalive_ms = Application.get_env(:wally_west, :sse_keepalive_ms, 15_000)

    _ = WallyWest.Events.subscribe()

    conn =
      conn
      |> put_security_headers()
      |> put_resp_header("content-type", "text/event-stream; charset=utf-8")
      |> put_resp_header("cache-control", "no-cache")
      |> put_resp_header("x-accel-buffering", "no")
      |> send_chunked(200)

    ready_frame =
      WallyWest.Mcp.encode_sse_frame(%{
        "jsonrpc" => "2.0",
        "method" => "notifications/wally/connected",
        "params" => %{"transport" => "streamable-http", "protocolVersion" => "2025-03-26"}
      })

    case chunk(conn, ready_frame) do
      {:ok, ready_conn} ->
        mcp_sse_loop(ready_conn, ctx, max_events, 0, keepalive_ms)

      {:error, _} ->
        conn
    end
  end

  defp mcp_sse_loop(conn, _ctx, max_events, sent_count, _keepalive_ms)
       when is_integer(max_events) and sent_count >= max_events do
    conn
  end

  defp mcp_sse_loop(conn, ctx, max_events, sent_count, keepalive_ms) do
    receive do
      {:wally_event, event_type, payload} ->
        with true <- WallyWest.Acl.sse_allowed?(ctx, event_type, payload),
             notif when is_map(notif) <-
               WallyWest.Mcp.sse_notification_for_event(event_type, payload) do
          case chunk(conn, WallyWest.Mcp.encode_sse_frame(notif)) do
            {:ok, next_conn} ->
              mcp_sse_loop(next_conn, ctx, max_events, sent_count + 1, keepalive_ms)

            {:error, _} ->
              conn
          end
        else
          _ ->
            mcp_sse_loop(conn, ctx, max_events, sent_count, keepalive_ms)
        end
    after
      keepalive_ms ->
        case chunk(conn, ": keepalive\n\n") do
          {:ok, next_conn} -> mcp_sse_loop(next_conn, ctx, max_events, sent_count, keepalive_ms)
          {:error, _} -> conn
        end
    end
  end

  defp send_sse_stream(conn, ctx) do
    conn = fetch_query_params(conn)
    max_events = parse_optional_max_events(conn.query_params["max_events"])
    keepalive_ms = Application.get_env(:wally_west, :sse_keepalive_ms, 15_000)

    _ = WallyWest.Events.subscribe()

    conn =
      conn
      |> put_security_headers()
      |> put_resp_header("content-type", "text/event-stream; charset=utf-8")
      |> put_resp_header("cache-control", "no-cache")
      |> put_resp_header("x-accel-buffering", "no")
      |> send_chunked(200)

    case chunk(conn, "event: ready\ndata: {\"status\":\"ok\"}\n\n") do
      {:ok, ready_conn} ->
        sse_loop(ready_conn, ctx, max_events, 0, keepalive_ms)

      {:error, _} ->
        conn
    end
  end

  defp sse_loop(conn, _ctx, max_events, sent_count, _keepalive_ms)
       when is_integer(max_events) and sent_count >= max_events do
    conn
  end

  defp sse_loop(conn, ctx, max_events, sent_count, keepalive_ms) do
    receive do
      {:wally_event, event_type, payload} ->
        if WallyWest.Acl.sse_allowed?(ctx, event_type, payload) do
          encoded = Jason.encode!(WallyWest.Contract.to_json(payload))
          frame = "event: #{event_type}\ndata: #{encoded}\n\n"

          case chunk(conn, frame) do
            {:ok, next_conn} ->
              sse_loop(next_conn, ctx, max_events, sent_count + 1, keepalive_ms)

            {:error, _} ->
              conn
          end
        else
          sse_loop(conn, ctx, max_events, sent_count, keepalive_ms)
        end
    after
      keepalive_ms ->
        case chunk(conn, ": keepalive\n\n") do
          {:ok, next_conn} ->
            sse_loop(next_conn, ctx, max_events, sent_count, keepalive_ms)

          {:error, _} ->
            conn
        end
    end
  end

  defp parse_optional_max_events(raw) when is_binary(raw) do
    case Integer.parse(String.trim(raw)) do
      {n, ""} when n >= 0 -> n
      _ -> :infinity
    end
  end

  defp parse_optional_max_events(_), do: :infinity

  defp parse_non_neg_int(raw, default) when is_binary(raw) do
    case Integer.parse(String.trim(raw)) do
      {n, ""} when n >= 0 -> n
      _ -> default
    end
  end

  defp parse_non_neg_int(_, default), do: default

  defp ui_mime("index.html"), do: "text/html"
  defp ui_mime("app.css"), do: "text/css"
  defp ui_mime("app.js"), do: "text/javascript"
  defp ui_mime(_), do: "application/octet-stream"

  # --- Runner Data Plane Helpers ---

  defp with_runner_auth(conn, fun) when is_function(fun, 1) do
    case bearer_token(req_header(conn, "authorization")) do
      {:ok, provided} ->
        case WallyWest.Runners.authenticate_token(provided) do
          {:ok, runner} -> fun.(runner)
          {:error, _} -> send_error(conn, 401, :runner_unauthorized)
        end

      :error ->
        send_error(conn, 401, :runner_unauthorized)
    end
  end

  defp parse_claim_wait_ms(body) when is_map(body) do
    if Map.has_key?(body, "wait_ms") do
      case body["wait_ms"] do
        nil -> {:ok, 0}
        n when is_integer(n) and n >= 0 and n <= 30_000 -> {:ok, n}
        _ -> {:error, :unprocessable}
      end
    else
      {:ok, 0}
    end
  end

  defp parse_claim_slot_index(body) when is_map(body) do
    if Map.has_key?(body, "slot_index") do
      case body["slot_index"] do
        nil -> {:ok, 0}
        n when is_integer(n) and n >= 0 and n <= 63 -> {:ok, n}
        _ -> {:error, :unprocessable}
      end
    else
      {:ok, 0}
    end
  end

  defp validate_claim_free_slots(body) when is_map(body) do
    if Map.has_key?(body, "free_slots") do
      case body["free_slots"] do
        nil -> :ok
        n when is_integer(n) and n >= 1 and n <= 64 -> :ok
        _ -> {:error, :unprocessable}
      end
    else
      :ok
    end
  end

  defp claim_runner_job_loop(runner_id, slot_index, wait_ms, base_url) do
    if wait_ms > 0 do
      _ = WallyWest.Events.subscribe()
    end

    deadline_ms = System.monotonic_time(:millisecond) + wait_ms
    do_claim_runner_job_loop(runner_id, slot_index, deadline_ms, base_url)
  end

  defp do_claim_runner_job_loop(runner_id, slot_index, deadline_ms, base_url) do
    case WallyWest.Runners.get_runner_record(runner_id) do
      nil ->
        {:error, :runner_unauthorized}

      %{state: state} when state != "active" ->
        :empty

      rec ->
        case WallyWest.Queue.claim_for_runner(rec, slot_index, WallyWest.Runners.lease_ttl_ms()) do
          {:ok, claimed, pipeline, trigger, step} ->
            if runner_json = WallyWest.Runners.get_runner(rec.id) do
              WallyWest.Events.broadcast("runner_updated", runner_json)
            end

            {:ok, build_job_execution_bundle(claimed, pipeline, trigger, step, base_url)}

          :empty ->
            rem_ms = deadline_ms - System.monotonic_time(:millisecond)

            if rem_ms <= 0 do
              :empty
            else
              sleep_slice = min(rem_ms, 50)

              receive do
                {:wally_event, ev, _} when ev in ["job_updated", "runner_updated"] ->
                  drain_claim_events()
                  do_claim_runner_job_loop(runner_id, slot_index, deadline_ms, base_url)
              after
                sleep_slice ->
                  do_claim_runner_job_loop(runner_id, slot_index, deadline_ms, base_url)
              end
            end
        end
    end
  end

  defp drain_claim_events do
    receive do
      {:wally_event, _, _} -> drain_claim_events()
    after
      0 -> :ok
    end
  end

  defp build_job_execution_bundle(claimed, pipeline, trigger, step, base_url) do
    oidc_env =
      case WallyWest.WorkloadOidc.mint_request_ticket(claimed, trigger, pipeline, base_url) do
        {:ok, env_map} -> env_map
        _ -> nil
      end

    outputs_by_step = collect_bundle_upstream_outputs(claimed.trigger_id)

    {combined_env, bundle_pipe_env, bundle_trig_env} =
      build_bundle_effective_env(claimed, pipeline, trigger, step, outputs_by_step)

    %{
      "lease_id" => claimed.lease_id,
      "lease_epoch" => claimed.lease_epoch,
      "job_id" => claimed.id,
      "pipeline_id" => claimed.pipeline_id,
      "trigger_id" => claimed.trigger_id,
      "branch" => if(is_map(trigger), do: Map.get(trigger, :branch), else: nil),
      "event" =>
        if(is_map(trigger),
          do:
            Map.get(trigger, :event) ||
              (is_map(Map.get(trigger, :env)) && Map.get(trigger.env, "WALLY_EVENT")),
          else: nil
        ),
      "step" => WallyWest.Contract.to_json(step),
      "scm_credentials" => resolve_bundle_scm_credentials(step),
      "env" => combined_env,
      "pipeline_env" => bundle_pipe_env,
      "trigger_env" => bundle_trig_env,
      "upstream_outputs" => outputs_by_step,
      "oidc_env" => oidc_env,
      "scoped_secrets" => build_bundle_scoped_secrets(claimed, pipeline, trigger, step),
      "egress_allowlist" => WallyWest.EgressProxy.configured_allowlist(),
      "upstream_artifacts" =>
        WallyWest.Artifacts.list_upstream_for_trigger(claimed.trigger_id, claimed.step_key)
    }
  end

  defp resolve_bundle_scm_credentials(step) when is_map(step) do
    case Map.get(step, :source) do
      %{provider: provider} when is_binary(provider) and provider != "" ->
        case WallyWest.Integrations.resolve_scm_credentials(provider, System.get_env()) do
          {:ok, base_url, token} ->
            %{
              "provider" => provider,
              "base_url" => base_url,
              "token" => token
            }

          _ ->
            nil
        end

      _ ->
        nil
    end
  end

  defp collect_bundle_upstream_outputs(trigger_id)
       when is_binary(trigger_id) and trigger_id != "" do
    trigger_id
    |> WallyWest.Queue.list_jobs_for_trigger()
    |> Enum.reject(&Map.get(&1, :superseded, false))
    |> Enum.filter(&(&1.status in ["succeeded", "failed"]))
    |> Enum.reduce(%{}, fn job, acc ->
      case Map.get(job, :outputs) do
        outs when is_map(outs) and map_size(outs) > 0 ->
          clean =
            Enum.reduce(outs, %{}, fn {k, v}, inner ->
              if is_binary(v), do: Map.put(inner, to_string(k), v), else: inner
            end)

          if map_size(clean) > 0, do: Map.put(acc, job.step_key, clean), else: acc

        _ ->
          acc
      end
    end)
  end

  defp collect_bundle_upstream_outputs(_), do: %{}

  defp build_bundle_effective_env(claimed, pipeline, trigger, step, outputs_by_step) do
    builtins =
      WallyWest.Contract.build_builtin_wally_env(pipeline, trigger, step,
        run_id: claimed.trigger_id,
        pipeline_id: claimed.pipeline_id
      )

    outputs_env =
      Enum.reduce(outputs_by_step, %{}, fn {step_k, kv}, acc ->
        Enum.reduce(kv, acc, fn {out_k, out_v}, inner ->
          case WallyWest.Contract.wally_out_env_name(step_k, out_k) do
            name when is_binary(name) -> Map.put(inner, name, out_v)
            _ -> inner
          end
        end)
      end)

    pipe_env =
      case pipeline && Map.get(pipeline, :env) do
        m when is_map(m) -> stringify_bundle_env(m)
        _ -> %{}
      end

    step_env =
      case step && Map.get(step, :env) do
        m when is_map(m) -> stringify_bundle_env(m)
        _ -> %{}
      end

    trig_env =
      case trigger && Map.get(trigger, :env) do
        m when is_map(m) -> stringify_bundle_env(m)
        _ -> %{}
      end

    base_pipe =
      builtins
      |> Map.merge(outputs_env)
      |> Map.merge(pipe_env)
      |> filter_bundle_env_map()

    base_trig = filter_bundle_env_map(trig_env)

    expanded_step_env =
      WallyWest.Contract.expand_runtime_env_map(
        step_env,
        Map.merge(base_pipe, base_trig),
        outputs_by_step
      )
      |> filter_bundle_env_map()

    combined =
      base_pipe
      |> Map.merge(expanded_step_env)
      |> Map.merge(base_trig)

    {combined, base_pipe, base_trig}
  end

  defp stringify_bundle_env(map) when is_map(map) do
    Enum.reduce(map, %{}, fn {k, v}, acc ->
      if is_binary(v), do: Map.put(acc, to_string(k), v), else: acc
    end)
  end

  defp filter_bundle_env_map(env_map) when is_map(env_map) do
    env_map
    |> Enum.filter(fn {k, v} ->
      key = to_string(k)

      is_binary(v) and
        (WallyWest.Contract.runtime_injected_env_key?(key) or
           WallyWest.Integrations.valid_secret_name?(key) or
           WallyWest.Contract.valid_step_env_key?(key))
    end)
    |> Map.new(fn {k, v} -> {to_string(k), v} end)
  end

  defp build_bundle_scoped_secrets(claimed, pipeline, trigger, step) do
    step_rev =
      case Map.get(step, :source) do
        %{revision: rev} when is_binary(rev) -> rev
        _ -> nil
      end

    raw_branch =
      (trigger && Map.get(trigger, :branch)) ||
        (trigger && Map.get(trigger, :revision)) ||
        step_rev

    clean_branch =
      case raw_branch do
        b when is_binary(b) ->
          t = b |> String.trim() |> String.replace_prefix("refs/heads/", "")
          if t == "", do: nil, else: t

        _ ->
          nil
      end

    event =
      (trigger && Map.get(trigger, :event)) ||
        (trigger && is_map(Map.get(trigger, :env)) && Map.get(trigger.env, "WALLY_EVENT"))

    context = %{
      workspace_id:
        WallyWest.Workspaces.normalize_workspace_id(pipeline && Map.get(pipeline, :workspace_id)),
      pipeline_id: claimed.pipeline_id,
      pipeline_name: pipeline && Map.get(pipeline, :name),
      branch: clean_branch,
      event: event
    }

    WallyWest.Integrations.secret_records_for(context, System.get_env())
    |> filter_bundle_allowed_secrets(Map.get(step, :allowed_secrets))
    |> Enum.map(fn rec ->
      %{
        "name" => Map.get(rec, :name) || Map.get(rec, "name"),
        "value" => Map.get(rec, :value) || Map.get(rec, "value"),
        "type" => Map.get(rec, :type) || Map.get(rec, "type") || "env",
        "known_hosts" => Map.get(rec, :known_hosts) || Map.get(rec, "known_hosts")
      }
    end)
  end

  defp filter_bundle_allowed_secrets(_records, :none), do: []
  defp filter_bundle_allowed_secrets(_records, "none"), do: []
  defp filter_bundle_allowed_secrets(records, nil), do: records
  defp filter_bundle_allowed_secrets(records, :inherit), do: records
  defp filter_bundle_allowed_secrets(records, "inherit"), do: records

  defp filter_bundle_allowed_secrets(records, allowlist) when is_list(allowlist) do
    allowed_set = MapSet.new(allowlist, &to_string/1)

    Enum.filter(records, fn rec ->
      name = Map.get(rec, :name) || Map.get(rec, "name") || ""
      MapSet.member?(allowed_set, to_string(name))
    end)
  end

  defp filter_bundle_allowed_secrets(records, _), do: records

  defp handle_oidc_token_exchange(conn) do
    conn = fetch_query_params(conn)
    body = map_body(conn)

    ticket =
      case bearer_token(req_header(conn, "authorization")) do
        {:ok, t} -> t
        :error -> ""
      end

    audience = conn.query_params["audience"] || body["audience"]
    alg = conn.query_params["alg"] || body["alg"]

    opts =
      [base_url: request_base_url(conn)] ++
        if(is_binary(alg) and alg != "", do: [alg: alg], else: [])

    case WallyWest.WorkloadOidc.exchange_id_token(ticket, audience, opts) do
      {:ok, payload} ->
        send_json_no_store(conn, 200, payload)

      {:error, reason} when reason in [:invalid_oidc_ticket, :expired_oidc_ticket] ->
        send_error(conn, 401, reason)

      {:error, reason} when reason in [:fork_oidc_forbidden, :oidc_permission_denied] ->
        send_error(conn, 403, reason)

      {:error, reason} when reason in [:job_not_running, :stale_lease] ->
        send_error(conn, 409, reason)

      {:error, reason} ->
        send_error(conn, 422, reason)
    end
  end

  defp maybe_ingest_remote_dynamic_children(
         lease_id,
         runner_id,
         epoch,
         %{status: "succeeded"} = outcome,
         raw_dynamic
       )
       when is_binary(raw_dynamic) and raw_dynamic != "" do
    if byte_size(raw_dynamic) > 262_144 do
      outcome
      |> Map.put(:status, "failed")
      |> Map.put(:exit_code, 1)
      |> Map.put(:error, "DYNAMIC_DAG_STEP_BUDGET_EXCEEDED")
    else
      case WallyWest.Queue.verify_lease(lease_id, runner_id, epoch) do
        {:ok, job} ->
          case WallyWest.Dispatcher.append_dynamic_steps(job.id, raw_dynamic) do
            {:ok, added} ->
              _ =
                WallyWest.Queue.append_lease_log(
                  lease_id,
                  runner_id,
                  epoch,
                  "\n[dynamic-dag] #{length(added)} step(s) filho(s) anexado(s) ao grafo\n"
                )

              outcome

            {:error, reason} ->
              code = WallyWest.Contract.error_code(reason)

              _ =
                WallyWest.Queue.append_lease_log(
                  lease_id,
                  runner_id,
                  epoch,
                  "\n[dynamic-dag] recusado .wally.child.json: #{code}\n"
                )

              outcome
              |> Map.put(:status, "failed")
              |> Map.put(:exit_code, 1)
              |> Map.put(:error, code)
          end

        _ ->
          outcome
      end
    end
  end

  defp maybe_ingest_remote_dynamic_children(_lease_id, _runner_id, _epoch, outcome, _raw),
    do: outcome

  defp handle_lease_artifact_upload(conn, runner, lease_id, filename) do
    conn = fetch_query_params(conn)
    max_bytes = WallyWest.Artifacts.max_artifact_bytes()

    case parse_required_lease_epoch(conn) do
      :error ->
        send_error(conn, 422, :unprocessable)

      {:ok, epoch} ->
        case WallyWest.Queue.verify_lease(lease_id, runner.id, epoch) do
          {:error, :lease_not_found} ->
            send_error(conn, 404, :lease_not_found)

          {:error, :runner_unauthorized} ->
            send_error(conn, 401, :runner_unauthorized)

          {:error, :stale_lease} ->
            send_error(conn, 409, :stale_lease)

          {:ok, job} ->
            cond do
              not WallyWest.Artifacts.valid_artifact_name?(filename) ->
                send_error(conn, 422, :invalid_artifact_name)

              declared_content_length_exceeds?(conn, max_bytes) ->
                send_error(conn, 413, :artifact_too_large)

              true ->
                expected_sha = blank_param(req_header(conn, "x-wally-sha256"))

                reader_fun = fn c ->
                  case Plug.Conn.read_body(c, length: 65_536, read_length: 65_536) do
                    {:ok, bin, next_c} -> {:done, bin, next_c}
                    {:more, bin, next_c} -> {:more, bin, next_c}
                    {:error, reason} -> {:error, reason, c}
                  end
                end

                case WallyWest.Artifacts.receive_lease_artifact(
                       job,
                       filename,
                       expected_sha,
                       max_bytes,
                       conn,
                       reader_fun
                     ) do
                  {:ok, artifact_meta, next_conn} ->
                    if fresh_job = WallyWest.get_job(job.id) do
                      WallyWest.Events.broadcast(
                        "job_updated",
                        WallyWest.Events.job_summary(fresh_job)
                      )
                    end

                    send_json_no_store(next_conn, 200, artifact_meta)

                  {:error, :artifact_too_large, next_conn} ->
                    send_error(next_conn, 413, :artifact_too_large)

                  {:error, :artifact_sha256_mismatch, next_conn} ->
                    send_error(next_conn, 422, :artifact_sha256_mismatch)

                  {:error, reason, next_conn} ->
                    send_error(next_conn, 422, reason)
                end
            end
        end
    end
  end

  defp declared_content_length_exceeds?(conn, max_bytes) do
    case blank_param(req_header(conn, "content-length")) do
      nil ->
        false

      raw ->
        case Integer.parse(raw) do
          {n, ""} when n > max_bytes -> true
          _ -> false
        end
    end
  end

  defp parse_required_lease_epoch(conn) do
    raw =
      blank_param(req_header(conn, "x-wally-lease-epoch")) ||
        blank_param(conn.query_params["lease_epoch"])

    case raw do
      val when is_binary(val) ->
        case Integer.parse(val) do
          {n, ""} when n >= 1 -> {:ok, n}
          _ -> :error
        end

      _ ->
        :error
    end
  end

  defp parse_optional_lease_epoch(conn) do
    conn = fetch_query_params(conn)

    raw =
      blank_param(req_header(conn, "x-wally-lease-epoch")) ||
        blank_param(conn.query_params["lease_epoch"])

    case raw do
      nil ->
        nil

      val when is_binary(val) ->
        case Integer.parse(val) do
          {n, ""} when n >= 1 -> n
          _ -> :invalid
        end
    end
  end

  defp send_upstream_artifact(conn, trigger_id, step_key, filename) do
    case WallyWest.Artifacts.open_upstream_stream(trigger_id, step_key, filename) do
      {:ok, %{name: safe_name, size_bytes: 0} = artifact} ->
        conn
        |> put_security_headers()
        |> put_resp_content_type("application/octet-stream", nil)
        |> put_resp_header("content-disposition", ~s(attachment; filename="#{safe_name}"))
        |> put_resp_header("content-length", "0")
        |> put_resp_header("cache-control", "private, no-store")
        |> put_artifact_hash_header(artifact)
        |> send_resp(200, "")

      {:ok, %{name: safe_name, size_bytes: size, stream: stream} = artifact} ->
        conn =
          conn
          |> put_security_headers()
          |> put_resp_content_type("application/octet-stream", nil)
          |> put_resp_header("content-disposition", ~s(attachment; filename="#{safe_name}"))
          |> put_resp_header("content-length", Integer.to_string(size))
          |> put_resp_header("cache-control", "private, no-store")
          |> put_artifact_hash_header(artifact)
          |> send_chunked(200)

        Enum.reduce_while(stream, conn, fn bytes, acc_conn ->
          case chunk(acc_conn, bytes) do
            {:ok, next_conn} -> {:cont, next_conn}
            {:error, _} -> {:halt, acc_conn}
          end
        end)

      {:error, :invalid_artifact_name} ->
        send_error(conn, 422, :invalid_artifact_name)

      {:error, :corrupt_artifact} ->
        send_error(conn, 502, :corrupt_artifact)

      {:error, :not_found} ->
        send_error(conn, 404, :not_found)
    end
  end

  defp build_lease_finish_outcome(body, status) when is_map(body) do
    exit_code = Map.get(body, "exit_code")
    error = Map.get(body, "error")
    log = Map.get(body, "log")
    full_log = Map.get(body, "full_log")
    source_status = Map.get(body, "source_status")
    raw_tests = Map.get(body, "tests")
    raw_outputs = Map.get(body, "outputs")

    with true <- is_nil(exit_code) or is_integer(exit_code),
         true <- is_nil(error) or (is_binary(error) and byte_size(error) <= 128),
         true <- is_nil(log) or is_binary(log),
         true <- is_nil(full_log) or is_binary(full_log),
         true <-
           is_nil(source_status) or source_status in ["open", "pending", "cloned", "failed"],
         {:ok, clean_tests} <- normalize_finish_tests(raw_tests),
         {:ok, clean_outputs} <- normalize_finish_outputs(raw_outputs) do
      outcome =
        %{
          status: status,
          exit_code: exit_code,
          error: error,
          log: log,
          outputs: if(status == "cancelled", do: %{}, else: clean_outputs)
        }
        |> maybe_put_outcome(:full_log, full_log)
        |> maybe_put_outcome(:source_status, source_status)
        |> maybe_put_outcome(:tests, clean_tests)

      {:ok, outcome}
    else
      _ -> :error
    end
  end

  defp normalize_finish_outputs(nil), do: {:ok, %{}}

  defp normalize_finish_outputs(raw)
       when is_map(raw) and not is_struct(raw) and map_size(raw) <= 64 do
    Enum.reduce_while(raw, {:ok, %{}}, fn {k, v}, {:ok, acc} ->
      key = to_string(k)

      cond do
        not WallyWest.Contract.valid_output_key?(key) ->
          {:halt, :error}

        is_binary(v) and byte_size(v) <= 4096 and String.valid?(v) and
            not String.contains?(v, <<0>>) ->
          {:cont, {:ok, Map.put(acc, key, v)}}

        (is_integer(v) or is_float(v) or is_boolean(v)) and byte_size(to_string(v)) <= 4096 ->
          {:cont, {:ok, Map.put(acc, key, to_string(v))}}

        true ->
          {:halt, :error}
      end
    end)
  end

  defp normalize_finish_outputs(_), do: :error

  defp redact_lease_outcome_outputs(lease_id, runner_id, epoch, %{outputs: outs} = outcome)
       when is_map(outs) and map_size(outs) > 0 do
    case WallyWest.Queue.verify_lease(lease_id, runner_id, epoch) do
      {:ok, job} ->
        secrets = pipeline_secret_values(job.pipeline_id)
        Map.put(outcome, :outputs, redact_outputs_map(outs, secrets))

      _ ->
        outcome
    end
  end

  defp redact_lease_outcome_outputs(_lease_id, _runner_id, _epoch, outcome), do: outcome

  defp maybe_put_outcome(map, _key, nil), do: map
  defp maybe_put_outcome(map, key, val), do: Map.put(map, key, val)

  defp normalize_finish_tests(nil), do: {:ok, nil}

  defp normalize_finish_tests(tests) when is_map(tests) and not is_struct(tests) do
    status = Map.get(tests, "status") || Map.get(tests, :status) || "ok"
    total = Map.get(tests, "total") || Map.get(tests, :total) || 0
    failed = Map.get(tests, "failed") || Map.get(tests, :failed) || 0
    errors = Map.get(tests, "errors") || Map.get(tests, :errors) || 0
    skipped = Map.get(tests, "skipped") || Map.get(tests, :skipped) || 0
    failed_cases = Map.get(tests, "failed_cases") || Map.get(tests, :failed_cases) || []
    err = Map.get(tests, "error") || Map.get(tests, :error)

    if status in ["ok", "error", "invalid"] and
         Enum.all?([total, failed, errors, skipped], &(is_integer(&1) and &1 >= 0)) and
         is_list(failed_cases) and length(failed_cases) <= 2000 and
         (is_nil(err) or is_binary(err)) do
      {:ok,
       %{
         status: status,
         total: total,
         failed: failed,
         errors: errors,
         skipped: skipped,
         failed_cases: failed_cases,
         error: err
       }}
    else
      :error
    end
  end

  defp normalize_finish_tests(_), do: :error

  # --- Direct S3 Lease Artifacts, L2 Cache, Autoscaler Demand & Storage Migrate Helpers ---

  defp with_verified_runner_lease(conn, lease_id, fun) when is_function(fun, 3) do
    with_runner_auth(conn, fn runner ->
      body = map_body(conn)

      case extract_lease_epoch_from_body_or_conn(conn, body) do
        {:ok, epoch} ->
          case WallyWest.Queue.verify_lease(lease_id, runner.id, epoch) do
            {:ok, job} ->
              fun.(runner, job, body)

            {:error, :lease_not_found} ->
              send_error(conn, 404, :lease_not_found)

            {:error, :runner_unauthorized} ->
              send_error(conn, 401, :runner_unauthorized)

            {:error, :stale_lease} ->
              send_error(conn, 409, :stale_lease)
          end

        :error ->
          send_error(conn, 422, :unprocessable)
      end
    end)
  end

  defp extract_lease_epoch_from_body_or_conn(conn, body) when is_map(body) do
    case Map.get(body, "lease_epoch") do
      n when is_integer(n) and n >= 1 ->
        {:ok, n}

      nil ->
        conn = fetch_query_params(conn)
        parse_required_lease_epoch(conn)

      _ ->
        :error
    end
  end

  defp handle_lease_artifact_presign(conn, job, body) do
    name = Map.get(body, "name") || Map.get(body, "filename")
    size_bytes = Map.get(body, "size_bytes")
    sha256 = Map.get(body, "sha256")

    case WallyWest.Artifacts.presign_lease_upload(job, name, size_bytes, sha256) do
      {:ok, payload} ->
        send_json_no_store(conn, 200, payload)

      {:error, :artifact_too_large} ->
        send_error(conn, 413, :artifact_too_large)

      {:error, :invalid_artifact_name} ->
        send_error(conn, 422, :invalid_artifact_name)

      {:error, :artifact_sha256_mismatch} ->
        send_error(conn, 422, :artifact_sha256_mismatch)

      {:error, reason} ->
        send_error(conn, 422, reason)
    end
  end

  defp handle_lease_artifact_commit(conn, job, body) do
    name = Map.get(body, "name") || Map.get(body, "filename")
    size_bytes = Map.get(body, "size_bytes")
    sha256 = Map.get(body, "sha256")

    case WallyWest.Artifacts.commit_lease_upload(job, name, size_bytes, sha256) do
      {:ok, artifact_meta} ->
        if fresh_job = WallyWest.get_job(job.id) do
          WallyWest.Events.broadcast(
            "job_updated",
            WallyWest.Events.job_summary(fresh_job)
          )
        end

        send_json_no_store(conn, 200, artifact_meta)

      {:error, :not_found} ->
        send_error(conn, 404, :not_found)

      {:error, :artifact_too_large} ->
        send_error(conn, 413, :artifact_too_large)

      {:error, :invalid_artifact_name} ->
        send_error(conn, 422, :invalid_artifact_name)

      {:error, :artifact_sha256_mismatch} ->
        send_error(conn, 422, :artifact_sha256_mismatch)

      {:error, :service_unavailable} ->
        send_error(conn, 503, :service_unavailable)

      {:error, reason} ->
        send_error(conn, 422, reason)
    end
  end

  defp handle_lease_upstream_artifact_presign(conn, job, body) do
    step_key = Map.get(body, "step_key")
    name = Map.get(body, "name") || Map.get(body, "filename")

    case WallyWest.Artifacts.presign_upstream_download(job.trigger_id, step_key, name) do
      {:ok, payload} ->
        send_json_no_store(conn, 200, payload)

      {:error, :invalid_artifact_name} ->
        send_error(conn, 422, :invalid_artifact_name)

      {:error, :not_found} ->
        send_error(conn, 404, :not_found)

      {:error, reason} ->
        send_error(conn, 422, reason)
    end
  end

  defp handle_lease_cache_presign(conn, job, body) do
    hash = normalize_hex64(Map.get(body, "hash"))
    op = Map.get(body, "op")

    if not WallyWest.Artifacts.safe_segment?(job.pipeline_id) or is_nil(hash) do
      send_error(conn, 422, :unprocessable)
    else
      case op do
        "restore" ->
          case extract_cache_restore_scopes(body) do
            {:ok, scope_ids} ->
              if not WallyWest.ArtifactS3.enabled?() do
                send_json_no_store(conn, 200, %{"direct_s3" => false, "hit" => false})
              else
                case find_first_s3_cache_hit(job.pipeline_id, scope_ids, hash) do
                  {:ok, hit_payload} ->
                    send_json_no_store(conn, 200, hit_payload)

                  :miss ->
                    send_json_no_store(conn, 200, %{"direct_s3" => true, "hit" => false})
                end
              end

            :error ->
              send_error(conn, 422, :unprocessable)
          end

        "save" ->
          max_cache = WallyWest.Cache.max_bytes()
          raw_size = Map.get(body, "size_bytes")
          raw_sha = Map.get(body, "sha256")

          cond do
            lease_job_is_merge_request?(job, body) ->
              send_error(conn, 403, :forbidden)

            not is_nil(raw_size) and (not is_integer(raw_size) or raw_size < 0) ->
              send_error(conn, 422, :unprocessable)

            is_integer(raw_size) and raw_size > max_cache ->
              send_error(conn, 413, :artifact_too_large)

            not is_nil(raw_sha) and is_nil(normalize_hex64(raw_sha)) ->
              send_error(conn, 422, :unprocessable)

            true ->
              case extract_single_cache_scope_id(body) do
                {:ok, sid} ->
                  if not WallyWest.ArtifactS3.enabled?() do
                    send_json_no_store(conn, 200, %{"direct_s3" => false})
                  else
                    cache_key = WallyWest.Cache.s3_object_key(job.pipeline_id, sid, hash)

                    case WallyWest.ArtifactS3.presign_url(:put, cache_key, expires_in: 300) do
                      {:ok, %{"url" => up_url, "expires_in" => ttl}} ->
                        send_json_no_store(conn, 200, %{
                          "direct_s3" => true,
                          "scope_id" => sid,
                          "object_key" => cache_key,
                          "upload_url" => up_url,
                          "expires_in" => ttl,
                          "max_bytes" => max_cache
                        })

                      _ ->
                        send_json_no_store(conn, 200, %{"direct_s3" => false})
                    end
                  end

                :error ->
                  send_error(conn, 422, :unprocessable)
              end
          end

        _ ->
          send_error(conn, 422, :unprocessable)
      end
    end
  end

  defp handle_lease_cache_commit(conn, job, body) do
    hash = normalize_hex64(Map.get(body, "hash"))
    sha = normalize_hex64(Map.get(body, "sha256"))
    raw_size = Map.get(body, "size_bytes")
    max_cache = WallyWest.Cache.max_bytes()

    cond do
      lease_job_is_merge_request?(job, body) ->
        send_error(conn, 403, :forbidden)

      not WallyWest.Artifacts.safe_segment?(job.pipeline_id) or is_nil(hash) or is_nil(sha) ->
        send_error(conn, 422, :unprocessable)

      not is_nil(raw_size) and (not is_integer(raw_size) or raw_size < 0) ->
        send_error(conn, 422, :unprocessable)

      is_integer(raw_size) and raw_size > max_cache ->
        send_error(conn, 413, :artifact_too_large)

      not WallyWest.ArtifactS3.enabled?() ->
        send_error(conn, 503, :service_unavailable)

      true ->
        case extract_single_cache_scope_id(body) do
          {:ok, sid} ->
            cache_key = WallyWest.Cache.s3_object_key(job.pipeline_id, sid, hash)

            case WallyWest.ArtifactS3.head_object(cache_key) do
              {:error, :not_found} ->
                send_error(conn, 404, :not_found)

              {:ok, %{size_bytes: actual_size}} when actual_size > max_cache ->
                send_error(conn, 413, :artifact_too_large)

              {:ok, %{size_bytes: actual_size}}
              when is_integer(raw_size) and actual_size != raw_size ->
                send_error(conn, 422, :unprocessable)

              {:ok, %{size_bytes: actual_size}} ->
                case WallyWest.ArtifactS3.put_binary(cache_key <> ".sha256", sha <> "\n") do
                  {:error, _} ->
                    send_error(conn, 503, :service_unavailable)

                  _ ->
                    send_json_no_store(conn, 200, %{
                      "committed" => true,
                      "scope_id" => sid,
                      "hash" => hash,
                      "object_key" => cache_key,
                      "size_bytes" => actual_size,
                      "sha256" => sha
                    })
                end

              {:error, _} ->
                send_error(conn, 503, :service_unavailable)
            end

          :error ->
            send_error(conn, 422, :unprocessable)
        end
    end
  end

  defp find_first_s3_cache_hit(_pipeline_id, [], _hash), do: :miss

  defp find_first_s3_cache_hit(pipeline_id, [sid | rest], hash) do
    cache_key = WallyWest.Cache.s3_object_key(pipeline_id, sid, hash)
    max_cache = WallyWest.Cache.max_bytes()

    with {:ok, raw_sha} when is_binary(raw_sha) <-
           WallyWest.ArtifactS3.get_object(cache_key <> ".sha256"),
         sha when is_binary(sha) <- normalize_hex64(raw_sha),
         {:ok, %{size_bytes: size}} when size <= max_cache <-
           WallyWest.ArtifactS3.head_object(cache_key),
         {:ok, %{"url" => dl_url, "expires_in" => ttl}} <-
           WallyWest.ArtifactS3.presign_url(:get, cache_key, expires_in: 300) do
      {:ok,
       %{
         "direct_s3" => true,
         "hit" => true,
         "scope_id" => sid,
         "object_key" => cache_key,
         "download_url" => dl_url,
         "sha256" => sha,
         "size_bytes" => size,
         "expires_in" => ttl
       }}
    else
      _ ->
        find_first_s3_cache_hit(pipeline_id, rest, hash)
    end
  end

  defp extract_cache_restore_scopes(body) when is_map(body) do
    cond do
      is_list(body["scopes"]) and body["scopes"] != [] and length(body["scopes"]) <= 8 ->
        normalized =
          Enum.reduce_while(body["scopes"], {:ok, []}, fn item, {:ok, acc} ->
            case coerce_cache_scope_item(item) do
              {:ok, sid} -> {:cont, {:ok, [sid | acc]}}
              :error -> {:halt, :error}
            end
          end)

        case normalized do
          {:ok, rev} -> {:ok, rev |> Enum.reverse() |> Enum.uniq()}
          :error -> :error
        end

      Map.has_key?(body, "scope_id") or Map.has_key?(body, "branch") ->
        case extract_single_cache_scope_id(body) do
          {:ok, sid} -> {:ok, [sid]}
          :error -> :error
        end

      true ->
        :error
    end
  end

  defp extract_single_cache_scope_id(body) when is_map(body) do
    cond do
      Map.has_key?(body, "scope_id") ->
        case body["scope_id"] do
          s when is_binary(s) ->
            if WallyWest.Cache.valid_scope_id?(s), do: {:ok, s}, else: :error

          _ ->
            :error
        end

      Map.has_key?(body, "scope") ->
        coerce_cache_scope_item(body["scope"])

      Map.has_key?(body, "branch") ->
        case body["branch"] do
          nil -> {:ok, "default"}
          b when is_binary(b) -> {:ok, WallyWest.Cache.scope_id(b)}
          _ -> :error
        end

      true ->
        {:ok, "default"}
    end
  end

  defp coerce_cache_scope_item(nil), do: {:ok, "default"}

  defp coerce_cache_scope_item(item) when is_binary(item) do
    if WallyWest.Cache.valid_scope_id?(item) do
      {:ok, item}
    else
      {:ok, WallyWest.Cache.scope_id(item)}
    end
  end

  defp coerce_cache_scope_item(_), do: :error

  defp lease_job_is_merge_request?(job, body) do
    trigger =
      if is_binary(job.trigger_id) and Process.whereis(WallyWest.Queue) != nil do
        WallyWest.Queue.get_trigger(job.trigger_id)
      else
        nil
      end

    trig_event =
      if is_map(trigger) do
        Map.get(trigger, :event) ||
          (is_map(Map.get(trigger, :env)) && Map.get(trigger.env, "WALLY_EVENT"))
      else
        nil
      end

    trig_event == "merge_request" or Map.get(body, "event") == "merge_request"
  end

  defp normalize_hex64(val) when is_binary(val) do
    clean = val |> String.trim() |> String.downcase()
    if WallyWest.Cache.valid_hash?(clean), do: clean, else: nil
  end

  defp normalize_hex64(_), do: nil

  defp with_autoscaler_demand_auth(conn, fun) when is_function(fun, 0) do
    case bearer_token(req_header(conn, "authorization")) do
      {:ok, provided} ->
        metrics_tok = blank_env("WALLY_METRICS_TOKEN")

        cond do
          is_binary(metrics_tok) and secure_eq?(provided, metrics_tok) ->
            fun.()

          WallyWest.Runners.verify_bootstrap_token(provided) == :ok ->
            fun.()

          true ->
            authorize_autoscaler_demand_via_ctx(conn, fun)
        end

      :error ->
        authorize_autoscaler_demand_via_ctx(conn, fun)
    end
  end

  defp authorize_autoscaler_demand_via_ctx(conn, fun) do
    case resolve_auth_context(conn) do
      {:ok, %{method: "plugin_key"} = ctx} ->
        plugin_id = get_in(ctx, [:principal, "plugin_id"])
        hdr_pid = blank_param(req_header(conn, "x-wally-plugin-id"))

        cond do
          is_binary(hdr_pid) and hdr_pid != plugin_id ->
            send_plugin_error(
              conn,
              403,
              "plugin_scope_denied",
              "X-Wally-Plugin-Id diverge da API key"
            )

          permission_allowed?(ctx, :runners_read) ->
            fun.()

          true ->
            send_plugin_error(
              conn,
              403,
              "plugin_scope_denied",
              "plugin não possui permissão runners:read"
            )
        end

      {:ok, ctx} ->
        if permission_allowed?(ctx, :runners_read) or permission_allowed?(ctx, :read) do
          fun.()
        else
          send_error(conn, 403, :forbidden)
        end

      {:error, status, reason} ->
        send_auth_error(conn, status, reason)
    end
  end

  defp safe_queued_demand_by_tags do
    if Process.whereis(WallyWest.Queue) != nil and
         Code.ensure_loaded?(WallyWest.Queue) and
         function_exported?(WallyWest.Queue, :queued_demand_by_tags, 0) do
      apply(WallyWest.Queue, :queued_demand_by_tags, [])
    else
      WallyWest.list_jobs()
      |> Enum.reduce(%{}, fn job, acc ->
        if Map.get(job, :status) == "queued" and Map.get(job, :superseded, false) != true do
          tags =
            job
            |> Map.get(:runs_on, [])
            |> List.wrap()
            |> Enum.map(&to_string/1)
            |> Enum.reject(&(&1 == ""))
            |> Enum.uniq()
            |> Enum.sort()

          key = if tags == [], do: "any", else: Enum.join(tags, ",")
          Map.update(acc, key, 1, &(&1 + 1))
        else
          acc
        end
      end)
    end
  rescue
    _ -> %{}
  end

  defp compute_demand_total(buckets) when is_map(buckets) do
    Enum.reduce(buckets, 0, fn {_k, v}, acc ->
      if is_integer(v) and v > 0, do: acc + v, else: acc
    end)
  end

  defp compute_demand_total(buckets) when is_list(buckets) do
    Enum.reduce(buckets, 0, fn
      %{} = item, acc ->
        cnt =
          Map.get(item, :queued) || Map.get(item, "queued") ||
            Map.get(item, :count) || Map.get(item, "count") || 0

        if is_integer(cnt) and cnt > 0, do: acc + cnt, else: acc

      _, acc ->
        acc
    end)
  end

  defp compute_demand_total(_), do: 0

  defp sanitize_demand_buckets_for_json(buckets) when is_map(buckets) do
    Map.new(buckets, fn
      {[], v} ->
        {"any", v}

      {k, v} when is_list(k) ->
        tags = k |> Enum.map(&to_string/1) |> Enum.reject(&(&1 == "")) |> Enum.sort()
        {if(tags == [], do: "any", else: Enum.join(tags, ",")), v}

      {k, v} ->
        {to_string(k), v}
    end)
  end

  defp sanitize_demand_buckets_for_json(buckets), do: buckets

  defp safe_storage_driver_atom do
    if Code.ensure_loaded?(WallyWest.Storage) and
         function_exported?(WallyWest.Storage, :driver, 0) do
      WallyWest.Storage.driver()
    else
      :dets
    end
  rescue
    _ -> :dets
  end

  defp parse_storage_migrate_opts(body) when is_map(body) do
    raw_from = Map.get(body, "from", "dets")
    raw_to = Map.get(body, "to", "postgres")
    has_db_url? = Map.has_key?(body, "database_url")
    raw_db_url = Map.get(body, "database_url")

    from_ok? = is_binary(raw_from) and String.downcase(String.trim(raw_from)) == "dets"

    to_ok? =
      is_binary(raw_to) and String.downcase(String.trim(raw_to)) in ["postgres", "postgresql"]

    db_url_ok? = not has_db_url? or is_nil(raw_db_url) or is_binary(raw_db_url)

    if from_ok? and to_ok? and db_url_ok? do
      opts =
        case blank_param(raw_db_url) do
          url when is_binary(url) -> [database_url: url]
          nil -> []
        end

      {:ok, opts}
    else
      {:error, :unprocessable}
    end
  end

  defp parse_storage_migrate_opts(_), do: {:error, :unprocessable}

  defp format_migration_error(detail) when is_binary(detail), do: detail
  defp format_migration_error(detail) when is_atom(detail), do: Atom.to_string(detail)
  defp format_migration_error(detail), do: inspect(detail)

  # --- Plugin SDK v0.8.0 Helpers ---

  defp send_auth_error(conn, status, reason)
       when reason in [:plugin_disabled, :rate_limited] do
    conn =
      if reason == :rate_limited do
        put_resp_header(conn, "retry-after", "10")
      else
        conn
      end

    send_plugin_error(conn, status, Atom.to_string(reason), Atom.to_string(reason))
  end

  defp send_auth_error(conn, status, reason), do: send_error(conn, status, reason)

  defp send_plugin_error(conn, status, code, message, extra \\ %{}) do
    payload = Map.merge(%{"error" => code, "message" => message}, extra)
    send_json_no_store(conn, status, payload)
  end

  defp resolve_plugin_key_auth(conn, token) do
    ip_str = conn.remote_ip |> :inet.ntoa() |> List.to_string()

    case WallyWest.PluginHost.verify_api_key(token, ip_str) do
      {:ok, ctx} ->
        plugin_id = ctx.principal["plugin_id"]

        case req_header(conn, "x-wally-on-behalf-of") |> String.trim() do
          "" ->
            {:ok, ctx}

          obo_jwt ->
            case WallyWest.PluginHost.lookup_delegation(obo_jwt, plugin_id) do
              {:ok, %{ctx_snapshot: snap, perms: perms, sub: sub, jti: jti}} ->
                {:ok,
                 ctx
                 |> Map.put(:obo_snapshot, snap)
                 |> Map.put(:obo_perms, perms)
                 |> Map.put(:obo_sub, sub)
                 |> Map.put(:obo_jti, jti)}

              {:error, _} ->
                {:error, 401, :unauthorized}
            end
        end

      {:error, status, reason} ->
        {:error, status, reason}
    end
  end

  defp valid_gzip_content_type?(conn) do
    ct =
      conn
      |> req_header("content-type")
      |> String.split(";", parts: 2)
      |> hd()
      |> String.trim()
      |> String.downcase()

    ct == "application/gzip"
  end

  defp read_plugin_package_body(conn) do
    read_plugin_package_loop(conn, [], 0, 5_242_880)
  end

  defp read_plugin_package_loop(conn, acc, total, max_bytes) do
    case Plug.Conn.read_body(conn, length: max_bytes - total + 1, read_timeout: 15_000) do
      {:ok, chunk, next_conn} ->
        if total + byte_size(chunk) > max_bytes do
          {:error, :package_too_large}
        else
          {:ok, [chunk | acc] |> Enum.reverse() |> IO.iodata_to_binary(), next_conn}
        end

      {:more, chunk, next_conn} ->
        if total + byte_size(chunk) > max_bytes do
          {:error, :package_too_large}
        else
          read_plugin_package_loop(next_conn, [chunk | acc], total + byte_size(chunk), max_bytes)
        end

      {:error, :timeout} ->
        {:error, :timeout}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp plugin_audit_actor(conn, ctx) do
    base = WallyWest.Audit.actor_from_ctx(ctx)
    claimed = blank_param(req_header(conn, "x-wally-actor"))

    cond do
      is_binary(claimed) and is_map(base) ->
        Map.put(base, "claimed_actor", String.slice(claimed, 0, 80))

      is_binary(claimed) ->
        %{"actor" => base, "claimed_actor" => String.slice(claimed, 0, 80)}

      true ->
        base
    end
  end

  defp send_plugin_asset(conn, id, sha, segments) when is_list(segments) do
    if Enum.any?(segments, fn s ->
         s in ["", ".", ".."] or String.contains?(s, ["/", "\\", <<0>>]) or
           String.starts_with?(s, ".")
       end) do
      send_plugin_error(conn, 404, "plugin_not_found", "asset não encontrado")
    else
      rel_path = Enum.join(segments, "/")

      if rel_path in ["wally-plugin.json", ".pkg.sha256"] do
        send_plugin_error(conn, 404, "plugin_not_found", "asset não encontrado")
      else
        case WallyWest.PluginHost.lookup_asset(id, sha, rel_path) do
          {:ok, %{body: body, content_type: ct, sha256: file_sha}} ->
            etag = ~s("#{file_sha}")

            conn =
              conn
              |> put_resp_header("content-security-policy", "sandbox; default-src 'none'")
              |> put_resp_header("x-content-type-options", "nosniff")
              |> put_resp_header("x-frame-options", "DENY")
              |> put_resp_header("referrer-policy", "no-referrer")
              |> put_resp_header("cache-control", "public, max-age=86400")
              |> put_resp_header("etag", etag)
              |> put_resp_header("content-type", ct)

            if req_header(conn, "if-none-match") == etag do
              send_resp(conn, 304, "")
            else
              send_resp(conn, 200, body)
            end

          {:error, :not_found} ->
            send_plugin_error(conn, 404, "plugin_not_found", "asset não encontrado")
        end
      end
    end
  end

  defp send_plugin_shell(conn, id, sha) do
    case WallyWest.PluginHost.lookup_shell(id, sha) do
      {:ok, %{id: safe_id, pkg_sha256: safe_sha, html: html}} ->
        shell_csp = build_shell_csp(conn, safe_id, safe_sha)

        # E-05: override de X-Frame-Options/frame-ancestors EXCLUSIVAMENTE neste handler 200.
        conn
        |> put_resp_header("content-security-policy", shell_csp)
        |> put_resp_header("x-frame-options", "SAMEORIGIN")
        |> put_resp_header("x-content-type-options", "nosniff")
        |> put_resp_header("referrer-policy", "no-referrer")
        |> put_resp_header(
          "permissions-policy",
          "camera=(), microphone=(), geolocation=(), payment=(), usb=()"
        )
        |> put_resp_header("cache-control", "no-cache")
        |> put_resp_content_type("text/html")
        |> resp(200, html)
        |> send_resp()

      {:error, :not_found} ->
        # 404 sai com put_security_headers() padrão (DENY / frame-ancestors 'none') — T-10!
        send_plugin_error(conn, 404, "plugin_not_found", "shell de plugin não encontrado")
    end
  end

  defp build_shell_csp(conn, id, sha) do
    origin =
      case blank_env("WALLY_PUBLIC_ORIGIN") do
        val when is_binary(val) -> val
        _ -> derive_request_origin(conn)
      end

    clean = String.trim_trailing(origin, "/")
    sdk_p = "#{clean}/sdk/"
    assets_p = "#{clean}/plugin-assets/#{id}/#{sha}/"
    fonts_p = "#{clean}/fonts/"

    Enum.join(
      [
        "sandbox allow-scripts",
        "default-src 'none'",
        "script-src #{sdk_p} #{assets_p}",
        "style-src #{sdk_p} #{assets_p}",
        "img-src #{assets_p} data:",
        "font-src #{fonts_p} #{assets_p}",
        "connect-src 'none'",
        "frame-src 'none'",
        "object-src 'none'",
        "base-uri 'none'",
        "form-action 'none'",
        "frame-ancestors 'self'"
      ],
      "; "
    )
  end

  defp derive_request_origin(conn) do
    scheme = if https_request?(conn), do: "https", else: "http"
    host_regex = ~r/\A[a-zA-Z0-9._:\[\]-]{1,255}\z/

    case req_header(conn, "host") do
      host_hdr when is_binary(host_hdr) ->
        trimmed = String.trim(host_hdr)

        if Regex.match?(host_regex, trimmed) do
          "#{scheme}://#{trimmed}"
        else
          fallback_origin(scheme, conn.host, conn.port, host_regex)
        end

      _ ->
        fallback_origin(scheme, conn.host, conn.port, host_regex)
    end
  end

  defp fallback_origin(scheme, host, port, host_regex) do
    safe_host =
      if is_binary(host) and Regex.match?(host_regex, host) do
        host
      else
        "localhost"
      end

    default_port = if scheme == "https", do: 443, else: 80

    if is_integer(port) and port > 0 and port != default_port do
      "#{scheme}://#{safe_host}:#{port}"
    else
      "#{scheme}://#{safe_host}"
    end
  end

  defp enrich_run_duration(run, run_jobs, secret_values)
       when is_map(run) and is_list(run_jobs) and is_list(secret_values) do
    active = Enum.reject(run_jobs, &(Map.get(&1, :superseded, false) == true))
    by_id = Map.new(active, &{&1.id, &1})

    total_ms =
      Enum.reduce(active, 0, fn j, acc ->
        case WallyWest.Queue.duration_ms(j) do
          ms when is_integer(ms) and ms > 0 -> acc + ms
          _ -> acc
        end
      end)

    steps =
      case Map.get(run, :steps) do
        list when is_list(list) ->
          Enum.map(list, fn step ->
            job = Map.get(by_id, Map.get(step, :job_id))

            step
            |> Map.put(:duration_ms, if(job, do: WallyWest.Queue.duration_ms(job), else: nil))
            |> Map.update(:outputs, %{}, &redact_outputs_map(&1, secret_values))
          end)

        other ->
          other
      end

    redacted_run_outputs =
      case Map.get(run, :outputs) do
        m when is_map(m) ->
          Map.new(m, fn {sk, kv} -> {to_string(sk), redact_outputs_map(kv, secret_values)} end)

        _ ->
          %{}
      end

    run
    |> Map.put(:duration_ms, total_ms)
    |> Map.put(:outputs, redacted_run_outputs)
    |> Map.put(:steps, steps)
  end

  defp build_pipeline_secret_values_cache(pipeline_ids) when is_list(pipeline_ids) do
    pipeline_ids
    |> Enum.uniq()
    |> Enum.reduce(%{}, fn pid, acc ->
      if is_binary(pid) and pid != "" do
        Map.put(acc, pid, pipeline_secret_values(pid))
      else
        acc
      end
    end)
  end

  defp pipeline_secret_values(pipeline_id) when is_binary(pipeline_id) and pipeline_id != "" do
    pipeline = WallyWest.Queue.get_pipeline(pipeline_id)

    ws_id =
      WallyWest.Workspaces.normalize_workspace_id(pipeline && Map.get(pipeline, :workspace_id))

    context = %{
      workspace_id: ws_id,
      pipeline_id: pipeline_id,
      pipeline_name: pipeline && Map.get(pipeline, :name),
      branch: nil,
      event: nil
    }

    WallyWest.Integrations.secret_records_for(context, System.get_env())
    |> Enum.flat_map(fn rec ->
      val = Map.get(rec, :value) || Map.get(rec, "value")
      if is_binary(val) and val != "", do: [val], else: []
    end)
    |> Enum.uniq()
  rescue
    _ -> []
  end

  defp pipeline_secret_values(_), do: []

  defp redact_job_view_outputs(%{} = job_view, secret_values) when is_list(secret_values) do
    case Map.get(job_view, :outputs) do
      outs when is_map(outs) ->
        Map.put(job_view, :outputs, redact_outputs_map(outs, secret_values))

      _ ->
        Map.put(job_view, :outputs, %{})
    end
  end

  defp redact_outputs_map(outs, secret_values) when is_map(outs) and is_list(secret_values) do
    if secret_values == [] or map_size(outs) == 0 do
      outs
    else
      Map.new(outs, fn {k, v} ->
        str = to_string(v)
        {to_string(k), WallyWest.Scm.redact(str, secret_values)}
      end)
    end
  end

  defp redact_outputs_map(_, _), do: %{}

  defp format_pipeline_request(input, query_style) do
    with {:ok, raw_candidate, body_style} <- extract_format_candidate_and_style(input),
         {:ok, style_atom, style_str} <- resolve_format_style(body_style || query_style),
         {:ok, parsed} <- WallyWest.Contract.parse_pipeline(raw_candidate),
         :ok <- WallyWest.Templates.assert_pipeline_steps(parsed.steps) do
      clean_ordered = WallyWest.Contract.to_clean_wally_ordered(raw_candidate, style: style_atom)
      formatted_json = Jason.encode!(clean_ordered, pretty: true)

      {:ok,
       %{
         "valid" => true,
         "style" => style_str,
         "definition" => clean_ordered,
         "formatted_json" => formatted_json
       }}
    end
  end

  defp extract_format_candidate_and_style(raw) when is_binary(raw) do
    case WallyWest.Jsonc.decode_ordered(raw) do
      {:ok, ordered} -> extract_format_candidate_and_style(ordered)
      _ -> {:error, :invalid_jsonc}
    end
  end

  defp extract_format_candidate_and_style(%Jason.OrderedObject{values: values}) do
    body_style = ordered_lookup(values, "style")

    stripped = %Jason.OrderedObject{
      values: Enum.reject(values, fn {k, _} -> to_string(k) == "style" end)
    }

    has_jobs_or_steps? =
      ordered_has_key?(stripped.values, "jobs") or ordered_has_key?(stripped.values, "steps")

    cond do
      not has_jobs_or_steps? and is_binary(ordered_lookup(stripped.values, "raw")) ->
        case WallyWest.Jsonc.decode_ordered(ordered_lookup(stripped.values, "raw")) do
          {:ok, inner_ord} ->
            {:ok, unwrap_ordered_pipeline_envelope(inner_ord), body_style}

          _ ->
            {:error, :invalid_jsonc}
        end

      not has_jobs_or_steps? and is_binary(ordered_lookup(stripped.values, "content")) ->
        case WallyWest.Jsonc.decode_ordered(ordered_lookup(stripped.values, "content")) do
          {:ok, inner_ord} ->
            {:ok, unwrap_ordered_pipeline_envelope(inner_ord), body_style}

          _ ->
            {:error, :invalid_jsonc}
        end

      true ->
        {:ok, unwrap_ordered_pipeline_envelope(stripped), body_style}
    end
  end

  defp extract_format_candidate_and_style(map) when is_map(map) and not is_struct(map) do
    body_style = Map.get(map, "style") || Map.get(map, :style)
    stripped = map |> Map.delete("style") |> Map.delete(:style)

    has_jobs_or_steps? =
      Map.has_key?(stripped, "jobs") or Map.has_key?(stripped, :jobs) or
        Map.has_key?(stripped, "steps") or Map.has_key?(stripped, :steps)

    raw_text =
      Map.get(stripped, "raw") || Map.get(stripped, :raw) ||
        Map.get(stripped, "content") || Map.get(stripped, :content)

    cond do
      not has_jobs_or_steps? and is_binary(raw_text) ->
        case WallyWest.Jsonc.decode_ordered(raw_text) do
          {:ok, inner_ord} -> {:ok, unwrap_ordered_pipeline_envelope(inner_ord), body_style}
          _ -> {:error, :invalid_jsonc}
        end

      is_map(Map.get(stripped, "pipeline")) ->
        {:ok, Map.get(stripped, "pipeline"), body_style}

      true ->
        {:ok, stripped, body_style}
    end
  end

  defp extract_format_candidate_and_style(_), do: {:error, :invalid_pipeline}

  defp unwrap_ordered_pipeline_envelope(%Jason.OrderedObject{values: values} = ord) do
    has_name? = ordered_has_key?(values, "name")

    case ordered_lookup(values, "pipeline") do
      %Jason.OrderedObject{} = inner when not has_name? -> inner
      inner when is_map(inner) and not has_name? -> inner
      _ -> ord
    end
  end

  defp unwrap_ordered_pipeline_envelope(other), do: other

  defp ordered_lookup(values, target_key) when is_list(values) do
    case Enum.find(values, fn {k, _} -> to_string(k) == target_key end) do
      {_, val} -> val
      nil -> nil
    end
  end

  defp ordered_has_key?(values, target_key) when is_list(values) do
    Enum.any?(values, fn {k, _} -> to_string(k) == target_key end)
  end

  defp resolve_format_style(nil), do: {:ok, :jobs, "jobs"}
  defp resolve_format_style(""), do: {:ok, :jobs, "jobs"}
  defp resolve_format_style(:jobs), do: {:ok, :jobs, "jobs"}
  defp resolve_format_style(:steps), do: {:ok, :steps, "steps"}

  defp resolve_format_style(raw) when is_binary(raw) do
    case raw |> String.trim() |> String.downcase() do
      "" -> {:ok, :jobs, "jobs"}
      "jobs" -> {:ok, :jobs, "jobs"}
      "steps" -> {:ok, :steps, "steps"}
      _ -> {:error, :invalid_format_style}
    end
  end

  defp resolve_format_style(_), do: {:error, :invalid_format_style}

  defp send_sdk_asset(conn, file) when file in ["wally-plugin-sdk.js", "wally-plugin-ui.css"] do
    dir = WallyWest.ui_dir()

    ct =
      case file do
        "wally-plugin-sdk.js" -> "text/javascript; charset=utf-8"
        "wally-plugin-ui.css" -> "text/css; charset=utf-8"
      end

    with true <- WallyWest.serve_ui?() and is_binary(dir),
         sdk_dir = Path.join(dir, "sdk"),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(sdk_dir),
         sdk_path = Path.join(sdk_dir, file),
         {:ok, %File.Stat{type: :regular}} <- File.lstat(sdk_path),
         {:ok, body} <- File.read(sdk_path) do
      conn
      |> put_security_headers()
      |> put_resp_header("content-type", ct)
      |> put_resp_header("cache-control", "no-store")
      |> send_resp(200, body)
    else
      _ -> send_error(conn, 404, :not_found)
    end
  end

  defp send_sdk_asset(conn, _other), do: send_error(conn, 404, :not_found)
end
