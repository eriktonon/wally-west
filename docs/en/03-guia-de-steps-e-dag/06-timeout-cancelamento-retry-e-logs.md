---
title: "Timeouts, PGID Cancellation, Retries and Forensic Logs"
slug: "timeout-cancelamento-retry-e-logs"
sidebar_position: 6
category: "guia-de-steps-e-dag"
order: 6
version: "0.9.0"
---

# Timeouts, PGID Cancellation, Retries and Forensic Logs

On a single-node runner, leaving orphaned child processes after a timeout or rewriting the entire database on every `stdout` line quickly degrades the host. Wally West handles the execution cycle and log collection with deterministic guarantees at the operating-system and local-storage layers.

![DAG run graph and forensic log viewer](/docs/img/en-execucoes-dag-e-logs-forenses.png "Inspection of a 3-stage DAG run with numbered logs, duration and forensic actions")

## Timeout (`10..effective ceiling`) and Process-Tree Termination by PGID

Every step sets `timeout_seconds` between `10` and the effective ceiling (default `60`). Without `WALLY_MAX_STEP_TIMEOUT`, or with an invalid value, below `3600` or above `86400`, the ceiling stays `3600` and an older pipeline with timeout `3600` remains valid; the operator can raise the ceiling up to `86400`, a `7200` step is accepted only if the effective ceiling is `>= 7200`, and the optional `max_log_bytes` field (`>= 1024` and `<=` `WALLY_MAX_LOG_BYTES`) limits that job's log without exceeding the global ceiling. To keep `5 MiB`, raise the global limit to at least `5242880` and declare the same value on the step. Each command is started by `WallyWest.Proc.run/3` via `Port.open({:spawn_executable, ...})`. On Erlang/OTP 27, the native `erl_child_setup` utility invokes `setsid(2)` in the child process, so the command and all of its descendant subprocesses (`npm`, compilers, parallel scripts) share an exclusive process group (`PGID == SID == os_pid`), separate from `beam.smp`.

When the monotonic clock reaches `timeout_seconds`, when the operator cancels the job or when the container receives `SIGTERM`, `WallyWest.Proc` runs the two-phase termination protocol:

1. Sends `SIGTERM` to the entire negative group (`kill -TERM -<pgid>`, invoking `wally-step-helper kill -TERM <pgid>` if the process has already switched to `uid 1001`) and waits up to `3000 ms` (`grace_ms`) for drain.
2. Scans `/proc/<pid>/stat` at `20 ms` intervals to check whether any non-zombie process with `pgrp == pgid` remains. If survivors remain after the grace window, it sends `SIGKILL` (`kill -KILL -<pgid>`) and waits for confirmation of death in `/proc`.

Only after the entire process tree disappears from the kernel does `WallyWest.Job` return the slot to `WallyWest.Capacity`. On timeout, the job ends with `status: "failed"`, `exit_code: 124` and the final line `"timeout"` appended to the captured partial log.

```bash
## Cancel a queued or running job immediately via the REST API
curl -fsS -X POST "http://127.0.0.1:8390/api/v1/jobs/${JOB_ID}/cancel" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}"

## Cancel the whole run: every active or gated job
curl -fsS -X POST "http://127.0.0.1:8390/api/v1/runs/${RUN_ID}/cancel" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}"
```

> [!NOTE]
> Attempting to cancel a job that has already finished (`succeeded`, `failed` or `cancelled`) returns HTTP `409` with `{"error": "NOT_CANCELLABLE"}`. During a clean container shutdown (`docker compose stop`), jobs still running are terminated by PGID and recorded in DETS with `status: "failed"` and `error: "INTERRUPTED"`.

## Concurrency by Group

Without the `concurrency` field, two runs of the same pipeline continue in parallel. With the field, runs of the same `group` (including runs of different pipelines) share the slot. `group` is a literal string of 1 to 80 characters (`A-Za-z0-9._/-`). `${branch}` interpolation is accepted: the engine replaces the marker with the sanitized branch of the run before applying the group. `cancel_in_progress: true` cancels the previous run of the group with `error: SUPERSEDED_BY_NEWER_RUN`, using the same PGID cancellation as `POST /api/v1/jobs/:id/cancel`. `cancel_in_progress: false` (the default when the boolean is omitted) leaves the new run without a job until the group frees. A `PUT` that omits `concurrency` preserves the stored value; `null` removes the group.

