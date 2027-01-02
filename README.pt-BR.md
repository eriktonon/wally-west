**Idioma:** Português (Brasil) | [English](README.md)

# Wally West: Orquestrador Self-Hosted de CI/CD e Pipelines em DAG (`v1.2.2`)

[![CI](https://github.com/eriktonon/wally-west/actions/workflows/ci.yml/badge.svg)](https://github.com/eriktonon/wally-west/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/eriktonon/wally-west)](https://github.com/eriktonon/wally-west/releases/latest)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![Portal](https://img.shields.io/badge/site-wallywest.eriktonon.com-4B275F)](https://wallywest.eriktonon.com)

O Wally West é um orquestrador self-hosted leve de CI/CD e pipelines em DAG escrito em Elixir 1.18 e Erlang/OTP 27 (`Bandit` + `Plug`), sob licença Apache-2.0. Por padrão (`WALLY_STORAGE_DRIVER=dets`), ele não exige PostgreSQL nem Redis: o estado operacional roda em memória (`ETS`) persistido em arquivos `DETS` (`0600`), com compressão opcional `.log.gz` para históricos longos. Quando alta disponibilidade multi-controlador é necessária, `WALLY_STORAGE_DRIVER=postgres` comuta a mesma release para Cluster HA stateless ativo-ativo sobre PostgreSQL 16, PgBouncer, S3 SigV4 pré-assinado de 5 minutos e runners efêmeros KEDA `scale-to-zero`.

Steps locais iniciam em menos de `70 ms` usando um binário C11 de isolamento de usuário (`wally-step-helper`), ou dentro de containers Podman/Docker quando o step define `image`. A mesma release OTP sobe tanto em servidor único (`WALLY_ROLE=all`) quanto separada em `controller` e workers stateless `runner` via WebSocket ou HTTP Pull, trazendo workspaces multi-tenant, `strategy.matrix` e DAGs dinâmicos, OIDC Workload Identity + Cosign/SLSA L3, servidor **Model Context Protocol (MCP)** nativo de 15 tools (`stdio` e Streamable HTTP/SSE) e acoplamento opcional pós-quântico com o [Salus IAM Auth](https://github.com/eriktonon/salus-iam-auth).

| Orquestrador | Banco / Broker Externo | Partida Fria de Step Local | Servidor MCP Nativo | SDK de Plugins UI Isolado | Quando Outra Ferramenta Atende Melhor |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Wally West (`v1.2.2`)** | Zero-SQL `ETS` + `DETS` *(padrão)* ou PostgreSQL 16 HA | `< 70 ms` (queda de UID em `C11`) | 15 tools + SSE (`read_only` / `author_only` / `full`) | Pacotes OCI/Ed25519 `.tgz` em iframe + STS proxy (desligado no Dia 0) | Executores bare-metal Windows ou macOS nativos (runners apenas Linux/POSIX) |
| **Jenkins** | Arquivos XML (`JVM`) | Segundos (overhead de agente JVM) | Plugins externos da comunidade | Plugins clássicos na JVM/Groovy | Shared libraries legadas em Groovy e ecossistema antigo |
| **Drone / Woodpecker CI** | SQLite / PostgreSQL | Subida de container por step | Não embutido | Extensões externas | Esteiras 100% containerizadas em que todo step exige Docker |

![Execução DAG real e visualizador de logs forenses](docs/img/execucoes-dag-e-logs-forenses.png)

## Início Rápido (Docker Compose em 60 Segundos)

Você precisa de Docker Engine `24.0+` com Compose `v2` e `openssl` (`curl` e `jq` facilitam os testes). A imagem Alpine `3.25` (`0` CVEs) já traz `bash` / `git` / `ssh` / `node` / `npm` / `jq` / `docker` CLI / `wally`.

### 1. Gerar segredos e subir o serviço

```bash
git clone https://github.com/eriktonon/wally-west.git
cd wally-west

cp .env.example .env
MASTER_KEY="$(openssl rand -hex 32)"
ADMIN_TOKEN="$(openssl rand -hex 32)"

awk -v mk="$MASTER_KEY" -v at="$ADMIN_TOKEN" '
  /^WALLY_MASTER_KEY=/ { print "WALLY_MASTER_KEY=" mk; next }
  /^WALLY_ADMIN_TOKEN=/ { print "WALLY_ADMIN_TOKEN=" at; next }
  { print }
' .env > .env.tmp && mv .env.tmp .env
chmod 600 .env

# Baixa a imagem multi-arch pré-compilada do GHCR (use --build para compilar localmente)
docker compose up -d
```

Se precisar rodar steps em containers (`"image": "alpine:3.21"`) dentro do Compose sem expor o `docker.sock` do host, use o perfil sidecar mTLS `oci-dind`:

```bash
WALLY_DOCKER_HOST=tcp://wally-dind:2376 WALLY_DOCKER_TLS_VERIFY=1 \
  docker compose --profile oci-dind up -d
```

### 2. Checar saúde e disparar uma pipeline

Acesse `http://127.0.0.1:8390` no navegador ou opere tudo pela CLI `./bin/wally` (que lê `WALLY_ADMIN_TOKEN` do `.env` automaticamente). Todos os itens de `commands` de um step rodam na mesma sessão `/bin/sh -e`, preservando `cd` e variáveis exportadas entre linhas.

```bash
curl -fsS http://127.0.0.1:8390/ready

cat <<'EOF' > .wally.json
// Aceita JSONC direto (comentários e vírgulas finais)
{
  "$schema": "http://127.0.0.1:8390/schema/wally.schema.json",
  "name": "quickstart-ci",
  "env": { "SUITE_ENV": "ci" },
  "steps": [
    {
      "key": "lint",
      "name": "Validar Sessão Shell",
      "timeout_seconds": 60,
      "commands": [
        "BUILD_DIR=sub/work && mkdir -p \"$BUILD_DIR\" && cd \"$BUILD_DIR\"",
        "printf 'env=%s dir=%s user=%s\n' \"$SUITE_ENV\" \"$(basename \"$PWD\")\" \"$(id -un)\""
      ]
    },
    {
      "key": "test",
      "name": "Validar Toolchain",
      "needs": ["lint"],
      "timeout_seconds": 120,
      "commands": [
        "git --version && node --version && jq --version",
        "echo testes ok"
      ]
    }
  ]
}
EOF

./bin/wally lint .wally.json
./bin/wally apply .wally.json
./bin/wally run quickstart-ci --wait
```

## Overhead Medido e Trade-offs de Arquitetura

Cronometramos o mesmo commit de um portal Next.js 14 SSG (`128` páginas estáticas / `402` pacotes npm / `27,9 MiB` em `portal_bundle.tar.gz`) no Wally West e em um runner Docker do GitLab CI:

| Medição (Mesmo Commit Next.js 14) | Wally West (host `i9-13900K`) | GitLab CI Docker (VM `i7-14650HX`) | Diferença |
| :--- | :--- | :--- | :--- |
| **Tempo total (wall-clock)** | **`24,87 s`** *(DAG de 3 steps)* | **`48,17 s`** *(estágio de build)* | **`-23,30 s`** |
| Fila, boot de container e cache/artefatos | **`< 70 ms`** *(Port BEAM + `$WALLY_ARTIFACTS` local)* | **`20,03 s`** *(boot Docker + cache ZIP + upload HTTP)* | **`~18,3 s` (`~73%`)** |
| Trabalho bruto de CPU/disco (`npm ci` + `next build`) | **`23,03 s`** | **`28,14 s`** | **`~6,9 s` (`~27%`)** |

Cerca de `18,3 s` da diferença vêm de eliminar subida de container efêmero e compactação ZIP de cache que o `npm ci` apaga logo em seguida. Os `6,9 s` restantes são apenas a diferença de CPU bruta entre o `i9-13900K` bare-metal e o `i7-14650HX` virtualizado.

### Limites e trade-offs de arquitetura

Steps locais `exec` trocam para o usuário sem privilégios `wally-step` (`uid 1001` com `PR_SET_NO_NEW_PRIVS=1`), mas ainda compartilham o kernel e a rede do runner. Use `exec` para repositórios internos confiáveis e exija `"image": "..."` (modo `oci` com `--network=none` e `--cap-drop=ALL`) ao executar código não confiável.

Por padrão (`WALLY_STORAGE_DRIVER=dets`), operar sem PostgreSQL mantém o consumo ocioso em `55-110 MiB` de RAM e resume o backup a um único arquivo `.tgz` atômico (`./bin/wally backup`), com a restrição de rodar apenas uma réplica do controlador (`replicas: 1`). Quando a instalação ultrapassa `50%` do teto de `2 GiB` do `DETS` ou exige failover ativo-ativo entre zonas, definir `WALLY_STORAGE_DRIVER=postgres` comuta o mesmo binário para Cluster HA Stateless sobre PostgreSQL 16 particionado e PgBouncer (`:6432`, `prepare: :unnamed`). O histórico migra em um comando (`./bin/wally storage migrate`) sem decifrar os envelopes `AES-256-GCM` do cofre. Os runners operam sem chaves S3: enviam artefatos e caches L2 `.tar.gz` direto ao S3/MinIO via URLs SigV4 pré-assinadas de 5 minutos e escalam de `0` a `100` pods de uso único (`WALLY_RUNNER_ONCE=true`) via KEDA `ScaledJob` em [`k8s/cluster-ha/`](k8s/cluster-ha/) ou [`docker-compose.cluster.yml`](docker-compose.cluster.yml).

Logs inline atendem instalações pequenas sem configuração adicional. Acima de `500` runs ou `256 MiB`, ative `WALLY_TIERED_STORAGE_ENABLED=true` para mover logs finalizados para arquivos `.log.gz` (`~500 B` por job no `DETS`, ou `~250 MB` em `500.000` jobs retidos, bem abaixo do limite de `2 GB` do Erlang `DETS`).

## Topologias de Execução (`WALLY_ROLE`) e Modos Operacionais

A mesma imagem ajusta a árvore de supervisão OTP no boot conforme `WALLY_ROLE` e `WALLY_STORAGE_DRIVER`. Todo grafo `.wally.json` passa pelo algoritmo de Kahn na entrada (limite de `64` steps e profundidade `16`).

| Modo Operacional | Armazenamento e Control Plane | Plano de Dados e Execução | Stack de Implantação |
| :--- | :--- | :--- | :--- |
| **1. Single-Node Zero-SQL** | `WALLY_STORAGE_DRIVER=dets` (`WALLY_ROLE=all`, `replicas: 1`) | `ETS` local + `DETS` `0600` + slots embutidos `< 70 ms` | [`docker-compose.yml`](docker-compose.yml) / [`deploy/systemd/`](deploy/systemd/) |
| **2. Single-Node + Salus IAM PQC** | `WALLY_STORAGE_DRIVER=dets` (`WALLY_ROLE=controller`) + Salus `ML-DSA-65` | Frota stateless `WALLY_ROLE=runner` (`runs_on`) | [`k8s/00..05-*.yaml`](k8s/) (`StatefulSet` `replicas: 1`) |
| **3. Cluster HA Stateless** | `WALLY_STORAGE_DRIVER=postgres` (`replicas: 2..N`) + PostgreSQL 16 + PgBouncer + `LISTEN/NOTIFY` | S3 SigV4 pré-assinado de 5 min (artefatos + cache L1/L2 `.tar.gz`) + KEDA `WALLY_RUNNER_ONCE=true` (`0..100`) | [`docker-compose.cluster.yml`](docker-compose.cluster.yml) / [`k8s/cluster-ha/`](k8s/cluster-ha/) |

| `WALLY_ROLE` | Processos Supervisionados | Porta HTTP | Persistência | Uso Típico |
| :--- | :--- | :--- | :--- | :--- |
| `all` *(padrão)* | 16 processos de domínio + `Bandit` | `:8390` | `DETS` `0600` ou PostgreSQL 16 | Servidor único com API, console opcional, cofre, poller GitOps e execução local. |
| `controller` | 13+ processos + `Bandit` | `:8390` | `DETS` `0600` (`replicas: 1`) ou PostgreSQL 16 (`replicas: 2..N`) | Plano de controle (`scheduler_slots: 0`) que delega 100% dos jobs para workers remotos. |
| `runner` | 5 processos (`start_http: false`) | Nenhuma | Stateless (zero chaves de banco, cofre ou S3 no nó) | Worker outbound (`--once` ou contínuo) que busca jobs `runs_on` via HTTPS Pull-Lease. |

![Frota de Runners dedicados e slots em tempo real](docs/img/frota-runners-dedicados-e-fila.png)

```mermaid
flowchart LR
    SCM["GitLab / GitHub"] -->|"Webhook ou Poller ETag (25s)"| Router["Bandit + Router (:8390)"]
    Caller["Console Web / CLI wally / Cliente MCP"] -->|"LocalBearer / OIDC / Salus PQC"| Router
    Router --> Auth["Auth.Provider"]
    Router --> Dispatcher["Dispatcher (DAG Kahn + runs_on)"]
    Router --> Vault["Integrations (Cofre AES-256-GCM)"]
    Router --> Ext["PluginHost (#/plugins) + Mcp (#/mcp)"]
    Dispatcher --> Queue["Queue (ETS + DETS + .log.gz)"]
    Dispatcher -->|"WALLY_ROLE=all"| Proc["Sandbox Local (wally-step / OCI)"]
    Remote["Frota Remota (WALLY_ROLE=runner)"] -->|"HTTPS Pull-Lease + blocos SHA-256"| Router
```

Para operar em modo 100% headless atrás de um portal interno ou apenas via CLI/GitOps, defina `WALLY_SERVE_UI=false` e `WALLY_COOKIE_AUTH_ENABLED=false`; as rotas estáticas retornam `404` enquanto `/api/v1/*` e `/api/v1/openapi.json` seguem ativos.

## Pipeline-as-Code (`.wally.json`), GitOps e Forjas

Versione `.wally.json` (ou caminhos de monorepo como `apps/billing/.wally.json`) no GitLab ou GitHub com token somente leitura (`Contents: Read-only` / `read_repository`). Servidores em LAN privada ou atrás de NAT não precisam abrir porta no firewall: o `WallyWest.ScmPoller` consulta branches a cada `25 s` com `If-None-Match` (`ETag` `304` não consome cota da API do GitHub quando não há commit novo). Se preferir entrega imediata por webhook, exponha apenas `POST /api/v1/webhooks/(github|gitlab|azuredevops|bitbucket)` no Nginx/Caddy; MRs/PRs de forks externos são recusados por padrão (`202 FORK_MR_BLOCKED`).

```jsonc
// apps/billing/.wally.json
{
  "$schema": "http://127.0.0.1:8390/schema/wally.schema.json",
  "name": "billing-service-ci",
  "runs_on": ["linux", "dedicated"],
  "on": {
    "push": ["main"],
    "merge_request": ["*"],
    "paths": ["apps/billing/**"]
  },
  "concurrency": { "group": "billing-${branch}", "cancel_in_progress": true },
  "steps": [
    {
      "key": "build",
      "name": "Testar e Empacotar",
      "timeout_seconds": 300,
      "source": { "provider": "github", "repo": "acme/monorepo", "revision": "main" },
      "cache": {
        "key_files": ["apps/billing/package-lock.json"],
        "paths": ["apps/billing/node_modules"]
      },
      "commands": [
        "cd apps/billing && npm ci --no-audit --no-fund && npm test",
        "tar -czf portal_bundle.tar.gz dist package.json"
      ],
      "paths": ["apps/billing/portal_bundle.tar.gz"]
    },
    {
      "key": "approve-prod",
      "name": "Aprovação Produção (Quatro Olhos)",
      "needs": ["build"],
      "approval": {
        "roles": ["wally:runs:approve"],
        "forbid_trigger_author": true,
        "timeout_minutes": 120
      }
    },
    {
      "key": "deploy",
      "name": "Conferir Artefato",
      "needs": ["approve-prod"],
      "commands": [
        "sha256sum \"$WALLY_ARTIFACTS/build/portal_bundle.tar.gz\""
      ]
    }
  ]
}
```

## IAM, Plugins, MCP e Modelos de Pipeline

Autenticação e extensões ficam desacopladas para não complicar o uso básico:

| Recurso | Como Funciona | Console / CLI | Guia |
| :--- | :--- | :--- | :--- |
| **IAM Plugável** | Roda direto com `WALLY_ADMIN_TOKEN` ou `OIDC / JWKS` padrão (Keycloak / Entra ID / Okta). O acoplamento opcional com o [Salus IAM Auth](https://github.com/eriktonon/salus-iam-auth) (`v1.2.1+`) adiciona sessão Phantom, tokens S2S pós-quânticos (`Ed25519+ML-DSA-65` / RFC 10073), RBAC Zanzibar por workspace e segregação `forbid_trigger_author`. | `#/integracoes` / `wally status` | [07. Acoplamento Salus IAM PQC](docs/04-integracoes-e-cofre/07-acoplamento-salus-iam-pqc.md) |
| **Modelos, Matrix e Step Actions** | 6 modelos offline `.wally.json` (+ federação read-only de catálogos), sintaxe ergonômica `jobs`/`inputs`/`run`/`when` + `$WALLY_OUTPUT` + `wally fmt`, `strategy.matrix`, DAGs dinâmicos `.wally.child.json`, workflows reusáveis pinados por SHA e 8 Step Actions tipadas (`uses: nome@1`, incluindo `cosign-attest@1` e `aks-deploy@1`). | `#/pipelines/new` / `wally marketplace` | [13. Marketplace e Step Actions](docs/03-guia-de-steps-e-dag/13-marketplace-e-step-actions.md) |
| **SDK de Plugins (`v1.0`)** | Vem **100% desabilitado no Dia 0** (`pin_to_menu: false` não polui o menu lateral). Suporta pulls `oci://` pinados por `@sha256:` com assinatura Ed25519 pré-extração, KV `plugin:storage` com cota/CAS, 3 pacotes `.tgz` sem daemon externo (`artifact-inspector`, `dora-delivery`, `finops-estimator`) em `iframe sandbox="allow-scripts"` e proxy `/api/v1/x/<id>/*` STS Ed25519 + OBO (`examples/plugins/cost-explorer/`). | `#/plugins` / `wally plugin-packages` | [09. SDK de Plugins em Camadas](docs/04-integracoes-e-cofre/09-sdk-plugins-acoplamento-codigo.md) |
| **Servidor MCP (15 Tools)** | Endpoint Streamable HTTP/SSE (`POST` e `GET /api/v1/mcp`) e `stdio` (`wally mcp`) para Claude Code, Cursor, VS Code ou Antigravity, incluindo simulação pré-voo `wally_simulate_dag`. Controlado por `WALLY_MCP_MODE` (`read_only` / `author_only` / `full`) sem expor valores do cofre. | `#/mcp` / `wally mcp` | [08. Servidor MCP para LLMs](docs/04-integracoes-e-cofre/08-servidor-mcp-controle-llms.md) |

![Plugin Cost Explorer do SDK v1 executando em iframe isolado](docs/img/plugins-sdk-cost-explorer.png)

![Estação MCP com sonda JSON-RPC e controle de anéis](docs/img/mcp-estacao-governanca.png)

## Operação em Produção e Variáveis Principais

O repositório inclui manifestos Kubernetes sob `PodSecurity: restricted` ([`k8s/`](k8s/) para single-node `dets` e [`k8s/cluster-ha/`](k8s/cluster-ha/) para Cluster HA ativo-ativo PostgreSQL + KEDA), stack Compose Cluster HA ([`docker-compose.cluster.yml`](docker-compose.cluster.yml)), serviço `systemd` endurecido ([`deploy/systemd/wally-west.service`](deploy/systemd/wally-west.service)) e regras de alerta Prometheus ([`deploy/prometheus-alerts.yml`](deploy/prometheus-alerts.yml)). A lista completa de variáveis está em [`.env.example`](.env.example), em [Docker Compose e Variáveis](docs/02-operacao-e-deploy/instalacao-docker-compose-e-variaveis.md) e em [Modo Cluster HA Stateless e Migração Postgres](docs/02-operacao-e-deploy/modo-cluster-ha-postgres-s3-e-migracao.md).

| Variável | Padrão | Finalidade |
| :--- | :--- | :--- |
| `WALLY_MASTER_KEY` | Obrigatória em `prod` | Segredo hex (`>= 16` B; `openssl rand -hex 32`) do cofre `AES-256-GCM` (`WALLY_MASTER_KEY_PREVIOUS` permite rotação via `/api/v1/system/vault/rekey`). |
| `WALLY_ADMIN_TOKEN` | Vazio | Token Bearer local (`Authorization: Bearer ...`). Se vazio sem IAM obrigatório, restringe escrita a IPs loopback/RFC1918. |
| `WALLY_ROLE` | `all` | Papel do nó: `all` / `controller` / `runner`. |
| `WALLY_STORAGE_DRIVER` | `dets` | Persistência do plano de controle: `dets` (Zero-SQL single-controller) ou `postgres` (Cluster HA stateless ativo-ativo). |
| `WALLY_DATABASE_URL` / `WALLY_DATABASE_DIRECT_URL` | Vazio | URL transacional via PgBouncer `:6432` (`WALLY_DATABASE_PREPARE=unnamed`) e URL direta de sessão PostgreSQL 16 `:5432` para `LISTEN/NOTIFY` (`< 20 ms`). |
| `WALLY_CONTROLLER_URL` / `WALLY_RUNNER_BOOTSTRAP_TOKEN` | Vazio | URL do controlador e token de bootstrap usados por workers `WALLY_ROLE=runner` no auto-registro (`POST /api/v1/runners/enroll`). |
| `WALLY_RUNNER_ONCE` | `false` | Executa worker efêmero de 1 job que envia artefatos via S3 pré-assinado, desregistra-se e sai com código `0` (para KEDA `ScaledJob`). |
| `WALLY_OCI_RUNTIME` / `WALLY_EGRESS_ALLOWLIST` | `auto` / Vazio | Runtime de container (`podman` ou `docker`) e lista `host:443` liberada quando um step usa `network: "egress"`. |
| `WALLY_SERVE_UI` / `WALLY_MCP_MODE` | `true` / `full` | Liga/desliga a console web embutida e limita operações MCP (`read_only` / `author_only` / `full`). |
| `WALLY_SCM_POLL_SECONDS` | `25` | Intervalo de polling outbound `ETag` para GitHub/GitLab (`0` desativa). |
| `WALLY_TIERED_STORAGE_ENABLED` | `false` | Comprime logs finalizados em `.log.gz` e arquiva runs antigas em `.jsonl.gz`. |

## Documentação (`34` Guias Bilíngues) e Validação Local

Com a interface ativa, `#/docs` abre os 34 guias offline (`?lang=en` para inglês). Eles também podem ser lidos direto no repositório:

| Trilha | Guias (`docs/`) |
| :--- | :--- |
| **1. Arquitetura** | [Introdução e Arquitetura](docs/01-visao-geral/introducao-e-arquitetura.md) · [Supervisão OTP e Kubernetes (`docs/ARCHITECTURE.md`)](docs/ARCHITECTURE.md) |
| **2. Operação** | [Docker Compose e Variáveis](docs/02-operacao-e-deploy/instalacao-docker-compose-e-variaveis.md) · [Topologias e Kubernetes](docs/02-operacao-e-deploy/topologias-oneall-sem-salus-runners-e-kubernetes.md) · [Runners Remotos e `runs_on`](docs/04-operacao-e-producao/frota-runners-remotos-e-runs-on.md) · [Armazenamento em Camadas](docs/02-operacao-e-deploy/armazenamento-em-camadas-historico-e-escala.md) · [Backup e Upgrade](docs/02-operacao-e-deploy/backup-restore-upgrade-e-rotacao.md) · [Cluster HA, Postgres e S3](docs/02-operacao-e-deploy/modo-cluster-ha-postgres-s3-e-migracao.md) · [Roadmap e Limites](docs/02-operacao-e-deploy/roadmap-limites-e-features.md) |
| **3. Steps e DAG (`01..13`)** | [Steps Shell e OCI](docs/03-guia-de-steps-e-dag/01-criando-pipeline-e-step-shell.md) · [Checkout SCM](docs/03-guia-de-steps-e-dag/02-step-checkout-scm.md) · [Condições `if`](docs/03-guia-de-steps-e-dag/03-dependencias-condicoes-if-e-continue.md) · [Aprovação Manual](docs/03-guia-de-steps-e-dag/04-gate-aprovacao-manual.md) · [Artefatos](docs/03-guia-de-steps-e-dag/05-artefatos-entre-steps.md) · [Timeouts e Logs](docs/03-guia-de-steps-e-dag/06-timeout-cancelamento-retry-e-logs.md) · [GitOps `.wally.json`](docs/03-guia-de-steps-e-dag/07-pipeline-as-code-catalogo-webhook.md) · [Marketplace e Step Actions](docs/03-guia-de-steps-e-dag/13-marketplace-e-step-actions.md) |
| **4. Integrações e Cofre (`01..09`)** | [Cofre AES-256-GCM](docs/04-integracoes-e-cofre/01-visao-geral-cofre-aes-256-gcm.md) · [GitLab](docs/04-integracoes-e-cofre/02-conector-gitlab.md) · [GitHub](docs/04-integracoes-e-cofre/03-conector-github.md) · [Segredos de Step](docs/04-integracoes-e-cofre/06-segredos-de-step.md) · [Acoplamento Salus IAM PQC](docs/04-integracoes-e-cofre/07-acoplamento-salus-iam-pqc.md) · [Servidor MCP](docs/04-integracoes-e-cofre/08-servidor-mcp-controle-llms.md) · [SDK de Plugins](docs/04-integracoes-e-cofre/09-sdk-plugins-acoplamento-codigo.md) |
| **5. API e Segurança** | [Contrato HTTP `/api/v1` e Telemetria](docs/05-referencia-api-e-seguranca/contrato-http-api-v1-e-telemetria.md) · [SECURITY.md](SECURITY.md) · [CHANGELOG.md](CHANGELOG.md) |

Para rodar a suíte local de testes e checagem estática:

```bash
bash -n bin/wally
mix deps.get
mix format --check-formatted
MIX_ENV=test mix compile --warnings-as-errors
MIX_ENV=test mix test
gcc -std=c11 -O2 -Wall -Wextra -Werror c_src/wally_step_helper.c -o /tmp/wally-step-helper
for f in frontend/app.js frontend/ui/*.js frontend/sdk/*.js; do node --check "$f"; done
```

## Contribuição e Licença

Consulte [CONTRIBUTING.md](CONTRIBUTING.md) para convenções de desenvolvimento e [SECURITY.md](SECURITY.md) para reporte privado de vulnerabilidades. Distribuído sob [Apache-2.0](LICENSE).
