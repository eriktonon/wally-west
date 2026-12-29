---
title: "Per-pipeline ACL"
slug: "acl-por-pipeline"
sidebar_position: 12
category: "guia-de-steps-e-dag"
order: 12
version: "0.9.0"
---

# Per-pipeline ACL

A pipeline without `acl` stays visible and operable by the global Salus IAM roles (`wally:admin`, `iam:admin`, `wally:pipelines:write`, `wally:operator`, `wally:runs:trigger`, `wally:runs:approve`, `wally:viewer`). Salus IAM sessions with an empty role list (`roles == []`) operate fail-closed: without at least one `wally:*` or `iam:*` role, the session gets neither read access nor write, vault or operate permissions.

```json
{"acl": {"read": ["wally:pipeline:web-portal:read"], "operate": ["wally:pipeline:web-portal:operate"]}}
```

`acl` is optional. `read` and `operate` are role lists with at most 16 items each (`422 INVALID_ACL` outside the contract). An explicit empty list (`"read": []` or `"operate": []`) also closes access for non-administrators.

With `acl.read`, listing and opening the pipeline (and its runs, jobs, logs, artifacts and SSE events) requires `wally:admin`, `iam:admin` or a role present in `acl.read` or `acl.operate`. Without read permission, the pipeline is omitted from `GET /api/v1/pipelines` and `GET /api/v1/pipelines/:id` returns `404 NOT_FOUND` instead of `403`, which avoids resource enumeration.

With `acl.operate`, besides triggering, cancelling, retrying and deciding gates, mutations of the pipeline itself (`PUT /api/v1/pipelines/:id`, `DELETE /api/v1/pipelines/:id` and `POST /api/v1/pipelines/:id/bind`) require both `:pipelines_write` and `operate` permission on the target pipeline (`404` without read, `403 FORBIDDEN` with read but without `operate`). Setting `acl` on create (`POST /api/v1/pipelines`) or changing the `acl` value on `PUT` is restricted to administrators (`wally:admin`, `iam:admin`, `WALLY_ADMIN_TOKEN` or `local_network` mode); non-admin authors who try to set or change `acl` receive `403 FORBIDDEN`. Omitting `acl` on `PUT` keeps the existing ACL.

`wally:admin` and `iam:admin` still see and operate every pipeline. A signed webhook for a pipeline with an ACL still starts normally, because authentication uses the SCM connector HMAC/token secret.

Pipeline, bind, template, secret, integration and notification changes are written to `audit.jsonl` (`0600`) with automatic rotation to `audit.jsonl.1` at `10 MiB`. `GET /api/v1/audit` filters events by the caller context: `pipeline` events appear only for callers with `can_read?` on that pipeline (or `:pipelines_write` for pipelines that were already removed), while `secret`, `integration` and `notification` events require `:vault_manage`.
