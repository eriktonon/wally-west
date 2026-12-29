defmodule WallyWest.PluginGateway do
  @moduledoc """
  Gateway autenticado e IP-pinned `/api/v1/x/:id/*path` (ADR-119 §8, Emendas E-01, E-02, E-11, E-12, E-16).
  Executa no processo da requisição Bandit (nunca no GenServer `PluginHost`).
  """

  import Plug.Conn

  @allowed_methods ~w(GET HEAD POST PUT PATCH DELETE)
  @max_request_body_bytes 1_048_576
  @max_response_body_bytes 4 * 1024 * 1024
  @body_read_timeout_ms 10_000
  @max_query_bytes 4_096

  @content_type_regex ~r/\A[A-Za-z0-9!#$&^_.+-]+\/[A-Za-z0-9!#$&^_.+-]+(; ?[A-Za-z0-9_-]+=("[^"\r\n]*"|[A-Za-z0-9!#$&^_.+-]+))*\z/
  @idempotency_key_regex ~r/\A[A-Za-z0-9_-]{1,64}\z/
  @traceparent_regex ~r/\A[0-9a-f]{2}-[0-9a-f]{32}-[0-9a-f]{16}-[0-9a-f]{2}\z/
  @query_chars_regex ~r/\A[A-Za-z0-9\-._~%!$&'()*+,;=:@\/?]*\z/

  @allowed_response_content_types MapSet.new([
                                    "application/json",
                                    "text/plain",
                                    "text/csv",
                                    "image/png",
                                    "image/jpeg",
                                    "image/webp",
                                    "application/octet-stream"
                                  ])

  @passthrough_resp_headers ~w(etag content-language retry-after cache-control)

  @doc """
  Processa uma requisição de gateway `/api/v1/x/:id/*path` após autenticação e autorização
  do usuário (que ocorrem ANTES de `read_body`, E-12).
  """
  def forward(conn, ctx, plugin_id, path_segments)
      when is_binary(plugin_id) and is_list(path_segments) do
    start_ms = System.monotonic_time(:millisecond)

    cond do
      WallyWest.PluginHost.disabled_by_env?() ->
        send_gw_error(conn, 404, "plugin_not_found", "SDK de plugins desabilitado")

      has_wally_hop?(conn) ->
        send_gw_error(conn, 508, "plugin_gateway_loop", "loop de gateway detectado (X-Wally-Hop)")

      conn.method not in @allowed_methods ->
        send_gw_error(conn, 405, "method_not_allowed", "método HTTP não permitido no gateway")

      ctx.method == "plugin_key" ->
        send_gw_error(conn, 403, "plugin_scope_denied", "plugin_key não pode chamar o gateway")

      true ->
        do_forward(conn, ctx, plugin_id, path_segments, start_ms)
    end
  end

  defp do_forward(conn, ctx, plugin_id, path_segments, start_ms) do
    case WallyWest.PluginHost.get_record(plugin_id) do
      :error ->
        send_gw_error(conn, 404, "plugin_not_found", "plugin não encontrado")

      {:ok, %{"state" => state}} when state != "enabled" ->
        send_gw_error(conn, 503, "plugin_disabled", "plugin desabilitado")

      {:ok, %{"manifest" => %{"backend" => nil}}} ->
        send_gw_error(conn, 404, "plugin_not_found", "plugin não possui backend configurado")

      {:ok, rec} ->
        sub = WallyWest.PluginSts.opaque_sub(ctx)

        with :ok <- check_rate_limit(plugin_id, sub),
             :ok <- check_breaker(plugin_id),
             {:ok, target_url} <-
               build_target_url(
                 rec["manifest"]["backend"]["url"],
                 path_segments,
                 conn.query_string
               ),
             {:ok, req_headers} <- build_upstream_headers(conn, plugin_id),
             :ok <- WallyWest.PluginHost.acquire_inflight(plugin_id) do
          try do
            with {:ok, body, conn} <- read_bounded_body(conn),
                 {:ok, issued} <- WallyWest.PluginSts.issue_token(ctx, rec) do
              :ok =
                WallyWest.PluginHost.record_delegation(
                  issued.jti,
                  plugin_id,
                  ctx_snapshot(ctx),
                  issued.perms,
                  issued.exp
                )

              final_headers =
                [
                  {"x-wally-plugin-token", issued.token},
                  {"x-wally-plugin-id", plugin_id} | req_headers
                ]

              allow_priv? =
                WallyWest.PluginHttp.allow_private_env?() and is_map(rec["backend_ack"])

              timeout_ms = get_in(rec, ["manifest", "backend", "timeout_ms"]) || 15_000
              method_atom = method_to_atom(conn.method)

              res =
                WallyWest.PluginHttp.request(method_atom, target_url, final_headers, body,
                  timeout_ms: timeout_ms,
                  connect_timeout_ms: 2_000,
                  max_response_bytes: @max_response_body_bytes,
                  allow_private: allow_priv?
                )

              handle_upstream_result(conn, plugin_id, sub, res, start_ms)
            else
              {:error, :gateway_request_too_large} ->
                send_gw_error(
                  conn,
                  413,
                  "gateway_request_too_large",
                  "corpo da requisição excede 1 MiB"
                )

              {:error, :body_read_timeout} ->
                send_gw_error(conn, 408, "bad_request", "timeout ao ler corpo da requisição")

              {:error, :forbidden} ->
                send_gw_error(conn, 403, "forbidden", "sem permissão para emitir token STS")

              {:error, _} ->
                send_gw_error(
                  conn,
                  502,
                  "plugin_backend_error",
                  "falha ao preparar chamada ao backend"
                )
            end
          after
            WallyWest.PluginHost.release_inflight(plugin_id)
          end
        else
          {:error, :rate_limited} ->
            conn
            |> put_resp_header("retry-after", "1")
            |> send_gw_error(
              429,
              "rate_limited",
              "limite de taxa ou concorrência do gateway excedido"
            )

          {:error, :open, retry_after} ->
            conn
            |> put_resp_header("retry-after", Integer.to_string(retry_after))
            |> send_gw_error(
              503,
              "plugin_backend_unavailable",
              "circuit breaker aberto para o backend do plugin"
            )

          {:error, :bad_request, msg} ->
            send_gw_error(conn, 400, "bad_request", msg)
        end
    end
  end

  defp handle_upstream_result(conn, plugin_id, sub, res, start_ms) do
    duration_ms = System.monotonic_time(:millisecond) - start_ms

    case res do
      {:ok, %{status: status, headers: headers, body: body}} ->
        # E-11: apenas 502/503/504 contam para o circuit breaker; 500 aplicacional e 4xx NÃO contam.
        cond do
          status in [502, 503, 504] ->
            WallyWest.PluginHost.breaker_record_failure(plugin_id, sub)

          status < 500 ->
            WallyWest.PluginHost.breaker_record_success(plugin_id)

          true ->
            :ok
        end

        emit_telemetry(plugin_id, status, duration_ms, byte_size(body))
        send_sanitized_upstream_response(conn, status, headers, body)

      {:error, :plugin_backend_timeout} ->
        WallyWest.PluginHost.breaker_record_failure(plugin_id, sub)
        emit_telemetry(plugin_id, 504, duration_ms, 0)

        send_gw_error(
          conn,
          504,
          "plugin_backend_timeout",
          "timeout ao aguardar resposta do backend do plugin"
        )

      {:error, :plugin_backend_redirect_blocked} ->
        emit_telemetry(plugin_id, 502, duration_ms, 0)

        send_gw_error(
          conn,
          502,
          "plugin_backend_redirect_blocked",
          "redirect do backend do plugin bloqueado"
        )

      {:error, :gateway_response_too_large} ->
        emit_telemetry(plugin_id, 502, duration_ms, 0)
        send_gw_error(conn, 502, "gateway_response_too_large", "resposta do backend excede 4 MiB")

      {:error, :https_required} ->
        emit_telemetry(plugin_id, 502, duration_ms, 0)
        send_gw_error(conn, 502, "plugin_backend_error", "destino público exige HTTPS")

      {:error, :backend_url_blocked} ->
        emit_telemetry(plugin_id, 502, duration_ms, 0)

        send_gw_error(
          conn,
          502,
          "plugin_backend_error",
          "destino bloqueado pela política anti-SSRF"
        )

      {:error, _} ->
        WallyWest.PluginHost.breaker_record_failure(plugin_id, sub)
        emit_telemetry(plugin_id, 502, duration_ms, 0)

        send_gw_error(
          conn,
          502,
          "plugin_backend_error",
          "erro de comunicação com o backend do plugin"
        )
    end
  end

  # --- Construção segura de URL (E-01, T-01) ---

  @doc """
  Valida cada segmento de `path_info` e `query_string`, e recodifica estritamente
  (RFC 3986 unreserved + `%XX` maiúsculo) antes de concatenar com `base_url`.
  """
  def build_target_url(base_url, segments, query_string)
      when is_binary(base_url) and is_list(segments) and is_binary(query_string) do
    with {:ok, encoded_segments} <- validate_and_encode_segments(segments),
         :ok <- validate_query_string(query_string) do
      clean_base = String.trim_trailing(base_url, "/")
      path_part = if encoded_segments == [], do: "", else: "/" <> Enum.join(encoded_segments, "/")
      url = clean_base <> path_part

      full_url =
        if query_string == "" do
          url
        else
          url <> "?" <> query_string
        end

      {:ok, full_url}
    end
  end

  defp validate_and_encode_segments(segments) do
    Enum.reduce_while(segments, {:ok, []}, fn seg, {:ok, acc} ->
      case validate_segment(seg) do
        :ok -> {:cont, {:ok, [rfc3986_encode_segment(seg) | acc]}}
        {:error, msg} -> {:halt, {:error, :bad_request, msg}}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      err -> err
    end
  end

  defp validate_segment(seg) when is_binary(seg) do
    cond do
      seg == "" or seg in [".", ".."] ->
        {:error, "segmento de caminho inválido"}

      not String.valid?(seg) ->
        {:error, "segmento de caminho não é UTF-8 válido"}

      has_forbidden_segment_byte?(seg) ->
        {:error, "segmento de caminho contém byte proibido"}

      true ->
        :ok
    end
  end

  defp validate_segment(_), do: {:error, "segmento inválido"}

  defp has_forbidden_segment_byte?(bin) do
    bin
    |> :binary.bin_to_list()
    |> Enum.any?(fn b ->
      b < 0x20 or b == 0x7F or b == ?\s or b == ?/ or b == ?\\ or b == ?% or b == ?? or b == ?#
    end)
  end

  defp rfc3986_encode_segment(seg) do
    seg
    |> :binary.bin_to_list()
    |> Enum.map_join(fn b ->
      if unreserved_byte?(b) do
        <<b>>
      else
        "%" <> (Integer.to_string(b, 16) |> String.pad_leading(2, "0") |> String.upcase())
      end
    end)
  end

  defp unreserved_byte?(b) do
    (b >= ?A and b <= ?Z) or (b >= ?a and b <= ?z) or (b >= ?0 and b <= ?9) or
      b in [?-, ?., ?_, ?~]
  end

  defp validate_query_string(""), do: :ok

  defp validate_query_string(qs) when is_binary(qs) do
    cond do
      byte_size(qs) > @max_query_bytes ->
        {:error, :bad_request, "query_string excede 4 KiB"}

      not Regex.match?(@query_chars_regex, qs) ->
        {:error, :bad_request, "query_string contém caracteres proibidos"}

      not valid_percent_sequences?(qs) ->
        {:error, :bad_request,
         "query_string contém percent-encoding inválido ou byte de controle"}

      true ->
        :ok
    end
  end

  defp valid_percent_sequences?(qs) do
    do_check_percent(qs)
  end

  defp do_check_percent(<<>>), do: true

  defp do_check_percent(<<"%", h1, h2, rest::binary>>) do
    if hex_digit?(h1) and hex_digit?(h2) do
      val = String.to_integer(<<h1, h2>>, 16)

      if val in [0x00, 0x0D, 0x0A] do
        false
      else
        do_check_percent(rest)
      end
    else
      false
    end
  end

  defp do_check_percent(<<"%", _::binary>>), do: false
  defp do_check_percent(<<_, rest::binary>>), do: do_check_percent(rest)

  defp hex_digit?(c), do: (c >= ?0 and c <= ?9) or (c >= ?a and c <= ?f) or (c >= ?A and c <= ?F)

  # --- Cabeçalhos de entrada/saída (E-01, T-02, T-03) ---

  defp build_upstream_headers(conn, _plugin_id) do
    # Content-Type inválido => 400
    ct_values = get_req_header(conn, "content-type")

    case validate_content_type_header(ct_values) do
      {:error, msg} ->
        {:error, :bad_request, msg}

      {:ok, ct_header} ->
        optional =
          [
            ct_header,
            first_valid_header(conn, "accept", &valid_printable_ascii?(&1, 256)),
            first_valid_header(conn, "accept-language", &valid_printable_ascii?(&1, 256)),
            first_valid_header(conn, "if-none-match", &valid_etag_header?/1),
            first_valid_header(conn, "if-match", &valid_etag_header?/1),
            first_valid_header(
              conn,
              "idempotency-key",
              &Regex.match?(@idempotency_key_regex, &1)
            ),
            first_valid_header(conn, "traceparent", &Regex.match?(@traceparent_regex, &1)),
            first_valid_header(conn, "tracestate", &valid_printable_ascii?(&1, 512))
          ]
          |> Enum.reject(&is_nil/1)

        req_id =
          case first_valid_header(
                 conn,
                 "x-request-id",
                 &Regex.match?(~r/\A[A-Za-z0-9._-]{1,64}\z/, &1)
               ) do
            {_, v} -> v
            nil -> WallyWest.Ids.new()
          end

        xff = compute_xff(conn)
        proto = if conn.scheme == :https, do: "https", else: "http"

        added = [
          {"user-agent", "wally-west/#{WallyWest.version()}"},
          {"x-request-id", req_id},
          {"x-forwarded-for", xff},
          {"x-forwarded-proto", proto},
          {"x-wally-hop", "1"}
        ]

        {:ok, optional ++ added}
    end
  end

  defp validate_content_type_header([]), do: {:ok, nil}

  defp validate_content_type_header([first | _]) do
    val = String.trim(first)

    if byte_size(val) <= 128 and Regex.match?(@content_type_regex, val) do
      {:ok, {"content-type", val}}
    else
      {:error, "cabeçalho Content-Type inválido"}
    end
  end

  defp first_valid_header(conn, name, pred) do
    conn
    |> get_req_header(name)
    |> Enum.find_value(fn raw ->
      v = String.trim(raw)
      if v != "" and pred.(v), do: {name, v}, else: nil
    end)
  end

  defp valid_printable_ascii?(str, max_len) do
    byte_size(str) <= max_len and
      str |> :binary.bin_to_list() |> Enum.all?(&(&1 >= 0x20 and &1 <= 0x7E))
  end

  defp valid_etag_header?(str) do
    byte_size(str) <= 256 and
      not String.contains?(str, ["\r", "\n", <<0>>]) and
      valid_printable_ascii?(str, 256)
  end

  defp compute_xff(conn) do
    remote_str = conn.remote_ip |> :inet.ntoa() |> List.to_string()

    if trusted_proxy_ip?(conn.remote_ip) do
      case get_req_header(conn, "x-forwarded-for") do
        [first | _] ->
          clean = String.trim(first)

          if clean != "" and valid_printable_ascii?(clean, 256) do
            "#{clean}, #{remote_str}"
          else
            remote_str
          end

        [] ->
          remote_str
      end
    else
      remote_str
    end
  end

  defp trusted_proxy_ip?(ip_tuple) do
    case System.get_env("WALLY_TRUSTED_PROXIES") do
      val when is_binary(val) and val != "" ->
        val
        |> String.split(",", trim: true)
        |> Enum.any?(fn entry ->
          case String.split(String.trim(entry), "/", parts: 2) do
            [ip_str, pref_str] ->
              with {:ok, net} <- :inet.parse_address(String.to_charlist(ip_str)),
                   {pref, ""} <- Integer.parse(pref_str) do
                ip_match_cidr?(ip_tuple, net, pref)
              else
                _ -> false
              end

            [ip_str] ->
              case :inet.parse_address(String.to_charlist(ip_str)) do
                {:ok, net} -> net == ip_tuple
                _ -> false
              end
          end
        end)

      _ ->
        false
    end
  end

  defp ip_match_cidr?(ip, net, pref) when tuple_size(ip) == tuple_size(net) do
    bits = if tuple_size(ip) == 4, do: 32, else: 128

    if pref == 0 do
      true
    else
      shift = bits - pref
      Bitwise.bsr(ip_to_int(ip), shift) == Bitwise.bsr(ip_to_int(net), shift)
    end
  end

  defp ip_match_cidr?(_, _, _), do: false

  defp ip_to_int({a, b, c, d}),
    do: Bitwise.bsl(a, 24) + Bitwise.bsl(b, 16) + Bitwise.bsl(c, 8) + d

  defp ip_to_int({w1, w2, w3, w4, w5, w6, w7, w8}) do
    Bitwise.bsl(w1, 112) + Bitwise.bsl(w2, 96) + Bitwise.bsl(w3, 80) + Bitwise.bsl(w4, 64) +
      Bitwise.bsl(w5, 48) + Bitwise.bsl(w6, 32) + Bitwise.bsl(w7, 16) + w8
  end

  defp has_wally_hop?(conn) do
    get_req_header(conn, "x-wally-hop") != []
  end

  # --- Leitura limitada do corpo (E-12) ---

  defp read_bounded_body(conn) do
    if conn.method in ["GET", "HEAD"] do
      {:ok, "", conn}
    else
      read_body_loop(conn, [], 0)
    end
  end

  defp read_body_loop(conn, acc, total) do
    case Plug.Conn.read_body(conn,
           length: @max_request_body_bytes - total + 1,
           read_timeout: @body_read_timeout_ms
         ) do
      {:ok, chunk, next_conn} ->
        if total + byte_size(chunk) > @max_request_body_bytes do
          {:error, :gateway_request_too_large}
        else
          {:ok, [chunk | acc] |> Enum.reverse() |> IO.iodata_to_binary(), next_conn}
        end

      {:more, chunk, next_conn} ->
        if total + byte_size(chunk) > @max_request_body_bytes do
          {:error, :gateway_request_too_large}
        else
          read_body_loop(next_conn, [chunk | acc], total + byte_size(chunk))
        end

      {:error, :timeout} ->
        {:error, :body_read_timeout}

      {:error, _} ->
        {:error, :bad_request}
    end
  end

  # --- Sanitização de resposta do backend (§8.1.8) ---

  defp send_sanitized_upstream_response(conn, status, raw_headers, body) do
    raw_ct =
      case Enum.find(raw_headers, fn {k, _} -> k == "content-type" end) do
        {_, v} -> v
        nil -> "application/octet-stream"
      end

    {safe_ct, force_attachment?} = sanitize_response_content_type(raw_ct)

    conn =
      conn
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("content-security-policy", "default-src 'none'; sandbox")
      |> put_resp_header("x-frame-options", "DENY")
      |> put_resp_header("referrer-policy", "no-referrer")
      |> put_resp_header("content-type", safe_ct)

    conn =
      if force_attachment? do
        put_resp_header(conn, "content-disposition", "attachment")
      else
        conn
      end

    conn =
      Enum.reduce(raw_headers, conn, fn {k, v}, acc ->
        if k in @passthrough_resp_headers and valid_printable_ascii?(v, 256) do
          put_resp_header(acc, k, v)
        else
          acc
        end
      end)

    conn =
      if get_resp_header(conn, "cache-control") == [] do
        put_resp_header(conn, "cache-control", "private, no-store")
      else
        conn
      end

    conn
    |> resp(status, body)
    |> send_resp()
  end

  defp sanitize_response_content_type(raw_ct) do
    mime =
      raw_ct
      |> String.split(";", parts: 2)
      |> hd()
      |> String.trim()
      |> String.downcase()

    if MapSet.member?(@allowed_response_content_types, mime) do
      safe =
        if mime in ["application/json", "text/plain", "text/csv"] do
          "#{mime}; charset=utf-8"
        else
          mime
        end

      {safe, false}
    else
      {"application/octet-stream", true}
    end
  end

  defp check_rate_limit(plugin_id, sub) do
    if WallyWest.PluginHost.allow_rate?({:gw, plugin_id, sub}, 60, 2) do
      :ok
    else
      {:error, :rate_limited}
    end
  end

  defp check_breaker(plugin_id), do: WallyWest.PluginHost.breaker_allow?(plugin_id)

  defp ctx_snapshot(ctx) do
    %{
      method: ctx.method,
      principal: ctx.principal
    }
  end

  defp method_to_atom("GET"), do: :get
  defp method_to_atom("HEAD"), do: :head
  defp method_to_atom("POST"), do: :post
  defp method_to_atom("PUT"), do: :put
  defp method_to_atom("PATCH"), do: :patch
  defp method_to_atom("DELETE"), do: :delete

  defp emit_telemetry(plugin_id, status, duration_ms, bytes) do
    :telemetry.execute(
      [:wally_west, :plugin_gateway, :request],
      %{duration_ms: duration_ms, response_bytes: bytes},
      %{plugin_id: plugin_id, status_class: "#{div(status, 100)}xx"}
    )
  end

  defp send_gw_error(conn, status, code, message) do
    conn
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("x-frame-options", "DENY")
    |> put_resp_header("content-security-policy", "default-src 'none'; frame-ancestors 'none'")
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(%{"error" => code, "message" => message}))
  end
end
