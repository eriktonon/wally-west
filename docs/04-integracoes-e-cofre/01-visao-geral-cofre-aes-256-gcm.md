---
title: "Visão Geral do Cofre Local AES-256-GCM e Notificações"
slug: "visao-geral-cofre-aes-256-gcm"
sidebar_position: 1
category: "integracoes-e-cofre"
order: 1
version: "0.9.0"
---

# Visão Geral do Cofre Local AES-256-GCM e Notificações

O módulo `WallyWest.Integrations` implementa um cofre criptográfico embutido para armazenar o provedor de identidade ativo (`IAM Plugável`), tokens de checkout Git, segredos de assinatura de webhooks, variáveis secretas de steps e destinos de notificações outbound sem depender de cofres externos. Seus registros vivem em uma tabela `ETS` `:private` inacessível a outros processos BEAM e persistem em um arquivo DETS exclusivo (`wally-integrations.dets`, permissão `0600`), separado da fila de jobs para sobreviver a podas operacionais do histórico.

![Estação Integrações e Cofre AES-256-GCM](/docs/img/integracoes-dock-cofre.png "Dock de conectores SCM e Segredos de Step protegidos por AES-256-GCM")

## Criptografia AEAD, Derivação HKDF-SHA256 e Vínculo AAD

Toda credencial gravada pela console (`#/integracoes`) ou pelas rotas `/api/v1/integrations*`, `/api/v1/secrets` e `/api/v1/notifications` é cifrada individualmente usando `AES-256-GCM` nativo do `:crypto` (OpenSSL EVP do Erlang/OTP 27):

1. A semente `WALLY_MASTER_KEY` fornecida pelo operador (aceita em hexadecimal de `64` caracteres, Base64/Base64URL de `32` bytes ou frase-chave arbitrária) passa por `HKDF-SHA256` (RFC 5869) com `salt` `"wally-west:integrations:hkdf:v1"` e `info` `"wally-west:aes-256-gcm:aead:v1"` para derivar uma chave simétrica uniforme de `256` bits.
2. Cada operação de escrita gera um vetor de inicialização (`IV`) aleatório inédito de `12` bytes via `:crypto.strong_rand_bytes(12)` e produz uma tag de autenticação GCM de `16` bytes.
3. O envelope inclui Dados Autenticados Adicionais (`AAD`) estritos que amarram o texto cifrado à sua finalidade e identidade (incluindo escopo): `"iam:client_secret:v1|<provider>"`, `"scm:token:<provider>"`, `"scm:webhook:<provider>"`, `"secret:step:<NOME>"` (com `pipelines`/`branches` quando definidos) ou canais de notificação outbound. Copiar um envelope cifrado de um recurso para outro no arquivo DETS causa falha imediata de autenticação GCM na leitura.

```mermaid
flowchart LR
    Master["WALLY_MASTER_KEY (>= 16 bytes)"] --> Hkdf["HKDF-SHA256 (Chave de 256 bits)"]
    Secret["IAM, Token SCM, Segredo ou Canal Outbound"] --> Aead["AES-256-GCM (IV 12B + Tag 16B)"]
    Hkdf --> Aead
    Aad["AAD Contextual (iam / scm / secret / notify)"] --> Aead
    Aead --> Dets["wally-integrations.dets (Permissão 0600)"]
    Aead --> Meta["API Write-Only (Apenas sha256_prefix 8 hex)"]
```

## Garantia Write-Only e Impressão Digital `sha256_prefix`

O cofre opera sob contrato **Write-Only** na superfície HTTP: depois que um `client_secret` de IAM, token SCM, webhook de destino ou segredo é salvo, nenhuma rota da API e nenhuma tela da console devolvem o valor sensível em texto claro.

Para permitir que o operador audite qual credencial está ativa sem revelá-la, `GET /api/v1/integrations/iam`, `GET /api/v1/integrations`, `GET /api/v1/secrets` e `GET /api/v1/notifications` expõem apenas metadados operacionais: booleano `configured`, origem ativa (`"ui"`, `"env"` ou `"none"`), data `updated_at` e o prefixo `sha256_prefix` contendo os primeiros `8` caracteres hexadecimais do hash SHA-256 do valor real. Basta comparar esse prefixo com `printf '%s' "$MEU_TOKEN" | sha256sum | cut -c1-8` para confirmar se o segredo em produção corresponde à versão esperada.

