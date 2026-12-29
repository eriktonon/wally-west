---
title: "Gates de Aprovação Manual no Fluxo DAG"
slug: "gate-aprovacao-manual"
sidebar_position: 4
category: "guia-de-steps-e-dag"
order: 4
version: "0.9.0"
---

# Gates de Aprovação Manual no Fluxo DAG

Fluxos de publicação e mudanças sensíveis frequentemente exigem conferência humana após a compilação dos artefatos e antes do estágio final de entrega. No Wally West, qualquer nó do DAG pode atuar como ponto de parada obrigatória declarando `"approval": true` ou um objeto de política, sem ocupar slots de CPU enquanto aguarda a decisão do operador.

![Step de gate de aprovação manual](/docs/img/studio-step-gate-aprovacao.png "Configuração e operação do gate de aprovação manual no fluxo DAG")

## Como Declarar um Step de Gate

No Inspector do Studio (`#/pipelines/new`), ative a chave Gate de Aprovação Manual no step desejado. Quando `approval` é `true`, o validador `WallyWest.Contract` descarta qualquer lista de `commands` (normalizando-a para `[]`) e marca o nó com `kind: "gate"`. O mesmo vale para o objeto aditivo.

`approval: true` e `approval: false` mantêm o comportamento atual. Pipeline viva com `true` continua aprovável por qualquer papel que já opera runs.

```json
"approval": {
  "roles": ["wally:release"],
  "forbid_trigger_author": true,
  "timeout_minutes": 120
}
```

O objeto implica gate. `roles` vazio ou ausente aceita qualquer aprovador que já pode operar runs. Com `roles` preenchido, o aprovador precisa de pelo menos um desses papéis Salus; sem o papel a API responde `403`. `forbid_trigger_author: true` recusa com `403` o usuário autenticado que disparou o run. A identidade vem da sessão ou do token, não do campo livre Operador da UI. `timeout_minutes` aceita inteiro de `1` a `10080`. Ausente, o gate não expira.

```json
{
  "name": "entrega-controlada",
  "steps": [
    {
      "key": "build-bundle",
      "name": "Gerar Bundle Estático",
      "timeout_seconds": 300,
      "commands": [
        "mkdir -p out && echo versao-1 > out/release.txt",
        "tar -czf release.tar.gz out/"
      ],
      "paths": ["release.tar.gz"]
    },
    {
      "key": "autorizar-publicacao",
      "name": "Aprovação do Operador",
      "needs": ["build-bundle"],
      "approval": true
    },
    {
      "key": "publicar",
      "name": "Validar e Entregar",
      "needs": ["autorizar-publicacao"],
      "timeout_seconds": 120,
      "commands": [
        "ls -lh \"$WALLY_ARTIFACTS/build-bundle/release.tar.gz\""
      ]
    }
  ]
}
```

## Ciclo de Vida `waiting_approval` e Uso Zero de Slots

Assim que todos os predecessores listados em `needs` do gate são concluídos com sucesso, `WallyWest.Queue.build_job/3` insere o job do gate diretamente com `status: "waiting_approval"` (em vez de `"queued"`).

Como `WallyWest.Dispatcher.pump/0` reclama da fila apenas jobs em estado `"queued"`, um gate estacionado em `"waiting_approval"` consome **zero** vagas de `WallyWest.Capacity` e não abre subprocessos no sistema operacional. A run inteira passa a exibir status derivado `"waiting_approval"` na console, e o estado sobrevive intacto a reinicializações do container porque o registro já está sincronizado no DETS.

Quando o objeto declara `timeout_minutes`, o job grava `approval_expires_at`. O Dispatcher confere o prazo no próprio processo, sem depender da UI. Restart não zera o instante persistido. Ao vencer, o job fica `failed` com `error: "GATE_EXPIRED"` e os steps com `if: failure` seguem a mesma regra já usada por `GATE_REJECTED`. A console mostra o prazo na barra do gate quando o campo existe.

