---
title: "MCP Server and Secure LLM Control Plane"
slug: "servidor-mcp-controle-llms"
sidebar_position: 8
category: "integracoes-e-cofre"
order: 8
related_route: "#/mcp"
version: "0.9.0"
---

# MCP Server and Secure LLM Control Plane

The **`#/mcp`** station (`WallyWest.Mcp`, `POST /api/v1/mcp`, `GET/PUT /api/v1/mcp/config`, and `./bin/wally mcp`) embeds a **Model Context Protocol** server directly inside the BEAM controller so AI coding agents (Claude Code, Cursor, VS Code Copilot, and Google Antigravity) can inspect, diagnose, author, and operate CI/CD pipelines under RBAC/ACL enforcement, live operational permission rings (`WALLY_MCP_MODE`), and **Segregation of Duties (`SoD`)**.

The server speaks **JSON-RPC 2.0 Streamable HTTP** (`POST /api/v1/mcp` for request/response calls and `GET /api/v1/mcp` with `Accept: text/event-stream` for proactive SSE streaming of `notifications/wally/run_status` and `notifications/wally/gate_waiting`, negotiating protocol revision `"2025-03-26"` by default and `"2024-11-05"`, supporting JSON-RPC batches up to `64` messages, returning `202` with an empty body for notifications, requiring `Content-Type: application/json` `415`, setting `Cache-Control: no-store`, and rejecting cross-site cookie calls with `403 FORBIDDEN_CROSS_SITE`). For desktop editors that launch a local subprocess, `./bin/wally mcp` provides a zero-dependency `stdio` bridge to the authenticated HTTP endpoint.

```mermaid
flowchart LR
    Agent["Claude Code / Cursor / VS Code / Antigravity"] -->|"Streamable HTTP (POST + GET SSE /api/v1/mcp) or stdio (wally mcp)"| Router["WallyWest.Router (IAM + Anti-CSRF + No-Store)"]
    Station["#/mcp Station (JSON-RPC Probe + Active Ring)"] -->|"GET/PUT /api/v1/mcp/config"| Gov["WALLY_MCP_MODE Governance (DETS + :persistent_term)"]
    Router --> Mcp["WallyWest.Mcp (15 Tools + 4 Resources + 3 Prompts + SSE)"]
    Gov --> Mcp
    Mcp -->|"Ring 1: read_only (11/15 Zero-Leak)"| Obs["Status, Pipelines, Runs 404, Diagnose, DAG Dry-Run Simulation"]
    Mcp -->|"Ring 2: author_only (12/15 :pipelines_write)"| Auth["Schema, Lint, Catalogs, Save Pipeline (409 GITOPS_READONLY)"]
    Mcp -->|"Ring 3: full (15/15 :runs_operate + SoD Gate)"| Ops["Trigger Run, Cancel Run, Decide Approval (author != approver)"]
```

## Using the `#/mcp` Station in the Web Console

The **`MCP & AI`** (`#/mcp`) station gives SRE and platform engineers a zero-CLI control surface to verify, govern, and connect AI agents:

- **4 live telemetry KPI cards**: show the active **Server mode** (`full`, `author_only`, `read_only`), **Enabled tools** (`14/14`, `11/14`, `10/14`), **Policy** (`Editable` vs. `Locked by environment`), and **MCP Connection** probe status.
- **1-click JSON-RPC probe (`Test connection`)**: runs a live `initialize (2025-03-26)` + `ping` + `tools/list` handshake against `POST /api/v1/mcp` using the active session, reporting HTTP status (`200 OK`), round-trip latency in milliseconds, and negotiated protocol revision.
- **Three focused tabs**:
  1. **Governance**: switch between the 3 security rings with a draft preview before clicking **`Save mode`** (or shows a read-only lock notice when `WALLY_MCP_MODE_LOCKED=true`).
  2. **Tools `X/14`**: inspect all 14 tools grouped by domain with instant search and live preview of which tools will be enabled or blocked under the selected draft ring.
  3. **Connect clients `3`**: copy-ready Streamable HTTP URL, `wally mcp` `stdio` command, and client tabs for **Claude Code**, **Cursor / Antigravity**, and **VS Code**.

