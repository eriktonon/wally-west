---
title: "Tiered Storage, Cold History and the Scaling Advisor"
slug: "armazenamento-em-camadas-historico-e-escala"
sidebar_position: 4
category: "operacao-e-deploy"
order: 4
version: "0.9.0"
---

# Tiered Storage, Cold History and the Scaling Advisor

Wally West ships in **Default Inline** mode: the text of each `job.log` is stored directly inside the `wally-west.dets` table. That design keeps operation simple and fast for dozens of pipelines and hundreds of runs, with no external database.

When the instance grows to hundreds of accumulated deployments or thousands of active pipelines, keeping raw logs inside a single `DETS` table approaches Erlang/OTP's structural `2 GB` file limit. To address that barrier without introducing PostgreSQL or external dependencies, Wally West includes the optional **Tiered Storage & Cold History (Zero-SQL)** module.

## How Tiered Storage Scales Without a SQL Database

While a job is `running`, output deltas stay in `ETS` memory with real-time SSE streaming. The difference occurs the moment the job reaches a terminal state (`succeeded`, `failed` or `cancelled`):

1. `WallyWest.LogStore` compresses the final output with GZIP and writes it atomically to `<dets_dir>/logs/<trigger_id>/<job_id>.log.gz` (mode `0600` under a `0700` directory validated with `File.lstat`, replicating to `logs/<trigger_id>/<job_id>.log.gz` on S3/MinIO when configured).
2. In the `wally-west.dets` record, the `log` field becomes `nil` and only integrity metadata remains (`log_offloaded: true`, `log_bytes`, `log_lines` and `log_sha256`). When the console or an HTTP client calls `GET /api/v1/jobs/:id` or `GET /api/v1/jobs/:id/log`, the engine hydrates the text on demand from the local `.log.gz` (with transparent fallback to S3).
3. Each persisted job drops from tens of kilobytes to about `500 bytes` in `DETS`. Even in a corporate catalog with `5,000` pipelines retaining `20` runs of `5` steps each (`500,000` retained jobs), `wally-west.dets` occupies approximately `250 MB`, remaining about `8x` below the `2 GB` ceiling.
4. The queue then uses the secondary index `:wally_pipeline_runs_ets` and applies fair per-pipeline retention (`WALLY_DEFAULT_PIPELINE_KEEP_RUNS=20`), so a noisy pipeline cannot erase the recent history of less frequent pipelines.
5. Before pruning old runs from `DETS`, `WallyWest.ColdArchive` seals the consolidated run summary in `archive/runs/YYYY-MM.jsonl.gz` (automatically partitioning into `-p0002.jsonl.gz` above `8 MiB` uncompressed) and preserves every previous audit rotation in `archive/audit/audit-<timestamp>-<sha256_12>.jsonl.gz`, without overwriting past trails.

```mermaid
flowchart LR
    Job["Terminal job (succeeded / failed / cancelled)"] --> LogStore["WallyWest.LogStore (logs/<run>/<job>.log.gz 0600)"]
    Job --> Dets["wally-west.dets (~500 B per job + :wally_pipeline_runs_ets index)"]
    Dets -->|"Fair prune (keep_runs=20)"| ColdRuns["ColdArchive (archive/runs/YYYY-MM.jsonl.gz)"]
    Audit["audit.jsonl rotation (10 MiB)"] --> ColdAudit["ColdArchive (archive/audit/audit-*.jsonl.gz)"]
    LogStore -->|"Optional replica"| S3["S3 / MinIO bucket (SigV4)"]
    ColdRuns -->|"Optional replica"| S3
    ColdAudit -->|"Optional replica"| S3
```

## When to Enable (From X Deployments): Scaling Advisor

You do not need to watch the `DETS` file size by hand. The **Scaling Advisor (Threshold Advisor)** continuously evaluates three objective indicators and surfaces the recommendation on the **Integrations** (`#/integracoes`) station, in `GET /api/v1/system/storage` (`recommendation.should_enable`) and in the Prometheus metric `wally_tiered_storage_recommended`:

| Advisor Trigger | Threshold Variable | Default Value | When It Fires |
| :--- | :--- | :--- | :--- |
| Deployment volume | `WALLY_TIERED_RECOMMEND_RUNS` | `500` runs | Monotonic counter `total_runs_dispatched` reaches `500+` runs. |
| Pipeline catalog | `WALLY_TIERED_RECOMMEND_PIPELINES` | `100` pipelines | Total pipelines registered on the instance reaches `100+`. |
| DETS pressure | `WALLY_TIERED_RECOMMEND_DETS_MB` | `256` MiB | `wally-west.dets` file reaches `256 MiB` (`12.5%` of the `2048 MiB` ceiling). |

