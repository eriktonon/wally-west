---
title: "Backup, restore, upgrade e rotação de credenciais"
slug: "backup-restore-upgrade-e-rotacao"
sidebar_position: 5
category: "operacao-e-deploy"
order: 5
version: "0.9.0"
---

# Backup, restore, upgrade e rotação de credenciais

Este runbook cobre os procedimentos Day-2 de backup a quente sem downtime, restore, upgrade/rollback (em Docker Compose e `systemd`), diagnóstico de prontidão `GET /ready` e rotação sem downtime de `WALLY_MASTER_KEY`, `WALLY_ADMIN_TOKEN` e `WALLY_METRICS_TOKEN`.

## O que cada arquivo de estado guarda

No Docker Compose, o volume `wally_west_data` monta em `/app/tmp` (`0700`); em instalações `systemd` (`deploy/systemd/wally-west.service`), o diretório equivalente é `/var/lib/wally-west` (`0700`). Os workspaces efêmeros de jobs vivem separados em `WALLY_WORK_DIR` (`/var/run/wally-work` ou `/run/wally-west/work`):

| Caminho | Conteúdo | Entra no Hot-Backup (`/api/v1/system/backup`)? | Entra no Snapshot só da Fila? |
| :--- | :--- | :---: | :---: |
| `wally-west.dets` | Pipelines, runs, jobs e leases ativos | ✅ Sim (com hash SHA-256) | ✅ Sim (`Queue.snapshot/1`) |
| `wally-integrations.dets` | Cofre `AES-256-GCM` (IAM, conectores SCM, segredos e notificações) | ✅ Sim (com hash SHA-256) | ❌ Não |
| `wally-runners.dets` | Cadastro da frota, tags `runs_on` e hashes `wally_rnr_*` | ✅ Sim (com hash SHA-256) | ❌ Não |
| `audit.jsonl` e `templates.json` | Trilha append-only de auditoria e catálogo imutável `uses` | ✅ Sim (com hash SHA-256) | ❌ Não |
| `plugins.json` e `plugin-packages/*.tgz` | Estado e pacotes originais do SDK de Plugins (`webhook_secret` e `webhook_secret_prev` ficam cifrados em `AES-256-GCM` no `plugins.json` ativo e são removidos do backup; restauração marca `disabled` + `needs_credentials_rotate: true`) | ✅ Sim (`plugin-packages/*.tgz` opcional via `WALLY_BACKUP_PLUGIN_PACKAGES`) | ❌ Não |
| `plugin-sts-keys.json` | Chaves Ed25519 efêmeras do STS interno de plugins | ❌ Não (excluído por segurança; nova chave é gerada no boot) | ❌ Não |
| `artifacts/`, `logs/`, `archive/` | Artefatos binários, logs `.log.gz` e histórico frio `.jsonl.gz` (locais ou replicados no S3) | ❌ Não (use S3 ou backup do volume) | ❌ Não |

Guarde sempre o `.tgz` do backup fora do host e mantenha a `WALLY_MASTER_KEY` correspondente em um cofre corporativo externo. Sem a chave mestra que cifrou `wally-integrations.dets`, os envelopes AEAD não podem ser decifrados.

## 1. Hot-Backup Atômico Sem Downtime (`wally backup` / `POST /api/v1/system/backup`)

`WallyWest.Backup.bundle/1` sincroniza atomicamente as três tabelas `DETS` (`Queue`, `Integrations` e `Runners`), inclui `audit.jsonl`, `templates.json`, `plugins.json` (sem `webhook_secret`/`webhook_secret_prev`), os pacotes originais `plugin-packages/*.tgz` (quando `WALLY_BACKUP_PLUGIN_PACKAGES=true`, padrão) e um `manifest.json` com tamanhos, hashes SHA-256 individuais e o indicador `"plugin_packages_included": true|false`, gerando um pacote `.tgz` com permissão `0600` sem interromper builds em andamento (`0 ms` de downtime). Defina `WALLY_BACKUP_PLUGIN_PACKAGES=false` caso gerencie os pacotes `.tgz` em um repositório externo de artefatos e queira backups enxutos apenas com o estado `plugins.json`. `plugin-sts-keys.json` é excluído propositalmente para reduzir o raio de impacto de um backup vazado.

### Via CLI Oficial `wally` (Recomendado)

A CLI chama `POST /api/v1/system/backup?download=true`, confere obrigatoriamente o digest `x-wally-sha256` contra o arquivo baixado antes de promovê-lo no disco e aplica `chmod 600`:

```bash
./bin/wally backup ./backups/wally-control-plane-$(date -u +%Y%m%dT%H%M%SZ).tgz
```

### Via `curl` na API REST

