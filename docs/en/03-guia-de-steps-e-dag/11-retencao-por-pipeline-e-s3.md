---
title: "Per-pipeline retention, SHA-256 and optional S3"
slug: "retencao-por-pipeline-e-s3"
sidebar_position: 11
category: "guia-de-steps-e-dag"
order: 11
version: "0.9.0"
---

# Per-pipeline retention, SHA-256 and optional S3

A pipeline without `keep_runs` and without `keep_days` stays on the global retention (`WALLY_RETENTION_RUNS`, default 200, and `WALLY_RETENTION_DAYS`).

```json
{"keep_runs": 20, "keep_days": 14}
```

`keep_runs` is an integer from 1 to 200. `keep_days` is an integer from 1 to 365. Outside that range the API returns `422`. Pipeline pruning uses the smallest limit the pipeline declares. A run from another pipeline that still fits that pipeline's rule is kept. A `queued`, `running` or `waiting_approval` run is not pruned. A pruned artifact is removed from disk together with the run.

When archiving, the engine writes the SHA-256 to a `.sha256` sidecar. `GET /api/v1/jobs/:id/artifacts` lists the hash, and the download at `GET /api/v1/jobs/:id/artifacts/:filename` returns `X-Wally-Sha256` with the binary body verified through `File.lstat`.

The S3/MinIO backend (for example `https://s3.corp.example`) is optional and is interpolated natively in the official `docker-compose.yml` directly from `.env` (`WALLY_ARTIFACT_S3_ENDPOINT`, `WALLY_ARTIFACT_S3_BUCKET`, `WALLY_ARTIFACT_S3_ACCESS_KEY`, `WALLY_ARTIFACT_S3_SECRET_KEY`, and `WALLY_ARTIFACT_S3_REGION`). When enabled, `GET /health` and `GET /ready` report `"s3_enabled": true`. Without those variables set, artifacts stay on local disk and no external connection is opened. Endpoints that point at cloud metadata/IMDS services (`169.254.169.254`, `100.100.100.200`, `fd00:ec2::254`, `metadata.google.internal` and mapped IPv6 equivalents) are rejected during URL validation and keep the S3 client disabled.

With S3 enabled, the upload publishes `<key>` and the sidecar `<key>.sha256`. When the local file is no longer on disk, the download fetches both from the bucket, always checks the payload SHA-256 against `<key>.sha256` before writing atomically to disk (`0600` + `rename`) and returns `502 CORRUPT_ARTIFACT` if the sidecar is missing or the hash differs. On retention pruning or run deletion, `ArtifactS3.delete_run/1` walks every `ListObjectsV2` page through `NextContinuationToken` to remove prefixes with more than 1,000 objects. S3 credentials never enter the log.
