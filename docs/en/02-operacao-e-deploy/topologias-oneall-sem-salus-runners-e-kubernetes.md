---
title: "Deployment Topologies: OneAll, Without Salus, Dedicated Runners and Kubernetes"
slug: "topologias-oneall-sem-salus-runners-e-kubernetes"
sidebar_position: 2
category: "operacao-e-deploy"
order: 2
version: "0.9.0"
---

# Deployment Topologies: OneAll, Without Salus, Dedicated Runners and Kubernetes

The same Wally West OCI image (`v0.9.0`) covers a single development server and distributed fleets that physically separate the control plane from build nodes. Moving from one profile to another requires no rebuild and no external database: adjust environment variables and Compose profiles.

This guide provides complete copy-and-paste recipes from a clean checkout of the repository.

## Topology Selection Matrix

| Topology | Role and Variables | Where It Runs | When to Adopt |
| :--- | :--- | :--- | :--- |
| `OneAll` (single node / `oci-dind`) | `WALLY_ROLE=all` (+ optional `--profile oci-dind`) | `"local"` executor (`exec` or isolated `oci`, `< 70 ms`) | Dedicated host, small teams or fast staging. |
| `Without Salus` (`Zero-Salus`) | `WALLY_SALUS_ISSUER_URL=""` | `OneAll` or remote fleet | Open private LAN, `WALLY_ADMIN_TOKEN` Bearer or corporate OIDC. |
| Large scale (runners) | `controller` + `runner` workers | Only on workers filtered by `runs_on` (local `slots=0`) | Heavy builds, network isolation or affinity (`node-a`, `node-b`, GPU). |
| Kubernetes (`k8s/*.yaml`) | `StatefulSet` `1x` + `Deployment` `HPA` (`PodSecurity: restricted`) | Stateless pods per node pool (`WALLY_RUNNER_TAGS`) | Clusters with horizontal auto-scale and S3/MinIO for artifacts. |
| Bare-Metal / LXC (`systemd`) | `deploy/systemd/wally-west.service` | BEAM release under `User=wally` + rootless Podman | Dedicated Linux VMs or LXCs running without Docker Compose. |

```mermaid
flowchart LR
    subgraph Single["OneAll mode (WALLY_ROLE=all)"]
        One["Controller + DETS vault + local executor (:8390)"]
    end

    subgraph Scale["Large-scale / Kubernetes mode"]
        Ctrl["Pure controller (WALLY_ROLE=controller | slots=0 | :8390)"]
        WA["worker-node-a (WALLY_ROLE=runner | tags: linux,dedicated,node-a)"]
        WB["worker-node-b (WALLY_ROLE=runner | tags: linux,dedicated,node-b)"]
        Pool["wally-worker-pool xN (WALLY_ROLE=runner | tags: linux,pool)"]
        WA -->|"HTTP Pull: claim + lease_epoch"| Ctrl
        WB -->|"HTTP Pull: claim + lease_epoch"| Ctrl
        Pool -->|"HTTP Pull: enroll + claim"| Ctrl
    end
```

## Recipe 1: `OneAll` Mode (`WALLY_ROLE=all`, Autonomous Single Node)

In `OneAll` mode, a single BEAM process starts the HTTP API (`:8390`), the web console, the `AES-256-GCM` vault, the `ETS`/`DETS` tables and the embedded `"local"` runner.

Prepare the `.env` file from the official template and start the container:

```bash
cp .env.example .env
MASTER_KEY="$(openssl rand -hex 32)"
ADMIN_TOKEN="$(openssl rand -hex 32)"

awk -v mk="$MASTER_KEY" -v at="$ADMIN_TOKEN" '
  /^WALLY_ROLE=/ { print "WALLY_ROLE=all"; next }
  /^WALLY_MASTER_KEY=/ { print "WALLY_MASTER_KEY=" mk; next }
  /^WALLY_ADMIN_TOKEN=/ { print "WALLY_ADMIN_TOKEN=" at; next }
  { print }
' .env > .env.tmp && mv .env.tmp .env
chmod 600 .env

docker compose up -d --build
# Or enable isolated OCI container steps ("image": "alpine:3.21") inside Compose in 1 command:
# WALLY_DOCKER_HOST=tcp://wally-dind:2376 WALLY_DOCKER_TLS_VERIFY=1 docker compose --profile oci-dind up -d --build
```

