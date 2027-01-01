---
title: "Matrix Builds, Dynamic Child DAGs and Reusable Workflows"
slug: "matrix-dags-dinamicos-e-workflows-reusaveis"
sidebar_position: 14
category: "guia-de-steps-e-dag"
order: 14
version: "0.9.0"
---

# Matrix Builds, Dynamic Child DAGs and Reusable Workflows

The `v1.1` contract compiler adds four composition primitives to eliminate repetitive step definitions across multi-runtime test suites, large polyglot monorepos, and internal developer platforms: **`strategy.matrix`**, **bounded dynamic child DAGs (`.wally.child.json`)**, **tag/SHA-pinned cross-repository reusable workflows**, and **read-only federation of organizational `wally-marketplace.json` catalogs**.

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

## 1. Declarative Matrix Builds (`strategy.matrix`)

When a step defines `strategy.matrix`, the compiler computes the deterministic cartesian product of all axes, removes `exclude` matches, appends `include` overrides, and automatically rewrites downstream `needs` references targeting the logical matrix key into a full fan-in barrier.

### 1.1 Complete `.wally.json` Example (`include`, `exclude`, `fail_fast`, `max_parallel`)

```json
{
  "name": "multi-runtime-ci",
  "steps": [
    {
      "key": "lint",
      "name": "Static Formatting Check",
      "commands": ["mix format --check-formatted"]
    },
    {
      "key": "test_matrix",
      "name": "Multi-Version ExUnit Suite",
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
        "printf 'Testing Elixir=%s OTP=%s DB=%s FIPS=%s\n' \"$WALLY_MATRIX_ELIXIR\" \"$WALLY_MATRIX_OTP\" \"$WALLY_MATRIX_DB\" \"${WALLY_MATRIX_FIPS_MODE:-off}\"",
        "WALLY_STORAGE_DRIVER=\"$WALLY_MATRIX_DB\" mix test"
      ]
    },
    {
      "key": "release_bundle",
      "name": "Package Release After Fan-In",
      "needs": ["test_matrix"],
      "commands": [
        "echo 'Every cell in test_matrix succeeded'"
      ]
    }
  ]
}
```

### 1.2 Zero-Interpolation `WALLY_MATRIX_*` Injection and Scale Guardrails

| Property / Guardrail | Runtime Behavior |
| :--- | :--- |
| **`WALLY_MATRIX_<UPPER_KEY>`** | Cell values are injected strictly as typed OS environment variables (explicitly allowed through `wally-step-helper`) rather than `${{` text substitution inside `commands`. The only structural placeholder permitted is `${matrix.<axis>}` inside `runs_on` routing tags (e.g., `"runs_on": ["linux", "${matrix.arch}"]`). |
| **`max_parallel`** | Caps how many expanded cells from that matrix group can hold execution slots concurrently (`1..256`). |
| **`fail_fast`** | When `true` (default), the first cell transitioning to `failed` immediately cancels (`SIGTERM` / `lease.cancel`) all remaining queued or running cells in the group. |
| **256-Cell Ceiling (`WALLY_MAX_MATRIX_CELLS`)** | Protects the cluster against cartesian bombs: any matrix producing more than `256` cells per run after `include`/`exclude` fails validation with `422 MATRIX_CELL_LIMIT_EXCEEDED`. |
| **Automatic `needs` Fan-In** | Downstream steps declare `"needs": ["test_matrix"]` once and automatically wait for every expanded cell of `test_matrix`. |

---

## 2. Bounded Dynamic Child DAGs for Monorepos (`.wally.child.json`)

In large polyglot monorepos (`Cargo` workspaces, `Nx`, `Turborepo`, `Bazel`, or `Mix` umbrellas with dozens of packages), a fast discovery step can inspect `git diff` and emit only the affected downstream subgraph at runtime via `.wally.child.json`.

### 2.1 Opting In with `"allow_dynamic_steps": true`

Regular steps cannot mutate the active run graph (`allow_dynamic_steps: false` by default). Only steps declaring `"allow_dynamic_steps": true` can emit `.wally.child.json`, which the controller parses through `WallyWest.Contract` and Kahn's topological validator before splicing into the live run.

```json
{
  "name": "monorepo-selective-ci",
  "steps": [
    {
      "key": "discover_changes",
      "name": "Detect Affected Crates",
      "allow_dynamic_steps": true,
      "paths": [".wally.child.json"],
      "commands": [
        "cat <<'EOF' > \"$WALLY_ARTIFACTS/.wally.child.json\"",
        "{",
        "  \"steps\": [",
        "    {",
        "      \"key\": \"test_ledger\",",
        "      \"name\": \"Test crates/ledger\",",
        "      \"commands\": [\"cargo test -p ledger\"]",
        "    },",
        "    {",
        "      \"key\": \"test_settlement\",",
        "      \"name\": \"Test crates/settlement\",",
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
      "name": "Monorepo Verification Gate",
      "needs": ["discover_changes"],
      "commands": [
        "echo 'All dynamic child steps emitted by discover_changes passed'"
      ]
    }
  ]
}
```

