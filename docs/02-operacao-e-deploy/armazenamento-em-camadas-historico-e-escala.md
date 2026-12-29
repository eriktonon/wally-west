---
title: "Armazenamento em Camadas, Histórico Frio e Consultor de Escala"
slug: "armazenamento-em-camadas-historico-e-escala"
sidebar_position: 4
category: "operacao-e-deploy"
order: 4
version: "0.9.0"
---

# Armazenamento em Camadas, Histórico Frio e Consultor de Escala

O Wally West opera de fábrica no modo **Inline Padrão**: o texto de cada `job.log` fica gravado diretamente dentro da tabela `wally-west.dets`. Esse desenho mantém a operação simples e rápida para dezenas de pipelines e centenas de execuções, sem exigir nenhum banco externo.

Quando a instância cresce para centenas de deploys acumulados ou milhares de pipelines ativas, manter logs brutos dentro de uma tabela `DETS` única aproxima o arquivo do limite estrutural de `2 GB` do Erlang/OTP. Para resolver essa barreira sem introduzir PostgreSQL ou dependências externas, o Wally West inclui o módulo opcional **Armazenamento em Camadas & Histórico Frio (Zero-SQL)**.

## Como o Armazenamento em Camadas Escala Sem Banco SQL

Enquanto um job está `running`, os deltas de saída continuam em memória `ETS` com transmissão SSE em tempo real. A diferença ocorre no instante em que o job atinge um estado terminal (`succeeded`, `failed` ou `cancelled`):

1. `WallyWest.LogStore` comprime a saída final com GZIP e grava atomicamente em `<dir_do_dets>/logs/<trigger_id>/<job_id>.log.gz` (permissão `0600` sob diretório `0700` validado com `File.lstat`, replicando em `logs/<trigger_id>/<job_id>.log.gz` no S3/MinIO quando configurado).
2. No registro de `wally-west.dets`, o campo `log` passa para `nil` e permanecem apenas os metadados de integridade (`log_offloaded: true`, `log_bytes`, `log_lines` e `log_sha256`). Quando a console ou um cliente HTTP chama `GET /api/v1/jobs/:id` ou `GET /api/v1/jobs/:id/log`, o motor hidrata o texto sob demanda a partir do `.log.gz` local (com fallback transparente para o S3).
3. Cada job persistido cai de dezenas de kilobytes para cerca de `500 bytes` no `DETS`. Mesmo em um catálogo corporativo com `5.000` pipelines retendo `20` runs de `5` steps cada (`500.000` jobs retidos), `wally-west.dets` ocupa aproximadamente `250 MB`, permanecendo cerca de `8x` abaixo do teto de `2 GB`.
4. A fila passa a usar o índice secundário `:wally_pipeline_runs_ets` e aplica retenção justa por pipeline (`WALLY_DEFAULT_PIPELINE_KEEP_RUNS=20`), impedindo que uma esteira ruidosa apague o histórico recente de pipelines menos frequentes.
5. Antes de podar runs antigas do `DETS`, `WallyWest.ColdArchive` sela o resumo consolidado da execução em `archive/runs/YYYY-MM.jsonl.gz` (particionando automaticamente em `-p0002.jsonl.gz` acima de `8 MiB` descomprimidos) e preserva todas as rotações anteriores da auditoria em `archive/audit/audit-<timestamp>-<sha256_12>.jsonl.gz`, sem sobrescrever trilhas passadas.

```mermaid
flowchart LR
    Job["Job Terminal (succeeded / failed / cancelled)"] --> LogStore["WallyWest.LogStore (logs/<run>/<job>.log.gz 0600)"]
    Job --> Dets["wally-west.dets (~500 B por job + índice :wally_pipeline_runs_ets)"]
    Dets -->|"Poda justa (keep_runs=20)"| ColdRuns["ColdArchive (archive/runs/YYYY-MM.jsonl.gz)"]
    Audit["Rotação audit.jsonl (10 MiB)"] --> ColdAudit["ColdArchive (archive/audit/audit-*.jsonl.gz)"]
    LogStore -->|"Réplica opcional"| S3["Bucket S3 / MinIO (SigV4)"]
    ColdRuns -->|"Réplica opcional"| S3
    ColdAudit -->|"Réplica opcional"| S3
```

## Quando Ativar (A partir de X Deploys): Consultor de Escala

Você não precisa monitorar manualmente o tamanho do arquivo `DETS`. O **Consultor de Escala (Threshold Advisor)** avalia continuamente três indicadores objetivos e sinaliza a recomendação na estação `#/integracoes`, em `GET /api/v1/system/storage` (`recommendation.should_enable`) e na métrica Prometheus `wally_tiered_storage_recommended`:

| Gatilho do Consultor | Variável de Limiar | Valor Padrão | Quando Dispara |
| :--- | :--- | :--- | :--- |
| Volume de deploys | `WALLY_TIERED_RECOMMEND_RUNS` | `500` runs | Contador monotônico `total_runs_dispatched` atinge `500+` execuções. |
| Catálogo de esteiras | `WALLY_TIERED_RECOMMEND_PIPELINES` | `100` pipelines | Total de pipelines cadastradas na instância chega a `100+`. |
| Pressão no DETS | `WALLY_TIERED_RECOMMEND_DETS_MB` | `256` MiB | Arquivo `wally-west.dets` alcança `256 MiB` (`12,5%` do teto de `2048 MiB`). |

