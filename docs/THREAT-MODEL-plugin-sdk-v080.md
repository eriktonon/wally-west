# THREAT MODEL — SDK de Plugins (Wally West v0.8.0)

- **Escopo**: contrato `docs/ARCHITECTURE-plugin-sdk-v080.md` (ADR-119, 16 seções) confrontado com o código em `main` (`router.ex`, `integrations.ex`, `notifications.ex`, `gate.ex`, `frontend/index.html`) e com os fluxos OAuth 2.1 / S2S do Salus IAM.
- **Modo**: Red Team, somente leitura. Nenhum código nem o contrato foi alterado. Correções ficam como **Emendas propostas** (seção 9).
- **Autor**: Engenharia de Segurança de Aplicações (AppSec Red Team), fundamentado nas referências padrão (OWASP ASVS, WAHH, Zero Trust Networks, Attacking Network Protocols).
- **Legenda de classificação**: **BLOQUEANTE** (corrigir o contrato antes da Onda 1) · **DEVE 1A/1B** (obrigatório na implementação; o contrato já pode ficar como está ou ganha emenda curta) · **DEVERIA** · **ACEITO** (risco residual documentado).
- **Tipo de achado**: `[C]` vulnerabilidade comprovada no código atual · `[M]` misconfiguration/lacuna de contrato · `[R]` risco potencial · `[E]` lacuna de evidência (precisa teste).

---

## 1. Resumo executivo

O desenho é sólido no essencial: iframe `sandbox allow-scripts` sem `allow-same-origin`, `connect-src 'none'`, broker único por `postMessage`, STS próprio com JWT curto, API key hasheada, enum fechado de permissões e allowlist de rotas. A maior parte dos itens pedidos já tem controle no contrato. **Há 4 bloqueantes**, todos corrigíveis com texto normativo (seção 9):

| # | Bloqueante | Onde no contrato | Resumo |
|---|---|---|---|
| **TM-01** | Injeção de linha de requisição/cabeçalho no gateway | §8.1.3–8.1.4 | O `path` é decodificado 1× e a lista de rejeição não inclui CR/LF/controle/espaço. `%0d%0a` vira CRLF na URL repassada ao `:httpc`. Também falta validação de valor dos cabeçalhos repassados (`Content-Type`, `Idempotency-Key`, `If-Match`, `Traceparent`). |
| **TM-02** | SSRF: cliente HTTP dedicado e guard-rails obrigatórios | §8.2, §15 | O resolvedor padrão `extension_blocked_ip?` bloqueia RFC 1918 **incondicionalmente** (o contrato permite privados sob controle). Sem guard-rails, `allow_private=true` tornaria o gateway um proxy autenticado para qualquer serviço da LAN (Qdrant 6333, Proxmox 8006, Docker 2375…) para **todo usuário com `:read`**. |
| **TM-03** | Upgrade silencioso troca `backend.url`, `events`, `extensions` | §4.3 | O re-consentimento só dispara por nova `permission` ou `trusted`. Uma versão nova pode redirecionar todo o tráfego (JWT do usuário + dados) para outro host sem aviso. |
| **TM-04** | `runs:trigger`/`runs:logs:read` em modo *service* e SoD | §5.4, §7.3, §7.4, §6.2 | Com a API key sem OBO e `pipeline_scope:"all"`, o plugin dispara pipelines que o usuário não vê e a autoria do run fica sem identidade humana. `Gate.author_forbidden?` fica fail-closed para todos, ou, se o autor virar `plugin:<id>`, o humano que configurou o plugin aprova o próprio run (bypass de SoD). |

Os demais achados (DEVE 1A/1B, DEVERIA, ACEITO) estão na seção 3 e detalhados por fronteira na seção 4.

**Respostas diretas às perguntas explícitas da tarefa**

1. *O override de `X-Frame-Options`/`frame-ancestors` só em `/plugin-host/*` reabre clickjacking da SPA?* **Não**, desde que seja aplicado **dentro do handler do shell** e nunca por prefixo de caminho (TM-05). O shell só é embutível por `'self'`; a SPA continua `DENY`/`'none'`. Com implementação por prefixo (`register_before_send` + `starts_with?`) há risco de vazamento para outras rotas.
2. *`script-src 'self'` + `/plugin-assets` same-origin permite que um plugin `trusted` injete script além do consentido?* **Não há vetor novo**: o `trusted` já tem execução total no contexto da SPA. O CSP não é fronteira contra ele (seção 8). Um plugin `sandboxed` não consegue executar no host (precisaria de injeção de HTML na SPA; os arquivos dele ficam alcançáveis como `<script src>` same-origin, o que é um *gadget* inofensivo sem XSS prévio, ver TM-30).
3. *O nonce no fragmento vaza por Referer/History?* **Não vaza pela rede** (fragmento nunca é enviado; `Referrer-Policy: no-referrer`; `referrerpolicy="no-referrer"` no iframe). Ele é visível ao próprio plugin (necessário) e ao host. O nonce **não é segredo contra o plugin** e é redundante com a checagem de `event.source`; a defesa real é `source` + MessagePort (TM-06).
4. *RFC 1918 por padrão: risco real?* **Alto** para uma rede privada/LAN com serviços internos sem autenticação (bancos vetoriais, hipervisores, Redis, Docker). Guard-rails em TM-02.

---

## 2. Modelo de adversário e ativos

| Ator | Capacidade | Exemplo |
|---|---|---|
| **A1 Autor de plugin malicioso/negligente** | Controla pacote (JS, manifesto) e o backend do plugin | Plugin de terceiro aprovado pelo admin sem revisão |
| **A2 Usuário autenticado comum (`:read`/`:runs_operate`)** | Chama API e gateway com identidade própria | Colaborador curioso |
| **A3 Atacante de rede (LAN, ou fora via proxy)** | Alcança `/plugin-assets`, `/plugin-host`, JWKS, gateway sem credencial | Host comprometido na LAN |
| **A4 Backend de plugin comprometido** | Recebe tokens STS, usa API key, recebe webhooks | Supply chain no deploy do time dono |
| **A5 Admin com sessão comprometida** | `:iam_admin`: instala/habilita plugin, `grant_trusted` | Roubo de `sessionStorage.wally_admin_token` |
| **A6 Leitor de backup/disco** | Lê `plugins.json`, `.tgz`, backups | Backup vazado |

**Ativos**: sessão/cookie e `admin_token`; dados de pipelines/runs/logs; Vault (`/vault*`); disparo de pipelines (execução de código nos runners); chave STS; API key; `webhook_secret`; integridade do bundle; disponibilidade do Wally; infraestrutura interna alcançável pelo gateway.

**Fatos verificados no código** (base das conclusões):

| Fato | Evidência |
|---|---|
| CSP global da SPA: `default-src 'self'; script-src 'self' 'sha256-C4dY…'; connect-src 'self'; frame-ancestors 'none'; form-action 'self'`; `X-Frame-Options: DENY`; sem `frame-src` (cai em `default-src`) | `router.ex:2764-2788` |
| Cookie de sessão: `HttpOnly; SameSite=Strict` | `router.ex:2518` |
| Token admin fica em `sessionStorage` (`wally_admin_token`) | `frontend/app.js:998-1008` |
| `cross_site_mutation?` só roda quando **não** há `Authorization: Bearer` | `router.ex:2527`, `resolve_auth_context` |
| `local_network` autentica por IP privado quando não há IAM obrigatório nem `WALLY_ADMIN_TOKEN` | `router.ex:2054-2100` |
| Cliente HTTP de propósito geral (`GET/HEAD/POST/PUT/PATCH/DELETE` + streaming contado) exige `WallyWest.PluginHttp` dedicado | `integrations.ex` |
| `extension_blocked_ip?` bloqueia 10/8, 172.16/12, 192.168/16, 100.64/10, 169.254/16, ≥224, ULA, link-local; `::ffff:a.b.c.d` tratado; NAT64/6to4/`::a.b.c.d` **não** | `integrations.ex:2605-2640` |
| Portas `8460..8463` (Salus) bloqueadas por `@salus_internal_ports` | `integrations.ex:76,629` |
| `resolve_pinned_extension_url` resolve DNS a cada chamada e valida **todos** os IPs; rejeita userinfo/fragment e controles na URL | `integrations.ex:551-640` |
| `Plug.Parsers` global com `pass: [json, octet-stream, text/plain, jsonc]`, `length: 1 MiB`, antes do `dispatch` | `router.ex:11-17` |
| Identidade do autor do run = `Gate.identity(ctx)`; SoD em `Gate.author_forbidden?` falha fechado se autor não verificável | `router.ex:866`, `gate.ex:61-76` |
| Backup HTTP: `POST /api/v1/system/backup?download=true` (`vault_manage` ou `iam_admin`) | `router.ex:1199` |
| Não existe `message` listener nem `postMessage` no frontend atual | `grep frontend` |
| `/ui/:file` usa regex `\A[a-z0-9_-]+\.js\z` + `lstat` regular | `router.ex:3093-3113` (modelo para `/sdk/*`) |

---

## 3. Registro consolidado de achados

