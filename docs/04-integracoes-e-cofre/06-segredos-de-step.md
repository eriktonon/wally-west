---
title: "Gerenciando Segredos de Step e Redaction nos Logs"
slug: "segredos-de-step"
sidebar_position: 6
category: "integracoes-e-cofre"
order: 6
version: "0.9.0"
---

# Gerenciando Segredos de Step e Redaction nos Logs

Além dos tokens de conectores SCM (que são consumidos apenas pelo motor de checkout e nunca ficam visíveis aos scripts da pipeline), seus steps podem precisar de chaves próprias de aplicação, tokens de registro npm privado ou credenciais de assinatura de pacotes. A seção **Segredos de Step** na estação `#/integracoes` armazena essas variáveis no cofre `AES-256-GCM`. O tipo `env` (padrão, inclusive para registros antigos sem `type`) injeta o valor no processo. Os tipos `file` e `ssh_key` materializam um arquivo `0600` no diretório efêmero do job e entregam só o caminho.

![Gerenciamento de Segredos de Step no cofre](/docs/img/integracao-segredos-step.png "Cadastro write-only de variáveis secretas com impressão sha256_prefix e redaction automática")

## Regras de Nomenclatura e Prefixos Reservados Bloqueados

Para impedir que um segredo sobrescreva binários do sistema, carregue bibliotecas dinâmicas maliciosas (`LD_PRELOAD`) ou adultere variáveis internas do próprio motor BEAM, `WallyWest.Integrations.normalize_secret_name/1` impõe validação estrita antes de cifrar qualquer entrada:

1. O nome deve corresponder exatamente à expressão regular `\A[A-Z][A-Z0-9_]{1,63}\z` (letras maiúsculas ASCII, dígitos e `_`, começando por letra, entre `2` e `64` caracteres). Nomes fora desse formato retornam `422 INVALID_SECRET_NAME`.
2. O valor não pode ser vazio nem composto apenas por espaços (`422 EMPTY_SECRET_VALUE`). Chaves PEM e `known_hosts` entram com a quebra de linha (`\n` ou `\r\n`); o cofre grava o JSON exatamente como chegou, sem achatar o texto.
3. Nomes e prefixos críticos do sistema operacional e do runtime são bloqueados com `422 RESERVED_SECRET_NAME`. O prefixo `SSH_` só é aceito quando `type` é `file` ou `ssh_key`. Com `type=env` (ou tipo omitido), `SSH_DEPLOY` continua `RESERVED_SECRET_NAME`. Tipo fora de `env|file|ssh_key` retorna `422 INVALID_SECRET_TYPE`.

| Tipo de Bloqueio | Identificadores Proibidos (`RESERVED_SECRET_NAME`) |
| :--- | :--- |
| Variáveis exatas do SO e rede | `PATH`, `HOME`, `USER`, `SHELL`, `PWD`, `TMPDIR`, `IFS`, `ENV`, `BASH_ENV`, `DATABASE_URL`, `PGPASSWORD`, `HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`, `NO_PROXY`. |
| Prefixos de loader, runtime e motor | `LD_`, `DYLD_`, `GIT_`, `WALLY_`, `MIX_`, `ERL_`, `ELIXIR_`, `AEGIS_`, `SSL_`, `CURL_`, `HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`, `NO_PROXY`. `SSH_` permanece reservado para `type=env`. |

## Tipos `env`, `file` e `ssh_key`

`POST /api/v1/secrets` aceita `type`: `env` (padrão), `file` ou `ssh_key`. Segredo antigo sem `type` continua `env` e segue injetado como variável de ambiente.

Para `file` e `ssh_key`, no início do step `WallyWest.SecretFiles` cria um diretório efêmero exclusivo (`0700`) em `$TMPDIR/wally-secrets-<job_id>-<id>/`, abre cada arquivo com `:exclusive` e permissão `0600` desde a criação (sem nenhuma janela intermediária `0644`), transfere a posse ao usuário `wally-step` via `/usr/local/bin/wally-step-helper grant-secrets <dir>` (ou monta em `/wally-secrets:ro` nos steps OCI) e exporta apenas o caminho em `WALLY_SECRET_FILE_<NOME>`. O conteúdo **não** entra no env, no log nem no argv. O diretório é removido no término do step (inclusive em falha, timeout e cancelamento via `wally-step-helper cleanup-secrets`) e varrido no boot por `SecretFiles.sweep/0`.

`ssh_key` também grava `known_hosts` quando o payload traz o campo `known_hosts`, e exporta `GIT_SSH_COMMAND` com `-i` apontando para a chave, `IdentitiesOnly=yes` e `StrictHostKeyChecking=yes`. Se `known_hosts` veio no payload, o comando inclui `UserKnownHostsFile`. Sem esse campo, o motor **não** executa `ssh-keyscan`.

No step:

```bash
# tipo env (comportamento antigo)
npm config set //registry.npmjs.org/:_authToken "$NPM_REGISTRY_TOKEN"

# tipo file ou ssh_key
install -m 0600 "$WALLY_SECRET_FILE_SSH_DEPLOY" /tmp/deploy_key
git fetch
```

## Escopo por `pipelines` e `branches` com Vínculo AEAD