## IAM Plugável no Cofre (`WallyWest.Auth.Provider`)

Na estação `#/integracoes` ou nas rotas `/api/v1/integrations/iam`, você pode plugar ou substituir o provedor de identidade da instância sem reiniciar o container. A fachada `WallyWest.Auth.Provider` despacha a autenticação para três adaptadores nativos:

| Provedor (`provider`) | Adaptador e Exibição | Capacidades e Algoritmos Suportados |
| :--- | :--- | :--- |
| `salus` | `Salus IAM PQC` (`Providers.Salus`) | Login humano com Phantom Cookie (`wally_salus_sid`), JWKS `EdDSA` (`Ed25519`), introspecção S2S pós-quântica híbrida (`Ed25519+ML-DSA-65`), emissão/revogação de tokens e gestão `/api/v1/auth/users`. |
| `oidc` | `OIDC / JWKS` (`Providers.GenericOidc`) | Validação local de Bearer JWTs `EdDSA` (`Ed25519`) e `RS256` (`RSA SHA-256`) contra Keycloak, Entra ID, Okta, Auth0 ou Dex, com descoberta `/.well-known/openid-configuration`, cache ETS de `300 s`, skew de `30 s` e extração de papéis via `roles_claim` (ou `direct_roles`, `roles`, `groups` e `realm_access.roles`). |
| `none` | `Token Local / LAN` (`Providers.LocalBearer`) | Despluga explicitamente provedores externos pela interface (sobrepondo variáveis `WALLY_SALUS_*` residuais do ambiente) e opera via `WALLY_ADMIN_TOKEN` ou rede local. |

A resolução segue ordem determinística: o registro salvo no cofre (`source: "ui"`) vence qualquer variável de ambiente; ao executar `DELETE /api/v1/integrations/iam`, o motor retorna para `WALLY_SALUS_ISSUER_URL` (`source: "env"`), se presente, ou para `LocalBearer` (`source: "none"`). Em todos os cenários, `WALLY_ADMIN_TOKEN` permanece válido como credencial *break-glass* local caso o servidor Salus ou OIDC saia do ar.