```bash
ADMIN_TOKEN="$(grep '^WALLY_ADMIN_TOKEN=' .env | cut -d= -f2-)"
OUT="wally-backup-$(date -u +%Y%m%dT%H%M%SZ).tgz"

# Stream direto do .tgz com cabeçalho x-wally-sha256
(umask 077 && curl -fsS -X POST "http://127.0.0.1:8390/api/v1/system/backup?download=true" \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -D /tmp/wally-bkp.hdr \
  -o "${OUT}")

EXPECTED_SHA="$(awk 'tolower($1)=="x-wally-sha256:" {gsub(/\r/,"",$2); print tolower($2)}' /tmp/wally-bkp.hdr)"
ACTUAL_SHA="$(sha256sum "${OUT}" | awk '{print $1}')"
rm -f /tmp/wally-bkp.hdr
test "${EXPECTED_SHA}" = "${ACTUAL_SHA}" && echo "BACKUP_OK sha256=${ACTUAL_SHA}"
```

Se você omitir `?download=true`, `POST /api/v1/system/backup` grava o `.tgz` (`0600`) em `<data_dir>/backups/` no servidor e retorna o JSON com `path`, `sha256`, `size_bytes` e `files`.

## 2. Backup Frio Completo do Volume (Incluindo `artifacts/`, `logs/` e `archive/`)

Quando você não utiliza replicação S3/MinIO (`WALLY_ARTIFACT_S3_*`) e deseja arquivar também todos os binários de `artifacts/`, `.log.gz` e `.jsonl.gz` do volume local:

```bash
docker compose stop wally-west
VOLUME="$(docker volume ls -q | grep wally_west_data | head -n 1)"
docker run --rm -v "${VOLUME}:/data:ro" -v "$PWD:/backup" alpine:3.21 \
  tar -C /data -czf "/backup/wally-west-volume-$(date -u +%Y%m%dT%H%M%SZ).tgz" .
chmod 600 wally-west-volume-*.tgz
docker compose start wally-west
curl -fsS http://127.0.0.1:8390/ready
```

## 3. Restore Completo do Plano de Controle (Hot-Backup `.tgz` ou Volume)

Para restaurar um pacote gerado por `./bin/wally backup` (ou um `.tgz` completo do volume) no Docker Compose, pare o controlador para liberar o lock single-writer dos arquivos `DETS`, extraia os arquivos preservando o dono `1000:1000` (`wally:wally`) e valide `GET /ready`:

```bash
BACKUP_TGZ="./backups/wally-control-plane-AAAAMMDDTHHMMSSZ.tgz"

# 1. Conferir o manifesto antes de extrair
tar -xzOf "${BACKUP_TGZ}" manifest.json | jq .

# 2. Parar o controlador, restaurar no volume e ajustar permissões 0600/0700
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

# 3. Subir e validar prontidão fail-closed das 3 tabelas DETS
docker compose start wally-west
./bin/wally status
```

> [!NOTE]
> Após restaurar um backup com plugins do SDK, o `WallyWest.PluginHost` reextrai e reverifica cada `plugin-packages/<id>-<version>.tgz` no boot. Plugins com backend sobem em `disabled` com `needs_credentials_rotate: true` (pois `webhook_secret` não entra no backup); execute `./bin/wally plugin-packages rotate-webhook <id>` antes de reabilitá-los. `plugin-sts-keys.json` é recriado automaticamente e os backends rebuscam o JWKS.

Em hosts com `systemd` (`deploy/systemd/wally-west.service`), pare a unidade com `sudo systemctl stop wally-west`, extraia os arquivos do pacote em `/var/lib/wally-west` com `chown -R wally:wally` e `chmod 0600` nos arquivos regulares, inicie com `sudo systemctl start wally-west` e rode `wally status`.

### Snapshot e Restore Isolado Apenas da Fila (`wally-west.dets`)

Quando quiser criar ou restaurar um checkpoint somente de `wally-west.dets` sem tocar no cofre nem na frota:

```bash
# Snapshot apenas da fila
docker exec wally-west-standalone /app/bin/wally_west rpc \
  'WallyWest.Queue.snapshot("/app/tmp/backup-queue.dets")'
docker cp wally-west-standalone:/app/tmp/backup-queue.dets ./backup-queue.dets
chmod 600 ./backup-queue.dets

# Restore pré-validado em modo leitura (verifica schema_version antes do rename atômico)
docker cp ./backup-queue.dets wally-west-standalone:/app/tmp/backup-queue.dets
docker exec wally-west-standalone /app/bin/wally_west rpc \
  'WallyWest.Queue.restore("/app/tmp/backup-queue.dets")'
```

## 4. Rotação Sem Downtime de `WALLY_MASTER_KEY` (`WALLY_MASTER_KEY_PREVIOUS` + `/rekey`)

A `v0.7.0` suporta rotação criptográfica completa de `wally-integrations.dets` sem perda de segredos e sem janela vazia no cofre:

1. Gere um hot-backup prévio com `./bin/wally backup`.
2. No `.env` (ou no Secret Kubernetes / `/etc/wally-west/wally-west.env`), mova a chave atual para `WALLY_MASTER_KEY_PREVIOUS` e grave a nova chave de 256 bits em `WALLY_MASTER_KEY`:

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

3. Durante essa janela de transição, leituras de registros antigos funcionam imediatamente via fallback AEAD de `WALLY_MASTER_KEY_PREVIOUS`. Acione `POST /api/v1/system/vault/rekey` para recifrar atomicamente todos os conectores SCM, provedor IAM, segredos `env`/`file`/`ssh_key`, canais de notificação (`wally-integrations.dets`) **e** os `webhook_secret`/`webhook_secret_prev` dos plugins do SDK em `plugins.json` sob a nova `WALLY_MASTER_KEY` com novos IVs de 96 bits:

```bash
ADMIN_TOKEN="$(grep '^WALLY_ADMIN_TOKEN=' .env | cut -d= -f2-)"

curl -fsS -X POST http://127.0.0.1:8390/api/v1/system/vault/rekey \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{}' | jq .
```

> [!IMPORTANT]
> O endpoint `/api/v1/system/vault/rekey` opera em modo **fail-closed**: se qualquer envelope existente não puder ser decifrado por `WALLY_MASTER_KEY` nem por `WALLY_MASTER_KEY_PREVIOUS`, a operação aborta com `422 REKEY_DECRYPT_FAILED` antes de tocar no `DETS`.

4. Após confirmar `"status": "ok"`, `rekeyed_records` e `plugin_secrets_reencrypted`, limpe `WALLY_MASTER_KEY_PREVIOUS=` no `.env` e recrie o container para aposentadoria definitiva da chave antiga:

```bash
awk '
  /^WALLY_MASTER_KEY_PREVIOUS=/ { print "WALLY_MASTER_KEY_PREVIOUS="; next }
  { print }
' .env > .env.tmp && mv .env.tmp .env
chmod 600 .env

docker compose up -d --force-recreate wally-west
./bin/wally status
```

## 5. Rotação de `WALLY_ADMIN_TOKEN` e `WALLY_METRICS_TOKEN`

Os tokens Bearer estáticos são lidos do ambiente na subida. Para rotacionar `WALLY_ADMIN_TOKEN` (ou `WALLY_METRICS_TOKEN`, que é independente):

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

## 6. Upgrade e Rollback da Release

No Docker Compose (`image: wally-west:local`), gere um hot-backup e preserve a tag da imagem atual antes de reconstruir:

```bash
./bin/wally backup ./backups/pre-upgrade-$(date -u +%Y%m%dT%H%M%SZ).tgz
docker tag wally-west:local wally-west:pre-upgrade

docker compose up -d --build
./bin/wally status
```

Para rollback imediato à imagem anterior sem apagar o volume:

```bash
docker tag wally-west:pre-upgrade wally-west:local
docker compose up -d --force-recreate --no-build
./bin/wally status
```

Em hosts bare-metal / LXC gerenciados por `systemd` (`deploy/systemd/wally-west.service`), execute `wally backup`, substitua `/opt/wally-west/release` (mantendo um symlink ou diretório `/opt/wally-west/release.prev`), reinicie com `sudo systemctl restart wally-west` e valide `curl -fsS http://127.0.0.1:8390/ready`.

## 7. Diagnóstico Fail-Closed de `DETS` com `GET /ready`

Na `v0.7.0`, as tabelas `Queue`, `Integrations` e `Runners` falham de modo fechado na inicialização caso o arquivo `DETS` não possa ser aberto (`{:stop, {:dets_open_failed, table, reason}}`). Além disso:

- `GET /health` inclui `"dets_ok": true|false` e `"s3_enabled": true|false`.
- `GET /ready` (e `/api/v1/ready`, utilizado pelo `HEALTHCHECK` oficial do `Dockerfile` e pela `readinessProbe` de `k8s/02-controller-statefulset.yaml`) responde **`200`** (`"status": "ready"`) somente quando todas as três tabelas `DETS` e os processos supervisionados do papel ativo estão íntegros, devolvendo **`503 SERVICE_UNAVAILABLE`** com o mapa por tabela (`dets.queue`, `dets.integrations`, `dets.runners`) em caso de degradação.

Se `GET /ready` responder `503` ou o alerta `WallyDetsDegraded` (`deploy/prometheus-alerts.yml`) disparar:

1. Pare o serviço (`docker compose stop wally-west` ou `sudo systemctl stop wally-west`) para evitar escritas adicionais.
2. Verifique permissões (`uid 1000`, diretório `0700`, arquivos `0600`) e espaço livre em disco.
3. Restaure o último pacote `.tgz` verificado por SHA-256 conforme a Seção 3 e valide `./bin/wally status`.
