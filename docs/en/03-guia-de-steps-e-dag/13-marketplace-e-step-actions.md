---
title: "Pipeline Marketplace and Typed Step Actions"
slug: "marketplace-e-step-actions"
sidebar_position: 13
category: "guia-de-steps-e-dag"
order: 13
related_route: "#/pipelines/new"
version: "0.9.0"
---

# Pipeline Marketplace and Typed Step Actions

In `v0.9.0`, reusable DAG authoring from both the **`#/pipelines`** list and Pipeline Studio (`#/pipelines/new`) is centered on the **`Templates & Actions`** modal, backed by two zero-dependency catalogs embedded in the BEAM runtime:

1. **Offline-First Pipeline Marketplace (`WallyWest.Marketplace` · `/api/v1/marketplace*`)**: 6 curated bilingual (`pt-BR` and `en`) `.wally.json` blueprints pre-validated by the linter and ready to preload in Studio (`Open in Studio`, `#/pipelines/new?blueprint=<slug>`), instantiate inline from the modal (`Create Pipeline`), call over REST, or write via `./bin/wally marketplace`.
2. **Typed DAG Step Actions (`WallyWest.Plugins` · `/api/v1/plugins*`)**: immutable step building blocks invoked via `uses: "<name>@<version>"` with a strict `inputs` schema and exclusive `WALLY_INPUT_<NAME>` environment binding that eliminates shell string interpolation (`422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN`).