```mermaid
sequenceDiagram
    participant Disp as WallyWest.Dispatcher
    participant Queue as WallyWest.Queue (Gate)
    participant Op as Operador (Console ou API)
    participant Next as Dependentes (if: success / failure / always)

    Disp->>Queue: Predecessores concluídos (status = waiting_approval, 0 slots)
    Queue-->>Op: Exibe gate pendente em #/jobs
    alt Aprovação auditada
        Op->>Queue: POST /api/v1/jobs/:id/approve (actor + note)
        Queue->>Queue: Grava status = succeeded + trilha actor/note no DETS
        Queue->>Disp: step_finished(pipeline_id, trigger_id)
        Disp->>Next: Despacha steps com if: success e if: always
    else Rejeição auditada
        Op->>Queue: POST /api/v1/jobs/:id/reject (actor + note)
        Queue->>Queue: Grava status = failed, error = GATE_REJECTED + actor/note
        Queue->>Disp: step_finished(pipeline_id, trigger_id)
        Disp->>Next: Bloqueia if: success e despacha if: failure / if: always
    end
```

> [!TIP]
> Você pode posicionar múltiplos steps dependentes atrás de um único gate (`fan-out` pós-aprovação). Quando o gate for aprovado, todos os estágios seguintes serão enfileirados simultaneamente pelo Dispatcher.

## Aprovação e Rejeição Auditadas (`actor` e `note`)

Na estação `#/jobs`, runs paradas em `waiting_approval` exibem os controles **Aprovar gate** e **Rejeitar gate** na barra de deliberação do gate, acompanhados dos campos opcionais de operador (`actor`) e nota / GMUD (`note`), gravados de forma permanente no registro do job e no log auditável do DETS.

Para integrar aprovações ou rejeições auditadas a partir de scripts operacionais ou automações de governança:

```bash
## 1. Localizar o job_id estacionado em waiting_approval
JOB_ID="$(curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/jobs?include_log=false" | \
  jq -r '.data[] | select(.status == "waiting_approval") | .id' | head -n 1)"

## 2A. Aprovar o gate registrando operador e justificativa
curl -fsS -X POST "http://127.0.0.1:8390/api/v1/jobs/${JOB_ID}/approve" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "actor": "sre.plantao",
    "note": "Janela GMUD-2048 validada sem regressão"
  }'

## 2B. Ou rejeitar formalmente o gate (status=failed, error=GATE_REJECTED)
curl -fsS -X POST "http://127.0.0.1:8390/api/v1/jobs/${JOB_ID}/reject" \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "actor": "appsec.revisor",
    "note": "Reprovado na revisão de conformidade do pacote"
  }'
```

Ao aprovar, `WallyWest.Queue` grava `status: "succeeded"`, persiste `actor`, `note` e `finished_at` com `flush` síncrono no DETS e aciona `WallyWest.Dispatcher.step_finished/2` para despachar os steps dependentes (`if: "success"` e `if: "always"`).

Ao rejeitar via `POST /api/v1/jobs/:id/reject`, o gate encerra com `status: "failed"` e `error: "GATE_REJECTED"` (distinto de um cancelamento operacional `cancelled`). Como o gate entra no conjunto `failed` da run, todos os steps posteriores de publicação (`if: "success"`) são automaticamente bloqueados (`skipped`), enquanto eventuais steps de rollback, limpeza ou alerta configurados com `if: "failure"` ou `if: "always"` são disparados imediatamente pelo Dispatcher.

> [!WARNING]
> Chamar `/approve` ou `/reject` em um job cujo estado atual não seja `"waiting_approval"` retorna HTTP `409` com `{"error": "NOT_APPROVABLE"}`. Papel fora da lista ou autor do disparo com `forbid_trigger_author` retorna HTTP `403` com `{"error": "FORBIDDEN"}`.
