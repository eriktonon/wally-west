/* ==========================================================================
   Estação #/plugins — Extensões de CI/CD · Plugin SDK v1 (Camadas 1 e 2)
   Consome GET/POST /api/v1/plugin-packages, GET /api/v1/plugin-packages/catalog,
   POST /api/v1/plugin-packages/catalog/:id/install, GET/DELETE /api/v1/plugin-packages/:id,
   POST /api/v1/plugin-packages/:id/{enable,disable,credentials/rotate} e deliveries.
   100% CI/CD-First, 100% desabilitado por padrão, zero atributos inline de estilo,
   zero emojis, links seguros #/..., WCAG 2.1 AA.
   ========================================================================== */

function extRefreshIconSvg(size = 14) {
  return `<svg viewBox="0 0 16 16" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">
    <path d="M13.4 8a5.4 5.4 0 1 1-1.4-3.6" />
    <path d="M13.5 2.4v2.7h-2.7" />
  </svg>`;
}

function extPlusIconSvg(size = 14) {
  return `<svg viewBox="0 0 16 16" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">
    <path d="M8 3.2v9.6M3.2 8h9.6" />
  </svg>`;
}

function extOpenPageIconSvg(size = 13) {
  return `<svg viewBox="0 0 16 16" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">
    <path d="M6.2 3.5H3.8A1.3 1.3 0 0 0 2.5 4.8v7.4a1.3 1.3 0 0 0 1.3 1.3h7.4a1.3 1.3 0 0 0 1.3-1.3V9.8" />
    <path d="M9.5 2.5h4v4M13.3 2.7 7.6 8.4" />
  </svg>`;
}

function ensurePlatformExtensionsState() {
  if (!state.platformExtensions || typeof state.platformExtensions !== "object") {
    state.platformExtensions = {
      activeTab: "installed",
      userPickedTab: false,
      sdkPackagesLoaded: false,
      sdkPackagesLoading: false,
      sdkPackagesError: "",
      sdkPackages: [],
      bundledCatalogLoaded: false,
      bundledCatalog: [],
      sdkBusyId: "",
      sdkNotice: "",
      sdkDeliveriesPluginId: "",
      sdkDeliveriesLoading: false,
      sdkDeliveriesError: "",
      sdkDeliveries: [],
      installModal: {
        open: false,
        sha256: "",
        file: null,
        fileName: "",
        busy: false,
        error: ""
      },
      consentModal: {
        open: false,
        plugin: null,
        detail: null,
        loading: false,
        grant: [],
        pinToMenu: false,
        pipelineScopeMode: "selected",
        selectedPipelines: [],
        allScopeConfirmed: false,
        backendAckHost: "",
        backendAckPort: "",
        backendAckIpsText: "",
        backendAckConfirmed: false,
        privacyConfirmed: false,
        grantTrusted: false,
        trustedConfirmed: false,
        confirmId: "",
        busy: false,
        error: ""
      },
      credentialsModal: {
        open: false,
        pluginId: "",
        apiKey: "",
        webhookSecret: "",
        copiedKey: ""
      }
    };
  }
  if (!Array.isArray(state.platformExtensions.bundledCatalog)) {
    state.platformExtensions.bundledCatalog = [];
  }
  if (!["installed", "develop"].includes(state.platformExtensions.activeTab)) {
    state.platformExtensions.activeTab = "installed";
  }
  return state.platformExtensions;
}

async function sha256HexUtf8(text) {
  const raw = String(text || "");
  if (typeof crypto !== "undefined" && crypto.subtle && typeof crypto.subtle.digest === "function" && typeof TextEncoder !== "undefined") {
    try {
      const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(raw));
      return Array.from(new Uint8Array(buf)).map((b) => b.toString(16).padStart(2, "0")).join("");
    } catch (_e) {
      // Fallback to pure JS SHA-256 on non-secure HTTP LAN origins
    }
  }
  const bytes = [];
  for (let i = 0; i < raw.length; i++) {
    const c = raw.charCodeAt(i);
    if (c < 0x80) bytes.push(c);
    else if (c < 0x800) bytes.push(0xc0 | (c >> 6), 0x80 | (c & 0x3f));
    else if (c >= 0xd800 && c <= 0xdbff && i + 1 < raw.length) {
      i += 1;
      const c2 = raw.charCodeAt(i);
      const cp = 0x10000 + (((c & 0x3ff) << 10) | (c2 & 0x3ff));
      bytes.push(0xf0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3f), 0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f));
    } else bytes.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 0x3f), 0x80 | (c & 0x3f));
  }
  const bitLen = bytes.length * 8;
  bytes.push(0x80);
  while ((bytes.length % 64) !== 56) bytes.push(0);
  for (let i = 7; i >= 0; i--) bytes.push(Math.floor(bitLen / Math.pow(2, i * 8)) & 0xff);
  const K = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
  ];
  let H0 = 0x6a09e667, H1 = 0xbb67ae85, H2 = 0x3c6ef372, H3 = 0xa54ff53a;
  let H4 = 0x510e527f, H5 = 0x9b05688c, H6 = 0x1f83d9ab, H7 = 0x5be0cd19;
  const rrot = (x, n) => (x >>> n) | (x << (32 - n));
  const w = new Array(64);
  for (let off = 0; off < bytes.length; off += 64) {
    for (let i = 0; i < 16; i++) {
      w[i] = ((bytes[off + i * 4] << 24) | (bytes[off + i * 4 + 1] << 16) | (bytes[off + i * 4 + 2] << 8) | bytes[off + i * 4 + 3]) >>> 0;
    }
    for (let i = 16; i < 64; i++) {
      const s0 = rrot(w[i - 15], 7) ^ rrot(w[i - 15], 18) ^ (w[i - 15] >>> 3);
      const s1 = rrot(w[i - 2], 17) ^ rrot(w[i - 2], 19) ^ (w[i - 2] >>> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) >>> 0;
    }
    let a = H0, b = H1, c = H2, d = H3, e = H4, f = H5, g = H6, h = H7;
    for (let i = 0; i < 64; i++) {
      const S1 = rrot(e, 6) ^ rrot(e, 11) ^ rrot(e, 25);
      const ch = (e & f) ^ ((~e) & g);
      const t1 = (h + S1 + ch + K[i] + w[i]) >>> 0;
      const S0 = rrot(a, 2) ^ rrot(a, 13) ^ rrot(a, 22);
      const maj = (a & b) ^ (a & c) ^ (b & c);
      const t2 = (S0 + maj) >>> 0;
      h = g; g = f; f = e; e = (d + t1) >>> 0; d = c; c = b; b = a; a = (t1 + t2) >>> 0;
    }
    H0 = (H0 + a) >>> 0; H1 = (H1 + b) >>> 0; H2 = (H2 + c) >>> 0; H3 = (H3 + d) >>> 0;
    H4 = (H4 + e) >>> 0; H5 = (H5 + f) >>> 0; H6 = (H6 + g) >>> 0; H7 = (H7 + h) >>> 0;
  }
  return [H0, H1, H2, H3, H4, H5, H6, H7].map((v) => v.toString(16).padStart(8, "0")).join("");
}

function buildTrustedConsentText(host, ips, sha256) {
  const h = host || wwText("(sem backend)", "(no backend)");
  const ipStr = Array.isArray(ips) && ips.length ? ips.join(", ") : wwText("(nenhum)", "(none)");
  const digest = sha256 || "—";
  return wwText(
    `Modo confiável (trusted) — risco máximo. Este plugin roda dentro da página do Wally, sem isolamento. Ele poderá: (1) ler e alterar todo o conteúdo da tela, incluindo o que você digita (inclusive o Token Admin guardado em sessionStorage desta aba); (2) fazer qualquer chamada à API do Wally com a sua identidade e as suas permissões (Vault, tokens, pipelines, backups, instalação de outros plugins, disparo de execuções) sem o limite de permissões do manifesto; (3) ler localStorage/sessionStorage e registrar service workers e caches; (4) enviar esses dados ao backend do plugin (${h}, IPs ${ipStr}), a qualquer destino que o Wally alcance e, por WebRTC/DNS, a terceiros. As restrições de permissions não são aplicadas no servidor a este modo. Conceda apenas a plugins internos revisados linha a linha, com digest ${digest} conferido fora de banda. Removê-lo não apaga o que ele já copiou.`,
    `Trusted mode — maximum risk. This plugin runs inside the Wally page with no isolation. It can: (1) read and modify all screen content, including everything you type (including the Admin Token stored in this tab's sessionStorage); (2) make any Wally API call with your identity and permissions (Vault, tokens, pipelines, backups, installing other plugins, triggering runs) without manifest permission limits; (3) read localStorage/sessionStorage and register service workers and caches; (4) send that data to the plugin backend (${h}, IPs ${ipStr}), to any destination reachable by Wally, and to third parties via WebRTC/DNS. Manifest permission restrictions are not enforced server-side in this mode. Grant only to internal plugins reviewed line by line, with digest ${digest} verified out of band. Removing it does not erase data already copied.`
  );
}

function pickPluginI18n(val, fallback) {
  if (!val) return String(fallback || "");
  if (typeof val === "string") return val;
  const lang = typeof wwLanguage === "string" && wwLanguage === "en" ? "en" : "pt-BR";
  return String(val[lang] || val["pt-BR"] || val.en || fallback || "");
}