Enquanto a instância estiver abaixo dos três limiares, o modo `Inline` continua ativo sem criar subpastas extras. Ao cruzar qualquer um dos gatilhos, o painel exibe o aviso preventivo para migração com um clique:

![Consultor de Escala recomendando ativar o Armazenamento em Camadas](/docs/img/tiered-storage-advisor-recomendacao.png "Painel Armazenamento em Camadas em #/integracoes exibindo o alerta do Consultor de Escala no modo Inline Padrão")

## Receita 1: Ativar em Runtime pela Console ou API (`PUT /api/v1/system/storage`)

Em servidores que já estão rodando em modo `Inline`, ative o armazenamento em camadas pela estação `#/integracoes` (botão **Ativar Armazenamento em Camadas**) ou via `curl` sem reiniciar a VM BEAM. Enviar `"compact_existing": true` converte imediatamente os logs de todos os jobs finalizados anteriores para `.log.gz`:

```bash
## 1. Inspecionar ocupação atual do DETS, contadores de logs e recomendação do Consultor de Escala
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/system/storage | \
  jq '{storage_mode, dets_size_bytes, dets_usage_pct, inline_log_jobs_count, recommendation}'

## 2. Ativar Armazenamento em Camadas + Histórico Frio e compactar retroativamente logs antigos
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

Se novos logs inline existirem após uma importação de backup `DETS`, você pode disparar a compactação avulsa a qualquer momento:

```bash
curl -fsS -X POST http://127.0.0.1:8390/api/v1/system/storage/compact \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" | \
  jq '{compacted_jobs, freed_bytes}'
```

## Receita 2: Consultar Execuções Antigas no Histórico Frio (`GET /api/v1/runs/archive`)

Runs que ultrapassam a janela quente (`keep_runs` da pipeline ou `WALLY_DEFAULT_PIPELINE_KEEP_RUNS`) saem da memória `ETS`/`DETS`, mas permanecem pesquisáveis na gaveta **Últimas Execuções no Histórico Frio (`.jsonl.gz`)** em `#/integracoes` e no endpoint `GET /api/v1/runs/archive` (respeitando integralmente a política `acl.read` de cada pipeline):

![Armazenamento em Camadas ativo com gaveta de Histórico Frio aberta](/docs/img/tiered-storage-ativo-historico-frio.png "Painel exibindo Tiered Ativo com logs externalizados em .log.gz e tabela de execuções preservadas no Histórico Frio .jsonl.gz")

```bash
## Listar as últimas 20 execuções arquivadas (global ou filtrando por pipeline_id)
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/runs/archive?limit=20" | \
  jq '.data[] | {run_id, pipeline_name, status, revision, duration_ms, archived_at}'

## Filtrar o histórico frio de uma pipeline específica (até limit=200)
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/runs/archive?pipeline_id=${PIPELINE_ID}&limit=50"
```

## Receita 3: Travar por Ambiente em Produção e Kubernetes (`PVC` + `S3`)

Em implantações GitOps ou clusters Kubernetes onde a política de retenção não deve ser desfeita pela interface web, fixe o modo `tiered` por variáveis de ambiente e ative `WALLY_TIERED_STORAGE_LOCKED=true` (qualquer tentativa de `PUT /api/v1/system/storage` responderá `409 STORAGE_MODE_LOCKED_BY_ENV`):

```dotenv
WALLY_TIERED_STORAGE_ENABLED=true
WALLY_TIERED_STORAGE_LOCKED=true
WALLY_DEFAULT_PIPELINE_KEEP_RUNS=20
WALLY_TIERED_RECOMMEND_RUNS=500
WALLY_TIERED_RECOMMEND_PIPELINES=100
WALLY_TIERED_RECOMMEND_DETS_MB=256

# Opcional: réplica automática de artefatos, logs/*.log.gz e archive/*.jsonl.gz para S3/MinIO
WALLY_ARTIFACT_S3_ENDPOINT=https://s3.exemplo.interno
WALLY_ARTIFACT_S3_BUCKET=wally-artifacts
WALLY_ARTIFACT_S3_REGION=us-east-1
WALLY_ARTIFACT_S3_ACCESS_KEY=wally-artifacts-rw
WALLY_ARTIFACT_S3_SECRET_KEY=<chave-secreta-s3>
```

> [!IMPORTANT]
> No Kubernetes, o controlador continua operando como `StatefulSet` com `replicas: 1` e volume `ReadWriteOnce` em `/app/tmp`. Com `WALLY_TIERED_STORAGE_ENABLED=true` somado às variáveis `WALLY_ARTIFACT_S3_*`, tanto `logs/<run>/<job>.log.gz` quanto `archive/runs/*.jsonl.gz` e `archive/audit/*.jsonl.gz` são replicados automaticamente via SigV4 para o object storage, mantendo o PVC local enxuto e garantindo durabilidade externa para auditoria de longo prazo.
