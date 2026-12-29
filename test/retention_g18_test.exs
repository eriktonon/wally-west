defmodule WallyWest.RetentionG18Test do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias WallyWest.Router

  @opts Router.init([])

  @s3_env ~w(
    WALLY_ARTIFACT_S3_ENDPOINT
    WALLY_ARTIFACT_S3_BUCKET
    WALLY_ARTIFACT_S3_ACCESS_KEY
    WALLY_ARTIFACT_S3_SECRET_KEY
    WALLY_ARTIFACT_S3_REGION
  )

  setup do
    previous_retention = Application.get_env(:wally_west, :retention_runs)
    previous_days = Application.get_env(:wally_west, :retention_days)
    previous_art = Application.get_env(:wally_west, :artifact_dir)
    saved_s3 = Map.new(@s3_env, &{&1, System.get_env(&1)})

    art_dir = Path.join(System.tmp_dir!(), "wally-g18-art-" <> WallyWest.Ids.new())
    File.mkdir_p!(art_dir)
    Application.put_env(:wally_west, :artifact_dir, art_dir)
    Application.put_env(:wally_west, :retention_runs, :infinity)
    Application.delete_env(:wally_west, :retention_days)
    Application.delete_env(:wally_west, :sandbox_fun)
    Enum.each(@s3_env, &System.delete_env/1)
    System.delete_env("WALLY_ADMIN_TOKEN")

    stop_jobs()
    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()

    on_exit(fn ->
      stop_jobs()
      restore_app(:retention_runs, previous_retention)
      restore_app(:retention_days, previous_days)
      restore_app(:artifact_dir, previous_art)
      Application.delete_env(:wally_west, :sandbox_fun)

      Enum.each(saved_s3, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
      File.rm_rf(art_dir)
    end)

    {:ok, art_dir: art_dir}
  end

  test "pipeline sem keep_runs e keep_days mantém o hash e a retenção global" do
    plain = pipeline_attrs("plain")
    assert {:ok, parsed} = WallyWest.Contract.parse_pipeline(plain)
    assert parsed.keep_runs == nil
    assert parsed.keep_days == nil

    hashed = Map.drop(parsed, [:keep_runs, :keep_days])

    assert WallyWest.Contract.definition_hash(parsed) ==
             WallyWest.Contract.definition_hash(hashed)

    Application.put_env(:wally_west, :retention_runs, 2)

    assert {:ok, pipeline} = WallyWest.create_pipeline(plain)
    runs = finish_runs(pipeline, 3)
    [{t1, _, _}, {t2, _, _}, {t3, _, _}] = runs

    assert WallyWest.Queue.get_trigger(t1) == nil
    assert WallyWest.Queue.get_trigger(t2) != nil
    assert WallyWest.Queue.get_trigger(t3) != nil
  end

  test "keep_runs 2 apaga o terceiro run antigo só dessa pipeline" do
    assert {:ok, tight} =
             WallyWest.create_pipeline(Map.put(pipeline_attrs("tight"), "keep_runs", 2))

    assert {:ok, loose} = WallyWest.create_pipeline(pipeline_attrs("loose"))

    tight_runs = finish_runs(tight, 3)
    loose_runs = finish_runs(loose, 3)

    [{t1, j1, a1}, {t2, _, a2}, {t3, _, a3}] = tight_runs
    [{b1, _, b_art1}, {b2, _, _}, {b3, _, _}] = loose_runs

    assert WallyWest.Queue.get_trigger(t1) == nil
    assert WallyWest.Queue.get_job(j1) == nil
    refute File.exists?(a1)
    assert WallyWest.Queue.get_trigger(t2) != nil
    assert File.regular?(a2)
    assert WallyWest.Queue.get_trigger(t3) != nil
    assert File.regular?(a3)

    assert WallyWest.Queue.get_trigger(b1) != nil
    assert File.regular?(b_art1)
    assert WallyWest.Queue.get_trigger(b2) != nil
    assert WallyWest.Queue.get_trigger(b3) != nil
  end

  test "run waiting_approval não é podada mesmo com keep_runs 1" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "gate-keep",
               "keep_runs" => 1,
               "steps" => [
                 %{"key" => "gate", "name" => "Gate", "approval" => true, "needs" => []}
               ]
             })

    trigger =
      WallyWest.Queue.insert_trigger(pipeline.id, %{
        kind: "manual",
        provider: nil,
        every_seconds: nil,
        repo: nil,
        revision: nil
      })

    job = WallyWest.Queue.enqueue(pipeline, trigger, hd(pipeline.steps))
    assert job.status == "waiting_approval"

    _ = finish_runs_ok(pipeline, 2)
    assert {:ok, _} = WallyWest.Queue.prune_retention()
    assert WallyWest.get_job(job.id).status == "waiting_approval"
    assert WallyWest.Queue.get_trigger(trigger.id) != nil
  end

  test "keep_runs fora de 1..200 e keep_days fora de 1..365 respondem 422" do
    bad_runs =
      json_conn(:post, "/api/v1/pipelines", Map.put(pipeline_attrs("bad-runs"), "keep_runs", 0))
      |> Router.call(@opts)

    assert bad_runs.status == 422
    assert Jason.decode!(bad_runs.resp_body)["error"] == "INVALID_KEEP_RUNS"

    bad_days =
      json_conn(:post, "/api/v1/pipelines", Map.put(pipeline_attrs("bad-days"), "keep_days", 400))
      |> Router.call(@opts)

    assert bad_days.status == 422
    assert Jason.decode!(bad_days.resp_body)["error"] == "INVALID_KEEP_DAYS"
  end

  test "download devolve o SHA-256 gravado no arquivamento", %{art_dir: art_dir} do
    {job, payload, expected} = produce_artifact("fingerprint")
    sidecar = Path.join([art_dir, job.trigger_id, "pack", ".bundle.txt.sha256"])
    assert File.read!(sidecar) |> String.trim() == expected

    list_resp = conn(:get, "/api/v1/jobs/#{job.id}/artifacts") |> Router.call(@opts)
    assert list_resp.status == 200
    [item] = Jason.decode!(list_resp.resp_body)["data"]
    assert item["name"] == "bundle.txt"
    assert item["sha256"] == expected

    dl = conn(:get, "/api/v1/jobs/#{job.id}/artifacts/bundle.txt") |> Router.call(@opts)
    assert dl.status == 200
    assert dl.resp_body == payload
    assert get_resp_header(dl, "x-wally-sha256") == [expected]
  end

  test "sem env S3 o fake local não recebe request", %{art_dir: _art_dir} do
    {:ok, fake} = start_fake_s3()
    on_exit(fn -> stop_fake_s3(fake) end)

    refute WallyWest.ArtifactS3.enabled?()
    {_job, _payload, _hash} = produce_artifact("no-s3")
    Process.sleep(50)
    assert request_count(fake) == 0
  end

  test "com env S3 o download sai do objeto e a credencial não vai para o log" do
    {:ok, fake} = start_fake_s3()
    on_exit(fn -> stop_fake_s3(fake) end)

    secret = "s3-secret-#{WallyWest.Ids.new()}"
    System.put_env("WALLY_ARTIFACT_S3_ENDPOINT", "http://127.0.0.1:#{fake.port}")
    System.put_env("WALLY_ARTIFACT_S3_BUCKET", "wally-g18")
    System.put_env("WALLY_ARTIFACT_S3_ACCESS_KEY", "wally-access")
    System.put_env("WALLY_ARTIFACT_S3_SECRET_KEY", secret)

    assert WallyWest.ArtifactS3.enabled?()

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        {job, payload, expected} = produce_artifact("with-s3")
        assert request_count(fake) > 0

        run_dir = Path.join(WallyWest.Artifacts.base_dir(), job.trigger_id)
        File.rm_rf(run_dir)
        refute File.exists?(Path.join([run_dir, "pack", "bundle.txt"]))

        dl = conn(:get, "/api/v1/jobs/#{job.id}/artifacts/bundle.txt") |> Router.call(@opts)
        assert dl.status == 200
        assert dl.resp_body == payload
        assert get_resp_header(dl, "x-wally-sha256") == [expected]

        WallyWest.Queue.delete_pipeline(job.pipeline_id)
        Process.sleep(30)
        refute object_exists?(fake, "wally-g18/#{job.trigger_id}/pack/bundle.txt")
      end)

    refute log =~ secret
    refute log =~ "wally-access"
  end

  defp produce_artifact(name) do
    payload = "g18-#{name}-#{WallyWest.Ids.new()}"
    expected = :crypto.hash(:sha256, payload) |> Base.encode16(case: :lower)

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "art-#{name}",
               "steps" => [
                 %{
                   "key" => "pack",
                   "name" => "Pack",
                   "commands" => ["printf '%s' '#{payload}' > bundle.txt"],
                   "paths" => ["bundle.txt"],
                   "needs" => []
                 }
               ]
             })

    assert {:ok, _} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait(fn ->
      job = Enum.find(WallyWest.list_jobs(), &(&1.pipeline_id == pipeline.id))
      job && job.status == "succeeded"
    end)

    job = Enum.find(WallyWest.list_jobs(), &(&1.pipeline_id == pipeline.id))
    {job, payload, expected}
  end

  defp finish_runs(pipeline, count) do
    for idx <- 1..count do
      Process.sleep(2)

      trg =
        WallyWest.Queue.insert_trigger(pipeline.id, %{
          kind: "manual",
          provider: nil,
          every_seconds: nil,
          repo: nil,
          revision: nil
        })

      art_file = Path.join([WallyWest.Artifacts.base_dir(), trg.id, "ok", "artifact.txt"])
      File.mkdir_p!(Path.dirname(art_file))
      File.write!(art_file, "art-#{idx}")

      job = WallyWest.Queue.enqueue(pipeline, trg, hd(pipeline.steps))

      WallyWest.Queue.finish(job.id, %{
        status: "succeeded",
        exit_code: 0,
        log: "done-#{idx}"
      })

      {trg.id, job.id, art_file}
    end
  end

  defp finish_runs_ok(pipeline, count) do
    {:ok, simple} =
      if pipeline.steps |> hd() |> Map.get(:approval) do
        WallyWest.create_pipeline(pipeline_attrs("keep-extra-#{WallyWest.Ids.new()}"))
      else
        {:ok, pipeline}
      end

    finish_runs(simple, count)
  end

  defp pipeline_attrs(name) do
    %{
      "name" => name,
      "steps" => [%{"key" => "ok", "name" => "Ok", "commands" => ["echo ok"], "needs" => []}]
    }
  end

  defp json_conn(method, path, body) do
    conn(method, path, Jason.encode!(body))
    |> put_req_header("content-type", "application/json")
  end

  defp wait(fun, attempts \\ 80) do
    cond do
      fun.() ->
        :ok

      attempts <= 0 ->
        flunk("condição não aconteceu")

      true ->
        Process.sleep(25)
        wait(fun, attempts - 1)
    end
  end

  defp start_fake_s3 do
    {:ok, listen} =
      :gen_tcp.listen(0, [
        :binary,
        packet: :raw,
        active: false,
        reuseaddr: true,
        ip: {127, 0, 0, 1}
      ])

    {:ok, port} = :inet.port(listen)
    {:ok, store} = Agent.start(fn -> %{objects: %{}, requests: 0} end)
    parent = self()

    pid =
      spawn(fn ->
        send(parent, :ready)
        accept_loop(listen, store)
      end)

    receive do
      :ready -> :ok
    after
      1_000 -> flunk("fake s3 não iniciou")
    end

    {:ok, %{listen: listen, port: port, store: store, pid: pid}}
  end

  defp stop_fake_s3(%{listen: listen, store: store, pid: pid}) do
    :gen_tcp.close(listen)
    if is_pid(pid) and Process.alive?(pid), do: Process.exit(pid, :kill)
    if is_pid(store) and Process.alive?(store), do: Agent.stop(store)
    :ok
  end

  defp request_count(%{store: store}), do: Agent.get(store, & &1.requests)

  defp object_exists?(%{store: store}, key) do
    Agent.get(store, &Map.has_key?(&1.objects, key))
  end

  defp accept_loop(listen, store) do
    case :gen_tcp.accept(listen) do
      {:ok, socket} ->
        spawn(fn -> serve_s3(socket, store) end)
        accept_loop(listen, store)

      {:error, _} ->
        :ok
    end
  end

  defp serve_s3(socket, store) do
    case read_http(socket, "") do
      {:ok, request} ->
        Agent.update(store, fn state -> %{state | requests: state.requests + 1} end)
        respond_s3(socket, store, request)

      _ ->
        :ok
    end

    :gen_tcp.close(socket)
  end

  defp read_http(socket, acc) do
    case :gen_tcp.recv(socket, 0, 2_000) do
      {:ok, data} ->
        next = maybe_continue(socket, acc <> data)

        case split_http(next) do
          {:more, _} -> read_http(socket, next)
          other -> other
        end

      {:error, _} ->
        {:error, :closed}
    end
  end

  defp maybe_continue(socket, raw) do
    if String.contains?(raw, "\r\n\r\n") and
         String.contains?(String.downcase(raw), "expect: 100-continue") and
         not String.contains?(raw, "HTTP/1.1 100") do
      _ = :gen_tcp.send(socket, "HTTP/1.1 100 Continue\r\n\r\n")
    end

    raw
  end

  defp split_http(raw) do
    case :binary.split(raw, "\r\n\r\n") do
      [headers, rest] ->
        content_length = content_length(headers)

        if byte_size(rest) >= content_length do
          {:ok, %{headers: headers, body: binary_part(rest, 0, content_length)}}
        else
          {:more, raw}
        end

      _ ->
        {:more, raw}
    end
  end

  defp content_length(headers) do
    headers
    |> String.split("\r\n")
    |> Enum.find_value(0, fn line ->
      case String.split(line, ":", parts: 2) do
        [name, value] ->
          if String.downcase(String.trim(name)) == "content-length" do
            String.trim(value) |> Integer.parse() |> elem(0)
          end

        _ ->
          nil
      end
    end)
  end

  defp respond_s3(socket, store, %{headers: headers, body: body}) do
    [request_line | _] = String.split(headers, "\r\n")
    [method, target | _] = String.split(request_line, " ")
    uri = URI.parse(target)
    path = uri.path || "/"
    query = URI.decode_query(uri.query || "")

    cond do
      method == "GET" and Map.get(query, "list-type") == "2" ->
        prefix = Map.get(query, "prefix", "")
        bucket = path |> String.trim_leading("/") |> String.split("/") |> hd()

        keys =
          Agent.get(store, fn state ->
            state.objects
            |> Map.keys()
            |> Enum.filter(&String.starts_with?(&1, bucket <> "/" <> prefix))
            |> Enum.map(&String.replace_prefix(&1, bucket <> "/", ""))
          end)

        xml =
          "<ListBucketResult>" <>
            Enum.map_join(keys, "", fn key -> "<Key>#{key}</Key>" end) <>
            "</ListBucketResult>"

        send_http(socket, 200, xml)

      method == "PUT" ->
        key = path |> String.trim_leading("/")
        Agent.update(store, fn state -> put_in(state, [:objects, key], body) end)
        send_http(socket, 200, "")

      method == "GET" ->
        key = path |> String.trim_leading("/")

        case Agent.get(store, &Map.get(&1.objects, key)) do
          nil -> send_http(socket, 404, "missing")
          data -> send_http(socket, 200, data)
        end

      method == "DELETE" ->
        key = path |> String.trim_leading("/")
        Agent.update(store, fn state -> %{state | objects: Map.delete(state.objects, key)} end)
        send_http(socket, 204, "")

      true ->
        send_http(socket, 405, "")
    end
  end

  defp send_http(socket, status, body) do
    reason =
      case status do
        200 -> "OK"
        204 -> "No Content"
        404 -> "Not Found"
        _ -> "Error"
      end

    payload = body || ""

    :ok =
      :gen_tcp.send(
        socket,
        "HTTP/1.1 #{status} #{reason}\r\ncontent-length: #{byte_size(payload)}\r\nconnection: close\r\n\r\n" <>
          payload
      )
  end

  defp restore_app(key, nil), do: Application.delete_env(:wally_west, key)
  defp restore_app(key, value), do: Application.put_env(:wally_west, key, value)

  defp stop_jobs do
    WallyWest.JobSupervisor
    |> DynamicSupervisor.which_children()
    |> Enum.each(fn {_, pid, _, _} ->
      if is_pid(pid), do: DynamicSupervisor.terminate_child(WallyWest.JobSupervisor, pid)
    end)
  end
end
