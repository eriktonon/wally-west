**Language:** English | [Português (Brasil)](README.pt-BR.md)

# Wally West (`v0.9.0`)

High-speed self-hosted CI/CD and DAG automation engine built on **Elixir 1.18** and **Erlang/OTP 27** (`Bandit` + `Plug`, compatible through **Elixir 1.20 / OTP 29**), licensed under **Apache-2.0**. Wally West dispatches local pipeline steps in under `70 ms` with **Zero-SQL** persistence (`ETS` + fail-closed `0600` `DETS` + optional GZIP **Tiered Storage & Cold Archive**), **Pluggable IAM** (`LocalBearer`, generic `OIDC / JWKS`, and Post-Quantum [Salus IAM Auth](https://github.com/eriktonon/salus-iam-auth)), a **CI/CD-First Layered Plugin SDK** (`WallyWest.PluginHost` at `#/plugins`, **100% disabled on Day 0** with `pin_to_menu: false` sidebar protection, Layer 1 zero-daemon `sandbox="allow-scripts"` + `MessageChannel` frontends including 3 bundled `priv/bundled-plugins/*.tgz` extensions, and Layer 2 out-of-process backends behind `/api/v1/x/<id>/*` with 60 s Ed25519 STS + JWKS, `wally_plg_` + OBO, HMAC webhooks, and `wally plugin-packages`), a **Governed 14-Tool MCP Server** (`#/mcp`, `POST /api/v1/mcp`, `GET/PUT /api/v1/mcp/config`, and `wally mcp` with 3 `WALLY_MCP_MODE` security rings and Segregation of Duties), an **Offline-First Pipeline Marketplace & Typed Step Actions** (`WALLY_INPUT_*` with zero shell interpolation across `EKS`, `AKS`, `Node.js`, `Rust`, `Go`, and `SecOps CVE & SBOM Gate`), dual step isolation (`04750` C11 `wally-step-helper` POSIX privilege drop or rootless Podman/Docker OCI containers with an authenticated `:443`/SNI egress proxy), Multi-Forge GitOps (**GitLab & GitHub** with JSONC `.wally.json`, outbound `ETag`/`304` auto-sync behind LAN/NAT, on-demand `/sync`, monorepo `file_path`/`on.paths`, and auto-routed org/group webhooks), and distributed **HTTP Pull-Lease** runner fleets (`WALLY_ROLE=all | controller | runner` with `runs_on` affinity).

![Dedicated Runner Fleet and Real-Time Slot Telemetry](docs/img/en-frota-runners-dedicados-e-fila.png)

![Pluggable IAM Without Salus and Runtime-Toggleable Web Console](docs/img/en-iam-plugavel-sem-salus-e-headless.png)

![Live DAG Execution Graph and Forensic Log Viewer](docs/img/en-execucoes-dag-e-logs-forenses.png)

## Quick Usability & Extensibility Map (`v0.9.0`)

Extensibility, reusable authoring, and AI governance are separated across four clear domains in the Web Console and `./bin/wally` CLI:

| Operational Goal | Web Console Surface | CLI Command (`./bin/wally`) | Documentation |
| :--- | :--- | :--- | :--- |
| **Offline-first blueprints** (`EKS`, `AKS`, `Node`, `Rust`, `Go`, `SecOps`) and **typed Step Actions** (`WALLY_INPUT_*`) | `#/pipelines` or `#/pipelines/new` → **`Templates & Actions`** | `wally marketplace` / `wally plugins` *(alias `wally actions`)* | [13. Marketplace & Step Actions](docs/en/03-guia-de-steps-e-dag/13-marketplace-e-step-actions.md) |
| **Bundled zero-daemon CI/CD plugins** (SARIF/SBOM/Terraform Plan `artifact-inspector`, `dora-delivery`, `finops-estimator`, disabled on Day 0) | `#/plugins` → **`Catalog & Installed`** | `wally plugin-packages catalog` / `install-bundled` / `enable` | [09. Layered Plugin SDK (Layer 1)](docs/en/04-integracoes-e-cofre/09-sdk-plugins-acoplamento-codigo.md) |
| **Custom UI + external HTTP backend plugins** (sandboxed `iframe` + `MessageChannel` UI and out-of-process backend with Ed25519 STS/OBO) | `#/plugins` → **`Catalog & Installed`** → **`+ Install package`** | `wally plugin-packages` | [09. Layered Plugin SDK (Layer 2)](docs/en/04-integracoes-e-cofre/09-sdk-plugins-acoplamento-codigo.md) |
| **Connect LLMs & IDEs** (Claude Code, Cursor, VS Code, Antigravity) under `WALLY_MCP_MODE` rings and SoD gates | `#/mcp` (**Governance · Tools · Connect clients**) | `wally mcp` | [08. MCP Server for LLMs](docs/en/04-integracoes-e-cofre/08-servidor-mcp-controle-llms.md) |

![Cost Explorer SDK v1 plugin running inside a sandboxed iframe with live run metrics](docs/img/en-plugins-sdk-cost-explorer.png)

![MCP & AI control station with live 200 OK JSON-RPC probe and 3-ring governance](docs/img/en-mcp-estacao-governanca.png)

## Architecture & OTP Supervision Tree (`WALLY_ROLE`)

Wally West ships as a single polymorphic OTP release whose supervision tree adapts at boot according to `WALLY_ROLE` without recompilation or secondary container images. Incoming DAG definitions (JSON or JSONC with `//` and `/* */` comments) are validated topologically via Kahn's algorithm with hard bounds of `64` steps, maximum graph depth `16`, and up to `16` `runs_on` affinity tags per pipeline or step.

| Role (`WALLY_ROLE`) | Children under `WallyWest.Supervisor` | HTTP Port | `DETS` Tables (`0600`, Fail-Closed) | Operational Scope |
| :--- | :--- | :--- | :--- | :--- |
| `all` *(default)* | 16 domain processes + `Bandit` | `:8390` | `wally-west`, `wally-integrations`, `wally-runners` | Autonomous single-node engine: REST/SSE API, `AES-256-GCM` vault, CI/CD-First Plugin SDK (`PluginHost`/`PluginEvents`), 14-tool MCP server, outbound `ScmPoller`, optional web console, and embedded local executor (`< 70 ms` dispatch). |
| `controller` | 13 processes + `Bandit` | `:8390` | `wally-west`, `wally-integrations`, `wally-runners` | Dedicated control plane (`scheduler_slots: 0`) with local execution processes omitted; serves Plugin SDK and MCP, coordinates outbound `ScmPoller`, and delegates 100% of jobs to remote workers. |
| `runner` | 5 processes (`start_http: false`) | None | None (100% stateless) | Outbound worker claiming jobs over HTTPS Pull-Lease (`wally_rnr_*`), requiring no `WALLY_MASTER_KEY` and streaming SHA-256 verified artifacts. |

```mermaid
flowchart LR
    SCM["SCM Forges (GitHub, GitLab, Azure DevOps, Bitbucket)"] -->|"POST /api/v1/webhooks/:provider"| Router["Bandit + WallyWest.Router (:8390)"]
    Poller["WallyWest.ScmPoller (Outbound ETag/304 LAN/NAT)"] -->|"If-None-Match (25s)"| SCM
    Poller --> Dispatcher["WallyWest.Dispatcher (Kahn DAG + runs_on)"]
    Caller["Flash Elixir Console, MCP Agents/IDEs, Portal BFF or wally CLI"] -->|"LocalBearer / OIDC JWKS / Salus PQC"| Router
    Router --> Auth["WallyWest.Auth.Provider (LocalBearer | GenericOidc | Salus)"]
    Router --> SysUi["WallyWest.SystemUi (UI Toggle + Anti-Lockout)"]
    Router --> Plg["WallyWest.PluginHost (#/plugins SDK v1 · Layers 1 & 2 + Ed25519 STS)"]
    Router --> Mcp["WallyWest.Mcp (#/mcp 14 Tools + 4 Resources + WALLY_MCP_MODE + SoD)"]
    Router --> Dispatcher
    Router --> Vault["WallyWest.Integrations (AES-256-GCM Vault + Rekey)"]
    Plg --> Vault
    Mcp --> Dispatcher
    Dispatcher --> Queue["WallyWest.Queue (ETS + DETS 0600 + TieredStorage)"]
    Dispatcher -->|"Embedded (WALLY_ROLE=all)"| Proc["WallyWest.Proc + Sandbox (/bin/sh -e: wally-step / OCI)"]
    Remote["Remote Fleet (WALLY_ROLE=runner)"] -->|"HTTP Pull: claim + lease_epoch + SHA-256 artifacts"| Router
```

Hot-path reads run lock-free against in-memory `ETS` tables (`read_concurrency: true`) and `:persistent_term` (`O(1)`), while state mutations persist incrementally per record through `WallyWest.Store` (`schema_version: 1` with automatic boot reconciliation and fail-closed `DETS` open checks surfaced on `GET /ready`) without requiring PostgreSQL or Redis. Log streams batch disk flushes every `500 ms`, fan out live deltas via Server-Sent Events (`GET /api/v1/events`), and truncate cleanly on valid UTF-8 character boundaries (`1 MiB` default). See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the complete OTP supervision blueprint and [docs/adr/ADR-001-stack-elixir-otp.md](docs/adr/ADR-001-stack-elixir-otp.md) for the runtime trade-off analysis.

## Benchmark Breakdown: Wally West vs. GitLab CI

The exact same production commit of a static Next.js 14 SSG portal (`128` generated static pages, `44` Contentlayer documents, `402` npm packages, producing a `27.9 MiB` `portal_bundle.tar.gz` artifact) was timed across Wally West (full 3-stage DAG: Git checkout `1.02 s`, Next.js build `23.03 s`, SHA-256 bundle audit `0.76 s`) and GitLab CI's Docker executor:

| Measured Dimension (Same Next.js 14 SSG Commit) | Wally West (`i9-13900K` bare-metal) | GitLab CI Docker Runner (`i7-14650HX` Linux container) | Delta |
| :--- | :--- | :--- | :--- |
| **Total wall-clock time** | **`24.87 s`** *(full 3-stage DAG)* | **`48.17 s`** *(equivalent build stage)* | **`-23.30 s` total / `-25.14 s` stage** |
| Orchestration, container spin-up, ZIP cache & transport | **`< 70 ms`** *(BEAM/ETS dispatch + local `$WALLY_ARTIFACTS` staging)* | **`20.03 s`** *(queue + Docker boot + ZIP cache restore/save + HTTP upload)* | **`~18.3 s` net (`~73%` of speedup)** |
| Raw CPU/IO compilation workload | **`23.03 s`** *(`19.85 s` `npm ci + next build` + `tar.gz`)* | **`28.14 s`** *(`26.72 s` `npm ci + next build` + checkout)* | **`~6.9 s` net (`~27%` of speedup)** |

> **Honest Engineering Breakdown**: roughly **`~18.3 s` (`~73%` of the wall-clock reduction)** comes directly from Wally West's architecture: the BEAM VM spawns steps in milliseconds over Erlang `Port` + `wally-step-helper` and passes build outputs locally via `$WALLY_ARTIFACTS`, eliminating the `20.03 s` spent by GitLab Runner booting ephemeral containers, uploading artifacts over HTTP, and extracting/recompressing ZIP caches that `npm ci` immediately discards. The remaining **`~6.9 s` (`~27%` of the delta)** reflects the raw single-core/multi-core CPU gap between bare-metal `Intel Core i9-13900K` silicon and a virtualized `Intel Core i7-14650HX` Linux VM/container.

## 60-Second Quickstart (Docker Compose)

### Prerequisites

Container deployments require Docker Engine `24.0+` with Docker Compose `v2` alongside `openssl`, `curl`, and `jq`. Local `exec` steps inside the official Alpine `3.21` runtime image include `sh`, `bash`, `git`, `ssh` (`openssh-client`), `curl`, `jq`, `node` (Node.js 22 LTS), `npm`, `tar`, `openssl`, `docker` CLI, and `wally` out of the box. Direct host development requires Erlang/OTP `27.3.4+` (compatible through Elixir `1.20` / OTP `29`), Elixir `1.18.4+` (`~> 1.17`), `git`, a C11 compiler (`gcc` or `clang`), and optionally Node.js `22+`.

### 1. Generate `.env` Secrets & Start the Engine (`OneAll` or `oci-dind`)

Clone the repository and generate 256-bit cryptographic secrets for `WALLY_MASTER_KEY` and `WALLY_ADMIN_TOKEN` inside `.env`:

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
```

Start the standalone `OneAll` engine (`exec` POSIX steps):

```bash
docker compose up -d --build
```

Need **OCI container steps (`"image": "alpine:3.21"`)** inside Docker Compose without exposing the host `docker.sock`? Start with the opt-in `oci-dind` sidecar profile in one command (shares only `wally_west_work:/var/run/wally-work` while keeping `/app/tmp` `0700` DETS isolated; bare-metal/VM hosts can also use rootless Podman + `systemd`, or DooD with `WALLY_HOST_WORK_DIR`):

```bash
WALLY_DOCKER_HOST=tcp://wally-dind:2376 WALLY_DOCKER_TLS_VERIFY=1 docker compose --profile oci-dind up -d --build
```

### 2. Probe `/health`, `/ready` & `/metrics`

Verify liveness (`/health`), fail-closed `DETS` + supervisor readiness (`/ready`), and Prometheus metrics (`/metrics`), or open the self-hosted `Flash Elixir` Web Console at `http://127.0.0.1:8390`:

```bash
curl -fsS http://127.0.0.1:8390/health
curl -fsS http://127.0.0.1:8390/ready
curl -fsS http://127.0.0.1:8390/metrics | head -n 20
```

### 3A. Run a Pipeline with the `wally` CLI (1-Line Workflow)

`./bin/wally` automatically reads `WALLY_ADMIN_TOKEN` from `./.env`. Every step's `commands` array (in both `exec` and `oci`) runs inside a **single unified POSIX `/bin/sh -e` session**, so local variables, `export`, `cd`, and multi-line `if`/`for` blocks persist across items while logging `[cmd i/N] $` headers:

```bash
cat <<'EOF' > .wally.json
// JSONC Pipeline-as-Code with VS Code $schema autocomplete
{
  "$schema": "http://127.0.0.1:8390/schema/wally.schema.json",
  "name": "quickstart-ci",
  "env": {
    "SUITE_ENV": "ci"
  },
  "steps": [
    {
      "key": "lint",
      "name": "Lint & Unified Shell Check",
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
        "bash --version | head -n 1 && git --version && node --version && jq --version",
        "echo tests ok"
      ]
    }
  ]
}
EOF

./bin/wally status
./bin/wally lint .wally.json
./bin/wally apply .wally.json
./bin/wally run quickstart-ci --wait
./bin/wally backup
```

### 3B. Run a Pipeline with Raw `curl` over `/api/v1`

Create a pipeline, trigger a run (`{}` defaults to `"kind": "manual"`), and inspect run status and step logs directly via REST:

```bash
ADMIN_TOKEN="$(grep '^WALLY_ADMIN_TOKEN=' .env | cut -d= -f2-)"

PIPELINE_ID="$(curl -fsS -X POST http://127.0.0.1:8390/api/v1/pipelines \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "quickstart-curl-ci",
    "env": {"APP_STAGE": "smoke"},
    "steps": [
      {"key": "lint", "name": "Lint", "timeout_seconds": 60, "commands": ["export STEP_OK=1", "echo \"lint=$STEP_OK stage=$APP_STAGE\""]},
      {"key": "test", "name": "Unit Tests", "needs": ["lint"], "timeout_seconds": 120, "commands": ["id -un", "echo tests ok"]}
    ]
  }' | jq -r '.id')"

RUN_ID="$(curl -fsS -X POST "http://127.0.0.1:8390/api/v1/pipelines/${PIPELINE_ID}/triggers" \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{}' | jq -r '.id')"

sleep 2
curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/runs/${RUN_ID}" | jq '{id, status, steps: [.steps[] | {key, job_id, status, exit_code}]}'

JOB_ID="$(curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/runs/${RUN_ID}" | jq -r '.steps[0].job_id')"

curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/jobs/${JOB_ID}/log?offset=0" | jq -r '.text'
```

If you started Compose with `--profile oci-dind`, test an isolated OCI container step (`"image": "alpine:3.21"`) the same way:

```bash
OCI_PIPE_ID="$(curl -fsS -X POST http://127.0.0.1:8390/api/v1/pipelines \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "quickstart-oci-ci",
    "steps": [
      {
        "key": "alpine-check",
        "name": "Isolated Alpine OCI Step",
        "image": "alpine:3.21",
        "timeout_seconds": 120,
        "commands": [
          "MSG=\"hello-from-oci\"",
          "grep PRETTY_NAME /etc/os-release && echo \"$MSG\""
        ]
      }
    ]
  }' | jq -r '.id')"

./bin/wally run "${OCI_PIPE_ID}" --wait
```

### 100% Headless Mode & Runtime-Toggleable Web Console (`WALLY_SERVE_UI=false`)

Embed Wally West as a headless S2S execution engine behind an internal developer portal (consuming the dynamic **OpenAPI `3.1.0`** specification at `GET /api/v1/openapi.json`) or drive it purely from GitOps/CLI by disabling static UI serving:

```dotenv
WALLY_SERVE_UI=false
WALLY_FRONTEND_ENABLED=false
WALLY_FRONTEND_LOCKED=true
WALLY_COOKIE_AUTH_ENABLED=false
WALLY_CORS_ORIGINS=https://portal.example.internal
WALLY_ADMIN_TOKEN=<64-hex-generated-via-openssl>
WALLY_METRICS_TOKEN=<64-hex-dedicated-to-prometheus>
```

With the UI disabled, browser asset routes (`/`, `/app.js`, `/app.css`, `/ui/*`, `/fonts/*`, `/docs/img/*`) return `404` JSON (`{"error": "NOT_FOUND"}`) and `GET /health` reports `"serve_ui": false` plus `"ui_mode": "headless"`, while 100% of `/api/v1/*`, `/ready`, `/schema/wally.schema.json`, SSE streams, `/metrics`, and SCM webhooks remain active. When `WALLY_FRONTEND_LOCKED=false`, administrators can toggle the console live without restarting the BEAM VM via `PUT /api/v1/system/ui` (protected against accidental lockout by `409 UI_DISABLE_LOCKOUT_RISK` and explicit `"confirm_headless": "HEADLESS"` confirmation).

## Deployment Topologies, Kubernetes & Systemd

### 1. `OneAll` (`WALLY_ROLE=all`)

Combines the HTTP/SSE control plane, `AES-256-GCM` vault, `ETS`/`DETS` queue, optional web console, and embedded `"local"` executor inside one container (`~55 MiB` to `110 MiB` idle RSS depending on online CPU core/scheduler count). Even in `OneAll` mode, you can attach extra remote runners (such as macOS or GPU build hosts) and drain local execution on demand via `PATCH /api/v1/runners/local` (`{"state": "draining"}`).

### 2. `Zero-Salus` (`LocalBearer` or Standard `OIDC / JWKS`)

Wally West runs with zero mandatory dependency on Salus IAM through built-in `WallyWest.Auth.Provider` adapters:

| `Zero-Salus` Variant | Configuration | Runtime Behavior |
| :--- | :--- | :--- |
| **Private LAN / Loopback** | `provider: "none"` with `WALLY_ADMIN_TOKEN` unset | Restricts administrative mutations to `127.0.0.1`/`::1` or private RFC1918 subnets (and rejects public or malformed `X-Forwarded-For` / `X-Real-IP` hops with `401 UNAUTHORIZED`). |
| **Static Local Bearer** | `WALLY_ADMIN_TOKEN` configured (`provider: "none"`) | Enforces constant-time `Authorization: Bearer <token>` validation and renders a dedicated local token gate in the UI without `503` errors. |
| **Generic OIDC / JWKS** | `PUT /api/v1/integrations/iam` (`provider: "oidc"`) | Locally verifies `EdDSA` (`Ed25519`) and `RS256` (`>= 2048-bit`) Bearer JWTs against Keycloak, Microsoft Entra ID, Okta, Auth0, or Dex via `/.well-known/openid-configuration` (`300 s` ETS cache + custom `roles_claim`). |

### 3. Dedicated Multi-Runner Fleet & Elastic Pool (`dedicated-fleet` + `scale-pool`)

Separate the control plane (`WALLY_ROLE=controller`, `scheduler_slots: 0`) and route jobs via `runs_on` node delegation across pinned workers (`worker-node-a`, `worker-node-b`) and elastic auto-enrolled replicas sharing `WALLY_RUNNER_BOOTSTRAP_TOKEN`:

```bash
cp .env.example .env
MASTER_KEY="$(openssl rand -hex 32)"
ADMIN_TOKEN="$(openssl rand -hex 32)"
BOOTSTRAP_TOKEN="$(openssl rand -hex 32)"

awk -v mk="$MASTER_KEY" -v at="$ADMIN_TOKEN" -v bt="$BOOTSTRAP_TOKEN" '
  /^WALLY_ROLE=/ { print "WALLY_ROLE=controller"; next }
  /^WALLY_MASTER_KEY=/ { print "WALLY_MASTER_KEY=" mk; next }
  /^WALLY_ADMIN_TOKEN=/ { print "WALLY_ADMIN_TOKEN=" at; next }
  /^WALLY_RUNNER_BOOTSTRAP_TOKEN=/ { print "WALLY_RUNNER_BOOTSTRAP_TOKEN=" bt; next }
  { print }
' .env > .env.tmp && mv .env.tmp .env
chmod 600 .env

docker compose --profile dedicated-fleet --profile scale-pool up -d --build --scale wally-worker-pool=3

curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/runners
```

Each scaled worker replica negotiates a unique `runner_id` and `wally_rnr_*` credential via `POST /api/v1/runners/enroll` (`ephemeral: true`), claims jobs matching `runs_on` tags (such as `["dedicated", "node-a"]` at pipeline or step level), guards state writes with monotonic `lease_epoch` fencing (`409 STALE_LEASE`), streams `$WALLY_ARTIFACTS` in `64 KiB` SHA-256 verified chunks, and deregisters cleanly on `SIGTERM` (`/api/v1/runners/deregister`).

### 4. Kubernetes (`k8s/*.yaml`, `PodSecurity: restricted`), Hardened `systemd` & Prometheus Alerts

Versioned production manifests live in [`k8s/`](k8s/) for the `wally-system` namespace enforced under **`PodSecurity: restricted`** (`runAsNonRoot: true`, `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, `capabilities.drop: ["ALL"]`, `seccompProfile: RuntimeDefault`):

- `k8s/00-namespace.yaml` and `k8s/01-secrets.example.yaml`: `wally-system` namespace (`pod-security.kubernetes.io/enforce: restricted`) and split Secrets (`wally-controller-secrets` vs. `wally-runner-bootstrap` with zero `WALLY_MASTER_KEY` exposure on runners).
- `k8s/02-controller-statefulset.yaml` and `k8s/03-service.yaml`: single-writer controller `StatefulSet` (`replicas: 1` with `ReadWriteOnce` PVC, `livenessProbe` on `/health`, and fail-closed `readinessProbe` on `/ready`) + `ClusterIP` Service (`:8390`).
- `k8s/04-runner-deployment.yaml` and `k8s/05-runner-hpa.yaml`: stateless runner `Deployment` (`terminationGracePeriodSeconds: 3660`, `/tmp/wally-ertstmp/runner.ready` probes) + `HorizontalPodAutoscaler` (`2..10` replicas).

```bash
kubectl apply -f k8s/00-namespace.yaml
cp k8s/01-secrets.example.yaml /tmp/01-secrets.yaml
# populate random 32-byte hex values in /tmp/01-secrets.yaml, apply, and shred:
kubectl apply -f /tmp/01-secrets.yaml && rm -f /tmp/01-secrets.yaml
kubectl apply -f k8s/02-controller-statefulset.yaml -f k8s/03-service.yaml -f k8s/04-runner-deployment.yaml -f k8s/05-runner-hpa.yaml
```

For bare-metal Linux hosts and LXC containers, [`deploy/systemd/wally-west.service`](deploy/systemd/wally-west.service) ships a hardened unit (`User=wally`, `UMask=0077`, `ProtectSystem=strict`, `CapabilityBoundingSet=CAP_SETUID CAP_SETGID CAP_KILL CAP_CHOWN`), paired with 6 SRE on-call alert rules in [`deploy/prometheus-alerts.yml`](deploy/prometheus-alerts.yml) (`WallyInstanceDown`, `WallyDetsDegraded`, `WallyDetsNear2GiBCeiling`, `WallyTieredStorageRecommended`, `WallyRunnerFleetOffline`, `WallyHighStepFailureRate`).

## Optional Modular Tiered Storage, Cold Archive & Scale Advisor (`Zero-SQL`)

By default, Wally West runs in `inline` storage mode (`WALLY_TIERED_STORAGE_ENABLED=false`), keeping job logs inside `wally-west.dets` with zero external moving parts. As deployment volume grows, the built-in **Scale Advisor** watches three configurable thresholds and raises an automatic recommendation on `GET /api/v1/system/storage`, in **Integrations** (`#/integracoes`), and via the `wally_tiered_storage_recommended` Prometheus gauge:

- `500` dispatched runs (`WALLY_TIERED_RECOMMEND_RUNS=500`)
- `100` registered pipelines (`WALLY_TIERED_RECOMMEND_PIPELINES=100`)
- `256 MiB` `DETS` table size (`WALLY_TIERED_RECOMMEND_DETS_MB=256`)

![Active Tiered Storage with Cold Archive and Scale Advisor](docs/img/en-tiered-storage-ativo-historico-frio.png)

Enabling `WALLY_TIERED_STORAGE_ENABLED=true` (or toggling live via `PUT /api/v1/system/storage` plus retroactive compaction on `POST /api/v1/system/storage/compact`) activates two Zero-SQL persistence tiers:

1. `WallyWest.LogStore` offloads terminal job logs (`succeeded`, `failed`, `cancelled`) to `logs/<trigger_id>/<job_id>.log.gz` with `0600` permissions under `0700` `File.lstat`-verified directories (with optional S3/MinIO SigV4 replication interpolated natively in `docker-compose.yml` via `WALLY_ARTIFACT_S3_*`, and bounded `:zlib.safeInflate/2` gunzip hydration on `GET /api/v1/jobs/:id/log`).
2. `WallyWest.ColdArchive` seals pruned runs into monthly `archive/runs/YYYY-MM.jsonl.gz` streams (queryable with ACL filtering at `GET /api/v1/runs/archive`) and archives rotated `audit.jsonl` segments into `archive/audit/*.jsonl.gz`.
3. With raw logs moved out of `DETS`, per-job metadata drops to `~500 bytes`. A high-density installation running **`5,000` pipelines × `20` retained runs × `5` jobs (`500,000` jobs)** occupies roughly **`250 MB` in `DETS`** (**8x below** Erlang's `2 GB` `DETS` file ceiling).

## Post-Quantum IAM Integration (`Salus IAM Auth`)

Deployments requiring post-quantum cryptography and strict enterprise identity governance can enable native zero-dependency federation with **[Salus IAM Auth](https://github.com/eriktonon/salus-iam-auth)** via `WALLY_SALUS_ISSUER_URL` or encrypted runtime configuration (`PUT /api/v1/integrations/iam` with `provider: "salus"`):

- Browser BFF authentication using `HttpOnly` **Phantom Cookies** (`wally_salus_sid` cached in ETS solely by `SHA-256(sid)`), TOTP MFA prompts, and local `EdDSA` (`Ed25519`) JWKS verification.
- Service-to-service authentication supporting **4-part hybrid post-quantum tokens (`Ed25519 + ML-DSA-65`)** verified fail-closed against `/oauth2/introspect`, alongside `client_credentials` and RFC 8693 `token-exchange` issuance at `/api/v1/auth/token`.
- **Segregation of Duties (`SoD`) on manual gates:** steps declaring `"approval": {"roles": ["wally:runs:approve"], "forbid_trigger_author": true, "timeout_minutes": 60}` enforce `author != approver` so the commit or trigger initiator cannot self-approve production deployments (preserving immutable `triggered_by` provenance across `on.pipeline` upstream chains). See [Guide 07: Coupling Post-Quantum Salus IAM Auth Step by Step](docs/en/04-integracoes-e-cofre/07-acoplamento-salus-iam-pqc.md) for the complete zero-to-production setup.

## Multi-Forge Pipeline-as-Code (`.wally.json`, JSONC, Outbound Auto-Sync, Monorepos & Webhooks)

Commit `.wally.json` (or custom monorepo paths such as `apps/billing/.wally.json` or `.wally/billing.json`) in **GitLab or GitHub** repositories under strict least-privilege **`Contents: Read-only`** (`read_repository` on GitLab) credentials. Pipeline definitions accept raw JSONC (`//` and `/* */` comments plus trailing commas, even over `Content-Type: application/json`), reject unknown root or step keys with actionable typo hints (`422 UNKNOWN_PIPELINE_FIELD` / `422 UNKNOWN_STEP_FIELD`, preserving `x_*` extensions), provide VS Code autocomplete via `"$schema": "http://127.0.0.1:8390/schema/wally.schema.json"`, support `"env": {}` maps (`pipeline.env < step.env < trigger.env / parameters < vault secrets`), and filter changed files via `on.paths`.

Bind multiple monorepo pipelines to the same repository with distinct `file_path` values via `POST /api/v1/pipelines/:id/bind` (`{"origin": "git", "provider": "github", "repo": "acme/monorepo", "file_path": "apps/billing/.wally.json"}`) without `409 BIND_CONFLICT`, pull remote manifest updates on demand without an artificial commit via `POST /api/v1/pipelines/:id/sync`, and operate in two complementary trigger modes:

1. **Zero-Port Outbound Auto-Sync (`WallyWest.ScmPoller`, `WALLY_SCM_POLL_SECONDS=25`)**: works out of the box behind private LAN/NAT without exposing inbound firewall ports, polling watched GitHub/GitLab branches with conditional `If-None-Match` (`ETag` -> `304 Not Modified`, zero GitHub API rate-limit cost on idle ticks), safe boot baseline, and `{pipeline_id, sha}` deduplication.
2. **Inbound Signed Webhooks (`POST /api/v1/webhooks/github` or `/gitlab`)**: point a single **Organization or Group webhook** (omitting `?pipeline_id=`) for instant event delivery across 50+ repositories auto-routed by `(provider, repo)` and `on.paths`:

```jsonc
// apps/billing/.wally.json — JSONC with $schema, env, on.paths & unified /bin/sh -e commands
{
  "$schema": "http://127.0.0.1:8390/schema/wally.schema.json",
  "name": "billing-service-ci",
  "runs_on": ["linux", "dedicated"],
  "env": {
    "NODE_ENV": "test"
  },
  "on": {
    "push": ["main"],
    "merge_request": ["*"],
    "tag": ["v*"],
    "paths": ["apps/billing/**", "packages/shared/**"]
  },
  "concurrency": {
    "group": "billing-${branch}",
    "cancel_in_progress": true
  },
  "keep_runs": 30,
  "steps": [
    {
      "key": "test-and-package",
      "name": "Run Suite and Build Bundle",
      "timeout_seconds": 300,
      "runs_on": ["linux", "dedicated", "node-a"],
      "env": {
        "CI_STEP": "package"
      },
      "source": {
        "provider": "github",
        "repo": "acme/monorepo",
        "revision": "main"
      },
      "cache": {
        "key_files": ["apps/billing/package-lock.json"],
        "paths": ["apps/billing/node_modules"]
      },
      "commands": [
        "export HOME=\"$PWD/.home\" NPM_CONFIG_CACHE=\"$PWD/.npm\"",
        "cd apps/billing",
        "npm ci --no-audit --no-fund && npm test",
        "tar -czf \"$PWD/portal_bundle.tar.gz\" dist package.json"
      ],
      "reports": {
        "junit": ["apps/billing/reports/junit.xml"]
      },
      "paths": ["apps/billing/portal_bundle.tar.gz"],
      "retry": {
        "max": 2,
        "on": ["exit_code", "timeout"]
      }
    },
    {
      "key": "approve-prod",
      "name": "Approve Production Rollout",
      "needs": ["test-and-package"],
      "approval": {
        "roles": ["wally:runs:approve", "wally:admin"],
        "forbid_trigger_author": true,
        "timeout_minutes": 120
      }
    },
    {
      "key": "deploy-prod",
      "name": "Publish Verified Bundle to srv-prod-01",
      "needs": ["approve-prod"],
      "runs_on": ["linux", "dedicated", "node-b"],
      "timeout_seconds": 180,
      "commands": [
        "BUNDLE=\"$WALLY_ARTIFACTS/test-and-package/portal_bundle.tar.gz\"",
        "test -s \"$BUNDLE\" && sha256sum \"$BUNDLE\""
      ]
    }
  ]
}
```

## CI/CD-First Plugin SDK (`#/plugins`), 14-Tool MCP Control Plane (`#/mcp`) & Marketplace

Wally West `v0.9.0` separates extensibility into three dedicated, zero-dependency domains inside the BEAM runtime:

- **CI/CD-First Layered Plugin SDK (`#/plugins` `Catalog & Installed · Develop (SDK)`, `/api/v1/plugin-packages*`, `/api/v1/plugin-packages/catalog*`, `/api/v1/x/*`, `./bin/wally plugin-packages`)**: **100% disabled on Day 0** (zero active plugins, zero extra tabs in Pipelines/Runs, and `pin_to_menu: false` by default so `"point": "page"` extensions open via `#/plugins` → `Open page` `#/x/<id>/` without cluttering the main sidebar unless an admin opts in). Unifies two tiers under one `.tgz` package format (`wally-plugin.json` v1 with **7 closed permissions**: `pipelines:read`, `runs:read`, `runs:logs:read`, `runs:artifacts:read`, `runs:trigger`, `runners:read`, `events:read`):
  - **Layer 1 (Frontend-Only · Zero External Daemon)**: `sandbox="allow-scripts"` + `MessageChannel` iframes calling allowlisted `/api/v1/*` routes via `sdk.fetch()`, shipping **3 bundled CI/CD plugins** in `priv/bundled-plugins/*.tgz` (all `disabled` by default): `artifact-inspector` (*Artifact & Report Inspector* — `run.panel` inspecting SARIF/Trivy, CycloneDX SBOM, Terraform Plan JSON, and build manifests via `runs:artifacts:read`), `dora-delivery` (*DORA Delivery Metrics* — `pipeline.tab` + `home.card`), and `finops-estimator` (*Runner Cost Estimator* — `page`, `pipeline.tab`, `run.panel`, and `home.card`).
  - **Layer 2 (Frontend + External HTTP Backend)**: proxies team-owned out-of-process microservices through `/api/v1/x/<id>/*` with 60 s Ed25519 STS JWTs (`/api/v1/x/.well-known/jwks.json`), `wally_plg_` + OBO (`X-Wally-On-Behalf-Of`), IP-pinned anti-SSRF + `backend_ack`, and HMAC webhooks (`X-Wally-Signature`), exemplified by `examples/plugins/cost-explorer/`. See [Guide 09: Layered Plugin SDK](docs/en/04-integracoes-e-cofre/09-sdk-plugins-acoplamento-codigo.md).
- **MCP Server & Secure LLM Control Plane (`#/mcp`, `POST /api/v1/mcp`, `GET/PUT /api/v1/mcp/config`, `./bin/wally mcp`)**: stateless JSON-RPC 2.0 Streamable HTTP (`2025-03-26` and `2024-11-05`) and `stdio` bridge governed by three concentric security rings (`WALLY_MCP_MODE=read_only | author_only | full`, lockable via `WALLY_MCP_MODE_LOCKED=true`). Exposes **14 tools** (observability/RCA, authoring/lint/save with `409 GITOPS_READONLY`, and operational `wally_trigger_run`, `wally_cancel_run`, `wally_decide_approval` enforcing Segregation of Duties `forbid_trigger_author`), **4 `wally://*` resource families**, and **3 guided prompts**. See [Guide 08: MCP Server and Secure LLM Control Plane](docs/en/04-integracoes-e-cofre/08-servidor-mcp-controle-llms.md).
- **Offline-First Pipeline Marketplace & Typed Step Actions (`#/pipelines/new` `Templates & Actions`, `/api/v1/marketplace*`, `/api/v1/plugins*`)**: 6 bilingual `.wally.json` blueprints (`aws-eks-gitops-deploy`, `azure-aks-acr-deploy`, `nodejs-typescript-ci`, `rust-microservice-hardened`, `go-microservice-distroless`, `secops-cve-sbom-gate`) plus 6 built-in DAG Step Actions (`secops-cve-scan@1`, `sbom-cyclonedx@1`, `oci-hardened-build@1`, `eks-rollout@1`, `aks-rollout@1`, `node-ci-guard@1`) and custom `POST /api/v1/plugins` bound exclusively via `$WALLY_INPUT_<UPPER_KEY>` (`422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN`). See [Guide 13: Pipeline Marketplace and Typed Step Actions](docs/en/03-guia-de-steps-e-dag/13-marketplace-e-step-actions.md).

```bash
./bin/wally plugin-packages catalog
./bin/wally plugin-packages enable artifact-inspector --grant runs:read,runs:artifacts:read
./bin/wally plugins list
./bin/wally marketplace init rust-microservice-hardened -o .wally.json --name payments-rust-ci --lang en --force --apply

# Connect Claude Code directly to Wally West's Governed 14-Tool MCP Server:
claude mcp add --transport http wally-west http://127.0.0.1:8390/api/v1/mcp \
  --header "Authorization: Bearer ${ADMIN_TOKEN}"
```

## Security Controls & Safe Webhook Exposure

> **Threat Model Notice (⚠️)**: Match the step backend to the trust boundary of your pipeline authors. Local `exec` mode (`image` omitted) drops privileges to `wally-step` (`uid 1001`) via `wally-step-helper` while sharing the runner Linux kernel and network namespace (suited for trusted internal teams). Declare `image:` (`oci` mode via Podman or Docker, or Compose `--profile oci-dind`) whenever workloads require filesystem isolation and `--network=none` sandboxing. Read [SECURITY.md](SECURITY.md) for full details.

| Defense Boundary | Implemented Control (`v0.9.0`) |
| :--- | :--- |
| **Layered Plugin SDK & Fail-Closed RBAC** | Bearer tokens with `roles == []` fail closed (`403`), and standalone `wally:api` grants `:read` only. SDK plugins ship 100% disabled on Day 0 (`pin_to_menu: false`), default to `sandbox="allow-scripts"` + `MessageChannel` (`WALLY_PLUGIN_ALLOW_TRUSTED=0` by default), enforce 3-phase `:zlib.safeInflate/2` extraction with pinned `X-Wally-Package-Sha256`, IP-pinned `PluginHttp` + `backend_ack`, 60 s Ed25519 STS, and `wally_plg_` + OBO (`403 obo_required` on `runs:trigger`, `runs:logs:read`, and `runs:artifacts:read` without OBO). |
| **AEAD Vault & Zero-Downtime Rekey** | `AES-256-GCM` keyed via `HKDF-SHA256` from `WALLY_MASTER_KEY` (fail-closed in `MIX_ENV=prod`), zero-downtime key rotation via `WALLY_MASTER_KEY_PREVIOUS` + `POST /api/v1/system/vault/rekey`, contextual `AAD`, write-only HTTP responses (`sha256_prefix`), and `rekey_guard` (`422 TOKEN_REQUIRED_ON_URL_CHANGE`). |
| **Step Actions (`WALLY_INPUT_*`) & 3-Ring MCP** | Step Actions forbid raw `${{` shell interpolation (`422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN`) and bind `WALLY_INPUT_*` via process `env`; `WallyWest.Mcp` enforces `WALLY_MCP_MODE` (`read_only < author_only < full`), 4 zero-secret-leak `wally://*` resources, per-pipeline ACLs, and SoD identity pinning (`forbid_trigger_author`). |
| **POSIX Privilege Drop (`exec`)** | Engine runs as `wally` (`uid 1000`); C11 `/usr/local/bin/wally-step-helper` (`04750`, `CapBnd=0xe1`) irreversibly switches to `wally-step` (`uid 1001`), sets `PR_SET_NO_NEW_PRIVS=1`, scrubs inherited environment to 10 host keys, isolates workspaces under `WALLY_WORK_DIR` (`/var/run/wally-work`) away from `0700` `/app/tmp` DETS, and kills `/proc`-verified `PGID` trees. |
| **OCI Sandbox & `:443`/SNI Egress** | Ephemeral containers run with `--network=none`, `--cap-drop=ALL`, `--security-opt=no-new-privileges`, and `--pids-limit=128`; `services` attach to `--internal` bridges (`wally-svc-*`); `network: "egress"` routes solely through authenticated `:443` `CONNECT` tunnels with TLS SNI inspection against `WALLY_EGRESS_ALLOWLIST`. |
| **Anti-Symlink & Anti-Zip-Bomb** | Segment-by-segment `File.lstat/1` checks across `$WALLY_ARTIFACTS`, lockfile caches, `.log.gz`, and `#/docs`; bounded GZIP inflation via `:zlib.safeInflate/2` (`16 MiB` input / `128 MiB` output ceiling) plus DTD-free JUnit XML parsing under `max_heap_size` caps. |
| **Fail-Closed Webhooks, Proxy Guard & CSP** | Constant-time SHA-256 HMAC/token comparison (`401 INVALID_WEBHOOK` when unconfigured), default external fork MR/PR blocking (`202 FORK_MR_BLOCKED` across GitHub, GitLab, Bitbucket, and Azure DevOps), public `X-Forwarded-For` / `X-Real-IP` rejection in open LAN mode, and strict `Content-Security-Policy` (zero external CDNs). |

### Exposing Webhooks Safely Behind TLS

Keep the container bound to host loopback (`WALLY_HOST_BIND=127.0.0.1`), set `WALLY_ADMIN_TOKEN`, and expose only `POST /api/v1/webhooks/:provider` on your public reverse proxy:

```nginx
server {
    listen 443 ssl http2;
    server_name hooks.example.com;

    client_max_body_size 1m;

    location ~ ^/api/v1/webhooks/(github|gitlab|azuredevops|bitbucket)$ {
        limit_except POST { deny all; }
        proxy_pass http://127.0.0.1:8390;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }

    location / {
        return 404;
    }
}
```

| Provider (`:provider`) | Accepted Authentication Headers |
| :--- | :--- |
| `github` | `x-hub-signature-256: sha256=<hex>` (HMAC-SHA256 over raw body) or `x-wally-token: <secret>` |
| `gitlab` | `x-gitlab-token: <secret>` or `x-wally-token: <secret>` |
| `bitbucket` | `x-hub-signature-256: sha256=<hex>`, `x-hub-signature: sha256=<hex>`, or `x-wally-token: <secret>` |
| `azuredevops` | `x-wally-token: <secret>`, `x-hub-signature-256: sha256=<hex>`, or `Authorization: Basic <base64(user:secret)>` |

## Core Environment Variables

| Variable | Default | Description |
| :--- | :--- | :--- |
| `WALLY_MASTER_KEY` / `WALLY_MASTER_KEY_PREVIOUS` | Required in `prod` / Empty | Master secret (`>= 16` bytes; `openssl rand -hex 32` recommended) deriving the `AES-256-GCM` vault key, plus optional previous key for zero-downtime `POST /api/v1/system/vault/rekey`. |
| `WALLY_ADMIN_TOKEN` | Empty | Always-active local break-glass credential (`Authorization: Bearer <token>`). When unset without `required` IAM, restricts administration to direct loopback/RFC1918 clients. |
| `WALLY_ROLE` | `all` | BEAM node topology role: `all`, `controller`, or `runner`. |
| `WALLY_CONTROLLER_URL` | Empty | Base controller URL consumed by `WALLY_ROLE=runner` agents. |
| `WALLY_RUNNER_TOKEN` / `WALLY_RUNNER_BOOTSTRAP_TOKEN` | Empty | Static `wally_rnr_*` token (`POST /api/v1/runners`) or shared bootstrap secret (`>= 16` bytes) for elastic auto-enrollment (`POST /api/v1/runners/enroll`). |
| `WALLY_RUNNER_NAME` / `WALLY_RUNNER_TAGS` | Hostname / Empty | Logical runner name and comma-separated `runs_on` tags advertised by the worker (e.g., `linux,dedicated,node-a`). |
| `WALLY_OCI_RUNTIME` / `WALLY_DOCKER_HOST` | `auto` / Empty | OCI binary selector (`auto`, `none`, `/usr/bin/podman`, `/usr/bin/docker`) and optional remote mTLS Docker daemon endpoint (`tcp://wally-dind:2376` with `WALLY_DOCKER_TLS_VERIFY=1` for `--profile oci-dind`). |
| `WALLY_WORK_DIR` / `WALLY_HOST_WORK_DIR` | `/var/run/wally-work` / Empty | Ephemeral step workspace volume (isolated from `0700` `/app/tmp` DETS) and optional host path mapping for host-socket DooD mounts. |
| `WALLY_FRONTEND_ENABLED` / `WALLY_SERVE_UI` | `true` | Enables (`standalone`) or disables (`headless`) static web console serving on `:8390`. |
| `WALLY_FRONTEND_LOCKED` | `false` | Locks the environment UI mode when `true`, blocking `PUT /api/v1/system/ui` with `409 FRONTEND_MODE_LOCKED_BY_ENV`. |
| `WALLY_COOKIE_AUTH_ENABLED` / `WALLY_CORS_ORIGINS` | `true` / Empty | Toggles cookie sessions (`403 HEADLESS_S2S_ONLY` when `false`) and allowed CORS origins on `/api/v1/*`. |
| `WALLY_MCP_MODE` / `WALLY_MCP_MODE_LOCKED` | `full` / `false` | Governs the 14-tool MCP server security ring (`read_only`, `author_only`, or `full`) and optionally locks `PUT /api/v1/mcp/config` (`409 MCP_MODE_LOCKED_BY_ENV`). |
| `WALLY_PLUGIN_ALLOW_TRUSTED` / `WALLY_PLUGIN_BACKEND_ALLOW` | `0` / Empty | `trusted` plugin isolation is off by default (`403 trusted_disabled_by_operator`); optional mandatory allowlist `cidr[:port]\|host[:port]` for plugin backends (plus `WALLY_PLUGIN_ALLOW_LOOPBACK=0` for dev, `WALLY_PUBLIC_ORIGIN` for origin-scoped shell CSP, and `WALLY_BACKUP_PLUGIN_PACKAGES=true` to toggle `plugin-packages/*.tgz` in hot backups). |
| `WALLY_METRICS_TOKEN` | Empty | Optional dedicated Bearer token required on `GET /metrics` when set, isolating Prometheus scraping from `WALLY_ADMIN_TOKEN`. |
| `WALLY_SCM_POLL_SECONDS` | `25` | Outbound branch-watcher interval (`WallyWest.ScmPoller`, minimum `5` s; `0`, `false`, `off`, or `no` disables polling) using conditional `If-None-Match` (`ETag`/`304`) for GitHub and GitLab behind LAN/NAT. |
| `WALLY_HOST_BIND` / `WALLY_HOST_PORT` / `WALLY_HTTP_PORT` | `127.0.0.1` / `8390` / `8390` | Host bind IP/port published by Docker Compose and internal `Bandit` TCP port. |
| `WALLY_STEP_USER` / `WALLY_EGRESS_ALLOWLIST` | `wally-step` / Empty | Unprivileged POSIX user (`uid 1001`) for `exec` mode and CSV allowlist (`host` on `:443` or `host:port`) for OCI `network: "egress"` `CONNECT` tunnels. |
| `WALLY_SCHEDULER_SLOTS` / `WALLY_MAX_STEP_TIMEOUT` | `schedulers_online` / `3600` | Maximum concurrent local jobs and upper bound for per-step `timeout_seconds` (`3600..86400`). |
| `WALLY_MAX_LOG_BYTES` / `WALLY_MAX_ARTIFACT_BYTES` | `1048576` / `268435456` | Per-job ceilings for UTF-8 logs (`1 MiB`) and individual artifacts (`256 MiB`). |
| `WALLY_RETENTION_RUNS` / `WALLY_RETENTION_DAYS` | `200` / Disabled | Global retention pruning limits by completed run count or age in days. |
| `WALLY_TIERED_STORAGE_ENABLED` / `LOCKED` | `false` / `false` | Enables and optionally locks GZIP `.log.gz` offloading + `.jsonl.gz` cold archiving (`WallyWest.TieredStorage`). |
| `WALLY_DEFAULT_PIPELINE_KEEP_RUNS` | `20` | Fair per-pipeline default run retention (`1..200`) applied when Tiered Storage is active. |
| `WALLY_TIERED_RECOMMEND_RUNS` / `PIPELINES` / `DETS_MB` | `500` / `100` / `256` | Scale Advisor thresholds triggering automatic Tiered Storage recommendations. |
| `WALLY_ARTIFACT_S3_ENDPOINT` / `BUCKET` / `ACCESS_KEY` / `SECRET_KEY` / `REGION` | Empty / `us-east-1` | Optional S3/MinIO object storage backend interpolated natively in `docker-compose.yml` with `<key>.sha256` sidecar verification. |
| `WALLY_SALUS_ISSUER_URL` / `AUDIENCE` / `CLIENT_ID` / `CLIENT_SECRET` / `REQUIRED` | Empty / `wally-west-api` | Declarative fallback configuration for OAuth 2.1 / PQC federation with Salus IAM Auth. |
| `WALLY_<SCM>_URL` / `TOKEN` / `WEBHOOK_SECRET` / `STATUS_TOKEN` | Empty (`github.com` / `bitbucket.org`) | Declarative fallback credentials for `GITLAB`, `GITHUB`, `AZUREDEVOPS`, and `BITBUCKET` (plus `WALLY_GITLAB_STATUS_TOKEN`, `WALLY_GITHUB_STATUS_TOKEN`, and `WALLY_PUBLIC_URL`). |

## REST `/api/v1` & Prometheus Metrics Reference

All responses attach defensive security headers, return structured `{"error": "<CODE>", "detail": "..."}` diagnostics on `409`/`422` failures, and enforce a `1 MiB` JSON payload cap. The full machine-readable **OpenAPI `3.1.0`** contract is served dynamically at `GET /api/v1/openapi.json`.

| Method | Endpoint | Guard / Scope | Description |
| :--- | :--- | :--- | :--- |
| `GET` | `/health` and `/api/v1/health` | Public | Zero-DNS `O(1)` liveness, `version` (`"0.9.0"`), `role`, `dets_ok`, `s3_enabled`, `runners_online`, `fleet_slots`, `serve_ui`, `ui_mode`, and connector states. |
| `GET` | `/ready` and `/api/v1/ready` | Public | Fail-closed readiness (`200` `status: "ready"` when all 3 `DETS` tables and role supervisors are healthy; `503 SERVICE_UNAVAILABLE` otherwise). |
| `GET` | `/schema/wally.schema.json` and `/api/v1/schema/wally.schema.json` | Public | Draft 2020-12 JSON Schema for `.wally.json` IDE autocomplete (`$schema`). |
| `GET` | `/api/v1/openapi.json` | `:read` / Local | Complete OpenAPI `3.1.0` specification covering all routes and schemas. |
| `GET` | `/metrics` | Optional `WALLY_METRICS_TOKEN` | **Prometheus `0.0.4`** exposition (open when unset; requires `Authorization: Bearer <WALLY_METRICS_TOKEN>` when configured): `wally_up`, `wally_build_info`, `wally_jobs{status}`, `wally_queue_depth`, `wally_scheduler_slots`, `wally_job_events_total`, `wally_job_duration_milliseconds_*`, `wally_cache_hits_total`, `wally_dets_size_bytes`, and `wally_tiered_storage_*`. |
| `GET/POST` | `/api/v1/auth/*` | Pluggable IAM / RBAC | Active provider status/session (`salus`, `oidc`, `none`), `/connectivity`, Phantom login/logout, PQC S2S tokens, and `/users`. |
| `GET/PUT/DELETE/POST` | `/api/v1/integrations/iam*` | `:iam_admin` / `:vault_manage` | Write-only encrypted vault configuration for pluggable IAM (`Salus`, `OIDC / JWKS`, `LocalBearer`), `rekey_guard`, and `/test` pre-flight check. |
| `GET/PUT` | `/api/v1/system/ui` | `:iam_admin` / `:vault_manage` | Runtime Web Console state and toggle guarded by `409 UI_DISABLE_LOCKOUT_RISK` and `confirm_headless`. |
| `GET/PUT/POST` | `/api/v1/system/storage` and `/compact` | `:iam_admin` / `:vault_manage` | Tiered Storage status, Scale Advisor metrics, live toggle, and retroactive `.log.gz` log compaction. |
| `POST` | `/api/v1/system/backup` | `:iam_admin` / `:vault_manage` | Zero-downtime atomic `.tgz` (`0600`) hot backup of all 3 `DETS` tables, `audit.jsonl`, `templates.json`, `plugins.json` (without `webhook_secret`), `plugin-packages/*.tgz` (controlled by `WALLY_BACKUP_PLUGIN_PACKAGES`), and `manifest.json` (`?download=true` streams archive with `x-wally-sha256`; excludes `plugin-sts-keys.json`). |
| `POST` | `/api/v1/system/vault/rekey` | `:iam_admin` / `:vault_manage` | Atomically re-encrypts `wally-integrations.dets` and `plugins.json` `webhook_secret` envelopes (`AES-256-GCM`) from `WALLY_MASTER_KEY_PREVIOUS` to `WALLY_MASTER_KEY` (`422 REKEY_DECRYPT_FAILED` on mismatch). |
| `GET` | `/api/v1/events` and `/api/v1/audit` | `:read` + ACL/Vault | Real-time SSE event stream and append-only `audit.jsonl` trail filtered by pipeline `can_read?` and `:vault_manage`. |
| `POST` | `/api/v1/pipelines/lint` | `:read` | Validates JSON or raw JSONC `.wally.json` definitions (DAG acyclicity, strict `UNKNOWN_*_FIELD` check, depth `<= 16`, `env`, `runs_on`, `uses`) without persisting. |
| `GET/POST/PUT/DELETE` | `/api/v1/pipelines*`, `/:id/bind`, and `/:id/sync` | `:read` / `:pipelines_write` + ACL | DAG pipeline CRUD (accepting raw JSONC under `application/json`), remote refs, GitLab/GitHub `origin=git` bind (`file_path`), and on-demand remote `.wally.json` sync (`POST /:id/sync`, `PIPELINE_FILE_*`). |
| `GET/POST` | `/api/v1/templates*` | `:read` / `:pipelines_write` | Immutable versioned step template registry (`uses: name@version`). |
| `GET/POST` | `/api/v1/plugins*` | `:read` / `:pipelines_write` | Typed DAG Step Actions catalog (`6` built-ins + custom immutable plugins in `templates.json`, `WALLY_INPUT_*`, `422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN`). |
| `GET/POST/DELETE` | `/api/v1/plugin-packages*`, `/api/v1/plugin-packages/catalog*`, `/api/v1/plugin-registry`, `/api/v1/x/*`, `/api/v1/x/.well-known/jwks.json`, `/api/v1/plugin-sts/rotate` | `:iam_admin` / `:read` / `:runs_operate` / Public (JWKS) | CI/CD-First Plugin SDK lifecycle (100% disabled on Day 0, `pin_to_menu: false`), bundled catalog (`artifact-inspector`, `dora-delivery`, `finops-estimator`), extension registry, IP-pinned backend gateway with 60 s Ed25519 STS JWT, JWKS discovery, and STS key rotation. |
| `GET/POST` | `/api/v1/marketplace*` and `/:slug/instantiate` | `:read` / `:pipelines_write` + ACL | Offline-first bilingual pipeline blueprints (`EKS`, `AKS`, `Node.js`, `Rust`, `Go`, `SecOps`) and 1-step instantiation with overrides. |
| `GET/PUT` | `/api/v1/mcp/config` | `:read` / `:iam_admin` or `:vault_manage` | Inspects or switches `WALLY_MCP_MODE` (`read_only`, `author_only`, `full`) and 14-tool enablement matrix (`409 MCP_MODE_LOCKED_BY_ENV` when locked). |
| `GET/POST` | `/api/v1/mcp` | `:read` (+ ring, `:pipelines_write`, `:runs_operate`, SoD) | Embedded JSON-RPC 2.0 Streamable HTTP MCP server (`2025-03-26` / `2024-11-05`) with 14 tools, 4 `wally://*` resources, and 3 prompts under zero-leak ACLs and SoD gates. |
| `POST` | `/api/v1/pipelines/:id/triggers` | `:runs_operate` + `operate` | Parameterized manual trigger (`{}` defaults to `kind: "manual"`, accepting `revision`, `env`, and typed `parameters`) or schedule rule. |
| `GET/POST` | `/api/v1/runs*` and `/api/v1/runs/archive` | `:read` / `:runs_operate` + ACL | Consolidated active runs (with JUnit `tests` summary), full-run cancellation, and `.jsonl.gz` Cold Archive queries. |
| `GET/POST` | `/api/v1/jobs*` | `:read` / `:runs_operate` + ACL | Lightweight job listings, `?offset=` log slices, SHA-256 artifacts, `/cancel`, `/retry`, and SoD `/approve` or `/reject` gates. |
| `GET/POST/PATCH/DELETE` | `/api/v1/runners*` and `/leases/*` | `:vault_manage` / `RunnerBearerAuth` | Fleet management, elastic `/enroll`, `/deregister`, `/heartbeat`, long-poll `/claim` (`lease_epoch`), and `64 KiB` artifact streaming. |
| `GET/PUT/DELETE/POST` | `/api/v1/integrations*`, `/secrets*`, `/notifications*` | `:vault_manage` / `:pipelines_write` | Write-only SCM connectors, `/:provider/test`, GitLab (`/gitlab/projects`, `/gitlab/blob`) & GitHub (`/github/repos`, `/github/file`) catalogs, `env`/`file`/`ssh_key` secrets, and outbound webhooks. |
| `GET` | `/api/v1/docs` and `/api/v1/docs/:slug` | `:read` | Structured catalog of the 5 tracks / 30 Markdown guides verified via `File.lstat`. Add `?lang=en` for the English catalog. |
| `POST` | `/api/v1/webhooks/:provider` | SCM Secret | Fail-closed webhook ingestion for `push`, `merge_request`, and `tag` events (targeted via `?pipeline_id=` or auto-routed across org/group repos by payload + `on.paths`). |

## Built-in `#/docs` Portal (30 Guides)

In standalone UI mode, `#/docs` renders an embedded three-column documentation station (categorized sidebar, Markdown reader with native CSP-safe Mermaid SVG rendering, and dynamic table of contents). Portuguese guides live in `docs/` and [docs/manifest.json](docs/manifest.json). English guides live in `docs/en/` and [docs/en/manifest.json](docs/en/manifest.json). The console serves English with `?lang=en`. Theme, language and search are on Manager (`#/auth`).

![Built-in Documentation Portal inside Wally West](docs/img/en-portal-docs-visao-geral.png)

| Track | Guides in `docs/en/` |
| :--- | :--- |
| **1. Overview & Architecture** | [Introduction & Architecture](docs/en/01-visao-geral/introducao-e-arquitetura.md) · [BEAM/OTP 27 Deep Dive & Kubernetes Manifests (`ARCHITECTURE.md`, Portuguese)](docs/ARCHITECTURE.md) |
| **2. Operations & Deployment** | [Docker Compose & Variables](docs/en/02-operacao-e-deploy/instalacao-docker-compose-e-variaveis.md) · [Operational Topologies, Kubernetes & Systemd](docs/en/02-operacao-e-deploy/topologias-oneall-sem-salus-runners-e-kubernetes.md) · [Remote Runner Fleet & `runs_on`](docs/en/04-operacao-e-producao/frota-runners-remotos-e-runs-on.md) · [Tiered Storage & Scale Advisor](docs/en/02-operacao-e-deploy/armazenamento-em-camadas-historico-e-escala.md) · [Backup, restore, upgrade and rotation](docs/en/02-operacao-e-deploy/backup-restore-upgrade-e-rotacao.md) · [Roadmap, limits and features](docs/en/02-operacao-e-deploy/roadmap-limites-e-features.md) |
| **3. Steps & DAG Guide** | [01. Shell & OCI Steps](docs/en/03-guia-de-steps-e-dag/01-criando-pipeline-e-step-shell.md) · [02. SCM Checkout](docs/en/03-guia-de-steps-e-dag/02-step-checkout-scm.md) · [03. DAG Dependencies & `if`](docs/en/03-guia-de-steps-e-dag/03-dependencias-condicoes-if-e-continue.md) · [04. Manual Approval Gates](docs/en/03-guia-de-steps-e-dag/04-gate-aprovacao-manual.md) · [05. Step Artifacts `paths`](docs/en/03-guia-de-steps-e-dag/05-artefatos-entre-steps.md) · [06. PGID Timeout & Forensic Logs](docs/en/03-guia-de-steps-e-dag/06-timeout-cancelamento-retry-e-logs.md) · [07. `.wally.json`, GitLab/GitHub Catalogs & Webhooks](docs/en/03-guia-de-steps-e-dag/07-pipeline-as-code-catalogo-webhook.md) · [08. Step Templates `uses`](docs/en/03-guia-de-steps-e-dag/08-templates-de-step-uses.md) · [09. Upstream `on.pipeline`](docs/en/03-guia-de-steps-e-dag/09-disparo-por-pipeline-upstream.md) · [10. Ephemeral OCI Services](docs/en/03-guia-de-steps-e-dag/10-services-de-step.md) · [11. Per-Pipeline Retention & S3](docs/en/03-guia-de-steps-e-dag/11-retencao-por-pipeline-e-s3.md) · [12. Per-Pipeline ACL](docs/en/03-guia-de-steps-e-dag/12-acl-por-pipeline.md) · [13. Pipeline Marketplace & Typed Step Actions](docs/en/03-guia-de-steps-e-dag/13-marketplace-e-step-actions.md) |
| **4. SCM Integrations & Vault** | [01. AES-256-GCM Vault & Notifications](docs/en/04-integracoes-e-cofre/01-visao-geral-cofre-aes-256-gcm.md) · [02. GitLab](docs/en/04-integracoes-e-cofre/02-conector-gitlab.md) · [03. GitHub](docs/en/04-integracoes-e-cofre/03-conector-github.md) · [04. Azure DevOps](docs/en/04-integracoes-e-cofre/04-conector-azure-devops.md) · [05. Bitbucket](docs/en/04-integracoes-e-cofre/05-conector-bitbucket.md) · [06. Step Secrets & Redaction](docs/en/04-integracoes-e-cofre/06-segredos-de-step.md) · [07. Salus IAM PQC Coupling](docs/en/04-integracoes-e-cofre/07-acoplamento-salus-iam-pqc.md) · [08. MCP Server & LLM Control Plane](docs/en/04-integracoes-e-cofre/08-servidor-mcp-controle-llms.md) · [09. Layered Plugin SDK (Code-Level Coupling)](docs/en/04-integracoes-e-cofre/09-sdk-plugins-acoplamento-codigo.md) |
| **5. API & Security Reference** | [HTTP `/api/v1` Contract, OpenAPI 3.1, Telemetry & Threat Model](docs/en/05-referencia-api-e-seguranca/contrato-http-api-v1-e-telemetria.md) |

## Project Structure

```text
.
├── bin/
│   └── wally                    # Official CLI (status, lint, apply, run, logs, plugins/actions, plugin-packages, marketplace, mcp, backup)
├── c_src/
│   └── wally_step_helper.c      # C11 helper (04750, CapBnd=0xe1) for wally -> wally-step drop & NoNewPrivs
├── config/                      # Compile defaults and fail-closed boot validation in runtime.exs
├── deploy/
│   ├── prometheus-alerts.yml    # SRE Prometheus/Alertmanager rules (DETS, fleet, failure rate, Plugin SDK, Scale Advisor)
│   └── systemd/wally-west.service # Hardened bare-metal / LXC systemd unit (User=wally, UMask=0077, CapBnd=0xe1)
├── docs/
│   ├── ARCHITECTURE.md          # BEAM/OTP 27 architecture, WALLY_ROLE topologies, Tiered Storage & K8s reference
│   ├── manifest.json            # Structured v0.9.0 catalog of the 5 tracks and 30 #/docs guides
│   ├── en/                      # English guides and docs/en/manifest.json
│   ├── img/                     # Real .png/.webp UI captures served under /docs/img/:file
│   ├── adr/ADR-001-stack-elixir-otp.md
│   └── 01..05-*/                # 30 operational and reference Markdown guides
├── frontend/                    # Zero-build Flash Elixir SPA (ES modules, WCAG AA/AAA CSS, local WOFF2 fonts)
├── k8s/                         # Applicable Kubernetes manifests (00-namespace..05-runner-hpa, PodSecurity: restricted)
├── lib/
│   ├── wally_west.ex            # Public domain facade (/health, /ready, lint, Plugin SDK, Step Actions, MCP, Marketplace, backup)
│   └── wally_west/              # OTP Supervisors, PluginHost, Plugins, Mcp, Marketplace, Auth.Provider, Dispatcher, ScmPoller, Router
├── priv/
│   ├── bundled-plugins/         # 3 bundled Layer 1 CI/CD .tgz packages (artifact-inspector, dora-delivery, finops-estimator; disabled on Day 0)
│   └── schemas/                 # wally-plugin.v1.schema.json Draft 2020-12 contract
├── test/                        # ExUnit test suite (390+ tests covering DAG, DETS, PGID, OCI, GitOps, Plugin SDK, MCP, IAM, SoD)
├── Dockerfile                   # Multi-stage build (Elixir 1.18.4 / OTP 27.3.4 / non-root Alpine 3.21 + full CI toolchain)
├── docker-compose.yml           # Standalone, oci-dind, dedicated-fleet, and scale-pool profiles with cap_drop: ALL
├── README.md                    # Primary English open-source documentation
├── README.pt-BR.md              # Full Portuguese technical documentation
├── CONTRIBUTING.md              # Contribution guide, C11/CSP invariants, and verification gate
├── SECURITY.md                  # Responsible vulnerability disclosure policy and defense summary
└── LICENSE                      # Apache License 2.0
```

## Local Development & Roadmap

Run the complete local verification suite before submitting changes:

```bash
bash -n bin/wally
bash -n scripts/deploy_production.sh
mix deps.get
mix format --check-formatted
MIX_ENV=test mix compile --warnings-as-errors
MIX_ENV=test mix test
mix sobelow --config
mix hex.audit
gcc -std=c11 -O2 -Wall -Wextra -Werror c_src/wally_step_helper.c -o /tmp/wally-step-helper
for f in frontend/app.js frontend/ui/*.js frontend/sdk/*.js; do node --check "$f"; done
```

| Capability | Status | Release |
| :--- | :---: | :--- |
| Deterministic `PGID` DAG runner, `ETS`/`0600` `DETS` store, `AES-256-GCM` vault, and C11 `wally-step` helper | ✅ Implemented | `v0.1.0` |
| `Flash Elixir` console, `#/docs` portal, Headless mode (`WALLY_SERVE_UI=false`), OpenAPI `3.1.0`, OCI steps, and `/metrics` | ✅ Implemented | `v0.2.0` |
| `.wally.json` GitOps, `uses` templates, `on.pipeline`, `services` sidecars, `:443`/SNI egress, SoD gates, ACL, S3, and `audit.jsonl` | ✅ Implemented | `v0.3.0` |
| Pluggable IAM (`LocalBearer`, `OIDC / JWKS`, `Salus PQC`), Toggleable UI, `WALLY_ROLE` + `runs_on` fleet, and GZIP Tiered Storage | ✅ Implemented | `v0.4.0` |
| Unified `/bin/sh -e` shell (`exec` & `oci`), `bin/wally` CLI, raw JSONC, strict `UNKNOWN_*_FIELD` validation, `/schema/wally.schema.json`, and `env` maps | ✅ Implemented | `v0.5.0` |
| Multi-Forge GitOps (`GitLab` + `GitHub`), outbound `ScmPoller` (`ETag`/`304` LAN/NAT), `POST /pipelines/:id/sync`, monorepo `file_path` + `on.paths`, and org webhooks | ✅ Implemented | `v0.5.0` |
| Fail-closed `DETS` boot + `GET /ready`, zero-DNS `/health`, atomic 3-`DETS` `.tgz` hot backup (`/api/v1/system/backup`), and `WALLY_MASTER_KEY_PREVIOUS` vault rekey | ✅ Implemented | `v0.5.0` |
| Compose `oci-dind` sidecar profile, `k8s/*.yaml` (`PodSecurity: restricted`), `systemd` unit, Prometheus alerts, and Studio Progressive Disclosure (`?v=craft48`) | ✅ Implemented | `v0.5.0` |
| Typed Step Plugins (`WALLY_INPUT_*` zero-shell-interpolation model, 6 built-in plugins, `POST /api/v1/plugins`, and `wally plugins` CLI) | ✅ Implemented | `v0.6.0` |
| Native MCP Server (`POST /api/v1/mcp` Streamable HTTP `2025-03-26` + `wally mcp` `stdio` with 8 tools, 4 `wally://*` resources, and 3 prompts under IAM/ACL) | ✅ Implemented | `v0.6.0` |
| Offline-First Pipeline Marketplace (`EKS`, `AKS`, `Node.js`, `Rust`, `Go`, `SecOps CVE & SBOM Gate` in 1-click Studio `Templates & Actions`, REST, and CLI) | ✅ Implemented | `v0.6.0` |
| Governed 14-Tool MCP Control Plane (`#/mcp`, `GET/PUT /api/v1/mcp/config`, 3 `WALLY_MCP_MODE` security rings, 4 `wally://*` resources, and Segregation-of-Duties operational tools) | ✅ Implemented | `v0.7.0` |
| Layered Plugin SDK (`WallyWest.PluginHost`, Layer 1 `sandbox="allow-scripts"` + `MessageChannel`, Layer 2 `/api/v1/x/<id>/*` gateway with Ed25519 STS + JWKS, `wally_plg_` + OBO, `cost-explorer` 4/4 extension points, and fail-closed RBAC hardening) | ✅ Implemented | `v0.8.0` |
| CI/CD-First Plugin SDK v1 Unification (Layer 0 retired, 100% disabled on Day 0 with `pin_to_menu: false`, 3 bundled Layer 1 zero-daemon `.tgz` plugins, `runs:artifacts:read` + OBO), strict `:verify_peer` TLS + PQC S2S suites, `AES-256-GCM` encrypted `webhook_secret`, `30+30` bilingual guides, and automated GHCR OCI & release assets workflow | ✅ Implemented | `v0.9.0` |
| OCI Plugin Package Distribution, Ed25519 Package Signing & `plugin:storage` KV Permission | 🚧 Planned | `v1.0.0+` |
| Remote Marketplace Catalog Federation (`wally-marketplace.json` Git sync `Contents: Read-only` + Terraform/OpenTofu, Helm, and DB Migration Gate blueprints) | 🚧 Planned | `v1.0.0+` |
| MCP SSE Streaming, DAG Dry-Run Simulation & Automated PR Fix Suggestions | 🚧 Planned | `v1.0.0+` |
| Multi-arch `linux/arm64` + `linux/amd64` GHCR OCI manifest lists and signed SLSA provenance attestations | 🚧 Planned | `v1.0.0+` |
| Optional external Redis queue backend (`WALLY_QUEUE`, `WALLY_REDIS_URL`) | 🚧 Planned | `v1.0.0+` |
| Declarative `matrix` builds and active-active multi-controller high availability | 🚧 Planned | `v1.0.0+` |

## Contributing & Security

Community contributions are welcome. Review [CONTRIBUTING.md](CONTRIBUTING.md) for toolchain versions, zero-inline-style CSP rules, and PR checks. Report security vulnerabilities privately via GitHub Security Advisories as detailed in [SECURITY.md](SECURITY.md).

## License

Distributed under the **Apache License, Version 2.0** (`Apache-2.0`). See [LICENSE](LICENSE) for full terms and [CHANGELOG.md](CHANGELOG.md) for release notes.
