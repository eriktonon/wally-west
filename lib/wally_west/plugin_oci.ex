defmodule WallyWest.PluginOci do
  @moduledoc """
  Cliente OCI Distribution Spec v2 com pinning imutável por digest (`@sha256:<64-hex>`),
  proteção anti-SSRF e verificação criptográfica fail-closed de assinatura Ed25519 de pacotes
  do Plugin SDK v1.0 (`Issue #11`).

  ## Garantias de Supply Chain & Segurança de Rede
  - **Pinning Imutável Obrigatório**: toda referência `oci://` sem `@sha256:<64-hex>` falha com
    `{:error, :unpinned_oci_digest}`.
  - **Anti-SSRF Multi-Camada**: bloqueia incondicionalmente `169.254.0.0/16` (cloud IMDS),
    `100.64.0.0/10`, `0.0.0.0/8`, `fe80::/10`, `fd00:ec2::/32` e portas de infraestrutura
    (`WallyWest.PluginHttp.infra_denied_ports/0`). Loopback e redes RFC1918/ULA exigem listagem
    explícita em `WALLY_PLUGIN_OCI_ALLOW_PRIVATE_REGISTRIES`; registries públicos exigem `https://`.
    O mesmo filtro valida `WWW-Authenticate: Bearer realm="..."` e redirecionamentos de blob CDN/S3
    (removendo `Authorization` em redirecionamentos cross-host).
  - **Verificação Ed25519 Pré-Extração**: `verify_package_signature/3` valida a assinatura
    criptográfica contra `WALLY_PLUGIN_TRUSTED_PUBKEYS` antes de inflar ou extrair qualquer byte
    do arquivo `.tgz`.
  """

  import Bitwise

  @max_manifest_bytes 1_048_576
  @max_token_bytes 65_536
  @max_blob_bytes 16_777_216
  @default_connect_timeout_ms 3_000
  @default_timeout_ms 20_000
  @max_redirects 3

  @sha256_hex_regex ~r/\A[0-9a-f]{64}\z/
  @digest_suffix_regex ~r/\Asha256:([0-9a-fA-F]{64})\z/
  @repo_regex ~r/\A[a-z0-9]+(?:[._-][a-z0-9]+)*(?:\/[a-z0-9]+(?:[._-][a-z0-9]+)*)*\z/
  @tag_regex ~r/\A[A-Za-z0-9_][A-Za-z0-9._-]{0,127}\z/
  @hostname_regex ~r/\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*\z/

  @accepted_manifest_media_types [
    "application/vnd.oci.image.manifest.v1+json",
    "application/vnd.docker.distribution.manifest.v2+json",
    "application/json"
  ]

  @preferred_plugin_layer_media_type "application/vnd.wally.plugin.package.v1+tar+gzip"

  @accepted_layer_media_types [
    @preferred_plugin_layer_media_type,
    "application/vnd.oci.image.layer.v1.tar+gzip",
    "application/vnd.docker.image.rootfs.diff.tar.gzip",
    "application/gzip",
    "application/x-gzip",
    "application/tar+gzip"
  ]

  @sig_annotation_key "org.wallywest.plugin.signature.ed25519"
  @kid_annotation_key "org.wallywest.plugin.key_id"

  def max_blob_bytes, do: @max_blob_bytes
  def signature_annotation_key, do: @sig_annotation_key
  def key_id_annotation_key, do: @kid_annotation_key

  # ============================================================================
  # 1. OCI Reference Parser & Anti-SSRF Validation
  # ============================================================================

  @doc """
  Valida e normaliza uma referência OCI pinada por digest:
    * `oci://<registry>/<repository>@sha256:<64-hex>`
    * `oci://<registry>/<repository>:<tag>@sha256:<64-hex>`

  Rejeita qualquer referência sem `@sha256:<64-hex>` com `{:error, :unpinned_oci_digest}`
  e aplica bloqueio anti-SSRF sobre `<registry>`.
  """
  def parse_oci_ref(oci_ref, opts \\ [])

  def parse_oci_ref(oci_ref, opts) when is_binary(oci_ref) and is_list(opts) do
    trimmed = String.trim(oci_ref)

    cond do
      not String.starts_with?(trimmed, "oci://") ->
        {:error, :invalid_oci_ref}

      byte_size(trimmed) > 512 or String.match?(trimmed, ~r/[\s\x00-\x1f\x7f\\?#%]/) ->
        {:error, :invalid_oci_ref}

      true ->
        rest = String.replace_prefix(trimmed, "oci://", "")

        case split_at_digest(rest) do
          {:error, _} = err ->
            err

          {:ok, before_at, digest_hex} ->
            with {:ok, registry_raw, repo_tag_raw} <- split_registry_and_path(before_at),
                 {:ok, repository, tag} <- parse_repo_and_tag(repo_tag_raw),
                 {:ok, reg_info} <- parse_and_validate_registry(registry_raw, opts) do
              api_host = normalize_docker_hub_host(reg_info.host)
              api_authority = format_authority(api_host, reg_info.port, reg_info.scheme)

              api_repo =
                if api_host == "registry-1.docker.io" and not String.contains?(repository, "/") do
                  "library/" <> repository
                else
                  repository
                end

              tag_part = if is_binary(tag), do: ":" <> tag, else: ""

              canonical =
                "oci://#{reg_info.display_authority}/#{repository}#{tag_part}@sha256:#{digest_hex}"

              {:ok,
               %{
                 oci_ref: canonical,
                 scheme: reg_info.scheme,
                 registry: reg_info.display_authority,
                 api_authority: api_authority,
                 host: api_host,
                 port: reg_info.port,
                 repository: repository,
                 api_repository: api_repo,
                 tag: tag,
                 digest: "sha256:" <> digest_hex,
                 digest_hex: digest_hex,
                 private_allowed?: reg_info.private_allowed?
               }}
            end
        end
    end
  end

  def parse_oci_ref(_, _), do: {:error, :invalid_oci_ref}

  defp split_at_digest(rest) do
    case String.split(rest, "@") do
      [_no_digest] ->
        {:error, :unpinned_oci_digest}

      [before_at, digest_part] when before_at != "" ->
        case Regex.run(@digest_suffix_regex, digest_part) do
          [_, hex64] -> {:ok, before_at, String.downcase(hex64)}
          _ -> {:error, :unpinned_oci_digest}
        end

      _ ->
        {:error, :invalid_oci_ref}
    end
  end

  defp split_registry_and_path(before_at) do
    case String.split(before_at, "/", parts: 2) do
      [reg, repo_tag] when reg != "" and repo_tag != "" ->
        {:ok, reg, repo_tag}

      _ ->
        {:error, :invalid_oci_ref}
    end
  end

  defp parse_repo_and_tag(repo_tag_raw) do
    if String.contains?(repo_tag_raw, "..") or byte_size(repo_tag_raw) > 255 do
      {:error, :invalid_oci_ref}
    else
      case String.split(repo_tag_raw, ":") do
        [repo] ->
          if Regex.match?(@repo_regex, repo),
            do: {:ok, repo, nil},
            else: {:error, :invalid_oci_ref}

        [repo, tag] ->
          if Regex.match?(@repo_regex, repo) and Regex.match?(@tag_regex, tag) do
            {:ok, repo, tag}
          else
            {:error, :invalid_oci_ref}
          end

        _ ->
          {:error, :invalid_oci_ref}
      end
    end
  end

  defp parse_and_validate_registry(registry_raw, opts) do
    with {:ok, host, explicit_port} <- parse_host_and_port(registry_raw),
         {:ok, host_kind} <- classify_host(host) do
      allow_entries = parse_allowed_private_registries(opts)
      insecure_opt? = insecure_http_opt?(opts)

      matched_entry = find_matching_private_entry(allow_entries, host, explicit_port)
      private_allowed? = not is_nil(matched_entry)

      scheme =
        cond do
          is_map(matched_entry) and matched_entry.scheme == "http" -> "http"
          is_map(matched_entry) and matched_entry.scheme == "https" -> "https"
          private_allowed? and insecure_opt? -> "http"
          true -> "https"
        end

      eff_port = explicit_port || if(scheme == "http", do: 80, else: 443)

      cond do
        not private_allowed? and insecure_opt? ->
          {:error, :https_required}

        eff_port in WallyWest.PluginHttp.infra_denied_ports() ->
          {:error, :oci_registry_blocked}

        host_kind == :always_blocked ->
          {:error, :oci_registry_blocked}

        host_kind in [:loopback, :private] and not private_allowed? ->
          {:error, :oci_registry_blocked}

        true ->
          display = format_authority(host, explicit_port, nil)

          {:ok,
           %{
             host: host,
             port: eff_port,
             scheme: scheme,
             private_allowed?: private_allowed?,
             display_authority: display
           }}
      end
    end
  end

  defp parse_host_and_port("[" <> rest) do
    case String.split(rest, "]", parts: 2) do
      [ipv6_str, ""] ->
        with {:ok, norm_ip} <- parse_ipv6_literal(ipv6_str) do
          {:ok, norm_ip, nil}
        end

      [ipv6_str, ":" <> port_str] ->
        with {:ok, norm_ip} <- parse_ipv6_literal(ipv6_str),
             {:ok, port} <- parse_port(port_str) do
          {:ok, norm_ip, port}
        end

      _ ->
        {:error, :invalid_oci_ref}
    end
  end

  defp parse_host_and_port(raw) when is_binary(raw) do
    case String.split(raw, ":") do
      [host_str] ->
        normalize_host(host_str, nil)

      [host_str, port_str] ->
        with {:ok, port} <- parse_port(port_str) do
          normalize_host(host_str, port)
        end

      _ ->
        {:error, :invalid_oci_ref}
    end
  end

  defp normalize_host(host_str, port) do
    down = String.downcase(String.trim(host_str))

    cond do
      down == "" or byte_size(down) > 253 or String.ends_with?(down, ".") ->
        {:error, :invalid_oci_ref}

      looks_like_ipv4_candidate?(down) ->
        case parse_canonical_ipv4(down) do
          {:ok, _tuple} -> {:ok, down, port}
          :error -> {:error, :oci_registry_blocked}
        end

      Regex.match?(@hostname_regex, down) ->
        {:ok, down, port}

      true ->
        {:error, :invalid_oci_ref}
    end
  end

  defp parse_ipv6_literal(ipv6_str) do
    down = String.downcase(String.trim(ipv6_str))

    case :inet.parse_ipv6strict_address(String.to_charlist(down)) do
      {:ok, tuple} when tuple_size(tuple) == 8 ->
        {:ok, tuple |> :inet.ntoa() |> List.to_string() |> String.downcase()}

      _ ->
        {:error, :invalid_oci_ref}
    end
  end

  defp parse_port(port_str) do
    case Integer.parse(port_str) do
      {p, ""} when p >= 1 and p <= 65_535 -> {:ok, p}
      _ -> {:error, :invalid_oci_ref}
    end
  end

  defp looks_like_ipv4_candidate?(host) do
    Regex.match?(~r/\A[0-9.xXa-fA-F]+\z/, host) and
      (Regex.match?(~r/\A\d+\z/, host) or
         String.starts_with?(host, "0x") or
         Regex.match?(~r/\A[0-9.]+\z/, host))
  end

  defp parse_canonical_ipv4(host) do
    parts = String.split(host, ".")

    if length(parts) == 4 and
         Enum.all?(parts, fn p ->
           p != "" and not (byte_size(p) > 1 and String.starts_with?(p, "0")) and
             match?({n, ""} when n >= 0 and n <= 255, Integer.parse(p))
         end) do
      [a, b, c, d] = Enum.map(parts, &String.to_integer/1)
      {:ok, {a, b, c, d}}
    else
      :error
    end
  end

  defp classify_host(host) do
    cond do
      host in [
        "metadata.google.internal",
        "metadata.internal",
        "metadata",
        "instance-data",
        "169.254.169.254"
      ] ->
        {:ok, :always_blocked}

      host == "localhost" or String.ends_with?(host, ".localhost") ->
        {:ok, :loopback}

      String.ends_with?(host, ".internal") or String.ends_with?(host, ".local") ->
        {:ok, :private}

      true ->
        case :inet.parse_strict_address(String.to_charlist(host)) do
          {:ok, ip_tuple} -> {:ok, classify_ip_tuple(ip_tuple)}
          {:error, _} -> {:ok, :public_hostname}
        end
    end
  end

  defp classify_ip_tuple({a, b, c, d}) do
    cond do
      # Unspecified 0.0.0.0/8
      a == 0 -> :always_blocked
      # Link-local / Cloud IMDS 169.254.0.0/16
      a == 169 and b == 254 -> :always_blocked
      # CGNAT / Alibaba IMDS 100.64.0.0/10
      a == 100 and b >= 64 and b <= 127 -> :always_blocked
      # Multicast / Reserved 224.0.0.0/4 & 240.0.0.0/4
      a >= 224 -> :always_blocked
      # Broadcast
      a == 255 and b == 255 and c == 255 and d == 255 -> :always_blocked
      # Loopback 127.0.0.0/8
      a == 127 -> :loopback
      # RFC 1918
      a == 10 -> :private
      a == 172 and b >= 16 and b <= 31 -> :private
      a == 192 and b == 168 -> :private
      # Benchmarking 198.18.0.0/15
      a == 198 and (b == 18 or b == 19) -> :private
      true -> :public
    end
  end

  defp classify_ip_tuple({0, 0, 0, 0, 0, 0, 0, 0}), do: :always_blocked
  defp classify_ip_tuple({0, 0, 0, 0, 0, 0, 0, 1}), do: :loopback

  defp classify_ip_tuple({0, 0, 0, 0, 0, 0xFFFF, hi, lo}) do
    classify_ip_tuple({hi >>> 8, hi &&& 0xFF, lo >>> 8, lo &&& 0xFF})
  end

  defp classify_ip_tuple({w0, w1, _, _, _, _, _, _}) do
    cond do
      # AWS IPv6 IMDS fd00:ec2::/32
      w0 == 0xFD00 and w1 == 0x0EC2 -> :always_blocked
      # Link-local fe80::/10
      (w0 &&& 0xFFC0) == 0xFE80 -> :always_blocked
      # Multicast ff00::/8
      (w0 &&& 0xFF00) == 0xFF00 -> :always_blocked
      # Unique Local fc00::/7
      (w0 &&& 0xFE00) == 0xFC00 -> :private
      true -> :public
    end
  end

  defp parse_allowed_private_registries(opts) do
    raw =
      case Keyword.get(opts, :allow_private_registries) do
        list when is_list(list) -> Enum.join(list, ",")
        bin when is_binary(bin) -> bin
        _ -> System.get_env("WALLY_PLUGIN_OCI_ALLOW_PRIVATE_REGISTRIES") || ""
      end

    raw
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.flat_map(&parse_private_allow_entry/1)
  end

  defp parse_private_allow_entry(item) do
    {explicit_scheme, authority} =
      cond do
        String.starts_with?(String.downcase(item), "http://") ->
          {"http", String.slice(item, 7..-1//1)}

        String.starts_with?(String.downcase(item), "https://") ->
          {"https", String.slice(item, 8..-1//1)}

        true ->
          {nil, item}
      end

    clean_auth = authority |> String.split("/", parts: 2) |> hd() |> String.trim()

    case parse_host_and_port(clean_auth) do
      {:ok, h, p} -> [%{host: h, port: p, scheme: explicit_scheme}]
      _ -> []
    end
  end

  defp find_matching_private_entry(entries, host, explicit_port) do
    Enum.find(entries, fn entry ->
      entry.host == host and (is_nil(entry.port) or entry.port == explicit_port)
    end)
  end

  defp insecure_http_opt?(opts) do
    case Keyword.get(opts, :insecure_http) do
      b when is_boolean(b) ->
        b

      _ ->
        truthy_env?(System.get_env("WALLY_PLUGIN_OCI_INSECURE_HTTP"))
    end
  end

  defp normalize_docker_hub_host("docker.io"), do: "registry-1.docker.io"
  defp normalize_docker_hub_host("index.docker.io"), do: "registry-1.docker.io"
  defp normalize_docker_hub_host(other), do: other

  defp format_authority(host, port, scheme) do
    bracketed = if String.contains?(host, ":"), do: "[#{host}]", else: host

    default_port =
      case scheme do
        "http" -> 80
        "https" -> 443
        _ -> nil
      end

    if is_nil(port) or (not is_nil(default_port) and port == default_port) do
      bracketed
    else
      "#{bracketed}:#{port}"
    end
  end

  # ============================================================================
  # 2. OCI Distribution Spec v2 Pull (`pull_package_tarball/2`)
  # ============================================================================

  @doc """
  Baixa o artefato `.tgz` do plugin a partir de um registro OCI Distribution Spec v2,
  validando os digests SHA-256 do manifesto e da layer e extraindo anotações de assinatura
  `org.wallywest.plugin.signature.ed25519` e `org.wallywest.plugin.key_id`.

  Aceita `:http_fetcher` injetável em `opts` (`fn method, url, headers -> {:ok, status, resp_headers, body} | {:error, reason} end`)
  para testes ExUnit determinísticos, ou utiliza `:httpc` com TLS `:verify_peer` + anti-SSRF em produção.
  """
  def pull_package_tarball(oci_ref, opts \\ []) when is_list(opts) do
    with {:ok, parsed} <- parse_oci_ref(oci_ref, opts) do
      manifest_url =
        "#{parsed.scheme}://#{parsed.api_authority}/v2/#{parsed.api_repository}/manifests/#{parsed.digest}"

      accept_hdr = Enum.join(@accepted_manifest_media_types, ", ")
      initial_auth = resolve_initial_auth(parsed, opts)

      with {:ok, manifest_resp, active_auth} <-
             oci_get_with_auth(
               manifest_url,
               [{"accept", accept_hdr}],
               initial_auth,
               parsed,
               @max_manifest_bytes,
               0,
               opts
             ),
           {:ok, manifest_map, manifest_sha} <- decode_manifest(manifest_resp.body),
           {:ok, layer} <- select_plugin_layer(manifest_map),
           {:ok, layer_digest_hex} <- parse_layer_digest(layer["digest"]),
           :ok <- check_declared_layer_size(layer["size"]),
           :ok <-
             verify_pinned_manifest_or_layer_digest(
               parsed.digest_hex,
               manifest_sha,
               layer_digest_hex
             ) do
        blob_url =
          "#{parsed.scheme}://#{parsed.api_authority}/v2/#{parsed.api_repository}/blobs/sha256:#{layer_digest_hex}"

        with {:ok, blob_resp, _} <-
               oci_get_with_auth(
                 blob_url,
                 [{"accept", "application/octet-stream, */*"}],
                 active_auth,
                 parsed,
                 @max_blob_bytes,
                 @max_redirects,
                 opts
               ),
             tgz_bytes = blob_resp.body,
             true <- byte_size(tgz_bytes) <= @max_blob_bytes or {:error, :package_too_large},
             actual_tgz_sha = sha256_hex(tgz_bytes),
             :ok <- verify_blob_digest(actual_tgz_sha, layer_digest_hex) do
          manifest_ann =
            if is_map(manifest_map["annotations"]), do: manifest_map["annotations"], else: %{}

          layer_ann = if is_map(layer["annotations"]), do: layer["annotations"], else: %{}
          merged_ann = Map.merge(manifest_ann, layer_ann)

          sig =
            non_blank(Keyword.get(opts, :signature)) ||
              non_blank(Map.get(merged_ann, @sig_annotation_key))

          kid =
            non_blank(Keyword.get(opts, :key_id)) ||
              non_blank(Keyword.get(opts, :signer_key_id)) ||
              non_blank(Map.get(merged_ann, @kid_annotation_key))

          {:ok,
           %{
             tgz_bytes: tgz_bytes,
             pkg_sha256: actual_tgz_sha,
             oci_ref: parsed.oci_ref,
             manifest_digest: "sha256:" <> manifest_sha,
             layer_digest: "sha256:" <> layer_digest_hex,
             signature: sig,
             key_id: kid,
             annotations: merged_ann
           }}
        end
      end
    end
  end

  defp decode_manifest(raw_body) when is_binary(raw_body) do
    if byte_size(raw_body) > @max_manifest_bytes do
      {:error, :oci_manifest_too_large}
    else
      manifest_sha = sha256_hex(raw_body)

      case Jason.decode(raw_body) do
        {:ok, map} when is_map(map) -> {:ok, map, manifest_sha}
        _ -> {:error, :invalid_oci_manifest}
      end
    end
  end

  defp select_plugin_layer(%{"layers" => layers}) when is_list(layers) and layers != [] do
    preferred =
      Enum.find(layers, fn l ->
        is_map(l) and l["mediaType"] == @preferred_plugin_layer_media_type
      end)

    fallback =
      Enum.find(layers, fn l ->
        is_map(l) and l["mediaType"] in @accepted_layer_media_types
      end)

    case preferred || fallback do
      layer when is_map(layer) -> {:ok, layer}
      nil -> {:error, :oci_layer_not_found}
    end
  end

  defp select_plugin_layer(_), do: {:error, :oci_layer_not_found}

  defp parse_layer_digest(digest) when is_binary(digest) do
    case Regex.run(@digest_suffix_regex, String.trim(digest)) do
      [_, hex64] -> {:ok, String.downcase(hex64)}
      _ -> {:error, :invalid_oci_manifest}
    end
  end

  defp parse_layer_digest(_), do: {:error, :invalid_oci_manifest}

  defp check_declared_layer_size(size) when is_integer(size) and size > @max_blob_bytes do
    {:error, :package_too_large}
  end

  defp check_declared_layer_size(size) when is_integer(size) and size < 0 do
    {:error, :invalid_oci_manifest}
  end

  defp check_declared_layer_size(_), do: :ok

  defp verify_pinned_manifest_or_layer_digest(pinned_hex, manifest_sha, layer_hex) do
    if Plug.Crypto.secure_compare(pinned_hex, manifest_sha) or
         Plug.Crypto.secure_compare(pinned_hex, layer_hex) do
      :ok
    else
      {:error, :oci_manifest_digest_mismatch}
    end
  end

  defp verify_blob_digest(actual_sha, expected_layer_sha) do
    if Plug.Crypto.secure_compare(actual_sha, expected_layer_sha) do
      :ok
    else
      {:error, :oci_blob_digest_mismatch}
    end
  end

  defp oci_get_with_auth(url, base_headers, auth_hdr, parsed_ref, max_bytes, redirects_left, opts) do
    headers = maybe_attach_auth(base_headers, auth_hdr)

    case fetch_url(:get, url, headers, max_bytes, redirects_left, parsed_ref, opts) do
      {:ok, %{status: 200} = resp} ->
        {:ok, resp, auth_hdr}

      {:ok, %{status: 401, headers: resp_headers}} ->
        with {:ok, challenge} <- parse_bearer_challenge(resp_headers, parsed_ref),
             {:ok, bearer_hdr} <- exchange_bearer_token(challenge, parsed_ref, opts),
             retry_headers = maybe_attach_auth(base_headers, bearer_hdr),
             {:ok, %{status: 200} = resp2} <-
               fetch_url(:get, url, retry_headers, max_bytes, redirects_left, parsed_ref, opts) do
          {:ok, resp2, bearer_hdr}
        else
          {:ok, %{status: 401}} -> {:error, :oci_unauthorized}
          {:ok, %{status: 403}} -> {:error, :oci_forbidden}
          {:ok, %{status: 404}} -> {:error, :oci_not_found}
          {:ok, %{status: _}} -> {:error, :oci_pull_failed}
          {:error, _} = err -> err
        end

      {:ok, %{status: 403}} ->
        {:error, :oci_forbidden}

      {:ok, %{status: 404}} ->
        {:error, :oci_not_found}

      {:ok, %{status: 413}} ->
        {:error, :package_too_large}

      {:ok, %{status: _}} ->
        {:error, :oci_pull_failed}

      {:error, _} = err ->
        err
    end
  end

  defp maybe_attach_auth(headers, nil), do: headers

  defp maybe_attach_auth(headers, auth_val) when is_binary(auth_val) do
    cleaned =
      Enum.reject(headers, fn {k, _} -> String.downcase(to_string(k)) == "authorization" end)

    [{"authorization", auth_val} | cleaned]
  end

  defp resolve_initial_auth(parsed_ref, opts) do
    raw =
      case Keyword.get(opts, :auth) do
        v when is_binary(v) -> v
        _ -> System.get_env("WALLY_PLUGIN_OCI_AUTH")
      end

    parse_auth_config(raw, parsed_ref)
  end

  defp parse_auth_config(nil, _parsed_ref), do: nil

  defp parse_auth_config(raw, parsed_ref) when is_binary(raw) do
    trimmed = String.trim(raw)

    cond do
      trimmed == "" or String.contains?(trimmed, ["\r", "\n"]) ->
        nil

      String.starts_with?(trimmed, "{") ->
        case Jason.decode(trimmed) do
          {:ok, map} when is_map(map) ->
            entry =
              Map.get(map, parsed_ref.registry) ||
                Map.get(map, parsed_ref.host) ||
                Map.get(map, "*")

            if is_binary(entry), do: parse_auth_config(entry, parsed_ref), else: nil

          _ ->
            nil
        end

      String.starts_with?(String.downcase(trimmed), "bearer ") or
          String.starts_with?(String.downcase(trimmed), "basic ") ->
        trimmed

      String.contains?(trimmed, ":") ->
        "Basic " <> Base.encode64(trimmed)

      true ->
        "Bearer " <> trimmed
    end
  end

  defp parse_bearer_challenge(resp_headers, parsed_ref) do
    www_auth =
      Enum.find_value(resp_headers, fn {k, v} ->
        if String.downcase(to_string(k)) == "www-authenticate", do: to_string(v), else: nil
      end)

    if is_binary(www_auth) and
         String.starts_with?(String.downcase(String.trim(www_auth)), "bearer ") do
      params =
        Regex.scan(~r/([A-Za-z_]+)="([^"]*)"/, www_auth)
        |> Map.new(fn [_, k, v] -> {String.downcase(k), v} end)

      case non_blank(params["realm"]) do
        nil ->
          {:error, :oci_unauthorized}

        realm ->
          {:ok,
           %{
             realm: realm,
             service: non_blank(params["service"]),
             scope: non_blank(params["scope"]) || "repository:#{parsed_ref.api_repository}:pull"
           }}
      end
    else
      {:error, :oci_unauthorized}
    end
  end

  defp exchange_bearer_token(challenge, parsed_ref, opts) do
    with {:ok, realm_meta} <- validate_http_endpoint(challenge.realm, opts) do
      query_pairs =
        []
        |> then(fn acc ->
          if is_binary(challenge.service), do: [{"service", challenge.service} | acc], else: acc
        end)
        |> then(fn acc ->
          if is_binary(challenge.scope), do: [{"scope", challenge.scope} | acc], else: acc
        end)
        |> Enum.reverse()

      uri = URI.parse(challenge.realm)

      existing_q =
        if is_binary(uri.query) and uri.query != "", do: URI.decode_query(uri.query), else: %{}

      merged_q =
        Enum.reduce(query_pairs, existing_q, fn {k, v}, acc -> Map.put_new(acc, k, v) end)

      token_url =
        URI.to_string(%{
          uri
          | query: if(map_size(merged_q) == 0, do: nil, else: URI.encode_query(merged_q))
        })

      basic_auth =
        case resolve_initial_auth(parsed_ref, opts) do
          "Basic " <> _ = b ->
            if same_or_parent_domain?(realm_meta.host, parsed_ref.host) or
                 realm_meta.private_allowed? do
              b
            else
              nil
            end

          _ ->
            nil
        end

      hdrs = maybe_attach_auth([{"accept", "application/json"}], basic_auth)

      with {:ok, %{status: 200, body: body}} <-
             fetch_url(:get, token_url, hdrs, @max_token_bytes, 0, parsed_ref, opts),
           {:ok, decoded} when is_map(decoded) <- Jason.decode(body),
           tok when is_binary(tok) <- non_blank(decoded["token"] || decoded["access_token"]),
           true <- Regex.match?(~r/\A[\x21-\x7E]+\z/, tok) do
        {:ok, "Bearer " <> tok}
      else
        _ -> {:error, :oci_unauthorized}
      end
    end
  end

  defp same_or_parent_domain?(host, reg_host) when host == reg_host, do: true

  defp same_or_parent_domain?("ghcr.io", "ghcr.io"), do: true
  defp same_or_parent_domain?("auth.docker.io", "registry-1.docker.io"), do: true

  defp same_or_parent_domain?(realm_host, reg_host) do
    reg_parts = String.split(reg_host, ".")

    if length(reg_parts) >= 2 do
      parent = reg_parts |> Enum.take(-2) |> Enum.join(".")
      realm_host == parent or String.ends_with?(realm_host, "." <> parent)
    else
      false
    end
  end

  defp validate_http_endpoint(raw_url, opts) when is_binary(raw_url) do
    trimmed = String.trim(raw_url)

    case URI.parse(trimmed) do
      %URI{scheme: scheme, host: host, port: port, userinfo: nil}
      when scheme in ["https", "http"] and is_binary(host) and host != "" ->
        clean_host =
          host |> String.trim_leading("[") |> String.trim_trailing("]") |> String.downcase()

        eff_port = port || URI.default_port(scheme)

        with {:ok, host_kind} <- classify_host(clean_host) do
          allow_entries = parse_allowed_private_registries(opts)
          matched = find_matching_private_entry(allow_entries, clean_host, port)
          private_allowed? = not is_nil(matched)

          http_allowed? =
            private_allowed? and
              ((is_map(matched) and matched.scheme == "http") or insecure_http_opt?(opts))

          cond do
            eff_port in WallyWest.PluginHttp.infra_denied_ports() ->
              {:error, :oci_registry_blocked}

            host_kind == :always_blocked ->
              {:error, :oci_registry_blocked}

            host_kind in [:loopback, :private] and not private_allowed? ->
              {:error, :oci_registry_blocked}

            scheme == "http" and not http_allowed? ->
              {:error, :https_required}

            true ->
              {:ok,
               %{
                 scheme: scheme,
                 host: clean_host,
                 port: eff_port,
                 private_allowed?: private_allowed?
               }}
          end
        end

      _ ->
        {:error, :oci_registry_blocked}
    end
  end

  defp fetch_url(method, url, headers, max_bytes, redirects_left, parsed_ref, opts) do
    with {:ok, endpoint_meta} <- validate_http_endpoint(url, opts) do
      raw_result =
        case Keyword.get(opts, :http_fetcher) do
          fetcher when is_function(fetcher, 3) ->
            normalize_fetcher_result(fetcher.(method, url, headers), max_bytes)

          _ ->
            live_httpc_get(url, headers, endpoint_meta, max_bytes, opts)
        end

      case raw_result do
        {:ok, %{status: code, headers: resp_headers}}
        when code in [301, 302, 303, 307, 308] ->
          if redirects_left > 0 do
            case find_header(resp_headers, "location") do
              loc when is_binary(loc) and loc != "" ->
                next_url = resolve_redirect_url(url, loc)

                next_headers =
                  if same_origin?(url, next_url) do
                    headers
                  else
                    Enum.reject(headers, fn {k, _} ->
                      String.downcase(to_string(k)) == "authorization"
                    end)
                  end

                fetch_url(
                  method,
                  next_url,
                  next_headers,
                  max_bytes,
                  redirects_left - 1,
                  parsed_ref,
                  opts
                )

              _ ->
                {:error, :oci_redirect_blocked}
            end
          else
            {:error, :oci_redirect_blocked}
          end

        other ->
          other
      end
    end
  end

  defp normalize_fetcher_result({:ok, status, resp_headers, body}, max_bytes)
       when is_integer(status) and is_list(resp_headers) do
    bin = IO.iodata_to_binary(body)

    if byte_size(bin) > max_bytes do
      {:error,
       if(max_bytes == @max_blob_bytes, do: :package_too_large, else: :oci_response_too_large)}
    else
      norm_hdrs =
        Enum.map(resp_headers, fn {k, v} ->
          {k |> to_string() |> String.downcase(), to_string(v)}
        end)

      {:ok, %{status: status, headers: norm_hdrs, body: bin}}
    end
  end

  defp normalize_fetcher_result(
         {:ok, %{status: status, headers: resp_headers, body: body}},
         max_bytes
       ) do
    normalize_fetcher_result({:ok, status, resp_headers, body}, max_bytes)
  end

  defp normalize_fetcher_result({:error, _} = err, _max_bytes), do: err
  defp normalize_fetcher_result(_, _max_bytes), do: {:error, :oci_pull_failed}

  defp live_httpc_get(url, headers, endpoint_meta, max_bytes, opts) do
    with {:ok, pinned_url, host_hdr} <- resolve_and_pin_live_url(url, endpoint_meta, opts) do
      timeout_ms = Keyword.get(opts, :timeout_ms, @default_timeout_ms)
      connect_timeout_ms = Keyword.get(opts, :connect_timeout_ms, @default_connect_timeout_ms)

      req_headers =
        [
          {~c"host", String.to_charlist(host_hdr)},
          {~c"connection", ~c"close"},
          {~c"user-agent", ~c"wally-west-plugin-oci/1.2"}
        ] ++
          (headers
           |> Enum.reject(fn {k, _} ->
             String.downcase(to_string(k)) in ["host", "connection", "user-agent"]
           end)
           |> Enum.map(fn {k, v} ->
             {String.to_charlist(String.downcase(to_string(k))), String.to_charlist(to_string(v))}
           end))

      ssl_kw =
        if endpoint_meta.scheme == "https" do
          [
            ssl: [
              verify: :verify_peer,
              cacerts: :public_key.cacerts_get(),
              depth: 4,
              server_name_indication: String.to_charlist(endpoint_meta.host),
              customize_hostname_check: [
                match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
              ]
            ]
          ]
        else
          []
        end

      http_opts =
        [
          timeout: timeout_ms,
          connect_timeout: connect_timeout_ms,
          autoredirect: false,
          relaxed: false
        ] ++ ssl_kw

      req_opts = [sync: false, stream: :self, body_format: :binary]
      deadline = System.monotonic_time(:millisecond) + timeout_ms

      case :httpc.request(
             :get,
             {String.to_charlist(pinned_url), req_headers},
             http_opts,
             req_opts
           ) do
        {:ok, req_id} ->
          receive_httpc_stream(req_id, deadline, max_bytes, nil, [], [], 0)

        {:error, :timeout} ->
          {:error, :oci_timeout}

        {:error, _} ->
          {:error, :oci_pull_failed}
      end
    end
  end

  defp resolve_and_pin_live_url(url, endpoint_meta, opts) do
    uri = URI.parse(url)
    host = endpoint_meta.host

    with {:ok, ips} <- resolve_dns_ips(host, Keyword.get(opts, :resolver)),
         :ok <- validate_resolved_ips(ips, endpoint_meta.private_allowed?) do
      ip_tuple = hd(ips)
      ip_str = ip_tuple |> :inet.ntoa() |> List.to_string()
      ip_host = if tuple_size(ip_tuple) == 8, do: "[#{ip_str}]", else: ip_str
      path = if is_binary(uri.path) and uri.path != "", do: uri.path, else: "/"
      pq = if is_binary(uri.query) and uri.query != "", do: "#{path}?#{uri.query}", else: path
      host_hdr = format_authority(host, endpoint_meta.port, endpoint_meta.scheme)
      {:ok, "#{endpoint_meta.scheme}://#{ip_host}:#{endpoint_meta.port}#{pq}", host_hdr}
    end
  end

  defp resolve_dns_ips(host, custom_resolver) when is_function(custom_resolver, 1) do
    case custom_resolver.(host) do
      {:ok, ips} when is_list(ips) and ips != [] -> {:ok, ips}
      _ -> {:error, :oci_registry_unreachable}
    end
  end

  defp resolve_dns_ips(host, _) do
    charlist = String.to_charlist(host)

    case :inet.parse_strict_address(charlist) do
      {:ok, tuple} ->
        {:ok, [tuple]}

      {:error, _} ->
        v4 =
          case :inet.getaddrs(charlist, :inet) do
            {:ok, list} -> list
            _ -> []
          end

        v6 =
          case :inet.getaddrs(charlist, :inet6) do
            {:ok, list} -> list
            _ -> []
          end

        ips = v4 ++ v6
        if ips == [], do: {:error, :oci_registry_unreachable}, else: {:ok, ips}
    end
  end

  defp validate_resolved_ips(ips, private_allowed?) do
    blocked? =
      Enum.any?(ips, fn ip ->
        case classify_ip_tuple(ip) do
          :always_blocked -> true
          kind when kind in [:loopback, :private] -> not private_allowed?
          :public -> false
        end
      end)

    if blocked?, do: {:error, :oci_registry_blocked}, else: :ok
  end

  defp receive_httpc_stream(req_id, deadline, max_bytes, status, resp_headers, chunks, acc_bytes) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    too_large_err =
      if max_bytes == @max_blob_bytes, do: :package_too_large, else: :oci_response_too_large

    receive do
      {:http, {^req_id, :stream_start, raw_headers}} ->
        hdrs = normalize_raw_headers(raw_headers)

        if declared_length_exceeds?(hdrs, max_bytes) do
          _ = :httpc.cancel_request(req_id)
          {:error, too_large_err}
        else
          receive_httpc_stream(
            req_id,
            deadline,
            max_bytes,
            status || 200,
            hdrs,
            chunks,
            acc_bytes
          )
        end

      {:http, {^req_id, :stream_start, raw_headers, _pid}} ->
        hdrs = normalize_raw_headers(raw_headers)

        if declared_length_exceeds?(hdrs, max_bytes) do
          _ = :httpc.cancel_request(req_id)
          {:error, too_large_err}
        else
          receive_httpc_stream(
            req_id,
            deadline,
            max_bytes,
            status || 200,
            hdrs,
            chunks,
            acc_bytes
          )
        end

      {:http, {^req_id, :stream, bin}} ->
        next = acc_bytes + byte_size(bin)

        if next > max_bytes do
          _ = :httpc.cancel_request(req_id)
          {:error, too_large_err}
        else
          receive_httpc_stream(
            req_id,
            deadline,
            max_bytes,
            status || 200,
            resp_headers,
            [bin | chunks],
            next
          )
        end

      {:http, {^req_id, :stream_end, trailing}} ->
        final_hdrs = resp_headers ++ normalize_raw_headers(trailing)
        body = chunks |> Enum.reverse() |> IO.iodata_to_binary()
        {:ok, %{status: status || 200, headers: final_hdrs, body: body}}

      {:http, {^req_id, {{_, code, _}, raw_headers, body}}} ->
        hdrs = normalize_raw_headers(raw_headers)
        bin = IO.iodata_to_binary(body)

        if byte_size(bin) > max_bytes do
          {:error, too_large_err}
        else
          {:ok, %{status: code, headers: hdrs, body: bin}}
        end

      {:http, {^req_id, {:error, :timeout}}} ->
        {:error, :oci_timeout}

      {:http, {^req_id, {:error, _}}} ->
        {:error, :oci_pull_failed}
    after
      remaining ->
        _ = :httpc.cancel_request(req_id)
        {:error, :oci_timeout}
    end
  end

  defp normalize_raw_headers(list) when is_list(list) do
    Enum.map(list, fn {k, v} -> {k |> to_string() |> String.downcase(), to_string(v)} end)
  end

  defp normalize_raw_headers(_), do: []

  defp declared_length_exceeds?(headers, max_bytes) do
    case find_header(headers, "content-length") do
      val when is_binary(val) ->
        case Integer.parse(String.trim(val)) do
          {n, ""} when n > max_bytes -> true
          _ -> false
        end

      _ ->
        false
    end
  end

  defp find_header(headers, wanted) do
    Enum.find_value(headers, fn {k, v} ->
      if String.downcase(to_string(k)) == wanted, do: to_string(v), else: nil
    end)
  end

  defp resolve_redirect_url(current_url, location) do
    URI.merge(URI.parse(current_url), URI.parse(location)) |> URI.to_string()
  end

  defp same_origin?(u1, u2) do
    p1 = URI.parse(u1)
    p2 = URI.parse(u2)

    p1.scheme == p2.scheme and
      String.downcase(p1.host || "") == String.downcase(p2.host || "") and
      (p1.port || URI.default_port(p1.scheme)) == (p2.port || URI.default_port(p2.scheme))
  end

  # ============================================================================
  # 3. Ed25519 Package Signature Verification (`verify_package_signature/3`)
  # ============================================================================

  @doc """
  Retorna a mensagem canônica assinada por Ed25519 para um pacote `.tgz`:
  `"wally-plugin-pkg-v1:" <> String.downcase(pkg_sha256_hex)`.
  """
  def canonical_signing_message(pkg_sha256_hex) when is_binary(pkg_sha256_hex) do
    "wally-plugin-pkg-v1:" <> String.downcase(String.trim(pkg_sha256_hex))
  end

  @doc """
  Assina `canonical_signing_message(pkg_sha256_hex)` com uma chave privada Ed25519 de 32 bytes
  (binário bruto, hex de 64 chars ou Base64/Base64URL), retornando a assinatura de 64 bytes em Base64.
  """
  def sign_package_for_test(pkg_sha256_hex, priv_key_32) when is_binary(pkg_sha256_hex) do
    {:ok, priv32} = decode_fixed_bytes(priv_key_32, 32)
    msg = canonical_signing_message(pkg_sha256_hex)
    sig64 = :crypto.sign(:eddsa, :none, msg, [priv32, :ed25519])
    Base.encode64(sig64)
  end

  @doc """
  Determina se a verificação de assinatura Ed25519 é obrigatória (fail-closed):
  `true` quando `WALLY_PLUGIN_REQUIRE_SIGNATURE` (ou `opts[:require_signature]`) é `"true"`/`"1"`
  OU quando existem raízes de confiança em `trusted_pubkeys` (exceto se `WALLY_PLUGIN_REQUIRE_SIGNATURE == "false"` explicitamente).
  """
  def signature_required?(opts \\ []) when is_list(opts) do
    req_flag = resolve_require_signature_flag(opts)

    case req_flag do
      :explicit_true ->
        true

      :explicit_false ->
        false

      :unset ->
        case parse_trusted_pubkeys(opts) do
          {:ok, [_ | _]} -> true
          {:error, :invalid_trusted_pubkeys} -> true
          {:ok, []} -> false
        end
    end
  end

  @doc """
  Verifica a assinatura Ed25519 de um pacote `.tgz` ANTES de descompactar qualquer byte:
    * Valida que `sha256(tgz_bytes)` coincide com `pkg_sha256_hex`.
    * Valida `opts[:signature]` contra `canonical_signing_message(pkg_sha256_hex)` ou `tgz_bytes` bruto.
    * Retorna `{:ok, %{verified: boolean(), signer_key_id: String.t() | nil}}`
      ou `{:error, :signature_required | :invalid_package_signature | :package_sha256_mismatch}`.
  """
  def verify_package_signature(tgz_bytes, pkg_sha256_hex, opts \\ [])

  def verify_package_signature(tgz_bytes, pkg_sha256_hex, opts)
      when is_binary(tgz_bytes) and is_binary(pkg_sha256_hex) and is_list(opts) do
    norm_sha = String.downcase(String.trim(pkg_sha256_hex))
    actual_sha = sha256_hex(tgz_bytes)

    cond do
      not Regex.match?(@sha256_hex_regex, norm_sha) ->
        {:error, :package_sha256_mismatch}

      not Plug.Crypto.secure_compare(actual_sha, norm_sha) ->
        {:error, :package_sha256_mismatch}

      true ->
        required? = signature_required?(opts)
        raw_sig = Keyword.get(opts, :signature)
        has_sig? = is_binary(raw_sig) and String.trim(raw_sig) != ""

        case parse_trusted_pubkeys(opts) do
          {:error, :invalid_trusted_pubkeys} ->
            {:error, :invalid_package_signature}

          {:ok, pubkeys} ->
            cond do
              not has_sig? and required? ->
                {:error, :signature_required}

              not has_sig? ->
                {:ok, %{verified: false, signer_key_id: nil}}

              pubkeys == [] and required? ->
                {:error, :invalid_package_signature}

              pubkeys == [] ->
                {:ok, %{verified: false, signer_key_id: nil}}

              true ->
                verify_against_pubkeys(tgz_bytes, norm_sha, raw_sig, pubkeys, opts)
            end
        end
    end
  end

  def verify_package_signature(_, _, _), do: {:error, :invalid_package_signature}

  defp verify_against_pubkeys(tgz_bytes, norm_sha, raw_sig, pubkeys, opts) do
    clean_sig_input = strip_ed25519_prefix(raw_sig)

    case decode_fixed_bytes(clean_sig_input, 64) do
      {:ok, sig64} ->
        wanted_kid =
          non_blank(Keyword.get(opts, :key_id)) ||
            non_blank(Keyword.get(opts, :signer_key_id))

        candidates = select_candidate_pubkeys(pubkeys, wanted_kid)
        canonical_msg = canonical_signing_message(norm_sha)

        matched =
          Enum.find(candidates, fn %{pub: pub32} ->
            :crypto.verify(:eddsa, :none, canonical_msg, sig64, [pub32, :ed25519]) or
              :crypto.verify(:eddsa, :none, tgz_bytes, sig64, [pub32, :ed25519])
          end)

        case matched do
          %{kid: kid} -> {:ok, %{verified: true, signer_key_id: kid}}
          nil -> {:error, :invalid_package_signature}
        end

      :error ->
        {:error, :invalid_package_signature}
    end
  end

  defp select_candidate_pubkeys(pubkeys, nil), do: pubkeys

  defp select_candidate_pubkeys(pubkeys, wanted_kid) do
    exact = Enum.filter(pubkeys, &(&1.kid == wanted_kid))

    if exact != [] do
      exact
    else
      Enum.filter(pubkeys, &(not &1.explicit_kid?))
    end
  end

  @doc """
  Faz parse das chaves públicas Ed25519 confiáveis a partir de `opts[:trusted_pubkeys]`
  ou `WALLY_PLUGIN_TRUSTED_PUBKEYS` (CSV `<key_id>:<base64_ou_hex_32bytes>` ou `<base64_ou_hex_32bytes>`).
  """
  def parse_trusted_pubkeys(opts \\ []) when is_list(opts) do
    source =
      if Keyword.has_key?(opts, :trusted_pubkeys) do
        Keyword.get(opts, :trusted_pubkeys)
      else
        System.get_env("WALLY_PLUGIN_TRUSTED_PUBKEYS")
      end

    normalize_trusted_pubkeys(source)
  end

  defp normalize_trusted_pubkeys(nil), do: {:ok, []}
  defp normalize_trusted_pubkeys(""), do: {:ok, []}
  defp normalize_trusted_pubkeys([]), do: {:ok, []}

  defp normalize_trusted_pubkeys(csv) when is_binary(csv) do
    items =
      csv
      |> String.split(",", trim: true)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    if items == [] do
      {:ok, []}
    else
      normalize_trusted_pubkeys(items)
    end
  end

  defp normalize_trusted_pubkeys(map) when is_map(map) do
    map
    |> Enum.to_list()
    |> normalize_trusted_pubkeys()
  end

  defp normalize_trusted_pubkeys(list) when is_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn entry, {:ok, acc} ->
      case parse_single_pubkey_entry(entry) do
        {:ok, item} -> {:cont, {:ok, [item | acc]}}
        :error -> {:halt, {:error, :invalid_trusted_pubkeys}}
      end
    end)
    |> case do
      {:ok, rev} -> {:ok, Enum.reverse(rev)}
      err -> err
    end
  end

  defp normalize_trusted_pubkeys(_), do: {:error, :invalid_trusted_pubkeys}

  defp parse_single_pubkey_entry({kid, raw_pub}) when is_atom(kid) or is_binary(kid) do
    kid_str = String.trim(to_string(kid))

    with true <- kid_str != "",
         {:ok, pub32} <- decode_fixed_bytes(raw_pub, 32) do
      {:ok, %{kid: kid_str, pub: pub32, explicit_kid?: true}}
    else
      _ -> :error
    end
  end

  defp parse_single_pubkey_entry(%{public_key: raw_pub} = m) do
    kid = non_blank(Map.get(m, :key_id) || Map.get(m, :kid))

    case decode_fixed_bytes(raw_pub, 32) do
      {:ok, pub32} ->
        eff_kid = kid || derived_key_id(pub32)
        {:ok, %{kid: eff_kid, pub: pub32, explicit_kid?: not is_nil(kid)}}

      :error ->
        :error
    end
  end

  defp parse_single_pubkey_entry(str) when is_binary(str) do
    trimmed = String.trim(str)

    case String.split(trimmed, ":", parts: 2) do
      [kid_raw, encoded_raw] ->
        kid = String.trim(kid_raw)
        encoded = String.trim(encoded_raw)

        if kid != "" and Regex.match?(~r/\A[A-Za-z0-9._-]{1,64}\z/, kid) do
          case decode_fixed_bytes(encoded, 32) do
            {:ok, pub32} -> {:ok, %{kid: kid, pub: pub32, explicit_kid?: true}}
            :error -> :error
          end
        else
          :error
        end

      [encoded_only] ->
        case decode_fixed_bytes(encoded_only, 32) do
          {:ok, pub32} ->
            {:ok, %{kid: derived_key_id(pub32), pub: pub32, explicit_kid?: false}}

          :error ->
            :error
        end
    end
  end

  defp parse_single_pubkey_entry(_), do: :error

  defp derived_key_id(pub32) do
    "ed25519-" <> String.slice(sha256_hex(pub32), 0, 12)
  end

  defp strip_ed25519_prefix(raw) when is_binary(raw) do
    trimmed = String.trim(raw)

    if String.starts_with?(String.downcase(trimmed), "ed25519:") do
      String.slice(trimmed, 8..-1//1)
    else
      trimmed
    end
  end

  defp decode_fixed_bytes(bin, expected_len)
       when is_binary(bin) and byte_size(bin) == expected_len do
    {:ok, bin}
  end

  defp decode_fixed_bytes(str, expected_len) when is_binary(str) do
    trimmed = String.trim(str)
    hex_len = expected_len * 2

    if byte_size(trimmed) == hex_len and Regex.match?(~r/\A[0-9a-fA-F]+\z/, trimmed) do
      case Base.decode16(trimmed, case: :mixed) do
        {:ok, decoded} when byte_size(decoded) == expected_len -> {:ok, decoded}
        _ -> :error
      end
    else
      decode_base64_variants(trimmed, expected_len)
    end
  end

  defp decode_fixed_bytes(_, _), do: :error

  defp decode_base64_variants(str, expected_len) do
    decoders = [
      fn s -> Base.decode64(s) end,
      fn s -> Base.decode64(s, padding: false) end,
      fn s -> Base.url_decode64(s) end,
      fn s -> Base.url_decode64(s, padding: false) end
    ]

    Enum.find_value(decoders, :error, fn dec ->
      case dec.(str) do
        {:ok, bin} when byte_size(bin) == expected_len -> {:ok, bin}
        _ -> nil
      end
    end)
  end

  defp resolve_require_signature_flag(opts) do
    raw =
      if Keyword.has_key?(opts, :require_signature) do
        Keyword.get(opts, :require_signature)
      else
        System.get_env("WALLY_PLUGIN_REQUIRE_SIGNATURE")
      end

    case raw do
      true ->
        :explicit_true

      false ->
        :explicit_false

      s when is_binary(s) ->
        case s |> String.trim() |> String.downcase() do
          v when v in ["1", "true", "yes"] -> :explicit_true
          v when v in ["0", "false", "no", "off"] -> :explicit_false
          _ -> :unset
        end

      _ ->
        :unset
    end
  end

  defp truthy_env?(s) when is_binary(s),
    do: String.downcase(String.trim(s)) in ["1", "true", "yes"]

  defp truthy_env?(_), do: false

  defp non_blank(s) when is_binary(s) do
    t = String.trim(s)
    if t == "", do: nil, else: t
  end

  defp non_blank(_), do: nil

  defp sha256_hex(bin) when is_binary(bin) do
    :crypto.hash(:sha256, bin) |> Base.encode16(case: :lower)
  end
end