function extractListFromApiPayload(res, extraKey) {
  if (Array.isArray(res)) return res;
  if (!res || typeof res !== "object") return [];
  if (Array.isArray(res.data)) return res.data;
  if (extraKey && Array.isArray(res[extraKey])) return res[extraKey];
  if (Array.isArray(res.plugins)) return res.plugins;
  if (Array.isArray(res.catalog)) return res.catalog;
  return [];
}

function resolvePluginExtensions(pkg, extState) {
  if (!pkg || typeof pkg !== "object") return [];
  if (Array.isArray(pkg.extensions)) return pkg.extensions;
  if (pkg.manifest && Array.isArray(pkg.manifest.extensions)) return pkg.manifest.extensions;
  const cat = (Array.isArray(extState && extState.bundledCatalog) ? extState.bundledCatalog : [])
    .find((c) => c && c.id === pkg.id);
  if (cat && Array.isArray(cat.extensions)) return cat.extensions;
  if (cat && cat.manifest && Array.isArray(cat.manifest.extensions)) return cat.manifest.extensions;
  const regList = typeof getRegistryPlugins === "function" ? getRegistryPlugins() : [];
  const reg = regList.find((r) => r && r.id === pkg.id);
  if (reg && Array.isArray(reg.extensions)) return reg.extensions;
  return [];
}

function resolvePluginPinToMenu(pkg) {
  if (!pkg || typeof pkg !== "object") return false;
  if (typeof pkg.pin_to_menu === "boolean") return pkg.pin_to_menu;
  const regList = typeof getRegistryPlugins === "function" ? getRegistryPlugins() : [];
  const reg = regList.find((r) => r && r.id === pkg.id);
  if (reg && typeof reg.pin_to_menu === "boolean") return reg.pin_to_menu;
  return false;
}

async function loadPluginSdkPackages(force = false) {
  const extState = ensurePlatformExtensionsState();
  if (extState.sdkPackagesLoading && !force) return;
  extState.sdkPackagesLoading = true;
  extState.sdkPackagesError = "";
  try {
    const needBg = !state.health || !Array.isArray(state.pipelines) || state.pipelines.length === 0;
    const [pkgsRes, catalogRes, healthRes, pipesRes] = await Promise.all([
      api("/api/v1/plugin-packages"),
      api("/api/v1/plugin-packages/catalog").catch(() => null),
      needBg ? api("/health").catch(() => null) : Promise.resolve(null),
      needBg ? api("/api/v1/pipelines").catch(() => null) : Promise.resolve(null)
    ]);
    if (healthRes) state.health = healthRes;
    if (pipesRes && Array.isArray(pipesRes.data)) state.pipelines = pipesRes.data;

    const list = extractListFromApiPayload(pkgsRes, "plugins");
    extState.sdkPackages = list;
    extState.sdkPackagesLoaded = true;
    extState.sdkPackagesError = "";

    if (catalogRes !== null) {
      extState.bundledCatalog = extractListFromApiPayload(catalogRes, "catalog");
      extState.bundledCatalogLoaded = true;
    }

    if (!extState.sdkDeliveriesPluginId && list.length > 0) {
      const withBackend = list.find((p) => p && p.backend && p.backend.configured);
      if (withBackend) extState.sdkDeliveriesPluginId = withBackend.id;
    }
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    extState.sdkPackagesError = (error && error.message)
      ? error.message
      : wwText("Não foi possível carregar os pacotes de plugins do SDK.", "Could not load SDK plugin packages.");
  } finally {
    extState.sdkPackagesLoading = false;
  }
}

async function refreshPlatformExtensionsStation(force = false) {
  const extState = ensurePlatformExtensionsState();
  if (!extState.sdkPackagesLoaded || !extState.bundledCatalogLoaded || force) {
    await loadPluginSdkPackages(force);
  }
  if (typeof refreshPluginRegistry === "function" && force) {
    await refreshPluginRegistry(true);
  }
  if (route() === "plugins" && !isUserTypingInOverlayOrProtectedInput()) {
    lastHtml = "";
    render();
  }
}

const loadPlatformExtensions = refreshPlatformExtensionsStation;

function syncPlatformExtensionsRoute() {
  const extState = ensurePlatformExtensionsState();
  extState.sdkNotice = "";
  render();
  refreshPlatformExtensionsStation(false);
}

function handlePlatformExtensionSse(_payload) {
  if (route() === "plugins" && !isUserTypingInOverlayOrProtectedInput()) {
    refreshPlatformExtensionsStation(true);
  } else {
    const extState = ensurePlatformExtensionsState();
    extState.sdkPackagesLoaded = false;
  }
}

async function installBundledCatalogPlugin(pluginId) {
  const cleanId = String(pluginId || "").trim();
  if (!cleanId) return;
  const extState = ensurePlatformExtensionsState();
  extState.sdkBusyId = cleanId;
  extState.sdkNotice = "";
  extState.sdkPackagesError = "";
  render();
  try {
    await api(`/api/v1/plugin-packages/catalog/${encodeURIComponent(cleanId)}/install`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({})
    });
    extState.sdkNotice = wwText(
      `Pacote nativo "${cleanId}" instalado (desabilitado por padrão). Revise as permissões e clique em Habilitar quando desejar ativá-lo.`,
      `Bundled package "${cleanId}" installed (disabled by default). Review permissions and click Enable when ready.`
    );
    if (typeof announce === "function") announce(extState.sdkNotice);
    await loadPluginSdkPackages(true);
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    extState.sdkPackagesError = (error && error.message)
      ? error.message
      : wwText("Falha ao instalar pacote do catálogo nativo.", "Failed to install package from bundled catalog.");
  } finally {
    extState.sdkBusyId = "";
    lastHtml = "";
    render();
  }
}

async function loadPluginSdkDeliveries(pluginId) {
  const extState = ensurePlatformExtensionsState();
  const id = String(pluginId || extState.sdkDeliveriesPluginId || "").trim();
  if (!id) return;
  extState.sdkDeliveriesPluginId = id;
  extState.sdkDeliveriesLoading = true;
  extState.sdkDeliveriesError = "";
  render();
  try {
    const res = await api(`/api/v1/plugin-packages/${encodeURIComponent(id)}/deliveries`);
    extState.sdkDeliveries = extractListFromApiPayload(res, "deliveries");
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    extState.sdkDeliveriesError = (error && error.message)
      ? error.message
      : wwText("Falha ao carregar entregas de webhook.", "Failed to load webhook deliveries.");
  } finally {
    extState.sdkDeliveriesLoading = false;
    lastHtml = "";
    render();
  }
}

function effectiveInstalledPackages(extState) {
  const pkgs = Array.isArray(extState.sdkPackages) ? extState.sdkPackages : [];
  const catalog = Array.isArray(extState.bundledCatalog) ? extState.bundledCatalog : [];
  const seen = new Set(pkgs.map((p) => p && p.id).filter(Boolean));
  const extra = catalog
    .filter((c) => c && c.id && c.installed === true && !seen.has(c.id))
    .map((c) => ({
      ...c,
      bundled: true,
      state: c.state && c.state !== "not_installed" ? c.state : "disabled",
      isolation: c.isolation || "sandboxed",
      pin_to_menu: Boolean(c.pin_to_menu)
    }));
  return pkgs.concat(extra);
}

async function openPluginConsentModal(pluginId) {
  const extState = ensurePlatformExtensionsState();
  const pkg = effectiveInstalledPackages(extState).find((p) => p && p.id === pluginId);
  if (!pkg) return;
  const cm = extState.consentModal;
  const initialGrant = (pkg.state === "enabled" && Array.isArray(pkg.permissions_granted) && pkg.permissions_granted.length > 0)
    ? pkg.permissions_granted.slice()
    : (Array.isArray(pkg.permissions_requested) ? pkg.permissions_requested.slice() : []);

  cm.open = true;
  cm.plugin = pkg;
  cm.detail = null;
  cm.loading = true;
  cm.grant = initialGrant;
  cm.pinToMenu = resolvePluginPinToMenu(pkg);
  cm.pipelineScopeMode = pkg.pipeline_scope === "all" ? "all" : "selected";
  cm.selectedPipelines = Array.isArray(pkg.pipeline_scope) ? pkg.pipeline_scope.slice() : [];
  cm.allScopeConfirmed = false;
  cm.backendAckHost = (pkg.backend && pkg.backend.host) || "";
  cm.backendAckPort = (pkg.backend && pkg.backend.port != null) ? String(pkg.backend.port) : "";
  cm.backendAckIpsText = (pkg.backend && Array.isArray(pkg.backend.ips)) ? pkg.backend.ips.join(", ") : "";
  cm.backendAckConfirmed = false;
  cm.privacyConfirmed = false;
  cm.grantTrusted = false;
  cm.trustedConfirmed = false;
  cm.confirmId = "";
  cm.busy = false;
  cm.error = "";
  lastHtml = "";
  render();

  try {
    const detail = await api(`/api/v1/plugin-packages/${encodeURIComponent(pluginId)}`);
    const rawDoc = (detail && detail.data && typeof detail.data === "object" && !Array.isArray(detail.data))
      ? detail.data
      : (detail && typeof detail === "object" && !Array.isArray(detail) ? detail : null);
    const merged = (rawDoc && rawDoc.id) ? { ...pkg, ...rawDoc } : pkg;
    cm.detail = merged;
    if (rawDoc && typeof rawDoc.pin_to_menu === "boolean") {
      cm.pinToMenu = rawDoc.pin_to_menu;
    }
    const be = (merged && merged.backend) || pkg.backend || {};
    if (be.host) cm.backendAckHost = String(be.host);
    if (be.port != null) cm.backendAckPort = String(be.port);
    if (Array.isArray(be.ips) && be.ips.length) cm.backendAckIpsText = be.ips.join(", ");
  } catch (_err) {
    cm.detail = pkg;
  } finally {
    cm.loading = false;
    lastHtml = "";
    render();
  }
}

