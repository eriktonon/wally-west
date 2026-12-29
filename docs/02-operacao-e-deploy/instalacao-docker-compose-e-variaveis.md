---
title: "Instalação com Docker Compose e Variáveis de Ambiente"
slug: "instalacao-docker-compose-e-variaveis"
sidebar_position: 1
category: "operacao-e-deploy"
order: 1
version: "0.9.0"
---

# Instalação com Docker Compose e Variáveis de Ambiente

A distribuição oficial do Wally West (`v0.9.0`) empacota uma release Elixir/OTP multi-stage sobre Alpine Linux 3.21 (`tini` como PID 1, runtime não-root `wally` `uid 1000`, executor isolado `wally-step` `uid 1001` e toolchain completa de CI com `bash`, `git`, `openssh-client` `ssh`, `curl`, `jq`, Node.js 22 LTS `node` + `npm`, `tar`, `openssl`, `docker` CLI e a CLI oficial `/usr/local/bin/wally`). Dois volumes segregados separam o estado persistente (`wally_west_data:/app/tmp` em `0700` para os três arquivos `DETS` e o cofre) dos diretórios efêmeros de execução (`wally_west_work:/var/run/wally-work`).

## Subida Passo a Passo em Produção

Copie o modelo `.env.example` na raiz do projeto, gere segredos aleatórios de 256 bits (`64` caracteres hexadecimais) para `WALLY_MASTER_KEY` e `WALLY_ADMIN_TOKEN`, restrinja a permissão do arquivo `.env` e construa o serviço:

```bash
cp .env.example .env
MASTER_KEY="$(openssl rand -hex 32)"
ADMIN_TOKEN="$(openssl rand -hex 32)"

awk -v mk="$MASTER_KEY" -v at="$ADMIN_TOKEN" '
  /^WALLY_MASTER_KEY=/ { print "WALLY_MASTER_KEY=" mk; next }
  /^WALLY_ADMIN_TOKEN=/ { print "WALLY_ADMIN_TOKEN=" at; next }
  { print }
' .env > .env.tmp && mv .env.tmp .env
chmod 600 .env

docker compose up -d --build
```

> [!CAUTION]
> Em `MIX_ENV=prod`, o processo aborta imediatamente na inicialização (`config/runtime.exs`) se `WALLY_MASTER_KEY` estiver ausente ou tiver menos de `16` bytes. Guarde uma cópia dessa chave em cofre corporativo externo: sem ela, os tokens gravados em `wally-integrations.dets` não poderão ser decifrados em caso de migração de host.

Confirme a disponibilidade e a prontidão fail-closed das três tabelas `DETS` consultando `/health`, `/ready` ou `./bin/wally status`:

```bash
curl -fsS http://127.0.0.1:8390/health
curl -fsS http://127.0.0.1:8390/ready
./bin/wally status
```

```json
{
  "connectors": {
    "azuredevops": "open",
    "bitbucket": "open",
    "github": "open",
    "gitlab": "open"
  },
  "dets_ok": true,
  "fleet_busy_slots": 0,
  "fleet_slots": 8,
  "notifications_configured": false,
  "oci_runtime": "none",
  "queue": "ets",
  "redis": false,
  "role": "all",
  "runners_online": 1,
  "s3_enabled": false,
  "scheduler_slots": 8,
  "serve_ui": true,
  "service": "wally-west",
  "status": "ok",
  "storage_mode": "inline",
  "storage_recommended": false,
  "ui_mode": "standalone",
  "version": "0.9.0"
}
```

### Executando Steps OCI (`"image": "alpine:3.21"`) no Docker Compose (`oci-dind`)

Para rodar steps isolados em containers OCI dentro do Docker Compose sem expor `/var/run/docker.sock` do host, ative o perfil sidecar `oci-dind` em um único comando:

```bash
WALLY_DOCKER_HOST=tcp://wally-dind:2376 WALLY_DOCKER_TLS_VERIFY=1 docker compose --profile oci-dind up -d --build
```

