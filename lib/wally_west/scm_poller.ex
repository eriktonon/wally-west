defmodule WallyWest.ScmPoller do
  @moduledoc """
  Watcher outbound de branches GitHub e GitLab com `ETag` / `If-None-Match`
  (`304 Not Modified` sem consumir rate-limit no GitHub), baseline seguro no boot
  (sem re-disparar commits antigos ao reiniciar, sincronizando silenciosamente a DAG
  `.wally.json` de pipelines `origin == :git` no primeiro avistamento) e deduplicação
  contra triggers já criados por webhook ou disparo manual.

  Permite que instâncias Wally West em LAN/NAT detectem `git push` em `github.com`
  ou GitLab externo automaticamente sem expor portas inbound no firewall.
  """

  use GenServer
  require Logger

  @default_poll_seconds 25
  @min_poll_seconds 5
  @initial_boot_delay_ms 2_000
  @max_watched_branches 4

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  def poll_once do
    GenServer.call(__MODULE__, :poll_once, 30_000)
  end

  def reset do
    GenServer.call(__MODULE__, :reset)
  end

  def poll_enabled?(env \\ System.get_env()) when is_map(env) do
    Application.get_env(:wally_west, :scm_poll_enabled, true) == true and
      poll_interval_ms(env) != :disabled
  end

  def poll_interval_ms(env \\ System.get_env()) when is_map(env) do
    case Map.get(env, "WALLY_SCM_POLL_SECONDS") do
      nil ->
        @default_poll_seconds * 1_000

      raw when is_binary(raw) ->
        trimmed = raw |> String.trim() |> String.downcase()

        cond do
          trimmed == "" ->
            @default_poll_seconds * 1_000

          trimmed in ["0", "false", "off", "no"] ->
            :disabled

          true ->
            case Integer.parse(trimmed) do
              {0, ""} -> :disabled
              {n, ""} when n > 0 -> max(n, @min_poll_seconds) * 1_000
              _ -> @default_poll_seconds * 1_000
            end
        end

      _ ->
        @default_poll_seconds * 1_000
    end
  end

  def pipeline_watched_branches(pipeline) when is_map(pipeline) do
    on = Map.get(pipeline, :on) || Map.get(pipeline, "on")

    push_list =
      if is_map(on) do
        case Map.get(on, "push") || Map.get(on, :push) do
          list when is_list(list) and list != [] -> list
          _ -> nil
        end
      else
        nil
      end

    raw_list =
      cond do
        is_list(push_list) ->
          push_list

        is_list(Map.get(pipeline, :branches)) and Map.get(pipeline, :branches) != [] ->
          Map.get(pipeline, :branches)

        is_list(Map.get(pipeline, "branches")) and Map.get(pipeline, "branches") != [] ->
          Map.get(pipeline, "branches")

        true ->
          ["main"]
      end

    concrete =
      raw_list
      |> Enum.reduce([], fn
        item, acc when is_binary(item) ->
          clean =
            item
            |> String.trim()
            |> String.replace_prefix("refs/heads/", "")

          if clean != "" and not String.contains?(clean, ["*", "?"]) and
               WallyWest.Scm.ref_ok?("repo", clean) do
            [clean | acc]
          else
            acc
          end

        _, acc ->
          acc
      end)
      |> Enum.reverse()
      |> Enum.uniq()
      |> Enum.take(@max_watched_branches)

    if concrete == [] do
      if Enum.any?(raw_list, &(is_binary(&1) and WallyWest.Scm.glob_match?(&1, "main"))) do
        ["main"]
      else
        []
      end
    else
      concrete
    end
  end

  def pipeline_watched_branches(_), do: ["main"]

  @kv_seen_heads_key "scm_poller:seen_heads"

  @impl true
  def init(:ok) do
    state = %{
      seen_heads: load_persisted_seen_heads(%{}),
      etags: %{},
      timer_ref: nil
    }

    {:ok, maybe_schedule_tick(state, @initial_boot_delay_ms)}
  end

  @impl true
  def handle_call(:poll_once, _from, state) do
    {next_state, summary} = do_poll(state)
    {:reply, {:ok, summary}, next_state}
  end

  def handle_call(:reset, _from, state) do
    state = cancel_timer(state)
    clear_persisted_seen_heads()

    clean =
      %{state | seen_heads: %{}, etags: %{}}
      |> maybe_schedule_tick()

    {:reply, :ok, clean}
  end

  @impl true
  def handle_info(:tick, state) do
    base_state = %{state | timer_ref: nil}

    next_state =
      if poll_enabled?() do
        try do
          case WallyWest.ClusterLease.with_lease("scm_poller", 30_000, fn _epoch ->
                 do_poll(base_state)
               end) do
            {polled_state, _summary} when is_map(polled_state) ->
              polled_state

            {:ok, {polled_state, _summary}} when is_map(polled_state) ->
              polled_state

            _ ->
              base_state
          end
        rescue
          err ->
            Logger.warning(
              "[ScmPoller] exceção capturada no ciclo de poll: #{Exception.message(err)}"
            )

            base_state
        end
      else
        base_state
      end

    {:noreply, maybe_schedule_tick(next_state)}
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp do_poll(state) do
    merged_seen = load_persisted_seen_heads(state.seen_heads)
    all_pipelines = WallyWest.list_pipelines()
    active_ids = MapSet.new(all_pipelines, & &1.id)
    connectors = WallyWest.Scm.connector_status()

    pruned_seen =
      Map.filter(merged_seen, fn {{pid, _branch}, _sha} ->
        MapSet.member?(active_ids, pid)
      end)

    eligible_pairs =
      Enum.flat_map(all_pipelines, fn pipeline ->
        provider = blank_to_nil(Map.get(pipeline, :provider))
        repo = blank_to_nil(Map.get(pipeline, :repo))

        if provider in ["github", "gitlab"] and is_binary(repo) and
             Map.get(connectors, provider) == "configured" do
          clean_repo = repo |> String.trim() |> String.replace_suffix(".git", "")
          canon_repo = String.downcase(clean_repo)

          pipeline
          |> pipeline_watched_branches()
          |> Enum.map(fn branch ->
            {pipeline, branch, {provider, canon_repo, branch}, clean_repo}
          end)
        else
          []
        end
      end)

    unique_targets =
      Enum.reduce(eligible_pairs, %{}, fn {_pipe, _branch, target_key, clean_repo}, acc ->
        Map.put_new(acc, target_key, clean_repo)
      end)

    {resolved_heads, next_etags, http_304_count} =
      Enum.reduce(unique_targets, {%{}, state.etags, 0}, fn
        {{provider, _canon_repo, branch} = target_key, clean_repo},
        {acc_heads, acc_etags, acc_304} ->
          cached = Map.get(acc_etags, target_key)
          etag = if is_map(cached), do: Map.get(cached, :etag), else: nil

          case fetch_head(provider, clean_repo, branch, etag) do
            {:ok, :not_modified} ->
              case cached do
                %{head: %{"sha" => sha} = cached_head} when is_binary(sha) and sha != "" ->
                  {Map.put(acc_heads, target_key, cached_head), acc_etags, acc_304 + 1}

                _ ->
                  {acc_heads, Map.delete(acc_etags, target_key), acc_304 + 1}
              end

            {:ok, %{"sha" => sha} = head} when is_binary(sha) and sha != "" ->
              updated_etags =
                case head["etag"] do
                  new_etag when is_binary(new_etag) and new_etag != "" ->
                    Map.put(acc_etags, target_key, %{etag: new_etag, head: head})

                  _ ->
                    Map.delete(acc_etags, target_key)
                end

              {Map.put(acc_heads, target_key, head), updated_etags, acc_304}

            {:error, reason} ->
              Logger.debug(
                "[ScmPoller] falha ao consultar #{provider} #{clean_repo}@#{branch}: #{inspect(reason)}"
              )

              {acc_heads, acc_etags, acc_304}
          end
      end)

    initial_triggers = WallyWest.Queue.list_triggers()

    {final_seen, _triggers, baselines, triggered, deduplicated} =
      Enum.reduce(
        eligible_pairs,
        {pruned_seen, initial_triggers, 0, 0, 0},
        fn {pipeline, branch, {provider, _canon, _b} = target_key, _clean_repo},
           {acc_seen, acc_triggers, acc_base, acc_trig, acc_dedup} ->
          case Map.get(resolved_heads, target_key) do
            %{"sha" => sha} = head when is_binary(sha) and sha != "" ->
              seen_key = {pipeline.id, branch}

              cond do
                not Map.has_key?(acc_seen, seen_key) ->
                  first_for_pipeline? =
                    not Enum.any?(acc_seen, fn {{pid, _}, _} -> pid == pipeline.id end)

                  next_seen = Map.put(acc_seen, seen_key, sha)

                  if Map.get(pipeline, :origin) in [:git, "git"] and first_for_pipeline? do
                    case WallyWest.sync_gitops_pipeline(
                           pipeline.id,
                           %{"ref" => sha},
                           "scm_poller"
                         ) do
                      {:ok, _updated} ->
                        :ok

                      {:error, reason} ->
                        Logger.debug(
                          "[ScmPoller] sync inicial ignorado para pipeline=#{pipeline.id} ref=#{sha}: #{inspect(reason)}"
                        )
                    end
                  end

                  {next_seen, acc_triggers, acc_base + 1, acc_trig, acc_dedup}

                Map.get(acc_seen, seen_key) == sha ->
                  {acc_seen, acc_triggers, acc_base, acc_trig, acc_dedup}

                true ->
                  next_seen = Map.put(acc_seen, seen_key, sha)

                  if already_triggered?(acc_triggers, pipeline.id, sha) do
                    {next_seen, acc_triggers, acc_base, acc_trig, acc_dedup + 1}
                  else
                    {payload, headers} = build_push_webhook(provider, pipeline, branch, sha, head)

                    case WallyWest.ingest_webhook(provider, pipeline.id, payload, headers) do
                      {:ok, %{status: "ignored"}} ->
                        {next_seen, acc_triggers, acc_base, acc_trig, acc_dedup}

                      {:ok, trigger} when is_map(trigger) ->
                        {next_seen, [trigger | acc_triggers], acc_base, acc_trig + 1, acc_dedup}

                      {:error, reason}
                      when reason in [:github_unreachable, :gitlab_unreachable] ->
                        Logger.warning(
                          "[ScmPoller] falha transitória ao ingerir push #{provider} pipeline=#{pipeline.id} sha=#{sha}: #{inspect(reason)}"
                        )

                        {acc_seen, acc_triggers, acc_base, acc_trig, acc_dedup}

                      {:error, reason} ->
                        Logger.debug(
                          "[ScmPoller] push não disparou run para pipeline=#{pipeline.id} sha=#{sha}: #{inspect(reason)}"
                        )

                        {next_seen, acc_triggers, acc_base, acc_trig, acc_dedup}
                    end
                  end
              end

            _ ->
              {acc_seen, acc_triggers, acc_base, acc_trig, acc_dedup}
          end
        end
      )

    summary = %{
      checked_targets: map_size(unique_targets),
      http_304: http_304_count,
      baselines: baselines,
      triggered: triggered,
      deduplicated: deduplicated
    }

    if final_seen != merged_seen do
      save_persisted_seen_heads(final_seen)
    end

    {%{state | seen_heads: final_seen, etags: next_etags}, summary}
  end

  defp load_persisted_seen_heads(local_seen) when is_map(local_seen) do
    if WallyWest.Storage.postgres?() do
      case fetch_kv_binary(@kv_seen_heads_key) do
        bin when is_binary(bin) and bin != "" ->
          case decode_seen_heads(bin) do
            {:ok, remote_seen} -> Map.merge(local_seen, remote_seen)
            _ -> local_seen
          end

        _ ->
          local_seen
      end
    else
      local_seen
    end
  end

  defp save_persisted_seen_heads(seen_heads) when is_map(seen_heads) do
    if WallyWest.Storage.postgres?() do
      entries =
        Enum.map(seen_heads, fn {{pid, branch}, sha} ->
          %{"pipeline_id" => pid, "branch" => branch, "sha" => sha}
        end)

      payload = Jason.encode!(%{"v" => 1, "heads" => entries})
      _ = WallyWest.Storage.Postgres.put_system_kv(@kv_seen_heads_key, payload)
    end

    :ok
  end

  defp clear_persisted_seen_heads do
    if WallyWest.Storage.postgres?() do
      if Code.ensure_loaded?(WallyWest.Storage.Postgres) and
           function_exported?(WallyWest.Storage.Postgres, :delete_system_kv, 1) do
        _ = WallyWest.Storage.Postgres.delete_system_kv(@kv_seen_heads_key)
      else
        _ = WallyWest.Storage.Postgres.put_system_kv(@kv_seen_heads_key, "")
      end
    end

    :ok
  end

  defp fetch_kv_binary(key) do
    case WallyWest.Storage.Postgres.get_system_kv(key) do
      {:ok, bin} when is_binary(bin) -> bin
      bin when is_binary(bin) -> bin
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp decode_seen_heads(bin) when is_binary(bin) do
    case Jason.decode(bin) do
      {:ok, %{"v" => 1, "heads" => list}} when is_list(list) ->
        decoded =
          Enum.reduce(list, %{}, fn
            %{"pipeline_id" => pid, "branch" => branch, "sha" => sha}, acc
            when is_binary(pid) and is_binary(branch) and is_binary(sha) and sha != "" ->
              Map.put(acc, {pid, branch}, sha)

            _, acc ->
              acc
          end)

        {:ok, decoded}

      {:ok, map} when is_map(map) ->
        decoded =
          Enum.reduce(map, %{}, fn
            {composite, sha}, acc when is_binary(composite) and is_binary(sha) and sha != "" ->
              case String.split(composite, ":", parts: 2) do
                [pid, branch] when pid != "" and branch != "" ->
                  Map.put(acc, {pid, branch}, sha)

                _ ->
                  acc
              end

            _, acc ->
              acc
          end)

        {:ok, decoded}

      _ ->
        :error
    end
  end

  defp fetch_head("github", repo, branch, etag) do
    WallyWest.GithubApi.fetch_branch_head(%{"repo" => repo, "branch" => branch, "etag" => etag})
  end

  defp fetch_head("gitlab", repo, branch, etag) do
    WallyWest.GitlabApi.fetch_branch_head(%{"repo" => repo, "branch" => branch, "etag" => etag})
  end

  defp build_push_webhook("github", pipeline, branch, sha, head) do
    payload = %{
      "ref" => "refs/heads/#{branch}",
      "after" => sha,
      "repository" => %{
        "full_name" => pipeline.repo,
        "default_branch" => branch
      },
      "sender" =>
        if(is_binary(head["author_login"]), do: %{"login" => head["author_login"]}, else: %{}),
      "pusher" => %{
        "name" => head["author_login"] || head["author_name"] || "github",
        "email" => head["author_email"]
      }
    }

    payload =
      if is_list(head["changed_files"]) do
        Map.put(payload, "changed_files", head["changed_files"])
      else
        payload
      end

    {payload, %{"x-github-event" => "push"}}
  end

  defp build_push_webhook("gitlab", pipeline, branch, sha, head) do
    payload = %{
      "object_kind" => "push",
      "ref" => "refs/heads/#{branch}",
      "checkout_sha" => sha,
      "after" => sha,
      "user_username" => head["author_name"] || "gitlab",
      "user_email" => head["author_email"],
      "project" => %{
        "path_with_namespace" => pipeline.repo,
        "default_branch" => branch
      }
    }

    {payload, %{"x-gitlab-event" => "Push Hook"}}
  end

  defp already_triggered?(triggers, pipeline_id, sha) when is_list(triggers) do
    down_sha = String.downcase(sha)

    Enum.any?(triggers, fn t ->
      Map.get(t, :pipeline_id) == pipeline_id and
        Map.get(t, :rule) != true and
        Enum.any?(
          [Map.get(t, :revision), Map.get(t, :commit_sha)],
          fn rev -> is_binary(rev) and String.downcase(rev) == down_sha end
        )
    end)
  end

  defp maybe_schedule_tick(state, custom_delay_ms \\ nil)

  defp maybe_schedule_tick(%{timer_ref: ref} = state, _custom_delay_ms) when is_reference(ref),
    do: state

  defp maybe_schedule_tick(state, custom_delay_ms) do
    if poll_enabled?() do
      case poll_interval_ms() do
        ms when is_integer(ms) and ms > 0 ->
          delay = if is_integer(custom_delay_ms), do: min(custom_delay_ms, ms), else: ms
          ref = Process.send_after(self(), :tick, delay)
          %{state | timer_ref: ref}

        _ ->
          state
      end
    else
      state
    end
  end

  defp cancel_timer(%{timer_ref: ref} = state) when is_reference(ref) do
    _ = Process.cancel_timer(ref)
    drain_ticks()
    %{state | timer_ref: nil}
  end

  defp cancel_timer(state), do: %{state | timer_ref: nil}

  defp drain_ticks do
    receive do
      :tick -> drain_ticks()
    after
      0 -> :ok
    end
  end

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  defp blank_to_nil(_), do: nil
end
