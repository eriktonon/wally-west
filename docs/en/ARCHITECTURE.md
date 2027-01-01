**Language:** English | [Ler em Português (PT-BR)](../ARCHITECTURE.md)

# Wally West Architecture (`v0.9.0` ➔ `v1.1.0`)

Wally West is a dual-mode CI/CD and DAG pipeline orchestration engine written in Elixir 1.18 on Erlang/OTP 27, packaged as a single self-contained BEAM release alongside a native C11 privilege-drop helper (`wally-step-helper`). By default (`WALLY_STORAGE_DRIVER=dets`), the binary runs without external PostgreSQL or Redis servers: live DAG queue state and lease tracking reside in `ETS` memory (backed by `O(1)` secondary indexes), while per-object durability uses local `0600` `DETS` tables. When configured with `WALLY_STORAGE_DRIVER=postgres`, the same release switches to **Stateless Active-Active Cluster HA** (`2..N` stateless controller replicas) over monthly range-partitioned PostgreSQL 16, PgBouncer (`prepare: :unnamed`), cross-pod `LISTEN/NOTIFY` PubSub (`< 20 ms`), a Direct Pre-Signed S3 Data Plane, and queue-driven KEDA ephemeral runners (`WALLY_RUNNER_ONCE=true`).

Across all deployment scales, one OCI image serves three operational roles controlled by `WALLY_ROLE` (`all`, `controller`, or `runner`). It bundles the **CI/CD-First Layered Plugin SDK** (`WallyWest.PluginHost`, `WallyWest.PluginEvents`, `WallyWest.PluginTaskSupervisor`, **100% disabled on Day 0** with `pin_to_menu: false`, Layer 1 zero-daemon `sandbox="allow-scripts"` iframes over `MessageChannel` with 3 bundled `priv/bundled-plugins/*.tgz` packages, and Layer 2 out-of-process backends behind `/api/v1/x/<id>/*` with Ed25519 STS), the **14-Tool MCP Server & LLM Control Plane** (`WallyWest.Mcp` at `#/mcp`, `POST /api/v1/mcp`, `WALLY_MCP_MODE`, and SoD gates), the **Offline-First Marketplace & Typed Step Actions** (`WallyWest.Marketplace` and `WallyWest.Plugins` with zero-interpolation `WALLY_INPUT_*` injection), and the **`v1.1` Elastic Fleet & Supply-Chain Layer** (multiplexed WebSocket `/api/v1/runners/stream` with credit-based log backpressure, native OIDC Workload Identity `RS256`+`EdDSA` at `/.well-known/jwks.json`, `strategy.matrix`, `.wally.child.json` dynamic child DAGs, and SHA/tag-pinned cross-repository reusable workflows).

---

## Visual Deployment Topology Map (`Single` ➔ `Single + Salus PQC` ➔ `Cluster HA`)

The three animated architecture diagrams below show component isolation and real-time control/data plane flows across each stage of platform scale:

### Mode 1: Single-Node Zero-SQL (`✅ Supported in v0.9.0+` · `WALLY_ROLE=all`)

Self-contained execution inside a single container with local authentication (`LocalBearer`), `< 70 ms` in-memory `ETS` dispatch, `AES-256-GCM` vault encryption, an embedded runner, and local `0600` `DETS` persistence without external databases:

![Architecture 1 — Single-Node Zero-SQL Mode](../img/wally-diagrama-01-single.gif)

### Mode 2: Single-Node + Post-Quantum Salus IAM (`✅ Supported in v0.9.0+`)

The Wally West control plane remains Zero-SQL on a single node (`replicas: 1`), delegating post-quantum enterprise identity (`TLS 1.3 X25519MLKEM768`, `ML-DSA-65` / `RFC 10073`, `OAuth 2.1 DPoP`, `Zanzibar ReBAC`, and `WORM SLH-DSA` audit trails) to **Salus IAM Auth** while dispatching builds across a distributed remote runner fleet (`WALLY_ROLE=runner`):

![Architecture 2 — Single-Node + Post-Quantum Salus IAM Mode](../img/wally-diagrama-02-single-salus.gif)

### Mode 3: Active-Active Ultra-Scale HA Cluster (`✅ Implemented in v1.0+` · `WALLY_STORAGE_DRIVER=postgres`)

> [!IMPORTANT]
> **Status — Implemented (`WALLY_STORAGE_DRIVER=dets | postgres`)**: while `dets` (default) preserves Zero-SQL single-writer operation (`< 70 ms`), `WALLY_STORAGE_DRIVER=postgres` activates `2..N` stateless controller replicas (`0` `DETS` volumes) backed by `WallyWest.Storage.Postgres` (monthly range-partitioned PostgreSQL 16 + atomic `FOR UPDATE SKIP LOCKED` claims + `PgBouncer` `pool_mode=transaction` with `WALLY_DATABASE_PREPARE=unnamed`), `< 20 ms` cross-pod SSE fan-out and cache invalidation via `WallyWest.PubSub` (`LISTEN/NOTIFY` + bounded `ETS` log ring buffers), fenced schedulers via `WallyWest.ClusterLease` (`< 5 s` failover), one-command lossless migration (`./bin/wally storage migrate`), direct `Runner <-> S3/MinIO` transfers via 5-minute SigV4 Pre-Signed URLs (`ArtifactS3.presign_url` + two-tier L1/L2 `.tar.gz` build cache, `0` S3 keys on runners, and `0 MB` buffered in controller RAM), and queue-driven ephemeral runners (`WALLY_RUNNER_ONCE=true` + `docker-compose.cluster.yml` + `k8s/cluster-ha/` KEDA `ScaledJob` `0..100`):

![Architecture 3 — Active-Active Ultra-Scale HA Cluster Mode](../img/wally-diagrama-03-cluster.gif)

---

## 1. Architectural Principles of the BEAM/OTP 27 Engine

### 1.1 Polymorphic OTP Binary (`WALLY_ROLE`)

The `/app/bin/wally_west` release evaluates `WALLY_ROLE` in `config/runtime.exs` before assembling the supervision tree in `WallyWest.Application`. Separating the control plane from execution workers requires no recompilation and no secondary container image.

Under `WALLY_ROLE=all` (default), the node boots the Bandit HTTP listener (`:8390`), the cryptographic vault, `ETS`/`DETS` tables, the DAG dispatcher, and the embedded `"local"` executor. Under `WALLY_ROLE=controller`, only the HTTP server, vault/queue persistence, DAG scheduler, and remote runner registry start, pinning `scheduler_slots = 0` and omitting local process execution supervisors. Under `WALLY_ROLE=runner`, the node disables the HTTP listener (`start_http: false`), opens zero `DETS` tables, requires no `WALLY_MASTER_KEY`, and runs strictly as an outbound worker (`WallyWest.Runner.Agent`) over WebSocket (`GET /api/v1/runners/stream`) or HTTPS Pull Lease against `WALLY_CONTROLLER_URL`.

### 1.2 In-Memory `ETS` Hot-Path and Incremental `0600` `DETS` Durability

All hot-path reads (listing runs, evaluating `needs` edges, resolving `SystemUi` via `:persistent_term`, and checking fleet heartbeats) execute in `ETS` memory configured with `read_concurrency: true`, avoiding `GenServer` mailbox bottlenecks. Local disk persistence in `dets` mode is partitioned across three independent `DETS` files under `/app/tmp` (or a custom data directory), each enforced to POSIX mode `0600` on open and after every `sync`:

| DETS File | Owning Module | Persisted State | Reason for Isolation |
|---|---|---|---|
| `wally-west.dets` | `WallyWest.Store` / `WallyWest.Queue` | Pipelines + triggers + in-flight jobs + active leases | Allows atomic snapshots, read-verified restores, and queue resets without touching credentials |
| `wally-integrations.dets` | `WallyWest.Integrations` | SCM connectors + step secrets + notification channels + active IAM provider + `{:system, :ui_config \| :storage_config \| :mcp_config}` overrides | Survives queue resets; backs a `:private` `ETS` table inaccessible to other BEAM processes |
| `wally-runners.dets` | `WallyWest.Runners` | Fleet metadata + `runs_on` tags + state (`active`/`draining`) + token `SHA-256` digests | Isolates lifecycle and audit tracking for static and ephemeral workers |

