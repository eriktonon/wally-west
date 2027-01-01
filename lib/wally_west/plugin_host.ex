defmodule WallyWest.PluginHost do
  @moduledoc """
  GenServer dono das 4 tabelas ETS públicas do SDK de plugins (`:wally_west_plugins`,
  `:wally_west_plugin_breaker`, `:wally_west_plugin_delegations`, `:wally_west_plugin_rate`),
  persistência atômica de `<data_dir>/plugins.json` (`0600`), rotação STS e health checks
  periódicos (ADR-119 §4, §6, §7, §8.3, §13).
  """

  use GenServer
  require Logger

  @plugins_table :wally_west_plugins
  @breaker_table :wally_west_plugin_breaker
  @delegations_table :wally_west_plugin_delegations
  @rate_table :wally_west_plugin_rate
  @kv_registry_key "plugins:registry_json"

  @tick_ms 30_000
  @reverify_interval_s 900
  @highest_seen_ttl_s 90 * 86_400
  @max_plugins 50
  @max_inflight_per_plugin 64
  @max_delegations_global 10_000
  @max_delegations_per_plugin 500
  @max_delegations_per_sub 50
  @max_jti_uses 200
  @breaker_window_s 30
  @breaker_open_s 30
  @breaker_min_failures 5
  @breaker_min_distinct_subs 3
  @webhook_overlap_s 86_400

  @dummy_salt <<1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16>>
  @dummy_hash :crypto.hash(:sha256, @dummy_salt <> "wally_plg_00000000_dummy_constant_time")
              |> Base.encode16(case: :lower)

  # --- Public Config Helpers ---

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  def disabled_by_env? do
    case System.get_env("WALLY_PLUGINS_DISABLED") do
      val when is_binary(val) -> String.downcase(String.trim(val)) in ["1", "true", "yes"]
      _ -> false
    end
  end

  def allow_trusted? do
    case System.get_env("WALLY_PLUGIN_ALLOW_TRUSTED") do
      val when is_binary(val) -> String.downcase(String.trim(val)) in ["1", "true", "yes"]
      _ -> false
    end
  end

  def install_enabled? do
    case System.get_env("WALLY_PLUGINS_INSTALL_ENABLED") do
      nil -> true
      val -> String.downcase(String.trim(val)) not in ["0", "false", "no", "off"]
    end
  end

  def data_dir do
    store = Application.get_env(:wally_west, :store_path)

    if is_binary(store) and store != "" do
      Path.dirname(store)
    else
      "tmp"
    end
  end

  def bundled_dir do
    case Application.get_env(:wally_west, :bundled_plugins_dir) do
      dir when is_binary(dir) and dir != "" ->
        dir

      _ ->
        priv_candidate =
          case :code.priv_dir(:wally_west) do
            {:error, _} -> nil
            priv_charlist -> Path.join(to_string(priv_charlist), "bundled-plugins")
          end

        if is_binary(priv_candidate) and File.dir?(priv_candidate) do
          priv_candidate
        else
          Path.expand("priv/bundled-plugins")
        end
    end
  end

  def seed_bundled_enabled? do
    cond do
      disabled_by_env?() ->
        false

      is_boolean(Application.get_env(:wally_west, :seed_bundled_plugins)) ->
        Application.get_env(:wally_west, :seed_bundled_plugins)

      not is_nil(System.get_env("WALLY_SEED_BUNDLED_PLUGINS")) ->
        String.downcase(String.trim(System.get_env("WALLY_SEED_BUNDLED_PLUGINS"))) in [
          "1",
          "true",
          "yes"
        ]

      mix_test_env?() ->
        false

      WallyWest.Storage.postgres?() ->
        is_nil(fetch_registry_from_postgres())

      true ->
        not File.exists?(plugins_json_path())
    end
  end

  defp mix_test_env? do
    Code.ensure_loaded?(Mix) and function_exported?(Mix, :env, 0) and
      apply(Mix, :env, []) == :test
  end

  def plugins_json_path, do: Path.join(data_dir(), "plugins.json")
  def packages_dir, do: Path.join(data_dir(), "plugin-packages")
  def plugins_dir, do: Path.join(data_dir(), "plugins")

  def plugin_version_dir(id, version) do
    Path.join([plugins_dir(), id, version])
  end

  def package_tgz_path(id, version) do
    Path.join(packages_dir(), "#{id}-#{version}.tgz")
  end

  def list_bundled_catalog do
    ensure_tables()

    if disabled_by_env?() do
      []
    else
      read_valid_bundled_packages()
      |> Enum.map(fn %{manifest: manifest, pkg_sha256: sha} ->
        id = manifest["id"]
        rec_res = lookup_record(id)

        %{
          "id" => id,
          "version" => manifest["version"],
          "title" => manifest["title"],
          "description" => manifest["description"],
          "vendor" => manifest["vendor"],
          "permissions_requested" => manifest["permissions"] || [],
          "extensions" =>
            Enum.map(
              manifest["extensions"] || [],
              &Map.take(&1, ["point", "id", "title", "icon", "path", "menu", "size"])
            ),
          "pkg_sha256" => sha,
          "installed" => match?({:ok, _}, rec_res),
          "state" =>
            case rec_res do
              {:ok, r} -> r["state"]
              :error -> "not_installed"
            end
        }
      end)
      |> Enum.sort_by(& &1["id"])
    end
  end

  def install_bundled(id, ctx, opts \\ [])

  def install_bundled(id, ctx, opts) when is_binary(id) do
    ensure_tables()

    if disabled_by_env?() do
      {:error, 404, :plugin_not_found, "plugin nativo não encontrado no catálogo", []}
    else
      clean_id = String.trim(id)

      case Enum.find(read_valid_bundled_packages(), &(&1.manifest["id"] == clean_id)) do
        %{bytes: bytes, pkg_sha256: sha} ->
          install_opts =
            opts
            |> Keyword.put(:bundled, true)
            |> Keyword.put(:initial_state, "disabled")

          WallyWest.PluginPackages.install_from_tgz(bytes, sha, ctx, install_opts)

        nil ->
          {:error, 404, :plugin_not_found, "plugin nativo não encontrado no catálogo", []}
      end
    end
  end

  def install_bundled(_, _, _),
    do: {:error, 404, :plugin_not_found, "plugin nativo não encontrado no catálogo", []}

  @doc """
  Alias de `install_package/3` para instalação de pacote `.tgz` com validação de assinatura Ed25519
  (`WallyWest.PluginOci.verify_package_signature/3`) prévia à extração do tarball.
  """
  def install(tgz_bytes, expected_sha256, opts \\ []) when is_list(opts) do
    install_package(tgz_bytes, expected_sha256, opts)
  end

  def install_package(tgz_bytes, expected_sha256, ctx, opts)
      when (is_map(ctx) or is_nil(ctx)) and is_list(opts) do
    install_package(tgz_bytes, expected_sha256, Keyword.put(opts, :ctx, ctx))
  end

  @doc """
  Instala ou atualiza um pacote `.tgz` validando SHA-256 e assinatura Ed25519 ANTES de descompactar
  qualquer byte, gravando `"signature_verified"`, `"signer_key_id"` e `"oci_ref"` no registro instalado.
  """
  def install_package(tgz_bytes, expected_sha256, opts \\ [])

  def install_package(tgz_bytes, expected_sha256, opts)
      when is_binary(tgz_bytes) and is_binary(expected_sha256) and is_list(opts) do
    ensure_tables()
    ctx = Keyword.get(opts, :ctx)
    actor = build_install_actor(ctx, Keyword.get(opts, :claimed_actor))
    expected = String.downcase(String.trim(expected_sha256))

    cond do
      disabled_by_env?() ->
        {:error, 404, :plugin_not_found, "SDK de plugins desabilitado", []}

      not install_enabled?() ->
        {:error, 403, :install_disabled_by_operator,
         "instalação de plugins desabilitada por WALLY_PLUGINS_INSTALL_ENABLED=0", []}

      not Regex.match?(~r/\A[0-9a-f]{64}\z/, expected) ->
        WallyWest.Audit.record(
          actor,
          "plugin.package.rejected",
          "plugin",
          "unknown",
          nil,
          "bad_request"
        )

        {:error, 400, :bad_request, "X-Wally-Package-Sha256 deve ser SHA-256 hex de 64 chars", []}

      true ->
        actual_sha = :crypto.hash(:sha256, tgz_bytes) |> Base.encode16(case: :lower)

        if not Plug.Crypto.secure_compare(actual_sha, expected) do
          WallyWest.Audit.record(
            actor,
            "plugin.package.rejected",
            "plugin",
            "unknown",
            nil,
            "package_sha256_mismatch"
          )

          {:error, 422, :package_sha256_mismatch,
           "SHA-256 do pacote não confere com o digest esperado", []}
        else
          case WallyWest.PluginOci.verify_package_signature(tgz_bytes, actual_sha, opts) do
            {:ok, %{verified: verified_bool, signer_key_id: kid}} ->
              provenance = %{
                "signature_verified" => verified_bool == true,
                "signer_key_id" => kid,
                "oci_ref" => Keyword.get(opts, :oci_ref)
              }

              :ets.insert(@plugins_table, {{:pending_provenance, actual_sha}, provenance})

              try do
                case WallyWest.PluginPackages.install_from_tgz(tgz_bytes, actual_sha, ctx, opts) do
                  {:ok, 200, summary} ->
                    {:ok, updated_summary} =
                      GenServer.call(
                        __MODULE__,
                        {:attach_provenance, summary["id"], actual_sha, provenance},
                        10_000
                      )

                    {:ok, 200, updated_summary}

                  other ->
                    other
                end
              after
                :ets.delete(@plugins_table, {:pending_provenance, actual_sha})
              end

            {:error, :signature_required} ->
              WallyWest.Audit.record(
                actor,
                "plugin.package.rejected",
                "plugin",
                "unknown",
                nil,
                "signature_required"
              )

              {:error, 422, :signature_required,
               "assinatura Ed25519 obrigatória para instalação de pacotes de plugins", []}

            {:error, code} ->
              WallyWest.Audit.record(
                actor,
                "plugin.package.rejected",
                "plugin",
                "unknown",
                nil,
                to_string(code)
              )

              {:error, 422, :invalid_package_signature,
               "assinatura Ed25519 do pacote inválida ou não confiável", []}
          end
        end
    end
  end

  def install_package(_, _, _),
    do: {:error, 400, :bad_request, "pacote .tgz ou SHA-256 inválido", []}

  def install_from_oci(oci_ref, ctx, opts)
      when (is_map(ctx) or is_nil(ctx)) and is_list(opts) do
    install_from_oci(oci_ref, Keyword.put(opts, :ctx, ctx))
  end

  @doc """
  Faz pull de um artefato OCI pinado por `@sha256:<64-hex>` (`WallyWest.PluginOci.pull_package_tarball/2`),
  valida assinatura Ed25519 e instala o pacote gravando `"oci_ref"`.
  """
  def install_from_oci(oci_ref, opts \\ [])

  def install_from_oci(oci_ref, opts) when is_binary(oci_ref) and is_list(opts) do
    ensure_tables()
    ctx = Keyword.get(opts, :ctx)
    actor = build_install_actor(ctx, Keyword.get(opts, :claimed_actor))

    cond do
      disabled_by_env?() ->
        {:error, 404, :plugin_not_found, "SDK de plugins desabilitado", []}

      not install_enabled?() ->
        {:error, 403, :install_disabled_by_operator,
         "instalação de plugins desabilitada por WALLY_PLUGINS_INSTALL_ENABLED=0", []}

      true ->
        case WallyWest.PluginOci.pull_package_tarball(oci_ref, opts) do
          {:ok, pulled} ->
            expected_sha = Keyword.get(opts, :expected_sha256) || pulled.pkg_sha256

            merged_opts =
              opts
              |> Keyword.put(:oci_ref, pulled.oci_ref)
              |> maybe_put_opt(:signature, pulled.signature)
              |> maybe_put_opt(:key_id, pulled.key_id)

            install_package(pulled.tgz_bytes, expected_sha, merged_opts)

          {:error, reason} ->
            WallyWest.Audit.record(
              actor,
              "plugin.package.rejected",
              "plugin",
              "unknown",
              nil,
              to_string(reason)
            )

            {:error, oci_error_status(reason), reason, oci_error_message(reason), []}
        end
    end
  end

  def install_from_oci(_, _),
    do: {:error, 422, :invalid_oci_ref, "referência OCI inválida", []}

  defp maybe_put_opt(opts, key, val) do
    case Keyword.get(opts, key) do
      existing when is_binary(existing) and existing != "" -> opts
      _ -> if(is_binary(val) and val != "", do: Keyword.put(opts, key, val), else: opts)
    end
  end

  defp build_install_actor(nil, claimed) do
    if is_binary(claimed) and String.trim(claimed) != "" do
      String.slice(String.trim(claimed), 0, 80)
    else
      "system"
    end
  end

  defp build_install_actor(ctx, claimed) do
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

  defp oci_error_status(:package_too_large), do: 413
  defp oci_error_status(:unpinned_oci_digest), do: 422
  defp oci_error_status(:invalid_oci_ref), do: 422
  defp oci_error_status(:oci_registry_blocked), do: 422
  defp oci_error_status(:https_required), do: 422
  defp oci_error_status(:invalid_oci_manifest), do: 422
  defp oci_error_status(:oci_layer_not_found), do: 422
  defp oci_error_status(:oci_manifest_digest_mismatch), do: 422
  defp oci_error_status(:oci_blob_digest_mismatch), do: 422
  defp oci_error_status(:oci_unauthorized), do: 502
  defp oci_error_status(:oci_forbidden), do: 502
  defp oci_error_status(:oci_not_found), do: 404
  defp oci_error_status(_), do: 502

  defp oci_error_message(:unpinned_oci_digest),
    do: "referência OCI exige digest imutável @sha256:<64-hex>"

  defp oci_error_message(:invalid_oci_ref), do: "referência OCI inválida"

  defp oci_error_message(:oci_registry_blocked),
    do: "registro OCI bloqueado por política anti-SSRF"

  defp oci_error_message(:https_required),
    do: "registro OCI público exige transporte https://"

  defp oci_error_message(:package_too_large),
    do: "blob OCI do pacote excede o limite de 16 MiB"

  defp oci_error_message(:oci_manifest_digest_mismatch),
    do: "SHA-256 do manifesto OCI não confere com o digest pinado"

  defp oci_error_message(:oci_blob_digest_mismatch),
    do: "SHA-256 do blob .tgz não confere com o digest declarado na layer OCI"

  defp oci_error_message(:oci_layer_not_found),
    do: "manifesto OCI não contém layer .tgz compatível"

  defp oci_error_message(:oci_not_found),
    do: "artefato OCI não encontrado no registro"

  defp oci_error_message(:oci_unauthorized),
    do: "falha de autenticação no registro OCI"

  defp oci_error_message(_), do: "falha ao baixar pacote do registro OCI"

  # --- Read API (direto da ETS, sem passar pelo GenServer) ---

  def list(is_admin? \\ false) do
    ensure_tables()

    if disabled_by_env?() do
      []
    else
      all_records()
      |> Enum.filter(fn rec -> is_admin? or rec["state"] == "enabled" end)
      |> Enum.sort_by(& &1["id"])
      |> Enum.map(&public_summary(&1, is_admin?))
    end
  end

  def get(id, is_admin? \\ false) when is_binary(id) do
    ensure_tables()

    if disabled_by_env?() do
      {:error, :plugin_not_found}
    else
      case lookup_record(id) do
        {:ok, rec} ->
          if is_admin? or rec["state"] == "enabled" do
            summary = public_summary(rec, is_admin?)
            {:ok, if(is_admin?, do: enrich_admin_backend_summary(summary, rec), else: summary)}
          else
            {:error, :plugin_not_found}
          end

        :error ->
          {:error, :plugin_not_found}
      end
    end
  end

  def get_record(id) when is_binary(id) do
    ensure_tables()
    lookup_record(id)
  end

  def enabled_records do
    ensure_tables()

    if disabled_by_env?() do
      []
    else
      all_records() |> Enum.filter(&(&1["state"] == "enabled"))
    end
  end

  def registry do
    ensure_tables()

    plugins =
      if disabled_by_env?() do
        []
      else
        enabled_records()
        |> Enum.sort_by(& &1["id"])
        |> Enum.map(&registry_entry/1)
      end

    %{"sdk" => "1", "plugins" => plugins}
  end

  @doc """
  Lookup de asset estático exclusivamente no mapa do manifesto em ETS (E-08, T-17).
  Nunca resolve caminho do cliente diretamente no filesystem.
  """
  def lookup_asset(id, pkg_sha, rel_path)
      when is_binary(id) and is_binary(pkg_sha) and is_binary(rel_path) do
    ensure_tables()

    with false <- disabled_by_env?(),
         {:ok, rec} <- lookup_record(id),
         true <- rec["state"] == "enabled",
         true <- Plug.Crypto.secure_compare(rec["pkg_sha256"] || "", pkg_sha),
         [{_, asset_map}] <- :ets.lookup(@plugins_table, {:asset_map, id, rec["version"]}),
         {:ok, meta} <- Map.fetch(asset_map, rel_path) do
      full_path =
        Path.join([plugin_version_dir(id, rec["version"]) | String.split(rel_path, "/")])

      verify_and_read_asset(rec, rel_path, full_path, meta)
    else
      _ -> {:error, :not_found}
    end
  end

  def lookup_asset(_, _, _), do: {:error, :not_found}

  @doc """
  Retorna os metadados para gerar `shell.html` de um plugin `enabled` cujo `pkg_sha` bate.
  """
  def lookup_shell(id, pkg_sha) when is_binary(id) and is_binary(pkg_sha) do
    ensure_tables()

    with false <- disabled_by_env?(),
         {:ok, rec} <- lookup_record(id),
         true <- rec["state"] == "enabled",
         true <- is_map(rec["manifest"]["frontend"]),
         true <- Plug.Crypto.secure_compare(rec["pkg_sha256"] || "", pkg_sha) do
      manifest_id = rec["id"]
      manifest_sha = rec["pkg_sha256"]
      entry = rec["manifest"]["frontend"]["entry"]
      styles = rec["manifest"]["frontend"]["styles"] || []

      {:ok,
       %{
         id: manifest_id,
         pkg_sha256: manifest_sha,
         entry: entry,
         styles: styles,
         html: render_shell_html(manifest_id, manifest_sha, entry, styles)
       }}
    else
      _ -> {:error, :not_found}
    end
  end

  def lookup_shell(_, _), do: {:error, :not_found}

  defp render_shell_html(id, sha, entry, styles) do
    style_links =
      Enum.map_join(styles, "\n", fn st ->
        ~s(<link rel="stylesheet" href="/plugin-assets/#{id}/#{sha}/#{st}">)
      end)

    """
    <!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><title>plugin</title>
    <link rel="stylesheet" href="/sdk/wally-plugin-ui.css">
    #{style_links}
    </head><body>
    <script src="/sdk/wally-plugin-sdk.js"></script>
    <script src="/plugin-assets/#{id}/#{sha}/#{entry}"></script>
    </body></html>
    """
  end

  # --- API Key & OBO (ETS direto, E-04 / E-14) ---

  def verify_api_key(token, remote_ip_str) when is_binary(token) do
    ensure_tables()

    cond do
      disabled_by_env?() ->
        {:error, 401, :unauthorized}

      not check_rate({:apikey_fail_ip, remote_ip_str}, 20, 10) ->
        {:error, 429, :rate_limited}

      true ->
        case parse_api_key_prefix(token) do
          {:ok, prefix} ->
            case :ets.lookup(@plugins_table, {:api_key_prefix, prefix}) do
              [{_, plugin_id}] ->
                case lookup_record(plugin_id) do
                  {:ok, rec} ->
                    verify_record_api_key(rec, token, remote_ip_str)

                  :error ->
                    constant_time_dummy_compare(token)
                    consume_rate({:apikey_fail_ip, remote_ip_str}, 20, 10)
                    {:error, 401, :unauthorized}
                end

              [] ->
                constant_time_dummy_compare(token)
                consume_rate({:apikey_fail_ip, remote_ip_str}, 20, 10)
                {:error, 401, :unauthorized}
            end

          :error ->
            constant_time_dummy_compare(token)
            consume_rate({:apikey_fail_ip, remote_ip_str}, 20, 10)
            {:error, 401, :unauthorized}
        end
    end
  end

  def record_delegation(jti, plugin_id, ctx_snapshot, perms, exp)
      when is_binary(jti) and is_binary(plugin_id) and is_map(ctx_snapshot) and is_list(perms) do
    ensure_tables()
    sub = WallyWest.PluginSts.opaque_sub(ctx_snapshot)
    now = now_unix()
    expires_at = exp + 60

    enforce_delegation_caps(plugin_id, sub, now)

    entry = {
      jti,
      plugin_id,
      sub,
      ctx_snapshot,
      perms,
      expires_at,
      now,
      0
    }

    :ets.insert(@delegations_table, entry)
    :ok
  end

  def lookup_delegation(jwt_token, expected_plugin_id)
      when is_binary(jwt_token) and is_binary(expected_plugin_id) do
    ensure_tables()
    expected_aud = "plugin:#{expected_plugin_id}"
    now = now_unix()

    with {:ok, claims} <- WallyWest.PluginSts.verify_token(jwt_token, expected_aud, now),
         jti when is_binary(jti) <- claims["jti"],
         [{^jti, ^expected_plugin_id, sub, ctx_snapshot, perms, expires_at, _created_at, uses}] <-
           :ets.lookup(@delegations_table, jti),
         true <- expires_at > now,
         true <- uses < @max_jti_uses do
      _ = :ets.update_counter(@delegations_table, jti, {8, 1})
      {:ok, %{jti: jti, sub: sub, ctx_snapshot: ctx_snapshot, perms: perms}}
    else
      _ -> {:error, :invalid_obo}
    end
  end

  def lookup_delegation(_, _), do: {:error, :invalid_obo}

  def purge_delegations(plugin_id) when is_binary(plugin_id) do
    ensure_tables()

    :ets.select_delete(@delegations_table, [
      {{:_, :"$1", :_, :_, :_, :_, :_, :_}, [{:==, :"$1", plugin_id}], [true]}
    ])

    :ok
  end

  # --- Rate Limiting & Concurrency (ETS direto) ---

  @doc """
  Verifica e consome 1 token em janela fixa/balde simples em ETS.
  Retorna `true` se permitido, `false` se excedido.
  """
  def allow_rate?(key, limit, window_s) when is_integer(limit) and is_integer(window_s) do
    ensure_tables()
    now = now_unix()
    bucket = div(now, window_s)
    ets_key = {key, bucket}
    count = :ets.update_counter(@rate_table, ets_key, {2, 1}, {ets_key, 0, now + window_s * 2})
    count <= limit
  end

  defp check_rate(key, limit, window_s) do
    now = now_unix()
    bucket = div(now, window_s)

    case :ets.lookup(@rate_table, {key, bucket}) do
      [{_, count, _}] -> count < limit
      [] -> true
    end
  end

  defp consume_rate(key, _limit, window_s) do
    now = now_unix()
    bucket = div(now, window_s)
    ets_key = {key, bucket}
    _ = :ets.update_counter(@rate_table, ets_key, {2, 1}, {ets_key, 0, now + window_s * 2})
    :ok
  end

  def acquire_inflight(plugin_id) when is_binary(plugin_id) do
    ensure_tables()
    key = {:inflight, plugin_id}
    n = :ets.update_counter(@plugins_table, key, {2, 1}, {key, 0})

    if n <= @max_inflight_per_plugin do
      :ok
    else
      _ = :ets.update_counter(@plugins_table, key, {2, -1})
      {:error, :rate_limited}
    end
  end

  def release_inflight(plugin_id) when is_binary(plugin_id) do
    ensure_tables()
    key = {:inflight, plugin_id}
    _ = :ets.update_counter(@plugins_table, key, {2, -1, 0, 0}, {key, 0})
    :ok
  end

  # --- Circuit Breaker (ETS direto, E-11 / T-19) ---

  def breaker_state(plugin_id) when is_binary(plugin_id) do
    ensure_tables()

    case :ets.lookup(@breaker_table, plugin_id) do
      [{^plugin_id, info}] -> info
      [] -> default_breaker_info()
    end
  end

  def breaker_allow?(plugin_id) when is_binary(plugin_id) do
    ensure_tables()
    now = now_unix()
    info = breaker_state(plugin_id)

    case info.circuit do
      "closed" ->
        :ok

      "open" ->
        if now - info.opened_at >= @breaker_open_s do
          next = %{info | circuit: "half_open", half_open_probe: true}
          :ets.insert(@breaker_table, {plugin_id, next})
          :ok
        else
          retry_after = max(@breaker_open_s - (now - info.opened_at), 1)
          {:error, :open, retry_after}
        end

      "half_open" ->
        if info.half_open_probe do
          {:error, :open, 5}
        else
          next = %{info | half_open_probe: true}
          :ets.insert(@breaker_table, {plugin_id, next})
          :ok
        end
    end
  end

  def breaker_record_success(plugin_id) when is_binary(plugin_id) do
    ensure_tables()
    info = breaker_state(plugin_id)
    was_open? = info.circuit in ["open", "half_open"]

    next = %{
      info
      | circuit: "closed",
        failures: [],
        opened_at: nil,
        half_open_probe: false
    }

    :ets.insert(@breaker_table, {plugin_id, next})

    if was_open? do
      WallyWest.Audit.record("system", "plugin.circuit.close", "plugin", plugin_id, nil, nil)
    end

    :ok
  end

  @doc """
  Registra falha elegível do circuit breaker (apenas timeout, erro de conexão ou 502/503/504).
  NUNCA chamar para 500 aplicacional ou 4xx (E-11 / T-19).
  """
  def breaker_record_failure(plugin_id, sub) when is_binary(plugin_id) and is_binary(sub) do
    ensure_tables()
    now = now_unix()
    info = breaker_state(plugin_id)
    cutoff = now - @breaker_window_s

    recent =
      [{now, sub} | info.failures]
      |> Enum.filter(fn {ts, _} -> ts >= cutoff end)
      |> Enum.take(100)

    distinct_subs = recent |> Enum.map(&elem(&1, 1)) |> Enum.uniq() |> length()

    should_open? =
      info.circuit == "half_open" or
        (length(recent) >= @breaker_min_failures and distinct_subs >= @breaker_min_distinct_subs)

    if should_open? do
      was_closed? = info.circuit != "open"

      next = %{
        info
        | circuit: "open",
          failures: recent,
          opened_at: now,
          half_open_probe: false
      }

      :ets.insert(@breaker_table, {plugin_id, next})

      if was_closed? do
        WallyWest.Audit.record("system", "plugin.circuit.open", "plugin", plugin_id, nil, nil)
      end
    else
      :ets.insert(@breaker_table, {plugin_id, %{info | failures: recent}})
    end

    :ok
  end

  # --- Write API (serializada no GenServer) ---

  def commit_installed(record, asset_map, audit_info) do
    GenServer.call(__MODULE__, {:commit_installed, record, asset_map, audit_info}, 15_000)
  end

  def mark_bundled(id) when is_binary(id) do
    GenServer.call(__MODULE__, {:mark_bundled, id}, 10_000)
  end

  def enable(id, params, actor) do
    GenServer.call(__MODULE__, {:enable, id, params, actor}, 15_000)
  end

  def disable(id, actor) do
    GenServer.call(__MODULE__, {:disable, id, actor}, 10_000)
  end

  def uninstall(id, actor) do
    GenServer.call(__MODULE__, {:uninstall, id, actor}, 10_000)
  end

  def rotate_credential(id, kind, actor) do
    GenServer.call(__MODULE__, {:rotate_credential, id, kind, actor}, 10_000)
  end

  def revoke_api_key(id, actor) do
    GenServer.call(__MODULE__, {:revoke_api_key, id, actor}, 10_000)
  end

  def rotate_sts(opts, actor) do
    GenServer.call(__MODULE__, {:rotate_sts, opts, actor}, 10_000)
  end

  def mark_invalid(id, reason) do
    if Process.whereis(__MODULE__) do
      GenServer.cast(__MODULE__, {:mark_invalid, id, reason})
    end

    :ok
  end

  def pause_webhooks(id, actor \\ "system") do
    if Process.whereis(__MODULE__) do
      GenServer.cast(__MODULE__, {:pause_webhooks, id, actor})
    end

    :ok
  end

  def highest_seen_version(id) when is_binary(id) do
    ensure_tables()
    now = now_unix()

    case :ets.lookup(@plugins_table, {:highest_seen, id}) do
      [{_, {ver, ts}}] when now - ts <= @highest_seen_ttl_s -> ver
      _ -> nil
    end
  end

  def plugin_count do
    ensure_tables()
    length(all_records())
  end

  def max_plugins, do: @max_plugins

  @doc """
  Serializa `plugins.json` para backup removendo `webhook_secret` e `webhook_secret_prev` (E-15).
  """
  def backup_plugins_json do
    ensure_tables()
    records = all_records() |> Enum.sort_by(& &1["id"])

    sanitized =
      Enum.map(records, fn rec ->
        rec
        |> Map.put("webhook_secret", nil)
        |> Map.put("webhook_secret_prev", nil)
        |> Map.put("webhook_prev_expires_at", nil)
        |> Map.put("needs_credentials_rotate", is_map(rec["manifest"]["backend"]))
      end)

    Jason.encode!(%{"v" => 1, "plugins" => sanitized, "highest_seen" => export_highest_seen()},
      pretty: true
    ) <>
      "\n"
  end

  @doc """
  Regrava `plugins.json` cifrando todos os `webhook_secret` e `webhook_secret_prev`
  em memória com a `WALLY_MASTER_KEY` atual.
  Retorna `{:ok, count}` (ou `{:ok, 0}` se `PluginHost` não estiver rodando).
  """
  def rekey_secrets do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, :rekey_secrets, 15_000)
    else
      {:ok, 0}
    end
  end

  @doc """
  Limpa o cache ETS em memória e recarrega/reconcilia `plugins.json` do disco.
  """
  def reload do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, :reload, 15_000)
    else
      :ok
    end
  end

  def reload_from_storage do
    if Process.whereis(__MODULE__) && Process.whereis(__MODULE__) != self() do
      GenServer.call(__MODULE__, :reload_from_storage, 15_000)
    else
      :ok
    end
  end

  def reset do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, :reset, 10_000)
    else
      :ok
    end
  end

  # --- GenServer Callbacks ---

  @impl true
  def init(:ok) do
    ensure_tables()
    _ = File.mkdir_p(plugins_dir())
    _ = File.chmod(plugins_dir(), 0o700)
    _ = File.mkdir_p(packages_dir())
    _ = File.chmod(packages_dir(), 0o700)
    WallyWest.PluginPackageExtract.sweep_staging(plugins_dir())

    {:ok, _} = WallyWest.PluginSts.load_or_init!()
    load_and_reconcile_plugins()

    schedule_tick()
    {:ok, %{}}
  end

  @impl true
  def handle_call({:commit_installed, raw_record, asset_map, audit_info}, _from, state) do
    id = raw_record["id"]
    version = raw_record["version"]
    pkg_sha = raw_record["pkg_sha256"]
    old = lookup_record(id)
    now = now_unix()

    provenance =
      case :ets.lookup(@plugins_table, {:pending_provenance, pkg_sha}) do
        [{_, prov}] when is_map(prov) ->
          prov

        _ ->
          %{
            "signature_verified" => raw_record["signature_verified"] == true,
            "signer_key_id" => raw_record["signer_key_id"],
            "oci_ref" => raw_record["oci_ref"]
          }
      end

    record = Map.merge(raw_record, provenance)

    :ets.insert(@plugins_table, {{:plugin, id}, record})
    :ets.insert(@plugins_table, {{:asset_map, id, version}, asset_map})
    :ets.insert(@plugins_table, {{:highest_seen, id}, {version, now}})
    index_api_key(record)

    if record["state"] != "enabled" do
      purge_delegations(id)
    end

    # Retém no máximo 2 versões em disco (atual + 1 anterior)
    mirror_local_pkg_to_postgres(id, version)
    prune_old_versions(record)
    persist_plugins_json!()

    before_h =
      case old do
        {:ok, r} -> record_hash(r)
        :error -> nil
      end

    after_h = record_hash(record)
    actor = Map.get(audit_info, :actor, "system")

    case audit_info[:kind] do
      :upgrade ->
        WallyWest.Audit.record(actor, "plugin.upgrade", "plugin", id, before_h, after_h)

        if record["needs_reconsent"] do
          WallyWest.Audit.record(
            actor,
            "plugin.reconsent.required",
            "plugin",
            id,
            before_h,
            after_h
          )
        end

      :downgrade ->
        WallyWest.Audit.record(actor, "plugin.downgrade", "plugin", id, before_h, after_h)
        WallyWest.Audit.record(actor, "plugin.install", "plugin", id, before_h, after_h)

      _ ->
        WallyWest.Audit.record(actor, "plugin.install", "plugin", id, before_h, after_h)
    end

    {:reply, {:ok, public_summary(record, true)}, state}
  end

  def handle_call({:attach_provenance, id, pkg_sha, provenance}, _from, state) do
    case lookup_record(id) do
      {:ok, %{"pkg_sha256" => ^pkg_sha} = rec} ->
        updated =
          rec
          |> Map.put("signature_verified", provenance["signature_verified"] == true)
          |> Map.put("signer_key_id", provenance["signer_key_id"])
          |> then(fn r ->
            if is_binary(provenance["oci_ref"]) do
              Map.put(r, "oci_ref", provenance["oci_ref"])
            else
              r
            end
          end)

        if updated != rec do
          :ets.insert(@plugins_table, {{:plugin, id}, updated})
          persist_plugins_json!()
        end

        {:reply, {:ok, public_summary(updated, true)}, state}

      {:ok, rec} ->
        {:reply, {:ok, public_summary(rec, true)}, state}

      :error ->
        {:reply, {:error, :plugin_not_found}, state}
    end
  end

  def handle_call({:enable, id, params, actor}, _from, state) do
    case lookup_record(id) do
      :error ->
        {:reply, {:error, 404, :plugin_not_found, "plugin não encontrado"}, state}

      {:ok, %{"state" => "invalid"}} ->
        {:reply,
         {:error, 409, :plugin_not_enabled, "plugin em estado invalid; reinstale ou remova"},
         state}

      {:ok, rec} ->
        case do_enable(rec, params, actor) do
          {:ok, updated, revealed_creds} ->
            before_h = record_hash(rec)
            :ets.insert(@plugins_table, {{:plugin, id}, updated})
            index_api_key(updated)

            if rec["state"] == "enabled" and
                 (updated["granted"] != rec["granted"] or
                    updated["pipeline_scope"] != rec["pipeline_scope"]) do
              purge_delegations(id)
            end

            persist_plugins_json!()

            WallyWest.Audit.record(
              actor,
              "plugin.enable",
              "plugin",
              id,
              before_h,
              record_hash(updated)
            )

            if updated["isolation_effective"] == "trusted" do
              WallyWest.Audit.record(
                actor,
                "plugin.trusted.grant",
                "plugin",
                id,
                before_h,
                record_hash(updated)
              )
            end

            if revealed_creds != nil do
              WallyWest.Audit.record(
                actor,
                "plugin.credentials.reveal",
                "plugin",
                id,
                nil,
                record_hash(updated)
              )
            end

            resp =
              public_summary(updated, true)
              |> then(fn s ->
                if revealed_creds != nil, do: Map.put(s, "credentials", revealed_creds), else: s
              end)

            {:reply, {:ok, resp}, state}

          {:error, status, code, msg} ->
            {:reply, {:error, status, code, msg}, state}
        end
    end
  end

  def handle_call({:mark_bundled, id}, _from, state) do
    case lookup_record(id) do
      :error ->
        {:reply, {:error, :plugin_not_found}, state}

      {:ok, rec} ->
        next_state = if rec["state"] == "installed", do: "disabled", else: rec["state"]

        updated =
          rec
          |> Map.put("bundled", true)
          |> Map.put("pin_to_menu", rec["pin_to_menu"] == true)
          |> Map.put("state", next_state)

        :ets.insert(@plugins_table, {{:plugin, id}, updated})
        persist_plugins_json!()
        {:reply, {:ok, public_summary(updated, true)}, state}
    end
  end

  def handle_call({:disable, id, actor}, _from, state) do
    case lookup_record(id) do
      :error ->
        {:reply, {:error, 404, :plugin_not_found, "plugin não encontrado"}, state}

      {:ok, rec} ->
        before_h = record_hash(rec)
        updated = Map.put(rec, "state", "disabled")
        :ets.insert(@plugins_table, {{:plugin, id}, updated})
        purge_delegations(id)
        persist_plugins_json!()

        WallyWest.Audit.record(
          actor,
          "plugin.disable",
          "plugin",
          id,
          before_h,
          record_hash(updated)
        )

        {:reply, {:ok, public_summary(updated, true)}, state}
    end
  end

  def handle_call({:uninstall, id, actor}, _from, state) do
    case lookup_record(id) do
      :error ->
        {:reply, {:error, 404, :plugin_not_found, "plugin não encontrado"}, state}

      {:ok, rec} ->
        before_h = record_hash(rec)
        remove_api_key_index(rec)
        purge_delegations(id)
        :ets.delete(@plugins_table, {:plugin, id})
        :ets.delete(@breaker_table, id)
        :ets.insert(@plugins_table, {{:highest_seen, id}, {rec["version"], now_unix()}})

        _ = File.rm_rf(Path.join(plugins_dir(), id))
        _ = File.rm(package_tgz_path(id, rec["version"]))
        delete_pkg_from_postgres(id, rec["version"])
        _ = WallyWest.PluginStorage.purge_plugin(id)

        Enum.each(rec["previous"] || [], fn prev ->
          if is_binary(prev["version"]) do
            _ = File.rm(package_tgz_path(id, prev["version"]))
            delete_pkg_from_postgres(id, prev["version"])
          end
        end)

        persist_plugins_json!()
        WallyWest.Audit.record(actor, "plugin.uninstall", "plugin", id, before_h, nil)
        {:reply, :ok, state}
    end
  end

  def handle_call({:rotate_credential, id, kind, actor}, _from, state) do
    case lookup_record(id) do
      :error ->
        {:reply, {:error, 404, :plugin_not_found, "plugin não encontrado"}, state}

      {:ok, rec} ->
        if not is_map(rec["manifest"]["backend"]) do
          {:reply, {:error, 409, :plugin_not_enabled, "plugin não possui backend configurado"},
           state}
        else
          before_h = record_hash(rec)

          case kind do
            "api_key" ->
              remove_api_key_index(rec)
              {raw_key, key_meta} = generate_api_key()
              updated = Map.put(rec, "api_key", key_meta)
              :ets.insert(@plugins_table, {{:plugin, id}, updated})
              index_api_key(updated)
              persist_plugins_json!()

              WallyWest.Audit.record(
                actor,
                "plugin.credentials.rotate",
                "plugin",
                id,
                before_h,
                record_hash(updated)
              )

              WallyWest.Audit.record(
                actor,
                "plugin.credentials.reveal",
                "plugin",
                id,
                nil,
                record_hash(updated)
              )

              {:reply, {:ok, %{"kind" => "api_key", "api_key" => raw_key}}, state}

            "webhook_secret" ->
              new_secret = generate_webhook_secret()
              prev_secret = rec["webhook_secret"]
              prev_exp = if is_binary(prev_secret), do: now_unix() + @webhook_overlap_s, else: nil

              updated =
                rec
                |> Map.put("webhook_secret", new_secret)
                |> Map.put("webhook_secret_prev", prev_secret)
                |> Map.put("webhook_prev_expires_at", prev_exp)
                |> Map.put("needs_credentials_rotate", false)

              :ets.insert(@plugins_table, {{:plugin, id}, updated})
              persist_plugins_json!()

              WallyWest.Audit.record(
                actor,
                "plugin.credentials.rotate",
                "plugin",
                id,
                before_h,
                record_hash(updated)
              )

              WallyWest.Audit.record(
                actor,
                "plugin.credentials.reveal",
                "plugin",
                id,
                nil,
                record_hash(updated)
              )

              {:reply, {:ok, %{"kind" => "webhook_secret", "webhook_secret" => new_secret}},
               state}

            _ ->
              {:reply, {:error, 400, :bad_request, "kind deve ser api_key ou webhook_secret"},
               state}
          end
        end
    end
  end

  def handle_call({:revoke_api_key, id, actor}, _from, state) do
    case lookup_record(id) do
      :error ->
        {:reply, {:error, 404, :plugin_not_found, "plugin não encontrado"}, state}

      {:ok, rec} ->
        before_h = record_hash(rec)
        remove_api_key_index(rec)

        updated =
          case rec["api_key"] do
            meta when is_map(meta) ->
              Map.put(rec, "api_key", Map.put(meta, "revoked_at", iso_now()))

            _ ->
              rec
          end

        :ets.insert(@plugins_table, {{:plugin, id}, updated})
        purge_delegations(id)
        persist_plugins_json!()

        WallyWest.Audit.record(
          actor,
          "plugin.api_key.revoke",
          "plugin",
          id,
          before_h,
          record_hash(updated)
        )

        {:reply, :ok, state}
    end
  end

  def handle_call({:rotate_sts, opts, actor}, _from, state) do
    {:ok, res} = WallyWest.PluginSts.rotate!(opts)

    WallyWest.Audit.record(
      actor,
      "plugin.sts.rotate",
      "plugin_sts",
      res.active_kid,
      nil,
      Jason.encode!(%{revoked_previous: res.revoked_previous})
    )

    {:reply, {:ok, res}, state}
  end

  def handle_call(:rekey_secrets, _from, state) do
    records = all_records()

    count =
      Enum.reduce(records, 0, fn rec, acc ->
        c1 =
          if is_binary(rec["webhook_secret"]) and rec["webhook_secret"] != "", do: 1, else: 0

        c2 =
          if is_binary(rec["webhook_secret_prev"]) and rec["webhook_secret_prev"] != "",
            do: 1,
            else: 0

        acc + c1 + c2
      end)

    if count > 0 or File.regular?(plugins_json_path()) do
      persist_plugins_json!()
    end

    {:reply, {:ok, count}, state}
  end

  def handle_call(:reload, _from, state) do
    ensure_tables()
    :ets.delete_all_objects(@plugins_table)
    :ets.delete_all_objects(@breaker_table)
    :ets.delete_all_objects(@delegations_table)
    :ets.delete_all_objects(@rate_table)
    load_and_reconcile_plugins()
    {:reply, :ok, state}
  end

  def handle_call(:reload_from_storage, _from, state) do
    ensure_tables()

    :ets.select_delete(@plugins_table, [
      {{{:plugin, :_}, :_}, [], [true]},
      {{{:asset_map, :_, :_}, :_}, [], [true]},
      {{{:api_key_prefix, :_}, :_}, [], [true]},
      {{{:highest_seen, :_}, :_}, [], [true]}
    ])

    load_and_reconcile_plugins(from_invalidation?: true)
    {:reply, :ok, state}
  end

  def handle_call(:reset, _from, state) do
    ensure_tables()
    existing_records = all_records()
    :ets.delete_all_objects(@plugins_table)
    :ets.delete_all_objects(@breaker_table)
    :ets.delete_all_objects(@delegations_table)
    :ets.delete_all_objects(@rate_table)
    _ = File.rm(plugins_json_path())
    _ = File.rm_rf(plugins_dir())
    _ = File.rm_rf(packages_dir())
    _ = File.mkdir_p(plugins_dir())
    _ = File.mkdir_p(packages_dir())
    _ = WallyWest.PluginStorage.reset_for_test!()

    if WallyWest.Storage.postgres?() do
      Enum.each(existing_records, fn rec ->
        delete_pkg_from_postgres(rec["id"], rec["version"])

        Enum.each(rec["previous"] || [], fn prev ->
          if is_binary(prev["version"]), do: delete_pkg_from_postgres(rec["id"], prev["version"])
        end)
      end)

      delete_kv_from_postgres(@kv_registry_key)
      delete_kv_from_postgres("plugins.json")
      delete_kv_from_postgres("plugin_sts:keys_v1")
      delete_kv_from_postgres("plugin-sts-keys.json")
      delete_kv_from_postgres("plugin-sts-keys")
      broadcast_plugin_host_invalidation()
    end

    {:ok, _} = WallyWest.PluginSts.load_or_init!()
    {:reply, :ok, state}
  end

  @impl true
  def handle_cast({:mark_invalid, id, _reason}, state) do
    case lookup_record(id) do
      {:ok, rec} ->
        updated = Map.put(rec, "state", "invalid")
        :ets.insert(@plugins_table, {{:plugin, id}, updated})
        purge_delegations(id)
        persist_plugins_json!()

        WallyWest.Audit.record(
          "system",
          "plugin.package.rejected",
          "plugin",
          id,
          record_hash(rec),
          record_hash(updated)
        )

      :error ->
        :ok
    end

    {:noreply, state}
  end

  def handle_cast({:pause_webhooks, id, actor}, state) do
    case lookup_record(id) do
      {:ok, rec} ->
        updated = Map.put(rec, "webhooks_paused", true)
        :ets.insert(@plugins_table, {{:plugin, id}, updated})
        persist_plugins_json!()

        WallyWest.Audit.record(
          actor,
          "plugin.webhook.pause",
          "plugin",
          id,
          record_hash(rec),
          record_hash(updated)
        )

      :error ->
        :ok
    end

    {:noreply, state}
  end

  @impl true
  def handle_info(:tick, state) do
    sweep_delegations()
    sweep_rate_buckets()
    sweep_highest_seen()

    _ =
      WallyWest.ClusterLease.with_lease("plugin_sts_auto_rotate", 30_000, fn _epoch ->
        WallyWest.PluginSts.maybe_auto_rotate!()
      end)

    run_health_checks()
    schedule_tick()
    {:noreply, state}
  end

  def handle_info(_, state), do: {:noreply, state}

  # --- Enable Logic ---

  defp do_enable(rec, params, _actor) when is_map(params) do
    manifest = rec["manifest"]
    manifest_perms = manifest["permissions"] || []
    grant = Map.get(params, "grant", rec["granted"] || [])
    has_backend? = is_map(manifest["backend"])
    has_events? = (manifest["events"] || []) != []
    manifest_iso = get_in(manifest, ["frontend", "isolation"]) || "sandboxed"
    already_enabled? = rec["state"] == "enabled" and rec["needs_reconsent"] != true

    pin_to_menu =
      if Map.has_key?(params, "pin_to_menu") do
        params["pin_to_menu"] == true
      else
        rec["pin_to_menu"] == true
      end

    with :ok <- check_credentials_rotate(rec),
         {:ok, clean_grant} <- validate_grant(grant, manifest_perms),
         {:ok, iso_effective} <-
           validate_trusted_grant(rec, manifest_iso, params, already_enabled?),
         {:ok, scope} <-
           validate_pipeline_scope(
             rec,
             params,
             has_backend?,
             has_events?,
             clean_grant,
             already_enabled?
           ),
         {:ok, ack} <- validate_backend_ack(manifest["backend"], params, rec, already_enabled?) do
      {api_key_meta, webhook_secret, revealed} =
        if has_backend? and is_nil(rec["api_key"]) do
          {raw_key, meta} = generate_api_key()
          wh = generate_webhook_secret()
          {meta, wh, %{"api_key" => raw_key, "webhook_secret" => wh}}
        else
          {rec["api_key"], rec["webhook_secret"], nil}
        end

      enabled_at =
        if already_enabled? and is_binary(rec["enabled_at"]) do
          rec["enabled_at"]
        else
          iso_now()
        end

      updated =
        rec
        |> Map.put("state", "enabled")
        |> Map.put("pin_to_menu", pin_to_menu)
        |> Map.put("isolation_effective", iso_effective)
        |> Map.put("granted", clean_grant)
        |> Map.put("pipeline_scope", scope)
        |> Map.put("backend_ack", ack)
        |> Map.put("needs_reconsent", false)
        |> Map.put("reconsent_reasons", [])
        |> Map.put("webhooks_paused", false)
        |> Map.put("api_key", api_key_meta)
        |> Map.put("webhook_secret", webhook_secret)
        |> Map.put("enabled_at", enabled_at)

      {:ok, updated, revealed}
    end
  end

  defp do_enable(_, _, _), do: {:error, 400, :bad_request, "corpo JSON inválido"}

  defp check_credentials_rotate(%{"needs_credentials_rotate" => true}) do
    {:error, 409, :needs_credentials_rotate,
     "plugin restaurado de backup; execute credentials/rotate (webhook_secret) antes de habilitar"}
  end

  defp check_credentials_rotate(_), do: :ok

  defp validate_grant(grant, manifest_perms) when is_list(grant) do
    if Enum.all?(grant, &(is_binary(&1) and &1 in manifest_perms)) do
      {:ok, Enum.uniq(grant)}
    else
      {:error, 422, :grant_exceeds_manifest,
       "grant contém permissões não declaradas no manifesto"}
    end
  end

  defp validate_grant(_, _),
    do: {:error, 422, :grant_exceeds_manifest, "grant deve ser uma lista"}

  defp validate_trusted_grant(rec, "trusted", params, already_enabled?) do
    id = rec["id"]

    case Map.fetch(params, "grant_trusted") do
      {:ok, true} ->
        cond do
          not allow_trusted?() ->
            {:error, 403, :trusted_disabled_by_operator,
             "modo trusted desabilitado pelo operador (WALLY_PLUGIN_ALLOW_TRUSTED != 1)"}

          Map.get(params, "confirm_id") != id ->
            {:error, 422, :confirm_required, "confirm_id deve ser igual ao id do plugin"}

          not valid_sha256_hex?(Map.get(params, "consent_text_sha256")) ->
            {:error, 422, :confirm_required, "consent_text_sha256 obrigatório para modo trusted"}

          true ->
            {:ok, "trusted"}
        end

      {:ok, false} ->
        {:ok, "sandboxed"}

      :error when already_enabled? ->
        if rec["isolation_effective"] == "trusted" do
          if allow_trusted?() do
            {:ok, "trusted"}
          else
            {:error, 403, :trusted_disabled_by_operator,
             "modo trusted desabilitado pelo operador (WALLY_PLUGIN_ALLOW_TRUSTED != 1)"}
          end
        else
          {:ok, "sandboxed"}
        end

      _ ->
        {:error, 409, :trusted_not_granted,
         "manifesto solicita isolation=trusted; envie grant_trusted:true ou grant_trusted:false"}
    end
  end

  defp validate_trusted_grant(_rec, _sandboxed, params, _already_enabled?) do
    if Map.get(params, "grant_trusted") == true and not allow_trusted?() do
      {:error, 403, :trusted_disabled_by_operator,
       "modo trusted desabilitado pelo operador (WALLY_PLUGIN_ALLOW_TRUSTED != 1)"}
    else
      # Manifesto sandboxed nunca é elevado a trusted
      {:ok, "sandboxed"}
    end
  end

  defp validate_pipeline_scope(rec, params, has_backend?, has_events?, granted, already_enabled?) do
    has_read? =
      Enum.any?(
        granted,
        &(&1 in ~w(pipelines:read runs:read runs:logs:read runs:artifacts:read runners:read events:read))
      )

    required? = has_events? or (has_backend? and has_read?)

    raw_scope =
      if Map.has_key?(params, "pipeline_scope") do
        Map.get(params, "pipeline_scope")
      else
        if already_enabled?, do: rec["pipeline_scope"], else: nil
      end

    case raw_scope do
      "all" ->
        {:ok, "all"}

      list when is_list(list) ->
        if Enum.all?(list, &(is_binary(&1) and String.trim(&1) != "")) do
          {:ok, Enum.uniq(list)}
        else
          {:error, 422, :bad_request, "pipeline_scope inválido"}
        end

      nil when not required? ->
        {:ok, []}

      _ ->
        {:error, 422, :bad_request,
         "pipeline_scope obrigatório (\"all\" ou lista de pipeline_ids)"}
    end
  end

  defp validate_backend_ack(nil, _params, _rec, _already_enabled?), do: {:ok, nil}

  defp validate_backend_ack(%{"url" => url}, params, rec, already_enabled?) do
    case WallyWest.PluginHttp.resolve_backend(url,
           allow_private: WallyWest.PluginHttp.allow_private_env?()
         ) do
      {:ok, resolved} ->
        ack =
          if Map.has_key?(params, "backend_ack") do
            Map.get(params, "backend_ack")
          else
            if already_enabled?, do: rec["backend_ack"], else: nil
          end

        resolved_ips = Enum.sort(resolved.ip_strings)

        cond do
          resolved.all_private_or_loopback? and not is_map(ack) ->
            {:error, 422, :backend_ack_required,
             "backend_ack obrigatório para backend privado/loopback (host=#{resolved.host}, port=#{resolved.port}, ips=#{Enum.join(resolved_ips, ",")})"}

          is_map(ack) ->
            ack_host = ack["host"] |> to_string() |> String.downcase()
            ack_port = ack["port"]

            ack_ips =
              if is_list(ack["ips"]),
                do: ack["ips"] |> Enum.map(&to_string/1) |> Enum.sort(),
                else: nil

            if ack_host == resolved.host and ack_port == resolved.port and ack_ips == resolved_ips do
              {:ok, %{"host" => resolved.host, "port" => resolved.port, "ips" => resolved_ips}}
            else
              {:error, 422, :backend_ack_mismatch,
               "backend_ack não corresponde ao destino resolvido (host=#{resolved.host}, port=#{resolved.port}, ips=#{Enum.join(resolved_ips, ",")})"}
            end

          true ->
            {:ok, %{"host" => resolved.host, "port" => resolved.port, "ips" => resolved_ips}}
        end

      {:error, :https_required} ->
        {:error, 422, :https_required, "destino público exige https://"}

      {:error, _} ->
        {:error, 422, :backend_url_blocked, "backend.url bloqueada ou inalcançável"}
    end
  end

  # --- Asset Verification (E-08) ---

  defp verify_and_read_asset(rec, rel_path, full_path, meta) do
    id = rec["id"]
    ver = rec["version"]
    expected_size = meta["size"]
    expected_sha = meta["sha256"]

    if WallyWest.Storage.postgres?() and not File.regular?(full_path) do
      _ = ensure_local_extracted_from_postgres(rec)
    end

    with {:ok, %File.Stat{type: :regular, size: ^expected_size}} <- File.lstat(full_path),
         {:ok, body} <- File.read(full_path) do
      now = now_unix()
      ver_key = {:asset_verified_at, id, ver, rel_path}

      needs_hash? =
        case :ets.lookup(@plugins_table, ver_key) do
          [{_, ts}] when now - ts < @reverify_interval_s -> false
          _ -> true
        end

      if needs_hash? do
        actual_sha = :crypto.hash(:sha256, body) |> Base.encode16(case: :lower)

        if Plug.Crypto.secure_compare(actual_sha, expected_sha) do
          :ets.insert(@plugins_table, {ver_key, now})

          {:ok,
           %{
             body: body,
             content_type: meta["content_type"],
             sha256: expected_sha,
             size: expected_size
           }}
        else
          mark_invalid(id, :asset_tampered)
          {:error, :not_found}
        end
      else
        {:ok,
         %{
           body: body,
           content_type: meta["content_type"],
           sha256: expected_sha,
           size: expected_size
         }}
      end
    else
      _ ->
        mark_invalid(id, :asset_tampered)
        {:error, :not_found}
    end
  end

  # --- Health Checks ---

  defp run_health_checks do
    if not disabled_by_env?() and Process.whereis(WallyWest.PluginTaskSupervisor) do
      enabled_records()
      |> Enum.filter(&is_map(&1["manifest"]["backend"]))
      |> Enum.each(fn rec ->
        Task.Supervisor.start_child(WallyWest.PluginTaskSupervisor, fn ->
          check_single_health(rec)
        end)
      end)
    end
  end

  defp check_single_health(rec) do
    id = rec["id"]
    backend = rec["manifest"]["backend"]
    url = backend["url"] <> (backend["health"] || "/healthz")
    allow_priv? = WallyWest.PluginHttp.allow_private_env?() and is_map(rec["backend_ack"])
    now = now_unix()

    res =
      WallyWest.PluginHttp.request(:get, url, [], nil,
        timeout_ms: 3_000,
        connect_timeout_ms: 2_000,
        max_response_bytes: 65_536,
        allow_private: allow_priv?
      )

    info = breaker_state(id)

    case res do
      {:ok, %{status: status}} when status >= 200 and status < 300 ->
        next = %{info | health: "healthy", health_failures: 0, last_check_at: iso_now()}
        :ets.insert(@breaker_table, {id, next})
        if info.circuit == "half_open", do: breaker_record_success(id)

      _ ->
        fails = info.health_failures + 1

        health_status =
          cond do
            fails >= 3 -> "down"
            fails >= 1 -> "degraded"
            true -> "healthy"
          end

        next = %{info | health: health_status, health_failures: fails, last_check_at: iso_now()}

        next =
          if fails >= 3 and info.circuit != "open" do
            WallyWest.Audit.record("system", "plugin.circuit.open", "plugin", id, nil, nil)
            %{next | circuit: "open", opened_at: now, half_open_probe: false}
          else
            next
          end

        :ets.insert(@breaker_table, {id, next})
    end
  end

  # --- Persistence & Reconcile ---

  defp load_and_reconcile_plugins(opts \\ []) do
    from_invalidation? = Keyword.get(opts, :from_invalidation?, false) == true

    raw_res =
      if WallyWest.Storage.postgres?() do
        case fetch_registry_from_postgres() do
          bin when is_binary(bin) and bin != "" -> {:ok, bin}
          _ -> File.read(plugins_json_path())
        end
      else
        File.read(plugins_json_path())
      end

    case raw_res do
      {:ok, raw} ->
        case Jason.decode(raw) do
          {:ok, %{"v" => 1, "plugins" => list} = data} when is_list(list) ->
            Enum.each(data["highest_seen"] || %{}, fn {id, entry} ->
              if is_map(entry) and is_binary(entry["version"]) and is_integer(entry["ts"]) do
                :ets.insert(
                  @plugins_table,
                  {{:highest_seen, id}, {entry["version"], entry["ts"]}}
                )
              end
            end)

            Enum.each(list, &reconcile_record/1)
            persist_plugins_json!(sync_postgres?: not from_invalidation?, broadcast?: false)

          _ ->
            :ok
        end

      _ ->
        :ok
    end

    unless from_invalidation? do
      seed_bundled_if_needed()
    end
  end

  defp read_valid_bundled_packages do
    dir = bundled_dir()

    if File.dir?(dir) do
      case File.ls(dir) do
        {:ok, names} ->
          names
          |> Enum.sort()
          |> Enum.filter(&String.ends_with?(String.downcase(&1), ".tgz"))
          |> Enum.flat_map(fn name ->
            full = Path.join(dir, name)

            with {:ok, %File.Stat{type: :regular}} <- File.lstat(full),
                 {:ok, bytes} <- File.read(full),
                 {:ok, %{manifest: manifest, asset_map: asset_map, pkg_sha256: sha}} <-
                   WallyWest.PluginPackageExtract.inspect_package(bytes) do
              [%{manifest: manifest, asset_map: asset_map, pkg_sha256: sha, bytes: bytes}]
            else
              _ -> []
            end
          end)
          |> Enum.reduce(%{}, fn item, acc ->
            id = item.manifest["id"]

            case Map.fetch(acc, id) do
              :error ->
                Map.put(acc, id, item)

              {:ok, prev} ->
                if WallyWest.PluginManifest.compare_semver(
                     item.manifest["version"],
                     prev.manifest["version"]
                   ) == :gt do
                  Map.put(acc, id, item)
                else
                  acc
                end
            end
          end)
          |> Map.values()
          |> Enum.sort_by(& &1.manifest["id"])

        _ ->
          []
      end
    else
      []
    end
  end

  defp seed_bundled_if_needed do
    if seed_bundled_enabled?() do
      _ =
        WallyWest.ClusterLease.with_lease("plugin_seed_bundled", 15_000, fn _epoch ->
          if seed_bundled_enabled?() do
            do_seed_bundled()
          end

          :ok
        end)
    end

    :ok
  end

  defp do_seed_bundled do
    entries = read_valid_bundled_packages()

    seeded_count =
      Enum.reduce(entries, 0, fn %{
                                   manifest: manifest,
                                   asset_map: asset_map,
                                   pkg_sha256: sha,
                                   bytes: bytes
                                 },
                                 acc ->
        id = manifest["id"]
        ver = manifest["version"]

        case lookup_record(id) do
          {:ok, _existing} ->
            acc

          :error ->
            if plugin_count() < @max_plugins and
                 WallyWest.PluginPackages.validate_backend_url_on_install(manifest["backend"]) ==
                   :ok and
                 seed_place_bundled_files(id, ver, bytes, sha) == :ok do
              now_iso = iso_now()
              now = now_unix()

              record = %{
                "id" => id,
                "version" => ver,
                "pkg_sha256" => sha,
                "state" => "disabled",
                "bundled" => true,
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
                "installed_by" => "system",
                "enabled_at" => nil,
                "previous" => [],
                "manifest" => manifest
              }

              :ets.insert(@plugins_table, {{:plugin, id}, record})
              :ets.insert(@plugins_table, {{:asset_map, id, ver}, asset_map})
              :ets.insert(@plugins_table, {{:highest_seen, id}, {ver, now}})
              mirror_pkg_bytes_to_postgres(id, ver, bytes)

              if Process.whereis(WallyWest.Audit) do
                WallyWest.Audit.record(
                  "system",
                  "plugin.install",
                  "plugin",
                  id,
                  nil,
                  record_hash(record)
                )
              end

              acc + 1
            else
              acc
            end
        end
      end)

    empty_storage? =
      if WallyWest.Storage.postgres?() do
        is_nil(fetch_registry_from_postgres())
      else
        not File.exists?(plugins_json_path())
      end

    if seeded_count > 0 or (entries != [] and empty_storage?) do
      persist_plugins_json!()
    end

    :ok
  end

  defp seed_place_bundled_files(id, version, tgz_bytes, pkg_sha256) do
    ver_dir = plugin_version_dir(id, version)
    tgz_path = package_tgz_path(id, version)

    staging =
      Path.join(plugins_dir(), ".staging-seed-#{id}-#{System.unique_integer([:positive])}")

    tgz_tmp = "#{tgz_path}.tmp.#{System.unique_integer([:positive])}"

    with {:ok, _} <-
           WallyWest.PluginPackageExtract.extract_and_validate(tgz_bytes, pkg_sha256, staging),
         :ok <- File.mkdir_p(Path.dirname(ver_dir)),
         :ok <- File.chmod(Path.dirname(ver_dir), 0o700),
         :ok <- File.mkdir_p(Path.dirname(tgz_path)),
         :ok <- File.chmod(Path.dirname(tgz_path), 0o700),
         :ok <- write_0600_atomic(tgz_tmp, tgz_bytes),
         :ok <- File.rename(tgz_tmp, tgz_path),
         _ <- File.rm_rf(ver_dir),
         :ok <- File.rename(staging, ver_dir) do
      :ok
    else
      _ ->
        _ = File.rm(tgz_tmp)
        _ = File.rm_rf(staging)
        :error
    end
  end

  defp write_0600_atomic(path, content) do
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

  defp reconcile_record(rec) when is_map(rec) do
    id = rec["id"]
    ver = rec["version"]
    pkg_sha = rec["pkg_sha256"]
    ver_dir = plugin_version_dir(id, ver)
    tgz_path = package_tgz_path(id, ver)

    rec =
      rec
      |> decrypt_record_from_disk()
      |> Map.put("pin_to_menu", rec["pin_to_menu"] == true)
      |> Map.put("bundled", rec["bundled"] == true)

    rec =
      if is_map(rec["manifest"]["backend"]) and is_nil(rec["webhook_secret"]) do
        rec
        |> Map.put("state", "disabled")
        |> Map.put("needs_credentials_rotate", true)
      else
        rec
      end

    cond do
      File.dir?(ver_dir) ->
        case verify_extracted_dir(ver_dir, rec["manifest"], pkg_sha) do
          {:ok, asset_map} ->
            :ets.insert(@plugins_table, {{:plugin, id}, rec})
            :ets.insert(@plugins_table, {{:asset_map, id, ver}, asset_map})
            index_api_key(rec)

          :error ->
            mark_rec_invalid(rec)
        end

      File.regular?(tgz_path) ->
        reextract_from_tgz(rec, tgz_path, ver_dir)

      WallyWest.Storage.postgres?() ->
        rehydrate_from_postgres_kv(rec, tgz_path, ver_dir)

      true ->
        mark_rec_invalid(rec)
    end
  end

  defp reconcile_record(_), do: :ok

  defp reextract_from_tgz(rec, tgz_path, ver_dir) do
    id = rec["id"]
    ver = rec["version"]
    pkg_sha = rec["pkg_sha256"]

    staging =
      Path.join(plugins_dir(), ".staging-reconcile-#{id}-#{System.unique_integer([:positive])}")

    with {:ok, tgz_bytes} <- File.read(tgz_path),
         actual_sha = :crypto.hash(:sha256, tgz_bytes) |> Base.encode16(case: :lower),
         true <- Plug.Crypto.secure_compare(actual_sha, pkg_sha),
         {:ok, %{asset_map: asset_map}} <-
           WallyWest.PluginPackageExtract.extract_and_validate(tgz_bytes, pkg_sha, staging),
         :ok <- File.mkdir_p(Path.dirname(ver_dir)),
         :ok <- File.chmod(Path.dirname(ver_dir), 0o700),
         :ok <- File.rename(staging, ver_dir) do
      mirror_pkg_bytes_to_postgres(id, ver, tgz_bytes)
      :ets.insert(@plugins_table, {{:plugin, id}, rec})
      :ets.insert(@plugins_table, {{:asset_map, id, ver}, asset_map})
      index_api_key(rec)
    else
      _ ->
        _ = File.rm_rf(staging)
        mark_rec_invalid(rec)
    end
  end

  defp rehydrate_from_postgres_kv(rec, tgz_path, ver_dir) do
    id = rec["id"]
    ver = rec["version"]
    pkg_sha = rec["pkg_sha256"]

    case fetch_pkg_from_postgres(id, ver) do
      tgz_bytes when is_binary(tgz_bytes) and byte_size(tgz_bytes) > 0 ->
        staging =
          Path.join(
            plugins_dir(),
            ".staging-rehydrate-#{id}-#{System.unique_integer([:positive])}"
          )

        tgz_tmp = "#{tgz_path}.tmp.#{System.unique_integer([:positive])}"

        with actual_sha = :crypto.hash(:sha256, tgz_bytes) |> Base.encode16(case: :lower),
             true <- is_binary(pkg_sha) and Plug.Crypto.secure_compare(actual_sha, pkg_sha),
             {:ok, %{asset_map: asset_map}} <-
               WallyWest.PluginPackageExtract.extract_and_validate(tgz_bytes, pkg_sha, staging),
             :ok <- File.mkdir_p(Path.dirname(ver_dir)),
             :ok <- File.chmod(Path.dirname(ver_dir), 0o700),
             :ok <- File.mkdir_p(Path.dirname(tgz_path)),
             :ok <- File.chmod(Path.dirname(tgz_path), 0o700),
             :ok <- write_0600_atomic(tgz_tmp, tgz_bytes),
             :ok <- File.rename(tgz_tmp, tgz_path),
             _ <- File.rm_rf(ver_dir),
             :ok <- File.rename(staging, ver_dir) do
          :ets.insert(@plugins_table, {{:plugin, id}, rec})
          :ets.insert(@plugins_table, {{:asset_map, id, ver}, asset_map})
          index_api_key(rec)
        else
          _ ->
            _ = File.rm(tgz_tmp)
            _ = File.rm_rf(staging)
            mark_rec_invalid(rec)
        end

      _ ->
        mark_rec_invalid(rec)
    end
  end

  defp ensure_local_extracted_from_postgres(rec) when is_map(rec) do
    id = rec["id"]
    ver = rec["version"]
    pkg_sha = rec["pkg_sha256"]
    ver_dir = plugin_version_dir(id, ver)
    tgz_path = package_tgz_path(id, ver)

    if File.dir?(ver_dir) do
      :ok
    else
      case fetch_pkg_from_postgres(id, ver) do
        tgz_bytes when is_binary(tgz_bytes) and byte_size(tgz_bytes) > 0 ->
          staging =
            Path.join(
              plugins_dir(),
              ".staging-ondemand-#{id}-#{System.unique_integer([:positive])}"
            )

          tgz_tmp = "#{tgz_path}.tmp.#{System.unique_integer([:positive])}"

          with actual_sha = :crypto.hash(:sha256, tgz_bytes) |> Base.encode16(case: :lower),
               true <- is_binary(pkg_sha) and Plug.Crypto.secure_compare(actual_sha, pkg_sha),
               {:ok, %{asset_map: asset_map}} <-
                 WallyWest.PluginPackageExtract.extract_and_validate(tgz_bytes, pkg_sha, staging),
               :ok <- File.mkdir_p(Path.dirname(ver_dir)),
               :ok <- File.chmod(Path.dirname(ver_dir), 0o700),
               :ok <- File.mkdir_p(Path.dirname(tgz_path)),
               :ok <- File.chmod(Path.dirname(tgz_path), 0o700),
               :ok <- write_0600_atomic(tgz_tmp, tgz_bytes),
               :ok <- File.rename(tgz_tmp, tgz_path),
               _ <- File.rm_rf(ver_dir),
               :ok <- File.rename(staging, ver_dir) do
            :ets.insert(@plugins_table, {{:asset_map, id, ver}, asset_map})
            :ok
          else
            _ ->
              _ = File.rm(tgz_tmp)
              _ = File.rm_rf(staging)
              :error
          end

        _ ->
          :error
      end
    end
  end

  defp verify_extracted_dir(ver_dir, manifest, pkg_sha) do
    with {:ok, stored_sha} <- File.read(Path.join(ver_dir, ".pkg.sha256")),
         true <- Plug.Crypto.secure_compare(String.trim(stored_sha), pkg_sha) do
      expected = expected_assets_from_manifest(manifest)

      Enum.reduce_while(expected, {:ok, %{}}, fn {rel, exp_sha}, {:ok, acc} ->
        full = Path.join([ver_dir | String.split(rel, "/")])

        with {:ok, %File.Stat{type: :regular}} <- File.lstat(full),
             {:ok, bytes} <- File.read(full),
             actual = :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower),
             true <- Plug.Crypto.secure_compare(actual, exp_sha),
             ct when is_binary(ct) <-
               WallyWest.PluginPackageExtract.content_type_for_ext(Path.extname(rel)) do
          {:cont,
           {:ok,
            Map.put(acc, rel, %{
              "sha256" => actual,
              "size" => byte_size(bytes),
              "content_type" => ct
            })}}
        else
          _ -> {:halt, :error}
        end
      end)
    else
      _ -> :error
    end
  end

  defp expected_assets_from_manifest(%{"frontend" => f}) when is_map(f) do
    base = %{f["entry"] => f["sha256"]}

    Enum.reduce(f["assets"] || [], base, fn %{"path" => p, "sha256" => sha}, acc ->
      Map.put(acc, p, sha)
    end)
  end

  defp expected_assets_from_manifest(_), do: %{}

  defp mark_rec_invalid(rec) do
    invalid = Map.put(rec, "state", "invalid")
    :ets.insert(@plugins_table, {{:plugin, rec["id"]}, invalid})
  end

  defp persist_plugins_json!(opts \\ []) do
    sync_postgres? = Keyword.get(opts, :sync_postgres?, true) == true
    broadcast? = Keyword.get(opts, :broadcast?, true) == true
    path = plugins_json_path()
    dir = Path.dirname(path)
    :ok = File.mkdir_p(dir)
    _ = File.chmod(dir, 0o700)

    payload =
      Jason.encode!(
        %{
          "v" => 1,
          "plugins" =>
            all_records()
            |> Enum.sort_by(& &1["id"])
            |> Enum.map(&encrypt_record_for_disk/1),
          "highest_seen" => export_highest_seen()
        },
        pretty: true
      ) <> "\n"

    tmp = "#{path}.tmp.#{System.unique_integer([:positive])}"
    {:ok, io} = :file.open(tmp, [:write, :raw, :exclusive, :binary])

    try do
      :ok = File.chmod(tmp, 0o600)
      :ok = :file.write(io, payload)
      :ok = :file.sync(io)
    after
      _ = :file.close(io)
    end

    :ok = File.rename(tmp, path)
    :ok = File.chmod(path, 0o600)

    if WallyWest.Storage.postgres?() and sync_postgres? do
      _ = WallyWest.Storage.Postgres.put_system_kv(@kv_registry_key, payload)
      _ = WallyWest.Storage.Postgres.put_system_kv("plugins.json", payload)

      if broadcast? do
        broadcast_plugin_host_invalidation()
      end
    end

    :ok
  end

  defp kv_pkg_key(id, version), do: "plugins:pkg:#{id}:#{version}"
  defp legacy_kv_pkg_key(id, version), do: "plugin-packages/#{id}-#{version}.tgz"

  defp fetch_registry_from_postgres do
    fetch_kv_binary(@kv_registry_key) || fetch_kv_binary("plugins.json")
  end

  defp fetch_pkg_from_postgres(id, version) do
    fetch_kv_binary(kv_pkg_key(id, version)) || fetch_kv_binary(legacy_kv_pkg_key(id, version))
  end

  defp mirror_local_pkg_to_postgres(id, version)
       when is_binary(id) and is_binary(version) do
    if WallyWest.Storage.postgres?() do
      case File.read(package_tgz_path(id, version)) do
        {:ok, tgz_bytes} when byte_size(tgz_bytes) > 0 ->
          mirror_pkg_bytes_to_postgres(id, version, tgz_bytes)

        _ ->
          :ok
      end
    else
      :ok
    end
  end

  defp mirror_pkg_bytes_to_postgres(id, version, tgz_bytes)
       when is_binary(id) and is_binary(version) and is_binary(tgz_bytes) do
    if WallyWest.Storage.postgres?() do
      _ = WallyWest.Storage.Postgres.put_system_kv(kv_pkg_key(id, version), tgz_bytes)
    end

    :ok
  end

  defp delete_pkg_from_postgres(id, version) when is_binary(id) and is_binary(version) do
    if WallyWest.Storage.postgres?() do
      delete_kv_from_postgres(kv_pkg_key(id, version))
      delete_kv_from_postgres(legacy_kv_pkg_key(id, version))
    end

    :ok
  end

  defp delete_pkg_from_postgres(_, _), do: :ok

  defp delete_kv_from_postgres(key) when is_binary(key) do
    if Code.ensure_loaded?(WallyWest.Storage.Postgres) and
         function_exported?(WallyWest.Storage.Postgres, :delete_system_kv, 1) do
      _ = WallyWest.Storage.Postgres.delete_system_kv(key)
    else
      _ = WallyWest.Storage.Postgres.put_system_kv(key, "")
    end

    :ok
  end

  defp fetch_kv_binary(key) when is_binary(key) do
    case WallyWest.Storage.Postgres.get_system_kv(key) do
      {:ok, bin} when is_binary(bin) and bin != "" -> bin
      bin when is_binary(bin) and bin != "" -> bin
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp broadcast_plugin_host_invalidation do
    if Code.ensure_loaded?(WallyWest.PubSub) and
         function_exported?(WallyWest.PubSub, :broadcast_invalidation, 1) do
      _ = WallyWest.PubSub.broadcast_invalidation(:plugin_host)
    end

    :ok
  end

  defp webhook_secret_aad(plugin_id) when is_binary(plugin_id) do
    "wally:plugin_webhook_secret:" <> plugin_id
  end

  defp encrypt_record_for_disk(%{"id" => id} = rec) when is_binary(id) do
    aad = webhook_secret_aad(id)

    rec
    |> Map.update("webhook_secret", nil, &encrypt_optional_secret(&1, aad))
    |> Map.update("webhook_secret_prev", nil, &encrypt_optional_secret(&1, aad))
  end

  defp encrypt_record_for_disk(rec), do: rec

  defp encrypt_optional_secret(nil, _aad), do: nil
  defp encrypt_optional_secret("", _aad), do: nil

  defp encrypt_optional_secret(secret, aad) when is_binary(secret) do
    WallyWest.Integrations.encrypt_json_envelope(secret, aad)
  end

  defp encrypt_optional_secret(%{"$enc" => "aes_256_gcm_v1"} = env, _aad), do: env
  defp encrypt_optional_secret(_, _aad), do: nil

  defp decrypt_record_from_disk(%{"id" => id} = rec) when is_binary(id) do
    aad = webhook_secret_aad(id)
    {wh_secret, wh_failed?} = decrypt_optional_secret(rec["webhook_secret"], aad)
    {wh_prev, prev_failed?} = decrypt_optional_secret(rec["webhook_secret_prev"], aad)

    if prev_failed? and not wh_failed? do
      Logger.warning(
        "wally_plugin_webhook_secret_prev_decrypt_failed plugin_id=#{id} action=clear_prev"
      )
    end

    if wh_failed? do
      Logger.warning(
        "wally_plugin_webhook_secret_decrypt_failed plugin_id=#{id} action=disable_fail_closed"
      )

      rec
      |> Map.put("webhook_secret", nil)
      |> Map.put("webhook_secret_prev", nil)
      |> Map.put("webhook_prev_expires_at", nil)
      |> Map.put("state", "disabled")
      |> Map.put("needs_credentials_rotate", true)
    else
      rec
      |> Map.put("webhook_secret", wh_secret)
      |> Map.put("webhook_secret_prev", wh_prev)
      |> then(fn r ->
        if is_nil(wh_prev), do: Map.put(r, "webhook_prev_expires_at", nil), else: r
      end)
    end
  end

  defp decrypt_record_from_disk(rec), do: rec

  defp decrypt_optional_secret(nil, _aad), do: {nil, false}
  defp decrypt_optional_secret("", _aad), do: {nil, false}

  defp decrypt_optional_secret(secret, _aad) when is_binary(secret) do
    # Retrocompatibilidade com plugins.json legado em texto plano;
    # será regravado cifrado no persist_plugins_json!/0 ao final do boot/reload.
    {secret, false}
  end

  defp decrypt_optional_secret(%{"$enc" => _} = env, aad) do
    case WallyWest.Integrations.decrypt_json_envelope(env, aad) do
      {:ok, plaintext} when is_binary(plaintext) and plaintext != "" ->
        {plaintext, false}

      _ ->
        {nil, true}
    end
  end

  defp decrypt_optional_secret(_unexpected, _aad), do: {nil, true}

  # --- Helpers ---

  defp verify_record_api_key(rec, token, remote_ip_str) do
    meta = rec["api_key"]
    id = rec["id"]

    with true <- is_map(meta),
         true <- is_nil(meta["revoked_at"]),
         {:ok, salt} <- Base.decode16(meta["salt"] || "", case: :mixed),
         expected_hash when is_binary(expected_hash) <- meta["hash"] do
      computed = :crypto.hash(:sha256, salt <> token) |> Base.encode16(case: :lower)

      if Plug.Crypto.secure_compare(computed, expected_hash) do
        cond do
          rec["state"] != "enabled" ->
            {:error, 401, :plugin_disabled}

          not allow_rate?({:apikey_plugin, id}, 40, 1) ->
            {:error, 429, :rate_limited}

          true ->
            {:ok,
             %{
               method: "plugin_key",
               principal: %{
                 "plugin_id" => id,
                 "perms" => rec["granted"] || [],
                 "pipeline_scope" => rec["pipeline_scope"] || []
               }
             }}
        end
      else
        consume_rate({:apikey_fail_ip, remote_ip_str}, 20, 10)
        {:error, 401, :unauthorized}
      end
    else
      _ ->
        constant_time_dummy_compare(token)
        consume_rate({:apikey_fail_ip, remote_ip_str}, 20, 10)
        {:error, 401, :unauthorized}
    end
  end

  defp parse_api_key_prefix("wally_plg_" <> rest) do
    case String.split(rest, "_", parts: 2) do
      [prefix, secret] when byte_size(prefix) == 8 and byte_size(secret) >= 16 ->
        if Regex.match?(~r/\A[0-9a-f]{8}\z/, prefix), do: {:ok, prefix}, else: :error

      _ ->
        :error
    end
  end

  defp parse_api_key_prefix(_), do: :error

  defp constant_time_dummy_compare(token) do
    computed = :crypto.hash(:sha256, @dummy_salt <> token) |> Base.encode16(case: :lower)
    _ = Plug.Crypto.secure_compare(computed, @dummy_hash)
    :ok
  end

  defp generate_api_key do
    prefix = :crypto.strong_rand_bytes(4) |> Base.encode16(case: :lower)
    secret = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
    raw = "wally_plg_#{prefix}_#{secret}"
    salt = :crypto.strong_rand_bytes(16)
    hash = :crypto.hash(:sha256, salt <> raw) |> Base.encode16(case: :lower)

    meta = %{
      "prefix" => prefix,
      "salt" => Base.encode16(salt, case: :lower),
      "hash" => hash,
      "created_at" => iso_now(),
      "revoked_at" => nil
    }

    {raw, meta}
  end

  defp generate_webhook_secret do
    :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
  end

  defp index_api_key(%{"id" => id, "api_key" => %{"prefix" => prefix}}) when is_binary(prefix) do
    :ets.insert(@plugins_table, {{:api_key_prefix, prefix}, id})
  end

  defp index_api_key(_), do: :ok

  defp remove_api_key_index(%{"api_key" => %{"prefix" => prefix}}) when is_binary(prefix) do
    :ets.delete(@plugins_table, {:api_key_prefix, prefix})
  end

  defp remove_api_key_index(_), do: :ok

  defp enforce_delegation_caps(plugin_id, sub, now) do
    # 1. Evict do mesmo sub se >= @max_delegations_per_sub
    sub_entries =
      :ets.select(@delegations_table, [
        {{:"$1", :_, :"$2", :_, :_, :"$3", :"$4", :_}, [{:==, :"$2", sub}],
         [{{:"$1", :"$3", :"$4"}}]}
      ])

    {expired_sub, active_sub} = Enum.split_with(sub_entries, fn {_, exp, _} -> exp <= now end)
    Enum.each(expired_sub, fn {jti, _, _} -> :ets.delete(@delegations_table, jti) end)

    if length(active_sub) >= @max_delegations_per_sub do
      to_drop = length(active_sub) - @max_delegations_per_sub + 1

      active_sub
      |> Enum.sort_by(&elem(&1, 2))
      |> Enum.take(to_drop)
      |> Enum.each(fn {jti, _, _} -> :ets.delete(@delegations_table, jti) end)
    end

    # 2. Teto por plugin (500)
    plugin_entries =
      :ets.select(@delegations_table, [
        {{:"$1", :"$2", :_, :_, :_, :"$3", :"$4", :_}, [{:==, :"$2", plugin_id}],
         [{{:"$1", :"$3", :"$4"}}]}
      ])

    if length(plugin_entries) >= @max_delegations_per_plugin do
      to_drop = length(plugin_entries) - @max_delegations_per_plugin + 1

      plugin_entries
      |> Enum.sort_by(&elem(&1, 2))
      |> Enum.take(to_drop)
      |> Enum.each(fn {jti, _, _} -> :ets.delete(@delegations_table, jti) end)
    end

    # 3. Teto global (10_000)
    size = :ets.info(@delegations_table, :size)

    if is_integer(size) and size >= @max_delegations_global do
      sweep_delegations()
    end
  end

  defp sweep_delegations do
    now = now_unix()

    :ets.select_delete(@delegations_table, [
      {{:_, :_, :_, :_, :_, :"$1", :_, :_}, [{:"=<", :"$1", now}], [true]}
    ])
  end

  defp sweep_rate_buckets do
    now = now_unix()

    :ets.select_delete(@rate_table, [
      {{:_, :_, :"$1"}, [{:"=<", :"$1", now}], [true]}
    ])
  end

  defp sweep_highest_seen do
    cutoff = now_unix() - @highest_seen_ttl_s

    :ets.select_delete(@plugins_table, [
      {{{:highest_seen, :_}, {:_, :"$1"}}, [{:<, :"$1", cutoff}], [true]}
    ])
  end

  defp prune_old_versions(rec) do
    id = rec["id"]

    keep_versions =
      [rec["version"] | Enum.map(rec["previous"] || [], & &1["version"])] |> Enum.uniq()

    plugin_dir = Path.join(plugins_dir(), id)

    case File.ls(plugin_dir) do
      {:ok, entries} ->
        Enum.each(entries, fn ver ->
          if ver not in keep_versions do
            _ = File.rm_rf(Path.join(plugin_dir, ver))
            _ = File.rm(package_tgz_path(id, ver))
            delete_pkg_from_postgres(id, ver)
          end
        end)

      _ ->
        :ok
    end
  end

  defp public_summary(rec, is_admin?) do
    manifest = rec["manifest"] || %{}
    has_backend? = is_map(manifest["backend"])
    b_info = breaker_state(rec["id"])

    backend_summary =
      if has_backend? do
        %{
          "configured" => true,
          "health" => b_info.health,
          "circuit" => b_info.circuit,
          "last_check_at" => b_info.last_check_at
        }
      else
        %{
          "configured" => false,
          "health" => "none",
          "circuit" => "closed",
          "last_check_at" => nil
        }
      end

    base = %{
      "id" => rec["id"],
      "version" => rec["version"],
      "state" => rec["state"],
      "bundled" => rec["bundled"] == true,
      "pin_to_menu" => rec["pin_to_menu"] == true,
      "needs_reconsent" => rec["needs_reconsent"] == true,
      "title" => manifest["title"],
      "description" => manifest["description"],
      "vendor" => manifest["vendor"],
      "homepage" => manifest["homepage"],
      "isolation" => rec["isolation_effective"] || "sandboxed",
      "permissions_requested" => manifest["permissions"] || [],
      "permissions_granted" => rec["granted"] || [],
      "pipeline_scope" => rec["pipeline_scope"],
      "events" => manifest["events"] || [],
      "extensions" =>
        Enum.map(
          manifest["extensions"] || [],
          &Map.take(&1, ["point", "id", "title", "icon", "path", "menu", "size"])
        ),
      "backend" => backend_summary,
      "pkg_sha256" => rec["pkg_sha256"],
      "signature_verified" => rec["signature_verified"] == true,
      "signer_key_id" => rec["signer_key_id"],
      "oci_ref" => rec["oci_ref"],
      "reconsent_reasons" => rec["reconsent_reasons"] || [],
      "needs_credentials_rotate" => rec["needs_credentials_rotate"] == true
    }

    if is_admin? do
      base
      |> Map.put("installed_at", rec["installed_at"])
      |> Map.put("installed_by", rec["installed_by"])
    else
      base
    end
  end

  defp enrich_admin_backend_summary(summary, rec) do
    case get_in(rec, ["manifest", "backend", "url"]) do
      url when is_binary(url) and url != "" ->
        backend_extra =
          case WallyWest.PluginHttp.resolve_backend(url,
                 allow_private: WallyWest.PluginHttp.allow_private_env?()
               ) do
            {:ok, resolved} ->
              %{
                "url" => url,
                "host" => resolved.host,
                "port" => resolved.port,
                "ips" => Enum.sort(resolved.ip_strings),
                "all_private_or_loopback" => resolved.all_private_or_loopback?
              }

            {:error, reason} ->
              parsed = URI.parse(url)
              ack = rec["backend_ack"] || %{}
              host = ack["host"] || if(is_binary(parsed.host), do: String.downcase(parsed.host))
              port = ack["port"] || parsed.port
              ips = if is_list(ack["ips"]), do: ack["ips"], else: []

              %{
                "url" => url,
                "host" => host,
                "port" => port,
                "ips" => ips,
                "resolve_error" => Atom.to_string(reason)
              }
          end

        Map.update!(summary, "backend", &Map.merge(&1, backend_extra))

      _ ->
        summary
    end
  end

  defp registry_entry(rec) do
    manifest = rec["manifest"] || %{}
    id = rec["id"]
    sha = rec["pkg_sha256"]
    b_info = breaker_state(id)
    has_backend? = is_map(manifest["backend"])
    entry = get_in(manifest, ["frontend", "entry"])
    pinned? = rec["pin_to_menu"] == true

    iso =
      if rec["isolation_effective"] == "trusted" and allow_trusted?() do
        "trusted"
      else
        "sandboxed"
      end

    extensions =
      Enum.map(manifest["extensions"] || [], fn ext ->
        if is_map(ext) and ext["point"] == "page" do
          Map.put(ext, "menu", ext["menu"] != false and pinned?)
        else
          ext
        end
      end)

    %{
      "id" => id,
      "version" => rec["version"],
      "pkg_sha256" => sha,
      "isolation" => iso,
      "isolation_effective" => iso,
      "title" => manifest["title"],
      "health" => if(has_backend?, do: b_info.health, else: "none"),
      "perms" => rec["granted"] || [],
      "pin_to_menu" => pinned?,
      "shell_url" => if(entry, do: "/plugin-host/#{id}/#{sha}/shell.html", else: nil),
      "entry_url" => if(entry, do: "/plugin-assets/#{id}/#{sha}/#{entry}", else: nil),
      "extensions" => extensions
    }
  end

  defp lookup_record(id) do
    case :ets.lookup(@plugins_table, {:plugin, id}) do
      [{_, rec}] -> {:ok, rec}
      [] -> :error
    end
  end

  defp all_records do
    :ets.select(@plugins_table, [
      {{{:plugin, :_}, :"$1"}, [], [:"$1"]}
    ])
  end

  defp export_highest_seen do
    :ets.select(@plugins_table, [
      {{{:highest_seen, :"$1"}, {:"$2", :"$3"}}, [], [{{:"$1", :"$2", :"$3"}}]}
    ])
    |> Map.new(fn {id, ver, ts} -> {id, %{"version" => ver, "ts" => ts}} end)
  end

  defp record_hash(rec) do
    rec
    |> Map.drop(["webhook_secret", "webhook_secret_prev", "api_key"])
    |> WallyWest.Contract.canonical_hash()
  end

  defp default_breaker_info do
    %{
      circuit: "closed",
      failures: [],
      opened_at: nil,
      half_open_probe: false,
      health: "healthy",
      health_failures: 0,
      last_check_at: nil
    }
  end

  defp valid_sha256_hex?(val) when is_binary(val), do: Regex.match?(~r/\A[0-9a-f]{64}\z/, val)
  defp valid_sha256_hex?(_), do: false

  defp ensure_tables do
    ensure_table(@plugins_table)
    ensure_table(@breaker_table)
    ensure_table(@delegations_table)
    ensure_table(@rate_table)
  end

  defp ensure_table(name) do
    case :ets.whereis(name) do
      :undefined ->
        try do
          :ets.new(name, [:named_table, :public, :set, read_concurrency: true])
        rescue
          ArgumentError -> :ok
        end

      _ ->
        :ok
    end
  end

  defp schedule_tick, do: Process.send_after(self(), :tick, @tick_ms)
  defp now_unix, do: System.system_time(:second)
  defp iso_now, do: DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
end
