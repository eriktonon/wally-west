---
title: "Checking Out Code with SCM Connectors"
slug: "step-checkout-scm"
sidebar_position: 2
category: "guia-de-steps-e-dag"
order: 2
version: "0.9.0"
---

# Checking Out Code with SCM Connectors

Any pipeline step can check out source code from a remote Git repository before running shell commands. When you declare a `source` block in a step, Wally West retrieves the provider credentials from the `AES-256-GCM` vault, performs a shallow clone (`--depth 1`) of the requested revision and sets the working tree as the current directory.

![Configuring SCM checkout in the Step Inspector](/docs/img/en-studio-step-checkout-scm.png "Selecting an SCM connector, repository and branch, tag or commit in the Inspector")

## Configuring the Step's `source` Block

In Pipeline Studio (`#/pipelines/new`), select the step and expand the **`Advanced step options`** drawer inside the Step Inspector. Under **SCM connector (optional source)**, choose one of the four supported providers (`gitlab`, `github`, `azuredevops` or `bitbucket`), enter the **SCM repository** path (`organization/project`, with an optional `.git` suffix), and specify the target revision under **Branch / tag / commit** (branch name, tag or full commit SHA). To configure pipeline-level branch filters or schedules, expand the **`Triggers, Schedule & Webhooks`** drawer.

> [!NOTE]
> For security and reproducibility, `WallyWest.Scm.revision_ok?/1` rejects the literal value `"HEAD"` and strings containing `".."` with `422 INVALID_SOURCE`. Specify a branch (such as `"main"`), tag (`"v0.1.0"`) or hexadecimal commit hash explicitly.

Here is a complete pipeline with authenticated checkout, a branch filter for webhooks and a recurring schedule:

```json
{
  "name": "corporate-portal-build",
  "branches": ["main", "release/v1"],
  "every_seconds": 3600,
  "steps": [
    {
      "key": "audit-and-build",
      "name": "Clone and Build the Portal",
      "timeout_seconds": 300,
      "source": {
        "provider": "gitlab",
        "repo": "platform/web-portal",
        "revision": "main"
      },
      "commands": [
        "git rev-parse --short HEAD",
        "npm ci --no-audit --no-fund",
        "npm run build"
      ]
    }
  ]
}
```

## How Checkout Protects the SCM Token

`WallyWest.Scm.materialize/2` never embeds tokens in the HTTPS URL (`https://token@host/...` is prohibited) or writes credentials to `.git/config` on disk. Instead, the engine runs four Git commands in a fixed sequence (`git init --quiet`, `git remote add origin`, `git fetch --depth 1 origin <revision>` and `git checkout --detach FETCH_HEAD`). It passes authentication data only through the temporary environment of the `git` subprocess:

| Temporary `git` variable | Security purpose |
| :--- | :--- |
| `GIT_TERMINAL_PROMPT=0` | Prevents the worker from hanging at an interactive prompt if the token has expired. |
| `GIT_CONFIG_KEY_0=http.<origin>/.extraheader` | Restricts the `Authorization` header to the exact scheme, host and port of the configured connector to prevent leaks on HTTP redirects to other domains. |
| `GIT_CONFIG_VALUE_0=Authorization: Basic ...` | Carries the encoded token only in the `git` process's memory, keeping it out of `ps aux` and `/proc/<pid>/cmdline`. |

Within a run, the first step to request a given `(provider, repo, revision)` tuple performs a single network `git fetch` into a mirror in `WALLY_SCM_OBJECT_DIR` (default `<DETS directory>/scm-objects`). Each step still gets its own working directory. The next step reuses the object with `git clone --no-hardlinks` from that mirror and does not call `git fetch` again. No step uses the mirror as its writable working directory.

Once `checkout` finishes, the engine grants `wally-step` (`uid 1001`) read and write access to the working tree and removes `GIT_CONFIG_COUNT`, `GIT_CONFIG_KEY_0` and `GIT_CONFIG_VALUE_0` before starting the step commands. The runtime image sets `git config --system --add safe.directory '*'`, so commands such as `git log` and `git describe` work even when the step runs under a different UID from the process that fetched the code.

> [!WARNING]
> If the connector in `source.provider` has no base URL or token configured in **Integrations** (`#/integracoes`) (or through `WALLY_<PROVIDER>_*` variables), the job fails immediately without attempting anonymous access. It records `status: "failed"`, `source_status: "open"` and `error: "CONNECTOR_NOT_CONFIGURED"`. For GitLab setup, see the [GitLab connector guide](#/docs/conector-gitlab).

## Webhook Branch Filters and `every_seconds` Scheduling

Optional fields at the pipeline root control when the graph runs automatically:

1. `branches`: the list of branches accepted by `POST /api/v1/webhooks/:provider?pipeline_id=<id>`. With an empty list (`[]`), pushes to any branch trigger the pipeline. With a list such as `["main"]`, events for other branches receive HTTP `202` with `{"status": "ignored", "reason": "BRANCH_FILTER"}` without consuming scheduler slots. The engine recognizes both `"main"` and `"refs/heads/main"`.
2. `every_seconds`: a positive integer (`>= 1`) that registers a persistent recurring schedule in `WallyWest.Queue`. Every second (`tick`), `WallyWest.Dispatcher` checks for due rules (`next_fire_at <= now`), creates a trigger with `kind: "schedule"` and schedules the next occurrence. To remove the schedule, update the pipeline with `"every_seconds": null`.
3. `schedule`: an optional cron schedule. Do not combine it with `every_seconds` in the same definition (`422 INVALID_SCHEDULE`).

```json
"schedule": {"cron": "0 2 * * 1-5", "timezone": "America/Sao_Paulo"}
```

The cron expression has five fields: minute, hour, day of the month, month and day of the week. It accepts `*`, lists (`1,3`), ranges (`1-5`) and steps (`*/15`). An invalid field causes the engine to reject the pipeline. The default `timezone` is `America/Sao_Paulo`. This runtime image does not include the IANA time zone database (`Calendar` supports UTC only), so `America/Sao_Paulo` uses a fixed UTC-3 offset without daylight saving time.

The engine stores the next scheduled time (`next_fire_at`) in DETS. A restart does not recalculate a stored time: if the process returns at 01:59, the 02:00 trigger stays in place. If it returns after 02:00, the trigger fires once and the engine calculates the next occurrence.
