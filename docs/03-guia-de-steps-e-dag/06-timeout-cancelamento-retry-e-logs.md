---
title: "Timeout, Cancelamento PGID, Retry e Logs Forenses"
slug: "timeout-cancelamento-retry-e-logs"
sidebar_position: 6
category: "guia-de-steps-e-dag"
order: 6
version: "0.9.0"
---

# Timeout, Cancelamento PGID, Retry e Logs Forenses

Em um runner single-node, deixar processos filhos órfãos após um timeout ou reescrever o banco inteiro a cada linha de `stdout` degrada rapidamente a máquina hospedeira. O Wally West trata o ciclo de execução e a coleta de logs com garantias determinísticas no nível do sistema operacional e do armazenamento local.

![Grafo DAG de execução e visualizador de logs forenses](/docs/img/execucoes-dag-e-logs-forenses.png "Inspeção de execução DAG em 3 estágios com logs numerados, duração e ações forenses")

## Timeout (`10..teto efetivo`) e Encerramento de Árvore por PGID

Todo step define `timeout_seconds` entre `10` e o teto efetivo (padrão `60`). Sem `WALLY_MAX_STEP_TIMEOUT`, ou com valor inválido, abaixo de `3600` ou acima de `86400`, o teto permanece `3600` e uma pipeline antiga com timeout `3600` continua válida; o operador pode subir o teto até `86400`, um step de `7200` só entra se o teto efetivo for `>= 7200`, e o campo opcional `max_log_bytes` (`>= 1024` e `<=` `WALLY_MAX_LOG_BYTES`) limita o log daquele job sem ultrapassar o teto global — para guardar `5 MiB`, suba o global para pelo menos `5242880` e declare o mesmo valor no step. Cada comando é iniciado por `WallyWest.Proc.run/3` via `Port.open({:spawn_executable, ...})`. No Erlang/OTP 27, o utilitário nativo `erl_child_setup` invoca `setsid(2)` no processo filho, fazendo o comando e todos os seus subprocessos netos (`npm`, compiladores, scripts paralelos) compartilharem um grupo de processos exclusivo (`PGID == SID == os_pid`), separado do `beam.smp`.

Quando o relógio monotônico atinge o `timeout_seconds`, quando o operador cancela o job ou quando o container recebe `SIGTERM`, `WallyWest.Proc` executa o protocolo de encerramento em duas fases:

1. Envia `SIGTERM` para o grupo negativo inteiro (`kill -TERM -<pgid>`, acionando `wally-step-helper kill -TERM <pgid>` caso o processo já tenha trocado para `uid 1001`) e aguarda drenagem por até `3000 ms` (`grace_ms`).
2. Varre `/proc/<pid>/stat` em intervalos de `20 ms` verificando se resta algum processo não-zumbi com `pgrp == pgid`. Havendo sobreviventes após a janela de graça, dispara `SIGKILL` (`kill -KILL -<pgid>`) e aguarda a confirmação da morte no `/proc`.

Somente depois que toda a árvore de processos desaparece do kernel é que `WallyWest.Job` devolve o slot para `WallyWest.Capacity`. Em caso de timeout, o job encerra com `status: "failed"`, `exit_code: 124` e a linha final `"timeout"` anexada ao log parcial capturado.

```bash
## Cancelar imediatamente um job queued ou running via API REST
curl -fsS -X POST "http://127.0.0.1:8390/api/v1/jobs/${JOB_ID}/cancel" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}"

## Cancelar a run inteira: todos os jobs ativos ou em gate
curl -fsS -X POST "http://127.0.0.1:8390/api/v1/runs/${RUN_ID}/cancel" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}"
```

> [!NOTE]
> Tentar cancelar um job já finalizado (`succeeded`, `failed` ou `cancelled`) retorna HTTP `409` com `{"error": "NOT_CANCELLABLE"}`. Durante um shutdown limpo do container (`docker compose stop`), jobs ainda em execução são encerrados por PGID e gravados no DETS com `status: "failed"` e `error: "INTERRUPTED"`.

## Concorrência por grupo

Sem o campo `concurrency`, dois runs da mesma pipeline continuam em paralelo. Com o campo, runs do mesmo `group` — inclusive de pipelines diferentes — compartilham a vaga. `group` é uma string literal de 1 a 80 caracteres (`A-Za-z0-9._/-`). A interpolação `${branch}` é aceita: o motor troca o marcador pela branch sanitizada da run antes de aplicar o grupo. `cancel_in_progress: true` cancela o run anterior do grupo com `error: SUPERSEDED_BY_NEWER_RUN`, pelo mesmo cancelamento de PGID de `POST /api/v1/jobs/:id/cancel`. `cancel_in_progress: false` (padrão quando o booleano vem ausente) deixa o run novo sem job até o grupo liberar. Um `PUT` que omite `concurrency` preserva o valor já gravado; `null` remove o grupo.