```json
"concurrency": {"group": "deploy-portal", "cancel_in_progress": true}
```

## Retry and `superseded` History

When a job ends in `failed` or `cancelled`, you can re-run it by clicking Retry Step on the **Runs** (`#/jobs`) screen or by sending `POST /api/v1/jobs/:id/retry`:

```bash
curl -fsS -X POST "http://127.0.0.1:8390/api/v1/jobs/${JOB_ID}/retry" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}"
```

To preserve the forensic trail without confusing the DAG evaluator, the engine does not delete the failed attempt: it marks the previous job with `superseded: true`, creates a new `queued` job for the same `trigger_id` and `step_key` and calls `WallyWest.Dispatcher.step_finished/2`. As soon as the new attempt obtains `succeeded`, dependent steps in the DAG advance normally. Jobs already marked `superseded` or still active reject further retry calls with `409 NOT_RETRIABLE`.

Without the `retry` field the step does not retry on its own; with `"retry": {"max": 2, "on": ["exit_code", "timeout"]}` the engine reuses that same supersede, waits 1 s on the first retry, 2 s on the second and at most 4 s, and marks the run `succeeded` only when the last attempt passes.

## Real-Time SSE Streaming, Incremental Offset and DETS Batching

Long runs are followed with millisecond latency without transferring repeated megabytes by polling: the console loads lightweight job summaries via `GET /api/v1/jobs?include_log=false` and keeps an authenticated Server-Sent Events connection (`Authorization: Bearer`) on `GET /api/v1/events`. On every run or job state transition and every new output block captured by the Erlang port, the engine notifies subscribed clients in memory.

On the job open for inspection, reading consumes only unread bytes by offset at `GET /api/v1/jobs/:id/log?offset=<bytes>`, appending the delta directly to the viewer without rebuilding the DOM or interrupting active text selections:

```bash
## Subscribe to the real-time SSE stream (job and run transitions and log events)
curl -fsSN -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/events

## Read an incremental log slice from a specific byte offset
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/jobs/${JOB_ID}/log?offset=0"
```

In local storage, emitted lines immediately update the in-memory `ETS` table, while `WallyWest.Queue` marks the `job_id` in `dirty_jobs` and flushes in batches every `500 ms` (`WallyWest.Store.put_many/1` + `:dets.sync/1`), with an immediate synchronous flush when the job ends. Without `max_log_bytes` on the step, accumulated output is still truncated at `WALLY_MAX_LOG_BYTES` (default `1048576` bytes = `1 MiB`); with the field, the job uses that limit, never above the global ceiling. `WallyWest.Queue.truncate_log/2` sanitizes invalid bytes, backs up to the last complete UTF-8 character within the budget and appends `\n[log truncado]`.

## SVG Waterfall, CSP-Safe ANSI SGR Colors and Forensic Terminal

On the **Runs** (`#/jobs`) station, each run presents an **SVG Waterfall** diagram proportional to the durations and start times of each step, visually exposing effective parallelism and the critical path of the run. Below it, the forensic terminal converts **ANSI SGR** color sequences from compilers and test frameworks into local semantic CSS classes (zero inline `style=` attributes, preserving 100% of the CSP `style-src 'self'` policy):

| Feature on the **Runs** (`#/jobs`) Station | Shortcut / Behavior |
| :--- | :--- |
| Step SVG Waterfall | Proportional time bars per step showing queue wait and actual duration of each stage of the run. |
| CSP-safe ANSI SGR rendering | Translates ANSI color/emphasis codes into semantic CSS classes in Light and Dark themes without inline styles. |
| `Follow tail` mode | Automatically scrolls to the tail of the stream during live builds and pauses if the operator inspects earlier lines. |
| `1st error` jump | Positions the view directly on the first failure occurrence (`[erro]` or a non-zero exit diagnostic). |
| Instant log search | Press `/` or type in the terminal filter bar to isolate and highlight matches by line. |
| Reading and export | Line numbering, wrap toggle, full copy and `.log` download. |
