defmodule WallyWest.PluginHttp do
  @moduledoc """
  Cliente HTTP único IP-pinned para o SDK de plugins (gateway, health check e webhooks)
  conforme ADR-119 §8.2 e Emendas E-02/E-11/E-16.
  Utiliza exclusivamente `WallyWest.Integrations.resolve_pinned_extension_url/2`.
  """

  @infra_denied_ports [
    22,
    23,
    25,
    111,
    135,
    139,
    445,
    2049,
    2375,
    2376,
    2379,
    2380,
    3306,
    5432,
    5984,
    6333,
    6334,
    6379,
    6443,
    8006,
    8086,
    9200,
    9300,
    10_250,
    11_211,
    27_017,
    8460,
    8461,
    8462,
    8463
  ]

  @default_connect_timeout_ms 2_000
  @default_timeout_ms 15_000
  @default_max_response_bytes 4 * 1024 * 1024

  def infra_denied_ports do
    extra =
      case System.get_env("WALLY_PLUGIN_DENY_PORTS") do
        val when is_binary(val) ->
          val
          |> String.split(",", trim: true)
          |> Enum.flat_map(fn item ->
            case Integer.parse(String.trim(item)) do
              {p, ""} when p >= 1 and p <= 65_535 -> [p]
              _ -> []
            end
          end)

        _ ->
          []
      end

    Enum.uniq(@infra_denied_ports ++ extra)
  end

  def allow_private_env? do
    case Application.get_env(:wally_west, :plugin_allow_private) do
      val when is_boolean(val) ->
        val

      _ ->
        case System.get_env("WALLY_PLUGIN_ALLOW_PRIVATE_BACKENDS") do
          nil -> true
          val -> String.downcase(String.trim(val)) not in ["0", "false", "no", "off"]
        end
    end
  end

  def allow_loopback_env? do
    case Application.get_env(:wally_west, :plugin_allow_loopback) do
      val when is_boolean(val) ->
        val

      _ ->
        case System.get_env("WALLY_PLUGIN_ALLOW_LOOPBACK") do
          val when is_binary(val) -> String.downcase(String.trim(val)) in ["1", "true", "yes"]
          _ -> false
        end
    end
  end

  def backend_allow_list do
    case Application.get_env(:wally_west, :plugin_backend_allow) do
      list when is_list(list) ->
        list

      _ ->
        case System.get_env("WALLY_PLUGIN_BACKEND_ALLOW") do
          val when is_binary(val) ->
            val
            |> String.split(",", trim: true)
            |> Enum.map(&String.trim/1)
            |> Enum.reject(&(&1 == ""))

          _ ->
            []
        end
    end
  end

  @doc """
  Resolve e valida uma URL de backend de plugin usando o resolvedor IP-pinned.
  `opts` pode incluir `allow_private` (ex.: `true` na instalação/enable para descoberta de IPs,
  ou `allow_private_env?() and has_backend_ack?` em runtime).
  """
  def resolve_backend(url, opts \\ []) when is_binary(url) do
    allow_private? = Keyword.get(opts, :allow_private, allow_private_env?())
    allow_loopback? = Keyword.get(opts, :allow_loopback, allow_loopback_env?())
    strict_syntax? = Keyword.get(opts, :strict_syntax, true)
    require_https_public? = Keyword.get(opts, :require_https_public, true)

    WallyWest.Integrations.resolve_pinned_extension_url(url,
      allow_private: allow_private?,
      allow_loopback: allow_loopback?,
      deny_ports: infra_denied_ports(),
      deny_local_listeners: true,
      allow_list: backend_allow_list(),
      require_https_public: require_https_public?,
      strict_syntax: strict_syntax?,
      timeout_ms: Keyword.get(opts, :dns_timeout_ms, 2_000),
      resolver: Keyword.get(opts, :resolver)
    )
  end

  @doc """
  Executa uma requisição HTTP/HTTPS IP-pinned para o backend de um plugin.
  Suporta `:get | :head | :post | :put | :patch | :delete`, streaming contado com
  cancelamento imediato ao exceder `max_response_bytes`, sem redirects e sem logs de dados sensíveis.
  """
  def request(method, url, headers \\ [], body \\ nil, opts \\ [])
      when method in [:get, :head, :post, :put, :patch, :delete] and is_binary(url) do
    case Application.get_env(:wally_west, :plugin_http_adapter) do
      fun when is_function(fun, 5) ->
        fun.(method, url, headers, body, opts)

      _ ->
        do_pinned_request(method, url, headers, body, opts)
    end
  end

  defp do_pinned_request(method, url, headers, body, opts) do
    # O gateway já constrói a URL por segmentos recodificados + query validada;
    # o parser de base URL não precisa rejeitar query nem percent-encoding em runtime.
    resolve_opts = [
      allow_private: Keyword.get(opts, :allow_private, allow_private_env?()),
      allow_loopback: Keyword.get(opts, :allow_loopback, allow_loopback_env?()),
      strict_syntax: false,
      require_https_public: Keyword.get(opts, :require_https_public, true),
      resolver: Keyword.get(opts, :resolver)
    ]

    case resolve_backend(url, resolve_opts) do
      {:ok, pinned} ->
        execute_httpc(method, pinned, headers, body, opts)

      {:error, :https_required} ->
        {:error, :https_required}

      {:error, :backend_url_blocked} ->
        {:error, :backend_url_blocked}

      {:error, :invalid_base_url} ->
        {:error, :backend_url_blocked}

      {:error, _} ->
        {:error, :plugin_backend_error}
    end
  end

  defp execute_httpc(method, pinned, headers, body, opts) do
    timeout_ms = Keyword.get(opts, :timeout_ms, @default_timeout_ms)
    connect_timeout_ms = Keyword.get(opts, :connect_timeout_ms, @default_connect_timeout_ms)
    max_bytes = Keyword.get(opts, :max_response_bytes, @default_max_response_bytes)

    body_bin = if is_binary(body), do: body, else: ""

    cleaned_headers =
      headers
      |> Enum.reject(fn {k, _v} ->
        String.downcase(to_string(k)) in [
          "host",
          "connection",
          "content-length",
          "transfer-encoding"
        ]
      end)

    base_headers =
      [
        {~c"host", String.to_charlist(pinned.host_header)},
        {~c"connection", ~c"close"}
      ] ++
        Enum.map(cleaned_headers, fn {k, v} ->
          {String.to_charlist(String.downcase(to_string(k))), String.to_charlist(to_string(v))}
        end)

    http_opts =
      [
        timeout: timeout_ms,
        connect_timeout: connect_timeout_ms,
        autoredirect: false,
        relaxed: false
      ] ++ ssl_opts(pinned)

    req_opts = [sync: false, stream: :self, body_format: :binary]

    request_tuple =
      if method in [:get, :head] do
        {String.to_charlist(pinned.pinned_url), base_headers}
      else
        content_type =
          case List.keyfind(base_headers, ~c"content-type", 0) do
            {_, ct} -> ct
            nil -> ~c"application/octet-stream"
          end

        hdrs_with_cl =
          base_headers
          |> List.keydelete(~c"content-type", 0)
          |> Kernel.++([{~c"content-length", Integer.to_charlist(byte_size(body_bin))}])

        {String.to_charlist(pinned.pinned_url), hdrs_with_cl, content_type, body_bin}
      end

    deadline = System.monotonic_time(:millisecond) + timeout_ms

    case :httpc.request(method, request_tuple, http_opts, req_opts) do
      {:ok, req_id} ->
        receive_stream(req_id, deadline, max_bytes, nil, [], [], 0)

      {:error, :timeout} ->
        {:error, :plugin_backend_timeout}

      {:error, _reason} ->
        {:error, :plugin_backend_error}
    end
  end

  defp receive_stream(req_id, deadline, max_bytes, status, resp_headers, chunks, acc_bytes) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {:http, {^req_id, :stream_start, raw_headers}} ->
        # Se stream_start não traz status (ocorre em alguns cenários), assumir 200.
        hdrs = normalize_resp_headers(raw_headers)

        case check_declared_content_length(hdrs, max_bytes) do
          :ok ->
            receive_stream(req_id, deadline, max_bytes, status || 200, hdrs, chunks, acc_bytes)

          {:error, reason} ->
            _ = :httpc.cancel_request(req_id)
            {:error, reason}
        end

      {:http, {^req_id, :stream_start, raw_headers, _pid}} ->
        hdrs = normalize_resp_headers(raw_headers)

        case check_declared_content_length(hdrs, max_bytes) do
          :ok ->
            receive_stream(req_id, deadline, max_bytes, status || 200, hdrs, chunks, acc_bytes)

          {:error, reason} ->
            _ = :httpc.cancel_request(req_id)
            {:error, reason}
        end

      {:http, {^req_id, :stream, bin}} ->
        next_bytes = acc_bytes + byte_size(bin)

        if next_bytes > max_bytes do
          _ = :httpc.cancel_request(req_id)
          {:error, :gateway_response_too_large}
        else
          receive_stream(
            req_id,
            deadline,
            max_bytes,
            status || 200,
            resp_headers,
            [bin | chunks],
            next_bytes
          )
        end

      {:http, {^req_id, :stream_end, trailing_headers}} ->
        final_headers = resp_headers ++ normalize_resp_headers(trailing_headers)
        body = chunks |> Enum.reverse() |> IO.iodata_to_binary()
        finalize_response(status || 200, final_headers, body)

      {:http, {^req_id, {{_, code, _}, raw_headers, body}}} ->
        hdrs = normalize_resp_headers(raw_headers)
        body_bin = IO.iodata_to_binary(body)

        cond do
          code >= 300 and code < 400 ->
            {:error, :plugin_backend_redirect_blocked}

          byte_size(body_bin) > max_bytes ->
            {:error, :gateway_response_too_large}

          true ->
            finalize_response(code, hdrs, body_bin)
        end

      {:http, {^req_id, {:error, :timeout}}} ->
        {:error, :plugin_backend_timeout}

      {:http, {^req_id, {:error, _reason}}} ->
        {:error, :plugin_backend_error}
    after
      remaining ->
        _ = :httpc.cancel_request(req_id)
        {:error, :plugin_backend_timeout}
    end
  end

  defp finalize_response(status, _headers, _body) when status >= 300 and status < 400 do
    {:error, :plugin_backend_redirect_blocked}
  end

  defp finalize_response(status, headers, body) do
    {:ok, %{status: status, headers: headers, body: body}}
  end

  defp check_declared_content_length(headers, max_bytes) do
    case Enum.find(headers, fn {k, _} -> k == "content-length" end) do
      {_, val} ->
        case Integer.parse(String.trim(val)) do
          {n, ""} when n > max_bytes -> {:error, :gateway_response_too_large}
          _ -> :ok
        end

      nil ->
        :ok
    end
  end

  defp normalize_resp_headers(raw_headers) when is_list(raw_headers) do
    Enum.map(raw_headers, fn {k, v} ->
      {k |> to_string() |> String.downcase(), to_string(v)}
    end)
  end

  defp normalize_resp_headers(_), do: []

  defp ssl_opts(%{scheme: "https", host: host}) do
    [
      ssl: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        depth: 4,
        server_name_indication: String.to_charlist(host),
        customize_hostname_check: [
          match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
        ]
      ]
    ]
  end

  defp ssl_opts(_), do: []
end
