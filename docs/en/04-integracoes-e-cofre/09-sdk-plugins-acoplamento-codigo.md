---
title: "Layered Plugin SDK (Code-Level Coupling)"
slug: "sdk-plugins-acoplamento-codigo"
sidebar_position: 9
category: "integracoes-e-cofre"
order: 9
related_route: "#/plugins"
version: "0.9.0"
---

# Layered Plugin SDK (Code-Level Coupling)

Starting in `v0.9.0`, the **`#/plugins`** station runs a single unified **CI/CD-First · 100% Disabled on Day 0** extensibility model (`WallyWest.PluginHost`, `/api/v1/plugin-packages*`, the bundled catalog `/api/v1/plugin-packages/catalog*`, the `/api/v1/x/<id>/*` gateway, and `./bin/wally plugin-packages`). Using one `.tgz` package format and `wally-plugin.json` v1 manifest, platform teams ship both **Layer 1 (Frontend-Only · Zero External Daemon)** extensions and **Layer 2 (Frontend + External HTTP Backend)** extensions without rebuilding the BEAM release or relaxing the global `Content-Security-Policy` (`script-src 'self'`).

By **100% Disabled on Day 0** design, zero plugins ship active on a fresh installation: no extra tabs appear inside Pipelines or Runs, no extra cards appear on Home, and **no extra items enter the main left sidebar** (`pin_to_menu: false` by default). The `#/plugins` station organizes the entire lifecycle into **two tabs**: **`Catalog & Installed`** (installed packages plus the bundled CI/CD catalog, disabled by default) and **`Develop (SDK)`** (v1 manifest starter, CLI commands, JWKS URL, and a 50-entry webhook delivery inspector).

## Quick Extensibility Map (Which Feature Should I Use?)

To keep CLI namespaces and web surfaces distinct in `v0.9.0`, pick the domain that matches your workflow:

| What you want to do | Web Console Surface | CLI Command (`./bin/wally`) | Guide |
| :--- | :--- | :--- | :--- |
| **Start from a pipeline blueprint** (EKS, AKS, Node, Rust, Go, SecOps) or reuse **typed step actions** (`uses: name@1`) | `#/pipelines` or `#/pipelines/new` → **`Templates & Actions`** | `wally marketplace` / `wally plugins` *(alias `wally actions`)* | [Pipeline Marketplace and Typed Step Actions](#/docs/marketplace-e-step-actions) |
| **Enable zero-daemon CI/CD extensions** (SARIF/SBOM/Terraform Plan inspector, DORA, CI Costs) | `#/plugins` → **`Catalog & Installed`** | `wally plugin-packages catalog` / `install-bundled` / `enable` | **This guide (Layer 1)** |
| **Ship custom JS/CSS UI + an external HTTP microservice** with STS gateway & HMAC webhooks | `#/plugins` → **`Catalog & Installed`** → **`+ Install package`** | `wally plugin-packages install` / `enable` | **This guide (Layer 2)** |
| **Connect AI coding agents & IDEs** (Claude Code, Cursor, VS Code, Antigravity) under SoD governance | `#/mcp` (**Governance · Tools · Connect clients**) | `wally mcp` | [MCP Server for LLMs](#/docs/servidor-mcp-controle-llms) |

![#/plugins station showing the installed cost-explorer SDK package and lifecycle controls](/docs/img/en-plugins-sdk-instalados.png "#/plugins station: top KPI cards, catalog and installed packages, and Plugin SDK v1 lifecycle controls")

## Unified Two-Layer Architecture (Single `.tgz` Package Model)

Both layers use the exact same closed `.tgz` package format (`wally-plugin.json` v1) and explicit admin permission consent:

| Layer | What Runs | Isolation Boundary | When to Use |
| :--- | :--- | :--- | :--- |
| **Layer 1 (Frontend-Only · Zero External Daemon)** | Classic IIFE JavaScript + CSS loaded via `wally-plugin-sdk.js`, calling allowlisted `/api/v1/*` routes via `sdk.fetch()` (`ctx.fetch` / `ctx.api.fetch`) | `iframe` with `sandbox="allow-scripts"` (opaque `null` origin, `connect-src 'none'`) + dedicated `MessageChannel`; zero extra processes outside Wally | Inspecting build/SecOps artifacts (`runs:artifacts:read`), computing DORA Four Keys, and estimating CI costs directly from Wally APIs. Includes the **3 bundled plugins in `priv/bundled-plugins/*.tgz`**. |
| **Layer 2 (Frontend + External HTTP Backend)** | Layer 1 frontend + team-owned HTTP microservice (Rust, Go, Node, Python, or Elixir) running outside the BEAM VM | IP-pinned `/api/v1/x/<id>/*` gateway issuing 60 s Ed25519 JWTs (`PluginSts`), `wally_plg_` + OBO `X-Wally-On-Behalf-Of`, circuit breaker, and HMAC-SHA256 webhooks | Plugin-owned historical persistence, integration with internal enterprise APIs, and asynchronous `run_*` event processing (e.g., `examples/plugins/cost-explorer`). |

```mermaid
flowchart LR
  User["User in SPA"] --> HostUI["plugin-host.js (SPA)"]
  HostUI -->|"iframe sandbox allow-scripts"| Shell["shell.html + plugin JS (origin null)"]
  Shell -->|"MessageChannel v1"| HostUI
  HostUI -->|"User session + X-Wally-Plugin-Id"| Router["WallyWest.Router /api/v1/*"]
  HostUI -->|"/api/v1/x/id/*"| Gateway["PluginGateway"]
  subgraph Wally["Wally West (Elixir/OTP)"]
    Router
    Gateway
    Host["PluginHost (GenServer + ETS)"]
    Sts["PluginSts (Ed25519 + JWKS)"]
    Events["PluginEvents (GenServer)"]
  end
  Gateway --> Sts
  Gateway --> Host
  Gateway -->|"X-Wally-Plugin-Token (JWT 60s)"| Backend["Plugin Backend (Owning Team)"]
  Events -->|"HMAC Webhook X-Wally-Signature"| Backend
  Backend -->|"Bearer wally_plg_ + X-Wally-On-Behalf-Of"| Router
  Backend -.->|"Offline validation"| Jwks["GET /api/v1/x/.well-known/jwks.json"]
  Salus["Salus IAM / OIDC / LocalBearer"] -->|"User identity"| Router
```

### Layer 1: Extension Points, `sandbox="allow-scripts"`, and `MessageChannel`

Plugin frontends ship as classic IIFE scripts (no static `import`/`export`, no `type="module"`) calling `window.WallyPluginSDK.definePlugin({ id, extensions })`. The host renders `/plugin-host/<id>/<pkg_sha256>/shell.html` inside an `iframe` configured with `sandbox="allow-scripts"`, `referrerpolicy="no-referrer"`, `allow=""`, and a path-scoped CSP anchored to the concrete host origin (`sandbox allow-scripts; default-src 'none'; script-src <origin>/sdk/ <origin>/plugin-assets/<id>/<sha>/; style-src <origin>/sdk/ <origin>/plugin-assets/<id>/<sha>/; img-src <origin>/plugin-assets/<id>/<sha>/ data:; font-src <origin>/fonts/ <origin>/plugin-assets/<id>/<sha>/; connect-src 'none'; frame-ancestors 'self'`). When `WALLY_PUBLIC_ORIGIN` is unset, the router derives `<origin>` from the HTTP request (with strict `Host` validation) so browsers can load SDK and package assets inside the opaque `null` sandbox origin without ever relaxing `'unsafe-inline'`.

Because the iframe executes under an opaque `null` origin with `connect-src 'none'`, it cannot read `document.cookie`, access host `localStorage`, or issue direct `fetch` requests. At startup, the SDK sends a `ready` message carrying the `#n=...` fragment nonce; the host creates a `MessageChannel` and transfers `port2` in a single `init` message. Every subsequent call (`api.fetch`, `api.backend`, `identity.get`, `navigate`, `events.subscribe`, `ui.resize`, `ui.toast`) travels exclusively over that private port with strict JSON-only validation (depth `<= 8`, `<= 1 MiB`, blocking `__proto__`/`constructor`/`prototype`, and per-iframe rate quotas).

The four extension points supported in `v0.9.0`:

| Extension Point (`point`) | Console Location | Route / Hash | Payload in `ctx.data` | Required Manifest Permission |
| :--- | :--- | :--- | :--- | :--- |
| `page` | Opens via `#/plugins` → **`Open page`**; only enters the main sidebar when `pin_to_menu: true` (`false` by default) | `#/x/<id>/<path>` | `{ route: { path, query } }` | None |
| `pipeline.tab` | Extra tab on the pipeline detail view | `#/pipelines/<id>?tab=x-<id>-<extId>` | `{ pipeline }` (public metadata only; no `env`, `steps`, or secrets) | `pipelines:read` |
| `run.panel` | Panel on the run detail view (optional `when_status`) | `#/jobs/<run_id>` (or `#/runs/<run_id>`) | `{ run, jobs }` (`jobs[].log` only with `runs:logs:read`, pre-redacted) | `runs:read` |
| `home.card` | Home dashboard grid (`size`: `sm`, `md`, `lg`) | `#/inicio` | `{ summary }` (ACL-filtered user totals) | `pipelines:read` and `runs:read` |

All context delivered to a plugin is filtered through the signed-in user's ACL (`WallyWest.Acl.visible_pipelines/1`). If a user cannot read a pipeline, `pipeline.tab` is never mounted.

### Main Sidebar Protection (`pin_to_menu: false` by Default)

To prevent installed plugins from cluttering primary navigation, plugin pages (`"point": "page"`) always default to **`pin_to_menu: false`**:

- Even after enabling a plugin that declares `"point": "page"` (such as `finops-estimator` or `cost-explorer`), its view opens via `#/plugins` → **`Open page`** (`#/x/<id>/`) **without adding links to the main left sidebar**.
- A shortcut appears under **Plugins** in the main sidebar only when an administrator explicitly checks **`Pin shortcut to main sidebar`** in the enable modal (`"pin_to_menu": true` on `POST /api/v1/plugin-packages/:id/enable`) or passes `--pin-to-menu` on the CLI (`--no-pin-to-menu` unpins the shortcut while keeping the plugin enabled).

### Bundled Layer 1 CI/CD Catalog (`priv/bundled-plugins/*.tgz`)

The release ships **3 official Layer 1 CI/CD plugins** in `priv/bundled-plugins/*.tgz` (all 100% frontend-only inside `sandbox="allow-scripts"`, zero external daemon, and **`disabled` by default**):

| Package ID | Title | Extension Points | Permissions | CI/CD Problem Solved |
| :--- | :--- | :--- | :--- | :--- |
| `artifact-inspector` | *Artifact & Report Inspector* | `run.panel` | `runs:read`, `runs:artifacts:read` | Lists step artifacts for a run and renders structured summaries of **SARIF/Trivy** findings, **CycloneDX SBOMs**, **Terraform Plan JSON**, and JSON/text build manifests inline inside `#/jobs/<run_id>`. |
| `dora-delivery` | *DORA Delivery Metrics* | `pipeline.tab`, `home.card` | `pipelines:read`, `runs:read` | Computes the DORA Four Keys (*Deployment Frequency*, avg/P95 *Lead Time*, *Change Failure Rate*, and *MTTR*) directly from ACL-visible run history. |
| `finops-estimator` | *Runner Cost Estimator* | `page`, `pipeline.tab`, `run.panel`, `home.card` | `pipelines:read`, `runs:read` | Computes consumed CI minutes and estimated runner costs per pipeline, step, and run with selectable rate profiles and zero external database or daemon. |

On initial boot (when `plugins.json` does not exist yet and `WALLY_SEED_BUNDLED_PLUGINS` is not disabled), `WallyWest.PluginHost` pre-extracts all 3 packages in `disabled` state. If any bundled package is uninstalled (or `WALLY_SEED_BUNDLED_PLUGINS=0`), it remains listed under **Bundled CI/CD Catalog** on the `Catalog & Installed` tab (`GET /api/v1/plugin-packages/catalog`) and can be installed in 1 click (`POST /api/v1/plugin-packages/catalog/:id/install`) or via CLI:

```bash
# List the 3 bundled CI/CD plugins and their current state (not_installed | disabled | enabled)
./bin/wally plugin-packages catalog

# Reinstall a bundled plugin from priv/bundled-plugins/*.tgz (remains disabled until enabled)
./bin/wally plugin-packages install-bundled artifact-inspector

# Enable the inline artifact inspector on run detail views (zero external daemon)
./bin/wally plugin-packages enable artifact-inspector \
  --grant runs:read,runs:artifacts:read

# Enable the FinOps estimator while keeping the main sidebar clean (default)
./bin/wally plugin-packages enable finops-estimator \
  --grant pipelines:read,runs:read \
  --no-pin-to-menu
```

## `wally-plugin.json` v1 Manifest and 8-Permission Enum

`wally-plugin.json` lives at the root of the `.tgz` archive in UTF-8 plain JSON (no comments), `<= 64 KiB`, validated against `priv/schemas/wally-plugin.v1.schema.json`. Unknown keys are rejected (`additionalProperties: false`).

Packages are **closed**: every file besides the manifest must appear in `frontend.entry` or `frontend.assets[]` with its exact SHA-256 digest. Allowed file extensions are `.js`, `.css`, `.json`, `.svg`, `.png`, `.jpg`, `.webp`, `.woff2`, and `.txt`. `.html`, `.mjs`, `.wasm`, dotfiles, symlinks, and hardlinks are rejected during three-phase extraction (`WallyWest.PluginPackageExtract` using bounded `:zlib.safeInflate/2`).

### Closed Enum of 8 Permissions (`permissions`)

| Permission | Internal Mapping | Scope and Rules |
| :--- | :--- | :--- |
| `pipelines:read` | `:read` | Read metadata for ACL-visible pipelines (excludes `env` and secrets). |
| `runs:read` | `:read` | Read runs and jobs for visible pipelines (excludes log bodies and artifacts). |
| `runs:logs:read` | `:read` | Read pre-redacted (`[redacted]`) logs; also requires `runs:read`. Denied with `403 obo_required` under `plugin_key` without OBO. |
| `runs:artifacts:read` | `:read` | List and read job artifacts (`GET /api/v1/jobs/:id/artifacts` and `GET /api/v1/jobs/:id/artifacts/:filename`) via `sdk.fetch()` in Layer 1 or `wally_plg_` in Layer 2 (requiring a valid `X-Wally-On-Behalf-Of` header under `plugin_key`, returning `403 obo_required` otherwise). |
| `runs:trigger` | `:runs_operate` | Only run-operation privilege. Requires valid OBO from plugin backends (`403 obo_required` without OBO), preserves human `triggered_by`, and enforces Segregation of Duties (`forbid_trigger_author`). |
| `runners:read` | `:read` | Read runner fleet status (excludes `wally_rnr_*` tokens). |
| `events:read` | `:read` | Subscribe to `run_created`, `run_started`, `run_finished`, `approval_pending`, and `pipeline_updated` events (SSE in frontend or HMAC webhook in backend). |
| `plugin:storage` | Isolated Plugin KV (`WallyWest.PluginStorage`) | Per-plugin `{plugin_id, key}` Key-Value storage (`<= 1 MiB` per key, `<= 32 MiB` quota per plugin, optimistic CAS via `etag` / `If-Match` / `If-None-Match: *` -> `412`) available to Layer 1 and Layer 2 (`Bearer wally_plg_*`) across `:dets` (`0600`) and `:postgres` (`wally_plugin_kv`), purged automatically on `uninstall`. |

Any permission mapping to `:vault_manage`, `:iam_admin`, `:pipelines_write`, or `:token_api` is absent from the enum and fails with `422 permission_unknown`.

### OCI Artifact Pull, Ed25519 Package Signing, and `wally:plugins:install` (`v1.2.0`)

Starting in `v1.2.0` (`Issue #11`), alongside offline `.tgz` uploads, `WallyWest.PluginHost` and `WallyWest.PluginOci` support direct pulls from OCI Distribution Spec v2 registries (`GHCR`, `Harbor`, `Docker Hub`), pre-extraction Ed25519 cryptographic signature verification, and dedicated installation RBAC:

1. **Immutable OCI Digest Pinning (`oci://...@sha256:<64-hex>`)**:
   - Accepts `oci://<registry>/<repository>@sha256:<64-hex>` or `oci://<registry>/<repository>:<tag>@sha256:<64-hex>` (`.tgz` layer blob capped at `16 MiB`).
   - Any reference missing `@sha256:<64-hex>` fails closed with `422 unpinned_oci_digest`.
   - The anti-SSRF validator blocks `169.254.169.254` / cloud IMDS unconditionally, enforces `https://` on public registries, and permits loopback or RFC 1918 private registries only when listed in `WALLY_PLUGIN_OCI_ALLOW_PRIVATE_REGISTRIES` (handling `WWW-Authenticate: Bearer` token challenges and optional `WALLY_PLUGIN_OCI_AUTH` credentials).
2. **Fail-Closed Ed25519 Signature Verification (`WALLY_PLUGIN_TRUSTED_PUBKEYS`)**:
   - Configure 32-byte Ed25519 trust roots in CSV format (`WALLY_PLUGIN_TRUSTED_PUBKEYS="secops-2026:<base64_or_hex>,backup-2026:<base64_or_hex>"`).
   - Whenever `WALLY_PLUGIN_TRUSTED_PUBKEYS` is non-empty (or `WALLY_PLUGIN_REQUIRE_SIGNATURE=true`), Wally verifies the 64-byte Ed25519 signature (`X-Wally-Package-Signature` or OCI annotation `org.wallywest.plugin.signature.ed25519` + `org.wallywest.plugin.key_id`) against `"wally-plugin-pkg-v1:" <> sha256_hex` (or raw `.tgz` bytes) **before inflating or extracting a single byte of the tarball**, persisting `signature_verified` and `signer_key_id` in plugin metadata.
3. **Dedicated `wally:plugins:install` RBAC Scope**:
   - Delegates plugin package installation and upgrades to platform engineers or release pipelines (`wally:plugins:install` in Salus IAM or OIDC) without granting global `:iam_admin` or secret-vault privileges.
4. **Quota-Bounded `plugin:storage` CAS KV**:
   - Keys match `^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$`, UTF-8/JSON values enforce `<= 1 MiB` (`413 storage_value_too_large`), and total usage per `plugin_id` enforces `<= 32 MiB` (`413 plugin_storage_quota_exceeded`), supporting `If-Match` and `If-None-Match: *` (`412 etag_mismatch`) with multi-pod atomic transactions in PostgreSQL (`wally_plugin_kv`).

### Package and Runtime Limits

| Limit | Value | Error Code |
| :--- | :--- | :--- |
| `.tgz` package size | `5 MiB` | `413 package_too_large` |
| Unpacked size | `20 MiB` | `413 package_unpacked_too_large` |
| File count | `200` (single file `<= 5 MiB`, `entry <= 2 MiB`) | `413 too_many_files` / `file_too_large` |
| Installed plugins per instance | `50` (retains current + 1 previous version) | `409 plugin_limit_reached` |
| `/api/v1/x/<id>/*` gateway payload | Request `<= 1 MiB` (`413`), Response `<= 4 MiB` (`502`), `64` concurrent requests per plugin | `gateway_request_too_large` / `gateway_response_too_large` / `rate_limited` |

## SDK Security Model

### 1. Internal STS (`Ed25519`) and Offline JWKS

On the gateway-to-backend hop (`/api/v1/x/<id>/*`), Wally strips the caller's `Authorization` and `Cookie` headers completely and attaches `X-Wally-Plugin-Token`: an `EdDSA` (`Ed25519`, `typ: "wally-plugin+jwt"`) JWS valid for `60 s` carrying an exact claim set (`iss: "wally-west"`, `aud: "plugin:<id>"`, opaque `sub` without email, `act`, `perms` = `granted ∩ effective(user)`, `iat`, `nbf`, `exp`, `jti`).

Plugin backends verify tokens offline against `GET /api/v1/x/.well-known/jwks.json` (`Cache-Control: public, max-age=300`, up to `3` published keys). Keys rotate automatically every `30` days (`WALLY_PLUGIN_STS_ROTATE_DAYS`) or manually via `POST /api/v1/plugin-sts/rotate` (pass `{"revoke_previous": true}` for emergency revocation).

### 2. `wally_plg_` API Key and OBO Delegation (`X-Wally-On-Behalf-Of`)

When a plugin with a `backend` is enabled for the first time, Wally issues **once** an opaque `wally_plg_<prefix8>_<secret>` API key (stored only as a salted SHA-256 hash) and a 32-byte random `webhook_secret`. Inside the live `plugins.json` (`0600`) state file, both `webhook_secret` and `webhook_secret_prev` are encrypted at rest with **`AES-256-GCM`** (`{"$enc":"aes_256_gcm_v1",...}` envelopes bound to AAD `wally:plugin_webhook_secret:<id>` using a key derived via HKDF-SHA256 from `WALLY_MASTER_KEY`), auto-migrating legacy plaintext records on startup, failing closed (`disabled` + `needs_credentials_rotate: true`) on decryption errors, and re-encrypting atomically during `POST /api/v1/system/vault/rekey` (`plugin_secrets_reencrypted`). Hot-backup `.tgz` bundles strip both secrets by design (and setting `WALLY_BACKUP_PLUGIN_PACKAGES=false` optionally omits `plugin-packages/*.tgz` while keeping `plugins.json`).

- **IdP isolation**: tokens prefixed with `wally_plg_` are handled exclusively by the `plugin_key` branch in the router and are never forwarded to Salus or OIDC introspection.
- **Service mode (without OBO)**: `Authorization: Bearer wally_plg_...` without `X-Wally-On-Behalf-Of` allows metadata reads only within the `pipeline_scope` granted at `enable`. `runs:trigger`, `runs:logs:read`, and `runs:artifacts:read` return `403 obo_required`.
- **OBO mode (with `X-Wally-On-Behalf-Of: <received JWT>`)**: Wally verifies the `jti` against its active ETS delegation table and evaluates the original user's real ACL and RBAC permissions. Triggered runs record `triggered_by` as the human identity plus `via_plugin: "<id>"`, preserving Segregation of Duties (`forbid_trigger_author`). Disabling or uninstalling the plugin purges all active delegations immediately.

### 3. Anti-SSRF, `backend_ack` for LAN, and `WALLY_PLUGIN_BACKEND_ALLOW`

Gateway traffic, health checks (`/healthz`), and webhook deliveries all share the single IP-pinned client `WallyWest.PluginHttp`.

- Public destinations require `https://` (`422 https_required`).
- Private RFC 1918 / ULA destinations require `WALLY_PLUGIN_ALLOW_PRIVATE_BACKENDS=true` (default) **and** an explicit `backend_ack` (`host:port:ip`) at `enable`, recorded in `audit.jsonl`. If an upgrade changes the backend origin or resolved IPs, the plugin transitions to `disabled` and requires re-consent (`reconsent_reasons`).
- Loopback (`127.0.0.1`/`::1`) is accepted only in local development when `WALLY_PLUGIN_ALLOW_LOOPBACK=1`.
- Metadata, CGNAT, and link-local ranges (`169.254.0.0/16`, `100.64.0.0/10`, `fd00:ec2::/32`, `0.0.0.0/8`), self-loop targets, and infrastructure ports (`22`, `2375/2376`, `5432`, `6333/6334`, `6379`, `8006`, `8460..8463`, and others) are unconditionally blocked.
- When `WALLY_PLUGIN_BACKEND_ALLOW` is set (`cidr[:port]|host[:port]`), it acts as a mandatory allowlist.

### 4. `trusted` Mode Disabled by Default (`WALLY_PLUGIN_ALLOW_TRUSTED`)

`sandboxed` is the default and enforced mode. Without `WALLY_PLUGIN_ALLOW_TRUSTED=1`, any `enable` request setting `grant_trusted: true` fails with `403 trusted_disabled_by_operator`. Even when operator-enabled, it requires typing `confirm_id` equal to the plugin `id` and sending `consent_text_sha256` acknowledging full DOM and `sessionStorage` access inside the SPA.

### 5. HMAC Webhooks (`X-Wally-Signature`)

Subscribed `events[]` (`run_created`, `run_started`, `run_finished`, `approval_pending`, `pipeline_updated`) are posted to `POST <backend.url><events_path>` with `X-Wally-Event`, `X-Wally-Delivery`, and `X-Wally-Signature: t=<unix>,v1=<hex>`, where `v1 = HMAC-SHA256(webhook_secret, "<t>.<raw body>")`. During the 24-hour overlap after `wally plugin-packages rotate-webhook`, the header carries two `v1` signatures. Receivers should compare in constant time, reject `|now - t| > 300 s`, and deduplicate `X-Wally-Delivery`.

## Salus IAM Integration

In `v0.9.0`, responsibilities between Wally West and Salus IAM remain strictly separated:

- **Salus IAM as User IdP**: authenticates humans (Phantom Cookie `wally_salus_sid`, TOTP MFA, `Ed25519` JWKS) and S2S clients (`Ed25519+ML-DSA-65`), issuing RBAC roles (`wally:admin`, `wally:runs:operate`, `wally:read`) enforced by Wally.
- **Wally West as Internal STS for the Gateway-to-Plugin Hop**: signs 60 s `EdDSA` tokens locally in `< 1 ms` with zero extra RTT to the IdP and works identically **Without Salus** (`LocalBearer` or `GenericOidc`), recording `act.method` (`salus_session`, `salus_bearer`, `oidc_bearer`, `admin_token`, or `local_network`).
- **Salus `v1.2.0` Hardening (P0-1 / P0-2 and HTTP LAN risk policy)**: Salus IAM `v1.2.0` ships full client lifecycle management (`PATCH/DELETE /api/v1/tenants/{id}/apps/{client_id}` and `:rotate-secret` with immediate invalidation, plus `allowed_audiences` and `access_token_ttl_seconds` with WORM audit) and `allowed_audiences` enforcement (`400 invalid_target`) on `client_credentials` and `token-exchange`, preventing a plugin client from minting `aud=wally-west-api`. When Salus IAM `v1.2.0` runs over plain HTTP inside an isolated private LAN (`tls_pqc_negotiated = false`), set `require_pqc_tls_signal = false` in `defense.risk_policies` for the tenant in Salus PostgreSQL so human console sign-in uses `Tier0Nonce` cleanly until `X25519MLKEM768` TLS is enabled.

## End-to-End Tutorial: Real `examples/plugins/cost-explorer/` Plugin

The repository ships a complete reference plugin (**`cost-explorer`**, Layer 1 IIFE + Layer 2 Rust/Axum on port `8710`) under `examples/plugins/cost-explorer/`.

### 1. Package the `.tgz` and Capture the SHA-256 Digest (Local Dev or LAN/Production)

`package.sh` updates the SHA-256 digests for `frontend/index.js` and `frontend/styles.css` in `wally-plugin.json`, checks for forbidden files, and produces a deterministic tarball. For **production or RFC 1918 LAN** deployments (keeping `WALLY_PLUGIN_ALLOW_LOOPBACK=false` on Wally and leaving the tracked `wally-plugin.json` untouched in Git), pass `--backend-url`:

```bash
cd examples/plugins/cost-explorer
chmod +x package.sh

# Option A — Local development (uses http://127.0.0.1:8710 from the manifest):
./package.sh

# Option B — Production / RFC 1918 LAN (keeps WALLY_PLUGIN_ALLOW_LOOPBACK=false on Wally):
./package.sh --backend-url http://10.0.10.25:8710 /tmp/cost-explorer-pkg

PKG_SHA256="$(awk '{print $1}' /tmp/cost-explorer-pkg/cost-explorer-1.0.0.tgz.sha256)"
echo "PKG_SHA256=${PKG_SHA256}"
```

### 2. Start the Plugin Backend (`:8710` via Docker Compose or Native `systemd`)

Using Docker Compose:

```bash
export WALLY_URL="http://127.0.0.1:8390"
export COST_PER_MINUTE="0.008"
export PORT="8710"

docker compose up -d --build
curl -fsS http://127.0.0.1:8710/healthz
# {"status":"ok"}
```

Or on Linux / LXC production hosts via a lightweight `systemd` unit (`~4 MiB` RSS, zero Docker requirement for the plugin):

```ini
# /etc/systemd/system/wally-plugin-cost-explorer.service
[Unit]
Description=Wally West Plugin SDK — Cost Explorer Backend (Rust/Axum)
After=network.target wally-west.service

[Service]
Type=simple
EnvironmentFile=/etc/wally-west/cost-explorer.env
ExecStart=/opt/wally-plugins/cost-explorer/cost-explorer-backend
Restart=on-failure
RestartSec=3
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
```

> [!NOTE]
> Because the sample manifest targets `http://127.0.0.1:8710`, run Wally West with `WALLY_PLUGIN_ALLOW_LOOPBACK=1` locally. In production or LAN deployments, host the backend on a private RFC 1918 IP (or public HTTPS) outside Wally's denied infrastructure ports.

### 3. Install the Package with a Pinned SHA-256 (`wally plugin-packages install`)

The CLI requires `:iam_admin` (`WALLY_ADMIN_TOKEN` or `wally:admin`/`iam:admin`) and never auto-computes `--sha256`:

```bash
cd /path/to/wally-west
./bin/wally plugin-packages install \
  examples/plugins/cost-explorer/cost-explorer-1.0.0.tgz \
  --sha256 "${PKG_SHA256}"
```

### 4. Enable with `--grant`, `--pipeline-scope`, `--backend-ack`, and `--pin-to-menu`

```bash
./bin/wally plugin-packages enable cost-explorer \
  --grant pipelines:read,runs:read,events:read \
  --pipeline-scope all \
  --backend-ack 127.0.0.1:8710:127.0.0.1 \
  --no-pin-to-menu
```

> [!TIP]
> Omitting `--pin-to-menu` (or passing `--no-pin-to-menu`) keeps the main left sidebar clean (`pin_to_menu: false`), opening the page via `#/plugins` → **`Open page`** (`#/x/cost-explorer/`). Pass `--pin-to-menu` when you explicitly want a **Costs** shortcut in the main sidebar.

The response prints `credentials.api_key` (`wally_plg_...`) and `credentials.webhook_secret` **once**. Export both as `WALLY_PLUGIN_KEY` and `WEBHOOK_SECRET` in the `cost-explorer` backend and restart it:

```bash
cd examples/plugins/cost-explorer
export WALLY_PLUGIN_KEY="wally_plg_..."
export WEBHOOK_SECRET="..."
docker compose up -d
```

### 5. Operating via the Web Console (`#/plugins`) — End-to-End Usability Flow

Alongside `./bin/wally plugin-packages`, platform administrators holding `:iam_admin` can run the full lifecycle directly in the browser:

> [!IMPORTANT]
> **Authentication prerequisite (fail-closed `:iam_admin`)**: unauthenticated `local_network` requests (loopback/LAN without `WALLY_ADMIN_TOKEN` and without Salus/OIDC) receive `403 FORBIDDEN` on all `/api/v1/plugin-packages*` mutations by design. Configure `WALLY_ADMIN_TOKEN` (signing in through the console Login Gate or passing `WALLY_TOKEN` / `.env` in CLI) or sign in with `wally:admin`/`iam:admin` via Salus/OIDC before installing or enabling packages.

1. **Install from the bundled catalog or upload a custom `.tgz`**: open `#/plugins` (**`Catalog & Installed`** tab), click **`Install from catalog`** on any entry under *Bundled CI/CD Catalog* (`POST /api/v1/plugin-packages/catalog/:id/install`), or click **`+ Install package`** in the top-right header to upload a custom `.tgz` (`<= 5 MiB`) with its out-of-band `X-Wally-Package-Sha256` digest. The package lands in `disabled` / `installed` state without executing code or altering navigation.
2. **Review consent and sidebar protection (`Enable`)**: click **`Enable`** on the plugin card. The consent modal automatically pre-fills the manifest target (`backend.url`), `Host`, `Port`, and `Resolved IPs` (for Layer 2 backend plugins), lets you select granted `permissions`, leaves `Pin shortcut to main sidebar` unchecked by default (`pin_to_menu: false`), configures `pipeline_scope`, and acknowledges the privacy notice (including read-only access to redacted logs or step artifacts when `runs:logs:read` or `runs:artifacts:read` are granted):

![Plugin SDK consent modal pre-filled with resolved backend_ack and pipeline scope](/docs/img/en-plugins-sdk-consentimento.png "Enable plugin modal: permission selection, pre-filled Host/Port/Resolved IPs backend_ack, pipeline scope, and privacy notice")

3. **Copy one-time credentials**: for Layer 2 backend plugins, the first enable opens the **Plugin credentials** modal displaying the `API Key` (`wally_plg_...`) and `Webhook Secret` **once** with quick-copy buttons. Export them as `WALLY_PLUGIN_KEY` and `WEBHOOK_SECRET` in your plugin service.
4. **Use all 4 live extension points (`home.card`, `page`, `pipeline.tab`, and `run.panel`)**:
   - On the **Home** screen (`#/inicio`), the compact **`home.card`** displays total estimated spend, recent runs, clickable Top pipelines, and an `Open Explorer →` CTA:

![Cost Explorer home.card extension rendered on the #/inicio Home dashboard](/docs/img/en-plugins-sdk-home-card.png "home.card extension mounted on #/inicio inside a sandboxed iframe respecting height caps and the active theme")

   - From `#/plugins` → **`Open page`** (or in the main sidebar under **Plugins** if you checked `pin_to_menu: true`), open **`#/x/cost-explorer/`** to render the sandboxed `iframe` `page` powered by `/api/v1/x/cost-explorer/*`:

![Extension page #/x/cost-explorer/ rendered inside a sandboxed iframe with live run costs](/docs/img/en-plugins-sdk-cost-explorer.png "Extension page #/x/cost-explorer/ executing inside iframe sandbox=allow-scripts with live KPIs and SVG bar chart")

   - Open any ACL-visible pipeline and switch to the **Costs** tab (`pipeline.tab`, `#/pipelines/<id>?tab=x-cost-explorer-pipeline-costs`):

![Cost Explorer pipeline.tab extension embedded inside a pipeline detail page](/docs/img/en-plugins-sdk-pipeline-tab.png "pipeline.tab extension mounted on payments-api showing per-run execution costs")

   - Open any run under `#/jobs/<run_id>` (or `#/runs/<run_id>`) to inspect the **`run.panel`** breakdown showing run spend and proportional cost per step:

![Cost Explorer run.panel extension showing per-step cost breakdown inside #/jobs/<run_id>](/docs/img/en-plugins-sdk-run-panel.png "run.panel extension embedded in the run detail view with FinOps KPIs and proportional per-step cost table")

5. **Inspect webhooks, rotate credentials, and disable/uninstall**:
   - On the **`Develop (SDK)`** tab, select a backend plugin under **Recent webhook deliveries** and click **Load** to inspect the latest `50` deliveries (`status`, `attempts`, and `last_error`).
   - On the **`Catalog & Installed`** tab, click **`Rotate key`** (immediately revokes the previous `wally_plg_` key), **`Rotate webhook`** (24-hour dual-signature `v1` overlap; also available while disabled after a backup restore), **`Disable`** (purges OBO delegations immediately), or **`Uninstall`**.

### 6. Rotate Credentials, Disable, and Uninstall via CLI

```bash
# Rotate API key (immediately invalidates the old key) or webhook_secret (24h overlap)
./bin/wally plugin-packages rotate-key cost-explorer
./bin/wally plugin-packages rotate-webhook cost-explorer

# Disable (purges OBO delegations and blocks gateway/assets) and remove completely
./bin/wally plugin-packages disable cost-explorer
./bin/wally plugin-packages uninstall cost-explorer
```

## Practical Usability & Troubleshooting Guide

| Symptom / Message | Root Cause | Resolution |
| :--- | :--- | :--- |
| `403 FORBIDDEN` on install, enable, or deliveries | Unauthenticated `local_network` call (`:iam_admin` is fail-closed without credentials). | Configure `WALLY_ADMIN_TOKEN` (sign in via Login Gate or set `WALLY_TOKEN`) or authenticate with `wally:admin` / `iam:admin` through Salus/OIDC. |
| `backend_url_blocked` warning inside the **Enable** modal (empty IPs) | Manifest targets `127.0.0.1` / `localhost` without `WALLY_PLUGIN_ALLOW_LOOPBACK=1` or uses a denied infra port. | For local dev, start Wally with `WALLY_PLUGIN_ALLOW_LOOPBACK=1`. In production, use an RFC 1918 private IP (with `backend_ack`) or public `https://` outside denied ports. |
| `422 package_sha256_mismatch` during upload | Pasted SHA-256 digest does not match the uploaded `.tgz` bytes. | Recompute via `sha256sum <package>.tgz` (or read `<package>.tgz.sha256` from `package.sh`) and submit the exact 64 hex chars. |
| Alert *"Rotate webhook_secret before re-enabling"* | Plugin state was restored from a hot-backup `.tgz`, which intentionally omits `webhook_secret`. | Click **`Rotate webhook`** on the plugin card (or run `./bin/wally plugin-packages rotate-webhook <id>`), update `WEBHOOK_SECRET` in the backend, then click **Enable**. |
| Alert *"Requires re-consent after upgrade"* | A newer package version requested additional permissions/events or changed backend origin/IPs (`reconsent_reasons`). | Click **`Enable`**, review the updated consent fields, and confirm again. |
| `cost-explorer` shows demo data instead of live runs | Backend has not received `run_finished` webhooks yet (or `WEBHOOK_SECRET`/`WALLY_PLUGIN_KEY` were not updated after `enable`). | Export the newly issued `WALLY_PLUGIN_KEY` and `WEBHOOK_SECRET`, restart the backend, trigger a run, and verify `status: "delivered"` on the **Develop** tab. |
| `403 BOT_ATTESTATION_REQUIRED` when signing in to Wally backed by Salus `v1.2.0` over plain HTTP LAN | Salus `v1.2.0` defaults to `require_pqc_tls_signal = true` (`+35` risk score without PQC TLS, elevating sign-in to `Tier1OfflineAttest`). | While Salus runs over plain HTTP inside a private LAN, set `require_pqc_tls_signal = false` in `defense.risk_policies` for the tenant in Salus PostgreSQL (and re-enable `true` once PQC TLS is configured). |
