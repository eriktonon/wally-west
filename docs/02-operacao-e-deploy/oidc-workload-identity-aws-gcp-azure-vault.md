---
title: "OIDC Workload Identity: Deploy Zero-Secret em AWS, GCP, Azure, Vault, K8s e Cosign"
slug: "oidc-workload-identity-aws-gcp-azure-vault"
sidebar_position: 8
category: "operacao-e-deploy"
order: 8
version: "0.9.0"
---

# OIDC Workload Identity: Deploy Zero-Secret em AWS, GCP, Azure, Vault, K8s e Cosign

O provedor nativo de **OIDC Workload Identity** transforma o controlador do Wally West em um emissor OpenID Connect compatível com nuvens públicas, cofres corporativos e Kubernetes. Em vez de armazenar `AWS_SECRET_ACCESS_KEY`, JSONs de Service Account do GCP, Client Secrets do Azure ou chaves privadas de assinatura dentro do cofre, cada step autorizado solicita sob demanda um JWT efêmero (`TTL 300 s`) assinado pelo Wally e o troca diretamente por credenciais temporárias no destino.

```mermaid
sequenceDiagram
    participant Step as "Step Autorizado (id_token: write)"
    participant Ctrl as "Wally West OIDC Issuer"
    participant Cloud as "AWS STS / GCP WIF / Azure AD / Vault / K8s"

    Note over Step,Ctrl: WALLY_ID_TOKEN_REQUEST_URL + WALLY_ID_TOKEN_REQUEST_TOKEN (escopo de 1 lease)
    Step->>Ctrl: GET /api/v1/oidc/token?audience=sts.amazonaws.com (Bearer lease token)
    Ctrl-->>Step: 200 OK { "value": "<JWT RS256 ou EdDSA, TTL 300s>" }
    Step->>Cloud: AssumeRoleWithWebIdentity / Token Exchange (JWT)
    Cloud->>Ctrl: GET /.well-known/openid-configuration & /.well-known/jwks.json
    Ctrl-->>Cloud: Chaves públicas RS256 (RSA-2048) + EdDSA (Ed25519)
    Cloud-->>Step: Credencial efêmera da nuvem (zero segredo estático no cofre)
```

## 1. Configurando o Emissor OIDC no Controlador

Para que AWS IAM, GCP, Azure Entra ID ou um cluster externo validem os tokens emitidos, a URL pública HTTPS do controlador precisa ser declarada em `WALLY_OIDC_ISSUER_URL` (sem barra final):

```bash
# No .env ou nas variáveis do Deployment/StatefulSet do controlador:
WALLY_OIDC_ISSUER_URL=https://ci.sua-empresa.com
```

Com `WALLY_OIDC_ISSUER_URL` configurada, o controlador publica dois endpoints públicos sem exigir autenticação (isolados fisicamente das chaves internas do `PluginSts`):

| Endpoint | Método | Finalidade |
| :--- | :---: | :--- |
| `/.well-known/openid-configuration` | `GET` | Documento OIDC Discovery (`issuer`, `jwks_uri`, `id_token_signing_alg_values_supported: ["RS256", "EdDSA"]`, `claims_supported`, `subject_types_supported`). |
| `/.well-known/jwks.json` | `GET` | Conjunto de chaves públicas (`JWKS`) contendo o par ativo `RS256` (`RSA 2048-bit`, padrão exigido por AWS IAM, GCP e Azure AD) e `EdDSA` (`OKP` / `Ed25519`), preservando o `kid` anterior durante janelas de rotação. |
| `/api/v1/oidc/token?audience=<aud>` | `GET` | Emite o JWT assinado (`TTL 300 s`) para o step em execução mediante `Authorization: Bearer $WALLY_ID_TOKEN_REQUEST_TOKEN`. Aceita `&alg=RS256` (padrão) ou `&alg=EdDSA`. |

Valide a descoberta pública antes de registrar o provedor na nuvem:

```bash
curl -fsS https://ci.sua-empresa.com/.well-known/openid-configuration | jq .
curl -fsS https://ci.sua-empresa.com/.well-known/jwks.json | jq .
```

## 2. Permissão `"id_token": "write"`, Claims e Bloqueio de Forks

Por postura *fail-closed*, **nenhum step recebe credenciais de emissão OIDC por padrão** (`id_token: "none"`). Para habilitar a injeção em um step específico, declare `"permissions": { "id_token": "write" }` (ou `"id_token": "write"` no step) e opcionalmente o campo `"environment"`:

```json
{
  "name": "deploy-producao-oidc",
  "steps": [
    {
      "key": "deploy_aws",
      "name": "Deploy sem chaves estáticas",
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

### Garantias de Segurança na Emissão

- **Isolamento por Lease**: `WALLY_ID_TOKEN_REQUEST_TOKEN` vale apenas enquanto o `lease_id` e o `lease_epoch` daquele step estiverem em execução, expirando instantaneamente no `/finish`, cancelamento ou timeout. O binário C11 `wally-step-helper` preserva explicitamente apenas `WALLY_ID_TOKEN_REQUEST_URL` e `WALLY_ID_TOKEN_REQUEST_TOKEN` após limpar o ambiente interno do BEAM.
- **Bloqueio Hard em Pull Requests de Forks**: execuções originadas de forks externos são barradas na entrada (`202 FORK_MR_BLOCKED`) e qualquer tentativa de solicitar `/api/v1/oidc/token` em contexto de fork não confiável retorna `403 FORK_OIDC_FORBIDDEN`.
- **Formato Canônico do `sub` e Claims Verificáveis**:

```text
repo:<provider>/<owner>/<repo>:ref:<ref>:environment:<env>
```

Quando o step não define `"environment"`, o segmento final assume `default` (por exemplo: `repo:github/acme/payments-api:ref:refs/heads/main:environment:production`).

| Claim JWT | Exemplo | Uso Recomendado em Políticas IAM |
| :--- | :--- | :--- |
| `iss` | `https://ci.sua-empresa.com` | Vincula o emissor confiável do Wally West. |
| `sub` | `repo:github/acme/payments-api:ref:refs/heads/main:environment:production` | Trava simultaneamente forja, repositório, branch/tag e ambiente de deploy. |
| `aud` | `sts.amazonaws.com` | Impede reutilização do token entre provedores distintos (*confused deputy*). |
| `repository` | `acme/payments-api` | Filtro auxiliar em `bound_claims` do Vault ou `attribute.repository` no GCP. |
| `provider` | `github` / `gitlab` / `azuredevops` / `bitbucket` | Distingue repositórios homônimos em forjas diferentes. |
| `ref` / `sha` | `refs/heads/main` / `4b825dc6...` | Restringe deploys a `refs/heads/main` ou tags `refs/tags/v*`. |
| `pipeline_id` / `step_key` | `pip_01J...` / `deploy_aws` | Restringe qual step exato da DAG pode assumir o papel privilegiado. |
| `runner_id` / `actor` | `rnr_prod_01` / `erik@sua-empresa.com` | Rastreabilidade forense ponta a ponta no CloudTrail / Audit Logs. |

---

## 3. AWS IAM OIDC + STS `AssumeRoleWithWebIdentity`

### 3.1 Criar o Identity Provider e a Trust Policy na AWS

1. Cadastre o provedor OIDC na conta AWS apontando para `https://ci.sua-empresa.com` com audience `sts.amazonaws.com`:

```bash
aws iam create-open-id-connect-provider \
  --url "https://ci.sua-empresa.com" \
  --client-id-list "sts.amazonaws.com"
```

