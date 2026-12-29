/* ==========================================================================
   Hub Modal "Modelos & Actions" (?v=craft49)
   Aba 1: Modelos de Pipeline (.wally.json — EKS, AKS, SecOps & CVEs, Node.js, Rust, Go)
   Aba 2: Step Actions do DAG (uses: nome@versao blindados por WALLY_INPUT_*).
   Zero atributos inline de estilo, zero emojis, bilingue PT-BR/EN, WCAG 2.1 AA.
   ========================================================================== */

function marketplaceGridIconSvg(size = 14) {
  return `<svg viewBox="0 0 16 16" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">
    <rect x="2" y="2" width="5" height="5" rx="1.2" />
    <rect x="9" y="2" width="5" height="5" rx="1.2" />
    <rect x="2" y="9" width="5" height="5" rx="1.2" />
    <path d="M11.5 9v5M9 11.5h5" />
  </svg>`;
}

function pluginShieldIconSvg(size = 14) {
  return `<svg viewBox="0 0 16 16" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">
    <path d="M8 1.8 13.2 3.8v4.1c0 3.2-2.2 5.4-5.2 6.4-3-1-5.2-3.2-5.2-6.4V3.8L8 1.8Z" />
    <path d="m5.8 8.1 1.5 1.5 3-3.1" />
  </svg>`;
}

function mcpTerminalIconSvg(size = 14) {
  return `<svg viewBox="0 0 16 16" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">
    <rect x="1.8" y="2.5" width="12.4" height="11" rx="1.8" />
    <path d="m4.6 6.2 2.2 1.8-2.2 1.8M8.4 10h3" />
  </svg>`;
}

function copyMiniIconSvg(size = 13) {
  return `<svg viewBox="0 0 16 16" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">
    <rect x="5.2" y="5.2" width="8.3" height="8.3" rx="1.4" />
    <path d="M10.8 5.2V3.6a1.1 1.1 0 0 0-1.1-1.1H3.6a1.1 1.1 0 0 0-1.1 1.1v6.1a1.1 1.1 0 0 0 1.1 1.1h1.6" />
  </svg>`;
}

function secretKeyMiniSvg(size = 12) {
  return `<svg viewBox="0 0 16 16" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">
    <rect x="3.2" y="7.2" width="9.6" height="6.6" rx="1.4" />
    <path d="M5.4 7.2V5.1a2.6 2.6 0 0 1 5.2 0v2.1" />
  </svg>`;
}

function ensureMarketplaceHubState() {
  if (!state.marketplaceHub || typeof state.marketplaceHub !== "object") {
    state.marketplaceHub = {
      open: false,
      tab: "marketplace",
      categoryFilter: "all",
      search: "",
      pluginSearch: "",
      loadingMarketplace: false,
      loadedMarketplace: false,
      marketplaceError: "",
      marketplaceItems: [],
      marketplaceCategories: [],
      blueprintDetailsBySlug: {},
      blueprintBusySlug: "",
      instantiateSlug: "",
      instantiateName: "",
      instantiateBusy: false,
      loadingPlugins: false,
      loadedPlugins: false,
      pluginsError: "",
      pluginsItems: [],
      copiedKey: "",
      notice: "",
      error: "",
      targetStepIndex: null,
      returnFocusId: ""
    };
  }
  return state.marketplaceHub;
}

function mcpOriginBaseUrl() {
  if (typeof location !== "undefined" && location.origin && location.origin !== "null" && /^https?:\/\//i.test(location.origin)) {
    return location.origin.replace(/\/+$/, "");
  }
  return "http://127.0.0.1:4000";
}

function mcpHttpEndpointUrl() {
  return `${mcpOriginBaseUrl()}/api/v1/mcp`;
}

function pluginRefOf(plugin) {
  if (!plugin || typeof plugin !== "object") return "";
  if (typeof plugin.ref === "string" && plugin.ref.trim()) return plugin.ref.trim();
  const name = String(plugin.name || "").trim();
  if (!name) return "";
  const ver = plugin.latest_version
    || (Array.isArray(plugin.versions) && plugin.versions.length ? plugin.versions[plugin.versions.length - 1] : 1);
  return `${name}@${ver}`;
}

function findCatalogPluginByRef(rawUses) {
  const clean = String(rawUses || "").trim();
  if (!clean) return null;
  const hub = ensureMarketplaceHubState();
  const list = Array.isArray(hub.pluginsItems) ? hub.pluginsItems : [];
  const exact = list.find((item) => pluginRefOf(item) === clean);
  if (exact) return exact;
  const baseName = clean.split("@")[0].trim();
  return list.find((item) => String((item && item.name) || "").trim() === baseName) || null;
}

function buildDefaultWithForPlugin(plugin, existingWith) {
  const prev = existingWith && typeof existingWith === "object" && !Array.isArray(existingWith)
    ? existingWith
    : {};
  const inputs = Array.isArray(plugin && plugin.inputs) ? plugin.inputs : [];
  const next = {};
  inputs.forEach((inp) => {
    const key = String((inp && inp.name) || "").trim();
    if (!key) return;
    if (Object.prototype.hasOwnProperty.call(prev, key) && prev[key] !== undefined && prev[key] !== null && prev[key] !== "") {
      next[key] = cloneJsonValue(prev[key]);
      return;
    }
    if (inp.default !== undefined && inp.default !== null) {
      next[key] = cloneJsonValue(inp.default);
      return;
    }
    if (inp.type === "choice" && Array.isArray(inp.choices) && inp.choices.length > 0) {
      next[key] = String(inp.choices[0]);
      return;
    }
    if (inp.type === "boolean") {
      next[key] = false;
      return;
    }
    if (inp.required) {
      next[key] = "";
    }
  });
  return next;
}

function classifyMarketplaceBlueprintGroup(item) {
  const cat = String((item && item.category) || "").trim().toLowerCase();
  if (["cloud", "cloud-aws", "cloud-azure", "cloud-gcp", "kubernetes", "k8s", "eks", "aks", "infra", "deploy"].includes(cat)) {
    return "cloud";
  }
  if (["ci-lang", "runtime", "runtimes", "languages", "language", "ci", "build", "backend", "node", "nodejs", "rust", "go", "golang"].includes(cat)) {
    return "runtime";
  }
  if (["secops", "security", "appsec", "cve", "compliance"].includes(cat)) {
    return "secops";
  }
  const slug = String((item && item.slug) || "").trim().toLowerCase();
  const tags = Array.isArray(item && item.tags) ? item.tags.map((t) => String(t).toLowerCase()) : [];
  const plugins = Array.isArray(item && item.plugins_used) ? item.plugins_used.map((p) => String(p).toLowerCase()) : [];
  const bag = [cat, slug, ...tags, ...plugins].join(" ");
  if (/(eks|aks|k8s|kubernetes|aws|azure|cloud|helm|kubectl|rollout)/.test(bag)) {
    return "cloud";
  }
  if (/(node|nodejs|npm|pnpm|rust|cargo|go|golang)/.test(bag)) {
    return "runtime";
  }
  if (/(secops|cve|trivy|sbom|sast|gitleaks|security|vuln)/.test(bag)) {
    return "secops";
  }
  return cat || "other";
}

