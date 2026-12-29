---
title: "Checkout de Código com Conectores SCM"
slug: "step-checkout-scm"
sidebar_position: 2
category: "guia-de-steps-e-dag"
order: 2
version: "0.9.0"
---

# Checkout de Código com Conectores SCM

Qualquer step de uma pipeline pode materializar o código-fonte de um repositório Git remoto antes de rodar seus comandos shell. Ao declarar o bloco `source` no step, o Wally West resolve as credenciais do provedor no cofre `AES-256-GCM`, executa um clone raso (`--depth 1`) da revisão solicitada e entrega a árvore pronta como diretório corrente de trabalho.

![Configuração de checkout SCM no Inspector do Step](/docs/img/studio-step-checkout-scm.png "Seleção de conector SCM, repositório e branch/tag/commit no Inspector")

## Configurando o Bloco `source` no Step

No Studio de Pipelines (`#/pipelines/new`), selecione o step desejado e expanda a gaveta **`Opções avançadas do step`** no Inspector do Step. Em **Conector SCM (source opcional)**, escolha um dos quatro provedores suportados (`gitlab`, `github`, `azuredevops` ou `bitbucket`), informe o caminho em **Repositório SCM** (`organizacao/projeto`, sem `.git` obrigatório) e a revisão alvo em **Branch / Tag / Commit** (nome de branch, tag ou SHA completo de commit). Para definir filtros de branch e periodicidade da pipeline, expanda a gaveta **`Gatilhos, Agenda & Webhooks`**.

> [!NOTE]
> Por segurança e reprodutibilidade (`WallyWest.Scm.revision_ok?/1`), o valor literal `"HEAD"` e sequências contendo `".."` são rejeitados com `422 INVALID_SOURCE`. Informe explicitamente a branch (como `"main"`), tag (`"v0.1.0"`) ou hash hexadecimal do commit.

Exemplo completo de pipeline com checkout autenticado, filtro de branches para webhooks e agendamento periódico:

```json
{
  "name": "build-portal-corporativo",
  "branches": ["main", "release/v1"],
  "every_seconds": 3600,
  "steps": [
    {
      "key": "audit-e-build",
      "name": "Clonar e Compilar Portal",
      "timeout_seconds": 300,
      "source": {
        "provider": "gitlab",
        "repo": "plataforma/portal-web",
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

## Como o Checkout Protege o Token SCM

O clone executado por `WallyWest.Scm.materialize/2` nunca interpola tokens na URL HTTPS (`https://token@host/...` é proibido) nem grava credenciais em `.git/config` no disco. Em vez disso, o motor executa quatro comandos Git determinísticos (`git init --quiet`, `git remote add origin`, `git fetch --depth 1 origin <revision>` e `git checkout --detach FETCH_HEAD`) injetando a autenticação exclusivamente no ambiente efêmero do subprocesso `git`:

| Variável Efêmera do `git` | Papel de Segurança |
| :--- | :--- |
| `GIT_TERMINAL_PROMPT=0` | Impede travamento do worker aguardando prompt interativo em caso de token expirado. |
| `GIT_CONFIG_KEY_0=http.<origem>/.extraheader` | Restringe o cabeçalho `Authorization` exatamente ao esquema, host e porta do conector configurado, evitando vazamento em redirecionamentos HTTP para outros domínios. |
| `GIT_CONFIG_VALUE_0=Authorization: Basic ...` | Transporta o token codificado apenas na memória do processo `git`, invisível em `ps aux` / `/proc/<pid>/cmdline`. |

Na mesma run, o primeiro step que pede um par `(provider, repo, revision)` faz um único `git fetch` de rede para um espelho em `WALLY_SCM_OBJECT_DIR` (padrão `<dir do DETS>/scm-objects`). Cada step continua com workdir próprio: o seguinte reaproveita o objeto com `git clone --no-hardlinks` desse espelho e não chama `git fetch` de novo. O espelho não é o diretório mutável de nenhum step.

Assim que o `checkout` termina, o motor ajusta as permissões da árvore de trabalho para leitura/escrita pelo usuário `wally-step` (`uid 1001`) e remove `GIT_CONFIG_COUNT`, `GIT_CONFIG_KEY_0` e `GIT_CONFIG_VALUE_0` antes de iniciar os comandos do step. Como a imagem runtime configura `git config --system --add safe.directory '*'`, os comandos do step podem executar consultas `git log` ou `git describe` normalmente mesmo rodando em UID distinto do processo que realizou o fetch.

> [!WARNING]
> Se o conector referenciado em `source.provider` ainda não possuir URL base e token configurados em `#/integracoes` (ou via variáveis `WALLY_<PROVIDER>_*`), o job falha imediatamente sem tentar acesso anônimo, gravando `status: "failed"`, `source_status: "open"` e `error: "CONNECTOR_NOT_CONFIGURED"`.

## Filtro de Branches em Webhooks e Agendamento `every_seconds`

No nível raiz da pipeline, parâmetros opcionais controlam quando o grafo é disparado automaticamente:

1. `branches`: lista de branches aceitas durante a ingestão de `POST /api/v1/webhooks/:provider?pipeline_id=<id>`. Quando a lista está vazia (`[]`), pushes em qualquer branch disparam a pipeline. Quando preenchida (ex.: `["main"]`), eventos em outras branches recebem resposta HTTP `202` com `{"status": "ignored", "reason": "BRANCH_FILTER"}` sem consumir slots do scheduler. Tanto `"main"` quanto `"refs/heads/main"` são reconhecidos automaticamente.
2. `every_seconds`: inteiro positivo (`>= 1`) que registra uma regra persistente de agendamento recorrente em `WallyWest.Queue`. A cada segundo (`tick`), `WallyWest.Dispatcher` verifica regras vencidas (`next_fire_at <= now`), gera uma ocorrência de trigger `kind: "schedule"` e reagenda o próximo disparo. Para remover o agendamento, atualize a pipeline com `"every_seconds": null`.
3. `schedule`: agenda cron aditiva. Não combine com `every_seconds` na mesma definição (`422 INVALID_SCHEDULE`).

```json
"schedule": {"cron": "0 2 * * 1-5", "timezone": "America/Sao_Paulo"}
```

O cron tem 5 campos: minuto, hora, dia do mês, mês e dia da semana. Aceita `*`, lista `1,3`, intervalo `1-5` e passo `*/15`. Campo inválido recusa a pipeline. `timezone` omitido vale `America/Sao_Paulo`. O runtime desta imagem não traz base IANA (`Calendar` fica em UTC-only); nesse caso `America/Sao_Paulo` usa UTC-3 fixo, sem horário de verão. O próximo disparo (`next_fire_at`) é gravado no DETS. Restart não recalcula um horário já persistido: se o processo voltar às 01:59, o disparo das 02:00 permanece; se voltar depois das 02:00, dispara uma vez e calcula o próximo.
