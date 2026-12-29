---
title: "Pipeline as Code with .wally.json, the GitLab Catalog and a Webhook"
slug: "pipeline-as-code-catalogo-webhook"
sidebar_position: 7
category: "guia-de-steps-e-dag"
order: 7
version: "0.9.0"
---

# Pipeline as Code with `.wally.json`, the GitLab Catalog and a Webhook

The `.wally.json` file (at the repository root or at custom monorepo paths such as `apps/api/.wally.json` or `.wally/api.json`) describes the pipeline with the same contract as `/api/v1/pipelines`: `name`, `steps`, `env`, `branches`, `on`, and optional `every_seconds` or `schedule`. The engine natively parses **raw JSONC** (`//` and `/* */` comments plus trailing commas, even under `Content-Type: application/json`), rejects unknown fields with `422 UNKNOWN_PIPELINE_FIELD` / `422 UNKNOWN_STEP_FIELD` (while allowing `x_*` extension keys), and serves the official Draft 2020-12 JSON Schema at `GET /schema/wally.schema.json` for VS Code autocomplete.

This guide covers JSONC/`$schema`, Multi-Forge GitOps (`origin=git` on **GitLab and GitHub** with on-demand `/api/v1/pipelines/:id/sync` and outbound `WallyWest.ScmPoller` auto-sync behind LAN/NAT), monorepo binds (`file_path` + `on.paths`), auto-routed group/organization webhooks, and the end-to-end production flow for `acme/billing-service`.

## What Goes into `.wally.json`

Each step needs `key` (`^[a-z0-9][a-z0-9_-]{0,63}$`), `name` and, except for a gate or `uses`, at least one command. Useful fields:

| Field | Role |
| :--- | :--- |
| `$schema` | Draft 2020-12 JSON Schema URL (`"http://127.0.0.1:8390/schema/wally.schema.json"`) for VS Code validation and autocomplete (ignored by `definition_hash`). |
| `env` | `{"KEY": "value"}` map at the pipeline root or on individual steps (`pipeline.env < step.env < trigger.env / parameters < vault secrets`). |
| `needs` | DAG dependencies. Steps without `needs` form the root stage. |
| `image` | OCI tag. On isolated Linux environments use rootless Podman or Compose `--profile oci-dind`. Without `image`, the command runs as `wally-step`. |
| `source` | SCM checkout (`provider`, `repo`, `revision`) before the commands. On multi-repo pipelines, webhooks overwrite `revision` only on steps matching the event's `(provider, repo)`. |
| `paths` | Regular artifacts exported to `$WALLY_ARTIFACTS/<step_key>/`. |
| `approval` | Manual gate. With `true`, `commands` stays empty and the job is born in `waiting_approval`. The object `{roles, forbid_trigger_author, timeout_minutes}` also implies a gate and restricts who can decide. |
| `timeout_seconds` | Between `10` and the effective ceiling (`3600` by default; `WALLY_MAX_STEP_TIMEOUT` can raise it up to `86400`). |
| `max_log_bytes` | Optional. Integer `>= 1024` and `<=` `WALLY_MAX_LOG_BYTES`. Absent: uses the global ceiling. |
| `branches` | Webhook filter. In the example: `["main"]`. Without `on`, it applies only to push. |
| `on` | Additive filter: `{"push":["main"],"merge_request":["*"],"tag":["v*"],"paths":["apps/api/**"]}`. `on.paths` triggers only when push commits touch at least one matching glob. `on.pipeline` chains downstream pipelines. |
| `schedule` | Five-field cron with timezone. Example: `{"cron":"0 2 * * 1-5","timezone":"America/Sao_Paulo"}`. Do not combine with `every_seconds`. |
| `keep_runs` | Integer 1..200. Absent: global retention. Pruning this pipeline does not delete a run of another pipeline that still fits its own rule. |
| `keep_days` | Integer 1..365. Absent: `WALLY_RETENTION_DAYS`. An active run is not pruned. |
| `acl` | Optional. `read` and `operate` with up to 16 roles. Without `acl`, global roles apply. Without a `read` role, the pipeline disappears and GET returns `404`. |