function marketplaceCategoryBadgeLabel(item) {
  const grp = classifyMarketplaceBlueprintGroup(item);
  if (grp === "cloud") return "Cloud · EKS / AKS";
  if (grp === "secops") return "SecOps & CVEs";
  if (grp === "runtime") return "Node / Rust / Go";
  const raw = String((item && item.category) || "").trim();
  return raw || "Blueprint";
}

function filteredMarketplaceItems() {
  const hub = ensureMarketplaceHubState();
  const list = Array.isArray(hub.marketplaceItems) ? hub.marketplaceItems : [];
  const catFilter = hub.categoryFilter || "all";
  const q = String(hub.search || "").trim().toLowerCase();
  const tokens = q ? q.split(/\s+/).filter(Boolean) : [];
  return list.filter((item) => {
    if (catFilter !== "all" && classifyMarketplaceBlueprintGroup(item) !== catFilter) {
      return false;
    }
    if (!tokens.length) return true;
    const hay = [
      item.slug,
      item.title,
      item.summary,
      item.category,
      ...(Array.isArray(item.tags) ? item.tags : []),
      ...(Array.isArray(item.plugins_used) ? item.plugins_used : []),
      ...(Array.isArray(item.required_secrets) ? item.required_secrets : []),
      ...(Array.isArray(item.required_connectors) ? item.required_connectors : []),
      ...(Array.isArray(item.recommended_runs_on) ? item.recommended_runs_on : [])
    ].filter(Boolean).join(" ").toLowerCase();
    return tokens.every((tok) => hay.includes(tok));
  });
}

function filteredPluginsItems() {
  const hub = ensureMarketplaceHubState();
  const list = Array.isArray(hub.pluginsItems) ? hub.pluginsItems : [];
  const q = String(hub.pluginSearch || "").trim().toLowerCase();
  const tokens = q ? q.split(/\s+/).filter(Boolean) : [];
  if (!tokens.length) return list;
  return list.filter((plugin) => {
    const inputsBag = Array.isArray(plugin.inputs)
      ? plugin.inputs.map((i) => `${i.name || ""} ${i.description || ""}`).join(" ")
      : "";
    const hay = [
      plugin.name,
      pluginRefOf(plugin),
      plugin.title,
      plugin.description,
      plugin.category,
      plugin.source,
      ...(Array.isArray(plugin.tags) ? plugin.tags : []),
      inputsBag
    ].filter(Boolean).join(" ").toLowerCase();
    return tokens.every((tok) => hay.includes(tok));
  });
}

async function ensureMarketplaceCatalogLoaded(force = false) {
  const hub = ensureMarketplaceHubState();
  if (hub.loadingMarketplace) return;
  if (hub.loadedMarketplace && !force) return;
  hub.loadingMarketplace = true;
  hub.marketplaceError = "";
  if (hub.open) render();
  try {
    const langParam = typeof wwLanguage === "string" && wwLanguage ? wwLanguage : "pt-BR";
    const payload = await api(`/api/v1/marketplace?lang=${encodeURIComponent(langParam)}`);
    hub.marketplaceItems = Array.isArray(payload && payload.data) ? payload.data : [];
    hub.marketplaceCategories = Array.isArray(payload && payload.categories) ? payload.categories : [];
    hub.loadedMarketplace = true;
    hub.marketplaceError = "";
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    hub.marketplaceError = (error && error.message)
      ? error.message
      : wwText("Não foi possível carregar o catálogo do Marketplace.", "Could not load the Marketplace catalog.");
  } finally {
    hub.loadingMarketplace = false;
    if (hub.open) {
      updateMarketplaceHubDomOrRender();
    }
  }
}

async function ensurePluginsCatalogLoaded(silentInspectorPatch = false, force = false) {
  const hub = ensureMarketplaceHubState();
  if (hub.loadingPlugins) return;
  if (hub.loadedPlugins && !force) return;
  if (silentInspectorPatch && hub.pluginsError && !force) return;
  hub.loadingPlugins = true;
  if (!silentInspectorPatch) hub.pluginsError = "";
  if (hub.open && !silentInspectorPatch) render();
  try {
    const payload = await api("/api/v1/plugins");
    hub.pluginsItems = Array.isArray(payload && payload.data) ? payload.data : [];
    hub.loadedPlugins = true;
    hub.pluginsError = "";
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    hub.pluginsError = (error && error.message)
      ? error.message
      : wwText("Não foi possível carregar o catálogo de Step Plugins.", "Could not load the Step Plugins catalog.");
  } finally {
    hub.loadingPlugins = false;
    if (hub.open) {
      updateMarketplaceHubDomOrRender();
    } else if (silentInspectorPatch && hub.loadedPlugins && (route() === "new" || route() === "edit")) {
      const active = typeof document !== "undefined" ? document.activeElement : null;
      const typingInInspector = Boolean(
        active && active.closest && active.closest("#step-inspector") && ["INPUT", "TEXTAREA", "SELECT"].includes(String(active.tagName || "").toUpperCase())
      );
      if (!typingInInspector) {
        const slot = document.getElementById("step-inspector-slot");
        if (slot && typeof stepInspectorHtml === "function") {
          slot.innerHTML = stepInspectorHtml();
        }
      }
    }
  }
}

function updateMarketplaceHubDomOrRender() {
  const hub = ensureMarketplaceHubState();
  if (!hub.open) return;
  const active = typeof document !== "undefined" ? document.activeElement : null;
  if (active && active.id === "mkt-hub-search" && hub.tab === "marketplace") {
    updateMarketplaceTabResultsDom();
    updateMarketplaceTabCountsDom();
    return;
  }
  if (active && active.id === "mkt-plugin-search" && hub.tab === "plugins") {
    updatePluginsTabResultsDom();
    updateMarketplaceTabCountsDom();
    return;
  }
  render();
}

function updateMarketplaceTabCountsDom() {
  const hub = ensureMarketplaceHubState();
  const mktCount = document.getElementById("mkt-tab-count-marketplace");
  if (mktCount) mktCount.textContent = String((hub.marketplaceItems || []).length);
  const plgCount = document.getElementById("mkt-tab-count-plugins");
  if (plgCount) plgCount.textContent = String((hub.pluginsItems || []).length);
}

function updateMarketplaceTabResultsDom() {
  const chipsEl = document.getElementById("mkt-cat-chips");
  if (chipsEl) chipsEl.innerHTML = marketplaceCategoryChipsHtml();
  const resEl = document.getElementById("mkt-bp-results");
  if (resEl) resEl.innerHTML = marketplaceBlueprintCardsHtml();
}

function updatePluginsTabResultsDom() {
  const resEl = document.getElementById("mkt-plugins-results");
  if (resEl) resEl.innerHTML = marketplacePluginsCardsHtml();
}

