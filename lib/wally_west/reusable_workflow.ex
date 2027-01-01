defmodule WallyWest.ReusableWorkflow do
  @moduledoc """
  Expansão cross-repo de Reusable Workflows pinados por SHA imutável (40 hex) ou
  tag semântica (`vX.Y.Z`), com cache ETS curto (`60 s`) e isolamento Zero-Trust
  de segredos (`allowed_secrets: :none | :inherit | [String.t()]`) (`Issue #9`).
  """

  @providers ~w(github gitlab azure_devops azuredevops bitbucket)
  @cross_repo_prefix_regex ~r/\A(github|gitlab|azure_devops|azuredevops|bitbucket):.+/s
  @sha40_regex ~r/\A[0-9a-fA-F]{40}\z/
  @semver_tag_regex ~r/\Av?\d+\.\d+(\.\d+)?(-[A-Za-z0-9._-]+)?\z/
  @repo_segment_regex ~r/\A[A-Za-z0-9][A-Za-z0-9._-]*\z/
  @path_segment_regex ~r/\A[A-Za-z0-9._-]+\z/
  @step_key_regex ~r/\A[a-z0-9][a-z0-9_-]{0,62}\z/

  @max_cross_repo_depth 2
  @cache_table :wally_reusable_workflow_cache_ets
  @cache_ttl_ms 60_000
  @max_remote_bytes 262_144
  @http_timeout_ms 8_000
  @connect_timeout_ms 3_000
  @redirect_statuses [301, 302, 303, 307, 308]

  @spec max_depth() :: pos_integer()
  def max_depth, do: @max_cross_repo_depth

  @spec clear_cache() :: :ok
  def clear_cache do
    if :ets.whereis(@cache_table) != :undefined do
      :ets.delete_all_objects(@cache_table)
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  @spec cross_repo_ref?(term()) :: boolean()
  def cross_repo_ref?(uses) when is_binary(uses) do
    Regex.match?(@cross_repo_prefix_regex, String.trim(uses))
  end

  def cross_repo_ref?(_), do: false

  @spec parse_ref(term()) ::
          {:ok,
           %{
             provider: String.t(),
             repo: String.t(),
             file_path: String.t(),
             ref: String.t()
           }}
          | {:error, :unpinned_reusable_workflow | :invalid_uses}
  def parse_ref(uses) when is_binary(uses) do
    trimmed = String.trim(uses)

    case String.split(trimmed, ":", parts: 2) do
      [raw_provider, rest] when raw_provider in @providers and rest != "" ->
        provider = normalize_public_provider(raw_provider)

        case split_target_and_ref(rest) do
          {:ok, target, ref} ->
            with {:ok, repo, file_path} <- parse_repo_and_file_path(target),
                 :ok <- immutable_ref_ok(ref) do
              {:ok,
               %{
                 provider: provider,
                 repo: repo,
                 file_path: file_path,
                 ref: ref
               }}
            end

          {:missing_ref, target} ->
            case parse_repo_and_file_path(target) do
              {:ok, _repo, _file_path} -> {:error, :unpinned_reusable_workflow}
              {:error, _} = err -> err
            end

          {:error, _} = err ->
            err
        end

      _ ->
        {:error, :invalid_uses}
    end
  end

  def parse_ref(_), do: {:error, :invalid_uses}

  @spec expand_cross_repo_step(map(), keyword()) :: {:ok, [map()]} | {:error, atom()}
  def expand_cross_repo_step(step, opts \\ []) do
    case expand_step(step, opts) do
      {:ok, expanded_steps, _terminal_keys} -> {:ok, expanded_steps}
      {:error, _} = err -> err
    end
  end

  @spec expand_step(map(), keyword()) :: {:ok, [map()], [String.t()]} | {:error, atom()}
  def expand_step(caller_step, opts \\ []) when is_map(caller_step) and is_list(opts) do
    uses = Map.get(caller_step, :uses) || Map.get(caller_step, "uses")
    depth = Keyword.get(opts, :depth, 1)
    seen_refs = Keyword.get(opts, :seen_refs, MapSet.new())

    cond do
      not is_binary(uses) ->
        {:error, :invalid_uses}

      depth > @max_cross_repo_depth ->
        {:error, :template_cycle}

      MapSet.member?(seen_refs, String.trim(uses)) ->
        {:error, :template_cycle}

      true ->
        clean_uses = String.trim(uses)

        with {:ok, ref_meta} <- parse_ref(clean_uses),
             {:ok, raw_manifest} <- fetch_cached_manifest(ref_meta, opts),
             {:ok, remote_pipeline} <- parse_remote_manifest(raw_manifest),
             {:ok, resolved_remote_steps} <-
               expand_nested_cross_repo_steps(
                 remote_pipeline.steps,
                 Keyword.merge(opts,
                   depth: depth + 1,
                   seen_refs: MapSet.put(seen_refs, clean_uses)
                 )
               ) do
          graft_remote_workflow(caller_step, remote_pipeline, resolved_remote_steps)
        end
    end
  end

  @spec fetch_from_scm_connector(map()) :: {:ok, binary()} | {:error, atom()}
  def fetch_from_scm_connector(%{
        provider: provider,
        repo: repo,
        file_path: file_path,
        ref: ref
      }) do
    case fetch_scm_file(provider, repo, file_path, ref) do
      {:ok, body} when is_binary(body) -> {:ok, body}
      {:error, _reason} -> {:error, :reusable_workflow_fetch_failed}
    end
  end

  def fetch_from_scm_connector(_), do: {:error, :reusable_workflow_fetch_failed}

  @doc """
  Busca um arquivo JSON/JSONC somente leitura via conector SCM configurado
  (`github`, `gitlab`, `azure_devops`/`azuredevops` ou `bitbucket`) com proteção
  anti-SSRF e suporte aos hooks de teste `:github_http_fun` / `:gitlab_http_fun`.
  """
  @spec fetch_scm_file(String.t(), String.t(), String.t(), String.t(), map()) ::
          {:ok, binary()} | {:error, atom()}
  def fetch_scm_file(provider, repo, file_path, ref, env \\ System.get_env())
      when is_binary(provider) and is_binary(repo) and is_binary(file_path) and is_binary(ref) and
             is_map(env) do
    with :ok <- validate_safe_relative_json_path(file_path),
         :ok <- validate_safe_scm_ref(repo, ref) do
      case scm_connector_key(provider) do
        "github" -> fetch_github_raw(repo, file_path, ref, env)
        "gitlab" -> fetch_gitlab_raw(repo, file_path, ref, env)
        "azuredevops" -> fetch_azuredevops_raw(repo, file_path, ref, env)
        "bitbucket" -> fetch_bitbucket_raw(repo, file_path, ref, env)
        _ -> {:error, :invalid_provider}
      end
    end
  end

  # --- Private: Ref & Path Parsing ---

  defp normalize_public_provider("azuredevops"), do: "azure_devops"
  defp normalize_public_provider(p), do: p

  defp scm_connector_key("azure_devops"), do: "azuredevops"
  defp scm_connector_key(p), do: p

  defp split_target_and_ref(rest) when is_binary(rest) do
    if String.contains?(rest, ["\\", "%", <<0>>]) do
      {:error, :invalid_uses}
    else
      case String.split(rest, "@") do
        [only_target] ->
          if only_target == "", do: {:error, :invalid_uses}, else: {:missing_ref, only_target}

        [target, ref] ->
          if target == "" do
            {:error, :invalid_uses}
          else
            {:ok, target, ref}
          end

        _multiple_ats ->
          {:error, :invalid_uses}
      end
    end
  end

  defp parse_repo_and_file_path(target) when is_binary(target) do
    cond do
      String.starts_with?(target, "/") or String.ends_with?(target, "/") ->
        {:error, :invalid_uses}

      String.contains?(target, "//") ->
        case String.split(target, "//") do
          [raw_repo, raw_file_path] when raw_repo != "" and raw_file_path != "" ->
            with {:ok, repo} <- validate_repo_segments(raw_repo),
                 :ok <- validate_safe_relative_json_path(raw_file_path) do
              {:ok, repo, raw_file_path}
            else
              _ -> {:error, :invalid_uses}
            end

          _ ->
            {:error, :invalid_uses}
        end

      true ->
        segments = String.split(target, "/")

        case segments do
          [seg1, seg2 | rest_segments] when rest_segments != [] ->
            raw_repo = seg1 <> "/" <> seg2
            raw_file_path = Enum.join(rest_segments, "/")

            with {:ok, repo} <- validate_repo_segments(raw_repo),
                 :ok <- validate_safe_relative_json_path(raw_file_path) do
              {:ok, repo, raw_file_path}
            else
              _ -> {:error, :invalid_uses}
            end

          _ ->
            {:error, :invalid_uses}
        end
    end
  end

  defp validate_repo_segments(raw_repo) when is_binary(raw_repo) do
    segments = String.split(raw_repo, "/")

    valid? =
      length(segments) >= 2 and
        not String.contains?(raw_repo, "..") and
        Enum.all?(segments, fn seg ->
          seg not in ["", ".", ".."] and Regex.match?(@repo_segment_regex, seg)
        end)

    if valid?, do: {:ok, raw_repo}, else: {:error, :invalid_uses}
  end

  defp validate_safe_relative_json_path(path) when is_binary(path) do
    trimmed = String.trim(path)

    cond do
      trimmed == "" or byte_size(trimmed) > 255 ->
        {:error, :invalid_path}

      String.starts_with?(trimmed, "/") or String.ends_with?(trimmed, "/") ->
        {:error, :invalid_path}

      String.contains?(trimmed, ["\\", "%", <<0>>]) ->
        {:error, :invalid_path}

      not (String.ends_with?(trimmed, ".json") or String.ends_with?(trimmed, ".jsonc")) ->
        {:error, :invalid_path}

      true ->
        segments = String.split(trimmed, "/")

        if segments != [] and
             Enum.all?(segments, fn seg ->
               seg not in ["", ".", ".."] and Regex.match?(@path_segment_regex, seg)
             end) do
          :ok
        else
          {:error, :invalid_path}
        end
    end
  end

  defp validate_safe_scm_ref(repo, ref) when is_binary(repo) and is_binary(ref) do
    trimmed = String.trim(ref)

    if trimmed != "" and not String.starts_with?(trimmed, "-") and
         not String.contains?(trimmed, ["..", "@{", <<0>>]) and
         WallyWest.Scm.ref_ok?(repo, trimmed) do
      :ok
    else
      {:error, :invalid_revision}
    end
  end

  defp immutable_ref_ok(ref) when is_binary(ref) do
    trimmed = String.trim(ref)

    cond do
      trimmed == "" ->
        {:error, :unpinned_reusable_workflow}

      String.contains?(trimmed, ["..", "@{", <<0>>]) ->
        {:error, :invalid_uses}

      Regex.match?(@sha40_regex, trimmed) ->
        :ok

      Regex.match?(@semver_tag_regex, trimmed) ->
        :ok

      true ->
        {:error, :unpinned_reusable_workflow}
    end
  end

  # --- Private: Fetch + 60s ETS Cache ---

  defp fetch_cached_manifest(ref_meta, opts) do
    fetcher = Keyword.get(opts, :fetcher)
    bypass? = Keyword.get(opts, :bypass_cache, false) == true
    cache_scope = if is_function(fetcher, 1), do: {:custom, fetcher}, else: :scm

    cache_key =
      {cache_scope, ref_meta.provider, ref_meta.repo, ref_meta.file_path, ref_meta.ref}

    now_ms = System.monotonic_time(:millisecond)

    case not bypass? && lookup_cache(cache_key, now_ms) do
      {:hit, body} ->
        {:ok, body}

      _ ->
        raw_result =
          if is_function(fetcher, 1) do
            fetcher.(ref_meta)
          else
            fetch_from_scm_connector(ref_meta)
          end

        case raw_result do
          {:ok, body} when is_binary(body) ->
            if byte_size(body) > @max_remote_bytes do
              {:error, :wally_json_too_large}
            else
              put_cache(cache_key, body, now_ms + @cache_ttl_ms)
              {:ok, body}
            end

          {:ok, decoded} when is_map(decoded) ->
            encoded = Jason.encode!(decoded)
            put_cache(cache_key, encoded, now_ms + @cache_ttl_ms)
            {:ok, encoded}

          {:error, :unpinned_reusable_workflow} = err ->
            err

          {:error, :wally_json_too_large} = err ->
            err

          {:error, _reason} ->
            {:error, :reusable_workflow_fetch_failed}

          _ ->
            {:error, :reusable_workflow_fetch_failed}
        end
    end
  end

  defp ensure_cache_table do
    case :ets.whereis(@cache_table) do
      :undefined ->
        :ets.new(@cache_table, [:named_table, :public, :set, read_concurrency: true])

      _tid ->
        @cache_table
    end
  rescue
    ArgumentError -> @cache_table
  end

  defp lookup_cache(key, now_ms) do
    ensure_cache_table()

    case :ets.lookup(@cache_table, key) do
      [{^key, body, expires_at_ms}] when is_binary(body) and expires_at_ms > now_ms ->
        {:hit, body}

      [{^key, _body, _expired}] ->
        :ets.delete(@cache_table, key)
        :miss

      _ ->
        :miss
    end
  rescue
    ArgumentError -> :miss
  end

  defp put_cache(key, body, expires_at_ms) do
    ensure_cache_table()
    :ets.insert(@cache_table, {key, body, expires_at_ms})
    :ok
  rescue
    ArgumentError -> :ok
  end

  # --- Private: Remote Manifest Parsing & Sub-DAG Grafting ---

  defp parse_remote_manifest(raw_manifest) when is_binary(raw_manifest) do
    case WallyWest.Jsonc.decode(raw_manifest) do
      {:ok, decoded} when is_map(decoded) ->
        candidate =
          if is_map(decoded["pipeline"]) and is_list(get_in(decoded, ["pipeline", "steps"])) do
            decoded["pipeline"]
          else
            decoded
          end

        WallyWest.Contract.parse_pipeline(candidate)

      _ ->
        {:error, :invalid_wally_json}
    end
  end

  defp expand_nested_cross_repo_steps(steps, opts) when is_list(steps) do
    if Enum.any?(steps, fn s -> cross_repo_ref?(Map.get(s, :uses) || Map.get(s, "uses")) end) do
      pass1 =
        Enum.reduce_while(steps, {:ok, {[], %{}}}, fn step, {:ok, {acc, keymap}} ->
          uses = Map.get(step, :uses) || Map.get(step, "uses")

          if cross_repo_ref?(uses) do
            case expand_step(step, opts) do
              {:ok, inner_steps, term_keys} ->
                {:cont, {:ok, {acc ++ inner_steps, Map.put(keymap, step.key, term_keys)}}}

              {:error, _} = err ->
                {:halt, err}
            end
          else
            {:cont, {:ok, {acc ++ [step], keymap}}}
          end
        end)

      case pass1 do
        {:ok, {expanded, keymap}} ->
          rewritten =
            Enum.map(expanded, fn s ->
              needs =
                (Map.get(s, :needs) || [])
                |> Enum.flat_map(&Map.get(keymap, &1, [&1]))
                |> Enum.uniq()

              Map.put(s, :needs, needs)
            end)

          {:ok, rewritten}

        {:error, _} = err ->
          err
      end
    else
      {:ok, steps}
    end
  end

  defp graft_remote_workflow(caller_step, remote_pipeline, remote_steps) do
    caller_key = to_string(Map.get(caller_step, :key) || Map.get(caller_step, "key"))
    caller_needs = list_of_strings(Map.get(caller_step, :needs) || Map.get(caller_step, "needs"))

    caller_runs_on =
      list_of_strings(Map.get(caller_step, :runs_on) || Map.get(caller_step, "runs_on"))

    caller_if = Map.get(caller_step, :if) || Map.get(caller_step, "if") || "success"
    caller_allowed = derive_allowed_secrets(caller_step)
    input_env = build_input_env(Map.get(caller_step, :with) || Map.get(caller_step, "with"))
    remote_pipe_env = map_of_strings(Map.get(remote_pipeline, :env))

    caller_env =
      strip_input_env(map_of_strings(Map.get(caller_step, :env) || Map.get(caller_step, "env")))

    {ns_map, _used} =
      Enum.reduce(remote_steps, {%{}, MapSet.new()}, fn s, {m_acc, u_acc} ->
        ns_k = build_namespaced_key(caller_key, s.key, u_acc)
        {Map.put(m_acc, s.key, ns_k), MapSet.put(u_acc, ns_k)}
      end)

    expanded_steps =
      Enum.map(remote_steps, fn s ->
        ns_key = Map.fetch!(ns_map, s.key)
        orig_needs = Map.get(s, :needs) || []
        root_step? = orig_needs == []

        mapped_needs =
          if root_step? do
            caller_needs
          else
            orig_needs |> Enum.map(&Map.fetch!(ns_map, &1)) |> Enum.uniq()
          end

        step_env = map_of_strings(Map.get(s, :env))

        merged_env =
          remote_pipe_env
          |> Map.merge(caller_env)
          |> Map.merge(step_env)
          |> Map.merge(input_env)

        inner_allowed = Map.get(s, :allowed_secrets, :inherit)
        effective_allowed = intersect_allowed_secrets(caller_allowed, inner_allowed)

        inner_runs_on = list_of_strings(Map.get(s, :runs_on))
        effective_runs_on = if inner_runs_on != [], do: inner_runs_on, else: caller_runs_on

        effective_if =
          if root_step? and caller_if != "success" do
            caller_if
          else
            Map.get(s, :if, "success")
          end

        base =
          s
          |> Map.put(:key, ns_key)
          |> Map.put(:needs, mapped_needs)
          |> Map.put(:runs_on, effective_runs_on)
          |> Map.put(:if, effective_if)
          |> Map.put(:allowed_secrets, effective_allowed)

        if map_size(merged_env) > 0 do
          Map.put(base, :env, merged_env)
        else
          base
        end
      end)

    terminal_keys = compute_terminal_keys(expanded_steps)
    {:ok, expanded_steps, terminal_keys}
  end

  defp derive_allowed_secrets(caller_step) do
    raw =
      cond do
        Map.has_key?(caller_step, :secrets) -> Map.get(caller_step, :secrets)
        Map.has_key?(caller_step, "secrets") -> Map.get(caller_step, "secrets")
        Map.has_key?(caller_step, :allowed_secrets) -> Map.get(caller_step, :allowed_secrets)
        Map.has_key?(caller_step, "allowed_secrets") -> Map.get(caller_step, "allowed_secrets")
        true -> nil
      end

    case raw do
      nil -> :none
      [] -> :none
      :none -> :none
      "none" -> :none
      :inherit -> :inherit
      "inherit" -> :inherit
      list when is_list(list) -> list |> Enum.map(&to_string/1) |> Enum.uniq()
      _ -> :none
    end
  end

  defp intersect_allowed_secrets(:none, _inner), do: :none
  defp intersect_allowed_secrets(_outer, :none), do: :none
  defp intersect_allowed_secrets(:inherit, inner), do: inner
  defp intersect_allowed_secrets(outer, :inherit), do: outer

  defp intersect_allowed_secrets(outer, inner) when is_list(outer) and is_list(inner) do
    outer_set = MapSet.new(outer)

    case Enum.filter(inner, &MapSet.member?(outer_set, &1)) do
      [] -> :none
      common -> common
    end
  end

  defp build_input_env(with_map) when is_map(with_map) and not is_struct(with_map) do
    Enum.reduce(with_map, %{}, fn {k, v}, acc ->
      env_k = "WALLY_INPUT_" <> String.upcase(to_string(k))

      val_str =
        cond do
          is_binary(v) -> String.replace(v, <<0>>, "")
          v == true -> "true"
          v == false -> "false"
          is_integer(v) -> Integer.to_string(v)
          is_float(v) -> Float.to_string(v)
          true -> to_string(v)
        end

      Map.put(acc, env_k, val_str)
    end)
  end

  defp build_input_env(_), do: %{}

  defp strip_input_env(env_map) do
    Map.reject(env_map, fn {k, _v} -> String.starts_with?(k, "WALLY_INPUT_") end)
  end

  defp build_namespaced_key(caller_key, callee_key, used_keys) do
    candidate = "#{caller_key}__#{callee_key}"

    if String.length(candidate) <= 63 and Regex.match?(@step_key_regex, candidate) and
         not MapSet.member?(used_keys, candidate) do
      candidate
    else
      fallback_namespaced_key(caller_key, callee_key, used_keys, 0)
    end
  end

  defp fallback_namespaced_key(caller_key, callee_key, used_keys, salt) do
    hash =
      :crypto.hash(:sha256, "#{caller_key}__#{callee_key}:#{salt}")
      |> Base.encode16(case: :lower)
      |> binary_part(0, 8)

    prefix =
      caller_key
      |> String.slice(0, 52)
      |> String.trim_trailing("-")

    clean_prefix = if prefix == "", do: "wf", else: prefix
    candidate = "#{clean_prefix}__#{hash}"

    if MapSet.member?(used_keys, candidate) do
      fallback_namespaced_key(caller_key, callee_key, used_keys, salt + 1)
    else
      candidate
    end
  end

  defp compute_terminal_keys(steps) when is_list(steps) and steps != [] do
    all_keys = MapSet.new(steps, & &1.key)

    depended_upon =
      steps
      |> Enum.flat_map(&(Map.get(&1, :needs) || []))
      |> Enum.filter(&MapSet.member?(all_keys, &1))
      |> MapSet.new()

    terminals =
      steps
      |> Enum.map(& &1.key)
      |> Enum.reject(&MapSet.member?(depended_upon, &1))

    if terminals == [], do: [List.last(steps).key], else: terminals
  end

  # --- Private: 4-Provider Anti-SSRF SCM Blob Fetchers ---

  defp fetch_github_raw(repo, file_path, ref, env) do
    if match?({:ok, _}, WallyWest.Contract.parse_wally_file_path(file_path)) do
      case WallyWest.GithubApi.read_file(
             %{"repo" => repo, "path" => file_path, "ref" => ref},
             env
           ) do
        {:ok, %{"present" => true, "content" => body}} when is_binary(body) ->
          {:ok, body}

        {:ok, %{"present" => false}} ->
          {:error, :not_found}

        {:ok, %{"error" => "WALLY_JSON_TOO_LARGE"}} ->
          {:error, :wally_json_too_large}

        {:error, reason} ->
          {:error, reason}

        _ ->
          {:error, :reusable_workflow_fetch_failed}
      end
    else
      fetch_github_generic_contents(repo, file_path, ref, env)
    end
  end

  defp fetch_github_generic_contents(repo, file_path, ref, env) do
    with [owner, repo_name] <- String.split(repo, "/"),
         {:ok, base_url, token} <- resolve_connector("github", env),
         {:ok, api_base} <- WallyWest.GithubApi.api_base_url(base_url) do
      encoded_owner = URI.encode(owner, &URI.char_unreserved?/1)
      encoded_name = URI.encode(repo_name, &URI.char_unreserved?/1)

      encoded_path =
        file_path
        |> String.split("/", trim: true)
        |> Enum.map_join("/", fn seg -> URI.encode(seg, &URI.char_unreserved?/1) end)

      url =
        "#{api_base}/repos/#{encoded_owner}/#{encoded_name}/contents/#{encoded_path}?ref=#{URI.encode_www_form(ref)}"

      headers = [
        {~c"authorization", String.to_charlist("Bearer " <> token)},
        {~c"accept", ~c"application/vnd.github.raw+json"},
        {~c"x-github-api-version", ~c"2022-11-28"},
        {~c"user-agent", ~c"wally-west/1.1.0"}
      ]

      case perform_http_get(:github_http_fun, url, headers, "application/vnd.github.raw+json") do
        {:ok, 200, body} -> unwrap_github_raw_or_b64(body)
        {:ok, 404, _} -> {:error, :not_found}
        {:error, reason} -> {:error, reason}
        _ -> {:error, :github_unreachable}
      end
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :invalid_source}
    end
  end

  defp unwrap_github_raw_or_b64(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, %{"encoding" => "base64", "content" => b64} = map}
      when is_binary(b64) and not is_map_key(map, "steps") and not is_map_key(map, "blueprints") ->
        case Base.decode64(String.replace(b64, ~r/\s+/, "")) do
          {:ok, decoded} -> {:ok, decoded}
          :error -> {:error, :invalid_wally_json}
        end

      _ ->
        {:ok, body}
    end
  end

  defp fetch_gitlab_raw(repo, file_path, ref, env) do
    if match?({:ok, _}, WallyWest.Contract.parse_wally_file_path(file_path)) do
      case WallyWest.GitlabApi.read_blob(
             %{"repo" => repo, "path" => file_path, "ref" => ref},
             env
           ) do
        {:ok, %{"present" => true, "content" => body}} when is_binary(body) ->
          {:ok, body}

        {:ok, %{"present" => false}} ->
          {:error, :not_found}

        {:ok, %{"error" => "WALLY_JSON_TOO_LARGE"}} ->
          {:error, :wally_json_too_large}

        {:error, reason} ->
          {:error, reason}

        _ ->
          {:error, :reusable_workflow_fetch_failed}
      end
    else
      fetch_gitlab_generic_blob(repo, file_path, ref, env)
    end
  end

  defp fetch_gitlab_generic_blob(repo, file_path, ref, env) do
    with {:ok, base_url, token} <- resolve_connector("gitlab", env) do
      encoded_repo = URI.encode(repo, &URI.char_unreserved?/1)
      encoded_path = URI.encode(file_path, &URI.char_unreserved?/1)
      clean_base = String.trim_trailing(base_url, "/")

      url =
        "#{clean_base}/api/v4/projects/#{encoded_repo}/repository/files/#{encoded_path}/raw?ref=#{URI.encode_www_form(ref)}"

      headers = [
        {~c"PRIVATE-TOKEN", String.to_charlist(token)},
        {~c"accept", ~c"application/json"}
      ]

      case perform_http_get(:gitlab_http_fun, url, headers, "application/json") do
        {:ok, 200, body} -> {:ok, body}
        {:ok, 404, _} -> {:error, :not_found}
        {:error, reason} -> {:error, reason}
        _ -> {:error, :gitlab_unreachable}
      end
    end
  end

  defp fetch_azuredevops_raw(repo, file_path, ref, env) do
    with {:ok, base_url, token} <- resolve_connector("azuredevops", env),
         {:ok, prefix, repo_name} <- split_ado_repo(repo) do
      clean_base = String.trim_trailing(base_url, "/")
      version_type = if Regex.match?(@sha40_regex, ref), do: "commit", else: "tag"

      query =
        URI.encode_query(%{
          "path" => "/" <> file_path,
          "versionDescriptor.version" => ref,
          "versionDescriptor.versionType" => version_type,
          "api-version" => "7.1"
        })

      url =
        "#{clean_base}/#{prefix}/_apis/git/repositories/#{URI.encode(repo_name, &URI.char_unreserved?/1)}/items?#{query}"

      basic = Base.encode64(":" <> token)

      headers = [
        {~c"authorization", String.to_charlist("Basic " <> basic)},
        {~c"accept", ~c"application/octet-stream"}
      ]

      case perform_http_get(:azuredevops_http_fun, url, headers, "application/octet-stream") do
        {:ok, 200, body} -> {:ok, body}
        {:ok, 404, _} -> {:error, :not_found}
        {:error, reason} -> {:error, reason}
        _ -> {:error, :reusable_workflow_fetch_failed}
      end
    end
  end

  defp split_ado_repo(repo) do
    case String.split(repo, "/") do
      [org, project, repo_name] ->
        {:ok,
         URI.encode(org, &URI.char_unreserved?/1) <>
           "/" <> URI.encode(project, &URI.char_unreserved?/1), repo_name}

      [project, repo_name] ->
        {:ok, URI.encode(project, &URI.char_unreserved?/1), repo_name}

      _ ->
        {:error, :invalid_source}
    end
  end

  defp fetch_bitbucket_raw(repo, file_path, ref, env) do
    with [workspace, slug] <- String.split(repo, "/"),
         {:ok, base_url, token} <- resolve_connector("bitbucket", env) do
      api_base = derive_bitbucket_api_base(base_url)

      encoded_path =
        file_path
        |> String.split("/", trim: true)
        |> Enum.map_join("/", fn seg -> URI.encode(seg, &URI.char_unreserved?/1) end)

      url =
        "#{api_base}/repositories/#{URI.encode(workspace, &URI.char_unreserved?/1)}/#{URI.encode(slug, &URI.char_unreserved?/1)}/src/#{URI.encode(ref, &URI.char_unreserved?/1)}/#{encoded_path}"

      headers = [
        {~c"authorization", String.to_charlist("Bearer " <> token)},
        {~c"accept", ~c"application/json"}
      ]

      case perform_http_get(:bitbucket_http_fun, url, headers, "application/json") do
        {:ok, 200, body} -> {:ok, body}
        {:ok, 404, _} -> {:error, :not_found}
        {:error, reason} -> {:error, reason}
        _ -> {:error, :reusable_workflow_fetch_failed}
      end
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :invalid_source}
    end
  end

  defp derive_bitbucket_api_base(base_url) do
    clean = String.trim_trailing(String.trim(base_url), "/")
    %URI{scheme: scheme, host: host, port: port} = URI.parse(clean)

    if String.downcase(host || "") in ["bitbucket.org", "www.bitbucket.org"] do
      port_part =
        if is_integer(port) and port != URI.default_port(scheme || "https"),
          do: ":#{port}",
          else: ""

      "#{scheme || "https"}://api.bitbucket.org#{port_part}/2.0"
    else
      clean <> "/2.0"
    end
  end

  defp resolve_connector(provider, env) do
    case WallyWest.Integrations.resolve_scm_credentials(provider, env) do
      {:ok, base_url, token} when is_binary(base_url) and is_binary(token) ->
        case WallyWest.Integrations.validate_base_url(base_url) do
          {:ok, clean} -> {:ok, clean, token}
          {:error, reason} -> {:error, reason}
        end

      _ ->
        {:error, :connector_not_configured}
    end
  end

  defp perform_http_get(mock_env_key, url, headers, accept) do
    raw_resp =
      case Application.get_env(:wally_west, mock_env_key) do
        fun when is_function(fun, 1) ->
          fun.(%{
            method: :get,
            url: url,
            accept: accept,
            headers: %{},
            if_none_match: nil,
            timeout_ms: @http_timeout_ms
          })

        _ ->
          http_opts = [
            timeout: @http_timeout_ms,
            connect_timeout: @connect_timeout_ms,
            autoredirect: false
          ]

          case :httpc.request(:get, {String.to_charlist(url), headers}, http_opts,
                 body_format: :binary
               ) do
            {:ok, {{_http, status, _reason}, resp_headers, body}} when is_binary(body) ->
              {:ok, status, resp_headers, body}

            {:ok, {{_http, status, _reason}, resp_headers, []}} ->
              {:ok, status, resp_headers, ""}

            {:error, reason} ->
              {:error, reason}
          end
      end

    case raw_resp do
      {:ok, status, _hdrs, _body} when status in @redirect_statuses ->
        {:error, :reusable_workflow_fetch_failed}

      {:ok, status, _hdrs, body} when is_integer(status) and is_binary(body) ->
        if byte_size(body) > @max_remote_bytes do
          {:error, :wally_json_too_large}
        else
          {:ok, status, body}
        end

      {:error, reason} ->
        {:error, reason}

      _ ->
        {:error, :reusable_workflow_fetch_failed}
    end
  end

  defp list_of_strings(list) when is_list(list), do: Enum.map(list, &to_string/1)
  defp list_of_strings(_), do: []

  defp map_of_strings(m) when is_map(m) and not is_struct(m) do
    Map.new(m, fn {k, v} -> {to_string(k), to_string(v)} end)
  end

  defp map_of_strings(_), do: %{}
end