| ID | Sev. | Tipo | Fronteira | Achado | Seção contrato | Classe |
|---|---|---|---|---|---|---|
| TM-01 | CRÍTICA | [R]→[C] ao implementar | F3 | CRLF/controle via `path` decodificado e valores de cabeçalho | §8.1 | **BLOQUEANTE** |
| TM-02 | ALTA | [C] | F3/F6 | SSRF: cliente HTTP divergente; RFC 1918 sem guard-rails; self-loop; metadata IPv6/CGNAT | §8.2 | **BLOQUEANTE** |
| TM-03 | ALTA | [M] | F4 | Upgrade sem re-consentimento de `backend.url`/`events`/`extensions`/`pipeline_scope` | §4.3 | **BLOQUEANTE** |
| TM-04 | ALTA | [M] | F5 | `runs:trigger`/`logs` em modo service; autoria/SoD | §5.4, §7 | **BLOQUEANTE** |
| TM-05 | MÉDIA | [R] | F1 | Override de XFO/`frame-ancestors` por prefixo vaza ou falha | §4.5 | DEVE 1A |
| TM-06 | MÉDIA | [M] | F1 | `postMessage` host→plugin com `"*"`; objetos não JSON (structured clone), `__proto__`, tamanho | §10.3 | DEVE 1B |
| TM-07 | MÉDIA | [M] | F4 | Extração `:erl_tar` direto em disco não permite validação prévia nem limite real de bytes | §4.4 | DEVE 1A |
| TM-08 | MÉDIA | [M] | F4 | Serviço de assets por caminho de FS; `.pkg.sha256`/dotfiles colidem com metadados do Wally | §2.2 `path`, §4.1, §4.5 | DEVE 1A |
| TM-09 | MÉDIA | [R] | F4 | TOCTOU pós-instalação: hash só verificado no upload/boot | §4.3, §4.5 | DEVERIA |
| TM-10 | MÉDIA | [M] | F4 | SHA-256 do `.tgz` fornecido pelo mesmo canal: dá integridade, não autenticidade | §4.4 | DEVERIA (+ consentimento) |
| TM-11 | MÉDIA | [M] | F1/F2 | Modo `trusted`: exposição real (admin token em `sessionStorage`, API com a sessão do usuário) e persistência | §4.3, §4.5 | DEVE 1A/1B (texto de consentimento + gate por env) |
| TM-12 | MÉDIA | [M] | F1 | Fontes (`font-src 'self'`) falham sob origin `null` (CORS) | §4.5 | DEVE 1A |
| TM-13 | MÉDIA | [M] | F3 | Circuit breaker acionável por usuário (5xx induzido) = DoS do plugin para todos | §8.3 | DEVE 1A |
| TM-14 | MÉDIA | [M] | F3 | `X-Forwarded-For`/`X-Request-Id` spoofáveis; `X-Wally-*` duplicado; `Plug.Parsers` lê corpo antes de auth; `application/gzip` não passa no `pass` | §8.1.4, §4.4 | DEVE 1A |
| TM-15 | MÉDIA | [M] | F3/F6 | `health`/`events_path`/`backend.url` aceitam `..`, `//`, `\`, `%`, `?`; diferencial regex×`URI.parse` | §2.2 | DEVE 1A |
| TM-16 | MÉDIA | [M] | F3 | `http://` para destino não privado expõe JWT e dados em claro | §8.2 | DEVE 1A |
| TM-17 | MÉDIA | [M] | F2 | STS: parser JWS próprio; `crit`/`jku`/`jwk`/`x5u`; rotação de emergência não revoga chave antiga em 24 h | §6.4 | DEVE 1A |
| TM-18 | MÉDIA | [M] | F2 | Arquivo de chave: janela entre `write` e `chmod`; chave privada em `persistent_term` | §6.4 | DEVE 1A |
| TM-19 | BAIXA | [R] | F2/F5 | Token de 60 s sem *binding* (replay de 60 s por quem o vê: logs, sidecars, rede http) | §6.1 | DEVERIA / ACEITO com TLS |
| TM-20 | MÉDIA | [M] | F5 | OBO: tabela de delegações evictável por flood de um usuário; `jti` multiuso; verificação de assinatura redundante e arriscada | §7.4 | DEVE 1A |
| TM-21 | MÉDIA | [M] | F5 | `wally_plg_` nunca deve ir ao Salus/OIDC (inclusive com SDK desligado); falhas sem rate limit por IP; oráculo de prefixo | §7.2 | DEVE 1A |
| TM-22 | MÉDIA | [M] | F5/F6 | `webhook_secret` em claro no backup e em `plugins.json`; entropia não especificada | §4.2, §16.6 | DEVE 1A |
| TM-23 | MÉDIA | [M] | F5 | Corpo de `runs:trigger` sem esquema (env/steps/revision arbitrários) | §10.4 `api.fetch` | DEVE 1A/1B |
| TM-24 | BAIXA | [M] | F6 | Webhook: sem `Host`/`Content-Length` fixos, sem teto de resposta lida, `last_error` pode refletir corpo do backend | §9 | DEVERIA |
| TM-25 | MÉDIA | [M] | F1 | `api.fetch` sem quota por plugin: o plugin usa a sessão do usuário para martelar a API | §10.3 | DEVE 1B |
| TM-26 | BAIXA | [R] | F1 | Phishing visual dentro do iframe (`login` falso), `ui.toast` spoofando sistema | §10.4 | DEVERIA 1B |
| TM-27 | BAIXA | [R] | F1 | Exfiltração residual do sandbox: WebRTC, DNS prefetch, self-navigation, GETs same-origin (`img`/`script`) | §4.5 | ACEITO + consentimento; CSP com caminho (DEVERIA) |
| TM-28 | BAIXA | [R] | F4 | Cache `immutable` 1 ano em CDN/proxy compartilhado após `disable`/DELETE | §4.5 | DEVERIA |
| TM-29 | BAIXA | [M] | F4 | Enumeração do digest: registry visível a qualquer `:read`; "capability" é fraca | §4.5 | ACEITO (corrigir texto) |
| TM-30 | BAIXA | [R] | F1 | Arquivos `.js` do plugin sandboxed são carregáveis como `<script>` same-origin (gadget) | §4.5 | ACEITO |
| TM-31 | MÉDIA | [M] | F5/F6 | Privacidade: `sub`/`identity.get` entregam PII a terceiros; `installed_by` (e-mail) visível a todos; logs "redigidos" são best-effort | §5.3, §6.1, §10.4 | DEVE 1A |
| TM-32 | BAIXA | [M] | F5 | Auditoria: `admin_token` é identidade compartilhada; faltam eventos (`plugin.trusted.grant`, `plugin.webhook.pause`, `plugin.reconsent.required`, `plugin.credentials.reveal`) | §5.5 | DEVERIA |
| TM-33 | BAIXA | [R] | F5 | Plugin sandboxed sem `X-Wally-Plugin-Id` no servidor (trusted) escapa do estreitamento; documentar | §5.6 | ACEITO + consentimento |
| TM-34 | MÉDIA | [M] | F4 | Concorrência de instalação (mesma `id`), *staging* órfão, disco; extração fora do GenServer | §4.4 | DEVE 1A |
| TM-35 | BAIXA | [M] | F1 | `/sdk/*` novo handler estático: allowlist exata de 2 nomes; sem listagem; sem symlink | §12(a) | DEVE 1A |

---

## 4. STRIDE por fronteira de confiança

Cada tabela: **S**poofing, **T**ampering, **R**epudiation, **I**nformation disclosure, **D**oS, **E**levation. `P` = probabilidade (B/M/A), `Imp` = impacto. "Teste" é o critério de aceite automatizável (ExUnit = backend; Node VM = harness JS do frontend, `vm` + DOM fake).

### F1 · Navegador host ↔ iframe sandbox (`allow-scripts`, origin `null`)

| ID | STRIDE | Ameaça e vetor concreto | Imp/P | Controle no contrato | Lacuna | Teste de aceite |
|---|---|---|---|---|---|---|
| F1-a | E, I | **Escape do sandbox** por `document.cookie`, `localStorage`, `indexedDB`, `caches`, `serviceWorker.register`, `top.location`, `window.open`, `a[target=_top]`, `form.submit` | Alto/B | §4.5: `sandbox allow-scripts` sem `same-origin`, sem `allow-top-navigation`/`popups`/`forms`; `form-action 'none'`; sandbox duplicado (atributo + CSP header) | Nenhuma. Observação: o CSP `sandbox` no **header** do shell garante o isolamento mesmo se o shell for aberto em aba própria | **Browser real (Playwright, E2E Onda 2)**: dentro do iframe executar cada API e afirmar `SecurityError`/`undefined`. **Node VM (unitário)**: o `plugin-host.js` constrói o iframe com `sandbox === "allow-scripts"` **exatamente** (`getAttribute("sandbox").split(" ")` igual a `["allow-scripts"]`), `allow === ""`, `referrerpolicy === "no-referrer"`. **ExUnit**: header CSP do shell começa com `sandbox allow-scripts;` e **não** contém `allow-same-origin`, `allow-top-navigation`, `allow-popups`, `allow-forms`, `allow-modals`, `allow-downloads` |
| F1-b | I | `fetch`/`XHR`/`WebSocket`/`EventSource`/`sendBeacon` para fora | Alto/B | `connect-src 'none'` | `WebSocket` e `EventSource` seguem `connect-src`; OK. WebRTC **não** é coberto (TM-27) | ExUnit: CSP do shell contém `connect-src 'none'` e `default-src 'none'`. E2E: `new WebSocket("ws://127.0.0.1")` e `fetch` falham |
| F1-c | I | **Exfiltração por CSS** (`background:url()` com dados, seletores de atributo) | Baixo/B | `style-src 'self'`; `img-src 'self' data:` (destino só o próprio Wally) | `img-src 'self'` permite `GET` same-origin sem credencial de cookie (Strict), porém em modo `local_network` o request é autenticado por IP. Canal só de escrita (não lê resposta), sem exfiltração para terceiros | Aceito (TM-27). Opcional DEVERIA: CSP com caminho |
| F1-d | E | **Clickjacking da SPA reaberto** pelo override de `X-Frame-Options`/`frame-ancestors` | Alto/B | §4.5: override só em `/plugin-host/*`, `'self'` | **TM-05**: "ou sob `register_before_send`" convida a implementação por prefixo de `request_path`. Rotas como `/plugin-host/%2e%2e/api/v1/health` ou `//plugin-host` podem herdar `SAMEORIGIN`/`'self'` ao divergir do `path_info` do `Plug.Router` | ExUnit: `GET /plugin-host/%2e%2e/api/v1/health`, `GET //plugin-host/x`, `GET /plugin-host` (404), `GET /plugin-host/<id>/<shaErrado>/shell.html` (404) devem manter `x-frame-options: DENY` e `frame-ancestors 'none'`. Só a resposta 200 do shell tem `SAMEORIGIN`/`'self'`. `/` e `/api/v1/*` idem |
| F1-e | T | Plugin navega o próprio iframe (meta refresh, `location=`) para outra URL | Médio/M | §16.8: descartar se `ready` não chega em 5 s | **Depois do `ready` não há detecção**. O CSP **da SPA** (`default-src 'self'` → `frame-src`) já bloqueia navegação do iframe para origem externa (compensação existente, deve virar requisito) | Node VM: após `ready`, simular `load` do iframe (src fora de `/plugin-host/<id>/<sha>/shell.html`) e afirmar remoção do iframe. ExUnit/E2E: a SPA não define `frame-src` externo (teste de igualdade do `@csp_header`, já em §14.8) |
| F1-f | S | Navegação para o shell de **outro plugin** com o mesmo fragmento (código do plugin B rodando na janela alocada ao A) | Baixo/B | `init` único, `ready` único | O código B só recebe `perms` de A; sem escalonamento. Corrigido de forma geral por MessagePort + `load` único (E-06) | Node VM: segundo `ready` na mesma janela é ignorado; `load` duplicado remove o iframe |
| F1-g | D | Iframe consome CPU/memória, `ui.resize` até 4000 px | Médio/M | §10.3 rate limit, §10.4 clamp | Sem teto de iframes simultâneos, sem `loading="lazy"`; `home.card` pode instanciar N iframes | Node VM: mais de 12 iframes ativos → recusa montar; `ui.resize` > clamp é truncado |
| F1-h | I | **Fontes do plugin não carregam** com origin `null` (fonte é CORS) | Funcional | §4.5 não emite `Access-Control-Allow-Origin` | **TM-12**: `/fonts/*` precisa de `ACAO: *` (arquivos públicos) senão a UI do SDK quebra. Não relaxar `/plugin-assets` | ExUnit: `GET /fonts/<arquivo>` responde `access-control-allow-origin: *`; demais rotas não |
| F1-i | S | Phishing dentro do iframe (tela de login falsa, prompt do admin token) e `ui.toast` imitando mensagem do sistema | Médio/M | `textContent` no toast | **TM-26**: não há moldura/rótulo desenhado pelo host que o iframe não consiga imitar | Node VM: o container do plugin tem cabeçalho renderizado pelo host com nome do plugin e selo `sandboxed`; toast é prefixado com `[<plugin>]` |

### F1′ · Protocolo `postMessage` (host ↔ plugin)