Confirm on `/health`, `/ready`, and the fleet listing that the active role is `"all"` with `dets_ok: true`, `runners_online: 1`, and the `"local"` executor (`kind: "embedded"`):

```bash
ADMIN_TOKEN="$(grep '^WALLY_ADMIN_TOKEN=' .env | cut -d= -f2-)"

curl -fsS http://127.0.0.1:8390/health | jq '{status, version, role, dets_ok, scheduler_slots, runners_online, ui_mode}'
curl -fsS http://127.0.0.1:8390/ready | jq '{status, dets_ok, processes_ok}'

curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/runners | jq '.data[] | {id, kind, status, state, tags, slots}'
```

Expected `/health` output:

```json
{
  "status": "ok",
  "version": "0.9.0",
  "role": "all",
  "scheduler_slots": 8,
  "runners_online": 1,
  "ui_mode": "standalone"
}
```

Register a real two-step pipeline, trigger a manual run and confirm completion with `status: "succeeded"`:

```bash
PIPELINE_ID="$(curl -fsS -X POST http://127.0.0.1:8390/api/v1/pipelines \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "oneall-automation-smoke",
    "steps": [
      {
        "key": "collect-env",
        "name": "Collect POSIX Inventory",
        "timeout_seconds": 60,
        "commands": [
          "echo \"user=$(id -un) host=$(hostname)\" > report.txt",
          "cat report.txt"
        ],
        "paths": ["report.txt"]
      },
      {
        "key": "verify-report",
        "name": "Verify Propagated Artifact",
        "needs": ["collect-env"],
        "timeout_seconds": 60,
        "commands": [
          "test -s \"$WALLY_ARTIFACTS/collect-env/report.txt\"",
          "grep -F \"user=wally-step\" \"$WALLY_ARTIFACTS/collect-env/report.txt\""
        ]
      }
    ]
  }' | jq -r '.id')"

TRIGGER_ID="$(curl -fsS -X POST "http://127.0.0.1:8390/api/v1/pipelines/${PIPELINE_ID}/triggers" \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"kind": "manual"}' | jq -r '.id')"

sleep 2
curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/runs/${TRIGGER_ID}" | jq '{id, status}'
```

## Recipe 2: Operating `Without Salus` (`Zero-Salus` in 3 Scenarios)

Wally West does not require Salus IAM. The `WallyWest.Auth.Provider` module supports three progressive access-control profiles without Salus.

