defmodule WallyWest.Notifications do
  @moduledoc """
  Entrega outbound assíncrona e verificável de notificações operacionais
  (`webhook`, `discord`, `slack`) com URL e segredo HMAC-SHA256 cifrados em AES-256-GCM
  no cofre `WallyWest.Integrations` e validação estrita Anti-SSRF.
  """

  @supported_events ~w(job.failed job.waiting_approval job.succeeded)
  @http_timeout_ms 5_000
  @connect_timeout_ms 3_000

  @discord_color_failed 15_158_332
  @discord_color_waiting 15_844_367
  @discord_color_succeeded 3_066_993

  def configured? do
    WallyWest.Integrations.notification_configured?()
  end

  def get_config do
    WallyWest.Integrations.get_notification_meta()
  end

  def put_config(attrs) do
    WallyWest.Integrations.put_notification(attrs)
  end

  def delete_config do
    WallyWest.Integrations.delete_notification()
  end

  def test_delivery do
    case WallyWest.Integrations.resolve_notification_config() do
      :unconfigured ->
        {:error, :notifications_not_configured}

      {:ok, cfg} ->
        now = DateTime.utc_now()

        synthetic_job = %{
          id: "test-" <> WallyWest.Ids.new(),
          pipeline_id: "test-pipeline",
          trigger_id: "test-trigger",
          step_key: "connectivity-probe",
          status: "succeeded",
          exit_code: 0,
          error: nil,
          started_at: now,
          finished_at: now
        }

        case deliver_sync(cfg, "notification.test", synthetic_job, "Notification Smoke Test") do
          {:ok, status_code} ->
            {:ok, %{"ok" => true, "status_code" => status_code}}

          {:error, error_code} ->
            {:delivery_failed, %{"ok" => false, "error" => error_code}}
        end
    end
  end

  def notify_job_async(event, job, pipeline_name \\ nil)

  def notify_job_async(event, job, pipeline_name)
      when event in @supported_events and is_map(job) do
    _ =
      Task.start(fn ->
        maybe_deliver(event, job, pipeline_name)
      end)

    :ok
  end

  def notify_job_async(_event, _job, _pipeline_name), do: :ok

  def hmac_sha256_hex(secret, body) when is_binary(secret) and is_binary(body) do
    :crypto.mac(:hmac, :sha256, secret, body)
    |> Base.encode16(case: :lower)
  end

  def build_payload(kind, event, job, pipeline_name \\ nil, now \\ DateTime.utc_now()) do
    resolved_name = resolve_pipeline_name(job, pipeline_name)
    duration_ms = compute_duration_ms(job)
    iso_now = DateTime.to_iso8601(now)

    case kind do
      "discord" ->
        %{
          "embeds" => [
            %{
              "title" => "[Wally West] #{event}",
              "description" =>
                "Pipeline **#{resolved_name}** — step `#{Map.get(job, :step_key)}` (`#{Map.get(job, :status)}`)",
              "color" => discord_color(event),
              "timestamp" => iso_now,
              "fields" => [
                %{
                  "name" => "Pipeline",
                  "value" => to_string(resolved_name || "-"),
                  "inline" => true
                },
                %{
                  "name" => "Step",
                  "value" => to_string(Map.get(job, :step_key) || "-"),
                  "inline" => true
                },
                %{
                  "name" => "Status",
                  "value" => to_string(Map.get(job, :status) || "-"),
                  "inline" => true
                },
                %{
                  "name" => "Job ID",
                  "value" => to_string(Map.get(job, :id) || "-"),
                  "inline" => false
                }
              ]
            }
          ]
        }

      "slack" ->
        %{
          "text" =>
            "[Wally West] #{event} — pipeline=#{resolved_name} step=#{Map.get(job, :step_key)} status=#{Map.get(job, :status)} job_id=#{Map.get(job, :id)}"
        }

      _webhook ->
        %{
          "event" => event,
          "service" => "wally-west",
          "version" => WallyWest.version(),
          "timestamp" => iso_now,
          "job" => %{
            "id" => Map.get(job, :id),
            "pipeline_id" => Map.get(job, :pipeline_id),
            "pipeline_name" => resolved_name,
            "trigger_id" => Map.get(job, :trigger_id),
            "step_key" => Map.get(job, :step_key),
            "status" => Map.get(job, :status),
            "exit_code" => Map.get(job, :exit_code),
            "error" => Map.get(job, :error),
            "duration_ms" => duration_ms
          }
        }
    end
  end

  defp maybe_deliver(event, job, pipeline_name) do
    case WallyWest.Integrations.resolve_notification_config() do
      {:ok, %{enabled: true, events: events} = cfg} ->
        if is_list(events) and event in events do
          _ = deliver_sync(cfg, event, job, pipeline_name)
        end

        :ok

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  defp deliver_sync(cfg, event, job, pipeline_name) do
    case WallyWest.Integrations.validate_notification_url(cfg.url) do
      {:ok, clean_url} ->
        payload = build_payload(cfg.kind, event, job, pipeline_name)
        json_body = Jason.encode!(payload)
        headers = build_headers(event, cfg.secret, json_body)

        http_opts = [
          timeout: @http_timeout_ms,
          connect_timeout: @connect_timeout_ms,
          autoredirect: false
        ]

        req = {String.to_charlist(clean_url), headers, ~c"application/json", json_body}

        case :httpc.request(:post, req, http_opts, body_format: :binary) do
          {:ok, {{_http_ver, code, _reason}, _resp_headers, _resp_body}}
          when code >= 200 and code <= 299 ->
            WallyWest.Metrics.inc_notification(:ok)
            {:ok, code}

          {:ok, {{_http_ver, code, _reason}, _resp_headers, _resp_body}} ->
            WallyWest.Metrics.inc_notification(:error)
            {:error, "HTTP_#{code}"}

          {:error, _reason} ->
            WallyWest.Metrics.inc_notification(:error)
            {:error, "NOTIFICATION_DELIVERY_FAILED"}
        end

      {:error, reason} ->
        WallyWest.Metrics.inc_notification(:error)
        {:error, WallyWest.Contract.error_code(reason)}
    end
  rescue
    _ ->
      WallyWest.Metrics.inc_notification(:error)
      {:error, "NOTIFICATION_DELIVERY_FAILED"}
  end

  defp build_headers(event, secret, json_body) do
    base = [
      {~c"user-agent", String.to_charlist("wally-west/" <> WallyWest.version())},
      {~c"x-wally-event", String.to_charlist(event)}
    ]

    if is_binary(secret) and secret != "" do
      sig = "sha256=" <> hmac_sha256_hex(secret, json_body)
      base ++ [{~c"x-wally-signature-256", String.to_charlist(sig)}]
    else
      base
    end
  end

  defp discord_color("job.failed"), do: @discord_color_failed
  defp discord_color("job.waiting_approval"), do: @discord_color_waiting
  defp discord_color(_), do: @discord_color_succeeded

  defp resolve_pipeline_name(_job, name) when is_binary(name) and name != "", do: name

  defp resolve_pipeline_name(job, _nil) do
    pid = Map.get(job, :pipeline_id)

    if is_binary(pid) and Process.whereis(WallyWest.Queue) != nil do
      case WallyWest.Queue.get_pipeline(pid) do
        %{name: name} when is_binary(name) -> name
        _ -> pid
      end
    else
      pid
    end
  rescue
    _ -> Map.get(job, :pipeline_id)
  end

  defp compute_duration_ms(job) do
    case {Map.get(job, :started_at), Map.get(job, :finished_at)} do
      {%DateTime{} = started, %DateTime{} = finished} ->
        max(DateTime.diff(finished, started, :millisecond), 0)

      _ ->
        nil
    end
  end
end
