---
title: "OIDC Workload Identity: Secretless Deployments to AWS, GCP, Azure, Vault, K8s and Cosign"
slug: "oidc-workload-identity-aws-gcp-azure-vault"
sidebar_position: 8
category: "operacao-e-deploy"
order: 8
version: "0.9.0"
---

# OIDC Workload Identity: Secretless Deployments to AWS, GCP, Azure, Vault, K8s and Cosign

Wally West's native **OIDC Workload Identity** provider turns the controller into a standards-compliant OpenID Connect issuer trusted by public clouds, enterprise secret managers, and Kubernetes clusters. Instead of storing long-lived `AWS_SECRET_ACCESS_KEY` values, GCP Service Account JSON keys, Azure Client Secrets, or static signing keys inside the vault, an explicitly authorized step requests a short-lived (`TTL 300 s`), audience-bound JWT on demand and exchanges it directly for ephemeral target credentials.

```mermaid
sequenceDiagram
    participant Step as "Authorized Step (id_token: write)"
    participant Ctrl as "Wally West OIDC Issuer"
    participant Cloud as "AWS STS / GCP WIF / Azure AD / Vault / K8s"

    Note over Step,Ctrl: WALLY_ID_TOKEN_REQUEST_URL + WALLY_ID_TOKEN_REQUEST_TOKEN (single-lease scope)
    Step->>Ctrl: GET /api/v1/oidc/token?audience=sts.amazonaws.com (Bearer lease token)
    Ctrl-->>Step: 200 OK { "value": "<RS256 or EdDSA JWT, TTL 300s>" }
    Step->>Cloud: AssumeRoleWithWebIdentity / Token Exchange (JWT)
    Cloud->>Ctrl: GET /.well-known/openid-configuration & /.well-known/jwks.json
    Ctrl-->>Cloud: Public RS256 (RSA-2048) + EdDSA (Ed25519) JWKS
    Cloud-->>Step: Ephemeral cloud credential (zero static secrets in vault)
```

## 1. Configuring the Controller OIDC Issuer

Cloud IAM providers fetch OIDC discovery metadata over HTTPS. Set the public external HTTPS origin of your Wally West controller in `WALLY_OIDC_ISSUER_URL` (without a trailing slash):

```bash
# In .env or your controller Deployment / StatefulSet environment:
WALLY_OIDC_ISSUER_URL=https://ci.example.com
```

Once `WALLY_OIDC_ISSUER_URL` is configured, the controller exposes two unauthenticated public discovery endpoints (backed by dedicated workload signing keys physically separated from internal `PluginSts` keys):

| Endpoint | Method | Purpose |
| :--- | :---: | :--- |
| `/.well-known/openid-configuration` | `GET` | OIDC Discovery document (`issuer`, `jwks_uri`, `id_token_signing_alg_values_supported: ["RS256", "EdDSA"]`, `claims_supported`, `subject_types_supported`). |
| `/.well-known/jwks.json` | `GET` | Workload public `JWKS` serving both `RS256` (`RSA 2048-bit`, default for AWS IAM, GCP, and Azure AD) and `EdDSA` (`OKP` / `Ed25519`), retaining the previous `kid` across rotation overlap windows. |
| `/api/v1/oidc/token?audience=<aud>` | `GET` | Mints a `300 s` signed JWT for the active step lease when called with `Authorization: Bearer $WALLY_ID_TOKEN_REQUEST_TOKEN`. Accepts `&alg=RS256` (default) or `&alg=EdDSA`. |

Verify public discovery before registering the trust anchor in your cloud account:

```bash
curl -fsS https://ci.example.com/.well-known/openid-configuration | jq .
curl -fsS https://ci.example.com/.well-known/jwks.json | jq .
```

## 2. Step Opt-In (`"id_token": "write"`), Claims, and Fork Protection

By fail-closed default, **steps receive no OIDC request credentials** (`id_token: "none"`). Enable OIDC token minting on an individual step by declaring `"permissions": { "id_token": "write" }` (or `"id_token": "write"`) alongside an optional `"environment"` tag:

```json
{
  "name": "production-oidc-deploy",
  "steps": [
    {
      "key": "deploy_aws",
      "name": "Deploy without static cloud keys",
      "environment": "production",
      "permissions": {
        "id_token": "write"
      },
      "commands": [
        "OIDC_JWT=$(curl -fsSL -H \"Authorization: Bearer ${WALLY_ID_TOKEN_REQUEST_TOKEN}\" \"${WALLY_ID_TOKEN_REQUEST_URL}?audience=sts.amazonaws.com\" | jq -r '.value')",
        "test -n \"$OIDC_JWT\""
      ]
    }
  ]
}
```

