defmodule WallyWest.GithubApi do
  @moduledoc """
  Cliente GitHub somente leitura para catálogo de repositórios (`GET /user/repos`)
  e leitura de `.wally.json` / monorepo (`GET /repos/:owner/:repo/contents/:path?ref=:ref`).
  A URL sai exclusivamente do `base_url` validado do conector (anti-SSRF). Redirect HTTP
  fica desligado. O token nunca entra no JSON retornado nem no payload de `:github_http_fun`.
  """

  @max_blob_bytes 65_536
  @max_catalog_bytes 262_144
  @max_commit_bytes 4_194_304
  @default_per_page 20
  @max_per_page 50
  @http_timeout_ms 8_000
  @connect_timeout_ms 3_000
  @default_blob_path ".wally.json"
  @redirect_statuses [301, 302, 303, 307, 308]

  def max_blob_bytes, do: @max_blob_bytes

  def api_base_url(base_url) when is_binary(base_url) do
    clean = String.trim_trailing(String.trim(base_url), "/")
    %URI{scheme: scheme, host: host, port: port, path: path} = URI.parse(clean)
    down_host = String.downcase(host || "")

    derived =
      cond do
        down_host in ["github.com", "www.github.com"] ->
          port_part =
            if is_integer(port) and port != URI.default_port(scheme || "https") do
              ":#{port}"
            else
              ""
            end

          "#{scheme || "https"}://api.github.com#{port_part}"

        down_host == "api.github.com" ->
          clean

        is_binary(path) and String.ends_with?(path, "/api/v3") ->
          clean

        true ->
          clean <> "/api/v3"
      end

    WallyWest.Integrations.validate_base_url(derived)
  end

  def api_base_url(_), do: {:error, :invalid_base_url}

  def list_repos(params \\ %{}, env \\ System.get_env())

  def list_repos(params, env) when is_map(params) and is_map(env) do
    with {:ok, page} <- parse_page(Map.get(params, "page") || Map.get(params, :page)),
         {:ok, per_page} <-
           parse_per_page(Map.get(params, "per_page") || Map.get(params, :per_page)),
         {:ok, search} <- parse_search(Map.get(params, "search") || Map.get(params, :search)),
         {:ok, api_base, token} <- github_credentials(env) do
      query =
        URI.encode_query(%{
          "sort" => "updated",
          "direction" => "desc",
          "affiliation" => "owner,collaborator,organization_member",
          "page" => Integer.to_string(page),
          "per_page" => Integer.to_string(per_page)
        })

      url = api_base <> "/user/repos?" <> query

      case github_get(url, token, @max_catalog_bytes, "application/vnd.github+json") do
        {:ok, 200, headers, body} ->
          decode_repo_page(body, headers, page, search)

        {:ok, status, _headers, _body} when status in [401, 403] ->
          {:error, :token_scope_insufficient}

        {:ok, status, _headers, _body} when status in @redirect_statuses ->
          {:error, :github_redirect_blocked}

        {:ok, _status, _headers, _body} ->
          {:error, :github_unreachable}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  def list_repos(_params, _env), do: {:error, :invalid_source}

  def read_file(params \\ %{}, env \\ System.get_env())

  def read_file(params, env) when is_map(params) and is_map(env) do
    repo_raw = Map.get(params, "repo") || Map.get(params, :repo)
    path_raw = Map.get(params, "path") || Map.get(params, :path) || @default_blob_path
    ref_raw = Map.get(params, "ref") || Map.get(params, :ref) || "main"

    with {:ok, owner, repo_name, repo} <- parse_owner_repo(repo_raw),
         {:ok, path} <- WallyWest.Contract.parse_wally_file_path(path_raw),
         {:ok, ref} <- parse_ref(ref_raw),
         {:ok, api_base, token} <- github_credentials(env) do
      encoded_owner = URI.encode(owner, &URI.char_unreserved?/1)
      encoded_name = URI.encode(repo_name, &URI.char_unreserved?/1)

      encoded_path =
        path
        |> String.split("/", trim: true)
        |> Enum.map_join("/", fn seg -> URI.encode(seg, &URI.char_unreserved?/1) end)

      encoded_ref = URI.encode_www_form(ref)

      url =
        api_base <>
          "/repos/" <>
          encoded_owner <>
          "/" <>
          encoded_name <>
          "/contents/" <>
          encoded_path <>
          "?ref=" <> encoded_ref

      case github_get(url, token, @max_blob_bytes, "application/vnd.github.raw+json") do
        {:ok, 200, _headers, body} ->
          unwrap_github_contents(repo, ref, path, body)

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
          {:error, :github_redirect_blocked}

        {:ok, _status, _headers, _body} ->
          {:error, :github_unreachable}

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

  def read_file(_params, _env), do: {:error, :invalid_source}

  def fetch_branch_head(params \\ %{}, env \\ System.get_env())

  def fetch_branch_head(params, env) when is_map(params) and is_map(env) do
    repo_raw = Map.get(params, "repo") || Map.get(params, :repo)
    branch_raw = Map.get(params, "branch") || Map.get(params, :branch) || "main"
    etag_raw = Map.get(params, "etag") || Map.get(params, :etag)
    clean_etag = sanitize_etag(etag_raw)

    with {:ok, owner, repo_name, repo} <- parse_owner_repo(repo_raw),
         {:ok, branch} <- parse_ref(branch_raw),
         {:ok, api_base, token} <- github_credentials(env) do
      encoded_owner = URI.encode(owner, &URI.char_unreserved?/1)
      encoded_name = URI.encode(repo_name, &URI.char_unreserved?/1)
      encoded_branch = URI.encode(branch, &URI.char_unreserved?/1)

      url =
        api_base <>
          "/repos/" <>
          encoded_owner <>
          "/" <>
          encoded_name <>
          "/commits/" <>
          encoded_branch

      case github_get(
             url,
             token,
             @max_commit_bytes,
             "application/vnd.github+json",
             clean_etag
           ) do
        {:ok, 304, _headers, _body} ->
          {:ok, :not_modified}

        {:ok, 200, resp_headers, body} ->
          decode_branch_head(body, resp_headers, repo, branch)

        {:ok, 404, _headers, _body} ->
          {:error, :branch_not_found}

        {:ok, status, _headers, _body} when status in [401, 403] ->
          {:error, :token_scope_insufficient}

        {:ok, status, _headers, _body} when status in @redirect_statuses ->
          {:error, :github_redirect_blocked}

        {:ok, _status, _headers, _body} ->
          {:error, :github_unreachable}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  def fetch_branch_head(_params, _env), do: {:error, :invalid_source}

  defp github_credentials(env) do
    raw_url = configured_github_url(env)

    case WallyWest.Integrations.validate_base_url(raw_url) do
      {:ok, clean} ->
        case WallyWest.Integrations.resolve_scm_credentials("github", env) do
          {:ok, base_url, token} when is_binary(base_url) and is_binary(token) ->
            if origin_tuple(base_url) == origin_tuple(clean) do
              case api_base_url(base_url) do
                {:ok, api_base} -> {:ok, api_base, token}
                {:error, reason} -> {:error, reason}
              end
            else
              {:error, :ssrf_blocked_host}
            end

          _ ->
            {:error, :connector_not_configured}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp configured_github_url(env) do
    case WallyWest.Integrations.get_integration("github", env) do
      {:ok, %{"base_url" => url}} when is_binary(url) and url != "" ->
        url

      _ ->
        blank(Map.get(env, "WALLY_GITHUB_URL")) || "https://github.com"
    end
  end

  defp origin_tuple(url) when is_binary(url) do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(url)
    norm_scheme = String.downcase(scheme || "https")
    {norm_scheme, String.downcase(host || ""), port || URI.default_port(norm_scheme)}
  end

  defp github_get(url, token, max_bytes, accept, etag \\ nil)
       when is_binary(url) and is_binary(token) and is_integer(max_bytes) do
    extra_headers =
      if is_binary(etag) and etag != "" do
        %{"if-none-match" => etag}
      else
        %{}
      end

    result =
      case Application.get_env(:wally_west, :github_http_fun) do
        fun when is_function(fun, 1) ->
          fun.(%{
            method: :get,
            url: url,
            accept: accept,
            headers: extra_headers,
            if_none_match: etag,
            timeout_ms: @http_timeout_ms
          })

        _ ->
          real_http_get(url, token, accept, etag)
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
        {:error, :github_unreachable}
    end
  end

  defp real_http_get(url, token, accept, etag) do
    base_headers = [
      {~c"authorization", String.to_charlist("Bearer " <> token)},
      {~c"accept", String.to_charlist(accept)},
      {~c"x-github-api-version", ~c"2022-11-28"},
      {~c"user-agent", ~c"wally-west/1.2.2"}
    ]

    headers =
      if is_binary(etag) and etag != "" do
        base_headers ++ [{~c"if-none-match", String.to_charlist(etag)}]
      else
        base_headers
      end

    request = {String.to_charlist(url), headers}

    http_opts = [
      timeout: @http_timeout_ms,
      connect_timeout: @connect_timeout_ms,
      autoredirect: false
    ]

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
        sha = blank(decoded["sha"])

        if is_binary(sha) and WallyWest.Scm.ref_ok?(repo, sha) do
          {:ok,
           %{
             "sha" => sha,
             "branch" => branch,
             "repo" => repo,
             "etag" => blank(resp_headers["etag"]),
             "author_login" => blank(get_in(decoded, ["author", "login"])),
             "author_name" => blank(get_in(decoded, ["commit", "author", "name"])),
             "author_email" => blank(get_in(decoded, ["commit", "author", "email"])),
             "changed_files" => extract_commit_filenames(decoded["files"])
           }}
        else
          {:error, :github_unreachable}
        end

      _ ->
        {:error, :github_unreachable}
    end
  end

  defp extract_commit_filenames(files) when is_list(files) do
    files
    |> Enum.flat_map(fn
      %{} = item ->
        [blank(item["filename"]), blank(item["previous_filename"])]
        |> Enum.reject(&is_nil/1)

      _ ->
        []
    end)
    |> Enum.uniq()
  end

  defp extract_commit_filenames(_), do: nil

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

  defp decode_repo_page(body, headers, page, search) do
    case Jason.decode(body) do
      {:ok, list} when is_list(list) ->
        needle = String.downcase(search)

        data =
          list
          |> Enum.map(&normalize_repo/1)
          |> Enum.reject(&is_nil/1)
          |> Enum.filter(fn item ->
            needle == "" or String.contains?(String.downcase(item["full_name"]), needle)
          end)

        {:ok,
         %{
           "data" => data,
           "page" => page,
           "next_page" => parse_next_page_from_link(headers, page)
         }}

      _ ->
        {:error, :github_unreachable}
    end
  end

  defp normalize_repo(item) when is_map(item) do
    id = item["id"]
    full_name = item["full_name"]
    default_branch = blank(item["default_branch"]) || "main"
    html_url = blank(item["html_url"]) || blank(item["web_url"])

    if is_integer(id) and is_binary(full_name) and WallyWest.Scm.ref_ok?(full_name, "main") do
      payload = %{
        "id" => id,
        "full_name" => full_name,
        "path_with_namespace" => full_name,
        "default_branch" => default_branch,
        "private" => item["private"] == true
      }

      if is_binary(html_url) do
        payload
        |> Map.put("html_url", html_url)
        |> Map.put("web_url", html_url)
      else
        payload
      end
    else
      nil
    end
  end

  defp normalize_repo(_), do: nil

  defp unwrap_github_contents(repo, ref, path, body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, list} when is_list(list) ->
        {:ok,
         %{
           "repo" => repo,
           "ref" => ref,
           "path" => path,
           "present" => false
         }}

      {:ok, %{"encoding" => "base64", "content" => b64} = envelope}
      when is_binary(b64) and not is_map_key(envelope, "steps") ->
        clean_b64 = String.replace(b64, ~r/\s+/, "")

        case Base.decode64(clean_b64) do
          {:ok, decoded_raw} ->
            blob_present_payload(repo, ref, path, decoded_raw)

          :error ->
            {:ok,
             %{
               "repo" => repo,
               "ref" => ref,
               "path" => path,
               "present" => true,
               "error" => "INVALID_WALLY_JSON"
             }}
        end

      _ ->
        blob_present_payload(repo, ref, path, body)
    end
  end

  defp blob_present_payload(repo, ref, path, raw_body) when is_binary(raw_body) do
    if byte_size(raw_body) > @max_blob_bytes do
      {:ok,
       %{
         "repo" => repo,
         "ref" => ref,
         "path" => path,
         "present" => true,
         "error" => "WALLY_JSON_TOO_LARGE"
       }}
    else
      case WallyWest.Jsonc.decode_pipeline(raw_body) do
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
                 "content" => raw_body,
                 "parsed" => WallyWest.Contract.to_json(parsed)
               }}

            {:error, reason} ->
              {:ok,
               %{
                 "repo" => repo,
                 "ref" => ref,
                 "path" => path,
                 "present" => true,
                 "content" => raw_body,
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
             "content" => raw_body,
             "error" => "INVALID_WALLY_JSON",
             "detail" => WallyWest.Contract.error_detail(:invalid_wally_json)
           }}
      end
    end
  end

  defp parse_owner_repo(repo) when is_binary(repo) do
    trimmed = repo |> String.trim() |> String.replace_suffix(".git", "")

    case String.split(trimmed, "/", parts: 3) do
      [owner, name] when owner != "" and name != "" ->
        if WallyWest.Scm.ref_ok?(trimmed, "main") do
          {:ok, owner, name, trimmed}
        else
          {:error, :invalid_source}
        end

      _ ->
        {:error, :invalid_source}
    end
  end

  defp parse_owner_repo(_), do: {:error, :invalid_source}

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

  defp parse_next_page_from_link(headers, current_page) when is_map(headers) do
    link = Map.get(headers, "link") || ""

    if String.contains?(link, "rel=\"next\"") do
      case Regex.run(~r/[?&]page=(\d+)[^>]*>;\s*rel="next"/, link) do
        [_, raw_n] ->
          case Integer.parse(raw_n) do
            {n, ""} when n >= 1 -> n
            _ -> current_page + 1
          end

        _ ->
          current_page + 1
      end
    else
      nil
    end
  end

  defp parse_next_page_from_link(_, _), do: nil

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
  defp normalize_http_error(:github_redirect_blocked), do: :github_redirect_blocked
  defp normalize_http_error(:token_scope_insufficient), do: :token_scope_insufficient
  defp normalize_http_error(_), do: :github_unreachable

  defp blank(nil), do: nil

  defp blank(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  defp blank(_), do: nil
end