While the instance stays below all three thresholds, `Inline` mode remains active without creating extra subfolders. After any trigger is crossed, the panel shows the preventive migration notice with a one-click action:

![Scaling Advisor recommending that Tiered Storage be enabled](/docs/img/en-tiered-storage-advisor-recomendacao.png "Tiered Storage panel on Integrations (#/integracoes) showing the Scaling Advisor alert in Default Inline mode")

## Recipe 1: Enable at Runtime from the Console or API (`PUT /api/v1/system/storage`)

On servers already running in `Inline` mode, enable tiered storage from the **Integrations** (`#/integracoes`) station (**Enable tiered storage** button) or via `curl` without restarting the BEAM VM. Sending `"compact_existing": true` immediately converts logs of all previously finished jobs to `.log.gz`:

```bash
## 1. Inspect current DETS occupancy, log counters and the Advisor recommendation
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/system/storage | \
  jq '{storage_mode, dets_size_bytes, dets_usage_pct, inline_log_jobs_count, recommendation}'

## 2. Enable Tiered Storage + Cold History and compact old logs retroactively
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/system/storage \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "tiered_enabled": true,
    "cold_archive_enabled": true,
    "default_pipeline_keep_runs": 20,
    "compact_existing": true
  }' | jq '{storage_mode, source, inline_log_jobs_count, offloaded_log_jobs_count}'
```

If new inline logs appear after a `DETS` backup import, you can trigger a standalone compaction at any time:

```bash
curl -fsS -X POST http://127.0.0.1:8390/api/v1/system/storage/compact \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" | \
  jq '{compacted_jobs, freed_bytes}'
```

## Recipe 2: Query Old Runs in Cold History (`GET /api/v1/runs/archive`)

Runs that exceed the hot window (the pipeline `keep_runs` or `WALLY_DEFAULT_PIPELINE_KEEP_RUNS`) leave `ETS`/`DETS` memory, but remain searchable in the **Latest Runs in Cold History (`.jsonl.gz`)** drawer on **Integrations** (`#/integracoes`) and at `GET /api/v1/runs/archive` (fully respecting each pipeline's `acl.read` policy):

![Tiered Storage active with the Cold History drawer open](/docs/img/en-tiered-storage-ativo-historico-frio.png "Panel showing Tiered Active with logs offloaded to .log.gz and a table of runs preserved in Cold History .jsonl.gz")

```bash
## List the latest 20 archived runs (global or filtered by pipeline_id)
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/runs/archive?limit=20" | \
  jq '.data[] | {run_id, pipeline_name, status, revision, duration_ms, archived_at}'

## Filter cold history for a specific pipeline (up to limit=200)
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/runs/archive?pipeline_id=${PIPELINE_ID}&limit=50"
```

## Recipe 3: Lock by Environment in Production and Kubernetes (`PVC` + `S3`)

In GitOps deployments or Kubernetes clusters where the retention policy must not be undone from the web interface, pin `tiered` mode with environment variables and set `WALLY_TIERED_STORAGE_LOCKED=true` (any `PUT /api/v1/system/storage` attempt responds `409 STORAGE_MODE_LOCKED_BY_ENV`):

```dotenv
WALLY_TIERED_STORAGE_ENABLED=true
WALLY_TIERED_STORAGE_LOCKED=true
WALLY_DEFAULT_PIPELINE_KEEP_RUNS=20
WALLY_TIERED_RECOMMEND_RUNS=500
WALLY_TIERED_RECOMMEND_PIPELINES=100
WALLY_TIERED_RECOMMEND_DETS_MB=256

# Optional: automatic replica of artifacts, logs/*.log.gz and archive/*.jsonl.gz to S3/MinIO
WALLY_ARTIFACT_S3_ENDPOINT=https://s3.example.internal
WALLY_ARTIFACT_S3_BUCKET=wally-artifacts
WALLY_ARTIFACT_S3_REGION=us-east-1
WALLY_ARTIFACT_S3_ACCESS_KEY=wally-artifacts-rw
WALLY_ARTIFACT_S3_SECRET_KEY=<s3-secret-key>
```

> [!IMPORTANT]
> On Kubernetes, the controller continues to run as a `StatefulSet` with `replicas: 1` and a `ReadWriteOnce` volume at `/app/tmp`. With `WALLY_TIERED_STORAGE_ENABLED=true` plus the `WALLY_ARTIFACT_S3_*` variables, both `logs/<run>/<job>.log.gz` and `archive/runs/*.jsonl.gz` and `archive/audit/*.jsonl.gz` are replicated automatically via SigV4 to object storage, keeping the local PVC lean and providing external durability for long-term audit.
