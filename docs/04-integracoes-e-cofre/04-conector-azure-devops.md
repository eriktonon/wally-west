---
title: "Configurando o Conector Azure DevOps"
slug: "conector-azure-devops"
sidebar_position: 4
category: "integracoes-e-cofre"
order: 4
version: "0.9.0"
---

# Configurando o Conector Azure DevOps

O conector `azuredevops` suporta organizações no Azure Repos (`https://dev.azure.com/<organizacao>`) para clonagem autenticada via Personal Access Token (PAT) e acionamento de pipelines por Service Hooks de código enviado (`git.push`).

![Configuração de conectores Azure DevOps e Bitbucket](/docs/img/integracao-azuredevops-bitbucket.png "Configuração de URL organizacional, credenciais write-only e cabeçalhos de webhook")

## Formato da URL Base e Resolução do Caminho `_git`

O Azure Repos estrutura URLs Git com o segmento intermediário `/_git/` entre o nome do projeto e o nome do repositório. No Wally West, você **não** inclui `/_git/` na URL base nem no campo `repo` do step: `WallyWest.Scm.clone_url/3` monta a URL completa automaticamente conforme a granularidade da sua `base_url`:

| URL Base no Conector | Campo `repo` no Step / Teste | URL Final de Clone Gerada pelo Motor |
| :--- | :--- | :--- |
| `https://dev.azure.com/minha-org` | `MeuProjeto/api-pagamentos` | `https://dev.azure.com/minha-org/MeuProjeto/_git/api-pagamentos` |
| `https://dev.azure.com/minha-org/MeuProjeto` | `api-pagamentos` | `https://dev.azure.com/minha-org/MeuProjeto/_git/api-pagamentos` |

> [!TIP]
> Prefira cadastrar a URL base no nível da organização (`https://dev.azure.com/minha-org`) e informar `Projeto/Repositório` nos steps. Dessa forma, um único conector atende todos os projetos da organização.

## Emitindo o PAT `Code (Read)` e Testando no Cofre

1. No portal Azure DevOps, clique em `User settings` (ícone ao lado do perfil no canto superior direito) e abra `Personal access tokens > New Token`.
2. Escolha a organização alvo, defina data de expiração curta, selecione `Custom defined` e marque apenas **`Code: Read`**.
3. Grave as credenciais na estação `#/integracoes` (aba **Azure DevOps**) ou via API REST. Internamente, o Azure Repos exige usuário vazio no esquema Basic, portanto o motor codifica `Authorization: Basic base64(:<PAT>)` de maneira transparente:

```bash
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/azuredevops \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "base_url": "https://dev.azure.com/minha-org",
    "token": "SEU_PAT_AZURE_CODE_READ",
    "webhook_secret": "SEGREDO_SERVICE_HOOK_32_BYTES"
  }'

curl -fsS -X POST http://127.0.0.1:8390/api/v1/integrations/azuredevops/test \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"repo": "MeuProjeto/api-pagamentos"}'
```

## Configurando Service Hooks (`Code pushed`)

No projeto do Azure DevOps, acesse `Project Settings > Service hooks > Create subscription`, escolha o serviço **Web Hooks**, selecione o gatilho **`Code pushed`** e configure a ação HTTP:

| Campo no Service Hook | Valor a Configurar |
| :--- | :--- |
| **URL** | `https://hooks.exemplo.interno/api/v1/webhooks/azuredevops?pipeline_id=<ID_DA_PIPELINE>` (ou sem `?pipeline_id=` para auto-roteamento por `Projeto/Repositório`) |
| **Basic authentication username** | `wally` (qualquer identificador não-vazio; o motor valida a senha) |
| **Basic authentication password** | O mesmo `webhook_secret` cadastrado no conector Azure DevOps |
| **HTTP headers** *(alternativa)* | `X-Wally-Token: <webhook_secret>` |

> [!NOTE]
> Como o Azure DevOps Web Hooks oferece autenticação nativa via HTTP Basic Auth ou cabeçalhos customizados, `WallyWest.Router` aceita três mecanismos em tempo constante para o provedor `azuredevops`: cabeçalho `X-Wally-Token`, assinatura `X-Hub-Signature-256` ou senha do cabeçalho `Authorization: Basic` sob TLS. O classificador suporta pushes de branches (`refs/heads/*`), criação de tags (`refs/tags/*` -> `on.tag`) e Pull Requests (`git.pullrequest.created` / `updated` -> `on.merge_request`, bloqueando forks externos `resource.forkSource` com `202 FORK_MR_BLOCKED`).
