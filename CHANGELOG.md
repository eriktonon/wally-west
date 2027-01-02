# Changelog
**Language:** [English](#english) | [Português (PT-BR)](#português-pt-br)

## English
All notable changes to Wally West are documented in this file. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

### [1.2.2] - 2027-01-02

Introduces an ergonomic JSON-native `.wally.json` authoring standard, structured inter-job `$WALLY_OUTPUT` propagation, declarative `when` skip rules, the `aks-deploy@1` Step Action, and the canonical `./bin/wally fmt` formatter (`Issue #15`). Developers can author multi-stage cloud CI/CD definitions without nested backslash or quote escaping while keeping existing `steps` + `commands` manifests 100% compatible with identical `definition_hash` digests.

#### Added

- Ordered `jobs` map (`"jobs": { "<key>": { ... } }` with `Jason.OrderedObject` order preservation, deterministic Kahn topological fallback on plain JSON maps, and optional `name` defaulting to the job key) and concise `inputs` map (`options` / `choices`, `default`, `type`, `required`, `description`) accepting kebab-case, snake_case, or `UPPER_SNAKE_CASE` trigger keys (`Issue #15`).
- Zero-escape `run` field supporting command strings, command lists, safe POSIX-quoted `argv` arrays (preserving `$VAR` / `${VAR}` expansion without word-splitting), and `{ "script", "args" }` objects binding positional `$1..$N` via `set --`, plus workspace-relative `workdir` in `exec` and `oci` (`-w /workspace/<workdir>`) (`Issue #15`).
- Per-step `0600` `$WALLY_OUTPUT` capture (`key=value` and multiline `key<<EOF` blocks up to `64 KiB` across local and remote runners) propagated downstream as `${outputs.<job>.<key>}` and `WALLY_OUT_<JOB>_<KEY>`, alongside 11 built-in `WALLY_*` context variables (`WALLY_PIPELINE`, `WALLY_RUN_ID`, `WALLY_STEP_KEY`, `WALLY_EVENT`, `WALLY_REPO`, `WALLY_SHA`, `WALLY_SHORT_SHA`, `WALLY_BRANCH`, `WALLY_BASE_BRANCH`, `WALLY_PR_MERGED`, `WALLY_TAG`) (`Issue #15`).
- Declarative `when` condition object (`status`, `event`, `branch`, `tag`, `env`, `outputs`) marking non-matching jobs `"skipped"` without consuming runner slots, plus the built-in `aks-deploy@1` Step Action (`az aks get-credentials`, `kubelogin`, `envsubst`, `kubectl apply` + `kubectl rollout status`) (`Issue #15`).
- Canonical clean `.wally.json` formatter across `POST /api/v1/pipelines/format`, Studio (`Format clean .wally.json`), and offline `./bin/wally fmt [file|-] [--write|-w] [--steps] [--check]` (`Issue #15`).

#### Fixed

- Replaced the `O(N)` ETS job-table scan in `ets_running_counts_by_workspace/1` with an `O(running)` `:wally_running_workspace_jobs_ets` secondary index, keeping Weighted Fair-Queueing (`WFQ`) runner claims sub-millisecond across large terminal job histories.

#### Security

- Enforced segment-by-segment `File.lstat` anti-symlink and `..` traversal checks on `workdir`, zero shell injection across `run` `argv` arrays and `{ "script", "args" }` positional arguments, secret redaction on captured `$WALLY_OUTPUT` entries, and pre-archive removal of `.wally_step_output` before artifact bundling (`Issue #15`).

### [1.2.1] - 2027-01-01

Adds a one-command remote runner auto-installer (`GET /install-runner.sh`), controller-hosted multi-arch bundle distribution (`/runners/dist/*`), and multi-tab installation commands in the `#/queue` registration modal (`Issue #14`). Operators can now connect bare-metal Linux servers, VMs, Proxmox VE hypervisors, or Docker/Podman workers with a single copy-paste command without manual tarball extraction.

#### Added

- Stateless Bash runner auto-installer at `GET /install-runner.sh` (`GET /api/v1/runners/install.sh`) with zero credentials in URLs, direct `root` execution on minimal hosts without `sudo`, automatic `sudo env` privilege escalation for non-root users (`Defaults env_reset` safe), `systemd` unit activation (`wally-runner.service`), `setsid`/`setpriv` daemon fallback, `runner.ready` handshake verification, and `/opt/wally-runner/uninstall.sh` (`Issue #14`).
- Local multi-arch runner bundle endpoints (`GET /runners/dist/manifest.json`, `GET /runners/dist/manifest.txt`, and `64 KiB` chunked `GET /runners/dist/:filename` with `x-wally-sha256`), lazily materializing a clean `wally-west-<ver>-linux-<arch>-<libc>.tar.gz` bundle from the controller's own OTP release once into `WALLY_RUNNER_DIST_DIR` (stripping `COOKIE`, `var/`, `tmp/`, `*.dets`, and `.env`) (`Issue #14`).
- Multi-mode `install_commands` (`linux`, `docker`, `podman`, `binary`) on `POST /api/v1/runners` and `POST /api/v1/runners/enroll`, paired with 1-click copy tabs in the `#/queue` `Runner Registered` modal (`Issue #14`).

#### Fixed

- Fixed remote runner onboarding commands in `#/queue` that previously pointed to `/app/bin/wally_west start` (unavailable outside the container image) and removed the duplicate `+ + Connect runner` prefix on the `#/queue` header button (`Issue #14`).

#### Security

- Provisioned two-tier non-root host isolation on native Linux runners (`User=wally` for the BEAM runner engine with `RELEASE_DISTRIBUTION=none` and `0` listening TCP ports, `/etc/wally-west/runner.env` locked to `0600 root:root`, fresh `0400` local `COOKIE`, and `04750 root:wally` `/usr/local/bin/wally-step-helper` dropping step execution irreversibly to `wally-step`) (`Issue #14`).

### [1.2.0] - 2026-12-31

Delivers Multi-Tenant Governance, Plugin SDK v1.0 OCI Supply Chain, and MCP Pre-Flight Simulation (`Issues #10, #11`). Multi-team clusters gain isolated Workspaces with Weighted Fair-Queueing (`WFQ`), Protected Deployment Environments with branch allowlists, freeze windows, and a 50-entry deployment ledger, `@sha256:`-pinned OCI Artifact plugin pulls with pre-extraction Ed25519 signature verification, quota-bounded `plugin:storage` CAS KV, proactive MCP SSE notifications, and the `wally_simulate_dag` dry-run analyzer (`34/34` bilingual `#/docs` guides).

#### Added

- Multi-tenant `WallyWest.Workspaces` (`default` workspace on Day 0, `/api/v1/workspaces/:slug/*`, `X-Wally-Workspace`, Start-Time Weighted Fair-Queueing across `critical-hotfix`, `normal`, and `batch-nightly` priority classes, `max_concurrent_slots`, `monthly_minutes_quota` FinOps enforcement, `shared | dedicated` runner policies, and Salus IAM Zanzibar `workspace:<slug>#<relation>@user:<id>` + OIDC group mapping) (`Issue #10`).
- Named Protected Deployment Environments (`WallyWest.Environments`, `allowed_branches` globs, `locked` / `freeze_until` change-freeze windows, post-deploy `cooldown_seconds`, automatic `forbid_trigger_author: true` SoD approval gate enrichment, and a `50`-entry deployment ledger tracking `active_deployment` and `rollback_revision`) (`Issue #10`).
- OCI Distribution Spec v2 plugin pull (`WallyWest.PluginOci.pull_package_tarball/2` and `PluginHost.install_from_oci/2` for `oci://<registry>/<repo>[:<tag>]@sha256:<64-hex>` up to `16 MiB` with `WWW-Authenticate: Bearer` token exchange and `WALLY_PLUGIN_OCI_AUTH`) plus pre-extraction Ed25519 package signature verification (`WALLY_PLUGIN_TRUSTED_PUBKEYS`, `WALLY_PLUGIN_REQUIRE_SIGNATURE`, `org.wallywest.plugin.signature.ed25519`) (`Issue #11`).
- Quota-bounded per-plugin Key-Value storage (`WallyWest.PluginStorage`, `plugin:storage` permission, `<= 1 MiB` per key, `<= 32 MiB` per plugin, `etag` CAS `If-Match` / `If-None-Match: *` -> `412`, dual `:dets` `0600` + PostgreSQL `wally_plugin_kv` transactions, and automatic purge on `uninstall`) and dedicated `wally:plugins:install` RBAC scope (`Issue #11`).
- Proactive MCP Server-Sent Events notifications on `GET /api/v1/mcp` (`Accept: text/event-stream`, emitting ACL-filtered `notifications/wally/run_status` and `notifications/wally/gate_waiting`) and the 15th MCP tool `wally_simulate_dag` (`min_mode: "read_only"`, computing topological `waves`, `matrix_groups`, historical `critical_path_p50_ms` / `critical_path_p95_ms`, `unmatched_runs_on`, and `estimated_cost_usd`) (`Issue #11`).
- Bilingual `#/docs` guide `workspaces-ambientes-protegidos-e-fair-share` and updated Plugin SDK, MCP, and Roadmap guides in English and Portuguese (`34/34` manifest parity).

#### Security

- Bound `AES-256-GCM` secret ciphertexts to `workspace_id` via contextual AAD to prevent cross-workspace ciphertext transplant, enforced `404` anti-enumeration on unauthorized workspace queries, rejected unpinned `oci://` plugin digests (`422 unpinned_oci_digest`) and SSRF targets (`169.254.169.254`/loopback/RFC1918 unless listed in `WALLY_PLUGIN_OCI_ALLOW_PRIVATE_REGISTRIES`), and verified Ed25519 package signatures before inflating any `.tgz` bytes.

### [1.1.0] - 2026-12-31

Delivers the Elastic Fleet, Zero-Secret Supply Chain, and Dynamic DAG Compiler wave (`Issues #7, #8, #9`). Remote workers now connect over a persistent multiplexed WebSocket stream with credit-based log backpressure, while pipelines gain native OIDC Workload Identity (`RS256` + `EdDSA`), keyless Cosign/SLSA L3 attestations, declarative `strategy.matrix`, bounded `.wally.child.json` monorepo subgraphs, SHA/tag-pinned cross-repository reusable workflows, and read-only organizational Marketplace catalog federation (`33/33` bilingual `#/docs` guides).

#### Added

All new endpoints and compiler extensions preserve backward compatibility with `v0.9.0` and `v1.0.0` `.wally.json` definitions. Existing HTTP Pull Lease runners and static DAG steps continue operating without configuration changes.

- `GET /api/v1/runners/stream` persistent multiplexed WebSocket control channel for `WALLY_ROLE=runner` (`Authorization: Bearer wally_rnr_*`) over Bandit/ThousandIsland, with `job.available` push-assisted work notifications via `WallyWest.PubSub` (`< 15 ms` dispatch, `< 20 ms` p95 claim latency), instant `lease.cancel` frame delivery (`< 100 ms` remote PGID `SIGTERM`), credit-based `stdout` flow control (`log.credit`), jittered exponential reconnect across controller rolling restarts, and automatic fallback to unary HTTP Pull Lease behind restrictive proxies (`Issue #7`).
- Native OIDC Workload Identity issuer (`WALLY_OIDC_ISSUER_URL`), serving `GET /.well-known/openid-configuration`, dedicated workload `GET /.well-known/jwks.json` (`RS256` RSA-2048 and `EdDSA` Ed25519 keys isolated from `PluginSts` with `kid` rotation overlap), and `GET /api/v1/oidc/token?audience=<aud>` minting `300 s` JWTs with `sub` `repo:<provider>/<owner>/<repo>:ref:<ref>:environment:<env>` for steps opting into `"id_token": "write"` (`Issue #8`).
- Built-in `cosign-attest@1` Step Action plus keyless Sigstore Cosign signing and SLSA Build Level 3 / CycloneDX SBOM provenance attestations for multi-arch (`linux/amd64` + `linux/arm64`) GHCR releases in `.github/workflows/release.yml` (`Issue #8`).
- Declarative `strategy.matrix` compiler (`matrix`, `include`, `exclude`, `fail_fast`, `max_parallel`) with `WALLY_MATRIX_<UPPER_KEY>` environment variable injection, a `256`-cell cartesian cap (`WALLY_MAX_MATRIX_CELLS`), and automatic downstream `needs` fan-in (`Issue #9`).
- Bounded dynamic child DAG generation for monorepos (`"allow_dynamic_steps": true` emitting validated `.wally.child.json` artifacts bounded by `max_depth: 2` and `500` total steps per run via `WALLY_MAX_RUN_STEPS`) (`Issue #9`).
- Immutable tag/SHA-pinned cross-repository reusable workflows (`"uses": "<provider>:<owner>/<repo>/<path>@<tag-or-40hex-sha>"`) fetched via `Contents: Read-only` SCM connectors, plus read-only organizational `wally-marketplace.json` catalog federation at `/api/v1/marketplace/catalogs` (`Issue #9`).
- Bilingual `#/docs` guides `oidc-workload-identity-aws-gcp-azure-vault` and `matrix-dags-dinamicos-e-workflows-reusaveis` in English and Portuguese (`33/33` manifest parity).

#### Security

Workload OIDC tokens and dynamic DAG mutations enforce strict least-privilege defaults across local and remote executors. Untrusted external fork Pull Requests and unpinned cross-repository references fail closed before step execution.

- Enforced single-lease `WALLY_ID_TOKEN_REQUEST_URL` and `WALLY_ID_TOKEN_REQUEST_TOKEN` pass-through in C11 `wally-step-helper` strictly for `"id_token": "write"` steps, blocking OIDC token issuance and dynamic `.wally.child.json` emission on untrusted external fork Pull Requests (`403 FORK_OIDC_FORBIDDEN` / `FORK_DYNAMIC_STEPS_FORBIDDEN`).
- Rejected unpinned mutable branch refs on cross-repository reusable workflows (`422 UNPINNED_REUSABLE_WORKFLOW_REF`) and isolated vault secrets by default (`secrets: []`), restricting `"secrets": "inherit"` to same-organization calls (`403 CROSS_ORG_SECRET_INHERIT_FORBIDDEN`).

### [1.0.0] - 2026-12-31

Introduces Stateless Active-Active Ultra-Scale Cluster HA (`WALLY_STORAGE_DRIVER=dets | postgres`) over monthly partitioned PostgreSQL 16 tables and PgBouncer transaction pooling (`Issues #1..#6, #12`). Operators can migrate existing `DETS` state in one verified command without decrypting vault ciphertexts, offload binary artifacts and L2 `.tar.gz` build caches directly to S3 via 5-minute SigV4 Pre-Signed URLs, autoscale single-job `--once` pods with KEDA `ScaledJob`, and read full English/Portuguese architecture and visual connector guides.

#### Added

All new endpoints and compiler extensions preserve backward compatibility with `v0.9.0` and `v1.0.0` `.wally.json` definitions. Existing HTTP Pull Lease runners and static DAG steps continue operating without configuration changes.

- `WallyWest.Storage` dual-mode adapter port and `WallyWest.Storage.Postgres` driver over PostgreSQL 16 (`wally_pipelines`, monthly partitioned `wally_triggers`, `wally_jobs`, and `wally_audit_events`, atomic `FOR UPDATE SKIP LOCKED` claims, GIN `runs_on` index, and `WALLY_DATABASE_PREPARE=unnamed` for PgBouncer `:6432`) alongside lossless `WallyWest.Storage.Migrator` (`POST /api/v1/system/storage/migrate` and `./bin/wally storage migrate [--offline]`) (`Issue #2`).
- `O(1)`/`:ordered_set` secondary `ETS` hot-path indexes (`:wally_ready_jobs_ets`, `:wally_trigger_jobs_ets`, `:wally_running_runner_jobs_ets`, `:wally_runner_tokens_ets`) and `15 s` batched runner heartbeat writes (`Issue #1`).
- `WallyWest.PubSub` cross-pod SSE log fan-out (`<= 4 KiB` frames over `LISTEN/NOTIFY` with `wally_pubsub_overflow` spill and bounded per-pod `ETS` ring buffers, zero SQL row updates per log line) plus `< 20 ms` cache invalidation and `WallyWest.ClusterLease` fenced distributed schedulers (`< 5 s` failover) (`Issue #3`).
- Direct Pre-Signed S3 Data Plane (`ArtifactS3.presign_url` pure-Elixir SigV4 URLs with `TTL <= 300 s`, `/artifacts/presign` + `/commit`, `307` presigned download redirects, `64 KiB` chunked streaming, and `0 MB` controller RAM buffering) (`Issue #4`).
- Two-Tier content-addressable build cache (`WallyWest.Cache`, L1 local disk + L2 S3 `cache/<pipeline_id>/<scope_slug>/<hash>.tar.gz` via `/cache/presign` and `/cache/commit`, exposing Prometheus hit/miss counters) (`Issue #5`).
- Queue-driven single-job ephemeral runner mode (`WALLY_RUNNER_ONCE=true` / `--once`, `WALLY_RUNNER_IDLE_TIMEOUT_MS`, `GET /api/v1/runners/autoscaler/demand`), `docker-compose.cluster.yml`, and `PodSecurity: restricted` Kubernetes manifests with KEDA `ScaledJob` (`0..100` pods) in `k8s/cluster-ha/` (`Issue #6`).
- Bilingual `docs/en/ARCHITECTURE.md` + `docs/ARCHITECTURE.md`, bilingual `CHANGELOG.md`, updated `v1.0..v1.2` roadmap matrix, and localized step-by-step Studio screenshots for Azure DevOps and Bitbucket connectors (`conector-azure-devops-{en,pt}.png`, `conector-bitbucket-{en,pt}.png`) (`Issue #12`).

#### Security

Workload OIDC tokens and dynamic DAG mutations enforce strict least-privilege defaults across local and remote executors. Untrusted external fork Pull Requests and unpinned cross-repository references fail closed before step execution.

- Preserved opaque `AES-256-GCM` ciphertext envelopes during `DETS -> PostgreSQL 16` migration without plaintext decryption, sealed `plugin-sts-keys.json` under `HKDF-SHA256` + `AES-256-GCM`, removed S3 credentials from remote runner nodes, and blocked L2 build-cache writes from `merge_request` runs (`403`) with anti-traversal tar extraction checks.

### [0.9.0] - 2026-12-29

First official stable release. Consolidates the CI/CD-First Plugin SDK v1 unification (`ADR-119 Amendment E-20`, retiring Layer 0 Backstage and removing over `4,160` net LOC), ships 3 bundled zero-daemon Layer 1 `.tgz` plugins (`100% disabled` on Day 0 with `pin_to_menu: false` and `runs:artifacts:read`), enforces strict `:verify_peer` outbound TLS and Salus IAM `v1.2.1` Post-Quantum S2S formats, encrypts plugin `webhook_secret` values at rest under `AES-256-GCM`, and adds automated multi-arch (`linux/amd64` + `linux/arm64`) GHCR publishing in `.github/workflows/release.yml`.

#### Breaking Changes

- Removed `WallyWest.Extensions`, `/api/v1/extensions*`, `extensions.json` from hot backups, the `wally://catalog/extensions` MCP resource (leaving 4 `wally://*` resource families), and `wally extensions|dashboards` CLI subcommands in favor of unified `.tgz` packages (`wally-plugin.json` v1) at `#/plugins`. Supervision trees standardized at `16` domain children + `Bandit` (`WALLY_ROLE=all`) and `13` domain children + `Bandit` (`WALLY_ROLE=controller`).

#### Added

All new endpoints and compiler extensions preserve backward compatibility with `v0.9.0` and `v1.0.0` `.wally.json` definitions. Existing HTTP Pull Lease runners and static DAG steps continue operating without configuration changes.

- Three SHA-256 verified Layer 1 zero-daemon bundled plugins in `priv/bundled-plugins/*.tgz` (`artifact-inspector`, `dora-delivery`, `finops-estimator`), seeded as `disabled` on first boot (`GET /api/v1/plugin-packages/catalog`, `POST /api/v1/plugin-packages/catalog/:id/install`, `wally plugin-packages catalog | install-bundled`).
- Closed `runs:artifacts:read` permission (enforcing pipeline ACL and `X-Wally-On-Behalf-Of` on `plugin_key` requests) and `pin_to_menu: false` default sidebar protection.
- Post-Quantum S2S token suites (`Ed25519+ML-DSA-65`, RFC 10073 `MLDSA65-Ed25519-SHA512`, pure `ML-DSA-65`) with Salus IAM `v1.2.1`, guide `07-acoplamento-salus-iam-pqc.md`, and multi-arch `linux/amd64` + `linux/arm64` `.github/workflows/release.yml` workflow.

#### Security

Workload OIDC tokens and dynamic DAG mutations enforce strict least-privilege defaults across local and remote executors. Untrusted external fork Pull Requests and unpinned cross-repository references fail closed before step execution.

- Enabled strict `:verify_peer` + SNI + wildcard SAN TLS certificate verification across `Salus`, `GenericOidc`, `GitlabApi`, and `CommitStatus` (honoring `WALLY_SALUS_CACERTFILE`), encrypted Layer 2 `webhook_secret` / `webhook_secret_prev` in `plugins.json` under `AES-256-GCM` + contextual AAD, and locked `epmd` to loopback.

### [0.8.0] - 2026-12-27

- Added Layered Plugin SDK (`WallyWest.PluginHost`, `PluginEvents`, `PluginTaskSupervisor`, Layer 1 `sandbox="allow-scripts"` iframes over `MessageChannel`, Layer 2 IP-pinned `/api/v1/x/<id>/*` gateway with 60-second Ed25519 STS JWTs + JWKS, `wally_plg_` keys + OBO, and `examples/plugins/cost-explorer/`).
- Applied fail-closed RBAC hardening across `/api/v1` (Bearer JWTs with `roles == []` return `403 FORBIDDEN`; standalone `wally:api` grants `:read` only).

### [0.7.0] - 2026-12-27

- Expanded `WallyWest.Mcp` (`#/mcp`, `GET/PUT /api/v1/mcp/config`) to `14` tools governed by 3 concentric rings (`WALLY_MCP_MODE=read_only|author_only|full` + `WALLY_MCP_MODE_LOCKED`) with Segregation of Duties (`forbid_trigger_author`) on `wally_trigger_run` and `wally_decide_approval`.
- Dedicated Studio `Templates & Actions` modal for the 6 offline-first `.wally.json` blueprints and 6 typed Step Actions (`WALLY_INPUT_*`).

### [0.6.0] - 2026-12-27

- Introduced typed Step Actions (`WallyWest.Plugins`, `POST/GET /api/v1/plugins*`, `422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN`), embedded stateless Streamable HTTP `2025-03-26` + `stdio` MCP server (`POST /api/v1/mcp`, `./bin/wally mcp`), and offline-first Pipeline Marketplace (`WallyWest.Marketplace`).

### [0.5.0] - 2026-12-27

- Shipped outbound `WallyWest.ScmPoller` (`If-None-Match` `ETag`/`304` zero-port LAN/NAT auto-sync), on-demand `POST /api/v1/pipelines/:id/sync`, strict contract field validation (`422 UNKNOWN_PIPELINE_FIELD` / `UNKNOWN_STEP_FIELD`), JSONC support, unified `/bin/sh -e` sessions, `./bin/wally` CLI, fail-closed `/ready`, atomic `.tgz` hot backups, `WALLY_MASTER_KEY_PREVIOUS` vault rekeying, `k8s/00..05-*.yaml` (`PodSecurity: restricted`), and zero-DNS `O(1)` `/health`.

### [0.4.0] - 2026-12-23

- Delivered Pluggable IAM (`Salus IAM PQC`, `GenericOidc` `EdDSA`/`RS256`, `LocalBearer`), runtime-toggleable Web Console (`WALLY_FRONTEND_ENABLED`, `/api/v1/system/ui` with anti-lockout guard), and `WALLY_ROLE=all|controller|runner` remote fleets over HTTP Pull Lease with monotonic `lease_epoch` fencing and `runs_on` affinity.

### [0.3.0] - 2026-12-22

- Added `.wally.json` Pipeline-as-Code, `:443` SNI-inspected `WallyWest.EgressProxy` (`network: "egress"`), lockfile build cache, `push`/`merge_request`/`tag` classifiers (`FORK_MR_BLOCKED`), IANA cron schedules, `file`/`ssh_key` `0600` secrets, concurrency groups, step retries, typed parameters, SoD approval gates, JUnit XML parsing, immutable templates, `on.pipeline` chaining, `--internal` OCI `services`, S3/MinIO SHA-256 artifacts, `audit.jsonl`, and per-pipeline ACLs.

### [0.2.0] - 2026-12-20

- Initial Headless API-only mode (`WALLY_SERVE_UI=false`), ephemeral OCI container steps via Podman/Docker, Prometheus `/metrics`, real-time SSE event streaming, and encrypted outbound notifications.

---

## Português (PT-BR)

Todas as alterações relevantes do Wally West são documentadas neste arquivo. O formato segue [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/) e o projeto adota [Versionamento Semântico](https://semver.org/lang/pt-BR/).

### [1.2.2] - 2027-01-02

Introduz o padrão ergonômico JSON-nativo do `.wally.json`, propagação estruturada de outputs entre jobs via `$WALLY_OUTPUT`, filtros declarativos `when`, a Step Action `aks-deploy@1` e o formatador canônico `./bin/wally fmt` (`Issue #15`). Desenvolvedores passam a escrever esteiras cloud multi-estágio sem cascatas de barras e aspas escapadas, mantendo compatibilidade integral e mesmo `definition_hash` com manifestos `steps` + `commands` existentes.

#### Adicionado

- Mapa ordenado `jobs` (`"jobs": { "<key>": { ... } }` com preservação da ordem visual via `Jason.OrderedObject`, fallback topológico determinístico de Kahn em mapas comuns e `name` opcional assumindo a chave do job) e mapa enxuto `inputs` (`options` / `choices`, `default`, `type`, `required`, `description`) com matching flexível de chaves no disparo (`Issue #15`).
- Campo `run` sem escape de aspas aceitando string, lista de comandos, vetores `argv` com quoting POSIX seguro (preservando expansão de `$VAR` / `${VAR}` sem *word-splitting*) e objetos `{ "script", "args" }` vinculando `$1..$N` via `set --`, além de `workdir` relativo nos modos `exec` e `oci` (`-w /workspace/<workdir>`) (`Issue #15`).
- Captura `$WALLY_OUTPUT` `0600` por step (`chave=valor` e blocos multilinha `chave<<EOF` até `64 KiB` em runners locais e remotos) propagada aos dependentes via `${outputs.<job>.<chave>}` e `WALLY_OUT_<JOB>_<CHAVE>`, somada a 11 variáveis nativas de contexto `WALLY_*` (`WALLY_PIPELINE`, `WALLY_RUN_ID`, `WALLY_STEP_KEY`, `WALLY_EVENT`, `WALLY_REPO`, `WALLY_SHA`, `WALLY_SHORT_SHA`, `WALLY_BRANCH`, `WALLY_BASE_BRANCH`, `WALLY_PR_MERGED`, `WALLY_TAG`) (`Issue #15`).
- Objeto declarativo `when` (`status`, `event`, `branch`, `tag`, `env`, `outputs`) marcando jobs fora do critério como `"skipped"` sem ocupar slots de runner, além da Step Action nativa `aks-deploy@1` (`az aks get-credentials`, `kubelogin`, `envsubst`, `kubectl apply` + `kubectl rollout status`) (`Issue #15`).
- Formatador canônico de `.wally.json` limpo em `POST /api/v1/pipelines/format`, no Studio (`Formatar .wally.json limpo`) e na CLI offline `./bin/wally fmt [arquivo|-] [--write|-w] [--steps] [--check]` (`Issue #15`).

#### Corrigido

- Substituído o scan `O(N)` da tabela ETS de jobs em `ets_running_counts_by_workspace/1` pelo índice secundário `:wally_running_workspace_jobs_ets` em `O(running)`, mantendo claims de runner sob Weighted Fair-Queueing (`WFQ`) abaixo de `1 ms` mesmo com grandes históricos terminais.

#### Segurança

- Validação anti-symlink segmento a segmento via `File.lstat` e bloqueio de `..` em `workdir`, zero injeção de shell em vetores `argv` e argumentos posicionais de `{ "script", "args" }`, redação automática de segredos do cofre nos valores capturados em `$WALLY_OUTPUT` e remoção de `.wally_step_output` antes do empacotamento de artefatos (`Issue #15`).

### [1.2.1] - 2027-01-01

Adiciona o auto-instalador de runners remotos em 1 comando (`GET /install-runner.sh`), distribuição local de pacotes multi-arch pelo controlador (`/runners/dist/*`) e abas multi-modo no modal de registro em `#/queue` (`Issue #14`). Operadores passam a conectar servidores Linux físicos, VMs, nós Proxmox VE ou containers Docker/Podman copiando e colando um único comando, sem extração manual prévia.

#### Adicionado

- Auto-instalador stateless em Bash em `GET /install-runner.sh` (`GET /api/v1/runners/install.sh`) com zero credenciais na URL, execução direta como `root` em hosts sem `sudo`, auto-elevação via `sudo env` para usuários comuns (compatível com `Defaults env_reset`), ativação da unit `wally-runner.service` no `systemd`, fallback `setsid`/`setpriv`, verificação do handshake `runner.ready` e script `/opt/wally-runner/uninstall.sh` (`Issue #14`).
- Rotas locais de distribuição multi-arch (`GET /runners/dist/manifest.json`, `GET /runners/dist/manifest.txt` e `GET /runners/dist/:filename` em chunks de `64 KiB` com `x-wally-sha256`), materializando sob demanda um pacote limpo `wally-west-<ver>-linux-<arch>-<libc>.tar.gz` a partir do próprio release OTP do controlador em `WALLY_RUNNER_DIST_DIR` (sem `COOKIE`, `var/`, `tmp/`, `*.dets` ou `.env`) (`Issue #14`).
- Objeto `install_commands` (`linux`, `docker`, `podman`, `binary`) em `POST /api/v1/runners` e `POST /api/v1/runners/enroll`, integrado às abas de cópia em 1 clique do modal `Runner Registrado` em `#/queue` (`Issue #14`).

#### Corrigido

- Corrigido o comando de conexão de runners remotos em `#/queue`, que antes apontava para `/app/bin/wally_west start` (inexistente fora da imagem OCI), e removido o prefixo `+` duplicado no botão `+ Conectar Runner` (`Issue #14`).

#### Segurança

- Isolamento não-root em duas camadas nos runners Linux nativos (`User=wally` para o daemon BEAM com `RELEASE_DISTRIBUTION=none` e `0` portas TCP abertas, `/etc/wally-west/runner.env` em `0600 root:root`, `COOKIE` local `0400` inédito e `/usr/local/bin/wally-step-helper` em `04750 root:wally` isolando os steps em `wally-step`) (`Issue #14`).

### [1.2.0] - 2026-12-31

Entrega Governança Multi-Tenant, Supply Chain OCI/Ed25519 do Plugin SDK v1.0 e Simulação Pre-Flight no MCP (`Issues #10, #11`). Clusters compartilhados passam a contar com Workspaces isolados sob escalonamento Weighted Fair-Queueing (`WFQ`), Ambientes Protegidos de Deploy com allowlist de branches, janelas de freeze e ledger de 50 deploys, pull de plugins OCI pinados por `@sha256:` com verificação Ed25519 pré-extração, KV `plugin:storage` com cotas e CAS por `etag`, notificações SSE proativas no MCP e a tool dry-run `wally_simulate_dag` (`34/34` guias bilíngues em `#/docs`).

#### Adicionado

- Workspaces Multi-Tenant (`WallyWest.Workspaces`, workspace `default` transparente no Dia 0, `/api/v1/workspaces/:slug/*`, `X-Wally-Workspace`, scheduler Start-Time Weighted Fair-Queueing com prioridades `critical-hotfix`, `normal` e `batch-nightly`, `max_concurrent_slots`, cota mensal FinOps `monthly_minutes_quota`, política `shared | dedicated` de runners e mapeamento nativo a tuplas Salus IAM Zanzibar `workspace:<slug>#<relation>@user:<id>` + grupos OIDC) (`Issue #10`).
- Ambientes Protegidos de Deploy (`WallyWest.Environments`, globs `allowed_branches`, janelas de congelamento `locked` / `freeze_until`, `cooldown_seconds` pós-deploy, enriquecimento automático de gate SoD com `forbid_trigger_author: true` e ledger dos últimos `50` deploys rastreando `active_deployment` e `rollback_revision`) (`Issue #10`).
- Pull OCI Distribution Spec v2 de pacotes de plugins (`WallyWest.PluginOci.pull_package_tarball/2` e `PluginHost.install_from_oci/2` para `oci://<registry>/<repo>[:<tag>]@sha256:<64-hex>` até `16 MiB` com challenge `WWW-Authenticate: Bearer` e `WALLY_PLUGIN_OCI_AUTH`) somado à verificação criptográfica Ed25519 pré-extração (`WALLY_PLUGIN_TRUSTED_PUBKEYS`, `WALLY_PLUGIN_REQUIRE_SIGNATURE`, `org.wallywest.plugin.signature.ed25519`) (`Issue #11`).
- Armazenamento Key-Value isolado por plugin (`WallyWest.PluginStorage`, permissão `plugin:storage`, `<= 1 MiB` por chave, `<= 32 MiB` por plugin, CAS otimista via `etag` `If-Match` / `If-None-Match: *` -> `412`, persistência dual `:dets` `0600` + PostgreSQL `wally_plugin_kv` transacional e purga automática no `uninstall`) e escopo RBAC dedicado `wally:plugins:install` (`Issue #11`).
- Streaming SSE proativo no MCP em `GET /api/v1/mcp` (`Accept: text/event-stream`, emitindo `notifications/wally/run_status` e `notifications/wally/gate_waiting` filtradas pela ACL) e 15ª tool MCP `wally_simulate_dag` (`min_mode: "read_only"`, calculando `waves` topológicas, `matrix_groups`, caminho crítico histórico `critical_path_p50_ms` / `critical_path_p95_ms`, `unmatched_runs_on` e `estimated_cost_usd`) (`Issue #11`).
- Novo guia bilíngue `workspaces-ambientes-protegidos-e-fair-share` e atualização dos guias de Plugin SDK, MCP e Roadmap em inglês e português (`34/34` artigos em paridade no manifesto).

#### Segurança

- Vinculação criptográfica dos segredos `AES-256-GCM` ao `workspace_id` via AAD contextual impedindo transplante de ciphertexts entre tenants, anti-enumeração `404` em workspaces não autorizados, recusa de referências `oci://` sem digest pinado (`422 unpinned_oci_digest`) e de destinos SSRF (`169.254.169.254`/loopback/RFC1918 salvo `WALLY_PLUGIN_OCI_ALLOW_PRIVATE_REGISTRIES`), e validação Ed25519 antes de inflar qualquer byte do tarball `.tgz`.

### [1.1.0] - 2026-12-31

Entrega a onda de Frota Elástica, Supply Chain Zero-Secret e Compilador DAG Dinâmico (`Issues #7, #8, #9`). Workers remotos passam a operar sobre canal persistente multiplexado WebSocket com backpressure de logs por créditos, enquanto as pipelines ganham provedor nativo OIDC Workload Identity (`RS256` + `EdDSA`) com assinatura keyless Cosign e proveniência SLSA Nível 3, compilador declarativo `strategy.matrix`, subgrafos dinâmicos `.wally.child.json`, workflows reutilizáveis cross-repo pinados por tag/SHA e federação read-only de catálogos `wally-marketplace.json` (`33/33` guias bilíngues em `#/docs`).

#### Adicionado

- Canal persistente multiplexado WebSocket `GET /api/v1/runners/stream` para workers `WALLY_ROLE=runner` (`Authorization: Bearer wally_rnr_*`) sobre Bandit/ThousandIsland, com notificação push `job.available` via `WallyWest.PubSub` (despacho `< 15 ms`, claim remoto `< 20 ms` p95), entrega instantânea de `lease.cancel` (`< 100 ms` até `SIGTERM` no PGID remoto), controle de fluxo de `stdout` por créditos (`log.credit`), reconexão exponencial com jitter durante rolling restarts e fallback transparente para HTTP Pull Lease atrás de proxies restritivos (`Issue #7`).
- Emissor nativo OIDC Workload Identity (`WALLY_OIDC_ISSUER_URL`), expondo `GET /.well-known/openid-configuration`, JWKS dedicado de workloads em `GET /.well-known/jwks.json` (chaves `RS256` RSA-2048 e `EdDSA` Ed25519 isoladas do `PluginSts`, com overlap de `kid` na rotação) e `GET /api/v1/oidc/token?audience=<aud>` emitindo JWTs de `300 s` com `sub` `repo:<provider>/<owner>/<repo>:ref:<ref>:environment:<env>` para steps com opt-in `"id_token": "write"` (`Issue #8`).
- Step Action oficial `cosign-attest@1` e assinatura keyless Sigstore Cosign com atestados SLSA Build Level 3 / SBOM CycloneDX para as imagens multi-arch (`linux/amd64` + `linux/arm64`) no `.github/workflows/release.yml` (`Issue #8`).
- Compilador declarativo `strategy.matrix` (`matrix`, `include`, `exclude`, `fail_fast`, `max_parallel`) com injeção tipada `WALLY_MATRIX_<UPPER_KEY>`, teto anti-explosão cartesiana de `256` células (`WALLY_MAX_MATRIX_CELLS`) e fan-in automático em `needs` (`Issue #9`).
- Geração limitada de DAGs filhos dinâmicos para monorepos (`"allow_dynamic_steps": true` emitindo `.wally.child.json` validado em runtime sob `max_depth: 2` e orçamento global de `500` steps por run via `WALLY_MAX_RUN_STEPS`) (`Issue #9`).
- Workflows reutilizáveis cross-repo pinados por tag ou SHA de 40 caracteres (`"uses": "<provider>:<owner>/<repo>/<path>@<tag-ou-sha40>"`) via conectores `Contents: Read-only`, além de federação read-only de catálogos organizacionais `wally-marketplace.json` em `/api/v1/marketplace/catalogs` (`Issue #9`).
- Novos guias bilíngues `oidc-workload-identity-aws-gcp-azure-vault` e `matrix-dags-dinamicos-e-workflows-reusaveis` em inglês e português (`33/33` artigos em paridade no manifesto).

#### Segurança

- Pass-through restrito de `WALLY_ID_TOKEN_REQUEST_URL` e `WALLY_ID_TOKEN_REQUEST_TOKEN` no binário C11 `wally-step-helper` exclusivamente para leases com `"id_token": "write"`, bloqueando emissão OIDC e steps dinâmicos `.wally.child.json` em Pull Requests de forks externos (`403 FORK_OIDC_FORBIDDEN` / `FORK_DYNAMIC_STEPS_FORBIDDEN`).
- Recusa de referências mutáveis de branch em workflows reutilizáveis cross-repo (`422 UNPINNED_REUSABLE_WORKFLOW_REF`) e isolamento padrão de segredos (`secrets: []`), restringindo `"secrets": "inherit"` à mesma organização SCM (`403 CROSS_ORG_SECRET_INHERIT_FORBIDDEN`).

### [1.0.0] - 2026-12-31

Introduz o modo Cluster HA Stateless Ativo-Ativo (`WALLY_STORAGE_DRIVER=dets | postgres`) sobre tabelas PostgreSQL 16 particionadas por mês e PgBouncer em modo transacional (`Issues #1..#6, #12`). Operadores migram o estado `DETS` em um único comando sem decifrar segredos do cofre, descarregam artefatos e cache L2 `.tar.gz` direto para o S3 via URLs SigV4 pré-assinadas de `5 min`, escalam pods efêmeros `--once` via KEDA `ScaledJob` e contam com paridade bilíngue integral de arquitetura, changelog e guias visuais.

#### Adicionado

- Porta dual-mode `WallyWest.Storage` e driver `WallyWest.Storage.Postgres` sobre PostgreSQL 16 (`wally_pipelines`, `wally_triggers`, `wally_jobs` e `wally_audit_events` particionadas por mês, claims atômicos `FOR UPDATE SKIP LOCKED`, índice GIN `runs_on` e `WALLY_DATABASE_PREPARE=unnamed` para PgBouncer `:6432`) junto do migrador lossless `WallyWest.Storage.Migrator` (`POST /api/v1/system/storage/migrate` e `./bin/wally storage migrate [--offline]`) (`Issue #2`).
- Índices secundários `O(1)`/`:ordered_set` em `ETS` (`:wally_ready_jobs_ets`, `:wally_trigger_jobs_ets`, `:wally_running_runner_jobs_ets`, `:wally_runner_tokens_ets`) e coalescência de `15 s` em batimentos de runners (`Issue #1`).
- Fan-out SSE multi-pod `WallyWest.PubSub` (`<= 4 KiB` via `LISTEN/NOTIFY` com overflow em `wally_pubsub_overflow` e ring buffer `ETS` por pod, zero `UPDATE` SQL por linha de log), invalidação de cache `< 20 ms` e schedulers distribuídos com fencing `WallyWest.ClusterLease` (failover `< 5 s`) (`Issue #3`).
- Direct Pre-Signed S3 Data Plane (`ArtifactS3.presign_url` SigV4 em Elixir puro com `TTL <= 300 s`, `/artifacts/presign` + `/commit`, redirecionamento `307` pré-assinado para downloads, streaming em blocos de `64 KiB` e `0 MB` de buffer na RAM do controlador) (`Issue #4`).
- Cache distribuído de build em duas camadas (`WallyWest.Cache`, disco local L1 + S3 L2 `cache/<pipeline_id>/<scope_slug>/<hash>.tar.gz` via `/cache/presign` e `/cache/commit`, com contadores Prometheus de hit/miss) (`Issue #5`).
- Modo efêmero single-job orientado a fila para runners (`WALLY_RUNNER_ONCE=true` / `--once`, `WALLY_RUNNER_IDLE_TIMEOUT_MS`, `GET /api/v1/runners/autoscaler/demand`), stack `docker-compose.cluster.yml` e manifestos Kubernetes `PodSecurity: restricted` com KEDA `ScaledJob` (`0..100` pods) em `k8s/cluster-ha/` (`Issue #6`).
- Paridade bilíngue `docs/en/ARCHITECTURE.md` + `docs/ARCHITECTURE.md`, `CHANGELOG.md` bilíngue (`EN -> PT`), matriz sincronizada do roadmap `v1.0..v1.2` e capturas passo a passo localizadas para os conectores Azure DevOps e Bitbucket (`conector-azure-devops-{en,pt}.png`, `conector-bitbucket-{en,pt}.png`) (`Issue #12`).

#### Segurança

- Preservação opaca dos envelopes `AES-256-GCM` durante a migração `DETS -> PostgreSQL 16` sem decifrar segredos em texto claro, selagem de `plugin-sts-keys.json` com `HKDF-SHA256` + `AES-256-GCM`, eliminação de credenciais S3 nos runners remotos e bloqueio `403` contra gravação de cache L2 em `merge_request` com extração tar anti-traversal.

### [0.9.0] - 2026-12-29

Primeira release estável oficial. Consolida a unificação CI/CD-First do Plugin SDK v1 (`ADR-119 Emenda E-20`, aposentando a Camada 0 Backstage com remoção líquida superior a `4.160` LOC), embarca `3` plugins nativos Camada 1 zero-daemon em `priv/bundled-plugins/*.tgz` (`100% disabled` no Dia 0 com `pin_to_menu: false` e `runs:artifacts:read`), impõe verificação TLS `:verify_peer` estrita e formatos S2S pós-quânticos no Salus IAM `v1.2.1`, cifra `webhook_secret` de plugins em repouso sob `AES-256-GCM` e adiciona publicação multi-arch (`linux/amd64` + `linux/arm64`) no GHCR em `.github/workflows/release.yml`.

#### Breaking Changes

- Removidos `WallyWest.Extensions`, `/api/v1/extensions*`, `extensions.json` do hot-backup, o resource MCP `wally://catalog/extensions` (mantendo `4` famílias `wally://*`) e o subcomando `wally extensions|dashboards`, unificando a extensibilidade no formato `.tgz` (`wally-plugin.json` v1) em `#/plugins`. Árvore OTP padronizada em `16` filhos de domínio + `Bandit` (`WALLY_ROLE=all`) e `13` filhos + `Bandit` (`WALLY_ROLE=controller`).

#### Adicionado

- Três pacotes Camada 1 zero-daemon verificados por SHA-256 em `priv/bundled-plugins/*.tgz` (`artifact-inspector`, `dora-delivery` e `finops-estimator`), pré-instalados em estado `disabled` no primeiro boot (`GET /api/v1/plugin-packages/catalog`, `POST /api/v1/plugin-packages/catalog/:id/install` e `wally plugin-packages catalog | install-bundled`).
- Permissão fechada `runs:artifacts:read` (respeitando ACL por pipeline e `X-Wally-On-Behalf-Of` em chamadas `plugin_key`) e proteção padrão da barra lateral `pin_to_menu: false`.
- Suítes S2S pós-quânticas (`Ed25519+ML-DSA-65`, RFC 10073 `MLDSA65-Ed25519-SHA512` e `ML-DSA-65` pura) integradas ao Salus IAM `v1.2.1`, guia `07-acoplamento-salus-iam-pqc.md` e workflow multi-arch `linux/amd64` + `linux/arm64` `.github/workflows/release.yml`.

#### Segurança

- Validação TLS `:verify_peer` + SNI + wildcard SAN em `Salus`, `GenericOidc`, `GitlabApi` e `CommitStatus` (suportando `WALLY_SALUS_CACERTFILE`), criptografia `AES-256-GCM` + AAD contextual para `webhook_secret` / `webhook_secret_prev` em `plugins.json` e bind de `epmd` restrito a loopback.

### [0.8.0] - 2026-12-27

- Introduzido o SDK de Plugins em Camadas (`WallyWest.PluginHost`, `PluginEvents`, `PluginTaskSupervisor`, Camada 1 `sandbox="allow-scripts"` via `MessageChannel`, Camada 2 gateway IP-pinned `/api/v1/x/<id>/*` com STS Ed25519 de 60 s + JWKS, chaves `wally_plg_` + OBO e `examples/plugins/cost-explorer/`).
- Aplicado hardening RBAC fail-closed em `/api/v1` (Bearer JWTs com `roles == []` retornam `403 FORBIDDEN`; `wally:api` isolado concede apenas `:read`).

### [0.7.0] - 2026-12-27

- Expandido `WallyWest.Mcp` (`#/mcp`, `GET/PUT /api/v1/mcp/config`) para `14` tools governadas por 3 anéis (`WALLY_MCP_MODE=read_only|author_only|full` + `WALLY_MCP_MODE_LOCKED`) com Segregação de Funções (`forbid_trigger_author`) em `wally_trigger_run` e `wally_decide_approval`.
- Dedicado o modal `Modelos & Actions` no Studio aos 6 blueprints `.wally.json` offline-first e 6 Step Actions tipados (`WALLY_INPUT_*`).

### [0.6.0] - 2026-12-27

- Adicionados Step Actions tipados (`WallyWest.Plugins`, `POST/GET /api/v1/plugins*`, `422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN`), servidor MCP Streamable HTTP `2025-03-26` + `stdio` (`POST /api/v1/mcp`, `./bin/wally mcp`) e Marketplace Offline-First (`WallyWest.Marketplace`).

### [0.5.0] - 2026-12-27

- Entregues auto-sync outbound `WallyWest.ScmPoller` (`If-None-Match` `ETag`/`304` em LAN/NAT), sync sob demanda `POST /api/v1/pipelines/:id/sync`, validação estrita de chaves (`422 UNKNOWN_PIPELINE_FIELD` / `UNKNOWN_STEP_FIELD`), JSONC nativo, sessão `/bin/sh -e` unificada, CLI `./bin/wally`, `/ready` fail-closed, hot-backup `.tgz`, rotação `WALLY_MASTER_KEY_PREVIOUS`, manifestos `k8s/00..05-*.yaml` (`PodSecurity: restricted`) e `/health` `O(1)` zero-DNS.

### [0.4.0] - 2026-12-23

- Entregues IAM Plugável (`Salus IAM PQC`, `GenericOidc` `EdDSA`/`RS256`, `LocalBearer`), Console Web ativável em runtime (`WALLY_FRONTEND_ENABLED`, `/api/v1/system/ui` com trava anti-lockout) e frota remota `WALLY_ROLE=all|controller|runner` via HTTP Pull Lease com fencing `lease_epoch` e afinidade `runs_on`.

### [0.3.0] - 2026-12-22

- Adicionados Pipeline-as-Code `.wally.json`, `WallyWest.EgressProxy` `:443` com inspeção SNI (`network: "egress"`), cache local por lockfile, classificadores `push`/`merge_request`/`tag` (`FORK_MR_BLOCKED`), cron IANA, segredos `file`/`ssh_key` `0600`, grupos de concorrência, retry por step, parâmetros tipados, gates SoD, relatórios JUnit XML, templates imutáveis, encadeamento `on.pipeline`, `services` OCI `--internal`, artefatos S3/MinIO SHA-256, `audit.jsonl` e ACL por pipeline.

### [0.2.0] - 2026-12-20

- Operação inicial Headless API-only (`WALLY_SERVE_UI=false`), steps isolados em containers OCI via Podman/Docker, métricas Prometheus `/metrics`, streaming SSE em tempo real e notificações outbound cifradas.
