---
title: "Manual Approval Gates in a DAG"
slug: "gate-aprovacao-manual"
sidebar_position: 4
category: "guia-de-steps-e-dag"
order: 4
version: "0.9.0"
---

# Manual Approval Gates in a DAG

Releases and sensitive changes often require human review after the artifacts have been built but before final delivery. In Wally West, any DAG node can act as a mandatory checkpoint if you declare `"approval": true` or supply a policy object. The gate does not occupy a CPU slot while it waits for the operator's decision.

![Manual approval gate step](/docs/img/en-studio-step-gate-aprovacao.png "Configuring and operating a manual approval gate in a DAG")

## Declaring a Gate Step

In the Studio Inspector (`#/pipelines/new`), turn on Manual Approval Gate for the selected step. When `approval` is `true`, the `WallyWest.Contract` validator discards any `commands` list (normalizing it to `[]`) and marks the node as `kind: "gate"`. The same applies to a policy object.

`approval: true` and `approval: false` retain their existing behavior. In an existing pipeline with `true`, any role that can already operate runs can still approve the gate.

```json
"approval": {
  "roles": ["wally:release"],
  "forbid_trigger_author": true,
  "timeout_minutes": 120
}
```

The object defines a gate. If `roles` is empty or omitted, anyone who can operate runs can approve it. Otherwise, the approver must have at least one of the listed Salus roles or the API returns `403`. With `forbid_trigger_author: true`, the authenticated user who triggered the run receives `403` if they try to approve it. The engine takes the identity from the session or token, not the free-text Operator field in the UI. `timeout_minutes` accepts an integer from `1` to `10080`. If omitted, the gate never expires.

```json
{
  "name": "controlled-release",
  "steps": [
    {
      "key": "build-bundle",
      "name": "Build Static Bundle",
      "timeout_seconds": 300,
      "commands": [
        "mkdir -p out && echo version-1 > out/release.txt",
        "tar -czf release.tar.gz out/"
      ],
      "paths": ["release.tar.gz"]
    },
    {
      "key": "approve-release",
      "name": "Operator Approval",
      "needs": ["build-bundle"],
      "approval": true
    },
    {
      "key": "publish",
      "name": "Validate and Deliver",
      "needs": ["approve-release"],
      "timeout_seconds": 120,
      "commands": [
        "ls -lh \"$WALLY_ARTIFACTS/build-bundle/release.tar.gz\""
      ]
    }
  ]
}
```

## The `waiting_approval` Lifecycle and Zero Slot Usage

As soon as all predecessors in the gate's `needs` list succeed, `WallyWest.Queue.build_job/3` inserts the gate job with `status: "waiting_approval"` instead of `"queued"`.

`WallyWest.Dispatcher.pump/0` claims only `"queued"` jobs. A gate in `"waiting_approval"` therefore consumes **zero** `WallyWest.Capacity` slots and starts no operating system subprocesses. The console shows `"waiting_approval"` as the derived status of the entire run. The state survives container restarts because the engine has already synchronized the record to DETS.

When the policy specifies `timeout_minutes`, the job stores `approval_expires_at`. The Dispatcher checks the deadline in its own process, independently of the UI. A restart does not reset the stored deadline. Once the deadline passes, the job becomes `failed` with `error: "GATE_EXPIRED"`. Steps with `if: failure` follow the same rule as for `GATE_REJECTED`. The console shows the deadline in the gate bar when the field is present.

```mermaid
sequenceDiagram
    participant Disp as WallyWest.Dispatcher
    participant Queue as WallyWest.Queue (Gate)
    participant Op as Operator (Console or API)
    participant Next as Dependents (if: success / failure / always)

    Disp->>Queue: Predecessors complete (status = waiting_approval, 0 slots)
    Queue-->>Op: Show pending gate in #/jobs
    alt Audited approval
        Op->>Queue: POST /api/v1/jobs/:id/approve (actor + note)
        Queue->>Queue: Store status = succeeded and actor/note audit trail in DETS
        Queue->>Disp: step_finished(pipeline_id, trigger_id)
        Disp->>Next: Dispatch steps with if: success and if: always
    else Audited rejection
        Op->>Queue: POST /api/v1/jobs/:id/reject (actor + note)
        Queue->>Queue: Store status = failed, error = GATE_REJECTED and actor/note
        Queue->>Disp: step_finished(pipeline_id, trigger_id)
        Disp->>Next: Block if: success and dispatch if: failure / if: always
    end
```

> [!TIP]
> Multiple steps can depend on a single gate (post-approval `fan-out`). Once the gate is approved, the Dispatcher queues all eligible downstream steps at the same time.

## Audited Approvals and Rejections (`actor` and `note`)

In **Runs** (`#/jobs`), runs in `waiting_approval` display **Approve gate** and **Reject gate** controls in the gate decision bar, along with optional fields for the operator (`actor`) and change ticket or note (`note`). The job record and the DETS audit log retain both fields permanently.

To integrate audited approvals or rejections into operational scripts or governance workflows:

```bash
## 1. Find the job_id of a job in waiting_approval
JOB_ID="$(curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/jobs?include_log=false" | \
  jq -r '.data[] | select(.status == "waiting_approval") | .id' | head -n 1)"

## 2A. Approve the gate and record the operator and reason
curl -fsS -X POST "http://127.0.0.1:8390/api/v1/jobs/${JOB_ID}/approve" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "actor": "sre.oncall",
    "note": "Verified change ticket CHG-2048 in staging with no regressions"
  }'

## 2B. Or formally reject the gate (status=failed, error=GATE_REJECTED)
curl -fsS -X POST "http://127.0.0.1:8390/api/v1/jobs/${JOB_ID}/reject" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "actor": "appsec.reviewer",
    "note": "Package failed the compliance review"
  }'
```

On approval, `WallyWest.Queue` records `status: "succeeded"`, saves `actor`, `note` and `finished_at` with a synchronous DETS `flush` and calls `WallyWest.Dispatcher.step_finished/2` to dispatch dependent steps (`if: "success"` and `if: "always"`).

On rejection through `POST /api/v1/jobs/:id/reject`, the gate ends with `status: "failed"` and `error: "GATE_REJECTED"`. This differs from an operational cancellation (`cancelled`). Because the gate joins the run's `failed` set, downstream release steps with `if: "success"` are automatically blocked (`skipped`). The Dispatcher immediately starts eligible rollback, cleanup or alert steps configured with `if: "failure"` or `if: "always"`.

> [!WARNING]
> Calling `/approve` or `/reject` on a job that is not in `"waiting_approval"` returns HTTP `409` with `{"error": "NOT_APPROVABLE"}`. A caller without a listed role or the trigger author when `forbid_trigger_author` is enabled receives HTTP `403` with `{"error": "FORBIDDEN"}`.
