**Idioma:** Português (PT-BR) | [Read in English](en/ARCHITECTURE.md)

# Arquitetura do Wally West (`v0.9.0` ➔ `v1.1.0`)

O Wally West é um motor dual-mode de CI/CD e orquestração de pipelines escrito em Elixir 1.18 sobre Erlang/OTP 27, empacotado em uma única release BEAM autocontida junto de um helper nativo em C11 (`wally-step-helper`). Por padrão (`WALLY_STORAGE_DRIVER=dets`), o binário opera sem PostgreSQL e sem Redis externo: o estado vivo da fila DAG e o controle de leases residem em memória `ETS` (com índices secundários `O(1)`), enquanto a durabilidade transacional por objeto utiliza arquivos `DETS` locais com permissão `0600`. Quando configurado com `WALLY_STORAGE_DRIVER=postgres`, o mesmo artefato transita para o modo **Cluster HA Stateless Ativo-Ativo** (`2..N` réplicas sem estado local) sobre PostgreSQL 16 particionado, PgBouncer (`prepare: :unnamed`), `LISTEN/NOTIFY` multi-pod (`< 20 ms`), Direct Pre-Signed S3 Data Plane e runners efêmeros KEDA (`WALLY_RUNNER_ONCE=true`).

Na versão `v0.9.0`, o mesmo artefato OCI assume três papéis operacionais distintos governados pela variável `WALLY_ROLE` (`all`, `controller` ou `runner`), embarcando o **SDK de Plugins CI/CD-First em Camadas** (`WallyWest.PluginHost`, `WallyWest.PluginEvents`, `WallyWest.PluginTaskSupervisor`, **100% desabilitado no Dia 0** com `pin_to_menu: false`, Camada 1 zero-daemon em `sandbox="allow-scripts"` + `MessageChannel` com 3 plugins nativos `priv/bundled-plugins/*.tgz` e Camada 2 out-of-process no gateway `/api/v1/x/<id>/*` com STS Ed25519) ao lado dos domínios da `v0.7.0`: **Servidor MCP & Control Plane Seguro para LLMs** (`WallyWest.Mcp` em `#/mcp`, `POST /api/v1/mcp` e `/api/v1/mcp/config` com 14 tools, 4 resources `wally://*`, `WALLY_MCP_MODE` e Gate SoD) e **Marketplace Offline-First + Step Actions Tipados** (`WallyWest.Marketplace` e `WallyWest.Plugins` com injeção exclusiva `WALLY_INPUT_*` no hub `Modelos & Actions`). Essa arquitetura permite rodar desde uma instância autônoma em nó único com despacho abaixo de `70 ms` (incluindo watcher outbound `WallyWest.ScmPoller` com `ETag`/`304` para GitOps atrás de LAN/NAT sem abrir portas de entrada) até uma topologia distribuída com plano de controle dedicado e frotas elásticas de workers em máquinas virtuais, ambientes Linux isolados ou clusters Kubernetes.

---

## Mapa Visual das Topologias de Implantação (`Single` ➔ `Single + Salus PQC` ➔ `Cluster HA`)

Os três diagramas animados abaixo mostram os componentes isolados e o fluxo de dados em tempo real em cada estágio de evolução da plataforma:

### Modo 1 — Single-Node Zero-SQL (`✅ Suportado na v0.9.0` · `WALLY_ROLE=all`)

Operação autocontida em um único container com autenticação local (`LocalBearer`), fila viva `ETS` (`< 70 ms`), cofre `AES-256-GCM`, runner embutido e persistência local `DETS` sem nenhum banco externo:

![Arquitetura 1 — Modo Single-Node Zero-SQL](../.github/assets/architecture/wally-diagrama-01-single.gif)

### Modo 2 — Single-Node + Salus IAM Pós-Quântico (`✅ Suportado na v0.9.0`)

O plano de controle do Wally West permanece Zero-SQL em nó único (`replicas: 1`), delegando autenticação corporativa pós-quântica (`TLS 1.3 X25519MLKEM768`, `ML-DSA-65` / `RFC 10073`, `OAuth 2.1 DPoP`, `Zanzibar ReBAC` e trilha `WORM SLH-DSA`) ao **Salus IAM Auth** e despachando builds para uma frota distribuída de runners remotos (`WALLY_ROLE=runner`):

![Arquitetura 2 — Modo Single + Salus IAM Pós-Quântico](../.github/assets/architecture/wally-diagrama-02-single-salus.gif)

### Modo 3 — Cluster Ultraescalável Ativo-Ativo HA (`✅ Implementado` · `WALLY_STORAGE_DRIVER=postgres`)

> [!IMPORTANT]
> **Status — Implementado (`WALLY_STORAGE_DRIVER=dets | postgres`)**: enquanto `dets` (padrão) mantém operação single-writer Zero-SQL (`< 70 ms`), `WALLY_STORAGE_DRIVER=postgres` ativa `2..N` réplicas stateless do controlador (`0` volumes `DETS`) sobre `WallyWest.Storage.Postgres` (PostgreSQL 16 particionado por mês + claims `FOR UPDATE SKIP LOCKED` + `PgBouncer` `pool_mode=transaction` com `WALLY_DATABASE_PREPARE=unnamed`), fan-out SSE e invalidação de cache `< 20 ms` via `WallyWest.PubSub` (`LISTEN/NOTIFY` + ring buffer de logs em `ETS`), fencing de schedulers via `WallyWest.ClusterLease` (`< 5 s` failover), migração lossless em 1 comando (`./bin/wally storage migrate`), transferência direta `Runner <-> S3/MinIO` via URLs SigV4 pré-assinadas de `5 min` (`ArtifactS3.presign_url` + Cache de build L1/L2 `.tar.gz`, `0` chaves S3 nos runners e `0 MB` de buffer na RAM do controlador) e runners efêmeros queue-driven (`WALLY_RUNNER_ONCE=true` + `docker-compose.cluster.yml` + `k8s/cluster-ha/` KEDA `ScaledJob` `0..100`):

![Arquitetura 3 — Modo Cluster Ultraescalável Ativo-Ativo HA](../.github/assets/architecture/wally-diagrama-03-cluster.gif)

---

## 1. Visão Arquitetural e Princípios do Motor BEAM/OTP 27

### 1.1 Binário OTP Polimórfico (`WALLY_ROLE`)

A release `/app/bin/wally_west` avalia `WALLY_ROLE` em `config/runtime.exs` antes de montar a árvore de supervisão em `WallyWest.Application`. Nenhuma recompilação ou imagem secundária é necessária para separar o plano de controle dos nós de execução.

Sob `WALLY_ROLE=all` (padrão), o processo sobe o listener HTTP Bandit (`:8390`), o cofre criptográfico, as tabelas `ETS`/`DETS`, o despachante de grafos e o executor embutido (`"local"`). Quando `WALLY_ROLE=controller`, sobem apenas o servidor HTTP, a persistência `DETS` do cofre, a fila DAG e o cadastro de runners remotos, fixando `scheduler_slots = 0` e omitindo os supervisores locais de execução de código. Já sob `WALLY_ROLE=runner`, o nó desliga o servidor HTTP (`start_http: false`), omite todas as tabelas `DETS` e dispensa `WALLY_MASTER_KEY`, operando exclusivamente como agente outbound (`WallyWest.Runner.Agent`) via HTTPS Pull Lease contra `WALLY_CONTROLLER_URL`.

### 1.2 Armazenamento em Memória `ETS` e Gravação Incremental `DETS` (`0600`)

Toda leitura de hot-path (listagem de runs, avaliação de dependências `needs`, resolução de `SystemUi` via `:persistent_term` e batimentos de frota) ocorre em memória `ETS` configurada com `read_concurrency: true`, evitando contenção no loop dos `GenServer`s. A persistência em disco é particionada em três arquivos `DETS` independentes sob `/app/tmp` (ou diretório customizado por ambiente), todos forçados para modo POSIX `0600` na abertura e a cada `sync`:

| Arquivo DETS | Módulo Proprietário | Conteúdo Persistido | Motivo da Segregação |
|---|---|---|---|
| `wally-west.dets` | `WallyWest.Store` / `WallyWest.Queue` | Pipelines + triggers + jobs em voo + leases ativos | Permite snapshot, restore pré-validado em leitura e limpeza operacional da fila sem tocar em credenciais |
| `wally-integrations.dets` | `WallyWest.Integrations` | Conectores SCM + segredos de step + canais de notificação + provedor IAM ativo + overrides `{:system, :ui_config \| :storage_config \| :mcp_config}` | Sobrevive a resets da fila; mantém tabela `ETS` `:private` inacessível a outros processos BEAM |
| `wally-runners.dets` | `WallyWest.Runners` | Metadados da frota + tags `runs_on` + estado (`active`/`draining`) + hashes `SHA-256` de tokens | Isola o ciclo de vida e a auditoria de workers estáticos e efêmeros |

`WallyWest.Store` grava apenas os objetos mutados (`put`, `put_many`, `delete`, `delete_many`) e contabiliza operações de disco em contadores lock-free `:atomics` expostos em `/metrics` e `/health`. As três tabelas (`Queue`, `Integrations` e `Runners`) operam em modo **fail-closed** na inicialização (`{:stop, {:dets_open_failed, table, reason}}` em caso de erro real de abertura, preservando auto-reparo controlado `{:repair, true}`) e expõem prontidão consolidada em `GET /ready` e `/api/v1/ready` (`200` `status: "ready"` ou `503 SERVICE_UNAVAILABLE`). Para backup sem downtime, `WallyWest.Backup.bundle/1` (`POST /api/v1/system/backup` e `wally backup`) sincroniza e empacota atomicamente os três arquivos `DETS`, `audit.jsonl`, `templates.json`, `plugins.json` (com `webhook_secret`/`webhook_secret_prev` removidos), `plugin-packages/*.tgz` e `manifest.json` (com hashes SHA-256 individuais) em um único arquivo `.tgz` (`0600`), omitindo propositalmente `plugin-sts-keys.json`. Operações de `Queue.restore/1` copiam o arquivo para um temporário irmão, validam a integridade da estrutura `DETS` junto da versão de schema em modo `access: :read` e só então executam `File.rename!/2` atômico.

