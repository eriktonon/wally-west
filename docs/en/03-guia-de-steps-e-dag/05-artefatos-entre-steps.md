---
title: "Passing Artifacts Securely Between Steps"
slug: "artefatos-entre-steps"
sidebar_position: 5
category: "guia-de-steps-e-dag"
order: 5
version: "0.9.0"
---

# Passing Artifacts Securely Between Steps

Each step runs in its own isolated, disposable temporary directory, so files produced in one stage are not automatically visible to later stages. To share binaries, `.tar.gz` packages or build reports along the same run (between `wally-step` shell steps and OCI `image:` container steps), declare the `paths` array on the producing step and consume the files through the `$WALLY_ARTIFACTS` variable in later steps.

![Artifact propagation between steps via paths](/docs/img/en-studio-step-artefatos-paths.png "Declaring paths on the producing step and reading via $WALLY_ARTIFACTS in the next stage")

## Persistence in `WALLY_ARTIFACT_DIR` and Reads from `$WALLY_ARTIFACTS`

On the producing step, list in `paths` the relative paths of files generated inside that step's working directory (or inside `/workspace` when the step uses `image:`). When the step finishes without cancellation, `WallyWest.Sandbox.archive/3` copies each validated regular file into the persistent directory configured by `WALLY_ARTIFACT_DIR` (when omitted, the engine uses `<dets_dir>/artifacts`, which on the official image is `/app/tmp/artifacts` inside the `wally_west_data` volume), organized by run and by the producing step `key`:

`$WALLY_ARTIFACTS/<step_key>/<filename>`

Before starting any subsequent step of the same run (`trigger_id`), the engine creates a staging area exclusive to the new job, populates it with a copy of regular files only from the run's accumulated artifact tree and injects that staging path into the `WALLY_ARTIFACTS` environment variable.

> [!IMPORTANT]
> Archiving stores each item under `Path.basename(relative_path)` inside the producing `step_key` folder. If the `build-nextjs` step declares `"paths": ["dist/portal_bundle.tar.gz"]`, later stages read the file at `"$WALLY_ARTIFACTS/build-nextjs/portal_bundle.tar.gz"`.

## Artifact Interoperability in OCI Steps (`image:`)

Hybrid pipelines can freely combine OCI container steps (`image:`) and local shell steps (`wally-step`) in the same DAG with no extra upload stages:

| Step Mode | Workspace Mount | `$WALLY_ARTIFACTS` Path | `paths:` Collection at Exit |
| :--- | :--- | :--- | :--- |
| `exec` (`image` omitted) | Ephemeral directory on the host (`/tmp/wally-work-*`) | Local staging `/tmp/wally-step-art-*` | Checks `File.lstat` in the ephemeral directory and archives into `WALLY_ARTIFACT_DIR`. |
| `oci` (`image:` set) | Bind-mount `-v <workdir>:/workspace -w /workspace` | Bind-mount `-v <staging>:/wally-artifacts` (`WALLY_ARTIFACTS=/wally-artifacts`) | After `<runtime> stop` and `rm`, audits `File.lstat` on the host `<workdir>` and archives into `WALLY_ARTIFACT_DIR`. |

Because the `File.lstat/1` inspection runs on the host after the OCI container exits, even if a process inside the guest image creates a symbolic link at `/workspace/fake.bin -> /etc/passwd`, the engine rejects the symlink without following it and leaves host isolation intact.

## Authenticated HTTP Listing and Download of Artifacts

Besides internal propagation between steps via `$WALLY_ARTIFACTS`, every file archived by a job is available for inspection and direct download on the **Runs** (`#/jobs`) station (the artifacts section of the forensic panel, with formatted size and a download action) and through the authenticated `/api/v1` API endpoints:

```bash
## 1. List metadata of artifacts archived by a specific job
curl -fsS -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  "http://127.0.0.1:8390/api/v1/jobs/${JOB_ID}/artifacts"

## 2. Download a specific artifact with anti-symlink validation and Content-Disposition
curl -fsSL -H "Authorization: Bearer ${WALLY_ADMIN_TOKEN}" \
  -o portal_bundle.tar.gz \
  "http://127.0.0.1:8390/api/v1/jobs/${JOB_ID}/artifacts/portal_bundle.tar.gz"
```

The `GET /api/v1/jobs/:id/artifacts/:filename` route rejects segments containing `..` or directory separators, confirms via `File.lstat/1` that the destination in `WALLY_ARTIFACT_DIR` is a `:regular` file (never a symlink) and streams the content with `Content-Disposition: attachment`, `X-Content-Type-Options: nosniff` and `X-Wally-Sha256`. Without S3 variables the bytes come from disk. With `WALLY_ARTIFACT_S3_ENDPOINT`, bucket and credentials, the same route fetches the object if the file is missing from disk.

## Segment-by-Segment Anti-Symlink Validation

A step cannot use `paths` to exfiltrate files outside its working tree (such as `/app/tmp/wally-west.dets`). This defense combines API contract validation with physical `File.lstat/1` checks on disk:

| Defense Layer | Check Performed |
| :--- | :--- |
| Contract (`WallyWest.Contract.paths_ok/1`) | Blocks with `422 INVALID_PATH` empty strings, absolute paths starting with `/` and any segment containing `..`. |
| Root resolution (`safe_regular_source/2`) | Expands the candidate path against the step directory and requires a strict `root <> "/"` prefix. |
| `File.lstat` traversal (`verify_lstat_segments/2`) | Inspects each intermediate directory with `File.lstat/1` requiring `type: :directory` and the final leaf requiring `type: :regular`. Any symbolic link (`:symlink`), FIFO or device is rejected without being followed. |
| Staging copy (`copy_regular_tree/3`) | Limits tree depth to `8` levels and ignores non-regular entries when assembling `$WALLY_ARTIFACTS`. |

When a file listed in `paths` exists and passes the `lstat` audit, the step log records `[artefato] <path> arquivado (<bytes> B)`. If the file was not produced or pointed at a symlink, the log records `[artefato] <path> nao encontrado` without corrupting the run repository.

## Validated Production Case: Next.js SSG Packaging (`27.9 MiB`)

In a real benchmark of a static portal built with Next.js 14 + Contentlayer (`128` SSG pages), the `web-portal-build` pipeline chains three stages to clone, compile (in local `exec` mode or isolated with `"image": "node:22-alpine"`) and cryptographically verify the generated package:

```json
{
  "name": "web-portal-build",
  "branches": ["main"],
  "steps": [
    {
      "key": "audit-source",
      "name": "Audit Git Revision",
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
      "name": "Verify Bundle Integrity",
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
> Artifacts in `WALLY_ARTIFACT_DIR` remain bound to the run `trigger_id` and follow the storage lifecycle: they are removed automatically when the retention policy (`WALLY_RETENTION_RUNS` or `WALLY_RETENTION_DAYS`) prunes old runs or when the pipeline is deleted via `DELETE /api/v1/pipelines/:id`.
