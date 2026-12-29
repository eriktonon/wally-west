# Cost Explorer — Reference Plugin (Wally West v0.9.0 SDK)

Complete reference plugin (**Layer 1 + Layer 2**) validating the Wally West v0.9.0 Layered Plugin SDK (`ADR-119`):

- **Manifest** (`wally-plugin.json`): `sandboxed` isolation, least-privilege permissions (`pipelines:read`, `runs:read`, `events:read`), all **4 SDK v1 extension points** (`page` "Costs", `pipeline.tab` "Costs", `run.panel` "Run Cost", and `home.card` "CI/CD Costs"), plus the `run_finished` webhook event.
- **Frontend** (`frontend/index.js` + `frontend/styles.css`): classic IIFE (`window.WallyPluginSDK.definePlugin`) with no `eval`, no `innerHTML` with remote data, no inline `style=`, pure SVG bar chart rendering, and `en`/`pt-BR` localization.
- **Backend** (`backend/`, Rust + Axum on port `8710`): offline `EdDSA` JWT verification via rate-limited JWKS refetch, `jti` replay protection on mutations, HMAC-SHA256 webhook receiver with a `300 s` replay window and delivery-ID LRU cache, and callbacks to Wally West using `wally_plg_…` API keys + `X-Wally-On-Behalf-Of`.

## Step-by-Step Guide (English)

### 1. Package the plugin (closed `.tgz` + SHA-256)

`package.sh` recalculates the SHA-256 digests of `frontend/index.js` and `frontend/styles.css` in `wally-plugin.json`, checks for dotfiles, HTML files, or secrets, and produces a deterministic tarball:

```bash
cd examples/plugins/cost-explorer
chmod +x package.sh
./package.sh
# For LAN / Production (keeps tracked wally-plugin.json clean and WALLY_PLUGIN_ALLOW_LOOPBACK=false):
# ./package.sh --backend-url http://10.0.10.25:8710 /tmp/cost-explorer-pkg
```

Expected output:
- `cost-explorer-1.0.0.tgz`
- `cost-explorer-1.0.0.tgz.sha256`

Capture the package digest:

```bash
PKG_SHA256="$(awk '{print $1}' cost-explorer-1.0.0.tgz.sha256)"
echo "$PKG_SHA256"
```

### 2. Start the plugin backend (port `8710`)

Via Cargo (local development):

```bash
export WALLY_URL="http://127.0.0.1:8390"
export COST_PER_MINUTE="0.008"
export PORT="8710"
CARGO_TARGET_DIR=/tmp/cost-explorer-target cargo run --manifest-path backend/Cargo.toml --release
```

Or via Docker Compose:

```bash
docker compose up -d --build
curl -fsS http://127.0.0.1:8710/healthz
# {"status":"ok"}
```

> **Local development note:** because `backend.url` defaults to `http://127.0.0.1:8710`, run Wally West with `WALLY_PLUGIN_ALLOW_LOOPBACK=1` locally. For production or LAN deployments, publish the backend on a private RFC 1918 IP (or public HTTPS) outside Wally West's denied infrastructure ports.

### 3. Install the package into Wally West

Using the `bin/wally` CLI (requires `WALLY_ADMIN_TOKEN` or the `:iam_admin` role):

```bash
bin/wally plugin-packages install cost-explorer-1.0.0.tgz --sha256 "$PKG_SHA256"
```

*(Direct REST API alternative via `POST /api/v1/plugin-packages`):*

```bash
curl -fsS -X POST "${WALLY_URL}/api/v1/plugin-packages" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/gzip" \
  -H "X-Wally-Package-Sha256: ${PKG_SHA256}" \
  --data-binary @cost-explorer-1.0.0.tgz
```

### 4. Enable with `backend_ack` and configure credentials

Enabling a plugin with a backend requires explicit permission grants, `pipeline_scope`, and `backend_ack` (`host:port:ip`):

```bash
bin/wally plugin-packages enable cost-explorer \
  --grant pipelines:read,runs:read,events:read \
  --pipeline-scope all \
  --backend-ack 127.0.0.1:8710:127.0.0.1
```

On first activation, Wally West returns the one-time `credentials` pair:
- `api_key` (`wally_plg_…`) → export as `WALLY_PLUGIN_KEY`
- `webhook_secret` → export as `WEBHOOK_SECRET`

Restart the plugin backend with both variables configured:

```bash
export WALLY_PLUGIN_KEY="wally_plg_..."
export WEBHOOK_SECRET="..."
docker compose up -d
```

### 5. Inspect in the Wally West UI

