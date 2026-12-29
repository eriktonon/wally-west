---
title: "Ephemeral services on a step"
slug: "services-de-step"
sidebar_position: 10
category: "guia-de-steps-e-dag"
order: 10
version: "0.9.0"
---

# Ephemeral services on a step

A pipeline or step without `services` stays the same: a step with `image` and without `network: "egress"` starts with `--network=none`.

Prefer `services` on the step. The sidecar dies with the step and does not leak into the next step.

```json
"services": [{"image": "postgres:16-alpine", "alias": "db"}]
```

`alias` matches `^[a-z][a-z0-9-]{0,31}$` and is unique on the step. `image` uses the same validation as the step `image`. At most 4 services per step. A step without `image` that declares `services` returns `422 SERVICES_REQUIRE_IMAGE`. Services require an OCI runtime.

The engine creates a dedicated `wally-svc-*` network that must use `--internal` (fail-closed: if the runtime refuses `--internal`, the step fails and does not fall back to an open bridge). Sidecars start hardened with `--pull=never`, `--cap-drop=ALL`, only the minimum daemon bootstrap capabilities (`CHOWN`, `SETUID`, `SETGID`, `DAC_OVERRIDE`, `FOWNER`, `NET_BIND_SERVICE`), `--security-opt=no-new-privileges` and `--pids-limit=128`. No port is published on the host and the sidecar does not receive the step vault secrets. Variables declared in `service.env` (such as `POSTGRES_PASSWORD`) are checked for line breaks, null bytes and reserved loader/proxy keys, then passed through a temporary `0600` `--env-file` that is removed right after startup.

When an OCI step declares `network: "egress"`, it also runs only on an `--internal` network (reusing the step `wally-svc-*` network or creating an ephemeral `wally-egress-*` network, never the host default bridge). The `WallyWest.EgressProxy` listens only on the gateway IP of that internal bridge, requires an ephemeral credential per job and accepts only HTTP `CONNECT` to hosts in `WALLY_EGRESS_ALLOWLIST` on port `:443` (or an explicit `host:port` on the allowlist, always denying Salus IAM ports `8460..8463`, loopback, private/bogon ranges and IMDS), inspecting the TLS `ClientHello` to confirm that the SNI matches the host authorized in the `CONNECT`.

At the end of the step, including failure, timeout and cancellation, the engine stops and removes containers, the proxy and the internal networks. On boot, `StepServices.sweep/0` and `EgressProxy.sweep/0` clean leftover containers, `wally-svc-*` / `wally-egress-*` networks and orphan temporary directories.
