---
title: "Workspaces Multi-Tenant, Ambientes Protegidos e Escalonamento Fair-Share"
slug: "workspaces-ambientes-protegidos-e-fair-share"
sidebar_position: 9
category: "operacao-e-deploy"
order: 9
related_route: "#/pipelines"
version: "0.9.0"
---

# Workspaces Multi-Tenant, Ambientes Protegidos e Escalonamento Fair-Share

A partir da `v1.2.0` (`Issue #10`), o Wally West entrega **Workspaces Multi-Tenant** (`WallyWest.Workspaces`), **Ambientes Protegidos de Deploy** (`WallyWest.Environments`) e escalonamento justo **Weighted Fair-Queueing (`WFQ`)** entre times concorrentes, mantendo o workspace **`default`** 100% transparente no Dia 0. Instalações de time único continuam operando sem cadastrar tenants e sem alterar chamadas existentes a `/api/v1/pipelines`.

```mermaid
flowchart LR
    Trigger["Disparo de Run (critical-hotfix | normal | batch-nightly)"] --> Quota["Guarda de Quota & Ambiente (Minutos FinOps + Branch/Freeze)"]
    Quota --> WFQ["Scheduler WFQ por Tempo Virtual (:wally_wfq_vtime_ets)"]
    WFQ -->|"weight 1..1000 + max_concurrent_slots"| Claim["Claim no Runner (Pool Shared ou Dedicated)"]
    Quota -->|"Ambiente Protegido (production)"| Gate["Gate SoD Auto-Enriquecido (author != approver)"]
    Vault["Cofre AES-256-GCM (AAD vinculado a workspace_id)"] --> Claim
    IAM["Salus IAM Zanzibar / Grupos OIDC"] --> Quota
```

## Workspace `default` no Dia 0 vs. Workspaces Multi-Tenant Isolados

Toda pipeline, segredo, runner e ambiente de deploy pertence a um `workspace_id` validado por `^[a-z0-9][a-z0-9-]{0,47}$`. Quando `workspace_id` (ou o cabeçalho `X-Wally-Workspace`) não é enviado, o controlador resolve `"default"` automaticamente.

| Capacidade | Workspace Implícito `default` (Dia 0) | Workspace Dedicado (`payments-prod`, `core-ml`) |
| :--- | :--- | :--- |
| **Endereçamento HTTP** | Rotas padrão `/api/v1/pipelines`, `/api/v1/secrets`, `/api/v1/runs` | `/api/v1/workspaces/:slug/*` ou `X-Wally-Workspace: <slug>` |
| **AAD Criptográfico do Cofre** | Compatível com ciphertexts `v0.9..v1.1` existentes | Vinculado ao `workspace_id` em `AES-256-GCM` (transplante de ciphertext entre workspaces falha na autenticação AEAD) |
| **Política de Frota (`runner_policy`)** | `"shared"` | `"shared"` (usa frota compartilhada + dedicada) ou `"dedicated"` (executa estritamente em runners vinculados ao workspace) |
| **Concorrência e Cota FinOps** | Sem teto salvo configuração explícita | Teto simultâneo `max_concurrent_slots` e orçamento mensal `monthly_minutes_quota` (`429 WORKSPACE_QUOTA_EXCEEDED` ao esgotar) |
| **Persistência Dual-Mode** | `<data_dir>/workspaces.json` (`0600`) no modo `:dets` | `wally_system_kv["workspaces:registry_v1"]` com invalidação `< 20 ms` via `WallyWest.PubSub` no modo `:postgres` |

### Criando e Configurando um Workspace

Administradores com `:iam_admin` criam ou atualizam workspaces via `POST /api/v1/workspaces` (ou `PUT /api/v1/workspaces/:id`):

```bash
curl -fsS -X POST http://127.0.0.1:8390/api/v1/workspaces \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "id": "payments-prod",
    "name": "Engenharia de Pagamentos",
    "weight": 300,
    "max_concurrent_slots": 24,
    "monthly_minutes_quota": 15000,
    "runner_policy": "dedicated",
    "allowed_roles": ["team:payments", "sre:platform"]
  }'
```

## Weighted Fair-Queueing (`WFQ`) e Classes de Prioridade

Filas globais puramente FIFO sofrem de inanição por vizinho barulhento (*noisy neighbor*): se um workspace de processamento analítico enfileirar `500` jobs de matriz às `10:00:00`, um hotfix de `1` step em produção disparado por outro time às `10:00:05` ficaria retido atrás de todos os `500` jobs.

O módulo `WallyWest.Workspaces` substitui o FIFO ingênuo por **Start-Time Fair Queueing** sobre relógio virtual `O(1)` em ETS (`:wally_wfq_vtime_ets`) combinado a três classes explícitas de prioridade:

| Classe de Prioridade (`priority`) | Ordem de Despacho | Avanço do Tempo Virtual (`1 / weight`) | Uso Recomendado |
| :--- | :---: | :--- | :--- |
| `critical-hotfix` | `1` (máxima) | Priorizada à frente de `normal` e `batch-nightly` respeitando o teto de slots | Mitigação de incidentes severos, correções de CVE e rollbacks emergenciais |
| `normal` *(padrão)* | `2` | Avança o tempo virtual do workspace em `1000.0 / weight` a cada claim | Pushes de CI, validações de Pull Request e releases regulares |
| `batch-nightly` | `3` (mínima) | Cede passagem para `critical-hotfix` e `normal` de workspaces não saturados | Fuzzing noturno, rebuilds multi-arch completos e matrizes extensas |

Comportamento prático contra inanição de fila:

1. O workspace `analytics-batch` (`weight: 100`) dispara `500` jobs em `t = 0`, avançando sua marca virtual a cada slot alocado.
2. Cinco segundos depois, `payments-prod` (`weight: 300`) dispara `1` job de deploy. Como o tempo virtual de `payments-prod` parte ancorado ao relógio virtual global ativo (com peso `3x` maior), a próxima vaga livre na frota aloca imediatamente o deploy de `payments-prod` sem aguardar os `490+` jobs restantes do lote analítico.
3. Quando `analytics-batch` define `"max_concurrent_slots": 8`, ele nunca ocupa mais que `8` slots simultâneos no cluster, preservando folga imediata para equipes interativas.

## Autorização Federada: Salus IAM Zanzibar e Grupos OIDC

A governança de workspaces e ambientes acopla-se diretamente ao provedor de identidade corporativo sem duplicar cadastro de usuários no Wally West:

Quando integrado ao Salus IAM, o controlador consulta tuplas Zanzibar no formato `workspace:<slug>#<relation>@user:<principal_id>` (`admin`, `operator`, `viewer`) com cache ETS de `15 s`, evitando latência de rede a cada requisição. Em JWTs `GenericOidc` ou `Salus`, a lista `allowed_roles` do workspace casa diretamente com as claims `roles` e `groups` (ex.: `team:payments`), enquanto `wally:admin` e `iam:admin` preservam administração global. Identidades sem visibilidade de leitura no workspace recebem `404 NOT_FOUND` anti-enumeração em `/api/v1/workspaces/:slug/*` e nas tools MCP filtradas por `workspace_id`.

## Ambientes Protegidos de Deploy (`WallyWest.Environments`)

Steps que alteram infraestrutura produtiva podem declarar `"environment": "production"` (ou `"staging"`, `"eu-prod"`, seguindo `^[a-z0-9][a-z0-9._-]{0,63}$`) no `.wally.json`. Ambientes protegidos aplicam cinco travas determinísticas antes da execução:

1. `allowed_branches` restringe deploys a referências Git autorizadas por globs como `["main", "release/*", "v*"]`. Disparos originados de branches de feature falham com `422 ENVIRONMENT_BRANCH_FORBIDDEN`.
2. `locked`, `freeze_until` e `freeze_reason` bloqueiam mudanças durante janelas críticas (ex.: fechamento contábil ou Black Friday) com `409 ENVIRONMENT_FROZEN` até a liberação manual ou expiração do timestamp ISO-8601 `freeze_until`.
3. `cooldown_seconds` impõe janela mínima de estabilização entre dois deploys consecutivos no mesmo ambiente (`409 ENVIRONMENT_COOLDOWN_ACTIVE`).
4. Ao configurar `"require_approval": true` e `"required_roles": ["sre:prod-approver"]`, qualquer step apontando para esse ambiente herda automaticamente gate manual com `"forbid_trigger_author": true`, impedindo auto-aprovação mesmo que o autor tenha omitido `approval` no `.wally.json`.
5. O ambiente mantém um ledger dos últimos `50` deploys (`active_deployment`, `deployments`) e o ponteiro `rollback_revision`, sempre apontando para a última revisão Git com status `succeeded` anterior ao release ativo.

### Configurando um Ambiente Protegido `production`

```bash
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/workspaces/payments-prod/environments/production \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "allowed_branches": ["main", "v*"],
    "require_approval": true,
    "required_roles": ["sre:prod-approver"],
    "cooldown_seconds": 300,
    "locked": false,
    "freeze_until": null
  }'
```

### Vinculando o Ambiente Protegido no `.wally.json`

```json
{
  "name": "payments-service-release",
  "steps": [
    {
      "key": "test-and-verify",
      "name": "Executar Testes",
      "commands": ["mix test"]
    },
    {
      "key": "deploy-prod",
      "name": "Promover para Produção",
      "needs": ["test-and-verify"],
      "environment": "production",
      "id_token": "write",
      "commands": [
        "./scripts/rollout-prod.sh"
      ]
    }
  ]
}
```

## Diagnóstico Rápido de Quotas e Travas de Ambiente

| Código HTTP / Erro | Causa Raiz | Como Resolver |
| :--- | :--- | :--- |
| `429 WORKSPACE_QUOTA_EXCEEDED` | O workspace atingiu a cota mensal `monthly_minutes_quota` na competência `YYYY-MM` atual. | Amplie `monthly_minutes_quota` via `PUT /api/v1/workspaces/:id` ou estime previamente o consumo da DAG com a tool MCP `wally_simulate_dag`. |
| `422 ENVIRONMENT_BRANCH_FORBIDDEN` | A branch ou tag do disparo não casa com nenhum padrão de `allowed_branches`. | Dispare a partir de `main` / tag `v*` ou ajuste `allowed_branches` na política do ambiente. |
| `409 ENVIRONMENT_FROZEN` | O ambiente está travado (`locked: true`) ou dentro de janela `freeze_until` ativa. | Aguarde o término de `freeze_until` ou destrave o ambiente em `PUT /api/v1/workspaces/:ws/environments/:slug`. |
| `409 ENVIRONMENT_COOLDOWN_ACTIVE` | O último deploy no ambiente terminou há menos de `cooldown_seconds`. | Aguarde a janela de estabilização expirar antes de promover nova revisão. |
| `403 FORBIDDEN` ao aprovar gate de ambiente | O aprovador não possui `required_roles` ou é a mesma identidade que disparou a run (`forbid_trigger_author: true`). | Aprove a promoção com um revisor distinto autorizado (`author != approver`). |