function openMarketplaceHub(preferredTab = "marketplace", returnFocusId = "", explicitStepIndex = null) {
  const hub = ensureMarketplaceHubState();
  const active = typeof document !== "undefined" ? document.activeElement : null;
  const fallbackFocus = (active && active.dataset && active.dataset.focusId)
    || (active && active.id)
    || "conteudo";
  state.cmdkOpen = false;
  if (state.triggerModal) state.triggerModal.open = false;
  if (state.gitlabCatalog) state.gitlabCatalog.open = false;
  state.studioFileMenuOpen = false;

  if (preferredTab === "mcp") {
    hub.open = false;
    if (typeof location !== "undefined") location.hash = "#/mcp";
    return;
  }

  const validTab = preferredTab === "plugins" ? "plugins" : "marketplace";
  hub.open = true;
  hub.tab = validTab;
  hub.error = "";
  hub.notice = "";
  hub.instantiateSlug = "";
  hub.instantiateBusy = false;
  hub.returnFocusId = returnFocusId || fallbackFocus;

  if (Number.isInteger(explicitStepIndex) && draft.steps[explicitStepIndex]) {
    hub.targetStepIndex = explicitStepIndex;
  } else if (route() === "new" || route() === "edit") {
    hub.targetStepIndex = clampStudioStepIndex();
  } else {
    hub.targetStepIndex = null;
  }

  state.focusId = validTab === "plugins" ? "mkt-plugin-search" : "mkt-hub-search";

  render();
  ensureMarketplaceCatalogLoaded(false);
  ensurePluginsCatalogLoaded(false, false);
}

function closeMarketplaceHub() {
  const hub = ensureMarketplaceHubState();
  if (!hub.open) return;
  if (hub.instantiateBusy || hub.blueprintBusySlug) return;
  const back = hub.returnFocusId || "conteudo";
  hub.open = false;
  hub.instantiateSlug = "";
  hub.error = "";
  hub.notice = "";
  state.focusId = back;
  render();
}

function switchMarketplaceHubTab(nextTab) {
  const hub = ensureMarketplaceHubState();
  const clean = nextTab === "plugins" ? "plugins" : "marketplace";
  hub.tab = clean;
  hub.error = "";
  hub.notice = "";
  state.focusId = `mkt-tab-${clean}`;
  render();
  if (clean === "marketplace" && !hub.loadedMarketplace && !hub.loadingMarketplace) {
    ensureMarketplaceCatalogLoaded(false);
  } else if (clean === "plugins" && !hub.loadedPlugins && !hub.loadingPlugins) {
    ensurePluginsCatalogLoaded(false, false);
  }
}

async function fetchBlueprintDetail(slug) {
  const cleanSlug = String(slug || "").trim();
  if (!cleanSlug) throw new Error(wwText("Blueprint inválido.", "Invalid blueprint."));
  const hub = ensureMarketplaceHubState();
  const langParam = typeof wwLanguage === "string" && wwLanguage ? wwLanguage : "pt-BR";
  const cacheKey = `${cleanSlug}:${langParam}`;
  if (hub.blueprintDetailsBySlug[cacheKey]) {
    return hub.blueprintDetailsBySlug[cacheKey];
  }
  const detail = await api(`/api/v1/marketplace/${encodeURIComponent(cleanSlug)}?lang=${encodeURIComponent(langParam)}`);
  if (detail && typeof detail === "object") {
    hub.blueprintDetailsBySlug[cacheKey] = detail;
  }
  return detail;
}

function applyBlueprintDetailToStudioDraft(detail) {
  if (!detail || typeof detail !== "object") return false;
  let pipeDoc = detail.pipeline && typeof detail.pipeline === "object" ? detail.pipeline : null;
  const rawJsonc = typeof detail.jsonc === "string" ? detail.jsonc.trim() : "";
  if (!pipeDoc && rawJsonc) {
    pipeDoc = parseWallyJsonc(rawJsonc);
  }
  if (!pipeDoc || !Array.isArray(pipeDoc.steps)) {
    throw new Error(wwText("O blueprint retornado não contém steps válidos.", "The returned blueprint does not contain valid steps."));
  }
  writeDoc(pipeDoc, false);
  if (rawJsonc) {
    try {
      const parsed = parseWallyJsonc(rawJsonc);
      if (parsed && Array.isArray(parsed.steps)) {
        draft.text = rawJsonc;
      }
    } catch (_ignore) {
      // Keep canonical JSON from writeDoc
    }
  }
  state.studioStepIndex = 0;
  state.inspectorOpen = true;
  draft.dirty = true;
  return true;
}

async function hydrateStudioBlueprintFromSlug(slug) {
  const cleanSlug = String(slug || "").trim();
  if (!cleanSlug) return;
  state.blueprintHydratingSlug = cleanSlug;
  state.formError = "";
  ensurePluginsCatalogLoaded(true, false);
  try {
    const detail = await fetchBlueprintDetail(cleanSlug);
    if (route() !== "new" || (typeof newBlueprintSlug === "function" && newBlueprintSlug() !== cleanSlug)) {
      return;
    }
    applyBlueprintDetailToStudioDraft(detail);
    announce(wwText(
      `Blueprint ${detail.title || cleanSlug} carregado no Studio.`,
      `Blueprint ${detail.title || cleanSlug} loaded in Studio.`
    ));
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    if (route() === "new") {
      state.formError = (error && error.message)
        ? error.message
        : wwText(`Não foi possível carregar o blueprint "${cleanSlug}".`, `Could not load blueprint "${cleanSlug}".`);
    }
  } finally {
    if (state.blueprintHydratingSlug === cleanSlug) {
      state.blueprintHydratingSlug = "";
    }
    lastHtml = "";
    render();
  }
}

async function openMarketplaceBlueprintInStudio(slug) {
  const cleanSlug = String(slug || "").trim();
  if (!cleanSlug) return;
  const hub = ensureMarketplaceHubState();
  if (hub.blueprintBusySlug || hub.instantiateBusy) return;
  hub.blueprintBusySlug = cleanSlug;
  hub.error = "";
  hub.notice = "";
  render();
  try {
    const detail = await fetchBlueprintDetail(cleanSlug);
    ensurePluginsCatalogLoaded(true, false);
    const currentPage = route();

    if (currentPage === "edit" && draft.id && draft.bindOrigin !== "git") {
      const keepName = draft.name;
      applyBlueprintDetailToStudioDraft(detail);
      if (keepName) {
        draft.name = keepName;
        draft.text = JSON.stringify(readDoc(), null, 2);
      }
      hub.blueprintBusySlug = "";
      hub.open = false;
      hub.instantiateSlug = "";
      state.focusId = "pipeline-name";
      announce(wwText(
        `Blueprint ${detail.title || cleanSlug} aplicado ao rascunho atual do Studio.`,
        `Blueprint ${detail.title || cleanSlug} applied to the current Studio draft.`
      ));
      lastHtml = "";
      render();
      return;
    }

    draft.loadedFor = `new:${cleanSlug}`;
    draft.id = null;
    draft.missing = false;
    draft.bindOrigin = "studio";
    draft.bindProvider = "";
    draft.bindRepo = "";
    draft.bindFilePath = ".wally.json";
    draft.bindRevision = "";
    draft.bindBusy = false;
    draft.wallyJsonState = "";
    state.studioFileMenuOpen = false;
    state.studioTriggersOpen = false;
    state.studioStepAdvancedOpen = false;
    applyBlueprintDetailToStudioDraft(detail);

    hub.blueprintBusySlug = "";
    hub.open = false;
    hub.instantiateSlug = "";
    state.focusId = "pipeline-name";
    const targetHash = `#/pipelines/new?blueprint=${encodeURIComponent(cleanSlug)}`;
    announce(wwText(
      `Blueprint ${detail.title || cleanSlug} aberto no Studio.`,
      `Blueprint ${detail.title || cleanSlug} opened in Studio.`
    ));
    if (location.hash !== targetHash) {
      location.hash = targetHash;
    } else {
      lastHtml = "";
      render();
    }
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    hub.blueprintBusySlug = "";
    hub.error = (error && error.message)
      ? error.message
      : wwText("Falha ao abrir o blueprint no Studio.", "Failed to open the blueprint in Studio.");
    render();
  }
}

