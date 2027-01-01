---
title: "Modo Cluster HA Stateless, PostgreSQL 16, S3 Direto e Migração"
slug: "modo-cluster-ha-postgres-s3-e-migracao"
sidebar_position: 6
category: "operacao-e-deploy"
order: 6
version: "0.9.0"
---

# Modo Cluster HA Stateless, PostgreSQL 16, S3 Direto e Migração

O Wally West sobe de fábrica sobre tabelas locais `ETS` + `DETS` (`WALLY_STORAGE_DRIVER=dets`), dispensando banco de dados externo em instalações de controlador único. Quando a instância aproxima-se do limite físico de `2 GiB` por arquivo `DETS` do Erlang ou exige alta disponibilidade ativa-ativa com múltiplos controladores distribuídos entre zonas de falha, definir `WALLY_STORAGE_DRIVER=postgres` converte a mesma release OTP para o modo **Cluster HA Stateless Ativo-Ativo**.

Todos os comandos deste guia estão prontos para cópia e execução direta em Docker Compose (`docker-compose.cluster.yml`), migração `DETS -> PostgreSQL 16` online ou offline (`./bin/wally storage migrate`) e Kubernetes sob `PodSecurity: restricted` (`k8s/cluster-ha/`).

## 1. Matriz de Decisão: Escolhendo Entre os 3 Modos Operacionais

Mantenha a topologia mais simples que atenda aos seus requisitos de disponibilidade e vazão:

| Dimensão | Modo 1: Single-Node Zero-SQL | Modo 2: Single-Node + Salus IAM PQC + Frota | Modo 3: Cluster HA Stateless (`postgres`) |
| :--- | :--- | :--- | :--- |
| **`WALLY_STORAGE_DRIVER`** | `dets` *(padrão se omitido)* | `dets` | `postgres` |
| **Réplicas do plano de controle** | `1` (`WALLY_ROLE=all`) | `1` (`WALLY_ROLE=controller`, `StatefulSet`) | `2..N` ativo-ativo (`Deployment`, zero PVCs) |
| **Banco e pool de conexões** | Nenhum (arquivos `DETS` locais `0600`) | Nenhum (arquivos `DETS` locais `0600`) | PostgreSQL 16 (particionado) + PgBouncer (`:6432`) |
| **SSE multi-pod e coerência de cache** | `EventRegistry` em memória local | `EventRegistry` em memória local | `WallyWest.PubSub` (`LISTEN/NOTIFY` `< 20 ms`) |
| **Fencing de Scheduler e GitOps** | Loop local direto | Loop local direto | `WallyWest.ClusterLease` (failover `< 5 s`) |
| **Plano de dados (Artefatos e Cache L2)** | Disco local (+ réplica S3 opcional) | Stream HTTP no controlador (+ S3 opcional) | Direto Runner <-> S3 via URLs SigV4 de `5 min` |
| **Escalonamento de runners** | Slots locais embutidos (`< 70 ms`) | Frota estática ou HPA `WALLY_ROLE=runner` | Efêmeros `WALLY_RUNNER_ONCE=true` + KEDA `0..100` |
| **RAM ociosa / modelo de backup** | `55-110 MiB` / `./bin/wally backup` (`.tgz`) | `55-110 MiB` / `./bin/wally backup` (`.tgz`) | `~110-180 MiB` por pod / `pg_dump` + PITR WAL |

### Gatilhos Automáticos do Consultor de Escala (`cluster_recommendation`)

Enquanto o nó opera em `dets`, `WallyWest.Storage.cluster_recommendation/1` avalia três limiares objetivos e expõe o bloco `cluster_recommendation` em `GET /api/v1/system/storage` e em `./bin/wally storage status`:

| Indicador Avaliado | Limiar de Migração | Significado Operacional |
| :--- | :--- | :--- |
| `dets_usage_pct` | `>= 50.0%` (`~1 GiB` de `2 GiB`) | `wally-west.dets` atingiu metade do teto físico de `2 GiB` do Erlang/OTP. |
| `runners_online` | `>= 10` runners ativos | A concorrência da frota beneficia-se de múltiplos controladores e claims `FOR UPDATE SKIP LOCKED`. |
| `total_runs_dispatched` | `>= 5.000` runs | O volume acumulado justifica retenção SQL particionada por mês e backup contínuo via WAL/PITR. |

