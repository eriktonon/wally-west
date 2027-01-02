defmodule WallyWest.RunnerInstaller do
  @moduledoc """
  Gera comandos prontos de instalação 1-clique para runners remotos (`Linux systemd`,
  `Docker`, `Podman` e `Binário`), serve o script auto-instalador `GET /install-runner.sh`
  (zero segredos na URL, credenciais gravadas em `/etc/wally-west/runner.env` com `0600`)
  e gerencia o catálogo de pacotes `.tar.gz` em `WALLY_RUNNER_DIST_DIR` (com materialização
  automática do próprio release OTP do Controller sem vazar `COOKIE` ou dados locais).
  """

  @bundle_re ~r/\Awally-west-([0-9]+\.[0-9]+\.[0-9]+(?:-[A-Za-z0-9.]+)?)-linux-(x86_64|arm64)-(gnu|musl)\.tar\.gz\z/
  @cache_table :wally_runner_dist_cache
  @default_repo "eriktonon/wally-west"

  def dist_dir do
    case System.get_env("WALLY_RUNNER_DIST_DIR") do
      val when is_binary(val) ->
        trimmed = String.trim(val)

        if trimmed != "" do
          trimmed
        else
          default_dist_dir()
        end

      _ ->
        default_dist_dir()
    end
  end

  defp default_dist_dir do
    base = Path.dirname(WallyWest.PluginHost.plugins_dir())
    Path.join(base, "runner-dist")
  end

  @doc """
  Monta `connect_command` (1-liner Linux auto-install) e `install_commands`
  (`linux`, `docker`, `podman`, `binary`) com sanitização estrita de shell.
  """
  def build_commands(base_url, raw_token, runner_rec)
      when is_binary(base_url) and is_binary(raw_token) and is_map(runner_rec) do
    safe_base = sanitize_scalar(base_url)
    safe_tok = sanitize_scalar(raw_token)
    raw_name = Map.get(runner_rec, :name) || Map.get(runner_rec, "name") || "runner-01"
    safe_name = sanitize_scalar(to_string(raw_name))
    container_suffix = sanitize_container_slug(safe_name)

    tags_list =
      case Map.get(runner_rec, :tags) || Map.get(runner_rec, "tags") do
        list when is_list(list) -> Enum.map(list, &sanitize_scalar(to_string(&1)))
        _ -> ["linux"]
      end

    safe_tags = Enum.reject(tags_list, &(&1 == "")) |> Enum.join(",")

    slots_int =
      case Map.get(runner_rec, :slots) || Map.get(runner_rec, "slots") do
        n when is_integer(n) and n >= 1 and n <= 64 -> n
        _ -> 4
      end

    version = sanitize_scalar(WallyWest.version())
    image_ref = "ghcr.io/#{@default_repo}:#{version}"
    script_url = "#{safe_base}/install-runner.sh"

    tags_arg = if safe_tags != "", do: " --tags '#{safe_tags}'", else: ""

    linux_cmd =
      "curl -fsSL '#{script_url}' | env WALLY_ROLE=runner WALLY_CONTROLLER_URL='#{safe_base}' " <>
        "WALLY_RUNNER_TOKEN='#{safe_tok}' bash -s -- --name '#{safe_name}'#{tags_arg} --slots #{slots_int}"

    env_heredoc =
      Enum.join(
        [
          "SUDO=\"\"; [ \"$(id -u)\" -eq 0 ] || SUDO=\"sudo\"",
          "$SUDO install -d -m 0700 /etc/wally-west && $SUDO install -m 0600 /dev/null /etc/wally-west/runner.env && $SUDO tee /etc/wally-west/runner.env >/dev/null <<'EOF'",
          "WALLY_ROLE=runner",
          "WALLY_CONTROLLER_URL=#{safe_base}",
          "WALLY_RUNNER_TOKEN=#{safe_tok}",
          "WALLY_RUNNER_NAME=#{safe_name}",
          "WALLY_RUNNER_TAGS=#{safe_tags}",
          "WALLY_SCHEDULER_SLOTS=#{slots_int}",
          "EOF"
        ],
        "\n"
      )

    docker_cmd =
      env_heredoc <>
        "\n$SUDO docker run -d --name wally-runner-#{container_suffix} --restart unless-stopped " <>
        "--env-file /etc/wally-west/runner.env #{image_ref}"

    podman_cmd =
      env_heredoc <>
        "\n$SUDO podman run -d --name wally-runner-#{container_suffix} --restart unless-stopped " <>
        "--env-file /etc/wally-west/runner.env #{image_ref}"

    binary_cmd =
      "WALLY_ROLE=runner WALLY_CONTROLLER_URL='#{safe_base}' WALLY_RUNNER_TOKEN='#{safe_tok}' " <>
        "WALLY_RUNNER_NAME='#{safe_name}' WALLY_RUNNER_TAGS='#{safe_tags}' " <>
        "WALLY_SCHEDULER_SLOTS='#{slots_int}' /opt/wally-runner/release/bin/wally_west start"

    %{
      "connect_command" => linux_cmd,
      "install_commands" => %{
        "linux" => linux_cmd,
        "docker" => docker_cmd,
        "podman" => podman_cmd,
        "binary" => binary_cmd
      }
    }
  end

  @doc """
  Retorna o manifesto JSON e TSV dos pacotes `.tar.gz` disponíveis localmente no Controller.
  Se o Controller estiver rodando como release OTP empacotada, materializa automaticamente o
  bundle limpo da própria `(arch, libc)` uma única vez em `dist_dir()`.
  """
  def dist_manifest(base_url) when is_binary(base_url) do
    safe_base = sanitize_scalar(base_url)
    bundles = list_bundles()

    entries =
      Enum.map(bundles, fn b ->
        %{
          "filename" => b.filename,
          "version" => b.version,
          "arch" => b.arch,
          "libc" => b.libc,
          "sha256" => b.sha256,
          "size_bytes" => b.size_bytes,
          "url" => "#{safe_base}/runners/dist/#{b.filename}"
        }
      end)

    %{
      "version" => WallyWest.version(),
      "bundles" => entries
    }
  end

  def dist_manifest_tsv do
    list_bundles()
    |> Enum.map(fn b -> "#{b.arch}\t#{b.libc}\t#{b.sha256}\t#{b.filename}" end)
    |> Enum.join("\n")
    |> case do
      "" -> ""
      lines -> lines <> "\n"
    end
  end

  def resolve_bundle(filename) when is_binary(filename) do
    case Enum.find(list_bundles(), &(&1.filename == filename)) do
      nil -> :error
      bundle -> {:ok, bundle}
    end
  end

  def list_bundles do
    ensure_cache_table()
    dir = dist_dir()
    _ = maybe_materialize_self_bundle(dir)

    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.sort()
        |> Enum.reduce([], fn name, acc ->
          case Regex.run(@bundle_re, name) do
            [_, ver, arch, libc] ->
              abs_path = Path.join(dir, name)

              case File.lstat(abs_path, time: :posix) do
                {:ok, %File.Stat{type: :regular, size: size, mtime: mtime}} when size > 0 ->
                  sha256 = cached_sha256(abs_path, size, mtime)

                  [
                    %{
                      filename: name,
                      version: ver,
                      arch: arch,
                      libc: libc,
                      sha256: sha256,
                      size_bytes: size,
                      abs_path: abs_path
                    }
                    | acc
                  ]

                _ ->
                  acc
              end

            _ ->
              acc
          end
        end)
        |> Enum.reverse()

      {:error, _} ->
        []
    end
  end

  def host_target do
    sys_arch = :erlang.system_info(:system_architecture) |> List.to_string() |> String.downcase()

    arch =
      cond do
        String.contains?(sys_arch, "aarch64") or String.contains?(sys_arch, "arm64") -> "arm64"
        String.contains?(sys_arch, "x86_64") or String.contains?(sys_arch, "amd64") -> "x86_64"
        true -> nil
      end

    libc =
      if String.contains?(sys_arch, "musl") or String.contains?(sys_arch, "alpine") do
        "musl"
      else
        "gnu"
      end

    if is_binary(arch) and String.contains?(sys_arch, "linux") do
      {:ok, arch, libc}
    else
      :unsupported
    end
  end

  defp maybe_materialize_self_bundle(dir) do
    if System.get_env("WALLY_RUNNER_SELF_BUNDLE") == "false" do
      :skip
    else
      with {:ok, arch, libc} <- host_target(),
           root_dir <- :code.root_dir() |> List.to_string(),
           true <- otp_release_root?(root_dir) do
        version = WallyWest.version()
        target_name = "wally-west-#{version}-linux-#{arch}-#{libc}.tar.gz"
        target_path = Path.join(dir, target_name)

        case File.lstat(target_path) do
          {:ok, %File.Stat{type: :regular, size: s}} when s > 0 ->
            :ok

          _ ->
            materialize_release_tarball(root_dir, dir, target_path, version)
        end
      else
        _ -> :skip
      end
    end
  end

  defp otp_release_root?(root_dir) when is_binary(root_dir) do
    File.regular?(Path.join([root_dir, "bin", "wally_west"])) and
      File.regular?(Path.join([root_dir, "releases", "start_erl.data"]))
  end

  defp materialize_release_tarball(root_dir, dir, target_path, version) do
    ensure_cache_table()

    case :ets.insert_new(@cache_table, {{:build_lock, target_path}, self()}) do
      false ->
        :busy

      true ->
        tmp_path =
          Path.join(dir, ".tmp-runner-bundle-#{System.unique_integer([:positive])}.tar.gz")

        try do
          with :ok <- File.mkdir_p(dir),
               entries when entries != [] <- collect_release_entries(root_dir, version),
               :ok <-
                 :erl_tar.create(
                   String.to_charlist(tmp_path),
                   entries,
                   [:compressed]
                 ),
               :ok <- File.chmod(tmp_path, 0o644),
               :ok <- File.rename(tmp_path, target_path) do
            :ok
          else
            _ ->
              _ = File.rm(tmp_path)
              :error
          end
        after
          _ = File.rm(tmp_path)
          :ets.delete(@cache_table, {:build_lock, target_path})
        end
    end
  end

  defp collect_release_entries(root_dir, version) do
    prefix = "wally-runner/release"

    top_dirs =
      case File.ls(root_dir) do
        {:ok, items} ->
          Enum.filter(items, fn item ->
            item in ["bin", "lib"] or String.starts_with?(item, "erts-")
          end)

        _ ->
          []
      end

    dir_files =
      Enum.flat_map(top_dirs, fn sub ->
        walk_regular_files(Path.join(root_dir, sub), "#{prefix}/#{sub}")
      end)

    start_erl = Path.join([root_dir, "releases", "start_erl.data"])

    rel_meta =
      if File.regular?(start_erl) do
        [{String.to_charlist("#{prefix}/releases/start_erl.data"), String.to_charlist(start_erl)}]
      else
        []
      end

    rel_ver_files =
      walk_regular_files(
        Path.join([root_dir, "releases", version]),
        "#{prefix}/releases/#{version}"
      )

    helper_entries =
      optional_host_bin("/usr/local/bin/wally-step-helper", "wally-runner/bin/wally-step-helper") ++
        optional_host_bin("/usr/local/bin/wally", "wally-runner/bin/wally")

    dir_files ++ rel_meta ++ rel_ver_files ++ helper_entries
  end

  defp optional_host_bin(abs_path, archive_rel) do
    case File.lstat(abs_path) do
      {:ok, %File.Stat{type: :regular, size: s}} when s > 0 ->
        [{String.to_charlist(archive_rel), String.to_charlist(abs_path)}]

      _ ->
        []
    end
  end

  defp walk_regular_files(abs_dir, archive_prefix) do
    case File.lstat(abs_dir) do
      {:ok, %File.Stat{type: :directory}} ->
        case File.ls(abs_dir) do
          {:ok, names} ->
            names
            |> Enum.sort()
            |> Enum.flat_map(fn name ->
              if skip_release_entry?(name) do
                []
              else
                child_abs = Path.join(abs_dir, name)
                child_rel = "#{archive_prefix}/#{name}"

                case File.lstat(child_abs) do
                  {:ok, %File.Stat{type: :regular}} ->
                    [{String.to_charlist(child_rel), String.to_charlist(child_abs)}]

                  {:ok, %File.Stat{type: :directory}} ->
                    walk_regular_files(child_abs, child_rel)

                  _ ->
                    []
                end
              end
            end)

          _ ->
            []
        end

      _ ->
        []
    end
  end

  defp skip_release_entry?(name) do
    name in ["COOKIE", "var", "tmp", ".env"] or
      String.ends_with?(name, ".dets") or
      String.ends_with?(name, ".bak")
  end

  defp ensure_cache_table do
    case :ets.whereis(@cache_table) do
      :undefined ->
        try do
          :ets.new(@cache_table, [:named_table, :public, :set, read_concurrency: true])
        rescue
          ArgumentError -> @cache_table
        end

      tid ->
        tid
    end
  end

  defp cached_sha256(abs_path, size, mtime) do
    key = {:sha256, abs_path}

    case :ets.lookup(@cache_table, key) do
      [{^key, {^size, ^mtime, digest}}] ->
        digest

      _ ->
        digest =
          File.stream!(abs_path, 65_536)
          |> Enum.reduce(:crypto.hash_init(:sha256), fn chunk, acc ->
            :crypto.hash_update(acc, chunk)
          end)
          |> :crypto.hash_final()
          |> Base.encode16(case: :lower)

        :ets.insert(@cache_table, {key, {size, mtime, digest}})
        digest
    end
  end

  defp sanitize_scalar(val) when is_binary(val) do
    String.replace(val, ~r/['"\\\s[:cntrl:]]/u, "")
  end

  defp sanitize_container_slug(val) when is_binary(val) do
    cleaned =
      val
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9_.-]/u, "-")
      |> String.trim("-")

    if cleaned == "", do: "01", else: String.slice(cleaned, 0, 48)
  end

  @doc """
  Renderiza o script POSIX/Bash `install-runner.sh` auto-contido.
  """
  def render_script(base_url) when is_binary(base_url) do
    safe_base = sanitize_scalar(base_url)
    version = sanitize_scalar(WallyWest.version())

    """
    #!/usr/bin/env bash
    # ==============================================================================
    # Wally West Runner One-Liner Installer (v#{version})
    # Security Invariants:
    #   - Zero credentials in HTTP URLs / reverse-proxy access logs.
    #   - Token persisted strictly in /etc/wally-west/runner.env (chmod 0600).
    #   - SHA-256 verified before extracting any binary payload.
    #   - Fresh 256-bit local Erlang cookie + RELEASE_DISTRIBUTION=none (0 open ports).
    # ==============================================================================
    set -euo pipefail

    DEFAULT_CONTROLLER_URL='#{safe_base}'
    WALLY_VERSION='#{version}'
    GITHUB_REPO='#{@default_repo}'

    CONTROLLER_URL="${WALLY_CONTROLLER_URL:-${DEFAULT_CONTROLLER_URL}}"
    RUNNER_TOKEN="${WALLY_RUNNER_TOKEN:-}"
    BOOTSTRAP_TOKEN="${WALLY_RUNNER_BOOTSTRAP_TOKEN:-}"
    RUNNER_NAME="${WALLY_RUNNER_NAME:-$(hostname -s 2>/dev/null || hostname || echo runner-01)}"
    RUNNER_TAGS="${WALLY_RUNNER_TAGS:-linux}"
    RUNNER_SLOTS="${WALLY_SCHEDULER_SLOTS:-4}"
    INSTALL_MODE="${WALLY_INSTALL_MODE:-auto}"
    INSTALL_DIR="${WALLY_INSTALL_DIR:-/opt/wally-runner}"
    ENV_FILE="${WALLY_ENV_FILE:-/etc/wally-west/runner.env}"
    DATA_ROOT="${WALLY_RUNNER_STATE_DIR:-/var/lib/wally-runner}"
    CACERT_FILE="${WALLY_SALUS_CACERTFILE:-}"
    RUNNER_ONCE="${WALLY_RUNNER_ONCE:-false}"
    DO_UNINSTALL=0

    log()  { printf '[wally-runner] %s\\n' "$*" >&2; }
    fail() { printf '[wally-runner] ERRO: %s\\n' "$*" >&2; exit 1; }

    ORIG_ARGS=("$@")

    while [ "$#" -gt 0 ]; do
      case "$1" in
        --url)          CONTROLLER_URL="${2:-}"; shift 2 ;;
        --name)         RUNNER_NAME="${2:-}"; shift 2 ;;
        --tags)         RUNNER_TAGS="${2:-}"; shift 2 ;;
        --slots)        RUNNER_SLOTS="${2:-}"; shift 2 ;;
        --mode)         INSTALL_MODE="${2:-}"; shift 2 ;;
        --install-dir)  INSTALL_DIR="${2:-}"; shift 2 ;;
        --env-file)     ENV_FILE="${2:-}"; shift 2 ;;
        --cacert)       CACERT_FILE="${2:-}"; shift 2 ;;
        --once)         RUNNER_ONCE="true"; shift 1 ;;
        --uninstall)    DO_UNINSTALL=1; shift 1 ;;
        -h|--help)
          cat <<'USAGE'
    Usage:
      curl -fsSL '<URL>/install-runner.sh' | env WALLY_RUNNER_TOKEN='wally_rnr_...' bash -s -- [options]

    Options:
      --url <https://...>     Controller base URL
      --name <runner-name>    Runner identifier
      --tags <tag1,tag2>      Comma-separated runs_on tags (default: linux)
      --slots <1..64>         Concurrent execution slots (default: 4)
      --mode <auto|native|docker|podman>
      --cacert <path>         Custom CA certificate PEM path
      --once                  Single-job ephemeral mode
      --uninstall             Stop service and remove runner files
    USAGE
          exit 0
          ;;
        *)
          fail "Opcao desconhecida: $1"
          ;;
      esac
    done

    if [ "$(id -u)" -ne 0 ]; then
      if [ "${WALLY_SUDO_ESCALATED:-0}" = "1" ] || ! command -v sudo >/dev/null 2>&1; then
        fail "Execute como root (sudo nao encontrado neste host)."
      fi
      CONTROLLER_URL="${CONTROLLER_URL%/}"
      [ -n "${CONTROLLER_URL}" ] || fail "Informe --url <https://wally.example.com>."
      log "Usuario atual nao e root; elevando privilegios via sudo..."
      TMP_SELF="$(mktemp "${TMPDIR:-/tmp}/wally-install-self.XXXXXX")"
      chmod 0700 "${TMP_SELF}"
      trap 'rm -f "${TMP_SELF}" 2>/dev/null || true' EXIT
      SELF_CURL=(-fsSL --connect-timeout 10 --max-time 60)
      if [ -n "${CACERT_FILE}" ]; then
        [ -f "${CACERT_FILE}" ] || fail "Certificado CA nao encontrado em ${CACERT_FILE}"
        SELF_CURL+=(--cacert "${CACERT_FILE}")
      fi
      curl "${SELF_CURL[@]}" "${CONTROLLER_URL}/install-runner.sh" -o "${TMP_SELF}"
      sudo env \\
        WALLY_ROLE="${WALLY_ROLE:-runner}" \\
        WALLY_CONTROLLER_URL="${CONTROLLER_URL}" \\
        WALLY_RUNNER_TOKEN="${RUNNER_TOKEN}" \\
        WALLY_RUNNER_BOOTSTRAP_TOKEN="${BOOTSTRAP_TOKEN}" \\
        WALLY_RUNNER_NAME="${RUNNER_NAME}" \\
        WALLY_RUNNER_TAGS="${RUNNER_TAGS}" \\
        WALLY_SCHEDULER_SLOTS="${RUNNER_SLOTS}" \\
        WALLY_INSTALL_MODE="${INSTALL_MODE}" \\
        WALLY_INSTALL_DIR="${INSTALL_DIR}" \\
        WALLY_ENV_FILE="${ENV_FILE}" \\
        WALLY_RUNNER_STATE_DIR="${DATA_ROOT}" \\
        WALLY_SALUS_CACERTFILE="${CACERT_FILE}" \\
        WALLY_RUNNER_ONCE="${RUNNER_ONCE}" \\
        WALLY_SUDO_ESCALATED=1 \\
        bash "${TMP_SELF}" "${ORIG_ARGS[@]}"
      rc=$?
      rm -f "${TMP_SELF}" 2>/dev/null || true
      exit "$rc"
    fi

    if [ "${DO_UNINSTALL}" -eq 1 ]; then
      log "Removendo Wally West Runner..."
      if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
        systemctl stop wally-runner.service 2>/dev/null || true
        systemctl disable wally-runner.service 2>/dev/null || true
        rm -f /etc/systemd/system/wally-runner.service
        systemctl daemon-reload 2>/dev/null || true
      fi
      if [ -f "${DATA_ROOT}/runner.pid" ]; then
        kill "$(cat "${DATA_ROOT}/runner.pid")" 2>/dev/null || true
      fi
      if command -v pkill >/dev/null 2>&1; then
        pkill -f "${INSTALL_DIR}/release/erts-" 2>/dev/null || true
      fi
      for rt in docker podman; do
        if command -v "$rt" >/dev/null 2>&1; then
          "$rt" rm -f "wally-runner-${RUNNER_NAME}" >/dev/null 2>&1 || true
        fi
      done
      if [ ! -d /opt/wally-west ]; then
        rm -f /usr/local/bin/wally-step-helper
      fi
      rm -rf "${INSTALL_DIR}" "${ENV_FILE}"
      log "OK: Wally West Runner removido."
      exit 0
    fi

    CONTROLLER_URL="${CONTROLLER_URL%/}"
    [ -n "${CONTROLLER_URL}" ] || fail "Informe --url <https://wally.example.com>."
    if [ -z "${RUNNER_TOKEN}" ] && [ -z "${BOOTSTRAP_TOKEN}" ]; then
      fail "Defina WALLY_RUNNER_TOKEN='wally_rnr_...' (ou WALLY_RUNNER_BOOTSTRAP_TOKEN) no ambiente do sudo."
    fi

    case "${RUNNER_SLOTS}" in
      ''|*[!0-9]*) fail "--slots deve ser inteiro entre 1 e 64." ;;
    esac
    if [ "${RUNNER_SLOTS}" -lt 1 ] || [ "${RUNNER_SLOTS}" -gt 64 ]; then
      fail "--slots deve estar entre 1 e 64."
    fi

    for bin in curl tar; do
      command -v "$bin" >/dev/null 2>&1 || fail "Dependencia ausente no host: ${bin}"
    done

    CURL_ARGS=(-fsSL --connect-timeout 10 --max-time 120)
    if [ -n "${CACERT_FILE}" ]; then
      [ -f "${CACERT_FILE}" ] || fail "Certificado CA nao encontrado em ${CACERT_FILE}"
      CURL_ARGS+=(--cacert "${CACERT_FILE}")
    fi

    sha256_file() {
      if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print tolower($1)}'
      elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print tolower($1)}'
      elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 "$1" | awk '{print tolower($NF)}'
      else
        fail "Nenhum utilitario SHA-256 encontrado (sha256sum, shasum ou openssl)."
      fi
    }

    detect_arch() {
      case "$(uname -m)" in
        x86_64|amd64) echo "x86_64" ;;
        aarch64|arm64) echo "arm64" ;;
        *) fail "Arquitetura CPU nao suportada automaticamente: $(uname -m)" ;;
      esac
    }

    detect_libc() {
      if ls /lib/ld-musl-*.so.1 >/dev/null 2>&1; then
        if ldd --version 2>&1 | grep -qi musl || [ -f /etc/alpine-release ]; then
          echo "musl"
          return 0
        fi
      fi
      echo "gnu"
    }

    detect_oci_runtime() {
      if command -v podman >/dev/null 2>&1; then
        echo "podman"
      elif command -v docker >/dev/null 2>&1; then
        echo "docker"
      else
        echo "none"
      fi
    }

    log "Verificando conectividade TLS/HTTP com ${CONTROLLER_URL}/health..."
    if ! curl "${CURL_ARGS[@]}" "${CONTROLLER_URL}/health" >/dev/null; then
      fail "Nao foi possivel conectar em ${CONTROLLER_URL}/health (verifique DNS, /etc/hosts ou certificado TLS)."
    fi

    HOST_ARCH="$(detect_arch)"
    HOST_LIBC="$(detect_libc)"
    OCI_RT="$(detect_oci_runtime)"
    WORK_DIR="${DATA_ROOT}/work"
    TMP_RUN_DIR="${DATA_ROOT}/tmp"

    STEP_ISOLATION_OK=0

    write_env_file() {
      local mode_kind="$1"
      umask 077
      mkdir -p "$(dirname "${ENV_FILE}")"
      chmod 0700 "$(dirname "${ENV_FILE}")"
      {
        printf 'WALLY_ROLE=runner\\n'
        printf 'WALLY_CONTROLLER_URL=%s\\n' "${CONTROLLER_URL}"
        if [ -n "${RUNNER_TOKEN}" ]; then
          printf 'WALLY_RUNNER_TOKEN=%s\\n' "${RUNNER_TOKEN}"
        fi
        if [ -n "${BOOTSTRAP_TOKEN}" ]; then
          printf 'WALLY_RUNNER_BOOTSTRAP_TOKEN=%s\\n' "${BOOTSTRAP_TOKEN}"
        fi
        printf 'WALLY_RUNNER_NAME=%s\\n' "${RUNNER_NAME}"
        printf 'WALLY_RUNNER_TAGS=%s\\n' "${RUNNER_TAGS}"
        printf 'WALLY_SCHEDULER_SLOTS=%s\\n' "${RUNNER_SLOTS}"
        printf 'WALLY_RUNNER_ONCE=%s\\n' "${RUNNER_ONCE}"
        if [ "${mode_kind}" = "native" ]; then
          printf 'HOME=%s\\n' "${INSTALL_DIR}"
          printf 'WALLY_STORE_PATH=%s/wally-runner.dets\\n' "${DATA_ROOT}"
          printf 'WALLY_WORK_DIR=%s\\n' "${WORK_DIR}"
          printf 'WALLY_OCI_RUNTIME=auto\\n'
          printf 'RELEASE_DISTRIBUTION=none\\n'
          printf 'RELEASE_TMP=%s\\n' "${TMP_RUN_DIR}"
          if [ "${STEP_ISOLATION_OK}" -eq 1 ]; then
            printf 'WALLY_STEP_USER=wally-step\\n'
          else
            printf 'WALLY_STEP_USER=\\n'
          fi
        fi
        if [ -n "${CACERT_FILE}" ]; then
          printf 'WALLY_SALUS_CACERTFILE=%s\\n' "${CACERT_FILE}"
        fi
      } > "${ENV_FILE}.tmp"
      chmod 0600 "${ENV_FILE}.tmp"
      mv "${ENV_FILE}.tmp" "${ENV_FILE}"
    }

    run_container_install() {
      local engine="$1"
      command -v "${engine}" >/dev/null 2>&1 || fail "Runtime '${engine}' nao encontrado no host."
      write_env_file "container"
      local cname
      cname="wally-runner-$(printf '%s' "${RUNNER_NAME}" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9_.-]/-/g')"
      local img="ghcr.io/${GITHUB_REPO}:${WALLY_VERSION}"
      log "Iniciando runner containerizado (${engine}) -> ${img} (${cname})..."
      "${engine}" rm -f "${cname}" >/dev/null 2>&1 || true
      "${engine}" run -d \\
        --name "${cname}" \\
        --restart unless-stopped \\
        --env-file "${ENV_FILE}" \\
        "${img}" >/dev/null
      log "OK: Container '${cname}' iniciado e autenticando em ${CONTROLLER_URL} (env 0600 em ${ENV_FILE})."
    }

    if [ "${INSTALL_MODE}" = "docker" ] || [ "${INSTALL_MODE}" = "podman" ]; then
      run_container_install "${INSTALL_MODE}"
      exit 0
    fi

    STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/wally-runner-install.XXXXXX")"
    chmod 0700 "${STAGE_DIR}"
    trap 'rm -rf "${STAGE_DIR}" 2>/dev/null || true' EXIT

    BUNDLE_URL=""
    EXPECTED_SHA=""
    BUNDLE_NAME=""

    if curl "${CURL_ARGS[@]}" "${CONTROLLER_URL}/runners/dist/manifest.txt" > "${STAGE_DIR}/manifest.txt" 2>/dev/null; then
      MATCH_LINE="$(awk -v a="${HOST_ARCH}" -v l="${HOST_LIBC}" '$1 == a && $2 == l { print $3, $4; exit }' "${STAGE_DIR}/manifest.txt")"
      if [ -n "${MATCH_LINE}" ]; then
        EXPECTED_SHA="$(printf '%s' "${MATCH_LINE}" | awk '{print tolower($1)}')"
        BUNDLE_NAME="$(printf '%s' "${MATCH_LINE}" | awk '{print $2}')"
        BUNDLE_URL="${CONTROLLER_URL}/runners/dist/${BUNDLE_NAME}"
      fi
    fi

    if [ -z "${BUNDLE_URL}" ]; then
      GH_BASE="https://github.com/${GITHUB_REPO}/releases/download/v${WALLY_VERSION}"
      CANDIDATE="wally-west-${WALLY_VERSION}-linux-${HOST_ARCH}-${HOST_LIBC}.tar.gz"
      if curl "${CURL_ARGS[@]}" "${GH_BASE}/SHA256SUMS" > "${STAGE_DIR}/SHA256SUMS" 2>/dev/null; then
        EXPECTED_SHA="$(awk -v f="${CANDIDATE}" '$2 == f || $2 == ("*" f) { print tolower($1); exit }' "${STAGE_DIR}/SHA256SUMS")"
        if [ -n "${EXPECTED_SHA}" ]; then
          BUNDLE_NAME="${CANDIDATE}"
          BUNDLE_URL="${GH_BASE}/${CANDIDATE}"
        fi
      fi
    fi

    if [ -z "${BUNDLE_URL}" ]; then
      if [ "${INSTALL_MODE}" = "auto" ] && [ "${OCI_RT}" != "none" ]; then
        log "Pacote nativo (${HOST_ARCH}-${HOST_LIBC}) nao encontrado; usando container (${OCI_RT})..."
        run_container_install "${OCI_RT}"
        exit 0
      fi
      fail "Pacote nativo linux-${HOST_ARCH}-${HOST_LIBC} indisponivel e nenhum runtime Docker/Podman detectado."
    fi

    log "Baixando pacote ${BUNDLE_NAME} (${HOST_ARCH}-${HOST_LIBC})..."
    curl "${CURL_ARGS[@]}" "${BUNDLE_URL}" -o "${STAGE_DIR}/bundle.tar.gz"

    ACTUAL_SHA="$(sha256_file "${STAGE_DIR}/bundle.tar.gz")"
    if [ "${ACTUAL_SHA}" != "${EXPECTED_SHA}" ]; then
      fail "Falha de integridade SHA-256! Esperado=${EXPECTED_SHA} Obtido=${ACTUAL_SHA}"
    fi
    log "SHA-256 verificado (${ACTUAL_SHA})."

    mkdir -p "${STAGE_DIR}/unpack"
    tar -C "${STAGE_DIR}/unpack" -xzf "${STAGE_DIR}/bundle.tar.gz"

    REL_BIN="$(find "${STAGE_DIR}/unpack" -maxdepth 4 -type f -path '*/release/bin/wally_west' | head -n 1)"
    [ -n "${REL_BIN}" ] || fail "Estrutura invalida no pacote: release/bin/wally_west ausente."
    EXTRACTED_REL_DIR="$(dirname "$(dirname "${REL_BIN}")")"
    EXTRACTED_ROOT_DIR="$(dirname "${EXTRACTED_REL_DIR}")"

    ensure_system_account() {
      local acct="$1"
      local home_arg="$2"
      if ! getent group "${acct}" >/dev/null 2>&1; then
        if command -v groupadd >/dev/null 2>&1; then
          groupadd --system "${acct}" 2>/dev/null || true
        elif command -v addgroup >/dev/null 2>&1; then
          addgroup -S "${acct}" 2>/dev/null || true
        fi
      fi
      if ! id -u "${acct}" >/dev/null 2>&1; then
        if command -v useradd >/dev/null 2>&1; then
          useradd --system --gid "${acct}" --home-dir "${home_arg}" --no-create-home --shell /bin/sh "${acct}" 2>/dev/null || \\
            useradd --system --no-create-home --shell /bin/sh "${acct}" 2>/dev/null || true
        elif command -v adduser >/dev/null 2>&1; then
          adduser -S -D -H -G "${acct}" -h "${home_arg}" -s /bin/sh "${acct}" 2>/dev/null || \\
            adduser -S -D -H -s /bin/sh "${acct}" 2>/dev/null || true
        fi
      fi
    }

    ensure_system_account "wally" "${INSTALL_DIR}"
    ensure_system_account "wally-step" "/nonexistent"

    if getent group docker >/dev/null 2>&1 && id -u wally >/dev/null 2>&1; then
      usermod -aG docker wally 2>/dev/null || addgroup wally docker 2>/dev/null || true
    fi

    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
      systemctl stop wally-runner.service 2>/dev/null || true
    else
      [ -f "${DATA_ROOT}/runner.pid" ] && kill "$(cat "${DATA_ROOT}/runner.pid")" 2>/dev/null || true
      command -v pkill >/dev/null 2>&1 && pkill -f "${INSTALL_DIR}/release/erts-" 2>/dev/null || true
    fi

    RUNNER_USER="root"
    RUNNER_GROUP="root"
    if id -u wally >/dev/null 2>&1; then
      RUNNER_USER="wally"
      RUNNER_GROUP="$(id -gn wally 2>/dev/null || echo wally)"
    fi

    mkdir -p "${INSTALL_DIR}" "${WORK_DIR}" "${TMP_RUN_DIR}"
    chown "${RUNNER_USER}:${RUNNER_GROUP}" "${INSTALL_DIR}" "${DATA_ROOT}" "${WORK_DIR}" "${TMP_RUN_DIR}"
    chmod 0755 "${INSTALL_DIR}" "${DATA_ROOT}"
    chmod 1777 "${WORK_DIR}"
    chmod 0700 "${TMP_RUN_DIR}"
    rm -f "${TMP_RUN_DIR}/runner.ready"

    rm -rf "${INSTALL_DIR}/release.new"
    mv "${EXTRACTED_REL_DIR}" "${INSTALL_DIR}/release.new"

    umask 077
    head -c 32 /dev/urandom | base64 | tr -d '\\r\\n' > "${INSTALL_DIR}/release.new/releases/COOKIE"
    chown -R "${RUNNER_USER}:${RUNNER_GROUP}" "${INSTALL_DIR}/release.new"
    chmod 0400 "${INSTALL_DIR}/release.new/releases/COOKIE"

    rm -rf "${INSTALL_DIR}/release.prev"
    if [ -d "${INSTALL_DIR}/release" ]; then
      mv "${INSTALL_DIR}/release" "${INSTALL_DIR}/release.prev"
    fi
    mv "${INSTALL_DIR}/release.new" "${INSTALL_DIR}/release"
    rm -rf "${INSTALL_DIR}/release.prev"

    if [ -f "${EXTRACTED_ROOT_DIR}/bin/wally-step-helper" ] && { [ ! -f /usr/local/bin/wally-step-helper ] || [ ! -d /opt/wally-west ]; }; then
      if [ "${RUNNER_USER}" = "wally" ]; then
        install -m 04750 -o 0 -g "${RUNNER_GROUP}" "${EXTRACTED_ROOT_DIR}/bin/wally-step-helper" /usr/local/bin/wally-step-helper
      else
        install -m 0750 -o 0 -g 0 "${EXTRACTED_ROOT_DIR}/bin/wally-step-helper" /usr/local/bin/wally-step-helper
      fi
    fi
    if [ -f "${EXTRACTED_ROOT_DIR}/bin/wally" ] && [ ! -f /usr/local/bin/wally ]; then
      install -m 0755 -o 0 -g 0 "${EXTRACTED_ROOT_DIR}/bin/wally" /usr/local/bin/wally
    fi

    run_as_runner_user() {
      if command -v setpriv >/dev/null 2>&1; then
        setpriv --reuid="${RUNNER_USER}" --regid="${RUNNER_GROUP}" --init-groups "$@"
      elif command -v su-exec >/dev/null 2>&1; then
        su-exec "${RUNNER_USER}:${RUNNER_GROUP}" "$@"
      else
        su -s /bin/sh "${RUNNER_USER}" -c '"$@"' -- sh "$@"
      fi
    }

    if [ "${RUNNER_USER}" = "wally" ] && [ -x /usr/local/bin/wally-step-helper ] && id -u wally-step >/dev/null 2>&1; then
      if run_as_runner_user /usr/local/bin/wally-step-helper exec wally-step true </dev/null >/dev/null 2>&1; then
        STEP_ISOLATION_OK=1
      fi
    fi

    cat > "${INSTALL_DIR}/uninstall.sh" <<UNINST
    #!/usr/bin/env bash
    set -euo pipefail
    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
      systemctl stop wally-runner.service 2>/dev/null || true
      systemctl disable wally-runner.service 2>/dev/null || true
      rm -f /etc/systemd/system/wally-runner.service
      systemctl daemon-reload 2>/dev/null || true
    fi
    [ -f "${DATA_ROOT}/runner.pid" ] && kill "\\$(cat "${DATA_ROOT}/runner.pid")" 2>/dev/null || true
    command -v pkill >/dev/null 2>&1 && pkill -f "${INSTALL_DIR}/release/erts-" 2>/dev/null || true
    [ -d /opt/wally-west ] || rm -f /usr/local/bin/wally-step-helper
    rm -rf "${INSTALL_DIR}" "${ENV_FILE}" "${DATA_ROOT}"
    printf '[wally-runner] Runner desinstalado com sucesso.\\n'
    UNINST
    chmod 0755 "${INSTALL_DIR}/uninstall.sh"

    write_env_file "native"

    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
      cat > /etc/systemd/system/wally-runner.service <<UNIT
    [Unit]
    Description=Wally West Remote CI/CD Runner (${RUNNER_NAME})
    After=network-online.target
    Wants=network-online.target

    [Service]
    Type=simple
    User=${RUNNER_USER}
    Group=${RUNNER_GROUP}
    WorkingDirectory=${INSTALL_DIR}
    EnvironmentFile=${ENV_FILE}
    ExecStart=${INSTALL_DIR}/release/bin/wally_west start
    Restart=always
    RestartSec=3
    LimitNOFILE=65535

    [Install]
    WantedBy=multi-user.target
    UNIT
      systemctl daemon-reload
      systemctl enable --now wally-runner.service >/dev/null
    else
      log "systemd ausente; iniciando runner em modo daemon supervisionado (${RUNNER_USER})..."
      touch "${DATA_ROOT}/runner.log"
      chown "${RUNNER_USER}:${RUNNER_GROUP}" "${DATA_ROOT}/runner.log"
      chmod 0600 "${DATA_ROOT}/runner.log"
      (
        set -a
        # shellcheck disable=SC1090
        . "${ENV_FILE}"
        set +a
        export HOME="${INSTALL_DIR}" USER="${RUNNER_USER}" LOGNAME="${RUNNER_USER}"
        cd "${INSTALL_DIR}"
        SETSID_BIN=""
        command -v setsid >/dev/null 2>&1 && SETSID_BIN="setsid"
        if [ "${RUNNER_USER}" != "root" ] && command -v setpriv >/dev/null 2>&1; then
          nohup ${SETSID_BIN} setpriv --reuid="${RUNNER_USER}" --regid="${RUNNER_GROUP}" --init-groups "${INSTALL_DIR}/release/bin/wally_west" start </dev/null >"${DATA_ROOT}/runner.log" 2>&1 &
        elif [ "${RUNNER_USER}" != "root" ] && command -v su-exec >/dev/null 2>&1; then
          nohup ${SETSID_BIN} su-exec "${RUNNER_USER}:${RUNNER_GROUP}" "${INSTALL_DIR}/release/bin/wally_west" start </dev/null >"${DATA_ROOT}/runner.log" 2>&1 &
        else
          nohup ${SETSID_BIN} "${INSTALL_DIR}/release/bin/wally_west" start </dev/null >"${DATA_ROOT}/runner.log" 2>&1 &
        fi
        echo "$!" > "${DATA_ROOT}/runner.pid"
      )
    fi

    log "Aguardando handshake com ${CONTROLLER_URL}..."
    READY_OK=0
    for _ in $(seq 1 20); do
      if [ -f "${TMP_RUN_DIR}/runner.ready" ]; then
        READY_OK=1
        break
      fi
      sleep 1
    done

    if [ "${READY_OK}" -eq 1 ]; then
      log "OK: Runner '${RUNNER_NAME}' instalado, autenticado e online em ${CONTROLLER_URL}!"
      log "Env: ${ENV_FILE} (0600) | Desinstalar: sudo ${INSTALL_DIR}/uninstall.sh"
    else
      log "AVISO: Runner instalado, mas ainda aguardando primeiro heartbeat (verifique 'journalctl -u wally-runner -n 40')."
    fi
    """
  end
end
