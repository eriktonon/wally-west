---
title: "Topologias de Operação: OneAll, Sem o Salus, Runners Dedicados e Kubernetes"
slug: "topologias-oneall-sem-salus-runners-e-kubernetes"
sidebar_position: 2
category: "operacao-e-deploy"
order: 2
version: "0.9.0"
---

# Topologias de Operação: OneAll, Sem o Salus, Runners Dedicados e Kubernetes

A mesma imagem OCI do Wally West (`v0.9.0`) atende desde um servidor único de desenvolvimento até frotas distribuídas com separação física entre plano de controle e nós de compilação. Nenhuma recompilação ou banco externo é exigido ao migrar de um perfil para outro: basta ajustar variáveis de ambiente e perfis de execução.

Este guia traz receitas completas para copiar e colar a partir de um diretório limpo do repositório.

## Matriz de Escolha de Topologia

| Topologia | Papel e Variáveis | Onde Roda | Quando Adotar |
| :--- | :--- | :--- | :--- |
| `OneAll` (Nó Único / `oci-dind`) | `WALLY_ROLE=all` (+ `--profile oci-dind` opcional) | Executor `"local"` (`exec` ou `oci` isolado, `< 70 ms`) | Host dedicado, times enxutos ou homologação rápida. |
| `Sem o Salus` (`Zero-Salus`) | `WALLY_SALUS_ISSUER_URL=""` | `OneAll` ou frota remota | LAN privada aberta, Bearer `WALLY_ADMIN_TOKEN` ou OIDC corporativo. |
| Larga Escala (Runners) | `controller` + workers `runner` | Só nos workers filtrados por `runs_on` (`slots=0` local) | Builds pesados, isolamento de rede ou afinidade (`node-a`, `node-b`, GPU). |
| Kubernetes (`k8s/*.yaml`) | `StatefulSet` `1x` + `Deployment` `HPA` (`PodSecurity: restricted`) | Pods stateless por pool (`WALLY_RUNNER_TAGS`) | Clusters com auto-scale horizontal e S3/MinIO para artefatos. |
| Bare-Metal / LXC (`systemd`) | `deploy/systemd/wally-west.service` | Release BEAM sob `User=wally` + Podman rootless | VMs Linux dedicadas ou LXC sem camada extra de Docker Compose. |

```mermaid
flowchart LR
    subgraph Single["Modo OneAll (WALLY_ROLE=all)"]
        One["Controlador + Cofre DETS + Executor local (:8390)"]
    end

    subgraph Scale["Modo Larga Escala / Kubernetes"]
        Ctrl["Controlador Puro (WALLY_ROLE=controller | slots=0 | :8390)"]
        WA["worker-node-a (WALLY_ROLE=runner | tags: linux,dedicated,node-a)"]
        WB["worker-node-b (WALLY_ROLE=runner | tags: linux,dedicated,node-b)"]
        Pool["wally-worker-pool xN (WALLY_ROLE=runner | tags: linux,pool)"]
        WA -->|"HTTP Pull: claim + lease_epoch"| Ctrl
        WB -->|"HTTP Pull: claim + lease_epoch"| Ctrl
        Pool -->|"HTTP Pull: enroll + claim"| Ctrl
    end
```

## Receita 1: Modo `OneAll` (`WALLY_ROLE=all`, Nó Único Autônomo)

No modo `OneAll`, um único processo BEAM sobe a API HTTP (`:8390`), a console web, o cofre `AES-256-GCM`, as tabelas `ETS`/`DETS` e o runner embutido `"local"`.

Prepare o arquivo `.env` a partir do modelo oficial e suba o container:

