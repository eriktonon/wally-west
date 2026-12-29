---
title: "Backup, restore, upgrade and credential rotation"
slug: "backup-restore-upgrade-e-rotacao"
sidebar_position: 5
category: "operacao-e-deploy"
order: 5
version: "0.9.0"
---

# Backup, restore, upgrade and credential rotation

This Day-2 runbook covers zero-downtime hot backups, restores, upgrades and rollbacks (on Docker Compose and `systemd`), `GET /ready` readiness diagnostics, and zero-downtime rotation of `WALLY_MASTER_KEY`, `WALLY_ADMIN_TOKEN`, and `WALLY_METRICS_TOKEN`.

## What each state file stores

On Docker Compose, the `wally_west_data` volume mounts at `/app/tmp` (`0700`); on `systemd` hosts (`deploy/systemd/wally-west.service`), the equivalent state directory is `/var/lib/wally-west` (`0700`). Ephemeral step workspaces live separately under `WALLY_WORK_DIR` (`/var/run/wally-work` or `/run/wally-west/work`):

| Path | Contents | Included in Hot Backup (`/api/v1/system/backup`)? | Included in Queue-Only Snapshot? |
| :--- | :--- | :---: | :---: |
| `wally-west.dets` | Pipelines, runs, jobs, and active leases | ✅ Yes (SHA-256 verified) | ✅ Yes (`Queue.snapshot/1`) |
| `wally-integrations.dets` | `AES-256-GCM` vault (IAM, SCM connectors, secrets, notifications) | ✅ Yes (SHA-256 verified) | ❌ No |
| `wally-runners.dets` | Fleet registrations, `runs_on` tags, and `wally_rnr_*` token hashes | ✅ Yes (SHA-256 verified) | ❌ No |
| `audit.jsonl` and `templates.json` | Append-only audit trail and immutable `uses` templates | ✅ Yes (SHA-256 verified) | ❌ No |
| `plugins.json` and `plugin-packages/*.tgz` | Plugin SDK state and original `.tgz` bundles (`webhook_secret` and `webhook_secret_prev` are encrypted at rest with `AES-256-GCM` in live `plugins.json` and stripped from backups; restore marks plugins `disabled` + `needs_credentials_rotate: true`) | ✅ Yes (`plugin-packages/*.tgz` toggleable via `WALLY_BACKUP_PLUGIN_PACKAGES`) | ❌ No |
| `plugin-sts-keys.json` | Ephemeral Ed25519 signing keys for the internal plugin STS | ❌ No (excluded by design; fresh keys are generated at boot) | ❌ No |
| `artifacts/`, `logs/`, `archive/` | Binary artifacts, `.log.gz` logs, and `.jsonl.gz` cold history (local or S3-mirrored) | ❌ No (use S3 or cold volume backup) | ❌ No |

Always store backup `.tgz` archives off-host and keep the matching `WALLY_MASTER_KEY` in an external enterprise secret manager. Without the master key that encrypted `wally-integrations.dets`, AEAD envelopes cannot be decrypted.

## 1. Zero-Downtime Atomic Hot Backup (`wally backup` / `POST /api/v1/system/backup`)

`WallyWest.Backup.bundle/1` atomically flushes and snapshots all three `DETS` tables (`Queue`, `Integrations`, and `Runners`), bundles `audit.jsonl`, `templates.json`, `plugins.json` (with `webhook_secret`/`webhook_secret_prev` stripped), original `plugin-packages/*.tgz` archives (when `WALLY_BACKUP_PLUGIN_PACKAGES=true`, the default), and a `manifest.json` containing individual file sizes, SHA-256 digests, and `"plugin_packages_included": true|false`, writing a `0600` `.tgz` archive with `0 ms` of downtime while jobs continue running. Set `WALLY_BACKUP_PLUGIN_PACKAGES=false` when `.tgz` bundles are stored in an external artifact repository and you want leaner state-only backups preserving `plugins.json`. `plugin-sts-keys.json` is intentionally excluded to limit the blast radius of a leaked backup.

