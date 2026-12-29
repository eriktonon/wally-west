defmodule WallyWest.EgressG01Test do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias WallyWest.EgressProxy

  @opts WallyWest.Router.init([])
  @env_keys [:oci_runtime, :egress_bind_plan, :egress_allowlist, :egress_resolver, :egress_token]

  setup do
    previous = Map.new(@env_keys, fn key -> {key, Application.get_env(:wally_west, key)} end)

    on_exit(fn ->
      Enum.each(previous, fn {key, value} ->
        if is_nil(value) do
          Application.delete_env(:wally_west, key)
        else
          Application.put_env(:wally_west, key, value)
        end
      end)
    end)

    :ok
  end

  test "network ausente ou none não entra no step e preserva o hash" do
    plain = pipeline(%{})
    none = pipeline(%{"network" => "none"})
    spaced = pipeline(%{"network" => " none "})

    assert {:ok, a} = WallyWest.Contract.parse_pipeline(plain)
    assert {:ok, b} = WallyWest.Contract.parse_pipeline(none)
    assert {:ok, c} = WallyWest.Contract.parse_pipeline(spaced)

    assert a.steps == b.steps
    assert a.steps == c.steps
    refute Map.has_key?(hd(a.steps), :network)
    assert WallyWest.Contract.definition_hash(a) == WallyWest.Contract.definition_hash(b)
  end

  test "network desconhecida e egress sem image respondem 422" do
    unknown =
      json_conn(:post, "/api/v1/pipelines", pipeline(%{"network" => "bridge"}))
      |> WallyWest.Router.call(@opts)

    assert unknown.status == 422
    assert Jason.decode!(unknown.resp_body)["error"] == "INVALID_NETWORK"

    missing_image =
      json_conn(:post, "/api/v1/pipelines", pipeline(%{"network" => "egress"}))
      |> WallyWest.Router.call(@opts)

    assert missing_image.status == 422
    assert Jason.decode!(missing_image.resp_body)["error"] == "NETWORK_REQUIRES_IMAGE"

    direct =
      WallyWest.Sandbox.run(%{
        commands: ["echo no"],
        timeout_seconds: 10,
        network: "egress"
      })

    assert direct.status == "failed"
    assert direct.error == "NETWORK_REQUIRES_IMAGE"
  end

  test "egress com image persiste e muda o hash" do
    base = pipeline(%{})

    egress =
      pipeline(%{"image" => "alpine:3.21", "network" => " egress "})

    assert {:ok, plain} = WallyWest.Contract.parse_pipeline(base)
    assert {:ok, opened} = WallyWest.Contract.parse_pipeline(egress)
    assert hd(opened.steps).network == "egress"
    assert hd(opened.steps).image == "alpine:3.21"

    assert WallyWest.Contract.definition_hash(plain) !=
             WallyWest.Contract.definition_hash(opened)
  end

  test "guia e OpenAPI publicam network egress" do
    guide = File.read!("docs/03-guia-de-steps-e-dag/01-criando-pipeline-e-step-shell.md")
    assert guide =~ "WALLY_EGRESS_ALLOWLIST"
    assert guide =~ "HTTPS_PROXY"
    assert guide =~ "nftables"
    assert guide =~ "evilnpmjs.org"

    spec = WallyWest.openapi_spec()

    assert get_in(spec, [
             "components",
             "schemas",
             "PipelineStep",
             "properties",
             "network",
             "enum"
           ]) == ["none", "egress"]
  end

  test "parse da allowlist é exato, sem esquema e sem sufixo solto" do
    assert EgressProxy.parse_allowlist(" GitHub.com, http://github.com, *, registry.npmjs.org ") ==
             ["github.com", "registry.npmjs.org"]

    assert {:deny, :host_not_allowlisted} =
             EgressProxy.decide("evilnpmjs.org", ["npmjs.org"], fn _ -> flunk("resolve") end)

    assert {:deny, :host_not_allowlisted} =
             EgressProxy.decide("registry.npmjs.org", ["npmjs.org"], fn _ -> flunk("resolve") end)

    assert {:allow, {1, 2, 3, 4}} =
             EgressProxy.decide("GitHub.com", ["github.com"], fn _ -> {:ok, [{1, 2, 3, 4}]} end)

    assert {:deny, :private_destination} =
             EgressProxy.decide("meta.example", ["meta.example"], fn _ ->
               {:ok, [{169, 254, 169, 254}]}
             end)

    assert {:allow, {169, 254, 169, 254}} =
             EgressProxy.decide("meta.example", ["meta.example", "169.254.169.254"], fn _ ->
               {:ok, [{169, 254, 169, 254}]}
             end)

    assert EgressProxy.private_or_metadata?({10, 0, 0, 1})
    assert EgressProxy.private_or_metadata?({127, 0, 0, 1})
    refute EgressProxy.private_or_metadata?({1, 2, 3, 4})
  end

  test "CONNECT da allowlist entrega bytes no servidor local" do
    server = echo_server(3_000)
    parent = self()

    resolver = fn
      "allowed.test" ->
        send(parent, {:resolved, "allowed.test"})
        {:ok, [{127, 0, 0, 1}]}

      _ ->
        {:error, :nxdomain}
    end

    with_proxy(
      [
        allowlist: ["allowed.test:#{server.port}", "127.0.0.1:#{server.port}"],
        resolver: resolver
      ],
      fn proxy ->
        {sock, status} = connect_proxy(proxy, "allowed.test", server.port, proxy.token)
        assert status =~ "200"
        assert :ok = :gen_tcp.send(sock, "ping")
        assert_receive {:hit, "ping"}, 2_000
        assert {:ok, "pong"} = :gen_tcp.recv(sock, 4, 2_000)
        :gen_tcp.close(sock)
      end
    )
  end

  test "CONNECT para host fora da lista, sufixo solto e sem token é recusado" do
    server = echo_server(800)
    parent = self()

    resolver = fn host ->
      send(parent, {:resolved, host})
      {:ok, [{127, 0, 0, 1}]}
    end

    with_proxy(
      [allowlist: ["npmjs.org:#{server.port}", "127.0.0.1:#{server.port}"], resolver: resolver],
      fn proxy ->
        {_sock, outside} = connect_proxy(proxy, "evil.example", server.port, proxy.token)
        assert outside =~ "403"

        {_sock, suffix} = connect_proxy(proxy, "evilnpmjs.org", server.port, proxy.token)
        assert suffix =~ "403"

        {_sock, child} = connect_proxy(proxy, "registry.npmjs.org", server.port, proxy.token)
        assert child =~ "403"

        {_sock, anon} = connect_proxy(proxy, "npmjs.org", server.port, nil)
        assert anon =~ "407"

        {_sock, wrong} = connect_proxy(proxy, "npmjs.org", server.port, "not-the-step-token")
        assert wrong =~ "407"

        refute_receive {:hit, _}, 200
        refute_received {:resolved, "evilnpmjs.org"}
        refute_received {:resolved, "registry.npmjs.org"}
      end
    )
  end

  test "IP literal fora da allowlist não conecta e IP listado conecta" do
    denied = echo_server(800)

    with_proxy([allowlist: ["allowed.test"]], fn proxy ->
      {_sock, status} = connect_proxy(proxy, "127.0.0.1", denied.port, proxy.token)
      assert status =~ "403"
      refute_receive {:hit, _}, 200
    end)

    allowed = echo_server(3_000)

    with_proxy([allowlist: ["127.0.0.1:#{allowed.port}"]], fn proxy ->
      {sock, status} = connect_proxy(proxy, "127.0.0.1", allowed.port, proxy.token)
      assert status =~ "200"
      assert :ok = :gen_tcp.send(sock, "ping")
      assert_receive {:hit, "ping"}, 2_000
      :gen_tcp.close(sock)
    end)
  end

  test "nome que resolve para loopback sem o IP na lista é recusado" do
    server = echo_server(800)

    resolver = fn "internal.test" -> {:ok, [{127, 0, 0, 1}]} end

    with_proxy([allowlist: ["internal.test:#{server.port}"], resolver: resolver], fn proxy ->
      {_sock, status} = connect_proxy(proxy, "internal.test", server.port, proxy.token)
      assert status =~ "403"
      refute_receive {:hit, _}, 200
    end)
  end

  test "allowlist vazia e bind 0.0.0.0 falham fechados" do
    with_proxy([allowlist: []], fn proxy ->
      {_sock, status} = connect_proxy(proxy, "github.com", 443, proxy.token)
      assert status =~ "403"
    end)

    assert {:error, :egress_bind_unavailable} = EgressProxy.start(ip: {0, 0, 0, 0})

    Application.put_env(:wally_west, :egress_bind_plan, %{
      listen_ip: {0, 0, 0, 0},
      advertise_host: "0.0.0.0",
      network_args: []
    })

    assert {:error, :egress_bind_unavailable} = EgressProxy.bind_plan("/usr/bin/docker")
    Application.delete_env(:wally_west, :egress_bind_plan)

    runtime = System.find_executable("docker") || System.find_executable("podman") || "docker"

    case EgressProxy.bind_plan(runtime) do
      {:ok, plan} ->
        refute plan.listen_ip == {0, 0, 0, 0}
        refute plan.advertise_host in ["0.0.0.0", "::"]

      {:error, :egress_bind_unavailable} ->
        assert true
    end
  end

  test "modo none mantém --network=none e egress não põe o token no argv nem no log" do
    dir = Path.join(System.tmp_dir!(), "wally-g01-" <> WallyWest.Ids.new())
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    runtime = write_fake_runtime!(dir)

    Application.put_env(:wally_west, :oci_runtime, runtime)

    none =
      WallyWest.Sandbox.run(%{
        commands: ["echo wally-none"],
        image: "alpine:3.21",
        timeout_seconds: 10,
        network: "none"
      })

    assert none.status == "succeeded"
    argv = File.read!(Path.join(dir, "argv.txt"))
    assert argv =~ "--network=none"
    refute argv =~ "--env-file"
    assert none.log =~ "network=none"

    File.rm(Path.join(dir, "argv.txt"))

    Application.put_env(:wally_west, :egress_allowlist, "example.test")

    Application.put_env(:wally_west, :egress_bind_plan, %{
      listen_ip: {127, 0, 0, 1},
      advertise_host: "127.0.0.1",
      network_args: ["--network=slirp4netns:allow_host_loopback=true"]
    })

    rejected_loopback =
      WallyWest.Sandbox.run(%{
        commands: ["echo must-not-run"],
        image: "alpine:3.21",
        timeout_seconds: 10,
        network: "egress"
      })

    assert rejected_loopback.status == "failed"
    assert rejected_loopback.error == "EGRESS_BIND_UNAVAILABLE"

    Application.put_env(:wally_west, :egress_bind_plan, %{
      listen_ip: {127, 0, 0, 1},
      advertise_host: "127.0.0.1",
      network_args: ["--network=wally-egress-testinternal"]
    })

    opened =
      WallyWest.Sandbox.run(%{
        commands: ["printf '%s' \"$HTTPS_PROXY\""],
        image: "alpine:3.21",
        timeout_seconds: 10,
        network: "egress"
      })

    assert opened.status == "succeeded"
    env = File.read!(Path.join(dir, "env.txt"))
    [_, token] = Regex.run(~r/wally:([^@]+)@/, env)
    assert byte_size(token) >= 16
    refute opened.log =~ token
    assert opened.log =~ "http://wally:[redacted]@"
    assert opened.log =~ "network=egress"
    egress_argv = File.read!(Path.join(dir, "argv.txt"))
    refute egress_argv =~ token
    refute egress_argv =~ "--network=none"
    assert egress_argv =~ "--env-file"
    assert egress_argv =~ "--network=wally-egress-testinternal"

    File.rm(Path.join(dir, "argv.txt"))
    Application.put_env(:wally_west, :egress_allowlist, "")

    empty =
      WallyWest.Sandbox.run(%{
        commands: ["echo nao-roda"],
        image: "alpine:3.21",
        timeout_seconds: 10,
        network: "egress"
      })

    assert empty.status == "failed"
    assert empty.error == "EGRESS_ALLOWLIST_EMPTY"
    refute File.exists?(Path.join(dir, "argv.txt"))
    refute empty.log =~ "nao-roda"
  end

  @tag timeout: 120_000
  test "step egress com imagem local prova o proxy ou registra ausencia" do
    case curl_image() do
      {:skip, reason} ->
        IO.puts("\n[g01-oci] #{reason}")
        assert reason =~ "proxy puro"

      {:run, runtime, image} ->
        prove_oci(runtime, image)
    end
  end

  defp prove_oci(_runtime, image) do
    server = echo_server(60_000)
    token = EgressProxy.new_token()
    Application.put_env(:wally_west, :egress_token, token)

    Application.put_env(
      :wally_west,
      :egress_allowlist,
      "allowed.test:#{server.port},127.0.0.1:#{server.port}"
    )

    Application.put_env(:wally_west, :egress_resolver, fn
      "allowed.test" -> {:ok, [{127, 0, 0, 1}]}
      host -> EgressProxy.resolve_host(host)
    end)

    result =
      WallyWest.Sandbox.run(%{
        commands: [
          """
          curl -sS --max-time 12 -o /dev/null https://example.com
          echo EXAMPLE_EXIT:$?
          curl -sS --max-time 12 -o /dev/null https://allowed.test:#{server.port}/
          echo ALLOW_EXIT:$?
          """
        ],
        image: image,
        timeout_seconds: 40,
        network: "egress",
        source: nil
      })

    refute result.log =~ token

    assert result.log =~ "EXAMPLE_EXIT:"
    [_, example_code] = Regex.run(~r/EXAMPLE_EXIT:(\d+)/, result.log)
    assert example_code != "0"
    assert_receive {:hit, data} when is_binary(data) and data != "", 5_000
  end

  defp curl_image do
    runtime = System.find_executable("docker") || System.find_executable("podman")

    cond do
      is_nil(runtime) ->
        {:skip, "sem runtime OCI no host do teste; prova fica no proxy puro"}

      true ->
        case find_curl_image(runtime) do
          nil ->
            {:skip,
             "runtime #{Path.basename(runtime)} sem imagem local com curl; prova fica no proxy puro"}

          image ->
            {:run, runtime, image}
        end
    end
  end

  defp find_curl_image(runtime) do
    [
      "alpine:3.21",
      "alpine:3.21.3",
      "alpine:latest",
      "archlinux:latest",
      "rust:bookworm",
      "wally-west:local",
      "node:22-alpine"
    ]
    |> Enum.find(&image_has_curl?(runtime, &1))
  end

  defp image_has_curl?(runtime, image) do
    case System.cmd(runtime, ["image", "inspect", image], stderr_to_stdout: true) do
      {_, 0} ->
        case System.cmd(
               runtime,
               [
                 "run",
                 "--rm",
                 "--network=none",
                 "--entrypoint",
                 "sh",
                 image,
                 "-c",
                 "command -v curl"
               ],
               stderr_to_stdout: true
             ) do
          {_, 0} -> true
          _ -> false
        end

      _ ->
        false
    end
  rescue
    _ -> false
  end

  defp pipeline(step_extra) do
    %{
      "name" => "g01-network",
      "steps" => [
        Map.merge(
          %{"key" => "build", "name" => "Build", "commands" => ["echo ok"]},
          step_extra
        )
      ]
    }
  end

  defp json_conn(method, path, body) do
    conn(method, path, Jason.encode!(body))
    |> put_req_header("content-type", "application/json")
  end

  defp with_proxy(opts, fun) do
    assert {:ok, proxy} = EgressProxy.start(opts)

    try do
      fun.(proxy)
    after
      EgressProxy.stop(proxy)
    end
  end

  defp echo_server(timeout_ms) do
    {:ok, listen} =
      :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, reuseaddr: true])

    {:ok, port} = :inet.port(listen)
    parent = self()

    spawn(fn ->
      case :gen_tcp.accept(listen, timeout_ms) do
        {:ok, sock} ->
          case :gen_tcp.recv(sock, 0, 2_000) do
            {:ok, data} ->
              send(parent, {:hit, data})
              _ = :gen_tcp.send(sock, "pong")

            _ ->
              :ok
          end

          _ = :gen_tcp.close(sock)

        _ ->
          :ok
      end

      _ = :gen_tcp.close(listen)
    end)

    %{port: port}
  end

  defp connect_proxy(proxy, host, port, token) do
    sock = connect_sock(proxy, 30)

    auth =
      if is_binary(token) do
        "Proxy-Authorization: Basic #{Base.encode64("wally:" <> token)}\r\n"
      else
        ""
      end

    request = "CONNECT #{host}:#{port} HTTP/1.1\r\nHost: #{host}:#{port}\r\n#{auth}\r\n"
    :ok = :gen_tcp.send(sock, request)
    raw = read_status(sock, "")
    {sock, raw}
  end

  defp connect_sock(_proxy, 0), do: flunk("proxy não aceitou conexão")

  defp connect_sock(proxy, attempts) do
    case :gen_tcp.connect(
           proxy.listen_ip,
           proxy.port,
           [:binary, active: false, packet: :raw],
           500
         ) do
      {:ok, sock} ->
        sock

      {:error, _} ->
        Process.sleep(20)
        connect_sock(proxy, attempts - 1)
    end
  end

  defp read_status(sock, acc) do
    if String.contains?(acc, "\r\n\r\n") do
      acc
    else
      {:ok, data} = :gen_tcp.recv(sock, 0, 2_000)
      read_status(sock, acc <> data)
    end
  end

  defp write_fake_runtime!(dir) do
    path = Path.join(dir, "podman")
    argv = Path.join(dir, "argv.txt")
    env_copy = Path.join(dir, "env.txt")

    File.write!(path, """
    #!/bin/sh
    set -eu
    if [ "$1" = "stop" ] || [ "$1" = "rm" ]; then
      exit 0
    fi
    printf '%s\\n' "$*" > "#{argv}"
    ENV_FILE=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --env-file)
          ENV_FILE="$2"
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
    if [ -n "$ENV_FILE" ]; then
      cp "$ENV_FILE" "#{env_copy}"
      set -a
      # shellcheck disable=SC1090
      . "$ENV_FILE"
      set +a
    fi
    sh -c "$CMD"
    """)

    File.chmod!(path, 0o755)
    path
  end
end
