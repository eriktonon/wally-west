defmodule WallyWest.LimitsG17Test do
  use ExUnit.Case, async: false

  @five_mib 5_242_880
  @one_mib 1_048_576

  setup do
    saved_timeout_app = Application.fetch_env(:wally_west, :max_step_timeout)
    saved_log_app = Application.fetch_env(:wally_west, :max_log_bytes)
    saved_timeout_env = System.get_env("WALLY_MAX_STEP_TIMEOUT")
    saved_log_env = System.get_env("WALLY_MAX_LOG_BYTES")

    Application.delete_env(:wally_west, :max_step_timeout)
    Application.delete_env(:wally_west, :max_log_bytes)
    System.delete_env("WALLY_MAX_STEP_TIMEOUT")
    System.delete_env("WALLY_MAX_LOG_BYTES")
    stop_jobs()
    WallyWest.Queue.reset()
    WallyWest.Capacity.reset()

    on_exit(fn ->
      restore_app(:max_step_timeout, saved_timeout_app)
      restore_app(:max_log_bytes, saved_log_app)
      restore_env("WALLY_MAX_STEP_TIMEOUT", saved_timeout_env)
      restore_env("WALLY_MAX_LOG_BYTES", saved_log_env)
      stop_jobs()
      WallyWest.Queue.reset()
      WallyWest.Capacity.reset()
    end)

    :ok
  end

  test "sem env o teto permanece 3600 e timeout 3601 e recusado" do
    assert WallyWest.Contract.max_step_timeout() == 3600

    assert {:ok, parsed} =
             WallyWest.Contract.parse_pipeline(pipeline_with_timeout(3600))

    assert hd(parsed.steps).timeout_seconds == 3600

    assert {:error, :invalid_timeout} =
             WallyWest.Contract.parse_pipeline(pipeline_with_timeout(3601))

    assert WallyWest.Contract.error_code(:invalid_timeout) == "INVALID_TIMEOUT"
  end

  test "WALLY_MAX_STEP_TIMEOUT=7200 aceita 7200 e recusa 7201" do
    System.put_env("WALLY_MAX_STEP_TIMEOUT", "7200")
    assert WallyWest.Contract.max_step_timeout() == 7200

    assert {:ok, parsed} =
             WallyWest.Contract.parse_pipeline(pipeline_with_timeout(7200))

    assert hd(parsed.steps).timeout_seconds == 7200

    assert {:error, :invalid_timeout} =
             WallyWest.Contract.parse_pipeline(pipeline_with_timeout(7201))
  end

  test "WALLY_MAX_STEP_TIMEOUT=90000 nao sobe o teto acima de 86400" do
    System.put_env("WALLY_MAX_STEP_TIMEOUT", "90000")
    assert WallyWest.Contract.max_step_timeout() == 3600

    assert {:error, :invalid_timeout} =
             WallyWest.Contract.parse_pipeline(pipeline_with_timeout(7200))

    assert {:error, :invalid_timeout} =
             WallyWest.Contract.parse_pipeline(pipeline_with_timeout(86_400))

    assert {:error, :invalid_timeout} =
             WallyWest.Contract.parse_pipeline(pipeline_with_timeout(86_401))
  end

  test "env invalido ou abaixo de 3600 mantem o teto 3600" do
    System.put_env("WALLY_MAX_STEP_TIMEOUT", "abc")
    assert WallyWest.Contract.max_step_timeout() == 3600

    System.put_env("WALLY_MAX_STEP_TIMEOUT", "1800")
    assert WallyWest.Contract.max_step_timeout() == 3600

    assert {:ok, _} = WallyWest.Contract.parse_pipeline(pipeline_with_timeout(3600))
  end

  test "WALLY_MAX_STEP_TIMEOUT=86400 aceita 86400 e recusa 86401" do
    System.put_env("WALLY_MAX_STEP_TIMEOUT", "86400")
    assert WallyWest.Contract.max_step_timeout() == 86_400

    assert {:ok, parsed} =
             WallyWest.Contract.parse_pipeline(pipeline_with_timeout(86_400))

    assert hd(parsed.steps).timeout_seconds == 86_400

    assert {:error, :invalid_timeout} =
             WallyWest.Contract.parse_pipeline(pipeline_with_timeout(86_401))
  end

  test "sem campo o log continua truncado em 1 MiB" do
    assert WallyWest.Queue.max_log_bytes() == @one_mib

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "log-default",
               "steps" => [
                 %{"key" => "cap", "name" => "Cap", "commands" => ["echo 1"], "needs" => []}
               ]
             })

    refute Map.has_key?(hd(pipeline.steps), :max_log_bytes)
    job = WallyWest.Queue.enqueue(pipeline, %{id: "log-default"}, hd(pipeline.steps))
    refute Map.has_key?(job, :max_log_bytes)

    oversized = String.duplicate("a", @one_mib + 64)
    updated = WallyWest.Queue.append_log(job.id, oversized)

    assert byte_size(updated.log) <= @one_mib
    assert String.ends_with?(updated.log, "\n[log truncado]")
  end

  test "com global e step em 5 MiB o log de 5 MiB e guardado inteiro" do
    Application.put_env(:wally_west, :max_log_bytes, @five_mib)

    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "log-5mib",
               "steps" => [
                 %{
                   "key" => "cap",
                   "name" => "Cap",
                   "commands" => ["echo 1"],
                   "needs" => [],
                   "max_log_bytes" => @five_mib
                 }
               ]
             })

    assert hd(pipeline.steps).max_log_bytes == @five_mib
    job = WallyWest.Queue.enqueue(pipeline, %{id: "log-5mib"}, hd(pipeline.steps))
    assert job.max_log_bytes == @five_mib

    payload = String.duplicate("b", @five_mib - 9)
    updated = WallyWest.Queue.append_log(job.id, payload)

    refute String.contains?(updated.log, "[log truncado]")
    assert byte_size(updated.log) == @five_mib
    assert String.ends_with?(updated.log, payload)
  end

  test "step pedindo log acima do global e recusado" do
    assert {:error, :invalid_max_log_bytes} =
             WallyWest.Contract.parse_pipeline(%{
               "name" => "log-acima",
               "steps" => [
                 %{
                   "key" => "cap",
                   "name" => "Cap",
                   "commands" => ["echo 1"],
                   "needs" => [],
                   "max_log_bytes" => @five_mib
                 }
               ]
             })

    assert WallyWest.Contract.error_code(:invalid_max_log_bytes) == "INVALID_MAX_LOG_BYTES"

    assert {:error, :invalid_max_log_bytes} =
             WallyWest.Contract.parse_pipeline(%{
               "name" => "log-curto",
               "steps" => [
                 %{
                   "key" => "cap",
                   "name" => "Cap",
                   "commands" => ["echo 1"],
                   "needs" => [],
                   "max_log_bytes" => 1023
                 }
               ]
             })
  end

  test "OpenAPI, env example e o guia documentam os tetos" do
    spec = WallyWest.openapi_spec()

    timeout =
      get_in(spec, ["components", "schemas", "PipelineStep", "properties", "timeout_seconds"])

    logs = get_in(spec, ["components", "schemas", "PipelineStep", "properties", "max_log_bytes"])

    assert timeout["minimum"] == 10
    assert timeout["maximum"] == 86_400
    assert timeout["description"] =~ "WALLY_MAX_STEP_TIMEOUT"
    assert logs["minimum"] == 1024
    assert logs["description"] =~ "WALLY_MAX_LOG_BYTES"

    env_example = File.read!(".env.example")
    assert env_example =~ "WALLY_MAX_STEP_TIMEOUT="
    assert env_example =~ "WALLY_MAX_LOG_BYTES="

    guide = File.read!("docs/03-guia-de-steps-e-dag/06-timeout-cancelamento-retry-e-logs.md")
    assert guide =~ "WALLY_MAX_STEP_TIMEOUT"
    assert guide =~ "max_log_bytes"
    assert guide =~ "5242880"
  end

  defp pipeline_with_timeout(seconds) do
    %{
      "name" => "timeout-#{seconds}",
      "steps" => [
        %{
          "key" => "build",
          "name" => "Build",
          "commands" => ["echo ok"],
          "needs" => [],
          "timeout_seconds" => seconds
        }
      ]
    }
  end

  defp restore_app(key, {:ok, value}), do: Application.put_env(:wally_west, key, value)
  defp restore_app(key, :error), do: Application.delete_env(:wally_west, key)

  defp restore_env(key, nil), do: System.delete_env(key)
  defp restore_env(key, value), do: System.put_env(key, value)

  defp stop_jobs do
    WallyWest.JobSupervisor
    |> DynamicSupervisor.which_children()
    |> Enum.each(fn {_, pid, _, _} ->
      if is_pid(pid), do: DynamicSupervisor.terminate_child(WallyWest.JobSupervisor, pid)
    end)
  end
end