async function submitPluginEnableConsent(event) {
  if (event && typeof event.preventDefault === "function") event.preventDefault();
  const extState = ensurePlatformExtensionsState();
  const cm = extState.consentModal;
  if (!cm.open || !cm.plugin || cm.busy) return;
  const pkg = cm.detail || cm.plugin;
  const hasBackend = Boolean(pkg.backend && pkg.backend.configured);
  const hasEvents = Array.isArray(pkg.events) && pkg.events.length > 0;
  const needsScope = hasEvents || (hasBackend && cm.grant.some((p) => p.endsWith(":read")));
  const wantsTrusted = Boolean(cm.grantTrusted && pkg.isolation === "trusted");

  if (!cm.privacyConfirmed) {
    cm.error = wwText("Confirme o aviso de privacidade antes de habilitar.", "Confirm the privacy notice before enabling.");
    render();
    return;
  }

  let backendAck = undefined;
  if (hasBackend) {
    const host = String(cm.backendAckHost || "").trim();
    const port = Number(cm.backendAckPort);
    const ips = String(cm.backendAckIpsText || "").split(/[\s,]+/).map((s) => s.trim()).filter(Boolean);
    if (!cm.backendAckConfirmed || !host || !Number.isInteger(port) || port < 1 || port > 65535 || !ips.length) {
      cm.error = wwText("Confirme o host, porta e IPs resolvidos do backend (backend_ack).", "Confirm the resolved backend host, port and IPs (backend_ack).");
      render();
      return;
    }
    backendAck = { host, port, ips };
  }

  let pipelineScope = undefined;
  if (needsScope) {
    if (cm.pipelineScopeMode === "all") {
      if (!cm.allScopeConfirmed) {
        cm.error = wwText("Confirme explicitamente o escopo 'all' (todas as pipelines).", "Explicitly confirm the 'all' pipeline scope.");
        render();
        return;
      }
      pipelineScope = "all";
    } else {
      if (!cm.selectedPipelines.length) {
        cm.error = wwText("Selecione ao menos uma pipeline para pipeline_scope ou escolha 'all'.", "Select at least one pipeline for pipeline_scope or choose 'all'.");
        render();
        return;
      }
      pipelineScope = cm.selectedPipelines.slice();
    }
  }

  const exts = resolvePluginExtensions(pkg, extState);
  const hasPageExt = exts.some((e) => e && e.point === "page");

  const payload = {
    grant: cm.grant.slice(),
    grant_trusted: wantsTrusted,
    pin_to_menu: Boolean(hasPageExt && cm.pinToMenu)
  };
  if (backendAck) payload.backend_ack = backendAck;
  if (pipelineScope !== undefined) payload.pipeline_scope = pipelineScope;

  if (wantsTrusted) {
    if (!cm.trustedConfirmed || String(cm.confirmId || "").trim() !== pkg.id) {
      cm.error = wwText(
        `Para modo trusted, marque a confirmação e digite exatamente o id "${pkg.id}".`,
        `For trusted mode, check the confirmation and type the exact id "${pkg.id}".`
      );
      render();
      return;
    }
    const consentText = buildTrustedConsentText(
      backendAck ? backendAck.host : "",
      backendAck ? backendAck.ips : [],
      pkg.pkg_sha256
    );
    payload.confirm_id = String(cm.confirmId || "").trim();
    payload.consent_text_sha256 = await sha256HexUtf8(consentText);
  }

  cm.busy = true;
  cm.error = "";
  render();

  try {
    const res = await api(`/api/v1/plugin-packages/${encodeURIComponent(pkg.id)}/enable`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(payload)
    });
    cm.open = false;
    cm.busy = false;
    extState.sdkNotice = wwText(`Plugin "${pkg.id}" habilitado.`, `Plugin "${pkg.id}" enabled.`);
    if (typeof announce === "function") announce(extState.sdkNotice);
    if (res && res.credentials && (res.credentials.api_key || res.credentials.webhook_secret)) {
      extState.credentialsModal = {
        open: true,
        pluginId: pkg.id,
        apiKey: res.credentials.api_key || "",
        webhookSecret: res.credentials.webhook_secret || "",
        copiedKey: ""
      };
    }
    await loadPluginSdkPackages(true);
    if (typeof refreshPluginRegistry === "function") await refreshPluginRegistry(true);
    lastHtml = "";
    render();
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    cm.busy = false;
    cm.error = (error && error.message) ? error.message : wwText("Falha ao habilitar plugin.", "Failed to enable plugin.");
    render();
  }
}

async function disablePluginSdkPackage(pluginId) {
  const extState = ensurePlatformExtensionsState();
  extState.sdkBusyId = pluginId;
  extState.sdkNotice = "";
  render();
  try {
    await api(`/api/v1/plugin-packages/${encodeURIComponent(pluginId)}/disable`, { method: "POST" });
    extState.sdkNotice = wwText(`Plugin "${pluginId}" desabilitado.`, `Plugin "${pluginId}" disabled.`);
    if (typeof announce === "function") announce(extState.sdkNotice);
    await loadPluginSdkPackages(true);
    if (typeof refreshPluginRegistry === "function") await refreshPluginRegistry(true);
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    extState.sdkPackagesError = (error && error.message) ? error.message : wwText("Falha ao desabilitar plugin.", "Failed to disable plugin.");
  } finally {
    extState.sdkBusyId = "";
    lastHtml = "";
    render();
  }
}

async function uninstallPluginSdkPackage(pluginId) {
  const ok = typeof window !== "undefined" && typeof window.confirm === "function"
    ? window.confirm(wwText(`Desinstalar o plugin "${pluginId}" e revogar suas credenciais?`, `Uninstall plugin "${pluginId}" and revoke its credentials?`))
    : true;
  if (!ok) return;
  const extState = ensurePlatformExtensionsState();
  extState.sdkBusyId = pluginId;
  extState.sdkNotice = "";
  render();
  try {
    await api(`/api/v1/plugin-packages/${encodeURIComponent(pluginId)}`, { method: "DELETE" });
    extState.sdkNotice = wwText(`Plugin "${pluginId}" desinstalado.`, `Plugin "${pluginId}" uninstalled.`);
    if (typeof announce === "function") announce(extState.sdkNotice);
    await loadPluginSdkPackages(true);
    if (typeof refreshPluginRegistry === "function") await refreshPluginRegistry(true);
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    extState.sdkPackagesError = (error && error.message) ? error.message : wwText("Falha ao desinstalar plugin.", "Failed to uninstall plugin.");
  } finally {
    extState.sdkBusyId = "";
    lastHtml = "";
    render();
  }
}

async function rotatePluginSdkCredential(pluginId, kind) {
  const extState = ensurePlatformExtensionsState();
  extState.sdkBusyId = pluginId;
  render();
  try {
    const res = await api(`/api/v1/plugin-packages/${encodeURIComponent(pluginId)}/credentials/rotate`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ kind })
    });
    const creds = (res && res.credentials) || res || {};
    extState.credentialsModal = {
      open: true,
      pluginId,
      apiKey: creds.api_key || "",
      webhookSecret: creds.webhook_secret || "",
      copiedKey: ""
    };
    await loadPluginSdkPackages(true);
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    extState.sdkPackagesError = (error && error.message) ? error.message : wwText("Falha ao rotacionar credencial.", "Failed to rotate credential.");
  } finally {
    extState.sdkBusyId = "";
    lastHtml = "";
    render();
  }
}

async function submitPluginInstallPackage(event) {
  if (event && typeof event.preventDefault === "function") event.preventDefault();
  const extState = ensurePlatformExtensionsState();
  const im = extState.installModal;
  if (!im.open || im.busy) return;
  const sha = String(im.sha256 || "").trim().toLowerCase();
  if (!/^[0-9a-f]{64}$/.test(sha)) {
    im.error = wwText("Informe o SHA-256 exato do pacote (64 caracteres hexadecimais).", "Enter the exact package SHA-256 (64 hex characters).");
    render();
    return;
  }
  if (!im.file) {
    im.error = wwText("Selecione um arquivo .tgz do plugin.", "Select a plugin .tgz file.");
    render();
    return;
  }
  im.busy = true;
  im.error = "";
  render();
  try {
    const headers = typeof authHeaders === "function" ? authHeaders() : {};
    headers["Content-Type"] = "application/gzip";
    headers["X-Wally-Package-Sha256"] = sha;
    const response = await fetch("/api/v1/plugin-packages", {
      method: "POST",
      credentials: "same-origin",
      headers,
      body: im.file
    });
    const txt = await response.text();
    let body = null;
    try { body = txt ? JSON.parse(txt) : null; } catch (_e) { body = { error: txt }; }
    if (!response.ok) {
      throw new Error((body && (body.message || body.error)) || `HTTP ${response.status}`);
    }
    im.open = false;
    im.busy = false;
    im.file = null;
    im.fileName = "";
    im.sha256 = "";
    extState.userPickedTab = true;
    extState.activeTab = "installed";
    extState.sdkNotice = wwText("Pacote instalado com sucesso (desabilitado por padrão). Revise e habilite na lista.", "Package installed successfully (disabled by default). Review and enable from the list.");
    if (typeof announce === "function") announce(extState.sdkNotice);
    await loadPluginSdkPackages(true);
    lastHtml = "";
    render();
  } catch (error) {
    im.busy = false;
    im.error = (error && error.message) ? error.message : wwText("Falha ao enviar pacote.", "Failed to upload package.");
    render();
  }
}

