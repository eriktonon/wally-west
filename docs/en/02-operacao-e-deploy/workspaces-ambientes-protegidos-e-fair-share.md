---
title: "Multi-Tenant Workspaces, Protected Environments and Fair-Share Scheduling"
slug: "workspaces-ambientes-protegidos-e-fair-share"
sidebar_position: 9
category: "operacao-e-deploy"
order: 9
related_route: "#/pipelines"
version: "0.9.0"
---

# Multi-Tenant Workspaces, Protected Environments and Fair-Share Scheduling

Starting in `v1.2.0` (`Issue #10`), Wally West supports multi-tenant **Workspaces** (`WallyWest.Workspaces`), **Protected Deployment Environments** (`WallyWest.Environments`), and **Weighted Fair-Queueing (`WFQ`)** across competing teams while preserving a zero-configuration **`default`** workspace on Day 0. Single-team installations continue operating without creating tenant records or changing existing `/api/v1/pipelines` scripts.

```mermaid
flowchart LR
    Trigger["Run Trigger (critical-hotfix | normal | batch-nightly)"] --> Quota["Workspace Quota & Env Guard (FinOps Minutes + Branch/Freeze)"]
    Quota --> WFQ["WFQ Virtual-Time Scheduler (:wally_wfq_vtime_ets)"]
    WFQ -->|"weight 1..1000 + max_concurrent_slots"| Claim["Runner Claim (Shared or Dedicated Pool)"]
    Quota -->|"Protected Env (production)"| Gate["Auto-Enriched SoD Gate (author != approver)"]
    Vault["AES-256-GCM Vault (AAD bound to workspace_id)"] --> Claim
    IAM["Salus IAM Zanzibar / OIDC Groups"] --> Quota
```

## Day-0 `default` Workspace vs. Isolated Multi-Tenant Workspaces

Every pipeline, secret, runner assignment, and deployment environment belongs to a `workspace_id` matching `^[a-z0-9][a-z0-9-]{0,47}$`. When `workspace_id` (or the `X-Wally-Workspace` header) is omitted, the controller resolves `"default"` automatically.

| Capability | Implicit `default` Workspace (Day 0) | Dedicated Tenant Workspace (`payments`, `core-ml`) |
| :--- | :--- | :--- |
| **API Addressing** | Standard `/api/v1/pipelines`, `/api/v1/secrets`, `/api/v1/runs` | `/api/v1/workspaces/:slug/*` or `X-Wally-Workspace: <slug>` |
| **Vault Cryptographic AAD** | Legacy-compatible AAD without breaking `v0.9..v1.1` ciphertexts | Bound to `workspace_id` under `AES-256-GCM` (ciphertext transplant across workspaces fails authentication) |
| **Runner Pool Policy** | `runner_policy: "shared"` | `"shared"` (consumes global + workspace runners) or `"dedicated"` (claims strictly runners tagged/bound to that workspace) |
| **Concurrency & FinOps Quotas** | Unbounded unless configured | Optional `max_concurrent_slots` cap and `monthly_minutes_quota` FinOps budget (`429 WORKSPACE_QUOTA_EXCEEDED` when exhausted) |
| **Dual-Mode Persistence** | `<data_dir>/workspaces.json` (`0600`) in `:dets` | `wally_system_kv["workspaces:registry_v1"]` with `< 20 ms` `WallyWest.PubSub` invalidation in `:postgres` |

### Creating and Configuring a Workspace

Administrators holding `:iam_admin` create or update workspaces via `POST /api/v1/workspaces` (or `PUT /api/v1/workspaces/:id`):

```bash
curl -fsS -X POST http://127.0.0.1:8390/api/v1/workspaces \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "id": "payments-prod",
    "name": "Payments Core Engineering",
    "weight": 300,
    "max_concurrent_slots": 24,
    "monthly_minutes_quota": 15000,
    "runner_policy": "dedicated",
    "allowed_roles": ["team:payments", "sre:platform"]
  }'
```

## Weighted Fair-Queueing (`WFQ`) and Priority Classes

Global FIFO queues suffer from noisy-neighbor starvation: when a batch analytics workspace enqueues `500` matrix jobs at `10:00:00`, a `1`-step production hotfix pushed by another team at `10:00:05` would wait behind all `500` jobs.

`WallyWest.Workspaces` replaces naive FIFO with **Start-Time Fair Queueing** backed by an `O(1)` ETS virtual clock (`:wally_wfq_vtime_ets`) and three explicit priority classes:

| Priority Class (`priority`) | Scheduling Rank | Virtual-Time Advance (`1 / weight`) | Intended Workload |
| :--- | :---: | :--- | :--- |
| `critical-hotfix` | `1` (highest) | Prioritized ahead of `normal` and `batch-nightly` within active slot caps | Incident mitigation, security patches, and emergency rollbacks |
| `normal` *(default)* | `2` | Advances workspace virtual time by `1000.0 / weight` per claimed job | Standard CI pushes, Pull Request checks, and routine releases |
| `batch-nightly` | `3` (lowest) | Yields to `critical-hotfix` and `normal` across non-saturated workspaces | Nightly fuzzing, full multi-arch rebuilds, and large matrix sweeps |

