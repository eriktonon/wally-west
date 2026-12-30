**Language:** English | [Português (Brasil)](README.pt-BR.md)

# Wally West: Self-Hosted Elixir/OTP CI/CD & DAG Pipeline Runner (`v0.9.0`)

[![CI](https://github.com/eriktonon/wally-west/actions/workflows/ci.yml/badge.svg)](https://github.com/eriktonon/wally-west/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/eriktonon/wally-west)](https://github.com/eriktonon/wally-west/releases/latest)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![Portal](https://img.shields.io/badge/website-wallywest.eriktonon.com-4B275F)](https://wallywest.eriktonon.com)

Wally West is a lightweight self-hosted CI/CD and DAG workflow runner built on Elixir 1.18 and Erlang/OTP 27 (`Bandit` + `Plug`), licensed under Apache-2.0. No PostgreSQL or Redis server is required: pipeline state runs in memory (`ETS`) backed by `0600` `DETS` files on disk, with optional `.log.gz` offloading for long histories.

Local steps start in under `70 ms` through a small C11 privilege-drop binary (`wally-step-helper`), or inside rootless Podman/Docker containers when `image` is set. One OTP release covers single-node installs (`WALLY_ROLE=all`) as well as split `controller` and stateless HTTP-pull `runner` fleets, with an embedded 14-tool **Model Context Protocol (MCP)** server (`stdio` and Streamable HTTP) and optional post-quantum IAM coupling via [Salus IAM Auth](https://github.com/eriktonon/salus-iam-auth).

| Engine | External DB / Broker | Local Step Cold Start | Native MCP Server | Sandboxed UI Plugin SDK | Where Another Tool Fits Better |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Wally West (`v0.9.0`)** | None (`ETS` + `DETS`, `0` SQL) | `< 70 ms` (`C11` UID drop) | 14 tools (`read_only` / `author_only` / `full`) | Bundled `.tgz` iframes + Ed25519 STS proxy (off on Day 0) | Multi-controller active-active SQL clusters |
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

Skipping PostgreSQL keeps idle RAM around `55-110 MiB` and reduces backups to a single atomic `.tgz` (`./bin/wally backup`). In return, the `DETS`-backed controller runs as a single writer (`replicas: 1`; active-active multi-controller HA is planned for `v1.0+`), while horizontal build capacity scales by adding stateless `WALLY_ROLE=runner` workers.

Inline logs fit small installs without extra setup. Once a node passes `500` runs or `256 MiB`, enable `WALLY_TIERED_STORAGE_ENABLED=true` so finished logs move to `.log.gz` files (`~500 B` per job in `DETS`, or `~250 MB` across `500,000` retained jobs, well under Erlang's `2 GB` `DETS` file ceiling).

## Runtime Topologies (`WALLY_ROLE`)

A single release image switches supervision trees at boot based on `WALLY_ROLE`. Incoming `.wally.json` graphs are checked with Kahn's algorithm (up to `64` steps and depth `16`).

| `WALLY_ROLE` | Supervised Processes | HTTP Port | Disk State (`0600` `DETS`) | Typical Use |
| :--- | :--- | :--- | :--- | :--- |
| `all` *(default)* | 16 domain processes + `Bandit` | `:8390` | `wally-west` / `wally-integrations` / `wally-runners` | Single server running API, optional UI, vault, GitOps poller, and local job slots. |
| `controller` | 13 processes + `Bandit` | `:8390` | `wally-west` / `wally-integrations` / `wally-runners` | Control plane (`scheduler_slots: 0`) dispatching 100% of jobs to remote workers. |
| `runner` | 5 processes (`start_http: false`) | None | Stateless (no `WALLY_MASTER_KEY` on node) | Outbound worker claiming `runs_on` jobs over HTTPS Pull-Lease (`wally_rnr_*`). |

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
| **Pluggable IAM** | Runs standalone with `WALLY_ADMIN_TOKEN` or standard `OIDC / JWKS` (Keycloak / Entra ID / Okta). Optional coupling with [Salus IAM Auth](https://github.com/eriktonon/salus-iam-auth) (`v1.2.1+`) adds Phantom sessions, post-quantum S2S tokens (`Ed25519+ML-DSA-65` / RFC 10073), and Four-Eyes `forbid_trigger_author` checks. | `#/integracoes` / `wally status` | [07. Salus IAM PQC Coupling](docs/en/04-integracoes-e-cofre/07-acoplamento-salus-iam-pqc.md) |
| **Templates & Step Actions** | 6 offline `.wally.json` blueprints (`EKS` / `AKS` / `Node` / `Rust` / `Go` / `SecOps`) and 6 typed Step Actions (`uses: name@1`) passing inputs strictly through `WALLY_INPUT_*` env vars with zero shell string interpolation. | `#/pipelines/new` / `wally marketplace` | [13. Marketplace & Step Actions](docs/en/03-guia-de-steps-e-dag/13-marketplace-e-step-actions.md) |
| **Layered Plugin SDK (`v1`)** | Ships **100% disabled on Day 0** (`pin_to_menu: false` keeps the sidebar clean). Includes 3 bundled zero-daemon `.tgz` packages (`artifact-inspector` for SARIF/SBOM/Terraform plans, `dora-delivery`, `finops-estimator`) inside `sandbox="allow-scripts"` iframes, plus an `/api/v1/x/<id>/*` proxy with 60 s Ed25519 STS tokens and OBO for external backends (`examples/plugins/cost-explorer/`). | `#/plugins` / `wally plugin-packages` | [09. Layered Plugin SDK](docs/en/04-integracoes-e-cofre/09-sdk-plugins-acoplamento-codigo.md) |
| **14-Tool MCP Server** | Streamable HTTP (`POST /api/v1/mcp`) and `stdio` (`wally mcp`) endpoint for Claude Code, Cursor, VS Code, or Antigravity. Controlled by `WALLY_MCP_MODE` (`read_only` / `author_only` / `full`) without exposing vault secret values. | `#/mcp` / `wally mcp` | [08. MCP Server for LLMs](docs/en/04-integracoes-e-cofre/08-servidor-mcp-controle-llms.md) |

![Cost Explorer SDK v1 plugin running inside a sandboxed iframe](docs/img/en-plugins-sdk-cost-explorer.png)

![MCP control station with JSON-RPC probe and ring settings](docs/img/en-mcp-estacao-governanca.png)

## Production Operations & Key Environment Variables

Ready-to-apply manifests are included for Kubernetes under `PodSecurity: restricted` ([`k8s/`](k8s/)), bare-metal Linux ([`deploy/systemd/wally-west.service`](deploy/systemd/wally-west.service)), and Prometheus ([`deploy/prometheus-alerts.yml`](deploy/prometheus-alerts.yml)). Full variable definitions live in [`.env.example`](.env.example) and [Docker Compose & Variables](docs/en/02-operacao-e-deploy/instalacao-docker-compose-e-variaveis.md).

| Variable | Default | Purpose |
| :--- | :--- | :--- |
| `WALLY_MASTER_KEY` | Required in `prod` | Hex secret (`>= 16` B; `openssl rand -hex 32`) keying the `AES-256-GCM` vault (`WALLY_MASTER_KEY_PREVIOUS` enables live `/api/v1/system/vault/rekey`). |
| `WALLY_ADMIN_TOKEN` | Empty | Local Bearer token (`Authorization: Bearer ...`). When unset without required IAM, admin calls are restricted to loopback/RFC1918 IPs. |
| `WALLY_ROLE` | `all` | Node mode: `all` / `controller` / `runner`. |
| `WALLY_CONTROLLER_URL` / `WALLY_RUNNER_BOOTSTRAP_TOKEN` | Empty | Controller URL and shared secret used by `WALLY_ROLE=runner` workers for auto-enrollment (`POST /api/v1/runners/enroll`). |
| `WALLY_OCI_RUNTIME` / `WALLY_EGRESS_ALLOWLIST` | `auto` / Empty | Container runtime (`podman` or `docker`) and allowed `host:443` targets when a step sets `network: "egress"`. |
| `WALLY_SERVE_UI` / `WALLY_MCP_MODE` | `true` / `full` | Toggles the embedded web console and caps MCP mutations (`read_only` / `author_only` / `full`). |
| `WALLY_SCM_POLL_SECONDS` | `25` | Outbound GitHub/GitLab `ETag` polling interval (`0` disables). |
| `WALLY_TIERED_STORAGE_ENABLED` | `false` | Compresses completed logs to `.log.gz` and pruned runs to `.jsonl.gz` archives. |

## Documentation (`30` Bilingual Guides) & Local Verification

In UI mode, `#/docs` renders all 30 guides offline (`?lang=en` for English). You can also browse them directly in the repository:

| Track | Guides (`docs/en/`) |
| :--- | :--- |
| **1. Architecture** | [Introduction & Architecture](docs/en/01-visao-geral/introducao-e-arquitetura.md) · [OTP Supervision & Kubernetes (`docs/ARCHITECTURE.md`)](docs/ARCHITECTURE.md) |
| **2. Operations** | [Docker Compose & Variables](docs/en/02-operacao-e-deploy/instalacao-docker-compose-e-variaveis.md) · [Topologies & Kubernetes](docs/en/02-operacao-e-deploy/topologias-oneall-sem-salus-runners-e-kubernetes.md) · [Remote Runners & `runs_on`](docs/en/04-operacao-e-producao/frota-runners-remotos-e-runs-on.md) · [Tiered Storage](docs/en/02-operacao-e-deploy/armazenamento-em-camadas-historico-e-escala.md) · [Backup & Upgrade](docs/en/02-operacao-e-deploy/backup-restore-upgrade-e-rotacao.md) · [Roadmap & Limits](docs/en/02-operacao-e-deploy/roadmap-limites-e-features.md) |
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
