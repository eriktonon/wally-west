---
title: "Marketplace de Pipelines e Step Actions Tipados"
slug: "marketplace-e-step-actions"
sidebar_position: 13
category: "guia-de-steps-e-dag"
order: 13
related_route: "#/pipelines/new"
version: "0.9.0"
---

# Marketplace de Pipelines e Step Actions Tipados

Na `v0.9.0`, a autoria reutilizável de grafos DAG tanto na lista **`#/pipelines`** quanto no Studio (`#/pipelines/new`) concentra-se no modal **`Modelos & Actions`**, composto por dois catálogos nativos embarcados no BEAM sem dependências externas:

1. **Marketplace Offline-First de Pipelines (`WallyWest.Marketplace` · `/api/v1/marketplace*`)**: 6 blueprints corporativos bilíngues (`pt-BR` e `en`) de `.wally.json` pré-validados no linter e prontos para abrir no Studio (`Abrir no Studio`, `#/pipelines/new?blueprint=<slug>`), instanciar imediatamente na console (`Criar Pipeline`), chamar via API REST ou aplicar pela CLI `./bin/wally marketplace`.
2. **Step Actions Tipados da DAG (`WallyWest.Plugins` · `/api/v1/plugins*`)**: blocos imutáveis invocados em steps por `uses: "<nome>@<versao>"` com schema tipado de `inputs` e injeção exclusiva via variáveis de ambiente `WALLY_INPUT_<NOME>`, eliminando interpolação textual no shell (`422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN`).

