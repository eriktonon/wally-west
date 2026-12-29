---
title: "Coupling Post-Quantum Salus IAM Auth Step by Step"
slug: "acoplamento-salus-iam-pqc"
sidebar_position: 7
category: "integracoes-e-cofre"
order: 7
version: "0.9.0"
---

# Coupling Post-Quantum Salus IAM Auth Step by Step

Wally West runs 100% standalone by default (`Local Token / LAN` or generic `OIDC / JWKS` via `WallyWest.Auth.Provider`) with zero external database or identity server dependency. When your platform requires post-quantum cryptography (NIST FIPS 203/204), server-side Phantom sessions, centralized multi-user directory management, and cryptographic Segregation of Duties (`SoD`), `WallyWest.Auth.Salus` couples natively with **[Salus IAM Auth](https://github.com/eriktonon/salus-iam-auth)** (`v1.2.1+`) using zero external Hex packages.

This runbook walks through the complete setup from an empty directory to a verified 6-probe connection, human RBAC/SoD gate enforcement, post-quantum service-to-service (`S2S`) token issuance across all four formats, and production HTTPS behind Layer 4 or Layer 7 load balancers.

## Coupling Architecture (When to Use It and What It Unlocks)

Switching the active identity adapter to `provider: "salus"` (either live inside the `AES-256-GCM` vault or declaratively via `WALLY_SALUS_*` environment variables) activates four integrated subsystems in the BEAM controller:

1. **Phantom Cookie Human Session BFF (`wally_salus_sid`, `~135 B`)**: `POST /api/v1/auth/login` forwards `email`, `password`, and optional `totp_code` (TOTP MFA) to `POST {issuer}/authn/login`, automatically completes Salus Tier 0 HMAC BotDefense challenges (`/api/v1/defense/challenge` and `/api/v1/defense/verify`), and sets a compact `HttpOnly` `SameSite` cookie (`wally_salus_sid`). Keeping the browser cookie at `~135 B` avoids the `4,096 B` browser cookie ceiling that raw `ML-DSA-65` signatures (`~3.3 KiB` binary / `~4.4 KiB` Base64URL) would exceed. Subsequent UI requests resolve in memory from ETS (`{:phantom_session, SHA-256(raw_sid)}`, `15 s` TTL) with upstream fallback to `GET {issuer}/authn/me`.
2. **Sub-`0.1 ms` Offline `EdDSA` JWT Verification**: compact 3-part `EdDSA` (`Ed25519`) Bearer tokens are verified locally via Erlang `:crypto` against keys cached in ETS from `{issuer}/.well-known/jwks.json` (`300 s` TTL with a `15 s` key-rotation refetch cooldown).
3. **Post-Quantum S2S Issuance, Fail-Closed Introspection, and Revocation**: `POST /api/v1/auth/token`, `/api/v1/auth/token/introspect`, and `/api/v1/auth/token/revoke` bridge to Salus `/oauth2/token`, `/oauth2/introspect`, and `/oauth2/revoke`. Four-part hybrid tokens (`Ed25519+ML-DSA-65`), RFC 10073 non-separable composite JWS tokens (`MLDSA65-Ed25519-SHA512`), and pure NIST FIPS 204 tokens (`ML-DSA-65`) are verified fail-closed via authenticated S2S introspection.
4. **Tenant Directory BFF (`#/auth` and `/api/v1/auth/users*`)**: administrators create, inspect, lock, update roles/MFA, and delete tenant users directly from the Manager station (`#/auth`), immediately purging cached `:phantom_session` entries in ETS whenever permissions change.

```mermaid
flowchart LR
    Browser["Web Console Browser"] -->|"Cookie wally_salus_sid (~135 B)"| Router["WallyWest.Router (:8390)"]
    Automation["wally CLI / CI / MCP / Plugins"] -->|"Bearer PQC (ML-DSA-65) or EdDSA"| Router
    Router --> Provider["WallyWest.Auth.Provider (provider: salus)"]
    Provider --> Ets["ETS Cache (SHA-256 Phantom 15s + JWKS 300s)"]
    Provider -->|"POST /authn/login + GET /authn/me + Tier 0 HMAC"| SalusAuthn["Salus IAM Auth (:8460 /t/wally)"]
    Provider -->|"GET /.well-known/jwks.json + pqc-jwks.json"| SalusAuthn
    Provider -->|"POST /oauth2/token + /introspect + /revoke"| SalusOAuth["Salus OAuth 2.1 & PQC STS"]
    Provider -->|"CRUD /api/v1/tenants/{id}/users"| SalusUsers["Salus Tenant Directory (PG16)"]
```

![Pluggable Identity Provider panel with Salus IAM PQC](/docs/img/en-iam-plugavel-sem-salus-e-headless.png "The #/integracoes station showing Local token / LAN, Salus IAM (PQC), and Generic OIDC / JWKS adapters")

## Step 1: Start and Provision Salus IAM Auth from Scratch

You can provision the `wally` tenant, S2S confidential client, and initial RBAC/SoD users either automatically in 60 seconds with `salus-cli` (**Option 1A**) or manually over REST against an existing Salus cluster (**Option 1B**).

### Option 1A: Automated 60-Second Setup with `salus-cli` (`examples/wally-west-bootstrap.json`)

From a clean checkout of the `salus-iam-auth` repository, generate the quickstart `.env`, start PostgreSQL 16 + `iam-server` on `:8460`, and apply the official `examples/wally-west-bootstrap.json` manifest (if `salus` is not on your `PATH`, replace `salus` with `cargo run --release -p salus-cli --`):

```bash
git clone https://github.com/eriktonon/salus-iam-auth.git
cd salus-iam-auth

# 1. Generate cryptographic keys + one-time setup token (.env 0600) and start Salus (:8460)
salus quickstart init --env-out .env
docker compose -f docker-compose.quickstart.yml up -d --build

# 2. Wait until liveness (/health) and PG16 readiness (/ready) report healthy
until curl -fsS http://127.0.0.1:8460/ready >/dev/null; do sleep 1; done

# 3. Apply the official Wally West tenant, OIDC + S2S PQC apps, and 3-user RBAC/SoD manifest
SETUP_TOKEN="$(grep '^IAM_BOOTSTRAP_SETUP_TOKEN=' .env | cut -d= -f2)"
salus bootstrap apply \
  --url http://127.0.0.1:8460 \
  --setup-token "${SETUP_TOKEN}" \
  --file examples/wally-west-bootstrap.json \
  --out-creds ./out-creds
```

Inspect and load the generated credentials directory (`./out-creds`, `0700` directory with `0600` files):

```bash
# S2S and OIDC environment blocks generated for Wally West
cat ./out-creds/wally-s2s.env
set -a && . ./out-creds/wally-s2s.env && . ./out-creds/wally-oidc.env && set +a
CLIENT_ID="${WALLY_SALUS_CLIENT_ID}"
CLIENT_SECRET="${WALLY_SALUS_CLIENT_SECRET}"

# Initial passwords for admin, devops, and approver accounts
jq -r '.provisioned_users[] | "\(.email) -> \(.initial_password)"' \
  ./out-creds/salus-agent-creds.json
```

`examples/wally-west-bootstrap.json` provisions three distinct identities tailored to test Segregation of Duties right away:

- `admin@wally.example.internal`: full platform and IAM administration (`iam:admin`, `wally:admin`).
- `devops@wally.example.internal`: authors and triggers pipelines (`wally:pipelines:read`, `wally:pipelines:write`, `wally:runs:trigger`), without approval authority.
- `approver@wally.example.internal`: reviews and approves production gates (`wally:pipelines:read`, `wally:runs:approve`).

### Option 1B: Manual Provisioning via REST API (`curl`) on an Existing Salus Instance

If you already operate a Salus IAM Auth instance, run the sequence below to bootstrap (if virgin), create the `wally` tenant, register the confidential S2S OAuth 2.1 application, and create the three RBAC accounts:

```bash
SALUS_URL="http://127.0.0.1:8460"

# (i) Virgin instance only: consume IAM_BOOTSTRAP_SETUP_TOKEN once to create root admin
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

# Sign in to the root tenant and capture the sovereign_iam_sid Phantom cookie
# (If IAM_ENV=production runs over plain HTTP behind L7, include Tier 0 x-bot-attestation)
curl -fsS -c /tmp/salus-root.cookies -X POST "${SALUS_URL}/t/root/authn/login" \
  -H "Content-Type: application/json" \
  -d "{
    \"email\": \"root-admin@example.internal\",
    \"password\": \"${ROOT_ADMIN_PASS}\"
  }" | jq '{principal_id, tenant_id}'

# (ii) Create the dedicated "wally" tenant with LAN/BFF-friendly Tier 0 bot defense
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

Next, register the confidential Client Application in `POST /api/v1/tenants/${TENANT_ID}/apps` (capturing `.client_secret_once`, which is returned once on `201 Created`):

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
> Every field in the Client App registration above enforces a specific runtime contract:
> - **`app_kind: "confidential_web"`** *(or `"s2s_pqc_service"`)* and **`.client_secret_once`**: Salus returns the plaintext secret once at creation under `client_secret_once`. `"s2s_pqc_service"` clients enforce post-quantum signatures by default (`require_pqc_token_exchange = true`, blocking downgrade to classical `EdDSA` without DPoP), whereas `"confidential_web"` mints PQC tokens by default while also permitting compact `EdDSA` and OIDC PKCE `S256` flows.
> - **`require_dpop: false`**: Wally West's BEAM `:httpc` S2S adapter authenticates with confidential `client_id` + `client_secret` over TLS and does not attach per-request DPoP proof JWTs.
> - **`allowed_grant_types` must include `"client_credentials"`**: without `"client_credentials"`, Probe #6 (`s2s_handshake`), PQC token introspection (`/oauth2/introspect`), token revocation (`/oauth2/revoke`), and S2S directory calls fail with `401 unauthorized_client`. Include `"urn:ietf:params:oauth:grant-type:token-exchange"` to enable RFC 8693 delegation via `POST /api/v1/auth/token`.
> - **`allowed_audiences: ["wally-west-api", "sovereign-iam-api"]`**: Salus `v1.2.0+` validates target audiences strictly. Wally West mints Data-Plane tokens targeting `"wally-west-api"` (`WALLY_SALUS_AUDIENCE`) and internal Control-Plane service tokens targeting `"sovereign-iam-api"` (`WALLY_SALUS_CONTROL_PLANE_AUDIENCE`) to call `/oauth2/introspect` (`scope: "iam:authz:check"`) and `/api/v1/tenants/{id}/users` (`scope: "iam:admin iam:users:read iam:users:write"`). Omitting `"sovereign-iam-api"` causes `400 invalid_target`.
> - **`allowed_scopes`**: declares both Salus control-plane scopes (`iam:authz:check`, `iam:admin`, `iam:users:read`, `iam:users:write`) and Wally West RBAC scopes (`wally:*`) so S2S tokens can be minted with least-privilege subsets.

Finally, create the three users (`admin`, `devops`, `approver`) in the `wally` tenant specifying `role` (`"admin"` | `"operator"` | `"viewer"`) + `permissions` (passwords must be at least 12 characters) and shred the temporary root cookie jar:

```bash
ADMIN_USER_PASS="$(openssl rand -base64 18)"
DEVOPS_USER_PASS="$(openssl rand -base64 18)"
APPROVER_USER_PASS="$(openssl rand -base64 18)"

curl -fsS -b /tmp/salus-root.cookies -X POST "${SALUS_URL}/api/v1/tenants/${TENANT_ID}/users" \
  -H "Content-Type: application/json" \
  -d "{
    \"email\": \"admin@wally.example.internal\",
    \"display_name\": \"Platform Admin\",
    \"password\": \"${ADMIN_USER_PASS}\",
    \"role\": \"admin\",
    \"permissions\": [\"iam:admin\", \"wally:admin\"]
  }" | jq '{principal_id, email, role, permissions}'

