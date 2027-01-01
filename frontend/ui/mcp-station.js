/* ==========================================================================
   Estação #/mcp — Control Plane Seguro MCP & IA (?v=craft49)
   Consome GET/PUT /api/v1/mcp/config e sonda JSON-RPC 2.0 POST /api/v1/mcp
   (initialize 2025-03-26 + ping + tools/list).
   Governa WALLY_MCP_MODE (full | author_only | read_only), source/lock ENV,
   matriz das 14 tools nos 3 anéis DevSecOps e snippets 1-clique para clientes LLM.
   Zero atributos inline de estilo, zero emojis, bilingue PT-BR/EN, WCAG 2.1 AA.
   ========================================================================== */

function mcpStationNodeIconSvg(size = 15) {
  return `<svg viewBox="0 0 24 24" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">
    <rect x="3.5" y="4.5" width="17" height="15" rx="2.4" />
    <path d="m7.2 9.8 2.6 2.2-2.6 2.2M11.6 14.2h3.2" />
    <circle cx="16.8" cy="8.6" r="1.3" />
    <path d="M15.5 8.6h-2.1" />
  </svg>`;
}

function mcpCopyIconSvg(size = 13) {
  return `<svg viewBox="0 0 16 16" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">
    <rect x="5.2" y="5.2" width="8.3" height="8.3" rx="1.4" />
    <path d="M10.8 5.2V3.6a1.1 1.1 0 0 0-1.1-1.1H3.6a1.1 1.1 0 0 0-1.1 1.1v6.1a1.1 1.1 0 0 0 1.1 1.1h1.6" />
  </svg>`;
}

function mcpShieldRingIconSvg(size = 15) {
  return `<svg viewBox="0 0 16 16" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">
    <path d="M8 1.8 13.2 3.8v4.1c0 3.2-2.2 5.4-5.2 6.4-3-1-5.2-3.2-5.2-6.4V3.8L8 1.8Z" />
    <path d="m5.8 8.1 1.5 1.5 3-3.1" />
  </svg>`;
}

function mcpPulseProbeIconSvg(size = 14) {
  return `<svg viewBox="0 0 16 16" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">
    <path d="M1.8 8h2.6l1.7-4.2 3.2 8.4 1.9-4.2h3" />
  </svg>`;
}

function mcpLockIconSvg(size = 14) {
  return `<svg viewBox="0 0 16 16" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">
    <rect x="3.2" y="7.2" width="9.6" height="6.6" rx="1.4" />
    <path d="M5.4 7.2V5.1a2.6 2.6 0 0 1 5.2 0v2.1" />
  </svg>`;
}

function mcpStationOriginUrl() {
  if (typeof location !== "undefined" && location.origin && location.origin !== "null" && /^https?:\/\//i.test(location.origin)) {
    return location.origin.replace(/\/+$/, "");
  }
  return "http://127.0.0.1:4000";
}

function mcpStationEndpointUrl() {
  return `${mcpStationOriginUrl()}/api/v1/mcp`;
}

function normalizeMcpModeValue(rawMode) {
  const clean = String(rawMode || "full").trim().toLowerCase();
  if (clean === "read_only" || clean === "readonly") return "read_only";
  if (clean === "author_only" || clean === "authoronly" || clean === "author") return "author_only";
  return "full";
}

function normalizeMcpSourceValue(rawSource, lockedFlag) {
  if (lockedFlag === true) return "env_locked";
  const clean = String(rawSource || "default").trim().toLowerCase();
  if (["default", "env_default", "ui_override", "env_locked"].includes(clean)) return clean;
  return "default";
}

function normalizeMcpConfigPayload(raw) {
  const doc = (raw && raw.data && typeof raw.data === "object") ? raw.data : (raw || {});
  const locked = Boolean(doc.locked === true || doc.locked_by_env === true || String(doc.source || "").toLowerCase() === "env_locked");
  const mode = normalizeMcpModeValue(doc.mode || doc.mcp_mode || "full");
  const source = normalizeMcpSourceValue(doc.source, locked);
  return {
    loaded: true,
    mode,
    source,
    locked,
    enabled: doc.enabled !== false,
    protocol_versions: Array.isArray(doc.protocol_versions) && doc.protocol_versions.length
      ? doc.protocol_versions.map(String)
      : ["2025-03-26", "2024-11-05"],
    allowed_tools: Array.isArray(doc.allowed_tools)
      ? doc.allowed_tools.map(String)
      : (Array.isArray(doc.enabled_tools) ? doc.enabled_tools.map(String) : null),
    updated_at: doc.updated_at || null,
    updated_by: doc.updated_by || null
  };
}

function ensureMcpStationState() {
  if (!state.mcpStation || typeof state.mcpStation !== "object") {
    state.mcpStation = {
      loaded: false,
      loading: false,
      saving: false,
      error: "",
      notice: "",
      config: {
        loaded: false,
        mode: "full",
        source: "default",
        locked: false,
        enabled: true,
        protocol_versions: ["2025-03-26", "2024-11-05"],
        allowed_tools: null,
        updated_at: null,
        updated_by: null
      },
      draftMode: "full",
      dirty: false,
      probe: {
        busy: false,
        ran: false,
        ok: false,
        protocolVersion: "",
        serverName: "",
        serverVersion: "",
        toolsCount: 0,
        latencyMs: 0,
        pingOk: false,
        error: "",
        checkedAt: ""
      },
      copiedKey: ""
    };
  }
  return state.mcpStation;
}

function applyMcpConfigFromSse(payload) {
  const st = ensureMcpStationState();
  const norm = normalizeMcpConfigPayload(payload);
  st.config = norm;
  st.loaded = true;
  if (!st.dirty || norm.locked) {
    st.draftMode = norm.mode;
    st.dirty = false;
  }
}

