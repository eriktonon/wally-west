---
title: "Frota de Runners Remotos, WALLY_ROLE e Roteamento runs_on"
slug: "frota-runners-remotos-e-runs-on"
sidebar_position: 3
category: "operacao-e-deploy"
order: 3
version: "1.2.2"
---

# Frota de Runners Remotos, WALLY_ROLE e Roteamento runs_on

O mesmo binário OTP do Wally West (`v1.2.2`) pode operar como nó único autônomo ou separar o plano de controle de uma frota horizontal de workers remotos. A comunicação entre workers e controlador usa exclusivamente conexões HTTP Pull iniciadas pelo runner, eliminando brokers externos e abertura de portas de entrada nos nós de execução.

## Topologia `WALLY_ROLE` (`all`, `controller` e `runner`)

A variável `WALLY_ROLE` define quais árvores de supervisão sobem no boot do processo BEAM:

| Papel (`WALLY_ROLE`) | Serviços Ativos no Processo | Uso Recomendado |
| :--- | :--- | :--- |
| `all` (padrão) | Controlador HTTP (`Bandit`), fila `ETS/DETS`, cofre `AES-256-GCM`, console opcional e runner local embutido (`kind: "embedded"`). | Servidor único de baixa latência ou controlador que também processa jobs locais leves. |
| `controller` | Apenas plano de controle HTTP, fila `ETS/DETS`, cofre, webhooks SCM, métricas e coordenação de leases (sem executar steps locais). | Nó central dedicado à API, governança IAM e despacho para frotas de workers isolados. |
| `runner` | Agente executor stateless (`WallyWest.Proc` + `WallyWest.Sandbox`), loop de heartbeat e long-poll HTTP contra `WALLY_CONTROLLER_URL`. | Máquinas de compilação pesada, hosts com Podman/Docker dedicado ou nós com GPU. |

```mermaid
flowchart LR
    Caller["Console Web, Portal ADP ou Webhook SCM"] -->|"HTTPS :8390 /api/v1/*"| Ctrl["Controlador (WALLY_ROLE=controller | wally.exemplo.interno)"]
    R1["Runner 01 (WALLY_ROLE=runner | runner-01.exemplo.interno | tags: linux,oci)"] -->|"HTTP Pull: heartbeat + claim + lease_epoch"| Ctrl
    R2["Runner GPU (WALLY_ROLE=runner | runner-02.exemplo.interno | tags: linux,gpu:cuda-12.4)"] -->|"HTTP Pull: heartbeat + claim + lease_epoch"| Ctrl
    Ctrl --> Store["Fila ETS/DETS + Cofre AES-256-GCM + Artefatos SHA-256"]
```

Variáveis utilizadas na configuração da topologia:

| Variável | Escopo | Padrão | Comportamento |
| :--- | :---: | :--- | :--- |
| `WALLY_ROLE` | Ambos | `all` | Seleciona a topologia do nó: `all`, `controller` ou `runner`. |
| `WALLY_CONTROLLER_URL` | `runner` | Obrigatória no runner | URL base do controlador (ex.: `https://wally.exemplo.interno`). |
| `WALLY_RUNNER_NAME` | `runner` | Hostname do nó | Nome lógico anunciado no registro ou auto-enrollment (ex.: `worker-node-a`). |
| `WALLY_RUNNER_TOKEN` | `runner` | Opcional se usar bootstrap | Credencial estática S2S `wally_rnr_*` emitida em `POST /api/v1/runners` (`ephemeral: false`). |
| `WALLY_RUNNER_BOOTSTRAP_TOKEN` | `all` / `controller` / `runner` | Vazio (desativado) | Token compartilhado (`>= 16` bytes) que habilita `POST /api/v1/runners/enroll` (`ephemeral: true`) para pools elásticos. |
| `WALLY_RUNNER_TAGS` | `all` / `runner` | `[]` | Lista separada por vírgulas de tags `runs_on` anunciadas pelo executor (ex.: `linux,dedicated,node-a`). |
| `WALLY_SCHEDULER_SLOTS` | `all` / `runner` | Núcleos online | Quantidade máxima de leases executados em paralelo naquele nó (`1..64`). |
| `WALLY_OCI_RUNTIME` | `all` / `runner` | `auto` | Runtime de containers no executor (`auto`, `none` ou caminho para `podman`/`docker`). |

![Painel Frota de Runners e slots ativos em tempo real](/docs/img/frota-runners-dedicados-e-fila.png "Estação #/queue exibindo frota dedicada worker-node-a, worker-node-b e pool elástico com 12 slots")