1. Open **Plugins** (`#/plugins`) → **Installed** tab and confirm status `enabled`, isolation `sandboxed`, and health `healthy`.
2. Open **Home** (`#/inicio`) to inspect the compact **`home.card`** ("CI/CD Costs") showing total cost, top pipelines, and the `Open Explorer →` CTA.
3. Under **Plugins** in the sidebar, select **Costs** (`#/x/cost-explorer/`) to view the full `page` with summary KPIs, SVG bar chart, and per-pipeline cost table.
4. Open any visible pipeline and select the **Costs** tab (`pipeline.tab`) to inspect estimated cost per run (calling `/v1/cost?pipeline_id=…` and `/api/v1/pipelines/…`).
5. Open any run under `#/jobs/<run_id>` (or `#/runs/<run_id>`) to inspect the **`run.panel`** ("Run Cost") proportional per-step breakdown.
6. Trigger a run: on completion (`run_finished`), Wally West posts the signed webhook to `POST /webhooks/wally` and all 4 extension points reflect the updated cost in real time.

### 6. Disable and uninstall

```bash
bin/wally plugin-packages disable cost-explorer
bin/wally plugin-packages uninstall cost-explorer
docker compose down
```

### Backend Environment Variables

| Variable | Default | Description |
|---|---|---|
| `PORT` | `8710` | HTTP port bound by the plugin backend |
| `PLUGIN_ID` | `cost-explorer` | Expected plugin ID when validating `aud = plugin:<PLUGIN_ID>` |
| `WALLY_URL` | `http://127.0.0.1:8390` | Base Wally West URL (JWKS discovery + OBO callbacks) |
| `WALLY_PLUGIN_KEY` | *(empty)* | `wally_plg_…` API key used when calling Wally West back |
| `WEBHOOK_SECRET` | *(empty)* | HMAC-SHA256 secret used to verify `POST /webhooks/wally` |
| `COST_PER_MINUTE` | `0.008` | USD rate per execution minute |
| `JWT_LEEWAY_SECS` | `30` | Clock-skew leeway in seconds for `exp`/`nbf`/`iat` validation (max `60`) |
| `OBO_HEADER_MODE` | `jwt` | `jwt` (default §7.4: forwards the incoming STS JWT in `X-Wally-On-Behalf-Of`) or `jti` |

---

# Cost Explorer — Plugin de Referência (Wally West v0.9.0 SDK)

Plugin de referência completo (**Camada 1 + Camada 2**) para validar o SDK de Plugins em Camadas do Wally West v0.9.0 (`ADR-119`):

- **Manifesto** (`wally-plugin.json`): isolamento `sandboxed`, permissões mínimas (`pipelines:read`, `runs:read`, `events:read`), os **4 pontos de extensão do SDK v1** (`page` "Custos", `pipeline.tab` "Custos", `run.panel` "Custo da Execução" e `home.card` "Custos CI/CD"), além do evento webhook `run_finished`.
- **Frontend** (`frontend/index.js` + `frontend/styles.css`): IIFE clássica (`window.WallyPluginSDK.definePlugin`), sem `eval`, sem `innerHTML` com dados remotos, sem `style=` inline, gráfico de barras em SVG puro e localização `pt-BR`/`en`.
- **Backend** (`backend/`, Rust + Axum na porta `8710`): validação offline de JWT `EdDSA` via JWKS com atualização limitada por taxa, proteção contra replay de `jti` em mutações, receptor de webhook HMAC-SHA256 com janela de `300 s` e cache LRU de IDs de entrega, e chamadas de volta ao Wally West com chave `wally_plg_…` + `X-Wally-On-Behalf-Of`.

## Passo a Passo (Português)

### 1. Empacotar o plugin (`.tgz` fechado + SHA-256)

O script `package.sh` recalcula os hashes SHA-256 de `frontend/index.js` e `frontend/styles.css` no `wally-plugin.json`, valida ausência de dotfiles, HTML ou segredos e gera um `.tgz` determinístico:

```bash
cd examples/plugins/cost-explorer
chmod +x package.sh
./package.sh
# Para LAN / Produção (sem alterar o wally-plugin.json rastreado no Git e mantendo WALLY_PLUGIN_ALLOW_LOOPBACK=false):
# ./package.sh --backend-url http://10.0.10.25:8710 /tmp/cost-explorer-pkg
```

Saída esperada:
- `cost-explorer-1.0.0.tgz`
- `cost-explorer-1.0.0.tgz.sha256`

Guarde o resumo criptográfico:

```bash
PKG_SHA256="$(awk '{print $1}' cost-explorer-1.0.0.tgz.sha256)"
echo "$PKG_SHA256"
```

### 2. Subir o backend do plugin (porta `8710`)

Via Cargo (desenvolvimento local):