async function loadMcpStation(force = false) {
  const st = ensureMcpStationState();
  if (st.loading && !force) return;
  st.loading = true;
  st.error = "";
  try {
    const needHealth = !state.health;
    const [cfgRes, healthRes] = await Promise.all([
      api("/api/v1/mcp/config"),
      needHealth ? api("/health").catch(() => null) : Promise.resolve(null)
    ]);
    if (healthRes) state.health = healthRes;
    const norm = normalizeMcpConfigPayload(cfgRes);
    st.config = norm;
    st.loaded = true;
    if (!st.dirty || norm.locked || force) {
      st.draftMode = norm.mode;
      st.dirty = false;
    }
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    st.error = (error && error.message)
      ? error.message
      : wwText("Não foi possível carregar a configuração do Control Plane MCP.", "Could not load the MCP Control Plane configuration.");
  } finally {
    st.loading = false;
    if (route() === "mcp") {
      lastHtml = "";
      render();
    }
  }
}

async function refreshMcpStation(force = false) {
  const st = ensureMcpStationState();
  if (!st.loaded || force) {
    await loadMcpStation(force);
    return;
  }
  try {
    state.health = await api("/health");
  } catch (_err) {
    // Keep MCP station undisturbed on background health check
  }
  if (route() === "mcp" && !document.getElementById("mcp-station")) {
    render();
  }
}

async function saveMcpGovernanceMode(event) {
  if (event && typeof event.preventDefault === "function") event.preventDefault();
  const st = ensureMcpStationState();
  if (st.saving || st.config.locked) return;
  const targetMode = normalizeMcpModeValue(st.draftMode);
  st.saving = true;
  st.error = "";
  st.notice = "";
  render();

  try {
    const saved = await api("/api/v1/mcp/config", {
      method: "PUT",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ mode: targetMode })
    });
    const norm = normalizeMcpConfigPayload(saved);
    st.config = norm;
    st.draftMode = norm.mode;
    st.dirty = false;
    st.notice = wwText(
      `Modo MCP atualizado para "${norm.mode}" (${norm.source}).`,
      `MCP mode updated to "${norm.mode}" (${norm.source}).`
    );
    announce(st.notice);
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    st.error = (error && error.message)
      ? error.message
      : wwText("Não foi possível salvar o modo de governança MCP.", "Could not save the MCP governance mode.");
  } finally {
    st.saving = false;
    state.focusId = "mcp-save-mode-btn";
    lastHtml = "";
    render();
  }
}

/* --- 15 MCP Tools across 3 Security Rings --- */