#### Módulo Opcional `TieredStorage` (Zero-SQL para `5.000+` Pipelines)

No perfil padrão (`storage_mode: "inline"`), o corpo UTF-8 de `job.log` permanece dentro de `wally-west.dets`. Para instalações que superam centenas de deploys ou milhares de pipelines sem introduzir PostgreSQL, `WallyWest.TieredStorage` (`WALLY_TIERED_STORAGE_ENABLED=true` ou toggle runtime `PUT /api/v1/system/storage` cacheado em `:persistent_term`) ativa três mecanismos coordenados:

1. `WallyWest.LogStore` descarrega o log de todo job terminal (`succeeded`, `failed`, `cancelled`) para `<data_dir>/logs/<trigger_id>/<job_id>.log.gz` (`0600` sob diretório `0700` verificado por `File.lstat`, com réplica SigV4 opcional em `logs/<trigger_id>/<job_id>.log.gz` no S3) e zera `job.log` no `DETS`, conservando apenas `log_offloaded: true`, `log_bytes`, `log_lines` e `log_sha256`. A hidratação em `GET /api/v1/jobs/:id` e `GET /api/v1/jobs/:id/log` ocorre sob demanda (disco local com fallback S3).
2. Com o corpo do log externalizado, cada registro de job cai para cerca de `500 bytes` no `DETS`. Em uma malha com `5.000` pipelines × `20` runs retidas (`WALLY_DEFAULT_PIPELINE_KEEP_RUNS=20`, indexadas em `:wally_pipeline_runs_ets`) × `5` jobs por run (`500.000` jobs), `wally-west.dets` estabiliza em torno de `250 MB` (`~12%` do limite físico de `2 GB` do `DETS`).
3. `WallyWest.ColdArchive` sela runs podadas pela retenção em `archive/runs/YYYY-MM.jsonl.gz` (rotacionando chunks acima de `8 MiB` descomprimidos e servindo consultas filtradas por ACL em `GET /api/v1/runs/archive`) e arquiva segmentos rotacionados de auditoria em `archive/audit/audit-<YYYYMMDDTHHMMSSZ>-<sha256_12>.jsonl.gz` (ambos espelhados em S3 quando `WALLY_ARTIFACT_S3_*` está configurado). O Consultor de Escala (`Scale Advisor`) monitora `WALLY_TIERED_RECOMMEND_RUNS` (`500`), `WALLY_TIERED_RECOMMEND_PIPELINES` (`100`) e `WALLY_TIERED_RECOMMEND_DETS_MB` (`256`) para recomendar a ativação preventiva em `/api/v1/system/storage` e na métrica `wally_tiered_storage_recommended`.

### 1.3 Cofre Criptográfico AEAD (`AES-256-GCM` + `HKDF-SHA256` + `AAD`)

Em produção (`MIX_ENV=prod`), qualquer instância com `WALLY_ROLE` igual a `all` ou `controller` exige `WALLY_MASTER_KEY` com ao menos 16 bytes de entropia (recomendado 32 bytes hexadecimais gerados via `openssl rand -hex 32`), abortando o boot caso ausente. A partir desse material inicial (IKM), `WallyWest.Integrations` deriva a chave simétrica de 256 bits via `HKDF-SHA256` (`salt: "wally-west:integrations:hkdf:v1"`, `info: "wally-west:aes-256-gcm:aead:v1"`).

Cada segredo gravado em `wally-integrations.dets` recebe um IV aleatório de 96 bits (`12 bytes`), cifragem autenticada `AES-256-GCM` com tag de `16 bytes` e um vínculo `AAD` (*Additional Authenticated Data*) específico ao contexto do registro (como `iam:client_secret:v1|<provider>`, `notification:url:v1`, `notification:secret:v1` ou o identificador tipado do segredo/conector SCM). O vínculo `AAD` impede ataques de transplante de ciphertext entre registros distintos dentro do próprio arquivo `DETS`: mover os bytes cifrados de uma URL de webhook para um campo de segredo de pipeline invalida imediatamente a tag GCM na decifragem. Para rotação criptográfica sem downtime, o cofre aceita `WALLY_MASTER_KEY_PREVIOUS` como chave de fallback AEAD na leitura e recriptografa todos os registros em lote sob a nova `WALLY_MASTER_KEY` via `POST /api/v1/system/vault/rekey` (abortando de forma fail-closed com `422 REKEY_DECRYPT_FAILED` sem corromper o `DETS` caso alguma chave não decifre os envelopes existentes).

### 1.4 Isolamento Dual de Steps: Helper C11 (`04750`) vs. Container OCI Efêmero

`WallyWest.Sandbox` nunca executa comandos de usuário sob a identidade do motor BEAM (`wally`, `uid 1000`, `gid 1000`) nem repassa variáveis sensíveis do processo pai. Em ambos os backends (`exec` e `oci`), o array `commands` é compilado em um **único script POSIX `/bin/sh` com `set -e` e `trap EXIT`**, garantindo que variáveis locais, `export`, `cd` e estruturas multilinha persistam entre itens enquanto o log registra `[cmd i/N] $` e o índice exato de falha `[erro] comando i/N falhou com exit_code=<code> (<ms>ms)`. Os diretórios efêmeros de workspace e segredos em arquivo vivem sob `WALLY_WORK_DIR` (`/var/run/wally-work` por padrão na imagem OCI), fisicamente segregados de `/app/tmp` (`0700`, reservado às tabelas `DETS` e ao cofre).

#### Execução POSIX Isolada (`exec` via `wally-step-helper`)

Nos steps sem campo `image:`, o BEAM aciona `/usr/local/bin/wally-step-helper`, compilado em C11 com permissões `04750` (`root:wally`, executável apenas pelo grupo `wally`). Em containers endurecidos, o bounding set do processo precisa conter apenas quatro capabilities Linux (`CapBnd = 0xe1`: `CAP_CHOWN`, `CAP_KILL`, `CAP_SETGID` e `CAP_SETUID`). O helper varre `environ` para remover prefixos internos (`WALLY_*`, `SALUS_*`, `AEGIS_*`, `DATABASE_URL`, `PGPASSWORD`, `AWS_*`, `MINIO_*`, `GIT_CONFIG_*`, preservando apenas `WALLY_ARTIFACTS` junto de `WALLY_EVENT`, `WALLY_SECRET_FILE_*`, os inputs tipados `WALLY_INPUT_*` de plugins, as células tipadas `WALLY_MATRIX_*` e, quando `"id_token": "write"`, `WALLY_ID_TOKEN_REQUEST_URL` e `WALLY_ID_TOKEN_REQUEST_TOKEN`), cria um grupo de processos dedicado (`setpgid`), limpa grupos suplementares, rebaixa os identificadores `uid`/`gid` reais e efetivos (incluindo o set-user-ID salvo) para `wally-step` (`uid 1001`, `gid 1001`) e invoca `prctl(PR_SET_NO_NEW_PRIVS, 1)` antes do `execvp`. No cancelamento ou timeout, o helper envia `SIGTERM`/`SIGKILL` apenas a PGIDs cujo dono real seja `uid 1001`.

#### Container OCI Efêmero (`Podman` rootless ou `Docker`)

Ao encontrar o campo `image:`, `WallyWest.Sandbox` valida a referência contra regex estrita e sobe um container descartável com workspace montado e variáveis internas zeradas. Por padrão, o container nasce sem interface de rede externa (`--network=none`). Se o step declara `services:` (bancos ou caches efêmeros de teste), o Wally cria uma bridge isolada `--internal` (`wally-svc-*`) onde os aliases resolvem apenas entre o step e seus sidecars. Se o step declara `network: "egress"`, o tráfego sai exclusivamente através de `WallyWest.EgressProxy`, um proxy HTTP `CONNECT` na porta `:443` hospedado no BEAM que valida hostname/SNI contra `egress_allow` e bloqueia loopback, sub-redes RFC1918, faixas link-local e endpoints de metadata de nuvem.

Segredos dos tipos `file` e `ssh_key` jamais transitam em argumentos de processo (`argv` de `sh -c` ou do cliente OCI): são materializados em diretório temporário exclusivo do job com modo `0600` e expostos apenas pelo caminho em `WALLY_SECRET_FILE_<NOME>`, sendo destruídos no bloco `after` ao encerramento do step.

### 1.5 SDK de Plugins CI/CD-First (`WallyWest.PluginHost`), Servidor MCP (14 Tools) e Step Actions (`WALLY_INPUT_*`)

Quatro subsistemas Zero-SQL complementam o plano de controle na `v0.9.0` sem adicionar dependências externas:

