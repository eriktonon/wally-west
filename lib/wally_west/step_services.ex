defmodule WallyWest.StepServices do
  @moduledoc """
  Services efêmeros de um step OCI. Cada step com `services` ganha uma rede
  `wally-svc-*` estritamente `--internal` (falhando fechado se o runtime recusar).
  O step e os services entram nessa rede; o alias resolve para o service. Nada
  publica porta no host. O service não recebe os segredos do step. No fim do
  step, inclusive falha, timeout e cancelamento, containers e rede somem. No
  boot o motor tenta apagar redes e diretórios de env órfãos `wally-svc-*`.
  """

  @prefix "wally-svc-"
  @env_dir_prefix "wally-svc-env-"
  @ready_attempts 40
  @ready_sleep_ms 250

  def prefix, do: @prefix

  def present?(step) when is_map(step) do
    case Map.get(step, :services) || Map.get(step, "services") do
      list when is_list(list) and list != [] -> true
      _ -> false
    end
  end

  def present?(_), do: false

  def list(step) when is_map(step) do
    case Map.get(step, :services) || Map.get(step, "services") do
      list when is_list(list) -> list
      _ -> []
    end
  end

  def list(_), do: []

  @doc """
  Sobe a rede interna e os services do step. Falha fecha o step.
  """
  def start(runtime_path, job_id, services)
      when is_binary(runtime_path) and is_list(services) and services != [] do
    token = token_for(job_id)
    network = @prefix <> token

    case create_network(runtime_path, network) do
      :ok ->
        start_services(runtime_path, network, token, services)

      {:error, reason} ->
        {:error, reason}
    end
  end

  def start(_, _, _), do: {:error, :invalid_services}

  def stop(_runtime_path, :none), do: :ok
  def stop(_runtime_path, nil), do: :ok

  def stop(runtime_path, %{network: network, containers: containers})
      when is_binary(runtime_path) do
    Enum.each(containers, &stop_container(runtime_path, &1))
    _ = remove_network(runtime_path, network)
    :ok
  rescue
    _ -> :ok
  end

  def stop(_, _), do: :ok

  @doc """
  No boot, tenta remover containers, redes e diretórios de env órfãos `wally-svc-*`.
  """
  def sweep do
    sweep_env_dirs()

    case WallyWest.Sandbox.oci_runtime() do
      path when is_binary(path) -> sweep_runtime(path)
      _ -> :ok
    end
  rescue
    _ -> :ok
  end

  def sweep_runtime(runtime_path) when is_binary(runtime_path) do
    networks = list_prefixed_networks(runtime_path)

    Enum.each(networks, fn network ->
      runtime_path
      |> containers_on_network(network)
      |> Enum.each(&stop_container(runtime_path, &1))

      _ = remove_network(runtime_path, network)
    end)

    runtime_path
    |> list_prefixed_containers()
    |> Enum.each(&stop_container(runtime_path, &1))

    :ok
  rescue
    _ -> :ok
  end

  def sweep_runtime(_), do: :ok

  def network_args(%{network: network}) when is_binary(network), do: ["--network=#{network}"]
  def network_args(_), do: []

  def egress_network_name(network_args) when is_list(network_args) do
    Enum.find_value(network_args, fn
      "--network=" <> name -> name
      "--network" -> nil
      _ -> nil
    end)
  end

  def egress_network_name(_), do: nil

  def connect(runtime_path, container, network)
      when is_binary(runtime_path) and is_binary(container) and is_binary(network) do
    if safe_name?(container) and safe_network?(network) do
      case cmd(runtime_path, ["network", "connect", network, container]) do
        {_, 0} -> :ok
        {out, _} -> {:error, {:connect_failed, out}}
      end
    else
      {:error, :invalid_services}
    end
  end

  def connect(_, _, _), do: {:error, :invalid_services}

  defp start_services(runtime_path, network, token, services) do
    result =
      Enum.reduce_while(services, {:ok, []}, fn service, {:ok, acc} ->
        case start_one(runtime_path, network, token, service) do
          {:ok, name} -> {:cont, {:ok, acc ++ [name]}}
          {:error, reason} -> {:halt, {:error, reason, acc}}
        end
      end)

    case result do
      {:ok, containers} ->
        {:ok, %{network: network, containers: containers, token: token}}

      {:error, reason, started} ->
        stop(runtime_path, %{network: network, containers: started})
        {:error, reason}
    end
  end

  defp start_one(runtime_path, network, token, service) do
    alias_name = service_alias(service)
    image = service_image(service)
    env = service_env(service)

    cond do
      not safe_alias?(alias_name) ->
        {:error, :invalid_service_alias}

      not safe_image?(image) ->
        {:error, :invalid_image}

      true ->
        name = @prefix <> token <> "-" <> alias_name

        case write_env_file(env) do
          {:ok, env_file} ->
            try do
              with :ok <- run_service(runtime_path, name, network, alias_name, image, env_file),
                   :ok <- wait_running(runtime_path, name) do
                {:ok, name}
              else
                {:error, reason} ->
                  stop_container(runtime_path, name)
                  {:error, reason}
              end
            after
              _ = remove_env_file(env_file)
            end

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  defp run_service(runtime_path, name, network, alias_name, image, env_file) do
    args =
      [
        "run",
        "-d",
        "--pull=never",
        "--name",
        name,
        "--network",
        network,
        "--network-alias",
        alias_name,
        "--cap-drop=ALL",
        "--cap-add=CHOWN",
        "--cap-add=SETUID",
        "--cap-add=SETGID",
        "--cap-add=DAC_OVERRIDE",
        "--cap-add=FOWNER",
        "--cap-add=NET_BIND_SERVICE",
        "--security-opt=no-new-privileges",
        "--pids-limit=128"
      ] ++ env_file_args(env_file) ++ [image]

    case cmd(runtime_path, args) do
      {_, 0} ->
        :ok

      {out, _} ->
        _ = remove_env_file(env_file)
        {:error, {:service_start_failed, out}}
    end
  end

  defp env_file_args(nil), do: []
  defp env_file_args(path) when is_binary(path), do: ["--env-file", path]

  defp wait_running(runtime_path, name), do: wait_running(runtime_path, name, @ready_attempts)

  defp wait_running(_runtime_path, _name, 0), do: {:error, :service_start_failed}

  defp wait_running(runtime_path, name, attempts) do
    case cmd(runtime_path, ["inspect", "-f", "{{.State.Status}} {{.State.Running}}", name]) do
      {out, 0} ->
        status = String.trim(out)

        cond do
          String.contains?(status, "running true") ->
            :ok

          String.contains?(status, "exited") or String.contains?(status, "dead") ->
            {:error, :service_start_failed}

          true ->
            Process.sleep(@ready_sleep_ms)
            wait_running(runtime_path, name, attempts - 1)
        end

      _ ->
        Process.sleep(@ready_sleep_ms)
        wait_running(runtime_path, name, attempts - 1)
    end
  end

  defp create_network(runtime_path, network) do
    if safe_network?(network) do
      case cmd(runtime_path, ["network", "create", "--internal", network]) do
        {_, 0} -> :ok
        {err, _} -> {:error, {:network_create_failed, err}}
      end
    else
      {:error, :invalid_services}
    end
  end

  defp remove_network(runtime_path, network) do
    if safe_network?(network) do
      _ = cmd(runtime_path, ["network", "rm", network])
    end

    :ok
  end

  defp stop_container(runtime_path, name) when is_binary(name) do
    if safe_name?(name) do
      _ = cmd(runtime_path, ["stop", "-t", "3", name])
      _ = cmd(runtime_path, ["rm", name])
    end

    :ok
  rescue
    _ -> :ok
  end

  defp stop_container(_, _), do: :ok

  defp list_prefixed_networks(runtime_path) do
    case cmd(runtime_path, ["network", "ls", "--format", "{{.Name}}"]) do
      {out, 0} ->
        out
        |> String.split("\n", trim: true)
        |> Enum.map(&String.trim/1)
        |> Enum.filter(&String.starts_with?(&1, @prefix))
        |> Enum.filter(&safe_network?/1)

      _ ->
        []
    end
  end

  defp containers_on_network(runtime_path, network) do
    case cmd(runtime_path, ["ps", "-aq", "--filter", "network=#{network}"]) do
      {out, 0} ->
        out
        |> String.split("\n", trim: true)
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == ""))

      _ ->
        []
    end
  end

  defp list_prefixed_containers(runtime_path) do
    case cmd(runtime_path, ["ps", "-aq", "--filter", "name=#{@prefix}"]) do
      {out, 0} ->
        out
        |> String.split("\n", trim: true)
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == ""))

      _ ->
        []
    end
  end

  defp write_env_file(env) when env == %{} or is_nil(env), do: {:ok, nil}

  defp write_env_file(env) when is_map(env) do
    if valid_service_env_map?(env) do
      dir = Path.join(System.tmp_dir!(), @env_dir_prefix <> WallyWest.Ids.new())
      path = Path.join(dir, "env")

      body =
        env
        |> Enum.sort_by(fn {k, _} -> k end)
        |> Enum.map_join("", fn {k, v} -> k <> "=" <> v <> "\n" end)

      try do
        case :file.make_dir(dir) do
          :ok ->
            File.chmod!(dir, 0o700)

            case :file.open(path, [:write, :raw, :exclusive, :binary]) do
              {:ok, io} ->
                try do
                  File.chmod!(path, 0o600)
                  :ok = :file.write(io, body)
                  {:ok, path}
                after
                  _ = :file.close(io)
                end

              {:error, _} ->
                _ = File.rm_rf(dir)
                {:error, :service_start_failed}
            end

          {:error, _} ->
            {:error, :service_start_failed}
        end
      rescue
        _ ->
          _ = File.rm_rf(dir)
          {:error, :service_start_failed}
      end
    else
      {:error, :invalid_services}
    end
  end

  defp write_env_file(_), do: {:ok, nil}

  defp valid_service_env_map?(env) when is_map(env) do
    Enum.all?(env, fn {k, v} ->
      is_binary(k) and
        is_binary(v) and
        Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_]*\z/, k) and
        not WallyWest.Contract.reserved_service_env_key?(k) and
        String.valid?(v) and
        not String.contains?(v, ["\r", "\n", <<0>>])
    end)
  end

  defp remove_env_file(nil), do: :ok

  defp remove_env_file(path) when is_binary(path) do
    dir = Path.dirname(path)

    if String.starts_with?(Path.basename(dir), @env_dir_prefix) do
      _ = File.rm_rf(dir)
    else
      _ = File.rm(path)
    end

    :ok
  end

  defp sweep_env_dirs do
    tmp = System.tmp_dir!()

    case File.ls(tmp) do
      {:ok, entries} ->
        Enum.each(entries, fn entry ->
          if String.starts_with?(entry, @env_dir_prefix) do
            _ = File.rm_rf(Path.join(tmp, entry))
          end
        end)

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  defp cmd(runtime_path, args) do
    System.cmd(runtime_path, args, stderr_to_stdout: true)
  rescue
    _ -> {"", 1}
  end

  defp token_for(job_id) when is_binary(job_id) and job_id != "" do
    safe =
      job_id
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]/, "")
      |> String.slice(0, 20)

    suffix = WallyWest.Ids.new() |> String.slice(0, 8)

    if safe == "" do
      suffix
    else
      safe <> suffix
    end
  end

  defp token_for(_), do: WallyWest.Ids.new() |> String.slice(0, 16)

  defp service_alias(%{alias: name}) when is_binary(name), do: name
  defp service_alias(%{"alias" => name}) when is_binary(name), do: name
  defp service_alias(_), do: ""

  defp service_image(%{image: image}) when is_binary(image), do: image
  defp service_image(%{"image" => image}) when is_binary(image), do: image
  defp service_image(_), do: ""

  defp service_env(%{env: env}) when is_map(env), do: stringify_env(env)
  defp service_env(%{"env" => env}) when is_map(env), do: stringify_env(env)
  defp service_env(_), do: %{}

  defp stringify_env(env) do
    Map.new(env, fn {k, v} -> {to_string(k), to_string(v)} end)
  end

  defp safe_alias?(name) when is_binary(name),
    do: Regex.match?(~r/\A[a-z][a-z0-9-]{0,31}\z/, name)

  defp safe_image?(image) when is_binary(image) do
    Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9._\/:@-]{0,255}\z/, image) and
      not String.contains?(image, "..")
  end

  defp safe_network?(name) when is_binary(name) do
    String.starts_with?(name, @prefix) and Regex.match?(~r/\A[a-z0-9][a-z0-9_.-]{0,62}\z/, name)
  end

  defp safe_network?(_), do: false

  defp safe_name?(name) when is_binary(name) do
    Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_.-]*\z/, name)
  end
end