> [!NOTE]
> Whenever you want to enable native post-quantum federation (`ML-DSA-65`, Phantom Cookie `wally_salus_sid` browser sessions, `/api/v1/auth/users` directory management, and multi-user Segregation of Duties), follow the dedicated guide [Coupling Post-Quantum Salus IAM Auth Step by Step](#/docs/acoplamento-salus-iam-pqc).

### Scenario 2A: Local Lab on LAN or Loopback Without a Token

On local development benches on an isolated private network, leave `WALLY_ADMIN_TOKEN` and `WALLY_SALUS_ISSUER_URL` empty in `.env`:

```bash
cp .env.example .env
MASTER_KEY="$(openssl rand -hex 32)"

awk -v mk="$MASTER_KEY" '
  /^WALLY_MASTER_KEY=/ { print "WALLY_MASTER_KEY=" mk; next }
  /^WALLY_ADMIN_TOKEN=/ { print "WALLY_ADMIN_TOKEN="; next }
  /^WALLY_SALUS_ISSUER_URL=/ { print "WALLY_SALUS_ISSUER_URL="; next }
  { print }
' .env > .env.tmp && mv .env.tmp .env

docker compose up -d
```

In this profile, the `Providers.LocalBearer` adapter accepts direct connections from loopback (`127.0.0.1`, `::1`) or RFC1918 private ranges (blocking publicly routable origins and rejecting any public or malformed `X-Forwarded-For` / `X-Real-IP` hop with `401 UNAUTHORIZED`), and the console at `http://127.0.0.1:8390` opens directly on the operational dashboard without a login screen.

> [!CAUTION]
> Never leave `WALLY_ADMIN_TOKEN` empty behind a reverse proxy that is reachable from outside, because the proxy forwards traffic to the container from an internal or loopback IP.

### Scenario 2B: Lean Production with a Local Static Bearer (`WALLY_ADMIN_TOKEN`)

When you set `WALLY_ADMIN_TOKEN` and leave `WALLY_SALUS_ISSUER_URL` empty (as in Recipe 1), every API call requires `Authorization: Bearer <token>` compared in constant time via SHA-256.

To sign in through the web console in the browser without Salus:

1. Open `http://127.0.0.1:8390` in the browser. The application calls `GET /api/v1/auth/session`, detects `auth_mode: "bearer_token"` with `iam_provider: "none"` and automatically renders the Local Bearer Token Login Gate (without contacting external servers and without a `503 SALUS_NOT_CONFIGURED` error).
2. Paste the `WALLY_ADMIN_TOKEN` value into the Bearer credential field and confirm to unlock every station in the interface.

![Local Bearer Token Login Gate operating Without Salus](/docs/img/en-login-gate-bearer-sem-salus.png "Polymorphic Login Gate screen for Local Token / LAN without Salus IAM and without a 503 error")

To operate from a terminal or CI/CD automation, send the same HTTP header:

```bash
ADMIN_TOKEN="$(grep '^WALLY_ADMIN_TOKEN=' .env | cut -d= -f2-)"

curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/auth/status | jq '{auth_mode, iam_provider, iam_source, admin_token_configured}'
```

### Scenario 2C: Corporate OIDC / JWKS Without Salus and Dynamic Unplug

If your organization uses Keycloak, Microsoft Entra ID, Okta or Dex, plug the `oidc` provider directly into the `AES-256-GCM` vault without restarting the container. The `Providers.GenericOidc` adapter validates `EdDSA` (`Ed25519`) and `RS256` (`RSA >= 2048 bits`) signatures via `/.well-known/openid-configuration` and extracts RBAC roles from the claim configured in `roles_claim`:

```bash
## 1. Test OIDC provider Discovery and JWKS keys before writing
curl -fsS -X POST http://127.0.0.1:8390/api/v1/integrations/iam/test \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "provider": "oidc",
    "issuer_url": "https://idp.example.internal/realms/engineering",
    "audience": "wally-west-api",
    "roles_claim": "realm_access.roles"
  }' | jq '{ok, overall_status, jwks_url}'

## 2. Enable the OIDC provider in the vault (mandatory pre-flight before required=true)
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/iam \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "provider": "oidc",
    "enabled": true,
    "required": true,
    "display_name": "Engineering Keycloak",
    "issuer_url": "https://idp.example.internal/realms/engineering",
    "audience": "wally-west-api",
    "roles_claim": "realm_access.roles"
  }' | jq '{provider, source, required}'
```

If you need to disable any external provider immediately at runtime (including neutralizing leftover `WALLY_SALUS_*` environment variables) and return to `Local Token / LAN` mode, write `provider: "none"` to the vault using the break-glass `WALLY_ADMIN_TOKEN`:

```bash
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/iam \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"provider": "none"}' | jq '{provider, source, configured}'
```

## Recipe 3: Large Scale with a Dedicated Controller, Two Dedicated Workers and `runs_on` Delegation

In this topology, the primary node runs with `WALLY_ROLE=controller` (`scheduler_slots: 0`, no user code on the control plane) and delegates all processing to workers `worker-node-a` (`tags: ["linux", "dedicated", "node-a"]`), `worker-node-b` (`tags: ["linux", "dedicated", "node-b"]`) and, optionally, elastic replicas of the `scale-pool` profile.

### Step 1: Configure a Pure Controller and the Fleet Bootstrap Token

Generate `.env` with `WALLY_ROLE=controller` and `WALLY_RUNNER_BOOTSTRAP_TOKEN` (used by Compose workers or Kubernetes pods for auto-enrollment at `POST /api/v1/runners/enroll` without sharing `WALLY_MASTER_KEY`):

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
```

### Step 2: Start `worker-node-a`, `worker-node-b` and the Elastic Pool

Start the controller together with the two dedicated workers defined in the official `docker-compose.yml`:

```bash
docker compose --profile dedicated-fleet up -d --build
```

To also add two disposable shared-pool replicas (`tags: ["linux", "pool"]`), combine the `scale-pool` profile:

```bash
docker compose --profile dedicated-fleet --profile scale-pool up -d --build --scale wally-worker-pool=2
```

Confirm in `GET /health` and `GET /api/v1/runners` that the controller has `scheduler_slots: 0` (no embedded `"local"` runner) and that `worker-node-a` and `worker-node-b` are `online`:

```bash
ADMIN_TOKEN="$(grep '^WALLY_ADMIN_TOKEN=' .env | cut -d= -f2-)"

curl -fsS http://127.0.0.1:8390/health | jq '{role, scheduler_slots, runners_online, fleet_slots}'

curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/runners | jq '.data[] | {id, name, kind, status, ephemeral, tags, slots}'
```

![Dedicated runner fleet and pool online on the Queue station](/docs/img/en-frota-runners-dedicados-e-fila.png "The #/queue station showing worker-node-a, worker-node-b and two pool replicas with 12 active slots")

### Alternative: Pinned Static Registration (`ephemeral: false`) for Separate VMs

When `worker-node-a` and `worker-node-b` live on bare-metal servers or fixed VMs outside the same Compose file and you want a permanent identity in the panel (which remains visible as `offline` if the host goes down, instead of expiring like an ephemeral replica), issue individual `wally_rnr_*` tokens via `POST /api/v1/runners`:

```bash
WORKER_A_TOKEN="$(curl -fsS -X POST http://127.0.0.1:8390/api/v1/runners \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "worker-node-a",
    "tags": ["linux", "dedicated", "node-a"],
    "slots": 4,
    "ephemeral": false
  }' | jq -r '.token')"

