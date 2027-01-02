---
title: "Remote Runner Fleet, WALLY_ROLE and runs_on Routing"
slug: "frota-runners-remotos-e-runs-on"
sidebar_position: 3
category: "operacao-e-deploy"
order: 3
version: "1.2.2"
---

# Remote Runner Fleet, WALLY_ROLE and runs_on Routing

The same Wally West (`v1.2.2`) OTP binary can run as an autonomous single node or split the control plane from a horizontal fleet of remote workers. Workers talk to the controller exclusively through HTTP Pull connections initiated by the runner, which removes external brokers and inbound ports on execution nodes.

## `WALLY_ROLE` Topology (`all`, `controller` and `runner`)

The `WALLY_ROLE` variable selects which supervision trees start when the BEAM process boots:

| Role (`WALLY_ROLE`) | Services Active in the Process | Recommended Use |
| :--- | :--- | :--- |
| `all` (default) | HTTP controller (`Bandit`), `ETS/DETS` queue, `AES-256-GCM` vault, optional console and embedded local runner (`kind: "embedded"`). | Low-latency single server, or a controller that also processes light local jobs. |
| `controller` | HTTP control plane only, `ETS/DETS` queue, vault, SCM webhooks, metrics and lease coordination (no local step execution). | Central node dedicated to the API, IAM governance and dispatch to isolated worker fleets. |
| `runner` | Stateless executor agent (`WallyWest.Proc` + `WallyWest.Sandbox`), heartbeat loop and HTTP long-poll against `WALLY_CONTROLLER_URL`. | Heavy compile machines, hosts with dedicated Podman/Docker or GPU nodes. |

```mermaid
flowchart LR
    Caller["Web console, ADP portal or SCM webhook"] -->|"HTTPS :8390 /api/v1/*"| Ctrl["Controller (WALLY_ROLE=controller | wally.example.internal)"]
    R1["Runner 01 (WALLY_ROLE=runner | runner-01.example.internal | tags: linux,oci)"] -->|"HTTP Pull: heartbeat + claim + lease_epoch"| Ctrl
    R2["GPU Runner (WALLY_ROLE=runner | runner-02.example.internal | tags: linux,gpu:cuda-12.4)"] -->|"HTTP Pull: heartbeat + claim + lease_epoch"| Ctrl
    Ctrl --> Store["ETS/DETS queue + AES-256-GCM vault + SHA-256 artifacts"]
```

Variables used to configure the topology:

| Variable | Scope | Default | Behavior |
| :--- | :---: | :--- | :--- |
| `WALLY_ROLE` | Both | `all` | Selects the node topology: `all`, `controller` or `runner`. |
| `WALLY_CONTROLLER_URL` | `runner` | Required on the runner | Controller base URL (for example, `https://wally.example.internal`). |
| `WALLY_RUNNER_NAME` | `runner` | Node hostname | Logical name announced at registration or auto-enrollment (for example, `worker-node-a`). |
| `WALLY_RUNNER_TOKEN` | `runner` | Optional if bootstrap is used | Static S2S credential `wally_rnr_*` issued at `POST /api/v1/runners` (`ephemeral: false`). |
| `WALLY_RUNNER_BOOTSTRAP_TOKEN` | `all` / `controller` / `runner` | Empty (disabled) | Shared token (`>= 16` bytes) that enables `POST /api/v1/runners/enroll` (`ephemeral: true`) for elastic pools. |
| `WALLY_RUNNER_TAGS` | `all` / `runner` | `[]` | Comma-separated list of `runs_on` tags advertised by the executor (for example, `linux,dedicated,node-a`). |
| `WALLY_SCHEDULER_SLOTS` | `all` / `runner` | Online cores | Maximum number of leases executed in parallel on that node (`1..64`). |
| `WALLY_OCI_RUNTIME` | `all` / `runner` | `auto` | Container runtime on the executor (`auto`, `none` or a path to `podman`/`docker`). |

![Runner fleet panel and active slots in real time](/docs/img/en-frota-runners-dedicados-e-fila.png "The #/queue station showing the dedicated fleet worker-node-a, worker-node-b and the elastic pool with 12 slots")