- **`WallyWest.PluginHost`, `WallyWest.PluginEvents` e `WallyWest.PluginTaskSupervisor`**: servem a estação `#/plugins` (`/api/v1/plugin-packages*`, `/api/v1/plugin-packages/catalog*`, `/api/v1/x/<id>/*` e `./bin/wally plugin-packages`), **100% desabilitada no Dia 0** (`pin_to_menu: false` por padrão). Unificam em um único formato `.tgz` (`wally-plugin.json` v1, 7 permissões fechadas incluindo `runs:artifacts:read`) tanto plugins **Camada 1 zero-daemon** (`iframe sandbox="allow-scripts"` + `MessageChannel`, incluindo os 3 pacotes nativos CI/CD em `priv/bundled-plugins/*.tgz`: `artifact-inspector`, `dora-delivery` e `finops-estimator`) quanto plugins **Camada 2 out-of-process** atrás do gateway IP-pinned com STS Ed25519 de 60 s + JWKS, `wally_plg_` + OBO `X-Wally-On-Behalf-Of` e webhooks HMAC.
- **`WallyWest.Plugins`**: combina 6 Step Actions built-in imutáveis (`secops-cve-scan@1`, `sbom-cyclonedx@1`, `oci-hardened-build@1`, `eks-rollout@1`, `aks-rollout@1`, `node-ci-guard@1`) com plugins customizados persistidos em `templates.json` (`POST /api/v1/plugins`). Nenhum plugin permite `${{` em `commands` (`422 PLUGIN_RAW_INTERPOLATION_FORBIDDEN`): os argumentos `with` são validados contra o schema `inputs` (com regex PCRE anti-ReDoS) e injetados apenas como `WALLY_INPUT_<UPPER_KEY>` no `env` efetivo do step (local ou via `JobExecutionBundle` em runners remotos), mantendo o bloqueio anti-spoofing `422 INVALID_ENV` / `RESERVED_SECRET_NAME` na autoria manual.
- **`WallyWest.Mcp`**: servidor Model Context Protocol JSON-RPC 2.0 Streamable HTTP stateless (`POST /api/v1/mcp`, `GET/PUT /api/v1/mcp/config`, estação `#/mcp` e ponte `stdio` `./bin/wally mcp`, protocolos `2025-03-26` e `2024-11-05`). Governa 14 tools em 3 anéis concêntricos (`WALLY_MCP_MODE=read_only|author_only|full` e trava `WALLY_MCP_MODE_LOCKED=true`), 4 famílias de resources `wally://*` e 3 prompts sob IAM/ACL com garantia **zero-secret-leak** e **Segregação de Funções** (`wally_trigger_run` fixa `triggered_by` via `WallyWest.Gate.identity/1` e `wally_decide_approval` bloqueia auto-aprovação sob `forbid_trigger_author: true`).
- **`WallyWest.Marketplace`**: catálogo offline-first bilíngue (`pt-BR` e `en`) de 6 blueprints corporativos (`EKS`, `AKS`, `Node.js`, `Rust`, `Go`, `SecOps CVE & SBOM Gate`) pré-validados por `WallyWest.lint_pipeline/1` e consumíveis em 1 clique no Studio (`Modelos & Actions`), via `/api/v1/marketplace*` ou `./bin/wally marketplace`.

### 1.6 Motor Dual-Mode Cluster HA (PostgreSQL 16 + PgBouncer), Direct Pre-Signed S3 Data Plane e Runners Efêmeros KEDA

Para eliminar o limite de `2 GiB` por arquivo `DETS` e permitir múltiplos controladores ativo-ativos sem regredir o boot Zero-SQL do Dia 0, o plano de controle implementa cinco pilares coordenados:

- **Armazenamento Dual-Mode (`WallyWest.Storage` + `WallyWest.Storage.Postgres` + `WallyWest.Storage.Migrator`)**: `WALLY_STORAGE_DRIVER=dets` preserva o hot-path local enriquecido com índices secundários `O(1)`/`:ordered_set` em `ETS` (`:wally_ready_jobs_ets`, `:wally_trigger_jobs_ets`, `:wally_running_runner_jobs_ets` e `:wally_runner_tokens_ets`) mais coalescing de `15 s` na gravação de batimentos de runners. Ao definir `WALLY_STORAGE_DRIVER=postgres`, o supervisor aplica migrações DDL idempotentes (`wally_pipelines`, `wally_triggers` e `wally_jobs` particionadas por mês com `DEFAULT` + índice GIN `runs_on` + claim atômico `FOR UPDATE SKIP LOCKED`, `wally_runners`, `wally_vault_entries`, `wally_system_kv`, `wally_audit_events` particionada, `wally_artifacts_meta`, `wally_scheduler_leases` e `wally_pubsub_overflow`). O pool `Postgrex` opera por padrão com `prepare: :unnamed` (`WALLY_DATABASE_PREPARE=unnamed`), atravessando `PgBouncer` em `pool_mode = transaction` (`:6432`) sem colisão de statements preparados. A migração `DETS -> PostgreSQL 16` (`POST /api/v1/system/storage/migrate` e `./bin/wally storage migrate [--offline]`) copia envelopes `AES-256-GCM` do cofre sem decifrá-los em texto claro, sela `plugin-sts-keys.json` com `HKDF-SHA256` + `AES-256-GCM`, valida contagens/chaves primárias e emite `integrity_sha256` (`verified: true`).
- **Fan-Out Multi-Pod sem Linhas Brutas de Log no SQL (`WallyWest.PubSub`)**: nenhuma linha de `stdout` gera `UPDATE wally_jobs SET log = ...`. Deltas de saída em voo trafegam em quadros `<= 4 KiB` via `LISTEN/NOTIFY` (`WALLY_DATABASE_DIRECT_URL` conectada direto ao PostgreSQL `:5432`, com overflow automático em `wally_pubsub_overflow` acima de `7.000 B`) para um ring buffer `ETS` limitado por pod que alimenta clientes SSE e `GET /api/v1/jobs/:id/log`. Ao término do step, `WallyWest.LogStore` compacta o log em `.log.gz` (local + S3 `logs/<trigger_id>/<job_id>.log.gz`), gravando apenas `log_offloaded`, `log_bytes`, `log_lines` e `log_sha256` no banco. Mutações em Cofre, IAM, Plugins, JWKS STS, UI e MCP disparam `PubSub.broadcast_invalidation/2`, mantendo `:ets` e `:persistent_term` coerentes entre `N` pods em `< 20 ms`.
- **Fencing Distribuído de Schedulers (`WallyWest.ClusterLease`)**: ciclos periódicos de `Dispatcher` (`fire_rules`, `expire_due_gates`, `expire_due_leases`, `prune_expired_ephemeral`) e o polling outbound de `ScmPoller` (`seen_heads` persistido em `wally_system_kv`) disputam leases atômicos com `fencing_epoch` monotônico em `wally_scheduler_leases`, garantindo execução única entre `N` controladores com failover automático em `< 5 s`.
- **Direct Pre-Signed S3 Data Plane & Cache L1/L2 (`WallyWest.ArtifactS3` + `WallyWest.Cache`)**: `ArtifactS3` faz streaming em blocos de `64 KiB` (`0` `File.read/1` integral na RAM) e gera URLs AWS SigV4 pré-assinadas puras em Elixir com `TTL <= 300 s` (suportando `WALLY_ARTIFACT_S3_PUBLIC_ENDPOINT` quando runners externos acessam o S3 por hostname distinto do DNS interno). Runners remotos não recebem credenciais S3: negociam `/artifacts/presign` + `/artifacts/commit` (validado via `HEAD` no S3 + `wally_artifacts_meta`), `/upstream-artifacts/presign` e `/cache/presign` + `/cache/commit` para o cache de build em duas camadas L1 (disco local) + L2 (`cache/<pipeline_id>/<scope_slug>/<hash>.tar.gz` no S3, com extração tar segura anti-traversal e bloqueio `403` contra escrita em `merge_request`).
- **Runners Efêmeros Queue-Driven (`WALLY_RUNNER_ONCE=true` + KEDA `ScaledJob`)**: em modo `--once`, `Runner.Agent` limita `slots = 1`, aguarda 1 job (ou encerra após `WALLY_RUNNER_IDLE_TIMEOUT_MS`), executa, envia artefatos/caches direto ao S3, reporta `/finish`, chama `POST /api/v1/runners/deregister` e encerra com código `0`. Os controladores expõem `wally_storage_driver_info{driver="dets|postgres"}`, `wally_queue_jobs_queued{runs_on="..."}` em `/metrics` e `GET /api/v1/runners/autoscaler/demand`, dirigindo o `ScaledJob` em `k8s/cluster-ha/keda-runner-scaledjob.yaml` (`0..100` réplicas sob `PodSecurity: restricted`).

### 1.7 Camada `v1.1`: Canal Persistente WebSocket com Backpressure, OIDC Workload Identity (`RS256` + `EdDSA`) e Compilador DAG Dinâmico

Sobre o núcleo stateless da `v1.0`, a camada `v1.1` resolve três gargalos de escala corporativa (frotas acima de `1.000` runners, federação zero-secret com nuvens públicas e reutilização declarativa em monorepos):