Consulte o estado atual e o diagnóstico do consultor a qualquer momento:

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

## 2. Subindo o Cluster HA Completo com Docker Compose

O arquivo `docker-compose.cluster.yml` sobe uma topologia ativa-ativa completa para homologação ou produção em VM dedicada:

- **`postgres` (`:5432`) + `pgbouncer` (`:6432`)**: PostgreSQL 16 (`scram-sha-256`) protegido pelo PgBouncer em `pool_mode = transaction` (`deploy/cluster/pgbouncer.ini`).
- **`minio` (`:9000`) + `minio-init`**: object storage compatível com S3 com criação idempotente do bucket `wally-artifacts`.
- **`wally-controller-1` e `wally-controller-2`**: dois controladores 100% stateless (`read_only: true`, `tmpfs` isolado em RAM, **zero** volumes `DETS` persistentes ou compartilhados).
- **`wally-lb` (`127.0.0.1:8390`)**: balanceador Nginx round-robin (`deploy/cluster/nginx-ha.conf`) com suporte a streaming SSE sem bufferização.
- **`wally-runner-1` e `wally-runner-2`** (mais `wally-runner-once` sob `--profile once`): workers outbound operando com **zero** credenciais de banco, cofre, admin ou S3.

```mermaid
flowchart LR
    Client["CLI / Console Web / Webhooks"] --> LB["wally-lb (Nginx :8390)"]
    LB --> C1["wally-controller-1 (stateless)"]
    LB --> C2["wally-controller-2 (stateless)"]

    C1 -->|"WALLY_DATABASE_URL (:6432 unnamed)"| PGB["pgbouncer (transaction pool)"]
    C2 -->|"WALLY_DATABASE_URL (:6432 unnamed)"| PGB
    PGB --> PG[("PostgreSQL 16 (:5432)")]

    C1 -.->|"WALLY_DATABASE_DIRECT_URL (LISTEN/NOTIFY <20ms)"| PG
    C2 -.->|"WALLY_DATABASE_DIRECT_URL (LISTEN/NOTIFY <20ms)"| PG

    C1 -->|"Presign / HEAD verify"| S3[("MinIO / S3 (wally-artifacts)")]
    C2 -->|"Presign / HEAD verify"| S3

    R1["wally-runner-1..N (0 chaves DB/S3)"] -->|"HTTPS Pull-Lease"| LB
    R1 -->|"SigV4 PUT/GET direto (TTL 300s)"| S3
```

### Passo 1: Gerar as credenciais em `.env.cluster`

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

### Variáveis Obrigatórias dos Controladores no Modo Cluster

| Variável | Valor no `docker-compose.cluster.yml` | Papel Técnico |
| :--- | :--- | :--- |
| `WALLY_STORAGE_DRIVER` | `postgres` | Comuta Queue, Runners, Cofre, Auditoria, PluginHost/STS, metadados de Artefatos, PubSub e ClusterLease para o PostgreSQL 16. |
| `WALLY_DATABASE_URL` | `postgres://wally:<pw>@pgbouncer:6432/wally_west` | Roteia queries transacionais e claims `FOR UPDATE SKIP LOCKED` pelo PgBouncer. |
| `WALLY_DATABASE_PREPARE` | `unnamed` *(padrão)* | Configura `prepare: :unnamed` no `Postgrex`, eliminando colisões de prepared statement (`42P05`) no PgBouncer `pool_mode = transaction`. |
| `WALLY_DATABASE_DIRECT_URL` | `postgres://wally:<pw>@postgres:5432/wally_west` | Conexão direta persistente de sessão para `Postgrex.Notifications` (`LISTEN/NOTIFY` de SSE e invalidação de cache ETS/persistent_term em `< 20 ms`). |
| `WALLY_MASTER_KEY` | Mesma chave hex de 64 chars em todos os controladores | Decifra `wally_vault_entries` (`AES-256-GCM`) e as chaves Ed25519 do `PluginSts` em `wally_system_kv`. Nunca montada nos runners. |
| `WALLY_ARTIFACT_S3_*` | `ENDPOINT`, `BUCKET`, `REGION`, `ACCESS_KEY`, `SECRET_KEY` | Restritas **exclusivamente aos controladores** para assinar URLs SigV4 de `5 min`, validar `HEAD` no commit e gravar logs `.log.gz`. |
| `WALLY_ARTIFACT_S3_PUBLIC_ENDPOINT` | URL externa opcional do S3 alcançável pelos runners | Quando runners rodam fora da rede interna Docker/K8s, assina o cabeçalho `host` público em vez do DNS interno do serviço. |

