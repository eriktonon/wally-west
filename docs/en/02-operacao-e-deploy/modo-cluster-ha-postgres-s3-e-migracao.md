---
title: "Stateless Cluster HA Mode, PostgreSQL 16, Direct S3 and Migration"
slug: "modo-cluster-ha-postgres-s3-e-migracao"
sidebar_position: 6
category: "operacao-e-deploy"
order: 6
version: "0.9.0"
---

# Stateless Cluster HA Mode, PostgreSQL 16, Direct S3 and Migration

Wally West runs out of the box on embedded `ETS` + `DETS` tables (`WALLY_STORAGE_DRIVER=dets`), requiring zero external databases for single-controller setups. When an installation outgrows Erlang's `2 GiB` single-file `DETS` ceiling or requires multi-controller active-active failover across availability zones, setting `WALLY_STORAGE_DRIVER=postgres` switches the exact same OTP release into **Stateless Active-Active Cluster HA** mode.

Every command in this runbook is copy-paste ready for Docker Compose (`docker-compose.cluster.yml`), live/offline `DETS -> PostgreSQL 16` cutover (`./bin/wally storage migrate`), and Kubernetes under `PodSecurity: restricted` (`k8s/cluster-ha/`).

## 1. Decision Matrix: Choosing Among the 3 Operational Modes

Keep the simplest topology that satisfies your availability and throughput targets:

| Dimension | Mode 1: Single-Node Zero-SQL | Mode 2: Single-Node + Salus IAM PQC + Fleet | Mode 3: Stateless Cluster HA (`postgres`) |
| :--- | :--- | :--- | :--- |
| **`WALLY_STORAGE_DRIVER`** | `dets` *(default when unset)* | `dets` | `postgres` |
| **Control-plane replicas** | `1` (`WALLY_ROLE=all`) | `1` (`WALLY_ROLE=controller`, `StatefulSet`) | `2..N` active-active (`Deployment`, zero PVCs) |
| **Database & connection pool** | None (`0600` local `DETS` files) | None (`0600` local `DETS` files) | PostgreSQL 16 (partitioned) + PgBouncer (`:6432`) |
| **Cross-pod SSE & cache coherence** | In-memory `EventRegistry` | In-memory `EventRegistry` | `WallyWest.PubSub` (`LISTEN/NOTIFY` `< 20 ms`) |
| **Scheduler & GitOps fencing** | Direct local loop | Direct local loop | `WallyWest.ClusterLease` (`< 5 s` lease failover) |
| **Artifact & L2 cache data plane** | Local disk (+ optional S3 replica) | Controller HTTP stream (+ optional S3) | Direct Runner <-> S3 5-min SigV4 Pre-Signed URLs |
| **Runner scaling model** | Embedded local slots (`< 70 ms`) | Static or HPA `WALLY_ROLE=runner` | Ephemeral `WALLY_RUNNER_ONCE=true` + KEDA `0..100` |
| **Idle controller RAM / backup** | `55-110 MiB` / `./bin/wally backup` (`.tgz`) | `55-110 MiB` / `./bin/wally backup` (`.tgz`) | `~110-180 MiB` per pod / `pg_dump` + PITR WAL |

### Automatic Scale Advisor Triggers (`cluster_recommendation`)

While running on `dets`, `WallyWest.Storage.cluster_recommendation/1` continuously evaluates three operational thresholds and exposes `cluster_recommendation` in `GET /api/v1/system/storage` and `./bin/wally storage status`:

| Metric Evaluated | Migration Threshold | Operational Meaning |
| :--- | :--- | :--- |
| `dets_usage_pct` | `>= 50.0%` (`~1 GiB` of `2 GiB`) | `wally-west.dets` reached half of Erlang's physical `2 GiB` file ceiling. |
| `runners_online` | `>= 10` active runners | Fleet concurrency benefits from multi-controller HA and `FOR UPDATE SKIP LOCKED` claims. |
| `total_runs_dispatched` | `>= 5,000` runs | Cumulative workload justifies monthly range-partitioned SQL retention and PITR backups. |

