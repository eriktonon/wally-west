---
title: "Pipeline-as-Code com .wally.json, Catálogo GitLab e Webhook"
slug: "pipeline-as-code-catalogo-webhook"
sidebar_position: 7
category: "guia-de-steps-e-dag"
order: 7
version: "0.9.0"
---

# Pipeline-as-Code com `.wally.json`, Catálogo GitLab e Webhook

O arquivo `.wally.json` (na raiz do repositório ou em caminhos customizados de monorepo como `apps/api/.wally.json` ou `.wally/api.json`) descreve a esteira no mesmo contrato da API `/api/v1/pipelines`: `name`, `steps`, `env`, `branches`, `on` e, se houver agenda, `every_seconds` ou `schedule`. O motor aceita **JSONC cru** (comentários `//` e `/* */`, além de vírgulas finais, mesmo sob `Content-Type: application/json`), rejeita chaves desconhecidas com `422 UNKNOWN_PIPELINE_FIELD` / `422 UNKNOWN_STEP_FIELD` (preservando extensões `x_*`) e serve o schema oficial em `GET /schema/wally.schema.json` para autocomplete no VS Code.

Este guia registra o uso de JSONC/`$schema`, GitOps Multi-Forge (`origin=git` em **GitLab e GitHub** com sync sob demanda `/api/v1/pipelines/:id/sync` e auto-sync outbound `WallyWest.ScmPoller` em LAN/NAT), suporte a monorepos (`file_path` + `on.paths`), webhooks auto-roteados de grupo/organização e o fluxo completo de um serviço de produção (`acme/billing-service`).

## O que entra no `.wally.json`

Cada step precisa de `key` (`^[a-z0-9][a-z0-9_-]{0,63}$`), `name` e, salvo gate ou `uses`, pelo menos um comando. Campos úteis:

| Campo | Função |
| :--- | :--- |
| `$schema` | URL do JSON Schema Draft 2020-12 (`"http://127.0.0.1:8390/schema/wally.schema.json"`) para validação e autocomplete no VS Code (ignorado no `definition_hash`). |
| `env` | Mapa `{"CHAVE": "valor"}` na raiz da pipeline ou no step (`pipeline.env < step.env < trigger.env / parameters < segredos do cofre`). |
| `needs` | Dependências do DAG. Steps sem `needs` formam o estágio raiz. |
| `image` | Tag OCI. Em ambientes Linux isolados use Podman rootless ou Compose `--profile oci-dind`. Sem `image`, o comando roda como `wally-step`. |
| `source` | Checkout SCM (`provider`, `repo`, `revision`) antes dos comandos. Em webhooks multi-repositório, apenas steps do mesmo `(provider, repo)` recebem o SHA do evento. |
| `paths` | Artefatos regulares exportados para `$WALLY_ARTIFACTS/<step_key>/`. |
| `approval` | Gate manual. Com `true`, `commands` fica vazio e o job nasce em `waiting_approval`. O objeto `{roles, forbid_trigger_author, timeout_minutes}` também implica gate e restringe quem delibera. |
| `timeout_seconds` | Entre `10` e o teto efetivo (`3600` por padrão; `WALLY_MAX_STEP_TIMEOUT` pode subir até `86400`). |
| `max_log_bytes` | Opcional. Inteiro `>= 1024` e `<=` `WALLY_MAX_LOG_BYTES`. Ausente: usa o teto global. |
| `branches` | Filtro de webhook. No exemplo: `["main"]`. Sem `on`, só vale para push. |
| `on` | Filtro aditivo: `{"push":["main"],"merge_request":["*"],"tag":["v*"],"paths":["apps/api/**"]}`. `on.paths` dispara apenas quando commits do push tocam ao menos um glob listado. `on.pipeline` encadeia pipelines. |
| `schedule` | Cron de 5 campos com fuso. Ex.: `{"cron":"0 2 * * 1-5","timezone":"America/Sao_Paulo"}`. Não combine com `every_seconds`. |
| `keep_runs` | Inteiro 1..200. Ausente: retenção global. A poda desta pipeline não apaga run de outra que ainda cabe na regra dela. |
| `keep_days` | Inteiro 1..365. Ausente: `WALLY_RETENTION_DAYS`. Run ativa não é podada. |
| `acl` | Opcional. `read` e `operate` com até 16 papéis. Sem `acl`, papéis globais. Sem papel de `read`, a pipeline some e o GET devolve `404`. |

