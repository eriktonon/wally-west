---
title: "Configurando o Conector GitHub e Webhooks HMAC"
slug: "conector-github"
sidebar_position: 3
category: "integracoes-e-cofre"
order: 3
version: "0.9.0"
---

# Integrar um repositório GitHub ao Wally West

Este guia leva qualquer pessoa, só pela console web, da pipeline vazia até a primeira execução disparada por um `push` no GitHub. Os nomes dos botões abaixo são os da interface em português (`?v=craft48`). Para ler a console em inglês, abra **Manager** (`#/auth`) ou acrescente `?lang=en` na URL.

![Configuração do conector GitHub e webhook HMAC](/docs/img/integracao-github-config.png "Campos write-only de PAT, webhook secret HMAC-SHA256 e endpoint de disparo GitHub")

## Dois modos complementares: Auto-Sync Outbound (LAN/NAT) e Webhooks Inbound HMAC

O Wally West (`v0.9.0`) opera com o GitHub em **dois modos complementares** que podem coexistir na mesma pipeline sem duplicar execuções:

1. **Auto-Sync Outbound (`WallyWest.ScmPoller`, padrão `25 s` via `WALLY_SCM_POLL_SECONDS`)**: funciona imediatamente atrás de **LAN privada, CGNAT ou workstation local (`127.0.0.1` / RFC1918)** sem abrir portas de entrada no firewall e sem exigir túnel ou proxy HTTPS público. A cada ciclo, o watcher consulta as branches monitoradas de pipelines vinculadas ao GitHub enviando `If-None-Match` (`ETag` -> `304 Not Modified`, **custo zero de rate-limit na API do GitHub** em ticks sem commits novos), registra baseline silencioso no boot sem tempestade retroativa (sincronizando `.wally.json` no primeiro avistamento de pipelines `origin=git`) e deduplica `{pipeline_id, sha}` contra runs já disparadas. Defina `WALLY_SCM_POLL_SECONDS=0` apenas se quiser desativar o polling outbound.
2. **Webhooks Inbound HMAC (`POST /api/v1/webhooks/github`)**: entrega instantânea orientada a eventos para `push`, `Pull requests` (com bloqueio padrão de forks `202 FORK_MR_BLOCKED`) e `tags` quando a instância possui uma URL HTTPS alcançável pelo GitHub.com ou pelo GitHub Enterprise Server (incluindo webhook único em nível de Organização sem `?pipeline_id=`).

## O que você precisa antes de começar

1. Wally West em execução, com a console aberta em `http://127.0.0.1:8390` (ou no endereço da sua instalação).
2. Um repositório no GitHub.com ou no GitHub Enterprise Server.
3. Permissão para criar um Fine-Grained Personal Access Token de leitura (`Contents: Read-only`).
4. *(Opcional, apenas para o Modo 2 — Webhooks Inbound)*: uma URL HTTPS do Wally alcançável pelo GitHub e permissão para cadastrar webhook no repositório ou na organização. Se a sua instância roda em LAN privada/NAT sem URL pública, pule os Passos 5 e 6: o **Auto-Sync Outbound (`25 s`)** já detecta pushes em `github.com` automaticamente após vincular a pipeline no Passo 4.

## Passo 1 — Criar um Fine-Grained Personal Access Token

Use um **Fine-Grained Personal Access Token**. Evite o token clássico `ghp_` com escopo global `repo`.

1. No GitHub, abra `Settings > Developer settings > Personal access tokens > Fine-grained tokens` e clique em `Generate new token`.
2. Em `Resource owner`, escolha a conta ou a organização dona do repositório.
3. Em `Repository access`, marque `Only select repositories` e selecione só os repositórios que o Wally deve clonar.
4. Em `Repository permissions`, conceda **`Contents: Read-only`**. O GitHub marca `Metadata: Read-only` sozinho. Nenhuma permissão de escrita é necessária.
5. Gere o token (`github_pat_...`) e copie-o. Ele não aparece de novo.

