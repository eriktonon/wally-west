---
title: "Local AES-256-GCM Vault and Notifications Overview"
slug: "visao-geral-cofre-aes-256-gcm"
sidebar_position: 1
category: "integracoes-e-cofre"
order: 1
version: "0.9.0"
---

# Local AES-256-GCM Vault and Notifications Overview

The `WallyWest.Integrations` module implements an embedded cryptographic vault that stores the active identity provider (`Pluggable IAM`), Git checkout tokens, webhook signing secrets, step secret variables and outbound notification destinations without depending on external vaults. Its records live in a `:private` `ETS` table inaccessible to other BEAM processes and persist in a dedicated DETS file (`wally-integrations.dets`, mode `0600`), separate from the job queue so they survive operational history pruning.

![Integrations station and AES-256-GCM vault](/docs/img/en-integracoes-dock-cofre.png "SCM connector dock and Step Secrets protected by AES-256-GCM")

## AEAD Cryptography, HKDF-SHA256 Derivation and AAD Binding

Every credential written from the console (**Integrations**, `#/integracoes`) or through the `/api/v1/integrations*`, `/api/v1/secrets` and `/api/v1/notifications` routes is encrypted individually with native `:crypto` `AES-256-GCM` (Erlang/OTP 27 OpenSSL EVP):

1. The operator-supplied `WALLY_MASTER_KEY` seed (accepted as `64` hexadecimal characters, Base64/Base64URL of `32` bytes or an arbitrary passphrase) goes through `HKDF-SHA256` (RFC 5869) with `salt` `"wally-west:integrations:hkdf:v1"` and `info` `"wally-west:aes-256-gcm:aead:v1"` to derive a uniform `256`-bit symmetric key.
2. Each write generates a fresh random `12`-byte initialization vector (`IV`) via `:crypto.strong_rand_bytes(12)` and produces a `16`-byte GCM authentication tag.
3. The envelope includes strict Additional Authenticated Data (`AAD`) that binds the ciphertext to its purpose and identity (including scope): `"iam:client_secret:v1|<provider>"`, `"scm:token:<provider>"`, `"scm:webhook:<provider>"`, `"secret:step:<NAME>"` (with `pipelines`/`branches` when defined) or outbound notification channels. Copying an encrypted envelope from one resource to another in the DETS file causes immediate GCM authentication failure on read.

```mermaid
flowchart LR
    Master["WALLY_MASTER_KEY (>= 16 bytes)"] --> Hkdf["HKDF-SHA256 (256-bit key)"]
    Secret["IAM, SCM token, secret or outbound channel"] --> Aead["AES-256-GCM (IV 12B + Tag 16B)"]
    Hkdf --> Aead
    Aad["Contextual AAD (iam / scm / secret / notify)"] --> Aead
    Aead --> Dets["wally-integrations.dets (mode 0600)"]
    Aead --> Meta["Write-Only API (sha256_prefix 8 hex only)"]
```

## Write-Only Guarantee and `sha256_prefix` Fingerprint

The vault operates under a **Write-Only** contract on the HTTP surface: after an IAM `client_secret`, SCM token, destination webhook or secret is saved, no API route and no console screen returns the sensitive value in plaintext.

So the operator can audit which credential is active without revealing it, `GET /api/v1/integrations/iam`, `GET /api/v1/integrations`, `GET /api/v1/secrets` and `GET /api/v1/notifications` expose only operational metadata: boolean `configured`, active origin (`"ui"`, `"env"` or `"none"`), `updated_at` and the `sha256_prefix` containing the first `8` hexadecimal characters of the SHA-256 hash of the real value. Compare that prefix with `printf '%s' "$MY_TOKEN" | sha256sum | cut -c1-8` to confirm that the production secret matches the expected version.

## Pluggable IAM in the Vault (`WallyWest.Auth.Provider`)

On the **Integrations** (`#/integracoes`) station or the `/api/v1/integrations/iam` routes, you can plug or replace the instance identity provider without restarting the container. The `WallyWest.Auth.Provider` facade dispatches authentication to three native adapters:

| Provider (`provider`) | Adapter and Display | Supported Capabilities and Algorithms |
| :--- | :--- | :--- |
| `salus` | `Salus IAM PQC` (`Providers.Salus`) | Human login with Phantom Cookie (`wally_salus_sid`), JWKS `EdDSA` (`Ed25519`), hybrid post-quantum S2S introspection (`Ed25519+ML-DSA-65`), token issuance/revocation and `/api/v1/auth/users` management. |
| `oidc` | `OIDC / JWKS` (`Providers.GenericOidc`) | Local validation of Bearer JWTs `EdDSA` (`Ed25519`) and `RS256` (`RSA SHA-256`) against Keycloak, Entra ID, Okta, Auth0 or Dex, with `/.well-known/openid-configuration` discovery, `300 s` ETS cache, `30 s` skew and role extraction via `roles_claim` (or `direct_roles`, `roles`, `groups` and `realm_access.roles`). |
| `none` | `Local Token / LAN` (`Providers.LocalBearer`) | Explicitly unplugs external providers from the interface (overriding leftover `WALLY_SALUS_*` environment variables) and operates via `WALLY_ADMIN_TOKEN` or the local network. |