### Using the Official `wally` CLI (Recommended)

The CLI calls `POST /api/v1/system/backup?download=true`, verifies the `x-wally-sha256` response header against the downloaded archive before promoting it on disk, and enforces mode `0600`:

```bash
./bin/wally backup ./backups/wally-control-plane-$(date -u +%Y%m%dT%H%M%SZ).tgz
```

### Using Raw `curl` over the REST API

```bash
ADMIN_TOKEN="$(grep '^WALLY_ADMIN_TOKEN=' .env | cut -d= -f2-)"
OUT="wally-backup-$(date -u +%Y%m%dT%H%M%SZ).tgz"

# Stream the .tgz archive directly and verify x-wally-sha256
(umask 077 && curl -fsS -X POST "http://127.0.0.1:8390/api/v1/system/backup?download=true" \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -D /tmp/wally-bkp.hdr \
  -o "${OUT}")

EXPECTED_SHA="$(awk 'tolower($1)=="x-wally-sha256:" {gsub(/\r/,"",$2); print tolower($2)}' /tmp/wally-bkp.hdr)"
ACTUAL_SHA="$(sha256sum "${OUT}" | awk '{print $1}')"
rm -f /tmp/wally-bkp.hdr
test "${EXPECTED_SHA}" = "${ACTUAL_SHA}" && echo "BACKUP_OK sha256=${ACTUAL_SHA}"
```

When `?download=true` is omitted, `POST /api/v1/system/backup` writes the `0600` `.tgz` inside `<data_dir>/backups/` on the controller and returns JSON metadata (`path`, `sha256`, `size_bytes`, and `files`).

## 2. Full Cold Volume Backup (Including `artifacts/`, `logs/` and `archive/`)

If you do not mirror artifacts and tiered logs to S3/MinIO (`WALLY_ARTIFACT_S3_*`) and want an archive that also includes local `artifacts/`, `.log.gz`, and `.jsonl.gz` directories:

```bash
docker compose stop wally-west
VOLUME="$(docker volume ls -q | grep wally_west_data | head -n 1)"
docker run --rm -v "${VOLUME}:/data:ro" -v "$PWD:/backup" alpine:3.21 \
  tar -C /data -czf "/backup/wally-west-volume-$(date -u +%Y%m%dT%H%M%SZ).tgz" .
chmod 600 wally-west-volume-*.tgz
docker compose start wally-west
curl -fsS http://127.0.0.1:8390/ready
```

## 3. Full Control-Plane Restore (Hot-Backup `.tgz` or Volume)

To restore a bundle created by `./bin/wally backup` (or a full volume `.tgz`) on Docker Compose, stop the controller to release single-writer `DETS` locks, extract the files preserving `1000:1000` (`wally:wally`) ownership, and verify `GET /ready`:

```bash
BACKUP_TGZ="./backups/wally-control-plane-YYYYMMDDTHHMMSSZ.tgz"

# 1. Inspect the backup manifest before extracting
tar -xzOf "${BACKUP_TGZ}" manifest.json | jq .

# 2. Stop the controller, restore files into the volume, and enforce 0600/0700 modes
docker compose stop wally-west
VOLUME="$(docker volume ls -q | grep wally_west_data | head -n 1)"
docker run --rm -v "${VOLUME}:/data" -v "$(realpath "${BACKUP_TGZ}"):/backup.tgz:ro" alpine:3.21 \
  sh -ceu '
    tar -C /data -xzf /backup.tgz --exclude=manifest.json
    chown -R 1000:1000 /data
    chmod 0700 /data
    chmod 0600 /data/wally-*.dets /data/audit.jsonl /data/templates.json
    [ -f /data/plugins.json ] && chmod 0600 /data/plugins.json || true
    [ -d /data/plugin-packages ] && chmod 0700 /data/plugin-packages && chmod 0600 /data/plugin-packages/*.tgz 2>/dev/null || true
  '

# 3. Start and verify fail-closed readiness across all 3 DETS tables
docker compose start wally-west
./bin/wally status
```