- **Canal Persistente Multiplexado de Controle (`GET /api/v1/runners/stream`)**: atualiza workers autenticados (`Authorization: Bearer wally_rnr_*`) para uma sessão WebSocket bidirecional persistente sobre `Bandit` / `ThousandIsland`, mantendo as rotas HTTP Pull Lease unitárias (`/claim`, `/heartbeat`, `/leases/:id/log`, `/finish`) como fallback automático com reconexão exponencial com jitter atrás de proxies L7 restritivos. Ao entrar um job em `queued`, `WallyWest.PubSub` notifica em `< 10 ms` apenas conexões ociosas cujas tags satisfaçam `runs_on` (`job.available` -> latência p95 de claim remoto `< 20 ms`, eliminando tempestades de polling ocioso). Cancelamentos e *supersedes* emitem o frame `lease.cancel` instantaneamente (`< 100 ms` até `SIGTERM` no PGID remoto), enquanto frames de `stdout` obedecem a **controle de fluxo baseado em créditos** (`log.credit`), impedindo que loops infinitos de saída esgotem a mailbox BEAM do controlador.
- **Provedor Nativo OIDC Workload Identity (`RS256` + `EdDSA`, `/.well-known/jwks.json`) & `cosign-attest@1`**: quando `WALLY_OIDC_ISSUER_URL` está configurada, o controlador publica `GET /.well-known/openid-configuration` e um JWKS dedicado de workloads em `GET /.well-known/jwks.json` (servindo chaves `RS256` RSA-2048 e `EdDSA` Ed25519 fisicamente separadas do `PluginSts` interno, com janela de overlap de `kid` na rotação). Somente steps com opt-in explícito `"permissions": {"id_token": "write"}` (ou `"id_token": "write"`, padrão `"none"`, vedado em modo fail-closed em Pull Requests de forks externos) recebem `WALLY_ID_TOKEN_REQUEST_URL` e o bearer de lease único `WALLY_ID_TOKEN_REQUEST_TOKEN`. A rota `GET /api/v1/oidc/token?audience=<aud>` emite JWTs curtos (`TTL 300 s`) com `sub` canônico `repo:<provider>/<owner>/<repo>:ref:<ref>:environment:<env>` e claims verificáveis (`pipeline_id`, `trigger_id`, `step_key`, `repository`, `scm_provider`, `ref`, `sha`, `runner_id`, `actor`), habilitando deploy zero-secret em AWS STS (`AssumeRoleWithWebIdentity`), GCP Workload Identity Federation, Azure AD Federated Credentials, HashiCorp Vault / OpenBao JWT Auth, Kubernetes API OIDC e assinatura keyless Sigstore via Step Action `cosign-attest@1`.
- **Compilador DAG `v1.1` (`strategy.matrix`, `.wally.child.json`, Workflows Reutilizáveis Cross-Repo e Catálogos Federados)**:
  - **`strategy.matrix`**: expande `matrix`, `include` e `exclude` com controle `fail_fast` e `max_parallel`, teto rígido anti-explosão cartesiana de `256` células por run (`WALLY_MAX_MATRIX_CELLS`), injeção tipada `WALLY_MATRIX_<UPPER_KEY>` sem interpolação shell `${{` e *fan-in* automático na chave lógica do step em `needs`.
  - **DAGs Filhos Dinâmicos (`.wally.child.json`)**: steps com `"allow_dynamic_steps": true` podem emitir `.wally.child.json` validado em runtime por `WallyWest.Contract` + ordenação topológica de Kahn + regras SoD, limitado a `max_depth: 2`, teto global de `500` steps por run (`WALLY_MAX_RUN_STEPS`) e bloqueio automático em PRs de forks.
  - **Workflows Reutilizáveis Cross-Repo & Federação do Marketplace**: chamadas `"uses": "<provider>:<owner>/<repo>/<path>@<tag-ou-sha40>"` (ex.: `"github:org/templates/.wally/deploy.json@v1.0.0"`, recusando branches mutáveis com `422 UNPINNED_REUSABLE_WORKFLOW_REF`) buscam definições via tokens `Contents: Read-only` com isolamento explícito de segredos (`"secrets": ["DEPLOY_KEY"]` vs. `"secrets": "inherit"` restrito à mesma organização), enquanto `/api/v1/marketplace/catalogs` sincroniza catálogos organizacionais read-only `wally-marketplace.json` sobre o catálogo offline-first embutido.

---

## 2. Árvores de Supervisão OTP por Papel (`WALLY_ROLE`)

`WallyWest.Supervisor` utiliza a estratégia `:one_for_one`. A seleção de filhos em `WallyWest.Application.children_for_role/1` ajusta a pegada de memória e a superfície de segurança conforme o papel do nó.

```mermaid
flowchart TD
    subgraph RoleAll["WALLY_ROLE=all (16 Filhos de Dominio + Bandit HTTP)"]
        SupAll["WallyWest.Supervisor (:one_for_one)"]
        SupAll --> AllReg["Registry (WallyWest.EventRegistry)"]
        SupAll --> AllAuth["WallyWest.Auth.Salus (Cache JWKS e Auth Adapter)"]
        SupAll --> AllCap["WallyWest.Capacity (Slots Locais)"]
        SupAll --> AllInt["WallyWest.Integrations (Cofre AES-256-GCM + DETS)"]
        SupAll --> AllAud["WallyWest.Audit (Trilha Imutavel)"]
        SupAll --> AllTpl["WallyWest.Templates (Catalogo de Steps)"]
        SupAll --> AllPts["Task.Supervisor (WallyWest.PluginTaskSupervisor)"]
        SupAll --> AllPh["WallyWest.PluginHost (SDK Plugins ETS + plugins.json + STS)"]
        SupAll --> AllPe["WallyWest.PluginEvents (Webhooks HMAC de Plugins)"]
        SupAll --> AllRnr["WallyWest.Runners (Registro ETS + DETS)"]
        SupAll --> AllQue["WallyWest.Queue (DAG ETS + Store DETS)"]
        SupAll --> AllScm["WallyWest.CommitStatus (Callbacks SCM)"]
        SupAll --> AllPrc["WallyWest.Proc (Rastreamento PGID e Ports)"]
        SupAll --> AllJob["DynamicSupervisor (WallyWest.JobSupervisor)"]
        SupAll --> AllDsp["WallyWest.Dispatcher (Scheduler + Pump Local)"]
        SupAll --> AllPoll["WallyWest.ScmPoller (Watcher Outbound ETag/304)"]
        SupAll --> AllHttp["Bandit HTTP (WallyWest.Router :8390)"]
    end

    subgraph RoleCtrl["WALLY_ROLE=controller (13 Filhos de Dominio + Bandit HTTP)"]
        SupCtrl["WallyWest.Supervisor (:one_for_one)"]
        SupCtrl --> CtrlReg["Registry (WallyWest.EventRegistry)"]
        SupCtrl --> CtrlAuth["WallyWest.Auth.Salus (Cache JWKS e Auth Adapter)"]
        SupCtrl --> CtrlInt["WallyWest.Integrations (Cofre AES-256-GCM + DETS)"]
        SupCtrl --> CtrlAud["WallyWest.Audit (Trilha Imutavel)"]
        SupCtrl --> CtrlTpl["WallyWest.Templates (Catalogo de Steps)"]
        SupCtrl --> CtrlPts["Task.Supervisor (WallyWest.PluginTaskSupervisor)"]
        SupCtrl --> CtrlPh["WallyWest.PluginHost (SDK Plugins ETS + plugins.json + STS)"]
        SupCtrl --> CtrlPe["WallyWest.PluginEvents (Webhooks HMAC de Plugins)"]
        SupCtrl --> CtrlRnr["WallyWest.Runners (Registro ETS + DETS)"]
        SupCtrl --> CtrlQue["WallyWest.Queue (DAG ETS + Store DETS)"]
        SupCtrl --> CtrlScm["WallyWest.CommitStatus (Callbacks SCM)"]
        SupCtrl --> CtrlDsp["WallyWest.Dispatcher (Scheduler Puro, slots=0)"]
        SupCtrl --> CtrlPoll["WallyWest.ScmPoller (Watcher Outbound ETag/304)"]
        SupCtrl --> CtrlHttp["Bandit HTTP (WallyWest.Router :8390)"]
    end

    subgraph RoleRnr["WALLY_ROLE=runner (5 Filhos, Headless Outbound)"]
        SupRnr["WallyWest.Supervisor (:one_for_one)"]
        SupRnr --> RnrReg["Registry (WallyWest.EventRegistry)"]
        SupRnr --> RnrCap["WallyWest.Capacity (Slots do Worker)"]
        SupRnr --> RnrPrc["WallyWest.Proc (Rastreamento PGID e Ports)"]
        SupRnr --> RnrJob["DynamicSupervisor (WallyWest.JobSupervisor)"]
        SupRnr --> RnrAgt["WallyWest.Runner.Agent (Pull Lease + Heartbeat)"]
    end
```

A tabela abaixo sintetiza as fronteiras operacionais de cada modo:

| Característica | `WALLY_ROLE=all` | `WALLY_ROLE=controller` | `WALLY_ROLE=runner` |
|---|---|---|---|
| Filhos sob `WallyWest.Supervisor` | 16 processos + `Bandit` | 13 processos + `Bandit` | 5 processos (sem `Bandit`) |
| Porta TCP aberta | `:8390` (API REST + SSE + console opcional) | `:8390` (API REST + SSE + console opcional) | Nenhuma (`start_http: false`) |
| Tabelas `DETS` abertas | `wally-west` + `wally-integrations` + `wally-runners` | `wally-west` + `wally-integrations` + `wally-runners` | Nenhuma (100% stateless em disco) |
| Exige `WALLY_MASTER_KEY` em prod | Sim (`>= 16 bytes`) | Sim (`>= 16 bytes`) | Não (cofre ausente no worker) |
| Execução local de código de pipeline | Sim (`embedded` runner `"local"`) | Não (`Capacity`/`Proc`/`JobSupervisor` ausentes) | Sim (via `Runner.Agent` + `Sandbox`) |
| Probe de saúde e prontidão | `GET /health` + `GET /ready` HTTP `200` | `GET /health` + `GET /ready` HTTP `200` | Arquivo `${RELEASE_TMP}/runner.ready` |

Nos modos `all` e `runner`, o boot executa três varreduras defensivas antes de aceitar carga (`StepServices.sweep/0`, `EgressProxy.sweep/0` e `SecretFiles.sweep/0`), removendo redes OCI órfãs ou arquivos temporários `0600` deixados por uma queda abrupta anterior do container. No modo `controller`, essas varreduras são omitidas porque nenhum workload de usuário é materializado no host do controlador.

---

## 3. As 3 Topologias Operacionais Garantidas

### 3.1 Topologia A: `OneAll` (`WALLY_ROLE=all`)

Na topologia `OneAll`, uma única instância concentra a API HTTP/SSE, o cofre `AES-256-GCM`, a fila `ETS`/`DETS`, a console web opcional e o runner embutido `"local"` (`kind: "embedded"`). `WallyWest.Runners.local_runner_spec/0` rotula automaticamente esse executor com o sistema operacional detectado pela BEAM, a arquitetura da CPU e tags extras de `WALLY_RUNNER_TAGS` (por exemplo, `["linux", "x86_64", "local"]`).

