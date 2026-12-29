defmodule WallyWest.StoreTest do
  use ExUnit.Case, async: false

  @real_v0_backup "/app/tmp/backups/wally-west.v0-legacy.dets"

  @app_keys [
    :max_log_bytes,
    :log_flush_ms,
    :retention_runs,
    :retention_days,
    :artifact_dir,
    :sandbox_fun
  ]

  @env_keys ~w(
    WALLY_MAX_LOG_BYTES
    WALLY_RETENTION_RUNS
    WALLY_RETENTION_DAYS
  )

  setup do
    saved_app = Map.new(@app_keys, &{&1, Application.fetch_env(:wally_west, &1)})
    saved_env = Map.new(@env_keys, &{&1, System.get_env(&1)})

    Enum.each(@app_keys, &Application.delete_env(:wally_west, &1))
    Enum.each(@env_keys, &System.delete_env/1)

    stop_jobs()
    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()
    WallyWest.Store.reset_stats()

    on_exit(fn ->
      stop_jobs()

      Enum.each(saved_app, fn
        {k, :error} -> Application.delete_env(:wally_west, k)
        {k, {:ok, v}} -> Application.put_env(:wally_west, k, v)
      end)

      Enum.each(saved_env, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
      WallyWest.Store.reset_stats()
    end)

    :ok
  end

  test "P0-3: 1 append_log em histórico de 1.000 jobs grava exatamente 1 objeto no DETS, não 1.000" do
    Application.put_env(:wally_west, :retention_runs, :infinity)

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "mil-jobs",
               "steps" => [
                 %{"key" => "step1", "name" => "Step 1", "commands" => ["echo ok"], "needs" => []}
               ]
             })

    step = hd(pipeline.steps)

    jobs =
      for i <- 1..1_000 do
        WallyWest.Queue.enqueue(pipeline, %{id: "trg-#{i}"}, step)
      end

    :ok = WallyWest.Queue.flush()
    :ok = WallyWest.Store.sync()

    assert length(WallyWest.list_jobs()) == 1_000
    assert {:ok, _} = WallyWest.Store.lookup_raw({:job, hd(jobs).id})
    assert {:ok, _} = WallyWest.Store.lookup_raw({:job, List.last(jobs).id})
    assert length(WallyWest.Store.load()) == 1_002

    :ok = WallyWest.Store.reset_stats()

    parent = self()
    handler_id = "store-write-test-#{System.unique_integer([:positive])}"

    :ok =
      :telemetry.attach(
        handler_id,
        [:wally_west, :store, :write],
        &__MODULE__.relay_store_telemetry/4,
        parent
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    target = Enum.at(jobs, 500)
    updated = WallyWest.Queue.append_log(target.id, "linha-incremental-unica")
    assert updated.log =~ "linha-incremental-unica"

    # Antes do flush, zero escrita em disco mas já visível na ETS
    assert WallyWest.Store.stats().objects_written == 0
    assert WallyWest.get_job(target.id).log =~ "linha-incremental-unica"

    :ok = WallyWest.Queue.flush()

    assert WallyWest.Store.stats() == %{
             objects_written: 1,
             objects_deleted: 0,
             sync_calls: 1
           }

    assert_receive {:store_telemetry, [:wally_west, :store, :write], %{objects: 1},
                    %{op: :put_many}}
  end

  test "batching de 500ms agrupa múltiplos append_log em 1 escrita e finish/cancel fazem flush síncrono" do
    Application.put_env(:wally_west, :log_flush_ms, 120)

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "batch-logs",
               "steps" => [
                 %{"key" => "run", "name" => "Run", "commands" => ["echo 1"], "needs" => []}
               ]
             })

    step = hd(pipeline.steps)
    j1 = WallyWest.Queue.enqueue(pipeline, %{id: "batch-1"}, step)
    :ok = WallyWest.Store.reset_stats()

    for idx <- 1..5 do
      acc = Enum.map_join(1..idx, "\n", &"linha-#{&1}")
      WallyWest.Queue.append_log(j1.id, acc)
    end

    assert WallyWest.get_job(j1.id).log =~ "linha-5"
    assert WallyWest.Store.stats().objects_written == 0

    wait_until(
      fn ->
        stats = WallyWest.Store.stats()
        stats.objects_written == 1 and stats.sync_calls == 1
      end,
      60
    )

    # Confirma persistência real no DETS após apagão de memória
    WallyWest.Queue.wipe_memory()
    WallyWest.Queue.reload()
    assert WallyWest.get_job(j1.id).log =~ "linha-5"

    # Flush síncrono imediato no finish cancela o timer pendente sem escrita duplicada
    j2 = WallyWest.Queue.enqueue(pipeline, %{id: "batch-2"}, step)
    :ok = WallyWest.Store.reset_stats()

    WallyWest.Queue.append_log(j2.id, "parcial-1")
    WallyWest.Queue.append_log(j2.id, "parcial-1\nparcial-2")
    assert WallyWest.Store.stats().objects_written == 0

    WallyWest.Queue.finish(j2.id, %{
      status: "succeeded",
      exit_code: 0,
      log: "parcial-1\nparcial-2\nfinal"
    })

    assert WallyWest.Store.stats().objects_written == 1
    Process.sleep(180)
    assert WallyWest.Store.stats().objects_written == 1
  end

  test "teto max_log_bytes corta na fronteira exata de codepoint UTF-8, sanitiza bytes inválidos e não duplica sufixo" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "utf8-cap",
               "steps" => [
                 %{"key" => "cap", "name" => "Cap", "commands" => ["echo 1"], "needs" => []}
               ]
             })

    step = hd(pipeline.steps)
    multibyte_chunk = String.duplicate("áéíóú⚡", 40)

    # Varre 7 limites consecutivos cobrindo todos os alinhamentos de codepoints de 2 e 3 bytes
    for limit <- 120..126 do
      Application.put_env(:wally_west, :max_log_bytes, limit)
      job = WallyWest.Queue.enqueue(pipeline, %{id: "cap-#{limit}"}, step)

      first = WallyWest.Queue.append_log(job.id, multibyte_chunk)
      second = WallyWest.Queue.append_log(job.id, first.log <> "\n" <> multibyte_chunk)

      finished =
        WallyWest.Queue.finish(job.id, %{
          status: "succeeded",
          exit_code: 0,
          log: second.log <> "\n" <> multibyte_chunk
        })

      assert byte_size(finished.log) <= limit
      assert String.valid?(finished.log)
      assert String.ends_with?(finished.log, "\n[log truncado]")
      assert length(String.split(finished.log, "[log truncado]")) == 2
      assert is_binary(Jason.encode!(%{log: finished.log}))
    end

    # Bytes inválidos não quebram String.valid? nem Jason.encode!
    Application.put_env(:wally_west, :max_log_bytes, 200)
    bad_utf8 = <<"prefixo ", 0xFF, 0xFE, 0x80, " sufixo">>
    sanitized = WallyWest.Queue.truncate_log(bad_utf8, 200)
    assert String.valid?(sanitized)
    assert sanitized =~ "prefixo "
    assert sanitized =~ " sufixo"
    assert is_binary(Jason.encode!(%{log: sanitized}))
  end

  test "retenção remove runs terminais antigas e artefatos, preservando agendas, runs ativas e steps if: failure" do
    art_base = Path.join(System.tmp_dir!(), "wally-ret-art-#{WallyWest.Ids.new()}")
    Application.put_env(:wally_west, :artifact_dir, art_base)
    Application.put_env(:wally_west, :retention_runs, 2)
    on_exit(fn -> File.rm_rf(art_base) end)

    assert {:ok, scheduled} =
             WallyWest.create_pipeline(%{
               "name" => "com-agenda",
               "every_seconds" => 60,
               "steps" => [
                 %{"key" => "ok", "name" => "Ok", "commands" => ["echo ok"], "needs" => []}
               ]
             })

    assert {:ok, gate_pipe} =
             WallyWest.create_pipeline(%{
               "name" => "com-gate",
               "steps" => [
                 %{"key" => "gate", "name" => "Gate", "approval" => true, "needs" => []}
               ]
             })

    assert {:ok, recovery_pipe} =
             WallyWest.create_pipeline(%{
               "name" => "com-recovery",
               "steps" => [
                 %{"key" => "boom", "name" => "Boom", "commands" => ["exit 1"], "needs" => []},
                 %{
                   "key" => "recover",
                   "name" => "Recover",
                   "commands" => ["echo rec"],
                   "needs" => ["boom"],
                   "if" => "failure"
                 }
               ]
             })

    # Run waiting_approval ativa (nunca pode ser podada)
    t_wait =
      WallyWest.Queue.insert_trigger(gate_pipe.id, %{
        kind: "manual",
        provider: nil,
        every_seconds: nil,
        repo: nil,
        revision: nil
      })

    j_wait = WallyWest.Queue.enqueue(gate_pipe, t_wait, hd(gate_pipe.steps))
    assert j_wait.status == "waiting_approval"

    # Run onde boom falhou mas recover (if: failure) ainda está pendente de enqueue pelo Dispatcher
    t_rec =
      WallyWest.Queue.insert_trigger(recovery_pipe.id, %{
        kind: "manual",
        provider: nil,
        every_seconds: nil,
        repo: nil,
        revision: nil
      })

    j_boom = WallyWest.Queue.enqueue(recovery_pipe, t_rec, hd(recovery_pipe.steps))

    WallyWest.Queue.finish(j_boom.id, %{
      status: "failed",
      exit_code: 1,
      log: "boom falhou"
    })

    # 4 runs terminais concluídas em sequência cronológica
    completed_runs =
      for idx <- 1..4 do
        Process.sleep(2)

        trg =
          WallyWest.Queue.insert_trigger(scheduled.id, %{
            kind: "manual",
            provider: nil,
            every_seconds: nil,
            repo: nil,
            revision: nil
          })

        art_file = Path.join([art_base, trg.id, "ok", "artifact.txt"])
        File.mkdir_p!(Path.dirname(art_file))
        File.write!(art_file, "art-#{idx}")

        job = WallyWest.Queue.enqueue(scheduled, trg, hd(scheduled.steps))

        WallyWest.Queue.finish(job.id, %{
          status: "succeeded",
          exit_code: 0,
          log: "done-#{idx}"
        })

        {trg.id, job.id, art_file}
      end

    [{t1, j1, a1}, {t2, j2, a2}, {t3, j3, a3}, {t4, j4, a4}] = completed_runs

    # As 2 mais antigas (t1, t2) foram podadas de ETS, DETS e disco de artefatos
    assert WallyWest.Queue.get_trigger(t1) == nil
    assert WallyWest.Queue.get_job(j1) == nil
    assert WallyWest.Store.lookup_raw({:trigger, t1}) == :error
    assert WallyWest.Store.lookup_raw({:job, j1}) == :error
    refute File.exists?(a1)

    assert WallyWest.Queue.get_trigger(t2) == nil
    assert WallyWest.Queue.get_job(j2) == nil
    refute File.exists?(a2)

    # As 2 mais recentes (t3, t4) permanecem intactas
    assert WallyWest.Queue.get_trigger(t3) != nil
    assert WallyWest.Queue.get_job(j3) != nil
    assert File.regular?(a3)

    assert WallyWest.Queue.get_trigger(t4) != nil
    assert WallyWest.Queue.get_job(j4) != nil
    assert File.regular?(a4)

    # Regra de agenda (rule: true), run waiting_approval e run com if: failure pendente preservadas!
    assert Enum.any?(WallyWest.list_triggers(), &(&1.pipeline_id == scheduled.id and &1.rule))
    assert WallyWest.get_job(j_wait.id).status == "waiting_approval"
    assert WallyWest.get_job(j_boom.id) != nil
    assert WallyWest.Queue.get_trigger(t_rec.id) != nil

    # Poda por idade (retention_days: 7) avançando o relógio 8 dias no futuro
    Application.put_env(:wally_west, :retention_runs, :infinity)
    Application.put_env(:wally_west, :retention_days, 7)
    future = DateTime.add(DateTime.utc_now(), 8 * 86_400, :second)

    assert {:ok, 2} = WallyWest.Queue.prune_retention(future)
    assert WallyWest.Queue.get_trigger(t3) == nil
    assert WallyWest.Queue.get_trigger(t4) == nil
    refute File.exists?(a3)
    refute File.exists?(a4)

    # Regra de agenda e runs não-terminais continuam intocadas mesmo após 8 dias
    assert Enum.any?(WallyWest.list_triggers(), &(&1.pipeline_id == scheduled.id and &1.rule))
    assert WallyWest.get_job(j_wait.id).status == "waiting_approval"
    assert WallyWest.get_job(j_boom.id) != nil
  end

  test "migração v0 -> v1 (fixture sintética + backup real v0-legacy), 0 escritas no 2º reload e snapshot/restore seguro" do
    Application.put_env(:wally_west, :retention_runs, :infinity)

    # 1) Fixture v0 sintética sem :schema_version, sem :every_seconds na pipeline e sem :steps no trigger
    v0_path = Path.join(System.tmp_dir!(), "wally-v0-fixture-#{WallyWest.Ids.new()}.dets")
    on_exit(fn -> File.rm_rf(v0_path) end)
    build_synthetic_v0_dets!(v0_path)

    assert :ok = WallyWest.Queue.restore(v0_path)
    assert WallyWest.Store.lookup_raw({:meta, :schema_version}) == {:ok, 1}

    # {:meta, _} jamais entra na ETS da fila nem nas listagens
    refute Enum.any?(:ets.tab2list(:wally_west_ets), fn {k, _} -> match?({:meta, _}, k) end)

    [p_v1] = WallyWest.list_pipelines()
    assert p_v1.schema_version == 1
    assert Map.has_key?(p_v1, :every_seconds)
    assert p_v1.every_seconds == nil

    [t_v1] = WallyWest.list_triggers()
    assert t_v1.schema_version == 1
    assert Map.has_key?(t_v1, :steps)
    assert t_v1.steps == nil

    [j_v1] = WallyWest.list_jobs()
    assert j_v1.schema_version == 1
    assert j_v1.status == "failed"
    assert j_v1.error == "INTERRUPTED"

    # 2º boot / reload sobre base já v1 limpa: ZERO escritas e ZERO syncs no DETS!
    :ok = WallyWest.Store.reset_stats()
    assert :ok = WallyWest.Queue.reload()

    assert WallyWest.Store.stats() == %{
             objects_written: 0,
             objects_deleted: 0,
             sync_calls: 0
           }

    # 2) Migração sobre cópia temporária do snapshot real /app/tmp/backups/wally-west.v0-legacy.dets
    if File.regular?(@real_v0_backup) do
      hash_before = file_sha256(@real_v0_backup)
      real_copy = Path.join(System.tmp_dir!(), "wally-real-v0-copy-#{WallyWest.Ids.new()}.dets")
      on_exit(fn -> File.rm_rf(real_copy) end)
      File.cp!(@real_v0_backup, real_copy)

      assert :ok = WallyWest.Queue.restore(real_copy)
      assert WallyWest.Store.lookup_raw({:meta, :schema_version}) == {:ok, 1}

      real_pipelines = WallyWest.list_pipelines()
      real_triggers = WallyWest.list_triggers()
      real_jobs = WallyWest.list_jobs()

      assert length(real_pipelines) == 3
      assert length(real_triggers) == 46
      assert length(real_jobs) == 46

      assert Enum.all?(
               real_pipelines,
               &(&1.schema_version == 1 and Map.has_key?(&1, :every_seconds))
             )

      assert Enum.all?(real_triggers, &(&1.schema_version == 1 and Map.has_key?(&1, :steps)))
      assert Enum.all?(real_jobs, &(&1.schema_version == 1))

      :ok = WallyWest.Store.reset_stats()
      assert :ok = WallyWest.Queue.reload()

      assert WallyWest.Store.stats() == %{
               objects_written: 0,
               objects_deleted: 0,
               sync_calls: 0
             }

      # Confirma que o backup original DB_SAFEGUARD permaneceu bit-a-bit intocado
      assert file_sha256(@real_v0_backup) == hash_before
    end

    # 3) Snapshot atômico (0600) + Restore + Rejeição de arquivo inválido/versão futura sem derrubar base ativa
    snap_path = Path.join(System.tmp_dir!(), "wally-snap-#{WallyWest.Ids.new()}.dets")
    corrupt_path = Path.join(System.tmp_dir!(), "wally-corrupt-#{WallyWest.Ids.new()}.dets")
    v99_path = Path.join(System.tmp_dir!(), "wally-v99-#{WallyWest.Ids.new()}.dets")

    on_exit(fn ->
      File.rm_rf(snap_path)
      File.rm_rf(corrupt_path)
      File.rm_rf(v99_path)
    end)

    assert {:ok, ^snap_path} = WallyWest.Queue.snapshot(snap_path)
    assert Bitwise.band(File.stat!(snap_path).mode, 0o777) == 0o600
    expected_count = length(WallyWest.list_pipelines())

    File.write!(corrupt_path, "bytes-corrompidos-nao-dets")
    assert {:error, {:invalid_dets, _}} = WallyWest.Queue.restore(corrupt_path)
    assert length(WallyWest.list_pipelines()) == expected_count

    build_future_v99_dets!(v99_path)
    assert {:error, {:unsupported_schema_version, 99}} = WallyWest.Queue.restore(v99_path)
    assert length(WallyWest.list_pipelines()) == expected_count

    WallyWest.Queue.reset()
    assert WallyWest.list_pipelines() == []

    assert :ok = WallyWest.Queue.restore(snap_path)
    assert length(WallyWest.list_pipelines()) == expected_count
  end

  def relay_store_telemetry(event, measurements, metadata, recipient) do
    send(recipient, {:store_telemetry, event, measurements, metadata})
  end

  defp build_synthetic_v0_dets!(path) do
    ref = make_ref()
    {:ok, ^ref} = :dets.open_file(ref, [{:file, String.to_charlist(path)}, {:type, :set}])
    now = DateTime.utc_now()

    v0_pipeline = %{
      id: "p-v0",
      name: "legado-v0",
      steps: [%{key: "s1", name: "S1", commands: ["echo v0"], needs: []}],
      branches: [],
      inserted_at: now
    }

    v0_trigger = %{
      id: "t-v0",
      pipeline_id: "p-v0",
      kind: "manual",
      provider: nil,
      every_seconds: nil,
      repo: nil,
      revision: nil,
      rule: false,
      next_fire_at: nil,
      inserted_at: now
    }

    v0_running_job = %{
      id: "j-v0",
      pipeline_id: "p-v0",
      trigger_id: "t-v0",
      step_key: "s1",
      status: "running",
      superseded: false,
      attempt: 1,
      scheduler_slot: 0,
      exit_code: nil,
      log: "10:00:00 rodando antes do crash",
      source_status: nil,
      error: nil,
      inserted_at: now,
      started_at: now,
      finished_at: nil
    }

    :ok =
      :dets.insert(ref, [
        {{:pipeline, "p-v0"}, v0_pipeline},
        {{:trigger, "t-v0"}, v0_trigger},
        {{:job, "j-v0"}, v0_running_job}
      ])

    :ok = :dets.sync(ref)
    :ok = :dets.close(ref)
  end

  defp build_future_v99_dets!(path) do
    ref = make_ref()
    {:ok, ^ref} = :dets.open_file(ref, [{:file, String.to_charlist(path)}, {:type, :set}])
    :ok = :dets.insert(ref, {{:meta, :schema_version}, 99})
    :ok = :dets.sync(ref)
    :ok = :dets.close(ref)
  end

  defp file_sha256(path) do
    :crypto.hash(:sha256, File.read!(path)) |> Base.encode16(case: :lower)
  end

  defp stop_jobs do
    WallyWest.JobSupervisor
    |> DynamicSupervisor.which_children()
    |> Enum.each(fn {_, pid, _, _} ->
      if is_pid(pid), do: DynamicSupervisor.terminate_child(WallyWest.JobSupervisor, pid)
    end)
  end

  defp wait_until(fun, attempts) do
    cond do
      fun.() ->
        :ok

      attempts <= 0 ->
        flunk("condição não aconteceu a tempo")

      true ->
        Process.sleep(15)
        wait_until(fun, attempts - 1)
    end
  end
end
