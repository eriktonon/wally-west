---
title: "Configurando o Conector Bitbucket"
slug: "conector-bitbucket"
sidebar_position: 5
category: "integracoes-e-cofre"
order: 5
version: "0.9.0"
---

# Configurando o Conector Bitbucket

O conector `bitbucket` conecta workspaces do Bitbucket Cloud (`https://bitbucket.org` como URL base padrão) ou instâncias corporativas do Bitbucket Data Center ao Wally West para clonagem rasa HTTPS e ingestão de webhooks `repo:push` assinados com HMAC-SHA256.

![Configuração de conectores Azure DevOps e Bitbucket](/docs/img/integracao-azuredevops-bitbucket.png "Painel de integração SCM para Bitbucket e Azure DevOps")

## Gerando um Repository ou Workspace Access Token

No Bitbucket Cloud, utilize um **Repository Access Token** (ou Workspace Access Token), que dispensa o uso de senha pessoal ou App Password vinculada à conta inteira do desenvolvedor:

1. Abra o repositório no Bitbucket Cloud e navegue até `Repository settings > Security > Access tokens`.
2. Clique em `Create Repository Access Token`, atribua o nome `wally-west-runner` e marque apenas o escopo **`Repositories: Read`**.
3. Copie o token gerado. O módulo `WallyWest.Scm` formata automaticamente o cabeçalho exigido pelo Bitbucket Cloud (`Authorization: Basic base64(x-token-auth:<token>)`) durante o `git ls-remote` e o `git fetch --depth 1`.

> [!NOTE]
> Em instâncias on-premises do Bitbucket Data Center, gere um **HTTP Access Token** com permissão `Project read` / `Repository read` e informe a URL base da instância corporativa (por exemplo, `https://bitbucket.exemplo.interno/scm` ou a raiz HTTPS correspondente ao layout Git da instância).

## Salvando no Cofre e Validando o Repositório

Acesse `#/integracoes`, escolha **Bitbucket** no dock de conectores e preencha o Token de Acesso e o Segredo de Webhook (deixe URL Base em branco para usar `https://bitbucket.org`), ou execute via terminal:

```bash
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/bitbucket \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "token": "ATCTT3xFfGN0_SEU_REPOSITORY_ACCESS_TOKEN",
    "webhook_secret": "SEGREDO_HMAC_BITBUCKET_32_BYTES"
  }'

curl -fsS -X POST http://127.0.0.1:8390/api/v1/integrations/bitbucket/test \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"repo": "meu-workspace/servico-core"}'
```

## Configurando o Webhook Assinado no Bitbucket

Dentro do repositório no Bitbucket, abra `Repository settings > Workflow > Webhooks > Add webhook`:

| Campo no Bitbucket | Valor Recomendado |
| :--- | :--- |
| **Title** | `Wally West DAG Trigger` |
| **URL** | `https://hooks.exemplo.interno/api/v1/webhooks/bitbucket?pipeline_id=<ID_DA_PIPELINE>` (ou sem `?pipeline_id=` para auto-roteamento por `workspace/repo`) |
| **Secret** | O mesmo `webhook_secret` salvo no conector Bitbucket |
| **Triggers** | `Repository > Push` (`repo:push`) e opcionalmente `Pull Request > Created / Updated` (`pullrequest:created`, `pullrequest:updated`) |

Quando um evento ocorre, o Bitbucket calcula o HMAC-SHA256 sobre o payload JSON e envia a assinatura no cabeçalho `X-Hub-Signature` / `X-Hub-Signature-256` (`sha256=<hex>`). `WallyWest.Router` verifica a assinatura em tempo constante contra o corpo bruto recebido e `WallyWest.Scm.classify/3` normaliza pushes de branches, tags (`on.tag`) e Pull Requests (`on.merge_request`, bloqueando PRs vindos de forks externos com `202 FORK_MR_BLOCKED`).