function pluginSdkModalsHtml() {
  const extState = ensurePlatformExtensionsState();
  const parts = [];

  // 1. Install .tgz modal
  const im = extState.installModal;
  if (im && im.open) {
    parts.push(`<div class="modal-backdrop plg-modal-backdrop" role="presentation" data-action="plg-close-install-backdrop">
      <div class="modal card plg-modal" id="plg-install-dialog" role="dialog" aria-modal="true" aria-labelledby="plg-install-title">
        <header class="plg-modal-head">
          <div>
            <p class="eyebrow">SDK v1 · UPLOAD</p>
            <h2 id="plg-install-title">${wwText("Instalar pacote de plugin (.tgz)", "Install plugin package (.tgz)")}</h2>
          </div>
          <button type="button" class="quiet" data-action="plg-close-install" aria-label="${wwText("Fechar", "Close")}">×</button>
        </header>
        <form id="plg-install-form" class="plg-modal-form" novalidate>
          <p class="plg-modal-lede">${wwText("O SHA-256 deve ser conferido fora de banda na release do time dono do plugin. Todo pacote nasce 100% desabilitado até consentimento explícito.", "Verify the SHA-256 out of band from the plugin owner's release. Every package installs 100% disabled until explicit consent.")}</p>
          ${im.error ? `<p class="banner" role="alert">${esc(im.error)}</p>` : ""}
          <label class="plg-field" for="plg-install-file">
            <span>${wwText("Pacote (.tgz, máx. 5 MiB)", "Package (.tgz, max 5 MiB)")}</span>
            <input id="plg-install-file" type="file" accept=".tgz,.tar.gz,application/gzip" ${im.busy ? "disabled" : ""} />
            ${im.fileName ? `<small class="plg-hint">${esc(im.fileName)}</small>` : ""}
          </label>
          <label class="plg-field" for="plg-install-sha">
            <span>X-Wally-Package-Sha256 (${wwText("64 hex obrigatório", "64 hex required")})</span>
            <input id="plg-install-sha" type="text" value="${esc(im.sha256 || "")}" placeholder="e3b0c44298fc1c149afbf4c8996fb924..." autocomplete="off" spellcheck="false" ${im.busy ? "disabled" : ""} />
          </label>
          <footer class="plg-modal-foot">
            <button type="button" class="quiet" data-action="plg-close-install" ${im.busy ? "disabled" : ""}>${wwText("Cancelar", "Cancel")}</button>
            <button type="submit" class="primary" ${im.busy ? "disabled" : ""}>${im.busy ? wwText("Enviando…", "Uploading…") : wwText("Instalar pacote", "Install package")}</button>
          </footer>
        </form>
      </div>
    </div>`);
  }

  // 2. Enable / Consent modal (§5.4 & §17.2 + pin_to_menu)
  const cm = extState.consentModal;
  if (cm && cm.open && cm.plugin) {
    const pkg = cm.detail || cm.plugin;
    const reqPerms = Array.isArray(pkg.permissions_requested) ? pkg.permissions_requested : [];
    const hasBackend = Boolean(pkg.backend && pkg.backend.configured);
    const hasEvents = Array.isArray(pkg.events) && pkg.events.length > 0;
    const needsScope = hasEvents || (hasBackend && cm.grant.some((p) => p.endsWith(":read")));
    const requestsTrusted = pkg.isolation === "trusted";
    const exts = resolvePluginExtensions(pkg, extState);
    const hasPageExt = exts.some((e) => e && e.point === "page");
    const ipsArr = String(cm.backendAckIpsText || "").split(/[\s,]+/).map((s) => s.trim()).filter(Boolean);
    const trustedText = buildTrustedConsentText(cm.backendAckHost, ipsArr, pkg.pkg_sha256);
    const visiblePipes = Array.isArray(state.pipelines) ? state.pipelines : [];

    parts.push(`<div class="modal-backdrop plg-modal-backdrop" role="presentation" data-action="plg-close-consent-backdrop">
      <div class="modal card plg-modal plg-consent-modal" id="plg-consent-dialog" role="dialog" aria-modal="true" aria-labelledby="plg-consent-title">
        <header class="plg-modal-head">
          <div>
            <p class="eyebrow">${wwText("CONSENTIMENTO · HABILITAR", "CONSENT · ENABLE")}</p>
            <h2 id="plg-consent-title">${wwText("Habilitar plugin", "Enable plugin")} <code>${esc(pkg.id)}</code></h2>
          </div>
          <button type="button" class="quiet" data-action="plg-close-consent" aria-label="${wwText("Fechar", "Close")}">×</button>
        </header>
        <form id="plg-consent-form" class="plg-modal-form" novalidate>
          ${cm.error ? `<p class="banner" role="alert">${esc(cm.error)}</p>` : ""}
          <div class="plg-consent-meta">
            <span><strong>${wwText("Versão:", "Version:")}</strong> <code class="num">v${esc(pkg.version || "0.0.0")}</code></span>
            <span><strong>SHA-256:</strong> <code class="plg-sha-short">${esc(String(pkg.pkg_sha256 || "").slice(0, 16))}…</code></span>
            ${pkg.vendor ? `<span><strong>Vendor:</strong> ${esc(pkg.vendor)}</span>` : ""}
          </div>

          <fieldset class="plg-fieldset">
            <legend>${wwText("Permissões concedidas (grant)", "Granted permissions")}</legend>
            ${reqPerms.length
              ? `<div class="plg-perm-list">${reqPerms.map((perm) => {
                const checked = cm.grant.includes(perm);
                return `<label class="plg-check"><input type="checkbox" data-plg-grant="${esc(perm)}" ${checked ? "checked" : ""} ${cm.busy ? "disabled" : ""} /><code>${esc(perm)}</code></label>`;
              }).join("")}</div>`
              : `<p class="plg-hint">${wwText("Este plugin não solicita permissões da API do Wally.", "This plugin requests no Wally API permissions.")}</p>`}
          </fieldset>

          ${hasPageExt ? `<fieldset class="plg-fieldset">
            <legend>${wwText("Navegação principal de CI/CD", "Main CI/CD navigation")}</legend>
            <label class="plg-check" for="plg-pin-to-menu">
              <input id="plg-pin-to-menu" type="checkbox" ${cm.pinToMenu ? "checked" : ""} ${cm.busy ? "disabled" : ""} />
              <span>${wwText("Fixar atalho na barra lateral principal", "Pin shortcut to main sidebar")}</span>
            </label>
            <p class="plg-hint">${wwText("Por padrão, páginas de plugin ficam acessíveis via #/plugins (botão Abrir página) sem poluir a navegação principal de CI/CD.", "By default, plugin pages remain accessible from #/plugins (Open page button) without cluttering the main CI/CD sidebar.")}</p>
          </fieldset>` : ""}

          ${hasBackend ? `<fieldset class="plg-fieldset">
            <legend>${wwText("Confirmação de destino do backend (backend_ack)", "Backend destination confirmation (backend_ack)")}</legend>
            ${pkg.backend && pkg.backend.url ? `<p class="plg-hint">${wwText("Destino declarado no manifesto:", "Manifest target URL:")} <code>${esc(pkg.backend.url)}</code></p>` : ""}
            ${pkg.backend && pkg.backend.resolve_error ? `<p class="plg-pkg-alert" role="status">${pkg.backend.resolve_error === "https_required"
              ? wwText("Destino público exige https:// no backend.url do manifesto.", "Public backend target requires https:// in manifest backend.url.")
              : wwText(`Resolução bloqueada pelo servidor (${pkg.backend.resolve_error}). Para testes locais em loopback, habilite WALLY_PLUGIN_ALLOW_LOOPBACK=1.`, `Server blocked target resolution (${pkg.backend.resolve_error}). For local loopback testing, enable WALLY_PLUGIN_ALLOW_LOOPBACK=1.`)}</p>` : ""}
            <div class="plg-ack-grid">
              <label class="plg-field" for="plg-ack-host"><span>Host</span><input id="plg-ack-host" type="text" value="${esc(cm.backendAckHost)}" ${cm.busy ? "disabled" : ""} /></label>
              <label class="plg-field" for="plg-ack-port"><span>${wwText("Porta", "Port")}</span><input id="plg-ack-port" type="number" min="1" max="65535" value="${esc(cm.backendAckPort)}" ${cm.busy ? "disabled" : ""} /></label>
              <label class="plg-field" for="plg-ack-ips"><span>${wwText("IPs resolvidos (vírgula)", "Resolved IPs (comma)")}</span><input id="plg-ack-ips" type="text" value="${esc(cm.backendAckIpsText)}" ${cm.busy ? "disabled" : ""} /></label>
            </div>
            <label class="plg-check"><input id="plg-ack-confirm" type="checkbox" ${cm.backendAckConfirmed ? "checked" : ""} ${cm.busy ? "disabled" : ""} /><span>${wwText("Confirmo que este host, porta e IPs pertencem ao backend autorizado do plugin.", "I confirm this host, port and IPs belong to the authorized plugin backend.")}</span></label>
          </fieldset>` : ""}

          ${needsScope ? `<fieldset class="plg-fieldset">
            <legend>${wwText("Escopo de pipelines (pipeline_scope)", "Pipeline scope (pipeline_scope)")}</legend>
            <div class="plg-scope-radios">
              <label class="plg-check"><input type="radio" name="plg-scope-mode" value="selected" ${cm.pipelineScopeMode !== "all" ? "checked" : ""} /><span>${wwText("Pipelines selecionadas", "Selected pipelines")}</span></label>
              <label class="plg-check"><input type="radio" name="plg-scope-mode" value="all" ${cm.pipelineScopeMode === "all" ? "checked" : ""} /><span>${wwText("Todas (all)", "All pipelines (all)")}</span></label>
            </div>
            ${cm.pipelineScopeMode === "all"
              ? `<label class="plg-check"><input id="plg-scope-all-confirm" type="checkbox" ${cm.allScopeConfirmed ? "checked" : ""} /><span>${wwText("Confirmo conceder acesso a todas as pipelines (webhooks incluirão pipeline_name e revision).", "I confirm granting access to all pipelines (webhooks will include pipeline_name and revision).")}</span></label>`
              : `<div class="plg-perm-list">${visiblePipes.length
                ? visiblePipes.map((p) => `<label class="plg-check"><input type="checkbox" data-plg-scope-pipe="${esc(p.id)}" ${cm.selectedPipelines.includes(p.id) ? "checked" : ""} /><span>${esc(p.name || p.id)}</span></label>`).join("")
                : `<p class="plg-hint">${wwText("Nenhuma pipeline visível; use o escopo 'all' se necessário.", "No visible pipelines; use 'all' scope if needed.")}</p>`}</div>`}
          </fieldset>` : ""}

          <div class="plg-privacy-box">
            <p>${wwText(
              "Aviso de privacidade: ao habilitar, este plugin receberá nome e identificador do usuário (identity.get, claim sub) e, se runs:logs:read ou runs:artifacts:read forem concedidas, acesso somente leitura aos logs redigidos ou artefatos de steps.",
              "Privacy notice: when enabled, this plugin will receive the user's name and identifier (identity.get, sub claim) and, if runs:logs:read or runs:artifacts:read are granted, read-only access to redacted logs or step artifacts."
            )}</p>
            <label class="plg-check"><input id="plg-privacy-confirm" type="checkbox" ${cm.privacyConfirmed ? "checked" : ""} ${cm.busy ? "disabled" : ""} /><span>${wwText("Li e concordo com o compartilhamento de dados acima.", "I have read and agree to the data sharing notice above.")}</span></label>
          </div>

          ${requestsTrusted ? `<fieldset class="plg-fieldset plg-trusted-box">
            <legend>${wwText("Isolamento: modo confiável (trusted)", "Isolation: trusted mode")}</legend>
            <label class="plg-check"><input id="plg-grant-trusted" type="checkbox" ${cm.grantTrusted ? "checked" : ""} ${cm.busy ? "disabled" : ""} /><span>${wwText("Conceder modo trusted (requer WALLY_PLUGIN_ALLOW_TRUSTED=1 no servidor)", "Grant trusted mode (requires WALLY_PLUGIN_ALLOW_TRUSTED=1 on server)")}</span></label>
            ${cm.grantTrusted ? `<div class="plg-trusted-warning" role="alert">
              <p>${esc(trustedText)}</p>
              <label class="plg-check"><input id="plg-trusted-confirm" type="checkbox" ${cm.trustedConfirmed ? "checked" : ""} ${cm.busy ? "disabled" : ""} /><span>${wwText("Compreendo que este plugin terá acesso total à minha sessão e API do Wally.", "I understand this plugin will have full access to my session and the Wally API.")}</span></label>
              <label class="plg-field" for="plg-confirm-id">
                <span>${wwText(`Digite o id "${pkg.id}" para confirmar:`, `Type the id "${pkg.id}" to confirm:`)}</span>
                <input id="plg-confirm-id" type="text" value="${esc(cm.confirmId || "")}" placeholder="${esc(pkg.id)}" autocomplete="off" spellcheck="false" ${cm.busy ? "disabled" : ""} />
              </label>
            </div>` : ""}
          </fieldset>` : ""}

          <footer class="plg-modal-foot">
            <button type="button" class="quiet" data-action="plg-close-consent" ${cm.busy ? "disabled" : ""}>${wwText("Cancelar", "Cancel")}</button>
            <button type="submit" class="primary" ${cm.busy || cm.loading ? "disabled" : ""}>${cm.busy ? wwText("Habilitando…", "Enabling…") : wwText("Confirmar e habilitar", "Confirm and enable")}</button>
          </footer>
        </form>
      </div>
    </div>`);
  }

  // 3. One-time credentials reveal modal
  const cred = extState.credentialsModal;
  if (cred && cred.open) {
    parts.push(`<div class="modal-backdrop plg-modal-backdrop" role="presentation" data-action="plg-close-creds-backdrop">
      <div class="modal card plg-modal" id="plg-creds-dialog" role="dialog" aria-modal="true" aria-labelledby="plg-creds-title">
        <header class="plg-modal-head">
          <div>
            <p class="eyebrow">${wwText("CREDENCIAL DE USO ÚNICO", "ONE-TIME CREDENTIAL")}</p>
            <h2 id="plg-creds-title">${wwText("Credenciais do plugin", "Plugin credentials")} <code>${esc(cred.pluginId)}</code></h2>
          </div>
          <button type="button" class="quiet" data-action="plg-close-creds" aria-label="${wwText("Fechar", "Close")}">×</button>
        </header>
        <div class="plg-modal-form">
          <p class="banner" role="status">${wwText("Copie agora. Estes segredos são exibidos uma única vez e não podem ser recuperados depois.", "Copy now. These secrets are shown once and cannot be retrieved later.")}</p>
          ${cred.apiKey ? `<div class="plg-cred-row"><span>API Key</span><code>${esc(cred.apiKey)}</code><button type="button" class="secondary" data-action="plg-copy-cred" data-cred-kind="api_key">${cred.copiedKey === "api_key" ? wwText("Copiado", "Copied") : wwText("Copiar", "Copy")}</button></div>` : ""}
          ${cred.webhookSecret ? `<div class="plg-cred-row"><span>Webhook Secret</span><code>${esc(cred.webhookSecret)}</code><button type="button" class="secondary" data-action="plg-copy-cred" data-cred-kind="webhook_secret">${cred.copiedKey === "webhook_secret" ? wwText("Copiado", "Copied") : wwText("Copiar", "Copy")}</button></div>` : ""}
          <footer class="plg-modal-foot">
            <button type="button" class="primary" data-action="plg-close-creds">${wwText("Entendi, fechar", "Got it, close")}</button>
          </footer>
        </div>
      </div>
    </div>`);
  }

  return parts.join("");
}