2. Crie a role `wally-payments-prod-deployer` exigindo correspondência exata tanto em `:aud` quanto em `:sub`:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Federated": "arn:aws:iam::123456789012:oidc-provider/ci.sua-empresa.com"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "ci.sua-empresa.com:aud": "sts.amazonaws.com",
          "ci.sua-empresa.com:sub": "repo:github/acme/payments-api:ref:refs/heads/main:environment:production"
        }
      }
    }
  ]
}
```

### 3.2 Step Copiável `.wally.json` para AWS STS

```json
{
  "key": "aws_deploy",
  "name": "AssumeRole AWS STS via OIDC",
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

### 4.1 Configurar Pool, Provider OIDC e Binding no GCP

```bash
PROJECT_ID="meu-projeto-prod"
PROJECT_NUMBER="987654321098"

gcloud iam workload-identity-pools create "wally-pool" \
  --project="${PROJECT_ID}" \
  --location="global" \
  --display-name="Wally West CI Pool"

gcloud iam workload-identity-pools providers create-oidc "wally-oidc" \
  --project="${PROJECT_ID}" \
  --location="global" \
  --workload-identity-pool="wally-pool" \
  --issuer-uri="https://ci.sua-empresa.com" \
  --allowed-audiences="//iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/wally-pool/providers/wally-oidc" \
  --attribute-mapping="google.subject=assertion.sub,attribute.repository=assertion.repository,attribute.ref=assertion.ref,attribute.environment=assertion.environment" \
  --attribute-condition="assertion.repository == 'acme/payments-api' && assertion.ref == 'refs/heads/main'"

gcloud iam service-accounts add-iam-policy-binding \
  "wally-deployer@${PROJECT_ID}.iam.gserviceaccount.com" \
  --project="${PROJECT_ID}" \
  --role="roles/iam.workloadIdentityUser" \
  --member="principal://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/wally-pool/subject/repo:github/acme/payments-api:ref:refs/heads/main:environment:production"
```

### 4.2 Step Copiável `.wally.json` para GCP

```json
{
  "key": "gcp_deploy",
  "name": "Autenticação GCP Workload Identity",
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
    "gcloud iam workload-identity-pools create-cred-config \"projects/987654321098/locations/global/workloadIdentityPools/wally-pool/providers/wally-oidc\" --service-account=\"wally-deployer@meu-projeto-prod.iam.gserviceaccount.com\" --credential-source-file=\"$TOKEN_FILE\" --output-file=\"$CRED_FILE\"",
    "gcloud auth login --cred-file=\"$CRED_FILE\"",
    "gcloud auth list"
  ]
}
```

---

## 5. Azure AD (Microsoft Entra ID) Federated Credentials

### 5.1 Cadastrar a Federated Credential na App Registration

```bash
az ad app federated-credential create \
  --id "<APP_OBJECT_ID>" \
  --parameters '{
    "name": "wally-payments-prod",
    "issuer": "https://ci.sua-empresa.com",
    "subject": "repo:github/acme/payments-api:ref:refs/heads/main:environment:production",
    "description": "Deploy producao payments-api via Wally West OIDC",
    "audiences": ["api://AzureADTokenExchange"]
  }'
```

### 5.2 Step Copiável `.wally.json` para Azure CLI

```json
{
  "key": "azure_deploy",
  "name": "Login Azure Federated Token",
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

### 6.1 Configurar o Backend `jwt` e a Role Vinculada ao `sub`

```bash
vault auth enable jwt

vault write auth/jwt/config \
  oidc_discovery_url="https://ci.sua-empresa.com" \
  bound_issuer="https://ci.sua-empresa.com"

vault write auth/jwt/role/wally-payments-prod \
  role_type="jwt" \
  user_claim="sub" \
  bound_audiences="https://vault.sua-empresa.interno" \
  bound_subject="repo:github/acme/payments-api:ref:refs/heads/main:environment:production" \
  token_policies="payments-prod-readonly" \
  token_ttl="5m" \
  token_max_ttl="10m"
```

### 6.2 Step Copiável `.wally.json` para Troca de Token no Vault

```json
{
  "key": "vault_fetch",
  "name": "Autenticação JWT no Vault / OpenBao",
  "environment": "production",
  "permissions": { "id_token": "write" },
  "commands": [
    "OIDC_JWT=$(curl -fsSL -H \"Authorization: Bearer ${WALLY_ID_TOKEN_REQUEST_TOKEN}\" \"${WALLY_ID_TOKEN_REQUEST_URL}?audience=https://vault.sua-empresa.interno\" | jq -r '.value')",
    "VAULT_TOKEN=$(curl -fsSL -X POST https://vault.sua-empresa.interno/v1/auth/jwt/login -H 'Content-Type: application/json' -d \"{\\\"role\\\":\\\"wally-payments-prod\\\",\\\"jwt\\\":\\\"${OIDC_JWT}\\\"}\" | jq -r '.auth.client_token')",
    "curl -fsSL -H \"X-Vault-Token: ${VAULT_TOKEN}\" https://vault.sua-empresa.interno/v1/secret/data/payments/prod | jq '.data.metadata.version'"
  ]
}
```

---

## 7. Autenticação Direta na API do Kubernetes (`kube-apiserver` OIDC)

Configure as flags OIDC no `kube-apiserver` (ou `AuthenticationConfiguration` no Kubernetes `1.30+`):

```text
--oidc-issuer-url=https://ci.sua-empresa.com
--oidc-client-id=kubernetes
--oidc-username-claim=sub
--oidc-username-prefix=wally-oidc:
```

Vincule a identidade exata do `sub` a um `RoleBinding` restrito ao namespace da aplicação:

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

No step da pipeline, solicite `audience=kubernetes` e passe o JWT diretamente ao `kubectl`:

```bash
K8S_JWT=$(curl -fsSL -H "Authorization: Bearer ${WALLY_ID_TOKEN_REQUEST_TOKEN}" \
  "${WALLY_ID_TOKEN_REQUEST_URL}?audience=kubernetes" | jq -r '.value')

kubectl --server="https://k8s-api.sua-empresa.interno:6443" \
  --certificate-authority=/etc/ssl/certs/k8s-ca.crt \
  --token="${K8S_JWT}" \
  -n payments-prod rollout status deployment/payments-api
```

---

## 8. Assinatura Keyless de Imagens e Proveniência SLSA com `cosign-attest@1`

A Step Action oficial **`cosign-attest@1`** utiliza o JWT OIDC do step (`audience=sigstore`) para assinar digests multi-arch OCI via Fulcio/Rekor e anexar atestados de proveniência SLSA v1.0 / SBOM CycloneDX sem armazenar nenhuma chave privada `cosign.key`:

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

Para verificar a assinatura keyless e a identidade exata da pipeline emissora em qualquer cluster de destino:

```bash
cosign verify \
  --certificate-oidc-issuer "https://ci.sua-empresa.com" \
  --certificate-identity "repo:github/acme/payments-api:ref:refs/tags/v1.4.0:environment:release" \
  ghcr.io/acme/payments-api@sha256:<DIGEST>
```
