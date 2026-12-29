defmodule WallyWest.PlatformTest do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  @opts WallyWest.Router.init([])

  setup do
    Application.delete_env(:wally_west, :sandbox_fun)
    stop_jobs()
    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()

    on_exit(fn ->
      System.delete_env("WALLY_SECRET_NPM_TOKEN")
      System.delete_env("WALLY_WEBHOOK_SECRET")
      stop_jobs()
    end)

    :ok
  end

  defp restore_oci_runtime(nil), do: Application.delete_env(:wally_west, :oci_runtime)
  defp restore_oci_runtime(value), do: Application.put_env(:wally_west, :oci_runtime, value)

  test "pipeline e log sobrevivem ao apagão da memória" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "sobrevive",
               "steps" => [
                 %{"key" => "echo", "name" => "Echo", "commands" => ["echo oi"], "needs" => []}
               ]
             })

    WallyWest.Queue.wipe_memory()
    assert WallyWest.list_pipelines() == []

    WallyWest.Queue.reload()

    assert Enum.any?(
             WallyWest.list_pipelines(),
             &(&1.id == pipeline.id and &1.name == "sobrevive")
           )
  end

  test "continue-on-error deixa o step seguinte rodar" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "segue",
               "steps" => [
                 %{
                   "key" => "boom",
                   "name" => "Boom",
                   "commands" => ["echo boom", "exit 1"],
                   "needs" => [],
                   "continue_on_error" => true
                 },
                 %{
                   "key" => "after",
                   "name" => "After",
                   "commands" => ["echo after-ok"],
                   "needs" => ["boom"]
                 }
               ]
             })

    assert {:ok, _} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait(fn ->
      jobs = WallyWest.list_jobs()
      boom = Enum.find(jobs, &(&1.step_key == "boom"))
      after_job = Enum.find(jobs, &(&1.step_key == "after"))
      boom && boom.status == "failed" && after_job && after_job.status == "succeeded"
    end)
  end

  test "if failure só roda quando o anterior falha" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "recupera",
               "steps" => [
                 %{"key" => "boom", "name" => "Boom", "commands" => ["exit 1"], "needs" => []},
                 %{
                   "key" => "recover",
                   "name" => "Recover",
                   "commands" => ["echo recovered"],
                   "needs" => ["boom"],
                   "if" => "failure"
                 }
               ]
             })

    assert {:ok, _} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait(fn ->
      jobs = WallyWest.list_jobs()
      recover = Enum.find(jobs, &(&1.step_key == "recover"))
      recover && recover.status == "succeeded" && recover.log =~ "recovered"
    end)
  end

  test "cancelamento impede o comando seguinte" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "cancela",
               "steps" => [
                 %{
                   "key" => "slow",
                   "name" => "Slow",
                   "commands" => ["echo wally-a", "sleep 0.5", "echo wally-b"],
                   "needs" => []
                 }
               ]
             })

    assert {:ok, _} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait(fn ->
      job = Enum.find(WallyWest.list_jobs(), &(&1.step_key == "slow"))
      job && job.log =~ "wally-a"
    end)

    job = Enum.find(WallyWest.list_jobs(), &(&1.step_key == "slow"))
    assert {:ok, _} = WallyWest.cancel_job(job.id)

    wait(fn ->
      current = WallyWest.get_job(job.id)
      current.status == "cancelled" and not (current.log =~ "wally-b")
    end)
  end

  test "cancelamento de waiting_approval encerra o gate e a run" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "cancela-gate",
               "steps" => [
                 %{"key" => "gate", "name" => "Gate", "approval" => true, "needs" => []},
                 %{
                   "key" => "ship",
                   "name" => "Ship",
                   "commands" => ["echo shipped"],
                   "needs" => ["gate"]
                 }
               ]
             })

    assert {:ok, trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait(fn ->
      job = Enum.find(WallyWest.list_jobs(), &(&1.step_key == "gate"))
      job && job.status == "waiting_approval"
    end)

    gate = Enum.find(WallyWest.list_jobs(), &(&1.step_key == "gate"))
    assert {:ok, cancelled} = WallyWest.cancel_job(gate.id)
    assert cancelled.status == "cancelled"
    refute Enum.any?(WallyWest.list_jobs(), &(&1.step_key == "ship"))

    run = Enum.find(WallyWest.list_runs(), &(&1.id == trigger.id))
    assert run.status == "cancelled"
  end

  test "cancel_run interrompe jobs queued running e waiting_approval" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "cancela-run",
               "steps" => [
                 %{"key" => "gate", "name" => "Gate", "approval" => true, "needs" => []}
               ]
             })

    assert {:ok, trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait(fn ->
      job = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == trigger.id))
      job && job.status == "waiting_approval"
    end)

    assert {:ok, run} = WallyWest.cancel_run(trigger.id)
    assert run.status == "cancelled"
    gate = Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == trigger.id))
    assert gate.status == "cancelled"
    assert {:error, :not_cancellable} = WallyWest.cancel_run(trigger.id)
  end

  test "image sem runtime OCI não executa o comando no host" do
    previous = Application.get_env(:wally_west, :oci_runtime)
    Application.put_env(:wally_west, :oci_runtime, :none)

    try do
      result =
        WallyWest.Sandbox.run(%{
          commands: ["echo SENTINEL_MUST_NOT_RUN"],
          image: "alpine:3.21",
          timeout_seconds: 10,
          source: nil
        })

      assert result.error == "IMAGE_RUNTIME_UNAVAILABLE"
      refute result.log =~ "SENTINEL_MUST_NOT_RUN"
    after
      restore_oci_runtime(previous)
    end
  end

  test "image alpine:3.21 executa echo oci-ok dentro do container" do
    runtime = WallyWest.Sandbox.oci_runtime()

    if is_nil(runtime) do
      IO.puts("skip oci: podman/docker ausente neste ambiente de teste")
    else
      result =
        WallyWest.Sandbox.run(%{
          commands: ["echo oci-ok"],
          image: "alpine:3.21",
          timeout_seconds: 60,
          source: nil
        })

      assert result.status == "succeeded"
      assert result.log =~ "oci-ok"
      refute result.error == "IMAGE_RUNTIME_UNAVAILABLE"
    end
  end

  test "GET /metrics expõe jobs, fila e slots sem segredo" do
    conn = conn(:get, "/metrics") |> WallyWest.Router.call(@opts)
    assert conn.status == 200
    assert conn.resp_body =~ "wally_up 1"
    assert conn.resp_body =~ "wally_jobs{status=\"queued\"}"
    assert conn.resp_body =~ "wally_queue_depth"
    assert conn.resp_body =~ "wally_scheduler_slots"
    refute conn.resp_body =~ "WALLY_MASTER_KEY"
    refute conn.resp_body =~ "Bearer"
  end

  test "artefato do step fica disponível para o seguinte" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "artefato",
               "steps" => [
                 %{
                   "key" => "write",
                   "name" => "Write",
                   "commands" => ["printf hi > note.txt"],
                   "paths" => ["note.txt"],
                   "needs" => []
                 },
                 %{
                   "key" => "read",
                   "name" => "Read",
                   "commands" => ["cat \"$WALLY_ARTIFACTS/write/note.txt\""],
                   "needs" => ["write"]
                 }
               ]
             })

    assert {:ok, _} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait(fn ->
      read = Enum.find(WallyWest.list_jobs(), &(&1.step_key == "read"))
      read && read.status == "succeeded" && read.log =~ "hi"
    end)
  end

  test "segredo entra no comando e sai redatado do log" do
    System.put_env("WALLY_SECRET_NPM_TOKEN", "s3cret-value")

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "segredo",
               "steps" => [
                 %{
                   "key" => "show",
                   "name" => "Show",
                   "commands" => ["echo ${NPM_TOKEN}"],
                   "needs" => []
                 }
               ]
             })

    job = WallyWest.Queue.enqueue(pipeline, %{id: "secret-trigger"}, hd(pipeline.steps))
    result = WallyWest.Sandbox.run(job)

    assert result.status == "succeeded"
    refute result.log =~ "s3cret-value"
    assert result.log =~ "[redacted]"
  end

  test "webhook ignora branch fora do filtro e dispara a permitida" do
    System.put_env("WALLY_WEBHOOK_SECRET", "platform-hook-secret")

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "hooks",
               "branches" => ["main"],
               "steps" => [
                 %{"key" => "echo", "name" => "Echo", "commands" => ["echo hook"], "needs" => []}
               ]
             })

    ignored =
      conn(
        :post,
        "/api/v1/webhooks/github?pipeline_id=#{pipeline.id}",
        Jason.encode!(%{
          "ref" => "refs/heads/other",
          "after" => "aaa",
          "repository" => %{"full_name" => "acme/app"}
        })
      )
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-wally-token", "platform-hook-secret")
      |> WallyWest.Router.call(@opts)

    assert ignored.status == 202
    assert Jason.decode!(ignored.resp_body)["reason"] == "BRANCH_FILTER"

    accepted =
      conn(
        :post,
        "/api/v1/webhooks/github?pipeline_id=#{pipeline.id}",
        Jason.encode!(%{
          "ref" => "refs/heads/main",
          "after" => "bbb",
          "repository" => %{"full_name" => "acme/app"}
        })
      )
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-wally-token", "platform-hook-secret")
      |> WallyWest.Router.call(@opts)

    assert accepted.status == 201
    assert Jason.decode!(accepted.resp_body)["kind"] == "webhook"
  end

  test "aprovação segura o grafo até o clique" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "gate",
               "steps" => [
                 %{"key" => "approve", "name" => "Approve", "approval" => true, "needs" => []},
                 %{
                   "key" => "ship",
                   "name" => "Ship",
                   "commands" => ["echo shipped"],
                   "needs" => ["approve"]
                 }
               ]
             })

    assert {:ok, _} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})
    approve = Enum.find(WallyWest.list_jobs(), &(&1.step_key == "approve"))
    assert approve.status == "waiting_approval"
    refute Enum.any?(WallyWest.list_jobs(), &(&1.step_key == "ship"))

    assert {:ok, _} = WallyWest.approve_job(approve.id)

    wait(fn ->
      ship = Enum.find(WallyWest.list_jobs(), &(&1.step_key == "ship"))
      ship && ship.status == "succeeded" && ship.log =~ "shipped"
    end)
  end

  test "retry cria outro job no step que falhou" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "de novo",
               "steps" => [
                 %{"key" => "boom", "name" => "Boom", "commands" => ["exit 1"], "needs" => []}
               ]
             })

    assert {:ok, _} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    wait(fn ->
      job = Enum.find(WallyWest.list_jobs(), &(&1.step_key == "boom"))
      job && job.status == "failed"
    end)

    failed = Enum.find(WallyWest.list_jobs(), &(&1.step_key == "boom"))
    assert {:ok, retried} = WallyWest.retry_job(failed.id)
    assert retried.id != failed.id
    assert retried.attempt == failed.attempt + 1
    assert WallyWest.get_job(failed.id).superseded
    assert {:error, :not_retriable} = WallyWest.retry_job(failed.id)
  end

  test "restart interrompe job running e a agenda continua no relógio de parede" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "queda",
               "steps" => [
                 %{"key" => "echo", "name" => "Echo", "commands" => ["echo oi"], "needs" => []}
               ]
             })

    job = WallyWest.Queue.enqueue(pipeline, %{id: "boot-trigger"}, hd(pipeline.steps))
    assert {:ok, claimed} = WallyWest.Queue.claim_next()
    assert claimed.id == job.id
    assert claimed.status == "running"

    WallyWest.Queue.wipe_memory()
    WallyWest.Queue.reload()

    recovered = WallyWest.get_job(job.id)
    assert recovered.status == "failed"
    assert recovered.error == "INTERRUPTED"
    assert recovered.log =~ "interrompido"

    assert {:ok, rule} =
             WallyWest.create_trigger(pipeline.id, %{"kind" => "schedule", "every_seconds" => 30})

    assert DateTime.compare(rule.next_fire_at, DateTime.utc_now()) == :gt
    assert :ok = WallyWest.Dispatcher.fire_due()

    refute Enum.any?(
             WallyWest.list_jobs(),
             &(&1.trigger_id != "boot-trigger" and &1.step_key == "echo")
           )
  end

  test "webhook sem o token configurado responde 401" do
    System.put_env("WALLY_WEBHOOK_SECRET", "segredo-hook")

    on_exit(fn -> System.delete_env("WALLY_WEBHOOK_SECRET") end)

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "token",
               "steps" => [
                 %{"key" => "echo", "name" => "Echo", "commands" => ["echo hook"], "needs" => []}
               ]
             })

    denied =
      conn(
        :post,
        "/api/v1/webhooks/github?pipeline_id=#{pipeline.id}",
        Jason.encode!(%{
          "ref" => "refs/heads/main",
          "after" => "abc",
          "repository" => %{"full_name" => "acme/app"}
        })
      )
      |> put_req_header("content-type", "application/json")
      |> WallyWest.Router.call(@opts)

    assert denied.status == 401

    accepted =
      conn(
        :post,
        "/api/v1/webhooks/github?pipeline_id=#{pipeline.id}",
        Jason.encode!(%{
          "ref" => "refs/heads/main",
          "after" => "abc",
          "repository" => %{"full_name" => "acme/app"}
        })
      )
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-wally-token", "segredo-hook")
      |> WallyWest.Router.call(@opts)

    assert accepted.status == 201
  end

  test "append_log preserva a linha antiga e a duração não é inventada" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "log-hora",
               "steps" => [
                 %{"key" => "aprova", "name" => "Aprova", "approval" => true, "needs" => []}
               ]
             })

    job = WallyWest.Queue.enqueue(pipeline, %{id: "log-hora"}, hd(pipeline.steps))
    assert job.status == "waiting_approval"
    assert WallyWest.Queue.duration_ms(job) == nil

    stamped = WallyWest.Queue.append_log(job.id, "01:02:03 wally-a")
    assert stamped.log =~ "wally-a"
    assert stamped.log =~ "01:02:03 wally-a"
    refute stamped.log =~ ~r/\d{2}:\d{2}:\d{2} 01:02:03/

    continued = WallyWest.Queue.append_log(job.id, "wally-a\nwally-b")
    assert continued.log =~ "wally-a"
    assert continued.log =~ "wally-b"
    assert continued.log =~ "01:02:03 wally-a"
    refute continued.log =~ ~r/\d{2}:\d{2}:\d{2} 01:02:03/

    plain = WallyWest.Queue.append_log(job.id, "linha-antiga")
    assert plain.log =~ "linha-antiga"
    assert plain.log =~ ~r/^\d{2}:\d{2}:\d{2} linha-antiga/

    finished =
      WallyWest.Queue.finish(job.id, %{
        status: "succeeded",
        exit_code: 0,
        log: "linha-antiga\nwally-b"
      })

    assert finished.log =~ "linha-antiga"
    assert finished.log =~ "wally-b"
    assert finished.started_at == nil
    assert WallyWest.Queue.duration_ms(finished) == nil

    start = ~U[2026-12-18 12:00:00Z]
    stop = ~U[2026-12-18 12:00:07Z]
    assert WallyWest.Queue.duration_ms(%{started_at: start, finished_at: stop}) == 7000
    assert WallyWest.Queue.duration_ms(%{started_at: start, finished_at: nil}) == nil
    assert WallyWest.Queue.duration_ms(%{started_at: nil, finished_at: stop}) == nil
  end

  test "execução real emite telemetria [step], [cmd], [artefato], [fim] com redação e enriquece runs" do
    System.put_env("WALLY_SECRET_NPM_TOKEN", "s3cret-telemetria-99")
    System.put_env("WALLY_WEBHOOK_SECRET", "telemetria-hook-secret")

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "telemetria",
               "branches" => ["main"],
               "steps" => [
                 %{
                   "key" => "pack",
                   "name" => "Pack",
                   "timeout_seconds" => 30,
                   "commands" => [
                     "printf 'ok' > dist.txt",
                     "echo token=${NPM_TOKEN}"
                   ],
                   "paths" => ["dist.txt", "ausente.txt"],
                   "needs" => []
                 },
                 %{
                   "key" => "falha",
                   "name" => "Falha",
                   "timeout_seconds" => 20,
                   "commands" => ["exit 7"],
                   "needs" => ["pack"],
                   "continue_on_error" => true
                 }
               ]
             })

    accepted =
      conn(
        :post,
        "/api/v1/webhooks/github?pipeline_id=#{pipeline.id}",
        Jason.encode!(%{
          "ref" => "refs/heads/main",
          "after" => "9f8e7d6c5b4a",
          "repository" => %{"full_name" => "acme/telemetry"}
        })
      )
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-wally-token", "telemetria-hook-secret")
      |> WallyWest.Router.call(@opts)

    assert accepted.status == 201
    trigger_id = Jason.decode!(accepted.resp_body)["id"]

    wait(fn ->
      jobs = WallyWest.list_jobs()
      pack = Enum.find(jobs, &(&1.step_key == "pack"))
      falha = Enum.find(jobs, &(&1.step_key == "falha"))
      pack && pack.status == "succeeded" && falha && falha.status == "failed"
    end)

    pack_job = Enum.find(WallyWest.list_jobs(), &(&1.step_key == "pack"))
    assert pack_job.log =~ "[step] runtime=sh timeout=30s cmds=2"
    assert pack_job.log =~ "[cmd 1/2] $ printf 'ok' > dist.txt"
    assert pack_job.log =~ "[cmd 2/2] $ echo token=${NPM_TOKEN}"
    assert pack_job.log =~ "token=[redacted]"
    refute pack_job.log =~ "s3cret-telemetria-99"
    assert pack_job.log =~ "[artefato] dist.txt arquivado (2 B)"
    assert pack_job.log =~ "[artefato] ausente.txt nao encontrado"
    assert pack_job.log =~ ~r/\[fim\] status=succeeded exit_code=0 duracao=\d+ms/

    falha_job = Enum.find(WallyWest.list_jobs(), &(&1.step_key == "falha"))
    assert falha_job.log =~ "[step] runtime=sh timeout=20s cmds=1"
    assert falha_job.log =~ "[cmd 1/1] $ exit 7"
    assert falha_job.log =~ ~r/\[erro\] comando 1\/1 falhou com exit_code=7 \(\d+ms\)/
    assert falha_job.log =~ ~r/\[fim\] status=failed exit_code=7 duracao=\d+ms/

    scm_result =
      WallyWest.Sandbox.run(
        %{
          commands: ["echo cloned-ok"],
          timeout_seconds: 15,
          source: %{provider: "github", repo: "acme/telemetry", revision: "9f8e7d6c5b4a"}
        },
        env: %{"WALLY_GITHUB_TOKEN" => "ghp-token-telemetria"},
        runner: fn plan ->
          File.mkdir_p!(plan.workdir)
          :ok
        end
      )

    assert scm_result.status == "succeeded"
    assert scm_result.source_status == "cloned"

    assert scm_result.log =~
             ~r/\[scm\] checkout github acme\/telemetry@9f8e7d6c5b4a -> cloned \(\d+ms\)/

    assert scm_result.log =~ "[step] runtime=sh timeout=15s cmds=1"
    assert scm_result.log =~ "[cmd 1/1] $ echo cloned-ok"
    refute scm_result.log =~ "ghp-token-telemetria"

    run = Enum.find(WallyWest.list_runs(), &(&1.id == trigger_id))
    assert run.provider == "github"
    assert run.repo == "acme/telemetry"
    assert run.revision == "9f8e7d6c5b4a"
    assert run.status == "succeeded"

    pack_step = Enum.find(run.steps, &(&1.key == "pack"))
    assert pack_step.commands == ["printf 'ok' > dist.txt", "echo token=${NPM_TOKEN}"]
    assert pack_step.image == nil
    assert pack_step.timeout_seconds == 30
    assert pack_step.paths == ["dist.txt", "ausente.txt"]
    assert pack_step.approval == false
    assert pack_step.source == nil
    assert pack_step.exit_code == 0
    assert pack_step.attempt == 1
    assert pack_step.error == nil
    assert pack_step.source_status == nil

    falha_step = Enum.find(run.steps, &(&1.key == "falha"))
    assert falha_step.exit_code == 7
    assert falha_step.status == "failed"
  end

  defp stop_jobs do
    WallyWest.JobSupervisor
    |> DynamicSupervisor.which_children()
    |> Enum.each(fn {_, pid, _, _} ->
      if is_pid(pid), do: DynamicSupervisor.terminate_child(WallyWest.JobSupervisor, pid)
    end)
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
end
