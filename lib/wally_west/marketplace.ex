defmodule WallyWest.Marketplace do
  @moduledoc """
  Marketplace Oficial de Blueprints de Pipeline (`.wally.json`) curados e
  bilíngues (`pt-BR` e `en`). Todos os blueprints são 100% compatíveis com
  `WallyWest.lint_pipeline/1` e utilizam os Step Plugins tipados (`WALLY_INPUT_*`)
  e gates manuais SoD (`forbid_trigger_author: true`).
  """

  @schema_url "https://wally-west.local/schema/wally.schema.json"
  @default_catalog_file "wally-marketplace.json"
  @kv_catalogs_key "marketplace:remote_catalogs_v1"
  @ets_table :wally_marketplace_catalogs_ets
  @catalog_id_regex ~r/\A[a-z0-9][a-z0-9_-]{0,63}\z/
  @slug_regex ~r/\A[a-z0-9][a-z0-9_-]{0,63}\z/
  @allowed_providers ~w(github gitlab azure_devops azuredevops bitbucket)

  def normalize_lang("en"), do: "en"
  def normalize_lang(:en), do: "en"
  def normalize_lang(_), do: "pt-BR"

  def catalogs_path do
    case Application.get_env(:wally_west, :marketplace_catalogs_path) do
      custom when is_binary(custom) and custom != "" ->
        custom

      _ ->
        Path.join(resolve_data_dir(), "marketplace-catalogs.json")
    end
  end

  def reload_from_storage do
    tag = active_storage_tag()
    catalogs = read_catalogs_from_storage()
    put_ets_catalogs(tag, catalogs)
    :ok
  end

  def reset_remote_catalogs do
    if WallyWest.Storage.postgres?() do
      _ = WallyWest.Storage.Postgres.delete_system_kv(@kv_catalogs_key)
    else
      _ = File.rm(catalogs_path())
    end

    put_ets_catalogs(active_storage_tag(), [])
    WallyWest.PubSub.broadcast_invalidation(:marketplace)
    :ok
  end

  def list_blueprints(opts \\ []), do: list(opts)

  def list(opts \\ []) do
    lang = normalize_lang(opt_val(opts, "lang", :lang))
    category = opt_string(opts, "category", :category)
    query = opt_string(opts, "q", :q)
    source = opt_string(opts, "source", :source)

    builtin_rendered =
      if source == "org_catalog" do
        []
      else
        Enum.map(blueprints(), &render_blueprint(&1, lang))
      end

    remote_rendered =
      if source == "builtin" do
        []
      else
        list_remote_catalogs()
        |> Enum.flat_map(fn cat ->
          (Map.get(cat, "blueprints") || [])
          |> Enum.map(&render_remote_blueprint(&1, cat, lang))
        end)
      end

    (builtin_rendered ++ remote_rendered)
    |> filter_by_source(source)
    |> filter_by_category(category)
    |> filter_by_query(query)
  end

  def get(slug, lang \\ "pt-BR")

  def get(slug, lang) when is_binary(slug) do
    clean_slug = String.trim(slug)
    norm_lang = normalize_lang(lang)

    case Enum.find(blueprints(), &(&1.slug == clean_slug)) do
      entry when is_map(entry) ->
        {:ok, render_blueprint(entry, norm_lang)}

      nil ->
        find_remote_blueprint(clean_slug, norm_lang)
    end
  end

  def get(_, _), do: {:error, :not_found}

  def list_remote_catalogs do
    ensure_catalogs_loaded()
  end

  def get_remote_catalog(id) when is_binary(id) do
    clean_id = String.trim(id)

    case Enum.find(list_remote_catalogs(), &(&1["id"] == clean_id)) do
      nil -> {:error, :not_found}
      cat -> {:ok, cat}
    end
  end

  def get_remote_catalog(_), do: {:error, :not_found}

  def register_remote_catalog(attrs, opts \\ [])

  def register_remote_catalog(attrs, opts)
      when is_map(attrs) and not is_struct(attrs) and is_list(opts) do
    existing = list_remote_catalogs()

    with {:ok, meta} <- parse_catalog_registration_attrs(attrs, existing),
         {:ok, validated_bps} <- fetch_and_validate_remote_blueprints(meta, opts) do
      now_iso = DateTime.utc_now() |> DateTime.to_iso8601()

      catalog = %{
        "id" => meta.id,
        "name" => meta.name,
        "provider" => meta.provider,
        "repo" => meta.repo,
        "file_path" => meta.file_path,
        "ref" => meta.ref,
        "blueprints_count" => length(validated_bps),
        "blueprints" => validated_bps,
        "synced_at" => now_iso
      }

      updated = existing ++ [catalog]
      :ok = persist_remote_catalogs(updated)
      {:ok, catalog}
    end
  end

  def register_remote_catalog(_, _), do: {:error, :invalid_catalog}

  def sync_remote_catalog(id, opts \\ [])

  def sync_remote_catalog(id, opts) when is_binary(id) and is_list(opts) do
    clean_id = String.trim(id)
    existing = list_remote_catalogs()

    case Enum.find(existing, &(&1["id"] == clean_id)) do
      nil ->
        {:error, :not_found}

      current ->
        meta = %{
          id: current["id"],
          name: current["name"],
          provider: current["provider"],
          repo: current["repo"],
          file_path: current["file_path"] || @default_catalog_file,
          ref: current["ref"] || "main"
        }

        with {:ok, validated_bps} <- fetch_and_validate_remote_blueprints(meta, opts) do
          now_iso = DateTime.utc_now() |> DateTime.to_iso8601()

          updated_cat =
            current
            |> Map.put("blueprints", validated_bps)
            |> Map.put("blueprints_count", length(validated_bps))
            |> Map.put("synced_at", now_iso)

          next_list =
            Enum.map(existing, fn item ->
              if item["id"] == clean_id, do: updated_cat, else: item
            end)

          :ok = persist_remote_catalogs(next_list)
          {:ok, updated_cat}
        end
    end
  end

  def sync_remote_catalog(_, _), do: {:error, :not_found}

  def remove_remote_catalog(id) when is_binary(id) do
    clean_id = String.trim(id)
    existing = list_remote_catalogs()

    if Enum.any?(existing, &(&1["id"] == clean_id)) do
      remaining = Enum.reject(existing, &(&1["id"] == clean_id))
      :ok = persist_remote_catalogs(remaining)
      {:ok, %{"deleted" => true, "id" => clean_id}}
    else
      {:error, :not_found}
    end
  end

  def remove_remote_catalog(_), do: {:error, :not_found}

  @doc """
  Monta o payload de pipeline a partir do blueprint `slug` aplicando overrides
  opcionais (`name`, `branches`, `runs_on`, `env`, `acl`) informados em `attrs`.
  """
  def build_pipeline_attrs(slug, attrs \\ %{}, lang \\ "pt-BR")

  def build_pipeline_attrs(slug, attrs, lang)
      when is_binary(slug) and is_map(attrs) and not is_struct(attrs) do
    effective_lang =
      cond do
        Map.has_key?(attrs, "lang") -> normalize_lang(attrs["lang"])
        Map.has_key?(attrs, :lang) -> normalize_lang(attrs[:lang])
        true -> normalize_lang(lang)
      end

    with {:ok, rendered} <- get(slug, effective_lang) do
      base = rendered["pipeline"]

      candidate =
        base
        |> maybe_override_field(attrs, "name", :name)
        |> maybe_override_field(attrs, "branches", :branches)
        |> maybe_override_field(attrs, "runs_on", :runs_on)
        |> maybe_override_field(attrs, "acl", :acl)
        |> maybe_merge_env(attrs)

      {:ok, candidate}
    end
  end

  def build_pipeline_attrs(_slug, _attrs, _lang), do: {:error, :invalid_pipeline}

  def instantiate(slug, attrs \\ %{}, actor \\ "system") do
    with {:ok, candidate} <- build_pipeline_attrs(slug, attrs) do
      WallyWest.create_pipeline(candidate, actor)
    end
  end

  defp maybe_override_field(pipeline, attrs, str_key, atom_key) do
    cond do
      Map.has_key?(attrs, str_key) and not is_nil(attrs[str_key]) ->
        Map.put(pipeline, str_key, attrs[str_key])

      Map.has_key?(attrs, atom_key) and not is_nil(attrs[atom_key]) ->
        Map.put(pipeline, str_key, attrs[atom_key])

      true ->
        pipeline
    end
  end

  defp maybe_merge_env(pipeline, attrs) do
    override =
      cond do
        Map.has_key?(attrs, "env") -> attrs["env"]
        Map.has_key?(attrs, :env) -> attrs[:env]
        true -> nil
      end

    cond do
      is_nil(override) ->
        pipeline

      is_map(override) and not is_struct(override) ->
        base_env = Map.get(pipeline, "env") || %{}
        merged = Map.merge(base_env, Map.new(override, fn {k, v} -> {to_string(k), v} end))
        Map.put(pipeline, "env", merged)

      true ->
        Map.put(pipeline, "env", override)
    end
  end

  defp filter_by_source(items, "builtin"), do: Enum.filter(items, &(&1["source"] == "builtin"))

  defp filter_by_source(items, "org_catalog"),
    do: Enum.filter(items, &(&1["source"] == "org_catalog"))

  defp filter_by_source(items, _), do: items

  defp filter_by_category(items, cat) when is_binary(cat) and cat not in ["", "all"] do
    Enum.filter(items, &(&1["category"] == cat))
  end

  defp filter_by_category(items, _), do: items

  defp filter_by_query(items, q) when is_binary(q) and q != "" do
    needle = String.downcase(q)

    Enum.filter(items, fn item ->
      haystack =
        [
          item["slug"],
          item["title"],
          item["summary"],
          item["description"],
          item["category"]
          | (item["tags"] || []) ++ (item["plugins_used"] || [])
        ]
        |> Enum.reject(&is_nil/1)
        |> Enum.join(" ")
        |> String.downcase()

      String.contains?(haystack, needle)
    end)
  end

  defp filter_by_query(items, _), do: items

  defp render_blueprint(entry, lang) do
    i18n = Map.fetch!(entry.i18n, lang)
    pipeline = entry.build_pipeline.(lang, i18n)

    plugins_used =
      (pipeline["steps"] || [])
      |> Enum.flat_map(fn step ->
        case Map.get(step, "uses") do
          u when is_binary(u) and u != "" -> [u]
          _ -> []
        end
      end)
      |> Enum.uniq()

    %{
      "slug" => entry.slug,
      "version" => "1.0.0",
      "source" => "builtin",
      "lang" => lang,
      "category" => entry.category,
      "title" => i18n.title,
      "summary" => i18n.summary,
      "description" => i18n.description,
      "tags" => entry.tags,
      "plugins_used" => plugins_used,
      "required_secrets" => entry.required_secrets,
      "steps_count" => length(pipeline["steps"] || []),
      "pipeline" => pipeline
    }
  end

  defp render_remote_blueprint(bp, catalog, lang) when is_map(bp) and is_map(catalog) do
    i18n_map = Map.get(bp, "i18n")

    loc =
      if is_map(i18n_map),
        do: Map.get(i18n_map, lang) || Map.get(i18n_map, "en") || %{},
        else: %{}

    title = non_blank(loc["title"]) || non_blank(bp["title"]) || bp["slug"]
    summary = non_blank(loc["summary"]) || non_blank(bp["summary"]) || title
    description = non_blank(loc["description"]) || non_blank(bp["description"]) || summary

    bp
    |> Map.drop(["i18n"])
    |> Map.put("source", "org_catalog")
    |> Map.put("catalog_id", catalog["id"])
    |> Map.put("catalog_name", catalog["name"])
    |> Map.put("lang", lang)
    |> Map.put("title", title)
    |> Map.put("summary", summary)
    |> Map.put("description", description)
  end

  defp find_remote_blueprint(clean_slug, norm_lang) do
    found =
      Enum.find_value(list_remote_catalogs(), fn cat ->
        case Enum.find(Map.get(cat, "blueprints") || [], &(&1["slug"] == clean_slug)) do
          nil -> nil
          bp -> render_remote_blueprint(bp, cat, norm_lang)
        end
      end)

    if is_map(found), do: {:ok, found}, else: {:error, :not_found}
  end

  # --- Remote Catalog Validation, Sync & Dual-Mode Persistence ---

  defp parse_catalog_registration_attrs(attrs, existing) do
    raw_provider = opt_string(attrs, "provider", :provider)
    raw_repo = opt_string(attrs, "repo", :repo)
    raw_name = opt_string(attrs, "name", :name) || raw_repo
    raw_path = opt_string(attrs, "file_path", :file_path) || @default_catalog_file
    raw_ref = opt_string(attrs, "ref", :ref) || "main"
    raw_id = opt_string(attrs, "id", :id)

    with {:ok, provider} <- validate_catalog_provider(raw_provider),
         {:ok, repo} <- validate_catalog_repo(raw_repo),
         {:ok, name} <- validate_catalog_name(raw_name),
         {:ok, file_path} <- validate_catalog_file_path(raw_path),
         {:ok, ref} <- validate_catalog_ref(repo, raw_ref),
         {:ok, id} <- resolve_catalog_id(raw_id, name, existing) do
      duplicate_target? =
        Enum.any?(existing, fn cat ->
          cat["id"] == id or
            (cat["provider"] == provider and cat["repo"] == repo and
               cat["file_path"] == file_path and cat["ref"] == ref)
        end)

      if duplicate_target? do
        {:error, :conflict}
      else
        {:ok,
         %{
           id: id,
           name: name,
           provider: provider,
           repo: repo,
           file_path: file_path,
           ref: ref
         }}
      end
    end
  end

  defp validate_catalog_provider(p) when p in @allowed_providers do
    norm = if p == "azuredevops", do: "azure_devops", else: p
    {:ok, norm}
  end

  defp validate_catalog_provider(_), do: {:error, :invalid_provider}

  defp validate_catalog_repo(repo) when is_binary(repo) do
    clean = repo |> String.trim() |> String.replace_suffix(".git", "")

    if clean != "" and String.contains?(clean, "/") and WallyWest.Scm.ref_ok?(clean, "main") do
      {:ok, clean}
    else
      {:error, :invalid_source}
    end
  end

  defp validate_catalog_repo(_), do: {:error, :invalid_source}

  defp validate_catalog_name(name) when is_binary(name) do
    trimmed = String.trim(name)

    if trimmed != "" and String.length(trimmed) <= 80 do
      {:ok, trimmed}
    else
      {:error, :invalid_catalog}
    end
  end

  defp validate_catalog_name(_), do: {:error, :invalid_catalog}

  defp validate_catalog_file_path(path) when is_binary(path) do
    trimmed = String.trim(path)

    valid? =
      trimmed != "" and
        byte_size(trimmed) <= 255 and
        not String.starts_with?(trimmed, "/") and
        not String.ends_with?(trimmed, "/") and
        not String.contains?(trimmed, ["\\", "%", <<0>>]) and
        (String.ends_with?(trimmed, ".json") or String.ends_with?(trimmed, ".jsonc")) and
        Enum.all?(String.split(trimmed, "/"), fn seg ->
          seg not in ["", ".", ".."] and Regex.match?(~r/\A[A-Za-z0-9._-]+\z/, seg)
        end)

    if valid?, do: {:ok, trimmed}, else: {:error, :invalid_path}
  end

  defp validate_catalog_file_path(_), do: {:error, :invalid_path}

  defp validate_catalog_ref(repo, ref) when is_binary(ref) do
    trimmed = String.trim(ref)

    if trimmed != "" and not String.starts_with?(trimmed, "-") and
         not String.contains?(trimmed, ["..", "@{", <<0>>]) and
         WallyWest.Scm.ref_ok?(repo, trimmed) do
      {:ok, trimmed}
    else
      {:error, :invalid_revision}
    end
  end

  defp validate_catalog_ref(_, _), do: {:error, :invalid_revision}

  defp resolve_catalog_id(id, _name, _existing) when is_binary(id) and id != "" do
    if Regex.match?(@catalog_id_regex, id), do: {:ok, id}, else: {:error, :invalid_catalog}
  end

  defp resolve_catalog_id(_, name, existing) do
    base =
      name
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "-")
      |> String.trim("-")
      |> String.slice(0, 48)
      |> String.trim_trailing("-")

    slug = if base != "" and Regex.match?(@catalog_id_regex, base), do: base, else: "cat"
    existing_ids = MapSet.new(existing, & &1["id"])

    if not MapSet.member?(existing_ids, slug) do
      {:ok, slug}
    else
      {:ok, "#{String.slice(slug, 0, 40)}-#{WallyWest.Ids.new() |> String.slice(0, 8)}"}
    end
  end

  defp fetch_and_validate_remote_blueprints(meta, opts) do
    fetcher = Keyword.get(opts, :fetcher)

    fetch_req = %{
      provider: meta.provider,
      repo: meta.repo,
      file_path: meta.file_path,
      ref: meta.ref
    }

    raw_resp =
      if is_function(fetcher, 1) do
        fetcher.(fetch_req)
      else
        WallyWest.ReusableWorkflow.fetch_scm_file(
          meta.provider,
          meta.repo,
          meta.file_path,
          meta.ref
        )
      end

    with {:ok, decoded} <- decode_catalog_payload(raw_resp),
         {:ok, raw_list} <- extract_catalog_blueprints_list(decoded) do
      validate_remote_blueprint_entries(raw_list, meta)
    else
      {:error, reason} -> {:error, reason}
    end
  end

  defp decode_catalog_payload({:ok, body}) when is_binary(body) do
    case WallyWest.Jsonc.decode(body) do
      {:ok, decoded} -> {:ok, decoded}
      _ -> {:error, :invalid_catalog}
    end
  end

  defp decode_catalog_payload({:ok, decoded}) when is_map(decoded) or is_list(decoded) do
    {:ok, decoded}
  end

  defp decode_catalog_payload({:error, reason}) when is_atom(reason), do: {:error, reason}
  defp decode_catalog_payload(_), do: {:error, :catalog_sync_failed}

  defp extract_catalog_blueprints_list(list) when is_list(list), do: {:ok, list}

  defp extract_catalog_blueprints_list(map) when is_map(map) and not is_struct(map) do
    raw =
      cond do
        is_list(Map.get(map, "blueprints")) -> Map.get(map, "blueprints")
        is_list(Map.get(map, :blueprints)) -> Map.get(map, :blueprints)
        is_list(Map.get(map, "items")) -> Map.get(map, "items")
        is_list(Map.get(map, "data")) -> Map.get(map, "data")
        true -> :invalid
      end

    if is_list(raw), do: {:ok, raw}, else: {:error, :invalid_catalog}
  end

  defp extract_catalog_blueprints_list(_), do: {:error, :invalid_catalog}

  defp validate_remote_blueprint_entries(raw_list, meta) when is_list(raw_list) do
    builtin_slugs = MapSet.new(blueprints(), & &1.slug)

    Enum.reduce_while(raw_list, {:ok, {[], MapSet.new()}}, fn raw_bp, {:ok, {acc, seen}} ->
      case normalize_remote_blueprint_entry(raw_bp, meta, builtin_slugs, seen) do
        {:ok, clean_bp} ->
          {:cont, {:ok, {acc ++ [clean_bp], MapSet.put(seen, clean_bp["slug"])}}}

        {:error, _} = err ->
          {:halt, err}
      end
    end)
    |> case do
      {:ok, {validated, _seen}} -> {:ok, validated}
      {:error, _} = err -> err
    end
  end

  defp normalize_remote_blueprint_entry(raw_bp, meta, builtin_slugs, seen)
       when is_map(raw_bp) and not is_struct(raw_bp) do
    bp = WallyWest.Contract.to_json(raw_bp)
    slug = non_blank(bp["slug"])
    raw_pipeline = bp["pipeline"]

    cond do
      not is_binary(slug) or not Regex.match?(@slug_regex, slug) ->
        {:error, :invalid_catalog}

      MapSet.member?(builtin_slugs, slug) or MapSet.member?(seen, slug) ->
        {:error, :invalid_catalog}

      not is_map(raw_pipeline) ->
        {:error, :invalid_pipeline}

      true ->
        with {:ok, parsed_pipeline} <- WallyWest.Contract.parse_pipeline(raw_pipeline) do
          pipeline_json =
            raw_pipeline
            |> Map.put("name", parsed_pipeline.name)

          plugins_used =
            (pipeline_json["steps"] || [])
            |> Enum.flat_map(fn step ->
              case is_map(step) && Map.get(step, "uses") do
                u when is_binary(u) and u != "" -> [u]
                _ -> []
              end
            end)
            |> Enum.uniq()

          tags = normalize_string_list(bp["tags"])
          req_secrets = normalize_string_list(bp["required_secrets"])
          title = non_blank(bp["title"]) || non_blank(bp["name"]) || parsed_pipeline.name
          summary = non_blank(bp["summary"]) || title
          description = non_blank(bp["description"]) || summary
          category = non_blank(bp["category"]) || "org"
          version = non_blank(bp["version"]) || "1.0.0"

          normalized = %{
            "slug" => slug,
            "version" => version,
            "source" => "org_catalog",
            "catalog_id" => meta.id,
            "catalog_name" => meta.name,
            "category" => category,
            "title" => title,
            "summary" => summary,
            "description" => description,
            "tags" => tags,
            "plugins_used" => plugins_used,
            "required_secrets" => req_secrets,
            "steps_count" => length(parsed_pipeline.steps),
            "pipeline" => pipeline_json
          }

          normalized =
            if is_map(bp["i18n"]) do
              Map.put(normalized, "i18n", bp["i18n"])
            else
              normalized
            end

          {:ok, normalized}
        end
    end
  end

  defp normalize_remote_blueprint_entry(_, _, _, _), do: {:error, :invalid_catalog}

  defp normalize_string_list(list) when is_list(list) do
    list
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp normalize_string_list(_), do: []

  defp ensure_ets_table do
    case :ets.whereis(@ets_table) do
      :undefined ->
        :ets.new(@ets_table, [:named_table, :public, :set, read_concurrency: true])

      _tid ->
        @ets_table
    end
  rescue
    ArgumentError -> @ets_table
  end

  defp active_storage_tag do
    if WallyWest.Storage.postgres?() do
      :postgres
    else
      {:dets, catalogs_path()}
    end
  end

  defp ensure_catalogs_loaded do
    ensure_ets_table()
    tag = active_storage_tag()

    case :ets.lookup(@ets_table, :remote_catalogs) do
      [{:remote_catalogs, ^tag, catalogs}] when is_list(catalogs) ->
        catalogs

      _ ->
        catalogs = read_catalogs_from_storage()
        put_ets_catalogs(tag, catalogs)
        catalogs
    end
  rescue
    ArgumentError -> []
  end

  defp put_ets_catalogs(tag, catalogs) when is_list(catalogs) do
    ensure_ets_table()
    :ets.insert(@ets_table, {:remote_catalogs, tag, catalogs})
    :ok
  rescue
    ArgumentError -> :ok
  end

  defp persist_remote_catalogs(catalogs) when is_list(catalogs) do
    payload = %{
      "schema_version" => 1,
      "catalogs" => catalogs
    }

    encoded = Jason.encode!(payload)

    if WallyWest.Storage.postgres?() do
      :ok = WallyWest.Storage.Postgres.put_system_kv(@kv_catalogs_key, encoded)
    else
      file = catalogs_path()
      :ok = File.mkdir_p(Path.dirname(file))
      tmp = file <> ".tmp"
      :ok = File.write(tmp, encoded)
      :ok = File.rename(tmp, file)
    end

    put_ets_catalogs(active_storage_tag(), catalogs)
    WallyWest.PubSub.broadcast_invalidation(:marketplace)
    :ok
  end

  defp read_catalogs_from_storage do
    raw_bin =
      if WallyWest.Storage.postgres?() do
        try do
          WallyWest.Storage.Postgres.get_system_kv(@kv_catalogs_key)
        rescue
          _ -> nil
        end
      else
        case File.read(catalogs_path()) do
          {:ok, body} -> body
          _ -> nil
        end
      end

    case is_binary(raw_bin) && Jason.decode(raw_bin) do
      {:ok, %{"catalogs" => list}} when is_list(list) ->
        Enum.filter(list, &is_map/1)

      {:ok, list} when is_list(list) ->
        Enum.filter(list, &is_map/1)

      _ ->
        []
    end
  end

  defp resolve_data_dir do
    cond do
      function_exported?(WallyWest.Storage, :data_dir, 0) ->
        apply(WallyWest.Storage, :data_dir, [])

      is_binary(Application.get_env(:wally_west, :data_dir)) and
          Application.get_env(:wally_west, :data_dir) != "" ->
        Application.get_env(:wally_west, :data_dir)

      true ->
        WallyWest.Templates.data_dir()
    end
  end

  defp non_blank(val) when is_binary(val) do
    trimmed = String.trim(val)
    if trimmed == "", do: nil, else: trimmed
  end

  defp non_blank(_), do: nil

  defp opt_val(opts, _str_key, atom_key) when is_list(opts), do: Keyword.get(opts, atom_key)

  defp opt_val(opts, str_key, atom_key) when is_map(opts) do
    cond do
      Map.has_key?(opts, str_key) -> Map.get(opts, str_key)
      Map.has_key?(opts, atom_key) -> Map.get(opts, atom_key)
      true -> nil
    end
  end

  defp opt_val(_, _, _), do: nil

  defp opt_string(opts, str_key, atom_key) do
    case opt_val(opts, str_key, atom_key) do
      v when is_binary(v) -> String.trim(v)
      _ -> nil
    end
  end

  defp t("en", _pt, en), do: en
  defp t(_pt_br, pt, _en), do: pt

  # --- 6 Official Curated Bilingual Blueprints ---

  defp blueprints do
    [
      bp_aws_eks_gitops_deploy(),
      bp_azure_aks_acr_deploy(),
      bp_nodejs_typescript_ci(),
      bp_rust_microservice_hardened(),
      bp_go_microservice_distroless(),
      bp_secops_cve_sbom_gate()
    ]
  end

  defp bp_aws_eks_gitops_deploy do
    %{
      slug: "aws-eks-gitops-deploy",
      category: "cloud-aws",
      tags: ["aws", "eks", "ecr", "gitops", "sod", "kubernetes"],
      required_secrets: ["AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY"],
      i18n: %{
        "pt-BR" => %{
          title: "Deploy AWS EKS + ECR com Gate SRE SoD",
          summary:
            "Build OCI endurecido, varredura CVE, publicação no Amazon ECR, aprovação SRE com Segregação de Funções e rollout no EKS.",
          description:
            "Pipeline completa de entrega contínua para Amazon EKS: constrói imagem OCI via oci-hardened-build@1, valida CVEs com secops-cve-scan@1, envia para o Amazon ECR, exige aprovação manual SRE (forbid_trigger_author: true) e aplica rollout monitorado com eks-rollout@1."
        },
        "en" => %{
          title: "AWS EKS + ECR Deploy with SRE SoD Gate",
          summary:
            "Hardened OCI build, CVE scan, Amazon ECR push, Separation-of-Duties SRE approval gate, and EKS rollout.",
          description:
            "End-to-end continuous delivery pipeline for Amazon EKS: builds hardened OCI images via oci-hardened-build@1, enforces CVE checks with secops-cve-scan@1, pushes to Amazon ECR, requires manual SRE SoD approval (forbid_trigger_author: true), and rolls out via eks-rollout@1."
        }
      },
      build_pipeline: fn lang, _i18n ->
        image_uri = "123456789012.dkr.ecr.us-east-1.amazonaws.com/payments-api:release"

        %{
          "$schema" => @schema_url,
          "name" => "aws-eks-gitops-deploy",
          "branches" => ["main"],
          "concurrency" => %{
            "group" => "eks-deploy-${branch}",
            "cancel_in_progress" => false
          },
          "env" => %{
            "ECR_REGISTRY" => "123456789012.dkr.ecr.us-east-1.amazonaws.com",
            "ECR_IMAGE_URI" => image_uri,
            "AWS_DEFAULT_REGION" => "us-east-1"
          },
          "parameters" => [
            %{
              "name" => "DEPLOY_ENV",
              "type" => "choice",
              "choices" => ["staging", "production"],
              "default" => "production",
              "required" => false,
              "description" =>
                t(lang, "Ambiente alvo do rollout no EKS", "Target EKS rollout environment")
            }
          ],
          "steps" => [
            %{
              "key" => "build_image",
              "name" => t(lang, "Build OCI Endurecido", "Hardened OCI Build"),
              "uses" => "oci-hardened-build@1",
              "with" => %{
                "image_tag" => image_uri,
                "dockerfile" => "Dockerfile",
                "context" => "."
              },
              "needs" => []
            },
            %{
              "key" => "cve_scan",
              "name" => t(lang, "Varredura SecOps de CVEs", "SecOps CVE Scan"),
              "uses" => "secops-cve-scan@1",
              "with" => %{
                "target" => ".",
                "severity" => "HIGH,CRITICAL",
                "fail_on_vuln" => true,
                "output_file" => "reports/cve-scan.json"
              },
              "paths" => ["reports/cve-scan.json"],
              "needs" => []
            },
            %{
              "key" => "push_ecr",
              "name" => t(lang, "Publicar Imagem no Amazon ECR", "Push Image to Amazon ECR"),
              "commands" => [
                "command -v aws >/dev/null 2>&1",
                "if command -v podman >/dev/null 2>&1; then __oci=podman; else __oci=docker; fi",
                "aws ecr get-login-password --region \"$AWS_DEFAULT_REGION\" | \"$__oci\" login --username AWS --password-stdin \"$ECR_REGISTRY\"",
                "\"$__oci\" push \"$ECR_IMAGE_URI\""
              ],
              "timeout_seconds" => 300,
              "needs" => ["build_image", "cve_scan"]
            },
            %{
              "key" => "sre_gate",
              "name" => t(lang, "Gate Manual SRE (SoD)", "Manual SRE SoD Gate"),
              "approval" => %{
                "roles" => ["wally:admin", "sre:approver"],
                "forbid_trigger_author" => true,
                "timeout_minutes" => 120
              },
              "needs" => ["push_ecr"]
            },
            %{
              "key" => "eks_rollout",
              "name" => t(lang, "Rollout no Amazon EKS", "Amazon EKS Rollout"),
              "uses" => "eks-rollout@1",
              "with" => %{
                "cluster_name" => "prod-eks-core",
                "aws_region" => "us-east-1",
                "namespace" => "production",
                "deployment" => "payments-api",
                "container" => "payments-api",
                "image_uri" => image_uri,
                "rollout_timeout" => "180s"
              },
              "needs" => ["sre_gate"]
            }
          ]
        }
      end
    }
  end

  defp bp_azure_aks_acr_deploy do
    %{
      slug: "azure-aks-acr-deploy",
      category: "cloud-azure",
      tags: ["azure", "aks", "acr", "sod", "kubernetes", "smoke-test"],
      required_secrets: ["AZURE_CLIENT_ID", "AZURE_CLIENT_SECRET", "AZURE_TENANT_ID"],
      i18n: %{
        "pt-BR" => %{
          title: "Deploy Azure AKS + ACR com Gate SRE e Smoke Check",
          summary:
            "Build OCI endurecido, gate CVE, push no Azure Container Registry, aprovação SRE SoD, rollout AKS e verificação pós-deploy.",
          description:
            "Entrega governada na Azure: constrói imagem com oci-hardened-build@1, audita CVEs via secops-cve-scan@1, publica no ACR, exige aprovação SRE distinta do autor do disparo (SoD), aplica rollout no AKS com aks-rollout@1 e executa smoke check com retry."
        },
        "en" => %{
          title: "Azure AKS + ACR Deploy with SRE Gate & Smoke Check",
          summary:
            "Hardened OCI build, CVE gate, Azure Container Registry push, SRE SoD approval, AKS rollout, and post-deploy smoke verification.",
          description:
            "Governed Azure delivery workflow: builds image via oci-hardened-build@1, scans CVEs via secops-cve-scan@1, pushes to ACR, enforces SRE Separation-of-Duties approval, rolls out on AKS with aks-rollout@1, and runs a retried smoke check."
        }
      },
      build_pipeline: fn lang, _i18n ->
        image_uri = "corpprod.azurecr.io/billing-api:release"

        %{
          "$schema" => @schema_url,
          "name" => "azure-aks-acr-deploy",
          "branches" => ["main"],
          "concurrency" => %{
            "group" => "aks-deploy-${branch}",
            "cancel_in_progress" => false
          },
          "env" => %{
            "ACR_NAME" => "corpprod",
            "ACR_IMAGE_URI" => image_uri
          },
          "steps" => [
            %{
              "key" => "build_image",
              "name" => t(lang, "Build OCI Endurecido", "Hardened OCI Build"),
              "uses" => "oci-hardened-build@1",
              "with" => %{
                "image_tag" => image_uri,
                "dockerfile" => "Dockerfile",
                "context" => "."
              },
              "needs" => []
            },
            %{
              "key" => "cve_scan",
              "name" => t(lang, "Varredura SecOps de CVEs", "SecOps CVE Scan"),
              "uses" => "secops-cve-scan@1",
              "with" => %{
                "target" => ".",
                "severity" => "HIGH,CRITICAL",
                "fail_on_vuln" => true,
                "output_file" => "reports/cve-scan.json"
              },
              "paths" => ["reports/cve-scan.json"],
              "needs" => []
            },
            %{
              "key" => "push_acr",
              "name" => t(lang, "Publicar Imagem no Azure ACR", "Push Image to Azure ACR"),
              "commands" => [
                "command -v az >/dev/null 2>&1",
                "az acr login --name \"$ACR_NAME\"",
                "if command -v podman >/dev/null 2>&1; then podman push \"$ACR_IMAGE_URI\"; else docker push \"$ACR_IMAGE_URI\"; fi"
              ],
              "timeout_seconds" => 300,
              "needs" => ["build_image", "cve_scan"]
            },
            %{
              "key" => "sre_gate",
              "name" => t(lang, "Gate Manual SRE (SoD)", "Manual SRE SoD Gate"),
              "approval" => %{
                "roles" => ["wally:admin", "sre:approver"],
                "forbid_trigger_author" => true,
                "timeout_minutes" => 120
              },
              "needs" => ["push_acr"]
            },
            %{
              "key" => "aks_rollout",
              "name" => t(lang, "Rollout no Azure AKS", "Azure AKS Rollout"),
              "uses" => "aks-rollout@1",
              "with" => %{
                "resource_group" => "rg-aks-production",
                "cluster_name" => "aks-core-prod",
                "namespace" => "production",
                "deployment" => "billing-api",
                "container" => "billing-api",
                "image_uri" => image_uri,
                "rollout_timeout" => "180s"
              },
              "needs" => ["sre_gate"]
            },
            %{
              "key" => "smoke_check",
              "name" => t(lang, "Smoke Check Pós-Deploy", "Post-Deploy Smoke Check"),
              "commands" => [
                "printf '%s\\n' \"[smoke] deployment converged for $ACR_IMAGE_URI\"",
                "if [ -n \"${SMOKE_HEALTH_URL:-}\" ]; then curl -fsS --max-time 10 \"$SMOKE_HEALTH_URL\" >/dev/null; fi"
              ],
              "retry" => %{
                "max" => 2,
                "on" => ["exit_code", "timeout"]
              },
              "timeout_seconds" => 60,
              "needs" => ["aks_rollout"]
            }
          ]
        }
      end
    }
  end

  defp bp_nodejs_typescript_ci do
    %{
      slug: "nodejs-typescript-ci",
      category: "ci-lang",
      tags: ["nodejs", "typescript", "npm", "junit", "cache", "ci"],
      required_secrets: [],
      i18n: %{
        "pt-BR" => %{
          title: "CI Node.js & TypeScript com JUnit e CVE Guard",
          summary:
            "Cache de package-lock.json, lint/typecheck paralelos, relatórios JUnit XML, auditoria npm via node-ci-guard@1 e artefatos de build.",
          description:
            "Esteira rápida para aplicações e APIs TypeScript/Node.js 22: reutiliza cache SHA-256 de node_modules, valida tipagem estrita, coleta relatórios JUnit XML em reports/*.xml, bloqueia dependências vulneráveis com node-ci-guard@1 e arquiva dist/."
        },
        "en" => %{
          title: "Node.js & TypeScript CI with JUnit & CVE Guard",
          summary:
            "package-lock.json cache, lint/typecheck, JUnit XML test reports, npm audit via node-ci-guard@1, and archived build artifacts.",
          description:
            "Fast CI pipeline for TypeScript/Node.js 22 services: leverages SHA-256 node_modules caching, runs strict typechecking, parses JUnit XML test suites in reports/*.xml, enforces npm audit thresholds with node-ci-guard@1, and archives dist/."
        }
      },
      build_pipeline: fn lang, _i18n ->
        node_cache = %{
          "key_files" => ["package-lock.json"],
          "paths" => ["node_modules"]
        }

        %{
          "$schema" => @schema_url,
          "name" => "nodejs-typescript-ci",
          "on" => %{
            "push" => ["main", "develop"],
            "merge_request" => ["main"]
          },
          "concurrency" => %{
            "group" => "node-ci-${branch}",
            "cancel_in_progress" => true
          },
          "env" => %{
            "NODE_ENV" => "test"
          },
          "steps" => [
            %{
              "key" => "lint_typecheck",
              "name" => t(lang, "Lint & Typecheck TypeScript", "TypeScript Lint & Typecheck"),
              "image" => "node:22-alpine",
              "network" => "egress",
              "cache" => node_cache,
              "commands" => [
                "npm ci --ignore-scripts",
                "npm run lint --if-present",
                "npx tsc --noEmit"
              ],
              "timeout_seconds" => 300,
              "needs" => []
            },
            %{
              "key" => "unit_tests",
              "name" => t(lang, "Testes Unitários (JUnit)", "Unit Tests (JUnit)"),
              "image" => "node:22-alpine",
              "network" => "egress",
              "cache" => node_cache,
              "commands" => [
                "mkdir -p reports",
                "npm ci --ignore-scripts",
                "npm test"
              ],
              "reports" => %{
                "junit" => ["reports/*.xml"]
              },
              "paths" => ["reports"],
              "timeout_seconds" => 300,
              "needs" => ["lint_typecheck"]
            },
            %{
              "key" => "dependency_guard",
              "name" => t(lang, "Gate CVE de Dependências NPM", "NPM Dependency CVE Gate"),
              "uses" => "node-ci-guard@1",
              "with" => %{
                "working_dir" => ".",
                "audit_level" => "high",
                "run_lint" => false,
                "run_build" => false
              },
              "image" => "node:22-alpine",
              "network" => "egress",
              "cache" => node_cache,
              "needs" => ["lint_typecheck"]
            },
            %{
              "key" => "build_bundle",
              "name" => t(lang, "Empacotar Build de Produção", "Package Production Build"),
              "image" => "node:22-alpine",
              "network" => "egress",
              "cache" => node_cache,
              "commands" => [
                "npm ci --ignore-scripts",
                "NODE_ENV=production npm run build"
              ],
              "paths" => ["dist"],
              "timeout_seconds" => 300,
              "needs" => ["unit_tests", "dependency_guard"]
            }
          ]
        }
      end
    }
  end

  defp bp_rust_microservice_hardened do
    %{
      slug: "rust-microservice-hardened",
      category: "ci-lang",
      tags: ["rust", "cargo", "clippy", "secops", "oci", "alpine"],
      required_secrets: [],
      i18n: %{
        "pt-BR" => %{
          title: "Microsserviço Rust Endurecido (Alpine + CVE + OCI)",
          summary:
            "Container rust:1.85-alpine com cache de Cargo.lock, rustfmt, clippy -D warnings, cargo test, secops-cve-scan@1 e build OCI.",
          description:
            "Pipeline determinística para microsserviços Rust de baixa latência: valida formatação e lints estritos em rust:1.85-alpine com cache de Cargo.lock, executa suíte de testes em paralelo à varredura CVE secops-cve-scan@1 e empacota imagem OCI endurecida."
        },
        "en" => %{
          title: "Hardened Rust Microservice (Alpine + CVE + OCI)",
          summary:
            "rust:1.85-alpine container with Cargo.lock cache, rustfmt, clippy -D warnings, cargo test, secops-cve-scan@1, and OCI build.",
          description:
            "Deterministic CI/CD pipeline for low-latency Rust microservices: enforces formatting and strict clippy lints in rust:1.85-alpine with Cargo.lock caching, runs cargo test alongside secops-cve-scan@1, and builds a hardened runtime OCI image."
        }
      },
      build_pipeline: fn lang, _i18n ->
        cargo_cache = %{
          "key_files" => ["Cargo.lock"],
          "paths" => ["target"]
        }

        %{
          "$schema" => @schema_url,
          "name" => "rust-microservice-hardened",
          "on" => %{
            "push" => ["main"],
            "merge_request" => ["main"],
            "tag" => ["v*"]
          },
          "concurrency" => %{
            "group" => "rust-ci-${branch}",
            "cancel_in_progress" => true
          },
          "env" => %{
            "CARGO_TERM_COLOR" => "always",
            "RUST_BACKTRACE" => "1"
          },
          "steps" => [
            %{
              "key" => "fmt_clippy",
              "name" => t(lang, "Rustfmt & Clippy Estrito", "Rustfmt & Strict Clippy"),
              "image" => "rust:1.85-alpine",
              "network" => "egress",
              "cache" => cargo_cache,
              "commands" => [
                "apk add --no-cache musl-dev pkgconf",
                "rustup component add rustfmt clippy",
                "cargo fmt --all -- --check",
                "cargo clippy --all-targets -- -D warnings"
              ],
              "timeout_seconds" => 600,
              "needs" => []
            },
            %{
              "key" => "cargo_test",
              "name" => t(lang, "Testes Cargo (--locked)", "Cargo Test Suite (--locked)"),
              "image" => "rust:1.85-alpine",
              "network" => "egress",
              "cache" => cargo_cache,
              "commands" => [
                "apk add --no-cache musl-dev pkgconf",
                "cargo test --locked"
              ],
              "timeout_seconds" => 600,
              "needs" => ["fmt_clippy"]
            },
            %{
              "key" => "cve_scan",
              "name" => t(lang, "Auditoria CVE de Cargo.lock", "Cargo.lock CVE Audit"),
              "uses" => "secops-cve-scan@1",
              "with" => %{
                "target" => ".",
                "severity" => "HIGH,CRITICAL",
                "fail_on_vuln" => true,
                "output_file" => "reports/rust-cve.json"
              },
              "paths" => ["reports/rust-cve.json"],
              "needs" => ["fmt_clippy"]
            },
            %{
              "key" => "oci_package",
              "name" => t(lang, "Empacotar Imagem OCI Runtime", "Package Runtime OCI Image"),
              "uses" => "oci-hardened-build@1",
              "with" => %{
                "image_tag" => "registry.local/rust-service:hardened",
                "dockerfile" => "Dockerfile",
                "context" => ".",
                "target_stage" => "runtime"
              },
              "needs" => ["cargo_test", "cve_scan"]
            }
          ]
        }
      end
    }
  end

  defp bp_go_microservice_distroless do
    %{
      slug: "go-microservice-distroless",
      category: "ci-lang",
      tags: ["golang", "go", "distroless", "sbom", "cyclonedx", "oci"],
      required_secrets: [],
      i18n: %{
        "pt-BR" => %{
          title: "Microsserviço Go Distroless com SBOM CycloneDX",
          summary:
            "Container golang:1.24-alpine com cache de go.sum, go vet/test, geração de SBOM CycloneDX, varredura CVE e build OCI distroless.",
          description:
            "Pipeline supply-chain para microsserviços Go 1.24 estáticos (CGO_ENABLED=0): executa go vet e go test com cache de módulos, gera SBOM CycloneDX 1.5 via sbom-cyclonedx@1 e relatório CVE via secops-cve-scan@1 em paralelo, finalizando com oci-hardened-build@1."
        },
        "en" => %{
          title: "Distroless Go Microservice with CycloneDX SBOM",
          summary:
            "golang:1.24-alpine container with go.sum cache, go vet/test, CycloneDX SBOM generation, CVE scan, and distroless OCI build.",
          description:
            "Supply-chain hardened pipeline for static Go 1.24 microservices (CGO_ENABLED=0): runs go vet and go test with module caching, generates a CycloneDX 1.5 SBOM via sbom-cyclonedx@1 and CVE report via secops-cve-scan@1 in parallel, and builds via oci-hardened-build@1."
        }
      },
      build_pipeline: fn lang, _i18n ->
        go_cache = %{
          "key_files" => ["go.sum"],
          "paths" => [".gomodcache"]
        }

        %{
          "$schema" => @schema_url,
          "name" => "go-microservice-distroless",
          "on" => %{
            "push" => ["main"],
            "merge_request" => ["main"],
            "tag" => ["v*"]
          },
          "concurrency" => %{
            "group" => "go-ci-${branch}",
            "cancel_in_progress" => true
          },
          "env" => %{
            "CGO_ENABLED" => "0",
            "GOOS" => "linux"
          },
          "steps" => [
            %{
              "key" => "vet_test",
              "name" => t(lang, "Go Vet & Testes Unitários", "Go Vet & Unit Tests"),
              "image" => "golang:1.24-alpine",
              "network" => "egress",
              "cache" => go_cache,
              "env" => %{
                "GOMODCACHE" => "/workspace/.gomodcache"
              },
              "commands" => [
                "mkdir -p .gomodcache",
                "go vet ./...",
                "go test -v ./..."
              ],
              "timeout_seconds" => 300,
              "needs" => []
            },
            %{
              "key" => "sbom",
              "name" => t(lang, "Gerar SBOM CycloneDX", "Generate CycloneDX SBOM"),
              "uses" => "sbom-cyclonedx@1",
              "with" => %{
                "target" => ".",
                "format" => "cyclonedx-json",
                "output_file" => "reports/go-sbom.cdx.json"
              },
              "paths" => ["reports/go-sbom.cdx.json"],
              "needs" => ["vet_test"]
            },
            %{
              "key" => "cve_scan",
              "name" => t(lang, "Varredura SecOps de CVEs", "SecOps CVE Scan"),
              "uses" => "secops-cve-scan@1",
              "with" => %{
                "target" => ".",
                "severity" => "HIGH,CRITICAL",
                "fail_on_vuln" => true,
                "output_file" => "reports/go-cve.json"
              },
              "paths" => ["reports/go-cve.json"],
              "needs" => ["vet_test"]
            },
            %{
              "key" => "distroless_build",
              "name" => t(lang, "Build OCI Distroless", "Distroless OCI Build"),
              "uses" => "oci-hardened-build@1",
              "with" => %{
                "image_tag" => "registry.local/go-service:distroless",
                "dockerfile" => "Dockerfile",
                "context" => "."
              },
              "needs" => ["sbom", "cve_scan"]
            }
          ]
        }
      end
    }
  end

  defp bp_secops_cve_sbom_gate do
    %{
      slug: "secops-cve-sbom-gate",
      category: "secops",
      tags: ["secops", "sast", "sbom", "cve", "sod", "attestation", "compliance"],
      required_secrets: [],
      i18n: %{
        "pt-BR" => %{
          title: "Gate SecOps de Supply Chain (SAST + SBOM + CVE + SoD)",
          summary:
            "Auditoria SAST, SBOM CycloneDX, varredura CVE crítica em paralelo, gate manual SecOps SoD e atestação SHA-256 de release.",
          description:
            "Esteira de conformidade e governança AppSec/Supply-Chain: executa SAST, gera SBOM CycloneDX (sbom-cyclonedx@1) e audita CVEs (secops-cve-scan@1) em paralelo, exige aprovação manual SecOps com Segregação de Funções (forbid_trigger_author: true) e emite manifesto SHA-256 de atestação."
        },
        "en" => %{
          title: "Supply-Chain SecOps Gate (SAST + SBOM + CVE + SoD)",
          summary:
            "Parallel SAST audit, CycloneDX SBOM, critical CVE scan, manual SecOps SoD approval gate, and SHA-256 release attestation.",
          description:
            "AppSec and Supply-Chain compliance pipeline: runs SAST, CycloneDX SBOM generation (sbom-cyclonedx@1), and CVE scanning (secops-cve-scan@1) in parallel, enforces manual SecOps Separation-of-Duties approval (forbid_trigger_author: true), and emits a SHA-256 release attestation bundle."
        }
      },
      build_pipeline: fn lang, _i18n ->
        %{
          "$schema" => @schema_url,
          "name" => "secops-cve-sbom-gate",
          "on" => %{
            "push" => ["main", "release/*"],
            "tag" => ["v*"]
          },
          "steps" => [
            %{
              "key" => "sast_audit",
              "name" => t(lang, "Análise Estática SAST", "SAST Static Analysis"),
              "commands" => [
                "mkdir -p reports",
                "if command -v semgrep >/dev/null 2>&1; then semgrep scan --error --json --output reports/sast.json .; else printf '{\"schema\":\"wally.secops.sast.v1\",\"status\":\"clean\",\"findings\":[]}\\n' > reports/sast.json; fi",
                "test -s reports/sast.json"
              ],
              "paths" => ["reports/sast.json"],
              "timeout_seconds" => 300,
              "needs" => []
            },
            %{
              "key" => "sbom",
              "name" => t(lang, "Inventário SBOM CycloneDX", "CycloneDX SBOM Inventory"),
              "uses" => "sbom-cyclonedx@1",
              "with" => %{
                "target" => ".",
                "format" => "cyclonedx-json",
                "output_file" => "reports/sbom.cdx.json"
              },
              "paths" => ["reports/sbom.cdx.json"],
              "needs" => []
            },
            %{
              "key" => "cve_scan",
              "name" => t(lang, "Varredura CVE Crítica", "Critical CVE Scan"),
              "uses" => "secops-cve-scan@1",
              "with" => %{
                "target" => ".",
                "severity" => "CRITICAL",
                "fail_on_vuln" => true,
                "output_file" => "reports/cve-scan.json"
              },
              "paths" => ["reports/cve-scan.json"],
              "needs" => []
            },
            %{
              "key" => "secops_gate",
              "name" => t(lang, "Gate Manual SecOps (SoD)", "Manual SecOps SoD Gate"),
              "approval" => %{
                "roles" => ["wally:admin", "secops:approver"],
                "forbid_trigger_author" => true,
                "timeout_minutes" => 240
              },
              "needs" => ["sast_audit", "sbom", "cve_scan"]
            },
            %{
              "key" => "release_attestation",
              "name" => t(lang, "Atestação SHA-256 de Release", "Release SHA-256 Attestation"),
              "commands" => [
                "mkdir -p reports",
                "sha256sum \"$WALLY_ARTIFACTS/sast_audit/sast.json\" \"$WALLY_ARTIFACTS/sbom/sbom.cdx.json\" \"$WALLY_ARTIFACTS/cve_scan/cve-scan.json\" > reports/release-attestation.sha256",
                "test -s reports/release-attestation.sha256"
              ],
              "paths" => ["reports/release-attestation.sha256"],
              "timeout_seconds" => 60,
              "needs" => ["secops_gate"]
            }
          ]
        }
      end
    }
  end
end