Inspect your current node status and advisor verdict at any time:

```bash
./bin/wally storage status | jq '{
  storage_driver,
  cluster_mode,
  dets_usage_pct,
  total_runs_dispatched,
  cluster_recommendation
}'
```

---

## 2. Booting the Full Cluster HA Stack with Docker Compose

`docker-compose.cluster.yml` brings up a complete active-active topology on a single host or staging VM:

- **`postgres` (`:5432`) + `pgbouncer` (`:6432`)**: PostgreSQL 16 (`scram-sha-256`) fronted by PgBouncer in `pool_mode = transaction` (`deploy/cluster/pgbouncer.ini`).
- **`minio` (`:9000`) + `minio-init`**: S3-compatible object storage with an idempotently provisioned `wally-artifacts` bucket.
- **`wally-controller-1` & `wally-controller-2`**: two stateless controllers (`read_only: true`, isolated RAM `tmpfs`, **zero** shared or persistent `DETS` volumes).
- **`wally-lb` (`127.0.0.1:8390`)**: Nginx round-robin load balancer (`deploy/cluster/nginx-ha.conf`) with unbuffered SSE support.
- **`wally-runner-1` & `wally-runner-2`** (plus optional `wally-runner-once` under `--profile once`): outbound workers carrying **zero** database, vault, admin, or S3 credentials.

```mermaid
flowchart LR
    Client["CLI / Web UI / Webhooks"] --> LB["wally-lb (Nginx :8390)"]
    LB --> C1["wally-controller-1 (stateless)"]
    LB --> C2["wally-controller-2 (stateless)"]

    C1 -->|"WALLY_DATABASE_URL (:6432 unnamed)"| PGB["pgbouncer (transaction pool)"]
    C2 -->|"WALLY_DATABASE_URL (:6432 unnamed)"| PGB
    PGB --> PG[("PostgreSQL 16 (:5432)")]

    C1 -.->|"WALLY_DATABASE_DIRECT_URL (LISTEN/NOTIFY <20ms)"| PG
    C2 -.->|"WALLY_DATABASE_DIRECT_URL (LISTEN/NOTIFY <20ms)"| PG

    C1 -->|"Presign / HEAD verify"| S3[("MinIO / S3 (wally-artifacts)")]
    C2 -->|"Presign / HEAD verify"| S3

    R1["wally-runner-1..N (0 DB/S3 keys)"] -->|"HTTPS Pull-Lease"| LB
    R1 -->|"Direct SigV4 PUT/GET (TTL 300s)"| S3
```

### Step 1: Generate `.env.cluster` secrets

```bash
cat <<EOF > .env.cluster
POSTGRES_USER=wally
POSTGRES_DB=wally_west
POSTGRES_PASSWORD=$(openssl rand -hex 32)

MINIO_ROOT_USER=wallyminio
MINIO_ROOT_PASSWORD=$(openssl rand -hex 32)

WALLY_MASTER_KEY=$(openssl rand -hex 32)
WALLY_ADMIN_TOKEN=$(openssl rand -hex 32)
WALLY_RUNNER_BOOTSTRAP_TOKEN=$(openssl rand -hex 32)
WALLY_METRICS_TOKEN=$(openssl rand -hex 32)

WALLY_ARTIFACT_S3_BUCKET=wally-artifacts
WALLY_ARTIFACT_S3_REGION=us-east-1
EOF
chmod 600 .env.cluster
```

### Mandatory Controller Environment Variables in Cluster Mode

