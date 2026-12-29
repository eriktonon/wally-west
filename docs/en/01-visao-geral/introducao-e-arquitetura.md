---
title: "Introduction to Wally West and Its Architecture"
slug: "introducao-e-arquitetura"
sidebar_position: 1
category: "visao-geral"
order: 1
version: "0.9.0"
---

# Introduction to Wally West and Its Architecture

Wally West (`v0.9.0`) is a self-hosted engine for running pipelines as directed acyclic graphs (DAGs). It uses Elixir 1.18.4, Erlang/OTP 27.3.4, and the `Bandit` HTTP server. The same self-contained BEAM release can run on a single node (`WALLY_ROLE=all`, with no PostgreSQL or Redis) or as a dedicated control plane (`WALLY_ROLE=controller`) coordinating a horizontally scalable fleet of remote workers (`WALLY_ROLE=runner`) via HTTP Pull Lease and `runs_on` affinity. It supports Pipeline-as-Code (`.wally.json` with outbound `WallyWest.ScmPoller` `ETag`/`304` auto-sync behind LAN/NAT and on-demand `/api/v1/pipelines/:id/sync`), a **CI/CD-First Layered Plugin SDK** (`WallyWest.PluginHost` at `#/plugins`, **100% disabled on Day 0** with `pin_to_menu: false`, Layer 1 zero-daemon `sandbox="allow-scripts"` + `MessageChannel` frontends shipping 3 bundled `priv/bundled-plugins/*.tgz` extensions, and Layer 2 out-of-process backends behind the `/api/v1/x/<id>/*` gateway with Ed25519 STS and HMAC webhooks), an **MCP Server and Secure LLM Control Plane** (`#/mcp`, `POST /api/v1/mcp`, and `/api/v1/mcp/config` exposing 14 tools governed by `WALLY_MCP_MODE` and Segregation of Duties), **Pipeline Marketplace and Typed Step Actions** (`WALLY_INPUT_*` with zero shell interpolation in Studio `Templates & Actions`), isolation by POSIX user (`wally-step`) or ephemeral OCI container (`image:` with `services` on an `--internal` network and an `egress` proxy for `:443`/SNI), per-pipeline ACLs, an `audit.jsonl` trail, pluggable IAM (`Without Salus` / `LocalBearer`, `OIDC / JWKS`, or `Salus IAM PQC`), Prometheus metrics, and a web console you can toggle at runtime (`WALLY_FRONTEND_ENABLED` and `/api/v1/system/ui`).

![Documentation portal built into Wally West](/docs/img/en-portal-docs-visao-geral.png "The Docusaurus-style three-column #/docs view in the console")

## Quick Walkthrough of New `v0.9.0` Features: CI/CD-First Plugin SDK, MCP, and Marketplace

If you just deployed or upgraded Wally West to `v0.9.0`, use the four step-by-step guides below to operate the new extensibility and AI governance surfaces from the Web Console or `./bin/wally` CLI (zero plugins are active on Day 0, keeping Pipelines, Runs, and the main sidebar completely clean):

