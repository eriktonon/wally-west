# syntax=docker/dockerfile:1
# ==============================================================================
# Stage 1 — Builder (Elixir 1.18.6 / Erlang OTP 27.3.4.21 / Alpine 3.25.1)
# ==============================================================================
FROM hexpm/elixir:1.18.6-erlang-27.3.4.21-alpine-3.25.1 AS builder

RUN apk upgrade --no-cache && apk add --no-cache build-base git && mkdir -p /out

WORKDIR /build

# Compila o helper C enxuto para isolamento nao-root (wally -> wally-step)
COPY c_src/wally_step_helper.c c_src/wally_step_helper.c
RUN gcc -std=c11 -O2 -Wall -Wextra -Werror -s \
    c_src/wally_step_helper.c -o /out/wally-step-helper

ENV MIX_ENV=prod

RUN mix local.hex --force && mix local.rebar --force

# Cache de dependencias separado do codigo-fonte
COPY mix.exs mix.lock ./
RUN mix deps.get --only prod && mix deps.compile

# Codigo-fonte, schemas do Plugin SDK e assets estaticos (incluindo frontend/sdk/)
COPY config config
COPY lib lib
COPY priv/schemas priv/schemas
COPY priv/bundled-plugins priv/bundled-plugins
COPY frontend priv/static
COPY docs priv/static/docs

RUN mix compile --warnings-as-errors && mix release --path /out/release

# ==============================================================================
# Stage 2 — Runtime Minimo Nao-Root (Alpine 3.25.1)
# ==============================================================================
FROM alpine:3.25.1 AS runtime

LABEL org.opencontainers.image.title="wally-west" \
      org.opencontainers.image.description="Self-hosted single-node DAG pipeline runner" \
      org.opencontainers.image.source="https://github.com/eriktonon/wally-west" \
      org.opencontainers.image.version="1.2.1" \
      org.opencontainers.image.licenses="Apache-2.0"

RUN apk upgrade --no-cache \
    && apk add --no-cache \
      libstdc++ \
      libgcc \
      ncurses-libs \
      openssl \
      ca-certificates \
      git \
      openssh-client \
      curl \
      jq \
      su-exec \
      tini \
      nodejs \
      npm \
      libc6-compat \
      tar \
      bash \
      docker-cli \
      'sqlite-libs>=3.54.1-r2' \
    && git config --system --add safe.directory '*' \
    && addgroup -g 1000 wally \
    && adduser -D -H -u 1000 -G wally -h /app -s /bin/sh wally \
    && addgroup -g 1001 wally-step \
    && adduser -D -H -u 1001 -G wally-step -h /nonexistent -s /bin/sh wally-step

WORKDIR /app

COPY --from=builder --chown=wally:wally /out/release /app
COPY --from=builder /out/wally-step-helper /usr/local/bin/wally-step-helper
COPY --chmod=0755 bin/wally /usr/local/bin/wally

RUN find / -xdev -perm /6000 -type f -exec chmod a-s {} + 2>/dev/null || true \
    && chown root:wally /usr/local/bin/wally-step-helper \
    && chmod 04750 /usr/local/bin/wally-step-helper \
    && chmod 0755 /usr/local/bin/wally \
    && mkdir -p /app/tmp /var/run/wally-work \
    && chown wally:wally /app/tmp /var/run/wally-work \
    && chmod 0700 /app/tmp \
    && chmod 1777 /var/run/wally-work

ENV MIX_ENV=prod \
    WALLY_SERVE_UI=true \
    WALLY_HTTP_PORT=8390 \
    WALLY_BIND_HOST=0.0.0.0 \
    WALLY_STEP_USER=wally-step \
    WALLY_WORK_DIR=/var/run/wally-work \
    HOME=/app \
    RELEASE_TMP=/tmp/wally-ertstmp \
    ERL_CRASH_DUMP=/dev/null \
    ERL_CRASH_DUMP_SECONDS=0

EXPOSE 8390

HEALTHCHECK --interval=15s --timeout=3s --start-period=10s --retries=3 \
  CMD if [ "${WALLY_ROLE:-all}" = "runner" ]; then test -f "${RELEASE_TMP:-/tmp/wally-ertstmp}/runner.ready"; else curl -fsS "http://127.0.0.1:${WALLY_HTTP_PORT:-8390}/ready" >/dev/null; fi || exit 1

USER wally

ENTRYPOINT ["/sbin/tini", "--"]
CMD ["/app/bin/wally_west", "start"]
