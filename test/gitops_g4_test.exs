defmodule WallyWest.GitopsG4Test do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  @opts WallyWest.Router.init([])

  @sha_a "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  @sha_b "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

  @studio_attrs %{
    "name" => "g4-studio",
    "branches" => ["main"],
    "steps" => [
      %{"key" => "dets", "name" => "DETS", "commands" => ["true"], "needs" => []}
    ]
  }

  @git_seed_attrs %{
    "name" => "g4-git-seed",
    "branches" => ["main"],
    "steps" => [
      %{"key" => "seed", "name" => "Seed", "commands" => ["true"], "needs" => []}
    ]
  }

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

  test "1. origin=studio ignora arquivo e dispara DETS" do
    configure_gitlab!()
    called = :atomics.new(1, [])

    Application.put_env(:wally_west, :gitlab_http_fun, fn _req ->
      :atomics.add(called, 1, 1)
      {:ok, 200, [], git_blob("from-git", "gitstep")}
    end)

    assert {:ok, pipeline} = WallyWest.create_pipeline(@studio_attrs)

    assert {:ok, _} =
             WallyWest.bind_pipeline(pipeline.id, %{
               "origin" => "studio",
               "provider" => "gitlab",
               "repo" => "acme/studio"
             })

    payload = gitlab_payload("acme/studio", @sha_a)
    assert {:ok, trigger} = WallyWest.ingest_webhook("gitlab", pipeline.id, payload)
    assert trigger.kind == "webhook"
    assert trigger.revision == @sha_a
    assert Enum.map(trigger.steps, & &1.key) == ["dets"]

    live = WallyWest.get_pipeline(pipeline.id)
    assert live.origin == :studio
    assert Enum.map(live.steps, & &1.key) == ["dets"]
    assert :atomics.get(called, 1) == 0
  end

  test "2. origin=git + blob válido upserta steps e o trigger guarda snapshot" do
    configure_gitlab!()

    Application.put_env(:wally_west, :gitlab_http_fun, fn req ->
      assert req.method == :get
      assert String.contains?(req.url, "/repository/files/%2Ewally.json/raw?ref=")
      assert String.contains?(req.url, @sha_a)
      refute Map.has_key?(req, :token)
      {:ok, 200, [], git_blob("from-git", "build")}
    end)

    pipeline = git_pipeline!("acme/gitops")
    payload = gitlab_payload("acme/gitops", @sha_a)

    resp = post_gitlab_webhook(pipeline.id, payload)
    assert resp.status == 201
    body = Jason.decode!(resp.resp_body)
    refute Map.has_key?(body, "steps")

    live = WallyWest.get_pipeline(pipeline.id)
    assert live.id == pipeline.id
    assert live.origin == :git
    assert live.provider == "gitlab"
    assert live.repo == "acme/gitops"
    assert live.name == "from-git"
    assert Enum.map(live.steps, & &1.key) == ["build"]

    stored = WallyWest.Queue.get_trigger(body["id"])
    assert stored.revision == @sha_a
    assert Enum.map(stored.steps, & &1.key) == ["build"]
    assert hd(stored.steps).commands == ["echo from-git"]
  end

  test "3. origin=git + arquivo ausente/inválido → erro, DAG anterior intacta, sem trigger novo" do
    configure_gitlab!()
    pipeline = git_pipeline!("acme/failclosed")
    before = WallyWest.get_pipeline(pipeline.id)
    triggers_before = length(WallyWest.Queue.list_triggers())

    Application.put_env(:wally_west, :gitlab_http_fun, fn req ->
      cond do
        String.contains?(req.url, @sha_a) ->
          {:ok, 404, [], ~s({"message":"404 File Not Found"})}

        String.contains?(req.url, @sha_b) ->
          {:ok, 200, [], "{not-json"}

        true ->
          {:ok, 200, [], String.duplicate("a", WallyWest.GitlabApi.max_blob_bytes() + 8)}
      end
    end)

    missing = post_gitlab_webhook(pipeline.id, gitlab_payload("acme/failclosed", @sha_a))
    assert missing.status == 422
    assert Jason.decode!(missing.resp_body)["error"] == "PIPELINE_FILE_MISSING"

    invalid = post_gitlab_webhook(pipeline.id, gitlab_payload("acme/failclosed", @sha_b))
    assert invalid.status == 422
    assert Jason.decode!(invalid.resp_body)["error"] == "PIPELINE_FILE_INVALID"

    huge_sha = "cccccccccccccccccccccccccccccccccccccccc"
    huge = post_gitlab_webhook(pipeline.id, gitlab_payload("acme/failclosed", huge_sha))
    assert huge.status == 422
    assert Jason.decode!(huge.resp_body)["error"] == "PIPELINE_FILE_TOO_LARGE"

    live = WallyWest.get_pipeline(pipeline.id)
    assert live.name == before.name
    assert live.definition_hash == before.definition_hash
    assert Enum.map(live.steps, & &1.key) == ["seed"]
    assert length(WallyWest.Queue.list_triggers()) == triggers_before
    assert WallyWest.Queue.list_jobs() == []
  end

  test "4. payload.repo diferente do bind → 422" do
    assert {:ok, pipeline} = WallyWest.create_pipeline(@studio_attrs)

    assert {:ok, _} =
             WallyWest.bind_pipeline(pipeline.id, %{
               "origin" => "studio",
               "provider" => "gitlab",
               "repo" => "acme/bound"
             })

    resp = post_gitlab_webhook(pipeline.id, gitlab_payload("evil/other", @sha_a))
    assert resp.status == 422
    assert Jason.decode!(resp.resp_body)["error"] == "PIPELINE_REPO_MISMATCH"
    assert WallyWest.Queue.list_triggers() == []
    assert Enum.map(WallyWest.get_pipeline(pipeline.id).steps, & &1.key) == ["dets"]
  end

  test "5. dois SHAs: cada trigger fica com a DAG do seu blob" do
    configure_gitlab!()

    Application.put_env(:wally_west, :gitlab_http_fun, fn req ->
      cond do
        String.contains?(req.url, @sha_a) ->
          {:ok, 200, [], git_blob("dag-a", "stepa")}

        String.contains?(req.url, @sha_b) ->
          {:ok, 200, [], git_blob("dag-b", "stepb")}

        true ->
          {:ok, 404, [], ~s({"message":"404 File Not Found"})}
      end
    end)

    pipeline = git_pipeline!("acme/concurrent")

    assert {:ok, trigger_a} =
             WallyWest.ingest_webhook(
               "gitlab",
               pipeline.id,
               gitlab_payload("acme/concurrent", @sha_a)
             )

    assert {:ok, trigger_b} =
             WallyWest.ingest_webhook(
               "gitlab",
               pipeline.id,
               gitlab_payload("acme/concurrent", @sha_b)
             )

    stored_a = WallyWest.Queue.get_trigger(trigger_a.id)
    stored_b = WallyWest.Queue.get_trigger(trigger_b.id)

    assert stored_a.revision == @sha_a
    assert stored_b.revision == @sha_b
    assert Enum.map(stored_a.steps, & &1.key) == ["stepa"]
    assert Enum.map(stored_b.steps, & &1.key) == ["stepb"]
    refute Enum.map(stored_a.steps, & &1.key) == Enum.map(stored_b.steps, & &1.key)

    live = WallyWest.get_pipeline(pipeline.id)
    assert live.origin == :git
    assert live.id == pipeline.id
    assert Enum.map(live.steps, & &1.key) == ["stepb"]
  end

  test "6. PUT continua 409 em origin=git" do
    pipeline = git_pipeline!("acme/readonly")

    put =
      conn(
        :put,
        "/api/v1/pipelines/#{pipeline.id}",
        Jason.encode!(%{
          "name" => "nao-deve-gravar",
          "steps" => [
            %{"key" => "echo", "name" => "Echo", "commands" => ["echo git"], "needs" => []}
          ]
        })
      )
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert put.status == 409
    assert Jason.decode!(put.resp_body)["error"] == "GITOPS_READONLY"
    assert WallyWest.get_pipeline(pipeline.id).name == "g4-git-seed"
  end

  defp git_pipeline!(repo) do
    assert {:ok, pipeline} = WallyWest.create_pipeline(@git_seed_attrs)

    assert {:ok, bound} =
             WallyWest.bind_pipeline(pipeline.id, %{
               "origin" => "git",
               "provider" => "gitlab",
               "repo" => repo
             })

    bound
  end

  defp configure_gitlab! do
    {:ok, _} =
      WallyWest.Integrations.put_integration("gitlab", %{
        "base_url" => "http://192.168.10.20",
        "token" => "glpat-g4-test-token",
        "webhook_secret" => "gl-g4-webhook-secret"
      })

    :ok
  end

  defp post_gitlab_webhook(pipeline_id, payload) do
    configure_webhook_secret!()

    conn(:post, "/api/v1/webhooks/gitlab?pipeline_id=#{pipeline_id}", Jason.encode!(payload))
    |> put_req_header("content-type", "application/json")
    |> put_req_header("x-gitlab-token", "gl-g4-webhook-secret")
    |> WallyWest.Router.call(@opts)
  end

  defp configure_webhook_secret! do
    case WallyWest.Integrations.get_integration("gitlab") do
      {:ok, %{"webhook_secret_configured" => true}} ->
        :ok

      _ ->
        {:ok, _} =
          WallyWest.Integrations.put_integration("gitlab", %{
            "webhook_secret" => "gl-g4-webhook-secret"
          })

        :ok
    end
  end

  defp gitlab_payload(repo, sha) do
    %{
      "object_kind" => "push",
      "ref" => "refs/heads/main",
      "checkout_sha" => sha,
      "after" => sha,
      "project" => %{"path_with_namespace" => repo}
    }
  end

  defp git_blob(name, step_key) do
    Jason.encode!(%{
      "name" => name,
      "branches" => ["main"],
      "steps" => [
        %{
          "key" => step_key,
          "name" => "Step",
          "commands" => ["echo #{name}"],
          "needs" => []
        }
      ]
    })
  end
end
