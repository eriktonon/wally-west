defmodule WallyWest.EgressProxy do
  @moduledoc """
  Proxy HTTP CONNECT de um step `network: "egress"`.

  Opera em rede OCI `--internal` dedicada (`wally-egress-*`) ou reutiliza a rede
  `--internal` dos sidecars do próprio step (`wally-svc-*`), escutando apenas no IP
  de gateway da bridge interna do host (nunca em `0.0.0.0` nem com `allow_host_loopback`).
  Aceita apenas `CONNECT` autenticado para `host` na porta `443` (ou `host:port` explícito,
  bloqueando sempre as portas internas do Salus IAM `8460..8463`), valida SNI em `ClientHello`
  TLS contra domain-fronting e aplica limites de conexões simultâneas e bytes por step.
  """

  import Bitwise

  @egress_net_prefix "wally-egress-"
  @hostname ~r/\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+\z/
  @header_max 8_192
  @relay_idle_ms 3_700_000
  @connect_timeout_ms 5_000
  @sni_max_bytes 16_384
  @sni_timeout_ms 3_000
  @default_max_connections 32
  @default_max_bytes 512 * 1024 * 1024
  @blocked_ports 8460..8463

  def prefix, do: @egress_net_prefix

  def configured_allowlist do
    raw =
      case Application.get_env(:wally_west, :egress_allowlist) do
        nil -> System.get_env("WALLY_EGRESS_ALLOWLIST")
        value -> value
      end

    parse_allowlist(raw)
  end

  def parse_allowlist(nil), do: []
  def parse_allowlist(""), do: []

  def parse_allowlist(list) when is_list(list) do
    list |> Enum.map_join(",", &to_string/1) |> parse_allowlist()
  end

  def parse_allowlist(raw) when is_binary(raw) do
    raw
    |> String.split(",")
    |> Enum.map(&normalize_entry/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  def parse_allowlist(_), do: []

  @doc """
  `{:allow, ip}` ou `{:deny, reason}`.

  Entradas `host` na allowlist liberam exclusivamente a porta `443`. Entradas
  `host:port` liberam apenas aquela porta exata. Portas `8460..8463` (Salus IAM)
  são sempre bloqueadas, mesmo se listadas na allowlist.
  """
  def decide(host, allowlist, resolver \\ &resolve_host/1)

  def decide(host, allowlist, resolver)
      when is_binary(host) and is_list(allowlist) and is_function(resolver, 1) do
    decide(host, 443, allowlist, resolver)
  end

  def decide(_, _, _), do: {:deny, :invalid_host}

  def decide(host, port, allowlist, resolver)
      when is_binary(host) and is_integer(port) and is_list(allowlist) and
             is_function(resolver, 1) do
    cond do
      port not in 1..65535 ->
        {:deny, :invalid_port}

      port in @blocked_ports ->
        {:deny, :forbidden_port}

      true ->
        rules = parse_rules(allowlist)

        case normalize_host(host) do
          {:ok, :ip, canonical, tuple} ->
            cond do
              rule_allows?(rules, canonical, port) ->
                {:allow, tuple}

              host_listed_any_port?(rules, canonical) ->
                {:deny, :port_not_allowlisted}

              true ->
                {:deny, :ip_not_allowlisted}
            end

          {:ok, :name, name} ->
            cond do
              rule_allows?(rules, name, port) ->
                decide_name(name, port, rules, resolver)

              host_listed_any_port?(rules, name) ->
                {:deny, :port_not_allowlisted}

              true ->
                {:deny, :host_not_allowlisted}
            end

          :error ->
            {:deny, :invalid_host}
        end
    end
  end

  def decide(_, _, _, _), do: {:deny, :invalid_host}

  def resolve_host(host) when is_binary(host) do
    charlist = String.to_charlist(host)

    ipv4 =
      case :inet.getaddrs(charlist, :inet) do
        {:ok, ips} -> ips
        _ -> []
      end

    ipv6 =
      case :inet.getaddrs(charlist, :inet6) do
        {:ok, ips} -> ips
        _ -> []
      end

    case ipv4 ++ ipv6 do
      [] -> {:error, :nxdomain}
      ips -> {:ok, ips}
    end
  end

  def bind_plan(runtime_path, opts \\ [])

  def bind_plan(runtime_path, opts) when is_binary(runtime_path) and is_list(opts) do
    case Application.fetch_env(:wally_west, :egress_bind_plan) do
      {:ok, plan} when not is_nil(plan) ->
        validate_override_plan(plan)

      _ ->
        detect_bind_plan(runtime_path, opts)
    end
  end

  def bind_plan(_, _), do: {:error, :egress_bind_unavailable}

  defp validate_override_plan(%{listen_ip: ip, advertise_host: host, network_args: args} = plan)
       when is_tuple(ip) and is_binary(host) and is_list(args) do
    if wildcard?(ip) or host in ["0.0.0.0", "::"] or invalid_override_network_args?(args) do
      {:error, :egress_bind_unavailable}
    else
      {:ok, plan}
    end
  end

  defp validate_override_plan(_), do: {:error, :egress_bind_unavailable}

  defp invalid_override_network_args?(args) do
    Enum.any?(args, fn arg ->
      s = to_string(arg)

      String.contains?(s, "allow_host_loopback=true") or
        String.contains?(s, "slirp4netns") or
        s in ["--network=bridge", "--network=podman", "--network=host", "--net=host"]
    end)
  end

  def open_for_runtime(runtime_path, allowlist, opts \\ [])

  def open_for_runtime(runtime_path, allowlist, opts)
      when is_binary(runtime_path) and is_list(allowlist) and is_list(opts) do
    plan_opts = Keyword.put(opts, :keep_network, true)

    case bind_plan(runtime_path, plan_opts) do
      {:ok, plan} ->
        start_opts =
          opts
          |> Keyword.take([:max_connections, :max_bytes, :token, :resolver])
          |> Keyword.merge(ip: plan.listen_ip, allowlist: allowlist)

        case start(start_opts) do
          {:ok, proxy} ->
            if proxy.listen_ip == plan.listen_ip and not wildcard?(proxy.listen_ip) do
              {:ok, Map.merge(plan, proxy)}
            else
              stop(proxy)
              cleanup_plan_network(plan)
              {:error, :egress_bind_unavailable}
            end

          {:error, _} ->
            cleanup_plan_network(plan)
            {:error, :egress_bind_unavailable}
        end

      {:error, _} ->
        {:error, :egress_bind_unavailable}
    end
  end

  def open_for_runtime(_, _, _), do: {:error, :egress_bind_unavailable}

  def start(opts) when is_list(opts) do
    ip = Keyword.get(opts, :ip, {127, 0, 0, 1})

    token =
      Keyword.get(opts, :token) || Application.get_env(:wally_west, :egress_token) || new_token()

    parent = self()
    ref = make_ref()

    pid =
      spawn(fn ->
        boot(parent, ref, opts, token, ip)
      end)

    receive do
      {^ref, {:ok, proxy}} ->
        {:ok, Map.put(proxy, :pid, pid)}

      {^ref, {:error, reason}} ->
        {:error, reason}
    after
      2_000 ->
        Process.exit(pid, :kill)
        {:error, :egress_bind_unavailable}
    end
  end

  def stop(%{pid: pid} = proxy) when is_pid(pid) do
    if Process.alive?(pid) do
      send(pid, :stop)

      if sock = Map.get(proxy, :listen) do
        _ = :gen_tcp.close(sock)
      end

      ref = Process.monitor(pid)

      receive do
        {:DOWN, ^ref, :process, ^pid, _} -> :ok
      after
        1_500 ->
          Process.exit(pid, :kill)
          :ok
      end
    end

    cleanup_proxy_env(proxy)
    cleanup_plan_network(proxy)
    :ok
  end

  def stop(proxy) when is_map(proxy) do
    cleanup_proxy_env(proxy)
    cleanup_plan_network(proxy)
    :ok
  end

  def stop(_), do: :ok

  @doc """
  No boot, remove containers, redes e diretórios temporários órfãos `wally-egress-*`.
  """
  def sweep do
    sweep_tmp_entries()

    case WallyWest.Sandbox.oci_runtime() do
      path when is_binary(path) -> sweep_runtime(path)
      _ -> :ok
    end
  rescue
    _ -> :ok
  end

  defp cleanup_proxy_env(proxy) when is_map(proxy) do
    if dir = Map.get(proxy, :env_dir) do
      _ = File.rm_rf(dir)
    end

    if path = Map.get(proxy, :env_file) do
      parent = Path.dirname(path)

      if String.starts_with?(Path.basename(parent), "wally-egress-") do
        _ = File.rm_rf(parent)
      else
        _ = File.rm(path)
      end
    end

    :ok
  end

  defp sweep_tmp_entries do
    tmp = System.tmp_dir!()

    case File.ls(tmp) do
      {:ok, entries} ->
        Enum.each(entries, fn entry ->
          if String.starts_with?(entry, @egress_net_prefix) do
            _ = File.rm_rf(Path.join(tmp, entry))
          end
        end)

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  def sweep_runtime(runtime_path) when is_binary(runtime_path) do
    networks = list_prefixed_networks(runtime_path)

    Enum.each(networks, fn network ->
      runtime_path
      |> containers_on_network(network)
      |> Enum.each(&stop_container(runtime_path, &1))

      _ = remove_network(runtime_path, network)
    end)

    :ok
  rescue
    _ -> :ok
  end

  def sweep_runtime(_), do: :ok

  def new_token do
    :crypto.strong_rand_bytes(24) |> Base.url_encode64(padding: false)
  end

  defp cleanup_plan_network(%{created_network: net, runtime_path: runtime})
       when is_binary(net) and is_binary(runtime) do
    _ = remove_network(runtime, net)
    :ok
  end

  defp cleanup_plan_network(_), do: :ok

  defp resolver_from(opts) do
    case Keyword.get(opts, :resolver) do
      fun when is_function(fun, 1) ->
        fun

      _ ->
        case Application.get_env(:wally_west, :egress_resolver) do
          fun when is_function(fun, 1) -> fun
          _ -> &resolve_host/1
        end
    end
  end

  defp boot(parent, ref, opts, token, ip) do
    Process.flag(:trap_exit, true)

    max_connections =
      case Keyword.get(opts, :max_connections) do
        n when is_integer(n) and n > 0 -> n
        _ -> @default_max_connections
      end

    max_bytes =
      case Keyword.get(opts, :max_bytes) do
        n when is_integer(n) and n > 0 -> n
        _ -> @default_max_bytes
      end

    case open_listen(ip, Keyword.get(opts, :port, 0)) do
      {:ok, listen, bound_ip, bound_port} ->
        counters = :atomics.new(2, signed: true)

        state = %{
          allowlist: Keyword.get(opts, :allowlist, []),
          token: token,
          resolver: resolver_from(opts),
          counters: counters,
          max_connections: max_connections,
          max_bytes: max_bytes
        }

        send(
          parent,
          {ref,
           {:ok,
            %{
              listen: listen,
              port: bound_port,
              listen_ip: bound_ip,
              token: token,
              counters: counters
            }}}
        )

        accept_loop(listen, state)

      {:error, reason} ->
        send(parent, {ref, {:error, reason}})
    end
  end

  defp open_listen(ip, port) do
    cond do
      not bindable_ip?(ip) ->
        {:error, :egress_bind_unavailable}

      true ->
        opts = [
          :binary,
          {:ip, ip},
          {:active, false},
          {:reuseaddr, true},
          {:backlog, 64},
          {:nodelay, true},
          {:packet, :raw}
        ]

        case :gen_tcp.listen(port, opts) do
          {:ok, listen} ->
            case :inet.sockname(listen) do
              {:ok, {^ip, bound_port}} ->
                {:ok, listen, ip, bound_port}

              {:ok, _} ->
                _ = :gen_tcp.close(listen)
                {:error, :egress_bind_unavailable}

              {:error, _} ->
                _ = :gen_tcp.close(listen)
                {:error, :egress_bind_unavailable}
            end

          {:error, _} ->
            {:error, :egress_bind_unavailable}
        end
    end
  end

  defp accept_loop(listen, state) do
    receive do
      :stop ->
        shutdown(listen)

      {:EXIT, _pid, _reason} ->
        accept_loop(listen, state)
    after
      0 ->
        case :gen_tcp.accept(listen, 200) do
          {:ok, client} ->
            handoff(client, state)
            accept_loop(listen, state)

          {:error, :timeout} ->
            accept_loop(listen, state)

          {:error, _} ->
            shutdown(listen)
        end
    end
  end

  defp handoff(client, state) do
    handler =
      spawn_link(fn ->
        receive do
          :go -> handle_client(client, state)
        after
          2_000 -> :ok
        end
      end)

    case :gen_tcp.controlling_process(client, handler) do
      :ok ->
        send(handler, :go)

      {:error, _} ->
        _ = :gen_tcp.close(client)
        Process.exit(handler, :kill)
    end
  end

  defp shutdown(listen) do
    _ = :gen_tcp.close(listen)
    exit(:shutdown)
  end

  defp handle_client(sock, state) do
    active = :atomics.add_get(state.counters, 1, 1)

    try do
      cond do
        active > state.max_connections ->
          _ = recv_headers_short(sock, "", @header_max)
          reply(sock, 429, "Too Many Requests")

        :atomics.get(state.counters, 2) >= state.max_bytes ->
          _ = recv_headers_short(sock, "", @header_max)
          reply(sock, 429, "Too Many Requests")

        true ->
          with {:ok, raw} <- recv_headers(sock, "", @header_max),
               {:ok, host, port, headers, leftover} <- parse_request(raw),
               :ok <- check_auth(headers, state.token),
               {:allow, ip} <- decide(host, port, state.allowlist, state.resolver),
               {:ok, remote} <- dial(ip, port) do
            _ = :gen_tcp.send(sock, "HTTP/1.1 200 Connection Established\r\n\r\n")
            tunnel(sock, remote, classify_connect_host(host), leftover, state)
          else
            {:deny, :auth} ->
              reply(sock, 407, "Proxy Authentication Required")

            {:deny, _} ->
              reply(sock, 403, "Forbidden")

            {:error, :bad_request} ->
              reply(sock, 400, "Bad Request")

            {:error, _} ->
              reply(sock, 502, "Bad Gateway")
          end
      end
    after
      _ = :atomics.sub(state.counters, 1, 1)
      _ = :gen_tcp.close(sock)
    end
  end

  defp classify_connect_host(host) do
    case normalize_host(host) do
      {:ok, :name, name} -> {:name, name}
      {:ok, :ip, canonical, _tuple} -> {:ip, canonical}
      :error -> {:invalid, host}
    end
  end

  defp tunnel(client, remote, host_kind, leftover, state) do
    try do
      case initial_sni_gate(leftover, host_kind, remote, state) do
        {:ok, sni_state} ->
          :inet.setopts(client, active: :once)
          :inet.setopts(remote, active: :once)
          relay(client, remote, host_kind, sni_state, state)

        :stop ->
          :ok
      end
    after
      _ = :gen_tcp.close(remote)
    end
  end

  defp initial_sni_gate(<<>>, _host_kind, _remote, _state) do
    {:ok, {:inspect, <<>>, nil}}
  end

  defp initial_sni_gate(data, host_kind, remote, state) do
    case evaluate_initial_client_bytes(data, host_kind) do
      {:forward, payload} ->
        case send_counted(remote, payload, state) do
          :ok -> {:ok, :passthrough}
          :stop -> :stop
        end

      {:need_more, next_buf} ->
        deadline = System.monotonic_time(:millisecond) + @sni_timeout_ms
        {:ok, {:inspect, next_buf, deadline}}

      :abort ->
        :stop
    end
  end

  defp relay(client, remote, host_kind, sni_state, state) do
    wait_ms = relay_timeout_ms(sni_state)

    receive do
      {:tcp, ^client, data} ->
        handle_client_chunk(client, remote, host_kind, sni_state, data, state)

      {:tcp, ^remote, data} ->
        case send_counted(client, data, state) do
          :ok ->
            :inet.setopts(remote, active: :once)
            relay(client, remote, host_kind, sni_state, state)

          :stop ->
            :ok
        end

      {:tcp_closed, _} ->
        :ok

      {:tcp_error, _, _} ->
        :ok

      {:EXIT, _, _} ->
        :ok
    after
      wait_ms ->
        :ok
    end
  end

  defp relay_timeout_ms({:inspect, _buf, deadline}) when is_integer(deadline) do
    max(deadline - System.monotonic_time(:millisecond), 1)
  end

  defp relay_timeout_ms(_), do: @relay_idle_ms

  defp handle_client_chunk(client, remote, host_kind, :passthrough, data, state) do
    case send_counted(remote, data, state) do
      :ok ->
        :inet.setopts(client, active: :once)
        relay(client, remote, host_kind, :passthrough, state)

      :stop ->
        :ok
    end
  end

  defp handle_client_chunk(client, remote, host_kind, {:inspect, buf, deadline}, data, state) do
    now = System.monotonic_time(:millisecond)

    if is_integer(deadline) and now >= deadline do
      :ok
    else
      merged = buf <> data

      case evaluate_initial_client_bytes(merged, host_kind) do
        {:forward, payload} ->
          case send_counted(remote, payload, state) do
            :ok ->
              :inet.setopts(client, active: :once)
              relay(client, remote, host_kind, :passthrough, state)

            :stop ->
              :ok
          end

        {:need_more, next_buf} ->
          next_deadline = deadline || now + @sni_timeout_ms
          :inet.setopts(client, active: :once)
          relay(client, remote, host_kind, {:inspect, next_buf, next_deadline}, state)

        :abort ->
          :ok
      end
    end
  end

  defp send_counted(_sock, <<>>, _state), do: :ok

  defp send_counted(sock, data, %{counters: counters, max_bytes: max_bytes}) do
    size = byte_size(data)
    new_total = :atomics.add_get(counters, 2, size)

    cond do
      new_total <= max_bytes ->
        case :gen_tcp.send(sock, data) do
          :ok -> :ok
          {:error, _} -> :stop
        end

      true ->
        prev = new_total - size
        remaining = max_bytes - prev

        if remaining > 0 do
          _ = :gen_tcp.send(sock, binary_part(data, 0, remaining))
        end

        :stop
    end
  end

  @doc false
  def evaluate_initial_client_bytes(<<>>, _host_kind), do: {:need_more, <<>>}

  def evaluate_initial_client_bytes(<<first, _::binary>> = raw, _host_kind) when first != 0x16 do
    {:forward, raw}
  end

  def evaluate_initial_client_bytes(raw, _host_kind) when byte_size(raw) > @sni_max_bytes do
    :abort
  end

  def evaluate_initial_client_bytes(raw, _host_kind) when byte_size(raw) < 5 do
    {:need_more, raw}
  end

  def evaluate_initial_client_bytes(raw, host_kind) do
    case collect_tls_handshake(raw, <<>>) do
      {:need_more} ->
        {:need_more, raw}

      {:complete, ch_body} ->
        verify_client_hello_sni(ch_body, raw, host_kind)

      :malformed ->
        case host_kind do
          {:name, _} -> :abort
          _ -> {:forward, raw}
        end
    end
  end

  defp collect_tls_handshake(<<>>, hs_acc) do
    check_handshake_buffer(hs_acc, :need_more_records)
  end

  defp collect_tls_handshake(rest, hs_acc) when byte_size(rest) < 5 do
    case check_handshake_buffer(hs_acc, :partial_next_record) do
      {:complete, _} = done -> done
      :malformed -> :malformed
      _ -> {:need_more}
    end
  end

  defp collect_tls_handshake(<<0x16, 0x03, _minor, rec_len::16, rest::binary>>, hs_acc)
       when rec_len > 0 and rec_len <= @sni_max_bytes do
    if byte_size(rest) < rec_len do
      case check_handshake_buffer(hs_acc, :partial_next_record) do
        {:complete, _} = done -> done
        :malformed -> :malformed
        _ -> {:need_more}
      end
    else
      <<frag::binary-size(^rec_len), tail::binary>> = rest
      next_hs = hs_acc <> frag

      case check_handshake_buffer(next_hs, :after_record) do
        {:complete, _} = done -> done
        :malformed -> :malformed
        :incomplete -> collect_tls_handshake(tail, next_hs)
      end
    end
  end

  defp collect_tls_handshake(_other, hs_acc) do
    case check_handshake_buffer(hs_acc, :non_handshake_record) do
      {:complete, _} = done -> done
      _ -> :malformed
    end
  end

  defp check_handshake_buffer(hs_acc, _phase) when byte_size(hs_acc) < 4, do: :incomplete

  defp check_handshake_buffer(<<0x01, hs_len::24, body::binary>>, _phase)
       when hs_len <= @sni_max_bytes do
    if byte_size(body) >= hs_len do
      <<ch_body::binary-size(^hs_len), _::binary>> = body
      {:complete, ch_body}
    else
      :incomplete
    end
  end

  defp check_handshake_buffer(_, _), do: :malformed

  defp verify_client_hello_sni(ch_body, raw, host_kind) do
    case extract_client_hello_sni(ch_body) do
      {:ok, :no_sni} ->
        {:forward, raw}

      {:ok, sni} ->
        case host_kind do
          {:name, expected_name} ->
            if String.downcase(sni) == String.downcase(expected_name) do
              {:forward, raw}
            else
              :abort
            end

          _ ->
            {:forward, raw}
        end

      :error ->
        case host_kind do
          {:name, _} -> :abort
          _ -> {:forward, raw}
        end
    end
  end

  @doc false
  def extract_client_hello_sni(
        <<_legacy_ver::16, _random::binary-size(32), sid_len::8, rest::binary>>
      )
      when byte_size(rest) >= sid_len + 2 do
    <<_sid::binary-size(^sid_len), cs_len::16, after_cs_len::binary>> = rest

    if cs_len >= 2 and rem(cs_len, 2) == 0 and byte_size(after_cs_len) >= cs_len + 1 do
      <<_cs::binary-size(^cs_len), comp_len::8, after_comp_len::binary>> = after_cs_len

      if comp_len >= 1 and byte_size(after_comp_len) >= comp_len do
        <<_comp::binary-size(^comp_len), ext_section::binary>> = after_comp_len
        parse_client_hello_extensions(ext_section)
      else
        :error
      end
    else
      :error
    end
  end

  def extract_client_hello_sni(_), do: :error

  defp parse_client_hello_extensions(<<>>), do: {:ok, :no_sni}

  defp parse_client_hello_extensions(<<ext_total_len::16, exts::binary>>)
       when byte_size(exts) == ext_total_len do
    walk_tls_extensions(exts, [])
  end

  defp parse_client_hello_extensions(_), do: :error

  defp walk_tls_extensions(<<>>, []), do: {:ok, :no_sni}
  defp walk_tls_extensions(<<>>, [single]), do: {:ok, single}
  defp walk_tls_extensions(<<>>, _multiple), do: :error

  defp walk_tls_extensions(<<ext_type::16, ext_len::16, rest::binary>>, found)
       when byte_size(rest) >= ext_len do
    <<ext_data::binary-size(^ext_len), tail::binary>> = rest

    if ext_type == 0x0000 do
      case parse_server_name_extension(ext_data) do
        {:ok, names} when names != [] -> walk_tls_extensions(tail, found ++ names)
        _ -> :error
      end
    else
      walk_tls_extensions(tail, found)
    end
  end

  defp walk_tls_extensions(_, _), do: :error

  defp parse_server_name_extension(<<list_len::16, list_bytes::binary>>)
       when list_len > 0 and byte_size(list_bytes) == list_len do
    walk_server_name_list(list_bytes, [])
  end

  defp parse_server_name_extension(_), do: :error

  defp walk_server_name_list(<<>>, acc), do: {:ok, Enum.reverse(acc)}

  defp walk_server_name_list(<<name_type::8, name_len::16, rest::binary>>, acc)
       when name_len > 0 and byte_size(rest) >= name_len do
    <<name::binary-size(^name_len), tail::binary>> = rest

    if name_type == 0x00 do
      if ascii_token?(name) do
        walk_server_name_list(tail, [name | acc])
      else
        :error
      end
    else
      walk_server_name_list(tail, acc)
    end
  end

  defp walk_server_name_list(_, _), do: :error

  defp recv_headers_short(_sock, acc, max) when byte_size(acc) > max, do: {:error, :bad_request}

  defp recv_headers_short(sock, acc, max) do
    if String.contains?(acc, "\r\n\r\n") do
      {:ok, acc}
    else
      case :gen_tcp.recv(sock, 0, 500) do
        {:ok, data} -> recv_headers_short(sock, acc <> data, max)
        {:error, _} -> {:error, :bad_request}
      end
    end
  end

  defp recv_headers(_sock, acc, max) when byte_size(acc) > max, do: {:error, :bad_request}

  defp recv_headers(sock, acc, max) do
    if String.contains?(acc, "\r\n\r\n") do
      {:ok, acc}
    else
      case :gen_tcp.recv(sock, 0, 5_000) do
        {:ok, data} -> recv_headers(sock, acc <> data, max)
        {:error, _} -> {:error, :bad_request}
      end
    end
  end

  defp parse_request(raw) do
    case String.split(raw, "\r\n\r\n", parts: 2) do
      [head, leftover] ->
        case String.split(head, "\r\n") do
          [request | headers] -> parse_connect_line(request, headers, leftover)
          _ -> {:error, :bad_request}
        end

      _ ->
        {:error, :bad_request}
    end
  end

  defp parse_connect_line(line, headers, leftover) do
    case String.split(line, " ", trim: true) do
      ["CONNECT", target, proto] when proto in ["HTTP/1.1", "HTTP/1.0"] ->
        case split_host_port(target) do
          {:ok, host, port} -> {:ok, host, port, headers, leftover}
          :error -> {:error, :bad_request}
        end

      _ ->
        {:error, :bad_request}
    end
  end

  defp split_host_port("[" <> rest) do
    case String.split(rest, "]:", parts: 2) do
      [host, port_s] when host != "" -> parse_port(host, port_s)
      _ -> :error
    end
  end

  defp split_host_port(target) do
    case String.split(target, ":", parts: 2) do
      [host, port_s] when host != "" -> parse_port(host, port_s)
      _ -> :error
    end
  end

  defp parse_port(host, port_s) do
    case Integer.parse(port_s) do
      {port, ""} when port in 1..65535 -> {:ok, host, port}
      _ -> :error
    end
  end

  defp check_auth(headers, token) do
    if Enum.any?(headers, &authorized_header?(&1, token)) do
      :ok
    else
      {:deny, :auth}
    end
  end

  defp authorized_header?(line, token) do
    case String.split(line, ":", parts: 2) do
      [name, value] ->
        String.downcase(String.trim(name)) == "proxy-authorization" and
          valid_proxy_auth?(String.trim(value), token)

      _ ->
        false
    end
  end

  defp valid_proxy_auth?(value, token) do
    case String.split(value, " ", parts: 2) do
      [scheme, rest] ->
        case String.downcase(scheme) do
          "basic" -> basic_matches?(String.trim(rest), token)
          "bearer" -> secure_compare(String.trim(rest), token)
          _ -> false
        end

      _ ->
        false
    end
  end

  defp basic_matches?(encoded, token) do
    case Base.decode64(encoded) do
      {:ok, decoded} ->
        case String.split(decoded, ":", parts: 2) do
          [_user, pass] -> secure_compare(pass, token)
          _ -> false
        end

      _ ->
        false
    end
  end

  defp secure_compare(left, right) when is_binary(left) and is_binary(right) do
    left_hash = :crypto.hash(:sha256, left)
    right_hash = :crypto.hash(:sha256, right)
    secure_compare_hash(left_hash, right_hash) and byte_size(left) == byte_size(right)
  end

  defp secure_compare(_, _), do: false

  defp secure_compare_hash(left, right) when byte_size(left) == byte_size(right) do
    Enum.zip(:binary.bin_to_list(left), :binary.bin_to_list(right))
    |> Enum.reduce(0, fn {a, b}, acc -> bor(acc, bxor(a, b)) end)
    |> Kernel.==(0)
  end

  defp reply(sock, status, phrase) do
    auth =
      if status == 407 do
        "Proxy-Authenticate: Basic realm=\"wally\"\r\n"
      else
        ""
      end

    message =
      "HTTP/1.1 #{status} #{phrase}\r\nContent-Length: 0\r\nConnection: close\r\n#{auth}\r\n"

    _ = :gen_tcp.send(sock, message)
    :ok
  end

  defp dial(ip, port) do
    :gen_tcp.connect(
      ip,
      port,
      [:binary, {:active, false}, {:packet, :raw}, {:nodelay, true}],
      @connect_timeout_ms
    )
  end

  defp decide_name(name, port, rules, resolver) do
    case resolver.(name) do
      {:ok, ips} when is_list(ips) and ips != [] ->
        cond do
          Enum.any?(ips, &blocked_ip?(&1, port, rules)) ->
            {:deny, :private_destination}

          true ->
            case Enum.find(ips, &acceptable_ip?(&1, port, rules)) do
              nil -> {:deny, :private_destination}
              ip -> {:allow, ip}
            end
        end

      _ ->
        {:deny, :resolve_failed}
    end
  end

  defp blocked_ip?(ip, port, rules) do
    private_or_metadata?(ip) and not rule_allows?(rules, ntoa(ip), port)
  end

  defp acceptable_ip?(ip, port, rules) do
    not private_or_metadata?(ip) or rule_allows?(rules, ntoa(ip), port)
  end

  defp rule_allows?(rules, canonical_host, port) do
    port not in @blocked_ports and
      Enum.any?(rules, fn
        {:host_only, ^canonical_host} -> port == 443
        {:host_port, ^canonical_host, ^port} -> true
        _ -> false
      end)
  end

  defp host_listed_any_port?(rules, canonical_host) do
    Enum.any?(rules, fn
      {:host_only, ^canonical_host} -> true
      {:host_port, ^canonical_host, _} -> true
      _ -> false
    end)
  end

  defp parse_rules(allowlist) do
    allowlist
    |> Enum.map(&parse_entry_rule/1)
    |> Enum.reject(&is_nil/1)
  end

  defp normalize_entry(raw) when is_binary(raw) do
    case parse_entry_rule(raw) do
      {:host_only, canonical} ->
        canonical

      {:host_port, canonical, port} ->
        if String.contains?(canonical, ":") do
          "[#{canonical}]:#{port}"
        else
          "#{canonical}:#{port}"
        end

      nil ->
        nil
    end
  end

  defp normalize_entry(_), do: nil

  defp parse_entry_rule(raw) when is_binary(raw) do
    trimmed = raw |> String.trim() |> String.downcase()

    cond do
      trimmed == "" or not ascii_token?(trimmed) ->
        nil

      String.starts_with?(trimmed, "[") ->
        parse_bracketed_entry(trimmed)

      true ->
        case normalize_host(trimmed) do
          {:ok, :ip, canonical, _tuple} ->
            {:host_only, canonical}

          {:ok, :name, name} ->
            {:host_only, name}

          :error ->
            parse_host_port_entry(trimmed)
        end
    end
  end

  defp parse_entry_rule(_), do: nil

  defp parse_bracketed_entry("[" <> rest) do
    cond do
      String.ends_with?(rest, "]") ->
        inner = binary_part(rest, 0, byte_size(rest) - 1)

        case normalize_host(inner) do
          {:ok, :ip, canonical, _tuple} -> {:host_only, canonical}
          _ -> nil
        end

      String.contains?(rest, "]:") ->
        case String.split(rest, "]:", parts: 2) do
          [inner, port_s] ->
            with {:ok, :ip, canonical, _tuple} <- normalize_host(inner),
                 {:ok, port} <- parse_allowed_port(port_s) do
              {:host_port, canonical, port}
            else
              _ -> nil
            end

          _ ->
            nil
        end

      true ->
        nil
    end
  end

  defp parse_host_port_entry(trimmed) do
    case String.split(trimmed, ":") do
      [host_part, port_s] ->
        with {:ok, port} <- parse_allowed_port(port_s) do
          case normalize_host(host_part) do
            {:ok, :ip, canonical, _tuple} -> {:host_port, canonical, port}
            {:ok, :name, name} -> {:host_port, name, port}
            :error -> nil
          end
        else
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp parse_allowed_port(port_s) do
    case Integer.parse(port_s) do
      {port, ""} when port in 1..65535 and port not in @blocked_ports -> {:ok, port}
      _ -> :error
    end
  end

  defp normalize_host(host) when is_binary(host) do
    trimmed = host |> String.trim() |> strip_one_trailing_dot() |> String.downcase()

    cond do
      trimmed == "" ->
        :error

      not ascii_token?(trimmed) ->
        :error

      true ->
        case parse_ip(trimmed) do
          {:ok, tuple} ->
            {:ok, :ip, ntoa(tuple), tuple}

          :error ->
            if hostname?(trimmed), do: {:ok, :name, trimmed}, else: :error
        end
    end
  end

  defp normalize_host(_), do: :error

  defp ascii_token?(value) do
    String.match?(value, ~r/\A[\x21-\x7e]+\z/) and
      not String.contains?(value, ["/", "\\", "@", "*", " "])
  end

  defp hostname?(name) do
    byte_size(name) <= 253 and Regex.match?(@hostname, name)
  end

  defp strip_one_trailing_dot(host) do
    size = byte_size(host)

    if size > 1 and :binary.at(host, size - 1) == ?. and :binary.at(host, size - 2) != ?. do
      binary_part(host, 0, size - 1)
    else
      host
    end
  end

  defp parse_ip(str) do
    case :inet.parse_address(String.to_charlist(str)) do
      {:ok, ip} -> {:ok, ip}
      _ -> :error
    end
  end

  defp ntoa(ip) do
    case :inet.ntoa(ip) do
      list when is_list(list) -> List.to_string(list)
      bin when is_binary(bin) -> bin
    end
  end

  def private_or_metadata?({a, b, c, _d} = ip) do
    cond do
      a == 0 or a == 10 or a == 127 -> true
      a == 100 and b >= 64 and b <= 127 -> true
      a == 169 and b == 254 -> true
      a == 172 and b >= 16 and b <= 31 -> true
      a == 192 and b == 0 and c == 0 -> true
      a == 192 and b == 168 -> true
      a == 198 and b in [18, 19] -> true
      a >= 224 -> true
      ip == {255, 255, 255, 255} -> true
      true -> false
    end
  end

  def private_or_metadata?({0, 0, 0, 0, 0, 0, 0, 0}), do: true
  def private_or_metadata?({0, 0, 0, 0, 0, 0, 0, 1}), do: true

  def private_or_metadata?({0, 0, 0, 0, 0, 0, hi, lo}) do
    private_or_metadata?({bsr(hi, 8), band(hi, 0xFF), bsr(lo, 8), band(lo, 0xFF)})
  end

  def private_or_metadata?({0, 0, 0, 0, 0, 0xFFFF, hi, lo}) do
    private_or_metadata?({bsr(hi, 8), band(hi, 0xFF), bsr(lo, 8), band(lo, 0xFF)})
  end

  def private_or_metadata?({0x0064, 0xFF9B, _, _, _, _, _, _}), do: true
  def private_or_metadata?({0x2002, _, _, _, _, _, _, _}), do: true
  def private_or_metadata?({0x2001, 0x0000, _, _, _, _, _, _}), do: true

  def private_or_metadata?({first, _, _, _, _, _, _, _})
      when first >= 0xFC00 and first <= 0xFDFF,
      do: true

  def private_or_metadata?({first, _, _, _, _, _, _, _})
      when first >= 0xFE80 and first <= 0xFEBF,
      do: true

  def private_or_metadata?({first, _, _, _, _, _, _, _}) when first >= 0xFF00, do: true
  def private_or_metadata?(_), do: false

  defp detect_bind_plan(runtime_path, opts) do
    keep_network? = Keyword.get(opts, :keep_network, false) == true

    case Keyword.get(opts, :network) do
      existing when is_binary(existing) and existing != "" ->
        inspect_existing_internal_plan(runtime_path, existing)

      _ ->
        create_ephemeral_internal_plan(runtime_path, Keyword.get(opts, :job_id), keep_network?)
    end
  end

  defp inspect_existing_internal_plan(runtime_path, network) do
    with {:ok, gateway, subnet} <- inspect_internal_network(runtime_path, network),
         {:ok, ip} <- pick_ip(gateway, subnet),
         true <- safe_internal_listen?(ip, subnet) do
      {:ok,
       %{
         listen_ip: ip,
         advertise_host: ntoa(ip),
         network_args: ["--network=#{network}"],
         network: network,
         created_network: nil,
         runtime_path: runtime_path,
         mode: :services_internal
       }}
    else
      _ -> {:error, :egress_bind_unavailable}
    end
  end

  defp create_ephemeral_internal_plan(runtime_path, job_id, keep_network?) do
    net_name = @egress_net_prefix <> token_for(job_id)

    with true <- safe_network?(net_name),
         :ok <- create_internal_network(runtime_path, net_name) do
      with {:ok, gateway, subnet} <- inspect_internal_network(runtime_path, net_name),
           {:ok, ip} <- pick_ip(gateway, subnet),
           true <- safe_internal_listen?(ip, subnet) do
        if keep_network? do
          {:ok,
           %{
             listen_ip: ip,
             advertise_host: ntoa(ip),
             network_args: ["--network=#{net_name}"],
             network: net_name,
             created_network: net_name,
             runtime_path: runtime_path,
             mode: :ephemeral_internal
           }}
        else
          _ = remove_network(runtime_path, net_name)

          {:ok,
           %{
             listen_ip: ip,
             advertise_host: ntoa(ip),
             network_args: ["--network=#{net_name}"],
             network: net_name,
             created_network: nil,
             runtime_path: runtime_path,
             mode: :ephemeral_internal
           }}
        end
      else
        _ ->
          _ = remove_network(runtime_path, net_name)
          {:error, :egress_bind_unavailable}
      end
    else
      _ -> {:error, :egress_bind_unavailable}
    end
  end

  defp create_internal_network(runtime_path, net_name) do
    case cmd(runtime_path, ["network", "create", "--internal", net_name]) do
      {_, 0} -> :ok
      _ -> :error
    end
  end

  defp remove_network(runtime_path, net_name) do
    if safe_network?(net_name) do
      _ = cmd(runtime_path, ["network", "rm", net_name])
    end

    :ok
  end

  defp inspect_internal_network(runtime_path, network) do
    case cmd(runtime_path, ["network", "inspect", network]) do
      {out, 0} ->
        case parse_network_inspect_json(out) do
          {:ok, gateway, subnet} -> {:ok, gateway, subnet}
          :not_internal -> :error
          :fallback -> inspect_network_formatted(runtime_path, network, out)
        end

      _ ->
        :error
    end
  end

  defp inspect_network_formatted(runtime_path, network, prev_out) do
    case parse_first_ipv4(prev_out) do
      {:ok, gw, subnet} ->
        {:ok, gw, subnet}

      :error ->
        args = [
          "network",
          "inspect",
          network,
          "--format",
          "{{range .IPAM.Config}}{{.Gateway}} {{.Subnet}}\n{{end}}"
        ]

        case cmd(runtime_path, args) do
          {out, 0} -> parse_first_ipv4(out)
          _ -> :error
        end
    end
  end

  defp parse_network_inspect_json(out) when is_binary(out) do
    case Jason.decode(out) do
      {:ok, [entry | _]} when is_map(entry) ->
        extract_json_ipam(entry)

      {:ok, entry} when is_map(entry) ->
        extract_json_ipam(entry)

      _ ->
        :fallback
    end
  end

  defp extract_json_ipam(entry) do
    internal_flag =
      cond do
        Map.has_key?(entry, "Internal") -> entry["Internal"]
        Map.has_key?(entry, "internal") -> entry["internal"]
        true -> true
      end

    if internal_flag == false do
      :not_internal
    else
      configs =
        (get_in(entry, ["IPAM", "Config"]) || []) ++
          (entry["subnets"] || [])

      Enum.find_value(configs, :fallback, fn cfg ->
        if is_map(cfg) do
          cidr = cfg["Subnet"] || cfg["subnet"]
          gw = cfg["Gateway"] || cfg["gateway"]

          case is_binary(cidr) && parse_cidr(cidr) do
            {:ok, subnet} ->
              gw_ip =
                case is_binary(gw) && parse_ip(gw) do
                  {:ok, tuple} when tuple_size(tuple) == 4 -> tuple
                  _ -> nil
                end

              {:ok, gw_ip, subnet}

            _ ->
              nil
          end
        else
          nil
        end
      end)
    end
  end

  defp parse_first_ipv4(out) do
    out
    |> String.split("\n", trim: true)
    |> Enum.find_value(:error, fn line ->
      case String.split(line, " ", trim: true) do
        [gw, cidr | _] ->
          with {:ok, gw_ip} <- parse_ip(gw),
               true <- tuple_size(gw_ip) == 4,
               {:ok, subnet} <- parse_cidr(cidr) do
            {:ok, gw_ip, subnet}
          else
            _ -> nil
          end

        [cidr] ->
          case parse_cidr(cidr) do
            {:ok, subnet} -> {:ok, nil, subnet}
            _ -> nil
          end

        _ ->
          nil
      end
    end)
  end

  defp parse_cidr(cidr) do
    case String.split(cidr, "/", parts: 2) do
      [addr, len_s] ->
        with {:ok, ip} <- parse_ip(addr),
             true <- tuple_size(ip) == 4,
             {len, ""} <- Integer.parse(len_s),
             true <- len in 0..32 do
          {:ok, {ip, prefix_to_mask(len)}}
        else
          _ -> :error
        end

      _ ->
        :error
    end
  end

  defp prefix_to_mask(0), do: {0, 0, 0, 0}
  defp prefix_to_mask(32), do: {255, 255, 255, 255}

  defp prefix_to_mask(len) when len > 0 and len < 32 do
    mask = bsl(0xFFFFFFFF, 32 - len) &&& 0xFFFFFFFF
    {bsr(mask, 24) &&& 0xFF, bsr(mask, 16) &&& 0xFF, bsr(mask, 8) &&& 0xFF, mask &&& 0xFF}
  end

  defp pick_ip(gateway, subnet) do
    local = local_ipv4()

    cond do
      is_tuple(gateway) and gateway in local ->
        {:ok, gateway}

      true ->
        case Enum.find(local, &in_subnet?(&1, subnet)) do
          nil -> :error
          ip -> {:ok, ip}
        end
    end
  end

  defp get_ifaddrs do
    case Application.get_env(:wally_west, :egress_ifaddrs) do
      {:ok, ifs} when is_list(ifs) -> {:ok, ifs}
      ifs when is_list(ifs) -> {:ok, ifs}
      _ -> :inet.getifaddrs()
    end
  end

  defp local_ipv4 do
    case get_ifaddrs() do
      {:ok, ifs} ->
        Enum.flat_map(ifs, fn {_name, opts} ->
          for {:addr, {a, b, c, d}} <- opts, a != 127 and a != 0, do: {a, b, c, d}
        end)

      _ ->
        []
    end
  end

  defp safe_internal_listen?(ip, subnet) do
    cond do
      wildcard?(ip) -> false
      elem(ip, 0) in [0, 127] -> false
      not in_subnet?(ip, subnet) -> false
      lan_slash24?(subnet) -> false
      bridge_device_addr?(ip) -> true
      true -> false
    end
  end

  defp lan_slash24?({{192, 168, _, _}, _} = subnet), do: subnet_prefix(subnet) >= 24
  defp lan_slash24?(_), do: false

  defp subnet_prefix({_ip, mask}) do
    <<bits::32>> =
      <<elem(mask, 0), elem(mask, 1), elem(mask, 2), elem(mask, 3)>>

    count_ones(bits, 0)
  end

  defp count_ones(0, n), do: n

  defp count_ones(mask, n) when n < 32 do
    if band(mask, 0x80000000) == 0 do
      n
    else
      count_ones(bsl(mask, 1) &&& 0xFFFFFFFF, n + 1)
    end
  end

  defp count_ones(_, n), do: n

  defp in_subnet?({a, b, c, d}, {{ba, bb, bc, bd}, {ma, mb, mc, md}}) do
    band(a, ma) == band(ba, ma) and band(b, mb) == band(bb, mb) and
      band(c, mc) == band(bc, mc) and band(d, md) == band(bd, md)
  end

  defp in_subnet?(_, _), do: false

  defp bridge_device_addr?(ip) do
    case iface_for(ip) do
      {:ok, name} -> bridge_iface?(name)
      _ -> false
    end
  end

  defp iface_for(ip) do
    case get_ifaddrs() do
      {:ok, ifs} ->
        Enum.find_value(ifs, :error, fn {name, opts} ->
          if Enum.any?(opts, &(&1 == {:addr, ip})), do: {:ok, to_string(name)}
        end)

      _ ->
        :error
    end
  end

  defp bridge_iface?(name) do
    String.starts_with?(name, [
      "docker",
      "br-",
      "cni",
      "podman",
      "veth",
      "virbr",
      "netavark"
    ])
  end

  defp bindable_ip?({a, b, c, d})
       when a in 1..223 and b in 0..255 and c in 0..255 and d in 0..255 do
    a != 0 and {a, b, c, d} != {0, 0, 0, 0}
  end

  defp bindable_ip?(_), do: false

  defp wildcard?({0, 0, 0, 0}), do: true
  defp wildcard?({0, 0, 0, 0, 0, 0, 0, 0}), do: true
  defp wildcard?(_), do: false

  defp list_prefixed_networks(runtime_path) do
    case cmd(runtime_path, ["network", "ls", "--format", "{{.Name}}"]) do
      {out, 0} ->
        out
        |> String.split("\n", trim: true)
        |> Enum.map(&String.trim/1)
        |> Enum.filter(&String.starts_with?(&1, @egress_net_prefix))
        |> Enum.filter(&safe_network?/1)

      _ ->
        []
    end
  end

  defp containers_on_network(runtime_path, network) do
    case cmd(runtime_path, ["ps", "-aq", "--filter", "network=#{network}"]) do
      {out, 0} ->
        out
        |> String.split("\n", trim: true)
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == ""))

      _ ->
        []
    end
  end

  defp stop_container(runtime_path, name) when is_binary(name) do
    if Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_.-]*\z/, name) do
      _ = cmd(runtime_path, ["stop", "-t", "3", name])
      _ = cmd(runtime_path, ["rm", name])
    end

    :ok
  rescue
    _ -> :ok
  end

  defp stop_container(_, _), do: :ok

  defp cmd(runtime_path, args) do
    System.cmd(runtime_path, args, stderr_to_stdout: true)
  rescue
    _ -> {"", 1}
  end

  defp token_for(job_id) when is_binary(job_id) and job_id != "" do
    safe =
      job_id
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]/, "")
      |> String.slice(0, 20)

    suffix = WallyWest.Ids.new() |> String.slice(0, 8)
    if safe == "", do: suffix, else: safe <> suffix
  end

  defp token_for(_), do: WallyWest.Ids.new() |> String.slice(0, 16)

  defp safe_network?(name) when is_binary(name) do
    String.starts_with?(name, @egress_net_prefix) and
      Regex.match?(~r/\A[a-z0-9][a-z0-9_.-]{0,62}\z/, name)
  end

  defp safe_network?(_), do: false
end
