---
title: "Creating a Pipeline and Running Shell or OCI Steps"
slug: "criando-pipeline-e-step-shell"
sidebar_position: 1
category: "guia-de-steps-e-dag"
order: 1
version: "0.9.0"
---

# Creating a Pipeline and Running Shell or OCI Steps

All automation in Wally West (`v0.9.0`) starts with a pipeline of one or more declarative steps. If you omit `image`, the step runs directly on the node's isolated POSIX executor (`wally-step`, `uid 1001`). If you set `image:`, Podman or Docker runs the step in an isolated, ephemeral OCI container. Both modes work on the built-in `"local"` runner and on remote workers selected by `runs_on`.

![Configuring a shell command step in Studio](/docs/img/en-studio-step-comando-shell.png "DAG board, synchronized JSON editor and Step Inspector with shell commands")

## Studio Layouts (`Visual | Split | JSON`), Progressive Disclosure and `Ctrl+K`

Open `#/pipelines/new` in the web console to access Pipeline Studio. The layout selector in the top bar offers three views that stay in sync in real time: `Visual` focuses on the DAG board and Step Inspector (fitting cleanly on 14" laptop viewports from `1280x720` to `1536 px`), `Split` shows the board alongside the live JSON/JSONC document, and `JSON` provides a full-width declarative editor. From any console page, press `Ctrl+K` (or `Cmd+K` on macOS) to open the global command palette and jump to pipelines, active runs or guides in the `#/docs` portal without leaving the keyboard.

The Studio toolbar consolidates manifest actions into a single **`File .wally.json ▾`** (`.wally.json file ▾`) menu (**`Import .json / JSONC…`**, **`Download .wally.json`**, and **`Copy JSON`**), letting you version the pipeline definition in your application repository (`Pipeline-as-Code`), review changes via pull requests, and promote identical graphs across environments. To keep the DAG canvas immediately visible above the fold, optional metadata expands on demand:

- **`Git binding (optional)`**: lean forge selector (`No SCM binding`, `GitHub`, or `GitLab`) next to **Pipeline name**. Choosing a forge reveals **Bound repository (`owner/repo`)** with the **`Catalog`** picker, **Manifest path (`file_path`)**, **Governance origin (`origin`)**, and, when `origin=git`, the **`Sync from Git`** button (`POST /api/v1/pipelines/:id/sync`).
- **`Triggers, Schedule & Webhooks`**: collapsible drawer displaying summary pills (`Branch`, `Schedule`, and `Git auto-sync (25s)`) when collapsed; opening it exposes **Branch filter (webhook / auto-sync)**, **Periodic schedule in seconds**, and, in **Edit pipeline**, both the auto-routed and direct webhook URLs.
- **`Advanced step options`**: collapsible drawer inside the **Step inspector** (`#step-inspector`), keeping `Display name`, `Technical key`, `Shell commands`, and `needs` dependencies visible up front while grouping `OCI image`, `Timeout (10–86400 s)`, `Run condition (if)`, `continue_on_error`, `SCM connector`, `Artifacts (paths)`, and `Runner routing (runs_on)`.

The engine accepts **raw JSONC** (`//` line comments, `/* */` block comments, and trailing commas, even under `Content-Type: application/json`), rejects unknown pipeline or step keys with `422 UNKNOWN_PIPELINE_FIELD` / `422 UNKNOWN_STEP_FIELD` accompanied by actionable replacement hints (such as `command` -> `commands`, `artifacts` -> `paths`, `depends_on` -> `needs`, while preserving `x_*` extensions), and serves a Draft 2020-12 JSON Schema at `GET /schema/wally.schema.json` (and `/api/v1/schema/wally.schema.json`) for instant VS Code autocomplete via `"$schema": "http://127.0.0.1:8390/schema/wally.schema.json"`.

Before persisting, you can validate any `.wally.json` with the official CLI (`./bin/wally lint .wally.json` or `--offline`) or `POST /api/v1/pipelines/lint`, apply it idempotently via `./bin/wally apply .wally.json`, and trigger + stream logs with `./bin/wally run <name-or-id> --wait`.

To create a pipeline in the UI:

1. Enter a descriptive name of up to `80` characters in **Pipeline name**, such as `node-package-validation`, keeping **Git binding (optional)** at `No SCM binding` (or choosing `GitHub` / `GitLab` to pick a repository from **Catalog**).
2. Click the initial step card to focus the **Step inspector**, fill in `Display name` (`Check Toolchain and Build`), `Technical key` matching `^[a-z0-9][a-z0-9_-]{0,63}$` (for example, `build-check`), and enter one command per line under **Shell commands**.
3. To run inside an OCI container or customize timeouts, expand **`Advanced step options`**: leave **OCI image** blank to use the local `wally-step` runtime or enter an OCI tag (such as `alpine:3.21` or `golang:1.23-alpine`), adjust **Timeout (`10–86400 s`)** (default `60`), and click **Create pipeline**.

You can also register the definition through the REST API at `/api/v1/pipelines`:

```bash
curl -fsS -X POST http://127.0.0.1:8390/api/v1/pipelines \
  -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "node-package-validation",
    "steps": [
      {
        "key": "build-check",
        "name": "Check Toolchain and Build",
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

## Ergonomic JSON-Native `.wally.json` Standard (`v1.2.2+`)

Starting in `v1.2.2`, `.wally.json` supports a JSON-native authoring layout that removes nested quote escaping (`\"`, `\\n`, `'\"'\"'`) while remaining 100% compatible with existing `steps` + `commands` pipelines (preserving identical `definition_hash` digests on legacy manifests):

- **Ordered `jobs` map (`"jobs": { "<key>": { ... } }`)**: replaces `"steps": [{ "key": "...", "name": "..." }]` without repeating `key` inside every object. JSON/JSONC key order is preserved via `WallyWest.Jsonc.decode_ordered/1` (or deterministically ordered by Kahn topological wave + lexical key on unordered JSON maps), and `name` defaults to the job key when omitted.
- **Concise `inputs` map (`"inputs": { "<name>": { ... } }`)**: declares typed trigger inputs (`options` or `choices`, `default`, `type`, `required`, `description`) and binds validated values as `UPPER_SNAKE_CASE` environment variables (accepting kebab-case, snake_case, or uppercase keys at trigger time).
- **Zero-escape `run` forms**: instead of escaping shell quotes inside `commands` strings, `run` accepts a single command string, an array of command strings, an **`argv` array** (`[["docker", "run", "--rm", "-v", "${PWD}:/app", "-w", "/app", "node:20-alpine", "sh", "-c", "yarn install --frozen-lockfile && yarn lint"]]`), a **`{ "cmd", "args" }` object** (`{ "cmd": "docker", "args": ["build", "-t", "${AZURE_CONTAINER_REGISTRY}/${IMAGE_NAME}:${outputs.self.image_tag}", "."] }`), or a **workspace-relative `{ "script", "args" }` object** (`{ "script": "scripts/release.sh", "args": ["${outputs.resolve.tag}"] }`) compiled with safe POSIX quoting and braced `${VAR}` / `${outputs.*}` / `${matrix.*}` expansion without word-splitting (bare `$` stays literal).
- **Workspace-relative `workdir`**: moves execution into a relative subdirectory (verified segment-by-segment with `File.lstat` against `..` traversal and symlinks in both `exec` mode and `oci` `-w /workspace/<workdir>`).
- **Structured step outputs (`$WALLY_OUTPUT`) & 11 built-in `WALLY_*` variables**: any step can write `key=value` lines (or multiline `key<<EOF ... EOF` blocks) to its `0600` `$WALLY_OUTPUT` file (`<= 64 KiB`, secret-redacted). Downstream jobs read `${outputs.<job>.<key>}` in `env`, `run.args`, or `when.outputs`, plus `WALLY_OUT_<JOB>_<KEY>` in the process environment alongside `WALLY_PIPELINE`, `WALLY_RUN_ID`, `WALLY_STEP_KEY`, `WALLY_EVENT`, `WALLY_REPO`, `WALLY_SHA`, `WALLY_SHORT_SHA`, `WALLY_BRANCH`, `WALLY_BASE_BRANCH`, `WALLY_PR_MERGED`, and `WALLY_TAG`.
- **Declarative `when` routing & `aks-deploy@1`**: structured `when` conditions (`status`, `event`, `branch`, `tag`, `env`, `outputs`) mark non-matching jobs `"skipped"` in the controller without allocating runner slots, pairing cleanly with the built-in `aks-deploy@1` Step Action (`resource_group`, `cluster_name`, `template`, `namespace`, `use_kubelogin`).
- **Canonical formatter (`./bin/wally fmt`, `POST /api/v1/pipelines/format`, Studio `Format clean .wally.json`)**: strips `null`, `[]`, `{}`, default timeouts, and server metadata into a deterministic top-down `.wally.json` (`$schema` -> `name` -> `on` -> `inputs` -> `concurrency` -> `runs_on` -> `env` -> `jobs`). Run `./bin/wally fmt --check .wally.json` in CI or `./bin/wally fmt -w .wally.json` locally.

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
      "description": "Target environment for manual dispatch",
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

## `env` Maps and Manual Triggers (`revision`, `env`, and `parameters`)

You can declare `"env": {"KEY": "value"}` maps at both the pipeline root and on individual steps (keys matching `^[A-Z_][A-Z0-9_]{0,63}$`; reserved OS/runtime keys such as `LD_PRELOAD` or `WALLY_*` are rejected with `422 INVALID_ENV`). Precedence follows a strict order:

`pipeline.env < step.env < trigger.env / parameters < vault secrets`

When you trigger a pipeline manually from the console, via `./bin/wally run <name> --rev <rev> --env KEY=VALUE --wait`, or through `POST /api/v1/pipelines/:id/triggers` (where `{}` defaults to `"kind": "manual"`), you can override the target Git revision (`revision`) and inject temporary environment variables (`env`). If the pipeline declares typed `parameters` (`string`, `choice`, `boolean`), the Trigger dialog displays a form with default values and the POST request accepts a `parameters` object. Omitted fields use their defaults. A `choice` outside the list returns `422` without creating a run. Each validated value enters the step environment under the parameter name.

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

## Unified POSIX `/bin/sh -e` Session (`exec` and `oci`) and `wally-step` Environment

In both `exec` mode (`image` omitted) and `oci` mode (`image:` set), `WallyWest.Sandbox` compiles the `commands` array into a **single unified POSIX `/bin/sh` session** with `set -e` and `trap EXIT`. Local variables (`BUILD_ID=...`), `export`, directory changes (`cd subdir`), and multi-line blocks (`if ... fi`, `for ... done`) persist seamlessly across array items, while the engine logs traceable headers (`[cmd 1/3] $ ...`), measures per-command duration in milliseconds, and on any nonzero exit code records `[erro] comando <idx>/<total> falhou com exit_code=<code> (<ms>ms)`, halting remaining items and marking the job `failed` (subject to `continue_on_error: true` on downstream DAG nodes).

> [!TIP]
> If a single `commands` item contains a pipeline (`cmd_a | cmd_b`), invoke `bash -c 'set -euo pipefail; ...'` so the last command cannot mask an earlier failure.

Each step gets its own isolated working directory under `WALLY_WORK_DIR` (`/var/run/wally-work/wally-work-<job_id>-<id>` in the official container, separated from `0700` `/app/tmp` `DETS`), which an `after` block removes automatically when the job ends. In the official Alpine 3.21 image, `wally-step` has access to `sh` (POSIX Ash), `bash`, `git` (`safe.directory=*`), `ssh` (`openssh-client`), `curl`, `jq`, `node` (Node.js 22 LTS), `npm`, `tar`, `gzip`, `openssl`, `docker` CLI, and `wally`:

| Variable or resource | Value or guarantee inside the step (`exec` or `oci`) |
| :--- | :--- |
| `USER` and `LOGNAME` | In `exec` mode, both are set to `wally-step` (`uid 1001`, `gid 1001`, `NoNewPrivs=1`). |
| Working directory | Dedicated directory under `WALLY_WORK_DIR` in `exec` mode or `-v <workdir>:/workspace -w /workspace` mount in `oci` mode. |
| `WALLY_ARTIFACTS` | Local staging in `exec` mode or `/wally-artifacts` mounted inside the OCI container with artifacts from earlier steps. |
| `env` precedence | `pipeline.env < step.env < trigger.env / parameters < vault secrets` (triggers never override vault secrets). |
| Vault secrets | Passed directly in the process `env` vector (in `oci` mode via `-e <NAME>` without exposing the value in `argv`). Logs show `[redacted]` instead of the value. |
| Blocked variables | The engine removes (`unset`) `WALLY_MASTER_KEY*`, `WALLY_ADMIN_TOKEN`, `WALLY_SALUS_*`, `WALLY_*_TOKEN`, `WALLY_*_SECRET`, `LD_PRELOAD`, and `DATABASE_URL`. |

Steps without `reports` do not read XML. With `reports.junit` (up to 16 workspace-relative globs, no `..` or absolute paths), the engine reads JUnit reports after the step. `GET /api/v1/runs/:id` returns `tests` and the name and message of each failed test case.

Steps without `uses` still require `commands` unless they are gates. With `uses` in `name@version` format, the template lives in Wally (`POST /api/v1/templates` with `{name, version, steps}`), not in the application repository. Published versions are immutable: publishing the same version again returns `409`. `GET /api/v1/templates` lists names and versions. `GET /api/v1/templates/:name/:version` returns the template body. At trigger time, the engine expands the step into the steps from the pinned version. Publishing `@2` does not change a pipeline that references `@1`. `with` replaces `${{ with.script }}` only in `commands`. A missing placeholder value prevents both saving and triggering, so no partial run is created. An unknown `uses` reference returns `422` on save. Expansion rejects cycles and graphs with more than 64 steps.

Steps without `cache` run as before. With `cache`, for example `{"key_files": ["package-lock.json"], "paths": [".npm", "node_modules"]}`, the engine computes the SHA-256 hash of the concatenated contents of `key_files` (in the specified order) plus the `pipeline_id`. It uses `WALLY_CACHE_DIR` (default `<DETS directory>/cache`, layout `<pipeline_id>/<hash>/`). The engine restores `paths` after checkout and before running commands. It writes the cache only if the step succeeds. A missing key file counts as a miss and prevents a write. The same `lstat` check used for artifacts rejects symlinks that point outside the workspace. `WALLY_CACHE_MAX_BYTES` (default 2 GiB) sets a global limit. LRU eviction based on modification time can remove the oldest cache from any pipeline, but a restore never reads another `pipeline_id`'s cache. `GET /metrics` exposes `wally_cache_hits_total` and `wally_cache_misses_total`.

## OCI Container Isolation (`image:`) with Podman or Docker

If a step requires a specific toolchain (Rust, Go, Python, .NET, Java) or strict filesystem and network isolation, set `image` to a reference matching `^[A-Za-z0-9][A-Za-z0-9._/:@-]{0,255}$`:

```json
{
  "name": "isolated-oci-build",
  "steps": [
    {
      "key": "compile-go",
      "name": "Compile a Static Binary in an OCI Container",
      "image": "golang:1.23-alpine",
      "timeout_seconds": 300,
      "source": {
        "provider": "gitlab",
        "repo": "platform/agent",
        "revision": "main"
      },
      "commands": [
        "pwd && ls -la /workspace",
        "CGO_ENABLED=0 go build -o app-bin ./cmd/agent",
        "sha256sum app-bin > app-bin.sha256"
      ],
      "paths": ["app-bin", "app-bin.sha256"]
    }
  ]
}
```

At step startup, `WallyWest.Sandbox.oci_runtime/0` looks for `podman` first (it supports rootless operation), then `docker`. The OCI container starts with the following policy. The `network` field changes only networking:

| OCI container option | Operational and security purpose |
| :--- | :--- |
| `--rm --name wally-oci-<job_id>` | Gives the container a deterministic name tied to the job for tracking and explicit cleanup. |
| `--network=none` | Default for steps without `services` that omit `network` or set `network: "none"`. No proxy starts. Git checkout still runs on the host before the container starts. Steps with `services` join the internal `wally-svc-*` network instead of using `--network=none`. |
| `--cap-drop=ALL` | Drops all Linux capabilities inside the step container. |
| `--security-opt=no-new-privileges` | Prevents privilege escalation through `setuid`/`setgid` binaries in the guest image. |
| `--pids-limit=128` | Limits the impact of fork bombs and runaway thread creation in the step. |
| `-v <workdir>:/workspace -w /workspace` | Mounts the job's isolated workspace (including the cloned code if `source` is set) and sets the initial working directory to `/workspace`. |
| `-v <staging>:/wally-artifacts` + `WALLY_ARTIFACTS=/wally-artifacts` | Makes artifacts from earlier stages of the same run immediately available inside the container. |

`network` requires `image`. Omit it or set it to `"none"` to keep networking disabled. `"egress"` starts an HTTP CONNECT proxy inside the BEAM for the lifetime of the step. The container process receives `http_proxy`, `https_proxy`, `HTTP_PROXY`, `HTTPS_PROXY` and `ALL_PROXY` with a random per-step token for `Proxy-Authorization`. The token never appears in logs. The proxy does not listen on `0.0.0.0`: Podman with `slirp4netns` uses `127.0.0.1` on the host (`10.0.2.2` inside the container). Docker or Podman in bridge mode uses an IP address on that bridge. If no bind address is reachable from the container without exposing the proxy to the LAN, the step fails with `EGRESS_BIND_UNAVAILABLE`.

Set `WALLY_EGRESS_ALLOWLIST` to a comma-separated list of hosts without schemes, for example `registry.npmjs.org,registry.npmmirror.com,hex.pm,repo.hex.pm,github.com,codeload.github.com`. An empty list allows no destinations (`EGRESS_ALLOWLIST_EMPTY`). Hostnames must match a lowercase entry exactly: `npmjs.org` does not allow `evilnpmjs.org` or `registry.npmjs.org`. IP addresses must appear explicitly in the list. The proxy rejects names that resolve to private, link-local or metadata addresses (`169.254.169.254`) unless the literal IP is on the list. Using `egress` without `image` or a value other than `none` or `egress` returns `422`. Known limitation: a process that ignores `HTTPS_PROXY` may still have a route if the container engine does not isolate the bridge. This version does not enforce nftables rules.

When the step ends, whether it succeeds, fails, times out or is canceled, the engine terminates the process group and runs `<runtime> stop -t 3 wally-oci-<job_id>` followed by `<runtime> rm wally-oci-<job_id>`. It then archives all regular files listed in `paths:` from the workspace to `WALLY_ARTIFACT_DIR`.

> [!IMPORTANT]
> The OCI runtime **fails closed**. If a step declares `image:` on a host or in a container where neither `podman` nor `docker` is installed and accessible, the job fails immediately with `status: "failed"` and `error: "IMAGE_RUNTIME_UNAVAILABLE"`. The engine **never** silently falls back to running commands on the host. On Docker Compose deployments, enable OCI container steps in one command via `WALLY_DOCKER_HOST=tcp://wally-dind:2376 WALLY_DOCKER_TLS_VERIFY=1 docker compose --profile oci-dind up -d --build` (or use rootless Podman + `systemd` on bare-metal/VMs, or DooD with `WALLY_HOST_WORK_DIR`).

## Assigning a Step to a Node with `runs_on`

If your instance has multiple runners (for example, `worker-node-a`, `worker-node-b` or GPU pools), expand **`Advanced step options`** inside the Studio Step Inspector and configure **Runner routing (`runs_on`)**, or declare the `runs_on` array directly in JSON.

![Runner routing with runs_on in the Studio Inspector](/docs/img/en-studio-delegacao-node-runs-on.png "Studio Inspector for step #1 showing the dedicated and node-a tags under runner routing and a badge for a compatible online runner")

In the visual Inspector, enter up to `16` comma-separated tags matching `^[a-z0-9][a-z0-9._:-]{0,31}$`, such as `dedicated, node-a`, or click the tag chips advertised by the active fleet. Studio shows the number of compatible online runners in real time. All steps inherit `runs_on` from the pipeline root by default. A step with its own `runs_on` overrides that rule for that step only. Any online runner can claim steps with no effective `runs_on` or with `[]`. These steps preserve the `definition_hash` of legacy pipelines.
