defmodule WallyWest.DocsTest do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  @opts WallyWest.Router.init([])

  @png_1x1 Base.decode64!(
             "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
           )
  @webp_stub <<"RIFF", 12::little-32, "WEBP", "VP8 ", 0::32>>

  setup do
    saved_docs_dir = Application.fetch_env(:wally_west, :docs_dir)
    saved_ui_dir = Application.fetch_env(:wally_west, :ui_dir)
    saved_serve_ui = Application.fetch_env(:wally_west, :serve_ui)
    saved_admin_token = System.get_env("WALLY_ADMIN_TOKEN")

    Application.delete_env(:wally_west, :docs_dir)
    Application.delete_env(:wally_west, :ui_dir)
    Application.put_env(:wally_west, :serve_ui, false)
    System.delete_env("WALLY_ADMIN_TOKEN")

    on_exit(fn ->
      restore_app_env(:docs_dir, saved_docs_dir)
      restore_app_env(:ui_dir, saved_ui_dir)
      restore_app_env(:serve_ui, saved_serve_ui)

      if is_nil(saved_admin_token) do
        System.delete_env("WALLY_ADMIN_TOKEN")
      else
        System.put_env("WALLY_ADMIN_TOKEN", saved_admin_token)
      end
    end)

    :ok
  end

  test "catálogo real em docs/manifest.json expõe as 5 categorias canônicas de produto, headings sem falsos positivos de fence, strip de frontmatter e guarda AdminToken" do
    resp = conn(:get, "/api/v1/docs") |> WallyWest.Router.call(@opts)
    assert resp.status == 200
    assert get_resp_header(resp, "content-language") == ["pt-BR"]
    catalog = Jason.decode!(resp.resp_body)

    assert catalog["version"] == "1.2.1"
    assert catalog["default_slug"] == "introducao-e-arquitetura"

    assert Enum.map(catalog["categories"], & &1["id"]) == [
             "visao-geral",
             "operacao-e-deploy",
             "guia-de-steps-e-dag",
             "integracoes-e-cofre",
             "referencia-api-e-seguranca"
           ]

    seed = Enum.find(catalog["articles"], &(&1["slug"] == "introducao-e-arquitetura"))
    assert is_map(seed)
    assert seed["category"] == "visao-geral"
    assert seed["category_title"] == "Visão Geral & Arquitetura"
    assert is_list(seed["headings"]) and seed["headings"] != []

    heading_texts = Enum.map(seed["headings"], & &1["text"])
    assert Enum.any?(heading_texts, &String.contains?(&1, "Propósito e Escopo"))
    assert "Garantias Operacionais do Nó" in heading_texts
    refute Enum.any?(heading_texts, &String.contains?(&1, "Comentário dentro de bloco cercado"))

    art_resp =
      conn(:get, "/api/v1/docs/introducao-e-arquitetura")
      |> WallyWest.Router.call(@opts)

    assert art_resp.status == 200
    assert get_resp_header(art_resp, "content-language") == ["pt-BR"]
    article = Jason.decode!(art_resp.resp_body)
    assert article["slug"] == "introducao-e-arquitetura"
    assert article["frontmatter"]["slug"] == "introducao-e-arquitetura"
    assert String.starts_with?(article["markdown"], "# Introdução e Arquitetura do Wally West")
    refute String.starts_with?(article["markdown"], "---")

    valid_category_ids = Enum.map(catalog["categories"], & &1["id"])

    for {slug, expected_token} <- [
          {"marketplace-e-step-actions", "WALLY_INPUT_"},
          {"sdk-plugins-acoplamento-codigo", "/api/v1/plugin-packages"},
          {"servidor-mcp-controle-llms", "WALLY_MCP_MODE"}
        ] do
      guide_entry = Enum.find(catalog["articles"], &(&1["slug"] == slug))
      assert is_map(guide_entry), "Slug esperado ausente em docs/manifest.json: #{slug}"
      assert guide_entry["category"] in valid_category_ids
      assert is_list(guide_entry["headings"]) and guide_entry["headings"] != []

      for lang <- ["pt-BR", "en"] do
        guide_resp =
          conn(:get, "/api/v1/docs/#{slug}?lang=#{lang}")
          |> WallyWest.Router.call(@opts)

        assert guide_resp.status == 200, "GET /api/v1/docs/#{slug}?lang=#{lang} falhou"
        assert get_resp_header(guide_resp, "content-language") == [lang]
        guide_article = Jason.decode!(guide_resp.resp_body)
        assert guide_article["slug"] == slug
        assert String.starts_with?(guide_article["markdown"], "# ")
        refute String.starts_with?(guide_article["markdown"], "---")
        assert guide_article["markdown"] =~ expected_token
      end
    end

    # Proteção WALLY_ADMIN_TOKEN em /api/v1/docs e /api/v1/docs/:slug
    System.put_env("WALLY_ADMIN_TOKEN", "docs-admin-token-99")

    assert conn(:get, "/api/v1/docs") |> WallyWest.Router.call(@opts) |> Map.fetch!(:status) ==
             401

    assert conn(:get, "/api/v1/docs/introducao-e-arquitetura")
           |> WallyWest.Router.call(@opts)
           |> Map.fetch!(:status) == 401

    for path <- ["/api/v1/docs", "/api/v1/docs/introducao-e-arquitetura"] do
      denied = conn(:get, path <> "?lang=en") |> WallyWest.Router.call(@opts)
      assert denied.status == 401
    end

    authed =
      conn(:get, "/api/v1/docs/introducao-e-arquitetura")
      |> put_req_header("authorization", "Bearer docs-admin-token-99")
      |> WallyWest.Router.call(@opts)

    assert authed.status == 200
  end

  test "lang=en traduz o índice de busca, artigo e vizinhos sem mudar as rotas ou a ordem" do
    pt = docs_json("/api/v1/docs?lang=pt-BR", "pt-BR")
    en = docs_json("/api/v1/docs?lang=en", "en")
    assert en["version"] == pt["version"]
    assert en["default_slug"] == pt["default_slug"]
    assert Enum.map(en["categories"], & &1["id"]) == Enum.map(pt["categories"], & &1["id"])

    fields = ~w(slug category order file reading_minutes related_route)

    assert Enum.map(en["articles"], &Map.take(&1, fields)) ==
             Enum.map(pt["articles"], &Map.take(&1, fields))

    [first, second, third | _] = en["articles"]
    assert hd(en["categories"])["title"] == "Overview & Architecture"
    assert first["category_title"] == "Overview & Architecture"
    assert first["title"] =~ "Introduction"
    assert first["summary"] =~ "queue"
    assert "architecture" in first["tags"]
    assert first["related_label"] == "Open Dashboard"
    assert Enum.any?(first["headings"], &(&1["text"] =~ "Purpose and Scope"))

    article = docs_json("/api/v1/docs/#{first["slug"]}?lang=en", "en")
    assert article["frontmatter"]["slug"] == first["slug"]
    assert article["title"] == first["title"]
    assert article["headings"] == first["headings"]
    assert String.starts_with?(article["markdown"], "# Introduction")
    assert article["markdown"] =~ "/docs/img/"
    assert article["prev"] == nil
    assert article["next"] == Map.take(second, ~w(slug title))

    middle = docs_json("/api/v1/docs/#{second["slug"]}?lang=en", "en")
    assert middle["prev"] == Map.take(first, ~w(slug title))
    assert middle["next"] == Map.take(third, ~w(slug title))
  end

  test "lang não seleciona caminhos arbitrários e en recusa symlinks sem servir o original" do
    root = Path.join(System.tmp_dir!(), "wally-docs-lang-" <> WallyWest.Ids.new())
    en = Path.join(root, "en")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf(root) end)

    manifest = %{
      categories: [%{id: "intro", title: "Introdução"}],
      articles: [%{slug: "guia", title: "Guia", category: "intro", file: "guia.md"}]
    }

    File.write!(Path.join(root, "manifest.json"), Jason.encode!(manifest))
    File.write!(Path.join(root, "guia.md"), "# Guia")
    Application.put_env(:wally_west, :docs_dir, root)

    :ok = File.ln_s(root, en)
    assert docs_json("/api/v1/docs/guia?lang=en%2F..", "pt-BR")["markdown"] == "# Guia"
    assert_english_unavailable()

    File.rm!(en)
    File.mkdir!(en)
    :ok = File.ln_s(Path.join(root, "manifest.json"), Path.join(en, "manifest.json"))
    assert_english_unavailable()

    File.rm!(Path.join(en, "manifest.json"))
    File.write!(Path.join(en, "manifest.json"), Jason.encode!(manifest))
    :ok = File.ln_s(Path.join(root, "guia.md"), Path.join(en, "guia.md"))
    assert docs_json("/api/v1/docs?lang=en", "en")["articles"] == []
    denied = conn(:get, "/api/v1/docs/guia?lang=en") |> WallyWest.Router.call(@opts)
    assert denied.status == 404
  end

  test "OpenAPI documenta lang opcional e Content-Language nas duas operações" do
    paths = WallyWest.openapi_spec()["paths"]

    for path <- ["/api/v1/docs", "/api/v1/docs/{slug}"] do
      op = paths[path]["get"]
      lang = Enum.find(op["parameters"], &(&1["name"] == "lang"))
      assert lang["in"] == "query"
      assert lang["required"] == false
      assert lang["schema"]["default"] == "pt-BR"
      assert lang["schema"]["enum"] == ["pt-BR", "en"]
      header = op["responses"]["200"]["headers"]["Content-Language"]
      assert header["schema"]["enum"] == lang["schema"]["enum"]
    end
  end

  test "ordenação global prev/next, strip YAML, bloqueio de path traversal e rejeição de symlinks em .md e diretórios" do
    tmp_docs = Path.join(System.tmp_dir!(), "wally-docs-test-" <> WallyWest.Ids.new())
    cat1_dir = Path.join(tmp_docs, "01-fundamentos")
    cat2_dir = Path.join(tmp_docs, "02-seguranca")
    File.mkdir_p!(cat1_dir)
    File.mkdir_p!(cat2_dir)
    on_exit(fn -> File.rm_rf(tmp_docs) end)

    File.write!(
      Path.join(cat1_dir, "primeiro.md"),
      """
      ---
      title: "Primeiro Guia"
      author: "Wally West Team"
      ---

      # Primeiro Guia

      ## Seção Inicial

      ```elixir
      ## Falso Heading Dentro de Código
      ```

      ### Subseção Real
      """
    )

    File.write!(
      Path.join(cat1_dir, "segundo.md"),
      """
      # Segundo Guia

      ~~~bash
      ### Falso Heading Com Tilde
      ~~~

      ## Configuração Básica
      """
    )

    File.write!(
      Path.join(cat2_dir, "terceiro.md"),
      """
      ---
      title: 'Terceiro Guia'
      ---
      # Terceiro Guia

      ## Blindagem OWASP
      """
    )

    # Symlink direto de arquivo .md e symlink de diretório intermediário
    :ok = File.ln_s("/etc/passwd", Path.join(cat1_dir, "symlink-leak.md"))
    :ok = File.ln_s("/etc", Path.join(tmp_docs, "03-symdir"))

    manifest = %{
      "version" => "0.1.0",
      "default_slug" => "guia-primeiro",
      "categories" => [
        %{"id" => "seguranca", "title" => "Segurança", "order" => 2},
        %{"id" => "fundamentos", "title" => "Fundamentos", "order" => 1}
      ],
      "articles" => [
        %{
          "slug" => "guia-terceiro",
          "title" => "Terceiro Guia",
          "category" => "seguranca",
          "order" => 1,
          "file" => "02-seguranca/terceiro.md"
        },
        %{
          "slug" => "guia-segundo",
          "title" => "Segundo Guia",
          "category" => "fundamentos",
          "order" => 2,
          "file" => "01-fundamentos/segundo.md"
        },
        %{
          "slug" => "guia-primeiro",
          "title" => "Primeiro Guia",
          "category" => "fundamentos",
          "order" => 1,
          "file" => "01-fundamentos/primeiro.md"
        },
        %{
          "slug" => "symlink-leak",
          "title" => "Symlink Leak",
          "category" => "fundamentos",
          "order" => 3,
          "file" => "01-fundamentos/symlink-leak.md"
        },
        %{
          "slug" => "symdir-leak",
          "title" => "Symdir Leak",
          "category" => "seguranca",
          "order" => 2,
          "file" => "03-symdir/hosts.md"
        },
        %{
          "slug" => "traversal-leak",
          "title" => "Traversal Leak",
          "category" => "seguranca",
          "order" => 3,
          "file" => "../outside.md"
        }
      ]
    }

    File.write!(Path.join(tmp_docs, "manifest.json"), Jason.encode!(manifest))
    Application.put_env(:wally_west, :docs_dir, tmp_docs)

    list_resp = conn(:get, "/api/v1/docs") |> WallyWest.Router.call(@opts)
    assert list_resp.status == 200
    body = Jason.decode!(list_resp.resp_body)

    # Apenas os 3 artigos regulares válidos entram, na ordem global (cat 1 order 1,2 -> cat 2 order 1)
    assert Enum.map(body["categories"], & &1["id"]) == ["fundamentos", "seguranca"]

    assert Enum.map(body["articles"], & &1["slug"]) == [
             "guia-primeiro",
             "guia-segundo",
             "guia-terceiro"
           ]

    first_summary = hd(body["articles"])

    assert first_summary["headings"] == [
             %{"level" => 2, "text" => "Seção Inicial"},
             %{"level" => 3, "text" => "Subseção Real"}
           ]

    # Navegação prev / next através dos 3 artigos
    r1 =
      conn(:get, "/api/v1/docs/guia-primeiro")
      |> WallyWest.Router.call(@opts)
      |> Map.fetch!(:resp_body)
      |> Jason.decode!()

    assert r1["prev"] == nil
    assert r1["next"] == %{"slug" => "guia-segundo", "title" => "Segundo Guia"}
    assert r1["frontmatter"] == %{"title" => "Primeiro Guia", "author" => "Wally West Team"}
    refute r1["markdown"] =~ "author:"

    r2 =
      conn(:get, "/api/v1/docs/guia-segundo")
      |> WallyWest.Router.call(@opts)
      |> Map.fetch!(:resp_body)
      |> Jason.decode!()

    assert r2["prev"] == %{"slug" => "guia-primeiro", "title" => "Primeiro Guia"}
    assert r2["next"] == %{"slug" => "guia-terceiro", "title" => "Terceiro Guia"}
    assert r2["headings"] == [%{"level" => 2, "text" => "Configuração Básica"}]

    r3 =
      conn(:get, "/api/v1/docs/guia-terceiro")
      |> WallyWest.Router.call(@opts)
      |> Map.fetch!(:resp_body)
      |> Jason.decode!()

    assert r3["prev"] == %{"slug" => "guia-segundo", "title" => "Segundo Guia"}
    assert r3["next"] == nil

    # Slugs maliciosos, inexistentes ou apontando para symlinks respondem 404 NOT_FOUND
    for rejected <- [
          "/api/v1/docs/nao-existe",
          "/api/v1/docs/symlink-leak",
          "/api/v1/docs/symdir-leak",
          "/api/v1/docs/traversal-leak",
          "/api/v1/docs/..%2F..%2Fetc%2Fpasswd",
          "/api/v1/docs/../../etc/passwd",
          "/api/v1/docs/UPPER_SLUG",
          "/api/v1/docs/a"
        ] do
      denied = conn(:get, rejected) |> WallyWest.Router.call(@opts)
      assert denied.status == 404, "Slug deveria responder 404: #{rejected}"
      assert Jason.decode!(denied.resp_body)["error"] == "NOT_FOUND"
    end
  end

  test "GET /docs/img/:file serve PNG e WebP regulares com CSP quando serve_ui=true e rejeita symlink, extensões proibidas e traversal" do
    tmp_docs = Path.join(System.tmp_dir!(), "wally-docs-img-" <> WallyWest.Ids.new())
    img_dir = Path.join(tmp_docs, "img")
    tmp_ui = Path.join(System.tmp_dir!(), "wally-ui-img-" <> WallyWest.Ids.new())
    File.mkdir_p!(img_dir)
    File.mkdir_p!(tmp_ui)

    on_exit(fn ->
      File.rm_rf(tmp_docs)
      File.rm_rf(tmp_ui)
    end)

    File.write!(Path.join(tmp_ui, "index.html"), "<!doctype html><title>Wally West</title>")

    File.write!(
      Path.join(tmp_docs, "manifest.json"),
      Jason.encode!(%{
        "version" => "0.1.0",
        "categories" => [%{"id" => "visao-geral", "title" => "Visão Geral", "order" => 1}],
        "articles" => []
      })
    )

    File.write!(Path.join(img_dir, "dag-overview.png"), @png_1x1)
    File.write!(Path.join(img_dir, "otp-tree.webp"), @webp_stub)
    File.write!(Path.join(img_dir, "vector.svg"), "<svg/>")
    :ok = File.ln_s("/etc/passwd", Path.join(img_dir, "symlink-secret.png"))

    Application.put_env(:wally_west, :docs_dir, tmp_docs)
    Application.put_env(:wally_west, :ui_dir, tmp_ui)

    # Com serve_ui: false -> 404
    Application.put_env(:wally_west, :serve_ui, false)

    off_resp = conn(:get, "/docs/img/dag-overview.png") |> WallyWest.Router.call(@opts)
    assert off_resp.status == 404

    # Com serve_ui: true -> 200 para PNG e WebP regulares
    Application.put_env(:wally_west, :serve_ui, true)

    png_resp = conn(:get, "/docs/img/dag-overview.png") |> WallyWest.Router.call(@opts)
    assert png_resp.status == 200
    assert png_resp.resp_body == @png_1x1
    assert get_resp_header(png_resp, "content-type") == ["image/png"]
    assert get_resp_header(png_resp, "cache-control") == ["public, max-age=3600"]
    assert get_resp_header(png_resp, "x-content-type-options") == ["nosniff"]
    assert length(get_resp_header(png_resp, "content-security-policy")) == 1

    webp_resp = conn(:get, "/docs/img/otp-tree.webp") |> WallyWest.Router.call(@opts)
    assert webp_resp.status == 200
    assert webp_resp.resp_body == @webp_stub
    assert get_resp_header(webp_resp, "content-type") == ["image/webp"]

    # Rejeita extensões proibidas (.svg), symlink, maiúsculas, path traversal e arquivo ausente
    for blocked <- [
          "/docs/img/vector.svg",
          "/docs/img/symlink-secret.png",
          "/docs/img/UPPERCASE.png",
          "/docs/img/..%2Fmanifest.json",
          "/docs/img/..%2F..%2Fetc%2Fpasswd.png",
          "/docs/img/../../etc/passwd",
          "/docs/img/ausente.png"
        ] do
      denied = conn(:get, blocked) |> WallyWest.Router.call(@opts)
      assert denied.status == 404, "Imagem deveria responder 404: #{blocked}"
    end

    # Se o próprio diretório img/ for trocado por symlink, também responde 404
    File.rm_rf!(img_dir)
    :ok = File.ln_s("/tmp", img_dir)
    sym_img_dir = conn(:get, "/docs/img/dag-overview.png") |> WallyWest.Router.call(@opts)
    assert sym_img_dir.status == 404
  end

  defp docs_json(path, lang) do
    resp = conn(:get, path) |> WallyWest.Router.call(@opts)
    assert resp.status == 200
    assert get_resp_header(resp, "content-language") == [lang]
    Jason.decode!(resp.resp_body)
  end

  defp assert_english_unavailable do
    for path <- ["/api/v1/docs", "/api/v1/docs/guia"] do
      resp = conn(:get, path <> "?lang=en") |> WallyWest.Router.call(@opts)
      assert resp.status == 404
      assert Jason.decode!(resp.resp_body)["error"] == "NOT_FOUND"
    end
  end

  defp restore_app_env(key, :error), do: Application.delete_env(:wally_west, key)
  defp restore_app_env(key, {:ok, val}), do: Application.put_env(:wally_west, key, val)
end
