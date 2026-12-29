---
title: "Configurando o Conector GitLab (Cloud e Self-Hosted)"
slug: "conector-gitlab"
sidebar_position: 2
category: "integracoes-e-cofre"
order: 2
version: "0.9.0"
---

# Integrar um repositório GitLab ao Wally West

Este guia leva qualquer pessoa, só pela console web, da pipeline vazia até a primeira execução disparada por um `push` no GitLab. Os nomes dos botões abaixo são os da interface em português (`?v=craft48`). Para ler a console em inglês, abra **Manager** (`#/auth`) ou acrescente `?lang=en` na URL.

![Configuração e teste de conexão do conector GitLab](/docs/img/integracao-gitlab-teste.png "Painel write-only do GitLab com validação de conectividade git ls-remote")

## O que você precisa antes de começar

1. Wally West em execução, com a console aberta.
2. Um projeto no GitLab.com ou em um GitLab Self-Hosted.
3. Permissão de Maintainer (ou equivalente) para criar um Access Token com escopo `read_repository`.
4. **Modo de disparo**:
   - **Auto-Sync Outbound (`WallyWest.ScmPoller`, `WALLY_SCM_POLL_SECONDS=25`)**: funciona imediatamente atrás de LAN privada/NAT ou `127.0.0.1` sem abrir portas de entrada, monitorando branches vinculadas com `If-None-Match` (`ETag`/`304`), baseline seguro no boot e deduplicação `{pipeline_id, sha}`.
   - **Webhooks Inbound (`POST /api/v1/webhooks/gitlab`)**: entrega instantânea de `push`, `merge_request` e `tag` quando o GitLab alcança o endereço HTTP/HTTPS do Wally (exige o mesmo `webhook_secret` gravado nos dois lados).

## Passo 1 — Criar um Access Token com escopo mínimo

1. No projeto GitLab, abra `Settings > Access Tokens`.
2. Crie um token chamado `wally-west-reader`.
3. Papel: `Reporter`, ou `Developer` se a branch for protegida.
4. Marque só o escopo **`read_repository`**.
5. Copie o token (`glpat-...`). Ele não aparece de novo.

O Wally usa esse token estritamente em modo leitura (`git ls-remote`, `git fetch --depth 1` e leitura remota de `.wally.json`), com `Authorization: Basic base64(oauth2:<token>)`, sem fazer `git push` em nome do usuário.

## Passo 2 — Gravar o conector GitLab

O Studio só habilita **GitLab** em **`Vínculo Git (opcional)`** e em **Conector SCM** depois que o conector está salvo.

1. Clique em **Integrações**.
2. Clique no cartão **GitLab**.
3. Em **URL base**, informe `https://gitlab.com` ou a origem da instância privada, por exemplo `https://gitlab.exemplo.interno`.
4. Em **Token de acesso pessoal (somente gravação)**, cole o `glpat-...`.
5. Em **Segredo do webhook (somente gravação)**, cole um segredo aleatório (`openssl rand -hex 32`).
6. Clique em **Salvar conector**.

![Conector GitLab preenchido na console](/docs/img/gitlab-ui-02-conector.png "Cartão GitLab com URL base, token e segredo do webhook")

## Passo 3 — Testar a leitura do repositório

1. Informe o repositório de teste, por exemplo `grupo/projeto`.
2. Clique em **Testar git ls-remote**.
3. Espere o selo de sucesso.

![Teste git ls-remote do conector GitLab](/docs/img/gitlab-ui-03-teste.png "Selo de sucesso do teste git ls-remote no cartão GitLab")

Se o teste falhar:

| Sintoma | O que conferir |
| :--- | :--- |
| Token recusado | O token tem `read_repository` e o papel alcança o projeto. |
| Repositório não encontrado | O caminho é `grupo/projeto`, sem `.git`. |
| Falha de TLS | No Self-Hosted com CA interna, a CA precisa estar no trust store da máquina do Wally. |
| URL base vazia | O GitLab não tem URL padrão. Informe `https://gitlab.com` ou a origem da instância. |

## Passo 4 — Criar a pipeline na console

1. Clique em **Nova pipeline** (`#/pipelines/new`).
2. Em **Nome da pipeline**, informe um nome estável, por exemplo `gitlab-demo`.
3. Em **`Vínculo Git (opcional)`**, selecione **`GitLab`** para expandir os controles de vínculo, informe `grupo/projeto` em **Repositório vinculado (`owner/repo`)** (ou clique no botão **`Catálogo`** para selecionar o projeto e carregar `.wally.json`), confira **Caminho do manifesto (`file_path`)** e escolha **Origem de governança (`origin`)** (`origin=studio` ou `origin=git`).
4. Na gaveta colapsável **`Gatilhos, Agenda & Webhooks`** (que exibe as pílulas `Branch: main` e `Auto-sync Git (25s)` quando recolhida), abra se quiser ajustar **Filtro de branches (webhook / auto-sync)**, por exemplo `main`.
5. Clique no step padrão, preencha **Comandos shell** (um comando por linha, por exemplo `git rev-parse --short HEAD`) e expanda a gaveta **`Opções avançadas do step`** no Inspector para revisar:
   - **Conector SCM (source opcional):** `GitLab`
   - **Repositório SCM:** `grupo/projeto` (ou selecione via catálogo)
   - **Branch / Tag / Commit:** `main`
6. Clique em **Criar pipeline**. Se a console mostrar `BIND_CONFLICT`, o par `(repo, file_path)` já está ligado a outra pipeline: use um `file_path` distinto de monorepo ou remova o vínculo anterior.

![Pipeline GitLab montada no Studio](/docs/img/gitlab-ui-01-criar-pipeline.png "Studio com checkout GitLab, repositório e branch main")

