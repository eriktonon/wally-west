defmodule WallyWest.RunTest do
  use ExUnit.Case, async: false

  setup do
    WallyWest.Queue.reset()
    :ok
  end

  test "estado derivado do disparo" do
    pipeline = %{
      steps: [
        %{key: "a", continue_on_error: false, needs: [], if: "success"},
        %{key: "b", continue_on_error: false, needs: ["a"], if: "success"}
      ]
    }

    assert WallyWest.derive_run_status(pipeline, [
             %{step_key: "a", status: "running", superseded: false}
           ]) == "running"

    assert WallyWest.derive_run_status(pipeline, [
             %{step_key: "a", status: "failed", superseded: false},
             %{step_key: "b", status: "running", superseded: false}
           ]) == "running"

    assert WallyWest.derive_run_status(pipeline, [
             %{step_key: "a", status: "waiting_approval", superseded: false}
           ]) == "waiting_approval"

    assert WallyWest.derive_run_status(pipeline, [
             %{step_key: "a", status: "failed", superseded: false}
           ]) == "failed"

    assert WallyWest.derive_run_status(pipeline, [
             %{step_key: "a", status: "failed", superseded: false},
             %{step_key: "b", status: "queued", superseded: false}
           ]) == "failed"

    assert WallyWest.derive_run_status(pipeline, [
             %{step_key: "a", status: "queued", superseded: false}
           ]) == "queued"

    assert WallyWest.derive_run_status(pipeline, [
             %{step_key: "a", status: "succeeded", superseded: false},
             %{step_key: "b", status: "succeeded", superseded: false}
           ]) == "succeeded"

    assert WallyWest.derive_run_status(pipeline, [
             %{step_key: "a", status: "failed", superseded: true},
             %{step_key: "a", status: "queued", superseded: false}
           ]) == "queued"

    assert WallyWest.derive_run_status(pipeline, [
             %{step_key: "a", status: "cancelled", superseded: false}
           ]) == "cancelled"

    continued = %{
      steps: [
        %{key: "a", continue_on_error: true, needs: [], if: "success"},
        %{key: "b", continue_on_error: false, needs: ["a"], if: "success"}
      ]
    }

    assert WallyWest.derive_run_status(continued, [
             %{step_key: "a", status: "failed", superseded: false},
             %{step_key: "b", status: "succeeded", superseded: false}
           ]) == "succeeded"

    recovery = %{
      steps: [
        %{key: "a", continue_on_error: false, needs: [], if: "success"},
        %{key: "b", continue_on_error: false, needs: ["a"], if: "failure"}
      ]
    }

    assert WallyWest.derive_run_status(recovery, [
             %{step_key: "a", status: "succeeded", superseded: false}
           ]) == "succeeded"
  end

  test "a lista agrupa por trigger e publica o estado" do
    assert {:ok, gate} =
             WallyWest.create_pipeline(%{
               "name" => "gate-run",
               "steps" => [
                 %{"key" => "aprova", "name" => "Aprova", "approval" => true, "needs" => []}
               ]
             })

    waiting =
      WallyWest.Queue.insert_trigger(gate.id, %{
        kind: "manual",
        provider: nil,
        every_seconds: nil,
        repo: nil,
        revision: nil
      })

    job = WallyWest.Queue.enqueue(gate, waiting, hd(gate.steps))
    assert job.status == "waiting_approval"

    assert {:ok, done} =
             WallyWest.create_pipeline(%{
               "name" => "dois",
               "steps" => [
                 %{"key" => "a", "name" => "A", "commands" => ["echo a"], "needs" => []},
                 %{"key" => "b", "name" => "B", "commands" => ["echo b"], "needs" => ["a"]}
               ]
             })

    triggers =
      Enum.map(1..2, fn _ ->
        WallyWest.Queue.insert_trigger(done.id, %{
          kind: "manual",
          provider: nil,
          every_seconds: nil,
          repo: nil,
          revision: nil
        })
      end)

    for trigger <- triggers, step <- done.steps do
      queued = WallyWest.Queue.enqueue(done, trigger, step)

      assert %{status: "succeeded"} =
               WallyWest.Queue.finish(queued.id, %{
                 status: "succeeded",
                 exit_code: 0,
                 log: step.key
               })
    end

    runs = WallyWest.list_runs()
    gate_run = Enum.find(runs, &(&1.id == waiting.id))
    assert gate_run.status == "waiting_approval"
    assert Enum.map(gate_run.steps, & &1.key) == ["aprova"]

    done_runs = Enum.filter(runs, &(&1.pipeline_id == done.id))
    assert length(done_runs) == 2
    assert Enum.all?(done_runs, &(&1.status == "succeeded"))
  end

  test "PUT troca o documento, preserva o job e o grafo do disparo" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "antes",
               "steps" => [
                 %{"key" => "aprova", "name" => "Aprova", "approval" => true, "needs" => []}
               ]
             })

    kept_job = WallyWest.Queue.enqueue(pipeline, %{id: "mantem"}, hd(pipeline.steps))
    assert kept_job.status == "waiting_approval"

    assert {:ok, trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})
    assert Enum.map(trigger.steps, & &1.key) == ["aprova"]

    assert {:ok, updated} =
             WallyWest.update_pipeline(pipeline.id, %{
               "name" => "depois",
               "steps" => [
                 %{"key" => "novo", "name" => "Novo", "commands" => ["echo novo"], "needs" => []}
               ]
             })

    assert updated.id == pipeline.id
    assert updated.name == "depois"
    assert Enum.map(updated.steps, & &1.key) == ["novo"]

    kept = WallyWest.get_job(kept_job.id)
    assert kept.step_key == "aprova"
    assert kept.status == "waiting_approval"
    assert kept.log == ""

    frozen = Enum.find(WallyWest.list_triggers(), &(&1.id == trigger.id))
    assert Enum.map(frozen.steps, & &1.key) == ["aprova"]

    old_run = Enum.find(WallyWest.list_runs(), &(&1.id == trigger.id))
    assert Enum.map(old_run.steps, & &1.key) == ["aprova"]

    assert {:ok, second} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})
    assert Enum.map(second.steps, & &1.key) == ["novo"]
    assert Enum.find(WallyWest.list_jobs(), &(&1.trigger_id == second.id)).step_key == "novo"
  end

  test "every_seconds registra uma agenda e o PUT substitui a mesma regra" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "relogio",
               "every_seconds" => 45,
               "steps" => [
                 %{"key" => "echo", "name" => "Echo", "commands" => ["echo oi"], "needs" => []}
               ]
             })

    assert pipeline.every_seconds == 45

    rules = fn ->
      Enum.filter(WallyWest.list_triggers(), &(&1.pipeline_id == pipeline.id and &1.rule))
    end

    assert [rule] = rules.()
    assert rule.every_seconds == 45
    assert DateTime.compare(rule.next_fire_at, DateTime.utc_now()) == :gt
    assert WallyWest.list_jobs() == []
    assert WallyWest.list_runs() == []

    assert {:ok, _} =
             WallyWest.update_pipeline(pipeline.id, %{
               "name" => "relogio",
               "every_seconds" => 90,
               "steps" => [
                 %{"key" => "echo", "name" => "Echo", "commands" => ["echo oi"], "needs" => []}
               ]
             })

    assert [same] = rules.()
    assert same.id == rule.id
    assert same.every_seconds == 90

    assert {:ok, cleared} =
             WallyWest.update_pipeline(pipeline.id, %{
               "name" => "relogio",
               "steps" => [
                 %{"key" => "echo", "name" => "Echo", "commands" => ["echo oi"], "needs" => []}
               ]
             })

    assert is_nil(cleared.every_seconds)
    assert rules.() == []
  end
end