Assim que um trigger entra em `WallyWest.Dispatcher`, `enqueue_ready/2` grava os jobs prontos na `ETS` e aciona `pump/0` no mesmo ciclo de mensagem Erlang. `Capacity.acquire/0` reserva um slot local e `DynamicSupervisor.start_child/2` dispara `WallyWest.Job` sem serialização HTTP intermediária, mantendo a latência entre gatilho e início do processo abaixo de `70 ms` com consumo base em repouso entre `55 MiB` e `110 MiB` de RSS (conforme o número de núcleos/schedulers online da CPU). Mesmo em `OneAll`, o controlador aceita runners remotos adicionais (por exemplo, um host macOS ou uma máquina com GPU) e permite drenar o executor `"local"` via `PATCH /api/v1/runners/local` (`{"state": "draining"}`) sem reiniciar o serviço.

### 3.2 Topologia B: `Sem o Salus` (`Zero-Salus`) e Console Web Ativável

O Wally West não possui acoplamento obrigatório ao Salus IAM. `WallyWest.Auth.Provider` desacopla a autenticação administrativa e de usuários em três adaptadores nativos (`Providers.LocalBearer`, `Providers.GenericOidc` e `Providers.Salus`), permitindo operar integralmente sem o Salus em três variantes graduais de segurança.

#### Variante 1: Laboratório Local em LAN RFC1918 / Loopback (`provider: "none"`, sem token)

Em redes isoladas de desenvolvimento, quando nenhum provedor externo está ativo e `WALLY_ADMIN_TOKEN` não foi definido, `Providers.LocalBearer` autoriza requisições administrativas originadas de loopback (`127.0.0.1`, `::1`) ou sub-redes privadas RFC1918, bloqueando acessos vindos de IPs roteáveis públicos — inclusive quando encaminhados por proxy reverso em `X-Forwarded-For` ou `X-Real-IP` (`401 UNAUTHORIZED` em qualquer hop público ou malformado).

#### Variante 2: Bearer Estático Local (`WALLY_ADMIN_TOKEN`)

Ao exportar `WALLY_ADMIN_TOKEN`, toda rota administrativa exige `Authorization: Bearer <token>` validado em tempo constante (`Plug.Crypto.secure_compare/2`) com papel `admin`. A console SPA consulta `GET /api/v1/auth/session` no carregamento, detecta `auth_mode: "bearer_token"` com `iam_provider: "none"` e renderiza o Login Gate polimórfico de token local, sem redirecionar para URLs externas e sem emitir erros `503 SALUS_NOT_CONFIGURED`.

#### Variante 3: OIDC / JWKS Padrão de Mercado (`Providers.GenericOidc`)

Esta variante integra diretamente Keycloak, Microsoft Entra ID, Okta ou Dex (ex.: `https://idp.exemplo.interno/realms/engenharia`) sem bibliotecas Hex adicionais. O módulo busca `.well-known/openid-configuration` e `jwks_uri` sob proteção anti-SSRF, mantém chaves em cache `ETS` (`:wally_oidc_cache`, TTL `300 s`, refresh único sob rotação de `kid` com cooldown de `2 s`) e verifica assinaturas `EdDSA` (`OKP`/`Ed25519` de 32 bytes) e `RS256` (`RSA` com módulo mínimo de `2048 bits` / `256 bytes`) diretamente via `:crypto.verify`, aplicando tolerância de relógio de `30 s` em `exp` e `nbf`. Os papéis RBAC (`viewer`, `operator`, `approver`, `admin`) são extraídos de `roles_claim` customizável em notação de ponto (como `realm_access.roles` ou `resource_access.wally.roles`), além das claims `roles` ou `groups` e do escopo OAuth2 `scope`, com mapeamento declarativo `role_mapping`.

```mermaid
flowchart TD
    Req["Requisicao HTTP /api/v1/*"] --> CheckBreakGlass{"Header Bearer bate com WALLY_ADMIN_TOKEN?"}
    CheckBreakGlass -->|"Sim (secure_compare)"| GrantBreakGlass["Autorizado: role=admin (Break-Glass Local Sempre Ativo)"]
    CheckBreakGlass -->|"Nao"| ReadVault{"Registro {:iam, :primary} no Cofre DETS?"}

    ReadVault -->|"provider = none ou enabled = false"| AdapterLocal["Providers.LocalBearer (Despluga ENV residual)"]
    ReadVault -->|"provider = oidc e enabled = true"| AdapterOidc["Providers.GenericOidc (JWKS EdDSA / RS256 >= 2048b)"]
    ReadVault -->|"provider = salus e enabled = true"| AdapterSalus["Providers.Salus (JWKS + Introspect + S2S)"]
    ReadVault -->|"Sem override no Cofre"| CheckEnv{"WALLY_SALUS_ISSUER_URL definida no ENV?"}

    CheckEnv -->|"Sim"| AdapterSalusEnv["Providers.Salus (source = env)"]
    CheckEnv -->|"Nao"| AdapterLocalDefault["Providers.LocalBearer (source = none)"]

    AdapterLocal --> EvalLocal{"WALLY_ADMIN_TOKEN existe?"}
    AdapterLocalDefault --> EvalLocal
    EvalLocal -->|"Sim"| Reject401["401 UNAUTHORIZED (Exige Bearer valido)"]
    EvalLocal -->|"Nao"| CheckIp{"Origem Loopback ou RFC1918?"}
    CheckIp -->|"Sim"| GrantLan["Autorizado: Modo Laboratorio Local"]
    CheckIp -->|"Nao"| RejectPublic["401 UNAUTHORIZED"]
```

#### Desplugamento Dinâmico de IAM e Console Web Ativável (`WallyWest.SystemUi`)

A precedência `Cofre UI > ENV > LocalBearer` permite ativar, substituir ou desplugar o provedor de identidade em tempo real via `PUT /api/v1/integrations/iam` sem reiniciar o controlador. Gravar `{"provider": "none"}` no cofre neutraliza imediatamente variáveis `WALLY_SALUS_*` herdadas do ambiente; em qualquer configuração, `WALLY_ADMIN_TOKEN` permanece válido como credencial break-glass local para evitar perda de acesso administrativo se o IdP externo sofrer indisponibilidade.

De forma independente, `WallyWest.SystemUi` governa a exposição da interface web (`/`, `/app.css`, `/app.js`, `/ui/*`, `/fonts/*` e `/docs/img/*`) com leitura `O(1)` em `:persistent_term`:

| Prioridade | Fonte (`source`) | Mecanismo de Controle | Comportamento |
|---|---|---|---|
| 1 (maior) | `env_locked` | `WALLY_FRONTEND_LOCKED=true` | Congela o estado definido no boot e bloqueia mutações via API com `409 FRONTEND_MODE_LOCKED_BY_ENV` |
| 2 | `ui_override` | `PUT /api/v1/system/ui` (`DETS` `{:system, :ui_config}`) | Liga ou desliga a console web em tempo real sem reiniciar a BEAM |
| 3 (padrão) | `env_default` | `WALLY_FRONTEND_ENABLED` / `WALLY_SERVE_UI` | Define o estado inicial da console caso não exista override persistido |

Quando desativada (modo Headless S2S, empregado por planos de controle superiores como o Aegis ADP), a console não serve assets HTML nem JavaScript: qualquer chamada às rotas visuais recebe `404 {"error": "NOT_FOUND"}`, enquanto as rotas `/api/v1/*`, `/api/v1/openapi.json`, os probes `/health` e `/metrics` e os receptores de webhooks SCM continuam ativos. Para impedir auto-bloqueio acidental ao desligar a console pela própria interface, `PUT /api/v1/system/ui` com `{"frontend_enabled": false}` exige duas provas simultâneas: confirmação explícita `confirm_headless: "HEADLESS"` (`422` se omitida) e presença verificada de um canal S2S ativo (`WALLY_ADMIN_TOKEN`, Salus S2S ou OIDC válido; do contrário, rejeita com `409 UI_DISABLE_LOCKOUT_RISK`). Toda resposta devolve o comando `reactivate_curl` pronto para restauração via terminal.

### 3.3 Topologia C: Larga Escala com Runners Dedicados e Delegação de Nodes

Para cargas intensivas de compilação, suítes pesadas de integração ou isolamento físico por zona de rede, o plano de controle roda dedicado (`WALLY_ROLE=controller`) e delega 100% da execução a uma frota de workers (`WALLY_ROLE=runner`) distribuídos em nós independentes, como `worker-node-a` (`tags: ["linux", "dedicated", "node-a"]`), `worker-node-b` (`tags: ["linux", "dedicated", "node-b"]`) e pools horizontais compartilhados (`tags: ["linux", "pool"]`).

`WallyWest.Runners` suporta dois modelos complementares de provisionamento para essa frota:

| Modelo de Provisionamento | Endpoint e Credencial | Flag `ephemeral` | Caso de Uso Ideal | Ciclo de Vida no Registro |
|---|---|---|---|---|
| Registro Estático Pinado | `POST /api/v1/runners` emite `WALLY_RUNNER_TOKEN=wally_rnr_*` único | `false` | Servidores bare-metal, VMs fixas com cache aquecido ou hardware dedicado (`node-a`, `node-b`, GPU) | Permanece registrado quando `offline` para visibilidade de falha na UI até revogação explícita (`DELETE /api/v1/runners/:id`) |
| Auto-Enrollment Elástico de Frota | `WALLY_RUNNER_BOOTSTRAP_TOKEN` chama `POST /api/v1/runners/enroll` no boot e `/deregister` no `SIGTERM` | `true` | Réplicas descartáveis em `docker compose --scale` e Kubernetes `Deployment` + `HPA` | Cada réplica recebe `runner_id` e `wally_rnr_*` próprios em memória; réplicas mortas sem leases ativos são podadas automaticamente após o TTL offline |