```json
"concurrency": {"group": "deploy-portal", "cancel_in_progress": true}
```

## Retentativa (`Retry`) e Histórico `superseded`

Quando um job termina em `failed` ou `cancelled`, você pode reexecutá-lo clicando em Reexecutar Step na tela `#/jobs` ou enviando `POST /api/v1/jobs/:id/retry`:

```bash
curl -fsS -X POST "http://127.0.0.1:8390/api/v1/jobs/${JOB_ID}/retry" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}"
```

Para preservar a trilha forense sem confundir o avaliador do DAG, o motor não apaga a tentativa falha: ele marca o job anterior com `superseded: true`, cria um novo job `queued` para o mesmo `trigger_id` e `step_key` e aciona `WallyWest.Dispatcher.step_finished/2`. Assim que a nova tentativa obtém `succeeded`, os steps dependentes no DAG avançam normalmente. Jobs já marcados como `superseded` ou ainda ativos rejeitam novas chamadas de retry com `409 NOT_RETRIABLE`.

Sem o campo `retry` o step não tenta de novo sozinho; com `"retry": {"max": 2, "on": ["exit_code", "timeout"]}` o motor reusa esse mesmo supersede, espera 1 s na primeira retentativa, 2 s na segunda e no máximo 4 s, e só marca a run `succeeded` quando a última tentativa passa.

## Streaming SSE em Tempo Real, Offset Incremental e Batching DETS

Execuções longas são acompanhadas com latência de milissegundos sem trafegar megabytes repetidos por polling: a console carrega resumos leves de jobs via `GET /api/v1/jobs?include_log=false` e mantém uma conexão Server-Sent Events autenticada (`Authorization: Bearer`) em `GET /api/v1/events`. A cada transição de estado de run ou job e a cada novo bloco de saída capturado pela porta Erlang, o motor notifica os clientes inscritos em memória.

No job aberto em inspeção, a leitura consome apenas os bytes inéditos por deslocamento em `GET /api/v1/jobs/:id/log?offset=<bytes>`, anexando o delta diretamente ao visualizador sem reconstruir o DOM nem interromper seleções de texto ativas:

```bash
## Assinar o stream SSE em tempo real (transições de jobs, runs e eventos de log)
curl -fsSN -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  http://127.0.0.1:8390/api/v1/events

## Ler fatia incremental do log a partir de um offset específico em bytes
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/jobs/${JOB_ID}/log?offset=0"
```

No armazenamento local, as linhas emitidas atualizam imediatamente a tabela `ETS` em memória, enquanto `WallyWest.Queue` marca o `job_id` em `dirty_jobs` e executa flush agrupado a cada `500 ms` (`WallyWest.Store.put_many/1` + `:dets.sync/1`), com flush síncrono imediato ao encerrar o job. Sem `max_log_bytes` no step, a saída acumulada continua truncada em `WALLY_MAX_LOG_BYTES` (padrão `1048576` bytes = `1 MiB`); com o campo, o job usa esse limite, nunca acima do global. `WallyWest.Queue.truncate_log/2` higieniza bytes inválidos, recua até o último caractere UTF-8 completo dentro do orçamento e anexa `\n[log truncado]`.

## Waterfall SVG, Cores ANSI SGR CSP-Safe e Terminal Forense

Na estação `#/jobs`, cada execução apresenta um diagrama **Waterfall SVG** proporcional às durações e instantes de partida de cada step, expondo visualmente o paralelismo efetivo e o caminho crítico da run. Logo abaixo, o terminal forense converte sequências de cores **ANSI SGR** de compiladores e frameworks de teste em classes CSS semânticas locais (zero atributos `style=` inline, preservando 100% da política `style-src 'self'` da CSP):

| Recurso na Estação `#/jobs` | Atalho / Comportamento |
| :--- | :--- |
| Waterfall SVG de etapas | Barras temporais proporcionais por step mostrando espera em fila e duração real de cada etapa da run. |
| Renderização ANSI SGR CSP-safe | Traduz códigos ANSI de cor/ênfase para classes CSS semânticas nos temas Claro e Escuro sem estilos inline. |
| Modo `Seguir final` | Rola automaticamente até a cauda do stream durante builds ao vivo e pausa se o operador inspecionar linhas anteriores. |
| Salto `1º erro` | Posiciona a visualização diretamente na primeira ocorrência de falha (`[erro]` ou diagnóstico de saída não-zero). |
| Busca instantânea no log | Pressione `/` ou digite na barra de filtro do terminal para isolar e destacar ocorrências por linha. |
| Leitura e exportação | Numeração de linhas, alternância de quebra automática (`wrap`), cópia integral e download `.log`. |
