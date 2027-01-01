defmodule WallyWest.Runner.WsClient do
  @moduledoc """
  Cliente WebSocket RFC 6455 puro OTP sobre `:gen_tcp` / `:ssl` (zero dependências Hex extras)
  para o canal persistente `/api/v1/runners/stream` do `WallyWest.Runner.Agent`.

  - Executa handshake HTTP/1.1 `101 Switching Protocols` com validação estrita de
    `Sec-WebSocket-Accept` (RFC 6455 §4.2.2) e autenticação `Authorization: Bearer <token>`.
  - Mascara 100% dos frames de saída (`FIN=1`, `MASK=1`, chave CSPRNG de 4 bytes via
    `:crypto.strong_rand_bytes(4)`, comprimentos `<= 125`, `126` 16-bit e `127` 64-bit).
  - Decodifica stream TCP/TLS com buffer incremental (suportando coalescência do frame
    `"welcome"` junto aos headers `101`, múltiplos frames no mesmo pacote TCP, frames
    fragmentados entre pacotes TCP, `ping` -> `pong` mascarado automático e `close`).
  - Notifica `owner_pid` com `{:ws_connected, self(), welcome_map}`,
    `{:ws_frame, self(), decoded_map}` e `{:ws_disconnected, self(), reason}`.
  """

  use GenServer
  import Bitwise

  @ws_guid "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
  @stream_path "/api/v1/runners/stream"
  @max_handshake_bytes 16_384
  @max_inbound_frame_bytes 16_777_216

  @opcode_continuation 0x0
  @opcode_text 0x1
  @opcode_binary 0x2
  @opcode_close 0x8
  @opcode_ping 0x9
  @opcode_pong 0xA

  # --- Public API ---

  def start_link(opts) when is_list(opts) do
    owner = Keyword.get(opts, :owner_pid, self())
    GenServer.start_link(__MODULE__, Keyword.put_new(opts, :owner_pid, owner))
  end

  def start_link(opts) when is_map(opts) do
    opts |> Map.to_list() |> start_link()
  end

  def start(opts) when is_list(opts) do
    owner = Keyword.get(opts, :owner_pid, self())
    GenServer.start(__MODULE__, Keyword.put_new(opts, :owner_pid, owner))
  end

  def start(opts) when is_map(opts) do
    opts |> Map.to_list() |> start()
  end

  @spec send_json(pid() | nil, map()) :: :ok
  def send_json(ws_pid, payload) when is_pid(ws_pid) and is_map(payload) do
    GenServer.cast(ws_pid, {:send_json, payload})
  end

  def send_json(_, _), do: :ok

  @spec send_text(pid() | nil, iodata()) :: :ok
  def send_text(ws_pid, text) when is_pid(ws_pid) do
    GenServer.cast(ws_pid, {:send_text, text})
  end

  def send_text(_, _), do: :ok

  @spec close(pid() | nil) :: :ok
  def close(ws_pid) when is_pid(ws_pid) do
    GenServer.cast(ws_pid, :close)
  end

  def close(_), do: :ok

  # --- Pure RFC 6455 Helpers (also usable by unit tests) ---

  @spec ws_endpoint(String.t()) ::
          {:ok,
           %{
             scheme: :ws | :wss,
             connect_host: String.t(),
             host_header: String.t(),
             port: :inet.port_number(),
             request_target: String.t()
           }}
          | {:error, atom()}
  def ws_endpoint(raw_url) when is_binary(raw_url) do
    trimmed = raw_url |> String.trim() |> String.trim_trailing("/")

    if trimmed == "" do
      {:error, :empty_url}
    else
      uri = URI.parse(trimmed)

      with {:ok, ws_scheme, default_port} <- map_ws_scheme(uri.scheme),
           raw_host when is_binary(raw_host) and raw_host != "" <- uri.host do
        connect_host = raw_host |> String.trim_leading("[") |> String.trim_trailing("]")
        port = uri.port || default_port

        formatted_host =
          if String.contains?(connect_host, ":") do
            "[#{connect_host}]"
          else
            connect_host
          end

        host_header =
          if port == default_port do
            formatted_host
          else
            "#{formatted_host}:#{port}"
          end

        base_path =
          case uri.path do
            nil -> ""
            "/" -> ""
            p -> String.trim_trailing(p, "/")
          end

        full_path =
          if String.ends_with?(base_path, @stream_path) do
            base_path
          else
            base_path <> @stream_path
          end

        request_target =
          if is_binary(uri.query) and uri.query != "" do
            full_path <> "?" <> uri.query
          else
            full_path
          end

        {:ok,
         %{
           scheme: ws_scheme,
           connect_host: connect_host,
           host_header: host_header,
           port: port,
           request_target: request_target
         }}
      else
        _ -> {:error, :invalid_url}
      end
    end
  end

  def ws_endpoint(_), do: {:error, :invalid_url}

  @spec expected_accept(String.t()) :: String.t()
  def expected_accept(sec_ws_key) when is_binary(sec_ws_key) do
    :crypto.hash(:sha, sec_ws_key <> @ws_guid)
    |> Base.encode64()
  end

  @spec encode_client_frame(non_neg_integer(), iodata(), binary()) :: binary()
  def encode_client_frame(
        opcode,
        payload,
        <<_::binary-size(4)>> = mask_key \\ :crypto.strong_rand_bytes(4)
      )
      when opcode in 0..15 do
    bin = IO.iodata_to_binary(payload)
    len = byte_size(bin)
    masked = xor_mask(bin, mask_key)

    header =
      cond do
        len <= 125 ->
          <<1::1, 0::3, opcode::4, 1::1, len::7, mask_key::binary-size(4)>>

        len <= 65_535 ->
          <<1::1, 0::3, opcode::4, 1::1, 126::7, len::16-big, mask_key::binary-size(4)>>

        true ->
          <<1::1, 0::3, opcode::4, 1::1, 127::7, len::64-big, mask_key::binary-size(4)>>
      end

    header <> masked
  end

  @spec decode_server_frames(binary(), {non_neg_integer(), iodata()} | nil) ::
          {:ok, [{atom(), term()}], binary(), {non_neg_integer(), iodata()} | nil}
          | {:error, atom()}
  def decode_server_frames(buffer, frag_acc \\ nil) when is_binary(buffer) do
    do_decode_frames(buffer, frag_acc, [])
  end

  # --- GenServer Callbacks ---

  @impl true
  def init(opts) do
    owner_pid = Keyword.fetch!(opts, :owner_pid)
    owner_mon = Process.monitor(owner_pid)

    raw_url =
      Keyword.get(opts, :url) ||
        Keyword.get(opts, :controller_url) ||
        ""

    token =
      (Keyword.get(opts, :runner_token) || Keyword.get(opts, :token) || "")
      |> to_string()
      |> String.trim()

    state = %{
      owner_pid: owner_pid,
      owner_mon: owner_mon,
      raw_url: to_string(raw_url),
      token: token,
      connect_timeout_ms: pos_int(Keyword.get(opts, :connect_timeout_ms), 5_000),
      handshake_timeout_ms: pos_int(Keyword.get(opts, :handshake_timeout_ms), 5_000),
      welcome_timeout_ms: pos_int(Keyword.get(opts, :welcome_timeout_ms), 5_000),
      ssl_verify: Keyword.get(opts, :ssl_verify, true) != false,
      transport: nil,
      socket: nil,
      buffer: "",
      frag_acc: nil,
      awaiting_welcome?: true,
      welcome_timer: nil,
      notified_disconnect?: false
    }

    send(self(), :connect)
    {:ok, state}
  end

  @impl true
  def handle_cast({:send_json, payload}, state) do
    if state.socket != nil do
      frame = encode_client_frame(@opcode_text, Jason.encode!(payload))

      case transport_send(state.transport, state.socket, frame) do
        :ok -> {:noreply, state}
        {:error, reason} -> disconnect_and_stop(state, {:send_failed, reason})
      end
    else
      {:noreply, state}
    end
  end

  def handle_cast({:send_text, text}, state) do
    if state.socket != nil do
      frame = encode_client_frame(@opcode_text, text)

      case transport_send(state.transport, state.socket, frame) do
        :ok -> {:noreply, state}
        {:error, reason} -> disconnect_and_stop(state, {:send_failed, reason})
      end
    else
      {:noreply, state}
    end
  end

  def handle_cast(:close, state) do
    if state.socket != nil do
      close_payload = <<1000::16-big>>

      _ =
        transport_send(
          state.transport,
          state.socket,
          encode_client_frame(@opcode_close, close_payload)
        )

      close_socket(state.transport, state.socket)
    end

    cancel_welcome_timer(state)
    {:stop, :normal, %{state | socket: nil, notified_disconnect?: true}}
  end

  @impl true
  def handle_info(:connect, state) do
    with true <- state.token != "" || {:error, :missing_token},
         {:ok, ep} <- ws_endpoint(state.raw_url),
         {:ok, transport, sock} <-
           open_transport(
             ep.scheme,
             ep.connect_host,
             ep.port,
             state.connect_timeout_ms,
             state.ssl_verify
           ),
         {:ok, trailing_bytes} <-
           perform_handshake(transport, sock, ep, state.token, state.handshake_timeout_ms) do
      welcome_timer = Process.send_after(self(), :welcome_timeout, state.welcome_timeout_ms)

      connected_state = %{
        state
        | transport: transport,
          socket: sock,
          welcome_timer: welcome_timer
      }

      case consume_inbound_bytes(trailing_bytes, connected_state) do
        {:ok, next_state} ->
          case arm_active_once(next_state.transport, next_state.socket) do
            :ok -> {:noreply, next_state}
            {:error, reason} -> disconnect_and_stop(next_state, reason)
          end

        {:stop_ws, reason, next_state} ->
          disconnect_and_stop(next_state, reason)
      end
    else
      {:error, reason} ->
        disconnect_and_stop(state, reason)
    end
  end

  def handle_info(:welcome_timeout, %{awaiting_welcome?: true} = state) do
    disconnect_and_stop(%{state | welcome_timer: nil}, :welcome_timeout)
  end

  def handle_info(:welcome_timeout, state) do
    {:noreply, %{state | welcome_timer: nil}}
  end

  def handle_info({tag, sock, data}, %{socket: sock} = state)
      when tag in [:tcp, :ssl] and is_binary(data) do
    case consume_inbound_bytes(data, state) do
      {:ok, next_state} ->
        case arm_active_once(next_state.transport, next_state.socket) do
          :ok -> {:noreply, next_state}
          {:error, reason} -> disconnect_and_stop(next_state, reason)
        end

      {:stop_ws, reason, next_state} ->
        disconnect_and_stop(next_state, reason)
    end
  end

  def handle_info({closed_tag, sock}, %{socket: sock} = state)
      when closed_tag in [:tcp_closed, :ssl_closed] do
    disconnect_and_stop(%{state | socket: nil}, :closed)
  end

  def handle_info({err_tag, sock, reason}, %{socket: sock} = state)
      when err_tag in [:tcp_error, :ssl_error] do
    disconnect_and_stop(state, {:socket_error, reason})
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{owner_mon: ref} = state) do
    close_socket(state.transport, state.socket)
    cancel_welcome_timer(state)
    {:stop, :normal, %{state | socket: nil, notified_disconnect?: true}}
  end

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    cancel_welcome_timer(state)
    close_socket(state.transport, state.socket)
    :ok
  end

  # --- Connection & Handshake Internals ---

  defp map_ws_scheme("http"), do: {:ok, :ws, 80}
  defp map_ws_scheme("ws"), do: {:ok, :ws, 80}
  defp map_ws_scheme("https"), do: {:ok, :wss, 443}
  defp map_ws_scheme("wss"), do: {:ok, :wss, 443}
  defp map_ws_scheme(_), do: {:error, :unsupported_scheme}

  defp open_transport(:ws, host, port, timeout_ms, _ssl_verify) do
    tcp_opts = [:binary, {:active, false}, {:packet, :raw}, {:nodelay, true}]

    case :gen_tcp.connect(String.to_charlist(host), port, tcp_opts, timeout_ms) do
      {:ok, sock} -> {:ok, :tcp, sock}
      {:error, reason} -> {:error, {:connect_failed, reason}}
    end
  end

  defp open_transport(:wss, host, port, timeout_ms, ssl_verify) do
    host_chars = String.to_charlist(host)

    verify_opts =
      if ssl_verify do
        sni_opt =
          case :inet.parse_address(host_chars) do
            {:ok, _ip} -> []
            _ -> [server_name_indication: host_chars]
          end

        :httpc.ssl_verify_host_options(true) ++ sni_opt
      else
        [verify: :verify_none]
      end

    ssl_opts = [:binary, {:active, false}, {:packet, :raw}, {:nodelay, true}] ++ verify_opts

    case :ssl.connect(host_chars, port, ssl_opts, timeout_ms) do
      {:ok, sock} -> {:ok, :ssl, sock}
      {:error, reason} -> {:error, {:connect_failed, reason}}
    end
  end

  defp perform_handshake(transport, sock, ep, token, timeout_ms) do
    sec_key = :crypto.strong_rand_bytes(16) |> Base.encode64()

    req = [
      "GET ",
      ep.request_target,
      " HTTP/1.1\r\n",
      "Host: ",
      ep.host_header,
      "\r\n",
      "Upgrade: websocket\r\n",
      "Connection: Upgrade\r\n",
      "Sec-WebSocket-Key: ",
      sec_key,
      "\r\n",
      "Sec-WebSocket-Version: 13\r\n",
      "Authorization: Bearer ",
      token,
      "\r\n\r\n"
    ]

    with :ok <- transport_send(transport, sock, req),
         {:ok, header_blob, trailing} <- recv_handshake_headers(transport, sock, "", timeout_ms),
         :ok <- validate_handshake_response(header_blob, sec_key) do
      {:ok, trailing}
    else
      {:error, _} = err ->
        close_socket(transport, sock)
        err
    end
  end

  defp recv_handshake_headers(_transport, _sock, acc, _timeout_ms)
       when byte_size(acc) > @max_handshake_bytes do
    {:error, :handshake_header_too_large}
  end

  defp recv_handshake_headers(transport, sock, acc, timeout_ms) do
    case :binary.split(acc, "\r\n\r\n") do
      [header_blob, trailing] ->
        {:ok, header_blob, trailing}

      [_incomplete] ->
        case transport_recv(transport, sock, 0, timeout_ms) do
          {:ok, chunk} ->
            recv_handshake_headers(transport, sock, acc <> chunk, timeout_ms)

          {:error, reason} ->
            {:error, {:handshake_recv_failed, reason}}
        end
    end
  end

  defp validate_handshake_response(header_blob, sec_key) do
    case String.split(header_blob, "\r\n") do
      [status_line | raw_headers] ->
        case Regex.run(~r/\AHTTP\/1\.[01]\s+(\d{3})\b/, status_line) do
          [_, "101"] ->
            headers = parse_http_headers(raw_headers)
            upgrade_val = String.downcase(Map.get(headers, "upgrade", ""))
            conn_val = String.downcase(Map.get(headers, "connection", ""))
            accept_val = Map.get(headers, "sec-websocket-accept", "")
            expected = expected_accept(sec_key)

            cond do
              not String.contains?(upgrade_val, "websocket") ->
                {:error, :invalid_upgrade_header}

              not String.contains?(conn_val, "upgrade") ->
                {:error, :invalid_connection_header}

              accept_val != expected ->
                {:error, :invalid_websocket_accept}

              true ->
                :ok
            end

          [_, code_str] ->
            {:error, {:http_rejected, String.to_integer(code_str)}}

          _ ->
            {:error, :malformed_http_status}
        end

      _ ->
        {:error, :malformed_http_response}
    end
  end

  defp parse_http_headers(lines) do
    Enum.reduce(lines, %{}, fn line, acc ->
      case String.split(line, ":", parts: 2) do
        [k, v] ->
          key = k |> String.trim() |> String.downcase()
          val = String.trim(v)

          Map.update(acc, key, val, fn prev -> prev <> ", " <> val end)

        _ ->
          acc
      end
    end)
  end

  # --- Inbound Frame Processing ---

  defp consume_inbound_bytes("", state), do: {:ok, state}

  defp consume_inbound_bytes(chunk, state) do
    combined = state.buffer <> chunk

    case decode_server_frames(combined, state.frag_acc) do
      {:ok, frames, rest, next_frag} ->
        next_state = %{state | buffer: rest, frag_acc: next_frag}
        handle_decoded_frames(frames, next_state)

      {:error, reason} ->
        {:stop_ws, reason, %{state | buffer: "", frag_acc: nil}}
    end
  end

  defp handle_decoded_frames([], state), do: {:ok, state}

  defp handle_decoded_frames([{:ping, payload} | rest], state) do
    if state.socket != nil and byte_size(payload) <= 125 do
      _ =
        transport_send(state.transport, state.socket, encode_client_frame(@opcode_pong, payload))
    end

    handle_decoded_frames(rest, state)
  end

  defp handle_decoded_frames([{:pong, _payload} | rest], state) do
    handle_decoded_frames(rest, state)
  end

  defp handle_decoded_frames([{:close, code, reason_bin} | _rest], state) do
    if state.socket != nil do
      reply_code = if is_integer(code) and code >= 1000, do: code, else: 1000

      _ =
        transport_send(
          state.transport,
          state.socket,
          encode_client_frame(@opcode_close, <<reply_code::16-big>>)
        )
    end

    {:stop_ws, {:remote_close, code, reason_bin}, state}
  end

  defp handle_decoded_frames([{:text, text} | rest], state) do
    case Jason.decode(text) do
      {:ok, %{"type" => "welcome"} = welcome_map} when state.awaiting_welcome? ->
        cancel_welcome_timer(state)
        send(state.owner_pid, {:ws_connected, self(), welcome_map})
        handle_decoded_frames(rest, %{state | awaiting_welcome?: false, welcome_timer: nil})

      {:ok, decoded} when is_map(decoded) and state.awaiting_welcome? ->
        cancel_welcome_timer(state)
        send(state.owner_pid, {:ws_connected, self(), %{}})
        send(state.owner_pid, {:ws_frame, self(), decoded})
        handle_decoded_frames(rest, %{state | awaiting_welcome?: false, welcome_timer: nil})

      {:ok, decoded} when is_map(decoded) ->
        send(state.owner_pid, {:ws_frame, self(), decoded})
        handle_decoded_frames(rest, state)

      _ ->
        handle_decoded_frames(rest, state)
    end
  end

  defp handle_decoded_frames([{:binary, _bin} | rest], state) do
    handle_decoded_frames(rest, state)
  end

  # --- RFC 6455 Streaming Frame Decoder ---

  defp do_decode_frames(buffer, frag_acc, acc) do
    case parse_single_frame(buffer) do
      :more ->
        {:ok, Enum.reverse(acc), buffer, frag_acc}

      {:error, _} = err ->
        err

      {:ok, fin, opcode, payload, rest} ->
        case classify_frame(fin, opcode, payload, frag_acc) do
          {:emit, event, next_frag} ->
            do_decode_frames(rest, next_frag, [event | acc])

          {:hold, next_frag} ->
            do_decode_frames(rest, next_frag, acc)

          {:error, _} = err ->
            err
        end
    end
  end

  defp parse_single_frame(<<fin::1, _rsv::3, opcode::4, mask_bit::1, len7::7, rest::binary>>) do
    case parse_payload_length(len7, rest) do
      :more ->
        :more

      {:error, _} = err ->
        err

      {:ok, payload_len, after_len} ->
        cond do
          payload_len > @max_inbound_frame_bytes ->
            {:error, :frame_too_large}

          mask_bit == 1 and byte_size(after_len) < 4 + payload_len ->
            :more

          mask_bit == 0 and byte_size(after_len) < payload_len ->
            :more

          mask_bit == 1 ->
            <<mask_key::binary-size(4), masked::binary-size(payload_len), tail::binary>> =
              after_len

            {:ok, fin, opcode, xor_mask(masked, mask_key), tail}

          true ->
            <<payload::binary-size(payload_len), tail::binary>> = after_len
            {:ok, fin, opcode, payload, tail}
        end
    end
  end

  defp parse_single_frame(_short), do: :more

  defp parse_payload_length(len7, rest) when len7 <= 125, do: {:ok, len7, rest}

  defp parse_payload_length(126, <<len16::16-big, rest::binary>>), do: {:ok, len16, rest}
  defp parse_payload_length(126, _), do: :more

  defp parse_payload_length(127, <<0::1, len63::63-big, rest::binary>>), do: {:ok, len63, rest}
  defp parse_payload_length(127, <<1::1, _::63, _::binary>>), do: {:error, :invalid_frame_length}
  defp parse_payload_length(127, _), do: :more

  defp classify_frame(1, @opcode_ping, payload, frag_acc) do
    {:emit, {:ping, payload}, frag_acc}
  end

  defp classify_frame(1, @opcode_pong, payload, frag_acc) do
    {:emit, {:pong, payload}, frag_acc}
  end

  defp classify_frame(1, @opcode_close, payload, frag_acc) do
    {code, reason_bin} =
      case payload do
        <<c::16-big, r::binary>> -> {c, r}
        _ -> {1000, ""}
      end

    {:emit, {:close, code, reason_bin}, frag_acc}
  end

  defp classify_frame(0, opcode, _payload, _frag_acc)
       when opcode in [@opcode_ping, @opcode_pong, @opcode_close] do
    {:error, :fragmented_control_frame}
  end

  defp classify_frame(1, @opcode_text, payload, nil) do
    {:emit, {:text, payload}, nil}
  end

  defp classify_frame(1, @opcode_binary, payload, nil) do
    {:emit, {:binary, payload}, nil}
  end

  defp classify_frame(0, opcode, payload, nil) when opcode in [@opcode_text, @opcode_binary] do
    {:hold, {opcode, byte_size(payload), [payload]}}
  end

  defp classify_frame(0, @opcode_continuation, payload, {orig_op, total_bytes, chunks}) do
    next_total = total_bytes + byte_size(payload)

    if next_total > @max_inbound_frame_bytes do
      {:error, :frame_too_large}
    else
      {:hold, {orig_op, next_total, [chunks, payload]}}
    end
  end

  defp classify_frame(1, @opcode_continuation, payload, {orig_op, total_bytes, chunks}) do
    if total_bytes + byte_size(payload) > @max_inbound_frame_bytes do
      {:error, :frame_too_large}
    else
      assembled = IO.iodata_to_binary([chunks, payload])
      tag = if orig_op == @opcode_text, do: :text, else: :binary
      {:emit, {tag, assembled}, nil}
    end
  end

  defp classify_frame(_fin, _opcode, _payload, _frag_acc) do
    {:error, :protocol_violation}
  end

  # --- Fast 32-bit Word XOR Masking ---

  defp xor_mask(payload, <<m0, m1, m2, m3>> = mask_key) do
    <<mask32::32-big>> = mask_key
    do_xor_mask(payload, mask32, m0, m1, m2, m3, [])
  end

  defp do_xor_mask(<<w1::32-big, w2::32-big, rest::binary>>, mask32, m0, m1, m2, m3, acc) do
    x1 = bxor(w1, mask32)
    x2 = bxor(w2, mask32)
    do_xor_mask(rest, mask32, m0, m1, m2, m3, [acc, <<x1::32-big, x2::32-big>>])
  end

  defp do_xor_mask(<<w::32-big, rest::binary>>, mask32, m0, m1, m2, m3, acc) do
    xw = bxor(w, mask32)
    do_xor_mask(rest, mask32, m0, m1, m2, m3, [acc, <<xw::32-big>>])
  end

  defp do_xor_mask(<<b0, b1, b2>>, _mask32, m0, m1, m2, _m3, acc) do
    IO.iodata_to_binary([acc, <<bxor(b0, m0), bxor(b1, m1), bxor(b2, m2)>>])
  end

  defp do_xor_mask(<<b0, b1>>, _mask32, m0, m1, _m2, _m3, acc) do
    IO.iodata_to_binary([acc, <<bxor(b0, m0), bxor(b1, m1)>>])
  end

  defp do_xor_mask(<<b0>>, _mask32, m0, _m1, _m2, _m3, acc) do
    IO.iodata_to_binary([acc, <<bxor(b0, m0)>>])
  end

  defp do_xor_mask(<<>>, _mask32, _m0, _m1, _m2, _m3, acc) do
    IO.iodata_to_binary(acc)
  end

  # --- Transport Helpers ---

  defp arm_active_once(:tcp, sock) when sock != nil, do: :inet.setopts(sock, active: :once)
  defp arm_active_once(:ssl, sock) when sock != nil, do: :ssl.setopts(sock, active: :once)
  defp arm_active_once(_, _), do: {:error, :closed}

  defp transport_send(:tcp, sock, data), do: :gen_tcp.send(sock, data)
  defp transport_send(:ssl, sock, data), do: :ssl.send(sock, data)

  defp transport_recv(:tcp, sock, len, timeout), do: :gen_tcp.recv(sock, len, timeout)
  defp transport_recv(:ssl, sock, len, timeout), do: :ssl.recv(sock, len, timeout)

  defp close_socket(:tcp, sock) when sock != nil do
    _ = :gen_tcp.close(sock)
    :ok
  end

  defp close_socket(:ssl, sock) when sock != nil do
    _ = :ssl.close(sock)
    :ok
  end

  defp close_socket(_, _), do: :ok

  defp cancel_welcome_timer(%{welcome_timer: ref}) when is_reference(ref) do
    Process.cancel_timer(ref)
    :ok
  end

  defp cancel_welcome_timer(_), do: :ok

  defp disconnect_and_stop(state, reason) do
    cancel_welcome_timer(state)
    close_socket(state.transport, state.socket)

    if not state.notified_disconnect? do
      send(state.owner_pid, {:ws_disconnected, self(), reason})
    end

    {:stop, :normal, %{state | socket: nil, welcome_timer: nil, notified_disconnect?: true}}
  end

  defp pos_int(n, _default) when is_integer(n) and n >= 1, do: n
  defp pos_int(_, default), do: default
end