```bash
cp .env.example .env
MASTER_KEY="$(openssl rand -hex 32)"
ADMIN_TOKEN="$(openssl rand -hex 32)"

awk -v mk="$MASTER_KEY" -v at="$ADMIN_TOKEN" '
  /^WALLY_ROLE=/ { print "WALLY_ROLE=all"; next }
  /^WALLY_MASTER_KEY=/ { print "WALLY_MASTER_KEY=" mk; next }
  /^WALLY_ADMIN_TOKEN=/ { print "WALLY_ADMIN_TOKEN=" at; next }
  { print }
' .env > .env.tmp && mv .env.tmp .env
chmod 600 .env

docker compose up -d --build
# Ou, para habilitar steps com "image": "alpine:3.21" dentro do Compose via sidecar isolado:
# WALLY_DOCKER_HOST=tcp://wally-dind:2376 WALLY_DOCKER_TLS_VERIFY=1 docker compose --profile oci-dind up -d --build
```

Confirme no `/health`, no `/ready` e na listagem de frota que o papel ativo é `"all"` com `dets_ok: true`, `runners_online: 1` e executor `"local"` (`kind: "embedded"`):

```bash
ADMIN_TOKEN="$(grep '^WALLY_ADMIN_TOKEN=' .env | cut -d= -f2-)"

curl -fsS http://127.0.0.1:8390/health | jq '{status, version, role, dets_ok, scheduler_slots, runners_online, ui_mode}'
curl -fsS http://127.0.0.1:8390/ready | jq '{status, dets_ok, processes_ok}'

curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/runners | jq '.data[] | {id, kind, status, state, tags, slots}'
```

Saída esperada do `/health`:

```json
{
  "status": "ok",
  "version": "0.9.0",
  "role": "all",
  "scheduler_slots": 8,
  "runners_online": 1,
  "ui_mode": "standalone"
}
```

Agora cadastre uma pipeline real de duas etapas encadeadas, dispare uma execução manual e verifique a conclusão com `status: "succeeded"`:

```bash
PIPELINE_ID="$(curl -fsS -X POST http://127.0.0.1:8390/api/v1/pipelines \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "automacao-oneall-smoke",
    "steps": [
      {
        "key": "coletar-ambiente",
        "name": "Coletar Inventário POSIX",
        "timeout_seconds": 60,
        "commands": [
          "echo \"usuario=$(id -un) host=$(hostname)\" > relatorio.txt",
          "cat relatorio.txt"
        ],
        "paths": ["relatorio.txt"]
      },
      {
        "key": "validar-relatorio",
        "name": "Validar Artefato Propagado",
        "needs": ["coletar-ambiente"],
        "timeout_seconds": 60,
        "commands": [
          "test -s \"$WALLY_ARTIFACTS/coletar-ambiente/relatorio.txt\"",
          "grep -F \"usuario=wally-step\" \"$WALLY_ARTIFACTS/coletar-ambiente/relatorio.txt\""
        ]
      }
    ]
  }' | jq -r '.id')"

TRIGGER_ID="$(curl -fsS -X POST "http://127.0.0.1:8390/api/v1/pipelines/${PIPELINE_ID}/triggers" \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"kind": "manual"}' | jq -r '.id')"

sleep 2
curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/runs/${TRIGGER_ID}" | jq '{id, status}'
```

## Receita 2: Operando `Sem o Salus` (`Zero-Salus` em 3 Cenários)

O Wally West não depende do Salus IAM para funcionar. O módulo `WallyWest.Auth.Provider` permite operar sem Salus em três perfis graduais de controle de acesso.