Dois detalhes do motor facilitam a escrita dos scripts na `v0.9.0`:

1. **Sessão POSIX `/bin/sh -e` unificada (`exec` e `oci`)**: todos os itens de `commands` de um step rodam dentro da **mesma** sessão `/bin/sh -e`. Variáveis locais, `export`, `cd` e blocos multilinha (`if`/`for`) persistem entre itens do array sem precisar condensar tudo em uma única string, mantendo os cabeçalhos `[cmd i/N] $` e o índice exato de falha no log.
2. No modo OCI o padrão continua `--network=none`. `network: "egress"` (só com `image`) anexa o container a uma rede OCI `--internal` e libera apenas túneis HTTP `CONNECT` autenticados para os destinos de `WALLY_EGRESS_ALLOWLIST` na porta `:443` (ou `host:port` explícito, com verificação TLS SNI); sem isso, `go test` e `cargo test` só fecham se as dependências já estiverem no repositório (`vendor/`). O usuário `wally-step` tem `HOME=/nonexistent`; `npm ci` precisa de `HOME` e `NPM_CONFIG_CACHE` dentro do workspace.

Cada step ganha um diretório próprio. O `web/dist` gerado em `test-web` não aparece em `build-web`. O produtor declara `paths`; o consumidor lê `$WALLY_ARTIFACTS/test-web/billing-web.tar.gz`.

## Criar a pipeline pelo catálogo GitLab ou GitHub e operar Monorepos

Com o conector **GitLab** ou **GitHub** em `configured` (catálogos `GET /api/v1/integrations/gitlab/projects` + `/gitlab/blob` e `GET /api/v1/integrations/github/repos` + `/github/file`):

1. Abra `#/pipelines/new`.
2. Em **`Vínculo Git (opcional)`**, selecione `GitLab` ou `GitHub` para revelar os campos de vínculo e clique no botão **`Catálogo`** ao lado de **Repositório vinculado (`owner/repo`)**.
3. Escolha o projeto no catálogo. O Studio exibe o selo `.wally.json` quando o manifesto já existe na branch padrão (caso ainda não exista no repositório, use o menu **`Arquivo .wally.json ▾`** -> **`Baixar .wally.json`** ou **`Copiar JSON`**, faça commit/push normal via Git mantendo o token SCM estritamente `Contents: Read-only` / `read_repository` e sincronize).
4. Confira **Caminho do manifesto (`file_path`)**, **Origem de governança (`origin`)** e o status `Carregado de <provider>:<org>/<projeto>` com o JSON/JSONC sincronizado.
5. Clique em **Criar pipeline**.

Selecionar o repositório não dispara run e não aprova gate. Você pode iniciar com `origin=studio` ou alternar para `origin=git` em ambos os provedores pelo seletor **Origem de governança (`origin`)** (**Ativar GitOps (`origin=git`)**) ou via `POST /api/v1/pipelines/:id/bind`. Em pipelines `origin=git`, o banner do Studio também exibe **`Sincronizar do Git`** (`POST /api/v1/pipelines/:id/sync`), que busca e aplica o `.wally.json` remoto sob demanda sem exigir commit artificial (`PIPELINE_FILE_MISSING`, `PIPELINE_FILE_INVALID` ou `PIPELINE_FILE_TOO_LARGE` se houver problema no arquivo remoto), enquanto `WallyWest.ScmPoller` (`WALLY_SCM_POLL_SECONDS=25`) monitora novos commits automaticamente via `If-None-Match` (`ETag`/`304`) mesmo atrás de LAN privada/NAT:

```bash
# Bind GitOps em monorepo (múltiplas pipelines no mesmo repo com file_path distintos, sem 409 BIND_CONFLICT)
curl -fsS -X POST "http://127.0.0.1:8390/api/v1/pipelines/${PIPE_API_ID}/bind" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "origin": "git",
    "provider": "github",
    "repo": "acme/monorepo",
    "file_path": "apps/api/.wally.json"
  }'
```

A unicidade de bind é avaliada pela tripla `(provider, repo, file_path)` (caminhos permitidos: `.wally.json`, `<subpasta>/.wally.json` ou `.wally/<nome>.json`; caminhos arbitrários retornam `422 INVALID_PATH`). Com `origin=git`, o webhook busca o arquivo no SHA do evento aplicando três travas contra takeover por branch não mesclada:

1. **Bloqueio de forks (`FORK_MR_BLOCKED`)**: Merge Requests e Pull Requests vindos de forks externos (`source_project_id != target_project_id` no GitLab ou `head.repo != base.repo` no GitHub) são ignorados por padrão com HTTP `202` e `reason: "FORK_MR_BLOCKED"`, sem criar run.
2. **Segredos de branch vedados em `merge_request`**: runs disparadas por `merge_request` nunca recebem segredos que declaram escopo `branches` não vazio (mesmo quando o alvo da MR é `main`) e não gravam entradas no cache de lockfile, evitando exfiltração ou envenenamento antes da revisão humana.
3. **Mutação da definição viva restrita à branch padrão**: um `.wally.json` lido via `origin=git` só atualiza a definição persistida da pipeline e sua agenda cron (`schedule` / `every_seconds`) quando o evento é um `push` direto na `default_branch` do repositório. Eventos de `merge_request`, `tag` ou `push` em outras branches precisam passar primeiro pelo filtro `on`/`branches` da política confiável já gravada no nó e executam apenas como snapshot efêmero (`snapshot_steps`), sem alterar cron, ACL, retenção nem `on.pipeline` da pipeline viva.

No serviço de exemplo a pipeline criada foi `billing-service-ci`, 11 steps, bind `acme/billing-service`, filtro `main`.

## Webhook de push (Direto `?pipeline_id=` ou Auto-Roteado de Grupo / Organização)

O endpoint `POST /api/v1/webhooks/:provider` aceita dois modos de roteamento:

1. **Auto-roteado sem `?pipeline_id=` (`POST /api/v1/webhooks/gitlab` ou `POST /api/v1/webhooks/github`)**: ideal para cadastrar **um único webhook em nível de Grupo GitLab ou Organização GitHub cobrindo 50+ repositórios** (ou múltiplas pipelines de um monorepo). O Wally extrai `(provider, repo)` do payload assinado, localiza todas as pipelines vinculadas àquele repositório, filtra `branches` / `on` / `on.paths` e dispara apenas as pipelines afetadas (`matched_pipelines` e `triggered_count` na resposta `201`; repositórios sem pipeline vinculada retornam `202` com `reason: "NO_MATCHING_PIPELINE"`).
2. **Direcionado por `?pipeline_id=<id>`**: aciona exclusivamente a pipeline informada na query string, ilustrado passo a passo nas capturas abaixo do projeto `acme/web-portal`. A URL real usa o host do Wally na LAN; nas imagens o host aparece como `<host-do-wally>`. O campo **Secret token** fica vazio ou mascarado.

Não use **Test** nesta tela. No GitLab 17 o teste dispara um Push Hook de verdade e pode enfileirar run no Wally. Para conferir entregas antigas, abra **Recent events**.

O Wally compara o header `X-Gitlab-Token` com o `webhook_secret` do conector GitLab e só enfileira se a branch estiver em `branches`. Com `origin=studio`, o motor usa o DAG gravado no DETS. Depois de alterar o `.wally.json` no Git, atualize a pipeline no Studio (ou `PUT /api/v1/pipelines/:id`) antes do próximo push.

### 1. Abrir o projeto no GitLab

Entre no projeto que vai disparar a esteira. No exemplo, `acme / web-portal`.

![Projeto web-portal aberto no GitLab](/docs/img/gitlab-webhook-01-abrir-projeto.png "Passo 1: abrir o projeto no GitLab")

### 2. Settings → Webhooks

No menu esquerdo abra **Settings → Webhooks**. Nesta versão o item fica em **Settings**, ao lado de **Integrations**.

![Settings Webhooks do projeto web-portal](/docs/img/gitlab-webhook-02-settings-webhooks.png "Passo 2: Settings → Webhooks")

### 3. Copiar o `pipeline_id` no Wally

Antes de gravar a URL, pegue o `id` da pipeline.

Em `#/integracoes`, abra o card **GitLab**, escolha a pipeline no seletor e use **Copiar URL**. O `pipeline_id` vai no query string.

![Conector GitLab com seletor de pipeline e URL do webhook](/docs/img/wally-webhook-08-integracoes-pipeline-id.png "Passo 3: copiar a URL com pipeline_id em Integrações")

