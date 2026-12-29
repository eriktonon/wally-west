# ADR-001: Elixir 1.18 e Erlang/OTP 27 como Runtime do Wally West

**Data:** 2026-12-19
**Status:** Aceita

## Contexto

Um orquestrador self-hosted de pipelines CI/CD precisa sustentar quatro cargas concorrentes no mesmo processo sem depender de bancos relacionais ou brokers externos:

1. Avaliação topológica de grafos DAG com controle de slots de concorrência, grupos de exclusão mútua e expiração de leases de workers remotos.
2. Ingestão contínua de `stdout`/`stderr` de múltiplos processos do sistema operacional em paralelo, aplicando truncamento UTF-8, redaction de segredos e streaming via Server-Sent Events (`GET /api/v1/events`).
3. Persistência transacional local para definições de pipeline, histórico de runs, trilha de auditoria e cofre criptográfico `AES-256-GCM`, operando com baixa memória em máquinas virtuais, ambientes Linux isolados ou clusters Kubernetes.
4. Supervisão determinística de falhas para que um erro de parser JUnit ou uma queda de socket com worker remoto nunca derrube jobs vizinhos em execução.

Runtimes de thread única baseados em event loop sofrem bloqueio de cabeça de fila (*head-of-line blocking*) quando um job despeja megabytes de logs ou quando a API serializa payloads grandes de auditoria. Por outro lado, linguagens de sistemas sem runtime de atores exigem reimplementar árvores de supervisão, tabelas concorrentes em memória e timers de lease sobre bibliotecas assíncronas genéricas.

## Decisão

Adotar **Elixir 1.18** sobre **Erlang/OTP 27** (`Bandit` + `Plug` + `Jason`), acompanhado de um binário auxiliar mínimo em **C11** (`c_src/wally_step_helper.c`) dedicado ao rebaixamento irreversível de privilégios POSIX (`uid 1000 -> uid 1001`) e limpeza de grupos de processos (`PGID`).

Cada processo Erlang executa um orçamento fixo de reduções (`2.000` reduções por fatia de escalonamento) antes de ceder o scheduler da BEAM. Um job gerando rajadas intensas de log ou compressão GZIP não atrasa batimentos `POST /api/v1/runners/heartbeat`, verificações `GET /health` nem conexões SSE abertas na console.

Um único artefato `mix release` monta dinamicamente a árvore de supervisão `:one_for_one` conforme `WALLY_ROLE`: nó autônomo (`all`), plano de controle puro (`controller`, sem processos de execução local) ou agente stateless de execução (`runner`, sem listener HTTP nem arquivos `DETS`). Cada job roda em processo próprio sob `DynamicSupervisor` (`WallyWest.JobSupervisor`).

Para execução local de subprocessos, `Port.open({:spawn_executable, ...})` aciona o `erl_child_setup` do OTP 27 em sessão dedicada (`PGID == SID == os_pid`) fora da árvore do `beam.smp`. O helper C11 (`04750`, `CapBnd=0xe1`) higieniza variáveis herdadas, aplica `PR_SET_NO_NEW_PRIVS=1` e garante que timeouts ou cancelamentos encerrem toda a árvore de subprocessos (`SIGTERM` seguido de varredura `/proc` e `SIGKILL`) antes de devolver o slot para `WallyWest.Capacity`.

As leituras concorrentes de fila, caches JWKS OIDC/Salus e flags de interface ocorrem em memória (`ETS` com `read_concurrency: true` e `:persistent_term` `O(1)`), enquanto mutações gravam incrementalmente em três arquivos `DETS` segregados (`0600`) usando `:crypto` nativo (OpenSSL EVP) para `AES-256-GCM` e `HKDF-SHA256`, dispensando PostgreSQL ou Redis.

## Consequências

### Positivas

- Latência de despacho local entre o gatilho da run e a abertura do `Port` do primeiro step abaixo de `70 ms`.
- Empacotamento autocontido via `mix release` em imagem Alpine Linux não-root com cinco dependências diretas em `mix.exs` (`bandit`, `plug`, `jason`, `telemetry` e `sobelow` em dev/test).
- Isolamento natural de falhas: exceções em um `WallyWest.Job`, timeout em callbacks SCM ou desconexão de clientes SSE encerram apenas o processo Erlang correspondente.
- Criptografia `AES-256-GCM`, verificação `Ed25519` (`EdDSA`) / `RS256`, `:zlib.safeInflate/2` e cliente HTTP/TLS disponíveis diretamente na biblioteca padrão do OTP (`:crypto`, `:public_key`, `:zlib`, `:ssl`), reduzindo a superfície de supply chain.

### Limitações e Mitigações

Tabelas `DETS` do Erlang usam ponteiros internos de 32 bits com teto físico de `2 GB` por arquivo. Para operar milhares de pipelines sem saturar esse limite, o motor combina retenção configurável (`keep_runs` / `keep_days`) com o módulo opcional `WallyWest.TieredStorage`, que externaliza logs terminais em `.log.gz` (`0600` + S3 opcional) e arquiva runs podadas em `.jsonl.gz`, reduzindo cada job no `DETS` para cerca de `500 bytes` (`~250 MB` para `500.000` jobs).

Como `DETS` é single-writer em disco, apenas uma instância com `WALLY_ROLE=controller` (ou `all`) pode montar o diretório de estado simultaneamente (`StatefulSet` com `replicas: 1` no Kubernetes). A escala horizontal de CPU e memória ocorre adicionando réplicas stateless `WALLY_ROLE=runner` via protocolo HTTP Pull Lease.

No nível POSIX, `Port.close/1` sozinho não mata processos netos que fecharam `stdin`. O motor contorna essa limitação combinando `setsid` com varredura explícita de `pgrp` em `/proc` e sinalização negativa `-pgid` via `wally-step-helper`. Por fim, a VM BEAM consome cerca de `55 MiB` a `110 MiB` de RSS em repouso (variando conforme a contagem de núcleos/schedulers online da CPU), acima de binários nativos estáticos mas adequado a um serviço contínuo de orquestração.

## Alternativas consideradas

| Stack Avaliada | Pontos Fortes | Motivo da Rejeição para o Núcleo do Orquestrador |
| :--- | :--- | :--- |
| **Rust (`Tokio` + `Axum`)** | Menor consumo de RAM em repouso (`< 10 MiB`), boot abaixo de `5 ms`, binário estático único e acesso direto a syscalls Linux (`setpgid`, `prctl`, `killpg`). | Exigiria construir manualmente supervisão hierárquica de atores, estado concorrente em memória equivalente ao `ETS` + `DETS` transacional e barramento pub/sub de eventos. Onde syscalls POSIX diretas eram indispensáveis (drop irreversível de UID/GID e `kill -pgid`), um helper C11 dedicado resolveu a fronteira com menor complexidade total. |
| **Go (`net/http` + goroutines)** | Binário estático simples de distribuir, forte ecossistema cloud-native e `os/exec` com `SysProcAttr{Setpgid: true}` nativo. | Goroutines não oferecem isolamento de memória por tarefa nem árvores de supervisão com reinício seletivo; um `panic` não recuperado encerra o processo inteiro, e a persistência local exigiria acoplar SQLite ou BoltDB com cache concorrente próprio. |
| **Node.js / TypeScript** | Familiaridade ampla na comunidade web e compartilhamento de linguagem com o código da console. | Event loop single-threaded sujeito a pausas sob ingestão pesada de logs, compressão GZIP e múltiplos clientes SSE concorrentes, além de exigir addons nativos C++ para armazenamento embarcado e controle fino de credenciais POSIX. |