No registro estático, o segredo bruto `wally_rnr_<32B_base64url>` aparece apenas na resposta HTTP `201` de criação; `wally-runners.dets` armazena unicamente o digest `SHA-256` (`token_sha256`) e um prefixo visual de 12 caracteres (`token_prefix`), comparados em tempo constante a cada batimento. No auto-enrollment elástico, nenhum operador precisa pré-cadastrar `N` tokens individuais: todas as réplicas de um pool compartilham somente o `WALLY_RUNNER_BOOTSTRAP_TOKEN`, negociam identidades exclusivas na subida (evitando colisão de `runner_id` ou sobreposição de slots e `active_leases`) e removem seu registro ao receber `SIGTERM`.

---

## 4. Protocolo HTTP Pull Lease, Delegação `runs_on`, Fencing `lease_epoch` e Streaming SHA-256

Toda comunicação entre workers e controlador ocorre no sentido `Runner -> Controller` sobre HTTP/HTTPS padrão. Nenhum runner precisa de IP alcançável pelo controlador, eliminando abertura de portas de entrada em firewalls de sub-redes de build ou túneis reversos.

### 4.1 Precedência de `runs_on` e Casamento de Tags

O roteamento de afinidade avalia `runs_on` por inclusão estrita de conjuntos (`required_tags ⊆ runner.tags`) conforme a tabela de precedência abaixo:

| Nível de Declaração | Campo | Regra de Resolução |
|---|---|---|
| 1 (maior precedência) | `step.runs_on` | Sobrepõe o padrão da pipeline; permite rodar o build em `["dedicated", "node-a"]` e a verificação em `["dedicated", "node-b"]` no mesmo DAG |
| 2 (padrão da pipeline) | `pipeline.runs_on` | Aplicado automaticamente aos steps da pipeline que não definem `runs_on` próprio |
| 3 (sem restrição) | `[]` (vazio) | Qualquer runner em estado `active` com heartbeat dentro da janela de `30 s` (`runner_ttl_ms`) pode reivindicar o job |

### 4.2 Fluxo Ponta a Ponta, `JobExecutionBundle`, Fencing e Artefatos

O diagrama de sequência abaixo demonstra a delegação cruzada entre `worker-node-a` e `worker-node-b` coordenada pelo `controller`, incluindo transferência verificada de `$WALLY_ARTIFACTS` e proteção contra worker zumbi via `lease_epoch`:

```mermaid
sequenceDiagram
    participant NodeA as "worker-node-a (tags: dedicated, node-a)"
    participant Ctrl as "controller (WALLY_ROLE=controller)"
    participant NodeB as "worker-node-b (tags: dedicated, node-b)"

    NodeA->>Ctrl: POST /api/v1/runners/claim (wait_ms=15000, free_slots=4)
    Ctrl-->>NodeA: 200 OK (lease_id, lease_epoch=1, step=build, scoped_secrets)
    Note over NodeA: Executa step sob uid 1001 (wally-step-helper 04750)
    NodeA->>Ctrl: POST /api/v1/runners/leases/:id/log (lease_epoch=1, delta)
    Ctrl-->>NodeA: 200 OK
    Note over NodeA: Calcula SHA-256 e envia $WALLY_ARTIFACTS em blocos de 64 KiB
    NodeA->>Ctrl: PUT /api/v1/runners/leases/:id/artifacts/app.tar.zst (x-wally-sha256, x-wally-lease-epoch=1)
    Ctrl-->>NodeA: 200 OK (hash validado e sidecar .sha256 gravado)
    NodeA->>Ctrl: POST /api/v1/runners/leases/:id/finish (lease_epoch=1, status=succeeded)
    Ctrl-->>NodeA: 200 OK (Dispatcher libera step dependente deploy_verify)

    NodeB->>Ctrl: POST /api/v1/runners/claim (wait_ms=15000, free_slots=2)
    Ctrl-->>NodeB: 200 OK (lease_id, lease_epoch=1, step=deploy_verify, upstream_artifacts)
    NodeB->>Ctrl: GET /api/v1/runners/leases/:id/upstream-artifacts/build/app.tar.zst
    Ctrl-->>NodeB: 200 Stream binario + X-Wally-Sha256
    Note over NodeB,Ctrl: Supor particao de rede > 30s no worker-node-b
    Note over Ctrl: expire_due_leases vence TTL, incrementa epoch e reenfileira via Retry
    NodeB->>Ctrl: POST /api/v1/runners/leases/:id/log (lease_epoch=1 atrasado)
    Ctrl-->>NodeB: 409 Conflict (error=STALE_LEASE)
    Note over NodeB: mark_stale_and_kill! encerra PGID imediatamente
```

#### Menor Privilégio no `JobExecutionBundle`

No momento do `claim`, o controlador resolve variáveis parametrizadas e consulta `WallyWest.Integrations.resolve_step_secret_records/3` filtrando estritamente pelos escopos `pipelines` e `branches` daquele trigger. Apenas os segredos autorizados para aquele step viajam decifrados sobre TLS na resposta do `claim` e vivem unicamente na RAM da tarefa efêmera do worker.

#### Fencing Monotônico (`lease_epoch`)

Cada concessão de lease grava um inteiro monotônico `lease_epoch` no job e define `lease_expires_at` para `now + 30_000 ms`, renovado a cada `5 s` pelo loop de heartbeat do `Runner.Agent`. Toda escrita subsequente (`/heartbeat`, `/log`, `/artifacts/:filename`, `/finish`) valida `lease_epoch`. Se um worker congelar por pausa de VM ou queda de link e voltar após a expiração e reatribuição do job (`lease_epoch + 1`), o controlador barra qualquer mutação tardia com `409 STALE_LEASE`. Ao observar `409` (ou receber o `lease_id` na lista `cancel_leases` do heartbeat global), o `Runner.Agent` aciona `mark_stale_and_kill!/3`, marca o flag atômico de cancelamento e dispara `WallyWest.Proc.kill_by_job/2` para eliminar o grupo de processos órfão.

#### Streaming de `$WALLY_ARTIFACTS` em `64 KiB` com `SHA-256` Ponta a Ponta

Ao término do step, `Runner.Agent` inspeciona `$WALLY_ARTIFACTS` com `File.lstat/1` (rejeitando symlinks que apontem para fora da raiz efêmera e respeitando `WALLY_MAX_ARTIFACT_BYTES`, padrão `256 MiB`), computa o hash `SHA-256` em stream e abre um socket `:gen_tcp`/`:ssl` direto transmitindo o arquivo em chunks de `64 KiB` (`65.536 bytes`) com os cabeçalhos `x-wally-sha256` e `x-wally-lease-epoch`. O controlador recalcula o digest durante a ingestão, descarta divergências antes da promoção atômica do arquivo e grava o sidecar `.sha256` (replicando ambos para `WallyWest.ArtifactS3` caso habilitado).

#### Drenagem Limpa (`draining`) e Failover Automático

Alterar um runner para `state: "draining"` via `PATCH /api/v1/runners/:id` retira o nó imediatamente da fila de novos `claim`s sem interromper builds em andamento. Se o host de um worker cair sem enviar `/finish`, `WallyWest.Dispatcher.expire_due_leases/1` recolhe o lease expirado no tick seguinte, registra `RUNNER_LEASE_EXPIRED` e invoca `WallyWest.Retry.maybe_retry/2`, reencaminhando a execução para outro runner saudável compatível com `runs_on`.

### 4.3 Canal Persistente Multiplexado WebSocket (`/api/v1/runners/stream`) e Backpressure por Créditos (`v1.1`)

Para frotas elásticas com centenas ou milhares de workers conectados simultaneamente, `WallyWest.Runner.Agent` negocia primeiro um upgrade WebSocket autenticado (`GET /api/v1/runners/stream` com `Authorization: Bearer wally_rnr_*`). Caso um proxy corporativo intermediário bloqueie `Upgrade: websocket`, o agente recua de forma transparente para o loop HTTP Pull Lease descrito em `§4.2`, aplicando reconexão exponencial com jitter nas tentativas subsequentes.

```mermaid
sequenceDiagram
    participant Agt as "Runner.Agent (WALLY_ROLE=runner)"
    participant WS as "Controller /api/v1/runners/stream"
    participant Pub as "WallyWest.PubSub"

    Agt->>WS: GET /api/v1/runners/stream (Upgrade: websocket, Bearer wally_rnr_*)
    WS-->>Agt: 101 Switching Protocols + hello.ack (initial log_credits=32)
    Pub-->>WS: job.queued (runs_on=["linux","node-a"])
    WS->>Agt: push frame job.available (< 10 ms)
    Agt->>WS: frame claim.request (free_slots=4)
    WS-->>Agt: frame claim.granted (lease_id, lease_epoch=1, log_credits=32)
    loop Streaming de stdout controlado por creditos
        Agt->>WS: frame lease.log (chunk <= 16 KiB, consome 1 credito)
        WS-->>Agt: frame log.credit (grant=16 apos flush no ring buffer ETS / PubSub)
    end
    Note over WS,Agt: Cancelamento ou supersede concurrency.cancel_in_progress
    WS->>Agt: push frame lease.cancel (lease_id, lease_epoch=1)
    Note over Agt: SIGTERM -> SIGKILL imediato no PGID (< 100 ms)
```

O mecanismo de **créditos de log (`log.credit`)** garante estabilidade de memória sob carga adversarial (como um step executando `yes` em loop infinito): cada lease nasce com uma janela finita de quadros em voo; ao esgotar seus créditos locais, o `Runner.Agent` pausa a leitura do descritor de `stdout` do subprocesso POSIX (propagando *backpressure* de pipe no kernel do worker) até que o controlador drene os quadros anteriores para o ring buffer `ETS` / `LogStore` e devolva novos créditos `log.credit`. Durante rolling restarts de pods `wally-controller` em modo Cluster HA, a queda do socket WebSocket **não** interrompe steps já em execução no worker: o `Runner.Agent` reconecta contra outra réplica saudável atrás do Load Balancer L7 e retoma batimentos e entrega de `/finish` validados pelo mesmo `lease_epoch` no PostgreSQL 16.