> [!NOTE]
> After restoring a backup containing SDK plugins, `WallyWest.PluginHost` re-extracts and re-verifies every `plugin-packages/<id>-<version>.tgz` at startup. Plugins with backends boot in `disabled` state with `needs_credentials_rotate: true` (since `webhook_secret` is omitted from backups); run `./bin/wally plugin-packages rotate-webhook <id>` before re-enabling them. `plugin-sts-keys.json` is regenerated automatically and plugin backends refresh JWKS.

On `systemd` hosts (`deploy/systemd/wally-west.service`), stop the unit with `sudo systemctl stop wally-west`, extract the archive files into `/var/lib/wally-west` with `chown -R wally:wally` and `chmod 0600` on regular files, start with `sudo systemctl start wally-west`, and run `wally status`.

### Queue-Only Snapshot and Restore (`wally-west.dets`)

When you only need a checkpoint of `wally-west.dets` without touching vault credentials or fleet registrations:

```bash
# Queue-only snapshot
docker exec wally-west-standalone /app/bin/wally_west rpc \
  'WallyWest.Queue.snapshot("/app/tmp/backup-queue.dets")'
docker cp wally-west-standalone:/app/tmp/backup-queue.dets ./backup-queue.dets
chmod 600 ./backup-queue.dets

# Pre-validated read-only restore (verifies schema_version before atomic rename)
docker cp ./backup-queue.dets wally-west-standalone:/app/tmp/backup-queue.dets
docker exec wally-west-standalone /app/bin/wally_west rpc \
  'WallyWest.Queue.restore("/app/tmp/backup-queue.dets")'
```

## 4. Zero-Downtime `WALLY_MASTER_KEY` Rotation (`WALLY_MASTER_KEY_PREVIOUS` + `/rekey`)

`v0.7.0` supports full cryptographic rotation of `wally-integrations.dets` without losing secrets or exposing an empty vault window:

1. Take a pre-rotation hot backup with `./bin/wally backup`.
2. In `.env` (or your Kubernetes Secret / `/etc/wally-west/wally-west.env`), move the active key into `WALLY_MASTER_KEY_PREVIOUS` and place a new 256-bit key into `WALLY_MASTER_KEY`:

```bash
./bin/wally backup ./backups/pre-rekey-$(date -u +%Y%m%dT%H%M%SZ).tgz

OLD_KEY="$(grep '^WALLY_MASTER_KEY=' .env | cut -d= -f2-)"
NEW_KEY="$(openssl rand -hex 32)"

awk -v nk="$NEW_KEY" -v ok="$OLD_KEY" '
  /^WALLY_MASTER_KEY=/ { print "WALLY_MASTER_KEY=" nk; next }
  /^WALLY_MASTER_KEY_PREVIOUS=/ { print "WALLY_MASTER_KEY_PREVIOUS=" ok; next }
  { print }
' .env > .env.tmp && mv .env.tmp .env
chmod 600 .env

docker compose up -d --force-recreate wally-west
curl -fsS http://127.0.0.1:8390/ready
```

3. During this transition window, existing records decrypt seamlessly via `WALLY_MASTER_KEY_PREVIOUS` AEAD fallback. Call `POST /api/v1/system/vault/rekey` to atomically re-encrypt every SCM connector, IAM provider, `env`/`file`/`ssh_key` secret, notification webhook (`wally-integrations.dets`), **and** every SDK plugin `webhook_secret`/`webhook_secret_prev` in `plugins.json` under the new `WALLY_MASTER_KEY` with fresh 96-bit IVs:

```bash
ADMIN_TOKEN="$(grep '^WALLY_ADMIN_TOKEN=' .env | cut -d= -f2-)"

curl -fsS -X POST http://127.0.0.1:8390/api/v1/system/vault/rekey \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{}' | jq .
```