| Variable | Value in `docker-compose.cluster.yml` | Why It Is Required |
| :--- | :--- | :--- |
| `WALLY_STORAGE_DRIVER` | `postgres` | Switches Queue, Runners, Vault, Audit, PluginHost/STS, Artifacts metadata, PubSub, and ClusterLease to PostgreSQL 16. |
| `WALLY_DATABASE_URL` | `postgres://wally:<pw>@pgbouncer:6432/wally_west` | Routes transactional queries and `FOR UPDATE SKIP LOCKED` job claims through PgBouncer. |
| `WALLY_DATABASE_PREPARE` | `unnamed` *(default)* | Disables named prepared statements in `Postgrex` so PgBouncer `pool_mode = transaction` never raises `42P05`. |
| `WALLY_DATABASE_DIRECT_URL` | `postgres://wally:<pw>@postgres:5432/wally_west` | Dedicated session-persistent connection for `Postgrex.Notifications` (`LISTEN/NOTIFY` SSE & ETS/persistent_term invalidations in `< 20 ms`). |
| `WALLY_MASTER_KEY` | Identical 64-hex key across all controllers | Decrypts `wally_vault_entries` (`AES-256-GCM`) and `PluginSts` Ed25519 keys in `wally_system_kv`. Never mounted on runners. |
| `WALLY_ARTIFACT_S3_*` | `ENDPOINT`, `BUCKET`, `REGION`, `ACCESS_KEY`, `SECRET_KEY` | Mounted **only on controllers** to sign 5-minute SigV4 URLs, verify S3 `HEAD` commits, and store `.log.gz` logs. |
| `WALLY_ARTIFACT_S3_PUBLIC_ENDPOINT` | Optional external S3 URL reachable by runners | When runners sit outside the internal Docker/K8s network, SigV4 signs the public `host` header instead of internal DNS. |

### Step 2: Boot the cluster and verify `/health` and `/ready`

On first startup, `WallyWest.Storage.Postgres.migrate!/1` applies idempotent DDL migrations automatically (including monthly range partitions and `DEFAULT` partitions for `wally_triggers`, `wally_jobs`, and `wally_audit_events`).

```bash
docker compose --env-file .env.cluster -f docker-compose.cluster.yml up -d --build

# Load WALLY_ADMIN_TOKEN into the current shell for CLI verification
export WALLY_ADMIN_TOKEN="$(awk -F= '/^WALLY_ADMIN_TOKEN=/{print $2}' .env.cluster)"

curl -fsS http://127.0.0.1:8390/ready | jq .
curl -fsS http://127.0.0.1:8390/health | jq '{
  status,
  role,
  storage_driver,
  cluster_mode,
  postgres_ok,
  s3_enabled,
  runners_online,
  fleet_slots
}'
```

Expected `/ready` response (`HTTP 200`):

```json
{
  "status": "ready",
  "service": "wally-west",
  "version": "0.9.0",
  "role": "controller",
  "storage_driver": "postgres",
  "cluster_mode": true,
  "postgres_ok": true,
  "dets_ok": true,
  "processes_ok": true,
  "s3_enabled": true
}
```

To test a single-use ephemeral worker (`WALLY_RUNNER_ONCE=true`) against the live load balancer:

```bash
docker compose --env-file .env.cluster -f docker-compose.cluster.yml \
  --profile once run --rm wally-runner-once
```

---

## 3. Lossless One-Command Migration (`DETS -> PostgreSQL 16`)

`WallyWest.Storage.Migrator` migrates an existing single-node `dets` installation into PostgreSQL 16 idempotently (`ON CONFLICT DO UPDATE` inside database transactions). Re-running the command is safe and never duplicates rows.

### Cryptographic & Data Integrity Guarantees During Migration

