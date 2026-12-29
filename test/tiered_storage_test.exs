defmodule WallyWest.TieredStorageTest do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test
  import Bitwise

  alias WallyWest.Router

  @opts Router.init([])

  @tracked_envs ~w(
    WALLY_ADMIN_TOKEN
    WALLY_SALUS_ISSUER_URL
    WALLY_SALUS_REQUIRED
    WALLY_TIERED_STORAGE_ENABLED
    WALLY_TIERED_STORAGE_LOCKED
    WALLY_DEFAULT_PIPELINE_KEEP_RUNS
    WALLY_TIERED_RECOMMEND_RUNS
    WALLY_TIERED_RECOMMEND_PIPELINES
    WALLY_TIERED_RECOMMEND_DETS_MB
  )

  @tracked_app_keys [
    :audit_max_bytes,
    :retention_runs,
    :retention_days,
    :tiered_storage_enabled,
    :default_pipeline_keep_runs,
    :tiered_recommend_runs,
    :tiered_recommend_pipelines,
    :tiered_recommend_dets_mb,
    :tiered_recommend_dets_bytes,
    :tiered_mock_dets_size_bytes,
    :test_tiered_oidc_issuer,
    :test_tiered_oidc_pub
  ]

  defmodule MockOidcPlug do
    use Plug.Router
    plug(:match)
    plug(:dispatch)

    get "/.well-known/openid-configuration" do
      issuer = Application.fetch_env!(:wally_west, :test_tiered_oidc_issuer)

      body =
        Jason.encode!(%{
          "issuer" => issuer,
          "jwks_uri" => issuer <> "/jwks.json"
        })

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, body)
    end

    get "/jwks.json" do
      pub = Application.fetch_env!(:wally_west, :test_tiered_oidc_pub)

      body =
        Jason.encode!(%{
          "keys" => [
            %{
              "kty" => "OKP",
              "crv" => "Ed25519",
              "alg" => "EdDSA",
              "use" => "sig",
              "kid" => "tiered-ed-1",
              "x" => Base.url_encode64(pub, padding: false)
            }
          ]
        })

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, body)
    end

    match _ do
      send_resp(conn, 404, "not_found")
    end
  end

  setup do
    saved_envs = Map.new(@tracked_envs, &{&1, System.get_env(&1)})
    saved_apps = Map.new(@tracked_app_keys, &{&1, Application.fetch_env(:wally_west, &1)})

    Enum.each(@tracked_envs, &System.delete_env/1)
    Enum.each(@tracked_app_keys, &Application.delete_env(:wally_west, &1))

    WallyWest.Integrations.reset()
    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()
    WallyWest.Audit.reset()

    on_exit(fn ->
      Enum.each(saved_envs, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      Enum.each(saved_apps, fn
        {k, :error} -> Application.delete_env(:wally_west, k)
        {k, {:ok, v}} -> Application.put_env(:wally_west, k, v)
      end)

      WallyWest.Integrations.reset()
      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
      WallyWest.Audit.reset()
    end)

    :ok
  end

  test "1. Modo padrão (off/inline) preserva operação atual e Scale Advisor dispara recomendação nos 3 limiares (/system/storage, /health e /metrics)" do
    st0 = conn(:get, "/api/v1/system/storage") |> Router.call(@opts) |> decode_json!(200)

    assert st0["tiered_enabled"] == false
    assert st0["storage_mode"] == "inline"
    assert st0["source"] == "default"
    assert st0["locked"] == false
    assert st0["locked_by_env"] == false
    assert st0["dets_limit_bytes"] == 2_147_483_648
    assert st0["default_pipeline_keep_runs"] == 20
    assert st0["total_runs_dispatched"] == 0
    assert st0["recommendation"]["should_enable"] == false
    assert st0["recommendation"]["reasons"] == []

    # Com Tiered Storage desligado, o log permanece inline em ETS/DETS e nenhum .log.gz é criado
    pipe =
      create_pipeline!(%{
        "name" => "inline-default-pipe",
        "steps" => [
          %{
            "key" => "build",
            "name" => "Build",
            "commands" => ["echo inline-hello-world"],
            "needs" => []
          }
        ]
      })

    assert WallyWest.Queue.run_ids_for_pipeline(pipe["id"]) == []

    trig1 = trigger_and_wait!(pipe["id"])
    assert trig1["id"] in WallyWest.Queue.run_ids_for_pipeline(pipe["id"])

    [raw_job] = WallyWest.Queue.list_jobs()
    assert is_binary(raw_job.log)
    assert raw_job.log =~ "inline-hello-world"
    refute Map.get(raw_job, :log_offloaded, false)
    refute File.exists?(WallyWest.LogStore.base_dir())

    st1 = conn(:get, "/api/v1/system/storage") |> Router.call(@opts) |> decode_json!(200)
    assert st1["total_runs_dispatched"] == 1
    assert st1["stored_pipelines_count"] == 1
    assert st1["stored_runs_count"] == 1
    assert st1["inline_log_jobs_count"] == 1
    assert st1["offloaded_log_jobs_count"] == 0

    # --- Limiar 1: WALLY_TIERED_RECOMMEND_RUNS ---
    System.put_env("WALLY_TIERED_RECOMMEND_RUNS", "2")
    _trig2 = trigger_and_wait!(pipe["id"])

    st_runs = conn(:get, "/api/v1/system/storage") |> Router.call(@opts) |> decode_json!(200)
    assert st_runs["total_runs_dispatched"] == 2
    assert st_runs["recommendation"]["should_enable"] == true
    assert Enum.any?(st_runs["recommendation"]["reasons"], &(&1 =~ "2 runs"))

    health_rec = conn(:get, "/health") |> Router.call(@opts) |> decode_json!(200)
    assert health_rec["storage_mode"] == "inline"
    assert health_rec["storage_recommended"] == true

    metrics_txt = get_metrics_text!()
    assert metrics_txt =~ "wally_total_runs_dispatched 2"
    assert metrics_txt =~ "wally_tiered_storage_enabled 0"
    assert metrics_txt =~ "wally_tiered_storage_recommended 1"
    assert metrics_txt =~ ~r/wally_dets_size_bytes \d+/

    System.delete_env("WALLY_TIERED_RECOMMEND_RUNS")

    # --- Limiar 2: WALLY_TIERED_RECOMMEND_PIPELINES ---
    System.put_env("WALLY_TIERED_RECOMMEND_PIPELINES", "2")

    _pipe2 =
      create_pipeline!(%{
        "name" => "second-pipe",
        "steps" => [
          %{"key" => "s1", "name" => "S1", "commands" => ["echo ok"], "needs" => []}
        ]
      })

    st_pipes = conn(:get, "/api/v1/system/storage") |> Router.call(@opts) |> decode_json!(200)
    assert st_pipes["stored_pipelines_count"] == 2
    assert st_pipes["recommendation"]["should_enable"] == true
    assert Enum.any?(st_pipes["recommendation"]["reasons"], &(&1 =~ "2 pipelines"))
    System.delete_env("WALLY_TIERED_RECOMMEND_PIPELINES")

    # --- Limiar 3: WALLY_TIERED_RECOMMEND_DETS_MB ---
    System.put_env("WALLY_TIERED_RECOMMEND_DETS_MB", "1")
    Application.put_env(:wally_west, :tiered_mock_dets_size_bytes, 2 * 1_048_576)

    st_dets = conn(:get, "/api/v1/system/storage") |> Router.call(@opts) |> decode_json!(200)
    assert st_dets["recommendation"]["should_enable"] == true
    assert Enum.any?(st_dets["recommendation"]["reasons"], &(&1 =~ "DETS"))
    Application.delete_env(:wally_west, :tiered_mock_dets_size_bytes)
    System.delete_env("WALLY_TIERED_RECOMMEND_DETS_MB")

    # Contador monotônico total_runs_dispatched sobrevive à deleção de pipelines e reload do DETS
    conn(:delete, "/api/v1/pipelines/#{pipe["id"]}") |> Router.call(@opts) |> decode_json!(200)
    assert WallyWest.Queue.run_ids_for_pipeline(pipe["id"]) == []
    WallyWest.Queue.wipe_memory()
    :ok = WallyWest.Queue.reload()
    assert WallyWest.Queue.storage_metrics().total_runs_dispatched == 2

    # OpenAPI 3.1.0 documenta as novas rotas e o código de erro canônico
    assert WallyWest.Contract.error_code(:storage_mode_locked_by_env) ==
             "STORAGE_MODE_LOCKED_BY_ENV"

    spec = WallyWest.openapi_spec()
    assert Map.has_key?(spec["paths"], "/api/v1/system/storage")
    assert Map.has_key?(spec["paths"], "/api/v1/system/storage/compact")
    assert Map.has_key?(spec["paths"], "/api/v1/runs/archive")
  end

  test "2. Ativação via PUT /api/v1/system/storage + compactação retroativa .log.gz (0600), hidratação byte-a-byte e bloqueio 409 WALLY_TIERED_STORAGE_LOCKED" do
    pipe =
      create_pipeline!(%{
        "name" => "offload-hydration-pipe",
        "steps" => [
          %{
            "key" => "emit",
            "name" => "Emit Multiline",
            "commands" => [
              "printf 'linha-alpha-1\\nlinha-beta-2-⚡\\nlinha-gamma-3\\n'"
            ],
            "needs" => []
          }
        ]
      })

    # Job 1 roda com Tiered Storage ainda desligado (log inline no DETS)
    trig1 = trigger_and_wait!(pipe["id"])
    [job1_before] = WallyWest.Queue.list_jobs()
    original_log1 = job1_before.log
    assert is_binary(original_log1) and byte_size(original_log1) > 0
    assert WallyWest.Queue.storage_metrics().inline_log_jobs_count == 1

    # Ativa Tiered Storage com compact_existing: true
    put_resp =
      json_conn(:put, "/api/v1/system/storage", %{
        "tiered_enabled" => true,
        "cold_archive_enabled" => true,
        "default_pipeline_keep_runs" => 15,
        "compact_existing" => true
      })
      |> Router.call(@opts)
      |> decode_json!(200)

    assert put_resp["tiered_enabled"] == true
    assert put_resp["storage_mode"] == "tiered"
    assert put_resp["source"] == "ui_override"
    assert put_resp["default_pipeline_keep_runs"] == 15
    assert put_resp["inline_log_jobs_count"] == 0
    assert put_resp["offloaded_log_jobs_count"] == 1

    # Verifica arquivo .log.gz com permissão 0600 e magic header GZIP (1f 8b)
    {:ok, gz_path1} = WallyWest.LogStore.job_log_path(trig1["id"], job1_before.id)
    assert File.regular?(gz_path1)
    assert band(File.stat!(gz_path1).mode, 0o777) == 0o600
    assert <<0x1F, 0x8B, _::binary>> = File.read!(gz_path1)

    # Confirma que job.log foi zerado (nil) tanto na ETS quanto no arquivo DETS bruto!
    ets_job1 = WallyWest.Queue.get_job(job1_before.id)
    assert ets_job1.log == nil
    assert ets_job1.log_offloaded == true
    assert ets_job1.log_bytes == byte_size(original_log1)
    assert ets_job1.log_lines == WallyWest.Events.count_lines(original_log1)

    assert {:ok, dets_job1} = WallyWest.Store.lookup_raw({:job, job1_before.id})
    assert dets_job1.log == nil
    assert dets_job1.log_offloaded == true

    # Job 2 roda já com Tiered Storage ativo -> nasce terminal diretamente offloaded
    trig2 = trigger_and_wait!(pipe["id"])
    job2_ets = Enum.find(WallyWest.Queue.list_jobs(), &(&1.trigger_id == trig2["id"]))
    assert job2_ets.log == nil
    assert job2_ets.log_offloaded == true
    {:ok, gz_path2} = WallyWest.LogStore.job_log_path(trig2["id"], job2_ets.id)
    assert File.regular?(gz_path2)
    assert band(File.stat!(gz_path2).mode, 0o777) == 0o600

    # GET /api/v1/jobs?include_log=false não traz "log" mas preserva log_bytes e log_lines exatos
    summary_list =
      conn(:get, "/api/v1/jobs?include_log=false")
      |> Router.call(@opts)
      |> decode_json!(200)

    s1 = Enum.find(summary_list["data"], &(&1["id"] == job1_before.id))
    refute Map.has_key?(s1, "log")
    assert s1["log_bytes"] == byte_size(original_log1)
    assert s1["log_lines"] == WallyWest.Events.count_lines(original_log1)

    # GET /api/v1/jobs/:id e GET /api/v1/jobs/:id/log?offset= hidratam byte-a-byte!
    hydrated1 =
      conn(:get, "/api/v1/jobs/#{job1_before.id}")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert hydrated1["log"] == original_log1
    assert hydrated1["log_bytes"] == byte_size(original_log1)

    full_slice =
      conn(:get, "/api/v1/jobs/#{job1_before.id}/log?offset=0")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert full_slice["text"] == original_log1
    assert full_slice["total_bytes"] == byte_size(original_log1)
    assert full_slice["next_offset"] == byte_size(original_log1)

    offset = 9
    expected_tail = binary_part(original_log1, offset, byte_size(original_log1) - offset)

    partial_slice =
      conn(:get, "/api/v1/jobs/#{job1_before.id}/log?offset=#{offset}")
      |> Router.call(@opts)
      |> decode_json!(200)

    assert partial_slice["offset"] == offset
    assert partial_slice["text"] == expected_tail

    # Testa POST /api/v1/system/storage/compact explícito em job legado inline
    json_conn(:put, "/api/v1/system/storage", %{"tiered_enabled" => false})
    |> Router.call(@opts)
    |> decode_json!(200)

    trig3 = trigger_and_wait!(pipe["id"])
    job3_inline = Enum.find(WallyWest.Queue.list_jobs(), &(&1.trigger_id == trig3["id"]))
    assert is_binary(job3_inline.log) and byte_size(job3_inline.log) > 0

    json_conn(:put, "/api/v1/system/storage", %{
      "tiered_enabled" => true,
      "compact_existing" => false
    })
    |> Router.call(@opts)
    |> decode_json!(200)

    assert WallyWest.Queue.storage_metrics().inline_log_jobs_count == 1

    compact_resp =
      json_conn(:post, "/api/v1/system/storage/compact", %{})
      |> Router.call(@opts)
      |> decode_json!(200)

    assert compact_resp["compacted_jobs"] == 1
    assert compact_resp["freed_bytes"] == byte_size(job3_inline.log)
    assert compact_resp["storage"]["inline_log_jobs_count"] == 0
    assert compact_resp["storage"]["offloaded_log_jobs_count"] == 3

    # /health e /metrics refletem modo tiered ativo
    health_tiered = conn(:get, "/health") |> Router.call(@opts) |> decode_json!(200)
    assert health_tiered["storage_mode"] == "tiered"
    assert health_tiered["storage_recommended"] == false

    metrics_tiered = get_metrics_text!()
    assert metrics_tiered =~ "wally_tiered_storage_enabled 1"
    assert metrics_tiered =~ "wally_tiered_storage_recommended 0"

    # WALLY_TIERED_STORAGE_LOCKED=true bloqueia mutação com 409 STORAGE_MODE_LOCKED_BY_ENV
    System.put_env("WALLY_TIERED_STORAGE_LOCKED", "true")
    System.put_env("WALLY_TIERED_STORAGE_ENABLED", "true")

    locked_err =
      json_conn(:put, "/api/v1/system/storage", %{"tiered_enabled" => false})
      |> Router.call(@opts)
      |> decode_json!(409)

    assert locked_err["error"] == "STORAGE_MODE_LOCKED_BY_ENV"
  end

  test "3. Retenção justa por pipeline (default_pipeline_keep_runs) + Cold Run Archive (.jsonl.gz 0600) com filtro estrito WallyWest.Acl" do
    json_conn(:put, "/api/v1/system/storage", %{
      "tiered_enabled" => true,
      "cold_archive_enabled" => true,
      "default_pipeline_keep_runs" => 2
    })
    |> Router.call(@opts)
    |> decode_json!(200)

    public_pipe =
      create_pipeline!(%{
        "name" => "public-deploy-pipe",
        "steps" => [
          %{
            "key" => "deploy",
            "name" => "Deploy Public",
            "commands" => ["echo public-run"],
            "needs" => []
          }
        ]
      })

    restricted_pipe =
      create_pipeline!(%{
        "name" => "alpha-secret-pipe",
        "acl" => %{
          "read" => ["team:alpha"],
          "operate" => ["team:alpha"]
        },
        "steps" => [
          %{
            "key" => "vault-step",
            "name" => "Alpha Step",
            "commands" => ["echo alpha-only"],
            "needs" => []
          }
        ]
      })

    # Dispara 5 runs na pipeline pública e 4 runs na pipeline restrita (sem que uma esvazie a outra!)
    pub_runs =
      for idx <- 1..5 do
        Process.sleep(3)

        trigger_and_wait!(public_pipe["id"], %{
          "kind" => "manual",
          "revision" => "pub-rev-#{idx}",
          "env" => %{"SENSITIVE_INLINE_VAR" => "never-archive-secret-#{idx}"}
        })
      end

    alpha_runs =
      for idx <- 1..4 do
        Process.sleep(3)

        trigger_and_wait!(restricted_pipe["id"], %{
          "kind" => "manual",
          "revision" => "alpha-rev-#{idx}"
        })
      end

    # Cada pipeline manteve exatamente suas 2 runs mais recentes vivas no DETS!
    live_runs = WallyWest.list_runs()
    live_pub = Enum.filter(live_runs, &(&1.pipeline_id == public_pipe["id"]))
    live_alpha = Enum.filter(live_runs, &(&1.pipeline_id == restricted_pipe["id"]))
    assert length(live_pub) == 2
    assert length(live_alpha) == 2

    # As 3 antigas de public_pipe + 2 antigas de restricted_pipe foram seladas no Cold Archive (.jsonl.gz 0600)
    pruned_pub_first = hd(pub_runs)["id"]
    refute File.exists?(Path.join(WallyWest.LogStore.base_dir(), pruned_pub_first))

    st = conn(:get, "/api/v1/system/storage") |> Router.call(@opts) |> decode_json!(200)
    assert st["total_runs_dispatched"] == 9
    assert st["stored_runs_count"] == 4
    assert st["archived_runs_count"] == 5

    {:ok, chunk_files} = File.ls(WallyWest.ColdArchive.runs_dir())
    gz_chunks = Enum.filter(chunk_files, &String.ends_with?(&1, ".jsonl.gz"))
    assert gz_chunks != []

    Enum.each(gz_chunks, fn fname ->
      fpath = Path.join(WallyWest.ColdArchive.runs_dir(), fname)
      assert band(File.stat!(fpath).mode, 0o777) == 0o600
      decompressed = :zlib.gunzip(File.read!(fpath))
      # Jamais persiste variáveis de ambiente nem logs brutos no arquivo frio!
      refute decompressed =~ "never-archive-secret"
      refute decompressed =~ "SENSITIVE_INLINE_VAR"
    end)

    # Pluga OIDC real em porta efêmera para validar filtro estrito WallyWest.Acl em GET /api/v1/runs/archive
    {pub_key, priv_key} = :crypto.generate_key(:eddsa, :ed25519)
    oidc_pid = start_supervised!({Bandit, plug: MockOidcPlug, ip: {127, 0, 0, 1}, port: 0})
    {:ok, {_ip, oidc_port}} = ThousandIsland.listener_info(oidc_pid)
    issuer = "http://127.0.0.1:#{oidc_port}"

    Application.put_env(:wally_west, :test_tiered_oidc_issuer, issuer)
    Application.put_env(:wally_west, :test_tiered_oidc_pub, pub_key)

    json_conn(:put, "/api/v1/integrations/iam", %{
      "provider" => "oidc",
      "enabled" => true,
      "required" => true,
      "issuer_url" => issuer,
      "audience" => "wally-west-api"
    })
    |> Router.call(@opts)
    |> decode_json!(200)

    tok_admin = mint_ed25519_jwt(priv_key, issuer, "wally-west-api", ["wally:admin"])

    tok_alpha =
      mint_ed25519_jwt(priv_key, issuer, "wally-west-api", ["wally:viewer", "team:alpha"])

    tok_outsider = mint_ed25519_jwt(priv_key, issuer, "wally-west-api", ["wally:viewer"])

    # Admin e membro de team:alpha enxergam as 5 runs arquivadas
    arch_admin =
      conn(:get, "/api/v1/runs/archive")
      |> put_req_header("authorization", "Bearer " <> tok_admin)
      |> Router.call(@opts)
      |> decode_json!(200)

    assert length(arch_admin["data"]) == 5

    arch_alpha =
      conn(:get, "/api/v1/runs/archive")
      |> put_req_header("authorization", "Bearer " <> tok_alpha)
      |> Router.call(@opts)
      |> decode_json!(200)

    assert length(arch_alpha["data"]) == 5
    assert Enum.any?(arch_alpha["data"], &(&1["pipeline_id"] == restricted_pipe["id"]))

    # Outsider sem team:alpha enxerga APENAS as 3 runs da pipeline pública (zero vazamento da restrita!)
    arch_outsider =
      conn(:get, "/api/v1/runs/archive")
      |> put_req_header("authorization", "Bearer " <> tok_outsider)
      |> Router.call(@opts)
      |> decode_json!(200)

    assert length(arch_outsider["data"]) == 3
    assert Enum.all?(arch_outsider["data"], &(&1["pipeline_id"] == public_pipe["id"]))

    arch_outsider_filtered =
      conn(:get, "/api/v1/runs/archive?pipeline_id=#{restricted_pipe["id"]}")
      |> put_req_header("authorization", "Bearer " <> tok_outsider)
      |> Router.call(@opts)
      |> decode_json!(200)

    assert arch_outsider_filtered["data"] == []

    # Verifica estrutura completa dos itens arquivados
    sample = hd(arch_outsider["data"])
    assert sample["pipeline_name"] == "public-deploy-pipe"
    assert sample["status"] == "succeeded"
    assert is_list(sample["steps_summary"])
    assert hd(sample["steps_summary"])["key"] == "deploy"
    assert hd(sample["steps_summary"])["exit_code"] == 0
    assert length(alpha_runs) == 4
  end

  test "4. Audit Vault sela segmentos archive/audit/audit-*.jsonl.gz (0600) em múltiplas rotações sem perder nenhum evento" do
    Application.put_env(:wally_west, :audit_max_bytes, 360)

    json_conn(:put, "/api/v1/system/storage", %{
      "tiered_enabled" => true,
      "cold_archive_enabled" => true
    })
    |> Router.call(@opts)
    |> decode_json!(200)

    expected_ids =
      for idx <- 1..16, do: "res-audit-seq-#{String.pad_leading(to_string(idx), 2, "0")}"

    Enum.each(expected_ids, fn rid ->
      :ok =
        WallyWest.Audit.record(
          %{"id" => "sec-auditor", "email" => "auditor@exemplo.interno"},
          "pipeline.update",
          "pipeline",
          rid,
          "before_" <> rid,
          "after_" <> rid
        )
    end)

    audit_archive_dir = WallyWest.ColdArchive.audit_dir()
    {:ok, entries} = File.ls(audit_archive_dir)
    sealed_files = Enum.filter(entries, &String.ends_with?(&1, ".jsonl.gz")) |> Enum.sort()

    # Forçou múltiplas rotações e cada segmento selado possui permissão estrita 0600
    assert length(sealed_files) >= 3

    archived_events =
      Enum.flat_map(sealed_files, fn fname ->
        path = Path.join(audit_archive_dir, fname)
        assert band(File.stat!(path).mode, 0o777) == 0o600

        path
        |> File.read!()
        |> :zlib.gunzip()
        |> String.split("\n", trim: true)
        |> Enum.map(&Jason.decode!/1)
      end)

    live_tail_events =
      WallyWest.Audit.path()
      |> File.read!()
      |> String.split("\n", trim: true)
      |> Enum.map(&Jason.decode!/1)

    recovered_ids =
      (archived_events ++ live_tail_events)
      |> Enum.map(& &1["resource_id"])
      |> MapSet.new()

    # 100% dos 16 eventos sequenciais estão preservados entre os segmentos .jsonl.gz e o tail ativo!
    Enum.each(expected_ids, fn rid ->
      assert MapSet.member?(recovered_ids, rid),
             "Evento de auditoria #{rid} perdido durante múltiplas rotações!"
    end)

    st = conn(:get, "/api/v1/system/storage") |> Router.call(@opts) |> decode_json!(200)
    assert st["archived_audit_segments_count"] == length(sealed_files)
  end

  test "segurança: safe_gunzip bloqueia GZIP bomb/truncamento e ACL SSE restringe system_storage_updated" do
    # [SEC-TS-01] GZIP Decompression Bomb bloqueado sem estourar memória nem levantar exceção
    bomb_gz = :zlib.gzip(:binary.copy(<<0>>, 2 * 1024 * 1024))
    assert byte_size(bomb_gz) < 8_192
    assert WallyWest.LogStore.safe_gunzip(bomb_gz, 512 * 1024) == ""

    # [SEC-TS-01] Stream válido, stream truncado pela metade e CRC32 adulterado
    valid_payload = :crypto.strong_rand_bytes(64 * 1024)
    valid_gz = :zlib.gzip(valid_payload)
    assert WallyWest.LogStore.safe_gunzip(valid_gz, 128 * 1024) == valid_payload

    truncated_gz = binary_part(valid_gz, 0, div(byte_size(valid_gz), 2))
    assert WallyWest.LogStore.safe_gunzip(truncated_gz, 128 * 1024) == ""

    bad_crc_gz =
      binary_part(valid_gz, 0, byte_size(valid_gz) - 5) <>
        <<Bitwise.bxor(:binary.at(valid_gz, byte_size(valid_gz) - 5), 0xFF)>> <>
        binary_part(valid_gz, byte_size(valid_gz) - 4, 4)

    assert WallyWest.LogStore.safe_gunzip(bad_crc_gz, 128 * 1024) == ""

    # [SEC-TS-02] SSE system_storage_updated / system_ui_updated exigem vault_manage ou iam_admin
    viewer_ctx = %{method: "oidc_bearer", principal: %{"direct_roles" => ["wally:viewer"]}}
    operator_ctx = %{method: "oidc_bearer", principal: %{"direct_roles" => ["wally:operator"]}}
    vault_ctx = %{method: "oidc_bearer", principal: %{"direct_roles" => ["wally:vault:manage"]}}
    admin_ctx = %{method: "oidc_bearer", principal: %{"direct_roles" => ["wally:admin"]}}
    local_ctx = %{method: "local_network", principal: nil}

    for evt <- ["system_storage_updated", "system_ui_updated"] do
      refute WallyWest.Acl.sse_allowed?(viewer_ctx, evt, %{})
      refute WallyWest.Acl.sse_allowed?(operator_ctx, evt, %{})
      refute WallyWest.Acl.sse_allowed?(%{}, evt, %{})
      assert WallyWest.Acl.sse_allowed?(vault_ctx, evt, %{})
      assert WallyWest.Acl.sse_allowed?(admin_ctx, evt, %{})
      assert WallyWest.Acl.sse_allowed?(local_ctx, evt, %{})
    end
  end

  # --- Helpers ---

  defp create_pipeline!(payload) do
    json_conn(:post, "/api/v1/pipelines", payload)
    |> Router.call(@opts)
    |> decode_json!(201)
  end

  defp trigger_and_wait!(pipeline_id, payload \\ %{"kind" => "manual", "revision" => "main"}) do
    trig =
      json_conn(:post, "/api/v1/pipelines/#{pipeline_id}/triggers", payload)
      |> Router.call(@opts)
      |> decode_json!(201)

    await_until!(5_000, fn ->
      run =
        conn(:get, "/api/v1/runs/#{trig["id"]}")
        |> Router.call(@opts)
        |> decode_json!(200)

      run["status"] in ["succeeded", "failed", "cancelled"]
    end)

    trig
  end

  defp get_metrics_text! do
    resp = conn(:get, "/metrics") |> Router.call(@opts)
    assert resp.status == 200
    resp.resp_body
  end

  defp mint_ed25519_jwt(priv_key, issuer, audience, roles) do
    now = System.system_time(:second)

    header =
      %{"alg" => "EdDSA", "typ" => "JWT", "kid" => "tiered-ed-1"}
      |> Jason.encode!()
      |> Base.url_encode64(padding: false)

    claims =
      %{
        "iss" => issuer,
        "aud" => audience,
        "sub" => "user-" <> Enum.join(roles, "-"),
        "email" => "tester@exemplo.interno",
        "roles" => roles,
        "iat" => now - 5,
        "nbf" => now - 5,
        "exp" => now + 600
      }
      |> Jason.encode!()
      |> Base.url_encode64(padding: false)

    signing_input = header <> "." <> claims
    sig = :crypto.sign(:eddsa, :none, signing_input, [priv_key, :ed25519])
    signing_input <> "." <> Base.url_encode64(sig, padding: false)
  end

  defp json_conn(method, path, body) do
    conn(method, path, Jason.encode!(body))
    |> put_req_header("content-type", "application/json")
  end

  defp decode_json!(conn, expected_status) do
    assert conn.status == expected_status,
           "Esperava HTTP #{expected_status}, recebeu #{conn.status}: #{conn.resp_body}"

    Jason.decode!(conn.resp_body)
  end

  defp await_until!(timeout_ms, fun) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_await_until!(deadline, fun)
  end

  defp do_await_until!(deadline, fun) do
    case fun.() do
      truthy when truthy not in [false, nil] ->
        truthy

      _ ->
        if System.monotonic_time(:millisecond) >= deadline do
          flunk("Timeout aguardando condição assíncrona da run")
        else
          Process.sleep(20)
          do_await_until!(deadline, fun)
        end
    end
  end
end
