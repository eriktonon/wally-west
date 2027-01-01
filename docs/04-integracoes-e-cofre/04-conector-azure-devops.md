---
title: "Configurando o Conector Azure DevOps"
slug: "conector-azure-devops"
sidebar_position: 4
category: "integracoes-e-cofre"
order: 4
version: "0.9.0"
---

# Configurando o Conector Azure DevOps

O conector `azuredevops` integra organizações do Azure Repos (`https://dev.azure.com/<organizacao>`) ao Wally West para checkout Git raso via Personal Access Token (PAT), reporte de status de Push e Pull Request e disparo orientado a eventos por Service Hooks (`git.push`, `refs/tags/*` e `git.pullrequest.*`).

![Cartão do Conector Azure DevOps conectado na console do Wally West](/docs/img/conector-azure-devops-pt.png "Conector Azure DevOps com URL organizacional, PAT Code (Read & Status), Secret HMAC x-wally-token e teste git ls-remote verificado")

## Formato da URL Organizacional e Resolução Automática `/_git/`

O Azure Repos insere o segmento `/_git/` entre o nome do projeto e o nome do repositório. No Wally West, você **não** digita `/_git/` na URL base nem no campo `repo` dos steps: `WallyWest.Scm.clone_url/3` monta a URL completa automaticamente conforme a granularidade cadastrada no conector.

| URL Base no Conector | Campo `repo` no Step / Teste | URL Final de Clone Gerada pelo Motor |
| :--- | :--- | :--- |
| `https://dev.azure.com/sua-org` | `MeuProjeto/api-pagamentos` | `https://dev.azure.com/sua-org/MeuProjeto/_git/api-pagamentos` |
| `https://dev.azure.com/sua-org/MeuProjeto` | `api-pagamentos` | `https://dev.azure.com/sua-org/MeuProjeto/_git/api-pagamentos` |

> [!TIP]
> Cadastre a URL base sempre no nível da organização (`https://dev.azure.com/sua-org`) e informe `Projeto/Repositório` nos steps. Assim, um único conector atende todos os projetos da organização e habilita auto-roteamento de Service Hooks sem `?pipeline_id=`.

## Passo 1: Emitir o PAT `Code (Read & Status)` no Azure DevOps

1. No portal Azure DevOps (`https://dev.azure.com/sua-org`), clique em `User settings` no canto superior direito e abra `Personal access tokens > New Token`.
2. Defina o nome `wally-west-ci`, escolha a organização alvo e configure uma janela curta de expiração (por exemplo, 90 dias).
3. Marque `Custom defined` em Scopes e habilite **`Code: Read & Status`** (ou apenas `Code: Read` caso não deseje publicação automática de status em commits e Pull Requests).
4. Gere o token e copie o valor exibido.

## Passo 2: Salvar o Conector Write-Only e Testar `git ls-remote`

1. Na console do Wally West, abra **Integrações** (`#/integracoes`) e selecione o cartão **Azure DevOps**.
2. Em **URL da Organização**, informe `https://dev.azure.com/sua-org` (sem barra final).
3. Em **Personal Access Token**, cole o PAT emitido no Passo 1.
4. Em **Secret HMAC / Cabeçalho `x-wally-token`**, cole um segredo aleatório de 32 bytes (`openssl rand -hex 32`).
5. Clique em **Salvar conector**. Os segredos são selados no cofre `AES-256-GCM` em modo *write-only* e nunca retornam em chamadas `GET`.
6. No campo de verificação ao vivo do cartão, digite `MeuProjeto/api-pagamentos` e clique em **Testar git ls-remote** para confirmar a autenticação `Authorization: Basic base64(:<PAT>)` e a contagem de refs remotas.

Para provisionar e validar o mesmo conector via terminal:

```bash
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/azuredevops \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "base_url": "https://dev.azure.com/sua-org",
    "token": "SEU_PAT_AZURE_CODE_READ_AND_STATUS",
    "webhook_secret": "SEGREDO_SERVICE_HOOK_32_BYTES"
  }'

curl -fsS -X POST http://127.0.0.1:8390/api/v1/integrations/azuredevops/test \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"repo": "MeuProjeto/api-pagamentos"}'
```

| Sintoma no Teste | Causa Provável e Correção |
| :--- | :--- |
| `401` / `Authentication failed` | Confirme que o PAT pertence à organização `sua-org`, não expirou e possui o escopo `Code (Read)` ou `Code (Read & Status)`. |
| `Repository not found` | Use `Projeto/Repositorio` sem `/_git/` e sem sufixo `.git`. Se a URL base já contiver o projeto, passe apenas `Repositorio`. |
| Erro de certificado TLS | Em Azure DevOps Server on-premises com CA privada, instale o certificado raiz da CA no host/container do Wally West. |

## Passo 3: Criar a Pipeline com Checkout Raso no Studio

1. Abra **Nova pipeline** (`#/pipelines/new`), defina o nome `api-pagamentos-ci` e selecione `Azure DevOps` no vínculo SCM com o repositório `MeuProjeto/api-pagamentos`.
2. No Inspector do step inicial, abra **Opções avançadas do step**, escolha o conector `Azure DevOps`, preencha `MeuProjeto/api-pagamentos` e fixe a branch `main`.
3. Salve a pipeline. No cartão do conector em **Integrações**, copie o endpoint **Auto-roteado** (`/api/v1/webhooks/azuredevops`) ou selecione `api-pagamentos-ci` para copiar a URL direta com `?pipeline_id=<ID>`.

![Configuração do checkout SCM no Inspector do Studio](/docs/img/studio-step-checkout-scm.png "Seleção do conector SCM, repositório e branch de revisão no Inspector do Step")

## Passo 4: Cadastrar Service Hooks (`Code pushed` e `Pull request`)

No projeto do Azure DevOps, acesse `Project Settings > Service hooks > Create subscription`, selecione **Web Hooks**, escolha o evento **`Code pushed`** (repita para **`Pull request created`** e **`Pull request updated`** se usar `on.merge_request`) e preencha a ação HTTP:

| Campo no Service Hook | Valor Recomendado |
| :--- | :--- |
| **URL** | `https://wally.sua-org.interno/api/v1/webhooks/azuredevops` (auto-roteado por `Projeto/Repositório`) ou com `?pipeline_id=<ID_DA_PIPELINE>` |
| **HTTP headers** *(recomendado)* | `x-wally-token: <webhook_secret>` |
| **Basic authentication username** *(alternativa)* | `wally` (qualquer identificador não vazio; o motor valida a senha) |
| **Basic authentication password** *(alternativa)* | O mesmo `webhook_secret` gravado no conector Azure DevOps |

> [!NOTE]
> `WallyWest.Router` valida em tempo constante três mecanismos para o provedor `azuredevops`: cabeçalho `x-wally-token`, assinatura `X-Hub-Signature-256` ou senha de `Authorization: Basic` sob TLS. O classificador `WallyWest.Scm.classify/3` normaliza pushes de branches (`refs/heads/*`), criação de tags (`refs/tags/*` -> `on.tag`) e Pull Requests (`git.pullrequest.created` / `updated` -> `on.merge_request`), bloqueando PRs originados de forks externos (`resource.forkSource`) com resposta `202 FORK_MR_BLOCKED`.

## Passo 5: Inspecionar a Execução e os Logs Forenses

Envie um commit para a branch monitorada ou abra um Pull Request interno no Azure Repos. Em **Execuções** (`#/jobs`), a run aparece imediatamente com o SHA do commit, o grafo DAG em tempo real e o status publicado de volta no Azure DevOps.

![Execução DAG acionada por webhook com logs forenses](/docs/img/execucoes-dag-e-logs-forenses.png "Inspeção da execução DAG em tempo real com logs numerados e metadados do gatilho SCM")