function pluginExtensionPointsChipsHtml(extensions, pinnedToMenu) {
  const list = Array.isArray(extensions) ? extensions : [];
  const seenPoints = [];
  list.forEach((ext) => {
    if (ext && typeof ext.point === "string" && !seenPoints.includes(ext.point)) {
      seenPoints.push(ext.point);
    }
  });
  const chips = seenPoints.map((pt) => `<code class="plg-point-chip">${esc(pt)}</code>`);
  if (pinnedToMenu) {
    chips.push(`<span class="micro-tag micro-elixir">Sidebar</span>`);
  }
  return chips.join(" ");
}

function pluginMetricsStripHtml() {
  const extState = ensurePlatformExtensionsState();
  const pkgs = effectiveInstalledPackages(extState);
  const catalog = Array.isArray(extState.bundledCatalog) ? extState.bundledCatalog : [];
  const enabledCount = pkgs.filter((p) => p && p.state === "enabled").length;
  const backendsConfigured = pkgs.filter((p) => p && p.backend && p.backend.configured);
  const backendsTotal = backendsConfigured.length;
  const backendsHealthy = backendsConfigured.filter((p) => p.backend.health !== "down" && p.backend.health !== "degraded").length;
  const backendsDisplay = backendsTotal === 0 ? "0" : `${backendsHealthy} / ${backendsTotal}`;
  const backendsSub = backendsTotal === 0
    ? wwText("Camada 1 · Zero-daemon", "Layer 1 · Zero-daemon")
    : wwText("saudáveis / configurados", "healthy / configured");

  return `<section class="metrics plg-metrics" aria-label="${wwText("Resumo de extensões de CI/CD", "CI/CD extensions summary")}">
    <div class="metric"><span>${wwText("Pacotes instalados", "Installed packages")}</span><b class="num">${pkgs.length}</b><small>${wwText("SDK v1 (.tgz)", "SDK v1 (.tgz)")}</small></div>
    <div class="metric"><span>${wwText("Habilitados", "Enabled")}</span><b class="num">${enabledCount}</b><small>${enabledCount === 0 ? wwText("Desabilitados por padrão", "Disabled by default") : wwText("Ativos no registry", "Active in registry")}</small></div>
    <div class="metric"><span>${wwText("Catálogo nativo", "Bundled catalog")}</span><b class="num">${catalog.length}</b><small>${wwText("Prontos para CI/CD", "CI/CD ready")}</small></div>
    <div class="metric"><span>${wwText("Backends externos", "External backends")}</span><b class="num">${esc(backendsDisplay)}</b><small>${esc(backendsSub)}</small></div>
  </section>`;
}