`WallyWest.Store` writes only mutated records (`put`, `put_many`, `delete`, `delete_many`) and tracks disk I/O in lock-free `:atomics` counters exposed at `/metrics` and `/health`. All three tables (`Queue`, `Integrations`, `Runners`) boot in **fail-closed** mode (`{:stop, {:dets_open_failed, table, reason}}` on unrecoverable corruption while preserving controlled `{:repair, true}` auto-repair) and report consolidated readiness at `GET /ready` and `/api/v1/ready` (`200` `status: "ready"` vs. `503 SERVICE_UNAVAILABLE`). For zero-downtime backups, `WallyWest.Backup.bundle/1` (`POST /api/v1/system/backup` and `./bin/wally backup`) atomically syncs and archives all three `DETS` files, `audit.jsonl`, `templates.json`, `plugins.json` (stripping `webhook_secret`/`webhook_secret_prev`), `plugin-packages/*.tgz`, and `manifest.json` (with per-file SHA-256 digests) into a `0600` `.tgz` archive while intentionally excluding `plugin-sts-keys.json`. `Queue.restore/1` stages incoming files into a sibling temporary path, validates `DETS` table headers and schema versions under `access: :read`, and only then performs an atomic `File.rename!/2`.

#### Optional `TieredStorage` Subsystem (Zero-SQL Scaling to `5,000+` Pipelines)

In the default profile (`storage_mode: "inline"`), UTF-8 `job.log` payloads remain inside `wally-west.dets`. For single-node installations scaling past hundreds of deployments or thousands of pipelines without deploying PostgreSQL, `WallyWest.TieredStorage` (`WALLY_TIERED_STORAGE_ENABLED=true` or runtime toggle `PUT /api/v1/system/storage` cached in `:persistent_term`) coordinates three mechanisms:

1. `WallyWest.LogStore` offloads terminal job logs (`succeeded`, `failed`, `cancelled`) to `<data_dir>/logs/<trigger_id>/<job_id>.log.gz` (`0600` inside a `File.lstat`-verified `0700` directory, with optional SigV4 replication to `logs/<trigger_id>/<job_id>.log.gz` in S3) and clears `job.log` in `DETS`, retaining only `log_offloaded: true`, `log_bytes`, `log_lines`, and `log_sha256`. `GET /api/v1/jobs/:id` and `GET /api/v1/jobs/:id/log` hydrate compressed logs transparently on demand (local disk first, S3 fallback).
2. With raw log text externalized, each job record shrinks to roughly `500 bytes` in `DETS`. Across `5,000` pipelines × `20` retained runs (`WALLY_DEFAULT_PIPELINE_KEEP_RUNS=20`, indexed in `:wally_pipeline_runs_ets`) × `5` jobs per run (`500,000` jobs), `wally-west.dets` stabilizes around `250 MB` (`~12%` of Erlang's `2 GiB` physical `DETS` ceiling).
3. `WallyWest.ColdArchive` seals retention-pruned runs into `archive/runs/YYYY-MM.jsonl.gz` (rotating chunks above `8 MiB` uncompressed and serving ACL-filtered queries at `GET /api/v1/runs/archive`) and archives rotated audit segments into `archive/audit/audit-<YYYYMMDDTHHMMSSZ>-<sha256_12>.jsonl.gz` (both mirrored to S3 when `WALLY_ARTIFACT_S3_*` is set). The Scale Advisor monitors `WALLY_TIERED_RECOMMEND_RUNS` (`500`), `WALLY_TIERED_RECOMMEND_PIPELINES` (`100`), and `WALLY_TIERED_RECOMMEND_DETS_MB` (`256`) to surface proactive recommendations at `/api/v1/system/storage` and `wally_tiered_storage_recommended`.

### 1.3 AEAD Cryptographic Vault (`AES-256-GCM` + `HKDF-SHA256` + `AAD`)

In production (`MIX_ENV=prod`), any node running `WALLY_ROLE=all` or `controller` requires `WALLY_MASTER_KEY` with at least 16 bytes of entropy (32 hex-encoded random bytes via `openssl rand -hex 32` recommended) and aborts boot if missing. From that input key material (IKM), `WallyWest.Integrations` derives a 256-bit symmetric key via `HKDF-SHA256` (`salt: "wally-west:integrations:hkdf:v1"`, `info: "wally-west:aes-256-gcm:aead:v1"`).

Every secret stored in the vault receives a fresh 96-bit (`12-byte`) random IV, `AES-256-GCM` authenticated encryption with a `16-byte` authentication tag, and record-specific *Additional Authenticated Data* (`AAD`, such as `iam:client_secret:v1|<provider>`, `notification:url:v1`, `notification:secret:v1`, or the typed secret/SCM connector identifier). Contextual `AAD` prevents ciphertext-transplantation attacks inside storage: copying encrypted bytes from a webhook URL record into a pipeline secret record immediately fails GCM tag verification on decrypt. For zero-downtime key rotation, the vault accepts `WALLY_MASTER_KEY_PREVIOUS` as a read fallback and re-encrypts all envelopes in batch under the new `WALLY_MASTER_KEY` via `POST /api/v1/system/vault/rekey` (failing closed with `422 REKEY_DECRYPT_FAILED` without mutating storage if any record cannot be verified).

### 1.4 Dual Step Isolation: Native C11 Helper (`04750`) vs. Ephemeral OCI Containers

`WallyWest.Sandbox` never runs user commands under the BEAM daemon identity (`wally`, `uid 1000`, `gid 1000`) and never leaks parent environment variables. Across both execution backends (`exec` and `oci`), a step's `commands` array compiles into a **single POSIX `/bin/sh` session with `set -e` and `trap EXIT`**, preserving local shell variables, `export`, `cd`, and multiline constructs across lines while logging `[cmd i/N] $` headers and exact failure indices. Ephemeral workspaces and materialized secret files live under `WALLY_WORK_DIR` (`/var/run/wally-work` by default in the OCI image), physically separated from `/app/tmp` (`0700`, reserved for `DETS` and vault state).

#### Isolated POSIX Execution (`exec` via `wally-step-helper`)

For steps without an `image:` field, the BEAM invokes `/usr/local/bin/wally-step-helper`, compiled in C11 with permissions `04750` (`root:wally`, executable exclusively by group `wally`). In hardened containers, the Linux capability bounding set requires only four capabilities (`CapBnd = 0xe1`: `CAP_CHOWN`, `CAP_KILL`, `CAP_SETGID`, `CAP_SETUID`). The helper scrubs internal environment prefixes (`WALLY_*`, `SALUS_*`, `AEGIS_*`, `DATABASE_URL`, `PGPASSWORD`, `AWS_*`, `MINIO_*`, `GIT_CONFIG_*`, preserving only `WALLY_ARTIFACTS`, `WALLY_EVENT`, `WALLY_SECRET_FILE_*`, typed `WALLY_INPUT_*` plugin inputs, typed `WALLY_MATRIX_*` cell variables, and — solely when `"id_token": "write"` is granted — `WALLY_ID_TOKEN_REQUEST_URL` and `WALLY_ID_TOKEN_REQUEST_TOKEN`), allocates a dedicated process group (`setpgid`), clears supplementary groups, drops real/effective/saved `uid`/`gid` to `wally-step` (`uid 1001`, `gid 1001`), and enforces `prctl(PR_SET_NO_NEW_PRIVS, 1)` prior to `execvp`. On timeout or cancellation, the helper signals `SIGTERM`/`SIGKILL` strictly to PGIDs owned by `uid 1001`.

#### Ephemeral OCI Containers (Rootless `Podman` or `Docker`)

When `image:` is declared, `WallyWest.Sandbox` validates the image reference against a strict grammar and launches a disposable container with a mounted workspace and scrubbed environment. Containers boot with `--network=none` by default. If the step declares `services:` (ephemeral test databases or caches), Wally provisions an isolated `--internal` bridge (`wally-svc-*`) where DNS aliases resolve strictly between the step and its sidecars. If the step sets `network: "egress"`, outbound traffic traverses exclusively `WallyWest.EgressProxy`, an in-BEAM HTTP `CONNECT` proxy on port `:443` that validates TLS SNI/hostnames against `egress_allow` while blocking loopback, RFC1918 subnets, link-local ranges, and cloud IMDS endpoints.

Secrets of type `file` and `ssh_key` never pass through CLI `argv`: they are written to a job-exclusive `0600` temporary directory under `0700`, exposed solely via path pointers in `WALLY_SECRET_FILE_<NAME>`, and wiped inside an `after` block when the step exits.

### 1.5 CI/CD-First Plugin SDK (`WallyWest.PluginHost`), 14-Tool MCP Server, and Typed Step Actions (`WALLY_INPUT_*`)

Four Zero-SQL subsystems extend the control plane without introducing external runtime dependencies:

- **`WallyWest.PluginHost`, `WallyWest.PluginEvents`, and `WallyWest.PluginTaskSupervisor`**: power the `#/plugins` station (`/api/v1/plugin-packages*`, `/api/v1/plugin-packages/catalog*`, `/api/v1/x/<id>/*`, and `./bin/wally plugin-packages`), **100% disabled on Day 0** (`pin_to_menu: false` by default). A single `.tgz` package format (`wally-plugin.json` v1, 7 closed permissions including `runs:artifacts:read`) supports both **Layer 1 zero-daemon UI plugins** (`iframe sandbox="allow-scripts"` + `MessageChannel`, including 3 bundled CI/CD packages in `priv/bundled-plugins/*.tgz`: `artifact-inspector`, `dora-delivery`, and `finops-estimator`) and **Layer 2 out-of-process services** behind an IP-pinned gateway with 60-second Ed25519 STS JWTs + JWKS, `wally_plg_` API keys + OBO `X-Wally-On-Behalf-Of`, and AES-256-GCM encrypted HMAC webhooks.
- **`WallyWest.Plugins`**: combines immutable built-in Step Actions (`secops-cve-scan@1`, `sbom-cyclonedx@1`, `oci-hardened-build@1`, `eks-rollout@1`, `aks-rollout@1`, `node-ci-guard@1`, `cosign-attest@1`) with custom plugins stored in `templates.json` (`POST /api/v1/plugins`). Raw `${{` interpolation in `commands` is rejected (`422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN`): `with` arguments are validated against typed `inputs` schemas (with anti-ReDoS PCRE limits) and injected exclusively as `WALLY_INPUT_<UPPER_KEY>` environment variables while blocking manual `WALLY_*` spoofing (`422 INVALID_ENV` / `RESERVED_SECRET_NAME`).
- **`WallyWest.Mcp`**: stateless JSON-RPC 2.0 Streamable HTTP Model Context Protocol server (`POST /api/v1/mcp`, `GET/PUT /api/v1/mcp/config`, `#/mcp` station, and `./bin/wally mcp` `stdio` bridge supporting protocol versions `2025-03-26` and `2024-11-05`). Governs 14 tools across 3 concentric rings (`WALLY_MCP_MODE=read_only|author_only|full` plus `WALLY_MCP_MODE_LOCKED=true`), 4 `wally://*` resource families, and 3 guided prompts under IAM/ACL with **zero-secret-leak** projection and **Segregation of Duties** (`wally_trigger_run` stamps `triggered_by` via `WallyWest.Gate.identity/1`, and `wally_decide_approval` blocks self-approval when `forbid_trigger_author: true`).
- **`WallyWest.Marketplace`**: bilingual (`en` and `pt-BR`) offline-first catalog of 6 production blueprints (`EKS`, `AKS`, `Node.js`, `Rust`, `Go`, `SecOps CVE & SBOM Gate`) pre-verified by `WallyWest.lint_pipeline/1` and available in one click inside Studio (`Templates & Actions`), `/api/v1/marketplace*`, or `./bin/wally marketplace`.

### 1.6 `v1.0` Stateless Cluster HA Engine (PostgreSQL 16 + PgBouncer), Direct Pre-Signed S3 Data Plane, and KEDA Ephemeral Runners

To remove Erlang's `2 GiB` per-file `DETS` limit and enable active-active multi-controller failover without sacrificing Day-0 Zero-SQL simplicity, `v1.0` introduces five coordinated subsystems:

- **Dual-Mode Storage Port (`WallyWest.Storage` + `WallyWest.Storage.Postgres` + `WallyWest.Storage.Migrator`)**: `WALLY_STORAGE_DRIVER=dets` keeps the local hot-path accelerated by `O(1)`/`:ordered_set` secondary `ETS` indexes (`:wally_ready_jobs_ets`, `:wally_trigger_jobs_ets`, `:wally_running_runner_jobs_ets`, `:wally_runner_tokens_ets`) and `15 s` runner heartbeat write coalescing. Setting `WALLY_STORAGE_DRIVER=postgres` runs idempotent DDL migrations (`wally_pipelines`, monthly range-partitioned `wally_triggers` and `wally_jobs` with `DEFAULT` partitions + GIN `runs_on` index + atomic `FOR UPDATE SKIP LOCKED` job claiming, `wally_runners`, `wally_vault_entries`, `wally_system_kv`, partitioned `wally_audit_events`, `wally_artifacts_meta`, `wally_scheduler_leases`, and `wally_pubsub_overflow`). `Postgrex` defaults to `prepare: :unnamed` (`WALLY_DATABASE_PREPARE=unnamed`) so transaction-pooled `PgBouncer` (`:6432`) never hits prepared-statement collisions. Lossless `DETS -> PostgreSQL 16` migration (`POST /api/v1/system/storage/migrate` and `./bin/wally storage migrate [--offline]`) transfers `AES-256-GCM` vault envelopes opaque without decrypting plaintext, seals `plugin-sts-keys.json` under `HKDF-SHA256` + `AES-256-GCM`, verifies row counts and primary keys, and emits `integrity_sha256` (`verified: true`).
- **Cross-Pod Fan-Out Without Raw SQL Log Writes (`WallyWest.PubSub`)**: individual `stdout` lines never execute `UPDATE wally_jobs SET log = ...`. Live output chunks (`<= 4 KiB`) travel over PostgreSQL `LISTEN/NOTIFY` (`WALLY_DATABASE_DIRECT_URL` connected directly to PostgreSQL `:5432`, spilling payloads above `7,000 B` into `wally_pubsub_overflow`) into a bounded per-pod `ETS` ring buffer serving SSE subscribers and `GET /api/v1/jobs/:id/log`. Upon step completion, `WallyWest.LogStore` compresses output into `.log.gz` (local + S3 `logs/<trigger_id>/<job_id>.log.gz`) and persists only `log_offloaded`, `log_bytes`, `log_lines`, and `log_sha256` in SQL. Mutations to Vault, IAM, Plugins, STS JWKS, UI state, and MCP broadcast `PubSub.broadcast_invalidation/2`, keeping `:ets` and `:persistent_term` coherent across `N` pods in `< 20 ms`.
- **Fenced Distributed Schedulers (`WallyWest.ClusterLease`)**: periodic `Dispatcher` maintenance ticks (`fire_rules`, `expire_due_gates`, `expire_due_leases`, `prune_expired_ephemeral`) and outbound `ScmPoller` cycles (`seen_heads` persisted in `wally_system_kv`) acquire monotonic `fencing_epoch` leases in `wally_scheduler_leases`, guaranteeing single-leader execution across `N` controllers with `< 5 s` automatic failover.
- **Direct Pre-Signed S3 Data Plane & Two-Tier L1/L2 Build Cache (`WallyWest.ArtifactS3` + `WallyWest.Cache`)**: `ArtifactS3` streams files in `64 KiB` chunks (`0` whole-file `File.read/1` allocations in RAM) and mints pure-Elixir AWS SigV4 Pre-Signed URLs with `TTL <= 300 s` (honoring `WALLY_ARTIFACT_S3_PUBLIC_ENDPOINT` for external runners). Remote runners hold zero S3 credentials: they negotiate `/artifacts/presign` + `/artifacts/commit` (verified via S3 `HEAD` + `wally_artifacts_meta`), `/upstream-artifacts/presign` (plus `307` presigned redirects), and `/cache/presign` + `/cache/commit` for the two-tier L1 (local disk) + L2 (`cache/<pipeline_id>/<scope_slug>/<hash>.tar.gz` in S3) build cache with anti-traversal tar extraction and `403` write blocking on `merge_request` runs.
- **Queue-Driven Ephemeral Runners (`WALLY_RUNNER_ONCE=true` + KEDA `ScaledJob`)**: in `--once` mode, `Runner.Agent` caps `slots = 1`, claims a single job (or exits after `WALLY_RUNNER_IDLE_TIMEOUT_MS`), executes it, pushes artifacts and caches directly to S3, reports `/finish`, calls `POST /api/v1/runners/deregister`, and exits `0`. Controllers expose `wally_storage_driver_info{driver="dets|postgres"}`, `wally_queue_jobs_queued{runs_on="..."}` at `/metrics`, and `GET /api/v1/runners/autoscaler/demand` to drive `k8s/cluster-ha/keda-runner-scaledjob.yaml` (`0..100` pods under `PodSecurity: restricted`).

### 1.7 `v1.1` Layer: Persistent Multiplexed WebSocket Control Channel, Native OIDC Workload Identity (`RS256` + `EdDSA`), and Dynamic DAG Compiler

Building on the stateless `v1.0` core, `v1.1` eliminates three enterprise scale bottlenecks (`1,000+` runner fleets, static cloud credentials, and monorepo/platform pipeline duplication):

- **Persistent Multiplexed Runner Control Channel (`GET /api/v1/runners/stream`)**: upgrades authenticated remote workers (`Authorization: Bearer wally_rnr_*`) to a persistent bidirectional WebSocket over `Bandit` / `ThousandIsland`, preserving unary HTTP Pull Lease endpoints (`/claim`, `/heartbeat`, `/leases/:id/log`, `/finish`) as an automatic fallback with jittered exponential reconnect behind restrictive corporate proxies. When a job enters `queued`, `WallyWest.PubSub` pushes `job.available` in `< 10 ms` solely to idle connected sockets whose tags satisfy `runs_on`, cutting remote claim latency to `< 20 ms` p95 and eliminating idle HTTP polling storms. Run cancellation or concurrency `supersede` pushes `lease.cancel` frames immediately (`< 100 ms` remote PGID `SIGTERM`), while `stdout` log frames obey **credit-based backpressure** (`log.credit`) so runaway output loops cannot exhaust controller BEAM memory.
- **Native OIDC Workload Identity Provider (`RS256` + `EdDSA`, `/.well-known/jwks.json`) & `cosign-attest@1`**: when `WALLY_OIDC_ISSUER_URL` is set, the controller serves `GET /.well-known/openid-configuration` and a dedicated workload `GET /.well-known/jwks.json` publishing both `RS256` (RSA-2048) and `EdDSA` (Ed25519) public keys (physically isolated from internal `PluginSts` keys, with `kid` overlap across rotations). Only steps declaring `"permissions": {"id_token": "write"}` (or `"id_token": "write"`, default `"none"`, blocked fail-closed on untrusted fork Pull Requests) receive `WALLY_ID_TOKEN_REQUEST_URL` and the single-lease `WALLY_ID_TOKEN_REQUEST_TOKEN`. Calling `GET /api/v1/oidc/token?audience=<aud>` mints a `300 s` JWT carrying `sub` (`repo:<provider>/<owner>/<repo>:ref:<ref>:environment:<env>`) plus verifiable execution claims (`pipeline_id`, `trigger_id`, `step_key`, `repository`, `scm_provider`, `ref`, `sha`, `runner_id`, `actor`) for zero-static-secret federation with AWS IAM OIDC + STS `AssumeRoleWithWebIdentity`, GCP Workload Identity Federation, Azure AD Federated Credentials, HashiCorp Vault / OpenBao JWT Auth, Kubernetes API OIDC, and keyless Sigstore signing via the `cosign-attest@1` Step Action.
- **DAG Compiler `v1.1` (`strategy.matrix`, `.wally.child.json`, Cross-Repo Reusable Workflows, and Catalog Federation)**:
  - **`strategy.matrix`**: expands cartesian axes with `include`, `exclude`, `fail_fast`, and `max_parallel`, enforces a hard `256`-cell anti-explosion cap (`WALLY_MAX_MATRIX_CELLS`), injects typed `WALLY_MATRIX_<UPPER_KEY>` environment variables with zero raw shell interpolation, and automatically aliases downstream `needs` references to fan in across all cells.
  - **Bounded Dynamic Child DAGs (`.wally.child.json`)**: steps opting into `"allow_dynamic_steps": true` can emit `.wally.child.json`, validated at runtime through `WallyWest.Contract`, Kahn's topological sort, and SoD rules under strict `max_depth: 2` recursion, a `500`-step per-run budget (`WALLY_MAX_RUN_STEPS`), and automatic fork-PR blocking.
  - **Cross-Repository Reusable Workflows & Marketplace Federation**: immutable tag- or 40-hex-SHA-pinned calls (`"uses": "<provider>:<owner>/<repo>/<path>@<tag-or-40hex-sha>"`, e.g., `"github:org/templates/.wally/deploy.json@v1.0.0"`, rejecting mutable branches with `422 UNPINNED_REUSABLE_WORKFLOW_REF`) fetch remote definitions via `Contents: Read-only` connector tokens with explicit secret scoping (`"secrets": ["DEPLOY_KEY"]` allowlist vs. same-org `"secrets": "inherit"`), while `/api/v1/marketplace/catalogs` federates read-only organizational `wally-marketplace.json` repositories atop the bundled offline-first catalog.

---

## 2. OTP Supervision Trees by Role (`WALLY_ROLE`)

`WallyWest.Supervisor` uses the `:one_for_one` restart strategy. Child selection in `WallyWest.Application.children_for_role/1` tailors memory footprint and attack surface to each node's role.

```mermaid
flowchart TD
    subgraph RoleAll["WALLY_ROLE=all (16 Domain Children + Bandit HTTP)"]
        SupAll["WallyWest.Supervisor (:one_for_one)"]
        SupAll --> AllReg["Registry (WallyWest.EventRegistry)"]
        SupAll --> AllAuth["WallyWest.Auth.Salus (JWKS Cache & Auth Adapter)"]
        SupAll --> AllCap["WallyWest.Capacity (Local Slots)"]
        SupAll --> AllInt["WallyWest.Integrations (AES-256-GCM Vault + Storage)"]
        SupAll --> AllAud["WallyWest.Audit (Immutable Audit Trail)"]
        SupAll --> AllTpl["WallyWest.Templates (Step Catalog)"]
        SupAll --> AllPts["Task.Supervisor (WallyWest.PluginTaskSupervisor)"]
        SupAll --> AllPh["WallyWest.PluginHost (Plugin SDK ETS + STS)"]
        SupAll --> AllPe["WallyWest.PluginEvents (Plugin HMAC Webhooks)"]
        SupAll --> AllRnr["WallyWest.Runners (Fleet Registry + WS Stream)"]
        SupAll --> AllQue["WallyWest.Queue (DAG ETS + Dual-Mode Storage)"]
        SupAll --> AllScm["WallyWest.CommitStatus (SCM Status Callbacks)"]
        SupAll --> AllPrc["WallyWest.Proc (PGID & Port Tracking)"]
        SupAll --> AllJob["DynamicSupervisor (WallyWest.JobSupervisor)"]
        SupAll --> AllDsp["WallyWest.Dispatcher (Scheduler + Local Pump)"]
        SupAll --> AllPoll["WallyWest.ScmPoller (Outbound ETag/304 Watcher)"]
        SupAll --> AllHttp["Bandit HTTP/WS (WallyWest.Router :8390)"]
    end

    subgraph RoleCtrl["WALLY_ROLE=controller (13 Domain Children + Bandit HTTP)"]
        SupCtrl["WallyWest.Supervisor (:one_for_one)"]
        SupCtrl --> CtrlReg["Registry (WallyWest.EventRegistry)"]
        SupCtrl --> CtrlAuth["WallyWest.Auth.Salus (JWKS Cache & Auth Adapter)"]
        SupCtrl --> CtrlInt["WallyWest.Integrations (AES-256-GCM Vault + Storage)"]
        SupCtrl --> CtrlAud["WallyWest.Audit (Immutable Audit Trail)"]
        SupCtrl --> CtrlTpl["WallyWest.Templates (Step Catalog)"]
        SupCtrl --> CtrlPts["Task.Supervisor (WallyWest.PluginTaskSupervisor)"]
        SupCtrl --> CtrlPh["WallyWest.PluginHost (Plugin SDK ETS + STS)"]
        SupCtrl --> CtrlPe["WallyWest.PluginEvents (Plugin HMAC Webhooks)"]
        SupCtrl --> CtrlRnr["WallyWest.Runners (Fleet Registry + WS Stream)"]
        SupCtrl --> CtrlQue["WallyWest.Queue (DAG ETS + Dual-Mode Storage)"]
        SupCtrl --> CtrlScm["WallyWest.CommitStatus (SCM Status Callbacks)"]
        SupCtrl --> CtrlDsp["WallyWest.Dispatcher (Pure Scheduler, slots=0)"]
        SupCtrl --> CtrlPoll["WallyWest.ScmPoller (Outbound ETag/304 Watcher)"]
        SupCtrl --> CtrlHttp["Bandit HTTP/WS (WallyWest.Router :8390)"]
    end

    subgraph RoleRnr["WALLY_ROLE=runner (5 Children, Headless Outbound)"]
        SupRnr["WallyWest.Supervisor (:one_for_one)"]
        SupRnr --> RnrReg["Registry (WallyWest.EventRegistry)"]
        SupRnr --> RnrCap["WallyWest.Capacity (Worker Slots)"]
        SupRnr --> RnrPrc["WallyWest.Proc (PGID & Port Tracking)"]
        SupRnr --> RnrJob["DynamicSupervisor (WallyWest.JobSupervisor)"]
        SupRnr --> RnrAgt["WallyWest.Runner.Agent (WS Stream + Pull Lease Fallback)"]
    end
```

Operational boundaries across roles:

| Capability | `WALLY_ROLE=all` | `WALLY_ROLE=controller` | `WALLY_ROLE=runner` |
|---|---|---|---|
| Children under `WallyWest.Supervisor` | 16 processes + `Bandit` | 13 processes + `Bandit` | 5 processes (no `Bandit`) |
| Listening TCP port | `:8390` (REST + SSE + WS + optional UI) | `:8390` (REST + SSE + WS + optional UI) | None (`start_http: false`) |
| Local `DETS` tables (when `driver=dets`) | `wally-west` + `wally-integrations` + `wally-runners` | `wally-west` + `wally-integrations` + `wally-runners` | None (100% stateless on disk) |
| Requires `WALLY_MASTER_KEY` in prod | Yes (`>= 16 bytes`) | Yes (`>= 16 bytes`) | No (vault absent on worker) |
| Local user pipeline execution | Yes (`embedded` `"local"` runner) | No (`Capacity`/`Proc`/`JobSupervisor` omitted) | Yes (via `Runner.Agent` + `Sandbox`) |
| Health & readiness probes | `GET /health` + `GET /ready` HTTP `200` | `GET /health` + `GET /ready` HTTP `200` | File `${RELEASE_TMP}/runner.ready` |

In `all` and `runner` modes, boot runs three defensive sweeps before accepting work (`StepServices.sweep/0`, `EgressProxy.sweep/0`, and `SecretFiles.sweep/0`) to clean up orphaned OCI bridges or `0600` secret directories left behind by an abrupt container crash. In `controller` mode, sweeps are skipped because user workloads never materialize on controller nodes.

---

## 3. The 3 Guaranteed Operational Topologies

### 3.1 Topology A: `OneAll` (`WALLY_ROLE=all`)

In `OneAll`, one container runs the HTTP/SSE/WS API, the `AES-256-GCM` vault, the `ETS`/`DETS` queue, the optional web console, and the embedded `"local"` runner (`kind: "embedded"`). `WallyWest.Runners.local_runner_spec/0` automatically tags this executor with the host OS, CPU architecture, and extra `WALLY_RUNNER_TAGS` (for example, `["linux", "x86_64", "local"]`).

When a trigger enters `WallyWest.Dispatcher`, `enqueue_ready/2` inserts ready jobs into `ETS` and triggers `pump/0` within the same Erlang message turn. `Capacity.acquire/0` reserves a local slot and `DynamicSupervisor.start_child/2` spawns `WallyWest.Job` with zero intermediate HTTP serialization, keeping cold dispatch latency under `70 ms` and idle RSS memory between `55 MiB` and `110 MiB`. Even in `OneAll`, the node accepts additional remote runners (such as macOS or GPU build hosts) and allows draining the `"local"` executor live via `PATCH /api/v1/runners/local` (`{"state": "draining"}`).

### 3.2 Topology B: `Zero-Salus` Pluggable IAM and Toggleable Web Console

Wally West has zero hard dependency on Salus IAM. `WallyWest.Auth.Provider` decouples user and S2S authentication across three native zero-dependency adapters (`Providers.LocalBearer`, `Providers.GenericOidc`, and `Providers.Salus`), supporting three progressive `Zero-Salus` postures:

#### Variant 1: Private RFC1918 LAN / Loopback Lab (`provider: "none"`, no token)

On isolated development networks where no external IdP is configured and `WALLY_ADMIN_TOKEN` is unset, `Providers.LocalBearer` permits administrative calls from loopback (`127.0.0.1`, `::1`) or private RFC1918 subnets while rejecting public routable IPs — including spoofed or public hops inside `X-Forwarded-For` or `X-Real-IP` (`401 UNAUTHORIZED`).

#### Variant 2: Static Local Bearer Token (`WALLY_ADMIN_TOKEN`)

Exporting `WALLY_ADMIN_TOKEN` enforces constant-time `Authorization: Bearer <token>` validation (`Plug.Crypto.secure_compare/2`) with `admin` privileges across all protected routes. On load, the web SPA inspects `GET /api/v1/auth/session`, detects `auth_mode: "bearer_token"` with `iam_provider: "none"`, and renders a local token Login Gate without external redirects or `503 SALUS_NOT_CONFIGURED` errors.

#### Variant 3: Standards-Based OIDC / JWKS (`Providers.GenericOidc`)

Integrates directly with Keycloak, Microsoft Entra ID, Okta, or Dex without external Hex dependencies. The adapter fetches `.well-known/openid-configuration` and `jwks_uri` under anti-SSRF protection, caches keys in `ETS` (`:wally_oidc_cache`, `300 s` TTL, single-flight refresh on unknown `kid` with a `2 s` cooldown), and verifies `EdDSA` (`OKP`/`Ed25519`) and `RS256` (`RSA >= 2048 bits`) signatures natively via `:crypto.verify` with `30 s` clock-skew tolerance on `exp`/`nbf`. RBAC roles (`viewer`, `operator`, `approver`, `admin`) map declaratively from dot-notation `roles_claim` paths (such as `realm_access.roles` or `resource_access.wally.roles`), `roles`/`groups` arrays, and OAuth2 `scope` strings.

```mermaid
flowchart TD
    Req["HTTP Request /api/v1/*"] --> CheckBreakGlass{"Bearer matches WALLY_ADMIN_TOKEN?"}
    CheckBreakGlass -->|"Yes (secure_compare)"| GrantBreakGlass["Authorized: role=admin (Local Break-Glass Always Active)"]
    CheckBreakGlass -->|"No"| ReadVault{"{:iam, :primary} record in Vault?"}

    ReadVault -->|"provider = none or enabled = false"| AdapterLocal["Providers.LocalBearer (Detaches residual ENV)"]
    ReadVault -->|"provider = oidc and enabled = true"| AdapterOidc["Providers.GenericOidc (JWKS EdDSA / RS256 >= 2048b)"]
    ReadVault -->|"provider = salus and enabled = true"| AdapterSalus["Providers.Salus (JWKS + Introspect + PQC S2S)"]
    ReadVault -->|"No Vault override"| CheckEnv{"WALLY_SALUS_ISSUER_URL set in ENV?"}

    CheckEnv -->|"Yes"| AdapterSalusEnv["Providers.Salus (source = env)"]
    CheckEnv -->|"No"| AdapterLocalDefault["Providers.LocalBearer (source = none)"]

    AdapterLocal --> EvalLocal{"WALLY_ADMIN_TOKEN set?"}
    AdapterLocalDefault --> EvalLocal
    EvalLocal -->|"Yes"| Reject401["401 UNAUTHORIZED (Valid Bearer required)"]
    EvalLocal -->|"No"| CheckIp{"Loopback or RFC1918 peer + headers?"}
    CheckIp -->|"Yes"| GrantLan["Authorized: Private Lab Mode"]
    CheckIp -->|"No"| RejectPublic["401 UNAUTHORIZED"]
```

#### Live IAM Detachment and Runtime-Toggleable Web Console (`WallyWest.SystemUi`)

The `Vault UI > ENV > LocalBearer` precedence lets operators activate, swap, or detach external identity providers live via `PUT /api/v1/integrations/iam` without restarting the controller. Saving `{"provider": "none"}` immediately overrides inherited `WALLY_SALUS_*` environment variables, while `WALLY_ADMIN_TOKEN` always remains active as a local break-glass credential during external IdP outages.

Independently, `WallyWest.SystemUi` controls web console routes (`/`, `/app.css`, `/app.js`, `/ui/*`, `/fonts/*`, `/docs/img/*`) with `O(1)` `:persistent_term` reads:

| Priority | Source (`source`) | Control Mechanism | Runtime Behavior |
|---|---|---|---|
| 1 (highest) | `env_locked` | `WALLY_FRONTEND_LOCKED=true` | Freezes boot UI state and rejects API toggles with `409 FRONTEND_MODE_LOCKED_BY_ENV` |
| 2 | `ui_override` | `PUT /api/v1/system/ui` (`{:system, :ui_config}`) | Enables or disables the web console at runtime without restarting the BEAM |
| 3 (default) | `env_default` | `WALLY_FRONTEND_ENABLED` / `WALLY_SERVE_UI` | Sets initial UI visibility when no persisted override exists |

When disabled (Headless S2S mode for upstream IDP portals), visual routes return `404 {"error": "NOT_FOUND"}` while `/api/v1/*`, `/api/v1/openapi.json`, `/health`, `/ready`, `/metrics`, and SCM webhooks remain online. Disabling the UI via `PUT /api/v1/system/ui` requires both `confirm_headless: "HEADLESS"` (`422` if omitted) and an active verified S2S channel (`409 UI_DISABLE_LOCKOUT_RISK` otherwise), returning a copy-paste `reactivate_curl` recovery command.

### 3.3 Topology C: Dedicated Runner Fleets and Node Delegation

For heavy compilation workloads or segmented network zones, the control plane runs dedicated (`WALLY_ROLE=controller`) and delegates 100% of step execution to remote workers (`WALLY_ROLE=runner`) across specialized hosts such as `worker-node-a` (`tags: ["linux", "dedicated", "node-a"]`), `worker-node-b` (`tags: ["linux", "dedicated", "node-b"]`), and elastic shared pools (`tags: ["linux", "pool"]`).

| Provisioning Model | Endpoint & Credential | `ephemeral` Flag | Target Use Case | Registry Lifecycle |
|---|---|---|---|---|
| Pinned Static Registration | `POST /api/v1/runners` issues a unique `WALLY_RUNNER_TOKEN=wally_rnr_*` | `false` | Bare-metal hosts, warm-cache VMs, GPU or dedicated hardware (`node-a`, `node-b`) | Retained when `offline` for failure visibility until explicit `DELETE /api/v1/runners/:id` |
| Elastic Fleet Auto-Enrollment | `WALLY_RUNNER_BOOTSTRAP_TOKEN` calls `POST /api/v1/runners/enroll` on boot and `/deregister` on `SIGTERM` | `true` | Disposable replicas in `docker compose --scale`, Kubernetes `Deployment` + `HPA`, and KEDA `ScaledJob` (`WALLY_RUNNER_ONCE=true`) | Each replica negotiates its own in-memory `runner_id` and `wally_rnr_*`; dead idle replicas prune automatically after offline TTL |

Raw `wally_rnr_<32B_base64url>` tokens are returned once in the `201` enrollment response; storage persists only the constant-time `SHA-256` digest (`token_sha256`) and a 12-character display prefix (`token_prefix`).

---

## 4. Runner Transport Protocols: HTTP Pull Lease, `runs_on`, `lease_epoch` Fencing, and Multiplexed WebSocket Stream

All worker-to-controller traffic originates outbound (`Runner -> Controller`) over standard HTTPS/WSS. Runners never require inbound firewall ports or reverse tunnels.

### 4.1 `runs_on` Precedence and Subset Tag Matching

Affinity routing evaluates strict set inclusion (`required_tags ⊆ runner.tags`):

| Declaration Level | Field | Resolution Rule |
|---|---|---|
| 1 (highest) | `step.runs_on` | Overrides pipeline defaults; enables building on `["dedicated", "node-a"]` and verifying on `["dedicated", "node-b"]` within the same DAG |
| 2 (pipeline default) | `pipeline.runs_on` | Inherited by all steps in the pipeline that omit a step-level `runs_on` |
| 3 (unconstrained) | `[]` (empty) | Any `active` runner within the `30 s` heartbeat window (`runner_ttl_ms`) can claim the job |

### 4.2 Unary HTTP Pull Lease, `JobExecutionBundle`, `lease_epoch` Fencing, and `64 KiB` SHA-256 Artifacts

```mermaid
sequenceDiagram
    participant NodeA as "worker-node-a (tags: dedicated, node-a)"
    participant Ctrl as "controller (WALLY_ROLE=controller)"
    participant NodeB as "worker-node-b (tags: dedicated, node-b)"

    NodeA->>Ctrl: POST /api/v1/runners/claim (wait_ms=15000, free_slots=4)
    Ctrl-->>NodeA: 200 OK (lease_id, lease_epoch=1, step=build, scoped_secrets)
    Note over NodeA: Executes step under uid 1001 (wally-step-helper 04750)
    NodeA->>Ctrl: POST /api/v1/runners/leases/:id/log (lease_epoch=1, delta)
    Ctrl-->>NodeA: 200 OK
    Note over NodeA: Streams $WALLY_ARTIFACTS in 64 KiB chunks (or direct Pre-Signed S3 PUT)
    NodeA->>Ctrl: PUT /api/v1/runners/leases/:id/artifacts/app.tar.zst (x-wally-sha256, x-wally-lease-epoch=1)
    Ctrl-->>NodeA: 200 OK (digest verified and .sha256 sidecar recorded)
    NodeA->>Ctrl: POST /api/v1/runners/leases/:id/finish (lease_epoch=1, status=succeeded)
    Ctrl-->>NodeA: 200 OK (Dispatcher unlocks downstream deploy_verify)

    NodeB->>Ctrl: POST /api/v1/runners/claim (wait_ms=15000, free_slots=2)
    Ctrl-->>NodeB: 200 OK (lease_id, lease_epoch=1, step=deploy_verify, upstream_artifacts)
    NodeB->>Ctrl: GET /api/v1/runners/leases/:id/upstream-artifacts/build/app.tar.zst
    Ctrl-->>NodeB: 200 Binary stream (or 307 Pre-Signed S3 redirect) + X-Wally-Sha256
    Note over NodeB,Ctrl: Suppose > 30s network partition freezes worker-node-b
    Note over Ctrl: expire_due_leases bumps epoch and requeues via Retry
    NodeB->>Ctrl: POST /api/v1/runners/leases/:id/log (stale lease_epoch=1)
    Ctrl-->>NodeB: 409 Conflict (error=STALE_LEASE)
    Note over NodeB: mark_stale_and_kill! terminates orphaned PGID immediately
```

- **Least-Privilege `JobExecutionBundle`**: at claim time, the controller resolves parameterized inputs and calls `WallyWest.Integrations.resolve_step_secret_records/3` filtered strictly by the trigger's `pipelines` and `branches` scopes. Only secrets authorized for that exact step travel over TLS into ephemeral worker task RAM.
- **Monotonic Fencing (`lease_epoch`)**: every lease grant increments a monotonic `lease_epoch` integer and sets `lease_expires_at = now + 30_000 ms` (renewed every `5 s`). Every subsequent write (`/heartbeat`, `/log`, `/artifacts/*`, `/finish`) checks `lease_epoch`. If a frozen VM wakes up after its lease expired and was reassigned (`lease_epoch + 1`), the controller rejects late writes with `409 STALE_LEASE` and the agent immediately kills the local PGID (`mark_stale_and_kill!/3`).
- **`64 KiB` Streaming with End-to-End `SHA-256`**: `Runner.Agent` inspects `$WALLY_ARTIFACTS` via `File.lstat/1` (rejecting symlinks escaping the workspace and enforcing `WALLY_MAX_ARTIFACT_BYTES`, `256 MiB` default), computes the streaming `SHA-256` digest, and uploads either directly to S3 via 5-minute SigV4 Pre-Signed URLs (`0 MB` controller RAM) or in `64 KiB` chunks over `:gen_tcp`/`:ssl` with `x-wally-sha256` and `x-wally-lease-epoch`.
- **Graceful Draining (`draining`) and Automatic Failover**: `PATCH /api/v1/runners/:id` with `{"state": "draining"}` stops new claims without interrupting in-flight builds. Hard worker crashes expire on the next `Dispatcher.expire_due_leases/1` tick (`RUNNER_LEASE_EXPIRED`) and reschedule onto healthy matching runners via `WallyWest.Retry.maybe_retry/2`.

### 4.3 Persistent Multiplexed WebSocket Channel (`/api/v1/runners/stream`) and Credit-Based Backpressure (`v1.1`)

For large elastic fleets (`1,000+` concurrent runners), `WallyWest.Runner.Agent` negotiates a persistent authenticated WebSocket (`GET /api/v1/runners/stream` with `Authorization: Bearer wally_rnr_*`). When an intermediate corporate proxy blocks `Upgrade: websocket`, the agent falls back seamlessly to the unary HTTP Pull Lease loop in `§4.2` while scheduling jittered exponential reconnect attempts.

```mermaid
sequenceDiagram
    participant Agt as "Runner.Agent (WALLY_ROLE=runner)"
    participant WS as "Controller /api/v1/runners/stream"
    participant Pub as "WallyWest.PubSub"

    Agt->>WS: GET /api/v1/runners/stream (Upgrade: websocket, Bearer wally_rnr_*)
    WS-->>Agt: 101 Switching Protocols + hello.ack (initial log_credits=32)
    Pub-->>WS: job.queued (runs_on=["linux","node-a"])
    WS->>Agt: push frame job.available (< 10 ms)
    Agt->>WS: frame claim.request (free_slots=4)
    WS-->>Agt: frame claim.granted (lease_id, lease_epoch=1, log_credits=32)
    loop Credit-governed stdout streaming
        Agt->>WS: frame lease.log (chunk <= 16 KiB, consumes 1 credit)
        WS-->>Agt: frame log.credit (grant=16 after flush to ETS ring buffer / PubSub)
    end
    Note over WS,Agt: Run cancelled or superseded via concurrency.cancel_in_progress
    WS->>Agt: push frame lease.cancel (lease_id, lease_epoch=1)
    Note over Agt: Immediate PGID SIGTERM -> SIGKILL (< 100 ms)
```

Explicit **log credits (`log.credit`)** protect controller memory against adversarial output (such as an accidental `yes` infinite loop): each granted lease starts with a bounded window of in-flight log frames. Once local credits reach zero, `Runner.Agent` suspends reading from the child process `stdout` pipe (applying kernel pipe backpressure on the worker) until the controller flushes prior frames to the `ETS` ring buffer / `LogStore` and replenishes `log.credit`. Across rolling restarts of `wally-controller` pods in Cluster HA mode, dropping a WebSocket connection **never** aborts active local steps: `Runner.Agent` reconnects through the L7 load balancer to a sibling replica and resumes heartbeats and `/finish` delivery under the same PostgreSQL `lease_epoch`.

---

## 5. Kubernetes Manifests (`k8s/*.yaml` & `k8s/cluster-ha/*.yaml`, `PodSecurity: restricted`), `systemd`, and SRE Alerts

The repository ships two `PodSecurity: restricted` Kubernetes manifest trees — `k8s/00..05-*.yaml` for Single-Node Zero-SQL (`WALLY_STORAGE_DRIVER=dets`) and `k8s/cluster-ha/*.yaml` for Stateless Cluster HA (`WALLY_STORAGE_DRIVER=postgres`, paired with `docker-compose.cluster.yml` and `deploy/cluster/{pgbouncer.ini,nginx-ha.conf}`) — alongside the hardened `deploy/systemd/wally-west.service` unit and Prometheus alert rules in `deploy/prometheus-alerts.yml`.

### 5.1 Structural Kubernetes Decisions

#### Why `k8s/` Uses a `StatefulSet` (`replicas: 1`, `dets` mode) While `k8s/cluster-ha/` Uses a `Deployment` (`replicas: 3`, `postgres` mode)

In default `WALLY_STORAGE_DRIVER=dets` mode, the three `DETS` files (`wally-west.dets`, `wally-integrations.dets`, `wally-runners.dets`) are single-writer POSIX hash files synchronized with local BEAM `ETS` tables. Mounting one `ReadWriteMany` volume across two controllers would corrupt `DETS` freelist pointers, while separate volumes would immediately split-brain queue state and `lease_epoch`. Under `WALLY_STORAGE_DRIVER=postgres` (`k8s/cluster-ha/`), 100% of transactional state lives in PostgreSQL 16 behind `wally-pgbouncer` (`replicas: 2`) and real-time events travel over `LISTEN/NOTIFY`, enabling `wally-controller` to run as a stateless `Deployment` (`replicas: 3`, `PodDisruptionBudget minAvailable: 2`, multi-zone `topologySpreadConstraints`, and **zero `PersistentVolumeClaim`s**) paired with KEDA's `ScaledJob` (`k8s/cluster-ha/keda-runner-scaledjob.yaml`, `0..100` `WALLY_RUNNER_ONCE=true` pods).

In single-node `dets` mode, `wally-controller` therefore runs as a `replicas: 1` `StatefulSet` backed by a fast SSD/NVMe `ReadWriteOnce` PVC mounted at `/app/tmp` (`fsGroup: 1000`). Because the controller runs zero user builds (`scheduler_slots = 0`), a single BEAM pod sustains thousands of concurrent HTTP/SSE/WS connections on fractional vCPU. Enabling `WALLY_TIERED_STORAGE_ENABLED=true` (`WALLY_TIERED_STORAGE_LOCKED=true`) with `WALLY_ARTIFACT_S3_*` keeps `500,000` retained jobs within `~250 MB` on the `ReadWriteOnce` PVC while replicating binary artifacts, `.log.gz` logs, and `archive/{runs,audit}/*.jsonl.gz` packs to S3/MinIO.

#### Stateless Runner Pools and Cryptographic Secret Segregation

Pods running `WALLY_ROLE=runner` expose no `Service`, open no `DETS` files, and mount only ephemeral `emptyDir` volumes for shallow Git checkouts, in-flight artifacts, and `/tmp/wally-ertstmp/runner.ready`.

Control-plane and worker secrets are strictly segregated: runner workloads mount only `wally-runner-bootstrap` (`WALLY_RUNNER_BOOTSTRAP_TOKEN`). `WALLY_MASTER_KEY` and `WALLY_ADMIN_TOKEN` live exclusively in `wally-controller-secrets`, ensuring a compromised build pod cannot reach the vault master key. Under `pod-security.kubernetes.io/enforce: restricted`, both `wally-controller` and `wally-runner` run with `runAsNonRoot: true`, `runAsUser: 1000`, `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, `capabilities.drop: ["ALL"]`, and `seccompProfile.type: RuntimeDefault` (setting `WALLY_STEP_USER=""` and `WALLY_OCI_RUNTIME="none"` when each ephemeral Pod itself serves as the single-job sandbox, or enabling `WALLY_STEP_USER=wally-step` with `CapBnd = 0xe1` on baseline/dedicated multi-slot node pools). Set `terminationGracePeriodSeconds` above `WALLY_MAX_STEP_TIMEOUT` (e.g., `3660` seconds for `3600 s` steps) so scale-down events drain in-flight jobs cleanly.

#### Safe Strategies for Container Steps (`image:`) on Kubernetes

Mounting the host node's `/var/run/docker.sock` inside CI pods grants unrestricted root over the Kubernetes node and must never be used. Use one of three safe patterns instead:

| Option | Runner Configuration | Security & Operational Profile |
|---|---|---|
| 1. Native POSIX Execution (`wally-step`) without nested OCI | `WALLY_OCI_RUNTIME=none` with per-pool toolchain runner images (Elixir/OTP, Rust, Node, C11) | Lowest overhead and smallest attack surface; isolated by `uid 1001` + `PR_SET_NO_NEW_PRIVS` + Kubernetes Pod cgroups / ephemeral `--once` Pods |
| 2. Rootless Podman Runtime / Sidecar | `WALLY_OCI_RUNTIME=/usr/bin/podman` with `/dev/fuse` and a dedicated rootless user namespace | Supports declarative `image:` and `services:` steps inside Kubernetes without exposing the node CRI socket |
| 3. External Dedicated Linux VM Runners | Isolated Linux VMs outside K8s running local Podman/Docker with `WALLY_CONTROLLER_URL=https://wally.example.internal` | Isolates heavy OCI image builds and `network: "egress"` on a separate hypervisor while keeping the control plane inside Kubernetes |

### 5.2 Applicable Multi-Pool Kubernetes Blueprint

Canonical `PodSecurity: restricted` manifests live in `k8s/00..05-*.yaml` (Single-Node `dets`) and `k8s/cluster-ha/*.yaml` (Stateless `postgres` + PgBouncer + KEDA). The multi-pool blueprint below illustrates dedicated node affinity (`worker-node-a` and `worker-node-b`) in namespace `wally-system`:

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: wally-system
  labels:
    app.kubernetes.io/part-of: wally-west
---
# Control-Plane-only secrets (NEVER mounted into Runner pods)
apiVersion: v1
kind: Secret
metadata:
  name: wally-controller-secrets
  namespace: wally-system
type: Opaque
stringData:
  WALLY_MASTER_KEY: "replace-with-32-hex-bytes-from-openssl-rand-hex-32"
  WALLY_ADMIN_TOKEN: "replace-with-high-entropy-admin-break-glass-token"
  WALLY_RUNNER_BOOTSTRAP_TOKEN: "replace-with-fleet-bootstrap-token"
  WALLY_ARTIFACT_S3_ACCESS_KEY: "wally-artifacts-rw"
  WALLY_ARTIFACT_S3_SECRET_KEY: "replace-with-s3-or-minio-secret-key"
---
# Minimal Runner Fleet secret (zero access to WALLY_MASTER_KEY)
apiVersion: v1
kind: Secret
metadata:
  name: wally-runner-bootstrap
  namespace: wally-system
type: Opaque
stringData:
  WALLY_RUNNER_BOOTSTRAP_TOKEN: "replace-with-fleet-bootstrap-token"
---
apiVersion: v1
kind: Service
metadata:
  name: wally-controller
  namespace: wally-system
  labels:
    app.kubernetes.io/name: wally-west
    app.kubernetes.io/component: controller
spec:
  type: ClusterIP
  selector:
    app.kubernetes.io/name: wally-west
    app.kubernetes.io/component: controller
  ports:
    - name: http
      port: 8390
      targetPort: 8390
      protocol: TCP
---
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: wally-controller
  namespace: wally-system
  labels:
    app.kubernetes.io/name: wally-west
    app.kubernetes.io/component: controller
spec:
  serviceName: wally-controller
  replicas: 1
  selector:
    matchLabels:
      app.kubernetes.io/name: wally-west
      app.kubernetes.io/component: controller
  template:
    metadata:
      labels:
        app.kubernetes.io/name: wally-west
        app.kubernetes.io/component: controller
    spec:
      terminationGracePeriodSeconds: 30
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
        runAsGroup: 1000
        fsGroup: 1000
        seccompProfile:
          type: RuntimeDefault
      containers:
        - name: controller
          image: ghcr.io/eriktonon/wally-west:1.1.0
          imagePullPolicy: IfNotPresent
          ports:
            - name: http
              containerPort: 8390
              protocol: TCP
          env:
            - name: WALLY_ROLE
              value: "controller"
            - name: WALLY_BIND_HOST
              value: "0.0.0.0"
            - name: WALLY_HTTP_PORT
              value: "8390"
            - name: WALLY_FRONTEND_ENABLED
              value: "true"
            - name: WALLY_OIDC_ISSUER_URL
              value: "https://wally.example.internal"
            - name: WALLY_STORE_PATH
              value: "/app/tmp/wally-west.dets"
            - name: WALLY_INTEGRATIONS_STORE_PATH
              value: "/app/tmp/wally-integrations.dets"
            - name: WALLY_RUNNERS_STORE_PATH
              value: "/app/tmp/wally-runners.dets"
            - name: WALLY_TIERED_STORAGE_ENABLED
              value: "true"
            - name: WALLY_TIERED_STORAGE_LOCKED
              value: "true"
            - name: WALLY_DEFAULT_PIPELINE_KEEP_RUNS
              value: "20"
            - name: WALLY_ARTIFACT_S3_ENDPOINT
              value: "https://s3.example.internal"
            - name: WALLY_ARTIFACT_S3_BUCKET
              value: "wally-artifacts"
            - name: WALLY_ARTIFACT_S3_REGION
              value: "us-east-1"
          envFrom:
            - secretRef:
                name: wally-controller-secrets
          resources:
            requests:
              cpu: "250m"
              memory: "256Mi"
            limits:
              cpu: "1000m"
              memory: "1Gi"
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities:
              drop:
                - ALL
          readinessProbe:
            httpGet:
              path: /ready
              port: http
            initialDelaySeconds: 5
            periodSeconds: 10
            timeoutSeconds: 3
          livenessProbe:
            httpGet:
              path: /health
              port: http
            initialDelaySeconds: 15
            periodSeconds: 20
            timeoutSeconds: 3
          volumeMounts:
            - name: controller-data
              mountPath: /app/tmp
            - name: ertstmp
              mountPath: /tmp
      volumes:
        - name: ertstmp
          emptyDir:
            sizeLimit: 256Mi
  volumeClaimTemplates:
    - metadata:
        name: controller-data
      spec:
        accessModes:
          - ReadWriteOnce
        resources:
          requests:
            storage: 20Gi
---
# Dedicated Pool A: worker-node-a (runs_on: ["dedicated", "node-a"])
apiVersion: apps/v1
kind: Deployment
metadata:
  name: wally-runner-node-a
  namespace: wally-system
  labels:
    app.kubernetes.io/name: wally-west
    app.kubernetes.io/component: runner
    wally.io/pool: worker-node-a
spec:
  replicas: 2
  selector:
    matchLabels:
      app.kubernetes.io/name: wally-west
      app.kubernetes.io/component: runner
      wally.io/pool: worker-node-a
  template:
    metadata:
      labels:
        app.kubernetes.io/name: wally-west
        app.kubernetes.io/component: runner
        wally.io/pool: worker-node-a
    spec:
      terminationGracePeriodSeconds: 3660
      nodeSelector:
        wally.io/pool: worker-node-a
      tolerations:
        - key: "wally.io/dedicated"
          operator: "Equal"
          value: "worker-node-a"
          effect: "NoSchedule"
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
        runAsGroup: 1000
        fsGroup: 1000
        seccompProfile:
          type: RuntimeDefault
      containers:
        - name: runner
          image: ghcr.io/eriktonon/wally-west:1.1.0
          imagePullPolicy: IfNotPresent
          env:
            - name: WALLY_ROLE
              value: "runner"
            - name: WALLY_CONTROLLER_URL
              value: "http://wally-controller.wally-system.svc.cluster.local:8390"
            - name: WALLY_RUNNER_TAGS
              value: "linux,dedicated,node-a"
            - name: WALLY_SCHEDULER_SLOTS
              value: "4"
            - name: WALLY_MAX_STEP_TIMEOUT
              value: "3600"
            - name: WALLY_OCI_RUNTIME
              value: "none"
            - name: WALLY_RUNNER_BOOTSTRAP_TOKEN
              valueFrom:
                secretKeyRef:
                  name: wally-runner-bootstrap
                  key: WALLY_RUNNER_BOOTSTRAP_TOKEN
          resources:
            requests:
              cpu: "1000m"
              memory: "1Gi"
            limits:
              cpu: "4000m"
              memory: "4Gi"
          securityContext:
            # Required on multi-slot baseline runners so the 04750 C11 helper drops
            # uid 1000 -> 1001 and sets PR_SET_NO_NEW_PRIVS=1 (CapBnd = 0xe1).
            allowPrivilegeEscalation: true
            capabilities:
              drop:
                - ALL
              add:
                - SETUID
                - SETGID
                - KILL
                - CHOWN
          readinessProbe:
            exec:
              command:
                - test
                - -f
                - /tmp/wally-ertstmp/runner.ready
            initialDelaySeconds: 5
            periodSeconds: 10
            timeoutSeconds: 2
          livenessProbe:
            exec:
              command:
                - test
                - -f
                - /tmp/wally-ertstmp/runner.ready
            initialDelaySeconds: 20
            periodSeconds: 30
            timeoutSeconds: 2
          volumeMounts:
            - name: workspace-tmp
              mountPath: /tmp
      volumes:
        - name: workspace-tmp
          emptyDir:
            sizeLimit: 10Gi
---
# Dedicated Pool B: worker-node-b (runs_on: ["dedicated", "node-b"])
apiVersion: apps/v1
kind: Deployment
metadata:
  name: wally-runner-node-b
  namespace: wally-system
  labels:
    app.kubernetes.io/name: wally-west
    app.kubernetes.io/component: runner
    wally.io/pool: worker-node-b
spec:
  replicas: 2
  selector:
    matchLabels:
      app.kubernetes.io/name: wally-west
      app.kubernetes.io/component: runner
      wally.io/pool: worker-node-b
  template:
    metadata:
      labels:
        app.kubernetes.io/name: wally-west
        app.kubernetes.io/component: runner
        wally.io/pool: worker-node-b
    spec:
      terminationGracePeriodSeconds: 3660
      nodeSelector:
        wally.io/pool: worker-node-b
      tolerations:
        - key: "wally.io/dedicated"
          operator: "Equal"
          value: "worker-node-b"
          effect: "NoSchedule"
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
        runAsGroup: 1000
        fsGroup: 1000
        seccompProfile:
          type: RuntimeDefault
      containers:
        - name: runner
          image: ghcr.io/eriktonon/wally-west:1.1.0
          imagePullPolicy: IfNotPresent
          env:
            - name: WALLY_ROLE
              value: "runner"
            - name: WALLY_CONTROLLER_URL
              value: "http://wally-controller.wally-system.svc.cluster.local:8390"
            - name: WALLY_RUNNER_TAGS
              value: "linux,dedicated,node-b"
            - name: WALLY_SCHEDULER_SLOTS
              value: "4"
            - name: WALLY_MAX_STEP_TIMEOUT
              value: "3600"
            - name: WALLY_OCI_RUNTIME
              value: "none"
            - name: WALLY_RUNNER_BOOTSTRAP_TOKEN
              valueFrom:
                secretKeyRef:
                  name: wally-runner-bootstrap
                  key: WALLY_RUNNER_BOOTSTRAP_TOKEN
          resources:
            requests:
              cpu: "1000m"
              memory: "1Gi"
            limits:
              cpu: "4000m"
              memory: "4Gi"
          securityContext:
            allowPrivilegeEscalation: true
            capabilities:
              drop:
                - ALL
              add:
                - SETUID
                - SETGID
                - KILL
                - CHOWN
          readinessProbe:
            exec:
              command:
                - test
                - -f
                - /tmp/wally-ertstmp/runner.ready
            initialDelaySeconds: 5
            periodSeconds: 10
            timeoutSeconds: 2
          livenessProbe:
            exec:
              command:
                - test
                - -f
                - /tmp/wally-ertstmp/runner.ready
            initialDelaySeconds: 20
            periodSeconds: 30
            timeoutSeconds: 2
          volumeMounts:
            - name: workspace-tmp
              mountPath: /tmp
      volumes:
        - name: workspace-tmp
          emptyDir:
            sizeLimit: 10Gi
---
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: wally-runner-node-a-hpa
  namespace: wally-system
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: wally-runner-node-a
  minReplicas: 2
  maxReplicas: 12
  behavior:
    scaleDown:
      stabilizationWindowSeconds: 300
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 70
```
