---
title: "Propagação Segura de Artefatos entre Steps"
slug: "artefatos-entre-steps"
sidebar_position: 5
category: "guia-de-steps-e-dag"
order: 5
version: "0.9.0"
---

# Propagação Segura de Artefatos entre Steps

Como cada step roda em seu próprio diretório temporário isolado e descartável, arquivos gerados em um estágio não ficam visíveis automaticamente para os estágios seguintes. Para compartilhar binários, pacotes `.tar.gz` ou relatórios de build ao longo da mesma run (tanto entre steps shell `wally-step` quanto entre steps isolados em containers OCI `image:`), declare o array `paths` no step produtor e consuma os arquivos via variável `$WALLY_ARTIFACTS` nos steps posteriores.

![Propagação de artefatos entre steps via paths](/docs/img/studio-step-artefatos-paths.png "Declaração de paths no step produtor e leitura via $WALLY_ARTIFACTS no estágio seguinte")

## Persistência em `WALLY_ARTIFACT_DIR` e Leitura em `$WALLY_ARTIFACTS`

No step produtor, liste em `paths` os caminhos relativos aos arquivos gerados dentro do diretório de trabalho daquele step (ou dentro de `/workspace` quando o step utiliza `image:`). Quando a execução do step termina sem cancelamento, `WallyWest.Sandbox.archive/3` copia cada arquivo regular validado para o diretório persistente configurado por `WALLY_ARTIFACT_DIR` (quando omitida, o motor utiliza `<dir_do_dets>/artifacts`, que na imagem oficial corresponde a `/app/tmp/artifacts` dentro do volume `wally_west_data`), organizado por execução e pela chave (`key`) do step produtor:

`$WALLY_ARTIFACTS/<step_key>/<nome_do_arquivo>`

Antes de iniciar qualquer step subsequente da mesma run (`trigger_id`), o motor cria uma área de staging exclusiva para o novo job, popula nela uma cópia somente de arquivos regulares da árvore de artefatos acumulada da run e injeta o caminho desse staging na variável de ambiente `WALLY_ARTIFACTS`.

> [!IMPORTANT]
> O arquivamento armazena cada item sob `Path.basename(caminho_relativo)` dentro da pasta do `step_key` produtor. Se o step `build-nextjs` declarar `"paths": ["dist/portal_bundle.tar.gz"]`, os estágios seguintes lerão o arquivo em `"$WALLY_ARTIFACTS/build-nextjs/portal_bundle.tar.gz"`.

## Interoperabilidade de Artefatos em Steps OCI (`image:`)

Pipelines híbridas podem combinar livremente steps em containers OCI (`image:`) e steps shell locais (`wally-step`) no mesmo grafo DAG sem etapas extras de upload:

| Modo do Step | Montagem do Workspace | Caminho de `$WALLY_ARTIFACTS` | Coleta de `paths:` no Encerramento |
| :--- | :--- | :--- | :--- |
| `exec` (`image` omitido) | Diretório efêmero no host (`/tmp/wally-work-*`) | Staging local `/tmp/wally-step-art-*` | Verifica `File.lstat` no diretório efêmero e arquiva em `WALLY_ARTIFACT_DIR`. |
| `oci` (`image:` definido) | Bind-mount `-v <workdir>:/workspace -w /workspace` | Bind-mount `-v <staging>:/wally-artifacts` (`WALLY_ARTIFACTS=/wally-artifacts`) | Após `<runtime> stop` e `rm`, audita `File.lstat` no `<workdir>` do host e arquiva em `WALLY_ARTIFACT_DIR`. |

Como a inspeção `File.lstat/1` ocorre no host após o encerramento do container OCI, mesmo que um processo dentro da imagem convidada crie um link simbólico em `/workspace/falso.bin -> /etc/passwd`, o motor recusa o symlink sem segui-lo e preserva intacto o isolamento do host.

## Listagem e Download HTTP Autenticado de Artefatos

Além da propagação interna entre steps via `$WALLY_ARTIFACTS`, todo arquivo arquivado por um job fica disponível para inspeção e download direto na estação `#/jobs` (seção de artefatos do painel forense, com tamanho formatado e ação de download) e pelos endpoints autenticados da API `/api/v1`:

```bash
## 1. Listar metadados dos artefatos arquivados por um job específico
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/jobs/${JOB_ID}/artifacts"

## 2. Baixar um artefato específico com validação anti-symlink e Content-Disposition
curl -fsSL -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -o portal_bundle.tar.gz \
  "http://127.0.0.1:8390/api/v1/jobs/${JOB_ID}/artifacts/portal_bundle.tar.gz"
```

