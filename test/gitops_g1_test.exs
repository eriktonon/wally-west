defmodule WallyWest.GitopsG1Test do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  @opts WallyWest.Router.init([])

  @pipeline_attrs %{
    "name" => "gitops-g1",
    "steps" => [
      %{"key" => "echo", "name" => "Echo", "commands" => ["echo oi"], "needs" => []}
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

    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()
    :ok
  end

  test "1. create_pipeline nasce origin=studio, provider=nil, repo=nil, definition_hash presente" do
    assert {:ok, pipeline} = WallyWest.create_pipeline(@pipeline_attrs)

    assert pipeline.origin == :studio
    assert pipeline.provider == nil
    assert pipeline.repo == nil
    assert is_binary(pipeline.definition_hash)
    assert pipeline.definition_hash == WallyWest.Contract.definition_hash(pipeline)
    assert String.match?(pipeline.definition_hash, ~r/\A[0-9a-f]{64}\z/)
    assert pipeline.schema_version == 1

    created =
      conn(:post, "/api/v1/pipelines", Jason.encode!(@pipeline_attrs))
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert created.status == 201
    body = Jason.decode!(created.resp_body)
    assert body["origin"] == "studio"
    assert body["provider"] == nil
    assert body["repo"] == nil
    assert is_binary(body["definition_hash"])
  end

  test "2. pipeline antiga sem origin, após reload/normalize, vira origin=studio e preserva id/name/steps" do
    fixture = Path.join(System.tmp_dir!(), "wally-g1-legacy-#{WallyWest.Ids.new()}.dets")
    on_exit(fn -> File.rm_rf(fixture) end)
    build_legacy_pipeline_dets!(fixture)

    assert :ok = WallyWest.Queue.restore(fixture)
    assert WallyWest.Store.lookup_raw({:meta, :schema_version}) == {:ok, 1}

    pipeline = WallyWest.get_pipeline("p-legacy-g1")
    assert pipeline.id == "p-legacy-g1"
    assert pipeline.name == "legado-sem-origin"
    assert hd(pipeline.steps).key == "s1"
    assert pipeline.origin == :studio
    assert pipeline.provider == nil
    assert pipeline.repo == nil
    assert is_binary(pipeline.definition_hash)
    assert pipeline.schema_version == 1

    :ok = WallyWest.Store.reset_stats()
    assert :ok = WallyWest.Queue.reload()

    assert WallyWest.Store.stats() == %{
             objects_written: 0,
             objects_deleted: 0,
             sync_calls: 0
           }

    reloaded = WallyWest.get_pipeline("p-legacy-g1")
    assert reloaded.id == "p-legacy-g1"
    assert reloaded.origin == :studio
    assert reloaded.definition_hash == pipeline.definition_hash
  end

  test "3. replace/PUT preserva id, origin, provider, repo e atualiza definition_hash se steps mudarem" do
    assert {:ok, pipeline} = WallyWest.create_pipeline(@pipeline_attrs)
    original_hash = pipeline.definition_hash

    assert {:ok, bound} =
             WallyWest.bind_pipeline(pipeline.id, %{
               "origin" => "studio",
               "provider" => "gitlab",
               "repo" => "acme/wally"
             })

    assert bound.origin == :studio
    assert bound.provider == "gitlab"
    assert bound.repo == "acme/wally"
    assert bound.definition_hash == original_hash

    assert {:ok, updated} =
             WallyWest.update_pipeline(pipeline.id, %{
               "name" => "gitops-g1",
               "steps" => [
                 %{
                   "key" => "outro",
                   "name" => "Outro",
                   "commands" => ["echo novo"],
                   "needs" => []
                 }
               ]
             })

    assert updated.id == pipeline.id
    assert updated.origin == :studio
    assert updated.provider == "gitlab"
    assert updated.repo == "acme/wally"
    assert updated.definition_hash != original_hash
    assert updated.definition_hash == WallyWest.Contract.definition_hash(updated)

    put =
      conn(
        :put,
        "/api/v1/pipelines/#{pipeline.id}",
        Jason.encode!(%{
          "name" => "gitops-g1-put",
          "steps" => [
            %{"key" => "echo", "name" => "Echo", "commands" => ["echo put"], "needs" => []}
          ]
        })
      )
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert put.status == 200
    body = Jason.decode!(put.resp_body)
    assert body["id"] == pipeline.id
    assert body["origin"] == "studio"
    assert body["provider"] == "gitlab"
    assert body["repo"] == "acme/wally"
    assert body["definition_hash"] != updated.definition_hash
  end

  test "4. bind origin=git com gitlab+repo válido persiste; segundo bind do mesmo par em outra pipeline → conflito" do
    assert {:ok, first} = WallyWest.create_pipeline(@pipeline_attrs)

    assert {:ok, second} =
             WallyWest.create_pipeline(%{
               @pipeline_attrs
               | "name" => "gitops-g1-outra"
             })

    bind_ok =
      conn(
        :post,
        "/api/v1/pipelines/#{first.id}/bind",
        Jason.encode!(%{
          "origin" => "git",
          "provider" => "gitlab",
          "repo" => "grupo/projeto"
        })
      )
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert bind_ok.status == 200
    bound = Jason.decode!(bind_ok.resp_body)
    assert bound["origin"] == "git"
    assert bound["provider"] == "gitlab"
    assert bound["repo"] == "grupo/projeto"

    persisted = WallyWest.get_pipeline(first.id)
    assert persisted.origin == :git
    assert persisted.provider == "gitlab"
    assert persisted.repo == "grupo/projeto"

    conflict =
      conn(
        :post,
        "/api/v1/pipelines/#{second.id}/bind",
        Jason.encode!(%{
          "origin" => "git",
          "provider" => "gitlab",
          "repo" => "grupo/projeto"
        })
      )
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert conflict.status == 409
    assert Jason.decode!(conflict.resp_body)["error"] == "BIND_CONFLICT"

    missing =
      conn(
        :post,
        "/api/v1/pipelines/nao-existe/bind",
        Jason.encode!(%{"origin" => "studio"})
      )
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert missing.status == 404

    invalid_origin =
      conn(
        :post,
        "/api/v1/pipelines/#{second.id}/bind",
        Jason.encode!(%{"origin" => "svn", "provider" => "gitlab", "repo" => "grupo/projeto"})
      )
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert invalid_origin.status == 422
    assert Jason.decode!(invalid_origin.resp_body)["error"] == "INVALID_ORIGIN"

    invalid_bind =
      conn(
        :post,
        "/api/v1/pipelines/#{second.id}/bind",
        Jason.encode!(%{"origin" => "git", "provider" => "gitlab"})
      )
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert invalid_bind.status == 422
    assert Jason.decode!(invalid_bind.resp_body)["error"] == "INVALID_BIND"
  end

  test "5. PUT steps em origin=git → 409 GITOPS_READONLY; PUT em origin=studio → 200" do
    assert {:ok, studio} = WallyWest.create_pipeline(@pipeline_attrs)

    studio_put =
      conn(
        :put,
        "/api/v1/pipelines/#{studio.id}",
        Jason.encode!(%{
          "name" => "ainda-studio",
          "steps" => [
            %{"key" => "echo", "name" => "Echo", "commands" => ["echo studio"], "needs" => []}
          ]
        })
      )
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert studio_put.status == 200
    assert Jason.decode!(studio_put.resp_body)["origin"] == "studio"

    assert {:ok, git} =
             WallyWest.create_pipeline(%{@pipeline_attrs | "name" => "gitops-readonly"})

    assert {:ok, _} =
             WallyWest.bind_pipeline(git.id, %{
               "origin" => "git",
               "provider" => "github",
               "repo" => "acme/readonly"
             })

    git_put =
      conn(
        :put,
        "/api/v1/pipelines/#{git.id}",
        Jason.encode!(%{
          "name" => "nao-deve-gravar",
          "steps" => [
            %{"key" => "echo", "name" => "Echo", "commands" => ["echo git"], "needs" => []}
          ]
        })
      )
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert git_put.status == 409
    assert Jason.decode!(git_put.resp_body)["error"] == "GITOPS_READONLY"
    assert WallyWest.get_pipeline(git.id).name == "gitops-readonly"
  end

  test "6. webhook ingest NÃO lê arquivo e NÃO exige origin=git (carrega DETS)" do
    refute File.exists?(".wally.json")
    refute File.exists?("/app/.wally.json")

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "webhook-studio",
               "branches" => ["main"],
               "steps" => [
                 %{"key" => "echo", "name" => "Echo", "commands" => ["echo ok"], "needs" => []}
               ]
             })

    assert pipeline.origin == :studio

    payload = %{
      "ref" => "refs/heads/main",
      "after" => "11223344",
      "repository" => %{"full_name" => "acme/app"}
    }

    assert {:ok, trigger} = WallyWest.ingest_webhook("github", pipeline.id, payload)
    assert trigger.kind == "webhook"
    assert trigger.pipeline_id == pipeline.id
    assert trigger.provider == "github"

    WallyWest.Queue.wipe_memory()
    assert :ok = WallyWest.Queue.reload()

    reloaded = WallyWest.get_pipeline(pipeline.id)
    assert reloaded.origin == :studio
    assert WallyWest.Queue.get_trigger(trigger.id).kind == "webhook"

    spec = WallyWest.openapi_spec()
    assert Map.has_key?(spec["paths"], "/api/v1/pipelines/{id}/bind")

    assert spec["components"]["schemas"]["Pipeline"]["properties"]["origin"]["enum"] == [
             "studio",
             "git"
           ]
  end

  defp build_legacy_pipeline_dets!(path) do
    ref = make_ref()
    {:ok, ^ref} = :dets.open_file(ref, [{:file, String.to_charlist(path)}, {:type, :set}])
    now = DateTime.utc_now()

    legacy = %{
      id: "p-legacy-g1",
      name: "legado-sem-origin",
      steps: [%{key: "s1", name: "S1", commands: ["echo v1"], needs: []}],
      branches: [],
      every_seconds: nil,
      inserted_at: now,
      schema_version: 1
    }

    :ok =
      :dets.insert(ref, [
        {{:meta, :schema_version}, 1},
        {{:pipeline, "p-legacy-g1"}, legacy}
      ])

    :ok = :dets.sync(ref)
    :ok = :dets.close(ref)
  end
end
