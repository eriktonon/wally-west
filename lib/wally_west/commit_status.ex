defmodule WallyWest.CommitStatus do
  @moduledoc """
  Reporta o estado do run no GitLab (`POST /projects/:id/statuses/:sha`).
  A fila é assíncrona, com retry curto. Falha de status não falha o run e
  não bloqueia o dispatcher. Sem `WALLY_GITLAB_STATUS_TOKEN` o reporte fica
  desligado. O token de leitura `WALLY_GITLAB_TOKEN` só resolve o project id.
  """

  use GenServer
  require Logger

  @max_attempts 3
  @default_max_queue 1_000
  @http_timeout_ms 4_000
  @connect_timeout_ms 2_000
  @redirect_statuses [301, 302, 303, 307, 308]
  @sha ~r/\A[0-9a-fA-F]{7,64}\z/

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  def enqueue(trigger_id) when is_binary(trigger_id) do
    if Process.whereis(__MODULE__) do
      GenServer.cast(__MODULE__, {:enqueue, trigger_id})
    end

    :ok
  end

  def enqueue(_), do: :ok

  def drain(timeout \\ 5_000) do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, :drain, timeout)
    else
      :ok
    end
  end

  def reset do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, :reset)
    else
      :ok
    end
  end

  def queue_size do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, :queue_size)
    else
      0
    end
  end

  @impl true
  def init(:ok) do
    table = :ets.new(:wally_commit_status_last, [:named_table, :set, :public])
    {:ok, %{queue: :queue.new(), queued: MapSet.new(), len: 0, last: table, inflight: false}}
  end

  @impl true
  def handle_cast({:enqueue, trigger_id}, state) do
    {:noreply, state |> enqueue_id(trigger_id) |> pump()}
  end

  @impl true
  def handle_call(:drain, _from, state) do
    {:reply, :ok, drain_now(state)}
  end

  def handle_call(:queue_size, _from, state) do
    {:reply, state.len, state}
  end

  def handle_call(:reset, _from, state) do
    :ets.delete_all_objects(state.last)

    {:reply, :ok, %{state | queue: :queue.new(), queued: MapSet.new(), len: 0, inflight: false}}
  end

  @impl true
  def handle_info(:pump, state) do
    {:noreply, pump(%{state | inflight: false})}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  defp max_queue_size do
    case Application.get_env(:wally_west, :commit_status_max_queue) do
      n when is_integer(n) and n >= 1 -> n
      _ -> @default_max_queue
    end
  end

  defp enqueue_id(state, trigger_id) do
    if MapSet.member?(state.queued, trigger_id) do
      state
    else
      cap = max_queue_size()

      {q1, set1, len1} =
        if state.len >= cap do
          case :queue.out(state.queue) do
            {{:value, oldest}, trimmed} ->
              {trimmed, MapSet.delete(state.queued, oldest), max(state.len - 1, 0)}

            {:empty, empty} ->
              {empty, MapSet.new(), 0}
          end
        else
          {state.queue, state.queued, state.len}
        end

      %{
        state
        | queue: :queue.in(trigger_id, q1),
          queued: MapSet.put(set1, trigger_id),
          len: len1 + 1
      }
    end
  end

  defp pump(%{inflight: true} = state), do: state

  defp pump(state) do
    case :queue.out(state.queue) do
      {:empty, _} ->
        %{state | queued: MapSet.new(), len: 0}

      {{:value, trigger_id}, rest} ->
        parent = self()

        _ =
          Task.start(fn ->
            deliver_with_retry(trigger_id)
            send(parent, :pump)
          end)

        %{
          state
          | queue: rest,
            queued: MapSet.delete(state.queued, trigger_id),
            len: max(state.len - 1, 0),
            inflight: true
        }
    end
  end

  defp drain_now(state) do
    state = wait_inflight(state)

    case :queue.out(state.queue) do
      {:empty, _} ->
        %{state | queued: MapSet.new(), len: 0}

      {{:value, trigger_id}, rest} ->
        deliver_with_retry(trigger_id)

        drain_now(%{
          state
          | queue: rest,
            queued: MapSet.delete(state.queued, trigger_id),
            len: max(state.len - 1, 0),
            inflight: false
        })
    end
  end

  defp wait_inflight(%{inflight: false} = state), do: state

  defp wait_inflight(state) do
    receive do
      :pump -> wait_inflight(%{state | inflight: false})
    after
      5_000 -> %{state | inflight: false}
    end
  end

  defp deliver_with_retry(trigger_id) do
    case snapshot(trigger_id) do
      {:ok, report} ->
        if last_state(trigger_id) == report.state do
          :ok
        else
          case post_with_retry(report, 1) do
            :ok ->
              remember_state(trigger_id, report.state)
              :ok

            other ->
              other
          end
        end

      :skip ->
        :skip
    end
  end

  defp last_state(trigger_id) do
    case :ets.lookup(:wally_commit_status_last, trigger_id) do
      [{^trigger_id, state}] -> state
      _ -> nil
    end
  rescue
    ArgumentError -> nil
  end

  defp remember_state(trigger_id, state) do
    :ets.insert(:wally_commit_status_last, {trigger_id, state})
    :ok
  rescue
    ArgumentError -> :ok
  end

  defp snapshot(trigger_id) do
    trigger = WallyWest.Queue.get_trigger(trigger_id)
    pipeline = trigger && WallyWest.Queue.get_pipeline(trigger.pipeline_id)
    provider = status_provider(trigger, pipeline)

    cond do
      not is_map(trigger) or trigger.rule == true ->
        :skip

      is_nil(provider) ->
        :skip

      not status_token_present?(provider) ->
        :skip

      not sha?(trigger.revision) ->
        :skip

      true ->
        jobs =
          WallyWest.Queue.list_jobs()
          |> Enum.filter(&(&1.trigger_id == trigger.id))

        run_status = WallyWest.Run.derive(pipeline || %{steps: []}, jobs)
        state = provider_state(provider, run_status)
        name = "wally-west/" <> pipeline_name(pipeline, trigger)
        repo = blank(trigger.repo) || (is_map(pipeline) && blank(Map.get(pipeline, :repo)))

        {:ok,
         %{
           provider: provider,
           trigger_id: trigger.id,
           pipeline_id: trigger.pipeline_id,
           repo: repo,
           project_id: Map.get(trigger, :project_id),
           sha: trigger.revision,
           state: state,
           name: name,
           target_url: target_url(trigger)
         }}
    end
  end

  defp status_provider(trigger, pipeline) when is_map(trigger) do
    cond do
      trigger.provider in ["gitlab", "github"] ->
        trigger.provider

      is_map(pipeline) and Map.get(pipeline, :provider) in ["gitlab", "github"] ->
        Map.get(pipeline, :provider)

      true ->
        nil
    end
  end

  defp status_provider(_, _), do: nil

  defp provider_state("gitlab", run_status), do: gitlab_state(run_status)
  defp provider_state("github", run_status), do: github_state(run_status)

  defp gitlab_state("queued"), do: "pending"
  defp gitlab_state("running"), do: "running"
  defp gitlab_state("waiting_approval"), do: "running"
  defp gitlab_state("succeeded"), do: "success"
  defp gitlab_state("failed"), do: "failed"
  defp gitlab_state("cancelled"), do: "canceled"
  defp gitlab_state(_), do: "pending"

  defp github_state("queued"), do: "pending"
  defp github_state("running"), do: "pending"
  defp github_state("waiting_approval"), do: "pending"
  defp github_state("succeeded"), do: "success"
  defp github_state("failed"), do: "failure"
  defp github_state("cancelled"), do: "error"
  defp github_state(_), do: "pending"

  defp pipeline_name(%{name: name}, _trigger) when is_binary(name) and name != "", do: name
  defp pipeline_name(_, %{pipeline_id: id}) when is_binary(id), do: id
  defp pipeline_name(_, _), do: "pipeline"

  defp sha?(value) when is_binary(value), do: Regex.match?(@sha, value)
  defp sha?(_), do: false

  defp status_token_present?("gitlab"), do: is_binary(status_token())
  defp status_token_present?("github"), do: is_binary(github_status_token())
  defp status_token_present?(_), do: false

  defp status_token do
    blank(System.get_env("WALLY_GITLAB_STATUS_TOKEN")) ||
      blank(Application.get_env(:wally_west, :gitlab_status_token))
  end

  defp github_status_token do
    blank(System.get_env("WALLY_GITHUB_STATUS_TOKEN")) ||
      blank(Application.get_env(:wally_west, :github_status_token)) ||
      github_read_token()
  end

  defp post_with_retry(report, attempt) when attempt <= @max_attempts do
    case post_status(report) do
      :ok ->
        :ok

      :skip ->
        :skip

      :error ->
        if attempt < @max_attempts do
          sleep_backoff(attempt)
          post_with_retry(report, attempt + 1)
        else
          Logger.warning("#{report.provider} commit status failed after retries")
          :error
        end
    end
  end

  defp post_status(%{provider: "github"} = report) do
    with {:ok, api_base} <- github_api_base_url(),
         {:ok, owner, repo_name} <- split_github_repo(report.repo),
         {:ok, token} <- github_status_token_ok() do
      encoded_owner = URI.encode(owner, &URI.char_unreserved?/1)
      encoded_repo = URI.encode(repo_name, &URI.char_unreserved?/1)
      encoded_sha = URI.encode(report.sha, &URI.char_unreserved?/1)

      url =
        api_base <>
          "/repos/" <>
          encoded_owner <>
          "/" <>
          encoded_repo <>
          "/statuses/" <>
          encoded_sha

      body =
        Jason.encode!(%{
          "state" => report.state,
          "context" => report.name,
          "target_url" => report.target_url,
          "description" => "run " <> report.trigger_id
        })

      case github_http(:post, url, token, body) do
        {:ok, status, _headers, _body} when status in 200..299 ->
          :ok

        {:ok, status, _headers, _body} when status in @redirect_statuses ->
          :error

        {:ok, _status, _headers, _body} ->
          :error

        {:error, _} ->
          :error
      end
    else
      :skip -> :skip
    end
  end

  defp post_status(report) do
    with {:ok, base_url} <- gitlab_base_url(),
         {:ok, project_id} <- resolve_project_id(report, base_url),
         {:ok, token} <- status_token_ok() do
      encoded_sha = URI.encode(report.sha, &URI.char_unreserved?/1)

      url =
        base_url <>
          "/api/v4/projects/" <>
          Integer.to_string(project_id) <>
          "/statuses/" <> encoded_sha

      body =
        Jason.encode!(%{
          "state" => report.state,
          "name" => report.name,
          "target_url" => report.target_url,
          "description" => "run " <> report.trigger_id
        })

      case http(:post, url, token, body) do
        {:ok, status, _headers, _body} when status in 200..299 ->
          :ok

        {:ok, status, _headers, _body} when status in @redirect_statuses ->
          :error

        {:ok, _status, _headers, _body} ->
          :error

        {:error, _} ->
          :error
      end
    else
      :skip -> :skip
      _ -> :error
    end
  end

  defp resolve_project_id(%{project_id: id}, _base) when is_integer(id) and id > 0, do: {:ok, id}

  defp resolve_project_id(%{repo: repo}, base_url) when is_binary(repo) and repo != "" do
    case read_token() do
      token when is_binary(token) ->
        encoded = URI.encode(repo, &URI.char_unreserved?/1)
        url = base_url <> "/api/v4/projects/" <> encoded

        case http(:get, url, token, nil) do
          {:ok, 200, _headers, body} ->
            decode_project_id(body)

          _ ->
            :error
        end

      _ ->
        :skip
    end
  end

  defp resolve_project_id(_, _), do: :skip

  defp decode_project_id(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, %{"id" => id}} when is_integer(id) and id > 0 -> {:ok, id}
      _ -> :error
    end
  end

  defp decode_project_id(_), do: :error

  defp gitlab_base_url do
    env = System.get_env()

    case WallyWest.Integrations.resolve_scm_credentials("gitlab", env) do
      {:ok, base, _read_token} ->
        case WallyWest.Integrations.validate_base_url(base) do
          {:ok, clean} -> {:ok, clean}
          _ -> :skip
        end

      _ ->
        case blank(System.get_env("WALLY_GITLAB_URL")) do
          url when is_binary(url) ->
            case WallyWest.Integrations.validate_base_url(url) do
              {:ok, clean} -> {:ok, clean}
              _ -> :skip
            end

          _ ->
            :skip
        end
    end
  end

  defp read_token do
    env = System.get_env()

    case WallyWest.Integrations.resolve_scm_credentials("gitlab", env) do
      {:ok, _base, token} -> blank(token)
      _ -> blank(System.get_env("WALLY_GITLAB_TOKEN"))
    end
  end

  defp status_token_ok do
    case status_token() do
      token when is_binary(token) -> {:ok, token}
      _ -> :skip
    end
  end

  defp github_status_token_ok do
    case github_status_token() do
      token when is_binary(token) -> {:ok, token}
      _ -> :skip
    end
  end

  defp github_read_token do
    env = System.get_env()

    case WallyWest.Integrations.resolve_scm_credentials("github", env) do
      {:ok, _base, token} -> blank(token)
      _ -> blank(System.get_env("WALLY_GITHUB_TOKEN"))
    end
  end

  defp github_api_base_url do
    env = System.get_env()

    raw_base =
      case WallyWest.Integrations.resolve_scm_credentials("github", env) do
        {:ok, base, _tok} -> base
        _ -> blank(System.get_env("WALLY_GITHUB_URL")) || "https://github.com"
      end

    case WallyWest.GithubApi.api_base_url(raw_base) do
      {:ok, api_base} -> {:ok, api_base}
      _ -> :skip
    end
  end

  defp split_github_repo(repo) when is_binary(repo) do
    clean = repo |> String.trim() |> String.replace_suffix(".git", "")

    case String.split(clean, "/", parts: 3) do
      [owner, name] when owner != "" and name != "" ->
        if WallyWest.Scm.ref_ok?(clean, "main"), do: {:ok, owner, name}, else: :skip

      _ ->
        :skip
    end
  end

  defp split_github_repo(_), do: :skip

  defp github_http(method, url, token, body) do
    result =
      case Application.get_env(:wally_west, :github_status_http_fun) do
        fun when is_function(fun, 1) ->
          fun.(%{method: method, url: url, body: body})

        _ ->
          real_github_http(method, url, token, body)
      end

    case result do
      {:ok, status, headers, resp} when is_integer(status) ->
        {:ok, status, headers, resp}

      {:error, reason} ->
        {:error, reason}

      _ ->
        {:error, :github_unreachable}
    end
  end

  defp real_github_http(method, url, token, body) do
    headers = [
      {~c"authorization", String.to_charlist("Bearer " <> token)},
      {~c"accept", ~c"application/vnd.github+json"},
      {~c"x-github-api-version", ~c"2022-11-28"},
      {~c"user-agent", ~c"wally-west/1.2.2"},
      {~c"content-type", ~c"application/json"}
    ]

    request =
      if is_binary(body) do
        {String.to_charlist(url), headers, ~c"application/json", body}
      else
        {String.to_charlist(url), headers}
      end

    http_opts =
      WallyWest.Auth.Salus.http_opts_for_url(url, @http_timeout_ms, @connect_timeout_ms)

    case :httpc.request(method, request, http_opts, body_format: :binary) do
      {:ok, {{_http, status, _reason}, resp_headers, resp}} when is_binary(resp) ->
        {:ok, status, resp_headers, resp}

      {:ok, {{_http, status, _reason}, resp_headers, resp}} ->
        {:ok, status, resp_headers, to_string(resp)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp http(method, url, token, body) do
    result =
      case Application.get_env(:wally_west, :gitlab_status_http_fun) do
        fun when is_function(fun, 1) ->
          fun.(%{method: method, url: url, body: body})

        _ ->
          real_http(method, url, token, body)
      end

    case result do
      {:ok, status, headers, resp} when is_integer(status) ->
        {:ok, status, headers, resp}

      {:error, reason} ->
        {:error, reason}

      _ ->
        {:error, :gitlab_unreachable}
    end
  end

  defp real_http(method, url, token, body) do
    headers = [
      {~c"PRIVATE-TOKEN", String.to_charlist(token)},
      {~c"accept", ~c"application/json"},
      {~c"content-type", ~c"application/json"}
    ]

    request =
      if is_binary(body) do
        {String.to_charlist(url), headers, ~c"application/json", body}
      else
        {String.to_charlist(url), headers}
      end

    http_opts =
      WallyWest.Auth.Salus.http_opts_for_url(url, @http_timeout_ms, @connect_timeout_ms)

    case :httpc.request(method, request, http_opts, body_format: :binary) do
      {:ok, {{_http, status, _reason}, resp_headers, resp}} when is_binary(resp) ->
        {:ok, status, resp_headers, resp}

      {:ok, {{_http, status, _reason}, resp_headers, resp}} ->
        {:ok, status, resp_headers, to_string(resp)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp target_url(trigger) do
    base = public_url()
    trigger_id = trigger.id || ""
    base <> "/#/jobs/" <> trigger_id
  end

  def public_url do
    raw =
      blank(System.get_env("WALLY_PUBLIC_URL")) ||
        blank(Application.get_env(:wally_west, :public_url))

    if valid_public_url?(raw) do
      String.trim_trailing(raw, "/")
    else
      port = Application.get_env(:wally_west, :http_port, 8390)
      "http://127.0.0.1:#{port}"
    end
  end

  defp valid_public_url?(url) when is_binary(url) do
    if Regex.match?(~r/[\x00-\x20\x7F]/, url) do
      false
    else
      uri = URI.parse(url)

      uri.scheme in ["http", "https"] and
        is_binary(uri.host) and
        uri.host != "" and
        is_nil(uri.userinfo) and
        is_nil(uri.query) and
        is_nil(uri.fragment)
    end
  end

  defp valid_public_url?(_), do: false

  defp sleep_backoff(attempt) do
    case Application.get_env(:wally_west, :commit_status_backoff, :short) do
      :zero ->
        :ok

      _ ->
        Process.sleep(min(100 * attempt, 400))
    end
  end

  defp blank(nil), do: nil

  defp blank(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  defp blank(_), do: nil
end
