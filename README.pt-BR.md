**Idioma:** Português (Brasil) | [English](README.md)

# Wally West (`v0.9.0`)

Motor self-hosted de CI/CD e automação de pipelines DAG em alta velocidade sobre **Elixir 1.18** e **Erlang/OTP 27** (`Bandit` + `Plug`, compatível até **Elixir 1.20 / OTP 29**), licenciado sob **Apache-2.0**. Despacha steps locais em menos de `70 ms` sem depender de PostgreSQL ou Redis, combinando persistência **Zero-SQL** (`ETS` + `DETS` `0600` fail-closed + módulo opcional de **Armazenamento em Camadas e Histórico Frio** em GZIP), **IAM Plugável** (`LocalBearer`, `OIDC / JWKS` padrão e integração pós-quântica com o [Salus IAM Auth](https://github.com/eriktonon/salus-iam-auth)), **SDK de Plugins CI/CD-First em Camadas** (`WallyWest.PluginHost` em `#/plugins`, **100% desabilitado no Dia 0** com `pin_to_menu: false` protegendo a barra lateral, Camada 1 zero-daemon em `sandbox="allow-scripts"` + `MessageChannel` com 3 plugins nativos `priv/bundled-plugins/*.tgz` e Camada 2 out-of-process no gateway `/api/v1/x/<id>/*` com STS Ed25519 de 60 s + JWKS, `wally_plg_` + OBO, webhooks HMAC e `wally plugin-packages`), **Servidor MCP Governado com 14 Tools** (`#/mcp`, `POST /api/v1/mcp`, `GET/PUT /api/v1/mcp/config` e `wally mcp` com 3 anéis `WALLY_MCP_MODE` e Segregação de Funções), **Marketplace Offline-First e Step Actions Tipados** (`WALLY_INPUT_*` sem interpolação shell para `EKS`, `AKS`, `Node.js`, `Rust`, `Go` e `SecOps CVE & SBOM Gate`), isolamento duplo de steps (`wally-step-helper` C11 `04750` ou containers OCI efêmeros via Podman/Docker com proxy `egress` `:443`/SNI), GitOps Multi-Forge (**GitLab e GitHub** com `.wally.json` JSONC, auto-sync outbound `ETag`/`304` em LAN/NAT, sync sob demanda `/sync`, monorepos `file_path`/`on.paths` e webhooks auto-roteados de organização/grupo) e frota distribuída de runners sobre **HTTP Pull-Lease** (`WALLY_ROLE=all | controller | runner` com delegação `runs_on`).

![Frota de Runners dedicados e slots em tempo real](docs/img/frota-runners-dedicados-e-fila.png)

![IAM Plugável Sem Salus e Console Web Ativável](docs/img/iam-plugavel-sem-salus-e-headless.png)

![Execução DAG real e visualizador de logs forenses](docs/img/execucoes-dag-e-logs-forenses.png)

## Mapa Rápido de Usabilidade e Extensibilidade (`v0.9.0`)

Os recursos de extensibilidade, autoria assistida e governança de IA ficam separados em quatro domínios claros na Console Web e na CLI `./bin/wally`:

| Necessidade Operacional | Onde Usar na Console | Comando CLI (`./bin/wally`) | Documentação |
| :--- | :--- | :--- | :--- |
| **Blueprints prontos** (`EKS`, `AKS`, `Node`, `Rust`, `Go`, `SecOps`) e **Step Actions tipados** (`WALLY_INPUT_*`) | `#/pipelines` ou `#/pipelines/new` → **`Modelos & Actions`** | `wally marketplace` / `wally plugins` *(alias `wally actions`)* | [13. Marketplace e Step Actions](docs/03-guia-de-steps-e-dag/13-marketplace-e-step-actions.md) |
| **Plugins nativos CI/CD sem daemon** (SARIF/SBOM/Terraform Plan `artifact-inspector`, `dora-delivery`, `finops-estimator`, desabilitados no Dia 0) | `#/plugins` → **`Catálogo & Instalados`** | `wally plugin-packages catalog` / `install-bundled` / `enable` | [09. SDK de Plugins (Camada 1)](docs/04-integracoes-e-cofre/09-sdk-plugins-acoplamento-codigo.md) |
| **Plugins com UI própria + backend HTTP externo** (UI em `iframe sandbox` + `MessageChannel` e backend com STS Ed25519/OBO) | `#/plugins` → **`Catálogo & Instalados`** → **`+ Instalar pacote`** | `wally plugin-packages` | [09. SDK de Plugins (Camada 2)](docs/04-integracoes-e-cofre/09-sdk-plugins-acoplamento-codigo.md) |
| **Conectar LLMs e IDEs** (Claude Code, Cursor, VS Code, Antigravity) sob anéis `WALLY_MCP_MODE` e Gate SoD | `#/mcp` (**Governança · Tools · Conectar clientes**) | `wally mcp` | [08. Servidor MCP para LLMs](docs/04-integracoes-e-cofre/08-servidor-mcp-controle-llms.md) |

![Plugin Cost Explorer do SDK v1 executando em iframe sandboxed com dados reais](docs/img/plugins-sdk-cost-explorer.png)

![Estação MCP & IA com sonda JSON-RPC 200 OK e governança em 3 anéis](docs/img/mcp-estacao-governanca.png)

## Arquitetura e Árvore de Supervisão OTP (`WALLY_ROLE`)

O Wally West é empacotado em uma única release OTP autocontida onde a variável `WALLY_ROLE` define a topologia do processo BEAM sem recompilação nem imagens secundárias. Todo grafo (JSON ou JSONC com comentários `//` e `/* */`) é validado na entrada pelo algoritmo de Kahn, com teto de `64` steps, profundidade máxima `16` e até `16` tags `runs_on` por pipeline ou step.

| Papel (`WALLY_ROLE`) | Processos sob `WallyWest.Supervisor` | Porta HTTP | Tabelas `DETS` (`0600`, Fail-Closed) | Responsabilidade Operacional |
| :--- | :--- | :--- | :--- | :--- |
| `all` *(padrão)* | 16 processos de domínio + `Bandit` | `:8390` | `wally-west`, `wally-integrations`, `wally-runners` | Nó único autônomo: API REST/SSE, cofre `AES-256-GCM`, SDK de Plugins CI/CD-First (`PluginHost`/`PluginEvents`), Servidor MCP de 14 tools, watcher outbound `ScmPoller`, console web opcional e executor local embutido (`< 70 ms`). |
| `controller` | 13 processos + `Bandit` | `:8390` | `wally-west`, `wally-integrations`, `wally-runners` | Plano de controle dedicado (`scheduler_slots: 0`), sem processos locais de execução; serve SDK de Plugins e MCP, coordena `ScmPoller` e delega 100% da carga à frota remota. |
| `runner` | 5 processos (`start_http: false`) | Nenhuma | Nenhuma (100% stateless) | Worker outbound que reivindica jobs via long-poll HTTPS Pull-Lease (`wally_rnr_*`), dispensa `WALLY_MASTER_KEY` e transfere artefatos com SHA-256. |

```mermaid
flowchart LR
    SCM["Provedores SCM (GitHub, GitLab, Azure DevOps, Bitbucket)"] -->|"POST /api/v1/webhooks/:provider"| Router["Bandit + WallyWest.Router (:8390)"]
    Poller["WallyWest.ScmPoller (Auto-Sync ETag/304 LAN/NAT)"] -->|"If-None-Match (25s)"| SCM
    Poller --> Dispatcher["WallyWest.Dispatcher (DAG Kahn + runs_on)"]
    Caller["Console Flash Elixir, Agentes/IDEs MCP, Portal BFF ou CLI wally"] -->|"LocalBearer / OIDC JWKS / Salus PQC"| Router
    Router --> Auth["WallyWest.Auth.Provider (LocalBearer | GenericOidc | Salus)"]
    Router --> SysUi["WallyWest.SystemUi (Alternância Console + Anti-Bloqueio)"]
    Router --> Plg["WallyWest.PluginHost (#/plugins SDK v1 · Camadas 1 e 2 + STS Ed25519)"]
    Router --> Mcp["WallyWest.Mcp (#/mcp 14 Tools + 4 Resources + WALLY_MCP_MODE + SoD)"]
    Router --> Dispatcher
    Router --> Vault["WallyWest.Integrations (Cofre AES-256-GCM + Rekey)"]
    Plg --> Vault
    Mcp --> Dispatcher
    Dispatcher --> Queue["WallyWest.Queue (ETS + DETS 0600 + TieredStorage)"]
    Dispatcher -->|"Embutido (WALLY_ROLE=all)"| Proc["WallyWest.Proc + Sandbox (/bin/sh -e: wally-step / OCI)"]
    Remote["Frota Remota (WALLY_ROLE=runner)"] -->|"HTTP Pull: claim + lease_epoch + artefatos SHA-256"| Router
```

As leituras concorrentes ocorrem em memória (`ETS` com `read_concurrency: true` e `:persistent_term` `O(1)`), enquanto as mutações gravam em disco apenas o registro alterado via `WallyWest.Store` (`schema_version: 1`, com reconciliação automática no boot e abertura `DETS` fail-closed auditável em `GET /ready`). Linhas de log passam por batching de `500 ms`, streaming SSE em tempo real (`GET /api/v1/events`) e truncamento seguro em fronteira UTF-8 (`1 MiB` padrão). Consulte [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) para a árvore completa de supervisão OTP e [docs/adr/ADR-001-stack-elixir-otp.md](docs/adr/ADR-001-stack-elixir-otp.md) para a decisão arquitetural do runtime BEAM.

## Benchmark Empírico: Wally West vs. GitLab CI

O mesmo commit de produção de um portal estático em Next.js 14 SSG (`128` páginas estáticas geradas, `44` documentos Contentlayer, `402` pacotes npm e artefato `portal_bundle.tar.gz` de `27,9 MiB`) foi executado e cronometrado entre o Wally West (DAG de 3 estágios: checkout `1,02 s`, build Next.js `23,03 s` e verificação SHA-256 do bundle `0,76 s`) e o executor Docker do GitLab CI:

| Dimensão Medida (Mesmo Commit Next.js 14 SSG) | Wally West (`i9-13900K` bare-metal) | GitLab CI Runner Docker (`i7-14650HX` container Linux) | Diferença |
| :--- | :--- | :--- | :--- |
| **Tempo wall-clock total** | **`24,87 s`** *(DAG completo de 3 estágios)* | **`48,17 s`** *(estágio equivalente de build)* | **`-23,30 s` / `-25,14 s` no estágio** |
| Overhead de orquestração, containers, cache ZIP e transporte | **`< 70 ms`** *(despacho BEAM/ETS + cópia local `$WALLY_ARTIFACTS`)* | **`20,03 s`** *(fila + container Docker + restore/save ZIP + upload HTTP)* | **`~18,3 s` líquidos (`~73%` do ganho)** |
| Compilação e trabalho bruto de CPU/IO | **`23,03 s`** *(`19,85 s` de `npm ci + next build` + `tar.gz`)* | **`28,14 s`** *(`26,72 s` de `npm ci + next build` + checkout)* | **`~6,9 s` líquidos (`~27%` do ganho)** |

> **Decomposição técnica honesta**: cerca de **`~18,3 s` (`~73%` da redução de tempo)** vêm diretamente da arquitetura do Wally West, onde o motor Elixir/OTP despacha steps em milissegundos via `Port` + `wally-step-helper` e transfere pacotes localmente por `$WALLY_ARTIFACTS`, eliminando os `20,03 s` gastos pelo GitLab Runner em subida de container efêmero, upload HTTP e extração/recompressão ZIP de cache `node_modules`/`.next` (que o `npm ci` descarta a cada execução). Os **`~6,9 s` restantes (`~27%` da diferença)** resultam exclusivamente da diferença de hardware de compilação bruta entre o processador `Intel Core i9-13900K` bare-metal e o nó `Intel Core i7-14650HX` virtualizado em VM / container Linux.

## Início Rápido em 60 Segundos (Docker Compose)

### Pré-requisitos

A implantação em container requer Docker Engine `24.0+` com Docker Compose `v2` junto dos utilitários `openssl`, `curl` e `jq`. Steps locais `exec` na imagem oficial Alpine `3.21` já incluem `sh`, `bash`, `git`, `ssh` (`openssh-client`), `curl`, `jq`, `node` (Node.js 22 LTS), `npm`, `tar`, `openssl`, `docker` CLI e `wally` pré-instalados. O desenvolvimento direto no host requer Erlang/OTP `27.3.4+` (compatível até Elixir `1.20` / OTP `29`), Elixir `1.18.4+` (`~> 1.17`), `git`, compilador C11 (`gcc` ou `clang`) e opcionalmente Node.js `22+`.

### 1. Gerar Segredos no `.env` e Subir o Motor (`OneAll` ou `oci-dind`)

Clone o repositório e gere segredos criptográficos de 256 bits para `WALLY_MASTER_KEY` e `WALLY_ADMIN_TOKEN` no `.env`:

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
```

Suba o motor standalone `OneAll` (steps POSIX `exec`):

```bash
docker compose up -d --build
```

Precisa executar **steps isolados em containers OCI (`"image": "alpine:3.21"`)** dentro do Docker Compose sem expor o `docker.sock` do host? Suba com o perfil sidecar `oci-dind` em um único comando (compartilha apenas `wally_west_work:/var/run/wally-work`, mantendo `/app/tmp` `0700` do cofre DETS isolado; em VMs/bare-metal você também pode usar Podman rootless + `systemd`, ou DooD com `WALLY_HOST_WORK_DIR`):

```bash
WALLY_DOCKER_HOST=tcp://wally-dind:2376 WALLY_DOCKER_TLS_VERIFY=1 docker compose --profile oci-dind up -d --build
```

### 2. Validar `/health`, `/ready` e `/metrics`

Verifique a disponibilidade (`/health`), a prontidão fail-closed das 3 tabelas `DETS` e dos supervisores (`/ready`) e as métricas Prometheus (`/metrics`), ou abra a Console Web `Flash Elixir` em `http://127.0.0.1:8390`:

```bash
curl -fsS http://127.0.0.1:8390/health
curl -fsS http://127.0.0.1:8390/ready
curl -fsS http://127.0.0.1:8390/metrics | head -n 20
```

### 3A. Fluxo em 1 Linha com a CLI Oficial `wally`

`./bin/wally` lê `WALLY_ADMIN_TOKEN` do `./.env` automaticamente. Os itens de `commands` de cada step (tanto em `exec` quanto em `oci`) executam dentro de uma **única sessão POSIX `/bin/sh -e` unificada**, preservando variáveis locais, `export`, `cd` e blocos multilinha `if`/`for` entre itens com log rastreável `[cmd i/N] $`:

```bash
cat <<'EOF' > .wally.json
// Pipeline-as-Code JSONC com autocomplete $schema no VS Code
{
  "$schema": "http://127.0.0.1:8390/schema/wally.schema.json",
  "name": "quickstart-ci",
  "env": {
    "SUITE_ENV": "ci"
  },
  "steps": [
    {
      "key": "lint",
      "name": "Lint e Sessão Shell Unificada",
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
        "bash --version | head -n 1 && git --version && node --version && jq --version",
        "echo testes ok"
      ]
    }
  ]
}
EOF

./bin/wally status
./bin/wally lint .wally.json
./bin/wally apply .wally.json
./bin/wally run quickstart-ci --wait
./bin/wally backup
```

### 3B. Fluxo Direto com `curl` na API REST `/api/v1`

Cadastre uma pipeline, dispare a execução (`{}` assume `"kind": "manual"` por padrão) e consulte o status da run e os logs do job diretamente via HTTP:

```bash
ADMIN_TOKEN="$(grep '^WALLY_ADMIN_TOKEN=' .env | cut -d= -f2-)"

PIPELINE_ID="$(curl -fsS -X POST http://127.0.0.1:8390/api/v1/pipelines \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "quickstart-curl-ci",
    "env": {"APP_STAGE": "smoke"},
    "steps": [
      {"key": "lint", "name": "Lint", "timeout_seconds": 60, "commands": ["export STEP_OK=1", "echo \"lint=$STEP_OK stage=$APP_STAGE\""]},
      {"key": "test", "name": "Testes", "needs": ["lint"], "timeout_seconds": 120, "commands": ["id -un", "echo testes ok"]}
    ]
  }' | jq -r '.id')"

RUN_ID="$(curl -fsS -X POST "http://127.0.0.1:8390/api/v1/pipelines/${PIPELINE_ID}/triggers" \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{}' | jq -r '.id')"

sleep 2
curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/runs/${RUN_ID}" | jq '{id, status, steps: [.steps[] | {key, job_id, status, exit_code}]}'

JOB_ID="$(curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/runs/${RUN_ID}" | jq -r '.steps[0].job_id')"

curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/jobs/${JOB_ID}/log?offset=0" | jq -r '.text'
```

Se você subiu o Compose com `--profile oci-dind`, valide também um step isolado em container OCI (`"image": "alpine:3.21"`):

```bash
OCI_PIPE_ID="$(curl -fsS -X POST http://127.0.0.1:8390/api/v1/pipelines \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "quickstart-oci-ci",
    "steps": [
      {
        "key": "alpine-check",
        "name": "Step OCI Alpine Isolado",
        "image": "alpine:3.21",
        "timeout_seconds": 120,
        "commands": [
          "MSG=\"hello-from-oci\"",
          "grep PRETTY_NAME /etc/os-release && echo \"$MSG\""
        ]
      }
    ]
  }' | jq -r '.id')"

./bin/wally run "${OCI_PIPE_ID}" --wait
```

### Modo 100% Headless e Console Web Ativável (`WALLY_SERVE_UI=false`)

Quando embarcado como motor S2S por trás de um portal interno de engenharia (via contrato formal **OpenAPI `3.1.0`** em `GET /api/v1/openapi.json`) ou operado apenas via CLI/GitOps, desative a console estática no ambiente:

```dotenv
WALLY_SERVE_UI=false
WALLY_FRONTEND_ENABLED=false
WALLY_FRONTEND_LOCKED=true
WALLY_COOKIE_AUTH_ENABLED=false
WALLY_CORS_ORIGINS=https://portal.exemplo.interno
WALLY_ADMIN_TOKEN=<hex-64-gerado-com-openssl>
WALLY_METRICS_TOKEN=<hex-64-dedicado-ao-prometheus>
```

Com a interface desligada, todas as rotas visuais (`/`, `/app.js`, `/app.css`, `/ui/*`, `/fonts/*`, `/docs/img/*`) retornam `404` JSON (`{"error": "NOT_FOUND"}`) e `GET /health` reporta `"serve_ui": false` e `"ui_mode": "headless"`, mantendo 100% de `/api/v1/*`, `/ready`, `/schema/wally.schema.json`, SSE, `/metrics` e webhooks operacionais. Se `WALLY_FRONTEND_LOCKED=false`, administradores também podem alternar a console sem reiniciar a VM BEAM via `PUT /api/v1/system/ui` (protegido contra auto-bloqueio por `409 UI_DISABLE_LOCKOUT_RISK` e confirmação `"confirm_headless": "HEADLESS"`).

## Topologias de Implantação, Kubernetes e Systemd

### 1. `OneAll` (`WALLY_ROLE=all`)

Concentra controlador, cofre `AES-256-GCM`, fila `ETS`/`DETS`, console web opcional e executor local `"local"` em um único container (`~55 MiB` a `110 MiB` de RSS em repouso conforme a contagem de núcleos/schedulers da CPU). Mesmo nesse modo, o nó aceita workers remotos adicionais (por exemplo, hosts macOS ou máquinas com GPU) e permite drenar o executor local via `PATCH /api/v1/runners/local` (`{"state": "draining"}`).

### 2. `Zero-Salus` (`LocalBearer` ou `OIDC / JWKS` Padrão)

O Wally West opera sem qualquer acoplamento obrigatório ao Salus IAM por meio dos adaptadores nativos em `WallyWest.Auth.Provider`:

| Variante `Zero-Salus` | Configuração | Comportamento |
| :--- | :--- | :--- |
| **LAN Privada / Loopback** | `provider: "none"` e `WALLY_ADMIN_TOKEN` vazio | Aceita administração apenas de `127.0.0.1`/`::1` ou sub-redes privadas RFC1918 (bloqueando hops públicos ou malformados em `X-Forwarded-For` / `X-Real-IP` com `401 UNAUTHORIZED`). |
| **Bearer Estático Local** | `WALLY_ADMIN_TOKEN` definido (`provider: "none"`) | Valida `Authorization: Bearer <token>` em tempo constante e adapta o Login Gate da console sem erros `503`. |
| **OIDC / JWKS Padrão** | `PUT /api/v1/integrations/iam` (`provider: "oidc"`) | Valida localmente JWTs `EdDSA` (`Ed25519`) e `RS256` (`>= 2048 bits`) contra Keycloak, Entra ID, Okta, Auth0 ou Dex (`/.well-known/openid-configuration`, cache ETS `300 s` e `roles_claim`). |

### 3. Frota Multi-Runner Dedicada e Pool Elástico (`dedicated-fleet` + `scale-pool`)

Implantações distribuídas separam o plano de controle (`WALLY_ROLE=controller`, `scheduler_slots: 0`) e delegam builds por afinidade `runs_on` a workers dedicados (`worker-node-a`, `worker-node-b`) junto de réplicas elásticas auto-registradas com `WALLY_RUNNER_BOOTSTRAP_TOKEN`:

```bash
cp .env.example .env
MASTER_KEY="$(openssl rand -hex 32)"
ADMIN_TOKEN="$(openssl rand -hex 32)"
BOOTSTRAP_TOKEN="$(openssl rand -hex 32)"

awk -v mk="$MASTER_KEY" -v at="$ADMIN_TOKEN" -v bt="$BOOTSTRAP_TOKEN" '
  /^WALLY_ROLE=/ { print "WALLY_ROLE=controller"; next }
  /^WALLY_MASTER_KEY=/ { print "WALLY_MASTER_KEY=" mk; next }
  /^WALLY_ADMIN_TOKEN=/ { print "WALLY_ADMIN_TOKEN=" at; next }
  /^WALLY_RUNNER_BOOTSTRAP_TOKEN=/ { print "WALLY_RUNNER_BOOTSTRAP_TOKEN=" bt; next }
  { print }
' .env > .env.tmp && mv .env.tmp .env
chmod 600 .env

docker compose --profile dedicated-fleet --profile scale-pool up -d --build --scale wally-worker-pool=3

curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/runners
```

Cada réplica do pool negocia um `runner_id` e token `wally_rnr_*` exclusivos em `POST /api/v1/runners/enroll` (`ephemeral: true`), executa jobs filtrados por `runs_on` (ex.: `["dedicated", "node-a"]` na raiz da pipeline ou em steps individuais), valida escritas por fencing monotônico `lease_epoch` (`409 STALE_LEASE`), transmite `$WALLY_ARTIFACTS` em blocos de `64 KiB` verificados por SHA-256 e remove seu registro no `SIGTERM` (`/api/v1/runners/deregister`).

### 4. Kubernetes (`k8s/*.yaml`, `PodSecurity: restricted`), `systemd` Endurecido e Alertas Prometheus

Manifestos prontos para aplicação vivem em [`k8s/`](k8s/) para o namespace `wally-system` sob política **`PodSecurity: restricted`** (`runAsNonRoot: true`, `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, `capabilities.drop: ["ALL"]`, `seccompProfile: RuntimeDefault`):

- `k8s/00-namespace.yaml` e `k8s/01-secrets.example.yaml`: namespace `wally-system` (`pod-security.kubernetes.io/enforce: restricted`) e Secrets segregados (`wally-controller-secrets` vs. `wally-runner-bootstrap`, sem `WALLY_MASTER_KEY` nos runners).
- `k8s/02-controller-statefulset.yaml` e `k8s/03-service.yaml`: `StatefulSet` single-writer do controlador (`replicas: 1` com PVC `ReadWriteOnce`, `livenessProbe` em `/health` e `readinessProbe` fail-closed em `/ready`) + Service `ClusterIP` (`:8390`).
- `k8s/04-runner-deployment.yaml` e `k8s/05-runner-hpa.yaml`: `Deployment` stateless de runners (`terminationGracePeriodSeconds: 3660`, probes em `/tmp/wally-ertstmp/runner.ready`) + `HorizontalPodAutoscaler` (`2..10` réplicas).

```bash
kubectl apply -f k8s/00-namespace.yaml
cp k8s/01-secrets.example.yaml /tmp/01-secrets.yaml
# preencha segredos hex de 32 bytes em /tmp/01-secrets.yaml, aplique e remova a cópia temporária:
kubectl apply -f /tmp/01-secrets.yaml && rm -f /tmp/01-secrets.yaml
kubectl apply -f k8s/02-controller-statefulset.yaml -f k8s/03-service.yaml -f k8s/04-runner-deployment.yaml -f k8s/05-runner-hpa.yaml
```

Para servidores Linux bare-metal e containers LXC, [`deploy/systemd/wally-west.service`](deploy/systemd/wally-west.service) entrega a unidade `systemd` endurecida (`User=wally`, `UMask=0077`, `ProtectSystem=strict`, `CapabilityBoundingSet=CAP_SETUID CAP_SETGID CAP_KILL CAP_CHOWN`), acompanhada de 6 regras SRE para Prometheus/Alertmanager em [`deploy/prometheus-alerts.yml`](deploy/prometheus-alerts.yml) (`WallyInstanceDown`, `WallyDetsDegraded`, `WallyDetsNear2GiBCeiling`, `WallyTieredStorageRecommended`, `WallyRunnerFleetOffline`, `WallyHighStepFailureRate`).

## Armazenamento em Camadas Opcional, Histórico Frio e Consultor de Escala (`Zero-SQL`)

Por padrão, o Wally West opera em modo `inline` (`WALLY_TIERED_STORAGE_ENABLED=false`), mantendo logs de execução dentro de `wally-west.dets` com zero configuração extra. À medida que a instalação cresce, o **Consultor de Escala** monitora continuamente três limiares configuráveis e sinaliza a recomendação preventiva em `GET /api/v1/system/storage`, na estação **Integrações** (`#/integracoes`) e na métrica Prometheus `wally_tiered_storage_recommended`:

- `500` runs disparadas (`WALLY_TIERED_RECOMMEND_RUNS=500`)
- `100` pipelines cadastradas (`WALLY_TIERED_RECOMMEND_PIPELINES=100`)
- `256 MiB` de ocupação no arquivo `DETS` (`WALLY_TIERED_RECOMMEND_DETS_MB=256`)

![Armazenamento em Camadas ativo com Histórico Frio e Consultor de Escala](docs/img/tiered-storage-ativo-historico-frio.png)

Ao ativar `WALLY_TIERED_STORAGE_ENABLED=true` (ou em runtime via `PUT /api/v1/system/storage`, além de compactação retroativa em `POST /api/v1/system/storage/compact`):

1. `WallyWest.LogStore` descarrega o log de todo job finalizado para `logs/<trigger_id>/<job_id>.log.gz` em permissão `0600` sob diretórios `0700` auditados por `File.lstat` (com réplica S3/MinIO SigV4 opcional interpolada nativamente no `docker-compose.yml` via `WALLY_ARTIFACT_S3_*`, e descompressão limitada contra zip-bombs via `:zlib.safeInflate/2`), hidratando `GET /api/v1/jobs/:id/log` sob demanda.
2. `WallyWest.ColdArchive` sela runs podadas pela retenção em arquivos mensais `archive/runs/YYYY-MM.jsonl.gz` (consultáveis com filtro de ACL em `GET /api/v1/runs/archive`) e segmentos rotacionados de auditoria em `archive/audit/*.jsonl.gz`.
3. Sem o corpo dos logs no `DETS`, cada job ocupa cerca de `500 bytes`. Uma malha corporativa com **`5.000` pipelines × `20` runs retidas × `5` jobs (`500.000` jobs)** estabiliza em aproximadamente **`250 MB` no `DETS`** (**8x abaixo** do limite estrutural de `2 GB` do Erlang `DETS`).

## Integração IAM Pós-Quântica (`Salus IAM Auth`)

Ambientes que exigem criptografia resistente a computadores quânticos contam com integração nativa plugável (zero dependências Hex externas) com o **[Salus IAM Auth](https://github.com/eriktonon/salus-iam-auth)** via `WALLY_SALUS_ISSUER_URL` ou configuração cifrada em runtime (`PUT /api/v1/integrations/iam` com `provider: "salus"`):

- Sessões humanas BFF via **Phantom Cookie** (`wally_salus_sid`, `HttpOnly`, indexado em cache ETS curto apenas por `SHA-256(sid)`), suporte a MFA TOTP e validação local de JWKS `EdDSA` (`Ed25519`).
- Autenticação machine-to-machine com **tokens S2S híbridos pós-quânticos de 4 partes (`Ed25519 + ML-DSA-65`)** validados em modo fail-closed contra `/oauth2/introspect`, além de emissão `client_credentials` e RFC 8693 `token-exchange` em `/api/v1/auth/token`.
- **Segregação de Funções (`SoD`) em gates manuais:** steps com `"approval": {"roles": ["wally:runs:approve"], "forbid_trigger_author": true, "timeout_minutes": 60}` garantem criptograficamente que o autor do disparo ou commit não possa aprovar o próprio deploy em produção (`author != approver`, inclusive propagando `triggered_by` imutável através de cadeias `on.pipeline`). Veja o [Guia 07: Acoplando o Salus IAM Auth Pós-Quântico Passo a Passo](docs/04-integracoes-e-cofre/07-acoplamento-salus-iam-pqc.md) para o roteiro completo do zero à produção.

## Pipeline-as-Code Multi-Forge (`.wally.json`, JSONC, Auto-Sync Outbound, Monorepos e Webhooks)

Versione `.wally.json` (ou caminhos customizados de monorepo como `apps/billing/.wally.json` ou `.wally/billing.json`) em repositórios **GitLab ou GitHub** operando sob privilégio mínimo estrito **`Contents: Read-only`** (`read_repository` no GitLab). As definições aceitam JSONC cru (`//`, `/* */` e vírgulas finais, inclusive sob `Content-Type: application/json`), rejeitam campos desconhecidos com sugestão acionável de correção (`422 UNKNOWN_PIPELINE_FIELD` / `422 UNKNOWN_STEP_FIELD`, preservando extensões `x_*`), habilitam autocomplete no VS Code via `"$schema": "http://127.0.0.1:8390/schema/wally.schema.json"`, suportam mapas `"env": {}` (`pipeline.env < step.env < trigger.env / parameters < segredos do cofre`) e filtram caminhos alterados com `on.paths`.

Vincule múltiplas pipelines de um mesmo monorepo usando `file_path` distintos em `POST /api/v1/pipelines/:id/bind` (`{"origin": "git", "provider": "github", "repo": "acme/monorepo", "file_path": "apps/billing/.wally.json"}`) sem `409 BIND_CONFLICT`, sincronize o manifesto remoto sob demanda sem precisar criar commit artificial via `POST /api/v1/pipelines/:id/sync` e opere em dois modos complementares de disparo:

1. **Auto-Sync Outbound Zero-Port (`WallyWest.ScmPoller`, `WALLY_SCM_POLL_SECONDS=25`)**: funciona imediatamente atrás de LAN privada/NAT sem abrir portas no firewall, monitorando branches GitHub/GitLab com `If-None-Match` condicional (`ETag` -> `304 Not Modified`, custo zero de rate-limit no GitHub em ticks ociosos), baseline seguro no boot e deduplicação `{pipeline_id, sha}`.
2. **Webhooks Inbound Assinados (`POST /api/v1/webhooks/github` ou `/gitlab`)**: aponte um único **webhook de Organização GitHub ou Grupo GitLab** (sem `?pipeline_id=`) para entrega instantânea entre 50+ repositórios auto-roteados por `(provider, repo)` e `on.paths`:

```jsonc
// apps/billing/.wally.json — JSONC com $schema, env, on.paths e sessão unificada /bin/sh -e
{
  "$schema": "http://127.0.0.1:8390/schema/wally.schema.json",
  "name": "billing-service-ci",
  "runs_on": ["linux", "dedicated"],
  "env": {
    "NODE_ENV": "test"
  },
  "on": {
    "push": ["main"],
    "merge_request": ["*"],
    "tag": ["v*"],
    "paths": ["apps/billing/**", "packages/shared/**"]
  },
  "concurrency": {
    "group": "billing-${branch}",
    "cancel_in_progress": true
  },
  "keep_runs": 30,
  "steps": [
    {
      "key": "test-and-package",
      "name": "Executar Testes e Gerar Bundle",
      "timeout_seconds": 300,
      "runs_on": ["linux", "dedicated", "node-a"],
      "env": {
        "CI_STEP": "package"
      },
      "source": {
        "provider": "github",
        "repo": "acme/monorepo",
        "revision": "main"
      },
      "cache": {
        "key_files": ["apps/billing/package-lock.json"],
        "paths": ["apps/billing/node_modules"]
      },
      "commands": [
        "export HOME=\"$PWD/.home\" NPM_CONFIG_CACHE=\"$PWD/.npm\"",
        "cd apps/billing",
        "npm ci --no-audit --no-fund && npm test",
        "tar -czf \"$PWD/portal_bundle.tar.gz\" dist package.json"
      ],
      "reports": {
        "junit": ["apps/billing/reports/junit.xml"]
      },
      "paths": ["apps/billing/portal_bundle.tar.gz"],
      "retry": {
        "max": 2,
        "on": ["exit_code", "timeout"]
      }
    },
    {
      "key": "approve-prod",
      "name": "Aprovar Deploy em Produção",
      "needs": ["test-and-package"],
      "approval": {
        "roles": ["wally:runs:approve", "wally:admin"],
        "forbid_trigger_author": true,
        "timeout_minutes": 120
      }
    },
    {
      "key": "deploy-prod",
      "name": "Publicar Bundle Verificado em srv-prod-01",
      "needs": ["approve-prod"],
      "runs_on": ["linux", "dedicated", "node-b"],
      "timeout_seconds": 180,
      "commands": [
        "BUNDLE=\"$WALLY_ARTIFACTS/test-and-package/portal_bundle.tar.gz\"",
        "test -s \"$BUNDLE\" && sha256sum \"$BUNDLE\""
      ]
    }
  ]
}
```

## SDK de Plugins CI/CD-First (`#/plugins`), Control Plane MCP (`#/mcp`) e Marketplace

O Wally West `v0.9.0` desacopla a extensibilidade em três domínios dedicados e sem dependências externas no runtime BEAM:

- **SDK de Plugins CI/CD-First em Camadas (`#/plugins` `Catálogo & Instalados · Desenvolver (SDK)`, `/api/v1/plugin-packages*`, `/api/v1/plugin-packages/catalog*`, `/api/v1/x/*`, `./bin/wally plugin-packages`)**: **100% desabilitado no Dia 0** (nenhum plugin nasce ativo, nenhuma aba extra aparece em Pipelines/Runs e `pin_to_menu: false` por padrão garante que páginas `"point": "page"` abram via `#/plugins` → `Abrir página` `#/x/<id>/` sem poluir a barra lateral principal, salvo opt-in explícito do admin). Opera um único formato `.tgz` (`wally-plugin.json` v1 com **7 permissões fechadas**: `pipelines:read`, `runs:read`, `runs:logs:read`, `runs:artifacts:read`, `runs:trigger`, `runners:read` e `events:read`) em duas camadas:
  - **Camada 1 (Frontend-Only · Sem Daemon Externo)**: iframes `sandbox="allow-scripts"` + `MessageChannel` consumindo rotas autorizadas `/api/v1/*` via `sdk.fetch()`, incluindo **3 plugins nativos de CI/CD embarcados em `priv/bundled-plugins/*.tgz`** (todos `disabled` por padrão): `artifact-inspector` (*Inspetor de Artefatos & Relatórios* — `run.panel` inspecionando SARIF/Trivy, SBOM CycloneDX, Terraform Plan JSON e manifestos de build via `runs:artifacts:read`), `dora-delivery` (*Métricas DORA de Entrega* — `pipeline.tab` + `home.card`) e `finops-estimator` (*Estimador de Custos de Runners* — `page`, `pipeline.tab`, `run.panel` e `home.card`).
  - **Camada 2 (Frontend + Backend HTTP Externo)**: faz gateway para microsserviços out-of-process do time dono em `/api/v1/x/<id>/*` com JWTs Ed25519 de 60 s (`/api/v1/x/.well-known/jwks.json`), `wally_plg_` + OBO (`X-Wally-On-Behalf-Of`), anti-SSRF IP-pinned + `backend_ack` e webhooks HMAC (`X-Wally-Signature`), exemplificado pelo tutorial completo `examples/plugins/cost-explorer/`. Veja o [Guia 09: SDK de Plugins em Camadas](docs/04-integracoes-e-cofre/09-sdk-plugins-acoplamento-codigo.md).
- **Servidor MCP e Control Plane Seguro para LLMs (`#/mcp`, `POST /api/v1/mcp`, `GET/PUT /api/v1/mcp/config`, `./bin/wally mcp`)**: transporte JSON-RPC 2.0 Streamable HTTP stateless (`2025-03-26` e `2024-11-05`) e ponte `stdio` governados por três anéis concêntricos de permissão (`WALLY_MCP_MODE=read_only | author_only | full`, travável via `WALLY_MCP_MODE_LOCKED=true`). Expõe **14 tools** (observabilidade/RCA, autoria/lint/save com `409 GITOPS_READONLY` e controle operacional `wally_trigger_run`, `wally_cancel_run`, `wally_decide_approval` aplicando Segregação de Funções `forbid_trigger_author`), **4 famílias de resources `wally://*`** e **3 prompts guiados**. Veja o [Guia 08: Servidor MCP e Control Plane Seguro para LLMs](docs/04-integracoes-e-cofre/08-servidor-mcp-controle-llms.md).
- **Marketplace Offline-First e Step Actions Tipados (`#/pipelines/new` `Modelos & Actions`, `/api/v1/marketplace*`, `/api/v1/plugins*`)**: 6 blueprints bilíngues `.wally.json` (`aws-eks-gitops-deploy`, `azure-aks-acr-deploy`, `nodejs-typescript-ci`, `rust-microservice-hardened`, `go-microservice-distroless`, `secops-cve-sbom-gate`) mais 6 Step Actions built-in da DAG (`secops-cve-scan@1`, `sbom-cyclonedx@1`, `oci-hardened-build@1`, `eks-rollout@1`, `aks-rollout@1`, `node-ci-guard@1`) e publicação `POST /api/v1/plugins` injetando exclusivamente `$WALLY_INPUT_<UPPER_KEY>` (`422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN`). Veja o [Guia 13: Marketplace de Pipelines e Step Actions Tipados](docs/03-guia-de-steps-e-dag/13-marketplace-e-step-actions.md).

```bash
./bin/wally plugin-packages catalog
./bin/wally plugin-packages enable artifact-inspector --grant runs:read,runs:artifacts:read
./bin/wally plugins list
./bin/wally marketplace init rust-microservice-hardened -o .wally.json --name payments-rust-ci --force --apply

# Conectar o Claude Code diretamente ao Servidor MCP Governado (14 Tools) do Wally West:
claude mcp add --transport http wally-west http://127.0.0.1:8390/api/v1/mcp \
  --header "Authorization: Bearer ${ADMIN_TOKEN}"
```

## Controles de Segurança e Exposição Segura de Webhooks

> **Aviso de Modelo de Ameaça (⚠️)**: Escolha o backend de step compatível com o nível de confiança dos autores da pipeline. O modo `exec` (`image` omitido) isola UID/GID via `wally-step-helper` (`uid 1001`), mas compartilha o kernel Linux e a rede do container do runner (recomendado para autores internos confiáveis). Para isolamento de filesystem e rede `--network=none`, declare `image:` (modo `oci` via Podman, Docker ou Compose `--profile oci-dind`). Consulte [SECURITY.md](SECURITY.md) para a política completa.

| Fronteira de Defesa | Controle Implementado (`v0.9.0`) |
| :--- | :--- |
| **SDK de Plugins em Camadas e RBAC Fail-Closed** | Tokens Bearer com `roles == []` falham fechado (`403`) e `wally:api` isolado concede apenas `:read`. Plugins do SDK nascem 100% desabilitados no Dia 0 (`pin_to_menu: false`), rodam por padrão em `sandbox="allow-scripts"` + `MessageChannel` (`WALLY_PLUGIN_ALLOW_TRUSTED=0` por padrão), exigem extração em 3 fases `:zlib.safeInflate/2` com `X-Wally-Package-Sha256` fixado, `PluginHttp` IP-pinned + `backend_ack`, STS Ed25519 de 60 s e `wally_plg_` + OBO (`403 obo_required` para `runs:trigger`, `runs:logs:read` e `runs:artifacts:read` sem OBO). |
| **Cofre AEAD e Rekey sem Downtime** | `AES-256-GCM` com chave derivada por `HKDF-SHA256` a partir de `WALLY_MASTER_KEY` (fail-closed em `MIX_ENV=prod`), rotação de chave sem downtime via `WALLY_MASTER_KEY_PREVIOUS` + `POST /api/v1/system/vault/rekey`, `AAD` contextual, API write-only (`sha256_prefix`) e `rekey_guard` (`422 TOKEN_REQUIRED_ON_URL_CHANGE`). |
| **Step Actions (`WALLY_INPUT_*`) e MCP em 3 Anéis** | Step Actions proíbem interpolação shell `${{` (`422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN`) e injetam `WALLY_INPUT_*` via `env`; `WallyWest.Mcp` governa 14 tools por `WALLY_MCP_MODE` (`read_only < author_only < full`), 4 resources `wally://*` zero-secret-leak, ACL por pipeline e SoD (`forbid_trigger_author`). |
| **Drop de Privilégios POSIX (`exec`)** | Motor sob `wally` (`uid 1000`); helper C11 `/usr/local/bin/wally-step-helper` (`04750`, `CapBnd=0xe1`) faz queda irreversível para `wally-step` (`uid 1001`), ativa `PR_SET_NO_NEW_PRIVS=1`, filtra ambiente por allowlist de 10 chaves, isola workspaces em `WALLY_WORK_DIR` (`/var/run/wally-work`) fora de `/app/tmp` (`0700` DETS) e encerra árvores `PGID` verificadas em `/proc`. |
| **Sandbox OCI e Proxy Egress `:443`/SNI** | Containers efêmeros com `--network=none`, `--cap-drop=ALL`, `--security-opt=no-new-privileges` e `--pids-limit=128`; sidecars `services` em redes `--internal` (`wally-svc-*`); `network: "egress"` restrito a túneis `CONNECT` autenticados em `:443` com validação TLS SNI contra `WALLY_EGRESS_ALLOWLIST`. |
| **Anti-Symlink e Anti-Zip-Bomb** | Inspeção `File.lstat/1` segmento a segmento em `$WALLY_ARTIFACTS`, cache de lockfile, `.log.gz` e `#/docs`; descompressão GZIP limitada por `:zlib.safeInflate/2` (`16 MiB` entrada / `128 MiB` saída) e parser JUnit XML com teto `max_heap_size` sem DTD/XXE. |
| **Webhooks Fail-Closed, Guarda de Proxy e CSP** | Comparação HMAC/token em tempo constante sobre SHA-256 (`401 INVALID_WEBHOOK` sem segredo), bloqueio padrão de MRs/PRs de forks externos (`202 FORK_MR_BLOCKED` em GitHub, GitLab, Bitbucket e Azure DevOps), bloqueio de IPs públicos em `X-Forwarded-For` / `X-Real-IP` no modo LAN aberta e `Content-Security-Policy` estrita (zero CDNs). |

### Expondo Apenas Webhooks via Reverse Proxy TLS

Mantenha o container restrito ao loopback (`WALLY_HOST_BIND=127.0.0.1`), configure `WALLY_ADMIN_TOKEN` obrigatoriamente e publique no Nginx externo somente `POST /api/v1/webhooks/:provider`:

```nginx
server {
    listen 443 ssl http2;
    server_name hooks.exemplo.com;

    client_max_body_size 1m;

    location ~ ^/api/v1/webhooks/(github|gitlab|azuredevops|bitbucket)$ {
        limit_except POST { deny all; }
        proxy_pass http://127.0.0.1:8390;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }

    location / {
        return 404;
    }
}
```

| Provedor (`:provider`) | Cabeçalhos de Autenticação Aceitos |
| :--- | :--- |
| `github` | `x-hub-signature-256: sha256=<hex>` (HMAC-SHA256 sobre o corpo bruto) ou `x-wally-token: <segredo>` |
| `gitlab` | `x-gitlab-token: <segredo>` ou `x-wally-token: <segredo>` |
| `bitbucket` | `x-hub-signature-256: sha256=<hex>`, `x-hub-signature: sha256=<hex>` ou `x-wally-token: <segredo>` |
| `azuredevops` | `x-wally-token: <segredo>`, `x-hub-signature-256: sha256=<hex>` ou `Authorization: Basic <base64(usuario:segredo)>` |

## Variáveis de Ambiente Principais

| Variável | Padrão | Descrição |
| :--- | :--- | :--- |
| `WALLY_MASTER_KEY` / `WALLY_MASTER_KEY_PREVIOUS` | Obrigatória em `prod` / Vazio | Chave mestra (`>= 16` bytes; recomendado `openssl rand -hex 32`) do cofre `AES-256-GCM`, mais chave anterior opcional para rotação sem downtime via `POST /api/v1/system/vault/rekey`. |
| `WALLY_ADMIN_TOKEN` | Vazio | Credencial *break-glass* local (`Authorization: Bearer <token>`) sempre ativa. Sem ela e sem IAM `required`, aceita administração apenas de clientes diretos em loopback/RFC1918. |
| `WALLY_ROLE` | `all` | Papel topológico do nó BEAM: `all`, `controller` ou `runner`. |
| `WALLY_CONTROLLER_URL` | Vazio | URL base do controlador consumida por workers `WALLY_ROLE=runner`. |
| `WALLY_RUNNER_TOKEN` / `WALLY_RUNNER_BOOTSTRAP_TOKEN` | Vazio | Token estático `wally_rnr_*` (`POST /api/v1/runners`) ou segredo compartilhado (`>= 16` bytes) para auto-enrollment elástico (`POST /api/v1/runners/enroll`). |
| `WALLY_RUNNER_NAME` / `WALLY_RUNNER_TAGS` | Hostname / Vazio | Nome lógico e lista CSV de tags `runs_on` anunciadas pelo runner (ex.: `linux,dedicated,node-a`). |
| `WALLY_OCI_RUNTIME` / `WALLY_DOCKER_HOST` | `auto` / Vazio | Seletor do binário OCI (`auto`, `none`, `/usr/bin/podman`, `/usr/bin/docker`) e endpoint mTLS Docker remoto opcional (`tcp://wally-dind:2376` com `WALLY_DOCKER_TLS_VERIFY=1` para `--profile oci-dind`). |
| `WALLY_WORK_DIR` / `WALLY_HOST_WORK_DIR` | `/var/run/wally-work` / Vazio | Volume efêmero de workspaces de steps (isolado de `/app/tmp` `0700` do cofre DETS) e caminho equivalente no host para montagens DooD. |
| `WALLY_FRONTEND_ENABLED` / `WALLY_SERVE_UI` | `true` | Habilita (`standalone`) ou desliga (`headless`) a entrega da console web estática na porta `:8390`. |
| `WALLY_FRONTEND_LOCKED` | `false` | Quando `true`, trava o modo visual definido no ambiente e bloqueia `PUT /api/v1/system/ui` (`409 FRONTEND_MODE_LOCKED_BY_ENV`). |
| `WALLY_COOKIE_AUTH_ENABLED` / `WALLY_CORS_ORIGINS` | `true` / Vazio | Controla sessões por cookie (`403 HEADLESS_S2S_ONLY` quando `false`) e origens CORS permitidas em `/api/v1/*`. |
| `WALLY_MCP_MODE` / `WALLY_MCP_MODE_LOCKED` | `full` / `false` | Governa o anel operacional das 14 tools MCP (`read_only`, `author_only` ou `full`) e opcionalmente trava `PUT /api/v1/mcp/config` (`409 MCP_MODE_LOCKED_BY_ENV`). |
| `WALLY_PLUGIN_ALLOW_TRUSTED` / `WALLY_PLUGIN_BACKEND_ALLOW` | `0` / Vazio | Isolamento `trusted` de plugins desligado por padrão (`403 trusted_disabled_by_operator`); allowlist obrigatória opcional `cidr[:porta]\|host[:porta]` para backends de plugins (além de `WALLY_PLUGIN_ALLOW_LOOPBACK=0` em dev, `WALLY_PUBLIC_ORIGIN` para CSP por origem no shell e `WALLY_BACKUP_PLUGIN_PACKAGES=true` para incluir/omitir `plugin-packages/*.tgz` no hot-backup). |
| `WALLY_METRICS_TOKEN` | Vazio | Bearer token opcional dedicado exigido em `GET /metrics` quando configurado, isolando o Prometheus do `WALLY_ADMIN_TOKEN`. |
| `WALLY_SCM_POLL_SECONDS` | `25` | Intervalo do watcher outbound de branches (`WallyWest.ScmPoller`, mínimo `5` s; `0`, `false`, `off` ou `no` desativa) com `If-None-Match` (`ETag`/`304`) para GitHub e GitLab em LAN/NAT. |
| `WALLY_HOST_BIND` / `WALLY_HOST_PORT` / `WALLY_HTTP_PORT` | `127.0.0.1` / `8390` / `8390` | IP/porta publicados no host pelo Docker Compose e porta interna do `Bandit`. |
| `WALLY_STEP_USER` / `WALLY_EGRESS_ALLOWLIST` | `wally-step` / Vazio | Conta POSIX (`uid 1001`) do modo `exec` e allowlist CSV (`host` em `:443` ou `host:port`) do proxy `CONNECT` para steps OCI `network: "egress"`. |
| `WALLY_SCHEDULER_SLOTS` / `WALLY_MAX_STEP_TIMEOUT` | `schedulers_online` / `3600` | Concorrência máxima local de jobs e teto de `timeout_seconds` permitido por step (`3600..86400`). |
| `WALLY_MAX_LOG_BYTES` / `WALLY_MAX_ARTIFACT_BYTES` | `1048576` / `268435456` | Tetos por job para log UTF-8 (`1 MiB`) e artefatos (`256 MiB`). |
| `WALLY_RETENTION_RUNS` / `WALLY_RETENTION_DAYS` | `200` / Desativado | Retenção global de runs encerradas por contagem ou idade em dias. |
| `WALLY_TIERED_STORAGE_ENABLED` / `LOCKED` | `false` / `false` | Ativa e opcionalmente trava o offload GZIP `.log.gz` + histórico frio `.jsonl.gz` (`WallyWest.TieredStorage`). |
| `WALLY_DEFAULT_PIPELINE_KEEP_RUNS` | `20` | Retenção padrão justa por pipeline (`1..200`) quando o Armazenamento em Camadas está ativo. |
| `WALLY_TIERED_RECOMMEND_RUNS` / `PIPELINES` / `DETS_MB` | `500` / `100` / `256` | Limiares do Consultor de Escala para recomendar a ativação do Armazenamento em Camadas. |
| `WALLY_ARTIFACT_S3_ENDPOINT` / `BUCKET` / `ACCESS_KEY` / `SECRET_KEY` / `REGION` | Vazio / `us-east-1` | Backend S3/MinIO opcional interpolado nativamente no `docker-compose.yml` com verificação obrigatória de sidecar `<key>.sha256`. |
| `WALLY_SALUS_ISSUER_URL` / `AUDIENCE` / `CLIENT_ID` / `CLIENT_SECRET` / `REQUIRED` | Vazio / `wally-west-api` | Configuração declarativa de fallback para federação OAuth 2.1 / PQC com o Salus IAM Auth. |
| `WALLY_<SCM>_URL` / `TOKEN` / `WEBHOOK_SECRET` / `STATUS_TOKEN` | Vazio (`github.com` / `bitbucket.org`) | Credenciais declarativas de fallback para `GITLAB`, `GITHUB`, `AZUREDEVOPS` e `BITBUCKET` (além de `WALLY_GITLAB_STATUS_TOKEN`, `WALLY_GITHUB_STATUS_TOKEN` e `WALLY_PUBLIC_URL`). |

## Referência da API REST `/api/v1` e Métricas Prometheus

Todas as respostas incluem cabeçalhos defensivos, diagnósticos estruturados `{"error": "<CODIGO>", "detail": "..."}` em erros `409`/`422` e limite de payload JSON de `1 MiB`. A especificação formal completa **OpenAPI `3.1.0`** é servida dinamicamente em `GET /api/v1/openapi.json`.

| Método | Rota | Escopo / Guarda | Descrição |
| :--- | :--- | :--- | :--- |
| `GET` | `/health` e `/api/v1/health` | Pública | Saúde HTTP `O(1)` zero-DNS, `version` (`"0.9.0"`), `role`, `dets_ok`, `s3_enabled`, `runners_online`, `fleet_slots`, `serve_ui`, `ui_mode` e conectores. |
| `GET` | `/ready` e `/api/v1/ready` | Pública | Prontidão fail-closed (`200` `status: "ready"` quando as 3 tabelas `DETS` e supervisores estão íntegros; `503 SERVICE_UNAVAILABLE` se degradado). |
| `GET` | `/schema/wally.schema.json` e `/api/v1/schema/wally.schema.json` | Pública | JSON Schema Draft 2020-12 para autocomplete de `.wally.json` no editor (`$schema`). |
| `GET` | `/api/v1/openapi.json` | `:read` / Local | Contrato completo OpenAPI `3.1.0` das rotas e schemas. |
| `GET` | `/metrics` | `WALLY_METRICS_TOKEN` opcional | Métricas **Prometheus `0.0.4`** (aberta se vazio; exige `Authorization: Bearer <WALLY_METRICS_TOKEN>` quando definido): `wally_up`, `wally_build_info`, `wally_jobs{status}`, `wally_queue_depth`, `wally_scheduler_slots`, `wally_job_events_total`, `wally_job_duration_milliseconds_*`, `wally_cache_hits_total`, `wally_dets_size_bytes` e `wally_tiered_storage_*`. |
| `GET/POST` | `/api/v1/auth/*` | IAM Plugável / RBAC | Status e sessão do provedor ativo (`salus`, `oidc`, `none`), `/connectivity`, login/logout Phantom, tokens S2S PQC e `/users`. |
| `GET/PUT/DELETE/POST` | `/api/v1/integrations/iam*` | `:iam_admin` / `:vault_manage` | Configuração cifrada write-only do IAM plugável no cofre (`Salus`, `OIDC / JWKS` ou `LocalBearer`), `rekey_guard` e verificação `/test`. |
| `GET/PUT` | `/api/v1/system/ui` | `:iam_admin` / `:vault_manage` | Estado e alternância runtime da Console Web com trava `409 UI_DISABLE_LOCKOUT_RISK` e `confirm_headless`. |
| `GET/PUT/POST` | `/api/v1/system/storage` e `/compact` | `:iam_admin` / `:vault_manage` | Estado do Armazenamento em Camadas, métricas do Consultor de Escala, ativação em tempo de execução e compactação retroativa para `.log.gz`. |
| `POST` | `/api/v1/system/backup` | `:iam_admin` / `:vault_manage` | Hot-backup atômico `.tgz` (`0600`) sem downtime das 3 tabelas `DETS`, `audit.jsonl`, `templates.json`, `plugins.json` (sem `webhook_secret`), `plugin-packages/*.tgz` (controlado por `WALLY_BACKUP_PLUGIN_PACKAGES`) e `manifest.json` (`?download=true` transmite o arquivo com `x-wally-sha256`; exclui `plugin-sts-keys.json`). |
| `POST` | `/api/v1/system/vault/rekey` | `:iam_admin` / `:vault_manage` | Recriptografa atomicamente `wally-integrations.dets` e os `webhook_secret` em `plugins.json` (`AES-256-GCM`) de `WALLY_MASTER_KEY_PREVIOUS` para `WALLY_MASTER_KEY` (`422 REKEY_DECRYPT_FAILED` se divergir). |
| `GET` | `/api/v1/events` e `/api/v1/audit` | `:read` + ACL/Cofre | Stream SSE em tempo real e trilha append-only `audit.jsonl` filtrados por `can_read?` e `:vault_manage`. |
| `POST` | `/api/v1/pipelines/lint` | `:read` | Valida definições `.wally.json` em JSON ou JSONC cru (aciclicidade DAG, validação estrita `UNKNOWN_*_FIELD`, profundidade `<= 16`, `env`, `runs_on`, `uses`) sem persistir. |
| `GET/POST/PUT/DELETE` | `/api/v1/pipelines*`, `/:id/bind` e `/:id/sync` | `:read` / `:pipelines_write` + ACL | CRUD de pipelines DAG (aceitando JSONC cru sob `application/json`), refs remotas, bind GitOps GitLab/GitHub (`file_path`) e sync remoto sob demanda (`POST /:id/sync`, `PIPELINE_FILE_*`). |
| `GET/POST` | `/api/v1/templates*` | `:read` / `:pipelines_write` | Catálogo imutável de templates de step versionados (`uses: nome@versao`). |
| `GET/POST` | `/api/v1/plugins*` | `:read` / `:pipelines_write` | Catálogo de Step Actions tipados da DAG (`6` built-ins + plugins customizados imutáveis em `templates.json`, `WALLY_INPUT_*`, `422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN`). |
| `GET/POST/DELETE` | `/api/v1/plugin-packages*`, `/api/v1/plugin-packages/catalog*`, `/api/v1/plugin-registry`, `/api/v1/x/*`, `/api/v1/x/.well-known/jwks.json`, `/api/v1/plugin-sts/rotate` | `:iam_admin` / `:read` / `:runs_operate` / Pública (JWKS) | Ciclo de vida do SDK de Plugins CI/CD-First (100% desabilitado no Dia 0, `pin_to_menu: false`), catálogo nativo (`artifact-inspector`, `dora-delivery`, `finops-estimator`), registry de extensões, gateway IP-pinned com JWT Ed25519 de 60 s, descoberta JWKS e rotação STS. |
| `GET/POST` | `/api/v1/marketplace*` e `/:slug/instantiate` | `:read` / `:pipelines_write` + ACL | Blueprints oficiais offline-first bilíngues (`EKS`, `AKS`, `Node.js`, `Rust`, `Go`, `SecOps`) e instanciação em 1 passo com overrides. |
| `GET/PUT` | `/api/v1/mcp/config` | `:read` / `:iam_admin` ou `:vault_manage` | Inspeciona ou alterna `WALLY_MCP_MODE` (`read_only`, `author_only`, `full`) e a matriz das 14 tools (`409 MCP_MODE_LOCKED_BY_ENV` quando travado). |
| `GET/POST` | `/api/v1/mcp` | `:read` (+ anel, `:pipelines_write`, `:runs_operate`, SoD) | Servidor MCP JSON-RPC 2.0 Streamable HTTP embarcado (`2025-03-26` / `2024-11-05`) com 14 tools, 4 resources `wally://*` e 3 prompts sob ACL zero-leak e Gate SoD. |
| `POST` | `/api/v1/pipelines/:id/triggers` | `:runs_operate` + `operate` | Disparo manual parametrizado (`{}` assume `kind: "manual"`, aceitando `revision`, `env` e `parameters` tipados) ou agendamento. |
| `GET/POST` | `/api/v1/runs*` e `/api/v1/runs/archive` | `:read` / `:runs_operate` + ACL | Execuções ativas (com resumo JUnit `tests`), cancelamento de run e consulta ao histórico frio `.jsonl.gz`. |
| `GET/POST` | `/api/v1/jobs*` | `:read` / `:runs_operate` + ACL | Listagem enxuta, log incremental `?offset=`, artefatos SHA-256, `/cancel`, `/retry` e deliberação `/approve` ou `/reject` com SoD. |
| `GET/POST/PATCH/DELETE` | `/api/v1/runners*` e `/leases/*` | `:vault_manage` / `RunnerBearerAuth` | Gestão da frota, auto-enrollment `/enroll`, `/deregister`, `/heartbeat`, long-poll `/claim` (`lease_epoch`) e streaming `64 KiB` de artefatos. |
| `GET/PUT/DELETE/POST` | `/api/v1/integrations*`, `/secrets*`, `/notifications*` | `:vault_manage` / `:pipelines_write` | Conectores SCM write-only, verificação `/:provider/test`, catálogos GitLab (`/gitlab/projects`, `/gitlab/blob`) e GitHub (`/github/repos`, `/github/file`), segredos `env`/`file`/`ssh_key` e alertas outbound. |
| `GET` | `/api/v1/docs` e `/api/v1/docs/:slug` | `:read` | Catálogo estruturado das 5 trilhas / 30 guias Markdown auditados por `File.lstat`. Use `?lang=en` para o catálogo em inglês. |
| `POST` | `/api/v1/webhooks/:provider` | Segredo SCM | Ingestão fail-closed de eventos `push`, `merge_request` e `tag` (direcionado via `?pipeline_id=` ou auto-roteado entre repositórios da org/grupo pelo payload + `on.paths`). |

## Portal Integrado `#/docs` (30 Guias Técnicos)

Na console web ativa, a rota `#/docs` entrega uma estação de documentação em três colunas (navegação categorizada, leitura Markdown com renderizador nativo Mermaid SVG e sumário dinâmico). Os guias em português ficam em `docs/` e [docs/manifest.json](docs/manifest.json). Os guias em inglês ficam em `docs/en/` e [docs/en/manifest.json](docs/en/manifest.json). A console serve inglês com `?lang=en`. Tema, idioma e busca ficam no Manager (`#/auth`).

![Portal de Documentação integrado ao Wally West](docs/img/portal-docs-visao-geral.png)

| Trilha | Guias Disponíveis em `docs/` |
| :--- | :--- |
| **1. Visão Geral** | [Introdução e Arquitetura](docs/01-visao-geral/introducao-e-arquitetura.md) · [Arquitetura BEAM/OTP 27 e Manifestos Kubernetes (`ARCHITECTURE.md`)](docs/ARCHITECTURE.md) |
| **2. Operação e Deploy** | [Docker Compose e Variáveis](docs/02-operacao-e-deploy/instalacao-docker-compose-e-variaveis.md) · [Topologias Operacionais, Kubernetes e Systemd](docs/02-operacao-e-deploy/topologias-oneall-sem-salus-runners-e-kubernetes.md) · [Frota de Runners Remotos e `runs_on`](docs/04-operacao-e-producao/frota-runners-remotos-e-runs-on.md) · [Armazenamento em Camadas e Consultor de Escala](docs/02-operacao-e-deploy/armazenamento-em-camadas-historico-e-escala.md) · [Backup, restore, upgrade e rotação](docs/02-operacao-e-deploy/backup-restore-upgrade-e-rotacao.md) · [Roadmap, limites e features](docs/02-operacao-e-deploy/roadmap-limites-e-features.md) |
| **3. Guia de Steps e DAG** | [01. Pipeline e Step Shell/OCI](docs/03-guia-de-steps-e-dag/01-criando-pipeline-e-step-shell.md) · [02. Checkout SCM](docs/03-guia-de-steps-e-dag/02-step-checkout-scm.md) · [03. Dependências e `if`](docs/03-guia-de-steps-e-dag/03-dependencias-condicoes-if-e-continue.md) · [04. Gate Manual](docs/03-guia-de-steps-e-dag/04-gate-aprovacao-manual.md) · [05. Artefatos `paths`](docs/03-guia-de-steps-e-dag/05-artefatos-entre-steps.md) · [06. Timeout PGID e Logs Forenses](docs/03-guia-de-steps-e-dag/06-timeout-cancelamento-retry-e-logs.md) · [07. `.wally.json`, Catálogos GitLab/GitHub e Webhooks](docs/03-guia-de-steps-e-dag/07-pipeline-as-code-catalogo-webhook.md) · [08. Templates `uses`](docs/03-guia-de-steps-e-dag/08-templates-de-step-uses.md) · [09. Upstream `on.pipeline`](docs/03-guia-de-steps-e-dag/09-disparo-por-pipeline-upstream.md) · [10. Services OCI](docs/03-guia-de-steps-e-dag/10-services-de-step.md) · [11. Retenção e S3](docs/03-guia-de-steps-e-dag/11-retencao-por-pipeline-e-s3.md) · [12. ACL por Pipeline](docs/03-guia-de-steps-e-dag/12-acl-por-pipeline.md) · [13. Marketplace e Step Actions Tipados](docs/03-guia-de-steps-e-dag/13-marketplace-e-step-actions.md) |
| **4. Integrações e Cofre** | [01. Cofre AES-256-GCM e Notificações](docs/04-integracoes-e-cofre/01-visao-geral-cofre-aes-256-gcm.md) · [02. GitLab](docs/04-integracoes-e-cofre/02-conector-gitlab.md) · [03. GitHub](docs/04-integracoes-e-cofre/03-conector-github.md) · [04. Azure DevOps](docs/04-integracoes-e-cofre/04-conector-azure-devops.md) · [05. Bitbucket](docs/04-integracoes-e-cofre/05-conector-bitbucket.md) · [06. Segredos de Step](docs/04-integracoes-e-cofre/06-segredos-de-step.md) · [07. Acoplamento Salus IAM PQC](docs/04-integracoes-e-cofre/07-acoplamento-salus-iam-pqc.md) · [08. Servidor MCP e Control Plane para LLMs](docs/04-integracoes-e-cofre/08-servidor-mcp-controle-llms.md) · [09. SDK de Plugins em Camadas](docs/04-integracoes-e-cofre/09-sdk-plugins-acoplamento-codigo.md) |
| **5. Referência de API e Segurança** | [Contrato HTTP `/api/v1`, OpenAPI 3.1, Métricas e Segurança](docs/05-referencia-api-e-seguranca/contrato-http-api-v1-e-telemetria.md) |

## Estrutura do Projeto

```text
.
├── bin/
│   └── wally                    # CLI oficial (status, lint, apply, run, logs, plugins/actions, plugin-packages, marketplace, mcp, backup)
├── c_src/
│   └── wally_step_helper.c      # Helper C11 (04750, CapBnd=0xe1) para drop wally -> wally-step e NoNewPrivs
├── config/                      # Defaults de compilação e validação fail-closed em runtime.exs
├── deploy/
│   ├── prometheus-alerts.yml    # Regras SRE Prometheus/Alertmanager (DETS, frota, falhas, Plugin SDK, Consultor de Escala)
│   └── systemd/wally-west.service # Unidade systemd endurecida para bare-metal/LXC (User=wally, UMask=0077)
├── docs/
│   ├── ARCHITECTURE.md          # Arquitetura BEAM/OTP 27, topologias WALLY_ROLE, Armazenamento em Camadas e Kubernetes
│   ├── manifest.json            # Índice estruturado v0.9.0 das 5 trilhas e 30 guias do portal #/docs
│   ├── en/                      # Guias em inglês e docs/en/manifest.json
│   ├── img/                     # Capturas reais .png/.webp servidas sob /docs/img/:file
│   ├── adr/ADR-001-stack-elixir-otp.md
│   └── 01..05-*/                # 30 guias operacionais e de referência
├── frontend/                    # Console Flash Elixir zero-build (ES modules, CSS WCAG AA/AAA, fontes WOFF2 locais)
├── k8s/                         # Manifestos Kubernetes aplicáveis (00-namespace..05-runner-hpa, PodSecurity: restricted)
├── lib/
│   ├── wally_west.ex            # Fachada pública do domínio (/health, /ready, lint, Plugin SDK, Step Actions, MCP, Marketplace, backup)
│   └── wally_west/              # Supervisores OTP, PluginHost, Plugins, Mcp, Marketplace, Auth.Provider, Dispatcher, ScmPoller, Router
├── priv/
│   ├── bundled-plugins/         # 3 pacotes .tgz nativos CI/CD Camada 1 (artifact-inspector, dora-delivery, finops-estimator; desabilitados no Dia 0)
│   └── schemas/                 # Contrato Draft 2020-12 wally-plugin.v1.schema.json
├── test/                        # Suíte ExUnit completa (390+ testes cobrindo DAG, DETS, PGID, OCI, GitOps, Plugin SDK, MCP, IAM, SoD)
├── Dockerfile                   # Build multi-stage (Elixir 1.18.4 / OTP 27.3.4 / Alpine 3.21 não-root + toolchain CI)
├── docker-compose.yml           # Perfis standalone, oci-dind, dedicated-fleet e scale-pool com cap_drop: ALL
├── README.md                    # Documentação principal em inglês
├── README.pt-BR.md              # Documentação completa em português
├── CONTRIBUTING.md              # Guia de contribuição, invariantes CSP/C11 e suíte de verificação
├── SECURITY.md                  # Política de divulgação responsável e resumo de defesas
└── LICENSE                      # Apache License 2.0
```

## Desenvolvimento Local e Roadmap

Execute a suíte completa de verificação local antes de abrir um Pull Request:

```bash
bash -n bin/wally
bash -n scripts/deploy_production.sh
mix deps.get
mix format --check-formatted
MIX_ENV=test mix compile --warnings-as-errors
MIX_ENV=test mix test
mix sobelow --config
mix hex.audit
gcc -std=c11 -O2 -Wall -Wextra -Werror c_src/wally_step_helper.c -o /tmp/wally-step-helper
for f in frontend/app.js frontend/ui/*.js frontend/sdk/*.js; do node --check "$f"; done
```

| Capacidade | Estado | Versão |
| :--- | :---: | :--- |
| Motor DAG com encerramento determinístico `PGID`, `ETS`/`DETS` (`0600`), cofre `AES-256-GCM` e helper C11 `wally-step` | ✅ Implementado | `v0.1.0` |
| Console `Flash Elixir`, portal `#/docs`, modo Headless (`WALLY_SERVE_UI=false`), OpenAPI `3.1.0`, steps OCI e `/metrics` | ✅ Implementado | `v0.2.0` |
| `.wally.json` GitOps, templates `uses`, `on.pipeline`, sidecars `services`, proxy `:443`/SNI, gates SoD, ACL, S3 e `audit.jsonl` | ✅ Implementado | `v0.3.0` |
| IAM Plugável (`LocalBearer`, `OIDC / JWKS`, `Salus PQC`), Console Ativável, Frota `WALLY_ROLE` + `runs_on` e Tiered Storage GZIP | ✅ Implementado | `v0.4.0` |
| Sessão unificada `/bin/sh -e` (`exec` e `oci`), CLI `bin/wally`, JSONC cru, validação estrita `UNKNOWN_*_FIELD`, `/schema/wally.schema.json` e mapas `env` | ✅ Implementado | `v0.5.0` |
| GitOps Multi-Forge (`GitLab` + `GitHub`), auto-sync outbound `ScmPoller` (`ETag`/`304` LAN/NAT), `POST /pipelines/:id/sync`, monorepos `file_path` + `on.paths` e webhooks auto-roteados | ✅ Implementado | `v0.5.0` |
| Boot `DETS` fail-closed + `GET /ready`, `/health` zero-DNS, hot-backup `.tgz` das 3 tabelas `DETS` (`/api/v1/system/backup`) e rotação `WALLY_MASTER_KEY_PREVIOUS` | ✅ Implementado | `v0.5.0` |
| Perfil Compose `oci-dind`, `k8s/*.yaml` (`PodSecurity: restricted`), `systemd`, alertas Prometheus e Studio Progressive Disclosure (`?v=craft48`) | ✅ Implementado | `v0.5.0` |
| Step Plugins Tipados (`WALLY_INPUT_*` sem interpolação shell, 6 plugins built-in, `POST /api/v1/plugins` e CLI `wally plugins`) | ✅ Implementado | `v0.6.0` |
| Servidor MCP Nativo (`POST /api/v1/mcp` Streamable HTTP `2025-03-26` + `wally mcp` `stdio` com 8 tools, 4 resources `wally://*` e 3 prompts sob IAM/ACL) | ✅ Implementado | `v0.6.0` |
| Marketplace Offline-First de Pipelines (`EKS`, `AKS`, `Node.js`, `Rust`, `Go` e `SecOps CVE & SBOM Gate` em 1 clique no Studio `Modelos & Actions`, REST e CLI) | ✅ Implementado | `v0.6.0` |
| Control Plane MCP Governado de 14 Tools (`#/mcp`, `GET/PUT /api/v1/mcp/config`, 3 anéis `WALLY_MCP_MODE`, 4 resources `wally://*` e tools operacionais com Segregação de Funções) | ✅ Implementado | `v0.7.0` |
| SDK de Plugins em Camadas (`WallyWest.PluginHost`, Camada 1 `sandbox="allow-scripts"` + `MessageChannel`, gateway Camada 2 `/api/v1/x/<id>/*` com STS Ed25519 + JWKS, `wally_plg_` + OBO, exemplo `cost-explorer` 4/4 pontos e hardening RBAC fail-closed) | ✅ Implementado | `v0.8.0` |
| Unificação CI/CD-First do Plugin SDK v1 (aposentadoria da Camada 0, 100% desabilitado no Dia 0 com `pin_to_menu: false`, 3 plugins nativos Camada 1 zero-daemon `.tgz`, `runs:artifacts:read` + OBO), TLS estrito `:verify_peer` + suítes S2S PQC, `webhook_secret` cifrado em repouso `AES-256-GCM`, `30+30` guias bilíngues e pipeline automatizada GHCR OCI & artefatos de release | ✅ Implementado | `v0.9.0` |
| Distribuição OCI de Pacotes de Plugins, Assinatura Ed25519 de Pacotes e Permissão `plugin:storage` | 🚧 Pendente | `v1.0.0+` |
| Federação de Catálogos Remotos do Marketplace (`wally-marketplace.json` Git `Contents: Read-only` + blueprints Terraform/OpenTofu, Helm e Database Migration Gate) | 🚧 Pendente | `v1.0.0+` |
| MCP Streaming SSE, Simulação Dry-Run de DAG & Sugestão Automática de Correção em PRs | 🚧 Pendente | `v1.0.0+` |
| Imagens OCI multi-arquitetura (`linux/arm64` + `linux/amd64`) no GHCR e attestations assinadas SLSA | 🚧 Pendente | `v1.0.0+` |
| Backend externo opcional de fila Redis (`WALLY_QUEUE`, `WALLY_REDIS_URL`) | 🚧 Pendente | `v1.0.0+` |
| Matrix builds declarativos e alta disponibilidade ativa-ativa multi-controlador | 🚧 Pendente | `v1.0.0+` |

## Como Contribuir e Segurança

Contribuições da comunidade são bem-vindas. Leia [CONTRIBUTING.md](CONTRIBUTING.md) sobre requisitos de ambiente e invariantes de CSP/C11. Vulnerabilidades de segurança devem ser reportadas de forma privada seguindo [SECURITY.md](SECURITY.md).

## Licença

Distribuído sob a licença **Apache License, Version 2.0** (`Apache-2.0`). Consulte [LICENSE](LICENSE) para o texto integral e [CHANGELOG.md](CHANGELOG.md) para o histórico de versões.
