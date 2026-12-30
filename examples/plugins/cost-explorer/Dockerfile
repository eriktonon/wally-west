# syntax=docker/dockerfile:1.7

FROM rust:1.100.1-slim-bookworm AS builder

WORKDIR /app
COPY backend/Cargo.toml ./Cargo.toml
COPY backend/Cargo.lock ./Cargo.lock
COPY backend/src ./src

RUN cargo build --release --locked

FROM debian:bookworm-20261218-slim AS runtime

RUN export DEBIAN_FRONTEND=noninteractive \
    && apt-get update \
    && apt-get dist-upgrade -y \
    && apt-get install -y --no-install-recommends ca-certificates curl \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --uid 10001 --create-home --shell /usr/sbin/nologin costexplorer

WORKDIR /app
COPY --from=builder /app/target/release/cost-explorer-backend /usr/local/bin/cost-explorer-backend

USER costexplorer

ENV PORT=8710 \
    PLUGIN_ID=cost-explorer \
    WALLY_URL=http://host.docker.internal:8080 \
    COST_PER_MINUTE=0.008 \
    RUST_LOG=info

EXPOSE 8710

HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD curl -fsS http://127.0.0.1:8710/healthz || exit 1

ENTRYPOINT ["/usr/local/bin/cost-explorer-backend"]
