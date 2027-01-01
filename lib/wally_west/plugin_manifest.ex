defmodule WallyWest.PluginManifest do
  @moduledoc """
  Validação estrita em Elixir puro do manifesto `wally-plugin.json` v1 (ADR-119 §2).
  Espelha integralmente `priv/schemas/wally-plugin.v1.schema.json` sem dependências externas.
  """

  @max_manifest_bytes 65_536
  @max_depth 8
  @max_details 50

  @id_regex ~r/\A[a-z][a-z0-9-]{1,39}\z/
  @version_regex ~r/\A(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?\z/
  @sha256_regex ~r/\A[0-9a-f]{64}\z/
  @path_regex ~r/\A[A-Za-z0-9_-][A-Za-z0-9._-]*(\/[A-Za-z0-9_-][A-Za-z0-9._-]*){0,7}\z/
  @ext_id_regex ~r/\A[a-z][a-z0-9-]{0,31}\z/
  @page_path_regex ~r/\A\/[a-z0-9\/_-]{0,63}\z/
  @backend_subpath_regex ~r/\A\/([A-Za-z0-9_-][A-Za-z0-9._-]*(\/[A-Za-z0-9_-][A-Za-z0-9._-]*){0,7})?\z/

  @allowed_permissions ~w(
    pipelines:read
    runs:read
    runs:logs:read
    runs:artifacts:read
    runs:trigger
    runners:read
    events:read
    plugin:storage
  )
  @reserved_permissions ~w(plugin:future_reserved)
  @allowed_events ~w(run_created run_started run_finished approval_pending pipeline_updated)
  @allowed_icons ~w(puzzle chart catalog shield finops terminal rocket)
  @allowed_run_statuses ~w(queued running waiting_approval succeeded failed cancelled)
  @allowed_extensions ~w(.js .css .json .svg .png .jpg .webp .woff2 .txt)
  @reserved_ids ~w(well-known _host)

  @top_keys ~w(id version sdk title description vendor homepage permissions frontend backend events extensions)
  @frontend_keys ~w(entry sha256 isolation styles assets)
  @asset_keys ~w(path sha256)
  @backend_keys ~w(url health events_path timeout_ms)

  def allowed_permissions, do: @allowed_permissions
  def allowed_events, do: @allowed_events
  def allowed_file_extensions, do: @allowed_extensions
  def max_manifest_bytes, do: @max_manifest_bytes

  @doc """
  Faz parse e valida bytes UTF-8 de `wally-plugin.json`.
  Retorna `{:ok, normalized_manifest}` ou `{:error, error_code, details}`.
  """
  def parse_and_validate(raw) when is_binary(raw) do
    cond do
      byte_size(raw) > @max_manifest_bytes ->
        {:error, :manifest_invalid,
         [detail("$", "manifest_too_large", "wally-plugin.json excede 64 KiB")]}

      not String.valid?(raw) ->
        {:error, :manifest_invalid,
         [detail("$", "invalid_utf8", "wally-plugin.json deve ser UTF-8 válido")]}

      true ->
        case Jason.decode(raw) do
          {:ok, map} when is_map(map) ->
            if json_depth(map, 0) > @max_depth do
              {:error, :manifest_invalid,
               [detail("$", "max_depth_exceeded", "profundidade máxima do manifesto é 8")]}
            else
              validate(map)
            end

          {:ok, _} ->
            {:error, :manifest_invalid,
             [detail("$", "invalid_type", "wally-plugin.json deve ser um objeto JSON")]}

          {:error, _} ->
            {:error, :manifest_invalid,
             [detail("$", "invalid_json", "wally-plugin.json contém JSON inválido")]}
        end
    end
  end

  def parse_and_validate(_),
    do: {:error, :manifest_invalid, [detail("$", "invalid_type", "manifesto inválido")]}

  def validate(map) when is_map(map) do
    errors = []
    errors = check_unknown_keys(map, @top_keys, "$", errors)
    errors = validate_id(map["id"], errors)
    errors = validate_version(map["version"], errors)
    errors = validate_sdk(map["sdk"], errors)
    errors = validate_i18n(map["title"], "$.title", 80, true, errors)
    errors = validate_i18n(map["description"], "$.description", 280, false, errors)
    errors = validate_optional_string(map["vendor"], "$.vendor", 80, errors)
    errors = validate_homepage(map["homepage"], errors)
    {perm_code, errors} = validate_permissions(map["permissions"], errors)
    errors = validate_frontend(map["frontend"], errors)
    {backend_code, norm_backend, errors} = validate_backend(map["backend"], errors)
    errors = validate_events(map["events"], errors)
    errors = validate_extensions(map["extensions"], errors)
    errors = validate_coherence(map, errors)

    if errors == [] do
      {:ok, normalize(map, norm_backend)}
    else
      code =
        cond do
          perm_code != nil -> perm_code
          backend_code != nil -> backend_code
          true -> :manifest_invalid
        end

      {:error, code, errors |> Enum.reverse() |> Enum.take(@max_details)}
    end
  end

  def validate(_),
    do: {:error, :manifest_invalid, [detail("$", "invalid_type", "manifesto deve ser objeto")]}

  @doc """
  Compara duas versões SemVer válidas: `:gt`, `:eq` ou `:lt`.
  """
  def compare_semver(a, b) when is_binary(a) and is_binary(b) do
    pa = parse_semver(a)
    pb = parse_semver(b)

    case {pa.core, pb.core} do
      {x, y} when x > y -> :gt
      {x, y} when x < y -> :lt
      _ -> compare_prerelease(pa.pre, pb.pre)
    end
  end

  defp parse_semver(v) do
    case String.split(v, "-", parts: 2) do
      [core] ->
        [maj, min, pat] = core |> String.split(".") |> Enum.map(&String.to_integer/1)
        %{core: {maj, min, pat}, pre: nil}

      [core, pre] ->
        [maj, min, pat] = core |> String.split(".") |> Enum.map(&String.to_integer/1)
        %{core: {maj, min, pat}, pre: String.split(pre, ".")}
    end
  end

  defp compare_prerelease(nil, nil), do: :eq
  defp compare_prerelease(nil, _), do: :gt
  defp compare_prerelease(_, nil), do: :lt

  defp compare_prerelease([], []), do: :eq
  defp compare_prerelease([], _), do: :lt
  defp compare_prerelease(_, []), do: :gt

  defp compare_prerelease([a | ra], [b | rb]) do
    case compare_pre_id(a, b) do
      :eq -> compare_prerelease(ra, rb)
      other -> other
    end
  end

  defp compare_pre_id(a, b) do
    case {Integer.parse(a), Integer.parse(b)} do
      {{ia, ""}, {ib, ""}} ->
        cond do
          ia > ib -> :gt
          ia < ib -> :lt
          true -> :eq
        end

      {{_, ""}, _} ->
        :lt

      {_, {_, ""}} ->
        :gt

      _ ->
        cond do
          a > b -> :gt
          a < b -> :lt
          true -> :eq
        end
    end
  end

  defp normalize(map, norm_backend) do
    frontend =
      case map["frontend"] do
        f when is_map(f) ->
          %{
            "entry" => f["entry"],
            "sha256" => f["sha256"],
            "isolation" => Map.get(f, "isolation", "sandboxed"),
            "styles" => Map.get(f, "styles", []),
            "assets" => Map.get(f, "assets", [])
          }

        _ ->
          nil
      end

    extensions =
      (map["extensions"] || [])
      |> Enum.map(fn ext ->
        case ext["point"] do
          "page" ->
            ext
            |> Map.put_new("path", "/")
            |> Map.put_new("menu", true)

          "home.card" ->
            Map.put_new(ext, "size", "md")

          _ ->
            ext
        end
      end)

    %{
      "id" => map["id"],
      "version" => map["version"],
      "sdk" => "1",
      "title" => map["title"],
      "description" => map["description"],
      "vendor" => map["vendor"],
      "homepage" => map["homepage"],
      "permissions" => map["permissions"],
      "frontend" => frontend,
      "backend" => norm_backend,
      "events" => map["events"] || [],
      "extensions" => extensions
    }
  end

  defp validate_id(id, errors) when is_binary(id) do
    cond do
      not Regex.match?(@id_regex, id) ->
        [detail("$.id", "invalid_id", "id deve seguir ^[a-z][a-z0-9-]{1,39}$") | errors]

      String.starts_with?(id, "wally-") ->
        [detail("$.id", "reserved_id", "prefixo wally- é reservado") | errors]

      id in @reserved_ids ->
        [detail("$.id", "reserved_id", "id reservado pelo sistema") | errors]

      true ->
        errors
    end
  end

  defp validate_id(_, errors),
    do: [detail("$.id", "required", "id é obrigatório e deve ser string") | errors]

  defp validate_version(v, errors) when is_binary(v) do
    if byte_size(v) <= 64 and Regex.match?(@version_regex, v) do
      errors
    else
      [
        detail("$.version", "invalid_version", "version deve ser SemVer válido (≤ 64 chars)")
        | errors
      ]
    end
  end

  defp validate_version(_, errors),
    do: [detail("$.version", "required", "version é obrigatória") | errors]

  defp validate_sdk("1", errors), do: errors

  defp validate_sdk(_, errors),
    do: [detail("$.sdk", "invalid_sdk", "sdk deve ser \"1\"") | errors]

  defp validate_i18n(nil, _path, _max, false, errors), do: errors

  defp validate_i18n(val, path, max, _req, errors) when is_map(val) do
    errors = check_unknown_keys(val, ["pt-BR", "en"], path, errors)

    Enum.reduce(["pt-BR", "en"], errors, fn lang, acc ->
      case Map.get(val, lang) do
        s when is_binary(s) ->
          len = String.length(s)

          if len >= 1 and len <= max do
            acc
          else
            [
              detail("#{path}.#{lang}", "invalid_length", "deve ter entre 1 e #{max} caracteres")
              | acc
            ]
          end

        _ ->
          [detail("#{path}.#{lang}", "required", "campo #{lang} obrigatório") | acc]
      end
    end)
  end

  defp validate_i18n(_, path, _max, true, errors),
    do: [detail(path, "required", "objeto i18n {pt-BR, en} obrigatório") | errors]

  defp validate_i18n(_, path, _max, false, errors),
    do: [detail(path, "invalid_type", "deve ser objeto i18n {pt-BR, en}") | errors]

  defp validate_optional_string(nil, _path, _max, errors), do: errors

  defp validate_optional_string(val, path, max, errors) when is_binary(val) do
    if String.length(val) <= max do
      errors
    else
      [detail(path, "max_length", "comprimento máximo é #{max}") | errors]
    end
  end

  defp validate_optional_string(_, path, _max, errors),
    do: [detail(path, "invalid_type", "deve ser string") | errors]

  defp validate_homepage(nil, errors), do: errors

  defp validate_homepage(val, errors) when is_binary(val) do
    if byte_size(val) <= 256 and Regex.match?(~r/\Ahttps?:\/\//, val) do
      errors
    else
      [
        detail(
          "$.homepage",
          "invalid_uri",
          "homepage deve iniciar com http:// ou https:// (≤ 256)"
        )
        | errors
      ]
    end
  end

  defp validate_homepage(_, errors),
    do: [detail("$.homepage", "invalid_type", "homepage deve ser string") | errors]

  defp validate_permissions(perms, errors) when is_list(perms) do
    errors =
      if length(perms) > 8 do
        [detail("$.permissions", "max_items", "máximo de 8 permissões") | errors]
      else
        errors
      end

    errors =
      if length(Enum.uniq(perms)) != length(perms) do
        [detail("$.permissions", "unique_items", "permissões não podem repetir") | errors]
      else
        errors
      end

    {code, errors} =
      perms
      |> Enum.with_index()
      |> Enum.reduce({nil, errors}, fn {p, idx}, {acc_code, acc_err} ->
        cond do
          not is_binary(p) ->
            {acc_code,
             [
               detail("$.permissions[#{idx}]", "invalid_type", "permissão deve ser string")
               | acc_err
             ]}

          p in @reserved_permissions ->
            {:permission_reserved,
             [
               detail("$.permissions[#{idx}]", "permission_reserved", "permissão reservada: #{p}")
               | acc_err
             ]}

          p not in @allowed_permissions ->
            {acc_code || :permission_unknown,
             [
               detail(
                 "$.permissions[#{idx}]",
                 "permission_unknown",
                 "permissão desconhecida: #{p}"
               )
               | acc_err
             ]}

          true ->
            {acc_code, acc_err}
        end
      end)

    errors =
      if "runs:logs:read" in perms and "runs:read" not in perms do
        [detail("$.permissions", "coherence", "runs:logs:read exige runs:read") | errors]
      else
        errors
      end

    {code, errors}
  end

  defp validate_permissions(_, errors),
    do:
      {nil,
       [
         detail("$.permissions", "required", "permissions é obrigatório e deve ser lista")
         | errors
       ]}

  defp validate_frontend(nil, errors), do: errors

  defp validate_frontend(f, errors) when is_map(f) do
    errors = check_unknown_keys(f, @frontend_keys, "$.frontend", errors)
    errors = validate_path(f["entry"], "$.frontend.entry", [".js"], true, errors)
    errors = validate_sha256(f["sha256"], "$.frontend.sha256", errors)

    errors =
      case Map.get(f, "isolation", "sandboxed") do
        iso when iso in ["sandboxed", "trusted"] ->
          errors

        _ ->
          [
            detail(
              "$.frontend.isolation",
              "invalid_enum",
              "isolation deve ser sandboxed ou trusted"
            )
            | errors
          ]
      end

    errors =
      case Map.get(f, "styles") do
        nil ->
          errors

        styles when is_list(styles) ->
          e =
            if length(styles) > 4 do
              [detail("$.frontend.styles", "max_items", "máximo de 4 styles") | errors]
            else
              errors
            end

          styles
          |> Enum.with_index()
          |> Enum.reduce(e, fn {s, idx}, acc ->
            validate_path(s, "$.frontend.styles[#{idx}]", [".css"], true, acc)
          end)

        _ ->
          [detail("$.frontend.styles", "invalid_type", "styles deve ser lista") | errors]
      end

    case Map.get(f, "assets") do
      nil ->
        errors

      assets when is_list(assets) ->
        e =
          if length(assets) > 150 do
            [detail("$.frontend.assets", "max_items", "máximo de 150 assets") | errors]
          else
            errors
          end

        assets
        |> Enum.with_index()
        |> Enum.reduce(e, fn {a, idx}, acc ->
          p = "$.frontend.assets[#{idx}]"

          if is_map(a) do
            acc
            |> then(&check_unknown_keys(a, @asset_keys, p, &1))
            |> then(&validate_path(a["path"], "#{p}.path", @allowed_extensions, true, &1))
            |> then(&validate_sha256(a["sha256"], "#{p}.sha256", &1))
          else
            [detail(p, "invalid_type", "asset deve ser objeto {path, sha256}") | acc]
          end
        end)

      _ ->
        [detail("$.frontend.assets", "invalid_type", "assets deve ser lista") | errors]
    end
  end

  defp validate_frontend(_, errors),
    do: [detail("$.frontend", "invalid_type", "frontend deve ser objeto") | errors]

  defp validate_backend(nil, errors), do: {nil, nil, errors}

  defp validate_backend(b, errors) when is_map(b) do
    errors = check_unknown_keys(b, @backend_keys, "$.backend", errors)

    {url_code, canonical_url, errors} =
      case b["url"] do
        url when is_binary(url) and byte_size(url) <= 256 ->
          case WallyWest.Integrations.parse_canonical_plugin_url(url) do
            {:ok, parsed} ->
              {nil, parsed.canonical_url, errors}

            {:error, :backend_url_blocked} ->
              {:backend_url_blocked, nil,
               [detail("$.backend.url", "backend_url_blocked", "backend.url bloqueada") | errors]}

            {:error, _} ->
              {nil, nil,
               [
                 detail("$.backend.url", "invalid_url", "backend.url inválida ou não canônica")
                 | errors
               ]}
          end

        _ ->
          {nil, nil,
           [
             detail("$.backend.url", "required", "backend.url é obrigatória (≤ 256 chars)")
             | errors
           ]}
      end

    health = Map.get(b, "health", "/healthz")
    events_path = Map.get(b, "events_path", "/wally/events")
    timeout_ms = Map.get(b, "timeout_ms", 15_000)

    errors = validate_backend_subpath(health, "$.backend.health", errors)
    errors = validate_backend_subpath(events_path, "$.backend.events_path", errors)

    errors =
      if is_integer(timeout_ms) and timeout_ms >= 500 and timeout_ms <= 30_000 do
        errors
      else
        [
          detail(
            "$.backend.timeout_ms",
            "invalid_range",
            "timeout_ms deve estar entre 500 e 30000"
          )
          | errors
        ]
      end

    norm =
      if is_binary(canonical_url) do
        %{
          "url" => canonical_url,
          "health" => health,
          "events_path" => events_path,
          "timeout_ms" => timeout_ms
        }
      else
        nil
      end

    {url_code, norm, errors}
  end

  defp validate_backend(_, errors),
    do: {nil, nil, [detail("$.backend", "invalid_type", "backend deve ser objeto") | errors]}

  defp validate_backend_subpath(val, path, errors) when is_binary(val) do
    cond do
      byte_size(val) > 128 ->
        [detail(path, "max_length", "caminho excede 128 bytes") | errors]

      String.contains?(val, ["..", "//", "\\", "%", "?", "#"]) ->
        [
          detail(path, "invalid_path", "caminho contém caracteres ou segmentos proibidos")
          | errors
        ]

      not Regex.match?(@backend_subpath_regex, val) ->
        [detail(path, "invalid_path", "caminho inválido") | errors]

      true ->
        errors
    end
  end

  defp validate_backend_subpath(_, path, errors),
    do: [detail(path, "invalid_type", "deve ser string") | errors]

  defp validate_events(nil, errors), do: errors

  defp validate_events(events, errors) when is_list(events) do
    errors =
      if length(events) > 5 do
        [detail("$.events", "max_items", "máximo de 5 eventos") | errors]
      else
        errors
      end

    errors =
      if length(Enum.uniq(events)) != length(events) do
        [detail("$.events", "unique_items", "events não pode ter duplicatas") | errors]
      else
        errors
      end

    events
    |> Enum.with_index()
    |> Enum.reduce(errors, fn {ev, idx}, acc ->
      if is_binary(ev) and ev in @allowed_events do
        acc
      else
        [detail("$.events[#{idx}]", "invalid_enum", "evento inválido: #{inspect(ev)}") | acc]
      end
    end)
  end

  defp validate_events(_, errors),
    do: [detail("$.events", "invalid_type", "events deve ser lista") | errors]

  defp validate_extensions(nil, errors), do: errors

  defp validate_extensions(exts, errors) when is_list(exts) do
    errors =
      if length(exts) > 16 do
        [detail("$.extensions", "max_items", "máximo de 16 extensões") | errors]
      else
        errors
      end

    {errors, seen, counts} =
      exts
      |> Enum.with_index()
      |> Enum.reduce({errors, MapSet.new(), %{}}, fn {ext, idx}, {acc_e, acc_seen, acc_cnt} ->
        p = "$.extensions[#{idx}]"

        if is_map(ext) do
          point = ext["point"]
          ext_id = ext["id"]
          acc_e = validate_extension_item(ext, p, acc_e)

          {acc_e, acc_seen} =
            if is_binary(point) and is_binary(ext_id) do
              key = {point, ext_id}

              if MapSet.member?(acc_seen, key) do
                {[
                   detail(p, "duplicate_extension_id", "id duplicado para ponto #{point}") | acc_e
                 ], acc_seen}
              else
                {acc_e, MapSet.put(acc_seen, key)}
              end
            else
              {acc_e, acc_seen}
            end

          acc_cnt =
            if is_binary(point) do
              Map.update(acc_cnt, point, 1, &(&1 + 1))
            else
              acc_cnt
            end

          {acc_e, acc_seen, acc_cnt}
        else
          {[detail(p, "invalid_type", "extensão deve ser objeto") | acc_e], acc_seen, acc_cnt}
        end
      end)

    _ = seen

    Enum.reduce(counts, errors, fn {point, count}, acc ->
      if count > 4 do
        [
          detail("$.extensions", "max_per_point", "máximo de 4 extensões por ponto (#{point})")
          | acc
        ]
      else
        acc
      end
    end)
  end

  defp validate_extensions(_, errors),
    do: [detail("$.extensions", "invalid_type", "extensions deve ser lista") | errors]

  defp validate_extension_item(ext, p, errors) do
    point = ext["point"]
    errors = validate_i18n(ext["title"], "#{p}.title", 80, true, errors)

    errors =
      case ext["id"] do
        id when is_binary(id) ->
          if Regex.match?(@ext_id_regex, id),
            do: errors,
            else: [detail("#{p}.id", "invalid_id", "extension id inválido") | errors]

        _ ->
          [detail("#{p}.id", "required", "extension id obrigatório") | errors]
      end

    errors =
      case ext["icon"] do
        nil -> errors
        icon when is_binary(icon) and icon in @allowed_icons -> errors
        _ -> [detail("#{p}.icon", "invalid_enum", "icon inválido") | errors]
      end

    case point do
      "page" ->
        errors = check_unknown_keys(ext, ~w(point id title icon path menu), p, errors)

        errors =
          case Map.get(ext, "path", "/") do
            path when is_binary(path) ->
              if Regex.match?(@page_path_regex, path),
                do: errors,
                else: [detail("#{p}.path", "invalid_path", "page.path inválido") | errors]

            _ ->
              [detail("#{p}.path", "invalid_type", "page.path deve ser string") | errors]
          end

        case Map.get(ext, "menu", true) do
          m when is_boolean(m) -> errors
          _ -> [detail("#{p}.menu", "invalid_type", "page.menu deve ser boolean") | errors]
        end

      "pipeline.tab" ->
        check_unknown_keys(ext, ~w(point id title icon), p, errors)

      "run.panel" ->
        errors = check_unknown_keys(ext, ~w(point id title icon when_status), p, errors)

        case Map.get(ext, "when_status") do
          nil ->
            errors

          list when is_list(list) ->
            if length(list) <= 6 and Enum.all?(list, &(&1 in @allowed_run_statuses)) do
              errors
            else
              [detail("#{p}.when_status", "invalid_enum", "when_status inválido") | errors]
            end

          _ ->
            [detail("#{p}.when_status", "invalid_type", "when_status deve ser lista") | errors]
        end

      "home.card" ->
        errors = check_unknown_keys(ext, ~w(point id title icon size), p, errors)

        case Map.get(ext, "size", "md") do
          s when s in ["sm", "md", "lg"] ->
            errors

          _ ->
            [detail("#{p}.size", "invalid_enum", "home.card size deve ser sm, md ou lg") | errors]
        end

      _ ->
        [detail("#{p}.point", "invalid_enum", "point inválido") | errors]
    end
  end

  defp validate_coherence(map, errors) do
    has_frontend? = is_map(map["frontend"])
    has_backend? = is_map(map["backend"])
    perms = if is_list(map["permissions"]), do: map["permissions"], else: []
    events = if is_list(map["events"]), do: map["events"], else: []
    exts = if is_list(map["extensions"]), do: map["extensions"], else: []

    errors =
      if not has_frontend? and not has_backend? do
        [
          detail("$", "missing_component", "manifesto deve declarar frontend e/ou backend")
          | errors
        ]
      else
        errors
      end

    errors =
      if exts != [] and not has_frontend? do
        [detail("$.extensions", "coherence", "extensions exige frontend") | errors]
      else
        errors
      end

    errors =
      if events != [] and not has_backend? do
        [detail("$.events", "coherence", "events exige backend") | errors]
      else
        errors
      end

    errors =
      if events != [] and "events:read" not in perms do
        [detail("$.events", "coherence", "events exige permissão events:read") | errors]
      else
        errors
      end

    Enum.reduce(exts, errors, fn ext, acc ->
      case is_map(ext) && ext["point"] do
        "pipeline.tab" ->
          if "pipelines:read" in perms,
            do: acc,
            else: [detail("$.extensions", "coherence", "pipeline.tab exige pipelines:read") | acc]

        "run.panel" ->
          if "runs:read" in perms,
            do: acc,
            else: [detail("$.extensions", "coherence", "run.panel exige runs:read") | acc]

        "home.card" ->
          if "pipelines:read" in perms and "runs:read" in perms,
            do: acc,
            else: [
              detail("$.extensions", "coherence", "home.card exige pipelines:read e runs:read")
              | acc
            ]

        _ ->
          acc
      end
    end)
  end

  defp validate_path(val, path, allowed_exts, true, errors) when is_binary(val) do
    ext = Path.extname(val) |> String.downcase()

    cond do
      byte_size(val) > 128 ->
        [detail(path, "max_length", "caminho excede 128 chars") | errors]

      val in ["wally-plugin.json", ".pkg.sha256"] ->
        [detail(path, "reserved_path", "caminho reservado: #{val}") | errors]

      not Regex.match?(@path_regex, val) ->
        [detail(path, "invalid_path", "caminho inválido ou segmento iniciado por ponto") | errors]

      ext not in allowed_exts ->
        [detail(path, "forbidden_extension", "extensão não permitida: #{ext}") | errors]

      true ->
        errors
    end
  end

  defp validate_path(_, path, _allowed_exts, true, errors),
    do: [detail(path, "required", "caminho obrigatório") | errors]

  defp validate_sha256(val, path, errors) when is_binary(val) do
    if Regex.match?(@sha256_regex, val) do
      errors
    else
      [detail(path, "invalid_sha256", "sha256 deve ter 64 dígitos hex minúsculos") | errors]
    end
  end

  defp validate_sha256(_, path, errors),
    do: [detail(path, "required", "sha256 obrigatório") | errors]

  defp check_unknown_keys(map, allowed, path, errors) do
    Enum.reduce(Map.keys(map), errors, fn k, acc ->
      if k in allowed do
        acc
      else
        [detail("#{path}.#{k}", "additional_property", "chave desconhecida: #{k}") | acc]
      end
    end)
  end

  defp json_depth(_val, d) when d > @max_depth, do: d

  defp json_depth(map, d) when is_map(map) do
    map
    |> Map.values()
    |> Enum.reduce(d + 1, fn v, acc -> max(acc, json_depth(v, d + 1)) end)
  end

  defp json_depth(list, d) when is_list(list) do
    Enum.reduce(list, d + 1, fn v, acc -> max(acc, json_depth(v, d + 1)) end)
  end

  defp json_depth(_, d), do: d

  defp detail(path, code, message) do
    %{"path" => path, "code" => code, "message" => message}
  end
end
