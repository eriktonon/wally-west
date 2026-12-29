---
title: "ACL por pipeline"
slug: "acl-por-pipeline"
sidebar_position: 12
category: "guia-de-steps-e-dag"
order: 12
version: "0.9.0"
---

# ACL por pipeline

Pipeline sem `acl` continua visível e operável pelos papéis globais do Salus IAM (`wally:admin`, `iam:admin`, `wally:pipelines:write`, `wally:operator`, `wally:runs:trigger`, `wally:runs:approve`, `wally:viewer`). Sessões Salus IAM com lista de papéis vazia (`roles == []`) operam em modo fail-closed: sem ao menos um papel `wally:*` ou `iam:*`, a sessão não obtém leitura nem permissões de escrita, cofre ou operação.

```json
{"acl": {"read": ["wally:pipeline:web-portal:read"], "operate": ["wally:pipeline:web-portal:operate"]}}
```

`acl` é opcional. `read` e `operate` são listas de papéis com até 16 itens cada (`422 INVALID_ACL` fora do contrato). Uma lista vazia explícita (`"read": []` ou `"operate": []`) também fecha o acesso para não-administradores.

Com `acl.read`, listar e abrir a pipeline (assim como seus runs, jobs, logs, artefatos e eventos SSE) exige `wally:admin`, `iam:admin` ou um papel presente em `acl.read` ou `acl.operate`. Sem permissão de leitura, a pipeline é omitida de `GET /api/v1/pipelines` e `GET /api/v1/pipelines/:id` responde `404 NOT_FOUND` em vez de `403`, evitando enumeração de recursos.

Com `acl.operate`, além de disparar, cancelar, executar retry e deliberar gates, as mutações da própria pipeline (`PUT /api/v1/pipelines/:id`, `DELETE /api/v1/pipelines/:id` e `POST /api/v1/pipelines/:id/bind`) exigem simultaneamente `:pipelines_write` e permissão `operate` na pipeline alvo (`404` sem leitura, `403 FORBIDDEN` com leitura mas sem `operate`). Definir `acl` na criação (`POST /api/v1/pipelines`) ou alterar o valor de `acl` no `PUT` é restrito a administradores (`wally:admin`, `iam:admin`, `WALLY_ADMIN_TOKEN` ou modo `local_network`); autores não-admin que tentem definir ou modificar `acl` recebem `403 FORBIDDEN`. Omitir `acl` no `PUT` preserva a ACL existente.

`wally:admin` e `iam:admin` continuam vendo e operando todas as pipelines. Webhook assinado de uma pipeline com ACL continua disparando normalmente, pois a autenticação ocorre pelo segredo HMAC/token do conector SCM.

Mudanças de pipeline, bind, template, segredo, integração e notificação são gravadas em `audit.jsonl` (`0600`) com rotação automática para `audit.jsonl.1` ao atingir `10 MiB`. A consulta `GET /api/v1/audit` filtra os eventos pelo contexto do chamador: eventos de `pipeline` só aparecem para quem possui `can_read?` naquela pipeline (ou `:pipelines_write` para pipelines já removidas), enquanto eventos de `secret`, `integration` e `notification` exigem `:vault_manage`.
