---
title: "Services efêmeros no step"
slug: "services-de-step"
sidebar_position: 10
category: "guia-de-steps-e-dag"
order: 10
version: "0.9.0"
---

# Services efêmeros no step

Pipeline ou step sem `services` continua igual: step com `image` e sem `network: "egress"` sobe com `--network=none`.

Prefira `services` no step. O sidecar morre com o step e não vaza para o step seguinte.

```json
"services": [{"image": "postgres:16-alpine", "alias": "db"}]
```

`alias` segue `^[a-z][a-z0-9-]{0,31}$` e é único no step. `image` usa a mesma validação do `image` do step. No máximo 4 services por step. Step sem `image` e com `services` responde `422 SERVICES_REQUIRE_IMAGE`. Service exige runtime OCI.

O motor cria uma rede dedicada `wally-svc-*` exigindo obrigatoriamente `--internal` (modo fail-closed: se o runtime recusar `--internal`, o step falha sem fallback para bridge aberta). Os sidecars sobem endurecidos com `--pull=never`, `--cap-drop=ALL`, adição apenas das capabilities mínimas de inicialização de daemon (`CHOWN`, `SETUID`, `SETGID`, `DAC_OVERRIDE`, `FOWNER`, `NET_BIND_SERVICE`), `--security-opt=no-new-privileges` e `--pids-limit=128`. Nenhuma porta é publicada no host e o sidecar não recebe segredos do cofre do step. Variáveis declaradas em `service.env` (como `POSTGRES_PASSWORD`) são validadas contra quebras de linha, bytes nulos e chaves reservadas de loader/proxy e passadas via `--env-file` temporário `0600` removido logo após a subida.

Quando um step OCI declara `network: "egress"`, ele também roda exclusivamente em rede `--internal` (reutilizando a `wally-svc-*` do step ou criando uma rede efêmera `wally-egress-*`, nunca a bridge padrão do host). O proxy `WallyWest.EgressProxy` escuta apenas no IP de gateway dessa bridge interna, exige credencial efêmera por job e aceita somente HTTP `CONNECT` para hosts de `WALLY_EGRESS_ALLOWLIST` na porta `:443` (ou `host:port` explícito na allowlist, negando sempre as portas `8460..8463` do Salus IAM, loopback, faixas privadas/bogon e IMDS), inspecionando o `ClientHello` TLS para validar que o SNI coincide com o host autorizado no `CONNECT`.

No fim do step, inclusive falha, timeout e cancelamento, o motor encerra e remove containers, proxy e redes internas. No boot, `StepServices.sweep/0` e `EgressProxy.sweep/0` limpam containers, redes `wally-svc-*` / `wally-egress-*` e diretórios temporários órfãos.