```bash
export WALLY_URL="http://127.0.0.1:8390"
export COST_PER_MINUTE="0.008"
export PORT="8710"
CARGO_TARGET_DIR=/tmp/cost-explorer-target cargo run --manifest-path backend/Cargo.toml --release
```

Ou via Docker Compose:

```bash
docker compose up -d --build
curl -fsS http://127.0.0.1:8710/healthz
# {"status":"ok"}
```

> **Nota de desenvolvimento (loopback):** como o manifesto aponta para `http://127.0.0.1:8710`, inicie o Wally West com `WALLY_PLUGIN_ALLOW_LOOPBACK=1` em ambiente local. Em produção ou LAN, publique o backend em um IP privado RFC 1918 (ou HTTPS público) fora das portas negadas pelo Wally West.

### 3. Instalar o pacote no Wally West

Usando a CLI `bin/wally` (requer `WALLY_ADMIN_TOKEN` ou papel `:iam_admin`):

```bash
bin/wally plugin-packages install cost-explorer-1.0.0.tgz --sha256 "$PKG_SHA256"
```

*(Alternativa direta via API REST `POST /api/v1/plugin-packages`):*

```bash
curl -fsS -X POST "${WALLY_URL}/api/v1/plugin-packages" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/gzip" \
  -H "X-Wally-Package-Sha256: ${PKG_SHA256}" \
  --data-binary @cost-explorer-1.0.0.tgz
```

### 4. Habilitar com `backend_ack` e configurar credenciais

Ao habilitar, o Wally West exige concessão explícita de permissões, `pipeline_scope` e `backend_ack` (`host:porta:ip`):

```bash
bin/wally plugin-packages enable cost-explorer \
  --grant pipelines:read,runs:read,events:read \
  --pipeline-scope all \
  --backend-ack 127.0.0.1:8710:127.0.0.1
```

Na primeira ativação, o Wally West devolve **uma única vez** o par `credentials`:
- `api_key` (`wally_plg_…`) → exporte como `WALLY_PLUGIN_KEY`
- `webhook_secret` → exporte como `WEBHOOK_SECRET`

Reinicie o backend com essas duas variáveis preenchidas:

```bash
export WALLY_PLUGIN_KEY="wally_plg_..."
export WEBHOOK_SECRET="..."
docker compose up -d
```

### 5. Conferir na Console Web do Wally West

1. Abra a estação **Plugins** (`#/plugins`) → aba **Instalados** e confirme estado `enabled`, isolamento `sandboxed` e saúde `healthy`.
2. Abra o **Início** (`#/inicio`) para conferir o cartão compacto **`home.card`** ("Custos CI/CD") com custo total, principais pipelines e atalho `Abrir Explorador →`.
3. No menu lateral sob **Plugins**, clique em **Custos** (`#/x/cost-explorer/`) para ver os indicadores de resumo, gráfico SVG e tabela por pipeline (`page`).
4. Abra qualquer pipeline visível e clique na aba **Custos** (`pipeline.tab`) para ver o custo estimado por execução (chamando `/v1/cost?pipeline_id=…` e `/api/v1/pipelines/…`).
5. Abra qualquer execução em `#/jobs/<run_id>` (ou `#/runs/<run_id>`) para inspecionar o painel **`run.panel`** ("Custo da Execução") com o rateio proporcional por step.
6. Dispare uma execução: ao concluir (`run_finished`), o Wally West envia o webhook assinado para `POST /webhooks/wally` e os 4 pontos de extensão refletem o custo em tempo real.

### 6. Desabilitar e remover

```bash
bin/wally plugin-packages disable cost-explorer
bin/wally plugin-packages uninstall cost-explorer
docker compose down
```

### Variáveis de Ambiente do Backend

| Variável | Padrão | Descrição |
|---|---|---|
| `PORT` | `8710` | Porta HTTP do backend do plugin |
| `PLUGIN_ID` | `cost-explorer` | Identificador usado para validar `aud = plugin:<PLUGIN_ID>` |
| `WALLY_URL` | `http://127.0.0.1:8390` | URL base do Wally West (descoberta JWKS + chamadas OBO) |
| `WALLY_PLUGIN_KEY` | *(vazio)* | Chave `wally_plg_…` para chamar o Wally West de volta |
| `WEBHOOK_SECRET` | *(vazio)* | Segredo HMAC-SHA256 para validar `POST /webhooks/wally` |
| `COST_PER_MINUTE` | `0.008` | Tarifa em USD por minuto de execução |
| `JWT_LEEWAY_SECS` | `30` | Tolerância de diferença de relógio em segundos na validação de `exp`/`nbf`/`iat` (teto `60`) |
| `OBO_HEADER_MODE` | `jwt` | `jwt` (padrão §7.4: encaminha o JWT STS recebido em `X-Wally-On-Behalf-Of`) ou `jti` |
