# Security Policy

## Supported Versions

Security patches are published on the active `0.9.x` release line. Earlier `0.x` versions do not receive backported fixes.

| Version | Supported |
| :--- | :---: |
| `0.9.x` | ✅ |
| `< 0.9.0` | ❌ |

## Reporting a Vulnerability

**Do not report exploitable security vulnerabilities through public GitHub issues, discussions, or pull requests.**

Report vulnerabilities privately through **GitHub Security Advisories**:

- `https://github.com/eriktonon/wally-west/security/advisories/new`

Please include in your report:

1. Affected Wally West version (`GET /health` `"version"`), topology (`WALLY_ROLE=all | controller | runner`), and active IAM adapter (`LocalBearer`, `GenericOidc`, or `Salus`).
2. Step execution backend involved (`exec` POSIX helper vs. `oci` Podman/Docker container) along with the minimal `.wally.json` or `/api/v1/*` request needed to reproduce.
3. Concrete security impact (privilege escalation, secret exfiltration, SSRF, cross-pipeline ACL bypass, or resource exhaustion).

We target initial acknowledgment within **48 hours**, severity triage within **5 business days**, and coordinated patch publication within **14 to 30 days** with reporter credit unless anonymity is requested.

## Security Architecture & Defense-in-Depth (`v0.9.0`)

Wally West executes build scripts by design. Operators should match the step execution backend (`exec` vs. `oci`) and IAM enforcement mode to the trust boundary of their pipeline authors.

### 1. AEAD Cryptographic Vault (`AES-256-GCM` + `HKDF-SHA256` + `AAD`)

In `MIX_ENV=prod`, `all` and `controller` nodes abort boot if `WALLY_MASTER_KEY` is unset or shorter than `16` bytes (`32` random bytes via `openssl rand -hex 32` recommended). Stateless `WALLY_ROLE=runner` workers hold no vault and never require `WALLY_MASTER_KEY`.

`WallyWest.Integrations` derives a 256-bit key via `HKDF-SHA256` and encrypts each record in `wally-integrations.dets` (`0600`, backed by a `:private` `ETS` table) with a unique 96-bit IV, a 128-bit GCM authentication tag, and contextual `AAD` binding the ciphertext to its exact resource type and `pipelines`/`branches` scope. Moving ciphertext across DETS entries invalidates the GCM tag on decryption.

All secret endpoints enforce a write-only HTTP contract that returns only an 8-hex-char `sha256_prefix`, and `GenServer.call` messages to `WallyWest.Integrations` pass `:system_env` sentinel atoms rather than raw `System.get_env/0` maps so host environment variables never leak into OTP crash reports. Modifying an SCM `base_url` or IAM `issuer_url` when credentials are already stored triggers `422 TOKEN_REQUIRED_ON_URL_CHANGE` (`rekey_guard`) unless rotated credentials are provided in the same request. Master key rotation runs without downtime by supplying the new key in `WALLY_MASTER_KEY`, the retiring key in `WALLY_MASTER_KEY_PREVIOUS`, and calling `POST /api/v1/system/vault/rekey` (which validates decryption fail-closed with `422 REKEY_DECRYPT_FAILED` before batch-updating `wally-integrations.dets`).

### 2. Step Privilege Drop (`wally_step_helper`, `CapBnd=0xe1`) & OCI Containers

