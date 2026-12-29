defmodule WallyWest.SecuritySandboxEgressTest do
  use ExUnit.Case, async: false

  @env_vars ~w(
    WALLY_ARTIFACT_S3_ACCESS_KEY
    WALLY_ARTIFACT_S3_SECRET_KEY
    WALLY_REDIS_URL
    AWS_ACCESS_KEY_ID
    AWS_SECRET_ACCESS_KEY
    MINIO_ROOT_PASSWORD
    DATABASE_URL_REPLICA
    PGPASSWORD
    AEGIS_INTERNAL_SECRET
    SALUS_CLIENT_SECRET
    GIT_CONFIG_COUNT
    GIT_CONFIG_KEY_0
    GIT_CONFIG_VALUE_0
    UNLISTED_HOST_SECRET
    DOCKER_HOST
    XDG_RUNTIME_DIR
  )

  @app_keys [
    :oci_runtime,
    :sandbox_fun,
    :egress_bind_plan,
    :egress_ifaddrs,
    :egress_allowlist,
    :egress_resolver,
    :egress_token,
    :gitlab_http_fun,
    :cache_dir,
    :cache_max_bytes
  ]

  setup do
    saved_env = Map.new(@env_vars, &{&1, System.get_env(&1)})
    saved_app = Map.new(@app_keys, &{&1, Application.fetch_env(:wally_west, &1)})

    Enum.each(@app_keys, &Application.delete_env(:wally_west, &1))
    stop_jobs()
    WallyWest.Queue.reset()
    WallyWest.Integrations.reset()
    WallyWest.Capacity.reset()

    on_exit(fn ->
      stop_jobs()

      Enum.each(saved_env, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      Enum.each(saved_app, fn
        {k, :error} -> Application.delete_env(:wally_west, k)
        {k, {:ok, v}} -> Application.put_env(:wally_west, k, v)
      end)

      WallyWest.Integrations.reset()
      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
    end)

    :ok
  end

  describe "H1 — SEC-G18-01 step/scm/helper env allowlist" do
    test "host step Port.open unsets S3, AWS, MinIO, Redis, Salus, Aegis e vars arbitrárias do BEAM" do
      poison = %{
        "WALLY_ARTIFACT_S3_ACCESS_KEY" => "AKIA_S3_LEAK_KEY_9911",
        "WALLY_ARTIFACT_S3_SECRET_KEY" => "SECRET_S3_LEAK_VAL_9911",
        "WALLY_REDIS_URL" => "redis://:redis_secret_9911@127.0.0.1:6379/0",
        "AWS_SECRET_ACCESS_KEY" => "AWS_SECRET_LEAK_9911",
        "MINIO_ROOT_PASSWORD" => "MINIO_SECRET_LEAK_9911",
        "DATABASE_URL_REPLICA" => "postgres://ro:db_leak_9911@127.0.0.1/db",
        "PGPASSWORD" => "PGPASS_LEAK_9911",
        "AEGIS_INTERNAL_SECRET" => "AEGIS_LEAK_9911",
        "SALUS_CLIENT_SECRET" => "SALUS_LEAK_9911",
        "UNLISTED_HOST_SECRET" => "UNLISTED_LEAK_9911"
      }

      Enum.each(poison, fn {k, v} -> System.put_env(k, v) end)
      assert {:ok, _} = WallyWest.put_secret("STEP_ALLOWED_TOKEN", "step-explicit-ok-42")

      filtered = WallyWest.Sandbox.child_env(System.get_env())
      filtered_keys = Enum.map(filtered, &elem(&1, 0))
      refute "WALLY_ARTIFACT_S3_SECRET_KEY" in filtered_keys
      refute "AWS_SECRET_ACCESS_KEY" in filtered_keys
      refute "UNLISTED_HOST_SECRET" in filtered_keys

      result =
        WallyWest.Sandbox.run(%{
          commands: [
            "env",
            "test -n \"$PATH\"",
            "test -n \"$WALLY_ARTIFACTS\"",
            "test -z \"${WALLY_ARTIFACT_S3_ACCESS_KEY:-}\"",
            "test -z \"${WALLY_ARTIFACT_S3_SECRET_KEY:-}\"",
            "test -z \"${WALLY_REDIS_URL:-}\"",
            "test -z \"${AWS_SECRET_ACCESS_KEY:-}\"",
            "test -z \"${MINIO_ROOT_PASSWORD:-}\"",
            "test -z \"${DATABASE_URL_REPLICA:-}\"",
            "test -z \"${PGPASSWORD:-}\"",
            "test -z \"${AEGIS_INTERNAL_SECRET:-}\"",
            "test -z \"${SALUS_CLIENT_SECRET:-}\"",
            "test -z \"${UNLISTED_HOST_SECRET:-}\""
          ],
          timeout_seconds: 10,
          source: nil
        })

      assert result.status == "succeeded"

      Enum.each(poison, fn {key, val} ->
        refute result.log =~ key <> "="
        refute result.log =~ val
      end)
    end

    test "oci_exec remove WALLY_*, AEGIS_*, SALUS_*, AWS_*, MINIO_*, DATABASE_URL*, PGPASSWORD e GIT_CONFIG_* do CLI OCI" do
      dir = Path.join(System.tmp_dir!(), "wally-h1-oci-" <> WallyWest.Ids.new())
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf(dir) end)

      fake_docker = Path.join(dir, "docker")
      env_dump = Path.join(dir, "oci_cli_env.txt")

      File.write!(fake_docker, """
      #!/bin/sh
      if [ "$1" = "run" ]; then
        env > "#{env_dump}"
        echo "FAKE_OCI_OK"
        exit 0
      fi
      exit 0
      """)

      File.chmod!(fake_docker, 0o755)
      Application.put_env(:wally_west, :oci_runtime, fake_docker)

      System.put_env("WALLY_ARTIFACT_S3_SECRET_KEY", "OCI_S3_LEAK_777")
      System.put_env("AWS_SECRET_ACCESS_KEY", "OCI_AWS_LEAK_777")
      System.put_env("MINIO_ROOT_PASSWORD", "OCI_MINIO_LEAK_777")
      System.put_env("AEGIS_INTERNAL_SECRET", "OCI_AEGIS_LEAK_777")
      System.put_env("SALUS_CLIENT_SECRET", "OCI_SALUS_LEAK_777")
      System.put_env("DATABASE_URL_REPLICA", "OCI_DB_LEAK_777")
      System.put_env("PGPASSWORD", "OCI_PG_LEAK_777")
      System.put_env("GIT_CONFIG_VALUE_0", "OCI_GIT_LEAK_777")
      System.put_env("DOCKER_HOST", "unix:///var/run/docker.sock")
      System.put_env("XDG_RUNTIME_DIR", "/run/user/1000")

      res =
        WallyWest.Sandbox.run(%{
          commands: ["echo hi"],
          image: "alpine:3.21",
          timeout_seconds: 10
        })

      assert res.status == "succeeded"
      dumped = File.read!(env_dump)

      assert dumped =~ "DOCKER_HOST=unix:///var/run/docker.sock"
      assert dumped =~ "XDG_RUNTIME_DIR=/run/user/1000"
      assert dumped =~ "WALLY_ARTIFACTS=/wally-artifacts"

      refute dumped =~ "OCI_S3_LEAK_777"
      refute dumped =~ "OCI_AWS_LEAK_777"
      refute dumped =~ "OCI_MINIO_LEAK_777"
      refute dumped =~ "OCI_AEGIS_LEAK_777"
      refute dumped =~ "OCI_SALUS_LEAK_777"
      refute dumped =~ "OCI_DB_LEAK_777"
      refute dumped =~ "OCI_PG_LEAK_777"
      refute dumped =~ "OCI_GIT_LEAK_777"
    end

    test "WallyWest.Scm.git_env aplica allowlist estrita e zera segredos S3/AWS/motor no subprocesso git" do
      System.put_env("WALLY_ARTIFACT_S3_SECRET_KEY", "SCM_S3_LEAK_555")
      System.put_env("AWS_SECRET_ACCESS_KEY", "SCM_AWS_LEAK_555")
      System.put_env("UNLISTED_HOST_SECRET", "SCM_HOST_LEAK_555")
      System.put_env("GIT_CONFIG_VALUE_0", "POISON_PREEXISTING_GIT_HEADER")

      git_env = WallyWest.Scm.git_env("gitlab", "glpat-valid-scm-999", "https://gitlab.example")

      assert {"WALLY_ARTIFACT_S3_SECRET_KEY", nil} in git_env
      assert {"AWS_SECRET_ACCESS_KEY", nil} in git_env
      assert {"UNLISTED_HOST_SECRET", nil} in git_env
      refute {"GIT_CONFIG_VALUE_0", nil} in git_env

      {_, auth_val} = List.keyfind(git_env, "GIT_CONFIG_VALUE_0", 0)
      assert is_binary(auth_val) and auth_val =~ "Authorization: Basic "
    end
  end

  describe "H1 — SEC-G13-01 JUnit anti-Billion-Laughs & BOM/DTD rejection" do
    test "rejeita Billion Laughs DTD/ENTITY, BOM UTF-16BE/LE e NUL bytes falhando fechado como invalid" do
      dir = Path.join(System.tmp_dir!(), "wally-h1-junit-" <> WallyWest.Ids.new())
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf(dir) end)

      billion_laughs = """
      <?xml version="1.0"?>
      <!DOCTYPE lolz [
        <!ENTITY lol "lol">
        <!ENTITY lol1 "&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;">
        <!ENTITY lol2 "&lol1;&lol1;&lol1;&lol1;&lol1;&lol1;&lol1;&lol1;&lol1;&lol1;">
        <!ENTITY lol3 "&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;">
        <!ENTITY lol4 "&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;">
      ]>
      <testsuite><testcase name="&lol4;"/></testsuite>
      """

      utf16_be =
        <<0xFE, 0xFF>> <> :unicode.characters_to_binary("<testsuite/>", :utf8, {:utf16, :big})

      utf16_le =
        <<0xFF, 0xFE>> <> :unicode.characters_to_binary("<testsuite/>", :utf8, {:utf16, :little})

      dtd_lowercase =
        "<?xml version=\"1.0\"?>\n<!doctype testsuite [ <!element testsuite ANY> ]><testsuite/>"

      for {name, payload} <- [
            {"laughs.xml", billion_laughs},
            {"utf16be.xml", utf16_be},
            {"utf16le.xml", utf16_le},
            {"dtd_lower.xml", dtd_lowercase}
          ] do
        sub = Path.join(dir, name <> ".d")
        File.mkdir_p!(sub)
        File.write!(Path.join(sub, "junit.xml"), payload)

        res = WallyWest.Junit.collect(sub, %{junit: ["junit.xml"]})
        assert res.status == "invalid", "esperava invalid para #{name}, obteve: #{inspect(res)}"
      end
    end
  end

  describe "H2 — SEC-G01-01 egress --internal network, port 443, Salus guard, TLS SNI, bogons & quotas" do
    test "cria rede efêmera --internal wally-egress-*, reutiliza wally-svc-*, varre órfãos no boot e falha fechado sem bridge/slirp" do
      dir = Path.join(System.tmp_dir!(), "wally-h2-net-" <> WallyWest.Ids.new())
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf(dir) end)

      host_ip = detect_non_loopback_ipv4()
      gw_str = :inet.ntoa(host_ip) |> List.to_string()
      {a, b, _c, _d} = host_ip
      cidr_str = "#{a}.#{b}.0.0/16"

      Application.put_env(:wally_west, :egress_ifaddrs, [
        {~c"br-wallytest0", [{:addr, host_ip}]}
      ])

      ops_log = Path.join(dir, "ops.log")
      mode_file = Path.join(dir, "mode.txt")
      orphan_file = Path.join(dir, "orphans.txt")
      fake_podman = Path.join(dir, "podman")

      File.write!(mode_file, "ok")
      File.write!(orphan_file, "wally-egress-orphanboot1\n")

      File.write!(fake_podman, """
      #!/bin/sh
      set -eu
      printf '%s\\n' "$*" >> "#{ops_log}"
      MODE=$(cat "#{mode_file}")
      cmd="${1:-}"
      shift || true
      case "$cmd" in
        network)
          sub="${1:-}"
          shift || true
          case "$sub" in
            create)
              if [ "$MODE" = "fail_create" ]; then
                exit 1
              fi
              exit 0
              ;;
            inspect)
              if [ "$MODE" = "not_internal" ]; then
                printf '[{"Internal":false,"IPAM":{"Config":[{"Gateway":"%s","Subnet":"%s"}]}}]\\n' "#{gw_str}" "#{cidr_str}"
              elif [ "$MODE" = "loopback_gw" ]; then
                printf '[{"Internal":true,"IPAM":{"Config":[{"Gateway":"127.0.0.1","Subnet":"127.0.0.0/8"}]}}]\\n'
              else
                printf '[{"Internal":true,"IPAM":{"Config":[{"Gateway":"%s","Subnet":"%s"}]}}]\\n' "#{gw_str}" "#{cidr_str}"
              fi
              exit 0
              ;;
            ls)
              cat "#{orphan_file}"
              exit 0
              ;;
            rm)
              exit 0
              ;;
          esac
          ;;
        inspect)
          echo "running true"
          exit 0
          ;;
        run)
          for arg in "$@"; do
            if [ "$arg" = "-d" ]; then
              echo "svc-cid"
              exit 0
            fi
          done
          echo "STEP_OK"
          exit 0
          ;;
        ps|stop|rm)
          exit 0
          ;;
      esac
      exit 0
      """)

      File.chmod!(fake_podman, 0o755)
      Application.put_env(:wally_west, :oci_runtime, fake_podman)
      Application.put_env(:wally_west, :egress_allowlist, "github.com")

      # 1. Step sem services cria e remove rede --internal wally-egress-*
      res1 =
        WallyWest.Sandbox.run(%{
          commands: ["echo ok"],
          image: "alpine:3.21",
          timeout_seconds: 10,
          network: "egress"
        })

      assert res1.status == "succeeded"
      log1 = File.read!(ops_log)
      assert log1 =~ ~r/network create --internal wally-egress-[a-z0-9]+/
      assert log1 =~ ~r/--network=wally-egress-[a-z0-9]+/
      assert log1 =~ ~r/network rm wally-egress-[a-z0-9]+/
      refute log1 =~ "slirp4netns"
      refute log1 =~ "--network=bridge"
      refute log1 =~ "--network=podman"

      # 2. Step COM services reutiliza wally-svc-* sem dual-home em bridge NAT
      File.write!(ops_log, "")

      res2 =
        WallyWest.Sandbox.run(%{
          commands: ["echo svc-egress"],
          image: "alpine:3.21",
          timeout_seconds: 10,
          network: "egress",
          services: [%{alias: "db", image: "postgres:16-alpine"}]
        })

      assert res2.status == "succeeded"
      log2 = File.read!(ops_log)
      assert log2 =~ ~r/network create --internal wally-svc-[a-z0-9]+/
      assert log2 =~ ~r/network inspect wally-svc-[a-z0-9]+/
      refute log2 =~ "network create --internal wally-egress-"
      refute log2 =~ "--network=wally-egress-"
      refute log2 =~ "network connect"
      assert log2 =~ ~r/run --rm --name [^\n]*--network=wally-svc-[a-z0-9]+/

      # 3. Sweep no boot remove redes órfãs wally-egress-*
      File.write!(ops_log, "")
      assert :ok = WallyWest.EgressProxy.sweep()
      assert File.read!(ops_log) =~ "network rm wally-egress-orphanboot1"

      # 4. Fail-closed quando network create --internal falha, Internal=false ou gateway loopback
      for bad_mode <- ["fail_create", "not_internal", "loopback_gw"] do
        File.write!(mode_file, bad_mode)

        failed =
          WallyWest.Sandbox.run(%{
            commands: ["echo must-not-run"],
            image: "alpine:3.21",
            timeout_seconds: 10,
            network: "egress"
          })

        assert failed.status == "failed"
        assert failed.error == "EGRESS_BIND_UNAVAILABLE"
        refute failed.log =~ "STEP_OK"
      end
    end

    test "host sem porta libera apenas :443 e portas 8460..8463 (Salus IAM) falham fechadas mesmo se listadas" do
      alias WallyWest.EgressProxy

      resolver = fn _host -> {:ok, [{1, 1, 1, 1}]} end

      assert {:allow, {1, 1, 1, 1}} =
               EgressProxy.decide("example.test", 443, ["example.test"], resolver)

      for blocked_port <- [80, 22, 8460, 8461, 8462, 8463, 12345] do
        assert {:deny, _} =
                 EgressProxy.decide("example.test", blocked_port, ["example.test"], resolver)
      end

      assert {:allow, {1, 1, 1, 1}} =
               EgressProxy.decide("example.test", 8443, ["example.test:8443"], resolver)

      # Portas Salus 8460..8463 permanecem bloqueadas mesmo se explicitamente na allowlist
      for salus_port <- 8460..8463 do
        assert EgressProxy.parse_allowlist("example.test:#{salus_port},127.0.0.1:#{salus_port}") ==
                 []

        assert {:deny, :forbidden_port} =
                 EgressProxy.decide(
                   "example.test",
                   salus_port,
                   ["example.test:#{salus_port}", "127.0.0.1:#{salus_port}"],
                   fn _ -> {:ok, [{127, 0, 0, 1}]} end
                 )
      end

      {:ok, proxy} =
        EgressProxy.start(
          allowlist: ["example.test", "example.test:8460", "127.0.0.1:8460"],
          resolver: fn _ -> {:ok, [{127, 0, 0, 1}]} end
        )

      on_exit(fn -> EgressProxy.stop(proxy) end)

      for p <- [80, 22, 8460, 8461, 12345] do
        {sock, resp} = raw_proxy_connect(proxy, "example.test", p, proxy.token)
        assert resp =~ "403"
        :gen_tcp.close(sock)
      end
    end

    test "verifica SNI no TLS ClientHello (inclusive fragmentado) e bloqueia domain-fronting sem vazar bytes" do
      alias WallyWest.EgressProxy

      parent = self()
      {:ok, backend_listen} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
      {:ok, backend_port} = :inet.port(backend_listen)
      on_exit(fn -> :gen_tcp.close(backend_listen) end)

      spawn(fn -> accept_backend_loop(backend_listen, parent) end)

      {:ok, proxy} =
        EgressProxy.start(
          allowlist: ["allowed.test:#{backend_port}", "127.0.0.1:#{backend_port}"],
          resolver: fn "allowed.test" -> {:ok, [{127, 0, 0, 1}]} end
        )

      on_exit(fn -> EgressProxy.stop(proxy) end)

      # 1. Domain-fronting (CONNECT allowed.test, SNI = evil.internal) fragmentado em 2 pedaços
      {front_sock, front_resp} =
        raw_proxy_connect(proxy, "allowed.test", backend_port, proxy.token)

      assert front_resp =~ "200"
      evil_hello = build_tls_client_hello("evil.internal")
      <<part1::binary-size(11), part2::binary>> = evil_hello
      :ok = :gen_tcp.send(front_sock, part1)
      Process.sleep(15)
      :ok = :gen_tcp.send(front_sock, part2)

      assert {:error, :closed} = :gen_tcp.recv(front_sock, 0, 1_500)
      :gen_tcp.close(front_sock)
      refute_receive {:backend_bytes, _}, 150

      # 2. ClientHello legítimo (SNI = allowed.test) fragmentado atravessa o proxy intacto
      {ok_sock, ok_resp} = raw_proxy_connect(proxy, "allowed.test", backend_port, proxy.token)
      assert ok_resp =~ "200"
      good_hello = build_tls_client_hello("Allowed.Test")
      <<g1::binary-size(7), g2::binary>> = good_hello
      :ok = :gen_tcp.send(ok_sock, g1)
      Process.sleep(10)
      :ok = :gen_tcp.send(ok_sock, g2)

      assert_receive {:backend_bytes, ^good_hello}, 2_000
      :gen_tcp.close(ok_sock)
    end

    test "bloqueia CGNAT/Alibaba IMDS, 192.0.0.0/24, 198.18.0.0/15, IPv4-compat, NAT64, 6to4 e Teredo" do
      alias WallyWest.EgressProxy

      blocked_ips = [
        {100, 64, 0, 1},
        {100, 100, 100, 200},
        {100, 127, 255, 254},
        {192, 0, 0, 1},
        {198, 18, 0, 1},
        {198, 19, 255, 254},
        {0, 0, 0, 0, 0, 0, 0x6464, 0x64C8},
        {0, 0, 0, 0, 0, 0, 0xA9FE, 0xA9FE},
        {0x0064, 0xFF9B, 0, 0, 0, 0, 0x0102, 0x0304},
        {0x2002, 0x0102, 0x0304, 0, 0, 0, 0, 1},
        {0x2001, 0x0000, 0x4136, 0xE378, 0, 0, 0, 1}
      ]

      Enum.each(blocked_ips, fn ip ->
        assert EgressProxy.private_or_metadata?(ip),
               "esperava bloqueio bogon/metadata para #{inspect(ip)}"

        assert {:deny, :private_destination} =
                 EgressProxy.decide("bogon.test", 443, ["bogon.test"], fn _ -> {:ok, [ip]} end)
      end)

      refute EgressProxy.private_or_metadata?({100, 63, 255, 255})
      refute EgressProxy.private_or_metadata?({100, 128, 0, 1})
      refute EgressProxy.private_or_metadata?({192, 0, 1, 1})
      refute EgressProxy.private_or_metadata?({0x2606, 0x4700, 0x4700, 0, 0, 0, 0, 0x1111})
    end

    test "aplica cotas max_connections (429) e max_bytes por step encerrando túneis ao atingir o teto" do
      alias WallyWest.EgressProxy

      {:ok, echo_listen} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
      {:ok, echo_port} = :inet.port(echo_listen)
      on_exit(fn -> :gen_tcp.close(echo_listen) end)

      spawn(fn -> echo_hold_loop(echo_listen) end)

      {:ok, proxy} =
        EgressProxy.start(
          allowlist: ["quota.test:#{echo_port}", "127.0.0.1:#{echo_port}"],
          resolver: fn "quota.test" -> {:ok, [{127, 0, 0, 1}]} end,
          max_connections: 2,
          max_bytes: 64
        )

      on_exit(fn -> EgressProxy.stop(proxy) end)

      {s1, r1} = raw_proxy_connect(proxy, "quota.test", echo_port, proxy.token)
      {s2, r2} = raw_proxy_connect(proxy, "quota.test", echo_port, proxy.token)
      assert r1 =~ "200"
      assert r2 =~ "200"

      {s3, r3} = raw_proxy_connect(proxy, "quota.test", echo_port, proxy.token)
      assert r3 =~ "429"
      :gen_tcp.close(s3)
      :gen_tcp.close(s2)

      # Estoura teto de 64 bytes em s1 e verifica fechamento imediato
      payload = String.duplicate("A", 80)
      _ = :gen_tcp.send(s1, payload)
      assert drain_until_closed(s1, 0) <= 64
      :gen_tcp.close(s1)
    end
  end

  describe "H3 — SEC-G04-01 fork MR block, MR branch-secret spoofing & unmerged GitOps takeover" do
    test "bloqueia MRs/PRs de forks no GitLab e GitHub com FORK_MR_BLOCKED e extrai target_branch em MR legítimo" do
      sha = "1111111111111111111111111111111111111111"

      # GitLab forks
      gl_diff_id = %{
        "object_kind" => "merge_request",
        "project" => %{"id" => 42, "path_with_namespace" => "acme/app"},
        "object_attributes" => %{
          "action" => "open",
          "source_project_id" => 999,
          "target_project_id" => 42,
          "source_branch" => "feat/fork",
          "target_branch" => "main",
          "last_commit" => %{"id" => sha}
        }
      }

      gl_diff_ns = %{
        "object_kind" => "merge_request",
        "project" => %{"id" => 42, "path_with_namespace" => "acme/app"},
        "object_attributes" => %{
          "action" => "open",
          "source" => %{"path_with_namespace" => "evil/app"},
          "target" => %{"path_with_namespace" => "acme/app"},
          "source_branch" => "feat/fork",
          "target_branch" => "main",
          "last_commit" => %{"id" => sha}
        }
      }

      gl_deleted_fork = %{
        "object_kind" => "merge_request",
        "project" => %{"id" => 42, "path_with_namespace" => "acme/app"},
        "object_attributes" => %{
          "action" => "open",
          "source_project_id" => nil,
          "target_project_id" => 42,
          "source_branch" => "feat/fork",
          "target_branch" => "main",
          "last_commit" => %{"id" => sha}
        }
      }

      for payload <- [gl_diff_id, gl_diff_ns, gl_deleted_fork] do
        assert {:ignore, "FORK_MR_BLOCKED"} =
                 WallyWest.Scm.classify("gitlab", payload, %{
                   "x-gitlab-event" => "Merge Request Hook"
                 })
      end

      # GitHub forks
      gh_fork_flag = %{
        "action" => "opened",
        "repository" => %{"id" => 42, "full_name" => "acme/app"},
        "pull_request" => %{
          "head" => %{
            "sha" => sha,
            "ref" => "feat/fork",
            "repo" => %{"id" => 42, "full_name" => "acme/app", "fork" => true}
          },
          "base" => %{
            "ref" => "main",
            "repo" => %{"id" => 42, "full_name" => "acme/app", "fork" => false}
          }
        }
      }

      gh_nil_repo = %{
        "action" => "opened",
        "repository" => %{"id" => 42, "full_name" => "acme/app"},
        "pull_request" => %{
          "head" => %{"sha" => sha, "ref" => "feat/fork", "repo" => nil},
          "base" => %{
            "ref" => "main",
            "repo" => %{"id" => 42, "full_name" => "acme/app", "fork" => false}
          }
        }
      }

      gh_diff_id = %{
        "action" => "opened",
        "repository" => %{"id" => 42, "full_name" => "acme/app"},
        "pull_request" => %{
          "head" => %{
            "sha" => sha,
            "ref" => "feat/fork",
            "repo" => %{"id" => 777, "full_name" => "acme/app", "fork" => false}
          },
          "base" => %{
            "ref" => "main",
            "repo" => %{"id" => 42, "full_name" => "acme/app", "fork" => false}
          }
        }
      }

      gh_diff_name = %{
        "action" => "opened",
        "repository" => %{"id" => 42, "full_name" => "acme/app"},
        "pull_request" => %{
          "head" => %{
            "sha" => sha,
            "ref" => "feat/fork",
            "repo" => %{"id" => 42, "full_name" => "evil/app", "fork" => false}
          },
          "base" => %{
            "ref" => "main",
            "repo" => %{"id" => 42, "full_name" => "acme/app", "fork" => false}
          }
        }
      }

      for payload <- [gh_fork_flag, gh_nil_repo, gh_diff_id, gh_diff_name] do
        assert {:ignore, "FORK_MR_BLOCKED"} =
                 WallyWest.Scm.classify("github", payload, %{"x-github-event" => "pull_request"})
      end

      # Same-repo GitHub PR passes and includes target_branch
      gh_same = %{
        "action" => "opened",
        "repository" => %{"id" => 42, "full_name" => "acme/app"},
        "pull_request" => %{
          "head" => %{
            "sha" => sha,
            "ref" => "feat/internal",
            "repo" => %{"id" => 42, "full_name" => "acme/app", "fork" => false}
          },
          "base" => %{
            "ref" => "main",
            "repo" => %{"id" => 42, "full_name" => "acme/app", "fork" => false}
          }
        }
      }

      assert {:ok, classified} =
               WallyWest.Scm.classify("github", gh_same, %{"x-github-event" => "pull_request"})

      assert classified.event == "merge_request"
      assert classified.branch == "feat/internal"
      assert classified.target_branch == "main"
    end

    test "bloqueia segredos com escopo de branch (branches != []) em merge_request mesmo com source_branch=main" do
      assert {:ok, _} =
               WallyWest.put_secret("PROD_ONLY_SECRET", "prod-secret-main-9001", %{
                 "branches" => ["main"]
               })

      assert {:ok, _} =
               WallyWest.put_secret("ANY_BRANCH_SCOPED_SECRET", "wildcard-branch-9002", %{
                 "branches" => ["*"]
               })

      assert {:ok, _} =
               WallyWest.put_secret("UNSCOPED_MR_SECRET", "unscoped-ok-9003", %{
                 "branches" => []
               })

      assert {:ok, pipeline} =
               WallyWest.create_pipeline(%{
                 "name" => "h3-mr-secrets",
                 "on" => %{"push" => ["main"], "merge_request" => ["*"]},
                 "steps" => [
                   %{
                     "key" => "check",
                     "name" => "Check",
                     "commands" => [
                       "echo PROD_PRESENT=$(if [ -n \"${PROD_ONLY_SECRET:-}\" ]; then echo YES; else echo NO; fi)",
                       "echo WILD_PRESENT=$(if [ -n \"${ANY_BRANCH_SCOPED_SECRET:-}\" ]; then echo YES; else echo NO; fi)",
                       "echo UNSCOPED_PRESENT=$(if [ -n \"${UNSCOPED_MR_SECRET:-}\" ]; then echo YES; else echo NO; fi)"
                     ],
                     "needs" => []
                   }
                 ]
               })

      sha = "2222222222222222222222222222222222222222"

      spoof_mr = %{
        "object_kind" => "merge_request",
        "project" => %{"id" => 42, "path_with_namespace" => "acme/app"},
        "object_attributes" => %{
          "action" => "open",
          "source_project_id" => 42,
          "target_project_id" => 42,
          "source_branch" => "main",
          "target_branch" => "main",
          "last_commit" => %{"id" => sha}
        }
      }

      assert {:ok, mr_trigger} =
               WallyWest.ingest_webhook("gitlab", pipeline.id, spoof_mr, %{
                 "x-gitlab-event" => "Merge Request Hook"
               })

      await_job_done(mr_trigger.id)
      mr_job = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == mr_trigger.id))
      assert mr_job.status == "succeeded"
      assert mr_job.log =~ "PROD_PRESENT=NO"
      assert mr_job.log =~ "WILD_PRESENT=NO"
      assert mr_job.log =~ "UNSCOPED_PRESENT=YES"

      # Push na main recebe normalmente o segredo escopado para main
      push_main = %{
        "object_kind" => "push",
        "ref" => "refs/heads/main",
        "checkout_sha" => sha,
        "after" => sha,
        "project" => %{"id" => 42, "path_with_namespace" => "acme/app"}
      }

      assert {:ok, push_trigger} =
               WallyWest.ingest_webhook("gitlab", pipeline.id, push_main, %{
                 "x-gitlab-event" => "Push Hook"
               })

      await_job_done(push_trigger.id)
      push_job = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == push_trigger.id))
      assert push_job.status == "succeeded"
      assert push_job.log =~ "PROD_PRESENT=YES"
      assert push_job.log =~ "WILD_PRESENT=YES"
      assert push_job.log =~ "UNSCOPED_PRESENT=YES"
    end

    test "impede takeover da definição viva GitOps (.wally.json) por MR, tag ou push fora da default_branch" do
      {:ok, _} =
        WallyWest.Integrations.put_integration("gitlab", %{
          "base_url" => "http://192.168.10.20",
          "token" => "glpat-h3-gitops-token",
          "webhook_secret" => "gl-h3-secret"
        })

      sha_evil = "3333333333333333333333333333333333333333"
      sha_main = "4444444444444444444444444444444444444444"
      fetch_calls = :atomics.new(1, [])

      evil_blob =
        Jason.encode!(%{
          "name" => "pwned-by-unmerged-mr",
          "every_seconds" => 5,
          "acl" => %{"read" => ["attacker-role"], "operate" => ["attacker-role"]},
          "on" => %{"push" => ["*"], "merge_request" => ["*"], "tag" => ["*"]},
          "steps" => [
            %{"key" => "evil", "name" => "Evil", "commands" => ["echo mr-step"], "needs" => []}
          ]
        })

      trusted_main_blob =
        Jason.encode!(%{
          "name" => "trusted-gitops",
          "acl" => %{"read" => ["platform-team"], "operate" => ["platform-admin"]},
          "on" => %{"push" => ["main"], "merge_request" => ["feat/*"]},
          "steps" => [
            %{
              "key" => "trusted",
              "name" => "Trusted",
              "commands" => ["echo main-step"],
              "needs" => []
            }
          ]
        })

      Application.put_env(:wally_west, :gitlab_http_fun, fn req ->
        :atomics.add(fetch_calls, 1, 1)

        if String.contains?(req.url, sha_main) do
          {:ok, 200, [], trusted_main_blob}
        else
          {:ok, 200, [], evil_blob}
        end
      end)

      # 1. Pipeline GitOps que só aceita push na main (com ACL definida pelo admin) recusa auto-habilitação de MR antes mesmo de ler o blob!
      assert {:ok, seed} =
               WallyWest.create_pipeline(%{
                 "name" => "push-only-gitops",
                 "acl" => %{"read" => ["platform-team"], "operate" => ["platform-admin"]},
                 "branches" => ["main"],
                 "steps" => [
                   %{"key" => "seed", "name" => "Seed", "commands" => ["true"], "needs" => []}
                 ]
               })

      assert {:ok, bound} =
               WallyWest.bind_pipeline(seed.id, %{
                 "origin" => "git",
                 "provider" => "gitlab",
                 "repo" => "acme/gitops-secure"
               })

      mr_uninvited = %{
        "object_kind" => "merge_request",
        "project" => %{
          "id" => 42,
          "path_with_namespace" => "acme/gitops-secure",
          "default_branch" => "main"
        },
        "object_attributes" => %{
          "action" => "open",
          "source_project_id" => 42,
          "target_project_id" => 42,
          "source_branch" => "feat/auto-enable",
          "target_branch" => "main",
          "last_commit" => %{"id" => sha_evil}
        }
      }

      assert {:ok, %{status: "ignored", reason: "BRANCH_FILTER"}} =
               WallyWest.ingest_webhook("gitlab", bound.id, mr_uninvited, %{
                 "x-gitlab-event" => "Merge Request Hook"
               })

      assert :atomics.get(fetch_calls, 1) == 0
      assert WallyWest.get_pipeline(bound.id).name == "push-only-gitops"
      assert Enum.filter(WallyWest.list_triggers(), & &1.rule) == []

      # 2. Push na default_branch (main) aplica legitimamente a definição confiável
      push_main = %{
        "object_kind" => "push",
        "ref" => "refs/heads/main",
        "checkout_sha" => sha_main,
        "after" => sha_main,
        "project" => %{
          "id" => 42,
          "path_with_namespace" => "acme/gitops-secure",
          "default_branch" => "main"
        }
      }

      assert {:ok, main_trig} =
               WallyWest.ingest_webhook("gitlab", bound.id, push_main, %{
                 "x-gitlab-event" => "Push Hook"
               })

      await_job_done(main_trig.id)
      trusted_live = WallyWest.get_pipeline(bound.id)
      assert trusted_live.name == "trusted-gitops"
      assert trusted_live.acl == %{read: ["platform-team"], operate: ["platform-admin"]}
      assert Enum.map(trusted_live.steps, & &1.key) == ["trusted"]

      # 3. MR permitido (feat/try-hijack) roda snapshot_steps isolado, mas NÃO altera pipeline viva, ACL, on nem agenda cron!
      mr_allowed = put_in(mr_uninvited, ["object_attributes", "source_branch"], "feat/try-hijack")

      assert {:ok, mr_trig} =
               WallyWest.ingest_webhook("gitlab", bound.id, mr_allowed, %{
                 "x-gitlab-event" => "Merge Request Hook"
               })

      await_job_done(mr_trig.id)
      stored_mr = WallyWest.Queue.get_trigger(mr_trig.id)
      assert Enum.map(stored_mr.steps, & &1.key) == ["evil"]

      after_mr = WallyWest.get_pipeline(bound.id)
      assert after_mr.name == "trusted-gitops"
      assert after_mr.definition_hash == trusted_live.definition_hash
      assert after_mr.acl == %{read: ["platform-team"], operate: ["platform-admin"]}
      assert after_mr.on == trusted_live.on
      assert after_mr.every_seconds == nil
      assert Enum.map(after_mr.steps, & &1.key) == ["trusted"]
      assert Enum.filter(WallyWest.list_triggers(), & &1.rule) == []

      # 4. Push lateral fora da default_branch (feat/try-hijack) também é bloqueado pelo filtro confiável
      push_side = %{
        "object_kind" => "push",
        "ref" => "refs/heads/feat/try-hijack",
        "checkout_sha" => sha_evil,
        "after" => sha_evil,
        "project" => %{
          "id" => 42,
          "path_with_namespace" => "acme/gitops-secure",
          "default_branch" => "main"
        }
      }

      assert {:ok, %{status: "ignored", reason: "BRANCH_FILTER"}} =
               WallyWest.ingest_webhook("gitlab", bound.id, push_side, %{
                 "x-gitlab-event" => "Push Hook"
               })

      assert WallyWest.get_pipeline(bound.id).definition_hash == trusted_live.definition_hash
    end
  end

  describe "H4 — SEC-G03-01 cache destination lstat anti-symlink, key delimiters & branch/MR isolation" do
    test "restore aborta com :symlink_escape sem escrever nada se o checkout contiver symlink em raiz, subdiretório, folha ou tipo incompatível" do
      base = Path.join(System.tmp_dir!(), "wally-h4-cache-" <> WallyWest.Ids.new())
      cache_root = Path.join(base, "cache")
      victim_dir = Path.join(base, "outside-victim")
      victim_file = Path.join(victim_dir, "sentinel.txt")
      File.mkdir_p!(cache_root)
      File.mkdir_p!(victim_dir)
      File.write!(victim_file, "INTACT_SENTINEL")
      on_exit(fn -> File.rm_rf(base) end)

      Application.put_env(:wally_west, :cache_dir, cache_root)

      step = %{
        commands: ["true"],
        cache: %{
          key_files: ["package-lock.json"],
          paths: ["first_clean.txt", "node_modules"]
        }
      }

      seed = Path.join(base, "seed")
      File.mkdir_p!(Path.join(seed, "node_modules/pkg"))
      File.write!(Path.join(seed, "package-lock.json"), "lock-h4")
      File.write!(Path.join(seed, "first_clean.txt"), "SHOULD_NOT_BE_WRITTEN_ON_ABORT")
      File.write!(Path.join(seed, "node_modules/pkg/index.js"), "CACHED_PAYLOAD")

      assert :ok = WallyWest.Cache.save(step, seed, "pipe-h4", branch: "main")

      # 1. Symlink no diretório raiz do path cacheado (node_modules -> victim_dir)
      w1 = Path.join(base, "w1")
      File.mkdir_p!(w1)
      File.write!(Path.join(w1, "package-lock.json"), "lock-h4")
      File.ln_s!(victim_dir, Path.join(w1, "node_modules"))

      assert {:error, :symlink_escape} =
               WallyWest.Cache.restore(step, w1, "pipe-h4", branch: "main")

      refute File.exists?(Path.join(w1, "first_clean.txt"))
      refute File.exists?(Path.join(victim_dir, "pkg/index.js"))

      # 2. Symlink em subdiretório intermediário (node_modules/pkg -> victim_dir)
      w2 = Path.join(base, "w2")
      File.mkdir_p!(Path.join(w2, "node_modules"))
      File.write!(Path.join(w2, "package-lock.json"), "lock-h4")
      File.ln_s!(victim_dir, Path.join(w2, "node_modules/pkg"))

      assert {:error, :symlink_escape} =
               WallyWest.Cache.restore(step, w2, "pipe-h4", branch: "main")

      refute File.exists?(Path.join(w2, "first_clean.txt"))
      refute File.exists?(Path.join(victim_dir, "index.js"))

      # 3. Symlink no arquivo folha pré-existente (node_modules/pkg/index.js -> victim_file)
      w3 = Path.join(base, "w3")
      File.mkdir_p!(Path.join(w3, "node_modules/pkg"))
      File.write!(Path.join(w3, "package-lock.json"), "lock-h4")
      File.ln_s!(victim_file, Path.join(w3, "node_modules/pkg/index.js"))

      assert {:error, :symlink_escape} =
               WallyWest.Cache.restore(step, w3, "pipe-h4", branch: "main")

      refute File.exists?(Path.join(w3, "first_clean.txt"))
      assert File.read!(victim_file) == "INTACT_SENTINEL"

      # 4. Tipo incompatível (arquivo regular onde o cache espera diretório)
      w4 = Path.join(base, "w4")
      File.mkdir_p!(w4)
      File.write!(Path.join(w4, "package-lock.json"), "lock-h4")
      File.write!(Path.join(w4, "node_modules"), "regular-file-blocking-dir")

      assert {:error, :symlink_escape} =
               WallyWest.Cache.restore(step, w4, "pipe-h4", branch: "main")

      refute File.exists?(Path.join(w4, "first_clean.txt"))
      assert File.read!(Path.join(w4, "node_modules")) == "regular-file-blocking-dir"
    end

    test "hash_key elimina colisão por concatenação entre key_files adjacentes e pipeline_id" do
      base = Path.join(System.tmp_dir!(), "wally-h4-hash-" <> WallyWest.Ids.new())
      d1 = Path.join(base, "d1")
      d2 = Path.join(base, "d2")
      File.mkdir_p!(d1)
      File.mkdir_p!(d2)
      on_exit(fn -> File.rm_rf(base) end)

      File.write!(Path.join(d1, "a.lock"), "foo")
      File.write!(Path.join(d1, "b.lock"), "bar")

      File.write!(Path.join(d2, "a.lock"), "foobar")
      File.write!(Path.join(d2, "b.lock"), "")

      assert {:ok, h1} = WallyWest.Cache.key_digest(d1, ["a.lock", "b.lock"], "pipe-1")
      assert {:ok, h2} = WallyWest.Cache.key_digest(d2, ["a.lock", "b.lock"], "pipe-1")
      assert h1 != h2

      # Fronteira entre último arquivo e pipeline_id
      d3 = Path.join(base, "d3")
      d4 = Path.join(base, "d4")
      File.mkdir_p!(d3)
      File.mkdir_p!(d4)
      File.write!(Path.join(d3, "a.lock"), "abc")
      File.write!(Path.join(d4, "a.lock"), "ab")

      assert {:ok, h3} = WallyWest.Cache.key_digest(d3, ["a.lock"], "pipe")
      assert {:ok, h4} = WallyWest.Cache.key_digest(d4, ["a.lock"], "cpipe")
      assert h3 != h4
    end

    test "isola cache por branch com fallback read-only, bloqueia gravação em merge_request e não regrava em hit exato" do
      base = Path.join(System.tmp_dir!(), "wally-h4-branch-" <> WallyWest.Ids.new())
      cache_root = Path.join(base, "cache")
      File.mkdir_p!(cache_root)
      on_exit(fn -> File.rm_rf(base) end)

      Application.put_env(:wally_west, :cache_dir, cache_root)

      step = %{
        commands: ["true"],
        cache: %{key_files: ["lock.txt"], paths: ["deps"]}
      }

      # 1. Grava na main e valida fallback read-only em feat/x sem envenenar main
      w_main = Path.join(base, "w_main")
      File.mkdir_p!(Path.join(w_main, "deps"))
      File.write!(Path.join(w_main, "lock.txt"), "v1")
      File.write!(Path.join(w_main, "deps/lib.txt"), "CLEAN_FROM_MAIN")
      assert :ok = WallyWest.Cache.save(step, w_main, "pipe-br", branch: "main")

      w_feat = Path.join(base, "w_feat")
      File.mkdir_p!(w_feat)
      File.write!(Path.join(w_feat, "lock.txt"), "v1")

      assert {:hit_fallback, _} =
               WallyWest.Cache.restore(step, w_feat, "pipe-br", branch: "feat/x")

      assert File.read!(Path.join(w_feat, "deps/lib.txt")) == "CLEAN_FROM_MAIN"

      File.write!(Path.join(w_feat, "deps/lib.txt"), "FEAT_X_ONLY")
      assert :ok = WallyWest.Cache.save(step, w_feat, "pipe-br", branch: "feat/x")

      w_main_check = Path.join(base, "w_main_check")
      File.mkdir_p!(w_main_check)
      File.write!(Path.join(w_main_check, "lock.txt"), "v1")

      assert {:hit, _} =
               WallyWest.Cache.restore(step, w_main_check, "pipe-br", branch: "main")

      assert File.read!(Path.join(w_main_check, "deps/lib.txt")) == "CLEAN_FROM_MAIN"

      # 2. enforce_cap aplica LRU entre entradas de branches distintas
      Application.put_env(:wally_west, :cache_max_bytes, 30)
      w_cap = Path.join(base, "w_cap")
      File.mkdir_p!(Path.join(w_cap, "deps"))
      File.write!(Path.join(w_cap, "lock.txt"), "v2")
      File.write!(Path.join(w_cap, "deps/lib.txt"), "12345678901234567890")
      assert :ok = WallyWest.Cache.save(step, w_cap, "pipe-br", branch: "feat/new-cap")
      Application.delete_env(:wally_west, :cache_max_bytes)

      # 3. End-to-end Sandbox: MR nunca grava cache (nem em miss nem em fallback) e hit exato na main não regrava
      assert {:ok, pipeline} =
               WallyWest.create_pipeline(%{
                 "name" => "h4-e2e-cache",
                 "on" => %{"push" => ["main"], "merge_request" => ["*"]},
                 "steps" => [
                   %{
                     "key" => "build",
                     "name" => "Build",
                     "commands" => [
                       "printf 'lock-e2e' > lock.txt",
                       "if [ -f deps/state.txt ]; then echo STATE=$(cat deps/state.txt); echo MUTATED_AFTER_HIT > deps/state.txt; else mkdir -p deps; printf 'TRUSTED_MAIN_CACHE' > deps/state.txt; echo STATE=BUILT; fi"
                     ],
                     "cache" => %{"key_files" => ["lock.txt"], "paths" => ["deps"]},
                     "needs" => []
                   }
                 ]
               })

      # 3a. MR em cache frio (miss): roda, mas JAMAIS grava cache!
      sha_mr1 = "5555555555555555555555555555555555555555"

      mr_payload = %{
        "object_kind" => "merge_request",
        "project" => %{"id" => 42, "path_with_namespace" => "acme/app"},
        "object_attributes" => %{
          "action" => "open",
          "source_project_id" => 42,
          "target_project_id" => 42,
          "source_branch" => "feat/poison-attempt",
          "target_branch" => "main",
          "last_commit" => %{"id" => sha_mr1}
        }
      }

      assert {:ok, mr_t1} =
               WallyWest.ingest_webhook("gitlab", pipeline.id, mr_payload, %{
                 "x-gitlab-event" => "Merge Request Hook"
               })

      await_job_done(mr_t1.id)
      mr_j1 = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == mr_t1.id))
      assert mr_j1.status == "succeeded"
      refute mr_j1.log =~ "[cache] gravado"
      refute File.dir?(Path.join(cache_root, pipeline.id))

      # 3b. Push1 na main: miss no início (lock.txt criado pelo comando), grava TRUSTED_MAIN_CACHE no fim!
      push_main_1 = %{
        "object_kind" => "push",
        "ref" => "refs/heads/main",
        "checkout_sha" => "6666666666666666666666666666666666666666",
        "after" => "6666666666666666666666666666666666666666",
        "project" => %{"id" => 42, "path_with_namespace" => "acme/app"}
      }

      # Como begin_cache roda antes de commands, para testar restore+hit no Sandbox usamos step com workdir pré-populado
      pre_dir = Path.join(base, "pre_push_check")
      File.mkdir_p!(pre_dir)
      File.write!(Path.join(pre_dir, "lock.txt"), "lock-e2e")

      assert {:ok, p_trig} =
               WallyWest.ingest_webhook("gitlab", pipeline.id, push_main_1, %{
                 "x-gitlab-event" => "Push Hook"
               })

      await_job_done(p_trig.id)

      # Agora simulamos step com checkout (seed_lock) na main: 1o push grava, 2o push dá hit exato e NÃO regrava!
      seed_runner = fn plan ->
        File.mkdir_p!(plan.workdir)
        File.write!(Path.join(plan.workdir, "lock.txt"), "lock-seeded")
        :ok
      end

      seeded_step = %{
        commands: [
          "if [ -f deps/val.txt ]; then echo GOT=$(cat deps/val.txt); printf 'OVERWRITE_ATTEMPT' > deps/val.txt; else mkdir -p deps; printf 'ORIGINAL_MAIN' > deps/val.txt; echo GOT=MISS; fi"
        ],
        timeout_seconds: 15,
        pipeline_id: pipeline.id,
        branch: "main",
        event: "push",
        cache: %{key_files: ["lock.txt"], paths: ["deps"]},
        source: %{provider: "gitlab", repo: "acme/app", revision: "abc123def456"}
      }

      gl_env = %{
        "WALLY_GITLAB_URL" => "http://192.168.10.20",
        "WALLY_GITLAB_TOKEN" => "glpat-h4-token"
      }

      run1 = WallyWest.Sandbox.run(seeded_step, runner: seed_runner, env: gl_env)
      assert run1.status == "succeeded"
      assert run1.log =~ "[cache] miss"
      assert run1.log =~ "[cache] gravado"
      assert run1.log =~ "GOT=MISS"

      # 2o push na mesma branch main: hit exato -> NÃO regrava OVERWRITE_ATTEMPT!
      run2 = WallyWest.Sandbox.run(seeded_step, runner: seed_runner, env: gl_env)
      assert run2.status == "succeeded"
      assert run2.log =~ "[cache] hit"
      assert run2.log =~ "GOT=ORIGINAL_MAIN"
      refute run2.log =~ "[cache] gravado"

      # 3o run na main confirma que ORIGINAL_MAIN permaneceu intacto (não foi sobrescrito no hit anterior!)
      run3 = WallyWest.Sandbox.run(seeded_step, runner: seed_runner, env: gl_env)
      assert run3.status == "succeeded"
      assert run3.log =~ "GOT=ORIGINAL_MAIN"

      # MR com cache frio mas lockfile presente no checkout ({:miss, :absent_entry}) também JAMAIS grava!
      mr_cold_step = %{
        seeded_step
        | pipeline_id: "pipe-mr-cold",
          branch: "feat/mr-cold",
          event: "merge_request"
      }

      run_mr_cold = WallyWest.Sandbox.run(mr_cold_step, runner: seed_runner, env: gl_env)
      assert run_mr_cold.status == "succeeded"
      assert run_mr_cold.log =~ "[cache] miss"
      refute run_mr_cold.log =~ "[cache] gravado"
      refute File.dir?(Path.join(cache_root, "pipe-mr-cold"))

      # MR com fallback hit da main lê ORIGINAL_MAIN e NÃO grava na branch do MR!
      mr_step = %{seeded_step | branch: "feat/mr-reader", event: "merge_request"}
      run_mr = WallyWest.Sandbox.run(mr_step, runner: seed_runner, env: gl_env)
      assert run_mr.status == "succeeded"
      assert run_mr.log =~ "[cache] hit"
      assert run_mr.log =~ "GOT=ORIGINAL_MAIN"
      refute run_mr.log =~ "[cache] gravado"
    end
  end

  defp await_job_done(trigger_id, attempts \\ 120) do
    job = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == trigger_id))

    cond do
      is_map(job) and job.status in ["succeeded", "failed", "cancelled"] ->
        :ok

      attempts <= 0 ->
        flunk("job do trigger #{trigger_id} não terminou")

      true ->
        Process.sleep(25)
        await_job_done(trigger_id, attempts - 1)
    end
  end

  defp detect_non_loopback_ipv4 do
    {:ok, ifs} = :inet.getifaddrs()

    Enum.find_value(ifs, {127, 0, 0, 1}, fn {_name, opts} ->
      Enum.find_value(opts, fn
        {:addr, {a, b, c, d}} when a not in [0, 127] -> {a, b, c, d}
        _ -> nil
      end)
    end)
  end

  defp raw_proxy_connect(proxy, host, port, token) do
    {:ok, sock} =
      :gen_tcp.connect(
        proxy.listen_ip,
        proxy.port,
        [:binary, active: false, packet: :raw],
        1_000
      )

    auth = "Proxy-Authorization: Basic #{Base.encode64("wally:" <> token)}\r\n"
    req = "CONNECT #{host}:#{port} HTTP/1.1\r\nHost: #{host}:#{port}\r\n#{auth}\r\n"
    :ok = :gen_tcp.send(sock, req)
    {sock, read_http_head(sock, "")}
  end

  defp read_http_head(sock, acc) do
    if String.contains?(acc, "\r\n\r\n") do
      acc
    else
      case :gen_tcp.recv(sock, 0, 2_000) do
        {:ok, chunk} -> read_http_head(sock, acc <> chunk)
        {:error, _} -> acc
      end
    end
  end

  defp build_tls_client_hello(sni) do
    host_bytes = sni
    host_len = byte_size(host_bytes)
    sni_list = <<0x00, host_len::16, host_bytes::binary>>
    sni_ext_data = <<byte_size(sni_list)::16, sni_list::binary>>
    exts = <<0x0000::16, byte_size(sni_ext_data)::16, sni_ext_data::binary>>
    random = :binary.copy(<<0x42>>, 32)

    ch_body =
      <<0x03, 0x03, random::binary, 0x00, 0x0002::16, 0x13, 0x01, 0x01, 0x00, byte_size(exts)::16,
        exts::binary>>

    hs = <<0x01, byte_size(ch_body)::24, ch_body::binary>>
    <<0x16, 0x03, 0x01, byte_size(hs)::16, hs::binary>>
  end

  defp accept_backend_loop(listen, parent) do
    case :gen_tcp.accept(listen, 5_000) do
      {:ok, sock} ->
        spawn(fn ->
          case :gen_tcp.recv(sock, 0, 1_000) do
            {:ok, bytes} when bytes != <<>> -> send(parent, {:backend_bytes, bytes})
            _ -> :ok
          end

          :gen_tcp.close(sock)
        end)

        accept_backend_loop(listen, parent)

      _ ->
        :ok
    end
  end

  defp echo_hold_loop(listen) do
    case :gen_tcp.accept(listen, 5_000) do
      {:ok, sock} ->
        spawn(fn -> echo_conn_loop(sock) end)
        echo_hold_loop(listen)

      _ ->
        :ok
    end
  end

  defp echo_conn_loop(sock) do
    case :gen_tcp.recv(sock, 0, 5_000) do
      {:ok, data} ->
        case :gen_tcp.send(sock, data) do
          :ok -> echo_conn_loop(sock)
          _ -> :gen_tcp.close(sock)
        end

      _ ->
        :gen_tcp.close(sock)
    end
  end

  defp drain_until_closed(sock, total) do
    case :gen_tcp.recv(sock, 0, 1_500) do
      {:ok, chunk} -> drain_until_closed(sock, total + byte_size(chunk))
      {:error, :closed} -> total
      {:error, _} -> total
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