> [!NOTE]
> Quando quiser ativar federação pós-quântica nativa (`ML-DSA-65`, sessões humanas Phantom `wally_salus_sid`, diretório `/api/v1/auth/users` e Segregação de Funções com identidades distintas), siga o guia dedicado [Acoplando o Salus IAM Auth Pós-Quântico Passo a Passo](#/docs/acoplamento-salus-iam-pqc).

### Cenário 2A: Laboratório Local em LAN ou Loopback sem Token

Em bancadas locais de desenvolvimento em rede privada isolada, deixe `WALLY_ADMIN_TOKEN` e `WALLY_SALUS_ISSUER_URL` vazios no `.env`:

```bash
cp .env.example .env
MASTER_KEY="$(openssl rand -hex 32)"

awk -v mk="$MASTER_KEY" '
  /^WALLY_MASTER_KEY=/ { print "WALLY_MASTER_KEY=" mk; next }
  /^WALLY_ADMIN_TOKEN=/ { print "WALLY_ADMIN_TOKEN="; next }
  /^WALLY_SALUS_ISSUER_URL=/ { print "WALLY_SALUS_ISSUER_URL="; next }
  { print }
' .env > .env.tmp && mv .env.tmp .env

docker compose up -d
```

Nesse perfil, o adaptador `Providers.LocalBearer` aceita conexões diretas originadas de loopback (`127.0.0.1`, `::1`) ou faixas privadas RFC1918 (bloqueando origens roteáveis públicas e rejeitando com `401 UNAUTHORIZED` qualquer hop público ou malformado em `X-Forwarded-For` / `X-Real-IP`), e a console `http://127.0.0.1:8390` abre diretamente no painel operacional sem exibir tela de login.

> [!CAUTION]
> Nunca deixe `WALLY_ADMIN_TOKEN` vazio atrás de um reverse proxy acessível externamente, pois o proxy encaminha tráfego ao container a partir de um IP interno ou loopback.

### Cenário 2B: Produção Enxuta com Bearer Estático Local (`WALLY_ADMIN_TOKEN`)

Quando você preenche `WALLY_ADMIN_TOKEN` e mantém `WALLY_SALUS_ISSUER_URL` vazio (como na Receita 1), toda chamada à API exige `Authorization: Bearer <token>` comparada em tempo constante via SHA-256.

Para entrar pela console web no navegador sem Salus:

1. Acesse `http://127.0.0.1:8390` no navegador. A aplicação consulta `GET /api/v1/auth/session`, detecta `auth_mode: "bearer_token"` com `iam_provider: "none"` e renderiza automaticamente o Login Gate de Token Bearer Local (sem tentar contatar servidores externos e sem erro `503 SALUS_NOT_CONFIGURED`).
2. Cole o valor de `WALLY_ADMIN_TOKEN` no campo de credencial Bearer e confirme para desbloquear todas as estações da interface.

![Login Gate de Token Bearer Local operando Sem o Salus](/docs/img/login-gate-bearer-sem-salus.png "Tela de Login Gate polimórfica para Token Local / LAN sem Salus IAM e sem erro 503")

Para operar via terminal ou automação CI/CD, envie o mesmo cabeçalho HTTP:

```bash
ADMIN_TOKEN="$(grep '^WALLY_ADMIN_TOKEN=' .env | cut -d= -f2-)"

curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/auth/status | jq '{auth_mode, iam_provider, iam_source, admin_token_configured}'
```

### Cenário 2C: OIDC / JWKS Corporativo sem Salus e Desplugamento Dinâmico

Se a sua empresa utiliza Keycloak, Microsoft Entra ID, Okta ou Dex, plugue o provedor `oidc` diretamente no cofre `AES-256-GCM` sem reiniciar o container. O adaptador `Providers.GenericOidc` valida assinaturas `EdDSA` (`Ed25519`) e `RS256` (`RSA >= 2048 bits`) via `/.well-known/openid-configuration` e extrai papéis RBAC da claim configurada em `roles_claim`:

```bash
## 1. Testar Discovery e chaves JWKS do provedor OIDC antes de gravar
curl -fsS -X POST http://127.0.0.1:8390/api/v1/integrations/iam/test \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "provider": "oidc",
    "issuer_url": "https://idp.exemplo.interno/realms/engenharia",
    "audience": "wally-west-api",
    "roles_claim": "realm_access.roles"
  }' | jq '{ok, overall_status, jwks_url}'

## 2. Ativar o provedor OIDC no cofre (com pre-flight obrigatório antes de required=true)
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/iam \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "provider": "oidc",
    "enabled": true,
    "required": true,
    "display_name": "Keycloak Engenharia",
    "issuer_url": "https://idp.exemplo.interno/realms/engenharia",
    "audience": "wally-west-api",
    "roles_claim": "realm_access.roles"
  }' | jq '{provider, source, required}'
```

Caso precise desligar imediatamente qualquer provedor externo em runtime (inclusive neutralizando variáveis `WALLY_SALUS_*` residuais do ambiente) e voltar ao modo `Token Local / LAN`, grave `provider: "none"` no cofre usando o token break-glass `WALLY_ADMIN_TOKEN`:

```bash
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/iam \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"provider": "none"}' | jq '{provider, source, configured}'
```

## Receita 3: Larga Escala com Controlador Dedicado, Dois Workers Dedicados e Delegação `runs_on`

Nesta topologia, o nó principal roda com `WALLY_ROLE=controller` (`scheduler_slots: 0`, zero execução de código de usuário no plano de controle) e delega todo o processamento aos workers `worker-node-a` (`tags: ["linux", "dedicated", "node-a"]`), `worker-node-b` (`tags: ["linux", "dedicated", "node-b"]`) e, opcionalmente, a réplicas elásticas do perfil `scale-pool`.

### Passo 1: Configurar Controlador Puro e Bootstrap Token da Frota

Gere o `.env` definindo `WALLY_ROLE=controller` e `WALLY_RUNNER_BOOTSTRAP_TOKEN` (usado pelos workers do Compose ou Pods Kubernetes para auto-enrollment em `POST /api/v1/runners/enroll` sem compartilhar `WALLY_MASTER_KEY`):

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
```

### Passo 2: Subir `worker-node-a`, `worker-node-b` e Pool Elástico

Inicie o controlador junto dos dois workers dedicados definidos no `docker-compose.yml` oficial:

```bash
docker compose --profile dedicated-fleet up -d --build
```

Se quiser adicionar também duas réplicas descartáveis de pool compartilhado (`tags: ["linux", "pool"]`), combine o perfil `scale-pool`:

```bash
docker compose --profile dedicated-fleet --profile scale-pool up -d --build --scale wally-worker-pool=2
```

Verifique em `GET /health` e `GET /api/v1/runners` que o controlador possui `scheduler_slots: 0` (nenhum runner `"local"` embutido) e que `worker-node-a` e `worker-node-b` estão `online`:

```bash
ADMIN_TOKEN="$(grep '^WALLY_ADMIN_TOKEN=' .env | cut -d= -f2-)"

curl -fsS http://127.0.0.1:8390/health | jq '{role, scheduler_slots, runners_online, fleet_slots}'

curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/runners | jq '.data[] | {id, name, kind, status, ephemeral, tags, slots}'
```

![Frota de Runners dedicados e pool online na estação Fila](/docs/img/frota-runners-dedicados-e-fila.png "Estação #/queue exibindo worker-node-a, worker-node-b e duas réplicas de pool com 12 slots ativos")

### Alternativa: Registro Estático Pinado (`ephemeral: false`) para VMs Separadas

Quando `worker-node-a` e `worker-node-b` residem em servidores bare-metal ou VMs fixas fora do mesmo Compose e você deseja identidade permanente no painel (que permanece visível como `offline` em caso de queda do host, em vez de expirar como réplica efêmera), emita tokens individuais `wally_rnr_*` via `POST /api/v1/runners`:

```bash
WORKER_A_TOKEN="$(curl -fsS -X POST http://127.0.0.1:8390/api/v1/runners \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "worker-node-a",
    "tags": ["linux", "dedicated", "node-a"],
    "slots": 4,
    "ephemeral": false
  }' | jq -r '.token')"

