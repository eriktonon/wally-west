---
title: "Introdução e Arquitetura do Wally West"
slug: "introducao-e-arquitetura"
sidebar_position: 1
category: "visao-geral"
order: 1
version: "0.9.0"
---

# Introdução e Arquitetura do Wally West

O Wally West (`v0.9.0`) é um motor self-hosted para execução de pipelines em grafo acíclico direcionado (DAG), construído sobre Elixir 1.18.4 e Erlang/OTP 27.3.4 com servidor HTTP `Bandit`. A mesma release BEAM autocontida opera tanto em nó único (`WALLY_ROLE=all`, dispensando PostgreSQL ou Redis) quanto como plano de controle dedicado (`WALLY_ROLE=controller`) coordenando uma frota horizontal de workers remotos (`WALLY_ROLE=runner`) via HTTP Pull Lease e afinidade `runs_on`. Oferece Pipeline-as-Code (`.wally.json` com auto-sync outbound `WallyWest.ScmPoller` `ETag`/`304` em LAN/NAT e sync sob demanda `/api/v1/pipelines/:id/sync`), **SDK de Plugins CI/CD-First em Camadas** (`WallyWest.PluginHost` em `#/plugins`, **100% desabilitado no Dia 0** com `pin_to_menu: false`, Camada 1 zero-daemon em `sandbox="allow-scripts"` + `MessageChannel` com 3 plugins nativos `priv/bundled-plugins/*.tgz` e Camada 2 out-of-process atrás do gateway `/api/v1/x/<id>/*` com STS Ed25519 e webhooks HMAC), **Servidor MCP e Control Plane Seguro para LLMs** (`#/mcp`, `POST /api/v1/mcp` e `/api/v1/mcp/config` com 14 tools governadas por `WALLY_MCP_MODE` e Segregação de Funções), **Marketplace e Step Actions tipados** (`WALLY_INPUT_*` sem interpolação shell no hub `Modelos & Actions`), execução isolada por usuário POSIX (`wally-step`) ou container OCI efêmero (`image:` com `services` `--internal` e proxy `egress` `:443`/SNI), ACL por pipeline, trilha `audit.jsonl`, IAM Plugável (`Sem o Salus` / `LocalBearer`, `OIDC / JWKS` ou `Salus IAM PQC`), métricas Prometheus e Console Web Ativável em runtime (`WALLY_FRONTEND_ENABLED` e `/api/v1/system/ui`).

![Portal de Documentação integrado ao Wally West](/docs/img/portal-docs-visao-geral.png "Estação #/docs em 3 colunas estilo Docusaurus integrada à console")

## Guia Rápido dos Novos Recursos `v0.9.0`: Plugin SDK CI/CD-First, MCP e Marketplace

Se você acabou de subir ou atualizar o Wally West para a `v0.9.0`, siga os quatro roteiros passo a passo abaixo para operar os novos recursos pela Console Web ou pela CLI `./bin/wally` (no Dia 0 nenhum plugin vem ativo, preservando zero ruído em Pipelines, Execuções e na barra lateral principal):

