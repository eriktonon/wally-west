---
title: "Configurando o Conector Bitbucket"
slug: "conector-bitbucket"
sidebar_position: 5
category: "integracoes-e-cofre"
order: 5
version: "0.9.0"
---

# Configurando o Conector Bitbucket

O conector `bitbucket` conecta workspaces do Bitbucket Cloud (`https://bitbucket.org` para clone Git HTTPS e `https://api.bitbucket.org/2.0` para Build Status API) ou instâncias corporativas do Bitbucket Data Center ao Wally West, habilitando checkout raso autenticado, status de build por commit e webhooks `repo:push` / `pullrequest:*` assinados com HMAC-SHA256.

![Cartão do Conector Bitbucket Cloud conectado na console do Wally West](/docs/img/conector-bitbucket-pt.png "Conector Bitbucket Cloud com URL https://api.bitbucket.org/2.0, Repository Access Token, Secret HMAC X-Hub-Signature e teste git ls-remote verificado")

## Passo 1: Emitir um Repository ou Workspace Access Token

No Bitbucket Cloud, utilize um **Repository Access Token** ou **Workspace Access Token**, evitando App Passwords atreladas à conta pessoal de um desenvolvedor:

1. Abra o repositório (ou workspace) no Bitbucket Cloud e navegue até `Repository settings > Security > Access tokens`.
2. Clique em `Create Repository Access Token` e defina o nome `wally-west-runner`.
3. Marque o escopo **`Repositories: Read`** (adicione `Repositories: Write` apenas se a sua política do Bitbucket exigir esse escopo para gravação na API de Commit Build Status; para checkout e webhooks apenas `Read` é necessário).
4. Copie o token gerado (`ATCTT3xFfGN0...`). Durante o `git ls-remote` e o `git fetch --depth 1`, `WallyWest.Scm` monta automaticamente o cabeçalho `Authorization: Basic base64(x-token-auth:<token>)` sem expor credenciais na linha de comando.

> [!NOTE]
> Para **Bitbucket Data Center** on-premises, gere um **HTTP Access Token** com permissão `Project read` / `Repository read` e informe a URL base HTTPS da instância corporativa (por exemplo, `https://bitbucket.sua-org.interno/scm`).

## Passo 2: Salvar no Cofre AES-256-GCM e Testar `git ls-remote`

1. Na console do Wally West, abra **Integrações** (`#/integracoes`) e clique no cartão **Bitbucket**.
2. Confira a **URL Base / API** (`https://api.bitbucket.org/2.0` para Bitbucket Cloud, ou deixe em branco para usar os padrões oficiais do Bitbucket Cloud).
3. Em **Repository / Workspace Access Token**, cole o token emitido no Passo 1.
4. Em **Secret HMAC do Webhook (`X-Hub-Signature`)**, informe um segredo aleatório de 32 bytes (`openssl rand -hex 32`).
5. Clique em **Salvar conector**.
6. Digite `meu-workspace/servico-core` na barra de teste do cartão e clique em **Testar git ls-remote** para validar o acesso de leitura e a listagem de refs.

Para automatizar o cadastro e o teste via API REST:

```bash
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/bitbucket \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "base_url": "https://bitbucket.org",
    "token": "ATCTT3xFfGN0_SEU_REPOSITORY_ACCESS_TOKEN",
    "webhook_secret": "SEGREDO_HMAC_BITBUCKET_32_BYTES"
  }'

curl -fsS -X POST http://127.0.0.1:8390/api/v1/integrations/bitbucket/test \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"repo": "meu-workspace/servico-core"}'
```

| Sintoma no Teste | Causa Provável e Correção |
| :--- | :--- |
| `401` / `Invalid credentials` | Confirme que você usou um Repository/Workspace Access Token (autenticado com `x-token-auth`) com escopo `Repositories: Read` ativo. |
| `Repository not found` | Informe `workspace/repositorio` em letras minúsculas, sem `https://bitbucket.org/` e sem `.git`. |
| `403` em Webhook `X-Hub-Signature` | O campo `Secret` no webhook do Bitbucket precisa coincidir byte a byte com o `webhook_secret` salvo no cofre do Wally. |

## Passo 3: Vincular o Checkout Bitbucket na Pipeline

1. Acesse **Nova pipeline** (`#/pipelines/new`), nomeie a pipeline `servico-core-ci` e vincule o conector `Bitbucket` ao repositório `meu-workspace/servico-core`.
2. No Inspector do step inicial, expanda **Opções avançadas do step**, selecione `Bitbucket`, informe `meu-workspace/servico-core` e defina a branch `main`.
3. Salve a pipeline e copie o endpoint **Auto-roteado** (`/api/v1/webhooks/bitbucket`) ou a URL direta com `?pipeline_id=<ID>` no cartão **Bitbucket** em **Integrações**.

![Configuração de checkout SCM no Studio de Pipelines](/docs/img/studio-step-checkout-scm.png "Configuração do conector SCM, repositório e revisão no Inspector do Step")

## Passo 4: Cadastrar o Webhook Assinado (`X-Hub-Signature`) no Bitbucket

No repositório do Bitbucket, abra `Repository settings > Workflow > Webhooks > Add webhook` e configure:

| Campo no Bitbucket | Valor Recomendado |
| :--- | :--- |
| **Title** | `Wally West DAG Trigger` |
| **URL** | `https://wally.sua-org.interno/api/v1/webhooks/bitbucket` (auto-roteado por `workspace/repo`) ou com `?pipeline_id=<ID_DA_PIPELINE>` |
| **Secret** | O mesmo `webhook_secret` gravado no conector Bitbucket |
| **Triggers** | `Repository > Push` (`repo:push`) e, se desejar validação de PRs, `Pull Request > Created` e `Updated` (`pullrequest:created`, `pullrequest:updated`) |

A cada evento, o Bitbucket assina o corpo JSON bruto com HMAC-SHA256 e envia o digest no cabeçalho `X-Hub-Signature` (`sha256=<hex>`). `WallyWest.Router` confere a assinatura em tempo constante antes do parse e `WallyWest.Scm.classify/3` roteia pushes de branches, tags (`on.tag`) e Pull Requests (`on.merge_request`), recusando PRs originados de forks externos com `202 FORK_MR_BLOCKED`.

## Passo 5: Verificar a Execução DAG e o Build Status

Faça um `git push` para a branch configurada. Abra **Execuções** (`#/jobs`) para acompanhar a progressão dos steps em tempo real, auditar os logs forenses e conferir o Build Status reportado ao commit no Bitbucket.

![Grafo DAG em execução e logs forenses numerados](/docs/img/execucoes-dag-e-logs-forenses.png "Execução DAG disparada por webhook com visualização de logs forenses por step")