---

## 5. Manifestos Kubernetes (`k8s/*.yaml` & `k8s/cluster-ha/*.yaml`, `PodSecurity: restricted`), `systemd` e Alertas SRE

O repositório versiona dois conjuntos de manifestos Kubernetes compatíveis com **`PodSecurity: restricted`** — `k8s/00..05-*.yaml` para o modo Single-Node Zero-SQL (`WALLY_STORAGE_DRIVER=dets`) e `k8s/cluster-ha/*.yaml` para o modo Cluster HA Stateless (`WALLY_STORAGE_DRIVER=postgres`, acompanhado de `docker-compose.cluster.yml` e `deploy/cluster/{pgbouncer.ini,nginx-ha.conf}`) — além da unidade `systemd` endurecida em `deploy/systemd/wally-west.service` e das regras Prometheus/Alertmanager em `deploy/prometheus-alerts.yml`.

### 5.1 Decisões Estruturais no Kubernetes

#### Por que `k8s/` usa `StatefulSet` (`replicas: 1`, modo `dets`) enquanto `k8s/cluster-ha/` usa `Deployment` (`replicas: 3`, modo `postgres`)

No modo padrão `WALLY_STORAGE_DRIVER=dets`, os três arquivos `DETS` (`wally-west.dets`, `wally-integrations.dets` e `wally-runners.dets`) são estruturas hash baseadas em arquivo POSIX single-writer mantidas em sincronia com tabelas `ETS` locais da BEAM. Subir duas réplicas de `WALLY_ROLE=controller` apontando para um volume compartilhado `ReadWriteMany` corromperia os ponteiros de freelists do `DETS`, enquanto duas réplicas com volumes separados sofreriam split-brain imediato de estado e `lease_epoch`. Já no modo `WALLY_STORAGE_DRIVER=postgres` (`k8s/cluster-ha/`), 100% do estado transacional vive no PostgreSQL 16 via `wally-pgbouncer` (`replicas: 2`) e o fan-out em tempo real opera via `LISTEN/NOTIFY`, permitindo escalar `wally-controller` como `Deployment` stateless (`replicas: 3`, `PodDisruptionBudget minAvailable: 2`, `topologySpreadConstraints` multi-zona e **zero `PersistentVolumeClaim`s**) pareado ao `ScaledJob` do KEDA (`k8s/cluster-ha/keda-runner-scaledjob.yaml`, `0..100` pods efêmeros `WALLY_RUNNER_ONCE=true`).

Por esse motivo, o controlador roda sempre como `StatefulSet` com `replicas: 1`, identidade de rede estável e um `PersistentVolumeClaim` `ReadWriteOnce` rápido (SSD/NVMe de bloco local ou cloud) montado em `/app/tmp` com `fsGroup: 1000`. Como o controlador não compila código nem executa containers de pipeline (`scheduler_slots = 0`), um único pod BEAM sustenta milhares de conexões HTTP/SSE concorrentes e centenas de runners em polling com frações de vCPU. Combinando `WALLY_TIERED_STORAGE_ENABLED=true` (`WALLY_TIERED_STORAGE_LOCKED=true`) e `WALLY_ARTIFACT_S3_*` apontando para um endpoint S3 ou MinIO interno (`https://s3.exemplo.interno`), até `5.000` pipelines × `20` runs (`500.000` jobs) ocupam apenas `~250 MB` no `DETS` do PVC `ReadWriteOnce`, enquanto artefatos binários, logs `.log.gz` e arquivos frios `archive/{runs,audit}/*.jsonl.gz` são replicados automaticamente via SigV4 para o object storage.

#### Por que os Runners Dedicados são `Deployment` + `HPA` Stateless (`replicas: N`)

Ao contrário do controlador, pods com `WALLY_ROLE=runner` são inteiramente descartáveis. Eles não expõem `Service`, não abrem `DETS` e utilizam apenas um volume `emptyDir` montado em `/tmp` para checkouts Git efêmeros, diretórios de artefatos em trânsito e o arquivo de prontidão `/tmp/wally-ertstmp/runner.ready`.

A separação criptográfica entre plano de controle e workers é garantida via `Secret`s distintos: os `Deployment`s de runner montam exclusivamente `wally-runner-bootstrap` (contendo `WALLY_RUNNER_BOOTSTRAP_TOKEN`). `WALLY_MASTER_KEY` e `WALLY_ADMIN_TOKEN` existem apenas em `wally-controller-secrets`, impedindo que um eventual escape em pod de build alcance a chave-mestra do cofre. Cada classe física de máquina do cluster Kubernetes (como nós `wally.io/pool=worker-node-a` dedicados a CPU, nós `wally.io/pool=worker-node-b` de memória elevada ou nós com GPU) recebe seu próprio `Deployment` com `nodeSelector`, `tolerations` e `WALLY_RUNNER_TAGS` correspondentes.

No contexto de segurança Linux dos manifestos oficiais em `k8s/` (`pod-security.kubernetes.io/enforce: restricted`), tanto `wally-controller` (`k8s/02-controller-statefulset.yaml`) quanto `wally-runner` (`k8s/04-runner-deployment.yaml`) rodam com `runAsNonRoot: true`, `runAsUser: 1000`, `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, `capabilities.drop: ["ALL"]` e `seccompProfile.type: RuntimeDefault`. Nos pods efêmeros de runner sob perfil `restricted`, `WALLY_STEP_USER=""` e `WALLY_OCI_RUNTIME="none"` delegam o isolamento ao próprio sandbox efêmero do Pod Kubernetes (`emptyDir` dedicados em `/var/run/wally-work`, `/app/tmp` e `/tmp`). Caso o cluster utilize um node pool privilegiado/baseline que exija isolamento multi-usuário intra-Pod via `wally-step-helper` (`uid 1000 -> 1001`), pode-se opcionalmente habilitar `WALLY_STEP_USER=wally-step` com `allowPrivilegeEscalation: true` e `capabilities.add: ["SETUID", "SETGID", "KILL", "CHOWN"]` (`CapBnd = 0xe1`).

As probes `readinessProbe` e `livenessProbe` validam `test -f /tmp/wally-ertstmp/runner.ready`, atualizado a cada batimento bem-sucedido e removido em `Runner.Agent.terminate/2` junto da chamada `POST /api/v1/runners/deregister`. O parâmetro `terminationGracePeriodSeconds` deve superar `WALLY_MAX_STEP_TIMEOUT` (por exemplo, `3660` segundos para steps de até `3600` segundos) a fim de preservar jobs em voo durante eventos de scale-down do `HorizontalPodAutoscaler`.

#### Estratégias Seguras para Steps com `image:` (Containers OCI) no Kubernetes

Montar `/var/run/docker.sock` do nó Kubernetes dentro de pods de CI equivale a conceder root irrestrito sobre o host e não deve ser utilizado. Existem três opções seguras quando o ambiente alvo é Kubernetes:

| Opção | Configuração no Runner | Perfil de Segurança e Operação |
|---|---|---|
| 1. Execução POSIX Nativa (`wally-step`) sem OCI interno | `WALLY_OCI_RUNTIME=none` e imagens de runner com toolchains pré-instaladas por pool (Elixir/OTP, Rust ou C11) | Máxima segurança e zero overhead de container aninhado; isolamento garantido por `uid 1001` + `PR_SET_NO_NEW_PRIVS` + limites cgroup do Pod K8s |
| 2. Sidecar / Runtime Podman Rootless | `WALLY_OCI_RUNTIME=/usr/bin/podman` com `/dev/fuse` e namespace de usuário rootless dedicado | Suporta steps declarativos `image:` e `services:` dentro do Pod sem expor o runtime CRI do nó hospedeiro |
| 3. Runners Externos Dedicados em VMs Linux | VMs isoladas fora do K8s com Podman/Docker local e `WALLY_CONTROLLER_URL=https://wally.exemplo.interno` | Isola builds OCI pesados e `network: "egress"` em hypervisor próprio, mantendo o controlador protegido dentro do Kubernetes |

### 5.2 Manifestos Aplicáveis (`k8s/*.yaml`) e Blueprint Multi-Pool

Os manifestos canônicos prontos para `kubectl apply` sob política `PodSecurity: restricted` estão versionados em `k8s/00-namespace.yaml`, `k8s/01-secrets.example.yaml`, `k8s/02-controller-statefulset.yaml`, `k8s/03-service.yaml`, `k8s/04-runner-deployment.yaml` e `k8s/05-runner-hpa.yaml` (acompanhados da unidade `deploy/systemd/wally-west.service` e de `deploy/prometheus-alerts.yml` para hosts Linux / LXC). O exemplo expandido abaixo ilustra como desdobrar múltiplos node pools dedicados (`worker-node-a` e `worker-node-b`) no namespace `wally-system`.

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: wally-system
  labels:
    app.kubernetes.io/part-of: wally-west
---
# Segredos exclusivos do Control Plane (NUNCA montados nos pods de Runner)
apiVersion: v1
kind: Secret
metadata:
  name: wally-controller-secrets
  namespace: wally-system
type: Opaque
stringData:
  WALLY_MASTER_KEY: "trocar-por-32-bytes-hex-gerados-via-openssl-rand-hex-32"
  WALLY_ADMIN_TOKEN: "trocar-por-token-break-glass-admin-de-alta-entropia"
  WALLY_RUNNER_BOOTSTRAP_TOKEN: "trocar-por-token-bootstrap-compartilhado-com-frota"
  WALLY_ARTIFACT_S3_ACCESS_KEY: "wally-artifacts-rw"
  WALLY_ARTIFACT_S3_SECRET_KEY: "trocar-por-chave-secreta-s3-minio"
---
# Segredo minimo da Frota de Runners (zero acesso a WALLY_MASTER_KEY)
apiVersion: v1
kind: Secret
metadata:
  name: wally-runner-bootstrap
  namespace: wally-system