| Recurso `v0.9.0` | Como Acessar na Console e na CLI | O que Fazer em 3 Passos | Guia Passo a Passo |
| :--- | :--- | :--- | :--- |
| **1. Plugins Nativos CI/CD Sem Daemon (SDK Camada 1)** | `#/plugins` → aba **`Catálogo & Instalados`** · `./bin/wally plugin-packages catalog` | **1)** Abrir `#/plugins` para revisar os 3 pacotes nativos (`artifact-inspector`, `dora-delivery` e `finops-estimator`, todos `disabled` no Dia 0); **2)** Clicar em **`Habilitar`** concedendo as permissões fechadas (`runs:artifacts:read`, `runs:read`, `pipelines:read`) e mantendo `pin_to_menu: false` (ou fixando na barra lateral se desejar); **3)** Inspecionar SARIF/SBOM/Terraform Plan na run, métricas DORA na pipeline ou custos via `#/x/finops-estimator/`. | [SDK de Plugins em Camadas](#/docs/sdk-plugins-acoplamento-codigo) |
| **2. Plugins com Backend HTTP Externo (SDK Camada 2)** | `#/plugins` → **`Catálogo & Instalados`** / **`Desenvolver (SDK)`** · `./bin/wally plugin-packages` | **1)** Empacotar com `./package.sh` (`--backend-url` em LAN/prod) e subir o `.tgz` + SHA-256 em **`+ Instalar pacote`**; **2)** Clicar em **`Habilitar`** revisando permissões, `pipeline_scope` e `backend_ack`; **3)** Copiar `WALLY_PLUGIN_KEY` + `WEBHOOK_SECRET` de uso único para o microsserviço externo atrás do gateway `/api/v1/x/<id>/*`. | [SDK de Plugins em Camadas](#/docs/sdk-plugins-acoplamento-codigo) |
| **3. Servidor MCP & Control Plane para LLMs** | `#/mcp` (**`MCP & IA`**) · `./bin/wally mcp` | **1)** Escolher o anel `WALLY_MCP_MODE` (`read_only`, `author_only` ou `full`) na aba **Governança** e clicar em **`Testar conexão`** (`200 OK · 2025-03-26`); **2)** Copiar o snippet da aba **Conectar clientes** (Claude Code, Cursor, VS Code ou Antigravity); **3)** Criar, validar (`wally_lint_pipeline`), diagnosticar (`wally_diagnose_run`) e operar pipelines sob Segregação de Funções (`SoD`). | [Servidor MCP para LLMs](#/docs/servidor-mcp-controle-llms) |
| **4. Marketplace Offline-First e Step Actions Tipados** | `#/pipelines` ou `#/pipelines/new` → **`Modelos & Actions`** · `./bin/wally marketplace` / `wally actions` | **1)** Clicar em **`Modelos & Actions`** para escolher um dos 6 blueprints (`EKS`, `AKS`, `Node`, `Rust`, `Go`, `SecOps`); **2)** Abrir no Studio ou instanciar em 1 clique; **3)** Reusar os 6 Step Actions (`uses: nome@1` com `WALLY_INPUT_*` sem interpolação shell). | [Marketplace e Step Actions](#/docs/marketplace-e-step-actions) |

## Propósito e Escopo da v0.9.0

Equipes que operam servidores dedicados, plataformas internas de engenharia (como portais ADP) ou redes corporativas isoladas frequentemente enfrentam sobrecarga desproporcional ao manter bancos relacionais e brokers distribuídos apenas para compilar pacotes e orquestrar entregas. A release `v0.9.0` consolida capacidades completas de CI/CD, o **SDK de Plugins CI/CD-First em Camadas** (`WallyWest.PluginHost`, `WallyWest.PluginEvents`, `WallyWest.PluginTaskSupervisor`, 100% desabilitado no Dia 0 com 3 plugins Camada 1 nativos em `priv/bundled-plugins/*.tgz`, gateway Camada 2 `/api/v1/x/<id>/*` com STS Ed25519 e CLI `wally plugin-packages`), o Servidor MCP governado em 3 anéis (`WALLY_MCP_MODE=read_only|author_only|full`, 14 tools, 4 resources `wally://*` e Gate SoD), o Marketplace offline-first de blueprints e Step Actions tipados (`WALLY_INPUT_*`), a CLI `bin/wally` e o GitOps Multi-Forge (`GitLab` e `GitHub`, operando atrás de LAN/NAT sem exigir portas de entrada via `WallyWest.ScmPoller`) em cerca de `55 MiB` a `110 MiB` de memória residente em repouso (conforme a contagem de núcleos/schedulers online da CPU), com latência de despacho local abaixo de `70 ms` entre estágios, prontidão `DETS` fail-closed em `GET /ready`, contrato formal OpenAPI `3.1.0` em `/api/v1/openapi.json` e endurecimento completo de fronteiras de execução e RBAC.

> [!IMPORTANT]
> Cada step da pipeline escolhe seu modelo de isolamento na `v0.9.0`. Quando `image` é omitido, os comandos executam no modo `exec` sob o UID dedicado `wally-step` (`uid 1001`, `NoNewPrivs=1`, allowlist estrita de `env`), indicado para pipelines internas confiáveis de baixíssima latência. Quando `image:` é preenchido, o step roda dentro de um container OCI efêmero via Podman ou Docker com `--network=none` (ou rede `--internal` para `services` e proxy `egress` `:443`/SNI), `--cap-drop=ALL`, `--security-opt=no-new-privileges` e `--pids-limit=128`, falhando de modo fechado (`IMAGE_RUNTIME_UNAVAILABLE`) caso nenhum runtime OCI esteja presente.

### Garantias Operacionais do Nó

A fila ativa opera em memória sobre tabelas `ETS` (`read_concurrency: true`) combinadas com gravações incrementais por chave em `DETS` (`schema_version: 1`). Linhas de saída passam por agrupamento temporal de `500 ms` antes de tocar o disco e transmitem deltas em tempo real via Server-Sent Events (`GET /api/v1/events`), aplicando truncamento seguro em fronteira UTF-8 no teto configurável de `1 MiB` por job.

Credenciais de conectores Git (`github`, `gitlab`, `azuredevops`, `bitbucket`), canais de notificação outbound (Discord, Slack e Webhook HMAC-SHA256) e segredos de step com escopo por pipeline ou branch residem em um cofre `AES-256-GCM` com subchaves derivadas por `HKDF-SHA256` e `AAD` contextual em arquivo DETS independente (`0600` sob diretório `0700`). No plano de execução, cada subprocesso nasce em grupo próprio via `erl_child_setup` (`setsid(2)`), recebe `SIGTERM` seguido de `SIGKILL` após `3 s` em todo o grupo (`-<pgid>`, além de `stop` e `rm` explícitos em containers OCI) e só devolve o slot ao scheduler após confirmação de encerramento no `/proc`.

![Painel Início com telemetria real](/docs/img/inicio-telemetria-real.png "Visão operacional de KPIs, taxa de sucesso e duração real sem mocks")

## Árvore de Supervisão OTP

Na inicialização (`WallyWest.Application`), o supervisor raiz (`:one_for_one`) sobe **`16` processos de domínio + `Bandit`** em `WALLY_ROLE=all` (**`13` processos + `Bandit`** em `WALLY_ROLE=controller`, que omite `Capacity`, `Proc` e `JobSupervisor`; e **`5` processos** sem `Bandit` em `WALLY_ROLE=runner`) na ordem estrita de dependência causal antes de abrir o socket HTTP:

| Ordem | Processo Supervisionado | Responsabilidade no Runtime BEAM |
| :---: | :--- | :--- |
| `1` | `WallyWest.EventRegistry` | Registro pub/sub local para streaming SSE em tempo real (`/api/v1/events`) e gatilhos `WallyWest.Events`. |
| `2` | `WallyWest.Auth.Salus` | Cache `ETS` de JWKS `Ed25519`, introspecção S2S híbrida PQC (`Ed25519+ML-DSA-65`) e sessões Phantom. |
| `3` | `WallyWest.Capacity` | Semáforo determinístico de vagas simultâneas (`WALLY_SCHEDULER_SLOTS` ou núcleos online; modos `all` e `runner`). |
| `4` | `WallyWest.Integrations` | Cofre `AES-256-GCM` (`ETS` `:private`, `O(1)` zero-DNS em `/health`), conectores SCM, segredos `env`/`file`/`ssh_key`, notificações e override `WALLY_MCP_MODE`. |
| `5` | `WallyWest.Audit` | Trilha append-only `audit.jsonl` com rotação `audit.jsonl.1` (`0600`) e hashes SHA-256 de recursos. |
| `6` | `WallyWest.Templates` | Catálogo imutável de templates e Step Actions versionados (`uses: nome@versao` em `templates.json`). |
| `7` | `WallyWest.PluginTaskSupervisor` | `Task.Supervisor` dedicado à extração isolada de pacotes `.tgz`, sondas de saúde de backends e entregas de webhooks de plugins. |
| `8` | `WallyWest.PluginHost` | Dono das tabelas ETS do SDK de Plugins (`:wally_west_plugins`, breaker, delegações OBO e rate limit), catálogo nativo `priv/bundled-plugins/*.tgz`, `plugins.json` (`pin_to_menu: false` por padrão) e rotação STS Ed25519. |
| `9` | `WallyWest.PluginEvents` | Assinante de `WallyWest.Events` que despacha webhooks HMAC (`X-Wally-Signature`) para backends de plugins habilitados. |
| `10` | `WallyWest.Runners` | Registro `ETS` + `DETS` (`0600`) da frota de runners, tags `runs_on`, estado `active`/`draining` e hashes SHA-256 de tokens `wally_rnr_*`. |
| `11` | `WallyWest.Queue` | Fila `ETS` + `WallyWest.Store` incremental, migração `v0 -> v1`, batching de logs e retenção global/por pipeline. |
| `12` | `WallyWest.CommitStatus` | Publicação assíncrona de status de commit no SCM para runs disparadas por webhook ou auto-sync. |
| `13` | `WallyWest.Proc` | Registro com `trap_exit` dos `PGID`s ativos para encerramento de árvores POSIX e drenagem em `SIGTERM` (modos `all` e `runner`). |
| `14` | `WallyWest.JobSupervisor` | `DynamicSupervisor` que isola um processo BEAM efêmero por job despachado localmente (modos `all` e `runner`). |
| `15` | `WallyWest.Dispatcher` | Avaliador topológico do DAG (Kahn, `needs`, `if`, gates `approval`, grupos `concurrency`, `on.pipeline`, leases `runs_on` e cron). |
| `16` | `WallyWest.ScmPoller` | Watcher outbound de branches GitHub/GitLab (`WALLY_SCM_POLL_SECONDS=25`) com `If-None-Match` (`ETag`/`304`), baseline no boot e deduplicação `{pipeline_id, sha}`. |
| `17` | `Bandit` + `WallyWest.Router` | Servidor HTTP para `/health`, `/ready`, `/metrics`, `/api/v1/openapi.json`, `/api/v1/plugin-packages*`, `/api/v1/x/*`, `/api/v1/mcp*`, `/api/v1/*` e console opcional. |

Após iniciar o supervisor nos modos `all` e `runner`, o boot executa varredura determinística de artefatos temporários órfãos (`StepServices.sweep/0`, `EgressProxy.sweep/0` e `SecretFiles.sweep/0`).

```mermaid
flowchart TD
    Client["Console Web, Agentes MCP, ADP BFF ou Webhook SCM"] --> Router["Bandit + WallyWest.Router"]
    Poller["WallyWest.ScmPoller (Auto-Sync ETag/304 LAN/NAT)"] --> Dispatcher["WallyWest.Dispatcher (Kahn DAG + runs_on)"]
    Router --> Auth["WallyWest.Auth.Provider (LocalBearer | GenericOidc | Salus)"]
    Router --> Mcp["WallyWest.Mcp (14 Tools + 4 Resources + WALLY_MCP_MODE + SoD)"]
    Router --> Plg["WallyWest.PluginHost (#/plugins SDK v1 · Camadas 1 e 2 + STS Ed25519)"]
    Router --> Dispatcher
    Router --> Vault["WallyWest.Integrations (AES-256-GCM + Notificações)"]
    Router --> Runners["WallyWest.Runners (Frota Pull Lease)"]
    Plg --> Vault
    Mcp --> Dispatcher
    Dispatcher --> Capacity["WallyWest.Capacity (Slots)"]
    Dispatcher --> Queue["WallyWest.Queue (ETS + DETS v1)"]
    Dispatcher --> JobSup["WallyWest.JobSupervisor"]
    JobSup --> Proc["WallyWest.Proc (Port + PGID)"]
    Proc --> Helper["Modo exec: wally-step-helper (uid 1001)"]
    Proc --> Oci["Modo image: Podman / Docker (--network=none)"]
```

## Modo Headless / API-Only (`WALLY_SERVE_UI=false`) para Integração com ADP e Ferramentas Externas

Quando o Wally West atua como motor de execução subordinado a um portal corporativo de engenharia (como um portal IDP interno ou ADP BFF em `https://adp.exemplo.interno`) ou a um orquestrador CLI/GitOps, a interface web embutida torna-se desnecessária. Definir `WALLY_SERVE_UI=false` ativa o modo headless: requisições a `/`, `/app.js`, `/app.css`, `/fonts/*` e `/docs/img/*` passam a responder imediatamente com `404` JSON (`{"error": "NOT_FOUND"}`), dispensando a presença de assets visuais no disco.

Mesmo sem frontend, toda a superfície programática permanece ativa: rotas `/api/v1/*`, contrato formal OpenAPI `3.1.0` em `GET /api/v1/openapi.json`, stream SSE `GET /api/v1/events`, endpoint `GET /metrics` e receptores `POST /api/v1/webhooks/:provider`. O healthcheck `GET /health` reporta `"serve_ui": false` e `"ui_mode": "headless"`.

Em integrações máquina-a-máquina atrás de proxies BFF, combine `WALLY_SERVE_UI=false` com `WALLY_COOKIE_AUTH_ENABLED=false` (desligando sessões por cookie de navegador) e `WALLY_CORS_ORIGINS` (se houver clientes web externos autorizados). Com autenticação exclusiva via `Authorization: Bearer <token>` (`WALLY_ADMIN_TOKEN` ou token S2S emitido pelo Salus IAM), chamadas encaminhadas por gateways como o ADP ficam isentas de falsos-positivos de bloqueio anti-CSRF `Origin != Host`.

### Verificação de Prontidão do Nó

```bash
## Comentário dentro de bloco cercado (ignorado pelo extrator de headings)
curl -fsS http://127.0.0.1:8390/health
curl -fsS http://127.0.0.1:8390/ready
```

## Topologias v0.9.0: WALLY_ROLE, IAM Plugável Sem Salus e Console Ativável

A release `v0.9.0` consolida a operação distribuída em três dimensões ortogonais detalhadas na especificação `docs/ARCHITECTURE.md` e no guia prático [Topologias de Operação: OneAll, Sem o Salus, Runners Dedicados e Kubernetes](#/docs/topologias-oneall-sem-salus-runners-e-kubernetes):

Na escala de execução, `WALLY_ROLE` seleciona no boot se o processo atua no modo `OneAll` (`all`, controlador + executor embutido `"local"`), como controlador puro (`controller`, `scheduler_slots: 0`) ou como worker stateless (`runner`, sem listener HTTP e sem acesso a `WALLY_MASTER_KEY`). Os workers conectam-se via HTTP Pull usando tokens estáticos `wally_rnr_*` ou auto-enrollment elástico (`WALLY_RUNNER_BOOTSTRAP_TOKEN` em `/api/v1/runners/enroll`), reivindicam steps filtrados por `runs_on` sob proteção de fencing token `lease_epoch` e trocam `$WALLY_ARTIFACTS` em streaming verificado por SHA-256. Essa separação permite implantar o controlador como `StatefulSet` (`replicas: 1` RWO) e os pools de runners como `Deployment` + `HPA` em Kubernetes.

Na camada de identidade, `WallyWest.Auth.Provider` remove qualquer dependência obrigatória do Salus IAM: você pode operar totalmente **Sem o Salus** (via rede local RFC1918 aberta, Bearer estático `WALLY_ADMIN_TOKEN` com Login Gate dedicado ou `OIDC / JWKS` `EdDSA`/`RS256` contra Keycloak, Entra ID e Okta) ou plugar `Salus IAM PQC` cifrado no cofre (`/api/v1/integrations/iam`), mantendo `WALLY_ADMIN_TOKEN` sempre disponível como credencial *break-glass*. Em paralelo, `WallyWest.SystemUi` permite ligar, desligar ou travar a console web (`WALLY_FRONTEND_ENABLED`, `WALLY_FRONTEND_LOCKED` e `/api/v1/system/ui` com bloqueio anti-lockout `409 UI_DISABLE_LOCKOUT_RISK`).

## Quando Usar o Wally West vs. Runners Distribuídos

A escolha entre operar em `OneAll` ou expandir para frota remota `WALLY_ROLE=runner` depende do volume de compilação e da segregação de rede desejada:

| Critério | Wally West `v0.9.0` (`OneAll` ou Frota `WALLY_ROLE`) | Plataformas Tradicionais (Coordenador + Banco + Broker) |
| :--- | :--- | :--- |
| Topologia e dependências | Binário único sem PostgreSQL/Redis, escalável de `OneAll` até controlador + frota HTTP Pull / K8s | Coordenador central + PostgreSQL + Redis + agentes externos |
| Overhead de orquestração por job | Menos de `70 ms` no executor `"local"` ou long-poll HTTP direto com streaming de `64 KiB` | Entre `5 s` e `25 s` (fila em broker, cache ZIP e subidas intermediárias) |
| Isolamento de execução | Dual em qualquer runner: UID `1001` (`NoNewPrivs=1`, `CapBnd=0xe1`) ou container OCI (`--network=none` / `--internal`) | Isolamento por VM dedicada ou container efêmero em nó remoto |
| Limite de armazenamento local | Controlador single-writer DETS (`2 GB` por tabela) com retenção automática e S3/MinIO opcional para artefatos | Armazenamento horizontal em banco relacional e object storage S3 |

> [!TIP]
> Comece com `WALLY_ROLE=all` (`OneAll`) para ter despacho abaixo de `70 ms` e operação zero-banco; quando precisar isolar builds pesados, GPUs ou pools Kubernetes, mude o nó central para `WALLY_ROLE=controller` e anexe workers dedicados filtrados por `runs_on`.
