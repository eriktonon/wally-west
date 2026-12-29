---
title: "Configuring the GitLab Connector (Cloud and Self-Hosted)"
slug: "conector-gitlab"
sidebar_position: 2
category: "integracoes-e-cofre"
order: 2
version: "0.9.0"
---

# Connect a GitLab repository to Wally West

This guide takes anyone from an empty pipeline to the first run triggered by a GitLab `push`, using only the web console. The button names below match the English interface (`?v=craft48`). To switch the console language, open **Manager** (`#/auth`), use the language selector in Appearance and search, or add `?lang=en` to the URL.

![GitLab connector settings and connection test](/docs/img/en-integracao-gitlab-teste.png "Write-only GitLab panel with git ls-remote connectivity check")

## What you need before you start

1. Wally West running, with the console open.
2. A project on GitLab.com or a self-hosted GitLab instance.
3. Maintainer permission, or the equivalent, to create an access token with `read_repository`.
4. **Trigger mode**:
   - **Outbound Auto-Sync (`WallyWest.ScmPoller`, `WALLY_SCM_POLL_SECONDS=25`)**: works out of the box behind a private LAN/NAT or `127.0.0.1` without opening inbound ports, polling bound branches via `If-None-Match` (`ETag`/`304`), safe boot baseline, and `{pipeline_id, sha}` deduplication.
   - **Inbound Webhooks (`POST /api/v1/webhooks/gitlab`)**: instant delivery for `push`, `merge_request`, and `tag` events whenever GitLab can reach Wally's HTTP/HTTPS address (requires the same `webhook_secret` saved on both sides).

## Step 1 — Create an access token with the minimum scope

1. In the GitLab project, open `Settings > Access Tokens`.
2. Create a token named `wally-west-reader`.
3. Role: `Reporter`, or `Developer` if the branch is protected.
4. Select only the **`read_repository`** scope.
5. Copy the token (`glpat-...`). GitLab will not show it again.

Wally uses this token strictly in read-only mode (`git ls-remote`, `git fetch --depth 1`, and remote `.wally.json` reads), with `Authorization: Basic base64(oauth2:<token>)`, and never runs `git push` on your behalf.

## Step 2 — Save the GitLab connector

The Studio enables **GitLab** in **`Git binding (optional)`** and **SCM connector** only after the connector is saved.

1. Click **Integrations**.
2. Click the **GitLab** card.
3. In **Base URL**, enter `https://gitlab.com` or the private instance origin, for example `https://gitlab.example.internal`.
4. In **Personal Access Token (Write-Only)**, paste the `glpat-...`.
5. In **Webhook Secret (Write-Only)**, paste a random secret (`openssl rand -hex 32`).
6. Click **Save connector**.

![GitLab connector filled in the console](/docs/img/en-gitlab-ui-02-connector.png "GitLab card with base URL, token and webhook secret")

## Step 3 — Test repository access

1. Enter the test repository, for example `group/project`.
2. Click **Test git ls-remote**.
3. Wait for the success badge.

![GitLab git ls-remote test](/docs/img/en-gitlab-ui-03-test.png "Successful git ls-remote badge on the GitLab card")

If the test fails:

| Symptom | What to check |
| :--- | :--- |
| Token rejected | The token has `read_repository` and the role can reach the project. |
| Repository not found | The path is `group/project`, without `.git`. |
| TLS failure | On self-hosted GitLab with an internal CA, that CA must be in the Wally host trust store. |
| Empty base URL | GitLab has no default URL. Enter `https://gitlab.com` or the instance origin. |

## Step 4 — Create the pipeline in the console

1. Click **New pipeline** (`#/pipelines/new`).
2. In **Pipeline name**, enter a stable name, for example `gitlab-demo`.
3. In **`Git binding (optional)`**, select **`GitLab`** to reveal the binding controls, enter `group/project` in **Bound repository (`owner/repo`)** (or click **`Catalog`** to pick the project and load `.wally.json`), check **Manifest path (`file_path`)**, and choose **Governance origin (`origin`)** (`origin=studio` or `origin=git`).
4. The collapsible **`Triggers, Schedule & Webhooks`** drawer shows summary pills (`Branch: main` and `Git auto-sync (25s)`) while collapsed; expand it if you want to customize **Branch filter (webhook / auto-sync)**, for example `main`.
5. Click the default step, enter one command per line in **Shell commands** (for example `git rev-parse --short HEAD`), and expand **`Advanced step options`** inside the Step Inspector to review:
   - **SCM connector (optional source):** `GitLab`
   - **SCM repository:** `group/project` (or pick from the catalog)
   - **Branch / tag / commit:** `main`
6. Click **Create pipeline**. If the console shows `BIND_CONFLICT`, that `(repo, file_path)` pair is already bound to another pipeline: set a distinct monorepo `file_path` or unbind the other pipeline.

![GitLab pipeline built in the Studio](/docs/img/en-gitlab-ui-01-create-pipeline.png "Studio with GitLab checkout, repository and main branch")