function pluginBundledCatalogSectionHtml(uninstalledCatalog, busyId) {
  if (!Array.isArray(uninstalledCatalog) || uninstalledCatalog.length === 0) return "";

  const cardsHtml = uninstalledCatalog.map((item) => {
    const title = pickPluginI18n(item.title, item.id);
    const desc = pickPluginI18n(item.description, "");
    const permsReq = Array.isArray(item.permissions_requested)
      ? item.permissions_requested
      : (Array.isArray(item.permissions) ? item.permissions : []);
    const exts = Array.isArray(item.extensions)
      ? item.extensions
      : (item.manifest && Array.isArray(item.manifest.extensions) ? item.manifest.extensions : []);
    const hasBackend = Boolean(item.backend && (item.backend.configured || item.backend.url));
    const busy = busyId === item.id;

    return `<article class="plg-pkg-card plg-catalog-card">
      <div class="plg-pkg-top">
        <div class="plg-pkg-ident">
          <h3>${esc(title)}</h3>
          <code>${esc(item.id)}</code>
          <span class="micro-tag num">v${esc(item.version || "1.0.0")}</span>
          <span class="scope-badge is-pipe">${wwText("Nativo", "Bundled")}</span>
          ${!hasBackend ? `<span class="micro-tag micro-teal">${wwText("Camada 1 · Sem daemon", "Layer 1 · Zero-daemon")}</span>` : ""}
        </div>
        <div class="plg-pkg-actions">
          <button type="button" class="secondary" data-action="plg-install-catalog" data-id="${esc(item.id)}" data-focus-id="plg-cat-install-${esc(item.id)}" ${busy ? "disabled" : ""}>${busy ? wwText("Instalando…", "Installing…") : wwText("Instalar (desabilitado)", "Install (disabled)")}</button>
        </div>
      </div>
      ${desc ? `<p class="plg-pkg-desc">${esc(desc)}</p>` : ""}
      <div class="plg-pkg-meta">
        <span>${wwText("Acoplamentos:", "Extension points:")} ${pluginExtensionPointsChipsHtml(exts, false) || `<em class="ext-muted">—</em>`}</span>
        <span>${wwText("Permissões:", "Permissions:")} ${permsReq.map((p) => `<code>${esc(p)}</code>`).join(" ") || `<em class="ext-muted">${wwText("nenhuma", "none")}</em>`}</span>
      </div>
    </article>`;
  }).join("");

  return `<section class="card plg-panel plg-catalog-panel" aria-labelledby="plg-bundled-catalog-heading">
    <h2 id="plg-bundled-catalog-heading">
      <span>${wwText("Catálogo Nativo CI/CD (Desabilitado por padrão)", "Bundled CI/CD Catalog (Disabled by default)")} <em>${uninstalledCatalog.length}</em></span>
    </h2>
    <div class="plg-panel-body">
      <p class="plg-hint">${wwText("Extensões oficiais empacotadas (.tgz) com SHA-256 verificado para inspeção de artefatos, métricas DORA e estimativa FinOps de runners. A instalação mantém o plugin desabilitado até consentimento explícito.", "Official packaged (.tgz) extensions with verified SHA-256 for artifact inspection, DORA metrics and runner FinOps estimation. Installing keeps the plugin disabled until explicit consent.")}</p>
      <div class="plg-pkg-list">${cardsHtml}</div>
    </div>
  </section>`;
}

function pluginInstalledTabPanelHtml() {
  const extState = ensurePlatformExtensionsState();
  const pkgs = effectiveInstalledPackages(extState);
  const catalog = Array.isArray(extState.bundledCatalog) ? extState.bundledCatalog : [];

  if (extState.sdkPackagesLoading && !extState.sdkPackagesLoaded) {
    return `<section class="card plg-panel"><p class="empty">${wwText("Carregando extensões de CI/CD…", "Loading CI/CD extensions…")}</p></section>`;
  }

  const catalogIds = new Set(catalog.map((c) => c && c.id).filter(Boolean));
  const installedIds = new Set(pkgs.map((p) => p && p.id).filter(Boolean));
  const uninstalledCatalog = catalog.filter((item) => item && item.id && !installedIds.has(item.id));

  const rowsHtml = pkgs.map((pkg) => {
    const title = pickPluginI18n(pkg.title, pkg.id);
    const desc = pickPluginI18n(pkg.description, "");
    const rawState = String(pkg.state || "disabled").toLowerCase();
    const isEnabled = rawState === "enabled";
    const isInvalid = rawState === "invalid";
    const stateLabel = isEnabled ? "enabled" : (isInvalid ? "invalid" : "disabled");
    const stateTone = isEnabled ? "ok" : (isInvalid ? "bad" : "neutral");
    const iso = String(pkg.isolation || "sandboxed").toLowerCase();
    const hasBackend = Boolean(pkg.backend && pkg.backend.configured);
    const health = (hasBackend && pkg.backend && pkg.backend.health) ? pkg.backend.health : "none";
    const isBundled = Boolean(pkg.bundled === true || catalogIds.has(pkg.id));
    const exts = resolvePluginExtensions(pkg, extState);
    const pinnedToMenu = resolvePluginPinToMenu(pkg);
    const pageExt = exts.find((e) => e && e.point === "page") || null;
    const openPageHref = (isEnabled && pageExt)
      ? `#/x/${encodeURIComponent(pkg.id)}${pageExt.path || "/"}`
      : "";
    const permsGranted = Array.isArray(pkg.permissions_granted) ? pkg.permissions_granted : [];
    const permsReq = Array.isArray(pkg.permissions_requested) ? pkg.permissions_requested : [];
    const busy = extState.sdkBusyId === pkg.id;
    const reconsentReasons = Array.isArray(pkg.reconsent_reasons) ? pkg.reconsent_reasons : [];

    return `<article class="plg-pkg-card">
      <div class="plg-pkg-top">
        <div class="plg-pkg-ident">
          <h3>${esc(title)}</h3>
          <code>${esc(pkg.id)}</code>
          <span class="micro-tag num">v${esc(pkg.version || "0.0.0")}</span>
          ${isBundled ? `<span class="scope-badge is-pipe">${wwText("Nativo", "Bundled")}</span>` : ""}
          <span class="ext-tone-pill is-tone-${stateTone}"><span class="ext-tone-dot" aria-hidden="true"></span><span>${esc(stateLabel)}</span></span>
          <span class="micro-tag ${iso === "trusted" ? "micro-warn" : "micro-elixir"}">${esc(iso)}</span>
          ${!hasBackend
            ? `<span class="micro-tag micro-teal">${wwText("Camada 1 · Sem daemon", "Layer 1 · Zero-daemon")}</span>`
            : (health !== "none"
              ? `<span class="ext-tone-pill is-tone-${health === "healthy" ? "ok" : (health === "degraded" ? "warn" : "bad")}">${esc(health)}</span>`
              : "")}
        </div>
        <div class="plg-pkg-actions">
          ${openPageHref ? `<a class="secondary button" href="${esc(openPageHref)}" data-focus-id="plg-open-page-${esc(pkg.id)}">${extOpenPageIconSvg(13)}<span>${wwText("Abrir página", "Open page")}</span></a>` : ""}
          ${isEnabled
            ? `<button type="button" class="secondary" data-action="plg-disable" data-id="${esc(pkg.id)}" ${busy ? "disabled" : ""}>${wwText("Desabilitar", "Disable")}</button>
               <button type="button" class="quiet" data-action="plg-open-consent" data-id="${esc(pkg.id)}" ${busy ? "disabled" : ""}>${wwText("Permissões", "Permissions")}</button>`
            : (!isInvalid
              ? `<button type="button" class="primary" data-action="plg-open-consent" data-id="${esc(pkg.id)}" ${busy ? "disabled" : ""}>${wwText("Habilitar", "Enable")}</button>`
              : "")}
          ${hasBackend && isEnabled
            ? `<button type="button" class="quiet" data-action="plg-rotate-key" data-id="${esc(pkg.id)}" data-kind="api_key" ${busy ? "disabled" : ""}>${wwText("Rotacionar chave", "Rotate key")}</button>`
            : ""}
          ${hasBackend && (isEnabled || pkg.needs_credentials_rotate)
            ? `<button type="button" class="quiet" data-action="plg-rotate-key" data-id="${esc(pkg.id)}" data-kind="webhook_secret" ${busy ? "disabled" : ""}>${wwText("Rotacionar webhook", "Rotate webhook")}</button>`
            : ""}
          <button type="button" class="quiet danger-quiet" data-action="plg-uninstall" data-id="${esc(pkg.id)}" ${busy ? "disabled" : ""}>${wwText("Desinstalar", "Uninstall")}</button>
        </div>
      </div>
      ${desc ? `<p class="plg-pkg-desc">${esc(desc)}</p>` : ""}
      ${pkg.needs_reconsent ? `<p class="plg-pkg-alert" role="status">${wwText("Requer novo consentimento após upgrade:", "Requires re-consent after upgrade:")} <code>${esc(reconsentReasons.join(", ") || "upgrade")}</code></p>` : ""}
      ${pkg.needs_credentials_rotate ? `<p class="plg-pkg-alert" role="status">${wwText("Rotacione webhook_secret antes de reabilitar (restauração de backup).", "Rotate webhook_secret before re-enabling (backup restore).")}</p>` : ""}
      <div class="plg-pkg-meta">
        ${exts.length || pinnedToMenu ? `<span>${wwText("Acoplamentos:", "Extension points:")} ${pluginExtensionPointsChipsHtml(exts, pinnedToMenu)}</span>` : ""}
        <span>${wwText("Permissões:", "Permissions:")} ${(permsGranted.length ? permsGranted : permsReq).map((p) => `<code>${esc(p)}</code>`).join(" ") || `<em class="ext-muted">${wwText("nenhuma", "none")}</em>`}</span>
      </div>
    </article>`;
  }).join("");

  const installedSectionHtml = `<section class="card plg-panel" aria-labelledby="plg-installed-heading">
    <h2 id="plg-installed-heading">
      <span>${wwText("Pacotes instalados (SDK v1)", "Installed packages (SDK v1)")} <em>${pkgs.length}</em></span>
      <a class="quiet doc-help-link" href="#/docs/sdk-plugins-acoplamento-codigo">${wwText("Passo a passo do SDK →", "SDK step-by-step guide →")}</a>
    </h2>
    <div class="plg-panel-body">
      ${extState.sdkPackagesError ? `<p class="banner" role="alert">${esc(extState.sdkPackagesError)}</p>` : ""}
      ${extState.sdkNotice ? `<p class="ext-station-notice" role="status">${esc(extState.sdkNotice)}</p>` : ""}
      ${rowsHtml ? `<div class="plg-pkg-list">${rowsHtml}</div>` : `<div class="empty">
        <p>${wwText("Nenhum pacote de extensão habilitado ou instalado nesta instância — o motor CI/CD nasce 100% enxuto por padrão.", "No extension package enabled or installed on this instance — the CI/CD engine starts 100% lean by default.")}</p>
        <div class="page-head-actions">
          <button type="button" class="primary" data-action="plg-open-install">${extPlusIconSvg(14)}<span>${wwText("+ Instalar pacote .tgz", "+ Install .tgz package")}</span></button>
          <a class="quiet doc-help-link" href="#/docs/sdk-plugins-acoplamento-codigo">${wwText("Ler guia do Plugin SDK v1 →", "Read Plugin SDK v1 guide →")}</a>
        </div>
      </div>`}
    </div>
  </section>`;

  return `<div id="plg-panel-installed" role="tabpanel" aria-labelledby="plg-tab-installed" class="plg-tab-stack">
    ${installedSectionHtml}
    ${pluginBundledCatalogSectionHtml(uninstalledCatalog, extState.sdkBusyId)}
  </div>`;
}

