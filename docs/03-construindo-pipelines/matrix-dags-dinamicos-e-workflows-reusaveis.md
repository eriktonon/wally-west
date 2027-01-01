---
title: "Matrix Builds, DAGs Filhos Dinâmicos e Workflows Reutilizáveis"
slug: "matrix-dags-dinamicos-e-workflows-reusaveis"
sidebar_position: 14
category: "guia-de-steps-e-dag"
order: 14
version: "0.9.0"
---

# Matrix Builds, DAGs Filhos Dinâmicos e Workflows Reutilizáveis

A camada `v1.1` do compilador de contratos do Wally West adiciona quatro mecanismos de composição para eliminar repetição manual de steps em suítes multi-runtime, monorepos poliglotas e plataformas internas de engenharia: **`strategy.matrix`**, **DAGs filhos dinâmicos (`.wally.child.json`)**, **workflows reutilizáveis cross-repo pinados por tag/SHA** e **federação read-only de catálogos `wally-marketplace.json`**.

```mermaid
flowchart LR
    Lint["lint"] --> M1["test_matrix [elixir=1.17, otp=27]"]
    Lint --> M2["test_matrix [elixir=1.18, otp=27]"]
    Lint --> M3["test_matrix [elixir=1.18, otp=28, experimental=true]"]
    M1 --> Package["package (needs: ['test_matrix'] fan-in)"]
    M2 --> Package
    M3 --> Package
    Package --> Deploy["uses: github:org/templates/.wally/deploy.json@v1.0.0"]
```

## 1. Matrix Builds Declarativos (`strategy.matrix`)

Quando um step declara `strategy.matrix`, o compilador gera o produto cartesiano determinístico das dimensões informadas, aplica os filtros `exclude` e os acréscimos `include`, e reescreve automaticamente qualquer step downstream que referencie a chave lógica do grupo em `needs` (*fan-in* automático).

### 1.1 Exemplo Completo `.wally.json` com `include`, `exclude`, `fail_fast` e `max_parallel`

```json
{
  "name": "ci-multi-runtime",
  "steps": [
    {
      "key": "lint",
      "name": "Validação Estática",
      "commands": ["mix format --check-formatted"]
    },
    {
      "key": "test_matrix",
      "name": "Suíte ExUnit Multi-Versão",
      "needs": ["lint"],
      "strategy": {
        "fail_fast": true,
        "max_parallel": 4,
        "matrix": {
          "elixir": ["1.17", "1.18"],
          "otp": ["26", "27"],
          "db": ["dets", "postgres"]
        },
        "exclude": [
          { "elixir": "1.18", "otp": "26" }
        ],
        "include": [
          {
            "elixir": "1.18",
            "otp": "27",
            "db": "postgres",
            "fips_mode": "strict"
          }
        ]
      },
      "commands": [
        "printf 'Testando Elixir=%s OTP=%s DB=%s FIPS=%s\n' \"$WALLY_MATRIX_ELIXIR\" \"$WALLY_MATRIX_OTP\" \"$WALLY_MATRIX_DB\" \"${WALLY_MATRIX_FIPS_MODE:-off}\"",
        "WALLY_STORAGE_DRIVER=\"$WALLY_MATRIX_DB\" mix test"
      ]
    },
    {
      "key": "release_bundle",
      "name": "Empacotar Release Após Fan-In",
      "needs": ["test_matrix"],
      "commands": [
        "echo 'Todas as células de test_matrix passaram'"
      ]
    }
  ]
}
```

### 1.2 Injeção `WALLY_MATRIX_*` Sem Interpolação Shell e Limites de Escala

| Propriedade / Regra | Comportamento no Motor |
| :--- | :--- |
| **`WALLY_MATRIX_<UPPER_KEY>`** | Os valores de cada célula entram exclusivamente como variáveis de ambiente tipadas no vetor `env` do processo (liberadas explicitamente em `wally-step-helper`), sem expansão textual `${{` dentro de `commands`. A única substituição estrutural permitida é `${matrix.<eixo>}` em tags de afinidade `runs_on` (ex.: `"runs_on": ["linux", "${matrix.arch}"]`). |
| **`max_parallel`** | Limita quantas células daquela matriz podem ocupar slots simultaneamente na frota local ou remota (`1..256`). |
| **`fail_fast`** | Quando `true` (padrão), a primeira célula que terminar em `failed` cancela imediatamente via `SIGTERM` (`lease.cancel`) as demais células em voo ou na fila do mesmo grupo. |
| **Teto de 256 Células (`WALLY_MAX_MATRIX_CELLS`)** | Impede explosão cartesiana acidental ou maliciosa: qualquer combinação cujo total pós-`include`/`exclude` supere `256` células por run é recusada no linter e no disparo com `422 MATRIX_CELL_LIMIT_EXCEEDED`. |
| **Fan-In Automático em `needs`** | Declarar `"needs": ["test_matrix"]` faz `release_bundle` aguardar todas as células expandidas de `test_matrix` sem exigir listar identificadores individuais. |