function mcpSecurityRingsCatalog() {
  return [
    {
      ring: 1,
      id: "observability",
      badge: ":read + ACL 404",
      tone: "ok",
      title: wwText("Anel 1 — Observabilidade & RCA", "Ring 1 — Observability & RCA"),
      subtitle: wwText("Leitura filtrada por ACL (404 anti-enumeração) e logs redatados sem vazamento de segredos.", "ACL-filtered read access (anti-enumeration 404) and redacted logs with zero secret leakage."),
      tools: [
        {
          name: "wally_system_status",
          minMode: "read_only",
          guard: ":read",
          desc: wwText("Estado da frota BEAM, slots, fila ETS/DETS, runners online e modo de armazenamento.", "BEAM fleet health, slots, ETS/DETS queue, online runners and storage mode.")
        },
        {
          name: "wally_list_pipelines",
          minMode: "read_only",
          guard: ":read + ACL",
          desc: wwText("Lista pipelines visíveis ao principal autenticado com topologia DAG e origem GitOps/Studio.", "Lists pipelines visible to the authenticated principal with DAG topology and GitOps/Studio origin.")
        },
        {
          name: "wally_list_runs",
          minMode: "read_only",
          guard: ":read + ACL",
          desc: wwText("Consulta execuções recentes, status consolidado, revisão Git e autor do disparo.", "Queries recent runs, consolidated status, Git revision and trigger author.")
        },
        {
          name: "wally_diagnose_run",
          minMode: "read_only",
          guard: ":read + Redacted",
          desc: wwText("RCA forense por step com código de saída, duração e trechos de falha já sanitizados.", "Per-step forensic RCA with exit code, duration and pre-redacted failure excerpts.")
        },
        {
          name: "wally_list_secret_names",
          minMode: "read_only",
          guard: "Zero-Leak",
          desc: wwText("Projeta exclusivamente nomes, tipos e escopos no Cofre AES-256-GCM (valores jamais saem).", "Projects strictly secret names, types and scopes in the AES-256-GCM Vault (values never leave).")
        }
      ]
    },
    {
      ring: 2,
      id: "authoring",
      badge: ":pipelines_write + GITOPS_READONLY",
      tone: "elixir",
      title: wwText("Anel 2 — Autoria de Pipelines & Lint", "Ring 2 — Pipeline Authoring & Lint"),
      subtitle: wwText("Inspeção de schema, catálogo de actions/blueprints, lint determinístico e gravação protegida contra overwrite GitOps.", "Schema inspection, actions/blueprints catalog, deterministic lint and GitOps-protected pipeline writes."),
      tools: [
        {
          name: "wally_get_schema",
          minMode: "read_only",
          guard: "Schema v1",
          desc: wwText("Retorna o JSON Schema canônico (.wally.json / JSONC) e limites contratuais do motor.", "Returns the canonical JSON Schema (.wally.json / JSONC) and engine contract limits.")
        },
        {
          name: "wally_lint_pipeline",
          minMode: "read_only",
          guard: "Dry-Run Lint",
          desc: wwText("Valida ciclos DAG, steps uses/with, parâmetros e políticas SoD sem persistir mutação.", "Validates DAG cycles, uses/with steps, parameters and SoD policies without persisting.")
        },
        {
          name: "wally_simulate_dag",
          minMode: "read_only",
          guard: "Dry-Run DAG + FinOps",
          desc: wwText("Simula ondas DAG, células strategy.matrix, critical path p50/p95, unmatched runs_on e custo estimado sem criar runs/jobs.", "Simulates DAG waves, strategy.matrix cells, p50/p95 critical path, unmatched runs_on and estimated cost without creating runs/jobs.")
        },
        {
          name: "wally_list_plugins",
          minMode: "read_only",
          guard: "WALLY_INPUT_*",
          desc: wwText("Lista Step Actions imutáveis (uses: nome@versao) e contratos de entradas isoladas.", "Lists immutable Step Actions (uses: name@version) and isolated input contracts.")
        },
        {
          name: "wally_list_marketplace",
          minMode: "read_only",
          guard: "Blueprints",
          desc: wwText("Lista modelos oficiais de pipeline (EKS, AKS, SecOps & CVEs, Node.js, Rust, Go).", "Lists official pipeline templates (EKS, AKS, SecOps & CVEs, Node.js, Rust, Go).")
        },
        {
          name: "wally_get_marketplace_blueprint",
          minMode: "read_only",
          guard: "Blueprint JSONC",
          desc: wwText("Recupera manifesto completo, JSONC comentado e segredos requeridos de um modelo.", "Fetches full manifest, commented JSONC and required secrets for a template.")
        },
        {
          name: "wally_save_pipeline",
          minMode: "author_only",
          guard: ":pipelines_write",
          desc: wwText("Cria ou atualiza pipeline com trilha de auditoria e bloqueio 409 GITOPS_READONLY.", "Creates or updates an audited pipeline with 409 GITOPS_READONLY protection.")
        }
      ]
    },
    {
      ring: 3,
      id: "operations",
      badge: ":runs_operate + ACL + Gate SoD",
      tone: "warn",
      title: wwText("Anel 3 — Controle Operacional Seguro", "Ring 3 — Safe Operational Control"),
      subtitle: wwText("Disparos, cancelamentos e deliberação de gates humanos com Segregação de Funções (forbid_trigger_author).", "Run triggers, cancellations and human approval gates enforcing Segregation of Duties (forbid_trigger_author)."),
      tools: [
        {
          name: "wally_trigger_run",
          minMode: "full",
          guard: ":runs_trigger + ACL",
          desc: wwText("Dispara execução parametrizada auditando o agente/principal autor do gatilho.", "Triggers a parameterized run auditing the calling agent/principal as trigger author.")
        },
        {
          name: "wally_cancel_run",
          minMode: "full",
          guard: ":runs_operate + ACL",
          desc: wwText("Cancela execução ativa ou na fila respeitando escopo ACL da pipeline.", "Cancels a queued or running execution enforcing pipeline ACL scope.")
        },
        {
          name: "wally_decide_approval",
          minMode: "full",
          guard: "SoD forbid_trigger_author",
          desc: wwText("Aprova ou rejeita gate manual impedindo auto-aprovação pelo autor do disparo (SoD).", "Approves or rejects a manual gate blocking self-approval by the trigger author (SoD).")
        }
      ]
    }
  ];
}

function isMcpToolAllowedInMode(tool, mode, serverConfig) {
  const cleanMode = normalizeMcpModeValue(mode);
  if (
    serverConfig
    && serverConfig.loaded
    && serverConfig.mode === cleanMode
    && Array.isArray(serverConfig.allowed_tools)
    && serverConfig.allowed_tools.length > 0
  ) {
    return serverConfig.allowed_tools.includes(tool.name);
  }
  const rank = { read_only: 1, author_only: 2, full: 3 };
  const currentRank = rank[cleanMode] || 3;
  const requiredRank = rank[tool.minMode] || 1;
  return currentRank >= requiredRank;
}

function countActiveMcpToolsForMode(mode, serverConfig) {
  let active = 0;
  let total = 0;
  mcpSecurityRingsCatalog().forEach((ring) => {
    ring.tools.forEach((tool) => {
      total += 1;
      if (isMcpToolAllowedInMode(tool, mode, serverConfig)) active += 1;
    });
  });
  return { active, total };
}

/* --- JSON-RPC 2.0 Handshake Probe (POST /api/v1/mcp) --- */