function pluginDevelopTabPanelHtml() {
  const extState = ensurePlatformExtensionsState();
  const origin = (typeof location !== "undefined" && location.origin && location.origin !== "null") ? location.origin : "http://127.0.0.1:8390";
  const jwksUrl = `${origin}/api/v1/x/.well-known/jwks.json`;
  const pkgsWithBackend = (extState.sdkPackages || []).filter((p) => p && p.backend && p.backend.configured);
  const deliveries = Array.isArray(extState.sdkDeliveries) ? extState.sdkDeliveries : [];

  const manifestSample = `{
  "id": "artifact-inspector",
  "version": "1.0.0",
  "sdk": "1",
  "title": {
    "pt-BR": "Inspetor de Artefatos & Relatórios",
    "en": "Artifact & Report Inspector"
  },
  "permissions": ["runs:read", "runs:artifacts:read"],
  "frontend": {
    "entry": "frontend/index.js",
    "sha256": "<64-hex>",
    "isolation": "sandboxed",
    "styles": ["frontend/styles.css"],
    "assets": [{ "path": "frontend/styles.css", "sha256": "<64-hex>" }]
  },
  "extensions": [
    {
      "point": "run.panel",
      "id": "job-artifacts-inspector",
      "title": { "pt-BR": "Inspetor de Artefatos", "en": "Artifact Inspector" },
      "icon": "shield"
    }
  ]
}`;

  const cliSample = `sha256sum artifact-inspector-1.0.0.tgz
./bin/wally plugin-packages install artifact-inspector-1.0.0.tgz --sha256 <hex>
./bin/wally plugin-packages enable artifact-inspector --grant runs:read,runs:artifacts:read`;

  return `<section class="card plg-panel" id="plg-panel-develop" role="tabpanel" aria-labelledby="plg-tab-develop">
    <h2>
      <span>${wwText("Desenvolver extensões de CI/CD (Plugin SDK v1)", "Develop CI/CD extensions (Plugin SDK v1)")}</span>
      <a class="quiet doc-help-link" href="#/docs/sdk-plugins-acoplamento-codigo">${wwText("Documentação completa →", "Full documentation →")}</a>
    </h2>
    <div class="plg-panel-body">
      <div class="plg-dev-grid">
        <div class="plg-dev-block">
          <h3>${wwText("1. Manifesto Camada 1 (Zero-Daemon) — wally-plugin.json", "1. Layer 1 (Zero-Daemon) Manifest — wally-plugin.json")}</h3>
          <pre class="plg-code"><code>${esc(manifestSample)}</code></pre>
        </div>
        <div class="plg-dev-block">
          <h3>${wwText("2. Empacotar e habilitar via CLI", "2. Package and enable via CLI")}</h3>
          <pre class="plg-code"><code>${esc(cliSample)}</code></pre>
          <p class="plg-hint">${wwText("Pontos de acoplamento suportados:", "Supported extension points:")} <code>run.panel</code> <code>pipeline.tab</code> <code>home.card</code> <code>page</code></p>
          <p class="plg-hint">${wwText("JWKS do STS interno para backends Camada 2 (Ed25519):", "Internal STS JWKS for Layer 2 backends (Ed25519):")} <code>${esc(jwksUrl)}</code></p>
        </div>
      </div>

      ${pkgsWithBackend.length ? `<div class="plg-deliveries-box">
        <div class="plg-deliveries-head">
          <h3>${wwText("Últimas entregas de webhook (Camada 2)", "Recent webhook deliveries (Layer 2)")}</h3>
          <div class="plg-deliveries-controls">
            <select id="plg-deliveries-select" aria-label="${wwText("Selecionar plugin", "Select plugin")}">
              ${pkgsWithBackend.map((p) => `<option value="${esc(p.id)}" ${p.id === extState.sdkDeliveriesPluginId ? "selected" : ""}>${esc(p.id)}</option>`).join("")}
            </select>
            <button type="button" class="secondary" data-action="plg-load-deliveries" ${extState.sdkDeliveriesLoading ? "disabled" : ""}>${wwText("Carregar", "Load")}</button>
          </div>
        </div>
        ${extState.sdkDeliveriesError ? `<p class="banner" role="alert">${esc(extState.sdkDeliveriesError)}</p>` : ""}
        ${deliveries.length ? `<div class="table-wrap"><table class="ext-data-table"><thead><tr><th>ID</th><th>${wwText("Evento", "Event")}</th><th>Status</th><th class="is-num">${wwText("Tentativas", "Attempts")}</th><th>${wwText("Último erro", "Last error")}</th></tr></thead><tbody>${deliveries.map((d) => `<tr><td><code>${esc(d.id || "—")}</code></td><td><code>${esc(d.type || "—")}</code></td><td>${esc(d.status || "—")}</td><td class="is-num num">${esc(String(d.attempts ?? 0))}</td><td>${esc(String(d.last_error || "—").slice(0, 200))}</td></tr>`).join("")}</tbody></table></div>` : `<p class="empty">${wwText("Clique em Carregar para inspecionar as últimas 50 entregas.", "Click Load to inspect the last 50 deliveries.")}</p>`}
      </div>` : ""}
    </div>
  </section>`;
}

