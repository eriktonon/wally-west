---
title: "Criando uma Pipeline e Executando Steps Shell ou OCI"
slug: "criando-pipeline-e-step-shell"
sidebar_position: 1
category: "guia-de-steps-e-dag"
order: 1
version: "0.9.0"
---

# Criando uma Pipeline e Executando Steps Shell ou OCI

Todo trabalho automatizado no Wally West (`v0.9.0`) parte de uma pipeline composta por um ou mais steps declarativos. Cada step pode rodar diretamente no executor POSIX isolado do nó (`wally-step`, `uid 1001`, quando `image` é omitido) ou dentro de um container OCI efêmero e isolado quando o campo `image:` está preenchido (via Podman ou Docker), tanto no runner embutido `"local"` quanto em workers remotos filtrados por `runs_on`.

![Configuração de step de comandos shell no Studio](/docs/img/studio-step-comando-shell.png "Quadro DAG, editor JSON sincronizado e Inspector do Step configurando comandos shell")

## Modos do Studio (`Visual | Dividido | JSON`), Revelação Progressiva e `Ctrl+K`

Abra a estação `#/pipelines/new` na console web para acessar o Studio de Pipelines. A barra superior oferece um seletor de layout em três modos sincronizados em tempo real: `Visual` (focado no quadro DAG e no Inspector do step, ideal para notebooks de 14" em `1280x720` a `1536 px`), `Dividido` (quadro visual lado a lado com o documento JSON/JSONC vivo) e `JSON` (edição declarativa em largura total). Em qualquer tela da console, pressione `Ctrl+K` (ou `Cmd+K` no macOS) para abrir a paleta global de comandos e saltar diretamente para pipelines, execuções ativas ou guias do portal `#/docs` sem tirar as mãos do teclado.

O cabeçalho do Studio concentra as operações de manifesto no menu único **`Arquivo .wally.json ▾`** (**`Importar .json / JSONC…`**, **`Baixar .wally.json`** e **`Copiar JSON`**), permitindo versionar a definição da esteira no repositório Git da aplicação (`Pipeline-as-Code`), revisar mudanças via Pull Request e promover grafos idênticos entre ambientes. Para manter o quadro DAG no foco imediato, o Studio organiza metadados opcionais sob demanda:

- **`Vínculo Git (opcional)`**: seletor enxuto (`Sem vínculo SCM`, `GitHub` ou `GitLab`) ao lado de **Nome da pipeline**. Somente ao escolher uma forja o Studio expande **Repositório vinculado (`owner/repo`)** com o botão **`Catálogo`**, **Caminho do manifesto (`file_path`)**, **Origem de governança (`origin`)** e, quando `origin=git`, o botão **`Sincronizar do Git`** (`POST /api/v1/pipelines/:id/sync`).
- **`Gatilhos, Agenda & Webhooks`**: gaveta colapsável que exibe pílulas de resumo (`Branch`, `Agenda` e `Auto-sync Git (25s)`) quando recolhida e, ao abrir, expõe **Filtro de branches (webhook / auto-sync)**, **Agenda periódica em segundos** e, em **Editar pipeline**, as URLs de webhook auto-roteada e direta.
- **`Opções avançadas do step`**: gaveta colapsável dentro do **Inspector do Step** (`#step-inspector`), mantendo `Nome de exibição`, `Chave técnica (key)`, `Comandos shell` e dependências `needs` visíveis por padrão e agrupando `Imagem OCI`, `Timeout (10–86400 s)`, `Condição de execução (if)`, `continue_on_error`, `Conector SCM`, `Artefatos (paths)` e `Roteamento de Runner (runs_on)`.

O motor aceita **JSONC cru** (comentários `//`, blocos `/* */` e vírgulas finais, inclusive sob `Content-Type: application/json`), rejeita chaves desconhecidas na raiz ou nos steps com `422 UNKNOWN_PIPELINE_FIELD` / `422 UNKNOWN_STEP_FIELD` acompanhados de dica de correção (ex.: `command` -> `commands`, `artifacts` -> `paths`, `depends_on` -> `needs`, preservando extensões `x_*`) e publica o JSON Schema Draft 2020-12 em `GET /schema/wally.schema.json` (e `/api/v1/schema/wally.schema.json`) para autocomplete imediato no VS Code via `"$schema": "http://127.0.0.1:8390/schema/wally.schema.json"`.

Antes de persistir, você pode validar qualquer `.wally.json` via CLI oficial (`./bin/wally lint .wally.json` ou `--offline`) ou em `POST /api/v1/pipelines/lint`, aplicar idempotentemente com `./bin/wally apply .wally.json` e executar aguardando logs com `./bin/wally run <nome-ou-id> --wait`.

Para modelar uma pipeline pela interface:

1. Defina um nome descritivo (até `80` caracteres) em **Nome da pipeline**, como `validacao-pacote-node`, mantendo **Vínculo Git (opcional)** em `Sem vínculo SCM` (ou escolhendo `GitHub` / `GitLab` caso queira vincular um repositório pelo botão **Catálogo**).
2. Clique no card do step inicial para focar o **Inspector do Step** e preencha `Nome de exibição` (`Verificar Toolchain e Build`), `Chave técnica (key)` (`^[a-z0-9][a-z0-9_-]{0,63}$`, por exemplo `build-check`) e **Comandos shell** (um comando por linha).
3. Para isolar o step em container ou ajustar o tempo limite, expanda a gaveta **`Opções avançadas do step`**: deixe **Imagem OCI** vazia para usar o runtime local `wally-step` ou informe uma tag OCI válida (como `alpine:3.21` ou `golang:1.23-alpine`), ajuste **Timeout (`10–86400 s`)** (padrão `60`) e clique em **Criar pipeline**.

Você também pode registrar a definição pela API REST `/api/v1/pipelines`:

```bash
curl -fsS -X POST http://127.0.0.1:8390/api/v1/pipelines \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "validacao-pacote-node",
    "steps": [
      {
        "key": "build-check",
        "name": "Verificar Toolchain e Build",
        "timeout_seconds": 120,
        "commands": [
          "id -un",
          "node --version && npm --version",
          "git --version && tar --version"
        ]
      }
    ]
  }'
```

## Padrão Ergonômico JSON-Nativo do `.wally.json` (`v1.2.2+`)

A partir da `v1.2.2`, o `.wally.json` suporta um formato JSON-nativo pensado para autoria humana em editores com JSON Schema, eliminando o excesso de barras e aspas escapadas (`\"`, `\\n`, `'\"'\"'`) e mantendo 100% de retrocompatibilidade com pipelines `steps` + `commands` existentes (preservando o mesmo `definition_hash` nos manifestos legados):

- **Mapa ordenado `jobs` (`"jobs": { "<key>": { ... } }`)**: substitui `"steps": [{ "key": "...", "name": "..." }]` sem repetir `key` dentro de cada objeto. A ordem visual das chaves no JSON/JSONC é preservada por `WallyWest.Jsonc.decode_ordered/1` (ou ordenada deterministicamente por onda topológica de Kahn + chave léxica em mapas não ordenados), e `name` assume o próprio identificador do job quando omitido.
- **Mapa enxuto `inputs` (`"inputs": { "<nome>": { ... } }`)**: declara entradas tipadas de disparo (`options` ou `choices`, `default`, `type`, `required`, `description`) e injeta os valores validados como variáveis `UPPER_SNAKE_CASE` (aceitando chaves em kebab-case, snake_case ou maiúsculas no payload de trigger).
- **Formas `run` sem escape de aspas**: no lugar de escapar aspas de shell dentro de strings `commands`, `run` aceita string simples, lista sequencial de strings, **vetor `argv`** (`[["docker", "run", "--rm", "-v", "${PWD}:/app", "-w", "/app", "node:20-alpine", "sh", "-c", "yarn install --frozen-lockfile && yarn lint"]]`), **objeto `{ "cmd", "args" }`** (`{ "cmd": "docker", "args": ["build", "-t", "${AZURE_CONTAINER_REGISTRY}/${IMAGE_NAME}:${outputs.self.image_tag}", "."] }`) ou **script relativo ao workspace `{ "script", "args" }`** (`{ "script": "scripts/release.sh", "args": ["${outputs.resolve.tag}"] }`), compilados com quoting POSIX seguro e expansão de `${VAR}` / `${outputs.*}` / `${matrix.*}` entre chaves sem *word-splitting* (`$` sem chaves permanece literal).
- **Subdiretório relativo `workdir`**: posiciona a execução em uma subpasta do workspace (validada segmento a segmento via `File.lstat` contra `..` e symlinks tanto no modo `exec` quanto em `oci` `-w /workspace/<workdir>`).
- **Outputs estruturados (`$WALLY_OUTPUT`) e 11 variáveis nativas `WALLY_*`**: qualquer step pode gravar pares `chave=valor` (ou blocos multilinha `chave<<EOF ... EOF`) no arquivo `0600` `$WALLY_OUTPUT` (`<= 64 KiB`, com redação de segredos). Jobs dependentes consomem `${outputs.<job>.<chave>}` em `env`, `run.args` ou `when.outputs`, além de `WALLY_OUT_<JOB>_<CHAVE>` no ambiente ao lado de `WALLY_PIPELINE`, `WALLY_RUN_ID`, `WALLY_STEP_KEY`, `WALLY_EVENT`, `WALLY_REPO`, `WALLY_SHA`, `WALLY_SHORT_SHA`, `WALLY_BRANCH`, `WALLY_BASE_BRANCH`, `WALLY_PR_MERGED` e `WALLY_TAG`.
- **Roteamento declarativo `when` e `aks-deploy@1`**: filtros estruturados `when` (`status`, `event`, `branch`, `tag`, `env`, `outputs`) marcam jobs não aplicáveis como `"skipped"` direto no controlador sem ocupar slots de runner, combinando com a Step Action nativa `aks-deploy@1` (`resource_group`, `cluster_name`, `template`, `namespace`, `use_kubelogin`).
- **Formatador canônico (`./bin/wally fmt`, `POST /api/v1/pipelines/format` e `Formatar .wally.json limpo` no Studio)**: omite `null`, `[]`, `{}`, timeouts padrão e metadados internos de servidor, gerando um `.wally.json` limpo em ordem fixa (`$schema` -> `name` -> `on` -> `inputs` -> `concurrency` -> `runs_on` -> `env` -> `jobs`). Use `./bin/wally fmt --check .wally.json` na esteira ou `./bin/wally fmt -w .wally.json` localmente.

```jsonc
{
  "$schema": "http://127.0.0.1:8390/schema/wally.schema.json",
  "name": "ci-cd-aks",
  "on": {
    "merge_request": ["main", "develop"],
    "push": ["main", "develop"]
  },
  "inputs": {
    "environment": {
      "description": "Ambiente alvo do deploy manual",
      "options": ["dev", "prod"],
      "default": "dev"
    }
  },
  "runs_on": ["linux", "x64"],
  "env": {
    "AZURE_CONTAINER_REGISTRY": "edgesiteacr.azurecr.io",
    "IMAGE_NAME": "edgesite-web"
  },
  "jobs": {
    "lint": {
      "run": [
        [
          "docker", "run", "--rm",
          "-v", "${PWD}:/app", "-w", "/app",
          "node:20-alpine",
          "sh", "-c", "yarn install --frozen-lockfile && yarn lint"
        ]
      ]
    },
    "build": {
      "needs": ["lint"],
      "secrets": ["AZURE_CREDENTIALS"],
      "run": [
        "if [ \"$WALLY_BASE_BRANCH\" = \"main\" ] || [ \"$ENVIRONMENT\" = \"prod\" ]; then ENV_NAME=prod; else ENV_NAME=dev; fi",
        "printf 'env_name=%s\\nimage_tag=%s-%s\\n' \"$ENV_NAME\" \"$ENV_NAME\" \"$WALLY_SHORT_SHA\" >> \"$WALLY_OUTPUT\"",
        {
          "cmd": "docker",
          "args": ["build", "-t", "${AZURE_CONTAINER_REGISTRY}/${IMAGE_NAME}:${outputs.self.image_tag}", "."]
        },
        {
          "cmd": "docker",
          "args": ["push", "${AZURE_CONTAINER_REGISTRY}/${IMAGE_NAME}:${outputs.self.image_tag}"]
        }
      ]
    },
    "deploy-prod": {
      "needs": ["build"],
      "environment": "prod",
      "when": {
        "outputs": { "build.env_name": "prod" }
      },
      "secrets": ["AZURE_CREDENTIALS"],
      "env": {
        "IMAGE_TAG": "${outputs.build.image_tag}"
      },
      "uses": "aks-deploy@1",
      "with": {
        "resource_group": "rg-edgesite-prod",
        "cluster_name": "aks-edgesite-prod",
        "template": "k8s/deployment.tpl.yaml",
        "namespace": "site",
        "use_kubelogin": true
      }
    }
  }
}
```

## Mapas `env` e Disparo Manual Parametrizado (`revision`, `env` e `parameters`)

Você pode declarar variáveis `"env": {"CHAVE": "valor"}` tanto na raiz da pipeline quanto dentro de cada step (chaves `^[A-Z_][A-Z0-9_]{0,63}$`, bloqueando variáveis reservadas como `LD_PRELOAD` ou `WALLY_*` com `422 INVALID_ENV`). A precedência segue ordem estrita:

`pipeline.env < step.env < trigger.env / parameters < segredos do cofre`

Ao acionar uma pipeline manualmente pela console, por `./bin/wally run <nome> --rev <rev> --env CHAVE=VALOR --wait` ou via `POST /api/v1/pipelines/:id/triggers` (onde `{}` assume `"kind": "manual"` por padrão), você pode sobrescrever a revisão Git alvo (`revision`) e injetar variáveis efêmeras (`env`). Se a pipeline declarar `parameters` tipados (`string`, `choice`, `boolean`), o modal Disparar monta o formulário com os defaults e o POST aceita o objeto `parameters`; campo omitido usa o default, `choice` fora da lista responde `422` e não cria run, e o valor validado entra no env do step com o nome do parâmetro.

```bash
curl -fsS -X POST "http://127.0.0.1:8390/api/v1/pipelines/${PIPELINE_ID}/triggers" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "kind": "manual",
    "revision": "release/v1.2.0",
    "env": {
      "BUILD_PROFILE": "staging",
      "SMOKE_SUITE": "full"
    }
  }'
```

## Sessão POSIX `/bin/sh -e` Unificada (`exec` e `oci`) e Ambiente `wally-step`

Tanto no modo `exec` (`image` omitido) quanto no modo `oci` (`image:` definido), `WallyWest.Sandbox` compila os itens de `commands` em uma **única sessão POSIX `/bin/sh` unificada** com `set -e` e `trap EXIT`. Variáveis locais (`BUILD_ID=...`), `export`, mudanças de diretório (`cd subpasta`) e blocos multilinha (`if ... fi`, `for ... done`) persistem naturalmente de um item do array para o próximo, enquanto o motor registra cabeçalhos rastreáveis (`[cmd 1/3] $ ...`), mede a duração em milissegundos e, se qualquer item retornar código diferente de zero, grava `[erro] comando <idx>/<total> falhou com exit_code=<code> (<ms>ms)`, interrompendo os itens restantes e marcando o job como `failed` (salvo efeito de `continue_on_error: true` nos dependentes do DAG).

> [!TIP]
> Quando um item de `commands` contiver pipes (`cmd_a | cmd_b`), invoque `bash -c 'set -euo pipefail; ...'` para que falhas no lado esquerdo do pipe não sejam mascaradas pelo último comando.

Cada step recebe um diretório de trabalho exclusivo sob `WALLY_WORK_DIR` (`/var/run/wally-work/wally-work-<job_id>-<id>` no container oficial, separado de `/app/tmp` `0700` do cofre `DETS`), removido automaticamente em bloco `after` ao final do job. Na imagem oficial Alpine 3.21, o usuário `wally-step` dispõe nativamente de `sh` (Ash POSIX), `bash`, `git` (`safe.directory=*`), `ssh` (`openssh-client`), `curl`, `jq`, `node` (Node.js 22 LTS), `npm`, `tar`, `gzip`, `openssl`, `docker` CLI e `wally`:

| Variável ou Recurso | Valor / Garantia dentro do Step (`exec` ou `oci`) |
| :--- | :--- |
| `USER` e `LOGNAME` | No modo `exec`, definidos como `wally-step` (`uid 1001`, `gid 1001`, `NoNewPrivs=1`). |
| Diretório de Trabalho | Diretório exclusivo sob `WALLY_WORK_DIR` no modo `exec` ou montagem `-v <workdir>:/workspace -w /workspace` no modo `oci`. |
| `WALLY_ARTIFACTS` | Staging local no modo `exec` ou `/wally-artifacts` montado dentro do container OCI com os artefatos de steps anteriores. |
| Precedência de `env` | `pipeline.env < step.env < trigger.env / parameters < segredos do cofre` (segredos nunca são sobrescritos por triggers). |
| Segredos do Cofre | Entram diretamente no vetor `env` do processo (no modo `oci` via `-e <NOME>` sem expor o valor no `argv`), com redação `[redacted]` nos logs. |
| Variáveis Bloqueadas | `WALLY_MASTER_KEY*`, `WALLY_ADMIN_TOKEN`, `WALLY_SALUS_*`, `WALLY_*_TOKEN`, `WALLY_*_SECRET`, `LD_PRELOAD` e `DATABASE_URL` são removidas (`unset`). |

Um step sem `reports` segue o mesmo caminho de antes e não lê XML; com `reports.junit` (lista de até 16 globs relativos ao workspace, sem `..` e sem caminho absoluto) o motor lê os JUnit depois do step e `GET /api/v1/runs/:id` devolve `tests` e os casos falhos com nome e mensagem.

Um step sem `uses` segue o mesmo caminho de antes e continua exigindo `commands`, salvo gate. Com `uses` no formato `nome@versao`, o template mora no Wally (`POST /api/v1/templates` com `{name, version, steps}`), não no repositório do app. A versão publicada é imutável: republicar a mesma versão responde `409`. `GET /api/v1/templates` lista nome e versões; `GET /api/v1/templates/:name/:version` devolve o corpo. No disparo o step é expandido com os steps da versão pinada; publicar `@2` não altera pipeline que aponta para `@1`. `with` substitui `${{ with.script }}` só em `commands`. Placeholder ausente recusa o save e o disparo, sem criar run pela metade. `uses` inexistente responde `422` no save. A expansão recusa ciclo e o teto de 64 steps.

Um step sem `cache` segue o mesmo caminho de antes. Com `cache`, por exemplo `{"key_files": ["package-lock.json"], "paths": [".npm", "node_modules"]}`, o motor calcula SHA-256 do conteúdo concatenado de `key_files` (nessa ordem) mais o `pipeline_id` e usa `WALLY_CACHE_DIR` (padrão `<dir do DETS>/cache`, layout `<pipeline_id>/<hash>/`). `paths` é restaurado depois do checkout e antes dos comandos; a gravação só acontece se o step termina com sucesso. Arquivo de chave ausente é miss e não grava. Symlink que sai do workspace é recusado com a mesma checagem `lstat` dos artefatos. O teto `WALLY_CACHE_MAX_BYTES` (padrão 2 GiB) é global e a LRU por mtime pode apagar o cache mais antigo de qualquer pipeline, mas o restore nunca lê cache de outro `pipeline_id`. `GET /metrics` expõe `wally_cache_hits_total` e `wally_cache_misses_total`.

## Isolamento por Container OCI (`image:`) via Podman ou Docker

Quando um step exige um compilador específico (Rust, Go, Python, .NET, Java) ou isolamento estrito de filesystem e rede por etapa, preencha o campo `image` com uma referência validada por `^[A-Za-z0-9][A-Za-z0-9._/:@-]{0,255}$`:

```json
{
  "name": "build-isolado-oci",
  "steps": [
    {
      "key": "compile-go",
      "name": "Compilar Binário Estático em Container OCI",
      "image": "golang:1.23-alpine",
      "timeout_seconds": 300,
      "source": {
        "provider": "gitlab",
        "repo": "plataforma/agente",
        "revision": "main"
      },
      "commands": [
        "pwd && ls -la /workspace",
        "CGO_ENABLED=0 go build -o app-bin ./cmd/agente",
        "sha256sum app-bin > app-bin.sha256"
      ],
      "paths": ["app-bin", "app-bin.sha256"]
    }
  ]
}
```

Na partida do step, `WallyWest.Sandbox.oci_runtime/0` procura `podman` (preferencial, compatível com operação rootless) e usa `docker` como segunda opção. O container OCI parte com a política abaixo. O campo `network` muda só a rede:

| Parâmetro do Container OCI | Finalidade Operacional e de Segurança |
| :--- | :--- |
| `--rm --name wally-oci-<job_id>` | Nome determinístico vinculado ao job para rastreamento e limpeza explícita. |
| `--network=none` | Padrão. Step sem `network`, ou com `network: "none"`, e sem `services`. Não sobe proxy. O checkout Git continua no host, antes do container. Step com `services` entra na rede interna `wally-svc-*` no lugar de `--network=none`. |
| `--cap-drop=ALL` | Remove todas as capabilities Linux dentro do container do step. |
| `--security-opt=no-new-privileges` | Bloqueia escalação de privilégio por binários `setuid`/`setgid` presentes na imagem convidada. |
| `--pids-limit=128` | Contém fork-bombs e vazamentos descontrolados de threads dentro do step. |
| `-v <workdir>:/workspace -w /workspace` | Monta o workspace isolado do job (com o código clonado, se houver `source`) e posiciona o diretório inicial em `/workspace`. |
| `-v <staging>:/wally-artifacts` + `WALLY_ARTIFACTS=/wally-artifacts` | Propaga artefatos gerados por estágios anteriores da mesma run para leitura imediata dentro do container. |

`network` só vale junto de `image`. Ausente ou `"none"` permanece sem rede. `"egress"` sobe, dentro do BEAM e só durante o step, um proxy HTTP CONNECT que morre no fim. O processo do container recebe `http_proxy`, `https_proxy`, `HTTP_PROXY`, `HTTPS_PROXY` e `ALL_PROXY` com um token aleatório daquele step em `Proxy-Authorization`. O token não entra no log. O proxy não escuta em `0.0.0.0`: Podman com `slirp4netns` usa `127.0.0.1` no host (`10.0.2.2` dentro do container); Docker ou Podman em bridge usam um IP dessa bridge. Se não houver bind alcançável fora da LAN, o step falha com `EGRESS_BIND_UNAVAILABLE` em vez de abrir o proxy. A allowlist é `WALLY_EGRESS_ALLOWLIST` (hosts separados por vírgula, sem esquema; exemplo `registry.npmjs.org,registry.npmmirror.com,hex.pm,repo.hex.pm,github.com,codeload.github.com`). Lista vazia não abre destino (`EGRESS_ALLOWLIST_EMPTY`). O host precisa ser exatamente o da lista, em minúsculas: `npmjs.org` não libera `evilnpmjs.org` nem `registry.npmjs.org`. IP só passa se estiver escrito na lista. Nome que resolve para endereço privado, link-local ou metadata (`169.254.169.254`) é recusado, exceto quando esse IP literal está na lista. `egress` sem `image`, ou um valor diferente de `none` e `egress`, responde `422`. Limite conhecido: quem ignorar `HTTPS_PROXY` ainda pode ter rota se a engine não isolar a bridge. Esta versão não aplica nftables.

Ao encerrar (por sucesso, falha, timeout ou cancelamento), o motor encerra o grupo de processos e executa `<runtime> stop -t 3 wally-oci-<job_id>` seguido de `<runtime> rm wally-oci-<job_id>`, arquivando em seguida todos os arquivos regulares declarados em `paths:` a partir do workspace para `WALLY_ARTIFACT_DIR`.

> [!IMPORTANT]
> O runtime OCI opera em modo **fail-closed**: se um step declarar `image:` em um host ou container onde nem `podman` nem `docker` estejam instalados e acessíveis, o job falha imediatamente com `status: "failed"` e `error: "IMAGE_RUNTIME_UNAVAILABLE"`. O motor **jamais** faz fallback silencioso para executar os comandos no host. Em implantações Docker Compose, habilite steps OCI em um único comando via `WALLY_DOCKER_HOST=tcp://wally-dind:2376 WALLY_DOCKER_TLS_VERIFY=1 docker compose --profile oci-dind up -d --build` (ou em VMs/bare-metal com Podman rootless + `systemd`, ou DooD com `WALLY_HOST_WORK_DIR`).

## Delegação de Node no Step com `runs_on`

Quando sua instância opera com múltiplos runners (por exemplo, `worker-node-a`, `worker-node-b` ou pools de GPU), você pode direcionar em qual classe de máquina cada step deve rodar abrindo a gaveta **`Opções avançadas do step`** no Inspector do Studio e preenchendo **Roteamento de Runner (`runs_on`)**, ou declarando o array `runs_on` diretamente no JSON.

![Roteamento de Runner runs_on no Inspector do Studio](/docs/img/studio-delegacao-node-runs-on.png "Inspector do Step #1 no Studio exibindo Roteamento de Runner runs_on com tags dedicated, node-a e badge de runner compatível online")

No Inspector visual, basta digitar até `16` tags separadas por vírgula (padrão `^[a-z0-9][a-z0-9._:-]{0,31}$`, como `dedicated, node-a`) ou clicar nos chips de tags anunciadas pela frota ativa; o Studio valida em tempo real quantos runners compatíveis estão online. Quando `runs_on` é declarado na raiz da pipeline, todos os steps herdam essa afinidade por padrão, mas qualquer step com `runs_on` próprio sobrescreve a regra da raiz naquele estágio. Steps sem `runs_on` (ou com `[]`) podem ser assumidos por qualquer runner online e preservam o mesmo `definition_hash` de pipelines legadas.
