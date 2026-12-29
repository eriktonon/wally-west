defmodule WallyWest.Backup do
  @moduledoc """
  Hot-backup atômico e consistente (`0 ms` de downtime) do plano de controle Zero-SQL.
  Sincroniza e empacota em `.tgz` (`0600`) os 3 arquivos DETS (`wally-west.dets`,
  `wally-integrations.dets`, `wally-runners.dets`), `audit.jsonl`, `templates.json`
  e `manifest.json` com hashes SHA-256 individuais.
  """

  @bundle_files [
    "wally-west.dets",
    "wally-integrations.dets",
    "wally-runners.dets",
    "audit.jsonl",
    "templates.json",
    "plugins.json"
  ]

  @plugin_package_entry_regex ~r/\Aplugin-packages\/[a-z][a-z0-9-]{1,39}-[0-9A-Za-z.+-]{1,64}\.tgz\z/

  def default_backup_dir do
    Path.join(WallyWest.Audit.data_dir(), "backups")
  end

  def ensure_backup_dir do
    dir = Path.expand(default_backup_dir())

    with :ok <- File.mkdir_p(dir),
         :ok <- File.chmod(dir, 0o700) do
      {:ok, dir}
    end
  end

  def default_dest_path do
    ts = Calendar.strftime(DateTime.utc_now(), "%Y%m%dT%H%M%SZ")
    Path.join(default_backup_dir(), "wally-backup-#{ts}-#{WallyWest.Ids.new()}.tgz")
  end

  @doc """
  Indica se os pacotes `plugin-packages/*.tgz` devem ser incluídos no bundle de backup.
  Padrão `true`; desabilitado quando `WALLY_BACKUP_PLUGIN_PACKAGES` (ou `:backup_plugin_packages`)
  for `"0"`, `"false"`, `"no"`, `"off"` ou `false`.
  """
  def include_plugin_packages? do
    case System.get_env("WALLY_BACKUP_PLUGIN_PACKAGES") do
      val when is_binary(val) ->
        trimmed = String.trim(val)

        if trimmed == "" do
          app_backup_plugin_packages?()
        else
          String.downcase(trimmed) not in ["0", "false", "no", "off"]
        end

      _ ->
        app_backup_plugin_packages?()
    end
  end

  defp app_backup_plugin_packages? do
    case Application.get_env(:wally_west, :backup_plugin_packages, true) do
      false ->
        false

      val when is_binary(val) ->
        String.downcase(String.trim(val)) not in ["0", "false", "no", "off"]

      _ ->
        true
    end
  end

  def bundle(dest_tgz_path \\ nil) do
    dest =
      case dest_tgz_path do
        path when is_binary(path) and path != "" -> Path.expand(path)
        _ -> Path.expand(default_dest_path())
      end

    backup_root = Path.expand(default_backup_dir())

    stage_dir =
      Path.join(backup_root, "wally-backup-stage-" <> WallyWest.Ids.new())

    tmp_tgz = Path.join(stage_dir, "wally-backup.tgz.tmp")
    include_pkgs? = include_plugin_packages?()

    try do
      with {:ok, _} <- ensure_backup_dir(),
           :ok <- create_private_dir(stage_dir),
           :ok <- File.mkdir_p(Path.dirname(dest)),
           :ok <- stage_queue_dets(Path.join(stage_dir, "wally-west.dets")),
           :ok <- stage_integrations_dets(Path.join(stage_dir, "wally-integrations.dets")),
           :ok <- stage_runners_dets(Path.join(stage_dir, "wally-runners.dets")),
           :ok <-
             stage_optional_file(WallyWest.Audit.path(), Path.join(stage_dir, "audit.jsonl"), ""),
           :ok <-
             stage_optional_file(
               WallyWest.Templates.path(),
               Path.join(stage_dir, "templates.json"),
               "[]\n"
             ),
           :ok <- stage_plugins_json(Path.join(stage_dir, "plugins.json")),
           {:ok, plugin_pkg_entries} <- stage_plugin_packages(stage_dir, include_pkgs?) do
        created_at = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

        present_files =
          Enum.filter(@bundle_files, fn name ->
            File.regular?(Path.join(stage_dir, name))
          end) ++ plugin_pkg_entries

        manifest_files =
          Map.new(present_files, fn name ->
            full = Path.join(stage_dir, name)
            {sha, size} = file_sha256_and_size(full)
            {name, %{"sha256" => sha, "size_bytes" => size}}
          end)

        manifest = %{
          "format_version" => 1,
          "service" => "wally-west",
          "version" => WallyWest.version(),
          "role" => WallyWest.role(),
          "created_at" => created_at,
          "plugin_packages_included" => include_pkgs?,
          "files" => manifest_files
        }

        manifest_path = Path.join(stage_dir, "manifest.json")
        :ok = File.write(manifest_path, Jason.encode!(manifest, pretty: true) <> "\n")
        :ok = File.chmod(manifest_path, 0o600)

        tar_entries =
          (present_files ++ ["manifest.json"])
          |> Enum.map(fn name ->
            {String.to_charlist(name), String.to_charlist(Path.join(stage_dir, name))}
          end)

        case :erl_tar.create(String.to_charlist(tmp_tgz), tar_entries, [:compressed]) do
          :ok ->
            :ok = File.chmod(tmp_tgz, 0o600)
            :ok = move_private_tgz(tmp_tgz, dest)
            :ok = File.chmod(dest, 0o600)
            {bundle_sha, bundle_size} = file_sha256_and_size(dest)

            {:ok,
             %{
               "status" => "ok",
               "filename" => Path.basename(dest),
               "path" => dest,
               "sha256" => bundle_sha,
               "size_bytes" => bundle_size,
               "created_at" => created_at,
               "plugin_packages_included" => include_pkgs?,
               "files" => manifest_files
             }}

          {:error, _reason} ->
            _ = File.rm_rf(tmp_tgz)
            {:error, :backup_failed}
        end
      else
        {:error, _reason} ->
          _ = File.rm_rf(tmp_tgz)
          {:error, :backup_failed}
      end
    rescue
      _ ->
        _ = File.rm_rf(tmp_tgz)
        {:error, :backup_failed}
    after
      _ = File.rm_rf(stage_dir)
    end
  end

  defp move_private_tgz(tmp_tgz, dest) do
    case File.rename(tmp_tgz, dest) do
      :ok ->
        :ok

      {:error, :exdev} ->
        dest_tmp = "#{dest}.tmp.#{System.unique_integer([:positive])}"

        case :file.open(dest_tmp, [:write, :raw, :exclusive, :binary]) do
          {:ok, out_io} ->
            try do
              :ok = File.chmod(dest_tmp, 0o600)

              tmp_tgz
              |> File.stream!(65_536, [])
              |> Enum.each(fn chunk -> :ok = :file.write(out_io, chunk) end)
            after
              _ = :file.close(out_io)
            end

            case File.rename(dest_tmp, dest) do
              :ok ->
                _ = File.rm_rf(tmp_tgz)
                :ok

              {:error, reason} ->
                _ = File.rm_rf(dest_tmp)
                {:error, reason}
            end

          {:error, reason} ->
            {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp create_private_dir(dir) do
    case :file.make_dir(dir) do
      :ok -> File.chmod(dir, 0o700)
      {:error, reason} -> {:error, reason}
    end
  end

  defp stage_queue_dets(dest) do
    cond do
      not WallyWest.Store.enabled?() ->
        :ok

      Process.whereis(WallyWest.Queue) != nil ->
        case WallyWest.Queue.snapshot(dest) do
          {:ok, _} -> :ok
          {:error, reason} -> {:error, reason}
        end

      true ->
        case WallyWest.Store.snapshot(dest) do
          {:ok, _} -> :ok
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp stage_integrations_dets(dest) do
    case WallyWest.Integrations.snapshot(dest) do
      {:ok, _} -> :ok
      :disabled -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp stage_runners_dets(dest) do
    case WallyWest.Runners.snapshot(dest) do
      {:ok, _} -> :ok
      :disabled -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp stage_optional_file(src, dest, fallback_body) do
    if is_binary(src) and File.regular?(src) do
      case File.cp(src, dest) do
        :ok -> File.chmod(dest, 0o600)
        {:error, reason} -> {:error, reason}
      end
    else
      with :ok <- File.write(dest, fallback_body) do
        File.chmod(dest, 0o600)
      end
    end
  end

  defp stage_plugins_json(dest) do
    body = WallyWest.PluginHost.backup_plugins_json()

    with :ok <- File.write(dest, body) do
      File.chmod(dest, 0o600)
    end
  end

  defp stage_plugin_packages(_stage_dir, false), do: {:ok, []}

  defp stage_plugin_packages(stage_dir, true) do
    src_dir = WallyWest.PluginHost.packages_dir()

    case File.ls(src_dir) do
      {:ok, names} ->
        valid =
          names
          |> Enum.sort()
          |> Enum.map(&("plugin-packages/" <> &1))
          |> Enum.filter(&Regex.match?(@plugin_package_entry_regex, &1))

        if valid == [] do
          {:ok, []}
        else
          dest_dir = Path.join(stage_dir, "plugin-packages")

          with :ok <- create_private_dir(dest_dir) do
            Enum.reduce_while(valid, {:ok, []}, fn rel_name, {:ok, acc} ->
              base = Path.basename(rel_name)
              src = Path.join(src_dir, base)
              dst = Path.join(dest_dir, base)

              with {:ok, %File.Stat{type: :regular}} <- File.lstat(src),
                   :ok <- File.cp(src, dst),
                   :ok <- File.chmod(dst, 0o600) do
                {:cont, {:ok, [rel_name | acc]}}
              else
                _ -> {:cont, {:ok, acc}}
              end
            end)
            |> case do
              {:ok, list} -> {:ok, Enum.reverse(list)}
              err -> err
            end
          end
        end

      _ ->
        {:ok, []}
    end
  end

  defp file_sha256_and_size(path) do
    %File.Stat{size: size} = File.stat!(path)

    sha =
      path
      |> File.stream!(65_536, [])
      |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
      |> :crypto.hash_final()
      |> Base.encode16(case: :lower)

    {sha, size}
  end
end