> [!NOTE]
> In `v0.9.0`, the other two extensibility domains run on separate console surfaces and CLI namespaces to preserve clean permission boundaries:
> - **CI/CD-First Layered Plugin SDK (Layer 1 zero-daemon + Layer 2 out-of-process, 100% disabled on Day 0)**: `#/plugins` (`Catalog & Installed · Develop (SDK)`) · `./bin/wally plugin-packages` → [Layered Plugin SDK](#/docs/sdk-plugins-acoplamento-codigo).
> - **MCP Server for LLMs & IDEs**: `#/mcp` · `./bin/wally mcp` → [MCP Server and Secure LLM Control Plane](#/docs/servidor-mcp-controle-llms).

```mermaid
flowchart LR
    Studio["Studio (#/pipelines/new · Templates & Actions)"] -->|"Tab 1: 1-Click / REST / CLI"| MP["WallyWest.Marketplace (6 .wally.json Blueprints)"]
    Studio -->|"Tab 2: Insert uses + with"| Plugins["WallyWest.Plugins (6 Built-ins + POST /api/v1/plugins)"]
    CLI["CLI ./bin/wally marketplace | plugins"] --> MP
    CLI --> Plugins
    MP --> Lint["WallyWest.lint_pipeline/1 + Contract"]
    Lint --> Plugins
    Plugins -->|"Validates with -> injects WALLY_INPUT_*"| Exec["wally-step-helper (uid 1001) / OCI Container"]
```

## `Templates & Actions` Modal and Offline-First Marketplace

Click **`Templates & Actions`** in the header of **`#/pipelines`** or inside Studio (**`#/pipelines/new`**). The modal exposes two tabs: **Pipeline Templates (`.wally.json`)** — with 4 category filter chips (`All`, `Cloud (EKS / AKS)`, `SecOps & CVEs`, `Node / Rust / Go`), instant search, and badges for required Step Actions and vault secrets — and **DAG Step Actions (`uses`)**, where you can click **`Apply to Step #N`**, **`+ New Step`** (inside Studio), or **`Copy JSON snippet`**. All 6 official blueprints ship compiled inside the OTP release and require zero outbound internet calls, operating cleanly in air-gapped environments:

![Templates & Actions modal displaying the offline-first blueprints and category filters](/docs/img/en-marketplace-modelos-actions.png "Templates & Actions modal opened from #/pipelines with Cloud (EKS / AKS), SecOps & CVEs, and Node / Rust / Go filters")

| Blueprint Slug | Category | Target Stack | Included Step Actions and Controls | Expected Vault Secrets |
| :--- | :--- | :--- | :--- | :--- |
| `aws-eks-gitops-deploy` | `cloud-aws` | Amazon EKS + ECR | `oci-hardened-build@1`, `secops-cve-scan@1`, ECR push, SRE SoD manual gate (`forbid_trigger_author: true`), and `eks-rollout@1`. | `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` |
| `azure-aks-acr-deploy` | `cloud-azure` | Azure AKS + ACR | `oci-hardened-build@1`, `secops-cve-scan@1`, ACR push, SRE SoD manual gate, `aks-rollout@1`, and retried post-deploy smoke check. | `AZURE_CLIENT_ID`, `AZURE_CLIENT_SECRET`, `AZURE_TENANT_ID` |
| `nodejs-typescript-ci` | `ci-lang` | Node.js 22 & TypeScript | `node:22-alpine` with SHA-256 `package-lock.json` cache, `tsc --noEmit` typecheck, JUnit XML reports, `node-ci-guard@1`, and `dist/` artifacts. | None |
| `rust-microservice-hardened` | `ci-lang` | Rust Microservice | `rust:1.85-alpine` with `Cargo.lock` cache, `rustfmt`, `clippy -D warnings`, `cargo test --locked`, `secops-cve-scan@1`, and `oci-hardened-build@1`. | None |
| `go-microservice-distroless` | `ci-lang` | Go 1.24 Microservice | `golang:1.24-alpine` (`CGO_ENABLED=0`) with `go.sum` cache, `go vet`/`go test`, parallel `sbom-cyclonedx@1` + `secops-cve-scan@1`, and `oci-hardened-build@1`. | None |
| `secops-cve-sbom-gate` | `secops` | Supply-Chain Governance | Parallel SAST (`semgrep` or clean JSON audit), `sbom-cyclonedx@1`, critical `secops-cve-scan@1`, SecOps SoD gate, and SHA-256 release attestation. | None |

### Using Blueprints in Studio, CLI, and REST API

1. **In the Web Console (`Open in Studio` vs. `Create Pipeline`)**: on any card under *Pipeline Templates*, click **`Open in Studio`** (or visit `#/pipelines/new?blueprint=aws-eks-gitops-deploy`) to inspect and customize steps, `parameters`, `concurrency` rules, and SoD gates visually before saving; or click **`Create Pipeline`** to enter a name inline and instantiate it immediately on the controller.
2. **Official CLI (`./bin/wally marketplace`)**:

```bash
# List blueprints in English or Portuguese with optional category and search filters
./bin/wally marketplace list --lang en
./bin/wally marketplace list --lang en --category ci-lang -q rust

# Inspect the full rendered .wally.json blueprint
./bin/wally marketplace show secops-cve-sbom-gate --lang en

# Write .wally.json locally and immediately instantiate it on the controller (--apply)
./bin/wally marketplace init rust-microservice-hardened \
  -o .wally.json \
  --name payments-rust-ci \
  --lang en \
  --force \
  --apply
```

3. **REST API (`/api/v1/marketplace*`)**:

```bash
# Browse catalog or fetch a single blueprint (sets Content-Language: en | pt-BR)
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/marketplace?category=cloud-aws&lang=en"

curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/marketplace/secops-cve-sbom-gate?lang=en"

# Instantiate a pipeline from a blueprint with optional overrides (name, branches, runs_on, env, acl)
curl -fsS -X POST http://127.0.0.1:8390/api/v1/marketplace/aws-eks-gitops-deploy/instantiate \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "lang": "en",
    "name": "checkout-eks-prod",
    "branches": ["main"],
    "runs_on": ["linux", "eks-deployer"],
    "env": {
      "AWS_DEFAULT_REGION": "sa-east-1"
    }
  }'
```

## Typed Step Actions (`uses: name@version` and `WALLY_INPUT_*`)

Unlike [Step Templates (`08-templates-de-step-uses.md`)](#/docs/templates-de-step-uses), which substitute `${{ with.<key> }}` text placeholders directly inside `commands`, **Typed Step Actions** (`WallyWest.Plugins`, `kind: "plugin"`) enforce a strict boundary between caller inputs and shell code:

- **Raw interpolation forbidden (`422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN`)**: Step Action steps cannot contain `${{` anywhere in `commands` or chain into raw text templates. The controller enforces this check both at publication time (`POST /api/v1/plugins`) and during DAG expansion, eliminating command-injection vectors through `with` arguments.
- **Typed `inputs` schema with anti-ReDoS protection**: each declared input defines `name` (`^[a-z][a-z0-9_]{0,51}$`), `type` (`string`, `choice`, `boolean`, `integer`, or `number`), `required`, an optional `default`, an allowed `choices` list (up to `32` items for `choice`), or a regular expression `pattern` automatically anchored as `\A(?:...)\z` and executed under PCRE `match_limit: 10_000` and `match_limit_recursion: 500` caps (`4096`-byte UTF-8 ceiling, null bytes rejected).
- **Exclusive `WALLY_INPUT_<UPPER_NAME>` environment binding**: validated `with` arguments are converted to canonical strings and injected solely into the step process `env` vector. The C11 `/usr/local/bin/wally-step-helper`, `WallyWest.Sandbox`, and remote `WALLY_ROLE=runner` execution bundles explicitly forward `WALLY_INPUT_*` to the step process, while manual `WALLY_*` keys in `pipeline.env`, `step.env`, `trigger.env`, or vault secrets remain blocked (`422 INVALID_ENV` / `RESERVED_SECRET_NAME`) to prevent input spoofing.

### Built-in Step Actions Catalog (`source: "builtin"`)

The 6 curated Step Actions below are immutable and run across both POSIX (`exec`) and OCI container (`image:`) steps:

| Step Action (`uses`) | Category | Declared Inputs (`with` -> `WALLY_INPUT_*`) | Runtime Behavior |
| :--- | :--- | :--- | :--- |
| `secops-cve-scan@1` | `secops` | `target` (`"."`), `severity` (`"CRITICAL"`, `"HIGH,CRITICAL"`, `"MEDIUM,HIGH,CRITICAL"`), `fail_on_vuln` (`true`), `output_file` (`"reports/cve-scan.json"`) | Scans filesystem and lockfiles via Trivy, Grype, or a deterministic POSIX manifest audit, writing structured JSON output. |
| `sbom-cyclonedx@1` | `secops` | `target` (`"."`), `format` (`"cyclonedx-json"` or `"spdx-json"`), `output_file` (`"reports/sbom.cdx.json"`) | Generates a CycloneDX 1.5 or SPDX 2.3 JSON Software Bill of Materials via Syft, Trivy, or an auditable POSIX manifest inventory. |
| `oci-hardened-build@1` | `containers` | `image_tag` *(required)*, `dockerfile` (`"Dockerfile"`), `context` (`"."`), `target_stage` (`""`) | Builds multi-stage OCI images with Podman or Docker while checking relative paths against `..` traversal. |
| `eks-rollout@1` | `cloud-aws` | `cluster_name` *(req.)*, `aws_region` (`"us-east-1"`), `namespace` (`"default"`), `deployment` *(req.)*, `container` *(req.)*, `image_uri` *(req.)*, `rollout_timeout` (`"180s"`) | Writes a temporary `0600` `kubeconfig` (`trap EXIT`), updates the Amazon EKS Deployment image, and waits for `kubectl rollout status`. |
| `aks-rollout@1` | `cloud-azure` | `resource_group` *(req.)*, `cluster_name` *(req.)*, `namespace` (`"default"`), `deployment` *(req.)*, `container` *(req.)*, `image_uri` *(req.)*, `rollout_timeout` (`"180s"`) | Acquires ephemeral `0600` credentials via `az aks get-credentials`, updates the Azure AKS Deployment, and verifies rollout convergence. |
| `node-ci-guard@1` | `ci-lang` | `working_dir` (`"."`), `audit_level` (`"low"`, `"moderate"`, `"high"`, `"critical"`), `run_lint` (`true`), `run_build` (`true`) | Installs dependencies with `--ignore-scripts`, enforces `npm audit --audit-level`, and runs conditional `lint` and `build` scripts. |

### Inspecting and Invoking Step Actions via CLI and `.wally.json`

Use `./bin/wally plugins` (or the ergonomic alias `./bin/wally actions`) to list available Step Actions or inspect the `WALLY_INPUT_*` environment bindings of a specific version:

```bash
./bin/wally plugins list
./bin/wally plugins list --category secops --source builtin
./bin/wally plugins get secops-cve-scan@1
```

In `.wally.json`, set `uses` and `with` on the step (`key` and `name` remain required on the calling DAG node):

```jsonc
{
  "$schema": "http://127.0.0.1:8390/schema/wally.schema.json",
  "name": "supply-chain-verification",
  "steps": [
    {
      "key": "sbom",
      "name": "Generate CycloneDX SBOM",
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
      "name": "Block High and Critical CVEs",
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

If `with` omits a required input without a `default`, passes an undeclared key, or violates the declared `type`, `choices`, or `pattern`, `POST /api/v1/pipelines/lint` and pipeline save reject the payload immediately with `422 MISSING_PLUGIN_INPUT`, `422 UNKNOWN_PLUGIN_INPUT`, or `422 INVALID_PLUGIN_INPUT`.

### Publishing Custom Step Actions (`POST /api/v1/plugins`)

Platform engineering teams can publish organization-specific Step Actions via `POST /api/v1/plugins` (requires `:pipelines_write`, persists to `templates.json` inside atomic `.tgz` hot backups, and records an entry in `audit.jsonl`). Every published `name@version` pair is immutable (`409 PLUGIN_VERSION_EXISTS` on duplicate versions):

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
        "description": "Relative path to the Helm chart directory."
      },
      {
        "name": "strict",
        "type": "boolean",
        "default": true,
        "description": "Fail the step when helm lint reports warnings."
      }
    ],
    "steps": [
      {
        "key": "helm_lint",
        "name": "Run Helm Lint",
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
> Any `${{` substring inside `commands` of a Step Action causes the controller to reject the payload with `422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN`. Always read `$WALLY_INPUT_<NAME>` environment variables double-quoted inside POSIX shell commands.
