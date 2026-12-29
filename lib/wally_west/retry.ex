defmodule WallyWest.Retry do
  @moduledoc """
  Retry automático de step. Sem o campo `retry` o job falho fica parado.
  O retry manual `POST /jobs/:id/retry` continua independente desta política.
  """

  @blocked_errors [
    "SUPERSEDED_BY_NEWER_RUN",
    "GATE_REJECTED",
    "GATE_EXPIRED",
    "INTERRUPTED",
    "JOB_CRASHED"
  ]

  def backoff_ms(failed_attempt) when is_integer(failed_attempt) and failed_attempt >= 1 do
    min(Integer.pow(2, failed_attempt - 1), 4) * 1_000
  end

  def backoff_ms(_), do: 1_000

  def sleep(ms) when is_integer(ms) and ms >= 0 do
    case Application.get_env(:wally_west, :retry_backoff, :real) do
      :zero ->
        :ok

      fun when is_function(fun, 1) ->
        fun.(ms)
        :ok

      _ ->
        if ms > 0, do: Process.sleep(ms)
        :ok
    end
  end

  def maybe_retry(job_id, outcome \\ nil)

  def maybe_retry(job_id, outcome) when is_binary(job_id) do
    case WallyWest.Queue.get_job(job_id) do
      job when is_map(job) ->
        if eligible?(job, outcome) do
          sleep(backoff_ms(Map.get(job, :attempt, 1)))

          case WallyWest.retry_job(job.id) do
            {:ok, _retried} -> true
            _ -> false
          end
        else
          false
        end

      _ ->
        false
    end
  end

  def maybe_retry(_, _), do: false

  def eligible?(job, outcome \\ nil)

  def eligible?(job, outcome) when is_map(job) do
    with false <- Map.get(job, :superseded, false) == true,
         "failed" <- Map.get(job, :status),
         true <- retriable_error?(job),
         false <- run_superseded?(job),
         step when is_map(step) <- step_for(job),
         retry when is_map(retry) <- Map.get(step, :retry),
         max when is_integer(max) and max > 0 <- Map.get(retry, :max),
         on when is_list(on) and on != [] <- Map.get(retry, :on),
         attempt when is_integer(attempt) and attempt >= 1 <- Map.get(job, :attempt, 1),
         true <- attempt <= max,
         class when class in ["exit_code", "timeout"] <- failure_class(job, outcome),
         true <- class in on do
      true
    else
      _ -> false
    end
  end

  def eligible?(_, _), do: false

  defp retriable_error?(job) do
    Map.get(job, :error) not in @blocked_errors
  end

  defp failure_class(job, outcome) do
    cond do
      lease_expired?(job, outcome) -> "timeout"
      timeout?(job, outcome) -> "timeout"
      is_integer(exit_code(job, outcome)) -> "exit_code"
      true -> nil
    end
  end

  defp lease_expired?(job, outcome) do
    Map.get(job, :error) == "RUNNER_LEASE_EXPIRED" or
      (is_map(outcome) and Map.get(outcome, :error) == "RUNNER_LEASE_EXPIRED")
  end

  defp timeout?(job, outcome) do
    exit_code(job, outcome) == 124 and
      (timeout_line?(outcome_log(outcome)) or timeout_line?(Map.get(job, :log)))
  end

  defp exit_code(job, outcome) when is_map(outcome) do
    Map.get(outcome, :exit_code) || Map.get(job, :exit_code)
  end

  defp exit_code(job, _), do: Map.get(job, :exit_code)

  defp outcome_log(outcome) when is_map(outcome), do: Map.get(outcome, :log)
  defp outcome_log(_), do: nil

  defp timeout_line?(log) when is_binary(log) do
    log
    |> String.split("\n")
    |> Enum.any?(&timeout_marker?/1)
  end

  defp timeout_line?(_), do: false

  defp timeout_marker?(line) when is_binary(line) do
    trimmed = String.trim(line)
    trimmed == "timeout" or Regex.match?(~r/\A\d{2}:\d{2}:\d{2} timeout\z/, trimmed)
  end

  defp timeout_marker?(_), do: false

  defp step_for(job) do
    steps =
      case WallyWest.Queue.get_trigger(job.trigger_id) do
        %{steps: steps} when is_list(steps) and steps != [] ->
          steps

        _ ->
          case WallyWest.Queue.get_pipeline(job.pipeline_id) do
            %{steps: steps} when is_list(steps) -> steps
            _ -> []
          end
      end

    Enum.find(steps, &(&1.key == job.step_key))
  end

  defp run_superseded?(job) do
    case WallyWest.Queue.get_trigger(job.trigger_id) do
      %{concurrency_gate: "superseded"} -> true
      _ -> false
    end
  end
end
