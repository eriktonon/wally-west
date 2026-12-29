---
title: "Acoplando o Salus IAM Auth Pós-Quântico Passo a Passo"
slug: "acoplamento-salus-iam-pqc"
sidebar_position: 7
category: "integracoes-e-cofre"
order: 7
version: "0.9.0"
---

# Acoplando o Salus IAM Auth Pós-Quântico Passo a Passo

O Wally West opera 100% autônomo por padrão (`Token Local / LAN` ou `OIDC / JWKS` genérico via `WallyWest.Auth.Provider`), sem exigir banco de dados externo nem servidor de identidade obrigatório. Quando a plataforma demanda criptografia pós-quântica (NIST FIPS 203/204), sessões humanas Phantom server-side, diretório multiusuário centralizado e Segregação de Funções (`SoD`) verificável, o adaptador `WallyWest.Auth.Salus` acopla-se nativamente ao **[Salus IAM Auth](https://github.com/eriktonon/salus-iam-auth)** (`v1.2.0+`) sem adicionar nenhuma dependência Hex externa.

Este guia conduz a implantação de ponta a ponta: subida e provisionamento do Salus IAM Auth a partir de um diretório limpo, escolha da `issuer_url` conforme a topologia de rede, validação das 6 sondas de conectividade, teste prático de RBAC fail-closed com gate `SoD`, emissão dos 4 formatos de tokens S2S pós-quânticos e operação HTTPS em produção atrás de balanceadores L4 ou L7.

## Arquitetura do Acoplamento (Quando Usar e O Que Ele Ativa)

Ao selecionar o adaptador `provider: "salus"` (em tempo de execução no cofre `AES-256-GCM` ou declarativamente por variáveis `WALLY_SALUS_*`), quatro subsistemas entram em operação no controlador BEAM:

1. **BFF de Sessão Humana com Phantom Cookie (`wally_salus_sid`, `~135 B`)**: `POST /api/v1/auth/login` encaminha `email`, `password` e `totp_code` opcional (MFA TOTP) para `POST {issuer}/authn/login`, resolve automaticamente desafios anti-bot Tier 0 HMAC (`/api/v1/defense/challenge` e `/api/v1/defense/verify`) e grava no navegador apenas o cookie opaco `HttpOnly` `SameSite` `wally_salus_sid`. Manter o cookie em `~135 B` contorna o teto de `4.096 B` imposto pelos navegadores, que assinaturas brutas `ML-DSA-65` (`~3,3 KiB` binários / `~4,4 KiB` em Base64URL) ultrapassariam. As requisições seguintes da interface validam a sessão em memória via ETS (`{:phantom_session, SHA-256(raw_sid)}`, TTL de `15 s`) com revalidação automática em `GET {issuer}/authn/me`.
2. **Verificação Offline `< 0,1 ms` de JWTs `EdDSA`**: tokens Bearer compactos de 3 partes assinados com `EdDSA` (`Ed25519`) são verificados localmente no `:crypto` do Erlang contra as chaves públicas mantidas em cache ETS a partir de `{issuer}/.well-known/jwks.json` (TTL de `300 s` e cooldown de `15 s` para rotação de `kid`).
3. **Emissão, Introspecção Fail-Closed e Revogação S2S Pós-Quântica**: as rotas `POST /api/v1/auth/token`, `/api/v1/auth/token/introspect` e `/api/v1/auth/token/revoke` integram-se a `/oauth2/token`, `/oauth2/introspect` e `/oauth2/revoke`. Tokens híbridos de 4 partes (`Ed25519+ML-DSA-65`), tokens compostos não-separáveis RFC 10073 (`MLDSA65-Ed25519-SHA512`) e tokens puros NIST FIPS 204 (`ML-DSA-65`) passam por introspecção S2S autenticada em modo fail-closed.
4. **BFF de Diretório de Usuários (`#/auth` e `/api/v1/auth/users*`)**: administradores listam, criam, bloqueiam, alteram papéis/MFA e removem contas do tenant diretamente pela estação Manager (`#/auth`), invalidando na mesma hora as entradas `:phantom_session` no ETS quando permissões mudam.

```mermaid
flowchart LR
    Browser["Navegador na Console Web"] -->|"Cookie wally_salus_sid (~135 B)"| Router["WallyWest.Router (:8390)"]
    Automation["CLI wally / CI / MCP / Plugins"] -->|"Bearer PQC (ML-DSA-65) ou EdDSA"| Router
    Router --> Provider["WallyWest.Auth.Provider (provider: salus)"]
    Provider --> Ets["Cache ETS (SHA-256 Phantom 15s + JWKS 300s)"]
    Provider -->|"POST /authn/login + GET /authn/me + Tier 0 HMAC"| SalusAuthn["Salus IAM Auth (:8460 /t/wally)"]
    Provider -->|"GET /.well-known/jwks.json + pqc-jwks.json"| SalusAuthn
    Provider -->|"POST /oauth2/token + /introspect + /revoke"| SalusOAuth["Salus OAuth 2.1 e STS PQC"]
    Provider -->|"CRUD /api/v1/tenants/{id}/users"| SalusUsers["Diretório do Tenant Salus (PG16)"]
```

![Painel de Provedor de Identidade Plugável com Salus IAM PQC](/docs/img/iam-plugavel-sem-salus-e-headless.png "Estação #/integracoes exibindo os adaptadores Token Local / LAN, Salus IAM (PQC) e OIDC / JWKS")

## Passo 1: Subir e Provisionar o Salus IAM Auth do Zero

Você pode provisionar o tenant `wally`, a aplicação confidencial S2S e os usuários iniciais de RBAC/SoD automaticamente em 60 segundos com o `salus-cli` (**Opção 1A**) ou manualmente via API REST em um cluster Salus já existente (**Opção 1B**).

### Opção 1A: Provisionamento Automático em 60 Segundos com `salus-cli` (`examples/wally-west-bootstrap.json`)

No diretório do repositório `salus-iam-auth`, gere o `.env` inicial, suba o PostgreSQL 16 + `iam-server` na porta `:8460` e aplique o manifesto oficial `examples/wally-west-bootstrap.json` (caso o binário `salus` não esteja instalado no `PATH`, substitua `salus` por `cargo run --release -p salus-cli --`):

```bash
git clone https://github.com/eriktonon/salus-iam-auth.git
cd salus-iam-auth

# 1. Gerar chaves criptográficas + setup token único (.env 0600) e subir o Salus (:8460)
salus quickstart init --env-out .env
docker compose -f docker-compose.quickstart.yml up -d --build

# 2. Aguardar prontidão do servidor e do PostgreSQL 16 (/ready)
until curl -fsS http://127.0.0.1:8460/ready >/dev/null; do sleep 1; done

# 3. Aplicar o manifesto oficial do Wally West (tenant, apps OIDC + S2S PQC e 3 usuários RBAC/SoD)
SETUP_TOKEN="$(grep '^IAM_BOOTSTRAP_SETUP_TOKEN=' .env | cut -d= -f2)"
salus bootstrap apply \
  --url http://127.0.0.1:8460 \
  --setup-token "${SETUP_TOKEN}" \
  --file examples/wally-west-bootstrap.json \
  --out-creds ./out-creds
```

Inspecione e carregue os artefatos gerados em `./out-creds` (diretório `0700`, arquivos `0600`):

```bash
# Bloco de variáveis S2S e OIDC gerados para o Wally West
cat ./out-creds/wally-s2s.env
set -a && . ./out-creds/wally-s2s.env && . ./out-creds/wally-oidc.env && set +a
CLIENT_ID="${WALLY_SALUS_CLIENT_ID}"
CLIENT_SECRET="${WALLY_SALUS_CLIENT_SECRET}"

# Senhas iniciais geradas para as contas admin, devops e approver
jq -r '.provisioned_users[] | "\(.email) -> \(.initial_password)"' \
  ./out-creds/salus-agent-creds.json
```

O manifesto `examples/wally-west-bootstrap.json` cria três identidades separadas para validar Segregação de Funções imediatamente:

- `admin@wally.example.internal`: administração completa da plataforma e do IAM (`iam:admin`, `wally:admin`).
- `devops@wally.example.internal`: cria e dispara pipelines (`wally:pipelines:read`, `wally:pipelines:write`, `wally:runs:trigger`), sem poder de aprovação.
- `approver@wally.example.internal`: audita e aprova gates de produção (`wally:pipelines:read`, `wally:runs:approve`).

### Opção 1B: Provisionamento Manual via API REST (`curl`) em um Salus IAM Existente

Se você já opera uma instância do Salus IAM Auth, execute os comandos abaixo para realizar o bootstrap inicial (caso a instância seja virgem), criar o tenant `wally`, registrar o Client App confidencial OAuth 2.1 e cadastrar os três usuários:

```bash
SALUS_URL="http://127.0.0.1:8460"

# (i) Apenas em instância virgem: consumir IAM_BOOTSTRAP_SETUP_TOKEN para criar o admin raiz
ROOT_ADMIN_PASS="$(openssl rand -base64 24)"
curl -fsS -X POST "${SALUS_URL}/api/v1/bootstrap" \
  -H "X-Bootstrap-Token: ${SETUP_TOKEN}" \
  -H "Content-Type: application/json" \
  -d "{
    \"org_name\": \"Salus Sovereign Identity Authority\",
    \"tenant_slug\": \"root\",
    \"admin_email\": \"root-admin@example.internal\",
    \"admin_password\": \"${ROOT_ADMIN_PASS}\",
    \"admin_display_name\": \"Salus Root Administrator\",
    \"setup_token\": \"${SETUP_TOKEN}\"
  }" | jq .

# Autenticar no tenant root capturando o cookie Phantom sovereign_iam_sid
# (Se IAM_ENV=production estiver em HTTP puro atrás de proxy L7, inclua x-bot-attestation Tier 0)
curl -fsS -c /tmp/salus-root.cookies -X POST "${SALUS_URL}/t/root/authn/login" \
  -H "Content-Type: application/json" \
  -d "{
    \"email\": \"root-admin@example.internal\",
    \"password\": \"${ROOT_ADMIN_PASS}\"
  }" | jq '{principal_id, tenant_id}'

# (ii) Criar o tenant dedicado "wally" com política anti-bot Tier 0 compatível com BFF/LAN
TENANT_ID="$(curl -fsS -b /tmp/salus-root.cookies -X POST "${SALUS_URL}/api/v1/tenants" \
  -H "Content-Type: application/json" \
  -d '{
    "slug": "wally",
    "display_name": "Wally West CI/CD",
    "allow_self_registration": false,
    "session_ttl_seconds": 28800,
    "bot_defense_mode": "sovereign_lan_offline"
  }' | jq -r '.id')"
echo "TENANT_ID=${TENANT_ID}"
```

Em seguida, registre a aplicação confidencial em `POST /api/v1/tenants/${TENANT_ID}/apps` (guardando `.client_secret_once`, retornado uma única vez no `201 Created`):

```bash
APP_JSON="$(curl -fsS -b /tmp/salus-root.cookies \
  -X POST "${SALUS_URL}/api/v1/tenants/${TENANT_ID}/apps" \
  -H "Idempotency-Key: $(uuidgen)" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "wally-west-controller",
    "app_kind": "confidential_web",
    "require_dpop": false,
    "first_party_skip_consent": true,
    "redirect_uris": ["http://127.0.0.1:8390/auth/callback"],
    "allowed_grant_types": [
      "authorization_code",
      "refresh_token",
      "client_credentials",
      "urn:ietf:params:oauth:grant-type:token-exchange"
    ],
    "allowed_audiences": [
      "wally-west-api",
      "sovereign-iam-api"
    ],
    "allowed_scopes": [
      "openid",
      "profile",
      "email",
      "iam:authz:check",
      "iam:admin",
      "iam:users:read",
      "iam:users:write",
      "wally:admin",
      "wally:api",
      "wally:vault:manage",
      "wally:pipelines:read",
      "wally:pipelines:write",
      "wally:runs:operate",
      "wally:runs:trigger",
      "wally:runs:approve",
      "wally:operator",
      "wally:viewer"
    ]
  }')"

CLIENT_ID="$(printf '%s' "${APP_JSON}" | jq -r '.client_id')"
CLIENT_SECRET="$(printf '%s' "${APP_JSON}" | jq -r '.client_secret_once')"
printf 'CLIENT_ID=%s\nCLIENT_SECRET=%s\n' "${CLIENT_ID}" "${CLIENT_SECRET}"
```

> [!IMPORTANT]
> Cada campo do registro do Client App cumpre uma exigência estrita do protocolo entre o Wally West e o Salus `v1.2.0+`:
> - **`app_kind: "confidential_web"`** *(ou `"s2s_pqc_service"`)* e **`.client_secret_once`**: o Salus retorna o segredo em texto claro apenas uma vez na criação sob a chave `client_secret_once`. Clientes `"s2s_pqc_service"` exigem assinaturas pós-quânticas por padrão (`require_pqc_token_exchange = true`, bloqueando downgrade para `EdDSA` sem DPoP), enquanto `"confidential_web"` emite tokens PQC por padrão e também autoriza `EdDSA` compacto e fluxos OIDC PKCE `S256`.
> - **`require_dpop: false`**: o cliente HTTP interno da VM BEAM (`:httpc`) autentica chamadas S2S via `client_id` + `client_secret` confidenciais sobre TLS, sem cabeçalhos DPoP por requisição.
> - **`allowed_grant_types` contendo `"client_credentials"`**: sem `"client_credentials"`, a Sonda #6 (`s2s_handshake`), a introspecção PQC (`/oauth2/introspect`), a revogação (`/oauth2/revoke`) e a gestão S2S de usuários falham com `401 unauthorized_client`. Mantenha `"urn:ietf:params:oauth:grant-type:token-exchange"` para habilitar delegação RFC 8693 em `POST /api/v1/auth/token`.
> - **`allowed_audiences: ["wally-west-api", "sovereign-iam-api"]`**: o Salus `v1.2.0+` valida estritamente o destinatário de cada token. O Wally West emite tokens de Data Plane para `"wally-west-api"` (`WALLY_SALUS_AUDIENCE`) e tokens internos de Control Plane para `"sovereign-iam-api"` (`WALLY_SALUS_CONTROL_PLANE_AUDIENCE`) ao consultar `/oauth2/introspect` (`scope: "iam:authz:check"`) e `/api/v1/tenants/{id}/users` (`scope: "iam:admin iam:users:read iam:users:write"`). Omitir `"sovereign-iam-api"` gera erro `400 invalid_target`.
> - **`allowed_scopes`**: declara tanto os escopos administrativos do Salus (`iam:authz:check`, `iam:admin`, `iam:users:read`, `iam:users:write`) quanto os escopos RBAC do Wally West (`wally:*`), permitindo emitir tokens S2S com privilégio mínimo.

Por fim, cadastre os três usuários (`admin`, `devops`, `approver`) no tenant `wally` informando `role` (`"admin"` | `"operator"` | `"viewer"`) + `permissions` (senhas exigem no mínimo 12 caracteres) e remova o cookie temporário de bootstrap:

```bash
ADMIN_USER_PASS="$(openssl rand -base64 18)"
DEVOPS_USER_PASS="$(openssl rand -base64 18)"
APPROVER_USER_PASS="$(openssl rand -base64 18)"

curl -fsS -b /tmp/salus-root.cookies -X POST "${SALUS_URL}/api/v1/tenants/${TENANT_ID}/users" \
  -H "Content-Type: application/json" \
  -d "{
    \"email\": \"admin@wally.example.internal\",
    \"display_name\": \"Admin da Plataforma\",
    \"password\": \"${ADMIN_USER_PASS}\",
    \"role\": \"admin\",
    \"permissions\": [\"iam:admin\", \"wally:admin\"]
  }" | jq '{principal_id, email, role, permissions}'

curl -fsS -b /tmp/salus-root.cookies -X POST "${SALUS_URL}/api/v1/tenants/${TENANT_ID}/users" \
  -H "Content-Type: application/json" \
  -d "{
    \"email\": \"devops@wally.example.internal\",
    \"display_name\": \"Autor DevOps\",
    \"password\": \"${DEVOPS_USER_PASS}\",
    \"role\": \"operator\",
    \"permissions\": [\"wally:pipelines:read\", \"wally:pipelines:write\", \"wally:runs:trigger\"]
  }" | jq '{principal_id, email, role, permissions}'

curl -fsS -b /tmp/salus-root.cookies -X POST "${SALUS_URL}/api/v1/tenants/${TENANT_ID}/users" \
  -H "Content-Type: application/json" \
  -d "{
    \"email\": \"approver@wally.example.internal\",
    \"display_name\": \"Aprovador de Release\",
    \"password\": \"${APPROVER_USER_PASS}\",
    \"role\": \"operator\",
    \"permissions\": [\"wally:pipelines:read\", \"wally:runs:approve\"]
  }" | jq '{principal_id, email, role, permissions}'

rm -f /tmp/salus-root.cookies
```

## Passo 2: Escolher a `issuer_url` Correta para sua Topologia de Rede e Plugar no Wally West

O erro operacional mais comum em Docker é configurar `http://127.0.0.1:8460/t/wally` quando o Wally West roda dentro de um container: no namespace de rede do container, `127.0.0.1` aponta para o próprio container do Wally West, e não para o host ou para o container do Salus. Selecione a `issuer_url` compatível com a sua topologia:

| Topologia de Execução do Wally West | `issuer_url` Exata no Wally West | Configuração Necessária (Rede + `IAM_ISSUER_BASE_URL` no Salus) |
| :--- | :--- | :--- |
| **Wally direto no host** (`systemd`, release Mix ou `iex -S mix`) | `http://127.0.0.1:8460/t/wally` | Porta `:8460` do Salus publicada no loopback do host e `IAM_ISSUER_BASE_URL=http://127.0.0.1:8460` (padrão do `quickstart init`). |
| **Wally e Salus em containers Docker na mesma máquina** *(recomendado)* | `http://iam-server:8460/t/wally` *(ou `http://host.docker.internal:8460/t/wally`)* | Conecte o container do Wally à rede Docker do Salus (`docker network connect <rede_salus> wally-west-standalone`) **e** alinhe `IAM_ISSUER_BASE_URL=http://iam-server:8460` no `.env` do Salus (`docker compose -f docker-compose.quickstart.yml up -d`), garantindo que a claim `iss` dos tokens S2S coincida com `issuer_url`. |
| **Servidores, VMs, nós LXC ou clusters Kubernetes distintos** | `https://salus.example.internal/t/wally` | `IAM_ISSUER_BASE_URL=https://salus.example.internal` no Salus + roteamento HTTPS `:443` com DNS e cadeia TLS válida (`:verify_peer`; defina `WALLY_SALUS_CACERTFILE` para CA privada). |

O acoplamento pode ser ativado de duas maneiras. A resolução obedece à precedência determinística **`ui > env > none`**: qualquer registro salvo no cofre `AES-256-GCM` (`source: "ui"`) prevalece sobre variáveis `WALLY_SALUS_*` (`source: "env"`), enquanto `WALLY_ADMIN_TOKEN` permanece sempre válido como credencial *break-glass* local.

### Modo A: Em Tempo de Execução sem Restart (Cofre `AES-256-GCM` via API REST ou `#/integracoes`)

1. Execute o **teste pre-flight** sem alterar a configuração ativa (`POST /api/v1/integrations/iam/test`):

```bash
WALLY_URL="http://127.0.0.1:8390"
ISSUER_URL="http://127.0.0.1:8460/t/wally" # use http://iam-server:8460/t/wally se ambos rodarem em Docker

curl -fsS -X POST "${WALLY_URL}/api/v1/integrations/iam/test" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d "{
    \"provider\": \"salus\",
    \"issuer_url\": \"${ISSUER_URL}\",
    \"audience\": \"wally-west-api\",
    \"client_id\": \"${CLIENT_ID}\",
    \"client_secret\": \"${CLIENT_SECRET}\"
  }" | jq '{overall_status, probes: [.probes[] | {key, ok, http_status}]}'
```

2. Confirmado `"overall_status": "healthy"`, grave e ative o provedor cifrado em `wally-integrations.dets` (`0600`, cifrado sob `HKDF-SHA256(WALLY_MASTER_KEY)` com AAD contextual `"iam:client_secret:v1|salus|<issuer_url>"`):

```bash
curl -fsS -X PUT "${WALLY_URL}/api/v1/integrations/iam" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d "{
    \"provider\": \"salus\",
    \"enabled\": true,
    \"required\": true,
    \"display_name\": \"Salus IAM PQC\",
    \"issuer_url\": \"${ISSUER_URL}\",
    \"audience\": \"wally-west-api\",
    \"client_id\": \"${CLIENT_ID}\",
    \"client_secret\": \"${CLIENT_SECRET}\"
  }" | jq '{provider, source, configured, required, client_secret_sha256_prefix}'
```

Antes de aplicar `required: true`, o cofre valida automaticamente o OIDC Discovery e o JWKS do emissor; se houver falha de rede ou certificado, a escrita aborta em modo fail-closed com `422 IAM_PROBE_FAILED_BEFORE_ENFORCE`, preservando o estado anterior sem bloquear o nó.

3. **Fluxo equivalente pela Console Web**:
   - Abra **`#/integracoes`** e clique no card **`Identidade (IAM)`** (ou acesse **`#/auth`** → aba **`Provedor`**) para abrir **Provedor de Identidade Plugável (IAM)**.
   - Selecione o adaptador **`Salus IAM (PQC)`**.
   - Preencha **Issuer / Base URL do Salus IAM** (`ISSUER_URL`), **Audience esperada** (`wally-west-api`), **Client ID S2S** e **Client Secret S2S**, marcando **Exigir autenticação obrigatória para operar este nó**.
   - Clique em **`Testar Handshake`** para conferir as 6 sondas ao vivo e depois em **`Salvar Provedor`** para cifrar no cofre sem reiniciar a VM BEAM.

### Modo B: Declarativo por Variáveis de Ambiente (`.env` / Docker Compose / Kubernetes)

Em implantações GitOps ou containers imutáveis, declare o bloco `WALLY_SALUS_*` no `.env` (ou em `k8s/01-secrets.example.yaml` dentro de `wally-controller-secrets`) junto de `WALLY_MASTER_KEY` e `WALLY_ADMIN_TOKEN`:

```dotenv
# Chave mestra obrigatória do cofre e credencial break-glass administrativa local permanente
WALLY_MASTER_KEY=<hex-64-gerado-com-openssl-rand-hex-32>
WALLY_ADMIN_TOKEN=<hex-64-gerado-com-openssl-rand-hex-32>

# Acoplamento declarativo com o Salus IAM Auth (source: "env")
WALLY_SALUS_ISSUER_URL=http://iam-server:8460/t/wally
WALLY_SALUS_AUDIENCE=wally-west-api
WALLY_SALUS_CONTROL_PLANE_AUDIENCE=sovereign-iam-api
WALLY_SALUS_CLIENT_ID=<client_id_do_passo_1>
WALLY_SALUS_CLIENT_SECRET=<client_secret_do_passo_1>
WALLY_SALUS_REQUIRED=true

# Bundle PEM opcional de CA raiz privada/corporativa para verificação TLS estrita (:verify_peer)
# WALLY_SALUS_CACERTFILE=/etc/ssl/certs/ca-interna.pem
```

Aplique com `docker compose up -d`. Lembre-se da precedência `ui > env > none`: se alguém gravou anteriormente um override pela interface (`source: "ui"`), inclusive `{"provider": "none"}`, esse registro do cofre prevalece sobre o `.env` até ser removido com `DELETE /api/v1/integrations/iam`.

## Passo 3: Validar as 6 Sondas (`GET /api/v1/auth/connectivity` e Estação `#/auth`)

Consulte a matriz completa de diagnóstico pelo terminal (ou abra **`#/auth`** → **`Conectividade`** na Console Web):

```bash
curl -fsS http://127.0.0.1:8390/api/v1/auth/connectivity | jq .
```

Confirme `"overall_status": "healthy"` e `"ok": true` nas 6 sondas:

| # | Chave da Sonda | Endpoint Verificado no Salus | O que `"ok": true` Comprova |
| :---: | :--- | :--- | :--- |
| 1 | `liveness` | `GET {base_url}/health` | Processo Salus ativo e auto-testes criptográficos pós-quânticos aprovados (`pqc_kat_verified=true`). |
| 2 | `readiness` | `GET {base_url}/ready` | Pool PostgreSQL 16 e cofre de chaves do Salus íntegros (`postgres_ok=true, vault_ok=true`). |
| 3 | `oidc_discovery` | `GET {issuer}/.well-known/openid-configuration` | Tenant `wally` existente e metadados OIDC coerentes com `issuer_url`. |
| 4 | `jwks_eddsa` | `GET {issuer}/.well-known/jwks.json` | Pelo menos 1 chave pública `Ed25519` (`OKP`) publicada para validação local em `< 0,1 ms`. |
| 5 | `jwks_pqc` | `GET {issuer}/.well-known/pqc-jwks.json` | Chaves públicas pós-quânticas ativas (`Ed25519+ML-DSA-65` / `ML-DSA-65`) publicadas no tenant. |
| 6 | `s2s_handshake` | `POST {issuer}/oauth2/token` | `client_id` + `client_secret` emitiram com sucesso um token PQC de serviço (`scope: "iam:authz:check"`, `audience: "sovereign-iam-api"`). |

## Passo 4: Matriz RBAC Fail-Closed, Login Humano e Teste Real de Segregação de Funções (`SoD`)

O `WallyWest.Router` aplica **RBAC fail-closed** em todas as rotas protegidas: qualquer token Bearer JWT ou PQC sem papéis (`roles == []`) recebe `403 FORBIDDEN`, e o escopo isolado `wally:api` jamais concede escrita, gestão de cofre ou disparo de runs.

### Matriz Completa de Papéis do Salus para Capacidades do `WallyWest.Router`

| Capacidade no Router | Operações Protegidas | Papéis Aceitos na Sessão Humana Phantom (`salus_session`) | Papéis Aceitos em Bearer JWT / PQC (`salus_bearer`) |
| :--- | :--- | :--- | :--- |
| `:iam_admin` | `/api/v1/auth/users*`, `/api/v1/integrations/iam*`, `/api/v1/plugin-packages*`, `/api/v1/system/*`, `/api/v1/auth/token` usando S2S padrão | `iam:admin` **ou** `wally:admin` | **`iam:admin` obrigatório** (`wally:admin` isolado não concede `:iam_admin` via Bearer) |
| `:vault_manage` | `/api/v1/integrations*`, `/api/v1/secrets*`, `/api/v1/notifications*`, `/api/v1/runners*`, `/api/v1/mcp/config`, `/api/v1/system/*` | `iam:admin`, `wally:admin` ou `wally:vault:manage` | `iam:admin`, `wally:admin` ou `wally:vault:manage` |
| `:pipelines_write` | Criar/editar/excluir pipelines, GitOps `/bind` e `/sync`, `/api/v1/templates*`, `/api/v1/plugins*`, `/api/v1/marketplace/:slug/instantiate` | `iam:admin`, `wally:admin` ou `wally:pipelines:write` | `iam:admin`, `wally:admin` ou `wally:pipelines:write` |
| `:runs_operate` | Disparar runs, cancelar runs/jobs, retry de jobs, aprovar/rejeitar gates *(sujeito a `approval.roles` + `forbid_trigger_author` no gate)* | `iam:admin`, `wally:admin`, `wally:operator`, `wally:runs:trigger`, `wally:runs:approve` ou `wally:pipelines:write` | `iam:admin`, `wally:admin`, `wally:operator`, `wally:runs:trigger`, `wally:runs:approve` ou `wally:pipelines:write` |
| `:token_api` | `POST /api/v1/auth/token/introspect` e `/api/v1/auth/token/revoke` | `iam:admin` ou `wally:admin` | `iam:admin`, **ou** `wally:api` *(quando não combinado com `wally:viewer` / `wally:operator`)* |
| `:read` | Consultar pipelines visíveis (filtradas por `acl.read`), runs, logs, artefatos, fila, OpenAPI 3.1 e `#/docs` | Qualquer papel `wally:*` ou `iam:*` | Qualquer papel `wally:*` ou `iam:*` (`roles == []` falha fechado com `403 FORBIDDEN`) |

> [!TIP]
> Observe duas distinções deliberadas de defesa em profundidade no `WallyWest.Router`:
> 1. **`:iam_admin` via Bearer** exige explicitamente `"iam:admin"`, enquanto sessões humanas interativas por cookie (`salus_session`) aceitam `"wally:admin"` ou `"iam:admin"`.
> 2. **`"wally:api"` isolado** em tokens Bearer concede **apenas `:read` e `:token_api`**. Ao emitir tokens para automações de CI/CD ou MCP, combine sempre `"wally:api"` com os escopos operacionais necessários (como `"wally:runs:trigger"` ou `"wally:pipelines:write"`).

### Roteiro Prático `curl`: Login Phantom + Bloqueio de Auto-Aprovação (`SoD` `author != approver`)

Execute o roteiro abaixo usando as senhas de `devops@wally.example.internal` e `approver@wally.example.internal` obtidas no Passo 1 para validar a sessão Phantom (`wally_salus_sid`) e comprovar o bloqueio `403 FORBIDDEN` contra auto-aprovação:

```bash
WALLY_URL="http://127.0.0.1:8390"

# 1. Login humano como devops@wally.example.internal salvando o cookie Phantom wally_salus_sid
#    (Se a conta tiver MFA TOTP ativo, adicione "totp_code": "123456" no JSON)
curl -fsS -c /tmp/devops.cookies -X POST "${WALLY_URL}/api/v1/auth/login" \
  -H "Content-Type: application/json" \
  -d "{
    \"email\": \"devops@wally.example.internal\",
    \"password\": \"${DEVOPS_USER_PASS}\"
  }" | jq '{authenticated, auth_method, email: .principal.email, roles: .principal.direct_roles}'

# 2. Criar uma pipeline com gate manual exigindo wally:runs:approve e forbid_trigger_author: true
SOD_PIPE_ID="$(curl -fsS -b /tmp/devops.cookies -X POST "${WALLY_URL}/api/v1/pipelines" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "deploy-prod-sod-demo",
    "steps": [
      {
        "key": "empacotar",
        "name": "Gerar Artefato de Release",
        "timeout_seconds": 60,
        "commands": ["echo release-v1 > artefato.txt"]
      },
      {
        "key": "aprovar-prod",
        "name": "Gate SoD de Producao",
        "needs": ["empacotar"],
        "approval": {
          "roles": ["wally:runs:approve"],
          "forbid_trigger_author": true,
          "timeout_minutes": 60
        }
      },
      {
        "key": "publicar",
        "name": "Publicar em Producao",
        "needs": ["aprovar-prod"],
        "timeout_seconds": 60,
        "commands": ["echo deploy-concluido-apos-sod"]
      }
    ]
  }' | jq -r '.id')"

# 3. Disparar a run como devops@wally.example.internal e capturar o job parado em waiting_approval
RUN_ID="$(curl -fsS -b /tmp/devops.cookies \
  -X POST "${WALLY_URL}/api/v1/pipelines/${SOD_PIPE_ID}/triggers" \
  -H "Content-Type: application/json" \
  -d '{"kind": "manual"}' | jq -r '.id')"

sleep 2
GATE_JOB_ID="$(curl -fsS -b /tmp/devops.cookies "${WALLY_URL}/api/v1/runs/${RUN_ID}" \
  | jq -r '.steps[] | select(.key == "aprovar-prod") | .job_id')"
echo "GATE_JOB_ID=${GATE_JOB_ID}"

# 4. Tentar auto-aprovar com o mesmo usuário devops -> DEVE retornar HTTP 403 FORBIDDEN
HTTP_SELF="$(curl -s -o /tmp/self-approve.json -w '%{http_code}' \
  -b /tmp/devops.cookies -X POST "${WALLY_URL}/api/v1/jobs/${GATE_JOB_ID}/approve" \
  -H "Content-Type: application/json" \
  -d '{"note": "Tentativa de auto-aprovacao"}')"
printf 'Auto-aprovacao HTTP=%s body=%s\n' "${HTTP_SELF}" "$(cat /tmp/self-approve.json)"

# 5. Autenticar como approver@wally.example.internal e aprovar o gate -> HTTP 200 OK
curl -fsS -c /tmp/approver.cookies -X POST "${WALLY_URL}/api/v1/auth/login" \
  -H "Content-Type: application/json" \
  -d "{
    \"email\": \"approver@wally.example.internal\",
    \"password\": \"${APPROVER_USER_PASS}\"
  }" | jq '{authenticated, email: .principal.email, roles: .principal.direct_roles}'

curl -fsS -b /tmp/approver.cookies -X POST "${WALLY_URL}/api/v1/jobs/${GATE_JOB_ID}/approve" \
  -H "Content-Type: application/json" \
  -d '{"note": "GMUD CHG-2048 conferida por aprovador independente"}' \
  | jq '{id, step_key, status}'

sleep 2
curl -fsS -b /tmp/approver.cookies "${WALLY_URL}/api/v1/runs/${RUN_ID}" | jq '{id, status}'
rm -f /tmp/devops.cookies /tmp/approver.cookies /tmp/self-approve.json
```

## Passo 5: Emitir e Usar os 4 Formatos de Tokens S2S Pós-Quânticos (`CLI`, `CI/CD`, `MCP` e `Plugin SDK OBO`)

A rota `POST /api/v1/auth/token` emite tokens S2S aceitando `client_id` + `client_secret` explícitos no payload ou, quando invocada por uma sessão autenticada com `:iam_admin` ou `WALLY_ADMIN_TOKEN`, reutilizando automaticamente as credenciais S2S cifradas do nó (fixadas em `audience: "wally-west-api"`).

### Suítes Criptográficas S2S Suportadas (`requested_token_type`)

| Suíte / Formato | Valor de `requested_token_type` | Estrutura e `token_format` | Verificação no Wally West |
| :--- | :--- | :--- | :--- |
| **1. Híbrido Pós-Quântico 4-Partes** *(padrão)* | Omitido, ou `"urn:sovereign:params:oauth:token-type:pqc-hybrid-jwt"` | 4 partes `<hdr>.<pay>.<ed25519>.<mldsa65>` (`"hybrid_pqc_mldsa65"`) | Introspecção S2S fail-closed em `/oauth2/introspect` + validação `iss`/`aud`/`exp`/`nbf`. |
| **2. Composto Não-Separável RFC 10073** | `"MLDSA65-Ed25519-SHA512"` *(ou `"urn:sovereign:params:oauth:token-type:pqc-composite-jws"`)* | JWS de 3 partes com assinatura composta (`"pqc_rfc10073_composite"`) | Introspecção S2S fail-closed em `/oauth2/introspect` + hidratação de claims assinadas. |
| **3. NIST FIPS 204 ML-DSA-65 Pura** | `"ML-DSA-65"` *(ou `"urn:sovereign:params:oauth:token-type:mldsa65-jws"`)* | JWS `AKP` pós-quântico de 3 partes (`"pqc_mldsa65_akp"`) | Introspecção S2S fail-closed em `/oauth2/introspect` + hidratação de claims assinadas. |
| **4. Clássico Compacto EdDSA** | `"EdDSA"` *(requer `app_kind: "confidential_web"` ou vínculo DPoP)* | JWT `Ed25519` de 3 partes (`"eddsa_jwt"`) | **100% offline em ETS** (`< 0,1 ms` via `:crypto.verify` contra JWKS em cache). |

### Emitindo Cada um dos 4 Formatos em `POST /api/v1/auth/token`

```bash
WALLY_URL="http://127.0.0.1:8390"

# 1. Híbrido Pós-Quântico 4-partes padrão (Ed25519 + ML-DSA-65)
TOKEN_HYBRID="$(curl -fsS -X POST "${WALLY_URL}/api/v1/auth/token" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "grant_type": "client_credentials",
    "scope": "wally:api wally:pipelines:read wally:runs:trigger",
    "requested_token_type": "urn:sovereign:params:oauth:token-type:pqc-hybrid-jwt"
  }' | tee /tmp/tok1.json | jq -r '.access_token')"
jq '{token_format, suite_id, expires_in, scope}' /tmp/tok1.json

# 2. Composto RFC 10073 de 3 partes (MLDSA65-Ed25519-SHA512)
TOKEN_RFC10073="$(curl -fsS -X POST "${WALLY_URL}/api/v1/auth/token" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "grant_type": "client_credentials",
    "scope": "wally:api wally:pipelines:read wally:runs:trigger",
    "requested_token_type": "MLDSA65-Ed25519-SHA512"
  }' | jq -r '.access_token')"

# 3. NIST FIPS 204 ML-DSA-65 pura de 3 partes (AKP)
TOKEN_MLDSA="$(curl -fsS -X POST "${WALLY_URL}/api/v1/auth/token" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "grant_type": "client_credentials",
    "scope": "wally:api wally:pipelines:read",
    "requested_token_type": "ML-DSA-65"
  }' | jq -r '.access_token')"

# 4. Clássico compacto EdDSA de 3 partes (validação offline em ETS < 0,1 ms)
#    Clientes s2s_pqc_service bloqueiam downgrade para EdDSA sem DPoP; use o client confidential_web
#    (SALUS_OIDC_CLIENT_ID de wally-oidc.env na Opção 1A, ou CLIENT_ID da Opção 1B):
EDDSA_CLIENT_ID="${SALUS_OIDC_CLIENT_ID:-${CLIENT_ID}}"
EDDSA_CLIENT_SECRET="${SALUS_OIDC_CLIENT_SECRET:-${CLIENT_SECRET}}"
TOKEN_EDDSA="$(curl -fsS -X POST "${WALLY_URL}/api/v1/auth/token" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d "{
    \"grant_type\": \"client_credentials\",
    \"client_id\": \"${EDDSA_CLIENT_ID}\",
    \"client_secret\": \"${EDDSA_CLIENT_SECRET}\",
    \"scope\": \"wally:api wally:pipelines:read\",
    \"requested_token_type\": \"EdDSA\"
  }" | jq -r '.access_token')"

rm -f /tmp/tok1.json
```

### Usando o Token Emitido na CLI `wally`, no Servidor MCP, em Plugins Camada 2 (`OBO`) e no Ciclo de Vida

```bash
# A) CLI oficial wally (WALLY_TOKEN tem precedência sobre o WALLY_ADMIN_TOKEN do .env)
WALLY_TOKEN="${TOKEN_HYBRID}" ./bin/wally status

# B) Servidor MCP Governado de 14 Tools (Claude Code, Cursor, VS Code, Antigravity)
claude mcp add --transport http wally-west http://127.0.0.1:8390/api/v1/mcp \
  --header "Authorization: Bearer ${TOKEN_HYBRID}"

curl -fsS -X POST http://127.0.0.1:8390/api/v1/mcp \
  -H "Authorization: Bearer ${TOKEN_HYBRID}" \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}' \
  | jq '{tools_count: (.result.tools | length)}'

# C) Gateway do Plugin SDK Camada 2 + Delegação On-Behalf-Of (X-Wally-On-Behalf-Of):
#    1. O chamador invoca /api/v1/x/<plugin-id>/* autenticado com o Bearer Salus PQC
#       (ou cookie wally_salus_sid). O PluginGateway remove a credencial bruta do Salus e
#       injeta X-Wally-Plugin-Token (JWT STS Ed25519 de 60 s restrito a granted ∩ papéis Salus).
#    2. No backend externo do plugin Camada 2, reenvie esse X-Wally-Plugin-Token recebido em
#       X-Wally-On-Behalf-Of junto da API key wally_plg_* para preservar ACL e SoD do Salus:
#    curl -fsS http://127.0.0.1:8390/api/v1/runs \
#      -H "Authorization: Bearer ${WALLY_PLUGIN_API_KEY}" \
#      -H "X-Wally-On-Behalf-Of: ${X_WALLY_PLUGIN_TOKEN_RECEBIDO}"

# D) Introspectar claims ativas e revogar imediatamente o token ao encerrar a automação
curl -fsS -X POST http://127.0.0.1:8390/api/v1/auth/token/introspect \
  -H "Authorization: Bearer ${TOKEN_HYBRID}" \
  -H "Content-Type: application/json" \
  -d "{\"token\": \"${TOKEN_HYBRID}\"}" | jq '{active, sub, aud, scope}'

curl -fsS -X POST http://127.0.0.1:8390/api/v1/auth/token/revoke \
  -H "Authorization: Bearer ${TOKEN_HYBRID}" \
  -H "Content-Type: application/json" \
  -d "{\"token\": \"${TOKEN_HYBRID}\"}" | jq .
```

## Passo 6: Produção HTTPS (`:verify_peer` + `WALLY_SALUS_CACERTFILE`), TLS Pós-Quântico L4 vs. Reverse Proxy L7 e Solução de Problemas

### Verificação Estrita de Certificados HTTPS (`WALLY_SALUS_CACERTFILE`)

Sempre que `issuer_url` utiliza `https://`, `WallyWest.Auth.Salus` ativa verificação estrita de certificado no `:ssl` do Erlang/OTP (`verify: :verify_peer`, `depth: 4`, SNI e validação RFC 6125 de SAN wildcard via `:public_key.pkix_verify_hostname_match_fun(:https)`).

- **CA Pública (Let's Encrypt, DigiCert, ZeroSSL)**: validada automaticamente contra o bundle de CAs do sistema operacional (`:public_key.cacerts_get()`).
- **CA Privada / Corporativa Interna**: monte o arquivo PEM em modo somente leitura no container do Wally West e aponte `WALLY_SALUS_CACERTFILE=/etc/ssl/certs/ca-interna.pem`. Certificados autoassinados sem CA correspondente falham fechado já no pre-flight.

### Diferença Crítica em `IAM_ENV=production`: Passthrough TLS L4 vs. Terminação TLS L7

Quando o Salus IAM Auth opera em `IAM_ENV=production`, seu motor adaptativo de risco (`defense.risk_policies`) inspeciona a negociação pós-quântica do transporte TLS:

1. **Passthrough TCP L4 (`nginx stream` + `ssl_preread` encaminhando TLS direto para `:8460`)**: preserva o handshake TLS 1.3 híbrido pós-quântico (`X25519MLKEM768`) ponta a ponta até o Salus. O sinal `tls_pqc_negotiated` chega como `true`, e `require_pqc_tls_signal = true` funciona nativamente sem ajustes extras.
2. **Terminação TLS L7 (Nginx `http`, Traefik, Caddy ou ALB terminando o TLS e encaminhando HTTP interno para `:8460`)**: como o trecho interno entre o proxy L7 e `:8460` ocorre em HTTP puro (ou TLS clássico), o Salus observa `tls_pqc_negotiated = false`. Na política padrão `sovereign_default` em `IAM_ENV=production`, a ausência do sinal TLS PQC soma `+35` pontos de risco e exige atestação Tier 1, fazendo `POST /api/v1/auth/login` no BFF do Wally retornar **`403 BOT_ATTESTATION_REQUIRED`**.

Se você publicar o Salus atrás de um **reverse proxy L7 com terminação TLS**, execute uma única vez o comando SQL idempotente abaixo no PostgreSQL 16 do Salus (substituindo `<TENANT_UUID>` pelo `tenant_id` do tenant `wally` obtido no Passo 1) para autorizar login BFF Tier 0 HMAC atrás do proxy L7:

```sql
INSERT INTO defense.risk_policies (tenant_id, defense_mode, require_pqc_tls_signal)
VALUES ('<TENANT_UUID>', 'sovereign_lan_offline', FALSE)
ON CONFLICT (tenant_id) DO UPDATE
SET defense_mode = EXCLUDED.defense_mode,
    require_pqc_tls_signal = FALSE;
```

### Tabela Rápida de Troubleshooting e Desacoplamento Break-Glass

| HTTP / Código de Erro | Causa Raiz | Correção Exata |
| :--- | :--- | :--- |
| `422 IAM_PROBE_FAILED_BEFORE_ENFORCE` | `PUT /api/v1/integrations/iam` com `required: true` não alcançou `/.well-known/openid-configuration` ou `/.well-known/jwks.json`, ou `:verify_peer` rejeitou a CA TLS. | Use o nome de serviço na rede Docker (`http://iam-server:8460/t/wally` em vez de `127.0.0.1`), confira o sufixo `/t/<slug>` e configure `WALLY_SALUS_CACERTFILE` para CA privada. |
| `422 TOKEN_REQUIRED_ON_URL_CHANGE` | Alteração de `issuer_url` ou `provider` quando já havia `client_secret` cifrado no cofre (proteção anti-exfiltração `rekey_guard`). | Reenvie `client_secret` na mesma requisição `PUT /api/v1/integrations/iam` (ou envie `"clear_client_secret": true`). |
| `400 invalid_target` *(na Sonda #6 ou `/introspect`)* | O Client App no Salus não possui `"sovereign-iam-api"` ou `"wally-west-api"` em `allowed_audiences`. | Inclua ambos `"allowed_audiences": ["wally-west-api", "sovereign-iam-api"]` no cadastro do Client App no Salus. |
| `401 unauthorized_client` *(na Sonda #6 ou `/token`)* | `client_id` / `client_secret` divergentes, `"client_credentials"` ausente de `allowed_grant_types` ou `require_dpop: true`. | Confirme `require_dpop: false` e a presença de `"client_credentials"` em `allowed_grant_types`. |
| `401 UNAUTHORIZED` *(ao usar token Bearer S2S recém-emitido no Wally)* | Divergência da claim `iss` entre `IAM_ISSUER_BASE_URL` do Salus (ex.: `http://127.0.0.1:8460`) e `issuer_url` do Wally em Docker (`http://iam-server:8460/t/wally`), ou token revogado/expirado. | Alinhe `IAM_ISSUER_BASE_URL` no `.env` do Salus com a origem exata configurada em `issuer_url` do Wally (sem `/t/<slug>`), recrie o `iam-server` e emita um novo token. |
| `403 BOT_ATTESTATION_REQUIRED` *(em `/api/v1/auth/login`)* | Salus em `IAM_ENV=production` atrás de proxy reverso L7 (`tls_pqc_negotiated = false`) com `require_pqc_tls_signal = true`. | Mude o proxy para passthrough L4 `stream` até `:8460` **ou** aplique o `INSERT ... ON CONFLICT` com `require_pqc_tls_signal = FALSE` em `defense.risk_policies`. |
| `403 FORBIDDEN` *(token Bearer válido recusado na rota)* | Token com `roles == []` (fail-closed), ou apenas `"wally:api"` em rota de escrita/disparo/cofre, ou sem `"iam:admin"` em rota `:iam_admin`. | Emita o token incluindo os escopos explícitos da operação (`wally:pipelines:write`, `wally:runs:trigger`, `wally:vault:manage` ou `iam:admin`). |

#### Operação Break-Glass e Desacoplamento Imediato Sem Downtime

Em caso de indisponibilidade ou janela de manutenção do servidor Salus IAM, `WALLY_ADMIN_TOKEN` continua autenticando operações administrativas localmente sem depender de chamadas externas. Para desplugar o Salus imediatamente em runtime (inclusive sobrepondo variáveis `WALLY_SALUS_*` presentes no `.env`) e retornar ao modo `Token Local / LAN` sem reiniciar o container:

```bash
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/iam \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"provider": "none"}' | jq '{provider, source, configured}'
```