### Passo 2: Subir o cluster e validar `/health` e `/ready`

No primeiro boot, `WallyWest.Storage.Postgres.migrate!/1` aplica automaticamente as migrações DDL idempotentes (incluindo particionamento mensal `PARTITION BY RANGE` e partições `DEFAULT` para `wally_triggers`, `wally_jobs` e `wally_audit_events`).

```bash
docker compose --env-file .env.cluster -f docker-compose.cluster.yml up -d --build

# Exportar o WALLY_ADMIN_TOKEN na sessão atual para uso com a CLI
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

Resposta esperada em `/ready` (`HTTP 200`):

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

Para testar um worker efêmero de job único (`WALLY_RUNNER_ONCE=true`) contra o balanceador ativo:

```bash
docker compose --env-file .env.cluster -f docker-compose.cluster.yml \
  --profile once run --rm wally-runner-once
```

---

## 3. Migração Lossless em 1 Comando (`DETS -> PostgreSQL 16`)

`WallyWest.Storage.Migrator` migra uma instância `dets` existente para o PostgreSQL 16 de forma transacional e idempotente (`ON CONFLICT DO UPDATE`). Repetir o comando é seguro e não duplica registros.

### Garantias Criptográficas e de Integridade na Migração

1. **Zero exposição de segredos em texto claro (`wally-integrations.dets` -> `wally_vault_entries`)**: os envelopes `AES-256-GCM` (IV aleatório de 96 bits, tag GCM de 16 bytes e `AAD` vinculado ao registro) são copiados intactos em formato binário cifrado, sem jamais decifrar tokens SCM, segredos de step, `client_secret` de IAM ou URLs de webhook durante a migração.
2. **Selagem das chaves Ed25519 do `PluginSts` (`plugin-sts-keys.json` -> `wally_system_kv`)**: o chaveiro STS em disco é selado com `HKDF-SHA256` + `AES-256-GCM` (`AAD = "plugin-sts-keys:v1"`) sob a `WALLY_MASTER_KEY` antes de ser persistido em `wally_system_kv`, junto de `plugins.json` e `plugin-packages/*.tgz`.
3. **Desduplicação determinística de auditoria (`audit.jsonl.1` + `audit.jsonl` -> `wally_audit_events`)**: cada linha recebe um digest determinístico `mig_<sha256>`, preservando a ordem cronológica exata sem duplicatas em reexecuções.
4. **Verificação pós-migração (`verified: true` + `integrity_sha256`)**: antes de concluir, o migrador confere contagens e presença de todas as chaves primárias em `wally_pipelines`, `wally_triggers`, `wally_jobs`, `wally_runners`, `wally_vault_entries`, `wally_audit_events` e `wally_artifacts_meta`, emitindo o hash canônico `integrity_sha256`.

### Backup Prévio Obrigatório Antes do Cutover

Gere sempre um hot-backup `.tgz` atômico da instância `dets` antes de iniciar a migração:

```bash
./bin/wally storage status | jq '{storage_driver, stored_pipelines_count, stored_runs_count, stored_jobs_count}'
./bin/wally backup pre-cluster-cutover.tgz
ls -lh pre-cluster-cutover.tgz
```

### Opção A: Migração Online via CLI ou API REST

Indicada para pré-popular o PostgreSQL enquanto o nó `dets` ainda responde via HTTP (exige `WALLY_ADMIN_TOKEN` ou permissão IAM `:vault_manage`). Aponte `--database-url` diretamente para a porta `:5432` do PostgreSQL para que as migrações DDL rodem em conexão de sessão:

```bash
./bin/wally storage migrate \
  --from dets \
  --to postgres \
  --database-url "postgres://wally:${POSTGRES_PASSWORD}@127.0.0.1:5432/wally_west"
```

Chamada equivalente via API REST (`POST /api/v1/system/storage/migrate`):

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

### Opção B: Janela de Cutover Offline via Release `eval` (Recomendado para o Delta Final)

Para eliminar qualquer mutação concorrente durante a virada de chave, pare o container `dets` e execute `--offline` lendo o diretório `/app/tmp` (aciona `/app/bin/wally_west eval 'WallyWest.Storage.Migrator.cli_main()'` sem abrir a porta HTTP Bandit):

```bash
# Dentro do container ou host onde /app/tmp contém os arquivos wally-*.dets:
./bin/wally storage migrate \
  --offline \
  --database-url "postgres://wally:${POSTGRES_PASSWORD}@postgres:5432/wally_west"
```

Ou diretamente via `docker run` montando o volume `wally_data` em modo somente leitura na rede do cluster:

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

Confirme `"status": "migrated"` e `"verified": true` no relatório JSON retornado:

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

Com `verified: true`, suba os controladores stateless com `WALLY_STORAGE_DRIVER=postgres` preservando **exatamente a mesma `WALLY_MASTER_KEY`**.

---

## 4. Separação Control-Plane vs. Data-Plane (S3 Pré-Assinado Direto e Cache L1/L2)

No modo Cluster HA, binários pesados nunca transitam pela RAM dos controladores e nenhum Runner recebe chaves mestras do S3 (`WALLY_ARTIFACT_S3_ACCESS_KEY` ou `WALLY_ARTIFACT_S3_SECRET_KEY`).

```mermaid
sequenceDiagram
    participant R as "Runner (0 Chaves S3)"
    participant C as "Controlador Stateless (:8390)"
    participant S3 as "Bucket S3 / MinIO"

    R->>C: POST /api/v1/runners/leases/:id/cache/presign (op="restore", hash, scopes)
    C-->>R: 200 OK (direct_s3=true, hit=true, URL SigV4 GET TTL=300s, sha256)
    R->>S3: GET cache/<pipe>/<scope>/<hash>.tar.gz (stream 64 KiB + checagem SHA-256)
    Note over R: Extrai tar.gz com guarda anti-traversal (rejeita .., paths absolutos e symlinks externos)

    Note over R: Executa step; transmite deltas <= 4 KiB via PubSub (0 linhas brutas de log no SQL)

    R->>C: POST /api/v1/runners/leases/:id/artifacts/presign (name, size_bytes, sha256)
    C-->>R: 200 OK (URL SigV4 PUT TTL=300s)
    R->>S3: PUT <trigger_id>/<step_key>/<name> (upload em stream de 64 KiB)
    R->>C: POST /api/v1/runners/leases/:id/artifacts/commit (name, size_bytes, sha256)
    C->>S3: HEAD object (confere size_bytes) + grava sidecar .sha256
    C-->>R: 200 OK (persiste registro em wally_artifacts_meta)
```

### Endpoints Pré-Assinados Escopados por Lease (`TTL <= 300 s`)

Todas as rotas abaixo exigem autenticação do runner (`wally_rnr_*`) **e** fencing monotônico `lease_epoch` (`409 STALE_LEASE` caso o lease tenha expirado):

| Endpoint | Função | Verificação e Fallback |
| :--- | :--- | :--- |
| `POST /api/v1/runners/leases/:id/artifacts/presign` | Valida nome seguro, `size_bytes <= WALLY_MAX_ARTIFACT_BYTES` (padrão `256 MiB`) e `sha256` hex de 64 chars; emite URL SigV4 `PUT` válida por `300 s`. | Faz fallback transparente para `PUT .../artifacts/:filename` se o S3 estiver desligado. |
| `POST /api/v1/runners/leases/:id/artifacts/commit` | Executa `HEAD` no S3 confirmando `size_bytes`, grava o sidecar `<key>.sha256` no bucket e registra `wally_artifacts_meta` no PostgreSQL. | Torna o artefato visível em qualquer pod controlador stateless mesmo com `0` arquivos em disco local. |
| `POST /api/v1/runners/leases/:id/upstream-artifacts/presign` | Emite URL SigV4 `GET` de `300 s` mais o `sha256` esperado para steps consumidores de `$WALLY_ARTIFACTS`. | O runner recalcula `SHA-256` em stream durante o download (`GET` via controlador se S3 estiver desligado). |
| `POST /api/v1/runners/leases/:id/cache/presign` | Resolve o cache de build L2 `.tar.gz` (`op: "restore"` na ordem `branch exata -> main -> master -> default`, ou `op: "save"`). | Bloqueia `op: "save"` em runs de `merge_request` com `403 FORBIDDEN` (proteção anti-poisoning). |
| `POST /api/v1/runners/leases/:id/cache/commit` | Confirma o upload de `cache/<pipeline_id>/<scope_slug>/<hash>.tar.gz` via `HEAD` no S3 e grava o `.sha256`. | O cache L1 em disco local evita tráfego S3 em runners fixos aquecidos; o L2 hidrata pods efêmeros `--once` frios. |

### Runners Externos e `WALLY_ARTIFACT_S3_PUBLIC_ENDPOINT`

A assinatura AWS SigV4 vincula criptograficamente o cabeçalho HTTP `Host` (`X-Amz-SignedHeaders=host`). Quando os controladores acessam o MinIO/S3 por DNS interno (`WALLY_ARTIFACT_S3_ENDPOINT=http://minio.wally-system.svc:9000`) e runners externos conectam-se por uma URL pública ou de borda (`https://s3-ci.corp.exemplo.com`), defina ambas nos controladores:

```dotenv
WALLY_ARTIFACT_S3_ENDPOINT=http://minio.wally-system.svc:9000
WALLY_ARTIFACT_S3_PUBLIC_ENDPOINT=https://s3-ci.corp.exemplo.com
```

Os controladores continuam executando `HEAD`, sidecars `.sha256` e compactação `.log.gz` pela rede interna (`WALLY_ARTIFACT_S3_ENDPOINT`), enquanto `WallyWest.ArtifactS3.presign_url/3` assina as URLs pré-assinadas com o `Host` de `WALLY_ARTIFACT_S3_PUBLIC_ENDPOINT`.

---

## 5. Implantação Kubernetes (`PodSecurity: restricted`) e Runners Efêmeros KEDA `ScaledJob`

O repositório separa dois diretórios de manifestos Kubernetes que não devem ser misturados:

- **`k8s/00..05-*.yaml` (Modos 1 e 2 — `WALLY_STORAGE_DRIVER=dets`)**: sobe `wally-controller` como `StatefulSet` de réplica única (`replicas: 1`) sobre `PersistentVolumeClaim` `ReadWriteOnce`.
- **`k8s/cluster-ha/*.yaml` (Modo 3 — `WALLY_STORAGE_DRIVER=postgres`)**: sobe `wally-pgbouncer` (`replicas: 2`), `wally-controller` stateless (`Deployment`, `replicas: 3`, **zero PVCs**), `PodDisruptionBudget` (`minAvailable: 2`) e `ScaledJob` do KEDA (`0..100` pods efêmeros `WALLY_RUNNER_ONCE=true`), todos compatíveis com `pod-security.kubernetes.io/enforce: restricted`.

### Passo 1: Criar o namespace `wally-system` e os 3 Secrets segregados

```bash
kubectl apply -f k8s/cluster-ha/namespace.yaml

PG_USER="wally"
PG_PASS="$(openssl rand -hex 32)"
PG_PRIMARY_HOST="pg-ha-primario.db.interno"
BOOTSTRAP_TOKEN="$(openssl rand -hex 32)"

# 1. Secret do PgBouncer (apenas credenciais de banco)
kubectl -n wally-system create secret generic wally-pgbouncer-secrets \
  --from-literal=POSTGRES_USER="${PG_USER}" \
  --from-literal=POSTGRES_PASSWORD="${PG_PASS}"

# 2. Secret dos Controladores (NUNCA montado nos pods de Runner)
kubectl -n wally-system create secret generic wally-controller-secrets \
  --from-literal=WALLY_DATABASE_URL="postgres://${PG_USER}:${PG_PASS}@wally-pgbouncer.wally-system.svc.cluster.local:6432/wally_west" \
  --from-literal=WALLY_DATABASE_DIRECT_URL="postgres://${PG_USER}:${PG_PASS}@${PG_PRIMARY_HOST}:5432/wally_west?sslmode=require" \
  --from-literal=WALLY_MASTER_KEY="$(openssl rand -hex 32)" \
  --from-literal=WALLY_ADMIN_TOKEN="$(openssl rand -hex 32)" \
  --from-literal=WALLY_RUNNER_BOOTSTRAP_TOKEN="${BOOTSTRAP_TOKEN}" \
  --from-literal=WALLY_METRICS_TOKEN="$(openssl rand -hex 32)" \
  --from-literal=WALLY_ARTIFACT_S3_ACCESS_KEY="<s3-access-key>" \
  --from-literal=WALLY_ARTIFACT_S3_SECRET_KEY="<s3-secret-key>"

# 3. Secret dos Runners (APENAS o token de bootstrap — zero chaves Master/Admin/DB/S3)
kubectl -n wally-system create secret generic wally-runner-bootstrap \
  --from-literal=WALLY_RUNNER_BOOTSTRAP_TOKEN="${BOOTSTRAP_TOKEN}"
```

### Passo 2: Aplicar PgBouncer e os 3 Controladores Stateless

Ajuste o `host=` no ConfigMap `wally-pgbouncer-config` em `k8s/cluster-ha/pgbouncer.yaml` para apontar ao seu PostgreSQL 16 gerenciado (RDS, CloudSQL, Azure Flexible Server ou CloudNativePG) e as variáveis `WALLY_ARTIFACT_S3_ENDPOINT` / `BUCKET` em `k8s/cluster-ha/controller-deployment.yaml`, aplicando em seguida:

```bash
kubectl apply -f k8s/cluster-ha/pgbouncer.yaml
kubectl -n wally-system rollout status deploy/wally-pgbouncer --timeout=90s

kubectl apply -f k8s/cluster-ha/controller-deployment.yaml
kubectl apply -f k8s/cluster-ha/controller-pdb-service.yaml
kubectl -n wally-system rollout status deploy/wally-controller --timeout=120s
```

### Passo 3: Aplicar os Runners Efêmeros KEDA (`scale-to-zero`)

Requer [KEDA](https://keda.sh) `v2.14+` instalado no cluster e Prometheus coletando `wally-controller:8390/metrics`:

```bash
kubectl apply -f k8s/cluster-ha/keda-runner-scaledjob.yaml
kubectl -n wally-system get scaledjob wally-runner-scaledjob
```

Como opera o ciclo de vida efêmero orientado pela fila:

1. **Métricas e Endpoint de Demanda**: os controladores exportam `wally_storage_driver_info{driver="postgres"} 1` e o gauge de fila por afinidade `wally_queue_jobs_queued{runs_on="<tags_ordenadas_ou_any>"} <contagem>` em `/metrics`. Scalers HTTP externos também podem consultar `GET /api/v1/runners/autoscaler/demand` (autenticado via `WALLY_METRICS_TOKEN`, `WALLY_RUNNER_BOOTSTRAP_TOKEN` ou token IAM com `:read`):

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

2. **Burst `0 -> 100` e Saída Limpa**: quando `sum(wally_queue_jobs_queued{runs_on=~"any|.*k8s.*"}) >= 1`, o KEDA cria um `Job` Kubernetes isolado por step aguardando execução (`minReplicaCount: 0`, `maxReplicaCount: 100`, `backoffLimit: 0`, `restartPolicy: Never`).
3. **Isolamento de Uso Único (`WALLY_RUNNER_ONCE=true`)**: cada pod registra-se com `WALLY_RUNNER_BOOTSTRAP_TOKEN`, reivindica **no máximo 1 job** (`WALLY_SCHEDULER_SLOTS=1`), restaura o cache L2 e envia artefatos diretamente ao S3 via URLs pré-assinadas, reporta `/finish`, invoca `POST /api/v1/runners/deregister`, apaga `runner.ready` e encerra o processo com código `0` (`ttlSecondsAfterFinished: 120` limpa os pods concluídos). Caso outro runner já tenha drenado a fila, o pod encerra com código `0` após `WALLY_RUNNER_IDLE_TIMEOUT_MS` (padrão `30000` ms), zerando o consumo de CPU/RAM ocioso.

---

## 6. Checklist de Verificação e Troubleshooting SRE

Execute estas três verificações após cada cutover em produção:

```bash
# 1. Confirmar que as réplicas do controlador reportam cluster_mode=true e postgres_ok=true
kubectl -n wally-system exec deploy/wally-controller -- \
  curl -fsS http://127.0.0.1:8390/ready

# 2. Conferir os leases ativos de líder único do Dispatcher e ScmPoller no PostgreSQL 16
psql "postgres://${PG_USER}:${PG_PASS}@${PG_PRIMARY_HOST}:5432/wally_west" \
  -c "SELECT lease_name, holder_id, fencing_epoch, expires_at_ms FROM wally_scheduler_leases;"

# 3. Validar exposição de driver=postgres e demanda por runs_on no /metrics
curl -fsS -H "Authorization: Bearer ${WALLY_METRICS_TOKEN}" \
  http://127.0.0.1:8390/metrics | grep -E "^wally_(storage_driver_info|queue_jobs_queued)"
```

### Falhas Comuns e Correções Determinísticas

| Sintoma | Causa Raiz | Correção |
| :--- | :--- | :--- |
| `Postgrex.Error ERROR 42P05 (duplicate_prepared_statement): prepared statement "postgrex_..." already exists` | `WALLY_DATABASE_PREPARE=named` foi forçado com `WALLY_DATABASE_URL` passando pelo PgBouncer em `pool_mode = transaction`. | Defina `WALLY_DATABASE_PREPARE=unnamed` (padrão nativo) em todos os controladores e mantenha `ignore_startup_parameters = extra_float_digits,options,search_path` no `pgbouncer.ini`. |
| Logs SSE ao vivo ou atualizações de Cofre/UI/Plugins demoram `> 1 s` ou aparecem só em 1 pod | `WALLY_DATABASE_DIRECT_URL` não foi definida e `WALLY_DATABASE_URL` aponta para pool `transaction` do PgBouncer, que descarta `LISTEN wally_events` de sessão. | Aponte `WALLY_DATABASE_DIRECT_URL` diretamente para a porta `:5432` do PostgreSQL primário (ou para o alias `wally_west_session` com `pool_mode = session` do `pgbouncer.ini`). |
| Runners falham upload de artefato/cache com S3 `403 SignatureDoesNotMatch` ou erro de conexão em `minio:9000` | Os controladores assinaram o hostname interno (`WALLY_ARTIFACT_S3_ENDPOINT`), que os runners externos não resolvem ou acessam sob outro cabeçalho `Host`. | Configure `WALLY_ARTIFACT_S3_PUBLIC_ENDPOINT` nos controladores com a URL HTTPS exata alcançável pelos runners. |
| Runners recebem erro S3 `403 RequestTimeTooSkewed` ou URL pré-assinada expirada | Desvio de relógio entre Controlador, Runner ou S3/MinIO ultrapassa a janela de `300 s` (`5 min`) da assinatura SigV4. | Ative sincronização NTP (`chronyd` ou `systemd-timesyncd`) em todos os nós mantendo desvio `< 1 s`. |
| Necessidade de rollback rápido (`postgres -> dets`) durante a janela de cutover | Indisponibilidade externa de rede/banco logo após a virada, antes de rotacionar segredos novos. | Reduza `wally-controller` stateless para `0` réplicas, suba um controlador único (`replicas: 1`) com `WALLY_STORAGE_DRIVER=dets` montado no volume `/app/tmp` original preservado (ou restaurado de `pre-cluster-cutover.tgz`) e aponte o Ingress de volta. |