async function runMcpHandshakeProbe() {
  const st = ensureMcpStationState();
  if (st.probe.busy) return;
  st.probe.busy = true;
  st.probe.error = "";
  render();

  const nowFn = () => (typeof performance !== "undefined" && typeof performance.now === "function" ? performance.now() : Date.now());
  const t0 = nowFn();

  try {
    const initPayload = {
      jsonrpc: "2.0",
      id: "wally-ui-init-1",
      method: "initialize",
      params: {
        protocolVersion: "2025-03-26",
        capabilities: {},
        clientInfo: { name: "wally-west-console", version: "0.7.0" }
      }
    };
    const pingPayload = {
      jsonrpc: "2.0",
      id: "wally-ui-ping-2",
      method: "ping",
      params: {}
    };
    const toolsListPayload = {
      jsonrpc: "2.0",
      id: "wally-ui-tools-3",
      method: "tools/list",
      params: {}
    };

    const initRes = await api("/api/v1/mcp", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(initPayload)
    });
    if (initRes && initRes.error) {
      throw new Error(initRes.error.message || JSON.stringify(initRes.error));
    }

    const pingRes = await api("/api/v1/mcp", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(pingPayload)
    });
    if (pingRes && pingRes.error) {
      throw new Error(pingRes.error.message || JSON.stringify(pingRes.error));
    }

    const toolsRes = await api("/api/v1/mcp", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(toolsListPayload)
    }).catch(() => null);

    const elapsedMs = Math.max(1, Math.round(nowFn() - t0));
    const initResult = (initRes && initRes.result && typeof initRes.result === "object") ? initRes.result : {};
    const serverInfo = (initResult.serverInfo && typeof initResult.serverInfo === "object") ? initResult.serverInfo : {};
    const toolsArr = (toolsRes && toolsRes.result && Array.isArray(toolsRes.result.tools)) ? toolsRes.result.tools : null;
    const fallbackCounts = countActiveMcpToolsForMode(st.config.mode, st.config);

    st.probe = {
      busy: false,
      ran: true,
      ok: true,
      protocolVersion: String(initResult.protocolVersion || "2025-03-26"),
      serverName: String(serverInfo.name || "wally-west"),
      serverVersion: String(serverInfo.version || ""),
      toolsCount: toolsArr ? toolsArr.length : fallbackCounts.active,
      latencyMs: elapsedMs,
      pingOk: Boolean(pingRes && pingRes.result !== undefined),
      error: "",
      checkedAt: new Date().toISOString().slice(11, 19) + " UTC"
    };
    announce(wwText(
      `Handshake MCP concluído em ${elapsedMs} ms (${st.probe.protocolVersion}).`,
      `MCP handshake succeeded in ${elapsedMs} ms (${st.probe.protocolVersion}).`
    ));
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    const elapsedMs = Math.max(1, Math.round(nowFn() - t0));
    st.probe = {
      busy: false,
      ran: true,
      ok: false,
      protocolVersion: "",
      serverName: "",
      serverVersion: "",
      toolsCount: 0,
      latencyMs: elapsedMs,
      pingOk: false,
      error: (error && error.message)
        ? error.message
        : wwText("Falha no handshake JSON-RPC 2.0 com POST /api/v1/mcp.", "JSON-RPC 2.0 handshake failed against POST /api/v1/mcp."),
      checkedAt: new Date().toISOString().slice(11, 19) + " UTC"
    };
  } finally {
    st.probe.busy = false;
    state.focusId = "mcp-run-probe-btn";
    lastHtml = "";
    render();
  }
}

/* --- LLM Client Snippets (1-Click Copy) --- */

function buildMcpClientSnippetText(kind) {
  const origin = mcpStationOriginUrl();
  const endpoint = mcpStationEndpointUrl();
  if (kind === "endpoint") return endpoint;
  if (kind === "stdio-cmd") return "wally mcp";
  if (kind === "claude-cli") {
    return `claude mcp add --transport http wally-west ${endpoint} --header "Authorization: Bearer <TOKEN>"`;
  }
  if (kind === "cursor-http") {
    return JSON.stringify({
      mcpServers: {
        "wally-west": {
          type: "http",
          url: endpoint,
          headers: {
            Authorization: "Bearer <TOKEN>"
          }
        }
      }
    }, null, 2);
  }
  if (kind === "cursor-stdio") {
    return JSON.stringify({
      mcpServers: {
        "wally-west": {
          command: "wally",
          args: ["mcp"],
          env: {
            WALLY_URL: origin,
            WALLY_TOKEN: "<TOKEN>"
          }
        }
      }
    }, null, 2);
  }
  if (kind === "vscode-json") {
    return JSON.stringify({
      inputs: [
        {
          type: "promptString",
          id: "wally-token",
          description: "Wally West Bearer / Salus IAM Token",
          password: true
        }
      ],
      servers: {
        "wally-west": {
          type: "http",
          url: endpoint,
          headers: {
            Authorization: "Bearer ${input:wally-token}"
          }
        }
      }
    }, null, 2);
  }
  return endpoint;
}

function copyMcpClientSnippet(kind) {
  const st = ensureMcpStationState();
  const text = buildMcpClientSnippetText(kind);
  copyTextToClipboard(text).then(() => {
    st.copiedKey = kind;
    announce(wwText("Configuração MCP copiada para a área de transferência.", "MCP configuration copied to the clipboard."));
    render();
    window.setTimeout(() => {
      if (state.mcpStation && state.mcpStation.copiedKey === kind) {
        state.mcpStation.copiedKey = "";
        if (route() === "mcp") render();
      }
    }, 1600);
  });
}

/* --- #/mcp View Composition --- */

const MCP_STATION_TABS = ["governance", "tools", "clients"];
const MCP_STATION_SNIPPETS = ["claude-cli", "cursor-http", "vscode-json"];

function mcpActiveTab() {
  const st = ensureMcpStationState();
  return MCP_STATION_TABS.includes(st.tab) ? st.tab : "governance";
}

function mcpActiveSnippet() {
  const st = ensureMcpStationState();
  return MCP_STATION_SNIPPETS.includes(st.snippet) ? st.snippet : "claude-cli";
}

function mcpSourceBadgeMeta(source) {
  if (source === "env_locked") {
    return { cls: "is-bad", label: wwText("Travado por ENV", "Locked by ENV") };
  }
  if (source === "ui_override") {
    return { cls: "is-elixir", label: wwText("Override no Cofre", "Vault override") };
  }
  if (source === "env_default") {
    return { cls: "is-warn", label: wwText("Definido por ENV", "Set by ENV") };
  }
  return { cls: "is-ok", label: wwText("Padrão do motor", "Engine default") };
}