| ID | STRIDE | Ameaça e vetor | Imp/P | Controle | Lacuna | Teste |
|---|---|---|---|---|---|---|
| PM-a | S | Frame forjador (outro iframe/`window.open` indireto) envia `request` ao host | Alto/B | §10.3: `event.source === iframe.contentWindow`, `origin === "null"`, nonce | OK. O nonce é redundante com `source` | Node VM: mensagens com `source` de outro objeto, `origin` ≠ `"null"`, nonce errado → sem resposta e sem efeito |
| PM-b | I, E | `targetOrigin "*"` no host→plugin: se o iframe navegou para documento sem confiança, ele recebe `init` | Médio/B | `init` único | **TM-06**: usar **MessageChannel** (porta transferida no `init`); depois do `init` nada trafega com `"*"`. Plugin→host pode usar `targetOrigin` exato (origem do Wally derivável de `document.currentScript.src`) | Node VM: após `init`, nenhuma chamada `contentWindow.postMessage(msg, "*")` (spy); respostas saem por `port.postMessage` |
| PM-c | I | Nonce no fragmento vaza por Referer/History? | Baixo | `Referrer-Policy: no-referrer`; fragmento não vai ao servidor | Sem lacuna. Documentar que o nonce **é visível** ao plugin e não é credencial contra ele | ExUnit: `shell.html` e `/plugin-assets` respondem `referrer-policy: no-referrer`/sem `Referer` em logs (verificar que o log de acesso não registra `#`). Node VM: `iframe.src` contém o nonce **só** após `#` |
| PM-d | S | **Replay do handshake** (`ready` duplicado) | Baixo | `init` único | Declarar `ready` aceito **uma vez por `load`**; segundo → descartado e conta violação | Node VM: dois `ready` seguidos → um `init` |
| PM-e | D | **Flood** | Médio/M | 50 msg/s, 10 violações/10 s | Não há limite de memória prévio ao handler (mensagem de 500 MB já foi alocada pelo navegador). Mitigação: remover iframe ao detectar violação; limite de tamanho só após clonagem | Node VM: 101 mensagens em 1 s → `rate_limited` + remoção ao 10º strike |
| PM-f | T, E | **Structured clone** admite `Map`, `Set`, `Date`, `ArrayBuffer`, `Blob`, `File`, objetos com `__proto__` próprio, ciclos, profundidade enorme. "Tamanho serializado ≤ 1 MiB" não é mensurável sem serializar | Médio/M | §10.3 item (5) | **TM-06**: exigir: valor **JSON puro** (`typeof` ∈ objeto simples, array, string, número finito, boolean, null), `Object.getPrototypeOf(x) === Object.prototype`, profundidade ≤ 8, ≤ 1000 chaves, chaves proibidas `__proto__`, `constructor`, `prototype`; medir com `JSON.stringify` em `try/catch`; copiar para `Object.create(null)`/`Object.fromEntries` antes de usar | Node VM: payloads `{"__proto__":{"admin":true}}`, `{"constructor":{"prototype":{...}}}`, `new Map()`, ciclo, profundidade 10 000, string de 2 MiB → `bad_request` e `({}).admin === undefined` depois |
| PM-g | E | `method` fora da lista, `params` com chaves extras, `api.fetch` com `path` `/api/v1/../vault`, `?`/`#`/CR/LF no `path` | Alto/M | §10.4 lista fechada, §5.6 allowlist | `path` precisa de **regex por rota** (não `startsWith`), e `query` apenas via objeto→`URLSearchParams`. Allowlist no servidor deve casar com `conn.path_info` normalizado do `Plug.Router`, nunca prefixo de string | Node VM + ExUnit: lista de 40 caminhos hostis (`/api/v1/../vault`, `/api/v1/pipelines/%2e%2e/vault`, `/api/v1/pipelines?x=1#`, `/api/v1/pipelines\r\nX:y`) → `plugin_scope_denied`/`bad_request`; HTTP direto com `X-Wally-Plugin-Id` em `/api/v1/vault`, `/audit`, `/system/backup`, `/plugin-packages` → 403 |
| PM-h | T | Plugin sobrescreve `window.WallyPluginSDK`, `parent.postMessage` | — | — | O SDK **não é fronteira de segurança**; enforcement 100 % no host. Registrar como norma e testar com fuzz do protocolo cru (sem SDK) | Node VM: harness que fala o protocolo cru (sem SDK) com 200 mensagens aleatórias não produz chamada fora da allowlist |
| PM-i | S | Iframes irmãos (`home.card` com vários plugins) enviam mensagens entre si via `parent.frames[i]` | Baixo | — | Resolvido por MessagePort (canal privado) | Node VM: SDK ignora `message` em `window` (só usa a porta) |

### F2 · Host (SPA) ↔ backend do Wally (`/api/v1/*`, assets, registry)

| ID | STRIDE | Ameaça e vetor | Imp/P | Controle | Lacuna | Teste |
|---|---|---|---|---|---|---|
| F2-a | E | Plugin `trusted` com cookie/`admin_token` do usuário: DOM completo, `fetch` same-origin, `sessionStorage.wally_admin_token` | **Crítico**/A (por definição) | §4.5 `grant_trusted`, §16.10 selo | **TM-11**: contrato não lista a exposição real nem tem gate fora de banda; um admin com sessão comprometida (A5) instala `trusted` e obtém backdoor JS para **todos** os usuários | ExUnit: com `WALLY_PLUGIN_ALLOW_TRUSTED` ≠ `1`, `enable` com `grant_trusted:true` → 409 `trusted_disabled_by_operator`. Node VM: registry com `isolation:"trusted"` mas `granted_trusted:false` → host monta em iframe |
| F2-b | E | `isolation` do registry vem do **manifesto**, não do concedido | Alto/B | §4.3 `isolation_effective` | `plugin-registry` (§12) retorna `isolation`: MUST ser `isolation_effective` | ExUnit: manifesto `trusted` sem `grant_trusted` → `plugin-registry` devolve `"sandboxed"` |
| F2-c | T | Host injeta `<script src=entry_url>` com valor vindo do servidor | Médio/B | CSP `script-src 'self'` | Host MUST validar `entry_url` com regex `^/plugin-assets/<id>/<64hex>/<path>$` antes de injetar | Node VM: `entry_url` = `https://evil/x.js`, `//evil/x.js`, `/api/v1/x`, `javascript:` → recusa |
| F2-d | I | `GET /plugin-packages/:id` e `/plugin-registry` expõem a todo `:read` o `installed_by` (e-mail), saúde e digests | Baixo/M | §5.1 | **TM-31/29**: omitir `installed_by` para não-admin | ExUnit: usuário `:read` não recebe `installed_by` |
| F2-e | S | `X-Wally-Plugin-Id` forjado pelo cliente | Baixo | §5.6 só estreita | Plugin inexistente/disabled → 403 (ok). Garantir que cabeçalho com id de **outro** plugin não amplia nada e que `plugin_key` com `X-Wally-Plugin-Id` diferente → 403 | ExUnit: `plugin_key` do plugin A + header do plugin B → 403 `plugin_scope_denied` |
| F2-f | I | Modo `local_network`: qualquer host da LAN vira usuário e recebe token STS | Médio/A | §6.3 (documentado) | Mesmo nível de confiança já existente | ACEITO. Teste: `act.method == "local_network"` e plugin de referência trata como não autenticado |
| F2-g | D | `Plug.Parsers` lê JSON (≤ 1 MiB) **antes** da autenticação; `application/gzip` cai em `UnsupportedMediaTypeError` (415) | Médio/A | §4.4 | **TM-14**: 1A precisa adicionar `application/gzip` ao `pass` e garantir que o upload só lê o corpo **depois** de `:iam_admin` (autorizar antes de `read_body`) | ExUnit: `POST /plugin-packages` sem credencial com 5 MiB → 401 sem consumir o corpo (medir com `Plug.Test` stream); com credencial e `application/gzip` → não 415 |

### F3 · Wally ↔ backend do plugin (gateway, health, STS)

| ID | STRIDE | Ameaça e vetor | Imp/P | Controle | Lacuna | Teste |
|---|---|---|---|---|---|---|
| F3-a | T, E | **Request-line/header injection**: `/api/v1/x/p/a%0d%0aX-Evil:1`, `%20HTTP/1.1%0d%0a…`, `%00`, espaço; `Content-Type: x\r\nHost:y`; `Idempotency-Key`/`Traceparent` com controle | Alto/M | §8.1.3 rejeita `..`, `//`, NUL, `\`, `%2e`, `%2f` | **TM-01 BLOQUEANTE**: faltam CR, LF, TAB, demais C0, DEL, espaço, `#`, `?` no `path` pós-decodificação; falta **recodificação** estrita do caminho; falta gramática dos valores de cabeçalho repassados | ExUnit com backend de teste (`:gen_tcp` que registra bytes crus): 25 caminhos hostis → 400 `bad_request`, **zero** bytes chegam ao backend; caminhos válidos com `%C3%A9` chegam recodificados (`%C3%A9`); `Content-Type` com CRLF → 400; backend vê exatamente 1 `Host`, 1 `Content-Length` |
| F3-b | T | **Smuggling**: `Transfer-Encoding: chunked` + `Content-Length` do cliente; `Expect: 100-continue`; `Connection: keep-alive` | Médio/B | §8.1.5 remove `TE`, `Connection`, `Content-Length` original | Cliente `:httpc` recalcula `Content-Length`; cabeçalhos `Transfer-Encoding`/`Expect` precisam estar **na lista de remoção explícita** além do "não listado" | ExUnit: pedido com TE+CL conflitantes não chega com TE ao backend; backend vê `Content-Length` = bytes reais, `Connection: close` |
| F3-c | S | **`X-Wally-Plugin-Token`/`X-Wally-*` spoofado pelo cliente** e cabeçalhos duplicados | Alto/M | §8.1.5 remove `X-Wally-*` de entrada; §14.17 | Deve ser **case-insensitive** e tratar duplicatas (não anexar). `X-Forwarded-For` MUST vir de `conn.remote_ip` (não do XFF recebido) salvo *trusted proxy* configurado | ExUnit: enviar `x-wally-plugin-token`, `X-WALLY-PLUGIN-ID`, `X-Wally-On-Behalf-Of`, dois `X-Request-Id`, `X-Forwarded-For: 1.2.3.4` → backend vê token legítimo único, id correto, XFF = IP real |
| F3-d | I | `Authorization`/`Cookie` do usuário vazam | Crítico/B | §8.1.5 | OK (lista fechada). Manter teste | §14.17 |
| F3-e | E | **SSRF**: `backend.url` para metadata `169.254.169.254`, `100.100.100.200` (Alibaba, CGNAT), `fd00:ec2::254` (AWS IPv6, ULA), `192.0.0.192` (OCI), NAT64 `64:ff9b::a9fe:a9fe`, 6to4, `::ffff:169.254.169.254`, `0x7f.1`, `2130706433` | Alto/M | §8.2 | **TM-02**: com `allow_private=true`, ULA `fc00::/7` fica permitido ⇒ `fd00:ec2::254`; `100.64/10` precisa continuar **bloqueado** (inclui Alibaba) ou ser `allow_cgnat` explícito; NAT64/6to4 não cobertos hoje | ExUnit parametrizado (função pura do validador de IP) com ~40 literais; `Application.put_env(:wally_west, :plugin_allow_private, true)` e `false` |
| F3-f | E | **Pivô para infra interna** (Qdrant 6333/6334, Proxmox 8006, Docker 2375/2376, K8s 6443/10250, etcd 2379, Redis 6379, Postgres 5432, SSH 22, Wally 8080 e portas de runner/controller, Salus 8460-8463) | Alto/M | `deny_ports` só para Wally | **TM-02**: sem lista de portas de infra, sem confirmação do admin do **IP resolvido**, sem allowlist | ExUnit: `backend.url` com cada porta da lista → `backend_url_blocked` mesmo com `allow_private`; `enable` sem `backend_ack` com host/IPs → 422 `backend_ack_required` |
| F3-g | E | **Self-loop**: `backend.url` = IP LAN do próprio Wally (ou o proxy reverso na frente dele); o Wally chama a si mesmo com `remote_ip` privado e **sem cookie** ⇒ `local_network` (se `WALLY_ADMIN_TOKEN` ausente e IAM não obrigatório) | Médio/B | §8.2 "porta de escuta do Wally" | Bloquear `(qualquer IP de interface local) × (porta de escuta)` e adicionar `X-Wally-Hop` anti-laço (rejeitar 508 se entrar com ele) | ExUnit: `backend.url=http://<ip local>:<porta>` → bloqueado; request com `x-wally-hop` → 508 |
| F3-h | I | **DNS rebinding** | Alto/B | §8.2 pinning por requisição | OK **se** o cliente novo reutiliza `resolve_pinned_extension_url`; `health`, webhook e gateway MUST usar o mesmo caminho. Estender o resolvedor com `allow_private`, **não** copiar | ExUnit: resolver mock que alterna público→`127.0.0.1` entre chamadas; segunda chamada bloqueada; conexão feita no IP validado (backend de teste vê o IP pinado) |
| F3-i | E | **Redirects**, esquemas (`file:`, `gopher:`), userinfo | Médio/B | §8.1.7; regex `[^/@\s]` | `URI.parse` em `parse_extension_url_syntax` já rejeita userinfo/fragmento. TM-15: o regex do schema aceita `\`, `%`, `?`; usar **só** o parser canônico | ExUnit: `http://a\@127.0.0.1/`, `http://127.0.0.1#@x`, `http://x:80@y`, `http://[::1]/`, `http://xn--…` unicode → 422 `backend_url_blocked`/`manifest_invalid` |
| F3-j | I | `http://` para IP público: JWT, corpo e dados em claro na rede | Médio/M | — | **TM-16** | ExUnit: `http://` + IP público/DNS público → 422 (`https_required`); `http://` privado OK |
| F3-k | D | **Slowloris** no gateway (cliente lento mantém processo) e backend lento | Médio/M | §8.1.6 timeouts de conexão e total | Falta `read_timeout` na leitura do corpo do cliente (`Plug.Conn.read_body(length:, read_timeout:)`) e concorrência máxima por plugin (ex. 64 em voo) | ExUnit: cliente que envia 1 B/s é cortado ≤ `read_timeout`; 65ª requisição simultânea → 429 |
| F3-l | D | **Circuit breaker armado por usuário**: 5 pedidos que provocam 500 no backend derrubam o plugin 30 s para todos | Médio/A | §8.3 (4xx não conta) | **TM-13**: contar só timeout/erro de conexão/`502-504`; `500` do backend com corpo da aplicação não conta; exigir ≥ 3 principais distintos ou sondagem de `health` para abrir; rate limit por principal antes do breaker | ExUnit: 10 respostas 500 de **um** principal não abrem o circuito; 5 timeouts de 3 principais abrem |
| F3-m | I | Resposta do backend vira XSS/CSRF no domínio do Wally | Alto/B | §8.1.8 (`CSP default-src 'none'; sandbox`, tipos fechados, `attachment`) | OK. Garantir `content-type` com parâmetros anômalos (`; charset=utf-7`) normalizado | ExUnit: backend devolve `text/html`, `image/svg+xml`, `application/json; charset=utf-7` → `octet-stream`+`attachment` ou JSON normalizado; `Set-Cookie` removido |
| F3-n | I | **Logs**: URL com query, cabeçalhos, JWT em `Logger`/telemetria/`last_error` | Médio/M | §5.5 (auditoria sem segredos) | **TM-31**: MUST NOT logar query string, cabeçalhos `X-Wally-*`, corpo; erros de `:httpc` sanitizados | ExUnit: `ExUnit.CaptureLog` durante falha do backend não contém o JWT, a API key nem o valor da query |