### Security Boundaries During Token Minting

- **Single-Lease Credential Scope**: `WALLY_ID_TOKEN_REQUEST_TOKEN` is bound to the exact `lease_id` and `lease_epoch` of that running step and becomes invalid immediately upon `/finish`, cancellation, or timeout. The C11 `wally-step-helper` binary scrubs internal BEAM variables while explicitly passing through `WALLY_ID_TOKEN_REQUEST_URL` and `WALLY_ID_TOKEN_REQUEST_TOKEN` only when authorized.
- **Hard Fork Pull Request Denial**: external fork Pull Requests are rejected at webhook ingestion (`202 FORK_MR_BLOCKED`), and `/api/v1/oidc/token` enforces a fail-closed `403 FORK_OIDC_FORBIDDEN` check if any untrusted fork context reaches token issuance.
- **Canonical `sub` Grammar and Verifiable Claims**:

```text
repo:<provider>/<owner>/<repo>:ref:<ref>:environment:<env>
```

When a step omits `"environment"`, `<env>` defaults to `default` (for example: `repo:github/acme/payments-api:ref:refs/heads/main:environment:production`).

| JWT Claim | Example Value | Recommended IAM Trust Condition |
| :--- | :--- | :--- |
| `iss` | `https://ci.example.com` | Anchors trust to your Wally West instance. |
| `sub` | `repo:github/acme/payments-api:ref:refs/heads/main:environment:production` | Pins SCM provider, repository, Git ref, and target deployment environment in one string. |
| `aud` | `sts.amazonaws.com` | Prevents cross-service token replay (confused-deputy mitigation). |
| `repository` | `acme/payments-api` | Secondary attribute match in Vault `bound_claims` or GCP `attribute.repository`. |
| `provider` | `github` / `gitlab` / `azuredevops` / `bitbucket` | Disambiguates identically named repositories across forges. |
| `ref` / `sha` | `refs/heads/main` / `4b825dc6...` | Locks production roles to `refs/heads/main` or release tags `refs/tags/v*`. |
| `pipeline_id` / `step_key` | `pip_01J...` / `deploy_aws` | Restricts which exact step inside a DAG can assume a privileged role. |
| `runner_id` / `actor` | `rnr_prod_01` / `erik@example.com` | End-to-end forensic attribution in CloudTrail and audit trails. |

---

## 3. AWS IAM OIDC + STS `AssumeRoleWithWebIdentity`

### 3.1 Register the AWS IAM OIDC Provider and Role Trust Policy

1. Register `https://ci.example.com` as an IAM OpenID Connect provider with audience `sts.amazonaws.com`:

```bash
aws iam create-open-id-connect-provider \
  --url "https://ci.example.com" \
  --client-id-list "sts.amazonaws.com"
```

2. Create the IAM role `wally-payments-prod-deployer` enforcing `StringEquals` on both `:aud` and `:sub`:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Federated": "arn:aws:iam::123456789012:oidc-provider/ci.example.com"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "ci.example.com:aud": "sts.amazonaws.com",
          "ci.example.com:sub": "repo:github/acme/payments-api:ref:refs/heads/main:environment:production"
        }
      }
    }
  ]
}
```

### 3.2 Copy-Paste `.wally.json` Step for AWS STS

```json
{
  "key": "aws_deploy",
  "name": "Assume AWS STS Role via OIDC",
  "image": "amazon/aws-cli:2.22.0",
  "network": "egress",
  "environment": "production",
  "permissions": { "id_token": "write" },
  "commands": [
    "OIDC_TOKEN=$(curl -fsSL -H \"Authorization: Bearer ${WALLY_ID_TOKEN_REQUEST_TOKEN}\" \"${WALLY_ID_TOKEN_REQUEST_URL}?audience=sts.amazonaws.com\" | jq -r '.value')",
    "CREDS=$(aws sts assume-role-with-web-identity --role-arn arn:aws:iam::123456789012:role/wally-payments-prod-deployer --role-session-name \"wally-${WALLY_TRIGGER_ID:-run}\" --web-identity-token \"$OIDC_TOKEN\" --duration-seconds 900 --output json)",
    "export AWS_ACCESS_KEY_ID=$(printf '%s' \"$CREDS\" | jq -r '.Credentials.AccessKeyId')",
    "export AWS_SECRET_ACCESS_KEY=$(printf '%s' \"$CREDS\" | jq -r '.Credentials.SecretAccessKey')",
    "export AWS_SESSION_TOKEN=$(printf '%s' \"$CREDS\" | jq -r '.Credentials.SessionToken')",
    "aws sts get-caller-identity"
  ]
}
```

---

## 4. GCP Workload Identity Federation

### 4.1 Create the Workload Identity Pool, OIDC Provider, and IAM Binding

```bash
PROJECT_ID="my-prod-project"
PROJECT_NUMBER="987654321098"