---

## 2. DAGs Filhos Dinâmicos para Monorepos (`.wally.child.json`)

Em monorepos grandes (`Cargo` workspaces, `Nx`, `Turborepo`, `Bazel` ou `Mix` umbrella com dezenas de serviços), um step rápido de descoberta pode inspecionar `git diff` e emitir em tempo de execução apenas os steps dos pacotes alterados através do arquivo `.wally.child.json`.

### 2.1 Habilitando `"allow_dynamic_steps": true`

Por padrão, steps comuns não podem mutar o grafo da run (`allow_dynamic_steps: false`). Somente steps com `"allow_dynamic_steps": true` têm o artefato `.wally.child.json` lido e anexado ao DAG ativo após validação integral em `WallyWest.Contract` e ordenação topológica de Kahn.

```json
{
  "name": "monorepo-selective-ci",
  "steps": [
    {
      "key": "discover_changes",
      "name": "Detectar Serviços Alterados",
      "allow_dynamic_steps": true,
      "paths": [".wally.child.json"],
      "commands": [
        "cat <<'EOF' > \"$WALLY_ARTIFACTS/.wally.child.json\"",
        "{",
        "  \"steps\": [",
        "    {",
        "      \"key\": \"test_ledger\",",
        "      \"name\": \"Testar crates/ledger\",",
        "      \"commands\": [\"cargo test -p ledger\"]",
        "    },",
        "    {",
        "      \"key\": \"test_settlement\",",
        "      \"name\": \"Testar crates/settlement\",",
        "      \"needs\": [\"test_ledger\"],",
        "      \"commands\": [\"cargo test -p settlement\"]",
        "    }",
        "  ]",
        "}",
        "EOF"
      ]
    },
    {
      "key": "publish_summary",
      "name": "Consolidar Monorepo",
      "needs": ["discover_changes"],
      "commands": [
        "echo 'Todos os steps filhos gerados por discover_changes terminaram com sucesso'"
      ]
    }
  ]
}
```

### 2.2 Guardas de Orçamento e Segurança em Runtime

- **Profundidade Máxima (`max_depth: 2`)**: um step raiz (`depth 0`) pode emitir steps filhos (`depth 1`), e no máximo um segundo nível (`depth 2`) caso explicitamente autorizado; emissões além de `max_depth: 2` falham com `422 DYNAMIC_DAG_MAX_DEPTH_EXCEEDED`.
- **Orçamento Global de Steps (`500` por run)**: a soma dos steps estáticos, células de matriz e steps dinâmicos de uma mesma run nunca ultrapassa `500` (`WALLY_MAX_RUN_STEPS=500`, `422 RUN_STEP_BUDGET_EXCEEDED`), protegendo a memória do controlador e a fila PostgreSQL/`ETS`.
- **Preservação de SoD e Bloqueio em Forks**: steps filhos herdam `triggered_by` imutável para regras `forbid_trigger_author` em gates de aprovação e são **bloqueados em Pull Requests de forks externos** (`202 FORK_MR_BLOCKED` / `403 FORK_DYNAMIC_STEPS_FORBIDDEN`).

---

## 3. Workflows Reutilizáveis Cross-Repo Pinados por Tag ou SHA

Equipes de Engenharia de Plataforma podem centralizar esteiras padronizadas de deploy, conformidade e release em um repositório dedicado e invocá-las a partir de qualquer microsserviço usando o formato `<provider>:<owner>/<repo>/<path>@<tag-ou-sha40>`:

```json
{
  "name": "checkout-service-prod",
  "steps": [
    {
      "key": "unit_tests",
      "name": "Testes Unitários",
      "commands": ["mix test"]
    },
    {
      "key": "prod_rollout",
      "name": "Rollout Padronizado via Golden Workflow",
      "needs": ["unit_tests"],
      "uses": "github:org/templates/.wally/deploy.json@v1.0.0",
      "with": {
        "cluster": "eks-sa-east-1-prod",
        "namespace": "checkout",
        "image_tag": "1.8.2"
      },
      "secrets": ["DEPLOY_KEY", "SLACK_RELEASE_WEBHOOK"]
    }
  ]
}
```