> [!IMPORTANT]
> A node in `WALLY_ROLE=runner` mode does not store `WALLY_MASTER_KEY` and does not keep a copy of `wally-integrations.dets`. The controller decrypts in memory only the secrets authorized for the pipeline and branch of the active run, and delivers them inside the `JobExecutionBundle` of the claimed lease.

## Static Registration vs. Elastic Auto-Enrollment of the Fleet

Fleet management is available on the `#/queue` station of the web console (including the **Connect New Runner** modal) and on the `/api/v1/runners*` routes. Wally West supports two complementary worker onboarding flows:

In **Pinned Static Registration** (`ephemeral: false`), aimed at physical machines or fixed VMs, the administrator calls `POST /api/v1/runners` (or uses the console modal). The controller generates a high-entropy `wally_rnr_*` token, returns the plaintext value once in the `201 Created` response and stores only its SHA-256 hash (`token_sha256_prefix`) in `wally-runners.dets`. If the host goes down, the runner remains listed as `offline` for visual alerting until it is explicitly revoked.

![Connect New Runner modal in the Flash Elixir console](/docs/img/en-frota-modal-conectar-runner.png "Connect New Runner modal on the #/queue station for one-time issuance of a wally_rnr_* token")

In **Elastic Auto-Enrollment** (`ephemeral: true`), suited to `docker compose --scale` and Kubernetes `Deployment` + `HPA`, all replicas share only `WALLY_RUNNER_BOOTSTRAP_TOKEN`. On startup, each replica calls `POST /api/v1/runners/enroll` authenticated with the bootstrap token and receives its own `runner_id` and `wally_rnr_*` in memory (avoiding slot collisions between replicas). On `SIGTERM`, the agent drains in-flight work and calls `POST /api/v1/runners/deregister`; if the pod disappears without a signal, the controller automatically prunes idle `ephemeral: true` records after the offline TTL expires.

With the official `docker-compose.yml`, you can immediately start the controller together with the `dedicated-fleet` (`worker-node-a` and `worker-node-b`) and `scale-pool` profiles:

```bash
## Start controller + dedicated workers (node-a and node-b) + 2 elastic pool replicas
WALLY_ROLE=controller \
WALLY_RUNNER_BOOTSTRAP_TOKEN="$(openssl rand -hex 32)" \
docker compose --profile dedicated-fleet --profile scale-pool up -d --build --scale wally-worker-pool=2
```

For remote servers with pinned static registration (`v1.2.1+`), the **Runner Registered** modal in `#/queue` (and `POST /api/v1/runners`) generates ready-to-paste `install_commands` across four tabs (**Linux (Auto-install)**, **Docker**, **Podman**, and **Local binary**):

```bash
## 1. Register a remote runner on the controller (returns token + connect_command + install_commands once)
curl -fsS -X POST https://wally.example.internal/api/v1/runners \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "runner-01.example.internal",
    "tags": ["linux", "oci", "x86_64"],
    "slots": 8
  }'

## 2A. One-command native Linux auto-install (works as root without sudo or auto-escalates via sudo env):
##     - verifies SHA-256 against /runners/dist/manifest.txt (or GitHub Releases SHA256SUMS)
##     - writes /etc/wally-west/runner.env (0600 root:root) and fresh COOKIE (0400, RELEASE_DISTRIBUTION=none)
##     - runs the BEAM engine as unprivileged 'wally' and isolates steps as 'wally-step' (04750 helper)
curl -fsSL 'https://wally.example.internal/install-runner.sh' \
  | env WALLY_ROLE=runner WALLY_CONTROLLER_URL='https://wally.example.internal' \
    WALLY_RUNNER_TOKEN='wally_rnr_replace_with_issued_token' \
    bash -s -- --name 'runner-01.example.internal' --tags 'linux,oci,x86_64' --slots 8

## 2B. Or run containerized via /etc/wally-west/runner.env (0600, keeping the token out of ps aux)
SUDO=""; [ "$(id -u)" -eq 0 ] || SUDO="sudo"
$SUDO install -d -m 0700 /etc/wally-west && $SUDO install -m 0600 /dev/null /etc/wally-west/runner.env
$SUDO tee /etc/wally-west/runner.env >/dev/null <<'EOF'
WALLY_ROLE=runner
WALLY_CONTROLLER_URL=https://wally.example.internal
WALLY_RUNNER_TOKEN=wally_rnr_replace_with_issued_token
WALLY_RUNNER_NAME=runner-01.example.internal
WALLY_RUNNER_TAGS=linux,oci,x86_64
WALLY_SCHEDULER_SLOTS=8
EOF
$SUDO docker run -d --name wally-runner-01 --restart unless-stopped \
  --env-file /etc/wally-west/runner.env ghcr.io/eriktonon/wally-west:1.2.2

## 3. Inspect the fleet, slot occupancy, OCI runtime and last heartbeat (or uninstall cleanly with /opt/wally-runner/uninstall.sh)
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  https://wally.example.internal/api/v1/runners
```