gcloud iam workload-identity-pools create "wally-pool" \
  --project="${PROJECT_ID}" \
  --location="global" \
  --display-name="Wally West CI Pool"

gcloud iam workload-identity-pools providers create-oidc "wally-oidc" \
  --project="${PROJECT_ID}" \
  --location="global" \
  --workload-identity-pool="wally-pool" \
  --issuer-uri="https://ci.example.com" \
  --allowed-audiences="//iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/wally-pool/providers/wally-oidc" \
  --attribute-mapping="google.subject=assertion.sub,attribute.repository=assertion.repository,attribute.ref=assertion.ref,attribute.environment=assertion.environment" \
  --attribute-condition="assertion.repository == 'acme/payments-api' && assertion.ref == 'refs/heads/main'"

gcloud iam service-accounts add-iam-policy-binding \
  "wally-deployer@${PROJECT_ID}.iam.gserviceaccount.com" \
  --project="${PROJECT_ID}" \
  --role="roles/iam.workloadIdentityUser" \
  --member="principal://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/wally-pool/subject/repo:github/acme/payments-api:ref:refs/heads/main:environment:production"
```

### 4.2 Copy-Paste `.wally.json` Step for GCP

```json
{
  "key": "gcp_deploy",
  "name": "Authenticate via GCP Workload Identity",
  "image": "gcr.io/google.com/cloudsdktool/google-cloud-cli:slim",
  "network": "egress",
  "environment": "production",
  "permissions": { "id_token": "write" },
  "commands": [
    "AUD=\"//iam.googleapis.com/projects/987654321098/locations/global/workloadIdentityPools/wally-pool/providers/wally-oidc\"",
    "TOKEN_FILE=\"$(pwd)/.wally-gcp-jwt.txt\"",
    "CRED_FILE=\"$(pwd)/.wally-gcp-creds.json\"",
    "umask 077",
    "curl -fsSL -H \"Authorization: Bearer ${WALLY_ID_TOKEN_REQUEST_TOKEN}\" \"${WALLY_ID_TOKEN_REQUEST_URL}?audience=${AUD}\" | jq -er '.value' > \"$TOKEN_FILE\"",
    "gcloud iam workload-identity-pools create-cred-config \"projects/987654321098/locations/global/workloadIdentityPools/wally-pool/providers/wally-oidc\" --service-account=\"wally-deployer@my-prod-project.iam.gserviceaccount.com\" --credential-source-file=\"$TOKEN_FILE\" --output-file=\"$CRED_FILE\"",
    "gcloud auth login --cred-file=\"$CRED_FILE\"",
    "gcloud auth list"
  ]
}
```

---

## 5. Azure AD (Microsoft Entra ID) Federated Credentials

### 5.1 Attach a Federated Credential to Your App Registration

```bash
az ad app federated-credential create \
  --id "<APP_OBJECT_ID>" \
  --parameters '{
    "name": "wally-payments-prod",
    "issuer": "https://ci.example.com",
    "subject": "repo:github/acme/payments-api:ref:refs/heads/main:environment:production",
    "description": "Production deploy for payments-api from Wally West OIDC",
    "audiences": ["api://AzureADTokenExchange"]
  }'
```

### 5.2 Copy-Paste `.wally.json` Step for Azure CLI

```json
{
  "key": "azure_deploy",
  "name": "Azure CLI Federated Token Login",
  "image": "mcr.microsoft.com/azure-cli:2.67.0",
  "network": "egress",
  "environment": "production",
  "permissions": { "id_token": "write" },
  "commands": [
    "FED_JWT=$(curl -fsSL -H \"Authorization: Bearer ${WALLY_ID_TOKEN_REQUEST_TOKEN}\" \"${WALLY_ID_TOKEN_REQUEST_URL}?audience=api://AzureADTokenExchange\" | jq -r '.value')",
    "az login --service-principal --tenant \"$AZURE_TENANT_ID\" --username \"$AZURE_CLIENT_ID\" --federated-token \"$FED_JWT\" --output none",
    "az account show --output table"
  ]
}
```

---

## 6. HashiCorp Vault / OpenBao JWT Auth

### 6.1 Configure the `jwt` Auth Method and Subject-Bound Role

```bash
vault auth enable jwt

