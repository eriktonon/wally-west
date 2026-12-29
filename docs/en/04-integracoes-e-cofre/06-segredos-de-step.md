---
title: "Managing Step Secrets and Log Redaction"
slug: "segredos-de-step"
sidebar_position: 6
category: "integracoes-e-cofre"
order: 6
version: "0.9.0"
---

# Managing Step Secrets and Log Redaction

Besides SCM connector tokens (consumed only by the checkout engine and never visible to pipeline scripts), your steps may need their own application keys, private npm registry tokens or package-signing credentials. The **Step Secrets** section on the **Integrations** (`#/integracoes`) station stores those variables in the `AES-256-GCM` vault. The `env` type (the default, including older records without `type`) injects the value into the process. The `file` and `ssh_key` types materialize a `0600` file in the job's ephemeral directory and deliver only the path.

![Step Secrets management in the vault](/docs/img/en-integracao-segredos-step.png "Write-only registration of secret variables with sha256_prefix fingerprint and automatic redaction")

## Naming Rules and Blocked Reserved Prefixes

To prevent a secret from overwriting system binaries, loading malicious dynamic libraries (`LD_PRELOAD`) or tampering with internal variables of the BEAM engine itself, `WallyWest.Integrations.normalize_secret_name/1` applies strict validation before encrypting any entry:

1. The name must match exactly the regular expression `\A[A-Z][A-Z0-9_]{1,63}\z` (ASCII uppercase letters, digits and `_`, starting with a letter, between `2` and `64` characters). Names outside that format return `422 INVALID_SECRET_NAME`.
2. The value cannot be empty or composed only of spaces (`422 EMPTY_SECRET_VALUE`). PEM keys and `known_hosts` enter with the line break (`\n` or `\r\n`); the vault stores the JSON exactly as received, without flattening the text.
3. Critical operating-system and runtime names and prefixes are blocked with `422 RESERVED_SECRET_NAME`. The `SSH_` prefix is accepted only when `type` is `file` or `ssh_key`. With `type=env` (or type omitted), `SSH_DEPLOY` remains `RESERVED_SECRET_NAME`. A type outside `env|file|ssh_key` returns `422 INVALID_SECRET_TYPE`.

| Block Type | Forbidden Identifiers (`RESERVED_SECRET_NAME`) |
| :--- | :--- |
| Exact OS and network variables | `PATH`, `HOME`, `USER`, `SHELL`, `PWD`, `TMPDIR`, `IFS`, `ENV`, `BASH_ENV`, `DATABASE_URL`, `PGPASSWORD`, `HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`, `NO_PROXY`. |
| Loader, runtime and engine prefixes | `LD_`, `DYLD_`, `GIT_`, `WALLY_`, `MIX_`, `ERL_`, `ELIXIR_`, `AEGIS_`, `SSL_`, `CURL_`, `HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`, `NO_PROXY`. `SSH_` remains reserved for `type=env`. |

## Types `env`, `file` and `ssh_key`

`POST /api/v1/secrets` accepts `type`: `env` (default), `file` or `ssh_key`. An older secret without `type` remains `env` and continues to be injected as an environment variable.

For `file` and `ssh_key`, at the start of the step `WallyWest.SecretFiles` creates an exclusive ephemeral directory (`0700`) at `$TMPDIR/wally-secrets-<job_id>-<id>/`, opens each file with `:exclusive` and mode `0600` from creation (with no intermediate `0644` window), transfers ownership to the `wally-step` user via `/usr/local/bin/wally-step-helper grant-secrets <dir>` (or mounts at `/wally-secrets:ro` on OCI steps) and exports only the path in `WALLY_SECRET_FILE_<NAME>`. The content does **not** enter env, the log or argv. The directory is removed at step completion (including failure, timeout and cancellation via `wally-step-helper cleanup-secrets`) and swept at boot by `SecretFiles.sweep/0`.

`ssh_key` also writes `known_hosts` when the payload includes the `known_hosts` field, and exports `GIT_SSH_COMMAND` with `-i` pointing at the key, `IdentitiesOnly=yes` and `StrictHostKeyChecking=yes`. If `known_hosts` was present in the payload, the command includes `UserKnownHostsFile`. Without that field, the engine does **not** run `ssh-keyscan`.

On the step:

```bash
# env type (legacy behavior)
npm config set //registry.npmjs.org/:_authToken "$NPM_REGISTRY_TOKEN"

# file or ssh_key type
install -m 0600 "$WALLY_SECRET_FILE_SSH_DEPLOY" /tmp/deploy_key
git fetch
```

## Scope by `pipelines` and `branches` with AEAD Binding

By default, a secret saved without restrictions (`pipelines: []`, `branches: []`) is available to any step executed on the node. To isolate projects and protect production credentials, each secret accepts optional scope on two dimensions:

1. `pipelines`: list of identifiers (or bound names) of the pipelines authorized to receive that secret. When empty, every pipeline is eligible.
2. `branches`: list of branches or patterns with a trailing wildcard (such as `"main"`, `"production"` or `"release/*"`) authorized to consume the secret. When empty, any revision is eligible.

The normalized `pipelines` and `branches` scope is part of the authenticated cryptographic binding **AEAD (`AES-256-GCM` / `AAD`)** of the envelope stored in `wally-integrations.dets`. Any attempt to tamper with the scope directly in the file on disk invalidates the `16`-byte GCM tag and blocks decryption. At runtime, `WallyWest.Sandbox` injects the secret only when the active pipeline and the resolved branch of the run simultaneously satisfy the declared rules. Runs triggered by `merge_request` events never receive secrets with a non-empty `branches` list, preventing unreviewed code from accessing credentials of the target branch.

## Secret Operations via API or Console

On the **Integrations** (`#/integracoes`) station, open the **Step Secrets** panel to create global or scoped keys, choose the type (`env`, `file`, `ssh_key`), update values or revoke records. Because the contract is Write-Only, `GET /api/v1/secrets` returns only `name`, `source` (`"ui"` or `"env"`), `type`, `known_hosts_configured`, `pipelines`, `branches`, `updated_at` and the `8`-character `sha256_prefix`.

Through the `/api/v1/secrets` endpoints:

```bash
## Register a secret restricted to one pipeline and to main / release/* branches
curl -fsS -X POST http://127.0.0.1:8390/api/v1/secrets \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "NPM_REGISTRY_TOKEN",
    "value": "npm_9f8e7d6c5b4a3210realsecret",
    "pipelines": ["pl_portal_production"],
    "branches": ["main", "release/*"]
  }'

## Register an SSH key as an ephemeral file
curl -fsS -X POST http://127.0.0.1:8390/api/v1/secrets \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d "{
    \"name\": \"SSH_DEPLOY\",
    \"type\": \"ssh_key\",
    \"value\": \"${DEPLOY_KEY_PEM}\",
    \"known_hosts\": \"${KNOWN_HOSTS}\",
    \"pipelines\": [\"web-portal-ci\"],
    \"branches\": [\"main\"]
  }"

## Rotate the value and update the scope of an existing secret
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/secrets/NPM_REGISTRY_TOKEN \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "value": "npm_newrotatedvalue2026",
    "pipelines": ["pl_portal_production"],
    "branches": ["main", "release/*"]
  }'

## Revoke the secret from the DETS vault
curl -fsS -X DELETE http://127.0.0.1:8390/api/v1/secrets/NPM_REGISTRY_TOKEN \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}"
```

## Precedence over Manual `env`, Direct Injection and `[redacted]`

When a parameterized manual run sends `env` variables on `POST /api/v1/pipelines/:id/triggers`, eligible vault secrets keep **strict precedence** over trigger parameters (`UI Vault` > engine environment `WALLY_SECRET_*` > manual trigger `env`). This prevents a manual trigger from overwriting or diverting credentials protected by the vault.

During step preparation in `WallyWest.Sandbox`, the environment inherited from the BEAM process first goes through a strict allowlist of innocuous host variables (`PATH`, `LANG`, `LC_ALL`, `LC_CTYPE`, `TERM`, `TZ`, `HOME`, `TMPDIR`, `TMP`, `TEMP`), discarding any infrastructure variables (`WALLY_*`, `SALUS_*`, `AEGIS_*`, `AWS_*`, `MINIO_*`, `DATABASE_URL*`, `PGPASSWORD`, `GIT_CONFIG_*`), which are also enforced by `wally-step-helper` and removed from the OCI/SCM subprocess environment. `{name, value}` pairs of type `env` enter directly into the `env` vector of `Port.open({:spawn_executable, ...})`, never concatenated into `sh -c`. `file` and `ssh_key` secrets enter the same vector only as a path (`WALLY_SECRET_FILE_<NAME>` and, for SSH, `GIT_SSH_COMMAND`), avoiding escaping issues and preventing exposure in `/proc/<pid>/cmdline`.

Inside step commands, reference the environment variable in double quotes (`"$NPM_REGISTRY_TOKEN"`) or read the file by path (`cat "$WALLY_SECRET_FILE_CERT_PEM"`).

> [!CAUTION]
> Even if a command fails or accidentally prints variables on `stdout`/`stderr`, `WallyWest.Scm.redact/2` orders all active secrets from longest to shortest byte length (filtering values with `>= 4` characters) and replaces every literal occurrence with `[redacted]` **before** publishing to in-memory ETS and before persisting to DETS. Still, avoid encoding secrets in Base64 or fragmenting them in scripts, because derived transformations change the original textual representation.
