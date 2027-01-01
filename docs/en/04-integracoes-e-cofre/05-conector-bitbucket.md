---
title: "Configuring the Bitbucket Connector"
slug: "conector-bitbucket"
sidebar_position: 5
category: "integracoes-e-cofre"
order: 5
version: "0.9.0"
---

# Configuring the Bitbucket Connector

The `bitbucket` connector links Bitbucket Cloud workspaces (`https://bitbucket.org` for HTTPS Git clones and `https://api.bitbucket.org/2.0` for Commit Build Status callbacks) or on-premises Bitbucket Data Center instances to Wally West for authenticated shallow checkouts, build status reporting, and HMAC-SHA256 signed `repo:push` / `pullrequest:*` webhooks.

![Bitbucket Cloud Connector card connected in the Wally West console](/docs/img/conector-bitbucket-en.png "Bitbucket Cloud Connector showing https://api.bitbucket.org/2.0, Repository Access Token, X-Hub-Signature HMAC secret, and verified git ls-remote probe")

## Step 1: Generate a Repository or Workspace Access Token

On Bitbucket Cloud, issue a **Repository Access Token** or **Workspace Access Token** rather than an App Password tied to an individual developer account:

1. Open the target repository (or workspace) in Bitbucket Cloud and go to `Repository settings > Security > Access tokens`.
2. Click `Create Repository Access Token` and set the token name to `wally-west-runner`.
3. Select **`Repositories: Read`** (add `Repositories: Write` only if your Bitbucket workspace policy requires it for Commit Build Status updates; shallow clones and webhook triggers only require `Read`).
4. Copy the generated token (`ATCTT3xFfGN0...`). During `git ls-remote` and `git fetch --depth 1`, `WallyWest.Scm` formats `Authorization: Basic base64(x-token-auth:<token>)` automatically without leaking credentials into process arguments.

> [!NOTE]
> For on-premises **Bitbucket Data Center**, generate an **HTTP Access Token** with `Project read` / `Repository read` permission and enter your corporate instance HTTPS root (for example, `https://bitbucket.example.internal/scm`).

## Step 2: Save to the AES-256-GCM Vault and Verify `git ls-remote`

1. In the Wally West console, open **Integrations** (`#/integracoes`) and select the **Bitbucket** card.
2. Review **API / Base URL** (`https://api.bitbucket.org/2.0` for Bitbucket Cloud, or leave blank to use the built-in Bitbucket Cloud defaults).
3. Under **Repository / Workspace Access Token**, paste the token from Step 1.
4. Under **Webhook HMAC Secret (`X-Hub-Signature`)**, enter a 32-byte random secret (`openssl rand -hex 32`).
5. Click **Save connector**.
6. Type `my-workspace/core-service` into the live probe input and click **Test git ls-remote** to verify repository read access and remote ref discovery.

To configure and test the connector via the REST API:

```bash
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/bitbucket \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "base_url": "https://bitbucket.org",
    "token": "ATCTT3xFfGN0_YOUR_REPOSITORY_ACCESS_TOKEN",
    "webhook_secret": "BITBUCKET_HMAC_SECRET_32_BYTES"
  }'

curl -fsS -X POST http://127.0.0.1:8390/api/v1/integrations/bitbucket/test \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"repo": "my-workspace/core-service"}'
```

| Probe Symptom | Likely Cause and Fix |
| :--- | :--- |
| `401` / `Invalid credentials` | Ensure you generated a Repository or Workspace Access Token (authenticated as `x-token-auth`) with `Repositories: Read`. |
| `Repository not found` | Pass `workspace/repository` in lowercase without `https://bitbucket.org/` and without `.git`. |
| `403` on `X-Hub-Signature` webhook | Confirm the `Secret` configured on the Bitbucket webhook matches the vault `webhook_secret` byte for byte. |

## Step 3: Bind Bitbucket Checkout in Pipeline Studio

1. Open **New pipeline** (`#/pipelines/new`), name the pipeline `core-service-ci`, and bind the `Bitbucket` connector to `my-workspace/core-service`.
2. Focus the initial step card in the **Step Inspector**, expand **Advanced step options**, pick `Bitbucket`, enter `my-workspace/core-service`, and set branch `main`.
3. Save the pipeline, then copy either the **Auto-routed** URL (`/api/v1/webhooks/bitbucket`) or the direct `?pipeline_id=<ID>` endpoint from the **Bitbucket** card in **Integrations**.

![Configuring SCM checkout in Pipeline Studio](/docs/img/en-studio-step-checkout-scm.png "Selecting the SCM connector, repository slug, and branch in the Step Inspector")

## Step 4: Register the Signed Webhook (`X-Hub-Signature`) in Bitbucket

In your Bitbucket repository, open `Repository settings > Workflow > Webhooks > Add webhook` and fill in:

| Field on Bitbucket | Recommended Value |
| :--- | :--- |
| **Title** | `Wally West DAG Trigger` |
| **URL** | `https://wally.example.internal/api/v1/webhooks/bitbucket` (auto-routed by `workspace/repo`) or with `?pipeline_id=<PIPELINE_ID>` |
| **Secret** | The exact `webhook_secret` saved on the Bitbucket connector |
| **Triggers** | `Repository > Push` (`repo:push`) and optionally `Pull Request > Created` / `Updated` (`pullrequest:created`, `pullrequest:updated`) |

On every event, Bitbucket signs the raw JSON body with HMAC-SHA256 and transmits `sha256=<hex>` in `X-Hub-Signature` / `X-Hub-Signature-256`. `WallyWest.Router` verifies the digest in constant time before JSON decoding, and `WallyWest.Scm.classify/3` routes branch pushes, tags (`on.tag`), and Pull Requests (`on.merge_request`), blocking external fork PRs automatically with `202 FORK_MR_BLOCKED`.

## Step 5: Inspect the DAG Run and Commit Build Status

Push a commit to the tracked branch, then open **Runs** (`#/jobs`) to monitor step execution, inspect numbered forensic logs, and confirm the Build Status reported back to Bitbucket.

![Live DAG execution graph and forensic logs](/docs/img/en-execucoes-dag-e-logs-forenses.png "Webhook-triggered DAG run showing real-time step status and numbered forensic logs")