Durante o checkout e a leitura GitOps, o Wally autentica o Git com `Authorization: Basic base64(x-access-token:<token>)` sem colocar o token na URL. Por postura estrita de privilégio mínimo (**`Contents: Read-only`**), o motor nunca faz `git push` nem grava commits em nome do usuário: no onboarding GitOps (`origin=git`), você modela ou baixa o `.wally.json` no Studio pelo menu **`Arquivo .wally.json ▾`**, faz commit/push pelo seu fluxo normal de Git e clica em **`Sincronizar do Git`** (`POST /api/v1/pipelines/:id/sync`) ou aguarda o auto-sync outbound.

## Passo 2 — Gravar o conector GitHub

O Studio só habilita **GitHub** em **`Vínculo Git (opcional)`** e em **Conector SCM** depois que o conector está salvo.

1. Clique em **Integrações**.
2. Clique no cartão **GitHub**.
3. Confira **URL base**. No GitHub.com o valor padrão é `https://github.com`. No Enterprise, informe a origem, por exemplo `https://github.exemplo.interno`, sem barra no final.
4. Em **Token de acesso pessoal (somente gravação)**, cole o `github_pat_...`.
5. Em **Segredo do webhook (somente gravação)**, cole um segredo aleatório. Gere um com `openssl rand -hex 32`.
6. Clique em **Salvar conector**. Os campos de segredo voltam a ficar mascarados. A API não devolve o valor gravado.

![Conector GitHub preenchido na console](/docs/img/github-ui-02-conector.png "Cartão GitHub com URL base, token e segredo do webhook")

## Passo 3 — Testar a leitura do repositório

1. No mesmo cartão GitHub, informe o repositório de teste, por exemplo `sua-org/seu-servico`.
2. Clique em **Testar git ls-remote**.
3. Espere o selo de sucesso. A console mostra que a conexão foi verificada e quantas branches o remoto devolveu.

![Teste git ls-remote do conector GitHub](/docs/img/github-ui-03-teste.png "Selo de sucesso do teste git ls-remote no cartão GitHub")

Se o teste falhar:

| Sintoma | O que conferir |
| :--- | :--- |
| Token recusado | O PAT tem `Contents: Read-only` e inclui esse repositório. |
| Repositório não encontrado | O caminho é `org/nome`, sem `.git` e sem URL completa. |
| Falha de TLS | No Enterprise com CA interna, a CA precisa estar no trust store da máquina do Wally. |
| URL base errada | GitHub.com usa `https://github.com`. Enterprise usa a origem da instalação. |

## Passo 4 — Criar e vincular a pipeline no Studio

1. Clique em **Nova pipeline** (`#/pipelines/new`).
2. Em **Nome da pipeline**, informe um nome estável, por exemplo `github-demo`.
3. Em **`Vínculo Git (opcional)`**, escolha **`GitHub`**. O Studio expande os campos de vínculo:
   - **Repositório vinculado (`owner/repo`)**: digite `sua-org/seu-servico` (sem `.git`) ou clique no botão **`Catálogo`** para selecionar o repositório e carregar um `.wally.json` existente.
   - **Caminho do manifesto (`file_path`)**: mantenha `.wally.json` (ou informe um caminho de monorepo como `apps/api/.wally.json`).
   - **Origem de governança (`origin`)**: mantenha `origin=studio` para editar visualmente na console ou escolha `origin=git` quando `.wally.json` já estiver commitado na branch padrão.
4. Na gaveta colapsável **`Gatilhos, Agenda & Webhooks`** (que já mostra as pílulas `Branch: main` e `Auto-sync Git (25s)` quando recolhida), abra se quiser customizar **Filtro de branches (webhook / auto-sync)** (ex.: `main`).
5. Clique no card do step inicial para focar o **Inspector do Step**, defina **Comandos shell** (um comando por linha, por exemplo `git rev-parse --short HEAD`) e expanda a gaveta **`Opções avançadas do step`** para preencher o checkout caso ainda não tenha vindo do catálogo:
   - **Conector SCM (source opcional):** `GitHub`
   - **Repositório SCM:** `sua-org/seu-servico` (sem `.git`)
   - **Branch / Tag / Commit:** `main`
