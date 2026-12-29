---
title: "Docker Compose Installation and Environment Variables"
slug: "instalacao-docker-compose-e-variaveis"
sidebar_position: 1
category: "operacao-e-deploy"
order: 1
version: "0.9.0"
---

# Docker Compose Installation and Environment Variables

The official Wally West distribution (`v0.9.0`) uses a multi-stage build to package an Elixir/OTP release on Alpine Linux 3.21. It includes `tini` as PID 1, a non-root `wally` runtime user (`uid 1000`), an isolated `wally-step` executor (`uid 1001`), and a complete CI toolchain with `bash`, `git`, `openssh-client` (`ssh`), `curl`, `jq`, Node.js 22 LTS (`node` + `npm`), `tar`, `openssl`, `docker` CLI, and the official `/usr/local/bin/wally` CLI. Two segregated volumes separate durable control-plane state (`wally_west_data:/app/tmp` in `0700` mode for the three `DETS` files and AEAD vault) from ephemeral step workspaces (`wally_west_work:/var/run/wally-work`).

## Start the Service in Production

In the project root, copy the `.env.example` template, generate random 256-bit secrets (`64` hexadecimal characters) for `WALLY_MASTER_KEY` and `WALLY_ADMIN_TOKEN`, restrict `.env` file permissions, and build the service:

```bash
cp .env.example .env
MASTER_KEY="$(openssl rand -hex 32)"
ADMIN_TOKEN="$(openssl rand -hex 32)"

awk -v mk="$MASTER_KEY" -v at="$ADMIN_TOKEN" '
  /^WALLY_MASTER_KEY=/ { print "WALLY_MASTER_KEY=" mk; next }
  /^WALLY_ADMIN_TOKEN=/ { print "WALLY_ADMIN_TOKEN=" at; next }
  { print }
' .env > .env.tmp && mv .env.tmp .env
chmod 600 .env

docker compose up -d --build
```

> [!CAUTION]
> With `MIX_ENV=prod`, the process aborts immediately at startup (`config/runtime.exs`) if `WALLY_MASTER_KEY` is missing or shorter than `16` bytes. Keep a copy of this key in an external enterprise vault. Without it, you cannot decrypt the tokens in `wally-integrations.dets` after migrating to another host.

Verify liveness and fail-closed readiness across all three `DETS` tables via `/health`, `/ready`, or `./bin/wally status`:

```bash
curl -fsS http://127.0.0.1:8390/health
curl -fsS http://127.0.0.1:8390/ready
./bin/wally status
```

```json
{
  "connectors": {
    "azuredevops": "open",
    "bitbucket": "open",
    "github": "open",
    "gitlab": "open"
  },
  "dets_ok": true,
  "fleet_busy_slots": 0,
  "fleet_slots": 8,
  "notifications_configured": false,
  "oci_runtime": "none",
  "queue": "ets",
  "redis": false,
  "role": "all",
  "runners_online": 1,
  "s3_enabled": false,
  "scheduler_slots": 8,
  "serve_ui": true,
  "service": "wally-west",
  "status": "ok",
  "storage_mode": "inline",
  "storage_recommended": false,
  "ui_mode": "standalone",
  "version": "0.9.0"
}
```

### Running OCI Container Steps (`"image": "alpine:3.21"`) in Docker Compose (`oci-dind`)

To run isolated OCI container steps inside Docker Compose without exposing the host `/var/run/docker.sock`, start the opt-in `oci-dind` sidecar profile in one command:

```bash
WALLY_DOCKER_HOST=tcp://wally-dind:2376 WALLY_DOCKER_TLS_VERIFY=1 docker compose --profile oci-dind up -d --build
```

The `wally-dind` sidecar enforces mTLS (`:2376` with `0700` client certificates restricted to `uid 1000` `wally`) and shares only the ephemeral workspace volume `wally_west_work:/var/run/wally-work` (`WALLY_WORK_DIR`), keeping `/app/tmp` (`0700` `DETS` vault) inaccessible to the container daemon and publishing zero DinD ports on the host. On bare-metal servers or VMs under `systemd`, install rootless `podman` or `docker` directly; if you choose host-socket mounts (DooD), set `WALLY_HOST_WORK_DIR` to the matching host directory.

