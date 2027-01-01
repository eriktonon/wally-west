---
title: "SDK de Plugins em Camadas (Acoplamento de Código)"
slug: "sdk-plugins-acoplamento-codigo"
sidebar_position: 9
category: "integracoes-e-cofre"
order: 9
related_route: "#/plugins"
version: "0.9.0"
---

# SDK de Plugins em Camadas (Acoplamento de Código)

A partir da `v0.9.0`, a estação **`#/plugins`** opera um único modelo de extensibilidade **CI/CD-First · 100% Desabilitado no Dia 0** (`WallyWest.PluginHost`, `/api/v1/plugin-packages*`, catálogo nativo `/api/v1/plugin-packages/catalog*`, gateway `/api/v1/x/<id>/*` e CLI `./bin/wally plugin-packages`). Com um único formato de pacote `.tgz` e manifesto `wally-plugin.json` v1, equipes acoplam tanto extensões **Camada 1 (Frontend-Only · Zero Daemon Externo)** quanto extensões **Camada 2 (Frontend + Backend HTTP Externo)** sem recompilar o binário BEAM e sem relaxar a `Content-Security-Policy` global (`script-src 'self'`).

Por filosofia **100% Desabilitado no Dia 0**, nenhuma extensão vem ativa na instalação limpa: nenhuma aba extra aparece em Pipelines ou Execuções, nenhum card extra entra na tela Início e **nenhum item extra entra na barra lateral principal** (`pin_to_menu: false` por padrão). A estação `#/plugins` organiza todo o ciclo de vida em **duas abas**: **`Catálogo & Instalados`** (pacotes instalados + catálogo nativo CI/CD desabilitado por padrão) e **`Desenvolver (SDK)`** (esqueleto de manifesto v1, comandos CLI, URL do JWKS e inspetor das últimas `50` entregas de webhook).

## Mapa Rápido de Extensibilidade (Qual Recurso Usar?)

Para escolher o comando da CLI e a superfície da interface web na `v0.9.0`, selecione o domínio conforme a necessidade operacional:

| O que você precisa fazer | Superfície na Console Web | Comando CLI (`./bin/wally`) | Guia Completo |
| :--- | :--- | :--- | :--- |
| **Criar pipeline pronta** (EKS, AKS, Node, Rust, Go, SecOps) ou reusar **etapas tipadas** (`uses: nome@1`) | `#/pipelines` ou `#/pipelines/new` → **`Modelos & Actions`** | `wally marketplace` / `wally plugins` *(alias `wally actions`)* | [Marketplace e Step Actions](#/docs/marketplace-e-step-actions) |
| **Habilitar extensões CI/CD sem daemon** (SARIF/SBOM/Terraform Plan, DORA, Custos) | `#/plugins` → **`Catálogo & Instalados`** | `wally plugin-packages catalog` / `install-bundled` / `enable` | **Este guia (Camada 1)** |
| **Acoplar UI própria (JS/CSS) + microsserviço HTTP externo** com gateway STS e webhooks HMAC | `#/plugins` → **`Catálogo & Instalados`** → **`+ Instalar pacote`** | `wally plugin-packages install` / `enable` | **Este guia (Camada 2)** |
| **Conectar LLMs e IDEs** (Claude Code, Cursor, VS Code, Antigravity) com governança e SoD | `#/mcp` (**Governança · Tools · Conectar clientes**) | `wally mcp` | [Servidor MCP para LLMs](#/docs/servidor-mcp-controle-llms) |

![Estação #/plugins exibindo o pacote cost-explorer instalado e controles do SDK v1](/docs/img/plugins-sdk-instalados.png "Estação #/plugins: indicadores no topo, catálogo e pacotes instalados com ações de ciclo de vida do Plugin SDK v1")

## Arquitetura Unificada em 2 Camadas (Pacote Único `.tgz`)

Ambas as camadas compartilham exatamente o mesmo formato fechado `.tgz` (`wally-plugin.json` v1) e o mesmo consentimento explícito de permissões:

| Camada | O que executa | Fronteira de isolamento | Quando usar |
| :--- | :--- | :--- | :--- |
| **Camada 1 (Frontend-Only · Sem Daemon Externo)** | JavaScript clássico (IIFE) + CSS carregados via `wally-plugin-sdk.js`, consumindo rotas autorizadas `/api/v1/*` via `sdk.fetch()` (`ctx.fetch` / `ctx.api.fetch`) | `iframe` com `sandbox="allow-scripts"` (origin opaca `null`, `connect-src 'none'`) + `MessageChannel` dedicado; zero processos extras fora do Wally | Inspecionar artefatos de build/SecOps (`runs:artifacts:read`), calcular métricas DORA e estimar custos de CI direto das APIs do Wally. Inclui os **3 plugins nativos em `priv/bundled-plugins/*.tgz`**. |
| **Camada 2 (Frontend + Backend HTTP Externo)** | Frontend Camada 1 + microsserviço HTTP próprio do time dono (Rust, Go, Node, Python ou Elixir) fora da VM BEAM | Gateway IP-pinned `/api/v1/x/<id>/*` com JWT Ed25519 de 60 s (`PluginSts`), `wally_plg_` + OBO `X-Wally-On-Behalf-Of`, circuit breaker e webhooks HMAC-SHA256 | Persistência histórica própria, correlação com sistemas corporativos externos e processamento assíncrono de eventos `run_*` (ex.: `examples/plugins/cost-explorer`). |

```mermaid
flowchart LR
  User["Usuário na SPA"] --> HostUI["plugin-host.js (SPA)"]
  HostUI -->|"iframe sandbox allow-scripts"| Shell["shell.html + JS do plugin (origin null)"]
  Shell -->|"MessageChannel v1"| HostUI
  HostUI -->|"Sessão do usuário + X-Wally-Plugin-Id"| Router["WallyWest.Router /api/v1/*"]
  HostUI -->|"/api/v1/x/id/*"| Gateway["PluginGateway"]
  subgraph Wally["Wally West (Elixir/OTP)"]
    Router
    Gateway
    Host["PluginHost (GenServer + ETS)"]
    Sts["PluginSts (Ed25519 + JWKS)"]
    Events["PluginEvents (GenServer)"]
  end
  Gateway --> Sts
  Gateway --> Host
  Gateway -->|"X-Wally-Plugin-Token (JWT 60s)"| Backend["Backend do Plugin (Time Dono)"]
  Events -->|"Webhook HMAC X-Wally-Signature"| Backend
  Backend -->|"Bearer wally_plg_ + X-Wally-On-Behalf-Of"| Router
  Backend -.->|"Validação offline"| Jwks["GET /api/v1/x/.well-known/jwks.json"]
  Salus["Salus IAM / OIDC / LocalBearer"] -->|"Identidade do usuário"| Router
```

### Camada 1: Pontos de Extensão, `sandbox="allow-scripts"` e `MessageChannel`

O frontend do plugin é empacotado como script clássico IIFE (sem `import`/`export` estático e sem `type="module"`) chamando `window.WallyPluginSDK.definePlugin({ id, extensions })`. O host serve o documento `/plugin-host/<id>/<pkg_sha256>/shell.html` dentro de um `iframe` com `sandbox="allow-scripts"`, `referrerpolicy="no-referrer"`, `allow=""` e CSP restrita aos caminhos concretos do SDK e do pacote (`sandbox allow-scripts; default-src 'none'; script-src <origin>/sdk/ <origin>/plugin-assets/<id>/<sha>/; style-src <origin>/sdk/ <origin>/plugin-assets/<id>/<sha>/; img-src <origin>/plugin-assets/<id>/<sha>/ data:; font-src <origin>/fonts/ <origin>/plugin-assets/<id>/<sha>/; connect-src 'none'; frame-ancestors 'self'`). Quando `WALLY_PUBLIC_ORIGIN` não está definida, o roteador deriva automaticamente `<origin>` da requisição HTTP (com validação estrita de `Host`), garantindo compatibilidade com o origin opaco (`null`) do sandbox sem jamais usar `'unsafe-inline'`.

Como o iframe tem origin opaca (`null`) e `connect-src 'none'`, ele não lê `document.cookie`, não acessa `localStorage` do host e não executa `fetch` direto. No carregamento, o SDK envia um `ready` com o `nonce` recebido no fragmento `#n=...`, o host cria um `MessageChannel` e transfere `port2` em um único `init`. Todas as chamadas subsequentes (`api.fetch`, `api.backend`, `identity.get`, `navigate`, `events.subscribe`, `ui.resize`, `ui.toast`) trafegam exclusivamente nessa porta privada com validação JSON estrita (profundidade `<= 8`, `<= 1 MiB`, bloqueio de `__proto__`/`constructor`/`prototype` e quotas de taxa).

Os quatro pontos de extensão suportados na `v0.9.0`:

| Ponto (`point`) | Localização na Console | Rota / Hash | Dados em `ctx.data` | Permissão exigida no manifesto |
| :--- | :--- | :--- | :--- | :--- |
| `page` | Abre via `#/plugins` → **`Abrir página`**; só entra no menu lateral principal se `pin_to_menu: true` (`false` por padrão) | `#/x/<id>/<path>` | `{ route: { path, query } }` | Nenhuma |
| `pipeline.tab` | Aba extra no detalhe da pipeline | `#/pipelines/<id>?tab=x-<id>-<extId>` | `{ pipeline }` (metadados públicos; sem `env`, `steps` ou segredos) | `pipelines:read` |
| `run.panel` | Painel no detalhe da execução (opcional `when_status`) | `#/jobs/<run_id>` (ou `#/runs/<run_id>`) | `{ run, jobs }` (`jobs[].log` só com `runs:logs:read`, já redigido) | `runs:read` |
| `home.card` | Grade da tela Início (`size`: `sm`, `md`, `lg`) | `#/inicio` | `{ summary }` (totais ACL-filtrados do usuário) | `pipelines:read` e `runs:read` |

Todo contexto entregue ao plugin já passa pela ACL do usuário autenticado (`WallyWest.Acl.visible_pipelines/1`). Se o usuário não tem leitura sobre uma pipeline, o ponto `pipeline.tab` não é montado.

### Proteção da Barra Lateral Principal (`pin_to_menu: false` por padrão)

Para evitar que a navegação principal vire um menu poluído à medida que novas extensões são instaladas, páginas de plugins (`"point": "page"`) nascem sempre com **`pin_to_menu: false`**:

- Mesmo após habilitar um plugin que declara `"point": "page"` (como `finops-estimator` ou `cost-explorer`), sua página fica acessível diretamente em `#/plugins` → **`Abrir página`** (`#/x/<id>/`) **sem adicionar itens à barra lateral esquerda**.
- O atalho só aparece sob a seção **Plugins** da barra lateral quando um administrador marca explicitamente **`Fixar atalho na barra lateral principal`** no modal de ativação (`"pin_to_menu": true` em `POST /api/v1/plugin-packages/:id/enable`) ou passa `--pin-to-menu` na CLI (`--no-pin-to-menu` remove o atalho mantendo o plugin habilitado).

### Catálogo Nativo CI/CD de Camada 1 (`priv/bundled-plugins/*.tgz`)

A release embarca **3 plugins oficiais de Camada 1** em `priv/bundled-plugins/*.tgz` (todos 100% frontend-only em `sandbox="allow-scripts"`, zero daemon externo e **`disabled` por padrão**):

| ID do Pacote | Título | Pontos de Extensão | Permissões | O que resolve no fluxo de CI/CD |
| :--- | :--- | :--- | :--- | :--- |
| `artifact-inspector` | *Inspetor de Artefatos & Relatórios* | `run.panel` | `runs:read`, `runs:artifacts:read` | Lista os artefatos exportados pelos steps da run e renderiza resumos estruturados de relatórios **SARIF/Trivy**, **SBOM CycloneDX**, **Terraform Plan JSON** e manifestos JSON/texto sem sair de `#/jobs/<run_id>`. |
| `dora-delivery` | *Métricas DORA de Entrega* | `pipeline.tab`, `home.card` | `pipelines:read`, `runs:read` | Calcula os 4 indicadores DORA (*Deployment Frequency*, *Lead Time* médio/P95, *Change Failure Rate* e *MTTR*) diretamente do histórico de execuções visíveis na ACL. |
| `finops-estimator` | *Estimador de Custos de Runners* | `page`, `pipeline.tab`, `run.panel`, `home.card` | `pipelines:read`, `runs:read` | Calcula minutos consumidos e custo estimado por pipeline, step e run com perfis tarifários selecionáveis sem exigir banco ou microsserviço externo. |

No primeiro boot (quando `plugins.json` ainda não existe e `WALLY_SEED_BUNDLED_PLUGINS` não foi desligada), o `WallyWest.PluginHost` pré-extrai os 3 pacotes em estado `disabled`. Caso algum pacote nativo tenha sido desinstalado (ou `WALLY_SEED_BUNDLED_PLUGINS=0`), ele permanece visível na seção **Catálogo Nativo CI/CD** da aba `Catálogo & Instalados` (`GET /api/v1/plugin-packages/catalog`) e pode ser instalado em 1 clique (`POST /api/v1/plugin-packages/catalog/:id/install`) ou via CLI:

```bash
# Listar os 3 plugins nativos embarcados e seu estado atual (not_installed | disabled | enabled)
./bin/wally plugin-packages catalog

# Reinstalar um plugin nativo do catálogo embarcado (permanece em estado disabled até o enable)
./bin/wally plugin-packages install-bundled artifact-inspector

# Habilitar o inspetor de artefatos na run (zero daemon externo)
./bin/wally plugin-packages enable artifact-inspector \
  --grant runs:read,runs:artifacts:read

# Habilitar o estimador FinOps mantendo a barra lateral limpa (padrão) ou fixando atalho no menu
./bin/wally plugin-packages enable finops-estimator \
  --grant pipelines:read,runs:read \
  --no-pin-to-menu
```

## Manifesto `wally-plugin.json` v1 e Enum das 8 Permissões

O arquivo `wally-plugin.json` fica na raiz do `.tgz`, em UTF-8, JSON puro (sem comentários), `<= 64 KiB`, validado contra `priv/schemas/wally-plugin.v1.schema.json`. Chaves desconhecidas são recusadas (`additionalProperties: false`).

O pacote `.tgz` é **fechado**: todo arquivo além do manifesto precisa constar em `frontend.entry` ou `frontend.assets[]` com seu digest SHA-256 exato. Extensões aceitas: `.js`, `.css`, `.json`, `.svg`, `.png`, `.jpg`, `.webp`, `.woff2` e `.txt`. Arquivos `.html`, `.mjs`, `.wasm`, dotfiles e links simbólicos/hardlinks são rejeitados na extração em três fases (`WallyWest.PluginPackageExtract` com `:zlib.safeInflate/2`).

### Enum Fechado das 8 Permissões (`permissions`)

| Permissão | Equivalente interno | Escopo e regras |
| :--- | :--- | :--- |
| `pipelines:read` | `:read` | Leitura de metadados das pipelines visíveis na ACL (sem `env` nem segredos). |
| `runs:read` | `:read` | Leitura de runs e jobs das pipelines visíveis (sem corpo de log nem artefatos). |
| `runs:logs:read` | `:read` | Leitura de logs já redigidos (`[redacted]`); exige também `runs:read`. Em `plugin_key` sem OBO, negada com `403 obo_required`. |
| `runs:artifacts:read` | `:read` | Listagem e leitura somente-leitura de artefatos de jobs (`GET /api/v1/jobs/:id/artifacts` e `GET /api/v1/jobs/:id/artifacts/:filename`) via `sdk.fetch()` na Camada 1 ou `wally_plg_` na Camada 2 (exigindo `X-Wally-On-Behalf-Of` válido em `plugin_key`, ou `403 obo_required`). |
| `runs:trigger` | `:runs_operate` | Único privilégio de operação sobre runs. Exige OBO válido no backend (`403 obo_required` sem OBO), preserva `triggered_by` humano e Segregação de Funções (`forbid_trigger_author`). |
| `runners:read` | `:read` | Leitura do estado da frota de runners (sem tokens `wally_rnr_*`). |
| `events:read` | `:read` | Assinatura de eventos `run_created`, `run_started`, `run_finished`, `approval_pending` e `pipeline_updated` (SSE no frontend ou webhook HMAC no backend). |
| `plugin:storage` | KV isolado do plugin (`WallyWest.PluginStorage`) | Armazenamento Key-Value isolado por `{plugin_id, key}` (`<= 1 MiB` por chave, quota `<= 32 MiB` por plugin, concorrência otimista CAS via `etag` / `If-Match` / `If-None-Match: *` -> `412`) disponível para Camada 1 e Camada 2 (`Bearer wally_plg_*`) em `:dets` (`0600`) e `:postgres` (`wally_plugin_kv`), com purga automática no `uninstall`. |

Qualquer permissão que mapeie para `:vault_manage`, `:iam_admin`, `:pipelines_write` ou `:token_api` não existe no enum e é rejeitada com `422 permission_unknown`.

### Distribuição via OCI Artifacts, Assinatura Ed25519 e Papel `wally:plugins:install` (`v1.2.0`)

A partir da `v1.2.0` (`Issue #11`), além do upload `.tgz` offline, o `WallyWest.PluginHost` e `WallyWest.PluginOci` suportam pull direto de registros OCI compatíveis com OCI Distribution Spec v2 (`GHCR`, `Harbor`, `Docker Hub`), verificação criptográfica Ed25519 prévia à extração e separação RBAC de instalação:

1. **Pinning Imutável de Digest OCI (`oci://...@sha256:<64-hex>`)**:
   - Aceita `oci://<registry>/<repository>@sha256:<64-hex>` ou `oci://<registry>/<repository>:<tag>@sha256:<64-hex>` (blob `.tgz` limitado a `16 MiB`).
   - Qualquer referência sem `@sha256:<64-hex>` é recusada com `422 unpinned_oci_digest`.
   - O resolvedor anti-SSRF bloqueia `169.254.169.254` / IMDS incondicionalmente, exige `https://` em registros públicos e só aceita loopback ou redes RFC 1918 quando listadas em `WALLY_PLUGIN_OCI_ALLOW_PRIVATE_REGISTRIES` (autenticando desafios `WWW-Authenticate: Bearer` e credenciais `WALLY_PLUGIN_OCI_AUTH`).
2. **Verificação Criptográfica Ed25519 Fail-Closed (`WALLY_PLUGIN_TRUSTED_PUBKEYS`)**:
   - Configure raízes de confiança Ed25519 de 32 bytes em formato CSV (`WALLY_PLUGIN_TRUSTED_PUBKEYS="secops-2026:<base64_ou_hex>,backup-2026:<base64_ou_hex>"`).
   - Quando `WALLY_PLUGIN_TRUSTED_PUBKEYS` não está vazia (ou `WALLY_PLUGIN_REQUIRE_SIGNATURE=true`), o motor opera em modo *fail-closed*: valida a assinatura Ed25519 (`X-Wally-Package-Signature` ou anotação OCI `org.wallywest.plugin.signature.ed25519` + `org.wallywest.plugin.key_id`) sobre `"wally-plugin-pkg-v1:" <> sha256_hex` (ou sobre os bytes brutos do `.tgz`) **antes de inflar ou extrair qualquer byte do tarball**, gravando `signature_verified` e `signer_key_id` no registro do plugin.
3. **Papel Granular `wally:plugins:install`**:
   - Permite delegar a instalação e atualização de pacotes de plugins a engenheiros de plataforma ou pipelines de release (`wally:plugins:install` no Salus IAM ou OIDC) sem conceder `:iam_admin` global nem acesso ao cofre de segredos.
4. **KV Isolado `plugin:storage` com CAS (`etag`)**:
   - Chaves seguem `^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$`, valores UTF-8/JSON respeitam `<= 1 MiB` (`413 storage_value_too_large`) e o somatório por `plugin_id` respeita `<= 32 MiB` (`413 plugin_storage_quota_exceeded`), suportando `If-Match` e `If-None-Match: *` (`412 etag_mismatch`) com transação atômica multi-pod em PostgreSQL (`wally_plugin_kv`).

### Limites do Pacote e do Runtime

| Limite | Valor | Código de erro |
| :--- | :--- | :--- |
| Tamanho do `.tgz` | `5 MiB` | `413 package_too_large` |
| Tamanho descompactado | `20 MiB` | `413 package_unpacked_too_large` |
| Arquivos no pacote | `200` (arquivo individual `<= 5 MiB`, `entry <= 2 MiB`) | `413 too_many_files` / `file_too_large` |
| Plugins instalados por instância | `50` (retém versão atual + 1 anterior) | `409 plugin_limit_reached` |
| Corpo no gateway `/api/v1/x/<id>/*` | Request `<= 1 MiB` (`413`), Response `<= 4 MiB` (`502`), `64` req simultâneas por plugin | `gateway_request_too_large` / `gateway_response_too_large` / `rate_limited` |

## Modelo de Segurança do SDK

### 1. STS Interno (`Ed25519`) e JWKS Offline

No salto gateway → backend (`/api/v1/x/<id>/*`), o Wally remove integralmente `Authorization` e `Cookie` do usuário e injeta `X-Wally-Plugin-Token`: um JWS `EdDSA` (`Ed25519`, `typ: "wally-plugin+jwt"`) com validade de `60 s` e conjunto fechado de claims (`iss: "wally-west"`, `aud: "plugin:<id>"`, `sub` opaco sem e-mail, `act`, `perms` = `granted ∩ efetivas(usuário)`, `iat`, `nbf`, `exp`, `jti`).

O backend valida o token offline consultando a chave pública em `GET /api/v1/x/.well-known/jwks.json` (`Cache-Control: public, max-age=300`, `<= 3` chaves publicadas). As chaves rotacionam automaticamente a cada `30` dias (`WALLY_PLUGIN_STS_ROTATE_DAYS`) ou sob demanda via `POST /api/v1/plugin-sts/rotate` (com `{"revoke_previous": true}` para revogação de emergência).

### 2. API Key `wally_plg_` e Delegação OBO (`X-Wally-On-Behalf-Of`)

Na primeira ativação (`enable`) de um plugin com `backend`, o Wally emite **uma única vez** uma API key `wally_plg_<prefix8>_<secret>` (persistida apenas como hash SHA-256 salgado) e um `webhook_secret` de 32 bytes aleatórios. No arquivo ativo `plugins.json` (`0600`), tanto `webhook_secret` quanto `webhook_secret_prev` são cifrados em repouso com **`AES-256-GCM`** (envelope `{"$enc":"aes_256_gcm_v1",...}` com AAD `wally:plugin_webhook_secret:<id>`, chave derivada via HKDF-SHA256 de `WALLY_MASTER_KEY`), com migração automática de registros legados no boot, modo *fail-closed* (`disabled` + `needs_credentials_rotate: true`) em erro de decifragem e recifragem atômica durante `POST /api/v1/system/vault/rekey` (`plugin_secrets_reencrypted`). Nos backups `.tgz`, ambos os segredos são omitidos por design (e `WALLY_BACKUP_PLUGIN_PACKAGES=false` permite omitir também `plugin-packages/*.tgz` preservando `plugins.json`).

- **Isolamento do IdP**: tokens iniciados por `wally_plg_` são resolvidos exclusivamente pelo ramo `plugin_key` no roteador e nunca são encaminhados ao Salus ou OIDC.
- **Modo *service* (sem OBO)**: chamadas com `Authorization: Bearer wally_plg_...` sem `X-Wally-On-Behalf-Of` permitem somente leitura de metadados dentro do `pipeline_scope` aprovado no `enable`. `runs:trigger`, `runs:logs:read` e `runs:artifacts:read` retornam `403 obo_required`.
- **Modo OBO (com `X-Wally-On-Behalf-Of: <JWT recebido>`)**: o Wally valida o `jti` na tabela ETS de delegações ativas e aplica a ACL e o RBAC reais do usuário original. Disparos de run gravam `triggered_by` com a identidade humana e `via_plugin: "<id>"`, mantendo a Segregação de Funções (`forbid_trigger_author`). Desabilitar ou desinstalar o plugin purga todas as delegações imediatamente.

### 3. Anti-SSRF, `backend_ack` para LAN e `WALLY_PLUGIN_BACKEND_ALLOW`

Gateway, health check (`/healthz`) e entregas de webhook passam pelo cliente único IP-pinned `WallyWest.PluginHttp`.

- Destinos públicos exigem `https://` (`422 https_required`).
- Destinos em IPs privados RFC 1918 / ULA exigem `WALLY_PLUGIN_ALLOW_PRIVATE_BACKENDS=true` (padrão) **e** confirmação explícita `backend_ack` (`host:port:ip`) no `enable`, auditada em `audit.jsonl`. Se a origem ou os IPs resolvidos mudarem em um upgrade, o plugin entra em `disabled` exigindo re-consentimento (`reconsent_reasons`).
- Loopback (`127.0.0.1`/`::1`) só é aceito em desenvolvimento com `WALLY_PLUGIN_ALLOW_LOOPBACK=1`.
- Faixas de metadata/CGNAT/link-local (`169.254.0.0/16`, `100.64.0.0/10`, `fd00:ec2::/32`, `0.0.0.0/8`), self-loop e portas de infraestrutura (`22`, `2375/2376`, `5432`, `6333/6334`, `6379`, `8006`, `8460..8463`, entre outras) são sempre bloqueadas.
- Quando `WALLY_PLUGIN_BACKEND_ALLOW` estiver definida (`cidr[:porta]|host[:porta]`), ela passa a atuar como allowlist obrigatória.

### 4. Modo `trusted` Desligado por Padrão (`WALLY_PLUGIN_ALLOW_TRUSTED`)

O modo `sandboxed` é o padrão obrigatório. Sem `WALLY_PLUGIN_ALLOW_TRUSTED=1` no ambiente, qualquer tentativa de `enable` com `grant_trusted: true` responde `403 trusted_disabled_by_operator`. Mesmo quando habilitado pelo operador, exige `confirm_id` digitado igual ao `id` do plugin e `consent_text_sha256` confirmando o aviso de risco máximo (acesso total ao DOM e ao `sessionStorage` da SPA).

### 5. Webhooks HMAC (`X-Wally-Signature`)

Eventos assinados em `events[]` (`run_created`, `run_started`, `run_finished`, `approval_pending`, `pipeline_updated`) são entregues via `POST <backend.url><events_path>` com os cabeçalhos `X-Wally-Event`, `X-Wally-Delivery` e `X-Wally-Signature: t=<unix>,v1=<hex>`, onde `v1 = HMAC-SHA256(webhook_secret, "<t>.<corpo bruto>")`. Durante as 24 h de sobreposição pós-rotação (`wally plugin-packages rotate-webhook`), o cabeçalho inclui duas assinaturas `v1`. O receptor deve comparar em tempo constante, rejeitar `|now - t| > 300 s` e deduplicar `X-Wally-Delivery`.

## Integração com o Salus IAM

Na arquitetura `v0.9.0`, os papéis do Wally West e do Salus IAM permanecem claramente separados:

- **Salus IAM como IdP do usuário**: autentica humanos (Phantom Cookie `wally_salus_sid`, TOTP MFA, JWKS `Ed25519`) e clientes S2S (`Ed25519+ML-DSA-65`), emitindo papéis RBAC (`wally:admin`, `wally:runs:operate`, `wally:read`) consumidos pelo Wally.
- **Wally West como STS interno do salto gateway → plugin**: assina localmente o token `EdDSA` de `60 s` em `< 1 ms` sem RTT extra ao IdP e funciona identicamente em implantações **Sem o Salus** (`LocalBearer` ou `GenericOidc`), marcando `act.method` (`salus_session`, `salus_bearer`, `oidc_bearer`, `admin_token` ou `local_network`).
- **Hardening Salus `v1.2.0` (P0-1 / P0-2 e política HTTP LAN)**: o Salus IAM `v1.2.0` entrega gestão completa de ciclo de vida de clientes (`PATCH/DELETE /api/v1/tenants/{id}/apps/{client_id}` e `:rotate-secret` com invalidação imediata, mais `allowed_audiences` e `access_token_ttl_seconds` com auditoria WORM) e enforcement de `allowed_audiences` (`400 invalid_target`) em `client_credentials` e `token-exchange`, impedindo que um client emitido para um plugin obtenha `aud=wally-west-api`. Caso o Salus IAM `v1.2.0` opere em HTTP puro dentro de uma LAN isolada (`tls_pqc_negotiated = false`), configure `require_pqc_tls_signal = false` em `defense.risk_policies` do tenant no PostgreSQL do Salus para que o login humano da console utilize `Tier0Nonce` sem exigir TLS PQC até a ativação do certificado `X25519MLKEM768`.

## Tutorial Ponta-a-Ponta: Plugin Real `examples/plugins/cost-explorer/`

O repositório inclui o plugin de referência completo **`cost-explorer`** (`Camada 1` IIFE + `Camada 2` Rust/Axum na porta `8710`) em `examples/plugins/cost-explorer/`.

### 1. Empacotar o `.tgz` e capturar o SHA-256 (Dev Local ou LAN/Produção)

O script `package.sh` recalcula os hashes de `frontend/index.js` e `frontend/styles.css` no `wally-plugin.json`, valida ausência de arquivos proibidos e gera o pacote determinístico. Para implantar em **produção ou LAN RFC 1918** (sem ligar `WALLY_PLUGIN_ALLOW_LOOPBACK=1` e sem sujar o `wally-plugin.json` versionado no Git), passe `--backend-url`:

```bash
cd examples/plugins/cost-explorer
chmod +x package.sh

# Opção A — Desenvolvimento local (usa http://127.0.0.1:8710 do manifesto):
./package.sh

# Opção B — Produção / LAN RFC 1918 (mantém WALLY_PLUGIN_ALLOW_LOOPBACK=false no Wally):
./package.sh --backend-url http://10.0.10.25:8710 /tmp/cost-explorer-pkg

PKG_SHA256="$(awk '{print $1}' /tmp/cost-explorer-pkg/cost-explorer-1.0.0.tgz.sha256)"
echo "PKG_SHA256=${PKG_SHA256}"
```

### 2. Subir o backend do plugin (`:8710` em Docker Compose ou `systemd` nativo)

Via Docker Compose:

```bash
export WALLY_URL="http://127.0.0.1:8390"
export COST_PER_MINUTE="0.008"
export PORT="8710"

docker compose up -d --build
curl -fsS http://127.0.0.1:8710/healthz
# {"status":"ok"}
```

Ou em hosts Linux / LXC de produção via `systemd` nativo (`~4 MiB` RSS, sem exigir Docker para o plugin):

```ini
# /etc/systemd/system/wally-plugin-cost-explorer.service
[Unit]
Description=Wally West Plugin SDK — Cost Explorer Backend (Rust/Axum)
After=network.target wally-west.service

[Service]
Type=simple
EnvironmentFile=/etc/wally-west/cost-explorer.env
ExecStart=/opt/wally-plugins/cost-explorer/cost-explorer-backend
Restart=on-failure
RestartSec=3
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
```

> [!NOTE]
> Como o manifesto de exemplo aponta para `http://127.0.0.1:8710`, inicie o Wally West com `WALLY_PLUGIN_ALLOW_LOOPBACK=1` em ambiente local. Em produção ou LAN, hospede o backend em IP privado RFC 1918 (ou HTTPS público) fora das portas negadas pelo Wally.

### 3. Instalar o pacote com SHA-256 fixado (`wally plugin-packages install`)

A CLI exige `:iam_admin` (`WALLY_ADMIN_TOKEN` ou papel `wally:admin`/`iam:admin`) e nunca calcula o `--sha256` automaticamente:

```bash
cd /caminho/para/wally-west
./bin/wally plugin-packages install \
  examples/plugins/cost-explorer/cost-explorer-1.0.0.tgz \
  --sha256 "${PKG_SHA256}"
```

### 4. Habilitar com `--grant`, `--pipeline-scope`, `--backend-ack` e `--pin-to-menu`

```bash
./bin/wally plugin-packages enable cost-explorer \
  --grant pipelines:read,runs:read,events:read \
  --pipeline-scope all \
  --backend-ack 127.0.0.1:8710:127.0.0.1 \
  --no-pin-to-menu
```

> [!TIP]
> Omitir `--pin-to-menu` (ou passar `--no-pin-to-menu`) mantém a barra lateral principal enxuta (`pin_to_menu: false`), abrindo a página em `#/plugins` → **`Abrir página`** (`#/x/cost-explorer/`). Passe `--pin-to-menu` caso queira fixar o atalho **Custos** na barra lateral esquerda.

A resposta devolve **uma única vez** o par `credentials.api_key` (`wally_plg_...`) e `credentials.webhook_secret`. Exporte ambos como `WALLY_PLUGIN_KEY` e `WEBHOOK_SECRET` no backend do `cost-explorer` e reinicie o serviço:

```bash
cd examples/plugins/cost-explorer
export WALLY_PLUGIN_KEY="wally_plg_..."
export WEBHOOK_SECRET="..."
docker compose up -d
```

### 5. Operando pela Interface Web (`#/plugins`) — Fluxo de Usabilidade Completo

Além da CLI `./bin/wally plugin-packages`, todo o ciclo de vida operacional pode ser conduzido pela Console Web por qualquer administrador autenticado (`:iam_admin`):

> [!IMPORTANT]
> **Pré-requisito de autenticação (`:iam_admin` fail-closed)**: por segurança, acessos sem credencial em modo `local_network` (LAN/loopback sem `WALLY_ADMIN_TOKEN` e sem Salus/OIDC) recebem `403 FORBIDDEN` em todas as mutações de `/api/v1/plugin-packages*`. Configure `WALLY_ADMIN_TOKEN` (autenticando no Login Gate da console ou via `WALLY_TOKEN` / `.env` na CLI) ou autentique-se com papel `wally:admin`/`iam:admin` no Salus/OIDC antes de instalar ou habilitar pacotes.

1. **Instalar pacote do catálogo nativo ou `.tgz` externo**: em `#/plugins` (aba **`Catálogo & Instalados`**), clique em **`Instalar do catálogo`** em qualquer item da seção *Catálogo Nativo CI/CD* (`POST /api/v1/plugin-packages/catalog/:id/install`) ou clique em **`+ Instalar pacote`** no canto superior direito para enviar um `.tgz` próprio (máx. `5 MiB`) com seu digest `X-Wally-Package-Sha256` fora de banda. O pacote entra em estado `disabled` / `installed` sem executar código nem alterar menus.
2. **Revisar consentimento e proteção de menu (`Habilitar`)**: clique em **`Habilitar`** no card do pacote. O modal de consentimento pré-preenche automaticamente o destino declarado no manifesto (`backend.url`), `Host`, `Porta` e `IPs resolvidos` (quando há backend Camada 2), permite selecionar o subconjunto de `permissions` (`grant`), manter `Fixar atalho na barra lateral principal` desmarcado por padrão (`pin_to_menu: false`), escolher o `pipeline_scope` e confirmar o aviso de privacidade (incluindo compartilhamento de logs redigidos ou artefatos quando `runs:logs:read` ou `runs:artifacts:read` são concedidas):

![Modal de consentimento do SDK pré-preenchido com backend_ack e escopo de pipelines](/docs/img/plugins-sdk-consentimento.png "Modal Habilitar plugin: revisão de permissões, backend_ack pré-preenchido com Host/Porta/IPs resolvidos, escopo de pipelines e aviso de privacidade")

3. **Copiar credenciais de uso único**: para plugins com backend (Camada 2), a primeira ativação abre o modal **Credenciais do plugin** exibindo **uma única vez** a `API Key` (`wally_plg_...`) e o `Webhook Secret` com botões de cópia rápida. Exporte-os como `WALLY_PLUGIN_KEY` e `WEBHOOK_SECRET` no serviço do plugin.
4. **Explorar os 4 pontos de extensão na console (`home.card`, `page`, `pipeline.tab` e `run.panel`)**:
   - Na tela **Início** (`#/inicio`), o card compacto **`home.card`** resume o custo acumulado, runs recentes, Top pipelines clicáveis e o atalho `Abrir Explorador →`:

![Card home.card do plugin Cost Explorer renderizado na tela Início #/inicio](/docs/img/plugins-sdk-home-card.png "Extensão home.card montada em #/inicio dentro de iframe sandbox=allow-scripts respeitando o teto de altura e o tema ativo")

   - Em `#/plugins` → **`Abrir página`** (ou no menu lateral sob **Plugins** caso tenha marcado `pin_to_menu: true`), abra **`#/x/cost-explorer/`** para carregar a página isolada (`page`) em `iframe sandbox="allow-scripts"` alimentada por `/api/v1/x/cost-explorer/*`:

![Página de extensão #/x/cost-explorer/ executando em iframe sandboxed com dados reais](/docs/img/plugins-sdk-cost-explorer.png "Página de extensão #/x/cost-explorer/ renderizada dentro de iframe sandbox=allow-scripts exibindo métricas e gráfico SVG em tempo real")

   - Abra qualquer pipeline visível na ACL e selecione a aba **Custos** (`pipeline.tab`, rota `#/pipelines/<id>?tab=x-cost-explorer-pipeline-costs`):

![Aba pipeline.tab do plugin Cost Explorer integrada à tela de detalhes da pipeline](/docs/img/plugins-sdk-pipeline-tab.png "Extensão pipeline.tab acoplada à pipeline payments-api com detalhamento de custo por execução")

   - Abra qualquer execução concluída ou em andamento em `#/jobs/<run_id>` (ou `#/runs/<run_id>`) para inspecionar o painel **`run.panel`** com o custo total da run e o rateio proporcional por step:

![Painel run.panel do plugin Cost Explorer exibindo o custo proporcional por step em #/jobs/<run_id>](/docs/img/plugins-sdk-run-panel.png "Extensão run.panel integrada ao detalhe da execução com KPIs FinOps e detalhamento proporcional por step")

5. **Inspecionar webhooks, rotacionar segredos e encerrar**:
   - Na aba **`Desenvolver (SDK)`**, selecione o plugin no quadro **Últimas entregas de webhook** e clique em **Carregar** para auditar até `50` entregas recentes (`status`, `attempts` e `last_error`).
   - Na aba **`Catálogo & Instalados`**, use **`Rotacionar chave`** (invalida a `wally_plg_` anterior na hora), **`Rotacionar webhook`** (janela de sobreposição de `24 h` com dupla assinatura `v1`; disponível também quando o pacote estiver desabilitado aguardando rotação pós-restore), **`Desabilitar`** (purga delegações OBO imediatamente) ou **`Desinstalar`**.

### 6. Rotacionar credenciais, desabilitar e desinstalar pela CLI

```bash
# Rotacionar API key (invalida a anterior imediatamente) ou webhook_secret (sobreposição de 24h)
./bin/wally plugin-packages rotate-key cost-explorer
./bin/wally plugin-packages rotate-webhook cost-explorer

# Desabilitar (purga delegações OBO e bloqueia gateway/assets) e remover completamente
./bin/wally plugin-packages disable cost-explorer
./bin/wally plugin-packages uninstall cost-explorer
```

## Guia Prático de Usabilidade e Solução de Problemas

| Sintoma / Mensagem | Causa Raiz | Como Resolver |
| :--- | :--- | :--- |
| `403 FORBIDDEN` ao instalar, habilitar ou listar entregas | Chamada sem autenticação em modo `local_network` (que bloqueia `:iam_admin` por design fail-closed). | Defina `WALLY_ADMIN_TOKEN` (faça login no Login Gate ou exporte `WALLY_TOKEN`) ou entre com usuário `wally:admin` / `iam:admin` no Salus/OIDC. |
| Aviso `backend_url_blocked` no modal **Habilitar** (IPs vazios) | O manifesto aponta para `127.0.0.1` / `localhost` sem `WALLY_PLUGIN_ALLOW_LOOPBACK=1` ou para porta bloqueada. | Em dev local, inicie o Wally com `WALLY_PLUGIN_ALLOW_LOOPBACK=1`. Em produção, use IP privado RFC 1918 (com `backend_ack`) ou `https://` público fora das portas negadas. |
| `422 package_sha256_mismatch` na instalação | Digest SHA-256 colado não corresponde aos bytes do `.tgz` enviado. | Recalcule com `sha256sum <pacote>.tgz` (ou leia `<pacote>.tgz.sha256` gerado por `package.sh`) e reenvie exatamente os 64 caracteres hex. |
| Alerta *"Rotacione webhook_secret antes de reabilitar"* | O banco de plugins foi restaurado de um hot-backup `.tgz`, que intencionalmente omite `webhook_secret`. | Clique em **`Rotacionar webhook`** no card do plugin (ou rode `./bin/wally plugin-packages rotate-webhook <id>`), atualize `WEBHOOK_SECRET` no backend e clique em **Habilitar**. |
| Alerta *"Requer novo consentimento após upgrade"* | A nova versão do pacote adicionou permissões, eventos ou alterou o `origin`/IPs do backend (`reconsent_reasons`). | Clique em **`Habilitar`**, revise o diff no modal de consentimento e confirme novamente. |
| `cost-explorer` exibe dados demonstrativos em vez de runs reais | O backend ainda não recebeu webhooks `run_finished` (ou `WEBHOOK_SECRET`/`WALLY_PLUGIN_KEY` não foram atualizados após o `enable`). | Exporte `WALLY_PLUGIN_KEY` e `WEBHOOK_SECRET` gerados no `enable`, reinicie o backend e dispare uma execução; confirme `status: "delivered"` na aba **Desenvolver**. |
| `403 BOT_ATTESTATION_REQUIRED` ao logar no Wally integrado ao Salus `v1.2.0` em HTTP LAN | O Salus `v1.2.0` aplica `require_pqc_tls_signal = true` por padrão (`+35` de score sem TLS PQC, exigindo `Tier1OfflineAttest`). | Enquanto o Salus operar em HTTP dentro da LAN privada, grave `require_pqc_tls_signal = false` em `defense.risk_policies` do tenant no PostgreSQL do Salus (reativando `true` ao habilitar TLS PQC). |
