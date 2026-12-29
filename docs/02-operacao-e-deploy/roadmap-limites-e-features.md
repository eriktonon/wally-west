---
title: "Roadmap, limites e features ainda não suportadas"
slug: "roadmap-limites-e-features"
sidebar_position: 6
category: "operacao-e-deploy"
order: 6
version: "0.9.0"
---

# Roadmap, limites e features ainda não suportadas

Esta página separa de forma objetiva o que **já está implementado e verificado** no Wally West `v0.9.0` do que permanece **planejado para releases futuras (`v1.0.0+`)** ou fora do escopo arquitetural Zero-SQL.

## Capacidades Entregues e Suportadas (`v0.9.0`)

Todos os itens abaixo possuem código em produção, testes automatizados na suíte ExUnit e procedimentos reproduzíveis nos guias operacionais:

| Capacidade | Estado | Onde Consultar |
| :--- | :---: | :--- |
| Unificação CI/CD-First do Plugin SDK v1 (`WallyWest.PluginHost`, `WallyWest.PluginEvents`, `WallyWest.PluginTaskSupervisor`, 100% desabilitado no Dia 0 em `#/plugins` com 2 abas `Catálogo & Instalados` e `Desenvolver (SDK)`, `pin_to_menu: false` protegendo a barra lateral, Camada 1 zero-daemon em `iframe sandbox="allow-scripts"` + `MessageChannel` com 3 plugins nativos `priv/bundled-plugins/*.tgz` — `artifact-inspector`, `dora-delivery` e `finops-estimator` — e Camada 2 out-of-process no gateway `/api/v1/x/<id>/*` com STS Ed25519 + JWKS, `wally_plg_` + OBO `X-Wally-On-Behalf-Of`, 7 permissões incluindo `runs:artifacts:read`, webhooks HMAC `X-Wally-Signature` cifrados em repouso `AES-256-GCM`, TLS `:verify_peer` + suítes S2S pós-quânticas, esteira GHCR `.github/workflows/release.yml`, exemplo `cost-explorer` e CLI `./bin/wally plugin-packages`) | ✅ Implementado (`v0.9.0`) | [SDK de Plugins em Camadas](#/docs/sdk-plugins-acoplamento-codigo) e `docs/ARCHITECTURE-plugin-sdk-v080.md` |
| Hardening RBAC fail-closed (Bearer com `roles == []` retorna `403`, e `wally:api` isolado não concede mais `:vault_manage`, `:pipelines_write` nem `:runs_operate`) | ✅ Implementado (`v0.9.0`) | [Contrato HTTP `/api/v1`](#/docs/contrato-http-api-v1-e-telemetria) |
| Servidor MCP e Control Plane Seguro para LLMs (`#/mcp`, `POST /api/v1/mcp` Streamable HTTP `2025-03-26`, `GET/PUT /api/v1/mcp/config`, `./bin/wally mcp`, governança `WALLY_MCP_MODE=read_only\|author_only\|full` + `WALLY_MCP_MODE_LOCKED`, 14 tools com Gate SoD `forbid_trigger_author`, 4 resources `wally://*` e 3 prompts) | ✅ Implementado (`v0.7.0`) | [Servidor MCP e Control Plane para LLMs](#/docs/servidor-mcp-controle-llms) e [Contrato HTTP `/api/v1`](#/docs/contrato-http-api-v1-e-telemetria) |
| Marketplace Offline-First de Pipelines e Step Actions Tipados (hub `Modelos & Actions` no Studio, 6 blueprints `.wally.json`, 6 Step Actions `uses: nome@versao` com `WALLY_INPUT_*` sem interpolação shell `422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN`, `POST /api/v1/plugins` e CLI `./bin/wally marketplace` / `./bin/wally plugins`) | ✅ Implementado (`v0.7.0`) | [Marketplace e Step Actions Tipados](#/docs/marketplace-e-step-actions) |
| Auto-Sync Outbound `WallyWest.ScmPoller` (`WALLY_SCM_POLL_SECONDS=25`, `If-None-Match` `ETag`/`304`, zero portas inbound em LAN/NAT) e sync sob demanda `POST /api/v1/pipelines/:id/sync` (`Contents: Read-only`) | ✅ Implementado (`v0.7.0`) | [Conector GitHub](#/docs/conector-github) e [Contrato HTTP `/api/v1`](#/docs/contrato-http-api-v1-e-telemetria) |
| Validação estrita de chaves do contrato (`422 UNKNOWN_PIPELINE_FIELD` / `UNKNOWN_STEP_FIELD` com dicas de correção), JSONC cru sob `application/json` e revelação progressiva no Studio (`?v=craft48`) | ✅ Implementado (`v0.7.0`) | [Criando Pipeline e Step Shell/OCI](#/docs/criando-pipeline-e-step-shell) |
| Prontidão `GET /ready` (`/api/v1/ready`), `/health` `O(1)` zero-DNS e boot `DETS` fail-closed (`Queue`, `Integrations`, `Runners`) | ✅ Implementado (`v0.7.0`) | [Contrato HTTP `/api/v1`](#/docs/contrato-http-api-v1-e-telemetria) |
| Hot-backup atômico `.tgz` (`0600`) sem downtime das 3 tabelas `DETS`, `audit.jsonl`, `templates.json`, `plugins.json` (sem `webhook_secret`) e `plugin-packages/*.tgz` (`POST /api/v1/system/backup` + `./bin/wally backup`) | ✅ Implementado (`v0.7.0`) | [Backup, restore, upgrade e rotação](#/docs/backup-restore-upgrade-e-rotacao) |
| Rotação de `WALLY_MASTER_KEY` sem downtime via `WALLY_MASTER_KEY_PREVIOUS` + `POST /api/v1/system/vault/rekey` | ✅ Implementado (`v0.7.0`) | [Backup, restore, upgrade e rotação](#/docs/backup-restore-upgrade-e-rotacao) |
| Interpolação nativa de `WALLY_ARTIFACT_S3_*`, `WALLY_OCI_RUNTIME`, `WALLY_WORK_DIR`, `WALLY_HOST_WORK_DIR` e perfil `oci-dind` no `docker-compose.yml` | ✅ Implementado (`v0.7.0`) | [Docker Compose e Variáveis](#/docs/instalacao-docker-compose-e-variaveis) |
| Manifestos Kubernetes aplicáveis em `k8s/00..05-*.yaml` compatíveis com `PodSecurity: restricted` | ✅ Implementado (`v0.7.0`) | [Topologias de Operação](#/docs/topologias-oneall-sem-salus-runners-e-kubernetes) |
| Unidade `systemd` endurecida (`deploy/systemd/wally-west.service`) e 6 alertas SRE Prometheus (`deploy/prometheus-alerts.yml`) | ✅ Implementado (`v0.7.0`) | [Topologias de Operação](#/docs/topologias-oneall-sem-salus-runners-e-kubernetes) |
| Sessão POSIX `/bin/sh -e` unificada (`exec` e `oci`), CLI `./bin/wally`, JSONC (`//`, `/* */`), `env: {}` e `/schema/wally.schema.json` | ✅ Implementado (`v0.7.0`) | [Criando Pipeline e Step Shell/OCI](#/docs/criando-pipeline-e-step-shell) |
| GitOps Multi-Forge (`GitLab` + `GitHub` catálogo/status), monorepos (`file_path` + `on.paths`) e webhooks auto-roteados sem `?pipeline_id=` | ✅ Implementado (`v0.7.0`) | [Pipeline-as-Code `.wally.json`](#/docs/pipeline-as-code-catalogo-webhook) e [Conector GitHub](#/docs/conector-github) |
| IAM Plugável (`LocalBearer` com guarda anti-bypass `X-Forwarded-For`, `OIDC / JWKS` e `Salus PQC`), Console Ativável e Frota `WALLY_ROLE` + `runs_on` | ✅ Implementado (`v0.7.0`) | [Cofre AES-256-GCM](#/docs/visao-geral-cofre-aes-256-gcm) e [Frota de Runners](#/docs/frota-runners-remotos-e-runs-on) |
| Armazenamento em Camadas GZIP (`.log.gz`), Histórico Frio (`.jsonl.gz`), Consultor de Escala e replicação S3/MinIO verificada por SHA-256 | ✅ Implementado (`v0.7.0`) | [Armazenamento em Camadas](#/docs/armazenamento-em-camadas-historico-e-escala) |

## Limites Atuais e Roadmap Futuro (`v1.0.0+`)

Não trate os itens desta tabela como funcionalidades ativas na `v0.9.0`:

| Item | Estado | Contexto Técnico |
| :--- | :---: | :--- |
| Distribuição OCI, assinatura Ed25519 de pacotes de plugins e permissão `plugin:storage` (`v1.0.0+`) | 🚧 Planejado (`v1.0.0+`) | Na `v0.9.0`, pacotes `.tgz` são instalados por upload com digest SHA-256 fixado (integridade) e `plugin:storage` é recusada com `422 permission_reserved`. Distribuição via OCI Artifacts / Cosign, assinatura Ed25519 verificada de pacotes, KV por plugin (`plugin:storage`) e permissão dedicada `wally:plugins:install` ficam para `v1.0.0+`. |
| Federação de Catálogos Remotos do Marketplace (`v1.0.0+`) | 🚧 Planejado (`v1.0.0+`) | Sincronização opcional de repositórios Git internos de templates/blueprints da organização (`wally-marketplace.json` sob `Contents: Read-only`) somada ao catálogo offline-first embutido, além de novos blueprints oficiais (Terraform/OpenTofu Plan+Apply Gate, Helm Chart Promotion e Database Migration Gate). |
| MCP Streaming SSE, Simulação Dry-Run de DAG & Sugestão Automática de Correção em PRs (`v1.0.0+`) | 🚧 Planejado (`v1.0.0+`) | Notificações SSE proativas no transporte MCP Streamable HTTP e simulação prévia de impacto/tempo de execução para agentes autônomos de engenharia de plataforma. |
| Imagens OCI multi-arquitetura (`linux/arm64` + `linux/amd64`) e attestations SLSA | 🚧 Planejado (`v1.0.0+`) | A partir da `v0.9.0`, `.github/workflows/release.yml` publica automaticamente `ghcr.io/eriktonon/wally-west:0.9.0` e `:latest` para `linux/amd64` (referenciados em `k8s/*.yaml`); manifest lists multi-arch nativas com `linux/arm64` e assinatura Cosign/SLSA ficam para `v1.0.0+`. |
| Matrix builds declarativos (`strategy.matrix`) | 🚧 Planejado (`v1.0.0+`) | Ainda não implementado no compilador de contrato; hoje variações paralelas são declaradas como steps explícitos com `needs` ou Step Actions/templates `uses`. |
| Alta disponibilidade ativa-ativa com múltiplos controladores | 🚧 Planejado (`v1.0.0+`) | As tabelas `DETS` são arquivos POSIX single-writer (`replicas: 1` sobre volume `ReadWriteOnce` no `StatefulSet` do controlador); a escala horizontal de execução ocorre nos workers stateless `WALLY_ROLE=runner`. |
| Fila externa em Redis (`WALLY_QUEUE`, `WALLY_REDIS_URL`) | 🚧 Planejado (`v1.0.0+`) | `GET /health` reporta `"redis": false`; o motor `v0.9.0` opera 100% sobre `ETS` + `DETS` Zero-SQL. |
| Variável histórica `WALLY_ALLOW_PRIVATE_SCM` | ❌ Descontinuada | Citada em rascunhos antigos e não lida pelo código; forges privados em redes RFC1918 ou DNS interno já são aceitos nativamente pela validação anti-SSRF (enquanto loopback e IMDS permanecem bloqueados). |
| Walkthrough visual com capturas passo a passo de Azure DevOps e Bitbucket | 🚧 Documentação | Ambos os conectores, webhooks auto-roteados e classificadores de `push`, PR (`FORK_MR_BLOCKED`) e `tag` estão implementados e testados; os guias trazem comandos de API/UI sem sequência de prints dedicada. |
| Tradução integral para inglês de `docs/ARCHITECTURE.md` e `CHANGELOG.md` | 🚧 Documentação | Os 29 guias do portal `#/docs` e o `README.md` possuem paridade bilíngue completa (`pt-BR` e `en`); o deep-dive `docs/ARCHITECTURE.md` e o `CHANGELOG.md` permanecem em português (e `CONTRIBUTING.md` / `SECURITY.md` em inglês). |

## Notas Operacionais Importantes

- **Kubernetes (`k8s/*.yaml`)**: mantenha sempre `replicas: 1` no `StatefulSet` `wally-controller` sobre PVC `ReadWriteOnce` e escale horizontalmente apenas o `Deployment` `wally-runner` (ou via `HorizontalPodAutoscaler` em `k8s/05-runner-hpa.yaml`). Nunca aponte dois pods controladores para o mesmo volume `DETS`.
- **GitOps `origin=git` por provedor**: a leitura remota dinâmica do arquivo `.wally.json` (via webhook, sync sob demanda `POST /api/v1/pipelines/:id/sync` ou watcher outbound `WallyWest.ScmPoller` com `ETag`/`304` em LAN/NAT, operando estritamente com `Contents: Read-only` / `read_repository`) está disponível para **GitLab e GitHub**. Conectores **Azure DevOps e Bitbucket** suportam checkout raso autenticado e webhooks de `push`, Pull Request (com bloqueio automático de forks `FORK_MR_BLOCKED`) e `tag` operando com a definição `origin: "studio"` (sincronizada via `./bin/wally apply` ou API REST).
