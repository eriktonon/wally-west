defmodule WallyWest.Docs do
  @moduledoc """
  Catálogo e leitor seguro da documentação Markdown embarcada do Wally West.

  Opera estritamente orientado por `manifest.json` (zero construção de caminho a partir de
  input HTTP) e valida todos os segmentos no filesystem via `File.ls/1` + `File.lstat/1`
  (recusando symlinks e path traversal).
  """

  @slug_regex ~r/\A[a-z0-9][a-z0-9_-]{1,79}\z/
  @rel_md_regex ~r/\A[A-Za-z0-9._\/-]+\.md\z/
  @image_file_regex ~r/\A[a-z0-9][a-z0-9._-]{1,95}\.(png|webp)\z/

  def docs_dir do
    root = File.cwd!()

    candidates =
      case Application.get_env(:wally_west, :docs_dir) do
        dir when is_binary(dir) and dir != "" -> [dir]
        _ -> []
      end ++
        [
          Path.join(root, "docs"),
          Path.join(root, "priv/static/docs"),
          Application.app_dir(:wally_west, "priv/static/docs")
        ]

    Enum.find(candidates, fn dir ->
      match?({:ok, %File.Stat{type: :directory}}, File.lstat(dir)) and
        match?({:ok, %File.Stat{type: :regular}}, File.lstat(Path.join(dir, "manifest.json")))
    end)
  end

  def list_docs(lang \\ "pt-BR") do
    with {:ok, catalog} <- load_catalog(lang) do
      {:ok,
       %{
         version: catalog.version,
         default_slug: catalog.default_slug,
         categories: catalog.categories,
         articles: Enum.map(catalog.entries, &article_summary/1)
       }}
    end
  end

  def get_doc(slug, lang \\ "pt-BR")

  def get_doc(slug, lang) when is_binary(slug) do
    if Regex.match?(@slug_regex, slug) do
      case load_catalog(lang) do
        {:ok, catalog} ->
          case Enum.find_index(catalog.entries, &(&1.slug == slug)) do
            nil ->
              {:error, :not_found}

            idx ->
              entry = Enum.at(catalog.entries, idx)
              prev = neighbor_link(catalog.entries, idx - 1)
              next = neighbor_link(catalog.entries, idx + 1)

              {:ok,
               entry
               |> article_summary()
               |> Map.merge(%{
                 frontmatter: entry.frontmatter,
                 markdown: entry.markdown,
                 prev: prev,
                 next: next
               })}
          end

        {:error, :docs_unavailable} ->
          {:error, :not_found}
      end
    else
      {:error, :not_found}
    end
  end

  def get_doc(_, _), do: {:error, :not_found}

  def read_image(file) when is_binary(file) do
    with true <-
           not String.contains?(file, "..") and
             Regex.match?(@image_file_regex, file),
         dir when is_binary(dir) <- docs_dir(),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(dir),
         img_dir = Path.join(dir, "img"),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(img_dir),
         {:ok, entries} <- File.ls(img_dir),
         disk_entry when is_binary(disk_entry) <- Enum.find(entries, &(&1 == file)),
         img_path = Path.join(img_dir, disk_entry),
         {:ok, %File.Stat{type: :regular}} <- File.lstat(img_path),
         {:ok, body} <- File.read(img_path) do
      {:ok, image_mime(disk_entry), body}
    else
      _ -> {:error, :not_found}
    end
  end

  def read_image(_), do: {:error, :not_found}

  def strip_frontmatter(raw) when is_binary(raw) do
    clean = String.replace_prefix(raw, "\uFEFF", "")

    case split_yaml_frontmatter(clean) do
      {:ok, yaml_block, rest} ->
        {parse_simple_frontmatter(yaml_block), String.trim_leading(rest, "\n")}

      :none ->
        {%{}, clean}
    end
  end

  def extract_headings(markdown) when is_binary(markdown) do
    markdown
    |> String.split(~r/\r?\n/)
    |> Enum.reduce({nil, []}, fn line, {fence, acc} ->
      trimmed = String.trim_leading(line)

      case toggle_fence(fence, trimmed) do
        {:toggled, next_fence} ->
          {next_fence, acc}

        :unchanged when is_nil(fence) ->
          case parse_heading_line(trimmed) do
            {:ok, heading} -> {nil, [heading | acc]}
            :none -> {nil, acc}
          end

        :unchanged ->
          {fence, acc}
      end
    end)
    |> elem(1)
    |> Enum.reverse()
  end

  # --- Internal Manifest & Filesystem Verification ---

  # O idioma nunca é usado como segmento de caminho. As imagens ficam na raiz comum.
  defp catalog_dir(root, "pt-BR"), do: root
  defp catalog_dir(root, "en"), do: Path.join(root, "en")
  defp catalog_dir(_, _), do: nil

  defp load_catalog(lang) do
    with root when is_binary(root) <- docs_dir(),
         dir when is_binary(dir) <- catalog_dir(root, lang),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(dir),
         {:ok, raw_manifest} <- read_manifest(dir),
         {:ok, categories, categories_by_id} <- parse_categories(raw_manifest["categories"]),
         {:ok, entries} <- parse_articles(dir, raw_manifest["articles"], categories_by_id) do
      version =
        case raw_manifest["version"] do
          v when is_binary(v) and v != "" -> v
          _ -> WallyWest.version()
        end

      default_slug = resolve_default_slug(raw_manifest["default_slug"], entries)

      {:ok,
       %{
         version: version,
         default_slug: default_slug,
         categories: categories,
         entries: entries
       }}
    else
      _ -> {:error, :docs_unavailable}
    end
  end

  defp read_manifest(dir) do
    manifest_path = Path.join(dir, "manifest.json")

    with {:ok, %File.Stat{type: :regular}} <- File.lstat(manifest_path),
         {:ok, raw} <- File.read(manifest_path),
         {:ok, decoded} when is_map(decoded) <- Jason.decode(raw) do
      {:ok, decoded}
    else
      _ -> {:error, :docs_unavailable}
    end
  end

  defp parse_categories(raw_categories) when is_list(raw_categories) and raw_categories != [] do
    normalized =
      raw_categories
      |> Enum.with_index(1)
      |> Enum.reduce_while([], fn {cat, idx}, acc ->
        cat_id = if is_map(cat), do: cat["id"] || cat["slug"] || cat["key"], else: nil
        cat_title = if is_map(cat), do: cat["title"] || cat["label"] || cat["name"], else: nil

        if is_binary(cat_id) and Regex.match?(@slug_regex, cat_id) and
             is_binary(cat_title) and String.trim(cat_title) != "" do
          order =
            case Map.get(cat, "order") do
              n when is_integer(n) -> n
              _ -> idx
            end

          desc =
            case Map.get(cat, "description") do
              d when is_binary(d) -> String.trim(d)
              _ -> ""
            end

          item = %{
            id: cat_id,
            slug: cat_id,
            title: String.trim(cat_title),
            order: order,
            description: desc,
            _idx: idx
          }

          {:cont, [item | acc]}
        else
          {:halt, :error}
        end
      end)

    case normalized do
      :error ->
        {:error, :docs_unavailable}

      items ->
        sorted =
          items
          |> Enum.sort_by(&{&1.order, &1._idx})
          |> Enum.map(&Map.delete(&1, :_idx))

        by_id =
          sorted
          |> Enum.with_index(1)
          |> Map.new(fn {cat, global_rank} -> {cat.id, Map.put(cat, :_rank, global_rank)} end)

        {:ok, sorted, by_id}
    end
  end

  defp parse_categories(_), do: {:error, :docs_unavailable}

  defp parse_articles(dir, raw_articles, categories_by_id) when is_list(raw_articles) do
    entries =
      raw_articles
      |> Enum.with_index(1)
      |> Enum.flat_map(fn {raw_art, idx} ->
        case build_article_entry(dir, raw_art, idx, categories_by_id) do
          {:ok, entry} -> [entry]
          :skip -> []
        end
      end)
      |> Enum.uniq_by(& &1.slug)
      |> Enum.sort_by(&{&1._cat_rank, &1.order, &1._idx})

    {:ok, entries}
  end

  defp parse_articles(_dir, _raw, _categories_by_id), do: {:error, :docs_unavailable}

  defp build_article_entry(dir, raw_art, idx, categories_by_id) when is_map(raw_art) do
    slug = raw_art["slug"]
    title = raw_art["title"]
    cat_id = raw_art["category"] || raw_art["category_id"]
    rel_file = raw_art["file"] || raw_art["path"]

    with true <- is_binary(slug) and Regex.match?(@slug_regex, slug),
         true <- is_binary(title) and String.trim(title) != "",
         %{title: cat_title, _rank: cat_rank} <- Map.get(categories_by_id, cat_id),
         {:ok, raw_md} <- read_verified_markdown(dir, rel_file) do
      {frontmatter, clean_md} = strip_frontmatter(raw_md)
      headings = extract_headings(clean_md)

      order =
        case raw_art["order"] do
          n when is_integer(n) -> n
          _ -> idx
        end

      summary =
        case raw_art["summary"] || raw_art["description"] do
          s when is_binary(s) -> String.trim(s)
          _ -> ""
        end

      tags =
        case raw_art["tags"] do
          list when is_list(list) ->
            list
            |> Enum.filter(&is_binary/1)
            |> Enum.map(&String.trim/1)
            |> Enum.reject(&(&1 == ""))

          _ ->
            []
        end

      reading_minutes =
        case raw_art["reading_minutes"] do
          n when is_integer(n) and n > 0 -> n
          _ -> estimate_reading_minutes(clean_md)
        end

      related_route =
        case raw_art["related_route"] do
          r when is_binary(r) ->
            trimmed = String.trim(r)
            if Regex.match?(~r/\A#\/[A-Za-z0-9_\/-]*\z/, trimmed), do: trimmed, else: nil

          _ ->
            nil
        end

      related_label =
        case raw_art["related_label"] do
          l when is_binary(l) and l != "" -> String.trim(l)
          _ -> nil
        end

      {:ok,
       %{
         slug: slug,
         title: String.trim(title),
         summary: summary,
         category: cat_id,
         category_title: cat_title,
         order: order,
         file: String.trim(rel_file),
         reading_minutes: reading_minutes,
         related_route: related_route,
         related_label: related_label,
         tags: tags,
         headings: headings,
         frontmatter: frontmatter,
         markdown: clean_md,
         _cat_rank: cat_rank,
         _idx: idx
       }}
    else
      _ -> :skip
    end
  end

  defp build_article_entry(_dir, _raw_art, _idx, _categories_by_id), do: :skip

  defp read_verified_markdown(base_dir, rel_file) when is_binary(rel_file) do
    trimmed = String.trim(rel_file)

    with true <-
           trimmed != "" and
             not String.starts_with?(trimmed, "/") and
             not String.contains?(trimmed, "..") and
             not String.contains?(trimmed, "\\") and
             Regex.match?(@rel_md_regex, trimmed),
         segments = Path.split(trimmed),
         true <- segments != [] and not Enum.any?(segments, &(&1 in ["", ".", ".."])),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(base_dir) do
      walk_verified_segments(base_dir, segments)
    else
      _ -> :error
    end
  end

  defp read_verified_markdown(_, _), do: :error

  defp walk_verified_segments(curr_dir, [leaf]) do
    with {:ok, entries} <- File.ls(curr_dir),
         disk_leaf when is_binary(disk_leaf) <- Enum.find(entries, &(&1 == leaf)),
         target_path = Path.join(curr_dir, disk_leaf),
         {:ok, %File.Stat{type: :regular}} <- File.lstat(target_path),
         {:ok, content} <- File.read(target_path),
         true <- String.valid?(content) do
      {:ok, content}
    else
      _ -> :error
    end
  end

  defp walk_verified_segments(curr_dir, [dir_seg | rest]) do
    with {:ok, entries} <- File.ls(curr_dir),
         disk_seg when is_binary(disk_seg) <- Enum.find(entries, &(&1 == dir_seg)),
         next_dir = Path.join(curr_dir, disk_seg),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(next_dir) do
      walk_verified_segments(next_dir, rest)
    else
      _ -> :error
    end
  end

  defp article_summary(entry) do
    %{
      slug: entry.slug,
      title: entry.title,
      summary: entry.summary,
      category: entry.category,
      category_title: entry.category_title,
      order: entry.order,
      file: entry.file,
      reading_minutes: entry.reading_minutes,
      related_route: entry.related_route,
      related_label: entry.related_label,
      tags: entry.tags,
      headings: entry.headings
    }
  end

  defp neighbor_link(_entries, idx) when idx < 0, do: nil

  defp neighbor_link(entries, idx) do
    case Enum.at(entries, idx) do
      %{slug: slug, title: title} -> %{slug: slug, title: title}
      _ -> nil
    end
  end

  defp resolve_default_slug(candidate, entries) do
    cond do
      is_binary(candidate) and Enum.any?(entries, &(&1.slug == candidate)) ->
        candidate

      entries != [] ->
        hd(entries).slug

      true ->
        nil
    end
  end

  defp split_yaml_frontmatter(text) do
    case Regex.run(~r/\A---[ \t]*\r?\n(.*?\r?\n)---[ \t]*(?:\r?\n|\z)(.*)\z/s, text) do
      [_, yaml_block, rest] -> {:ok, yaml_block, rest}
      _ -> :none
    end
  end

  defp parse_simple_frontmatter(yaml_block) do
    yaml_block
    |> String.split(~r/\r?\n/, trim: true)
    |> Enum.reduce(%{}, fn line, acc ->
      trimmed = String.trim(line)

      if trimmed == "" or String.starts_with?(trimmed, "#") do
        acc
      else
        case String.split(trimmed, ":", parts: 2) do
          [k, v] ->
            key = String.trim(k)

            val =
              v
              |> String.trim()
              |> String.trim_leading("\"")
              |> String.trim_trailing("\"")
              |> String.trim_leading("'")
              |> String.trim_trailing("'")

            if key != "", do: Map.put(acc, key, val), else: acc

          _ ->
            acc
        end
      end
    end)
  end

  defp toggle_fence(nil, trimmed) do
    cond do
      String.starts_with?(trimmed, "```") -> {:toggled, "```"}
      String.starts_with?(trimmed, "~~~") -> {:toggled, "~~~"}
      true -> :unchanged
    end
  end

  defp toggle_fence(marker, trimmed) when is_binary(marker) do
    if String.starts_with?(trimmed, marker) do
      {:toggled, nil}
    else
      :unchanged
    end
  end

  defp parse_heading_line(trimmed) do
    cond do
      match = Regex.run(~r/\A\#\#\s+(.+?)\s*\#*\s*\z/, trimmed) ->
        [_, text] = match
        {:ok, %{level: 2, text: String.trim(text)}}

      match = Regex.run(~r/\A\#\#\#\s+(.+?)\s*\#*\s*\z/, trimmed) ->
        [_, text] = match
        {:ok, %{level: 3, text: String.trim(text)}}

      true ->
        :none
    end
  end

  defp estimate_reading_minutes(markdown) do
    words =
      markdown
      |> String.split(~r/\s+/, trim: true)
      |> length()

    max(1, div(words + 199, 200))
  end

  defp image_mime(name) do
    if String.ends_with?(name, ".webp"), do: "image/webp", else: "image/png"
  end
end
