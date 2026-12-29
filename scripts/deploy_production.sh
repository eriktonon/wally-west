#!/usr/bin/env bash
# Deploy de producao do Wally West no LXC/host de producao com rollback automatico.
# Uso:
#   WALLY_DEPLOY_HOST=wally.example.internal ./scripts/deploy_production.sh
# O script espera uma release glibc ja construida em dist/release
# e o helper em dist/wally-step-helper.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOST="${WALLY_DEPLOY_HOST:?defina WALLY_DEPLOY_HOST}"
USER_NAME="${WALLY_DEPLOY_USER:-root}"
HTTP_PORT="${WALLY_HTTP_PORT:-8390}"
RELEASE_SRC="${WALLY_RELEASE_DIR:-$ROOT/dist/release}"
HELPER_SRC="${WALLY_HELPER_BIN:-$ROOT/dist/wally-step-helper}"
CLI_SRC="${WALLY_CLI_BIN:-$ROOT/bin/wally}"
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=10 "${USER_NAME}@${HOST}")
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
REMOTE_STAGE="/tmp/wally-west-deploy-${STAMP}"

test -x "${RELEASE_SRC}/bin/wally_west"
test -x "${HELPER_SRC}"
file "${RELEASE_SRC}/erts-"*/bin/beam.smp | grep -q "GNU/Linux"

echo "=== backup e staging em ${HOST} (stamp=${STAMP}) ==="
"${SSH[@]}" "mkdir -p '${REMOTE_STAGE}' /var/lib/wally-west/backups/pre-deploy-${STAMP}"
tar -C "${RELEASE_SRC}" -czf - . | "${SSH[@]}" "mkdir -p '${REMOTE_STAGE}/release' && tar -C '${REMOTE_STAGE}/release' -xzf -"
scp -o BatchMode=yes -o ConnectTimeout=10 \
  "${HELPER_SRC}" "${USER_NAME}@${HOST}:${REMOTE_STAGE}/wally-step-helper"

if [ -f "${CLI_SRC}" ]; then
  scp -o BatchMode=yes -o ConnectTimeout=10 \
    "${CLI_SRC}" "${USER_NAME}@${HOST}:${REMOTE_STAGE}/wally"
fi

"${SSH[@]}" "STAMP='${STAMP}' REMOTE_STAGE='${REMOTE_STAGE}' HTTP_PORT='${HTTP_PORT}' bash -s" <<'EOF'
set -euo pipefail

BACKUP="/var/lib/wally-west/backups/pre-deploy-${STAMP}"
PREV_RELEASE="/opt/wally-west/release.prev-${STAMP}"
ROLLBACK_ARMED=0

on_exit() {
  local rc=$?
  rm -rf "${REMOTE_STAGE}" 2>/dev/null || true

  if [ "${rc}" -ne 0 ] && [ "${ROLLBACK_ARMED}" -eq 1 ]; then
    echo "=== [ROLLBACK] falha pos-swap (rc=${rc}); restaurando ${PREV_RELEASE} ===" >&2
    systemctl stop wally-west.service 2>/dev/null || true

    if [ -d "${PREV_RELEASE}" ]; then
      rm -rf /opt/wally-west/release
      mv "${PREV_RELEASE}" /opt/wally-west/release
    fi

    if [ -f "${BACKUP}/wally-step-helper.prev" ]; then
      install -m 04750 -o root -g wally "${BACKUP}/wally-step-helper.prev" /usr/local/bin/wally-step-helper
    fi

    if [ -f "${BACKUP}/wally.prev" ]; then
      install -m 0755 -o root -g root "${BACKUP}/wally.prev" /usr/local/bin/wally
    fi

    systemctl start wally-west.service || true
    echo "=== [ROLLBACK] release anterior restaurada em /opt/wally-west/release ===" >&2
  fi

  exit "${rc}"
}
trap on_exit EXIT

mkdir -p "${BACKUP}" /var/lib/wally-west /opt/wally-west
chmod 700 "${BACKUP}"

systemctl stop wally-west.service

# Preserva /var/lib/wally-west intacto e copia snapshot completo de estado e metadados
# Nota: plugin-sts-keys.json e propositalmente omitido (chaves STS efemeras, ADR-119 §4.2)
for item in \
  wally-west.dets \
  wally-integrations.dets \
  wally-runners.dets \
  audit.jsonl \
  audit.jsonl.1 \
  templates.json \
  plugins.json \
  plugin-packages \
  logs \
  archive; do
  if [ -e "/var/lib/wally-west/${item}" ]; then
    cp -a "/var/lib/wally-west/${item}" "${BACKUP}/"
  fi
done

if [ -f /usr/local/bin/wally-step-helper ]; then
  cp -a /usr/local/bin/wally-step-helper "${BACKUP}/wally-step-helper.prev"
fi
if [ -f /usr/local/bin/wally ]; then
  cp -a /usr/local/bin/wally "${BACKUP}/wally.prev"
fi

chmod -R u=rwX,go= "${BACKUP}"

ROLLBACK_ARMED=1

if [ -d /opt/wally-west/release ]; then
  mv /opt/wally-west/release "${PREV_RELEASE}"
fi
mv "${REMOTE_STAGE}/release" /opt/wally-west/release
chown -R root:root /opt/wally-west/release
install -m 04750 -o root -g wally "${REMOTE_STAGE}/wally-step-helper" /usr/local/bin/wally-step-helper

if [ -f "${REMOTE_STAGE}/wally" ]; then
  install -m 0755 -o root -g root "${REMOTE_STAGE}/wally" /usr/local/bin/wally
fi

systemctl start wally-west.service

HEALTH_OK=0
READY_OK=0
for _ in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:${HTTP_PORT}/health" >/tmp/wally-health.json 2>/dev/null && \
     grep -q '"status":"ok"' /tmp/wally-health.json; then
    HEALTH_OK=1
    if curl -fsS "http://127.0.0.1:${HTTP_PORT}/ready" >/tmp/wally-ready.json 2>/dev/null; then
      READY_OK=1
      break
    fi
  fi
  sleep 1
done

test "${HEALTH_OK}" -eq 1
test "${READY_OK}" -eq 1

# Health e Readiness verificados com sucesso: desarma o rollback automatico
ROLLBACK_ARMED=0

# Poda deterministica pos-deploy: retem as 3 ultimas releases anteriores e os 5 ultimos snapshots pre-deploy
rm -rf /opt/wally-west/release.bad-* /opt/wally-west/release.old 2>/dev/null || true
ls -1dt /opt/wally-west/release.prev-* 2>/dev/null | tail -n +4 | xargs -r rm -rf
ls -1dt /var/lib/wally-west/backups/pre-deploy-* 2>/dev/null | tail -n +6 | xargs -r rm -rf

echo "BACKUP=${BACKUP}"
echo "ROLLBACK=${PREV_RELEASE}"
cat /tmp/wally-health.json
echo
cat /tmp/wally-ready.json
echo
EOF

echo "=== deploy concluido com sucesso stamp=${STAMP} ==="
