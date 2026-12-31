defmodule WallyWest.ClusterHaV1Test do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias WallyWest.Router

  @opts Router.init([])

  # ============================================================================
  # Minimal In-Memory HTTP S3 Server (Validates AWS SigV4 Presigned Query & Auth)
  # ============================================================================
  defmodule FakeS3State do
    use Agent

    def start_link do
      Agent.start_link(fn -> %{objects: %{}, requests: []} end)
    end

    def put_object(pid, bucket, key, body) do
      Agent.update(pid, fn st ->
        %{st | objects: Map.put(st.objects, {bucket, key}, body)}
      end)
    end

    def get_object(pid, bucket, key) do
      Agent.get(pid, fn st -> Map.fetch(st.objects, {bucket, key}) end)
    end

    def delete_object(pid, bucket, key) do
      Agent.update(pid, fn st ->
        %{st | objects: Map.delete(st.objects, {bucket, key})}
      end)
    end

    def list_keys(pid, bucket, prefix) do
      Agent.get(pid, fn st ->
        st.objects
        |> Map.keys()
        |> Enum.flat_map(fn
          {^bucket, k} -> if String.starts_with?(k, prefix), do: [k], else: []
          _ -> []
        end)
        |> Enum.sort()
      end)
    end

    def record_request(pid, entry) do
      Agent.update(pid, fn st ->
        %{st | requests: [entry | st.requests]}
      end)
    end

    def requests(pid) do
      Agent.get(pid, fn st -> Enum.reverse(st.requests) end)
    end
  end

  defmodule FakeS3Plug do
    @behaviour Plug
    import Plug.Conn

    @impl true
    def init(opts), do: opts

    @impl true
    def call(conn, opts) do
      state_pid = Keyword.fetch!(opts, :state_pid)
      secret = Keyword.fetch!(opts, :secret)
      access = Keyword.fetch!(opts, :access)
      region = Keyword.get(opts, :region, "us-east-1")

      conn = fetch_query_params(conn)
      auth_hdr = List.first(get_req_header(conn, "authorization"))
      presigned? = Map.has_key?(conn.query_params, "X-Amz-Algorithm")

      FakeS3State.record_request(state_pid, %{
        method: conn.method,
        request_path: conn.request_path,
        query_params: conn.query_params,
        authorization: auth_hdr,
        presigned?: presigned?,
        host: List.first(get_req_header(conn, "host"))
      })

      cond do
        presigned? and is_binary(auth_hdr) ->
          send_resp(conn, 400, "Presigned request must not carry Authorization header")

        presigned? and not valid_presigned_sigv4?(conn, access, secret, region) ->
          send_resp(conn, 403, "Invalid presigned SigV4 signature")

        not presigned? and not valid_header_sigv4?(auth_hdr, access) ->
          send_resp(conn, 403, "Missing or invalid S3 Authorization")

        true ->
          dispatch_s3(conn, state_pid)
      end
    end

    defp dispatch_s3(conn, state_pid) do
      segments =
        conn.request_path
        |> String.trim_leading("/")
        |> String.split("/", parts: 2)

      case {conn.method, segments} do
        {"GET", [bucket]} ->
          prefix = Map.get(conn.query_params, "prefix", "")
          keys = FakeS3State.list_keys(state_pid, URI.decode(bucket), prefix)

          contents_xml =
            Enum.map_join(keys, "", fn k ->
              "<Contents><Key>#{xml_escape(k)}</Key></Contents>"
            end)

          xml =
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>" <>
              "<ListBucketResult><IsTruncated>false</IsTruncated>" <>
              contents_xml <> "</ListBucketResult>"

          conn
          |> put_resp_content_type("application/xml")
          |> send_resp(200, xml)

        {"PUT", [raw_bucket, raw_key]} when raw_key != "" ->
          {:ok, body, conn} = read_full_body(conn, [])
          bucket = URI.decode(raw_bucket)
          key = decode_key(raw_key)
          FakeS3State.put_object(state_pid, bucket, key, body)

          conn
          |> put_resp_header("etag", ~s("fake-etag"))
          |> send_resp(200, "")

        {"HEAD", [raw_bucket, raw_key]} when raw_key != "" ->
          bucket = URI.decode(raw_bucket)
          key = decode_key(raw_key)

          case FakeS3State.get_object(state_pid, bucket, key) do
            {:ok, bin} ->
              conn
              |> put_resp_header("content-type", "application/octet-stream")
              |> put_resp_header("content-length", Integer.to_string(byte_size(bin)))
              |> send_resp(200, "")

            :error ->
              send_resp(conn, 404, "")
          end

        {"GET", [raw_bucket, raw_key]} when raw_key != "" ->
          bucket = URI.decode(raw_bucket)
          key = decode_key(raw_key)

          case FakeS3State.get_object(state_pid, bucket, key) do
            {:ok, bin} ->
              conn
              |> put_resp_header("content-type", "application/octet-stream")
              |> put_resp_header("content-length", Integer.to_string(byte_size(bin)))
              |> send_resp(200, bin)

            :error ->
              send_resp(conn, 404, "NoSuchKey")
          end

        {"DELETE", [raw_bucket, raw_key]} when raw_key != "" ->
          FakeS3State.delete_object(state_pid, URI.decode(raw_bucket), decode_key(raw_key))
          send_resp(conn, 204, "")

        _ ->
          send_resp(conn, 404, "NotFound")
      end
    end

    defp read_full_body(conn, acc) do
      case read_body(conn, length: 1_048_576) do
        {:ok, chunk, conn} ->
          {:ok, IO.iodata_to_binary(Enum.reverse([chunk | acc])), conn}

        {:more, chunk, conn} ->
          read_full_body(conn, [chunk | acc])
      end
    end

    defp decode_key(raw_key) do
      raw_key
      |> String.split("/")
      |> Enum.map_join("/", &URI.decode/1)
    end

    defp valid_header_sigv4?(auth_hdr, access) when is_binary(auth_hdr) do
      String.starts_with?(auth_hdr, "AWS4-HMAC-SHA256 ") and
        String.contains?(auth_hdr, "Credential=#{access}/")
    end

    defp valid_header_sigv4?(_, _), do: false

    defp valid_presigned_sigv4?(conn, access, secret, region) do
      qp = conn.query_params
      alg = qp["X-Amz-Algorithm"]
      cred = qp["X-Amz-Credential"] || ""
      amz_date = qp["X-Amz-Date"] || ""
      expires = qp["X-Amz-Expires"] || ""
      signed_headers = qp["X-Amz-SignedHeaders"] || ""
      provided_sig = qp["X-Amz-Signature"] || ""
      host = List.first(get_req_header(conn, "host")) || ""

      with "AWS4-HMAC-SHA256" <- alg,
           "300" <- expires,
           "host" <- signed_headers,
           true <- byte_size(amz_date) == 16,
           date = binary_part(amz_date, 0, 8),
           expected_scope = "#{date}/#{region}/s3/aws4_request",
           true <- cred == "#{access}/#{expected_scope}",
           true <- Regex.match?(~r/\A[0-9a-f]{64}\z/, provided_sig) do
        canonical_query =
          [
            {"X-Amz-Algorithm", alg},
            {"X-Amz-Credential", cred},
            {"X-Amz-Date", amz_date},
            {"X-Amz-Expires", expires},
            {"X-Amz-SignedHeaders", signed_headers}
          ]
          |> Enum.sort_by(&elem(&1, 0))
          |> Enum.map_join("&", fn {k, v} -> aws_uri_encode(k) <> "=" <> aws_uri_encode(v) end)

        canonical_req =
          Enum.join(
            [
              conn.method,
              conn.request_path,
              canonical_query,
              "host:#{host}\n",
              "host",
              "UNSIGNED-PAYLOAD"
            ],
            "\n"
          )

        req_hash = :crypto.hash(:sha256, canonical_req) |> Base.encode16(case: :lower)
        sts = "AWS4-HMAC-SHA256\n#{amz_date}\n#{expected_scope}\n#{req_hash}"

        expected_sig =
          ("AWS4" <> secret)
          |> hmac_sha256(date)
          |> hmac_sha256(region)
          |> hmac_sha256("s3")
          |> hmac_sha256("aws4_request")
          |> hmac_sha256(sts)
          |> Base.encode16(case: :lower)

        Plug.Crypto.secure_compare(expected_sig, provided_sig)
      else
        _ -> false
      end
    end

    defp hmac_sha256(key, data), do: :crypto.mac(:hmac, :sha256, key, data)

    defp aws_uri_encode(str) do
      URI.encode(str, fn b ->
        (b >= ?A and b <= ?Z) or (b >= ?a and b <= ?z) or (b >= ?0 and b <= ?9) or
          b in [?-, ?_, ?., ?~]
      end)
    end

    defp xml_escape(s) do
      s
      |> String.replace("&", "&amp;")
      |> String.replace("<", "&lt;")
      |> String.replace(">", "&gt;")
    end
  end

  # ============================================================================
  # Minimal Local Git Smart-HTTP Plug (git-upload-pack for real Scm checkouts)
  # ============================================================================
  defmodule LocalGitSmartHttpPlug do
    @behaviour Plug
    import Plug.Conn

    @impl true
    def init(opts), do: opts

    @impl true
    def call(conn, opts) do
      repos_root = Keyword.fetch!(opts, :repos_root)
      conn = fetch_query_params(conn)

      cond do
        conn.method == "GET" and String.ends_with?(conn.request_path, "/info/refs") and
            conn.query_params["service"] == "git-upload-pack" ->
          rel_repo =
            conn.request_path
            |> String.trim_leading("/")
            |> String.replace_suffix("/info/refs", "")

          repo_path = resolve_bare_repo(repos_root, rel_repo)

          if is_binary(repo_path) do
            git_proto = List.first(get_req_header(conn, "git-protocol"))
            env = if is_binary(git_proto), do: [{"GIT_PROTOCOL", git_proto}], else: []

            {out, 0} =
              System.cmd(
                "git",
                ["upload-pack", "--stateless-rpc", "--advertise-refs", repo_path],
                env: env
              )

            body =
              if is_binary(git_proto) and String.contains?(git_proto, "version=2") do
                out
              else
                "001e# service=git-upload-pack\n0000" <> out
              end

            conn
            |> put_resp_header("content-type", "application/x-git-upload-pack-advertisement")
            |> put_resp_header("cache-control", "no-cache")
            |> send_resp(200, body)
          else
            send_resp(conn, 404, "Repository not found")
          end

        conn.method == "POST" and String.ends_with?(conn.request_path, "/git-upload-pack") ->
          rel_repo =
            conn.request_path
            |> String.trim_leading("/")
            |> String.replace_suffix("/git-upload-pack", "")

          repo_path = resolve_bare_repo(repos_root, rel_repo)

          if is_binary(repo_path) do
            {:ok, raw_req_body, conn} = read_git_body(conn, [])

            req_body =
              case List.first(get_req_header(conn, "content-encoding")) do
                "gzip" -> :zlib.gunzip(raw_req_body)
                _ -> raw_req_body
              end

            git_proto = List.first(get_req_header(conn, "git-protocol"))
            out = run_git_upload_pack_rpc(repo_path, req_body, git_proto)

            conn
            |> put_resp_header("content-type", "application/x-git-upload-pack-result")
            |> put_resp_header("cache-control", "no-cache")
            |> send_resp(200, out)
          else
            send_resp(conn, 404, "Repository not found")
          end

        true ->
          send_resp(conn, 404, "Not found")
      end
    end

    defp resolve_bare_repo(root, rel) do
      candidates = [Path.join(root, rel), Path.join(root, rel <> ".git")]

      Enum.find(candidates, fn cand ->
        expanded = Path.expand(cand)
        expanded_root = Path.expand(root)

        String.starts_with?(expanded, expanded_root <> "/") and
          File.regular?(Path.join(expanded, "HEAD"))
      end)
    end

    defp read_git_body(conn, acc) do
      case read_body(conn, length: 1_048_576) do
        {:ok, chunk, conn} ->
          {:ok, IO.iodata_to_binary(Enum.reverse([chunk | acc])), conn}

        {:more, chunk, conn} ->
          read_git_body(conn, [chunk | acc])
      end
    end

    defp run_git_upload_pack_rpc(repo_path, req_body, git_proto) do
      in_file =
        Path.join(
          System.tmp_dir!(),
          "wally-git-rpc-in-#{System.unique_integer([:positive])}.bin"
        )

      out_file =
        Path.join(
          System.tmp_dir!(),
          "wally-git-rpc-out-#{System.unique_integer([:positive])}.bin"
        )

      try do
        File.write!(in_file, req_body)

        env =
          [{"GIT_IN", in_file}, {"GIT_OUT", out_file}, {"GIT_REPO", repo_path}] ++
            if(is_binary(git_proto), do: [{"GIT_PROTOCOL", git_proto}], else: [])

        {_, 0} =
          System.cmd(
            "sh",
            ["-c", ~s(git upload-pack --stateless-rpc "$GIT_REPO" < "$GIT_IN" > "$GIT_OUT")],
            env: env
          )

        File.read!(out_file)
      after
        _ = File.rm(in_file)
        _ = File.rm(out_file)
      end
    end
  end

  # ============================================================================
  # Shared Setup & Teardown
  # ============================================================================
  setup do
    wait_idle_local_jobs()

    saved_app =
      Map.new(
        [
          :role,
          :storage_driver,
          :database_url,
          :database_direct_url,
          :runner_ttl_ms,
          :lease_ttl_ms,
          :runner_bootstrap_token,
          :runner_heartbeat_flush_ms,
          :retention_runs,
          :artifact_dir,
          :cache_dir,
          :cache_max_bytes,
          :scm_object_dir,
          :artifact_s3_public_endpoint
        ],
        fn k -> {k, Application.fetch_env(:wally_west, k)} end
      )

    s3_env_keys = [
      "WALLY_MASTER_KEY",
      "WALLY_ADMIN_TOKEN",
      "WALLY_RUNNER_BOOTSTRAP_TOKEN",
      "WALLY_STORAGE_DRIVER",
      "WALLY_DATABASE_URL",
      "WALLY_ARTIFACT_S3_ENDPOINT",
      "WALLY_ARTIFACT_S3_PUBLIC_ENDPOINT",
      "WALLY_ARTIFACT_S3_BUCKET",
      "WALLY_ARTIFACT_S3_REGION",
      "WALLY_ARTIFACT_S3_ACCESS_KEY",
      "WALLY_ARTIFACT_S3_SECRET_KEY",
      "WALLY_GITLAB_URL",
      "WALLY_GITLAB_TOKEN"
    ]

    saved_sys = Map.new(s3_env_keys, fn k -> {k, System.get_env(k)} end)

    tmp_root = Path.join(System.tmp_dir!(), "wally-cluster-ha-v1-" <> WallyWest.Ids.new())
    art_dir = Path.join(tmp_root, "artifacts")
    cache_dir = Path.join(tmp_root, "cache")
    scm_dir = Path.join(tmp_root, "scm-objects")
    File.mkdir_p!(art_dir)
    File.mkdir_p!(cache_dir)
    File.mkdir_p!(scm_dir)

    System.put_env("WALLY_MASTER_KEY", "test-master-key-cluster-ha-v1-minimum-32-bytes!!")
    System.delete_env("WALLY_ADMIN_TOKEN")
    System.delete_env("WALLY_STORAGE_DRIVER")
    System.delete_env("WALLY_DATABASE_URL")

    Enum.each(
      [
        "WALLY_ARTIFACT_S3_ENDPOINT",
        "WALLY_ARTIFACT_S3_PUBLIC_ENDPOINT",
        "WALLY_ARTIFACT_S3_BUCKET",
        "WALLY_ARTIFACT_S3_REGION",
        "WALLY_ARTIFACT_S3_ACCESS_KEY",
        "WALLY_ARTIFACT_S3_SECRET_KEY",
        "WALLY_GITLAB_URL",
        "WALLY_GITLAB_TOKEN"
      ],
      &System.delete_env/1
    )

    Application.put_env(:wally_west, :storage_driver, :dets)
    Application.put_env(:wally_west, :artifact_dir, art_dir)
    Application.put_env(:wally_west, :cache_dir, cache_dir)
    Application.put_env(:wally_west, :scm_object_dir, scm_dir)

    WallyWest.Queue.reset()
    WallyWest.Integrations.reset()
    WallyWest.Runners.reset()
    WallyWest.Audit.reset()
    WallyWest.Capacity.reset()
    WallyWest.PubSub.reset_live_logs()

    on_exit(fn ->
      wait_idle_local_jobs()

      # Ensure Postgres driver is deactivated before resetting DETS stores
      System.delete_env("WALLY_STORAGE_DRIVER")
      System.delete_env("WALLY_DATABASE_URL")
      Application.put_env(:wally_west, :storage_driver, :dets)

      if pg_sup = Process.whereis(WallyWest.Storage.Postgres) do
        try do
          Supervisor.stop(pg_sup, :normal, 5_000)
        catch
          :exit, _ -> :ok
        end
      end

      Enum.each(saved_app, fn
        {k, {:ok, v}} -> Application.put_env(:wally_west, k, v)
        {k, :error} -> Application.delete_env(:wally_west, k)
      end)

      Enum.each(saved_sys, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      WallyWest.Queue.reload()
      WallyWest.Queue.reset()
      WallyWest.Integrations.reload()
      WallyWest.Integrations.reset()
      WallyWest.Runners.reload()
      WallyWest.Runners.reset()
      WallyWest.Audit.reset()
      WallyWest.Capacity.reset()
      WallyWest.PubSub.reset_live_logs()
      _ = File.rm_rf(tmp_root)
    end)

    {:ok, tmp_root: tmp_root, art_dir: art_dir, cache_dir: cache_dir}
  end

  # ============================================================================
  # T1 — BEAM O(1) ETS Secondary Indexes & Coalesced Heartbeats
  # ============================================================================
  test "T1 — BEAM O(1) ETS Secondary Indexes (5,000 terminal + 20 queued + 300 runners) & Coalesced Heartbeats" do
    Application.put_env(:wally_west, :role, "controller")
    Application.put_env(:wally_west, :retention_runs, :infinity)
    Application.put_env(:wally_west, :runner_heartbeat_flush_ms, 60_000)

    {:ok, pipeline} =
      WallyWest.create_pipeline(%{
        "name" => "ets-scale-bench-v1",
        "steps" => [
          %{
            "key" => "build",
            "name" => "Build",
            "commands" => ["echo ok"],
            "needs" => []
          }
        ]
      })

    seed_trigger =
      WallyWest.Queue.insert_trigger(pipeline.id, %{
        kind: "manual",
        provider: nil,
        every_seconds: nil,
        repo: nil,
        revision: "main",
        branch: "main"
      })

    seed_step = hd(pipeline.steps)
    template_job = WallyWest.Queue.enqueue(pipeline, seed_trigger, seed_step)

    terminal_template =
      WallyWest.Queue.finish(template_job.id, %{
        status: "succeeded",
        exit_code: 0,
        log: "",
        error: nil,
        source_status: nil
      })

    # Populate remaining 4,999 historical terminal jobs (total = 5,000 terminal jobs)
    base_dt = ~U[2026-01-01 00:00:00.000000Z]

    extra_rows =
      for i <- 2..5_000 do
        jid = "job_hist_#{String.pad_leading(Integer.to_string(i), 5, "0")}"
        tid = if rem(i, 250) == 0, do: seed_trigger.id, else: "trg_hist_#{div(i, 10)}"
        dt = DateTime.add(base_dt, i, :millisecond)

        job_rec = %{
          terminal_template
          | id: jid,
            trigger_id: tid,
            status: if(rem(i, 7) == 0, do: "failed", else: "succeeded"),
            inserted_at: dt,
            started_at: dt,
            finished_at: dt
        }

        {{:job, jid}, job_rec}
      end

    assert :ok = WallyWest.Store.put_many(extra_rows)
    assert :ok = WallyWest.Queue.reload()

    # Enqueue 20 live queued jobs across 4 distinct runs_on tag sets
    tag_sets = [
      ["linux", "x86_64"],
      ["linux", "gpu"],
      ["macos", "arm64"],
      ["linux", "ephemeral", "keda"]
    ]

    live_trigger =
      WallyWest.Queue.insert_trigger(pipeline.id, %{
        kind: "manual",
        provider: nil,
        every_seconds: nil,
        repo: nil,
        revision: "main",
        branch: "main"
      })

    for idx <- 1..20 do
      tags = Enum.at(tag_sets, rem(idx - 1, length(tag_sets)))
      tagged_step = Map.put(seed_step, :runs_on, tags)
      _ = WallyWest.Queue.enqueue(pipeline, live_trigger, tagged_step)
    end

    assert WallyWest.Queue.storage_metrics().stored_jobs_count == 5_020

    # Register 300 remote runners
    registered_runners =
      for r <- 1..300 do
        tags = Enum.at(tag_sets, rem(r - 1, length(tag_sets)))

        {:ok, reg} =
          WallyWest.Runners.register_runner(%{
            "name" => "scale-runner-#{r}",
            "tags" => tags,
            "slots" => 2
          })

        {reg["data"]["id"], reg["token"], tags}
      end

    assert length(WallyWest.Runners.list_runners()) == 300

    # 1. O(1) constant-time token authentication across 300 runners
    {first_id, first_tok, _} = hd(registered_runners)
    {mid_id, mid_tok, _} = Enum.at(registered_runners, 149)
    {last_id, last_tok, _} = List.last(registered_runners)

    {auth_us_1, {:ok, rec1}} =
      :timer.tc(fn -> WallyWest.Runners.authenticate_token(first_tok) end)

    {auth_us_2, {:ok, rec2}} = :timer.tc(fn -> WallyWest.Runners.authenticate_token(mid_tok) end)
    {auth_us_3, {:ok, rec3}} = :timer.tc(fn -> WallyWest.Runners.authenticate_token(last_tok) end)

    assert rec1.id == first_id
    assert rec2.id == mid_id
    assert rec3.id == last_id
    assert auth_us_1 < 10_000
    assert auth_us_2 < 10_000
    assert auth_us_3 < 10_000

    assert {:error, :runner_unauthorized} =
             WallyWest.Runners.authenticate_token("wally_rnr_invalid_nonexistent_token_000000000")

    assert {:error, :runner_unauthorized} = WallyWest.Runners.authenticate_token("not_a_runner")

    # 2. O(1) / O(log N) trigger lookup, demand aggregation, and runner claim over 5,020 jobs
    {trig_lookup_us, trig_jobs} =
      :timer.tc(fn -> WallyWest.Queue.list_jobs_for_trigger(live_trigger.id) end)

    assert length(trig_jobs) == 20
    assert trig_lookup_us < 15_000

    {demand_us, demand_buckets} = :timer.tc(fn -> WallyWest.Queue.queued_demand_by_tags() end)
    assert demand_us < 15_000
    assert Enum.reduce(demand_buckets, 0, &(&1.queued + &2)) == 20

    gpu_runner_rec = WallyWest.Runners.get_runner_record(mid_id)

    {claim_us, claim_res} =
      :timer.tc(fn -> WallyWest.Queue.claim_for_runner(gpu_runner_rec, 0, 30_000) end)

    assert {:ok, claimed_job, _pipe, _trig, _step} = claim_res
    assert claimed_job.status == "running"
    assert Enum.sort(claimed_job.runs_on) == Enum.sort(gpu_runner_rec.tags)
    assert claim_us < 25_000

    # 3. Coalesced Heartbeats: initial transition offline -> online syncs DETS once;
    #    consecutive heartbeats stay in ETS dirty set without synchronous DETS writes.
    assert {:ok, %{"status" => "ok"}} =
             WallyWest.Runners.record_heartbeat(first_id, %{
               "hostname" => "initial-boot-host",
               "slots" => 2,
               "busy_slots" => 0
             })

    [{{:runner, ^first_id}, dets_after_initial}] =
      :dets.lookup(:wally_runners_dets, {:runner, first_id})

    assert dets_after_initial.hostname == "initial-boot-host"
    initial_dets_seen_ms = dets_after_initial.last_seen_unix_ms
    assert is_integer(initial_dets_seen_ms)

    Process.sleep(15)

    for pulse <- 1..25 do
      assert {:ok, %{"status" => "ok"}} =
               WallyWest.Runners.record_heartbeat(first_id, %{
                 "hostname" => "coalesced-host-#{pulse}",
                 "slots" => 2,
                 "busy_slots" => rem(pulse, 2)
               })
    end

    # ETS reflects pulse #25 immediately, while DETS remains untouched (dirty coalesced)
    live_ets_rec = WallyWest.Runners.get_runner_record(first_id)
    assert live_ets_rec.hostname == "coalesced-host-25"
    assert live_ets_rec.last_seen_unix_ms > initial_dets_seen_ms

    runners_state = :sys.get_state(WallyWest.Runners)
    assert MapSet.member?(runners_state.dirty_heartbeats, first_id)

    [{{:runner, ^first_id}, dets_before_flush}] =
      :dets.lookup(:wally_runners_dets, {:runner, first_id})

    assert dets_before_flush.hostname == "initial-boot-host"
    assert dets_before_flush.last_seen_unix_ms == initial_dets_seen_ms

    # Explicit flush persists the coalesced state to DETS and clears dirty set
    assert :ok = WallyWest.Runners.flush_heartbeats()
    runners_state_after = :sys.get_state(WallyWest.Runners)
    refute MapSet.member?(runners_state_after.dirty_heartbeats, first_id)

    [{{:runner, ^first_id}, dets_after_flush}] =
      :dets.lookup(:wally_runners_dets, {:runner, first_id})

    assert dets_after_flush.hostname == "coalesced-host-25"
    assert dets_after_flush.last_seen_unix_ms == live_ets_rec.last_seen_unix_ms
  end

  # ============================================================================
  # T2 — Direct Pre-Signed S3 Data Plane (Zero S3 Keys on Runner & Zero Payload on Controller Disk)
  # ============================================================================
  test "T2 — Direct Pre-Signed S3 Data Plane: produce -> consume via SigV4 URLs with 0 binary payload on Controller disk",
       %{art_dir: art_dir} do
    Application.put_env(:wally_west, :role, "controller")

    {s3_srv, s3_state, s3_url} = start_fake_s3!("wally-test-bucket", "wallyak", "wallysecretkey")
    on_exit(fn -> stop_bandit(s3_srv) end)

    configure_controller_s3!(s3_url, "wally-test-bucket", "wallyak", "wallysecretkey")

    {ctrl_srv, ctrl_url} = start_bandit_controller!()
    on_exit(fn -> stop_bandit(ctrl_srv) end)

    reg_prod =
      json_conn(:post, "/api/v1/runners", %{
        "name" => "s3-producer-runner",
        "tags" => ["s3-prod"],
        "slots" => 1
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    reg_cons =
      json_conn(:post, "/api/v1/runners", %{
        "name" => "s3-consumer-runner",
        "tags" => ["s3-cons"],
        "slots" => 1
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    agent_prod =
      start_runner_agent!(
        controller_url: ctrl_url,
        runner_token: reg_prod["token"],
        hostname: "prod-worker",
        slots: 1,
        poll_ms: 25,
        heartbeat_ms: 150,
        wait_ms: 50,
        ready_file: nil
      )

    agent_cons =
      start_runner_agent!(
        controller_url: ctrl_url,
        runner_token: reg_cons["token"],
        hostname: "cons-worker",
        slots: 1,
        poll_ms: 25,
        heartbeat_ms: 150,
        wait_ms: 50,
        ready_file: nil
      )

    on_exit(fn ->
      stop_runner_agent(agent_prod)
      stop_runner_agent(agent_cons)
    end)

    await_until!(3_000, fn ->
      runners = WallyWest.list_runners()

      Enum.any?(runners, &(&1["name"] == "s3-producer-runner" and &1["status"] == "online")) and
        Enum.any?(runners, &(&1["name"] == "s3-consumer-runner" and &1["status"] == "online"))
    end)

    artifact_content = "direct-s3-zero-controller-disk-payload-" <> String.duplicate("WALLY", 200)
    expected_sha256 = :crypto.hash(:sha256, artifact_content) |> Base.encode16(case: :lower)

    pipe =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "direct-s3-dag-v1",
        "steps" => [
          %{
            "key" => "produce",
            "name" => "Produce Direct to S3",
            "runs_on" => ["s3-prod"],
            "commands" => [
              "mkdir -p out",
              "printf '%s' '#{artifact_content}' > out/release.bin"
            ],
            "paths" => ["out/release.bin"],
            "needs" => []
          },
          %{
            "key" => "consume",
            "name" => "Consume Direct from S3",
            "runs_on" => ["s3-cons"],
            "commands" => [
              "test -f \"$WALLY_ARTIFACTS/produce/release.bin\"",
              "cat \"$WALLY_ARTIFACTS/produce/release.bin\" | grep -q 'direct-s3-zero-controller-disk-payload-'",
              "echo 'S3_UPSTREAM_VERIFIED_OK'"
            ],
            "needs" => ["produce"]
          }
        ]
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    trig =
      json_conn(:post, "/api/v1/pipelines/#{pipe["id"]}/triggers", %{
        "kind" => "manual",
        "revision" => "main"
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    run =
      await_until!(10_000, fn ->
        r =
          conn(:get, "/api/v1/runs/#{trig["id"]}")
          |> Router.call(@opts)
          |> decode_json!(200)

        if r["status"] in ["succeeded", "failed", "cancelled"], do: r, else: false
      end)

    assert run["status"] == "succeeded", "Expected DAG run to succeed, got: #{inspect(run)}"

    produce_step = Enum.find(run["steps"], &(&1["key"] == "produce"))
    consume_step = Enum.find(run["steps"], &(&1["key"] == "consume"))
    assert produce_step["artifacts_count"] == 1

    consume_log =
      conn(:get, "/api/v1/jobs/#{consume_step["job_id"]}/log")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert consume_log["text"] =~ "S3_UPSTREAM_VERIFIED_OK"

    # 1. Verify S3 received the exact binary payload via Pre-Signed PUT and served it via Pre-Signed GET
    object_key = "#{trig["id"]}/produce/release.bin"

    assert {:ok, ^artifact_content} =
             FakeS3State.get_object(s3_state, "wally-test-bucket", object_key)

    assert {:ok, sidecar_sha} =
             FakeS3State.get_object(s3_state, "wally-test-bucket", object_key <> ".sha256")

    assert String.trim(sidecar_sha) == expected_sha256

    s3_reqs = FakeS3State.requests(s3_state)
    target_path = "/wally-test-bucket/#{object_key}"

    presigned_put =
      Enum.find(s3_reqs, fn r ->
        r.method == "PUT" and r.request_path == target_path and r.presigned?
      end)

    presigned_get =
      Enum.find(s3_reqs, fn r ->
        r.method == "GET" and r.request_path == target_path and r.presigned?
      end)

    assert is_map(presigned_put),
           "Expected runner to PUT artifact directly to S3 via presigned URL"

    assert presigned_put.authorization == nil
    assert presigned_put.query_params["X-Amz-Algorithm"] == "AWS4-HMAC-SHA256"
    assert presigned_put.query_params["X-Amz-Expires"] == "300"
    assert String.length(presigned_put.query_params["X-Amz-Signature"]) == 64

    assert is_map(presigned_get),
           "Expected downstream runner to GET artifact directly from S3 via presigned URL"

    assert presigned_get.authorization == nil
    assert presigned_get.query_params["X-Amz-Algorithm"] == "AWS4-HMAC-SHA256"
    assert presigned_get.query_params["X-Amz-Expires"] == "300"

    # Confirm zero S3 requests EVER carried a Bearer wally_rnr_* runner token
    refute Enum.any?(s3_reqs, fn r ->
             is_binary(r.authorization) and String.contains?(r.authorization, "wally_rnr_")
           end)

    # 2. Verify ZERO binary artifact payload files exist on the Controller's local artifact_dir
    controller_step_dir = Path.join([art_dir, trig["id"], "produce"])
    refute File.exists?(Path.join(controller_step_dir, "release.bin"))

    non_sidecar_files =
      if File.dir?(controller_step_dir) do
        controller_step_dir
        |> File.ls!()
        |> Enum.reject(&WallyWest.Artifacts.sidecar_name?/1)
      else
        []
      end

    assert non_sidecar_files == []

    # 3. Downloading via Controller API streams cleanly from S3 with verified X-Wally-Sha256
    dl_conn =
      conn(:get, "/api/v1/jobs/#{produce_step["job_id"]}/artifacts/release.bin")
      |> Router.call(@opts)

    assert dl_conn.status == 200
    assert dl_conn.resp_body == artifact_content
    assert get_resp_header(dl_conn, "x-wally-sha256") == [expected_sha256]
  end

  # ============================================================================
  # T3 — Two-Tier L1/L2 Distributed Build Cache (.tar.gz via Pre-Signed S3) & Anti-Poisoning / Anti-Tar-Slip
  # ============================================================================
  test "T3 — Two-Tier L1/L2 Distributed Build Cache (.tar.gz via Pre-Signed S3), MR 403 anti-poisoning & :symlink_escape protection",
       %{tmp_root: tmp_root, cache_dir: cache_dir} do
    Application.put_env(:wally_west, :role, "controller")

    {s3_srv, s3_state, s3_url} = start_fake_s3!("wally-cache-bucket", "cacheak", "cachesecret")
    on_exit(fn -> stop_bandit(s3_srv) end)
    configure_controller_s3!(s3_url, "wally-cache-bucket", "cacheak", "cachesecret")

    # Start local Git Smart-HTTP server with `acme/app.git` containing `package-lock.json` on `main` and `feat/login`
    repos_root = Path.join(tmp_root, "git-repos")
    create_bare_git_repo_with_branches!(repos_root, "acme/app.git", "lock-v1-cluster-cache")
    {git_srv, git_url} = start_local_git_server!(repos_root)
    on_exit(fn -> stop_bandit(git_srv) end)

    System.put_env("WALLY_GITLAB_URL", git_url)
    System.put_env("WALLY_GITLAB_TOKEN", "glpat-local-cache-test-token")

    {ctrl_srv, ctrl_url} = start_bandit_controller!()
    on_exit(fn -> stop_bandit(ctrl_srv) end)

    reg_runner =
      json_conn(:post, "/api/v1/runners", %{
        "name" => "ephemeral-cache-runner",
        "tags" => ["l2-cache"],
        "slots" => 1
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    runner_token = reg_runner["token"]

    agent =
      start_runner_agent!(
        controller_url: ctrl_url,
        runner_token: runner_token,
        hostname: "cache-node-1",
        slots: 1,
        poll_ms: 25,
        heartbeat_ms: 150,
        wait_ms: 50,
        ready_file: nil
      )

    on_exit(fn -> stop_runner_agent(agent) end)

    await_until!(3_000, fn ->
      Enum.any?(
        WallyWest.list_runners(),
        &(&1["name"] == "ephemeral-cache-runner" and &1["status"] == "online")
      )
    end)

    pipe =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "l2-distributed-cache-pipe",
        "steps" => [
          %{
            "key" => "build-deps",
            "name" => "Build with L1/L2 Cache",
            "runs_on" => ["l2-cache"],
            "source" => %{
              "provider" => "gitlab",
              "repo" => "acme/app",
              "revision" => "main"
            },
            "cache" => %{
              "key_files" => ["package-lock.json"],
              "paths" => ["node_modules"]
            },
            "commands" => [
              "if [ -f node_modules/pkg/cached.txt ]; then echo \"RESTORED:$(cat node_modules/pkg/cached.txt)\"; else echo 'COLD_BUILD_MISS'; mkdir -p node_modules/pkg; printf 'L2_TAR_GZ_PAYLOAD_V1' > node_modules/pkg/cached.txt; fi"
            ],
            "needs" => []
          }
        ]
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    # 1. Runner 1 executes on `main` -> L1/L2 miss -> populates L1 AND uploads `.tar.gz` to L2 S3 via presigned PUT
    trig_main =
      json_conn(:post, "/api/v1/pipelines/#{pipe["id"]}/triggers", %{
        "kind" => "manual",
        "revision" => "main"
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    run_main =
      await_until!(10_000, fn ->
        r =
          conn(:get, "/api/v1/runs/#{trig_main["id"]}") |> Router.call(@opts) |> decode_json!(200)

        if r["status"] in ["succeeded", "failed", "cancelled"], do: r, else: false
      end)

    assert run_main["status"] == "succeeded", "Run on main failed: #{inspect(run_main)}"
    [main_step] = run_main["steps"]

    main_log =
      conn(:get, "/api/v1/jobs/#{main_step["job_id"]}/log")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert main_log["text"] =~ "[cache] miss"
    assert main_log["text"] =~ ~r/(?m)^\d{2}:\d{2}:\d{2}\s+COLD_BUILD_MISS$/
    assert main_log["text"] =~ "[cache] gravado"

    s3_cache_keys = FakeS3State.list_keys(s3_state, "wally-cache-bucket", "cache/#{pipe["id"]}/")
    assert Enum.any?(s3_cache_keys, &String.ends_with?(&1, ".tar.gz"))
    assert Enum.any?(s3_cache_keys, &String.ends_with?(&1, ".tar.gz.sha256"))

    # Confirm L2 upload went directly via presigned PUT without Authorization header
    assert Enum.any?(FakeS3State.requests(s3_state), fn r ->
             r.method == "PUT" and r.presigned? and r.authorization == nil and
               String.ends_with?(r.request_path, ".tar.gz")
           end)

    # 2. Completely wipe L1 `WALLY_CACHE_DIR` (simulating a brand-new ephemeral Runner 2 on another node!)
    File.rm_rf!(cache_dir)
    File.mkdir_p!(cache_dir)
    assert File.ls!(cache_dir) == []

    # Run on feature branch `feat/login` -> L1 miss -> L2 S3 fallback hit from `main` `.tar.gz`!
    trig_feat =
      json_conn(:post, "/api/v1/pipelines/#{pipe["id"]}/triggers", %{
        "kind" => "manual",
        "revision" => "feat/login"
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    run_feat =
      await_until!(10_000, fn ->
        r =
          conn(:get, "/api/v1/runs/#{trig_feat["id"]}") |> Router.call(@opts) |> decode_json!(200)

        if r["status"] in ["succeeded", "failed", "cancelled"], do: r, else: false
      end)

    assert run_feat["status"] == "succeeded", "Run on feat/login failed: #{inspect(run_feat)}"
    [feat_step] = run_feat["steps"]

    feat_log =
      conn(:get, "/api/v1/jobs/#{feat_step["job_id"]}/log")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert feat_log["text"] =~ "[cache] hit"
    assert feat_log["text"] =~ ~r/(?m)^\d{2}:\d{2}:\d{2}\s+RESTORED:L2_TAR_GZ_PAYLOAD_V1$/
    refute feat_log["text"] =~ ~r/(?m)^\d{2}:\d{2}:\d{2}\s+COLD_BUILD_MISS$/

    assert Enum.any?(FakeS3State.requests(s3_state), fn r ->
             r.method == "GET" and r.presigned? and r.authorization == nil and
               String.ends_with?(r.request_path, ".tar.gz")
           end)

    # 3. Anti-Poisoning: `merge_request` runs receive HTTP 403 if they attempt `op: "save"` on `/cache/presign`
    stop_runner_agent(agent)

    mr_pipe =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "l2-mr-anti-poison-pipe",
        "runs_on" => ["l2-mr-only"],
        "steps" => [
          %{
            "key" => "mr-check",
            "name" => "MR Check",
            "commands" => ["echo mr"],
            "needs" => []
          }
        ]
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    reg_mr_runner =
      json_conn(:post, "/api/v1/runners", %{
        "name" => "mr-verify-runner",
        "tags" => ["l2-mr-only"],
        "slots" => 1
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    mr_token = reg_mr_runner["token"]

    {:ok, mr_trig} =
      WallyWest.create_trigger(mr_pipe["id"], %{
        "kind" => "webhook",
        "provider" => "gitlab",
        "payload" => %{
          "object_kind" => "merge_request",
          "project" => %{"id" => 42, "path_with_namespace" => "acme/app"},
          "object_attributes" => %{
            "action" => "open",
            "state" => "opened",
            "source_branch" => "feat/login",
            "target_branch" => "main",
            "source_project_id" => 42,
            "target_project_id" => 42,
            "last_commit" => %{"id" => "main"}
          }
        }
      })

    assert mr_trig.event == "merge_request"

    mr_bundle =
      json_conn(:post, "/api/v1/runners/claim", %{"wait_ms" => 0, "slot_index" => 0})
      |> put_req_header("authorization", "Bearer " <> mr_token)
      |> Router.call(@opts)
      |> decode_json!(200)

    assert mr_bundle["event"] == "merge_request"
    dummy_hash = String.duplicate("a", 64)

    mr_save_attempt =
      json_conn(
        :post,
        "/api/v1/runners/leases/#{mr_bundle["lease_id"]}/cache/presign",
        %{
          "lease_epoch" => mr_bundle["lease_epoch"],
          "op" => "save",
          "scope_id" => WallyWest.Cache.scope_id("feat/login"),
          "hash" => dummy_hash,
          "size_bytes" => 128,
          "sha256" => dummy_hash
        }
      )
      |> put_req_header("authorization", "Bearer " <> mr_token)
      |> Router.call(@opts)

    assert mr_save_attempt.status == 403

    # Finish the MR lease cleanly
    json_conn(:post, "/api/v1/runners/leases/#{mr_bundle["lease_id"]}/finish", %{
      "lease_epoch" => mr_bundle["lease_epoch"],
      "status" => "succeeded",
      "exit_code" => 0
    })
    |> put_req_header("authorization", "Bearer " <> mr_token)
    |> Router.call(@opts)
    |> decode_json!(200)

    # 4. Anti-Tar-Slip: malicious `.tar.gz` containing symlink escaping (`../../etc/passwd`) -> `{:error, :symlink_escape}`
    malicious_root = Path.join(tmp_root, "malicious-tar-build")
    malicious_src = Path.join(malicious_root, "src")
    malicious_dest = Path.join(malicious_root, "dest")
    evil_tar = Path.join(malicious_root, "evil-escape.tar.gz")
    File.mkdir_p!(Path.join(malicious_src, "node_modules"))
    File.mkdir_p!(malicious_dest)
    File.ln_s!("../../etc/passwd", Path.join(malicious_src, "node_modules/pwn"))

    {_, 0} = System.cmd("tar", ["-czf", evil_tar, "-C", malicious_src, "node_modules"])

    assert {:error, :symlink_escape} =
             WallyWest.Cache.unpack_tar_gz_safely(evil_tar, malicious_dest)

    refute File.exists?(Path.join(malicious_dest, "node_modules/pwn"))
  end

  # ============================================================================
  # T4 — Queue-Driven Ephemeral Runner (WALLY_RUNNER_ONCE=true) & KEDA Demand Endpoint
  # ============================================================================
  test "T4 — Queue-Driven Ephemeral Runner (once: true) claims 1 job + auto-deregisters, idle_timeout exits cleanly & KEDA demand metrics",
       %{tmp_root: tmp_root} do
    Application.put_env(:wally_west, :role, "controller")
    boot_token = "wally-bootstrap-token-keda-ephemeral-2026"
    Application.put_env(:wally_west, :runner_bootstrap_token, boot_token)

    {ctrl_srv, ctrl_url} = start_bandit_controller!()
    on_exit(fn -> stop_bandit(ctrl_srv) end)

    pipe =
      json_conn(:post, "/api/v1/pipelines", %{
        "name" => "keda-once-pipe",
        "runs_on" => ["keda-once", "linux"],
        "steps" => [
          %{
            "key" => "ephemeral-task",
            "name" => "Ephemeral Task",
            "commands" => ["echo 'RAN_ON_EPHEMERAL_ONCE'"],
            "needs" => []
          }
        ]
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    # Enqueue 2 independent runs so 2 jobs sit queued simultaneously
    trig1 =
      json_conn(:post, "/api/v1/pipelines/#{pipe["id"]}/triggers", %{
        "kind" => "manual",
        "revision" => "main"
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    trig2 =
      json_conn(:post, "/api/v1/pipelines/#{pipe["id"]}/triggers", %{
        "kind" => "manual",
        "revision" => "main"
      })
      |> Router.call(@opts)
      |> decode_json!(201)

    # 1. Validate Prometheus `/metrics` & `GET /api/v1/runners/autoscaler/demand`
    metrics_conn = conn(:get, "/metrics") |> Router.call(@opts)
    assert metrics_conn.status == 200
    assert metrics_conn.resp_body =~ ~s(wally_storage_driver_info{driver="dets"} 1)
    assert metrics_conn.resp_body =~ ~s(wally_queue_jobs_queued{runs_on="keda-once,linux"} 2)

    demand =
      conn(:get, "/api/v1/runners/autoscaler/demand")
      |> put_req_header("authorization", "Bearer " <> boot_token)
      |> Router.call(@opts)
      |> decode_json!(200)

    assert demand["storage_driver"] == "dets"
    assert demand["total_queued"] == 2

    assert Enum.any?(demand["buckets"], fn b ->
             Enum.sort(b["runs_on"]) == ["keda-once", "linux"] and b["queued"] == 2
           end)

    # 2. Start ephemeral `once: true` runner with 2 jobs in the queue -> must claim & finish EXACTLY 1, auto-deregister, and exit `:completed`
    ready_once_1 = Path.join(tmp_root, "once-1.ready")

    once_pid_1 =
      start_runner_agent!(
        controller_url: ctrl_url,
        bootstrap_token: boot_token,
        runner_name: "keda-job-pod-1",
        tags: ["keda-once", "linux"],
        once: true,
        on_once_exit: self(),
        idle_timeout_ms: 4_000,
        poll_ms: 25,
        wait_ms: 40,
        heartbeat_ms: 200,
        ready_file: ready_once_1
      )

    mon_1 = Process.monitor(once_pid_1)
    assert_receive {:runner_once_finished, :completed}, 8_000
    assert_receive {:DOWN, ^mon_1, :process, ^once_pid_1, :normal}, 3_000
    refute File.exists?(ready_once_1)

    # Exactly 1 of the 2 runs succeeded; the 2nd run is STILL queued!
    run1 = conn(:get, "/api/v1/runs/#{trig1["id"]}") |> Router.call(@opts) |> decode_json!(200)
    run2 = conn(:get, "/api/v1/runs/#{trig2["id"]}") |> Router.call(@opts) |> decode_json!(200)
    statuses = Enum.sort([run1["status"], run2["status"]])
    assert statuses == ["queued", "succeeded"]

    # Runner 1 auto-deregistered from Controller fleet
    refute Enum.any?(WallyWest.list_runners(), &(&1["name"] == "keda-job-pod-1"))

    # Demand endpoint now reports 1 remaining job
    demand_after_1 =
      conn(:get, "/api/v1/runners/autoscaler/demand")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert demand_after_1["total_queued"] == 1

    # Clear queue and test `once: true` with empty queue -> auto-deregisters and exits `:idle_timeout`
    WallyWest.Queue.reset()
    ready_once_idle = Path.join(tmp_root, "once-idle.ready")

    once_pid_idle =
      start_runner_agent!(
        controller_url: ctrl_url,
        bootstrap_token: boot_token,
        runner_name: "keda-job-pod-idle",
        tags: ["keda-once", "linux"],
        once: true,
        on_once_exit: self(),
        idle_timeout_ms: 400,
        poll_ms: 30,
        wait_ms: 50,
        heartbeat_ms: 200,
        ready_file: ready_once_idle
      )

    mon_idle = Process.monitor(once_pid_idle)
    assert_receive {:runner_once_finished, :idle_timeout}, 4_000
    assert_receive {:DOWN, ^mon_idle, :process, ^once_pid_idle, :normal}, 2_000
    refute File.exists?(ready_once_idle)
    refute Enum.any?(WallyWest.list_runners(), &(&1["name"] == "keda-job-pod-idle"))
  end

  # ============================================================================
  # PostgreSQL 16 Real Integration Tests (T5 & T6 — active when WALLY_TEST_POSTGRES_URL is set)
  # ============================================================================
  if System.get_env("WALLY_TEST_POSTGRES_URL") not in [nil, ""] do
    test "T5 — Lossless Migration DETS -> PostgreSQL 16 (verified counts, monthly partitions & AES-256-GCM Vault/STS roundtrip)" do
      pg_url = String.trim(System.fetch_env!("WALLY_TEST_POSTGRES_URL"))
      Application.put_env(:wally_west, :role, "controller")

      # Start clean Postgres schema first so target database has 0 stale rows
      start_and_reset_postgres!(pg_url)
      stop_postgres_supervisor!()

      # 1. Populate rich state in DETS mode (Pipelines, Triggers, Jobs, Runners, AES-256-GCM Vault, STS keys, Audit)
      Application.put_env(:wally_west, :storage_driver, :dets)
      assert WallyWest.Storage.driver() == :dets

      {:ok, pipe} =
        WallyWest.create_pipeline(%{
          "name" => "pg16-migration-pipe",
          "runs_on" => ["pg-mig"],
          "steps" => [
            %{
              "key" => "step-a",
              "name" => "Step A",
              "commands" => ["echo a"],
              "needs" => []
            }
          ]
        })

      {:ok, trig} = WallyWest.create_trigger(pipe.id, %{"kind" => "manual", "revision" => "main"})
      assert :ok = WallyWest.Queue.flush()

      {:ok, reg_runner} =
        WallyWest.Runners.register_runner(%{
          "name" => "migrated-dets-runner",
          "tags" => ["pg-mig"],
          "slots" => 2
        })

      migrated_runner_token = reg_runner["token"]

      secret_plaintext = "vault-aes-256-gcm-super-secret-payload-v1-cluster-98765"

      assert {:ok, _} =
               WallyWest.Integrations.put_secret("MIGRATED_VAULT_KEY", secret_plaintext, %{
                 "pipelines" => ["pg16-migration-pipe"]
               })

      assert {:ok, _} =
               WallyWest.Integrations.put_secret("GLOBAL_MIG_KEY", "global-secret-val-4321")

      {:ok, sts_keys_before} = WallyWest.PluginSts.load_or_init!()
      active_kid_before = hd(sts_keys_before)["kid"]
      assert is_binary(active_kid_before)

      WallyWest.Audit.record("qa@wally.local", "migration.seed", "system", "dets-1", nil, "sha1")

      # 2. Execute Migrator against real PostgreSQL 16
      assert {:ok, report} =
               WallyWest.Storage.Migrator.migrate_dets_to_postgres(database_url: pg_url)

      assert report["status"] == "migrated"
      assert report["verified"] == true
      assert report["pipelines_migrated"] == 1
      assert report["triggers_migrated"] == 1
      assert report["jobs_migrated"] == 1
      assert report["runners_migrated"] == 1
      assert report["vault_entries_migrated"] >= 2
      assert report["audit_events_migrated"] >= 1
      assert report["sts_keys_migrated"] >= 1
      assert Regex.match?(~r/\A[0-9a-f]{64}\z/, report["integrity_sha256"])

      # 3. Switch runtime to PostgreSQL 16, wipe RAM ETS caches, and verify lossless hydration & decryption
      start_postgres_supervisor!(pg_url)
      Application.put_env(:wally_west, :database_url, pg_url)
      Application.put_env(:wally_west, :storage_driver, :postgres)
      assert WallyWest.Storage.postgres?() == true
      assert WallyWest.Storage.healthy?() == true

      # Verify monthly range partitions exist for wally_triggers, wally_jobs, and wally_audit_events
      now = DateTime.utc_now()
      ym = "#{now.year}_#{String.pad_leading(Integer.to_string(now.month), 2, "0")}"

      for parent_table <- ["wally_triggers", "wally_jobs", "wally_audit_events"] do
        part_rows =
          WallyWest.Storage.Postgres.query!(
            """
            SELECT c.relname
            FROM pg_inherits i
            JOIN pg_class c ON c.oid = i.inhrelid
            JOIN pg_class p ON p.oid = i.inhparent
            WHERE p.relname = $1
            """,
            [parent_table]
          ).rows
          |> List.flatten()

        assert "#{parent_table}_#{ym}" in part_rows
        assert "#{parent_table}_default" in part_rows
      end

      # Verify raw SQL ciphertext in wally_vault_entries NEVER contains plaintext secrets
      vault_blobs =
        WallyWest.Storage.Postgres.query!("SELECT payload FROM wally_vault_entries", []).rows
        |> Enum.map(&hd/1)

      assert length(vault_blobs) >= 2

      Enum.each(vault_blobs, fn raw_bin ->
        refute :binary.match(raw_bin, secret_plaintext) != :nomatch
        refute :binary.match(raw_bin, "global-secret-val-4321") != :nomatch
      end)

      # Wipe in-memory ETS and reload exclusively from PostgreSQL 16
      WallyWest.Integrations.wipe_memory()
      assert :ok = WallyWest.Integrations.reload_cache_from_storage()
      assert :ok = WallyWest.Runners.reload_from_storage()
      {:ok, sts_keys_after} = WallyWest.PluginSts.reload_from_storage()

      assert hd(sts_keys_after)["kid"] == active_kid_before

      assert {:ok, "global-secret-val-4321"} =
               WallyWest.Integrations.resolve_global_env_secret("GLOBAL_MIG_KEY")

      scoped_pairs =
        WallyWest.Integrations.secret_pairs_for(%{
          pipeline_name: "pg16-migration-pipe",
          branch: "main"
        })

      assert {"MIGRATED_VAULT_KEY", secret_plaintext} in scoped_pairs

      # Verify migrated pipeline, trigger, job, runner auth & audit events via PostgreSQL
      assert WallyWest.get_pipeline(pipe.id).name == "pg16-migration-pipe"
      assert WallyWest.Queue.get_trigger(trig.id).id == trig.id
      assert length(WallyWest.Queue.list_jobs_for_trigger(trig.id)) == 1
      assert {:ok, auth_rec} = WallyWest.Runners.authenticate_token(migrated_runner_token)
      assert auth_rec.name == "migrated-dets-runner"

      assert {:ok, audit_events} = WallyWest.Audit.list(%{"action" => "migration.seed"})
      assert Enum.any?(audit_events, &(&1["action"] == "migration.seed"))
    end

    test "T6 — Active-Active Concurrent SKIP LOCKED Claims (30/30 unique), Fenced ClusterLease & Zero-MVCC-Bloat PubSub Live-Logs (> 8 KB)" do
      pg_url = String.trim(System.fetch_env!("WALLY_TEST_POSTGRES_URL"))
      Application.put_env(:wally_west, :role, "controller")

      start_and_reset_postgres!(pg_url)
      Application.put_env(:wally_west, :database_url, pg_url)
      Application.put_env(:wally_west, :storage_driver, :postgres)
      assert WallyWest.Storage.postgres?() == true

      # 1. Enqueue 30 jobs in PostgreSQL 16 and fire 30 concurrent claim tasks (`FOR UPDATE SKIP LOCKED`)
      {:ok, pipe} =
        WallyWest.create_pipeline(%{
          "name" => "skip-locked-30-pipe",
          "runs_on" => ["pg-ha-concurrent"],
          "steps" => [
            %{
              "key" => "parallel-step",
              "name" => "Parallel Step",
              "commands" => ["echo ha"],
              "needs" => []
            }
          ]
        })

      step = hd(pipe.steps)

      enqueued_jobs =
        for i <- 1..30 do
          trig =
            WallyWest.Queue.insert_trigger(pipe.id, %{
              kind: "manual",
              provider: nil,
              every_seconds: nil,
              repo: nil,
              revision: "main",
              branch: "main",
              env: %{"BATCH_IDX" => Integer.to_string(i)}
            })

          WallyWest.Queue.enqueue(pipe, trig, step)
        end

      assert length(enqueued_jobs) == 30

      {:ok, reg} =
        WallyWest.Runners.register_runner(%{
          "name" => "pg-ha-fleet-runner",
          "tags" => ["pg-ha-concurrent"],
          "slots" => 32
        })

      runner_rec = WallyWest.Runners.get_runner_record(reg["data"]["id"])

      claim_results =
        1..30
        |> Task.async_stream(
          fn slot_idx ->
            WallyWest.Storage.Postgres.claim_for_runner(runner_rec, slot_idx, 30_000)
          end,
          max_concurrency: 30,
          timeout: 15_000
        )
        |> Enum.map(fn {:ok, res} -> res end)

      claimed_jobs =
        Enum.map(claim_results, fn {:ok, claimed, _p, _t} -> claimed end)

      claimed_job_ids = Enum.map(claimed_jobs, & &1.id)
      claimed_lease_ids = Enum.map(claimed_jobs, & &1.lease_id)

      assert length(Enum.uniq(claimed_job_ids)) == 30
      assert length(Enum.uniq(claimed_lease_ids)) == 30
      assert MapSet.equal?(MapSet.new(claimed_job_ids), MapSet.new(enqueued_jobs, & &1.id))

      # 31st claim immediately returns :empty
      assert :empty = WallyWest.Storage.Postgres.claim_for_runner(runner_rec, 31, 30_000)

      # 2. Fenced ClusterLease election: pod_a wins epoch=1, pod_b gets :standby, post-TTL pod_b takes epoch=2
      base_ms = 1_750_000_000_000

      assert {:ok, 1} =
               WallyWest.ClusterLease.acquire_or_renew("dispatcher_leader", 5_000,
                 holder_id: "pod_a",
                 now_ms: base_ms
               )

      # Same leader renewing keeps epoch = 1
      assert {:ok, 1} =
               WallyWest.ClusterLease.acquire_or_renew("dispatcher_leader", 5_000,
                 holder_id: "pod_a",
                 now_ms: base_ms + 2_000
               )

      # Rival pod_b before TTL expiry receives :standby
      assert :standby =
               WallyWest.ClusterLease.acquire_or_renew("dispatcher_leader", 5_000,
                 holder_id: "pod_b",
                 now_ms: base_ms + 4_000
               )

      # After TTL expires (base_ms + 2_000 + 5_000 = base_ms + 7_000), pod_b takes over with fencing_epoch = 2
      assert {:ok, 2} =
               WallyWest.ClusterLease.acquire_or_renew("dispatcher_leader", 5_000,
                 holder_id: "pod_b",
                 now_ms: base_ms + 8_000
               )

      assert :standby =
               WallyWest.ClusterLease.acquire_or_renew("dispatcher_leader", 5_000,
                 holder_id: "pod_a",
                 now_ms: base_ms + 9_000
               )

      # 3. Zero-MVCC-Bloat Live Logs & > 8,000 B PubSub Framing / wally_pubsub_overflow
      target_job = hd(claimed_jobs)
      {:ok, _} = Registry.register(WallyWest.EventRegistry, :stream, [])

      large_chunk =
        Enum.map_join(1..180, "\n", fn line_no ->
          "line-#{String.pad_leading(Integer.to_string(line_no), 4, "0")}-" <>
            String.duplicate("SPEEDFORCE_BEAM_CLUSTER_", 3)
        end)

      assert byte_size(large_chunk) > 10_000

      assert {:ok, updated_job} =
               WallyWest.Queue.append_lease_log(
                 target_job.lease_id,
                 runner_rec.id,
                 target_job.lease_epoch,
                 large_chunk
               )

      assert byte_size(updated_job.log) >= byte_size(large_chunk)
      assert WallyWest.PubSub.get_live_log(target_job.id) =~ "line-0180-SPEEDFORCE_BEAM_CLUSTER_"

      # Inspect raw SQL row in `wally_jobs` while status == 'running': payload.log MUST be nil!
      [[raw_payload_bin, has_inline_log, log_offloaded, sql_status]] =
        WallyWest.Storage.Postgres.query!(
          "SELECT payload, has_inline_log, log_offloaded, status FROM wally_jobs WHERE id = $1",
          [target_job.id]
        ).rows

      assert sql_status == "running"
      assert has_inline_log == false
      assert log_offloaded == false
      raw_sql_job = WallyWest.Storage.Postgres.decode_term(raw_payload_bin)
      assert raw_sql_job.log == nil

      # Yet reading via Queue.get_job/1 hydrates the live log seamlessly from ETS
      hydrated_job = WallyWest.Queue.get_job(target_job.id)
      assert hydrated_job.log =~ "line-0001-SPEEDFORCE_BEAM_CLUSTER_"
      assert hydrated_job.log =~ "line-0180-SPEEDFORCE_BEAM_CLUSTER_"

      # Verify > 8,000 B broadcast wrote an overflow record to `wally_pubsub_overflow` and hydrates on remote pod
      overflow_rows =
        WallyWest.Storage.Postgres.query!(
          "SELECT id, event_type FROM wally_pubsub_overflow ORDER BY created_at_ms DESC LIMIT 5",
          []
        ).rows

      assert overflow_rows != []
      [ovf_id, ovf_event_type] = hd(overflow_rows)
      assert String.starts_with?(ovf_id, "ovf_")
      assert ovf_event_type == "job_log"

      # Drain local dispatch message first, then simulate sibling pod receiving the NOTIFY overflow pointer
      flush_mailbox_events()

      remote_pointer =
        Jason.encode!(%{
          "origin" => "pod_remote_sibling",
          "overflow_id" => ovf_id
        })

      assert :ok = WallyWest.PubSub.handle_remote_notification(remote_pointer)
      assert_receive {:wally_event, "job_log", %{"delta" => remote_delta}}, 2_000
      assert byte_size(remote_delta) > 8_000

      # Verify UTF-8 <= 4 KiB live_log_chunk framing reassembles cleanly on sibling pod
      frames = WallyWest.PubSub.slice_utf8_chunks(large_chunk, 4_096)
      assert length(frames) >= 3
      assert Enum.all?(frames, &(byte_size(&1) <= 4_096))

      remote_job_id = "job_remote_reassembly_check"

      Enum.each(frames, fn frame ->
        WallyWest.PubSub.handle_remote_notification(
          Jason.encode!(%{
            "origin" => "pod_remote_sibling",
            "kind" => "live_log_chunk",
            "job_id" => remote_job_id,
            "chunk" => frame,
            "max_bytes" => 1_048_576
          })
        )
      end)

      assert WallyWest.PubSub.get_live_log(remote_job_id) == large_chunk
    end

    defp start_postgres_supervisor!(pg_url) do
      if Process.whereis(WallyWest.Storage.Postgres) == nil do
        {:ok, db_cfg} =
          WallyWest.Storage.database_config(%{
            "WALLY_DATABASE_URL" => pg_url,
            "WALLY_DATABASE_POOL_SIZE" => "20",
            "WALLY_DATABASE_PREPARE" => "unnamed"
          })

        {:ok, pid} = WallyWest.Storage.Postgres.start_link(database_config: db_cfg)
        Process.unlink(pid)
      end

      :ok = WallyWest.Storage.Postgres.migrate!()
    end

    defp start_and_reset_postgres!(pg_url) do
      start_postgres_supervisor!(pg_url)
      :ok = WallyWest.Storage.Postgres.reset!()
    end

    defp stop_postgres_supervisor! do
      if pid = Process.whereis(WallyWest.Storage.Postgres) do
        try do
          Supervisor.stop(pid, :normal, 5_000)
        catch
          :exit, _ -> :ok
        end
      end

      :ok
    end

    defp flush_mailbox_events do
      receive do
        {:wally_event, _, _} -> flush_mailbox_events()
      after
        0 -> :ok
      end
    end
  end

  # ============================================================================
  # Test Helpers
  # ============================================================================
  defp start_fake_s3!(bucket, access_key, secret_key) do
    {:ok, state_pid} = FakeS3State.start_link()
    Process.unlink(state_pid)

    {:ok, srv} =
      Bandit.start_link(
        plug:
          {FakeS3Plug,
           state_pid: state_pid,
           bucket: bucket,
           access: access_key,
           secret: secret_key,
           region: "us-east-1"},
        ip: {127, 0, 0, 1},
        port: 0,
        scheme: :http
      )

    Process.unlink(srv)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(srv)
    {srv, state_pid, "http://127.0.0.1:#{port}"}
  end

  defp configure_controller_s3!(endpoint, bucket, access_key, secret_key) do
    System.put_env("WALLY_ARTIFACT_S3_ENDPOINT", endpoint)
    System.put_env("WALLY_ARTIFACT_S3_PUBLIC_ENDPOINT", endpoint)
    System.put_env("WALLY_ARTIFACT_S3_BUCKET", bucket)
    System.put_env("WALLY_ARTIFACT_S3_REGION", "us-east-1")
    System.put_env("WALLY_ARTIFACT_S3_ACCESS_KEY", access_key)
    System.put_env("WALLY_ARTIFACT_S3_SECRET_KEY", secret_key)
    assert WallyWest.ArtifactS3.enabled?() == true
  end

  defp create_bare_git_repo_with_branches!(repos_root, bare_rel_path, lock_contents) do
    work = Path.join(repos_root, "seed-work-" <> WallyWest.Ids.new())
    bare = Path.join(repos_root, bare_rel_path)
    File.mkdir_p!(work)
    File.mkdir_p!(Path.dirname(bare))

    {_, 0} = System.cmd("git", ["init", "--quiet", "-b", "main", work])
    {_, 0} = System.cmd("git", ["-C", work, "config", "user.email", "qa@wally.local"])
    {_, 0} = System.cmd("git", ["-C", work, "config", "user.name", "Wally QA"])
    File.write!(Path.join(work, "package-lock.json"), lock_contents <> "\n")
    {_, 0} = System.cmd("git", ["-C", work, "add", "package-lock.json"])
    {_, 0} = System.cmd("git", ["-C", work, "commit", "--quiet", "-m", "initial lockfile"])
    {_, 0} = System.cmd("git", ["-C", work, "checkout", "--quiet", "-b", "feat/login"])
    File.write!(Path.join(work, "feature.txt"), "login-screen\n")
    {_, 0} = System.cmd("git", ["-C", work, "add", "feature.txt"])
    {_, 0} = System.cmd("git", ["-C", work, "commit", "--quiet", "-m", "add login feature"])
    {_, 0} = System.cmd("git", ["-C", work, "checkout", "--quiet", "main"])
    {_, 0} = System.cmd("git", ["clone", "--quiet", "--bare", work, bare])
    _ = File.rm_rf(work)
    bare
  end

  defp start_local_git_server!(repos_root) do
    bind_ip = local_non_loopback_ipv4!()
    host_str = bind_ip |> :inet.ntoa() |> List.to_string()

    {:ok, srv} =
      Bandit.start_link(
        plug: {LocalGitSmartHttpPlug, repos_root: repos_root},
        ip: bind_ip,
        port: 0,
        scheme: :http
      )

    Process.unlink(srv)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(srv)
    {srv, "http://#{host_str}:#{port}"}
  end

  defp local_non_loopback_ipv4! do
    {:ok, ifaddrs} = :inet.getifaddrs()

    ip =
      Enum.find_value(ifaddrs, nil, fn {_ifname, opts} ->
        Enum.find_value(opts, nil, fn
          {:addr, {a, b, _c, _d} = ipv4}
          when a != 127 and a != 0 and not (a == 169 and b == 254) and a < 224 ->
            ipv4

          _ ->
            nil
        end)
      end)

    assert is_tuple(ip),
           "Expected at least one non-loopback IPv4 interface for local Git HTTP test"

    ip
  end

  defp start_bandit_controller! do
    {:ok, srv} =
      Bandit.start_link(
        plug: WallyWest.Router,
        ip: {127, 0, 0, 1},
        port: 0,
        scheme: :http
      )

    Process.unlink(srv)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(srv)
    {srv, "http://127.0.0.1:#{port}"}
  end

  defp stop_bandit(srv) when is_pid(srv) do
    if Process.alive?(srv) do
      Supervisor.stop(srv, :normal, 5_000)
    end
  catch
    :exit, _ -> :ok
  end

  defp start_runner_agent!(opts) do
    {:ok, pid} = WallyWest.Runner.Agent.start_link([{:name, nil} | opts])
    Process.unlink(pid)
    pid
  end

  defp stop_runner_agent(pid) when is_pid(pid) do
    if Process.alive?(pid) do
      GenServer.stop(pid, :normal, 5_000)
    end
  catch
    :exit, _ -> :ok
  end

  defp await_until!(timeout_ms, fun) when is_integer(timeout_ms) and is_function(fun, 0) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_await_until!(deadline, fun)
  end

  defp do_await_until!(deadline, fun) do
    case fun.() do
      val when val in [false, nil] ->
        if System.monotonic_time(:millisecond) >= deadline do
          flunk("Timeout waiting for condition in ClusterHaV1Test")
        else
          Process.sleep(25)
          do_await_until!(deadline, fun)
        end

      truthy ->
        truthy
    end
  end

  defp wait_idle_local_jobs do
    if Process.whereis(WallyWest.JobSupervisor) do
      Enum.reduce_while(1..100, :ok, fn _, :ok ->
        if DynamicSupervisor.count_children(WallyWest.JobSupervisor).active == 0 do
          {:halt, :ok}
        else
          Process.sleep(15)
          {:cont, :ok}
        end
      end)
    end
  end

  defp json_conn(method, path, body) do
    conn(method, path, Jason.encode!(body))
    |> put_req_header("content-type", "application/json")
  end

  defp decode_json!(conn, expected_status) do
    assert conn.status == expected_status,
           "Expected HTTP #{expected_status}, got #{conn.status}: #{conn.resp_body}"

    Jason.decode!(conn.resp_body)
  end
end