WORKER_B_TOKEN="$(curl -fsS -X POST http://127.0.0.1:8390/api/v1/runners \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "worker-node-b",
    "tags": ["linux", "dedicated", "node-b"],
    "slots": 4,
    "ephemeral": false
  }' | jq -r '.token')"
```

On the remote hosts (or by filling `WALLY_WORKER_A_TOKEN` and `WALLY_WORKER_B_TOKEN` in `.env`), start each agent with `WALLY_ROLE=runner`, `WALLY_CONTROLLER_URL=https://wally.example.internal` and the matching `WALLY_RUNNER_TOKEN`. The controller stores only the SHA-256 hash of each token in `wally-runners.dets`.

### Step 3: Real Cross-Delegation Pipeline Between `node-a` and `node-b`

This recipe proves `runs_on` affinity routing and verified `$WALLY_ARTIFACTS` transport across distinct machines. In the `delegate-node-a-to-node-b` pipeline, the first step requires `["dedicated", "node-a"]`, writes `bundle.txt` with the executor `hostname` and exports the file in `paths`; the second step (`needs: ["build-node-a"]`) requires `["dedicated", "node-b"]`, downloads the artifact over a SHA-256 stream and confirms that it ran on `worker-node-b`:

![runs_on configuration in Pipeline Studio](/docs/img/en-studio-delegacao-node-runs-on.png "Step #1 Inspector in Studio showing Runner Routing runs_on for dedicated, node-a with 1 compatible runner online")

```mermaid
sequenceDiagram
    participant NA as "worker-node-a (dedicated,node-a)"
    participant Ctrl as "wally-west (WALLY_ROLE=controller)"
    participant NB as "worker-node-b (dedicated,node-b)"

    NA->>Ctrl: POST /api/v1/runners/claim (tags: linux,dedicated,node-a)
    Ctrl-->>NA: 200 JobExecutionBundle (step=build-node-a, lease_epoch=1)
    NA->>Ctrl: PUT /api/v1/runners/leases/:id/artifacts/bundle.txt (x-wally-sha256)
    NA->>Ctrl: POST /api/v1/runners/leases/:id/finish (status=succeeded)
    NB->>Ctrl: POST /api/v1/runners/claim (tags: linux,dedicated,node-b)
    Ctrl-->>NB: 200 JobExecutionBundle (step=verify-node-b, upstream_artifacts)
    NB->>Ctrl: GET /api/v1/runners/leases/:id/upstream-artifacts/build-node-a/bundle.txt
    NB->>Ctrl: POST /api/v1/runners/leases/:id/finish (status=succeeded)
```