| Execution Backend | Isolation Boundary | Recommended Workload |
| :--- | :--- | :--- |
| **POSIX `exec`** (`image` omitted) | BEAM runs as `wally` (`uid 1000`); `/usr/local/bin/wally-step-helper` (`04750`, `root:wally`, `CapBnd=0xe1` = `CAP_CHOWN \| CAP_KILL \| CAP_SETGID \| CAP_SETUID`) drops supplementary groups, irreversibly switches `ruid/euid/suid` to `wally-step` (`uid 1001`), sets `PR_SET_NO_NEW_PRIVS=1`, scrubs environment variables to a 10-key host allowlist, grants `0600` file/SSH secrets under `0700` dirs without a `0644` window, and kills `/proc`-verified `uid 1001` `PGID` trees. | Trusted internal pipeline authors (shares the runner Linux kernel and network stack). |
| **OCI `image:`** (`Podman` / `Docker` / `oci-dind`) | Ephemeral container started with `--network=none` by default, `--cap-drop=ALL`, `--security-opt=no-new-privileges`, and `--pids-limit=128`, mounting only `/workspace` (from `WALLY_WORK_DIR`, isolated from `0700` `/app/tmp` DETS), `/wally-artifacts`, and `/wally-secrets:ro`. Sidecar `services:` run on `--internal` bridges (`wally-svc-*`). Fails closed with `IMAGE_RUNTIME_UNAVAILABLE` if no runtime is installed. | Multi-team builds, strict filesystem isolation, and locked-down network egress. |

### 3. Anti-Symlink Traversal (`File.lstat/1`)

Every filesystem operation that touches user-controlled paths validates each directory segment and final file via `File.lstat/1` (and `O_NOFOLLOW` / `AT_SYMLINK_NOFOLLOW` in C11), rejecting `:symlink`, FIFOs, device nodes, and `..` traversal across:

- `$WALLY_ARTIFACTS` collection (`paths:`), remote runner `64 KiB` chunked uploads, and `GET /api/v1/jobs/:id/artifacts/:filename` downloads (with mandatory `<key>.sha256` sidecar verification on S3 fallback).
- Branch-scoped lockfile dependency caches (`WallyWest.Cache`, read-only during `merge_request` runs).
- Tiered `.log.gz` files, `.jsonl.gz` cold archives, and `#/docs` Markdown/image assets.

### 4. Bounded GZIP Decompression (`:zlib.safeInflate/2`) & Parser Quotas

`WallyWest.LogStore` and `WallyWest.ColdArchive` reject compressed GZIP files larger than `16 MiB` and decompress chunks incrementally with `:zlib.safeInflate/2` under a hard `128 MiB` uncompressed ceiling to defeat zip-bomb amplification. HTTP JSON bodies are capped at `1 MiB` (`1_048_576` bytes). JUnit XML report ingestion rejects `DOCTYPE`/DTD declarations and UTF-16 BOM headers before parsing inside an isolated process constrained by `max_heap_size: 4_000_000` words.

### 5. Authenticated `:443`/SNI Egress Proxy & Anti-SSRF

OCI steps declaring `network: "egress"` attach to an `--internal` bridge and route outbound connections exclusively through `WallyWest.EgressProxy`. The proxy binds only to the internal bridge gateway IP, restricts HTTP `CONNECT` tunnels to `:443` destinations matching `WALLY_EGRESS_ALLOWLIST` (blocking internal ports `8460..8463`, loopback, private bogons, and cloud IMDS `169.254.0.0/16`), verifies the TLS `ClientHello` SNI hostname before forwarding traffic, and enforces per-step connection and byte quotas. Control-plane URLs for SCM connectors, OIDC discovery/JWKS, S3 storage, and notification webhooks enforce matching `422 SSRF_BLOCKED_HOST` validation.

### 6. Typed Step Actions (`WALLY_INPUT_*`) & Governed 14-Tool MCP Server

Typed Step Actions (`WallyWest.Plugins`, `kind: "plugin"`) eliminate shell command-injection vectors associated with raw template string replacement by rejecting `${{` anywhere inside `commands` or nested template references (`422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN`). Every `with` argument is validated against a strict input schema (`string` with anchored PCRE `pattern` under `match_limit: 10_000` and a `4096`-byte UTF-8 ceiling, `choice` enum, `boolean`, `integer`, or `number`) before canonical values are bound exclusively into the step process `env` vector as `WALLY_INPUT_<UPPER_KEY>`. While `/usr/local/bin/wally-step-helper` (C11), `WallyWest.Sandbox`, and remote `WALLY_ROLE=runner` job bundles pass `WALLY_INPUT_*` to the step runtime, user-authored `WALLY_*` keys in `pipeline.env`, `step.env`, `trigger.env`, or vault secrets remain blocked (`422 INVALID_ENV` / `RESERVED_SECRET_NAME`) to prevent input spoofing.