curl -fsS -b /tmp/salus-root.cookies -X POST "${SALUS_URL}/api/v1/tenants/${TENANT_ID}/users" \
  -H "Content-Type: application/json" \
  -d "{
    \"email\": \"devops@wally.example.internal\",
    \"display_name\": \"DevOps Author\",
    \"password\": \"${DEVOPS_USER_PASS}\",
    \"role\": \"operator\",
    \"permissions\": [\"wally:pipelines:read\", \"wally:pipelines:write\", \"wally:runs:trigger\"]
  }" | jq '{principal_id, email, role, permissions}'

curl -fsS -b /tmp/salus-root.cookies -X POST "${SALUS_URL}/api/v1/tenants/${TENANT_ID}/users" \
  -H "Content-Type: application/json" \
  -d "{
    \"email\": \"approver@wally.example.internal\",
    \"display_name\": \"Release Approver\",
    \"password\": \"${APPROVER_USER_PASS}\",
    \"role\": \"operator\",
    \"permissions\": [\"wally:pipelines:read\", \"wally:runs:approve\"]
  }" | jq '{principal_id, email, role, permissions}'

rm -f /tmp/salus-root.cookies
```

## Step 2: Choose the Right `issuer_url` for Your Network Topology and Couple Wally West

The most common Docker pitfall is configuring `http://127.0.0.1:8460/t/wally` inside a containerized Wally West instance: inside the container network namespace, `127.0.0.1` points to the Wally West container itself rather than the host or the Salus container. Pick the `issuer_url` matching how Wally West runs:

| Wally West Runtime Topology | Exact `issuer_url` in Wally West | Required Configuration (Network + Salus `IAM_ISSUER_BASE_URL`) |
| :--- | :--- | :--- |
| **Wally on the host** (`systemd`, Mix release, or `iex -S mix`) | `http://127.0.0.1:8460/t/wally` | Salus published on host loopback `:8460` with `IAM_ISSUER_BASE_URL=http://127.0.0.1:8460` (default from `quickstart init`). |
| **Wally and Salus both in Docker on the same machine** *(recommended)* | `http://iam-server:8460/t/wally` *(or `http://host.docker.internal:8460/t/wally`)* | Attach Wally to the Salus bridge (`docker network connect <salus_network> wally-west-standalone`) **and** set `IAM_ISSUER_BASE_URL=http://iam-server:8460` in Salus's `.env` (`docker compose -f docker-compose.quickstart.yml up -d`) so minted token `iss` claims match `issuer_url`. |
| **Separate VMs, LXC nodes, or Kubernetes clusters** | `https://salus.example.internal/t/wally` | Set `IAM_ISSUER_BASE_URL=https://salus.example.internal` on Salus + standard TLS `443` routing with DNS + CA trust (`:verify_peer`; set `WALLY_SALUS_CACERTFILE` if signed by a private CA). |

Wally West supports two ways to activate the coupling. Resolution follows deterministic precedence **`ui > env > none`**: a record saved in the `AES-256-GCM` vault (`source: "ui"`) overrides `WALLY_SALUS_*` environment variables (`source: "env"`), while `WALLY_ADMIN_TOKEN` always remains active as a permanent local *break-glass* credential.

