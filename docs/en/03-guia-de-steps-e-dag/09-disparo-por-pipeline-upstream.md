---
title: "Start a pipeline when another one finishes"
slug: "disparo-por-pipeline-upstream"
sidebar_position: 9
category: "guia-de-steps-e-dag"
order: 9
version: "0.9.0"
---

# Start a pipeline when another one finishes

A pipeline without `on.pipeline` stays the same: a webhook, a schedule and a manual trigger do not create a run on another pipeline.

The consumer declares the source on save, using the canonical `id` of the upstream pipeline:

```json
"on": {"pipeline": {"id": "0f4c2e9a1b7d4e3f8a1029384756abcd", "status": "success"}}
```

`on.pipeline.id` accepts only the canonical `id` of the source pipeline (the `name` is rejected to avoid collisions or takeover by renaming). A missing source returns `422 UNKNOWN_UPSTREAM`. When creating or updating a pipeline with `on.pipeline`, the author also needs `operate` permission on the source pipeline: without `read` on the source the API returns `422 UNKNOWN_UPSTREAM`; with `read` but without `operate`, it returns `403 FORBIDDEN`. In this version `status` accepts only `success` (`422` for any other value), and an `on` block that already declares `push`, `merge_request` or `tag` remains valid together with `pipeline`.

When a source run finishes as `succeeded`, the engine creates the consumer run with the same `revision`/SHA as the parent run, stores `upstream_trigger_id` and `upstream_pipeline_id`, and copies the original `triggered_by` identity onto the child run. Downstream gates with `forbid_trigger_author: true` therefore still prevent the upstream trigger author from approving their own chain. A source run that is `failed` or `cancelled` does not start the consumer.

Save rejects a cycle (`A` starts `B` and `B` starts `A`, or `A` starts `A`) with `422` and code `PIPELINE_CYCLE`. Linear chains are allowed up to depth `8` (`PIPELINE_TOO_DEEP`).

The child trigger does not hold the parent run open. If the child fails to start, the engine records the failure and the parent status stays `succeeded`.
