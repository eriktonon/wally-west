defmodule WallyWest.ArtifactS3 do
  @moduledoc """
  Backend S3/MinIO opcional para artefatos, logs compactados e cache L2 distribuído.
  Só liga quando `WALLY_ARTIFACT_S3_ENDPOINT`, bucket e credenciais estão preenchidos.
  Sem essas variáveis nenhuma chamada de rede sai deste módulo.

  Uploads e downloads de arquivos operam em streaming de `64 KiB` (`0` buffer de arquivo
  inteiro na RAM do BEAM) e URLs pré-assinadas AWS SigV4 (`TTL <= 300s`) permitem que
  runners remotos/efêmeros transfiram direto com o S3 sem jamais receber chaves mestras.
  Credencial nunca entra em log.
  """

  require Logger

  @chunk_bytes 65_536
  @timeout_ms 15_000
  @stream_timeout_ms 60_000
  @connect_timeout_ms 5_000
  @max_list_pages 100
  @default_max_stream_bytes 536_870_912
  @max_presign_ttl_seconds 300
  @empty_hash "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

  def enabled? do
    match?({:ok, _}, config())
  end

  @doc """
  Envia um arquivo do disco para o S3 em chunks de `64 KiB` via `:gen_tcp` / `:ssl`,
  calculando primeiro o `SHA-256` em streaming sem carregar o arquivo inteiro na memória.
  """
  def put_file(object_key, file_path)
      when is_binary(object_key) and object_key != "" and is_binary(file_path) do
    case config() do
      {:ok, cfg} ->
        do_stream_put_file(cfg, object_key, file_path)

      :disabled ->
        :ok
    end
  end

  def put_file(_, _), do: {:error, :invalid_key}

  def stream_put_file(object_key, file_path), do: put_file(object_key, file_path)

  @doc """
  Envia um binário pequeno em memória (ex.: sidecars `.sha256`).
  """
  def put_binary(object_key, binary)
      when is_binary(object_key) and object_key != "" and is_binary(binary) do
    case config() do
      {:ok, cfg} ->
        request(cfg, :put, object_key, binary, "")

      :disabled ->
        :ok
    end
  end

  def put_binary(_, _), do: {:error, :invalid_key}

  @doc """
  Consulta existência e tamanho em bytes de um objeto no S3 via `HEAD`.
  """
  def head_object(object_key) when is_binary(object_key) and object_key != "" do
    case config() do
      {:ok, cfg} ->
        url = object_url(cfg, object_key, "")
        headers = signed_headers(cfg, :head, object_key, "", "")

        http_opts = [
          timeout: @timeout_ms,
          connect_timeout: @connect_timeout_ms,
          autoredirect: false
        ]

        case :httpc.request(:head, {String.to_charlist(url), headers}, http_opts,
               body_format: :binary
             ) do
          {:ok, {{_http, status, _reason}, resp_headers, _resp_body}}
          when status in 200..299 ->
            {:ok, %{size_bytes: parse_content_length(resp_headers, 0)}}

          {:ok, {{_http, 404, _reason}, _resp_headers, _resp_body}} ->
            {:error, :not_found}

          {:ok, {{_http, 405, _reason}, _resp_headers, _resp_body}} ->
            stream_count_object(cfg, object_key)

          {:ok, {{_http, status, _reason}, _resp_headers, _resp_body}} ->
            Logger.warning("artifact s3 head failed status=#{status}")
            {:error, {:http, status}}

          {:error, reason} ->
            Logger.warning("artifact s3 head failed status=#{safe_reason(reason)}")
            {:error, reason}
        end

      :disabled ->
        {:error, :disabled}
    end
  end

  def head_object(_), do: {:error, :invalid_key}

  @doc """
  Faz download em streaming (`:httpc` `stream: :self`) direto para `dest_path`
  sem alocar o objeto inteiro na heap do BEAM, validando o teto `max_bytes`
  e calculando o `SHA-256` incrementalmente.
  """
  def stream_get_to_file(object_key, dest_path, max_bytes \\ @default_max_stream_bytes)

  def stream_get_to_file(object_key, dest_path, max_bytes)
      when is_binary(object_key) and object_key != "" and is_binary(dest_path) and
             dest_path != "" and is_integer(max_bytes) and max_bytes > 0 do
    case config() do
      {:ok, cfg} ->
        do_stream_get_to_file(cfg, object_key, dest_path, max_bytes)

      :disabled ->
        {:error, :disabled}
    end
  end

  def stream_get_to_file(_, _, _), do: {:error, :invalid_key}

  def get_object(object_key) when is_binary(object_key) and object_key != "" do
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

  @doc """
  Gera URL pré-assinada AWS SigV4 query-string (`X-Amz-Algorithm=AWS4-HMAC-SHA256`,
  `UNSIGNED-PAYLOAD`, `TTL` estritamente limitado a `1..300` segundos) sem expor
  nenhuma credencial secreta.

  Se `WALLY_ARTIFACT_S3_PUBLIC_ENDPOINT` estiver configurado e for válido via
  `parse_endpoint/1`, assina o header `host` e monta a URL com o endpoint público.
  """
  def presign_url(method, object_key, opts \\ [])

  def presign_url(method, object_key, opts)
      when method in [:put, :get, :head] and is_binary(object_key) and object_key != "" and
             is_list(opts) do
    if String.contains?(object_key, <<0>>) do
      {:error, :invalid_key}
    else
      case config() do
        :disabled ->
          :disabled

        {:ok, cfg} ->
          endpoint = resolve_public_endpoint(cfg)
          ttl = clamp_presign_ttl(Keyword.get(opts, :expires_in, @max_presign_ttl_seconds))
          now = Keyword.get(opts, :now) || DateTime.utc_now()
          amz_date = Calendar.strftime(now, "%Y%m%dT%H%M%SZ")
          date = Calendar.strftime(now, "%Y%m%d")
          host = host_header(endpoint)
          http_method = method |> Atom.to_string() |> String.upcase()

          canonical_uri =
            endpoint_base_path(endpoint) <>
              "/" <> uri_encode(cfg.bucket) <> encode_key_path(object_key)

          scope = "#{date}/#{cfg.region}/s3/aws4_request"
          credential = "#{cfg.access}/#{scope}"

          canonical_query =
            [
              {"X-Amz-Algorithm", "AWS4-HMAC-SHA256"},
              {"X-Amz-Credential", credential},
              {"X-Amz-Date", amz_date},
              {"X-Amz-Expires", Integer.to_string(ttl)},
              {"X-Amz-SignedHeaders", "host"}
            ]
            |> Enum.sort_by(&elem(&1, 0))
            |> Enum.map_join("&", fn {k, v} -> uri_encode(k) <> "=" <> uri_encode(v) end)

          canonical_headers = "host:#{host}\n"
          signed_headers_str = "host"

          canonical_request =
            http_method <>
              "\n" <>
              canonical_uri <>
              "\n" <>
              canonical_query <>
              "\n" <>
              canonical_headers <>
              "\n" <>
              signed_headers_str <>
              "\nUNSIGNED-PAYLOAD"

          string_to_sign =
            "AWS4-HMAC-SHA256\n#{amz_date}\n#{scope}\n#{sha256_hex(canonical_request)}"

          signature =
            cfg.secret
            |> signing_key(date, cfg.region)
            |> hmac(string_to_sign)
            |> Base.encode16(case: :lower)

          url =
            "#{endpoint.scheme}://#{host}#{canonical_uri}?#{canonical_query}&X-Amz-Signature=#{signature}"

          {:ok,
           %{
             "url" => url,
             "method" => http_method,
             "expires_in" => ttl,
             "object_key" => object_key
           }}
      end
    end
  end

  def presign_url(method, _object_key, _opts) when method not in [:put, :get, :head] do
    {:error, :invalid_method}
  end

  def presign_url(_, _, _), do: {:error, :invalid_key}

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

  # --- Streaming PUT (64 KiB chunks over :gen_tcp / :ssl) ---

  defp do_stream_put_file(cfg, object_key, file_path) do
    with {:ok, %File.Stat{type: :regular, size: size}} <- File.lstat(file_path),
         {:ok, payload_hash} <- sha256_file_stream(file_path, size) do
      endpoint = cfg.endpoint
      scheme = endpoint.scheme || "http"
      connect_host = strip_ipv6_brackets(endpoint.host || "127.0.0.1")
      default_port = if scheme == "https", do: 443, else: 80
      port = endpoint.port || default_port

      canonical_uri =
        endpoint_base_path(endpoint) <>
          "/" <> uri_encode(cfg.bucket) <> encode_key_path(object_key)

      header_pairs = signed_header_pairs(cfg, :put, object_key, payload_hash, "")

      case open_socket(scheme, connect_host, port) do
        {:ok, transport, sock} ->
          try do
            req_head = [
              "PUT ",
              canonical_uri,
              " HTTP/1.1\r\n",
              Enum.map(header_pairs, fn {k, v} -> [k, ": ", v, "\r\n"] end),
              "content-type: application/octet-stream\r\n",
              "content-length: ",
              Integer.to_string(size),
              "\r\n",
              "connection: close\r\n\r\n"
            ]

            with :ok <- socket_send(transport, sock, req_head),
                 :ok <- pump_file_to_socket(transport, sock, file_path, size),
                 {:ok, status} <- read_http_response_status(transport, sock, "") do
              cond do
                status in 200..299 ->
                  {:ok, ""}

                status == 404 ->
                  {:error, :not_found}

                true ->
                  Logger.warning("artifact s3 put failed status=#{status}")
                  {:error, {:http, status}}
              end
            else
              {:error, reason} ->
                Logger.warning("artifact s3 put failed status=#{safe_reason(reason)}")
                {:error, reason}
            end
          after
            close_socket(transport, sock)
          end

        {:error, reason} ->
          Logger.warning("artifact s3 put failed status=#{safe_reason(reason)}")
          {:error, reason}
      end
    else
      {:ok, %File.Stat{}} ->
        {:error, :invalid_file}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp sha256_file_stream(_file_path, 0), do: {:ok, @empty_hash}

  defp sha256_file_stream(file_path, _size) do
    hash =
      file_path
      |> File.stream!(@chunk_bytes)
      |> Enum.reduce(:crypto.hash_init(:sha256), fn chunk, ctx ->
        :crypto.hash_update(ctx, chunk)
      end)
      |> :crypto.hash_final()
      |> Base.encode16(case: :lower)

    {:ok, hash}
  rescue
    _ -> {:error, :enoent}
  end

  defp open_socket("https", host, port) do
    ssl_opts =
      [
        :binary,
        {:active, false},
        {:packet, :raw},
        {:nodelay, true}
      ] ++ :httpc.ssl_verify_host_options(true)

    case :ssl.connect(String.to_charlist(host), port, ssl_opts, @connect_timeout_ms) do
      {:ok, sock} -> {:ok, :ssl, sock}
      {:error, reason} -> {:error, reason}
    end
  end

  defp open_socket(_http, host, port) do
    tcp_opts = [
      :binary,
      {:active, false},
      {:packet, :raw},
      {:nodelay, true}
    ]

    case :gen_tcp.connect(String.to_charlist(host), port, tcp_opts, @connect_timeout_ms) do
      {:ok, sock} -> {:ok, :tcp, sock}
      {:error, reason} -> {:error, reason}
    end
  end

  defp close_socket(:ssl, sock), do: _ = :ssl.close(sock)
  defp close_socket(:tcp, sock), do: _ = :gen_tcp.close(sock)

  defp socket_send(:ssl, sock, data), do: :ssl.send(sock, data)
  defp socket_send(:tcp, sock, data), do: :gen_tcp.send(sock, data)

  defp socket_recv(:ssl, sock, len, timeout), do: :ssl.recv(sock, len, timeout)
  defp socket_recv(:tcp, sock, len, timeout), do: :gen_tcp.recv(sock, len, timeout)

  defp pump_file_to_socket(_transport, _sock, _file_path, 0), do: :ok

  defp pump_file_to_socket(transport, sock, file_path, expected_bytes) do
    case :file.open(file_path, [:read, :raw, :binary]) do
      {:ok, io} ->
        try do
          do_pump_chunks(transport, sock, io, expected_bytes)
        after
          _ = :file.close(io)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp do_pump_chunks(_transport, _sock, _io, 0), do: :ok

  defp do_pump_chunks(transport, sock, io, remaining) when remaining > 0 do
    to_read = min(@chunk_bytes, remaining)

    case :file.read(io, to_read) do
      {:ok, chunk} when is_binary(chunk) and byte_size(chunk) > 0 ->
        case socket_send(transport, sock, chunk) do
          :ok -> do_pump_chunks(transport, sock, io, remaining - byte_size(chunk))
          {:error, _} = err -> err
        end

      :eof ->
        {:error, :unexpected_eof}

      {:error, _} = err ->
        err
    end
  end

  defp read_http_response_status(transport, sock, acc) when byte_size(acc) < 16_384 do
    case :binary.split(acc, "\r\n\r\n") do
      [head_block, rest] ->
        case parse_status_line(head_block) do
          {:ok, 100} ->
            read_http_response_status(transport, sock, rest)

          {:ok, status} ->
            {:ok, status}

          {:error, _} = err ->
            err
        end

      [_incomplete] ->
        case socket_recv(transport, sock, 0, @stream_timeout_ms) do
          {:ok, chunk} ->
            read_http_response_status(transport, sock, acc <> chunk)

          {:error, :closed} ->
            parse_status_line(acc)

          {:error, _} = err ->
            err
        end
    end
  end

  defp read_http_response_status(_, _, _), do: {:error, :header_too_large}

  defp parse_status_line(raw) when is_binary(raw) do
    case :binary.split(raw, "\r\n") do
      [status_line | _] ->
        case Regex.run(~r/\AHTTP\/1\.[01]\s+(\d{3})\b/, status_line) do
          [_, code_str] -> {:ok, String.to_integer(code_str)}
          _ -> {:error, :bad_response}
        end

      _ ->
        {:error, :bad_response}
    end
  end

  # --- Streaming GET to File (:httpc stream: :self) ---

  defp do_stream_get_to_file(cfg, object_key, dest_path, max_bytes) do
    url = object_url(cfg, object_key, "")
    headers = signed_headers(cfg, :get, object_key, "", "")

    http_opts = [
      timeout: @stream_timeout_ms,
      connect_timeout: @connect_timeout_ms,
      autoredirect: false
    ]

    req_opts = [
      sync: false,
      stream: :self,
      body_format: :binary
    ]

    case :httpc.request(:get, {String.to_charlist(url), headers}, http_opts, req_opts) do
      {:ok, req_id} ->
        await_stream_get(req_id, dest_path, max_bytes)

      {:error, reason} ->
        Logger.warning("artifact s3 stream_get failed status=#{safe_reason(reason)}")
        {:error, reason}
    end
  end

  defp await_stream_get(req_id, dest_path, max_bytes) do
    receive do
      {:http, {^req_id, :stream_start, resp_headers}} ->
        case parse_optional_content_length(resp_headers) do
          len when is_integer(len) and len > max_bytes ->
            _ = :httpc.cancel_request(req_id)
            {:error, :too_large}

          _ ->
            parent_dir = Path.dirname(dest_path)
            _ = File.mkdir_p(parent_dir)

            tmp_path =
              Path.join(
                parent_dir,
                "." <>
                  Path.basename(dest_path) <>
                  ".s3part-" <> Integer.to_string(System.unique_integer([:positive]))
              )

            case :file.open(tmp_path, [:write, :raw, :exclusive, :binary]) do
              {:ok, io} ->
                _ = :file.change_mode(String.to_charlist(tmp_path), 0o600)
                hash_ctx = :crypto.hash_init(:sha256)
                consume_stream_get_chunks(req_id, io, tmp_path, dest_path, hash_ctx, 0, max_bytes)

              {:error, reason} ->
                _ = :httpc.cancel_request(req_id)
                {:error, reason}
            end
        end

      {:http, {^req_id, {{_ver, status, _}, _resp_headers, body}}}
      when status in 200..299 and is_binary(body) ->
        if byte_size(body) > max_bytes do
          {:error, :too_large}
        else
          write_atomic_complete_body(dest_path, body)
        end

      {:http, {^req_id, {{_ver, 404, _}, _resp_headers, _body}}} ->
        {:error, :not_found}

      {:http, {^req_id, {{_ver, status, _}, _resp_headers, _body}}} ->
        Logger.warning("artifact s3 stream_get failed status=#{status}")
        {:error, {:http, status}}

      {:http, {^req_id, {:error, reason}}} ->
        Logger.warning("artifact s3 stream_get failed status=#{safe_reason(reason)}")
        {:error, reason}
    after
      @stream_timeout_ms ->
        _ = :httpc.cancel_request(req_id)
        {:error, :timeout}
    end
  end

  defp consume_stream_get_chunks(req_id, io, tmp_path, dest_path, hash_ctx, acc_bytes, max_bytes) do
    receive do
      {:http, {^req_id, :stream, chunk}} when is_binary(chunk) ->
        next_bytes = acc_bytes + byte_size(chunk)

        if next_bytes > max_bytes do
          _ = :httpc.cancel_request(req_id)
          _ = :file.close(io)
          _ = File.rm(tmp_path)
          {:error, :too_large}
        else
          case :file.write(io, chunk) do
            :ok ->
              next_hash = :crypto.hash_update(hash_ctx, chunk)

              consume_stream_get_chunks(
                req_id,
                io,
                tmp_path,
                dest_path,
                next_hash,
                next_bytes,
                max_bytes
              )

            {:error, reason} ->
              _ = :httpc.cancel_request(req_id)
              _ = :file.close(io)
              _ = File.rm(tmp_path)
              {:error, reason}
          end
        end

      {:http, {^req_id, :stream_end, _headers}} ->
        _ = :file.close(io)
        sha256 = hash_ctx |> :crypto.hash_final() |> Base.encode16(case: :lower)

        case finalize_downloaded_file(tmp_path, dest_path) do
          :ok ->
            {:ok, %{size_bytes: acc_bytes, sha256: sha256}}

          {:error, reason} ->
            _ = File.rm(tmp_path)
            {:error, reason}
        end

      {:http, {^req_id, {:error, reason}}} ->
        _ = :file.close(io)
        _ = File.rm(tmp_path)
        {:error, reason}
    after
      @stream_timeout_ms ->
        _ = :httpc.cancel_request(req_id)
        _ = :file.close(io)
        _ = File.rm(tmp_path)
        {:error, :timeout}
    end
  end

  defp write_atomic_complete_body(dest_path, body) do
    parent_dir = Path.dirname(dest_path)
    _ = File.mkdir_p(parent_dir)

    tmp_path =
      Path.join(
        parent_dir,
        "." <>
          Path.basename(dest_path) <>
          ".s3part-" <> Integer.to_string(System.unique_integer([:positive]))
      )

    case :file.open(tmp_path, [:write, :raw, :exclusive, :binary]) do
      {:ok, io} ->
        _ = :file.change_mode(String.to_charlist(tmp_path), 0o600)
        write_res = :file.write(io, body)
        _ = :file.close(io)

        with :ok <- write_res,
             :ok <- finalize_downloaded_file(tmp_path, dest_path) do
          {:ok, %{size_bytes: byte_size(body), sha256: sha256_hex(body)}}
        else
          {:error, reason} ->
            _ = File.rm(tmp_path)
            {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp finalize_downloaded_file(tmp_path, dest_path) do
    case File.lstat(dest_path) do
      {:ok, %File.Stat{type: type}} when type not in [:regular] ->
        {:error, :invalid_dest}

      _ ->
        case :file.rename(String.to_charlist(tmp_path), String.to_charlist(dest_path)) do
          :ok ->
            _ = :file.change_mode(String.to_charlist(dest_path), 0o644)
            :ok

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  defp stream_count_object(cfg, object_key) do
    url = object_url(cfg, object_key, "")
    headers = signed_headers(cfg, :get, object_key, "", "")

    http_opts = [
      timeout: @stream_timeout_ms,
      connect_timeout: @connect_timeout_ms,
      autoredirect: false
    ]

    case :httpc.request(:get, {String.to_charlist(url), headers}, http_opts,
           sync: false,
           stream: :self,
           body_format: :binary
         ) do
      {:ok, req_id} ->
        await_stream_count(req_id, 0)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp await_stream_count(req_id, acc_bytes) do
    receive do
      {:http, {^req_id, :stream_start, resp_headers}} ->
        case parse_optional_content_length(resp_headers) do
          len when is_integer(len) and len >= 0 ->
            _ = :httpc.cancel_request(req_id)
            {:ok, %{size_bytes: len}}

          _ ->
            await_stream_count(req_id, 0)
        end

      {:http, {^req_id, :stream, chunk}} when is_binary(chunk) ->
        await_stream_count(req_id, acc_bytes + byte_size(chunk))

      {:http, {^req_id, :stream_end, _headers}} ->
        {:ok, %{size_bytes: acc_bytes}}

      {:http, {^req_id, {{_ver, status, _}, _hdrs, body}}}
      when status in 200..299 and is_binary(body) ->
        {:ok, %{size_bytes: byte_size(body)}}

      {:http, {^req_id, {{_ver, 404, _}, _hdrs, _body}}} ->
        {:error, :not_found}

      {:http, {^req_id, {{_ver, status, _}, _hdrs, _body}}} ->
        {:error, {:http, status}}

      {:http, {^req_id, {:error, reason}}} ->
        {:error, reason}
    after
      @timeout_ms ->
        _ = :httpc.cancel_request(req_id)
        {:error, :timeout}
    end
  end

  defp parse_content_length(headers, default) do
    case parse_optional_content_length(headers) do
      len when is_integer(len) and len >= 0 -> len
      _ -> default
    end
  end

  defp parse_optional_content_length(headers) when is_list(headers) do
    Enum.find_value(headers, nil, fn
      {k, v} ->
        key = k |> to_string() |> String.trim() |> String.downcase()

        if key == "content-length" do
          case v |> to_string() |> String.trim() |> Integer.parse() do
            {n, ""} when n >= 0 -> n
            _ -> nil
          end
        else
          nil
        end

      _ ->
        nil
    end)
  end

  defp parse_optional_content_length(_), do: nil

  # --- Endpoint & Config ---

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

  defp resolve_public_endpoint(cfg) do
    raw =
      case Application.get_env(:wally_west, :artifact_s3_public_endpoint) do
        val when is_binary(val) and val != "" -> String.trim(val)
        _ -> env_trim("WALLY_ARTIFACT_S3_PUBLIC_ENDPOINT")
      end

    case raw do
      ep when is_binary(ep) and ep != "" ->
        case parse_endpoint(ep) do
          {:ok, uri} -> uri
          :error -> cfg.endpoint
        end

      _ ->
        cfg.endpoint
    end
  end

  defp clamp_presign_ttl(n) when is_integer(n) do
    n |> max(1) |> min(@max_presign_ttl_seconds)
  end

  defp clamp_presign_ttl(_), do: @max_presign_ttl_seconds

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

  defp endpoint_base_path(%URI{path: path}) when is_binary(path) do
    trimmed = String.trim_trailing(path, "/")
    if trimmed == "", do: "", else: trimmed
  end

  defp endpoint_base_path(_), do: ""

  defp encode_key_path(""), do: ""

  defp encode_key_path(object_key) do
    encoded =
      object_key
      |> String.split("/")
      |> Enum.map_join("/", &uri_encode/1)

    "/" <> encoded
  end

  defp signed_headers(cfg, method, object_key, body, query) do
    payload_hash = if method == :put, do: sha256_hex(body), else: @empty_hash

    cfg
    |> signed_header_pairs(method, object_key, payload_hash, query)
    |> Enum.map(fn {k, v} -> {String.to_charlist(k), String.to_charlist(v)} end)
  end

  defp signed_header_pairs(cfg, method, object_key, payload_hash, query) do
    now = DateTime.utc_now()
    amz_date = Calendar.strftime(now, "%Y%m%dT%H%M%SZ")
    date = Calendar.strftime(now, "%Y%m%d")
    host = host_header(cfg.endpoint)

    canonical_uri =
      endpoint_base_path(cfg.endpoint) <>
        "/" <> uri_encode(cfg.bucket) <> encode_key_path(object_key)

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
      {"host", host},
      {"x-amz-date", amz_date},
      {"x-amz-content-sha256", payload_hash},
      {"authorization", authorization}
    ]
  end

  defp host_header(%URI{} = uri) do
    default_port = if uri.scheme == "https", do: 443, else: 80

    formatted_host =
      if is_binary(uri.host) and String.contains?(uri.host, ":") and
           not String.starts_with?(uri.host, "[") do
        "[#{uri.host}]"
      else
        uri.host
      end

    if is_integer(uri.port) and uri.port != default_port do
      "#{formatted_host}:#{uri.port}"
    else
      formatted_host
    end
  end

  defp strip_ipv6_brackets(host) when is_binary(host) do
    host
    |> String.trim_leading("[")
    |> String.trim_trailing("]")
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