Run the commands below to create, trigger and inspect the logs of both stages:

```bash
DELEG_PIPE_ID="$(curl -fsS -X POST http://127.0.0.1:8390/api/v1/pipelines \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "delegate-node-a-to-node-b",
    "steps": [
      {
        "key": "build-node-a",
        "name": "Build Artifact on Node A",
        "runs_on": ["dedicated", "node-a"],
        "retry": {"max": 2, "on": ["exit_code", "timeout"]},
        "timeout_seconds": 120,
        "commands": [
          "echo \"produced_on=$(hostname)\" > bundle.txt",
          "cat bundle.txt"
        ],
        "paths": ["bundle.txt"]
      },
      {
        "key": "verify-node-b",
        "name": "Consume Artifact on Node B",
        "needs": ["build-node-a"],
        "runs_on": ["dedicated", "node-b"],
        "retry": {"max": 2, "on": ["exit_code", "timeout"]},
        "timeout_seconds": 120,
        "commands": [
          "echo \"verified_on=$(hostname)\"",
          "cat \"$WALLY_ARTIFACTS/build-node-a/bundle.txt\"",
          "grep -F \"produced_on=worker-node-a\" \"$WALLY_ARTIFACTS/build-node-a/bundle.txt\"",
          "test \"$(hostname)\" = \"worker-node-b\""
        ]
      }
    ]
  }' | jq -r '.id')"

DELEG_RUN_ID="$(curl -fsS -X POST "http://127.0.0.1:8390/api/v1/pipelines/${DELEG_PIPE_ID}/triggers" \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"kind": "manual"}' | jq -r '.id')"

sleep 3
curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/jobs | \
  jq --arg t "$DELEG_RUN_ID" '.data[] | select(.trigger_id == $t) | {step_key, status, runner_id, log}'
```

The first job log records `produced_on=worker-node-a`, while the second job shows `verified_on=worker-node-b` with `"status": "succeeded"`.

![Completed multi-worker run with artifact and forensic log](/docs/img/en-execucoes-delegacao-multi-worker.png "The #/jobs station proving cross-delegation between worker-node-a and worker-node-b with a propagated artifact and forensic log")

### Step 4: Clean Drain (`draining`) and Failover (`RUNNER_LEASE_EXPIRED`)

Before restarting or updating `worker-node-a`, put it in `draining` mode. It immediately stops receiving new claims, finishes leases already in progress and stays protected against accidental deletion (`409 RUNNER_BUSY`) while `busy_slots > 0`:

```bash
NODE_A_ID="$(curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/runners | \
  jq -r '.data[] | select(.name == "worker-node-a") | .id' | head -n 1)"

curl -fsS -X PATCH "http://127.0.0.1:8390/api/v1/runners/${NODE_A_ID}" \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"state": "draining"}' | jq '{id, name, status, state, busy_slots}'
```

If a worker loses power or network during a job without sending `/finish`, the controller expires the lease after the `30 s` TTL window, records `RUNNER_LEASE_EXPIRED` and automatically applies the `retry` policy declared on the step. The new dispatch increments `lease_epoch` and hands the attempt to another healthy replica compatible with `runs_on`; if the old node later returns to the network, any late write receives `409 STALE_LEASE` and the agent immediately kills the orphaned local `PGID`.

## Recipe 4: Applicable Kubernetes Deployment (`k8s/*.yaml`, `PodSecurity: restricted`)

