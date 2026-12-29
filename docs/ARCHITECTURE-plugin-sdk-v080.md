# ARCHITECTURE — SDK de Plugins em Camadas (Wally West v0.8.0)

- **ADR**: ADR-119 (Onda 0, contrato congelado)
- **Status**: `stable` — **contrato v1.2 (Caminho B · CI/CD-First 100% Desabilitado no Dia 0)** (emendas E-01..E-20 aplicadas; unifica toda extensibilidade no pacote `.tgz` `wally-plugin.json` v1 e aposenta o subsistema declarativo legado)
- **Marcadores**: requisitos `[1A]`, `[1B]`, `[1C]`, `[1D]` indicam a trilha implementadora; a seção 17 consolida a lista por trilha com os testes T-xx do threat model.
- **Stack**: Elixir/OTP, Bandit, ETS/DETS Zero-SQL, SPA JS puro, CSP global `script-src 'self'` intocado
- **Decisões do usuário (não reabrir)**: hotfix RBAC antes; `sandboxed` é o padrão e `trusted` só com habilitação explícita do admin; bundle por upload (CLI/console) com SHA-256 fixado (OCI fica para v0.9.0); Salus P0 em paralelo sem bloquear; o backend do plugin é operado pelo time dono (o Wally só faz gateway).

> Convenção normativa: **MUST / MUST NOT / SHOULD** têm o sentido da RFC 2119. Tudo marcado MUST é critério de aceite. Nomes de rotas internas já existentes (ex.: `/api/v1/pipelines`) são os atuais do `router.ex`; a Onda 1A confirma cada um e a tabela `@fetch_allowlist` (seção 5.6) é a fonte canônica.

---

## 1. Glossário e visão geral

| Termo | Definição |
|---|---|
| **Plugin** | Pacote `.tgz` versionado com `wally-plugin.json` v1, frontend opcional e backend opcional (100% desabilitado no Dia 0). Não confundir com `WallyWest.Plugins` (Step Actions `uses:`). |
| **Camada 1** | Frontend-Only (zero daemon externo): JS clássico IIFE + CSS em `sandbox="allow-scripts"` + `MessageChannel` consumindo `/api/v1/*` via `sdk.fetch()`. Inclui os 3 pacotes nativos CI/CD em `priv/bundled-plugins/*.tgz` (`artifact-inspector`, `dora-delivery`, `finops-estimator`). |
| **Camada 2** | Frontend + Backend HTTP externo: microsserviço fora da BEAM operado pelo time dono atrás de `/api/v1/x/<id>/*` (ex.: `examples/plugins/cost-explorer`). |
| **Host** | A SPA do Wally + `PluginHost` (OTP). |
| **Pacote** | Arquivo `.tgz` enviado pelo admin; digest SHA-256 do `.tgz` = `pkg_sha256`. |
| **STS interno** | Emissor de tokens JWT EdDSA de 60 s do salto gateway→backend (`WallyWest.PluginSts`). |
| **Gateway** | `/api/v1/x/<id>/*`: proxy autenticado e IP-pinned para `backend.url`. |
| **API key do plugin** | Credencial opaca `wally_plg_…` do backend para chamar o Wally. |
| **OBO** | *On-behalf-of*: backend chama o Wally em nome do usuário, referenciando o `jti` do token recebido. |
| **Permissão do plugin** | Átomo do enum fechado da seção 2.3 (ex.: `runs:read`). |
| **Granted** | Subconjunto das permissões pedidas no manifesto que o admin concedeu ao habilitar. |

```mermaid
flowchart LR
  U["Usuario (SPA)"] --> HOSTUI["plugin-host.js (SPA)"]
  HOSTUI -->|"iframe sandbox allow-scripts"| SHELL["shell.html + plugin JS (origin null)"]
  SHELL -->|"postMessage v1 + nonce"| HOSTUI
  HOSTUI -->|"cookie/Bearer do usuario + X-Wally-Plugin-Id"| API["Router /api/v1/*"]
  HOSTUI -->|"/api/v1/x/id/*"| GW["PluginGateway"]
  subgraph OTP["Wally West (Elixir/OTP)"]
    API
    GW
    PH["PluginHost (GenServer + ETS)"]
    STS["PluginSts (Ed25519, JWKS)"]
    PE["PluginEvents (GenServer)"]
    PK["PluginPackages (instalacao)"]
    EV["Events (Registry)"]
  end
  GW --> STS
  GW --> PH
  EV --> PE
  PK --> PH
  GW -->|"X-Wally-Plugin-Token (JWT 60s)"| BE["Backend do plugin (time dono)"]
  PE -->|"webhook HMAC"| BE
  BE -->|"Bearer wally_plg_ + X-Wally-On-Behalf-Of"| API
  BE -.->|"JWKS offline"| JWKS["/api/v1/x/.well-known/jwks.json"]
  SALUS["Salus / OIDC / LAN"] -->|"identidade do usuario"| API
```

**Dialética (Caminho A vs B) já decidida**: B (Wally é STS do salto) vence A (Salus emite tudo): 3–5 d vs 8–12 d de mudanças no Salus, assinatura local < 1 ms vs +1 RTT com Argon2, funciona sem Salus, validação offline com JOSE padrão. Custo aceito: auditoria do salto fica no `audit.jsonl` do Wally, não no WORM do Salus.

---

## 2. Manifesto `wally-plugin.json` v1

### 2.1 Regras gerais

1. O arquivo MUST estar na raiz do pacote, UTF-8, JSON puro (sem comentários), ≤ **64 KiB**, profundidade ≤ 8.
2. Chaves desconhecidas MUST ser rejeitadas (`additionalProperties: false`) com `manifest_invalid`. (Extensibilidade só por `sdk` novo.)
3. `id` é globalmente único na instalação e imutável. Prefixo `wally-` e os ids reservados pelo sistema (`well-known`, `_host`, `catalog`) MUST ser rejeitados.
4. Pacote é **fechado**: todo arquivo do pacote (exceto o manifesto) MUST constar em `frontend.entry` ou `frontend.assets[]` com SHA-256; arquivo não listado → `unlisted_file`; listado e ausente ou com hash diferente → `asset_sha256_mismatch`.
5. **[1A]** Nenhum segmento de caminho pode iniciar com `.` (`^[A-Za-z0-9_-][A-Za-z0-9._-]*`); nomes reservados: `wally-plugin.json` (só na raiz) e `.pkg.sha256`. (E-08)
6. Tipos de arquivo permitidos: `.js .css .json .svg .png .jpg .webp .woff2 .txt`. `.html`, `.mjs`, `.wasm`, executáveis e qualquer outro MUST ser rejeitados. `frontend.entry` MUST ser `.js` **clássico** (IIFE; sem `import`/`export` estático nem `type=module`). O host não aceita ES modules porque o sandbox tem origin opaca (módulos exigiriam CORS).
7. `isolation` omitido equivale a `sandboxed`.
8. **[1A]** `backend.url`, `backend.health` e `backend.events_path` MUST ser validados **exclusivamente** pelo parser canônico (`parse_extension_url_syntax`) e re-serializados; os regex do schema são apenas pré-filtro. MUST ser rejeitados: `\`, `%`, `?`, `#`, segmento `.`/`..`/vazio, host não ASCII (IDN só em *punycode*), ponto final, IPv4 em notação não canônica (octal/hex/decimal) e userinfo → `manifest_invalid`/`backend_url_blocked`. (E-02)

### 2.2 JSON Schema (draft 2020-12)

```json
{
  "$schema": "https://json-schema.org/draft/2020-12/schema",
  "$id": "https://wally-west.local/schemas/wally-plugin.v1.schema.json",
  "title": "wally-plugin.json v1",
  "type": "object",
  "additionalProperties": false,
  "required": ["id", "version", "sdk", "title", "permissions"],
  "properties": {
    "id": { "type": "string", "pattern": "^[a-z][a-z0-9-]{1,39}$", "not": { "pattern": "^wally-" } },
    "version": {
      "type": "string",
      "maxLength": 64,
      "pattern": "^(0|[1-9]\\d*)\\.(0|[1-9]\\d*)\\.(0|[1-9]\\d*)(-[0-9A-Za-z-]+(\\.[0-9A-Za-z-]+)*)?$"
    },
    "sdk": { "const": "1" },
    "title": { "$ref": "#/$defs/i18n80" },
    "description": { "$ref": "#/$defs/i18n280" },
    "vendor": { "type": "string", "maxLength": 80 },
    "homepage": { "type": "string", "format": "uri", "pattern": "^https?://", "maxLength": 256 },
    "permissions": {
      "type": "array",
      "maxItems": 8,
      "uniqueItems": true,
      "items": { "enum": ["pipelines:read", "runs:read", "runs:logs:read", "runs:artifacts:read", "runs:trigger", "runners:read", "events:read"] }
    },
    "frontend": {
      "type": "object",
      "additionalProperties": false,
      "required": ["entry", "sha256"],
      "properties": {
        "entry": { "$ref": "#/$defs/jsPath" },
        "sha256": { "$ref": "#/$defs/sha256" },
        "isolation": { "enum": ["sandboxed", "trusted"], "default": "sandboxed" },
        "styles": { "type": "array", "maxItems": 4, "items": { "$ref": "#/$defs/cssPath" } },
        "assets": {
          "type": "array",
          "maxItems": 150,
          "items": {
            "type": "object",
            "additionalProperties": false,
            "required": ["path", "sha256"],
            "properties": { "path": { "$ref": "#/$defs/path" }, "sha256": { "$ref": "#/$defs/sha256" } }
          }
        }
      }
    },
    "backend": {
      "type": "object",
      "additionalProperties": false,
      "required": ["url"],
      "properties": {
        "url": { "type": "string", "pattern": "^https?://([A-Za-z0-9.-]+|\\[[0-9A-Fa-f:.]+\\])(:[0-9]{1,5})?(/[A-Za-z0-9_-][A-Za-z0-9._-]*){0,8}/?$", "maxLength": 256 },
        "health": { "type": "string", "pattern": "^/([A-Za-z0-9_-][A-Za-z0-9._-]*(/[A-Za-z0-9_-][A-Za-z0-9._-]*){0,7})?$", "default": "/healthz" },
        "events_path": { "type": "string", "pattern": "^/([A-Za-z0-9_-][A-Za-z0-9._-]*(/[A-Za-z0-9_-][A-Za-z0-9._-]*){0,7})?$", "default": "/wally/events" },
        "timeout_ms": { "type": "integer", "minimum": 500, "maximum": 30000, "default": 15000 }
      }
    },
    "events": {
      "type": "array",
      "maxItems": 5,
      "uniqueItems": true,
      "items": { "enum": ["run_created", "run_started", "run_finished", "approval_pending", "pipeline_updated"] }
    },
    "extensions": {
      "type": "array",
      "maxItems": 16,
      "items": { "$ref": "#/$defs/extension" }
    }
  },
  "allOf": [
    { "anyOf": [ { "required": ["frontend"] }, { "required": ["backend"] } ] },
    { "if": { "properties": { "extensions": { "minItems": 1 } }, "required": ["extensions"] }, "then": { "required": ["frontend"] } },
    { "if": { "properties": { "events": { "minItems": 1 } }, "required": ["events"] }, "then": { "required": ["backend"] } }
  ],
  "$defs": {
    "sha256": { "type": "string", "pattern": "^[0-9a-f]{64}$" },
    "path": { "type": "string", "maxLength": 128, "pattern": "^[A-Za-z0-9_-][A-Za-z0-9._-]*(/[A-Za-z0-9_-][A-Za-z0-9._-]*){0,7}$" },
    "jsPath": { "type": "string", "maxLength": 128, "pattern": "^[A-Za-z0-9_-][A-Za-z0-9._-]*(/[A-Za-z0-9_-][A-Za-z0-9._-]*){0,7}\\.js$" },
    "cssPath": { "type": "string", "maxLength": 128, "pattern": "^[A-Za-z0-9_-][A-Za-z0-9._-]*(/[A-Za-z0-9_-][A-Za-z0-9._-]*){0,7}\\.css$" },
    "i18n80": {
      "type": "object", "additionalProperties": false, "required": ["pt-BR", "en"],
      "properties": { "pt-BR": { "type": "string", "minLength": 1, "maxLength": 80 }, "en": { "type": "string", "minLength": 1, "maxLength": 80 } }
    },
    "i18n280": {
      "type": "object", "additionalProperties": false, "required": ["pt-BR", "en"],
      "properties": { "pt-BR": { "type": "string", "minLength": 1, "maxLength": 280 }, "en": { "type": "string", "minLength": 1, "maxLength": 280 } }
    },
    "extension": {
      "type": "object",
      "required": ["point", "id", "title"],
      "properties": {
        "point": { "enum": ["page", "pipeline.tab", "run.panel", "home.card"] },
        "id": { "type": "string", "pattern": "^[a-z][a-z0-9-]{0,31}$" },
        "title": { "$ref": "#/$defs/i18n80" },
        "icon": { "enum": ["puzzle", "chart", "catalog", "shield", "finops", "terminal", "rocket"] }
      },
      "oneOf": [
        {
          "properties": {
            "point": { "const": "page" }, "id": true, "title": true, "icon": true,
            "path": { "type": "string", "pattern": "^/[a-z0-9/_-]{0,63}$", "default": "/" },
            "menu": { "type": "boolean", "default": true }
          },
          "additionalProperties": false
        },
        {
          "properties": { "point": { "const": "pipeline.tab" }, "id": true, "title": true, "icon": true },
          "additionalProperties": false
        },
        {
          "properties": {
            "point": { "const": "run.panel" }, "id": true, "title": true, "icon": true,
            "when_status": { "type": "array", "maxItems": 6, "items": { "enum": ["queued", "running", "waiting_approval", "succeeded", "failed", "cancelled"] } }
          },
          "additionalProperties": false
        },
        {
          "properties": {
            "point": { "const": "home.card" }, "id": true, "title": true, "icon": true,
            "size": { "enum": ["sm", "md", "lg"], "default": "md" }
          },
          "additionalProperties": false
        }
      ]
    }
  }
}
```

A Onda 1A MUST gravar este schema em `priv/schemas/wally-plugin.v1.schema.json` (cópia verbatim) e implementar a validação **em Elixir puro** (sem nova dependência) em `WallyWest.PluginManifest`; a Onda 1D valida o `wally-plugin.json` do exemplo contra o mesmo arquivo.

### 2.3 Enum final de `permissions` e mapeamento interno

| Permissão do plugin | Equivalente interno (átomo de `permission_allowed?`) | Escopo de dados | Nota |
|---|---|---|---|
| `pipelines:read` | `:read` | `Acl.visible_pipelines(ctx)` | metadados da pipeline (sem env/segredos) |
| `runs:read` | `:read` | runs/jobs das pipelines visíveis | sem corpo de log nem artefatos |
| `runs:logs:read` | `:read` | logs já redigidos | exige também `runs:read` |
| `runs:artifacts:read` | `:read` | listagem e leitura de artefatos (`GET /api/v1/jobs/:id/artifacts*`) | exige OBO em `plugin_key` |
| `runs:trigger` | `:runs_operate` | `Acl.can_operate?(ctx, origin)` | único privilégio de escrita |
| `runners:read` | `:read` | frota de runners (sem tokens) | |
| `events:read` | `:read` | eventos filtrados por ACL (SSE no sandbox, webhook no backend) | |

**Modo *service* (E-04 / E-20)**: `runs:trigger`, `runs:logs:read` e `runs:artifacts:read` só são exercíveis com OBO (seção 7.4) quando chamadas por `plugin_key`; a API key sem OBO é negada com `403 obo_required` mesmo se *granted*.

Reservada: **`plugin:storage`** (KV por plugin dentro do Wally) fica **fora da v0.8.0**: o parser MUST rejeitar com `permission_reserved` (o backend do plugin é dono do próprio estado; evitar um segundo plano de dados no DETS). Reavaliar na v0.9.0.

**Nunca concedíveis** (parser rejeita com `permission_unknown`): qualquer coisa que mapeie para `:vault_manage`, `:iam_admin`, `:pipelines_write`, `:token_api`, integrações, auditoria ou gestão de plugins.

Regras de coerência (todas `manifest_invalid` com `details[]`):
- `pipeline.tab` exige `pipelines:read`; `run.panel` exige `runs:read`; `home.card` exige `pipelines:read` e `runs:read`; `page` não exige nada.
- `events[]` não vazio exige `events:read` e `backend`.
- `extensions[].id` único por `(point, id)`; no máximo 4 por ponto de extensão.

### 2.4 Limites