### Mode A: Live Runtime Coupling Without Restart (`AES-256-GCM` Vault via API or `#/integracoes`)

1. Run a **pre-flight probe** without mutating active traffic (`POST /api/v1/integrations/iam/test`):

```bash
WALLY_URL="http://127.0.0.1:8390"
ISSUER_URL="http://127.0.0.1:8460/t/wally" # use http://iam-server:8460/t/wally when both run in Docker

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

2. Once `overall_status` returns `"healthy"`, persist and enforce the configuration in `wally-integrations.dets` (`0600`, encrypted under `HKDF-SHA256(WALLY_MASTER_KEY)` with contextual AAD `"iam:client_secret:v1|salus|<issuer_url>"`):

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

Before activating `required: true`, Wally West automatically verifies OIDC Discovery and JWKS reachability; if the upstream is unreachable, the write aborts fail-closed with `422 IAM_PROBE_FAILED_BEFORE_ENFORCE` so you never lock out the node.

3. **Equivalent Web Console workflow**:
   - Open **`#/integracoes`** and click the **`Identity (IAM)`** tile (or open **`#/auth`** → **`Provider`** tab) to expand **Pluggable identity provider (IAM)**.
   - Select the **`Salus IAM (PQC)`** adapter card.
   - Fill in **Salus IAM issuer / base URL** (`ISSUER_URL`), **Expected audience** (`wally-west-api`), **S2S Client ID**, and **S2S Client Secret**, and check **Require authentication to operate this node**.
   - Click **`Test handshake`** to verify all 6 probes live, then click **`Save provider`** to encrypt in the vault without restarting the BEAM VM.

### Mode B: Declarative Environment Configuration (`.env` / Docker Compose / Kubernetes)

For GitOps or immutable container deployments, declare the `WALLY_SALUS_*` block in `.env` (or in `k8s/01-secrets.example.yaml` for `wally-controller-secrets`) alongside `WALLY_MASTER_KEY` and `WALLY_ADMIN_TOKEN`:

```dotenv
# Mandatory vault seed and permanent local break-glass admin credential
WALLY_MASTER_KEY=<64-hex-from-openssl-rand-hex-32>
WALLY_ADMIN_TOKEN=<64-hex-from-openssl-rand-hex-32>

# Declarative Salus IAM Auth coupling (source: "env")
WALLY_SALUS_ISSUER_URL=http://iam-server:8460/t/wally
WALLY_SALUS_AUDIENCE=wally-west-api
WALLY_SALUS_CONTROL_PLANE_AUDIENCE=sovereign-iam-api
WALLY_SALUS_CLIENT_ID=<client_id_from_step_1>
WALLY_SALUS_CLIENT_SECRET=<client_secret_from_step_1>
WALLY_SALUS_REQUIRED=true

# Optional custom PEM Root CA bundle for strict HTTPS :verify_peer validation
# WALLY_SALUS_CACERTFILE=/etc/ssl/certs/internal-root-ca.pem
```

Apply the environment with `docker compose up -d`. Remember: if an operator previously saved an override in `#/integracoes` (`source: "ui"`), including `{"provider": "none"}`, that vault entry takes precedence over `.env` until cleared with `DELETE /api/v1/integrations/iam`.

## Step 3: Verify All 6 Connectivity Probes (`GET /api/v1/auth/connectivity` and `#/auth`)

Query the live diagnostic matrix from the terminal (or open **`#/auth`** → **`Connectivity`** in the Web Console):

```bash
curl -fsS http://127.0.0.1:8390/api/v1/auth/connectivity | jq .
```

Confirm `"overall_status": "healthy"` and `"ok": true` across all 6 probes:

| # | Probe Key | Upstream Target Checked | What `"ok": true` Guarantees |
| :---: | :--- | :--- | :--- |
| 1 | `liveness` | `GET {base_url}/health` | Salus runtime is up and post-quantum Known Answer Tests passed (`pqc_kat_verified=true`). |
| 2 | `readiness` | `GET {base_url}/ready` | PostgreSQL 16 pool and Salus key vault are healthy (`postgres_ok=true, vault_ok=true`). |
| 3 | `oidc_discovery` | `GET {issuer}/.well-known/openid-configuration` | Tenant slug exists (`wally`) and OIDC issuer metadata matches `issuer_url`. |
| 4 | `jwks_eddsa` | `GET {issuer}/.well-known/jwks.json` | At least 1 active `Ed25519` (`OKP`) signing key is published for local `< 0.1 ms` verification. |
| 5 | `jwks_pqc` | `GET {issuer}/.well-known/pqc-jwks.json` | Active post-quantum public keys (`Ed25519+ML-DSA-65` / `ML-DSA-65`) are published for the tenant. |
| 6 | `s2s_handshake` | `POST {issuer}/oauth2/token` | `client_id` + `client_secret` successfully minted a PQC service token (`scope: "iam:authz:check"`, `audience: "sovereign-iam-api"`). |

## Step 4: Fail-Closed RBAC Matrix, Human Login, and Live Segregation of Duties (`SoD`) Test