For scheduled maintenance without interrupting in-flight builds, put the node in `draining` state. The controller stops delivering new claims to the runner, waits for active leases to finish and allows permanent removal only when `busy_slots` reaches zero:

```bash
## 1. Drain the runner before updating the kernel or base image
curl -fsS -X PATCH "https://wally.example.internal/api/v1/runners/${RUNNER_ID}" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"state": "draining"}'

## 2. Revoke the credential and remove the record after drain (returns 409 RUNNER_BUSY if a job is still active)
curl -fsS -X DELETE "https://wally.example.internal/api/v1/runners/${RUNNER_ID}" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}"
```

## Routing by `runs_on` Tags on the Pipeline and the Step

You can direct where each job runs by declaring the `runs_on` array at the pipeline root (the default for every stage) or individually inside each step.

Each list accepts `0` to `16` unique tags matching `^[a-z0-9][a-z0-9._:-]{0,31}$` (lowercase letters, digits, period, underscore, colon and hyphen, up to `32` characters). Values outside that format return `422 INVALID_RUNS_ON` during contract validation.

Dispatch precedence and eligibility:

If a step defines a non-empty `runs_on`, that list takes precedence over the `runs_on` declared at the pipeline root for that stage. When the step omits `runs_on` (or sends `[]`), it inherits the pipeline `runs_on`. If both are empty, any `online` runner with `state: "active"` (embedded local or remote) can claim the job, and `runs_on: []` is omitted from the canonical JSON to keep the `definition_hash` of pipelines from before `v0.4.0` identical.

At claim time, a runner is eligible only when its `tags` set contains every tag required by the step (`required_tags ⊆ runner.tags`).

Example `.wally.json` combining generic OCI compilation and a stage on specialized hardware:

```json
{
  "name": "inference-and-packaging",
  "runs_on": ["linux", "oci"],
  "steps": [
    {
      "key": "build-binary",
      "name": "Compile Package in Container",
      "image": "rust:1.84-alpine",
      "timeout_seconds": 600,
      "commands": [
        "cargo build --release",
        "cp target/release/engine-cli ./engine-cli"
      ],
      "paths": ["engine-cli"]
    },
    {
      "key": "smoke-cuda",
      "name": "Run Benchmark on GPU Runner",
      "needs": ["build-binary"],
      "runs_on": ["linux", "gpu:cuda-12.4"],
      "timeout_seconds": 300,
      "commands": [
        "chmod +x \"$WALLY_ARTIFACTS/build-binary/engine-cli\"",
        "\"$WALLY_ARTIFACTS/build-binary/engine-cli\" --self-test"
      ]
    }
  ]
}
```

## HTTP Pull Lease Protocol and `lease_epoch` Fencing Token

To avoid split-brain when a worker suffers a network partition or a prolonged VM pause, every work grant in Wally West carries a monotonic fencing token (`lease_epoch`, integer `>= 1`) bound to the `lease_id`.

On the `POST /api/v1/runners/heartbeat` cycle, the runner renews its TTL presence with `hostname`, `oci_runtime`, `version`, `slots`, `busy_slots` and `active_leases`. The response returns `cancel_leases` for any job cancelled by the operator or by a concurrency group, which triggers immediate `PGID` tree termination and OCI container `stop`/`rm` on the worker.