| Item | Limite | Código de erro |
|---|---|---|
| Pacote `.tgz` | 5 MiB | `package_too_large` (413) |
| Descompactado | 20 MiB | `package_unpacked_too_large` (413) |
| Nº de arquivos (sem diretórios) | 200 | `too_many_files` (413) |
| Arquivo individual | 5 MiB (`entry` ≤ 2 MiB) | `file_too_large` (413) |
| Manifesto | 64 KiB | `manifest_invalid` (422) |
| Profundidade de caminho | 8 segmentos / 128 chars | `invalid_package` (400) |
| Plugins instalados | 50 | `plugin_limit_reached` (409) |
| Versões retidas por plugin | 2 (atual + anterior) | — |

---

## 3. Pontos de extensão

Todos os contextos são entregues **já filtrados**: o host só monta o ponto depois de obter os dados pelas rotas existentes com a identidade do **usuário** (cookie/Bearer), portanto já sujeitos a `Acl.visible_pipelines/1` e RBAC. Se a rota responder 403/404, o host MUST NOT montar a extensão (nem mostrar placeholder com dados).

| Ponto | Onde | Rota/hash | `ctx.data` | Permissão do manifesto |
|---|---|---|---|---|
| `page` | Abre via `#/plugins` → `Abrir página`; só entra no menu lateral principal se `pin_to_menu: true` (`false` por padrão) | `#/x/<id>/<path>` (path do manifesto; subcaminhos arbitrários chegam em `ctx.route`) | `{ route: { path, query } }` | nenhuma |
| `pipeline.tab` | Aba extra no detalhe da pipeline | `#/pipelines/<pipeline_id>?tab=x-<id>-<extId>` | `{ pipeline }` (campos públicos: `id, name, description, tags, origin, last_run`; **sem** `env`, `steps`, segredos) | `pipelines:read` |
| `run.panel` | Painel no detalhe da execução | `#/runs/<run_id>` (painel `x-<id>-<extId>`) | `{ run, jobs }`; `jobs[].log` só com `runs:logs:read` e já redigido pelo servidor | `runs:read` |
| `home.card` | Grade do Início | `#/` | `{ summary }` | `pipelines:read` + `runs:read` |

`summary` (forma congelada; calculada no cliente pelo mesmo caminho do Início, sobre dados ACL-filtrados):
`{ pipelines_total: int, runs_24h: int, failed_24h: int, running: int, waiting_approval: int, generated_at: iso8601 }`.

Regras:
1. `ctx` comum a todos os pontos: `identity`, `lang`, `theme`, `api`, `events`, `ui`, `navigate`, `point`, `extension_id`, `data` (ver seção 10.4).
2. `when_status` de `run.panel` filtra por status da run; ausente = sempre.
3. Se o plugin está `down` (circuit breaker aberto) a extensão MUST continuar montando (a UI do plugin trata `api.backend` com erro `plugin_backend_unavailable`); o host MUST exibir o selo de saúde do plugin no cabeçalho da extensão.
4. `home.card.size`: `sm`=1, `md`=2, `lg`=4 colunas da grade; altura via `ui.resize` limitada a 120–600 px.
5. `step.action` continua sendo `uses: nome@versao` (`WallyWest.Plugins`), **fora** do SDK v0.8.0.

---

## 4. Armazenamento, instalação e serviço de assets

### 4.1 Layout em disco (`<data_dir>` = `WallyWest.PluginHost.data_dir/0` e `priv/bundled-plugins/*.tgz`)

```text
priv/bundled-plugins/{artifact-inspector,dora-delivery,finops-estimator}-1.0.0.tgz  # catálogo nativo Camada 1 (disabled por padrão)
<data_dir>/plugins.json                              # 0600, estado + bundled + pin_to_menu + credenciais (webhook_secret cifrado AEAD)
<data_dir>/plugin-packages/<id>-<version>.tgz        # 0600, pacote original (fonte p/ restauração)
<data_dir>/plugins/<id>/<version>/                   # 0700; arquivos extraídos 0600
    wally-plugin.json
    <arquivos do pacote...>
    .pkg.sha256                                      # digest do .tgz
<data_dir>/plugin-sts-keys.json                      # 0600, chaves Ed25519 (seção 6.4)
```

`plugins.json` (schema lógico `v:1`): lista de registros `{ id, version, pkg_sha256, state, bundled, pin_to_menu, isolation_effective, granted, pipeline_scope, api_key:{prefix,salt,hash,created_at,revoked_at}, webhook_secret, webhook_secret_prev, webhook_prev_expires_at, installed_at, installed_by, enabled_at, previous: [{version,pkg_sha256}] }`. Escrita atômica (`tmp` + `rename`), `chmod 0600`, dono único = `PluginHost`. No primeiro boot sem `plugins.json` (quando `WALLY_SEED_BUNDLED_PLUGINS` está habilitada), `PluginHost` pré-extrai os 3 pacotes nativos em estado `disabled` (`pin_to_menu: false`).

### 4.2 Backup

- `Backup.@bundle_files` MUST receber `"plugins.json"`.
- **[1A] (E-15)** `plugins.json` no bundle de backup MUST ter `webhook_secret`/`webhook_secret_prev` **removidos** (`null`). A restauração MUST marcar cada plugin como `disabled` com `needs_credentials_rotate:true`; o `enable` seguinte exige `credentials/rotate` (`webhook_secret`). O hash da API key (não reversível) pode permanecer. Qualquer segredo de plugin MUST ser gerado com `:crypto.strong_rand_bytes(32)`.
- Os pacotes originais (`plugin-packages/*.tgz`) MUST entrar no bundle com nomes `plugin-packages/<id>-<version>.tgz`; a 1A estende `Backup` com lista **dinâmica** validada por regex `^plugin-packages/[a-z][a-z0-9-]{1,39}-[0-9A-Za-z.+-]{1,64}\.tgz$`, com hash individual no `manifest.json` do backup.
- `plugin-sts-keys.json` MUST NOT entrar no backup (tokens são efêmeros; restauração gera chave nova e o plugin rebusca o JWKS). Justificativa: reduz o raio de impacto de um backup vazado.
- Na inicialização, `PluginHost` reconcilia: registro sem diretório `plugins/<id>/<version>/` mas com `.tgz` válido → reextrai e reverifica; sem `.tgz` → estado `invalid`.

### 4.3 Estados

```mermaid
stateDiagram-v2
  [*] --> installed: POST plugin-packages
  installed --> enabled: enable (grant)
  enabled --> disabled: disable
  disabled --> enabled: enable
  installed --> [*]: DELETE
  disabled --> [*]: DELETE
  enabled --> [*]: DELETE (revoga tudo)
  enabled --> invalid: falha de hash no boot
  disabled --> invalid: falha de hash no boot
  invalid --> [*]: DELETE
```

- `installed`: arquivos verificados, nada servido, sem credenciais.
- `enabled`: assets/shell servidos, gateway ativo, extensões no registry, API key e webhook secret válidos.
- `disabled`: assets/shell/gateway retornam 404/`plugin_disabled`; API key rejeitada (`plugin_disabled`); delegações OBO purgadas; credenciais **preservadas**.
- `invalid`: igual a `disabled`; só aceita `DELETE` ou novo upload da mesma versão.
- **Upgrade (E-03, aplicada)**: mesmo `id`, versão **maior**: grava a nova versão e mantém a anterior em `previous`. O plugin MUST ir para `disabled` com `needs_reconsent:true` e `reconsent_reasons[]` se **qualquer** destes for verdadeiro: (a) `permissions` novas ⊄ `granted`; (b) `isolation` passou a `trusted`; (c) `backend.url` mudou de **origem** (esquema, host ou porta) ou o conjunto de IPs resolvidos mudou desde o `backend_ack`; (d) `events[]` ganhou tipos; (e) `extensions[]` ganhou `point`s que não existiam; (f) `frontend.styles`/`assets` aumentaram mais de 2× ou o nome de `entry` mudou; (g) `vendor` ou `homepage` mudaram. Caso contrário permanece no estado atual com a nova versão ativa. Quando há reconsent, `granted`, `pipeline_scope`, credenciais e `backend_ack` **não** são herdados: o `enable` exige novo `grant`, `pipeline_scope`, `backend_ack` e, se aplicável, `grant_trusted`. O resumo público MUST expor `reconsent_reasons`; a auditoria registra `plugin.upgrade` (com `reasons`) e `plugin.reconsent.required`. **[1A]** Reinstalar um `id` desinstalado com versão menor que `highest_seen_version` (mantida 90 dias) → 409 `version_downgrade_blocked` (exige `force_downgrade:true`, auditado `plugin.downgrade`). Versão igual/menor de plugin instalado → 409 `version_not_newer`; mesma versão com digest igual → 200 idempotente; com digest diferente → 409 `plugin_exists_same_version`.
- **Trusted (E-09 + decisão do usuário b)**: `WALLY_PLUGIN_ALLOW_TRUSTED` é **desligado por padrão**. Sem `WALLY_PLUGIN_ALLOW_TRUSTED=1`, `enable` com `grant_trusted:true` → **403 `trusted_disabled_by_operator`**. Com a env ligada, o manifesto `trusted` só roda assim se o admin enviar `grant_trusted:true`, `confirm_id:"<id>"` (digitado) e `consent_text_sha256` do texto exibido (texto em 17.2/1B); sem `grant_trusted` → 409 `trusted_not_granted`; sem `confirm_id` → 422 `confirm_required`. Manifesto `sandboxed` nunca é elevado. `plugin-registry` MUST devolver `isolation_effective` (nunca o valor do manifesto). **[1B]** Ao `disable`/DELETE de plugin `trusted`, as abas abertas recarregam (`location.reload()`) via poll do registry em ≤ 60 s.

### 4.4 Upload (`POST /api/v1/plugin-packages`)

0. **[1A] (E-12)** Autenticação/autorização (`:iam_admin`), `WALLY_PLUGINS_INSTALL_ENABLED` e rate limit MUST executar **antes** de `read_body`. `application/gzip` MUST ser adicionado ao `pass` de `Plug.Parsers`; o corpo é lido com `Plug.Conn.read_body(length: 5 MiB + 1, read_timeout: 15_000)`.
1. `Content-Type: application/gzip`, corpo = bytes do `.tgz` (≤ 5 MiB; leitura limitada, abortando com 413 sem bufferizar além do limite).
2. Cabeçalho **obrigatório** `X-Wally-Package-Sha256: <64 hex>`: SHA-256 fixado pelo admin, comparado em tempo constante **sobre os bytes lidos**; divergência → 422 `package_sha256_mismatch` antes de qualquer extração. Dá integridade, **não autenticidade** (TM-10): `bin/wally plugins install` MUST exigir `--sha256` (nunca o calcula sozinho) e a UI exibe `vendor`/`homepage`/digest para conferência fora de banda; assinatura Ed25519 do pacote fica para v0.9.0.
3. **[1A] Extração em três fases (E-07, aplicada)**, dentro de uma `Task` supervisionada (`PluginTaskSupervisor`) com **lock por `id`** e no máximo **1 upload em execução** na instalação (segundo upload do mesmo `id` → 409 `install_in_progress`). Implementada no novo módulo `WallyWest.PluginPackageExtract`: (1) **inflate limitado** com `:zlib.safeInflate/2` até 21 MiB, recusando gzip multi-membro e bytes após o fim do stream (`package_unpacked_too_large` 413); (2) `:erl_tar.table/2` sobre o tar **em memória**, validando **cada** entrada **antes de qualquer escrita em disco**: tipo `regular`/`directory` (symlink, hardlink, dispositivo, FIFO → `forbidden_entry_type`); nome sem `..`, absoluto, NUL, `\`, `//`, `./`, segmento iniciado por `.`; ≤ 8 segmentos / 128 chars; sem duplicatas nem colisão por caixa (`path_traversal`/`invalid_package`); soma dos `size` declarados ≤ 20 MiB; ≤ 200 arquivos; (3) leitura com `:erl_tar.extract({:binary, tar}, [:memory])`, conferência dos bytes **realmente lidos** contra o `size` declarado e o limite, e gravação feita pelo próprio Wally com `File.open(path, [:write, :exclusive, :binary])` em nomes **reconstruídos** a partir de segmentos validados, modo `0600`/diretórios `0700`, confinados a `<data_dir>/plugins/.staging-<id>/`. É **PROIBIDO** `:erl_tar.extract/2` com `{:cwd, dir}`. Modo, `mtime` e proprietário do tar são ignorados. O diretório `.staging-*` MUST ser removido em `after` e varrido no boot.
4. Validar o manifesto (seção 2), os hashes de cada arquivo, o **conteúdo** dos assets (**[1A] E-08**: `.svg` rejeitado se contiver `<script`, `<foreignObject`, `on[a-z]+=` ou `javascript:` → `asset_unsafe_content`; `.png/.jpg/.webp/.woff2` com *magic bytes* coerentes; `.js/.css/.json/.txt` UTF-8 e sem iniciar com `<`; **[1A] SHOULD** scanner de segredos (`AKIA…`, `-----BEGIN`, `wally_plg_`, JWT) → `asset_contains_secret`), o `backend.url` (seção 8.2) e as regras de estado (4.3). Só então `rename` atômico para `plugins/<id>/<version>/`.
5. `installed_by` = `ctx` do ator (para auditoria). Resposta 201 com o resumo público (seção 5.3).

### 4.5 Serviço de assets e shell

Dois prefixos **fora** de `/api`:

| Rota | Auth | Conteúdo |
|---|---|---|
| `GET /plugin-assets/<id>/<pkg_sha256>/<path>` | **sem credencial** (identificador público de versão) | arquivo do pacote |
| `GET /plugin-host/<id>/<pkg_sha256>/shell.html` | **sem credencial** | HTML do shell do sandbox, gerado pelo servidor |

**Por que sem credencial (decisão arquitetural)**: o documento do sandbox tem origin opaca (`null`); suas sub-requisições são *cross-site* e cookies `SameSite` não são enviados. Exigir sessão quebraria o carregamento do próprio plugin. O risco é aceito porque (a) só a versão `enabled` atual é servida e o caminho carrega o digest do pacote, que é um **identificador público de versão, não um segredo** (o `plugin-registry` o entrega a todo `:read` e quem tem o `.tgz` o calcula; TM-29); (b) o bundle é código de frontend e MUST NOT conter segredos (norma do SDK, verificada no guia de segurança da Onda 2 e pelo scanner de 4.4); (c) tudo que o plugin faz com dados passa pelo host, que usa a identidade do usuário.