![#/mcp station Governance tab with live 200 OK JSON-RPC probe](/docs/img/en-mcp-estacao-governanca.png "#/mcp station: 4 top KPI cards, Test connection returning 200 OK (2025-03-26), and WALLY_MCP_MODE security ring cards")

## End-to-End Walkthrough: Configuring and Using MCP from Scratch

Follow these 5 steps to connect your AI coding assistant (Claude Code, Cursor, VS Code, or Google Antigravity) to Wally West under full operational governance:

1. **Choose the permission ring under `#/mcp` → `Governance`**:
   - Open **`MCP & AI`** (`#/mcp`) from the left sidebar (or click **`MCP guide`** in the station header anytime to jump back here).
   - Pick the security ring for your controller:
     - **`read_only` (`10/14` tools)**: recommended for locked-down production — agents diagnose failed runs (`wally_diagnose_run`), browse catalogs, and validate `.wally.json` (`wally_lint_pipeline`), with zero mutation rights.
     - **`author_only` (`11/14` tools)**: adds Studio pipeline authoring (`wally_save_pipeline`) while keeping triggers and approvals blocked.
     - **`full` (`14/14` tools)**: also enables run dispatch (`wally_trigger_run`), cancellation (`wally_cancel_run`), and gate decisions (`wally_decide_approval`), strictly bounded by ACL and Segregation of Duties (`SoD`).
   - Click **`Save mode`** (or lock it permanently via `WALLY_MCP_MODE_LOCKED=true`).
2. **Run the live JSON-RPC probe (`Test connection`)**:
   - Click **`Test connection`** in the top-right header of `#/mcp`.
   - Confirm the **MCP Connection** KPI card reports **`200 OK`**, round-trip latency in milliseconds, and negotiated protocol **`2025-03-26`**.
3. **Issue the agent Bearer credential (preserving SoD gates)**:
   - For local single-user setups or break-glass checks, you can pass `WALLY_ADMIN_TOKEN`.
   - For team/production controllers with **Salus IAM** or **OIDC**, mint a dedicated service identity/token for the AI agent (`wally:read`, `wally:pipelines:write`, and/or `wally:runs:operate` in `#/auth`). Runs triggered by the agent then record the agent's own principal in `triggered_by`, guaranteeing it cannot self-approve `"forbid_trigger_author": true` gates.
4. **Paste the client snippet into your IDE (`#/mcp` → `Connect clients`)**:
   - Switch to the **`Connect clients`** tab, select **Claude Code**, **Cursor / Antigravity**, or **VS Code**, click **Copy** (pre-filled with your active controller URL), and insert the Bearer credential from step 3.
5. **Run real engineering workflows in your IDE chat**:
   - **AI-assisted pipeline authoring**: ask *"Use the Wally West MCP server to inspect the `rust-microservice-hardened` blueprint, adapt it for `billing-api`, validate it with `wally_lint_pipeline`, and save it via `wally_save_pipeline`"*.
   - **Instant failed-run RCA**: ask *"Run `wally_diagnose_run` on the latest failed run and summarize the root cause and remediation hints"*.
   - **SoD gate verification**: trigger a pipeline containing an `approval` step (`forbid_trigger_author: true`) via `wally_trigger_run`, confirm `wally_decide_approval` from the same agent identity is blocked with `403 FORBIDDEN`, and approve it from a distinct human session in `#/jobs`.

## Three-Ring Runtime Governance (`WALLY_MCP_MODE` and `WALLY_MCP_MODE_LOCKED`)

Rather than granting unrestricted mutation rights to every connected MCP client, Wally West lets platform administrators cap LLM operational capabilities across the entire controller using three concentric security rings (`read_only < author_only < full`), independent of individual IAM tokens:

| Mode (`WALLY_MCP_MODE`) | Enabled Tools (`tools_enabled_count`) | Permitted Scope for AI Agents | Blocked Tools (`403 MCP_MODE_FORBIDDEN`) |
| :--- | :---: | :--- | :--- |
| `read_only` | `11 / 15` | Fleet observability, failed-run root-cause analysis (`wally_diagnose_run`), zero-leak secret name lookup, schema/catalog inspection, `wally_lint_pipeline` validation, and `wally_simulate_dag` pre-flight dry-runs. | `wally_save_pipeline`, `wally_trigger_run`, `wally_cancel_run`, and `wally_decide_approval`. |
| `author_only` | `12 / 15` | Everything in `read_only` plus audited Studio pipeline creation and updates via `wally_save_pipeline` (enforcing `:pipelines_write` and `409 GITOPS_READONLY`). | `wally_trigger_run`, `wally_cancel_run`, and `wally_decide_approval`. |
| `full` *(default)* | `15 / 15` | Everything in `author_only` plus manual run dispatch (`wally_trigger_run`), run cancellation (`wally_cancel_run`), and manual approval gate decisions (`wally_decide_approval` under SoD). | None blocked by mode; IAM, per-pipeline ACL, and SoD gates remain strictly enforced. |

### Configuration Precedence and Environment Lock

The active MCP mode resolves in `O(1)` via `:persistent_term` backed by the `DETS` vault (`{:system, :mcp_config}`) in strict precedence order:

1. **`env_locked` (`WALLY_MCP_MODE_LOCKED=true`)**: freezes the boot-time `WALLY_MCP_MODE` value and rejects any runtime change via `PUT /api/v1/mcp/config` or the `#/mcp` station with `409 MCP_MODE_LOCKED_BY_ENV`. Recommended for regulated production controllers where LLMs serve strictly as diagnostic copilots (`WALLY_MCP_MODE=read_only` + `WALLY_MCP_MODE_LOCKED=true`).
2. **`ui_override` (`PUT /api/v1/mcp/config`)**: when `WALLY_MCP_MODE_LOCKED=false`, administrators holding `:iam_admin` or `:vault_manage` can switch the active ring live without restarting the BEAM VM, recording `mcp_config.put` in `audit.jsonl` and broadcasting `mcp_config_updated` over SSE. Modes outside `full | author_only | read_only` return `422 INVALID_MCP_MODE`.
3. **`env_default` / `default`**: falls back to `WALLY_MCP_MODE` from the environment when no override is persisted, or `"full"` by default.

```bash
# Inspect active mode, environment lock state, and the 14-tool governance matrix (enabled: true|false)
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/mcp/config | jq '{mode, source, locked, tools_total, tools_enabled_count}'

# Switch connected LLM agents to read-only / RCA mode at runtime (requires :iam_admin or :vault_manage)
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/mcp/config \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"mode": "read_only"}'
```

## Complete Matrix of the 15 MCP Tools Across the 3 Security Rings

Every MCP tool executes under the caller's authenticated principal (`LocalBearer`, `OIDC / JWKS`, or `Salus IAM PQC`) and never reads decrypted secret values or `sha256_prefix` digests from the `AES-256-GCM` vault.

### 1. Observability & Root-Cause Analysis (`min_mode: "read_only"`)

| MCP Tool | IAM / ACL Guard | Arguments | Behavior and AppSec Guarantees |
| :--- | :--- | :--- | :--- |
| `wally_system_status` | `:read` | `{}` | Returns `/health`, `/ready` (`dets_ok`), ACL-visible pipeline count, and active `WALLY_MCP_MODE` state. |
| `wally_list_pipelines` | `:read` + `acl.read` | `q` *(optional)*, `origin` (`all \| studio \| git`), `limit` (`1..200`, default `50`) | Lists strictly the pipelines visible to the caller via `WallyWest.Acl.visible_pipelines/1`. |
| `wally_list_runs` | `:read` + `acl.read` (`404` anti-enumeration) | `pipeline_id` *(optional)*, `status` *(optional)*, `limit` (`1..100`, default `25`) | Lists visible runs; returns anti-enumeration `404 NOT_FOUND` whenever `pipeline_id` is hidden by ACL or missing. |
| `wally_diagnose_run` | `:read` + `acl.read` (`404` if hidden) | `run_id` *(required)*, `max_log_bytes` (`512..65536`, default `8192`) | Correlates DAG step statuses, `exit_code`, `error`, `unmatched_runs_on`, failed JUnit cases (`failed_cases`), pre-redacted (`[redacted]`) log tails, and actionable RCA `hints`. |
| `wally_list_secret_names` | `:read` + ACL filter | `pipeline_id` *(optional)* | **Zero-leak**: projects strictly `["name", "type", "pipelines", "branches"]` for secrets visible to the caller, omitting secret values and hashes. |

### 2. Pipeline Authoring & Validation (`read_only` for discovery/lint · `author_only` for save)

| MCP Tool | Minimum Ring & Guard | Arguments | Behavior and AppSec Guarantees |
| :--- | :--- | :--- | :--- |
| `wally_get_schema` | `read_only` · `:read` | `{}` | Returns the official Draft 2020-12 JSON Schema for `.wally.json`. |
| `wally_lint_pipeline` | `read_only` · `:read` | `pipeline` (object or JSON/JSONC string) or `content` | Validates strict contract keys (`UNKNOWN_*_FIELD`), Kahn DAG acyclicity, bounds, and `WALLY_INPUT_*` bindings without persisting. |
| `wally_simulate_dag` | `read_only` · `:read` + `acl.read` | `content` (or `pipeline`) OR `pipeline_id`, `runner_cost_per_minute_usd` *(default `0.008`)*, `workspace_id` *(default `"default"`)* | **Zero-side-effect dry-run**: expands `strategy.matrix` and templates, computes topological execution `waves`, estimates `critical_path_p50_ms` / `critical_path_p95_ms` from ACL-filtered historical telemetry, flags `unmatched_runs_on` tags without online runners, and calculates `estimated_compute_minutes` and `estimated_cost_usd`. |
| `wally_list_plugins` | `read_only` · `:read` | `category` *(optional)*, `source` (`all \| builtin \| custom`) | Lists available DAG Step Actions (`uses: name@version`) and their typed `WALLY_INPUT_*` schemas. |
| `wally_list_marketplace` | `read_only` · `:read` | `lang` (`pt-BR \| en`), `category` *(optional)*, `q` *(optional)* | Lists the 6 official Marketplace blueprints with referenced plugins and required vault secret names. |
| `wally_get_marketplace_blueprint` | `read_only` · `:read` | `slug` *(required)*, `lang` (`pt-BR \| en`) | Returns the full ready-to-run `.wally.json` definition for the requested blueprint `slug`. |
| `wally_save_pipeline` | `author_only` · `:pipelines_write` + ACL `operate` | `pipeline` *(req.)*, `id` *(optional)*, `upsert` (`boolean`, default `false`) | Creates or updates a Studio pipeline while enforcing ACL/upstream checks, **`409 GITOPS_READONLY`** on Git-bound pipelines, and append-only `WallyWest.Audit` logging. |

### 3. Operational Control & Segregation-of-Duties Gates (`min_mode: "full"`)

| MCP Tool | Minimum Ring & Guard | Arguments | Behavior and SoD Guarantees |
| :--- | :--- | :--- | :--- |
| `wally_trigger_run` | `full` · `:runs_operate` + `acl.operate` | `pipeline_id` *(req.)*, `revision`, `env`, `parameters` | Drops any caller-supplied `triggered_by` field and **pins the real authenticated identity** via `WallyWest.Gate.identity(ctx)`, appending `run.trigger` to `audit.jsonl`. |
| `wally_cancel_run` | `full` · `:runs_operate` + `acl.operate` | `run_id` *(required)* | Cancels all active or gated jobs of the run (`PGID` trees and OCI containers), appending `run.cancel` to `audit.jsonl` (`409 NOT_CANCELLABLE` if already terminal). |
| `wally_decide_approval` | `full` · `:runs_operate` + `acl.operate` + **SoD Gate** | `job_id` *(req.)*, `decision` (`approve \| reject`), `note` *(optional)* | Enforces `approval.roles` and **Segregation of Duties (`forbid_trigger_author: true`)**: if the same LLM identity/token triggered the run via `wally_trigger_run`, self-approval is rejected with **`403 FORBIDDEN`**, requiring a distinct human or service approver. |

> [!IMPORTANT]
> To guarantee an autonomous agent can never trigger and self-approve its own production deployment, issue a dedicated service identity for the LLM (via Salus IAM or OIDC) and set `"forbid_trigger_author": true` on production `approval` gates — or lock the controller to `WALLY_MCP_MODE=author_only`.

## Client Configuration Snippets (Claude Code, Cursor, VS Code, and Google Antigravity)

The `#/mcp` station generates ready-to-copy snippets pre-populated with your active controller URL alongside the 1-click **`Test connection`** JSON-RPC probe (`initialize 2025-03-26` + `ping` + `tools/list`). Connect using either direct **Streamable HTTP** or the CLI **`stdio`** bridge.

![Connect clients tab inside #/mcp showing copyable snippets for Claude Code, Cursor/Antigravity, and VS Code](/docs/img/en-mcp-conectar-clientes.png "Connect clients tab in #/mcp: Streamable HTTP and stdio endpoints with ready-to-paste IDE snippets")

> [!TIP]
> **Cursor vs. Google Antigravity schema difference**: inside the **Cursor / Antigravity** tab, note that Cursor expects `"url"` under `mcpServers.<name>`, whereas Google Antigravity (`mcp_config.json`) expects **`"serverUrl"`**. Both JSON blocks below already use the exact key required by each client.

### Option A: Direct Streamable HTTP (`2025-03-26` — Recommended)

- **Claude Code (CLI)**:

```bash
claude mcp add --transport http wally-west http://127.0.0.1:8390/api/v1/mcp \
  --header "Authorization: Bearer ${WALLY_ADMIN_TOKEN}"
```

- **VS Code (`.vscode/mcp.json`)**:

```json
{
  "servers": {
    "wally-west": {
      "type": "http",
      "url": "http://127.0.0.1:8390/api/v1/mcp",
      "headers": {
        "Authorization": "Bearer ${input:wally_token}"
      }
    }
  },
  "inputs": [
    {
      "type": "promptString",
      "id": "wally_token",
      "description": "Wally West Bearer Token (WALLY_ADMIN_TOKEN or OIDC/Salus JWT)",
      "password": true
    }
  ]
}
```

- **Cursor (`~/.cursor/mcp.json`)**:

```json
{
  "mcpServers": {
    "wally-west": {
      "url": "http://127.0.0.1:8390/api/v1/mcp",
      "headers": {
        "Authorization": "Bearer YOUR_WALLY_TOKEN"
      }
    }
  }
}
```

- **Google Antigravity (`mcp_config.json`)**:

```json
{
  "mcpServers": {
    "wally-west": {
      "serverUrl": "http://127.0.0.1:8390/api/v1/mcp",
      "headers": {
        "Authorization": "Bearer YOUR_WALLY_TOKEN"
      }
    }
  }
}
```

### Option B: Local `stdio` Bridge (`./bin/wally mcp`)

Use `stdio` when your desktop client expects a local command or when `WALLY_ADMIN_TOKEN` already lives in your workspace `./.env`:

```json
{
  "mcpServers": {
    "wally-west": {
      "command": "/usr/local/bin/wally",
      "args": ["mcp", "--url", "http://127.0.0.1:8390"],
      "env": {
        "WALLY_TOKEN": "YOUR_WALLY_TOKEN"
      }
    }
  }
}
```

## The 4 MCP Resource Families (`wally://*`) and 3 Guided Prompts

Alongside the 14 tools, `WallyWest.Mcp` serves `resources/list`, `resources/templates/list`, `resources/read`, `prompts/list`, and `prompts/get`:

| Kind | URI / Name | Returned Payload |
| :--- | :--- | :--- |
| Resource | `wally://schema/pipeline` | Complete Draft 2020-12 JSON Schema for `.wally.json`. |
| Resource | `wally://catalog/plugins` | Full JSON catalog of built-in and custom DAG Step Actions (`WallyWest.Plugins`). |
| Resource | `wally://catalog/marketplace` | Consolidated catalog of all 6 official Marketplace blueprints. |
| Resource / Template | `wally://marketplace/{slug}` | Individual `.wally.json` blueprint manifest by `slug` (supports `?lang=en` or `?lang=pt-BR`). |
| Prompt | `author_ci_pipeline` | Guided workflow to author an idiomatic `.wally.json` (`stack`, `deploy_target`) reusing curated plugins and validating via `wally_lint_pipeline` before `wally_save_pipeline`. |
| Prompt | `harden_pipeline_secops` | DevSecOps workflow to harden an existing `pipeline_id` with `sbom-cyclonedx@1`, `secops-cve-scan@1`, `oci-hardened-build@1`, isolated OCI networking, and an SoD manual gate. |
| Prompt | `troubleshoot_failed_run` | Structured SRE root-cause workflow for a failed `run_id` combining `wally_system_status`, `wally_diagnose_run`, and `wally_list_secret_names` with zero secret exposure. |

## Proactive SSE Notifications (`GET /api/v1/mcp`) and `wally_simulate_dag` Pre-Flight Dry-Runs (`v1.2.0`)

In `v1.2.0` (`Issue #11`), MCP clients supporting Streamable HTTP `2025-03-26` can open an authenticated Server-Sent Events stream at `GET /api/v1/mcp` by sending `Accept: text/event-stream` (`GET /api/v1/mcp` requests without `Accept: text/event-stream` continue returning `405 METHOD_NOT_ALLOWED` with `Allow: POST` and server discovery metadata).

- **`notifications/wally/run_status`**: pushed on `run_updated` transitions and terminal step completions (`succeeded`, `failed`, `cancelled`), filtered through `WallyWest.Acl.sse_allowed?/3` without streaming raw `job_log` chunks.
- **`notifications/wally/gate_waiting`**: pushed immediately whenever a job enters `waiting_approval`, carrying `job_id`, `run_id`, `pipeline_id`, `workspace_id`, `step_key`, `environment`, and `approval` policy metadata so agents can alert the designated human reviewer under SoD.
- **Pre-Flight Dry-Run with `wally_simulate_dag`**: before saving or dispatching a large matrix pipeline, agents call `wally_simulate_dag` inside the `read_only` ring to verify matrix cell expansion (`matrix_groups`), detect `runs_on` tags with zero matching online runners (`unmatched_runs_on`), and forecast P50/P95 critical-path duration and USD cost with zero queue mutations.