> [!NOTE]
> Na `v0.9.0`, os outros dois domínios de extensibilidade operam em superfícies e comandos CLI separados para preservar fronteiras limpas de permissão:
> - **SDK de Plugins em Camadas CI/CD-First (Camada 1 zero-daemon + Camada 2 out-of-process, 100% desabilitado no Dia 0)**: `#/plugins` (`Catálogo & Instalados · Desenvolver (SDK)`) · `./bin/wally plugin-packages` → [SDK de Plugins em Camadas](#/docs/sdk-plugins-acoplamento-codigo).
> - **Servidor MCP para LLMs e IDEs**: `#/mcp` · `./bin/wally mcp` → [Servidor MCP e Control Plane Seguro para LLMs](#/docs/servidor-mcp-controle-llms).

```mermaid
flowchart LR
    Studio["Studio (#/pipelines/new · Modelos & Actions)"] -->|"Aba 1: 1 Clique / REST / CLI"| MP["WallyWest.Marketplace (6 Blueprints .wally.json)"]
    Studio -->|"Aba 2: Inserir uses + with"| Plugins["WallyWest.Plugins (6 Built-ins + POST /api/v1/plugins)"]
    CLI["CLI ./bin/wally marketplace | plugins"] --> MP
    CLI --> Plugins
    MP --> Lint["WallyWest.lint_pipeline/1 + Contract"]
    Lint --> Plugins
    Plugins -->|"Valida with -> injeta WALLY_INPUT_*"| Exec["wally-step-helper (uid 1001) / Container OCI"]
```

## Hub `Modelos & Actions` na Console e Marketplace Offline-First

Clique em **`Modelos & Actions`** no topo de **`#/pipelines`** ou dentro do Studio (**`#/pipelines/new`**). O modal exibe duas abas dedicadas: **Modelos de Pipeline (`.wally.json`)** — com 4 chips de filtro (`Todos`, `Cloud (EKS / AKS)`, `SecOps & CVEs`, `Node / Rust / Go`), busca instantânea e indicadores dos Step Actions e segredos de cofre exigidos — e **Step Actions do DAG (`uses`)**, onde você pode clicar em **`Aplicar no Step #N`**, **`+ Novo Step`** (dentro do Studio) ou **`Copiar snippet JSON`**. Todos os 6 blueprints residem compilados na release OTP e operam integralmente sem acesso à internet, inclusive em redes *air-gapped*:

![Modal Modelos & Actions exibindo os blueprints offline-first e filtros por categoria](/docs/img/marketplace-modelos-actions.png "Modal Modelos & Actions aberto em #/pipelines com filtros Cloud (EKS / AKS), SecOps & CVEs e Node / Rust / Go")

| Slug do Blueprint | Categoria | Stack / Alvo | Step Actions e Controles Incluídos | Segredos Esperados no Cofre |
| :--- | :--- | :--- | :--- | :--- |
| `aws-eks-gitops-deploy` | `cloud-aws` | Amazon EKS + ECR | `oci-hardened-build@1`, `secops-cve-scan@1`, publicação no ECR, gate manual SRE SoD (`forbid_trigger_author: true`) e `eks-rollout@1`. | `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` |
| `azure-aks-acr-deploy` | `cloud-azure` | Azure AKS + ACR | `oci-hardened-build@1`, `secops-cve-scan@1`, push no ACR, gate manual SRE SoD, `aks-rollout@1` e smoke check pós-deploy com `retry`. | `AZURE_CLIENT_ID`, `AZURE_CLIENT_SECRET`, `AZURE_TENANT_ID` |
| `nodejs-typescript-ci` | `ci-lang` | Node.js 22 & TypeScript | `node:22-alpine` com cache SHA-256 de `package-lock.json`, typecheck `tsc --noEmit`, relatórios JUnit XML, `node-ci-guard@1` e artefato `dist/`. | Nenhum |
| `rust-microservice-hardened` | `ci-lang` | Microsserviço Rust | `rust:1.85-alpine` com cache de `Cargo.lock`, `rustfmt`, `clippy -D warnings`, `cargo test --locked`, `secops-cve-scan@1` e `oci-hardened-build@1`. | Nenhum |
| `go-microservice-distroless` | `ci-lang` | Microsserviço Go 1.24 | `golang:1.24-alpine` (`CGO_ENABLED=0`) com cache de `go.sum`, `go vet`/`go test`, `sbom-cyclonedx@1` + `secops-cve-scan@1` paralelos e `oci-hardened-build@1`. | Nenhum |
| `secops-cve-sbom-gate` | `secops` | Governança Supply Chain | SAST (`semgrep` ou auditoria JSON limpa), `sbom-cyclonedx@1` e `secops-cve-scan@1` crítico em paralelo, gate SecOps SoD e atestação SHA-256 de release. | Nenhum |

### Consumindo Blueprints no Studio, pela CLI e via API REST

1. **Na Console Web (`Abrir no Studio` vs. `Criar Pipeline`)**: em cada card da aba *Modelos de Pipeline*, clique em **`Abrir no Studio`** (ou acesse `#/pipelines/new?blueprint=aws-eks-gitops-deploy`) para revisar e customizar steps, `parameters`, `concurrency` e gates SoD no editor visual antes de salvar; ou clique em **`Criar Pipeline`** para informar o nome inline e instanciar diretamente no controlador sem passar pelo editor.
2. **CLI oficial `./bin/wally marketplace`**:

```bash
# Listar blueprints em português ou inglês com filtro opcional de categoria e texto
./bin/wally marketplace list
./bin/wally marketplace list --lang en --category ci-lang -q rust

# Inspecionar o manifesto .wally.json completo de um blueprint
./bin/wally marketplace show secops-cve-sbom-gate

# Gravar .wally.json no repositório local e instanciar imediatamente no controlador (--apply)
./bin/wally marketplace init rust-microservice-hardened \
  -o .wally.json \
  --name payments-rust-ci \
  --force \
  --apply
```

3. **API REST (`/api/v1/marketplace*`)**:

```bash
# Consultar catálogo ou blueprint individual (retorna cabeçalho Content-Language: pt-BR | en)
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/marketplace?category=cloud-aws&lang=pt-BR"

curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/marketplace/secops-cve-sbom-gate?lang=pt-BR"

# Instanciar pipeline no controlador aplicando overrides opcionais (name, branches, runs_on, env, acl)
curl -fsS -X POST http://127.0.0.1:8390/api/v1/marketplace/aws-eks-gitops-deploy/instantiate \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "checkout-eks-prod",
    "branches": ["main"],
    "runs_on": ["linux", "eks-deployer"],
    "env": {
      "AWS_DEFAULT_REGION": "sa-east-1"
    }
  }'
```

## Step Actions Tipados (`uses: nome@versao` e `WALLY_INPUT_*`)

Enquanto os [Templates de Step (`08-templates-de-step-uses.md`)](#/docs/templates-de-step-uses) expandem placeholders textuais `${{ with.<chave> }}` diretamente na string de `commands`, os **Step Actions Tipados** (`WallyWest.Plugins`, `kind: "plugin"`) isolam dados de código executável:

- **Bloqueio estrutural de interpolação bruta (`422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN`)**: nenhum step de um Step Action pode conter `${{` em `commands` nem encadear templates textuais brutos. O controlador valida essa invariante tanto no registro (`POST /api/v1/plugins`) quanto na expansão da DAG, eliminando vetores de *command injection* via argumentos `with`.
- **Schema estrito de `inputs` com proteção anti-ReDoS**: cada input declara `name` (`^[a-z][a-z0-9_]{0,51}$`), `type` (`string`, `choice`, `boolean`, `integer` ou `number`), `required`, `default` opcional, lista fechada `choices` (até `32` opções para `choice`) ou expressão regular `pattern` ancorada automaticamente em `\A(?:...)\z` e avaliada no motor PCRE com limites `match_limit: 10_000` e `match_limit_recursion: 500` (teto de `4096` bytes UTF-8 sem bytes nulos).
- **Injeção exclusiva via `WALLY_INPUT_<NOME_EM_MAIUSCULAS>`**: os valores validados de `with` são convertidos para strings canônicas e injetados unicamente no vetor `env` do processo do step. O helper C11 `/usr/local/bin/wally-step-helper`, o `WallyWest.Sandbox` e o `JobExecutionBundle` de runners remotos (`WALLY_ROLE=runner`) preservam `WALLY_INPUT_*` até o runtime do step, enquanto chaves manuais `WALLY_*` em `pipeline.env`, `step.env`, `trigger.env` ou segredos do cofre continuam recusadas com `422 INVALID_ENV` / `RESERVED_SECRET_NAME` contra *spoofing*.

### Catálogo dos 6 Step Actions Built-in (`source: "builtin"`)

Os 6 Step Actions curados abaixo são imutáveis e funcionam tanto em steps POSIX (`exec`) quanto em containers OCI (`image:`):

| Step Action (`uses`) | Categoria | Inputs Declarados (`with` -> `WALLY_INPUT_*`) | Comportamento no Runtime |
| :--- | :--- | :--- | :--- |
| `secops-cve-scan@1` | `secops` | `target` (`"."`), `severity` (`"CRITICAL"`, `"HIGH,CRITICAL"`, `"MEDIUM,HIGH,CRITICAL"`), `fail_on_vuln` (`true`), `output_file` (`"reports/cve-scan.json"`) | Varre filesystem e lockfiles via Trivy, Grype ou auditoria POSIX determinística de manifestos, gerando saída JSON estruturada. |
| `sbom-cyclonedx@1` | `secops` | `target` (`"."`), `format` (`"cyclonedx-json"` ou `"spdx-json"`), `output_file` (`"reports/sbom.cdx.json"`) | Gera inventário SBOM CycloneDX 1.5 ou SPDX 2.3 em JSON usando Syft, Trivy ou inventário POSIX auditável. |
| `oci-hardened-build@1` | `containers` | `image_tag` *(obrigatório)*, `dockerfile` (`"Dockerfile"`), `context` (`"."`), `target_stage` (`""`) | Constrói imagem OCI multi-stage com Podman ou Docker validando caminhos relativos contra *path traversal* (`..`). |
| `eks-rollout@1` | `cloud-aws` | `cluster_name` *(obrig.)*, `aws_region` (`"us-east-1"`), `namespace` (`"default"`), `deployment` *(obrig.)*, `container` *(obrig.)*, `image_uri` *(obrig.)*, `rollout_timeout` (`"180s"`) | Gera `kubeconfig` temporário `0600` (`trap EXIT`), atualiza a imagem do Deployment no Amazon EKS e aguarda `kubectl rollout status`. |
| `aks-rollout@1` | `cloud-azure` | `resource_group` *(obrig.)*, `cluster_name` *(obrig.)*, `namespace` (`"default"`), `deployment` *(obrig.)*, `container` *(obrig.)*, `image_uri` *(obrig.)*, `rollout_timeout` (`"180s"`) | Obtém credenciais efêmeras `0600` via `az aks get-credentials`, atualiza o Deployment no Azure AKS e confirma convergência do rollout. |
| `node-ci-guard@1` | `ci-lang` | `working_dir` (`"."`), `audit_level` (`"low"`, `"moderate"`, `"high"`, `"critical"`), `run_lint` (`true`), `run_build` (`true`) | Instala dependências com `--ignore-scripts`, aplica `npm audit --audit-level` e executa scripts `lint` e `build` condicionais. |

### Inspecionando e Invocando Step Actions pela CLI e em `.wally.json`

Use `./bin/wally plugins` (ou o alias ergonômico `./bin/wally actions`) para listar o catálogo ou inspecionar as variáveis `WALLY_INPUT_*` exportadas por uma versão específica:

```bash
./bin/wally plugins list
./bin/wally plugins list --category secops --source builtin
./bin/wally plugins get secops-cve-scan@1
```

Em `.wally.json`, declare `uses` e o objeto `with` no step (`key` e `name` permanecem obrigatórios no nó da DAG):

```jsonc
{
  "$schema": "http://127.0.0.1:8390/schema/wally.schema.json",
  "name": "supply-chain-verification",
  "steps": [
    {
      "key": "sbom",
      "name": "Gerar SBOM CycloneDX",
      "uses": "sbom-cyclonedx@1",
      "with": {
        "target": ".",
        "format": "cyclonedx-json",
        "output_file": "reports/sbom.cdx.json"
      },
      "paths": ["reports/sbom.cdx.json"]
    },
    {
      "key": "cve_gate",
      "name": "Bloquear CVEs Altas e Críticas",
      "uses": "secops-cve-scan@1",
      "with": {
        "target": ".",
        "severity": "HIGH,CRITICAL",
        "fail_on_vuln": true,
        "output_file": "reports/cve.json"
      },
      "paths": ["reports/cve.json"],
      "needs": ["sbom"]
    }
  ]
}
```

Se `with` omitir um input obrigatório sem `default`, enviar uma chave não declarada ou violar o tipo/`choices`/`pattern`, `POST /api/v1/pipelines/lint` e o save da pipeline recusam imediatamente com `422 MISSING_PLUGIN_INPUT`, `422 UNKNOWN_PLUGIN_INPUT` ou `422 INVALID_PLUGIN_INPUT`.

### Publicando Step Actions Customizados (`POST /api/v1/plugins`)

Equipes de plataforma podem registrar Step Actions próprios via `POST /api/v1/plugins` (exige `:pipelines_write`, persiste em `templates.json` incluído no hot-backup `.tgz` e grava evento em `audit.jsonl`). Cada par `name@version` publicado é imutável (`409 PLUGIN_VERSION_EXISTS` em tentativas de sobrescrita):

```bash
curl -fsS -X POST http://127.0.0.1:8390/api/v1/plugins \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "helm-lint-chart",
    "version": 1,
    "title": "Helm Chart Strict Lint",
    "category": "kubernetes",
    "tags": ["helm", "kubernetes", "lint"],
    "inputs": [
      {
        "name": "chart_dir",
        "type": "string",
        "default": "charts/app",
        "pattern": "^[A-Za-z0-9._/-]{1,128}$",
        "description": "Caminho relativo do chart Helm."
      },
      {
        "name": "strict",
        "type": "boolean",
        "default": true,
        "description": "Falha o step caso helm lint reporte warnings."
      }
    ],
    "steps": [
      {
        "key": "helm_lint",
        "name": "Executar Helm Lint",
        "timeout_seconds": 120,
        "commands": [
          "case \"$WALLY_INPUT_CHART_DIR\" in \"\"|/*|-*|*../*|../*|*/..|..) exit 2 ;; esac",
          "if [ \"$WALLY_INPUT_STRICT\" = \"true\" ]; then helm lint --strict \"$WALLY_INPUT_CHART_DIR\"; else helm lint \"$WALLY_INPUT_CHART_DIR\"; fi"
        ]
      }
    ]
  }'
```

> [!WARNING]
> Qualquer ocorrência de `${{` dentro de `commands` em um Step Action faz o controlador rejeitar o payload com `422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN`. Consuma sempre `$WALLY_INPUT_<NOME>` entre aspas duplas no shell POSIX.
