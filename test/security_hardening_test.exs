defmodule WallyWest.SecurityHardeningTest do
  use ExUnit.Case, async: false

  @app_keys [
    :step_user,
    :su_exec_path,
    :step_helper_path,
    :euid_override,
    :artifact_dir,
    :sandbox_fun
  ]

  @env_keys ~w(
    WALLY_STEP_USER
    WALLY_MASTER_KEY
  )

  setup do
    saved_app = Map.new(@app_keys, &{&1, Application.fetch_env(:wally_west, &1)})
    saved_env = Map.new(@env_keys, &{&1, System.get_env(&1)})

    Enum.each(@app_keys, &Application.delete_env(:wally_west, &1))
    Enum.each(@env_keys, &System.delete_env/1)

    stop_jobs()
    WallyWest.Queue.reset()
    WallyWest.Integrations.reset()
    WallyWest.Capacity.reset()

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

      WallyWest.Integrations.reset()
      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
    end)

    :ok
  end

  test "P0-6: WALLY_STEP_USER=wally-step isola UID != 0 e bloqueia leitura de /proc/*/environ, DETS (0600) e /app/tmp (0700)" do
    System.put_env("WALLY_MASTER_KEY", "master-key-must-stay-invisible-to-step")
    assert {:ok, _} = WallyWest.put_integration("github", %{"token" => "ghp_vault_secret_123456"})

    store_dets = Path.expand(WallyWest.Store.path())
    vault_dets = Path.expand(WallyWest.Integrations.store_path())
    dets_dir = Path.dirname(store_dets)

    assert Bitwise.band(File.stat!(dets_dir).mode, 0o777) == 0o700
    assert Bitwise.band(File.stat!(store_dets).mode, 0o777) == 0o600
    assert Bitwise.band(File.stat!(vault_dets).mode, 0o777) == 0o600

    System.put_env("WALLY_STEP_USER", "wally-step")
    beam_pid = System.pid()

    probe_script =
      Enum.join(
        [
          "echo \"UN=$(id -un) UID=$(id -u)\"",
          "if cat /proc/1/environ >/dev/null 2>&1; then printf 'RES=%s_%s\\n' LEAK PID1; else echo BLOCKED_PID1; fi",
          "if cat /proc/#{beam_pid}/environ >/dev/null 2>&1; then printf 'RES=%s_%s\\n' LEAK BEAM; else echo BLOCKED_BEAM; fi",
          "if cat '#{store_dets}' >/dev/null 2>&1; then printf 'RES=%s_%s\\n' LEAK STORE; else echo BLOCKED_STORE; fi",
          "if cat '#{vault_dets}' >/dev/null 2>&1; then printf 'RES=%s_%s\\n' LEAK VAULT; else echo BLOCKED_VAULT; fi",
          "if ls -la '#{dets_dir}' >/dev/null 2>&1; then printf 'RES=%s_%s\\n' LEAK TMPDIR; else echo BLOCKED_TMPDIR; fi"
        ],
        " && "
      )

    result =
      WallyWest.Sandbox.run(%{
        commands: [probe_script],
        timeout_seconds: 15,
        source: nil
      })

    assert result.status == "succeeded"
    assert result.log =~ ~r/UN=wally-step UID=[1-9]\d*/
    assert result.log =~ "BLOCKED_PID1"
    assert result.log =~ "BLOCKED_BEAM"
    assert result.log =~ "BLOCKED_STORE"
    assert result.log =~ "BLOCKED_VAULT"
    assert result.log =~ "BLOCKED_TMPDIR"
    refute result.log =~ "RES=LEAK_"
  end

  test "P0-6: bloqueia exfiltração de DETS por symlink direto, symlink de diretório ou symlink em WALLY_ARTIFACTS" do
    assert {:ok, _} =
             WallyWest.put_integration("github", %{"token" => "ghp_anti_symlink_exfil_999"})

    vault_dets = Path.expand(WallyWest.Integrations.store_path())
    dets_dir = Path.dirname(vault_dets)
    dets_file = Path.basename(vault_dets)

    art_dir = Path.join(System.tmp_dir!(), "wally-sec-art-" <> WallyWest.Ids.new())
    Application.put_env(:wally_west, :artifact_dir, art_dir)
    on_exit(fn -> File.rm_rf(art_dir) end)

    System.put_env("WALLY_STEP_USER", "wally-step")

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "anti-symlink",
               "steps" => [
                 %{
                   "key" => "attempt",
                   "name" => "Attempt Exfil",
                   "commands" => [
                     "printf 'clean-artifact' > ok.txt",
                     "ln -s '#{vault_dets}' leak.txt",
                     "ln -s '#{dets_dir}' dirlink",
                     "ln -s '#{vault_dets}' \"$WALLY_ARTIFACTS/direct-leak.dets\""
                   ],
                   "paths" => ["ok.txt", "leak.txt", "dirlink/#{dets_file}"],
                   "needs" => []
                 }
               ]
             })

    assert {:ok, trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait(fn ->
      job = Enum.find(WallyWest.list_jobs(), &(&1.step_key == "attempt"))
      job && job.status == "succeeded"
    end)

    job = Enum.find(WallyWest.list_jobs(), &(&1.step_key == "attempt"))
    assert job.log =~ "[artefato] ok.txt arquivado (14 B)"
    assert job.log =~ "[artefato] leak.txt nao encontrado"
    assert job.log =~ "[artefato] dirlink/#{dets_file} nao encontrado"

    run_art_root = Path.join(art_dir, trigger.id)
    assert File.read!(Path.join([run_art_root, "attempt", "ok.txt"])) == "clean-artifact"
    refute File.exists?(Path.join([run_art_root, "attempt", "leak.txt"]))
    refute File.exists?(Path.join([run_art_root, "attempt", dets_file]))
    refute File.exists?(Path.join(run_art_root, "direct-leak.dets"))
  end

  test "P0-6 + P0-2: artefatos regulares entre steps, timeout e cancelamento matam o grupo de wally-step" do
    art_dir = Path.join(System.tmp_dir!(), "wally-sec-cross-" <> WallyWest.Ids.new())
    Application.put_env(:wally_west, :artifact_dir, art_dir)
    on_exit(fn -> File.rm_rf(art_dir) end)

    System.put_env("WALLY_STEP_USER", "wally-step")

    # 1. Cross-step regular artifact propagation como wally-step
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "isolated-artifacts",
               "steps" => [
                 %{
                   "key" => "produce",
                   "name" => "Produce",
                   "commands" => ["printf 'hello-from-wally-step' > build.txt"],
                   "paths" => ["build.txt"],
                   "needs" => []
                 },
                 %{
                   "key" => "consume",
                   "name" => "Consume",
                   "commands" => ["cat \"$WALLY_ARTIFACTS/produce/build.txt\""],
                   "needs" => ["produce"]
                 }
               ]
             })

    assert {:ok, _} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait(fn ->
      consume = Enum.find(WallyWest.list_jobs(), &(&1.step_key == "consume"))
      consume && consume.status == "succeeded"
    end)

    consume = Enum.find(WallyWest.list_jobs(), &(&1.step_key == "consume"))
    assert consume.log =~ "hello-from-wally-step"

    # 2. Timeout mata toda a árvore de processos do wally-step (pai + filho em background)
    pid_file = Path.join(System.tmp_dir!(), "wally-step-pids-" <> WallyWest.Ids.new())
    File.write!(pid_file, "")
    File.chmod!(pid_file, 0o666)
    on_exit(fn -> File.rm_rf(pid_file) end)

    timed_out =
      WallyWest.Sandbox.run(
        %{
          commands: ["echo $$ >> '#{pid_file}'; sleep 60 & echo $! >> '#{pid_file}'; wait"],
          timeout_seconds: 10,
          source: nil
        },
        timeout_ms: 350,
        grace_ms: 200
      )

    assert timed_out.status == "failed"
    assert timed_out.exit_code == 124

    pids =
      pid_file
      |> File.read!()
      |> String.split("\n", trim: true)
      |> Enum.map(&String.to_integer/1)

    assert length(pids) >= 2
    Enum.each(pids, fn pid -> refute WallyWest.Proc.pid_alive?(pid) end)

    # 3. Cancelamento mata grupo do wally-step em <= 2s
    cancel_pid_file = Path.join(System.tmp_dir!(), "wally-step-cancel-" <> WallyWest.Ids.new())
    File.write!(cancel_pid_file, "")
    File.chmod!(cancel_pid_file, 0o666)
    on_exit(fn -> File.rm_rf(cancel_pid_file) end)

    assert {:ok, slow_pipe} =
             WallyWest.create_pipeline(%{
               "name" => "cancel-wally-step",
               "steps" => [
                 %{
                   "key" => "hold",
                   "name" => "Hold",
                   "commands" => [
                     "echo $$ >> '#{cancel_pid_file}'; sleep 60 & echo $! >> '#{cancel_pid_file}'; wait"
                   ],
                   "needs" => []
                 }
               ]
             })

    assert {:ok, _} = WallyWest.create_trigger(slow_pipe.id, %{"kind" => "manual"})

    wait(fn ->
      pids_written =
        cancel_pid_file |> File.read!() |> String.split("\n", trim: true) |> length()

      pids_written >= 2
    end)

    running_job = Enum.find(WallyWest.list_jobs(), &(&1.pipeline_id == slow_pipe.id))
    t0 = System.monotonic_time(:millisecond)
    assert {:ok, _} = WallyWest.cancel_job(running_job.id)

    wait(fn ->
      current = WallyWest.get_job(running_job.id)

      WallyWest.Capacity.inflight() == 0 and
        is_map(current) and
        current.status == "cancelled" and
        (current.log || "") =~ "[fim] status=cancelled"
    end)

    elapsed = System.monotonic_time(:millisecond) - t0
    assert elapsed <= 2_000

    cancel_pids =
      cancel_pid_file
      |> File.read!()
      |> String.split("\n", trim: true)
      |> Enum.map(&String.to_integer/1)

    Enum.each(cancel_pids, fn pid -> refute WallyWest.Proc.pid_alive?(pid) end)
  end

  test "P0-6: falha fechado com STEP_ISOLATION_UNAVAILABLE quando WALLY_STEP_USER não tem executor disponível" do
    System.put_env("WALLY_STEP_USER", "wally-step")
    Application.put_env(:wally_west, :su_exec_path, "/nonexistent/su-exec")
    Application.put_env(:wally_west, :step_helper_path, "/nonexistent/wally-step-helper")

    res_root_no_bin =
      WallyWest.Sandbox.run(%{
        commands: ["echo SENTINEL_MUST_NOT_RUN"],
        timeout_seconds: 10,
        source: nil
      })

    assert res_root_no_bin.status == "failed"
    assert res_root_no_bin.error == "STEP_ISOLATION_UNAVAILABLE"
    refute res_root_no_bin.log =~ "SENTINEL_MUST_NOT_RUN"

    # Motor não-root sem helper também falha fechado
    Application.delete_env(:wally_west, :su_exec_path)
    Application.put_env(:wally_west, :euid_override, 1001)

    res_nonroot_no_helper =
      WallyWest.Sandbox.run(%{
        commands: ["echo SENTINEL_MUST_NOT_RUN"],
        timeout_seconds: 10,
        source: nil
      })

    assert res_nonroot_no_helper.status == "failed"
    assert res_nonroot_no_helper.error == "STEP_ISOLATION_UNAVAILABLE"
    refute res_nonroot_no_helper.log =~ "SENTINEL_MUST_NOT_RUN"
  end

  defp stop_jobs do
    WallyWest.JobSupervisor
    |> DynamicSupervisor.which_children()
    |> Enum.each(fn {_, pid, _, _} ->
      if is_pid(pid), do: DynamicSupervisor.terminate_child(WallyWest.JobSupervisor, pid)
    end)
  end

  defp wait(fun, attempts \\ 120) do
    cond do
      fun.() ->
        :ok

      attempts <= 0 ->
        flunk("condição não aconteceu dentro do prazo")

      true ->
        Process.sleep(25)
        wait(fun, attempts - 1)
    end
  end
end
