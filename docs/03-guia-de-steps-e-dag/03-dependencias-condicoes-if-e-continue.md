---
title: "Dependências DAG, Condições if e continue_on_error"
slug: "dependencias-condicoes-if-e-continue"
sidebar_position: 3
category: "guia-de-steps-e-dag"
order: 3
version: "0.9.0"
---

# Dependências DAG, Condições if e continue_on_error

O Wally West modela cada pipeline como um grafo acíclico direcionado (DAG) real, sem impor estágios globais rígidos onde todos os jobs precisam esperar pelo job mais lento de uma coluna inteira. Cada step declara individualmente de quais predecessores depende através da lista `needs`, permitindo topologias sequenciais, paralelismo fan-out e convergência fan-in no mesmo fluxo.

![Dependências DAG, condição if e continue_on_error](/docs/img/studio-step-condicional-if.png "Modelagem de estágios paralelos, condições if e tolerância a falha")

## Modelando Sequências e Fan-Out / Fan-In com `needs`

No Studio (`#/pipelines/new`), os cartões do quadro DAG mantêm layout compacto conectado por curvas SVG para escalar com legibilidade até `64` steps, enquanto a edição de dependências fica centralizada no seletor filtrável de `needs` (seção `"Este step espera"`) dentro do **Inspector do Step**. Steps com `needs: []` iniciam imediatamente em paralelo assim que houver slots livres em `WallyWest.Capacity`.

Para evitar grafos inválidos durante a modelagem visual, o seletor de `needs` do Inspector analisa a alcançabilidade topológica em tempo real e bloqueia preventivamente a seleção do próprio step ou de qualquer step descendente direto ou transitivo, impedindo a criação acidental de ciclos na interface antes mesmo do envio à API.

Considere uma topologia diamante onde o código passa por lint e testes unitários em paralelo após uma verificação inicial, convergindo em um único empacotamento final além de uma etapa de notificação em caso de falha:

```mermaid
flowchart LR
    Prep["prep (Validar Ambiente)"] --> Lint["lint (continue_on_error: true)"]
    Prep --> Unit["unit (Testes Unitários)"]
    Lint -->|"if: success"| Package["package (Gerar Pacote)"]
    Unit -->|"if: success"| Package
    Unit -->|"if: failure"| Diag["diagnostico-falha (Coletar Diagnóstico)"]
```

```json
{
  "name": "diamante-ci",
  "steps": [
    {
      "key": "prep",
      "name": "Validar Ambiente",
      "commands": ["node --version"]
    },
    {
      "key": "lint",
      "name": "Análise Estática",
      "needs": ["prep"],
      "continue_on_error": true,
      "commands": ["npm run lint"]
    },
    {
      "key": "unit",
      "name": "Testes Unitários",
      "needs": ["prep"],
      "commands": ["npm test"]
    },
    {
      "key": "package",
      "name": "Gerar Pacote",
      "needs": ["lint", "unit"],
      "if": "success",
      "commands": ["tar -czf pacote.tar.gz dist/"]
    },
    {
      "key": "diagnostico-falha",
      "name": "Coletar Diagnóstico",
      "needs": ["unit"],
      "if": "failure",
      "commands": ["echo falha detectada nos testes unitários"]
    }
  ]
}
```

## Semântica de `if` e `continue_on_error`

A cada conclusão de job, `WallyWest.Dispatcher` classifica todos os steps já encerrados daquela run em dois conjuntos disjuntos (`done` e `failed`) e avalia os candidatos pendentes segundo a combinação de `if` e `continue_on_error`:

| Configuração no Step | Regra Exata de Disparo no Dispatcher |
| :--- | :--- |
| `if: "success"` (padrão) | Executa somente quando **todos** os predecessores listados em `needs` pertencem ao conjunto `done` (`succeeded` ou `failed` com `continue_on_error: true`). |
| `if: "failure"` | Exige `needs` não-vazio e executa assim que **ao menos um** predecessor listado em `needs` entra no conjunto `failed` (falha real sem `continue_on_error`). |
| `if: "always"` | Executa quando **todos** os predecessores em `needs` terminaram sua execução, independentemente de terem entrado em `done` ou `failed`. |
| `continue_on_error: true` | Se este step falhar (`exit_code != 0`), seu job registra `status: "failed"` para rastreabilidade, mas o Dispatcher o promove ao conjunto `done`, evitando bloquear a run e liberando dependentes `if: "success"`. |

## Validação Topológica por Algoritmo de Kahn

Nenhuma pipeline entra no armazenamento sem passar por `WallyWest.Dag.validate/1`. O validador aplica ordenação topológica de Kahn por grau de entrada e cálculo recursivo de profundidade máxima, recusando grafos inválidos com HTTP `422` antes de gravar no ETS/DETS:

| Código de Erro HTTP `422` | Causa Estrutural Detectada |
| :--- | :--- |
| `DAG_EMPTY` | O array `steps` foi enviado vazio (`[]`). |
| `DAG_TOO_MANY_STEPS` | A pipeline excede o limite de `64` steps por grafo. |
| `DAG_TOO_DEEP` | Existe um caminho encadeado de dependências superior a `16` níveis. |
| `DUPLICATE_STEP_KEY` | Dois ou mais steps compartilham o mesmo identificador `key`. |
| `DAG_UNKNOWN_DEPENDENCY` | Um item de `needs` referencia um `key` inexistente na pipeline. |
| `DAG_CYCLE_DETECTED` | Há dependência circular direta (`a -> a`) ou transitiva (`a -> b -> c -> a`). |

> [!NOTE]
> Quando um step nunca se torna elegível porque suas dependências já encerraram sem satisfazer sua condição `if` (por exemplo, um step `if: "failure"` em uma run onde todos os predecessores tiveram sucesso, ou um step `if: "success"` após falha bloqueante), `WallyWest.Run` classifica esse nó logicamente como pulado (`skipped`) e considera a run liquidada (`settled`) sem enfileirar job desnecessário.