WORKER_B_TOKEN="$(curl -fsS -X POST http://127.0.0.1:8390/api/v1/runners \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "worker-node-b",
    "tags": ["linux", "dedicated", "node-b"],
    "slots": 4,
    "ephemeral": false
  }' | jq -r '.token')"
```

Nos hosts remotos (ou preenchendo `WALLY_WORKER_A_TOKEN` e `WALLY_WORKER_B_TOKEN` no `.env`), basta iniciar cada agente passando `WALLY_ROLE=runner`, `WALLY_CONTROLLER_URL=https://wally.exemplo.interno` e o respectivo `WALLY_RUNNER_TOKEN`. O controlador grava em `wally-runners.dets` apenas o hash SHA-256 de cada token.

### Passo 3: Pipeline Real de Delegação Cruzada entre `node-a` e `node-b`

Vamos provar o roteamento por afinidade `runs_on` e o transporte verificado de `$WALLY_ARTIFACTS` entre máquinas distintas. Na pipeline `delegacao-node-a-para-node-b`, o primeiro step exige `["dedicated", "node-a"]`, gera `pacote.txt` com o `hostname` do executor e exporta o arquivo em `paths`; o segundo step (`needs: ["build-node-a"]`) exige `["dedicated", "node-b"]`, baixa o artefato via stream SHA-256 e confirma que rodou em `worker-node-b`:

![Configuração de runs_on no Studio de Pipelines](/docs/img/studio-delegacao-node-runs-on.png "Inspector do Step #1 no Studio exibindo Roteamento de Runner runs_on para dedicated, node-a com 1 runner compatível online")

```mermaid
sequenceDiagram
    participant NA as "worker-node-a (dedicated,node-a)"
    participant Ctrl as "wally-west (WALLY_ROLE=controller)"
    participant NB as "worker-node-b (dedicated,node-b)"

    NA->>Ctrl: POST /api/v1/runners/claim (tags: linux,dedicated,node-a)
    Ctrl-->>NA: 200 JobExecutionBundle (step=build-node-a, lease_epoch=1)
    NA->>Ctrl: PUT /api/v1/runners/leases/:id/artifacts/pacote.txt (x-wally-sha256)
    NA->>Ctrl: POST /api/v1/runners/leases/:id/finish (status=succeeded)
    NB->>Ctrl: POST /api/v1/runners/claim (tags: linux,dedicated,node-b)
    Ctrl-->>NB: 200 JobExecutionBundle (step=verify-node-b, upstream_artifacts)
    NB->>Ctrl: GET /api/v1/runners/leases/:id/upstream-artifacts/build-node-a/pacote.txt
    NB->>Ctrl: POST /api/v1/runners/leases/:id/finish (status=succeeded)
```

Execute os comandos abaixo para criar, disparar e inspecionar os logs dos dois estágios:

```bash
DELEG_PIPE_ID="$(curl -fsS -X POST http://127.0.0.1:8390/api/v1/pipelines \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "delegacao-node-a-para-node-b",
    "steps": [
      {
        "key": "build-node-a",
        "name": "Gerar Artefato no Node A",
        "runs_on": ["dedicated", "node-a"],
        "retry": {"max": 2, "on": ["exit_code", "timeout"]},
        "timeout_seconds": 120,
        "commands": [
          "echo \"produzido_em=$(hostname)\" > pacote.txt",
          "cat pacote.txt"
        ],
        "paths": ["pacote.txt"]
      },
      {
        "key": "verify-node-b",
        "name": "Consumir Artefato no Node B",
        "needs": ["build-node-a"],
        "runs_on": ["dedicated", "node-b"],
        "retry": {"max": 2, "on": ["exit_code", "timeout"]},
        "timeout_seconds": 120,
        "commands": [
          "echo \"verificado_em=$(hostname)\"",
          "cat \"$WALLY_ARTIFACTS/build-node-a/pacote.txt\"",
          "grep -F \"produzido_em=worker-node-a\" \"$WALLY_ARTIFACTS/build-node-a/pacote.txt\"",
          "test \"$(hostname)\" = \"worker-node-b\""
        ]
      }
    ]
  }' | jq -r '.id')"

DELEG_RUN_ID="$(curl -fsS -X POST "http://127.0.0.1:8390/api/v1/pipelines/${DELEG_PIPE_ID}/triggers" \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"kind": "manual"}' | jq -r '.id')"

sleep 3
curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/jobs | \
  jq --arg t "$DELEG_RUN_ID" '.data[] | select(.trigger_id == $t) | {step_key, status, runner_id, log}'
```