| `v0.9.0` Capability | Console Surface & CLI | 3-Step Operational Flow | Step-by-Step Guide |
| :--- | :--- | :--- | :--- |
| **1. Bundled Zero-Daemon CI/CD Plugins (SDK Layer 1)** | `#/plugins` → **`Catalog & Installed`** tab · `./bin/wally plugin-packages catalog` | **1)** Open `#/plugins` to inspect the 3 bundled packages (`artifact-inspector`, `dora-delivery`, and `finops-estimator`, all `disabled` on Day 0); **2)** Click **`Enable`**, grant closed permissions (`runs:artifacts:read`, `runs:read`, `pipelines:read`), and keep `pin_to_menu: false` (or pin to the sidebar if desired); **3)** Inspect SARIF/SBOM/Terraform Plan artifacts inline on runs, DORA metrics on pipelines, or CI costs via `#/x/finops-estimator/`. | [Layered Plugin SDK](#/docs/sdk-plugins-acoplamento-codigo) |
| **2. External HTTP Backend Plugins (SDK Layer 2)** | `#/plugins` → **`Catalog & Installed`** / **`Develop (SDK)`** · `./bin/wally plugin-packages` | **1)** Build `.tgz` via `./package.sh` (`--backend-url` for LAN/prod) and upload `.tgz` + SHA-256 via **`+ Install package`**; **2)** Click **`Enable`** to grant permissions, `pipeline_scope`, and `backend_ack`; **3)** Export one-time `WALLY_PLUGIN_KEY` + `WEBHOOK_SECRET` to the external microservice behind `/api/v1/x/<id>/*`. | [Layered Plugin SDK](#/docs/sdk-plugins-acoplamento-codigo) |
| **3. MCP Server & Governed LLM Control Plane** | `#/mcp` (**`MCP & AI`**) · `./bin/wally mcp` | **1)** Select the active `WALLY_MCP_MODE` ring (`read_only`, `author_only`, or `full`) under **Governance** and click **`Test connection`** (`200 OK · 2025-03-26`); **2)** Copy the IDE snippet under **Connect clients** (Claude Code, Cursor, VS Code, or Antigravity); **3)** Author, lint (`wally_lint_pipeline`), diagnose (`wally_diagnose_run`), and operate pipelines under Segregation of Duties (`SoD`). | [MCP Server for LLMs](#/docs/servidor-mcp-controle-llms) |
| **4. Offline-First Marketplace & Typed Step Actions** | `#/pipelines` or `#/pipelines/new` → **`Templates & Actions`** · `./bin/wally marketplace` / `wally actions` | **1)** Open **`Templates & Actions`** and pick one of the 6 official blueprints (`EKS`, `AKS`, `Node`, `Rust`, `Go`, `SecOps`); **2)** Preload in Studio or instantiate inline; **3)** Reuse the 6 typed Step Actions (`uses: name@1` with `WALLY_INPUT_*` and zero shell interpolation). | [Marketplace & Step Actions](#/docs/marketplace-e-step-actions) |

## Purpose and Scope of v0.9.0

Teams running dedicated servers, internal engineering platforms (such as ADP portals), or isolated corporate networks often spend disproportionate effort maintaining relational databases and distributed brokers just to build packages and orchestrate releases. Release `v0.9.0` delivers full CI/CD capabilities, the **CI/CD-First Layered Plugin SDK** (`WallyWest.PluginHost`, `WallyWest.PluginEvents`, `WallyWest.PluginTaskSupervisor`, 100% disabled on Day 0 with 3 bundled Layer 1 zero-daemon plugins in `priv/bundled-plugins/*.tgz`, the Layer 2 `/api/v1/x/<id>/*` gateway with Ed25519 STS, and `wally plugin-packages` CLI), a 3-ring governed MCP control plane (`WALLY_MCP_MODE=read_only|author_only|full`, 14 tools, 4 `wally://*` resources, and SoD gate enforcement), an offline-first blueprint Marketplace and typed `WALLY_INPUT_*` Step Actions, the `bin/wally` CLI, and Multi-Forge GitOps (`GitLab` and `GitHub`, working out of the box behind LAN/NAT without inbound firewall ports via `WallyWest.ScmPoller`) in roughly `55 MiB` to `110 MiB` of resident memory at idle (depending on online CPU core/scheduler count), keeping local dispatch latency between stages below `70 ms`. It exposes fail-closed `DETS` readiness at `GET /ready`, provides a formal OpenAPI `3.1.0` contract at `/api/v1/openapi.json`, and hardens all execution and RBAC boundaries.

> [!IMPORTANT]
> In `v0.9.0`, each pipeline step specifies its own isolation model. If you omit `image`, commands run in `exec` mode under the dedicated `wally-step` UID (`uid 1001`, `NoNewPrivs=1`, strict `env` allowlist). This mode suits trusted internal pipelines that require very low latency. If you set `image:`, the step runs in an ephemeral OCI container via Podman or Docker with `--network=none` (or an `--internal` network for `services` and the `egress` proxy on `:443`/SNI), `--cap-drop=ALL`, `--security-opt=no-new-privileges`, and `--pids-limit=128`. If no OCI runtime is available, the step fails closed (`IMAGE_RUNTIME_UNAVAILABLE`).

### Node Operating Guarantees

The active queue uses in-memory `ETS` tables (`read_concurrency: true`) with incremental per-key writes to `DETS` (`schema_version: 1`). The engine batches output lines in `500 ms` windows before writing to disk and streams live updates via Server-Sent Events (`GET /api/v1/events`). It truncates logs at a valid UTF-8 boundary when they reach the configurable limit of `1 MiB` per job.

Git connector credentials (`github`, `gitlab`, `azuredevops`, `bitbucket`), outbound notification channels (Discord, Slack, and HMAC-SHA256 webhooks), and step secrets scoped to a pipeline or branch reside in an `AES-256-GCM` vault. The vault uses `HKDF-SHA256`-derived subkeys and context-specific `AAD` in a separate DETS file (`0600` in a `0700` directory). On the execution plane, `erl_child_setup` (`setsid(2)`) starts each subprocess in its own process group. On termination, the engine sends `SIGTERM` to the entire group (`-<pgid>`), followed by `SIGKILL` after `3 s`, and explicitly calls `stop` and `rm` for OCI containers. It returns the slot to the scheduler only after confirming termination in `/proc`.

![Home dashboard with live telemetry](/docs/img/en-inicio-telemetria-real.png "Operational KPIs, success rate, and actual run duration based on live data")

## OTP Supervision Tree

At startup (`WallyWest.Application`), the root supervisor (`:one_for_one`) starts **`16` domain processes + `Bandit`** under `WALLY_ROLE=all` (**`13` processes + `Bandit`** under `WALLY_ROLE=controller`, which omits `Capacity`, `Proc`, and `JobSupervisor`; and **`5` processes** without `Bandit` under `WALLY_ROLE=runner`) in strict dependency order before opening the HTTP socket:

| Order | Supervised Process | Responsibility in the BEAM Runtime |
| :---: | :--- | :--- |
| `1` | `WallyWest.EventRegistry` | Local pub/sub registry for real-time SSE streaming (`/api/v1/events`) and `WallyWest.Events` triggers. |
| `2` | `WallyWest.Auth.Salus` | `ETS` cache for `Ed25519` JWKS, hybrid PQC S2S introspection (`Ed25519+ML-DSA-65`), and Phantom sessions. |
| `3` | `WallyWest.Capacity` | Deterministic semaphore for concurrent slots (`WALLY_SCHEDULER_SLOTS` or online CPU cores; `all` and `runner` roles). |
| `4` | `WallyWest.Integrations` | `AES-256-GCM` vault (`ETS` `:private`, zero-DNS `O(1)` `/health`), SCM connectors, `env`/`file`/`ssh_key` secrets, notifications, and `WALLY_MCP_MODE` override. |
| `5` | `WallyWest.Audit` | Append-only `audit.jsonl` trail with rotation to `audit.jsonl.1` (`0600`) and SHA-256 resource hashes. |
| `6` | `WallyWest.Templates` | Immutable catalog of versioned step templates and Step Actions (`uses: name@version` in `templates.json`). |
| `7` | `WallyWest.PluginTaskSupervisor` | Dedicated `Task.Supervisor` for isolated `.tgz` package extraction, plugin backend health probes, and webhook deliveries. |
| `8` | `WallyWest.PluginHost` | Owns Plugin SDK ETS tables (`:wally_west_plugins`, circuit breaker, OBO delegations, and rate limits), the `priv/bundled-plugins/*.tgz` catalog, `plugins.json` (`pin_to_menu: false` by default), and Ed25519 STS key rotation. |
| `9` | `WallyWest.PluginEvents` | Subscribes to `WallyWest.Events` and dispatches HMAC webhooks (`X-Wally-Signature`) to enabled plugin backends. |
| `10` | `WallyWest.Runners` | `ETS` + `DETS` (`0600`) runner fleet registry, `runs_on` tags, `active`/`draining` state, and SHA-256 hashes of `wally_rnr_*` tokens. |
| `11` | `WallyWest.Queue` | `ETS` queue with incremental `WallyWest.Store` writes, `v0 -> v1` migration, log batching, and global/per-pipeline retention. |
| `12` | `WallyWest.CommitStatus` | Asynchronous commit status updates to the SCM provider for webhook- or poller-triggered runs. |
| `13` | `WallyWest.Proc` | Registry of active `PGID`s with `trap_exit` for POSIX process tree termination and draining on `SIGTERM` (`all` and `runner` roles). |
| `14` | `WallyWest.JobSupervisor` | `DynamicSupervisor` that isolates each locally dispatched job in an ephemeral BEAM process (`all` and `runner` roles). |
| `15` | `WallyWest.Dispatcher` | Topological DAG evaluator (Kahn's algorithm, `needs`, `if`, `approval` gates, `concurrency` groups, `on.pipeline`, `runs_on` leases, and cron). |
| `16` | `WallyWest.ScmPoller` | Outbound GitHub/GitLab branch watcher (`WALLY_SCM_POLL_SECONDS=25`) with conditional `If-None-Match` (`ETag`/`304`), boot baseline, and `{pipeline_id, sha}` deduplication. |
| `17` | `Bandit` + `WallyWest.Router` | HTTP server for `/health`, `/ready`, `/metrics`, `/api/v1/openapi.json`, `/api/v1/plugin-packages*`, `/api/v1/x/*`, `/api/v1/mcp*`, `/api/v1/*`, and the optional console. |

Once the supervisor starts in `all` and `runner` roles, the boot sequence performs a deterministic sweep for orphaned temporary artifacts (`StepServices.sweep/0`, `EgressProxy.sweep/0`, and `SecretFiles.sweep/0`).

```mermaid
flowchart TD
    Client["Web console, MCP agents, ADP BFF, or SCM webhook"] --> Router["Bandit + WallyWest.Router"]
    Poller["WallyWest.ScmPoller (Outbound ETag/304 LAN/NAT)"] --> Dispatcher["WallyWest.Dispatcher (Kahn DAG + runs_on)"]
    Router --> Auth["WallyWest.Auth.Provider (LocalBearer | GenericOidc | Salus)"]
    Router --> Mcp["WallyWest.Mcp (14 Tools + 4 Resources + WALLY_MCP_MODE + SoD)"]
    Router --> Plg["WallyWest.PluginHost (#/plugins SDK v1 · Layers 1 & 2 + Ed25519 STS)"]
    Router --> Dispatcher
    Router --> Vault["WallyWest.Integrations (AES-256-GCM + Outbound)"]
    Router --> Runners["WallyWest.Runners (Pull Lease Fleet)"]
    Plg --> Vault
    Mcp --> Dispatcher
    Dispatcher --> Capacity["WallyWest.Capacity (Slots)"]
    Dispatcher --> Queue["WallyWest.Queue (ETS + DETS v1)"]
    Dispatcher --> JobSup["WallyWest.JobSupervisor"]
    JobSup --> Proc["WallyWest.Proc (Port + PGID)"]
    Proc --> Helper["exec mode: wally-step-helper (uid 1001)"]
    Proc --> Oci["image mode: Podman / Docker (--network=none)"]
```

## Headless / API-Only Mode (`WALLY_SERVE_UI=false`) for ADP and External Tools

When Wally West serves as the execution engine behind an enterprise engineering portal (such as an internal developer portal or an ADP BFF at `https://adp.example.internal`) or a CLI/GitOps orchestrator, you may not need the built-in web interface. Set `WALLY_SERVE_UI=false` to enable headless mode. Requests to `/`, `/app.js`, `/app.css`, `/fonts/*`, and `/docs/img/*` immediately return a JSON `404` (`{"error": "NOT_FOUND"}`), so visual assets need not be present on disk.

All programmatic interfaces remain available without the frontend: `/api/v1/*` routes, the formal OpenAPI `3.1.0` contract at `GET /api/v1/openapi.json`, the `GET /api/v1/events` SSE stream, the `GET /metrics` endpoint, and `POST /api/v1/webhooks/:provider` receivers. The `GET /health` check reports `"serve_ui": false` and `"ui_mode": "headless"`.

For machine-to-machine integrations behind BFF proxies, combine `WALLY_SERVE_UI=false` with `WALLY_COOKIE_AUTH_ENABLED=false` (to disable browser cookie sessions) and `WALLY_CORS_ORIGINS` (if you authorize external web clients). Using only `Authorization: Bearer <token>` authentication (`WALLY_ADMIN_TOKEN` or a Salus IAM S2S token) prevents the `Origin != Host` CSRF check from incorrectly blocking requests that gateways such as ADP forward.

### Check Node Readiness

```bash
## Comment inside a fenced block (ignored by the heading extractor)
curl -fsS http://127.0.0.1:8390/health
curl -fsS http://127.0.0.1:8390/ready
```

## v0.9.0 Topologies: WALLY_ROLE, Pluggable IAM Without Salus, and a Switchable Console

Release `v0.9.0` consolidates distributed operation across three independent dimensions. See the specification in `docs/ARCHITECTURE.md` and the practical guide [Deployment Topologies: OneAll, Without Salus, Dedicated Runners, and Kubernetes](#/docs/topologias-oneall-sem-salus-runners-e-kubernetes).

For execution scaling, `WALLY_ROLE` determines at startup whether the process runs in `OneAll` mode (`all`, controller plus embedded `"local"` executor), as a dedicated controller (`controller`, `scheduler_slots: 0`), or as a stateless worker (`runner`, with no HTTP listener or access to `WALLY_MASTER_KEY`). Workers connect via HTTP Pull using static `wally_rnr_*` tokens or elastic self-enrollment (`WALLY_RUNNER_BOOTSTRAP_TOKEN` at `/api/v1/runners/enroll`). They claim steps that match `runs_on`, use the `lease_epoch` fencing token, and exchange `$WALLY_ARTIFACTS` over SHA-256-verified streams. This separation lets you deploy the controller as a `StatefulSet` (`replicas: 1` RWO) and runner pools as a `Deployment` with an `HPA` on Kubernetes.

For identity, `WallyWest.Auth.Provider` makes Salus IAM optional. You can run entirely **without Salus** (on an open RFC1918 LAN, with a static `WALLY_ADMIN_TOKEN` bearer token and a dedicated login screen, or with `OIDC / JWKS` using `EdDSA`/`RS256` against Keycloak, Entra ID, or Okta). Alternatively, configure `Salus IAM PQC` in the encrypted vault (`/api/v1/integrations/iam`). `WALLY_ADMIN_TOKEN` remains available as a *break-glass* credential. Separately, `WallyWest.SystemUi` lets you enable, disable, or lock the web console (`WALLY_FRONTEND_ENABLED`, `WALLY_FRONTEND_LOCKED`, and `/api/v1/system/ui` with `409 UI_DISABLE_LOCKOUT_RISK` lockout protection).

## When to Use Wally West vs. Distributed Runners

Build volume and network isolation requirements determine whether to run in `OneAll` mode or expand to a remote `WALLY_ROLE=runner` fleet:

| Criterion | Wally West `v0.9.0` (`OneAll` or `WALLY_ROLE` Fleet) | Traditional Platforms (Coordinator + Database + Broker) |
| :--- | :--- | :--- |
| Topology and dependencies | Single binary without PostgreSQL/Redis, scales from `OneAll` to a controller and an HTTP Pull / K8s fleet | Central coordinator + PostgreSQL + Redis + external agents |
| Orchestration overhead per job | Under `70 ms` on the `"local"` executor or direct HTTP long polling with `64 KiB` streaming chunks | Between `5 s` and `25 s` (broker queue, ZIP cache, and intermediate startup steps) |
| Execution isolation | Two options on any runner: UID `1001` (`NoNewPrivs=1`, `CapBnd=0xe1`) or OCI container (`--network=none` / `--internal`) | Dedicated VM or ephemeral container on a remote node |
| Local storage limit | Single-writer DETS controller (`2 GB` per table) with automatic retention and optional S3/MinIO for artifacts | Horizontally scalable storage in a relational database and S3 object storage |

> [!TIP]
> Start with `WALLY_ROLE=all` (`OneAll`) for dispatch times under `70 ms` without an external database. When you need to isolate heavy builds, GPUs, or Kubernetes pools, switch the central node to `WALLY_ROLE=controller` and attach dedicated workers selected by `runs_on`.
