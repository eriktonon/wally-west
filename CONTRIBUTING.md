# Contributing to Wally West

This guide details the local toolchain requirements, architectural boundaries for the C11 privilege-drop helper and zero-build web console, verification checks enforced by CI, and the pull request workflow.

## Toolchain Requirements

| Component | Required Version | Purpose |
| :--- | :--- | :--- |
| **Erlang/OTP** | `27.3.4+` (`27` through `29`) | BEAM runtime (`:crypto`, `:public_key`, `:ssl`, `:zlib`, `ETS`/`DETS`) |
| **Elixir** | `1.18.4+` (`~> 1.17`, compatible with `1.20`) | Application compilation, `ExUnit`, and `mix release` packaging |
| **C11 Compiler** | `gcc` or `clang` | Compiling `c_src/wally_step_helper.c` with Linux `sys/prctl.h` headers |
| **Git** | `2.40+` | SCM connector verification and shallow checkout tests |
| **Node.js** | `22+` (optional) | Static syntax validation (`node --check`) on ES modules in `frontend/` |
| **Podman / Docker** | `24+` / `4+` (optional) | Running live OCI `image:` and `services:` container sandboxes locally |

For local step-isolation tests that exercise the unprivileged execution account, create the `wally-step` user on your Linux workstation or dev container:

```bash
id -u wally-step >/dev/null 2>&1 || sudo useradd -r -M -s /bin/sh wally-step
```

## Architecture Boundaries

### Elixir/OTP Core (`lib/wally_west/`)

Wally West runs as a self-contained OTP application without PostgreSQL, Redis, or Phoenix. HTTP routing uses `Bandit` and `Plug.Router` directly (`lib/wally_west/router.ex`), hot state lives in `ETS` and `:persistent_term`, and durable state writes incrementally to `0600` `DETS` files (`wally-west.dets`, `wally-integrations.dets`, `wally-runners.dets`).

Keep runtime dependencies minimal. Prefer Erlang/OTP built-in modules (`:crypto`, `:public_key`, `:ssl`, `:inets`, `:zlib`, `:xmerl`, `:telemetry`) over external Hex dependencies whenever standard libraries cover the use case cleanly.

### Native C11 Step Helper (`c_src/wally_step_helper.c`)

`/usr/local/bin/wally-step-helper` is the sole `04750` (`root:wally`) binary in the production runtime image. Every modification to `c_src/wally_step_helper.c` must satisfy four invariants:

1. Compile cleanly under `-std=c11 -O2 -Wall -Wextra -Werror` with zero compiler warnings.
2. Preserve irreversible UID/GID drop (`setgroups` -> `setresgid` -> `setresuid` -> verify `setuid(0) == -1`) plus `prctl(PR_SET_NO_NEW_PRIVS, 1)` prior to `execl`.
3. Require no Linux capabilities outside `CAP_CHOWN`, `CAP_KILL`, `CAP_SETGID`, and `CAP_SETUID` (`CapBnd = 0xe1`).
4. Enforce `O_NOFOLLOW` and `AT_SYMLINK_NOFOLLOW` across all secret directory grant and cleanup operations.

Compile the helper locally with:

```bash
gcc -std=c11 -O2 -Wall -Wextra -Werror c_src/wally_step_helper.c -o /tmp/wally-step-helper
```

### Zero-Build ES Modules Frontend (`frontend/`)

The `Flash Elixir` web console uses native browser ES modules (`frontend/index.html`, `frontend/app.js`, `frontend/ui/*.js`, `frontend/app.css`) paired with local `IBM Plex Sans` and `IBM Plex Mono` `.woff2` fonts (`frontend/fonts/`). There is no Node bundler pipeline: during release packaging (`Dockerfile` and CI), `frontend/*` copies 1:1 into `priv/static/*` and `docs/*` copies into `priv/static/docs/*`.

CI enforces strict browser security checks on `frontend/`:

- `style-src 'self'` forbids inline `style=` attributes across HTML and JS templates. Use semantic CSS classes in `frontend/app.css` or SVG presentation attributes instead.
- `frontend/index.html` contains one small inline `<script>` for flicker-free theme initialization whose SHA-256 base64 digest is pinned in `lib/wally_west/router.ex`. Updating that inline script requires updating the matching `'sha256-...'` token in `lib/wally_west/router.ex`.
- External CDNs (`fonts.googleapis.com`, `fonts.gstatic.com`, `unpkg.com`) are prohibited so air-gapped deployments work offline.

### Built-in Documentation Portal (`docs/` and `docs/manifest.json`)

The `#/docs` portal serves the 29 Markdown guides indexed in `docs/manifest.json` and their 1:1 English counterparts in `docs/en/manifest.json`, along with localized screenshots under `docs/img/` (`docs/img/en-*.png` for English guides and `docs/img/*.png` for Portuguese guides). `WallyWest.Docs` validates every path segment with `File.lstat/1` and rejects symlinks or `..` traversal. Keep existing slugs and `file` paths in `docs/manifest.json` and `docs/en/manifest.json` aligned 1:1, and verify that every `docs/img/*.png` or `docs/img/*.webp` image referenced in Markdown exists as a regular file on disk and matches the language of the guide.

## Verification Gate Before Opening a PR

Run the full check suite from the repository root and confirm every command exits `0`:

```bash
bash -n bin/wally
bash -n scripts/deploy_production.sh
bash -n examples/plugins/cost-explorer/package.sh
mix deps.get
mix format --check-formatted
MIX_ENV=test mix compile --warnings-as-errors
MIX_ENV=test mix test --warnings-as-errors
mix sobelow --config
mix hex.audit
gcc -std=c11 -O2 -Wall -Wextra -Werror c_src/wally_step_helper.c -o /tmp/wally-step-helper
for f in frontend/app.js frontend/ui/*.js frontend/sdk/*.js priv/bundled-plugins/src/*/frontend/index.js examples/plugins/cost-explorer/frontend/index.js; do node --check "$f"; done
```

## Pull Request Workflow

1. Fork the repository and create a branch from `main` using `feat/<scope>`, `fix/<scope>`, `sec/<scope>`, or `docs/<scope>`.
2. Format commit messages in English according to **Conventional Commits** (`feat:`, `fix:`, `sec:`, `docs:`, `test:`, `refactor:`).
3. Include ExUnit coverage in `test/` for behavioral, OpenAPI (`/api/v1/openapi.json`), or security changes.
4. Never commit `.env` files, private LAN addresses, secrets, `_build/`, `tmp/`, or untracked `priv/` artifacts (only `priv/schemas/` and `priv/bundled-plugins/` are versioned).
5. Open a Pull Request against `main` summarizing the motivation, trade-offs, and test output.

For exploitable security issues, do not open a public issue or PR. Follow the private disclosure instructions in [SECURITY.md](SECURITY.md).