> [!IMPORTANT]
> Um nó em modo `WALLY_ROLE=runner` não armazena `WALLY_MASTER_KEY` nem mantém cópia de `wally-integrations.dets`. O controlador decifra em memória apenas os segredos autorizados para a pipeline e branch da run ativa, entregando-os dentro do `JobExecutionBundle` do lease reivindicado.

## Registro Estático vs. Auto-Enrollment Elástico da Frota

O gerenciamento da frota fica disponível na estação `#/queue` da console web (incluindo o modal **Conectar Novo Runner**) e nas rotas `/api/v1/runners*`. O Wally West suporta dois fluxos complementares de entrada de workers:

No **Registro Estático Pinado** (`ephemeral: false`), voltado a máquinas físicas ou VMs fixas, o administrador chama `POST /api/v1/runners` (ou usa o modal da console). O controlador gera um token `wally_rnr_*` de alta entropia, devolve o valor em claro uma única vez no `201 Created` e grava em `wally-runners.dets` apenas seu hash SHA-256 (`token_sha256_prefix`). Se o host cair, o runner permanece listado como `offline` para alerta visual até ser revogado explicitamente.

![Modal Conectar Novo Runner na console Flash Elixir](/docs/img/frota-modal-conectar-runner.png "Modal Conectar Novo Runner na estação #/queue para emissão única de token wally_rnr_*")

Já no **Auto-Enrollment Elástico** (`ephemeral: true`), ideal para `docker compose --scale` e `Deployment` + `HPA` no Kubernetes, todas as réplicas compartilham apenas `WALLY_RUNNER_BOOTSTRAP_TOKEN`. Na subida, cada réplica chama `POST /api/v1/runners/enroll` autenticada pelo bootstrap token e recebe em memória um `runner_id` e um `wally_rnr_*` próprios (evitando colisão de slots entre réplicas). Ao receber `SIGTERM`, o agente drena o trabalho em curso e chama `POST /api/v1/runners/deregister`; caso o pod desapareça sem sinal, o controlador poda automaticamente registros `ephemeral: true` ociosos após expirar o TTL offline.

Com o `docker-compose.yml` oficial, você pode subir de imediato o controlador junto dos perfis `dedicated-fleet` (`worker-node-a` e `worker-node-b`) e `scale-pool`:

```bash
## Subir controlador + workers dedicados (node-a e node-b) + 2 réplicas elásticas de pool
WALLY_ROLE=controller \
WALLY_RUNNER_BOOTSTRAP_TOKEN="$(openssl rand -hex 32)" \
docker compose --profile dedicated-fleet --profile scale-pool up -d --build --scale wally-worker-pool=2
```

Para servidores remotos com registro estático pinado (`v1.2.1+`), o modal **Runner Registrado** em `#/queue` (e `POST /api/v1/runners`) entrega os comandos prontos em `install_commands` divididos em quatro abas (**Linux (Auto-Install)**, **Docker**, **Podman** e **Binário Local**):

```bash
## 1. Registrar um runner remoto no controlador (devolve token + connect_command + install_commands uma única vez)
curl -fsS -X POST https://wally.exemplo.interno/api/v1/runners \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "runner-01.exemplo.interno",
    "tags": ["linux", "oci", "x86_64"],
    "slots": 8
  }'

## 2A. Auto-instalação nativa Linux em 1 comando (funciona como root sem sudo ou auto-eleva via sudo env):
##     - verifica SHA-256 contra /runners/dist/manifest.txt (ou SHA256SUMS das GitHub Releases)
##     - grava /etc/wally-west/runner.env (0600 root:root) e COOKIE inédito (0400, RELEASE_DISTRIBUTION=none)
##     - executa o motor BEAM como usuário não-root 'wally' e isola os steps em 'wally-step' (helper 04750)
curl -fsSL 'https://wally.exemplo.interno/install-runner.sh' \
  | env WALLY_ROLE=runner WALLY_CONTROLLER_URL='https://wally.exemplo.interno' \
    WALLY_RUNNER_TOKEN='wally_rnr_substitua_pelo_token_emitido' \
    bash -s -- --name 'runner-01.exemplo.interno' --tags 'linux,oci,x86_64' --slots 8

## 2B. Ou subir containerizado via /etc/wally-west/runner.env (0600, sem expor o token em ps aux)
SUDO=""; [ "$(id -u)" -eq 0 ] || SUDO="sudo"
$SUDO install -d -m 0700 /etc/wally-west && $SUDO install -m 0600 /dev/null /etc/wally-west/runner.env
$SUDO tee /etc/wally-west/runner.env >/dev/null <<'EOF'
WALLY_ROLE=runner
WALLY_CONTROLLER_URL=https://wally.exemplo.interno
WALLY_RUNNER_TOKEN=wally_rnr_substitua_pelo_token_emitido
WALLY_RUNNER_NAME=runner-01.exemplo.interno
WALLY_RUNNER_TAGS=linux,oci,x86_64
WALLY_SCHEDULER_SLOTS=8
EOF
$SUDO docker run -d --name wally-runner-01 --restart unless-stopped \
  --env-file /etc/wally-west/runner.env ghcr.io/eriktonon/wally-west:1.2.2

## 3. Inspecionar frota, ocupação de slots, runtime OCI e último heartbeat (para remover: /opt/wally-runner/uninstall.sh)
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  https://wally.exemplo.interno/api/v1/runners
```