Two runtime semantics simplify script authoring in `v0.9.0`:

1. **Unified POSIX `/bin/sh -e` session (`exec` and `oci`)**: all items in a step's `commands` array execute inside a **single** `/bin/sh -e` session. Local variables, `export`, `cd`, and multi-line blocks (`if`/`for`) persist seamlessly across array items while preserving `[cmd i/N] $` log headers and exact failing command indices.
2. In OCI mode the default remains `--network=none`. `network: "egress"` (only with `image`) attaches the container to an OCI `--internal` network and allows only authenticated HTTP `CONNECT` tunnels to destinations in `WALLY_EGRESS_ALLOWLIST` on port `:443` (or an explicit `host:port`, with TLS SNI verification); without that, `go test` and `cargo test` succeed only if the dependencies are already in the repository (`vendor/`). The `wally-step` user has `HOME=/nonexistent`; `npm ci` needs `HOME` and `NPM_CONFIG_CACHE` inside the workspace.

Each step gets its own directory. The `web/dist` produced in `test-web` does not appear in `build-web`. The producer declares `paths`; the consumer reads `$WALLY_ARTIFACTS/test-web/billing-web.tar.gz`.

## Create the Pipeline from the GitLab or GitHub Catalog & Operate Monorepos

With either the **GitLab** or **GitHub** connector in `configured` (catalog endpoints `GET /api/v1/integrations/gitlab/projects` + `/gitlab/blob` and `GET /api/v1/integrations/github/repos` + `/github/file`):

1. Open `#/pipelines/new`.
2. In **`Git binding (optional)`**, select `GitLab` or `GitHub` to expand the binding fields, then click **`Catalog`** next to **Bound repository (`owner/repo`)**.
3. Pick the repository from the catalog. Studio displays the `.wally.json` badge when the manifest exists on the default branch (if the repository has no manifest yet, open **`File .wally.json ▾`** -> **`Download .wally.json`** or **`Copy JSON`**, commit/push normally via Git while keeping the SCM token strictly `Contents: Read-only` / `read_repository`, and sync).
4. Review **Manifest path (`file_path`)**, **Governance origin (`origin`)**, and the `Loaded from <provider>:<org>/<project>` status alongside the synchronized JSON/JSONC.
5. Click **Create pipeline**.

Selecting the repository does not start a run and does not approve a gate. You can start in `origin=studio` or switch to `origin=git` on both GitLab and GitHub via **Governance origin (`origin`)** (**Enable GitOps (`origin=git`)**) or `POST /api/v1/pipelines/:id/bind`. On `origin=git` pipelines, the Studio banner also provides **`Sync from Git`** (`POST /api/v1/pipelines/:id/sync`) to pull and apply the remote `.wally.json` on demand without requiring an artificial commit (`PIPELINE_FILE_MISSING`, `PIPELINE_FILE_INVALID`, or `PIPELINE_FILE_TOO_LARGE` on remote manifest errors), while `WallyWest.ScmPoller` (`WALLY_SCM_POLL_SECONDS=25`) automatically polls new commits with conditional `If-None-Match` (`ETag`/`304`) even behind private LAN/NAT:

```bash
# Monorepo GitOps bind (multiple pipelines on the same repo using distinct file_path values without 409 BIND_CONFLICT)
curl -fsS -X POST "http://127.0.0.1:8390/api/v1/pipelines/${PIPE_API_ID}/bind" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "origin": "git",
    "provider": "github",
    "repo": "acme/monorepo",
    "file_path": "apps/api/.wally.json"
  }'
```

Bind uniqueness is keyed on `(provider, repo, file_path)` (accepted paths: `.wally.json`, `<subdir>/.wally.json`, or `.wally/<name>.json`; arbitrary paths return `422 INVALID_PATH`). With `origin=git`, the webhook fetches the file at the event SHA while enforcing three security locks against takeover from an unmerged branch:

1. **Fork blocking (`FORK_MR_BLOCKED`)**: Merge Requests and Pull Requests from external forks (`source_project_id != target_project_id` on GitLab or `head.repo != base.repo` on GitHub) are ignored by default with HTTP `202` and `reason: "FORK_MR_BLOCKED"`, without creating a run.
2. **Branch secrets withheld on `merge_request`**: runs triggered by `merge_request` never receive secrets that declare a non-empty `branches` scope (even when the MR target is `main`) and do not write lockfile cache entries, preventing exfiltration or poisoning before human review.
3. **Live definition mutation restricted to the default branch**: a `.wally.json` read via `origin=git` updates the persisted pipeline definition and its cron schedule (`schedule` / `every_seconds`) only when the event is a direct `push` on the repository `default_branch`. `merge_request`, `tag` or `push` events on other branches must first pass the `on`/`branches` filter of the trusted policy already stored on the node and execute only as an ephemeral snapshot (`snapshot_steps`), without changing cron, ACL, retention or `on.pipeline` of the live pipeline.

In the example service the created pipeline was `billing-service-ci`, 11 steps, bind `acme/billing-service`, filter `main`.

## Push Webhook (Targeted `?pipeline_id=` or Auto-Routed Group / Organization Hook)

`POST /api/v1/webhooks/:provider` supports two routing modes:

1. **Auto-routed without `?pipeline_id=` (`POST /api/v1/webhooks/gitlab` or `POST /api/v1/webhooks/github`)**: register **a single GitLab Group or GitHub Organization webhook covering 50+ repositories** (or multiple pipelines bound to one monorepo). Wally extracts `(provider, repo)` from the signed payload, matches all bound pipelines, evaluates `branches` / `on` / `on.paths`, and triggers only the affected pipelines (`matched_pipelines` and `triggered_count` in the `201` response; unbound repositories return `202` with `reason: "NO_MATCHING_PIPELINE"`).
2. **Targeted via `?pipeline_id=<id>`**: triggers only the specified pipeline, illustrated step-by-step in the screenshots below from the `acme/web-portal` project. The real URL uses the Wally host on the LAN; in the images the host appears as `<wally-host>`. The **Secret token** field is masked.

Do not use **Test** on this screen. On GitLab 17 the test fires a real Push Hook and can enqueue a run on Wally. To inspect past deliveries, open **Recent events**.

Wally compares the `X-Gitlab-Token` header with the GitLab connector `webhook_secret` and enqueues only if the branch is in `branches`. With `origin=studio`, the engine uses the DAG stored in DETS. After changing `.wally.json` in Git, update the pipeline in Studio (or `PUT /api/v1/pipelines/:id`) before the next push.

### 1. Open the Project in GitLab

Enter the project that will trigger the pipeline. In the example, `acme / web-portal`.

![web-portal project open in GitLab](/docs/img/gitlab-webhook-01-abrir-projeto.png "Step 1: open the project in GitLab")

### 2. Settings → Webhooks

In the left menu open **Settings → Webhooks**. In this version the item sits under **Settings**, next to **Integrations**.

![Settings Webhooks of the web-portal project](/docs/img/en-gitlab-webhook-02-settings-webhooks.png "Step 2: Settings → Webhooks")

### 3. Copy the `pipeline_id` in Wally

Before saving the URL, take the pipeline `id`.

On **Integrations** (`#/integracoes`), open the **GitLab** card, choose the pipeline in the selector and use **Copy URL**. The `pipeline_id` goes in the query string.

![GitLab connector with pipeline selector and webhook URL](/docs/img/en-wally-webhook-08-integracoes-pipeline-id.png "Step 3: copy the URL with pipeline_id in Integrations")

In Studio (`#/pipelines/<id>/edit`), expand the **`Triggers, Schedule & Webhooks`** drawer to copy either the auto-routed endpoint (**Copy auto URL**) or the direct pipeline endpoint (**Copy endpoint**).

