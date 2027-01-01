---
title: "Servidor MCP e Control Plane Seguro para LLMs"
slug: "servidor-mcp-controle-llms"
sidebar_position: 8
category: "integracoes-e-cofre"
order: 8
related_route: "#/mcp"
version: "0.9.0"
---

# Servidor MCP e Control Plane Seguro para LLMs

A estação **`#/mcp`** (`WallyWest.Mcp`, `POST /api/v1/mcp`, `GET/PUT /api/v1/mcp/config` e CLI `./bin/wally mcp`) entrega um servidor **Model Context Protocol** embarcado diretamente no controlador BEAM, desenhado para que agentes de engenharia (Claude Code, Cursor, VS Code Copilot e Google Antigravity) inspecionem, diagnostiquem, criem e operem pipelines sob governança RBAC/ACL, anéis de permissão em tempo real (`WALLY_MCP_MODE`) e **Segregação de Funções (`SoD`)**.

O transporte opera sobre **JSON-RPC 2.0 Streamable HTTP** (`POST /api/v1/mcp` para chamadas request/response e `GET /api/v1/mcp` com `Accept: text/event-stream` para streaming SSE proativo de `notifications/wally/run_status` e `notifications/wally/gate_waiting`, negociando a revisão `"2025-03-26"` por padrão e `"2024-11-05"`, batches de até `64` mensagens, resposta `202` sem corpo em notificações, exigência estrita de `Content-Type: application/json` `415`, `Cache-Control: no-store` e bloqueio `403 FORBIDDEN_CROSS_SITE` em sessões por cookie cross-site). Para clientes desktop que exigem subprocesso local, `./bin/wally mcp` fornece uma ponte `stdio` zero-dependência para o endpoint HTTP autenticado.

```mermaid
flowchart LR
    Agent["Claude Code / Cursor / VS Code / Antigravity"] -->|"Streamable HTTP (POST + GET SSE /api/v1/mcp) ou stdio (wally mcp)"| Router["WallyWest.Router (IAM + Anti-CSRF + No-Store)"]
    Station["Estação #/mcp (Sonda JSON-RPC + Anel Ativo)"] -->|"GET/PUT /api/v1/mcp/config"| Gov["Governança WALLY_MCP_MODE (DETS + :persistent_term)"]
    Router --> Mcp["WallyWest.Mcp (15 Tools + 4 Resources + 3 Prompts + SSE)"]
    Gov --> Mcp
    Mcp -->|"Anel 1: read_only (11/15 Zero-Leak)"| Obs["Status, Pipelines, Runs 404, Diagnóstico, Simulação Dry-Run DAG"]
    Mcp -->|"Anel 2: author_only (12/15 :pipelines_write)"| Auth["Schema, Lint, Catálogos, Salvar Pipeline (409 GITOPS_READONLY)"]
    Mcp -->|"Anel 3: full (15/15 :runs_operate + Gate SoD)"| Ops["Disparar, Cancelar, Deliberar Gate (author != approver)"]
```

## Usando a Estação `#/mcp` na Console Web

A estação **`MCP & IA`** (`#/mcp`) foi desenhada para que operadores SRE/DevOps diagnostiquem, governem e conectem clientes LLM sem abrir o terminal:

- **4 cartões de telemetria no topo**: exibem em tempo real o **Modo do servidor** (`full`, `author_only`, `read_only`), contagem de **Tools liberadas** (`14/14`, `11/14`, `10/14`), **Política** (`Editável` vs. `Travado pelo ambiente`) e o estado da **Conexão MCP**.
- **Sonda JSON-RPC em 1 clique (`Testar conexão`)**: dispara um handshake real `initialize (2025-03-26)` + `ping` + `tools/list` contra `POST /api/v1/mcp` usando a sessão autenticada, reportando código HTTP (`200 OK`), latência em milissegundos e versão negociada do protocolo diretamente no card superior.
- **Três abas operacionais**:
  1. **Governança**: permite alternar entre os 3 anéis e pré-visualizar o impacto antes de confirmar em **`Salvar modo`** (ou exibe cadeado informativo quando `WALLY_MCP_MODE_LOCKED=true`).
  2. **Tools `X/14`**: lista as 14 tools agrupadas por domínio com filtro de busca instantâneo e pré-visualização ao vivo de quais tools ficam ativas/bloqueadas caso você mude o anel em rascunho.
  3. **Conectar clientes `3`**: disponibiliza botões de cópia rápida para a URL Streamable HTTP, o comando `wally mcp` (`stdio`) e snippets prontos divididos em **Claude Code**, **Cursor / Antigravity** e **VS Code**.