> [!TIP]
> To run entirely **without Salus**, isolate the control plane with dedicated workers (`worker-node-a` and `worker-node-b`), or deploy on Kubernetes, follow the recipes in [Deployment Topologies: OneAll, Without Salus, Dedicated Runners, and Kubernetes](#/docs/topologias-oneall-sem-salus-runners-e-kubernetes).

## Web Console and Headless Mode (`WALLY_FRONTEND_ENABLED` / `/api/v1/system/ui`)

To run Wally West exclusively as a programmatic pipeline engine behind an internal developer platform (such as the Aegis ADP BFF) or S2S automation, disable the built-in console with the canonical setting `WALLY_FRONTEND_ENABLED=false`. The `WALLY_SERVE_UI` alias still has the same effect. To prevent anyone from re-enabling the console through the API or UI, set `WALLY_FRONTEND_LOCKED=true`:

```dotenv
WALLY_FRONTEND_ENABLED=false
WALLY_FRONTEND_LOCKED=true
WALLY_COOKIE_AUTH_ENABLED=false
WALLY_CORS_ORIGINS=https://adp.example.internal
WALLY_ADMIN_TOKEN=<64-hex-characters-generated-with-openssl>
WALLY_METRICS_TOKEN=<64-hex-characters-for-prometheus>

# Optional: configure Salus IAM federation via the environment or the vault at /api/v1/integrations/iam
WALLY_SALUS_ISSUER_URL=https://salus.example.internal/t/platform
WALLY_SALUS_AUDIENCE=wally-west-api
WALLY_SALUS_CLIENT_ID=wally-west-s2s
WALLY_SALUS_CLIENT_SECRET=<salus-s2s-secret>
WALLY_SALUS_REQUIRED=true
```

With the console disabled, `/`, `/app.js`, `/app.css`, `/ui/*`, `/fonts/*`, and `/docs/img/*` return a JSON `404` (`{"error": "NOT_FOUND"}`) without requiring static assets on disk. `GET /health` reports `"serve_ui": false` and `"ui_mode": "headless"`. All `/api/v1/*` routes, `/api/v1/openapi.json` (OpenAPI `3.1.0`), the `/api/v1/events` SSE stream, `/metrics`, runner routes at `/api/v1/runners*`, and webhooks at `/api/v1/webhooks/:provider` remain available with bearer authentication (`WALLY_ADMIN_TOKEN`, Salus IAM, or OIDC/JWKS), without `Origin != Host` false positives behind BFF proxies.

When `WALLY_FRONTEND_LOCKED` is off (`locked: false`), administrators with `:iam_admin` or `:vault_manage` can also inspect and toggle the console at runtime via `GET /api/v1/system/ui` and `PUT /api/v1/system/ui` without restarting the BEAM process. The engine stores the `{:system, :ui_config}` override in the vault's DETS table and in `:persistent_term`.

Two safeguards prevent operators from locking themselves out when disabling the UI at runtime. First, the node must be ready for S2S recovery (`s2s_ready: true`): `WALLY_ADMIN_TOKEN` must be set, a Salus S2S client must be active, an OIDC provider must be configured, or the request must already use bearer authentication. Otherwise, the endpoint returns `409 UI_DISABLE_LOCKOUT_RISK`. Second, the payload must explicitly confirm `"confirm_headless": "HEADLESS"`. If the environment sets `WALLY_FRONTEND_LOCKED=true`, all `PUT /api/v1/system/ui` requests return `409 FRONTEND_MODE_LOCKED_BY_ENV`:

```bash
## 1. Check console state, source (env_locked | ui_override | env_default), and S2S readiness
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/system/ui

## 2. Disable the console and cookie sessions at runtime (requires s2s_ready=true and confirm_headless="HEADLESS")
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/system/ui \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "frontend_enabled": false,
    "confirm_headless": "HEADLESS",
    "disable_cookie_auth": true
  }'

## 3. Re-enable the web console on demand via the bearer-authenticated API (also returned in reactivate_curl)
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/system/ui \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"frontend_enabled": true}'

## 4. Download the OpenAPI 3.1.0 specification for registration in the ADP portal
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/openapi.json | jq '.openapi, .info.version'
```

## Linux Capabilities and the `no-new-privileges` Policy

The official `docker-compose.yml` drops all kernel capabilities (`cap_drop: [ALL]`) and grants only `SETUID`, `SETGID`, `KILL`, and `CHOWN`, together with `security_opt: ["no-new-privileges:false"]`.

The HTTP engine and the BEAM VM start without privileges as `USER wally` (`uid 1000`). To run each shell step as a different user (`wally-step`, `uid 1001`) and transfer ownership of temporary `0600` files for `file`/`ssh_key` secrets without granting the container `DAC_OVERRIDE` or `FOWNER`, the engine invokes the only `04750` (`root:wally`) binary in the image: `/usr/local/bin/wally-step-helper`. The build removes all other Alpine `setuid`/`setgid` binaries.

If the host Docker daemon enforces `no-new-privileges:true` globally, the Linux kernel ignores the setuid bit on the `04750` helper, so the `geteuid() == 0` check fails safely (`STEP_ISOLATION_UNAVAILABLE`). Keeping `no-new-privileges:false` at the container level allows the `1000 -> helper -> 1001` transition. The C helper itself calls `prctl(PR_SET_NO_NEW_PRIVS, 1)` irreversibly just before `execl("/bin/sh", ...)`. If you use OCI container steps (`image:`) on a host with Podman or Docker, each step container also starts explicitly with `--cap-drop=ALL` and `--security-opt=no-new-privileges`.

## Complete Environment Variable Reference

| Variable | Default | Scope and Behavior |
| :--- | :--- | :--- |
| `WALLY_MASTER_KEY` | Required in `:prod` | Cryptographic seed (`>= 16` bytes; `32` hex-encoded bytes recommended) that `HKDF-SHA256` uses to derive the vault's `AES-256-GCM` key. |
| `WALLY_MASTER_KEY_PREVIOUS` | Empty | Optional previous master key enabling zero-downtime vault key rotation via `POST /api/v1/system/vault/rekey` (clear after rekey finishes). |
| `WALLY_ADMIN_TOKEN` | Empty | Local *break-glass* credential (`Authorization: Bearer <token>`) valid in all IAM modes. If empty and no IAM provider is `required`, only direct loopback and private RFC1918/ULA clients can administer the instance (public `X-Forwarded-For` / `X-Real-IP` hops are rejected with `401`). |
| `WALLY_ROLE` | `all` | BEAM process role: `all` (controller and embedded executor), `controller` (API/queue/leases only), or `runner` (remote HTTP Pull agent). |
| `WALLY_CONTROLLER_URL` | Empty | Central controller base URL when `WALLY_ROLE=runner` (e.g., `https://wally.example.internal`). |
| `WALLY_RUNNER_NAME` | Node hostname | Logical name the `WALLY_ROLE=runner` agent advertises at registration or self-enrollment (e.g., `worker-node-a`). |
| `WALLY_RUNNER_TOKEN` | Empty | Static `wally_rnr_*` token issued by `POST /api/v1/runners` for S2S authentication (`ephemeral: false`). |
| `WALLY_RUNNER_BOOTSTRAP_TOKEN` | Empty | Shared secret (`>= 16` bytes) that enables `POST /api/v1/runners/enroll` (`ephemeral: true`) for Compose `--scale` pools or Kubernetes pods. |
| `WALLY_RUNNER_TAGS` | Empty | Comma-separated `runs_on` tags advertised by the embedded or remote executor (e.g., `linux,dedicated,node-a`). |
| `WALLY_HOST_BIND` | `127.0.0.1` | Docker host interface on which Compose publishes the HTTP port. |
| `WALLY_HOST_PORT` | `8390` | TCP port that `docker-compose.yml` publishes on the Docker host. |
| `WALLY_BIND_HOST` | `0.0.0.0` | IPv4 or IPv6 literal on which the `Bandit` server listens internally. |
| `WALLY_HTTP_PORT` | `8390` | Internal HTTP port that `Bandit` listens on and `HEALTHCHECK` probes. |
| `WALLY_FRONTEND_ENABLED` | `true` | Canonical setting that enables (`true`, `ui_mode: "standalone"`) or disables (`false`, `ui_mode: "headless"`) console routes (`/`, `/app.js`, `/app.css`, `/ui/*`, `/fonts/*`, and `/docs/img/*`). |
| `WALLY_FRONTEND_LOCKED` | `false` | When `true`, locks the console state set in the environment (`source: "env_locked"`) and rejects changes via `PUT /api/v1/system/ui` with `409 FRONTEND_MODE_LOCKED_BY_ENV`. |
| `WALLY_SERVE_UI` | `true` | Backward-compatible alias for `WALLY_FRONTEND_ENABLED` when the latter is unset. |
| `WALLY_COOKIE_AUTH_ENABLED` | `true` | When `false`, disables session cookies (`wally_salus_sid`, returning `403 HEADLESS_S2S_ONLY` at `/api/v1/auth/login`) and requires `Authorization: Bearer`. |
| `WALLY_CORS_ORIGINS` | Empty (same-origin) | Comma-separated list of allowed external origins (e.g., `https://adp.example.internal`) for `OPTIONS` preflight requests and CORS headers on `/api/v1/*`. |
| `WALLY_MCP_MODE` | `full` | Default operational security ring of the embedded MCP server (`full` enables `14/14` tools; `author_only` enables `11/14`; `read_only` caps at `10/14` non-mutating observability, RCA, and lint tools). See [MCP Server for LLMs](#/docs/servidor-mcp-controle-llms). |
| `WALLY_MCP_MODE_LOCKED` | `false` | When `true`, locks `WALLY_MCP_MODE` from the environment (`source: "env_locked"`) and rejects runtime changes via `PUT /api/v1/mcp/config` with `409 MCP_MODE_LOCKED_BY_ENV`. |
| `WALLY_PLUGIN_ALLOW_TRUSTED` | `0` | **Disabled by default.** When `1`, allows granting `trusted` isolation at `enable` (still requiring `confirm_id` and `consent_text_sha256`); otherwise returns `403 trusted_disabled_by_operator`. |
| `WALLY_PLUGIN_ALLOW_PRIVATE_BACKENDS` | `true` | Allows RFC 1918 / ULA destinations in SDK plugin `backend.url` **only** with a valid `backend_ack` at `enable`; `false` blocks all private IPs. |
| `WALLY_PLUGIN_BACKEND_ALLOW` | Empty | Comma-separated `cidr[:port]\|host[:port]` list for Plugin SDK backends; when set, acts as a mandatory allowlist. |
| `WALLY_PLUGIN_ALLOW_LOOPBACK` | `0` | Allows `127.0.0.1`/`::1` in plugin `backend.url` for local development only. |
| `WALLY_PLUGIN_DENY_PORTS` | Empty | Additional TCP ports denied for plugin backends on top of the built-in infrastructure port denylist (`22`, `2375/2376`, `5432`, `6333/6334`, `6379`, `8006`, `8460..8463`, etc.). |
| `WALLY_PLUGIN_STS_ROTATE_DAYS` | `30` | Interval in days (`1..365`) for automatic Ed25519 key rotation in the internal plugin STS. |
| `WALLY_PLUGINS_INSTALL_ENABLED` | `1` | When `0`, blocks installations on `POST /api/v1/plugin-packages` and `POST /api/v1/plugin-packages/catalog/:id/install` (`403 install_disabled_by_operator`). |
| `WALLY_PLUGINS_DISABLED` | `0` | When `1`, completely disables the Layered Plugin SDK (empty registry/catalog and `404` on `/api/v1/x/*`). |
| `WALLY_SEED_BUNDLED_PLUGINS` | Auto on first boot | Seeds the 3 bundled `priv/bundled-plugins/*.tgz` packages (`artifact-inspector`, `dora-delivery`, and `finops-estimator`) in `disabled` state when `plugins.json` does not exist yet (`0`/`false` skips automatic seeding). |
| `WALLY_BACKUP_PLUGIN_PACKAGES` | `true` | When `false`, omits `plugin-packages/*.tgz` from `.tgz` hot backups while keeping `plugins.json` (without `webhook_secret`). |
| `WALLY_PUBLIC_ORIGIN` | Empty | Public origin of Wally West (e.g., `https://wally.example.internal`); tightens the plugin `shell.html` CSP to origin+path. |
| `WALLY_TRUSTED_PROXIES` | Empty | Trusted proxy CIDRs whose `X-Forwarded-For` is accepted by the plugin gateway (otherwise uses `conn.remote_ip`). |
| `WALLY_METRICS_TOKEN` | Empty | Optional dedicated bearer token required for `GET /metrics` when set. Keeps the Prometheus credential separate from `WALLY_ADMIN_TOKEN`. |
| `WALLY_SCM_POLL_SECONDS` | `25` | Outbound branch-polling interval in seconds for `WallyWest.ScmPoller` (effective minimum `5` s; `0`, `false`, `off`, or `no` disables polling), checking bound GitHub/GitLab branches with conditional `If-None-Match` (`ETag` -> `304 Not Modified`, zero GitHub API rate-limit cost on idle ticks) for zero-port GitOps behind private LAN/NAT. |
| `WALLY_STEP_USER` | `wally-step` | Dedicated POSIX user for commands in `exec` mode (`uid 1001` in the official image; empty `""` on `PodSecurity: restricted` Kubernetes runners). |
| `WALLY_OCI_RUNTIME` | `auto` | Selects the container runtime binary (`auto`, `none`, or an explicit path such as `/usr/bin/podman` or `/usr/bin/docker`), interpolated natively in `docker-compose.yml`. |
| `WALLY_DOCKER_HOST` | Empty | Remote mTLS Docker daemon endpoint injected as `DOCKER_HOST` into the container (e.g., `tcp://wally-dind:2376` with `WALLY_DOCKER_TLS_VERIFY=1` under `--profile oci-dind`). |
| `WALLY_WORK_DIR` | `/var/run/wally-work` | Ephemeral workspace directory for step checkouts and file secrets, physically separated from `/app/tmp` (`0700` `DETS`). |
| `WALLY_HOST_WORK_DIR` | Empty | Matching host path required only when mounting the host Docker socket directly (DooD). |
| `WALLY_EGRESS_ALLOWLIST` | Empty (fail-closed) | Comma-separated hosts without a scheme for `image` steps with `network: "egress"`. IP addresses must appear literally in the list. Do not include the LAN. |
| `WALLY_SCHEDULER_SLOTS` | Online CPU cores | Maximum number of concurrent steps (`System.schedulers_online()` when omitted). |
| `WALLY_MAX_LOG_BYTES` | `1048576` (`1 MiB`) | Global byte limit per job log. Logs truncate at a valid UTF-8 boundary with the suffix `[log truncado]`. A step may set `max_log_bytes` up to this limit. |
| `WALLY_MAX_ARTIFACT_BYTES` | `268435456` (`256 MiB`) | Byte limit per artifact streamed by remote runners (`413 ARTIFACT_TOO_LARGE` if exceeded). |
| `WALLY_MAX_STEP_TIMEOUT` | `3600` | Upper bound for `timeout_seconds`. Missing, invalid, `< 3600`, or `> 86400` values leave the limit at `3600`. Operators can raise it to `86400`. |
| `WALLY_RETENTION_RUNS` | `200` | Maximum completed runs retained in DETS (`0` disables count-based pruning). |
| `WALLY_RETENTION_DAYS` | Disabled | Maximum age in days (`>= 1`) before automatic pruning of completed runs. |
| `WALLY_STORE_PATH` | `tmp/wally-west.dets` | Queue DETS file path (`/app/tmp/wally-west.dets` in the container). |
| `WALLY_INTEGRATIONS_STORE_PATH` | `tmp/wally-integrations.dets` | Vault DETS file path for SCM connectors, the IAM provider, secrets, and outbound notifications. |
| `WALLY_RUNNERS_STORE_PATH` | `tmp/wally-runners.dets` | Dedicated DETS file path for fleet registrations, `runs_on` tags, and SHA-256 hashes of runner tokens. |
| `WALLY_TIERED_STORAGE_ENABLED` | `false` | Enables the optional Zero-SQL module (`logs/<run>/<job>.log.gz` with mode `0600`, fair per-pipeline retention, and a `.jsonl.gz` cold archive). See [Tiered Storage](#/docs/armazenamento-em-camadas-historico-e-escala). |
| `WALLY_TIERED_STORAGE_LOCKED` | `false` | When `true`, locks the storage mode set in the environment and rejects `PUT /api/v1/system/storage` with `409 STORAGE_MODE_LOCKED_BY_ENV`. |
| `WALLY_DEFAULT_PIPELINE_KEEP_RUNS` | `20` | Default fair retention per pipeline (`1..200`) when Tiered Storage is enabled and the pipeline does not set its own `keep_runs`. |
| `WALLY_TIERED_RECOMMEND_RUNS` | `500` | Cumulative run count at which the Scale Advisor recommends enabling Tiered Storage. |
| `WALLY_TIERED_RECOMMEND_PIPELINES` | `100` | Registered pipeline count at which the Scale Advisor recommends enabling Tiered Storage. |
| `WALLY_TIERED_RECOMMEND_DETS_MB` | `256` | Early warning threshold in MiB for `wally-west.dets` (`256` of `2048` MiB) that triggers a Tiered Storage recommendation. |
| `WALLY_ARTIFACT_DIR` | `<dets_dir>/artifacts` | Persistent directory for artifacts archived via `paths:` and served at `/api/v1/jobs/:id/artifacts*` (`/app/tmp/artifacts` in the container). |
| `WALLY_ARTIFACT_S3_ENDPOINT` | Empty | Optional S3/MinIO endpoint. Local disk remains the only backend unless you set the endpoint, bucket, and credentials. |
| `WALLY_ARTIFACT_S3_BUCKET` | Empty | Bucket for the S3 artifact backend. |
| `WALLY_ARTIFACT_S3_ACCESS_KEY` | Empty | Access key. Never logged. |
| `WALLY_ARTIFACT_S3_SECRET_KEY` | Empty | Secret key. Never logged. |
| `WALLY_ARTIFACT_S3_REGION` | `us-east-1` | Region used for SigV4 signing. |
| `WALLY_CACHE_DIR` | `<dets_dir>/cache` | Lockfile-based step cache with layout `<pipeline_id>/<sha256>/`. Do not use a shared `/tmp`. |
| `WALLY_CACHE_MAX_BYTES` | `2147483648` (`2 GiB`) | Global cache limit. The mtime-based LRU policy deletes the oldest directory across all pipelines. Each restore reads only its own `pipeline_id`. |
| `WALLY_SCM_OBJECT_DIR` | `<dets_dir>/scm-objects` | Checkout mirror. One network `git fetch` per `(run, provider, repo, revision)`; the next step clones the mirror with `--no-hardlinks`. |
| `WALLY_SALUS_ISSUER_URL` | Empty | Salus IAM issuer URL (e.g., `https://iam.example.internal/t/platform`) for `EdDSA` JWKS validation, PQC S2S tokens (`Ed25519+ML-DSA-65`), and `/api/v1/auth/*` login. |
| `WALLY_SALUS_AUDIENCE` | `wally-west-api` | Audience (`aud`) required when verifying bearer tokens that Salus IAM issues for Wally West. |
| `WALLY_SALUS_CONTROL_PLANE_AUDIENCE` | `sovereign-iam-api` | Salus IAM control plane audience used by the `/api/v1/auth/users*` administrative routes. |
| `WALLY_SALUS_CLIENT_ID` | Empty | Confidential S2S client ID for `/oauth2/introspect`, `client_credentials`, and `token-exchange`. |
| `WALLY_SALUS_CLIENT_SECRET` | Empty | Salus IAM S2S client secret (automatically removed from the environment of all step subprocesses). |
| `WALLY_SALUS_REQUIRED` | `false` | When `true`, enables strict `salus_iam_auth` mode and requires valid Salus IAM credentials even on the local network. |
| `WALLY_WEBHOOK_ALLOW_UNSIGNED` | `false` | Allows webhooks without a secret only when both `WALLY_BIND_HOST` and `remote_ip` are loopback addresses (`127.0.0.1` / `::1`). |
| `WALLY_<PROVIDER>_URL` | GitHub/Bitbucket defaults | Initial base URL for `GITLAB`, `GITHUB`, `AZUREDEVOPS`, or `BITBUCKET` unless overridden in the vault. |
| `WALLY_<PROVIDER>_TOKEN` | Empty | SCM token supplied via the environment for `GITLAB`, `GITHUB`, `AZUREDEVOPS`, or `BITBUCKET`. |
| `WALLY_GITLAB_STATUS_TOKEN` | Empty | Dedicated GitLab commit status token (`api`). Reporting stays disabled without it. |
| `WALLY_GITHUB_STATUS_TOKEN` | Empty | Optional dedicated GitHub commit status token (`statuses:write` / `repo:status`). |
| `WALLY_PUBLIC_URL` | `http://127.0.0.1:8390` | Base for the `target_url` sent with the commit status (`/#/jobs/<trigger_id>`). |
| `WALLY_<PROVIDER>_WEBHOOK_SECRET` | Empty | Webhook verification secret for the corresponding SCM provider. |
| `WALLY_WEBHOOK_SECRET` | Empty | Global webhook-secret fallback when the provider has no `WALLY_<PROVIDER>_WEBHOOK_SECRET`. |
| `WALLY_SALUS_TENANT_SLUG` | `default` | Salus tenant slug when the issuer URL does not include `/t/<slug>`. |
| `WALLY_SALUS_TENANT_ID` | Empty | Salus tenant identifier used by control-plane calls. |
| `WALLY_SECRET_<NAME>` | Empty | Injects the `<NAME>` secret into the step environment if the vault has no value with that name. |

Git instances on RFC1918 or internal DNS already pass the current anti-SSRF check. Loopback and IMDS stay blocked. The retired `WALLY_ALLOW_PRIVATE_SCM` variable is not read by the runtime; see the [roadmap](#/docs/roadmap-limites-e-features).

The official `docker-compose.yml` interpolates `WALLY_ARTIFACT_S3_*`, `WALLY_OCI_RUNTIME`, `WALLY_WORK_DIR`, `WALLY_HOST_WORK_DIR`, `WALLY_DOCKER_HOST`, `WALLY_MASTER_KEY_PREVIOUS`, and `WALLY_GITHUB_STATUS_TOKEN` directly from `.env`.

## Persistence, Hot-Backup `.tgz`, and DETS Snapshots

The `wally_west_data` volume mounts at `/app/tmp` with mode `0700` (`wally:wally`). It contains `wally-west.dets` (DAG queue and leases), `wally-integrations.dets` (AEAD vault and system overrides), and `wally-runners.dets` (fleet and token hashes). All three open fail-closed (probed via `GET /ready`) and enforce `0600` on every `open` and `sync`. The volume also contains `artifacts/` and, when Tiered Storage is enabled, `logs/` (`.log.gz`) and `archive/` (`.jsonl.gz`). Restarting or recreating the container with `docker compose down && docker compose up -d` preserves all definitions and credentials.

> [!NOTE]
> For a **zero-downtime atomic hot backup** bundling all three `DETS` tables, `audit.jsonl`, `templates.json`, `plugins.json` (without `webhook_secret`), `plugin-packages/*.tgz`, and a SHA-256 `manifest.json` (`0600`), run `./bin/wally backup` (`POST /api/v1/system/backup?download=true`). When you only need an isolated checkpoint of `wally-west.dets`, call `WallyWest.Queue.snapshot/1`:

```bash
# Full control-plane hot backup (all 3 DETS tables + audit.jsonl + templates.json + plugins.json + plugin-packages/*.tgz)
./bin/wally backup ./wally-backup-$(date -u +%Y%m%dT%H%M%SZ).tgz

# Queue-only snapshot of wally-west.dets
docker exec wally-west-standalone /app/bin/wally_west rpc \
  'WallyWest.Queue.snapshot("/app/tmp/backup-queue.dets")'
docker cp wally-west-standalone:/app/tmp/backup-queue.dets ./backup-queue.dets
chmod 600 ./backup-queue.dets
```

During a queue restore (`WallyWest.Queue.restore/1`), the engine validates the candidate file in read-only mode (`{:access, :read}`) and checks `schema_version` compatibility before replacing the active table. Full restore, upgrade/rollback, and zero-downtime `WALLY_MASTER_KEY` rotation procedures are covered in [Backup, restore, upgrade and credential rotation](#/docs/backup-restore-upgrade-e-rotacao).