How the scheduler prevents starvation in practice:

1. Suppose `analytics-batch` (`weight: 100`) enqueues `500` jobs at `t = 0`, advancing its virtual finish tag on every claim.
2. Five seconds later, `payments-prod` (`weight: 300`) enqueues a single deploy job. Because `payments-prod` has idle virtual time anchored to the current global virtual clock (and a `3x` higher weight), the very next free runner slot claims the `payments-prod` job immediately instead of draining the remaining `490+` batch jobs.
3. If `analytics-batch` also sets `"max_concurrent_slots": 8`, it never occupies more than `8` cluster slots simultaneously, keeping capacity warm for interactive teams even when the cluster is underload.

## Authorization Mapping: Salus IAM Zanzibar & OIDC Groups

Workspace and environment authorization integrates directly with enterprise identity providers without duplicating user databases inside Wally West:

When coupled with Salus IAM, Wally evaluates Zanzibar relation checks in the format `workspace:<slug>#<relation>@user:<principal_id>` (`admin`, `operator`, `viewer`), caching decisions in ETS for `15 s` to avoid per-request network round trips. Under `GenericOidc` or `Salus` JWTs, `allowed_roles` on a workspace matches `roles` and `groups` claims (for example `team:payments` within `payments-prod`), while global `wally:admin` and `iam:admin` principals retain cluster-wide governance. Callers lacking read visibility on a workspace receive anti-enumeration `404 NOT_FOUND` responses on `/api/v1/workspaces/:slug/*` and `workspace_id`-scoped MCP tools.

## Protected Deployment Environments (`WallyWest.Environments`)

Steps that mutate live infrastructure can declare `"environment": "production"` (or `"staging"`, `"eu-prod"`, matching `^[a-z0-9][a-z0-9._-]{0,63}$`) in `.wally.json`. Named environments enforce five controls at trigger and dispatch time:

1. `allowed_branches` restricts deployments to approved Git refs using glob patterns such as `["main", "release/*", "v*"]`. Runs from feature branches fail pre-flight with `422 ENVIRONMENT_BRANCH_FORBIDDEN`.
2. `locked`, `freeze_until`, and `freeze_reason` block deployments during change-freeze windows (such as Black Friday or quarter-end close) with `409 ENVIRONMENT_FROZEN` until `locked` is cleared or the ISO-8601 `freeze_until` timestamp expires.
3. `cooldown_seconds` enforces a minimum post-deploy bake interval between consecutive deployments to the same environment (`409 ENVIRONMENT_COOLDOWN_ACTIVE`).
4. Setting `"require_approval": true` and `"required_roles": ["sre:approver", "secops:release"]` automatically enriches any step targeting that environment with a manual approval gate carrying `"forbid_trigger_author": true`, even when the pipeline author omitted `approval` in `.wally.json`.
5. Every environment maintains a `50`-entry deployment ledger (`active_deployment`, `deployments`) alongside `rollback_revision`, which always points to the last `succeeded` Git revision prior to the active release.

### Configuring a Protected `production` Environment

```bash
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/workspaces/payments-prod/environments/production \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "allowed_branches": ["main", "v*"],
    "require_approval": true,
    "required_roles": ["sre:prod-approver"],
    "cooldown_seconds": 300,
    "locked": false,
    "freeze_until": null
  }'
```

### Referencing the Protected Environment in `.wally.json`

```json
{
  "name": "payments-service-release",
  "steps": [
    {
      "key": "test-and-verify",
      "name": "Test and Verify",
      "commands": ["mix test"]
    },
    {
      "key": "deploy-prod",
      "name": "Deploy to Production",
      "needs": ["test-and-verify"],
      "environment": "production",
      "id_token": "write",
      "commands": [
        "./scripts/rollout-prod.sh"
      ]
    }
  ]
}
```

## Troubleshooting Multi-Tenant Quotas and Environment Guards

| HTTP / Error Code | Cause | Remediation |
| :--- | :--- | :--- |
| `429 WORKSPACE_QUOTA_EXCEEDED` | Workspace exhausted its `monthly_minutes_quota` for the current `YYYY-MM` billing window. | Raise `monthly_minutes_quota` via `PUT /api/v1/workspaces/:id` or inspect step costs beforehand using the MCP `wally_simulate_dag` dry-run tool. |
| `422 ENVIRONMENT_BRANCH_FORBIDDEN` | Trigger `branch` / `revision` does not match any glob in `allowed_branches`. | Trigger from an allowed branch/tag (`main`, `v*`) or update `allowed_branches` on the target environment. |
| `409 ENVIRONMENT_FROZEN` | Environment has `locked: true` or an active `freeze_until` timestamp in the future. | Wait for `freeze_until` to pass or unlock the environment via `PUT /api/v1/workspaces/:ws/environments/:slug`. |
| `409 ENVIRONMENT_COOLDOWN_ACTIVE` | Previous deployment finished less than `cooldown_seconds` ago. | Wait for the bake timer to complete before dispatching the next release. |
| `403 FORBIDDEN` on environment gate approval | Caller lacks `required_roles` or is the same principal that triggered the run (`forbid_trigger_author: true`). | Approve the gate using a distinct authorized reviewer session (`author != approver`). |