> [!IMPORTANT]
> `/api/v1/system/vault/rekey` fails closed: if any stored ciphertext cannot be decrypted by either `WALLY_MASTER_KEY` or `WALLY_MASTER_KEY_PREVIOUS`, the call aborts with `422 REKEY_DECRYPT_FAILED` before modifying `wally-integrations.dets`.

4. Once `"status": "ok"`, `rekeyed_records`, and `plugin_secrets_reencrypted` return, clear `WALLY_MASTER_KEY_PREVIOUS=` in `.env` and recreate the container to retire the old key permanently:

```bash
awk '
  /^WALLY_MASTER_KEY_PREVIOUS=/ { print "WALLY_MASTER_KEY_PREVIOUS="; next }
  { print }
' .env > .env.tmp && mv .env.tmp .env
chmod 600 .env

docker compose up -d --force-recreate wally-west
./bin/wally status
```

## 5. Rotating `WALLY_ADMIN_TOKEN` and `WALLY_METRICS_TOKEN`

Static Bearer tokens are loaded from the environment on startup. To rotate `WALLY_ADMIN_TOKEN` (or `WALLY_METRICS_TOKEN`, which is independent):

```bash
NEW_TOKEN="$(openssl rand -hex 32)"
awk -v at="$NEW_TOKEN" '
  /^WALLY_ADMIN_TOKEN=/ { print "WALLY_ADMIN_TOKEN=" at; next }
  { print }
' .env > .env.tmp && mv .env.tmp .env
chmod 600 .env

docker compose up -d --force-recreate wally-west
curl -fsS -H "Authorization: Bearer ${NEW_TOKEN}" \
  http://127.0.0.1:8390/api/v1/auth/status
```

## 6. Release Upgrade and Rollback

On Docker Compose (`image: wally-west:local`), take a hot backup and tag the running image before rebuilding:

```bash
./bin/wally backup ./backups/pre-upgrade-$(date -u +%Y%m%dT%H%M%SZ).tgz
docker tag wally-west:local wally-west:pre-upgrade

docker compose up -d --build
./bin/wally status
```

To roll back immediately to the previous image without deleting the data volume:

```bash
docker tag wally-west:pre-upgrade wally-west:local
docker compose up -d --force-recreate --no-build
./bin/wally status
```

On bare-metal / LXC hosts managed by `systemd` (`deploy/systemd/wally-west.service`), run `wally backup`, swap `/opt/wally-west/release` (keeping `/opt/wally-west/release.prev`), restart via `sudo systemctl restart wally-west`, and verify `curl -fsS http://127.0.0.1:8390/ready`.

## 7. Fail-Closed `DETS` Diagnostics with `GET /ready`

In `v0.7.0`, `Queue`, `Integrations`, and `Runners` fail closed on `init/1` whenever a `DETS` file fails to open (`{:stop, {:dets_open_failed, table, reason}}`). In addition:

- `GET /health` exposes `"dets_ok": true|false` and `"s3_enabled": true|false`.
- `GET /ready` (and `/api/v1/ready`, used by the `Dockerfile` `HEALTHCHECK` and by `readinessProbe` in `k8s/02-controller-statefulset.yaml`) returns **`200`** (`"status": "ready"`) only when all three `DETS` tables and supervised role processes are healthy, returning **`503 SERVICE_UNAVAILABLE`** with per-table health (`dets.queue`, `dets.integrations`, `dets.runners`) on degradation.

If `GET /ready` returns `503` or the `WallyDetsDegraded` alert (`deploy/prometheus-alerts.yml`) fires:

1. Stop the service (`docker compose stop wally-west` or `sudo systemctl stop wally-west`) to prevent further writes.
2. Check ownership/permissions (`uid 1000`, `0700` directory, `0600` files) and free disk space.
3. Restore the latest SHA-256 verified `.tgz` bundle using Section 3 and confirm `./bin/wally status`.