function mcpMetricCardHtml(card) {
  const fill = Math.min(100, Math.max(0, Number(card.pct) || 0));
  return `<article class="metric ${card.cls}">
    <div class="metric-head"><strong>${esc(card.value)}</strong><small>${esc(card.sub)}</small></div>
    <span>${esc(card.label)}</span>
    <div class="track" aria-hidden="true"><svg class="track-fill" viewBox="0 0 100 4" preserveAspectRatio="none" aria-hidden="true" focusable="false"><rect x="0" y="0" width="${fill}" height="4" rx="2" /></svg></div>
  </article>`;
}

function mcpMetricsStripHtml() {
  const st = ensureMcpStationState();
  const cfg = st.config;
  const pr = st.probe;
  const counts = countActiveMcpToolsForMode(cfg.mode, cfg);
  const toolsPct = counts.total ? Math.round((counts.active / counts.total) * 100) : 0;
  const modePct = { full: 100, author_only: 66, read_only: 33 }[cfg.mode] || 0;
  const modeSub = {
    full: wwText("autoria + operação", "authoring + ops"),
    author_only: wwText("só autoria", "authoring only"),
    read_only: wwText("só leitura", "read only")
  }[cfg.mode] || "";
  const srcMeta = mcpSourceBadgeMeta(cfg.source);

  let probeCard = {
    value: "—",
    sub: wwText("não testada", "not tested"),
    label: wwText("Conexão MCP", "MCP connection"),
    pct: 0,
    cls: "metric-pipes"
  };
  if (pr.busy) {
    probeCard = { value: "…", sub: "", label: wwText("Testando conexão", "Testing connection"), pct: 40, cls: "metric-wait" };
  } else if (pr.ran && pr.ok) {
    probeCard = {
      value: "200 OK",
      sub: `${pr.latencyMs} ms`,
      label: `${wwText("Conexão MCP", "MCP connection")} · ${pr.protocolVersion || "2025-03-26"}`,
      pct: 100,
      cls: "metric-ok"
    };
  } else if (pr.ran) {
    probeCard = {
      value: wwText("Falhou", "Failed"),
      sub: `${pr.latencyMs} ms`,
      label: wwText("Conexão MCP", "MCP connection"),
      pct: 100,
      cls: "metric-bad has-alert"
    };
  }

  const cards = [
    { value: cfg.mode, sub: modeSub, label: wwText("Modo do servidor", "Server mode"), pct: modePct, cls: "metric-run" },
    { value: `${counts.active}/${counts.total}`, sub: `${toolsPct}%`, label: wwText("Tools liberadas", "Tools enabled"), pct: toolsPct, cls: "metric-ok" },
    {
      value: cfg.locked ? wwText("Travada", "Locked") : wwText("Editável", "Editable"),
      sub: cfg.source,
      label: `${wwText("Política", "Policy")} · ${srcMeta.label}`,
      pct: 100,
      cls: cfg.locked ? "metric-warn" : "metric-pipes"
    },
    probeCard
  ];

  return `<section class="metrics mcp-metrics" aria-label="${wwText("Resumo do servidor MCP", "MCP server summary")}">${cards.map(mcpMetricCardHtml).join("")}</section>`;
}

function mcpTabsHtml() {
  const st = ensureMcpStationState();
  const tab = mcpActiveTab();
  const counts = countActiveMcpToolsForMode(st.dirty ? st.draftMode : st.config.mode, st.config);
  const items = [
    ["governance", wwText("Governança", "Governance"), ""],
    ["tools", "Tools", `${counts.active}/${counts.total}`],
    ["clients", wwText("Conectar clientes", "Connect clients"), "3"]
  ];
  const buttons = items.map(([key, label, count]) => {
    const sel = key === tab;
    return `<button type="button" class="chip" role="tab" id="mcp-tab-${key}" aria-controls="mcp-panel-${key}" aria-selected="${sel ? "true" : "false"}" tabindex="${sel ? "0" : "-1"}" data-action="mcp-select-tab" data-tab="${key}" data-focus-id="mcp-tab-${key}">${esc(label)}${count ? `<span class="chip-count">${esc(count)}</span>` : ""}</button>`;
  }).join("");
  return `<div class="chips mcp-tabs" role="tablist" aria-label="${wwText("Seções do servidor MCP", "MCP server sections")}">${buttons}</div>`;
}