1. **Zero plaintext secret exposure (`wally-integrations.dets` -> `wally_vault_entries`)**: `AES-256-GCM` envelopes (random 96-bit IV, 16-byte GCM tag, and record-bound `AAD`) are copied byte-for-byte without decrypting SCM tokens, step secrets, IAM client secrets, or notification webhooks.
2. **Sealed `PluginSts` Ed25519 keys (`plugin-sts-keys.json` -> `wally_system_kv`)**: raw STS keyrings on disk are sealed via `HKDF-SHA256` + `AES-256-GCM` (`AAD = "plugin-sts-keys:v1"`) under `WALLY_MASTER_KEY` before entering PostgreSQL, alongside `plugins.json` and `plugin-packages/*.tgz`.
3. **Deterministic audit deduplication (`audit.jsonl.1` + `audit.jsonl` -> `wally_audit_events`)**: every audit line receives a deterministic `mig_<sha256>` hash so repeated runs preserve exact chronological history without duplicate rows.
4. **Post-migration verification (`verified: true` + `integrity_sha256`)**: before returning success, the migrator queries PostgreSQL to verify row counts and primary-key presence across `wally_pipelines`, `wally_triggers`, `wally_jobs`, `wally_runners`, `wally_vault_entries`, `wally_audit_events`, and `wally_artifacts_meta`, computing a canonical `integrity_sha256` digest across all migrated IDs and hashes.

### Pre-Flight Backup Before Cutover

Always capture an atomic `.tgz` hot backup of the `dets` node before migrating:

```bash
./bin/wally storage status | jq '{storage_driver, stored_pipelines_count, stored_runs_count, stored_jobs_count}'
./bin/wally backup pre-cluster-cutover.tgz
ls -lh pre-cluster-cutover.tgz
```

### Option A: Online Migration via CLI or REST API

Use online migration to pre-seed PostgreSQL while the `dets` node is still reachable over HTTP (requires `WALLY_ADMIN_TOKEN` or IAM `:vault_manage` permission). Point `--database-url` directly to PostgreSQL `:5432` so DDL migrations run on a session connection:

```bash
./bin/wally storage migrate \
  --from dets \
  --to postgres \
  --database-url "postgres://wally:${POSTGRES_PASSWORD}@127.0.0.1:5432/wally_west"
```

Equivalent direct REST API call (`POST /api/v1/system/storage/migrate`):

```bash
curl -fsS -X POST http://127.0.0.1:8390/api/v1/system/storage/migrate \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d "{
    \"from\": \"dets\",
    \"to\": \"postgres\",
    \"database_url\": \"postgres://wally:${POSTGRES_PASSWORD}@127.0.0.1:5432/wally_west\"
  }" | jq .
```

### Option B: Offline Cutover Window via OTP Release `eval` (Recommended for Final Delta)

For a zero-write-skew cutover, stop incoming HTTP traffic on the `dets` container and execute `--offline` against the mounted `/app/tmp` volume (which invokes `/app/bin/wally_west eval 'WallyWest.Storage.Migrator.cli_main()'` without starting the Bandit HTTP listener):

```bash
# Inside the container or host where /app/tmp holds wally-*.dets:
./bin/wally storage migrate \
  --offline \
  --database-url "postgres://wally:${POSTGRES_PASSWORD}@postgres:5432/wally_west"
```

Or directly through Docker against an existing `wally_data` volume on the cluster network:

```bash
docker run --rm \
  --network wally-west_wally_cluster_net \
  -v wally_data:/app/tmp:ro \
  -e WALLY_MASTER_KEY="${WALLY_MASTER_KEY}" \
  -e WALLY_STORE_PATH="/app/tmp/wally-west.dets" \
  -e WALLY_INTEGRATIONS_STORE_PATH="/app/tmp/wally-integrations.dets" \
  -e WALLY_RUNNERS_STORE_PATH="/app/tmp/wally-runners.dets" \
  -e WALLY_AUDIT_PATH="/app/tmp/audit.jsonl" \
  -e WALLY_ARTIFACT_DIR="/app/tmp/artifacts" \
  -e WALLY_DATABASE_URL="postgres://wally:${POSTGRES_PASSWORD}@postgres:5432/wally_west" \
  ghcr.io/eriktonon/wally-west:1.0.0 \
  /app/bin/wally_west eval 'WallyWest.Storage.Migrator.cli_main()' | jq .
```

