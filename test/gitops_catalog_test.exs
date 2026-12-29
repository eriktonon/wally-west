defmodule WallyWest.GitopsCatalogTest do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  @opts WallyWest.Router.init([])

  @pipeline_attrs %{
    "name" => "gitops-catalog",
    "steps" => [
      %{"key" => "echo", "name" => "Echo", "commands" => ["echo oi"], "needs" => []}
    ]
  }

  @valid_wally Jason.encode!(%{
                 "name" => "from-git",
                 "steps" => [
                   %{
                     "key" => "build",
                     "name" => "Build",
                     "commands" => ["echo from-wally"],
                     "needs" => []
                   }
                 ]
               })

  setup do
    Enum.reduce_while(1..100, :ok, fn _, :ok ->
      if DynamicSupervisor.count_children(WallyWest.JobSupervisor).active == 0 do
        {:halt, :ok}
      else
        Process.sleep(15)
        {:cont, :ok}
      end
    end)

    saved_url = System.get_env("WALLY_GITLAB_URL")
    saved_token = System.get_env("WALLY_GITLAB_TOKEN")
    System.delete_env("WALLY_GITLAB_URL")
    System.delete_env("WALLY_GITLAB_TOKEN")
    Application.delete_env(:wally_west, :gitlab_http_fun)

    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()
    WallyWest.Integrations.reset()

    on_exit(fn ->
      Application.delete_env(:wally_west, :gitlab_http_fun)

      if is_nil(saved_url),
        do: System.delete_env("WALLY_GITLAB_URL"),
        else: System.put_env("WALLY_GITLAB_URL", saved_url)

      if is_nil(saved_token),
        do: System.delete_env("WALLY_GITLAB_TOKEN"),
        else: System.put_env("WALLY_GITLAB_TOKEN", saved_token)

      WallyWest.Integrations.reset()
      WallyWest.Queue.reset()
    end)

    :ok
  end

  test "catálogo mockado lista projetos paginados sem vazar token" do
    configure_gitlab!()
    token = "glpat-catalog-must-never-leak"

    {:ok, _} =
      WallyWest.Integrations.put_integration("gitlab", %{
        "base_url" => "http://192.168.10.20",
        "token" => token
      })

    Application.put_env(:wally_west, :gitlab_http_fun, fn req ->
      assert req.method == :get
      assert String.starts_with?(req.url, "http://192.168.10.20/api/v4/projects?")
      refute req.url =~ token
      refute Map.has_key?(req, :token)

      body =
        Jason.encode!([
          %{
            "id" => 42,
            "path_with_namespace" => "acme/sample-service",
            "default_branch" => "main",
            "web_url" => "http://192.168.10.20/acme/sample-service"
          }
        ])

      {:ok, 200, [{"X-Next-Page", "2"}, {"X-Total-Pages", "3"}, {"X-Total", "41"}], body}
    end)

    resp =
      conn(:get, "/api/v1/integrations/gitlab/projects?search=wally&page=1&per_page=20")
      |> WallyWest.Router.call(@opts)

    assert resp.status == 200
    refute resp.resp_body =~ token
    payload = Jason.decode!(resp.resp_body)
    assert payload["page"] == 1
    assert payload["next_page"] == 2
    assert payload["total_pages"] == 3
    assert payload["total"] == 41
    assert [%{"id" => 42, "path_with_namespace" => "acme/sample-service"}] = payload["data"]
  end

  test "token insuficiente devolve TOKEN_SCOPE_INSUFFICIENT" do
    configure_gitlab!()

    Application.put_env(:wally_west, :gitlab_http_fun, fn _req ->
      {:ok, 403, [], ~s({"message":"403 Forbidden"})}
    end)

    resp =
      conn(:get, "/api/v1/integrations/gitlab/projects")
      |> WallyWest.Router.call(@opts)

    assert resp.status == 403
    assert Jason.decode!(resp.resp_body)["error"] == "TOKEN_SCOPE_INSUFFICIENT"
  end

  test "blob presente, ausente, inválido e oversized" do
    configure_gitlab!()

    Application.put_env(:wally_west, :gitlab_http_fun, fn req ->
      cond do
        String.contains?(req.url, "present") ->
          {:ok, 200, [], @valid_wally}

        String.contains?(req.url, "missing") ->
          {:ok, 404, [], ~s({"message":"404 File Not Found"})}

        String.contains?(req.url, "invalid") ->
          {:ok, 200, [], "{not-json"}

        String.contains?(req.url, "huge") ->
          {:ok, 200, [], String.duplicate("a", WallyWest.GitlabApi.max_blob_bytes() + 8)}

        true ->
          {:ok, 500, [], "unexpected"}
      end
    end)

    present =
      conn(
        :get,
        "/api/v1/integrations/gitlab/blob?repo=group/present&path=.wally.json&ref=main"
      )
      |> WallyWest.Router.call(@opts)

    assert present.status == 200
    present_body = Jason.decode!(present.resp_body)
    assert present_body["present"] == true
    assert present_body["parsed"]["name"] == "from-git"
    refute Map.has_key?(present_body, "token")

    missing =
      conn(:get, "/api/v1/integrations/gitlab/blob?repo=group/missing&ref=main")
      |> WallyWest.Router.call(@opts)

    assert missing.status == 200
    missing_body = Jason.decode!(missing.resp_body)
    assert missing_body["present"] == false
    refute Map.has_key?(missing_body, "content")

    invalid =
      conn(:get, "/api/v1/integrations/gitlab/blob?repo=group/invalid&ref=main")
      |> WallyWest.Router.call(@opts)

    assert invalid.status == 200
    invalid_body = Jason.decode!(invalid.resp_body)
    assert invalid_body["present"] == true
    assert invalid_body["error"] == "INVALID_WALLY_JSON"
    refute Map.has_key?(invalid_body, "parsed")

    huge =
      conn(:get, "/api/v1/integrations/gitlab/blob?repo=group/huge&ref=main")
      |> WallyWest.Router.call(@opts)

    assert huge.status == 200
    huge_body = Jason.decode!(huge.resp_body)
    assert huge_body["present"] == true
    assert huge_body["error"] == "WALLY_JSON_TOO_LARGE"
    refute Map.has_key?(huge_body, "content")
  end

  test "path traversal e path fora da allowlist são recusados sem HTTP" do
    configure_gitlab!()
    called = :atomics.new(1, [])

    Application.put_env(:wally_west, :gitlab_http_fun, fn _req ->
      :atomics.add(called, 1, 1)
      {:ok, 200, [], @valid_wally}
    end)

    trav =
      conn(
        :get,
        "/api/v1/integrations/gitlab/blob?repo=group/app&path=../.wally.json&ref=main"
      )
      |> WallyWest.Router.call(@opts)

    assert trav.status == 422
    assert Jason.decode!(trav.resp_body)["error"] == "INVALID_PATH"

    nested =
      conn(
        :get,
        "/api/v1/integrations/gitlab/blob?repo=group/app&path=docs/secret.json&ref=main"
      )
      |> WallyWest.Router.call(@opts)

    assert nested.status == 422
    assert Jason.decode!(nested.resp_body)["error"] == "INVALID_PATH"

    repo_dot =
      conn(:get, "/api/v1/integrations/gitlab/blob?repo=group/../secret&ref=main")
      |> WallyWest.Router.call(@opts)

    assert repo_dot.status == 422
    assert Jason.decode!(repo_dot.resp_body)["error"] == "INVALID_SOURCE"

    bad_ref =
      conn(:get, "/api/v1/integrations/gitlab/blob?repo=group/app&ref=-evil")
      |> WallyWest.Router.call(@opts)

    assert bad_ref.status == 422
    assert Jason.decode!(bad_ref.resp_body)["error"] == "INVALID_REVISION"

    assert :atomics.get(called, 1) == 0
  end

  test "SSRF no base_url do GitLab bloqueia catálogo e blob" do
    System.put_env("WALLY_GITLAB_URL", "http://127.0.0.1:9")
    System.put_env("WALLY_GITLAB_TOKEN", "glpat-ssrf-catalog")
    called = :atomics.new(1, [])

    Application.put_env(:wally_west, :gitlab_http_fun, fn _req ->
      :atomics.add(called, 1, 1)
      {:ok, 200, [], "[]"}
    end)

    projects =
      conn(:get, "/api/v1/integrations/gitlab/projects")
      |> WallyWest.Router.call(@opts)

    blob =
      conn(:get, "/api/v1/integrations/gitlab/blob?repo=group/app&ref=main")
      |> WallyWest.Router.call(@opts)

    assert projects.status == 422
    assert Jason.decode!(projects.resp_body)["error"] == "SSRF_BLOCKED_HOST"
    assert blob.status == 422
    assert Jason.decode!(blob.resp_body)["error"] == "SSRF_BLOCKED_HOST"
    assert :atomics.get(called, 1) == 0
  end

  test "redirect GitLab não é seguido" do
    configure_gitlab!()

    Application.put_env(:wally_west, :gitlab_http_fun, fn _req ->
      {:ok, 302, [{"Location", "http://127.0.0.1/secret"}], ""}
    end)

    resp =
      conn(:get, "/api/v1/integrations/gitlab/projects")
      |> WallyWest.Router.call(@opts)

    assert resp.status == 422
    assert Jason.decode!(resp.resp_body)["error"] == "GITLAB_REDIRECT_BLOCKED"
  end

  test "bind studio após create persiste provider+repo e origin permanece studio" do
    created =
      conn(:post, "/api/v1/pipelines", Jason.encode!(@pipeline_attrs))
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert created.status == 201
    body = Jason.decode!(created.resp_body)
    assert body["origin"] == "studio"
    id = body["id"]

    bound =
      conn(
        :post,
        "/api/v1/pipelines/#{id}/bind",
        Jason.encode!(%{
          "origin" => "studio",
          "provider" => "gitlab",
          "repo" => "acme/sample-service"
        })
      )
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert bound.status == 200
    bound_body = Jason.decode!(bound.resp_body)
    assert bound_body["origin"] == "studio"
    assert bound_body["provider"] == "gitlab"
    assert bound_body["repo"] == "acme/sample-service"

    spec = WallyWest.openapi_spec()
    assert Map.has_key?(spec["paths"], "/api/v1/integrations/gitlab/projects")
    assert Map.has_key?(spec["paths"], "/api/v1/integrations/gitlab/blob")
    assert Map.has_key?(spec["paths"], "/api/v1/pipelines/{id}/bind")
  end

  test "conector aberto devolve CONNECTOR_NOT_CONFIGURED" do
    resp =
      conn(:get, "/api/v1/integrations/gitlab/projects")
      |> WallyWest.Router.call(@opts)

    assert resp.status == 422
    assert Jason.decode!(resp.resp_body)["error"] == "CONNECTOR_NOT_CONFIGURED"
  end

  defp configure_gitlab! do
    {:ok, _} =
      WallyWest.Integrations.put_integration("gitlab", %{
        "base_url" => "http://192.168.10.20",
        "token" => "glpat-catalog-test-token"
      })

    :ok
  end
end