O sidecar `wally-dind` opera com mTLS (`:2376`, certificados de cliente `0700` restritos ao `uid 1000` `wally`) e compartilha apenas o volume de workspaces efêmeros `wally_west_work:/var/run/wally-work` (`WALLY_WORK_DIR`), mantendo `/app/tmp` (`0700`, cofre `DETS`) inacessível ao daemon de containers e sem publicar portas no host. Em VMs ou servidores bare-metal com `systemd`, basta instalar `podman` (rootless) ou `docker` localmente; caso opte por montar o socket do host (DooD), defina `WALLY_HOST_WORK_DIR` apontando para o caminho equivalente no host.

> [!TIP]
> Precisa operar totalmente **Sem o Salus**, isolar o plano de controle com workers dedicados (`worker-node-a` e `worker-node-b`) ou implantar em Kubernetes? Consulte as receitas passo a passo em [Topologias de Operação: OneAll, Sem o Salus, Runners Dedicados e Kubernetes](#/docs/topologias-oneall-sem-salus-runners-e-kubernetes).

## Console Web Ativável e Modo Headless (`WALLY_FRONTEND_ENABLED` / `/api/v1/system/ui`)

Para operar o Wally West exclusivamente como motor programático de pipelines por trás de uma plataforma interna de desenvolvedores (como o Aegis ADP BFF) ou automação S2S, desligue a console embarcada usando a variável canônica `WALLY_FRONTEND_ENABLED=false` (o alias `WALLY_SERVE_UI` continua aceito com o mesmo efeito). Quando quiser impedir qualquer reativação por API ou tela, fixe `WALLY_FRONTEND_LOCKED=true`:

```dotenv
WALLY_FRONTEND_ENABLED=false
WALLY_FRONTEND_LOCKED=true
WALLY_COOKIE_AUTH_ENABLED=false
WALLY_CORS_ORIGINS=https://adp.exemplo.interno
WALLY_ADMIN_TOKEN=<hex-64-gerado-com-openssl>
WALLY_METRICS_TOKEN=<hex-64-dedicado-ao-prometheus>

# Opcional: federação via ambiente com Salus IAM (também configurável no cofre /api/v1/integrations/iam)
WALLY_SALUS_ISSUER_URL=https://salus.exemplo.interno/t/plataforma
WALLY_SALUS_AUDIENCE=wally-west-api
WALLY_SALUS_CLIENT_ID=wally-west-s2s
WALLY_SALUS_CLIENT_SECRET=<segredo-s2s-salus>
WALLY_SALUS_REQUIRED=true
```

Com a console desligada, `/`, `/app.js`, `/app.css`, `/ui/*`, `/fonts/*` e `/docs/img/*` respondem `404` em JSON (`{"error": "NOT_FOUND"}`), sem exigir assets estáticos no disco, enquanto `GET /health` reporta `"serve_ui": false` e `"ui_mode": "headless"`. Toda a superfície `/api/v1/*`, `/api/v1/openapi.json` (OpenAPI `3.1.0`), stream SSE `/api/v1/events`, `/metrics`, rotas de runners `/api/v1/runners*` e webhooks `/api/v1/webhooks/:provider` permanece ativa via Bearer Token (`WALLY_ADMIN_TOKEN`, Salus IAM ou OIDC/JWKS), sem falsos-positivos `Origin != Host` atrás de proxies BFF.

Quando `WALLY_FRONTEND_LOCKED` não está ativo (`locked: false`), administradores com `:iam_admin` ou `:vault_manage` também podem alternar a console em tempo de execução sem reiniciar o processo BEAM por meio de `GET /api/v1/system/ui` e `PUT /api/v1/system/ui` (persistindo o override `{:system, :ui_config}` no DETS do cofre e em `:persistent_term`).

Para impedir que o operador tranque a si mesmo fora da instância, desligar a interface em runtime exige duas travas simultâneas: o nó precisa ter recuperação S2S pronta (`s2s_ready: true`, isto é, `WALLY_ADMIN_TOKEN` definido, cliente S2S Salus ativo, provedor OIDC configurado ou chamada já autenticada via Bearer), caso contrário a rota nega a mudança com `409 UI_DISABLE_LOCKOUT_RISK`; além disso, o payload deve confirmar explicitamente `"confirm_headless": "HEADLESS"`. Se `WALLY_FRONTEND_LOCKED=true` estiver definido no ambiente, qualquer `PUT /api/v1/system/ui` é recusado com `409 FRONTEND_MODE_LOCKED_BY_ENV`:

```bash
## 1. Consultar estado atual da console, origem (env_locked | ui_override | env_default) e prontidão S2S
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/system/ui

## 2. Desligar a console e sessões por cookie em runtime (exige s2s_ready=true e confirm_headless="HEADLESS")
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/system/ui \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "frontend_enabled": false,
    "confirm_headless": "HEADLESS",
    "disable_cookie_auth": true
  }'

## 3. Reativar a console web sob demanda via Bearer API (comando também devolvido em reactivate_curl)
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/system/ui \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"frontend_enabled": true}'

## 4. Baixar a especificação OpenAPI 3.1.0 para registro no portal ADP
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/openapi.json | jq '.openapi, .info.version'
```

## Capabilities Linux e Política `no-new-privileges`

O `docker-compose.yml` oficial remove todas as capabilities do kernel (`cap_drop: [ALL]`) e concede exclusivamente `SETUID`, `SETGID`, `KILL` e `CHOWN`, combinadas com `security_opt: ["no-new-privileges:false"]`.

Essa combinação existe por um motivo técnico preciso. O motor HTTP e a VM BEAM iniciam sem privilégios como `USER wally` (`uid 1000`). Para executar cada step shell sob outro usuário (`wally-step`, `uid 1001`) e transferir arquivos efêmeros `0600` de segredos `file`/`ssh_key` sem conceder `DAC_OVERRIDE` nem `FOWNER` ao container, o motor invoca o único binário `04750` (`root:wally`) presente na imagem: `/usr/local/bin/wally-step-helper` (todos os demais binários `setuid`/`setgid` do Alpine são removidos no build).

Se o daemon Docker do host impuser `no-new-privileges:true` globalmente, o kernel Linux ignora o bit `04750` do helper, fazendo a verificação `geteuid() == 0` falhar de forma segura (`STEP_ISOLATION_UNAVAILABLE`). Manter `no-new-privileges:false` no nível do container permite a transição `1000 -> helper -> 1001`, e o próprio helper C executa `prctl(PR_SET_NO_NEW_PRIVS, 1)` de modo irreversível imediatamente antes do `execl("/bin/sh", ...)`. Quando você utiliza steps baseados em container OCI (`image:`) em um host equipado com Podman ou Docker, cada container de step também sobe explicitamente com `--cap-drop=ALL` e `--security-opt=no-new-privileges`.

## Referência Completa de Variáveis de Ambiente

| Variável | Padrão | Escopo e Comportamento |
| :--- | :--- | :--- |
| `WALLY_MASTER_KEY` | Obrigatória em `:prod` | Semente criptográfica (`>= 16` bytes; recomendado `32` bytes hex) usada pelo `HKDF-SHA256` para derivar a chave `AES-256-GCM` do cofre. |
| `WALLY_MASTER_KEY_PREVIOUS` | Vazio | Chave mestra anterior opcional para rotação sem downtime do cofre via `POST /api/v1/system/vault/rekey` (limpe após concluir o rekey). |
| `WALLY_ADMIN_TOKEN` | Vazio | Credencial *break-glass* local (`Authorization: Bearer <token>`) válida em qualquer modo de IAM. Quando vazia e sem IAM `required`, aceita administração apenas de loopback e redes privadas RFC1918/ULA (rejeitando `X-Forwarded-For` / `X-Real-IP` públicos com `401`). |
| `WALLY_ROLE` | `all` | Papel topológico do processo BEAM: `all` (controlador + executor embutido), `controller` (apenas API/fila/leases) ou `runner` (agente remoto HTTP Pull). |
| `WALLY_CONTROLLER_URL` | Vazio | URL base do controlador central usada quando `WALLY_ROLE=runner` (ex.: `https://wally.exemplo.interno`). |
| `WALLY_RUNNER_NAME` | Hostname do nó | Nome lógico anunciado pelo agente `WALLY_ROLE=runner` no registro ou auto-enrollment (ex.: `worker-node-a`). |
| `WALLY_RUNNER_TOKEN` | Vazio | Token estático `wally_rnr_*` emitido por `POST /api/v1/runners` para autenticação S2S (`ephemeral: false`). |
| `WALLY_RUNNER_BOOTSTRAP_TOKEN` | Vazio | Segredo compartilhado (`>= 16` bytes) que habilita `POST /api/v1/runners/enroll` (`ephemeral: true`) em pools Compose `--scale` ou Pods Kubernetes. |
| `WALLY_RUNNER_TAGS` | Vazio | Tags `runs_on` separadas por vírgula anunciadas pelo executor embutido ou remoto (ex.: `linux,dedicated,node-a`). |
| `WALLY_HOST_BIND` | `127.0.0.1` | Interface do host Docker onde o Compose publica a porta HTTP. |
| `WALLY_HOST_PORT` | `8390` | Porta TCP publicada no host Docker pelo `docker-compose.yml`. |
| `WALLY_BIND_HOST` | `0.0.0.0` | Literal IPv4 ou IPv6 escutado internamente pelo servidor `Bandit`. |
| `WALLY_HTTP_PORT` | `8390` | Porta HTTP interna escutada pelo `Bandit` e verificada pelo `HEALTHCHECK`. |
| `WALLY_FRONTEND_ENABLED` | `true` | Variável canônica que ativa (`true`, `ui_mode: "standalone"`) ou desativa (`false`, `ui_mode: "headless"`) as rotas da console (`/`, `/app.js`, `/app.css`, `/ui/*`, `/fonts/*` e `/docs/img/*`). |
| `WALLY_FRONTEND_LOCKED` | `false` | Quando `true`, trava o estado da console definido no ambiente (`source: "env_locked"`) e bloqueia alterações via `PUT /api/v1/system/ui` com `409 FRONTEND_MODE_LOCKED_BY_ENV`. |
| `WALLY_SERVE_UI` | `true` | Alias retrocompatível para `WALLY_FRONTEND_ENABLED` quando esta não estiver definida. |
| `WALLY_COOKIE_AUTH_ENABLED` | `true` | Quando `false`, desativa cookies de sessão (`wally_salus_sid`, respondendo `403 HEADLESS_S2S_ONLY` em `/api/v1/auth/login`) e exige `Authorization: Bearer`. |
| `WALLY_CORS_ORIGINS` | Vazio (same-origin) | Lista separada por vírgulas de origens externas autorizadas (ex.: `https://adp.exemplo.interno`) para preflight `OPTIONS` e cabeçalhos CORS em `/api/v1/*`. |
| `WALLY_MCP_MODE` | `full` | Anel operacional padrão do servidor MCP (`full` habilita `14/14` tools; `author_only` habilita `11/14`; `read_only` restringe a `10/14` tools de observabilidade, RCA e lint sem persistência). Consulte [Servidor MCP para LLMs](#/docs/servidor-mcp-controle-llms). |
| `WALLY_MCP_MODE_LOCKED` | `false` | Quando `true`, trava `WALLY_MCP_MODE` pelo ambiente (`source: "env_locked"`) e bloqueia alterações em runtime via `PUT /api/v1/mcp/config` com `409 MCP_MODE_LOCKED_BY_ENV`. |
| `WALLY_PLUGIN_ALLOW_TRUSTED` | `0` | **Desligado por padrão.** Quando `1`, permite conceder isolamento `trusted` no `enable` (exigindo ainda `confirm_id` e `consent_text_sha256`); sem ele, retorna `403 trusted_disabled_by_operator`. |
| `WALLY_PLUGIN_ALLOW_PRIVATE_BACKENDS` | `true` | Permite destinos RFC 1918 / ULA em `backend.url` de plugins do SDK **somente** com `backend_ack` válido no `enable`; `false` bloqueia qualquer IP privado. |
| `WALLY_PLUGIN_BACKEND_ALLOW` | Vazio | Lista `cidr[:porta]\|host[:porta]` para backends do SDK de Plugins; quando definida, atua como allowlist obrigatória. |
| `WALLY_PLUGIN_ALLOW_LOOPBACK` | `0` | Permite `127.0.0.1`/`::1` em `backend.url` de plugins apenas para desenvolvimento local. |
| `WALLY_PLUGIN_DENY_PORTS` | Vazio | Portas TCP extras negadas para backends de plugins além da lista fixa de portas de infraestrutura (`22`, `2375/2376`, `5432`, `6333/6334`, `6379`, `8006`, `8460..8463`, etc.). |
| `WALLY_PLUGIN_STS_ROTATE_DAYS` | `30` | Intervalo em dias (`1..365`) para rotação automática da chave Ed25519 do STS interno de plugins. |
| `WALLY_PLUGINS_INSTALL_ENABLED` | `1` | Quando `0`, bloqueia instalações em `POST /api/v1/plugin-packages` e `POST /api/v1/plugin-packages/catalog/:id/install` (`403 install_disabled_by_operator`). |
| `WALLY_PLUGINS_DISABLED` | `0` | Quando `1`, desliga completamente o SDK de Plugins em Camadas (registry/catálogo vazios e gateway `/api/v1/x/*` respondendo `404`). |
| `WALLY_SEED_BUNDLED_PLUGINS` | Automático no 1º boot | Semeia os 3 pacotes nativos `priv/bundled-plugins/*.tgz` (`artifact-inspector`, `dora-delivery` e `finops-estimator`) em estado `disabled` quando `plugins.json` ainda não existe (`0`/`false` desativa a semeadura automática). |
| `WALLY_BACKUP_PLUGIN_PACKAGES` | `true` | Quando `false`, omite `plugin-packages/*.tgz` do hot-backup `.tgz`, preservando apenas o estado `plugins.json` (sem `webhook_secret`). |
| `WALLY_PUBLIC_ORIGIN` | Vazio | Origem pública do Wally West (ex.: `https://wally.exemplo.interno`); restringe o CSP do `shell.html` dos plugins por origem+caminho. |
| `WALLY_TRUSTED_PROXIES` | Vazio | Lista de CIDRs confiáveis cujo `X-Forwarded-For` é aceito no gateway de plugins (caso contrário usa `conn.remote_ip`). |
| `WALLY_METRICS_TOKEN` | Vazio | Bearer token opcional dedicado exigido em `GET /metrics` quando configurado, isolando a credencial do Prometheus do `WALLY_ADMIN_TOKEN`. |
| `WALLY_SCM_POLL_SECONDS` | `25` | Intervalo em segundos do watcher outbound `WallyWest.ScmPoller` (mínimo efetivo `5` s; `0`, `false`, `off` ou `no` desativa), monitorando branches de pipelines GitHub/GitLab via `If-None-Match` (`ETag` -> `304 Not Modified`, zero consumo de rate-limit no GitHub em ticks ociosos) para operação GitOps atrás de LAN privada/NAT sem abrir portas inbound. |
| `WALLY_STEP_USER` | `wally-step` | Usuário POSIX dedicado para execução de comandos no modo `exec` (`uid 1001` na imagem oficial; vazio `""` nos runners Kubernetes `PodSecurity: restricted`). |
| `WALLY_OCI_RUNTIME` | `auto` | Seleciona o binário de containers (`auto`, `none` ou caminho explícito como `/usr/bin/podman` ou `/usr/bin/docker`), interpolado nativamente no `docker-compose.yml`. |
| `WALLY_DOCKER_HOST` | Vazio | Endpoint Docker remoto mTLS injetado como `DOCKER_HOST` no container (ex.: `tcp://wally-dind:2376` com `WALLY_DOCKER_TLS_VERIFY=1` em `--profile oci-dind`). |
| `WALLY_WORK_DIR` | `/var/run/wally-work` | Diretório efêmero de workspaces de steps e segredos em arquivo, fisicamente separado de `/app/tmp` (`0700` DETS). |
| `WALLY_HOST_WORK_DIR` | Vazio | Caminho equivalente no host apenas quando o socket Docker do host é montado diretamente (DooD). |
| `WALLY_EGRESS_ALLOWLIST` | Vazio (fail-closed) | Hosts separados por vírgula, sem esquema, para steps `image` com `network: "egress"`. IP só entra se estiver literal na lista. Não coloque a LAN. |
| `WALLY_SCHEDULER_SLOTS` | Núcleos online | Quantidade máxima de steps executando simultaneamente (`System.schedulers_online()` quando omitido). |
| `WALLY_MAX_LOG_BYTES` | `1048576` (`1 MiB`) | Teto global de bytes por log de job, truncado em fronteira válida UTF-8 com sufixo `[log truncado]`. O step pode declarar `max_log_bytes` até este teto. |
| `WALLY_MAX_ARTIFACT_BYTES` | `268435456` (`256 MiB`) | Teto de bytes por artefato enviado em streaming por runners remotos (`413 ARTIFACT_TOO_LARGE` se excedido). |
| `WALLY_MAX_STEP_TIMEOUT` | `3600` | Teto de `timeout_seconds`. Ausente, inválido, `< 3600` ou `> 86400` mantém `3600`. O operador pode subir até `86400`. |
| `WALLY_RETENTION_RUNS` | `200` | Máximo de runs finalizadas preservadas no DETS (`0` desativa corte por contagem). |
| `WALLY_RETENTION_DAYS` | Desativado | Idade máxima em dias (`>= 1`) para poda automática de runs encerradas. |
| `WALLY_STORE_PATH` | `tmp/wally-west.dets` | Caminho do arquivo DETS da fila (`/app/tmp/wally-west.dets` no container). |
| `WALLY_INTEGRATIONS_STORE_PATH` | `tmp/wally-integrations.dets` | Caminho do arquivo DETS do cofre de conectores SCM, provedor IAM, segredos e notificações outbound. |
| `WALLY_RUNNERS_STORE_PATH` | `tmp/wally-runners.dets` | Caminho do arquivo DETS dedicado ao cadastro da frota, tags `runs_on` e hashes SHA-256 dos tokens de runners. |
| `WALLY_TIERED_STORAGE_ENABLED` | `false` | Ativa o módulo opcional Zero-SQL (`logs/<run>/<job>.log.gz` `0600`, retenção justa por pipeline e histórico frio `.jsonl.gz`). Consulte [Armazenamento em Camadas](#/docs/armazenamento-em-camadas-historico-e-escala). |
| `WALLY_TIERED_STORAGE_LOCKED` | `false` | Quando `true`, trava o modo de armazenamento definido no ambiente e bloqueia `PUT /api/v1/system/storage` com `409 STORAGE_MODE_LOCKED_BY_ENV`. |
| `WALLY_DEFAULT_PIPELINE_KEEP_RUNS` | `20` | Retenção justa padrão por pipeline (`1..200`) quando o Armazenamento em Camadas está ativo e a pipeline não declara `keep_runs` próprio. |
| `WALLY_TIERED_RECOMMEND_RUNS` | `500` | Limiar de runs acumuladas disparadas a partir do qual o Consultor de Escala recomenda ativar o Armazenamento em Camadas. |
| `WALLY_TIERED_RECOMMEND_PIPELINES` | `100` | Limiar de pipelines cadastradas a partir do qual o Consultor de Escala recomenda ativar o Armazenamento em Camadas. |
| `WALLY_TIERED_RECOMMEND_DETS_MB` | `256` | Limiar preventivo em MiB do arquivo `wally-west.dets` (`256` de `2048` MiB) para recomendação automática do Armazenamento em Camadas. |
| `WALLY_ARTIFACT_DIR` | `<dir_do_dets>/artifacts` | Diretório persistente para artefatos arquivados por `paths:` e servidos em `/api/v1/jobs/:id/artifacts*` (`/app/tmp/artifacts` no container). |
| `WALLY_ARTIFACT_S3_ENDPOINT` | Vazio | Endpoint S3/MinIO opcional. Sem endpoint, bucket e credenciais o disco local permanece o único backend. |
| `WALLY_ARTIFACT_S3_BUCKET` | Vazio | Bucket do backend S3 de artefatos. |
| `WALLY_ARTIFACT_S3_ACCESS_KEY` | Vazio | Access key. Não entra em log. |
| `WALLY_ARTIFACT_S3_SECRET_KEY` | Vazio | Secret key. Não entra em log. |
| `WALLY_ARTIFACT_S3_REGION` | `us-east-1` | Região usada na assinatura SigV4. |
| `WALLY_CACHE_DIR` | `<dir_do_dets>/cache` | Cache de step por lockfile, layout `<pipeline_id>/<sha256>/`. Não use `/tmp` compartilhado. |
| `WALLY_CACHE_MAX_BYTES` | `2147483648` (`2 GiB`) | Teto global do cache. A LRU por mtime apaga o diretório mais antigo de qualquer pipeline. O restore só lê o próprio `pipeline_id`. |
| `WALLY_SCM_OBJECT_DIR` | `<dir_do_dets>/scm-objects` | Espelho de checkout. Um `git fetch` de rede por `(run, provider, repo, revision)`; o step seguinte clona esse espelho com `--no-hardlinks`. |
| `WALLY_SALUS_ISSUER_URL` | Vazio | URL do emissor Salus IAM (ex.: `https://iam.exemplo.interno/t/plataforma`) para validação JWKS `EdDSA`, tokens S2S PQC `Ed25519+ML-DSA-65` e login `/api/v1/auth/*`. |
| `WALLY_SALUS_AUDIENCE` | `wally-west-api` | Audience (`aud`) exigida na verificação de tokens Bearer emitidos pelo Salus IAM para o Wally West. |
| `WALLY_SALUS_CONTROL_PLANE_AUDIENCE` | `sovereign-iam-api` | Audience do plano de controle Salus IAM utilizada pelas rotas administrativas `/api/v1/auth/users*`. |
| `WALLY_SALUS_CLIENT_ID` | Vazio | Client ID confidencial S2S usado em introspecção `/oauth2/introspect`, `client_credentials` e `token-exchange`. |
| `WALLY_SALUS_CLIENT_SECRET` | Vazio | Segredo S2S do cliente Salus IAM (automaticamente removido do ambiente de todos os subprocessos de step). |
| `WALLY_SALUS_REQUIRED` | `false` | Quando `true`, opera em modo estrito `salus_iam_auth`, exigindo credencial Salus IAM válida mesmo em rede local. |
| `WALLY_WEBHOOK_ALLOW_UNSIGNED` | `false` | Permite webhooks sem segredo apenas quando `WALLY_BIND_HOST` e `remote_ip` são ambos loopback (`127.0.0.1` / `::1`). |
| `WALLY_<PROVIDER>_URL` | GitHub/Bitbucket padrão | URL base inicial para `GITLAB`, `GITHUB`, `AZUREDEVOPS` ou `BITBUCKET` quando não sobrescrita no cofre. |
| `WALLY_<PROVIDER>_TOKEN` | Vazio | Token SCM via ambiente para `GITLAB`, `GITHUB`, `AZUREDEVOPS` ou `BITBUCKET`. |
| `WALLY_GITLAB_STATUS_TOKEN` | Vazio | Token dedicado para commit status no GitLab (`api`). Sem ele o reporte fica desligado. |
| `WALLY_GITHUB_STATUS_TOKEN` | Vazio | Token dedicado opcional para commit status no GitHub (`statuses:write` / `repo:status`). |
| `WALLY_PUBLIC_URL` | `http://127.0.0.1:8390` | Base do `target_url` enviado no commit status (`/#/jobs/<trigger_id>`). |
| `WALLY_<PROVIDER>_WEBHOOK_SECRET` | Vazio | Segredo de validação de webhook do respectivo provedor SCM. |
| `WALLY_WEBHOOK_SECRET` | Vazio | Fallback global de segredo de webhook quando o provedor não tem `WALLY_<PROVIDER>_WEBHOOK_SECRET`. |
| `WALLY_SALUS_TENANT_SLUG` | `default` | Slug do tenant Salus quando o issuer não traz o segmento `/t/<slug>`. |
| `WALLY_SALUS_TENANT_ID` | Vazio | Identificador de tenant Salus usado nas chamadas do plano de controle. |
| `WALLY_SECRET_<NOME>` | Vazio | Injeta o segredo `<NOME>` no ambiente dos steps quando não houver valor homônimo salvo no cofre. |

Instâncias Git em RFC1918 ou DNS interno já passam na checagem anti-SSRF atual. Loopback e IMDS continuam bloqueados. A variável histórica `WALLY_ALLOW_PRIVATE_SCM` foi descontinuada e não é lida pelo código; veja o [roadmap](#/docs/roadmap-limites-e-features).

O `docker-compose.yml` oficial interpola nativamente `WALLY_ARTIFACT_S3_*`, `WALLY_OCI_RUNTIME`, `WALLY_WORK_DIR`, `WALLY_HOST_WORK_DIR`, `WALLY_DOCKER_HOST`, `WALLY_MASTER_KEY_PREVIOUS` e `WALLY_GITHUB_STATUS_TOKEN` diretamente do arquivo `.env`.

## Persistência, Hot-Backup `.tgz` e Snapshot DETS

O volume `wally_west_data` é montado em `/app/tmp` com permissão `0700` (`wally:wally`), abrigando `wally-west.dets` (fila DAG e leases), `wally-integrations.dets` (cofre AEAD e overrides de sistema) e `wally-runners.dets` (frota e hashes de tokens), todos abertos em modo fail-closed (verificáveis em `GET /ready`) e forçados para `0600` a cada `open` e `sync`, além de `artifacts/` e, quando o Armazenamento em Camadas está habilitado, `logs/` (`.log.gz`) e `archive/` (`.jsonl.gz`). Reiniciar ou recriar o container com `docker compose down && docker compose up -d` mantém todas as definições e credenciais intactas.

> [!NOTE]
> Para gerar um **hot-backup atômico sem downtime** contendo os três arquivos `DETS`, `audit.jsonl`, `templates.json`, `plugins.json` (sem `webhook_secret`), `plugin-packages/*.tgz` e `manifest.json` verificados por SHA-256 (`0600`), utilize `./bin/wally backup` (`POST /api/v1/system/backup?download=true`). Quando precisar de um checkpoint isolado apenas da fila (`wally-west.dets`), acione `WallyWest.Queue.snapshot/1`:

```bash
# Hot-backup completo do plano de controle (3 tabelas DETS + audit.jsonl + templates.json + plugins.json + plugin-packages/*.tgz)
./bin/wally backup ./wally-backup-$(date -u +%Y%m%dT%H%M%SZ).tgz

# Snapshot isolado apenas de wally-west.dets
docker exec wally-west-standalone /app/bin/wally_west rpc \
  'WallyWest.Queue.snapshot("/app/tmp/backup-queue.dets")'
docker cp wally-west-standalone:/app/tmp/backup-queue.dets ./backup-queue.dets
chmod 600 ./backup-queue.dets
```

Na restauração da fila (`WallyWest.Queue.restore/1`), o motor valida o arquivo candidato em modo somente-leitura (`{:access, :read}`) e confere a compatibilidade de `schema_version` antes de substituir a tabela ativa. Procedimentos completos de restore, upgrade/rollback e rotação sem downtime de `WALLY_MASTER_KEY` estão em [Backup, restore, upgrade e rotação de credenciais](#/docs/backup-restore-upgrade-e-rotacao).
