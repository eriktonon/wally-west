---
title: "Step Templates with uses name@version"
slug: "templates-de-step-uses"
sidebar_position: 8
category: "guia-de-steps-e-dag"
order: 8
version: "0.9.0"
---

# Step Templates with uses name@version

The template lives in Wally West, not in the application repository. `POST /api/v1/templates` writes `{name, version, steps}` to `templates.json` in the data directory, outside the pipelines DETS. `name` matches `^[a-z][a-z0-9-]{0,63}$` and `version` is an integer `>= 1`. A published version is immutable: a new POST of the same version responds `409`.

`GET /api/v1/templates` lists names and versions. `GET /api/v1/templates/:name/:version` returns the body.

A pipeline step can declare `uses: "node-ci@1"` and omit `commands` (`key` and `name` remain required on the invoking step). A step without `uses` stays the same and requires a command, except for a gate. An unknown `uses` responds `422` when the pipeline is saved. At trigger time the step is expanded with the steps of the pinned version. A pipeline that points at `@1` does not change when `@2` is published.

`with` substitutes `${{ with.script }}` only in `commands`. A placeholder without a value rejects both save and trigger, without creating a half-started run. Expansion rejects cycles and the ceiling of 64 steps. Publishing a template generates an audit event without secrets. Studio shows `uses` on the step card.

> [!TIP]
> For new reusable building blocks, prefer **Typed Step Actions** (`POST /api/v1/plugins` plus the 6 built-in `v0.7.0` Step Actions), which validate input types, `choices`, and regex patterns in `with` and inject values exclusively as `$WALLY_INPUT_*` environment variables with zero `${{` shell string interpolation. See [Pipeline Marketplace and Typed Step Actions (`13-marketplace-e-step-actions.md`)](#/docs/marketplace-e-step-actions).

## Publish and Use via the REST API

```bash
## 1. Publish the immutable version node-ci@1 in the local catalog
curl -fsS -X POST http://127.0.0.1:8390/api/v1/templates \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "node-ci",
    "version": 1,
    "steps": [
      {
        "key": "run",
        "name": "Run Standardized Script",
        "commands": ["node --version", "${{ with.script }}"]
      }
    ]
  }'

## 2. Create a pipeline invoking uses: "node-ci@1" (key and name remain required)
curl -fsS -X POST http://127.0.0.1:8390/api/v1/pipelines \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "templated-service",
    "steps": [
      {
        "key": "standard-ci",
        "name": "Validate with Node Template",
        "uses": "node-ci@1",
        "with": {
          "script": "npm --version && echo template_ok"
        }
      }
    ]
  }'
```