Para manutenção programada sem interromper builds em andamento, coloque o nó em estado `draining`. O controlador para de entregar novos claims ao runner, aguarda os leases ativos terminarem e só permite a remoção definitiva quando `busy_slots` chega a zero:

```bash
## 1. Drenar o runner antes de atualizar kernel ou imagem base
curl -fsS -X PATCH "https://wally.exemplo.interno/api/v1/runners/${RUNNER_ID}" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"state": "draining"}'

## 2. Revogar credencial e remover o registro após drenagem (retorna 409 RUNNER_BUSY se ainda houver job ativo)
curl -fsS -X DELETE "https://wally.exemplo.interno/api/v1/runners/${RUNNER_ID}" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}"
```

## Roteamento por Tags `runs_on` na Pipeline e no Step

Você pode direcionar onde cada trabalho executa declarando o array `runs_on` na raiz da pipeline (padrão para todos os estágios) ou individualmente dentro de cada step.

Cada lista aceita de `0` a `16` tags únicas no formato `^[a-z0-9][a-z0-9._:-]{0,31}$` (letras minúsculas, dígitos, ponto, sublinhado, dois-pontos e hífen, até `32` caracteres). Valores fora desse formato retornam `422 INVALID_RUNS_ON` na validação contratual.

Ordem de precedência e elegibilidade no despacho:

Se um step define `runs_on` não-vazio, essa lista prevalece sobre o `runs_on` declarado na raiz da pipeline para aquele estágio. Quando o step omite `runs_on` (ou envia `[]`), ele herda o `runs_on` da pipeline. Se ambos estiverem vazios, qualquer runner `online` com `state: "active"` (local embutido ou remoto) pode reivindicar o job, e `runs_on: []` fica fora do JSON canônico para manter idêntico o `definition_hash` de pipelines anteriores à `v0.4.0`.

No momento do claim, um runner só é considerado elegível quando seu conjunto `tags` contém todas as tags exigidas pelo step (`required_tags ⊆ runner.tags`).

Exemplo de `.wally.json` combinando compilação OCI genérica e estágio em hardware especializado:

```json
{
  "name": "inferencia-e-empacotamento",
  "runs_on": ["linux", "oci"],
  "steps": [
    {
      "key": "build-binario",
      "name": "Compilar Pacote em Container",
      "image": "rust:1.84-alpine",
      "timeout_seconds": 600,
      "commands": [
        "cargo build --release",
        "cp target/release/motor-cli ./motor-cli"
      ],
      "paths": ["motor-cli"]
    },
    {
      "key": "smoke-cuda",
      "name": "Executar Benchmark no Runner GPU",
      "needs": ["build-binario"],
      "runs_on": ["linux", "gpu:cuda-12.4"],
      "timeout_seconds": 300,
      "commands": [
        "chmod +x \"$WALLY_ARTIFACTS/build-binario/motor-cli\"",
        "\"$WALLY_ARTIFACTS/build-binario/motor-cli\" --self-test"
      ]
    }
  ]
}
```

## Protocolo HTTP Pull Lease e Fencing Token `lease_epoch`

Para evitar *split-brain* quando um worker sofre partição de rede ou pausa prolongada de VM, toda concessão de trabalho no Wally West carrega um fencing token monotônico (`lease_epoch`, inteiro `>= 1`) vinculado ao `lease_id`.

No ciclo de `POST /api/v1/runners/heartbeat`, o runner renova sua presença TTL informando `hostname`, `oci_runtime`, `version`, `slots`, `busy_slots` e `active_leases`. A resposta devolve `cancel_leases` para qualquer job cancelado pelo operador ou por grupo de concorrência, disparando no worker o encerramento imediato da árvore `PGID` e o `stop`/`rm` dos containers OCI.