vault write auth/jwt/config \
  oidc_discovery_url="https://ci.example.com" \
  bound_issuer="https://ci.example.com"

vault write auth/jwt/role/wally-payments-prod \
  role_type="jwt" \
  user_claim="sub" \
  bound_audiences="https://vault.example.internal" \
  bound_subject="repo:github/acme/payments-api:ref:refs/heads/main:environment:production" \
  token_policies="payments-prod-readonly" \
  token_ttl="5m" \
  token_max_ttl="10m"
```

### 6.2 Copy-Paste `.wally.json` Step for Vault Token Exchange

```json
{
  "key": "vault_fetch",
  "name": "Vault / OpenBao JWT Login",
  "environment": "production",
  "permissions": { "id_token": "write" },
  "commands": [
    "OIDC_JWT=$(curl -fsSL -H \"Authorization: Bearer ${WALLY_ID_TOKEN_REQUEST_TOKEN}\" \"${WALLY_ID_TOKEN_REQUEST_URL}?audience=https://vault.example.internal\" | jq -r '.value')",
    "VAULT_TOKEN=$(curl -fsSL -X POST https://vault.example.internal/v1/auth/jwt/login -H 'Content-Type: application/json' -d \"{\\\"role\\\":\\\"wally-payments-prod\\\",\\\"jwt\\\":\\\"${OIDC_JWT}\\\"}\" | jq -r '.auth.client_token')",
    "curl -fsSL -H \"X-Vault-Token: ${VAULT_TOKEN}\" https://vault.example.internal/v1/secret/data/payments/prod | jq '.data.metadata.version'"
  ]
}
```

---

## 7. Direct Kubernetes API Server OIDC Authentication (`kube-apiserver`)

Configure OIDC flags on `kube-apiserver` (or `AuthenticationConfiguration` on Kubernetes `1.30+`):

```text
--oidc-issuer-url=https://ci.example.com
--oidc-client-id=kubernetes
--oidc-username-claim=sub
--oidc-username-prefix=wally-oidc:
```

Bind the exact `sub` identity to a namespace-scoped `RoleBinding`:

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: wally-payments-rollout
  namespace: payments-prod
subjects:
  - kind: User
    name: "wally-oidc:repo:github/acme/payments-api:ref:refs/heads/main:environment:production"
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: Role
  name: deployment-rollout-operator
  apiGroup: rbac.authorization.k8s.io
```

Inside your step, request `audience=kubernetes` and pass the OIDC JWT directly to `kubectl`:

```bash
K8S_JWT=$(curl -fsSL -H "Authorization: Bearer ${WALLY_ID_TOKEN_REQUEST_TOKEN}" \
  "${WALLY_ID_TOKEN_REQUEST_URL}?audience=kubernetes" | jq -r '.value')

kubectl --server="https://k8s-api.example.internal:6443" \
  --certificate-authority=/etc/ssl/certs/k8s-ca.crt \
  --token="${K8S_JWT}" \
  -n payments-prod rollout status deployment/payments-api
```

---

## 8. Keyless Image Signing and SLSA Provenance with `cosign-attest@1`

The built-in **`cosign-attest@1`** Step Action exchanges the step's OIDC JWT (`audience=sigstore`) to sign multi-arch OCI digests via Sigstore Fulcio/Rekor and attach SLSA v1.0 provenance or CycloneDX SBOM attestations without managing a static `cosign.key` private key:

```json
{
  "name": "build-and-sign-oci",
  "steps": [
    {
      "key": "build_image",
      "uses": "oci-hardened-build@1",
      "with": {
        "image": "ghcr.io/acme/payments-api",
        "tag": "1.4.0",
        "dockerfile": "Dockerfile"
      },
      "paths": ["image-digest.txt", "sbom.cdx.json"]
    },
    {
      "key": "sign_keyless",
      "needs": ["build_image"],
      "environment": "release",
      "permissions": { "id_token": "write" },
      "uses": "cosign-attest@1",
      "with": {
        "image_digest": "ghcr.io/acme/payments-api@sha256:4b825dc642cb6eb9a060e54bf8d69288fbee49044b825dc642cb6eb9a060e54b",
        "predicate_path": "sbom.cdx.json",
        "predicate_type": "cyclonedx",
        "oidc_audience": "sigstore"
      }
    }
  ]
}
```

Verify the keyless signature and the exact originating pipeline identity from any admission controller or workstation:

```bash
cosign verify \
  --certificate-oidc-issuer "https://ci.example.com" \
  --certificate-identity "repo:github/acme/payments-api:ref:refs/tags/v1.4.0:environment:release" \
  ghcr.io/acme/payments-api@sha256:<DIGEST>
```