function toggleMarketplaceInstantiateDrawer(slug) {
  const cleanSlug = String(slug || "").trim();
  if (!cleanSlug) return;
  const hub = ensureMarketplaceHubState();
  if (hub.instantiateBusy) return;
  if (hub.instantiateSlug === cleanSlug) {
    hub.instantiateSlug = "";
    hub.instantiateName = "";
    state.focusId = `mkt-inst-btn-${cleanSlug}`;
    render();
    return;
  }
  hub.instantiateSlug = cleanSlug;
  hub.instantiateName = cleanSlug;
  hub.error = "";
  state.focusId = "mkt-instantiate-name";
  render();
}

async function submitMarketplaceInstantiate(event) {
  if (event && typeof event.preventDefault === "function") event.preventDefault();
  const hub = ensureMarketplaceHubState();
  const slug = String(hub.instantiateSlug || "").trim();
  if (!slug || hub.instantiateBusy) return;
  const inputEl = document.getElementById("mkt-instantiate-name");
  const rawName = (inputEl && inputEl.id === "mkt-instantiate-name") ? inputEl.value : hub.instantiateName;
  const customName = String(rawName || "").trim();
  if (customName.length > 80) {
    hub.error = wwText("O nome da pipeline deve ter até 80 caracteres.", "Pipeline name must be 80 characters or fewer.");
    state.focusId = "mkt-instantiate-name";
    render();
    return;
  }
  hub.instantiateBusy = true;
  hub.error = "";
  render();
  try {
    const bodyPayload = customName ? { name: customName } : {};
    const res = await api(`/api/v1/marketplace/${encodeURIComponent(slug)}/instantiate`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(bodyPayload)
    });
    const created = (res && res.id) ? res : (res && res.data && res.data.id ? res.data : null);
    if (!created || !created.id) {
      throw new Error(wwText("Resposta inesperada ao instanciar blueprint.", "Unexpected response when instantiating blueprint."));
    }
    const existingIdx = state.pipelines.findIndex((p) => p.id === created.id);
    if (existingIdx >= 0) state.pipelines[existingIdx] = created;
    else state.pipelines = [created, ...state.pipelines];

    hub.instantiateBusy = false;
    hub.instantiateSlug = "";
    hub.instantiateName = "";
    hub.open = false;
    announce(wwText(
      `Pipeline ${created.name || created.id} criada a partir do Marketplace.`,
      `Pipeline ${created.name || created.id} created from the Marketplace.`
    ));
    const nextHref = editHref(created.id);
    if (location.hash !== nextHref) {
      location.hash = nextHref;
    } else {
      draft.loadedFor = "";
      lastHtml = "";
      render();
    }
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    hub.instantiateBusy = false;
    hub.error = (error && error.message)
      ? error.message
      : wwText("Não foi possível criar a pipeline a partir deste blueprint.", "Could not create a pipeline from this blueprint.");
    state.focusId = "mkt-instantiate-name";
    render();
  }
}

function applyPluginToStudioStep(rawRef, appendNewStep = false) {
  const hub = ensureMarketplaceHubState();
  const plugin = findCatalogPluginByRef(rawRef);
  const ref = plugin ? pluginRefOf(plugin) : String(rawRef || "").trim();
  if (!ref) return;

  const onStudio = route() === "new" || route() === "edit";
  if (!onStudio) {
    draft.loadedFor = "new";
    draft.id = null;
    draft.missing = false;
    draft.name = "";
    draft.branches = "";
    draft.every_seconds = "";
    draft.parameters = [];
    draft.runs_on = "";
    draft.extra = {};
    draft.steps = defaultSteps();
    draft.bindOrigin = "studio";
    draft.bindProvider = "";
    draft.bindRepo = "";
    draft.bindFilePath = ".wally.json";
    draft.bindRevision = "";
    state.studioStepIndex = 0;
    state.inspectorOpen = true;
  }

  if (onStudio && route() === "edit" && draft.bindOrigin === "git") {
    hub.error = wwText(
      "Esta pipeline está em modo GitOps (origin=git). Converta para origin=studio antes de editar steps.",
      "This pipeline is in GitOps mode (origin=git). Switch to origin=studio before editing steps."
    );
    render();
    return;
  }

  let targetIdx = Number.isInteger(hub.targetStepIndex) && draft.steps[hub.targetStepIndex]
    ? hub.targetStepIndex
    : clampStudioStepIndex();

  if (appendNewStep || targetIdx === null || !draft.steps[targetIdx]) {
    const doc = readDoc();
    const prev = doc.steps[doc.steps.length - 1];
    const baseKey = String((plugin && plugin.name) || ref.split("@")[0] || "plugin-step")
      .toLowerCase()
      .replace(/[^a-z0-9_-]/g, "-")
      .replace(/^[^a-z0-9]+/, "")
      .slice(0, 48) || "plugin-step";
    const usedKeys = new Set(doc.steps.map((s) => s.key));
    let nextKey = baseKey;
    let seq = 2;
    while (usedKeys.has(nextKey)) {
      nextKey = `${baseKey}-${seq}`;
      seq += 1;
    }
    const defaultWith = plugin ? buildDefaultWithForPlugin(plugin, null) : {};
    const stepSpec = {
      key: nextKey,
      name: (plugin && plugin.title) || nextKey,
      uses: ref,
      needs: prev && prev.key ? [prev.key] : []
    };
    if (Object.keys(defaultWith).length > 0) {
      stepSpec.with = defaultWith;
    }
    doc.steps.push(stepSpec);
    writeDoc(doc, false);
    targetIdx = draft.steps.length - 1;
  } else {
    const step = draft.steps[targetIdx];
    step.approval = false;
    step.uses = ref;
    step.with = plugin ? buildDefaultWithForPlugin(plugin, step.with) : (step.with || {});
    step.commands = "";
    step.commandsList = null;
    if (!String(step.name || "").trim() || /^Step\s+\d+$/i.test(String(step.name || "").trim())) {
      step.name = (plugin && plugin.title) || step.name || step.key;
    }
  }

  state.studioStepIndex = targetIdx;
  state.inspectorOpen = true;
  draft.dirty = true;
  draft.text = JSON.stringify(readDoc(), null, 2);

  hub.open = false;
  hub.instantiateSlug = "";
  state.focusId = "step-uses";
  announce(wwText(
    `Plugin ${ref} aplicado no Step #${targetIdx + 1}.`,
    `Plugin ${ref} applied to Step #${targetIdx + 1}.`
  ));

  if (!onStudio) {
    location.hash = "#/pipelines/new";
  } else {
    lastHtml = "";
    render();
  }
}