Resolution follows a deterministic order: the record saved in the vault (`source: "ui"`) wins over any environment variable; after `DELETE /api/v1/integrations/iam`, the engine returns to `WALLY_SALUS_ISSUER_URL` (`source: "env"`), if present, or to `LocalBearer` (`source: "none"`). In every scenario, `WALLY_ADMIN_TOKEN` remains valid as a local *break-glass* credential if the Salus or OIDC server goes down.

> [!TIP]
> Need to deploy and couple **Post-Quantum Salus IAM Auth** from scratch (tenant and S2S app provisioning, 6-probe `healthy` check, fail-closed RBAC/SoD, all 4 `ML-DSA-65` S2S token formats, and L4 vs. L7 TLS)? Follow the dedicated step-by-step runbook [Coupling Post-Quantum Salus IAM Auth Step by Step](#/docs/acoplamento-salus-iam-pqc).

![Pluggable Identity Provider panel and switchable Web Console](/docs/img/en-iam-plugavel-sem-salus-e-headless.png "The #/integracoes station showing Pluggable IAM selection (Local Token / LAN, Salus IAM PQC, OIDC / JWKS) and runtime control of the Web Console")

### Operating Fully `Without Salus` (`Local Token / LAN`)

To run the instance **Without Salus**, you have two equivalent paths: leave `WALLY_SALUS_ISSUER_URL` empty in `.env` (native `source: "none"` mode) or explicitly write `{"provider": "none"}` to the vault via the **Integrations** (`#/integracoes`) station or `PUT /api/v1/integrations/iam` (which immediately neutralizes any leftover `WALLY_SALUS_*` inherited from the container without requiring a restart).

Under `provider: "none"`, if `WALLY_ADMIN_TOKEN` is empty the console accepts direct access on the local private network (loopback/RFC1918, rejecting any request carrying public or malformed `X-Forwarded-For` or `X-Real-IP` hops with `401 UNAUTHORIZED`); if `WALLY_ADMIN_TOKEN` is configured, the entry screen automatically adapts to the polymorphic Local Bearer Token Login Gate, with no Salus form and no `503 SALUS_NOT_CONFIGURED` error:

![Local Bearer Token Login Gate Without Salus](/docs/img/en-login-gate-bearer-sem-salus.png "Polymorphic Login Gate requesting only the WALLY_ADMIN_TOKEN Bearer in Without Salus mode")

Before enabling `required: true` on `PUT /api/v1/integrations/iam`, the vault runs **pre-flight** probes against the candidate issuer. If the Discovery endpoint or JWKS is unreachable or has no valid keys, the write is aborted with `422 IAM_PROBE_FAILED_BEFORE_ENFORCE`, leaving the previous configuration intact. Likewise, changing `issuer_url` or `provider` when an encrypted `client_secret` already exists triggers `rekey_guard` (`422 TOKEN_REQUIRED_ON_URL_CHANGE`), requiring a new `client_secret` or `clear_client_secret: true`:

```bash
## 1. Test pre-flight connectivity of an OIDC / JWKS provider without writing to the vault
curl -fsS -X POST http://127.0.0.1:8390/api/v1/integrations/iam/test \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "provider": "oidc",
    "issuer_url": "https://idp.example.internal/realms/platform",
    "audience": "wally-west-api",
    "roles_claim": "realm_access.roles"
  }'

## 2. Plug Salus IAM PQC encrypting client_secret with AES-256-GCM and pre-flight validation
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/iam \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "provider": "salus",
    "enabled": true,
    "required": true,
    "display_name": "Salus IAM PQC",
    "issuer_url": "https://salus.example.internal/t/platform",
    "audience": "wally-west-api",
    "client_id": "wally-west-s2s",
    "client_secret": "encrypted-s2s-secret-in-dets"
  }'

## 3. Inspect write-only metadata and active capabilities (without exposing client_secret)
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/integrations/iam

## 4. Unplug any external IAM at runtime (Without Salus / Local Token mode)
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/iam \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"provider": "none"}'

## 5. Remove the vault override and restore environment fallback or Local Token / LAN
curl -fsS -X DELETE http://127.0.0.1:8390/api/v1/integrations/iam \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}"
```

## Encrypted Outbound Notifications (Discord, Slack and HMAC-SHA256 Webhook)

When a job reaches a monitored state (`job.failed`, `job.waiting_approval` or `job.succeeded`), Wally West can dispatch automatic alerts to an external destination encrypted in the vault and protected against SSRF (`SSRF_BLOCKED_HOST`). Delivery is asynchronous, does not block scheduler slots and counts results in the Prometheus metric `wally_notifications_sent_total{result="ok"|"error"}`:

| Outbound Channel | Delivery Format and Verification |
| :--- | :--- |
| Discord (`discord`) | Sends a **Rich Embed** with a semantic color per status (emerald on `succeeded`, red on `failed`, amber on `waiting_approval`), pipeline name, branch/revision and duration together with the step summary. |
| Slack (`slack`) | Sends a structured Incoming Webhook payload with run state, trigger identifier, Git revision and total elapsed time. |
| Generic Webhook (`webhook`) | Sends a canonical JSON envelope cryptographically signed in the `x-wally-signature-256: sha256=<hex>` header (`HMAC-SHA256` over the raw body using the channel's encrypted secret). |

Manage and test channels from the **Integrations** (`#/integracoes`) station or directly through the administrative `/api/v1/notifications` routes:

```bash
## 1. Configure an encrypted channel in the vault (kind: "webhook" | "discord" | "slack")
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/notifications \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "enabled": true,
    "kind": "webhook",
    "url": "https://adp.example.internal/api/hooks/wally",
    "secret": "outbound-hmac-secret-32-bytes",
    "events": ["job.failed", "job.waiting_approval", "job.succeeded"]
  }'

## 2. Inspect write-only metadata (without exposing webhook URLs or secrets)
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/notifications

## 3. Fire an immediate validation test on the configured channels
curl -fsS -X POST http://127.0.0.1:8390/api/v1/notifications/test \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{}'

## 4. Remove the outbound configuration from the vault
curl -fsS -X DELETE http://127.0.0.1:8390/api/v1/notifications \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}"
```

## Vault UI vs. Environment Precedence and Rekey Guard

Each SCM connector and each step secret can be supplied by environment variables (`WALLY_<PROVIDER>_*` / `WALLY_SECRET_<NAME>`) or written dynamically to the vault via UI/API:

| Situation | Winning Source and Behavior |
| :--- | :--- |
| Record saved in the vault (`source: "ui"`) | Takes precedence over the equivalent environment variable without requiring a container restart. |
| Record removed from the vault (`DELETE`) | The engine automatically falls back to the environment variable, if defined, or to the `"open"` state. |
| Change of SCM `base_url` or IAM `issuer_url`/`provider` that changes the destination | Activates `rekey_guard`: the API refuses the change with `422 TOKEN_REQUIRED_ON_URL_CHANGE` unless a new secret (or `clear_token: true` / `clear_client_secret: true`) is sent in the same request. |

> [!IMPORTANT]
> The `TOKEN_REQUIRED_ON_URL_CHANGE` guard blocks a classic exfiltration vector in which someone with partial session access changes `base_url` from `https://gitlab.example.internal` to an external server under their control in an attempt to make the engine send the existing token on a `git ls-remote`.

### Zero-Downtime `WALLY_MASTER_KEY` Rotation (`WALLY_MASTER_KEY_PREVIOUS` + `/rekey`)

To rotate the vault master key without losing write-only credentials, set the new key in `WALLY_MASTER_KEY`, move the retiring key to `WALLY_MASTER_KEY_PREVIOUS`, restart the controller, and invoke `POST /api/v1/system/vault/rekey` (see [Backup, restore, upgrade and rotation](#/docs/backup-restore-upgrade-e-rotacao)). The vault decrypts existing records via `WALLY_MASTER_KEY_PREVIOUS` fallback (failing closed with `422 REKEY_DECRYPT_FAILED` on any mismatch) and batch-rewrites `wally-integrations.dets` under the new key before you clear `WALLY_MASTER_KEY_PREVIOUS`.

## Anti-SSRF Policy and Private SCM Support

When validating SCM connector URLs and outbound notification destinations, the engine accepts internal corporate forges and receivers on RFC1918 private networks or internal DNS, but permanently blocks loopback destinations and cloud metadata services (`422 SSRF_BLOCKED_HOST`). The code does not read `WALLY_ALLOW_PRIVATE_SCM`; see the [roadmap](#/docs/roadmap-limites-e-features):

| Blocked Category (`SSRF_BLOCKED_HOST`) | Rejected Addresses and Patterns |
| :--- | :--- |
| Local IPv4 and IPv6 loopback | `localhost`, `*.localhost`, `127.0.0.0/8`, `0.0.0.0/8`, `::1`, `::` and `::ffff:127.x.x.x` mappings. |
| Cloud Instance Metadata (IMDS) | `169.254.0.0/16` (AWS, GCP, Azure), `100.100.100.200` (Alibaba), `fd00:ec2::254`, `fe80::/10`, `metadata.google.internal`, `metadata.goog`, `metadata` and `instance-data`. |
| IP obfuscation and syntax | IPv4 notations in octal (`0177.0.0.1`), hexadecimal (`0x7f000001`), single integer decimal, URLs with embedded `userinfo` (`user:pass@host`), query strings on SCM `base_url` or fragments. |