A rota `GET /api/v1/jobs/:id/artifacts/:filename` rejeita segmentos contendo `..` ou separadores de diretório, confirma via `File.lstat/1` que o destino em `WALLY_ARTIFACT_DIR` é um arquivo `:regular` (nunca symlink) e transmite o conteúdo com `Content-Disposition: attachment`, `X-Content-Type-Options: nosniff` e `X-Wally-Sha256`. Sem variáveis S3 o byte vem do disco. Com `WALLY_ARTIFACT_S3_ENDPOINT`, bucket e credenciais, a mesma rota busca o objeto se o disco não tiver o arquivo.

## Validação Anti-Symlink Segmento a Segmento

Um step não pode usar `paths` para exfiltrar arquivos fora da sua árvore de trabalho (como `/app/tmp/wally-west.dets`). Essa defesa combina validação contratual na API com verificação física `File.lstat/1` no disco:

| Camada de Defesa | Verificação Executada |
| :--- | :--- |
| Contrato (`WallyWest.Contract.paths_ok/1`) | Bloqueia com `422 INVALID_PATH` strings vazias, caminhos absolutos iniciados por `/` e qualquer segmento contendo `..`. |
| Resolução de Raiz (`safe_regular_source/2`) | Expande o caminho candidato contra o diretório do step e exige prefixo estrito `root <> "/"`. |
| Travessia `File.lstat` (`verify_lstat_segments/2`) | Inspeciona cada diretório intermediário com `File.lstat/1` exigindo `type: :directory` e a folha final exigindo `type: :regular`. Qualquer link simbólico (`:symlink`), FIFO ou device é recusado sem ser seguido. |
| Cópia de Staging (`copy_regular_tree/3`) | Limita a profundidade da árvore a `8` níveis e ignora entradas não-regulares ao montar `$WALLY_ARTIFACTS`. |

Quando um arquivo listado em `paths` existe e passa na auditoria `lstat`, o log do step registra `[artefato] <caminho> arquivado (<bytes> B)`. Se o arquivo não foi gerado ou apontava para um symlink, o log registra `[artefato] <caminho> nao encontrado` sem corromper o repositório da run.

## Caso Real Homologado: Empacotamento Next.js SSG (`27,9 MiB`)

Na homologação real de um portal estático em Next.js 14 + Contentlayer (`128` páginas SSG), a pipeline `web-portal-build` encadeia três estágios para clonar, compilar (em modo `exec` local ou isolado com `"image": "node:22-alpine"`) e auditar criptograficamente o pacote gerado:

```json
{
  "name": "web-portal-build",
  "branches": ["main"],
  "steps": [
    {
      "key": "audit-source",
      "name": "Auditar Revisão Git",
      "timeout_seconds": 60,
      "source": {
        "provider": "gitlab",
        "repo": "acme/web-portal",
        "revision": "main"
      },
      "commands": [
        "git rev-parse HEAD > commit.txt",
        "cat commit.txt"
      ],
      "paths": ["commit.txt"]
    },
    {
      "key": "build-nextjs",
      "name": "Build Next.js 14 SSG",
      "needs": ["audit-source"],
      "timeout_seconds": 600,
      "source": {
        "provider": "gitlab",
        "repo": "acme/web-portal",
        "revision": "main"
      },
      "commands": [
        "npm ci --no-audit --no-fund",
        "npm run build",
        "tar -czf portal_bundle.tar.gz .next public package.json"
      ],
      "paths": ["portal_bundle.tar.gz"]
    },
    {
      "key": "verify-bundle",
      "name": "Verificar Integridade do Bundle",
      "needs": ["build-nextjs"],
      "timeout_seconds": 60,
      "commands": [
        "BUNDLE=\"$WALLY_ARTIFACTS/build-nextjs/portal_bundle.tar.gz\"",
        "test -s \"$BUNDLE\"",
        "sha256sum \"$BUNDLE\"",
        "tar -tzf \"$BUNDLE\" .next/BUILD_ID"
      ]
    }
  ]
}
```

> [!NOTE]
> Os artefatos em `WALLY_ARTIFACT_DIR` permanecem vinculados ao `trigger_id` da run e acompanham o ciclo de vida do armazenamento: são removidos automaticamente quando a política de retenção (`WALLY_RETENTION_RUNS` ou `WALLY_RETENTION_DAYS`) poda runs antigas ou quando a pipeline é excluída via `DELETE /api/v1/pipelines/:id`.
