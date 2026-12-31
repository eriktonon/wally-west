defmodule WallyWest.DispatchTest do
  use ExUnit.Case, async: false

  setup do
    Application.delete_env(:wally_west, :sandbox_fun)
    stop_jobs()
    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()

    on_exit(fn ->
      Application.delete_env(:wally_west, :sandbox_fun)
      stop_jobs()
      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
    end)

    :ok
  end

  test "um job ativo por scheduler e o dependente espera o anterior" do
    parent = self()

    Application.put_env(:wally_west, :sandbox_fun, fn job ->
      send(parent, {:active, WallyWest.Capacity.inflight(), job.step_key})
      Process.sleep(80)
      {0, job.step_key}
    end)

    assert {:ok, pipeline} = WallyWest.create_pipeline(pipeline_attrs())
    assert {:ok, _trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

    assert_receive {:active, 1, "fmt"}, 1_000
    assert_receive {:active, 1, "build"}, 1_000
    refute_received {:active, 2, _}

    wait_until(fn ->
      jobs = WallyWest.list_jobs()
      length(jobs) == 2 and Enum.all?(jobs, &(&1.status == "succeeded"))
    end)
  end

  test "agenda não dispara no cadastro e dispara quando vence" do
    Application.put_env(:wally_west, :sandbox_fun, fn job -> {0, job.step_key} end)
    assert {:ok, pipeline} = WallyWest.create_pipeline(pipeline_attrs())

    assert {:ok, rule} =
             WallyWest.create_trigger(pipeline.id, %{"kind" => "schedule", "every_seconds" => 30})

    assert rule.rule
    assert WallyWest.list_jobs() == []

    WallyWest.Queue.force_due(rule.id)
    assert :ok = WallyWest.Dispatcher.fire_due()

    wait_until(fn ->
      WallyWest.list_jobs() |> Enum.any?(&(&1.step_key == "fmt" and &1.status == "succeeded"))
    end)
  end

  test "step sem código roda e o conector sem token fica open" do
    without_forge_env(fn ->
      Application.delete_env(:wally_west, :sandbox_fun)

      assert {:ok, pipeline} =
               WallyWest.create_pipeline(%{
                 "name" => "misto",
                 "steps" => [
                   %{
                     "key" => "echo",
                     "name" => "Echo",
                     "commands" => ["echo wally-free"],
                     "needs" => []
                   },
                   %{
                     "key" => "fetch",
                     "name" => "Fetch",
                     "commands" => ["echo SENTINEL_MUST_NOT_RUN"],
                     "needs" => [],
                     "source" => %{
                       "provider" => "gitlab",
                       "repo" => "acme/app",
                       "revision" => "abc123def456"
                     }
                   }
                 ]
               })

      assert {:ok, _trigger} = WallyWest.create_trigger(pipeline.id, %{"kind" => "manual"})

      wait_until(
        fn ->
          jobs = WallyWest.list_jobs()
          length(jobs) == 2 and Enum.all?(jobs, &(&1.status in ["succeeded", "failed"]))
        end,
        80
      )

      jobs = WallyWest.list_jobs()
      echo = Enum.find(jobs, &(&1.step_key == "echo"))
      fetch = Enum.find(jobs, &(&1.step_key == "fetch"))

      assert echo.status == "succeeded"
      assert echo.source_status == nil
      assert echo.log =~ "wally-free"

      assert fetch.status == "failed"
      assert fetch.source_status == "open"
      assert fetch.error == "CONNECTOR_NOT_CONFIGURED"
      refute fetch.log =~ "SENTINEL_MUST_NOT_RUN"
    end)
  end

  test "redis não entra na árvore de supervisão" do
    names = Supervisor.which_children(WallyWest.Supervisor) |> Enum.map(&elem(&1, 0))
    refute WallyWest.RedisQueue in names
    assert WallyWest.health().queue == "ets"
    assert WallyWest.health().redis == false
    assert WallyWest.Storage.driver() in [:dets, :postgres]
  end

  defp without_forge_env(fun) do
    keys = ~w(
      WALLY_GITLAB_URL
      WALLY_GITLAB_TOKEN
      WALLY_GITHUB_URL
      WALLY_GITHUB_TOKEN
      WALLY_AZUREDEVOPS_URL
      WALLY_AZUREDEVOPS_TOKEN
    )

    saved = Map.new(keys, &{&1, System.get_env(&1)})
    Enum.each(keys, &System.delete_env/1)

    try do
      fun.()
    after
      Enum.each(saved, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)
    end
  end

  test "o log do primeiro comando fica visível antes do step terminar" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "parcial",
               "steps" => [
                 %{
                   "key" => "both",
                   "name" => "Both",
                   "commands" => ["echo wally-a", "sleep 0.6", "echo wally-b"],
                   "needs" => []
                 }
               ]
             })

    job = WallyWest.Queue.enqueue(pipeline, %{id: "parcial-trigger"}, hd(pipeline.steps))
    spawn(fn -> WallyWest.Sandbox.run(job) end)

    wait_until(fn ->
      current = WallyWest.Queue.get_job(job.id)
      current.log =~ "wally-a" and not (current.log =~ "wally-b")
    end)

    wait_until(fn ->
      WallyWest.Queue.get_job(job.id).log =~ "wally-b"
    end)
  end

  defp pipeline_attrs do
    %{
      "name" => "demo",
      "steps" => [
        %{
          "key" => "fmt",
          "name" => "Fmt",
          "image" => "alpine:3.21",
          "commands" => ["echo fmt"],
          "needs" => []
        },
        %{
          "key" => "build",
          "name" => "Build",
          "image" => "alpine:3.21",
          "commands" => ["echo build"],
          "needs" => ["fmt"]
        }
      ]
    }
  end

  defp stop_jobs do
    WallyWest.JobSupervisor
    |> DynamicSupervisor.which_children()
    |> Enum.each(fn {_, pid, _, _} ->
      if is_pid(pid), do: DynamicSupervisor.terminate_child(WallyWest.JobSupervisor, pid)
    end)
  end

  defp wait_until(fun, attempts \\ 40) do
    cond do
      fun.() ->
        :ok

      attempts <= 0 ->
        flunk("condição não aconteceu")

      true ->
        Process.sleep(25)
        wait_until(fun, attempts - 1)
    end
  end
end
