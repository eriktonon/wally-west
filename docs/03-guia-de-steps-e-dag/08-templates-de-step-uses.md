---
title: "Templates de step com uses nome@versao"
slug: "templates-de-step-uses"
sidebar_position: 8
category: "guia-de-steps-e-dag"
order: 8
version: "0.9.0"
---

# Templates de step com uses nome@versao

O template mora no Wally West, não no repositório da aplicação. `POST /api/v1/templates` grava `{name, version, steps}` em `templates.json` no diretório de dados, fora do DETS de pipelines. `name` segue `^[a-z][a-z0-9-]{0,63}$` e `version` é inteiro `>= 1`. A versão publicada é imutável: novo POST da mesma versão responde `409`.

`GET /api/v1/templates` lista nome e versões. `GET /api/v1/templates/:name/:version` devolve o corpo.

Um step da pipeline pode declarar `uses: "node-ci@1"` e omitir `commands` (mantendo `key` e `name` obrigatórios no step invocador). Step sem `uses` continua igual e exige comando, salvo gate. `uses` desconhecido responde `422` no save da pipeline. No disparo o step é expandido com os steps da versão pinada. Pipeline que aponta para `@1` não muda quando `@2` é publicado.

`with` substitui `${{ with.script }}` só em `commands`. Placeholder sem valor recusa o save e o disparo, sem criar run pela metade. A expansão recusa ciclo e o teto de 64 steps. Publicar template gera evento de auditoria sem segredo. O Studio mostra `uses` no card do step.

> [!TIP]
> Para novos blocos reutilizáveis, prefira **Step Actions Tipados** (`POST /api/v1/plugins`, além dos 6 Step Actions built-in da `v0.7.0`), que validam tipos, `choices` e regex em `with` e injetam apenas variáveis de ambiente `$WALLY_INPUT_*` sem interpolação textual `${{` no shell. Consulte o guia [Marketplace de Pipelines e Step Actions Tipados (`13-marketplace-e-step-actions.md`)](#/docs/marketplace-e-step-actions).

## Publicação e Uso via API REST

```bash
## 1. Publicar a versão imutável node-ci@1 no catálogo local
curl -fsS -X POST http://127.0.0.1:8390/api/v1/templates \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "node-ci",
    "version": 1,
    "steps": [
      {
        "key": "executar",
        "name": "Executar Script Padronizado",
        "commands": ["node --version", "${{ with.script }}"]
      }
    ]
  }'

## 2. Criar uma pipeline invocando uses: "node-ci@1" (key e name permanecem obrigatórios)
curl -fsS -X POST http://127.0.0.1:8390/api/v1/pipelines \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "servico-com-template",
    "steps": [
      {
        "key": "ci-padrao",
        "name": "Validar com Template Node",
        "uses": "node-ci@1",
        "with": {
          "script": "npm --version && echo template_ok"
        }
      }
    ]
  }'
```