### F4 · Admin ↔ upload e supply chain do pacote

| ID | STRIDE | Ameaça e vetor | Imp/P | Controle | Lacuna | Teste |
|---|---|---|---|---|---|---|
| F4-a | T, E | **Tar slip / symlink / hardlink / dispositivo / duplicatas / colisão de caixa** | Alto/M | §4.4.3 (a)-(e) | O controle correto exige **validar antes de gravar**: `:erl_tar.extract/2` grava em disco e interpreta links; "contar bytes durante a extração" não é implementável com ele. **TM-07** (E-07): inflar com limite, `:erl_tar.table/2`, extrair **em memória** e gravar com `File.open([:write, :exclusive])` em caminhos reconstruídos | ExUnit gerando tarballs com `:erl_tar.add/4`+cabeçalho manual: `../x`, `/etc/passwd`, `a/../../b`, symlink `a -> /etc`, hardlink, FIFO, `a` e `A`, duplicata, nome 129 chars, 9 segmentos, `\`, NUL, `./x`, `x//y`, arquivo `setuid`; afirmar `forbidden_entry_type`/`path_traversal`/`invalid_package` e **diretório de staging vazio ou removido** e nenhum arquivo novo fora de `plugins/.staging-*` |
| F4-b | D | **Gzip bomb** (1 bit → GiB), gzip multi-membro, *trailing garbage*, tar com `size` mentindo | Alto/M | §2.4, §4.4.3(c) | Mesma lacuna: `:zlib.safeInflate/2` em laço com teto de **20 MiB + 1 MiB de overhead tar**; recusar gzip multi-membro | ExUnit: 4 KiB de gzip que expande a 1 GiB → 413 `package_unpacked_too_large` com pico de memória < 64 MiB (`:erlang.process_info(self(), :memory)` ou `:erlang.memory(:total)` delta) |
| F4-c | T | **SHA-256 do `.tgz` vs digest por arquivo** | Médio/B | §4.4.2 + §2.1.4 | Hash por arquivo é verificado **depois** da extração (ok) e o manifesto vem dentro do `.tgz` já fixado. Falta: comparar `X-Wally-Package-Sha256` em tempo constante **sobre os bytes lidos** (não sobre o arquivo em disco relido) | ExUnit: hash correto mas 1 byte alterado no corpo → 422 |
| F4-d | S | **Autenticidade**: o hash vem do mesmo canal do pacote (CLI calcula do arquivo local) | Médio/M | §4.4.2 | **TM-10**: dá integridade, não autenticidade. Documentar; DEVERIA: `--sha256` deve ser fornecido **fora de banda** (release do time dono) e a UI mostra `vendor`/`homepage`/digest para o admin conferir; assinatura Ed25519 opcional do pacote (v0.9) | Docs. ExUnit: `bin/wally plugins install` sem `--sha256` falha (sem calcular automaticamente) |
| F4-e | T | **TOCTOU** entre verificação e uso | Médio/B | `rename` atômico após validação | (i) *staging* em dir 0700 (ok); (ii) após o `rename`, o servir lê do FS sem reverificar; (iii) arquivo trocado por quem tiver acesso ao disco | **TM-09**: manter em ETS `{path → sha, size, mtime}` do manifesto; no primeiro serviço por boot **e** a cada 15 min reverificar `size/mtime`; divergência → `invalid` + `plugin.package.rejected` |
| F4-f | T | **Content-Type sniffing / HTML/SVG com script** | Alto/B | §2.1.5 (sem `.html`), §4.5 (tipo fixo, `nosniff`, CSP `sandbox; default-src 'none'`) | `.svg` com `<script>` só executa em navegação direta (CSP sandbox cobre) ou `<object>`/`<iframe>` (fora do CSP do shell). `.json`/`.txt` fixos. Faltam: detecção de **polyglot** (arquivo `.js` que começa com `<!doctype`/`<svg`) e proibir `.svg` com `<script`, `on*=`, `<foreignObject`, `href=javascript:` (rejeitar no install) | ExUnit: `.svg` com `<script>`/`onload=` → 422 `asset_unsafe_content`; `.png` com cabeçalho HTML → 422 (magic bytes por extensão); `.js` com BOM+`<html` → 422 |
| F4-g | E | **Troca de versão sem re-consentimento** | Alto/M | §4.3 (só `permissions`/`trusted`) | **TM-03 BLOQUEANTE**: incluir `backend.url`, `events`, `extensions` novas/pontos novos, `isolation`, `pipeline_scope` implícito | ExUnit: upgrade 1.0.0→1.1.0 muda só `backend.url` → `disabled`+`needs_reconsent` (campo `reconsent_reasons:["backend_url"]`); muda só `title` → permanece `enabled` |
| F4-h | T | **Downgrade/rollback** | Médio/B | §4.3 (`version_not_newer`) | Desinstalar+reinstalar versão antiga vulnerável é possível (ação de admin; auditado). Manter `highest_seen_version` por `id` por 90 dias após DELETE e exigir `force_downgrade:true` com `plugin.downgrade` auditado (DEVERIA) | ExUnit: DELETE + install de versão menor → 409 `version_downgrade_blocked` |
| F4-i | E | Nomes reservados: pacote contém `.pkg.sha256` ou arquivo com ponto inicial | Médio/M | schema `path` permite `.`inicial | **TM-08**: rejeitar segmentos iniciados por `.`; servir **só** caminhos presentes no manifesto (mapa em ETS), nunca resolver caminho do cliente no FS | ExUnit: pacote com `.pkg.sha256` → `invalid_package`; `GET /plugin-assets/<id>/<sha>/.pkg.sha256` → 404; `GET …/%2e%2e%2fplugins.json` → 404 |
| F4-j | D | Instalações concorrentes (mesma `id`), *staging* órfão, disco | Médio/B | §4.4 | **TM-34**: extração/validação em `Task` supervisionada, **lock por `id`**, concorrência global = 1 upload, limpeza de `.staging-*` no boot e em `after` | ExUnit: dois uploads simultâneos do mesmo `id` → um 201, outro 409 `install_in_progress`; `kill` no meio → `.staging-*` removido no boot |
| F4-k | I | Segredos dentro do bundle | Médio/M | §4.5(b) norma | Scanner de segredos no install (regex AKIA, `-----BEGIN`, `wally_plg_`, JWT) → `asset_contains_secret` (DEVERIA) | ExUnit: bundle com `wally_plg_xxxxxxxx_…` → 422 |

### F5 · `plugin_key` / OBO ↔ API do Wally