Verify that the JSON output reports `"status": "migrated"` and `"verified": true`:

```json
{
  "status": "migrated",
  "verified": true,
  "pipelines_migrated": 42,
  "triggers_migrated": 618,
  "jobs_migrated": 2490,
  "runners_migrated": 6,
  "vault_entries_migrated": 19,
  "audit_events_migrated": 4120,
  "sts_keys_migrated": 2,
  "artifacts_meta_migrated": 310,
  "integrity_sha256": "9f84c2e10b7d4e6a3c58f01d9e2b4a7c8d1e3f5a7b9c0d2e4f6a8b0c1d3e5f7a",
  "duration_ms": 384
}
```

Once `verified` is `true`, boot your stateless controllers with `WALLY_STORAGE_DRIVER=postgres` and **the exact same `WALLY_MASTER_KEY`**.

---

## 4. Control-Plane vs. Data-Plane Separation (Direct Pre-Signed S3 & L1/L2 Cache)

In Cluster HA mode, binary payloads never pass through Controller RAM and Runners never hold S3 credentials (`WALLY_ARTIFACT_S3_ACCESS_KEY` / `WALLY_ARTIFACT_S3_SECRET_KEY`).

```mermaid
sequenceDiagram
    participant R as "Runner (0 S3 Keys)"
    participant C as "Stateless Controller (:8390)"
    participant S3 as "S3 / MinIO Bucket"

    R->>C: POST /api/v1/runners/leases/:id/cache/presign (op="restore", hash, scopes)
    C-->>R: 200 OK (direct_s3=true, hit=true, SigV4 GET url TTL=300s, sha256)
    R->>S3: GET cache/<pipe>/<scope>/<hash>.tar.gz (stream 64 KiB + SHA-256 check)
    Note over R: Unpacks tar.gz safely (rejects .., absolute paths, escaping symlinks)

    Note over R: Runs step; streams <= 4 KiB live log deltas via PubSub (0 SQL log rows)

    R->>C: POST /api/v1/runners/leases/:id/artifacts/presign (name, size_bytes, sha256)
    C-->>R: 200 OK (SigV4 PUT url TTL=300s)
    R->>S3: PUT <trigger_id>/<step_key>/<name> (64 KiB streaming upload)
    R->>C: POST /api/v1/runners/leases/:id/artifacts/commit (name, size_bytes, sha256)
    C->>S3: HEAD object (verifies size_bytes) + writes .sha256 sidecar
    C-->>R: 200 OK (persists row in wally_artifacts_meta)
```

### Lease-Scoped Pre-Signed Endpoints (`TTL <= 300 s`)

Every endpoint below validates the runner Bearer token (`wally_rnr_*`) **and** monotonic `lease_epoch` fencing (`409 STALE_LEASE` on zombie workers):

| Endpoint | Purpose | Verification & Fallback |
| :--- | :--- | :--- |
| `POST /api/v1/runners/leases/:id/artifacts/presign` | Validates filename, `size_bytes <= WALLY_MAX_ARTIFACT_BYTES` (`256 MiB` default), and 64-hex `sha256`; issues a `300 s` SigV4 `PUT` URL. | Falls back transparently to `PUT .../artifacts/:filename` if S3 is disabled. |
| `POST /api/v1/runners/leases/:id/artifacts/commit` | Runs an S3 `HEAD` check confirming `size_bytes`, writes `<key>.sha256` to S3, and upserts `wally_artifacts_meta` in PostgreSQL. | Makes artifacts discoverable from any stateless controller pod with `0` local files. |
| `POST /api/v1/runners/leases/:id/upstream-artifacts/presign` | Issues a `300 s` SigV4 `GET` URL plus expected `sha256` for downstream steps consuming `$WALLY_ARTIFACTS`. | Runner verifies `SHA-256` while streaming chunks to disk (`GET` fallback if S3 is disabled). |
| `POST /api/v1/runners/leases/:id/cache/presign` | Resolves L2 `.tar.gz` build cache (`op: "restore"` across `exact branch -> main -> master -> default`, or `op: "save"`). | Rejects `op: "save"` on `merge_request` events with `403 FORBIDDEN` (anti-poisoning). |
| `POST /api/v1/runners/leases/:id/cache/commit` | Verifies uploaded `cache/<pipeline_id>/<scope_slug>/<hash>.tar.gz` via S3 `HEAD` and writes `.sha256`. | Local L1 disk cache avoids S3 downloads when warm runners reuse a host; L2 hydrates cold `--once` pods. |