`WallyWest.Router` enforces **fail-closed RBAC** on every protected route. Any Bearer JWT or PQC token carrying empty roles (`roles == []`) is rejected with `403 FORBIDDEN`, and standalone `wally:api` never grants write, vault, or trigger privileges.

### Complete Salus Role to `WallyWest.Router` Capability Matrix

| Router Capability | Protected Operations | Roles Accepted on Human Phantom Session (`salus_session`) | Roles Accepted on Bearer JWT / PQC (`salus_bearer`) |
| :--- | :--- | :--- | :--- |
| `:iam_admin` | `/api/v1/auth/users*`, `/api/v1/integrations/iam*`, `/api/v1/plugin-packages*`, `/api/v1/system/*`, default-S2S `/api/v1/auth/token` | `iam:admin` **or** `wally:admin` | **`iam:admin` required** (`wally:admin` alone does not grant `:iam_admin` over Bearer) |
| `:vault_manage` | `/api/v1/integrations*`, `/api/v1/secrets*`, `/api/v1/notifications*`, `/api/v1/runners*`, `/api/v1/mcp/config`, `/api/v1/system/*` | `iam:admin`, `wally:admin`, or `wally:vault:manage` | `iam:admin`, `wally:admin`, or `wally:vault:manage` |
| `:pipelines_write` | Create/edit/delete pipelines, GitOps `/bind` and `/sync`, `/api/v1/templates*`, `/api/v1/plugins*`, `/api/v1/marketplace/:slug/instantiate` | `iam:admin`, `wally:admin`, or `wally:pipelines:write` | `iam:admin`, `wally:admin`, or `wally:pipelines:write` |
| `:runs_operate` | Trigger runs, cancel runs/jobs, retry failed jobs, approve/reject gates *(subject to per-gate `approval.roles` + `forbid_trigger_author`)* | `iam:admin`, `wally:admin`, `wally:operator`, `wally:runs:trigger`, `wally:runs:approve`, or `wally:pipelines:write` | `iam:admin`, `wally:admin`, `wally:operator`, `wally:runs:trigger`, `wally:runs:approve`, or `wally:pipelines:write` |
| `:token_api` | `POST /api/v1/auth/token/introspect` and `/api/v1/auth/token/revoke` | `iam:admin` or `wally:admin` | `iam:admin`, **or** `wally:api` *(when not combined with `wally:viewer` / `wally:operator`)* |
| `:read` | View visible pipelines (filtered by `acl.read`), runs, logs, artifacts, queue, OpenAPI 3.1, `#/docs` | Any `wally:*` or `iam:*` role | Any `wally:*` or `iam:*` role (`roles == []` fails closed with `403 FORBIDDEN`) |

> [!TIP]
> Notice two intentional defense-in-depth distinctions in `WallyWest.Router`:
> 1. **`:iam_admin` on Bearer tokens** requires `"iam:admin"` explicitly, whereas interactive browser sessions (`salus_session`) accept either `"wally:admin"` or `"iam:admin"`.
> 2. **Standalone `"wally:api"`** on a Bearer token grants **only `:read` and `:token_api`**. Always pair `"wally:api"` with explicit workload scopes (such as `"wally:runs:trigger"` or `"wally:pipelines:write"`) when issuing automation tokens.

### End-to-End Phantom Login + Segregation of Duties (`author != approver`) Walkthrough

Run the commands below using the `devops@wally.example.internal` and `approver@wally.example.internal` passwords from Step 1 to verify Phantom Cookie sessions and prove that the trigger author cannot self-approve a production gate:

```bash
WALLY_URL="http://127.0.0.1:8390"

# 1. Sign in as devops@wally.example.internal via BFF Phantom Cookie (wally_salus_sid)
#    (If TOTP MFA is enabled on the user, include "totp_code": "123456")
curl -fsS -c /tmp/devops.cookies -X POST "${WALLY_URL}/api/v1/auth/login" \
  -H "Content-Type: application/json" \
  -d "{
    \"email\": \"devops@wally.example.internal\",
    \"password\": \"${DEVOPS_USER_PASS}\"
  }" | jq '{authenticated, auth_method, email: .principal.email, roles: .principal.direct_roles}'

# 2. Create a pipeline with a manual approval gate enforcing forbid_trigger_author: true
SOD_PIPE_ID="$(curl -fsS -b /tmp/devops.cookies -X POST "${WALLY_URL}/api/v1/pipelines" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "prod-release-sod-demo",
    "steps": [
      {
        "key": "package",
        "name": "Build Release Artifact",
        "timeout_seconds": 60,
        "commands": ["echo release-v1 > artifact.txt"]
      },
      {
        "key": "approve-prod",
        "name": "Production SoD Gate",
        "needs": ["package"],
        "approval": {
          "roles": ["wally:runs:approve"],
          "forbid_trigger_author": true,
          "timeout_minutes": 60
        }
      },
      {
        "key": "deploy",
        "name": "Deploy to Production",
        "needs": ["approve-prod"],
        "timeout_seconds": 60,
        "commands": ["echo deployed-after-sod-approval"]
      }
    ]
  }' | jq -r '.id')"

# 3. Trigger the run as devops@wally.example.internal and capture the waiting_approval gate job
RUN_ID="$(curl -fsS -b /tmp/devops.cookies \
  -X POST "${WALLY_URL}/api/v1/pipelines/${SOD_PIPE_ID}/triggers" \
  -H "Content-Type: application/json" \
  -d '{"kind": "manual"}' | jq -r '.id')"

sleep 2
GATE_JOB_ID="$(curl -fsS -b /tmp/devops.cookies "${WALLY_URL}/api/v1/runs/${RUN_ID}" \
  | jq -r '.steps[] | select(.key == "approve-prod") | .job_id')"
echo "GATE_JOB_ID=${GATE_JOB_ID}"

# 4. Attempt self-approval as devops -> MUST return HTTP 403 FORBIDDEN
HTTP_SELF="$(curl -s -o /tmp/self-approve.json -w '%{http_code}' \
  -b /tmp/devops.cookies -X POST "${WALLY_URL}/api/v1/jobs/${GATE_JOB_ID}/approve" \
  -H "Content-Type: application/json" \
  -d '{"note": "Attempting self-approval"}')"
printf 'Self-approval HTTP=%s body=%s\n' "${HTTP_SELF}" "$(cat /tmp/self-approve.json)"

# 5. Sign in as approver@wally.example.internal and approve the gate -> HTTP 200 OK
curl -fsS -c /tmp/approver.cookies -X POST "${WALLY_URL}/api/v1/auth/login" \
  -H "Content-Type: application/json" \
  -d "{
    \"email\": \"approver@wally.example.internal\",
    \"password\": \"${APPROVER_USER_PASS}\"
  }" | jq '{authenticated, email: .principal.email, roles: .principal.direct_roles}'

curl -fsS -b /tmp/approver.cookies -X POST "${WALLY_URL}/api/v1/jobs/${GATE_JOB_ID}/approve" \
  -H "Content-Type: application/json" \
  -d '{"note": "Change ticket CHG-2048 verified by independent approver"}' \
  | jq '{id, step_key, status}'

sleep 2
curl -fsS -b /tmp/approver.cookies "${WALLY_URL}/api/v1/runs/${RUN_ID}" | jq '{id, status}'
rm -f /tmp/devops.cookies /tmp/approver.cookies /tmp/self-approve.json
```

## Step 5: Issue and Use All 4 Post-Quantum S2S Token Formats (`CLI`, `CI/CD`, `MCP`, and `Plugin SDK OBO`)

`POST /api/v1/auth/token` issues service tokens either using explicit `client_id` + `client_secret` in the JSON body or, when called by an authenticated `:iam_admin` session or `WALLY_ADMIN_TOKEN`, reusing the node's stored S2S credentials automatically (pinned to `audience: "wally-west-api"`).

### Supported Cryptographic S2S Token Suites (`requested_token_type`)

| Suite / Format | `requested_token_type` Value | Structure & `token_format` | Verification Path in Wally West |
| :--- | :--- | :--- | :--- |
| **1. Hybrid Post-Quantum 4-Part** *(default)* | Omitted, or `"urn:sovereign:params:oauth:token-type:pqc-hybrid-jwt"` | 4-part `<hdr>.<pay>.<ed25519>.<mldsa65>` (`"hybrid_pqc_mldsa65"`) | Fail-closed S2S introspection via `/oauth2/introspect` + `iss`/`aud`/`exp`/`nbf` check. |
| **2. RFC 10073 Non-Separable Composite** | `"MLDSA65-Ed25519-SHA512"` *(or `"urn:sovereign:params:oauth:token-type:pqc-composite-jws"`)* | 3-part JWS with composite signature (`"pqc_rfc10073_composite"`) | Fail-closed S2S introspection via `/oauth2/introspect` + signed claim hydration. |
| **3. Pure NIST FIPS 204 ML-DSA-65** | `"ML-DSA-65"` *(or `"urn:sovereign:params:oauth:token-type:mldsa65-jws"`)* | 3-part `AKP` post-quantum JWS (`"pqc_mldsa65_akp"`) | Fail-closed S2S introspection via `/oauth2/introspect` + signed claim hydration. |
| **4. Compact Classical EdDSA** | `"EdDSA"` *(requires `app_kind: "confidential_web"` or DPoP binding)* | 3-part `Ed25519` JWT (`"eddsa_jwt"`) | **100% offline in ETS** (`< 0.1 ms` via `:crypto.verify` against cached JWKS). |

### Minting Each of the 4 Formats via `POST /api/v1/auth/token`

