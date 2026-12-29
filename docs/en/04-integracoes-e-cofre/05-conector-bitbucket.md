---
title: "Configuring the Bitbucket Connector"
slug: "conector-bitbucket"
sidebar_position: 5
category: "integracoes-e-cofre"
order: 5
version: "0.9.0"
---

# Configuring the Bitbucket Connector

The `bitbucket` connector connects Bitbucket Cloud workspaces (`https://bitbucket.org` as the default base URL) or corporate Bitbucket Data Center instances to Wally West for shallow HTTPS clone and ingestion of `repo:push` webhooks signed with HMAC-SHA256.

![Azure DevOps and Bitbucket connector configuration](/docs/img/en-integracao-azuredevops-bitbucket.png "SCM integration panel for Bitbucket and Azure DevOps")

## Generating a Repository or Workspace Access Token

On Bitbucket Cloud, use a **Repository Access Token** (or Workspace Access Token), which does not require a personal password or an App Password bound to the developer's entire account:

1. Open the repository on Bitbucket Cloud and go to `Repository settings > Security > Access tokens`.
2. Click `Create Repository Access Token`, assign the name `wally-west-runner` and check only the **`Repositories: Read`** scope.
3. Copy the generated token. The `WallyWest.Scm` module automatically formats the header required by Bitbucket Cloud (`Authorization: Basic base64(x-token-auth:<token>)`) during `git ls-remote` and `git fetch --depth 1`.

> [!NOTE]
> On on-premises Bitbucket Data Center instances, generate an **HTTP Access Token** with `Project read` / `Repository read` permission and supply the corporate instance base URL (for example, `https://bitbucket.example.internal/scm` or the HTTPS root that matches the instance Git layout).

## Saving to the Vault and Validating the Repository

Go to **Integrations** (`#/integracoes`), choose **Bitbucket** in the connector dock and fill in the Access Token and Webhook Secret (leave Base URL blank to use `https://bitbucket.org`), or run from the terminal:

```bash
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/bitbucket \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "token": "ATCTT3xFfGN0_YOUR_REPOSITORY_ACCESS_TOKEN",
    "webhook_secret": "BITBUCKET_HMAC_SECRET_32_BYTES"
  }'

curl -fsS -X POST http://127.0.0.1:8390/api/v1/integrations/bitbucket/test \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"repo": "my-workspace/core-service"}'
```

## Configuring the Signed Webhook on Bitbucket

Inside the repository on Bitbucket, open `Repository settings > Workflow > Webhooks > Add webhook`:

| Field on Bitbucket | Recommended Value |
| :--- | :--- |
| **Title** | `Wally West DAG Trigger` |
| **URL** | `https://hooks.example.internal/api/v1/webhooks/bitbucket?pipeline_id=<PIPELINE_ID>` (or omit `?pipeline_id=` for auto-routing by `workspace/repo`) |
| **Secret** | The same `webhook_secret` saved on the Bitbucket connector |
| **Triggers** | `Repository > Push` (`repo:push`) and optionally `Pull Request > Created / Updated` (`pullrequest:created`, `pullrequest:updated`) |

When an event occurs, Bitbucket computes HMAC-SHA256 over the JSON payload and sends the signature in the `X-Hub-Signature` / `X-Hub-Signature-256` header (`sha256=<hex>`). `WallyWest.Router` verifies the signature in constant time against the raw received body and `WallyWest.Scm.classify/3` normalizes branch pushes, tags (`on.tag`), and Pull Requests (`on.merge_request`, rejecting external fork PRs with `202 FORK_MR_BLOCKED`).
