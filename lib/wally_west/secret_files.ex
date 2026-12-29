defmodule WallyWest.SecretFiles do
  @moduledoc """
  Materializa segredos `file` e `ssh_key` em diretório efêmero do job.
  O conteúdo nunca entra no env, no log nem no argv. O diretório some no
  fim do step, inclusive em falha, timeout e cancelamento.
  """

  @container_root "/wally-secrets"
  @dir_prefix "wally-secrets-"

  def materialize(records, opts \\ []) when is_list(records) do
    file_records =
      records
      |> Enum.filter(fn rec -> rec_type(rec) in ["file", "ssh_key"] end)
      |> Enum.sort_by(&rec_name/1)

    if file_records == [] do
      {:ok, empty_session()}
    else
      do_materialize(file_records, opts)
    end
  end

  def cleanup(%{dir: dir} = session) when is_binary(dir) and dir != "" do
    cleanup_dir(dir, Map.get(session, :owner))
  end

  def cleanup(_), do: :ok

  def cleanup_job(job_id) when is_binary(job_id) and job_id != "" do
    safe = String.replace(job_id, ~r/[^A-Za-z0-9]/, "")

    if safe != "" do
      prefix = @dir_prefix <> safe <> "-"

      Enum.each(secret_roots(), fn tmp ->
        case File.ls(tmp) do
          {:ok, entries} ->
            Enum.each(entries, fn entry ->
              if String.starts_with?(entry, prefix) do
                cleanup_dir(Path.join(tmp, entry), nil)
              end
            end)

          _ ->
            :ok
        end
      end)
    end

    :ok
  end

  def cleanup_job(_), do: :ok

  @doc """
  No boot, varre e remove diretórios efêmeros órfãos `wally-secrets-*` em `/tmp`.
  """
  def sweep do
    Enum.each(secret_roots(), fn tmp ->
      case File.ls(tmp) do
        {:ok, entries} ->
          Enum.each(entries, fn entry ->
            if String.starts_with?(entry, @dir_prefix) do
              cleanup_dir(Path.join(tmp, entry), nil)
            end
          end)

        _ ->
          :ok
      end
    end)

    :ok
  rescue
    _ -> :ok
  end

  defp secret_roots do
    Enum.uniq([WallyWest.Sandbox.work_dir(), System.tmp_dir!()])
  end

  def env_vars(%{files: files} = session, view) when view in [:host, :oci] and is_list(files) do
    path_vars =
      Enum.map(files, fn file ->
        {"WALLY_SECRET_FILE_" <> file.name, visible_path(file.host_path, session, view)}
      end)

    ssh_vars =
      case ssh_command(session, view) do
        cmd when is_binary(cmd) -> [{"GIT_SSH_COMMAND", cmd}]
        _ -> []
      end

    path_vars ++ ssh_vars
  end

  def env_vars(_, _), do: []

  def redact_values(%{redact: values}) when is_list(values), do: values
  def redact_values(_), do: []

  def mount_args(%{dir: dir}) when is_binary(dir) and dir != "" do
    ["-v", "#{WallyWest.Sandbox.host_bind_path(dir)}:#{@container_root}:ro"]
  end

  def mount_args(_), do: []

  def container_root, do: @container_root

  defp empty_session do
    %{dir: nil, owner: nil, files: [], ssh: nil, redact: []}
  end

  defp do_materialize(file_records, opts) do
    job_id = Keyword.get(opts, :job_id)
    owner = Keyword.get(opts, :owner)
    dir = fresh_dir(job_id)

    try do
      create_secret_dir!(dir)

      {files, redact} =
        Enum.reduce(file_records, {[], []}, fn rec, {acc_files, acc_redact} ->
          name = rec_name(rec)
          value = rec_value(rec)
          path = safe_join(dir, name)
          write_secret_file!(path, value)

          known_hosts_path =
            case {rec_type(rec), rec_known_hosts(rec)} do
              {"ssh_key", kh} when is_binary(kh) and kh != "" ->
                kh_path = safe_join(dir, name <> ".known_hosts")
                write_secret_file!(kh_path, kh)
                kh_path

              _ ->
                nil
            end

          file = %{
            name: name,
            type: rec_type(rec),
            host_path: path,
            known_hosts_path: known_hosts_path
          }

          extra_redact = if is_binary(known_hosts_path), do: [rec_known_hosts(rec)], else: []
          {[file | acc_files], [value | extra_redact] ++ acc_redact}
        end)

      files = Enum.reverse(files)
      own_tree!(dir, owner)

      ssh =
        files
        |> Enum.find(&(&1.type == "ssh_key"))
        |> case do
          nil -> nil
          file -> %{key_path: file.host_path, known_hosts_path: file.known_hosts_path}
        end

      {:ok,
       %{
         dir: dir,
         owner: owner,
         files: files,
         ssh: ssh,
         redact: Enum.filter(redact, &is_binary/1)
       }}
    rescue
      _ ->
        cleanup_dir(dir, owner)
        {:error, :secret_file_unavailable}
    end
  end

  defp create_secret_dir!(dir) when is_binary(dir) do
    case :file.make_dir(dir) do
      :ok ->
        File.chmod!(dir, 0o700)

        case File.lstat!(dir) do
          %File.Stat{type: :directory, mode: mode} ->
            if Bitwise.band(mode, 0o777) != 0o700 do
              raise RuntimeError, "secret dir mode verification failed"
            end

          _ ->
            raise RuntimeError, "secret dir is not a directory"
        end

      {:error, reason} ->
        raise RuntimeError, "secret dir creation failed: #{inspect(reason)}"
    end
  end

  defp fresh_dir(job_id) when is_binary(job_id) and job_id != "" do
    safe = String.replace(job_id, ~r/[^A-Za-z0-9]/, "")
    suffix = WallyWest.Ids.new()
    root = WallyWest.Sandbox.work_dir()

    if safe == "" do
      Path.join(root, @dir_prefix <> suffix)
    else
      Path.join(root, @dir_prefix <> safe <> "-" <> suffix)
    end
  end

  defp fresh_dir(_),
    do: Path.join(WallyWest.Sandbox.work_dir(), @dir_prefix <> WallyWest.Ids.new())

  defp safe_join(dir, name) when is_binary(dir) and is_binary(name) do
    path = Path.join(dir, name)
    expanded_dir = Path.expand(dir)
    expanded_path = Path.expand(path)

    if String.starts_with?(expanded_path, expanded_dir <> "/") do
      expanded_path
    else
      raise ArgumentError, "secret path escaped ephemeral dir"
    end
  end

  defp write_secret_file!(path, contents) when is_binary(path) and is_binary(contents) do
    case :file.open(path, [:write, :raw, :exclusive, :binary]) do
      {:ok, io} ->
        try do
          File.chmod!(path, 0o600)

          case File.lstat!(path) do
            %File.Stat{type: :regular, mode: mode} ->
              if Bitwise.band(mode, 0o777) != 0o600 do
                raise RuntimeError, "secret file mode verification failed"
              end

            _ ->
              raise RuntimeError, "secret file is not regular"
          end

          case :file.write(io, contents) do
            :ok ->
              :ok

            {:error, reason} ->
              raise RuntimeError, "secret file write failed: #{inspect(reason)}"
          end
        after
          _ = :file.close(io)
        end

      {:error, reason} ->
        raise RuntimeError, "secret file exclusive open failed: #{inspect(reason)}"
    end
  end

  defp own_tree!(dir, owner) when is_binary(owner) and owner != "" do
    if WallyWest.Sandbox.engine_euid() == 0 do
      case System.cmd("chown", ["-R", owner, dir], stderr_to_stdout: true) do
        {_, 0} ->
          restore_modes!(dir)

        _ ->
          raise RuntimeError, "secret file owner unavailable"
      end
    else
      helper = WallyWest.Proc.step_helper_path()

      if WallyWest.Proc.executable_file?(helper) do
        case System.cmd(helper, ["grant-secrets", dir], stderr_to_stdout: true) do
          {_, 0} ->
            :ok

          _ ->
            raise RuntimeError, "step helper grant-secrets failed"
        end
      else
        raise RuntimeError, "step helper unavailable for secret ownership"
      end
    end
  end

  defp own_tree!(dir, _), do: restore_modes!(dir)

  defp restore_modes!(dir) do
    File.chmod!(dir, 0o700)

    case File.ls(dir) do
      {:ok, entries} ->
        Enum.each(entries, fn entry ->
          path = Path.join(dir, entry)
          File.chmod!(path, 0o600)
        end)

      {:error, reason} ->
        raise RuntimeError, "secret dir listing failed: #{inspect(reason)}"
    end
  end

  defp cleanup_dir(dir, owner) when is_binary(dir) and dir != "" do
    expanded = Path.expand(dir)

    if is_binary(owner) and owner != "" and WallyWest.Sandbox.engine_euid() != 0 do
      maybe_helper_cleanup(expanded)
    end

    if match?({:ok, _}, File.lstat(expanded)) do
      _ = File.rm_rf(expanded)
    end

    if match?({:ok, _}, File.lstat(expanded)) and WallyWest.Sandbox.engine_euid() != 0 do
      maybe_helper_cleanup(expanded)
    end

    :ok
  rescue
    _ -> :ok
  end

  defp cleanup_dir(_, _), do: :ok

  defp maybe_helper_cleanup(dir) do
    helper = WallyWest.Proc.step_helper_path()

    if WallyWest.Proc.executable_file?(helper) do
      _ = System.cmd(helper, ["cleanup-secrets", dir], stderr_to_stdout: true)
    end

    :ok
  rescue
    _ -> :ok
  end

  defp visible_path(host_path, _session, :host), do: host_path

  defp visible_path(host_path, %{dir: dir}, :oci) when is_binary(dir) do
    Path.join(@container_root, Path.basename(host_path))
  end

  defp visible_path(host_path, _, _), do: host_path

  defp ssh_command(%{ssh: nil}, _view), do: nil

  defp ssh_command(%{ssh: ssh} = session, view) when is_map(ssh) do
    key = visible_path(ssh.key_path, session, view)

    base =
      "ssh -i #{shell_quote(key)} -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes"

    case ssh.known_hosts_path do
      path when is_binary(path) and path != "" ->
        kh = visible_path(path, session, view)
        base <> " -o UserKnownHostsFile=#{shell_quote(kh)}"

      _ ->
        base
    end
  end

  defp ssh_command(_, _), do: nil

  defp shell_quote(path) when is_binary(path) do
    "'" <> String.replace(path, "'", "'\\''") <> "'"
  end

  defp rec_name(%{name: name}) when is_binary(name), do: name
  defp rec_name(%{"name" => name}) when is_binary(name), do: name
  defp rec_name(_), do: ""

  defp rec_type(%{type: type}) when is_binary(type), do: type
  defp rec_type(%{"type" => type}) when is_binary(type), do: type
  defp rec_type(_), do: "env"

  defp rec_value(%{value: value}) when is_binary(value), do: value
  defp rec_value(%{"value" => value}) when is_binary(value), do: value
  defp rec_value(_), do: ""

  defp rec_known_hosts(%{known_hosts: kh}) when is_binary(kh), do: kh
  defp rec_known_hosts(%{"known_hosts" => kh}) when is_binary(kh), do: kh
  defp rec_known_hosts(_), do: nil
end