```bash
WALLY_URL="http://127.0.0.1:8390"

# 1. Default 4-part Hybrid Post-Quantum token (Ed25519 + ML-DSA-65)
TOKEN_HYBRID="$(curl -fsS -X POST "${WALLY_URL}/api/v1/auth/token" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "grant_type": "client_credentials",
    "scope": "wally:api wally:pipelines:read wally:runs:trigger",
    "requested_token_type": "urn:sovereign:params:oauth:token-type:pqc-hybrid-jwt"
  }' | tee /tmp/tok1.json | jq -r '.access_token')"
jq '{token_format, suite_id, expires_in, scope}' /tmp/tok1.json

# 2. RFC 10073 Composite 3-part JWS (MLDSA65-Ed25519-SHA512)
TOKEN_RFC10073="$(curl -fsS -X POST "${WALLY_URL}/api/v1/auth/token" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "grant_type": "client_credentials",
    "scope": "wally:api wally:pipelines:read wally:runs:trigger",
    "requested_token_type": "MLDSA65-Ed25519-SHA512"
  }' | jq -r '.access_token')"

# 3. Pure NIST FIPS 204 ML-DSA-65 3-part JWS (AKP)
TOKEN_MLDSA="$(curl -fsS -X POST "${WALLY_URL}/api/v1/auth/token" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "grant_type": "client_credentials",
    "scope": "wally:api wally:pipelines:read",
    "requested_token_type": "ML-DSA-65"
  }' | jq -r '.access_token')"

# 4. Compact EdDSA 3-part JWT (sub-0.1 ms offline ETS verification)
#    s2s_pqc_service clients block classical EdDSA downgrade without DPoP; pass the confidential_web
#    client (SALUS_OIDC_CLIENT_ID from wally-oidc.env in Option 1A, or CLIENT_ID from Option 1B):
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

### Consuming the Issued PQC Token Across `wally` CLI, MCP, Layer 2 Plugins, and Lifecycle Routes

```bash
# A) Official wally CLI (WALLY_TOKEN overrides WALLY_ADMIN_TOKEN from .env)
WALLY_TOKEN="${TOKEN_HYBRID}" ./bin/wally status

# B) Governed 14-Tool MCP Server (Claude Code, Cursor, VS Code, Antigravity)
claude mcp add --transport http wally-west http://127.0.0.1:8390/api/v1/mcp \
  --header "Authorization: Bearer ${TOKEN_HYBRID}"

curl -fsS -X POST http://127.0.0.1:8390/api/v1/mcp \
  -H "Authorization: Bearer ${TOKEN_HYBRID}" \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}' \
  | jq '{tools_count: (.result.tools | length)}'

# C) Layer 2 Plugin SDK Gateway + On-Behalf-Of (X-Wally-On-Behalf-Of):
#    1. Caller invokes /api/v1/x/<plugin-id>/* authenticating with the Salus PQC Bearer token
#       (or wally_salus_sid cookie). PluginGateway strips the raw Salus credential and injects
#       X-Wally-Plugin-Token (a 60 s Ed25519 STS JWT scoped to granted ∩ caller Salus roles).
#    2. Inside your Layer 2 plugin backend, forward that received X-Wally-Plugin-Token as
#       X-Wally-On-Behalf-Of alongside the plugin's wally_plg_* API key to preserve Salus ACL & SoD:
#    curl -fsS http://127.0.0.1:8390/api/v1/runs \
#      -H "Authorization: Bearer ${WALLY_PLUGIN_API_KEY}" \
#      -H "X-Wally-On-Behalf-Of: ${INCOMING_X_WALLY_PLUGIN_TOKEN}"

# D) Introspect active claims and immediately revoke the token when finished
curl -fsS -X POST http://127.0.0.1:8390/api/v1/auth/token/introspect \
  -H "Authorization: Bearer ${TOKEN_HYBRID}" \
  -H "Content-Type: application/json" \
  -d "{\"token\": \"${TOKEN_HYBRID}\"}" | jq '{active, sub, aud, scope}'

curl -fsS -X POST http://127.0.0.1:8390/api/v1/auth/token/revoke \
  -H "Authorization: Bearer ${TOKEN_HYBRID}" \
  -H "Content-Type: application/json" \
  -d "{\"token\": \"${TOKEN_HYBRID}\"}" | jq .
```

## Step 6: Production HTTPS (`:verify_peer` + `WALLY_SALUS_CACERTFILE`), L4 vs. L7 Post-Quantum TLS, and Troubleshooting

### Strict Outbound HTTPS Peer Verification (`WALLY_SALUS_CACERTFILE`)

Whenever `issuer_url` uses `https://`, `WallyWest.Auth.Salus` enforces strict OTP `:ssl` peer verification (`verify: :verify_peer`, `depth: 4`, SNI, and RFC 6125 wildcard SAN matching via `:public_key.pkix_verify_hostname_match_fun(:https)`).

