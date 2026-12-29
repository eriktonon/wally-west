---
title: "Configuring the GitHub Connector and HMAC Webhooks"
slug: "conector-github"
sidebar_position: 3
category: "integracoes-e-cofre"
order: 3
version: "0.9.0"
---

# Connect a GitHub repository to Wally West

This guide takes anyone from an empty pipeline to the first run triggered by a GitHub `push`, using only the web console. The button names below match the English interface (`?v=craft48`). To switch the console language, open **Manager** (`#/auth`), use the language selector in Appearance and search, or add `?lang=en` to the URL.

![GitHub connector and HMAC webhook settings](/docs/img/en-integracao-github-config.png "Write-only PAT, HMAC-SHA256 webhook secret and GitHub trigger endpoint")

## Two complementary modes: Outbound Auto-Sync (LAN/NAT) and Inbound HMAC Webhooks

Wally West (`v0.9.0`) integrates with GitHub across **two complementary modes** that can run side by side on the same pipeline without duplicating runs:

1. **Outbound Auto-Sync (`WallyWest.ScmPoller`, default `25 s` via `WALLY_SCM_POLL_SECONDS`)**: works immediately behind a **private LAN, CGNAT, or local workstation (`127.0.0.1` / RFC1918)** without opening inbound firewall ports or setting up a public HTTPS tunnel. Every tick, the watcher checks watched branches on GitHub-bound pipelines using conditional `If-None-Match` headers (`ETag` -> `304 Not Modified`, **zero GitHub API rate-limit cost** on idle ticks when no new commits exist), records a silent boot baseline without retroactive trigger storms (syncing `.wally.json` on first sight for `origin=git` pipelines), and deduplicates `{pipeline_id, sha}` against runs already triggered. Set `WALLY_SCM_POLL_SECONDS=0` only if you want to turn outbound polling off.
2. **Inbound HMAC Webhooks (`POST /api/v1/webhooks/github`)**: delivers instant event-driven triggers for `push`, `Pull requests` (blocking external forks by default with `202 FORK_MR_BLOCKED`), and `tags` whenever the Wally instance exposes an HTTPS URL reachable by GitHub.com or GitHub Enterprise Server (including a single Organization-wide auto-routed webhook without `?pipeline_id=`).

## What you need before you start

1. Wally West running, with the console open at `http://127.0.0.1:8390` (or your installation URL).
2. A repository on GitHub.com or GitHub Enterprise Server.
3. Permission to issue a read-only Fine-Grained Personal Access Token (`Contents: Read-only`).
4. *(Optional, for Mode 2 — Inbound Webhooks only)*: an HTTPS URL for Wally reachable by GitHub plus permission to add a repository or organization webhook. If your node runs behind a private LAN/NAT with no public ingress, skip Steps 5 and 6: **Outbound Auto-Sync (`25 s`)** detects `github.com` pushes automatically as soon as you bind the pipeline in Step 4.

## Step 1 — Create a fine-grained personal access token

Use a **Fine-Grained Personal Access Token**. Avoid a classic `ghp_` token with the global `repo` scope.

1. On GitHub, open `Settings > Developer settings > Personal access tokens > Fine-grained tokens` and click `Generate new token`.
2. Under `Resource owner`, choose the account or organization that owns the repository.
3. Under `Repository access`, select `Only select repositories` and pick only the repositories Wally should clone.
4. Under `Repository permissions`, grant **`Contents: Read-only`**. GitHub selects `Metadata: Read-only` automatically. No write permission is required.
5. Generate the token (`github_pat_...`) and copy it. GitHub will not show it again.

During checkout and GitOps fetches, Wally authenticates Git with `Authorization: Basic base64(x-access-token:<token>)` and never embeds the token in the URL. Enforcing strict least-privilege (**`Contents: Read-only`**), Wally never runs `git push` or writes commits back to your repository: for `origin=git` onboarding, author or download `.wally.json` in Studio via **`File .wally.json ▾`**, commit and push through your normal Git workflow, and click **`Sync from Git`** (`POST /api/v1/pipelines/:id/sync`) or let outbound auto-sync pick up the commit.

## Step 2 — Save the GitHub connector

The Studio enables **GitHub** in **`Git binding (optional)`** and **SCM connector** only after the connector is saved.

1. Click **Integrations**.
2. Click the **GitHub** card.
3. Check **Base URL**. On GitHub.com the default is `https://github.com`. On Enterprise, enter the origin, for example `https://github.example.internal`, with no trailing slash.
4. In **Personal Access Token (Write-Only)**, paste the `github_pat_...`.
5. In **Webhook Secret (Write-Only)**, paste a random secret. Generate one with `openssl rand -hex 32`.
6. Click **Save connector**. The secret fields are masked again. The API never returns the stored value.

![GitHub connector filled in the console](/docs/img/en-github-ui-02-connector.png "GitHub card with base URL, token and webhook secret")