Regras de resposta para `/plugin-assets/...`:
- `<pkg_sha256>` MUST ser o digest da versão `enabled` atual; senão 404 (inclusive para versões anteriores e plugins `disabled`).
- `Content-Type` fixo por extensão (nunca derivado do conteúdo): `.js` → `text/javascript; charset=utf-8`; `.css` → `text/css; charset=utf-8`; `.json` → `application/json`; `.svg` → `image/svg+xml`; `.png` → `image/png`; `.jpg` → `image/jpeg`; `.webp` → `image/webp`; `.woff2` → `font/woff2`; `.txt` → `text/plain; charset=utf-8`.
- **[1A] (E-08)** O serviço MUST resolver o caminho **apenas** por lookup no mapa `{path → {sha256,size,content_type}}` do manifesto (ETS); caminho ausente do mapa → 404 **sem tocar o sistema de arquivos**. O arquivo lido MUST ter `size` igual ao do mapa; na primeira leitura após o boot e a cada 15 min o SHA-256 é reverificado; divergência → estado `invalid` + `plugin.package.rejected`. `HEAD`/`Range` só para caminhos do mapa.
- `X-Content-Type-Options: nosniff`; `Cache-Control: public, max-age=86400` (E-18: sem `immutable` de 1 ano, para não contradizer "desinstalar revoga"); `ETag` = `"<sha256 do arquivo>"`.
- `Content-Security-Policy: sandbox; default-src 'none'` (neutraliza navegação direta a um `.svg`/`.js`/`.json` malicioso: sem same-origin, sem scripts).
- `Cross-Origin-Resource-Policy` MUST NOT ser `same-origin` (o consumidor tem origin `null`); omitir o cabeçalho. `Access-Control-Allow-Origin` não é emitido (somente scripts/CSS/imagens clássicos, sem `crossorigin`).
- **[1A] (E-10)** `GET /fonts/*` MUST responder `Access-Control-Allow-Origin: *` (arquivos públicos; fontes são CORS e o consumidor tem origin `null`). `/plugin-assets/*` e `/sdk/*` continuam sem ACAO; `wally-plugin-ui.css` MUST referenciar fontes só de `/fonts/`. `/sdk/*` MUST ser servido por handler com **allowlist exata de dois nomes** (`wally-plugin-sdk.js`, `wally-plugin-ui.css`), `lstat` regular, sem symlink, `Content-Type` fixo, `nosniff`, modelado em `/ui/:file`.
- Métodos: `GET`/`HEAD`; demais → 405. Caminho normalizado e confinado à pasta da versão (404 em qualquer tentativa de traversal, inclusive `%2e%2e`, `%2f` e `\`).
- `plugin-assets` MUST NOT servir `wally-plugin.json`.

**Shell do sandbox** (`shell.html`, `Content-Type: text/html; charset=utf-8`, gerado em memória, nunca armazenado):

```html
<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><title>plugin</title>
<link rel="stylesheet" href="/sdk/wally-plugin-ui.css">
<link rel="stylesheet" href="/plugin-assets/<id>/<sha>/<styles[n]>">   <!-- zero ou mais -->
</head><body>
<script src="/sdk/wally-plugin-sdk.js"></script>
<script src="/plugin-assets/<id>/<sha>/<entry>"></script>
</body></html>
```

Sem `<script>` inline, sem `style=`, sem `<meta>` de CSP. Cabeçalhos **exatos**:

```text
Content-Security-Policy: sandbox allow-scripts; default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; font-src 'self'; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'self'
X-Frame-Options: SAMEORIGIN
X-Content-Type-Options: nosniff
Referrer-Policy: no-referrer
Permissions-Policy: camera=(), microphone=(), geolocation=(), payment=(), usb=()
Cache-Control: no-cache
```

Justificativas:
- `sandbox allow-scripts` **sem** `allow-same-origin`: origin opaca; o plugin não lê `document.cookie`, `localStorage` do host nem chama `/api/v1/*` com credenciais.
- `connect-src 'none'`: o plugin **não faz rede nenhuma**; todo I/O passa por `postMessage` ao host (que aplica RBAC/ACL/allowlist). Isso torna o `postMessage` o único canal e o ponto de enforcement.
- `style-src 'self'`: sem estilos inline; manipulação via CSSOM (`el.style.prop = …`) continua permitida pelo CSP e as classes vêm do `wally-plugin-ui.css`.
- `frame-ancestors 'self'` + `X-Frame-Options: SAMEORIGIN` **substituem** os valores globais (`frame-ancestors 'none'`, `X-Frame-Options: DENY` de `put_security_headers/1`): sem isso o próprio iframe seria bloqueado. **[1A] (E-05)** O override MUST ser aplicado **exclusivamente dentro do handler de `GET /plugin-host/:id/:sha/shell.html`**, após gerar o shell, e **somente** quando a resposta for 200. É PROIBIDO implementá-lo por prefixo de `request_path`, `register_before_send` global ou *plug* por caminho. Qualquer outra resposta (inclusive 404/4xx sob `/plugin-host/*`, `//plugin-host`, `/plugin-host/%2e%2e/…`) MUST sair com `DENY`/`frame-ancestors 'none'` (T-10).
- **[1A] SHOULD (E-18)** Se `WALLY_PUBLIC_ORIGIN` estiver definido, usar no shell `script-src`/`style-src`/`img-src`/`font-src` com origem+caminho (`<origin>/sdk/ <origin>/plugin-assets/<id>/<sha>/`), eliminando GETs same-origin arbitrários e carga cruzada entre plugins (TM-27).

**CSP global da SPA permanece intocado**: `@csp_header` (`router.ex`) e as linhas 9–21 do `frontend/index.html` MUST NOT mudar. A SPA já permite o iframe porque não define `frame-src` (cai em `default-src 'self'`, e o shell é same-origin) e permite os scripts do `trusted` porque `/plugin-assets/...` é `'self'`. Nenhum `'unsafe-inline'`, `'unsafe-eval'`, `blob:` ou `data:` em `script-src` é introduzido. Teste de aceite 14.

**Modo `trusted`** (somente com `WALLY_PLUGIN_ALLOW_TRUSTED=1`, ver 4.3): o SPA injeta `<script src="/plugin-assets/<id>/<sha>/<entry>">` dinamicamente (CSP global, `script-src 'self'`) e entrega um `root` (`div`) no DOM do host; plugin tem acesso total ao DOM/`fetch` da SPA (por isso só com `grant_trusted`). O SDK `ctx.api.*` continua disponível e envia `X-Wally-Plugin-Id` (estreitamento no servidor é *best effort* nesse modo).

**[1B] (E-09)** A SPA MUST validar `entry_url` com `^/plugin-assets/[a-z][a-z0-9-]{1,39}/[0-9a-f]{64}/[A-Za-z0-9._/-]+\.js$` antes de injetar `<script>`; só monta em modo `trusted` se `isolation_effective == "trusted"` (registry), senão usa iframe. O consentimento do `trusted` exibe o texto de 17.2. O `trusted` já tem execução total na SPA (o CSP não é fronteira contra ele); o consentimento declara isso.

---

## 5. Rotas REST, erros, RBAC, auditoria, OpenAPI

### 5.1 Tabela de rotas

| Método e rota | Permissão interna | Descrição |
|---|---|---|
| `GET /api/v1/plugin-packages/catalog` | `:read` | Lista os 3 pacotes nativos CI/CD de `priv/bundled-plugins/*.tgz` e seu estado (`not_installed \| disabled \| enabled`) |
| `POST /api/v1/plugin-packages/catalog/:id/install` | `:iam_admin` | Instala/atualiza pacote nativo embarcado em estado `disabled` (`pin_to_menu: false`) |
| `POST /api/v1/plugin-packages` | `:iam_admin` | Instala/atualiza pacote `.tgz` enviado por upload (4.4) |
| `GET /api/v1/plugin-packages` | `:read` | Lista. Admin vê tudo; demais veem só `enabled`, sem hashes de credencial |
| `GET /api/v1/plugin-packages/:id` | `:read` | Detalhe (+ saúde, circuito, `bundled`, `pin_to_menu` e extensões) |
| `POST /api/v1/plugin-packages/:id/enable` | `:iam_admin` | Concede permissões, configura `pin_to_menu` (`false` por padrão) e ativa |
| `POST /api/v1/plugin-packages/:id/disable` | `:iam_admin` | Desativa |
| `DELETE /api/v1/plugin-packages/:id` | `:iam_admin` | Desinstala (revoga tudo) |
| `POST /api/v1/plugin-packages/:id/credentials/rotate` | `:iam_admin` | Corpo `{"kind":"api_key"\|"webhook_secret"}`; devolve o novo segredo **uma vez** |
| `DELETE /api/v1/plugin-packages/:id/credentials/api_key` | `:iam_admin` | Revoga a API key sem desinstalar |
| `GET /api/v1/plugin-packages/:id/deliveries` | `:iam_admin` | Últimas 50 entregas de webhook (anel em memória) |
| `POST /api/v1/plugin-sts/rotate` | `:iam_admin` | Rotação manual da chave do STS |
| `GET /api/v1/plugin-registry` | `:read` | Registro de extensões dos plugins `enabled` (consumido pela SPA) |
| `GET /api/v1/x/.well-known/jwks.json` | pública | JWKS do STS |
| `GET\|HEAD\|POST\|PUT\|PATCH\|DELETE /api/v1/x/:id/*path` | `:read` (GET/HEAD) ou `:runs_operate` (demais) | Gateway (seção 8) |
| `GET /plugin-assets/:id/:sha/*path`, `GET /plugin-host/:id/:sha/shell.html` | pública (4.5) | Assets e shell |

Observações:
1. **Por que `:iam_admin` e não `:vault_manage`**: instalar/habilitar plugin é execução de código de terceiros no navegador do admin (modo `trusted`) e emissão de credenciais; é o mesmo patamar do IAM. `:vault_manage` fica rebaixado pelo hotfix RBAC e é concedível a papéis menores. Consequência: no modo `local_network`, `:iam_admin` é `false`; instalar exige `admin_token` (CLI `bin/wally`, que já usa o token) ou papel `iam:admin`/`wally:admin` via Salus/OIDC.
2. A rota `/api/v1/x/.well-known/jwks.json` MUST ser casada **antes** da rota genérica `/api/v1/x/:id/*path` (o `id` não admite ponto, então não há colisão com plugin real).
3. Apenas átomos existentes de `permission_allowed?` são usados: `:iam_admin`, `:read`, `:runs_operate`. Nenhum átomo novo, exceto as cláusulas para `method: "plugin_key"` (seção 7.3).
4. **[1A] (E-12)** Para `POST /plugin-packages` e para o gateway, autenticação/autorização/rate limit executam **antes** de `read_body`; o gateway lê o corpo com `read_timeout` de 10 s. `WALLY_PLUGINS_INSTALL_ENABLED=0` → `403 install_disabled_by_operator` no upload.
5. **[1A] (E-13)** `POST /api/v1/plugin-sts/rotate` aceita `{"revoke_previous":true}`.

### 5.2 Formato de erro

Mesmo corpo de erro já usado pelo router (`{"error": "<codigo>", "message": "..."}`; a 1A confirma o formato vigente). Para `manifest_invalid`, adicionar `"details":[{"path":"$.permissions[0]","code":"...","message":"..."}]` (máx. 50).

| HTTP | Código | Quando |
|---|---|---|
| 400 | `invalid_package` / `path_traversal` / `forbidden_entry_type` / `unlisted_file` / `bad_request` | tgz ilegível, caminho ilegal, tipo de entrada, arquivo fora do manifesto |
| 401/403 | `unauthorized` / `forbidden` | padrão do router |
| 403 | `plugin_scope_denied` / `obo_required` / `trusted_disabled_by_operator` / `install_disabled_by_operator` | fora do escopo da permissão; escrita/log em modo service sem OBO; env do operador desligada |
| 404 | `plugin_not_found` | id inexistente/disabled em assets |
| 405 | `method_not_allowed` | método fora da lista |
| 409 | `plugin_exists_same_version` / `version_not_newer` / `version_downgrade_blocked` / `trusted_not_granted` / `plugin_limit_reached` / `plugin_not_enabled` / `install_in_progress` | estado |
| 413 | `package_too_large` / `package_unpacked_too_large` / `too_many_files` / `file_too_large` / `gateway_request_too_large` | limites |
| 422 | `manifest_invalid` / `permission_unknown` / `permission_reserved` / `package_sha256_mismatch` / `asset_sha256_mismatch` / `asset_unsafe_content` / `asset_contains_secret` / `backend_url_blocked` / `https_required` / `backend_ack_required` / `backend_ack_mismatch` / `confirm_required` / `grant_exceeds_manifest` | validação |
| 429 | `rate_limited` | gateway/api-key (cabeçalho `Retry-After`) |
| 502 | `plugin_backend_error` / `plugin_backend_redirect_blocked` / `gateway_response_too_large` | backend |
| 503 | `plugin_backend_unavailable` / `plugin_disabled` | circuito aberto / plugin desativado |
| 504 | `plugin_backend_timeout` | timeout |
| 508 | `plugin_gateway_loop` | pedido ao gateway contendo `X-Wally-Hop` |

### 5.3 Resumo público do plugin (`GET`)

```json
{
  "id": "cost-explorer", "version": "1.0.0", "state": "enabled", "needs_reconsent": false,
  "title": {"pt-BR": "…", "en": "…"}, "description": {"pt-BR": "…", "en": "…"},
  "isolation": "sandboxed", "permissions_requested": ["pipelines:read"], "permissions_granted": ["pipelines:read"],
  "pipeline_scope": "all", "events": ["run_finished"],
  "backend": {"configured": true, "health": "healthy|degraded|down|none", "circuit": "closed|open|half_open", "last_check_at": "iso8601"},
  "pkg_sha256": "…", "reconsent_reasons": [], "needs_credentials_rotate": false,
  "installed_at": "…", "installed_by": "…"
}
```
**[1A] (E-16)** `installed_by` e `installed_at` MUST ser omitidos para quem não é `:iam_admin` (inclusive em `plugin-registry`). Nunca retorna `hash`/`salt` da API key nem o `webhook_secret` (só nas respostas de `enable` na primeira ativação e de `credentials/rotate`, uma vez).

### 5.4 `enable`

Corpo: `{"grant": ["pipelines:read","runs:read"], "pin_to_menu": false, "grant_trusted": false, "confirm_id": "<id>", "consent_text_sha256": "<hex>", "pipeline_scope": "all" | ["<pipeline_id>", …], "backend_ack": {"host":"…","port":N,"ips":["…"]}}`.
- `pin_to_menu` (booleano, padrão `false`): protege a barra lateral principal; somente quando `pin_to_menu: true` as páginas `"point": "page"` (`menu != false`) recebem `menu: true` em `GET /api/v1/plugin-registry` e aparecem na sidebar esquerda (caso contrário abrem via `#/plugins` → `Abrir página`).
- `grant` MUST ser ⊆ `permissions` do manifesto, senão 422 `grant_exceeds_manifest`.
- **`backend_ack` (E-02, decisão do usuário a)**: **obrigatório** sempre que o plugin tem `backend` cujo host resolva para IP privado/loopback (e recomendado nos demais). MUST ser idêntico ao resolvido naquele instante (a UI mostra host, porta e IPs e o admin confirma); ausência → 422 `backend_ack_required`; divergência → 422 `backend_ack_mismatch`. O ack é auditado em `plugin.enable` e integra o conjunto de consentimento invalidado pelo upgrade (4.3).
- `grant_trusted:true`: exige `WALLY_PLUGIN_ALLOW_TRUSTED=1` (senão 403 `trusted_disabled_by_operator`), `confirm_id` igual ao `id` e `consent_text_sha256` (4.3/17.2).
- `pipeline_scope` é **obrigatório** quando o plugin tem `events[]` ou `backend` + permissões de leitura; `"all"` exige ser informado explicitamente (não há default) e a UI exibe confirmação textual (o payload de webhook leva `pipeline_name`/`revision`, que podem ser sensíveis). Vale para o modo *service* da API key (somente leitura de metadados, ver 7.4) e para webhooks; não afeta o que o usuário vê no frontend (sempre ACL do usuário).
- **[1B/1A] Consentimento (E-16 / E-20)**: a tela de `enable` MUST listar permissões concedidas, host/IPs do backend, `pipeline_scope`, eventos, opção `pin_to_menu` desmarcada por padrão e o aviso de que o plugin receberá **nome e id do usuário** (`identity.get`, claim `sub`) e, com `runs:logs:read` ou `runs:artifacts:read`, **acesso somente leitura a logs redigidos ou artefatos de steps**.
- Na primeira ativação de plugin com `backend`: cria API key `wally_plg_…` e `webhook_secret` (32 bytes de `:crypto.strong_rand_bytes/1`); resposta 200 inclui `{"credentials":{"api_key":"…","webhook_secret":"…"}}` **uma única vez**.

### 5.5 Auditoria (`WallyWest.Audit.record(actor, action, "plugin", id, before, after)`)

`plugin.install`, `plugin.upgrade`, `plugin.enable` (inclui `backend_ack`, `pipeline_scope`, `grant_trusted`), `plugin.disable`, `plugin.uninstall`, `plugin.credentials.rotate` (com `kind`), `plugin.api_key.revoke`, `plugin.sts.rotate` (com `revoked_previous`), `plugin.package.rejected` (código do erro, sem corpo), `plugin.circuit.open`/`plugin.circuit.close` (actor `system`), `plugin.scope.denied` (por plugin, amostrado 1/min). **Adicionais (E-18)**: `plugin.trusted.grant`, `plugin.reconsent.required`, `plugin.credentials.reveal`, `plugin.webhook.pause`, `plugin.downgrade`. **[1A] SHOULD**: a CLI aceita `--actor <nome>` gravado como `claimed_actor` (não verificável; `admin_token` é identidade compartilhada). `before/after` usam hashes (como `extension_hash/1`), **nunca** segredos.

### 5.6 `X-Wally-Plugin-Id` e allowlist de `api.fetch`

O host SPA MUST enviar `X-Wally-Plugin-Id: <id>` em toda chamada `/api/v1/*` feita em nome de um plugin (`api.fetch`). Um *plug* no router, após `resolve_auth_context`, MUST **estreitar** (nunca ampliar): se o cabeçalho existe, a requisição só passa se `(verbo, rota)` estiver em `@fetch_allowlist` para alguma permissão **granted** do plugin; caso contrário 403 `plugin_scope_denied`. Plugin inexistente/disabled → 403. **[1A] (TM-F2-e)** `plugin_key` do plugin A com `X-Wally-Plugin-Id` de outro plugin → 403 `plugin_scope_denied`. A allowlist MUST casar com o `path_info` **normalizado** do `Plug.Router` por **regex por rota** (nunca prefixo de string) e (no host) a `query` só entra por objeto → `URLSearchParams`.

Tabela canônica (1A preenche com as rotas reais; os padrões abaixo são o contrato):

| Permissão | Rotas permitidas |
|---|---|
| `pipelines:read` | `GET /api/v1/pipelines`, `GET /api/v1/pipelines/:id` |
| `runs:read` | `GET /api/v1/runs`, `GET /api/v1/runs/:id`, `GET /api/v1/runs/:id/jobs` (sem corpo de log) |
| `runs:logs:read` | rotas de log de job (`GET /api/v1/jobs/:id/log` e `GET /api/v1/runs/:run_id/jobs/:id/log`) |
| `runs:artifacts:read` | listagem e download de artefatos de job (`GET /api/v1/jobs/:id/artifacts` e `GET /api/v1/jobs/:id/artifacts/:filename`) |
| `runners:read` | `GET /api/v1/runners` |
| `runs:trigger` | `POST` de disparo de run de pipeline (`/api/v1/pipelines/:id/triggers`) |
| `events:read` | assinatura SSE `GET /api/v1/events` (somente via `events.subscribe` do host) |

Nada fora dessa tabela é alcançável por plugin (`/vault`, `/tokens`, `/integrations`, `/audit`, `/plugin-*`, `/iam*`…).

### 5.7 OpenAPI

A 1A MUST adicionar em `openapi.ex` todas as rotas da 5.1 (tags `plugins-sdk`, `plugins-gateway`), os schemas `PluginManifest` (derivado da seção 2.2), `PluginSummary`, `PluginRegistry`, `PluginError`, `Jwks`, o cabeçalho `X-Wally-Package-Sha256`, `X-Wally-Plugin-Id`, `X-Wally-Plugin-Token`, `X-Wally-On-Behalf-Of`, e o esquema de segurança `pluginKey` (`http`/`bearer`, `bearerFormat: wally_plg`). O gateway é documentado como um único `path` com `{id}` e `{path}` (curinga).

---

## 6. STS interno

### 6.1 Token do gateway (JWS compact, algoritmo `EdDSA` / Ed25519 via `:crypto`)

Header: `{"alg":"EdDSA","typ":"wally-plugin+jwt","kid":"<thumbprint>"}`.

Claims — **conjunto exato** (nenhum outro; o plugin MUST ignorar claims desconhecidas e o Wally MUST NOT adicionar):

| Claim | Valor |
|---|---|
| `iss` | `"wally-west"` |
| `aud` | `"plugin:<id>"` (string única) |
| `sub` | identificador **opaco** do principal (`principal_id`, **nunca** e-mail ou nome; E-16); literal `"local-network"` (modo LAN); literal `"admin-token"` |
| `act` | `{"sub":"wally-west","method":"salus_session\|salus_bearer\|oidc_bearer\|local_network\|admin_token"}` |
| `perms` | `granted ∩ efetivas(usuário)` (lista ordenada, sem repetição) |
| `iat` | agora (s) |
| `nbf` | `iat` |
| `exp` | `iat + 60` |
| `jti` | 128 bits aleatórios, base64url (também chave de delegação OBO, 7.4) |

Validação pelo plugin (norma para o SDK de referência da 1D): verificar assinatura com a chave do JWKS por `kid`; `iss`, `typ`, `aud == "plugin:<seu id>"` (token de `aud=plugin:b` apresentado ao plugin `a` → 401), `exp/nbf` com tolerância (*leeway*) **≤ 60 s**; recusar `alg` diferente de `EdDSA`; `perms` decide autorização local. **[1D]** O backend de referência MUST guardar `jti` de mutações (segunda mutação com mesmo `jti` → 409) e exigir TLS fora de LAN/cluster (replay de 60 s, TM-19).

### 6.2 Interseção de permissões

`efetivas(ctx)` = `{pipelines:read, runs:read, runs:logs:read, runs:artifacts:read, runners:read, events:read}` se `permission_allowed?(ctx, :read)`; mais `runs:trigger` se `can_operate?(ctx)` (`:runs_operate`). `perms = granted(plugin) ∩ efetivas(ctx)`. Usuário sem `:read` não obtém token (gateway responde 403 antes). O STS MUST ser função pura de `(ctx, plugin_record, now)` + chave ativa.

### 6.3 Sem Salus (modo token local/LAN)

O STS não depende do Salus. O `ctx` de `local_network`/`admin_token` gera token com `sub` literal e `act.method` correspondente; `perms` = `granted ∩ efetivas(ctx)` (em LAN, `:read` e `:runs_operate` são `true`, `:iam_admin` não). Qualquer cliente da LAN que alcance o gateway recebe token para plugins `enabled`: mesma confiança que ele já tem na API do Wally. Plugins MUST tratar `act.method = "local_network"` como identidade não autenticada de usuário.

### 6.4 Chaves, JWKS e rotação

- Arquivo `<data_dir>/plugin-sts-keys.json`, `0600`: `{"v":1,"keys":[{"kid","created_at","retire_at","d","x"}]}` (`d`/`x` base64url de 32 bytes), gerado com `:crypto.generate_key(:eddsa, :ed25519)` na primeira subida de `PluginHost`.
- `kid` = base64url(SHA-256(JWK canônico `{"crv":"Ed25519","kty":"OKP","x":"<x>"}`)) — thumbprint RFC 7638.
- **[1A] (E-13)** O arquivo de chaves MUST ser criado com modo `0600` **antes** de receber conteúdo (tmp em diretório `0700`, `chmod` antes do `write`, depois `rename`; `umask 077` no processo). A chave privada em `:persistent_term` é risco aceito. Qualquer verificação de JWS própria do Wally MUST rejeitar `crit`, `jku`, `jwk`, `x5u`, `x5c`, `alg` ≠ `EdDSA`, `kid` desconhecido, base64url não canônico, ≠ 3 segmentos, cabeçalho diferente de exatamente `{alg,typ,kid}` e assinatura ≠ 64 bytes; `kid` MUST ser usado somente como chave de `Map.fetch`.
- Rotação automática a cada **30 dias** (`WALLY_PLUGIN_STS_ROTATE_DAYS`, 1–365) e manual (`POST /api/v1/plugin-sts/rotate`). Assina-se sempre com a chave **mais nova**. A anterior permanece publicada por **24 h** (≥ TTL 60 s + cache do JWKS 300 s + skew 60 s, com folga) e depois é removida. No máximo 3 chaves publicadas. **[1A] (E-13)** `POST /api/v1/plugin-sts/rotate` com `{"revoke_previous":true}` remove a chave anterior do JWKS **imediatamente** (rotação de emergência; tokens em voo ficam inválidos ≤ 60 s) e audita `plugin.sts.rotate` com `revoked_previous`.
- JWKS (`GET /api/v1/x/.well-known/jwks.json`, público): `{"keys":[{"kty":"OKP","crv":"Ed25519","x":"…","kid":"…","use":"sig","alg":"EdDSA"}]}`; `Cache-Control: public, max-age=300`; ≈ 1 KiB.
- Plugins MUST refazer o fetch do JWKS ao ver `kid` desconhecido (com no máximo 1 refetch/10 s).

---

## 7. Credencial de volta (plugin → Wally)

### 7.1 Formato e armazenamento

`wally_plg_<prefix8>_<secret>` onde `prefix8` = 8 hex aleatórios (índice não secreto) e `secret` = 32 bytes aleatórios em base64url (43 chars). Armazena-se `{prefix, salt(16B), hash = SHA-256(salt ‖ chave_completa), created_at, revoked_at}`; comparação em tempo constante (`Plug.Crypto.secure_compare`). A chave tem 256 bits de entropia, portanto hash rápido salgado é suficiente (Argon2 seria custo sem ganho). Mostrada **uma vez** (enable/rotate). Rotação gera nova chave e invalida a antiga **imediatamente** (sem sobreposição; o time dono redeploya o segredo). Revogação: `DELETE …/credentials/api_key`, `disable` (rejeitada com `plugin_disabled`) e `DELETE` do plugin.

### 7.2 Reconhecimento em `resolve_auth_context`

**[1A] (E-14)** Todo `Authorization: Bearer` que comece com `wally_plg_` MUST ser resolvido **exclusivamente** pelo ramo `plugin_key`: falha, plugin inexistente ou `WALLY_PLUGINS_DISABLED=1` → 401 **sem consultar Salus/OIDC/introspection** (zero chamadas ao IdP; o segredo nunca vai ao IdP). Falhas de autenticação `plugin_key` têm rate limit **por IP** (20/10 s → 429). Prefixo inexistente MUST executar uma comparação com hash fictício (tempo constante). `Authorization` nunca em `Logger`; metadata de crash filtrada.

Nova ramificação, **logo após** `admin_token` e **antes** de `salus_bearer`/`oidc_bearer` (senão o prefixo seria enviado à introspection do Salus): `Authorization: Bearer wally_plg_…` → `{:ok, %{method: "plugin_key", principal: %{"plugin_id" => id, "perms" => granted, "pipeline_scope" => scope}}}`. Chave inexistente/revogada → 401 `unauthorized`; plugin `disabled` → 401 `plugin_disabled`. Limite de taxa: 20 req/s por plugin (balde com rajada 40) → 429.

### 7.3 Por que nunca herda `:vault_manage`/`:iam_admin`

**Modo *service* (E-04 / E-20, aplicada)**: API key **sem** `X-Wally-On-Behalf-Of` MUST permitir somente **leitura de metadados**: `pipelines:read`, `runs:read`, `runners:read`, `events:read`, sempre confinada a `pipeline_scope`. Em modo service, `runs:trigger`, `runs:logs:read` e `runs:artifacts:read` MUST ser negados com `403 obo_required`, mesmo se *granted*. Toda escrita, log e artefato exigem OBO válido.

`permission_allowed?/2` tem cláusula final `_ -> false`. A 1A MUST adicionar **somente** estas cláusulas, em lista fechada:
- `permission_allowed?(%{method: "plugin_key"} = ctx, :read)` → `true` se `granted` contém ao menos uma permissão de leitura;
- `permission_allowed?(%{method: "plugin_key"} = ctx, :runs_operate)` → `true` se `"runs:trigger" in granted`;
- **não** haver cláusula para `:iam_admin`, `:vault_manage`, `:pipelines_write`, `:token_api` (caem em `false`).
Além disso, o *plug* de allowlist (5.6, módulo `WallyWest.PluginPlug`, 1A) é aplicado a `plugin_key` **antes** do roteamento: qualquer rota fora de `@fetch_allowlist(granted)` → 403 `plugin_scope_denied`; as cláusulas novas MUST vir **antes** da cláusula `_ -> false`. `Acl` MUST ser estendido (`acl.ex`, 1A) para `method: "plugin_key"`: sem OBO, `visible_pipelines` = pipelines em `pipeline_scope`; `can_operate?` é sempre `false` sem OBO.

### 7.4 OBO por referência (`X-Wally-On-Behalf-Of`)

Problema: a API key sozinha daria ao backend a visão de `pipeline_scope` (potencialmente ampla) mesmo ao servir um usuário com ACL menor. Solução: ao emitir o token do gateway, `PluginHost` grava em ETS `:wally_west_plugin_delegations` o registro `{jti, plugin_id, ctx_snapshot(method, principal), perms, expires_at = exp + 60 s}`. O backend chama o Wally com `Authorization: Bearer wally_plg_…` **e** `X-Wally-On-Behalf-Of: <JWT recebido>`. O Wally verifica assinatura própria, `aud` = plugin da chave, `exp` e a existência do `jti` na tabela; então processa a requisição com o `ctx_snapshot` do usuário (ACL/RBAC reais) com `perms` do token (nenhum privilégio extra), `method` continua `plugin_key` para auditoria (`actor = plugin:<id> obo <sub>`). Sem o cabeçalho → modo *service* (`pipeline_scope`). Desinstalar/desabilitar purga a tabela daquele plugin (efeito imediato, não ≤ 60 s).

**[1A] (E-04, aplicada) Regras adicionais de OBO**:
- **Autoridade**: o `jti` (lookup em ETS) é a autoridade; a verificação de assinatura, quando feita, usa parser estrito (E-13). `aud` do token MUST ser `plugin:<id da API key>`; `max_uses` por `jti` = 200 dentro de `exp`; `jti` de outro plugin/expirado/adulterado/após `disable` → 401.
- **Tetos**: 500 delegações por plugin e 50 por `sub` (evict do mesmo `sub` primeiro, sem expulsar delegações de outros usuários); teto global 10 000 (varredura a cada 30 s).
- **Autoria e SoD**: com OBO, `Gate.identity(ctx)` MUST ser calculada sobre `ctx_snapshot` (principal humano real); o run criado MUST gravar `triggered_by = Gate.identity(snapshot)` e `via_plugin = <id>`. É **PROIBIDO** gravar o plugin como autor (não existe autor `plugin:<id>` verificável). `Gate.author_forbidden?/2` continua avaliado contra a identidade humana, de modo que quem disparou via plugin **não** possa aprovar o gate (`forbid_trigger_author`). A autorização do disparo MUST ser `Acl.can_operate?(snapshot, origin)` **e** pipeline ∈ `pipeline_scope` **e** `runs:trigger ∈ perms` do token OBO.
- **Corpo do trigger**: somente o subconjunto que a UI nativa envia (`pipeline_id`, `ref`/`revision` opcionais, `params` com chaves declaradas na pipeline); `env`, `steps`, `secrets`, `triggered_by`, `via_plugin` no corpo → 422 `plugin_scope_denied`. (Vale também para `api.fetch` do host, 10.4.)

---

## 8. Gateway

### 8.1 Regras de proxy

1. Rota: `/api/v1/x/<id>/<path>`; `id` deve estar `enabled` com `backend` (senão 404 `plugin_not_found` ou 503 `plugin_disabled`). Autenticação do usuário pelo `resolve_auth_context` normal; `:read` para `GET/HEAD`, `:runs_operate` para métodos que mutam. `method: "plugin_key"` MUST NOT usar o gateway (403).
2. Métodos: `GET HEAD POST PUT PATCH DELETE`. `OPTIONS/TRACE/CONNECT` → 405.
3. **[1A] URL de destino (E-01, aplicada)** é construída **somente** por: `base = backend.url` (já canonizada na instalação) + `/` + `segmentos` + `?` + `query`. O gateway MUST: (a) obter `path_info` do `Plug.Conn` (segmentado e decodificado **1×**) e rejeitar com `400 bad_request` qualquer segmento vazio, `.` ou `..`, que contenha `/`, `\`, `%`, NUL, byte `< 0x20`, `0x7F` ou espaço, ou não seja UTF-8 válido; (b) **recodificar** cada segmento com percent-encoding estrito (`unreserved` de RFC 3986; todo o resto `%XX` maiúsculo) antes de concatenar; (c) rejeitar `query_string` > 4 KiB, com qualquer byte fora de `[A-Za-z0-9\-._~%!$&'()*+,;=:@/?]` ou com `%` não seguido de 2 hex (`%0d`/`%0a`/`%00` recusados); (d) nunca usar `request_path` bruto. Nenhum byte `\r`, `\n` ou NUL pode alcançar o socket do backend (T-01). O `backend.url` pode ter prefixo de caminho; o gateway não sobe acima dele.
4. **Cabeçalhos repassados ao backend** (lista fechada): `Accept`, `Accept-Language`, `Content-Type`, `If-None-Match`, `If-Match`, `Idempotency-Key`, `Traceparent`, `Tracestate`, `User-Agent` (substituído por `wally-west/<vsn>`), mais os adicionados: `X-Wally-Plugin-Token: <JWT>`, `X-Wally-Plugin-Id: <id>`, `X-Request-Id` (gera se ausente), `X-Forwarded-For` (**= `conn.remote_ip`**, substituindo qualquer valor recebido, salvo `WALLY_TRUSTED_PROXIES`), `X-Forwarded-Proto`, `X-Wally-Hop: 1`.
   **[1A] (E-01) Gramática dos valores repassados**: `Content-Type` ≤ 128 chars, regex `^[A-Za-z0-9!#$&^_.+-]+/[A-Za-z0-9!#$&^_.+-]+(; ?[A-Za-z0-9_-]+=("[^"\r\n]*"|[A-Za-z0-9!#$&^_.+-]+))*$`; `Accept`/`Accept-Language` ≤ 256 chars ASCII imprimível; `Idempotency-Key` ≤ 64, `^[A-Za-z0-9_-]+$`; `If-Match`/`If-None-Match` ≤ 256 sem CR/LF; `Traceparent` `^[0-9a-f]{2}-[0-9a-f]{32}-[0-9a-f]{16}-[0-9a-f]{2}$`; `Tracestate` ≤ 512 ASCII imprimível. Valor inválido → cabeçalho **omitido** (e `400` para `Content-Type`). Cabeçalhos duplicados colapsam para o primeiro valor válido. `X-Wally-Hop` presente na **entrada** → `508 plugin_gateway_loop` (verificado antes da remoção de `X-Wally-*`).
5. **Removidos sempre**: `Authorization` do usuário (**jamais** repassado, MUST ser testado), `Cookie`, `Proxy-*`, `Host` (reescrito), `Connection`, `Upgrade`, `TE`, `Trailer`, `Transfer-Encoding`, `Expect`, `Via`, `Forwarded`, `Content-Length` original (recalculado), `X-Wally-*` de entrada (qualquer caixa, anti-spoof) e qualquer outro não listado. O backend vê exatamente 1 `Host`, 1 `Content-Length` e `Connection: close`.
6. **Limites**: corpo de requisição ≤ **1 MiB** (413 `gateway_request_too_large`, sem encaminhar); resposta ≤ **4 MiB** (leitura em *streaming* com contagem; excedeu → 502 `gateway_response_too_large`); *connect timeout* 2 s; timeout total = `backend.timeout_ms` (padrão 15 s; teto 30 s) → 504 `plugin_backend_timeout`.
7. **Sem redirect** (`autoredirect: false`): resposta 3xx → 502 `plugin_backend_redirect_blocked` (a `Location` não é seguida nem repassada).
8. **Resposta ao cliente**: repassa status e `Content-Type`/`ETag`/`Content-Language`/`Retry-After`/`Cache-Control` (forçado a `private, no-store` se o backend não declarar); **remove** `Set-Cookie`, `WWW-Authenticate`, `Location`, `Content-Security-Policy`, `Refresh`, `Access-Control-*`. Adiciona `X-Content-Type-Options: nosniff` e `Content-Security-Policy: default-src 'none'; sandbox`. `Content-Type` fora de `{application/json, text/plain, text/csv, image/png, image/jpeg, image/webp, application/octet-stream}` é rebaixado para `application/octet-stream` com `Content-Disposition: attachment`.
9. Taxa: balde de 30 req/s com rajada 60 por `(plugin, principal)` (ETS) → 429.
10. Auditoria: não registra cada chamada (volume); registra negações e mudanças de circuito. Métricas Telemetry por plugin: contagem por classe de status, latência, tamanho.
11. **[1A] (E-16, TM-31)** O gateway, o health check e o cliente de webhooks MUST NOT registrar em log: query string, cabeçalhos `X-Wally-*`/`Authorization`, corpos de requisição/resposta; erros de `:httpc` sanitizados.
12. **[1A] (E-11)** Máximo de **64 requisições simultâneas por plugin** (excedeu → 429 `rate_limited`). `Content-Length` declarado > limite de resposta → cancelar a conexão.

### 8.2 Anti-SSRF e IP-pinning

- **[1A] (E-02, aplicada) Cliente único**: o gateway, o *health check* e a entrega de webhooks MUST usar **um único** cliente, `WallyWest.PluginHttp`, que MUST chamar `Integrations.resolve_pinned_extension_url/2` (com `opts`: `allow_private`, `allow_loopback`, `deny_ports`, `deny_local_listeners`, `allow_list`) e **conectar no IP validado** mantendo `Host`/SNI originais (DNS resolvido a cada requisição; **todos** os IPs validados). `PluginHttp` suporta `GET/HEAD/POST/PUT/PATCH/DELETE`, cabeçalhos próprios, *streaming* contado e `Content-Length` explícito.
- **IPs privados — opção A com `backend_ack` (decisão do usuário a)**: `allow_private` libera **somente** as faixas RFC 1918 (`10/8`, `172.16/12` e `192.168/16`) e ULA `fc00::/7` **exceto** `fd00:ec2::/32`, e **somente** para plugin cujo `enable` trouxe `backend_ack` válido (5.4; sem ack → `backend_ack_required`), auditado. Variável `WALLY_PLUGIN_ALLOW_PRIVATE_BACKENDS` (padrão `true`) é apenas o interruptor global; com `false`, nenhum destino privado é aceito.
- **Sempre bloqueados** (independente de qualquer flag): `0.0.0.0/8`, `100.64.0.0/10` (CGNAT, inclui `100.100.100.200`), `169.254.0.0/16` (metadata), `fe80::/10`, `192.0.0.0/24`, `192.0.0.192/32`, `192.88.99.0/24`, `198.18.0.0/15`, `168.63.129.16/32`, `224.0.0.0/3`, `ff00::/8`, `::`, `::/96`, `::ffff:0:0/96` (decodificar e aplicar as regras ao IPv4 embutido), NAT64 `64:ff9b::/96` e `64:ff9b:1::/48`, 6to4 `2002::/16`, Teredo `2001::/32`, `fd00:ec2::/32`; loopback só com `WALLY_PLUGIN_ALLOW_LOOPBACK=1` (dev).
- **Portas de infra sempre negadas** (`@infra_denied_ports`, extensível por `WALLY_PLUGIN_DENY_PORTS`): `22, 23, 25, 111, 135, 139, 445, 2049, 2375, 2376 (Docker), 2379, 2380, 3306, 5432, 5984, 6333, 6334 (Qdrant), 6379, 6443, 8006 (Proxmox), 8086, 9200, 9300, 10250, 11211, 27017` e `8460..8463` (Salus 8460/8461 e vizinhas). **Self-loop**: negado qualquer destino cujo IP resolvido pertença a **uma interface local** do host do Wally **e** cuja porta seja de escuta do Wally (HTTP/controller/runner); defesa adicional `X-Wally-Hop` (8.1).
- **Allowlist opcional**: se `WALLY_PLUGIN_BACKEND_ALLOW` (lista `cidr[:porta]|host[:porta]`) estiver definida, ela vira **obrigatória** (nega tudo que não casar, inclusive privados com ack).
- **HTTPS (decisão a)**: `http://` só é aceito se **todos** os IPs resolvidos forem privados/loopback permitidos; destino público exige `https://` (`https_required`). Validação TLS completa (`verify_peer`, hostname) sempre.
- URLs validadas **exclusivamente** pelo parser canônico (2.1 item 8). Respostas ≥ 300 → `plugin_backend_redirect_blocked`.
- `backend.url` é validado na instalação **e** em toda requisição; falha → `backend_url_blocked` (422 no install; 502 `plugin_backend_error` em runtime).

### 8.3 Saúde e circuit breaker

- `PluginHost` consulta `GET backend.url + backend.health` a cada 30 s para plugins `enabled` com backend (via `Task.Supervisor`, timeout 3 s, sem token, sem cookies; 2xx = ok). Estado público: `healthy` (último ok), `degraded` (1–2 falhas), `down` (≥ 3), `none` (sem backend).
- Circuit breaker por plugin em ETS (**E-11 aplicada**): contam como falha **apenas** erro de conexão, timeout e respostas `502/503/504`; `500` e demais `5xx` aplicacionais e todo `4xx` **não** contam. **Abre** após 5 falhas em 30 s originadas de **pelo menos 3 `sub` distintos**, ou após 3 falhas consecutivas do *health check*; aberto por 30 s; depois *half-open* com 1 sonda; sucesso fecha. Rate limit por principal antes do breaker. Aberto → 503 `plugin_backend_unavailable` com `Retry-After`, sem tocar o backend.
- Backend caído: frontend do plugin continua servido; só `api.backend` retorna erro; webhooks entram em retry (seção 9); a SPA exibe selo `down`; o Wally nunca fica indisponível por causa de um plugin (nenhuma chamada do gateway ocorre no processo `PluginHost`; todas rodam no processo da requisição Bandit).

---

## 9. Webhooks de eventos para o backend

1. **Quem recebe**: plugins `enabled` com `backend` e `events[]` não vazio (e `events:read` granted).
2. **Origem**: `PluginEvents` assina `WallyWest.Events` (Registry) e traduz: `run_updated` com transição de status → `run_created` (queued), `run_started` (running), `run_finished` (succeeded/failed/cancelled), `approval_pending` (waiting_approval); `pipeline_updated` → `pipeline_updated`. `job_log` e `job_updated` **não** são enviados (volume e vazamento de logs).
3. **Filtro/ACL**: webhooks não têm usuário. Entrega-se somente se `pipeline_id ∈ pipeline_scope` do plugin (escolhido pelo admin no `enable`, sem default; `"all"` com confirmação textual). Payload contém apenas metadados (`pipeline_name`/`revision` podem ser sensíveis e constam do consentimento), nunca logs, `env`, `steps`, `triggered_by.email` ou segredos.
4. **Requisição**: `POST backend.url + events_path`, `Content-Type: application/json`, corpo ≤ 16 KiB:

```json
{"v":1,"id":"<delivery uuid>","type":"run_finished","occurred_at":"iso8601","plugin":"<id>",
 "data":{"pipeline_id":"…","pipeline_name":"…","run_id":"…","status":"failed","revision":"…","duration_ms":1234}}
```

   Cabeçalhos: `X-Wally-Event: <type>`, `X-Wally-Delivery: <id>`, `X-Wally-Signature: t=<unix>,v1=<hex>`.
5. **Assinatura**: `v1 = HMAC-SHA256(webhook_secret, "<t>.<corpo bruto>")` em hex minúsculo (reuso de `Notifications.hmac_sha256_hex/2`, base string diferente de `notifications.ex` por incluir o timestamp). Durante a sobreposição pós-rotação (24 h) enviar **duas** assinaturas: `t=<ts>,v1=<novo>,v1=<antigo>`. O receptor MUST comparar em tempo constante e **rejeitar** `|now − t| > 300 s` (anti-replay) e `delivery id` já visto (idempotência).
6. **Retries**: 3 tentativas (imediata, +5 s, +30 s, com jitter ±20 %); sucesso = 2xx; `408/425/429/5xx`/timeout/conexão → retry; `410` → pausa as entregas do plugin até novo `enable`; demais 4xx → descarta. Timeout 5 s por tentativa; no máximo 4 entregas simultâneas por plugin; fila em memória de 1 000 itens por plugin (estourou → descarta o mais antigo e incrementa métrica `plugin_webhook_dropped`). **Semântica: at-least-once, melhor esforço, sem persistência entre reinícios** (documentar; o plugin deve reconciliar via API se perder eventos).
7. Mesmo cliente IP-pinned do gateway; circuito aberto suspende as tentativas.
8. `GET …/deliveries` (admin) expõe `{id,type,status,attempts,last_error,at}` das últimas 50 entregas (sem payload). **[1A] (TM-24, E-16, E-18)** `last_error` truncado a 200 chars, **sem corpo** do backend, renderizado com `textContent`; `Host` e `Content-Length` explícitos no POST; teto de resposta lida; teto **global** de 64 entregas em voo (`PluginTaskSupervisor`); `webhook_secret` com 32 bytes de `:crypto.strong_rand_bytes/1` (E-15; não exportado no backup, 4.2). **[1D]** O receptor de referência MUST manter cache LRU de `delivery id` (10 000/10 min), `secure_compare` e rejeitar `t` fora de 300 s.

---

## 10. Protocolo `postMessage` do sandbox e SDK JS

### 10.1 Handshake

1. O host cria o iframe: `sandbox="allow-scripts"` (nenhum outro token), `referrerpolicy="no-referrer"`, `allow=""`, `src="/plugin-host/<id>/<sha>/shell.html#n=<nonce>&p=<point>&e=<extId>"`. O `nonce` (≥ 128 bits, `crypto.getRandomValues`) vai no **fragmento** (não trafega ao servidor).
2. O SDK no iframe lê o fragmento e envia `{"v":1,"type":"ready","nonce":"<n>"}` para `parent` com `targetOrigin` = origem do script do SDK (`new URL(document.currentScript.src).origin`) (**[1B] E-06**).
3. O host valida (10.3) e cria um `MessageChannel`; entrega `port2` ao plugin dentro do `init`: `contentWindow.postMessage({"v":1,"type":"init","ctx":{identity,lang,theme,point,extension_id,data,perms}}, "*", [port2])` — **a única chamada com `"*"`**. **Todas** as mensagens seguintes (requests, respostas, eventos) trafegam pela porta; após o `init` o host MUST ignorar qualquer `message` em `window` e o SDK MUST ignorar `message` em `window` (só usa a porta; isso também isola iframes irmãos). Só então o SDK chama o `extensions[extId]` registrado.
4. Cada iframe tem seu nonce; reload gera novo nonce. **[1B]** O host aceita **um** `ready` por `load`; segundo `ready` → descartado e conta violação; um segundo `load` do iframe (navegação) → o iframe é **removido**; `ready` não recebido em 5 s → iframe descartado.

### 10.2 Envelopes

Requisição (plugin → host, **pela porta**): `{"v":1,"id":"<string ≤64>","type":"request","method":"<m>","params":{}}` (o nonce só existe no `ready`; o canal privado da porta substitui a checagem por mensagem).
Resposta (host → plugin): `{"v":1,"id":"<mesmo id>","ok":true,"result":…}` ou `{"v":1,"id":"…","ok":false,"error":{"code":"…","message":"…"}}`.
Evento (host → plugin): `{"v":1,"type":"event","name":"<evento>","data":{…}}`.
Mensagem com `v` ≠ 1, campos extras no envelope, `id` repetido pendente ou `method` fora da lista → `error.code = "bad_request"` (ou descarte silencioso se origem/nonce inválidos).

### 10.3 Validação de origem e abuso (host)

Para o `ready` recebido em `window`: (1) `event.source === iframe.contentWindow` do iframe conhecido; (2) `event.origin === "null"` (origin opaca); (3) `message.nonce` igual ao do iframe (comparação em tempo constante); (4) `v === 1`. Falha em (1)–(3): **descartar sem resposta**; `origin` ≠ `"null"` é ignorado mesmo com nonce correto. O nonce é visível ao plugin (não é credencial contra ele) e não vaza pela rede (fragmento, `Referrer-Policy: no-referrer`).
**[1B] (E-06)** Validação de cada mensagem recebida pela porta: valor **JSON puro** (objeto cujo protótipo é `Object.prototype`; arrays; `string`; `number` finito; `boolean`; `null`), profundidade ≤ 8, ≤ 1000 chaves/itens, `JSON.stringify(...)` ≤ 1 MiB medido em `try/catch`; chaves `__proto__`, `constructor`, `prototype` → `bad_request`; `Map`, `Set`, `Date`, `Blob`, `File`, `ArrayBuffer`, typed arrays, funções, ciclos → `bad_request`. O host copia o valor para um objeto novo (`Object.create(null)`/`Object.fromEntries`) antes de usar. **O SDK não é fronteira de segurança**: o enforcement é 100 % do host e a conformidade MUST ser testada com um cliente de protocolo **cru** (sem SDK).
Rate limit: balde de 50 msg/s (rajada 100) por iframe; excedeu → `rate_limited`; 10 violações em 10 s → host remove o iframe e mostra erro; `ui.toast` ≤ 3 por 10 s. **[1B] Quotas (E-06)**: ≤ 10 `api.fetch`/s e ≤ 5 em voo por plugin; `api.backend` ≤ 10/s; **máximo 12 iframes simultâneos** (13º recusado); o host MUST renderizar um **cabeçalho próprio** (nome do plugin + selo `sandboxed`) que o iframe não pode cobrir; `ui.toast` MUST ser prefixado com `[<plugin>]`; `entry_url`/`shell_url` do registry validados por regex antes de uso.

### 10.4 Lista fechada de métodos

| Método | `params` | `result` | Autorização no host |
|---|---|---|---|
| `api.fetch` | `{path, method?="GET", query?, body?}`; `path` casa com a **regex por rota** da allowlist (5.6) das permissões granted (nunca `startsWith`; sem `?`/`#`/CR/LF/`..` no `path`); `query` só por objeto → `URLSearchParams`; `body` só para `runs:trigger` (POST), restrito ao subconjunto de 7.4 (**TM-23**) | `{status, headers:{content-type,etag}, json?\|text?}` (≤ 1 MiB) | allowlist no cliente **e** no servidor (`X-Wally-Plugin-Id`) |
| `api.backend` | `{path, method?, headers?:{content-type,accept,idempotency-key}, body?: string\|object}` | `{status, headers, json?\|text?\|base64?}` (≤ 4 MiB) | via gateway (`/api/v1/x/<id>/…`); erros do gateway mapeados em `error.code` |
| `identity.get` | `{}` | `{user:{id,name}, lang, theme, perms:[…], can_operate:bool}` | sempre |
| `navigate` | `{hash}` com regex `^#/[A-Za-z0-9/_?=&.%-]{0,200}$`; `#/x/<outro-id>` permitido; nunca URL absoluta/`javascript:` | `{}` | sempre |
| `events.subscribe` | `{types:[...]}` ⊆ `events` do enum e exige `events:read`; lista vazia cancela | `{subscribed:[…]}` + eventos `event` | `events:read` |
| `ui.resize` | `{height:int}` (clamp 120–4000; 120–600 em `home.card`) | `{}` | sempre |
| `ui.toast` | `{kind:"info"\|"success"\|"warn"\|"error", text:string ≤200}`; renderizado com `textContent` | `{}` | sempre |

Eventos SSE entregues via `events.subscribe` já vêm filtrados por ACL do usuário no host; o host remove campos fora do contrato de 9.4 (`job_log` nunca é encaminhado).

### 10.5 API pública `wally-plugin-sdk.js` (classic script, expõe `window.WallyPluginSDK`)

```ts
declare const WallyPluginSDK: {
  version: "1";
  definePlugin(spec: PluginSpec): void;
};

interface PluginSpec {
  id: string;                                   // MUST == manifest.id
  extensions: Record<string, ExtensionRenderer>; // chave = extensions[].id do manifesto
}
type Cleanup = () => void;
type ExtensionRenderer = (root: HTMLElement, ctx: PluginContext) => void | Cleanup | Promise<void | Cleanup>;

interface PluginContext {
  point: "page" | "pipeline.tab" | "run.panel" | "home.card";
  extensionId: string;
  lang: "pt-BR" | "en";
  theme: "dark" | "light";
  identity: { user: { id: string; name: string }; perms: string[]; canOperate: boolean };
  data: PageData | { pipeline: Pipeline } | { run: Run; jobs: Job[] } | { summary: Summary };
  api: {
    fetch<T = unknown>(path: string, init?: { method?: "GET" | "POST"; query?: Record<string, string>; body?: unknown }): Promise<ApiResult<T>>;
    backend<T = unknown>(path: string, init?: { method?: string; headers?: Record<string, string>; body?: string | object }): Promise<ApiResult<T>>;
  };
  events: {
    on(type: PluginEventType, fn: (e: PluginEvent) => void): () => void;  // wrapper de events.subscribe
  };
  ui: {
    resize(heightPx: number): void;
    toast(kind: "info" | "success" | "warn" | "error", text: string): void;
  };
  navigate(hash: string): void;
}
interface ApiResult<T> { status: number; headers: Record<string, string>; json?: T; text?: string }
type PluginEventType = "run_created" | "run_started" | "run_finished" | "approval_pending" | "pipeline_updated";
class PluginError extends Error { code: string }    // todo erro do host vira PluginError(code)
```

Normas: (1) `definePlugin` MUST ser chamado exatamente uma vez no carregamento do `entry`; (2) no sandbox, `root` = `document.body`; no `trusted`, um `div` fornecido pelo host sem garantia de Shadow DOM; (3) `Cleanup` é chamado em troca de rota/desmontagem; (4) o SDK MUST usar somente `postMessage` no sandbox e `fetch` same-origin no `trusted`, com a **mesma** assinatura; (5) o SDK não pode usar `eval`, `Function`, estilos inline nem `innerHTML` com dados não confiáveis; (6) `wally-plugin-ui.css` fornece classes `wp-*` (botão, tabela, card, badge, grade) sobre tokens Carbon `#161616`.

---

## 11. Modelo CI/CD-First 100% Desabilitado no Dia 0, Catálogo Nativo e Navegação

- **Aposentadoria do legado declarativo**: o antigo módulo `Extensions` e os recursos associados foram integralmente removidos em favor de um único modelo de pacote `.tgz` com `wally-plugin.json` v1 (Camada 1 zero-daemon e Camada 2 com backend HTTP externo).
- **Dia 0 Zero-Ruído**: na instalação limpa, **nenhum plugin nasce habilitado** (`state: "disabled"`), nenhuma aba extra aparece em Pipelines ou Runs, nenhum card extra entra em `#/inicio` e nenhum atalho extra entra na barra lateral principal (`pin_to_menu: false` por padrão).
- A estação **Plugins** (`#/plugins`) tem exatamente **duas abas**: **`Catálogo & Instalados · Desenvolver (SDK)`** (`Catalog & Installed · Develop (SDK)`).
  - **Catálogo & Instalados**: plugins instalados (estado, versão, `bundled`, `pin_to_menu`, isolamento, saúde, permissões concedidas; ações admin: `Abrir página`, `Habilitar`, `Desabilitar`, `Desinstalar`, `Rotacionar chave`/`Rotacionar webhook` e `+ Instalar pacote` com SHA-256 obrigatório) + seção **Catálogo Nativo CI/CD (Desabilitado por padrão)** exibindo qualquer um dos 3 pacotes `priv/bundled-plugins/*.tgz` (`artifact-inspector`, `dora-delivery`, `finops-estimator`) ainda não instalados.
  - **Desenvolver (SDK)**: guia rápido + manifesto `wally-plugin.json` v1 de exemplo + comandos CLI + link para `#/docs/sdk-plugins-acoplamento-codigo` + JWKS URL + últimas 50 entregas de webhook (admin).
- Itens de plugin `page` abrem sempre por `#/plugins` → `Abrir página` (`#/x/<id>/`) e **só** entram na barra lateral esquerda sob **Plugins** quando `pin_to_menu: true` (e `ext.menu != false`), com rótulo do `title` no idioma ativo da SPA.
- CLI `./bin/wally plugin-packages catalog | install-bundled <id> [--actor <nome>] [--force-downgrade] | install <arquivo.tgz> --sha256 <hex> | list | show <id> | enable <id> [--grant …] [--pipeline-scope …] [--backend-ack host:port:ip,…] [--pin-to-menu|--no-pin-to-menu] [--trusted --confirm-id <id> --consent-sha256 <hex>] | disable <id> | uninstall <id> | rotate-key <id> | rotate-webhook <id> | sts-rotate [--revoke-previous]`.

---

## 12. Matriz de OWNERSHIP disjunta

Regra de ouro: **nenhum arquivo tem dois donos**. Quem precisar de mudança em arquivo alheio abre emenda (seção 16) ou pede ao dono.

| Onda | Dono (arquivos exclusivos) |
|---|---|
| **1A Backend Elixir** | **Novos**: `lib/wally_west/plugin_host.ex`, `plugin_manifest.ex`, `plugin_packages.ex`, `plugin_package_extract.ex` (E-07), `plugin_sts.ex`, `plugin_gateway.ex`, `plugin_http.ex` (E-02, cliente único), `plugin_plug.ex` (allowlist/`X-Wally-Plugin-Id`, E-04/E-12), `plugin_events.ex`, `priv/schemas/wally-plugin.v1.schema.json`, `test/wally_west/plugin_*_test.exs`. **Edições**: `lib/wally_west/router.ex` (**somente 1A**: rotas, *plugs*, cláusulas `plugin_key`, override de cabeçalhos **dentro do handler** do shell, `resolve_auth_context`, `/sdk/*` e `/fonts/*` com ACAO, `Plug.Parsers` `application/gzip`), `lib/wally_west/openapi.ex`, `lib/wally_west/backup.ex`, `lib/wally_west/application.ex`, `lib/wally_west/acl.ex`, `lib/wally_west/gate.ex` (**E-04**: `triggered_by` do snapshot humano + `via_plugin`; `author_forbidden?` inalterado em semântica), `lib/wally_west/integrations.ex` (apenas `opts` do resolvedor pinned), `lib/wally_west/contract.ex` (se existir e listar rotas), `bin/wally`, `mix.exs` (somente se necessário; sem novas deps de rede), `config/*.exs` (envs da seção 15) |
| **1B Frontend SPA** | **Novos**: `frontend/sdk/wally-plugin-sdk.js`, `frontend/sdk/wally-plugin-ui.css`, `frontend/ui/plugin-host.js`. **Edições**: `frontend/ui/platform-extensions.js`, `frontend/app.js` (**somente 1B**), `frontend/app.css`, `frontend/index.html` **apenas linhas ≥ 22** (as linhas 9–21 são intocáveis; inclui cache-buster `craftNN`), `test/**/*plugin*host*` do harness Node VM (se houver), nenhum outro arquivo de `frontend/` |
| **1C Salus IAM** | **Somente** repositório `salus-iam-auth` (P0-1 `PATCH/DELETE /apps/{client_id}`, `:rotate-secret`, `allowed_audiences`/TTL no DTO; P0-2 enforcement em `client_credentials` e token exchange), com testes. Nenhum arquivo do Wally |
| **1D Exemplo SDK** | **Somente** `examples/plugins/cost-explorer/**` (manifesto, frontend IIFE, backend Rust/axum validando o JWT offline, Dockerfile/compose, README, script de empacotamento em Rust ou `Makefile`) |
| **Onda 2** | `test/e2e/**` e demais testes (tester); `docs/**` exceto este arquivo e `docs/manifest*.json` (documentação); `deploy/**`, compose/K8s (SRE); relatório de AppSec |
| **Onda 0 (este documento)** | `docs/ARCHITECTURE-plugin-sdk-v080.md` |

Contratos de interface entre donos (congelados): (a) URLs fixas `/sdk/wally-plugin-sdk.js` e `/sdk/wally-plugin-ui.css` (1A gera o shell apontando para elas; 1B entrega os arquivos em `frontend/sdk/`; a 1A MUST verificar que o handler estático existente serve `frontend/sdk/*` em `/sdk/*` e, se não servir, ajustar **somente** `router.ex`); (b) JSON de `GET /api/v1/plugin-registry` (abaixo); (c) ids de extensões `x-<id>-<extId>`.

`GET /api/v1/plugin-registry` → `{"sdk":"1","plugins":[{"id","version","pkg_sha256","isolation":"sandboxed|trusted" ,"title":{…},"health":"…","perms":[…granted],"shell_url":"/plugin-host/<id>/<sha>/shell.html","entry_url":"/plugin-assets/<id>/<sha>/<entry>","extensions":[{"point","id","title":{…},"icon","path?","menu?","when_status?","size?"}]}]}` — somente plugins `enabled`; mesma lista para qualquer papel com `:read`. **E-09/E-16**: o campo `isolation` do registry é sempre o **`isolation_effective`** (manifesto `trusted` sem `grant_trusted`, ou com `WALLY_PLUGIN_ALLOW_TRUSTED` desligado, → `"sandboxed"`); sem `installed_by`/`installed_at` para não-admin.

---

## 13. Processos OTP após a mudança

| Papel | Base CI/CD | SDK de Plugins | Total Ativo (Caminho B) |
|---|---|---|---|
| `all` | 13 + Bandit | `WallyWest.PluginHost`, `WallyWest.PluginEvents`, `{Task.Supervisor, name: WallyWest.PluginTaskSupervisor}` | **16 + Bandit** |
| `controller` | 10 + Bandit | os mesmos 3 | **13 + Bandit** |
| `runner` | 5 | nenhum | **5** (inalterado) |

- Ordem de partida: `PluginHost` depois de `Audit` e `Extensions`; `PluginEvents` depois de `{Registry, EventRegistry}` e `PluginHost`; `PluginTaskSupervisor` antes de ambos.
- `PluginHost` é dono das tabelas ETS públicas com `read_concurrency`: `:wally_west_plugins`, `:wally_west_plugin_breaker`, `:wally_west_plugin_delegations`, `:wally_west_plugin_rate`. Escritas (instalar, habilitar, rotação) serializadas no GenServer; **leituras** (gateway, assets, auth de `plugin_key`) vão direto à ETS (sem gargalo no processo).
- `PluginSts` e `PluginGateway` são módulos sem processo; chave ativa em `:persistent_term` atualizada pelo `PluginHost` na rotação.
- Um teste do harness de supervisão MUST ser atualizado (contagem esperada) pela 1A.
- **Contagem inalterada pelas emendas (v1.1)**: a extração do pacote (E-07), o lock por `id`, o cliente `PluginHttp` e o *plug* de allowlist rodam como `Task` sob `PluginTaskSupervisor` (filhos dinâmicos, não contados) ou no processo da requisição; **não há novo filho do supervisor**: `all` = 17 + Bandit, `controller` = 14 + Bandit, `runner` = 5.

---

## 14. Critérios de aceite (Onda 2)

**Instalação e pacote**
1. Upload válido do `cost-explorer` com SHA-256 correto → 201 `installed`; sem o cabeçalho `X-Wally-Package-Sha256` → 400; hash errado → 422 `package_sha256_mismatch`.
2. Pacotes maliciosos rejeitados sem escrever fora do staging: `../x`, `/etc/passwd`, symlink, hardlink, entradas duplicadas, `%2e%2e`, nome com `\`, bomba de descompressão (> 20 MiB expandido), > 200 arquivos → códigos da seção 5.2.
3. Manifesto com chave extra, permissão fora do enum, `plugin:storage`, `id` com `wally-`, `.html` no pacote, arquivo não listado, hash de asset divergente → 422/400 com `details[]`.
4. Atualização de versão que muda permissões, `isolation`, `backend.url` (origem), `events`, `extensions[].point` ou `vendor`/`homepage` → `disabled` + `needs_reconsent` + `reconsent_reasons[]` (T-07); mudar só `title` mantém `enabled`; versão ≤ atual → 409; DELETE + reinstalação de versão menor → 409 `version_downgrade_blocked`.
5. `plugins.json` e `plugin-packages/*.tgz` têm modo `0600`; `plugins.json` e os `.tgz` aparecem no backup; `plugin-sts-keys.json` **não**; restauração em dir limpo reextrai e verifica.

**Assets, shell e CSP**
6. `/plugin-assets/<id>/<sha>/<entry>` retorna `Content-Type` fixo, `nosniff`, `Cache-Control: public, max-age=86400` (sem `immutable`), CSP `sandbox; default-src 'none'`; sha de versão antiga ou plugin `disabled` → 404; traversal, caminho fora do mapa do manifesto, `.pkg.sha256` e `wally-plugin.json` → 404 (T-17).
7. `shell.html` retorna exatamente os cabeçalhos da 4.5, sem `<script>` inline nem `style=`; `X-Frame-Options: SAMEORIGIN` e `frame-ancestors 'self'` **apenas** nele; demais rotas mantêm `DENY`/`'none'`.
8. `@csp_header` global é idêntico ao do commit base (teste de igualdade de string) e `frontend/index.html` linhas 9–21 têm o mesmo hash que na base.
9. Em navegador real, o iframe sandbox renderiza; `document.cookie` lido de dentro retorna erro de `SecurityError`/vazio; `fetch('/api/v1/pipelines')` de dentro falha (CSP `connect-src 'none'`).

**RBAC e auditoria**
10. Instalar/habilitar/desabilitar/desinstalar/rotacionar: `:iam_admin` apenas; `local_network` → 403; `admin_token` → OK; bearer `roles==["wally:api"]` → 403 (regressão do hotfix).
11. Cada ação da 5.5 gera 1 evento no `audit.jsonl` sem segredos.

**STS e gateway**
12. Token do gateway contém exatamente os claims da 6.1 (teste compara o conjunto de chaves); `exp − iat == 60`; `kid` = thumbprint RFC 7638 do JWKS.
13. O token valida **offline** em Node (`jose`), Go (`go-jose`) e Rust (`jsonwebtoken` ou `ed25519-dalek`) usando só o JWKS.
14. `perms` = interseção: usuário sem `:runs_operate` não recebe `runs:trigger` mesmo se granted; permissão não granted não aparece mesmo que o usuário a tenha.
15. Rotação: após `rotate`, tokens novos usam novo `kid`, o JWKS publica 2 chaves, tokens antigos ainda validam por 24 h; depois a chave antiga some.
16. Sem Salus (LAN e `admin_token`) o token é emitido com `sub` literal e `act.method` correto.
17. Gateway: `Authorization` e `Cookie` do usuário **nunca** chegam ao backend (backend de teste ecoa cabeçalhos); `X-Wally-*` forjado de entrada é descartado; `X-Wally-Plugin-Token` presente.
18. Limites: corpo > 1 MiB → 413 sem tocar o backend; resposta > 4 MiB → 502; backend lento → 504 no tempo configurado; 302 do backend → 502 `plugin_backend_redirect_blocked`; `Set-Cookie` do backend removido.
19. SSRF (T-04/T-05/T-06): `backend.url` apontando para `169.254.169.254`, `100.100.100.200`, `fd00:ec2::254`, NAT64/6to4, `0.0.0.0`, loopback (sem flag), cada porta de `@infra_denied_ports` (inclui 6333/6334, 8006, 2375/2376, 8460/8461), para o próprio Wally (self-loop) ou fora de `WALLY_PLUGIN_BACKEND_ALLOW` (quando definida) → bloqueado; DNS que muda de público para loopback entre chamadas é bloqueado (pinning); IP privado RFC 1918 só é aceito com `backend_ack` válido (sem ack → 422 `backend_ack_required`); `http://` para destino público → 422 `https_required`.
20. Circuito (T-19): 5 falhas (timeout/conexão/502-504) de ≥ 3 `sub` distintos abrem; 10×`500` de um principal **não** abrem; 503 imediato com `Retry-After`; após 30 s uma sonda fecha; 4xx não conta; 65ª requisição simultânea → 429; Wally continua respondendo a outras rotas durante a queda.
21. Plugin `disabled`/desinstalado: gateway 503/404, API key 401, delegações OBO purgadas (chamada com OBO falha imediatamente); tokens já emitidos expiram em ≤ 60 s.

**API key e OBO**
22. API key `wally_plg_…` só é retornada em `enable`/`rotate`; `plugins.json` não contém a chave em claro; após `rotate`, a antiga dá 401 imediatamente.
23. Com a API key: rotas fora da allowlist (`/api/v1/vault*`, `/tokens`, `/extensions*`, `/plugin-packages*`, `/audit`) → 403 `plugin_scope_denied`; `permission_allowed?` com `plugin_key` é `false` para `:vault_manage`, `:iam_admin`, `:pipelines_write`, `:token_api`.
24. Sem `X-Wally-On-Behalf-Of`: dados restritos a `pipeline_scope`. Com OBO válido: ACL do usuário original; OBO com `jti` desconhecido/expirado/de outro plugin → 401.

**Webhooks**
25. Entrega traz `X-Wally-Signature: t=…,v1=…` verificável com o `webhook_secret`; assinatura inválida/`t` fora de 300 s é rejeitada pelo receptor de referência; durante a rotação saem duas `v1`.
26. Retries 3× com backoff; `410` pausa; eventos de pipeline fora de `pipeline_scope` não são enviados; `job_log` nunca é enviado; evento duplicado tem o mesmo `X-Wally-Delivery`.

**Frontend/SDK**
27. Handshake: mensagens com `event.source` errado, `origin` ≠ `"null"` ou nonce errado são ignoradas (teste com iframe forjador); `v:2`, método fora da lista, `id` repetido → `bad_request`.
28. `api.fetch` de plugin sem a permissão → `plugin_scope_denied` (cliente) e, forjando via DevTools com `X-Wally-Plugin-Id`, 403 do servidor.
29. `ui.toast` não interpreta HTML; `navigate` rejeita `https://…` e `javascript:`; `ui.resize` respeita o clamp; flood > 50 msg/s derruba o iframe após 10 violações.
30. Pontos de extensão: `pipeline.tab` mostra apenas pipelines ACL-visíveis; usuário sem acesso à pipeline não vê a aba (nem requisição de dados); `run.panel` não traz `log` sem `runs:logs:read`; `home.card` recebe `summary` da forma da seção 3.
31. Estação `#/plugins` unificada em 2 abas (`Catálogo & Instalados · Desenvolver (SDK)`), 100% desabilitada no Dia 0, `pin_to_menu: false` por padrão e 3 pacotes Camada 1 em `priv/bundled-plugins/*.tgz`; Node VM não encontra `style=` nos fontes novos.

**Processos e geral**
32. `WallyWest.Supervisor` em `WALLY_ROLE=all` tem 16 filhos + Bandit; `controller` 13 + Bandit; `runner` 5.
33. `mix test` completo verde, `mix sobelow` 0 achados, `mix format --check-formatted`, `mix compile --warnings-as-errors`; GitHub Actions e GitLab verdes; versão `0.8.0`.
34. Critério 1 do plano: o `cost-explorer` é criado, empacotado e instalado seguindo só a documentação, sem tocar no código do Wally.

**Emendas de segurança v1.1 (E-17: T-01..T-24 são critérios MUST da Onda 2; texto completo em `THREAT-MODEL-plugin-sdk-v080.md` §10)**
35. (T-01..T-03) Gateway: 25 caminhos hostis (`%0d%0a`, `%00`, `%20`, `%09`, `%2e%2e`, `%5c`, `%2f`, `//`, UTF-8 inválido) → 400 e **zero bytes** no socket do backend; valores hostis de `Content-Type`/`Idempotency-Key`/`Traceparent`/`If-Match` omitidos/400; `x-wally-*` em qualquer caixa/duplicados e XFF forjado descartados; `X-Wally-Hop` → 508.
36. (T-04..T-06) Matriz de ~40 literais de IP × `allow_private`, portas de infra, self-loop, `backend_ack` obrigatório, `WALLY_PLUGIN_BACKEND_ALLOW` obrigatória quando definida, `https_required`, parser diferencial (`http://a\@127.0.0.1/`, `#@`, IDN, ponto final).
37. (T-07) Reconsent por mudança de `backend.url`/`events`/`extensions.point`/`vendor`; (T-08) `plugin_key` sem OBO: trigger/logs → 403 `obo_required`; com OBO: `triggered_by` humano + `via_plugin`; SoD impede aprovação; usuário sem ACL → 403; corpo com `env`/`steps` → 422; (T-09) tetos de OBO (50/`sub`, 500/plugin).
38. (T-10) Override de `X-Frame-Options`/`frame-ancestors` apenas no shell 200 (`/plugin-host/%2e%2e/api/v1/health`, `//plugin-host/x`, shell 404 e `/api/v1/*` mantêm `DENY`/`'none'`).
39. (T-11, T-12) Node VM com cliente de protocolo cru: payloads `__proto__`/`constructor`/`Map`/`Blob`/ciclo/profundidade/2 MiB; segundo `ready`/`load`; após `init` nenhum `postMessage(..., "*")`; quotas (11º `api.fetch`/s, 13º iframe); cabeçalho do host e toast prefixado.
40. (T-13, T-14) `entry_url` hostil não injeta; registry com `isolation_effective`; sem `WALLY_PLUGIN_ALLOW_TRUSTED=1` → **403** `trusted_disabled_by_operator`; sem `confirm_id` → 422.
41. (T-15, T-16) Tarballs hostis e gzip bomb de 4 KiB → 413 com pico de memória < 64 MiB, `.staging-*` vazio, nada fora do staging; dois uploads concorrentes do mesmo `id` → 201 + 409 `install_in_progress`; `kill` → staging limpo no boot.
42. (T-17) Pacote com dotfile/`.pkg.sha256` → 400; `.svg` com `<script>` → 422; polyglot → 422; arquivo adulterado em disco → `invalid` na reverificação.
43. (T-18) `/fonts/*` com `access-control-allow-origin: *`; `/plugin-assets` e `/sdk` sem ACAO; `/sdk/<outro>` → 404.
44. (T-20) Upload sem credencial com 5 MiB → 401 sem ler o corpo; `application/gzip` autenticado não dá 415; cliente lento cortado; `WALLY_PLUGINS_INSTALL_ENABLED=0` → 403 `install_disabled_by_operator`.
45. (T-21) Tokens `alg:none`/`HS256`/`kid` traversal/`jwk`/`jku`/`crit`/base64 não canônico/4 segmentos → 401; `revoke_previous` → JWKS com 1 chave; arquivo de chaves `0600` sem janela.
46. (T-22) `wally_plg_…` (válida, inválida, SDK desligado) → 0 chamadas ao Salus mock; 21 falhas/IP → 429.
47. (T-23) Backup sem `webhook_secret`; restore → `needs_credentials_rotate`; `CaptureLog` sem JWT/API key/query; `last_error` ≤ 200 sem corpo; `sub` sem `@`; `installed_by` ausente para `:read`.
48. (T-24) Matriz `plugin_key × {:read,:runs_operate,:iam_admin,:vault_manage,:pipelines_write,:token_api}` e rotas proibidas → 403 `plugin_scope_denied`/`false`.

---

## 15. Variáveis de ambiente (novas)

| Variável | Padrão | Uso |
|---|---|---|
| `WALLY_PLUGIN_STS_ROTATE_DAYS` | `30` | rotação automática (1–365) |
| `WALLY_PLUGIN_ALLOW_PRIVATE_BACKENDS` | `true` | permite IPs RFC 1918/ULA em `backend.url` **somente** com `backend_ack` no `enable` (opção A); `false` = nenhum privado |
| `WALLY_PLUGIN_ALLOW_LOOPBACK` | `0` | loopback (somente dev) |
| `WALLY_PLUGIN_ALLOW_TRUSTED` | `0` | **desligado por padrão**; `1` habilita `grant_trusted` (sem ele, 403 `trusted_disabled_by_operator`) |
| `WALLY_PLUGINS_INSTALL_ENABLED` | `1` | `0` bloqueia upload (403 `install_disabled_by_operator`) |
| `WALLY_PLUGIN_BACKEND_ALLOW` | (vazio) | lista `cidr[:porta]\|host[:porta]`; **quando definida, vira allowlist obrigatória** |
| `WALLY_PLUGIN_DENY_PORTS` | (vazio) | portas extras negadas além de `@infra_denied_ports` |
| `WALLY_TRUSTED_PROXIES` | (vazio) | CIDRs cujo `X-Forwarded-For` é aceito; senão XFF = `conn.remote_ip` |
| `WALLY_PUBLIC_ORIGIN` | (vazio) | origem pública; habilita CSP do shell com origem+caminho (E-18) |
| `WALLY_SEED_BUNDLED_PLUGINS` | automático no 1º boot | semeia `priv/bundled-plugins/*.tgz` em estado `disabled` quando `plugins.json` ainda não existe (`0` desliga) |
| `WALLY_BACKUP_PLUGIN_PACKAGES` | `true` | inclui `plugin-packages/*.tgz` no hot-backup `.tgz` (`false` mantém só `plugins.json` sem `webhook_secret`) |
| `WALLY_PLUGINS_DISABLED` | `0` | `1` desliga completamente o SDK de Plugins (registry/catálogo vazios e gateway 404) |

---

## 16. Pendências, riscos e emendas

**Riscos e decisões a acompanhar**

1. **Quem instala**: `:iam_admin` (admin_token, `iam:admin` ou `wally:admin`). Consequência: em modo LAN puro só a CLI com token instala. Aceito; permissão dedicada (`wally:plugins:install`) é candidata a v0.9.0 junto com a P1-7 do Salus.
2. **Hotfix RBAC é pré-requisito duro**: sem ele, um bearer com `roles==["wally:api"]` herda `vault_manage`/`pipelines_write`/`runs_operate` (não `:iam_admin`, então não instala plugin), mas passaria por `:runs_operate` no gateway e dispararia runs via plugin. A Onda 2 repete a regressão (critério 10).
3. **Multi-tenant**: o Wally usa um único `tenant_slug` do Salus; plugins são **globais** da instalação. Plugin por tenant fica fora; o `id` é único global.
4. **Tamanho do JWKS**: ≤ 3 chaves ≈ 1 KiB; sem risco de buffer de cabeçalho (o PQC de 4,5–5 KB foi deliberadamente evitado no salto do plugin).
5. **Clock skew**: `exp = iat+60` e leeway recomendado ≤ 60 s deixa janela efetiva de até 120 s; plugin com relógio atrasado > 60 s rejeita tudo. Exigir NTP no SRE (Onda 2) e expor `iat` para diagnóstico. Revogação offline é limitada a 60 s por desenho.
6. **Segredos em repouso**: `webhook_secret` e `webhook_secret_prev` ficam cifrados em repouso com `AES-256-GCM` (AAD `wally:plugin_webhook_secret:<id>`, recifrados em `/api/v1/system/vault/rekey`) em `plugins.json` `0600` e **não vão ao backup** (E-15: removidos; restauração exige `credentials/rotate`).
7. **Assets sem credencial**: bundle não pode conter segredos; o digest é **identificador público de versão, não segredo** (E-18/TM-29); só a versão atual `enabled` é servida; `max-age=86400`. Pode vazar a existência/versão do plugin. Aceito.
8. **`postMessage`**: **resolvido na v1.1 (E-06)** com `MessageChannel`: a única chamada com `"*"` é o `init` (que transfere a porta); depois nada trafega por `window`. Risco residual: o iframe navegar para outra origem — coberto por `frame-src` da SPA (`default-src 'self'`), remoção do iframe em segundo `load` e `ready` em 5 s.
9. **Webhooks sem persistência**: eventos podem ser perdidos em reinício. Alternativa descartada na v0.8.0 (outbox em DETS) por custo; revisitar se um plugin exigir *exactly-once*.
10. **Trusted** é poder total (execução como o usuário, incluindo `admin_token` em `sessionStorage`): **desligado por padrão no operador** (`WALLY_PLUGIN_ALLOW_TRUSTED`), com consentimento textual e `confirm_id`; auditar `plugin.trusted.grant`; reservar a plugins internos revisados linha a linha. Risco residual aceito (TM-11/TM-33).
11. **Backup com pacotes**: até 50 × 5 MiB (250 MiB) no pior caso; considerar exclusão opcional (`WALLY_BACKUP_PLUGIN_PACKAGES=0`) em v0.8.1.
12. **Salus P0-1/P0-2** não bloqueiam: sem eles o plugin usa a API key do Wally; o client S2S do Salus por plugin é opcional.
13. **Complexidade operacional** (dialética Caminho B): unificar toda extensibilidade no pacote `.tgz` (`wally-plugin.json` v1) eliminou um processo OTP redundante e toda uma segunda superfície declarativa paralela, permitindo plugins Camada 1 zero-daemon em `sandbox="allow-scripts"` para 90% dos casos de CI/CD e reservando o gateway Camada 2 `/api/v1/x/<id>/*` quando há estado ou microsserviço próprio.
14. **Cliente HTTP único (TM-02)**: `WallyWest.PluginHttp` opera exclusivamente sobre `Integrations.resolve_pinned_extension_url/2` com validação IP-pinned em toda requisição, health check e entrega de webhook.
15. **Riscos residuais aceitos (threat model §11)**: exfiltração residual do sandbox (WebRTC, DNS prefetch, GETs same-origin); `trusted`; `local_network`; replay de 60 s; chave STS em memória; autenticidade do pacote limitada ao SHA-256 informado pelo admin (assinatura Ed25519 em v0.9.0); backend em modo service com `pipeline_scope:"all"` pode devolver dados além da ACL do usuário (decisão do time dono; o consentimento nomeia o escopo).

**Decisões do usuário incorporadas na v1.1 (não reabrir)**: (a) `allow_private` opção A — privados só com `backend_ack` obrigatório e auditado, denylist de portas/IPs de infra e `WALLY_PLUGIN_BACKEND_ALLOW` como allowlist obrigatória quando definida, `https` obrigatório para destino público; (b) `WALLY_PLUGIN_ALLOW_TRUSTED` desligado por padrão (403 `trusted_disabled_by_operator`).

**Emendas**: registrar abaixo, numeradas, com data e autor (a Onda 0 só reabre por emenda).

| # | Data | Seção | Emenda |
|---|---|---|---|
| E-01 | 2026-12-27 | 8.1 (itens 3–5, 11) | **Emenda 1 (aplicada)** — construção de URL por segmentos recodificados, gramática de cabeçalhos, remoção explícita de `TE`/`Expect`/`X-Wally-*`, XFF = `remote_ip`, `X-Wally-Hop`/508 (TM-01) |
| E-02 | 2026-12-27 | 8.2, 2.1(8), 5.4, 15 | **Emenda 2 (aplicada)** — `PluginHttp` único sobre o resolvedor pinned; opção A com `backend_ack`; denylist de IPs/portas de infra; allowlist `WALLY_PLUGIN_BACKEND_ALLOW`; `https_required`; parser canônico (TM-02/15/16) |
| E-03 | 2026-12-27 | 4.3 | **Emenda 3 (aplicada)** — re-consentimento por `backend.url`/`events`/`extensions`/assets/`vendor`; `reconsent_reasons`; downgrade bloqueado (TM-03) |
| E-04 | 2026-12-27 | 7.3, 7.4, 5.4, 2.3 | **Emenda 4 (aplicada)** — modo service somente leitura de metadados; `runs:trigger`/`logs` exigem OBO (`obo_required`); autoria humana + `via_plugin`; SoD preservado; tetos de OBO (TM-04/20) |
| E-05 | 2026-12-27 | 4.5 | **Emenda 5 (aplicada)** — override de frame-ancestors/XFO só dentro do handler do shell 200 `[1A]` |
| E-06 | 2026-12-27 | 10.1–10.4 | **Emenda 6 (aplicada)** — MessageChannel, validação JSON pura, quotas, 12 iframes, cabeçalho do host `[1B]` |
| E-07 | 2026-12-27 | 4.4 | **Emenda 7 (aplicada)** — extração em 3 fases, `PluginPackageExtract`, lock por `id` `[1A]` |
| E-08 | 2026-12-27 | 2.1, 2.2, 4.4, 4.5 | **Emenda 8 (aplicada)** — dotfiles proibidos, serviço por mapa do manifesto, reverificação, conteúdo de assets `[1A]` |
| E-09 | 2026-12-27 | 4.3, 4.5, 5.4 | **Emenda 9 (aplicada)** — `trusted` por env + `confirm_id` + consentimento; `isolation_effective`; validação de `entry_url` `[1A][1B]` |
| E-10 | 2026-12-27 | 4.5 | **Emenda 10 (aplicada)** — `/fonts/*` com ACAO; `/sdk/*` por allowlist exata `[1A]` |
| E-11 | 2026-12-27 | 8.1(12), 8.3 | **Emenda 11 (aplicada)** — breaker não armado por 500 de um usuário; 64 simultâneas `[1A]` |
| E-12 | 2026-12-27 | 4.4(0), 5.1(4) | **Emenda 12 (aplicada)** — auth antes de `read_body`; `application/gzip` no parser `[1A]` |
| E-13 | 2026-12-27 | 6.4, 5.1(5) | **Emenda 13 (aplicada)** — `revoke_previous`; chave 0600 sem janela; JWS estrito `[1A]` |
| E-14 | 2026-12-27 | 7.2 | **Emenda 14 (aplicada)** — `wally_plg_` nunca vai ao IdP; rate limit por IP `[1A]` |
| E-15 | 2026-12-27 | 4.2, 9 | **Emenda 15 (aplicada)** — `webhook_secret` fora do backup; `needs_credentials_rotate`; `strong_rand_bytes(32)` `[1A]` |
| E-16 | 2026-12-27 | 5.3, 5.4, 6.1, 8.1(11), 9 | **Emenda 16 (aplicada)** — `sub` opaco, `installed_by` oculto, logs sem query/cabeçalhos, consentimento de privacidade `[1A][1B]` |
| E-17 | 2026-12-27 | 14 | **Emenda 17 (aplicada)** — T-01..T-24 incorporados como critérios 35–48 |
| E-18 | 2026-12-27 | 4.5, 5.5, 4.4 | DEVERIA incorporado onde barato (cache 86400, auditoria extra, `--sha256` fora de banda, CSP por origem); assinatura de pacote fica v0.9.0 |
| E-19 | 2026-12-27 | 4.5, 8.2, 7.4, 9.2, 13 | **Emenda 19 (alinhamento 1A + G1)** — `PluginHttp` usa `Integrations.resolve_pinned_extension_url/2`; `@fetch_allowlist` real no `PluginGateway`; `via_plugin` propagado em `Queue`/`Dispatcher`; `build_shell_csp/3` deriva origem concreta de `conn` (com validação estrita de `Host`) quando `WALLY_PUBLIC_ORIGIN` ausente (corrigindo iframe `sandbox allow-scripts` sem `'self'`); `Queue` emite `run_updated` com `status` derivado e `duration_ms` em cada transição de status de job; `GET /api/v1/runs` e `GET /api/v1/runs/:id` expõem `duration_ms`; `Metrics` exporta gauges/contadores Prometheus reais de plugins e `deploy/prometheus-alerts.yml` define `WallyPluginCircuitBreakerOpen`, `WallyPluginWebhookDropped` e `WallyPluginGatewayErrorsHigh` |
| E-20 | 2026-12-29 | 1, 2.3, 3, 4.1, 5.1, 5.4, 5.6, 7.3, 11, 13, 15 | **Emenda 20 (Consolidação Caminho B · CI/CD-First 100% Desabilitado no Dia 0)** — aposentadoria completa do subsistema declarativo legado; estação `#/plugins` unificada em 2 abas (`Catálogo & Instalados` e `Desenvolver (SDK)`); 7ª permissão fechada `runs:artifacts:read` (`GET /api/v1/jobs/:id/artifacts*`, exigindo OBO em `plugin_key`); proteção da barra lateral principal com `pin_to_menu: false` por padrão (`--pin-to-menu`/`--no-pin-to-menu`); catálogo nativo de 3 plugins CI/CD Camada 1 zero-daemon em `priv/bundled-plugins/*.tgz` (`artifact-inspector`, `dora-delivery`, `finops-estimator`, sempre `disabled` no Dia 0) com `GET /api/v1/plugin-packages/catalog`, `POST /api/v1/plugin-packages/catalog/:id/install`, `wally plugin-packages catalog` e `wally plugin-packages install-bundled <id>`; MCP expõe 4 resources `wally://*` e `WallyWest.Supervisor` passa a 16 filhos + Bandit (`all`) e 13 + Bandit (`controller`) |


---

## 17. Requisitos de segurança por trilha

Cada item é **MUST** salvo indicação; "T-xx" = teste de aceite do threat model (`THREAT-MODEL-plugin-sdk-v080.md` §10), executado pela Onda 2 e, onde indicado, também no CI da própria trilha. As emendas E-01..E-04 já estão no texto normativo (seções 4.3, 5.4, 7, 8, 15) e valem para todas as trilhas.

### 17.1 Trilha 1A (backend Elixir)

| # | Requisito | Emenda | Seção | Teste |
|---|---|---|---|---|
| 1A-1 | Gateway: URL por segmentos validados e recodificados; gramática de cabeçalhos; remoção explícita de `TE`/`Expect`/`X-Wally-*`; XFF = `remote_ip`; `X-Wally-Hop`/508 | E-01 | 8.1 | T-01, T-02, T-03 |
| 1A-2 | `PluginHttp` único (gateway, health, webhook) sobre `resolve_pinned_extension_url/2` com `opts`; proibido `real_bounded_http` | E-02 | 8.2 | T-04, T-05 |
| 1A-3 | `allow_private` opção A: `backend_ack` obrigatório/auditado; denylist de IPs/portas de infra; `WALLY_PLUGIN_BACKEND_ALLOW` obrigatória quando definida; `https_required`; parser canônico | E-02 | 2.1(8), 5.4, 8.2, 15 | T-04, T-06 |
| 1A-4 | Upgrade com `reconsent_reasons`; `highest_seen_version` 90 dias; `version_downgrade_blocked` | E-03 | 4.3 | T-07 |
| 1A-5 | Modo service somente leitura; `obo_required`; `triggered_by`/`via_plugin` do snapshot humano (`gate.ex`); corpo do trigger restrito; tetos de OBO (500/plugin, 50/`sub`, `max_uses` 200) | E-04 | 7.3, 7.4 | T-08, T-09 |
| 1A-6 | Override de `X-Frame-Options`/`frame-ancestors` somente dentro do handler do shell 200 | E-05 | 4.5 | T-10 |
| 1A-7 | Extração em 3 fases (`PluginPackageExtract`), lock por `id`, 1 upload simultâneo, staging limpo no `after` e no boot, `:zlib.safeInflate/2` | E-07 | 4.4 | T-15, T-16 |
| 1A-8 | Dotfiles proibidos; assets por mapa do manifesto; reverificação (boot + 15 min); validação de conteúdo (`svg`, magic bytes, UTF-8) | E-08 | 2.1, 4.5 | T-17 |
| 1A-9 | `WALLY_PLUGIN_ALLOW_TRUSTED` (403 `trusted_disabled_by_operator`); `confirm_id`/`consent_text_sha256`; registry devolve `isolation_effective` | E-09 | 4.3, 5.4 | T-14 |
| 1A-10 | `/fonts/*` com ACAO `*`; `/sdk/*` com allowlist exata de 2 nomes, `lstat` regular | E-10 | 4.5 | T-18 |
| 1A-11 | Breaker só com timeout/conexão/502-504 e ≥ 3 `sub` distintos; 64 simultâneas por plugin | E-11 | 8.1(12), 8.3 | T-19 |
| 1A-12 | Auth antes de `read_body`; `application/gzip` em `Plug.Parsers`; `read_timeout`; `WALLY_PLUGINS_INSTALL_ENABLED` | E-12 | 4.4(0), 5.1(4) | T-20 |
| 1A-13 | STS: `revoke_previous`; chave criada `0600` antes do conteúdo; JWS estrito; `kid` só por `Map.fetch` | E-13 | 6.4 | T-21 |
| 1A-14 | `wally_plg_` resolvido só pelo ramo `plugin_key` (0 chamadas ao IdP); rate limit por IP; hash fictício | E-14 | 7.2 | T-22 |
| 1A-15 | `webhook_secret` fora do backup; `needs_credentials_rotate`; `strong_rand_bytes(32)`; `sub` opaco; `installed_by` oculto; logs sem query/cabeçalhos; `last_error` ≤ 200 | E-15, E-16 | 4.2, 5.3, 6.1, 8.1(11), 9 | T-23 |
| 1A-16 | Matriz `plugin_key × permissões`; allowlist por regex de `path_info`; cláusulas antes de `_ -> false` | F5-a | 5.6, 7.3 | T-24 |
| 1A-17 (SHOULD) | Auditoria extra (`plugin.trusted.grant`, `plugin.reconsent.required`, `plugin.downgrade`…); `--actor`; scanner de segredos; CSP por origem com `WALLY_PUBLIC_ORIGIN`; teto global de 64 entregas | E-18 | 4.4, 4.5, 5.5, 9 | — |

### 17.2 Trilha 1B (frontend SPA + SDK)

| # | Requisito | Emenda | Seção | Teste |
|---|---|---|---|---|
| 1B-1 | `MessageChannel` no `init` (única chamada com `"*"`); ignorar `message` em `window` depois do `init` (host e SDK); um `ready` por `load`; segundo `load` remove o iframe; `ready` em 5 s | E-06 | 10.1, 10.3 | T-11 |
| 1B-2 | Validação JSON pura (protótipo, profundidade ≤ 8, ≤ 1000 chaves, `JSON.stringify` ≤ 1 MiB, chaves proibidas); copiar antes de usar; **conformidade testada com cliente de protocolo cru** | E-06 | 10.3 | T-11 |
| 1B-3 | Quotas: 10 `api.fetch`/s e 5 em voo; `api.backend` 10/s; 12 iframes; flood derruba após 10 violações | E-06 | 10.3 | T-12 |
| 1B-4 | `api.fetch`: regex por rota (não `startsWith`), `query` só por objeto, corpo do trigger só com campos permitidos; `X-Wally-Plugin-Id` em toda chamada | E-06, 5.6 | 10.4 | T-11, T-24 |
| 1B-5 | Cabeçalho do host (nome do plugin + selo `sandboxed`/`trusted`) fora do alcance do iframe; `ui.toast` prefixado `[<plugin>]` e com `textContent` | E-06 | 10.3 | T-12 |
| 1B-6 | `entry_url`/`shell_url` validados por regex antes de injetar/montar; `trusted` só se `isolation_effective == "trusted"`; senão iframe | E-09 | 4.5 | T-13 |
| 1B-7 | Reload das abas ao `disable`/DELETE de plugin `trusted` (poll do registry ≤ 60 s) | E-09 | 4.3 | T-13 |
| 1B-8 | Iframe com `sandbox` **exatamente** `allow-scripts`, `allow=""`, `referrerpolicy="no-referrer"`; nonce só após `#` | F1-a, PM-c | 10.1 | T-11 |
| 1B-9 | Consentimento de `enable`: lista de permissões, host/IPs do backend (`backend_ack`), `pipeline_scope`, eventos, aviso de que o plugin recebe nome e id do usuário e logs redigidos em melhor esforço | E-16 | 5.4 | T-13 |
| 1B-10 | Consentimento de `trusted` (checkbox + digitar o `id`; `consent_text_sha256`): texto abaixo | E-09 | 4.3 | T-14 |
| 1B-11 | `wally-plugin-ui.css` só referencia fontes de `/fonts/`; sem `style=`/`innerHTML` com dados não confiáveis (Node VM) | E-10 | 10.5 | T-18 |

**Texto de consentimento do modo `trusted`** (pt-BR; versão `en` equivalente obrigatória): "**Modo confiável (trusted) — risco máximo.** Este plugin roda **dentro da página do Wally**, sem isolamento. Ele poderá: (1) ler e alterar todo o conteúdo da tela, incluindo o que você digita (inclusive o **Token Admin** guardado em `sessionStorage` desta aba); (2) fazer **qualquer chamada à API do Wally com a sua identidade e as suas permissões** (Vault, tokens, pipelines, backups, instalação de outros plugins, disparo de execuções) **sem o limite de permissões do manifesto**; (3) ler `localStorage`/`sessionStorage` e registrar *service workers* e *caches*; (4) enviar esses dados ao backend do plugin (`<host>`, IPs `<ips>`), a qualquer destino que o Wally alcance e, por WebRTC/DNS, a terceiros. As restrições de `permissions` **não** são aplicadas no servidor a este modo. Conceda apenas a plugins internos **revisados linha a linha**, com digest `<sha256>` conferido fora de banda. Removê-lo não apaga o que ele já copiou."

### 17.3 Trilha 1C (Salus, repo `salus-iam-auth`)

Nenhuma emenda E-01..E-17 altera o repositório do Salus. Itens herdados do threat model que a 1C MUST respeitar:

| # | Requisito | Origem | Teste |
|---|---|---|---|
| 1C-1 | P0-1/P0-2 seguem sem bloquear a v0.8.0; `allowed_audiences` aplicado em `client_credentials` e token exchange (impede `aud=wally-west-api` por client de plugin) | plano 3.3, TM-04 | testes Rust do próprio P0-2 |
| 1C-2 | O client S2S por plugin **nunca** recebe o grant de token exchange nem `iam:authz:write` | plano 3.4 | teste de DTO/handler |
| 1C-3 | Rotação de segredo (`:rotate-secret`) invalida o segredo anterior imediatamente (espelha 7.1) | E-14 (conceito) | teste Rust |
| 1C-4 | Nenhum token `wally_plg_` ou token STS do Wally é aceito/introspectado pelo Salus (sem ramificação nova no Salus para eles) | E-14 | — (garantido pelo lado Wally, T-22) |

### 17.4 Trilha 1D (exemplo `cost-explorer`)

| # | Requisito | Emenda | Teste |
|---|---|---|---|
| 1D-1 | Backend valida o JWT **offline**: `alg == EdDSA`, `typ == wally-plugin+jwt`, `iss == wally-west`, `aud == plugin:cost-explorer`, `exp/nbf` com leeway ≤ 60 s; refetch do JWKS só em `kid` desconhecido (≤ 1 por 10 s); `aud` de outro plugin ou `typ` errado → 401 | F6-j, 6.1 | `cargo test` (negativos) |
| 1D-2 | Cache de `jti` para mutações (segunda mutação com mesmo `jti` → 409) | TM-19 | `cargo test` |
| 1D-3 | Receptor de webhook: `secure_compare`, `|now−t| ≤ 300 s`, cache LRU de `delivery id` (10 000/10 min), aceita 2 assinaturas `v1` | 9 (item 8) | `cargo test` |
| 1D-4 | Trata `act.method == "local_network"` como identidade não autenticada | 6.3 | `cargo test` |
| 1D-5 | Chamadas ao Wally com `wally_plg_…` + `X-Wally-On-Behalf-Of` do token recebido; nunca grava a API key em log; trata `403 obo_required` | E-04, 7.4 | `cargo test` |
| 1D-6 | Pacote: frontend IIFE (sem módulos), **sem segredos** no bundle, sem `.html`/dotfiles, todo arquivo listado com SHA-256; `manifest.json` válido contra `priv/schemas/wally-plugin.v1.schema.json` | E-08 | validação no empacotamento |
| 1D-7 | Backend serve `https` ou fica em IP privado fora das portas de `@infra_denied_ports`; `backend.url` canônico (sem `%`/`?`/`..`) e `health`/`events_path` conforme schema | E-02 | instalação do exemplo no E2E |
| 1D-8 | `/healthz` não exige token e não expõe segredos nem versão de dependências | 8.3 | `cargo test` |