> [!TIP]
> Precisa subir e acoplar o **Salus IAM Auth Pós-Quântico** do zero (provisionamento de tenant, app S2S, validação das 6 sondas `healthy`, RBAC/SoD, emissão dos 4 formatos S2S `ML-DSA-65` e TLS L4 vs. L7)? Siga o tutorial dedicado [Acoplando o Salus IAM Auth Pós-Quântico Passo a Passo](#/docs/acoplamento-salus-iam-pqc).

![Painel de Provedor de Identidade Plugável e Console Web Ativável](/docs/img/iam-plugavel-sem-salus-e-headless.png "Estação #/integracoes exibindo seleção de IAM Plugável (Token Local / LAN, Salus IAM PQC, OIDC / JWKS) e controle runtime da Console Web")

### Operando Totalmente `Sem o Salus` (`Token Local / LAN`)

Para rodar a instância **Sem o Salus**, você dispõe de dois caminhos equivalentes: deixar `WALLY_SALUS_ISSUER_URL` vazia no `.env` (modo nativo `source: "none"`) ou gravar explicitamente `{"provider": "none"}` no cofre via estação `#/integracoes` ou `PUT /api/v1/integrations/iam` (o que neutraliza em tempo real qualquer `WALLY_SALUS_*` residual herdada do container sem exigir restart).

Sob `provider: "none"`, se `WALLY_ADMIN_TOKEN` estiver vazio a console aceita acesso direto na rede privada local (loopback/RFC1918, bloqueando com `401 UNAUTHORIZED` qualquer requisição que apresente IPs públicos ou malformados em `X-Forwarded-For` ou `X-Real-IP`); se `WALLY_ADMIN_TOKEN` estiver configurado, a tela de entrada adapta-se automaticamente ao Login Gate polimórfico de Token Bearer Local, sem formulário Salus e sem erro `503 SALUS_NOT_CONFIGURED`:

![Login Gate de Token Bearer Local Sem o Salus](/docs/img/login-gate-bearer-sem-salus.png "Login Gate polimórfico solicitando apenas o Bearer WALLY_ADMIN_TOKEN no modo Sem o Salus")

Antes de ativar `required: true` em `PUT /api/v1/integrations/iam`, o cofre executa sondas **pre-flight** contra o emissor candidato. Se o endpoint Discovery ou o JWKS estiver inacessível ou sem chaves válidas, a gravação é abortada com `422 IAM_PROBE_FAILED_BEFORE_ENFORCE`, mantendo a configuração anterior intacta. Da mesma forma, alterar `issuer_url` ou `provider` quando já existe `client_secret` cifrado aciona o `rekey_guard` (`422 TOKEN_REQUIRED_ON_URL_CHANGE`), exigindo novo `client_secret` ou `clear_client_secret: true`:

```bash
## 1. Testar conectividade pre-flight de um provedor OIDC / JWKS sem gravar no cofre
curl -fsS -X POST http://127.0.0.1:8390/api/v1/integrations/iam/test \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "provider": "oidc",
    "issuer_url": "https://idp.exemplo.interno/realms/plataforma",
    "audience": "wally-west-api",
    "roles_claim": "realm_access.roles"
  }'

## 2. Plugar Salus IAM PQC cifrando client_secret com AES-256-GCM e validação pre-flight
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/iam \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "provider": "salus",
    "enabled": true,
    "required": true,
    "display_name": "Salus IAM PQC",
    "issuer_url": "https://salus.exemplo.interno/t/plataforma",
    "audience": "wally-west-api",
    "client_id": "wally-west-s2s",
    "client_secret": "segredo-s2s-cifrado-no-dets"
  }'

## 3. Consultar metadados write-only e capabilities ativas (sem expor client_secret)
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/integrations/iam

## 4. Desplugar qualquer IAM externo em runtime (modo Sem o Salus / Token Local)
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/integrations/iam \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"provider": "none"}'

## 5. Remover override do cofre e restaurar fallback de ambiente ou Token Local / LAN
curl -fsS -X DELETE http://127.0.0.1:8390/api/v1/integrations/iam \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}"
```

## Notificações Outbound Cifradas (Discord, Slack e Webhook HMAC-SHA256)

Quando um job atinge um estado monitorado (`job.failed`, `job.waiting_approval` ou `job.succeeded`), o Wally West pode despachar alertas automáticos para um destino externo cifrado no cofre e protegido contra SSRF (`SSRF_BLOCKED_HOST`). A entrega é assíncrona, não bloqueia slots do scheduler e contabiliza resultados na métrica Prometheus `wally_notifications_sent_total{result="ok"|"error"}`:

| Canal Outbound | Formato de Entrega e Verificação |
| :--- | :--- |
| Discord (`discord`) | Envia **Rich Embed** com cor semântica por status (esmeralda em `succeeded`, vermelho em `failed`, âmbar em `waiting_approval`), nome da pipeline, branch/revisão e duração junto ao resumo dos steps. |
| Slack (`slack`) | Envia payload estruturado de Incoming Webhook com estado da run, identificador do trigger, revisão Git e tempo total decorrido. |
| Webhook Genérico (`webhook`) | Envia envelope JSON canônico assinado criptograficamente no cabeçalho `x-wally-signature-256: sha256=<hex>` (`HMAC-SHA256` sobre o corpo bruto usando o segredo cifrado do canal). |

Gerencie e teste os canais pela estação `#/integracoes` ou diretamente pelas rotas administrativas `/api/v1/notifications`:

```bash
## 1. Configurar canal cifrado no cofre (kind: "webhook" | "discord" | "slack")
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/notifications \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "enabled": true,
    "kind": "webhook",
    "url": "https://adp.exemplo.interno/api/hooks/wally",
    "secret": "segredo-hmac-outbound-32-bytes",
    "events": ["job.failed", "job.waiting_approval", "job.succeeded"]
  }'

## 2. Inspecionar metadados write-only (sem expor URLs de webhook ou segredos)
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/notifications

## 3. Disparar teste imediato de validação nos canais configurados
curl -fsS -X POST http://127.0.0.1:8390/api/v1/notifications/test \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{}'

## 4. Remover configuração outbound do cofre
curl -fsS -X DELETE http://127.0.0.1:8390/api/v1/notifications \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}"
```

## Precedência Cofre UI vs. Ambiente e Guarda de Rekey

Cada conector SCM e cada segredo de step pode ser abastecido por variáveis de ambiente (`WALLY_<PROVIDER>_*` / `WALLY_SECRET_<NOME>`) ou gravado dinamicamente no cofre via UI/API:

| Situação | Fonte Vencedora e Comportamento |
| :--- | :--- |
| Registro salvo no cofre (`source: "ui"`) | Prevalece sobre a variável de ambiente equivalente sem exigir restart do container. |
| Registro removido do cofre (`DELETE`) | O motor reverte automaticamente para a variável de ambiente, se definida, ou para o estado `"open"`. |
| Troca de `base_url` SCM ou `issuer_url`/`provider` IAM mudando destino | Ativa `rekey_guard`: a API recusa a alteração com `422 TOKEN_REQUIRED_ON_URL_CHANGE` a menos que um novo segredo (ou `clear_token: true` / `clear_client_secret: true`) seja enviado na mesma requisição. |

> [!IMPORTANT]
> A guarda `TOKEN_REQUIRED_ON_URL_CHANGE` impede um vetor clássico de exfiltração onde alguém com acesso parcial à sessão altera a `base_url` de `https://gitlab.exemplo.interno` para um servidor externo sob seu controle na tentativa de fazer o motor enviar o token existente em um `git ls-remote`.

### Rotação Sem Downtime de `WALLY_MASTER_KEY` (`WALLY_MASTER_KEY_PREVIOUS` + `/rekey`)

Para rotacionar a chave mestra do cofre sem perder segredos write-only, defina a nova semente em `WALLY_MASTER_KEY`, mova a semente anterior para `WALLY_MASTER_KEY_PREVIOUS`, reinicie o controlador e acione `POST /api/v1/system/vault/rekey` (ou siga o passo a passo em [Backup, restore, upgrade e rotação](#/docs/backup-restore-upgrade-e-rotacao)). O cofre decifra todos os registros com fallback `WALLY_MASTER_KEY_PREVIOUS` (abortando fail-closed com `422 REKEY_DECRYPT_FAILED` se algum envelope falhar) e regrava `wally-integrations.dets` em lote sob a nova chave antes de você limpar `WALLY_MASTER_KEY_PREVIOUS`.

## Política Anti-SSRF e Suporte a SCM Privado

Ao validar URLs de conectores SCM e destinos de notificação outbound, o motor aceita forges e receptores corporativos internos em redes privadas RFC1918 ou DNS interno, mas bloqueia permanentemente destinos de loopback e serviços de metadados de nuvem (`422 SSRF_BLOCKED_HOST`). A variável `WALLY_ALLOW_PRIVATE_SCM` não é lida; veja o [roadmap](#/docs/roadmap-limites-e-features):

| Categoria Bloqueada (`SSRF_BLOCKED_HOST`) | Endereços e Padrões Rejeitados |
| :--- | :--- |
| Loopback local IPv4 e IPv6 | `localhost`, `*.localhost`, `127.0.0.0/8`, `0.0.0.0/8`, `::1`, `::` e mapeamentos `::ffff:127.x.x.x`. |
| Cloud Instance Metadata (IMDS) | `169.254.0.0/16` (AWS, GCP, Azure), `100.100.100.200` (Alibaba), `fd00:ec2::254`, `fe80::/10`, `metadata.google.internal`, `metadata.goog`, `metadata` e `instance-data`. |
| Ofuscação de IP e Sintaxe | Notações IPv4 em octal (`0177.0.0.1`), hexadecimal (`0x7f000001`), decimal inteiro único, URLs com `userinfo` embutido (`user:pass@host`), query strings em `base_url` SCM ou fragmentos. |