## Step 3 — Test repository access

1. On the same GitHub card, enter the test repository, for example `your-org/your-service`.
2. Click **Test git ls-remote**.
3. Wait for the success badge. The console reports that the connection was verified and how many branches the remote returned.

![GitHub git ls-remote test](/docs/img/en-github-ui-03-test.png "Successful git ls-remote badge on the GitHub card")

If the test fails:

| Symptom | What to check |
| :--- | :--- |
| Token rejected | The PAT has `Contents: Read-only` and includes this repository. |
| Repository not found | The path is `org/name`, without `.git` and without a full URL. |
| TLS failure | On Enterprise with an internal CA, that CA must be in the Wally host trust store. |
| Wrong base URL | GitHub.com uses `https://github.com`. Enterprise uses the installation origin. |

## Step 4 — Create and bind the pipeline in Studio

1. Click **New pipeline** (`#/pipelines/new`).
2. In **Pipeline name**, enter a stable name, for example `github-demo`.
3. In **`Git binding (optional)`**, select **`GitHub`**. Studio reveals the binding controls:
   - **Bound repository (`owner/repo`)**: enter `your-org/your-service` (without `.git`) or click **`Catalog`** to pick the repository and load an existing `.wally.json`.
   - **Manifest path (`file_path`)**: keep `.wally.json` (or enter a monorepo path such as `apps/api/.wally.json`).
   - **Governance origin (`origin`)**: keep `origin=studio` to edit visually in Studio, or choose `origin=git` when `.wally.json` is already committed on the default branch.
4. The collapsible **`Triggers, Schedule & Webhooks`** drawer displays summary pills (`Branch: main` and `Git auto-sync (25s)`) while collapsed; expand it if you want to customize **Branch filter (webhook / auto-sync)** (e.g., `main`).
5. Click the initial step card to focus the **Step inspector**, enter one command per line in **Shell commands** (for example `git rev-parse --short HEAD`), and expand **`Advanced step options`** to configure checkout if it was not populated from the catalog:
   - **SCM connector (optional source):** `GitHub`
   - **SCM repository:** `your-org/your-service` (without `.git`)
   - **Branch / tag / commit:** `main`
6. Click **Create pipeline**. With the binding saved, `WallyWest.ScmPoller` records the branch baseline and automatically triggers runs on every new `git push` (even behind LAN/NAT with no inbound webhook).

![GitHub pipeline built in the Studio](/docs/img/en-github-ui-01-create-pipeline.png "Studio with GitHub checkout, repository and main branch")

> [!NOTE]
> Do not use `HEAD` or `..` as the revision. Enter the branch (`main`), the tag (`v1.0.0`) or the full commit SHA.

## Step 5 — Copy the webhook URL (optional for public HTTPS instances)

If your Wally instance has an HTTPS URL reachable by GitHub and you want instant delivery for `push`, `Pull requests`, and `tags` alongside `25 s` outbound auto-sync:

1. Go back to **Integrations**, open the **GitHub** card and, in the **Pipeline** selector, choose the pipeline created in step 4.
2. Click **Copy URL**.

![GitHub webhook URL with the pipeline_id](/docs/img/en-github-ui-04-copy-url.png "GitHub webhook endpoint with the pipeline selected")
3. The targeted URL looks like this:

```text
https://<wally-public-host>/api/v1/webhooks/github?pipeline_id=<PIPELINE_ID>
```

In **Edit pipeline** (`#/pipelines/<id>/edit`), expand the **`Triggers, Schedule & Webhooks`** drawer to copy either the **Auto-routed** URL (**Copy auto URL**) or the **Direct for this pipeline** URL (**Copy endpoint**).

## Step 6 — Add the webhook on GitHub (optional)

In the GitHub repository, open `Settings > Webhooks > Add webhook` and fill in:

| GitHub field | Value |
| :--- | :--- |
| **Payload URL** | The URL copied in step 5 |
| **Content type** | **`application/json`**. `application/x-www-form-urlencoded` is rejected |
| **Secret** | The same secret saved on the GitHub connector |
| **SSL verification** | Enable it when the URL is HTTPS with a valid certificate |
| **Which events** | `Just the push event`. If the pipeline declares `on`, also select `Pull requests` and `Create` for tags |

Save the webhook. GitHub sends a `ping` event when the hook is created. Wally answers **202** and does not create a run. That is expected.

## Step 7 — Push and confirm the run

1. Push to the filtered branch, for example `main`.
2. Behind **LAN/NAT (Outbound Auto-Sync)**, wait up to `25 s` (`WALLY_SCM_POLL_SECONDS`) for `WallyWest.ScmPoller` to detect the new SHA. If you also registered an **Inbound Webhook**, check **Recent Deliveries** on GitHub (an accepted delivery returns **201**).
3. In the Wally console, open **Runs**.
4. Open the pipeline run. The checkout step should clone the pushed commit and the commands should finish.