O log do primeiro job registrará `produzido_em=worker-node-a`, enquanto o segundo job mostrará `verificado_em=worker-node-b` com `"status": "succeeded"`.

![Execução multi-worker concluída com artefato e log forense](/docs/img/execucoes-delegacao-multi-worker.png "Estação #/jobs comprovando delegação cruzada entre worker-node-a e worker-node-b com artefato propagado e log forense")

### Passo 4: Drenagem Limpa (`draining`) e Failover (`RUNNER_LEASE_EXPIRED`)

Antes de reiniciar ou atualizar `worker-node-a`, coloque-o em modo `draining`. Ele deixa de receber novos claims imediatamente, conclui os leases que já estiverem em andamento e permanece protegido contra exclusão acidental (`409 RUNNER_BUSY`) enquanto `busy_slots > 0`:

```bash
NODE_A_ID="$(curl -fsS -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/runners | \
  jq -r '.data[] | select(.name == "worker-node-a") | .id' | head -n 1)"

curl -fsS -X PATCH "http://127.0.0.1:8390/api/v1/runners/${NODE_A_ID}" \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"state": "draining"}' | jq '{id, name, status, state, busy_slots}'
```

Se um worker sofrer queda abrupta de energia ou rede durante um job sem enviar `/finish`, o controlador expira o lease após a janela TTL de `30 s`, grava `RUNNER_LEASE_EXPIRED` e aciona automaticamente a política `retry` declarada no step. O novo despacho incrementa `lease_epoch` e entrega a tentativa a outra réplica saudável compatível com `runs_on`; caso o nó antigo volte à rede depois disso, qualquer tentativa de escrita tardia recebe `409 STALE_LEASE` e o agente mata imediatamente o `PGID` local órfão.

## Receita 4: Deploy Kubernetes Aplicável (`k8s/*.yaml`, `PodSecurity: restricted`)