Por padrão, um segredo salvo sem restrições (`pipelines: []`, `branches: []`) fica disponível para qualquer step executado no nó. Para aplicar isolamento entre projetos e proteger credenciais de produção, cada segredo aceita escopo opcional em duas dimensões:

1. `pipelines`: lista de identificadores (ou nomes vinculados) das pipelines autorizadas a receber aquele segredo. Quando vazia, todas as pipelines são elegíveis.
2. `branches`: lista de branches ou padrões com wildcard final (como `"main"`, `"production"` ou `"release/*"`) autorizados a consumir o segredo. Quando vazia, qualquer revisão é elegível.

O escopo normalizado de `pipelines` e `branches` faz parte do vínculo criptográfico autenticado **AEAD (`AES-256-GCM` / `AAD`)** do envelope salvo em `wally-integrations.dets`. Qualquer tentativa de adulterar o escopo diretamente no arquivo em disco invalida a tag GCM de `16` bytes e bloqueia a decifragem. Em tempo de execução, `WallyWest.Sandbox` só injeta o segredo quando a pipeline ativa e a branch resolvida da run satisfazem simultaneamente as regras declaradas. Runs disparadas por eventos `merge_request` nunca recebem segredos com `branches` não vazio, impedindo que código ainda não revisado acesse credenciais da branch alvo.

## Operações de Segredos via API ou Console

Na estação `#/integracoes`, abra o painel **Segredos de Step** para criar chaves globais ou escopadas, escolher o tipo (`env`, `file`, `ssh_key`), atualizar valores ou revogar registros. Como o contrato é Write-Only, `GET /api/v1/secrets` retorna apenas `name`, `source` (`"ui"` ou `"env"`), `type`, `known_hosts_configured`, `pipelines`, `branches`, `updated_at` e o `sha256_prefix` de `8` caracteres.

Pelos endpoints `/api/v1/secrets`:

```bash
## Cadastrar segredo restrito a uma pipeline e a branches main / release/*
curl -fsS -X POST http://127.0.0.1:8390/api/v1/secrets \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "NPM_REGISTRY_TOKEN",
    "value": "npm_9f8e7d6c5b4a3210segredoreal",
    "pipelines": ["pl_producao_portal"],
    "branches": ["main", "release/*"]
  }'

## Cadastrar chave SSH como arquivo efêmero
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

## Rotacionar o valor e atualizar o escopo de um segredo existente
curl -fsS -X PUT http://127.0.0.1:8390/api/v1/secrets/NPM_REGISTRY_TOKEN \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "value": "npm_novovalorrotacionado2026",
    "pipelines": ["pl_producao_portal"],
    "branches": ["main", "release/*"]
  }'

## Revogar o segredo do cofre DETS
curl -fsS -X DELETE http://127.0.0.1:8390/api/v1/secrets/NPM_REGISTRY_TOKEN \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}"
```

## Precedência sobre `env` Manual, Injeção Direta e `[redacted]`

Quando uma execução manual parametrizada envia variáveis `env` em `POST /api/v1/pipelines/:id/triggers`, os segredos elegíveis do cofre mantêm **precedência estrita** sobre os parâmetros do disparo (`Cofre UI` > `WALLY_SECRET_*` do ambiente do motor > `env` do disparo manual). Isso impede que um disparo manual sobrescreva ou desvie credenciais protegidas pelo cofre.

Durante a preparação de um step em `WallyWest.Sandbox`, o ambiente herdado do processo BEAM passa primeiro por uma allowlist estrita de variáveis inócuas do host (`PATH`, `LANG`, `LC_ALL`, `LC_CTYPE`, `TERM`, `TZ`, `HOME`, `TMPDIR`, `TMP`, `TEMP`), descartando quaisquer variáveis de infraestrutura (`WALLY_*`, `SALUS_*`, `AEGIS_*`, `AWS_*`, `MINIO_*`, `DATABASE_URL*`, `PGPASSWORD`, `GIT_CONFIG_*`), que também são reforçadas pelo `wally-step-helper` e removidas do ambiente de subprocessos OCI/SCM. Os pares `{nome, valor}` do tipo `env` entram diretamente no vetor `env` de `Port.open({:spawn_executable, ...})`, nunca concatenados em `sh -c`. Segredos `file` e `ssh_key` entram no mesmo vetor só como caminho (`WALLY_SECRET_FILE_<NOME>` e, no caso SSH, `GIT_SSH_COMMAND`), evitando problemas de escaping e impedindo exposição em `/proc/<pid>/cmdline`.

Dentro dos comandos do step, referencie a variável de ambiente entre aspas duplas (`"$NPM_REGISTRY_TOKEN"`) ou leia o arquivo pelo caminho (`cat "$WALLY_SECRET_FILE_CERT_PEM"`).

> [!CAUTION]
> Mesmo que um comando falhe ou imprima variáveis acidentalmente no `stdout`/`stderr`, `WallyWest.Scm.redact/2` ordena todos os segredos ativos do maior comprimento em bytes para o menor (filtrando valores com `>= 4` caracteres) e substitui todas as ocorrências literais por `[redacted]` **antes** de publicar no ETS em memória e antes de persistir no DETS. Ainda assim, evite codificar segredos em Base64 ou fragmentá-los nos scripts, pois transformações derivadas alteram a representação textual original.