![Run started by the GitHub webhook](/docs/img/en-github-ui-05-run.png "Completed run after the GitHub push")

Wally reads the exact HTTP body bytes and checks `HMAC-SHA256(secret, raw_body)` against `X-Hub-Signature-256: sha256=<hex>`. A missing or different signature returns **401**. An event outside the filter returns **202** and does not create a run. A branch deletion (`after` filled with zeros) is also ignored.

## Quick check

- The GitHub connector is saved and `git ls-remote` succeeded.
- The pipeline exists and the step points to `github` + `org/repo` + `main`.
- The webhook URL contains that pipeline's `pipeline_id`.
- The GitHub secret matches the vault secret.
- **Content type** is `application/json`.
- A push to `main` appears under **Runs**.

## If nothing starts

1. Confirm that GitHub can reach the Payload URL host.
2. Confirm the `pipeline_id` in the URL.
3. Confirm the pipeline branch filter.
4. Open **Recent Deliveries** and read the HTTP status: `401` is the signature, `404` is a missing pipeline, `202` is an ignored event, `201` is a created run.
5. Open the step log. `CONNECTOR_NOT_CONFIGURED` means the GitHub connector still has no URL and token.

The same connector settings can also be saved through the API. The console is enough for the flow above.

```bash
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/github \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "token": "github_pat_YOUR_FINE_GRAINED_TOKEN",
    "webhook_secret": "HMAC_SECRET_32_BYTES_HEX"
  }'
```

## `origin=git` GitOps, On-Demand Sync (`/sync`), Monorepos, and Org-Wide Auto-Routed Webhooks

Alongside outbound `ETag`/`304` auto-sync and `?pipeline_id=` targeting, `v0.9.0` delivers full GitOps parity on GitHub while keeping the PAT strictly **`Contents: Read-only`**:

1. **`Contents: Read-only` onboarding and On-Demand Sync (`POST /api/v1/pipelines/:id/sync`)**: export or copy the definition in Studio via **`File .wally.json ▾`** (**`Download .wally.json`** or **`Copy JSON`**), commit and `git push` it to your repository, and click **`Sync from Git`** in the Studio GitOps banner (or call `POST /api/v1/pipelines/:id/sync` with optional `{"ref": "main"}`) to apply the remote DAG immediately without an artificial push. Missing, malformed, or oversized remote manifests return `422 PIPELINE_FILE_MISSING`, `PIPELINE_FILE_INVALID`, or `PIPELINE_FILE_TOO_LARGE` (`> 1 MiB`).
2. **Repository catalog and JSONC file reader**: browse repositories visible to the PAT at `GET /api/v1/integrations/github/repos?search=<term>&page=1` and fetch `.wally.json` files (supporting JSONC comments and `$schema`) at `GET /api/v1/integrations/github/file?repo=your-org/monorepo&path=apps/api/.wally.json&ref=main` (or choose `GitHub` under **`Git binding (optional)`** and click **`Catalog`** in Studio `#/pipelines/new`).
3. **`origin=git` GitOps and Monorepos (`file_path` + `on.paths`)**: bind multiple pipelines to the same GitHub repository without `409 BIND_CONFLICT` by specifying distinct `file_path` values (`.wally.json`, `<subdir>/.wally.json`, or `.wally/<name>.json`) and filtering changed files via `on.paths`:

```bash
curl -fsS -X POST "http://127.0.0.1:8390/api/v1/pipelines/${PIPELINE_API_ID}/bind" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "origin": "git",
    "provider": "github",
    "repo": "your-org/monorepo",
    "file_path": "apps/api/.wally.json"
  }'

# Sync the remote manifest on demand without requiring a new git push
curl -fsS -X POST "http://127.0.0.1:8390/api/v1/pipelines/${PIPELINE_API_ID}/sync" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{}'
```

4. **One Organization Webhook for 50+ repositories**: when public HTTPS ingress is available, register a single webhook at the **GitHub Organization** level pointing to `https://<wally-public-host>/api/v1/webhooks/github` **without `?pipeline_id=`**. Wally verifies the HMAC-SHA256 signature, matches `repository.full_name` from the payload, evaluates `branches` / `on` / `on.paths`, and triggers only the bound pipelines (`202 NO_MATCHING_PIPELINE` for unbound repositories; external fork Pull Requests return `202 FORK_MR_BLOCKED`).
5. **GitHub Commit Status (`WALLY_GITHUB_STATUS_TOKEN`)**: to post `wally-west/<pipeline-name>` commit statuses (`pending`, `success`, `failure`, `error`) back to commits and Pull Requests, supply a dedicated Fine-Grained PAT with `Commit statuses: Read and write` in `WALLY_GITHUB_STATUS_TOKEN` alongside `WALLY_PUBLIC_URL`.