6. Clique em **Criar pipeline**. Com o vínculo salvo, o watcher outbound `WallyWest.ScmPoller` já estabelece o baseline da branch e passa a disparar runs automaticamente a cada novo `git push` (mesmo em LAN/NAT sem webhook configurado).

![Pipeline GitHub montada no Studio](/docs/img/github-ui-01-criar-pipeline.png "Studio com checkout GitHub, repositório e branch main")

> [!NOTE]
> Não use `HEAD` nem `..` na revisão. Informe a branch (`main`), a tag (`v1.0.0`) ou o SHA completo.

## Passo 5 — Copiar a URL do webhook (opcional para instâncias com HTTPS público)

Se a sua instância possui URL HTTPS acessível pelo GitHub e você deseja entrega instantânea de `push`, `Pull requests` e `tags` além do auto-sync de `25 s`:

1. Volte em **Integrações**, abra o cartão **GitHub** e, no seletor **Pipeline**, escolha a pipeline criada no passo 4.
2. Clique em **Copiar URL**.

![URL do webhook GitHub com o pipeline_id](/docs/img/github-ui-04-copiar-url.png "Endpoint do webhook GitHub com a pipeline selecionada")
3. A URL direcionada tem o formato:

```text
https://<host-publico-do-wally>/api/v1/webhooks/github?pipeline_id=<ID_DA_PIPELINE>
```

Em **Editar pipeline** (`#/pipelines/<id>/edit`), basta expandir a gaveta **`Gatilhos, Agenda & Webhooks`** para copiar tanto a URL **Auto-roteado** (**Copiar URL auto**) quanto a URL **Direto desta pipeline** (**Copiar endpoint**).

## Passo 6 — Cadastrar o webhook no GitHub (opcional)

No repositório GitHub, abra `Settings > Webhooks > Add webhook` e preencha:

| Campo no GitHub | Valor |
| :--- | :--- |
| **Payload URL** | A URL copiada no passo 5 |
| **Content type** | **`application/json`**. `application/x-www-form-urlencoded` é rejeitado |
| **Secret** | O mesmo segredo gravado no conector GitHub |
| **SSL verification** | Ative quando a URL for HTTPS com certificado válido |
| **Which events** | `Just the push event`. Se a pipeline declarar `on`, marque também `Pull requests` e `Create` para tags |

Salve o webhook. O GitHub envia um evento `ping` na criação. O Wally responde **202** e não cria execução. Isso é esperado.

## Passo 7 — Disparar com um push e conferir a execução

1. Faça um `push` na branch filtrada, por exemplo `main`.
2. Em **LAN/NAT (Auto-Sync Outbound)**, aguarde até `25 s` (`WALLY_SCM_POLL_SECONDS`) para o `WallyWest.ScmPoller` detectar o novo SHA. Se você também cadastrou o **Webhook Inbound**, confira **Recent Deliveries** no GitHub (uma entrega aceita retorna **201**).
3. Na console do Wally, abra **Execuções**.
4. Abra a execução da pipeline. O step de checkout deve clonar o commit do push e os comandos devem terminar.

![Execução disparada pelo webhook GitHub](/docs/img/github-ui-05-execucao.png "Execução concluída após o push no GitHub")

O Wally lê os bytes exatos do corpo HTTP e confere `HMAC-SHA256(secret, raw_body)` com o cabeçalho `X-Hub-Signature-256: sha256=<hex>`. Assinatura ausente ou diferente devolve **401**. Evento fora do filtro devolve **202** sem criar execução. Delete de branch (`after` só com zeros) também é ignorado.

## Conferência rápida

- O conector GitHub está salvo e o `git ls-remote` passou.
- A pipeline existe e o step aponta para `github` + `org/repo` + `main`.
- A URL do webhook contém o `pipeline_id` dessa pipeline.
- O secret do GitHub é o mesmo do cofre.
- O `Content type` é `application/json`.
- O push em `main` aparece em **Execuções**.

## Se algo não disparar

1. Confirme que o GitHub alcança o host da Payload URL.
2. Confirme o `pipeline_id` na URL.
3. Confirme o filtro de branches da pipeline.
4. Abra **Recent Deliveries** e leia o código HTTP: `401` é assinatura, `404` é pipeline inexistente, `202` é evento ignorado, `201` é execução criada.
5. Abra o log do step. `CONNECTOR_NOT_CONFIGURED` significa que o conector GitHub ainda não tem URL e token.