### 2.2 Recursion Depth and Step-Budget Enforcement

- **Maximum Recursion Depth (`max_depth: 2`)**: a root step (`depth 0`) may emit child steps (`depth 1`), and at most one nested generation (`depth 2`); deeper recursion is rejected fail-closed with `422 DYNAMIC_DAG_MAX_DEPTH_EXCEEDED`.
- **Per-Run Step Cap (`500` total steps)**: the combined count of static steps, expanded matrix cells, and dynamic child steps in a single run cannot exceed `500` (`WALLY_MAX_RUN_STEPS=500`, `422 RUN_STEP_BUDGET_EXCEEDED`), bounding controller RAM and queue table cardinality.
- **SoD Preservation and Fork Denial**: child steps inherit the immutable `triggered_by` principal for `forbid_trigger_author` approval gates and are **blocked on untrusted external fork Pull Requests** (`202 FORK_MR_BLOCKED` / `403 FORK_DYNAMIC_STEPS_FORBIDDEN`).

---

## 3. Tag/SHA-Pinned Cross-Repository Reusable Workflows

Platform engineering teams can maintain golden deployment and compliance workflows in a central repository and call them from any microservice repository using `<provider>:<owner>/<repo>/<path>@<tag-or-40hex-sha>`:

```json
{
  "name": "checkout-service-prod",
  "steps": [
    {
      "key": "unit_tests",
      "name": "Run Unit Suite",
      "commands": ["mix test"]
    },
    {
      "key": "prod_rollout",
      "name": "Golden Production Rollout",
      "needs": ["unit_tests"],
      "uses": "github:org/templates/.wally/deploy.json@v1.0.0",
      "with": {
        "cluster": "eks-us-east-1-prod",
        "namespace": "checkout",
        "image_tag": "1.8.2"
      },
      "secrets": ["DEPLOY_KEY", "SLACK_RELEASE_WEBHOOK"]
    }
  ]
}
```

### 3.1 Immutable Ref Pinning and Explicit Secret Isolation (`secrets`)

1. **Mandatory Tag or 40-Hex Commit SHA Pinning**: mutable branch names such as `@main` or `@HEAD` are rejected with `422 UNPINNED_REUSABLE_WORKFLOW_REF`. Always pin a release tag (`@v1.0.0`) or a full 40-character commit SHA (`@9e7aa3c4f1d28b90e1a2c3d4e5f60718293a4b5c`). Remote definitions are fetched strictly through `Contents: Read-only` / `read_repository` SCM connector tokens.
2. **Zero-Trust Secret Scoping**:
   - **Omitted or `[]` (default)**: zero vault secrets are exposed to the called workflow.
   - **Explicit allowlist (`"secrets": ["DEPLOY_KEY"]`)**: only the named secrets already authorized for the caller pipeline and branch are passed into the expanded workflow steps.
   - **Same-org inheritance (`"secrets": "inherit"`)**: allowed only when the reusable workflow resides under the exact same SCM organization or top-level group as the caller (`403 CROSS_ORG_SECRET_INHERIT_FORBIDDEN` otherwise).

---

## 4. Read-Only Marketplace Catalog Federation (`wally-marketplace.json`)

On top of the 6 offline-first blueprints bundled in the Wally West release, organizations can federate internal Git repositories hosting a `wally-marketplace.json` manifest so platform-curated blueprints appear directly inside Studio's **Templates & Actions** modal and `./bin/wally marketplace`.

### 4.1 `wally-marketplace.json` Repository Schema

```json
{
  "schema_version": "1",
  "catalog_id": "acme-golden-paths",
  "title": "Acme Platform Engineering Catalog",
  "blueprints": [
    {
      "slug": "acme-opentofu-plan-apply",
      "title": "OpenTofu Plan + SoD Gate + OIDC Apply",
      "category": "cloud",
      "summary": "SHA-256 verified OpenTofu plan artifact with segregated manual approval and AWS STS OIDC.",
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

### 4.2 Registering and Syncing Federated Catalogs (`/api/v1/marketplace/catalogs`)

```bash
# 1. Register a read-only organizational catalog (GitHub or GitLab):
curl -fsS -X POST http://127.0.0.1:8390/api/v1/marketplace/catalogs \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "id": "acme-golden-paths",
    "name": "Acme Platform Engineering Catalog",
    "provider": "github",
    "repo": "acme/platform-blueprints",
    "ref": "v1.2.0",
    "file_path": "wally-marketplace.json"
  }' | jq .

# 2. List federated catalogs and inspect their last synced SHA-256 digest:
curl -fsS http://127.0.0.1:8390/api/v1/marketplace/catalogs \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" | jq .

# 3. Trigger an immediate read-only resync:
curl -fsS -X POST http://127.0.0.1:8390/api/v1/marketplace/catalogs/acme-golden-paths/sync \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" | jq .
```

Every federated blueprint runs through `WallyWest.lint_pipeline/1` during ingestion: malformed blueprints or attempts to shadow built-in official slugs are rejected with `422 INVALID_CATALOG_BLUEPRINT` without disrupting the local offline-first catalog.