For `origin=git` GitOps onboarding under least-privilege `read_repository`, open **`File .wally.json ▾`** (**`Download .wally.json`** or **`Copy JSON`**), commit and push to GitLab, and click **`Sync from Git`** (`POST /api/v1/pipelines/:id/sync`) to pull the remote DAG on demand without an extra push.

## Step 5 — Copy the webhook URL

1. Go back to **Integrations**, open the **GitLab** card and, in the **Pipeline** selector, choose the pipeline created in step 4.
2. Click **Copy URL**.

![GitLab webhook URL with the pipeline_id](/docs/img/en-gitlab-ui-04-copy-url.png "GitLab webhook endpoint with the pipeline selected")
3. The URL looks like this:

```text
https://<wally-public-host>/api/v1/webhooks/gitlab?pipeline_id=<PIPELINE_ID>
```

![Pipeline selector on the GitLab connector](/docs/img/en-wally-webhook-08-integracoes-pipeline-id.png "Copy the pipeline_id in Integrations")

In **Edit pipeline** (`#/pipelines/<id>/edit`), expand the **`Triggers, Schedule & Webhooks`** drawer to copy either the **Auto-routed** URL (**Copy auto URL**, suited for a single GitLab Group webhook without `?pipeline_id=`) or the **Direct for this pipeline** URL (**Copy endpoint**).

![Studio with Copy endpoint](/docs/img/en-wally-webhook-09-studio-copiar-endpoint.png "Copy the endpoint in the Studio")

## Step 6 — Add the webhook on GitLab

1. Open the project on GitLab.

![Project open on GitLab](/docs/img/gitlab-webhook-01-abrir-projeto.png "Open the project on GitLab")

2. Go to **Settings → Webhooks**.

![Settings Webhooks](/docs/img/en-gitlab-webhook-02-settings-webhooks.png "Settings → Webhooks")

3. Fill in **URL**, **Secret token**, **Push events** and the branch filter. In the screenshots the internal host was replaced with `<wally-host>` and the secret token is masked.

![URL and Secret token](/docs/img/en-gitlab-webhook-03-url-e-secret.png "Hook URL and masked secret token")

![Push events and main filter](/docs/img/en-gitlab-webhook-04-push-events-main.png "Push events and Wildcard pattern main")

| GitLab field | Value |
| :--- | :--- |
| **URL** | The URL copied in step 5 |
| **Secret token** | The same secret saved on the GitLab connector |
| **Trigger** | `Push events`. For merge requests and tags, also select `Merge request events` and `Tag push events` |
| **SSL verification** | Leave it **enabled** when the URL is HTTPS with a valid certificate. Disable it only for lab HTTP, never in production |

![SSL verification](/docs/img/gitlab-webhook-05-ssl-desmarcado.png "SSL verification: keep it enabled for production HTTPS")

4. Save the hook. Do not use **Test** to confirm the integration: the GitLab test sends a Push Hook and can queue a run.

![Hook saved](/docs/img/en-gitlab-webhook-06-hook-cadastrado.png "Hook already saved")

## Step 7 — Push and confirm the run

1. Push to the filtered branch, for example `main`.
2. On GitLab, open the webhook and check **Recent events**. An accepted delivery returns **201**.

![Recent events with status 201](/docs/img/gitlab-webhook-07-recent-events.png "Recent events without clicking Test")

3. In the Wally console, open **Runs**.
4. Open the run. Checkout should clone the pushed commit and the commands should finish.

![Run started by the GitLab webhook](/docs/img/en-gitlab-ui-05-run.png "Completed run after the GitLab push")

GitLab sends `X-Gitlab-Token` and `X-Gitlab-Event`. A missing or different token returns **401**. An event outside the filter returns **202** and does not create a run.

- `Push Hook`: the revision is `checkout_sha` or `after`. The filter uses the branch.
- `Merge Request Hook`: the revision is `object_attributes.last_commit.id`. Action `close` or `merge` returns **202**.
- `Tag Push Hook`: the filter uses the tag name. A deleted tag returns **202**.

The run receives `WALLY_EVENT` = `push` | `merge_request` | `tag`. Without an `on` field on the pipeline, only a push starts a run. Additive contract:

```json
"on": {"push": ["main"], "merge_request": ["*"], "tag": ["v*"]}
```

## Quick check

- The GitLab connector is saved and `git ls-remote` succeeded.
- The pipeline exists and the step points to `gitlab` + `group/project` + `main`.
- The webhook URL contains that pipeline's `pipeline_id`.
- The GitLab secret token matches the vault secret.
- A push to `main` appears under **Runs**.

## Commit status on GitLab

When `WALLY_GITLAB_STATUS_TOKEN` is set, each run state change queues `POST /api/v4/projects/:id/statuses/:sha`. That token is separate from the read token. Without it, status reporting stays off. A status failure does not fail the run.

The same connector settings can also be saved through the API. The console is enough for the flow above.

```bash
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/gitlab \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "base_url": "https://gitlab.com",
    "token": "glpat-YOUR_READ_REPOSITORY_TOKEN",
    "webhook_secret": "WEBHOOK_SECRET_32_BYTES_HEX"
  }'
```
