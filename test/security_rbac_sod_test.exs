defmodule WallyWest.SecurityRbacSodTest do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias WallyWest.Auth.Salus
  alias WallyWest.Router

  @opts Router.init([])
  @password "SalusPqc!2026"

  defmodule RbacSodSalusPlug do
    use Plug.Router
    plug(:match)
    plug(Plug.Parsers, parsers: [:json], pass: ["application/json"], json_decoder: Jason)
    plug(:dispatch)

    @sessions :rbac_sod_salus_sessions
    @users :rbac_sod_salus_users
    @tenant "0193cf80-0000-7000-8000-000000000000"

    def reset do
      ensure(@sessions)
      ensure(@users)
      :ets.delete_all_objects(@sessions)
      :ets.delete_all_objects(@users)

      [
        %{
          "principal_id" => "0193cf80-0050-7000-8000-000000000050",
          "email" => "admin@example.internal",
          "display_name" => "Admin",
          "direct_roles" => ["wally:admin"]
        },
        %{
          "principal_id" => "0193cf80-0051-7000-8000-000000000051",
          "email" => "noroles@example.internal",
          "display_name" => "No Roles User",
          "direct_roles" => []
        },
        %{
          "principal_id" => "0193cf80-0052-7000-8000-000000000052",
          "email" => "writer-read-a@example.internal",
          "display_name" => "Writer With Read Only On A",
          "direct_roles" => ["wally:pipelines:write", "wally:pipeline:a:read"]
        },
        %{
          "principal_id" => "0193cf80-0053-7000-8000-000000000053",
          "email" => "writer-op-a@example.internal",
          "display_name" => "Writer With Operate On A",
          "direct_roles" => [
            "wally:pipelines:write",
            "wally:operator",
            "wally:release",
            "wally:pipeline:a:read",
            "wally:pipeline:a:operate"
          ]
        },
        %{
          "principal_id" => "0193cf80-0054-7000-8000-000000000054",
          "email" => "Author.Mixed@Example.Internal",
          "display_name" => "Mixed Case Author",
          "direct_roles" => ["wally:operator", "wally:release", "wally:pipelines:write"]
        },
        %{
          "principal_id" => "0193cf80-0055-7000-8000-000000000055",
          "email" => "reviewer@example.internal",
          "display_name" => "Reviewer",
          "direct_roles" => ["wally:operator", "wally:release"]
        },
        %{
          "principal_id" => "0193cf80-0056-7000-8000-000000000056",
          "email" => "viewer@example.internal",
          "display_name" => "Viewer Only",
          "direct_roles" => ["wally:viewer"]
        },
        %{
          "principal_id" => "0193cf80-0057-7000-8000-000000000057",
          "email" => "vault@example.internal",
          "display_name" => "Vault Manager",
          "direct_roles" => ["wally:vault:manage"]
        }
      ]
      |> Enum.each(fn u ->
        rec =
          u
          |> Map.put("tenant_id", @tenant)
          |> Map.put("status", "active")
          |> Map.put("mfa_totp_enabled", false)

        :ets.insert(@users, {rec["principal_id"], rec})
      end)

      :ok
    end

    post "/t/default/authn/login" do
      ensure(@sessions)
      ensure(@users)
      email = conn.body_params["email"]
      password = conn.body_params["password"]
      user = find_user(email)

      if password == "SalusPqc!2026" and is_map(user) do
        raw_sid = "phantom_" <> Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
        :ets.insert(@sessions, {raw_sid, user["principal_id"]})

        conn
        |> put_resp_header(
          "set-cookie",
          "sovereign_iam_sid=#{raw_sid}; Path=/; HttpOnly; SameSite=Strict; Max-Age=28800"
        )
        |> put_resp_content_type("application/json")
        |> send_resp(200, Jason.encode!(principal(user)))
      else
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(401, Jason.encode!(%{"error" => "UNAUTHORIZED"}))
      end
    end

    get "/t/default/authn/me" do
      ensure(@sessions)
      ensure(@users)

      with sid when is_binary(sid) <- sid_from(conn),
           [{^sid, pid}] <- :ets.lookup(@sessions, sid),
           [{^pid, user}] <- :ets.lookup(@users, pid) do
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(200, Jason.encode!(principal(user)))
      else
        _ ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(401, Jason.encode!(%{"error" => "UNAUTHORIZED"}))
      end
    end

    match _ do
      send_resp(conn, 404, "not found")
    end

    defp principal(user) do
      %{
        "principal_id" => user["principal_id"],
        "tenant_id" => user["tenant_id"],
        "email" => user["email"],
        "display_name" => user["display_name"],
        "amr" => ["pwd"],
        "mfa_totp_enabled" => false,
        "direct_roles" => user["direct_roles"],
        "transport_pqc_suite" => "X25519MLKEM768"
      }
    end

    defp find_user(email) when is_binary(email) do
      down = String.downcase(email)

      @users
      |> :ets.tab2list()
      |> Enum.find_value(fn {_id, u} ->
        if String.downcase(u["email"]) == down, do: u
      end)
    end

    defp find_user(_), do: nil

    defp sid_from(conn) do
      conn
      |> get_req_header("cookie")
      |> List.first()
      |> to_string()
      |> String.split(";")
      |> Enum.map(&String.trim/1)
      |> Enum.find_value(fn
        "sovereign_iam_sid=" <> sid -> sid
        _ -> nil
      end)
    end

    defp ensure(table) do
      case :ets.whereis(table) do
        :undefined ->
          try do
            :ets.new(table, [:named_table, :public, :set])
          rescue
            ArgumentError -> table
          end

        tid ->
          tid
      end
    end
  end

  @app_keys [
    :sandbox_fun,
    :oci_runtime,
    :audit_max_bytes,
    :audit_path,
    :scm_object_dir,
    :artifact_dir,
    :s3_http_fun,
    :euid_override,
    :egid_override,
    :step_helper_path,
    :su_exec_path,
    :egress_bind_plan,
    :egress_allowlist,
    :gitlab_http_fun,
    :gitlab_status_http_fun,
    :gitlab_status_token,
    :public_url,
    :commit_status_max_queue,
    :commit_status_backoff,
    :retention_runs
  ]

  @env_keys ~w(
    WALLY_ADMIN_TOKEN
    WALLY_STEP_USER
    WALLY_PUBLIC_URL
    WALLY_SALUS_ISSUER_URL
    WALLY_SALUS_CLIENT_ID
    WALLY_SALUS_CLIENT_SECRET
    WALLY_SALUS_AUDIENCE
    WALLY_SALUS_REQUIRED
    WALLY_ARTIFACT_S3_ENDPOINT
    WALLY_ARTIFACT_S3_BUCKET
    WALLY_ARTIFACT_S3_ACCESS_KEY
    WALLY_ARTIFACT_S3_SECRET_KEY
  )

  setup do
    saved_app = Map.new(@app_keys, &{&1, Application.fetch_env(:wally_west, &1)})
    saved_env = Map.new(@env_keys, &{&1, System.get_env(&1)})

    Enum.each(@app_keys, &Application.delete_env(:wally_west, &1))
    Enum.each(@env_keys, &System.delete_env/1)

    stop_jobs()
    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()
    WallyWest.Integrations.reset()
    WallyWest.Audit.reset()
    WallyWest.CommitStatus.reset()
    Salus.reset_cache()

    on_exit(fn ->
      stop_jobs()

      Enum.each(saved_app, fn
        {k, :error} -> Application.delete_env(:wally_west, k)
        {k, {:ok, v}} -> Application.put_env(:wally_west, k, v)
      end)

      Enum.each(saved_env, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
      WallyWest.Integrations.reset()
      WallyWest.Audit.reset()
      WallyWest.CommitStatus.reset()
      Salus.reset_cache()
    end)

    :ok
  end

  describe "H5 — SEC-G20-01 + SEC-G15-01 + SEC-G11-01 + G-08" do
    test "sessão Salus com roles == [] falha fechada (403) em leitura, escrita, vault e IAM; scopeless bearer não vê pipelines com ACL" do
      start_salus!()
      admin = login_cookie("admin@example.internal")
      noroles = login_cookie("noroles@example.internal")

      public_pipe = create_pipeline_as(admin, %{"name" => "pub-h5", "steps" => [noop_step()]})

      acl_pipe =
        create_pipeline_as(admin, %{
          "name" => "restricted-h5",
          "steps" => [noop_step()],
          "acl" => %{
            "read" => ["wally:pipeline:a:read"],
            "operate" => ["wally:pipeline:a:operate"]
          }
        })

      for {method, path, body} <- [
            {:get, "/api/v1/pipelines", nil},
            {:get, "/api/v1/pipelines/#{public_pipe["id"]}", nil},
            {:get, "/api/v1/pipelines/#{acl_pipe["id"]}", nil},
            {:post, "/api/v1/pipelines", %{"name" => "evil", "steps" => [noop_step()]}},
            {:get, "/api/v1/secrets", nil},
            {:get, "/api/v1/auth/users", nil},
            {:post, "/api/v1/pipelines/#{public_pipe["id"]}/triggers", %{"kind" => "manual"}}
          ] do
        c =
          if is_nil(body) do
            conn(method, path)
          else
            json_conn(method, path, body)
          end
          |> put_req_header("cookie", noroles)
          |> Router.call(@opts)

        assert c.status == 403,
               "esperava 403 para #{method} #{path} com roles=[], obteve #{c.status}"
      end

      # Scopeless bearer ctx nunca faz bypass em Acl
      scopeless_bearer_ctx = %{
        method: "salus_bearer",
        principal: %{"principal_id" => "svc-1", "direct_roles" => []}
      }

      refute WallyWest.Acl.bypass?(scopeless_bearer_ctx)
      refute WallyWest.Acl.can_read?(scopeless_bearer_ctx, WallyWest.get_pipeline(acl_pipe["id"]))

      assert WallyWest.Acl.can_read?(
               scopeless_bearer_ctx,
               WallyWest.get_pipeline(public_pipe["id"])
             )
    end

    test "PUT, DELETE e POST /bind exigem operate (403 com apenas read) e somente admin pode criar ou alterar acl" do
      start_salus!()
      admin = login_cookie("admin@example.internal")
      read_only_writer = login_cookie("writer-read-a@example.internal")
      op_writer = login_cookie("writer-op-a@example.internal")

      pipe_a =
        create_pipeline_as(admin, %{
          "name" => "pipe-acl-a",
          "steps" => [noop_step()],
          "acl" => %{
            "read" => ["wally:pipeline:a:read"],
            "operate" => ["wally:pipeline:a:operate"]
          }
        })

      # Usuário com :pipelines_write + read (sem operate na pipeline A) recebe 403 em PUT, DELETE e /bind
      put_denied =
        json_conn(:put, "/api/v1/pipelines/#{pipe_a["id"]}", %{
          "name" => "tamper",
          "steps" => [noop_step()]
        })
        |> put_req_header("cookie", read_only_writer)
        |> Router.call(@opts)

      assert put_denied.status == 403

      bind_denied =
        json_conn(:post, "/api/v1/pipelines/#{pipe_a["id"]}/bind", %{"origin" => "studio"})
        |> put_req_header("cookie", read_only_writer)
        |> Router.call(@opts)

      assert bind_denied.status == 403

      del_denied =
        conn(:delete, "/api/v1/pipelines/#{pipe_a["id"]}")
        |> put_req_header("cookie", read_only_writer)
        |> Router.call(@opts)

      assert del_denied.status == 403

      # Não-admin (mesmo com :pipelines_write e operate) NÃO pode criar pipeline definindo acl nem alterar/limpar acl no PUT
      create_acl_denied =
        json_conn(:post, "/api/v1/pipelines", %{
          "name" => "non-admin-acl",
          "steps" => [noop_step()],
          "acl" => %{"read" => ["wally:pipeline:a:read"]}
        })
        |> put_req_header("cookie", op_writer)
        |> Router.call(@opts)

      assert create_acl_denied.status == 403

      clear_acl_denied =
        json_conn(:put, "/api/v1/pipelines/#{pipe_a["id"]}", %{
          "name" => "pipe-acl-a",
          "steps" => [noop_step()],
          "acl" => nil
        })
        |> put_req_header("cookie", op_writer)
        |> Router.call(@opts)

      assert clear_acl_denied.status == 403

      # Operador com operate consegue fazer PUT sem tocar na chave acl, preservando current.acl intacta
      put_ok =
        json_conn(:put, "/api/v1/pipelines/#{pipe_a["id"]}", %{
          "name" => "pipe-acl-a-updated",
          "steps" => [noop_step()]
        })
        |> put_req_header("cookie", op_writer)
        |> Router.call(@opts)

      assert put_ok.status == 200
      assert Jason.decode!(put_ok.resp_body)["acl"]["operate"] == ["wally:pipeline:a:operate"]
    end

    test "on.pipeline exige id canônico e operate na origem (422 se invisível, 403 se só read)" do
      start_salus!()
      admin = login_cookie("admin@example.internal")
      read_only_writer = login_cookie("writer-read-a@example.internal")
      op_writer = login_cookie("writer-op-a@example.internal")

      pipe_a =
        create_pipeline_as(admin, %{
          "name" => "origin-a",
          "steps" => [noop_step()],
          "acl" => %{
            "read" => ["wally:pipeline:a:read"],
            "operate" => ["wally:pipeline:a:operate"]
          }
        })

      pipe_secret_b =
        create_pipeline_as(admin, %{
          "name" => "origin-secret-b",
          "steps" => [noop_step()],
          "acl" => %{
            "read" => ["wally:pipeline:b:read"],
            "operate" => ["wally:pipeline:b:operate"]
          }
        })

      # 1. Pipeline invisível (sem read) retorna 422 UNKNOWN_UPSTREAM (zero leak de existência!)
      no_read =
        json_conn(:post, "/api/v1/pipelines", %{
          "name" => "probe-b",
          "on" => %{"pipeline" => %{"id" => pipe_secret_b["id"], "status" => "success"}},
          "steps" => [noop_step()]
        })
        |> put_req_header("cookie", op_writer)
        |> Router.call(@opts)

      assert no_read.status == 422
      assert Jason.decode!(no_read.resp_body)["error"] == "UNKNOWN_UPSTREAM"

      # 2. Pipeline com read mas sem operate retorna 403 FORBIDDEN
      read_no_op =
        json_conn(:post, "/api/v1/pipelines", %{
          "name" => "consume-a-unauthorized",
          "on" => %{"pipeline" => %{"id" => pipe_a["id"], "status" => "success"}},
          "steps" => [noop_step()]
        })
        |> put_req_header("cookie", read_only_writer)
        |> Router.call(@opts)

      assert read_no_op.status == 403
      assert Jason.decode!(read_no_op.resp_body)["error"] == "FORBIDDEN"

      # 3. Usuário com operate na origem consegue registrar consumidora pelo id canônico (e nunca pelo nome)
      by_name =
        json_conn(:post, "/api/v1/pipelines", %{
          "name" => "consume-a-by-name",
          "on" => %{"pipeline" => %{"id" => "origin-a", "status" => "success"}},
          "steps" => [noop_step()]
        })
        |> put_req_header("cookie", op_writer)
        |> Router.call(@opts)

      assert by_name.status == 422
      assert Jason.decode!(by_name.resp_body)["error"] == "UNKNOWN_UPSTREAM"

      by_id =
        json_conn(:post, "/api/v1/pipelines", %{
          "name" => "consume-a-ok",
          "on" => %{"pipeline" => %{"id" => pipe_a["id"], "status" => "success"}},
          "steps" => [noop_step()]
        })
        |> put_req_header("cookie", op_writer)
        |> Router.call(@opts)

      assert by_id.status == 201
    end

    test "propaga triggered_by em cadeia downstream A->B->C, compara email case-insensitive e falha fechado sem identidade em forbid_trigger_author" do
      Application.put_env(:wally_west, :sandbox_fun, fn _job -> {0, "ok"} end)
      start_salus!()
      author = login_cookie("Author.Mixed@Example.Internal")
      reviewer = login_cookie("reviewer@example.internal")

      pipe_a = create_pipeline_as(author, %{"name" => "chain-auth-a", "steps" => [noop_step()]})

      pipe_b =
        create_pipeline_as(author, %{
          "name" => "chain-auth-b",
          "on" => %{"pipeline" => %{"id" => pipe_a["id"], "status" => "success"}},
          "steps" => [noop_step()]
        })

      pipe_c =
        create_pipeline_as(author, %{
          "name" => "chain-auth-c",
          "on" => %{"pipeline" => %{"id" => pipe_b["id"], "status" => "success"}},
          "steps" => [
            %{
              "key" => "deploy_gate",
              "name" => "Deploy Gate",
              "approval" => %{
                "roles" => ["wally:release"],
                "forbid_trigger_author" => true
              },
              "needs" => []
            }
          ]
        })

      # Dispara A como Author.Mixed@Example.Internal -> propaga A -> B -> C
      trig =
        json_conn(:post, "/api/v1/pipelines/#{pipe_a["id"]}/triggers", %{
          "kind" => "manual",
          "revision" => "main"
        })
        |> put_req_header("cookie", author)
        |> Router.call(@opts)

      assert trig.status == 201

      wait_until(fn ->
        Enum.any?(WallyWest.list_jobs(), fn j ->
          j.pipeline_id == pipe_c["id"] and j.status == "waiting_approval"
        end)
      end)

      gate_job =
        Enum.find(WallyWest.list_jobs(), fn j ->
          j.pipeline_id == pipe_c["id"] and j.status == "waiting_approval"
        end)

      # Autor original de A tenta aprovar C -> bloqueado (403 FORBIDDEN)!
      self_approve =
        json_conn(:post, "/api/v1/jobs/#{gate_job.id}/approve", %{"note" => "bypass?"})
        |> put_req_header("cookie", author)
        |> Router.call(@opts)

      assert self_approve.status == 403

      # Webhook cujo user_email bate com o aprovador Salus em caixa diferente ("author.mixed@example.internal") também é bloqueado!
      {:ok, _} =
        WallyWest.Integrations.put_integration("gitlab", %{
          "base_url" => "http://192.168.10.20",
          "token" => "glpat-h5",
          "webhook_secret" => "gl-h5-secret"
        })

      hook_pipe =
        create_pipeline_as(author, %{
          "name" => "hook-sod-gate",
          "steps" => [
            %{
              "key" => "gate",
              "name" => "Gate",
              "approval" => %{"roles" => ["wally:release"], "forbid_trigger_author" => true},
              "needs" => []
            }
          ]
        })

      hook_payload = %{
        "object_kind" => "push",
        "ref" => "refs/heads/main",
        "checkout_sha" => "7777777777777777777777777777777777777777",
        "after" => "7777777777777777777777777777777777777777",
        "user_id" => 77,
        "user_email" => "author.mixed@example.internal",
        "project" => %{"id" => 42, "path_with_namespace" => "acme/app"}
      }

      assert {:ok, hook_trig} =
               WallyWest.ingest_webhook("gitlab", hook_pipe["id"], hook_payload, %{
                 "x-gitlab-event" => "Push Hook"
               })

      hook_job =
        Enum.find(
          WallyWest.list_jobs(),
          &(&1.trigger_id == hook_trig.id and &1.step_key == "gate")
        )

      hook_self_approve =
        json_conn(:post, "/api/v1/jobs/#{hook_job.id}/approve", %{})
        |> put_req_header("cookie", author)
        |> Router.call(@opts)

      assert hook_self_approve.status == 403

      # Webhook/trigger manual SEM autor identificável falha fechado quando forbid_trigger_author: true!
      anon_hook_payload = Map.drop(hook_payload, ["user_id", "user_email"])

      assert {:ok, anon_trig} =
               WallyWest.ingest_webhook("gitlab", hook_pipe["id"], anon_hook_payload, %{
                 "x-gitlab-event" => "Push Hook"
               })

      anon_job =
        Enum.find(
          WallyWest.list_jobs(),
          &(&1.trigger_id == anon_trig.id and &1.step_key == "gate")
        )

      anon_approve =
        json_conn(:post, "/api/v1/jobs/#{anon_job.id}/approve", %{})
        |> put_req_header("cookie", reviewer)
        |> Router.call(@opts)

      assert anon_approve.status == 403

      # Reviewer distinto aprova normalmente o job de C (que tem triggered_by válido de author)
      ok_approve =
        json_conn(:post, "/api/v1/jobs/#{gate_job.id}/approve", %{"note" => "approved by peer"})
        |> put_req_header("cookie", reviewer)
        |> Router.call(@opts)

      assert ok_approve.status == 200
    end

    test "interpolação ${branch} em concurrency.group isola branches distintas e serializa/cancela runs da mesma branch" do
      assert {:ok, pipe_cancel} =
               WallyWest.create_pipeline(%{
                 "name" => "conc-branch-cancel",
                 "concurrency" => %{
                   "group" => "deploy-${branch}",
                   "cancel_in_progress" => true
                 },
                 "steps" => [
                   %{"key" => "gate", "name" => "Gate", "approval" => true, "needs" => []}
                 ]
               })

      assert {:ok, main_1} =
               WallyWest.create_trigger(pipe_cancel.id, %{
                 "kind" => "manual",
                 "revision" => "main"
               })

      assert {:ok, feat_1} =
               WallyWest.create_trigger(pipe_cancel.id, %{
                 "kind" => "manual",
                 "revision" => "feat/alpha"
               })

      # Branches diferentes rodam em paralelo sem cancelar uma à outra
      assert job_of(main_1.id).status == "waiting_approval"
      assert job_of(feat_1.id).status == "waiting_approval"

      # Novo run em main cancela apenas main_1, mantendo feat_1 intacto!
      assert {:ok, main_2} =
               WallyWest.create_trigger(pipe_cancel.id, %{
                 "kind" => "manual",
                 "revision" => "main"
               })

      assert job_of(main_1.id).status == "cancelled"
      assert job_of(main_1.id).error == "SUPERSEDED_BY_NEWER_RUN"
      assert job_of(main_2.id).status == "waiting_approval"
      assert job_of(feat_1.id).status == "waiting_approval"

      # FIFO com cancel_in_progress: false libera o próximo run da mesma branch
      assert {:ok, pipe_fifo} =
               WallyWest.create_pipeline(%{
                 "name" => "conc-branch-fifo",
                 "concurrency" => %{
                   "group" => "fifo-${branch}",
                   "cancel_in_progress" => false
                 },
                 "steps" => [
                   %{"key" => "gate", "name" => "Gate", "approval" => true, "needs" => []}
                 ]
               })

      assert {:ok, f1} =
               WallyWest.create_trigger(pipe_fifo.id, %{
                 "kind" => "manual",
                 "revision" => "release/1.0"
               })

      assert {:ok, f2} =
               WallyWest.create_trigger(pipe_fifo.id, %{
                 "kind" => "manual",
                 "revision" => "release/1.0"
               })

      assert job_of(f1.id).status == "waiting_approval"
      assert WallyWest.Queue.get_trigger(f2.id).concurrency_gate == "held"

      assert {:ok, _} = WallyWest.approve_job(job_of(f1.id).id)

      wait_until(fn ->
        WallyWest.Queue.get_trigger(f2.id).concurrency_gate == nil and job_of(f2.id) != nil
      end)

      assert job_of(f2.id).status == "waiting_approval"
    end
  end

  describe "Passo H6 — [SEC-G16-01] Services --internal fail-closed, sidecar caps e sanitização de --env-file" do
    test "falha de network create --internal falha fechado (SERVICE_NETWORK_FAILED) sem fallback para rede bridge com internet" do
      dir = h6_tmp_dir()
      ops = Path.join(dir, "ops.log")
      runtime = Path.join(dir, "podman")

      File.write!(runtime, """
      #!/bin/sh
      set -eu
      printf '%s\\n' "$*" >> "#{ops}"
      if [ "${1:-}" = "network" ] && [ "${2:-}" = "create" ]; then
        case "$*" in
          *--internal*)
            echo "internal networks unsupported" >&2
            exit 1
            ;;
          *)
            echo "NON_INTERNAL_FALLBACK_USED" >> "#{ops}"
            exit 0
            ;;
        esac
      fi
      exit 0
      """)

      File.chmod!(runtime, 0o755)
      previous = Application.get_env(:wally_west, :oci_runtime)
      Application.put_env(:wally_west, :oci_runtime, runtime)

      on_exit(fn ->
        if is_nil(previous),
          do: Application.delete_env(:wally_west, :oci_runtime),
          else: Application.put_env(:wally_west, :oci_runtime, previous)
      end)

      result =
        WallyWest.Sandbox.run(%{
          commands: ["echo should-not-run"],
          image: "alpine:3.21",
          timeout_seconds: 10,
          services: [%{alias: "db", image: "postgres:16-alpine"}]
        })

      assert result.status == "failed"
      assert result.error == "SERVICE_NETWORK_FAILED"

      log = File.read!(ops)
      assert log =~ "network create --internal wally-svc-"
      refute log =~ "NON_INTERNAL_FALLBACK_USED"
      refute log =~ "run -d"
    end

    test "sidecar recebe --cap-drop=ALL, caps mínimas, no-new-privileges, pids-limit=128 e --env-file 0600 em diretório 0700" do
      dir = h6_tmp_dir()
      ops = Path.join(dir, "ops.log")
      modes = Path.join(dir, "env_modes.txt")
      env_path_record = Path.join(dir, "env_path.txt")
      runtime = Path.join(dir, "podman")

      File.write!(runtime, """
      #!/bin/sh
      set -eu
      printf '%s\\n' "$*" >> "#{ops}"
      cmd="${1:-}"
      shift || true
      case "$cmd" in
        run)
          daemon=0
          CMD=""
          while [ "$#" -gt 0 ]; do
            case "$1" in
              -d)
                daemon=1
                shift
                ;;
              --env-file)
                ef="$2"
                printf '%s' "$ef" > "#{env_path_record}"
                dmode=$(stat -c '%a' "$(dirname "$ef")")
                fmode=$(stat -c '%a' "$ef")
                printf 'dir=%s file=%s\\n' "$dmode" "$fmode" > "#{modes}"
                shift 2
                ;;
              sh)
                if [ "${2:-}" = "-c" ]; then
                  CMD="$3"
                  break
                fi
                shift
                ;;
              *)
                shift
                ;;
            esac
          done
          if [ "$daemon" -eq 1 ]; then
            echo fake-svc-id
            exit 0
          fi
          if [ -n "$CMD" ]; then
            sh -c "$CMD"
            exit $?
          fi
          exit 0
          ;;
        inspect)
          echo "running true"
          exit 0
          ;;
        *)
          exit 0
          ;;
      esac
      """)

      File.chmod!(runtime, 0o755)
      previous = Application.get_env(:wally_west, :oci_runtime)
      Application.put_env(:wally_west, :oci_runtime, runtime)

      on_exit(fn ->
        if is_nil(previous),
          do: Application.delete_env(:wally_west, :oci_runtime),
          else: Application.put_env(:wally_west, :oci_runtime, previous)
      end)

      result =
        WallyWest.Sandbox.run(%{
          commands: ["echo step-ok"],
          image: "alpine:3.21",
          timeout_seconds: 10,
          services: [
            %{
              alias: "db",
              image: "postgres:16-alpine",
              env: %{"POSTGRES_DB" => "wally_ci", "POSTGRES_HOST_AUTH_METHOD" => "trust"}
            }
          ]
        })

      assert result.status == "succeeded"

      log = File.read!(ops)

      svc_line =
        log |> String.split("\n") |> Enum.find("", &String.contains?(&1, "--network-alias db"))

      assert svc_line =~ "--cap-drop=ALL"
      assert svc_line =~ "--cap-add=CHOWN"
      assert svc_line =~ "--cap-add=SETUID"
      assert svc_line =~ "--cap-add=SETGID"
      assert svc_line =~ "--cap-add=DAC_OVERRIDE"
      assert svc_line =~ "--cap-add=FOWNER"
      assert svc_line =~ "--cap-add=NET_BIND_SERVICE"
      assert svc_line =~ "--security-opt=no-new-privileges"
      assert svc_line =~ "--pids-limit=128"

      assert File.read!(modes) == "dir=700 file=600\n"

      recorded_env_path = File.read!(env_path_record)
      assert Path.basename(Path.dirname(recorded_env_path)) =~ ~r/\Awally-svc-env-/
      refute File.exists?(recorded_env_path)
      refute File.exists?(Path.dirname(recorded_env_path))

      # Diretório órfão wally-svc-env-* é removido no sweep de boot
      orphan_dir = Path.join(System.tmp_dir!(), "wally-svc-env-orphan-" <> WallyWest.Ids.new())
      File.mkdir_p!(orphan_dir)
      File.write!(Path.join(orphan_dir, "env"), "POSTGRES_PASSWORD=orphan\n")
      assert :ok = WallyWest.StepServices.sweep()
      refute File.exists?(orphan_dir)
    end

    test "Contract e StepServices rejeitam CRLF/NUL em service.env e chaves perigosas/reservadas" do
      injected_values = [
        %{"POSTGRES_DB" => "app\nLD_PRELOAD=/tmp/evil.so"},
        %{"POSTGRES_DB" => "app\rBASH_ENV=/tmp/evil.sh"},
        %{"POSTGRES_DB" => "app" <> <<0>> <> "hidden"}
      ]

      for bad_env <- injected_values do
        resp =
          json_conn(:post, "/api/v1/pipelines", %{
            "name" => "bad-svc-val",
            "steps" => [
              %{
                "key" => "build",
                "name" => "Build",
                "image" => "alpine:3.21",
                "commands" => ["true"],
                "services" => [
                  %{"alias" => "db", "image" => "postgres:16-alpine", "env" => bad_env}
                ]
              }
            ]
          })
          |> Router.call(@opts)

        assert resp.status == 422
        assert Jason.decode!(resp.resp_body)["error"] == "INVALID_SERVICES"
      end

      forbidden_keys = [
        "PATH",
        "LD_PRELOAD",
        "LD_LIBRARY_PATH",
        "DYLD_INSERT_LIBRARIES",
        "BASH_ENV",
        "ENV",
        "PROMPT_COMMAND",
        "WALLY_ADMIN_TOKEN",
        "AEGIS_MASTER_KEY",
        "SALUS_CLIENT_SECRET"
      ]

      for bad_key <- forbidden_keys do
        resp =
          json_conn(:post, "/api/v1/pipelines", %{
            "name" => "bad-svc-key",
            "steps" => [
              %{
                "key" => "build",
                "name" => "Build",
                "image" => "alpine:3.21",
                "commands" => ["true"],
                "services" => [
                  %{
                    "alias" => "db",
                    "image" => "postgres:16-alpine",
                    "env" => %{bad_key => "val"}
                  }
                ]
              }
            ]
          })
          |> Router.call(@opts)

        assert resp.status == 422, "chave #{bad_key} deveria retornar 422"
        assert Jason.decode!(resp.resp_body)["error"] == "INVALID_SERVICES"
      end
    end
  end

  describe "H7 SEC-G07-01 SecretFiles" do
    test "WALLY_STEP_USER=wally-step lê segredo 0600 em dir 0700 e remove no fim" do
      pem =
        "-----BEGIN OPENSSH PRIVATE KEY-----\nH7ISOLATEDKEYMATERIAL777\n-----END OPENSSH PRIVATE KEY-----\n"

      assert {:ok, _} = WallyWest.put_secret("H7_DEPLOY_KEY", pem, %{"type" => "file"})

      marker = Path.join(System.tmp_dir!(), "wally-h7-path-" <> WallyWest.Ids.new())
      File.write!(marker, "")
      File.chmod!(marker, 0o666)
      on_exit(fn -> File.rm_rf(marker) end)

      System.put_env("WALLY_STEP_USER", "wally-step")

      result =
        WallyWest.Sandbox.run(%{
          commands: [
            """
            who=$(id -un)
            test "$who" = "wally-step"
            p="$WALLY_SECRET_FILE_H7_DEPLOY_KEY"
            test -n "$p"
            test -f "$p"
            d="$(dirname "$p")"
            fmode=$(stat -c '%a' "$p")
            dmode=$(stat -c '%a' "$d")
            fowner=$(stat -c '%U' "$p")
            downer=$(stat -c '%U' "$d")
            test "$fmode" = "600"
            test "$dmode" = "700"
            test "$fowner" = "wally-step"
            test "$downer" = "wally-step"
            printf '%s' "$p" > '#{marker}'
            cat "$p"
            echo "H7_STEP_USER_OK=$who"
            """
          ],
          timeout_seconds: 15,
          source: nil
        })

      assert result.status == "succeeded"
      assert result.log =~ "H7_STEP_USER_OK=wally-step"
      assert result.log =~ "[redacted]"
      refute result.log =~ "H7ISOLATEDKEYMATERIAL777"

      secret_path = File.read!(marker)
      assert secret_path != ""
      assert Path.basename(Path.dirname(secret_path)) =~ ~r/\Awally-secrets-/
      refute File.exists?(secret_path)
      refute File.exists?(Path.dirname(secret_path))
    end

    test "wally-step-helper grant-secrets e cleanup-secrets validam O_NOFOLLOW e caminhos" do
      if WallyWest.Sandbox.engine_euid() == 0 and System.find_executable("su-exec") != nil and
           System.find_executable("gcc") != nil do
        ensure_system_user!("wally-step")
        ensure_system_user!("wally")

        dir = h6_tmp_dir()
        helper_bin = Path.join(dir, "wally-step-helper")
        sim_src = Path.join(dir, "sim_setuid.c")
        sim_bin = Path.join(dir, "sim_setuid")

        {gcc_out, gcc_rc} =
          System.cmd(
            "gcc",
            [
              "-std=c11",
              "-O2",
              "-Wall",
              "-Wextra",
              "-Werror",
              "c_src/wally_step_helper.c",
              "-o",
              helper_bin
            ],
            stderr_to_stdout: true
          )

        assert gcc_rc == 0, "gcc falhou: #{gcc_out}"

        File.write!(sim_src, """
        #define _GNU_SOURCE
        #include <pwd.h>
        #include <unistd.h>
        int main(int argc, char **argv) {
            struct passwd *pw = getpwnam("wally");
            if (!pw || argc < 2) return 111;
            if (setresgid(pw->pw_gid, 0, 0) != 0) return 111;
            if (setresuid(pw->pw_uid, 0, 0) != 0) return 111;
            execv(argv[1], argv + 1);
            return 127;
        }
        """)

        {_, 0} =
          System.cmd(
            "gcc",
            ["-std=c11", "-O2", "-Wall", "-Wextra", "-Werror", sim_src, "-o", sim_bin],
            stderr_to_stdout: true
          )

        File.chmod!(dir, 0o755)

        # 1. Fluxo legítimo: wally cria diretório 0700 com arquivo regular 0600 -> grant-secrets transfere para wally-step -> cleanup-secrets remove mesmo com symlink plantado por wally-step
        sec_dir = Path.join(System.tmp_dir!(), "wally-secrets-h7c-" <> WallyWest.Ids.new())
        outside_target = Path.join(dir, "outside.txt")
        File.write!(outside_target, "keep-me")
        on_exit(fn -> File.rm_rf(sec_dir) end)

        {_, 0} =
          System.cmd("su-exec", [
            "wally",
            "sh",
            "-c",
            "mkdir -m 0700 '#{sec_dir}' && umask 077 && printf 'TOP_SECRET_SSH' > '#{sec_dir}/SSH_KEY'"
          ])

        {grant_out, grant_rc} =
          System.cmd(sim_bin, [helper_bin, "grant-secrets", sec_dir], stderr_to_stdout: true)

        assert grant_rc == 0, "grant-secrets falhou: #{grant_out}"

        {read_out, read_rc} =
          System.cmd("su-exec", [
            "wally-step",
            "sh",
            "-c",
            "test \"$(stat -c '%U:%a' '#{sec_dir}')\" = 'wally-step:700' && test \"$(stat -c '%U:%a' '#{sec_dir}/SSH_KEY')\" = 'wally-step:600' && cat '#{sec_dir}/SSH_KEY' && ln -s '#{outside_target}' '#{sec_dir}/planted_link'"
          ])

        assert read_rc == 0
        assert read_out == "TOP_SECRET_SSH"

        {clean_out, clean_rc} =
          System.cmd(sim_bin, [helper_bin, "cleanup-secrets", sec_dir], stderr_to_stdout: true)

        assert clean_rc == 0, "cleanup-secrets falhou: #{clean_out}"
        refute File.exists?(sec_dir)
        assert File.read!(outside_target) == "keep-me"

        # 2. Tentativa adversarial: symlink dentro de wally-secrets-* antes do grant-secrets é rejeitada sem alterar dono do alvo!
        bad_dir = Path.join(System.tmp_dir!(), "wally-secrets-h7sym-" <> WallyWest.Ids.new())
        on_exit(fn -> File.rm_rf(bad_dir) end)

        {_, 0} =
          System.cmd("su-exec", [
            "wally",
            "sh",
            "-c",
            "mkdir -m 0700 '#{bad_dir}' && ln -s '#{outside_target}' '#{bad_dir}/evil'"
          ])

        {_err, sym_rc} =
          System.cmd(sim_bin, [helper_bin, "grant-secrets", bad_dir], stderr_to_stdout: true)

        assert sym_rc != 0
        %File.Stat{uid: outside_uid} = File.lstat!(outside_target)
        assert outside_uid == 0

        # 3. Traversal '..' e prefixo inválido falham fechado
        {_, trav_rc} =
          System.cmd(sim_bin, [helper_bin, "grant-secrets", "/tmp/../tmp/wally-secrets-abc"],
            stderr_to_stdout: true
          )

        assert trav_rc != 0

        {_, pref_rc} =
          System.cmd(sim_bin, [helper_bin, "grant-secrets", "/tmp/not-wally-abc"],
            stderr_to_stdout: true
          )

        assert pref_rc != 0
      end

      # 4. Motor não-root com helper que falha em grant-secrets falha fechado com SECRET_FILE_UNAVAILABLE
      fake_dir = h6_tmp_dir()
      reject_helper = Path.join(fake_dir, "reject-helper")

      File.write!(reject_helper, """
      #!/bin/sh
      if [ "${1:-}" = "grant-secrets" ]; then
        exit 1
      fi
      exit 0
      """)

      File.chmod!(reject_helper, 0o755)

      assert {:ok, _} = WallyWest.put_secret("H7_FAIL_CLOSED", "secret-pem", %{"type" => "file"})
      System.put_env("WALLY_STEP_USER", "wally-step")
      Application.put_env(:wally_west, :euid_override, 1000)
      Application.put_env(:wally_west, :step_helper_path, reject_helper)

      failed =
        WallyWest.Sandbox.run(%{
          commands: ["echo MUST_NOT_EXECUTE"],
          timeout_seconds: 10,
          source: nil
        })

      assert failed.status == "failed"
      assert failed.error == "SECRET_FILE_UNAVAILABLE"
      refute failed.log =~ "MUST_NOT_EXECUTE"
    end

    test "OCI com segredo file usa --user uid:gid, proxy.env 0700/0600 e sweeps de boot" do
      dir = h6_tmp_dir()
      ops = Path.join(dir, "ops.log")
      proxy_modes = Path.join(dir, "proxy_modes.txt")
      proxy_env_record = Path.join(dir, "proxy_env_path.txt")
      runtime = Path.join(dir, "podman")

      File.write!(runtime, """
      #!/bin/sh
      set -eu
      printf '%s\\n' "$*" >> "#{ops}"
      if [ "${1:-}" = "run" ]; then
        shift
        CMD=""
        while [ "$#" -gt 0 ]; do
          case "$1" in
            --env-file)
              ef="$2"
              printf '%s' "$ef" > "#{proxy_env_record}"
              printf 'dir=%s file=%s\\n' "$(stat -c '%a' "$(dirname "$ef")")" "$(stat -c '%a' "$ef")" > "#{proxy_modes}"
              shift 2
              ;;
            sh)
              if [ "${2:-}" = "-c" ]; then
                CMD="$3"
                break
              fi
              shift
              ;;
            *)
              shift
              ;;
          esac
        done
        if [ -n "$CMD" ]; then
          sh -c "$CMD"
          exit $?
        fi
      fi
      exit 0
      """)

      File.chmod!(runtime, 0o755)

      assert {:ok, _} =
               WallyWest.put_secret("OCI_FILE_SEC", "oci-file-bytes", %{"type" => "file"})

      Application.put_env(:wally_west, :oci_runtime, runtime)
      Application.put_env(:wally_west, :euid_override, 1000)
      Application.put_env(:wally_west, :egid_override, 1000)
      Application.put_env(:wally_west, :egress_allowlist, ["example.test"])

      Application.put_env(:wally_west, :egress_bind_plan, %{
        mode: :internal_gateway,
        listen_ip: {127, 0, 0, 1},
        advertise_host: "127.0.0.1",
        network_args: ["--network=wally-egress-h7test"]
      })

      res =
        WallyWest.Sandbox.run(%{
          commands: ["echo oci-h7-ok"],
          image: "alpine:3.21",
          network: "egress",
          timeout_seconds: 10
        })

      assert res.status == "succeeded"

      log = File.read!(ops)
      assert log =~ "--user 1000:1000"
      assert log =~ "--cap-drop=ALL"
      assert File.read!(proxy_modes) == "dir=700 file=600\n"

      recorded_proxy_env = File.read!(proxy_env_record)
      assert Path.basename(Path.dirname(recorded_proxy_env)) =~ ~r/\Awally-egress-env-/
      refute File.exists?(recorded_proxy_env)
      refute File.exists?(Path.dirname(recorded_proxy_env))

      # Sweeps de boot removem órfãos wally-secrets-* e wally-egress-*
      Application.delete_env(:wally_west, :euid_override)
      Application.delete_env(:wally_west, :egid_override)

      orphan_sec = Path.join(System.tmp_dir!(), "wally-secrets-orphanh7-" <> WallyWest.Ids.new())

      orphan_egress =
        Path.join(System.tmp_dir!(), "wally-egress-env-orphanh7-" <> WallyWest.Ids.new())

      File.mkdir_p!(orphan_sec)
      File.write!(Path.join(orphan_sec, "OLD_KEY"), "stale")
      File.mkdir_p!(orphan_egress)
      File.write!(Path.join(orphan_egress, "proxy.env"), "http_proxy=stale")

      assert :ok = WallyWest.SecretFiles.sweep()
      assert :ok = WallyWest.EgressProxy.sweep()
      refute File.exists?(orphan_sec)
      refute File.exists?(orphan_egress)
    end
  end

  describe "H8 Backend Hardening" do
    test "B-1 backend: PUT omitindo schedule preserva cron e limpa com schedule nil" do
      assert {:ok, created} =
               WallyWest.create_pipeline(%{
                 "name" => "h8-cron-preserve",
                 "schedule" => %{"cron" => "0 3 * * 1-5", "timezone" => "America/Sao_Paulo"},
                 "steps" => [noop_step()]
               })

      assert created.schedule.cron == "0 3 * * 1-5"

      assert [_rule] =
               Enum.filter(WallyWest.list_triggers(), &(&1.pipeline_id == created.id and &1.rule))

      # PUT omitindo schedule e every_seconds preserva schedule!
      upd =
        json_conn(:put, "/api/v1/pipelines/#{created.id}", %{
          "name" => "h8-cron-preserve-renamed",
          "steps" => [noop_step()]
        })
        |> Router.call(@opts)

      assert upd.status == 200
      upd_body = Jason.decode!(upd.resp_body)
      assert upd_body["schedule"]["cron"] == "0 3 * * 1-5"

      assert [_rule2] =
               Enum.filter(WallyWest.list_triggers(), &(&1.pipeline_id == created.id and &1.rule))

      # PUT com "schedule" => nil explícito remove o schedule e a regra!
      cleared =
        json_conn(:put, "/api/v1/pipelines/#{created.id}", %{
          "name" => "h8-cron-preserve-renamed",
          "schedule" => nil,
          "steps" => [noop_step()]
        })
        |> Router.call(@opts)

      assert cleared.status == 200
      assert Jason.decode!(cleared.resp_body)["schedule"] == nil

      assert Enum.filter(WallyWest.list_triggers(), &(&1.pipeline_id == created.id and &1.rule)) ==
               []
    end

    test "SEC-G19-01: audit filtra por ACL/vault antes do limit, rotaciona audit.jsonl e protege catálogo GitLab" do
      dir = h6_tmp_dir()
      audit_file = Path.join(dir, "audit.jsonl")
      Application.put_env(:wally_west, :audit_path, audit_file)
      WallyWest.Audit.reset()

      start_salus!()
      admin = login_cookie("admin@example.internal")
      viewer = login_cookie("viewer@example.internal")
      writer = login_cookie("writer-read-a@example.internal")
      vault_mgr = login_cookie("vault@example.internal")

      {:ok, _} =
        WallyWest.Integrations.put_integration("gitlab", %{
          "base_url" => "http://192.168.10.20",
          "token" => "glpat-h8-cat"
        })

      Application.put_env(:wally_west, :gitlab_http_fun, fn _req ->
        {:ok, 200, [], "[]"}
      end)

      # 1. Catálogo GitLab (/projects e /blob) bloqueia wally:viewer (403) e libera wally:pipelines:write (200)
      cat_viewer =
        conn(:get, "/api/v1/integrations/gitlab/projects")
        |> put_req_header("cookie", viewer)
        |> Router.call(@opts)

      assert cat_viewer.status == 403

      blob_viewer =
        conn(:get, "/api/v1/integrations/gitlab/blob?repo=acme/app&ref=main")
        |> put_req_header("cookie", viewer)
        |> Router.call(@opts)

      assert blob_viewer.status == 403

      cat_writer =
        conn(:get, "/api/v1/integrations/gitlab/projects")
        |> put_req_header("cookie", writer)
        |> Router.call(@opts)

      assert cat_writer.status == 200

      # 2. Filtragem de GET /api/v1/audit por ACL e :vault_manage ANTES do Enum.take(limit)
      pub_pipe =
        create_pipeline_as(admin, %{
          "name" => "h8-pub-pipe",
          "steps" => [noop_step()]
        })

      del_pipe =
        create_pipeline_as(admin, %{
          "name" => "h8-del-pipe",
          "steps" => [noop_step()]
        })

      assert {:ok, _} = WallyWest.delete_pipeline(del_pipe["id"], "admin")

      priv_pipe =
        create_pipeline_as(admin, %{
          "name" => "h8-priv-pipe",
          "acl" => %{
            "read" => ["wally:pipeline:secret:read"],
            "operate" => ["wally:pipeline:secret:op"]
          },
          "steps" => [noop_step()]
        })

      assert {:ok, _} = WallyWest.put_secret("H8_VAULT_SECRET", "s3cr3t", %{}, "admin")

      # Os eventos mais recentes são secret.put, priv_pipe e del_pipe — com limit=1 o viewer ainda recebe pub_pipe!
      viewer_lim1 =
        conn(:get, "/api/v1/audit?limit=1")
        |> put_req_header("cookie", viewer)
        |> Router.call(@opts)

      assert viewer_lim1.status == 200
      [only_ev] = Jason.decode!(viewer_lim1.resp_body)["data"]
      assert only_ev["resource"] == "pipeline"
      assert only_ev["resource_id"] == pub_pipe["id"]

      viewer_all =
        conn(:get, "/api/v1/audit?limit=50")
        |> put_req_header("cookie", viewer)
        |> Router.call(@opts)

      viewer_events = Jason.decode!(viewer_all.resp_body)["data"]

      refute Enum.any?(
               viewer_events,
               &(&1["resource"] in ["secret", "integration", "notification"])
             )

      refute Enum.any?(viewer_events, &(&1["resource_id"] in [priv_pipe["id"], del_pipe["id"]]))

      # Writer vê eventos de pipeline deletada, mas não vê segredos nem priv_pipe
      writer_all =
        conn(:get, "/api/v1/audit?limit=50")
        |> put_req_header("cookie", writer)
        |> Router.call(@opts)

      writer_events = Jason.decode!(writer_all.resp_body)["data"]
      assert Enum.any?(writer_events, &(&1["resource_id"] == del_pipe["id"]))
      refute Enum.any?(writer_events, &(&1["resource_id"] == priv_pipe["id"]))
      refute Enum.any?(writer_events, &(&1["resource"] == "secret"))

      # Vault manager vê secret.put
      vault_all =
        conn(:get, "/api/v1/audit?limit=50")
        |> put_req_header("cookie", vault_mgr)
        |> Router.call(@opts)

      vault_events = Jason.decode!(vault_all.resp_body)["data"]

      assert Enum.any?(
               vault_events,
               &(&1["resource"] == "secret" and &1["resource_id"] == "H8_VAULT_SECRET")
             )

      # 3. Rotação por tamanho (audit_max_bytes) mantém 0600 e leitura contínua entre audit.jsonl e audit.jsonl.1
      Application.put_env(:wally_west, :audit_max_bytes, 900)
      WallyWest.Audit.reset()

      for i <- 1..12 do
        WallyWest.Audit.record("system", "secret.put", "secret", "ROT_KEY_#{i}", nil, "hash_#{i}")
      end

      rotated = WallyWest.Audit.rotated_path(audit_file)
      assert File.regular?(audit_file)
      assert File.regular?(rotated)
      assert Bitwise.band(File.lstat!(audit_file).mode, 0o777) == 0o600
      assert Bitwise.band(File.lstat!(rotated).mode, 0o777) == 0o600
      assert File.lstat!(audit_file).size <= 900

      assert {:ok, listed} = WallyWest.Audit.list(%{"limit" => "20"})
      ids = Enum.map(listed, & &1["resource_id"])
      assert hd(ids) == "ROT_KEY_12"
      assert length(ids) > 4
    end

    test "SEC-G05-01: scm-objects/<run_id> é limpo no término do run, na poda de retenção e no boot" do
      obj_root = h6_tmp_dir()
      Application.put_env(:wally_west, :scm_object_dir, obj_root)

      assert {:ok, pipe} =
               WallyWest.create_pipeline(%{
                 "name" => "h8-scm-cleanup",
                 "steps" => [
                   %{"key" => "gate", "name" => "Gate", "approval" => true, "needs" => []},
                   %{
                     "key" => "run",
                     "name" => "Run",
                     "commands" => ["echo ok"],
                     "needs" => ["gate"]
                   }
                 ]
               })

      assert {:ok, trig} = WallyWest.create_trigger(pipe.id, %{"kind" => "manual"})
      run_scm_dir = Path.join(obj_root, trig.id)
      orphan_scm_dir = Path.join(obj_root, "orphanrun123456")
      File.mkdir_p!(Path.join(run_scm_dir, "slot1"))
      File.mkdir_p!(Path.join(orphan_scm_dir, "slot2"))

      # Reconciliação de boot preserva run ativo (waiting_approval) e varre órfão inativo!
      assert :ok = WallyWest.Queue.reload()
      assert File.dir?(run_scm_dir)
      refute File.exists?(orphan_scm_dir)

      # Quando o run termina (succeeded), scm-objects/<run_id> é removido automaticamente!
      gate_job = job_of(trig.id)
      assert {:ok, _} = WallyWest.approve_job(gate_job.id)

      wait_until(fn ->
        not File.exists?(run_scm_dir)
      end)

      refute File.exists?(run_scm_dir)

      # Quando podado por retenção, scm-objects/<run_id> também é removido!
      Application.put_env(:wally_west, :retention_runs, 1)

      assert {:ok, ret_pipe} =
               WallyWest.create_pipeline(%{"name" => "h8-ret-scm", "steps" => [noop_step()]})

      t_old =
        WallyWest.Queue.insert_trigger(ret_pipe.id, %{
          kind: "manual",
          provider: nil,
          every_seconds: nil,
          repo: nil,
          revision: nil
        })

      j_old = WallyWest.Queue.enqueue(ret_pipe, t_old, hd(ret_pipe.steps))
      WallyWest.Queue.finish(j_old.id, %{status: "succeeded", exit_code: 0, log: "ok"})
      old_scm_dir = Path.join(obj_root, t_old.id)
      File.mkdir_p!(old_scm_dir)

      Process.sleep(5)

      t_new =
        WallyWest.Queue.insert_trigger(ret_pipe.id, %{
          kind: "manual",
          provider: nil,
          every_seconds: nil,
          repo: nil,
          revision: nil
        })

      j_new = WallyWest.Queue.enqueue(ret_pipe, t_new, hd(ret_pipe.steps))
      WallyWest.Queue.finish(j_new.id, %{status: "succeeded", exit_code: 0, log: "ok"})

      assert {:ok, _} = WallyWest.Queue.prune_retention()
      refute File.exists?(old_scm_dir)
    end

    test "SEC-G18-02: S3 valida .sha256 sem re-upload, pagina ListObjectsV2 e bloqueia IMDS" do
      # 1. Bloqueio IMDS no parse_endpoint
      for bad_ep <- [
            "http://169.254.169.254",
            "http://169.254.170.2/v2/credentials",
            "http://100.100.100.200/latest/meta-data",
            "http://[fd00:ec2::254]",
            "http://[::ffff:169.254.169.254]",
            "http://metadata.google.internal"
          ] do
        assert WallyWest.ArtifactS3.parse_endpoint(bad_ep) == :error
        System.put_env("WALLY_ARTIFACT_S3_ENDPOINT", bad_ep)
        System.put_env("WALLY_ARTIFACT_S3_BUCKET", "b")
        System.put_env("WALLY_ARTIFACT_S3_ACCESS_KEY", "a")
        System.put_env("WALLY_ARTIFACT_S3_SECRET_KEY", "s")
        refute WallyWest.ArtifactS3.enabled?()
      end

      # 2. Servidor S3 local com paginação ListObjectsV2 e verificação de integridade SHA-256
      art_dir = h6_tmp_dir()
      Application.put_env(:wally_west, :artifact_dir, art_dir)
      {:ok, s3} = start_paginated_s3!()

      System.put_env("WALLY_ARTIFACT_S3_ENDPOINT", "http://127.0.0.1:#{s3.port}")
      System.put_env("WALLY_ARTIFACT_S3_BUCKET", "wally-h8")
      System.put_env("WALLY_ARTIFACT_S3_ACCESS_KEY", "ak-h8")
      System.put_env("WALLY_ARTIFACT_S3_SECRET_KEY", "sk-h8")
      assert WallyWest.ArtifactS3.enabled?()

      assert {:ok, pipe} =
               WallyWest.create_pipeline(%{
                 "name" => "h8-s3-verify",
                 "steps" => [
                   %{
                     "key" => "pack",
                     "name" => "Pack",
                     "commands" => ["printf 'trusted-binary-v1' > pkg.bin"],
                     "paths" => ["pkg.bin"],
                     "needs" => []
                   }
                 ]
               })

      assert {:ok, trig} = WallyWest.create_trigger(pipe.id, %{"kind" => "manual"})

      wait_until(fn ->
        j = job_of(trig.id)
        j != nil and j.status == "succeeded"
      end)

      job = job_of(trig.id)
      local_run_dir = Path.join(art_dir, trig.id)
      local_file = Path.join([local_run_dir, "pack", "pkg.bin"])
      assert File.regular?(local_file)

      # Remove cópia local e zera contador de PUTs: download válido NÃO faz re-upload PUT!
      File.rm_rf!(local_run_dir)
      puts_before = s3_put_count(s3)

      ok_dl = conn(:get, "/api/v1/jobs/#{job.id}/artifacts/pkg.bin") |> Router.call(@opts)
      assert ok_dl.status == 200
      assert ok_dl.resp_body == "trusted-binary-v1"
      assert s3_put_count(s3) == puts_before

      # Adulterar objeto no S3 sem atualizar .sha256 -> falha fechado (502 CORRUPT_ARTIFACT) sem gravar em disco!
      File.rm_rf!(local_run_dir)
      s3_tamper!(s3, "wally-h8/#{trig.id}/pack/pkg.bin", "evil-trojan-binary")

      bad_dl = conn(:get, "/api/v1/jobs/#{job.id}/artifacts/pkg.bin") |> Router.call(@opts)
      assert bad_dl.status == 502
      assert Jason.decode!(bad_dl.resp_body)["error"] == "CORRUPT_ARTIFACT"
      refute File.exists?(local_file)

      # Paginação ListObjectsV2 (1 objeto por página via IsTruncated + NextContinuationToken) apaga todas as páginas!
      s3_put_raw!(s3, "wally-h8/#{trig.id}/pack/extra1.bin", "x1")
      s3_put_raw!(s3, "wally-h8/#{trig.id}/pack/extra2.bin", "x2")
      assert :ok = WallyWest.ArtifactS3.delete_run(trig.id)
      assert s3_keys_with_prefix(s3, "wally-h8/#{trig.id}/") == []
      assert s3_saw_continuation_token?(s3)
    end

    test "SEC-G02-01: WALLY_PUBLIC_URL valida esquema http/https e fila de CommitStatus tem teto" do
      port = Application.get_env(:wally_west, :http_port, 8390)
      fallback = "http://127.0.0.1:#{port}"

      for bad_url <- [
            "javascript:alert(document.cookie)",
            "data:text/html,<script>alert(1)</script>",
            "ftp://files.example.internal",
            "https://ci.example.internal/evil\r\nX-Injected:1",
            "https://ci.example.internal/with space",
            "https://user:pass@ci.example.internal",
            "https://ci.example.internal?tok=1"
          ] do
        System.put_env("WALLY_PUBLIC_URL", bad_url)
        assert WallyWest.CommitStatus.public_url() == fallback
      end

      System.put_env("WALLY_PUBLIC_URL", "https://wally.example.internal/")
      assert WallyWest.CommitStatus.public_url() == "https://wally.example.internal"

      # Teto e deduplicação da fila interna de CommitStatus
      Application.put_env(:wally_west, :commit_status_max_queue, 5)
      WallyWest.CommitStatus.reset()

      # Bloqueia temporariamente o GenServer para inspecionar enfileiramento em rajada
      :sys.suspend(WallyWest.CommitStatus)

      try do
        for _ <- 1..4, do: WallyWest.CommitStatus.enqueue("dup-trigger")

        for i <- 1..12 do
          WallyWest.CommitStatus.enqueue("trig-#{i}")
        end
      after
        :sys.resume(WallyWest.CommitStatus)
      end

      assert WallyWest.CommitStatus.queue_size() <= 5
      assert :ok = WallyWest.CommitStatus.drain()
      assert WallyWest.CommitStatus.queue_size() == 0
    end
  end

  describe "H9 GitOps ACL and Upstream Boundaries" do
    test "push GitOps preserva current.acl e recusa mutação ou limpeza de acl no .wally.json" do
      {:ok, _} =
        WallyWest.Integrations.put_integration("gitlab", %{
          "base_url" => "http://192.168.10.20",
          "token" => "glpat-h9-acl",
          "webhook_secret" => "h9-secret"
        })

      admin_acl = %{
        "read" => ["wally:team-sec:read"],
        "operate" => ["wally:team-sec:operate"]
      }

      assert {:ok, pipe} =
               WallyWest.create_pipeline(%{
                 "name" => "h9-gitops-acl",
                 "acl" => admin_acl,
                 "steps" => [noop_step()]
               })

      expected_acl = pipe.acl
      assert expected_acl != nil

      assert {:ok, _bound} =
               WallyWest.bind_pipeline(pipe.id, %{
                 "origin" => "git",
                 "provider" => "gitlab",
                 "repo" => "acme/sec-app"
               })

      sha_ok = "1111111111111111111111111111111111111111"
      sha_inject = "2222222222222222222222222222222222222222"
      sha_null = "3333333333333333333333333333333333333333"

      Application.put_env(:wally_west, :gitlab_http_fun, fn req ->
        cond do
          String.contains?(req.url, sha_ok) ->
            {:ok, 200, [],
             Jason.encode!(%{
               "name" => "h9-gitops-acl-updated",
               "steps" => [
                 %{"key" => "build", "name" => "Build", "commands" => ["true"], "needs" => []}
               ]
             })}

          String.contains?(req.url, sha_inject) ->
            {:ok, 200, [],
             Jason.encode!(%{
               "name" => "h9-gitops-acl-hijack",
               "acl" => %{"read" => ["wally:everyone"], "operate" => ["wally:everyone"]},
               "steps" => [noop_step()]
             })}

          String.contains?(req.url, sha_null) ->
            {:ok, 200, [],
             Jason.encode!(%{
               "name" => "h9-gitops-acl-wipe",
               "acl" => nil,
               "steps" => [noop_step()]
             })}
        end
      end)

      push_for = fn sha ->
        conn(
          :post,
          "/api/v1/webhooks/gitlab?pipeline_id=#{pipe.id}",
          Jason.encode!(%{
            "object_kind" => "push",
            "ref" => "refs/heads/main",
            "checkout_sha" => sha,
            "after" => sha,
            "project" => %{
              "id" => 901,
              "path_with_namespace" => "acme/sec-app",
              "default_branch" => "main"
            }
          })
        )
        |> put_req_header("content-type", "application/json")
        |> put_req_header("x-gitlab-event", "Push Hook")
        |> put_req_header("x-gitlab-token", "h9-secret")
        |> Router.call(@opts)
      end

      # 1. Push legítimo sem "acl" no .wally.json atualiza steps/nome mas preserva current.acl intacta!
      ok_resp = push_for.(sha_ok)
      assert ok_resp.status == 201
      reloaded = WallyWest.get_pipeline(pipe.id)
      assert reloaded.name == "h9-gitops-acl-updated"
      assert reloaded.acl == expected_acl

      # 2. Push tentando injetar outra "acl" falha fechado com 422 PIPELINE_FILE_INVALID!
      inj_resp = push_for.(sha_inject)
      assert inj_resp.status == 422
      assert Jason.decode!(inj_resp.resp_body)["error"] == "PIPELINE_FILE_INVALID"
      assert WallyWest.get_pipeline(pipe.id).acl == expected_acl

      # 3. Push tentando apagar "acl": null falha fechado com 422 PIPELINE_FILE_INVALID!
      null_resp = push_for.(sha_null)
      assert null_resp.status == 422
      assert Jason.decode!(null_resp.resp_body)["error"] == "PIPELINE_FILE_INVALID"
      assert WallyWest.get_pipeline(pipe.id).acl == expected_acl
    end

    test "push GitOps acoplando on.pipeline.id a upstream restrito falha com 422 UNKNOWN_UPSTREAM" do
      {:ok, _} =
        WallyWest.Integrations.put_integration("gitlab", %{
          "base_url" => "http://192.168.10.20",
          "token" => "glpat-h9-up",
          "webhook_secret" => "h9-up-secret"
        })

      assert {:ok, restricted_origin} =
               WallyWest.create_pipeline(%{
                 "name" => "h9-restricted-origin",
                 "acl" => %{
                   "read" => ["wally:core:read"],
                   "operate" => ["wally:core:operate"]
                 },
                 "steps" => [noop_step()]
               })

      assert {:ok, unpriv_gitops} =
               WallyWest.create_pipeline(%{
                 "name" => "h9-unpriv-consumer",
                 "steps" => [noop_step()]
               })

      assert {:ok, _} =
               WallyWest.bind_pipeline(unpriv_gitops.id, %{
                 "origin" => "git",
                 "provider" => "gitlab",
                 "repo" => "acme/unpriv-consumer"
               })

      sha_steal = "4444444444444444444444444444444444444444"

      Application.put_env(:wally_west, :gitlab_http_fun, fn _req ->
        {:ok, 200, [],
         Jason.encode!(%{
           "name" => "h9-unpriv-consumer",
           "on" => %{
             "push" => ["main"],
             "pipeline" => %{"id" => restricted_origin.id, "status" => "success"}
           },
           "steps" => [noop_step()]
         })}
      end)

      steal_resp =
        conn(
          :post,
          "/api/v1/webhooks/gitlab?pipeline_id=#{unpriv_gitops.id}",
          Jason.encode!(%{
            "object_kind" => "push",
            "ref" => "refs/heads/main",
            "checkout_sha" => sha_steal,
            "after" => sha_steal,
            "project" => %{
              "id" => 902,
              "path_with_namespace" => "acme/unpriv-consumer",
              "default_branch" => "main"
            }
          })
        )
        |> put_req_header("content-type", "application/json")
        |> put_req_header("x-gitlab-event", "Push Hook")
        |> put_req_header("x-gitlab-token", "h9-up-secret")
        |> Router.call(@opts)

      assert steal_resp.status == 422
      assert Jason.decode!(steal_resp.resp_body)["error"] == "UNKNOWN_UPSTREAM"
      assert WallyWest.get_pipeline(unpriv_gitops.id).on == nil
      assert WallyWest.Upstream.consumers_of(restricted_origin) == []

      # Defesa em profundidade: mesmo se upsert_gitops_pipeline fosse chamado direto em memória, consumers_of bloqueia disparo downstream!
      {:ok, forced} =
        WallyWest.Queue.upsert_gitops_pipeline(unpriv_gitops.id, %{
          name: "h9-unpriv-consumer",
          steps: unpriv_gitops.steps,
          on: %{pipeline: %{id: restricted_origin.id, status: "success"}}
        })

      assert forced.on != nil
      assert WallyWest.Upstream.consumers_of(restricted_origin) == []

      assert {:ok, _trig} = WallyWest.create_trigger(restricted_origin.id, %{"kind" => "manual"})

      wait_until(fn ->
        Enum.any?(WallyWest.list_jobs(), fn j ->
          j.pipeline_id == restricted_origin.id and j.status == "succeeded"
        end)
      end)

      Process.sleep(40)
      assert Enum.filter(WallyWest.list_jobs(), &(&1.pipeline_id == unpriv_gitops.id)) == []
    end
  end

  defp start_paginated_s3! do
    {:ok, listen} =
      :gen_tcp.listen(0, [
        :binary,
        packet: :raw,
        active: false,
        reuseaddr: true,
        ip: {127, 0, 0, 1}
      ])

    {:ok, port} = :inet.port(listen)

    {:ok, store} =
      Agent.start_link(fn -> %{objects: %{}, puts: 0, saw_continuation: false} end)

    pid = spawn(fn -> paginated_s3_accept(listen, store) end)

    on_exit(fn ->
      _ = :gen_tcp.close(listen)
      if Process.alive?(pid), do: Process.exit(pid, :kill)
      if Process.alive?(store), do: Agent.stop(store)
    end)

    {:ok, %{port: port, store: store}}
  end

  defp s3_put_count(%{store: store}), do: Agent.get(store, & &1.puts)

  defp s3_tamper!(%{store: store}, full_key, new_body) do
    Agent.update(store, &put_in(&1, [:objects, full_key], new_body))
  end

  defp s3_put_raw!(%{store: store}, full_key, body) do
    Agent.update(store, &put_in(&1, [:objects, full_key], body))
  end

  defp s3_keys_with_prefix(%{store: store}, prefix) do
    Agent.get(store, fn st ->
      st.objects |> Map.keys() |> Enum.filter(&String.starts_with?(&1, prefix))
    end)
  end

  defp s3_saw_continuation_token?(%{store: store}) do
    Agent.get(store, & &1.saw_continuation)
  end

  defp paginated_s3_accept(listen, store) do
    case :gen_tcp.accept(listen) do
      {:ok, sock} ->
        spawn(fn -> paginated_s3_serve(sock, store) end)
        paginated_s3_accept(listen, store)

      {:error, _} ->
        :ok
    end
  end

  defp paginated_s3_serve(sock, store) do
    case paginated_s3_read(sock, "") do
      {:ok, %{headers: headers, body: body}} ->
        [req_line | _] = String.split(headers, "\r\n")
        [method, target | _] = String.split(req_line, " ")
        uri = URI.parse(target)
        path = uri.path || "/"
        query = URI.decode_query(uri.query || "")

        cond do
          method == "GET" and Map.get(query, "list-type") == "2" ->
            prefix = Map.get(query, "prefix", "")
            token = Map.get(query, "continuation-token")

            if is_binary(token) and token != "" do
              # Verifica que continuation-token veio assinado antes de list-type na query canônica
              assert String.starts_with?(uri.query || "", "continuation-token=")
              Agent.update(store, &%{&1 | saw_continuation: true})
            end

            bucket = path |> String.trim_leading("/") |> String.split("/") |> hd()

            all_keys =
              Agent.get(store, fn st ->
                st.objects
                |> Map.keys()
                |> Enum.filter(&String.starts_with?(&1, bucket <> "/" <> prefix))
                |> Enum.map(&String.replace_prefix(&1, bucket <> "/", ""))
                |> Enum.sort()
              end)

            idx =
              case token do
                nil -> 0
                raw -> String.to_integer(raw)
              end

            page_keys = Enum.slice(all_keys, idx, 1)
            next_idx = idx + 1
            truncated? = next_idx < length(all_keys)

            xml =
              "<ListBucketResult>" <>
                "<IsTruncated>#{if truncated?, do: "true", else: "false"}</IsTruncated>" <>
                if(truncated?,
                  do: "<NextContinuationToken>#{next_idx}</NextContinuationToken>",
                  else: ""
                ) <>
                Enum.map_join(page_keys, "", &"<Key>#{&1}</Key>") <>
                "</ListBucketResult>"

            paginated_s3_reply(sock, 200, xml)

          method == "PUT" ->
            key = String.trim_leading(path, "/")

            Agent.update(store, fn st ->
              %{st | puts: st.puts + 1, objects: Map.put(st.objects, key, body)}
            end)

            paginated_s3_reply(sock, 200, "")

          method == "GET" ->
            key = String.trim_leading(path, "/")

            case Agent.get(store, &Map.get(&1.objects, key)) do
              nil -> paginated_s3_reply(sock, 404, "missing")
              data -> paginated_s3_reply(sock, 200, data)
            end

          method == "DELETE" ->
            key = String.trim_leading(path, "/")
            Agent.update(store, fn st -> %{st | objects: Map.delete(st.objects, key)} end)
            paginated_s3_reply(sock, 204, "")

          true ->
            paginated_s3_reply(sock, 405, "")
        end

      _ ->
        :ok
    end

    _ = :gen_tcp.close(sock)
  end

  defp paginated_s3_read(sock, acc) do
    case :gen_tcp.recv(sock, 0, 2_000) do
      {:ok, data} ->
        raw = acc <> data

        if String.contains?(raw, "\r\n\r\n") and
             String.contains?(String.downcase(raw), "expect: 100-continue") do
          _ = :gen_tcp.send(sock, "HTTP/1.1 100 Continue\r\n\r\n")
        end

        case :binary.split(raw, "\r\n\r\n") do
          [hdrs, rest] ->
            clen =
              hdrs
              |> String.split("\r\n")
              |> Enum.find_value(0, fn line ->
                case String.split(line, ":", parts: 2) do
                  [k, v] ->
                    if String.downcase(String.trim(k)) == "content-length",
                      do: v |> String.trim() |> String.to_integer()

                  _ ->
                    nil
                end
              end)

            if byte_size(rest) >= clen do
              {:ok, %{headers: hdrs, body: binary_part(rest, 0, clen)}}
            else
              paginated_s3_read(sock, raw)
            end

          _ ->
            paginated_s3_read(sock, raw)
        end

      _ ->
        :error
    end
  end

  defp paginated_s3_reply(sock, status, body) do
    payload = body || ""

    _ =
      :gen_tcp.send(
        sock,
        "HTTP/1.1 #{status} OK\r\ncontent-length: #{byte_size(payload)}\r\nconnection: close\r\n\r\n" <>
          payload
      )
  end

  defp ensure_system_user!(username) do
    case System.cmd("id", ["-u", username], stderr_to_stdout: true) do
      {_, 0} ->
        :ok

      _ ->
        {_, 0} = System.cmd("adduser", ["-D", "-H", "-s", "/bin/sh", username])
        :ok
    end
  end

  defp h6_tmp_dir do
    dir = Path.join(System.tmp_dir!(), "wally-h6-" <> WallyWest.Ids.new())
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    dir
  end

  defp noop_step do
    %{"key" => "noop", "name" => "Noop", "commands" => ["true"], "needs" => []}
  end

  defp create_pipeline_as(cookie, attrs) do
    c =
      json_conn(:post, "/api/v1/pipelines", attrs)
      |> put_req_header("cookie", cookie)
      |> Router.call(@opts)

    assert c.status == 201
    Jason.decode!(c.resp_body)
  end

  defp start_salus! do
    RbacSodSalusPlug.reset()

    {:ok, server} =
      Bandit.start_link(plug: RbacSodSalusPlug, ip: {127, 0, 0, 1}, port: 0, scheme: :http)

    on_exit(fn -> Process.exit(server, :normal) end)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    issuer = "http://127.0.0.1:#{port}/t/default"

    System.put_env("WALLY_SALUS_ISSUER_URL", issuer)
    System.put_env("WALLY_SALUS_CLIENT_ID", "siam_wally")
    System.put_env("WALLY_SALUS_CLIENT_SECRET", "secret_ok")
    System.put_env("WALLY_SALUS_AUDIENCE", "wally-west-api")
    System.put_env("WALLY_SALUS_REQUIRED", "true")
    Salus.reset_cache()
    issuer
  end

  defp login_cookie(email) do
    c =
      json_conn(:post, "/api/v1/auth/login", %{"email" => email, "password" => @password})
      |> Router.call(@opts)

    assert c.status == 200
    [set_cookie] = get_resp_header(c, "set-cookie")
    [pair | _] = String.split(set_cookie, ";")
    pair
  end

  defp json_conn(method, path, body) do
    conn(method, path, Jason.encode!(body))
    |> put_req_header("content-type", "application/json")
  end

  defp job_of(trigger_id) do
    WallyWest.list_jobs()
    |> Enum.find(&(&1.trigger_id == trigger_id and not Map.get(&1, :superseded, false)))
  end

  defp wait_until(fun, attempts \\ 120) do
    cond do
      fun.() ->
        :ok

      attempts <= 0 ->
        flunk("condição não aconteceu")

      true ->
        Process.sleep(25)
        wait_until(fun, attempts - 1)
    end
  end

  defp stop_jobs do
    WallyWest.JobSupervisor
    |> DynamicSupervisor.which_children()
    |> Enum.each(fn {_, pid, _, _} ->
      if is_pid(pid), do: DynamicSupervisor.terminate_child(WallyWest.JobSupervisor, pid)
    end)
  end
end