### External Runners and `WALLY_ARTIFACT_S3_PUBLIC_ENDPOINT`

AWS SigV4 binds the cryptographic signature to the HTTP `Host` header (`X-Amz-SignedHeaders=host`). If Controllers reach MinIO/S3 over an internal service address (`WALLY_ARTIFACT_S3_ENDPOINT=http://minio.wally-system.svc:9000`) while Runners outside the cluster connect through an external hostname (`https://s3-ci.corp.example.com`), set both variables on the Controllers:

```dotenv
WALLY_ARTIFACT_S3_ENDPOINT=http://minio.wally-system.svc:9000
WALLY_ARTIFACT_S3_PUBLIC_ENDPOINT=https://s3-ci.corp.example.com
```

Controllers execute internal `HEAD`, `.sha256` sidecar, and `.log.gz` calls against `WALLY_ARTIFACT_S3_ENDPOINT`, while `WallyWest.ArtifactS3.presign_url/3` signs Pre-Signed URLs against `WALLY_ARTIFACT_S3_PUBLIC_ENDPOINT`.

---

## 5. Kubernetes Deployment (`PodSecurity: restricted`) & KEDA `ScaledJob` Runners

The repository provides two distinct Kubernetes directories—never mix them:

- **`k8s/00..05-*.yaml` (Modes 1 & 2 — `WALLY_STORAGE_DRIVER=dets`)**: deploys `wally-controller` as a single-replica `StatefulSet` (`replicas: 1`) mounted on a `ReadWriteOnce` `PersistentVolumeClaim`.
- **`k8s/cluster-ha/*.yaml` (Mode 3 — `WALLY_STORAGE_DRIVER=postgres`)**: deploys `wally-pgbouncer` (`replicas: 2`), stateless `wally-controller` (`Deployment`, `replicas: 3`, **zero PVCs**), `PodDisruptionBudget` (`minAvailable: 2`), and KEDA `ScaledJob` (`0..100` single-use `WALLY_RUNNER_ONCE=true` pods), all compliant with `pod-security.kubernetes.io/enforce: restricted`.

### Step 1: Create the `wally-system` namespace and least-privilege Secrets