### 3.1 Pinagem Imutável e Isolamento Explícito de Segredos (`secrets`)

1. **Pinagem Obrigatória por Tag SemVer ou SHA de 40 Caracteres**: referências mutáveis de branch (como `@main` ou `@HEAD`) são rejeitadas com `422 UNPINNED_REUSABLE_WORKFLOW_REF`. Utilize tags versionadas (`@v1.0.0`) ou um commit SHA completo (`@9e7aa3c4f1d28b90e1a2c3d4e5f60718293a4b5c`). A leitura ocorre exclusivamente via credenciais `Contents: Read-only` / `read_repository` do conector SCM correspondente.
2. **Isolamento Zero-Trust de Segredos**:
   - **Omitido ou `[]` (padrão)**: nenhum segredo do cofre é repassado ao workflow chamado.
   - **Lista explícita (`"secrets": ["DEPLOY_KEY"]`)**: apenas os segredos nomeados na allowlist e autorizados para a pipeline/branch chamadora são disponibilizados aos steps expandidos.
   - **Herança explícita (`"secrets": "inherit"`)**: permitido apenas quando o workflow reutilizável pertence à mesma organização/grupo SCM da pipeline chamadora (`403 CROSS_ORG_SECRET_INHERIT_FORBIDDEN` caso contrário).

---

## 4. Federação Read-Only de Catálogos do Marketplace (`wally-marketplace.json`)

Além dos 6 blueprints offline-first embarcados na release do Wally West, organizações podem registrar catálogos internos hospedados em repositórios Git privados (`wally-marketplace.json`) para distribuir modelos aprovados pela engenharia de plataforma no modal **Modelos & Actions** do Studio e na CLI `./bin/wally marketplace`.

### 4.1 Estrutura do Arquivo `wally-marketplace.json` no Repositório Git

```json
{
  "schema_version": "1",
  "catalog_id": "acme-golden-paths",
  "title": "Catálogo Corporativo Acme Platform",
  "blueprints": [
    {
      "slug": "acme-opentofu-plan-apply",
      "title": "OpenTofu Plan + Gate SoD + Apply OIDC",
      "category": "cloud",
      "summary": "Plano Terraform/OpenTofu assinado por SHA-256 com gate manual segregado e OIDC AWS STS.",
      "tags": ["opentofu", "oidc", "sod", "aws"],
      "pipeline": {
        "name": "infra-opentofu-prod",
        "steps": [
          {
            "key": "plan",
            "permissions": { "id_token": "write" },
            "paths": ["tfplan.binary"],
            "commands": ["tofu init -input=false", "tofu plan -out=\"$WALLY_ARTIFACTS/tfplan.binary\""]
          },
          {
            "key": "approve_prod",
            "needs": ["plan"],
            "approval": { "roles": ["wally:approver"], "forbid_trigger_author": true, "timeout_minutes": 120 }
          },
          {
            "key": "apply",
            "needs": ["approve_prod"],
            "permissions": { "id_token": "write" },
            "commands": ["tofu apply -input=false \"$WALLY_ARTIFACTS/plan/tfplan.binary\""]
          }
        ]
      }
    }
  ]
}
```

### 4.2 Registrando e Sincronizando Catálogos Federados (`/api/v1/marketplace/catalogs`)

```bash
# 1. Registrar catálogo organizacional read-only (GitHub ou GitLab):
curl -fsS -X POST http://127.0.0.1:8390/api/v1/marketplace/catalogs \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "id": "acme-golden-paths",
    "name": "Catálogo Corporativo Acme Platform",
    "provider": "github",
    "repo": "acme/platform-blueprints",
    "ref": "v1.2.0",
    "file_path": "wally-marketplace.json"
  }' | jq .

# 2. Listar catálogos federados registrados e status do último sync SHA-256:
curl -fsS http://127.0.0.1:8390/api/v1/marketplace/catalogs \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" | jq .

# 3. Forçar ressincronização sob demanda:
curl -fsS -X POST http://127.0.0.1:8390/api/v1/marketplace/catalogs/acme-golden-paths/sync \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" | jq .
```

Cada blueprint importado passa por `WallyWest.lint_pipeline/1` antes de entrar no cache: qualquer item com erro contratual ou tentativa de sobrescrever os slugs built-in oficiais é rejeitado de forma isolada com `422 INVALID_CATALOG_BLUEPRINT`, preservando a disponibilidade do catálogo local.