Quando há slots livres, o agente abre long-poll em `POST /api/v1/runners/claim` (`wait_ms` entre `0` e `30000` ms). Havendo step compatível com suas tags, o controlador incrementa o `lease_epoch` do job e responde `200` com o `JobExecutionBundle` (`lease_id`, `lease_epoch`, `job_id`, `pipeline_id`, `trigger_id`, `step`, `env`, `scoped_secrets` e `upstream_artifacts`), ou `204` se não houver trabalho elegível no intervalo.

Toda escrita subsequente do lease exige o `lease_epoch` vigente: anexação de log (`POST /api/v1/runners/leases/:lease_id/log`), upload de artefato (`PUT /api/v1/runners/leases/:lease_id/artifacts/:filename` via cabeçalho `x-wally-lease-epoch`) e encerramento (`POST /api/v1/runners/leases/:lease_id/finish`). Caso o lease tenha expirado por ausência de heartbeat e o job já esteja sob época maior, o controlador recusa chamadas atrasadas do worker antigo com `409 STALE_LEASE`, evitando mistura de logs ou sobrescrita de status terminal.

## Transferência de `$WALLY_ARTIFACTS` entre Runners Distintos

Quando dois estágios encadeados por `needs` executam em máquinas diferentes, o controlador intermedia a transferência binária de artefatos verificada ponta a ponta por SHA-256, mantendo para os comandos do step exatamente o mesmo contrato de diretório `$WALLY_ARTIFACTS/<step_key>/<filename>`:

```mermaid
sequenceDiagram
    participant R1 as Runner 01 (build-binario)
    participant Ctrl as Controlador (wally.exemplo.interno)
    participant R2 as Runner 02 (smoke-cuda)

    R1->>Ctrl: POST /api/v1/runners/claim (tags: linux,oci)
    Ctrl-->>R1: 200 JobExecutionBundle (lease_id=L1, lease_epoch=1)
    R1->>R1: Executa step + valida paths via File.lstat + calcula SHA-256
    R1->>Ctrl: PUT /api/v1/runners/leases/L1/artifacts/motor-cli (x-wally-lease-epoch=1, x-wally-sha256)
    Ctrl-->>R1: 200 OK (stream 64 KiB gravado e SHA-256 conferido)
    R1->>Ctrl: POST /api/v1/runners/leases/L1/finish (lease_epoch=1, status=succeeded)
    Ctrl-->>R1: 200 Lease finalizado
    R2->>Ctrl: POST /api/v1/runners/claim (tags: linux,gpu:cuda-12.4)
    Ctrl-->>R2: 200 JobExecutionBundle (lease_id=L2, lease_epoch=1, upstream_artifacts=[build-binario/motor-cli])
    R2->>Ctrl: GET /api/v1/runners/leases/L2/upstream-artifacts/build-binario/motor-cli
    Ctrl-->>R2: 200 Stream binário + X-Wally-Sha256
    R2->>R2: Verifica SHA-256 e hidrata $WALLY_ARTIFACTS/build-binario/motor-cli
    R2->>Ctrl: POST /api/v1/runners/leases/L2/finish (lease_epoch=1, status=succeeded)
```

Antes de iniciar o upload, o runner produtor audita cada item de `paths` segmento a segmento com `File.lstat/1`, recusando links simbólicos e caminhos fora do workspace. O controlador recebe o arquivo em streaming (`64 KiB` por bloco) sem carregá-lo inteiro na RAM, recalcula o digest durante a gravação em `WALLY_ARTIFACT_DIR` (e no backend S3 opcional, se ativo) e bloqueia divergências com `422 ARTIFACT_SHA256_MISMATCH` ou excesso de tamanho com `413 ARTIFACT_TOO_LARGE`.

Na ponta consumidora, o runner que assume o estágio seguinte baixa cada item listado em `upstream_artifacts`, valida o cabeçalho `X-Wally-Sha256` contra o hash esperado e expõe o diretório em `$WALLY_ARTIFACTS` (modo `exec`) ou `/wally-artifacts` (modo `oci`), removendo o staging temporário ao encerrar o lease.

![Inspeção forense de run delegada entre múltiplos workers](/docs/img/execucoes-delegacao-multi-worker.png "Estação #/jobs exibindo step executado no worker-node-b com artefato recebido do worker-node-a")
