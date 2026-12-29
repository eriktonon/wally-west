---
title: "Roadmap, limits and features that are not supported yet"
slug: "roadmap-limites-e-features"
sidebar_position: 6
category: "operacao-e-deploy"
order: 6
version: "0.9.0"
---

# Roadmap, limits and features that are not supported yet

This page separates what is **implemented and verified** in Wally West `v0.9.0` from items that remain **planned for future releases (`v1.0.0+`)** or outside the Zero-SQL architectural scope.

## Delivered and Supported Capabilities (`v0.9.0`)

Every item below ships in production code, is covered by the ExUnit suite, and has copy-paste procedures in the operational guides:

| Capability | Status | Guide Reference |
| :--- | :---: | :--- |
| CI/CD-First Plugin SDK v1 Unification (`WallyWest.PluginHost`, `WallyWest.PluginEvents`, `WallyWest.PluginTaskSupervisor`, 100% disabled on Day 0 at `#/plugins` with 2 tabs `Catalog & Installed` and `Develop (SDK)`, `pin_to_menu: false` sidebar protection, Layer 1 zero-daemon `iframe sandbox="allow-scripts"` + `MessageChannel` with 3 bundled `priv/bundled-plugins/*.tgz` packages — `artifact-inspector`, `dora-delivery`, and `finops-estimator` — and Layer 2 out-of-process `/api/v1/x/<id>/*` gateway with Ed25519 STS + JWKS, `wally_plg_` + OBO `X-Wally-On-Behalf-Of`, 7 closed permissions including `runs:artifacts:read`, `AES-256-GCM` encrypted HMAC `X-Wally-Signature` webhooks, strict `:verify_peer` TLS + Post-Quantum S2S suites, automated GHCR `.github/workflows/release.yml` workflow, `cost-explorer` example, and `./bin/wally plugin-packages`) | ✅ Implemented (`v0.9.0`) | [Layered Plugin SDK](#/docs/sdk-plugins-acoplamento-codigo) and `docs/ARCHITECTURE-plugin-sdk-v080.md` |
| Fail-closed RBAC hardening (Bearer tokens with `roles == []` now return `403`, and standalone `wally:api` no longer grants `:vault_manage`, `:pipelines_write`, or `:runs_operate`) | ✅ Implemented (`v0.9.0`) | [HTTP Contract for `/api/v1`](#/docs/contrato-http-api-v1-e-telemetria) |
| MCP Server & Secure LLM Control Plane (`#/mcp`, `POST /api/v1/mcp` Streamable HTTP `2025-03-26`, `GET/PUT /api/v1/mcp/config`, `./bin/wally mcp`, `WALLY_MCP_MODE=read_only\|author_only\|full` + `WALLY_MCP_MODE_LOCKED`, 14 tools enforcing `forbid_trigger_author` SoD, 4 `wally://*` resources, and 3 prompts) | ✅ Implemented (`v0.7.0`) | [MCP Server & LLM Control Plane](#/docs/servidor-mcp-controle-llms) and [HTTP Contract for `/api/v1`](#/docs/contrato-http-api-v1-e-telemetria) |
| Offline-First Pipeline Marketplace & Typed Step Actions (Studio `Templates & Actions` modal, 6 `.wally.json` blueprints, 6 `uses: name@version` Step Actions with `WALLY_INPUT_*` zero-shell-interpolation `422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN`, `POST /api/v1/plugins`, and `./bin/wally marketplace` / `./bin/wally plugins`) | ✅ Implemented (`v0.7.0`) | [Marketplace & Typed Step Actions](#/docs/marketplace-e-step-actions) |
| Outbound Auto-Sync `WallyWest.ScmPoller` (`WALLY_SCM_POLL_SECONDS=25`, `If-None-Match` `ETag`/`304`, zero inbound ports behind LAN/NAT) and on-demand `POST /api/v1/pipelines/:id/sync` (`Contents: Read-only`) | ✅ Implemented (`v0.7.0`) | [GitHub Connector](#/docs/conector-github) and [HTTP Contract for `/api/v1`](#/docs/contrato-http-api-v1-e-telemetria) |
| Strict contract field validation (`422 UNKNOWN_PIPELINE_FIELD` / `UNKNOWN_STEP_FIELD` with typo hints), raw JSONC over `application/json`, and Studio Progressive Disclosure (`?v=craft48`) | ✅ Implemented (`v0.7.0`) | [Creating a Pipeline & Shell/OCI Steps](#/docs/criando-pipeline-e-step-shell) |
| Fail-closed `GET /ready` (`/api/v1/ready`) probe, zero-DNS `O(1)` `/health`, and fail-closed `DETS` boot (`Queue`, `Integrations`, `Runners`) | ✅ Implemented (`v0.7.0`) | [HTTP Contract for `/api/v1`](#/docs/contrato-http-api-v1-e-telemetria) |
| Zero-downtime atomic `.tgz` (`0600`) hot backup of all 3 `DETS` tables, `audit.jsonl`, `templates.json`, `plugins.json` (without `webhook_secret`), and `plugin-packages/*.tgz` (`POST /api/v1/system/backup` + `./bin/wally backup`) | ✅ Implemented (`v0.7.0`) | [Backup, restore, upgrade and rotation](#/docs/backup-restore-upgrade-e-rotacao) |
| Zero-downtime `WALLY_MASTER_KEY` rotation via `WALLY_MASTER_KEY_PREVIOUS` + `POST /api/v1/system/vault/rekey` | ✅ Implemented (`v0.7.0`) | [Backup, restore, upgrade and rotation](#/docs/backup-restore-upgrade-e-rotacao) |
| Native `docker-compose.yml` interpolation of `WALLY_ARTIFACT_S3_*`, `WALLY_OCI_RUNTIME`, `WALLY_WORK_DIR`, `WALLY_HOST_WORK_DIR`, and the `oci-dind` profile | ✅ Implemented (`v0.7.0`) | [Docker Compose & Variables](#/docs/instalacao-docker-compose-e-variaveis) |
| Applicable Kubernetes manifests in `k8s/00..05-*.yaml` compliant with `PodSecurity: restricted` | ✅ Implemented (`v0.7.0`) | [Deployment Topologies](#/docs/topologias-oneall-sem-salus-runners-e-kubernetes) |
| Hardened `systemd` unit (`deploy/systemd/wally-west.service`) and 6 SRE Prometheus alert rules (`deploy/prometheus-alerts.yml`) | ✅ Implemented (`v0.7.0`) | [Deployment Topologies](#/docs/topologias-oneall-sem-salus-runners-e-kubernetes) |
| Unified POSIX `/bin/sh -e` session (`exec` & `oci`), `./bin/wally` CLI, JSONC (`//`, `/* */`), `env: {}`, and `/schema/wally.schema.json` | ✅ Implemented (`v0.7.0`) | [Creating a Pipeline & Shell/OCI Steps](#/docs/criando-pipeline-e-step-shell) |
| Multi-Forge GitOps (`GitLab` + `GitHub` catalog/status), monorepos (`file_path` + `on.paths`), and auto-routed webhooks without `?pipeline_id=` | ✅ Implemented (`v0.7.0`) | [Pipeline as Code `.wally.json`](#/docs/pipeline-as-code-catalogo-webhook) and [GitHub Connector](#/docs/conector-github) |
| Pluggable IAM (`LocalBearer` with `X-Forwarded-For` anti-bypass guard, `OIDC / JWKS`, `Salus PQC`), Toggleable Console, and `WALLY_ROLE` + `runs_on` fleet | ✅ Implemented (`v0.7.0`) | [AES-256-GCM Vault](#/docs/visao-geral-cofre-aes-256-gcm) and [Remote Runner Fleet](#/docs/frota-runners-remotos-e-runs-on) |
| GZIP Tiered Storage (`.log.gz`), Cold Archive (`.jsonl.gz`), Scale Advisor, and SHA-256 verified S3/MinIO replication | ✅ Implemented (`v0.7.0`) | [Tiered Storage & Scale Advisor](#/docs/armazenamento-em-camadas-historico-e-escala) |

## Current Limits and Future Roadmap (`v1.0.0+`)

Do not treat items in this table as active features in `v0.9.0`:

| Item | Status | Technical Context |
| :--- | :---: | :--- |
| OCI distribution, Ed25519 package signing, and `plugin:storage` permission (`v1.0.0+`) | 🚧 Planned (`v1.0.0+`) | In `v0.9.0`, `.tgz` plugin packages are installed by upload with a pinned SHA-256 digest (integrity) and `plugin:storage` is rejected with `422 permission_reserved`. OCI Artifacts / Cosign distribution, verified Ed25519 package signatures, per-plugin KV (`plugin:storage`), and a dedicated `wally:plugins:install` permission are deferred to `v1.0.0+`. |
| Remote Marketplace Catalog Federation (`v1.0.0+`) | 🚧 Planned (`v1.0.0+`) | Optional synchronization of internal organizational Git blueprint repositories (`wally-marketplace.json` over `Contents: Read-only`) layered atop the built-in offline-first catalog, plus official Terraform/OpenTofu Plan+Apply Gate, Helm Chart Promotion, and Database Migration Gate blueprints. |
| MCP SSE Streaming, DAG Dry-Run Simulation & Automated PR Fix Suggestions (`v1.0.0+`) | 🚧 Planned (`v1.0.0+`) | Proactive Server-Sent Events notifications over MCP Streamable HTTP transport alongside pre-flight DAG impact/duration simulation for autonomous platform engineering agents. |
| Multi-architecture OCI images (`linux/arm64` + `linux/amd64`) and SLSA attestations | 🚧 Planned (`v1.0.0+`) | Starting in `v0.9.0`, `.github/workflows/release.yml` automatically publishes `ghcr.io/eriktonon/wally-west:0.9.0` and `:latest` for `linux/amd64` (referenced in `k8s/*.yaml`); native multi-arch `linux/arm64` manifest lists and Cosign/SLSA signatures are planned for `v1.0.0+`. |
| Declarative `matrix` builds (`strategy.matrix`) | 🚧 Planned (`v1.0.0+`) | Not yet implemented in the contract compiler; parallel variants are currently declared as explicit steps with `needs` or versioned `uses` Step Actions/templates. |
| Active-active high availability across multiple controllers | 🚧 Planned (`v1.0.0+`) | `DETS` tables are single-writer POSIX files (`replicas: 1` on a `ReadWriteOnce` PVC in the controller `StatefulSet`); horizontal compute scaling happens across stateless `WALLY_ROLE=runner` workers. |
| External Redis queue (`WALLY_QUEUE`, `WALLY_REDIS_URL`) | 🚧 Planned (`v1.0.0+`) | `GET /health` reports `"redis": false`; the `v0.9.0` runtime runs 100% on Zero-SQL `ETS` + `DETS`. |
| Legacy `WALLY_ALLOW_PRIVATE_SCM` variable | ❌ Retired | Mentioned in early drafts and ignored by the runtime; private SCM instances on RFC1918 subnets or internal DNS are already allowed by the anti-SSRF check (while loopback and cloud IMDS stay blocked). |
| Step-by-step screenshot walkthroughs for Azure DevOps and Bitbucket | 🚧 Documentation | Both connectors, auto-routed webhooks, and `push`, Pull Request (`FORK_MR_BLOCKED`), and `tag` classifiers are implemented and tested; their guides provide API/UI steps without a dedicated screenshot sequence. |
| Full English translation of `docs/ARCHITECTURE.md` and `CHANGELOG.md` | 🚧 Documentation | All 30 `#/docs` portal guides and `README.md` have full bilingual parity (`pt-BR` and `en`); the `docs/ARCHITECTURE.md` deep dive and `CHANGELOG.md` remain in Portuguese (while `CONTRIBUTING.md` and `SECURITY.md` are in English). |

## Key Operational Notes

- **Kubernetes (`k8s/*.yaml`)**: always keep `replicas: 1` on the `wally-controller` `StatefulSet` backed by a `ReadWriteOnce` PVC, and scale horizontally exclusively via the `wally-runner` `Deployment` (or `HorizontalPodAutoscaler` in `k8s/05-runner-hpa.yaml`). Never mount the same `DETS` volume across two controller pods.
- **`origin=git` GitOps by provider**: live remote fetching of `.wally.json` (via webhook, on-demand `POST /api/v1/pipelines/:id/sync`, or outbound `WallyWest.ScmPoller` `ETag`/`304` polling behind LAN/NAT, running strictly with `Contents: Read-only` / `read_repository` credentials) is supported on **GitLab and GitHub**. **Azure DevOps and Bitbucket** connectors support authenticated shallow checkouts and `push`, Pull Request (with automatic `FORK_MR_BLOCKED` protection), and `tag` webhooks executing definitions stored as `origin: "studio"` (synced via `./bin/wally apply` or the REST API).