function buildPluginStepJsonSnippet(plugin) {
  const ref = pluginRefOf(plugin);
  const baseKey = String((plugin && plugin.name) || "plugin-step")
    .toLowerCase()
    .replace(/[^a-z0-9_-]/g, "-")
    .slice(0, 64) || "plugin-step";
  const defaultWith = buildDefaultWithForPlugin(plugin, null);
  const snippet = {
    key: baseKey,
    name: (plugin && plugin.title) || baseKey,
    uses: ref
  };
  if (Object.keys(defaultWith).length > 0) {
    snippet.with = defaultWith;
  }
  snippet.needs = [];
  return JSON.stringify(snippet, null, 2);
}

function buildMcpConfigSnippet(kind) {
  const origin = mcpOriginBaseUrl();
  const endpoint = mcpHttpEndpointUrl();
  if (kind === "endpoint") {
    return endpoint;
  }
  if (kind === "stdio-cmd") {
    return "wally mcp";
  }
  if (kind === "claude-cli") {
    return `claude mcp add --transport http wally-west ${endpoint} --header "Authorization: Bearer <TOKEN>"`;
  }
  if (kind === "vscode-http") {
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
  if (kind === "stdio") {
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

function flashMarketplaceHubCopied(copyKey, textToCopy, announceMsg) {
  const hub = ensureMarketplaceHubState();
  copyTextToClipboard(textToCopy).then(() => {
    hub.copiedKey = copyKey;
    announce(announceMsg);
    render();
    window.setTimeout(() => {
      if (state.marketplaceHub && state.marketplaceHub.copiedKey === copyKey) {
        state.marketplaceHub.copiedKey = "";
        if (state.marketplaceHub.open) render();
      }
    }, 1600);
  });
}

function marketplaceCategoryChipsHtml() {
  const hub = ensureMarketplaceHubState();
  const all = Array.isArray(hub.marketplaceItems) ? hub.marketplaceItems : [];
  const groups = [
    ["all", wwText("Todos", "All")],
    ["cloud", wwText("Cloud (EKS / AKS)", "Cloud (EKS / AKS)")],
    ["secops", wwText("SecOps & CVEs", "SecOps & CVEs")],
    ["runtime", wwText("Node / Rust / Go", "Node / Rust / Go")]
  ];
  return groups.map(([key, label]) => {
    const active = (hub.categoryFilter || "all") === key;
    const count = key === "all"
      ? all.length
      : all.filter((item) => classifyMarketplaceBlueprintGroup(item) === key).length;
    return `<button type="button" class="chip" data-action="mkt-filter-cat" data-cat="${esc(key)}" data-focus-id="mkt-cat-${esc(key)}" aria-pressed="${active ? "true" : "false"}">${esc(label)}<span class="chip-count">${count}</span></button>`;
  }).join("");
}

function marketplaceBlueprintCardsHtml() {
  const hub = ensureMarketplaceHubState();
  if (hub.loadingMarketplace && !hub.loadedMarketplace) {
    return `<p class="empty">${wwText("Carregando blueprints do Marketplace…", "Loading Marketplace blueprints…")}</p>`;
  }
  if (hub.marketplaceError) {
    return `<div class="mkt-error-box" role="alert">
      <p>${esc(hub.marketplaceError)}</p>
      <button type="button" class="secondary" data-action="mkt-reload-marketplace" data-focus-id="mkt-reload-marketplace">${wwText("Tentar novamente", "Try again")}</button>
    </div>`;
  }
  const items = filteredMarketplaceItems();
  if (!items.length) {
    return `<p class="empty">${wwText("Nenhum blueprint corresponde ao filtro atual.", "No blueprints match the current filter.")} ${(hub.search || hub.categoryFilter !== "all") ? `<button type="button" class="quiet" data-action="mkt-clear-filters" data-focus-id="mkt-clear-filters">${wwText("Limpar filtros", "Clear filters")}</button>` : ""}</p>`;
  }

  return `<div class="mkt-bp-grid">${items.map((item) => {
    const slug = String(item.slug || "");
    const stepCount = Number(item.steps_count != null ? item.steps_count : item.step_count) || 0;
    const pluginsUsed = Array.isArray(item.plugins_used) ? item.plugins_used.filter(Boolean) : [];
    const reqSecrets = Array.isArray(item.required_secrets) ? item.required_secrets.filter(Boolean) : [];
    const reqConns = Array.isArray(item.required_connectors) ? item.required_connectors.filter(Boolean) : [];
    const runsOn = Array.isArray(item.recommended_runs_on) ? item.recommended_runs_on.filter(Boolean) : [];
    const isOpeningStudio = hub.blueprintBusySlug === slug;
    const isInstantiatingThis = hub.instantiateSlug === slug;
    const disableBtns = Boolean(hub.blueprintBusySlug || hub.instantiateBusy);

    const pluginBadges = pluginsUsed.map((ref) => (
      `<span class="micro-tag micro-elixir" title="${wwText("Step Plugin utilizado", "Step Plugin used")}">uses: ${esc(ref)}</span>`
    )).join("");
    const secretBadges = reqSecrets.map((sec) => (
      `<span class="micro-tag micro-warn mkt-secret-badge" title="${wwText("Segredo requerido no Cofre AES-256-GCM", "Required secret in the AES-256-GCM Vault")}">${secretKeyMiniSvg(11)}<code>${esc(sec)}</code></span>`
    )).join("");
    const connBadges = reqConns.map((conn) => (
      `<span class="micro-tag" title="${wwText("Conector SCM recomendado", "Recommended SCM connector")}">scm: ${esc(conn)}</span>`
    )).join("");
    const runsOnBadges = runsOn.length
      ? `<span class="micro-tag micro-teal" title="${wwText("Tags runs_on recomendadas", "Recommended runs_on tags")}">runs_on: ${esc(runsOn.join(","))}</span>`
      : "";

    const instantiateDrawer = isInstantiatingThis
      ? `<form id="mkt-instantiate-form" class="mkt-instantiate-bar" novalidate>
          <label for="mkt-instantiate-name">${wwText("Nome da nova pipeline (opcional)", "New pipeline name (optional)")}</label>
          <div class="mkt-instantiate-row">
            <input id="mkt-instantiate-name" type="text" maxlength="80" value="${esc(hub.instantiateName)}" placeholder="${esc(slug)}" autocomplete="off" spellcheck="false" ${hub.instantiateBusy ? "disabled" : ""} />
            <button type="submit" class="primary" data-focus-id="mkt-confirm-inst-${esc(slug)}" ${hub.instantiateBusy ? "disabled" : ""}>${hub.instantiateBusy ? wwText("Criando…", "Creating…") : wwText("Confirmar", "Confirm")}</button>
            <button type="button" class="quiet" data-action="mkt-toggle-instantiate" data-slug="${esc(slug)}" ${hub.instantiateBusy ? "disabled" : ""}>${wwText("Cancelar", "Cancel")}</button>
          </div>
        </form>`
      : "";

    return `<article class="mkt-bp-card" aria-labelledby="mkt-bp-title-${esc(slug)}">
      <div class="mkt-bp-top">
        <span class="scope-badge is-pipe">${esc(marketplaceCategoryBadgeLabel(item))}</span>
        <span class="mkt-step-count num">${stepCount} ${stepCount === 1 ? "step" : "steps"}</span>
      </div>
      <header class="mkt-bp-head">
        <h3 id="mkt-bp-title-${esc(slug)}">${esc(item.title || slug)}</h3>
        <code>${esc(slug)}</code>
      </header>
      <p class="mkt-bp-summary">${esc(item.summary || "")}</p>
      ${(pluginBadges || secretBadges || connBadges || runsOnBadges)
        ? `<div class="mkt-bp-badges">${pluginBadges}${secretBadges}${connBadges}${runsOnBadges}</div>`
        : ""}
      ${instantiateDrawer}
      <footer class="mkt-bp-actions">
        <button type="button" class="secondary" data-action="mkt-open-in-studio" data-slug="${esc(slug)}" data-focus-id="mkt-studio-btn-${esc(slug)}" ${disableBtns ? "disabled" : ""}>${isOpeningStudio ? wwText("Carregando…", "Loading…") : wwText("Abrir no Studio", "Open in Studio")}</button>
        <button type="button" class="primary" data-action="mkt-toggle-instantiate" data-slug="${esc(slug)}" data-focus-id="mkt-inst-btn-${esc(slug)}" aria-expanded="${isInstantiatingThis ? "true" : "false"}" ${disableBtns ? "disabled" : ""}>${wwText("Criar Pipeline", "Create Pipeline")}</button>
      </footer>
    </article>`;
  }).join("")}</div>`;
}

function marketplaceTabPanelHtml() {
  const hub = ensureMarketplaceHubState();
  return `<div id="mkt-hub-tabpanel" class="mkt-tabpanel" role="tabpanel" aria-labelledby="mkt-tab-marketplace">
    <div class="mkt-toolbar">
      <div id="mkt-cat-chips" class="chips" role="group" aria-label="${wwText("Filtrar blueprints por categoria", "Filter blueprints by category")}">${marketplaceCategoryChipsHtml()}</div>
      <div class="search-box mkt-search-box">
        <label class="sr-only" for="mkt-hub-search">${wwText("Buscar blueprints por tecnologia, plugin ou segredo", "Search blueprints by stack, plugin or secret")}</label>
        <input id="mkt-hub-search" type="search" placeholder="${wwText("Buscar EKS, AKS, Trivy, CVE, Node, Rust, Go…", "Search EKS, AKS, Trivy, CVE, Node, Rust, Go…")}" value="${esc(hub.search || "")}" autocomplete="off" spellcheck="false" />
      </div>
    </div>
    <div id="mkt-bp-results">${marketplaceBlueprintCardsHtml()}</div>
  </div>`;
}

function marketplacePluginsCardsHtml() {
  const hub = ensureMarketplaceHubState();
  if (hub.loadingPlugins && !hub.loadedPlugins) {
    return `<p class="empty">${wwText("Carregando catálogo de Step Plugins…", "Loading Step Plugins catalog…")}</p>`;
  }
  if (hub.pluginsError) {
    return `<div class="mkt-error-box" role="alert">
      <p>${esc(hub.pluginsError)}</p>
      <button type="button" class="secondary" data-action="mkt-reload-plugins" data-focus-id="mkt-reload-plugins">${wwText("Tentar novamente", "Try again")}</button>
    </div>`;
  }
  const items = filteredPluginsItems();
  if (!items.length) {
    return `<p class="empty">${wwText("Nenhum Step Plugin corresponde à busca.", "No Step Plugins match your search.")}</p>`;
  }

  const onStudio = route() === "new" || route() === "edit";
  const targetIdx = onStudio
    ? (Number.isInteger(hub.targetStepIndex) && draft.steps[hub.targetStepIndex] ? hub.targetStepIndex : clampStudioStepIndex())
    : null;
  const targetStep = (targetIdx !== null && draft.steps[targetIdx]) ? draft.steps[targetIdx] : null;

  return `<div class="mkt-plugin-list">${items.map((plugin) => {
    const ref = pluginRefOf(plugin);
    const isBuiltin = String(plugin.source || "builtin").toLowerCase() !== "custom";
    const sourceLabel = isBuiltin ? wwText("Oficial (builtin)", "Built-in") : wwText("Template custom", "Custom template");
    const versions = Array.isArray(plugin.versions) && plugin.versions.length
      ? plugin.versions.map((v) => `v${v}`).join(", ")
      : `v${plugin.latest_version || 1}`;
    const inputs = Array.isArray(plugin.inputs) ? plugin.inputs : [];
    const copyKey = `plugin:${ref}`;
    const copied = hub.copiedKey === copyKey;

    const inputsHtml = inputs.length
      ? `<div class="table-wrap mkt-inputs-table-wrap">
          <table class="mkt-inputs-table">
            <caption class="sr-only">${wwText("Entradas tipadas do plugin", "Typed inputs for plugin")} ${esc(ref)}</caption>
            <thead>
              <tr>
                <th scope="col">${wwText("Input (with)", "Input (with)")}</th>
                <th scope="col">${wwText("Tipo", "Type")}</th>
                <th scope="col">${wwText("Default / Opções", "Default / Choices")}</th>
                <th scope="col">${wwText("Req.", "Req.")}</th>
              </tr>
            </thead>
            <tbody>
              ${inputs.map((inp) => {
                const envVar = `WALLY_INPUT_${String(inp.name || "").toUpperCase().replace(/[^A-Z0-9_]/g, "_")}`;
                const choicesText = Array.isArray(inp.choices) && inp.choices.length
                  ? inp.choices.map((c) => `<code>${esc(c)}</code>`).join(" ")
                  : "";
                const defText = inp.default !== undefined && inp.default !== null && inp.default !== ""
                  ? `<code>${esc(String(inp.default))}</code>`
                  : `<span class="mkt-muted">—</span>`;
                return `<tr>
                  <td>
                    <code>${esc(inp.name)}</code>
                    <div class="mkt-env-sub" title="${wwText("Variável injetada no ambiente isolado do step", "Variable injected into the isolated step environment")}">${esc(envVar)}</div>
                    ${inp.description ? `<div class="mkt-inp-desc">${esc(inp.description)}</div>` : ""}
                  </td>
                  <td><span class="micro-tag">${esc(inp.type || "string")}</span></td>
                  <td>${choicesText || defText}</td>
                  <td>${inp.required
                    ? `<span class="scope-badge is-pipe">${wwText("Sim", "Yes")}</span>`
                    : `<span class="mkt-muted">${wwText("Opc.", "Opt.")}</span>`}</td>
                </tr>`;
              }).join("")}
            </tbody>
          </table>
        </div>`
      : `<p class="hint mkt-no-inputs">${wwText("Sem parâmetros obrigatórios em with — pronto para uso direto.", "No required parameters in with — ready for direct use.")}</p>`;

    return `<article class="mkt-plugin-card" aria-labelledby="mkt-plg-title-${esc(ref)}">
      <header class="mkt-plugin-head">
        <div class="mkt-plugin-ident">
          <div class="mkt-plugin-title-row">
            <h3 id="mkt-plg-title-${esc(ref)}">${esc(plugin.title || plugin.name)}</h3>
            <code class="mkt-plugin-ref">uses: ${esc(ref)}</code>
            <span class="scope-badge ${isBuiltin ? "is-pipe" : "is-branch"}">${esc(sourceLabel)}</span>
            <span class="micro-tag num">${esc(versions)}</span>
          </div>
          ${plugin.description ? `<p class="mkt-plugin-desc">${esc(plugin.description)}</p>` : ""}
        </div>
        <div class="mkt-plugin-actions">
          ${targetStep
            ? `<button type="button" class="primary" data-action="mkt-apply-plugin-step" data-plugin-ref="${esc(ref)}" data-focus-id="mkt-apply-${esc(ref)}">${wwText(`Aplicar no Step #${targetIdx + 1}`, `Apply to Step #${targetIdx + 1}`)}</button>
               <button type="button" class="secondary" data-action="mkt-append-plugin-step" data-plugin-ref="${esc(ref)}" data-focus-id="mkt-append-${esc(ref)}">${wwText("+ Novo Step", "+ New Step")}</button>`
            : `<button type="button" class="secondary" data-action="mkt-append-plugin-step" data-plugin-ref="${esc(ref)}" data-focus-id="mkt-open-studio-${esc(ref)}">${wwText("Usar em Nova Pipeline", "Use in New Pipeline")}</button>`}
          <button type="button" class="quiet" data-action="mkt-copy-plugin-snippet" data-plugin-ref="${esc(ref)}" data-focus-id="mkt-copy-plg-${esc(ref)}">${copyMiniIconSvg(12)}<span>${copied ? wwText("Snippet copiado", "Snippet copied") : wwText("Copiar snippet JSON", "Copy JSON snippet")}</span></button>
        </div>
      </header>
      ${inputsHtml}
    </article>`;
  }).join("")}</div>`;
}

function pluginsTabPanelHtml() {
  const hub = ensureMarketplaceHubState();
  const onStudio = route() === "new" || route() === "edit";
  const targetIdx = onStudio
    ? (Number.isInteger(hub.targetStepIndex) && draft.steps[hub.targetStepIndex] ? hub.targetStepIndex : clampStudioStepIndex())
    : null;
  const targetStep = (targetIdx !== null && draft.steps[targetIdx]) ? draft.steps[targetIdx] : null;

  return `<div id="mkt-hub-tabpanel" class="mkt-tabpanel" role="tabpanel" aria-labelledby="mkt-tab-plugins">
    <div class="mkt-security-strip" role="note">
      <span class="mkt-security-icon">${pluginShieldIconSvg(16)}</span>
      <div class="mkt-security-copy">
        <strong>${wwText("Isolamento WALLY_INPUT_* · Zero Shell Injection", "WALLY_INPUT_* Isolation · Zero Shell Injection")}</strong>
        <span>${wwText(
          "Entradas de step.with são validadas por tipo, choices e pattern antes do disparo e injetadas via variáveis de ambiente WALLY_INPUT_* — sem interpolação em strings sh -c.",
          "step.with inputs are validated by type, choices and pattern before dispatch and injected as WALLY_INPUT_* environment variables — never interpolated into raw sh -c strings."
        )}</span>
      </div>
      ${targetStep
        ? `<span class="scope-badge is-branch">${wwText("Alvo:", "Target:")} Step #${targetIdx + 1} (${esc(targetStep.key || "step")})</span>`
        : ""}
    </div>
    <div class="mkt-toolbar is-single-search">
      <div class="search-box mkt-search-box">
        <label class="sr-only" for="mkt-plugin-search">${wwText("Buscar Step Plugins por nome, ref ou input", "Search Step Plugins by name, ref or input")}</label>
        <input id="mkt-plugin-search" type="search" placeholder="${wwText("Buscar plugin (ex.: eks-rollout@1, secops-cve-scan@1, node-ci-guard@1)…", "Search plugin (e.g. eks-rollout@1, secops-cve-scan@1, node-ci-guard@1)…")}" value="${esc(hub.pluginSearch || "")}" autocomplete="off" spellcheck="false" />
      </div>
    </div>
    <div id="mkt-plugins-results">${marketplacePluginsCardsHtml()}</div>
  </div>`;
}

function marketplaceHubModalHtml() {
  const hub = ensureMarketplaceHubState();
  if (!hub.open) return "";
  const activeTab = hub.tab === "plugins" ? "plugins" : "marketplace";
  const mktCount = Array.isArray(hub.marketplaceItems) ? hub.marketplaceItems.length : 0;
  const plgCount = Array.isArray(hub.pluginsItems) ? hub.pluginsItems.length : 0;

  const panelHtml = activeTab === "plugins"
    ? pluginsTabPanelHtml()
    : marketplaceTabPanelHtml();

  return `<div class="modal-backdrop mkt-hub-backdrop" data-action="backdrop-close-marketplace-hub">
    <div id="marketplace-hub-dialog" class="mkt-hub-dialog" role="dialog" aria-modal="true" aria-labelledby="mkt-hub-title">
      <header class="mkt-hub-head">
        <div class="mkt-hub-title-wrap">
          <span class="eyebrow is-elixir">${wwText("SPEED FORCE · AUTORIA DE PIPELINES", "SPEED FORCE · PIPELINE AUTHORING")}</span>
          <h2 id="mkt-hub-title">${esc(wwText("Modelos & Actions", "Templates & Actions"))}</h2>
        </div>
        <button type="button" class="secondary mkt-hub-close" data-action="close-marketplace-hub" data-focus-id="close-marketplace-hub" aria-label="${wwText("Fechar Modelos e Actions", "Close Templates and Actions")}">Esc</button>
      </header>
      <div class="mkt-hub-tabs" role="tablist" aria-label="${wwText("Seções de Modelos e Step Actions", "Pipeline Templates and Step Actions sections")}">
        <button type="button" id="mkt-tab-marketplace" class="mkt-hub-tab" role="tab" aria-selected="${activeTab === "marketplace" ? "true" : "false"}" aria-controls="mkt-hub-tabpanel" tabindex="${activeTab === "marketplace" ? "0" : "-1"}" data-action="mkt-switch-tab" data-tab="marketplace" data-focus-id="mkt-tab-marketplace">
          ${marketplaceGridIconSvg(14)}
          <span>${wwText("Modelos de Pipeline (.wally.json)", "Pipeline Templates (.wally.json)")}</span>
          <span id="mkt-tab-count-marketplace" class="manager-tab-count num">${mktCount}</span>
        </button>
        <button type="button" id="mkt-tab-plugins" class="mkt-hub-tab" role="tab" aria-selected="${activeTab === "plugins" ? "true" : "false"}" aria-controls="mkt-hub-tabpanel" tabindex="${activeTab === "plugins" ? "0" : "-1"}" data-action="mkt-switch-tab" data-tab="plugins" data-focus-id="mkt-tab-plugins">
          ${pluginShieldIconSvg(14)}
          <span>${wwText("Step Actions do DAG (uses)", "DAG Step Actions (uses)")}</span>
          <span id="mkt-tab-count-plugins" class="manager-tab-count num">${plgCount}</span>
        </button>
      </div>
      ${hub.error ? `<p class="banner mkt-hub-banner" role="alert">${esc(hub.error)}</p>` : ""}
      ${hub.notice ? `<p class="mkt-hub-notice" role="status">${esc(hub.notice)}</p>` : ""}
      <div class="mkt-hub-body">${panelHtml}</div>
      <footer class="mkt-hub-foot">
        <span class="mkt-hub-foot-hint">${wwText("Procurando portais de plataforma ou governança de IA?", "Looking for platform portals or AI governance?")}</span>
        <div class="mkt-hub-foot-links">
          <a class="mkt-station-jump" href="#/plugins" data-action="mkt-goto-station" data-href="#/plugins" data-focus-id="mkt-jump-plugins">${wwText("Plugins de Plataforma →", "Platform Plugins →")}</a>
          <a class="mkt-station-jump" href="#/mcp" data-action="mkt-goto-station" data-href="#/mcp" data-focus-id="mkt-jump-mcp">${wwText("Configurar MCP & IA →", "Configure MCP & AI →")}</a>
        </div>
      </footer>
    </div>
  </div>`;
}

function handleMarketplaceHubAction(action, button, event) {
  const hub = ensureMarketplaceHubState();
  if (action === "open-marketplace-hub") {
    const preferredTab = button.dataset.hubTab || "marketplace";
    const stepIdxRaw = button.dataset.stepIndex;
    const explicitIdx = (stepIdxRaw !== undefined && stepIdxRaw !== "" && Number.isInteger(Number(stepIdxRaw)))
      ? Number(stepIdxRaw)
      : null;
    openMarketplaceHub(preferredTab, button.dataset.focusId || "", explicitIdx);
    return true;
  }
  if (action === "mkt-goto-station") {
    if (event && typeof event.preventDefault === "function") event.preventDefault();
    const targetHref = String(button.dataset.href || button.getAttribute("href") || "#/plugins").trim();
    hub.open = false;
    hub.instantiateSlug = "";
    hub.error = "";
    hub.notice = "";
    if (targetHref.startsWith("#/")) {
      if (typeof location !== "undefined" && location.hash !== targetHref) {
        location.hash = targetHref;
      } else {
        state.focusId = "conteudo";
        render();
      }
    }
    return true;
  }
  if (action === "close-marketplace-hub") {
    closeMarketplaceHub();
    return true;
  }
  if (action === "backdrop-close-marketplace-hub") {
    if (event && event.target === button) {
      closeMarketplaceHub();
    }
    return true;
  }
  if (action === "mkt-switch-tab") {
    switchMarketplaceHubTab(button.dataset.tab || "marketplace");
    return true;
  }
  if (action === "mkt-filter-cat") {
    hub.categoryFilter = button.dataset.cat || "all";
    state.focusId = `mkt-cat-${hub.categoryFilter}`;
    render();
    return true;
  }
  if (action === "mkt-clear-filters") {
    hub.categoryFilter = "all";
    hub.search = "";
    state.focusId = "mkt-hub-search";
    render();
    return true;
  }
  if (action === "mkt-reload-marketplace") {
    ensureMarketplaceCatalogLoaded(true);
    return true;
  }
  if (action === "mkt-reload-plugins") {
    ensurePluginsCatalogLoaded(false, true);
    return true;
  }
  if (action === "mkt-open-in-studio") {
    openMarketplaceBlueprintInStudio(button.dataset.slug || "");
    return true;
  }
  if (action === "mkt-toggle-instantiate") {
    toggleMarketplaceInstantiateDrawer(button.dataset.slug || "");
    return true;
  }
  if (action === "mkt-apply-plugin-step") {
    applyPluginToStudioStep(button.dataset.pluginRef || "", false);
    return true;
  }
  if (action === "mkt-append-plugin-step") {
    applyPluginToStudioStep(button.dataset.pluginRef || "", true);
    return true;
  }
  if (action === "mkt-copy-plugin-snippet") {
    const ref = button.dataset.pluginRef || "";
    const plugin = findCatalogPluginByRef(ref) || { name: ref.split("@")[0] || "step", ref };
    const snippet = buildPluginStepJsonSnippet(plugin);
    flashMarketplaceHubCopied(
      `plugin:${pluginRefOf(plugin)}`,
      snippet,
      wwText("Snippet JSON da Step Action copiado.", "Step Action JSON snippet copied.")
    );
    return true;
  }
  return false;
}

function handleMarketplaceHubKeydown(event) {
  const hub = ensureMarketplaceHubState();
  if (!hub.open) return false;

  if (event.key === "Escape") {
    event.preventDefault();
    closeMarketplaceHub();
    return true;
  }

  const tabBtn = event.target && event.target.closest && event.target.closest(".mkt-hub-tab[role='tab']");
  if (tabBtn && ["ArrowLeft", "ArrowRight", "Home", "End"].includes(event.key)) {
    event.preventDefault();
    const order = ["marketplace", "plugins"];
    const cur = order.includes(hub.tab) ? hub.tab : "marketplace";
    const idx = order.indexOf(cur);
    let nextTab = cur;
    if (event.key === "Home") nextTab = order[0];
    else if (event.key === "End") nextTab = order[order.length - 1];
    else {
      const delta = event.key === "ArrowRight" ? 1 : -1;
      nextTab = order[(idx + delta + order.length) % order.length];
    }
    switchMarketplaceHubTab(nextTab);
    return true;
  }

  if (event.key === "Tab") {
    const dialog = document.getElementById("marketplace-hub-dialog");
    if (dialog) {
      const focusables = [...dialog.querySelectorAll(
        'button:not([disabled]):not([tabindex="-1"]), a[href], input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex="0"]'
      )];
      if (focusables.length > 0) {
        const first = focusables[0];
        const last = focusables[focusables.length - 1];
        if (event.shiftKey && document.activeElement === first) {
          event.preventDefault();
          last.focus();
          return true;
        }
        if (!event.shiftKey && document.activeElement === last) {
          event.preventDefault();
          first.focus();
          return true;
        }
      }
    }
  }
  return false;
}