The embedded Model Context Protocol server (`WallyWest.Mcp` at `#/mcp`, `POST /api/v1/mcp`, `GET/PUT /api/v1/mcp/config`, and `./bin/wally mcp`) governs all 14 MCP tools and 4 `wally://*` resource families (`wally://schema/pipeline`, `wally://catalog/plugins`, `wally://catalog/marketplace`, `wally://marketplace/{slug}`) through three concentric runtime permission rings (`WALLY_MCP_MODE`: `read_only < author_only < full`, lockable via `WALLY_MCP_MODE_LOCKED=true` `409 MCP_MODE_LOCKED_BY_ENV`, rejecting out-of-ring calls with `403 MCP_MODE_FORBIDDEN`). Every JSON-RPC call enforces active IAM (`LocalBearer`, `GenericOidc`, or `Salus`) and per-pipeline ACLs with `Cache-Control: no-store` and `403 FORBIDDEN_CROSS_SITE` CSRF protection on cookie sessions. By design, MCP tools operate under a **zero-secret-leak** and **Segregation-of-Duties** boundary: `wally_list_secret_names` projects strictly `["name", "type", "pipelines", "branches"]` scoped to visible pipelines (never reading ciphertexts or `sha256_prefix`), `wally_list_runs` and `wally_diagnose_run` return anti-enumeration `404` when hidden and serve pre-redacted (`[redacted]`) log tails (`<= 64 KiB`), `wally_save_pipeline` requires `author_only|full` + `:pipelines_write` + `409 GITOPS_READONLY` protection, and operational `full`-ring tools (`wally_trigger_run`, `wally_cancel_run`, `wally_decide_approval`) pin `triggered_by` to `WallyWest.Gate.identity/1` so `forbid_trigger_author: true` blocks any LLM identity from self-approving its own triggered run.

### 7. Unified CI/CD-First Plugin SDK, Strict TLS & Fail-Closed RBAC (`v0.9.x`)

Starting in `v0.8.0`, authenticated Bearer principals with `roles == []` fail closed with `403 FORBIDDEN`, and standalone `wally:api` no longer grants `:vault_manage`, `:pipelines_write`, or `:runs_operate` (`:read` only). Outbound HTTPS calls across `WallyWest.Auth.Salus`, `GenericOidc`, `GitlabApi`, and `CommitStatus` enforce `:verify_peer`, SNI, and RFC 6125 `:https` wildcard SAN checks against system root CAs (or a custom PEM bundle via `WALLY_SALUS_CACERTFILE`), supporting hybrid and pure Post-Quantum S2S tokens (`Ed25519+ML-DSA-65`, RFC 10073 `MLDSA65-Ed25519-SHA512`, and `ML-DSA-65`).

CI/CD extensions (`WallyWest.PluginHost`, `/api/v1/plugin-packages*`, `/api/v1/x/*`) ship **100% disabled by default on Day 0** (including the 3 bundled Layer-1 zero-daemon packages in `priv/bundled-plugins/*.tgz`: `artifact-inspector`, `dora-delivery`, and `finops-estimator`) and enforce layered isolation without altering the SPA's global `script-src 'self'` CSP:

- **Package integrity, sidebar protection & 3-phase extraction**: `POST /api/v1/plugin-packages` (`:iam_admin` only) requires a pinned `X-Wally-Package-Sha256` header and extracts `.tgz` bundles (`<= 5 MiB` compressed / `<= 20 MiB` unpacked / `<= 200` files) in memory with `:zlib.safeInflate/2`, rejecting symlinks, hardlinks, dotfiles, `.html`/`.mjs`/`.wasm`, and unlisted files before atomic promotion. Plugins exposing `"point": "page"` default to `pin_to_menu: false` so enabling a plugin never alters the main CI/CD navigation without explicit admin opt-in.
- **Sandboxed frontend by default**: plugin frontends load inside an `iframe` with `sandbox="allow-scripts"` (opaque `null` origin, `connect-src 'none'`, `referrerpolicy="no-referrer"`, and origin-pinned `X-Forwarded-Proto` CSP derivation) and communicate over a private `MessageChannel` with strict JSON validation and per-iframe quotas. `trusted` mode is disabled by default (`WALLY_PLUGIN_ALLOW_TRUSTED=0` -> `403 trusted_disabled_by_operator`) and requires explicit `confirm_id` + `consent_text_sha256`.
- **Gateway, Ed25519 STS, OBO, `runs:artifacts:read` & Encrypted `webhook_secret`**: `/api/v1/x/<id>/*` uses the IP-pinned `WallyWest.PluginHttp` client (blocking metadata/CGNAT/loopback/infrastructure ports, requiring `https://` on public hosts and audited `backend_ack` on private RFC 1918/ULA hosts, plus optional `WALLY_PLUGIN_BACKEND_ALLOW`), strips `Authorization`/`Cookie`, and injects a 60 s `EdDSA` JWT (`X-Wally-Plugin-Token`) verified offline via `/api/v1/x/.well-known/jwks.json`. Plugin API keys (`wally_plg_*`) never call Salus/OIDC, cannot inherit `:vault_manage`/`:iam_admin`/`:pipelines_write`/`:token_api`, and require `X-Wally-On-Behalf-Of` for `runs:trigger`, `runs:logs:read`, and `runs:artifacts:read` (`403 obo_required`), preserving per-pipeline ACLs, human `triggered_by` attribution, and Gate SoD. `webhook_secret` and `webhook_secret_prev` are encrypted at rest with `AES-256-GCM` + contextual AAD in `plugins.json`, stripped from `.tgz` hot backups, and `plugin-sts-keys.json` is excluded from backups.

### 8. Segregation of Duties (SoD) Gates, Pull-Lease Fencing & Web Protections

Manual `approval` gates enforce RBAC `roles`, `timeout_minutes` (`GATE_EXPIRED`), and Segregation of Duties via `forbid_trigger_author: true` (`author != approver`), preserving immutable `triggered_by` attribution across chained `on.pipeline` runs. External fork Merge/Pull Requests return `202 FORK_MR_BLOCKED` by default, and `origin=git` definitions mutate live schedules or pipeline settings only on pushes to `default_branch`.

Distributed `WALLY_ROLE=runner` workers authenticate with SHA-256-hashed `wally_rnr_*` tokens (`RunnerBearerAuth`, zero administrative privileges) and monotonic `lease_epoch` fencing (`409 STALE_LEASE`). Kubernetes manifests in `k8s/` enforce `PodSecurity: restricted` (`allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, `capabilities.drop: ["ALL"]`, `seccompProfile: RuntimeDefault`). In open `local_network` mode (`WALLY_ADMIN_TOKEN` unset and `provider: "none"`), `WallyWest.Router` inspects `X-Forwarded-For` and `X-Real-IP` and rejects public or malformed client hops with `401 UNAUTHORIZED` to prevent reverse-proxy loopback bypass. Web responses enforce strict `Content-Security-Policy` (`style-src 'self'`, pinned SHA-256 bootstrap hash, `frame-ancestors 'none'`), `Sec-Fetch-Site: cross-site` CSRF rejection on cookie mutations, constant-time SHA-256 webhook HMAC verification, and headless anti-lockout checks (`409 UI_DISABLE_LOCKOUT_RISK`).