Os manifestos versionados em `k8s/00..05-*.yaml` implantam o Wally West no namespace `wally-system` em conformidade integral com **`PodSecurity: restricted`** (`runAsNonRoot: true`, `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, `capabilities.drop: ["ALL"]`, `seccompProfile: RuntimeDefault`):

| Manifesto | Recurso e Papel | Armazenamento e Segredos | Isolamento e Probes |
| :--- | :--- | :--- | :--- |
| `k8s/00-namespace.yaml` e `k8s/01-secrets.example.yaml` | Namespace `wally-system` (`enforce: restricted`) + Secrets separados | `wally-controller-secrets` (só no controlador) e `wally-runner-bootstrap` (só nos runners) | Segregação criptográfica: workers nunca recebem `WALLY_MASTER_KEY` nem `WALLY_ADMIN_TOKEN`. |
| `k8s/02-controller-statefulset.yaml` e `k8s/03-service.yaml` | `StatefulSet` `wally-controller` (`replicas: 1`) + `Service` `ClusterIP :8390` | PVC `ReadWriteOnce` (`20Gi`) em `/app/tmp` (`fsGroup: 1000`) + `WALLY_TIERED_STORAGE_ENABLED=true` | `uid 1000`, `readOnlyRootFilesystem: true`, `livenessProbe` em `GET /health` e `readinessProbe` fail-closed em `GET /ready`. |
| `k8s/04-runner-deployment.yaml` e `k8s/05-runner-hpa.yaml` | `Deployment` `wally-runner` + `HorizontalPodAutoscaler` (`2..10` réplicas) | `emptyDir` em `/var/run/wally-work`, `/app/tmp` e `/tmp` | `WALLY_STEP_USER=""`, `WALLY_OCI_RUNTIME=none`, `terminationGracePeriodSeconds: 3660` e probes `test -f /tmp/wally-ertstmp/runner.ready`. |

Para aplicar no cluster (após publicar ou espelhar a imagem `0.9.0` no registry acessível aos nós):

```bash
kubectl apply -f k8s/00-namespace.yaml

cp k8s/01-secrets.example.yaml /tmp/01-secrets.yaml
MASTER_KEY="$(openssl rand -hex 32)"
ADMIN_TOKEN="$(openssl rand -hex 32)"
BOOTSTRAP_TOKEN="$(openssl rand -hex 32)"
sed -i \
  -e "s/REPLACE_WITH_OPENSSL_RAND_HEX_32_MIN_16_BYTES/${MASTER_KEY}/" \
  -e "s/REPLACE_WITH_OPENSSL_RAND_HEX_32/${ADMIN_TOKEN}/" \
  -e "s/REPLACE_WITH_SHARED_RUNNER_BOOTSTRAP_HEX_32/${BOOTSTRAP_TOKEN}/g" \
  /tmp/01-secrets.yaml
kubectl apply -f /tmp/01-secrets.yaml && rm -f /tmp/01-secrets.yaml

kubectl apply \
  -f k8s/02-controller-statefulset.yaml \
  -f k8s/03-service.yaml \
  -f k8s/04-runner-deployment.yaml \
  -f k8s/05-runner-hpa.yaml

kubectl -n wally-system rollout status statefulset/wally-controller
kubectl -n wally-system rollout status deployment/wally-runner
```

Mantenha sempre `replicas: 1` no `StatefulSet` `wally-controller` sobre volume `ReadWriteOnce` (invariante single-writer do `DETS`) e escale horizontalmente apenas os `Deployment`s de `wally-runner`.

## Receita 5: Host Linux / LXC com `systemd` Endurecido e Alertas SRE Prometheus

Para servidores bare-metal ou containers LXC que operam diretamente a release Mix (`/opt/wally-west/release`) sem Docker Compose, instale a unidade `deploy/systemd/wally-west.service`:

```bash
sudo groupadd -r -g 1000 wally && sudo useradd -r -u 1000 -g wally -d /var/lib/wally-west -s /usr/sbin/nologin wally
sudo groupadd -r -g 1001 wally-step && sudo useradd -r -u 1001 -g wally-step -d /nonexistent -s /bin/sh wally-step

sudo install -m 04750 -o root -g wally /opt/wally-west/wally-step-helper /usr/local/bin/wally-step-helper
sudo install -m 0755 -o root -g root bin/wally /usr/local/bin/wally
sudo install -d -m 0750 -o root -g wally /etc/wally-west
sudo install -m 0640 -o root -g wally .env /etc/wally-west/wally-west.env
sudo install -m 0644 deploy/systemd/wally-west.service /etc/systemd/system/wally-west.service

sudo systemctl daemon-reload
sudo systemctl enable --now wally-west.service
wally status
```

Para monitoramento de plantão no Prometheus / Alertmanager, valide e carregue as 6 regras versionadas em `deploy/prometheus-alerts.yml` (`WallyInstanceDown`, `WallyDetsDegraded`, `WallyDetsNear2GiBCeiling`, `WallyTieredStorageRecommended`, `WallyRunnerFleetOffline`, `WallyHighStepFailureRate`):

```bash
promtool check rules deploy/prometheus-alerts.yml
```
