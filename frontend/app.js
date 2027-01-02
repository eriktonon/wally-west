const state = {
  health: null,
  activeWorkspace: "default",
  workspaces: [{ id: "default", slug: "default", name: "Default Workspace" }],
  workspacesLoaded: false,
  pipelines: [],
  jobs: [],
  runs: null,
  graphs: {},
  error: "",
  formError: "",
  selected: null,
  inspectKey: "",
  focusId: "",
  scrollDetail: false,
  logFilter: "",
  logWrap: true,
  logExpanded: false,
  logCmdsOpen: false,
  runFilter: "all",
  runSearch: "",
  pipeFilter: "all",
  pipeSearch: "",
  studioStepIndex: 0,
  inspectorOpen: true,
  studioJsonOpen: true,
  studioMode: (typeof window !== "undefined" && typeof window.innerWidth === "number" && window.innerWidth < 1520) ? "visual" : "split",
  studioFileMenuOpen: false,
  studioFileMenuScope: "board",
  studioTriggersOpen: false,
  studioStepAdvancedOpen: false,
  studioNeedsFilter: "",
  webhookProvider: "gitlab",
  studioConnectorsStamp: "",
  vaultLoaded: false,
  vaultLoading: false,
  vaultEncryptionMode: "local_dev",
  vaultAdminAuthMode: "none",
  vaultIntegrations: [],
  vaultSecrets: [],
  vaultNotice: "",
  vaultError: "",
  connectorDrafts: {},
  connectorProbes: {},
  connectorBusy: {},
  secretDraft: { name: "", value: "", pipelines: "", branches: "", type: "env", knownHosts: "", showValue: false },
  secretBusy: false,
  vaultNotification: {
    configured: false,
    enabled: true,
    kind: "discord",
    target_host: null,
    url_sha256_prefix: null,
    signing_secret_configured: false,
    signing_secret_sha256_prefix: null,
    events: ["job.failed", "job.waiting_approval"],
    updated_at: null
  },
  notificationDraft: {
    dirty: false,
    kind: "discord",
    enabled: true,
    url: "",
    signing_secret: "",
    clear_signing_secret: false,
    events: ["job.failed", "job.waiting_approval"],
    showUrl: false,
    showSecret: false
  },
  notificationBusy: "",
  notificationProbe: null,
  copiedOpenApi: false,
  adminPanelOpen: false,
  adminTokenShow: false,
  adminTokenDraft: "",
  vaultAuthBlocked: false,
  auditEvents: [],
  auditLoaded: false,
  auditLoading: false,
  auditError: "",
  docsAuthBlocked: false,
  authBootstrapping: true,
  authGateForced: false,
  authSession: null,
  authConnectivity: null,
  authConnectivityBusy: false,
  authStationLoaded: false,
  authStationLoading: false,
  authBusy: "",
  authError: "",
  authNotice: "",
  loginMfaRequired: false,
  loginBearerOpen: false,
  loginGateError: "",
  loginGateNotice: "",
  loginDraft: {
    email: "",
    password: "",
    totp: "",
    showPassword: false,
    bearerToken: "",
    showBearerToken: false
  },
  iamConfig: null,
  iamDraft: {
    dirty: false,
    provider: "none",
    enabled: true,
    required: false,
    display_name: "",
    issuer_url: "",
    audience: "wally-west-api",
    tenant_slug: "default",
    client_id: "",
    client_secret: "",
    clear_client_secret: false,
    jwks_url: "",
    roles_claim: "roles",
    showClientSecret: false
  },
  iamBusy: "",
  iamProbe: null,
  systemUi: {
    loaded: false,
    frontend_enabled: true,
    ui_mode: "standalone",
    locked: false,
    locked_by_env: false,
    source: "default",
    cookie_auth_enabled: true,
    s2s_ready: false,
    s2s_recovery_ready: false,
    cors_origins: [],
    reactivate_curl: "",
    updated_at: null
  },
  headlessDeactivated: false,
  headlessCopiedCurl: false,
  headlessModal: {
    open: false,
    confirmText: "",
    disableCookieAuth: false,
    busy: false,
    error: "",
    copiedCurl: false,
    returnFocusId: "open-headless-modal"
  },
  systemStorage: {
    loaded: false,
    tiered_enabled: false,
    storage_mode: "inline",
    source: "default",
    locked: false,
    locked_by_env: false,
    cold_archive_enabled: true,
    default_pipeline_keep_runs: 20,
    s3_configured: false,
    dets_size_bytes: 0,
    dets_limit_bytes: 2147483648,
    dets_usage_pct: 0,
    total_runs_dispatched: 0,
    stored_pipelines_count: 0,
    stored_runs_count: 0,
    stored_jobs_count: 0,
    inline_log_jobs_count: 0,
    offloaded_log_jobs_count: 0,
    archived_runs_count: 0,
    archived_audit_segments_count: 0,
    updated_at: null,
    recommendation: {
      should_enable: false,
      reasons: [],
      thresholds: {
        recommend_runs: 500,
        recommend_pipelines: 100,
        recommend_dets_bytes: 268435456,
        recommend_dets_mb: 256
      }
    }
  },
  storageDraft: {
    dirty: false,
    cold_archive_enabled: true,
    default_pipeline_keep_runs: 20
  },
  storageBusy: "",
  storageArchiveOpen: false,
  storageArchiveLoaded: false,
  storageArchiveRuns: [],
  storageArchiveError: "",
  pendingFocusStorage: false,
  runners: [],
  runnerBusyId: "",
  runnerError: "",
  runnerNotice: "",
  runnerCopiedField: "",
  runnerModal: {
    open: false,
    name: "",
    tags: "linux, oci",
    slots: 4,
    busy: false,
    error: "",
    created: null,
    showToken: false,
    installTab: "linux",
    returnFocusId: "open-runner-modal"
  },
  runnerEditModal: {
    open: false,
    runnerId: "",
    name: "",
    tags: "",
    state: "active",
    busy: false,
    error: "",
    returnFocusId: ""
  },
  managerTab: "users",
  managerUserSearch: "",
  salusUsers: [],
  salusUsersTotal: 0,
  salusUsersLoaded: false,
  salusUsersLoading: false,
  salusUsersForbidden: false,
  userActionBusyId: "",
  userModal: {
    open: false,
    mode: "create",
    principalId: "",
    displayName: "",
    email: "",
    password: "",
    showPassword: false,
    role: "operator",
    permissions: [
      "wally:pipelines:read",
      "wally:runs:trigger",
      "wally:runs:approve",
      "wally:pipelines:write"
    ],
    busy: false,
    error: "",
    returnFocusId: ""
  },
  mintDraft: {
    grantType: "client_credentials",
    scope: "wally:api wally:pipelines:read wally:pipelines:write wally:runs:trigger",
    audience: "wally-west-api",
    audienceDirty: false,
    clientId: "",
    clientSecret: "",
    subjectToken: "",
    showClientSecret: false,
    showSubjectToken: false
  },
  mintedTokenResult: null,
  mintedTokenReveal: false,
  mintedCopiedKind: "",
  inspectDraft: {
    token: "",
    showToken: false
  },
  introspectResult: null,
  copiedWebhookFor: "",
  copiedAutoWebhookFor: "",
  copiedStudioWebhookKind: "",
  copiedWallyJson: false,
  sreDay2Busy: "",
  activeVaultTarget: null,
  pendingVaultTarget: null,
  docsCatalog: null,
  docsArticlesBySlug: {},
  docsLoading: false,
  docsError: "",
  docsNotFoundSlug: "",
  docsSearch: "",
  docsCollapsedCats: {},
  docsMobileNavOpen: false,
  docsPendingAnchor: "",
  jobLogs: {},
  jobArtifacts: {},
  sseConnected: false,
  logAutoTail: true,
  gateDraft: { actor: "", note: "", busyJobId: "" },
  triggerModal: {
    open: false,
    pipelineId: "",
    pipelineName: "",
    revision: "main",
    envText: "",
    error: "",
    busy: false,
    returnFocusId: "",
    branches: ["main"],
    refsBusy: false,
    refsError: "",
    customRevision: false,
    parameters: [],
    paramValues: {}
  },
  cmdkOpen: false,
  cmdkQuery: "",
  cmdkIndex: 0,
  cmdkReturnFocusId: "",
  gitlabCatalog: {
    open: false,
    provider: "gitlab",
    filePath: ".wally.json",
    busy: false,
    blobBusy: false,
    search: "",
    page: 1,
    nextPage: null,
    totalPages: null,
    total: null,
    items: [],
    badges: {},
    error: "",
    errorCode: "",
    returnFocusId: ""
  },
  marketplaceHub: {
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
  },
  blueprintHydratingSlug: "",
  stepWithNewKey: ""
};

const draft = {
  id: null,
  loadedFor: "",
  missing: false,
  dirty: false,
  name: "",
  branches: "",
  every_seconds: "",
  text: "",
  steps: [],
  bindOrigin: "studio",
  bindProvider: "",
  bindRepo: "",
  bindFilePath: ".wally.json",
  bindRevision: "",
  bindBusy: false,
  wallyJsonState: "",
  parameters: [],
  runs_on: "",
  jsonStyle: "steps",
  extra: {}
};

const UNSAFE_OBJECT_KEYS = new Set(["__proto__", "constructor", "prototype"]);
const PIPELINE_MANAGED_KEYS = new Set(["name", "steps", "jobs", "branches", "every_seconds", "parameters", "inputs", "runs_on"]);
const PIPELINE_READONLY_META_KEYS = new Set([
  "id",
  "inserted_at",
  "created_at",
  "updated_at",
  "schema_version",
  "definition_hash",
  "origin",
  "provider",
  "repo",
  "file_path",
  "last_run",
  "next_fire_at",
  "action"
]);
const PIPELINE_SERVER_NULLABLE_KEYS = new Set([
  "schedule",
  "concurrency",
  "on",
  "keep_runs",
  "keep_days",
  "acl"
]);
const STEP_MANAGED_KEYS = new Set([
  "key",
  "name",
  "commands",
  "run",
  "workdir",
  "when",
  "needs",
  "source",
  "image",
  "network",
  "if",
  "continue_on_error",
  "approval",
  "timeout_seconds",
  "max_log_bytes",
  "paths",
  "cache",
  "uses",
  "with",
  "runs_on"
]);

function cloneJsonValue(value) {
  if (value === null || typeof value !== "object") return value;
  if (Array.isArray(value)) return value.map((item) => cloneJsonValue(item));
  const out = {};
  for (const key of Object.keys(value)) {
    if (UNSAFE_OBJECT_KEYS.has(key)) continue;
    if (value[key] !== undefined) out[key] = cloneJsonValue(value[key]);
  }
  return out;
}

const nav = [
  ["home", wwText("Início", "Home"), "inicio"],
  ["account_tree", wwText("Pipelines", "Pipelines"), "pipelines"],
  ["add_circle", wwText("Nova pipeline", "New pipeline"), "new"],
  ["terminal", wwText("Execuções", "Runs"), "jobs"],
  ["layers", wwText("Fila", "Queue"), "queue"],
  ["extension", wwText("Plugins", "Plugins"), "plugins"],
  ["mcp_ai", wwText("MCP & IA", "MCP & AI"), "mcp"],
  ["hub", wwText("Integrações", "Integrations"), "integracoes"],
  ["history", wwText("Auditoria", "Audit"), "audit"],
  ["shield", wwText("Manager", "Manager"), "auth"],
  ["menu_book", wwText("Documentação", "Documentation"), "docs"]
];

const statusLabel = {
  succeeded: wwText("Concluído", "Succeeded"),
  failed: wwText("Falhou", "Failed"),
  running: wwText("Executando", "Running"),
  queued: wwText("Na fila", "Queued"),
  waiting_approval: wwText("Aguardando aprovação", "Waiting for approval"),
  cancelled: wwText("Cancelado", "Cancelled"),
  skipped: wwText("Pulado", "Skipped"),
  open: wwText("Aberto", "Open"),
  cloned: wwText("Clonado", "Cloned"),
  pending: wwText("Pendente", "Pending"),
  configured: wwText("Configurado", "Configured")
};

function stepKindLabel(kind) {
  if (kind === "fonte") return wwText("fonte", "source");
  if (kind === "imagem") return wwText("imagem", "image");
  if (kind === "gate") return wwText("gate", "gate");
  return wwText("comando", "command");
}

const providerNames = {
  gitlab: "GitLab",
  github: "GitHub",
  azuredevops: "Azure DevOps",
  bitbucket: "Bitbucket"
};

function stripJsonc(rawInput) {
  const src = String(rawInput ?? "").replace(/^\uFEFF/, "");
  const len = src.length;
  let pass1 = "";
  let inStr = false;
  let i = 0;

  while (i < len) {
    const ch = src[i];
    if (inStr) {
      pass1 += ch;
      if (ch === "\\" && i + 1 < len) {
        pass1 += src[i + 1];
        i += 2;
        continue;
      }
      if (ch === "\"") {
        inStr = false;
      }
      i += 1;
      continue;
    }

    if (ch === "\"") {
      inStr = true;
      pass1 += ch;
      i += 1;
      continue;
    }

    if (ch === "/" && src[i + 1] === "/") {
      i += 2;
      while (i < len && src[i] !== "\n" && src[i] !== "\r") {
        i += 1;
      }
      continue;
    }

    if (ch === "/" && src[i + 1] === "*") {
      i += 2;
      let closed = false;
      while (i < len) {
        if (src[i] === "*" && src[i + 1] === "/") {
          i += 2;
          closed = true;
          break;
        }
        if (src[i] === "\n" || src[i] === "\r") {
          pass1 += src[i];
        }
        i += 1;
      }
      if (!closed) {
        throw new SyntaxError("Unclosed block comment in JSONC");
      }
      continue;
    }

    pass1 += ch;
    i += 1;
  }

  let out = "";
  inStr = false;
  i = 0;
  const pLen = pass1.length;

  while (i < pLen) {
    const ch = pass1[i];
    if (inStr) {
      out += ch;
      if (ch === "\\" && i + 1 < pLen) {
        out += pass1[i + 1];
        i += 2;
        continue;
      }
      if (ch === "\"") {
        inStr = false;
      }
      i += 1;
      continue;
    }

    if (ch === "\"") {
      inStr = true;
      out += ch;
      i += 1;
      continue;
    }

    if (ch === ",") {
      let j = i + 1;
      while (j < pLen && (pass1[j] === " " || pass1[j] === "\t" || pass1[j] === "\n" || pass1[j] === "\r")) {
        j += 1;
      }
      if (j < pLen && (pass1[j] === "}" || pass1[j] === "]")) {
        i += 1;
        continue;
      }
    }

    out += ch;
    i += 1;
  }

  return out;
}

function isPlainObject(value) {
  return Boolean(value && typeof value === "object" && !Array.isArray(value));
}

function hasPipelineStepsOrJobsField(doc) {
  if (!isPlainObject(doc)) return false;
  return Array.isArray(doc.steps) || isPlainObject(doc.jobs);
}

function hasNonEmptyPipelineStepsOrJobs(doc) {
  if (!isPlainObject(doc)) return false;
  if (Array.isArray(doc.steps) && doc.steps.length > 0) return true;
  if (isPlainObject(doc.jobs) && Object.keys(doc.jobs).length > 0) return true;
  return false;
}

function unwrapWallyDocument(parsed) {
  if (
    isPlainObject(parsed) &&
    isPlainObject(parsed.pipeline) &&
    hasPipelineStepsOrJobsField(parsed.pipeline)
  ) {
    const inner = { ...parsed.pipeline };
    if (typeof parsed.$schema === "string" && parsed.$schema.trim() && !inner.$schema) {
      inner.$schema = parsed.$schema.trim();
    }
    return inner;
  }
  return parsed;
}

function parseWallyJsonc(rawInput) {
  const cleaned = stripJsonc(rawInput);
  return unwrapWallyDocument(JSON.parse(cleaned));
}

function normalizeManifestFilePath(rawPath) {
  const trimmed = String(rawPath ?? "").trim().replace(/^(?:\.\/+|\/+)/, "");
  return trimmed || ".wally.json";
}

function isGateApproval(value) {
  return value === true || (value !== null && typeof value === "object" && !Array.isArray(value));
}

function gateApprovalValue(value) {
  if (value && typeof value === "object" && !Array.isArray(value)) return value;
  return isGateApproval(value);
}

function readApprovalPolicyFields(value) {
  if (value && typeof value === "object" && !Array.isArray(value)) {
    const roles = Array.isArray(value.roles)
      ? value.roles.map((r) => String(r || "").trim()).filter(Boolean)
      : [];
    const forbid = value.forbid_trigger_author === true;
    const rawTimeout = value.timeout_minutes;
    const timeout = (rawTimeout !== null && rawTimeout !== undefined && rawTimeout !== "")
      ? rawTimeout
      : "";
    const extra = {};
    for (const k of Object.keys(value)) {
      if (UNSAFE_OBJECT_KEYS.has(k) || k === "roles" || k === "forbid_trigger_author" || k === "timeout_minutes") {
        continue;
      }
      if (value[k] !== undefined) extra[k] = cloneJsonValue(value[k]);
    }
    return { isObject: true, roles, forbid_trigger_author: forbid, timeout_minutes: timeout, extra };
  }
  return { isObject: false, roles: [], forbid_trigger_author: false, timeout_minutes: "", extra: {} };
}

function isSingleUserLocalAuthMode() {
  const sess = state.authSession && typeof state.authSession === "object" ? state.authSession : null;
  const authMode = String((sess && sess.auth_mode) || state.vaultAdminAuthMode || "none").toLowerCase();
  const iamProv = String((sess && sess.iam_provider) || (state.iamConfig && state.iamConfig.provider) || "none").toLowerCase();
  const principal = sess && sess.principal && typeof sess.principal === "object" ? sess.principal : null;
  if (principal && (principal.kind === "admin_token" || principal.auth_source === "admin_token")) {
    return true;
  }
  if (!iamProv || iamProv === "none") return true;
  if (["bearer_token", "local_network", "none", "open", "required"].includes(authMode)) return true;
  return false;
}

const SCM_PROVIDER_ORDER = ["gitlab", "github", "azuredevops", "bitbucket"];
const CATALOG_PROVIDERS = ["gitlab", "github"];

function connectorStatusOf(provider) {
  const connectors = (state.health && state.health.connectors) || {};
  const healthStatus = connectors[provider];
  if (healthStatus === "configured" || healthStatus === "open") return healthStatus;
  if (state.vaultLoaded) {
    const known = (state.vaultIntegrations || []).find((item) => item.provider === provider);
    if (known && (known.status === "configured" || known.status === "open")) return known.status;
  }
  return null;
}

function healthConnectorsReady() {
  return Boolean(state.health && state.health.connectors && typeof state.health.connectors === "object");
}

function connectorsStamp() {
  return JSON.stringify((state.health && state.health.connectors) || null);
}

function studioConnectorsNeedHydration() {
  return state.studioConnectorsStamp !== connectorsStamp();
}

function configuredScmProviders() {
  return SCM_PROVIDER_ORDER.filter((key) => connectorStatusOf(key) === "configured");
}

function gitlabCatalogAvailable() {
  return connectorStatusOf("gitlab") === "configured";
}

function githubCatalogAvailable() {
  return connectorStatusOf("github") === "configured";
}

function catalogAvailableFor(provider) {
  if (provider === "gitlab") return gitlabCatalogAvailable();
  if (provider === "github") return githubCatalogAvailable();
  return false;
}

function configuredCatalogProviders() {
  return CATALOG_PROVIDERS.filter((provider) => catalogAvailableFor(provider));
}

function forgeCatalogAvailable() {
  return configuredCatalogProviders().length > 0;
}

function syncWebhookProviderDefault() {
  const configured = configuredScmProviders();
  if (!configured.length) return;
  if (!configured.includes(state.webhookProvider)) {
    state.webhookProvider = configured[0];
  }
}

function webhookProviderSelectHtml() {
  if (!healthConnectorsReady() && !state.vaultLoaded) {
    return `<select id="webhook-provider" aria-label="${wwText("Provedor do webhook", "Webhook provider")}" disabled>
      <option value="">${wwText("Carregando conectores…", "Loading connectors…")}</option>
    </select>`;
  }
  const configured = configuredScmProviders();
  if (!configured.length) {
    return `<select id="webhook-provider" aria-label="${wwText("Provedor do webhook", "Webhook provider")}" disabled>
      <option value="">${wwText("Nenhum provedor configurado", "No provider configured")}</option>
    </select>
    <p class="hint">${wwText("Configure um conector em", "Configure a connector in")} <a href="${navHref("integracoes")}">${wwText("Integrações", "Integrations")}</a> ${wwText("para escolher a fonte do webhook.", "to choose the webhook source.")}</p>`;
  }
  syncWebhookProviderDefault();
  const selected = configured.includes(state.webhookProvider) ? state.webhookProvider : configured[0];
  const opts = configured.map((key) => (
    `<option value="${key}"${selected === key ? " selected" : ""}>${esc(providerNames[key])}</option>`
  )).join("");
  return `<select id="webhook-provider" aria-label="${wwText("Provedor do webhook", "Webhook provider")}">${opts}</select>`;
}

function stepProviderSelectHtml(step) {
  const current = String((step && step.provider) || "");
  const configured = configuredScmProviders();
  const currentOpen = Boolean(current) && !configured.includes(current);
  const staleOpt = currentOpen
    ? `<option value="${esc(current)}" selected disabled>${esc(providerNames[current] || current)} ${wwText("(aberto)", "(open)")}</option>`
    : "";
  const opts = configured.map((key) => (
    `<option value="${key}"${current === key ? " selected" : ""}>${esc(providerNames[key])}</option>`
  )).join("");
  const warning = currentOpen
    ? `<p class="hint" role="status">${esc(providerNames[current] || current)} ${wwText("está aberto nas Integrações. O valor salvo permanece no JSON; escolha um conector configurado ou Sem checkout SCM.", "is open in Integrations. The saved value stays in the JSON; choose a configured connector or No SCM checkout.")}</p>`
    : "";
  return `<select id="step-provider" data-step-field="provider">
            <option value=""${!current ? " selected" : ""}>${wwText("Sem checkout SCM", "No SCM checkout")}</option>
            ${staleOpt}
            ${opts}
          </select>${warning}`;
}

function stepRepoFieldHtml(step, hasProvider) {
  const canBrowse = Boolean(step && step.provider && catalogAvailableFor(step.provider));
  const inputHtml = `<input id="step-repo" type="text" data-step-field="repo" placeholder="${wwText("ex.: equipe/servico", "e.g. team/service")}" value="${esc(step.repo)}" ${hasProvider ? "" : "disabled"} autocomplete="off" />`;
  if (canBrowse) {
    const provLabel = providerNames[step.provider] || step.provider;
    return `<div class="repo-input-row">
      ${inputHtml}
      <button type="button" class="secondary repo-picker" data-action="open-gitlab-catalog" data-provider="${esc(step.provider)}" data-focus-id="open-step-repo-catalog">${wwText(`Catálogo ${provLabel}`, `${provLabel} catalog`)}</button>
    </div>`;
  }
  return inputHtml;
}

let lastHtml = "";
let lastNotice = "";
let seenRuns = null;
let lastRouteHash = "#/pipelines";
let docCodeBlocks = [];

function defaultSteps() {
  return [
    {
      key: "echo",
      name: "Echo",
      commands: "echo wally-a",
      commandsList: ["echo wally-a"],
      runSpec: null,
      runDisplayText: "",
      workdir: "",
      when: null,
      needs: "",
      provider: "",
      repo: "",
      revision: "",
      image: "",
      network: "",
      if: "success",
      continue_on_error: false,
      approval: false,
      timeout_seconds: 60,
      max_log_bytes: 0,
      paths: "",
      cache: null,
      uses: "",
      with: null,
      runs_on: "",
      extra: {}
    },
    {
      key: "after",
      name: wwText("Depois", "After"),
      commands: "echo wally-b",
      commandsList: ["echo wally-b"],
      runSpec: null,
      runDisplayText: "",
      workdir: "",
      when: null,
      needs: "echo",
      provider: "",
      repo: "",
      revision: "",
      image: "",
      network: "",
      if: "success",
      continue_on_error: false,
      approval: false,
      timeout_seconds: 60,
      max_log_bytes: 0,
      paths: "",
      cache: null,
      uses: "",
      with: null,
      runs_on: "",
      extra: {}
    }
  ];
}

function esc(value) {
  return String(value ?? "").replace(/[&<>"']/g, (char) => ({
    "&": "&amp;",
    "<": "&lt;",
    ">": "&gt;",
    '"': "&quot;",
    "'": "&#39;"
  }[char]));
}

function escRegExp(value) {
  return String(value ?? "").replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

function icon(name) {
  const paths = {
    home: '<path d="M3 10.5 12 3l9 7.5" /><path d="M5.5 9.2V20a1 1 0 0 0 1 1h3.5v-5.5h4V21h3.5a1 1 0 0 0 1-1V9.2" />',
    account_tree: '<rect x="3" y="4.5" width="5.5" height="5" rx="1.1" /><rect x="15.5" y="4.5" width="5.5" height="5" rx="1.1" /><rect x="15.5" y="14.5" width="5.5" height="5" rx="1.1" /><path d="M8.5 7h7M11.8 7v10h3.7" />',
    add_circle: '<circle cx="12" cy="12" r="8.8" /><path d="M12 8.2v7.6M8.2 12h7.6" />',
    terminal: '<rect x="3" y="4.5" width="18" height="15" rx="2.2" /><path d="m7.2 9.5 3.3 2.7-3.3 2.7M12.5 15h4.2" />',
    layers: '<path d="M12 3.8 3.5 8.3 12 12.8l8.5-4.5L12 3.8Z" /><path d="m3.5 12.6 8.5 4.5 8.5-4.5M3.5 16.7l8.5 4.5 8.5-4.5" />',
    extension: '<path d="M9.8 4.2a1.8 1.8 0 1 1 3.6 0v1.3h3.3A1.5 1.5 0 0 1 18.2 7v3.3h1.3a1.8 1.8 0 1 1 0 3.6h-1.3v3.3a1.5 1.5 0 0 1-1.5 1.5h-3.3v-1.2a1.8 1.8 0 1 0-3.6 0v1.2H6.5A1.5 1.5 0 0 1 5 17.2v-3.3h1.2a1.8 1.8 0 1 0 0-3.6H5V7a1.5 1.5 0 0 1 1.5-1.5h3.3V4.2Z" />',
    mcp_ai: '<rect x="3.5" y="4.5" width="17" height="15" rx="2.4" /><path d="m7.2 9.8 2.6 2.2-2.6 2.2M11.6 14.2h3.2" /><circle cx="16.8" cy="8.6" r="1.3" /><path d="M15.5 8.6h-2.1" />',
    hub: '<circle cx="12" cy="12" r="2.8" /><circle cx="5.2" cy="6.2" r="1.9" /><circle cx="18.8" cy="6.2" r="1.9" /><circle cx="5.2" cy="17.8" r="1.9" /><circle cx="18.8" cy="17.8" r="1.9" /><path d="M6.7 7.5 9.8 10.1M17.3 7.5l-3.1 2.6M6.7 16.5l3.1-2.6M17.3 16.5l-3.1-2.6" />',
    history: '<circle cx="12" cy="12" r="8.2" /><path d="M12 7.4V12l3.2 2" /><path d="M4.6 8.2 3.4 12h3.4" />',
    shield: '<path d="M12 2.8 4.5 5.8v5.6c0 4.8 3.2 8.9 7.5 10.1 4.3-1.2 7.5-5.3 7.5-10.1V5.8L12 2.8Z" /><path d="m9.2 12.1 2 2 3.8-4" />',
    users: '<circle cx="9.2" cy="8.2" r="3.2" /><path d="M3.5 19.2c0-3.1 2.5-5.4 5.7-5.4s5.7 2.3 5.7 5.4" /><circle cx="17.2" cy="9.2" r="2.4" /><path d="M16.5 14.3c2.4.3 4.2 2.1 4.2 4.9" />',
    key: '<circle cx="8" cy="15" r="3.8" /><path d="m10.8 12.2 8.4-8.4M16 7l2.5 2.5M18.4 4.6 20.6 6.8" />',
    logout: '<path d="M10 4H5.5A1.5 1.5 0 0 0 4 5.5v13A1.5 1.5 0 0 0 5.5 20H10" /><path d="M15 16l4.5-4L15 8M9.5 12h9.8" />',
    menu_book: '<path d="M2.5 5.5A2.5 2.5 0 0 1 5 3h5.2a2.2 2.2 0 0 1 1.8.95A2.2 2.2 0 0 1 13.8 3H19a2.5 2.5 0 0 1 2.5 2.5v12.2a.8.8 0 0 1-.8.8H14a2 2 0 0 0-2 1.5 2 2 0 0 0-2-1.5H3.3a.8.8 0 0 1-.8-.8V5.5Z" /><path d="M12 4.2v15.3M6 8h3.5M6 11.5h3.5M14.5 8H18M14.5 11.5H18" />',
    add: '<path d="M12 5.2v13.6M5.2 12h13.6" />'
  };
  const body = paths[name] || '<circle cx="12" cy="12" r="7.5" /><circle cx="12" cy="12" r="1.8" />';
  return `<svg class="material-symbols-outlined" viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">${body}</svg>`;
}

function brandEmblemSvg(size = 34, uid = "mark") {
  const safeId = String(uid || "mark").replace(/[^a-zA-Z0-9_-]/g, "");
  const elixirGrad = `ww-elixir-${safeId}`;
  const boltGrad = `ww-bolt-${safeId}`;
  const flaskClip = `ww-flask-clip-${safeId}`;
  return `<svg class="brand-emblem" viewBox="0 0 40 40" width="${size}" height="${size}" aria-hidden="true" focusable="false">
    <defs>
      <linearGradient id="${elixirGrad}" x1="0" y1="1" x2="0.15" y2="0">
        <stop offset="0%" stop-color="#7E22CE" />
        <stop offset="50%" stop-color="#C026D3" />
        <stop offset="100%" stop-color="#E11D48" />
      </linearGradient>
      <linearGradient id="${boltGrad}" x1="0.85" y1="0" x2="0.15" y2="1">
        <stop offset="0%" stop-color="#FEF9C3" />
        <stop offset="52%" stop-color="#FBBF24" />
        <stop offset="100%" stop-color="#F59E0B" />
      </linearGradient>
      <clipPath id="${flaskClip}">
        <path d="M16.2 10.2V15.4L8.0 29.1C7.1 30.6 7.9 32.7 9.7 33.5L13.3 35.0H26.7L30.3 33.5C32.1 32.7 32.9 30.6 32.0 29.1L23.8 15.4V10.2Z" />
      </clipPath>
    </defs>
    <path class="ww-spark ww-spark-l" d="M9.6 15.2C7.4 13.0 7.7 9.1 10.7 7.3" fill="none" stroke="#FBBF24" stroke-width="1.35" stroke-linecap="round" />
    <path class="ww-spark ww-spark-r" d="M30.5 16.4C32.8 14.3 33.0 10.4 30.2 8.2" fill="none" stroke="#FB7185" stroke-width="1.35" stroke-linecap="round" />
    <path d="M16.2 10.2V15.4L8.0 29.1C7.1 30.6 7.9 32.7 9.7 33.5L13.3 35.0H26.7L30.3 33.5C32.1 32.7 32.9 30.6 32.0 29.1L23.8 15.4V10.2Z" fill="#180D24" />
    <g clip-path="url(#${flaskClip})">
      <g class="ww-meniscus">
        <path d="M6.0 22.8C13.0 21.5 19.8 23.9 28.0 22.5L34.0 22.6V36.2H6.0Z" fill="url(#${elixirGrad})" />
        <path d="M7.6 22.8C13.6 21.6 20.1 23.8 28.4 22.5" fill="none" stroke="#FBBF24" stroke-width="1.45" stroke-linecap="round" />
      </g>
      <circle class="ww-bubble b1" cx="13.8" cy="30.4" r="1.22" fill="#FDE68A" />
      <circle class="ww-bubble b2" cx="18.3" cy="28.6" r="0.92" fill="#FEF08A" />
      <circle class="ww-bubble b3" cx="23.6" cy="30.8" r="1.15" fill="#FDE68A" />
      <circle class="ww-bubble b4" cx="26.4" cy="28.9" r="0.82" fill="#FBCFE8" />
      <circle class="ww-fizz f1" cx="17.8" cy="20.4" r="0.76" fill="#FEF08A" />
      <circle class="ww-fizz f2" cx="21.8" cy="19.2" r="0.66" fill="#FDE68A" />
    </g>
    <path d="M14.5 18.4L10.4 25.4" fill="none" stroke="#F3E8FF" stroke-width="1.05" stroke-linecap="round" opacity="0.44" />
    <path d="M16.2 10.2V15.4L8.0 29.1C7.1 30.6 7.9 32.7 9.7 33.5L13.3 35.0H26.7L30.3 33.5C32.1 32.7 32.9 30.6 32.0 29.1L23.8 15.4V10.2" fill="none" stroke="#F3E8FF" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" />
    <path d="M14.2 10.2H17.3M22.9 10.2H25.8" fill="none" stroke="#F3E8FF" stroke-width="1.6" stroke-linecap="round" />
    <g class="ww-bolt-wrap">
      <path class="ww-bolt-core" d="M28.2 2.2L17.8 13.7H22.5L14.8 22.4H19.3L14.5 31.3L24.4 20.0H19.7L27.8 11.3H23.1Z" fill="url(#${boltGrad})" stroke="#BE123C" stroke-width="1.18" stroke-linejoin="round" />
      <path class="ww-bolt-arc" d="M15.7 29.1L19.8 21.6H16.2L23.0 13.1H19.4L27.2 3.8" fill="none" stroke="#FFFBEB" stroke-width="1.12" stroke-linecap="round" stroke-linejoin="round" />
    </g>
  </svg>`;
}

function statusGlyph(status) {
  const paths = {
    succeeded: '<path d="M3.2 8.3 6.4 11.4 12.8 4.6" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>',
    failed: '<path d="M4.2 4.2 11.8 11.8M11.8 4.2 4.2 11.8" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/>',
    running: '<path d="M8 2.4a5.6 5.6 0 1 1-2.2 10.8" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"/><path d="M8 4.8v3.4l2.1 1.2" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"/>',
    queued: '<circle cx="8" cy="8" r="5.2" fill="none" stroke="currentColor" stroke-width="1.6"/><path d="M8 4.8v3.3l2 1.2" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/>',
    waiting_approval: '<path d="M8 2.1 9.7 5.7l3.9.5-2.9 2.7.8 3.8L8 10.8 4.5 12.7l.8-3.8L2.4 6.2l3.9-.5Z" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linejoin="round"/>',
    cancelled: '<circle cx="8" cy="8" r="5.2" fill="none" stroke="currentColor" stroke-width="1.6"/><path d="M5.2 5.2 10.8 10.8" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/>',
    skipped: '<path d="M3.2 4.3 8.1 8l-4.9 3.7V4.3Zm5.1 0L13.2 8l-4.9 3.7V4.3Z" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linejoin="round"/>',
    pending: '<circle cx="8" cy="8" r="5.2" fill="none" stroke="currentColor" stroke-width="1.6"/><path d="M8 4.6V8.2" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/>',
    open: '<circle cx="8" cy="8" r="5.2" fill="none" stroke="currentColor" stroke-width="1.6"/>',
    cloned: '<path d="M3.2 8.3 6.4 11.4 12.8 4.6" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>',
    configured: '<path d="M3.2 8.3 6.4 11.4 12.8 4.6" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>',
    none: '<path d="M3.5 8h9" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/>',
    unknown: '<circle cx="8" cy="8" r="5.2" fill="none" stroke="currentColor" stroke-width="1.6"/><path d="M8 5.2v3.2M8 11.1h.01" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/>'
  };
  const path = paths[status] || paths.unknown;
  return `<svg class="ico" viewBox="0 0 16 16" width="16" height="16" aria-hidden="true" focusable="false">${path}</svg>`;
}

function toneKey(status) {
  const known = [
    "succeeded",
    "failed",
    "running",
    "queued",
    "waiting_approval",
    "cancelled",
    "skipped",
    "open",
    "cloned",
    "pending",
    "configured"
  ];
  if (!status) return "none";
  return known.includes(status) ? status : "unknown";
}

function pill(status) {
  const key = toneKey(status);
  const label = statusLabel[status] || (status ? esc(status) : "—");
  return `<span class="pill pill-${key}">${statusGlyph(key)}<span class="pill-text">${label}</span></span>`;
}

function connectorLabel(name, status) {
  const known = state.vaultIntegrations.find((item) => item.provider === name);
  const src = known ? (known.token_source || known.webhook_secret_source || "") : "";
  const isConfigured = status === "configured" || Boolean(known && known.status === "configured");
  let cls = "";
  let stateName = wwText("aberto", "open");
  if (isConfigured) {
    if (src === "env") {
      cls = "env";
      stateName = "ENV";
    } else {
      cls = "on";
      stateName = wwText("conectado", "connected");
    }
  }
  const label = providerNames[name] || name;
  return `<a class="connector-pill${cls ? ` ${cls}` : ""}" href="${navHref("integracoes")}" data-open-provider="${esc(name)}" data-focus-id="rail-conn-${esc(name)}" title="${wwText("Configurar", "Configure")} ${esc(label)} ${wwText("em Integrações", "in Integrations")}">${esc(label)}: ${esc(stateName)}</a>`;
}

function pipelineNameOf(pipelineId) {
  if (!pipelineId) return "Pipeline";
  const found = state.pipelines.find((item) => item.id === pipelineId);
  return (found && found.name) || pipelineId;
}

function announce(message) {
  const node = document.getElementById("avisos");
  if (!node || !message || message === lastNotice) return;
  lastNotice = message;
  node.textContent = "";
  window.setTimeout(() => {
    node.textContent = message;
  }, 30);
}

function noteRuns(runs) {
  const snap = runs.map((run) => `${run.id}:${run.status}`).join("|");
  if (seenRuns === null) {
    seenRuns = snap;
    return;
  }
  if (seenRuns === snap) return;
  const prev = new Map(seenRuns.split("|").filter(Boolean).map((item) => {
    const split = item.indexOf(":");
    return [item.slice(0, split), item.slice(split + 1)];
  }));
  seenRuns = snap;
  const changed = runs.find((run) => prev.has(run.id) && prev.get(run.id) !== run.status);
  if (!changed) return;
  const name = changed.pipeline_name || changed.pipeline_id || wwText("Disparo", "Run");
  announce(`${name}: ${statusLabel[changed.status] || changed.status}.`);
}

function getAdminToken() {
  try {
    return window.sessionStorage.getItem("wally_admin_token") || "";
  } catch (_err) {
    return "";
  }
}

function writeStoredAdminToken(token) {
  try {
    const clean = String(token || "").trim();
    if (clean) window.sessionStorage.setItem("wally_admin_token", clean);
    else window.sessionStorage.removeItem("wally_admin_token");
  } catch (_err) {
    // Ignore storage failures in restricted contexts
  }
}

function setAdminToken(token, shouldRestartSse = true) {
  writeStoredAdminToken(token);
  if (shouldRestartSse && !state.authBootstrapping && !isAuthGateActive()) {
    restartEventsStream();
  }
}

const WORKSPACE_STORAGE_KEY = "wally_workspace";
const WORKSPACE_SLUG_RE = /^[a-z0-9][a-z0-9-]{0,47}$/;

function normalizeWorkspaceSlug(raw) {
  const clean = String(raw || "").trim();
  return WORKSPACE_SLUG_RE.test(clean) ? clean : "default";
}

function getActiveWorkspace() {
  try {
    const saved = window.sessionStorage.getItem(WORKSPACE_STORAGE_KEY);
    return normalizeWorkspaceSlug(saved || state.activeWorkspace || "default");
  } catch (_err) {
    return normalizeWorkspaceSlug(state.activeWorkspace || "default");
  }
}

function writeStoredWorkspace(slug) {
  const clean = normalizeWorkspaceSlug(slug);
  state.activeWorkspace = clean;
  try {
    window.sessionStorage.setItem(WORKSPACE_STORAGE_KEY, clean);
  } catch (_err) {
    // Ignore storage failures in restricted contexts
  }
  try {
    if (
      typeof document !== "undefined" &&
      document.documentElement &&
      typeof document.documentElement.setAttribute === "function"
    ) {
      document.documentElement.setAttribute("data-workspace", clean);
    }
  } catch (_err) {
    // Ignore DOM attribute sync errors in headless contexts
  }
  return clean;
}

function effectiveWorkspacesList() {
  const raw = Array.isArray(state.workspaces) && state.workspaces.length > 0
    ? state.workspaces
    : [{ id: "default", slug: "default", name: "Default Workspace" }];
  const seen = new Set();
  const list = [];
  raw.forEach((item) => {
    const slug = normalizeWorkspaceSlug(item && (item.slug || item.id));
    if (!seen.has(slug)) {
      seen.add(slug);
      list.push({ ...(item || {}), id: slug, slug });
    }
  });
  if (!seen.has("default")) {
    list.unshift({ id: "default", slug: "default", name: "Default Workspace" });
    seen.add("default");
  }
  const active = getActiveWorkspace();
  if (!seen.has(active)) {
    list.push({ id: active, slug: active, name: active });
  }
  return list;
}

function authHeaders(extra) {
  const headers = { ...(extra || {}) };
  const adminToken = getAdminToken();
  if (adminToken && !headers.Authorization && !headers.authorization) {
    headers.Authorization = `Bearer ${adminToken}`;
  }
  const activeWs = getActiveWorkspace();
  if (
    activeWs &&
    activeWs !== "default" &&
    !headers["X-Wally-Workspace"] &&
    !headers["x-wally-workspace"]
  ) {
    headers["X-Wally-Workspace"] = activeWs;
  }
  return headers;
}

function isAuthGateActive() {
  if (state.authGateForced) return true;
  if (state.authSession && state.authSession.auth_required && !state.authSession.authenticated) {
    return true;
  }
  return false;
}

function effectiveAuthCapabilities(sess) {
  const s = sess && typeof sess === "object" ? sess : {};
  const rawCaps = s.capabilities && typeof s.capabilities === "object" ? s.capabilities : null;
  const provider = s.iam_provider || (s.salus_configured === true ? "salus" : "none");
  const isSalus = provider === "salus";
  const isOidc = provider === "oidc";
  if (rawCaps) {
    return {
      login_form: Boolean(rawCaps.login_form),
      bearer_input: rawCaps.bearer_input !== false,
      oidc_jwks: Boolean(rawCaps.oidc_jwks),
      users_crud: Boolean(rawCaps.users_crud),
      token_mint: Boolean(rawCaps.token_mint),
      token_introspect: Boolean(rawCaps.token_introspect),
      probes: Boolean(rawCaps.probes),
      pqc_transport: Boolean(rawCaps.pqc_transport)
    };
  }
  return {
    login_form: isSalus,
    bearer_input: true,
    oidc_jwks: isSalus || isOidc,
    users_crud: isSalus,
    token_mint: isSalus,
    token_introspect: isSalus,
    probes: isSalus || isOidc,
    pqc_transport: isSalus
  };
}

let authRevalidatePromise = null;

async function fetchAuthSession() {
  const res = await fetch("/api/v1/auth/session", {
    method: "GET",
    credentials: "same-origin",
    headers: authHeaders({ Accept: "application/json" })
  });
  if (res.status === 401) {
    let parsed = null;
    try {
      parsed = await res.json();
    } catch (_err) {
      parsed = null;
    }
    const fallback = {
      authenticated: false,
      auth_required: true,
      auth_mode: "required",
      auth_method: null,
      iam_provider: (parsed && parsed.iam_provider) || "none",
      iam_source: (parsed && parsed.iam_source) || "none",
      iam_display_name: (parsed && parsed.iam_display_name) || "",
      iam_issuer: (parsed && parsed.iam_issuer) || null,
      iam_audience: (parsed && parsed.iam_audience) || "wally-west-api",
      iam_required: true,
      salus_configured: Boolean(parsed && parsed.salus_configured === true),
      salus_required: Boolean(parsed && parsed.salus_required === true),
      salus_issuer: (parsed && parsed.salus_issuer) || null,
      salus_base_url: (parsed && parsed.salus_base_url) || null,
      salus_tenant_slug: (parsed && parsed.salus_tenant_slug) || "default",
      salus_audience: (parsed && parsed.salus_audience) || "wally-west-api",
      salus_client_id: (parsed && parsed.salus_client_id) || null,
      s2s_client_configured: Boolean(parsed && parsed.s2s_client_configured),
      admin_token_configured: Boolean(parsed && parsed.admin_token_configured),
      pqc_suites_supported: Array.isArray(parsed && parsed.pqc_suites_supported) ? parsed.pqc_suites_supported : [],
      capabilities: (parsed && parsed.capabilities) || {
        login_form: false,
        bearer_input: true,
        oidc_jwks: false,
        users_crud: false,
        token_mint: false,
        token_introspect: false,
        probes: false,
        pqc_transport: false
      },
      principal: null
    };
    state.authSession = fallback;
    return fallback;
  }
  if (!res.ok) {
    throw new Error(`auth_session_http_${res.status}`);
  }
  const data = await res.json();
  if (data && typeof data === "object") {
    state.authSession = data;
    const nextAud = data.iam_audience || data.salus_audience;
    if (nextAud && !state.mintDraft.audienceDirty) {
      state.mintDraft.audience = nextAud;
    }
  }
  return state.authSession;
}

function enterAuthGate(notice = "") {
  state.authGateForced = true;
  state.authBootstrapping = false;
  state.cmdkOpen = false;
  state.triggerModal.open = false;
  if (state.userModal) state.userModal.open = false;
  if (state.gitlabCatalog) state.gitlabCatalog.open = false;
  state.error = "";
  state.vaultError = "";
  state.docsError = "";
  if (notice) {
    state.loginGateNotice = notice;
  }
  stopEventsStream();
  stopFallbackPollTimer();
  render();
}

async function revalidateAuthGateOn401() {
  if (authRevalidatePromise) return authRevalidatePromise;
  authRevalidatePromise = (async () => {
    try {
      const session = await fetchAuthSession();
      if (session && session.auth_required && !session.authenticated) {
        enterAuthGate();
        return true;
      }
      return false;
    } catch (_err) {
      return false;
    } finally {
      authRevalidatePromise = null;
    }
  })();
  return authRevalidatePromise;
}

function humanApiErrorFallback(code) {
  const map = {
    GITOPS_READONLY: wwText(
      "Esta pipeline está vinculada ao modo GitOps (origin=git) e não aceita gravação direta pelo Studio. Converta para origin=studio com 1 clique no banner acima ou atualize o manifesto no repositório.",
      "This pipeline is bound in GitOps mode (origin=git) and blocks direct Studio saves. Switch to origin=studio in 1 click from the banner above or update the manifest in Git."
    ),
    BIND_CONFLICT: wwText(
      "Já existe outra pipeline vinculada a este mesmo provedor, repositório e caminho de manifesto (file_path).",
      "Another pipeline is already bound to this same provider, repository and manifest file_path."
    ),
    INVALID_BIND: wwText(
      "Parâmetros de vínculo inválidos. Para origin=git, informe provedor, repositório (owner/repo) e caminho válido de manifesto.",
      "Invalid binding parameters. For origin=git, provide a valid provider, repository (owner/repo) and manifest file_path."
    ),
    INVALID_FILE_PATH: wwText(
      "Caminho de manifesto inválido. Use um caminho relativo terminando em .wally.json (ex.: .wally.json ou apps/api/.wally.json).",
      "Invalid manifest file_path. Use a relative path ending in .wally.json (e.g. .wally.json or apps/api/.wally.json)."
    ),
    PIPELINE_BUSY: wwText(
      "A pipeline possui execuções ativas na fila ou em andamento. Cancele ou aguarde o término antes de prosseguir.",
      "The pipeline has active runs queued or running. Cancel or wait for them to finish before continuing."
    ),
    FORBID_TRIGGER_AUTHOR: wwText(
      "Segregação de Funções (SoD): o autor que disparou esta execução não pode aprovar o próprio gate.",
      "Segregation of Duties (SoD): the author who triggered this run cannot approve their own gate."
    ),
    SOD_FORBIDDEN: wwText(
      "Segregação de Funções (SoD): o autor do disparo está impedido pela política forbid_trigger_author.",
      "Segregation of Duties (SoD): the trigger author is blocked by the forbid_trigger_author policy."
    ),
    APPROVAL_FORBIDDEN: wwText(
      "Sua sessão atual não atende aos papéis exigidos (roles) ou à regra SoD deste gate de aprovação.",
      "Your current session does not satisfy the required roles or SoD policy for this approval gate."
    ),
    NOT_APPROVABLE: wwText(
      "Este job não está mais aguardando aprovação manual (pode ter expirado ou já ter sido deliberado).",
      "This job is no longer waiting for manual approval (it may have expired or already been decided)."
    ),
    INVALID_APPROVAL: wwText(
      "Política de gate inválida. Verifique roles permitidas, forbid_trigger_author booleano e timeout_minutes (1 a 10080).",
      "Invalid approval gate policy. Check allowed roles, boolean forbid_trigger_author and timeout_minutes (1 to 10080)."
    ),
    DAG_CYCLE_DETECTED: wwText(
      "Ciclo detectado nas dependências (needs) do grafo DAG.",
      "Cycle detected in the DAG step dependencies (needs)."
    ),
    DAG_UNKNOWN_DEPENDENCY: wwText(
      "Um step referencia uma dependência (needs) inexistente na pipeline.",
      "A step references an unknown dependency (needs) in the pipeline."
    ),
    CONNECTOR_NOT_CONFIGURED: wwText(
      "Conector SCM não configurado. Cadastre URL base e token em Integrações (#/integracoes).",
      "SCM connector is not configured. Save the base URL and token in Integrations (#/integracoes)."
    ),
    TOKEN_SCOPE_INSUFFICIENT: wwText(
      "O token do conector SCM não possui permissão de leitura suficiente para listar repositórios ou ler o manifesto.",
      "The SCM connector token lacks sufficient read scope to list repositories or read the manifest."
    ),
    SSRF_BLOCKED_HOST: wwText(
      "O endereço informado foi bloqueado pela política de proteção anti-SSRF do motor.",
      "The target host was blocked by the engine anti-SSRF policy."
    ),
    MASTER_KEY_REQUIRED: wwText(
      "Defina WALLY_MASTER_KEY (32 bytes / 64 hex) no ambiente do nó antes de executar o Rekey do cofre.",
      "Set WALLY_MASTER_KEY (32 bytes / 64 hex) in the node environment before rekeying the vault."
    ),
    WALLY_MASTER_KEY_MISSING: wwText(
      "WALLY_MASTER_KEY não está configurada neste nó. Configure a chave mestra antes de recifrar o cofre.",
      "WALLY_MASTER_KEY is not configured on this node. Configure the master key before rekeying the vault."
    ),
    PIPELINE_FILE_MISSING: wwText(
      "O manifesto .wally.json ainda não foi encontrado na branch padrão do repositório vinculado. Exporte ou copie a definição, faça commit/push no Git e sincronize novamente.",
      "The .wally.json manifest was not found yet on the default branch of the bound repository. Export or copy the definition, commit/push it to Git and sync again."
    ),
    PIPELINE_FILE_INVALID: wwText(
      "O manifesto .wally.json no repositório remoto contém JSON inválido ou schema incompatível.",
      "The remote .wally.json manifest contains invalid JSON or an incompatible schema."
    ),
    PIPELINE_FILE_TOO_LARGE: wwText(
      "O manifesto .wally.json remoto excede o tamanho máximo permitido pelo motor.",
      "The remote .wally.json manifest exceeds the maximum size allowed by the engine."
    ),
    WORKSPACE_QUOTA_EXCEEDED: wwText(
      "A cota mensal de minutos de computação deste workspace foi atingida.",
      "The monthly compute minutes quota for this workspace has been reached."
    ),
    CANNOT_DELETE_DEFAULT_WORKSPACE: wwText(
      "O workspace padrão 'default' é reservado e não pode ser removido.",
      "The 'default' workspace is reserved and cannot be deleted."
    ),
    ENVIRONMENT_FROZEN: wwText(
      "Este ambiente de deploy está em janela de congelamento (freeze/lock) ativa.",
      "This deployment environment is currently under an active freeze/lock window."
    ),
    ENVIRONMENT_BRANCH_FORBIDDEN: wwText(
      "A branch ou tag deste disparo não está autorizada pela política allowed_branches do ambiente.",
      "The trigger branch or tag is not permitted by this environment's allowed_branches policy."
    ),
    ENVIRONMENT_COOLDOWN_ACTIVE: wwText(
      "Janela de cooldown pós-deploy ainda ativa neste ambiente protegido.",
      "Post-deployment cooldown window is still active for this protected environment."
    )
  };
  return map[code] || "";
}

function formatApiErrorMessage(status, body) {
  if (!body || typeof body !== "object") return `http_${status}`;
  const rawCode = typeof body.error === "string" ? body.error.trim() : "";
  const rawDetail = typeof body.detail === "string" && body.detail.trim()
    ? body.detail.trim()
    : (typeof body.message === "string" && body.message.trim() ? body.message.trim() : "");

  if (rawDetail && rawCode && rawDetail !== rawCode) {
    return rawDetail.includes(rawCode) ? rawDetail : `${rawDetail} [${rawCode}]`;
  }
  if (rawDetail) return rawDetail;
  if (rawCode) {
    const human = humanApiErrorFallback(rawCode);
    if (human) return `${human} [${rawCode}]`;
    return rawCode;
  }
  return `http_${status}`;
}

async function api(path, options) {
  const opts = options ? { ...options } : {};
  opts.credentials = opts.credentials || "same-origin";
  opts.headers = authHeaders(opts.headers);
  const response = await fetch(path, opts);
  const text = await response.text();
  let body = null;
  if (text) {
    try {
      body = JSON.parse(text);
    } catch (_err) {
      body = { error: text };
    }
  }
  if (!response.ok) {
    const msg = formatApiErrorMessage(response.status, body);
    const error = new Error(msg);
    error.status = response.status;
    error.code = body && body.error;
    error.detail = body && (body.detail || body.message || "");
    error.body = body;
    if (response.status === 401 && !/^\/api\/v1\/auth\//.test(String(path || ""))) {
      const gated = await revalidateAuthGateOn401();
      if (gated) {
        error.handledByAuthGate = true;
      } else {
        state.adminPanelOpen = true;
      }
    }
    throw error;
  }
  return body;
}

async function apiFetch(path, options) {
  return api(path, options);
}

async function loadWorkspaces() {
  try {
    const res = await apiFetch("/api/v1/workspaces");
    const rawList = Array.isArray(res && res.data)
      ? res.data
      : (Array.isArray(res && res.workspaces) ? res.workspaces : (Array.isArray(res) ? res : null));
    if (Array.isArray(rawList) && rawList.length > 0) {
      const seen = new Set();
      const normalized = [];
      rawList.forEach((item) => {
        const slug = normalizeWorkspaceSlug(item && (item.slug || item.id));
        if (!seen.has(slug)) {
          seen.add(slug);
          normalized.push({ ...(item || {}), id: slug, slug });
        }
      });
      if (!seen.has("default")) {
        normalized.unshift({ id: "default", slug: "default", name: "Default Workspace" });
      }
      state.workspaces = normalized;
      state.workspacesLoaded = true;
    }
  } catch (_err) {
    // Graceful fallback to ["default"] when endpoint is unavailable or restricted
  }
  return effectiveWorkspacesList();
}

async function setActiveWorkspace(nextSlug, shouldReload = true) {
  const clean = normalizeWorkspaceSlug(nextSlug);
  const prev = getActiveWorkspace();
  writeStoredWorkspace(clean);
  state.focusId = "wally-workspace-select";
  if (clean !== prev) {
    state.vaultLoaded = false;
    state.auditLoaded = false;
    announce(wwText(`Workspace ativo: ${clean}.`, `Active workspace: ${clean}.`));
    if (shouldReload && !state.authBootstrapping && !isAuthGateActive()) {
      restartEventsStream();
      await refresh();
      return clean;
    }
  }
  render();
  return clean;
}

function mergeLightJobsPreservingInlineLog(incomingJobs) {
  const prevById = new Map((state.jobs || []).map((j) => [j.id, j]));
  return (incomingJobs || []).map((job) => {
    const prev = prevById.get(job.id);
    if (typeof job.log !== "string" && prev && typeof prev.log === "string") {
      return { ...job, log: prev.log };
    }
    return job;
  });
}

function effectiveRunnersList() {
  if (Array.isArray(state.runners) && state.runners.length > 0) {
    return state.runners;
  }
  const health = state.health;
  if (!health) return [];
  const totalSlots = Number(health.fleet_slots ?? health.scheduler_slots) || 0;
  if (totalSlots < 1) return [];
  const runningCount = (state.jobs || []).filter((j) => j.status === "running" && !j.superseded).length;
  const busySlots = Math.min(totalSlots, Math.max(0, Number(health.fleet_busy_slots ?? runningCount) || 0));
  const oci = activeOciRuntimeName();
  const synthTags = ["local"];
  if (oci) {
    synthTags.push("oci");
    if (!synthTags.includes(oci)) synthTags.push(oci);
  } else {
    synthTags.push("shell");
  }
  return [{
    id: "embedded-local",
    name: "wally-embedded",
    kind: "embedded",
    status: "online",
    state: "active",
    tags: synthTags,
    slots: totalSlots,
    busy_slots: busySlots,
    hostname: "local-node",
    oci_runtime: oci || "sh local",
    version: health.version || "",
    token_sha256_prefix: null,
    last_heartbeat_at: null
  }];
}

function knownRunnerTags() {
  const seen = new Set();
  effectiveRunnersList().forEach((r) => {
    (Array.isArray(r.tags) ? r.tags : []).forEach((tag) => {
      const clean = String(tag || "").trim();
      if (clean) seen.add(clean);
    });
  });
  return [...seen];
}

function matchingOnlineRunnersForTags(requiredTags) {
  const req = (Array.isArray(requiredTags) ? requiredTags : []).map((t) => String(t || "").trim()).filter(Boolean);
  return effectiveRunnersList().filter((r) => {
    const st = String(r.status || "online").toLowerCase();
    const op = String(r.state || "active").toLowerCase();
    if (st === "offline" || st === "draining" || op === "draining") return false;
    if (!req.length) return true;
    const rTags = new Set((Array.isArray(r.tags) ? r.tags : []).map((t) => String(t || "").trim()));
    return req.every((tag) => rTags.has(tag));
  });
}

async function loadRunners() {
  try {
    const res = await api("/api/v1/runners");
    if (res && Array.isArray(res.data)) {
      state.runners = res.data;
    }
  } catch (_err) {
    // Graceful fallback via effectiveRunnersList()
  }
  return state.runners;
}

async function loadAll() {
  const [health, pipelines, jobs, runs, runnersRes] = await Promise.all([
    api("/health"),
    api("/api/v1/pipelines"),
    api("/api/v1/jobs?include_log=false"),
    api("/api/v1/runs"),
    api("/api/v1/runners").catch(() => null),
    loadWorkspaces()
  ]);
  state.health = health;
  syncWebhookProviderDefault();
  state.pipelines = pipelines.data || [];
  state.jobs = mergeLightJobsPreservingInlineLog(jobs.data || []);
  state.runs = runs.data || [];
  if (runnersRes && Array.isArray(runnersRes.data)) {
    state.runners = runnersRes.data;
  }
  state.error = "";
  keepSelection();
  hydrateSelectedJobSidecars();
}

const load = loadAll;

/* --- Real-Time SSE Stream, Incremental Job Logs & Artifact Hydration (F1 & F2) --- */

let sseAbort = null;
let sseReconnectTimer = null;
let sseRetryStep = 0;
let sseLoadThrottleTimer = null;
let sseLoadPending = false;
let logSelectionDirty = false;
let logFilterTimer = null;
let fallbackPollTimer = null;

function isDemoHash() {
  return /^#\/demo(?:\/|$)/i.test(String(location.hash || ""));
}

function searchIconSvg(size = 14) {
  return `<svg viewBox="0 0 16 16" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false"><circle cx="7" cy="7" r="4.6" /><path d="m10.5 10.5 3.6 3.6" /></svg>`;
}

function artifactIconSvg() {
  return `<svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false"><path d="M8 2.2 13.2 5v6L8 13.8 2.8 11V5L8 2.2Z" /><path d="M2.8 5 8 7.8 13.2 5M8 7.8v6" /></svg>`;
}

function utf8ByteLength(str) {
  const s = String(str ?? "");
  if (typeof TextEncoder !== "undefined") {
    return new TextEncoder().encode(s).length;
  }
  if (typeof Buffer !== "undefined" && typeof Buffer.byteLength === "function") {
    return Buffer.byteLength(s, "utf8");
  }
  try {
    return unescape(encodeURIComponent(s)).length;
  } catch (_err) {
    return s.length;
  }
}

function formatBytesHuman(bytes) {
  const n = Number(bytes);
  if (!Number.isFinite(n) || n < 0) return "0 B";
  if (n < 1024) return `${Math.round(n)} B`;
  if (n < 1024 * 1024) return `${(n / 1024).toFixed(n < 10240 ? 1 : 0)} KiB`;
  if (n < 1024 * 1024 * 1024) return `${(n / (1024 * 1024)).toFixed(2)} MiB`;
  const gib = n / (1024 * 1024 * 1024);
  return `${Number.isInteger(gib) ? gib : gib.toFixed(2)} GiB`;
}

function hasActiveLogSelection() {
  if (typeof window === "undefined" || typeof window.getSelection !== "function") return false;
  const sel = window.getSelection();
  if (!sel || sel.isCollapsed || !String(sel.toString() || "").length) return false;
  const logEl = document.getElementById("log-body");
  if (!logEl) return false;
  const containsNode = (node) => {
    if (!node) return false;
    return node === logEl || (typeof logEl.contains === "function" && logEl.contains(node));
  };
  return containsNode(sel.anchorNode) || containsNode(sel.focusNode);
}

if (typeof document !== "undefined" && typeof document.addEventListener === "function") {
  document.addEventListener("selectionchange", () => {
    if (logSelectionDirty && !hasActiveLogSelection()) {
      logSelectionDirty = false;
      updateLogDockDom(state.logAutoTail);
    }
  });
}

function effectiveJobLogText(job) {
  if (!job) return "";
  if (typeof job.log === "string") return job.log;
  const entry = state.jobLogs[job.id];
  return entry ? String(entry.text || "") : "";
}

async function ensureJobLogLoaded(job, forceFromZero = false) {
  if (!job || !job.id || typeof job.log === "string" || isDemoHash()) return;
  let entry = state.jobLogs[job.id];
  if (!entry) {
    entry = { text: "", nextOffset: 0, totalBytes: 0, loading: false, loaded: false };
    state.jobLogs[job.id] = entry;
  }
  if (entry.loading) return;
  const knownBytes = typeof job.log_bytes === "number" ? job.log_bytes : null;
  if (!forceFromZero && entry.loaded && knownBytes !== null && entry.nextOffset >= knownBytes && job.status !== "running") {
    return;
  }
  const reqOffset = forceFromZero ? 0 : (entry.nextOffset || 0);
  entry.loading = true;
  try {
    const res = await api(`/api/v1/jobs/${encodeURIComponent(job.id)}/log?offset=${reqOffset}`);
    if (res && typeof res.text === "string") {
      const gotOffset = typeof res.offset === "number" ? res.offset : reqOffset;
      if (gotOffset === 0) {
        entry.text = res.text;
      } else if (gotOffset === entry.nextOffset) {
        entry.text += res.text;
      } else if (gotOffset < entry.nextOffset && res.text.length) {
        entry.text += res.text;
      }
      if (typeof res.next_offset === "number") {
        entry.nextOffset = res.next_offset;
      } else {
        entry.nextOffset = gotOffset + utf8ByteLength(res.text);
      }
      entry.totalBytes = typeof res.total_bytes === "number" ? res.total_bytes : entry.nextOffset;
      entry.loaded = true;
      const sel = selectedJob();
      const isInspectedStudio = Boolean(state.inspectKey && job.step_key === state.inspectKey);
      if (sel && sel.id === job.id) {
        if (hasActiveLogSelection()) {
          logSelectionDirty = true;
        } else {
          updateLogDockDom(state.logAutoTail && job.status === "running");
        }
      } else if (isInspectedStudio) {
        const studioPre = document.querySelector("#studio-log-preview pre.log");
        if (studioPre) studioPre.innerHTML = formatLogBodyHtml(job, false, true);
      }
    }
  } catch (_err) {
    // Fallback silently if log endpoint returns 404/401 while transitioning
  } finally {
    entry.loading = false;
  }
}

async function ensureJobArtifactsLoaded(job) {
  if (!job || !job.id || isDemoHash()) return;
  const hasCount = typeof job.artifacts_count === "number" ? job.artifacts_count > 0 : false;
  if (!hasCount && job.status !== "succeeded") return;
  const cacheKey = `${job.id}:${job.status}:${job.artifacts_count ?? ""}`;
  const existing = state.jobArtifacts[job.id];
  if (existing && (existing.loading || (existing.loaded && existing.key === cacheKey))) return;
  state.jobArtifacts[job.id] = {
    key: cacheKey,
    loading: true,
    loaded: false,
    items: existing && Array.isArray(existing.items) ? existing.items : []
  };
  try {
    const res = await api(`/api/v1/jobs/${encodeURIComponent(job.id)}/artifacts`);
    const items = res && Array.isArray(res.data) ? res.data : [];
    state.jobArtifacts[job.id] = { key: cacheKey, loading: false, loaded: true, items };
    updateJobArtifactsSlotDom();
  } catch (_err) {
    state.jobArtifacts[job.id] = { key: cacheKey, loading: false, loaded: true, items: [] };
    updateJobArtifactsSlotDom();
  }
}

function hydrateSelectedJobSidecars() {
  const page = route();
  if (page === "jobs") {
    const job = selectedJob();
    if (job) {
      ensureJobLogLoaded(job, false);
      ensureJobArtifactsLoaded(job);
    }
  } else if ((page === "new" || page === "edit") && state.inspectKey) {
    const inspected = state.jobs.filter((j) => j.step_key === state.inspectKey).at(-1);
    if (inspected) ensureJobLogLoaded(inspected, false);
  }
}

async function downloadJobArtifact(jobId, artifactName) {
  const cleanJob = String(jobId || "").trim();
  const cleanName = String(artifactName || "").trim();
  if (!cleanJob || !cleanName) return;
  try {
    const res = await fetch(
      `/api/v1/jobs/${encodeURIComponent(cleanJob)}/artifacts/${encodeURIComponent(cleanName)}`,
      { credentials: "same-origin", headers: authHeaders() }
    );
    if (!res.ok) {
      if (res.status === 401) {
        const gated = await revalidateAuthGateOn401();
        if (gated) return;
      }
      const errTxt = await res.text();
      let msg = `${wwText("Falha ao baixar artefato (", "Failed to download artifact (")}${res.status})`;
      try {
        const parsed = JSON.parse(errTxt);
        msg = formatApiErrorMessage(res.status, parsed) || msg;
      } catch (_e) {
        // Keep default msg
      }
      throw new Error(msg);
    }
    const blob = await res.blob();
    const url = URL.createObjectURL(blob);
    const link = document.createElement("a");
    const baseName = cleanName.split("/").filter(Boolean).pop() || cleanName;
    link.href = url;
    link.download = baseName;
    document.body.appendChild(link);
    link.click();
    link.remove();
    window.setTimeout(() => URL.revokeObjectURL(url), 1000);
    announce(wwText(`Download do artefato ${baseName} iniciado.`, `Download of artifact ${baseName} started.`));
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    state.error = error.message || wwText("Não foi possível baixar o artefato.", "Could not download the artifact.");
    announce(state.error);
    render();
  }
}

const PROTECTED_INPUT_IDS = new Set([
  "log-filter",
  "gate-actor",
  "gate-note",
  "step-needs-filter",
  "cmdk-input",
  "trigger-revision",
  "trigger-branch",
  "trigger-custom-rev",
  "trigger-env",
  "admin-token-input",
  "salus-login-email",
  "salus-login-password",
  "salus-login-totp",
  "manager-user-search",
  "user-modal-name",
  "user-modal-email",
  "user-modal-password",
  "salus-mint-grant-type",
  "salus-mint-scope",
  "salus-mint-audience",
  "salus-mint-client-id",
  "salus-mint-client-secret",
  "salus-mint-subject-token",
  "salus-inspect-token",
  "storage-keep-runs",
  "storage-cold-archive",
  "mkt-hub-search",
  "mkt-plugin-search",
  "mkt-instantiate-name",
  "plg-install-sha",
  "plg-ack-host",
  "plg-ack-port",
  "plg-ack-ips",
  "plg-confirm-id",
  "step-uses",
  "step-with-new-key"
]);

function isUserTypingInOverlayOrProtectedInput() {
  if (state.headlessDeactivated || state.authBootstrapping || isAuthGateActive()) return true;
  if (
    state.cmdkOpen
    || state.triggerModal.open
    || (state.userModal && state.userModal.open)
    || (state.headlessModal && state.headlessModal.open)
    || (state.runnerModal && state.runnerModal.open)
    || (state.runnerEditModal && state.runnerEditModal.open)
    || (state.gitlabCatalog && state.gitlabCatalog.open)
    || (state.marketplaceHub && state.marketplaceHub.open)
    || (state.platformExtensions && (
      (state.platformExtensions.installModal && state.platformExtensions.installModal.open)
      || (state.platformExtensions.consentModal && state.platformExtensions.consentModal.open)
      || (state.platformExtensions.credentialsModal && state.platformExtensions.credentialsModal.open)
    ))
  ) {
    return true;
  }
  const active = typeof document !== "undefined" ? document.activeElement : null;
  if (!active) return false;
  if (
    active.id
    && (
      PROTECTED_INPUT_IDS.has(active.id)
      || String(active.id).startsWith("trigger-param-")
      || String(active.id).startsWith("step-with-")
    )
  ) {
    return true;
  }
  if (active.tagName && ["INPUT", "TEXTAREA", "SELECT"].includes(active.tagName.toUpperCase())) {
    if (typeof active.closest === "function" && active.closest("#auth-station, #vault-station, #plugins-station, #mcp-station, #plg-install-dialog, #plg-consent-dialog, #plg-creds-dialog, #login-gate, #user-modal, #runner-modal, #runner-edit-modal, #headless-modal, .admin-token-panel")) {
      return true;
    }
  }
  return false;
}

function updateSseStatusDom() {
  const slot = document.getElementById("sse-status-slot");
  if (!slot) return;
  slot.innerHTML = sseStatusInnerHtml();
}

function sseStatusInnerHtml() {
  if (state.sseConnected) {
    return `<span class="sse-status"><i class="sse-dot is-live" aria-hidden="true"></i>stream</span><b class="sse-live-text">${wwText("SSE ativo", "SSE live")}</b>`;
  }
  return `<span class="sse-status"><i class="sse-dot" aria-hidden="true"></i>${wwText("sincronia", "sync")}</span><b>polling 2s</b>`;
}

function scheduleThrottledLoadAll() {
  if (state.authBootstrapping || isAuthGateActive()) return;
  if (sseLoadThrottleTimer) {
    sseLoadPending = true;
    return;
  }
  const runSync = async () => {
    sseLoadPending = false;
    if (state.authBootstrapping || isAuthGateActive()) return;
    try {
      await loadAll();
      const page = route();
      if ((page === "new" || page === "edit") && studioConnectorsNeedHydration() && !isUserTypingInOverlayOrProtectedInput()) {
        state.studioConnectorsStamp = connectorsStamp();
        render();
        return;
      }
      if (!["docs", "integracoes", "auth", "new", "edit", "plugins", "mcp"].includes(page) && !isUserTypingInOverlayOrProtectedInput() && !hasActiveLogSelection()) {
        render();
      }
    } catch (_err) {
      // Ignore transient refresh error on SSE event
    }
    sseLoadThrottleTimer = window.setTimeout(() => {
      sseLoadThrottleTimer = null;
      if (sseLoadPending && !state.authBootstrapping && !isAuthGateActive()) scheduleThrottledLoadAll();
    }, 250);
  };
  runSync();
}

function upsertJobFromSse(jobSummary) {
  if (!jobSummary || !jobSummary.id) return;
  const idx = state.jobs.findIndex((item) => item.id === jobSummary.id);
  const prev = idx >= 0 ? state.jobs[idx] : null;
  const merged = prev && typeof prev.log === "string" && typeof jobSummary.log !== "string"
    ? { ...prev, ...jobSummary, log: prev.log }
    : { ...(prev || {}), ...jobSummary };
  if (idx >= 0) state.jobs[idx] = merged;
  else state.jobs.push(merged);

  const finishedNow = prev && prev.status !== merged.status && ["succeeded", "failed", "cancelled"].includes(merged.status);
  const artifactsChanged = prev && prev.artifacts_count !== merged.artifacts_count;
  if (finishedNow || artifactsChanged) {
    delete state.jobArtifacts[merged.id];
  }
  const sel = selectedJob();
  if (sel && sel.id === merged.id) {
    ensureJobLogLoaded(merged, false);
    ensureJobArtifactsLoaded(merged);
  }
}

function handleSseEvent(eventName, rawData) {
  if (!rawData) return;
  let payload = null;
  try {
    payload = JSON.parse(rawData);
  } catch (_err) {
    return;
  }
  if (!payload || typeof payload !== "object") return;

  if (eventName === "job_updated") {
    upsertJobFromSse(payload);
    scheduleThrottledLoadAll();
    return;
  }

  if (eventName === "job_log") {
    const id = payload.id || payload.job_id;
    const delta = typeof payload.delta === "string" ? payload.delta : (typeof payload.text === "string" ? payload.text : "");
    if (!id) return;
    let entry = state.jobLogs[id];
    if (!entry) {
      entry = { text: "", nextOffset: 0, totalBytes: 0, loading: false, loaded: false };
      state.jobLogs[id] = entry;
    }
    const deltaBytes = utf8ByteLength(delta);
    const serverTotalBytes = typeof payload.total_bytes === "number"
      ? payload.total_bytes
      : (typeof payload.log_bytes === "number" ? payload.log_bytes : null);
    const inferredOffset = typeof payload.offset === "number"
      ? payload.offset
      : (serverTotalBytes !== null ? Math.max(0, serverTotalBytes - deltaBytes) : entry.nextOffset);

    if (inferredOffset === 0) {
      entry.text = delta;
      entry.nextOffset = typeof payload.next_offset === "number"
        ? payload.next_offset
        : (serverTotalBytes !== null ? serverTotalBytes : deltaBytes);
      entry.totalBytes = serverTotalBytes !== null ? serverTotalBytes : entry.nextOffset;
      entry.loaded = true;
    } else if (entry.loaded && inferredOffset === entry.nextOffset) {
      entry.text += delta;
      entry.nextOffset = typeof payload.next_offset === "number"
        ? payload.next_offset
        : (serverTotalBytes !== null ? serverTotalBytes : (entry.nextOffset + deltaBytes));
      entry.totalBytes = serverTotalBytes !== null ? serverTotalBytes : entry.nextOffset;
    } else {
      const jobObj = jobById(id);
      if (jobObj && (entry.loaded || (selectedJob() && selectedJob().id === id))) {
        ensureJobLogLoaded(jobObj, false);
      }
    }
    const jobRef = jobById(id);
    if (jobRef && serverTotalBytes !== null) {
      jobRef.log_bytes = serverTotalBytes;
    }
    const sel = selectedJob();
    if (route() === "jobs" && sel && sel.id === id) {
      if (hasActiveLogSelection()) {
        logSelectionDirty = true;
      } else {
        updateLogDockDom(state.logAutoTail && sel.status === "running");
      }
    }
    return;
  }

  if (eventName === "runner_updated") {
    if (payload && payload.deleted && payload.id) {
      state.runners = (state.runners || []).filter((r) => String(r.id) !== String(payload.id));
    } else if (payload && payload.id) {
      const rIdx = (state.runners || []).findIndex((r) => String(r.id) === String(payload.id));
      if (rIdx >= 0) state.runners[rIdx] = { ...state.runners[rIdx], ...payload };
      else state.runners.push(payload);
    }
    scheduleThrottledLoadAll();
    return;
  }

  if (eventName === "system_ui_updated") {
    if (typeof normalizeSystemUi === "function") {
      state.systemUi = normalizeSystemUi(payload);
    } else {
      state.systemUi = { ...state.systemUi, ...payload, loaded: true };
    }
    if (payload.frontend_enabled === false) {
      state.headlessDeactivated = true;
      if (state.headlessModal) state.headlessModal.open = false;
      stopEventsStream();
      stopFallbackPollTimer();
      render();
      return;
    }
    state.headlessDeactivated = false;
    if (route() === "integracoes" && !isUserTypingInOverlayOrProtectedInput()) {
      render();
    }
    return;
  }

  if (eventName === "system_storage_updated") {
    if (typeof normalizeSystemStorage === "function") {
      state.systemStorage = normalizeSystemStorage(payload);
      if (typeof syncStorageDraftFromSystem === "function") syncStorageDraftFromSystem(false);
    } else {
      state.systemStorage = { ...state.systemStorage, ...payload, loaded: true };
    }
    if (state.health && typeof payload.storage_mode === "string") {
      state.health.storage_mode = payload.storage_mode;
      if (payload.recommendation && typeof payload.recommendation.should_enable === "boolean") {
        state.health.storage_recommended = Boolean(!payload.tiered_enabled && payload.recommendation.should_enable);
      }
    }
    if ((route() === "integracoes" || route() === "queue") && !isUserTypingInOverlayOrProtectedInput()) {
      render();
    }
    return;
  }

  if (eventName === "mcp_config_updated") {
    if (typeof applyMcpConfigFromSse === "function") {
      applyMcpConfigFromSse(payload);
    }
    if (route() === "mcp" && !isUserTypingInOverlayOrProtectedInput()) {
      lastHtml = "";
      render();
    }
    return;
  }

  if (eventName === "extension_updated" || eventName === "extensions_updated") {
    if (typeof handlePlatformExtensionSse === "function") {
      handlePlatformExtensionSse(payload);
    }
    return;
  }

  if (eventName === "pipeline_updated" || eventName === "run_updated") {
    if (typeof forwardSseToPlugins === "function") {
      forwardSseToPlugins(eventName, payload);
    }
    scheduleThrottledLoadAll();
  }
}

function scheduleSseReconnect() {
  if (sseReconnectTimer || isDemoHash() || state.authBootstrapping || isAuthGateActive()) return;
  const delays = [1500, 4000, 10000];
  const waitMs = delays[Math.min(sseRetryStep, delays.length - 1)];
  sseRetryStep += 1;
  sseReconnectTimer = window.setTimeout(() => {
    sseReconnectTimer = null;
    connectEventsStream();
  }, waitMs);
}

function stopEventsStream() {
  if (sseReconnectTimer) {
    window.clearTimeout(sseReconnectTimer);
    sseReconnectTimer = null;
  }
  if (sseLoadThrottleTimer) {
    window.clearTimeout(sseLoadThrottleTimer);
    sseLoadThrottleTimer = null;
  }
  sseLoadPending = false;
  if (sseAbort) {
    try {
      sseAbort.abort();
    } catch (_e) {
      // Ignore abort error
    }
    sseAbort = null;
  }
  if (state.sseConnected) {
    state.sseConnected = false;
    updateSseStatusDom();
  }
  sseRetryStep = 0;
}

function stopFallbackPollTimer() {
  if (fallbackPollTimer) {
    clearInterval(fallbackPollTimer);
    fallbackPollTimer = null;
  }
}

function restartEventsStream() {
  stopEventsStream();
  if (!state.authBootstrapping && !isAuthGateActive() && typeof window !== "undefined" && typeof fetch === "function" && typeof ReadableStream !== "undefined") {
    connectEventsStream();
  }
}

async function connectEventsStream() {
  if (isDemoHash() || state.authBootstrapping || isAuthGateActive()) return;
  if (typeof fetch !== "function" || typeof AbortController === "undefined" || typeof TextDecoder === "undefined") return;
  if (sseAbort) return;

  const controller = new AbortController();
  sseAbort = controller;

  try {
    const res = await fetch("/api/v1/events", {
      method: "GET",
      credentials: "same-origin",
      headers: authHeaders({ Accept: "text/event-stream" }),
      signal: controller.signal
    });
    if (res.status === 401) {
      await revalidateAuthGateOn401();
      throw new Error("sse_http_401");
    }
    if (!res.ok || !res.body || typeof res.body.getReader !== "function") {
      throw new Error(`sse_http_${res.status}`);
    }
    state.sseConnected = true;
    sseRetryStep = 0;
    updateSseStatusDom();
    resetFallbackPollTimer();

    const reader = res.body.getReader();
    const decoder = new TextDecoder("utf-8");
    let buffer = "";
    let curEvent = "message";
    let curData = [];

    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      buffer += decoder.decode(value, { stream: true });
      let nlIdx = buffer.indexOf("\n");
      while (nlIdx !== -1) {
        const rawLine = buffer.slice(0, nlIdx).replace(/\r$/, "");
        buffer = buffer.slice(nlIdx + 1);
        if (rawLine === "") {
          if (curData.length) {
            handleSseEvent(curEvent, curData.join("\n"));
          }
          curEvent = "message";
          curData = [];
        } else if (!rawLine.startsWith(":")) {
          const colon = rawLine.indexOf(":");
          const field = colon === -1 ? rawLine : rawLine.slice(0, colon);
          let val = colon === -1 ? "" : rawLine.slice(colon + 1);
          if (val.startsWith(" ")) val = val.slice(1);
          if (field === "event") curEvent = val.trim() || "message";
          else if (field === "data") curData.push(val);
        }
        nlIdx = buffer.indexOf("\n");
      }
    }
  } catch (_err) {
    // Disconnected or aborted
  } finally {
    const wasAbortedIntentionally = sseAbort !== controller;
    if (sseAbort === controller) sseAbort = null;
    if (state.sseConnected) {
      state.sseConnected = false;
      updateSseStatusDom();
      resetFallbackPollTimer();
    }
    if (!wasAbortedIntentionally && !controller.signal.aborted) {
      scheduleSseReconnect();
    }
  }
}

function normalizeLegacyHash() {
  const raw = location.hash || "";
  if (/^#\/demo(?:\/|$)/i.test(raw)) {
    lastRouteHash = "#/inicio";
    if (window.history && typeof window.history.replaceState === "function") {
      window.history.replaceState(null, "", "#/inicio");
    } else {
      location.replace("#/inicio");
    }
    return true;
  }
  return false;
}

function pathOf() {
  normalizeLegacyHash();
  const rawHash = location.hash || "#/pipelines";
  if (rawHash === "#conteudo") {
    return lastRouteHash.replace(/^#/, "") || "/pipelines";
  }
  lastRouteHash = rawHash;
  const path = rawHash.replace(/^#/, "");
  return path || "/pipelines";
}

function route() {
  const path = pathOf();
  if (/^\/x\/[a-z][a-z0-9-]{1,39}(?:\/|[?#]|$)/.test(path)) return "plugin-page";
  if (/^\/docs(?:\/|[#?]|$)/.test(path)) return "docs";
  if (/^\/plugins(?:\/[^/?#]+)?(?:[?#]|$)/.test(path)) return "plugins";
  if (/(^|\/)mcp(?:[?#]|$)/.test(path)) return "mcp";
  if (/(^|\/)auth$/.test(path)) return "auth";
  if (/(^|\/)new(?:[?]|$)/.test(path)) return "new";
  if (/^\/(?:jobs|runs)(?:\/[^/]+)?$/.test(path)) return "jobs";
  if (/(^|\/)queue$/.test(path)) return "queue";
  if (/(^|\/)inicio$/.test(path)) return "inicio";
  if (/(^|\/)integracoes$/.test(path)) return "integracoes";
  if (/(^|\/)audit$/.test(path)) return "audit";
  if (/^\/pipelines\/[^/?#]+(?:[?#]|$)/.test(path)) return "edit";
  return "pipelines";
}

function newBlueprintSlug() {
  const path = pathOf();
  if (!/(^|\/)new(?:[?]|$)/.test(path)) return "";
  const qIdx = path.indexOf("?");
  if (qIdx === -1) return "";
  try {
    const params = new URLSearchParams(path.slice(qIdx + 1));
    return String(params.get("blueprint") || "").trim();
  } catch (_e) {
    return "";
  }
}

function parseDocsHash() {
  const path = pathOf();
  const match = path.match(/^\/docs(?:\/([^/#?]+))?(?:[#?](.+))?$/);
  if (!match) return { isDocs: false, slug: "", anchor: "" };
  let slug = "";
  let anchor = "";
  try {
    slug = match[1] ? decodeURIComponent(match[1]).trim() : "";
  } catch (_e) {
    slug = String(match[1] || "").trim();
  }
  try {
    anchor = match[2] ? decodeURIComponent(match[2]).trim() : "";
  } catch (_e) {
    anchor = String(match[2] || "").trim();
  }
  return { isDocs: true, slug, anchor };
}

function editId() {
  const match = pathOf().match(/^\/pipelines\/([^/?#]+)(?:[?#]|$)/);
  return match ? decodeURIComponent(match[1]) : "";
}

function jobsTriggerId() {
  const match = pathOf().match(/^\/(?:jobs|runs)\/([^/]+)$/);
  if (!match) return "";
  try {
    return decodeURIComponent(match[1]).trim();
  } catch (_e) {
    return String(match[1] || "").trim();
  }
}

function jobsRunHref(triggerId) {
  return `#/jobs/${encodeURIComponent(triggerId)}`;
}

function applyJobsHashSelection() {
  const triggerId = jobsTriggerId();
  if (!triggerId) return;
  const run = viewRuns().find((item) => item.id === triggerId);
  const same = state.selected && state.selected.triggerId === triggerId;
  state.selected = {
    pipelineId: (run && run.pipeline_id) || (same && state.selected.pipelineId) || null,
    triggerId,
    jobId: same ? state.selected.jobId : null,
    stepKey: same ? state.selected.stepKey : null
  };
}

function navHref(page) {
  if (page === "inicio") return "#/inicio";
  if (page === "pipelines") return "#/pipelines";
  if (page === "new") return "#/pipelines/new";
  if (page === "jobs") return "#/jobs";
  if (page === "plugins") return "#/plugins";
  if (page === "mcp") return "#/mcp";
  if (page === "integracoes") return "#/integracoes";
  if (page === "audit") return "#/audit";
  if (page === "auth") return "#/auth";
  if (page === "docs") return "#/docs";
  return "#/queue";
}

function editHref(id) {
  return `#/pipelines/${encodeURIComponent(id)}`;
}

function keepSelection() {
  if (!state.selected) return;
  if (state.selected.pipelineId && !state.pipelines.some((item) => item.id === state.selected.pipelineId)) {
    state.selected = null;
  }
}

function currentTheme() {
  return document.documentElement.getAttribute("data-theme") === "dark" ? "dark" : "light";
}

function themeIconSvg(kind) {
  if (kind === "sun") {
    return `<svg viewBox="0 0 16 16" width="14" height="14" aria-hidden="true" focusable="false">
      <circle cx="8" cy="8" r="3" fill="none" stroke="currentColor" stroke-width="1.5" />
      <path d="M8 1.5v1.8M8 12.7v1.8M1.5 8h1.8M12.7 8h1.8M3.4 3.4l1.3 1.3M11.3 11.3l1.3 1.3M12.6 3.4l-1.3 1.3M4.7 11.3l-1.3 1.3" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" />
    </svg>`;
  }
  return `<svg viewBox="0 0 16 16" width="14" height="14" aria-hidden="true" focusable="false">
    <path d="M13.2 10.1A5.5 5.5 0 0 1 5.9 2.8a5.6 5.6 0 1 0 7.3 7.3Z" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linejoin="round" />
  </svg>`;
}

function themeSwitchHtml() {
  const active = currentTheme();
  const isLight = active === "light";
  const isDark = active === "dark";
  const lightLabel = wwText("Claro", "Light");
  const darkLabel = wwText("Escuro", "Dark");
  return `<div class="theme-switch" role="group" aria-label="${wwText("Tema de cores", "Color theme")}">
    <button type="button" class="theme-btn" data-action="set-theme" data-theme-val="light" data-focus-id="theme-light" aria-pressed="${isLight ? "true" : "false"}">${themeIconSvg("sun")}<span>${lightLabel}</span></button>
    <button type="button" class="theme-btn" data-action="set-theme" data-theme-val="dark" data-focus-id="theme-dark" aria-pressed="${isDark ? "true" : "false"}">${themeIconSvg("moon")}<span>${darkLabel}</span></button>
  </div>`;
}

function managerPrefsHtml() {
  return `<section class="manager-prefs" aria-labelledby="mgr-prefs-title">
    <div class="manager-prefs-copy">
      <h2 id="mgr-prefs-title">${wwText("Aparência e busca", "Appearance and search")}</h2>
      <p>${wwText("Tema, idioma e busca da console.", "Console theme, language and search.")}</p>
    </div>
    <div class="manager-prefs-controls">
      ${themeSwitchHtml()}
      ${typeof wwLanguagePicker === "function" ? wwLanguagePicker() : ""}
      <button type="button" class="cmdk-trigger" data-action="open-cmdk" data-focus-id="open-cmdk" aria-keyshortcuts="Control+K Meta+K" aria-label="${wwText("Buscar estações, pipelines, execuções e guias (Ctrl+K)", "Search stations, pipelines, runs and guides (Ctrl+K)")}">
        <span class="cmdk-trigger-label">${searchIconSvg(13)}<span>${wwText("Buscar…", "Search…")}</span></span>
        <kbd aria-hidden="true">Ctrl+K</kbd>
      </button>
    </div>
  </section>`;
}

function applyTheme(val, persist = true) {
  const prevHtml = themeSwitchHtml();
  const next = val === "dark" ? "dark" : "light";
  const root = document.documentElement;
  root.classList.add("theme-switching");
  root.setAttribute("data-theme", next);
  if (persist) {
    try {
      window.localStorage.setItem("wally_theme", next);
    } catch (_err) {
      // Ignore storage restriction
    }
  }
  document.querySelectorAll(".theme-btn[data-theme-val]").forEach((btn) => {
    btn.setAttribute("aria-pressed", btn.dataset.themeVal === next ? "true" : "false");
  });
  void root.offsetHeight;
  window.requestAnimationFrame(() => {
    root.classList.remove("theme-switching");
  });
  const nextHtml = themeSwitchHtml();
  if (lastHtml && prevHtml !== nextHtml) {
    lastHtml = lastHtml.replace(prevHtml, nextHtml);
  }
  if (persist) {
    announce(next === "dark" ? wwText("Tema escuro ativado.", "Dark theme enabled.") : wwText("Tema claro ativado.", "Light theme enabled."));
  }
}

function railSessionMeta() {
  const sess = state.authSession;
  const caps = effectiveAuthCapabilities(sess);
  const principal = (sess && sess.principal) || null;
  const method = (sess && sess.auth_method) || (getAdminToken() ? "admin_token" : "local_network");
  if (method === "salus_session") {
    const title = (principal && (principal.display_name || principal.email)) || wwText("Conta Salus IAM", "Salus IAM account");
    const sub = (principal && principal.email && principal.display_name && principal.email !== principal.display_name)
      ? principal.email
      : `tenant: ${(sess && sess.salus_tenant_slug) || "default"}`;
    return { title, sub, badge: caps.pqc_transport ? "Salus PQC" : "Salus IAM", badgeCls: "is-pqc", canLogout: true };
  }
  if (method === "salus_bearer") {
    const title = (principal && (principal.display_name || principal.email || principal.principal_id)) || "Bearer Salus PQC";
    const sub = caps.pqc_transport
      ? ((principal && principal.transport_pqc_suite) || "Ed25519+ML-DSA-65")
      : "TLS / HTTP Same-Origin";
    return { title, sub, badge: "Salus PQC", badgeCls: "is-pqc", canLogout: true };
  }
  if (method === "oidc_bearer" || method === "oidc_jwt" || method === "oidc") {
    const title = (principal && (principal.display_name || principal.email || principal.sub)) || (sess && sess.iam_display_name) || wwText("Sessão OIDC", "OIDC session");
    const sub = (principal && principal.email) || (sess && sess.iam_issuer) || wwText("JWT verificado via JWKS", "JWT verified via JWKS");
    return { title, sub, badge: "OIDC JWT", badgeCls: "is-bearer", canLogout: true };
  }
  if (method === "admin_token" || method === "local_bearer") {
    return { title: wwText("Token Admin", "Admin token"), sub: wwText("Sessão local ativa", "Local session active"), badge: wwText("Token Admin", "Admin token"), badgeCls: "is-admin", canLogout: true };
  }
  const lanTitle = (principal && (principal.display_name || principal.email)) || wwText("Sessão Rede Local", "Local network session");
  const hasStoredTok = Boolean(getAdminToken());
  const iamProv = (sess && sess.iam_provider) || ((sess && sess.salus_configured) ? "salus" : "none");
  const lanSub = iamProv === "salus"
    ? wwText("Salus IAM disponível", "Salus IAM available")
    : iamProv === "oidc"
      ? `${(sess && sess.iam_display_name) || "OIDC / JWKS"} ${wwText("disponível", "available")}`
      : wwText("Modo LAN aberto", "Open LAN mode");
  return {
    title: lanTitle,
    sub: lanSub,
    badge: "LAN",
    badgeCls: "",
    canLogout: hasStoredTok
  };
}

function workspaceSelectorHtml() {
  const active = getActiveWorkspace();
  const options = effectiveWorkspacesList().map((ws) => {
    const slug = normalizeWorkspaceSlug(ws && (ws.slug || ws.id));
    const selected = slug === active ? " selected" : "";
    return `<option value="${esc(slug)}"${selected}>${esc(`Workspace: ${slug}`)}</option>`;
  }).join("");
  const labelText = wwText("Selecionar workspace ativo", "Select active workspace");
  return `<div class="rail-workspace">
    <label class="sr-only" for="wally-workspace-select">${labelText}</label>
    <select id="wally-workspace-select" class="ww-language" data-focus-id="wally-workspace-select" aria-label="${labelText}">${options}</select>
  </div>`;
}

function railSessionCardHtml() {
  const meta = railSessionMeta();
  const logoutBtn = meta.canLogout
    ? `<button type="button" class="rail-logout-btn" data-action="salus-logout" data-focus-id="rail-salus-logout" ${state.authBusy === "logout" ? "disabled" : ""} aria-label="${wwText("Encerrar sessão ativa", "Sign out of the active session")}">${state.authBusy === "logout" ? wwText("Saindo...", "Signing out...") : wwText("Sair", "Sign out")}</button>`
    : "";
  return `<section class="rail-session" aria-label="${wwText("Sessão ativa e identidade", "Active session and identity")}">
    <div class="rail-session-top">
      <div class="rail-session-id">
        <span class="rail-session-avatar" aria-hidden="true">${icon("shield")}</span>
        <div class="rail-session-who">
          <strong title="${esc(meta.title)}">${esc(meta.title)}</strong>
          <small title="${esc(meta.sub)}">${esc(meta.sub)}</small>
        </div>
      </div>
      <span class="rail-method-badge${meta.badgeCls ? ` ${meta.badgeCls}` : ""}">${esc(meta.badge)}</span>
    </div>
    ${workspaceSelectorHtml()}
    <div class="rail-session-actions">
      <a class="rail-session-link" href="#/auth" data-focus-id="rail-auth-config">Manager</a>
      ${logoutBtn}
    </div>
  </section>`;
}

function activeOciRuntimeName() {
  const raw = state.health && state.health.oci_runtime;
  if (typeof raw === "string") {
    const clean = raw.trim().toLowerCase();
    if (clean && clean !== "none") return clean;
  }
  return null;
}

function queueStorageAdvisoryBannerHtml() {
  const healthRecommends = Boolean(state.health && state.health.storage_recommended === true);
  const alreadyTiered = Boolean(
    (state.health && state.health.storage_mode === "tiered")
    || (state.systemStorage && state.systemStorage.loaded && state.systemStorage.tiered_enabled)
  );
  if (!healthRecommends || alreadyTiered) return "";
  return `<aside class="storage-queue-reminder" role="status" aria-label="${wwText("Consultor de Escala de Armazenamento", "Storage scale advisor")}">
    <div class="storage-queue-reminder-copy">
      <strong>${wwText("Consultor de Escala:", "Scale advisor:")}</strong>
      <span>${wwText("volume recomendado para ativar o Armazenamento em Camadas", "recommended volume to enable Tiered Storage")} (<code>.log.gz</code> &amp; ${wwText("histórico frio Zero-SQL", "Zero-SQL cold history")}).</span>
    </div>
    <a class="secondary storage-reminder-link" href="#/integracoes" data-action="jump-tiered-storage" data-focus-id="queue-jump-storage">${wwText("Configurar em Integrações", "Configure in Integrations")}</a>
  </aside>`;
}

function revealActiveNav() {
  const nav = document.querySelector(".nav");
  const current = nav && nav.querySelector('[aria-current="page"]');
  if (!nav || !current || nav.scrollWidth <= nav.clientWidth + 2) return;
  const navBox = nav.getBoundingClientRect();
  const itemBox = current.getBoundingClientRect();
  if (itemBox.left < navBox.left + 4 || itemBox.right > navBox.right - 4) {
    current.scrollIntoView({ inline: "center", block: "nearest", behavior: "auto" });
  }
}

function shell(title, lede, body, actions, opts) {
  const options = opts || {};
  document.title = `${title} — Wally West`;
  const activeRoute = route();
  const links = nav.map(([name, label, page]) => {
    const href = navHref(page);
    const active = (activeRoute === page || (activeRoute === "edit" && page === "pipelines")) ? ' aria-current="page"' : "";
    const subPlugins = page === "plugins" && typeof pluginSidebarLinksHtml === "function" ? pluginSidebarLinksHtml() : "";
    return `<a href="${href}" data-focus-id="nav-${page}"${active}>${icon(name)}<span>${esc(label)}</span></a>${subPlugins}`;
  }).join("");
  const health = state.health || { scheduler_slots: "—", connectors: {}, queue: "ets" };
  const running = state.jobs.filter((job) => job.status === "running" && !job.superseded).length;
  const queued = state.jobs.filter((job) => job.status === "queued" && !job.superseded).length;
  const runnersList = effectiveRunnersList();
  const onlineRunners = health.runners_online != null
    ? Number(health.runners_online)
    : runnersList.filter((r) => String(r.status || "online").toLowerCase() !== "offline").length;
  const fleetSlots = health.fleet_slots != null
    ? health.fleet_slots
    : (runnersList.length ? runnersList.reduce((acc, r) => acc + (Number(r.slots) || 0), 0) : health.scheduler_slots);
  const fleetBusy = health.fleet_busy_slots != null
    ? Math.max(running, Number(health.fleet_busy_slots) || 0)
    : running;
  const connectors = Object.entries(health.connectors || {}).map(([name, status]) => connectorLabel(name, status)).join("");
  const eyebrowText = options.eyebrow || wwText("OPERAÇÃO", "OPERATIONS");
  const eyebrowCls = options.eyebrowTone === "elixir" ? "eyebrow is-elixir" : "eyebrow";
  const titleHead = options.emblemHtml
    ? `<div class="page-title-block">${options.emblemHtml}<div><p class="${eyebrowCls}">${esc(eyebrowText)}</p><h1>${esc(title)}</h1><p class="lede">${esc(lede)}</p></div></div>`
    : `<div><p class="${eyebrowCls}">${esc(eyebrowText)}</p><h1>${esc(title)}</h1><p class="lede">${esc(lede)}</p></div>`;

  return `
    <div class="shell">
      <aside class="sidebar" aria-label="${wwText("Barra lateral e estado da frota", "Sidebar and fleet status")}">
        <div class="sidebar-top">
          <div class="brand"><div class="mark" aria-hidden="true">${brandEmblemSvg(32, "rail")}</div><div><strong>Wally West</strong><span>Elixir · Speed Force</span></div></div>
          <nav class="nav" aria-label="${wwText("Navegação principal", "Main navigation")}">${links}</nav>
        </div>
        <div class="sidebar-bottom">
          ${railSessionCardHtml()}
          <div class="machine">
            <p class="machine-title">${wwText("Frota &amp; Fila", "Fleet &amp; Queue")}</p>
            <div class="machine-rows">
              <div class="row"><span>runners</span><b${onlineRunners > 0 ? ' class="oci-live-text"' : ""}>${onlineRunners} online</b></div>
              <div class="row"><span>${wwText("capacidade", "capacity")} (${esc(fleetSlots)} slots)</span><b>${fleetBusy} ${wwText("em uso", "in use")}</b></div>
              <div class="row"><span>${wwText("fila", "queue")} ${esc(health.queue || "ets")}</span><b>${queued > 0 ? `${queued} ${wwText("na fila", "queued")}` : (health.redis ? "redis" : wwText("ativa", "active"))}</b></div>
              <div class="row" id="sse-status-slot">${sseStatusInnerHtml()}</div>
            </div>
            <div class="pills">${connectors}</div>
          </div>
        </div>
      </aside>
      <main class="canvas" id="conteudo" tabindex="-1">
        <div class="canvas-inner">
          <header class="page-header">
            ${titleHead}
            <div>${actions || ""}</div>
          </header>
          ${state.error ? `<p class="banner" role="alert">${esc(state.error)}</p>` : ""}
          ${activeRoute === "queue" ? queueStorageAdvisoryBannerHtml() : ""}
          ${body}
        </div>
      </main>
      ${triggerModalHtml()}
      ${typeof userModalHtml === "function" ? userModalHtml() : ""}
      ${typeof headlessConfirmModalHtml === "function" ? headlessConfirmModalHtml() : ""}
      ${typeof runnerConnectModalHtml === "function" ? runnerConnectModalHtml() : ""}
      ${typeof runnerEditModalHtml === "function" ? runnerEditModalHtml() : ""}
      ${typeof marketplaceHubModalHtml === "function" ? marketplaceHubModalHtml() : ""}
      ${typeof pluginSdkModalsHtml === "function" ? pluginSdkModalsHtml() : ""}
      <div id="wph-toasts" class="wph-toasts" aria-live="polite" aria-atomic="false"></div>
      ${gitlabCatalogModalHtml()}
      ${cmdkModalHtml()}
    </div>`;
}

function continues(steps, key) {
  const step = steps.find((item) => item.key === key);
  return Boolean(step && step.continue_on_error);
}

function classify(steps, jobs) {
  const continued = new Set(jobs.filter((job) => job.status === "failed" && continues(steps, job.step_key)).map((job) => job.step_key));
  const done = new Set(jobs.filter((job) => job.status === "succeeded").map((job) => job.step_key));
  continued.forEach((key) => done.add(key));
  const failed = new Set(jobs.filter((job) => job.status === "failed" && !continued.has(job.step_key)).map((job) => job.step_key));
  return { done, failed };
}

function stepReady(step, done, failed) {
  const needs = step.needs || [];
  const finished = new Set([...done, ...failed]);
  const mode = step.if || "success";
  if (mode === "always") return needs.every((key) => finished.has(key));
  if (mode === "failure") return needs.length > 0 && needs.some((key) => failed.has(key));
  return needs.every((key) => done.has(key));
}

function skipped(step, steps, byKey, done, failed, stack) {
  if (stack.has(step.key)) return false;
  stack.add(step.key);
  const needs = step.needs || [];
  const resolved = needs.every((key) => {
    const job = byKey.get(key);
    if (job && ["succeeded", "failed", "cancelled"].includes(job.status)) return true;
    if (job) return false;
    const dep = steps.find((item) => item.key === key);
    return dep ? skipped(dep, steps, byKey, done, failed, stack) : false;
  });
  return resolved && !stepReady(step, done, failed);
}

function settledSuccess(steps, jobs) {
  const byKey = new Map(jobs.map((job) => [job.step_key, job]));
  const { done, failed } = classify(steps, jobs);
  return steps.every((step) => {
    const job = byKey.get(step.key);
    if (!job) return skipped(step, steps, byKey, done, failed, new Set());
    if (job.status === "succeeded") return true;
    if (job.status === "failed" && step.continue_on_error) return true;
    return false;
  });
}

function deriveRunStatus(steps, jobs) {
  const active = jobs.filter((job) => !job.superseded);
  if (active.some((job) => job.status === "running")) return "running";
  if (active.some((job) => job.status === "waiting_approval")) return "waiting_approval";
  if (active.some((job) => job.status === "failed" && !continues(steps, job.step_key))) return "failed";
  if (active.some((job) => job.status === "queued")) return "queued";
  if (active.some((job) => job.status === "cancelled")) return "cancelled";
  if (steps.length && settledSuccess(steps, active)) return "succeeded";
  if (!steps.length && active.length && active.every((job) => job.status === "succeeded")) return "succeeded";
  return "queued";
}

function localRuns() {
  const groups = new Map();
  state.jobs.forEach((job) => {
    const id = job.trigger_id || job.id;
    if (!groups.has(id)) groups.set(id, []);
    groups.get(id).push(job);
  });
  return [...groups.entries()].map(([id, jobs]) => {
    const pipeline = state.pipelines.find((item) => item.id === jobs[0].pipeline_id);
    const steps = state.graphs[id] || (pipeline && pipeline.steps) || [];
    const active = jobs.filter((job) => !job.superseded);
    const byKey = new Map(active.map((job) => [job.step_key, job]));
    return {
      id,
      trigger_id: id,
      pipeline_id: jobs[0].pipeline_id,
      pipeline_name: pipeline ? pipeline.name : jobs[0].pipeline_id,
      kind: jobs[0].kind || "",
      status: deriveRunStatus(steps, active),
      inserted_at: jobs.map((job) => job.inserted_at || "").sort()[0] || "",
      steps: steps.map((step) => {
        const job = byKey.get(step.key);
        return {
          key: step.key,
          name: step.name || step.key,
          continue_on_error: Boolean(step.continue_on_error),
          approval: gateApprovalValue(step.approval),
          needs: step.needs || [],
          if: step.if || "success",
          image: step.image || "",
          timeout_seconds: step.timeout_seconds || 60,
          source: step.source || null,
          paths: step.paths || [],
          commands: stepDisplayCommandsArray(step),
          runs_on: step.runs_on || [],
          matrix_group: step.matrix_group || null,
          matrix_index: Number.isInteger(step.matrix_index) ? step.matrix_index : null,
          matrix_total: Number.isInteger(step.matrix_total) ? step.matrix_total : null,
          matrix_values: step.matrix_values && typeof step.matrix_values === "object" ? step.matrix_values : null,
          dynamic_depth: Number.isInteger(step.dynamic_depth) ? step.dynamic_depth : null,
          parent_step_key: step.parent_step_key || null,
          kind: isGateApproval(step.approval) ? "gate" : step.image ? "imagem" : step.source ? "fonte" : "comando",
          status: job ? job.status : null,
          job_id: job ? job.id : null
        };
      })
    };
  }).sort((a, b) => String(b.inserted_at).localeCompare(String(a.inserted_at)));
}

function viewRuns() {
  if (Array.isArray(state.runs)) return state.runs;
  return localRuns();
}

function latestRun(pipelineId) {
  return viewRuns()
    .filter((run) => run.pipeline_id === pipelineId)
    .sort((a, b) => String(b.inserted_at || "").localeCompare(String(a.inserted_at || "")))[0] || null;
}

function runIsCancellable(status) {
  return ["queued", "running", "waiting_approval"].includes(status);
}

function cancelRunButtonHtml(run, focusId, label) {
  if (!run || !runIsCancellable(run.status)) return "";
  const name = label || run.pipeline_name || run.id;
  return `<button class="quiet danger-quiet" type="button" data-action="cancel-run" data-id="${esc(run.id)}" data-name="${esc(name)}" data-focus-id="${esc(focusId)}" aria-label="${wwText("Cancelar execução de", "Cancel run of")} ${esc(name)}">${wwText("Cancelar", "Cancel")}</button>`;
}

function pipelineHasAgenda(pipeline) {
  return Boolean(pipeline && (pipeline.every_seconds || (pipeline.schedule && pipeline.schedule.cron)));
}

function selectedRun() {
  if (!state.selected || !state.selected.triggerId) return null;
  return viewRuns().find((run) => run.id === state.selected.triggerId) || null;
}

function jobById(id) {
  return state.jobs.find((job) => job.id === id) || null;
}

function metricsCardsHtml() {
  const runs = viewRuns();
  const total = Math.max(runs.length, 1);
  const scheduled = state.pipelines.filter((item) => pipelineHasAgenda(item)).length;
  const queued = runs.filter((run) => run.status === "queued").length;
  const running = runs.filter((run) => run.status === "running").length;
  const waiting = runs.filter((run) => run.status === "waiting_approval").length;
  const succeeded = runs.filter((run) => run.status === "succeeded").length;
  const failed = runs.filter((run) => run.status === "failed").length;

  const cards = [
    {
      value: state.pipelines.length,
      label: wwText('Pipelines', 'Pipelines'),
      sub: scheduled ? `${scheduled} ${wwText('com agenda', 'scheduled')}` : wwText('catálogo', 'catalog'),
      pct: state.pipelines.length ? 100 : 0,
      cls: "metric-pipes"
    },
    {
      value: queued,
      label: wwText('Na fila', 'Queued'),
      sub: runs.length ? `${Math.round((queued / total) * 100)}%` : "0%",
      pct: Math.round((queued / total) * 100),
      cls: "metric-queue"
    },
    {
      value: running,
      label: wwText('Executando', 'Running'),
      sub: runs.length ? `${Math.round((running / total) * 100)}%` : "0%",
      pct: Math.round((running / total) * 100),
      cls: "metric-run"
    },
    {
      value: waiting,
      label: wwText('Aguardando', 'Waiting'),
      sub: waiting ? wwText('gate ativo', 'active gate') : "0%",
      pct: Math.round((waiting / total) * 100),
      cls: "metric-wait"
    },
    {
      value: succeeded,
      label: wwText('Concluídos', 'Succeeded'),
      sub: runs.length ? `${Math.round((succeeded / total) * 100)}%` : "0%",
      pct: Math.round((succeeded / total) * 100),
      cls: "metric-ok"
    },
    {
      value: failed,
      label: wwText('Falharam', 'Failed'),
      sub: runs.length ? `${Math.round((failed / total) * 100)}%` : "0%",
      pct: Math.round((failed / total) * 100),
      cls: `metric-bad${failed ? " has-alert" : ""}`
    }
  ];

  return cards.map((card) => {
    const fillWidth = Math.min(100, Math.max(card.value > 0 ? 6 : 0, card.pct));
    return `
    <article class="metric ${card.cls}">
      <div class="metric-head"><strong>${card.value}</strong><small>${esc(card.sub)}</small></div>
      <span>${esc(card.label)}</span>
      <div class="track" aria-hidden="true"><svg class="track-fill" viewBox="0 0 100 4" preserveAspectRatio="none" aria-hidden="true" focusable="false"><rect x="0" y="0" width="${fillWidth}" height="4" rx="2" /></svg></div>
    </article>
  `;
  }).join("");
}

function metrics() {
  return `<section id="metrics-slot" class="metrics" aria-label="${wwText('Resumo operacional', 'Operational summary')}">${metricsCardsHtml()}</section>`;
}

function stepActions(job) {
  if (!job) return "";
  if (job.status === "waiting_approval") {
    return `<button class="quiet" type="button" data-action="focus-gate-bar" data-id="${esc(job.id)}" data-focus-id="approve-${esc(job.id)}">${wwText('Deliberar gate', 'Review gate')}</button><button class="quiet danger-quiet" type="button" data-action="cancel-job" data-id="${esc(job.id)}" data-focus-id="cancel-${esc(job.id)}">${wwText('Cancelar', 'Cancel')}</button>`;
  }
  if (job.status === "running" || job.status === "queued") {
    return `<button class="quiet" type="button" data-action="cancel-job" data-id="${esc(job.id)}" data-focus-id="cancel-${esc(job.id)}">${wwText('Cancelar', 'Cancel')}</button>`;
  }
  if ((job.status === "failed" || job.status === "cancelled") && !job.superseded) {
    return `<button class="quiet" type="button" data-action="retry-job" data-id="${esc(job.id)}" data-focus-id="retry-${esc(job.id)}">${wwText('Repetir etapa', 'Retry step')}</button>`;
  }
  return "";
}

function durationMs(started, finished) {
  if (!started || !finished) return null;
  const a = Date.parse(started);
  const b = Date.parse(finished);
  if (Number.isNaN(a) || Number.isNaN(b)) return null;
  return b - a;
}

function formatDuration(ms) {
  if (ms == null || Number.isNaN(ms)) return "—";
  const sign = ms < 0 ? "−" : "";
  const sec = Math.round(Math.abs(ms) / 1000);
  if (sec < 60) return `${sign}${sec}s`;
  const min = Math.floor(sec / 60);
  const rem = sec % 60;
  if (min < 60) return `${sign}${rem ? `${min}m ${rem}s` : `${min}m`}`;
  const hour = Math.floor(min / 60);
  const rest = min % 60;
  return `${sign}${rest ? `${hour}h ${rest}m` : `${hour}h`}`;
}

function formatPreciseDuration(ms) {
  if (ms == null || Number.isNaN(ms)) return "—";
  const clamped = Math.max(0, ms);
  if (clamped < 1000) return `${Math.round(clamped)}ms`;
  if (clamped < 10000) return `${(clamped / 1000).toFixed(1).replace(".", wwText(',', '.'))}s`;
  return formatDuration(clamped);
}

function formatClockUtc(iso) {
  const then = Date.parse(iso || "");
  if (!iso || Number.isNaN(then)) return "";
  return new Date(then).toISOString().slice(11, 19);
}

function formatWhen(iso) {
  const then = Date.parse(iso || "");
  if (!iso || Number.isNaN(then)) return "";
  const date = new Date(then);
  const sameYear = date.getFullYear() === new Date().getFullYear();
  return new Intl.DateTimeFormat(wwText('pt-BR', 'en'), sameYear ? {
    day: "2-digit",
    month: "2-digit",
    hour: "2-digit",
    minute: "2-digit"
  } : {
    day: "2-digit",
    month: "2-digit",
    year: "2-digit",
    hour: "2-digit",
    minute: "2-digit"
  }).format(date);
}

function fullTime(iso) {
  const then = Date.parse(iso || "");
  if (!iso || Number.isNaN(then)) return "";
  return new Intl.DateTimeFormat(wwText('pt-BR', 'en'), {
    day: "2-digit",
    month: "2-digit",
    year: "numeric",
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit"
  }).format(new Date(then));
}

function relativeTime(iso) {
  const then = Date.parse(iso || "");
  if (!iso || Number.isNaN(then)) return "—";
  const delta = Date.now() - then;
  if (delta < 0) return formatWhen(iso) || wwText('agora', 'now');
  const sec = Math.floor(delta / 1000);
  if (sec < 45) return wwText('há poucos segundos', 'a few seconds ago');
  const min = Math.floor(sec / 60);
  if (min < 60) return wwText(`há ${min} min`, `${min} min ago`);
  const hour = Math.floor(min / 60);
  if (hour < 24) return wwText(`há ${hour} h`, `${hour} h ago`);
  const day = Math.floor(hour / 24);
  if (day < 7) return wwText(`há ${day} d`, `${day} d ago`);
  return formatWhen(iso);
}

function timeTag(iso, exact) {
  if (!iso || Number.isNaN(Date.parse(iso))) return "—";
  const text = exact ? formatWhen(iso) : relativeTime(iso);
  return `<time datetime="${esc(iso)}" title="${esc(fullTime(iso))}">${esc(text)}</time>`;
}

function dayKey(iso) {
  const then = Date.parse(iso || "");
  if (!iso || Number.isNaN(then)) return "";
  return new Date(then).toISOString().slice(0, 10);
}

function dayLabel(day) {
  return new Intl.DateTimeFormat(wwText('pt-BR', 'en'), {
    day: "2-digit", month: "2-digit", timeZone: "UTC"
  }).format(new Date(day));
}

function successRate(runs) {
  const terminal = runs.filter((run) => ["succeeded", "failed", "cancelled"].includes(run.status));
  if (!terminal.length) return null;
  const ok = terminal.filter((run) => run.status === "succeeded").length;
  const pct = Math.round((ok / terminal.length) * 100);
  return { ok, total: terminal.length, pct, text: `${pct}% · ${ok} ${wwText('de', 'of')} ${terminal.length}` };
}

function jobForStep(run, step) {
  if (step.job_id) return jobById(step.job_id);
  return state.jobs.find((item) => item.trigger_id === run.id && item.step_key === step.key && !item.superseded) || null;
}

function jobsOf(run) {
  return (run.steps || []).map((step) => jobForStep(run, step)).filter(Boolean);
}

function runDurationMs(run) {
  const jobs = jobsOf(run);
  if (!jobs.length) return null;
  if (jobs.some((job) => ["running", "queued", "waiting_approval"].includes(job.status))) return null;
  const spans = jobs.map((job) => durationMs(job.started_at, job.finished_at));
  if (spans.some((value) => value == null)) return null;
  const starts = jobs.map((job) => Date.parse(job.started_at));
  const ends = jobs.map((job) => Date.parse(job.finished_at));
  if (starts.some(Number.isNaN) || ends.some(Number.isNaN)) return null;
  return Math.max(...ends) - Math.min(...starts);
}

function analyzeDag(steps) {
  const valid = (steps || []).filter((step) => step && step.key);
  const byKey = new Map(valid.map((step) => [step.key, step]));
  const depth = new Map();
  let hasCycle = false;

  function walk(key, stack) {
    if (depth.has(key)) return depth.get(key);
    if (stack.has(key)) {
      hasCycle = true;
      return 0;
    }
    const step = byKey.get(key);
    const needs = Array.isArray(step && step.needs) ? step.needs : listField(step && step.needs);
    if (!needs.length) {
      depth.set(key, 0);
      return 0;
    }
    const nextStack = new Set(stack);
    nextStack.add(key);
    let max = 0;
    needs.forEach((need) => {
      if (byKey.has(need)) max = Math.max(max, walk(need, nextStack) + 1);
    });
    depth.set(key, max);
    return max;
  }

  valid.forEach((step) => walk(step.key, new Set()));
  const cols = [];
  valid.forEach((step) => {
    const index = depth.get(step.key) || 0;
    if (!cols[index]) cols[index] = [];
    cols[index].push(step);
  });
  const compactCols = cols.filter(Boolean);
  const stageByKey = new Map();
  compactCols.forEach((col, stageIdx) => {
    col.forEach((step) => {
      stageByKey.set(step.key, {
        stage: stageIdx + 1,
        parallel: col.length > 1,
        siblings: col.length
      });
    });
  });
  return { cols: compactCols, stageByKey, hasCycle };
}

function levelColumns(steps) {
  return analyzeDag(steps).cols;
}

function miniDagSummary(pipeline) {
  const steps = pipeline.steps || [];
  if (!steps.length) return `<span class="micro-tag">${wwText('0 etapas', '0 steps')}</span>`;
  const cols = levelColumns(steps);
  const stageLabels = cols.map((col) => {
    if (col.length === 1) return col[0].key;
    if (col.length === 2) return `${col[0].key} ∥ ${col[1].key}`;
    return `${col[0].key} +${col.length - 1}`;
  });
  const fullFlow = stageLabels.join(" → ");
  const compactFlow = stageLabels.length > 4
    ? `${stageLabels[0]} → ${stageLabels[1]} → … → ${stageLabels[stageLabels.length - 1]}`
    : fullFlow;

  const tags = [];
  tags.push(`<span class="dag-mini" title="${esc(fullFlow)}">${esc(compactFlow)}</span>`);
  tags.push(`<span class="micro-tag">${steps.length} ${steps.length === 1 ? wwText('etapa', 'step') : wwText('etapas', 'steps')}</span>`);
  if (pipeline.every_seconds) {
    tags.push(`<span class="micro-tag micro-teal">${wwText('a cada', 'every')} ${esc(pipeline.every_seconds)}s</span>`);
  } else if (pipeline.schedule && pipeline.schedule.cron) {
    tags.push(`<span class="micro-tag micro-teal">${esc(pipeline.schedule.cron)}</span>`);
  }
  const branches = Array.isArray(pipeline.branches) ? pipeline.branches.filter(Boolean) : [];
  if (branches.length) {
    tags.push(`<span class="micro-tag">${branches.length === 1 ? wwText('branch', 'branch') : wwText('branches', 'branches')}: ${esc(branches.join(", "))}</span>`);
  }
  if (pipeline.origin === "git") {
    const fp = normalizeManifestFilePath(pipeline.file_path);
    const gitLabel = `GitOps: ${pipeline.provider || "git"}:${pipeline.repo || "—"}${fp !== ".wally.json" ? ` · ${fp}` : ""}`;
    tags.push(`<span class="micro-tag micro-elixir" title="${esc(`GitOps: ${pipeline.provider || "git"}:${pipeline.repo || "—"} · ${fp}`)}">${esc(gitLabel)}</span>`);
  } else if (pipeline.provider && pipeline.repo) {
    const fp = normalizeManifestFilePath(pipeline.file_path);
    tags.push(`<span class="micro-tag">${esc(`${pipeline.provider}:${pipeline.repo}${fp !== ".wally.json" ? ` · ${fp}` : ""}`)}</span>`);
  } else {
    const sourceStep = steps.find((step) => step && step.source && step.source.provider);
    if (sourceStep) {
      const prov = providerNames[sourceStep.source.provider] || sourceStep.source.provider;
      tags.push(`<span class="micro-tag">${esc(prov)}</span>`);
    }
  }
  return `<div class="pipe-summary">${tags.join("")}</div>`;
}

function sparkSummary(runs) {
  const ok = runs.filter((run) => run.status === "succeeded").length;
  const bad = runs.filter((run) => run.status === "failed" || run.status === "cancelled").length;
  const other = runs.length - ok - bad;
  const parts = [
    `${ok} ${ok === 1 ? wwText('concluída', 'succeeded') : wwText('concluídas', 'succeeded')}`,
    `${bad} ${bad === 1 ? wwText('com falha ou cancelada', 'failed or cancelled') : wwText('com falha ou canceladas', 'failed or cancelled')}`
  ];
  if (other) parts.push(`${other} ${wwText('em aberto', 'pending')}`);
  return parts.join(", ");
}

function sparkline(runs, seed) {
  const recent = runs.slice(0, 16);
  if (!recent.length) return `<span class="spark-caption">${wwText('Sem execuções', 'No runs')}</span>`;
  const ordered = recent.slice().reverse();
  const hatch = `hatch-${String(seed).replace(/[^a-zA-Z0-9_-]/g, "")}`;
  const durations = ordered.map((run) => runDurationMs(run));
  const known = durations.filter((value) => value != null);
  const max = known.length ? Math.max(...known) : 0;
  const width = ordered.length * 12;
  const bars = ordered.map((run, index) => {
    const x = index * 12;
    const label = statusLabel[run.status] || run.status || wwText('sem estado', 'no status');
    const ms = durations[index];
    const terminal = run.status === "succeeded" || run.status === "failed" || run.status === "cancelled";
    let barH = terminal ? 16 : 10;
    if (ms != null && max > 0) barH = 6 + Math.round((ms / max) * 16);
    const y = 26 - barH;
    const title = `${label}${ms == null ? "" : `, ${formatDuration(ms)}`}`;
    if (run.status === "succeeded") {
      return `<rect x="${x}" y="${y}" width="8" height="${barH}" rx="1.5" fill="var(--chart-ok)"><title>${esc(title)}</title></rect>`;
    }
    if (run.status === "failed" || run.status === "cancelled") {
      return `<rect x="${x}" y="${y}" width="8" height="${barH}" rx="1.5" fill="url(#${hatch})" stroke="var(--bad-strong)" stroke-width="1"><title>${esc(title)}</title></rect>`;
    }
    return `<rect x="${x}" y="${y}" width="8" height="${barH}" rx="1.5" fill="none" stroke="var(--control-border)" stroke-width="1.5"><title>${esc(title)}</title></rect>`;
  }).join("");
  const summary = sparkSummary(recent);
  const sequence = ordered.map((run, index) => {
    const label = statusLabel[run.status] || run.status || wwText('sem estado', 'no status');
    const ms = durations[index];
    return ms == null ? label : `${label} ${formatDuration(ms)}`;
  }).join(", ");
  return `<div class="spark-wrap"><svg class="spark" role="img" width="${width}" height="28" viewBox="0 0 ${width} 28" aria-label="${wwText('Últimas execuções, da mais antiga à mais nova', 'Recent runs, oldest to newest')}: ${esc(sequence)}. ${esc(summary)}"><desc>${esc(summary)}</desc><defs><pattern id="${hatch}" patternUnits="userSpaceOnUse" width="4" height="4"><path d="M-1,1 l2,-2 M0,4 l4,-4 M3,5 l2,-2" stroke="var(--bad-strong)" stroke-width="1"/></pattern></defs><line x1="0" y1="26.5" x2="${width}" y2="26.5" stroke="var(--card-border)" stroke-width="1"/>${bars}</svg></div>`;
}

function lineChart(id, title, points, unit, mode, theme) {
  const isCrimson = theme === "crimson" || mode === "time";
  const strokeColor = isCrimson ? "var(--chart-latency)" : "var(--chart-ok)";
  const themeCls = isCrimson ? "theme-crimson" : "theme-emerald";
  const gradId = `${id}-area`;
  const last = points.length ? points[points.length - 1] : null;
  const headline = last ? (last.display || last.text) : "—";
  const when = last ? last.label : wwText('sem dados', 'no data');
  const head = `<header class="chart-head"><div><h2 id="${id}">${esc(title)}</h2><p class="chart-period">${wwText('disparos gravados', 'recorded runs')}</p></div><p class="chart-now"><span class="num">${esc(headline)}</span><span>${esc(when)}</span></p></header>`;
  if (!points.length) {
    return `<section class="card chart-card ${themeCls}" aria-labelledby="${id}">${head}<p class="empty">${wwText('Sem disparos gravados para este gráfico.', 'No runs recorded for this chart.')}</p></section>`;
  }
  const yMax = mode === "pct" ? 100 : Math.max(...points.map((point) => point.y), 1);
  const pctX = (index) => (points.length === 1 ? 50 : (index * 100) / (points.length - 1));
  const pctY = (value) => ((yMax - value) * 100) / (yMax || 1);
  const ticks = mode === "pct" ? [100, 50, 0] : [yMax, yMax / 2, 0];
  const yTicksHtml = ticks.map((tick) => {
    const label = mode === "pct" ? `${Math.round(tick)}%` : formatDuration(tick * 1000);
    return `<span>${esc(label)}</span>`;
  }).join("");
  const gridLines = [0, 50, 100].map((yVal) => (
    `<line x1="0" y1="${yVal}" x2="1000" y2="${yVal}" stroke="var(--hairline)" stroke-width="1" vector-effect="non-scaling-stroke" />`
  )).join("");
  const line = points.map((point, index) => (
    `${index ? "L" : "M"}${(pctX(index) * 10).toFixed(2)} ${pctY(point.y).toFixed(2)}`
  )).join(" ");
  const defs = `<defs><linearGradient id="${esc(gradId)}" gradientUnits="userSpaceOnUse" x1="0" y1="0" x2="0" y2="100"><stop class="chart-stop-top" offset="0%" stop-color="${strokeColor}" stop-opacity="0.22" /><stop class="chart-stop-bot" offset="100%" stop-color="${strokeColor}" stop-opacity="0" /></linearGradient></defs>`;
  const area = points.length > 1
    ? `<path d="${line} L${(pctX(points.length - 1) * 10).toFixed(2)} 100 L${(pctX(0) * 10).toFixed(2)} 100 Z" fill="url(#${esc(gradId)})" />`
    : "";
  const dots = points.map((point, index) => {
    const lastDot = index === points.length - 1;
    const cx = `${pctX(index).toFixed(2)}%`;
    const cy = `${pctY(point.y).toFixed(2)}%`;
    const r = lastDot ? "5" : "4";
    const ringR = lastDot ? "5.75" : "4.5";
    const lastCls = lastDot ? " is-last" : "";
    return `<g><circle class="chart-dot${lastCls}" cx="${cx}" cy="${cy}" r="${r}"><title>${esc(point.label)}: ${esc(point.text)}</title></circle><circle class="chart-dot-ring${lastCls}" cx="${cx}" cy="${cy}" r="${ringR}" /></g>`;
  }).join("");
  const step = points.length > 8 ? Math.ceil(points.length / 8) : 1;
  const xLabels = points.map((point, index) => {
    const isLast = index === points.length - 1;
    if (!isLast && index % step !== 0) return "";
    if (!isLast && step > 1 && (points.length - 1) - index < Math.ceil(step * 0.6)) return "";
    const anchor = points.length === 1
      ? "middle"
      : index === 0
        ? "start"
        : isLast
          ? "end"
          : "middle";
    return `<text class="chart-xtext" x="${pctX(index).toFixed(2)}%" y="14" text-anchor="${anchor}">${esc(point.label)}</text>`;
  }).join("");
  const described = points.map((point) => `${point.label}: ${point.text}`).join("; ");
  const summary = `${title}. ${wwText('Período fixo: disparos gravados por dia UTC.', 'Fixed period: recorded runs by UTC day.')} ${unit}. ${described}. ${wwText('Valor em destaque', 'Highlighted value')}: ${headline} ${wwText('em', 'on')} ${when}.`;
  return `<section class="card chart-card ${themeCls}" aria-labelledby="${id}">${head}<div class="chart-frame" role="img" aria-label="${esc(summary)}"><div class="chart-main"><div class="chart-yaxis" aria-hidden="true">${yTicksHtml}</div><div class="chart-stage"><svg class="chart-plot" viewBox="0 0 1000 100" preserveAspectRatio="none" aria-hidden="true" focusable="false">${defs}${gridLines}${area}<path d="${line}" fill="none" stroke="${strokeColor}" stroke-width="2.25" vector-effect="non-scaling-stroke" stroke-linejoin="round" stroke-linecap="round" /></svg><svg class="chart-dots" aria-hidden="true" focusable="false">${dots}</svg></div></div><div class="chart-xaxis" aria-hidden="true"><svg class="chart-xaxis-svg" aria-hidden="true" focusable="false">${xLabels}</svg></div></div></section>`;
}

function selectedJob() {
  if (!state.selected) return null;
  if (state.selected.jobId) return jobById(state.selected.jobId);
  const run = selectedRun();
  if (!run || !state.selected.stepKey) return null;
  return state.jobs.find((item) => item.trigger_id === run.id && item.step_key === state.selected.stepKey && !item.superseded) || null;
}

function stripAnsiCodes(str) {
  return String(str ?? "")
    .replace(/\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)/g, "")
    .replace(/\x1b\[[0-9;?]*[A-Za-z]/g, "")
    .replace(/\r(?!\n)/g, "");
}

function sanitizeLogControlChars(str) {
  return String(str ?? "")
    .replace(/\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)/g, "")
    .replace(/\x1b\[[0-9;?]*[A-LN-Za-ln-z]/g, "")
    .replace(/\r(?!\n)/g, "");
}

function renderAnsiSafeHtml(rawText, query) {
  const cleaned = sanitizeLogControlChars(rawText);
  if (!cleaned.includes("\x1b[")) {
    return highlightLogText(cleaned, query);
  }
  const st = {
    bold: false,
    dim: false,
    italic: false,
    underline: false,
    fg: "",
    bg: ""
  };
  const sgrRegex = /\x1b\[([0-9;]*)m/g;
  let lastIdx = 0;
  let out = "";
  let match = sgrRegex.exec(cleaned);

  const emitChunk = (chunk) => {
    if (!chunk) return;
    const cls = [];
    if (st.bold) cls.push("ansi-bold");
    if (st.dim) cls.push("ansi-dim");
    if (st.italic) cls.push("ansi-italic");
    if (st.underline) cls.push("ansi-underline");
    if (st.fg) cls.push(st.fg);
    if (st.bg) cls.push(st.bg);
    const inner = highlightLogText(chunk, query);
    out += cls.length ? `<span class="${cls.join(" ")}">${inner}</span>` : inner;
  };

  while (match !== null) {
    emitChunk(cleaned.slice(lastIdx, match.index));
    const codes = match[1] === "" ? [0] : match[1].split(";").map((c) => Number(c || 0));
    for (let i = 0; i < codes.length; i += 1) {
      const c = codes[i];
      if (c === 0) {
        st.bold = false;
        st.dim = false;
        st.italic = false;
        st.underline = false;
        st.fg = "";
        st.bg = "";
      } else if (c === 1) st.bold = true;
      else if (c === 2) st.dim = true;
      else if (c === 3) st.italic = true;
      else if (c === 4) st.underline = true;
      else if (c === 22) { st.bold = false; st.dim = false; }
      else if (c === 23) st.italic = false;
      else if (c === 24) st.underline = false;
      else if (c >= 30 && c <= 37) st.fg = `ansi-fg-${c - 30}`;
      else if (c === 39) st.fg = "";
      else if (c >= 90 && c <= 97) st.fg = `ansi-fg-b${c - 90}`;
      else if (c >= 40 && c <= 47) st.bg = `ansi-bg-${c - 40}`;
      else if (c === 49) st.bg = "";
      else if (c >= 100 && c <= 107) st.bg = `ansi-bg-b${c - 100}`;
      else if (c === 38 || c === 48) {
        const isFg = c === 38;
        const mode = codes[i + 1];
        if (mode === 5 && typeof codes[i + 2] === "number") {
          const idx = codes[i + 2];
          if (idx >= 0 && idx <= 7) {
            if (isFg) st.fg = `ansi-fg-${idx}`;
            else st.bg = `ansi-bg-${idx}`;
          } else if (idx >= 8 && idx <= 15) {
            if (isFg) st.fg = `ansi-fg-b${idx - 8}`;
            else st.bg = `ansi-bg-b${idx - 8}`;
          }
          i += 2;
        } else if (mode === 2) {
          i += 4;
        }
      }
    }
    lastIdx = sgrRegex.lastIndex;
    match = sgrRegex.exec(cleaned);
  }
  emitChunk(cleaned.slice(lastIdx));
  return out;
}

function rawLogLines(job) {
  const raw = effectiveJobLogText(job);
  if (!job || !raw) return [];
  const lines = String(raw).split("\n");
  if (lines.length > 1 && lines[lines.length - 1] === "") lines.pop();
  return lines.map((text, index) => ({ lineNo: index + 1, text, plain: stripAnsiCodes(text) }));
}

function filteredLogEntries(job, ignoreFilter) {
  const all = rawLogLines(job);
  const query = ignoreFilter ? "" : String(state.logFilter || "").trim().toLowerCase();
  if (!query) return { allCount: all.length, entries: all };
  const entries = all.filter((entry) => entry.plain.toLowerCase().includes(query));
  return { allCount: all.length, entries };
}

function visibleLog() {
  const job = selectedJob();
  if (!job) return "";
  const { entries } = filteredLogEntries(job);
  return entries.map((entry) => entry.plain).join("\n");
}

function copySource() {
  const text = visibleLog();
  if (text) return text;
  if (String(state.logFilter || "").trim()) return "";
  const job = selectedJob();
  if (!job && state.selected && state.selected.stepKey) return wwText("Ainda não executou.", "Has not run yet.");
  if (job && !effectiveJobLogText(job)) return wwText("Sem saída ainda.", "No output yet.");
  return "";
}

function highlightLogText(text, query) {
  if (!query) return esc(text);
  const regex = new RegExp(`(${escRegExp(query)})`, "gi");
  return String(text).split(regex).map((part, idx) => (idx % 2 === 1 ? `<mark class="log-hit">${esc(part)}</mark>` : esc(part))).join("");
}

function resolveStepSpec(run, stepKey) {
  const fromRun = ((run && run.steps) || []).find((item) => item.key === stepKey) || {};
  const graphSteps = (run && state.graphs[run.id]) || [];
  const fromGraph = graphSteps.find((item) => item.key === stepKey) || {};
  const pipeline = run && state.pipelines.find((item) => item.id === run.pipeline_id);
  const fromPipe = ((pipeline && pipeline.steps) || []).find((item) => item.key === stepKey) || {};
  const pickList = (a, b, c) => (Array.isArray(a) ? a : Array.isArray(b) ? b : Array.isArray(c) ? c : []);
  return {
    ...fromPipe,
    ...fromGraph,
    ...fromRun,
    key: stepKey || fromRun.key || fromPipe.key || "",
    name: fromRun.name || fromGraph.name || fromPipe.name || stepKey || "",
    commands: pickList(
      Array.isArray(fromRun.commands) ? fromRun.commands : (fromRun.run ? runSpecToDisplayLines(fromRun.run) : null),
      Array.isArray(fromGraph.commands) ? fromGraph.commands : (fromGraph.run ? runSpecToDisplayLines(fromGraph.run) : null),
      Array.isArray(fromPipe.commands) ? fromPipe.commands : (fromPipe.run ? runSpecToDisplayLines(fromPipe.run) : null)
    ),
    paths: pickList(fromRun.paths, fromGraph.paths, fromPipe.paths),
    needs: pickList(fromRun.needs, fromGraph.needs, fromPipe.needs),
    source: fromRun.source || fromGraph.source || fromPipe.source || null,
    image: fromRun.image || fromGraph.image || fromPipe.image || "",
    timeout_seconds: fromRun.timeout_seconds || fromGraph.timeout_seconds || fromPipe.timeout_seconds || 60,
    if: fromRun.if || fromGraph.if || fromPipe.if || "success",
    continue_on_error: Boolean(fromRun.continue_on_error ?? fromGraph.continue_on_error ?? fromPipe.continue_on_error),
    approval: gateApprovalValue(fromRun.approval ?? fromGraph.approval ?? fromPipe.approval),
    runs_on: pickList(fromRun.runs_on, fromGraph.runs_on, fromPipe.runs_on)
  };
}

function deriveForensicMeta(run, stepSpec, job, isSkippedStep) {
  const origin = (run && run.kind) || (job && job.kind) || "manual";
  const triggerText = run ? `${run.id} · ${origin}` : origin;
  const attempt = (job && job.attempt) || 1;
  const runnerName = (job && (job.runner_name || job.runner_id)) || "";
  const rawSlotText = job && Number.isInteger(job.scheduler_slot)
    ? `slot #${String(job.scheduler_slot).padStart(2, "0")}`
    : (isGateApproval(stepSpec.approval) || (job && job.status === "waiting_approval"))
      ? "gate"
      : (job && job.unmatched_runs_on)
        ? wwText("sem runner compatível", "no matching runner")
        : (job && job.status === "queued")
          ? "fila"
          : "—";
  const slotText = runnerName && rawSlotText !== "—"
    ? `${runnerName} · ${rawSlotText}`
    : (runnerName || rawSlotText);

  const exitVal = job ? (job.exit_code ?? (job.status === "succeeded" ? 0 : "—")) : "—";
  const exitIsOk = exitVal === 0;
  const exitIsBad = (typeof exitVal === "number" && exitVal !== 0) || Boolean(job && (job.error || job.status === "failed"));

  const waitMs = job && job.inserted_at && job.started_at ? durationMs(job.inserted_at, job.started_at) : null;
  const insertedClock = job && job.inserted_at ? formatClockUtc(job.inserted_at) : "";
  const queueText = waitMs !== null
    ? `${formatPreciseDuration(waitMs)}${insertedClock ? ` (${insertedClock} UTC)` : ""}`
    : insertedClock
      ? `desde ${insertedClock} UTC`
      : "—";
  const queueTitle = job && job.inserted_at ? `Entrou na fila: ${fullTime(job.inserted_at)} (${job.inserted_at})` : "";

  const startClock = job && job.started_at ? formatClockUtc(job.started_at) : "";
  const endClock = job && job.finished_at ? formatClockUtc(job.finished_at) : "";
  const execMs = job ? durationMs(job.started_at, job.finished_at) : null;
  let spanText = "—";
  if (startClock && endClock) {
    spanText = `${startClock} → ${endClock} (${formatPreciseDuration(execMs)})`;
  } else if (startClock) {
    spanText = `${startClock} → ${wwText("em curso", "in progress")}`;
  } else if (isSkippedStep) {
    spanText = wwText("pulado", "skipped");
  }
  const spanTitle = [
    job && job.started_at ? `${wwText("Início:", "Start:")} ${fullTime(job.started_at)} (${job.started_at})` : "",
    job && job.finished_at ? `${wwText("Fim:", "End:")} ${fullTime(job.finished_at)} (${job.finished_at})` : ""
  ].filter(Boolean).join(" · ");

  const jobOciRuntime = (job && job.runner_oci_runtime && job.runner_oci_runtime !== "none")
    ? job.runner_oci_runtime
    : activeOciRuntimeName();
  const executorText = isGateApproval(stepSpec.approval)
    ? wwText("gate manual", "manual gate")
    : stepSpec.image
      ? `${jobOciRuntime || "oci"} (${stepSpec.image})`
      : (job && job.runner_oci_runtime && job.runner_oci_runtime !== "none" ? `sh (${job.runner_oci_runtime})` : wwText("sh local", "local sh"));
  const timeoutText = isGateApproval(stepSpec.approval)
    ? (job && job.approval_expires_at ? `${wwText("até", "until")} ${fullTime(job.approval_expires_at)}` : "manual")
    : `${stepSpec.timeout_seconds || 60}s`;
  const condParts = [`if: ${stepSpec.if || "success"}`];
  if (stepSpec.continue_on_error) condParts.push("continue_on_error");
  if ((stepSpec.needs || []).length) condParts.push(`needs: ${stepSpec.needs.join(",")}`);
  const effectiveRunsOn = (job && Array.isArray(job.runs_on) && job.runs_on.length)
    ? job.runs_on
    : (Array.isArray(stepSpec.runs_on) ? stepSpec.runs_on : []);
  if (effectiveRunsOn.length) condParts.push(`runs_on: ${effectiveRunsOn.join(",")}`);
  const condText = condParts.join(" · ");

  const src = stepSpec.source;
  const srcState = job && job.source_status ? job.source_status : "";
  let sourceText = wwText("sem SCM", "no SCM");
  if (src && src.provider) {
    sourceText = `${src.provider}:${src.repo}@${src.revision}${srcState ? ` (${srcState})` : ""}`;
  } else if (srcState) {
    sourceText = `status: ${srcState}`;
  }

  const paths = Array.isArray(stepSpec.paths) ? stepSpec.paths.filter(Boolean) : [];
  const artifactsText = paths.length ? paths.join(", ") : wwText("nenhum", "none");

  return {
    jobId: job ? job.id : "—",
    triggerText,
    attempt,
    slotText,
    exitVal,
    exitIsOk,
    exitIsBad,
    queueText,
    queueTitle,
    spanText,
    spanTitle,
    executorText,
    timeoutText,
    condText,
    sourceText,
    sourceStatus: srcState,
    artifactsText,
    commands: Array.isArray(stepSpec.commands) ? stepSpec.commands.filter(Boolean) : []
  };
}

function buildLogMetaHtml(meta, job) {
  const exitBadgeCls = meta.exitIsOk ? "log-exit-ok" : meta.exitIsBad ? "log-exit-bad" : "";
  const exitSuffix = job && job.error ? ` · ${job.error}` : "";
  const exitHtml = exitBadgeCls
    ? `<span class="${exitBadgeCls}">${esc(meta.exitVal)}</span>${exitSuffix ? ` <b>${esc(job.error)}</b>` : ""}`
    : esc(String(meta.exitVal));

  const cells = [
    ["Job ID", esc(meta.jobId), meta.jobId],
    ["Trigger", esc(meta.triggerText), meta.triggerText],
    ["Runner / Slot", esc(`#${meta.attempt} · ${meta.slotText}`), `${wwText("Tentativa", "Attempt")} #${meta.attempt} · ${meta.slotText}`],
    ["Exit code", exitHtml, `${meta.exitVal}${exitSuffix}`],
    [wwText("Fila", "Queue"), esc(meta.queueText), meta.queueTitle || meta.queueText],
    [wwText("Início → Fim (UTC)", "Start → end (UTC)"), esc(meta.spanText), meta.spanTitle || meta.spanText],
    ["Runtime / Timeout", esc(`${meta.executorText} · ${meta.timeoutText}`), `${meta.executorText} · timeout ${meta.timeoutText}`],
    [wwText("Condição", "Condition"), esc(meta.condText), meta.condText],
    [wwText("Fonte SCM", "SCM source"), esc(meta.sourceText), meta.sourceText],
    [wwText("Artefatos", "Artifacts"), esc(meta.artifactsText), meta.artifactsText]
  ];

  return `<div class="log-meta-grid" aria-label="${wwText("Metadados forenses da execução", "Forensic run metadata")}">${
    cells.map(([k, htmlVal, title]) => (
      `<div class="log-meta-item"><span class="log-meta-k">${esc(k)}</span><span class="log-meta-v" title="${esc(title)}">${htmlVal}</span></div>`
    )).join("")
  }</div>`;
}

function normalizeLogCommand(cmd) {
  return String(cmd || "").replace(/\r\n/g, "\n");
}

function commandIsMultiline(cmd) {
  return normalizeLogCommand(cmd).includes("\n");
}

function formatLogCommandHtml(cmd) {
  const text = normalizeLogCommand(cmd);
  if (commandIsMultiline(text)) {
    return `<pre class="log-cmd-script"><code>$ ${esc(text)}</code></pre>`;
  }
  return `<code>$ ${esc(text)}</code>`;
}

function commandScriptContinuationSet(commands) {
  const set = new Set();
  (commands || []).forEach((cmd) => {
    normalizeLogCommand(cmd).split("\n").forEach((line, idx) => {
      if (idx === 0 || line === "") return;
      set.add(line);
    });
  });
  return set;
}

function stepCommandsForJob(job) {
  const run = selectedRun();
  const stepKey = (job && job.step_key) || (state.selected && state.selected.stepKey) || "";
  if (!run || !stepKey) return [];
  const stepSpec = resolveStepSpec(run, stepKey);
  return Array.isArray(stepSpec.commands) ? stepSpec.commands.filter(Boolean) : [];
}

function buildLogCommandsHtml(commands) {
  if (!commands || !commands.length) return "";
  const multiline = commands.some(commandIsMultiline);
  if (commands.length === 1 && multiline) {
    return `<div class="log-cmds-bar is-multiline"><span class="log-meta-k">${wwText("Comandos", "Commands")}</span>${formatLogCommandHtml(commands[0])}</div>`;
  }
  if (commands.length <= 2 && !multiline) {
    const inline = commands.map((cmd) => formatLogCommandHtml(cmd)).join('<span class="log-cmd-sep" aria-hidden="true">·</span>');
    return `<div class="log-cmds-bar"><span class="log-meta-k">${wwText("Comandos", "Commands")}</span><div class="log-cmds-inline">${inline}</div></div>`;
  }
  const items = commands.map((cmd) => `<li>${formatLogCommandHtml(cmd)}</li>`).join("");
  const firstLine = normalizeLogCommand(commands[0]).split("\n")[0];
  const open = state.logCmdsOpen || multiline ? " open" : "";
  const more = commands.length > 1
    ? `<span class="log-cmds-more">+${commands.length - 1} ${wwText("comandos", "commands")}</span>`
    : `<span class="log-cmds-more">${normalizeLogCommand(commands[0]).split("\n").length} ${wwText("linhas", "lines")}</span>`;
  return `<details class="log-cmds"${open}>
    <summary><span class="log-meta-k">${wwText("Comandos", "Commands")} (${commands.length})</span><code>$ ${esc(firstLine)}</code>${more}</summary>
    <ol class="log-cmds-list">${items}</ol>
  </details>`;
}

function diagnosticReportText() {
  const run = selectedRun();
  const job = selectedJob();
  const stepKey = (state.selected && state.selected.stepKey) || (job && job.step_key) || "";
  if (!run && !job && !stepKey) return copySource();
  const ctx = run ? runStepContext(run) : null;
  const isSkippedStep = Boolean(!job && ctx && stepKey && ctx.skippedKeys.has(stepKey));
  const stepSpec = resolveStepSpec(run, stepKey);
  const meta = deriveForensicMeta(run, stepSpec, job, isSkippedStep);
  const statusStr = job ? job.status : (isSkippedStep ? "skipped" : "not_started");
  const header = [
    wwText("# Wally West — Diagnóstico Forense de Step", "# Wally West — Forensic step diagnosis"),
    `pipeline: ${(run && (run.pipeline_name || run.pipeline_id)) || "—"}`,
    `trigger: ${meta.triggerText}`,
    `step: ${stepSpec.name || stepKey} (${stepKey || "—"})`,
    `job_id: ${meta.jobId}`,
    `status: ${statusStr}`,
    `attempt: #${meta.attempt} | slot: ${meta.slotText}`,
    `exit_code: ${meta.exitVal}${job && job.error ? ` | error: ${job.error}` : ""}`,
    `${wwText("fila", "queue")}: ${meta.queueText}`,
    `${wwText("execucao_utc", "execution_utc")}: ${meta.spanText}`,
    `runtime: ${meta.executorText} | timeout: ${meta.timeoutText}`,
    `${wwText("condicao", "condition")}: ${meta.condText}`,
    `${wwText("fonte_scm", "scm_source")}: ${meta.sourceText}`,
    `${wwText("artefatos", "artifacts")}: ${meta.artifactsText}`,
    meta.commands.length ? `${wwText("comandos", "commands")}: ${meta.commands.map((cmd) => `$ ${cmd}`).join(" ; ")}` : null,
    "---"
  ].filter(Boolean).join("\n");
  const body = copySource();
  return body ? `${header}\n${body}` : header;
}

function classifyLogLine(rest, job) {
  if (/^\[fim\]/i.test(rest)) {
    const endFailed = /\bstatus=(?:failed|cancelled)\b/i.test(rest)
      || /\bexit_code=(?!0(?:\b|\s|$))\S+/i.test(rest)
      || (!/\bstatus=succeeded\b/i.test(rest) && Boolean(job && (job.status === "failed" || job.status === "cancelled")));
    return endFailed ? " is-end-bad" : " is-end-ok";
  }
  if (
    /^\[erro\]/i.test(rest)
    || /\b(?:CLONE_FAILED|CONNECTOR_NOT_CONFIGURED|IMAGE_RUNTIME_UNAVAILABLE|JOB_CRASHED|INTERRUPTED)\b/.test(rest)
    || /\bexit_code=(?!0(?:\b|\s|$))\S+/i.test(rest)
  ) {
    return " is-err";
  }
  if (/^\[cmd(?:\s+[^\]]+)?\]/i.test(rest) || /^\$\s+/.test(rest)) {
    return " is-cmd";
  }
  if (/^\[(?:scm|step|artefato)(?:\s+[^\]]+)?\]/i.test(rest)) {
    return " is-phase";
  }
  return "";
}

function formatLogRestHtml(rest, query) {
  const plainRest = stripAnsiCodes(rest);
  const tagMatch = plainRest.match(/^(\[(?:scm|step|artefato|cmd(?:\s+[^\]]+)?|erro|fim)\])(.*)$/i);
  if (!tagMatch || rest.includes("\x1b[")) return renderAnsiSafeHtml(rest, query);
  return `<span class="log-tag">${highlightLogText(tagMatch[1], query)}</span>${renderAnsiSafeHtml(tagMatch[2], query)}`;
}

function formatLogBodyHtml(job, isSkippedStep, ignoreFilter) {
  const query = ignoreFilter ? "" : String(state.logFilter || "").trim();
  const { allCount, entries } = filteredLogEntries(job, ignoreFilter);
  if (!allCount) {
    if (query) return "";
    const cacheEntry = job && job.id ? state.jobLogs[job.id] : null;
    const isLoading = Boolean(cacheEntry && cacheEntry.loading);
    const msg = job
      ? (isLoading ? wwText("Carregando stream de log...", "Loading log stream...") : wwText("Sem saída gravada ainda.", "No output recorded yet."))
      : isSkippedStep
        ? wwText("Step pulado pela condição if do grafo.", "Step skipped by the graph if condition.")
        : wwText("Ainda não executou.", "Has not run yet.");
    return `<span class="log-empty-line">${esc(msg)}</span>`;
  }
  if (!entries.length) return "";
  const scriptLines = commandScriptContinuationSet(stepCommandsForJob(job));
  return entries.map(({ lineNo, text, plain }) => {
    const match = text.match(/^(\d{2}:\d{2}:\d{2}(?:\.\d+)?)(\s+)([\s\S]*)$/);
    const rest = match ? match[3] : text;
    const plainRest = match ? stripAnsiCodes(match[3]) : plain;
    let lineCls = classifyLogLine(plainRest, job);
    if (!lineCls && scriptLines.has(plainRest)) lineCls = " is-cmd";
    const contentHtml = match
      ? `<span class="log-ts">${highlightLogText(match[1], query)}</span>${esc(match[2])}${formatLogRestHtml(rest, query)}`
      : formatLogRestHtml(rest, query);
    return `<span class="log-line${lineCls}" data-line-no="${lineNo}"><span class="log-ln" aria-hidden="true">${lineNo}</span><span class="log-txt">${contentHtml}</span></span>`;
  }).join("\n");
}

function logCountLabel(job) {
  const query = String(state.logFilter || "").trim();
  const { allCount, entries } = filteredLogEntries(job);
  if (!allCount && job && typeof job.log_lines === "number" && job.log_lines > 0 && !query) {
    return `${job.log_lines} ${job.log_lines === 1 ? wwText("linha", "line") : wwText("linhas", "lines")}`;
  }
  if (query) return `${entries.length} ${wwText("de", "of")} ${allCount} ${allCount === 1 ? wwText("linha", "line") : wwText("linhas", "lines")}`;
  return `${allCount} ${allCount === 1 ? wwText("linha", "line") : wwText("linhas", "lines")}`;
}

function buildJobArtifactsStripHtml(job, stepSpec) {
  if (!job || !job.id) return "";
  const cache = state.jobArtifacts[job.id];
  const items = cache && Array.isArray(cache.items) ? cache.items : [];
  if (cache && cache.loading && !items.length) {
    return `<div class="artifacts-strip" aria-live="polite"><span class="artifacts-strip-k">${wwText("Artefatos do step", "Step artifacts")}</span><span class="hint">${wwText("Inspecionando artefatos gerados…", "Inspecting generated artifacts…")}</span></div>`;
  }
  if (!items.length) {
    if (isDemoHash() && stepSpec && Array.isArray(stepSpec.paths) && stepSpec.paths.length && job.status === "succeeded") {
      const demoPills = stepSpec.paths.map((p) => (
        `<span class="scope-badge is-pipe">${artifactIconSvg()} ${esc(p)}</span>`
      )).join("");
      return `<div class="artifacts-strip"><span class="artifacts-strip-k">${wwText("Artefatos do step", "Step artifacts")}</span><div class="artifacts-pills">${demoPills}</div></div>`;
    }
    return "";
  }
  const pills = items.map((item) => {
    const name = String(item.name || "");
    const sizeText = formatBytesHuman(item.size_bytes ?? item.size ?? 0);
    const sha8 = item.sha256 ? String(item.sha256).slice(0, 8) : "";
    const meta = sha8 ? `${sizeText} · ${sha8}` : sizeText;
    return `<button type="button" class="artifact-pill" data-action="download-artifact" data-download-artifact="${esc(name)}" data-job-id="${esc(job.id)}" data-focus-id="art-${esc(job.id)}-${esc(name)}" title="${wwText("Baixar", "Download")} ${esc(name)}${item.sha256 ? ` (SHA-256: ${esc(item.sha256)})` : ""}">
      ${artifactIconSvg()}
      <span class="artifact-name">${esc(name)}</span>
      <span class="artifact-meta num">${esc(meta)}</span>
    </button>`;
  }).join("");
  return `<div class="artifacts-strip" role="region" aria-label="${wwText("Artefatos disponíveis para download", "Artifacts available for download")}">
    <span class="artifacts-strip-k">${wwText("Artefatos do step", "Step artifacts")} (${items.length})</span>
    <div class="artifacts-pills">${pills}</div>
  </div>`;
}

function updateJobArtifactsSlotDom() {
  const slot = document.getElementById("log-artifacts-slot");
  if (!slot) return;
  const job = selectedJob();
  const run = selectedRun();
  const stepKey = (state.selected && state.selected.stepKey) || (job && job.step_key) || "";
  const stepSpec = resolveStepSpec(run, stepKey);
  slot.innerHTML = buildJobArtifactsStripHtml(job, stepSpec);
}

function buildGateAuditBannerHtml(job) {
  if (!job) return "";
  const approvedBy = job.approved_by || "";
  const rejectedBy = job.rejected_by || "";
  const note = job.approval_note || job.rejected_note || job.gate_note || "";
  if (!approvedBy && !rejectedBy && !note) return "";
  const isRejected = Boolean(rejectedBy) || (job.status === "failed" && !approvedBy && Boolean(note)) || (job.status === "cancelled" && !approvedBy && Boolean(note));
  const whoText = rejectedBy
    ? `${wwText("Gate rejeitado por", "Gate rejected by")} <strong>${esc(rejectedBy)}</strong>`
    : approvedBy
      ? `${wwText("Gate aprovado por", "Gate approved by")} <strong>${esc(approvedBy)}</strong>`
      : (isRejected ? wwText("Gate rejeitado", "Gate rejected") : wwText("Gate aprovado", "Gate approved"));
  const noteHtml = note ? `<span>· ${wwText("Nota", "Note")} / GMUD: <code>${esc(note)}</code></span>` : "";
  const whenHtml = job.finished_at ? `<span>· ${timeTag(job.finished_at, true)}</span>` : "";
  return `<div class="gate-audit-banner${isRejected ? " is-rejected" : ""}" role="status">${whoText} ${noteHtml} ${whenHtml}</div>`;
}

function buildGateGovernanceBarHtml(run, ctx) {
  if (!run) return "";
  const selJob = selectedJob();
  let gateJob = selJob && selJob.status === "waiting_approval" ? selJob : null;
  if (!gateJob && ctx && ctx.byKey) {
    for (const step of (run.steps || [])) {
      const candidate = ctx.byKey.get(step.key);
      if (candidate && candidate.status === "waiting_approval") {
        gateJob = candidate;
        break;
      }
    }
  }
  if (!gateJob) return "";
  const busy = state.gateDraft.busyJobId === gateJob.id;
  return `<section class="gate-gov-bar" role="region" aria-label="${wwText("Deliberação de gate manual para", "Manual gate decision for")} ${esc(gateJob.step_key)}">
    <div class="gate-gov-head">
      <span class="gate-gov-title">${statusGlyph("waiting_approval")}<span>${wwText("Gate aguardando deliberação", "Gate waiting for a decision")} · Step <code>${esc(gateJob.step_key)}</code></span></span>
      <span class="hint">${gateJob.approval_expires_at ? `${wwText("Prazo até", "Deadline")} ${esc(fullTime(gateJob.approval_expires_at))}. ` : ""}${wwText("Registra trilha auditável de operador e nota/GMUD no job. A identidade do aprovador vem da sessão.", "Records an auditable operator and note on the job. The approver identity comes from the session.")}</span>
    </div>
    <div class="gate-gov-grid">
      <label for="gate-actor">${wwText("Operador (opcional)", "Operator (optional)")}
        <input id="gate-actor" type="text" maxlength="80" placeholder="${wwText("ex.: ana.silva", "e.g. ana.silva")}" value="${esc(state.gateDraft.actor)}" autocomplete="off" ${busy ? "disabled" : ""} />
      </label>
      <label for="gate-note">${wwText("Nota / GMUD (opcional)", "Note / change ticket (optional)")}
        <input id="gate-note" type="text" maxlength="240" placeholder="${wwText("ex.: GMUD-2048 validada em homologação", "e.g. change ticket GMUD-2048 approved in staging")}" value="${esc(state.gateDraft.note)}" autocomplete="off" ${busy ? "disabled" : ""} />
      </label>
      <div class="gate-gov-actions">
        <button type="button" class="primary" data-action="submit-gate-decision" data-decision="approve" data-id="${esc(gateJob.id)}" data-focus-id="gate-approve-${esc(gateJob.id)}" ${busy ? "disabled" : ""}>${wwText("Aprovar gate", "Approve gate")}</button>
        <button type="button" class="secondary danger-btn" data-action="submit-gate-decision" data-decision="reject" data-id="${esc(gateJob.id)}" data-focus-id="gate-reject-${esc(gateJob.id)}" ${busy ? "disabled" : ""}>${wwText("Rejeitar gate", "Reject gate")}</button>
      </div>
    </div>
  </section>`;
}

function updateLogDockDom(autoScrollToEnd = false) {
  if (hasActiveLogSelection()) {
    logSelectionDirty = true;
    return;
  }
  const job = selectedJob();
  const run = selectedRun();
  const stepKey = (state.selected && state.selected.stepKey) || (job && job.step_key) || "";
  const ctx = run ? runStepContext(run) : null;
  const isSkippedStep = Boolean(ctx && stepKey && ctx.skippedKeys.has(stepKey));
  const body = document.getElementById("log-body");
  const note = document.getElementById("log-filter-note");
  const count = document.getElementById("log-count");
  const query = String(state.logFilter || "").trim();
  const { entries } = filteredLogEntries(job);
  if (body) {
    const wasAtBottom = body.scrollTop + body.clientHeight >= body.scrollHeight - 36;
    body.innerHTML = formatLogBodyHtml(job, isSkippedStep);
    if (autoScrollToEnd || (state.logAutoTail && job && job.status === "running" && wasAtBottom)) {
      body.scrollTop = body.scrollHeight;
    }
  }
  if (count) count.textContent = logCountLabel(job);
  if (note) note.textContent = query && !entries.length ? wwText("Nenhuma linha corresponde a esse filtro.", "No lines match this filter.") : "";
}

function jumpToFirstLogError() {
  const body = document.getElementById("log-body");
  if (!body) return;
  const errLine = body.querySelector(".log-line.is-err, .log-line.is-end-bad");
  if (!errLine) {
    announce(wwText("Nenhuma linha de erro encontrada no log atual.", "No error line found in the current log."));
    return;
  }
  state.logAutoTail = false;
  const tailBtn = document.querySelector('[data-action="toggle-log-tail"]');
  if (tailBtn) tailBtn.setAttribute("aria-pressed", "false");
  body.querySelectorAll(".log-line.is-flash-target").forEach((el) => el.classList.remove("is-flash-target"));
  errLine.classList.add("is-flash-target");
  const reduce = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  errLine.scrollIntoView({ behavior: reduce ? "auto" : "smooth", block: "center" });
  const ln = errLine.dataset.lineNo || "";
  announce(ln ? wwText(`Foco movido para o primeiro erro na linha ${ln}.`, `Focus moved to the first error on line ${ln}.`) : wwText("Movido para o primeiro erro do log.", "Moved to the first error in the log."));
}

function logDock(run, ctx) {
  const stepKey = (state.selected && state.selected.stepKey) || "";
  const job = selectedJob();
  if (!stepKey && !job) return "";
  if (job) {
    ensureJobLogLoaded(job, false);
    ensureJobArtifactsLoaded(job);
  }
  const key = stepKey || (job && job.step_key) || "";
  const stepSpec = resolveStepSpec(run, key);
  const name = stepSpec.name || stepSpec.key;
  const dur = formatDuration(job ? durationMs(job.started_at, job.finished_at) : null);
  const isSkippedStep = Boolean(!job && ctx && ctx.skippedKeys.has(key));
  const statusText = job
    ? (statusLabel[job.status] || job.status)
    : isSkippedStep
      ? (stepSpec.if && stepSpec.if !== "success" ? `${wwText("Pulado", "Skipped")} · if: ${stepSpec.if}` : wwText("Pulado", "Skipped"))
      : wwText("Não executou", "Did not run");
  const tone = job ? toneKey(job.status) : (isSkippedStep ? "skipped" : "none");
  const filtered = String(state.logFilter || "").trim();
  const { entries } = filteredLogEntries(job);
  const meta = deriveForensicMeta(run, stepSpec, job, isSkippedStep);

  return `<section id="log-painel" class="log-dock${state.logExpanded ? " is-expanded" : ""}" role="region" aria-label="${wwText("Log do step", "Step log")} ${esc(name)}">
    <div class="log-toolbar">
      <div class="log-identity">
        <span class="state-badge pill-${tone}">${statusGlyph(tone)}</span>
        <div>
          <h3>${esc(name)} <code>${esc(stepSpec.key)}</code></h3>
          <p><span class="num">${esc(dur)}</span> · ${esc(statusText)}</p>
        </div>
      </div>
      <div class="log-tools">
        ${stepActions(job)}
        <span id="log-count" class="log-count num" aria-live="polite">${esc(logCountLabel(job))}</span>
        <button type="button" data-action="toggle-log-tail" data-focus-id="toggle-log-tail" aria-pressed="${state.logAutoTail ? "true" : "false"}">${wwText("Seguir final", "Follow tail")}</button>
        <button type="button" data-action="jump-first-error" data-focus-id="jump-first-error">${wwText("1º erro", "1st error")}</button>
        <button type="button" data-action="toggle-log-expand" data-focus-id="toggle-log-expand" aria-pressed="${state.logExpanded ? "true" : "false"}">${wwText("Expandir", "Expand")}</button>
        <button type="button" data-action="toggle-wrap" data-focus-id="toggle-wrap" aria-pressed="${state.logWrap ? "true" : "false"}">${wwText("Quebrar linhas", "Wrap lines")}</button>
        <button type="button" data-action="copy-log" data-focus-id="copy-log">${wwText("Copiar", "Copy")}</button>
        <button type="button" data-action="copy-diag" data-focus-id="copy-diag">${wwText("Copiar diagnóstico", "Copy diagnosis")}</button>
        <button type="button" data-action="download-log" data-focus-id="download-log">${wwText("Baixar", "Download")}</button>
        <label class="filter-field" for="log-filter">${wwText("Filtrar", "Filter")}
          <input id="log-filter" type="search" placeholder="${wwText("trecho ou /", "snippet or /")}" value="${esc(state.logFilter || "")}" autocomplete="off" />
        </label>
        <button type="button" data-action="close-log" data-focus-id="close-log">${wwText("Fechar", "Close")}</button>
      </div>
    </div>
    ${buildGateAuditBannerHtml(job)}
    <div id="log-artifacts-slot">${buildJobArtifactsStripHtml(job, stepSpec)}</div>
    ${buildLogMetaHtml(meta, job)}
    ${buildLogCommandsHtml(meta.commands)}
    ${job && job.error ? `<p class="banner" role="alert">${esc(job.error)}</p>` : ""}
    ${job && job.source_status ? `<p class="log-note">${wwText("Fonte", "Source")} ${esc(job.source_status)}.</p>` : ""}
    <p id="log-filter-note" class="log-note">${filtered && !entries.length ? wwText("Nenhuma linha corresponde a esse filtro.", "No lines match this filter.") : ""}</p>
    <p class="sr-only">${wwText("Cada linha exibe o número sequencial, o horário gravado pelo motor, cores ANSI SGR e fases semânticas. Pressione Escape para fechar o log.", "Each line shows the sequential number, the timestamp recorded by the engine, ANSI SGR colors and semantic phases. Press Escape to close the log.")}</p>
    <pre id="log-body" class="log log-view${state.logWrap ? "" : " no-wrap"}" tabindex="0" aria-label="${wwText("Texto do log de", "Log text for")} ${esc(name)}">${formatLogBodyHtml(job, isSkippedStep)}</pre>
  </section>`;
}

function runStart(run) {
  const starts = jobsOf(run)
    .map((job) => Date.parse(job.started_at || ""))
    .filter((value) => !Number.isNaN(value));
  if (starts.length) return { label: wwText("Início", "Start"), iso: new Date(Math.min(...starts)).toISOString() };
  if (run.inserted_at) return { label: wwText("Entrou na fila", "Queued at"), iso: run.inserted_at };
  return null;
}

function runStrip(run) {
  const start = runStart(run);
  const dur = formatDuration(runDurationMs(run));
  const name = run.pipeline_name || wwText("Disparo", "Run");
  const origin = run.kind ? `<div class="run-field"><span>${wwText("Origem", "Origin")}</span><strong>${esc(run.kind)}</strong></div>` : "";
  const started = start
    ? `<div class="run-field"><span>${esc(start.label)}</span>${timeTag(start.iso, true)}</div>`
    : "";
  const again = run.pipeline_id
    ? `<button class="quiet" type="button" data-action="open-trigger-modal" data-open-trigger="${esc(run.pipeline_id)}" data-focus-id="param-detail-${esc(run.id)}">${wwText("Disparar", "Trigger")}</button>`
    : "";
  const cancel = cancelRunButtonHtml(run, `cancel-detail-${run.id}`, name);
  return `<header class="run-strip">
    <div class="run-field run-field-name"><span>Pipeline</span><h2>${esc(name)}</h2></div>
    <div class="run-field"><span>${wwText("Estado", "Status")}</span>${pill(run.status)}</div>
    <div class="run-field"><span>${wwText("Duração", "Duration")}</span><strong class="num">${esc(dur)}</strong></div>
    ${started}
    ${origin}
    <div class="run-strip-actions">${cancel}${again}<button class="quiet" type="button" data-action="close-detail" data-focus-id="close-detail">${wwText("Fechar", "Close")}</button></div>
  </header>`;
}

function runStepContext(run) {
  const steps = run.steps || [];
  const activeJobs = steps.map((step) => jobForStep(run, step)).filter(Boolean);
  const byKey = new Map(activeJobs.map((job) => [job.step_key, job]));
  const { done, failed } = classify(steps, activeJobs);
  const skippedKeys = new Set();
  steps.forEach((step) => {
    if (!byKey.has(step.key) && skipped(step, steps, byKey, done, failed, new Set())) {
      skippedKeys.add(step.key);
    }
  });
  return { byKey, done, failed, skippedKeys };
}

function resolveStepMatrixMeta(step) {
  if (!step || typeof step !== "object") return null;
  const extra = step.extra && typeof step.extra === "object" && !Array.isArray(step.extra) ? step.extra : null;
  const group = String(step.matrix_group || (extra && extra.matrix_group) || "").trim();
  if (!group) return null;
  const rawIdx = step.matrix_index != null ? step.matrix_index : (extra ? extra.matrix_index : null);
  const rawTot = step.matrix_total != null ? step.matrix_total : (extra ? extra.matrix_total : null);
  const index = Number.isInteger(rawIdx) && rawIdx >= 0 ? rawIdx : 0;
  const total = Number.isInteger(rawTot) && rawTot > 0 ? rawTot : index + 1;
  const rawValues = step.matrix_values || (extra && extra.matrix_values);
  const values = rawValues && typeof rawValues === "object" && !Array.isArray(rawValues) ? rawValues : null;
  const valuesLabel = values
    ? Object.keys(values).sort().map((k) => `${k}=${values[k]}`).join(", ")
    : "";
  return {
    group,
    index,
    displayIndex: index + 1,
    total,
    valuesLabel,
    badgeText: `Matrix (${index + 1}/${total})`
  };
}

function matrixBadgeHtml(step) {
  const meta = resolveStepMatrixMeta(step);
  if (!meta) return "";
  const tooltip = meta.valuesLabel ? `${meta.group} · ${meta.valuesLabel}` : meta.group;
  return `<span class="micro-tag micro-elixir" data-matrix-group="${esc(meta.group)}" title="${esc(tooltip)}">${esc(meta.badgeText)}</span>`;
}

function resolveStepStrategySummary(step) {
  if (!step || typeof step !== "object") return "";
  const extra = step.extra && typeof step.extra === "object" && !Array.isArray(step.extra) ? step.extra : null;
  const strat = (extra && extra.strategy) || step.strategy;
  if (!strat || typeof strat !== "object" || Array.isArray(strat)) return "";
  const mat = strat.matrix;
  if (!mat || typeof mat !== "object" || Array.isArray(mat)) return "";
  const axes = Object.keys(mat).filter((k) => k !== "include" && k !== "exclude" && !UNSAFE_OBJECT_KEYS.has(k));
  if (axes.length > 0) return axes.join(" × ");
  if (Array.isArray(mat.include) || Array.isArray(strat.include)) return "include";
  return "";
}

function renderRunColumnItemsHtml(run, column, colIndex, ctx) {
  const chunks = [];
  let i = 0;
  while (i < column.length) {
    const step = column[i];
    const meta = resolveStepMatrixMeta(step);
    if (!meta) {
      chunks.push(stepCard(run, step, colIndex, i, ctx));
      i += 1;
      continue;
    }
    const groupCards = [];
    const groupName = meta.group;
    let groupTotal = meta.total;
    while (i < column.length) {
      const nextStep = column[i];
      const nextMeta = resolveStepMatrixMeta(nextStep);
      if (!nextMeta || nextMeta.group !== groupName) break;
      if (nextMeta.total > groupTotal) groupTotal = nextMeta.total;
      groupCards.push(stepCard(run, nextStep, colIndex, i, ctx));
      i += 1;
    }
    chunks.push(
      `<div class="matrix-group-cluster" data-matrix-group="${esc(groupName)}" role="group" aria-label="Matrix ${esc(groupName)}">` +
        `<div class="matrix-group-head"><span class="micro-tag micro-elixir">Matrix · ${esc(groupName)} (${groupCards.length}/${groupTotal})</span></div>` +
        groupCards.join("") +
      `</div>`
    );
  }
  return chunks.join("");
}

function stepCard(run, step, colIndex, rowIndex, ctx) {
  const job = ctx.byKey.get(step.key) || jobForStep(run, step);
  const isSkipped = !job && ctx.skippedKeys.has(step.key);
  const active = Boolean(state.selected && ((state.selected.stepKey && state.selected.stepKey === step.key) || (job && state.selected.jobId === job.id)));
  const dur = formatDuration(job ? durationMs(job.started_at, job.finished_at) : null);
  const runIf = step.if || "success";
  const statusText = job
    ? (statusLabel[job.status] || job.status)
    : isSkipped
      ? (runIf !== "success" ? `${wwText("Pulado", "Skipped")} · if: ${runIf}` : wwText("Pulado", "Skipped"))
      : wwText("Não executou", "Did not run");
  const tone = job ? toneKey(job.status) : (isSkipped ? "skipped" : "none");
  const kind = stepKindLabel(step.kind || "comando");
  const needs = Array.isArray(step.needs) ? step.needs : [];
  const waits = needs.length ? wwText(`Espera ${needs.join(", ")}.`, `Waits for ${needs.join(", ")}.`) : wwText("Não espera outro step.", "Does not wait for another step.");
  const name = step.name || step.key;

  const badges = [];
  const matBadge = matrixBadgeHtml(step);
  if (matBadge) badges.push(matBadge);
  if (Number(step.dynamic_depth) > 0) {
    badges.push(`<span class="micro-tag micro-teal" title="${esc(step.parent_step_key ? `parent: ${step.parent_step_key}` : "dynamic DAG")}">Dynamic L${esc(step.dynamic_depth)}</span>`);
  }
  if (runIf === "failure") badges.push(`<span class="micro-tag micro-warn">if: failure</span>`);
  else if (runIf === "always") badges.push(`<span class="micro-tag">if: always</span>`);
  if (step.continue_on_error) badges.push(`<span class="micro-tag micro-soft">${wwText("segue em erro", "continue on error")}</span>`);
  if (job && (job.runner_name || job.runner_id)) {
    badges.push(`<span class="micro-tag micro-teal">${esc(job.runner_name || job.runner_id)}</span>`);
  } else if (job && job.unmatched_runs_on) {
    badges.push(`<span class="micro-tag micro-warn">${wwText("sem runner compatível", "no matching runner")}</span>`);
  } else if (Array.isArray(step.runs_on) && step.runs_on.length) {
    badges.push(`<span class="micro-tag micro-elixir">runs_on: ${esc(step.runs_on.join(","))}</span>`);
  }

  return `<button type="button" class="run-card${active ? " on" : ""}${isSkipped ? " is-skipped" : ""}" data-action="open-job" data-id="${job ? esc(job.id) : ""}" data-step="${esc(step.key)}" data-pipeline="${esc(run.pipeline_id || "")}" data-col="${colIndex}" data-row="${rowIndex}" data-focus-id="card-${esc(run.id)}-${esc(step.key)}" aria-pressed="${active ? "true" : "false"}" aria-expanded="${active ? "true" : "false"}" aria-controls="log-painel">
    <span class="sr-only">${wwText("Abrir log. ", "Open log. ")}</span>
    <span class="run-title"><span class="state-badge pill-${tone}">${statusGlyph(tone)}</span><strong>${esc(name)}</strong><b class="num">${esc(dur)}</b></span>
    <span class="run-sub"><span class="state-word">${esc(statusText)}</span><code>${esc(step.key)} · ${esc(kind)}</code></span>
    ${badges.length ? `<span class="run-badges">${badges.join("")}</span>` : ""}
    <span class="sr-only">${esc(waits)}</span>
  </button>`;
}

function runWaterfallHtml(run, ctx) {
  const steps = levelColumns(run.steps || []).flat();
  if (!steps.length) return "";
  const nowMs = Date.now();
  const points = [];
  const rowsData = steps.map((step) => {
    const job = ctx.byKey.get(step.key) || jobForStep(run, step);
    const isSkipped = !job && ctx.skippedKeys.has(step.key);
    const tIns = job && job.inserted_at ? Date.parse(job.inserted_at) : NaN;
    const tStart = job && job.started_at ? Date.parse(job.started_at) : NaN;
    const tFin = job && job.finished_at
      ? Date.parse(job.finished_at)
      : (job && job.status === "running" && !Number.isNaN(tStart) ? nowMs : NaN);
    if (!Number.isNaN(tIns)) points.push(tIns);
    if (!Number.isNaN(tStart)) points.push(tStart);
    if (!Number.isNaN(tFin)) points.push(tFin);
    return { step, job, isSkipped, tIns, tStart, tFin };
  });

  const minT = points.length ? Math.min(...points) : nowMs;
  const maxT = points.length ? Math.max(...points, minT + 100) : minT + 1000;
  const totalSpan = Math.max(100, maxT - minT);

  const rowsHtml = rowsData.map(({ step, job, isSkipped, tIns, tStart, tFin }) => {
    const tone = job ? toneKey(job.status) : (isSkipped ? "skipped" : "none");
    const active = Boolean(state.selected && ((state.selected.stepKey && state.selected.stepKey === step.key) || (job && state.selected.jobId === job.id)));
    const execMs = !Number.isNaN(tStart) && !Number.isNaN(tFin) ? Math.max(0, tFin - tStart) : null;
    const durLabel = execMs !== null
      ? formatPreciseDuration(execMs)
      : (job && job.status === "waiting_approval" ? "gate" : (isSkipped ? wwText("pulado", "skipped") : "—"));

    let waitRect = "";
    if (!Number.isNaN(tIns) && !Number.isNaN(tStart) && tStart > tIns) {
      const wx = Math.max(0, Math.min(990, ((tIns - minT) / totalSpan) * 1000));
      const ww = Math.max(4, Math.min(1000 - wx, ((tStart - tIns) / totalSpan) * 1000));
      waitRect = `<rect x="${wx.toFixed(1)}" y="2" width="${ww.toFixed(1)}" height="8" rx="2" class="wf-wait" />`;
    }

    let barX = 0;
    let barW = 0;
    if (!Number.isNaN(tStart) && !Number.isNaN(tFin)) {
      barX = Math.max(0, Math.min(984, ((tStart - minT) / totalSpan) * 1000));
      barW = Math.max(16, Math.min(1000 - barX, ((tFin - tStart) / totalSpan) * 1000));
    } else if (!Number.isNaN(tIns)) {
      barX = Math.max(0, Math.min(980, ((tIns - minT) / totalSpan) * 1000));
      barW = 20;
    }

    const barRect = barW > 0
      ? `<rect x="${barX.toFixed(1)}" y="1" width="${barW.toFixed(1)}" height="10" rx="3" class="wf-bar is-${tone}" />`
      : "";

    const wfMatrixBadge = matrixBadgeHtml(step);
    return `<button type="button" class="wf-row${active ? " is-active" : ""}" data-action="open-job" data-id="${job ? esc(job.id) : ""}" data-step="${esc(step.key)}" data-pipeline="${esc(run.pipeline_id || "")}" aria-pressed="${active ? "true" : "false"}">
      <span class="wf-step-id"><span class="state-badge pill-${tone}">${statusGlyph(tone)}</span><span class="wf-step-name">${esc(step.name || step.key)}</span>${wfMatrixBadge}</span>
      <svg class="wf-svg" viewBox="0 0 1000 12" preserveAspectRatio="none" aria-hidden="true" focusable="false">
        <rect x="0" y="1" width="1000" height="10" rx="3" class="wf-track-bg" />
        ${waitRect}
        ${barRect}
      </svg>
      <span class="wf-dur">${esc(durLabel)}</span>
    </button>`;
  }).join("");

  return `<div class="wf-panel" role="region" aria-label="${wwText("Waterfall proporcional de duração por step", "Proportional duration waterfall by step")}">
    <div class="wf-head">
      <span class="wf-title">${wwText("Waterfall de etapas", "Step waterfall")}</span>
      <span class="wf-span-meta">${wwText("janela", "window")} ${esc(formatPreciseDuration(points.length ? (maxT - minT) : 0))} · ${wwText("clique em uma etapa para inspecionar", "click a step to inspect")}</span>
    </div>
    <div class="wf-list">${rowsHtml}</div>
  </div>`;
}

function runBoard() {
  if (!state.selected || !state.selected.triggerId) return "";
  const run = selectedRun();
  if (!run) {
    return `<section class="card" id="andamento" tabindex="-1" aria-label="${wwText("Grafo do disparo", "Run graph")}"><h2>${wwText("Disparo", "Run")}</h2><p class="empty">${wwText("Disparo não encontrado.", "Run not found.")}</p><button class="quiet" type="button" data-action="close-detail" data-focus-id="close-detail">${wwText("Fechar", "Close")}</button></section>`;
  }
  const ctx = runStepContext(run);
  const columns = levelColumns(run.steps || []).map((column, colIndex) => {
    const cards = renderRunColumnItemsHtml(run, column, colIndex, ctx);
    return `<div class="run-col"><span class="col-stage">${wwText("Estágio", "Stage")} ${colIndex + 1}</span>${cards}</div>`;
  }).join("");
  const gateBar = buildGateGovernanceBarHtml(run, ctx);
  const waterfall = runWaterfallHtml(run, ctx);
  const dock = logDock(run, ctx);
  const name = run.pipeline_name || run.id;
  return `<div class="run-stack${dock ? " has-log" : ""}">
    <section class="card run-detail" id="andamento" tabindex="-1" aria-label="${wwText("Grafo do disparo", "Run graph")} ${esc(name)}">
      ${runStrip(run)}
      ${gateBar}
      <div class="hint run-hint">
        <span>${wwText("Tab foca o step, Enter abre o log, Setas navegam pelo grafo, Esc fecha.", "Tab focuses the step, Enter opens the log, arrows move through the graph, Esc closes.")}</span>
        <span class="edge-legend" aria-hidden="true">
          <span class="edge-key"><i class="edge-swatch ok"></i>${wwText("Concluído", "Succeeded")}</span>
          <span class="edge-key"><i class="edge-swatch bad"></i>${wwText("Falhou", "Failed")}</span>
          <span class="edge-key"><i class="edge-swatch idle"></i>${wwText("Pendente", "Pending")} / ${wwText("pulado", "skipped")}</span>
        </span>
      </div>
      <div class="run-track" id="run-track">
        <div class="run-sheet" id="run-sheet">
          <svg class="run-edges" aria-hidden="true" focusable="false"></svg>
          <div class="run-cols" role="group" aria-label="${wwText("Steps do disparo", "Run steps")}">${columns || `<p class="empty">${wwText("Sem steps neste disparo.", "No steps in this run.")}</p>`}</div>
        </div>
      </div>
      ${waterfall}
      ${runTestsHtml(run)}
      ${typeof pluginRunPanelsSlotHtml === "function" ? pluginRunPanelsSlotHtml(run) : ""}
    </section>
    ${dock}
  </div>`;
}

function runTestsHtml(run) {
  const tests = (run && run.tests) || {};
  const failedCases = Array.isArray(run && run.failed_cases)
    ? run.failed_cases
    : (Array.isArray(tests.failed_cases) ? tests.failed_cases : []);
  const total = Number(tests.total) || 0;
  const failed = Number(tests.failed) || 0;
  const errors = Number(tests.errors) || 0;
  const skipped = Number(tests.skipped) || 0;
  const status = tests.status || "ok";
  const rows = failedCases.map((item) => {
    const name = (item && (item.name || item.classname)) || "caso";
    const message = (item && item.message) || "";
    return `<li class="run-test-fail"><strong>${esc(name)}</strong><pre class="run-test-msg">${esc(message)}</pre></li>`;
  }).join("");
  const empty = total === 0 && failedCases.length === 0 && status === "ok"
    ? `<p class="empty">${wwText("Nenhum relatório JUnit neste disparo.", "No JUnit report on this run.")}</p>`
    : "";
  const invalid = status === "invalid" || status === "error"
    ? `<p class="hint">${wwText("Relatório", "Report")} ${esc(status)}${tests.error ? `: ${esc(tests.error)}` : ""}.</p>`
    : "";
  return `<section class="run-tests" id="run-tests" aria-label="${wwText("Testes do disparo", "Run tests")}">
    <h3>${wwText("Testes", "Tests")}</h3>
    <p class="run-tests-summary">${wwText("total", "total")} ${esc(total)} · ${wwText("falhas", "failures")} ${esc(failed)} · ${wwText("erros", "errors")} ${esc(errors)} · ${wwText("pulados", "skipped")} ${esc(skipped)}</p>
    ${invalid}
    ${rows ? `<ul class="run-tests-fails">${rows}</ul>` : empty}
  </section>`;
}

function layoutEdges(retry) {
  const sheet = document.getElementById("run-sheet");
  if (!sheet) return;
  const svg = sheet.querySelector(".run-edges");
  const run = selectedRun();
  if (!svg || !run) return;
  const width = Math.max(sheet.scrollWidth, sheet.clientWidth);
  const height = Math.max(sheet.scrollHeight, sheet.clientHeight);
  if ((width < 8 || height < 8) && !retry) {
    window.requestAnimationFrame(() => layoutEdges(true));
    return;
  }
  const base = sheet.getBoundingClientRect();
  svg.setAttribute("width", String(width));
  svg.setAttribute("height", String(height));
  svg.setAttribute("viewBox", `0 0 ${width} ${height}`);

  const pos = new Map();
  sheet.querySelectorAll(".run-card").forEach((card) => {
    const rect = card.getBoundingClientRect();
    pos.set(card.dataset.step, {
      right: rect.right - base.left,
      left: rect.left - base.left,
      cy: rect.top - base.top + rect.height / 2
    });
  });

  const ctx = runStepContext(run);
  const parts = [
    `<defs>
      <marker id="edge-arrow-ok" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="7" markerHeight="7" orient="auto"><path d="M0 0 L8 4 L0 8 Z" fill="var(--emerald)"></path></marker>
      <marker id="edge-arrow-bad" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="7" markerHeight="7" orient="auto"><path d="M0 0 L8 4 L0 8 Z" fill="var(--bad-strong)"></path></marker>
      <marker id="edge-arrow-idle" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="7" markerHeight="7" orient="auto"><path d="M0 0 L8 4 L0 8 Z" fill="var(--control-border)"></path></marker>
    </defs>`
  ];

  (run.steps || []).forEach((step) => {
    const to = pos.get(step.key);
    if (!to) return;
    const targetSkipped = ctx.skippedKeys.has(step.key);
    const needs = Array.isArray(step.needs) ? step.needs : [];
    needs.forEach((need) => {
      const from = pos.get(need);
      if (!from) return;
      const upstreamJob = ctx.byKey.get(need);
      let stroke = "var(--control-border)";
      let marker = "edge-arrow-idle";
      let dash = ' stroke-dasharray="5 4"';
      let strokeWidth = "1.75";

      if (!targetSkipped && upstreamJob) {
        if (ctx.done.has(need)) {
          stroke = "var(--emerald)";
          marker = "edge-arrow-ok";
          dash = "";
          strokeWidth = "2";
        } else if (ctx.failed.has(need) || upstreamJob.status === "cancelled") {
          stroke = "var(--bad-strong)";
          marker = "edge-arrow-bad";
          dash = "";
          strokeWidth = "2";
        }
      } else if (targetSkipped && ctx.failed.has(need)) {
        stroke = "var(--bad-strong)";
        marker = "edge-arrow-bad";
        dash = ' stroke-dasharray="5 4"';
      }

      const x1 = from.right;
      const y1 = from.cy;
      const x2 = to.left - 2;
      const y2 = to.cy;
      const bend = Math.max(28, Math.abs(x2 - x1) / 2);
      const direction = x2 >= x1 ? 1 : -1;
      const c1x = x1 + bend * direction;
      const c2x = x2 - bend * direction;
      parts.push(`<path d="M${x1.toFixed(1)} ${y1.toFixed(1)} C ${c1x.toFixed(1)} ${y1.toFixed(1)}, ${c2x.toFixed(1)} ${y2.toFixed(1)}, ${x2.toFixed(1)} ${y2.toFixed(1)}" fill="none" stroke="${stroke}" stroke-width="${strokeWidth}"${dash} marker-end="url(#${marker})"><title>${esc(need)} → ${esc(step.key)}</title></path>`);
    });
  });
  svg.innerHTML = parts.join("");
}

function inicioView() {
  const grouped = new Map();
  viewRuns().forEach((run) => {
    const day = dayKey(run.inserted_at);
    if (!day) return;
    if (!grouped.has(day)) grouped.set(day, []);
    grouped.get(day).push(run);
  });
  const successPoints = [];
  const durationPoints = [];
  [...grouped.keys()].sort().forEach((day) => {
    const runs = grouped.get(day);
    const rate = successRate(runs);
    if (rate) successPoints.push({ y: rate.pct, label: dayLabel(day), text: rate.text, display: `${rate.pct}%` });
    const known = runs.map(runDurationMs).filter((value) => value != null);
    if (known.length) {
      const avg = known.reduce((sum, value) => sum + value, 0) / known.length;
      durationPoints.push({ y: avg / 1000, label: dayLabel(day), text: formatDuration(avg), display: formatDuration(avg) });
    }
  });
  const rows = state.pipelines.map((pipeline) => {
    const runs = viewRuns().filter((run) => run.pipeline_id === pipeline.id);
    const rate = successRate(runs);
    const known = runs.map(runDurationMs).filter((value) => value != null);
    const avg = known.length ? known.reduce((sum, value) => sum + value, 0) / known.length : null;
    const last = latestRun(pipeline.id);
    return `<tr>
      <th scope="row" data-label="Pipeline"><a href="${editHref(pipeline.id)}">${esc(pipeline.name)}</a>${miniDagSummary(pipeline)}</th>
      <td class="num" data-label="${wwText("Execuções", "Runs")}">${runs.length}</td>
      <td class="num" data-label="${wwText("Duração média", "Average duration")}">${avg == null ? "—" : esc(formatDuration(avg))}</td>
      <td class="num" data-label="${wwText("Sucesso", "Success")}">${rate ? esc(rate.text) : "—"}</td>
      <td class="last-run" data-label="${wwText("Último disparo", "Latest run")}">${last ? `${timeTag(last.inserted_at)}${pill(last.status)}` : "—"}</td>
      <td class="actions" data-label="${wwText("Ações", "Actions")}"><button type="button" class="quiet" data-action="open-run" data-trigger="${last ? esc(last.id) : ""}" data-pipeline="${esc(pipeline.id)}" data-focus-id="home-open-${esc(pipeline.id)}" ${last ? "" : "disabled"} aria-label="${wwText("Abrir último disparo de", "Open latest run of")} ${esc(pipeline.name)}">${wwText("Abrir", "Open")}</button></td>
    </tr>`;
  }).join("");
  const table = state.pipelines.length
    ? `<div class="table-wrap"><table class="perf"><caption>${wwText("disparos gravados por dia UTC", "runs recorded per UTC day")}</caption><thead><tr><th scope="col">Pipeline</th><th scope="col" class="num">${wwText("Execuções", "Runs")}</th><th scope="col" class="num">${wwText("Duração média", "Average duration")}</th><th scope="col" class="num">${wwText("Sucesso", "Success")}</th><th scope="col">${wwText("Último disparo", "Latest run")}</th><th scope="col" class="actions">${wwText("Ações", "Actions")}</th></tr></thead><tbody>${rows}</tbody></table></div>`
    : `<p class="empty">${wwText("Nenhuma pipeline cadastrada nesta fila.", "No pipeline registered in this queue.")}</p>`;
  return shell(
    wwText("Início", "Home"),
    wwText("Taxa de sucesso e duração média dos disparos gravados. Sem início e fim, a duração fica em branco.", "Success rate and average duration of recorded runs. Without a start and end, duration stays blank."),
    `${metrics()}<div class="home-stack">${typeof pluginHomeCardsSlotHtml === "function" ? pluginHomeCardsSlotHtml() : ""}<div class="chart-grid">${lineChart("chart-sucesso", wwText("Taxa de sucesso", "Success rate"), successPoints, wwText("Sucesso", "Success"), "pct", "emerald")}${lineChart("chart-duracao", wwText("Duração média", "Average duration"), durationPoints, wwText("Duração média", "Average duration"), "time", "crimson")}</div><div class="home-bottom"><section class="card"><h2>${wwText("Desempenho por pipeline", "Performance by pipeline")} <em>${state.pipelines.length}</em></h2>${table}</section>${liveRuns()}</div></div>`,
    `<a class="button" href="${navHref("new")}" data-focus-id="home-new-pipeline">${icon("add")}${wwText("Nova pipeline", "New pipeline")}</a>`,
    { eyebrow: wwText("TELEMETRIA OPERACIONAL", "OPERATIONAL TELEMETRY") }
  );
}

function liveRuns() {
  const recent = viewRuns().slice(0, 7);
  const rows = recent.map((run) => `<button type="button" class="job" data-action="open-run" data-trigger="${esc(run.id)}" data-pipeline="${esc(run.pipeline_id || "")}" data-focus-id="live-${esc(run.id)}">
    <header><code>${esc(run.pipeline_name || run.id)}</code>${pill(run.status)}</header>
    <footer><span>${esc(run.kind || "manual")} · ${run.inserted_at ? timeTag(run.inserted_at) : "—"}</span><code>${esc(run.id)}</code></footer>
  </button>`).join("");
  return `<section class="card" aria-label="${wwText("Disparos recentes", "Recent runs")}"><h2>${wwText("Disparos recentes", "Recent runs")} <em>${recent.length}</em></h2><div class="jobs">${rows || `<p class="empty">${wwText("Nenhum disparo registrado.", "No runs recorded.")}</p>`}</div></section>`;
}

function pipelineMatchesFilter(pipeline, filter) {
  if (filter === "all") return true;
  const last = latestRun(pipeline.id);
  if (filter === "scheduled") return pipelineHasAgenda(pipeline);
  if (filter === "failing") return Boolean(last && last.status === "failed");
  if (filter === "active") return Boolean(last && ["running", "queued", "waiting_approval"].includes(last.status));
  return true;
}

function pipelineMatchesSearch(pipeline, query) {
  if (!query) return true;
  const hay = [
    pipeline.name,
    pipeline.id,
    pipeline.origin,
    pipeline.provider,
    pipeline.repo,
    pipeline.file_path,
    ...(pipeline.branches || []),
    ...(pipeline.steps || []).flatMap((step) => [
      step.key,
      step.name,
      step.image,
      step.source && step.source.provider,
      step.source && step.source.repo
    ])
  ].filter(Boolean).join(" ").toLowerCase();
  return hay.includes(query);
}

function pipeChipsHtml() {
  const filterDefs = [
    ["all", "Todas"],
    ["scheduled", "Com agenda"],
    ["failing", "Em alerta"],
    ["active", "Ativas"]
  ];
  return filterDefs.map(([key, label]) => {
    const count = state.pipelines.filter((item) => pipelineMatchesFilter(item, key)).length;
    const pressed = state.pipeFilter === key;
    return `<button type="button" class="chip" data-action="filter-pipes" data-filter="${key}" data-focus-id="pipe-filter-${key}" aria-pressed="${pressed ? "true" : "false"}">${label}<span class="chip-count">${count}</span></button>`;
  }).join("");
}

function pipesTableCardHtml() {
  const query = String(state.pipeSearch || "").trim().toLowerCase();
  const filteredPipelines = state.pipelines.filter((pipeline) => (
    pipelineMatchesFilter(pipeline, state.pipeFilter) && pipelineMatchesSearch(pipeline, query)
  ));

  const rows = filteredPipelines.map((pipeline) => {
    const runs = viewRuns().filter((run) => run.pipeline_id === pipeline.id);
    const last = latestRun(pipeline.id);
    const rate = successRate(runs.slice(0, 16));
    const when = last && last.inserted_at ? timeTag(last.inserted_at) : "—";
    return `<tr>
      <td data-label="${wwText("Pipeline", "Pipeline")}">
        <div class="name"><a href="${editHref(pipeline.id)}">${esc(pipeline.name)}</a></div>
        ${miniDagSummary(pipeline)}
      </td>
      <td data-label="${wwText("Histórico", "History")}">${sparkline(runs, pipeline.id)}</td>
      <td class="num" data-label="${wwText("Duração", "Duration")}">${esc(last ? formatDuration(runDurationMs(last)) : "—")}</td>
      <td class="num" data-label="${wwText("Sucesso", "Success")}">${rate ? `<span class="rate">${rate.pct}%</span><div class="meta-inline">${rate.ok} ${wwText("de", "of")} ${rate.total}</div>` : "—"}</td>
      <td class="last-run" data-label="${wwText("Última execução", "Latest run")}">${when}${last ? pill(last.status) : ""}</td>
      <td class="actions" data-label="${wwText("Ações", "Actions")}">
        <div class="row-actions">
          <button class="quiet" type="button" data-action="open-run" data-trigger="${last ? esc(last.id) : ""}" data-pipeline="${esc(pipeline.id)}" data-focus-id="logs-${esc(pipeline.id)}" ${last ? "" : "disabled"} aria-label="${wwText("Abrir disparo de", "Open run for")} ${esc(pipeline.name)}">${wwText("Abrir", "Open")}</button>
          <a class="quiet" href="${editHref(pipeline.id)}" aria-label="${wwText("Editar", "Edit")} ${esc(pipeline.name)}">${wwText("Editar", "Edit")}</a>
          <button class="quiet danger-quiet" type="button" data-action="delete-pipeline" data-id="${esc(pipeline.id)}" data-name="${esc(pipeline.name)}" data-focus-id="delete-${esc(pipeline.id)}" aria-label="${wwText("Excluir", "Delete")} ${esc(pipeline.name)}">${wwText("Excluir", "Delete")}</button>
          ${cancelRunButtonHtml(last, `cancel-pipe-${pipeline.id}`, pipeline.name)}
          <button class="primary" type="button" data-action="open-trigger-modal" data-open-trigger="${esc(pipeline.id)}" data-focus-id="run-${esc(pipeline.id)}" aria-label="${wwText("Disparar", "Trigger")} ${esc(pipeline.name)} ${wwText("escolhendo branch", "choosing a branch")}">${wwText("Disparar", "Trigger")}</button>
        </div>
      </td>
    </tr>`;
  }).join("");

  const emptyState = state.pipelines.length
    ? `<p class="empty">${wwText("Nenhuma pipeline encontrada para este filtro.", "No pipeline matches this filter.")} <button type="button" class="quiet" data-action="clear-pipe-filters" data-focus-id="clear-pipe-filters">${wwText("Limpar busca", "Clear search")}</button></p>`
    : `<p class="empty">${wwText("Nenhuma pipeline cadastrada nesta fila.", "No pipeline registered in this queue.")}</p>`;

  return `<section class="card"><h2>Pipelines <em>${filteredPipelines.length} ${wwText("de", "of")} ${state.pipelines.length}</em></h2>${
    filteredPipelines.length
      ? `<div class="table-wrap"><table class="pipes"><caption class="sr-only">${wwText("Pipelines cadastradas, histórico recente, duração, taxa de sucesso e ações", "Registered pipelines, recent history, duration, success rate and actions")}</caption><thead><tr><th scope="col">${wwText("Pipeline &amp; topologia", "Pipeline &amp; topology")}</th><th scope="col">${wwText("Histórico", "History")}</th><th scope="col" class="num">${wwText("Duração", "Duration")}</th><th scope="col" class="num">${wwText("Sucesso", "Success")}</th><th scope="col">${wwText("Última execução", "Latest run")}</th><th scope="col" class="actions">${wwText("Ações", "Actions")}</th></tr></thead><tbody>${rows}</tbody></table></div>`
      : emptyState
  }</section>`;
}

function updatePipelinesDom(includeLive) {
  const chipsEl = document.getElementById("pipe-chips");
  const resultsEl = document.getElementById("pipes-results");
  if (!chipsEl || !resultsEl) {
    render();
    return;
  }
  chipsEl.innerHTML = pipeChipsHtml();
  resultsEl.innerHTML = pipesTableCardHtml();
  if (includeLive) {
    const metricsEl = document.getElementById("metrics-slot");
    if (metricsEl) metricsEl.innerHTML = metricsCardsHtml();
    const liveEl = document.getElementById("live-runs-slot");
    if (liveEl) liveEl.innerHTML = liveRuns();
  }
  lastHtml = pipelinesView();
}

function studioTemplatesIconSvg(size = 14) {
  return `<svg viewBox="0 0 16 16" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false"><rect x="2" y="2" width="5" height="5" rx="1.2"/><rect x="9" y="2" width="5" height="5" rx="1.2"/><rect x="2" y="9" width="5" height="5" rx="1.2"/><path d="M11.5 9v5M9 11.5h5"/></svg>`;
}

function pipelinesView() {
  const toolbar = `<div class="toolbar-bar">
    <div id="pipe-chips" class="chips" role="group" aria-label="${wwText("Filtrar pipelines", "Filter pipelines")}">${pipeChipsHtml()}</div>
    <div class="search-box">
      <label class="sr-only" for="pipe-search">${wwText("Buscar pipelines por nome, step ou repositório", "Search pipelines by name, step or repository")}</label>
      <input id="pipe-search" type="search" placeholder="${wwText("Buscar pipeline, step ou repositório...", "Search pipeline, step or repository...")}" value="${esc(state.pipeSearch || "")}" autocomplete="off" />
      <kbd class="kbd-hint" aria-hidden="true">/</kbd>
    </div>
  </div>`;

  return shell(
    "Pipelines",
    wwText("Catálogo de pipelines com resumo topológico do grafo DAG, agenda e disparos recentes.", "Pipeline catalog with DAG topology, schedule and recent runs."),
    `${metrics()}${toolbar}<div class="pipes-layout"><div id="pipes-results">${pipesTableCardHtml()}</div><div id="live-runs-slot">${liveRuns()}</div></div>`,
    `<div class="page-head-actions"><button type="button" class="secondary" data-action="open-marketplace-hub" data-focus-id="pipelines-open-marketplace-hub">${studioTemplatesIconSvg(14)}<span>${esc(wwText("Modelos & Actions", "Templates & Actions"))}</span></button><a class="button" href="${navHref("new")}" data-focus-id="new-pipeline">${icon("add")}${wwText("Nova pipeline", "New pipeline")}</a></div>`
  );
}

function formatArgvTokenForDisplay(token) {
  const str = String(token ?? "");
  if (!str.length) return '""';
  if (/^[A-Za-z0-9_./:@%+=,-]+$/.test(str)) return str;
  return JSON.stringify(str);
}

function formatRunEntryForDisplay(entry) {
  if (typeof entry === "string") {
    return entry.trim();
  }
  if (Array.isArray(entry)) {
    return entry.map((tok) => formatArgvTokenForDisplay(tok)).join(" ").trim();
  }
  if (isPlainObject(entry)) {
    const head = typeof entry.script === "string"
      ? entry.script
      : (typeof entry.cmd === "string" ? entry.cmd : (typeof entry.command === "string" ? entry.command : ""));
    if (head) {
      const args = Array.isArray(entry.args)
        ? entry.args.map((tok) => formatArgvTokenForDisplay(tok))
        : [];
      return [formatArgvTokenForDisplay(head), ...args].join(" ").trim();
    }
    return JSON.stringify(entry);
  }
  if (entry === null || entry === undefined) return "";
  return String(entry).trim();
}

function runSpecToDisplayLines(runVal) {
  if (typeof runVal === "string") {
    return listField(runVal, "lines");
  }
  if (Array.isArray(runVal)) {
    const lines = [];
    for (const entry of runVal) {
      if (typeof entry === "string") {
        const subLines = listField(entry, "lines");
        for (const sl of subLines) lines.push(sl);
      } else {
        const formatted = formatRunEntryForDisplay(entry);
        if (formatted) lines.push(formatted);
      }
    }
    return lines;
  }
  if (isPlainObject(runVal)) {
    const formatted = formatRunEntryForDisplay(runVal);
    return formatted ? [formatted] : [];
  }
  return [];
}

function isStructuredRunSpec(runVal) {
  if (isPlainObject(runVal)) return true;
  if (Array.isArray(runVal)) {
    return runVal.some((entry) => Array.isArray(entry) || isPlainObject(entry));
  }
  return false;
}

function hasPreservedStructuredRunSpec(step) {
  if (!step || isGateApproval(step.approval) || String(step.uses || "").trim()) return false;
  if (step.runSpec === null || step.runSpec === undefined) return false;
  if (!isStructuredRunSpec(step.runSpec)) return false;
  return String(step.commands || "") === String(step.runDisplayText || "");
}

function stepDisplayCommandsArray(step) {
  if (!step || typeof step !== "object") return [];
  if (Array.isArray(step.commands) && step.commands.length > 0) {
    return step.commands;
  }
  if (step.run !== undefined && step.run !== null) {
    return runSpecToDisplayLines(step.run);
  }
  if (typeof step.commands === "string" && step.commands.trim()) {
    return listField(step.commands, "lines");
  }
  return [];
}

function normalizeIncomingWallySteps(safeDoc) {
  if (!isPlainObject(safeDoc)) return [];
  if (Array.isArray(safeDoc.steps)) {
    return safeDoc.steps;
  }
  if (isPlainObject(safeDoc.jobs)) {
    const list = [];
    for (const [jobKey, jobBody] of Object.entries(safeDoc.jobs)) {
      if (UNSAFE_OBJECT_KEYS.has(jobKey)) continue;
      if (!isPlainObject(jobBody)) continue;
      const cleanKey = String(jobBody.key || jobKey || "").trim();
      const cleanName = String(jobBody.name || cleanKey || "").trim();
      list.push({
        ...jobBody,
        key: cleanKey,
        name: cleanName || cleanKey
      });
    }
    return list;
  }
  return [];
}

function normalizeInputsToParameters(safeDoc) {
  if (!isPlainObject(safeDoc)) return [];
  if (Array.isArray(safeDoc.parameters)) {
    return cloneJsonValue(safeDoc.parameters);
  }
  if (!isPlainObject(safeDoc.inputs)) return [];
  const params = [];
  for (const [rawKey, rawSpec] of Object.entries(safeDoc.inputs)) {
    if (UNSAFE_OBJECT_KEYS.has(rawKey)) continue;
    const cleanKey = String(rawKey || "").trim();
    if (!cleanKey) continue;
    const paramName = cleanKey.toUpperCase().replace(/-/g, "_");
    if (isPlainObject(rawSpec)) {
      const rawChoices = Array.isArray(rawSpec.options)
        ? rawSpec.options
        : (Array.isArray(rawSpec.choices) ? rawSpec.choices : null);
      let paramType = typeof rawSpec.type === "string" && rawSpec.type.trim()
        ? rawSpec.type.trim()
        : "";
      if (!paramType) {
        if (rawChoices && rawChoices.length > 0) paramType = "choice";
        else if (typeof rawSpec.default === "boolean") paramType = "boolean";
        else paramType = "string";
      }
      const item = { name: paramName, type: paramType };
      if (rawChoices && rawChoices.length > 0) {
        item.choices = cloneJsonValue(rawChoices);
      }
      if (rawSpec.default !== undefined && rawSpec.default !== null && rawSpec.default !== "") {
        item.default = cloneJsonValue(rawSpec.default);
      }
      if (typeof rawSpec.required === "boolean") {
        item.required = rawSpec.required;
      }
      if (typeof rawSpec.description === "string" && rawSpec.description.trim()) {
        item.description = rawSpec.description.trim();
      }
      for (const extraKey of Object.keys(rawSpec)) {
        if (
          UNSAFE_OBJECT_KEYS.has(extraKey) ||
          ["name", "type", "options", "choices", "default", "required", "description"].includes(extraKey)
        ) {
          continue;
        }
        if (rawSpec[extraKey] !== undefined && rawSpec[extraKey] !== null) {
          item[extraKey] = cloneJsonValue(rawSpec[extraKey]);
        }
      }
      params.push(item);
    } else if (typeof rawSpec === "boolean") {
      params.push({ name: paramName, type: "boolean", default: rawSpec, required: false });
    } else if (typeof rawSpec === "string" || typeof rawSpec === "number") {
      const strDef = String(rawSpec);
      const entry = { name: paramName, type: "string", required: false };
      if (strDef !== "") entry.default = strDef;
      params.push(entry);
    }
  }
  return params;
}

function pruneCleanWallyValue(val) {
  if (val === null || val === undefined) return undefined;
  if (typeof val === "string") {
    return val.trim() === "" ? undefined : val;
  }
  if (typeof val === "boolean" || typeof val === "number") {
    return Number.isNaN(val) ? undefined : val;
  }
  if (Array.isArray(val)) {
    const arr = [];
    for (const item of val) {
      const cleaned = pruneCleanWallyValue(item);
      if (cleaned !== undefined) arr.push(cleaned);
    }
    return arr.length > 0 ? arr : undefined;
  }
  if (isPlainObject(val)) {
    const out = {};
    for (const key of Object.keys(val)) {
      if (UNSAFE_OBJECT_KEYS.has(key)) continue;
      const cleaned = pruneCleanWallyValue(val[key]);
      if (cleaned !== undefined) out[key] = cleaned;
    }
    return Object.keys(out).length > 0 ? out : undefined;
  }
  return undefined;
}

function pruneCleanRunValue(runVal) {
  if (runVal === null || runVal === undefined) return undefined;
  if (typeof runVal === "string") {
    return runVal.trim() === "" ? undefined : runVal;
  }
  if (Array.isArray(runVal)) {
    const out = [];
    for (const entry of runVal) {
      if (typeof entry === "string") {
        if (entry.trim() !== "") out.push(entry);
      } else if (Array.isArray(entry)) {
        if (entry.length > 0) out.push(entry.map((tok) => String(tok ?? "")));
      } else if (isPlainObject(entry)) {
        const cleanedObj = pruneCleanWallyValue(entry);
        if (cleanedObj !== undefined) out.push(cleanedObj);
      }
    }
    return out.length > 0 ? out : undefined;
  }
  if (isPlainObject(runVal)) {
    return pruneCleanWallyValue(runVal);
  }
  return undefined;
}

function formatCleanInputsOrParameters(rawDoc, style) {
  const entries = [];
  if (isPlainObject(rawDoc.inputs) && Object.keys(rawDoc.inputs).length > 0) {
    for (const [rawKey, rawSpec] of Object.entries(rawDoc.inputs)) {
      if (UNSAFE_OBJECT_KEYS.has(rawKey)) continue;
      const cleanKey = String(rawKey || "").trim();
      if (!cleanKey) continue;
      const paramName = cleanKey.toUpperCase().replace(/-/g, "_");
      if (isPlainObject(rawSpec)) {
        const opts = pruneCleanWallyValue(Array.isArray(rawSpec.options) ? rawSpec.options : rawSpec.choices);
        const hasDefault = rawSpec.default !== undefined && rawSpec.default !== null && rawSpec.default !== "";
        let pType = typeof rawSpec.type === "string" && rawSpec.type.trim() ? rawSpec.type.trim() : "";
        if (!pType) {
          if (Array.isArray(opts) && opts.length > 0) pType = "choice";
          else if (typeof rawSpec.default === "boolean") pType = "boolean";
          else pType = "string";
        }
        const extra = {};
        for (const ek of Object.keys(rawSpec)) {
          if (UNSAFE_OBJECT_KEYS.has(ek) || ["name", "type", "options", "choices", "default", "required", "description"].includes(ek)) continue;
          const ce = pruneCleanWallyValue(rawSpec[ek]);
          if (ce !== undefined) extra[ek] = ce;
        }
        entries.push({
          inputKey: cleanKey,
          paramName,
          type: pType,
          options: Array.isArray(opts) ? opts : undefined,
          hasDefault,
          defaultVal: hasDefault ? cloneJsonValue(rawSpec.default) : undefined,
          required: typeof rawSpec.required === "boolean" ? rawSpec.required : undefined,
          description: typeof rawSpec.description === "string" && rawSpec.description.trim() ? rawSpec.description.trim() : undefined,
          extra
        });
      } else if (typeof rawSpec === "boolean") {
        entries.push({
          inputKey: cleanKey,
          paramName,
          type: "boolean",
          options: undefined,
          hasDefault: true,
          defaultVal: rawSpec,
          required: false,
          description: undefined,
          extra: {}
        });
      } else if (typeof rawSpec === "string" || typeof rawSpec === "number") {
        const strVal = String(rawSpec);
        const hasDef = strVal.trim() !== "";
        entries.push({
          inputKey: cleanKey,
          paramName,
          type: "string",
          options: undefined,
          hasDefault: hasDef,
          defaultVal: hasDef ? strVal : undefined,
          required: false,
          description: undefined,
          extra: {}
        });
      }
    }
  } else if (Array.isArray(rawDoc.parameters) && rawDoc.parameters.length > 0) {
    for (const rawParam of rawDoc.parameters) {
      if (!isPlainObject(rawParam)) continue;
      const cleanName = String(rawParam.name || "").trim();
      if (!cleanName) continue;
      const opts = pruneCleanWallyValue(Array.isArray(rawParam.choices) ? rawParam.choices : rawParam.options);
      const hasDefault = rawParam.default !== undefined && rawParam.default !== null && rawParam.default !== "";
      let pType = typeof rawParam.type === "string" && rawParam.type.trim() ? rawParam.type.trim() : "";
      if (!pType) {
        if (Array.isArray(opts) && opts.length > 0) pType = "choice";
        else if (typeof rawParam.default === "boolean") pType = "boolean";
        else pType = "string";
      }
      const extra = {};
      for (const ek of Object.keys(rawParam)) {
        if (UNSAFE_OBJECT_KEYS.has(ek) || ["name", "type", "options", "choices", "default", "required", "description"].includes(ek)) continue;
        const ce = pruneCleanWallyValue(rawParam[ek]);
        if (ce !== undefined) extra[ek] = ce;
      }
      entries.push({
        inputKey: cleanName,
        paramName: cleanName.toUpperCase().replace(/-/g, "_"),
        type: pType,
        options: Array.isArray(opts) ? opts : undefined,
        hasDefault,
        defaultVal: hasDefault ? cloneJsonValue(rawParam.default) : undefined,
        required: typeof rawParam.required === "boolean" ? rawParam.required : undefined,
        description: typeof rawParam.description === "string" && rawParam.description.trim() ? rawParam.description.trim() : undefined,
        extra
      });
    }
  }

  if (!entries.length) return undefined;

  if (style === "steps") {
    return entries.map((entry) => {
      const p = { name: entry.paramName, type: entry.type };
      if (entry.options && entry.options.length > 0) p.choices = entry.options;
      if (entry.hasDefault) p.default = entry.defaultVal;
      if (entry.required === true || (entry.required === false && !entry.hasDefault)) {
        p.required = entry.required;
      }
      if (entry.description) p.description = entry.description;
      for (const ek of Object.keys(entry.extra)) p[ek] = entry.extra[ek];
      return p;
    });
  }

  const inputsMap = {};
  for (const entry of entries) {
    const spec = { type: entry.type };
    if (entry.options && entry.options.length > 0) spec.options = entry.options;
    if (entry.hasDefault) spec.default = entry.defaultVal;
    if (entry.required === true || (entry.required === false && !entry.hasDefault)) {
      spec.required = entry.required;
    }
    if (entry.description) spec.description = entry.description;
    for (const ek of Object.keys(entry.extra)) spec[ek] = entry.extra[ek];
    inputsMap[entry.inputKey] = spec;
  }
  return inputsMap;
}

const STEP_CANONICAL_KNOWN_KEYS = new Set([
  "key",
  "name",
  "needs",
  "when",
  "if",
  "runs_on",
  "image",
  "network",
  "services",
  "workdir",
  "source",
  "env",
  "uses",
  "with",
  "approval",
  "run",
  "commands",
  "paths",
  "cache",
  "reports",
  "retry",
  "strategy",
  "timeout_seconds",
  "max_log_bytes",
  "continue_on_error",
  "allow_dynamic_steps",
  "id_token",
  "permissions",
  "environment",
  "secrets"
]);

const ROOT_CANONICAL_KNOWN_KEYS = new Set([
  "$schema",
  "name",
  "on",
  "schedule",
  "every_seconds",
  "branches",
  "inputs",
  "parameters",
  "concurrency",
  "runs_on",
  "priority",
  "workspace_id",
  "keep_runs",
  "keep_days",
  "acl",
  "env",
  "jobs",
  "steps"
]);

function formatCleanStepBody(rawStep, style) {
  const key = String((rawStep && rawStep.key) || "").trim();
  const rawName = String((rawStep && rawStep.name) || "").trim();
  const name = rawName || key;
  const out = {};

  if (style === "steps") {
    if (key) out.key = key;
    if (name) out.name = name;
  } else if (name && name !== key) {
    out.name = name;
  }

  const needsList = listField(rawStep && rawStep.needs);
  if (needsList.length > 0) out.needs = needsList;

  const cleanWhen = pruneCleanWallyValue(rawStep && rawStep.when);
  if (isPlainObject(cleanWhen)) out.when = cleanWhen;

  const stepIf = typeof (rawStep && rawStep.if) === "string" ? rawStep.if.trim() : "";
  if (stepIf && stepIf !== "success") out.if = stepIf;

  const stepRunsOn = listField(rawStep && rawStep.runs_on);
  if (stepRunsOn.length > 0) out.runs_on = stepRunsOn;

  const isApproval = isGateApproval(rawStep && rawStep.approval);
  const image = typeof (rawStep && rawStep.image) === "string" ? rawStep.image.trim() : "";
  if (!isApproval && image) out.image = image;

  const network = typeof (rawStep && rawStep.network) === "string" ? rawStep.network.trim() : "";
  if (!isApproval && network) out.network = network;

  const cleanServices = pruneCleanWallyValue(rawStep && rawStep.services);
  if (Array.isArray(cleanServices)) out.services = cleanServices;

  const workdir = typeof (rawStep && rawStep.workdir) === "string" ? rawStep.workdir.trim() : "";
  if (!isApproval && workdir) out.workdir = workdir;

  const cleanSource = pruneCleanWallyValue(rawStep && rawStep.source);
  if (isPlainObject(cleanSource)) out.source = cleanSource;

  const cleanEnv = pruneCleanWallyValue(rawStep && rawStep.env);
  if (isPlainObject(cleanEnv)) out.env = cleanEnv;

  const uses = typeof (rawStep && rawStep.uses) === "string" ? rawStep.uses.trim() : "";
  if (uses) out.uses = uses;

  const cleanWith = pruneCleanWallyValue(rawStep && rawStep.with);
  if (isPlainObject(cleanWith)) out.with = cleanWith;

  if (isApproval) {
    if (isPlainObject(rawStep.approval)) {
      const cleanedPol = pruneCleanWallyValue(rawStep.approval);
      out.approval = isPlainObject(cleanedPol) ? cleanedPol : true;
    } else {
      out.approval = true;
    }
  }

  const hasRawRun = rawStep && rawStep.run !== undefined && rawStep.run !== null;
  if (!isApproval) {
    if (style === "jobs") {
      if (hasRawRun) {
        const cleanedRun = pruneCleanRunValue(rawStep.run);
        if (cleanedRun !== undefined) out.run = cleanedRun;
      } else {
        const cmds = Array.isArray(rawStep && rawStep.commands)
          ? rawStep.commands.map((c) => String(c ?? "").trim()).filter(Boolean)
          : listField(rawStep && rawStep.commands, "lines");
        if (cmds.length > 0) out.run = cmds;
      }
    } else if (hasRawRun && isStructuredRunSpec(rawStep.run)) {
      const cleanedRun = pruneCleanRunValue(rawStep.run);
      if (cleanedRun !== undefined) out.run = cleanedRun;
    } else if (hasRawRun) {
      const lines = runSpecToDisplayLines(rawStep.run);
      if (lines.length > 0) out.commands = lines;
    } else {
      const cmds = Array.isArray(rawStep && rawStep.commands)
        ? rawStep.commands.map((c) => String(c ?? "").trim()).filter(Boolean)
        : listField(rawStep && rawStep.commands, "lines");
      if (cmds.length > 0) out.commands = cmds;
    }
  }

  const pathsList = listField(rawStep && rawStep.paths);
  if (pathsList.length > 0) out.paths = pathsList;

  const cleanCache = pruneCleanWallyValue(rawStep && rawStep.cache);
  if (isPlainObject(cleanCache)) out.cache = cleanCache;

  const cleanReports = pruneCleanWallyValue(rawStep && rawStep.reports);
  if (isPlainObject(cleanReports)) out.reports = cleanReports;

  const cleanRetry = pruneCleanWallyValue(rawStep && rawStep.retry);
  if (isPlainObject(cleanRetry)) out.retry = cleanRetry;

  const cleanStrategy = pruneCleanWallyValue(rawStep && rawStep.strategy);
  if (isPlainObject(cleanStrategy)) out.strategy = cleanStrategy;

  const timeout = Number(rawStep && rawStep.timeout_seconds);
  if (Number.isFinite(timeout) && timeout > 0 && timeout !== 60) {
    out.timeout_seconds = timeout;
  }

  const maxLogBytes = Number(rawStep && rawStep.max_log_bytes);
  if (Number.isFinite(maxLogBytes) && maxLogBytes > 0) {
    out.max_log_bytes = maxLogBytes;
  }

  if (rawStep && rawStep.continue_on_error === true) {
    out.continue_on_error = true;
  }

  if (rawStep && rawStep.allow_dynamic_steps === true) {
    out.allow_dynamic_steps = true;
  }

  if (rawStep && rawStep.id_token !== undefined && rawStep.id_token !== null && rawStep.id_token !== "none") {
    const cleanIdTok = pruneCleanWallyValue(rawStep.id_token);
    if (cleanIdTok !== undefined) out.id_token = cleanIdTok;
  }

  const cleanPerms = pruneCleanWallyValue(rawStep && rawStep.permissions);
  if (cleanPerms !== undefined) out.permissions = cleanPerms;

  const cleanEnvTarget = pruneCleanWallyValue(rawStep && rawStep.environment);
  if (cleanEnvTarget !== undefined) out.environment = cleanEnvTarget;

  const cleanSecrets = pruneCleanWallyValue(rawStep && rawStep.secrets);
  if (cleanSecrets !== undefined) out.secrets = cleanSecrets;

  if (isPlainObject(rawStep)) {
    for (const extraKey of Object.keys(rawStep)) {
      if (UNSAFE_OBJECT_KEYS.has(extraKey) || STEP_CANONICAL_KNOWN_KEYS.has(extraKey)) continue;
      const cleanedExtra = pruneCleanWallyValue(rawStep[extraKey]);
      if (cleanedExtra !== undefined) out[extraKey] = cleanedExtra;
    }
  }

  return out;
}

function formatCleanWallyDoc(doc, opts = { style: "jobs" }) {
  const style = opts && opts.style === "steps" ? "steps" : "jobs";
  const unwrapped = unwrapWallyDocument(doc);
  const safeDoc = isPlainObject(unwrapped) ? unwrapped : {};
  const out = {};

  if (typeof safeDoc.$schema === "string" && safeDoc.$schema.trim()) {
    out.$schema = safeDoc.$schema.trim();
  }

  const cleanName = String(safeDoc.name || "").trim();
  if (cleanName) out.name = cleanName;

  const cleanOn = pruneCleanWallyValue(safeDoc.on);
  if (cleanOn !== undefined) out.on = cleanOn;

  const everyNum = Number(safeDoc.every_seconds);
  const hasEvery = safeDoc.every_seconds !== null && safeDoc.every_seconds !== undefined && safeDoc.every_seconds !== "" && Number.isFinite(everyNum) && everyNum >= 1;
  const cleanSchedule = pruneCleanWallyValue(safeDoc.schedule);
  if (!hasEvery && isPlainObject(cleanSchedule)) {
    out.schedule = cleanSchedule;
  }
  if (hasEvery) {
    out.every_seconds = everyNum;
  }

  const branches = listField(safeDoc.branches);
  if (branches.length > 0) out.branches = branches;

  const formattedInputsOrParams = formatCleanInputsOrParameters(safeDoc, style);
  if (formattedInputsOrParams !== undefined) {
    if (style === "steps") out.parameters = formattedInputsOrParams;
    else out.inputs = formattedInputsOrParams;
  }

  const cleanConcurrency = pruneCleanWallyValue(safeDoc.concurrency);
  if (isPlainObject(cleanConcurrency)) out.concurrency = cleanConcurrency;

  const pipeRunsOn = listField(safeDoc.runs_on);
  if (pipeRunsOn.length > 0) out.runs_on = pipeRunsOn;

  const priority = typeof safeDoc.priority === "string" ? safeDoc.priority.trim() : "";
  if (priority && priority !== "normal") out.priority = priority;

  const keepRuns = Number(safeDoc.keep_runs);
  if (safeDoc.keep_runs !== null && safeDoc.keep_runs !== undefined && safeDoc.keep_runs !== "" && Number.isFinite(keepRuns) && keepRuns > 0) {
    out.keep_runs = keepRuns;
  }

  const keepDays = Number(safeDoc.keep_days);
  if (safeDoc.keep_days !== null && safeDoc.keep_days !== undefined && safeDoc.keep_days !== "" && Number.isFinite(keepDays) && keepDays > 0) {
    out.keep_days = keepDays;
  }

  const cleanAcl = pruneCleanWallyValue(safeDoc.acl);
  if (isPlainObject(cleanAcl)) out.acl = cleanAcl;

  const cleanPipeEnv = pruneCleanWallyValue(safeDoc.env);
  if (isPlainObject(cleanPipeEnv)) out.env = cleanPipeEnv;

  const workspaceId = typeof safeDoc.workspace_id === "string" ? safeDoc.workspace_id.trim() : "";
  if (workspaceId && workspaceId !== "default") out.workspace_id = workspaceId;

  for (const extraKey of Object.keys(safeDoc)) {
    if (
      UNSAFE_OBJECT_KEYS.has(extraKey) ||
      ROOT_CANONICAL_KNOWN_KEYS.has(extraKey) ||
      PIPELINE_READONLY_META_KEYS.has(extraKey)
    ) {
      continue;
    }
    const cleanedExtra = pruneCleanWallyValue(safeDoc[extraKey]);
    if (cleanedExtra !== undefined) out[extraKey] = cleanedExtra;
  }

  const rawSteps = normalizeIncomingWallySteps(safeDoc);
  if (style === "steps") {
    out.steps = rawSteps.map((step) => formatCleanStepBody(step, "steps"));
  } else {
    const jobsMap = {};
    rawSteps.forEach((step, idx) => {
      const jobKey = String((step && step.key) || `step-${idx + 1}`).trim();
      if (!jobKey || UNSAFE_OBJECT_KEYS.has(jobKey)) return;
      jobsMap[jobKey] = formatCleanStepBody({ ...step, key: jobKey }, "jobs");
    });
    out.jobs = jobsMap;
  }

  return out;
}

function serializeStudioEditorJson(doc) {
  const targetDoc = doc || readDoc();
  if (draft.jsonStyle === "jobs") {
    return JSON.stringify(formatCleanWallyDoc(targetDoc, { style: "jobs" }), null, 2);
  }
  return JSON.stringify(targetDoc, null, 2);
}

function readStepCommands(step) {
  const text = String((step && step.commands) || "");
  const preserved = Array.isArray(step && step.commandsList) ? step.commandsList : null;
  if (preserved && preserved.join("\n") === text) {
    return preserved.map((item) => String(item).trim()).filter(Boolean);
  }
  return listField(text, "lines");
}

function cacheSpec(step) {
  const cache = step && step.cache;
  if (!cache || typeof cache !== "object") return null;
  const keyFiles = listField(cache.key_files);
  const paths = listField(cache.paths);
  if (!keyFiles.length || !paths.length) return null;
  return { key_files: keyFiles, paths: paths };
}

function listField(value, mode) {
  if (Array.isArray(value)) return value.map((item) => String(item).trim()).filter(Boolean);
  const splitter = mode === "lines" ? /\n/ : /[\n,]/;
  return String(value || "").split(splitter).map((item) => item.trim()).filter(Boolean);
}

function readDoc() {
  const branches = listField(draft.branches);
  const doc = {};
  if (draft.extra && typeof draft.extra.$schema === "string" && draft.extra.$schema.trim()) {
    doc.$schema = draft.extra.$schema.trim();
  }
  doc.name = String(draft.name || "").trim();
  doc.steps = draft.steps.map((step) => {
      const approval = isGateApproval(step.approval);
      const key = String(step.key || "").trim();
      const preserveStructuredRun = hasPreservedStructuredRunSpec(step);
      const item = {
        key,
        name: String(step.name || "").trim() || key,
        ...(preserveStructuredRun
          ? { run: cloneJsonValue(step.runSpec) }
          : { commands: approval ? [] : readStepCommands(step) }),
        needs: listField(step.needs),
        if: step.if || "success",
        continue_on_error: step.continue_on_error === true,
        paths: listField(step.paths)
      };
      if (approval) item.approval = cloneJsonValue(gateApprovalValue(step.approval));
      const workdir = String(step.workdir || "").trim();
      if (!approval && workdir) {
        item.workdir = workdir;
      }
      if (step.when && isPlainObject(step.when) && Object.keys(step.when).length > 0) {
        item.when = cloneJsonValue(step.when);
      }
      const timeout = Number(step.timeout_seconds);
      if (Number.isInteger(timeout) && timeout >= 10 && timeout <= 86400 && timeout !== 60) {
        item.timeout_seconds = timeout;
      }
      const maxLogBytes = Number(step.max_log_bytes);
      if (Number.isInteger(maxLogBytes) && maxLogBytes >= 1024) {
        item.max_log_bytes = maxLogBytes;
      }
      const image = String(step.image || "").trim();
      if (!approval && image) item.image = image;
      if (!approval && image && step.network === "egress") item.network = "egress";
      const provider = String(step.provider || "").trim();
      const repo = String(step.repo || "").trim();
      const revision = String(step.revision || "").trim();
      if (provider && repo && revision) {
        item.source = { provider, repo, revision };
      }
      const cache = cacheSpec(step);
      if (cache) item.cache = cache;
      const uses = String(step.uses || "").trim();
      if (uses) {
        item.uses = uses;
        if (step.with && typeof step.with === "object" && !Array.isArray(step.with)) {
          item.with = cloneJsonValue(step.with);
        }
        if (Array.isArray(item.commands) && !item.commands.length) delete item.commands;
      }
      const stepRunsOn = listField(step.runs_on);
      if (stepRunsOn.length > 0) {
        item.runs_on = stepRunsOn;
      }
      if (step && step.extra && typeof step.extra === "object" && !Array.isArray(step.extra)) {
        for (const extraKey of Object.keys(step.extra)) {
          if (UNSAFE_OBJECT_KEYS.has(extraKey) || STEP_MANAGED_KEYS.has(extraKey)) continue;
          if (step.extra[extraKey] !== undefined) {
            item[extraKey] = cloneJsonValue(step.extra[extraKey]);
          }
        }
      }
      return item;
    });
  if (draft.extra && typeof draft.extra === "object" && !Array.isArray(draft.extra)) {
    for (const extraKey of Object.keys(draft.extra)) {
      if (
        extraKey === "$schema" ||
        UNSAFE_OBJECT_KEYS.has(extraKey) ||
        PIPELINE_MANAGED_KEYS.has(extraKey) ||
        PIPELINE_READONLY_META_KEYS.has(extraKey)
      ) {
        continue;
      }
      if (draft.extra[extraKey] !== undefined) {
        doc[extraKey] = cloneJsonValue(draft.extra[extraKey]);
      }
    }
  }
  if (branches.length) doc.branches = branches;
  const every = String(draft.every_seconds || "").trim();
  if (every) {
    const seconds = Number(every);
    if (Number.isInteger(seconds) && seconds >= 1) {
      doc.every_seconds = seconds;
      delete doc.schedule;
    }
  }
  if (Array.isArray(draft.parameters) && draft.parameters.length) {
    doc.parameters = cloneJsonValue(draft.parameters);
  }
  const pipeRunsOn = listField(draft.runs_on);
  if (pipeRunsOn.length > 0) {
    doc.runs_on = pipeRunsOn;
  }
  return doc;
}

function clampStudioStepIndex() {
  if (!draft.steps.length) {
    state.studioStepIndex = 0;
    return null;
  }
  const raw = Number.isInteger(state.studioStepIndex) ? state.studioStepIndex : 0;
  const clamped = Math.min(Math.max(raw, 0), draft.steps.length - 1);
  state.studioStepIndex = clamped;
  return clamped;
}

function writeDoc(doc, keepText) {
  const unwrapped = unwrapWallyDocument(doc);
  const safeDoc = isPlainObject(unwrapped) ? unwrapped : {};
  if (isPlainObject(safeDoc.jobs) && !Array.isArray(safeDoc.steps)) {
    draft.jsonStyle = "jobs";
  } else if (keepText && Array.isArray(safeDoc.steps) && !isPlainObject(safeDoc.jobs)) {
    draft.jsonStyle = "steps";
  }
  const text = keepText ? draft.text : null;
  draft.name = String(safeDoc.name || "").trim();
  const branches = Array.isArray(safeDoc.branches) ? safeDoc.branches : listField(safeDoc.branches);
  draft.branches = branches.join(", ");
  const every = safeDoc.every_seconds;
  draft.every_seconds = every === null || every === undefined || every === "" ? "" : String(every);
  draft.parameters = normalizeInputsToParameters(safeDoc);
  const docRunsOn = Array.isArray(safeDoc.runs_on) ? safeDoc.runs_on : listField(safeDoc.runs_on);
  draft.runs_on = docRunsOn.join(", ");
  const hasServerMeta = [
    "id",
    "inserted_at",
    "created_at",
    "updated_at",
    "schema_version",
    "definition_hash",
    "origin"
  ].some((metaKey) => Object.prototype.hasOwnProperty.call(safeDoc, metaKey));
  const docExtra = {};
  for (const key of Object.keys(safeDoc)) {
    if (
      UNSAFE_OBJECT_KEYS.has(key) ||
      PIPELINE_MANAGED_KEYS.has(key) ||
      PIPELINE_READONLY_META_KEYS.has(key)
    ) {
      continue;
    }
    const val = safeDoc[key];
    if (val === undefined) continue;
    if (hasServerMeta && val === null && PIPELINE_SERVER_NULLABLE_KEYS.has(key)) continue;
    docExtra[key] = cloneJsonValue(val);
  }
  draft.extra = docExtra;
  const incomingSteps = normalizeIncomingWallySteps(safeDoc);
  draft.steps = incomingSteps.map((step) => {
    const source = step && step.source ? step.source : {};
    const hasRun = Boolean(step && Object.prototype.hasOwnProperty.call(step, "run") && step.run !== null && step.run !== undefined);
    const commands = hasRun
      ? runSpecToDisplayLines(step.run)
      : (Array.isArray(step && step.commands) ? step.commands : listField(step && step.commands, "lines"));
    const commandsJoined = commands.join("\n");
    const preservedRunSpec = hasRun ? cloneJsonValue(step.run) : null;
    const workdir = (step && typeof step.workdir === "string" && step.workdir.trim()) ? step.workdir.trim() : "";
    const whenVal = (step && isPlainObject(step.when) && Object.keys(step.when).length > 0)
      ? cloneJsonValue(step.when)
      : null;
    const needs = Array.isArray(step && step.needs) ? step.needs : listField(step && step.needs);
    const paths = Array.isArray(step && step.paths) ? step.paths : listField(step && step.paths);
    const stepRunsOn = Array.isArray(step && step.runs_on) ? step.runs_on : listField(step && step.runs_on);
    const stepExtra = {};
    if (step && typeof step === "object" && !Array.isArray(step)) {
      for (const stepKey of Object.keys(step)) {
        if (UNSAFE_OBJECT_KEYS.has(stepKey) || STEP_MANAGED_KEYS.has(stepKey)) continue;
        if (step[stepKey] !== undefined) stepExtra[stepKey] = cloneJsonValue(step[stepKey]);
      }
    }
    const approvalVal = cloneJsonValue(gateApprovalValue(step && step.approval));
    const hasPolicyObj = Boolean(approvalVal && typeof approvalVal === "object" && !Array.isArray(approvalVal));
    return {
      key: String((step && step.key) || ""),
      name: String((step && (step.name || step.key)) || ""),
      commands: commandsJoined,
      commandsList: commands.slice(),
      runSpec: preservedRunSpec,
      runDisplayText: hasRun ? commandsJoined : "",
      workdir,
      when: whenVal,
      needs: needs.join(", "),
      provider: String(source.provider || ""),
      repo: String(source.repo || ""),
      revision: String(source.revision || ""),
      image: step && step.image ? String(step.image) : "",
      network: step && step.network === "egress" ? "egress" : "",
      if: String((step && step.if) || "success"),
      continue_on_error: Boolean(step && step.continue_on_error),
      approval: approvalVal,
      savedApprovalPolicy: hasPolicyObj ? cloneJsonValue(approvalVal) : null,
      approvalWasObject: hasPolicyObj,
      timeout_seconds: Number(step && step.timeout_seconds) || 60,
      max_log_bytes: Number(step && step.max_log_bytes) || 0,
      paths: paths.join("\n"),
      cache: cacheSpec(step),
      uses: step && step.uses ? String(step.uses) : "",
      with: step && step.with && typeof step.with === "object" && !Array.isArray(step.with) ? cloneJsonValue(step.with) : null,
      runs_on: stepRunsOn.join(", "),
      extra: stepExtra
    };
  });
  clampStudioStepIndex();
  draft.text = text === null ? serializeStudioEditorJson(readDoc()) : text;
}

function syncDraft() {
  const page = route();
  if (page === "edit") {
    const id = editId();
    const pipeline = state.pipelines.find((item) => item.id === id);
    if (draft.loadedFor === `edit:${id}`) return;
    state.studioFileMenuOpen = false;
    state.studioTriggersOpen = false;
    state.studioStepAdvancedOpen = false;
    if (!pipeline) {
      if (state.health !== null || state.pipelines.length) {
        draft.id = id;
        draft.missing = true;
        draft.loadedFor = `edit:${id}`;
      }
      return;
    }
    draft.id = id;
    draft.missing = false;
    draft.loadedFor = `edit:${id}`;
    draft.jsonStyle = isPlainObject(pipeline.jobs) && !Array.isArray(pipeline.steps) ? "jobs" : "steps";
    state.studioStepIndex = 0;
    state.inspectorOpen = true;
    const sourceStep = normalizeIncomingWallySteps(pipeline).find((step) => step && step.source && step.source.provider);
    if (pipeline.provider) state.webhookProvider = pipeline.provider;
    else if (sourceStep) state.webhookProvider = sourceStep.source.provider;
    writeDoc(pipeline, false);
    if (draft.steps[0] && String(draft.steps[0].provider || "").trim() && !String(draft.steps[0].repo || "").trim()) {
      state.studioStepAdvancedOpen = true;
    }
    draft.bindOrigin = pipeline.origin === "git" ? "git" : "studio";
    draft.bindProvider = pipeline.provider || "";
    draft.bindRepo = pipeline.repo || "";
    draft.bindFilePath = normalizeManifestFilePath(pipeline.file_path);
    draft.bindRevision = "";
    draft.bindBusy = false;
    draft.wallyJsonState = "";
    draft.dirty = false;
    return;
  }
  if (page === "new") {
    const bpSlug = newBlueprintSlug();
    const loadKey = bpSlug ? `new:${bpSlug}` : "new";
    if (draft.loadedFor !== loadKey) {
      draft.loadedFor = loadKey;
      draft.id = null;
      draft.missing = false;
      draft.dirty = false;
      draft.name = "";
      draft.branches = "";
      draft.every_seconds = "";
      draft.parameters = [];
      draft.runs_on = "";
      draft.jsonStyle = "steps";
      draft.extra = {};
      draft.steps = defaultSteps();
      draft.bindOrigin = "studio";
      draft.bindProvider = "";
      draft.bindRepo = "";
      draft.bindFilePath = ".wally.json";
      draft.bindRevision = "";
      draft.bindBusy = false;
      draft.wallyJsonState = "";
      state.studioStepIndex = 0;
      state.inspectorOpen = true;
      state.studioFileMenuOpen = false;
      state.studioTriggersOpen = false;
      state.studioStepAdvancedOpen = false;
      draft.text = serializeStudioEditorJson(readDoc());
      if (bpSlug && typeof hydrateStudioBlueprintFromSlug === "function") {
        hydrateStudioBlueprintFromSlug(bpSlug);
      }
    }
  }
}

function stageOverviewHtml(doc) {
  if (!doc.steps.length) return "";
  const { cols, hasCycle } = analyzeDag(doc.steps);
  const pills = cols.map((col, idx) => {
    const keys = col.map((item) => item.key).join(" ∥ ");
    return `<span class="micro-tag micro-teal">${wwText('Estágio', 'Stage')} ${idx + 1}: ${esc(keys)}</span>`;
  });
  if (hasCycle) {
    pills.push(`<span class="micro-tag micro-soft">${wwText('Ciclo detectado nas dependências', 'Dependency cycle detected')}</span>`);
  }
  return pills.join("");
}

function boardNodes() {
  const doc = readDoc();
  if (!doc.steps.length) return `<p class="empty">${wwText("Nenhum step configurado. Adicione um step ou edite o JSON.", "No steps configured. Add a step or edit the JSON.")}</p>`;
  const activeIdx = clampStudioStepIndex();
  const { stageByKey } = analyzeDag(doc.steps);
  return doc.steps.map((step, index) => {
    const needs = step.needs || [];
    const first = index === 0 ? " disabled" : "";
    const last = index === doc.steps.length - 1 ? " disabled" : "";
    const selected = activeIdx === index;
    const isEditing = selected && state.inspectorOpen;
    const selectLabel = isEditing ? wwText('Editando', 'Editing') : (selected ? wwText('Abrir inspector', 'Open inspector') : wwText('Configurar', 'Configure'));
    const logOpen = Boolean(step.key && state.inspectKey === step.key);
    const stageInfo = stageByKey.get(step.key) || { stage: 1, parallel: false };
    const badges = [];
    const studioMatrixBadge = matrixBadgeHtml(step);
    const studioStrategyAxes = resolveStepStrategySummary(step);
    if (studioMatrixBadge) badges.push(studioMatrixBadge);
    else if (studioStrategyAxes) badges.push(`<span class="micro-tag micro-elixir">Matrix (${esc(studioStrategyAxes)})</span>`);
    if (isGateApproval(step.approval)) badges.push(`<span class="micro-tag micro-warn">gate</span>`);
    if (step.if === "failure") badges.push(`<span class="micro-tag micro-warn">if: failure</span>`);
    else if (step.if === "always") badges.push(`<span class="micro-tag">if: always</span>`);
    if (step.continue_on_error) badges.push(`<span class="micro-tag micro-soft">${wwText('segue em erro', 'continue on error')}</span>`);
    if (step.uses) badges.push(`<span class="micro-tag">uses: ${esc(step.uses)}</span>`);
    if (Array.isArray(step.runs_on) && step.runs_on.length) badges.push(`<span class="micro-tag micro-elixir">runs_on: ${esc(step.runs_on.join(","))}</span>`);
    if (step.image) badges.push(`<span class="micro-tag">img: ${esc(step.image)}</span>`);
    if (step.workdir) badges.push(`<span class="micro-tag">workdir: ${esc(step.workdir)}</span>`);
    if (isPlainObject(step.when) && Object.keys(step.when).length) badges.push(`<span class="micro-tag micro-teal">when</span>`);
    if (step.source && step.source.provider) badges.push(`<span class="micro-tag">${esc(providerNames[step.source.provider] || step.source.provider)}</span>`);
    if (step.timeout_seconds && step.timeout_seconds !== 60) badges.push(`<span class="micro-tag">${esc(step.timeout_seconds)}s</span>`);

    let needsSummaryHtml = `<span class="need-chip is-root">${wwText('Raiz', 'Root')}</span>`;
    if (needs.length) {
      const visibleNeeds = needs.slice(0, 2).map((k) => `<span class="need-chip">${esc(k)}</span>`).join("");
      const restCount = needs.length > 2 ? `<span class="need-chip is-root">+${needs.length - 2}</span>` : "";
      needsSummaryHtml = `<span class="node-needs-k">${wwText('Espera:', 'Waits for:')}</span>${visibleNeeds}${restCount}`;
    }

    const previewCmd = stepDisplayCommandsArray(step)[0] || wwText('sem comando', 'no command');

    return `<article class="node${selected ? " is-selected" : ""}${selected && !state.inspectorOpen ? " is-inspector-closed" : ""}" data-step-index="${index}">
      <div class="node-stage-row">
        <span class="stage-pill">${wwText('Estágio', 'Stage')} ${stageInfo.stage}${stageInfo.parallel ? wwText(' · Paralelo', ' · Parallel') : ""}</span>
        <button type="button" class="quiet" data-action="select-step" data-index="${index}" data-focus-id="select-${index}" aria-pressed="${isEditing ? "true" : "false"}" aria-expanded="${isEditing ? "true" : "false"}" aria-controls="step-inspector">${selectLabel}</button>
      </div>
      <header><strong>${esc(step.name || step.key || `Step ${index + 1}`)}</strong><code>${esc(step.key)}</code></header>
      <p class="node-cmd">${esc(isGateApproval(step.approval) ? wwText('gate de aprovação manual', 'manual approval gate') : (step.uses ? `uses ${step.uses}` : previewCmd))}</p>
      <div class="node-badges">${badges.join("")}</div>
      <div class="node-actions">
        <button type="button" class="quiet" data-action="move-step" data-index="${index}" data-dir="-1" data-focus-id="before-${index}" aria-keyshortcuts="Alt+ArrowLeft" aria-label="${esc(wwText(`Mover ${step.key} para a posição anterior`, `Move ${step.key} to the previous position`))}"${first}>${wwText('Mover antes', 'Move earlier')}</button>
        <button type="button" class="quiet" data-action="move-step" data-index="${index}" data-dir="1" data-focus-id="after-${index}" aria-keyshortcuts="Alt+ArrowRight" aria-label="${esc(wwText(`Mover ${step.key} para a posição seguinte`, `Move ${step.key} to the next position`))}"${last}>${wwText('Mover depois', 'Move later')}</button>
        <span class="drag-handle" draggable="true" data-step-index="${index}" data-drop="reorder" aria-hidden="true">${wwText('Arrastar', 'Drag')}</span>
        <button type="button" class="quiet" data-action="inspect-step" data-key="${esc(step.key)}" data-focus-id="inspect-${esc(step.key)}" aria-expanded="${logOpen ? "true" : "false"}" aria-controls="studio-log-preview">${wwText('Ver log', 'View log')}</button>
        <button type="button" class="quiet danger-quiet" data-action="remove-step" data-index="${index}" data-focus-id="remove-${index}" ${doc.steps.length < 2 ? "disabled" : ""}>${wwText('Remover', 'Remove')}</button>
      </div>
      <div class="node-needs-strip" data-step-index="${index}" data-drop="need" title="${needs.length ? `${wwText('Espera:', 'Waits for:')} ${esc(needs.join(", "))}` : wwText('Step raiz (sem dependências anteriores)', 'Root step (no upstream dependencies)')}">
        ${needsSummaryHtml}
      </div>
    </article>`;
  }).join("");
}

function computeDownstreamKeys(steps, sourceKey) {
  const cleanRoot = String(sourceKey || "").trim();
  const visited = new Set();
  if (!cleanRoot) return visited;
  const dependentsByKey = new Map();
  (steps || []).forEach((s) => {
    const k = String((s && s.key) || "").trim();
    if (!k) return;
    const needs = Array.isArray(s.needs) ? s.needs : listField(s.needs);
    needs.forEach((dep) => {
      if (!dependentsByKey.has(dep)) dependentsByKey.set(dep, []);
      dependentsByKey.get(dep).push(k);
    });
  });
  const queue = [...(dependentsByKey.get(cleanRoot) || [])];
  while (queue.length) {
    const cur = queue.shift();
    if (!cur || visited.has(cur) || cur === cleanRoot) continue;
    visited.add(cur);
    const nextList = dependentsByKey.get(cur) || [];
    for (const nxt of nextList) {
      if (!visited.has(nxt)) queue.push(nxt);
    }
  }
  return visited;
}

function renderInspectorNeedsActiveHtml(idx) {
  const step = draft.steps[idx];
  if (!step) return "";
  const activeNeeds = listField(step.needs);
  if (!activeNeeds.length) {
    return `<span class="hint">${wwText("Nenhuma dependência — este step inicia no Estágio 1 (Raiz).", "No dependencies — this step starts in Stage 1 (Root).")}</span>`;
  }
  return activeNeeds.map((needKey) => (
    `<button type="button" class="need-active-pill" data-action="remove-step-need" data-step-idx="${idx}" data-need-key="${esc(needKey)}" aria-label="${wwText('Remover dependência', 'Remove dependency')} ${esc(needKey)}">${esc(needKey)} <span aria-hidden="true">×</span></button>`
  )).join("");
}

function renderInspectorNeedsCandidatesHtml(idx) {
  const doc = readDoc();
  const step = doc.steps[idx];
  if (!step) return "";
  const activeSet = new Set(step.needs || []);
  const downstreamSet = computeDownstreamKeys(doc.steps, step.key);
  const q = String(state.studioNeedsFilter || "").trim().toLowerCase();

  const items = [];
  doc.steps.forEach((cand, candIdx) => {
    if (!cand.key) return;
    if (q && !`${cand.key} ${cand.name || ""}`.toLowerCase().includes(q)) return;
    const isSelf = candIdx === idx;
    const isDownstream = !isSelf && downstreamSet.has(cand.key);
    const checked = activeSet.has(cand.key);
    const blocked = (isSelf || isDownstream) && !checked;
    const inputId = `insp-need-${idx}-${cand.key}`;
    const cycleTag = isSelf
      ? `<span class="cycle-badge">${wwText('próprio', 'self')}</span>`
      : isDownstream
        ? `<span class="cycle-badge">${wwText('gera ciclo', 'creates a cycle')}</span>`
        : "";
    items.push(`<label class="need-cand-item${blocked ? " is-disabled" : ""}" for="${esc(inputId)}">
      <span class="need-cand-left">
        <input id="${esc(inputId)}" type="checkbox" data-need-index="${idx}" data-need-key="${esc(cand.key)}" data-focus-id="need-${idx}-${esc(cand.key)}"${checked ? " checked" : ""}${blocked ? " disabled" : ""} />
        <code title="${esc(cand.name ? `${cand.name} (${cand.key})` : cand.key)}">${esc(cand.key)}</code>
      </span>
      ${cycleTag}
    </label>`);
  });

  if (!items.length) {
    return `<p class="hint">${wwText('Nenhum step corresponde ao filtro', 'No steps match the filter')} "${esc(state.studioNeedsFilter)}".</p>`;
  }
  return items.join("");
}

function renderInspectorNeedsSectionHtml(idx) {
  return `<div class="inspector-needs-box" id="inspector-needs-box">
    <div class="inspector-needs-head">
      <strong>${wwText('Dependências anteriores', 'Upstream dependencies')} (<code>needs</code>)</strong>
      <label class="sr-only" for="step-needs-filter">${wwText("Filtrar steps candidatos a dependência", "Filter potential dependencies")}</label>
      <input id="step-needs-filter" type="search" placeholder="${wwText('Filtrar por nome ou key...', 'Filter by name or key...')}" value="${esc(state.studioNeedsFilter || "")}" autocomplete="off" />
    </div>
    <div id="inspector-needs-active" class="needs-active-row">${renderInspectorNeedsActiveHtml(idx)}</div>
    <div id="inspector-needs-candidates" class="needs-candidates-grid">${renderInspectorNeedsCandidatesHtml(idx)}</div>
  </div>`;
}

function studioModeSwitchHtml() {
  const mode = state.studioMode || "split";
  const opts = [
    ["visual", "Visual"],
    ["split", wwText('Dividido', 'Split')],
    ["json", "JSON"]
  ];
  return `<div class="studio-mode-switch" role="group" aria-label="${wwText('Modo de exibição do Studio', 'Studio view mode')}">${
    opts.map(([val, label]) => (
      `<button type="button" class="mode-seg-btn" data-action="set-studio-mode" data-mode="${val}" data-focus-id="studio-mode-${val}" aria-pressed="${mode === val ? "true" : "false"}">${label}</button>`
    )).join("")
  }</div>`;
}

function studioChevronSvg(extraClass = "") {
  const cls = extraClass ? ` class="${extraClass}"` : "";
  return `<svg${cls} viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false"><path d="m4 6 4 4 4-4"/></svg>`;
}

function studioFileMenuHtml(scope = "board") {
  const cleanScope = scope === "json" ? "json" : "board";
  const isOpen = Boolean(state.studioFileMenuOpen && (state.studioFileMenuScope || "board") === cleanScope);
  const suffix = cleanScope === "json" ? "-json" : "";
  return `<div class="studio-file-menu-wrap">
    <button type="button" class="secondary studio-file-menu-btn" data-action="toggle-studio-file-menu" data-menu-scope="${cleanScope}" data-focus-id="studio-file-menu-${cleanScope}" aria-haspopup="menu" aria-expanded="${isOpen ? "true" : "false"}">
      <span>${wwText("Arquivo .wally.json", ".wally.json file")}</span>
      ${studioChevronSvg("studio-menu-chevron")}
    </button>
    <div class="studio-file-menu" role="menu"${isOpen ? "" : " hidden"}>
      <button type="button" class="studio-file-menu-item" role="menuitem" data-action="import-wally-json" data-focus-id="import-wally-json${suffix}">${wwText("Importar .json / JSONC…", "Import .json / JSONC…")}</button>
      <button type="button" class="studio-file-menu-item" role="menuitem" data-action="format-clean-wally-json" data-focus-id="format-clean-wally-json${suffix}">${wwText("Simplificar JSON (padrão jobs)", "Simplify JSON (jobs standard)")}</button>
      <button type="button" class="studio-file-menu-item" role="menuitem" data-action="export-wally-json" data-focus-id="export-wally-json${suffix}">${wwText("Baixar .wally.json", "Download .wally.json")}</button>
      <button type="button" class="studio-file-menu-item" role="menuitem" data-action="copy-wally-json" data-focus-id="copy-wally-json${suffix}">${state.copiedWallyJson ? wwText("JSON copiado ✓", "JSON copied ✓") : wwText("Copiar JSON", "Copy JSON")}</button>
    </div>
  </div>`;
}

function closeStudioFileMenuDom() {
  if (!state.studioFileMenuOpen) return;
  state.studioFileMenuOpen = false;
  document.querySelectorAll(".studio-file-menu").forEach((menuEl) => {
    menuEl.hidden = true;
    menuEl.setAttribute("hidden", "");
  });
  document.querySelectorAll(".studio-file-menu-btn").forEach((btnEl) => {
    btnEl.setAttribute("aria-expanded", "false");
  });
  lastHtml = "";
}

function copyWallyJsonButtonLabel(btn, copied) {
  if (btn && btn.classList && btn.classList.contains("studio-file-menu-item")) {
    return copied ? wwText("JSON copiado ✓", "JSON copied ✓") : wwText("Copiar JSON", "Copy JSON");
  }
  if (btn && btn.dataset && btn.dataset.focusId === "copy-wally-json-pane") {
    return copied ? wwText("Copiado", "Copied") : wwText("Copiar", "Copy");
  }
  return copied ? wwText("Copiado", "Copied") : wwText("Copiar .wally.json", "Copy .wally.json");
}

function studioTriggersPillsHtml() {
  const pills = [];
  const branchLabel = String(draft.branches || "").trim() || "main";
  pills.push(`<span class="studio-pill-chip" title="${wwText("Branch", "Branch")}: ${esc(branchLabel)}">${wwText("Branch", "Branch")}: ${esc(branchLabel)}</span>`);
  const everyClean = String(draft.every_seconds || "").trim();
  if (everyClean) {
    pills.push(`<span class="studio-pill-chip is-accent">${wwText("Agenda", "Schedule")}: ${esc(everyClean)}s</span>`);
  } else if (draft.extra && draft.extra.schedule && draft.extra.schedule.cron) {
    pills.push(`<span class="studio-pill-chip is-accent">Cron: ${esc(String(draft.extra.schedule.cron))}</span>`);
  }
  const cleanProv = String(draft.bindProvider || "").trim();
  const cleanRepo = String(draft.bindRepo || "").trim();
  if ((cleanProv === "github" || cleanProv === "gitlab") && cleanRepo) {
    pills.push(`<span class="studio-pill-chip is-elixir">${wwText("Auto-sync Git (25s)", "Git auto-sync (25s)")}</span>`);
  }
  return pills.join("");
}

function stepAdvancedPillsHtml(step) {
  if (!step) return "";
  const pills = [];
  if (String(step.image || "").trim()) {
    pills.push(`<span class="studio-pill-chip is-accent">OCI</span>`);
  }
  if (String(step.provider || "").trim()) {
    const provLabel = providerNames[step.provider] || step.provider;
    pills.push(`<span class="studio-pill-chip is-elixir">SCM: ${esc(provLabel)}</span>`);
  }
  const pathsList = listField(step.paths);
  if (pathsList.length > 0) {
    pills.push(`<span class="studio-pill-chip">${wwText("Artefatos", "Artifacts")} (${pathsList.length})</span>`);
  }
  const runsOnList = listField(step.runs_on);
  if (runsOnList.length > 0) {
    pills.push(`<span class="studio-pill-chip is-elixir" title="runs_on: ${esc(runsOnList.join(", "))}">runs_on: ${esc(runsOnList.join(","))}</span>`);
  }
  if (step.if && step.if !== "success") {
    pills.push(`<span class="studio-pill-chip is-warn">if=${esc(step.if)}</span>`);
  }
  if (Boolean(step.continue_on_error)) {
    pills.push(`<span class="studio-pill-chip is-warn">continue_on_error</span>`);
  }
  const stratAxes = resolveStepStrategySummary(step);
  if (stratAxes) {
    pills.push(`<span class="studio-pill-chip is-elixir">Matrix</span>`);
  }
  const rawTimeout = step.timeout_seconds;
  const numTimeout = rawTimeout === "" || rawTimeout == null ? 60 : Number(rawTimeout);
  if (rawTimeout !== "" && rawTimeout != null && numTimeout !== 60) {
    pills.push(`<span class="studio-pill-chip">${esc(String(rawTimeout))}s</span>`);
  }
  if (!pills.length) {
    return `<span class="studio-pill-chip is-muted">${wwText("Padrão (sh · 60s)", "Default (sh · 60s)")}</span>`;
  }
  return pills.join("");
}

function boardEdgesHtml(doc) {
  return doc.steps.flatMap((step) => (step.needs || []).map((need) => `<span class="edge">${esc(need)} → ${esc(step.key)}</span>`)).join("");
}

function docHelpIconSvg() {
  return `<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false"><path d="M2 4a1.8 1.8 0 0 1 1.8-1.8h3.1c.6 0 1.1.3 1.1.9 0-.6.5-.9 1.1-.9h3.1A1.8 1.8 0 0 1 14 4v8.6a.5.5 0 0 1-.5.5H9.3c-.6 0-1.1.3-1.3.9-.2-.6-.7-.9-1.3-.9H2.5a.5.5 0 0 1-.5-.5V4Z"/><path d="M8 3.1v10.2"/></svg>`;
}

function stepGuideHref(step) {
  if (!step) return "#/docs/criando-pipeline-e-step-shell";
  if (isGateApproval(step.approval)) return "#/docs/gate-aprovacao-manual";
  if (String(step.uses || "").trim()) return "#/docs/templates-de-step-uses";
  if (String(step.provider || "").trim()) return "#/docs/step-checkout-scm";
  if (listField(step.paths).length > 0) return "#/docs/artefatos-entre-steps";
  if ((step.if && step.if !== "success") || step.continue_on_error) {
    return "#/docs/dependencias-condicoes-if-e-continue";
  }
  return "#/docs/criando-pipeline-e-step-shell";
}

function lookupLoadedPluginForUses(rawUses) {
  const clean = String(rawUses || "").trim();
  if (!clean) return null;
  const list = (state.marketplaceHub && Array.isArray(state.marketplaceHub.pluginsItems))
    ? state.marketplaceHub.pluginsItems
    : [];
  const exact = list.find((item) => {
    const ref = (item && typeof item.ref === "string" && item.ref.trim())
      ? item.ref.trim()
      : (item && item.name ? `${item.name}@${item.latest_version || 1}` : "");
    return ref === clean;
  });
  if (exact) return exact;
  const baseName = clean.split("@")[0].trim();
  return list.find((item) => String((item && item.name) || "").trim() === baseName) || null;
}

function updateStepWithEntry(step, key, rawType, targetEl) {
  if (!step || !key || UNSAFE_OBJECT_KEYS.has(key)) return;
  if (!step.with || typeof step.with !== "object" || Array.isArray(step.with)) {
    step.with = {};
  }
  const prevVal = step.with[key];
  if (rawType === "boolean") {
    step.with[key] = typeof prevVal === "string"
      ? (targetEl.checked ? "true" : "false")
      : Boolean(targetEl.checked);
  } else if (rawType === "number" || rawType === "integer") {
    const trimmed = String(targetEl.value || "").trim();
    if (trimmed === "") {
      step.with[key] = "";
    } else if (typeof prevVal === "string") {
      step.with[key] = trimmed;
    } else {
      const parsed = Number(trimmed);
      step.with[key] = Number.isFinite(parsed) ? parsed : trimmed;
    }
  } else {
    step.with[key] = String(targetEl.value == null ? "" : targetEl.value);
  }
  draft.dirty = true;
  syncStudioJsonAndBoard();
}

function addCustomStepWithEntry() {
  const idx = clampStudioStepIndex();
  if (idx === null || !draft.steps[idx]) return;
  const step = draft.steps[idx];
  const inputEl = document.getElementById("step-with-new-key");
  const sourceVal = (inputEl && inputEl.id === "step-with-new-key") ? inputEl.value : state.stepWithNewKey;
  const rawKey = String(sourceVal || "")
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9_]/g, "_");
  if (!/^[a-z][a-z0-9_]{0,63}$/.test(rawKey) || UNSAFE_OBJECT_KEYS.has(rawKey)) {
    state.focusId = "step-with-new-key";
    announce(wwText(
      "Use chave minúscula snake_case iniciando por letra (ex.: target_env).",
      "Use a lowercase snake_case key starting with a letter (e.g. target_env)."
    ));
    return;
  }
  if (!step.with || typeof step.with !== "object" || Array.isArray(step.with)) {
    step.with = {};
  }
  if (!Object.prototype.hasOwnProperty.call(step.with, rawKey)) {
    step.with[rawKey] = "";
  }
  state.stepWithNewKey = "";
  draft.dirty = true;
  draft.text = JSON.stringify(readDoc(), null, 2);
  state.focusId = `step-with-${rawKey}`;
  render();
}

function stepUsesInspectorHtml(step, idx) {
  const usesRef = String(step.uses || "").trim();
  const plugin = lookupLoadedPluginForUses(usesRef);
  const schemaInputs = Array.isArray(plugin && plugin.inputs) ? plugin.inputs : [];
  const withObj = (step.with && typeof step.with === "object" && !Array.isArray(step.with))
    ? step.with
    : {};
  const schemaNames = new Set(schemaInputs.map((i) => String((i && i.name) || "").trim()).filter(Boolean));
  const extraKeys = Object.keys(withObj).filter((k) => !schemaNames.has(k) && !UNSAFE_OBJECT_KEYS.has(k));

  const schemaFieldsHtml = schemaInputs.map((inp) => {
    const name = String((inp && inp.name) || "").trim();
    if (!name) return "";
    const id = `step-with-${name}`;
    const hasCurrent = Object.prototype.hasOwnProperty.call(withObj, name);
    const current = hasCurrent ? withObj[name] : inp.default;
    const envVar = `WALLY_INPUT_${name.toUpperCase().replace(/[^A-Z0-9_]/g, "_")}`;
    const reqMark = inp.required ? `<span class="step-with-req" title="${wwText("Obrigatório", "Required")}">*</span>` : "";
    const descHtml = inp.description ? `<small class="step-with-desc">${esc(inp.description)}</small>` : "";
    const type = String(inp.type || "string").toLowerCase();

    if (type === "choice" || (Array.isArray(inp.choices) && inp.choices.length > 0)) {
      const baseChoices = Array.isArray(inp.choices) ? inp.choices.map((c) => String(c)) : [];
      const curStr = current == null ? "" : String(current);
      const allChoices = (curStr !== "" && !baseChoices.includes(curStr))
        ? [curStr, ...baseChoices]
        : baseChoices;
      const optionsHtml = allChoices.map((choice) => (
        `<option value="${esc(choice)}"${choice === curStr ? " selected" : ""}>${esc(choice)}</option>`
      )).join("");
      return `<div class="step-with-item">
        <div class="step-with-label-row">
          <label for="${esc(id)}"><code>${esc(name)}</code>${reqMark}</label>
          <span class="step-with-env" title="${esc(envVar)}">${esc(envVar)}</span>
        </div>
        <select id="${esc(id)}" data-step-with-key="${esc(name)}" data-step-with-type="choice">${optionsHtml}</select>
        ${descHtml}
      </div>`;
    }

    if (type === "boolean") {
      const checked = current === true || String(current).toLowerCase() === "true";
      return `<div class="step-with-item is-bool">
        <label class="check-inline" for="${esc(id)}">
          <input id="${esc(id)}" type="checkbox" data-step-with-key="${esc(name)}" data-step-with-type="boolean"${checked ? " checked" : ""} />
          <span><code>${esc(name)}</code>${reqMark}</span>
        </label>
        <span class="step-with-env" title="${esc(envVar)}">${esc(envVar)}</span>
        ${descHtml}
      </div>`;
    }

    if (type === "number" || type === "integer") {
      const valStr = current == null ? "" : String(current);
      return `<div class="step-with-item">
        <div class="step-with-label-row">
          <label for="${esc(id)}"><code>${esc(name)}</code>${reqMark}</label>
          <span class="step-with-env" title="${esc(envVar)}">${esc(envVar)}</span>
        </div>
        <input id="${esc(id)}" class="num" type="number" step="${type === "integer" ? "1" : "any"}" data-step-with-key="${esc(name)}" data-step-with-type="${esc(type)}" value="${esc(valStr)}" placeholder="${esc(inp.default != null ? String(inp.default) : "")}" />
        ${descHtml}
      </div>`;
    }

    const valStr = current == null ? "" : String(current);
    return `<div class="step-with-item">
      <div class="step-with-label-row">
        <label for="${esc(id)}"><code>${esc(name)}</code>${reqMark}</label>
        <span class="step-with-env" title="${esc(envVar)}">${esc(envVar)}</span>
      </div>
      <input id="${esc(id)}" type="text" data-step-with-key="${esc(name)}" data-step-with-type="string" value="${esc(valStr)}"${inp.pattern ? ` pattern="${esc(inp.pattern)}"` : ""} placeholder="${esc(inp.default != null ? String(inp.default) : "")}" autocomplete="off" spellcheck="false" />
      ${descHtml}
    </div>`;
  }).join("");

  const extraFieldsHtml = extraKeys.map((key) => {
    const id = `step-with-${key}`;
    const val = withObj[key];
    return `<div class="step-with-item">
      <div class="step-with-label-row">
        <label for="${esc(id)}"><code>${esc(key)}</code></label>
        <button type="button" class="quiet danger-quiet step-plugin-mini-btn" data-action="remove-step-with-key" data-with-key="${esc(key)}" aria-label="${wwText("Remover entrada", "Remove input")} ${esc(key)}">${wwText("Remover", "Remove")}</button>
      </div>
      <input id="${esc(id)}" type="text" data-step-with-key="${esc(key)}" data-step-with-type="custom" value="${esc(val == null ? "" : String(val))}" autocomplete="off" spellcheck="false" />
    </div>`;
  }).join("");

  const titleLabel = plugin && plugin.title
    ? `${plugin.title} (${usesRef})`
    : usesRef;

  return `<div class="step-plugin-box" role="group" aria-label="${wwText("Configuração de Step Plugin ou Template (uses e with)", "Step Plugin or Template configuration (uses and with)")}">
    <div class="step-plugin-head">
      <div class="step-plugin-ident">
        <span class="scope-badge is-pipe">Plugin · uses</span>
        <strong>${esc(titleLabel)}</strong>
        <span class="micro-tag micro-teal" title="${wwText("Entradas isoladas via variáveis de ambiente WALLY_INPUT_* (zero shell injection)", "Inputs isolated via WALLY_INPUT_* environment variables (zero shell injection)")}">WALLY_INPUT_*</span>
      </div>
      <div class="step-plugin-actions">
        <button type="button" class="secondary step-plugin-mini-btn" data-action="open-marketplace-hub" data-hub-tab="plugins" data-step-index="${idx}" data-focus-id="step-switch-plugin">${wwText("Catálogo de Plugins…", "Plugin Catalog…")}</button>
        <button type="button" class="quiet danger-quiet step-plugin-mini-btn" data-action="clear-step-uses" data-focus-id="clear-step-uses">${wwText("Voltar para Shell", "Switch to Shell")}</button>
      </div>
    </div>
    ${plugin && plugin.description ? `<p class="step-plugin-desc">${esc(plugin.description)}</p>` : ""}
    <label for="step-uses">${wwText("Referência imutável (uses: nome@versao)", "Immutable reference (uses: name@version)")}
      <input id="step-uses" type="text" data-step-field="uses" value="${esc(step.uses)}" placeholder="ex.: secops-cve-scan@1" autocomplete="off" spellcheck="false" />
    </label>
    ${(schemaFieldsHtml || extraFieldsHtml)
      ? `<div class="step-with-grid">${schemaFieldsHtml}${extraFieldsHtml}</div>`
      : `<p class="hint step-with-empty">${wwText("Nenhuma entrada definida em with para este step.", "No inputs defined in with for this step.")}</p>`}
    <div class="step-with-add-row">
      <label class="sr-only" for="step-with-new-key">${wwText("Nova chave em with (snake_case)", "New key in with (snake_case)")}</label>
      <input id="step-with-new-key" type="text" maxlength="64" pattern="^[a-z][a-z0-9_]{0,63}$" value="${esc(state.stepWithNewKey || "")}" placeholder="${wwText("Nova chave with (ex.: script, target_env)…", "New with key (e.g. script, target_env)…")}" autocomplete="off" spellcheck="false" />
      <button type="button" class="secondary step-plugin-mini-btn" data-action="add-step-with-key" data-focus-id="add-step-with-key">${wwText("+ Entrada with", "+ with input")}</button>
    </div>
  </div>`;
}

function connectorDocSlug(provider) {
  const map = {
    gitlab: "conector-gitlab",
    github: "conector-github",
    azuredevops: "conector-azure-devops",
    bitbucket: "conector-bitbucket"
  };
  return map[provider] || "visao-geral-cofre-aes-256-gcm";
}

function stepRunsOnMatchStatusHtml(step) {
  const reqTags = listField(step && step.runs_on);
  const matching = matchingOnlineRunnersForTags(reqTags);
  if (!reqTags.length) {
    return `<span class="runson-match-pill is-ok">${wwText("Qualquer runner online", "Any online runner")} (${matching.length} ${matching.length === 1 ? wwText("disponível", "available") : wwText("disponíveis", "available")})</span>`;
  }
  if (matching.length > 0) {
    const names = matching.slice(0, 2).map((r) => r.name || r.id).join(", ");
    return `<span class="runson-match-pill is-ok">${matching.length} ${matching.length === 1 ? wwText("runner compatível online", "compatible runner online") : wwText("runners compatíveis online", "compatible runners online")} (${esc(names)})</span>`;
  }
  return `<span class="runson-match-pill is-warn">0 ${wwText("runners online atendem", "online runners match")} [${esc(reqTags.join(", "))}] — ${wwText("aguardará na fila", "will wait in the queue")}</span>`;
}

function stepRunsOnSuggestionsHtml(step) {
  const activeTags = new Set(listField(step && step.runs_on));
  const pool = knownRunnerTags();
  if (!pool.length) return "";
  return `<div id="step-runs-on-chips" class="runson-chips-row" role="group" aria-label="${wwText("Sugestões de tags runs_on da frota", "Fleet runs_on tag suggestions")}">${
    pool.map((tag) => {
      const pressed = activeTags.has(tag);
      return `<button type="button" class="runson-suggest-chip${pressed ? " is-active" : ""}" data-action="toggle-step-runs-on-tag" data-tag="${esc(tag)}" aria-pressed="${pressed ? "true" : "false"}">${esc(tag)}</button>`;
    }).join("")
  }</div>`;
}

function stepInspectorHtml() {
  const idx = clampStudioStepIndex();
  if (idx === null || !draft.steps[idx]) return "";
  const step = draft.steps[idx];
  if (!state.inspectorOpen) {
    return `<section id="step-inspector" class="inspector-collapsed-bar" role="region" aria-label="${wwText("Inspector do step oculto", "Step inspector hidden")}">
      <span class="inspector-collapsed-info">${wwText("Inspector oculto", "Inspector hidden")} · Step #${idx + 1} <code>${esc(step.key || wwText("sem-chave", "no-key"))}</code></span>
      <div class="inspector-head-actions">
        <a id="step-guide-link" class="quiet doc-help-link" href="${stepGuideHref(step)}" data-focus-id="step-doc-guide">${docHelpIconSvg()}<span>${wwText("Ver guia deste step", "View guide for this step")}</span></a>
        <button type="button" class="secondary" data-action="toggle-inspector" data-source="slot" data-focus-id="toggle-inspector-slot" aria-expanded="false" aria-controls="step-inspector">${wwText("Mostrar inspector", "Show inspector")}</button>
      </div>
    </section>`;
  }
  const hasProvider = Boolean(step.provider);
  const stepAdvOpen = Boolean(state.studioStepAdvancedOpen);
  return `<section id="step-inspector" class="step-inspector" aria-label="${wwText("Inspector do step selecionado", "Selected step inspector")}">
    <div class="inspector-head">
      <h3>${wwText("Inspector do Step", "Step inspector")} #${idx + 1} <code>${esc(step.key || wwText("sem-chave", "no-key"))}</code></h3>
      <div class="inspector-head-actions">
        <a id="step-guide-link" class="quiet doc-help-link" href="${stepGuideHref(step)}" data-focus-id="step-doc-guide">${docHelpIconSvg()}<span>${wwText("Ver guia deste step", "View guide for this step")}</span></a>
        <button type="button" class="quiet" data-action="toggle-inspector" data-source="slot" data-focus-id="close-inspector" aria-expanded="true" aria-controls="step-inspector">${wwText("Ocultar inspector", "Hide inspector")}</button>
      </div>
    </div>
    <div class="inspector-body">
      <div class="inspector-grid-2">
        <label for="step-name">${wwText("Nome de exibição", "Display name")}
          <input id="step-name" type="text" data-step-field="name" maxlength="80" placeholder="${wwText("ex.: Compilar API", "e.g. Build API")}" value="${esc(step.name)}" autocomplete="off" />
        </label>
        <label for="step-key">${wwText("Chave técnica (key)", "Technical key")}
          <input id="step-key" type="text" data-step-field="key" maxlength="64" pattern="^[a-z0-9][a-z0-9_-]{0,63}$" placeholder="${wwText("ex.: build-api", "e.g. build-api")}" value="${esc(step.key)}" autocomplete="off" />
        </label>
      </div>
      <div class="inspector-flags">
        <label class="check-inline" for="step-approval">
          <input id="step-approval" type="checkbox" data-step-field="approval"${isGateApproval(step.approval) ? " checked" : ""} />
          ${wwText("Gate de aprovação manual (sem comandos)", "Manual approval gate (no commands)")}
        </label>
      </div>
      ${isGateApproval(step.approval)
        ? stepApprovalPolicyHtml(step)
        : String(step.uses || "").trim()
          ? stepUsesInspectorHtml(step, idx)
          : `<div class="step-commands-field">
              <div class="notif-field-head">
                <label for="step-commands">${wwText("Comandos shell (1 comando por linha)", "Shell commands (1 command per line)")}</label>
                <button type="button" class="quiet step-plugin-mini-btn" data-action="open-marketplace-hub" data-hub-tab="plugins" data-step-index="${idx}" data-focus-id="step-open-plugins-hub">${wwText("Usar Plugin (uses)…", "Use Plugin (uses)…")}</button>
              </div>
              <textarea id="step-commands" data-step-field="commands" placeholder="${wwText("echo iniciando build", "echo starting build")}&#10;mix test">${esc(step.commands)}</textarea>
            </div>`}
      ${renderInspectorNeedsSectionHtml(idx)}
      <div class="studio-disclosure is-step-advanced">
        <button type="button" class="studio-disclosure-btn" data-action="toggle-step-advanced" data-focus-id="toggle-step-advanced" aria-expanded="${stepAdvOpen ? "true" : "false"}" aria-controls="step-advanced-panel">
          <span class="studio-disclosure-title">
            ${studioChevronSvg("studio-disclosure-chevron")}
            <span>${wwText("Opções avançadas do step", "Advanced step options")}</span>
            <span class="studio-disclosure-sub">${wwText("OCI, SCM, Artefatos, Timeout, Roteamento", "OCI, SCM, Artifacts, Timeout, Routing")}</span>
          </span>
          <span id="step-advanced-pills" class="studio-disclosure-pills">${stepAdvancedPillsHtml(step)}</span>
        </button>
        <div id="step-advanced-panel" class="studio-disclosure-body"${stepAdvOpen ? "" : " hidden"}>
          <div class="inspector-grid">
            <label for="step-image">${wwText("Imagem OCI (Podman / Docker — vazio roda em sh local)", "OCI image (Podman / Docker — empty runs in local sh)")}
              <input id="step-image" type="text" data-step-field="image" placeholder="${wwText("ex.: docker.io/library/alpine:3.20 (vazio = sh local)", "e.g. docker.io/library/alpine:3.20 (empty = local sh)")}" value="${esc(step.image || "")}" ${isGateApproval(step.approval) ? "disabled" : ""} autocomplete="off" spellcheck="false" />
            </label>
            <label for="step-timeout">${wwText("Timeout (10–86400 s)", "Timeout (10–86400 s)")}
              <input id="step-timeout" type="number" data-step-field="timeout_seconds" min="10" max="86400" step="1" inputmode="numeric" value="${esc(step.timeout_seconds || 60)}" />
            </label>
            <label for="step-if">${wwText("Condição de execução (if)", "Run condition (if)")}
              <select id="step-if" data-step-field="if">
                <option value="success"${step.if === "success" ? " selected" : ""}>${wwText("Somente se anteriores concluírem (success)", "Only if upstream steps succeed (success)")}</option>
                <option value="failure"${step.if === "failure" ? " selected" : ""}>${wwText("Somente se algum anterior falhar (failure)", "Only if an upstream step fails (failure)")}</option>
                <option value="always"${step.if === "always" ? " selected" : ""}>${wwText("Sempre após anteriores terminarem (always)", "Always after upstream steps finish (always)")}</option>
              </select>
            </label>
          </div>
          <div class="inspector-flags">
            <label class="check-inline" for="step-continue">
              <input id="step-continue" type="checkbox" data-step-field="continue_on_error"${step.continue_on_error ? " checked" : ""} />
              ${wwText("Prosseguir grafo mesmo se falhar (continue_on_error)", "Continue the graph even if this step fails (continue_on_error)")}
            </label>
          </div>
          <div class="inspector-grid">
            <label for="step-provider">${wwText("Conector SCM (source opcional)", "SCM connector (optional source)")}
              ${stepProviderSelectHtml(step)}
            </label>
            <label for="step-repo">${wwText("Repositório SCM", "SCM repository")}
              ${stepRepoFieldHtml(step, hasProvider)}
            </label>
            <label for="step-revision">${wwText("Branch / Tag / Commit", "Branch / tag / commit")}
              <input id="step-revision" type="text" data-step-field="revision" placeholder="${wwText("ex.: main", "e.g. main")}" value="${esc(step.revision)}" ${hasProvider ? "" : "disabled"} autocomplete="off" />
            </label>
          </div>
          <label for="step-paths">${wwText("Artefatos / caminhos relativos (opcional, 1 por linha ou vírgula)", "Artifacts / relative paths (optional, 1 per line or comma)")}
            <input id="step-paths" type="text" data-step-field="paths" placeholder="${wwText("ex.: dist/release.tar.gz, reports/junit.xml", "e.g. dist/release.tar.gz, reports/junit.xml")}" value="${esc(listField(step.paths).join(", "))}" autocomplete="off" />
          </label>
          <div class="inspector-runson-box">
            <div class="notif-field-head">
              <label for="step-runs-on">${wwText("Roteamento de Runner", "Runner routing")} (<code>runs_on</code> — ${wwText("tags exigidas, vazio = qualquer runner", "required tags, empty = any runner")})</label>
              <span id="step-runs-on-match">${stepRunsOnMatchStatusHtml(step)}</span>
            </div>
            <input id="step-runs-on" type="text" data-step-field="runs_on" placeholder="${wwText("ex.: linux, oci, arm64 (vazio = qualquer runner online)", "e.g. linux, oci, arm64 (empty = any online runner)")}" value="${esc(listField(step.runs_on).join(", "))}" autocomplete="off" spellcheck="false" />
            ${stepRunsOnSuggestionsHtml(step)}
          </div>
        </div>
      </div>
    </div>
  </section>`;
}

function stepApprovalPolicyHtml(step) {
  const pol = readApprovalPolicyFields(step.approval);
  const singleUserMode = isSingleUserLocalAuthMode();
  const sodWarning = singleUserMode
    ? `<div class="sod-local-warning${pol.forbid_trigger_author ? " is-armed" : ""}" role="status">
        <strong>${wwText("Atenção · Modo single-user / token local:", "Warning · Single-user / local token mode:")}</strong>
        <span>${pol.forbid_trigger_author
          ? wwText("Com forbid_trigger_author ativado, o mesmo token/sessão que disparar a execução será bloqueado pelo SoD ao tentar aprovar seu próprio disparo de teste. Ative IAM multiusuário (Salus/OIDC) ou desmarque para testes single-user.", "With forbid_trigger_author enabled, the same token/session that triggers a run will be blocked by SoD from approving its own test run. Enable multi-user IAM (Salus/OIDC) or uncheck for single-user testing.")
          : wwText("Sessão atual opera com token único/local. Se ativar forbid_trigger_author sem IAM multiusuário, você não conseguirá aprovar um run disparado por esta mesma sessão.", "Current session runs in single-user/local mode. Enabling forbid_trigger_author without multi-user IAM will prevent approving a run triggered by this same session.")}</span>
      </div>`
    : "";

  return `<div class="gate-policy-box" role="group" aria-label="${wwText("Política de Segregação de Funções (SoD) e expiração do gate", "Segregation of Duties (SoD) and gate expiration policy")}">
    <p class="hint hint-pad">${wwText("Gates de aprovação pausam o disparo em", "Approval gates pause the run at")} <code>waiting_approval</code> ${wwText("até deliberação explícita na console ou API. Desmarcar e remarcar preserva sua política SoD.", "until an explicit decision in the console or API. Unchecking and rechecking preserves your SoD policy.")}</p>
    <label class="check-inline" for="step-approval-sod">
      <input id="step-approval-sod" type="checkbox" data-step-approval-field="forbid_trigger_author"${pol.forbid_trigger_author ? " checked" : ""} />
      ${wwText("Segregação de Funções (SoD): proibir que o autor do disparo aprove este gate", "Segregation of Duties (SoD): block the trigger author from approving this gate")} (<code>forbid_trigger_author</code>)
    </label>
    ${sodWarning}
    <div class="inspector-grid-2 gate-policy-grid">
      <label for="step-approval-timeout">${wwText("Prazo do gate em minutos (timeout_minutes · 1–10080)", "Gate deadline in minutes (timeout_minutes · 1–10080)")}
        <input id="step-approval-timeout" class="num" type="number" min="1" max="10080" step="1" inputmode="numeric" data-step-approval-field="timeout_minutes" placeholder="${wwText("Sem expiração automática", "No auto-expiration")}" value="${esc(pol.timeout_minutes)}" />
      </label>
      <label for="step-approval-roles">${wwText("Papéis autorizados (roles opcionais, por vírgula)", "Allowed roles (optional, comma-separated)")}
        <input id="step-approval-roles" type="text" data-step-approval-field="roles" placeholder="${wwText("ex.: release-approver, sre-lead", "e.g. release-approver, sre-lead")}" value="${esc(pol.roles.join(", "))}" autocomplete="off" spellcheck="false" />
      </label>
    </div>
  </div>`;
}

function syncStudioJsonAndBoard() {
  const doc = readDoc();
  draft.text = serializeStudioEditorJson(doc);
  const area = document.getElementById("pipeline-json");
  if (area) {
    area.value = draft.text;
    area.setAttribute("aria-invalid", "false");
  }
  const err = document.getElementById("json-error");
  if (err) err.textContent = "";
  const board = document.getElementById("board");
  if (board) board.innerHTML = boardNodes();
  const stages = document.getElementById("stage-overview");
  if (stages) stages.innerHTML = stageOverviewHtml(doc);
  const edges = document.getElementById("board-edges");
  if (edges) edges.innerHTML = boardEdgesHtml(doc);
  const idx = clampStudioStepIndex();
  const code = document.querySelector(".inspector-head h3 code");
  if (code && idx !== null && draft.steps[idx]) {
    code.textContent = draft.steps[idx].key || wwText("sem-chave", "no-key");
  }
  const collapsedCode = document.querySelector(".inspector-collapsed-bar code");
  if (collapsedCode && idx !== null && draft.steps[idx]) {
    collapsedCode.textContent = draft.steps[idx].key || wwText("sem-chave", "no-key");
  }
  const guideLink = document.getElementById("step-guide-link");
  if (guideLink && idx !== null && draft.steps[idx]) {
    guideLink.setAttribute("href", stepGuideHref(draft.steps[idx]));
  }
  if (idx !== null && draft.steps[idx]) {
    const activeNeedsEl = document.getElementById("inspector-needs-active");
    if (activeNeedsEl) activeNeedsEl.innerHTML = renderInspectorNeedsActiveHtml(idx);
    const candNeedsEl = document.getElementById("inspector-needs-candidates");
    if (candNeedsEl) candNeedsEl.innerHTML = renderInspectorNeedsCandidatesHtml(idx);
    const runsOnMatchEl = document.getElementById("step-runs-on-match");
    if (runsOnMatchEl) runsOnMatchEl.innerHTML = stepRunsOnMatchStatusHtml(draft.steps[idx]);
    const stepAdvPillsEl = document.getElementById("step-advanced-pills");
    if (stepAdvPillsEl) stepAdvPillsEl.innerHTML = stepAdvancedPillsHtml(draft.steps[idx]);
    const chipsWrap = document.getElementById("step-runs-on-chips");
    if (chipsWrap) {
      const activeSet = new Set(listField(draft.steps[idx].runs_on));
      chipsWrap.querySelectorAll("[data-action='toggle-step-runs-on-tag']").forEach((btn) => {
        const on = activeSet.has(btn.dataset.tag || "");
        btn.classList.toggle("is-active", on);
        btn.setAttribute("aria-pressed", on ? "true" : "false");
      });
    }
  }
  const triggersPillsEl = document.getElementById("studio-triggers-pills");
  if (triggersPillsEl) triggersPillsEl.innerHTML = studioTriggersPillsHtml();
  const jsonStatusEl = document.getElementById("json-valid-pill");
  if (jsonStatusEl) {
    const { cols, hasCycle } = analyzeDag(doc.steps);
    jsonStatusEl.textContent = hasCycle
      ? wwText("Ciclo detectado nas dependências", "Cycle detected in dependencies")
      : `${wwText("JSON válido ·", "Valid JSON ·")} ${doc.steps.length} steps · ${cols.length} ${wwText("estágios", "stages")}`;
    jsonStatusEl.classList.toggle("is-bad", hasCycle);
  }
  const headToggle = document.querySelector('[data-focus-id="toggle-inspector-head"]');
  if (headToggle) {
    headToggle.disabled = !doc.steps.length;
    headToggle.setAttribute("aria-expanded", state.inspectorOpen && doc.steps.length ? "true" : "false");
  }
}

function webhookAutoPath(provider) {
  return `/api/v1/webhooks/${provider}`;
}

function webhookPath(provider, id) {
  return `/api/v1/webhooks/${provider}?pipeline_id=${id || "<id>"}`;
}

function webhookDisplayUrl(path) {
  return location.origin && location.origin !== "null" ? `${location.origin}${path}` : path;
}

function studioCatalogButtonLabel() {
  const providers = configuredCatalogProviders();
  if (providers.length >= 2) {
    return wwText("Catálogo GitLab / GitHub", "GitLab / GitHub catalog");
  }
  if (providers[0] === "github") {
    return wwText("Ler repositórios GitHub", "Read GitHub repositories");
  }
  return wwText("Ler repositórios GitLab", "Read GitLab repositories");
}

function studioTriggersDisclosureHtml(editing, provider, autoCopied, pipeCopied) {
  const triggersOpen = Boolean(state.studioTriggersOpen);
  const webhookSectionHtml = (editing && draft.id)
    ? `<div class="webhook-bar webhook-dual-bar is-in-disclosure">
        <div class="webhook-dual-main">
          <div class="webhook-controls">
            <label class="sr-only" for="webhook-provider">${wwText("Provedor do webhook", "Webhook provider")}</label>
            ${webhookProviderSelectHtml()}
            <span class="scope-badge is-pipe">${wwText("Auto-roteado", "Auto-routed")}</span>
            <code class="webhook-code" id="webhook-auto-url">${provider ? `POST ${esc(webhookDisplayUrl(webhookAutoPath(provider)))}` : wwText("Configure um conector em Integrações", "Configure a connector in Integrations")}</code>
            <button type="button" class="quiet" data-action="copy-auto-webhook" data-focus-id="copy-auto-webhook" ${provider ? "" : "disabled"}>${autoCopied ? wwText("Copiado", "Copied") : wwText("Copiar URL auto", "Copy auto URL")}</button>
          </div>
          <div class="webhook-controls">
            <span class="scope-badge">${wwText("Direto desta pipeline", "Direct for this pipeline")}</span>
            <code class="webhook-code" id="webhook-url">${provider ? `POST ${esc(webhookDisplayUrl(webhookPath(provider, draft.id)))}` : "—"}</code>
            <button type="button" class="quiet" data-action="copy-webhook" data-focus-id="copy-webhook" ${provider ? "" : "disabled"}>${pipeCopied ? wwText("Copiado", "Copied") : wwText("Copiar endpoint", "Copy endpoint")}</button>
          </div>
        </div>
        <p class="studio-webhook-compact-note">${wwText(
          "Assinatura HMAC ou <code>x-wally-token</code> obrigatória. Pipelines vinculadas a GitHub/GitLab também sincronizam pushes automaticamente (<code>25s</code>) em LAN/NAT.",
          "HMAC signature or <code>x-wally-token</code> required. Pipelines bound to GitHub/GitLab also sync pushes automatically (<code>25s</code>) behind LAN/NAT."
        )}</p>
      </div>`
    : `<p class="studio-webhook-compact-note">${wwText(
        "Pipelines vinculadas a GitHub/GitLab sincronizam pushes automaticamente (<code>25s</code>). Endpoints globais de webhook ficam em",
        "Pipelines bound to GitHub/GitLab sync pushes automatically (<code>25s</code>). Global webhook endpoints live in"
      )} <a href="${navHref("integracoes")}">${wwText("Integrações", "Integrations")}</a>.</p>`;

  return `<div class="studio-disclosure is-triggers-disclosure">
    <button type="button" class="studio-disclosure-btn" data-action="toggle-studio-triggers" data-focus-id="toggle-studio-triggers" aria-expanded="${triggersOpen ? "true" : "false"}" aria-controls="studio-triggers-panel">
      <span class="studio-disclosure-title">
        ${studioChevronSvg("studio-disclosure-chevron")}
        <span>${wwText("Gatilhos, Agenda & Webhooks", "Triggers, Schedule & Webhooks")}</span>
      </span>
      <span id="studio-triggers-pills" class="studio-disclosure-pills">${studioTriggersPillsHtml()}</span>
    </button>
    <div id="studio-triggers-panel" class="studio-disclosure-body"${triggersOpen ? "" : " hidden"}>
      <div class="studio-triggers-grid">
        <label for="pipeline-branches">${wwText("Filtro de branches (webhook / auto-sync)", "Branch filter (webhook / auto-sync)")}
          <input id="pipeline-branches" type="text" placeholder="${wwText("ex.: main, release", "e.g. main, release")}" value="${esc(draft.branches)}" autocomplete="off" />
        </label>
        <label for="every-seconds">${wwText("Agenda periódica em segundos", "Periodic schedule in seconds")}
          <input id="every-seconds" type="number" min="1" step="1" inputmode="numeric" placeholder="${wwText("Sem agenda", "No schedule")}" value="${esc(draft.every_seconds || "")}" />
        </label>
      </div>
      ${webhookSectionHtml}
    </div>
  </div>`;
}

function studioView() {
  syncDraft();
  const editing = route() === "edit";
  const title = editing ? wwText("Editar pipeline", "Edit pipeline") : wwText("Nova pipeline", "New pipeline");
  const lede = editing
    ? wwText("Salvar substitui o documento. Execuções anteriores são preservadas. A agenda configura um trigger periódico.", "Saving replaces the document. Previous runs are kept. The schedule sets a periodic trigger.")
    : wwText("Monte o grafo visualmente ou pelo JSON sincronizado em tempo real.", "Build the graph visually or with the JSON that stays in sync.");
  if (draft.missing) {
    return shell(title, lede, `<p class="banner" role="alert">${wwText("Pipeline não encontrada.", "Pipeline not found.")}</p>`);
  }
  if (editing && !draft.id) {
    return shell(title, lede, `<p class="empty">${wwText("Carregando pipeline...", "Loading pipeline...")}</p>`);
  }
  const doc = readDoc();
  if (!draft.text) draft.text = serializeStudioEditorJson(doc);
  if (draft.steps.some((s) => s && String(s.uses || "").trim()) && typeof ensurePluginsCatalogLoaded === "function") {
    ensurePluginsCatalogLoaded(true, false);
  }

  syncWebhookProviderDefault();
  const configuredWebhook = configuredScmProviders();
  const provider = configuredWebhook.includes(state.webhookProvider)
    ? state.webhookProvider
    : (configuredWebhook[0] || "");

  const inspected = state.inspectKey ? state.jobs.filter((job) => job.step_key === state.inspectKey).at(-1) : null;
  if (inspected) ensureJobLogLoaded(inspected, false);
  const logPreview = state.inspectKey
    ? `<div id="studio-log-preview" class="studio-log-preview">
        <div class="studio-log-head">
          <span>${wwText("Último log gravado para", "Latest recorded log for")} <code>${esc(state.inspectKey)}</code></span>
          <button type="button" class="quiet" data-action="close-inspect-log" data-focus-id="close-inspect-log">${wwText("Fechar log", "Close log")}</button>
        </div>
        <pre class="log">${inspected && effectiveJobLogText(inspected) ? formatLogBodyHtml(inspected, false, true) : `<span class="log-empty-line">${wwText("Sem execução deste step ainda.", "This step has not run yet.")}</span>`}</pre>
      </div>`
    : "";

  const mode = state.studioMode || "split";
  const showBoard = mode !== "json";
  const showJson = mode !== "visual";
  const { cols: dagCols, hasCycle: dagCycle } = analyzeDag(doc.steps);
  const jsonStatusText = dagCycle
    ? wwText("Ciclo detectado nas dependências", "Cycle detected in dependencies")
    : `${wwText("JSON válido ·", "Valid JSON ·")} ${doc.steps.length} steps · ${dagCols.length} ${wwText("estágios", "stages")}`;

  const isGitOpsReadonly = Boolean(editing && draft.bindOrigin === "git");
  const autoCopied = state.copiedStudioWebhookKind === "auto";
  const pipeCopied = state.copiedStudioWebhookKind === "pipeline";
  const pluginTabs = (editing && draft.id && typeof pluginPipelineTabsHtml === "function")
    ? pluginPipelineTabsHtml(draft.id)
    : { barHtml: "", activeTabHtml: "" };
  if (pluginTabs.activeTabHtml) {
    return shell(title, lede, `${pluginTabs.barHtml}${pluginTabs.activeTabHtml}`);
  }

  return shell(title, lede, `${pluginTabs.barHtml}<form id="pipeline-form" class="studio is-mode-${esc(mode)}${showJson ? "" : " is-json-collapsed"}" novalidate>
    <input type="file" id="wally-import-file" accept=".json,.jsonc,application/json" class="sr-only" />
    ${state.formError ? `<p class="banner" role="alert">${esc(state.formError)}</p>` : ""}
    ${state.blueprintHydratingSlug ? `<p class="studio-hydrating-note" role="status">${wwText("Carregando blueprint do Marketplace:", "Loading Marketplace blueprint:")} <code>${esc(state.blueprintHydratingSlug)}</code>…</p>` : ""}
    <section class="card studio-board" aria-labelledby="quadro-titulo"${showBoard ? "" : " hidden"}>
      <h2 id="quadro-titulo">
        <span>${wwText("Quadro &amp; Metadados", "Board &amp; metadata")}</span>
        <div class="studio-head-tools">
          ${studioModeSwitchHtml()}
          ${studioFileMenuHtml("board")}
          <button class="secondary studio-hub-btn" type="button" data-action="open-marketplace-hub" data-focus-id="studio-open-marketplace-hub">${studioTemplatesIconSvg(13)}<span>${esc(wwText("Modelos & Actions", "Templates & Actions"))}</span></button>
          <button class="secondary" type="button" data-action="add-step" data-focus-id="add-step">${icon("add")}${wwText("Adicionar step", "Add step")}</button>
          <a class="quiet doc-help-link" href="#/docs/criando-pipeline-e-step-shell" data-focus-id="studio-doc-guide" title="${wwText("Guia de Steps & DAG", "Steps & DAG guide")}">${docHelpIconSvg()}<span>${wwText("Guia", "Guide")}</span></a>
        </div>
      </h2>
      ${studioBindBannerHtml()}
      ${studioTriggersDisclosureHtml(editing, provider, autoCopied, pipeCopied)}
      <div class="studio-dag-bar">
        <span class="studio-dag-title">${wwText("Estágios &amp; Grafo DAG", "Stages &amp; DAG Graph")}</span>
        <span class="studio-dag-hint">${wwText("Alt + ←/→ reordena · Clique no step para editar", "Alt + ←/→ reorders · Click step to edit")}</span>
      </div>
      <div id="stage-overview" class="stage-overview" aria-label="${wwText("Estágios do DAG", "DAG stages")}">${stageOverviewHtml(doc)}</div>
      <div id="board" class="board" role="group" aria-label="${wwText("Steps da pipeline", "Pipeline steps")}">${boardNodes()}</div>
      <div id="board-edges" class="edges">${boardEdgesHtml(doc)}</div>
      <div id="step-inspector-slot">${stepInspectorHtml()}</div>
      ${logPreview}
    </section>
    <section id="studio-json-panel" class="card studio-json" aria-labelledby="json-titulo"${showJson ? "" : " hidden"}>
      <h2 id="json-titulo">
        <span>${wwText("Documento JSON / JSONC", "JSON / JSONC document")} <em>.wally.json</em></span>
        <div class="studio-json-tools">
          ${mode === "json"
            ? `${studioModeSwitchHtml()}<span id="json-valid-pill" class="json-valid-pill${dagCycle ? " is-bad" : ""}">${esc(jsonStatusText)}</span><button class="quiet" type="button" data-action="format-clean-wally-json" data-focus-id="format-clean-wally-json-pane">${wwText("Simplificar JSON (padrão jobs)", "Simplify JSON (jobs standard)")}</button>${studioFileMenuHtml("json")}`
            : `<span id="json-valid-pill" class="json-valid-pill${dagCycle ? " is-bad" : ""}">${esc(jsonStatusText)}</span><button class="quiet" type="button" data-action="format-clean-wally-json" data-focus-id="format-clean-wally-json-pane">${wwText("Simplificar JSON (padrão jobs)", "Simplify JSON (jobs standard)")}</button><button class="quiet" type="button" data-action="copy-wally-json" data-focus-id="copy-wally-json-pane">${state.copiedWallyJson ? wwText("Copiado", "Copied") : wwText("Copiar", "Copy")}</button>`}
        </div>
      </h2>
      <textarea id="pipeline-json" spellcheck="false" aria-label="${wwText("Documento JSON ou JSONC da pipeline (aceita comentários //, /* */ e $schema)", "Pipeline JSON or JSONC document (supports //, /* */ comments and $schema)")}" aria-describedby="json-error">${esc(draft.text)}</textarea>
      <p id="json-error" class="json-error" aria-live="polite"></p>
    </section>
    <div class="actions">
      <a class="quiet" href="${navHref("pipelines")}">${wwText("Cancelar", "Cancel")}</a>
      ${editing && draft.id
        ? `<button class="quiet danger-quiet" type="button" data-action="delete-pipeline" data-id="${esc(draft.id)}" data-name="${esc(draft.name || draft.id)}" data-focus-id="delete-pipeline-editor">${wwText("Excluir", "Delete")}</button><button class="secondary" type="button" data-action="open-trigger-modal" data-open-trigger="${esc(draft.id)}" data-focus-id="studio-param-trigger">${wwText("Disparar", "Trigger")}</button>`
        : ""}
      ${isGitOpsReadonly
        ? `<button class="secondary" type="button" data-action="switch-pipeline-origin" data-target-origin="studio" data-focus-id="footer-unlock-studio" ${draft.bindBusy ? "disabled" : ""}>${draft.bindBusy ? wwText("Convertendo...", "Switching...") : wwText("Converter para Studio (destravar edição)", "Switch to Studio (unlock editing)")}</button>`
        : ""}
      <button class="primary" type="submit" data-focus-id="save-pipeline" ${isGitOpsReadonly ? "disabled" : ""} title="${isGitOpsReadonly ? wwText("Pipeline em modo GitOps (origin=git). Converta para origin=studio com 1 clique para salvar pelo Studio.", "Pipeline is in GitOps mode (origin=git). Switch to origin=studio in 1 click to save from Studio.") : ""}">${isGitOpsReadonly ? wwText("Somente leitura (GitOps)", "Read-only (GitOps)") : (editing ? wwText("Salvar pipeline", "Save pipeline") : wwText("Criar pipeline", "Create pipeline"))}</button>
    </div>
  </form>`);
}

function runMatchesSearch(run, query) {
  if (!query) return true;
  const hay = [
    run.pipeline_name,
    run.pipeline_id,
    run.id,
    run.trigger_id,
    run.kind,
    statusLabel[run.status]
  ].filter(Boolean).join(" ").toLowerCase();
  return hay.includes(query);
}

function runChipsHtml() {
  const filters = [
    ["all", wwText("Todos", "All")],
    ["running", wwText("Executando", "Running")],
    ["queued", wwText("Na fila", "Queued")],
    ["waiting_approval", wwText("Aguardando aprovação", "Waiting for approval")],
    ["failed", wwText("Falhou", "Failed")],
    ["succeeded", wwText("Concluído", "Succeeded")],
    ["cancelled", wwText("Cancelado", "Cancelled")]
  ];
  const all = viewRuns();
  return filters.map(([status, label]) => {
    const pressed = state.runFilter === status;
    const count = status === "all" ? all.length : all.filter((run) => run.status === status).length;
    return `<button type="button" class="chip" data-action="filter-runs" data-status="${status}" data-focus-id="filter-${status}" aria-pressed="${pressed ? "true" : "false"}">${label}<span class="chip-count">${count}</span></button>`;
  }).join("");
}

function runsTableCardHtml() {
  const all = viewRuns();
  const query = String(state.runSearch || "").trim().toLowerCase();
  const runs = all.filter((run) => (
    (state.runFilter === "all" || run.status === state.runFilter) && runMatchesSearch(run, query)
  ));

  const rows = runs.map((run) => {
    const open = state.selected && state.selected.triggerId === run.id;
    const name = run.pipeline_name || run.pipeline_id || run.id;
    const meta = [run.id, run.kind || "manual"].filter(Boolean).join(" · ");
    return `<tr${open ? ' class="is-open"' : ""}>
      <td data-label="${wwText("Estado", "Status")}">${pill(run.status)}</td>
      <td class="name" data-label="Pipeline">
        <button type="button" class="text-button" data-action="open-run" data-trigger="${esc(run.id)}" data-pipeline="${esc(run.pipeline_id || "")}" data-focus-id="open-${esc(run.id)}"${open ? ' aria-current="true"' : ""}><span class="sr-only">${wwText("Abrir disparo de", "Open run for")} </span>${esc(name)}</button>
        <div class="meta-inline"><code>${esc(meta)}</code></div>
      </td>
      <td class="num" data-label="${wwText("Duração", "Duration")}">${esc(formatDuration(runDurationMs(run)))}</td>
      <td class="when" data-label="${wwText("Quando", "When")}">${run.inserted_at ? timeTag(run.inserted_at) : "—"}</td>
      <td class="actions" data-label="${wwText("Ações", "Actions")}">
        <div class="row-actions">
          <button type="button" class="quiet" data-action="open-run" data-trigger="${esc(run.id)}" data-pipeline="${esc(run.pipeline_id || "")}" data-focus-id="inspect-run-${esc(run.id)}">${open ? wwText("Aberto", "Open") : wwText("Grafo", "Graph")}</button>
          ${cancelRunButtonHtml(run, `cancel-run-${run.id}`, name)}
          <button type="button" class="quiet" data-action="open-trigger-modal" data-open-trigger="${esc(run.pipeline_id || "")}" data-focus-id="rerun-${esc(run.id)}" aria-label="${wwText("Disparar", "Trigger")} ${esc(name)} ${wwText("escolhendo branch", "choosing a branch")}" ${run.pipeline_id ? "" : "disabled"}>${wwText("Disparar", "Trigger")}</button>
        </div>
      </td>
    </tr>`;
  }).join("");

  const emptyRuns = all.length
    ? `<p class="empty">${wwText("Nenhum disparo corresponde a este filtro.", "No runs match this filter.")} <button type="button" class="quiet" data-action="clear-run-filters" data-focus-id="clear-run-filters">${wwText("Limpar filtros", "Clear filters")}</button></p>`
    : `<p class="empty">${wwText("Nenhum disparo registrado nesta fila.", "No runs recorded in this queue.")}</p>`;

  return `<section class="card" id="lista-disparos"><h2>${wwText("Disparos", "Runs")} <em>${runs.length} ${wwText("de", "of")} ${all.length}</em></h2>${
    runs.length
      ? `<div class="table-wrap"><table class="runs"><caption class="sr-only">${wwText("Disparos de pipelines com estado, duração, horário e ações", "Pipeline runs with status, duration, time and actions")}</caption><thead><tr><th scope="col">${wwText("Estado", "Status")}</th><th scope="col">Pipeline &amp; trigger</th><th scope="col" class="num">${wwText("Duração", "Duration")}</th><th scope="col" class="when">${wwText("Quando", "When")}</th><th scope="col" class="actions">${wwText("Ações", "Actions")}</th></tr></thead><tbody>${rows}</tbody></table></div>`
      : emptyRuns
  }</section>`;
}

function updateJobsDom(includeLive) {
  const chipsEl = document.getElementById("run-chips");
  const resultsEl = document.getElementById("runs-results");
  if (!chipsEl || !resultsEl) {
    render();
    return;
  }
  chipsEl.innerHTML = runChipsHtml();
  resultsEl.innerHTML = runsTableCardHtml();
  if (includeLive) {
    const metricsEl = document.getElementById("metrics-slot");
    if (metricsEl) metricsEl.innerHTML = metricsCardsHtml();
    const boardSlot = document.getElementById("run-board-slot");
    const logFilterActive = document.activeElement && document.activeElement.id === "log-filter";
    if (boardSlot && !logFilterActive) {
      const trackEl = document.getElementById("run-track");
      const trackLeft = trackEl ? trackEl.scrollLeft : 0;
      const logBody = document.getElementById("log-body");
      const logStick = logBody ? logBody.scrollTop + logBody.clientHeight >= logBody.scrollHeight - 32 : true;
      const logScroll = logBody ? logBody.scrollTop : 0;
      boardSlot.innerHTML = runBoard();
      const nextTrack = document.getElementById("run-track");
      if (nextTrack && trackLeft) nextTrack.scrollLeft = trackLeft;
      const nextLog = document.getElementById("log-body");
      if (nextLog) nextLog.scrollTop = logStick ? nextLog.scrollHeight : logScroll;
      layoutEdges(false);
    }
  }
  lastHtml = jobsView();
}

function jobsView() {
  const toolbar = `<div class="toolbar-bar">
    <div id="run-chips" class="chips" role="group" aria-label="${wwText("Filtrar disparos", "Filter runs")}">${runChipsHtml()}</div>
    <div class="search-box">
      <label class="sr-only" for="run-search">${wwText("Buscar disparo por pipeline, ID ou origem", "Search runs by pipeline, ID or origin")}</label>
      <input id="run-search" type="search" placeholder="${wwText("Buscar pipeline, trigger ID ou origem...", "Search pipeline, trigger ID or origin...")}" value="${esc(state.runSearch || "")}" autocomplete="off" />
      <kbd class="kbd-hint" aria-hidden="true">/</kbd>
    </div>
  </div>`;

  return shell(
    wwText("Execuções", "Runs"),
    wwText("Uma linha por disparo. Inspecione o grafo DAG, steps condicionais e logs numerados em tempo real.", "One row per run. Inspect the DAG graph, conditional steps and numbered logs in real time."),
    `${metrics()}${toolbar}<div id="run-board-slot">${runBoard()}</div><div id="runs-results">${runsTableCardHtml()}</div>`,
    `<a class="quiet doc-help-link" href="#/docs/timeout-cancelamento-retry-e-logs" data-focus-id="jobs-doc-guide">${docHelpIconSvg()}<span>${wwText("Guia de Logs &amp; Retry", "Logs &amp; Retry guide")}</span></a>`
  );
}

function auditActorLabel(actor) {
  if (!actor || actor === "system") return "system";
  if (typeof actor === "string") return actor;
  return actor.email || actor.id || "system";
}

function auditView() {
  const rows = (state.auditEvents || []).map((event) => {
    const beforeHash = event.before_hash ? esc(event.before_hash) : "—";
    const afterHash = event.after_hash ? esc(event.after_hash) : "—";
    return `<tr>
      <td data-label="${wwText("Quando (UTC)", "When (UTC)")}">${esc(fullTime(event.at) || event.at || "—")}</td>
      <td data-label="${wwText("Ator", "Actor")}">${esc(auditActorLabel(event.actor))}</td>
      <td data-label="${wwText("Ação", "Action")}">${esc(event.action || "—")}</td>
      <td data-label="${wwText("Recurso", "Resource")}">${esc(event.resource || "—")}</td>
      <td data-label="Id"><code>${esc(event.resource_id || "—")}</code></td>
      <td data-label="${wwText("Hash anterior", "Previous hash")}"><code>${beforeHash}</code></td>
      <td data-label="${wwText("Hash novo", "New hash")}"><code>${afterHash}</code></td>
    </tr>`;
  }).join("");

  const body = state.auditLoading && !state.auditLoaded
    ? `<p class="hint">${wwText("Carregando trilha de auditoria…", "Loading audit trail…")}</p>`
    : state.auditError
      ? `<p class="banner" role="alert">${esc(state.auditError)}</p>`
      : (state.auditEvents || []).length === 0
        ? `<p class="hint">${wwText("Nenhum evento gravado ainda. Mudanças de pipeline, bind, segredo, integração e notificação aparecem aqui.", "No events recorded yet. Pipeline, bind, secret, integration and notification changes appear here.")}</p>`
        : `<div class="table-wrap"><table class="pipes"><caption class="sr-only">${wwText("Eventos de auditoria, do mais recente para o mais antigo", "Audit events, newest first")}</caption><thead><tr><th scope="col">${wwText("Quando (UTC)", "When (UTC)")}</th><th scope="col">${wwText("Ator", "Actor")}</th><th scope="col">${wwText("Ação", "Action")}</th><th scope="col">${wwText("Recurso", "Resource")}</th><th scope="col">Id</th><th scope="col">${wwText("Hash anterior", "Previous hash")}</th><th scope="col">${wwText("Hash novo", "New hash")}</th></tr></thead><tbody>${rows}</tbody></table></div>`;

  return shell(
    wwText("Auditoria", "Audit"),
    wwText("Trilha somente leitura. Valores de segredo e tokens não entram no arquivo nem nesta tela.", "Read-only trail. Secret values and tokens are not written to the file or shown on this screen."),
    `<section id="audit-station">${body}</section>`,
    ""
  );
}

async function loadAudit(shouldRender = true) {
  state.auditLoading = true;
  try {
    const payload = await api("/api/v1/audit");
    state.auditEvents = Array.isArray(payload && payload.data) ? payload.data : [];
    state.auditLoaded = true;
    state.auditError = "";
    try {
      state.health = await api("/health");
    } catch (_ignore) {
      // Non-fatal background sync
    }
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    state.auditError = error && error.message ? error.message : wwText("Falha ao ler a trilha de auditoria.", "Failed to read the audit trail.");
    state.auditLoaded = true;
  } finally {
    state.auditLoading = false;
    if (shouldRender) render();
  }
}

async function bootstrapSession() {
  state.authBootstrapping = true;
  render();
  try {
    const session = await fetchAuthSession();
    state.authBootstrapping = false;
    if (session && session.auth_required && !session.authenticated) {
      enterAuthGate();
      return;
    }
    state.authGateForced = false;
    state.error = "";
    loadWorkspaces().then(() => {
      if (!state.authBootstrapping && !isAuthGateActive()) render();
    });
    render();
    if (typeof hydratePostLoginRoute === "function") {
      await hydratePostLoginRoute();
    } else {
      await refresh();
      resetFallbackPollTimer();
      connectEventsStream();
    }
    if (typeof startPluginRegistrySync === "function") {
      startPluginRegistrySync();
    }
  } catch (_err) {
    state.authBootstrapping = false;
    state.authGateForced = false;
    render();
    refresh();
    resetFallbackPollTimer();
    connectEventsStream();
  }
}

function render() {
  const page = route();
  const html = state.headlessDeactivated && typeof headlessDeactivatedView === "function"
    ? headlessDeactivatedView()
    : state.authBootstrapping
      ? (typeof authBootView === "function" ? authBootView() : "")
      : isAuthGateActive()
      ? (typeof loginGateView === "function" ? loginGateView() : "")
      : page === "new" || page === "edit"
        ? studioView()
        : page === "inicio"
          ? inicioView()
          : page === "jobs"
            ? jobsView()
            : page === "queue"
              ? (typeof queueView === "function" ? queueView() : "")
              : page === "plugin-page"
                ? (typeof pluginPageView === "function" ? pluginPageView() : "")
                : page === "plugins"
                  ? (typeof platformExtensionsView === "function" ? platformExtensionsView() : "")
                : page === "mcp"
                  ? (typeof mcpStationView === "function" ? mcpStationView() : "")
                  : page === "integracoes"
                    ? (typeof integracoesView === "function" ? integracoesView() : "")
                    : page === "audit"
                      ? auditView()
                      : page === "auth"
                        ? (typeof authView === "function" ? authView() : "")
                        : page === "docs"
                          ? (typeof docsView === "function" ? docsView() : "")
                          : pipelinesView();
  const root = document.getElementById("app");
  if (!root) return;
  if (html === lastHtml && root.childElementCount) {
    noteRuns(viewRuns());
    const svg = document.querySelector(".run-edges");
    if (svg && !svg.childElementCount) layoutEdges(false);
    return;
  }

  const active = document.activeElement;
  const explicitFocusId = state.focusId;
  if (!explicitFocusId && active && active.id === "pipe-search" && page === "pipelines" && document.getElementById("pipes-results")) {
    updatePipelinesDom(true);
    noteRuns(viewRuns());
    return;
  }
  if (!explicitFocusId && active && active.id === "run-search" && page === "jobs" && document.getElementById("runs-results")) {
    updateJobsDom(true);
    noteRuns(viewRuns());
    return;
  }
  if (!explicitFocusId && active && active.id === "docs-search" && page === "docs" && document.getElementById("docs-nav-tree")) {
    if (typeof updateDocsNavDom === "function") updateDocsNavDom();
    return;
  }
  if (!explicitFocusId && active && active.id === "manager-user-search" && page === "auth" && document.getElementById("manager-users-results")) {
    if (typeof updateManagerUsersDom === "function") updateManagerUsersDom();
    return;
  }
  const activeFocusId = (active && active.dataset && active.dataset.focusId) || "";
  const activeId = active && active.id ? active.id : "";
  let selection = null;
  if (activeId && active && typeof active.selectionStart === "number" && !["checkbox", "radio", "button", "submit"].includes(active.type)) {
    try {
      selection = { start: active.selectionStart, end: active.selectionEnd };
    } catch (_err) {
      selection = null;
    }
  }

  const logBody = document.getElementById("log-body");
  const logStick = logBody ? logBody.scrollTop + logBody.clientHeight >= logBody.scrollHeight - 32 : true;
  const logScroll = logBody ? logBody.scrollTop : 0;
  const trackEl = document.getElementById("run-track");
  const trackLeft = trackEl ? trackEl.scrollLeft : 0;
  const boardEl = document.getElementById("board");
  const boardLeft = boardEl ? boardEl.scrollLeft : 0;
  const y = window.scrollY;

  root.innerHTML = html;
  lastHtml = html;
  state.focusId = "";

  if (explicitFocusId === "conteudo") {
    document.getElementById("conteudo")?.focus();
  } else if (explicitFocusId) {
    const escaped = window.CSS && CSS.escape ? CSS.escape(explicitFocusId) : explicitFocusId;
    const next = document.querySelector(`[data-focus-id="${escaped}"]`) || document.getElementById(explicitFocusId);
    if (next && !next.disabled) next.focus();
    else if (page === "new" || page === "edit") document.querySelector('[data-focus-id="add-step"]')?.focus();
  } else if (activeId) {
    const sameInput = document.getElementById(activeId);
    if (sameInput && !sameInput.disabled) {
      sameInput.focus();
      if (selection) {
        try {
          sameInput.setSelectionRange(selection.start, selection.end);
        } catch (_err) {
          // Ignore inputs that do not support selection ranges
        }
      }
    }
  } else if (activeFocusId) {
    const escaped = window.CSS && CSS.escape ? CSS.escape(activeFocusId) : activeFocusId;
    const next = document.querySelector(`[data-focus-id="${escaped}"]`);
    if (next && !next.disabled) next.focus();
  }

  if (state.scrollDetail) {
    const card = document.querySelector(".run-card.on") || document.querySelector(".run-card");
    (card || document.getElementById("andamento"))?.focus();
    state.scrollDetail = false;
  }

  const nextLog = document.getElementById("log-body");
  if (nextLog) nextLog.scrollTop = logStick ? nextLog.scrollHeight : logScroll;
  const nextTrack = document.getElementById("run-track");
  if (nextTrack && trackLeft) nextTrack.scrollLeft = trackLeft;
  const nextBoard = document.getElementById("board");
  if (nextBoard && boardLeft) nextBoard.scrollLeft = boardLeft;
  if (y) window.scrollTo(0, y);
  revealActiveNav();

  layoutEdges(false);
  if (document.getElementById("run-sheet")) {
    window.requestAnimationFrame(() => layoutEdges(true));
  }
  noteRuns(viewRuns());
  if (typeof mountPluginSlots === "function") {
    mountPluginSlots();
  }
}

function moveStep(index, dir) {
  const doc = readDoc();
  const to = index + dir;
  if (!doc.steps[index] || to < 0 || to >= doc.steps.length) return;
  const [item] = doc.steps.splice(index, 1);
  doc.steps.splice(to, 0, item);
  if (state.studioStepIndex === index) state.studioStepIndex = to;
  else if (state.studioStepIndex === to) state.studioStepIndex = index;
  writeDoc(doc, false);
  draft.dirty = true;
  const edge = to === 0 || to === doc.steps.length - 1;
  state.focusId = edge ? (to === 0 ? `after-${to}` : `before-${to}`) : (dir < 0 ? `before-${to}` : `after-${to}`);
  announce(wwText(`Step ${item.key} movido para a posição ${to + 1}.`, `Step ${item.key} moved to position ${to + 1}.`));
  render();
}

function toggleNeed(index, key, checked) {
  const doc = readDoc();
  const step = doc.steps[index];
  if (!step || !key || key === step.key) return;
  if (checked && computeDownstreamKeys(doc.steps, step.key).has(key)) {
    announce(wwText(`Dependência ${key} bloqueada para evitar ciclo no DAG.`, `Dependency ${key} blocked to avoid a DAG cycle.`));
    return;
  }
  const needs = new Set(step.needs || []);
  if (checked) needs.add(key);
  else needs.delete(key);
  step.needs = [...needs];
  writeDoc(doc, false);
  draft.dirty = true;
  state.focusId = `need-${index}-${key}`;
  announce(wwText(`Step ${step.key} espera ${step.needs.length ? step.needs.join(", ") : "nenhum outro step"}.`, `Step ${step.key} waits for ${step.needs.length ? step.needs.join(", ") : "no other step"}.`));
  render();
}

async function savePipeline(event) {
  event.preventDefault();
  const nameInput = document.getElementById("pipeline-name");
  const everyInput = document.getElementById("every-seconds");
  const branchesInput = document.getElementById("pipeline-branches");
  const typedEvery = everyInput ? everyInput.value : draft.every_seconds;
  const area = document.getElementById("pipeline-json");
  if (area) draft.text = area.value;

  const bindProvEl = document.getElementById("studio-bind-provider");
  const bindRepoEl = document.getElementById("studio-bind-repo");
  const bindPathEl = document.getElementById("studio-bind-filepath");
  const bindOriginEl = document.getElementById("studio-bind-origin");
  if (bindProvEl) draft.bindProvider = bindProvEl.value;
  if (bindRepoEl) draft.bindRepo = bindRepoEl.value;
  if (bindPathEl) draft.bindFilePath = bindPathEl.value;
  if (bindOriginEl && (bindOriginEl.value === "git" || bindOriginEl.value === "studio")) {
    draft.bindOrigin = bindOriginEl.value;
  }

  try {
    if (draft.id && draft.bindOrigin === "git") {
      state.focusId = "switch-origin-studio";
      throw new Error(wwText(
        "Esta pipeline está em modo GitOps (origin=git). Clique em \"Converter para Studio\" antes de salvar alterações diretas.",
        "This pipeline is in GitOps mode (origin=git). Click \"Switch to Studio\" before saving direct changes."
      ));
    }
    if (draft.text) writeDoc(parseWallyJsonc(draft.text), true);
    if (nameInput && nameInput.value.trim()) draft.name = nameInput.value.trim();
    if (branchesInput) draft.branches = branchesInput.value;

    const every = String(typedEvery || "").trim();
    if (every) {
      const seconds = Number(every);
      if (!Number.isInteger(seconds) || seconds < 1) {
        state.studioTriggersOpen = true;
        state.focusId = "every-seconds";
        throw new Error(wwText('Agenda inválida. Informe um número inteiro de segundos maior ou igual a 1.', 'Invalid schedule. Enter a whole number of seconds greater than or equal to 1.'));
      }
      draft.every_seconds = String(seconds);
    } else {
      draft.every_seconds = "";
    }

    const body = readDoc();
    if (!body.name || body.name.length > 80) {
      state.focusId = "pipeline-name";
      throw new Error(wwText('Informe o nome da pipeline (1 a 80 caracteres).', 'Enter a pipeline name (1 to 80 characters).'));
    }
    if (!body.steps.length) {
      throw new Error(wwText('Adicione pelo menos um step à pipeline.', 'Add at least one step to the pipeline.'));
    }
    for (let i = 0; i < draft.steps.length; i += 1) {
      const rawStep = draft.steps[i];
      const key = String(rawStep.key || "").trim();
      if (!/^[a-z0-9][a-z0-9_-]{0,63}$/.test(key)) {
        state.studioStepIndex = i;
        state.inspectorOpen = true;
        state.focusId = "step-key";
        throw new Error(wwText(`Chave inválida no step #${i + 1}: use letras minúsculas, números, hífen ou underscore.`, `Invalid key for step #${i + 1}: use lowercase letters, numbers, hyphens or underscores.`));
      }
      const t = Number(rawStep.timeout_seconds || 60);
      if (!Number.isInteger(t) || t < 10 || t > 86400) {
        state.studioStepIndex = i;
        state.inspectorOpen = true;
        state.studioStepAdvancedOpen = true;
        state.focusId = "step-timeout";
        throw new Error(wwText(`Timeout inválido no step "${key}": informe entre 10 e 86400 segundos.`, `Invalid timeout for step "${key}": enter a value between 10 and 86400 seconds.`));
      }
      if (isGateApproval(rawStep.approval) && rawStep.approval && typeof rawStep.approval === "object") {
        const pol = readApprovalPolicyFields(rawStep.approval);
        if (pol.timeout_minutes !== "") {
          const tmNum = Number(pol.timeout_minutes);
          if (!Number.isInteger(tmNum) || tmNum < 1 || tmNum > 10080) {
            state.studioStepIndex = i;
            state.inspectorOpen = true;
            state.focusId = "step-approval-timeout";
            throw new Error(wwText(`Prazo do gate inválido no step "${key}": informe timeout_minutes entre 1 e 10080.`, `Invalid gate deadline for step "${key}": enter timeout_minutes between 1 and 10080.`));
          }
        }
        const invalidRole = pol.roles.find((r) => !/^[A-Za-z0-9:_-]{1,64}$/.test(r));
        if (invalidRole || pol.roles.length > 32) {
          state.studioStepIndex = i;
          state.inspectorOpen = true;
          state.focusId = "step-approval-roles";
          throw new Error(wwText(`Papel inválido em roles do gate "${key}": use até 32 papéis com letras, números, ":", "_" ou "-".`, `Invalid role in gate "${key}": use up to 32 roles with letters, numbers, ":", "_" or "-".`));
        }
      }
      if (!isGateApproval(rawStep.approval) && !String(rawStep.uses || "").trim() && !hasPreservedStructuredRunSpec(rawStep) && !readStepCommands(rawStep).length) {
        state.studioStepIndex = i;
        state.inspectorOpen = true;
        state.focusId = "step-commands";
        throw new Error(wwText(`Informe pelo menos um comando no step "${key}" ou marque-o como Gate de aprovação.`, `Enter at least one command for step "${key}" or mark it as an approval gate.`));
      }
      if (rawStep.provider && (!String(rawStep.repo || "").trim() || !String(rawStep.revision || "").trim())) {
        state.studioStepIndex = i;
        state.inspectorOpen = true;
        state.studioStepAdvancedOpen = true;
        state.focusId = "step-repo";
        throw new Error(wwText(`Preencha repositório e revisão para o conector SCM do step "${key}".`, `Enter the repository and revision for the SCM connector in step "${key}".`));
      }
    }

    const cleanBindProvider = String(draft.bindProvider || "").trim();
    const cleanBindRepo = String(draft.bindRepo || "").trim();
    const cleanBindFilePath = normalizeManifestFilePath(draft.bindFilePath);
    const targetBindOrigin = (draft.bindOrigin === "git" && cleanBindProvider && cleanBindRepo) ? "git" : "studio";
    if (draft.bindOrigin === "git" && (!cleanBindProvider || !cleanBindRepo)) {
      state.focusId = cleanBindProvider ? "studio-bind-repo" : "studio-bind-provider";
      throw new Error(wwText(
        "Para vincular em modo GitOps (origin=git), informe provedor SCM e repositório (owner/repo).",
        "To bind in GitOps mode (origin=git), select an SCM provider and enter a repository (owner/repo)."
      ));
    }

    let saved = null;
    if (draft.id) {
      saved = await api(`/api/v1/pipelines/${encodeURIComponent(draft.id)}`, {
        method: "PUT",
        headers: { "content-type": "application/json" },
        body: JSON.stringify(body)
      });
    } else {
      saved = await api("/api/v1/pipelines", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify(body)
      });
    }
    const savedId = draft.id || (saved && saved.id);
    if (savedId && cleanBindProvider && cleanBindRepo) {
      await api(`/api/v1/pipelines/${encodeURIComponent(savedId)}/bind`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({
          origin: targetBindOrigin,
          provider: cleanBindProvider,
          repo: cleanBindRepo,
          file_path: cleanBindFilePath
        })
      });
    }
    state.formError = "";
    draft.loadedFor = "";
    draft.dirty = false;
    announce(draft.id ? wwText('Pipeline salva.', 'Pipeline saved.') : wwText('Pipeline criada.', 'Pipeline created.'));
    location.hash = "#/pipelines";
    await refresh();
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    state.formError = error instanceof SyntaxError ? wwText('Documento JSON inválido. Corrija a sintaxe antes de salvar.', 'Invalid JSON document. Fix the syntax before saving.') : error.message;
    render();
  }
}

async function deletePipeline(id, name) {
  const cleanId = String(id || "").trim();
  if (!cleanId) return;
  const label = String(name || "").trim() || cleanId;
  if (!window.confirm(wwText(`Excluir permanentemente a pipeline "${label}"?`, `Permanently delete the pipeline "${label}"?`))) return;
  try {
    await api(`/api/v1/pipelines/${encodeURIComponent(cleanId)}`, { method: "DELETE" });
    state.error = "";
    state.formError = "";
    if (draft.id === cleanId || draft.loadedFor === `edit:${cleanId}`) {
      draft.id = null;
      draft.loadedFor = "";
      draft.missing = false;
      draft.dirty = false;
    }
    if (state.selected && state.selected.pipelineId === cleanId) {
      state.selected = null;
    }
    announce(wwText(`Pipeline ${label} excluída.`, `Pipeline ${label} deleted.`));
    state.focusId = "new-pipeline";
    if (route() === "edit" && editId() === cleanId) {
      location.hash = "#/pipelines";
      await refresh();
      return;
    }
    await refresh();
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    if (route() === "edit") {
      state.formError = error.message || wwText(`Falha ao excluir ${label}.`, `Failed to delete ${label}.`);
    } else {
      state.error = error.message || wwText(`Falha ao excluir ${label}.`, `Failed to delete ${label}.`);
    }
    render();
  }
}

async function actJob(path) {
  try {
    await api(path, { method: "POST" });
    await refresh();
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    state.error = error.message;
    render();
  }
}

async function cancelRun(runId, label) {
  const cleanId = String(runId || "").trim();
  if (!cleanId) return;
  const name = String(label || cleanId).trim() || cleanId;
  if (!window.confirm(wwText(`Cancelar a execução de "${name}"? Jobs na fila, em execução ou aguardando aprovação serão interrompidos.`, `Cancel the run for "${name}"? Jobs that are queued, running or awaiting approval will stop.`))) return;
  try {
    await api(`/api/v1/runs/${encodeURIComponent(cleanId)}/cancel`, { method: "POST" });
    announce(wwText(`Execução de ${name} cancelada.`, `Run for ${name} canceled.`));
    await refresh();
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    state.error = error.message || wwText('Falha ao cancelar a execução.', 'Failed to cancel the run.');
    render();
  }
}

/* --- Parameterized Manual Trigger, .wally.json Import/Export, Audited Gate & Command Palette (F3 & F7) --- */

function getSavedGateActor() {
  try {
    return window.sessionStorage.getItem("wally_gate_actor") || "";
  } catch (_err) {
    return "";
  }
}

function saveGateActor(actor) {
  try {
    const clean = String(actor || "").trim();
    if (clean) window.sessionStorage.setItem("wally_gate_actor", clean);
    else window.sessionStorage.removeItem("wally_gate_actor");
  } catch (_err) {
    // Ignore storage failure
  }
}

function defaultRevisionForPipeline(_pipeline) {
  return "main";
}

function orderedTriggerBranches(branches) {
  const unique = [];
  (Array.isArray(branches) ? branches : []).forEach((item) => {
    const name = String(item || "").trim();
    if (name && !unique.includes(name)) unique.push(name);
  });
  const rest = unique.filter((name) => name !== "main").sort((a, b) => a.localeCompare(b));
  return ["main", ...rest];
}

function openTriggerModal(pipelineId, returnFocusId) {
  const cleanId = String(pipelineId || "").trim();
  if (!cleanId) return;
  const pipeline = state.pipelines.find((item) => item.id === cleanId)
    || (draft.id === cleanId ? readDoc() : null);
  state.cmdkOpen = false;
  if (state.userModal) state.userModal.open = false;
  state.triggerModal = {
    open: true,
    pipelineId: cleanId,
    pipelineName: (pipeline && pipeline.name) || cleanId,
    revision: defaultRevisionForPipeline(pipeline),
    envText: "",
    error: "",
    busy: false,
    returnFocusId: returnFocusId || "",
    branches: ["main"],
    refsBusy: true,
    refsError: "",
    customRevision: false,
    parameters: pipelineParameters(pipeline),
    paramValues: defaultParamValues(pipelineParameters(pipeline))
  };
  state.focusId = "trigger-branch";
  render();
  loadTriggerModalRefs(cleanId);
  loadTriggerModalParameters(cleanId);
}

function pipelineParameters(pipeline) {
  return Array.isArray(pipeline && pipeline.parameters) ? pipeline.parameters : [];
}

function defaultParamValues(parameters) {
  const values = {};
  (parameters || []).forEach((item) => {
    if (!item || !item.name) return;
    if (Object.prototype.hasOwnProperty.call(item, "default")) {
      values[item.name] = item.default;
    } else if (item.type === "boolean") {
      values[item.name] = false;
    } else if (item.type === "choice" && Array.isArray(item.choices) && item.choices.length) {
      values[item.name] = item.choices[0];
    } else {
      values[item.name] = "";
    }
  });
  return values;
}

async function loadTriggerModalParameters(pipelineId) {
  const cleanId = String(pipelineId || "").trim();
  if (!cleanId) return;
  try {
    const payload = await api(`/api/v1/pipelines/${encodeURIComponent(cleanId)}`);
    if (!state.triggerModal.open || state.triggerModal.pipelineId !== cleanId) return;
    const parameters = pipelineParameters(payload);
    const hadForm = Array.isArray(state.triggerModal.parameters) && state.triggerModal.parameters.length > 0;
    state.triggerModal.parameters = parameters;
    if (!hadForm) state.triggerModal.paramValues = defaultParamValues(parameters);
    if (payload && payload.name) state.triggerModal.pipelineName = payload.name;
    render();
  } catch (error) {
    if (error && error.handledByAuthGate) return;
  }
}

function triggerParametersHtml(tm) {
  const parameters = Array.isArray(tm.parameters) ? tm.parameters : [];
  if (!parameters.length) return "";
  const values = tm.paramValues || {};
  return parameters.map((item) => {
    const name = String((item && item.name) || "");
    if (!name) return "";
    const id = `trigger-param-${name}`;
    const current = Object.prototype.hasOwnProperty.call(values, name) ? values[name] : item.default;
    if (item.type === "choice") {
      const choices = Array.isArray(item.choices) ? item.choices : [];
      const options = choices.map((choice) => (
        `<option value="${esc(choice)}"${String(choice) === String(current) ? " selected" : ""}>${esc(choice)}</option>`
      )).join("");
      return `<label for="${esc(id)}">${esc(name)}
        <select id="${esc(id)}" data-trigger-param="${esc(name)}" data-trigger-param-type="choice" ${tm.busy ? "disabled" : ""}>${options}</select>
      </label>`;
    }
    if (item.type === "boolean") {
      const checked = current === true;
      return `<label class="check-inline" for="${esc(id)}">
        <input id="${esc(id)}" type="checkbox" data-trigger-param="${esc(name)}" data-trigger-param-type="boolean" ${checked ? "checked" : ""} ${tm.busy ? "disabled" : ""} />
        ${esc(name)}
      </label>`;
    }
    return `<label for="${esc(id)}">${esc(name)}
      <input id="${esc(id)}" type="text" maxlength="4096" data-trigger-param="${esc(name)}" data-trigger-param-type="string" value="${esc(current == null ? "" : current)}" autocomplete="off" spellcheck="false" ${tm.busy ? "disabled" : ""} />
    </label>`;
  }).join("");
}

function collectTriggerParameters(tm) {
  const parameters = Array.isArray(tm.parameters) ? tm.parameters : [];
  const values = { ...(tm.paramValues || {}) };
  parameters.forEach((item) => {
    if (!item || !item.name) return;
    const el = document.getElementById(`trigger-param-${item.name}`);
    if (!el) return;
    if (item.type === "boolean") values[item.name] = Boolean(el.checked);
    else values[item.name] = el.value;
  });
  return values;
}

function rememberTriggerParam(target) {
  if (!target || !target.dataset || !target.dataset.triggerParam) return false;
  const name = target.dataset.triggerParam;
  if (!state.triggerModal.paramValues) state.triggerModal.paramValues = {};
  if (target.dataset.triggerParamType === "boolean") {
    state.triggerModal.paramValues[name] = Boolean(target.checked);
  } else {
    state.triggerModal.paramValues[name] = target.value;
  }
  return true;
}

async function loadTriggerModalRefs(pipelineId) {
  const cleanId = String(pipelineId || "").trim();
  if (!cleanId) return;
  try {
    const payload = await api(`/api/v1/pipelines/${encodeURIComponent(cleanId)}/refs`);
    if (!state.triggerModal.open || state.triggerModal.pipelineId !== cleanId) return;
    const branches = orderedTriggerBranches(payload && payload.branches);
    state.triggerModal.branches = branches;
    state.triggerModal.refsBusy = false;
    state.triggerModal.refsError = "";
    if (!state.triggerModal.customRevision) {
      const preferred = String((payload && payload.default_revision) || "main").trim() || "main";
      state.triggerModal.revision = branches.includes(preferred) ? preferred : "main";
    }
    render();
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    if (!state.triggerModal.open || state.triggerModal.pipelineId !== cleanId) return;
    state.triggerModal.branches = ["main"];
    state.triggerModal.refsBusy = false;
    state.triggerModal.refsError = triggerRefsErrorText(error);
    if (!state.triggerModal.customRevision) state.triggerModal.revision = "main";
    render();
  }
}

function triggerRefsErrorText(error) {
  const code = String((error && (error.code || error.message)) || "");
  if (code === "INVALID_SOURCE") return wwText('Não foi possível ler o repositório desta pipeline.', 'Could not read the repository for this pipeline.');
  if (code === "INVALID_SOURCE_PROVIDER") return wwText('O provedor do repositório desta pipeline não é suportado.', 'The repository provider for this pipeline is not supported.');
  if (code === "NOT_FOUND") return wwText('A pipeline não foi encontrada para ler as branches.', 'Could not load branches because the pipeline was not found.');
  if (code === "FORBIDDEN" || code === "UNAUTHORIZED") return wwText('Sem permissão para ler as branches desta pipeline.', 'You do not have permission to read branches for this pipeline.');
  const message = String((error && error.message) || "").trim();
  if (!message || /^[A-Z0-9_]+$/.test(message)) return wwText('Não foi possível ler as branches do repositório.', 'Could not read the repository branches.');
  return message;
}

function closeTriggerModal() {
  if (!state.triggerModal.open) return;
  const back = state.triggerModal.returnFocusId || "conteudo";
  state.triggerModal = {
    ...state.triggerModal,
    open: false,
    error: "",
    busy: false
  };
  state.focusId = back;
  render();
}

function parseTriggerEnvText(rawText) {
  const env = {};
  const lines = String(rawText || "").split(/\r?\n/);
  for (let i = 0; i < lines.length; i += 1) {
    const trimmed = lines[i].trim();
    if (!trimmed || trimmed.startsWith("#")) continue;
    const eq = trimmed.indexOf("=");
    if (eq <= 0) {
      return { ok: false, error: wwText(`Linha ${i + 1} inválida ("${trimmed}"). Use o formato CHAVE=VALOR.`, `Invalid line ${i + 1} ("${trimmed}"). Use the KEY=VALUE format.`) };
    }
    const key = trimmed.slice(0, eq).trim();
    const val = trimmed.slice(eq + 1).trim();
    if (!/^[A-Za-z_][A-Za-z0-9_]{0,127}$/.test(key)) {
      return { ok: false, error: wwText(`Nome de variável inválido "${key}" na linha ${i + 1}. Use letras, números e underscore.`, `Invalid variable name "${key}" on line ${i + 1}. Use letters, numbers and underscores.`) };
    }
    env[key] = val;
  }
  return { ok: true, env };
}

function studioBindProviderSelectHtml() {
  const current = String(draft.bindProvider || "");
  const configured = configuredScmProviders();
  const hasStale = Boolean(current) && !configured.includes(current);
  const staleOpt = hasStale
    ? `<option value="${esc(current)}" selected>${esc(providerNames[current] || current)} ${wwText("(aberto)", "(open)")}</option>`
    : "";
  const opts = configured.map((key) => (
    `<option value="${key}"${current === key ? " selected" : ""}>${esc(providerNames[key])}</option>`
  )).join("");
  return `<select id="studio-bind-provider" ${draft.bindBusy ? "disabled" : ""}>
    <option value=""${!current ? " selected" : ""}>${wwText("Sem vínculo SCM", "No SCM binding")}</option>
    ${staleOpt}
    ${opts}
  </select>`;
}

function studioBindBannerHtml() {
  const editing = route() === "edit" && Boolean(draft.id);
  const filePath = normalizeManifestFilePath(draft.bindFilePath);
  const hasBindProvider = Boolean(String(draft.bindProvider || "").trim());
  const hasBindTarget = Boolean(hasBindProvider && String(draft.bindRepo || "").trim());
  const isGit = draft.bindOrigin === "git";
  const canBrowseTarget = catalogAvailableFor(draft.bindProvider) || forgeCatalogAvailable();
  const browseProvider = catalogAvailableFor(draft.bindProvider)
    ? draft.bindProvider
    : (configuredCatalogProviders()[0] || "");
  const persistedPipe = editing ? (state.pipelines || []).find((item) => item.id === draft.id) : null;
  const needsUnbindAction = Boolean(editing && !hasBindProvider && persistedPipe && persistedPipe.provider);

  const gitopsReadonlyBanner = (editing && isGit)
    ? `<div class="gitops-readonly-banner" role="status">
        <div class="gitops-readonly-copy">
          <span class="scope-badge is-pipe"><code>GitOps: ${esc(draft.bindProvider || "git")}:${esc(draft.bindRepo || "—")} · ${esc(filePath)}</code></span>
          <span>${wwText("Pipeline sincronizada a partir do Git (<code>origin=git</code>). Edições diretas no Studio são bloqueadas com <code>409 GITOPS_READONLY</code> até você converter para <code>origin=studio</code>.", "Pipeline synced from Git (<code>origin=git</code>). Direct Studio saves are blocked with <code>409 GITOPS_READONLY</code> until you switch to <code>origin=studio</code>.")}</span>
        </div>
        <div class="gitops-readonly-actions">
          <button type="button" class="secondary" data-action="sync-gitops-pipeline" data-focus-id="sync-gitops-pipeline" ${draft.bindBusy ? "disabled" : ""}>${wwText("Sincronizar do Git", "Sync from Git")}</button>
          <button type="button" id="switch-origin-studio" class="primary" data-action="switch-pipeline-origin" data-target-origin="studio" data-focus-id="switch-origin-studio" ${draft.bindBusy ? "disabled" : ""}>${draft.bindBusy ? wwText("Convertendo...", "Switching...") : wwText("Converter para Studio (origin=studio)", "Switch to Studio (origin=studio)")}</button>
        </div>
      </div>`
    : "";

  const isManifestMissing = hasBindTarget && (draft.wallyJsonState === "missing" || draft.wallyJsonState === "absent");

  const missingManifestCallout = isManifestMissing
    ? `<div class="studio-bind-missing-callout" role="status">
        <div class="studio-bind-missing-copy">
          <strong>${wwText("Manifesto pendente no Git:", "Manifest pending in Git:")}</strong>
          <span>${wwText(
            `<code>${esc(filePath)}</code> ainda não foi encontrado na branch padrão de <code>${esc(draft.bindProvider || "git")}:${esc(draft.bindRepo)}</code>. Copie ou exporte a definição abaixo, faça commit/push no repositório${editing && isGit ? " e clique em Sincronizar do Git" : ""}.`,
            `<code>${esc(filePath)}</code> was not found yet on the default branch of <code>${esc(draft.bindProvider || "git")}:${esc(draft.bindRepo)}</code>. Copy or export the definition below, commit/push it to the repository${editing && isGit ? " and click Sync from Git" : ""}.`
          )}</span>
        </div>
        <div class="studio-bind-missing-actions">
          <button type="button" class="secondary" data-action="copy-wally-json" data-focus-id="copy-wally-json-callout">${state.copiedWallyJson ? wwText("Copiado", "Copied") : wwText("Copiar .wally.json", "Copy .wally.json")}</button>
          <button type="button" class="secondary" data-action="export-wally-json" data-focus-id="export-wally-json-callout">${wwText("Exportar .wally.json", "Export .wally.json")}</button>
        </div>
      </div>`
    : "";

  const loadedStatusNote = (hasBindProvider && draft.wallyJsonState && !isManifestMissing)
    ? `<p class="hint studio-bind-status" role="status">${wwText("Carregado de", "Loaded from")} <code>${esc(draft.bindProvider || "scm")}:${esc(draft.bindRepo)}</code> · ${wwText("revisão", "revision")} <code>${esc(draft.bindRevision || "main")}</code> · <code>${esc(filePath)}</code> (${draft.wallyJsonState === "present" ? wwText("manifesto válido", "valid manifest") : (draft.wallyJsonState === "invalid" ? wwText("manifesto inválido; grafo mantido", "invalid manifest; current graph kept") : wwText("sem manifesto; grafo mantido", "no manifest found; current graph kept"))}).</p>`
    : "";

  const existingBindActions = editing
    ? `<div class="studio-bind-actions">
        <button type="button" class="secondary" data-action="apply-pipeline-bind" data-focus-id="apply-pipeline-bind" ${draft.bindBusy ? "disabled" : ""}>${draft.bindBusy ? wwText("Aplicando...", "Applying...") : wwText("Aplicar vínculo", "Apply binding")}</button>
        ${(!isGit && hasBindTarget)
          ? `<button type="button" class="secondary" data-action="switch-pipeline-origin" data-target-origin="git" data-focus-id="switch-origin-git" ${draft.bindBusy ? "disabled" : ""}>${wwText("Ativar GitOps (origin=git)", "Enable GitOps (origin=git)")}</button>`
          : ""}
      </div>`
    : "";

  const unbindPendingBar = needsUnbindAction
    ? `<div class="studio-unbind-bar">
        <span>${wwText("Vínculo SCM marcado para remoção.", "SCM binding marked for removal.")}</span>
        <button type="button" class="secondary" data-action="apply-pipeline-bind" data-focus-id="apply-pipeline-unbind" ${draft.bindBusy ? "disabled" : ""}>${draft.bindBusy ? wwText("Aplicando...", "Applying...") : wwText("Aplicar vínculo", "Apply binding")}</button>
      </div>`
    : "";

  return `${gitopsReadonlyBanner}
    <div class="studio-primary-grid">
      <label for="pipeline-name">${wwText("Nome da pipeline *", "Pipeline name *")}
        <input id="pipeline-name" type="text" required maxlength="80" placeholder="${wwText("ex.: deploy-servico-core", "e.g. deploy-core-service")}" value="${esc(draft.name)}" autocomplete="off" />
      </label>
      <label for="studio-bind-provider">${wwText("Vínculo Git (opcional)", "Git binding (optional)")}
        ${studioBindProviderSelectHtml()}
      </label>
    </div>
    ${unbindPendingBar}
    <div class="studio-bind-expanded" role="region" aria-label="${wwText("Vínculo GitOps e caminho de manifesto em monorepo", "GitOps binding and monorepo manifest path")}"${hasBindProvider ? "" : " hidden"}>
      <div class="studio-bind-expanded-grid">
        <label class="is-repo-col" for="studio-bind-repo">${wwText("Repositório vinculado (owner/repo)", "Bound repository (owner/repo)")}
          <div class="repo-input-row">
            <input id="studio-bind-repo" type="text" placeholder="${wwText("ex.: equipe/monorepo", "e.g. team/monorepo")}" value="${esc(draft.bindRepo || "")}" autocomplete="off" spellcheck="false" ${(!draft.bindProvider || draft.bindBusy) ? "disabled" : ""} />
            ${canBrowseTarget
              ? `<button type="button" class="secondary repo-picker" data-action="open-gitlab-catalog" data-provider="${esc(browseProvider)}" data-focus-id="open-bind-catalog" ${draft.bindBusy ? "disabled" : ""}>${wwText("Catálogo", "Catalog")}</button>`
              : ""}
          </div>
        </label>
        <label for="studio-bind-filepath">${wwText("Caminho do manifesto (file_path)", "Manifest path (file_path)")}
          <input id="studio-bind-filepath" type="text" maxlength="240" placeholder=".wally.json (${wwText("ex.:", "e.g.")} apps/api/.wally.json)" value="${esc(draft.bindFilePath || ".wally.json")}" autocomplete="off" spellcheck="false" ${draft.bindBusy ? "disabled" : ""} />
        </label>
        <label for="studio-bind-origin">${wwText("Origem de governança (origin)", "Governance origin (origin)")}
          <select id="studio-bind-origin" ${(!hasBindTarget || draft.bindBusy) ? "disabled" : ""}>
            <option value="studio"${!isGit ? " selected" : ""}>origin=studio · ${wwText("Editável no Studio", "Editable in Studio")}</option>
            <option value="git"${isGit ? " selected" : ""}>origin=git · ${wwText("GitOps (SSoT no Git)", "GitOps (Git SSoT)")}</option>
          </select>
        </label>
      </div>
      ${existingBindActions}
      ${missingManifestCallout}
      ${loadedStatusNote}
    </div>`;
}

function isPipelineFileMissingError(error) {
  if (!error) return false;
  const code = String(error.code || (error.body && error.body.error) || "").toUpperCase();
  if (code === "PIPELINE_FILE_MISSING") return true;
  return String(error.message || "").includes("PIPELINE_FILE_MISSING");
}

function pipelineFileMissingMessage(provider, repo, filePath) {
  const cleanPath = normalizeManifestFilePath(filePath);
  const forgeLabel = providerNames[provider] || (provider === "github" ? "GitHub" : (provider === "gitlab" ? "GitLab" : (provider || "Git")));
  const targetLabel = repo ? `${forgeLabel} (${repo})` : forgeLabel;
  return wwText(
    `O arquivo ${cleanPath} ainda não foi encontrado na branch padrão de ${targetLabel}. Copie ou exporte .wally.json, faça commit no ${forgeLabel} e clique em "Sincronizar do Git" (ou dê git push: o watcher SCM detecta novos commits automaticamente mesmo em rede LAN/NAT).`,
    `File ${cleanPath} was not found yet on the default branch of ${targetLabel}. Copy or export .wally.json, commit it to ${forgeLabel} and click "Sync from Git" (or run git push: the SCM watcher detects new commits automatically even behind LAN/NAT).`
  );
}

function applySyncedPipelineToStudio(rawPayload) {
  const updated = (rawPayload && rawPayload.pipeline && typeof rawPayload.pipeline === "object")
    ? rawPayload.pipeline
    : rawPayload;
  if (!updated || typeof updated !== "object") return null;
  const prevId = draft.id;
  writeDoc(updated, false);
  if (updated.id) {
    draft.id = updated.id;
    draft.loadedFor = `edit:${updated.id}`;
  }
  draft.bindOrigin = "git";
  if (updated.provider !== undefined) draft.bindProvider = updated.provider || draft.bindProvider || "";
  if (updated.repo !== undefined) draft.bindRepo = updated.repo || draft.bindRepo || "";
  if (updated.file_path !== undefined) draft.bindFilePath = normalizeManifestFilePath(updated.file_path);
  const rev = (rawPayload && (rawPayload.revision || rawPayload.commit_sha || rawPayload.ref))
    || updated.last_synced_sha
    || updated.revision
    || "";
  if (rev) draft.bindRevision = String(rev).slice(0, 40);
  draft.wallyJsonState = "present";
  draft.dirty = false;

  const list = state.pipelines || [];
  const exists = list.some((pipe) => pipe.id === draft.id || (prevId && pipe.id === prevId));
  state.pipelines = exists
    ? list.map((pipe) => (
      (pipe.id === draft.id || (prevId && pipe.id === prevId))
        ? { ...pipe, ...updated, origin: "git" }
        : pipe
    ))
    : [...list, { ...updated, origin: "git" }];

  if (prevId && draft.id && prevId !== draft.id && route() === "edit") {
    window.history.replaceState(null, "", `#/pipelines/${encodeURIComponent(draft.id)}/edit`);
  }
  return updated;
}

async function syncGitOpsPipeline() {
  if (!draft.id || draft.bindBusy) return;
  draft.bindBusy = true;
  state.formError = "";
  render();

  try {
    const raw = await api(`/api/v1/pipelines/${encodeURIComponent(draft.id)}/sync`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({})
    });
    const updated = applySyncedPipelineToStudio(raw);
    draft.bindBusy = false;
    state.formError = "";
    state.focusId = "sync-gitops-pipeline";
    const resolvedPath = normalizeManifestFilePath((updated && updated.file_path) || draft.bindFilePath);
    const repoLabel = `${draft.bindProvider || "git"}:${draft.bindRepo || "repo"}`;
    announce(
      wwText(
        `Pipeline sincronizada do Git (${repoLabel} · ${resolvedPath}).`,
        `Pipeline synced from Git (${repoLabel} · ${resolvedPath}).`
      )
    );
    render();
  } catch (error) {
    draft.bindBusy = false;
    if (error && error.handledByAuthGate) return;
    if (isPipelineFileMissingError(error)) {
      draft.wallyJsonState = "missing";
      state.formError = pipelineFileMissingMessage(draft.bindProvider, draft.bindRepo, draft.bindFilePath);
      state.focusId = "copy-wally-json-callout";
    } else {
      state.formError = (error && error.message) || wwText("Falha ao sincronizar pipeline a partir do Git.", "Failed to sync pipeline from Git.");
      state.focusId = "sync-gitops-pipeline";
    }
    render();
  }
}

async function updatePipelineBinding(overrideOrigin) {
  if (!draft.id || draft.bindBusy) return;
  const provEl = document.getElementById("studio-bind-provider");
  const repoEl = document.getElementById("studio-bind-repo");
  const pathEl = document.getElementById("studio-bind-filepath");
  const origEl = document.getElementById("studio-bind-origin");
  if (provEl) draft.bindProvider = provEl.value;
  if (repoEl) draft.bindRepo = repoEl.value;
  if (pathEl) draft.bindFilePath = pathEl.value;
  if (origEl && !overrideOrigin) {
    draft.bindOrigin = origEl.value === "git" ? "git" : "studio";
  }

  const targetOrigin = overrideOrigin
    ? (overrideOrigin === "git" ? "git" : "studio")
    : (draft.bindOrigin === "git" ? "git" : "studio");
  const cleanProvider = String(draft.bindProvider || "").trim();
  const cleanRepo = String(draft.bindRepo || "").trim();
  const cleanFilePath = normalizeManifestFilePath(draft.bindFilePath);

  if (targetOrigin === "git" && (!cleanProvider || !cleanRepo)) {
    state.formError = wwText(
      "Para ativar GitOps (origin=git), selecione o provedor SCM e informe o repositório (owner/repo).",
      "To enable GitOps (origin=git), select an SCM provider and enter the repository (owner/repo)."
    );
    state.focusId = cleanProvider ? "studio-bind-repo" : "studio-bind-provider";
    render();
    return;
  }

  draft.bindBusy = true;
  state.formError = "";
  render();

  try {
    const payload = (cleanProvider && cleanRepo)
      ? { origin: targetOrigin, provider: cleanProvider, repo: cleanRepo, file_path: cleanFilePath }
      : { origin: "studio", provider: null, repo: null, file_path: ".wally.json" };

    const updated = await api(`/api/v1/pipelines/${encodeURIComponent(draft.id)}/bind`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(payload)
    });

    const resolvedOrigin = (updated && updated.origin) ? updated.origin : payload.origin;
    const resolvedProvider = (updated && updated.provider !== undefined) ? (updated.provider || "") : (payload.provider || "");
    const resolvedRepo = (updated && updated.repo !== undefined) ? (updated.repo || "") : (payload.repo || "");
    const resolvedPath = normalizeManifestFilePath((updated && updated.file_path) || payload.file_path);

    draft.bindOrigin = resolvedOrigin === "git" ? "git" : "studio";
    draft.bindProvider = resolvedProvider;
    draft.bindRepo = resolvedRepo;
    draft.bindFilePath = resolvedPath;
    if (!resolvedProvider || !resolvedRepo) {
      draft.wallyJsonState = "";
    }

    state.pipelines = (state.pipelines || []).map((pipe) => (
      pipe.id === draft.id
        ? { ...pipe, origin: draft.bindOrigin, provider: resolvedProvider || null, repo: resolvedRepo || null, file_path: resolvedPath }
        : pipe
    ));

    let syncedFromGit = false;
    if (draft.bindOrigin === "git") {
      try {
        const syncedRaw = await api(`/api/v1/pipelines/${encodeURIComponent(draft.id)}/sync`, {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({})
        });
        const synced = applySyncedPipelineToStudio(syncedRaw);
        if (synced) syncedFromGit = true;
      } catch (syncError) {
        if (syncError && syncError.handledByAuthGate) {
          draft.bindBusy = false;
          return;
        }
        if (isPipelineFileMissingError(syncError)) {
          draft.wallyJsonState = "missing";
        }
      }
    }

    draft.bindBusy = false;

    const msg = draft.bindOrigin === "git"
      ? (syncedFromGit
        ? wwText(
          `Pipeline vinculada e sincronizada do Git: ${resolvedProvider}:${resolvedRepo} · ${resolvedPath}.`,
          `Pipeline bound and synced from Git: ${resolvedProvider}:${resolvedRepo} · ${resolvedPath}.`
        )
        : (draft.wallyJsonState === "missing"
          ? wwText(
            `Vínculo GitOps salvo (${resolvedProvider}:${resolvedRepo}). Copie ou exporte ${resolvedPath} e faça commit no repositório.`,
            `GitOps binding saved (${resolvedProvider}:${resolvedRepo}). Copy or export ${resolvedPath} and commit it to the repository.`
          )
          : wwText(
            `Pipeline vinculada em modo GitOps: ${resolvedProvider}:${resolvedRepo} · ${resolvedPath}.`,
            `Pipeline bound in GitOps mode: ${resolvedProvider}:${resolvedRepo} · ${resolvedPath}.`
          )))
      : wwText(
        "Modo Studio (origin=studio) ativado. Você já pode editar e salvar diretamente nesta console.",
        "Studio mode (origin=studio) enabled. You can now edit and save directly in this console."
      );
    announce(msg);
    state.focusId = draft.bindOrigin === "git"
      ? (draft.wallyJsonState === "missing" ? "copy-wally-json-callout" : "switch-origin-studio")
      : "save-pipeline";
    render();
  } catch (error) {
    draft.bindBusy = false;
    if (error && error.handledByAuthGate) return;
    state.formError = (error && error.message) || wwText("Falha ao atualizar vínculo da pipeline.", "Failed to update pipeline binding.");
    render();
  }
}

function forgeCatalogErrorText(provider, code, fallback) {
  const forgeLabel = providerNames[provider] || (provider === "github" ? "GitHub" : "GitLab");
  if (code === "CONNECTOR_NOT_CONFIGURED") return wwText(`Conector ${forgeLabel} aberto. Configure URL e token em Integrações.`, `${forgeLabel} connector is open. Configure the URL and token in Integrations.`);
  if (code === "TOKEN_SCOPE_INSUFFICIENT") {
    return provider === "github"
      ? wwText("O token GitHub precisa de permissão de leitura em repositórios (repo / Contents: Read) para listar projetos e ler o manifesto.", "The GitHub token needs repository read permission (repo / Contents: Read) to list repositories and read the manifest.")
      : wwText("O token GitLab não tem escopo read_api para listar repositórios.", "The GitLab token needs the read_api scope to list repositories.");
  }
  if (code === "SSRF_BLOCKED_HOST") return wwText(`A URL de ${forgeLabel} foi bloqueada pela política anti-SSRF.`, `The anti-SSRF policy blocked the ${forgeLabel} URL.`);
  if (code === "GITLAB_UNREACHABLE" || code === "GITHUB_UNREACHABLE") return wwText(`Não foi possível alcançar ${forgeLabel}. Verifique rede e credenciais do conector.`, `Could not reach ${forgeLabel}. Check network connectivity and connector credentials.`);
  if (code === "UNAUTHORIZED") return wwText("Sessão expirada. Entre de novo para ler o catálogo.", "Session expired. Sign in again to view the catalog.");
  return fallback || wwText(`Falha ao ler o catálogo ${forgeLabel}.`, `Failed to load the ${forgeLabel} catalog.`);
}

function gitlabCatalogErrorText(code, fallback) {
  const prov = (state.gitlabCatalog && state.gitlabCatalog.provider) || "gitlab";
  return forgeCatalogErrorText(prov, code, fallback);
}

function gitlabBadgeLabel(badge, filePath = ".wally.json") {
  if (badge === "present") return normalizeManifestFilePath(filePath);
  if (badge === "invalid") return wwText('Arquivo inválido', 'Invalid file');
  if (badge === "absent") return wwText('Sem arquivo', 'No file');
  if (badge === "loading") return wwText('Lendo…', 'Loading…');
  return wwText('Sem arquivo', 'No file');
}

function catalogListUrl(provider, params) {
  if (provider === "github") {
    return `/api/v1/integrations/github/repos?${params.toString()}`;
  }
  return `/api/v1/integrations/gitlab/projects?${params.toString()}`;
}

function catalogManifestUrl(provider, repo, filePath, ref) {
  const cleanPath = normalizeManifestFilePath(filePath);
  const query = `repo=${encodeURIComponent(repo)}&path=${encodeURIComponent(cleanPath)}&ref=${encodeURIComponent(ref)}`;
  if (provider === "github") {
    return `/api/v1/integrations/github/file?${query}`;
  }
  return `/api/v1/integrations/gitlab/blob?${query}`;
}

function normalizeCatalogRepoItem(item) {
  if (!item || typeof item !== "object") return null;
  const repoPath = String(item.path_with_namespace || item.full_name || item.repo || item.name || "").trim();
  if (!repoPath) return null;
  const defaultBranch = String(item.default_branch || "main").trim() || "main";
  return {
    ...item,
    path_with_namespace: repoPath,
    default_branch: defaultBranch
  };
}

function extractParsedBlobDocument(blob) {
  if (!blob || blob.present !== true || blob.error) return null;
  if (blob.parsed && typeof blob.parsed === "object") {
    const doc = unwrapWallyDocument(blob.parsed);
    if (hasNonEmptyPipelineStepsOrJobs(doc)) return doc;
  }
  const rawText = typeof blob.content === "string" ? blob.content : (typeof blob.raw === "string" ? blob.raw : "");
  if (rawText) {
    try {
      const doc = parseWallyJsonc(rawText);
      if (hasNonEmptyPipelineStepsOrJobs(doc)) return doc;
    } catch (_err) {
      return null;
    }
  }
  return null;
}

function gitlabCatalogModalHtml() {
  const cat = state.gitlabCatalog;
  if (!cat || !cat.open) return "";
  const activeProv = cat.provider === "github" ? "github" : "gitlab";
  const forgeLabel = providerNames[activeProv] || activeProv;
  const cleanFilePath = normalizeManifestFilePath(cat.filePath);

  const forgeTabs = CATALOG_PROVIDERS.map((prov) => {
    const available = catalogAvailableFor(prov);
    const isActive = activeProv === prov;
    const label = providerNames[prov] || prov;
    const logo = typeof forgeLogoSvg === "function" ? forgeLogoSvg(prov, 15) : "";
    return `<button type="button" class="forge-catalog-tab${isActive ? " is-active" : ""}" data-action="switch-catalog-provider" data-provider="${esc(prov)}" data-focus-id="catalog-tab-${esc(prov)}" aria-pressed="${isActive ? "true" : "false"}" ${(cat.busy || cat.blobBusy || !available) ? "disabled" : ""}>${logo}<span>${esc(label)}${available ? "" : ` ${wwText("(aberto)", "(open)")}`}</span></button>`;
  }).join("");

  const rows = (cat.items || []).map((item) => {
    const path = String(item.path_with_namespace || "");
    const badge = cat.badges[path] || "loading";
    return `<li>
      <button type="button" class="gitlab-repo-row" data-action="select-gitlab-repo" data-repo="${esc(path)}" data-branch="${esc(item.default_branch || "main")}" data-focus-id="gitlab-repo-${esc(path)}" ${cat.blobBusy ? "disabled" : ""}>
        <span class="gitlab-repo-path">${esc(path)}</span>
        <span class="gitlab-repo-branch">${esc(item.default_branch || "main")}</span>
        <span class="gitlab-repo-badge is-${esc(badge)}">${esc(gitlabBadgeLabel(badge, cleanFilePath))}</span>
      </button>
    </li>`;
  }).join("");

  let body = "";
  if (cat.busy) {
    body = `<p class="hint">${wwText(`Lendo repositórios de ${forgeLabel}…`, `Loading ${forgeLabel} repositories…`)}</p>`;
  } else if (cat.error) {
    body = `<p class="banner" role="alert">${esc(cat.error)}</p>`;
  } else if (!rows) {
    body = `<p class="empty">${wwText('Nenhum repositório visível para este token.', 'No repositories are visible with this token.')}</p>`;
  } else {
    body = `<ul class="gitlab-repo-list">${rows}</ul>`;
  }

  const prevDisabled = cat.busy || cat.page <= 1 ? "disabled" : "";
  const nextDisabled = cat.busy || !cat.nextPage ? "disabled" : "";

  return `<div class="modal-backdrop" data-action="backdrop-close-gitlab-catalog">
    <div id="gitlab-catalog-modal" class="modal-card gitlab-catalog-card" role="dialog" aria-modal="true" aria-labelledby="gitlab-catalog-title">
      <header class="modal-head">
        <h2 id="gitlab-catalog-title">${wwText(`Catálogo de Repositórios · ${forgeLabel}`, `Repository Catalog · ${forgeLabel}`)}</h2>
        <button type="button" class="quiet" data-action="close-gitlab-catalog" data-focus-id="close-gitlab-catalog" ${cat.blobBusy ? "disabled" : ""}>${wwText('Fechar', 'Close')}</button>
      </header>
      <div class="modal-body">
        <div class="forge-catalog-tabs" role="group" aria-label="${wwText("Escolher forja SCM", "Choose SCM forge")}">
          ${forgeTabs}
        </div>
        <div class="catalog-controls-grid">
          <label for="gitlab-catalog-search">${wwText('Filtrar repositórios', 'Filter repositories')}
            <input id="gitlab-catalog-search" type="search" maxlength="120" placeholder="${wwText('opcional: portal, wally…', 'optional: portal, wally…')}" value="${esc(cat.search)}" autocomplete="off" ${cat.busy || cat.blobBusy ? "disabled" : ""} />
          </label>
          <label for="gitlab-catalog-filepath">${wwText("Caminho do manifesto (.wally.json ou monorepo)", "Manifest path (.wally.json or monorepo)")}
            <div class="catalog-filepath-row">
              <input id="gitlab-catalog-filepath" type="text" maxlength="240" placeholder=".wally.json (${wwText("ex.:", "e.g.")} apps/api/.wally.json)" value="${esc(cat.filePath || ".wally.json")}" autocomplete="off" spellcheck="false" ${cat.busy || cat.blobBusy ? "disabled" : ""} />
              <button type="button" class="secondary" data-action="reload-catalog-badges" data-focus-id="reload-catalog-badges" ${cat.busy || cat.blobBusy ? "disabled" : ""}>${wwText("Inspecionar", "Inspect")}</button>
            </div>
          </label>
        </div>
        <p class="hint">${wwText('Suporta monorepos (ex.: <code>apps/api/.wally.json</code>) e JSONC com comentários e <code>$schema</code>. Pressione Enter no filtro para buscar.', 'Supports monorepos (e.g. <code>apps/api/.wally.json</code>) and JSONC with comments and <code>$schema</code>. Press Enter in the filter to search.')}</p>
        ${body}
        <div class="gitlab-catalog-pager">
          <button type="button" class="secondary" data-action="gitlab-catalog-prev" data-focus-id="gitlab-catalog-prev" ${prevDisabled}>${wwText('Anterior', 'Previous')}</button>
          <span>${wwText('Página', 'Page')} ${esc(cat.page)}${cat.totalPages ? ` ${wwText('de', 'of')} ${esc(cat.totalPages)}` : ""}${cat.total ? ` · ${esc(cat.total)} ${Number(cat.total) === 1 ? wwText('repositório', 'repository') : wwText('repositórios', 'repositories')}` : ""}</span>
          <button type="button" class="secondary" data-action="gitlab-catalog-next" data-focus-id="gitlab-catalog-next" ${nextDisabled}>${wwText('Próxima', 'Next')}</button>
        </div>
        <p class="hint">${wwText('Selecionar liga o rascunho ao repositório, define o file_path e preenche o SCM. Não dispara run, não aprova gate e não grava no Git.', 'Selecting a repository links it to the draft, sets file_path and fills in the SCM fields. It does not start a run, approve a gate or write to Git.')}</p>
      </div>
      <footer class="modal-foot">
        <button type="button" class="secondary" data-action="close-gitlab-catalog">${wwText('Cancelar', 'Cancel')}</button>
      </footer>
    </div>
  </div>`;
}

function openGitlabCatalog(returnFocusId = "open-gitlab-catalog", preferredProvider = "") {
  const available = configuredCatalogProviders();
  if (!available.length) {
    announce(wwText('GitLab e GitHub estão abertos. Configure um conector em Integrações.', 'GitLab and GitHub are open. Configure a connector in Integrations.'));
    return;
  }
  const chosen = (preferredProvider && available.includes(preferredProvider))
    ? preferredProvider
    : (draft.bindProvider && available.includes(draft.bindProvider) ? draft.bindProvider : available[0]);
  state.gitlabCatalog.open = true;
  state.gitlabCatalog.provider = chosen;
  state.gitlabCatalog.filePath = normalizeManifestFilePath(draft.bindFilePath || state.gitlabCatalog.filePath || ".wally.json");
  state.gitlabCatalog.returnFocusId = returnFocusId;
  state.gitlabCatalog.search = "";
  state.gitlabCatalog.error = "";
  state.gitlabCatalog.errorCode = "";
  state.focusId = "gitlab-catalog-search";
  render();
  loadGitlabCatalog(1);
}

function switchCatalogProvider(nextProvider) {
  const cat = state.gitlabCatalog;
  if (!cat || !cat.open || cat.busy || cat.blobBusy) return;
  if (!catalogAvailableFor(nextProvider) || cat.provider === nextProvider) return;
  const pathEl = document.getElementById("gitlab-catalog-filepath");
  if (pathEl) cat.filePath = normalizeManifestFilePath(pathEl.value);
  cat.provider = nextProvider;
  cat.search = "";
  cat.error = "";
  cat.errorCode = "";
  state.focusId = `catalog-tab-${nextProvider}`;
  loadGitlabCatalog(1);
}

function closeGitlabCatalog() {
  if (!state.gitlabCatalog.open) return;
  const fallbackFocus = String(draft.bindProvider || "").trim() ? "open-bind-catalog" : "studio-bind-provider";
  const back = state.gitlabCatalog.returnFocusId || fallbackFocus;
  state.gitlabCatalog.open = false;
  state.gitlabCatalog.busy = false;
  state.gitlabCatalog.blobBusy = false;
  state.focusId = back;
  render();
}

async function loadGitlabCatalog(page) {
  const cat = state.gitlabCatalog;
  const activeProv = cat.provider === "github" ? "github" : "gitlab";
  cat.provider = activeProv;
  cat.busy = true;
  cat.error = "";
  cat.errorCode = "";
  cat.page = page;
  render();
  try {
    const params = new URLSearchParams();
    if (cat.search) params.set("search", cat.search);
    params.set("page", String(page));
    params.set("per_page", "20");
    const payload = await api(catalogListUrl(activeProv, params));
    const rawItems = Array.isArray(payload && payload.data)
      ? payload.data
      : (Array.isArray(payload) ? payload : []);
    cat.items = rawItems.map(normalizeCatalogRepoItem).filter(Boolean);
    cat.nextPage = payload && payload.next_page ? payload.next_page : null;
    cat.totalPages = payload && payload.total_pages ? payload.total_pages : null;
    cat.total = payload && payload.total ? payload.total : null;
    cat.page = payload && payload.page ? payload.page : page;
    cat.badges = {};
    cat.busy = false;
    state.focusId = cat.items.length ? `gitlab-repo-${cat.items[0].path_with_namespace}` : "gitlab-catalog-search";
    render();
    inspectGitlabCatalogBadges();
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    cat.busy = false;
    cat.items = [];
    cat.nextPage = null;
    cat.totalPages = null;
    cat.total = null;
    cat.errorCode = (error && error.code) || "";
    cat.error = forgeCatalogErrorText(activeProv, cat.errorCode, error && error.message);
    render();
  }
}

async function inspectGitlabCatalogBadges() {
  const cat = state.gitlabCatalog;
  const activeProv = cat.provider === "github" ? "github" : "gitlab";
  const cleanFilePath = normalizeManifestFilePath(cat.filePath);
  cat.filePath = cleanFilePath;
  cat.badges = {};
  if (state.gitlabCatalog.open) render();
  const items = cat.items.slice();
  for (const item of items) {
    if (!state.gitlabCatalog.open || cat.provider !== activeProv || normalizeManifestFilePath(cat.filePath) !== cleanFilePath) return;
    const path = String(item.path_with_namespace || "");
    const ref = String(item.default_branch || "main");
    if (!path) continue;
    try {
      const blob = await api(catalogManifestUrl(activeProv, path, cleanFilePath, ref));
      if (!blob || blob.present !== true) cat.badges[path] = "absent";
      else if (extractParsedBlobDocument(blob)) cat.badges[path] = "present";
      else cat.badges[path] = "invalid";
    } catch (_err) {
      cat.badges[path] = "invalid";
    }
    if (state.gitlabCatalog.open) render();
  }
}

function applyForgeSourceToSteps(provider, repo, revision) {
  draft.steps.forEach((step) => {
    step.provider = provider;
    step.repo = repo;
    step.revision = revision;
  });
}

async function selectGitlabRepo(repo, defaultBranch) {
  const path = String(repo || "").trim();
  const revision = String(defaultBranch || "main").trim() || "main";
  if (!path) return;
  const cat = state.gitlabCatalog;
  const activeProv = cat.provider === "github" ? "github" : "gitlab";
  const pathInput = document.getElementById("gitlab-catalog-filepath");
  if (pathInput) cat.filePath = pathInput.value;
  const cleanFilePath = normalizeManifestFilePath(cat.filePath);
  cat.filePath = cleanFilePath;
  cat.blobBusy = true;
  cat.error = "";
  render();
  try {
    const blob = await api(catalogManifestUrl(activeProv, path, cleanFilePath, revision));
    draft.bindProvider = activeProv;
    draft.bindRepo = path;
    draft.bindFilePath = cleanFilePath;
    draft.bindRevision = revision;
    state.webhookProvider = activeProv;
    const parsedDoc = extractParsedBlobDocument(blob);
    if (parsedDoc) {
      writeDoc(parsedDoc, false);
      applyForgeSourceToSteps(activeProv, path, revision);
      draft.wallyJsonState = "present";
      announce(wwText(`Repositório ${path} ligado. DAG carregado de ${cleanFilePath}.`, `Repository ${path} linked. DAG loaded from ${cleanFilePath}.`));
    } else if (blob && blob.present === true) {
      applyForgeSourceToSteps(activeProv, path, revision);
      draft.wallyJsonState = "invalid";
      announce(wwText(`Repositório ${path} ligado. ${cleanFilePath} inválido; o grafo atual foi mantido.`, `Repository ${path} linked. Invalid ${cleanFilePath}; the current graph was kept.`));
    } else {
      applyForgeSourceToSteps(activeProv, path, revision);
      draft.wallyJsonState = "absent";
      announce(wwText(`Repositório ${path} ligado. Sem ${cleanFilePath}; o grafo atual foi mantido.`, `Repository ${path} linked. No ${cleanFilePath} found; the current graph was kept.`));
    }
    if (!draft.name) {
      const suffix = cleanFilePath !== ".wally.json"
        ? `-${cleanFilePath.replace(/\/?\.wally\.json$/i, "").replace(/[^a-zA-Z0-9_-]+/g, "-")}`
        : "";
      draft.name = `${path.split("/").pop() || path}${suffix}`.slice(0, 80);
    }
    draft.dirty = true;
    draft.text = serializeStudioEditorJson(readDoc());
    cat.blobBusy = false;
    cat.open = false;
    state.focusId = "save-pipeline";
    render();
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    cat.blobBusy = false;
    cat.errorCode = (error && error.code) || "";
    cat.error = forgeCatalogErrorText(activeProv, cat.errorCode, error && error.message);
    render();
  }
}

function triggerModalHtml() {
  const tm = state.triggerModal;
  if (!tm || !tm.open) return "";
  const branches = orderedTriggerBranches(tm.branches);
  const selected = tm.customRevision ? "" : (branches.includes(tm.revision) ? tm.revision : "main");
  const options = branches.map((branch) => (
    `<option value="${esc(branch)}"${branch === selected ? " selected" : ""}>${esc(branch)}</option>`
  )).join("");
  const refsHint = tm.refsBusy
    ? wwText("Lendo branches do repositório…", "Reading repository branches…")
    : (tm.refsError
      ? tm.refsError
      : wwText(`${branches.length} branch${branches.length === 1 ? "" : "es"} lida${branches.length === 1 ? "" : "s"} do repositório.`, `${branches.length} branch${branches.length === 1 ? "" : "es"} read from the repository.`));
  return `<div class="modal-backdrop" data-action="backdrop-close-trigger">
    <div id="trigger-modal" class="modal-card" role="dialog" aria-modal="true" aria-labelledby="trigger-modal-title">
      <header class="modal-head">
        <h2 id="trigger-modal-title">${wwText("Disparar", "Trigger")} pipeline · ${esc(tm.pipelineName)}</h2>
        <button type="button" class="quiet" data-action="close-trigger-modal" data-focus-id="close-trigger-modal" ${tm.busy ? "disabled" : ""}>${wwText("Fechar", "Close")}</button>
      </header>
      <form id="trigger-modal-form" novalidate>
        <div class="modal-body">
          ${tm.error ? `<p class="banner" role="alert">${esc(tm.error)}</p>` : ""}
          <label for="trigger-branch">Branch
            <select id="trigger-branch" ${tm.busy || tm.customRevision ? "disabled" : ""}>
              ${options}
            </select>
          </label>
          <p class="hint">${esc(refsHint)}</p>
          <label class="check-inline" for="trigger-custom-rev">
            <input id="trigger-custom-rev" type="checkbox" ${tm.customRevision ? "checked" : ""} ${tm.busy ? "disabled" : ""} />
            ${wwText("Usar SHA, tag ou outra revisão", "Use a SHA, tag or another revision")}
          </label>
          ${tm.customRevision ? `<label for="trigger-revision">${wwText("SHA / tag / revisão", "SHA / tag / revision")}
            <input id="trigger-revision" type="text" maxlength="160" placeholder="${wwText("ex.: release/1.0 ou SHA do commit", "e.g. release/1.0 or commit SHA")}" value="${esc(tm.revision)}" autocomplete="off" spellcheck="false" ${tm.busy ? "disabled" : ""} />
          </label>` : ""}
          ${triggerParametersHtml(tm)}
          <label for="trigger-env">${wwText("Variáveis de execução (KEY=VALUE, 1 por linha)", "Run variables (KEY=VALUE, 1 per line)")}
            <textarea id="trigger-env" placeholder="${wwText("AMBIENTE=homologacao", "ENVIRONMENT=staging")}&#10;FEATURE_FLAG=true" spellcheck="false" ${tm.busy ? "disabled" : ""}>${esc(tm.envText)}</textarea>
          </label>
          <p class="hint">${wwText("Segredos do Cofre AES-256-GCM (<code>&#36;{NOME}</code>) têm precedência sobre variáveis de disparo manual e permanecem redatados nos logs.", "AES-256-GCM vault secrets (<code>&#36;{NAME}</code>) take precedence over manual trigger variables and stay redacted in logs.")}</p>
        </div>
        <footer class="modal-foot">
          <button type="button" class="secondary" data-action="close-trigger-modal" ${tm.busy ? "disabled" : ""}>${wwText("Cancelar", "Cancel")}</button>
          <button type="submit" class="primary" data-focus-id="submit-trigger-modal" ${tm.busy ? "disabled" : ""}>${tm.busy ? wwText("Disparando...", "Triggering...") : wwText("Disparar execução", "Trigger run")}</button>
        </footer>
      </form>
    </div>
  </div>`;
}

async function submitTriggerModal(event) {
  event.preventDefault();
  const tm = state.triggerModal;
  if (!tm || !tm.open || !tm.pipelineId || tm.busy) return;
  const branchEl = document.getElementById("trigger-branch");
  const revEl = document.getElementById("trigger-revision");
  const envEl = document.getElementById("trigger-env");
  if (tm.customRevision && revEl) tm.revision = revEl.value;
  else if (branchEl) tm.revision = branchEl.value || "main";
  if (envEl) tm.envText = envEl.value;

  const parsed = parseTriggerEnvText(tm.envText);
  if (!parsed.ok) {
    tm.error = parsed.error;
    state.focusId = "trigger-env";
    render();
    return;
  }

  const cleanRev = String(tm.revision || "").trim();
  const payload = { kind: "manual" };
  if (cleanRev) payload.revision = cleanRev;
  if (Object.keys(parsed.env).length > 0) payload.env = parsed.env;
  const typed = collectTriggerParameters(tm);
  if (Array.isArray(tm.parameters) && tm.parameters.length > 0) payload.parameters = typed;

  tm.busy = true;
  tm.error = "";
  render();

  try {
    const created = await api(`/api/v1/pipelines/${encodeURIComponent(tm.pipelineId)}/triggers`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(payload)
    });
    state.triggerModal = { ...tm, open: false, busy: false, error: "" };
    if (created && created.id) {
      state.selected = {
        pipelineId: tm.pipelineId,
        triggerId: created.id,
        jobId: null,
        stepKey: null
      };
      state.scrollDetail = true;
    }
    announce(wwText(`Disparo parametrizado de ${tm.pipelineName} criado.`, `Parameterized run of ${tm.pipelineName} created.`));
    const createdHash = jobsRunHref(created.id);
    if (location.hash !== createdHash) {
      location.hash = createdHash;
    }
    await refresh();
  } catch (error) {
    tm.busy = false;
    if (error && error.handledByAuthGate) return;
    tm.error = error.message || wwText("Falha ao disparar pipeline.", "Failed to trigger the pipeline.");
    render();
  }
}

function buildCleanWallyJsonPayload(opts = { style: "jobs" }) {
  const area = document.getElementById("pipeline-json");
  let sourceDoc = null;
  if (state.studioMode === "json" && area && area.value.trim()) {
    try {
      const parsed = parseWallyJsonc(area.value);
      if (hasPipelineStepsOrJobsField(parsed)) {
        writeDoc(parsed, true);
        sourceDoc = parsed;
      }
    } catch (_err) {
      // Export last valid draft state if JSON textarea currently has syntax error
    }
  }
  const style = opts && opts.style === "steps" ? "steps" : "jobs";
  const baseDoc = sourceDoc || readDoc();
  const cleanDoc = formatCleanWallyDoc(
    { ...baseDoc, name: String(baseDoc.name || "").trim() || "pipeline" },
    { style }
  );
  const slug = String(cleanDoc.name || "pipeline")
    .toLowerCase()
    .replace(/[^a-z0-9_-]+/g, "-")
    .replace(/^-+|-+$/g, "") || "pipeline";
  const fileName = `${slug}.wally.json`;
  const jsonText = `${JSON.stringify(cleanDoc, null, 2)}\n`;
  return { cleanDoc, fileName, jsonText };
}

function formatStudioWallyJsonClean() {
  const area = document.getElementById("pipeline-json");
  const errorEl = document.getElementById("json-error");
  let sourceDoc = null;
  if (area && typeof area.value === "string" && area.value.trim()) {
    try {
      const parsed = parseWallyJsonc(area.value);
      if (!hasPipelineStepsOrJobsField(parsed)) {
        throw new Error("MISSING_STEPS_OR_JOBS");
      }
      writeDoc(parsed, true);
      sourceDoc = parsed;
    } catch (failure) {
      if (area) area.setAttribute("aria-invalid", "true");
      if (errorEl) {
        errorEl.textContent = failure && failure.message === "MISSING_STEPS_OR_JOBS"
          ? wwText("O documento precisa declarar jobs (mapa) ou steps (lista).", "The document must declare jobs (map) or steps (list).")
          : wwText("JSON/JSONC inválido — corrija a sintaxe antes de simplificar.", "Invalid JSON/JSONC — fix syntax before simplifying.");
      }
      announce(wwText(
        "Corrija o erro de sintaxe JSON/JSONC antes de simplificar o documento.",
        "Fix the JSON/JSONC syntax error before simplifying the document."
      ));
      return false;
    }
  }
  const targetDoc = sourceDoc || readDoc();
  const cleanDoc = formatCleanWallyDoc(targetDoc, { style: "jobs" });
  draft.jsonStyle = "jobs";
  draft.text = JSON.stringify(cleanDoc, null, 2);
  draft.dirty = true;
  if (area) {
    area.value = draft.text;
    area.setAttribute("aria-invalid", "false");
  }
  if (errorEl) errorEl.textContent = "";
  const normalizedDoc = readDoc();
  const board = document.getElementById("board");
  if (board) board.innerHTML = boardNodes();
  const stages = document.getElementById("stage-overview");
  if (stages) stages.innerHTML = stageOverviewHtml(normalizedDoc);
  const edges = document.getElementById("board-edges");
  if (edges) edges.innerHTML = boardEdgesHtml(normalizedDoc);
  const inspectorSlot = document.getElementById("step-inspector-slot");
  if (inspectorSlot) inspectorSlot.innerHTML = stepInspectorHtml();
  const jsonStatusEl = document.getElementById("json-valid-pill");
  if (jsonStatusEl) {
    const { cols, hasCycle } = analyzeDag(normalizedDoc.steps);
    jsonStatusEl.textContent = hasCycle
      ? wwText("Ciclo detectado nas dependências", "Cycle detected in dependencies")
      : `${wwText("JSON válido ·", "Valid JSON ·")} ${normalizedDoc.steps.length} steps · ${cols.length} ${wwText("estágios", "stages")}`;
    jsonStatusEl.classList.toggle("is-bad", hasCycle);
  }
  announce(wwText(
    "JSON simplificado para o padrão jobs sem campos nulos ou valores padrão redundantes.",
    "JSON simplified to the jobs standard without null fields or redundant defaults."
  ));
  return true;
}

function exportWallyJson() {
  const { fileName, jsonText } = buildCleanWallyJsonPayload();
  const blob = new Blob([jsonText], { type: "application/json;charset=utf-8" });
  const url = URL.createObjectURL(blob);
  const link = document.createElement("a");
  link.href = url;
  link.download = fileName;
  document.body.appendChild(link);
  link.click();
  link.remove();
  window.setTimeout(() => URL.revokeObjectURL(url), 1000);
  announce(wwText(`Definição exportada como ${fileName}.`, `Definition exported as ${fileName}.`));
}

async function copyWallyJsonToClipboard() {
  const { jsonText } = buildCleanWallyJsonPayload();
  const targetPath = normalizeManifestFilePath(draft.bindFilePath);
  await copyTextToClipboard(jsonText);
  state.copiedWallyJson = true;
  document.querySelectorAll('[data-action="copy-wally-json"]').forEach((btn) => {
    btn.textContent = copyWallyJsonButtonLabel(btn, true);
  });
  announce(
    wwText(
      `Definição ${targetPath} copiada para a área de transferência.`,
      `Definition ${targetPath} copied to clipboard.`
    )
  );
  window.setTimeout(() => {
    if (state.copiedWallyJson) {
      state.copiedWallyJson = false;
      document.querySelectorAll('[data-action="copy-wally-json"]').forEach((btn) => {
        btn.textContent = copyWallyJsonButtonLabel(btn, false);
      });
    }
  }, 1600);
}

async function handleImportWallyJsonFile(file) {
  if (!file) return;
  try {
    const rawText = await file.text();
    const candidate = parseWallyJsonc(rawText);
    const hasSteps = Boolean(candidate && typeof candidate === "object" && Array.isArray(candidate.steps) && candidate.steps.length > 0);
    const hasJobs = Boolean(candidate && typeof candidate === "object" && candidate.jobs && typeof candidate.jobs === "object" && !Array.isArray(candidate.jobs) && Object.keys(candidate.jobs).length > 0);
    if (!hasSteps && !hasJobs) {
      throw new Error(wwText(
        "O arquivo precisa conter um objeto JSON/JSONC com jobs (mapa não vazio) ou steps (lista não vazia).",
        "The file must contain a JSON/JSONC object with non-empty jobs (map) or steps (list)."
      ));
    }
    writeDoc(candidate, false);
    draft.dirty = true;
    state.formError = "";
    state.studioStepIndex = 0;
    state.inspectorOpen = true;
    state.focusId = "pipeline-name";
    announce(wwText(`Arquivo ${file.name} importado no Studio (${draft.steps.length} steps).`, `File ${file.name} imported into Studio (${draft.steps.length} steps).`));
    render();
  } catch (error) {
    state.formError = error instanceof SyntaxError
      ? wwText(`Arquivo ${file.name} contém JSON/JSONC inválido.`, `File ${file.name} contains invalid JSON/JSONC.`)
      : (error.message || wwText("Falha ao importar definição .wally.json.", "Failed to import the .wally.json definition."));
    render();
  }
}

async function submitGateDecision(jobId, decision) {
  const cleanId = String(jobId || "").trim();
  if (!cleanId || state.gateDraft.busyJobId) return;
  const isReject = decision === "reject";
  const actorEl = document.getElementById("gate-actor");
  const noteEl = document.getElementById("gate-note");
  if (actorEl) state.gateDraft.actor = actorEl.value;
  if (noteEl) state.gateDraft.note = noteEl.value;

  const cleanActor = String(state.gateDraft.actor || "").trim();
  const cleanNote = String(state.gateDraft.note || "").trim();
  saveGateActor(cleanActor);

  state.gateDraft.busyJobId = cleanId;
  state.error = "";
  render();

  try {
    const endpoint = isReject ? "reject" : "approve";
    const body = {};
    if (cleanActor) body.actor = cleanActor;
    if (cleanNote) body.note = cleanNote;
    await api(`/api/v1/jobs/${encodeURIComponent(cleanId)}/${endpoint}`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(body)
    });
    state.gateDraft.note = "";
    state.gateDraft.busyJobId = "";
    announce(isReject ? wwText("Gate rejeitado com registro de auditoria.", "Gate rejected with an audit record.") : wwText("Gate aprovado com registro de auditoria.", "Gate approved with an audit record."));
    await refresh();
  } catch (error) {
    state.gateDraft.busyJobId = "";
    if (error && error.handledByAuthGate) return;
    state.error = error.message || wwText("Falha ao registrar decisão do gate.", "Failed to record the gate decision.");
    render();
  }
}

let docsCatalogBgLoading = false;

async function ensureDocsCatalog() {
  if (state.docsCatalog || state.docsLoading || docsCatalogBgLoading || isDemoHash()) return;
  docsCatalogBgLoading = true;
  try {
    const catalog = await api(wwDocsPath("/api/v1/docs"));
    if (catalog && Array.isArray(catalog.articles)) {
      state.docsCatalog = catalog;
      if (state.cmdkOpen) updateCmdkListDom();
    }
  } catch (_err) {
    // Non-fatal background catalog prefetch for Ctrl+K
  } finally {
    docsCatalogBgLoading = false;
  }
}

function buildCmdkItems() {
  const rawQ = String(state.cmdkQuery || "").trim().toLowerCase();
  const tokens = rawQ ? rawQ.split(/\s+/).filter(Boolean) : [];
  const matches = (haystack) => {
    if (!tokens.length) return true;
    const h = String(haystack || "").toLowerCase();
    return tokens.every((tok) => h.includes(tok));
  };

  const caps = effectiveAuthCapabilities(state.authSession);
  const results = [];
  const stationEntries = [
    { title: wwText("Início", "Home"), sub: wwText("Painel operacional, KPIs e latência por dia UTC", "Operations dashboard, KPIs and latency by UTC day"), badge: wwText("Estação", "Station"), kind: "href", href: "#/inicio", kw: "dashboard home metricas" },
    { title: wwText("Pipelines", "Pipelines"), sub: wwText("Catálogo de pipelines, topologia DAG e agendas", "Pipeline catalog, DAG topology and schedules"), badge: wwText("Estação", "Station"), kind: "href", href: "#/pipelines", kw: "lista catalogo cron" },
    { title: wwText("Nova pipeline", "New pipeline"), sub: wwText("Abrir Studio visual, dividido ou JSON (.wally.json)", "Open visual, split or JSON Studio (.wally.json)"), badge: "Studio", kind: "href", href: "#/pipelines/new", kw: "criar adicionar dag json runs_on" },
    { title: wwText("Extensões de CI/CD (Plugin SDK v1)", "CI/CD Extensions (Plugin SDK v1)"), sub: wwText("Catálogo nativo e pacotes isolados (.tgz) para execuções, pipelines e telemetria — desabilitados por padrão", "Bundled catalog and isolated packages (.tgz) for runs, pipelines and telemetry — disabled by default"), badge: "Plugins", kind: "href", href: "#/plugins", kw: "plugins extensoes cicd sdk tgz catalogo dora finops artifacts inspector sandboxed" },
    { title: wwText("MCP & IA — Control Plane DevSecOps", "MCP & AI — DevSecOps Control Plane"), sub: wwText("Governança WALLY_MCP_MODE (full/author_only/read_only), sonda JSON-RPC 2.0, 14 tools e IDEs", "WALLY_MCP_MODE governance (full/author_only/read_only), JSON-RPC 2.0 probe, 14 tools and IDEs"), badge: wwText("MCP & IA", "MCP & AI"), kind: "href", href: "#/mcp", kw: "mcp model context protocol ia ai wally_mcp_mode full author_only read_only 14 tools claude cursor vscode antigravity json-rpc stdio" },
    { title: wwText("Modelos de Pipeline (.wally.json — EKS, AKS, SecOps, Node, Rust, Go)", "Pipeline Templates (.wally.json — EKS, AKS, SecOps, Node, Rust, Go)"), sub: wwText("Carregar modelos prontos no Studio ou instanciar pipeline em 1 clique", "Load ready-made templates in Studio or instantiate a pipeline in 1 click"), badge: wwText("Modelos", "Templates"), kind: "marketplace-hub", hubTab: "marketplace", kw: "marketplace modelos templates blueprints eks aks kubernetes secops cve trivy node rust go" },
    { title: wwText("Step Actions do DAG (uses: nome@versao)", "DAG Step Actions (uses: name@version)"), sub: wwText("Catálogo de actions de step com inputs tipados e isolamento WALLY_INPUT_*", "Step actions catalog with typed inputs and WALLY_INPUT_* isolation"), badge: "Actions", kind: "marketplace-hub", hubTab: "plugins", kw: "actions step uses with template wally_input zero shell injection" },
    { title: wwText("Execuções", "Runs"), sub: wwText("Grafos de disparo, Waterfall proporcional e terminal ANSI", "Run graphs, proportional waterfall and ANSI terminal"), badge: wwText("Estação", "Station"), kind: "href", href: "#/jobs", kw: "logs runs jobs waterfall artefatos" },
    { title: wwText("Frota de Runners & Fila", "Runner fleet & queue"), sub: wwText("Runners locais e remotos, slots escopados, tags runs_on e fila ETS/DETS", "Local and remote runners, scoped slots, runs_on tags and ETS/DETS queue"), badge: wwText("Estação", "Station"), kind: "href", href: "#/queue", kw: "runners frota slots concorrencia fila runs_on drenar" },
    { title: wwText("Conectar Novo Runner", "Connect new runner"), sub: wwText("Emitir token único wally_rnr_* e comando de conexão para runner remoto", "Issue a one-time wally_rnr_* token and connect command for a remote runner"), badge: "Runner", kind: "connect-runner", kw: "novo runner conectar remoto token tags runs_on" },
    { title: wwText("Integrações & Cofre", "Integrations & vault"), sub: wwText("Conectores GitHub, GitLab, Azure DevOps, Bitbucket, IAM e Headless S2S", "GitHub, GitLab, Azure DevOps, Bitbucket, IAM and Headless S2S connectors"), badge: wwText("Cofre", "Vault"), kind: "href", href: "#/integracoes", kw: "scm webhooks tokens pat iam headless" },
    { title: wwText("Auditoria", "Audit"), sub: wwText("Trilha somente leitura de mudanças de pipeline, bind, cofre e notificações", "Read-only trail of pipeline, bind, vault and notification changes"), badge: wwText("Estação", "Station"), kind: "href", href: "#/audit", kw: "audit log trilha ator hash" },
    { title: wwText("Segredos de Step", "Step secrets"), sub: wwText("Gerenciar segredos write-only com escopo por pipeline e branch", "Manage write-only secrets scoped by pipeline and branch"), badge: wwText("Cofre", "Vault"), kind: "vault-secrets", kw: "secrets variaveis escopo aes" },
    { title: wwText("Alertas Outbound", "Outbound alerts"), sub: wwText("Configurar webhooks Discord, Slack ou JSON HMAC-SHA256 no Cofre", "Configure Discord, Slack or JSON HMAC-SHA256 webhooks in the vault"), badge: wwText("Cofre", "Vault"), kind: "vault-notifications", kw: "alertas notificacoes discord slack webhook hmac outbound" },
    { title: wwText("Armazenamento em Camadas & Histórico Frio", "Tiered storage & cold history"), sub: wwText("Externalizar logs .log.gz, pacotes .jsonl.gz e proteger o limite de 2 GiB do DETS", "Externalize .log.gz logs, .jsonl.gz packages and protect the 2 GiB DETS limit"), badge: "Storage", kind: "vault-storage", kw: "tiered storage dets s3 log.gz jsonl.gz compactar historico frio escala" },
    { title: wwText("Provedor IAM Plugável", "Pluggable IAM provider"), sub: wwText("Configurar Token Local, Salus IAM PQC ou OIDC / JWKS Genérico", "Configure local token, Salus IAM PQC or generic OIDC / JWKS"), badge: "IAM", kind: "iam-provider", kw: "iam oidc jwks salus keycloak entra okta bearer login provedor" },
    { title: wwText("Contrato OpenAPI 3.1", "OpenAPI 3.1 contract"), sub: wwText("Abrir especificação /api/v1/openapi.json (modo Headless / ADP)", "Open the /api/v1/openapi.json spec (Headless / ADP mode)"), badge: "OpenAPI", kind: "openapi-spec", kw: "openapi swagger json headless wally_serve_ui adp rest" },
    { title: "Manager", sub: wwText("Governança de identidade, tema, idioma, busca, sessões, tokens S2S e sondas IAM", "Identity governance, theme, language, search, sessions, S2S tokens and IAM probes"), badge: "Manager", kind: "href", href: "#/auth", kw: "manager auth login usuario usuarios permissoes rbac zanzibar token salus iam pqc ed25519 ml-dsa-65 oidc jwks introspect revoke tema idioma language claro escuro busca" },
    ...(caps.users_crud ? [{ title: wwText("Novo Usuário (Manager)", "New user (Manager)"), sub: wwText("Criar conta Salus IAM com papel RBAC e permissões granulares", "Create a Salus IAM account with an RBAC role and granular permissions"), badge: "Manager", kind: "manager-new-user", kw: "novo usuario criar conta permissao admin operador leitor rbac" }] : []),
    ...(caps.probes ? [{ title: wwText("Diagnosticar Conectividade IAM", "Diagnose IAM connectivity"), sub: wwText("Executar sondas HTTP/OIDC/JWKS contra o provedor IAM ativo", "Run HTTP/OIDC/JWKS probes against the active IAM provider"), badge: wwText("Sonda", "Probe"), kind: "salus-probe", kw: "conectividade salus oidc health ready jwks s2s latencia" }] : []),
    { title: wwText("Documentação", "Documentation"), sub: wwText("Guias técnicos, arquitetura OTP e diagramas Mermaid", "Technical guides, OTP architecture and Mermaid diagrams"), badge: "Docs", kind: "href", href: "#/docs", kw: "manual ajuda guias" },
    { title: currentTheme() === "dark" ? wwText("Mudar para Tema Claro", "Switch to light theme") : wwText("Mudar para Tema Escuro", "Switch to dark theme"), sub: wwText("Alternar paleta harmônica Claro / Escuro sem recarregar", "Switch the light / dark palette without reloading"), badge: wwText("Tema", "Theme"), kind: "theme", kw: "aparencia dark light modo claro escuro" }
  ];

  stationEntries.forEach((st) => {
    if (matches(`${st.title} ${st.sub} ${st.kw}`)) {
      results.push({ group: wwText("Estações & Ações", "Stations & actions"), ...st });
    }
  });

  const pipeLimit = tokens.length ? 20 : 6;
  let pipeAdded = 0;
  for (const pipe of (state.pipelines || [])) {
    if (pipeAdded >= pipeLimit) break;
    const stepKeys = (pipe.steps || []).map((s) => `${s.key || ""} ${s.name || ""}`).join(" ");
    if (matches(`${pipe.name} ${pipe.id} ${stepKeys} pipeline`)) {
      results.push({
        group: "Pipelines",
        title: pipe.name || pipe.id,
        sub: `${(pipe.steps || []).length} steps · ${wwText("Abrir no Studio", "Open in Studio")}`,
        badge: wwText("Editar", "Edit"),
        kind: "href",
        href: editHref(pipe.id)
      });
      results.push({
        group: "Pipelines",
        title: `${wwText("Disparar", "Trigger")} ${pipe.name || pipe.id}…`,
        sub: wwText("Disparo manual parametrizado (branch / tag / env)", "Parameterized manual trigger (branch / tag / env)"),
        badge: wwText("Disparar", "Trigger"),
        kind: "trigger",
        pipelineId: pipe.id
      });
      pipeAdded += 1;
    }
  }

  const runLimit = tokens.length ? 14 : 5;
  let runAdded = 0;
  for (const run of viewRuns().slice(0, 24)) {
    if (runAdded >= runLimit) break;
    const rName = run.pipeline_name || run.pipeline_id || run.id;
    const stText = statusLabel[run.status] || run.status || "";
    if (matches(`${rName} ${run.id} ${stText} ${run.kind || ""}`)) {
      results.push({
        group: wwText("Execuções recentes", "Recent runs"),
        title: `${rName} · ${stText}`,
        sub: `Trigger ${run.id} · ${wwText("origem", "origin")} ${run.kind || "manual"}`,
        badge: "Run",
        kind: "run",
        triggerId: run.id,
        pipelineId: run.pipeline_id || ""
      });
      runAdded += 1;
    }
  }

  const articles = (state.docsCatalog && Array.isArray(state.docsCatalog.articles)) ? state.docsCatalog.articles : [];
  const docLimit = tokens.length ? 20 : 6;
  let docAdded = 0;
  for (const art of articles) {
    if (docAdded >= docLimit) break;
    const headingsText = Array.isArray(art.headings) ? art.headings.map((h) => h.text || "").join(" ") : "";
    const tagsText = Array.isArray(art.tags) ? art.tags.join(" ") : "";
    if (matches(`${art.title} ${art.summary || ""} ${art.category_title || ""} ${tagsText} ${headingsText}`)) {
      results.push({
        group: wwText("Documentação", "Documentation"),
        title: art.title,
        sub: `${art.category_title || wwText("Guia", "Guide")} · ${art.summary || `${art.reading_minutes || 4} ${wwText("min de leitura", "min read")}`}`,
        badge: wwText("Guia", "Guide"),
        kind: "href",
        href: `#/docs/${encodeURIComponent(art.slug)}`
      });
      docAdded += 1;
    }
  }

  return results;
}

function cmdkListInnerHtml(items) {
  if (!items.length) {
    state.cmdkIndex = 0;
    return `<p class="empty">${wwText("Nenhum resultado encontrado para", "No results found for")} "${esc(state.cmdkQuery)}".</p>`;
  }
  if (state.cmdkIndex < 0 || state.cmdkIndex >= items.length) {
    state.cmdkIndex = 0;
  }
  let lastGroup = "";
  const chunks = [];
  items.forEach((item, idx) => {
    if (item.group !== lastGroup) {
      lastGroup = item.group;
      chunks.push(`<div class="cmdk-group-label" role="presentation">${esc(lastGroup)}</div>`);
    }
    const active = idx === state.cmdkIndex;
    chunks.push(`<button type="button" id="cmdk-opt-${idx}" class="cmdk-item${active ? " is-active" : ""}" role="option" aria-selected="${active ? "true" : "false"}" data-action="exec-cmdk-item" data-cmdk-idx="${idx}">
      <span class="cmdk-item-main">
        <span class="cmdk-item-title">${esc(item.title)}</span>
        <span class="cmdk-item-sub">${esc(item.sub)}</span>
      </span>
      <span class="cmdk-item-badge">${esc(item.badge)}</span>
    </button>`);
  });
  return chunks.join("");
}

function cmdkModalHtml() {
  if (!state.cmdkOpen) return "";
  const items = buildCmdkItems();
  const listHtml = cmdkListInnerHtml(items);
  const activeOpt = items.length ? `cmdk-opt-${state.cmdkIndex}` : "";
  return `<div class="modal-backdrop" data-action="backdrop-close-cmdk">
    <div id="cmdk-dialog" class="cmdk-dialog" role="dialog" aria-modal="true" aria-label="${wwText("Paleta de comandos global", "Global command palette")}">
      <div class="cmdk-search-bar">
        ${searchIconSvg(15)}
        <label class="sr-only" for="cmdk-input">${wwText("Buscar estações, pipelines, execuções e documentação", "Search stations, pipelines, runs and docs")}</label>
        <input id="cmdk-input" type="search" role="combobox" aria-expanded="true" aria-controls="cmdk-list" aria-autocomplete="list"${activeOpt ? ` aria-activedescendant="${activeOpt}"` : ""} placeholder="${wwText("Buscar estações, pipelines, execuções ou artigos de #/docs...", "Search stations, pipelines, runs or #/docs articles...")}" value="${esc(state.cmdkQuery)}" autocomplete="off" spellcheck="false" />
        <button type="button" class="quiet" data-action="close-cmdk">Esc</button>
      </div>
      <div id="cmdk-list" class="cmdk-list" role="listbox" aria-label="${wwText("Resultados da busca rápida", "Quick search results")}">${listHtml}</div>
      <div class="cmdk-foot">
        <span><kbd>↑</kbd> <kbd>↓</kbd> ${wwText("navegar", "navigate")} · <kbd>Enter</kbd> ${wwText("abrir", "open")} · <kbd>Esc</kbd> ${wwText("fechar", "close")}</span>
        <span id="cmdk-count">${items.length} ${items.length === 1 ? wwText("item", "item") : wwText("itens", "items")}</span>
      </div>
    </div>
  </div>`;
}

function updateCmdkListDom() {
  const listEl = document.getElementById("cmdk-list");
  if (!listEl) return;
  const items = buildCmdkItems();
  listEl.innerHTML = cmdkListInnerHtml(items);
  const countEl = document.getElementById("cmdk-count");
  if (countEl) {
    countEl.textContent = `${items.length} ${items.length === 1 ? wwText("item", "item") : wwText("itens", "items")}`;
  }
  const inputEl = document.getElementById("cmdk-input");
  if (inputEl) {
    if (items.length) inputEl.setAttribute("aria-activedescendant", `cmdk-opt-${state.cmdkIndex}`);
    else inputEl.removeAttribute("aria-activedescendant");
  }
  const activeBtn = document.getElementById(`cmdk-opt-${state.cmdkIndex}`);
  if (activeBtn && typeof activeBtn.scrollIntoView === "function") {
    activeBtn.scrollIntoView({ block: "nearest" });
  }
}

function openCommandPalette() {
  const active = typeof document !== "undefined" ? document.activeElement : null;
  const ret = (active && active.dataset && active.dataset.focusId)
    || (active && active.id)
    || "open-cmdk";
  state.triggerModal.open = false;
  if (state.userModal) state.userModal.open = false;
  if (state.marketplaceHub) state.marketplaceHub.open = false;
  if (state.platformExtensions) {
    if (state.platformExtensions.installModal && !state.platformExtensions.installModal.busy) {
      state.platformExtensions.installModal.open = false;
    }
    if (state.platformExtensions.consentModal && !state.platformExtensions.consentModal.busy) {
      state.platformExtensions.consentModal.open = false;
    }
  }
  state.cmdkOpen = true;
  state.cmdkQuery = "";
  state.cmdkIndex = 0;
  state.cmdkReturnFocusId = ret;
  state.focusId = "cmdk-input";
  ensureDocsCatalog();
  render();
}

function closeCommandPalette() {
  if (!state.cmdkOpen) return;
  const back = state.cmdkReturnFocusId || "open-cmdk";
  state.cmdkOpen = false;
  state.cmdkQuery = "";
  state.cmdkIndex = 0;
  state.focusId = back;
  render();
}

function toggleCommandPalette() {
  if (state.cmdkOpen) closeCommandPalette();
  else openCommandPalette();
}

function executeCmdkItem(index) {
  const items = buildCmdkItems();
  const target = items[index];
  if (!target) return;
  state.cmdkOpen = false;
  state.cmdkQuery = "";
  state.cmdkIndex = 0;

  if (target.kind === "href") {
    if (location.hash === target.href) {
      state.focusId = "conteudo";
      render();
    } else {
      location.hash = target.href;
    }
    return;
  }
  if (target.kind === "vault-secrets") {
    if (route() === "integracoes") {
      state.activeVaultTarget = "secrets";
      state.focusId = "secret-name";
      render();
    } else {
      state.pendingVaultTarget = "secrets";
      location.hash = "#/integracoes";
    }
    return;
  }
  if (target.kind === "vault-notifications") {
    if (route() === "integracoes") {
      state.activeVaultTarget = "notifications";
      state.focusId = "notif-kind";
      render();
    } else {
      state.pendingVaultTarget = "notifications";
      location.hash = "#/integracoes";
    }
    return;
  }
  if (target.kind === "vault-storage") {
    if (route() === "integracoes") {
      state.focusId = "tiered-storage-strip";
      render();
    } else {
      state.pendingFocusStorage = true;
      location.hash = "#/integracoes";
    }
    return;
  }
  if (target.kind === "openapi-spec") {
    window.open("/api/v1/openapi.json", "_blank", "noopener,noreferrer");
    render();
    return;
  }
  if (target.kind === "iam-provider") {
    state.managerTab = "provider";
    if (route() !== "auth") {
      location.hash = "#/auth";
    } else {
      state.focusId = "mgr-tab-provider";
      render();
    }
    return;
  }
  if (target.kind === "marketplace-hub") {
    if (typeof openMarketplaceHub === "function") {
      openMarketplaceHub(target.hubTab || "marketplace", state.cmdkReturnFocusId || "open-cmdk");
    }
    return;
  }
  if (target.kind === "connect-runner") {
    if (route() !== "queue") {
      location.hash = "#/queue";
    }
    if (typeof openRunnerModal === "function") openRunnerModal("open-cmdk");
    return;
  }
  if (target.kind === "manager-new-user") {
    state.managerTab = "users";
    if (route() !== "auth") {
      location.hash = "#/auth";
    }
    openCreateUserModal("open-cmdk");
    return;
  }
  if (target.kind === "salus-probe") {
    state.managerTab = "connectivity";
    if (route() !== "auth") {
      location.hash = "#/auth";
    }
    runSalusConnectivity(false);
    return;
  }
  if (target.kind === "theme") {
    const nextTheme = currentTheme() === "dark" ? "light" : "dark";
    state.focusId = state.cmdkReturnFocusId || "open-cmdk";
    render();
    applyTheme(nextTheme, true);
    return;
  }
  if (target.kind === "trigger") {
    openTriggerModal(target.pipelineId, "open-cmdk");
    return;
  }
  if (target.kind === "run") {
    openRun(target.triggerId, target.pipelineId);
  }
}

function openRun(triggerId, pipelineId, jobId, stepKey) {
  if (!triggerId) return;
  state.selected = {
    pipelineId: pipelineId || null,
    triggerId,
    jobId: jobId || null,
    stepKey: stepKey || null
  };
  state.logFilter = "";
  state.logCmdsOpen = false;
  state.scrollDetail = true;
  const nextHash = jobsRunHref(triggerId);
  if (location.hash !== nextHash) {
    location.hash = nextHash;
    return;
  }
  render();
}

function openJob(id, pipelineId, stepKey) {
  const job = id ? state.jobs.find((item) => item.id === id) : null;
  const key = stepKey || (job && job.step_key) || null;
  const triggerId = (job && job.trigger_id) || (state.selected && state.selected.triggerId) || null;
  const same = state.selected && state.selected.stepKey === key && state.selected.jobId === (id || null);
  if (!same) {
    state.logFilter = "";
    state.logCmdsOpen = false;
  }
  state.selected = {
    pipelineId: pipelineId || (job && job.pipeline_id) || (state.selected && state.selected.pipelineId) || null,
    triggerId,
    jobId: id || null,
    stepKey: key
  };
  if (triggerId && key) state.focusId = `card-${triggerId}-${key}`;
  announce(key ? wwText(`Log de ${key} aberto.`, `Log for ${key} opened.`) : wwText("Log aberto.", "Log opened."));
  render();
}

function moveGraph(col, row, key) {
  const run = selectedRun();
  if (!run) return;
  const cols = levelColumns(run.steps || []);
  let nextCol = col;
  let nextRow = row;
  if (key === "ArrowLeft") nextCol -= 1;
  if (key === "ArrowRight") nextCol += 1;
  if (key === "ArrowUp") nextRow -= 1;
  if (key === "ArrowDown") nextRow += 1;
  if (nextCol < 0 || nextCol >= cols.length) return;
  const column = cols[nextCol];
  if (!column.length) return;
  if (nextRow < 0) nextRow = 0;
  if (nextRow >= column.length) nextRow = column.length - 1;
  if (nextCol === col && nextRow === row) return;
  const step = column[nextRow];
  const job = jobForStep(run, step);
  state.logFilter = "";
  state.logCmdsOpen = false;
  state.selected = {
    pipelineId: run.pipeline_id,
    triggerId: run.id,
    jobId: job ? job.id : null,
    stepKey: step.key
  };
  state.focusId = `card-${run.id}-${step.key}`;
  announce(wwText(`Step ${step.name || step.key}, ${job ? (statusLabel[job.status] || job.status) : "não executou"}. Log aberto.`, `Step ${step.name || step.key}, ${job ? (statusLabel[job.status] || job.status) : "did not run"}. Log opened.`));
  render();
}

async function copyTextToClipboard(text) {
  try {
    if (navigator.clipboard && navigator.clipboard.writeText) {
      await navigator.clipboard.writeText(text);
    } else {
      throw new Error("clipboard");
    }
  } catch (_error) {
    const area = document.createElement("textarea");
    area.value = text;
    document.body.appendChild(area);
    area.select();
    document.execCommand("copy");
    area.remove();
  }
}

async function copyLog() {
  const text = copySource();
  await copyTextToClipboard(text);
  announce(text ? wwText("Log copiado para a área de transferência.", "Log copied to the clipboard.") : wwText("Nenhuma linha para copiar.", "No lines to copy."));
}

async function copyDiag() {
  const text = diagnosticReportText();
  await copyTextToClipboard(text);
  announce(text ? wwText("Diagnóstico forense copiado para a área de transferência.", "Forensic diagnosis copied to the clipboard.") : wwText("Nenhum diagnóstico para copiar.", "No diagnosis to copy."));
}

async function copyAutoWebhook() {
  syncWebhookProviderDefault();
  const configured = configuredScmProviders();
  const provider = configured.includes(state.webhookProvider) ? state.webhookProvider : (configured[0] || "");
  if (!provider) {
    announce(wwText("Nenhum provedor configurado. Configure um conector em Integrações.", "No provider configured. Configure a connector in Integrations."));
    return;
  }
  const fullUrl = webhookDisplayUrl(webhookAutoPath(provider));
  await copyTextToClipboard(fullUrl);
  state.copiedStudioWebhookKind = "auto";
  const btn = document.querySelector('[data-action="copy-auto-webhook"]');
  if (btn) btn.textContent = wwText("Copiado", "Copied");
  announce(wwText(`Endpoint de webhook auto-roteado ${providerNames[provider] || provider} copiado.`, `Auto-routed webhook endpoint for ${providerNames[provider] || provider} copied.`));
  window.setTimeout(() => {
    if (state.copiedStudioWebhookKind === "auto") {
      state.copiedStudioWebhookKind = "";
      const activeBtn = document.querySelector('[data-action="copy-auto-webhook"]');
      if (activeBtn) activeBtn.textContent = wwText("Copiar URL auto", "Copy auto URL");
    }
  }, 1600);
}

async function copyWebhook() {
  syncWebhookProviderDefault();
  const configured = configuredScmProviders();
  const provider = configured.includes(state.webhookProvider) ? state.webhookProvider : (configured[0] || "");
  if (!provider) {
    announce(wwText("Nenhum provedor configurado. Configure um conector em Integrações.", "No provider configured. Configure a connector in Integrations."));
    return;
  }
  const fullUrl = webhookDisplayUrl(webhookPath(provider, draft.id));
  await copyTextToClipboard(fullUrl);
  state.copiedStudioWebhookKind = "pipeline";
  const btn = document.querySelector('[data-action="copy-webhook"]');
  if (btn) btn.textContent = wwText("Copiado", "Copied");
  announce(wwText(`Endpoint de webhook ${providerNames[provider] || provider} copiado.`, `Webhook endpoint for ${providerNames[provider] || provider} copied.`));
  window.setTimeout(() => {
    if (state.copiedStudioWebhookKind === "pipeline") {
      state.copiedStudioWebhookKind = "";
      const activeBtn = document.querySelector('[data-action="copy-webhook"]');
      if (activeBtn) activeBtn.textContent = wwText("Copiar endpoint", "Copy endpoint");
    }
  }, 1600);
}

function downloadLog() {
  const text = diagnosticReportText();
  const blob = new Blob([text], { type: "text/plain;charset=utf-8" });
  const url = URL.createObjectURL(blob);
  const link = document.createElement("a");
  const step = (state.selected && state.selected.stepKey) || "step";
  link.href = url;
  link.download = `${step}.log.txt`;
  document.body.appendChild(link);
  link.click();
  link.remove();
  URL.revokeObjectURL(url);
  announce(wwText("Download do log com diagnóstico iniciado.", "Log download with diagnosis started."));
}

document.addEventListener("error", (event) => {
  const target = event.target;
  if (target && target.tagName === "IMG" && target.classList && target.classList.contains("doc-img")) {
    const fig = target.closest("figure.doc-figure");
    if (fig) fig.classList.add("is-missing");
  }
}, true);

document.body.addEventListener("click", (event) => {
  if (state.studioFileMenuOpen && !event.target.closest(".studio-file-menu-wrap")) {
    closeStudioFileMenuDom();
  }
  const skip = event.target.closest("a.skip");
  if (skip) {
    event.preventDefault();
    document.getElementById("conteudo")?.focus();
    return;
  }
  const scrollTrigger = event.target.closest("[data-doc-scroll]");
  if (scrollTrigger) {
    event.preventDefault();
    const anchorId = scrollTrigger.dataset.docScroll || "";
    scrollToDocHeading(anchorId);
    return;
  }
  const docSubHit = event.target.closest("[data-doc-target-slug]");
  if (docSubHit) {
    const targetSlug = docSubHit.dataset.docTargetSlug || "";
    const targetAnchor = docSubHit.dataset.docTargetAnchor || "";
    state.docsMobileNavOpen = false;
    if (route() === "docs" && resolveActiveDocSlug() === targetSlug) {
      event.preventDefault();
      const rail = document.getElementById("docs-nav-rail");
      if (rail) rail.classList.remove("is-open");
      scrollToDocHeading(targetAnchor);
      return;
    }
    state.docsPendingAnchor = targetAnchor;
    return;
  }
  const docNavLink = event.target.closest("[data-doc-nav-slug]");
  if (docNavLink) {
    state.docsMobileNavOpen = false;
    const targetSlug = docNavLink.dataset.docNavSlug || "";
    if (route() === "docs" && resolveActiveDocSlug() === targetSlug && location.hash === `#/docs/${encodeURIComponent(targetSlug)}`) {
      event.preventDefault();
      const rail = document.getElementById("docs-nav-rail");
      if (rail) rail.classList.remove("is-open");
      window.scrollTo({ top: 0, behavior: "smooth" });
      return;
    }
  }
  const openProvLink = event.target.closest("[data-open-provider]");
  if (openProvLink) {
    const prov = openProvLink.dataset.openProvider || null;
    if (route() === "integracoes") {
      event.preventDefault();
      state.activeVaultTarget = prov;
      state.vaultNotice = "";
      state.vaultError = "";
      state.focusId = prov ? `vault-tile-${prov}` : "conteudo";
      announce(wwText(`Configuração de ${providerNames[prov] || prov} aberta.`, `${providerNames[prov] || prov} settings opened.`));
      render();
      return;
    }
    state.pendingVaultTarget = prov;
    return;
  }
  const navIntegracoes = event.target.closest('a[data-focus-id="nav-integracoes"]');
  if (navIntegracoes) {
    state.pendingVaultTarget = null;
    if (route() === "integracoes" && state.activeVaultTarget !== null) {
      event.preventDefault();
      state.activeVaultTarget = null;
      state.vaultNotice = "";
      state.vaultError = "";
      state.focusId = "nav-integracoes";
      announce(wwText("Painel recolhido. Exibindo ícones de integrações.", "Panel collapsed. Showing integration icons."));
      render();
      return;
    }
  }
  const dlTrigger = event.target.closest("[data-download-artifact]");
  if (dlTrigger && !dlTrigger.disabled) {
    event.preventDefault();
    downloadJobArtifact(dlTrigger.dataset.jobId, dlTrigger.dataset.downloadArtifact);
    return;
  }
  const paramTrigger = event.target.closest("[data-open-trigger]");
  if (paramTrigger && !paramTrigger.disabled) {
    event.preventDefault();
    openTriggerModal(paramTrigger.dataset.openTrigger, paramTrigger.dataset.focusId || "");
    return;
  }
  const button = event.target.closest("[data-action]");
  if (!button || button.disabled) {
    const boardNode = event.target.closest("#board .node[data-step-index]");
    if (boardNode && !event.target.closest("button, a, input, select, textarea, .drag-handle")) {
      const sel = typeof window.getSelection === "function" ? window.getSelection() : null;
      if (!sel || !String(sel.toString() || "").trim()) {
        const nextIdx = Number(boardNode.dataset.stepIndex);
        if (Number.isInteger(nextIdx) && draft.steps[nextIdx]) {
          state.studioStepIndex = nextIdx;
          state.inspectorOpen = true;
          if (String(draft.steps[nextIdx].provider || "").trim() && !String(draft.steps[nextIdx].repo || "").trim()) {
            state.studioStepAdvancedOpen = true;
          }
          state.focusId = "step-name";
          announce(wwText("Inspector do step exibido.", "Step inspector shown."));
          render();
        }
      }
    }
    return;
  }
  const action = button.dataset.action;

  if (typeof handleMarketplaceHubAction === "function" && handleMarketplaceHubAction(action, button, event)) {
    return;
  }
  if (typeof handlePlatformExtensionsAction === "function" && handlePlatformExtensionsAction(action, button, event)) {
    return;
  }
  if (typeof handleMcpStationAction === "function" && handleMcpStationAction(action, button, event)) {
    return;
  }
  if (action === "clear-step-uses") {
    const idx = clampStudioStepIndex();
    if (idx !== null && draft.steps[idx]) {
      const step = draft.steps[idx];
      step.uses = "";
      step.with = null;
      if (!String(step.commands || "").trim()) {
        step.commands = "echo ok";
        step.commandsList = null;
      }
      draft.dirty = true;
      draft.text = JSON.stringify(readDoc(), null, 2);
      state.focusId = "step-commands";
      announce(wwText("Plugin uses removido. Step voltou para comandos shell.", "Plugin uses cleared. Step switched back to shell commands."));
      render();
    }
    return;
  }
  if (action === "add-step-with-key") {
    addCustomStepWithEntry();
    return;
  }
  if (action === "remove-step-with-key") {
    const idx = clampStudioStepIndex();
    const key = String(button.dataset.withKey || "").trim();
    if (idx !== null && draft.steps[idx] && key && draft.steps[idx].with && typeof draft.steps[idx].with === "object") {
      delete draft.steps[idx].with[key];
      draft.dirty = true;
      draft.text = JSON.stringify(readDoc(), null, 2);
      state.focusId = "step-uses";
      announce(wwText(`Entrada ${key} removida de with.`, `Input ${key} removed from with.`));
      render();
    }
    return;
  }
  if (action === "backdrop-close-cmdk") {
    if (event.target === button) closeCommandPalette();
    return;
  }
  if (action === "backdrop-close-trigger") {
    if (event.target === button && !state.triggerModal.busy) closeTriggerModal();
    return;
  }
  if (action === "backdrop-close-user-modal") {
    if (event.target === button && !state.userModal.busy) closeUserModal();
    return;
  }
  if (action === "backdrop-close-headless-modal") {
    if (event.target === button && !(state.headlessModal && state.headlessModal.busy) && typeof closeHeadlessModal === "function") {
      closeHeadlessModal();
    }
    return;
  }
  if (action === "open-headless-modal") {
    if (typeof openHeadlessModal === "function") openHeadlessModal(button.dataset.focusId || "open-headless-modal");
    return;
  }
  if (action === "close-headless-modal") {
    if (typeof closeHeadlessModal === "function") closeHeadlessModal();
    return;
  }
  if (action === "copy-reactivate-curl") {
    if (typeof copyReactivateCurl === "function") copyReactivateCurl();
    return;
  }
  if (action === "reactivate-console-now") {
    if (typeof reactivateConsoleNow === "function") reactivateConsoleNow();
    return;
  }
  if (action === "jump-tiered-storage") {
    state.pendingFocusStorage = true;
    return;
  }
  if (action === "enable-tiered-storage") {
    if (typeof enableTieredStorage === "function") enableTieredStorage();
    return;
  }
  if (action === "disable-tiered-storage") {
    if (typeof disableTieredStorage === "function") disableTieredStorage();
    return;
  }
  if (action === "compact-tiered-storage") {
    if (typeof compactInlineLogsNow === "function") compactInlineLogsNow();
    return;
  }
  if (action === "toggle-cold-archive") {
    if (typeof toggleColdArchiveDrawer === "function") toggleColdArchiveDrawer();
    return;
  }
  if (action === "refresh-cold-archive") {
    if (typeof loadArchivedRuns === "function") loadArchivedRuns(true);
    return;
  }
  if (action === "sre-hot-backup") {
    if (typeof downloadSystemHotBackup === "function") downloadSystemHotBackup();
    return;
  }
  if (action === "sre-vault-rekey") {
    if (typeof rekeySystemVault === "function") rekeySystemVault();
    return;
  }
  if (action === "backdrop-close-runner-modal") {
    if (event.target === button && !(state.runnerModal && state.runnerModal.busy) && typeof closeRunnerModal === "function") {
      closeRunnerModal();
    }
    return;
  }
  if (action === "open-runner-modal") {
    if (typeof openRunnerModal === "function") openRunnerModal(button.dataset.focusId || "open-runner-modal");
    return;
  }
  if (action === "close-runner-modal") {
    if (typeof closeRunnerModal === "function") closeRunnerModal();
    return;
  }
  if (action === "copy-runner-token") {
    if (typeof copyRunnerToken === "function") copyRunnerToken();
    return;
  }
  if (action === "copy-runner-cmd") {
    if (typeof copyRunnerCommand === "function") copyRunnerCommand();
    return;
  }
  if (action === "select-runner-install-tab") {
    if (typeof selectRunnerInstallTab === "function") selectRunnerInstallTab(button.dataset.tab);
    return;
  }
  if (action === "backdrop-close-runner-edit-modal") {
    if (event.target === button && !(state.runnerEditModal && state.runnerEditModal.busy) && typeof closeRunnerEditModal === "function") {
      closeRunnerEditModal();
    }
    return;
  }
  if (action === "open-runner-edit-modal") {
    if (typeof openRunnerEditModal === "function") openRunnerEditModal(button.dataset.runnerId, button.dataset.focusId || "");
    return;
  }
  if (action === "close-runner-edit-modal") {
    if (typeof closeRunnerEditModal === "function") closeRunnerEditModal();
    return;
  }
  if (action === "toggle-runner-drain") {
    if (typeof toggleRunnerDrain === "function") toggleRunnerDrain(button.dataset.runnerId);
    return;
  }
  if (action === "delete-runner") {
    if (typeof deleteRunner === "function") deleteRunner(button.dataset.runnerId);
    return;
  }
  if (action === "toggle-step-runs-on-tag") {
    const idx = clampStudioStepIndex();
    const tag = String(button.dataset.tag || "").trim();
    if (idx !== null && draft.steps[idx] && tag) {
      const current = listField(draft.steps[idx].runs_on);
      const next = current.includes(tag)
        ? current.filter((t) => t !== tag)
        : [...current, tag];
      draft.steps[idx].runs_on = next.join(", ");
      const inputEl = document.getElementById("step-runs-on");
      if (inputEl) inputEl.value = draft.steps[idx].runs_on;
      draft.dirty = true;
      announce(next.includes(tag) ? wwText(`Tag runs_on ${tag} adicionada.`, `runs_on tag ${tag} added.`) : wwText(`Tag runs_on ${tag} removida.`, `runs_on tag ${tag} removed.`));
      syncStudioJsonAndBoard();
    }
    return;
  }
  if (action === "select-iam-adapter") {
    if (typeof selectIamAdapter === "function") selectIamAdapter(button.dataset.iamProvider);
    return;
  }
  if (action === "clear-iam-secret") {
    if (typeof clearIamClientSecret === "function") clearIamClientSecret();
    return;
  }
  if (action === "test-iam-handshake") {
    if (typeof testIamHandshake === "function") testIamHandshake();
    return;
  }
  if (action === "delete-iam-provider") {
    if (typeof deleteIamProvider === "function") deleteIamProvider();
    return;
  }
  if (action === "backdrop-close-gitlab-catalog") {
    if (event.target === button && !state.gitlabCatalog.blobBusy) closeGitlabCatalog();
    return;
  }
  if (action === "open-gitlab-catalog") {
    openGitlabCatalog(button.dataset.focusId || "open-gitlab-catalog", button.dataset.provider || "");
    return;
  }
  if (action === "switch-catalog-provider") {
    switchCatalogProvider(button.dataset.provider || "");
    return;
  }
  if (action === "reload-catalog-badges") {
    const pathEl = document.getElementById("gitlab-catalog-filepath");
    if (pathEl) state.gitlabCatalog.filePath = normalizeManifestFilePath(pathEl.value);
    inspectGitlabCatalogBadges();
    return;
  }
  if (action === "switch-pipeline-origin") {
    updatePipelineBinding(button.dataset.targetOrigin || "studio");
    return;
  }
  if (action === "apply-pipeline-bind") {
    updatePipelineBinding("");
    return;
  }
  if (action === "sync-gitops-pipeline") {
    syncGitOpsPipeline();
    return;
  }
  if (action === "close-gitlab-catalog") {
    closeGitlabCatalog();
    return;
  }
  if (action === "gitlab-catalog-prev") {
    if (state.gitlabCatalog.page > 1) loadGitlabCatalog(state.gitlabCatalog.page - 1);
    return;
  }
  if (action === "gitlab-catalog-next") {
    if (state.gitlabCatalog.nextPage) loadGitlabCatalog(state.gitlabCatalog.nextPage);
    return;
  }
  if (action === "select-gitlab-repo") {
    selectGitlabRepo(button.dataset.repo, button.dataset.branch);
    return;
  }
  if (action === "open-cmdk") {
    openCommandPalette();
    return;
  }
  if (action === "close-cmdk") {
    closeCommandPalette();
    return;
  }
  if (action === "exec-cmdk-item") {
    executeCmdkItem(Number(button.dataset.cmdkIdx));
    return;
  }
  if (action === "close-trigger-modal") {
    closeTriggerModal();
    return;
  }
  if (action === "set-studio-mode") {
    const nextMode = ["visual", "split", "json"].includes(button.dataset.mode) ? button.dataset.mode : "split";
    state.studioMode = nextMode;
    state.studioJsonOpen = nextMode !== "visual";
    state.studioFileMenuOpen = false;
    state.focusId = `studio-mode-${nextMode}`;
    const modeNames = { visual: "Visual", split: wwText("Dividido", "Split"), json: "JSON" };
    announce(wwText(`Modo ${modeNames[nextMode] || nextMode} ativado no Studio.`, `${modeNames[nextMode] || nextMode} mode enabled in Studio.`));
    render();
    return;
  }
  if (action === "toggle-studio-file-menu") {
    const scope = button.dataset.menuScope === "json" ? "json" : "board";
    const wasOpen = Boolean(state.studioFileMenuOpen && (state.studioFileMenuScope || "board") === scope);
    state.studioFileMenuScope = scope;
    state.studioFileMenuOpen = !wasOpen;
    state.focusId = `studio-file-menu-${scope}`;
    render();
    return;
  }
  if (action === "toggle-studio-triggers") {
    state.studioTriggersOpen = !state.studioTriggersOpen;
    state.focusId = "toggle-studio-triggers";
    announce(state.studioTriggersOpen
      ? wwText("Gaveta de gatilhos, agenda e webhooks expandida.", "Triggers, schedule and webhooks drawer expanded.")
      : wwText("Gaveta de gatilhos, agenda e webhooks recolhida.", "Triggers, schedule and webhooks drawer collapsed."));
    render();
    return;
  }
  if (action === "toggle-step-advanced") {
    state.studioStepAdvancedOpen = !state.studioStepAdvancedOpen;
    state.focusId = "toggle-step-advanced";
    announce(state.studioStepAdvancedOpen
      ? wwText("Opções avançadas do step expandidas.", "Advanced step options expanded.")
      : wwText("Opções avançadas do step recolhidas.", "Advanced step options collapsed."));
    render();
    return;
  }
  if (action === "import-wally-json") {
    closeStudioFileMenuDom();
    document.getElementById("wally-import-file")?.click();
    return;
  }
  if (action === "format-clean-wally-json") {
    closeStudioFileMenuDom();
    formatStudioWallyJsonClean();
    return;
  }
  if (action === "export-wally-json") {
    closeStudioFileMenuDom();
    exportWallyJson();
    return;
  }
  if (action === "copy-wally-json") {
    closeStudioFileMenuDom();
    copyWallyJsonToClipboard();
    return;
  }
  if (action === "remove-step-need") {
    const stepIdx = Number(button.dataset.stepIdx);
    const needKey = String(button.dataset.needKey || "").trim();
    if (Number.isInteger(stepIdx) && draft.steps[stepIdx] && needKey) {
      const filtered = listField(draft.steps[stepIdx].needs).filter((k) => k !== needKey);
      draft.steps[stepIdx].needs = filtered.join(", ");
      draft.dirty = true;
      announce(wwText(`Dependência ${needKey} removida.`, `Dependency ${needKey} removed.`));
      syncStudioJsonAndBoard();
      document.getElementById("step-needs-filter")?.focus();
    }
    return;
  }
  if (action === "toggle-log-tail") {
    state.logAutoTail = !state.logAutoTail;
    button.setAttribute("aria-pressed", state.logAutoTail ? "true" : "false");
    if (state.logAutoTail) {
      const logEl = document.getElementById("log-body");
      if (logEl) logEl.scrollTop = logEl.scrollHeight;
    }
    announce(state.logAutoTail ? wwText("Seguir final do log ativado.", "Follow log tail enabled.") : wwText("Seguir final do log pausado.", "Follow log tail paused."));
    return;
  }
  if (action === "jump-first-error") {
    jumpToFirstLogError();
    return;
  }
  if (action === "focus-gate-bar") {
    const existingInput = document.getElementById("gate-actor");
    if (existingInput && route() === "jobs") {
      existingInput.focus();
      existingInput.scrollIntoView({ block: "nearest" });
      return;
    }
    const targetJob = jobById(button.dataset.id);
    if (targetJob) {
      state.selected = {
        pipelineId: targetJob.pipeline_id || null,
        triggerId: targetJob.trigger_id || targetJob.id,
        jobId: targetJob.id,
        stepKey: targetJob.step_key || null
      };
      state.scrollDetail = false;
      state.focusId = "gate-actor";
      const gateHash = jobsRunHref(targetJob.trigger_id || targetJob.id);
      if (location.hash !== gateHash) {
        location.hash = gateHash;
        return;
      }
      render();
    }
    return;
  }
  if (action === "submit-gate-decision") {
    submitGateDecision(button.dataset.id, button.dataset.decision);
    return;
  }

  if (action === "rerun" || action === "trigger") {
    openTriggerModal(button.dataset.id, button.dataset.focusId || "");
    return;
  }
  if (action === "delete-pipeline") {
    deletePipeline(button.dataset.id, button.dataset.name);
    return;
  }
  if (action === "open-run") {
    openRun(button.dataset.trigger, button.dataset.pipeline);
    return;
  }
  if (action === "open-slot-job") {
    openRun(button.dataset.trigger, button.dataset.pipeline, button.dataset.job, button.dataset.step);
    return;
  }
  if (action === "open-pipeline") {
    openRun(button.dataset.trigger, button.dataset.id);
    return;
  }
  if (action === "filter-pipes") {
    state.pipeFilter = button.dataset.filter || "all";
    state.focusId = `pipe-filter-${state.pipeFilter}`;
    render();
    return;
  }
  if (action === "clear-pipe-filters") {
    state.pipeFilter = "all";
    state.pipeSearch = "";
    const input = document.getElementById("pipe-search");
    if (input) {
      input.value = "";
      updatePipelinesDom(false);
      input.focus();
      return;
    }
    state.focusId = "pipe-search";
    render();
    return;
  }
  if (action === "clear-run-filters") {
    state.runFilter = "all";
    state.runSearch = "";
    const input = document.getElementById("run-search");
    if (input) {
      input.value = "";
      updateJobsDom(false);
      input.focus();
      return;
    }
    state.focusId = "run-search";
    render();
    return;
  }
  if (action === "select-step") {
    const nextIdx = Number(button.dataset.index);
    state.studioStepIndex = nextIdx;
    state.inspectorOpen = true;
    if (draft.steps[nextIdx] && String(draft.steps[nextIdx].provider || "").trim() && !String(draft.steps[nextIdx].repo || "").trim()) {
      state.studioStepAdvancedOpen = true;
    }
    state.focusId = "step-name";
    announce(wwText("Inspector do step exibido.", "Step inspector shown."));
    render();
    return;
  }
  if (action === "toggle-inspector" || action === "close-inspector") {
    if (action === "close-inspector" || state.inspectorOpen) {
      state.inspectorOpen = false;
      state.focusId = button.dataset.source === "head" ? "toggle-inspector-head" : "toggle-inspector-slot";
      announce(wwText("Inspector do step ocultado.", "Step inspector hidden."));
    } else {
      clampStudioStepIndex();
      state.inspectorOpen = true;
      state.focusId = "step-name";
      announce(wwText("Inspector do step exibido.", "Step inspector shown."));
    }
    render();
    return;
  }
  if (action === "toggle-studio-json") {
    state.studioJsonOpen = !state.studioJsonOpen;
    state.studioMode = state.studioJsonOpen ? "split" : "visual";
    state.focusId = "toggle-studio-json";
    announce(state.studioJsonOpen ? wwText("Documento JSON exibido.", "JSON document shown.") : wwText("Documento JSON ocultado.", "JSON document hidden."));
    render();
    return;
  }
  if (action === "inspect-step") {
    state.inspectKey = state.inspectKey === button.dataset.key ? "" : button.dataset.key;
    state.focusId = `inspect-${button.dataset.key}`;
    render();
    return;
  }
  if (action === "close-inspect-log") {
    const prevKey = state.inspectKey;
    state.inspectKey = "";
    state.focusId = prevKey ? `inspect-${prevKey}` : "add-step";
    render();
    return;
  }
  if (action === "copy-auto-webhook") {
    copyAutoWebhook();
    return;
  }
  if (action === "copy-webhook") {
    copyWebhook();
    return;
  }
  if (action === "approve-job") {
    actJob(`/api/v1/jobs/${encodeURIComponent(button.dataset.id)}/approve`);
    return;
  }
  if (action === "cancel-job") {
    if (!window.confirm(wwText("Cancelar este job? Se ele estiver aguardando aprovação, o gate também será encerrado.", "Cancel this job? If it is waiting for approval, the gate will also be closed."))) return;
    actJob(`/api/v1/jobs/${encodeURIComponent(button.dataset.id)}/cancel`);
    return;
  }
  if (action === "cancel-run") {
    cancelRun(button.dataset.id, button.dataset.name);
    return;
  }
  if (action === "retry-job") {
    actJob(`/api/v1/jobs/${encodeURIComponent(button.dataset.id)}/retry`);
    return;
  }
  if (action === "open-job") {
    openJob(button.dataset.id, button.dataset.pipeline, button.dataset.step);
    return;
  }
  if (action === "toggle-log-expand") {
    state.logExpanded = !state.logExpanded;
    state.focusId = "toggle-log-expand";
    announce(state.logExpanded ? wwText("Área de log expandida.", "Log area expanded.") : wwText("Área de log compactada.", "Log area collapsed."));
    render();
    return;
  }
  if (action === "toggle-wrap") {
    state.logWrap = !state.logWrap;
    state.focusId = "toggle-wrap";
    render();
    return;
  }
  if (action === "copy-log") {
    copyLog();
    return;
  }
  if (action === "copy-diag") {
    copyDiag();
    return;
  }
  if (action === "download-log") {
    downloadLog();
    return;
  }
  if (action === "filter-runs") {
    state.runFilter = button.dataset.status || "all";
    state.focusId = `filter-${state.runFilter}`;
    render();
    return;
  }
  if (action === "close-log") {
    const prevKey = state.selected && state.selected.stepKey;
    const prevTrigger = state.selected && state.selected.triggerId;
    if (state.selected) state.selected = { ...state.selected, jobId: null, stepKey: null };
    state.logFilter = "";
    state.focusId = prevTrigger && prevKey ? `card-${prevTrigger}-${prevKey}` : "andamento";
    render();
    return;
  }
  if (action === "close-detail") {
    const prevTrigger = state.selected && state.selected.triggerId;
    state.selected = null;
    state.focusId = prevTrigger ? `open-${prevTrigger}` : "conteudo";
    render();
    return;
  }
  if (action === "move-step") {
    moveStep(Number(button.dataset.index), Number(button.dataset.dir));
    return;
  }
  if (action === "add-step") {
    const doc = readDoc();
    const prev = doc.steps[doc.steps.length - 1];
    let num = doc.steps.length + 1;
    let key = `step-${num}`;
    const existingKeys = new Set(doc.steps.map((item) => item.key));
    while (existingKeys.has(key)) {
      num += 1;
      key = `step-${num}`;
    }
    doc.steps.push({
      key,
      name: `Step ${num}`,
      commands: ["echo step"],
      needs: prev && prev.key ? [prev.key] : []
    });
    writeDoc(doc, false);
    state.studioStepIndex = doc.steps.length - 1;
    state.inspectorOpen = true;
    draft.dirty = true;
    state.focusId = "step-name";
    announce(wwText(`Step ${key} adicionado e aberto no inspector.`, `Step ${key} added and opened in the inspector.`));
    render();
    return;
  }
  if (action === "remove-step") {
    const doc = readDoc();
    if (doc.steps.length < 2) return;
    const removeIdx = Number(button.dataset.index);
    const removed = doc.steps.splice(removeIdx, 1)[0];
    if (removed && removed.key) {
      doc.steps.forEach((step) => {
        step.needs = (step.needs || []).filter((need) => need !== removed.key);
      });
    }
    if (Number.isInteger(state.studioStepIndex)) {
      if (removeIdx < state.studioStepIndex) state.studioStepIndex -= 1;
      else if (state.studioStepIndex >= doc.steps.length) state.studioStepIndex = doc.steps.length - 1;
    }
    writeDoc(doc, false);
    draft.dirty = true;
    state.focusId = "add-step";
    announce(wwText(`Step ${removed ? removed.key : ""} removido.`, `Step ${removed ? removed.key : ""} removed.`));
    render();
    return;
  }
  if (action === "set-theme") {
    applyTheme(button.dataset.themeVal, true);
    return;
  }
  if (action === "select-vault-target") {
    const target = button.dataset.vaultTarget || null;
    const next = state.activeVaultTarget === target ? null : target;
    state.activeVaultTarget = next;
    state.vaultNotice = "";
    state.vaultError = "";
    state.focusId = target ? `vault-tile-${target}` : "conteudo";
    const targetLabel = target === "secrets"
      ? wwText("Segredos de Step", "Step secrets")
      : target === "notifications"
        ? wwText("Alertas Outbound", "Outbound alerts")
        : target === "iam"
          ? wwText("Identidade (IAM)", "Identity (IAM)")
          : (providerNames[target] || target || wwText("integração", "integration"));
    announce(next ? wwText(`Configuração de ${targetLabel} aberta.`, `${targetLabel} settings opened.`) : wwText(`Configuração de ${targetLabel} recolhida.`, `${targetLabel} settings collapsed.`));
    if (next === "iam" && !state.iamConfig && typeof loadIamConfig === "function") {
      loadIamConfig(false).then(() => render());
    }
    render();
    return;
  }
  if (action === "close-vault-target") {
    const prev = state.activeVaultTarget;
    state.activeVaultTarget = null;
    state.vaultNotice = "";
    state.vaultError = "";
    state.focusId = prev ? `vault-tile-${prev}` : "conteudo";
    announce(wwText("Configuração fechada.", "Settings closed."));
    render();
    return;
  }
  if (action === "save-connector") {
    saveConnector(button.dataset.provider);
    return;
  }
  if (action === "revert-connector") {
    revertConnector(button.dataset.provider);
    return;
  }
  if (action === "test-connector") {
    testConnector(button.dataset.provider);
    return;
  }
  if (action === "copy-connector-auto-webhook") {
    if (typeof copyConnectorAutoWebhook === "function") copyConnectorAutoWebhook(button.dataset.provider);
    return;
  }
  if (action === "copy-connector-webhook") {
    copyConnectorWebhook(button.dataset.provider);
    return;
  }
  if (action === "delete-secret") {
    deleteSecret(button.dataset.name);
    return;
  }
  if (action === "test-notification") {
    testNotification();
    return;
  }
  if (action === "delete-notification") {
    deleteNotification();
    return;
  }
  if (action === "clear-notification-secret") {
    clearNotificationSigningSecret();
    return;
  }
  if (action === "copy-openapi-url") {
    copyOpenApiUrl();
    return;
  }
  if (action === "toggle-vault-pwd") {
    toggleVaultPasswordDom(button);
    return;
  }
  if (action === "toggle-admin-panel") {
    state.adminPanelOpen = !state.adminPanelOpen;
    state.focusId = state.adminPanelOpen ? "admin-token-input" : "toggle-admin-panel";
    render();
    return;
  }
  if (action === "clear-admin-token") {
    setAdminToken("", false);
    state.adminTokenDraft = "";
    state.vaultAuthBlocked = false;
    state.docsAuthBlocked = false;
    fetchAuthSession().then((sess) => {
      if (sess && sess.auth_required && !sess.authenticated) {
        enterAuthGate(wwText("Token Bearer removido da sessão.", "Bearer token removed from the session."));
        return;
      }
      restartEventsStream();
      state.vaultNotice = wwText("Token Bearer removido da sessão.", "Bearer token removed from the session.");
      announce(wwText("Token Bearer removido da sessão.", "Bearer token removed from the session."));
      if (route() === "docs") {
        ensureDocsLoaded(true, true);
        return;
      }
      loadVault(true);
    }).catch(() => {
      restartEventsStream();
      loadVault(true);
    });
    return;
  }
  if (action === "refresh-vault") {
    state.vaultNotice = "";
    state.vaultError = "";
    state.vaultAuthBlocked = false;
    loadVault(true);
    return;
  }
  if (action === "refresh-docs") {
    state.docsError = "";
    state.docsAuthBlocked = false;
    ensureDocsLoaded(true, true);
    return;
  }
  if (action === "switch-manager-tab") {
    const allowedTabs = typeof availableManagerTabs === "function"
      ? availableManagerTabs()
      : ["users", "tokens", "provider", "connectivity"];
    const nextTab = allowedTabs.includes(button.dataset.tab)
      ? button.dataset.tab
      : (allowedTabs[0] || "provider");
    state.managerTab = nextTab;
    state.authError = "";
    state.authNotice = "";
    state.focusId = `mgr-tab-${nextTab}`;
    render();
    const caps = effectiveAuthCapabilities(state.authSession);
    if (nextTab === "users" && caps.users_crud && !state.salusUsersLoaded && !state.salusUsersLoading) {
      loadSalusUsers(true);
    } else if (nextTab === "provider" && !state.iamConfig && typeof loadIamConfig === "function") {
      loadIamConfig(false).then(() => render());
    } else if (nextTab === "connectivity" && caps.probes && !state.authConnectivity && !state.authConnectivityBusy) {
      runSalusConnectivity(true);
    }
    return;
  }
  if (action === "refresh-salus-users") {
    state.authError = "";
    state.authNotice = "";
    loadSalusUsers(true);
    return;
  }
  if (action === "clear-manager-user-search") {
    state.managerUserSearch = "";
    const input = document.getElementById("manager-user-search");
    if (input) {
      input.value = "";
      updateManagerUsersDom();
      input.focus();
      return;
    }
    state.focusId = "manager-user-search";
    render();
    return;
  }
  if (action === "open-user-modal") {
    openCreateUserModal(button.dataset.focusId || "open-user-modal");
    return;
  }
  if (action === "close-user-modal") {
    closeUserModal();
    return;
  }
  if (action === "select-user-role") {
    selectUserModalRole(button.dataset.role);
    return;
  }
  if (action === "edit-salus-user") {
    openEditUserModal(button.dataset.principalId, button.dataset.focusId || "");
    return;
  }
  if (action === "toggle-salus-user-status") {
    toggleSalusUserStatus(button.dataset.principalId);
    return;
  }
  if (action === "delete-salus-user") {
    deleteSalusUser(button.dataset.principalId);
    return;
  }
  if (action === "run-salus-connectivity") {
    runSalusConnectivity(false);
    return;
  }
  if (action === "sync-salus-session") {
    syncSalusSessionNow();
    return;
  }
  if (action === "salus-logout") {
    performSalusLogout();
    return;
  }
  if (action === "toggle-minted-reveal") {
    state.mintedTokenReveal = !state.mintedTokenReveal;
    state.focusId = "toggle-minted-reveal";
    render();
    return;
  }
  if (action === "copy-minted-token") {
    const tok = state.mintedTokenResult && state.mintedTokenResult.access_token;
    if (tok) {
      copyTextToClipboard(String(tok)).then(() => {
        state.mintedCopiedKind = "token";
        announce(wwText("Token híbrido PQC copiado para a área de transferência.", "Hybrid PQC token copied to the clipboard."));
        render();
        window.setTimeout(() => {
          if (state.mintedCopiedKind === "token") {
            state.mintedCopiedKind = "";
            render();
          }
        }, 1600);
      });
    }
    return;
  }
  if (action === "copy-minted-curl") {
    const tok = state.mintedTokenResult && state.mintedTokenResult.access_token;
    if (tok) {
      copyTextToClipboard(buildMintedCurlCommand(String(tok))).then(() => {
        state.mintedCopiedKind = "curl";
        announce(wwText("Comando cURL com token PQC copiado.", "cURL command with PQC token copied."));
        render();
        window.setTimeout(() => {
          if (state.mintedCopiedKind === "curl") {
            state.mintedCopiedKind = "";
            render();
          }
        }, 1600);
      });
    }
    return;
  }
  if (action === "inspect-minted-token") {
    const tok = state.mintedTokenResult && state.mintedTokenResult.access_token;
    if (tok) {
      state.managerTab = "tokens";
      introspectSalusToken(String(tok));
    }
    return;
  }
  if (action === "salus-introspect-token") {
    event.preventDefault();
    introspectSalusToken();
    return;
  }
  if (action === "salus-revoke-token") {
    revokeSalusToken();
    return;
  }
  if (action === "toggle-docs-cat") {
    const catId = button.dataset.cat || "";
    if (!catId) return;
    if (state.docsCollapsedCats[catId]) delete state.docsCollapsedCats[catId];
    else state.docsCollapsedCats[catId] = true;
    updateDocsNavDom();
    const safeCat = typeof CSS !== "undefined" && typeof CSS.escape === "function" ? CSS.escape(catId) : catId.replace(/[^a-zA-Z0-9_-]/g, "");
    const nextBtn = document.querySelector(`[data-action="toggle-docs-cat"][data-cat="${safeCat}"]`);
    nextBtn?.focus();
    return;
  }
  if (action === "clear-docs-search") {
    state.docsSearch = "";
    const input = document.getElementById("docs-search");
    if (input) {
      input.value = "";
      updateDocsNavDom();
      input.focus();
      return;
    }
    state.focusId = "docs-search";
    render();
    return;
  }
  if (action === "toggle-docs-mobile-nav") {
    state.docsMobileNavOpen = !state.docsMobileNavOpen;
    const rail = document.getElementById("docs-nav-rail");
    if (rail) {
      rail.classList.toggle("is-open", state.docsMobileNavOpen);
      button.setAttribute("aria-expanded", state.docsMobileNavOpen ? "true" : "false");
      const spans = button.querySelectorAll("span");
      if (spans[1]) spans[1].textContent = state.docsMobileNavOpen ? wwText("Recolher", "Collapse") : wwText("Expandir", "Expand");
      if (state.docsMobileNavOpen) {
        document.getElementById("docs-search")?.focus();
      }
      lastHtml = docsView();
      return;
    }
    state.focusId = "toggle-docs-mobile-nav";
    render();
    return;
  }
  if (action === "toggle-mermaid-src") {
    const idx = button.dataset.mermaidIdx;
    const pre = document.getElementById(`mm-src-${idx}`);
    if (pre) {
      const willOpen = pre.hasAttribute("hidden");
      if (willOpen) pre.removeAttribute("hidden");
      else pre.setAttribute("hidden", "");
      button.setAttribute("aria-expanded", willOpen ? "true" : "false");
      button.classList.toggle("is-open", willOpen);
    }
    return;
  }
  if (action === "copy-doc-code") {
    const idx = Number(button.dataset.codeIdx);
    const raw = Number.isInteger(idx) && docCodeBlocks[idx] !== undefined ? docCodeBlocks[idx] : "";
    copyTextToClipboard(raw).then(() => {
      button.classList.add("is-copied");
      const labelEl = button.querySelector("span");
      if (labelEl) labelEl.textContent = wwText("Copiado", "Copied");
      announce(wwText("Código copiado para a área de transferência.", "Code copied to the clipboard."));
      window.setTimeout(() => {
        button.classList.remove("is-copied");
        if (labelEl) labelEl.textContent = wwText("Copiar", "Copy");
      }, 1600);
    });
  }
});

document.body.addEventListener("change", (event) => {
  const target = event.target;
  if (target && target.id === "wally-workspace-select") {
    setActiveWorkspace(target.value, true);
    return;
  }
  if (typeof handlePlatformExtensionsChange === "function" && handlePlatformExtensionsChange(target, event)) {
    return;
  }
  if (target.id === "wally-import-file") {
    const file = target.files && target.files[0];
    if (file) handleImportWallyJsonFile(file);
    target.value = "";
    return;
  }
  if (target.matches("[data-need-index]")) {
    toggleNeed(Number(target.dataset.needIndex), target.dataset.needKey, target.checked);
    return;
  }
  if (target.id === "webhook-provider") {
    const configured = configuredScmProviders();
    const next = target.value || "";
    state.webhookProvider = configured.includes(next) ? next : (configured[0] || "");
    state.focusId = "webhook-provider";
    render();
    return;
  }
  if (target.id === "secret-type") {
    const nameEl = document.getElementById("secret-name");
    const valEl = document.getElementById("secret-value");
    const pipesEl = document.getElementById("secret-pipelines");
    const branchesEl = document.getElementById("secret-branches");
    const knownEl = document.getElementById("secret-known-hosts");
    if (nameEl) state.secretDraft.name = nameEl.value;
    if (valEl) state.secretDraft.value = valEl.value;
    if (pipesEl) state.secretDraft.pipelines = pipesEl.value;
    if (branchesEl) state.secretDraft.branches = branchesEl.value;
    if (knownEl) state.secretDraft.knownHosts = knownEl.value;
    state.secretDraft.type = target.value;
    state.focusId = "secret-type";
    render();
    return;
  }
  if (rememberTriggerParam(target)) {
    return;
  }
  if (target.id === "trigger-branch") {
    state.triggerModal.revision = target.value || "main";
    state.triggerModal.customRevision = false;
    return;
  }
  if (target.id === "trigger-custom-rev") {
    state.triggerModal.customRevision = Boolean(target.checked);
    if (!state.triggerModal.customRevision) {
      const branches = orderedTriggerBranches(state.triggerModal.branches);
      state.triggerModal.revision = branches.includes(state.triggerModal.revision) ? state.triggerModal.revision : "main";
      state.focusId = "trigger-branch";
    } else {
      state.focusId = "trigger-revision";
    }
    render();
    return;
  }
  if (target.id === "salus-mint-grant-type") {
    state.mintDraft.grantType = target.value || "client_credentials";
    state.focusId = "salus-mint-grant-type";
    render();
    return;
  }
  if (target.matches("[data-user-perm]")) {
    toggleUserModalPerm(target.dataset.userPerm, target.checked);
    return;
  }
  if (target.id === "notif-kind") {
    state.notificationDraft.kind = ["discord", "webhook", "slack"].includes(target.value) ? target.value : "discord";
    state.notificationDraft.dirty = true;
    const urlInput = document.getElementById("notif-url");
    if (urlInput) {
      urlInput.placeholder = notificationUrlPlaceholder(state.vaultNotification, state.notificationDraft.kind);
    }
    return;
  }
  if (target.id === "headless-disable-cookie") {
    state.headlessModal.disableCookieAuth = Boolean(target.checked);
    return;
  }
  if (target.id === "storage-cold-archive") {
    state.storageDraft.cold_archive_enabled = Boolean(target.checked);
    state.storageDraft.dirty = true;
    state.focusId = "storage-cold-archive";
    render();
    return;
  }
  if (target.id === "runner-edit-state") {
    state.runnerEditModal.state = target.value === "draining" ? "draining" : "active";
    return;
  }
  if (target.matches("[data-iam-field]") && target.type === "checkbox") {
    const field = target.dataset.iamField;
    state.iamDraft[field] = Boolean(target.checked);
    state.iamDraft.dirty = true;
    return;
  }
  if (target.id === "notif-enabled") {
    state.notificationDraft.enabled = Boolean(target.checked);
    state.notificationDraft.dirty = true;
    return;
  }
  if (target.matches("[data-notif-event]")) {
    const evKey = target.dataset.notifEvent;
    const set = new Set(Array.isArray(state.notificationDraft.events) ? state.notificationDraft.events : []);
    if (target.checked) set.add(evKey);
    else set.delete(evKey);
    state.notificationDraft.events = [...set];
    state.notificationDraft.dirty = true;
    return;
  }
  if (target.matches("[data-vault-pipe]")) {
    const provider = target.dataset.vaultPipe;
    const item = state.vaultIntegrations.find((entry) => entry.provider === provider);
    if (!item) return;
    const d = ensureConnectorDraft(item);
    d.pipelineId = target.value || "<ID>";
    const codeEl = document.getElementById(`wh-url-${provider}`);
    if (codeEl) {
      const nextUrl = connectorWebhookFullUrl(provider, d.pipelineId);
      codeEl.textContent = nextUrl;
      codeEl.title = nextUrl;
    }
    return;
  }
  if (target.id === "studio-bind-provider") {
    draft.bindProvider = target.value || "";
    if (!draft.bindProvider) {
      draft.bindOrigin = "studio";
    } else if (configuredScmProviders().includes(draft.bindProvider)) {
      state.webhookProvider = draft.bindProvider;
    }
    draft.dirty = true;
    state.focusId = "studio-bind-provider";
    render();
    return;
  }
  if (target.id === "studio-bind-origin") {
    draft.bindOrigin = (target.value === "git" && draft.bindProvider && String(draft.bindRepo || "").trim())
      ? "git"
      : "studio";
    draft.dirty = true;
    return;
  }
  if (target.matches("[data-step-approval-field]")) {
    const field = target.dataset.stepApprovalField;
    if (field === "forbid_trigger_author") {
      const idx = state.studioStepIndex;
      if (idx === null || !draft.steps[idx]) return;
      const step = draft.steps[idx];
      const pol = readApprovalPolicyFields(step.approval);
      pol.forbid_trigger_author = Boolean(target.checked);
      const hasCustom = pol.forbid_trigger_author || pol.roles.length > 0 || pol.timeout_minutes !== "" || Object.keys(pol.extra).length > 0 || step.approvalWasObject;
      if (hasCustom) {
        const nextObj = { ...pol.extra, roles: pol.roles, forbid_trigger_author: pol.forbid_trigger_author };
        if (pol.timeout_minutes !== "" && Number.isInteger(Number(pol.timeout_minutes))) {
          nextObj.timeout_minutes = Number(pol.timeout_minutes);
        }
        step.approval = nextObj;
        step.savedApprovalPolicy = cloneJsonValue(nextObj);
      } else {
        step.approval = true;
        step.savedApprovalPolicy = null;
      }
      draft.dirty = true;
      draft.text = JSON.stringify(readDoc(), null, 2);
      state.focusId = "step-approval-sod";
      render();
      return;
    }
  }
  if (target.matches("[data-step-with-key]")) {
    const idx = clampStudioStepIndex();
    const withKey = String(target.dataset.stepWithKey || "").trim();
    const withType = String(target.dataset.stepWithType || "string").toLowerCase();
    if (idx !== null && draft.steps[idx] && withKey && (withType === "boolean" || withType === "choice")) {
      updateStepWithEntry(draft.steps[idx], withKey, withType, target);
    }
    return;
  }
  if (target.id === "step-uses") {
    const idx = clampStudioStepIndex();
    if (idx !== null && draft.steps[idx]) {
      const step = draft.steps[idx];
      step.uses = String(target.value || "").trim();
      if (!step.uses) {
        step.with = null;
        if (!String(step.commands || "").trim()) {
          step.commands = "echo ok";
          step.commandsList = null;
        }
        draft.dirty = true;
        draft.text = JSON.stringify(readDoc(), null, 2);
        state.focusId = "step-commands";
        render();
        return;
      }
      const matched = lookupLoadedPluginForUses(step.uses);
      if (matched && typeof buildDefaultWithForPlugin === "function") {
        step.with = buildDefaultWithForPlugin(matched, step.with);
      }
      draft.dirty = true;
      syncStudioJsonAndBoard();
      const slot = document.getElementById("step-inspector-slot");
      if (slot) slot.innerHTML = stepInspectorHtml();
      document.getElementById("step-uses")?.focus();
    }
    return;
  }
  if (target.matches("[data-step-field]")) {
    const field = target.dataset.stepField;
    const idx = state.studioStepIndex;
    if (idx === null || !draft.steps[idx]) return;
    const step = draft.steps[idx];
    if (field === "approval") {
      if (target.checked) {
        step.approval = step.savedApprovalPolicy ? cloneJsonValue(step.savedApprovalPolicy) : true;
      } else {
        if (step.approval && typeof step.approval === "object" && !Array.isArray(step.approval)) {
          step.savedApprovalPolicy = cloneJsonValue(step.approval);
          step.approvalWasObject = true;
        }
        step.approval = false;
      }
      if (!step.approval && !String(step.commands || "").trim()) {
        step.commands = "echo ok";
      }
      draft.dirty = true;
      draft.text = JSON.stringify(readDoc(), null, 2);
      state.focusId = "step-approval";
      render();
      return;
    }
    if (field === "continue_on_error") {
      step.continue_on_error = target.checked;
      draft.dirty = true;
      syncStudioJsonAndBoard();
      return;
    }
    if (field === "if") {
      step.if = target.value;
      draft.dirty = true;
      syncStudioJsonAndBoard();
      return;
    }
    if (field === "provider") {
      const next = target.value || "";
      const configured = configuredScmProviders();
      if (next && !configured.includes(next) && next !== step.provider) {
        state.focusId = "step-provider";
        render();
        return;
      }
      step.provider = next;
      if (!step.provider) {
        step.repo = "";
      } else {
        state.studioStepAdvancedOpen = true;
      }
      draft.dirty = true;
      draft.text = JSON.stringify(readDoc(), null, 2);
      state.focusId = "step-provider";
      render();
      if (step.provider && catalogAvailableFor(step.provider) && !String(step.repo || "").trim()) {
        openGitlabCatalog("step-repo", step.provider);
      }
    }
  }
});

document.body.addEventListener("input", (event) => {
  const target = event.target;
  if (typeof handlePlatformExtensionsInput === "function" && handlePlatformExtensionsInput(target, event)) {
    return;
  }
  if (target.id === "mkt-hub-search") {
    if (state.marketplaceHub) state.marketplaceHub.search = target.value;
    if (typeof updateMarketplaceTabResultsDom === "function") updateMarketplaceTabResultsDom();
    return;
  }
  if (target.id === "mkt-plugin-search") {
    if (state.marketplaceHub) state.marketplaceHub.pluginSearch = target.value;
    if (typeof updatePluginsTabResultsDom === "function") updatePluginsTabResultsDom();
    return;
  }
  if (target.id === "mkt-instantiate-name") {
    if (state.marketplaceHub) state.marketplaceHub.instantiateName = target.value;
    return;
  }
  if (target.id === "step-with-new-key") {
    state.stepWithNewKey = target.value;
    return;
  }
  if (target.matches("[data-step-with-key]")) {
    const withType = String(target.dataset.stepWithType || "string").toLowerCase();
    if (withType === "boolean" || withType === "choice") return;
    const idx = clampStudioStepIndex();
    const withKey = String(target.dataset.stepWithKey || "").trim();
    if (idx !== null && draft.steps[idx] && withKey) {
      updateStepWithEntry(draft.steps[idx], withKey, withType, target);
    }
    return;
  }
  if (target.id === "pipe-search") {
    state.pipeSearch = target.value;
    updatePipelinesDom(false);
    return;
  }
  if (target.id === "run-search") {
    state.runSearch = target.value;
    updateJobsDom(false);
    return;
  }
  if (target.id === "log-filter") {
    state.logFilter = target.value;
    if (logFilterTimer) window.clearTimeout(logFilterTimer);
    logFilterTimer = window.setTimeout(() => {
      logFilterTimer = null;
      updateLogDockDom(false);
    }, 140);
    return;
  }
  if (target.id === "step-needs-filter") {
    state.studioNeedsFilter = target.value;
    const idx = clampStudioStepIndex();
    const candEl = document.getElementById("inspector-needs-candidates");
    if (candEl && idx !== null) {
      candEl.innerHTML = renderInspectorNeedsCandidatesHtml(idx);
    }
    return;
  }
  if (target.id === "secret-pipelines") {
    state.secretDraft.pipelines = target.value;
    return;
  }
  if (target.id === "secret-branches") {
    state.secretDraft.branches = target.value;
    return;
  }
  if (target.id === "secret-type") {
    const nameEl = document.getElementById("secret-name");
    const valEl = document.getElementById("secret-value");
    const pipesEl = document.getElementById("secret-pipelines");
    const branchesEl = document.getElementById("secret-branches");
    const knownEl = document.getElementById("secret-known-hosts");
    if (nameEl) state.secretDraft.name = nameEl.value;
    if (valEl) state.secretDraft.value = valEl.value;
    if (pipesEl) state.secretDraft.pipelines = pipesEl.value;
    if (branchesEl) state.secretDraft.branches = branchesEl.value;
    if (knownEl) state.secretDraft.knownHosts = knownEl.value;
    state.secretDraft.type = target.value;
    state.focusId = "secret-type";
    render();
    return;
  }
  if (target.id === "secret-known-hosts") {
    state.secretDraft.knownHosts = target.value;
    return;
  }
  if (target.id === "gate-actor") {
    state.gateDraft.actor = target.value;
    return;
  }
  if (target.id === "gate-note") {
    state.gateDraft.note = target.value;
    return;
  }
  if (target.id === "trigger-revision") {
    state.triggerModal.revision = target.value;
    return;
  }
  if (rememberTriggerParam(target)) {
    return;
  }
  if (target.id === "trigger-env") {
    state.triggerModal.envText = target.value;
    return;
  }
  if (target.id === "cmdk-input") {
    state.cmdkQuery = target.value;
    state.cmdkIndex = 0;
    updateCmdkListDom();
    return;
  }
  if (target.id === "gitlab-catalog-search") {
    state.gitlabCatalog.search = target.value;
    return;
  }
  if (target.id === "gitlab-catalog-filepath") {
    state.gitlabCatalog.filePath = target.value;
    return;
  }
  if (target.id === "studio-bind-repo") {
    draft.bindRepo = target.value;
    const originSel = document.getElementById("studio-bind-origin");
    if (originSel) {
      const hasTarget = Boolean(draft.bindProvider && String(draft.bindRepo || "").trim());
      originSel.disabled = !hasTarget || draft.bindBusy;
      if (!hasTarget) {
        draft.bindOrigin = "studio";
        originSel.value = "studio";
      }
    }
    const triggersPillsEl = document.getElementById("studio-triggers-pills");
    if (triggersPillsEl) triggersPillsEl.innerHTML = studioTriggersPillsHtml();
    draft.dirty = true;
    return;
  }
  if (target.id === "studio-bind-filepath") {
    draft.bindFilePath = target.value;
    draft.dirty = true;
    return;
  }
  if (target.id === "docs-search") {
    state.docsSearch = target.value;
    updateDocsNavDom();
    return;
  }
  if (target.id === "admin-token-input") {
    state.adminTokenDraft = target.value;
    return;
  }
  if (target.id === "gate-bearer-input") {
    state.loginDraft.bearerToken = target.value;
    return;
  }
  if (target.id === "headless-confirm-input") {
    state.headlessModal.confirmText = target.value;
    const submitBtn = document.querySelector('[data-focus-id="submit-headless-modal"]');
    if (submitBtn) {
      submitBtn.disabled = String(target.value || "").trim() !== "HEADLESS" || Boolean(state.headlessModal.busy);
    }
    return;
  }
  if (target.id === "storage-keep-runs") {
    const parsed = Number(target.value);
    state.storageDraft.default_pipeline_keep_runs = target.value === ""
      ? ""
      : (Number.isFinite(parsed) ? Math.min(200, Math.max(1, Math.round(parsed))) : 20);
    const wasDirty = state.storageDraft.dirty;
    state.storageDraft.dirty = true;
    if (!wasDirty) {
      state.focusId = "storage-keep-runs";
      render();
    }
    return;
  }
  if (target.id === "runner-modal-name") {
    state.runnerModal.name = target.value;
    return;
  }
  if (target.id === "runner-modal-tags") {
    state.runnerModal.tags = target.value;
    return;
  }
  if (target.id === "runner-modal-slots") {
    state.runnerModal.slots = target.value;
    return;
  }
  if (target.id === "runner-edit-name") {
    state.runnerEditModal.name = target.value;
    return;
  }
  if (target.id === "runner-edit-tags") {
    state.runnerEditModal.tags = target.value;
    return;
  }
  if (target.matches("[data-iam-field]") && target.type !== "checkbox") {
    const field = target.dataset.iamField;
    state.iamDraft[field] = target.value;
    state.iamDraft.dirty = true;
    if (field === "client_secret" && target.value.trim() !== "") {
      state.iamDraft.clear_client_secret = false;
    }
    return;
  }
  if (target.id === "salus-login-email") {
    const prevEmail = state.loginDraft.email;
    state.loginDraft.email = target.value;
    if (state.loginMfaRequired && target.value !== prevEmail) {
      state.loginMfaRequired = false;
      state.loginDraft.totp = "";
      state.loginGateNotice = "";
      state.loginGateError = "";
      render();
      const refreshedEmail = document.getElementById("salus-login-email");
      if (refreshedEmail) refreshedEmail.focus();
    }
    return;
  }
  if (target.id === "salus-login-password") {
    state.loginDraft.password = target.value;
    return;
  }
  if (target.id === "salus-login-totp") {
    state.loginDraft.totp = target.value;
    return;
  }
  if (target.id === "manager-user-search") {
    state.managerUserSearch = target.value;
    updateManagerUsersDom();
    return;
  }
  if (target.id === "user-modal-name") {
    state.userModal.displayName = target.value;
    return;
  }
  if (target.id === "user-modal-email") {
    state.userModal.email = target.value;
    return;
  }
  if (target.id === "user-modal-password") {
    state.userModal.password = target.value;
    return;
  }
  if (target.id === "salus-mint-scope") {
    state.mintDraft.scope = target.value;
    return;
  }
  if (target.id === "salus-mint-audience") {
    state.mintDraft.audience = target.value;
    state.mintDraft.audienceDirty = true;
    return;
  }
  if (target.id === "salus-mint-client-id") {
    state.mintDraft.clientId = target.value;
    return;
  }
  if (target.id === "salus-mint-client-secret") {
    state.mintDraft.clientSecret = target.value;
    return;
  }
  if (target.id === "salus-mint-subject-token") {
    state.mintDraft.subjectToken = target.value;
    return;
  }
  if (target.id === "salus-inspect-token") {
    state.inspectDraft.token = target.value;
    return;
  }
  if (target.matches("[data-conn-provider]")) {
    const provider = target.dataset.connProvider;
    const field = target.dataset.connField;
    const item = state.vaultIntegrations.find((entry) => entry.provider === provider);
    if (item && field) {
      const d = ensureConnectorDraft(item);
      d[field] = target.value;
      if (field === "base_url") d.baseDirty = true;
    }
    return;
  }
  if (target.id === "secret-name") {
    const pos = typeof target.selectionStart === "number" ? target.selectionStart : null;
    const normalized = target.value.toUpperCase().replace(/[^A-Z0-9_]/g, "_");
    if (target.value !== normalized) {
      target.value = normalized;
      if (pos !== null) {
        try {
          target.setSelectionRange(pos, pos);
        } catch (_err) {
          // Ignore selection error
        }
      }
    }
    state.secretDraft.name = normalized;
    return;
  }
  if (target.id === "secret-value") {
    state.secretDraft.value = target.value;
    return;
  }
  if (target.id === "notif-url") {
    state.notificationDraft.url = target.value;
    state.notificationDraft.dirty = true;
    return;
  }
  if (target.id === "notif-secret") {
    state.notificationDraft.signing_secret = target.value;
    if (target.value.trim() !== "") state.notificationDraft.clear_signing_secret = false;
    state.notificationDraft.dirty = true;
    return;
  }
  if (target.id === "pipeline-name") {
    draft.name = target.value;
    draft.dirty = true;
    syncStudioJsonAndBoard();
    return;
  }
  if (target.id === "every-seconds") {
    draft.every_seconds = target.value;
    draft.dirty = true;
    syncStudioJsonAndBoard();
    return;
  }
  if (target.id === "pipeline-branches") {
    draft.branches = target.value;
    draft.dirty = true;
    syncStudioJsonAndBoard();
    return;
  }
  if (target.matches("[data-step-approval-field]")) {
    const field = target.dataset.stepApprovalField;
    if (field === "forbid_trigger_author") return;
    const idx = state.studioStepIndex;
    if (idx === null || !draft.steps[idx]) return;
    const step = draft.steps[idx];
    const pol = readApprovalPolicyFields(step.approval);
    if (field === "timeout_minutes") {
      const raw = String(target.value || "").trim();
      pol.timeout_minutes = raw === "" ? "" : Number(raw);
    } else if (field === "roles") {
      pol.roles = listField(target.value);
    }
    const hasCustom = pol.forbid_trigger_author || pol.roles.length > 0 || pol.timeout_minutes !== "" || Object.keys(pol.extra).length > 0 || step.approvalWasObject;
    if (hasCustom) {
      const nextObj = { ...pol.extra, roles: pol.roles, forbid_trigger_author: pol.forbid_trigger_author };
      if (pol.timeout_minutes !== "" && Number.isFinite(Number(pol.timeout_minutes))) {
        nextObj.timeout_minutes = Number(pol.timeout_minutes);
      }
      step.approval = nextObj;
      step.savedApprovalPolicy = cloneJsonValue(nextObj);
    } else {
      step.approval = true;
      step.savedApprovalPolicy = null;
    }
    draft.dirty = true;
    syncStudioJsonAndBoard();
    return;
  }
  if (target.matches("[data-step-field]")) {
    const field = target.dataset.stepField;
    if (["approval", "continue_on_error", "if", "provider"].includes(field)) return;
    const idx = state.studioStepIndex;
    if (idx === null || !draft.steps[idx]) return;
    const step = draft.steps[idx];
    if (field === "key") {
      const oldKey = String(step.key || "").trim();
      const nextKey = target.value.trim();
      step.key = target.value;
      const duplicate = draft.steps.some((other, otherIdx) => otherIdx !== idx && String(other.key || "").trim() === nextKey);
      if (oldKey && nextKey && oldKey !== nextKey && !duplicate && /^[a-z0-9][a-z0-9_-]{0,63}$/.test(nextKey)) {
        draft.steps.forEach((other, otherIdx) => {
          if (otherIdx === idx) return;
          const updatedNeeds = listField(other.needs).map((need) => (need === oldKey ? nextKey : need));
          other.needs = updatedNeeds.join(", ");
        });
      }
    } else if (field === "timeout_seconds") {
      step.timeout_seconds = target.value === "" ? "" : Number(target.value);
    } else {
      step[field] = target.value;
      if (field === "commands") step.commandsList = null;
    }
    draft.dirty = true;
    syncStudioJsonAndBoard();
    return;
  }
  if (target.id !== "pipeline-json") return;
  draft.text = target.value;
  draft.dirty = true;
  const error = document.getElementById("json-error");
  try {
    const doc = parseWallyJsonc(draft.text);
    if (!hasPipelineStepsOrJobsField(doc)) {
      throw new Error("MISSING_STEPS_OR_JOBS");
    }
    writeDoc(doc, true);
    const nameEl = document.getElementById("pipeline-name");
    if (nameEl && nameEl.value !== draft.name) nameEl.value = draft.name;
    const everyEl = document.getElementById("every-seconds");
    if (everyEl && everyEl.value !== String(draft.every_seconds || "")) everyEl.value = draft.every_seconds || "";
    const branchesEl = document.getElementById("pipeline-branches");
    if (branchesEl && branchesEl.value !== draft.branches) branchesEl.value = draft.branches;
    const triggersPillsEl = document.getElementById("studio-triggers-pills");
    if (triggersPillsEl) triggersPillsEl.innerHTML = studioTriggersPillsHtml();
    const activeIdx = clampStudioStepIndex();
    if (activeIdx !== null && draft.steps[activeIdx] && String(draft.steps[activeIdx].provider || "").trim() && !String(draft.steps[activeIdx].repo || "").trim()) {
      state.studioStepAdvancedOpen = true;
    }
    const board = document.getElementById("board");
    if (board) board.innerHTML = boardNodes();
    const stages = document.getElementById("stage-overview");
    if (stages) stages.innerHTML = stageOverviewHtml(readDoc());
    const edges = document.getElementById("board-edges");
    if (edges) edges.innerHTML = boardEdgesHtml(readDoc());
    const inspectorSlot = document.getElementById("step-inspector-slot");
    if (inspectorSlot) inspectorSlot.innerHTML = stepInspectorHtml();
    const jsonStatusEl = document.getElementById("json-valid-pill");
    if (jsonStatusEl) {
      const normalizedDoc = readDoc();
      const { cols, hasCycle } = analyzeDag(normalizedDoc.steps);
      jsonStatusEl.textContent = hasCycle
        ? wwText("Ciclo detectado nas dependências", "Cycle detected in dependencies")
        : `${wwText("JSON válido ·", "Valid JSON ·")} ${normalizedDoc.steps.length} steps · ${cols.length} ${wwText("estágios", "stages")}`;
      jsonStatusEl.classList.toggle("is-bad", hasCycle);
    }
    target.setAttribute("aria-invalid", "false");
    if (error) error.textContent = "";
  } catch (failure) {
    target.setAttribute("aria-invalid", "true");
    const jsonStatusEl = document.getElementById("json-valid-pill");
    if (jsonStatusEl) {
      jsonStatusEl.textContent = wwText("JSON/JSONC inválido", "Invalid JSON/JSONC");
      jsonStatusEl.classList.add("is-bad");
    }
    if (error) {
      error.textContent = failure.message === "MISSING_STEPS_OR_JOBS"
        ? wwText("O documento precisa declarar jobs (mapa) ou steps (lista).", "The document must declare jobs (map) or steps (list).")
        : wwText("JSON/JSONC inválido", "Invalid JSON/JSONC");
    }
  }
});

document.body.addEventListener("dragstart", (event) => {
  const node = event.target.closest(".drag-handle");
  if (!node) return;
  event.dataTransfer.setData("text/plain", node.dataset.stepIndex);
  event.dataTransfer.effectAllowed = "move";
});

document.body.addEventListener("dragover", (event) => {
  if (event.target.closest("#board")) event.preventDefault();
});

document.body.addEventListener("drop", (event) => {
  if (!event.target.closest("#board")) return;
  event.preventDefault();
  const from = Number(event.dataTransfer.getData("text/plain"));
  const target = event.target.closest("[data-step-index]");
  if (!target || Number.isNaN(from)) return;
  const to = Number(target.dataset.stepIndex);
  const doc = readDoc();
  if (!doc.steps[from] || !doc.steps[to]) return;
  if (target.dataset.drop === "need") {
    if (from === to) return;
    if (computeDownstreamKeys(doc.steps, doc.steps[to].key).has(doc.steps[from].key)) {
      announce(wwText("Dependência bloqueada para evitar ciclo no DAG.", "Dependency blocked to avoid a cycle in the DAG."));
      return;
    }
    const needs = new Set(doc.steps[to].needs || []);
    needs.add(doc.steps[from].key);
    doc.steps[to].needs = [...needs].filter((key) => key && key !== doc.steps[to].key);
  } else if (from !== to) {
    const [item] = doc.steps.splice(from, 1);
    doc.steps.splice(to, 0, item);
    if (state.studioStepIndex === from) state.studioStepIndex = to;
    else if (from < state.studioStepIndex && to >= state.studioStepIndex) state.studioStepIndex -= 1;
    else if (from > state.studioStepIndex && to <= state.studioStepIndex) state.studioStepIndex += 1;
  } else {
    return;
  }
  writeDoc(doc, false);
  draft.dirty = true;
  render();
});

function isEditableElement(el) {
  if (!el || !el.tagName) return false;
  const tag = el.tagName.toUpperCase();
  return tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT" || el.isContentEditable;
}

document.body.addEventListener("keydown", (event) => {
  if (state.authBootstrapping || isAuthGateActive()) {
    return;
  }

  if ((event.ctrlKey || event.metaKey) && !event.altKey && String(event.key || "").toLowerCase() === "k") {
    event.preventDefault();
    toggleCommandPalette();
    return;
  }

  if (state.cmdkOpen) {
    if (event.key === "Escape") {
      event.preventDefault();
      closeCommandPalette();
      return;
    }
    if (event.key === "ArrowDown" || event.key === "ArrowUp") {
      event.preventDefault();
      const items = buildCmdkItems();
      if (items.length > 0) {
        const delta = event.key === "ArrowDown" ? 1 : -1;
        state.cmdkIndex = (state.cmdkIndex + delta + items.length) % items.length;
        updateCmdkListDom();
      }
      return;
    }
    if (event.key === "Enter") {
      event.preventDefault();
      executeCmdkItem(state.cmdkIndex);
      return;
    }
    return;
  }

  if (state.marketplaceHub && state.marketplaceHub.open && typeof handleMarketplaceHubKeydown === "function") {
    if (handleMarketplaceHubKeydown(event)) return;
  }
  if (typeof handlePlatformExtensionsKeydown === "function" && handlePlatformExtensionsKeydown(event)) {
    return;
  }
  if (typeof handleMcpStationKeydown === "function" && handleMcpStationKeydown(event)) {
    return;
  }

  if (event.key === "Enter" && event.target && event.target.id === "step-with-new-key") {
    event.preventDefault();
    addCustomStepWithEntry();
    return;
  }

  if (state.gitlabCatalog && state.gitlabCatalog.open) {
    if (event.key === "Escape" && !state.gitlabCatalog.blobBusy) {
      event.preventDefault();
      closeGitlabCatalog();
      return;
    }
    if (event.key === "Enter" && event.target && event.target.id === "gitlab-catalog-search") {
      event.preventDefault();
      loadGitlabCatalog(1);
      return;
    }
    if (event.key === "Enter" && event.target && event.target.id === "gitlab-catalog-filepath") {
      event.preventDefault();
      state.gitlabCatalog.filePath = normalizeManifestFilePath(event.target.value);
      inspectGitlabCatalogBadges();
      return;
    }
    return;
  }

  if (state.userModal && state.userModal.open) {
    if (event.key === "Escape" && !state.userModal.busy) {
      event.preventDefault();
      closeUserModal();
    }
    return;
  }

  if (state.headlessModal && state.headlessModal.open) {
    if (event.key === "Escape" && !state.headlessModal.busy && typeof closeHeadlessModal === "function") {
      event.preventDefault();
      closeHeadlessModal();
    }
    return;
  }

  if (state.runnerModal && state.runnerModal.open) {
    if (event.key === "Escape" && !state.runnerModal.busy && typeof closeRunnerModal === "function") {
      event.preventDefault();
      closeRunnerModal();
    }
    return;
  }

  if (state.runnerEditModal && state.runnerEditModal.open) {
    if (event.key === "Escape" && !state.runnerEditModal.busy && typeof closeRunnerEditModal === "function") {
      event.preventDefault();
      closeRunnerEditModal();
    }
    return;
  }

  if (state.studioFileMenuOpen) {
    if (event.key === "Escape") {
      event.preventDefault();
      const scope = state.studioFileMenuScope === "json" ? "json" : "board";
      closeStudioFileMenuDom();
      document.querySelector(`[data-focus-id="studio-file-menu-${scope}"]`)?.focus();
      return;
    }
    if ((event.key === "ArrowDown" || event.key === "ArrowUp") && event.target && event.target.closest && event.target.closest(".studio-file-menu-wrap")) {
      const wrap = event.target.closest(".studio-file-menu-wrap");
      const items = wrap ? [...wrap.querySelectorAll(".studio-file-menu:not([hidden]) .studio-file-menu-item")] : [];
      if (items.length > 0) {
        event.preventDefault();
        const curIdx = items.indexOf(event.target);
        const nextIdx = curIdx === -1
          ? (event.key === "ArrowDown" ? 0 : items.length - 1)
          : (curIdx + (event.key === "ArrowDown" ? 1 : -1) + items.length) % items.length;
        items[nextIdx]?.focus();
        return;
      }
    }
  }

  if (state.triggerModal.open) {
    if (event.key === "Escape" && !state.triggerModal.busy) {
      event.preventDefault();
      closeTriggerModal();
    }
    return;
  }

  const mgrTabBtn = event.target && event.target.closest && event.target.closest(".manager-tab[role='tab']");
  if (mgrTabBtn && (event.key === "ArrowLeft" || event.key === "ArrowRight")) {
    event.preventDefault();
    const tabOrder = typeof availableManagerTabs === "function"
      ? availableManagerTabs()
      : ["users", "tokens", "provider", "connectivity"];
    const curActive = typeof activeManagerTab === "function" ? activeManagerTab() : state.managerTab;
    const curIdx = Math.max(0, tabOrder.indexOf(curActive));
    const delta = event.key === "ArrowRight" ? 1 : -1;
    const nextTab = tabOrder[(curIdx + delta + tabOrder.length) % tabOrder.length];
    state.managerTab = nextTab;
    state.authError = "";
    state.authNotice = "";
    state.focusId = `mgr-tab-${nextTab}`;
    render();
    const caps = effectiveAuthCapabilities(state.authSession);
    if (nextTab === "users" && caps.users_crud && !state.salusUsersLoaded && !state.salusUsersLoading) {
      loadSalusUsers(true);
    } else if (nextTab === "provider" && !state.iamConfig && typeof loadIamConfig === "function") {
      loadIamConfig(false).then(() => render());
    } else if (nextTab === "connectivity" && caps.probes && !state.authConnectivity && !state.authConnectivityBusy) {
      runSalusConnectivity(true);
    }
    return;
  }

  if (event.key === "/" && !event.ctrlKey && !event.metaKey && !event.altKey && !isEditableElement(event.target)) {
    const searchTarget = document.getElementById("ext-search-input")
      || document.getElementById("manager-user-search")
      || document.getElementById("docs-search")
      || document.getElementById("log-filter")
      || document.getElementById("run-search")
      || document.getElementById("pipe-search");
    if (searchTarget) {
      event.preventDefault();
      searchTarget.focus();
      if (typeof searchTarget.select === "function") searchTarget.select();
      return;
    }
  }

  if (event.key === "Escape" && !event.ctrlKey && !event.metaKey && !event.altKey) {
    if (route() === "jobs" && state.selected) {
      if (state.selected.stepKey || state.selected.jobId) {
        event.preventDefault();
        const prevKey = state.selected.stepKey;
        const prevTrigger = state.selected.triggerId;
        state.selected = { ...state.selected, jobId: null, stepKey: null };
        state.logFilter = "";
        state.focusId = prevTrigger && prevKey ? `card-${prevTrigger}-${prevKey}` : "andamento";
        announce(wwText("Log fechado.", "Log closed."));
        render();
        return;
      }
      if (state.selected.triggerId) {
        event.preventDefault();
        const prevTrigger = state.selected.triggerId;
        state.selected = null;
        state.focusId = `open-${prevTrigger}`;
        announce(wwText("Detalhe do disparo fechado.", "Run detail closed."));
        render();
        return;
      }
    }
    if ((route() === "new" || route() === "edit") && state.inspectKey) {
      event.preventDefault();
      const prevInspect = state.inspectKey;
      state.inspectKey = "";
      state.focusId = `inspect-${prevInspect}`;
      render();
      return;
    }
    if (route() === "integracoes" && state.adminPanelOpen) {
      event.preventDefault();
      state.adminPanelOpen = false;
      state.focusId = "toggle-admin-panel";
      announce(wwText("Painel Token Admin fechado.", "Admin token panel closed."));
      render();
      return;
    }
    if (route() === "integracoes" && state.activeVaultTarget) {
      event.preventDefault();
      const prev = state.activeVaultTarget;
      state.activeVaultTarget = null;
      state.vaultNotice = "";
      state.vaultError = "";
      state.focusId = `vault-tile-${prev}`;
      announce(wwText("Configuração fechada.", "Settings closed."));
      render();
      return;
    }
    if (route() === "docs" && state.adminPanelOpen) {
      event.preventDefault();
      state.adminPanelOpen = false;
      state.focusId = "toggle-admin-panel";
      announce(wwText("Painel Token Admin fechado.", "Admin token panel closed."));
      render();
      return;
    }
    if (route() === "docs" && state.docsMobileNavOpen) {
      event.preventDefault();
      state.docsMobileNavOpen = false;
      state.focusId = "toggle-docs-mobile-nav";
      render();
      return;
    }
  }

  const vaultTile = event.target.closest && event.target.closest(".vault-icon-tile");
  if (vaultTile && (event.key === "ArrowLeft" || event.key === "ArrowRight")) {
    const tiles = [...document.querySelectorAll(".vault-icon-tile")];
    const idx = tiles.indexOf(vaultTile);
    if (idx !== -1 && tiles.length > 1) {
      event.preventDefault();
      const nextIdx = (idx + (event.key === "ArrowRight" ? 1 : -1) + tiles.length) % tiles.length;
      tiles[nextIdx]?.focus();
      return;
    }
  }

  if (event.target.id === "andamento" && ["ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown"].includes(event.key)) {
    const first = document.querySelector(".run-card");
    if (!first) return;
    event.preventDefault();
    openJob(first.dataset.id, first.dataset.pipeline, first.dataset.step);
    return;
  }
  const card = event.target.closest && event.target.closest(".run-card");
  if (card && ["ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown"].includes(event.key)) {
    event.preventDefault();
    moveGraph(Number(card.dataset.col), Number(card.dataset.row), event.key);
    return;
  }
  if (!event.altKey || (event.key !== "ArrowLeft" && event.key !== "ArrowRight")) return;
  const node = event.target.closest && event.target.closest(".node");
  if (!node) return;
  event.preventDefault();
  moveStep(Number(node.dataset.stepIndex), event.key === "ArrowLeft" ? -1 : 1);
});

document.body.addEventListener("toggle", (event) => {
  if (event.target && event.target.matches && event.target.matches("details.log-cmds")) {
    state.logCmdsOpen = Boolean(event.target.open);
  } else if (event.target && event.target.matches && event.target.matches("details.gate-bearer-details")) {
    state.loginBearerOpen = Boolean(event.target.open);
  }
}, true);

document.body.addEventListener("submit", (event) => {
  if (event.target.id === "pipeline-form") savePipeline(event);
  else if (event.target.id === "secret-form") saveSecret(event);
  else if (event.target.id === "notifications-form") saveNotification(event);
  else if (event.target.id === "admin-token-form") applyAdminTokenForm(event);
  else if (event.target.id === "trigger-modal-form") submitTriggerModal(event);
  else if (event.target.id === "salus-login-form") submitSalusLoginForm(event);
  else if (event.target.id === "gate-bearer-form" && typeof submitGateBearerForm === "function") submitGateBearerForm(event);
  else if (event.target.id === "iam-provider-form" && typeof saveIamProvider === "function") saveIamProvider(event);
  else if (event.target.id === "headless-modal-form" && typeof submitHeadlessModal === "function") submitHeadlessModal(event);
  else if (event.target.id === "mkt-instantiate-form" && typeof submitMarketplaceInstantiate === "function") submitMarketplaceInstantiate(event);
  else if (typeof handlePlatformExtensionsSubmit === "function" && handlePlatformExtensionsSubmit(event)) return;
  else if (typeof handleMcpStationSubmit === "function" && handleMcpStationSubmit(event)) return;
  else if (event.target.id === "tiered-storage-form" && typeof saveTieredStorageConfig === "function") saveTieredStorageConfig(event);
  else if (event.target.id === "runner-modal-form" && typeof submitRunnerModal === "function") submitRunnerModal(event);
  else if (event.target.id === "runner-edit-form" && typeof submitRunnerEditModal === "function") submitRunnerEditModal(event);
  else if (event.target.id === "user-modal-form") submitUserModal(event);
  else if (event.target.id === "salus-mint-form") submitSalusMintForm(event);
  else if (event.target.id === "salus-inspect-form") {
    event.preventDefault();
    introspectSalusToken();
  }
});

async function refresh() {
  if (state.authBootstrapping || isAuthGateActive()) return;
  const page = route();
  if (page === "plugins") {
    if (typeof refreshPlatformExtensionsStation === "function") {
      await refreshPlatformExtensionsStation(false);
      return;
    }
  }
  if (page === "mcp") {
    if (typeof refreshMcpStation === "function") {
      await refreshMcpStation(false);
      return;
    }
  }
  if (page === "auth") {
    if (!state.authStationLoaded && !state.authStationLoading) {
      if (typeof loadAuthStation === "function") await loadAuthStation(true, false);
      return;
    }
    try {
      state.health = await api("/health");
    } catch (_err) {
      // Keep auth forms undisturbed on background health check
    }
    if (!document.getElementById("auth-station")) render();
    return;
  }
  if (page === "docs") {
    const targetSlug = typeof resolveActiveDocSlug === "function" ? resolveActiveDocSlug() : "";
    const needsLoad = !state.docsCatalog || (targetSlug && !state.docsArticlesBySlug[targetSlug] && state.docsNotFoundSlug !== targetSlug);
    if (needsLoad && !state.docsLoading && !state.docsError && !state.docsAuthBlocked) {
      if (typeof ensureDocsLoaded === "function") await ensureDocsLoaded(true, false);
      return;
    }
    if (!state.docsAuthBlocked) {
      try {
        state.health = await api("/health");
      } catch (_err) {
        // Keep reading session undisturbed on background health check
      }
    }
    if (!document.getElementById("docs-station")) render();
    return;
  }
  if (page === "audit") {
    if (!state.auditLoaded && !state.auditLoading) {
      await loadAudit(true);
      return;
    }
    try {
      state.health = await api("/health");
    } catch (_err) {
      // Keep audit table undisturbed on background health check
    }
    if (!document.getElementById("audit-station")) render();
    return;
  }
  if (page === "integracoes") {
    if (!state.vaultLoaded && !state.vaultLoading && !state.vaultAuthBlocked) {
      if (typeof loadVault === "function") await loadVault(true);
      return;
    }
    if (!state.vaultAuthBlocked) {
      try {
        const [health, pipelines] = await Promise.all([api("/health"), api("/api/v1/pipelines")]);
        state.health = health;
        state.pipelines = pipelines.data || [];
      } catch (_err) {
        // Keep vault form undisturbed on background health check
      }
    }
    if (!document.getElementById("vault-station")) render();
    return;
  }
  try {
    await load();
    if (page === "jobs") applyJobsHashSelection();
    if (page === "edit") {
      const hydrate = studioConnectorsNeedHydration();
      state.studioConnectorsStamp = connectorsStamp();
      if ((!draft.dirty && draft.loadedFor !== `edit:${editId()}`) || hydrate) render();
      return;
    }
    if (page === "new") {
      const hydrate = studioConnectorsNeedHydration();
      state.studioConnectorsStamp = connectorsStamp();
      if (!document.getElementById("pipeline-form") || hydrate) render();
      return;
    }
    if (isUserTypingInOverlayOrProtectedInput() || hasActiveLogSelection()) {
      return;
    }
    render();
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    state.error = error.message;
    if (!document.getElementById("conteudo")) render();
  }
}

window.addEventListener("hashchange", () => {
  if (location.hash === "#conteudo") {
    if (window.history && typeof window.history.replaceState === "function") {
      window.history.replaceState(null, "", lastRouteHash || "#/pipelines");
    }
    document.getElementById("conteudo")?.focus();
    return;
  }
  normalizeLegacyHash();
  state.studioFileMenuOpen = false;
  state.formError = "";
  state.vaultError = "";
  state.vaultNotice = "";
  state.authError = "";
  state.authNotice = "";
  lastHtml = "";
  if (state.authBootstrapping || isAuthGateActive()) {
    pathOf();
    render();
    return;
  }
  const nextPage = route();
  if (nextPage === "plugin-page") {
    render();
    if (typeof refreshPluginRegistry === "function") {
      refreshPluginRegistry(false).then(() => {
        if (route() === "plugin-page") {
          lastHtml = "";
          render();
        }
      });
    }
    return;
  }
  if (nextPage === "plugins") {
    if (typeof syncPlatformExtensionsRoute === "function") {
      syncPlatformExtensionsRoute();
    } else {
      render();
    }
    return;
  }
  if (nextPage === "mcp") {
    render();
    if (typeof loadMcpStation === "function") loadMcpStation(true);
    return;
  }
  if (nextPage === "jobs") applyJobsHashSelection();
  if (nextPage === "integracoes") {
    state.activeVaultTarget = state.pendingVaultTarget || null;
  } else {
    state.activeVaultTarget = null;
  }
  state.pendingVaultTarget = null;
  if (nextPage === "auth") {
    render();
    if (typeof loadAuthStation === "function") loadAuthStation(true, true);
    return;
  }
  if (nextPage === "integracoes") {
    state.vaultLoaded = false;
    state.vaultAuthBlocked = false;
    if (state.pendingFocusStorage) {
      state.focusId = "tiered-storage-strip";
      state.pendingFocusStorage = false;
    }
    render();
    if (typeof loadVault === "function") loadVault(true);
    return;
  }
  if (nextPage === "audit") {
    state.auditLoaded = false;
    state.auditError = "";
    render();
    loadAudit(true);
    return;
  }
  if (nextPage === "docs") {
    state.docsMobileNavOpen = false;
    state.docsError = "";
    state.docsAuthBlocked = false;
    if (!state.docsPendingAnchor) window.scrollTo(0, 0);
    render();
    if (typeof ensureDocsLoaded === "function") ensureDocsLoaded(true, false);
    return;
  }
  render();
  refresh();
});

window.addEventListener("resize", () => {
  window.requestAnimationFrame(() => layoutEdges(false));
});

if (document.fonts && document.fonts.ready) {
  document.fonts.ready.then(() => layoutEdges(false));
}

if (window.matchMedia) {
  const darkMql = window.matchMedia("(prefers-color-scheme: dark)");
  const onSystemTheme = (e) => {
    try {
      const saved = window.localStorage.getItem("wally_theme");
      if (saved === "light" || saved === "dark") return;
    } catch (_err) {
      // Fall through to system preference
    }
    applyTheme(e.matches ? "dark" : "light", false);
  };
  if (typeof darkMql.addEventListener === "function") {
    darkMql.addEventListener("change", onSystemTheme);
  }
}

function resetFallbackPollTimer() {
  stopFallbackPollTimer();
  if (state.authBootstrapping || isAuthGateActive()) return;
  const intervalMs = state.sseConnected ? 20000 : 2000;
  fallbackPollTimer = setInterval(() => {
    if (state.authBootstrapping || isAuthGateActive()) {
      stopFallbackPollTimer();
      return;
    }
    refresh();
  }, intervalMs);
}

state.activeWorkspace = getActiveWorkspace();
state.gateDraft.actor = getSavedGateActor();
draft.steps = defaultSteps();
normalizeLegacyHash();
if (!location.hash || location.hash === "#conteudo") location.replace("#/pipelines");
bootstrapSession();
