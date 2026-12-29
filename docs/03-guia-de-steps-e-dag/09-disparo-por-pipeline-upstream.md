---
title: "Disparo de pipeline quando outra termina"
slug: "disparo-por-pipeline-upstream"
sidebar_position: 9
category: "guia-de-steps-e-dag"
order: 9
version: "0.9.0"
---

# Disparo de pipeline quando outra termina

Pipeline sem `on.pipeline` continua igual: webhook, agenda e disparo manual não criam run em outra pipeline.

A consumidora declara a origem no save usando o `id` canônico da pipeline upstream:

```json
"on": {"pipeline": {"id": "0f4c2e9a1b7d4e3f8a1029384756abcd", "status": "success"}}
```

`on.pipeline.id` aceita apenas o `id` canônico da pipeline de origem (o `name` não é aceito para evitar colisão ou sequestro por renomeação). Origem inexistente responde `422 UNKNOWN_UPSTREAM`. Ao criar ou atualizar uma pipeline com `on.pipeline`, o autor também precisa ter permissão `operate` sobre a pipeline de origem: sem `read` na origem a API responde `422 UNKNOWN_UPSTREAM`; com `read` mas sem `operate`, responde `403 FORBIDDEN`. Nesta versão `status` só aceita `success` (`422` para qualquer outro valor), e `on` que já declara `push`, `merge_request` ou `tag` continua válido junto com `pipeline`.

Quando um run da origem termina `succeeded`, o motor cria a run da consumidora com a mesma `revision`/SHA do run pai, grava `upstream_trigger_id` e `upstream_pipeline_id` e propaga a identidade `triggered_by` original para a run filha. Dessa forma, gates downstream com `forbid_trigger_author: true` continuam impedindo que o autor do disparo upstream aprove sua própria cadeia. Run da origem `failed` ou `cancelled` não dispara a consumidora.

O save recusa ciclo (`A` dispara `B` e `B` dispara `A`, ou `A` dispara `A`) com `422` e código `PIPELINE_CYCLE`. Cadeias lineares são permitidas até o teto de profundidade `8` (`PIPELINE_TOO_DEEP`).

O disparo filho não segura a conclusão do run pai. Se o filho falhar ao nascer, o motor registra a falha e o status do pai permanece `succeeded`.
