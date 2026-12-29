defmodule WallyWest.CronG06Test do
  use ExUnit.Case, async: false

  setup do
    WallyWest.Queue.reset()
    :ok
  end

  test "expressao de dia util 02:00 BRT cai no proximo horario de parede" do
    schedule = %{"cron" => "0 2 * * 1-5", "timezone" => "America/Sao_Paulo"}

    monday_before =
      DateTime.from_naive!(~N[2026-12-21 04:30:00], "Etc/UTC")

    assert WallyWest.Cron.next_after(schedule, monday_before) ==
             DateTime.from_naive!(~N[2026-12-21 05:00:00], "Etc/UTC")

    friday_after =
      DateTime.from_naive!(~N[2026-12-25 06:00:00], "Etc/UTC")

    assert WallyWest.Cron.next_after(schedule, friday_after) ==
             DateTime.from_naive!(~N[2026-12-28 05:00:00], "Etc/UTC")

    assert {:ok, parsed} =
             WallyWest.Cron.parse_schedule(%{"cron" => "0 2 * * 1-5"})

    assert parsed.timezone == "America/Sao_Paulo"

    assert {:ok, _} = WallyWest.Cron.parse("*/15 0 1,3 1-5 1-5")
    assert {:ok, _} = WallyWest.Cron.parse("0 2 * * 1,3")
  end

  test "restart nao perde o proximo horario ja persistido no DETS" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "cron-dets",
               "schedule" => %{"cron" => "0 2 * * 1-5", "timezone" => "America/Sao_Paulo"},
               "steps" => [echo_step()]
             })

    assert pipeline.schedule.cron == "0 2 * * 1-5"
    assert pipeline.every_seconds == nil

    assert [rule] = rules_for(pipeline.id)
    saved = rule.next_fire_at
    assert match?(%DateTime{}, saved)
    assert DateTime.compare(saved, DateTime.utc_now()) == :gt

    WallyWest.Queue.wipe_memory()
    assert :ok = WallyWest.Queue.reload()

    reloaded = WallyWest.Queue.get_trigger(rule.id)
    assert reloaded.rule
    assert DateTime.compare(reloaded.next_fire_at, saved) == :eq
    assert reloaded.schedule.cron == "0 2 * * 1-5"
  end

  test "every_seconds antigo continua valido e registra a regra" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "legado-intervalo",
               "every_seconds" => 45,
               "steps" => [echo_step()]
             })

    assert pipeline.every_seconds == 45
    assert pipeline.schedule == nil
    assert [rule] = rules_for(pipeline.id)
    assert rule.every_seconds == 45
    assert DateTime.compare(rule.next_fire_at, DateTime.utc_now()) == :gt
  end

  test "cron invalido e recusado" do
    steps = [echo_step()]

    assert {:error, :invalid_schedule} =
             WallyWest.Contract.parse_pipeline(%{
               "name" => "cron-ruim",
               "schedule" => %{"cron" => "60 2 * * 1-5"},
               "steps" => steps
             })

    assert {:error, :invalid_schedule} =
             WallyWest.Contract.parse_pipeline(%{
               "name" => "cron-curto",
               "schedule" => %{"cron" => "0 2 * *"},
               "steps" => steps
             })

    case DateTime.now("America/New_York") do
      {:ok, _} ->
        assert {:ok, _} =
                 WallyWest.Contract.parse_pipeline(%{
                   "name" => "cron-fuso",
                   "schedule" => %{"cron" => "0 2 * * 1-5", "timezone" => "America/New_York"},
                   "steps" => steps
                 })

      _ ->
        assert {:error, :invalid_schedule} =
                 WallyWest.Contract.parse_pipeline(%{
                   "name" => "cron-fuso",
                   "schedule" => %{"cron" => "0 2 * * 1-5", "timezone" => "America/New_York"},
                   "steps" => steps
                 })
    end

    assert {:error, :invalid_schedule} =
             WallyWest.Contract.parse_pipeline(%{
               "name" => "cron-e-intervalo",
               "every_seconds" => 30,
               "schedule" => %{"cron" => "0 2 * * 1-5"},
               "steps" => steps
             })

    assert {:error, :invalid_schedule} = WallyWest.Cron.parse("0 2 * * 1-5 2026")
  end

  test "catch-up unico depois de atraso e OpenAPI documenta schedule" do
    assert {:ok, pipeline} =
             WallyWest.create_pipeline(%{
               "name" => "cron-catchup",
               "schedule" => %{"cron" => "0 2 * * 1-5"},
               "steps" => [echo_step()]
             })

    assert [rule] = rules_for(pipeline.id)
    WallyWest.Queue.force_due(rule.id)
    WallyWest.Dispatcher.fire_due()

    occurrences =
      WallyWest.list_triggers()
      |> Enum.filter(&(&1.pipeline_id == pipeline.id and not &1.rule))

    assert length(occurrences) == 1

    bumped = WallyWest.Queue.get_trigger(rule.id)
    assert DateTime.compare(bumped.next_fire_at, DateTime.utc_now()) == :gt

    WallyWest.Dispatcher.fire_due()

    again =
      WallyWest.list_triggers()
      |> Enum.filter(&(&1.pipeline_id == pipeline.id and not &1.rule))

    assert length(again) == 1

    spec = WallyWest.openapi_spec()
    schedule = get_in(spec, ["components", "schemas", "PipelineSchedule"])
    assert schedule["properties"]["cron"]
    assert schedule["properties"]["timezone"]["default"] == "America/Sao_Paulo"

    guide = File.read!("docs/03-guia-de-steps-e-dag/02-step-checkout-scm.md")
    assert guide =~ "0 2 * * 1-5"
    assert guide =~ "America/Sao_Paulo"
    assert guide =~ "UTC-3"
  end

  defp rules_for(pipeline_id) do
    WallyWest.list_triggers()
    |> Enum.filter(&(&1.pipeline_id == pipeline_id and &1.rule))
  end

  defp echo_step do
    %{
      "key" => "echo",
      "name" => "Echo",
      "commands" => ["echo ok"],
      "needs" => []
    }
  end
end
