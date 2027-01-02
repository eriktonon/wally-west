defmodule WallyWest.PluginPackages do
  @moduledoc """
  Orquestração de upload/instalação/upgrade de pacotes `.tgz` de plugins
  (ADR-119 §4.3–§4.4, Emendas E-03, E-07, E-08).
  Executa extração em `Task` supervisionada (`WallyWest.PluginTaskSupervisor`) com
  lock global (1 upload por vez) e lock por `id`.
  """

  @plugins_table :wally_west_plugins
  @task_timeout_ms 20_000

  @doc """
  Instala ou atualiza um plugin a partir dos bytes `.tgz` e do SHA-256 esperado.
  Retorna `{:ok, status_code, summary}` ou `{:error, status_code, code, message, details}`.
  """
  def install_from_tgz(tgz_bytes, expected_sha256, ctx, opts \\ [])
      when is_binary(tgz_bytes) and is_binary(expected_sha256) do
    expected = String.downcase(String.trim(expected_sha256))
    actor = build_actor(ctx, Keyword.get(opts, :claimed_actor))

    install_opts = %{
      force_downgrade?: Keyword.get(opts, :force_downgrade, false) == true,
      bundled?: Keyword.get(opts, :bundled, false) == true,
      initial_state: Keyword.get(opts, :initial_state)
    }

    cond do
      not Regex.match?(~r/\A[0-9a-f]{64}\z/, expected) ->
        audit_rejected(actor, "unknown", :bad_request)
        {:error, 400, :bad_request, "X-Wally-Package-Sha256 deve ser SHA-256 hex de 64 chars", []}

      true ->
        actual_sha = :crypto.hash(:sha256, tgz_bytes) |> Base.encode16(case: :lower)

        if not Plug.Crypto.secure_compare(actual_sha, expected) do
          audit_rejected(actor, "unknown", :package_sha256_mismatch)

          {:error, 422, :package_sha256_mismatch,
           "SHA-256 do pacote não confere com X-Wally-Package-Sha256", []}
        else
          run_with_global_lock(fn ->
            run_extraction_task(tgz_bytes, actual_sha, actor, install_opts)
          end)
        end
    end
  end

  defp run_with_global_lock(fun) do
    case :ets.insert_new(@plugins_table, {:global_install_lock, self()}) do
      true ->
        try do
          fun.()
        after
          :ets.delete(@plugins_table, :global_install_lock)
        end

      false ->
        {:error, 409, :install_in_progress, "outra instalação de plugin já está em andamento", []}
    end
  end

  defp run_extraction_task(tgz_bytes, pkg_sha256, actor, install_opts) do
    staging_id = "pkg-#{System.unique_integer([:positive])}"
    staging_dir = Path.join(WallyWest.PluginHost.plugins_dir(), ".staging-#{staging_id}")

    task =
      Task.Supervisor.async_nolink(WallyWest.PluginTaskSupervisor, fn ->
        do_install_in_task(tgz_bytes, pkg_sha256, staging_dir, actor, install_opts)
      end)

    case Task.yield(task, @task_timeout_ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} ->
        result

      {:exit, _reason} ->
        _ = File.rm_rf(staging_dir)
        audit_rejected(actor, "unknown", :invalid_package)
        {:error, 400, :invalid_package, "falha ao extrair pacote", []}

      nil ->
        _ = File.rm_rf(staging_dir)
        audit_rejected(actor, "unknown", :invalid_package)
        {:error, 408, :invalid_package, "timeout na extração do pacote", []}
    end
  end

  defp do_install_in_task(tgz_bytes, pkg_sha256, staging_dir, actor, install_opts) do
    try do
      case WallyWest.PluginPackageExtract.extract_and_validate(tgz_bytes, pkg_sha256, staging_dir) do
        {:ok, %{manifest: manifest, asset_map: asset_map}} ->
          id = manifest["id"]

          with :ok <- acquire_id_lock(id) do
            try do
              finalize_install(
                tgz_bytes,
                pkg_sha256,
                staging_dir,
                manifest,
                asset_map,
                actor,
                install_opts
              )
            after
              release_id_lock(id)
            end
          else
            {:error, :install_in_progress} ->
              _ = File.rm_rf(staging_dir)

              {:error, 409, :install_in_progress, "instalação concorrente para o plugin #{id}",
               []}
          end

        {:error, code, details} ->
          _ = File.rm_rf(staging_dir)
          audit_rejected(actor, "unknown", code)
          {:error, error_http_status(code), code, error_message(code), details}
      end
    after
      if File.exists?(staging_dir), do: _ = File.rm_rf(staging_dir)
    end
  end

  defp finalize_install(
         tgz_bytes,
         pkg_sha256,
         staging_dir,
         manifest,
         asset_map,
         actor,
         install_opts
       ) do
    id = manifest["id"]

    with :ok <- validate_backend_url_on_install(manifest["backend"]) do
      case WallyWest.PluginHost.get_record(id) do
        {:ok, existing} ->
          handle_existing_plugin(
            existing,
            tgz_bytes,
            pkg_sha256,
            staging_dir,
            manifest,
            asset_map,
            actor,
            install_opts
          )

        :error ->
          handle_new_plugin(
            tgz_bytes,
            pkg_sha256,
            staging_dir,
            manifest,
            asset_map,
            actor,
            install_opts
          )
      end
    else
      {:error, code, msg} ->
        _ = File.rm_rf(staging_dir)
        audit_rejected(actor, id, code)
        {:error, 422, code, msg, []}
    end
  end

  defp handle_new_plugin(
         tgz_bytes,
         pkg_sha256,
         staging_dir,
         manifest,
         asset_map,
         actor,
         install_opts
       ) do
    id = manifest["id"]
    version = manifest["version"]
    highest = WallyWest.PluginHost.highest_seen_version(id)
    force_downgrade? = install_opts.force_downgrade?
    bundled? = install_opts.bundled?

    initial_state =
      cond do
        install_opts.initial_state in ["installed", "disabled"] -> install_opts.initial_state
        bundled? -> "disabled"
        true -> "installed"
      end

    cond do
      WallyWest.PluginHost.plugin_count() >= WallyWest.PluginHost.max_plugins() ->
        _ = File.rm_rf(staging_dir)

        {:error, 409, :plugin_limit_reached, "limite máximo de 50 plugins instalados atingido",
         []}

      is_binary(highest) and WallyWest.PluginManifest.compare_semver(version, highest) == :lt and
          not force_downgrade? ->
        _ = File.rm_rf(staging_dir)

        {:error, 409, :version_downgrade_blocked,
         "versão #{version} é menor que highest_seen_version #{highest}; use force_downgrade:true",
         []}

      true ->
        with :ok <- place_files_atomically(id, version, tgz_bytes, staging_dir) do
          now_iso = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

          record = %{
            "id" => id,
            "version" => version,
            "pkg_sha256" => pkg_sha256,
            "state" => initial_state,
            "bundled" => bundled?,
            "pin_to_menu" => false,
            "isolation_effective" => "sandboxed",
            "granted" => [],
            "pipeline_scope" => nil,
            "backend_ack" => nil,
            "api_key" => nil,
            "webhook_secret" => nil,
            "webhook_secret_prev" => nil,
            "webhook_prev_expires_at" => nil,
            "needs_reconsent" => false,
            "reconsent_reasons" => [],
            "needs_credentials_rotate" => false,
            "webhooks_paused" => false,
            "installed_at" => now_iso,
            "installed_by" => actor,
            "enabled_at" => nil,
            "previous" => [],
            "manifest" => manifest
          }

          kind =
            if is_binary(highest) and
                 WallyWest.PluginManifest.compare_semver(version, highest) == :lt,
               do: :downgrade,
               else: :install

          {:ok, summary} =
            WallyWest.PluginHost.commit_installed(record, asset_map, %{kind: kind, actor: actor})

          {:ok, 201, summary}
        end
    end
  end

  defp handle_existing_plugin(
         existing,
         tgz_bytes,
         pkg_sha256,
         staging_dir,
         manifest,
         asset_map,
         actor,
         install_opts
       ) do
    id = manifest["id"]
    version = manifest["version"]
    bundled? = install_opts.bundled?
    eff_bundled? = existing["bundled"] == true or bundled?
    eff_pin? = existing["pin_to_menu"] == true
    cmp = WallyWest.PluginManifest.compare_semver(version, existing["version"])

    cond do
      cmp == :eq and Plug.Crypto.secure_compare(existing["pkg_sha256"] || "", pkg_sha256) and
          existing["state"] != "invalid" ->
        _ = File.rm_rf(staging_dir)

        {:ok, summary} =
          if bundled? and (existing["bundled"] != true or existing["state"] == "installed") do
            WallyWest.PluginHost.mark_bundled(id)
          else
            WallyWest.PluginHost.get(id, true)
          end

        {:ok, 200, summary}

      cmp == :eq and existing["state"] == "invalid" ->
        # Reupload da mesma versão em estado invalid para recuperação
        with :ok <- place_files_atomically(id, version, tgz_bytes, staging_dir) do
          updated =
            existing
            |> Map.put("pkg_sha256", pkg_sha256)
            |> Map.put("state", "disabled")
            |> Map.put("bundled", eff_bundled?)
            |> Map.put("pin_to_menu", eff_pin?)
            |> Map.put("manifest", manifest)

          {:ok, summary} =
            WallyWest.PluginHost.commit_installed(updated, asset_map, %{
              kind: :install,
              actor: actor
            })

          {:ok, 201, summary}
        end

      cmp == :eq ->
        _ = File.rm_rf(staging_dir)

        {:error, 409, :plugin_exists_same_version,
         "plugin #{id}@#{version} já existe com digest diferente", []}

      cmp == :lt ->
        _ = File.rm_rf(staging_dir)

        {:error, 409, :version_not_newer,
         "versão #{version} não é maior que a instalada #{existing["version"]}", []}

      cmp == :gt ->
        reasons = compute_reconsent_reasons(existing, manifest)
        needs_reconsent? = reasons != []

        with :ok <- place_files_atomically(id, version, tgz_bytes, staging_dir) do
          prev_entry = %{"version" => existing["version"], "pkg_sha256" => existing["pkg_sha256"]}
          prev_list = [prev_entry | existing["previous"] || []] |> Enum.take(1)

          updated =
            if needs_reconsent? do
              existing
              |> Map.put("version", version)
              |> Map.put("pkg_sha256", pkg_sha256)
              |> Map.put("state", "disabled")
              |> Map.put("bundled", eff_bundled?)
              |> Map.put("pin_to_menu", eff_pin?)
              |> Map.put("isolation_effective", "sandboxed")
              |> Map.put("granted", [])
              |> Map.put("pipeline_scope", nil)
              |> Map.put("backend_ack", nil)
              |> Map.put("api_key", nil)
              |> Map.put("webhook_secret", nil)
              |> Map.put("webhook_secret_prev", nil)
              |> Map.put("webhook_prev_expires_at", nil)
              |> Map.put("needs_reconsent", true)
              |> Map.put("reconsent_reasons", reasons)
              |> Map.put("previous", prev_list)
              |> Map.put("manifest", manifest)
            else
              existing
              |> Map.put("version", version)
              |> Map.put("pkg_sha256", pkg_sha256)
              |> Map.put("bundled", eff_bundled?)
              |> Map.put("pin_to_menu", eff_pin?)
              |> Map.put("needs_reconsent", false)
              |> Map.put("reconsent_reasons", [])
              |> Map.put("previous", prev_list)
              |> Map.put("manifest", manifest)
            end

          {:ok, summary} =
            WallyWest.PluginHost.commit_installed(updated, asset_map, %{
              kind: :upgrade,
              actor: actor,
              reasons: reasons
            })

          {:ok, 201, summary}
        end
    end
  end

  @doc """
  Calcula `reconsent_reasons` no upgrade conforme Emenda E-03 (§4.3, T-07).
  """
  def compute_reconsent_reasons(existing, new_manifest) do
    old_m = existing["manifest"] || %{}
    granted = existing["granted"] || []
    reasons = []

    # (a) permissions novas não contidas em granted
    new_perms = new_manifest["permissions"] || []

    reasons =
      if Enum.any?(new_perms, &(&1 not in granted)) and granted != [] do
        ["permissions" | reasons]
      else
        reasons
      end

    # (b) isolation passou a trusted
    old_iso = get_in(old_m, ["frontend", "isolation"]) || "sandboxed"
    new_iso = get_in(new_manifest, ["frontend", "isolation"]) || "sandboxed"

    reasons =
      if old_iso != "trusted" and new_iso == "trusted" do
        ["isolation_trusted" | reasons]
      else
        reasons
      end

    # (c) backend.url mudou de origem (esquema, host ou porta) ou IPs mudaram desde backend_ack
    reasons =
      if backend_origin_or_ips_changed?(existing, old_m["backend"], new_manifest["backend"]) do
        ["backend_url" | reasons]
      else
        reasons
      end

    # (d) events[] ganhou tipos
    old_ev = MapSet.new(old_m["events"] || [])
    new_ev = MapSet.new(new_manifest["events"] || [])

    reasons =
      if not MapSet.subset?(new_ev, old_ev) do
        ["events" | reasons]
      else
        reasons
      end

    # (e) extensions[] ganhou points que não existiam
    old_pts = old_m["extensions"] |> List.wrap() |> Enum.map(& &1["point"]) |> MapSet.new()
    new_pts = new_manifest["extensions"] |> List.wrap() |> Enum.map(& &1["point"]) |> MapSet.new()

    reasons =
      if not MapSet.subset?(new_pts, old_pts) do
        ["extensions_points" | reasons]
      else
        reasons
      end

    # (f) frontend.styles/assets aumentaram > 2x ou entry mudou de nome
    reasons =
      if frontend_surface_changed?(old_m["frontend"], new_manifest["frontend"]) do
        ["frontend_assets" | reasons]
      else
        reasons
      end

    # (g) vendor ou homepage mudaram
    reasons =
      if old_m["vendor"] != new_manifest["vendor"] or
           old_m["homepage"] != new_manifest["homepage"] do
        ["vendor_or_homepage" | reasons]
      else
        reasons
      end

    Enum.reverse(reasons)
  end

  defp backend_origin_or_ips_changed?(_existing, nil, nil), do: false
  defp backend_origin_or_ips_changed?(_existing, nil, %{}), do: true
  defp backend_origin_or_ips_changed?(_existing, %{}, nil), do: false

  defp backend_origin_or_ips_changed?(existing, %{"url" => old_url}, %{"url" => new_url}) do
    old_origin = url_origin(old_url)
    new_origin = url_origin(new_url)

    cond do
      old_origin != new_origin ->
        true

      is_map(existing["backend_ack"]) ->
        ack_ips = existing["backend_ack"]["ips"] |> List.wrap() |> Enum.sort()

        case WallyWest.PluginHttp.resolve_backend(new_url,
               allow_private: WallyWest.PluginHttp.allow_private_env?()
             ) do
          {:ok, resolved} -> Enum.sort(resolved.ip_strings) != ack_ips
          _ -> true
        end

      true ->
        false
    end
  end

  defp url_origin(url) do
    case URI.parse(url) do
      %URI{scheme: s, host: h, port: p} -> {s, h, p || URI.default_port(s)}
      _ -> nil
    end
  end

  defp frontend_surface_changed?(nil, nil), do: false
  defp frontend_surface_changed?(nil, %{}), do: true
  defp frontend_surface_changed?(%{}, nil), do: false

  defp frontend_surface_changed?(old_f, new_f) do
    old_styles = length(old_f["styles"] || [])
    new_styles = length(new_f["styles"] || [])
    old_assets = length(old_f["assets"] || [])
    new_assets = length(new_f["assets"] || [])

    old_f["entry"] != new_f["entry"] or
      (old_styles > 0 and new_styles > old_styles * 2) or
      (old_assets > 0 and new_assets > old_assets * 2)
  end

  def validate_backend_url_on_install(nil), do: :ok

  def validate_backend_url_on_install(%{"url" => url}) do
    case WallyWest.PluginHttp.resolve_backend(url,
           allow_private: WallyWest.PluginHttp.allow_private_env?()
         ) do
      {:ok, _} ->
        :ok

      {:error, :https_required} ->
        {:error, :https_required, "destino público exige https://"}

      {:error, :plugin_backend_unreachable} ->
        # Na instalação, se o DNS ainda não resolve (ex.: ambiente offline/CI), aceitar
        # se a sintaxe canônica e a porta já passaram, e a validação de IP ocorrerá no enable e runtime.
        case WallyWest.Integrations.parse_canonical_plugin_url(url) do
          {:ok, parsed} ->
            if parsed.eff_port in WallyWest.PluginHttp.infra_denied_ports() do
              {:error, :backend_url_blocked, "porta bloqueada por política de infraestrutura"}
            else
              :ok
            end

          _ ->
            {:error, :backend_url_blocked, "backend.url inválida"}
        end

      {:error, _} ->
        {:error, :backend_url_blocked, "backend.url bloqueada por política anti-SSRF"}
    end
  end

  defp place_files_atomically(id, version, tgz_bytes, staging_dir) do
    ver_dir = WallyWest.PluginHost.plugin_version_dir(id, version)
    tgz_path = WallyWest.PluginHost.package_tgz_path(id, version)
    tgz_tmp = "#{tgz_path}.tmp.#{System.unique_integer([:positive])}"

    with :ok <- File.mkdir_p(Path.dirname(ver_dir)),
         :ok <- File.chmod(Path.dirname(ver_dir), 0o700),
         :ok <- File.mkdir_p(Path.dirname(tgz_path)),
         :ok <- File.chmod(Path.dirname(tgz_path), 0o700),
         :ok <- write_0600(tgz_tmp, tgz_bytes),
         :ok <- File.rename(tgz_tmp, tgz_path),
         _ <- File.rm_rf(ver_dir),
         :ok <- File.rename(staging_dir, ver_dir) do
      :ok
    else
      _ ->
        _ = File.rm(tgz_tmp)
        _ = File.rm_rf(staging_dir)
        {:error, 500, :invalid_package, "falha ao persistir arquivos do plugin", []}
    end
  end

  defp write_0600(path, content) do
    case :file.open(path, [:write, :raw, :exclusive, :binary]) do
      {:ok, io} ->
        try do
          :ok = File.chmod(path, 0o600)
          :ok = :file.write(io, content)
        after
          _ = :file.close(io)
        end

      err ->
        err
    end
  end

  defp acquire_id_lock(id) do
    case :ets.insert_new(@plugins_table, {{:install_lock, id}, self()}) do
      true -> :ok
      false -> {:error, :install_in_progress}
    end
  end

  defp release_id_lock(id) do
    :ets.delete(@plugins_table, {:install_lock, id})
    :ok
  end

  defp build_actor(ctx, claimed) do
    base = WallyWest.Audit.actor_from_ctx(ctx)

    cond do
      is_binary(claimed) and String.trim(claimed) != "" and is_map(base) ->
        Map.put(base, "claimed_actor", String.slice(String.trim(claimed), 0, 80))

      is_binary(claimed) and String.trim(claimed) != "" ->
        %{"actor" => base, "claimed_actor" => String.slice(String.trim(claimed), 0, 80)}

      true ->
        base
    end
  end

  defp audit_rejected(actor, id, code) do
    WallyWest.Audit.record(actor, "plugin.package.rejected", "plugin", id, nil, to_string(code))
  end

  defp error_http_status(:package_too_large), do: 413
  defp error_http_status(:package_unpacked_too_large), do: 413
  defp error_http_status(:too_many_files), do: 413
  defp error_http_status(:file_too_large), do: 413
  defp error_http_status(:manifest_invalid), do: 422
  defp error_http_status(:permission_unknown), do: 422
  defp error_http_status(:permission_reserved), do: 422
  defp error_http_status(:package_sha256_mismatch), do: 422
  defp error_http_status(:asset_sha256_mismatch), do: 422
  defp error_http_status(:asset_unsafe_content), do: 422
  defp error_http_status(:asset_contains_secret), do: 422
  defp error_http_status(:backend_url_blocked), do: 422
  defp error_http_status(:https_required), do: 422
  defp error_http_status(_), do: 400

  defp error_message(:package_unpacked_too_large), do: "pacote descompactado excede 20 MiB"
  defp error_message(:too_many_files), do: "pacote excede o limite de 200 arquivos"
  defp error_message(:file_too_large), do: "arquivo excede o tamanho máximo permitido"

  defp error_message(:forbidden_entry_type),
    do: "entrada proibida no tarball (symlink/hardlink/dispositivo/FIFO)"

  defp error_message(:path_traversal), do: "caminho ilegal ou traversal detectado no tarball"
  defp error_message(:unlisted_file), do: "arquivo no pacote não listado no manifesto"
  defp error_message(:asset_sha256_mismatch), do: "SHA-256 de asset não confere com o manifesto"

  defp error_message(:asset_unsafe_content),
    do: "conteúdo inseguro ou magic bytes inválidos em asset"

  defp error_message(:asset_contains_secret), do: "possível segredo detectado no bundle do plugin"
  defp error_message(:permission_reserved), do: "permissão reservada não disponível na v1.2.2"
  defp error_message(:permission_unknown), do: "permissão desconhecida no manifesto"
  defp error_message(:manifest_invalid), do: "wally-plugin.json inválido"
  defp error_message(:backend_url_blocked), do: "backend.url bloqueada"
  defp error_message(_), do: "pacote .tgz inválido"
end
