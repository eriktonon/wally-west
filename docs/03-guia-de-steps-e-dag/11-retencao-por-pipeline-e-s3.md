---
title: "Retenção por pipeline, SHA-256 e S3 opcional"
slug: "retencao-por-pipeline-e-s3"
sidebar_position: 11
category: "guia-de-steps-e-dag"
order: 11
version: "0.9.0"
---

# Retenção por pipeline, SHA-256 e S3 opcional

Pipeline sem `keep_runs` e sem `keep_days` continua na retenção global (`WALLY_RETENTION_RUNS`, padrão 200, e `WALLY_RETENTION_DAYS`).

```json
{"keep_runs": 20, "keep_days": 14}
```

`keep_runs` é inteiro de 1 a 200. `keep_days` é inteiro de 1 a 365. Fora disso a API responde `422`. A poda da pipeline usa o menor limite que ela declarar. Run de outra pipeline que ainda cabe na regra dela permanece. Run `queued`, `running` ou `waiting_approval` não é podada. Artefato podado some do disco junto com o run.

Ao arquivar, o motor grava o SHA-256 em sidecar `.sha256`. `GET /api/v1/jobs/:id/artifacts` lista o hash, e o download em `GET /api/v1/jobs/:id/artifacts/:filename` devolve `X-Wally-Sha256` com o corpo binário verificado via `File.lstat`.

O backend S3/MinIO (ex.: `https://s3.corp.example`) é opcional e já vem interpolado nativamente no `docker-compose.yml` oficial a partir do `.env` (`WALLY_ARTIFACT_S3_ENDPOINT`, `WALLY_ARTIFACT_S3_BUCKET`, `WALLY_ARTIFACT_S3_ACCESS_KEY`, `WALLY_ARTIFACT_S3_SECRET_KEY` e `WALLY_ARTIFACT_S3_REGION`). Quando ativo, `GET /health` e `GET /ready` reportam `"s3_enabled": true`. Sem essas variáveis preenchidas, os artefatos ficam apenas no disco local e nenhuma conexão externa é aberta. Endpoints apontando para serviços de metadata cloud/IMDS (`169.254.169.254`, `100.100.100.200`, `fd00:ec2::254`, `metadata.google.internal` e equivalentes IPv6 mapeados) são rejeitados na validação da URL e mantêm o cliente S3 desativado.

Com S3 habilitado, o upload publica `<key>` e o sidecar `<key>.sha256`. Quando o arquivo local já não está no disco, o download busca ambos no bucket, confere obrigatoriamente o SHA-256 do payload contra `<key>.sha256` antes de gravar atomicamente em disco (`0600` + `rename`) e responde `502 CORRUPT_ARTIFACT` caso o sidecar falte ou o hash divirja. Na poda de retenção ou exclusão de run, `ArtifactS3.delete_run/1` percorre todas as páginas `ListObjectsV2` via `NextContinuationToken` para remover prefixos com mais de 1.000 objetos. Credenciais S3 nunca entram em log.