```bash
kubectl apply -f k8s/cluster-ha/namespace.yaml

PG_USER="wally"
PG_PASS="$(openssl rand -hex 32)"
PG_PRIMARY_HOST="pg-ha-primary.db.internal"
BOOTSTRAP_TOKEN="$(openssl rand -hex 32)"

# 1. PgBouncer Secret (DB credentials only)
kubectl -n wally-system create secret generic wally-pgbouncer-secrets \
  --from-literal=POSTGRES_USER="${PG_USER}" \
  --from-literal=POSTGRES_PASSWORD="${PG_PASS}"

# 2. Controller Secret (Control-plane only — NEVER mounted on Runner pods)
kubectl -n wally-system create secret generic wally-controller-secrets \
  --from-literal=WALLY_DATABASE_URL="postgres://${PG_USER}:${PG_PASS}@wally-pgbouncer.wally-system.svc.cluster.local:6432/wally_west" \
  --from-literal=WALLY_DATABASE_DIRECT_URL="postgres://${PG_USER}:${PG_PASS}@${PG_PRIMARY_HOST}:5432/wally_west?sslmode=require" \
  --from-literal=WALLY_MASTER_KEY="$(openssl rand -hex 32)" \
  --from-literal=WALLY_ADMIN_TOKEN="$(openssl rand -hex 32)" \
  --from-literal=WALLY_RUNNER_BOOTSTRAP_TOKEN="${BOOTSTRAP_TOKEN}" \
  --from-literal=WALLY_METRICS_TOKEN="$(openssl rand -hex 32)" \
  --from-literal=WALLY_ARTIFACT_S3_ACCESS_KEY="<s3-access-key>" \
  --from-literal=WALLY_ARTIFACT_S3_SECRET_KEY="<s3-secret-key>"

# 3. Runner Secret (Bootstrap token ONLY — zero Master/Admin/DB/S3 keys)
kubectl -n wally-system create secret generic wally-runner-bootstrap \
  --from-literal=WALLY_RUNNER_BOOTSTRAP_TOKEN="${BOOTSTRAP_TOKEN}"
```

### Step 2: Deploy PgBouncer and the 3 Stateless Controllers

Update `host=` in `k8s/cluster-ha/pgbouncer.yaml` (`wally-pgbouncer-config` ConfigMap) to match your managed PostgreSQL 16 endpoint (RDS, CloudSQL, Azure Flexible Server, or CloudNativePG) and `WALLY_ARTIFACT_S3_ENDPOINT` / `BUCKET` in `k8s/cluster-ha/controller-deployment.yaml`, then apply:

```bash
kubectl apply -f k8s/cluster-ha/pgbouncer.yaml
kubectl -n wally-system rollout status deploy/wally-pgbouncer --timeout=90s

kubectl apply -f k8s/cluster-ha/controller-deployment.yaml
kubectl apply -f k8s/cluster-ha/controller-pdb-service.yaml
kubectl -n wally-system rollout status deploy/wally-controller --timeout=120s
```

### Step 3: Deploy KEDA Queue-Driven Ephemeral Runners (`scale-to-zero`)