- **Public CA (Let's Encrypt, DigiCert, ZeroSSL)**: works out of the box against the OS trust store (`:public_key.cacerts_get()`).
- **Private / Enterprise Root CA**: mount the PEM bundle read-only into the Wally West container and set `WALLY_SALUS_CACERTFILE=/etc/ssl/certs/internal-root-ca.pem`. Untrusted or self-signed certificates without a matching CA fail closed on pre-flight and token calls.

### Critical `IAM_ENV=production` Topology Choice: L4 TLS Passthrough vs. L7 Reverse Proxy

In `IAM_ENV=production`, Salus IAM Auth evaluates transport post-quantum signals in its adaptive risk engine (`defense.risk_policies`):

1. **Layer 4 TCP Passthrough (`nginx stream` + `ssl_preread` forwarding raw TLS to `:8460`)**: preserves the end-to-end hybrid post-quantum TLS 1.3 handshake (`X25519MLKEM768`) directly into Salus. `tls_pqc_negotiated` arrives as `true`, so `require_pqc_tls_signal = true` succeeds natively with zero extra configuration.
2. **Layer 7 TLS Termination (Nginx `http`, Traefik, Caddy, or AWS ALB terminating TLS and forwarding plain HTTP to `:8460`)**: because the internal hop between the L7 proxy and `:8460` is plain HTTP (or classical TLS), Salus sees `tls_pqc_negotiated = false`. Under Salus's default `sovereign_default` policy in `IAM_ENV=production`, missing the PQC TLS signal adds `+35` risk points and escalates login above Tier 0, causing `POST /api/v1/auth/login` on Wally West's BFF to return **`403 BOT_ATTESTATION_REQUIRED`**.

If you deploy Salus behind a **Layer 7 TLS-terminating reverse proxy**, execute this idempotent SQL statement once on Salus's PostgreSQL 16 database (replacing `<TENANT_UUID>` with the `wally` `tenant_id` from Step 1) to allow Tier 0 HMAC BFF logins behind the L7 proxy:

```sql
INSERT INTO defense.risk_policies (tenant_id, defense_mode, require_pqc_tls_signal)
VALUES ('<TENANT_UUID>', 'sovereign_lan_offline', FALSE)
ON CONFLICT (tenant_id) DO UPDATE
SET defense_mode = EXCLUDED.defense_mode,
    require_pqc_tls_signal = FALSE;
```

### Troubleshooting Reference and Instant Break-Glass Decoupling

| HTTP / Error Code | Root Cause | Exact Fix |
| :--- | :--- | :--- |
| `422 IAM_PROBE_FAILED_BEFORE_ENFORCE` | `PUT /api/v1/integrations/iam` with `required: true` could not reach `/.well-known/openid-configuration` or `/.well-known/jwks.json`, or TLS `:verify_peer` rejected the certificate. | Check container DNS (`http://iam-server:8460/t/wally` instead of `127.0.0.1` inside Docker), verify the `/t/<slug>` suffix, and mount `WALLY_SALUS_CACERTFILE` if using a private CA. |
| `422 TOKEN_REQUIRED_ON_URL_CHANGE` | Changed `issuer_url` or `provider` while an encrypted `client_secret` was already stored in the vault (`rekey_guard` anti-exfiltration protection). | Resend `client_secret` in the same `PUT /api/v1/integrations/iam` payload (or pass `"clear_client_secret": true`). |
| `400 invalid_target` *(on Probe #6 or `/introspect`)* | The Salus Client App's `allowed_audiences` is missing `"sovereign-iam-api"` or `"wally-west-api"`. | Update the Client App in Salus to include both `"allowed_audiences": ["wally-west-api", "sovereign-iam-api"]`. |
| `401 unauthorized_client` *(on Probe #6 or `/token`)* | `client_id` / `client_secret` mismatch, or `"client_credentials"` omitted from `allowed_grant_types`, or `require_dpop: true`. | Ensure `require_dpop: false` and include `"client_credentials"` in `allowed_grant_types`. |
| `401 UNAUTHORIZED` *(when presenting a freshly minted S2S Bearer token to Wally)* | Token `iss` claim mismatch between Salus `IAM_ISSUER_BASE_URL` (e.g., `http://127.0.0.1:8460`) and containerized Wally `issuer_url` (`http://iam-server:8460/t/wally`), or token revoked/expired. | Align `IAM_ISSUER_BASE_URL` in Salus's `.env` with the exact origin configured in Wally's `issuer_url` (without `/t/<slug>`), recreate `iam-server`, and mint a fresh token. |
| `403 BOT_ATTESTATION_REQUIRED` *(on `/api/v1/auth/login`)* | Salus runs with `IAM_ENV=production` behind an L7 TLS-terminating proxy where `tls_pqc_negotiated` is `false` while `require_pqc_tls_signal` is `true`. | Switch the proxy to L4 `stream` TLS passthrough to `:8460`, **or** set `require_pqc_tls_signal = FALSE` in `defense.risk_policies` for the `wally` tenant as shown above. |
| `403 FORBIDDEN` *(valid Bearer token rejected on routes)* | Token has `roles == []` (fail-closed), or carries only `"wally:api"` on a write/trigger/vault route, or lacks `"iam:admin"` on `:iam_admin` routes. | Mint the token with explicit workload scopes (`wally:pipelines:write`, `wally:runs:trigger`, `wally:vault:manage`, or `iam:admin`). |

#### Zero-Downtime Break-Glass & Instant Decoupling

If your Salus IAM server suffers an outage or maintenance window, `WALLY_ADMIN_TOKEN` continues to authenticate administrative requests locally with zero external network calls. To unplug Salus immediately at runtime (even if `WALLY_SALUS_*` variables are set in `.env`) and revert the node to `Local Token / LAN` mode without restarting the container:

```bash
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/iam \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"provider": "none"}' | jq '{provider, source, configured}'
```
