defmodule WallyWest.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    meta_keys = [:job_id, :pipeline_id, :step, :status, :exit_code, :duration_ms]
    current_fmt = Application.get_env(:logger, :default_formatter, [])

    Application.put_env(
      :logger,
      :default_formatter,
      Keyword.put(current_fmt, :metadata, meta_keys)
    )

    _ = :logger.update_formatter_config(:default, :metadata, meta_keys)
    _ = Application.ensure_all_started(:inets)
    _ = Application.ensure_all_started(:ssl)
    :ok = WallyWest.Metrics.setup()

    role = WallyWest.role()
    children = children_for_role(role)

    case Supervisor.start_link(children, strategy: :one_for_one, name: WallyWest.Supervisor) do
      {:ok, pid} ->
        if role in ["all", "controller"] do
          _ = WallyWest.WorkloadOidc.load_or_init!()
        end

        if role in ["all", "runner"] do
          _ = WallyWest.StepServices.sweep()
          _ = WallyWest.EgressProxy.sweep()
          _ = WallyWest.SecretFiles.sweep()
        end

        {:ok, pid}

      other ->
        other
    end
  end

  defp children_for_role("runner") do
    [
      {Registry, keys: :duplicate, name: WallyWest.EventRegistry},
      WallyWest.PubSub,
      WallyWest.Capacity,
      WallyWest.Proc,
      {DynamicSupervisor, name: WallyWest.JobSupervisor, strategy: :one_for_one},
      WallyWest.Runner.Agent
    ]
  end

  defp children_for_role("controller") do
    [
      {Registry, keys: :duplicate, name: WallyWest.EventRegistry}
    ] ++
      postgres_child() ++
      [
        WallyWest.PubSub,
        WallyWest.Auth.Salus,
        WallyWest.Integrations,
        WallyWest.Audit,
        WallyWest.Templates,
        {Task.Supervisor, name: WallyWest.PluginTaskSupervisor},
        WallyWest.PluginHost,
        WallyWest.PluginEvents,
        WallyWest.Runners,
        WallyWest.RunnerStream,
        WallyWest.Queue,
        WallyWest.CommitStatus,
        WallyWest.Dispatcher,
        WallyWest.ScmPoller
      ] ++ http_child()
  end

  defp children_for_role(_all) do
    [
      {Registry, keys: :duplicate, name: WallyWest.EventRegistry}
    ] ++
      postgres_child() ++
      [
        WallyWest.PubSub,
        WallyWest.Auth.Salus,
        WallyWest.Capacity,
        WallyWest.Integrations,
        WallyWest.Audit,
        WallyWest.Templates,
        {Task.Supervisor, name: WallyWest.PluginTaskSupervisor},
        WallyWest.PluginHost,
        WallyWest.PluginEvents,
        WallyWest.Runners,
        WallyWest.RunnerStream,
        WallyWest.Queue,
        WallyWest.CommitStatus,
        WallyWest.Proc,
        {DynamicSupervisor, name: WallyWest.JobSupervisor, strategy: :one_for_one},
        WallyWest.Dispatcher,
        WallyWest.ScmPoller
      ] ++ http_child()
  end

  defp postgres_child do
    if WallyWest.Storage.postgres?() do
      [WallyWest.Storage.Postgres]
    else
      []
    end
  end

  defp http_child do
    if Application.get_env(:wally_west, :start_http, true) do
      [
        {Bandit,
         plug: WallyWest.Router,
         ip: Application.get_env(:wally_west, :http_ip, {0, 0, 0, 0}),
         port: Application.get_env(:wally_west, :http_port, 8390),
         scheme: :http}
      ]
    else
      []
    end
  end
end