function mcpGovernancePanelHtml(tab) {
  const st = ensureMcpStationState();
  const cfg = st.config;
  const activeMode = st.dirty ? st.draftMode : cfg.mode;

  const modes = [
    {
      key: "full",
      badge: "15 / 15",
      tone: "elixir",
      title: wwText("Autoria + operação", "Authoring + operations"),
      desc: wwText("Lê, cria pipelines e dispara, cancela e aprova runs, sempre sob ACL e SoD (forbid_trigger_author).", "Reads, writes pipelines and triggers, cancels and approves runs, always under ACL and SoD (forbid_trigger_author).")
    },
    {
      key: "author_only",
      badge: "12 / 15",
      tone: "ok",
      title: wwText("Só autoria", "Authoring only"),
      desc: wwText("Lê, faz lint e grava pipelines (respeita GITOPS_READONLY). Bloqueia disparos, cancelamentos e gates.", "Reads, lints and writes pipelines (respects GITOPS_READONLY). Blocks triggers, cancellations and gates.")
    },
    {
      key: "read_only",
      badge: "11 / 15",
      tone: "warn",
      title: wwText("Só leitura", "Read only"),
      desc: wwText("Diagnóstico, catálogo, schema e lint sem nenhuma alteração de estado.", "Diagnosis, catalog, schema and lint with zero state changes.")
    }
  ];

  const cardsHtml = modes.map((m) => {
    const selected = activeMode === m.key;
    const isSaved = cfg.mode === m.key;
    return `<button type="button" class="mcp-mode-card is-tone-${m.tone}${selected ? " is-selected" : ""}" role="radio" aria-checked="${selected ? "true" : "false"}" data-action="mcp-select-mode" data-mode="${m.key}" data-focus-id="mcp-mode-${m.key}" ${cfg.locked || st.saving ? "disabled" : ""}>
      <div class="mcp-mode-card-top">
        <code class="mcp-mode-code">${esc(m.key)}</code>
        <div class="mcp-mode-badges">
          <span class="micro-tag num">${esc(m.badge)}</span>
          ${isSaved ? `<span class="scope-badge is-pipe">${wwText("Ativo", "Active")}</span>` : ""}
        </div>
      </div>
      <strong>${esc(m.title)}</strong>
      <p>${esc(m.desc)}</p>
    </button>`;
  }).join("");

  const saveDisabled = cfg.locked || st.saving || (!st.dirty && st.draftMode === cfg.mode);

  return `<section class="card mcp-panel" role="tabpanel" id="mcp-panel-governance" aria-labelledby="mcp-tab-governance"${tab === "governance" ? "" : " hidden"}>
    <h2><span>${wwText("Modo do servidor", "Server mode")}</span><em>WALLY_MCP_MODE</em></h2>
    <div class="mcp-panel-body">
      <p class="mcp-panel-lede">${wwText("Define quais tools os assistentes de IA podem chamar via HTTP e stdio. Toda tool continua sujeita a RBAC, ACL por pipeline e auditoria.", "Sets which tools AI assistants may call over HTTP and stdio. Every tool still enforces RBAC, per-pipeline ACL and audit logging.")}</p>
      ${cfg.locked
        ? `<div class="mcp-lock-banner" role="note">
            ${mcpLockIconSvg(15)}
            <div>
              <strong>${wwText("Política travada pelo ambiente", "Policy locked by environment")}</strong>
              <span>${wwText("O nó subiu com WALLY_MCP_MODE_LOCKED=true. Mudanças pela console ficam bloqueadas até liberar no host.", "The node booted with WALLY_MCP_MODE_LOCKED=true. Console changes stay blocked until unlocked on the host.")}</span>
            </div>
          </div>`
        : ""}
      <form id="mcp-mode-form" class="mcp-gov-form" novalidate>
        <div class="mcp-mode-grid" role="radiogroup" aria-label="${wwText("Selecionar modo WALLY_MCP_MODE", "Select WALLY_MCP_MODE")}">
          ${cardsHtml}
        </div>
        <div class="mcp-gov-foot">
          <div class="mcp-gov-status-text">
            <span>${wwText("Salvo:", "Saved:")} <code>${esc(cfg.mode)}</code></span>
            <span>·</span>
            <span>source: <code>${esc(cfg.source)}</code></span>
            ${st.dirty ? `<span class="mcp-unsaved-pill">${wwText("Pendente:", "Pending:")} <code>${esc(st.draftMode)}</code></span>` : ""}
          </div>
          <button type="submit" id="mcp-save-mode-btn" class="primary" data-focus-id="mcp-save-mode-btn" ${saveDisabled ? "disabled" : ""}>${st.saving ? wwText("Salvando…", "Saving…") : wwText("Salvar modo", "Save mode")}</button>
        </div>
      </form>
    </div>
  </section>`;
}

function mcpToolsPanelHtml(tab) {
  const st = ensureMcpStationState();
  const previewMode = st.dirty ? st.draftMode : st.config.mode;
  const rings = mcpSecurityRingsCatalog();
  const counts = countActiveMcpToolsForMode(previewMode, st.config);

  const ringsHtml = rings.map((ring) => {
    const ringActive = ring.tools.filter((t) => isMcpToolAllowedInMode(t, previewMode, st.config)).length;
    const rows = ring.tools.map((tool) => {
      const allowed = isMcpToolAllowedInMode(tool, previewMode, st.config);
      return `<li class="mcp-tool-row${allowed ? " is-allowed" : " is-blocked"}">
        <code class="mcp-tool-name">${esc(tool.name)}</code>
        <span class="mcp-tool-desc">${esc(tool.desc)}</span>
        <span class="micro-tag">${esc(tool.guard)}</span>
        <span class="mcp-tool-state-badge ${allowed ? "is-active" : "is-blocked"}" title="min: ${esc(tool.minMode)}">${allowed ? wwText("Ativa", "Active") : wwText("Bloqueada", "Blocked")}</span>
      </li>`;
    }).join("");

    return `<section class="mcp-ring-block is-tone-${ring.tone}" aria-labelledby="mcp-ring-title-${ring.ring}">
      <header class="mcp-ring-head">
        <div class="mcp-ring-title-row">
          <h3 id="mcp-ring-title-${ring.ring}">${esc(ring.title)}</h3>
          <span class="scope-badge ${ring.ring === 3 ? "is-branch" : "is-pipe"}">${esc(ring.badge)}</span>
        </div>
        <span class="micro-tag num">${ringActive} / ${ring.tools.length}</span>
      </header>
      <ul class="mcp-tool-list">${rows}</ul>
    </section>`;
  }).join("");

  return `<section class="card mcp-panel" role="tabpanel" id="mcp-panel-tools" aria-labelledby="mcp-tab-tools"${tab === "tools" ? "" : " hidden"}>
    <h2><span>${wwText("Tools por anel de segurança", "Tools by security ring")}</span><em>${counts.active}/${counts.total} · ${esc(previewMode)}</em></h2>
    <div class="mcp-panel-body">
      <p class="mcp-panel-lede">${wwText("Estado calculado para o modo", "State evaluated for mode")} <code>${esc(previewMode)}</code>${st.dirty ? ` (${wwText("pré-visualização, ainda não salvo", "preview, not saved yet")})` : ""}.</p>
      <div class="mcp-rings-stack">${ringsHtml}</div>
    </div>
  </section>`;
}