The versioned manifests in `k8s/00..05-*.yaml` deploy Wally West into the `wally-system` namespace under strict **`PodSecurity: restricted`** enforcement (`runAsNonRoot: true`, `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, `capabilities.drop: ["ALL"]`, `seccompProfile: RuntimeDefault`):

| Manifest | Resource and Role | Storage and Secrets | Isolation and Probes |
| :--- | :--- | :--- | :--- |
| `k8s/00-namespace.yaml` and `k8s/01-secrets.example.yaml` | `wally-system` Namespace (`enforce: restricted`) + split Secrets | `wally-controller-secrets` (controller only) and `wally-runner-bootstrap` (runners only) | Cryptographic separation: workers never receive `WALLY_MASTER_KEY` or `WALLY_ADMIN_TOKEN`. |
| `k8s/02-controller-statefulset.yaml` and `k8s/03-service.yaml` | `wally-controller` `StatefulSet` (`replicas: 1`) + `ClusterIP :8390` `Service` | `ReadWriteOnce` PVC (`20Gi`) at `/app/tmp` (`fsGroup: 1000`) + `WALLY_TIERED_STORAGE_ENABLED=true` | `uid 1000`, `readOnlyRootFilesystem: true`, `livenessProbe` on `GET /health`, and fail-closed `readinessProbe` on `GET /ready`. |
| `k8s/04-runner-deployment.yaml` and `k8s/05-runner-hpa.yaml` | `wally-runner` `Deployment` + `HorizontalPodAutoscaler` (`2..10` replicas) | `emptyDir` mounts at `/var/run/wally-work`, `/app/tmp`, and `/tmp` | `WALLY_STEP_USER=""`, `WALLY_OCI_RUNTIME=none`, `terminationGracePeriodSeconds: 3660`, and `test -f /tmp/wally-ertstmp/runner.ready` probes. |

Apply the manifests to your cluster (after pushing or mirroring the `0.9.0` image to a registry reachable by your nodes):

```bash
kubectl apply -f k8s/00-namespace.yaml

cp k8s/01-secrets.example.yaml /tmp/01-secrets.yaml
MASTER_KEY="$(openssl rand -hex 32)"
ADMIN_TOKEN="$(openssl rand -hex 32)"
BOOTSTRAP_TOKEN="$(openssl rand -hex 32)"
sed -i \
  -e "s/REPLACE_WITH_OPENSSL_RAND_HEX_32_MIN_16_BYTES/${MASTER_KEY}/" \
  -e "s/REPLACE_WITH_OPENSSL_RAND_HEX_32/${ADMIN_TOKEN}/" \
  -e "s/REPLACE_WITH_SHARED_RUNNER_BOOTSTRAP_HEX_32/${BOOTSTRAP_TOKEN}/g" \
  /tmp/01-secrets.yaml
kubectl apply -f /tmp/01-secrets.yaml && rm -f /tmp/01-secrets.yaml

kubectl apply \
  -f k8s/02-controller-statefulset.yaml \
  -f k8s/03-service.yaml \
  -f k8s/04-runner-deployment.yaml \
  -f k8s/05-runner-hpa.yaml

kubectl -n wally-system rollout status statefulset/wally-controller
kubectl -n wally-system rollout status deployment/wally-runner
```

Always keep `replicas: 1` on the `wally-controller` `StatefulSet` backed by a `ReadWriteOnce` volume (`DETS` single-writer invariant) and scale horizontally exclusively via `wally-runner` `Deployment`s.

## Recipe 5: Bare-Metal Linux / LXC with Hardened `systemd` and Prometheus SRE Alerts

For bare-metal Linux servers or LXC containers running the Mix release (`/opt/wally-west/release`) directly without Docker Compose, install `deploy/systemd/wally-west.service`:

```bash
sudo groupadd -r -g 1000 wally && sudo useradd -r -u 1000 -g wally -d /var/lib/wally-west -s /usr/sbin/nologin wally
sudo groupadd -r -g 1001 wally-step && sudo useradd -r -u 1001 -g wally-step -d /nonexistent -s /bin/sh wally-step

sudo install -m 04750 -o root -g wally /opt/wally-west/wally-step-helper /usr/local/bin/wally-step-helper
sudo install -m 0755 -o root -g root bin/wally /usr/local/bin/wally
sudo install -d -m 0750 -o root -g wally /etc/wally-west
sudo install -m 0640 -o root -g wally .env /etc/wally-west/wally-west.env
sudo install -m 0644 deploy/systemd/wally-west.service /etc/systemd/system/wally-west.service

sudo systemctl daemon-reload
sudo systemctl enable --now wally-west.service
wally status
```

For on-call Prometheus / Alertmanager monitoring, validate and load the 6 SRE rules shipped in `deploy/prometheus-alerts.yml` (`WallyInstanceDown`, `WallyDetsDegraded`, `WallyDetsNear2GiBCeiling`, `WallyTieredStorageRecommended`, `WallyRunnerFleetOffline`, `WallyHighStepFailureRate`):

```bash
promtool check rules deploy/prometheus-alerts.yml
```