![web-portal-ci pipeline Studio with Copy endpoint](/docs/img/en-wally-webhook-09-studio-copiar-endpoint.png "Step 3: pipeline_id in Studio, Copy endpoint button")

### 4. Hook URL

Paste the URL into the **URL** field:

```text
http://<wally-host>:8390/api/v1/webhooks/gitlab?pipeline_id=<id>
```

![Webhook URL field with masked host](/docs/img/en-gitlab-webhook-03-url-e-secret.png "Step 4: hook URL and masked secret token")

### 5. Secret token

In **Secret token**, paste the same `webhook_secret` stored on the Wally GitLab connector in **Integrations** (`#/integracoes`). GitLab sends that value in the `X-Gitlab-Token` header. Do not record the secret in a screenshot, log or ticket.

### 6. Trigger: Push events and `main` Filter

Check only **Push events**. If the UI has a branch filter, choose **Wildcard pattern** and enter `main`. Wally still applies the pipeline `branches` field.

![Push events checked and Wildcard pattern main](/docs/img/en-gitlab-webhook-04-push-events-main.png "Step 6: Push events and branch filter main")

### 7. SSL verification

On LAN HTTP, leave **Enable SSL verification** unchecked, as on the current hook. Behind a public TLS proxy, keep verification enabled.

![Enable SSL verification unchecked](/docs/img/gitlab-webhook-05-ssl-desmarcado.png "Step 7: SSL verification unchecked on LAN HTTP")

### 8. Add webhook and the Hook List

If the hook does not exist yet, click **Add webhook**. If it already exists, the list shows the URL, **Push events** and **SSL Verification: disabled**. Use **Edit** only to inspect. Do not click **Delete**.

![Hook registered in the Webhooks list](/docs/img/en-gitlab-webhook-06-hook-cadastrado.png "Step 8: hook already registered in the list")

### 9. Recent events, Without Test

Open the hook and scroll to **Recent events**. A successful delivery appears as **201** and **Push Hook**. This consults history. It does not fire a new event.

![Recent events with Push Hook and status 201](/docs/img/gitlab-webhook-07-recent-events.png "Step 9: Recent events without clicking Test")

The `.wally.json` push of `acme/billing-service` produced run `4626945d9c34badeafd15d3ffade86f6` with revision `1200a82`. Steps `validate`, `test-api`, `test-agent`, `test-web`, `build-api`, `build-agent`, `build-web` and `security` finished `succeeded`. The `approve-deploy` gate stayed `waiting_approval`.

## Practical Case: CI, Gate and Deploy on `srv-prod-01`

The DAG mirrors the `acme/billing-service` pipeline:

1. `validate`: `docker compose config`, SPEC, OpenAPI and profile (image `docker:27.4.1-cli`).
2. `test-api`, `test-agent`, `test-web` in parallel.
3. `build-api`, `build-agent`, `build-web`.
4. `security`: grep that blocks `exec.Command` / SSH in the API and a lab IP in the core.
5. `approve-deploy`: manual gate.
6. `deploy-prod`: prior backup on `srv-prod-01`, publication of the binary and the console, restart of `billing-api` and nginx. Secrets `BILLING_DEPLOY_KEY` and `BILLING_KNOWN_HOSTS` enter only this step.
7. `smoke-http`: `/healthz` of the API and the console.

GitLab CI for `acme/billing-service` can remain enabled in parallel during the migration. The two engines do not share a runner: GitLab CI validates the same SHA; Wally executes the DAG with a gate.

Deploy on `srv-prod-01` starts only after human approval of the gate. While the job is `waiting_approval`, current production should continue with `/healthz` at 200. Do not approve the gate through the automation API.

## Short Checklist

- `.wally.json` committed on the `main` branch.
- Pipeline created from the UI catalog, `origin=studio`.
- GitLab webhook with the new `pipeline_id`.
- CI green up to the gate.
- Gate intact (`approved_by` empty).
- API and console health on `srv-prod-01` at 200.
