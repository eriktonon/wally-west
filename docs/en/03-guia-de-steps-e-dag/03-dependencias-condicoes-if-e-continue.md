---
title: "DAG Dependencies, if Conditions and continue_on_error"
slug: "dependencias-condicoes-if-e-continue"
sidebar_position: 3
category: "guia-de-steps-e-dag"
order: 3
version: "0.9.0"
---

# DAG Dependencies, if Conditions and continue_on_error

Wally West models each pipeline as a directed acyclic graph (DAG). It does not impose global stages that make every job wait for the slowest job in a column. Each step lists its own predecessors in `needs`, so the same workflow can combine sequential execution, parallel fan-out and fan-in.

![DAG dependencies, an if condition and continue_on_error](/docs/img/en-studio-step-condicional-if.png "Modeling parallel stages, if conditions and failure tolerance")

## Modeling Sequences, Fan-Out and Fan-In with `needs`

In Studio (`#/pipelines/new`), the DAG board uses compact cards and curved SVG connectors to keep graphs of up to `64` steps readable. Edit dependencies in the filterable `needs` selector (the `"This step waits for"` section) in the **Step Inspector**. Steps with `needs: []` start in parallel as soon as slots become available in `WallyWest.Capacity`.

The Inspector's `needs` selector checks graph reachability in real time. It prevents you from selecting the current step or any of its direct or indirect descendants, so you cannot accidentally create a cycle in the UI before submitting the graph to the API.

In this diamond-shaped graph, lint and unit tests run in parallel after an initial environment check. Both feed into a single packaging step. A separate notification step handles test failures:

```mermaid
flowchart LR
    Prep["prep (Validate Environment)"] --> Lint["lint (continue_on_error: true)"]
    Prep --> Unit["unit (Unit Tests)"]
    Lint -->|"if: success"| Package["package (Create Package)"]
    Unit -->|"if: success"| Package
    Unit -->|"if: failure"| Diag["collect-diagnostics (Collect Diagnostics)"]
```

```json
{
  "name": "diamond-ci",
  "steps": [
    {
      "key": "prep",
      "name": "Validate Environment",
      "commands": ["node --version"]
    },
    {
      "key": "lint",
      "name": "Static Analysis",
      "needs": ["prep"],
      "continue_on_error": true,
      "commands": ["npm run lint"]
    },
    {
      "key": "unit",
      "name": "Unit Tests",
      "needs": ["prep"],
      "commands": ["npm test"]
    },
    {
      "key": "package",
      "name": "Create Package",
      "needs": ["lint", "unit"],
      "if": "success",
      "commands": ["tar -czf bundle.tar.gz dist/"]
    },
    {
      "key": "collect-diagnostics",
      "name": "Collect Diagnostics",
      "needs": ["unit"],
      "if": "failure",
      "commands": ["echo unit test failure detected"]
    }
  ]
}
```

## How `if` and `continue_on_error` Work

Whenever a job finishes, `WallyWest.Dispatcher` divides the completed steps in that run into two disjoint sets (`done` and `failed`) and evaluates pending steps based on `if` and `continue_on_error`:

| Step setting | Dispatcher rule |
| :--- | :--- |
| `if: "success"` (default) | Runs only when **all** predecessors listed in `needs` belong to `done` (`succeeded` or `failed` with `continue_on_error: true`). |
| `if: "failure"` | Requires a nonempty `needs` list. Runs as soon as **at least one** predecessor in `needs` enters `failed` (a failure without `continue_on_error`). |
| `if: "always"` | Runs when **all** predecessors in `needs` have finished, whether they belong to `done` or `failed`. |
| `continue_on_error: true` | If this step fails (`exit_code != 0`), the job still records `status: "failed"` for traceability. The Dispatcher puts the step in `done` so it does not block the run or dependents with `if: "success"`. |

## Topological Validation with Kahn's Algorithm

Every pipeline must pass `WallyWest.Dag.validate/1` before the engine stores it. The validator uses Kahn's in-degree-based topological sort and recursively calculates the maximum depth. It rejects invalid graphs with HTTP `422` before writing to ETS/DETS:

| HTTP `422` error code | Structural cause |
| :--- | :--- |
| `DAG_EMPTY` | The submitted `steps` array is empty (`[]`). |
| `DAG_TOO_MANY_STEPS` | The pipeline exceeds the limit of `64` steps per graph. |
| `DAG_TOO_DEEP` | A dependency chain is more than `16` levels deep. |
| `DUPLICATE_STEP_KEY` | Two or more steps share the same `key`. |
| `DAG_UNKNOWN_DEPENDENCY` | An entry in `needs` references a `key` that does not exist in the pipeline. |
| `DAG_CYCLE_DETECTED` | A dependency forms a direct (`a -> a`) or indirect (`a -> b -> c -> a`) cycle. |

> [!NOTE]
> If a step's dependencies finish without satisfying its `if` condition, the step can never become eligible. Examples include an `if: "failure"` step after all predecessors succeed or an `if: "success"` step after a blocking failure. `WallyWest.Run` treats the node as `skipped` and can mark the run as `settled` without queuing an unnecessary job.