type: Opaque
stringData:
  WALLY_RUNNER_BOOTSTRAP_TOKEN: "trocar-por-token-bootstrap-compartilhado-com-frota"
---
apiVersion: v1
kind: Service
metadata:
  name: wally-controller
  namespace: wally-system
  labels:
    app.kubernetes.io/name: wally-west
    app.kubernetes.io/component: controller
spec:
  type: ClusterIP
  selector:
    app.kubernetes.io/name: wally-west
    app.kubernetes.io/component: controller
  ports:
    - name: http
      port: 8390
      targetPort: 8390
      protocol: TCP
---
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: wally-controller
  namespace: wally-system
  labels:
    app.kubernetes.io/name: wally-west
    app.kubernetes.io/component: controller
spec:
  serviceName: wally-controller
  replicas: 1
  selector:
    matchLabels:
      app.kubernetes.io/name: wally-west
      app.kubernetes.io/component: controller
  template:
    metadata:
      labels:
        app.kubernetes.io/name: wally-west
        app.kubernetes.io/component: controller
    spec:
      terminationGracePeriodSeconds: 30
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
        runAsGroup: 1000
        fsGroup: 1000
        seccompProfile:
          type: RuntimeDefault
      containers:
        - name: controller
          image: registry.exemplo.interno/platform/wally-west:0.9.0
          imagePullPolicy: IfNotPresent
          ports:
            - name: http
              containerPort: 8390
              protocol: TCP
          env:
            - name: WALLY_ROLE
              value: "controller"
            - name: WALLY_BIND_HOST
              value: "0.0.0.0"
            - name: WALLY_HTTP_PORT
              value: "8390"
            - name: WALLY_FRONTEND_ENABLED
              value: "true"
            - name: WALLY_STORE_PATH
              value: "/app/tmp/wally-west.dets"
            - name: WALLY_INTEGRATIONS_STORE_PATH
              value: "/app/tmp/wally-integrations.dets"
            - name: WALLY_RUNNERS_STORE_PATH
              value: "/app/tmp/wally-runners.dets"
            - name: WALLY_TIERED_STORAGE_ENABLED
              value: "true"
            - name: WALLY_TIERED_STORAGE_LOCKED
              value: "true"
            - name: WALLY_DEFAULT_PIPELINE_KEEP_RUNS
              value: "20"
            - name: WALLY_ARTIFACT_S3_ENDPOINT
              value: "https://s3.exemplo.interno"
            - name: WALLY_ARTIFACT_S3_BUCKET
              value: "wally-artifacts"
            - name: WALLY_ARTIFACT_S3_REGION
              value: "us-east-1"
          envFrom:
            - secretRef:
                name: wally-controller-secrets
          resources:
            requests:
              cpu: "250m"
              memory: "256Mi"
            limits:
              cpu: "1000m"
              memory: "1Gi"
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities:
              drop:
                - ALL
          readinessProbe:
            httpGet:
              path: /ready
              port: http
            initialDelaySeconds: 5
            periodSeconds: 10
            timeoutSeconds: 3
          livenessProbe:
            httpGet:
              path: /health
              port: http
            initialDelaySeconds: 15
            periodSeconds: 20
            timeoutSeconds: 3
          volumeMounts:
            - name: controller-data
              mountPath: /app/tmp
            - name: ertstmp
              mountPath: /tmp
      volumes:
        - name: ertstmp
          emptyDir:
            sizeLimit: 256Mi
  volumeClaimTemplates:
    - metadata:
        name: controller-data
      spec:
        accessModes:
          - ReadWriteOnce
        resources:
          requests:
            storage: 20Gi
---
# Pool Dedicado A: worker-node-a (afinidade runs_on: ["dedicated", "node-a"])
apiVersion: apps/v1
kind: Deployment
metadata:
  name: wally-runner-node-a
  namespace: wally-system
  labels:
    app.kubernetes.io/name: wally-west
    app.kubernetes.io/component: runner
    wally.io/pool: worker-node-a
spec:
  replicas: 2
  selector:
    matchLabels:
      app.kubernetes.io/name: wally-west
      app.kubernetes.io/component: runner
      wally.io/pool: worker-node-a
  template:
    metadata:
      labels:
        app.kubernetes.io/name: wally-west
        app.kubernetes.io/component: runner
        wally.io/pool: worker-node-a
    spec:
      terminationGracePeriodSeconds: 3660
      nodeSelector:
        wally.io/pool: worker-node-a
      tolerations:
        - key: "wally.io/dedicated"
          operator: "Equal"
          value: "worker-node-a"
          effect: "NoSchedule"
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
        runAsGroup: 1000
        fsGroup: 1000
        seccompProfile:
          type: RuntimeDefault
      containers:
        - name: runner
          image: registry.exemplo.interno/platform/wally-west:0.9.0
          imagePullPolicy: IfNotPresent
          env:
            - name: WALLY_ROLE
              value: "runner"
            - name: WALLY_CONTROLLER_URL
              value: "http://wally-controller.wally-system.svc.cluster.local:8390"
            - name: WALLY_RUNNER_TAGS
              value: "linux,dedicated,node-a"
            - name: WALLY_SCHEDULER_SLOTS
              value: "4"
            - name: WALLY_MAX_STEP_TIMEOUT
              value: "3600"
            - name: WALLY_OCI_RUNTIME
              value: "none"
            - name: WALLY_RUNNER_BOOTSTRAP_TOKEN
              valueFrom:
                secretKeyRef:
                  name: wally-runner-bootstrap
                  key: WALLY_RUNNER_BOOTSTRAP_TOKEN
          resources:
            requests:
              cpu: "1000m"
              memory: "1Gi"
            limits:
              cpu: "4000m"
              memory: "4Gi"
          securityContext:
            # Exigido apenas no runner para o helper 04750 trocar uid 1000 -> 1001
            # e aplicar PR_SET_NO_NEW_PRIVS=1 antes do step (CapBnd = 0xe1).
            allowPrivilegeEscalation: true
            capabilities:
              drop:
                - ALL
              add:
                - SETUID
                - SETGID
                - KILL
                - CHOWN
          readinessProbe:
            exec:
              command:
                - test
                - -f
                - /tmp/wally-ertstmp/runner.ready
            initialDelaySeconds: 5
            periodSeconds: 10
            timeoutSeconds: 2
          livenessProbe:
            exec:
              command:
                - test
                - -f
                - /tmp/wally-ertstmp/runner.ready
            initialDelaySeconds: 20
            periodSeconds: 30
            timeoutSeconds: 2
          volumeMounts:
            - name: workspace-tmp
              mountPath: /tmp
      volumes:
        - name: workspace-tmp
          emptyDir:
            sizeLimit: 10Gi
---
# Pool Dedicado B: worker-node-b (afinidade runs_on: ["dedicated", "node-b"])
apiVersion: apps/v1
kind: Deployment
metadata:
  name: wally-runner-node-b
  namespace: wally-system
  labels:
    app.kubernetes.io/name: wally-west
    app.kubernetes.io/component: runner
    wally.io/pool: worker-node-b
spec:
  replicas: 2
  selector:
    matchLabels:
      app.kubernetes.io/name: wally-west
      app.kubernetes.io/component: runner
      wally.io/pool: worker-node-b
  template:
    metadata:
      labels:
        app.kubernetes.io/name: wally-west
        app.kubernetes.io/component: runner
        wally.io/pool: worker-node-b
    spec:
      terminationGracePeriodSeconds: 3660
      nodeSelector:
        wally.io/pool: worker-node-b
      tolerations:
        - key: "wally.io/dedicated"
          operator: "Equal"
          value: "worker-node-b"
          effect: "NoSchedule"
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
        runAsGroup: 1000
        fsGroup: 1000
        seccompProfile:
          type: RuntimeDefault
      containers:
        - name: runner
          image: registry.exemplo.interno/platform/wally-west:0.9.0
          imagePullPolicy: IfNotPresent
          env:
            - name: WALLY_ROLE
              value: "runner"
            - name: WALLY_CONTROLLER_URL
              value: "http://wally-controller.wally-system.svc.cluster.local:8390"
            - name: WALLY_RUNNER_TAGS
              value: "linux,dedicated,node-b"
            - name: WALLY_SCHEDULER_SLOTS
              value: "4"
            - name: WALLY_MAX_STEP_TIMEOUT
              value: "3600"
            - name: WALLY_OCI_RUNTIME
              value: "none"
            - name: WALLY_RUNNER_BOOTSTRAP_TOKEN
              valueFrom:
                secretKeyRef:
                  name: wally-runner-bootstrap
                  key: WALLY_RUNNER_BOOTSTRAP_TOKEN
          resources:
            requests:
              cpu: "1000m"
              memory: "1Gi"
            limits:
              cpu: "4000m"
              memory: "4Gi"
          securityContext:
            allowPrivilegeEscalation: true
            capabilities:
              drop:
                - ALL
              add:
                - SETUID
                - SETGID
                - KILL
                - CHOWN
          readinessProbe:
            exec:
              command:
                - test
                - -f
                - /tmp/wally-ertstmp/runner.ready
            initialDelaySeconds: 5
            periodSeconds: 10
            timeoutSeconds: 2
          livenessProbe:
            exec:
              command:
                - test
                - -f
                - /tmp/wally-ertstmp/runner.ready
            initialDelaySeconds: 20
            periodSeconds: 30
            timeoutSeconds: 2
          volumeMounts:
            - name: workspace-tmp
              mountPath: /tmp
      volumes:
        - name: workspace-tmp
          emptyDir:
            sizeLimit: 10Gi
---
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: wally-runner-node-a-hpa
  namespace: wally-system
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: wally-runner-node-a
  minReplicas: 2
  maxReplicas: 12
  behavior:
    scaleDown:
      stabilizationWindowSeconds: 300
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 70
```