![Estação #/mcp na aba Governança com sonda JSON-RPC 200 OK em tempo real](/docs/img/mcp-estacao-governanca.png "Estação #/mcp: 4 KPIs no topo, sonda Testar conexão respondendo 200 OK (protocolo 2025-03-26) e seletor de anéis WALLY_MCP_MODE")

## Passo a Passo Completo: Configurando e Usando o MCP do Zero

Siga estes 5 passos para conectar seu agente de IA (Claude Code, Cursor, VS Code ou Google Antigravity) ao Wally West com governança completa:

1. **Definir o anel de permissão em `#/mcp` → `Governança`**:
   - Abra a estação **`MCP & IA`** (`#/mcp`) no menu lateral (ou clique em **`Guia MCP`** no topo da estação para consultar esta referência a qualquer momento).
   - Selecione o anel desejado para a instância:
     - **`read_only` (`10/14` tools)**: ideal para produção regulada — o LLM diagnostica runs falhas (`wally_diagnose_run`), consulta catálogos e valida `.wally.json` (`wally_lint_pipeline`), sem poder salvar nem disparar nada.
     - **`author_only` (`11/14` tools)**: libera criação e edição de pipelines Studio (`wally_save_pipeline`), mantendo disparos e aprovações bloqueados.
     - **`full` (`14/14` tools)**: libera também disparo (`wally_trigger_run`), cancelamento (`wally_cancel_run`) e decisão de gates (`wally_decide_approval`), sempre sujeitos à ACL e à Segregação de Funções (`SoD`).
   - Clique em **`Salvar modo`** (ou trave permanentemente no servidor com `WALLY_MCP_MODE_LOCKED=true`).
2. **Executar a sonda ao vivo (`Testar conexão`)**:
   - Clique no botão **`Testar conexão`** no canto superior direito de `#/mcp`.
   - Confirme que o card **Conexão MCP** exibe **`200 OK`**, a latência em milissegundos e o protocolo negociado **`2025-03-26`** (`14` tools inventariadas).
3. **Emitir a credencial Bearer do agente (preservando o Gate SoD)**:
   - Para desenvolvimento local ou *break-glass*, utilize `WALLY_ADMIN_TOKEN`.
   - Em equipe/produção com **Salus IAM** ou **OIDC**, emita um token/client dedicado para o agente (com papéis `wally:read`, `wally:pipelines:write` e/ou `wally:runs:operate` em `#/auth`). Assim, toda run disparada pelo LLM registra a identidade própria do agente em `triggered_by`, impedindo que o mesmo agente aprove gates manuais com `"forbid_trigger_author": true`.
4. **Colar o snippet na sua IDE (`#/mcp` → `Conectar clientes`)**:
   - Abra a aba **`Conectar clientes`**, escolha **Claude Code**, **Cursor / Antigravity** ou **VS Code**, clique em **Copiar** (a URL da instância ativa já vem preenchida) e substitua o token Bearer pela credencial do passo 3.
5. **Executar fluxos reais no chat da IDE**:
   - **Criar pipeline assistida por IA**: peça ao agente *"Use o MCP do Wally West para listar os blueprints do marketplace, adaptar o modelo `rust-microservice-hardened` para o serviço `billing-api`, validar com `wally_lint_pipeline` e salvar com `wally_save_pipeline`"*.
   - **Diagnosticar falha em segundos**: peça *"Rode `wally_diagnose_run` na última run com falha e explique a causa raiz e os hints sem expor segredos"*.
   - **Validar governança SoD**: dispare uma pipeline com step `approval` (`forbid_trigger_author: true`) via `wally_trigger_run`; confirme que `wally_decide_approval` pelo mesmo token retorna `403 FORBIDDEN` e aprove com sua conta humana na console (`#/jobs`).

## Governança em 3 Anéis (`WALLY_MCP_MODE` e `WALLY_MCP_MODE_LOCKED`)

Diferente de servidores MCP genéricos que expõem todas as mutações assim que conectados, o Wally West permite restringir o teto operacional de todos os agentes LLM da instância em três anéis concêntricos (`read_only < author_only < full`), sem alterar papéis IAM individuais:

| Modo (`WALLY_MCP_MODE`) | Tools Habilitadas (`tools_enabled_count`) | Escopo Permitido para Agentes LLM | O que Fica Bloqueado (`403 MCP_MODE_FORBIDDEN`) |
| :--- | :---: | :--- | :--- |
| `read_only` | `11 / 15` | Observabilidade, RCA de runs falhas (`wally_diagnose_run`), consulta zero-leak de nomes de segredos, leitura de schema/catálogos, validação `wally_lint_pipeline` e simulação pre-flight `wally_simulate_dag` sem persistir. | `wally_save_pipeline`, `wally_trigger_run`, `wally_cancel_run` e `wally_decide_approval`. |
| `author_only` | `12 / 15` | Todo o anel `read_only` mais criação/atualização auditada de pipelines Studio via `wally_save_pipeline` (respeitando `:pipelines_write` e `409 GITOPS_READONLY`). | `wally_trigger_run`, `wally_cancel_run` e `wally_decide_approval`. |
| `full` *(padrão)* | `15 / 15` | Todo o anel `author_only` mais disparo manual (`wally_trigger_run`), cancelamento (`wally_cancel_run`) e deliberação de gates (`wally_decide_approval` sob SoD). | Nenhuma tool bloqueada pelo modo; valem integralmente IAM, ACL e Gate SoD. |

### Precedência de Configuração e Trava por Ambiente

O estado efetivo é resolvido em `O(1)` via `:persistent_term` sincronizado ao cofre `DETS` (`{:system, :mcp_config}`) segundo a ordem:

1. **`env_locked` (`WALLY_MCP_MODE_LOCKED=true`)**: congela o valor de `WALLY_MCP_MODE` definido no boot e recusa qualquer tentativa de alteração em `PUT /api/v1/mcp/config` ou na estação `#/mcp` com `409 MCP_MODE_LOCKED_BY_ENV`. Recomendado para ambientes produtivos regulados onde LLMs operam exclusivamente como copilotos de diagnóstico (`WALLY_MCP_MODE=read_only` + `WALLY_MCP_MODE_LOCKED=true`).
2. **`ui_override` (`PUT /api/v1/mcp/config`)**: quando `WALLY_MCP_MODE_LOCKED=false`, administradores com `:iam_admin` ou `:vault_manage` alternam o anel ativo em tempo real sem reiniciar a VM BEAM, gravando `mcp_config.put` em `audit.jsonl` e transmitindo o evento SSE `mcp_config_updated`. Valores fora de `full | author_only | read_only` retornam `422 INVALID_MCP_MODE`.
3. **`env_default` / `default`**: aplica `WALLY_MCP_MODE` do ambiente quando não há override salvo, ou `"full"` por padrão.

```bash
# Inspecionar modo ativo, trava de ambiente e matriz das 14 tools (enabled: true|false)
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/mcp/config | jq '{mode, source, locked, tools_total, tools_enabled_count}'

# Restringir agentes LLM ao modo somente-leitura/RCA em tempo real (requer :iam_admin ou :vault_manage)
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/mcp/config \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"mode": "read_only"}'
```

## Matriz Completa das 15 Tools MCP nos 3 Domínios de Segurança

Todas as tools executam sob o principal autenticado (`LocalBearer`, `OIDC / JWKS` ou `Salus IAM PQC`) e jamais acessam valores decifrados ou `sha256_prefix` do cofre `AES-256-GCM`.

### 1. Observabilidade & Diagnóstico de Causa-Raiz (`min_mode: "read_only"`)

| Tool MCP | Guarda IAM / ACL | Argumentos | Comportamento e Garantias AppSec |
| :--- | :--- | :--- | :--- |
| `wally_system_status` | `:read` | `{}` | Retorna `/health`, `/ready` (`dets_ok`), contagem de pipelines visíveis na ACL e estado ativo do `WALLY_MCP_MODE`. |
| `wally_list_pipelines` | `:read` + `acl.read` | `q` *(opcional)*, `origin` (`all \| studio \| git`), `limit` (`1..200`, padrão `50`) | Lista apenas pipelines autorizadas para o chamador em `WallyWest.Acl.visible_pipelines/1`. |
| `wally_list_runs` | `:read` + `acl.read` (`404` anti-enumeração) | `pipeline_id` *(opcional)*, `status` *(opcional)*, `limit` (`1..100`, padrão `25`) | Lista runs visíveis; se `pipeline_id` apontar para pipeline oculta pela ACL ou inexistente, devolve `404 NOT_FOUND` anti-enumeração. |
| `wally_diagnose_run` | `:read` + `acl.read` (`404` se oculta) | `run_id` *(obrigatório)*, `max_log_bytes` (`512..65536`, padrão `8192`) | Correlaciona status da DAG, `exit_code`, `error`, `unmatched_runs_on`, casos JUnit falhos (`failed_cases`), caudas de log já redatadas (`[redacted]`) e `hints` acionáveis de RCA. |
| `wally_list_secret_names` | `:read` + filtro ACL | `pipeline_id` *(opcional)* | **Zero-leak**: projeta estritamente `["name", "type", "pipelines", "branches"]` dos segredos visíveis ao contexto atual, omitindo valores e hashes. |

### 2. Autoria e Validação de Pipelines (`read_only` na descoberta/lint · `author_only` no save)

| Tool MCP | Anel Mínimo e Guarda | Argumentos | Comportamento e Garantias AppSec |
| :--- | :--- | :--- | :--- |
| `wally_get_schema` | `read_only` · `:read` | `{}` | Retorna o JSON Schema Draft 2020-12 oficial de `.wally.json`. |
| `wally_lint_pipeline` | `read_only` · `:read` | `pipeline` (objeto ou string JSON/JSONC) ou `content` | Valida chaves estritas (`UNKNOWN_*_FIELD`), algoritmo de Kahn, limites de DAG e binding `WALLY_INPUT_*` sem persistir dados. |
| `wally_simulate_dag` | `read_only` · `:read` + `acl.read` | `content` (ou `pipeline`) OU `pipeline_id`, `runner_cost_per_minute_usd` *(padrão `0.008`)*, `workspace_id` *(padrão `"default"`)* | **Dry-run 100% sem efeitos colaterais**: expande `strategy.matrix` e templates, calcula ondas topológicas (`waves`), caminho crítico `critical_path_p50_ms` / `critical_path_p95_ms` usando telemetria histórica filtrada pela ACL, detecta tags `unmatched_runs_on` sem runners online e estima `estimated_compute_minutes` e `estimated_cost_usd`. |
| `wally_list_plugins` | `read_only` · `:read` | `category` *(opcional)*, `source` (`all \| builtin \| custom`) | Lista os Step Actions (`uses: nome@versao`) e seus schemas tipados `WALLY_INPUT_*`. |
| `wally_list_marketplace` | `read_only` · `:read` | `lang` (`pt-BR \| en`), `category` *(opcional)*, `q` *(opcional)* | Lista os 6 blueprints oficiais do Marketplace com plugins usados e nomes de segredos requeridos. |
| `wally_get_marketplace_blueprint` | `read_only` · `:read` | `slug` *(obrigatório)*, `lang` (`pt-BR \| en`) | Devolve o `.wally.json` completo e pré-validado do blueprint solicitado. |
| `wally_save_pipeline` | `author_only` · `:pipelines_write` + ACL `operate` | `pipeline` *(obrig.)*, `id` *(opcional)*, `upsert` (`boolean`, padrão `false`) | Cria ou atualiza pipeline Studio validando ACL/upstream, bloqueando pipelines GitOps com **`409 GITOPS_READONLY`** e auditando em `WallyWest.Audit`. |

### 3. Controle Operacional & Gates com Segregação de Funções (`min_mode: "full"`)

| Tool MCP | Anel Mínimo e Guarda | Argumentos | Comportamento e Garantias SoD |
| :--- | :--- | :--- | :--- |
| `wally_trigger_run` | `full` · `:runs_operate` + `acl.operate` | `pipeline_id` *(obrig.)*, `revision`, `env`, `parameters` | Ignora qualquer tentativa de forjar `triggered_by` nos argumentos e **fixa a identidade autenticada real** via `WallyWest.Gate.identity(ctx)`, registrando `run.trigger` em `audit.jsonl`. |
| `wally_cancel_run` | `full` · `:runs_operate` + `acl.operate` | `run_id` *(obrigatório)* | Cancela todos os jobs ativos ou em gate da run (`PGID` e containers OCI), registrando `run.cancel` em `audit.jsonl` (`409 NOT_CANCELLABLE` se já encerrada). |
| `wally_decide_approval` | `full` · `:runs_operate` + `acl.operate` + **Gate SoD** | `job_id` *(obrig.)*, `decision` (`approve \| reject`), `note` *(opcional)* | Aplica `approval.roles` e **Segregação de Funções (`forbid_trigger_author: true`)**: se o mesmo token/identidade LLM disparou a run via `wally_trigger_run`, a auto-aprovação é bloqueada com **`403 FORBIDDEN`**, exigindo um aprovador humano ou principal distinto. |

> [!IMPORTANT]
> Para impedir que um agente autônomo dispare e aprove o próprio deploy em produção, emita um token dedicado para o agente LLM (via Salus IAM ou OIDC) e configure `"forbid_trigger_author": true` nos steps `approval` das pipelines críticas — ou fixe `WALLY_MCP_MODE=author_only` em produção.

## Snippets Prontos para Claude Code, Cursor, VS Code e Google Antigravity

A estação `#/mcp` gera snippets já preenchidos com a URL ativa da instância e botão **`Testar conexão`** (`initialize 2025-03-26` + `ping` + `tools/list`). Você pode conectar via **Streamable HTTP** direto ou pela ponte **`stdio`** da CLI.

![Aba Conectar clientes na estação #/mcp com snippets copiáveis para Claude Code, Cursor/Antigravity e VS Code](/docs/img/mcp-conectar-clientes.png "Aba Conectar clientes em #/mcp: endpoints Streamable HTTP/stdio e snippets prontos para colar na IDE")

> [!TIP]
> **Diferença importante entre Cursor e Google Antigravity**: na aba **Cursor / Antigravity**, observe que o Cursor espera a chave `"url"` dentro de `mcpServers.<nome>`, enquanto o Google Antigravity (`mcp_config.json`) espera **`"serverUrl"`**. Os dois blocos abaixo já trazem a chave exata para cada cliente.

### Opção A: Transporte Streamable HTTP (`2025-03-26` — Recomendado)

- **Claude Code (CLI)**:

```bash
claude mcp add --transport http wally-west http://127.0.0.1:8390/api/v1/mcp \
  --header "Authorization: Bearer ${WALLY_ADMIN_TOKEN}"
```

- **VS Code (`.vscode/mcp.json`)**:

```json
{
  "servers": {
    "wally-west": {
      "type": "http",
      "url": "http://127.0.0.1:8390/api/v1/mcp",
      "headers": {
        "Authorization": "Bearer ${input:wally_token}"
      }
    }
  },
  "inputs": [
    {
      "type": "promptString",
      "id": "wally_token",
      "description": "Wally West Bearer Token (WALLY_ADMIN_TOKEN ou OIDC/Salus JWT)",
      "password": true
    }
  ]
}
```

- **Cursor (`~/.cursor/mcp.json`)**:

```json
{
  "mcpServers": {
    "wally-west": {
      "url": "http://127.0.0.1:8390/api/v1/mcp",
      "headers": {
        "Authorization": "Bearer SEU_WALLY_TOKEN"
      }
    }
  }
}
```

- **Google Antigravity (`mcp_config.json`)**:

```json
{
  "mcpServers": {
    "wally-west": {
      "serverUrl": "http://127.0.0.1:8390/api/v1/mcp",
      "headers": {
        "Authorization": "Bearer SEU_WALLY_TOKEN"
      }
    }
  }
}
```

### Opção B: Ponte Local `stdio` (`./bin/wally mcp`)

Indicada quando o cliente MCP opera apenas sobre subprocessos locais ou quando você deseja reaproveitar automaticamente a credencial do arquivo `./.env` do projeto:

```json
{
  "mcpServers": {
    "wally-west": {
      "command": "/usr/local/bin/wally",
      "args": ["mcp", "--url", "http://127.0.0.1:8390"],
      "env": {
        "WALLY_TOKEN": "SEU_WALLY_TOKEN"
      }
    }
  }
}
```

## Os 4 Resources (`wally://*`) e os 3 Prompts Guiados

Além das 14 tools, o servidor responde a `resources/list`, `resources/templates/list`, `resources/read`, `prompts/list` e `prompts/get`:

| Tipo | URI / Nome | Conteúdo Retornado |
| :--- | :--- | :--- |
| Resource | `wally://schema/pipeline` | JSON Schema Draft 2020-12 completo de `.wally.json`. |
| Resource | `wally://catalog/plugins` | Catálogo JSON completo dos Step Actions (`WallyWest.Plugins`) built-in e customizados. |
| Resource | `wally://catalog/marketplace` | Lista consolidada dos 6 blueprints oficiais do Marketplace. |
| Resource / Template | `wally://marketplace/{slug}` | Manifesto `.wally.json` individual por `slug` (suporta `?lang=pt-BR` ou `?lang=en`). |
| Prompt | `author_ci_pipeline` | Roteiro guiado para criar uma pipeline `.wally.json` (`stack`, `deploy_target`) consultando catálogos e exigindo `wally_lint_pipeline` antes de `wally_save_pipeline`. |
| Prompt | `harden_pipeline_secops` | Roteiro DevSecOps para endurecer uma `pipeline_id` com `sbom-cyclonedx@1`, `secops-cve-scan@1`, `oci-hardened-build@1`, rede OCI isolada e gate manual SoD. |
| Prompt | `troubleshoot_failed_run` | Roteiro SRE de diagnóstico de causa-raiz para uma `run_id` combinando `wally_system_status`, `wally_diagnose_run` e `wally_list_secret_names` sem expor segredos. |

## Streaming SSE Proativo (`GET /api/v1/mcp`) e Simulação Pre-Flight `wally_simulate_dag` (`v1.2.0`)

Na `v1.2.0` (`Issue #11`), clientes MCP compatíveis com o transporte Streamable HTTP `2025-03-26` podem manter um canal Server-Sent Events autenticado em `GET /api/v1/mcp` enviando `Accept: text/event-stream` (requisições `GET /api/v1/mcp` sem `Accept: text/event-stream` continuam respondendo `405 METHOD_NOT_ALLOWED` com `Allow: POST` e metadados do servidor).

- **`notifications/wally/run_status`**: emitida em transições `run_updated` e conclusões de steps (`succeeded`, `failed`, `cancelled`), filtrada por `WallyWest.Acl.sse_allowed?/3` e sem transmitir chunks brutos de `job_log`.
- **`notifications/wally/gate_waiting`**: emitida imediatamente quando um job entra em `waiting_approval`, entregando `job_id`, `run_id`, `pipeline_id`, `workspace_id`, `step_key`, `environment` e política `approval` para que copilotos notifiquem o aprovador humano responsável sob SoD.
- **Simulação Dry-Run com `wally_simulate_dag`**: antes de salvar ou disparar uma matriz complexa, o agente invoca `wally_simulate_dag` no anel `read_only` para validar fan-out de células (`matrix_groups`), identificar steps cujas tags `runs_on` não possuem runners online (`unmatched_runs_on`) e prever o caminho crítico P50/P95 e o custo em USD sem criar registros na fila.