| ID | STRIDE | Ameaça e vetor | Imp/P | Controle | Lacuna | Teste |
|---|---|---|---|---|---|---|
| F5-a | E | **API key vira admin** | Crítico/B | §7.3 cláusulas fechadas; allowlist antes do roteamento | Ok. Atenção: `permission_allowed?(_, _) -> false` hoje; cláusulas novas devem vir **antes** do `_` e a de `:read` não pode casar por acidente com `method` string nula | ExUnit: matriz `plugin_key × {:read,:runs_operate,:iam_admin,:vault_manage,:pipelines_write,:token_api}`; chamadas HTTP a `/vault*`, `/tokens*`, `/system/backup`, `/audit`, `/extensions*`, `/integrations*`, `/plugin-*` → 403 |
| F5-b | E | **`runs:trigger` por plugin dispara pipeline que o usuário não vê** (service mode + `pipeline_scope:"all"`) e **SoD** | Alto/M | §5.6/§7.3/§7.4 | **TM-04 BLOQUEANTE**: gatilho só com OBO; `triggered_by` = identidade do **usuário** (`Gate.identity(snapshot)`) + `via_plugin`; service mode sem permissão de trigger nem `runs:logs:read` | ExUnit: (1) `plugin_key` sem OBO `POST` trigger → 403 `obo_required`; (2) com OBO de usuário U → `run.triggered_by.principal_id == U`, `run.via_plugin == id`; (3) U tenta aprovar o gate do run com `forbid_trigger_author:true` → `Gate.author_forbidden?` = true; (4) U sem ACL na pipeline → 403 mesmo com `pipeline_scope:"all"` |
| F5-c | S | **Confused deputy**: backend reaproveita `X-Wally-On-Behalf-Of` de outro usuário/plugin; replay dentro de 60 s | Médio/M | §7.4 `jti`, `aud`, `exp` | **TM-20**: (i) `aud` MUST igualar o plugin da API key; (ii) `jti` **multiuso** até `exp` (aceito; usar `max_uses` por `jti` = 200 e janela 60 s); (iii) autoridade é a ETS (`jti → registro`), **não** a assinatura; se verificar assinatura, parser estrito; (iv) quotas por `sub` e por plugin na tabela | ExUnit: OBO com `jti` de outro plugin → 401; token expirado → 401; token adulterado (1 bit) → 401; OBO após `disable` → 401 imediato |
| F5-d | D | **Eviction da tabela OBO**: um usuário gera 10 000 tokens (30 req/s ⇒ 5 min) e expulsa as delegações legítimas | Médio/M | §7.4 teto 10 000 "descarta mais antigas" | Limites por plugin (500) e por `sub` (50); evict **do mesmo `sub`** primeiro | ExUnit: usuário A cria 60 delegações → só as 50 mais recentes dele; a do usuário B permanece |
| F5-e | S | **`wally_plg_` enviado ao Salus/OIDC** (vazamento do segredo ao IdP) quando SDK desligado ou plugin inexistente | Médio/M | §7.2 ordem | **TM-21**: prefixo `wally_plg_` **nunca** cai nas ramificações Salus/OIDC; com `WALLY_PLUGINS_DISABLED=1` → 401 imediato | ExUnit: com Salus mock contando chamadas, `Bearer wally_plg_x` (existente, inexistente, SDK desligado) → 401 e **0** chamadas ao mock |
| F5-f | I | **Brute force/timing do prefixo** (`prefix8` = 32 bits) e DoS por tentativas | Baixo/B | §7.1 256 bits, `secure_compare` | Rate limit **por IP** em falhas; comparar contra hash fictício quando o prefixo não existe (tempo constante) | ExUnit: 20 falhas/10 s do mesmo IP → 429; tempo de resposta (prefixo existente vs. inexistente) sem diferença estatística (≥ 200 amostras, teste frouxo) |
| F5-g | I | Vazamento da API key em log, `audit.jsonl`, backup, crash report | Médio/M | §5.5, §7.1 (hash+salt) | `Authorization` nunca em `Logger`; `plug_crash` metadata filtrada; `credentials` só na primeira resposta | ExUnit: `CaptureLog` com requisição inválida e exceção forçada não contém a chave; `plugins.json` e backup não contêm o valor |
| F5-h | E | Plugin `sandboxed` com `X-Wally-Plugin-Id`: estreitamento só no host; em `trusted` o plugin remove o cabeçalho | Médio/A | §4.5 "best effort" | ACEITO + consentimento (TM-33) | Docs |
| F5-i | R | **Repúdio**: `actor` por `admin_token` é identidade compartilhada (`admin@wally.local`) | Baixo/M | §5.5 | CLI aceita `--actor <nome>` gravado como `claimed_actor` (não verificável) em `plugin.*` (DEVERIA) | ExUnit: evento `plugin.install` com `X-Wally-Actor` registra `claimed_actor` |
| F5-j | E | **`:iam_admin` como único gate de instalação/`grant_trusted`** | Alto/B | §5.1 | Um token admin roubado = código JS em todos os usuários (TM-11). Gate fora de banda (`WALLY_PLUGIN_ALLOW_TRUSTED`) e `WALLY_PLUGINS_INSTALL_ENABLED` (padrão `1`) | ExUnit: com `WALLY_PLUGINS_INSTALL_ENABLED=0` → `POST /plugin-packages` 403 `install_disabled_by_operator` |

### F6 · Webhooks (Wally → backend do plugin) e STS

| ID | STRIDE | Ameaça e vetor | Imp/P | Controle | Lacuna | Teste |
|---|---|---|---|---|---|---|
| F6-a | S | **Forjar webhook** (atacante que vazou `webhook_secret` do backup) | Médio/M | §9.5 HMAC com `t` | **TM-22**: `webhook_secret` ≥ 32 bytes de `:crypto.strong_rand_bytes/1`; não exportar no backup (redigir; restauração marca `needs_credentials_rotate`) | ExUnit: `Backup.create/…` → conteúdo de `plugins.json` no bundle tem `webhook_secret: null`; após restore, `enable` exige `credentials/rotate` |
| F6-b | T | **Replay** | Médio/M | `|now−t|>300 s`, `delivery id` | Responsabilidade do receptor. O SDK de referência (1D) MUST implementar *cache de delivery id* (LRU 10 000/10 min) e `secure_compare` | ExUnit/`cargo test` do exemplo: mesma entrega duas vezes → segunda ignorada; `t` com 301 s → rejeitada |
| F6-c | E | **SSRF na URL do webhook** (`events_path` e `backend.url`) | Alto/M | §9.7 mesmo cliente | **TM-15**: `events_path`/`health` aceitam `/..` e `//`; MUST rejeitar segmentos `.`/`..`, vazios, `%` | ExUnit: manifestos com `events_path:"/../admin"`, `"//evil"` → `manifest_invalid` |
| F6-d | I | **Vazamento entre pipelines** via `pipeline_scope` | Alto/B | §9.3 sem default | Escopo `"all"` deve exibir confirmação textual e entrar em `plugin.enable` auditado; o payload só leva IDs/nome/status/revision (**`revision`/`pipeline_name` podem ser sensíveis**: incluir no texto de consentimento) | ExUnit: evento de pipeline fora do escopo não gera entrega (spy no cliente HTTP); payload não contém `env`, `steps`, `job_log`, `triggered_by.email` |
| F6-e | I | `last_error` das entregas reflete corpo do backend (pode conter dados sensíveis/injeção em UI admin) | Baixo/B | §9.8 | Truncar a 200 chars, sem corpo; renderizar com `textContent` | ExUnit: backend responde 500 com 10 KiB → `last_error` ≤ 200 e sem o corpo |
| F6-f | D | Fila 1000 itens/plugin; 4 concorrentes; retry 3× | Baixo/B | §9.6 | OK. Adicionar teto global de entregas em voo (64) | ExUnit: 50 plugins × 1000 eventos não ultrapassa 64 tarefas |
| F6-g | S | **STS** — confusão de algoritmo, `kid` falso, `jku/jwk/x5u/crit` | Alto/B | §6.1 `alg` fixo, `kid` thumbprint | **TM-17**: no Wally, verificação própria só para OBO e deve ser por **lookup de `jti`**; se houver parser JWS, aceitar só 3 segmentos base64url canônicos, header com exatamente `alg,typ,kid`, assinatura 64 bytes; `kid` só por `Map.fetch` (nunca em caminho de arquivo/consulta) | ExUnit: `alg:"none"`, `alg:"HS256"` com a chave pública como segredo, `kid` de path traversal, cabeçalho com `jwk`/`jku`/`crit`, base64 com padding/não-canônico, 4 segmentos → 401 |
| F6-h | I | Chave privada: arquivo, `persistent_term`, backup | Médio/B | 0600, fora do backup | **TM-18**: criar arquivo com permissão restrita **antes** de escrever (`File.touch` + `chmod` 0600 em dir 0700, depois escrever tmp e `rename`); `umask 077` no processo; aceitar que `persistent_term` é legível por `:sys`/`observer` (ACEITO) | ExUnit: após `PluginHost` iniciar, `File.stat!/1` mostra `mode &&& 0o777 == 0o600` e o diretório 0700; teste cria o arquivo com `umask 022` simulado e confere que nunca houve janela legível (checar `mode` do tmp antes de escrever via hook de teste) |
| F6-i | E | **Chave comprometida**: rotação manual mantém a anterior publicada 24 h | Alto/B | §6.4 | **TM-17**: `POST /plugin-sts/rotate` com `{"revoke_previous":true}` remove a anterior imediatamente (aceita 60 s de tokens inválidos) | ExUnit: após `revoke_previous`, JWKS tem 1 chave; token antigo reprovado no validador de referência |
| F6-j | E | **`aud` confusion** entre plugins | Alto/B | `aud="plugin:<id>"` | Backend de plugin MUST validar `aud`, `iss`, `typ`, `exp`, `nbf`. O guia (Onda 2) e o SDK de referência (1D) com teste negativo | `cargo test`/Node: token de `aud=plugin:b` apresentado ao plugin `a` → 401; `typ` errado → 401 |
| F6-k | I | **Replay de 60 s** do token (visto em log, proxy, rede http) | Baixo/M | `exp 60 s`, `jti` | TM-19: DEVERIA que o backend de referência guarde `jti` por mutações; exigir **TLS** fora de LAN (TM-16). Claim set permanece | Docs; `cargo test` da 1D: segunda mutação com mesmo `jti` → 409 |
| F6-l | I | **Clock skew** | Baixo/B | §16.5 | ACEITO: `iat` exposto para diagnóstico | — |
| F6-m | D | **JWKS público** (`/api/v1/x/.well-known/jwks.json`) sem rate limit | Baixo/B | `Cache-Control: max-age=300` | Rate limit por IP (60/min) | ExUnit: 61º request/min → 429 |

---

## 5. Cobertura dos 14 itens obrigatórios (mapa)

| # | Item | Achados |
|---|---|---|
| 1 | Escape do sandbox, XFO/frame-ancestors | F1-a…i, TM-05, TM-12, TM-27 |
| 2 | `postMessage` | PM-a…i, TM-06, TM-25 |
| 3 | Supply chain do pacote | F4-a…k, TM-07…TM-10, TM-34 |
| 4 | Assets sem credencial | TM-28, TM-29, TM-30, F4-e, F4-i |
| 5 | SSRF | F3-e…j, TM-02, TM-15, TM-16 |
| 6 | Smuggling/header injection | F3-a…c, TM-01, TM-14 |
| 7 | STS | F6-g…m, TM-17…TM-20 |
| 8 | API key | F5-a, F5-e…g, TM-21 |
| 9 | Escalada | F5-b, F5-j, TM-03, TM-04, TM-11 |
| 10 | Webhooks | F6-a…f, TM-22, TM-24 |
| 11 | DoS | F1-g, PM-e, F3-k, F3-l, F5-d, F6-f, F4-b, F4-j |
| 12 | Auditoria | F5-i, TM-32 |
| 13 | LGPD/segredos em logs | F3-n, F5-g, TM-31 |
| 14 | CSP global × trusted | seção 8 |

---

## 6. Análise dedicada: SSRF e RFC 1918 por padrão

**Risco real**: o `path` e a query do gateway são controlados por **qualquer usuário com `:read`** (e o método/corpo por quem tem `:runs_operate`). O destino fixo é `backend.url`. Se o manifesto apontar para `http://10.0.10.20:6333/` (Qdrant sem autenticação) ou para o Docker API, **todo** usuário do Wally ganha leitura/escrita nesse serviço, com resposta de até 4 MiB devolvida. O admin aprova um pacote, não um destino: a tela de enable hoje não mostraria o IP resolvido.

Há ainda quatro divergências entre contrato e código:

1. O gateway exige `GET/HEAD/POST/PUT/PATCH/DELETE`, `Content-Type` repassado, cabeçalhos próprios e *streaming* contado: criar um cliente dedicado `WallyWest.PluginHttp` que chame exclusivamente `Integrations.resolve_pinned_extension_url/2` sem duplicar o resolvedor DNS/IP.
2. `extension_blocked_ip?` bloqueia 10/8, 172.16/12, 192.168/16, 100.64/10 e ULA **sempre**. O contrato quer permitir privados. A flag deve habilitar **apenas** RFC 1918 (`10/8`, `172.16/12`, `192.168/16`) e, opcionalmente, ULA IPv6 própria da LAN, **jamais** `100.64/10`, `169.254/16`, `fd00:ec2::/32`, `192.0.0.0/24`, `198.18/15`, `0/8`, loopback, multicast, NAT64 `64:ff9b::/96`, 6to4 `2002::/16`, Teredo `2001::/32`, `::/96`.
3. Portas: hoje só `8460..8463`. O gateway precisa de uma **lista de portas de infraestrutura** negadas por padrão.
4. Nenhum controle impede o destino de ser o próprio Wally por outro IP/hostname.

**Matriz de decisão (Caminho A vs B) para o padrão de `allow_private`**

