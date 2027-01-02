**Language:** English | [Português (Brasil)](README.pt-BR.md)

# Wally West: Self-Hosted Elixir/OTP CI/CD & DAG Pipeline Runner (`v1.2.2`)

[![CI](https://github.com/eriktonon/wally-west/actions/workflows/ci.yml/badge.svg)](https://github.com/eriktonon/wally-west/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/eriktonon/wally-west)](https://github.com/eriktonon/wally-west/releases/latest)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![Portal](https://img.shields.io/badge/website-wallywest.eriktonon.com-4B275F)](https://wallywest.eriktonon.com)

Wally West is a lightweight self-hosted CI/CD and DAG workflow runner built on Elixir 1.18 and Erlang/OTP 27 (`Bandit` + `Plug`), licensed under Apache-2.0. By default (`WALLY_STORAGE_DRIVER=dets`), no PostgreSQL or Redis server is required: pipeline state runs in memory (`ETS`) backed by `0600` `DETS` files on disk, with optional `.log.gz` offloading for long histories. When multi-controller failover is required, `WALLY_STORAGE_DRIVER=postgres` switches the same release to active-active stateless Cluster HA over PostgreSQL 16, PgBouncer, 5-minute SigV4 Pre-Signed S3 transfers, and KEDA `scale-to-zero` runners.

Local steps start in under `70 ms` through a small C11 privilege-drop binary (`wally-step-helper`), or inside rootless Podman/Docker containers when `image` is set. One OTP release covers single-node installs (`WALLY_ROLE=all`) as well as split `controller` and stateless WebSocket / HTTP-pull `runner` fleets, with multi-tenant workspaces, declarative `strategy.matrix` and dynamic DAGs, OIDC Workload Identity + Cosign/SLSA L3, an embedded 15-tool **Model Context Protocol (MCP)** server (`stdio` and Streamable HTTP/SSE), and optional post-quantum IAM coupling via [Salus IAM Auth](https://github.com/eriktonon/salus-iam-auth).

| Engine | External DB / Broker | Local Step Cold Start | Native MCP Server | Sandboxed UI Plugin SDK | Where Another Tool Fits Better |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Wally West (`v1.2.2`)** | Zero-SQL `ETS` + `DETS` *(default)* or PostgreSQL 16 HA | `< 70 ms` (`C11` UID drop) | 15 tools + SSE (`read_only` / `author_only` / `full`) | OCI/Ed25519 `.tgz` iframes + STS proxy (off on Day 0) | Native Windows or macOS bare-metal executors (Linux/POSIX runners only) |
| **Jenkins** | File XML (`JVM`) | Seconds (JVM agent overhead) | External community plugins | Legacy JVM/Groovy UI plugins | Legacy Groovy shared libraries and 1,800+ older plugins |
| **Drone / Woodpecker CI** | SQLite / PostgreSQL | Container cold pull/start | None built-in | External extensions | Pure container-only pipelines where every step runs in Docker |

![Live DAG Execution Graph and Forensic Log Viewer](docs/img/en-execucoes-dag-e-logs-forenses.png)

## Quickstart (Docker Compose in 60 Seconds)

You need Docker Engine `24.0+` with Compose `v2` plus `openssl` (`curl` and `jq` help for testing). The Alpine `3.25` runtime image (`0` CVEs) already bundles `bash` / `git` / `ssh` / `node` / `npm` / `jq` / `docker` CLI / `wally`.

### 1. Generate secrets and boot the node

```bash
git clone https://github.com/eriktonon/wally-west.git
cd wally-west

cp .env.example .env
MASTER_KEY="$(openssl rand -hex 32)"
ADMIN_TOKEN="$(openssl rand -hex 32)"

awk -v mk="$MASTER_KEY" -v at="$ADMIN_TOKEN" '
  /^WALLY_MASTER_KEY=/ { print "WALLY_MASTER_KEY=" mk; next }
  /^WALLY_ADMIN_TOKEN=/ { print "WALLY_ADMIN_TOKEN=" at; next }
  { print }
' .env > .env.tmp && mv .env.tmp .env
chmod 600 .env

# Pulls the pre-built multi-arch GHCR image (pass --build to compile locally)
docker compose up -d
```

If your pipelines run container steps (`"image": "alpine:3.21"`) and you do not want to mount the host `docker.sock`, boot with the mTLS `oci-dind` sidecar profile instead:

```bash
WALLY_DOCKER_HOST=tcp://wally-dind:2376 WALLY_DOCKER_TLS_VERIFY=1 \
  docker compose --profile oci-dind up -d
```

### 2. Check health and run a pipeline

Open `http://127.0.0.1:8390` in a browser or drive everything from `./bin/wally` (which reads `WALLY_ADMIN_TOKEN` from `.env` automatically). All items in a step's `commands` array share one `/bin/sh -e` session, so `cd` and exported variables carry across lines.

```bash
curl -fsS http://127.0.0.1:8390/ready

cat <<'EOF' > .wally.json
// JSONC is accepted directly (comments + trailing commas)
{
  "$schema": "http://127.0.0.1:8390/schema/wally.schema.json",
  "name": "quickstart-ci",
  "env": { "SUITE_ENV": "ci" },
  "steps": [
    {
      "key": "lint",
      "name": "Shell Session Check",
      "timeout_seconds": 60,
      "commands": [
        "BUILD_DIR=sub/work && mkdir -p \"$BUILD_DIR\" && cd \"$BUILD_DIR\"",
        "printf 'env=%s dir=%s user=%s\n' \"$SUITE_ENV\" \"$(basename \"$PWD\")\" \"$(id -un)\""
      ]
    },
    {
      "key": "test",
      "name": "Toolchain Smoke",
      "needs": ["lint"],
      "timeout_seconds": 120,
      "commands": [
        "git --version && node --version && jq --version",
        "echo tests ok"
      ]
    }
  ]
}
EOF

./bin/wally lint .wally.json
./bin/wally apply .wally.json
./bin/wally run quickstart-ci --wait
```

## Measured Overhead & Design Trade-offs

We timed the exact same Next.js 14 SSG production commit (`128` static pages / `402` npm packages / `27.9 MiB` `portal_bundle.tar.gz`) on Wally West versus a GitLab CI Docker runner:

| Measurement (Same Next.js 14 Commit) | Wally West (`i9-13900K` host) | GitLab CI Docker (`i7-14650HX` VM) | Difference |
| :--- | :--- | :--- | :--- |
| **Wall-clock time** | **`24.87 s`** *(3-step DAG)* | **`48.17 s`** *(build stage)* | **`-23.30 s`** |
| Queue, container boot & cache/artifact I/O | **`< 70 ms`** *(BEAM Port + local `$WALLY_ARTIFACTS`)* | **`20.03 s`** *(Docker boot + ZIP cache + HTTP upload)* | **`~18.3 s` (`~73%`)** |
| Raw `npm ci` + `next build` CPU/disk work | **`23.03 s`** | **`28.14 s`** | **`~6.9 s` (`~27%`)** |

Roughly `18.3 s` of that gap comes from skipping container spin-up and ZIP cache roundtrips that `npm ci` wipes anyway. The remaining `6.9 s` is simply faster bare-metal `i9-13900K` silicon versus the virtualized `i7-14650HX` guest.

### Current architectural trade-offs

Local `exec` steps drop to unprivileged `wally-step` (`uid 1001` with `PR_SET_NO_NEW_PRIVS=1`), yet still share the runner kernel and network namespace. Use `exec` for trusted internal repositories, and set `"image": "..."` (`oci` mode with `--network=none` and `--cap-drop=ALL`) whenever running untrusted code.

By default (`WALLY_STORAGE_DRIVER=dets`), skipping PostgreSQL keeps idle RAM around `55-110 MiB` and reduces backups to one atomic `.tgz` archive (`./bin/wally backup`), with the trade-off of a single controller replica (`replicas: 1`). When a deployment crosses `50%` of Erlang's `2 GiB` `DETS` ceiling or needs multi-zone controller failover, setting `WALLY_STORAGE_DRIVER=postgres` switches the same binary to Stateless Cluster HA over partitioned PostgreSQL 16 and PgBouncer (`:6432`, `prepare: :unnamed`). Existing state migrates in one command (`./bin/wally storage migrate`) without decrypting `AES-256-GCM` vault ciphertexts. Runners never receive S3 credentials: they upload artifacts and L2 `.tar.gz` build caches directly to S3/MinIO through 5-minute SigV4 Pre-Signed URLs, and scale from `0` to `100` single-job pods (`WALLY_RUNNER_ONCE=true`) via KEDA `ScaledJob` in [`k8s/cluster-ha/`](k8s/cluster-ha/) or [`docker-compose.cluster.yml`](docker-compose.cluster.yml).

Inline logs fit small installs without extra setup. Once a node passes `500` runs or `256 MiB`, enable `WALLY_TIERED_STORAGE_ENABLED=true` so finished logs move to `.log.gz` files (`~500 B` per job in `DETS`, or `~250 MB` across `500,000` retained jobs, well under Erlang's `2 GB` `DETS` file ceiling).

## Runtime Topologies (`WALLY_ROLE`) & Operational Modes

A single release image switches supervision trees at boot based on `WALLY_ROLE` and `WALLY_STORAGE_DRIVER`. Incoming `.wally.json` graphs are checked with Kahn's algorithm (up to `64` steps and depth `16`).

| Operational Mode | Storage & Control Plane | Data Plane & Compute | Deployment Stack |
| :--- | :--- | :--- | :--- |
| **1. Single-Node Zero-SQL** | `WALLY_STORAGE_DRIVER=dets` (`WALLY_ROLE=all`, `replicas: 1`) | Local `ETS` + `0600` `DETS` + embedded `< 70 ms` slots | [`docker-compose.yml`](docker-compose.yml) / [`deploy/systemd/`](deploy/systemd/) |
| **2. Single-Node + Salus IAM PQC** | `WALLY_STORAGE_DRIVER=dets` (`WALLY_ROLE=controller`) + Salus `ML-DSA-65` | Stateless remote `WALLY_ROLE=runner` fleet (`runs_on`) | [`k8s/00..05-*.yaml`](k8s/) (`StatefulSet` `replicas: 1`) |
| **3. Stateless Cluster HA** | `WALLY_STORAGE_DRIVER=postgres` (`replicas: 2..N`) + PostgreSQL 16 + PgBouncer + `LISTEN/NOTIFY` | Direct 5-min SigV4 Pre-Signed S3 (artifacts + L1/L2 `.tar.gz` cache) + KEDA `WALLY_RUNNER_ONCE=true` (`0..100`) | [`docker-compose.cluster.yml`](docker-compose.cluster.yml) / [`k8s/cluster-ha/`](k8s/cluster-ha/) |

| `WALLY_ROLE` | Supervised Processes | HTTP Port | Persistence Backend | Typical Use |
| :--- | :--- | :--- | :--- | :--- |
| `all` *(default)* | 16 domain processes + `Bandit` | `:8390` | `0600` `DETS` or PostgreSQL 16 | Single server running API, optional UI, vault, GitOps poller, and local job slots. |
| `controller` | 13+ processes + `Bandit` | `:8390` | `0600` `DETS` (`replicas: 1`) or PostgreSQL 16 (`replicas: 2..N`) | Control plane (`scheduler_slots: 0`) dispatching 100% of jobs to remote workers. |
| `runner` | 5 processes (`start_http: false`) | None | Stateless (zero DB, Vault, or S3 keys on node) | Outbound worker (`--once` or long-lived) claiming `runs_on` jobs over HTTPS Pull-Lease. |

![Dedicated Runner Fleet and Real-Time Slot Telemetry](docs/img/en-frota-runners-dedicados-e-fila.png)

```mermaid
flowchart LR
    SCM["GitLab / GitHub"] -->|"Webhook or ETag Poller (25s)"| Router["Bandit + Router (:8390)"]
    Caller["Web Console / wally CLI / MCP Client"] -->|"LocalBearer / OIDC / Salus PQC"| Router
    Router --> Auth["Auth.Provider"]
    Router --> Dispatcher["Dispatcher (Kahn DAG + runs_on)"]
    Router --> Vault["Integrations (AES-256-GCM Vault)"]
    Router --> Ext["PluginHost (#/plugins) + Mcp (#/mcp)"]
    Dispatcher --> Queue["Queue (ETS + DETS + .log.gz)"]
    Dispatcher -->|"WALLY_ROLE=all"| Proc["Local Sandbox (wally-step / OCI)"]
    Remote["Remote Fleet (WALLY_ROLE=runner)"] -->|"HTTPS Pull-Lease + SHA-256 chunks"| Router
```

To run headless behind an internal portal or purely from CLI/GitOps, set `WALLY_SERVE_UI=false` and `WALLY_COOKIE_AUTH_ENABLED=false`; static UI routes return `404` while `/api/v1/*` and `/api/v1/openapi.json` stay active.

## Pipeline-as-Code (`.wally.json`), GitOps & Forges

Store `.wally.json` (or per-service monorepo paths like `apps/billing/.wally.json`) in GitLab or GitHub using read-only repository tokens (`Contents: Read-only` / `read_repository`). Private servers behind NAT do not need inbound firewall ports: `WallyWest.ScmPoller` polls watched branches every `25 s` with `If-None-Match` (`ETag` `304` costs zero GitHub rate-limit quota when idle). When public ingress is desired, expose only `POST /api/v1/webhooks/(github|gitlab|azuredevops|bitbucket)` behind Nginx/Caddy; external fork MRs/PRs are blocked by default (`202 FORK_MR_BLOCKED`).

```jsonc
// apps/billing/.wally.json
{
  "$schema": "http://127.0.0.1:8390/schema/wally.schema.json",
  "name": "billing-service-ci",
  "runs_on": ["linux", "dedicated"],
  "on": {
    "push": ["main"],
    "merge_request": ["*"],
    "paths": ["apps/billing/**"]
  },
  "concurrency": { "group": "billing-${branch}", "cancel_in_progress": true },
  "steps": [
    {
      "key": "build",
      "name": "Test and Package",
      "timeout_seconds": 300,
      "source": { "provider": "github", "repo": "acme/monorepo", "revision": "main" },
      "cache": {
        "key_files": ["apps/billing/package-lock.json"],
        "paths": ["apps/billing/node_modules"]
      },
      "commands": [
        "cd apps/billing && npm ci --no-audit --no-fund && npm test",
        "tar -czf portal_bundle.tar.gz dist package.json"
      ],
      "paths": ["apps/billing/portal_bundle.tar.gz"]
    },
    {
      "key": "approve-prod",
      "name": "Production Gate (Four-Eyes)",
      "needs": ["build"],
      "approval": {
        "roles": ["wally:runs:approve"],
        "forbid_trigger_author": true,
        "timeout_minutes": 120
      }
    },
    {
      "key": "deploy",
      "name": "Verify Artifact",
      "needs": ["approve-prod"],
      "commands": [
        "sha256sum \"$WALLY_ARTIFACTS/build/portal_bundle.tar.gz\""
      ]
    }
  ]
}
```

## IAM, Plugins, MCP & Pipeline Templates

Authentication and extensibility stay modular so small setups remain simple:

| Capability | How It Works | Console / CLI | Guide |
| :--- | :--- | :--- | :--- |
| **Pluggable IAM** | Runs standalone with `WALLY_ADMIN_TOKEN` or standard `OIDC / JWKS` (Keycloak / Entra ID / Okta). Optional coupling with [Salus IAM Auth](https://github.com/eriktonon/salus-iam-auth) (`v1.2.1+`) adds Phantom sessions, post-quantum S2S tokens (`Ed25519+ML-DSA-65` / RFC 10073), Zanzibar workspace RBAC, and Four-Eyes `forbid_trigger_author` checks. | `#/integracoes` / `wally status` | [07. Salus IAM PQC Coupling](docs/en/04-integracoes-e-cofre/07-acoplamento-salus-iam-pqc.md) |
| **Templates, Matrix & Step Actions** | 6 offline `.wally.json` blueprints (+ read-only org catalog federation), ergonomic `jobs`/`inputs`/`run`/`when` + `$WALLY_OUTPUT` + `wally fmt`, declarative `strategy.matrix`, dynamic `.wally.child.json` DAGs, SHA-pinned cross-repo workflows, and 8 typed Step Actions (`uses: name@1`, including `cosign-attest@1` and `aks-deploy@1`). | `#/pipelines/new` / `wally marketplace` | [13. Marketplace & Step Actions](docs/en/03-guia-de-steps-e-dag/13-marketplace-e-step-actions.md) |
| **Layered Plugin SDK (`v1.0`)** | Ships **100% disabled on Day 0** (`pin_to_menu: false` keeps the sidebar clean). Supports `@sha256:`-pinned `oci://` pulls with pre-extraction Ed25519 signature checks, quota-bounded `plugin:storage` CAS KV, 3 bundled zero-daemon `.tgz` packages (`artifact-inspector`, `dora-delivery`, `finops-estimator`) inside `sandbox="allow-scripts"` iframes, and `/api/v1/x/<id>/*` Ed25519 STS + OBO proxying (`examples/plugins/cost-explorer/`). | `#/plugins` / `wally plugin-packages` | [09. Layered Plugin SDK](docs/en/04-integracoes-e-cofre/09-sdk-plugins-acoplamento-codigo.md) |
| **15-Tool MCP Server** | Streamable HTTP/SSE (`POST` & `GET /api/v1/mcp`) and `stdio` (`wally mcp`) endpoint for Claude Code, Cursor, VS Code, or Antigravity, including pre-flight `wally_simulate_dag`. Controlled by `WALLY_MCP_MODE` (`read_only` / `author_only` / `full`) without exposing vault secret values. | `#/mcp` / `wally mcp` | [08. MCP Server for LLMs](docs/en/04-integracoes-e-cofre/08-servidor-mcp-controle-llms.md) |

![Cost Explorer SDK v1 plugin running inside a sandboxed iframe](docs/img/en-plugins-sdk-cost-explorer.png)

![MCP control station with JSON-RPC probe and ring settings](docs/img/en-mcp-estacao-governanca.png)

## Production Operations & Key Environment Variables

Ready-to-apply manifests are included for Kubernetes under `PodSecurity: restricted` ([`k8s/`](k8s/) for single-node `dets` and [`k8s/cluster-ha/`](k8s/cluster-ha/) for active-active PostgreSQL + KEDA HA), Docker Compose Cluster HA ([`docker-compose.cluster.yml`](docker-compose.cluster.yml)), bare-metal Linux ([`deploy/systemd/wally-west.service`](deploy/systemd/wally-west.service)), and Prometheus ([`deploy/prometheus-alerts.yml`](deploy/prometheus-alerts.yml)). Full variable definitions live in [`.env.example`](.env.example), [Docker Compose & Variables](docs/en/02-operacao-e-deploy/instalacao-docker-compose-e-variaveis.md), and [Stateless Cluster HA & Postgres Migration](docs/en/02-operacao-e-deploy/modo-cluster-ha-postgres-s3-e-migracao.md).

| Variable | Default | Purpose |
| :--- | :--- | :--- |
| `WALLY_MASTER_KEY` | Required in `prod` | Hex secret (`>= 16` B; `openssl rand -hex 32`) keying the `AES-256-GCM` vault (`WALLY_MASTER_KEY_PREVIOUS` enables live `/api/v1/system/vault/rekey`). |
| `WALLY_ADMIN_TOKEN` | Empty | Local Bearer token (`Authorization: Bearer ...`). When unset without required IAM, admin calls are restricted to loopback/RFC1918 IPs. |
| `WALLY_ROLE` | `all` | Node mode: `all` / `controller` / `runner`. |
| `WALLY_STORAGE_DRIVER` | `dets` | Control-plane persistence: `dets` (Zero-SQL single controller) or `postgres` (stateless active-active Cluster HA). |
| `WALLY_DATABASE_URL` / `WALLY_DATABASE_DIRECT_URL` | Empty | Pooled PgBouncer `:6432` URL (`WALLY_DATABASE_PREPARE=unnamed`) and direct PostgreSQL 16 `:5432` session URL for `LISTEN/NOTIFY` (`< 20 ms`). |
| `WALLY_CONTROLLER_URL` / `WALLY_RUNNER_BOOTSTRAP_TOKEN` | Empty | Controller URL and shared secret used by `WALLY_ROLE=runner` workers for auto-enrollment (`POST /api/v1/runners/enroll`). |
| `WALLY_RUNNER_ONCE` | `false` | Runs a queue-driven single-job worker that uploads artifacts via Pre-Signed S3, deregisters, and exits `0` (for KEDA `ScaledJob`). |
| `WALLY_OCI_RUNTIME` / `WALLY_EGRESS_ALLOWLIST` | `auto` / Empty | Container runtime (`podman` or `docker`) and allowed `host:443` targets when a step sets `network: "egress"`. |
| `WALLY_SERVE_UI` / `WALLY_MCP_MODE` | `true` / `full` | Toggles the embedded web console and caps MCP mutations (`read_only` / `author_only` / `full`). |
| `WALLY_SCM_POLL_SECONDS` | `25` | Outbound GitHub/GitLab `ETag` polling interval (`0` disables). |
| `WALLY_TIERED_STORAGE_ENABLED` | `false` | Compresses completed logs to `.log.gz` and pruned runs to `.jsonl.gz` archives. |

## Documentation (`34` Bilingual Guides) & Local Verification

In UI mode, `#/docs` renders all 34 guides offline (`?lang=en` for English). You can also browse them directly in the repository:

| Track | Guides (`docs/en/`) |
| :--- | :--- |
| **1. Architecture** | [Introduction & Architecture](docs/en/01-visao-geral/introducao-e-arquitetura.md) · [OTP Supervision & Kubernetes (`docs/ARCHITECTURE.md`)](docs/ARCHITECTURE.md) |
| **2. Operations** | [Docker Compose & Variables](docs/en/02-operacao-e-deploy/instalacao-docker-compose-e-variaveis.md) · [Topologies & Kubernetes](docs/en/02-operacao-e-deploy/topologias-oneall-sem-salus-runners-e-kubernetes.md) · [Remote Runners & `runs_on`](docs/en/04-operacao-e-producao/frota-runners-remotos-e-runs-on.md) · [Tiered Storage](docs/en/02-operacao-e-deploy/armazenamento-em-camadas-historico-e-escala.md) · [Backup & Upgrade](docs/en/02-operacao-e-deploy/backup-restore-upgrade-e-rotacao.md) · [Cluster HA, Postgres & S3](docs/en/02-operacao-e-deploy/modo-cluster-ha-postgres-s3-e-migracao.md) · [Roadmap & Limits](docs/en/02-operacao-e-deploy/roadmap-limites-e-features.md) |
| **3. Steps & DAG (`01..13`)** | [Shell & OCI Steps](docs/en/03-guia-de-steps-e-dag/01-criando-pipeline-e-step-shell.md) · [SCM Checkout](docs/en/03-guia-de-steps-e-dag/02-step-checkout-scm.md) · [Conditions & `if`](docs/en/03-guia-de-steps-e-dag/03-dependencias-condicoes-if-e-continue.md) · [Manual Approvals](docs/en/03-guia-de-steps-e-dag/04-gate-aprovacao-manual.md) · [Artifacts](docs/en/03-guia-de-steps-e-dag/05-artefatos-entre-steps.md) · [Timeouts & Logs](docs/en/03-guia-de-steps-e-dag/06-timeout-cancelamento-retry-e-logs.md) · [GitOps `.wally.json`](docs/en/03-guia-de-steps-e-dag/07-pipeline-as-code-catalogo-webhook.md) · [Marketplace & Step Actions](docs/en/03-guia-de-steps-e-dag/13-marketplace-e-step-actions.md) |
| **4. Integrations & Vault (`01..09`)** | [AES-256-GCM Vault](docs/en/04-integracoes-e-cofre/01-visao-geral-cofre-aes-256-gcm.md) · [GitLab](docs/en/04-integracoes-e-cofre/02-conector-gitlab.md) · [GitHub](docs/en/04-integracoes-e-cofre/03-conector-github.md) · [Step Secrets](docs/en/04-integracoes-e-cofre/06-segredos-de-step.md) · [Salus IAM PQC Coupling](docs/en/04-integracoes-e-cofre/07-acoplamento-salus-iam-pqc.md) · [MCP Server](docs/en/04-integracoes-e-cofre/08-servidor-mcp-controle-llms.md) · [Plugin SDK](docs/en/04-integracoes-e-cofre/09-sdk-plugins-acoplamento-codigo.md) |
| **5. API & Security** | [HTTP `/api/v1` & Telemetry](docs/en/05-referencia-api-e-seguranca/contrato-http-api-v1-e-telemetria.md) · [SECURITY.md](SECURITY.md) · [CHANGELOG.md](CHANGELOG.md) |

To run the local test and static analysis suite:

```bash
bash -n bin/wally
mix deps.get
mix format --check-formatted
MIX_ENV=test mix compile --warnings-as-errors
MIX_ENV=test mix test
gcc -std=c11 -O2 -Wall -Wextra -Werror c_src/wally_step_helper.c -o /tmp/wally-step-helper
for f in frontend/app.js frontend/ui/*.js frontend/sdk/*.js; do node --check "$f"; done
```

## Contributing & License

See [CONTRIBUTING.md](CONTRIBUTING.md) for development conventions and [SECURITY.md](SECURITY.md) for private vulnerability reporting. Licensed under [Apache-2.0](LICENSE).
