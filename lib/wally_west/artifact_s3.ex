defmodule WallyWest.ArtifactS3 do
  @moduledoc """
  Backend S3/MinIO opcional para artefatos. Só liga quando
  `WALLY_ARTIFACT_S3_ENDPOINT`, bucket e credenciais estão preenchidos.
  Sem essas variáveis nenhuma chamada de rede sai deste módulo.
  Credencial nunca entra em log.
  """

  require Logger

  @timeout_ms 15_000
  @connect_timeout_ms 5_000
  @max_list_pages 100
  @empty_hash "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

  def enabled? do
    match?({:ok, _}, config())
  end

  def put_file(object_key, file_path)
      when is_binary(object_key) and is_binary(file_path) do
    with {:ok, cfg} <- config(),
         {:ok, body} <- File.read(file_path) do
      request(cfg, :put, object_key, body, "")
    else
      :disabled -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  def put_file(_, _), do: {:error, :invalid_key}

  def get_object(object_key) when is_binary(object_key) do
    case config() do
      {:ok, cfg} ->
        case request(cfg, :get, object_key, "", "") do
          {:ok, body} when is_binary(body) -> {:ok, body}
          other -> other
        end

      :disabled ->
        {:error, :disabled}
    end
  end

  def get_object(_), do: {:error, :invalid_key}

  def delete_run(trigger_id) when is_binary(trigger_id) do
    case config() do
      :disabled ->
        :ok

      {:ok, cfg} ->
        prefix = trigger_id <> "/"

        case list_keys(cfg, prefix) do
          {:ok, keys} ->
            Enum.each(keys, fn key ->
              _ = request(cfg, :delete, key, "", "")
            end)

            :ok

          {:error, reason} ->
            Logger.warning("artifact s3 list failed status=#{safe_reason(reason)}")
            :ok
        end
    end
  end

  def delete_run(_), do: :ok

  defp config do
    endpoint = env_trim("WALLY_ARTIFACT_S3_ENDPOINT")
    bucket = env_trim("WALLY_ARTIFACT_S3_BUCKET")
    access = env_trim("WALLY_ARTIFACT_S3_ACCESS_KEY")
    secret = env_trim("WALLY_ARTIFACT_S3_SECRET_KEY")
    region = env_trim("WALLY_ARTIFACT_S3_REGION") || "us-east-1"

    cond do
      is_nil(endpoint) and is_nil(bucket) and is_nil(access) and is_nil(secret) ->
        :disabled

      is_nil(endpoint) or is_nil(bucket) or is_nil(access) or is_nil(secret) ->
        :disabled

      true ->
        case parse_endpoint(endpoint) do
          {:ok, uri} ->
            {:ok,
             %{
               endpoint: uri,
               bucket: bucket,
               access: access,
               secret: secret,
               region: region
             }}

          :error ->
            :disabled
        end
    end
  end

  def parse_endpoint(endpoint) when is_binary(endpoint) do
    if Regex.match?(~r/[\x00-\x20\x7F]/, endpoint) do
      :error
    else
      uri = URI.parse(endpoint)

      if uri.scheme in ["http", "https"] and is_binary(uri.host) and uri.host != "" and
           is_nil(uri.userinfo) and not metadata_host?(uri.host) do
        {:ok, uri}
      else
        :error
      end
    end
  end

  def parse_endpoint(_), do: :error

  defp metadata_host?(raw_host) when is_binary(raw_host) do
    clean =
      raw_host
      |> String.trim()
      |> String.trim_leading("[")
      |> String.trim_trailing("]")
      |> String.trim_trailing(".")
      |> String.downcase()

    cond do
      clean in [
        "",
        "metadata.google.internal",
        "metadata.goog",
        "metadata",
        "instance-data",
        "169.254.169.254",
        "100.100.100.200",
        "fd00:ec2::254"
      ] ->
        true

      String.ends_with?(clean, ".metadata.google.internal") ->
        true

      true ->
        case :inet.parse_address(String.to_charlist(clean)) do
          {:ok, ip} -> metadata_ip?(ip)
          _ -> false
        end
    end
  end

  defp metadata_ip?({169, 254, _, _}), do: true
  defp metadata_ip?({100, 100, 100, 200}), do: true
  defp metadata_ip?({0xFD00, 0x0EC2, 0, 0, 0, 0, 0, 0x0254}), do: true

  defp metadata_ip?({0, 0, 0, 0, 0, 0xFFFF, hi, lo}) do
    metadata_ip?({
      Bitwise.bsr(hi, 8),
      Bitwise.band(hi, 0xFF),
      Bitwise.bsr(lo, 8),
      Bitwise.band(lo, 0xFF)
    })
  end

  defp metadata_ip?({0, 0, 0, 0, 0, 0, hi, lo}) when {hi, lo} not in [{0, 0}, {0, 1}] do
    metadata_ip?({
      Bitwise.bsr(hi, 8),
      Bitwise.band(hi, 0xFF),
      Bitwise.bsr(lo, 8),
      Bitwise.band(lo, 0xFF)
    })
  end

  defp metadata_ip?(_), do: false

  defp env_trim(name) do
    case System.get_env(name) do
      val when is_binary(val) ->
        trimmed = String.trim(val)
        if trimmed == "", do: nil, else: trimmed

      _ ->
        nil
    end
  end

  defp list_keys(cfg, prefix) do
    list_keys_page(cfg, prefix, nil, 1, [])
  end

  defp list_keys_page(_cfg, _prefix, _token, page, acc) when page > @max_list_pages do
    {:ok, Enum.uniq(acc)}
  end

  defp list_keys_page(cfg, prefix, token, page, acc) do
    query =
      case token do
        t when is_binary(t) and t != "" ->
          "continuation-token=" <>
            uri_encode(t) <> "&list-type=2&prefix=" <> uri_encode(prefix)

        _ ->
          "list-type=2&prefix=" <> uri_encode(prefix)
      end

    case request(cfg, :get, "", "", query) do
      {:ok, body} when is_binary(body) ->
        keys =
          ~r/<Key>([^<]+)<\/Key>/
          |> Regex.scan(body)
          |> Enum.map(fn [_, key] -> xml_unescape(key) end)
          |> Enum.filter(&String.starts_with?(&1, prefix))

        next_acc = acc ++ keys
        truncated? = Regex.match?(~r/<IsTruncated>\s*true\s*<\/IsTruncated>/i, body)
        next_token = extract_continuation_token(body)

        if truncated? and is_binary(next_token) and next_token != "" and next_token != token do
          list_keys_page(cfg, prefix, next_token, page + 1, next_acc)
        else
          {:ok, Enum.uniq(next_acc)}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp extract_continuation_token(body) when is_binary(body) do
    case Regex.run(~r/<NextContinuationToken>([^<]+)<\/NextContinuationToken>/, body) do
      [_, raw] -> raw |> xml_unescape() |> String.trim()
      _ -> nil
    end
  end

  defp request(cfg, method, object_key, body, query) do
    url = object_url(cfg, object_key, query)
    headers = signed_headers(cfg, method, object_key, body, query)
    payload = if method == :put, do: body, else: ""

    http_opts = [
      timeout: @timeout_ms,
      connect_timeout: @connect_timeout_ms,
      autoredirect: false
    ]

    request_tuple =
      case method do
        :put ->
          {String.to_charlist(url), headers, ~c"application/octet-stream", payload}

        _ ->
          {String.to_charlist(url), headers}
      end

    case :httpc.request(method, request_tuple, http_opts, body_format: :binary) do
      {:ok, {{_http, status, _reason}, _resp_headers, resp_body}}
      when status in 200..299 and is_binary(resp_body) ->
        {:ok, resp_body}

      {:ok, {{_http, 404, _reason}, _resp_headers, _resp_body}} ->
        {:error, :not_found}

      {:ok, {{_http, status, _reason}, _resp_headers, _resp_body}} ->
        Logger.warning("artifact s3 #{method} failed status=#{status}")
        {:error, {:http, status}}

      {:error, reason} ->
        Logger.warning("artifact s3 #{method} failed status=#{safe_reason(reason)}")
        {:error, reason}
    end
  end

  defp object_url(cfg, object_key, query) do
    base = String.trim_trailing(URI.to_string(cfg.endpoint), "/")
    path = "/" <> uri_encode(cfg.bucket) <> encode_key_path(object_key)
    url = base <> path
    if query == "", do: url, else: url <> "?" <> query
  end

  defp encode_key_path(""), do: ""

  defp encode_key_path(object_key) do
    encoded =
      object_key
      |> String.split("/")
      |> Enum.map_join("/", &uri_encode/1)

    "/" <> encoded
  end

  defp signed_headers(cfg, method, object_key, body, query) do
    now = DateTime.utc_now()
    amz_date = Calendar.strftime(now, "%Y%m%dT%H%M%SZ")
    date = Calendar.strftime(now, "%Y%m%d")
    payload_hash = if method == :put, do: sha256_hex(body), else: @empty_hash
    host = host_header(cfg.endpoint)
    canonical_uri = "/" <> uri_encode(cfg.bucket) <> encode_key_path(object_key)

    canonical_headers =
      "host:#{host}\nx-amz-content-sha256:#{payload_hash}\nx-amz-date:#{amz_date}\n"

    signed = "host;x-amz-content-sha256;x-amz-date"

    canonical_request =
      String.upcase(Atom.to_string(method)) <>
        "\n" <>
        canonical_uri <>
        "\n" <>
        query <>
        "\n" <>
        canonical_headers <>
        "\n" <>
        signed <>
        "\n" <>
        payload_hash

    scope = "#{date}/#{cfg.region}/s3/aws4_request"

    string_to_sign =
      "AWS4-HMAC-SHA256\n#{amz_date}\n#{scope}\n#{sha256_hex(canonical_request)}"

    signature =
      cfg.secret
      |> signing_key(date, cfg.region)
      |> hmac(string_to_sign)
      |> Base.encode16(case: :lower)

    authorization =
      "AWS4-HMAC-SHA256 Credential=#{cfg.access}/#{scope}, SignedHeaders=#{signed}, Signature=#{signature}"

    [
      {~c"host", String.to_charlist(host)},
      {~c"x-amz-date", String.to_charlist(amz_date)},
      {~c"x-amz-content-sha256", String.to_charlist(payload_hash)},
      {~c"authorization", String.to_charlist(authorization)}
    ]
  end

  defp host_header(%URI{} = uri) do
    default_port = if uri.scheme == "https", do: 443, else: 80

    if is_integer(uri.port) and uri.port != default_port do
      "#{uri.host}:#{uri.port}"
    else
      uri.host
    end
  end

  defp signing_key(secret, date, region) do
    ("AWS4" <> secret)
    |> hmac(date)
    |> hmac(region)
    |> hmac("s3")
    |> hmac("aws4_request")
  end

  defp hmac(key, data), do: :crypto.mac(:hmac, :sha256, key, data)

  defp sha256_hex(data) do
    :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)
  end

  defp uri_encode(value) when is_binary(value) do
    value
    |> :binary.bin_to_list()
    |> Enum.map_join(fn
      c when c in ?A..?Z or c in ?a..?z or c in ?0..?9 or c in [?-, ?., ?_, ?~] ->
        <<c>>

      c ->
        "%" <> Base.encode16(<<c>>, case: :upper)
    end)
  end

  defp xml_unescape(value) do
    value
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&quot;", "\"")
    |> String.replace("&apos;", "'")
    |> String.replace("&amp;", "&")
  end

  defp safe_reason(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp safe_reason({:http, status}) when is_integer(status), do: Integer.to_string(status)
  defp safe_reason(_), do: "error"
end
