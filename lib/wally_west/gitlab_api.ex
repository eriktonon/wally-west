defmodule WallyWest.GitlabApi do
  @moduledoc """
  Cliente GitLab somente leitura para o catálogo de projetos e o blob `.wally.json`.
  A URL sai exclusivamente do `base_url` já validado do conector. Redirect HTTP fica
  desligado. O path permitido é exatamente `.wally.json`. O token nunca entra no JSON.
  """

  @max_blob_bytes 65_536
  @max_catalog_bytes 262_144
  @max_commit_bytes 262_144
  @default_per_page 20
  @max_per_page 50
  @http_timeout_ms 8_000
  @connect_timeout_ms 3_000
  @allowed_blob_path ".wally.json"
  @redirect_statuses [301, 302, 303, 307, 308]

  def max_blob_bytes, do: @max_blob_bytes

  def list_projects(params \\ %{}, env \\ System.get_env())

  def list_projects(params, env) when is_map(params) and is_map(env) do
    with {:ok, page} <- parse_page(Map.get(params, "page") || Map.get(params, :page)),
         {:ok, per_page} <-
           parse_per_page(Map.get(params, "per_page") || Map.get(params, :per_page)),
         {:ok, search} <- parse_search(Map.get(params, "search") || Map.get(params, :search)),
         {:ok, base_url, token} <- gitlab_credentials(env) do
      query =
        URI.encode_query(%{
          "membership" => "true",
          "simple" => "true",
          "order_by" => "last_activity_at",
          "sort" => "desc",
          "page" => Integer.to_string(page),
          "per_page" => Integer.to_string(per_page),
          "search" => search
        })

      url = base_url <> "/api/v4/projects?" <> query

      case gitlab_get(url, token, @max_catalog_bytes) do
        {:ok, 200, headers, body} ->
          decode_project_page(body, headers, page)

        {:ok, status, _headers, _body} when status in [401, 403] ->
          {:error, :token_scope_insufficient}

        {:ok, status, _headers, _body} when status in @redirect_statuses ->
          {:error, :gitlab_redirect_blocked}

        {:ok, _status, _headers, _body} ->
          {:error, :gitlab_unreachable}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  def list_projects(_params, _env), do: {:error, :invalid_source}

  def read_blob(params \\ %{}, env \\ System.get_env())

  def read_blob(params, env) when is_map(params) and is_map(env) do
    repo_raw = Map.get(params, "repo") || Map.get(params, :repo)
    path_raw = Map.get(params, "path") || Map.get(params, :path) || @allowed_blob_path
    ref_raw = Map.get(params, "ref") || Map.get(params, :ref) || "main"

    with {:ok, repo} <- parse_repo(repo_raw),
         {:ok, path} <- WallyWest.Contract.parse_wally_file_path(path_raw),
         {:ok, ref} <- parse_ref(ref_raw),
         {:ok, base_url, token} <- gitlab_credentials(env) do
      encoded_repo = URI.encode(repo, &URI.char_unreserved?/1)
      encoded_path = encode_gitlab_file_path(path)
      encoded_ref = URI.encode_www_form(ref)

      url =
        base_url <>
          "/api/v4/projects/" <>
          encoded_repo <>
          "/repository/files/" <>
          encoded_path <>
          "/raw?ref=" <> encoded_ref

      case gitlab_get(url, token, @max_blob_bytes) do
        {:ok, 200, _headers, body} ->
          blob_present_payload(repo, ref, path, body)

        {:ok, 404, _headers, _body} ->
          {:ok,
           %{
             "repo" => repo,
             "ref" => ref,
             "path" => path,
             "present" => false
           }}

        {:ok, status, _headers, _body} when status in [401, 403] ->
          {:error, :token_scope_insufficient}

        {:ok, status, _headers, _body} when status in @redirect_statuses ->
          {:error, :gitlab_redirect_blocked}

        {:ok, _status, _headers, _body} ->
          {:error, :gitlab_unreachable}

        {:error, :wally_json_too_large} ->
          {:ok,
           %{
             "repo" => repo,
             "ref" => ref,
             "path" => path,
             "present" => true,
             "error" => "WALLY_JSON_TOO_LARGE"
           }}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  def read_blob(_params, _env), do: {:error, :invalid_source}

  def fetch_branch_head(params \\ %{}, env \\ System.get_env())

  def fetch_branch_head(params, env) when is_map(params) and is_map(env) do
    repo_raw = Map.get(params, "repo") || Map.get(params, :repo)
    branch_raw = Map.get(params, "branch") || Map.get(params, :branch) || "main"
    etag_raw = Map.get(params, "etag") || Map.get(params, :etag)
    clean_etag = sanitize_etag(etag_raw)

    with {:ok, repo} <- parse_repo(repo_raw),
         {:ok, branch} <- parse_ref(branch_raw),
         {:ok, base_url, token} <- gitlab_credentials(env) do
      encoded_repo = URI.encode(repo, &URI.char_unreserved?/1)
      encoded_branch = URI.encode(branch, &URI.char_unreserved?/1)

      url =
        base_url <>
          "/api/v4/projects/" <>
          encoded_repo <>
          "/repository/commits/" <>
          encoded_branch

      case gitlab_get(url, token, @max_commit_bytes, clean_etag) do
        {:ok, 304, _headers, _body} ->
          {:ok, :not_modified}

        {:ok, 200, resp_headers, body} ->
          decode_branch_head(body, resp_headers, repo, branch)

        {:ok, 404, _headers, _body} ->
          {:error, :branch_not_found}

        {:ok, status, _headers, _body} when status in [401, 403] ->
          {:error, :token_scope_insufficient}

        {:ok, status, _headers, _body} when status in @redirect_statuses ->
          {:error, :gitlab_redirect_blocked}

        {:ok, _status, _headers, _body} ->
          {:error, :gitlab_unreachable}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  def fetch_branch_head(_params, _env), do: {:error, :invalid_source}

  defp gitlab_credentials(env) do
    raw_url = configured_gitlab_url(env)

    case raw_url do
      url when is_binary(url) ->
        case WallyWest.Integrations.validate_base_url(url) do
          {:ok, clean} ->
            resolve_token_for(clean, env)

          {:error, reason} ->
            {:error, reason}
        end

      _ ->
        {:error, :connector_not_configured}
    end
  end

  defp resolve_token_for(clean_url, env) do
    case WallyWest.Integrations.resolve_scm_credentials("gitlab", env) do
      {:ok, base_url, token} when is_binary(base_url) and is_binary(token) ->
        if origin_tuple(base_url) == origin_tuple(clean_url) do
          {:ok, String.trim_trailing(base_url, "/"), token}
        else
          {:error, :ssrf_blocked_host}
        end

      _ ->
        {:error, :connector_not_configured}
    end
  end

  defp configured_gitlab_url(env) do
    case WallyWest.Integrations.get_integration("gitlab", env) do
      {:ok, %{"base_url" => url}} when is_binary(url) and url != "" ->
        url

      _ ->
        blank(Map.get(env, "WALLY_GITLAB_URL"))
    end
  end

  defp origin_tuple(url) when is_binary(url) do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(url)
    norm_scheme = String.downcase(scheme || "https")
    {norm_scheme, String.downcase(host || ""), port || URI.default_port(norm_scheme)}
  end

  defp gitlab_get(url, token, max_bytes, etag \\ nil)
       when is_binary(url) and is_binary(token) and is_integer(max_bytes) do
    extra_headers =
      if is_binary(etag) and etag != "" do
        %{"if-none-match" => etag}
      else
        %{}
      end

    result =
      case Application.get_env(:wally_west, :gitlab_http_fun) do
        fun when is_function(fun, 1) ->
          fun.(%{
            method: :get,
            url: url,
            headers: extra_headers,
            if_none_match: etag,
            timeout_ms: @http_timeout_ms
          })

        _ ->
          real_http_get(url, token, etag)
      end

    case result do
      {:ok, 304, headers, _body} ->
        {:ok, 304, normalize_headers(headers), ""}

      {:ok, status, headers, body} when is_integer(status) and is_binary(body) ->
        if byte_size(body) > max_bytes do
          {:error, :wally_json_too_large}
        else
          {:ok, status, normalize_headers(headers), body}
        end

      {:error, reason} ->
        {:error, normalize_http_error(reason)}

      _ ->
        {:error, :gitlab_unreachable}
    end
  end

  defp real_http_get(url, token, etag) do
    base_headers = [
      {~c"PRIVATE-TOKEN", String.to_charlist(token)},
      {~c"accept", ~c"application/json"}
    ]

    headers =
      if is_binary(etag) and etag != "" do
        base_headers ++ [{~c"if-none-match", String.to_charlist(etag)}]
      else
        base_headers
      end

    request = {String.to_charlist(url), headers}

    http_opts =
      WallyWest.Auth.Salus.http_opts_for_url(url, @http_timeout_ms, @connect_timeout_ms)

    case :httpc.request(:get, request, http_opts, body_format: :binary) do
      {:ok, {{_http, status, _reason}, resp_headers, body}} when is_binary(body) ->
        {:ok, status, resp_headers, body}

      {:ok, {{_http, status, _reason}, resp_headers, []}} ->
        {:ok, status, resp_headers, ""}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp decode_branch_head(body, resp_headers, repo, branch) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, %{} = decoded} ->
        sha = blank(decoded["id"])

        if is_binary(sha) and WallyWest.Scm.ref_ok?(repo, sha) do
          {:ok,
           %{
             "sha" => sha,
             "branch" => branch,
             "repo" => repo,
             "etag" => blank(resp_headers["etag"]),
             "author_name" => blank(decoded["author_name"]),
             "author_email" => blank(decoded["author_email"]),
             "changed_files" => nil
           }}
        else
          {:error, :gitlab_unreachable}
        end

      _ ->
        {:error, :gitlab_unreachable}
    end
  end

  defp sanitize_etag(etag) when is_binary(etag) do
    trimmed = String.trim(etag)

    if trimmed != "" and byte_size(trimmed) <= 512 and
         not String.contains?(trimmed, ["\r", "\n", <<0>>]) do
      trimmed
    else
      nil
    end
  end

  defp sanitize_etag(_), do: nil

  defp decode_project_page(body, headers, page) do
    case Jason.decode(body) do
      {:ok, list} when is_list(list) ->
        data =
          list
          |> Enum.map(&normalize_project/1)
          |> Enum.reject(&is_nil/1)

        {:ok,
         %{
           "data" => data,
           "page" => page,
           "next_page" => parse_next_page(headers),
           "total_pages" => parse_positive_header(headers, "x-total-pages"),
           "total" => parse_positive_header(headers, "x-total")
         }}

      _ ->
        {:error, :gitlab_unreachable}
    end
  end

  defp normalize_project(item) when is_map(item) do
    id = item["id"]
    path = item["path_with_namespace"]
    default_branch = blank(item["default_branch"]) || "main"
    web_url = item["web_url"]

    if is_integer(id) and is_binary(path) and WallyWest.Scm.ref_ok?(path, "main") do
      payload = %{
        "id" => id,
        "path_with_namespace" => path,
        "default_branch" => default_branch
      }

      if is_binary(web_url) and web_url != "" do
        Map.put(payload, "web_url", web_url)
      else
        payload
      end
    else
      nil
    end
  end

  defp normalize_project(_), do: nil

  defp blob_present_payload(repo, ref, path, body) when is_binary(body) do
    if byte_size(body) > @max_blob_bytes do
      {:ok,
       %{
         "repo" => repo,
         "ref" => ref,
         "path" => path,
         "present" => true,
         "error" => "WALLY_JSON_TOO_LARGE"
       }}
    else
      case WallyWest.Jsonc.decode_pipeline(body) do
        {:ok, decoded} when is_map(decoded) ->
          inner = decoded["pipeline"]

          candidate =
            if is_map(inner) and
                 (is_list(Map.get(inner, "steps")) or is_map(Map.get(inner, "jobs"))) do
              inner
            else
              decoded
            end

          case WallyWest.Contract.parse_pipeline(candidate) do
            {:ok, parsed} ->
              {:ok,
               %{
                 "repo" => repo,
                 "ref" => ref,
                 "path" => path,
                 "present" => true,
                 "content" => body,
                 "parsed" => parsed_to_json(parsed)
               }}

            {:error, reason} ->
              {:ok,
               %{
                 "repo" => repo,
                 "ref" => ref,
                 "path" => path,
                 "present" => true,
                 "content" => body,
                 "error" => "INVALID_WALLY_JSON",
                 "detail" => WallyWest.Contract.error_detail(reason)
               }}
          end

        _ ->
          {:ok,
           %{
             "repo" => repo,
             "ref" => ref,
             "path" => path,
             "present" => true,
             "content" => body,
             "error" => "INVALID_WALLY_JSON",
             "detail" => WallyWest.Contract.error_detail(:invalid_wally_json)
           }}
      end
    end
  end

  defp parsed_to_json(parsed) when is_map(parsed) do
    base = %{
      "name" => parsed.name,
      "steps" => Enum.map(parsed.steps, &step_to_json/1),
      "branches" => parsed.branches,
      "every_seconds" => parsed.every_seconds
    }

    base =
      case Map.get(parsed, :schedule) do
        %{cron: cron, timezone: timezone} when is_binary(cron) ->
          Map.put(base, "schedule", %{"cron" => cron, "timezone" => timezone})

        %{"cron" => cron} = schedule when is_binary(cron) ->
          Map.put(base, "schedule", schedule)

        _ ->
          base
      end

    base =
      case Map.get(parsed, :concurrency) do
        %{group: group, cancel_in_progress: flag} when is_binary(group) and is_boolean(flag) ->
          Map.put(base, "concurrency", %{"group" => group, "cancel_in_progress" => flag})

        _ ->
          base
      end

    base =
      case Map.get(parsed, :on) do
        on when is_map(on) and map_size(on) > 0 ->
          Map.put(base, "on", on)

        _ ->
          base
      end

    base =
      case Map.get(parsed, :keep_runs) do
        n when is_integer(n) -> Map.put(base, "keep_runs", n)
        _ -> base
      end

    base =
      case Map.get(parsed, :keep_days) do
        n when is_integer(n) -> Map.put(base, "keep_days", n)
        _ -> base
      end

    base =
      case Map.get(parsed, :env) do
        env when is_map(env) and map_size(env) > 0 -> Map.put(base, "env", env)
        _ -> base
      end

    base =
      case Map.get(parsed, :runs_on) do
        tags when is_list(tags) and tags != [] -> Map.put(base, "runs_on", tags)
        _ -> base
      end

    case Map.get(parsed, :acl) do
      %{read: read, operate: operate} = acl when is_map(acl) ->
        payload =
          %{}
          |> then(fn acc -> if is_list(read), do: Map.put(acc, "read", read), else: acc end)
          |> then(fn acc ->
            if is_list(operate), do: Map.put(acc, "operate", operate), else: acc
          end)

        if payload == %{}, do: base, else: Map.put(base, "acl", payload)

      _ ->
        base
    end
  end

  defp step_to_json(step) when is_map(step) do
    base = %{
      "key" => step.key,
      "name" => step.name,
      "commands" => step.commands,
      "needs" => step.needs,
      "timeout_seconds" => step.timeout_seconds,
      "if" => step.if,
      "continue_on_error" => step.continue_on_error,
      "paths" => step.paths,
      "approval" => step.approval
    }

    base =
      if is_binary(step.image) and step.image != "" do
        Map.put(base, "image", step.image)
      else
        base
      end

    base =
      case step.source do
        %{provider: provider, repo: repo, revision: revision} ->
          Map.put(base, "source", %{
            "provider" => provider,
            "repo" => repo,
            "revision" => revision
          })

        _ ->
          base
      end

    base =
      case Map.get(step, :cache) do
        %{key_files: key_files, paths: paths} when is_list(key_files) and is_list(paths) ->
          Map.put(base, "cache", %{"key_files" => key_files, "paths" => paths})

        _ ->
          base
      end

    base =
      case Map.get(step, :retry) do
        %{max: max, on: on} when is_integer(max) and is_list(on) ->
          Map.put(base, "retry", %{"max" => max, "on" => on})

        _ ->
          base
      end

    base =
      case Map.get(step, :max_log_bytes) do
        n when is_integer(n) and n >= 1024 ->
          Map.put(base, "max_log_bytes", n)

        _ ->
          base
      end

    base =
      case Map.get(step, :reports) do
        %{junit: globs} when is_list(globs) and globs != [] ->
          Map.put(base, "reports", %{"junit" => globs})

        _ ->
          base
      end

    base =
      case Map.get(step, :env) do
        env when is_map(env) and map_size(env) > 0 -> Map.put(base, "env", env)
        _ -> base
      end

    base =
      case Map.get(step, :runs_on) do
        tags when is_list(tags) and tags != [] -> Map.put(base, "runs_on", tags)
        _ -> base
      end

    case Map.get(step, :services) do
      services when is_list(services) and services != [] ->
        Map.put(base, "services", Enum.map(services, &service_to_json/1))

      _ ->
        base
    end
  end

  defp service_to_json(service) when is_map(service) do
    base = %{
      "alias" => Map.get(service, :alias) || Map.get(service, "alias"),
      "image" => Map.get(service, :image) || Map.get(service, "image")
    }

    case Map.get(service, :env) || Map.get(service, "env") do
      env when is_map(env) and map_size(env) > 0 ->
        Map.put(base, "env", Map.new(env, fn {k, v} -> {to_string(k), v} end))

      _ ->
        base
    end
  end

  defp service_to_json(_), do: %{}

  defp parse_page(nil), do: {:ok, 1}
  defp parse_page(""), do: {:ok, 1}

  defp parse_page(value) when is_integer(value) and value >= 1 and value <= 10_000,
    do: {:ok, value}

  defp parse_page(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {n, ""} when n >= 1 and n <= 10_000 -> {:ok, n}
      _ -> {:error, :invalid_source}
    end
  end

  defp parse_page(_), do: {:error, :invalid_source}

  defp parse_per_page(nil), do: {:ok, @default_per_page}
  defp parse_per_page(""), do: {:ok, @default_per_page}

  defp parse_per_page(value) when is_integer(value) and value >= 1 and value <= @max_per_page,
    do: {:ok, value}

  defp parse_per_page(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {n, ""} when n >= 1 and n <= @max_per_page -> {:ok, n}
      _ -> {:error, :invalid_source}
    end
  end

  defp parse_per_page(_), do: {:error, :invalid_source}

  defp parse_search(nil), do: {:ok, ""}

  defp parse_search(value) when is_binary(value) do
    trimmed = String.trim(value)

    cond do
      trimmed == "" ->
        {:ok, ""}

      String.length(trimmed) > 120 ->
        {:error, :invalid_source}

      String.match?(trimmed, ~r/[\x00-\x1f\x7f]/) ->
        {:error, :invalid_source}

      true ->
        {:ok, trimmed}
    end
  end

  defp parse_search(_), do: {:error, :invalid_source}

  defp parse_repo(repo) when is_binary(repo) do
    trimmed = repo |> String.trim() |> String.replace_suffix(".git", "")

    if trimmed != "" and WallyWest.Scm.ref_ok?(trimmed, "main") do
      {:ok, trimmed}
    else
      {:error, :invalid_source}
    end
  end

  defp parse_repo(_), do: {:error, :invalid_source}

  defp encode_gitlab_file_path(path) when is_binary(path) do
    path
    |> String.split("/", trim: true)
    |> Enum.map_join("%2F", fn seg ->
      case seg do
        "." <> rest -> "%2E" <> rest
        other -> other
      end
    end)
  end

  defp parse_ref(ref) when is_binary(ref) do
    trimmed = String.trim(ref)

    cond do
      trimmed == "" ->
        {:error, :invalid_revision}

      String.starts_with?(trimmed, "-") ->
        {:error, :invalid_revision}

      String.contains?(trimmed, "..") or String.contains?(trimmed, "@{") ->
        {:error, :invalid_revision}

      WallyWest.Scm.ref_ok?("repo", trimmed) ->
        {:ok, trimmed}

      true ->
        {:error, :invalid_revision}
    end
  end

  defp parse_ref(_), do: {:error, :invalid_revision}

  defp parse_next_page(headers), do: parse_positive_header(headers, "x-next-page")

  defp parse_positive_header(headers, key) when is_map(headers) and is_binary(key) do
    raw = Map.get(headers, key) || Map.get(headers, String.upcase(key)) || ""

    case Integer.parse(String.trim(to_string(raw))) do
      {n, ""} when n >= 1 -> n
      _ -> nil
    end
  end

  defp parse_positive_header(_, _), do: nil

  defp normalize_headers(headers) when is_map(headers) do
    Map.new(headers, fn {k, v} -> {String.downcase(to_string(k)), to_string(v)} end)
  end

  defp normalize_headers(headers) when is_list(headers) do
    Enum.reduce(headers, %{}, fn
      {k, v}, acc ->
        Map.put(acc, k |> to_string() |> String.downcase(), v |> to_string())

      _, acc ->
        acc
    end)
  end

  defp normalize_headers(_), do: %{}

  defp normalize_http_error(:wally_json_too_large), do: :wally_json_too_large
  defp normalize_http_error(:gitlab_redirect_blocked), do: :gitlab_redirect_blocked
  defp normalize_http_error(:token_scope_insufficient), do: :token_scope_insufficient
  defp normalize_http_error(_), do: :gitlab_unreachable

  defp blank(nil), do: nil

  defp blank(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  defp blank(_), do: nil
end