Requires [KEDA](https://keda.sh) `v2.14+` installed in the cluster and Prometheus scraping `wally-controller:8390/metrics`:

```bash
kubectl apply -f k8s/cluster-ha/keda-runner-scaledjob.yaml
kubectl -n wally-system get scaledjob wally-runner-scaledjob
```

How the queue-driven ephemeral lifecycle works:

1. **Telemetry & Demand API**: Controllers export `wally_storage_driver_info{driver="postgres"} 1` and per-tag queue depth gauges `wally_queue_jobs_queued{runs_on="<sorted_tags_or_any>"} <count>` at `/metrics`. Custom HTTP scalers can also poll `GET /api/v1/runners/autoscaler/demand` (authenticated with `WALLY_METRICS_TOKEN`, `WALLY_RUNNER_BOOTSTRAP_TOKEN`, or any token holding `:read`):

   ```bash
   curl -fsS -H "Authorization: Bearer ${WALLY_METRICS_TOKEN}" \
     http://127.0.0.1:8390/api/v1/runners/autoscaler/demand | jq .
   ```

   ```json
   {
     "total_queued": 4,
     "buckets": {
       "any": 1,
       "k8s,linux": 3
     },
     "storage_driver": "postgres"
   }
   ```

2. **Burst `0 -> 100` & Clean Exit**: When `sum(wally_queue_jobs_queued{runs_on=~"any|.*k8s.*"}) >= 1`, KEDA spawns one Kubernetes `Job` per queued step (`minReplicaCount: 0`, `maxReplicaCount: 100`, `backoffLimit: 0`, `restartPolicy: Never`).
3. **Single-Job Isolation (`WALLY_RUNNER_ONCE=true`)**: Each pod enrolls via `WALLY_RUNNER_BOOTSTRAP_TOKEN`, claims **at most 1 job** (`WALLY_SCHEDULER_SLOTS=1`), restores L2 cache and uploads artifacts directly to S3 via Pre-Signed URLs, posts `/finish`, calls `POST /api/v1/runners/deregister`, deletes `runner.ready`, and exits with code `0` (`ttlSecondsAfterFinished: 120` garbage-collects finished pods). If another runner claims the job first, the pod exits cleanly with code `0` after `WALLY_RUNNER_IDLE_TIMEOUT_MS` (`30000` ms default), dropping idle runner compute cost back to zero.

---

## 6. SRE Verification Checklist & Troubleshooting

Run these checks after every production cutover:

```bash
# 1. Confirm all controller replicas report cluster_mode=true and postgres_ok=true
kubectl -n wally-system exec deploy/wally-controller -- \
  curl -fsS http://127.0.0.1:8390/ready

# 2. Verify active single-leader scheduler & ScmPoller fencing leases in PostgreSQL 16
psql "postgres://${PG_USER}:${PG_PASS}@${PG_PRIMARY_HOST}:5432/wally_west" \
  -c "SELECT lease_name, holder_id, fencing_epoch, expires_at_ms FROM wally_scheduler_leases;"

# 3. Confirm Prometheus exposes driver=postgres and runs_on queue gauges
curl -fsS -H "Authorization: Bearer ${WALLY_METRICS_TOKEN}" \
  http://127.0.0.1:8390/metrics | grep -E "^wally_(storage_driver_info|queue_jobs_queued)"
```

### Common Failure Modes and Deterministic Fixes

| Symptom | Root Cause | Fix |
| :--- | :--- | :--- |
| `Postgrex.Error ERROR 42P05 (duplicate_prepared_statement): prepared statement "postgrex_..." already exists` | `WALLY_DATABASE_PREPARE=named` was forced while routing `WALLY_DATABASE_URL` through PgBouncer in `pool_mode = transaction`. | Set `WALLY_DATABASE_PREPARE=unnamed` (the default) on all controllers and keep `ignore_startup_parameters = extra_float_digits,options,search_path` in `pgbouncer.ini`. |
| Live SSE logs or UI/Plugin/Vault cache updates take `> 1 s` or only appear on 1 controller pod | `WALLY_DATABASE_DIRECT_URL` is unset and `WALLY_DATABASE_URL` points to a PgBouncer `transaction` pool, which drops session-level `LISTEN wally_events`. | Set `WALLY_DATABASE_DIRECT_URL` directly to the primary PostgreSQL `:5432` endpoint (or to the `wally_west_session` `pool_mode = session` alias in `pgbouncer.ini`). |
| Runners fail artifact/cache upload with S3 `403 SignatureDoesNotMatch` or connection refused to `minio:9000` | Controllers signed the internal cluster hostname (`WALLY_ARTIFACT_S3_ENDPOINT`), which external runners cannot resolve or reach under the same `Host` header. | Set `WALLY_ARTIFACT_S3_PUBLIC_ENDPOINT` on all controllers to the exact HTTPS URL reachable by runners. |
| Runners receive S3 `403 RequestTimeTooSkewed` or expired Pre-Signed URL errors | Host clock drift between Controller, Runner, or S3/MinIO exceeds the `300 s` (`5 min`) SigV4 validity window. | Enforce NTP synchronization (`chronyd` or `systemd-timesyncd`) across all nodes so clock skew stays `< 1 s`. |
| Emergency rollback (`postgres -> dets`) needed right after cutover | External PostgreSQL/network maintenance issue during the cutover window before new vault secrets are rotated. | Scale `wally-controller` down to `0`, deploy a single controller (`replicas: 1`) with `WALLY_STORAGE_DRIVER=dets` mounted on the untouched `/app/tmp` `DETS` volume (or restored from `pre-cluster-cutover.tgz`), and point Ingress back to it. |