Opcionalmente, a mesma configuração pode ser feita pela API. A console é suficiente para o fluxo acima.

```bash
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/github \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "token": "github_pat_SEU_FINE_GRAINED_TOKEN",
    "webhook_secret": "SEGREDO_HMAC_32_BYTES_HEX"
  }'
```

## GitOps `origin=git`, Sync Sob Demanda (`/sync`), Monorepos e Webhook Único de Organização

Além do auto-sync outbound `ETag`/`304` e do disparo direcionado por `?pipeline_id=`, a `v0.9.0` entrega operação GitOps completa para o GitHub mantendo o PAT estritamente **`Contents: Read-only`**:

1. **Onboarding `Contents: Read-only` e Sync Sob Demanda (`POST /api/v1/pipelines/:id/sync`)**: exporte ou copie a definição no Studio pelo menu **`Arquivo .wally.json ▾`** (**`Baixar .wally.json`** ou **`Copiar JSON`**), faça commit e `git push` no repositório e clique em **`Sincronizar do Git`** no banner GitOps do Studio (ou chame `POST /api/v1/pipelines/:id/sync` com `{"ref": "main"}` opcional) para atualizar a DAG imediatamente sem precisar criar um commit artificial. Se o manifesto ainda não existir ou tiver erro contratual, a API retorna `422 PIPELINE_FILE_MISSING`, `PIPELINE_FILE_INVALID` ou `PIPELINE_FILE_TOO_LARGE` (`> 1 MiB`).
2. **Catálogo de repositórios e leitura JSONC**: consulte repositórios acessíveis pelo PAT em `GET /api/v1/integrations/github/repos?search=<termo>&page=1` e inspecione arquivos `.wally.json` (com suporte a comentários JSONC e `$schema`) em `GET /api/v1/integrations/github/file?repo=sua-org/monorepo&path=apps/api/.wally.json&ref=main` (ou escolha `GitHub` em **`Vínculo Git (opcional)`** e clique em **`Catálogo`** no Studio `#/pipelines/new`).
3. **GitOps `origin=git` e Monorepos (`file_path` + `on.paths`)**: vincule múltiplas pipelines ao mesmo repositório GitHub sem `409 BIND_CONFLICT` informando `file_path` distintos (`.wally.json`, `<subpasta>/.wally.json` ou `.wally/<nome>.json`) e filtre caminhos alterados no commit com `on.paths`:

```bash
curl -fsS -X POST "http://127.0.0.1:8390/api/v1/pipelines/${PIPELINE_API_ID}/bind" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "origin": "git",
    "provider": "github",
    "repo": "sua-org/monorepo",
    "file_path": "apps/api/.wally.json"
  }'

# Sincronizar o manifesto remoto sob demanda sem exigir novo git push
curl -fsS -X POST "http://127.0.0.1:8390/api/v1/pipelines/${PIPELINE_API_ID}/sync" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{}'
```

4. **Um único Webhook de Organização para 50+ repositórios**: quando houver URL HTTPS pública, cadastre o webhook diretamente nas configurações da **Organização GitHub** apontando para `https://<host-publico-do-wally>/api/v1/webhooks/github` **sem `?pipeline_id=`**. O Wally valida o HMAC-SHA256, identifica `repository.full_name` no payload, avalia `branches` / `on` / `on.paths` e dispara automaticamente apenas as pipelines vinculadas (`202 NO_MATCHING_PIPELINE` para repositórios não vinculados; Pull Requests de forks externos recebem `202 FORK_MR_BLOCKED`).
5. **Commit Status no GitHub (`WALLY_GITHUB_STATUS_TOKEN`)**: para publicar automaticamente o check `wally-west/<nome-da-pipeline>` (`pending`, `success`, `failure`, `error`) nos commits e Pull Requests, defina um Fine-Grained PAT dedicado com permissão `Commit statuses: Read and write` em `WALLY_GITHUB_STATUS_TOKEN` junto de `WALLY_PUBLIC_URL`.