No Studio (`#/pipelines/<id>/edit`), expanda a gaveta **`Gatilhos, Agenda & Webhooks`** para ver tanto a URL auto-roteada (**Copiar URL auto**) quanto o endpoint direto desta pipeline (**Copiar endpoint**).

![Studio da pipeline web-portal-ci com Copiar endpoint](/docs/img/wally-webhook-09-studio-copiar-endpoint.png "Passo 3: pipeline_id no Studio, botão Copiar endpoint")

### 4. URL do hook

Cole a URL no campo **URL**:

```text
http://<host-do-wally>:8390/api/v1/webhooks/gitlab?pipeline_id=<id>
```

![Campo URL do webhook com host mascarado](/docs/img/gitlab-webhook-03-url-e-secret.png "Passo 4: URL do hook e Secret token vazio")

### 5. Secret token

Em **Secret token**, cole o mesmo `webhook_secret` gravado no conector GitLab do Wally (`#/integracoes`). O GitLab envia esse valor no header `X-Gitlab-Token`. Não grave o secret em print, log ou ticket.

### 6. Trigger: Push events e filtro `main`

Marque só **Push events**. Se a UI tiver filtro de branch, escolha **Wildcard pattern** e informe `main`. O Wally ainda aplica o campo `branches` da pipeline.

![Push events marcado e Wildcard pattern main](/docs/img/gitlab-webhook-04-push-events-main.png "Passo 6: Push events e filtro de branch main")

### 7. SSL verification

No HTTP da LAN, deixe **Enable SSL verification** desmarcado, como está no hook atual. Em proxy TLS público, mantenha a verificação ligada.

![Enable SSL verification desmarcado](/docs/img/gitlab-webhook-05-ssl-desmarcado.png "Passo 7: SSL verification desmarcado no HTTP da LAN")

### 8. Add webhook e lista do hook

Se o hook ainda não existe, clique em **Add webhook**. Se já existe, a lista mostra a URL, **Push events** e **SSL Verification: disabled**. Use **Edit** só para conferir. Não clique em **Delete**.

![Hook cadastrado na lista de Webhooks](/docs/img/gitlab-webhook-06-hook-cadastrado.png "Passo 8: hook já cadastrado na lista")

### 9. Recent events, sem Test

Abra o hook e desça até **Recent events**. Entrega boa aparece como **201** e **Push Hook**. Isso consulta o histórico. Não dispara evento novo.

![Recent events com Push Hook e status 201](/docs/img/gitlab-webhook-07-recent-events.png "Passo 9: Recent events sem clicar em Test")

O push do `.wally.json` de `acme/billing-service` gerou a run `4626945d9c34badeafd15d3ffade86f6` com revisão `1200a82`. Os steps `validate`, `test-api`, `test-agent`, `test-web`, `build-api`, `build-agent`, `build-web` e `security` terminaram `succeeded`. O gate `approve-deploy` ficou `waiting_approval`.

## Caso Prático: CI, gate e deploy em `srv-prod-01`

A DAG espelha a esteira de `acme/billing-service`:

1. `validate`: `docker compose config`, SPEC, OpenAPI e profile (imagem `docker:27.4.1-cli`).
2. `test-api`, `test-agent`, `test-web` em paralelo.
3. `build-api`, `build-agent`, `build-web`.
4. `security`: grep que impede `exec.Command` / SSH na API e IP de laboratório no núcleo.
5. `approve-deploy`: gate manual.
6. `deploy-prod`: backup prévio em `srv-prod-01`, publicação do binário e do console, restart de `billing-api` e nginx. Os segredos `BILLING_DEPLOY_KEY` e `BILLING_KNOWN_HOSTS` entram só nesse step.
7. `smoke-http`: `/healthz` da API e da console.

O GitLab CI de `acme/billing-service` pode permanecer ligado em paralelo durante a migração. Os dois motores não compartilham runner: o GitLab CI valida o mesmo SHA; o Wally executa a DAG com gate.

O deploy em `srv-prod-01` só começa depois da aprovação humana do gate. Enquanto o job estiver `waiting_approval`, a produção atual deve continuar com `/healthz` em 200. Não aprove o gate pela API de automação.

## Checklist curto

- `.wally.json` commitado na branch `main`.
- Pipeline criada pela UI a partir do catálogo, `origin=studio`.
- Webhook GitLab com o `pipeline_id` novo.
- CI verde até o gate.
- Gate intacto (`approved_by` vazio).
- Health da API e da console em `srv-prod-01` em 200.