function mcpClientsPanelHtml(tab) {
  const st = ensureMcpStationState();
  const endpoint = mcpStationEndpointUrl();
  const active = mcpActiveSnippet();
  const copied = (k) => st.copiedKey === k;

  const snippets = [
    {
      key: "claude-cli",
      label: "Claude Code",
      title: "Claude Code CLI",
      hint: wwText("Registro via claude mcp add (Streamable HTTP)", "Register via claude mcp add (Streamable HTTP)"),
      buttons: [["claude-cli", wwText("Copiar", "Copy"), "secondary"]],
      text: buildMcpClientSnippetText("claude-cli")
    },
    {
      key: "cursor-http",
      label: "Cursor / Antigravity",
      title: "Cursor & Antigravity",
      hint: wwText("mcpServers remoto (HTTP) ou binário local wally mcp (stdio)", "Remote mcpServers (HTTP) or local wally mcp binary (stdio)"),
      buttons: [["cursor-http", wwText("Copiar HTTP", "Copy HTTP"), "secondary"], ["cursor-stdio", wwText("Copiar stdio", "Copy stdio"), "quiet"]],
      text: buildMcpClientSnippetText("cursor-http")
    },
    {
      key: "vscode-json",
      label: "VS Code",
      title: "VS Code (.vscode/mcp.json)",
      hint: wwText("Pede o token na hora, sem gravar segredo no Git", "Prompts for the token, no secret committed to Git"),
      buttons: [["vscode-json", wwText("Copiar", "Copy"), "secondary"]],
      text: buildMcpClientSnippetText("vscode-json")
    }
  ];

  const pickerHtml = snippets.map((s) => {
    const sel = s.key === active;
    return `<button type="button" class="chip" role="tab" id="mcp-snip-tab-${s.key}" aria-controls="mcp-snip-${s.key}" aria-selected="${sel ? "true" : "false"}" tabindex="${sel ? "0" : "-1"}" data-action="mcp-select-snippet" data-snippet-tab="${s.key}" data-focus-id="mcp-snip-tab-${s.key}">${esc(s.label)}</button>`;
  }).join("");

  const articlesHtml = snippets.map((s) => {
    const btns = s.buttons.map(([key, label, cls]) => `<button type="button" class="${cls}" data-action="mcp-copy-snippet" data-snippet="${key}" data-focus-id="mcp-copy-${key}">${mcpCopyIconSvg(12)}<span>${copied(key) ? wwText("Copiado", "Copied") : esc(label)}</span></button>`).join("");
    return `<article class="mkt-mcp-card mcp-snippet" role="tabpanel" id="mcp-snip-${s.key}" aria-labelledby="mcp-snip-tab-${s.key}"${s.key === active ? "" : " hidden"}>
      <header class="mkt-mcp-card-head">
        <div>
          <h3>${esc(s.title)}</h3>
          <small>${esc(s.hint)}</small>
        </div>
        <div class="mcp-card-btn-pair">${btns}</div>
      </header>
      <pre class="mkt-code-pre"><code>${esc(s.text)}</code></pre>
    </article>`;
  }).join("");

  return `<section class="card mcp-panel" role="tabpanel" id="mcp-panel-clients" aria-labelledby="mcp-tab-clients"${tab === "clients" ? "" : " hidden"}>
    <h2><span>${wwText("Conectar clientes LLM", "Connect LLM clients")}</span><em>HTTP · stdio</em></h2>
    <div class="mcp-panel-body">
      <p class="mcp-panel-lede">${wwText("Gere um token S2S com escopo mínimo no", "Mint a least-privilege S2S token in the")} <a class="ext-safe-link" href="#/auth">Manager</a> ${wwText("e substitua", "and replace")} <code>&lt;TOKEN&gt;</code>.</p>
      <div class="mkt-mcp-endpoints">
        <div class="mkt-mcp-ep-row">
          <span class="scope-badge is-pipe">Streamable HTTP</span>
          <code class="mkt-mcp-ep-code">POST ${esc(endpoint)}</code>
          <button type="button" class="quiet" data-action="mcp-copy-snippet" data-snippet="endpoint" data-focus-id="mcp-copy-ep">${mcpCopyIconSvg(12)}<span>${copied("endpoint") ? wwText("Copiada", "Copied") : wwText("Copiar URL", "Copy URL")}</span></button>
        </div>
        <div class="mkt-mcp-ep-row">
          <span class="scope-badge is-branch">stdio</span>
          <code class="mkt-mcp-ep-code">wally mcp</code>
          <button type="button" class="quiet" data-action="mcp-copy-snippet" data-snippet="stdio-cmd" data-focus-id="mcp-copy-stdio-cmd">${mcpCopyIconSvg(12)}<span>${copied("stdio-cmd") ? wwText("Copiado", "Copied") : wwText("Copiar comando", "Copy command")}</span></button>
        </div>
      </div>
      <div class="chips mcp-snippet-picker" role="tablist" aria-label="${wwText("Cliente LLM", "LLM client")}">${pickerHtml}</div>
      ${articlesHtml}
    </div>
  </section>`;
}