function platformExtensionsView() {
  const extState = ensurePlatformExtensionsState();
  const activeTab = extState.activeTab === "develop" ? "develop" : "installed";
  const helpIcon = typeof docHelpIconSvg === "function" ? docHelpIconSvg() : "";

  const actionsHtml = `<div class="page-head-actions">
    <a class="quiet doc-help-link" href="#/docs/sdk-plugins-acoplamento-codigo" data-focus-id="ext-doc-guide">${helpIcon}<span>${wwText("Guia de Plugins", "Plugins guide")}</span></a>
    <button type="button" class="secondary" data-action="ext-refresh-all" data-focus-id="ext-refresh-all" ${extState.sdkPackagesLoading ? "disabled" : ""}>${extRefreshIconSvg(14)}<span>${wwText("Atualizar dados", "Refresh data")}</span></button>
    <button type="button" class="primary" data-action="plg-open-install" data-focus-id="plg-open-install">${extPlusIconSvg(14)}<span>${wwText("+ Instalar pacote .tgz", "+ Install .tgz package")}</span></button>
  </div>`;

  const tabsHtml = `<div class="chips plg-tabs" role="tablist" aria-label="${wwText("Seções de Extensões de CI/CD", "CI/CD Extension sections")}">
    <button type="button" class="chip" id="plg-tab-installed" role="tab" aria-selected="${activeTab === "installed" ? "true" : "false"}" aria-controls="plg-panel-installed" data-action="plg-switch-tab" data-tab="installed" data-focus-id="plg-tab-installed">${wwText("Catálogo & Instalados", "Catalog & Installed")}<span class="chip-count num">${effectiveInstalledPackages(extState).length}</span></button>
    <button type="button" class="chip" id="plg-tab-develop" role="tab" aria-selected="${activeTab === "develop" ? "true" : "false"}" aria-controls="plg-panel-develop" data-action="plg-switch-tab" data-tab="develop" data-focus-id="plg-tab-develop">${wwText("Desenvolver (SDK)", "Develop (SDK)")}</button>
  </div>`;

  const activePanelHtml = activeTab === "develop"
    ? pluginDevelopTabPanelHtml()
    : pluginInstalledTabPanelHtml();

  const bodyHtml = `<div id="plugins-station" class="plg-station">
    ${pluginMetricsStripHtml()}
    ${tabsHtml}
    ${activePanelHtml}
  </div>`;

  return shell(
    wwText("Plugins", "Plugins"),
    wwText("Extensões opcionais e isoladas para execuções, pipelines e telemetria — 100% desabilitadas por padrão.", "Optional isolated extensions for runs, pipelines and telemetry — 100% disabled by default."),
    bodyHtml,
    actionsHtml,
    { eyebrow: wwText("EXTENSÕES DE CI/CD · PLUGIN SDK v1", "CI/CD EXTENSIONS · PLUGIN SDK v1"), eyebrowTone: "elixir" }
  );
}

/* --- Event Handlers Delegated from app.js --- */

function handlePlatformExtensionsAction(action, button, event) {
  const extState = ensurePlatformExtensionsState();
  if (action === "plg-switch-tab") {
    const nextTab = button.dataset.tab || "installed";
    if (["installed", "develop"].includes(nextTab)) {
      extState.userPickedTab = true;
      extState.activeTab = nextTab;
      state.focusId = `plg-tab-${nextTab}`;
      lastHtml = "";
      render();
    }
    return true;
  }
  if (action === "plg-open-install") {
    extState.installModal.open = true;
    extState.installModal.error = "";
    state.focusId = "plg-install-file";
    lastHtml = "";
    render();
    return true;
  }
  if (action === "plg-close-install" || (action === "plg-close-install-backdrop" && event && event.target === button)) {
    if (!extState.installModal.busy) {
      extState.installModal.open = false;
      state.focusId = "plg-open-install";
      lastHtml = "";
      render();
    }
    return true;
  }
  if (action === "plg-install-catalog") {
    installBundledCatalogPlugin(button.dataset.id || "");
    return true;
  }
  if (action === "plg-open-consent") {
    openPluginConsentModal(button.dataset.id || "");
    return true;
  }
  if (action === "plg-close-consent" || (action === "plg-close-consent-backdrop" && event && event.target === button)) {
    if (!extState.consentModal.busy) {
      extState.consentModal.open = false;
      lastHtml = "";
      render();
    }
    return true;
  }
  if (action === "plg-close-creds" || (action === "plg-close-creds-backdrop" && event && event.target === button)) {
    extState.credentialsModal.open = false;
    extState.credentialsModal.apiKey = "";
    extState.credentialsModal.webhookSecret = "";
    lastHtml = "";
    render();
    return true;
  }
  if (action === "plg-copy-cred") {
    const kind = button.dataset.credKind || "";
    const val = kind === "api_key" ? extState.credentialsModal.apiKey : extState.credentialsModal.webhookSecret;
    if (val && typeof navigator !== "undefined" && navigator.clipboard && typeof navigator.clipboard.writeText === "function") {
      navigator.clipboard.writeText(val).catch(() => {});
    }
    extState.credentialsModal.copiedKey = kind;
    render();
    return true;
  }
  if (action === "plg-disable") {
    disablePluginSdkPackage(button.dataset.id || "");
    return true;
  }
  if (action === "plg-uninstall") {
    uninstallPluginSdkPackage(button.dataset.id || "");
    return true;
  }
  if (action === "plg-rotate-key") {
    rotatePluginSdkCredential(button.dataset.id || "", button.dataset.kind || "api_key");
    return true;
  }
  if (action === "plg-load-deliveries") {
    loadPluginSdkDeliveries(extState.sdkDeliveriesPluginId);
    return true;
  }
  if (action === "ext-refresh-all") {
    extState.sdkNotice = "";
    refreshPlatformExtensionsStation(true);
    return true;
  }
  return false;
}

function handlePlatformExtensionsInput(target) {
  if (!target) return false;
  const extState = ensurePlatformExtensionsState();
  if (target.id === "plg-install-sha") {
    extState.installModal.sha256 = target.value;
    return true;
  }
  if (target.id === "plg-ack-host") {
    extState.consentModal.backendAckHost = target.value;
    return true;
  }
  if (target.id === "plg-ack-port") {
    extState.consentModal.backendAckPort = target.value;
    return true;
  }
  if (target.id === "plg-ack-ips") {
    extState.consentModal.backendAckIpsText = target.value;
    return true;
  }
  if (target.id === "plg-confirm-id") {
    extState.consentModal.confirmId = target.value;
    return true;
  }
  return false;
}

function handlePlatformExtensionsChange(target) {
  if (!target || !target.matches) return false;
  const extState = ensurePlatformExtensionsState();
  if (target.id === "plg-install-file") {
    const file = target.files && target.files[0] ? target.files[0] : null;
    extState.installModal.file = file;
    extState.installModal.fileName = file ? file.name : "";
    render();
    return true;
  }
  if (target.id === "plg-deliveries-select") {
    extState.sdkDeliveriesPluginId = target.value;
    return true;
  }
  if (target.matches("[data-plg-grant]")) {
    const perm = target.dataset.plgGrant;
    const set = new Set(extState.consentModal.grant);
    if (target.checked) set.add(perm);
    else set.delete(perm);
    extState.consentModal.grant = Array.from(set);
    render();
    return true;
  }
  if (target.id === "plg-pin-to-menu") {
    extState.consentModal.pinToMenu = Boolean(target.checked);
    return true;
  }
  if (target.matches("[data-plg-scope-pipe]")) {
    const pid = target.dataset.plgScopePipe;
    const set = new Set(extState.consentModal.selectedPipelines);
    if (target.checked) set.add(pid);
    else set.delete(pid);
    extState.consentModal.selectedPipelines = Array.from(set);
    return true;
  }
  if (target.name === "plg-scope-mode") {
    extState.consentModal.pipelineScopeMode = target.value === "all" ? "all" : "selected";
    render();
    return true;
  }
  if (target.id === "plg-scope-all-confirm") {
    extState.consentModal.allScopeConfirmed = Boolean(target.checked);
    return true;
  }
  if (target.id === "plg-ack-confirm") {
    extState.consentModal.backendAckConfirmed = Boolean(target.checked);
    return true;
  }
  if (target.id === "plg-privacy-confirm") {
    extState.consentModal.privacyConfirmed = Boolean(target.checked);
    return true;
  }
  if (target.id === "plg-grant-trusted") {
    extState.consentModal.grantTrusted = Boolean(target.checked);
    extState.consentModal.trustedConfirmed = false;
    extState.consentModal.confirmId = "";
    render();
    return true;
  }
  if (target.id === "plg-trusted-confirm") {
    extState.consentModal.trustedConfirmed = Boolean(target.checked);
    return true;
  }
  return false;
}

function handlePlatformExtensionsSubmit(event) {
  const form = event && event.target;
  if (!form) return false;
  if (form.id === "plg-install-form") {
    submitPluginInstallPackage(event);
    return true;
  }
  if (form.id === "plg-consent-form") {
    submitPluginEnableConsent(event);
    return true;
  }
  return false;
}

function handlePlatformExtensionsKeydown(event) {
  const extState = ensurePlatformExtensionsState();
  if (event.key === "Escape") {
    if (extState.consentModal && extState.consentModal.open && !extState.consentModal.busy) {
      event.preventDefault();
      extState.consentModal.open = false;
      lastHtml = "";
      render();
      return true;
    }
    if (extState.installModal && extState.installModal.open && !extState.installModal.busy) {
      event.preventDefault();
      extState.installModal.open = false;
      lastHtml = "";
      render();
      return true;
    }
    if (extState.credentialsModal && extState.credentialsModal.open) {
      event.preventDefault();
      extState.credentialsModal.open = false;
      extState.credentialsModal.apiKey = "";
      extState.credentialsModal.webhookSecret = "";
      lastHtml = "";
      render();
      return true;
    }
  }

  // Keyboard navigation for the 2 station tabs (ArrowLeft / ArrowRight)
  if ((event.key === "ArrowLeft" || event.key === "ArrowRight") && event.target && event.target.dataset && event.target.dataset.action === "plg-switch-tab") {
    const order = ["installed", "develop"];
    const idx = order.indexOf(event.target.dataset.tab || "installed");
    if (idx >= 0) {
      event.preventDefault();
      const next = order[(idx + (event.key === "ArrowRight" ? 1 : -1) + order.length) % order.length];
      extState.userPickedTab = true;
      extState.activeTab = next;
      state.focusId = `plg-tab-${next}`;
      lastHtml = "";
      render();
      return true;
    }
  }

  return false;
}