Para onboarding GitOps (`origin=git`) preservando escopo `read_repository`, use o menu **`Arquivo .wally.json ▾`** (**`Baixar .wally.json`** ou **`Copiar JSON`**), faça commit/push no GitLab e clique em **`Sincronizar do Git`** (`POST /api/v1/pipelines/:id/sync`) para atualizar a DAG sob demanda sem exigir commit extra.

## Passo 5 — Copiar a URL do webhook

1. Volte em **Integrações**, abra o cartão **GitLab** e, no seletor **Pipeline**, escolha a pipeline criada no passo 4.
2. Clique em **Copiar URL**.

![URL do webhook GitLab com o pipeline_id](/docs/img/gitlab-ui-04-copiar-url.png "Endpoint do webhook GitLab com a pipeline selecionada")
3. A URL tem o formato:

```text
https://<host-publico-do-wally>/api/v1/webhooks/gitlab?pipeline_id=<ID_DA_PIPELINE>
```

![Seletor de pipeline no conector GitLab](/docs/img/wally-webhook-08-integracoes-pipeline-id.png "Copiar pipeline_id em Integrações")

Em **Editar pipeline** (`#/pipelines/<id>/edit`), expanda a gaveta **`Gatilhos, Agenda & Webhooks`** para copiar a URL **Auto-roteado** (**Copiar URL auto**, ideal para um único webhook de Grupo GitLab sem `?pipeline_id=`) ou a URL **Direto desta pipeline** (**Copiar endpoint**).

![Studio com Copiar endpoint](/docs/img/wally-webhook-09-studio-copiar-endpoint.png "Copiar endpoint no Studio")

## Passo 6 — Cadastrar o webhook no GitLab

1. Abra o projeto no GitLab.

![Projeto aberto no GitLab](/docs/img/gitlab-webhook-01-abrir-projeto.png "Abrir o projeto no GitLab")

2. Vá em **Settings → Webhooks**.

![Settings Webhooks](/docs/img/gitlab-webhook-02-settings-webhooks.png "Settings → Webhooks")

3. Preencha **URL**, **Secret token**, **Push events** e o filtro de branch. Nas imagens o host interno foi trocado por `<host-do-wally>`. O secret não aparece.

![URL e Secret token](/docs/img/gitlab-webhook-03-url-e-secret.png "URL do hook e Secret token")

![Push events e filtro main](/docs/img/gitlab-webhook-04-push-events-main.png "Push events e Wildcard pattern main")

| Campo no GitLab | Valor |
| :--- | :--- |
| **URL** | A URL copiada no passo 5 |
| **Secret token** | O mesmo segredo gravado no conector GitLab |
| **Trigger** | `Push events`. Para merge request e tag, marque também `Merge request events` e `Tag push events` |
| **SSL verification** | Deixe **marcado** quando a URL for HTTPS com certificado válido. Desmarque só em HTTP de laboratório, nunca em produção |

![SSL verification](/docs/img/gitlab-webhook-05-ssl-desmarcado.png "SSL verification: mantenha marcado em HTTPS de produção")

4. Salve o hook. Não use **Test** para conferir a integração: o teste do GitLab dispara um Push Hook e pode enfileirar uma execução.

![Hook cadastrado](/docs/img/gitlab-webhook-06-hook-cadastrado.png "Hook já cadastrado")

## Passo 7 — Disparar com um push e conferir a execução

1. Faça um `push` na branch filtrada, por exemplo `main`.
2. No GitLab, abra o webhook e confira **Recent events**. Uma entrega aceita volta **201**.

![Recent events com status 201](/docs/img/gitlab-webhook-07-recent-events.png "Recent events sem disparar Test")

3. Na console do Wally, abra **Execuções**.
4. Abra a execução. O checkout deve clonar o commit do push e os comandos devem terminar.

![Execução disparada pelo webhook GitLab](/docs/img/gitlab-ui-05-execucao.png "Execução concluída após o push no GitLab")

O GitLab envia `X-Gitlab-Token` e `X-Gitlab-Event`. Token ausente ou diferente devolve **401**. Evento fora do filtro devolve **202** sem criar execução.

- `Push Hook`: a revisão é `checkout_sha` ou `after`. O filtro usa a branch.
- `Merge Request Hook`: a revisão é `object_attributes.last_commit.id`. Ação `close` ou `merge` responde **202**.
- `Tag Push Hook`: o filtro usa o nome da tag. Tag apagada responde **202**.

A execução recebe `WALLY_EVENT` = `push` | `merge_request` | `tag`. Sem o campo `on` na pipeline, só o push dispara. Contrato aditivo:

```json
"on": {"push": ["main"], "merge_request": ["*"], "tag": ["v*"]}
```

## Conferência rápida

- O conector GitLab está salvo e o `git ls-remote` passou.
- A pipeline existe e o step aponta para `gitlab` + `grupo/projeto` + `main`.
- A URL do webhook contém o `pipeline_id` dessa pipeline.
- O secret token do GitLab é o mesmo do cofre.
- O push em `main` aparece em **Execuções**.

## Commit status no GitLab

Com `WALLY_GITLAB_STATUS_TOKEN` preenchido, cada mudança de estado da execução enfileira `POST /api/v4/projects/:id/statuses/:sha`. Esse token é separado do token de leitura. Sem ele, o reporte fica desligado. Falha de status não falha a execução.

Opcionalmente, a mesma configuração do conector pode ser feita pela API. A console é suficiente para o fluxo acima.

```bash
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/gitlab \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "base_url": "https://gitlab.com",
    "token": "glpat-SEU_TOKEN_READ_REPOSITORY",
    "webhook_secret": "SEGREDO_WEBHOOK_32_BYTES_HEX"
  }'
```