function mcpStationView() {
  const st = ensureMcpStationState();
  const tab = mcpActiveTab();
  const pr = st.probe;
  const helpIcon = typeof docHelpIconSvg === "function" ? docHelpIconSvg() : "";
  const actionsHtml = `<div class="page-head-actions">
    <a class="quiet doc-help-link" href="#/docs/servidor-mcp-controle-llms" data-focus-id="mcp-doc-guide">${helpIcon}<span>${wwText("Guia MCP", "MCP guide")}</span></a>
    <button type="button" class="secondary" data-action="mcp-refresh-config" data-focus-id="mcp-refresh-config" ${st.loading ? "disabled" : ""}><span>${wwText("Recarregar", "Reload")}</span></button>
    <button type="button" class="primary" data-action="mcp-run-probe" data-focus-id="mcp-head-probe" ${pr.busy ? "disabled" : ""}>${mcpPulseProbeIconSvg(14)}<span>${pr.busy ? wwText("Testando…", "Testing…") : wwText("Testar conexão", "Test connection")}</span></button>
  </div>`;

  const probeError = pr.ran && !pr.ok
    ? `<p class="banner" role="alert"><strong>${wwText("Falha no handshake MCP", "MCP handshake failed")} (${pr.latencyMs} ms):</strong> ${esc(pr.error)}</p>`
    : "";

  const bodyHtml = `<div id="mcp-station" class="mcp-station">
    ${st.error ? `<p class="banner" role="alert">${esc(st.error)}</p>` : ""}
    ${st.notice ? `<p class="ext-station-notice" role="status">${esc(st.notice)}</p>` : ""}
    ${probeError}
    ${mcpMetricsStripHtml()}
    ${mcpTabsHtml()}
    ${mcpGovernancePanelHtml(tab)}
    ${mcpToolsPanelHtml(tab)}
    ${mcpClientsPanelHtml(tab)}
  </div>`;

  return shell(
    wwText("MCP & IA", "MCP & AI"),
    wwText("IA criando pipelines e operando o Wally West com permissões controladas.", "AI authoring pipelines and operating Wally West under controlled permissions."),
    bodyHtml,
    actionsHtml,
    { eyebrow: wwText("INTEGRAÇÃO COM IA", "AI INTEGRATION"), eyebrowTone: "elixir" }
  );
}

/* --- Event Handlers Delegated from app.js --- */

function handleMcpStationAction(action, button) {
  const st = ensureMcpStationState();
  if (action === "mcp-select-tab") {
    const nextTab = button.dataset.tab || "governance";
    st.tab = MCP_STATION_TABS.includes(nextTab) ? nextTab : "governance";
    state.focusId = `mcp-tab-${st.tab}`;
    render();
    return true;
  }
  if (action === "mcp-select-snippet") {
    const nextSnippet = button.dataset.snippetTab || "claude-cli";
    st.snippet = MCP_STATION_SNIPPETS.includes(nextSnippet) ? nextSnippet : "claude-cli";
    state.focusId = `mcp-snip-tab-${st.snippet}`;
    render();
    return true;
  }
  if (action === "mcp-select-mode") {
    if (st.config.locked || st.saving) return true;
    const nextMode = normalizeMcpModeValue(button.dataset.mode || "full");
    st.draftMode = nextMode;
    st.dirty = nextMode !== st.config.mode;
    st.notice = "";
    st.error = "";
    state.focusId = `mcp-mode-${nextMode}`;
    render();
    return true;
  }
  if (action === "mcp-run-probe") {
    runMcpHandshakeProbe();
    return true;
  }
  if (action === "mcp-refresh-config") {
    st.notice = "";
    loadMcpStation(true);
    return true;
  }
  if (action === "mcp-copy-snippet") {
    copyMcpClientSnippet(button.dataset.snippet || "endpoint");
    return true;
  }
  return false;
}

function handleMcpStationSubmit(event) {
  const form = event && event.target;
  if (!form) return false;
  if (form.id === "mcp-mode-form") {
    saveMcpGovernanceMode(event);
    return true;
  }
  return false;
}

function handleMcpStationKeydown(event) {
  if (route() !== "mcp") return false;
  const tabBtn = event.target && event.target.closest && event.target.closest(".mcp-tabs [role='tab'], .mcp-snippet-picker [role='tab']");
  if (tabBtn && ["ArrowLeft", "ArrowRight"].includes(event.key)) {
    event.preventDefault();
    const st = ensureMcpStationState();
    const isMain = Boolean(tabBtn.closest(".mcp-tabs"));
    const order = isMain ? MCP_STATION_TABS : MCP_STATION_SNIPPETS;
    const cur = isMain ? mcpActiveTab() : mcpActiveSnippet();
    const delta = event.key === "ArrowRight" ? 1 : -1;
    const next = order[(Math.max(0, order.indexOf(cur)) + delta + order.length) % order.length];
    if (isMain) {
      st.tab = next;
      state.focusId = `mcp-tab-${next}`;
    } else {
      st.snippet = next;
      state.focusId = `mcp-snip-tab-${next}`;
    }
    render();
    return true;
  }
  const modeBtn = event.target && event.target.closest && event.target.closest(".mcp-mode-card[role='radio']");
  if (modeBtn && ["ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown"].includes(event.key)) {
    const st = ensureMcpStationState();
    if (st.config.locked || st.saving) return false;
    event.preventDefault();
    const order = ["full", "author_only", "read_only"];
    const cur = st.dirty ? st.draftMode : st.config.mode;
    const idx = Math.max(0, order.indexOf(cur));
    const delta = (event.key === "ArrowRight" || event.key === "ArrowDown") ? 1 : -1;
    const nextMode = order[(idx + delta + order.length) % order.length];
    st.draftMode = nextMode;
    st.dirty = nextMode !== st.config.mode;
    state.focusId = `mcp-mode-${nextMode}`;
    render();
    return true;
  }
  return false;
}
