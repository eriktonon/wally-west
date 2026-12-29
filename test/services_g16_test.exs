defmodule WallyWest.ServicesG16Test do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias WallyWest.Router

  @opts Router.init([])

  setup do
    previous = Application.get_env(:wally_west, :oci_runtime)
    Application.delete_env(:wally_west, :sandbox_fun)
    System.delete_env("WALLY_STEP_USER")
    System.delete_env("WALLY_ADMIN_TOKEN")
    WallyWest.Queue.reset()
    WallyWest.Integrations.reset()

    on_exit(fn ->
      restore_runtime(previous)
      Application.delete_env(:wally_west, :sandbox_fun)
      System.delete_env("WALLY_STEP_USER")
      WallyWest.Integrations.reset()
      WallyWest.Queue.reset()
    end)

    :ok
  end

  test "step sem services continua parseando e o hash não muda" do
    plain = pipeline(%{"image" => "alpine:3.21"})
    empty = pipeline(%{"image" => "alpine:3.21", "services" => []})

    assert {:ok, a} = WallyWest.Contract.parse_pipeline(plain)
    assert {:ok, b} = WallyWest.Contract.parse_pipeline(empty)
    refute Map.has_key?(hd(a.steps), :services)
    refute Map.has_key?(hd(b.steps), :services)
    assert WallyWest.Contract.definition_hash(a) == WallyWest.Contract.definition_hash(b)
  end

  test "contrato recusa alias inválido, alias repetido, teto 4 e services sem image" do
    bad_alias =
      json_conn(
        :post,
        "/api/v1/pipelines",
        pipeline(%{
          "image" => "alpine:3.21",
          "services" => [%{"image" => "postgres:16-alpine", "alias" => "DB"}]
        })
      )
      |> Router.call(@opts)

    assert bad_alias.status == 422
    assert Jason.decode!(bad_alias.resp_body)["error"] == "INVALID_SERVICE_ALIAS"

    missing_image =
      json_conn(
        :post,
        "/api/v1/pipelines",
        pipeline(%{"services" => [%{"image" => "postgres:16-alpine", "alias" => "db"}]})
      )
      |> Router.call(@opts)

    assert missing_image.status == 422
    assert Jason.decode!(missing_image.resp_body)["error"] == "SERVICES_REQUIRE_IMAGE"

    dup =
      json_conn(
        :post,
        "/api/v1/pipelines",
        pipeline(%{
          "image" => "alpine:3.21",
          "services" => [
            %{"image" => "postgres:16-alpine", "alias" => "db"},
            %{"image" => "postgres:16-alpine", "alias" => "db"}
          ]
        })
      )
      |> Router.call(@opts)

    assert dup.status == 422
    assert Jason.decode!(dup.resp_body)["error"] == "DUPLICATE_SERVICE_ALIAS"

    too_many =
      json_conn(
        :post,
        "/api/v1/pipelines",
        pipeline(%{
          "image" => "alpine:3.21",
          "services" =>
            Enum.map(1..5, fn i ->
              %{"image" => "postgres:16-alpine", "alias" => "db#{i}"}
            end)
        })
      )
      |> Router.call(@opts)

    assert too_many.status == 422
    assert Jason.decode!(too_many.resp_body)["error"] == "TOO_MANY_SERVICES"
  end

  test "services válido persiste, muda o hash e o OpenAPI publica o campo" do
    plain = pipeline(%{"image" => "alpine:3.21"})

    with_svc =
      pipeline(%{
        "image" => "alpine:3.21",
        "services" => [%{"image" => "postgres:16-alpine", "alias" => "db"}]
      })

    assert {:ok, a} = WallyWest.Contract.parse_pipeline(plain)
    assert {:ok, b} = WallyWest.Contract.parse_pipeline(with_svc)
    assert hd(b.steps).services == [%{alias: "db", image: "postgres:16-alpine"}]
    assert WallyWest.Contract.definition_hash(a) != WallyWest.Contract.definition_hash(b)

    spec = WallyWest.openapi_spec()
    services = get_in(spec, ["components", "schemas", "PipelineStep", "properties", "services"])
    assert services["maxItems"] == 4

    assert get_in(spec, ["components", "schemas", "StepService", "properties", "alias", "pattern"]) ==
             "^[a-z][a-z0-9-]{0,31}$"

    guide = File.read!("docs/03-guia-de-steps-e-dag/10-services-de-step.md")
    assert guide =~ "wally-svc-"
    assert guide =~ "postgres:16-alpine"
    assert guide =~ "--internal"
  end

  test "runtime falso: step sem services segue --network=none" do
    dir = tmp_dir()
    runtime = write_fake_runtime!(dir)
    Application.put_env(:wally_west, :oci_runtime, runtime)

    none =
      WallyWest.Sandbox.run(%{
        commands: ["echo g16-none"],
        image: "alpine:3.21",
        timeout_seconds: 10
      })

    assert none.status == "succeeded"
    log = File.read!(Path.join(dir, "ops.log"))
    assert log =~ "--network=none"
    refute log =~ "network create"
    refute log =~ "wally-svc-"
  end

  test "runtime falso: service sobe, alias entra na rede, cleanup remove container e rede" do
    dir = tmp_dir()
    runtime = write_fake_runtime!(dir)
    Application.put_env(:wally_west, :oci_runtime, runtime)

    {:ok, _} = WallyWest.put_secret("G16_STEP_SECRET", "nao-vai-para-o-service")

    result =
      WallyWest.Sandbox.run(%{
        commands: ["echo g16-alias"],
        image: "alpine:3.21",
        timeout_seconds: 10,
        services: [%{alias: "db", image: "postgres:16-alpine"}]
      })

    assert result.status == "succeeded"
    log = File.read!(Path.join(dir, "ops.log"))
    assert log =~ "network create --internal wally-svc-"
    assert log =~ "--network-alias db"
    assert log =~ "postgres:16-alpine"
    refute log =~ ~r/(^|\s)-p(\s|$)/
    refute log =~ "--publish"
    refute log =~ "nao-vai-para-o-service"
    assert log =~ ~r/--network=wally-svc-[a-z0-9]+/
    refute log =~ "--network=none"
    assert log =~ "network rm wally-svc-"
    assert log =~ ~r/rm wally-svc-[a-z0-9]+-db/

    svc_block = service_run_block(log)
    refute svc_block =~ "G16_STEP_SECRET"
    refute svc_block =~ "nao-vai-para-o-service"
    refute svc_block =~ "--env-file"
  end

  test "runtime falso: falha do step ainda remove service e rede" do
    dir = tmp_dir()
    runtime = write_fake_runtime!(dir)
    Application.put_env(:wally_west, :oci_runtime, runtime)

    result =
      WallyWest.Sandbox.run(%{
        commands: ["exit 7"],
        image: "alpine:3.21",
        timeout_seconds: 10,
        services: [%{alias: "db", image: "postgres:16-alpine"}]
      })

    assert result.status == "failed"
    log = File.read!(Path.join(dir, "ops.log"))
    assert log =~ "network rm wally-svc-"
    assert log =~ ~r/rm wally-svc-[a-z0-9]+-db/
  end

  test "sweep do boot tenta apagar rede órfã wally-svc-" do
    dir = tmp_dir()
    runtime = write_fake_runtime!(dir)
    Application.put_env(:wally_west, :oci_runtime, runtime)
    File.write!(Path.join(dir, "orphan_net"), "wally-svc-orphanboot\n")

    assert :ok = WallyWest.StepServices.sweep()
    log = File.read!(Path.join(dir, "ops.log"))
    assert log =~ "network ls"
    assert log =~ "network rm wally-svc-orphanboot"
  end

  @tag timeout: 120_000
  test "ciclo de vida real ou runtime falso quando não há engine/imagem local" do
    case real_oci() do
      {:skip, reason} ->
        IO.puts("\n[g16-oci] #{reason}")
        dir = tmp_dir()
        runtime = write_fake_runtime!(dir)
        Application.put_env(:wally_west, :oci_runtime, runtime)

        result =
          WallyWest.Sandbox.run(%{
            commands: ["echo g16-fallback"],
            image: "alpine:3.21",
            timeout_seconds: 10,
            services: [%{alias: "db", image: "postgres:16-alpine"}]
          })

        assert result.status == "succeeded"
        log = File.read!(Path.join(dir, "ops.log"))
        assert log =~ "--network-alias db"
        assert log =~ "network rm wally-svc-"

      {:run, runtime, step_image, svc_image} ->
        prove_real(runtime, step_image, svc_image)
    end
  end

  defp prove_real(runtime, step_image, svc_image) do
    Application.delete_env(:wally_west, :oci_runtime)

    result =
      WallyWest.Sandbox.run(%{
        commands: [
          "ping -c 1 -W 3 db && echo ALIAS_OK",
          "wget -T 3 -q -O- http://1.1.1.1 && echo LEAK || echo NO_INET"
        ],
        image: step_image,
        timeout_seconds: 40,
        services: [
          %{
            alias: "db",
            image: svc_image,
            env: %{"POSTGRES_HOST_AUTH_METHOD" => "trust"}
          }
        ]
      })

    assert result.log =~ "ALIAS_OK"
    assert result.log =~ "NO_INET"
    refute result.log =~ "LEAK"

    leftover_nets =
      case System.cmd(runtime, ["network", "ls", "--format", "{{.Name}}"], stderr_to_stdout: true) do
        {out, 0} ->
          out
          |> String.split("\n", trim: true)
          |> Enum.filter(&String.starts_with?(&1, "wally-svc-"))

        _ ->
          ["inspect-failed"]
      end

    leftover_ctn =
      case System.cmd(runtime, ["ps", "-a", "--format", "{{.Names}}"], stderr_to_stdout: true) do
        {out, 0} ->
          out
          |> String.split("\n", trim: true)
          |> Enum.filter(&String.starts_with?(&1, "wally-svc-"))

        _ ->
          ["inspect-failed"]
      end

    assert leftover_nets == []
    assert leftover_ctn == []
  end

  defp real_oci do
    runtime = System.find_executable("docker") || System.find_executable("podman")

    cond do
      is_nil(runtime) ->
        {:skip, "sem runtime OCI no host do teste; ciclo de vida coberto pelo runtime falso"}

      not image_present?(runtime, "alpine:3.21") ->
        {:skip, "imagem alpine:3.21 ausente; ciclo de vida coberto pelo runtime falso"}

      not image_present?(runtime, "postgres:16-alpine") ->
        {:skip, "imagem postgres:16-alpine ausente; ciclo de vida coberto pelo runtime falso"}

      not engine_works?(runtime) ->
        {:skip, "runtime OCI sem permissão; ciclo de vida coberto pelo runtime falso"}

      true ->
        {:run, runtime, "alpine:3.21", "postgres:16-alpine"}
    end
  end

  defp image_present?(runtime, image) do
    case System.cmd(runtime, ["image", "inspect", image], stderr_to_stdout: true) do
      {_, 0} -> true
      _ -> false
    end
  rescue
    _ -> false
  end

  defp engine_works?(runtime) do
    case System.cmd(runtime, ["network", "ls"], stderr_to_stdout: true) do
      {_, 0} -> true
      _ -> false
    end
  rescue
    _ -> false
  end

  defp pipeline(step_extra) do
    %{
      "name" => "g16-services",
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

  defp tmp_dir do
    dir = Path.join(System.tmp_dir!(), "wally-g16-" <> WallyWest.Ids.new())
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    dir
  end

  defp restore_runtime(nil), do: Application.delete_env(:wally_west, :oci_runtime)
  defp restore_runtime(value), do: Application.put_env(:wally_west, :oci_runtime, value)

  defp service_run_block(log) do
    log
    |> String.split("\n")
    |> Enum.find("", &String.contains?(&1, "--network-alias"))
  end

  defp write_fake_runtime!(dir) do
    path = Path.join(dir, "podman")
    ops = Path.join(dir, "ops.log")
    orphan = Path.join(dir, "orphan_net")

    File.write!(path, """
    #!/bin/sh
    set -eu
    OPS="#{ops}"
    ORPHAN="#{orphan}"
    printf '%s\\n' "$*" >> "$OPS"
    cmd="${1:-}"
    shift || true
    case "$cmd" in
      network)
        sub="${1:-}"
        shift || true
        case "$sub" in
          create)
            exit 0
            ;;
          rm)
            exit 0
            ;;
          ls)
            if [ -f "$ORPHAN" ]; then
              cat "$ORPHAN"
            fi
            exit 0
            ;;
          connect)
            exit 0
            ;;
          inspect)
            exit 0
            ;;
          *)
            exit 0
            ;;
        esac
        ;;
      run)
        daemon=0
        CMD=""
        while [ "$#" -gt 0 ]; do
          case "$1" in
            -d)
              daemon=1
              shift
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
          echo fake-service-id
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
      ps)
        exit 0
        ;;
      stop|rm)
        exit 0
        ;;
      create)
        exit 0
        ;;
      start)
        exit 0
        ;;
      *)
        exit 0
        ;;
    esac
    """)

    File.chmod!(path, 0o755)
    path
  end
end