| Critério | A: `allow_private=true` + guard-rails (proposta do contrato corrigida) | B: `allow_private=false` + allowlist explícita `WALLY_PLUGIN_BACKEND_ALLOW=cidr/host:port,…` |
|---|---|---|
| Fricção do admin | Baixa; `enable` com `backend_ack` (host+IPs+porta digitados) | Média; configurar env por plugin |
| Risco de pivô interno | Médio (limitado por denylist de portas + ack) | Baixo (só destinos pré-aprovados pelo operador, fora de banda) |
| Exposição a admin comprometido (A5) | Admin pode apontar para qualquer serviço LAN fora da denylist | Admin não consegue; precisa acesso ao deploy |
| Compatibilidade com `cost-explorer` (LAN/cluster) | Total | Total, com 1 linha de env |
| Custo operacional | Nenhum | Baixo |

**Veredito**: B é mais seguro; A com `backend_ack` é aceitável para v0.8.0 porque o usuário já decidiu "o backend é operado pelo time dono". Recomendo **A + (E-02)** como padrão e **B disponível** via `WALLY_PLUGIN_BACKEND_ALLOW` (quando definida, vira allowlist obrigatória). Escolha final do usuário.

---

## 7. Análise dedicada: assets sem credencial e cache

- A "capability" é o digest SHA-256 do `.tgz` — **não é segredo**: o registry (`§12`) o entrega a todo `:read`, e quem tem o `.tgz` (artefato publicado do plugin) o calcula. O controle real é "só a versão `enabled` atual é servida". O texto de §4.5 deve deixar de chamar isso de capability secreta (TM-29).
- Vazamento: fingerprint de plugin/versão instalada por quem já sabe o artefato; sem segredos no bundle (normativo). **Aceito.**
- Cache compartilhado: `public, max-age=31536000, immutable` mantém o JS em proxies/CDN após `disable`/DELETE. O host não monta plugin desabilitado, então o efeito é baixo; porém contradiz "desinstalar revoga". Recomendo `public, max-age=86400` + `ETag` e `Cache-Control: no-store` quando a URL for requisitada por versão **diferente** da atual (404 já cobre). DEVERIA.
- Plugin desabilitado → 404 (correto). `HEAD`/`Range`: responder 200/206 só para caminhos no mapa do manifesto.

---

## 8. CSP global × plugin `trusted` (item 14)

**Conclusão**: `@csp_header` (`script-src 'self' 'sha256-C4dY…'`) e os novos endpoints `/plugin-assets` same-origin **não** adicionam capacidade nova ao plugin `trusted` além do que o admin consentiu, porque o `trusted` já executa como a própria SPA. O CSP deixa de ser fronteira contra ele. Confirmações:

- Sem `unsafe-inline`/`unsafe-eval`/`blob:`/`data:` em `script-src` ⇒ um plugin `sandboxed` não injeta script no host; o `<script src>` do `trusted` só é criado pelo host a partir de `entry_url` validado (F2-c).
- O hash inline (`sha256-C4dY…`) cobre exatamente o script de tema; o plugin não consegue produzir outro inline com o mesmo hash.
- Todos os `.js` de plugins `enabled` ficam acessíveis como `<script src>` same-origin. Isso só é explorável com injeção de HTML prévia na SPA (que já seria XSS com `script-src 'self'` via `/ui/*.js`); nenhum privilégio novo. **Aceito (TM-30).**
- `connect-src 'self'` continua permitindo `fetch` do `trusted` para toda a API do Wally com a identidade do usuário.

**O que o modo `trusted` expõe — texto obrigatório do consentimento** (pt-BR; versão `en` equivalente na 1B). Exigir checkbox explícito e digitação do `id` do plugin:

> **⚠ Modo confiável (trusted) — risco máximo.** Este plugin roda **dentro da página do Wally**, sem isolamento. Ele poderá: (1) ler e alterar todo o conteúdo da tela, incluindo o que você digita (inclusive o **Token Admin** guardado em `sessionStorage` desta aba); (2) fazer **qualquer chamada à API do Wally com a sua identidade e as suas permissões** — Vault, tokens, pipelines, backups, instalação de outros plugins, disparo de execuções — **sem limite de permissões do manifesto**; (3) ler `localStorage`/`sessionStorage` e registrar *service workers* e *caches* no escopo da sua pasta de arquivos; (4) enviar esses dados ao backend do plugin (`<host>`, IPs `<ips>`), a qualquer destino que o próprio Wally alcance e, por WebRTC/DNS, a terceiros. As restrições de `permissions` **não** são aplicadas no servidor a este modo. Conceda apenas a plugins internos **revisados linha a linha**, de autoria confiável, com digest `<sha256>` conferido fora de banda. Removê-lo não apaga o que ele já copiou.

Texto de consentimento do modo `sandboxed` (mínimo): permissões concedidas, **nome/host do backend e IPs resolvidos**, `pipeline_scope`, eventos e o aviso de que o plugin receberá **nome e id do usuário** (`identity.get`, claim `sub`) e, se `runs:logs:read`, **trechos de log redigidos "melhor esforço"**.

---

## 9. Emendas propostas (texto normativo pronto para colar)

> Não editei o contrato. Cada emenda cita a seção e o texto substituto. **E-01…E-04 são BLOQUEANTES.**

### E-01 · BLOQUEANTE · §8.1 itens 3 e 4 (TM-01)

Substituir o item 3 por:

> 3. A URL de destino é construída **somente** por: `base = backend.url` (já canonizada e validada na instalação) + `/` + `segmentos` + `?` + `query`. O gateway MUST: (a) obter `path_info` do `Plug.Conn` (já segmentado e decodificado **1×**) e rejeitar com `400 bad_request` qualquer segmento que seja vazio, `.` ou `..`, contenha `/`, `\`, `%`, NUL, qualquer byte `< 0x20`, `0x7F` ou espaço, ou não seja UTF-8 válido; (b) **recodificar** cada segmento com percent-encoding estrito (conjunto `unreserved` de RFC 3986; todo o resto `%XX` maiúsculo) antes de concatenar; (c) rejeitar `query_string` com tamanho > 4 KiB ou com qualquer byte fora de `[A-Za-z0-9\-._~%!$&'()*+,;=:@/?]` ou com `%` não seguido de 2 hex (`%0d`/`%0a`/`%00` pós-decodificação MUST ser recusados); (d) nunca usar `request_path` bruto. Nenhum byte `\r`, `\n` ou NUL pode alcançar o socket do backend.

Acrescentar ao item 4:

> Os valores repassados MUST obedecer: `Content-Type` ≤ 128 chars, regex `^[A-Za-z0-9!#$&^_.+-]+/[A-Za-z0-9!#$&^_.+-]+(; ?[A-Za-z0-9_-]+=("[^"\r\n]*"|[A-Za-z0-9!#$&^_.+-]+))*$`; `Accept`, `Accept-Language`: ≤ 256 chars, apenas ASCII imprimível; `Idempotency-Key` ≤ 64, `^[A-Za-z0-9_-]+$`; `If-Match`/`If-None-Match` ≤ 256 e sem `\r\n`; `Traceparent` regex W3C `^[0-9a-f]{2}-[0-9a-f]{32}-[0-9a-f]{16}-[0-9a-f]{2}$`; `Tracestate` ≤ 512 ASCII imprimível. Valor inválido ⇒ o cabeçalho é **omitido** (não repassado) e, para `Content-Type`, `400`. `X-Forwarded-For` MUST ser `conn.remote_ip` (substituindo qualquer valor recebido, salvo se `WALLY_TRUSTED_PROXIES` estiver configurado). Cabeçalhos duplicados MUST colapsar para o primeiro valor válido. `Transfer-Encoding`, `Expect`, `Content-Length` do cliente, `Upgrade`, `TE`, `Trailer`, `Via`, `Forwarded`, `X-Wally-*` (qualquer caixa) MUST ser removidos explicitamente. O gateway MUST adicionar `X-Wally-Hop: 1` e responder `508 plugin_gateway_loop` a pedidos que o contenham (verificado antes da remoção de `X-Wally-*`).

### E-02 · BLOQUEANTE · §8.2 e §15 (TM-02, TM-15, TM-16)

Substituir §8.2 por:

> - O gateway, o *health check* e a entrega de webhooks MUST usar **um único** cliente (`WallyWest.PluginHttp`), que MUST chamar `Integrations.resolve_pinned_extension_url/2` (estendida com `opts` — `allow_private: boolean`, `allow_loopback: boolean`, `deny_ports: [port]`, `deny_local_listeners: true`) e **conectar no IP validado** mantendo `Host`/SNI originais. Cópias paralelas do resolvedor são proibidas.
> - `allow_private` (padrão `true`) libera **somente** as faixas RFC 1918 (`10/8`, `172.16/12` e `192.168/16`) e ULA `fc00::/7` **exceto** `fd00:ec2::/32`. MUST permanecer sempre bloqueado, independentemente de qualquer flag: `0.0.0.0/8`, `100.64.0.0/10` (inclui `100.100.100.200`), `169.254.0.0/16`, `fe80::/10`, `192.0.0.0/24`, `192.88.99.0/24`, `198.18.0.0/15`, `224.0.0.0/3`, `ff00::/8`, `::`, `::/96`, `::ffff:0:0/96` (decodificar e aplicar as regras ao IPv4 embutido), `64:ff9b::/96`, `64:ff9b:1::/48`, `2002::/16`, `2001::/32`, `fd00:ec2::/32`, `168.63.129.16/32`, `192.0.0.192/32`, e loopback salvo `WALLY_PLUGIN_ALLOW_LOOPBACK=1`.
> - Portas sempre negadas (lista `@infra_denied_ports`, extensível por `WALLY_PLUGIN_DENY_PORTS`): `22, 23, 25, 111, 135, 139, 445, 2049, 2375, 2376, 2379, 2380, 3306, 5432, 5984, 6333, 6334, 6379, 6443, 8006, 8086, 9000(somente se `portainer`), 9200, 9300, 10250, 11211, 27017` e `8460..8463` (Salus). Também MUST ser negado qualquer destino cujo IP resolvido pertença a **uma interface local** do host do Wally **e** cuja porta seja uma porta de escuta do Wally (HTTP/controller/runner).
> - Se `WALLY_PLUGIN_BACKEND_ALLOW` (lista `cidr[:porta]|host[:porta]`) estiver definida, ela vira **allowlist obrigatória** (nega tudo que não casar).
> - `http://` só é aceito se **todos** os IPs resolvidos forem privados/loopback; destino público exige `https://` (`https_required`). Validação de TLS completa (`verify_peer`, hostname) sempre.
> - `backend.url`, `backend.health` e `backend.events_path` são validados **exclusivamente** pelo parser canônico (`parse_extension_url_syntax`) e re-serializados; o regex do schema é apenas pré-filtro. MUST ser rejeitados: `\`, `%`, `?`, `#`, segmento `.`/`..`/vazio, host não ASCII (IDN só em *punycode*), ponto final, notação IPv4 não canônica, userinfo.
> - Em `enable`, o corpo MUST incluir `backend_ack: {"host":"…","port":N,"ips":["…"]}` idêntico ao resolvido naquele instante (a UI mostra e o admin confirma); divergência ⇒ 422 `backend_ack_mismatch`; ausência ⇒ 422 `backend_ack_required`. O ack passa a integrar o conjunto de consentimento (E-03).
> - Respostas ≥ 300 ⇒ `plugin_backend_redirect_blocked`; `Content-Length` declarado > limite ⇒ cancelar a conexão.

Acrescentar a §15: `WALLY_PLUGIN_DENY_PORTS` (lista extra), `WALLY_PLUGIN_BACKEND_ALLOW` (allowlist), `WALLY_TRUSTED_PROXIES` (CIDRs para `X-Forwarded-For`).

### E-03 · BLOQUEANTE · §4.3 "Upgrade" (TM-03)

Substituir o parágrafo de Upgrade por:

> - Upgrade (mesmo `id`, versão **maior**) grava a nova versão e mantém a anterior em `previous`. O plugin MUST ir para `disabled` com `needs_reconsent:true` e `reconsent_reasons[]` se **qualquer** destes for verdadeiro: (a) `permissions` novas ⊄ `granted`; (b) `isolation` passou a `trusted`; (c) `backend.url` mudou de **origem** (esquema, host ou porta) ou o conjunto de IPs resolvidos mudou desde o `backend_ack`; (d) `events[]` ganhou tipos; (e) `extensions[]` ganhou pontos (`point`) que não existiam; (f) `frontend.styles`/`assets` aumentaram em mais de 2× ou `entry` mudou de nome (indício de reempacotamento); (g) `vendor` ou `homepage` mudaram. Caso contrário permanece no estado atual. `granted`, `pipeline_scope`, credenciais e `backend_ack` NÃO são herdados quando houver `reconsent`: `enable` exige novo `grant`, `pipeline_scope`, `backend_ack` e, se aplicável, `grant_trusted`. O resumo público MUST expor `reconsent_reasons`. A auditoria registra `plugin.upgrade` com `reasons` e, quando for o caso, `plugin.reconsent.required`.
> - Reinstalar um `id` previamente desinstalado com versão **menor** que `highest_seen_version` (mantida 90 dias) ⇒ 409 `version_downgrade_blocked` (exige `force_downgrade:true`, auditado como `plugin.downgrade`).

### E-04 · BLOQUEANTE · §7.3, §7.4, §5.4, §6.2 (TM-04)

Acrescentar a §7.3 e §7.4:

> **Modo service (API key sem `X-Wally-On-Behalf-Of`)** MUST permitir somente leitura de metadados: `pipelines:read`, `runs:read`, `runners:read`, `events:read`, sempre confinado a `pipeline_scope`. Em modo service, `runs:trigger` e `runs:logs:read` MUST ser negados com `403 obo_required`, mesmo se *granted*. Toda escrita e todo log exigem OBO válido.
>
> **Autoria e SoD**: ao processar uma requisição `plugin_key` com OBO, `Gate.identity(ctx)` MUST ser calculada sobre `ctx_snapshot` (principal real do usuário), e o run criado MUST gravar `triggered_by = Gate.identity(snapshot)` e `via_plugin = <id>`. É PROIBIDO gravar o plugin como autor. Não existe autor `plugin:<id>` verificável: `Gate.author_forbidden?/2` MUST continuar sendo avaliado contra a identidade humana (`principal_id`/`email`), garantindo que o usuário que disparou via plugin **não** possa aprovar o gate (`forbid_trigger_author`). A autorização do disparo MUST ser `Acl.can_operate?(snapshot, origin)` **e** pipeline ∈ `pipeline_scope` **e** `runs:trigger ∈ perms` do token OBO.
>
> **Corpo do trigger**: o plugin só pode enviar o subconjunto de campos que a UI nativa envia (`pipeline_id`, `ref`/`revision` opcionais, `params` com chaves previamente declaradas na pipeline). Campos `env`, `steps`, `secrets`, `triggered_by`, `via_plugin` no corpo ⇒ 422 `plugin_scope_denied`.
>
> **OBO**: a tabela de delegações MUST aplicar tetos de 500 entradas por plugin e 50 por `sub` (evict do mesmo `sub` primeiro); o `jti` é autoridade (lookup em ETS) e a verificação de assinatura, quando feita, usa parser estrito (3 segmentos canônicos, cabeçalho exatamente `{alg,typ,kid}`, assinatura de 64 bytes). `aud` do token MUST ser `plugin:<id da API key>`; `max_uses` por `jti` = 200 dentro de `exp`.

### E-05 · DEVE 1A · §4.5 override de cabeçalhos (TM-05)

> O override de `Content-Security-Policy` (`frame-ancestors 'self'`) e `X-Frame-Options: SAMEORIGIN` MUST ser aplicado **exclusivamente dentro do handler da rota `GET /plugin-host/:id/:sha/shell.html`**, após a geração do shell, e **somente** quando a resposta for 200. É PROIBIDO implementá-lo por prefixo de `request_path`, `register_before_send` global ou `plug` por caminho. Qualquer outra resposta (inclusive 4xx de `/plugin-host/*`) MUST sair com `DENY`/`frame-ancestors 'none'`.

### E-06 · DEVE 1B · §10.1/§10.3 (TM-06, PM-b…PM-f, PM-i)

> Após o `ready` válido, o host MUST criar um `MessageChannel` e entregar `port2` ao plugin dentro do `init` (`contentWindow.postMessage(initMsg, "*", [port2])`, **única** chamada com `"*"`). Todas as mensagens subsequentes (requests, respostas, eventos) MUST trafegar pela porta. O host MUST ignorar qualquer `message` em `window` após o `init`. O host MUST aceitar **um** `ready` por `load` do iframe; um segundo `load` do iframe (navegação) ⇒ remover o iframe. O SDK MUST enviar `ready` com `targetOrigin` igual à origem do script do SDK (`new URL(document.currentScript.src).origin`).
>
> Validação de entrada MUST ser: valor JSON puro (objeto cujo protótipo é `Object.prototype`; arrays; `string`; `number` finito; `boolean`; `null`), profundidade ≤ 8, ≤ 1000 chaves/itens, tamanho `JSON.stringify(...)` ≤ 1 MiB medido em `try/catch`; chaves `__proto__`, `constructor`, `prototype` ⇒ `bad_request`; `Map`, `Set`, `Date`, `Blob`, `File`, `ArrayBuffer`, typed arrays, funções, ciclos ⇒ `bad_request`. O host MUST copiar o valor para um objeto novo antes de usá-lo. O SDK **não** é fronteira de segurança: a conformidade MUST ser testada com um cliente de protocolo cru.
>
> `api.fetch`: `path` MUST casar com **regex por rota** da allowlist (não `startsWith`) e `query` só por objeto → `URLSearchParams`. Quota por plugin: ≤ 10 `api.fetch`/s e ≤ 5 em voo; `api.backend` ≤ 10/s. Máximo de 12 iframes simultâneos; o host MUST renderizar um cabeçalho próprio (nome do plugin + selo `sandboxed`) que o iframe não pode cobrir; `ui.toast` MUST ser prefixado com o nome do plugin.

### E-07 · DEVE 1A · §4.4 passo 3 (TM-07, TM-34)

> A extração MUST ser feita em três fases, dentro de uma `Task` supervisionada com **lock por `id`** (e no máximo 1 upload em execução na instalação): (1) **inflate limitado** com `:zlib.safeInflate/2` até 21 MiB, recusando gzip multi-membro e bytes após o fim do stream; (2) `:erl_tar.table/2` sobre o tar em memória validando **cada** entrada (tipo `regular`/`directory`; nome sem `..`, absoluto, NUL, `\`, `//`, segmento iniciado por `.`; ≤ 8 segmentos/128 chars; sem duplicatas nem colisão por caixa; soma dos `size` declarados ≤ 20 MiB; ≤ 200 arquivos) — **antes de qualquer escrita em disco**; (3) leitura com `:erl_tar.extract({:binary, tar}, [:memory])`, conferência dos bytes **realmente lidos** contra o `size` declarado e contra o limite, e gravação pelo próprio Wally com `File.open(path, [:write, :exclusive, :binary])` em nomes **reconstruídos** a partir de segmentos validados, modo `0600`/dir `0700`. É PROIBIDO usar `:erl_tar.extract/2` com `{:cwd, dir}`. O diretório `.staging-*` MUST ser removido em `after` e no boot. O modo/`mtime`/proprietário do tar são ignorados.

### E-08 · DEVE 1A · §2.1, §2.2 `path`, §4.1, §4.5 (TM-08, TM-09, F4-f, F4-i)

> Nenhum segmento de caminho pode iniciar com `.` (`^[A-Za-z0-9_-][A-Za-z0-9._-]*`); nomes reservados: `wally-plugin.json` (somente na raiz), `.pkg.sha256`. O serviço de `/plugin-assets` MUST resolver o caminho **apenas** por lookup no mapa `{path → {sha256,size,content_type}}` do manifesto (ETS); caminho ausente do mapa ⇒ 404 sem tocar no sistema de arquivos. O arquivo lido MUST ter `size` igual ao do mapa; na primeira leitura após o boot e a cada 15 min MUST ser reverificado o SHA-256; divergência ⇒ estado `invalid` e `plugin.package.rejected`. `.svg` MUST ser rejeitado se contiver `<script`, `<foreignObject`, `on[a-z]+=` ou `javascript:`; `.png/.jpg/.webp/.woff2` MUST ter *magic bytes* coerentes; `.js/.css/.json/.txt` MUST ser UTF-8 e não podem começar com `<`.

### E-09 · DEVE 1A/1B · §4.3/§4.5 `trusted` (TM-11)

> `trusted` MUST estar **desligado por padrão no operador**: `WALLY_PLUGIN_ALLOW_TRUSTED=1` é pré-requisito para `grant_trusted:true` (409 `trusted_disabled_by_operator`). O `enable` com `grant_trusted` MUST exigir `confirm_id:"<id>"` e `consent_text_sha256` do texto exibido (seção 8 deste threat model). O `plugin-registry` MUST devolver `isolation_effective`. Ao `disable`/DELETE de um plugin `trusted`, o host MUST recarregar a SPA (`location.reload()`) nas abas abertas via `plugin-registry` poll (≤ 60 s). A SPA MUST validar `entry_url` com `^/plugin-assets/[a-z][a-z0-9-]{1,39}/[0-9a-f]{64}/[A-Za-z0-9._/-]+\.js$` antes de injetar `<script>`.

### E-10 · DEVE 1A · §4.5 fontes (TM-12)

> `GET /fonts/*` MUST responder `Access-Control-Allow-Origin: *` (arquivos públicos). `/plugin-assets/*` e `/sdk/*` continuam sem ACAO; `wally-plugin-ui.css` MUST referenciar fontes só de `/fonts/`. `/sdk/*` MUST ser servido por handler com **allowlist exata** de dois nomes (`wally-plugin-sdk.js`, `wally-plugin-ui.css`), `lstat` regular, sem symlink, `Content-Type` fixo, `nosniff`.

### E-11 · DEVE 1A · §8.3 circuit breaker (TM-13)

> Contam como falha do circuito apenas: erro de conexão, timeout e respostas `502/503/504`. Respostas `500` e demais `5xx` aplicacionais do backend NÃO contam. O circuito abre após 5 falhas **de pelo menos 3 `sub` distintos** em 30 s, ou após 3 falhas consecutivas do *health check*. Há limite de 64 requisições simultâneas por plugin (`429 rate_limited`).

### E-12 · DEVE 1A · §8.1 corpo e auth (TM-14, F3-k, F2-g)

> O gateway e o upload MUST executar autenticação/autorização/rate limit **antes** de `read_body`. `application/gzip` MUST ser adicionado ao `pass` de `Plug.Parsers`, e o upload lê o corpo por `Plug.Conn.read_body(length: 5 MiB + 1, read_timeout: 15_000)`. O corpo do gateway usa `read_timeout` de 10 s.

### E-13 · DEVE 1A · §6.4 STS (TM-17, TM-18)

> `POST /api/v1/plugin-sts/rotate` aceita `{"revoke_previous":true}` (remove a chave anterior do JWKS imediatamente; registrar `plugin.sts.rotate` com `revoked_previous`). O arquivo de chaves MUST ser criado com modo `0600` **antes** de receber conteúdo (tmp em diretório `0700`, `chmod` antes do `write`, depois `rename`). Qualquer verificação de JWS própria do Wally MUST rejeitar `crit`, `jku`, `jwk`, `x5u`, `x5c`, `alg` ≠ `EdDSA`, `kid` desconhecido, base64url não canônico, ≠ 3 segmentos. `kid` MUST ser usado somente como chave de `Map.fetch`.

### E-14 · DEVE 1A · §7.2 (TM-21)

> Todo `Authorization: Bearer` que comece com `wally_plg_` MUST ser resolvido exclusivamente pelo ramo `plugin_key`; falha ou `WALLY_PLUGINS_DISABLED=1` ⇒ 401 sem consultar Salus/OIDC/introspection. Falhas de autenticação `plugin_key` têm rate limit por IP (20/10 s ⇒ 429). Prefixo inexistente MUST executar uma comparação com hash fictício.

### E-15 · DEVE 1A · §4.1/§4.2/§7.1/§9 segredos (TM-22)

> `webhook_secret` e qualquer segredo de plugin MUST ser gerado com `:crypto.strong_rand_bytes(32)`. O bundle de backup MUST conter `plugins.json` **com `webhook_secret`/`webhook_secret_prev` removidos**; a restauração marca cada plugin com `needs_credentials_rotate:true` e `disabled`. (Implementado na v0.9.0: envelope cifrado `AES-256-GCM` em repouso integrado ao `POST /api/v1/system/vault/rekey`.)

### E-16 · DEVE 1A · §5.3, §6.1, §10.4 privacidade (TM-31)

> O claim `sub` do STS MUST ser o identificador opaco do principal (`principal_id`), **nunca** e-mail ou nome. `installed_by` e `installed_at` MUST ser omitidos do resumo para quem não é `:iam_admin`. O gateway, o health check e o cliente de webhooks MUST NOT registrar em log: query string, cabeçalhos `X-Wally-*`/`Authorization`, corpos de requisição/resposta; `last_error` MUST ser truncado a 200 chars sem corpo. `identity.get`, `sub` e logs (`runs:logs:read`, redigidos em *melhor esforço*) MUST constar do texto de consentimento do `enable`.

### E-17 · DEVE 1A · §14 critérios de aceite

Adicionar à seção 14 do contrato os testes da seção 10 deste documento (T-01…T-24) como critérios **MUST** da Onda 2.

### E-18 · DEVERIA · diversos

- §4.5: trocar `max-age=31536000, immutable` por `max-age=86400`; descrever o digest como "identificador público de versão", não segredo (TM-28/29).
- §4.5: CSP do shell com caminho: `script-src 'self'/plugin-assets/<id>/<sha>/ …` não é expressável com `'self'`; se `WALLY_PUBLIC_ORIGIN` estiver definido, usar `script-src <origin>/sdk/ <origin>/plugin-assets/<id>/<sha>/` e idem `style-src`/`img-src`/`font-src`, eliminando GETs same-origin arbitrários e carga cruzada entre plugins (TM-27).
- §4.4: exigir `--sha256` fora de banda no CLI; opcionalmente assinatura Ed25519 do pacote em v0.9 (TM-10).
- §5.5: eventos adicionais `plugin.trusted.grant`, `plugin.reconsent.required`, `plugin.credentials.reveal`, `plugin.webhook.pause`, `plugin.downgrade`; CLI com `--actor` gravado como `claimed_actor` (TM-32).
- §9: teto global de 64 entregas simultâneas; `Content-Length` explícito e `Host` do destino (TM-24).
- `plugin:storage` permanece fora de escopo (confirmado: reduz superfície).

---

## 10. Suíte de aceite adicional (T-01…T-24, para a Onda 2)

| ID | Tipo | Cobre | Descrição |
|---|---|---|---|
| T-01 | ExUnit | E-01/F3-a | Backend de teste via `:gen_tcp` capturando bytes crus; 25 caminhos hostis (`%0d%0a`, `%00`, `%20`, `%09`, `%2e%2e`, `%5c`, `%2f`, `//`, unicode inválido) ⇒ 400 e **nenhum byte** chega ao socket; caminho válido com UTF-8 chega recodificado |
| T-02 | ExUnit | E-01 | Valores hostis de `Content-Type`, `Idempotency-Key`, `Traceparent`, `If-Match` ⇒ omitidos/400; backend recebe 1 `Host` e 1 `Content-Length` |
| T-03 | ExUnit | E-01/F3-c | `x-wally-*` em maiúsculas/duplicados, XFF forjado, `X-Wally-Hop` ⇒ descartados/508 |
| T-04 | ExUnit | E-02 | ~40 literais de IP (metadata, CGNAT, NAT64, 6to4, ULA, `::ffff:`, formas octal/hex/decimal) × `allow_private` true/false; matriz de portas de infra; self-loop; `backend_ack` obrigatório |
| T-05 | ExUnit | E-02 | Resolver mock com *rebinding* público→privado→loopback; backend vê o IP pinado; `health` e webhook usam o mesmo cliente (spy) |
| T-06 | ExUnit | E-02 | Parser diferencial: `http://a\@127.0.0.1/`, `http://127.0.0.1#@x`, IDN, ponto final ⇒ rejeitados |
| T-07 | ExUnit | E-03 | Upgrade que muda só `backend.url` / `events` / `extensions.point` / `vendor` ⇒ `disabled`+`reconsent_reasons`; mudar só `title` ⇒ permanece `enabled`; downgrade após DELETE ⇒ 409 |
| T-08 | ExUnit | E-04 | `plugin_key` sem OBO: trigger e logs ⇒ 403 `obo_required`; com OBO: `triggered_by` = usuário, `via_plugin` = id; SoD (`forbid_trigger_author`) impede o próprio usuário de aprovar; usuário sem ACL ⇒ 403; corpo com `env`/`steps` ⇒ 422 |
| T-09 | ExUnit | E-04 | 60 tokens do mesmo `sub` ⇒ 50 delegações; as do outro `sub` intactas; `jti` de outro plugin ⇒ 401 |
| T-10 | ExUnit | E-05 | `/plugin-host/%2e%2e/api/v1/health`, `//plugin-host/x`, shell 404, `/api/v1/*`: `x-frame-options: DENY` e `frame-ancestors 'none'`; só o shell 200 tem `SAMEORIGIN`/`'self'` |
| T-11 | Node VM | E-06 | Cliente de protocolo cru: 200 mensagens aleatórias; `__proto__`/`constructor`; `Map`/`Set`/`Blob`/ciclo/profundidade; 2 MiB; segundo `ready`; segundo `load`; `({}).admin === undefined` ao final; após `init` nenhum `postMessage(..., "*")` (spy) |
| T-12 | Node VM | E-06 | Quotas: 11º `api.fetch` no mesmo segundo ⇒ `rate_limited`; 13º iframe recusado; toast prefixado; cabeçalho do host presente |
| T-13 | Node VM | E-09 | `entry_url` hostil (`//evil/x.js`, `https://…`, `/api/v1/x`) ⇒ não injeta; registry com `isolation:"trusted"` sem concessão ⇒ iframe |
| T-14 | ExUnit | E-09 | Sem `WALLY_PLUGIN_ALLOW_TRUSTED=1` ⇒ 409; sem `confirm_id` ⇒ 422; `isolation_effective` no registry |
| T-15 | ExUnit | E-07 | Tarballs hostis (lista F4-a); gzip bomb de 4 KiB ⇒ 413 com pico de memória < 64 MiB; `.staging-*` vazio/removido; nenhum arquivo fora do staging (comparar árvore `data_dir` antes/depois) |
| T-16 | ExUnit | E-07 | Dois uploads concorrentes do mesmo `id` ⇒ 201+409; `kill` do processo ⇒ staging limpo no boot |
| T-17 | ExUnit | E-08 | Pacote com `.pkg.sha256`/dotfile ⇒ 400; `GET` a caminhos fora do manifesto, `%2e%2e%2fplugins.json`, `wally-plugin.json` ⇒ 404; `.svg` com `<script>` ⇒ 422; polyglot ⇒ 422; arquivo adulterado em disco ⇒ `invalid` na reverificação |
| T-18 | ExUnit | E-10 | `GET /fonts/x` com ACAO `*`; `/plugin-assets` e `/sdk` sem ACAO; `/sdk/qualquer-outro.js` ⇒ 404 |
| T-19 | ExUnit | E-11 | 10×500 de um principal não abre o circuito; 5 timeouts de 3 principais abrem; 65ª requisição simultânea ⇒ 429 |
| T-20 | ExUnit | E-12 | Upload sem credencial com 5 MiB ⇒ 401 sem ler corpo; `application/gzip` autenticado não dá 415; cliente lento cortado |
| T-21 | ExUnit | E-13 | Tokens `alg:none`, `HS256` com chave pública, `kid` traversal, `jwk`/`jku`/`crit`, base64 não canônico, 4 segmentos ⇒ 401; `revoke_previous` ⇒ JWKS com 1 chave; modo do arquivo `0600` sem janela |
| T-22 | ExUnit | E-14 | Salus mock com contador: `wally_plg_…` (válida, inválida, SDK desligado) ⇒ 0 chamadas; 21 falhas/IP ⇒ 429 |
| T-23 | ExUnit | E-15/E-16 | Backup sem `webhook_secret`; restore ⇒ `needs_credentials_rotate`; `CaptureLog` sem JWT, API key, query; `last_error` ≤ 200 sem corpo; `sub` não contém `@`; `installed_by` ausente para `:read` |
| T-24 | ExUnit | F5-a | Matriz `plugin_key × permissões` e rotas proibidas ⇒ 403 `plugin_scope_denied` (ou `false`) |

---

## 11. Risco residual aceito (após emendas)

1. **Exfiltração pelo sandbox** via WebRTC, DNS prefetch e GETs same-origin (TM-27): não há controle de navegador confiável. Mitigação: o plugin só recebe dados que o admin consentiu; texto de consentimento cita backend/terceiros; CSP com caminho (E-18) reduz GETs.
2. **Modo `trusted`** = execução total como o usuário (TM-11/33): só mitigado por gate do operador e consentimento.
3. **Modo `local_network`**: qualquer host da LAN obtém token STS e usa o gateway (F2-f).
4. **Replay de 60 s** do token e validação fraca por backends de terceiros (TM-19): depende do guia/SDK de referência e de TLS.
5. **Chave STS privada em memória** (`persistent_term`) e `webhook_secret` cifrado em `AES-256-GCM` em `plugins.json` `0600` (TM-18/22, removido de hot-backups `.tgz`).
6. **Autenticidade do pacote** limitada a SHA-256 fornecido pelo admin (TM-10): assinatura fica para v0.9.0.
7. **Backend como autoridade de dados**: um backend em modo service com `pipeline_scope:"all"` pode devolver ao usuário dados além da sua ACL (a decisão é do time dono). Consentimento deve nomear o escopo.

---

## 12. Próximos passos recomendados

1. Aplicar **E-01…E-04** no contrato (emenda numerada na §16 pelo arquiteto) **antes** de liberar a Onda 1.
2. Incorporar E-05…E-17 aos briefs 1A/1B/1D e copiar T-01…T-24 para o critério de aceite da Onda 2 (tester).
3. Decisão do usuário: padrão de `allow_private` (A com `backend_ack`, ou B com allowlist por env) e gate `WALLY_PLUGIN_ALLOW_TRUSTED`.
4. Após a 1A: reexecutar este review sobre `router.ex`, `plugin_gateway.ex`, `plugin_packages.ex` e rodar `mix sobelow`, `mix deps.audit`/`mix hex.audit`.