When free slots exist, the agent opens a long-poll on `POST /api/v1/runners/claim` (`wait_ms` between `0` and `30000` ms). If a step compatible with its tags is available, the controller increments the job `lease_epoch` and responds `200` with the `JobExecutionBundle` (`lease_id`, `lease_epoch`, `job_id`, `pipeline_id`, `trigger_id`, `step`, `env`, `scoped_secrets` and `upstream_artifacts`), or `204` if no eligible work appears in the interval.

Every subsequent lease write requires the current `lease_epoch`: log append (`POST /api/v1/runners/leases/:lease_id/log`), artifact upload (`PUT /api/v1/runners/leases/:lease_id/artifacts/:filename` via the `x-wally-lease-epoch` header) and completion (`POST /api/v1/runners/leases/:lease_id/finish`). If the lease expired because of a missing heartbeat and the job already sits under a higher epoch, the controller rejects late calls from the old worker with `409 STALE_LEASE`, preventing mixed logs or overwritten terminal status.

## Transferring `$WALLY_ARTIFACTS` Between Distinct Runners

When two stages chained by `needs` run on different machines, the controller mediates binary artifact transfer verified end to end by SHA-256, keeping the same `$WALLY_ARTIFACTS/<step_key>/<filename>` directory contract for step commands:

```mermaid
sequenceDiagram
    participant R1 as Runner 01 (build-binary)
    participant Ctrl as Controller (wally.example.internal)
    participant R2 as Runner 02 (smoke-cuda)

    R1->>Ctrl: POST /api/v1/runners/claim (tags: linux,oci)
    Ctrl-->>R1: 200 JobExecutionBundle (lease_id=L1, lease_epoch=1)
    R1->>R1: Run step + validate paths via File.lstat + compute SHA-256
    R1->>Ctrl: PUT /api/v1/runners/leases/L1/artifacts/engine-cli (x-wally-lease-epoch=1, x-wally-sha256)
    Ctrl-->>R1: 200 OK (64 KiB stream written and SHA-256 checked)
    R1->>Ctrl: POST /api/v1/runners/leases/L1/finish (lease_epoch=1, status=succeeded)
    Ctrl-->>R1: 200 Lease finished
    R2->>Ctrl: POST /api/v1/runners/claim (tags: linux,gpu:cuda-12.4)
    Ctrl-->>R2: 200 JobExecutionBundle (lease_id=L2, lease_epoch=1, upstream_artifacts=[build-binary/engine-cli])
    R2->>Ctrl: GET /api/v1/runners/leases/L2/upstream-artifacts/build-binary/engine-cli
    Ctrl-->>R2: 200 Binary stream + X-Wally-Sha256
    R2->>R2: Verify SHA-256 and hydrate $WALLY_ARTIFACTS/build-binary/engine-cli
    R2->>Ctrl: POST /api/v1/runners/leases/L2/finish (lease_epoch=1, status=succeeded)
```

Before starting the upload, the producing runner audits each `paths` item segment by segment with `File.lstat/1`, rejecting symbolic links and paths outside the workspace. The controller receives the file as a stream (`64 KiB` per block) without loading it entirely into RAM, recomputes the digest while writing to `WALLY_ARTIFACT_DIR` (and to the optional S3 backend, if active) and blocks mismatches with `422 ARTIFACT_SHA256_MISMATCH` or size overflow with `413 ARTIFACT_TOO_LARGE`.

On the consuming side, the runner that takes the next stage downloads each item listed in `upstream_artifacts`, validates the `X-Wally-Sha256` header against the expected hash and exposes the directory at `$WALLY_ARTIFACTS` (`exec` mode) or `/wally-artifacts` (`oci` mode), removing temporary staging when the lease ends.

![Forensic inspection of a run delegated across multiple workers](/docs/img/en-execucoes-delegacao-multi-worker.png "The #/jobs station showing a step executed on worker-node-b with an artifact received from worker-node-a")
