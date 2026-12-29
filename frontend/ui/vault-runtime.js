/* ==========================================================================
   Estação #/integracoes — Cofre Local AES-256-GCM, Conectores SCM & Alertas
   ========================================================================== */

const FORGE_CATALOG = {
  github: {
    provider: "github",
    label: "GitHub",
    default_base_url: "https://github.com",
    basePlaceholder: "https://github.com",
    repoPlaceholder: "wally-west/core-runner",
    defaultHeaders: ["X-Hub-Signature-256"]
  },
  gitlab: {
    provider: "gitlab",
    label: "GitLab",
    default_base_url: "https://gitlab.com",
    get basePlaceholder() { return wwText("https://gitlab.exemplo.interno", "https://gitlab.example.internal"); },
    get repoPlaceholder() { return wwText("operacao/servico-pagamentos", "operations/payments-service"); },
    defaultHeaders: ["X-Gitlab-Token"]
  },
  azuredevops: {
    provider: "azuredevops",
    label: "Azure DevOps",
    default_base_url: "https://dev.azure.com",
    get basePlaceholder() { return wwText("https://dev.azure.com/organizacao", "https://dev.azure.com/organization"); },
    get repoPlaceholder() { return wwText("plataforma/deploy-infra", "platform/deploy-infra"); },
    defaultHeaders: ["Authorization: Basic", "X-Hub-Signature-256"]
  },
  bitbucket: {
    provider: "bitbucket",
    label: "Bitbucket",
    default_base_url: "https://bitbucket.org",
    basePlaceholder: "https://bitbucket.org",
    get repoPlaceholder() { return wwText("equipe-core/legacy-worker", "core-team/legacy-worker"); },
    defaultHeaders: ["X-Hub-Signature", "X-Hub-Signature-256"]
  }
};

function forgeLogoSvg(provider, size = 22) {
  if (provider === "github") {
    return `<svg viewBox="0 0 24 24" width="${size}" height="${size}" aria-hidden="true" focusable="false">
      <path fill="currentColor" fill-rule="evenodd" clip-rule="evenodd" d="M12 2C6.475 2 2 6.588 2 12.253c0 4.532 2.865 8.374 6.839 9.73.5.095.683-.222.683-.494 0-.244-.009-.89-.014-1.747-2.782.619-3.369-1.374-3.369-1.374-.455-1.184-1.11-1.5-1.11-1.5-.908-.636.069-.623.069-.623 1.004.072 1.532 1.057 1.532 1.057.892 1.568 2.341 1.115 2.91.852.091-.663.35-1.115.636-1.372-2.22-.259-4.555-1.139-4.555-5.068 0-1.12.39-2.035 1.029-2.752-.103-.26-.446-1.302.098-2.714 0 0 .84-.276 2.75 1.051A9.36 9.36 0 0 1 12 6.844c.85.004 1.705.118 2.504.346 1.909-1.327 2.747-1.051 2.747-1.051.546 1.412.203 2.454.1 2.714.64.717 1.028 1.632 1.028 2.752 0 3.939-2.339 4.806-4.566 5.06.359.317.678.944.678 1.902 0 1.373-.012 2.48-.012 2.818 0 .274.18.594.688.493C19.138 20.623 22 16.783 22 12.253 22 6.588 17.523 2 12 2Z" />
    </svg>`;
  }
  if (provider === "gitlab") {
    return `<svg viewBox="0 0 24 24" width="${size}" height="${size}" aria-hidden="true" focusable="false">
      <path fill="#E24329" d="M12 21.4 15.9 9.5H8.1L12 21.4Z" />
      <path fill="#FC6D26" d="M12 21.4 8.1 9.5H2.6L12 21.4ZM12 21.4l3.9-11.9h5.5L12 21.4Z" />
      <path fill="#E24329" d="M2.6 9.5 4.3 4.2c.18-.54.94-.54 1.12 0L8.1 9.5H2.6Zm18.8 0-1.7-5.3c-.18-.54-.94-.54-1.12 0L15.9 9.5h5.5Z" />
      <path fill="#FCA326" d="M2.6 9.5 1.4 13.1c-.16.49.02 1.03.44 1.33L12 21.4 2.6 9.5Zm18.8 0 1.2 3.6c.16.49-.02 1.03-.44 1.33L12 21.4l9.4-11.9Z" />
    </svg>`;
  }
  if (provider === "azuredevops") {
    return `<svg viewBox="0 0 24 24" width="${size}" height="${size}" aria-hidden="true" focusable="false">
      <path fill="#1B88E5" d="M21 5.4v12.2l-4.5 3.7-7.1-2.6v2.5L4.8 17l11.2.9V6.8L21 5.4ZM16.2 2.8 8.7 5.5 3 9.7v5.7l2.5 1.1V10l10.7-3.4V2.8Z" />
    </svg>`;
  }
  if (provider === "bitbucket") {
    return `<svg viewBox="0 0 24 24" width="${size}" height="${size}" aria-hidden="true" focusable="false">
      <path fill="#2684FF" d="M2.8 4.2c-.5 0-.88.45-.8.94l2.58 15.1c.07.44.45.76.9.76h13.24c.4 0 .75-.29.82-.69L22.01 5.14c.08-.49-.3-.94-.8-.94H2.8Zm11.78 10.7H9.44l-1.1-5.8h7.44l-1.2 5.8Z" />
      <path fill="#0052CC" d="M21.2 9.1h-6.62l-1.2 5.8H9.44L5.08 20.6c.14.24.4.4.7.4h12.74c.4 0 .75-.29.82-.69L21.2 9.1Z" opacity="0.72" />
    </svg>`;
  }
  return `<svg viewBox="0 0 24 24" width="${size}" height="${size}" aria-hidden="true" focusable="false"><circle cx="7" cy="6" r="2.5" fill="none" stroke="currentColor" stroke-width="1.8"/><circle cx="7" cy="18" r="2.5" fill="none" stroke="currentColor" stroke-width="1.8"/><circle cx="17" cy="12" r="2.5" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="M7 8.5v7M9.5 6.8 14.8 10.5" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/></svg>`;
}

function vaultSecretsEmblemSvg(size = 40) {
  return `<svg viewBox="0 0 24 24" width="${size}" height="${size}" aria-hidden="true" focusable="false">
    <path d="M8.1 9.5V6.7a3.9 3.9 0 0 1 7.8 0v2.8" fill="none" stroke="var(--elixir-shackle)" stroke-width="2.1" stroke-linecap="round" />
    <rect x="4.5" y="9.5" width="15" height="11.5" rx="3" fill="#5B21B6" />
    <path d="M4.5 12.5A3 3 0 0 1 7.5 9.5h9a3 3 0 0 1 3 3v1.1L4.5 17.1V12.5Z" fill="#7C3AED" />
    <rect x="4.5" y="9.5" width="15" height="11.5" rx="3" fill="none" stroke="#F5B942" stroke-width="1.15" stroke-opacity="0.88" />
    <circle cx="12" cy="14.2" r="1.85" fill="#FBBF24" />
    <path d="M11.15 15.5h1.7l.45 2.75h-2.6l.45-2.75Z" fill="#FBBF24" />
  </svg>`;
}

function vaultAlertsEmblemSvg(size = 40) {
  return `<svg viewBox="0 0 24 24" width="${size}" height="${size}" aria-hidden="true" focusable="false">
    <path d="M5.2 7.2A7.8 7.8 0 0 1 7.6 4.5M18.8 7.2a7.8 7.8 0 0 0-2.4-2.7" fill="none" stroke="#F5B942" stroke-width="1.65" stroke-linecap="round" />
    <path d="M12 3.2a1.3 1.3 0 0 1 1.3 1.3v.6a5.4 5.4 0 0 1 4.1 5.25v3.55l1.45 1.85a.75.75 0 0 1-.59 1.21H5.74a.75.75 0 0 1-.59-1.21L6.6 13.9v-3.55A5.4 5.4 0 0 1 10.7 5.1v-.6A1.3 1.3 0 0 1 12 3.2Z" fill="#B91C3C" stroke="#F5B942" stroke-width="1.15" stroke-linejoin="round" />
    <path d="M9.7 18.2a2.35 2.35 0 0 0 4.6 0" fill="none" stroke="#FBBF24" stroke-width="1.75" stroke-linecap="round" />
    <path d="M12.6 8.1 10.5 11.4h2.1l-.8 3.1 2.5-3.4h-2.05l.35-3Z" fill="#FEF08A" />
  </svg>`;
}

function vaultIamEmblemSvg(size = 40) {
  return `<svg viewBox="0 0 24 24" width="${size}" height="${size}" aria-hidden="true" focusable="false">
    <path d="M12 2.8 4.6 5.9v5.4c0 4.9 3.1 8.9 7.4 10.2 4.3-1.3 7.4-5.3 7.4-10.2V5.9L12 2.8Z" fill="#312E81" stroke="#F5B942" stroke-width="1.2" stroke-linejoin="round" />
    <path d="M12 4.3 6.2 6.8v4.5c0 3.9 2.4 7.2 5.8 8.3V4.3Z" fill="#4338CA" />
    <circle cx="12" cy="10.4" r="2.1" fill="none" stroke="#FEF08A" stroke-width="1.6" />
    <path d="M12 12.5v4.2M12 14.8h2.1M12 16.5h1.6" fill="none" stroke="#FBBF24" stroke-width="1.6" stroke-linecap="round" />
  </svg>`;
}

function vaultUiIcon(kind) {
  if (kind === "bell") {
    return `<svg viewBox="0 0 16 16" width="14" height="14" aria-hidden="true" focusable="false"><path d="M8 2.1a3.9 3.9 0 0 1 3.9 3.9v2.7l1.2 1.5H2.9l1.2-1.5V6A3.9 3.9 0 0 1 8 2.1Z" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linejoin="round"/><path d="M6.4 12.2a1.7 1.7 0 0 0 3.2 0" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round"/></svg>`;
  }
  if (kind === "send") {
    return `<svg viewBox="0 0 16 16" width="14" height="14" aria-hidden="true" focusable="false"><path d="M14.1 2.1 7.2 9M14.1 2.1 9.6 13.9l-2.4-4.9-4.9-2.4 11.8-4.5Z" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
  }
  if (kind === "openapi") {
    return `<svg viewBox="0 0 16 16" width="14" height="14" aria-hidden="true" focusable="false"><path d="M5.4 4.3 2.1 8l3.3 3.7M10.6 4.3 13.9 8l-3.3 3.7M9.1 2.6 6.9 13.4" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
  }
  if (kind === "lock") {
    return `<svg viewBox="0 0 16 16" width="14" height="14" aria-hidden="true" focusable="false"><rect x="3.2" y="7.1" width="9.6" height="6.7" rx="1.6" fill="none" stroke="currentColor" stroke-width="1.5"/><path d="M5.2 7.1V5.0a2.8 2.8 0 0 1 5.6 0v2.1" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round"/></svg>`;
  }
  if (kind === "eye") {
    return `<svg viewBox="0 0 16 16" width="15" height="15" aria-hidden="true" focusable="false"><path d="M1.6 8c1.5-2.9 3.8-4.4 6.4-4.4S12.9 5.1 14.4 8c-1.5 2.9-3.8 4.4-6.4 4.4S3.1 10.9 1.6 8Z" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linejoin="round"/><circle cx="8" cy="8" r="2.1" fill="none" stroke="currentColor" stroke-width="1.45"/></svg>`;
  }
  if (kind === "eye-off") {
    return `<svg viewBox="0 0 16 16" width="15" height="15" aria-hidden="true" focusable="false"><path d="M2.2 2.2 13.8 13.8M6.5 6.6a2.1 2.1 0 0 0 2.9 2.9M3.6 5.1C2.7 5.9 2.0 6.8 1.6 8c1.5 2.9 3.8 4.4 6.4 4.4 1.2 0 2.3-.3 3.3-.9M6.2 3.8c.6-.1 1.2-.2 1.8-.2 2.6 0 4.9 1.5 6.4 4.4-.5 1-1.2 1.9-2.0 2.6" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
  }
  if (kind === "copy") {
    return `<svg viewBox="0 0 16 16" width="14" height="14" aria-hidden="true" focusable="false"><rect x="5.4" y="5.4" width="8" height="8" rx="1.4" fill="none" stroke="currentColor" stroke-width="1.45"/><path d="M3.4 10.6H2.8A1.4 1.4 0 0 1 1.4 9.2V2.8A1.4 1.4 0 0 1 2.8 1.4h6.4a1.4 1.4 0 0 1 1.4 1.4v.6" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round"/></svg>`;
  }
  if (kind === "probe") {
    return `<svg viewBox="0 0 16 16" width="14" height="14" aria-hidden="true" focusable="false"><rect x="1.8" y="2.5" width="12.4" height="11" rx="1.8" fill="none" stroke="currentColor" stroke-width="1.45"/><path d="M4.5 6.1 6.9 8l-2.4 1.9M8.2 10.1h3.2" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
  }
  if (kind === "save") {
    return `<svg viewBox="0 0 16 16" width="14" height="14" aria-hidden="true" focusable="false"><path d="M3.2 2.4h7.8l2.6 2.6v7.8a1.2 1.2 0 0 1-1.2 1.2H3.2A1.2 1.2 0 0 1 2 12.8V3.6a1.2 1.2 0 0 1 1.2-1.2Z" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linejoin="round"/><path d="M5.2 2.4v3.4h5.2V2.4M5 13.8V9.4h6v4.4" fill="none" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round"/></svg>`;
  }
  if (kind === "download") {
    return `<svg viewBox="0 0 16 16" width="14" height="14" aria-hidden="true" focusable="false"><path d="M8 2.2v7.6M5.1 7.1 8 10l2.9-2.9M2.6 11.4v1.4a1.1 1.1 0 0 0 1.1 1.1h8.6a1.1 1.1 0 0 0 1.1-1.1v-1.4" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
  }
  if (kind === "key") {
    return `<svg viewBox="0 0 16 16" width="14" height="14" aria-hidden="true" focusable="false"><circle cx="5.4" cy="8.2" r="3.1" fill="none" stroke="currentColor" stroke-width="1.45"/><path d="M8.5 8.2h5.3M11.6 8.2v2.2M13.6 8.2v1.7" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round"/></svg>`;
  }
  return `<svg viewBox="0 0 16 16" width="14" height="14" aria-hidden="true" focusable="false"><path d="M13.2 8a5.2 5.2 0 1 1-1.5-3.7M13.4 2.6v2.7h-2.7" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
}

function encryptionModeLabel(mode) {
  const raw = String(mode || "").toLowerCase();
  if (raw.includes("master") || raw === "aes_256_gcm_master" || raw === "env_key") {
    return wwText("AES-256-GCM · Chave Mestra", "AES-256-GCM · Master Key");
  }
  if (raw.includes("ram") || raw.includes("volat") || raw.includes("ephem") || raw === "memory" || raw === "ets") {
    return wwText("RAM Volátil", "Volatile RAM");
  }
  if (raw.includes("local") || raw.includes("dev") || raw.includes("file") || raw.includes("dets")) {
    return wwText("AES-256-GCM · Chave Local Dev", "AES-256-GCM · Local Dev Key");
  }
  return mode ? `AES-256-GCM · ${mode}` : wwText("AES-256-GCM · Chave Local Dev", "AES-256-GCM · Local Dev Key");
}

function formatCapabilityLabel(cap) {
  const raw = String(cap || "").toLowerCase();
  if (/checkout|clone|scm|git/.test(raw)) return wwText("Checkout Git", "Git checkout");
  if (/webhook|hmac|sign|token/.test(raw)) return wwText("Webhook Assinado", "Signed webhook");
  return String(cap || "");
}

function normalizeIntegrations(apiList) {
  const byProvider = new Map();
  (Array.isArray(apiList) ? apiList : []).forEach((item) => {
    if (item && item.provider) byProvider.set(item.provider, item);
  });
  const orderedKeys = ["github", "gitlab", "azuredevops", "bitbucket"];
  byProvider.forEach((_val, key) => {
    if (!orderedKeys.includes(key)) orderedKeys.push(key);
  });
  return orderedKeys.map((provider) => {
    const base = FORGE_CATALOG[provider] || {
      provider,
      label: providerNames[provider] || provider,
      default_base_url: "",
      basePlaceholder: wwText("https://scm.exemplo.interno", "https://scm.example.internal"),
      repoPlaceholder: "organizacao/repositorio",
      defaultHeaders: ["x-wally-token"]
    };
    const item = byProvider.get(provider) || {};
    const caps = Array.isArray(item.capabilities) && item.capabilities.length
      ? item.capabilities.map(formatCapabilityLabel)
      : ["checkout", "webhook"].map(formatCapabilityLabel);
    const headers = Array.isArray(item.webhook_headers) && item.webhook_headers.length
      ? item.webhook_headers
      : base.defaultHeaders;
    const tokenConfigured = Boolean(item.token_configured);
    const webhookConfigured = Boolean(item.webhook_secret_configured);
    const status = item.status || ((tokenConfigured || webhookConfigured) ? "configured" : "open");
    return {
      provider,
      label: item.label || base.label,
      capabilities: [...new Set(caps)],
      base_url: item.base_url ?? base.default_base_url,
      default_base_url: item.default_base_url || base.default_base_url,
      basePlaceholder: base.basePlaceholder,
      repoPlaceholder: base.repoPlaceholder,
      status,
      token_configured: tokenConfigured,
      token_source: item.token_source || null,
      token_sha256_prefix: item.token_sha256_prefix || null,
      webhook_secret_configured: webhookConfigured,
      webhook_secret_source: item.webhook_secret_source || null,
      webhook_secret_sha256_prefix: item.webhook_secret_sha256_prefix || null,
      webhook_headers: headers,
      updated_at: item.updated_at || null
    };
  });
}

function defaultPipelineIdForProvider(provider) {
  const matching = state.pipelines.find((pipe) => (
    (pipe.steps || []).some((step) => step && step.source && step.source.provider === provider)
  ));
  if (matching) return matching.id;
  return state.pipelines.length ? state.pipelines[0].id : "<ID>";
}

function ensureConnectorDraft(item) {
  const existing = state.connectorDrafts[item.provider];
  if (!existing) {
    state.connectorDrafts[item.provider] = {
      base_url: item.base_url || item.default_base_url || "",
      baseDirty: false,
      token: "",
      webhook_secret: "",
      showToken: false,
      showWebhook: false,
      repo: item.repoPlaceholder || "organizacao/repositorio",
      pipelineId: defaultPipelineIdForProvider(item.provider)
    };
    return state.connectorDrafts[item.provider];
  }
  if (!existing.baseDirty) {
    existing.base_url = item.base_url || item.default_base_url || "";
  }
  if (!existing.pipelineId || (existing.pipelineId !== "<ID>" && state.pipelines.length && !state.pipelines.some((p) => p.id === existing.pipelineId))) {
    existing.pipelineId = defaultPipelineIdForProvider(item.provider);
  }
  return existing;
}

const NOTIFICATION_EVENTS_CATALOG = [
  {
    key: "job.failed",
    get label() { return wwText("Falha de step (job.failed)", "Step failed (job.failed)"); }
  },
  {
    key: "job.waiting_approval",
    get label() { return wwText("Gate aguardando aprovação (job.waiting_approval)", "Gate awaiting approval (job.waiting_approval)"); }
  },
  {
    key: "job.succeeded",
    get label() { return wwText("Conclusão com sucesso (job.succeeded)", "Job succeeded (job.succeeded)"); }
  }
];

function normalizeVaultNotification(raw) {
  const src = raw && typeof raw === "object"
    ? (raw.data && typeof raw.data === "object" && !Array.isArray(raw.data) ? raw.data : raw)
    : {};
  const kind = ["discord", "webhook", "slack"].includes(src.kind) ? src.kind : "discord";
  const validEventKeys = new Set(NOTIFICATION_EVENTS_CATALOG.map((ev) => ev.key));
  const configured = Boolean(src.configured || src.url_sha256_prefix || src.target_host);
  const events = Array.isArray(src.events)
    ? src.events.filter((ev) => validEventKeys.has(ev))
    : ["job.failed", "job.waiting_approval"];
  const enabled = configured ? (src.enabled !== false) : true;
  return {
    configured,
    enabled,
    kind,
    target_host: src.target_host || null,
    url_sha256_prefix: src.url_sha256_prefix || null,
    signing_secret_configured: Boolean(src.signing_secret_configured),
    signing_secret_sha256_prefix: src.signing_secret_sha256_prefix || null,
    events: configured ? events : (events.length ? events : ["job.failed", "job.waiting_approval"]),
    updated_at: src.updated_at || null
  };
}

function syncNotificationDraftFromVault(force = false) {
  const n = state.vaultNotification || normalizeVaultNotification(null);
  const nd = state.notificationDraft;
  if (!force && nd.dirty) return;
  nd.kind = n.kind || "discord";
  nd.enabled = n.configured ? Boolean(n.enabled) : true;
  nd.events = Array.isArray(n.events) && n.events.length
    ? [...n.events]
    : (n.configured ? [] : ["job.failed", "job.waiting_approval"]);
  nd.url = "";
  nd.signing_secret = "";
  nd.clear_signing_secret = false;
  nd.dirty = false;
}

function defaultReactivateCurl() {
  const origin = window.location.origin && window.location.origin !== "null"
    ? window.location.origin
    : "http://localhost:4000";
  return `curl -sS -X PUT "${origin}/api/v1/system/ui" \\\n  -H "Authorization: Bearer <${wwText("SEU_TOKEN_S2S", "YOUR_S2S_TOKEN")}>" \\\n  -H "Content-Type: application/json" \\\n  -d '{"frontend_enabled":true}'`;
}

function normalizeSystemUi(raw) {
  const src = raw && typeof raw === "object"
    ? (raw.data && typeof raw.data === "object" && !Array.isArray(raw.data) ? raw.data : raw)
    : {};
  const frontendEnabled = src.frontend_enabled !== false;
  const lockedByEnv = Boolean(src.locked_by_env || src.locked || src.source === "env_locked");
  const s2sReady = Boolean(src.s2s_ready || src.s2s_recovery_ready || getAdminToken() || (state.authSession && state.authSession.s2s_client_configured));
  return {
    loaded: Boolean(raw && typeof raw === "object"),
    frontend_enabled: frontendEnabled,
    ui_mode: src.ui_mode || (frontendEnabled ? "standalone" : "headless"),
    locked: Boolean(src.locked || lockedByEnv),
    locked_by_env: lockedByEnv,
    source: src.source || "default",
    cookie_auth_enabled: src.cookie_auth_enabled !== false,
    s2s_ready: s2sReady,
    s2s_recovery_ready: Boolean(src.s2s_recovery_ready ?? s2sReady),
    cors_origins: Array.isArray(src.cors_origins) ? src.cors_origins : [],
    reactivate_curl: src.reactivate_curl || defaultReactivateCurl(),
    updated_at: src.updated_at || null
  };
}

function normalizeSystemStorage(raw) {
  const src = raw && typeof raw === "object"
    ? (raw.data && typeof raw.data === "object" && !Array.isArray(raw.data) ? raw.data : raw)
    : {};
  const tieredEnabled = Boolean(src.tiered_enabled || src.storage_mode === "tiered");
  const lockedByEnv = Boolean(src.locked_by_env || src.locked || src.source === "env_locked");
  const detsSizeBytes = Math.max(0, Number(src.dets_size_bytes) || 0);
  const detsLimitBytes = Math.max(1, Number(src.dets_limit_bytes) || 2147483648);
  const computedPct = Number(((detsSizeBytes / detsLimitBytes) * 100).toFixed(2));
  const detsUsagePct = typeof src.dets_usage_pct === "number" && Number.isFinite(src.dets_usage_pct)
    ? Math.max(0, src.dets_usage_pct)
    : computedPct;
  const rawKeep = Number(src.default_pipeline_keep_runs);
  const keepRuns = Number.isFinite(rawKeep) && rawKeep >= 1
    ? Math.min(200, Math.max(1, Math.round(rawKeep)))
    : 20;
  const rec = src.recommendation && typeof src.recommendation === "object" ? src.recommendation : {};
  const thr = rec.thresholds && typeof rec.thresholds === "object" ? rec.thresholds : {};

  return {
    loaded: Boolean(raw && typeof raw === "object"),
    tiered_enabled: tieredEnabled,
    storage_mode: src.storage_mode || (tieredEnabled ? "tiered" : "inline"),
    source: src.source || "default",
    locked: Boolean(src.locked || lockedByEnv),
    locked_by_env: lockedByEnv,
    cold_archive_enabled: src.cold_archive_enabled !== false,
    default_pipeline_keep_runs: keepRuns,
    s3_configured: Boolean(src.s3_configured),
    dets_size_bytes: detsSizeBytes,
    dets_limit_bytes: detsLimitBytes,
    dets_usage_pct: detsUsagePct,
    total_runs_dispatched: Math.max(0, Number(src.total_runs_dispatched) || 0),
    stored_pipelines_count: Math.max(0, Number(src.stored_pipelines_count) || 0),
    stored_runs_count: Math.max(0, Number(src.stored_runs_count) || 0),
    stored_jobs_count: Math.max(0, Number(src.stored_jobs_count) || 0),
    inline_log_jobs_count: Math.max(0, Number(src.inline_log_jobs_count) || 0),
    offloaded_log_jobs_count: Math.max(0, Number(src.offloaded_log_jobs_count) || 0),
    archived_runs_count: Math.max(0, Number(src.archived_runs_count) || 0),
    archived_audit_segments_count: Math.max(0, Number(src.archived_audit_segments_count) || 0),
    updated_at: src.updated_at || null,
    recommendation: {
      should_enable: Boolean(rec.should_enable),
      reasons: Array.isArray(rec.reasons) ? rec.reasons.filter(Boolean).map(String) : [],
      thresholds: {
        recommend_runs: Math.max(1, Number(thr.recommend_runs) || 500),
        recommend_pipelines: Math.max(1, Number(thr.recommend_pipelines) || 100),
        recommend_dets_bytes: Math.max(1, Number(thr.recommend_dets_bytes) || 268435456),
        recommend_dets_mb: Math.max(1, Number(thr.recommend_dets_mb) || 256)
      }
    }
  };
}

function syncStorageDraftFromSystem(force = false) {
  if (!state.storageDraft) return;
  if (!force && state.storageDraft.dirty) return;
  const st = state.systemStorage && state.systemStorage.loaded
    ? state.systemStorage
    : normalizeSystemStorage(null);
  state.storageDraft.cold_archive_enabled = st.cold_archive_enabled !== false;
  state.storageDraft.default_pipeline_keep_runs = st.default_pipeline_keep_runs || 20;
  state.storageDraft.dirty = false;
}

async function loadVault(shouldRender = true) {
  state.vaultLoading = true;
  let skippedByGate = false;
  try {
    const [integrationsRes, secretsRes, notificationsRes, iamRes, systemUiRes, systemStorageRes] = await Promise.all([
      api("/api/v1/integrations"),
      api("/api/v1/secrets"),
      api("/api/v1/notifications").catch(() => null),
      api("/api/v1/integrations/iam").catch(() => null),
      api("/api/v1/system/ui").catch(() => null),
      api("/api/v1/system/storage").catch(() => null)
    ]);
    state.vaultEncryptionMode = (integrationsRes && integrationsRes.encryption_mode) || "local_dev";
    state.vaultAdminAuthMode = (integrationsRes && integrationsRes.admin_auth_mode) || "none";
    state.vaultIntegrations = normalizeIntegrations((integrationsRes && integrationsRes.data) || []);
    state.vaultSecrets = Array.isArray(secretsRes && secretsRes.data)
      ? secretsRes.data
      : (Array.isArray(secretsRes) ? secretsRes : []);
    state.vaultNotification = normalizeVaultNotification(notificationsRes);
    syncNotificationDraftFromVault(false);
    if (typeof normalizeIamConfig === "function") {
      state.iamConfig = normalizeIamConfig(iamRes);
      if (typeof syncIamDraftFromConfig === "function") syncIamDraftFromConfig(false);
    }
    state.systemUi = normalizeSystemUi(systemUiRes);
    state.systemStorage = normalizeSystemStorage(systemStorageRes);
    syncStorageDraftFromSystem(false);
    if (state.systemStorage.tiered_enabled || state.systemStorage.archived_runs_count > 0 || state.storageArchiveOpen) {
      await loadArchivedRuns(false);
    }
    state.vaultIntegrations.forEach((item) => {
      ensureConnectorDraft(item);
    });
    state.vaultLoaded = true;
    state.vaultAuthBlocked = false;
    state.vaultError = "";
    try {
      const [health, pipelines] = await Promise.all([api("/health"), api("/api/v1/pipelines")]);
      state.health = health;
      state.pipelines = pipelines.data || [];
    } catch (_ignore) {
      // Non-fatal background sync
    }
  } catch (error) {
    if (error && error.handledByAuthGate) {
      skippedByGate = true;
      return;
    }
    if (error && error.status === 401) {
      state.vaultAuthBlocked = true;
      state.adminPanelOpen = true;
      state.vaultError = wwText("Autenticação exigida (401). Informe um Bearer Token abaixo ou acesse o Manager (#/auth).", "Authentication required (401). Enter a Bearer token below or open Manager (#/auth).");
    } else {
      state.vaultError = error.message || wwText("Falha ao carregar o cofre local.", "Failed to load the local vault.");
    }
    if (!state.vaultIntegrations.length) {
      state.vaultIntegrations = normalizeIntegrations([]);
    }
  } finally {
    state.vaultLoading = false;
    if (shouldRender && !skippedByGate) render();
  }
}

function connectorOriginBadgeHtml(item) {
  const hasUi = item.token_source === "ui" || item.webhook_secret_source === "ui";
  const hasEnv = item.token_source === "env" || item.webhook_secret_source === "env";
  if (hasUi) {
    return `<span class="pill pill-succeeded">${statusGlyph("configured")}<span class="pill-text">${wwText("Configurado · UI Cifrado", "Configured · Encrypted via UI")}</span></span>`;
  }
  if (hasEnv) {
    return `<span class="pill pill-queued">${statusGlyph("configured")}<span class="pill-text">${wwText("Configurado · Variável ENV", "Configured · Environment variable")}</span></span>`;
  }
  if (item.status === "configured" || item.token_configured || item.webhook_secret_configured) {
    return `<span class="pill pill-succeeded">${statusGlyph("configured")}<span class="pill-text">${wwText("Configurado", "Configured")}</span></span>`;
  }
  return `<span class="pill pill-open">${statusGlyph("open")}<span class="pill-text">${wwText("Aberto", "Open")}</span></span>`;
}

function connectorShaHtml(item) {
  const tokSha = item.token_sha256_prefix ? String(item.token_sha256_prefix).replace(/^sha256:/i, "") : "";
  const whSha = item.webhook_secret_sha256_prefix ? String(item.webhook_secret_sha256_prefix).replace(/^sha256:/i, "") : "";
  const primary = tokSha || whSha;
  if (!primary) return `<code class="sha-pill">${wwText("sem credencial", "no credentials")}</code>`;
  const parts = [];
  if (tokSha) parts.push(`PAT: sha256:${tokSha}`);
  if (whSha) parts.push(`Webhook: sha256:${whSha}`);
  return `<code class="sha-pill" title="${esc(parts.join(" · "))}">sha256:${esc(primary)}</code>`;
}

function connectorAutoWebhookFullUrl(provider) {
  const origin = window.location.origin && window.location.origin !== "null"
    ? window.location.origin
    : "http://localhost:4000";
  return `${origin}/api/v1/webhooks/${provider}`;
}

function connectorWebhookFullUrl(provider, pipelineId) {
  const origin = window.location.origin && window.location.origin !== "null"
    ? window.location.origin
    : "http://localhost:4000";
  const pid = pipelineId || "<ID>";
  return `${origin}/api/v1/webhooks/${provider}?pipeline_id=${pid}`;
}

function probeBadgeHtml(provider) {
  const probe = state.connectorProbes[provider];
  if (!probe) return `<span id="probe-badge-${esc(provider)}" class="probe-badge">${wwText("Aguardando", "Waiting")}</span>`;
  const cls = probe.state === "ok"
    ? "probe-badge is-ok"
    : probe.state === "bad"
      ? "probe-badge is-bad"
      : probe.state === "running"
        ? "probe-badge is-running"
        : "probe-badge";
  return `<span id="probe-badge-${esc(provider)}" class="${cls}" role="status">${esc(probe.text)}</span>`;
}

function updateProbeDom(provider) {
  const badgeEl = document.getElementById(`probe-badge-${provider}`);
  if (badgeEl) {
    const tmp = document.createElement("div");
    tmp.innerHTML = probeBadgeHtml(provider);
    if (tmp.firstElementChild) badgeEl.replaceWith(tmp.firstElementChild);
  }
  const btn = document.querySelector(`[data-action="test-connector"][data-provider="${provider}"]`);
  if (btn) {
    const busy = Boolean(state.connectorBusy[provider] === "test");
    btn.disabled = busy;
  }
}

function vaultVisibilityLabel(visible, field) {
  return `${visible ? wwText("Ocultar", "Hide") : wwText("Mostrar", "Show")} ${field}`;
}

function connectorSecretLabel(target, label) {
  return target === "token"
    ? wwText(`token de acesso pessoal de ${label}`, `${label} personal access token`)
    : wwText(`segredo do webhook de ${label}`, `${label} webhook secret`);
}

function connectorCardHtml(item) {
  const p = item.provider;
  const d = ensureConnectorDraft(item);
  const canRevert = item.token_source === "ui" || item.webhook_secret_source === "ui";
  const busyMode = state.connectorBusy[p] || "";
  const capsHtml = (item.capabilities || []).map((cap) => `<span class="cap-pill">${esc(cap)}</span>`).join("");
  const headersLabel = (item.webhook_headers || []).join(" / ");
  const configuredPlaceholder = wwText("•••••••• (configurado — preencha apenas para rotacionar)", "•••••••• (configured — enter a value only to rotate)");
  const patPlaceholder = item.token_configured
    ? configuredPlaceholder
    : wwText("PAT (somente gravação)...", "Write-only PAT...");
  const whPlaceholder = item.webhook_secret_configured
    ? configuredPlaceholder
    : wwText("Segredo HMAC/token (somente gravação)...", "Write-only HMAC secret/token...");
  // O exemplo também inicializa o repositório de teste. Traduza só o placeholder.
  const repoExample = wwText(item.repoPlaceholder, ({
    gitlab: "operations/payment-service",
    azuredevops: "platform/deploy-infra",
    bitbucket: "core-team/legacy-worker"
  })[p] || (p === "github" ? item.repoPlaceholder : "organization/repository"));
  const autoWebhookUrl = connectorAutoWebhookFullUrl(p);
  const copiedAuto = state.copiedAutoWebhookFor === p;
  const fullWebhookUrl = connectorWebhookFullUrl(p, d.pipelineId);
  const copied = state.copiedWebhookFor === p;

  const pipeSelector = state.pipelines.length
    ? `<label class="webhook-pipe-picker" for="wh-pipe-${esc(p)}">Pipeline
        <select id="wh-pipe-${esc(p)}" data-vault-pipe="${esc(p)}">
          ${state.pipelines.map((pipe) => `<option value="${esc(pipe.id)}"${d.pipelineId === pipe.id ? " selected" : ""}>${esc(pipe.name)}</option>`).join("")}
          <option value="<ID>"${d.pipelineId === "<ID>" ? " selected" : ""}>&lt;ID&gt;</option>
        </select>
      </label>`
    : "";

  return `<article class="connector-card" aria-labelledby="conn-title-${esc(p)}">
    <header class="connector-head">
      <div class="connector-id">
        <div class="forge-badge" aria-hidden="true">${forgeLogoSvg(p, 22)}</div>
        <div class="connector-title-wrap">
          <h2 id="conn-title-${esc(p)}">${esc(item.label)}</h2>
          <div class="cap-pills">${capsHtml}</div>
        </div>
      </div>
      <div class="connector-head-right">
        <div class="connector-meta-right">
          ${connectorOriginBadgeHtml(item)}
          ${connectorShaHtml(item)}
        </div>
        <a class="quiet doc-help-link" href="#/docs/${esc(connectorDocSlug(p))}" data-focus-id="conn-guide-${esc(p)}">${docHelpIconSvg()}<span>${esc(wwText(`Passo a passo ${item.label}`, `${item.label} setup guide`))}</span></a>
        <button type="button" class="secondary vault-close-btn" data-action="close-vault-target" data-focus-id="close-vault-target" aria-label="${esc(wwText(`Fechar configuração de ${item.label}`, `Close ${item.label} settings`))}">${wwText("Fechar", "Close")}</button>
      </div>
    </header>
    <div class="connector-body">
      <label for="conn-url-${esc(p)}">${wwText("URL base", "Base URL")}
        <input id="conn-url-${esc(p)}" type="url" data-conn-provider="${esc(p)}" data-conn-field="base_url" placeholder="${esc(item.basePlaceholder)}" value="${esc(d.base_url)}" autocomplete="off" spellcheck="false" />
      </label>
      <div class="secret-pair-grid">
        <label for="conn-token-${esc(p)}">${wwText("Token de acesso pessoal (somente gravação)", "Personal Access Token (Write-Only)")}
          <span class="pwd-wrap">
            <input id="conn-token-${esc(p)}" type="${d.showToken ? "text" : "password"}" data-conn-provider="${esc(p)}" data-conn-field="token" placeholder="${esc(patPlaceholder)}" value="${esc(d.token)}" autocomplete="new-password" spellcheck="false" />
            <button type="button" class="pwd-toggle" data-action="toggle-vault-pwd" data-provider="${esc(p)}" data-target="token" aria-pressed="${d.showToken ? "true" : "false"}" aria-label="${esc(vaultVisibilityLabel(d.showToken, connectorSecretLabel("token", item.label)))}">${vaultUiIcon(d.showToken ? "eye-off" : "eye")}</button>
          </span>
        </label>
        <label for="conn-wh-${esc(p)}">${wwText("Segredo do webhook (somente gravação)", "Webhook Secret (Write-Only)")}
          <span class="pwd-wrap">
            <input id="conn-wh-${esc(p)}" type="${d.showWebhook ? "text" : "password"}" data-conn-provider="${esc(p)}" data-conn-field="webhook_secret" placeholder="${esc(whPlaceholder)}" value="${esc(d.webhook_secret)}" autocomplete="new-password" spellcheck="false" />
            <button type="button" class="pwd-toggle" data-action="toggle-vault-pwd" data-provider="${esc(p)}" data-target="webhook" aria-pressed="${d.showWebhook ? "true" : "false"}" aria-label="${esc(vaultVisibilityLabel(d.showWebhook, connectorSecretLabel("webhook", item.label)))}">${vaultUiIcon(d.showWebhook ? "eye-off" : "eye")}</button>
          </span>
        </label>
      </div>
      <div class="webhook-box">
        <div class="webhook-box-top">
          <span>${wwText("Endpoints de webhook · Cabeçalho nativo", "Webhook endpoints · Native header")}: <code>${esc(headersLabel)}</code></span>
        </div>
        <div class="webhook-route-group">
          <div class="webhook-route-head">
            <span class="scope-badge is-pipe">${wwText("Auto-roteado · Org / Repositório / Monorepo", "Auto-routed · Org / Repository / Monorepo")}</span>
            <span class="webhook-route-note">${wwText("1 único webhook roteia todas as pipelines vinculadas e caminhos file_path.", "1 org/repo webhook automatically routes all bound pipelines and monorepo paths.")}</span>
          </div>
          <div class="webhook-box-url">
            <code id="wh-auto-url-${esc(p)}" title="${esc(autoWebhookUrl)}">${esc(autoWebhookUrl)}</code>
            <button type="button" class="secondary" data-action="copy-connector-auto-webhook" data-provider="${esc(p)}" data-focus-id="copy-wh-auto-${esc(p)}">${vaultUiIcon("copy")}<span>${copiedAuto ? wwText("Copiado", "Copied") : wwText("Copiar URL auto", "Copy auto URL")}</span></button>
          </div>
        </div>
        <div class="webhook-route-group is-direct">
          <div class="webhook-box-top">
            <span>${wwText("Direto por pipeline (?pipeline_id=)", "Direct per-pipeline (?pipeline_id=)")}</span>
            ${pipeSelector}
          </div>
          <div class="webhook-box-url">
            <code id="wh-url-${esc(p)}" title="${esc(fullWebhookUrl)}">${esc(fullWebhookUrl)}</code>
            <button type="button" class="secondary" data-action="copy-connector-webhook" data-provider="${esc(p)}" data-focus-id="copy-wh-${esc(p)}">${vaultUiIcon("copy")}<span>${copied ? wwText("Copiado", "Copied") : wwText("Copiar URL", "Copy URL")}</span></button>
          </div>
        </div>
      </div>
      <div class="probe-row">
        <label class="sr-only" for="conn-repo-${esc(p)}">${wwText("Repositório de teste para", "Test repository for")} ${esc(item.label)}</label>
        <input id="conn-repo-${esc(p)}" type="text" data-conn-provider="${esc(p)}" data-conn-field="repo" placeholder="owner/repo (${wwText("ex.:", "e.g.")} ${esc(repoExample)})" value="${esc(d.repo)}" autocomplete="off" spellcheck="false" />
        <button type="button" class="secondary" data-action="test-connector" data-provider="${esc(p)}" data-focus-id="test-conn-${esc(p)}" ${busyMode === "test" ? "disabled" : ""}>${vaultUiIcon("probe")}<span>${wwText("Testar git ls-remote", "Test git ls-remote")}</span></button>
        ${probeBadgeHtml(p)}
      </div>
    </div>
    <footer class="connector-foot">
      <button type="button" class="quiet" data-action="revert-connector" data-provider="${esc(p)}" data-focus-id="revert-conn-${esc(p)}" ${canRevert && !busyMode ? "" : "disabled"} title="${canRevert ? wwText("Remover credencial gravada pela UI e voltar para variáveis ENV", "Remove the credential saved via the UI and revert to environment variables") : wwText("Disponível quando há credencial gravada via UI", "Available when a credential has been saved via the UI")}">${wwText("Reverter ENV", "Revert to ENV")}</button>
      <div class="connector-foot-right">
        ${item.updated_at ? `<span class="connector-updated" title="${esc(fullTime(item.updated_at))}">${wwText("Atualizado", "Updated")} ${timeTag(item.updated_at)}</span>` : ""}
        <button type="button" class="primary" data-action="save-connector" data-provider="${esc(p)}" data-focus-id="save-conn-${esc(p)}" ${busyMode === "save" ? "disabled" : ""}>${vaultUiIcon("save")}<span>${busyMode === "save" ? wwText("Salvando...", "Saving...") : wwText("Salvar conector", "Save connector")}</span></button>
      </div>
    </footer>
  </article>`;
}

function secretsCardHtml() {
  const sd = state.secretDraft;
  const rows = state.vaultSecrets.map((sec) => {
    const name = sec.name || sec.key || "";
    const src = sec.source || sec.origin || "ui";
    const isEnv = src === "env";
    const originPill = isEnv
      ? `<span class="pill pill-queued"><span class="pill-text">${wwText("Variável ENV", "Environment variable")}</span></span>`
      : `<span class="pill pill-succeeded"><span class="pill-text">${wwText("UI Cifrado", "Encrypted via UI")}</span></span>`;
    const secretType = String(sec.type || "env");
    const typeLabel = secretType === "file" ? wwText("Arquivo", "File") : secretType === "ssh_key" ? wwText("Chave SSH", "SSH key") : "Env";
    const typePill = `<span class="pill ${secretType === "env" ? "pill-queued" : "pill-succeeded"}"><span class="pill-text">${esc(typeLabel)}</span></span>`;
    const rawSha = sec.sha256_prefix || sec.value_sha256_prefix || sec.fingerprint || "";
    const shaHtml = rawSha
      ? `<code class="sha-pill">sha256:${esc(String(rawSha).replace(/^sha256:/i, ""))}</code>`
      : `<code class="sha-pill">—</code>`;
    const updated = sec.updated_at || sec.inserted_at;
    const whenHtml = updated ? timeTag(updated, true) : "—";
    const allowedPipes = Array.isArray(sec.pipelines) ? sec.pipelines.filter(Boolean) : [];
    const allowedBranches = Array.isArray(sec.branches) ? sec.branches.filter(Boolean) : [];
    const scopeChips = [];
    allowedPipes.forEach((p) => scopeChips.push(`<span class="scope-badge is-pipe">pipe: ${esc(p)}</span>`));
    allowedBranches.forEach((b) => scopeChips.push(`<span class="scope-badge is-branch">branch: ${esc(b)}</span>`));
    const scopeHtml = scopeChips.length
      ? `<div class="scope-chips">${scopeChips.join("")}</div>`
      : `<span class="scope-badge is-global">${wwText("Global", "Global")}</span>`;
    return `<tr>
      <th scope="row"><code class="name">${esc(name)}</code></th>
      <td>${originPill}</td>
      <td>${typePill}</td>
      <td>${scopeHtml}</td>
      <td>${shaHtml}</td>
      <td class="num">${whenHtml}</td>
      <td class="actions">
        <button type="button" class="quiet danger-quiet" data-action="delete-secret" data-name="${esc(name)}" data-focus-id="del-sec-${esc(name)}" ${isEnv && sec.removable === false ? "disabled" : ""} aria-label="${wwText("Remover segredo", "Remove secret")} ${esc(name)}">${wwText("Remover", "Remove")}</button>
      </td>
    </tr>`;
  }).join("");

  return `<section class="card secrets-card" aria-labelledby="secrets-title">
    <header class="secrets-head">
      <div>
        <h2 id="secrets-title">${wwText("Segredos de Step", "Step Secrets")} (<code class="elixir-var">&#36;{${wwText("NOME", "NAME")}}</code>)</h2>
        <p>${wwText("Tipo <code>env</code> injeta o valor no processo. Tipos <code>file</code> e <code>ssh_key</code> gravam arquivo 0600 e exportam só o caminho em <code>WALLY_SECRET_FILE_NOME</code>. Sem leitura via API.", "The <code>env</code> type injects the value into the process. The <code>file</code> and <code>ssh_key</code> types write a file with 0600 permissions and export only its path in <code>WALLY_SECRET_FILE_NAME</code>. The API cannot read the value.")}</p>
      </div>
      <div class="secrets-head-right">
        <span class="zero-leak-pill">${wwText("Zero-Leak · Somente gravação", "Zero-Leak · Write-Only")}</span>
        <a class="quiet doc-help-link" href="#/docs/segredos-de-step" data-focus-id="secrets-doc-guide">${docHelpIconSvg()}<span>${wwText("Passo a passo Segredos", "Secrets setup guide")}</span></a>
        <button type="button" class="secondary vault-close-btn" data-action="close-vault-target" data-focus-id="close-vault-target" aria-label="${wwText("Fechar configuração de Segredos de Step", "Close step secret settings")}">${wwText("Fechar", "Close")}</button>
      </div>
    </header>
    <form id="secret-form" class="secret-form" novalidate>
      <div class="secret-form-grid">
        <label for="secret-name">${wwText("Nome do segredo", "Secret name")}
          <input id="secret-name" class="secret-name-input" type="text" maxlength="64" pattern="^[A-Z0-9_]+$" placeholder="${wwText("EX: DEPLOY_TOKEN", "e.g. DEPLOY_TOKEN")}" value="${esc(sd.name)}" autocomplete="off" spellcheck="false" required />
        </label>
        <label for="secret-type">${wwText("Tipo", "Type")}
          <select id="secret-type" data-focus-id="secret-type">
            <option value="env"${(sd.type || "env") === "env" ? " selected" : ""}>env — ${wwText("variável de ambiente", "environment variable")}</option>
            <option value="file"${sd.type === "file" ? " selected" : ""}>file — ${wwText("arquivo 0600", "file with 0600 permissions")}</option>
            <option value="ssh_key"${sd.type === "ssh_key" ? " selected" : ""}>ssh_key — ${wwText("chave SSH", "SSH key")}</option>
          </select>
        </label>
        <label for="secret-value">${wwText("Valor cifrado (somente gravação)", "Encrypted value (write-only)")}
          <span class="pwd-wrap is-secret">
            <textarea id="secret-value" class="${sd.showValue ? "" : "is-masked"}" placeholder="${wwText("PEM e known_hosts precisam das quebras de linha. Cole o bloco inteiro; ele é cifrado em AES-256-GCM.", "PEM and known_hosts require line breaks. Paste the entire block. It will be encrypted with AES-256-GCM.")}" autocomplete="off" spellcheck="false" required>${esc(sd.value)}</textarea>
            <button type="button" class="pwd-toggle" data-action="toggle-vault-pwd" data-target="secret-val" aria-pressed="${sd.showValue ? "true" : "false"}" aria-label="${vaultVisibilityLabel(sd.showValue, wwText("valor do segredo", "secret value"))}">${vaultUiIcon(sd.showValue ? "eye-off" : "eye")}</button>
          </span>
        </label>
        <button type="submit" class="primary" data-focus-id="save-secret-btn" ${state.secretBusy ? "disabled" : ""}>${vaultUiIcon("lock")}<span>${state.secretBusy ? wwText("Gravando...", "Saving...") : wwText("Gravar segredo", "Save secret")}</span></button>
      </div>
      ${sd.type === "ssh_key"
        ? `<div class="secret-known-hosts">
        <label for="secret-known-hosts">${wwText("known_hosts (opcional; sem este campo o motor não executa ssh-keyscan)", "known_hosts (optional; the engine does not run ssh-keyscan if left blank)")}
          <textarea id="secret-known-hosts" placeholder="gitlab.example ssh-ed25519 AAAA..." autocomplete="off" spellcheck="false">${esc(sd.knownHosts || "")}</textarea>
        </label>
      </div>`
        : ""}
      <div class="secret-scope-grid">
        <label for="secret-pipelines">${wwText("Pipelines permitidas (vazio = todas; IDs ou nomes por vírgula)", "Allowed pipelines (blank = all; comma-separated IDs or names)")}
          <input id="secret-pipelines" type="text" placeholder="${wwText("ex.: deploy-core, release-api (vazio = global)", "e.g. deploy-core, release-api (blank = global)")}" value="${esc(sd.pipelines || "")}" autocomplete="off" spellcheck="false" />
        </label>
        <label for="secret-branches">${wwText("Branches permitidas (vazio = todas; ex.: main, release/*)", "Allowed branches (blank = all; e.g. main, release/*)")}
          <input id="secret-branches" type="text" placeholder="${wwText("ex.: main, release/* (vazio = todas)", "e.g. main, release/* (blank = all)")}" value="${esc(sd.branches || "")}" autocomplete="off" spellcheck="false" />
        </label>
      </div>
      <p class="secret-tip">Env: <code>echo "${wwText("Deploy com", "Deploy with")} &#36;DEPLOY_TOKEN"</code>. ${wwText("Arquivo ou chave SSH: leia", "File or SSH key: read")} <code>&#36;WALLY_SECRET_FILE_DEPLOY_TOKEN</code>. ${wwText("Nomes <code>SSH_*</code> só são válidos para file ou ssh_key. O conteúdo é removido do disco no fim do step e mascarado como", "Names matching <code>SSH_*</code> are valid only for file or ssh_key. The contents are removed from disk when the step ends and masked as")} <code>[redacted]</code>.</p>
    </form>
    ${state.vaultSecrets.length
      ? `<div class="table-wrap"><table><caption class="sr-only">${wwText("Segredos de Step cadastrados no cofre local com escopo", "Step secrets stored in the local vault and their scopes")}</caption><thead><tr><th scope="col">${wwText("Nome", "Name")}</th><th scope="col">${wwText("Origem", "Source")}</th><th scope="col">${wwText("Tipo", "Type")}</th><th scope="col">${wwText("Escopo", "Scope")}</th><th scope="col">${wwText("Fingerprint SHA-256", "SHA-256 fingerprint")}</th><th scope="col" class="num">${wwText("Atualizado em", "Updated at")}</th><th scope="col" class="actions">${wwText("Ação", "Action")}</th></tr></thead><tbody>${rows}</tbody></table></div>`
      : `<p class="empty">${wwText("Nenhum segredo de step cadastrado no cofre local.", "No step secrets stored in the local vault.")}</p>`}
  </section>`;
}

function adminTokenPanelHtml() {
  if (!state.adminPanelOpen) return "";
  const activeToken = getAdminToken();
  const authMode = (state.authSession && state.authSession.auth_mode) || state.vaultAdminAuthMode || "none";
  return `<section class="admin-token-panel" aria-label="${wwText("Autenticação Bearer da sessão", "Session Bearer authentication")}">
    <div class="admin-token-panel-head">
      <strong>${wwText("Token Bearer da Sessão", "Session Bearer Token")} (Authorization: Bearer)</strong>
      <div class="row-actions">
        <a class="quiet" href="#/auth">${wwText("Abrir Manager", "Open Manager")}</a>
        <button type="button" class="quiet" data-action="toggle-admin-panel" data-focus-id="close-admin-panel">${wwText("Fechar", "Close")}</button>
      </div>
    </div>
    <p>${wwText("Armazenado apenas em", "Stored only in")} <code>sessionStorage</code> (<code>wally_admin_token</code>) ${wwText("nesta aba. Modo reportado pela API:", "in this tab. Mode reported by the API:")} <code>${esc(authMode)}</code>.</p>
    <form id="admin-token-form" class="admin-token-row" novalidate>
      <label class="sr-only" for="admin-token-input">${wwText("Bearer Token Admin ou Salus PQC", "Admin or Salus PQC Bearer token")}</label>
      <span class="pwd-wrap">
        <input id="admin-token-input" type="${state.adminTokenShow ? "text" : "password"}" placeholder="${activeToken ? wwText("•••••••• (token ativo na sessão — digite para substituir)", "•••••••• (active session token — type to replace)") : wwText("Cole um token Salus PQC (Ed25519+ML-DSA-65) ou WALLY_ADMIN_TOKEN...", "Paste a Salus PQC token (Ed25519+ML-DSA-65) or WALLY_ADMIN_TOKEN...")}" value="${esc(state.adminTokenDraft)}" autocomplete="off" spellcheck="false" />
        <button type="button" class="pwd-toggle" data-action="toggle-vault-pwd" data-target="admin-token" aria-pressed="${state.adminTokenShow ? "true" : "false"}" aria-label="${vaultVisibilityLabel(state.adminTokenShow, wwText("Token Admin", "Admin token"))}">${vaultUiIcon(state.adminTokenShow ? "eye-off" : "eye")}</button>
      </span>
      <button type="submit" class="primary" data-focus-id="apply-admin-token">${wwText("Aplicar token", "Apply token")}</button>
      <button type="button" class="secondary" data-action="clear-admin-token" data-focus-id="clear-admin-token" ${activeToken ? "" : "disabled"}>${wwText("Limpar sessão", "Clear session")}</button>
    </form>
  </section>`;
}

function vaultIconDockHtml(list) {
  const active = state.activeVaultTarget;
  const actionFor = (expanded) => expanded
    ? wwText("clique para recolher configurações", "click to collapse settings")
    : wwText("clique para abrir configurações", "click to open settings");
  const connectorTiles = list.map((item) => {
    const p = item.provider;
    const isActive = active === p;
    const hasUi = item.token_source === "ui" || item.webhook_secret_source === "ui";
    const hasEnv = item.token_source === "env" || item.webhook_secret_source === "env";
    const isConfigured = hasUi || hasEnv || item.status === "configured" || item.token_configured || item.webhook_secret_configured;
    const dotCls = hasUi
      ? "vault-tile-dot is-ui"
      : hasEnv
        ? "vault-tile-dot is-env"
        : isConfigured
          ? "vault-tile-dot is-ui"
          : "vault-tile-dot";
    const statusDesc = hasUi
      ? wwText("Configurado via UI Cifrado", "Configured via UI (encrypted)")
      : hasEnv
        ? wwText("Configurado via variável ENV", "Configured via environment variable")
        : isConfigured
          ? wwText("Configurado", "Configured")
          : wwText("Aberto sem credencial", "Open without credentials");
    const actionDesc = actionFor(isActive);
    const fullLabel = `${item.label} — ${statusDesc} (${actionDesc})`;

    return `<button type="button" class="vault-icon-tile${isActive ? " is-active" : ""}" data-action="select-vault-target" data-vault-target="${esc(p)}" data-focus-id="vault-tile-${esc(p)}" aria-expanded="${isActive ? "true" : "false"}" aria-controls="vault-config-panel" aria-label="${esc(fullLabel)}" title="${esc(fullLabel)}">
      <span class="${dotCls}" aria-hidden="true"></span>
      <span class="vault-tile-emblem" aria-hidden="true">${forgeLogoSvg(p, 40)}</span>
      <span class="vault-tile-label">${esc(item.label)}</span>
    </button>`;
  });

  const secretCount = state.vaultSecrets.length;
  const secretsActive = active === "secrets";
  const secretStatusDesc = secretCount
    ? `${secretCount} ${secretCount === 1 ? wwText("segredo cadastrado", "secret stored") : wwText("segredos cadastrados", "secrets stored")}`
    : wwText("Nenhum segredo cadastrado", "No secrets stored");
  const secretsFullLabel = `${wwText("Segredos", "Secrets")} — ${secretStatusDesc} (${actionFor(secretsActive)})`;
  const secretIndicator = secretCount > 0
    ? `<span class="vault-tile-count num" aria-hidden="true">${secretCount}</span>`
    : `<span class="vault-tile-dot" aria-hidden="true"></span>`;

  const secretsTile = `<button type="button" class="vault-icon-tile${secretsActive ? " is-active" : ""}" data-action="select-vault-target" data-vault-target="secrets" data-focus-id="vault-tile-secrets" aria-expanded="${secretsActive ? "true" : "false"}" aria-controls="vault-config-panel" aria-label="${esc(secretsFullLabel)}" title="${esc(secretsFullLabel)}">
    ${secretIndicator}
    <span class="vault-tile-emblem" aria-hidden="true">${vaultSecretsEmblemSvg(40)}</span>
    <span class="vault-tile-label">${wwText("Segredos", "Secrets")}</span>
  </button>`;

  const notif = state.vaultNotification || normalizeVaultNotification(null);
  const alertsActive = active === "notifications";
  const alertStatusWord = !notif.configured
    ? wwText("Aberto", "Open")
    : (notif.enabled ? wwText("Configurado", "Configured") : wwText("Pausado", "Paused"));
  const alertDotCls = !notif.configured
    ? "vault-tile-dot"
    : (notif.enabled ? "vault-tile-dot is-ui" : "vault-tile-dot is-env");
  const alertSubCls = !notif.configured
    ? "vault-tile-sub"
    : (notif.enabled ? "vault-tile-sub is-ok" : "vault-tile-sub is-paused");
  const alertsFullLabel = `${wwText("Alertas", "Alerts")} — ${alertStatusWord} (${actionFor(alertsActive)})`;

  const alertsTile = `<button type="button" class="vault-icon-tile${alertsActive ? " is-active" : ""}" data-action="select-vault-target" data-vault-target="notifications" data-focus-id="vault-tile-notifications" aria-expanded="${alertsActive ? "true" : "false"}" aria-controls="vault-config-panel" aria-label="${esc(alertsFullLabel)}" title="${esc(alertsFullLabel)}">
    <span class="${alertDotCls}" aria-hidden="true"></span>
    <span class="vault-tile-emblem" aria-hidden="true">${vaultAlertsEmblemSvg(40)}</span>
    <span class="vault-tile-label">${wwText("Alertas", "Alerts")}</span>
    <span class="${alertSubCls}">${esc(alertStatusWord)}</span>
  </button>`;

  const iamCfg = state.iamConfig || { provider: (state.authSession && state.authSession.iam_provider) || "none", source: (state.authSession && state.authSession.iam_source) || "none" };
  const iamActive = active === "iam";
  const iamProv = iamCfg.provider || "none";
  const iamWord = iamProv === "salus" ? "Salus PQC" : iamProv === "oidc" ? "OIDC / JWKS" : wwText("Token Local", "Local Token");
  const iamDotCls = iamCfg.source === "ui"
    ? "vault-tile-dot is-ui"
    : iamCfg.source === "env"
      ? "vault-tile-dot is-env"
      : "vault-tile-dot";
  const iamSubCls = iamProv !== "none" ? "vault-tile-sub is-ok" : "vault-tile-sub";
  const iamFullLabel = `${wwText("Identidade (IAM)", "Identity (IAM)")} — ${iamWord} (${actionFor(iamActive)})`;

  const iamTile = `<button type="button" class="vault-icon-tile${iamActive ? " is-active" : ""}" data-action="select-vault-target" data-vault-target="iam" data-focus-id="vault-tile-iam" aria-expanded="${iamActive ? "true" : "false"}" aria-controls="vault-config-panel" aria-label="${esc(iamFullLabel)}" title="${esc(iamFullLabel)}">
    <span class="${iamDotCls}" aria-hidden="true"></span>
    <span class="vault-tile-emblem" aria-hidden="true">${vaultIamEmblemSvg(40)}</span>
    <span class="vault-tile-label">${wwText("Identidade (IAM)", "Identity (IAM)")}</span>
    <span class="${iamSubCls}">${esc(iamWord)}</span>
  </button>`;

  return `<div class="vault-icon-dock" role="group" aria-label="${wwText("Integrações SCM, cofre de segredos, alertas outbound e identidade IAM", "SCM integrations, secrets vault, outbound alerts and IAM identity")}">${connectorTiles.join("")}${secretsTile}${alertsTile}${iamTile}</div>`;
}

function notificationProbeBadgeHtml() {
  const probe = state.notificationProbe;
  if (!probe) return `<span id="notif-probe-badge" class="probe-badge">${wwText("Pronto para teste", "Ready to test")}</span>`;
  const cls = probe.state === "ok"
    ? "probe-badge is-ok"
    : probe.state === "bad"
      ? "probe-badge is-bad"
      : probe.state === "running"
        ? "probe-badge is-running"
        : "probe-badge";
  return `<span id="notif-probe-badge" class="${cls}" role="status">${esc(probe.text)}</span>`;
}

function updateNotificationProbeDom() {
  const badgeEl = document.getElementById("notif-probe-badge");
  if (badgeEl) {
    const tmp = document.createElement("div");
    tmp.innerHTML = notificationProbeBadgeHtml();
    if (tmp.firstElementChild) badgeEl.replaceWith(tmp.firstElementChild);
  }
  const testBtn = document.querySelector('[data-action="test-notification"]');
  if (testBtn) {
    testBtn.disabled = state.notificationBusy === "test";
  }
}

function notificationUrlPlaceholder(notif, kind) {
  if (notif && notif.configured) {
    const hostMask = notif.target_host ? `${notif.target_host}/•••` : wwText("webhook cifrado", "encrypted webhook");
    return `•••••••• (${hostMask} ${wwText("configurado — deixe vazio para manter URL atual", "configured — leave blank to keep the current URL")})`;
  }
  if (kind === "discord") return "https://discord.com/api/webhooks/...";
  if (kind === "slack") return "https://hooks.slack.com/services/...";
  return wwText("https://ops.exemplo.interno/webhooks/wally-west", "https://ops.example.internal/webhooks/wally-west");
}

function notificationsCardHtml() {
  const notif = state.vaultNotification || normalizeVaultNotification(null);
  const nd = state.notificationDraft;
  const busy = state.notificationBusy;
  const selectedEvents = new Set(Array.isArray(nd.events) ? nd.events : []);

  const statusBadge = !notif.configured
    ? `<span class="pill pill-open">${statusGlyph("open")}<span class="pill-text">${wwText("Aberto", "Open")}</span></span>`
    : notif.enabled
      ? `<span class="pill pill-succeeded">${statusGlyph("configured")}<span class="pill-text">${wwText("Configurado", "Configured")}</span></span>`
      : `<span class="pill pill-queued">${statusGlyph("queued")}<span class="pill-text">${wwText("Pausado", "Paused")}</span></span>`;

  const urlSha = notif.url_sha256_prefix ? String(notif.url_sha256_prefix).replace(/^sha256:/i, "") : "";
  const secSha = notif.signing_secret_sha256_prefix ? String(notif.signing_secret_sha256_prefix).replace(/^sha256:/i, "") : "";
  const shaParts = [];
  if (notif.target_host) shaParts.push(`Host: ${notif.target_host}`);
  if (urlSha) shaParts.push(`URL: sha256:${urlSha}`);
  if (secSha) shaParts.push(`HMAC: sha256:${secSha}`);
  const shaPill = urlSha
    ? `<code class="sha-pill" title="${esc(shaParts.join(" · "))}">${notif.target_host ? `${esc(notif.target_host)} · ` : ""}sha256:${esc(urlSha)}</code>`
    : `<code class="sha-pill">${wwText("sem webhook", "no webhook")}</code>`;

  const secretPlaceholder = nd.clear_signing_secret
    ? wwText("(segredo HMAC marcado para limpeza ao gravar)", "(HMAC secret marked for clearing on save)")
    : notif.signing_secret_configured
      ? `•••••••• (${secSha ? `sha256:${secSha} — ` : ""}${wwText("configurado — preencha apenas para rotacionar", "configured — enter a value only to rotate")})`
      : wwText("Opcional — assina entregas com HMAC-SHA256...", "Optional — signs deliveries with HMAC-SHA256...");

  const clearSecretBtn = notif.signing_secret_configured
    ? `<button type="button" class="quiet danger-quiet notif-clear-secret-btn" data-action="clear-notification-secret" data-focus-id="clear-notif-secret" ${busy ? "disabled" : ""}>${busy === "clear-secret" ? wwText("Limpando...", "Clearing...") : wwText("Limpar segredo", "Clear secret")}</button>`
    : "";

  const eventOptionsHtml = NOTIFICATION_EVENTS_CATALOG.map((ev) => {
    const id = `notif-ev-${ev.key.replace(/[^a-z0-9]/gi, "-")}`;
    const checked = selectedEvents.has(ev.key);
    return `<label class="notif-event-option" for="${esc(id)}">
      <input id="${esc(id)}" type="checkbox" data-notif-event="${esc(ev.key)}"${checked ? " checked" : ""} ${busy === "save" ? "disabled" : ""} />
      <span class="notif-event-copy">
        <strong>${esc(ev.label)}</strong>
        <code>${esc(ev.key)}</code>
      </span>
    </label>`;
  }).join("");

  return `<section class="notifications-card" aria-labelledby="notifications-title">
    <header class="connector-head">
      <div class="connector-id">
        <div class="forge-badge" aria-hidden="true">${vaultAlertsEmblemSvg(24)}</div>
        <div class="connector-title-wrap">
          <h2 id="notifications-title">${wwText("Alertas Outbound", "Outbound alerts")}</h2>
          <div class="cap-pills">
            <span class="cap-pill">AES-256-GCM</span>
            <span class="cap-pill">Discord · Slack · Webhook HMAC</span>
            <span class="cap-pill">Write-Only</span>
          </div>
        </div>
      </div>
      <div class="connector-head-right">
        <div class="connector-meta-right">
          ${statusBadge}
          ${shaPill}
        </div>
        <button type="button" class="secondary vault-close-btn" data-action="close-vault-target" data-focus-id="close-vault-target" aria-label="${wwText("Fechar configuração de Alertas Outbound", "Close outbound alert settings")}">${wwText("Fechar", "Close")}</button>
      </div>
    </header>
    <form id="notifications-form" novalidate>
      <div class="connector-body">
        <div class="notif-top-grid">
          <label for="notif-kind">${wwText("Canal", "Channel")}
            <select id="notif-kind" ${busy === "save" ? "disabled" : ""}>
              <option value="discord"${nd.kind === "discord" ? " selected" : ""}>Discord (Rich Embed)</option>
              <option value="webhook"${nd.kind === "webhook" ? " selected" : ""}>Webhook JSON (HMAC-SHA256)</option>
              <option value="slack"${nd.kind === "slack" ? " selected" : ""}>Slack Webhook</option>
            </select>
          </label>
          <div class="notif-enabled-box">
            <label class="check-inline" for="notif-enabled">
              <input id="notif-enabled" type="checkbox"${nd.enabled ? " checked" : ""} ${busy === "save" ? "disabled" : ""} />
              ${wwText("Canal ativo", "Channel enabled")}
            </label>
          </div>
        </div>
        <div class="secret-pair-grid">
          <label for="notif-url">${wwText("URL do Webhook (cifrada em AES-256-GCM)", "Webhook URL (encrypted with AES-256-GCM)")}
            <span class="pwd-wrap">
              <input id="notif-url" type="${nd.showUrl ? "text" : "password"}" placeholder="${esc(notificationUrlPlaceholder(notif, nd.kind))}" value="${esc(nd.url)}" autocomplete="new-password" spellcheck="false" ${busy === "save" ? "disabled" : ""} />
              <button type="button" class="pwd-toggle" data-action="toggle-vault-pwd" data-target="notif-url" aria-pressed="${nd.showUrl ? "true" : "false"}" aria-label="${nd.showUrl ? wwText("Ocultar", "Hide") : wwText("Mostrar", "Show")} ${wwText("URL do Webhook", "webhook URL")}">${vaultUiIcon(nd.showUrl ? "eye-off" : "eye")}</button>
            </span>
          </label>
          <div>
            <div class="notif-field-head">
              <label for="notif-secret">${wwText("Segredo de assinatura HMAC (x-wally-signature-256)", "HMAC signing secret (x-wally-signature-256)")}</label>
              ${clearSecretBtn}
            </div>
            <span class="pwd-wrap">
              <input id="notif-secret" type="${nd.showSecret ? "text" : "password"}" placeholder="${esc(secretPlaceholder)}" value="${esc(nd.signing_secret)}" autocomplete="new-password" spellcheck="false" ${busy === "save" ? "disabled" : ""} />
              <button type="button" class="pwd-toggle" data-action="toggle-vault-pwd" data-target="notif-secret" aria-pressed="${nd.showSecret ? "true" : "false"}" aria-label="${nd.showSecret ? wwText("Ocultar", "Hide") : wwText("Mostrar", "Show")} ${wwText("segredo de assinatura HMAC", "HMAC signing secret")}">${vaultUiIcon(nd.showSecret ? "eye-off" : "eye")}</button>
            </span>
          </div>
        </div>
        <fieldset class="notif-events-fieldset">
          <legend>${wwText("Eventos disparadores", "Trigger events")}</legend>
          <div class="notif-events-grid">
            ${eventOptionsHtml}
          </div>
        </fieldset>
        <div class="notif-test-bar">
          <div class="notif-test-left">
            <button type="button" class="secondary" data-action="test-notification" data-focus-id="test-notif-btn" ${busy === "test" ? "disabled" : ""}>${vaultUiIcon("send")}<span>${busy === "test" ? wwText("Disparando...", "Sending...") : wwText("Disparar teste", "Send test")}</span></button>
            ${notificationProbeBadgeHtml()}
          </div>
          <span class="hint">${wwText("Envia payload assinado de verificação ao destino configurado no cofre.", "Sends a signed verification payload to the destination stored in the vault.")}</span>
        </div>
      </div>
      <footer class="connector-foot">
        <button type="button" class="quiet danger-quiet" data-action="delete-notification" data-focus-id="delete-notif-btn" ${notif.configured && !busy ? "" : "disabled"}>${busy === "delete" ? wwText("Removendo...", "Removing...") : wwText("Remover", "Remove")}</button>
        <div class="connector-foot-right">
          ${notif.updated_at ? `<span class="connector-updated" title="${esc(fullTime(notif.updated_at))}">${wwText("Atualizado", "Updated")} ${timeTag(notif.updated_at)}</span>` : ""}
          <button type="submit" class="primary" data-focus-id="save-notif-btn" ${busy === "save" ? "disabled" : ""}>${vaultUiIcon("save")}<span>${busy === "save" ? wwText("Gravando...", "Saving...") : wwText("Gravar alerta", "Save alert")}</span></button>
        </div>
      </footer>
    </form>
  </section>`;
}

function headlessOpenApiStripHtml() {
  const sys = state.systemUi && state.systemUi.loaded ? state.systemUi : normalizeSystemUi(null);
  const oci = activeOciRuntimeName();
  const runtimePill = oci
    ? `<span class="scope-badge is-pipe">${wwText("runtime oci:", "oci runtime:")} ${esc(oci)}</span>`
    : `<span class="scope-badge">${wwText("runtime oci: sh local", "oci runtime: local sh")}</span>`;
  const isLocked = Boolean(sys.locked || sys.locked_by_env || sys.source === "env_locked");
  const s2sReady = Boolean(sys.s2s_ready || sys.s2s_recovery_ready);
  const modePill = isLocked
    ? `<span class="pill pill-queued">${statusGlyph("queued")}<span class="pill-text">${wwText("Travada por ENV", "Locked by ENV")}</span></span>`
    : sys.source === "ui_override"
      ? `<span class="pill pill-succeeded">${statusGlyph("configured")}<span class="pill-text">${wwText("Override Cofre", "Vault override")}</span></span>`
      : `<span class="pill pill-succeeded">${statusGlyph("succeeded")}<span class="pill-text">${wwText("Console Ativa", "Console active")}</span></span>`;
  const s2sPill = `<span class="scope-badge${s2sReady ? " is-pipe" : ""}">S2S Ready: ${s2sReady ? wwText("Pronto", "Ready") : wwText("Pendente", "Pending")}</span>`;
  const cookiePill = `<span class="scope-badge">Cookies: ${sys.cookie_auth_enabled !== false ? wwText("Ativos", "Enabled") : wwText("Desativados", "Disabled")}</span>`;
  const canDisableUi = !isLocked && s2sReady;
  const blockReason = isLocked
    ? wwText("Modo da console web travado por variável de ambiente (WALLY_SERVE_UI) no boot do servidor.", "Web console mode is locked by the WALLY_SERVE_UI environment variable at server boot.")
    : !s2sReady
      ? wwText("Proteção anti-lockout: configure um WALLY_ADMIN_TOKEN ou provedor IAM S2S antes de desativar a console web.", "Anti-lockout protection: configure WALLY_ADMIN_TOKEN or an S2S IAM provider before disabling the web console.")
      : "";

  return `<aside class="headless-api-strip" aria-label="${wwText("Console Web e Operação Headless S2S", "Web console and Headless S2S operation")}">
    <div class="headless-api-copy">
      <div class="headless-api-title">
        <span>${wwText("Console Web &amp; Operação Headless S2S", "Web console &amp; Headless S2S operation")}</span>
        ${modePill}
        ${s2sPill}
        ${cookiePill}
        ${runtimePill}
      </div>
      <p>${wwText("Desacople a interface web em tempo real para operar o motor REST/SSE 100% Headless (<code>/api/v1/*</code>, <code>/health</code>, <code>/metrics</code>) integrado ao ADP ou automações S2S, mantendo reativação autenticada via API.", "Detach the live web UI to run the REST/SSE engine fully headless (<code>/api/v1/*</code>, <code>/health</code>, <code>/metrics</code>) for ADP or S2S automation, while keeping authenticated reactivation through the API.")}</p>
      ${blockReason ? `<p class="headless-lock-note">${esc(blockReason)}</p>` : ""}
    </div>
    <div class="headless-api-actions">
      <a class="secondary openapi-link" href="/api/v1/openapi.json" target="_blank" rel="noopener noreferrer" data-focus-id="open-openapi-spec">${vaultUiIcon("openapi")}<span>OpenAPI 3.1 (/api/v1/openapi.json)</span></a>
      <button type="button" class="quiet" data-action="copy-openapi-url" data-focus-id="copy-openapi-url">${vaultUiIcon("copy")}<span>${state.copiedOpenApi ? wwText("Copiado", "Copied") : wwText("Copiar URL", "Copy URL")}</span></button>
      <button type="button" class="secondary danger-btn" data-action="open-headless-modal" data-focus-id="open-headless-modal" ${canDisableUi ? "" : "disabled"} ${blockReason ? `title="${esc(blockReason)}"` : ""}>${wwText("Desativar Console Web…", "Disable web console…")}</button>
    </div>
  </aside>`;
}

function headlessConfirmModalHtml() {
  const hm = state.headlessModal;
  if (!hm || !hm.open) return "";
  const sys = state.systemUi && state.systemUi.loaded ? state.systemUi : normalizeSystemUi(null);
  const curlCmd = sys.reactivate_curl || defaultReactivateCurl();
  const confirmed = String(hm.confirmText || "").trim() === "HEADLESS";

  return `<div class="modal-backdrop" data-action="backdrop-close-headless-modal">
    <div id="headless-modal" class="modal-card headless-modal-card" role="dialog" aria-modal="true" aria-labelledby="headless-modal-title">
      <header class="modal-head">
        <h2 id="headless-modal-title">${wwText("Desativar Console Web (Modo Headless S2S)", "Disable web console (Headless S2S mode)")}</h2>
        <button type="button" class="quiet" data-action="close-headless-modal" data-focus-id="close-headless-modal" ${hm.busy ? "disabled" : ""}>${wwText("Fechar", "Close")}</button>
      </header>
      <form id="headless-modal-form" novalidate>
        <div class="modal-body">
          ${hm.error ? `<p class="banner" role="alert">${esc(hm.error)}</p>` : ""}
          <p class="gate-form-note">${wwText("Ao confirmar, todos os assets estáticos (<code>/</code>, <code>/app.js</code>, <code>/app.css</code>) passarão a responder <code>404 NOT_FOUND</code> imediatamente, enquanto os endpoints <code>/api/v1/*</code>, <code>/health</code> e <code>/metrics</code> continuarão ativos. Guarde o comando de reativação abaixo antes de prosseguir:", "On confirm, all static assets (<code>/</code>, <code>/app.js</code>, <code>/app.css</code>) will immediately return <code>404 NOT_FOUND</code>, while <code>/api/v1/*</code>, <code>/health</code> and <code>/metrics</code> stay active. Save the reactivation command below before continuing:")}</p>
          <div class="minted-curl-block headless-curl-box">
            <div class="minted-curl-head">
              <span>${wwText("Comando S2S de reativação da console", "S2S command to re-enable the console")}</span>
              <button type="button" class="secondary" data-action="copy-reactivate-curl" data-focus-id="copy-reactivate-curl">${vaultUiIcon("copy")}<span>${hm.copiedCurl ? wwText("cURL Copiado", "cURL copied") : wwText("Copiar cURL de reativação", "Copy reactivation cURL")}</span></button>
            </div>
            <pre class="minted-curl-pre"><code>${esc(curlCmd)}</code></pre>
          </div>
          <label class="check-inline" for="headless-disable-cookie">
            <input id="headless-disable-cookie" type="checkbox" ${hm.disableCookieAuth ? "checked" : ""} ${hm.busy ? "disabled" : ""} />
            ${wwText("Desativar também autenticação por cookie de navegador (aceitar apenas Bearer Token S2S)", "Also disable browser cookie authentication (accept S2S Bearer tokens only)")}
          </label>
          <label for="headless-confirm-input">${wwText("Digite", "Type")} <code>HEADLESS</code> ${wwText("em maiúsculas para confirmar a desativação", "in uppercase to confirm disabling")}
            <input id="headless-confirm-input" class="secret-name-input" type="text" placeholder="HEADLESS" value="${esc(hm.confirmText)}" autocomplete="off" spellcheck="false" required ${hm.busy ? "disabled" : ""} />
          </label>
        </div>
        <footer class="modal-foot">
          <button type="button" class="secondary" data-action="close-headless-modal" ${hm.busy ? "disabled" : ""}>${wwText("Cancelar", "Cancel")}</button>
          <button type="submit" class="primary danger-solid-btn" data-focus-id="submit-headless-modal" ${(!confirmed || hm.busy) ? "disabled" : ""}>${hm.busy ? wwText("Desativando Console...", "Disabling console...") : wwText("Confirmar Modo Headless", "Confirm headless mode")}</button>
        </footer>
      </form>
    </div>
  </div>`;
}

function headlessDeactivatedView() {
  document.title = wwText("Modo Headless S2S Ativo — Wally West", "Headless S2S mode active — Wally West");
  const sys = state.systemUi && state.systemUi.loaded ? state.systemUi : normalizeSystemUi(null);
  const curlCmd = sys.reactivate_curl || defaultReactivateCurl();
  const busyReactivate = state.headlessModal && state.headlessModal.busy;

  return `<main id="conteudo" class="login-gate-shell" tabindex="-1">
    <section class="card headless-deactivated-card" aria-labelledby="headless-live-title">
      <header class="headless-deactivated-head">
        <div class="login-hero-mark" aria-hidden="true">${brandEmblemSvg(56, "headless")}</div>
        <div>
          <span class="pill pill-succeeded">${statusGlyph("succeeded")}<span class="pill-text">${wwText("MODO HEADLESS S2S ATIVO", "HEADLESS S2S MODE ACTIVE")}</span></span>
          <h1 id="headless-live-title">${wwText("Console Web Desativada neste Nó", "Web console disabled on this node")}</h1>
          <p class="lede">${wwText("Os assets estáticos da UI foram desligados com sucesso. O plano de controle REST/SSE (<code>/api/v1/*</code>, <code>/health</code>, <code>/metrics</code>) permanece 100% operacional.", "Static UI assets were disabled successfully. The REST/SSE control plane (<code>/api/v1/*</code>, <code>/health</code>, <code>/metrics</code>) remains fully operational.")}</p>
        </div>
      </header>
      ${state.headlessModal && state.headlessModal.error ? `<p class="banner" role="alert">${esc(state.headlessModal.error)}</p>` : ""}
      <div class="minted-curl-block headless-curl-box">
        <div class="minted-curl-head">
          <span>${wwText("Reativar Console Web remotamente via API S2S", "Re-enable the web console remotely via the S2S API")}</span>
          <button type="button" class="primary" data-action="copy-reactivate-curl" data-focus-id="copy-reactivate-curl">${vaultUiIcon("copy")}<span>${state.headlessCopiedCurl ? wwText("cURL Copiado", "cURL copied") : wwText("Copiar cURL de reativação", "Copy reactivation cURL")}</span></button>
        </div>
        <pre class="minted-curl-pre"><code>${esc(curlCmd)}</code></pre>
      </div>
      <footer class="headless-deactivated-foot">
        <a class="secondary openapi-link" href="/api/v1/openapi.json" target="_blank" rel="noopener noreferrer">${vaultUiIcon("openapi")}<span>${wwText("Abrir OpenAPI 3.1 (/api/v1/openapi.json)", "Open OpenAPI 3.1 (/api/v1/openapi.json)")}</span></a>
        <button type="button" class="secondary" data-action="reactivate-console-now" data-focus-id="reactivate-console-now" ${busyReactivate ? "disabled" : ""}>${busyReactivate ? wwText("Reativando...", "Re-enabling...") : wwText("Reativar Console Web nesta sessão", "Re-enable the web console in this session")}</button>
      </footer>
    </section>
  </main>`;
}

function openHeadlessModal(returnFocusId = "open-headless-modal") {
  const sys = state.systemUi && state.systemUi.loaded ? state.systemUi : normalizeSystemUi(null);
  if (sys.locked || sys.locked_by_env || !(sys.s2s_ready || sys.s2s_recovery_ready)) return;
  state.cmdkOpen = false;
  state.triggerModal.open = false;
  if (state.userModal) state.userModal.open = false;
  state.headlessModal = {
    open: true,
    confirmText: "",
    disableCookieAuth: false,
    busy: false,
    error: "",
    copiedCurl: false,
    returnFocusId
  };
  state.focusId = "copy-reactivate-curl";
  render();
}

function closeHeadlessModal() {
  if (!state.headlessModal || !state.headlessModal.open) return;
  const back = state.headlessModal.returnFocusId || "open-headless-modal";
  state.headlessModal = {
    ...state.headlessModal,
    open: false,
    confirmText: "",
    busy: false,
    error: ""
  };
  state.focusId = back;
  render();
}

async function copyReactivateCurl() {
  const sys = state.systemUi && state.systemUi.loaded ? state.systemUi : normalizeSystemUi(null);
  const curlCmd = sys.reactivate_curl || defaultReactivateCurl();
  await copyTextToClipboard(curlCmd);
  if (state.headlessModal && state.headlessModal.open) {
    state.headlessModal.copiedCurl = true;
  }
  state.headlessCopiedCurl = true;
  announce(wwText("Comando cURL de reativação copiado para a área de transferência.", "Reactivation cURL command copied to the clipboard."));
  render();
  window.setTimeout(() => {
    if (state.headlessModal) state.headlessModal.copiedCurl = false;
    state.headlessCopiedCurl = false;
    render();
  }, 1800);
}

function translateSystemUiError(error) {
  const code = String((error && (error.code || (error.body && error.body.error))) || "").trim().toUpperCase();
  const msg = String((error && error.message) || "").trim();
  if (code === "FRONTEND_MODE_LOCKED_BY_ENV" || code === "FRONTEND_MODE_LOCKOUT_BY_ENV" || msg.toUpperCase().includes("LOCKED_BY_ENV")) {
    return wwText("O modo da console web está travado por variável de ambiente (WALLY_SERVE_UI) e não pode ser alterado em runtime.", "Web console mode is locked by the WALLY_SERVE_UI environment variable and cannot be changed at runtime.");
  }
  if (code === "UI_DISABLE_LOCKOUT_RISK" || msg.toUpperCase().includes("UI_DISABLE_LOCKOUT_RISK")) {
    return wwText("Bloqueado pelo guardião anti-lockout (409): configure e autentique uma credencial S2S/Bearer capaz de reativar a console antes de desligá-la.", "Blocked by the anti-lockout guard (409): configure and authenticate an S2S/Bearer credential that can re-enable the console before disabling it.");
  }
  return msg || wwText("Não foi possível alterar o modo da console web.", "Could not change the web console mode.");
}

async function submitHeadlessModal(event) {
  event.preventDefault();
  const hm = state.headlessModal;
  if (!hm || !hm.open || hm.busy) return;
  const inputEl = document.getElementById("headless-confirm-input");
  const cookieEl = document.getElementById("headless-disable-cookie");
  if (inputEl) hm.confirmText = inputEl.value;
  if (cookieEl) hm.disableCookieAuth = Boolean(cookieEl.checked);

  if (String(hm.confirmText || "").trim() !== "HEADLESS") {
    hm.error = wwText("Digite exatamente HEADLESS em maiúsculas para confirmar.", "Type HEADLESS exactly in uppercase to confirm.");
    state.focusId = "headless-confirm-input";
    render();
    return;
  }

  hm.busy = true;
  hm.error = "";
  render();

  try {
    const res = await api("/api/v1/system/ui", {
      method: "PUT",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        frontend_enabled: false,
        confirm_headless: "HEADLESS",
        disable_cookie_auth: Boolean(hm.disableCookieAuth)
      })
    });
    state.systemUi = normalizeSystemUi(res);
    state.headlessModal = { ...hm, open: false, confirmText: "", busy: false, error: "" };
    state.headlessDeactivated = state.systemUi.frontend_enabled === false;
    if (state.headlessDeactivated) {
      stopEventsStream();
      stopFallbackPollTimer();
      announce(wwText("Console web desativada. Modo Headless S2S ativo.", "Web console disabled. Headless S2S mode is active."));
    }
    state.focusId = "copy-reactivate-curl";
    render();
  } catch (error) {
    hm.busy = false;
    if (error && error.handledByAuthGate) return;
    hm.error = translateSystemUiError(error);
    render();
  }
}

async function reactivateConsoleNow() {
  if (state.headlessModal && state.headlessModal.busy) return;
  state.headlessModal.busy = true;
  state.headlessModal.error = "";
  render();
  try {
    const res = await api("/api/v1/system/ui", {
      method: "PUT",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ frontend_enabled: true })
    });
    state.systemUi = normalizeSystemUi(res);
    state.headlessDeactivated = false;
    state.headlessModal.busy = false;
    state.vaultNotice = wwText("Console web reativada com sucesso.", "Web console re-enabled successfully.");
    announce(wwText("Console web reativada.", "Web console re-enabled."));
    resetFallbackPollTimer();
    restartEventsStream();
    render();
  } catch (error) {
    state.headlessModal.busy = false;
    state.headlessModal.error = translateSystemUiError(error);
    render();
  }
}

function vaultStorageIconSvg() {
  return `<svg viewBox="0 0 20 20" width="18" height="18" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">
    <ellipse cx="10" cy="4.6" rx="6.4" ry="2.4" />
    <path d="M3.6 4.6v5.2c0 1.33 2.87 2.4 6.4 2.4s6.4-1.07 6.4-2.4V4.6" />
    <path d="M3.6 9.8v5.4c0 1.33 2.87 2.4 6.4 2.4s6.4-1.07 6.4-2.4V9.8" />
  </svg>`;
}

function localizeStorageAdvisorReason(reason) {
  const raw = String(reason || "");
  if (wwText("pt", "en") !== "en") return raw;
  const runsMatch = raw.match(/^Volume acumulado de (\d+) runs disparadas atingiu o limiar recomendado \((\d+)\)\.$/);
  if (runsMatch) {
    return `Cumulative volume of ${runsMatch[1]} triggered runs reached the recommended threshold (${runsMatch[2]}).`;
  }
  const pipesMatch = raw.match(/^Total de (\d+) pipelines cadastradas atingiu o limiar recomendado \((\d+)\)\.$/);
  if (pipesMatch) {
    return `Total of ${pipesMatch[1]} registered pipelines reached the recommended threshold (${pipesMatch[2]}).`;
  }
  const detsMatch = raw.match(/^Tamanho do arquivo DETS \(([0-9.]+) MiB\) atingiu o limiar preventivo \((\d+) MiB de (\d+) MiB\)\.$/);
  if (detsMatch) {
    return `DETS file size (${detsMatch[1]} MiB) reached the preventive threshold (${detsMatch[2]} MiB of ${detsMatch[3]} MiB).`;
  }
  return raw;
}

function tieredStorageAdvisorBannerHtml(st) {
  const healthRecommends = Boolean(state.health && state.health.storage_recommended === true);
  const rec = st.recommendation || { should_enable: false, reasons: [], thresholds: {} };
  const shouldAdvise = !st.tiered_enabled && (Boolean(rec.should_enable) || healthRecommends);
  if (!shouldAdvise) return "";

  const thr = rec.thresholds || {};
  const reasons = Array.isArray(rec.reasons) && rec.reasons.length
    ? rec.reasons.map(localizeStorageAdvisorReason)
    : [
        wwText(`Volume operacional acima do limiar consultivo (${thr.recommend_runs || 500} deploys, ${thr.recommend_pipelines || 100} pipelines ou ${thr.recommend_dets_mb || 256} MiB no arquivo DETS).`, `Operational volume is above the advisory threshold (${thr.recommend_runs || 500} deploys, ${thr.recommend_pipelines || 100} pipelines or ${thr.recommend_dets_mb || 256} MiB in the DETS file).`)
      ];

  const itemsHtml = reasons.map((reason) => `<li>${esc(reason)}</li>`).join("");

  return `<div class="storage-advisor-banner" role="status" aria-label="${wwText("Consultor automático de escala de armazenamento", "Automatic storage scale advisor")}">
    <div class="storage-advisor-head">
      <strong>${wwText("Consultor de Escala (Threshold Advisor): Recomendado ativar o Armazenamento em Camadas", "Scale advisor (Threshold Advisor): enabling tiered storage is recommended")}</strong>
    </div>
    <ul class="storage-advisor-reasons">${itemsHtml}</ul>
    <p class="storage-advisor-note">${wwText("Ativar este módulo externaliza os logs de steps para arquivos <code>.log.gz</code> fora da tabela DETS de 2 GiB e preserva execuções podadas e rotações de auditoria em pacotes frios <code>.jsonl.gz</code> sem exigir banco SQL externo.", "Enabling this module offloads step logs to <code>.log.gz</code> files outside the 2 GiB DETS table and keeps pruned runs and audit rotations in cold <code>.jsonl.gz</code> packs without an external SQL database.")}</p>
  </div>`;
}

function coldArchiveDrawerHtml(st) {
  if (!state.storageArchiveOpen) return "";
  const loading = state.storageBusy === "archive";
  const runs = Array.isArray(state.storageArchiveRuns) ? state.storageArchiveRuns : [];

  let contentHtml = "";
  if (state.storageArchiveError) {
    contentHtml = `<p class="banner" role="alert">${esc(state.storageArchiveError)}</p>`;
  } else if (loading && !state.storageArchiveLoaded) {
    contentHtml = `<p class="empty">${wwText("Lendo pacotes do histórico frio (.jsonl.gz)...", "Reading cold history packs (.jsonl.gz)...")}</p>`;
  } else if (!runs.length) {
    contentHtml = `<p class="empty">${wwText("Nenhuma run arquivada em histórico frio até o momento. Runs excedentes à janela quente (<code>keep_runs</code>) serão compactadas automaticamente quando o arquivo frio estiver habilitado.", "No runs archived in cold history yet. Runs beyond the hot window (<code>keep_runs</code>) will be compacted automatically when cold archive is enabled.")}</p>`;
  } else {
    const rows = runs.map((item) => {
      const runId = item.run_id || item.id || "—";
      const pipeName = item.pipeline_name || pipelineNameOf(item.pipeline_id) || item.pipeline_id || "—";
      const branchText = item.branch || "—";
      const revShort = item.revision ? String(item.revision).slice(0, 12) : "";
      const refText = revShort && revShort !== branchText ? `${branchText} @ ${revShort}` : branchText;
      const durText = typeof item.duration_ms === "number" ? formatDuration(item.duration_ms) : "—";
      const jobsCount = item.jobs_count != null ? String(item.jobs_count) : "—";
      const archivedWhen = item.archived_at ? timeTag(item.archived_at, true) : "—";
      return `<tr>
        <td>
          <div class="name">${esc(pipeName)}</div>
          <div class="meta-inline"><code>${esc(runId)}</code></div>
        </td>
        <td>${pill(item.status || "succeeded")}</td>
        <td><code>${esc(refText)}</code></td>
        <td class="num">${esc(jobsCount)}</td>
        <td class="num">${esc(durText)}</td>
        <td class="when">${archivedWhen}</td>
      </tr>`;
    }).join("");

    contentHtml = `<div class="table-wrap">
      <table>
        <caption class="sr-only">${wwText("Últimas execuções arquivadas no histórico frio (.jsonl.gz)", "Latest runs archived in cold history (.jsonl.gz)")}</caption>
        <thead>
          <tr>
            <th scope="col">${wwText("Pipeline / Run", "Pipeline / run")}</th>
            <th scope="col">${wwText("Estado", "Status")}</th>
            <th scope="col">${wwText("Branch / Revisão", "Branch / revision")}</th>
            <th scope="col" class="num">Jobs</th>
            <th scope="col" class="num">${wwText("Duração", "Duration")}</th>
            <th scope="col" class="when">${wwText("Arquivada em", "Archived at")}</th>
          </tr>
        </thead>
        <tbody>${rows}</tbody>
      </table>
    </div>`;
  }

  return `<div id="cold-archive-drawer" class="cold-archive-drawer" role="region" aria-label="${wwText("Inspeção do Histórico Frio de", "Cold history inspection for")} ${wwText("Execuções", "Runs")}">
    <div class="cold-archive-head">
      <strong>${wwText("Últimas", "Latest")} ${wwText("Execuções", "Runs")} ${wwText("no Histórico Frio", "in cold history")} (<code>.jsonl.gz</code> · ${st.archived_runs_count} ${wwText("acumuladas", "total")})</strong>
      <button type="button" class="quiet" data-action="refresh-cold-archive" data-focus-id="refresh-cold-archive" ${loading ? "disabled" : ""}>${vaultUiIcon("refresh")}<span>${loading ? wwText("Lendo...", "Reading...") : wwText("Atualizar lista", "Refresh list")}</span></button>
    </div>
    ${contentHtml}
  </div>`;
}

function tieredStorageStripHtml() {
  const st = state.systemStorage && state.systemStorage.loaded
    ? state.systemStorage
    : normalizeSystemStorage(null);
  const draftCfg = state.storageDraft || {
    dirty: false,
    cold_archive_enabled: st.cold_archive_enabled,
    default_pipeline_keep_runs: st.default_pipeline_keep_runs
  };
  const busy = state.storageBusy || "";
  const isLocked = Boolean(st.locked || st.locked_by_env || st.source === "env_locked");
  const pctNum = Number.isFinite(st.dets_usage_pct) ? st.dets_usage_pct : 0;
  const pctFormatted = pctNum < 0.01 && st.dets_size_bytes > 0 ? "< 0.01" : pctNum.toFixed(2);
  const meterValue = Math.min(100, Math.max(pctNum > 0 ? 0.5 : 0, Number(pctNum.toFixed(2))));
  const meterToneCls = pctNum >= 75 ? " is-hot" : (pctNum >= 12.5 ? " is-warn" : "");
  const thr = (st.recommendation && st.recommendation.thresholds) || { recommend_runs: 500 };

  const statusPill = isLocked
    ? `<span class="pill pill-queued">${statusGlyph("queued")}<span class="pill-text">${wwText("Travado por ENV", "Locked by ENV")} (${st.tiered_enabled ? "Tiered" : "Inline"})</span></span>`
    : st.tiered_enabled
      ? `<span class="pill pill-succeeded">${statusGlyph("succeeded")}<span class="pill-text">${wwText("Tiered Ativo (.log.gz)", "Tiered active (.log.gz)")}</span></span>`
      : `<span class="pill pill-open">${statusGlyph("open")}<span class="pill-text">${wwText("Inline Padrão (DETS)", "Default inline (DETS)")}</span></span>`;

  const health = state.health && typeof state.health === "object" ? state.health : null;
  const detsOkKnown = Boolean(health && typeof health.dets_ok === "boolean");
  const detsOk = detsOkKnown ? health.dets_ok : true;
  const s3Enabled = (health && typeof health.s3_enabled === "boolean")
    ? health.s3_enabled
    : Boolean(st.s3_configured);
  const sreBusy = state.sreDay2Busy || "";

  const detsHealthBadge = detsOkKnown
    ? (detsOk
      ? `<span class="scope-badge is-ok" data-health-dets="true">DETS Health: ${wwText("Íntegro", "Healthy")} (dets_ok=true)</span>`
      : `<span class="scope-badge is-bad" data-health-dets="false">DETS Health: ${wwText("Degradado", "Degraded")} (dets_ok=false)</span>`)
    : `<span class="scope-badge" data-health-dets="pending">DETS Health: ${wwText("Sincronizando…", "Syncing…")}</span>`;
  const detsBadge = `<span class="scope-badge${st.tiered_enabled ? " is-pipe" : ""}">DETS: ${esc(formatBytesHuman(st.dets_size_bytes))} / ${esc(formatBytesHuman(st.dets_limit_bytes))} (${esc(pctFormatted)}%)</span>`;
  const runsBadge = `<span class="scope-badge">${wwText("Deploys acumulados:", "Cumulative deploys:")} ${st.total_runs_dispatched} (${wwText("limiar:", "threshold:")} ${thr.recommend_runs || 500})</span>`;
  const logsBadge = `<span class="scope-badge${st.offloaded_log_jobs_count > 0 ? " is-branch" : ""}">${wwText("Logs externalizados:", "Offloaded logs:")} ${st.offloaded_log_jobs_count} · Inline: ${st.inline_log_jobs_count}</span>`;
  const s3Badge = `<span class="scope-badge${s3Enabled ? " is-pipe" : ""}" data-health-s3="${s3Enabled ? "true" : "false"}">S3 (s3_enabled=${s3Enabled ? "true" : "false"}): ${s3Enabled ? wwText("Ativo", "Enabled") : wwText("Disco Local", "Local disk")}</span>`;
  const auditSegBadge = st.archived_audit_segments_count > 0
    ? `<span class="scope-badge">${wwText("Auditoria fria:", "Cold audit:")} ${st.archived_audit_segments_count} ${wwText("seg.", "seg.")}</span>`
    : "";

  const lockNoteHtml = isLocked
    ? `<p class="headless-lock-note">${wwText("Modo de armazenamento fixado por variável de ambiente no boot do nó.", "Storage mode is locked by an environment variable at node boot.")}</p>`
    : "";

  const actionButtons = [];
  if (!st.tiered_enabled) {
    actionButtons.push(`<button type="button" class="primary" data-action="enable-tiered-storage" data-focus-id="enable-tiered-storage" ${(isLocked || Boolean(busy)) ? "disabled" : ""}>${vaultUiIcon("save")}<span>${busy === "enable" ? wwText("Ativando & Compactando...", "Enabling & compacting...") : wwText("Ativar Armazenamento em Camadas", "Enable tiered storage")}</span></button>`);
    if (draftCfg.dirty && !isLocked) {
      actionButtons.push(`<button type="submit" class="secondary" data-focus-id="save-storage-retention" ${busy ? "disabled" : ""}>${busy === "save" ? wwText("Salvando...", "Saving...") : wwText("Salvar retenção", "Save retention")}</button>`);
    }
    if (st.archived_runs_count > 0 || state.storageArchiveOpen) {
      actionButtons.push(`<button type="button" class="secondary" data-action="toggle-cold-archive" data-focus-id="toggle-cold-archive" aria-expanded="${state.storageArchiveOpen ? "true" : "false"}" aria-controls="cold-archive-drawer">${state.storageArchiveOpen ? wwText("Ocultar Histórico Frio", "Hide cold history") : `${wwText("Inspecionar Histórico Frio", "Inspect cold history")} (${st.archived_runs_count})`}</button>`);
    }
  } else {
    actionButtons.push(`<button type="button" class="secondary" data-action="compact-tiered-storage" data-focus-id="compact-tiered-storage" ${busy ? "disabled" : ""}>${vaultUiIcon("refresh")}<span>${busy === "compact" ? wwText("Compactando...", "Compacting...") : `${wwText("Compactar Logs Inline", "Compact inline logs")} (${st.inline_log_jobs_count})`}</span></button>`);
    if (draftCfg.dirty && !isLocked) {
      actionButtons.push(`<button type="submit" class="primary" data-focus-id="save-storage-retention" ${busy ? "disabled" : ""}>${vaultUiIcon("save")}<span>${busy === "save" ? wwText("Salvando...", "Saving...") : wwText("Aplicar retenção", "Apply retention")}</span></button>`);
    }
    actionButtons.push(`<button type="button" class="secondary" data-action="toggle-cold-archive" data-focus-id="toggle-cold-archive" aria-expanded="${state.storageArchiveOpen ? "true" : "false"}" aria-controls="cold-archive-drawer">${state.storageArchiveOpen ? wwText("Ocultar Histórico Frio", "Hide cold history") : `${wwText("Inspecionar Histórico Frio", "Inspect cold history")} (${st.archived_runs_count})`}</button>`);
    actionButtons.push(`<button type="button" class="quiet" data-action="disable-tiered-storage" data-focus-id="disable-tiered-storage" ${(isLocked || Boolean(busy)) ? "disabled" : ""}>${busy === "disable" ? wwText("Revertendo...", "Reverting...") : wwText("Voltar para Inline", "Revert to inline")}</button>`);
  }

  return `<section id="tiered-storage-strip" class="tiered-storage-card" aria-labelledby="tiered-storage-title" tabindex="-1">
    <div class="tiered-storage-top">
      <div class="headless-api-copy">
        <div class="headless-api-title">
          <span class="storage-title-icon" aria-hidden="true">${vaultStorageIconSvg()}</span>
          <h2 id="tiered-storage-title">${wwText("Armazenamento em Camadas &amp; Histórico Frio (Zero-SQL)", "Tiered storage &amp; cold history (Zero-SQL)")}</h2>
          ${statusPill}
        </div>
        <div class="storage-badges-row">
          ${detsHealthBadge}
          ${detsBadge}
          ${runsBadge}
          ${logsBadge}
          ${s3Badge}
          ${auditSegBadge}
        </div>
        <p>${wwText("Mantém pipelines, runs quentes e metadados em ETS/DETS de baixa latência enquanto externaliza logs pesados em <code>.log.gz</code> e arquiva histórico frio em <code>.jsonl.gz</code> (disco local ou S3 opcional) para proteger o limite de 2 GiB do DETS.", "Keeps pipelines, hot runs and metadata in low-latency ETS/DETS while moving heavy logs to <code>.log.gz</code> and cold history to <code>.jsonl.gz</code> (local disk or optional S3) to protect the 2 GiB DETS limit.")}</p>
        ${lockNoteHtml}
      </div>
      <div class="storage-meter-box">
        <div class="storage-meter-head">
          <label for="dets-capacity-meter">${wwText("Envelope DETS", "DETS envelope")} (${esc( st.stored_pipelines_count )} pipelines · ${esc( st.stored_runs_count )} runs · ${esc( st.stored_jobs_count )} jobs)</label>
          <strong class="num">${esc(pctFormatted)}%</strong>
        </div>
        <progress id="dets-capacity-meter" class="storage-meter${meterToneCls}" value="${meterValue}" max="100">${esc(pctFormatted)}%</progress>
      </div>
    </div>
    ${tieredStorageAdvisorBannerHtml(st)}
    <form id="tiered-storage-form" class="storage-controls-bar" novalidate>
      <div class="storage-inputs-group">
        <label class="check-inline storage-archive-check" for="storage-cold-archive">
          <input id="storage-cold-archive" type="checkbox" ${draftCfg.cold_archive_enabled !== false ? "checked" : ""} ${(isLocked || Boolean(busy)) ? "disabled" : ""} />
          ${wwText("Arquivar runs podadas e rotações de auditoria em pacotes", "Archive pruned runs and audit rotations in packs")} <code>.jsonl.gz</code>
        </label>
        <label class="storage-keep-field" for="storage-keep-runs">
          <span>${wwText("Runs quentes garantidas por pipeline (1–200)", "Guaranteed hot runs per pipeline (1–200)")}</span>
          <input id="storage-keep-runs" class="num" type="number" min="1" max="200" step="1" inputmode="numeric" value="${esc(draftCfg.default_pipeline_keep_runs)}" ${(isLocked || Boolean(busy)) ? "disabled" : ""} />
        </label>
      </div>
      <div class="storage-actions-group">
        ${actionButtons.join("")}
      </div>
    </form>
    <div class="sre-day2-bar" role="region" aria-label="${wwText("Operações SRE Dia-2: Backup Quente e Rekey do Cofre", "SRE Day-2 Operations: Hot Backup and Vault Rekey")}">
      <div class="sre-day2-copy">
        <strong>${wwText("Operações SRE Dia-2 · Backup Quente &amp; Rekey do Cofre", "SRE Day-2 Operations · Hot Backup &amp; Vault Rekey")}</strong>
        <span>${wwText("Gere snapshot consistente das tabelas DETS (<code>.tgz</code>) sem parar jobs em execução ou recifre atomicamente os segredos sob a <code>WALLY_MASTER_KEY</code> ativa.", "Create a consistent hot snapshot of DETS tables (<code>.tgz</code>) without stopping active jobs, or atomically re-encrypt vault records under the active <code>WALLY_MASTER_KEY</code>.")}</span>
      </div>
      <div class="sre-day2-actions">
        <button type="button" id="sre-hot-backup-btn" class="secondary" data-action="sre-hot-backup" data-focus-id="sre-hot-backup-btn" ${(Boolean(busy) || Boolean(sreBusy)) ? "disabled" : ""}>${vaultUiIcon("download")}<span>${sreBusy === "backup" ? wwText("Gerando .tgz...", "Building .tgz...") : wwText("Hot Backup (.tgz)", "Hot Backup (.tgz)")}</span></button>
        <button type="button" id="sre-vault-rekey-btn" class="secondary" data-action="sre-vault-rekey" data-focus-id="sre-vault-rekey-btn" ${(Boolean(busy) || Boolean(sreBusy)) ? "disabled" : ""}>${vaultUiIcon("key")}<span>${sreBusy === "rekey" ? wwText("Recifrando cofre...", "Rekeying vault...") : wwText("Rekey Cofre (WALLY_MASTER_KEY)", "Rekey Vault (WALLY_MASTER_KEY)")}</span></button>
      </div>
    </div>
    ${coldArchiveDrawerHtml(st)}
  </section>`;
}

function syncStorageDraftFromDom() {
  if (!state.storageDraft) return;
  const coldEl = document.getElementById("storage-cold-archive");
  const keepEl = document.getElementById("storage-keep-runs");
  if (coldEl) state.storageDraft.cold_archive_enabled = Boolean(coldEl.checked);
  if (keepEl) {
    const parsed = Number(keepEl.value);
    if (Number.isFinite(parsed) && parsed >= 1) {
      state.storageDraft.default_pipeline_keep_runs = Math.min(200, Math.max(1, Math.round(parsed)));
    }
  }
}

async function loadArchivedRuns(shouldRender = true) {
  if (shouldRender) {
    state.storageBusy = "archive";
    render();
  }
  try {
    const res = await api("/api/v1/runs/archive?limit=15");
    state.storageArchiveRuns = Array.isArray(res && res.data) ? res.data : [];
    state.storageArchiveLoaded = true;
    state.storageArchiveError = "";
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    state.storageArchiveError = error.message || wwText("Falha ao consultar o histórico frio de execuções.", "Failed to load the cold run history.");
  } finally {
    if (state.storageBusy === "archive") state.storageBusy = "";
    if (shouldRender) render();
  }
}

async function toggleColdArchiveDrawer() {
  state.storageArchiveOpen = !state.storageArchiveOpen;
  state.focusId = "toggle-cold-archive";
  if (state.storageArchiveOpen) {
    await loadArchivedRuns(true);
    return;
  }
  render();
}

async function updateSystemStorageMode(nextTieredEnabled, compactExisting, busyKind) {
  if (state.storageBusy) return;
  syncStorageDraftFromDom();
  const keepVal = Math.min(200, Math.max(1, Math.round(Number(state.storageDraft.default_pipeline_keep_runs) || 20)));
  const coldVal = state.storageDraft.cold_archive_enabled !== false;

  state.storageBusy = busyKind;
  state.vaultError = "";
  state.vaultNotice = "";
  render();

  try {
    const updated = await api("/api/v1/system/storage", {
      method: "PUT",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        tiered_enabled: Boolean(nextTieredEnabled),
        cold_archive_enabled: coldVal,
        default_pipeline_keep_runs: keepVal,
        compact_existing: Boolean(compactExisting)
      })
    });
    state.systemStorage = normalizeSystemStorage(updated);
    state.storageDraft.dirty = false;
    syncStorageDraftFromSystem(true);
    try {
      state.health = await api("/health");
    } catch (_ignore) {
      // Non-fatal health sync
    }
    if (state.systemStorage.tiered_enabled || state.storageArchiveOpen) {
      await loadArchivedRuns(false);
    }
    if (busyKind === "enable") {
      state.vaultNotice = wwText("Armazenamento em Camadas (.log.gz) ativado e logs inline compactados com sucesso.", "Tiered storage (.log.gz) enabled and inline logs compacted successfully.");
    } else if (busyKind === "disable") {
      state.vaultNotice = wwText("Modo Inline Padrão (DETS) restaurado para novos jobs. Arquivos .log.gz existentes seguem legíveis.", "Default inline mode (DETS) restored for new jobs. Existing .log.gz files remain readable.");
    } else {
      state.vaultNotice = wwText("Política de retenção e histórico frio atualizada com sucesso.", "Retention policy and cold history updated successfully.");
    }
    announce(state.vaultNotice);
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    state.vaultError = error.message || wwText("Falha ao atualizar configuração de armazenamento.", "Failed to update storage settings.");
  } finally {
    state.storageBusy = "";
    state.focusId = state.systemStorage.tiered_enabled ? "compact-tiered-storage" : "enable-tiered-storage";
    render();
  }
}

async function enableTieredStorage() {
  await updateSystemStorageMode(true, true, "enable");
}

async function disableTieredStorage() {
  await updateSystemStorageMode(false, false, "disable");
}

async function saveTieredStorageConfig(event) {
  if (event && typeof event.preventDefault === "function") event.preventDefault();
  const st = state.systemStorage && state.systemStorage.loaded
    ? state.systemStorage
    : normalizeSystemStorage(null);
  await updateSystemStorageMode(Boolean(st.tiered_enabled), false, "save");
}

async function compactInlineLogsNow() {
  if (state.storageBusy) return;
  state.storageBusy = "compact";
  state.vaultError = "";
  state.vaultNotice = "";
  render();

  try {
    const res = await api("/api/v1/system/storage/compact", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: "{}"
    });
    const compacted = Number((res && res.compacted_jobs) || 0);
    const freed = Number((res && res.freed_bytes) || 0);
    if (res && res.storage) {
      state.systemStorage = normalizeSystemStorage(res.storage);
      syncStorageDraftFromSystem(false);
    } else {
      const refreshed = await api("/api/v1/system/storage").catch(() => null);
      if (refreshed) state.systemStorage = normalizeSystemStorage(refreshed);
    }
    state.vaultNotice = compacted > 0
      ? wwText(`Compactação concluída: ${compacted} ${compacted === 1 ? "job externalizado" : "jobs externalizados"} (${formatBytesHuman(freed)} liberados do DETS).`, `Compaction complete: ${compacted} ${compacted === 1 ? "job offloaded" : "jobs offloaded"} (${formatBytesHuman(freed)} freed from DETS).`)
      : wwText("Nenhum log inline elegível para compactação no momento.", "No inline logs are eligible for compaction right now.");
    announce(state.vaultNotice);
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    state.vaultError = error.message || wwText("Falha ao compactar logs inline.", "Failed to compact inline logs.");
  } finally {
    state.storageBusy = "";
    state.focusId = "compact-tiered-storage";
    render();
  }
}

async function downloadSystemHotBackup() {
  if (state.sreDay2Busy || state.storageBusy) return;
  state.sreDay2Busy = "backup";
  state.vaultError = "";
  state.vaultNotice = "";
  render();

  try {
    const response = await fetch("/api/v1/system/backup?download=true", {
      method: "POST",
      credentials: "same-origin",
      headers: authHeaders({ Accept: "application/gzip, application/octet-stream, application/json" })
    });
    if (!response.ok) {
      const errText = await response.text();
      let errBody = null;
      if (errText) {
        try {
          errBody = JSON.parse(errText);
        } catch (_parseErr) {
          errBody = { error: errText };
        }
      }
      if (response.status === 401) {
        const gated = await revalidateAuthGateOn401();
        if (gated) return;
        state.adminPanelOpen = true;
      }
      const formatted = typeof formatApiErrorMessage === "function"
        ? formatApiErrorMessage(response.status, errBody)
        : ((errBody && (errBody.detail || errBody.message || errBody.error)) || `http_${response.status}`);
      throw new Error(formatted);
    }

    const contentType = String(response.headers.get("content-type") || "").toLowerCase();
    if (contentType.includes("application/json")) {
      const payload = await response.json();
      const archiveName = (payload && (payload.filename || payload.archive || payload.path)) || "backup.tgz";
      state.vaultNotice = wwText(
        `Hot Backup registrado pelo nó: ${archiveName}.`,
        `Hot Backup created on the node: ${archiveName}.`
      );
      announce(state.vaultNotice);
      return;
    }

    const disposition = response.headers.get("content-disposition") || "";
    const fnMatch = disposition.match(/filename\*?=(?:UTF-8'')?"?([^";\r\n]+)"?/i);
    const stamp = new Date().toISOString().replace(/[:.]/g, "-");
    const fileName = (fnMatch && fnMatch[1] ? fnMatch[1].trim() : "") || `wally-west-backup-${stamp}.tgz`;
    const blob = await response.blob();
    const url = URL.createObjectURL(blob);
    const link = document.createElement("a");
    link.href = url;
    link.download = fileName;
    document.body.appendChild(link);
    link.click();
    link.remove();
    window.setTimeout(() => URL.revokeObjectURL(url), 2000);
    const sizeLabel = typeof formatBytesHuman === "function" ? formatBytesHuman(blob.size) : `${blob.size} B`;
    state.vaultNotice = wwText(
      `Hot Backup (.tgz) baixado com sucesso: ${fileName} (${sizeLabel}).`,
      `Hot Backup (.tgz) downloaded successfully: ${fileName} (${sizeLabel}).`
    );
    announce(state.vaultNotice);
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    state.vaultError = (error && error.message) || wwText("Falha ao gerar Hot Backup (.tgz).", "Failed to generate Hot Backup (.tgz).");
  } finally {
    state.sreDay2Busy = "";
    state.focusId = "sre-hot-backup-btn";
    render();
  }
}

async function rekeySystemVault() {
  if (state.sreDay2Busy || state.storageBusy) return;
  state.sreDay2Busy = "rekey";
  state.vaultError = "";
  state.vaultNotice = "";
  render();

  try {
    const res = await api("/api/v1/system/vault/rekey", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: "{}"
    });
    const payload = (res && res.data && typeof res.data === "object") ? res.data : (res || {});
    const countRaw = payload.rekeyed ?? payload.rekeyed_count ?? payload.rekeyed_records ?? payload.records ?? payload.updated;
    const countPart = typeof countRaw === "number"
      ? wwText(` (${countRaw} ${countRaw === 1 ? "registro recifrado" : "registros recifrados"})`, ` (${countRaw} ${countRaw === 1 ? "record re-encrypted" : "records re-encrypted"})`)
      : "";
    await loadVault(false);
    state.vaultNotice = wwText(
      `Rekey AES-256-GCM concluído com sucesso sob WALLY_MASTER_KEY${countPart}.`,
      `Vault AES-256-GCM rekey completed under WALLY_MASTER_KEY${countPart}.`
    );
    announce(state.vaultNotice);
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    state.vaultError = (error && error.message) || wwText("Falha ao recifrar o cofre sob WALLY_MASTER_KEY.", "Failed to rekey the vault under WALLY_MASTER_KEY.");
  } finally {
    state.sreDay2Busy = "";
    state.focusId = "sre-vault-rekey-btn";
    render();
  }
}

function integracoesView() {
  const list = state.vaultIntegrations.length
    ? state.vaultIntegrations
    : normalizeIntegrations([]);
  const hasToken = Boolean(getAdminToken());
  const authRequired = state.vaultAdminAuthMode && !["none", "open", "disabled", "off", "optional"].includes(String(state.vaultAdminAuthMode).toLowerCase());
  const dotCls = hasToken ? "token-dot is-active" : authRequired ? "token-dot is-required" : "token-dot";
  const encLabel = encryptionModeLabel(state.vaultEncryptionMode);

  const headerTools = `<div class="vault-header-tools">
    <a class="quiet doc-help-link" href="#/docs/visao-geral-cofre-aes-256-gcm" data-focus-id="vault-doc-guide">${docHelpIconSvg()}<span>${wwText("Guia do Cofre", "Vault guide")}</span></a>
    <span class="encryption-pill" title="${wwText("Modo de cifragem do cofre local", "Local vault encryption mode")}">${vaultUiIcon("lock")}<span>${esc(encLabel)}</span></span>
    <button type="button" class="admin-token-btn" data-action="toggle-admin-panel" data-focus-id="toggle-admin-panel" aria-expanded="${state.adminPanelOpen ? "true" : "false"}"><i class="${dotCls}" aria-hidden="true"></i><span>${wwText("Token Admin", "Admin token")}</span></button>
    <button type="button" class="secondary" data-action="refresh-vault" data-focus-id="refresh-vault" ${state.vaultLoading ? "disabled" : ""}>${vaultUiIcon("refresh")}<span>${state.vaultLoading ? wwText("Atualizando...", "Refreshing...") : wwText("Atualizar", "Refresh")}</span></button>
  </div>`;

  const target = state.activeVaultTarget;
  const selectedConnector = target && !["secrets", "notifications", "iam"].includes(target)
    ? list.find((item) => item.provider === target) || null
    : null;

  let detailHtml = `<p class="vault-idle-hint">${wwText("Clique em um ícone acima para configurar conectores SCM, segredos de step, alertas outbound ou identidade IAM plugável.", "Click an icon above to configure SCM connectors, step secrets, outbound alerts or pluggable IAM identity.")}</p>`;
  if (target === "secrets") {
    detailHtml = `<div id="vault-config-panel" class="vault-drawer" role="region" aria-label="${wwText("Configuração de Segredos de Step", "Step secret settings")}">${secretsCardHtml()}</div>`;
  } else if (target === "notifications") {
    detailHtml = `<div id="vault-config-panel" class="vault-drawer" role="region" aria-label="${wwText("Configuração de Alertas Outbound", "Outbound alert settings")}">${notificationsCardHtml()}</div>`;
  } else if (target === "iam" && typeof iamProviderCardHtml === "function") {
    detailHtml = `<div id="vault-config-panel" class="vault-drawer" role="region" aria-label="${wwText("Configuração de Identidade IAM", "IAM identity settings")}">${iamProviderCardHtml({ inVaultDrawer: true })}</div>`;
  } else if (selectedConnector) {
    detailHtml = `<div id="vault-config-panel" class="vault-drawer" role="region" aria-label="${wwText("Configuração de", "Settings for")} ${esc(selectedConnector.label)}">${connectorCardHtml(selectedConnector)}</div>`;
  }

  const body = `<div id="vault-station" class="vault-station">
    ${adminTokenPanelHtml()}
    ${state.vaultError ? `<p class="banner" role="alert">${esc(state.vaultError)}</p>` : ""}
    ${state.vaultNotice ? `<p class="banner ok" role="status">${esc(state.vaultNotice)}</p>` : ""}
    ${vaultIconDockHtml(list)}
    ${detailHtml}
    ${headlessOpenApiStripHtml()}
    ${tieredStorageStripHtml()}
  </div>`;

  return shell(
    wwText("Integrações & Cofre local", "Integrations & local vault"),
    wwText("Configure conectores SCM, segredos write-only, alertas outbound, identidade IAM plugável e modo Headless S2S sob envelope AES-256-GCM.", "Configure SCM connectors, write-only secrets, outbound alerts, pluggable IAM identity and Headless S2S mode under an AES-256-GCM envelope."),
    body,
    headerTools,
    {
      eyebrow: wwText("CONECTORES SCM, SEGREDOS, ALERTAS & IAM", "SCM CONNECTORS, SECRETS, ALERTS & IAM"),
      eyebrowTone: "elixir",
      emblemHtml: `<div class="vault-mark" aria-hidden="true">${brandEmblemSvg(38, "vault")}</div>`
    }
  );
}

async function saveConnector(provider) {
  const item = state.vaultIntegrations.find((entry) => entry.provider === provider);
  if (!item) return;
  const d = ensureConnectorDraft(item);
  const urlEl = document.getElementById(`conn-url-${provider}`);
  const tokEl = document.getElementById(`conn-token-${provider}`);
  const whEl = document.getElementById(`conn-wh-${provider}`);
  if (urlEl) d.base_url = urlEl.value;
  if (tokEl) d.token = tokEl.value;
  if (whEl) d.webhook_secret = whEl.value;

  const baseUrl = String(d.base_url || "").trim();
  const token = String(d.token || "").trim();
  const webhookSecret = String(d.webhook_secret || "").trim();
  const payload = { base_url: baseUrl };
  if (token !== "") payload.token = token;
  if (webhookSecret !== "") payload.webhook_secret = webhookSecret;

  state.vaultError = "";
  state.vaultNotice = "";

  state.connectorBusy[provider] = "save";
  render();
  try {
    await api(`/api/v1/integrations/${encodeURIComponent(provider)}`, {
      method: "PUT",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(payload)
    });
    d.token = "";
    d.webhook_secret = "";
    d.baseDirty = false;
    state.vaultNotice = wwText(`Conector ${item.label} salvo com sucesso no cofre local.`, `Connector ${item.label} saved successfully in the local vault.`);
    announce(wwText(`Conector ${item.label} salvo.`, `Connector ${item.label} saved.`));
    await loadVault(false);
  } catch (error) {
    state.vaultError = error.message || wwText(`Falha ao salvar ${item.label}.`, `Failed to save ${item.label}.`);
  } finally {
    delete state.connectorBusy[provider];
    state.focusId = `save-conn-${provider}`;
    render();
  }
}

async function revertConnector(provider) {
  const item = state.vaultIntegrations.find((entry) => entry.provider === provider);
  if (!item) return;
  const d = ensureConnectorDraft(item);
  state.vaultError = "";
  state.vaultNotice = "";

  state.connectorBusy[provider] = "revert";
  render();
  try {
    await api(`/api/v1/integrations/${encodeURIComponent(provider)}`, { method: "DELETE" });
    d.token = "";
    d.webhook_secret = "";
    d.baseDirty = false;
    state.vaultNotice = wwText(`Override local de ${item.label} removido (revertido para ENV).`, `Local override for ${item.label} removed (reverted to ENV).`);
    announce(wwText(`Conector ${item.label} revertido para variáveis ENV.`, `Connector ${item.label} reverted to ENV variables.`));
    await loadVault(false);
  } catch (error) {
    state.vaultError = error.message || wwText(`Falha ao reverter ${item.label}.`, `Failed to revert ${item.label}.`);
  } finally {
    delete state.connectorBusy[provider];
    render();
  }
}

async function testConnector(provider) {
  const item = state.vaultIntegrations.find((entry) => entry.provider === provider);
  if (!item) return;
  const d = ensureConnectorDraft(item);
  const repoEl = document.getElementById(`conn-repo-${provider}`);
  if (repoEl) d.repo = repoEl.value;
  const repo = String(d.repo || "").trim();
  if (!repo) {
    state.connectorProbes[provider] = { state: "bad", text: wwText("Informe owner/repo", "Enter owner/repo") };
    updateProbeDom(provider);
    repoEl?.focus();
    return;
  }

  state.connectorBusy[provider] = "test";
  state.connectorProbes[provider] = { state: "running", text: wwText("Testando...", "Testing...") };
  updateProbeDom(provider);
  const t0 = window.performance && performance.now ? performance.now() : Date.now();
  try {
    const body = await api(`/api/v1/integrations/${encodeURIComponent(provider)}/test`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ repo })
    });
    const elapsed = Math.max(1, Math.round((window.performance && performance.now ? performance.now() : Date.now()) - t0));
    const res = (body && body.data && typeof body.data === "object") ? body.data : (body || {});
    const isOk = res.ok === true || res.status === "ok" || (res.ok !== false && !res.error);
    const ms = res.latency_ms ?? res.duration_ms ?? res.elapsed_ms ?? elapsed;
    const refsCount = typeof res.refs_count === "number"
      ? res.refs_count
      : Array.isArray(res.refs)
        ? res.refs.length
        : typeof res.refs === "number"
          ? res.refs
          : null;
    if (isOk) {
      const refsPart = refsCount !== null ? ` · ${refsCount} refs` : "";
      state.connectorProbes[provider] = { state: "ok", text: `OK · ${ms}ms${refsPart}` };
    } else {
      const errText = res.message || res.detail || res.error || wwText("Falha no git ls-remote", "git ls-remote failed");
      state.connectorProbes[provider] = { state: "bad", text: `${errText} (${ms}ms)` };
    }
  } catch (error) {
    const elapsed = Math.max(1, Math.round((window.performance && performance.now ? performance.now() : Date.now()) - t0));
    const b = error && error.body;
    const ms = (b && (b.latency_ms ?? b.duration_ms)) || elapsed;
    const errText = error.message || wwText("Falha na sonda", "Probe failed");
    state.connectorProbes[provider] = { state: "bad", text: `${errText} (${ms}ms)` };
    if (error && error.status === 401) {
      state.vaultError = wwText("Autenticação exigida (401). Informe o Token Admin para executar a sonda.", "Authentication required (401). Enter the Admin token to run the probe.");
      delete state.connectorBusy[provider];
      render();
      return;
    }
  } finally {
    delete state.connectorBusy[provider];
    updateProbeDom(provider);
    if (state.connectorProbes[provider]) {
      announce(`${item.label}: ${state.connectorProbes[provider].text}`);
    }
  }
}

async function copyConnectorAutoWebhook(provider) {
  const fullUrl = connectorAutoWebhookFullUrl(provider);
  await copyTextToClipboard(fullUrl);
  state.copiedAutoWebhookFor = provider;
  const btnSpan = document.querySelector(`[data-action="copy-connector-auto-webhook"][data-provider="${provider}"] span`);
  if (btnSpan) btnSpan.textContent = wwText("Copiado", "Copied");
  announce(wwText(`URL de webhook auto-roteado ${providerNames[provider] || provider} copiada.`, `Auto-routed webhook URL for ${providerNames[provider] || provider} copied.`));
  window.setTimeout(() => {
    if (state.copiedAutoWebhookFor === provider) {
      state.copiedAutoWebhookFor = "";
      const activeBtnSpan = document.querySelector(`[data-action="copy-connector-auto-webhook"][data-provider="${provider}"] span`);
      if (activeBtnSpan) activeBtnSpan.textContent = wwText("Copiar URL auto", "Copy auto URL");
    }
  }, 1600);
}

async function copyConnectorWebhook(provider) {
  const item = state.vaultIntegrations.find((entry) => entry.provider === provider);
  const d = item ? ensureConnectorDraft(item) : { pipelineId: "<ID>" };
  const fullUrl = connectorWebhookFullUrl(provider, d.pipelineId);
  await copyTextToClipboard(fullUrl);
  state.copiedWebhookFor = provider;
  const btnSpan = document.querySelector(`[data-action="copy-connector-webhook"][data-provider="${provider}"] span`);
  if (btnSpan) btnSpan.textContent = wwText("Copiado", "Copied");
  announce(wwText(`URL de webhook ${providerNames[provider] || provider} copiada.`, `Webhook URL for ${providerNames[provider] || provider} copied.`));
  window.setTimeout(() => {
    if (state.copiedWebhookFor === provider) {
      state.copiedWebhookFor = "";
      const activeBtnSpan = document.querySelector(`[data-action="copy-connector-webhook"][data-provider="${provider}"] span`);
      if (activeBtnSpan) activeBtnSpan.textContent = wwText("Copiar URL", "Copy URL");
    }
  }, 1600);
}

async function saveSecret(event) {
  event.preventDefault();
  const nameEl = document.getElementById("secret-name");
  const valEl = document.getElementById("secret-value");
  const pipesEl = document.getElementById("secret-pipelines");
  const branchesEl = document.getElementById("secret-branches");
  const typeEl = document.getElementById("secret-type");
  const knownEl = document.getElementById("secret-known-hosts");
  if (nameEl) state.secretDraft.name = nameEl.value;
  if (valEl) state.secretDraft.value = valEl.value;
  if (pipesEl) state.secretDraft.pipelines = pipesEl.value;
  if (branchesEl) state.secretDraft.branches = branchesEl.value;
  if (typeEl) state.secretDraft.type = typeEl.value;
  if (knownEl) state.secretDraft.knownHosts = knownEl.value;

  const cleanName = String(state.secretDraft.name || "").trim().toUpperCase().replace(/[^A-Z0-9_]/g, "_");
  const secretValue = String(state.secretDraft.value || "");
  const pipelines = listField(state.secretDraft.pipelines);
  const branches = listField(state.secretDraft.branches);
  const secretType = ["file", "ssh_key"].includes(state.secretDraft.type) ? state.secretDraft.type : "env";
  const knownHosts = String(state.secretDraft.knownHosts || "");
  state.vaultError = "";
  state.vaultNotice = "";

  if (!cleanName || !/^[A-Z0-9_]{1,64}$/.test(cleanName)) {
    state.vaultError = wwText("Informe um nome de segredo válido em UPPERCASE (ex.: DEPLOY_TOKEN).", "Enter a valid secret name in UPPERCASE (e.g. DEPLOY_TOKEN).");
    state.focusId = "secret-name";
    render();
    return;
  }
  if (!secretValue.trim()) {
    state.vaultError = wwText(`Informe o valor secreto para ${cleanName}.`, `Enter the secret value for ${cleanName}.`);
    state.focusId = "secret-value";
    render();
    return;
  }

  state.secretBusy = true;
  render();
  try {
    await api("/api/v1/secrets", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        name: cleanName,
        value: secretValue,
        pipelines,
        branches,
        type: secretType,
        ...(secretType === "ssh_key" && knownHosts.trim() !== "" ? { known_hosts: knownHosts } : {})
      })
    });
    state.secretDraft = { name: "", value: "", pipelines: "", branches: "", type: "env", knownHosts: "", showValue: false };
    state.vaultNotice = wwText(`Segredo ${cleanName} gravado com cifragem AES-256-GCM.`, `Secret ${cleanName} saved with AES-256-GCM encryption.`);
    announce(wwText(`Segredo ${cleanName} gravado.`, `Secret ${cleanName} saved.`));
    await loadVault(false);
  } catch (error) {
    state.vaultError = error.message || wwText(`Falha ao gravar segredo ${cleanName}.`, `Failed to save secret ${cleanName}.`);
  } finally {
    state.secretBusy = false;
    state.focusId = "secret-name";
    render();
  }
}

async function deleteSecret(name) {
  const cleanName = String(name || "").trim();
  if (!cleanName) return;
  state.vaultError = "";
  state.vaultNotice = "";

  try {
    await api(`/api/v1/secrets/${encodeURIComponent(cleanName)}`, { method: "DELETE" });
    state.vaultNotice = wwText(`Segredo ${cleanName} removido do cofre local.`, `Secret ${cleanName} removed from the local vault.`);
    announce(wwText(`Segredo ${cleanName} removido.`, `Secret ${cleanName} removed.`));
    await loadVault(true);
  } catch (error) {
    state.vaultError = error.message || wwText(`Falha ao remover segredo ${cleanName}.`, `Failed to remove secret ${cleanName}.`);
    render();
  }
}

function syncNotificationDraftFromDom() {
  const nd = state.notificationDraft;
  const kindEl = document.getElementById("notif-kind");
  const enabledEl = document.getElementById("notif-enabled");
  const urlEl = document.getElementById("notif-url");
  const secEl = document.getElementById("notif-secret");
  if (kindEl && ["discord", "webhook", "slack"].includes(kindEl.value)) nd.kind = kindEl.value;
  if (enabledEl) nd.enabled = Boolean(enabledEl.checked);
  if (urlEl) nd.url = urlEl.value;
  if (secEl) nd.signing_secret = secEl.value;
  const evBoxes = document.querySelectorAll("[data-notif-event]");
  if (evBoxes && evBoxes.length) {
    nd.events = [...evBoxes].filter((box) => box.checked).map((box) => box.dataset.notifEvent).filter(Boolean);
  }
}

async function saveNotification(event) {
  if (event) event.preventDefault();
  syncNotificationDraftFromDom();
  const nd = state.notificationDraft;
  const notif = state.vaultNotification || normalizeVaultNotification(null);
  const cleanUrl = String(nd.url || "").trim();
  const cleanSecret = String(nd.signing_secret || "").trim();
  const events = Array.isArray(nd.events) ? nd.events.filter(Boolean) : [];

  state.vaultError = "";
  state.vaultNotice = "";

  if (!notif.configured && !cleanUrl) {
    state.vaultError = wwText("Informe a URL do Webhook (HTTP/HTTPS) para ativar o canal de alertas outbound.", "Enter the webhook URL (HTTP/HTTPS) to enable the outbound alert channel.");
    state.focusId = "notif-url";
    render();
    return;
  }
  if (cleanUrl && !/^https?:\/\/\S+$/i.test(cleanUrl)) {
    state.vaultError = wwText("A URL do Webhook deve iniciar com https:// ou http://.", "The webhook URL must start with https:// or http://.");
    state.focusId = "notif-url";
    render();
    return;
  }
  if (!events.length) {
    state.vaultError = wwText("Selecione ao menos um evento disparador para o canal de alertas.", "Select at least one trigger event for the alert channel.");
    render();
    return;
  }

  const payload = {
    kind: nd.kind || "discord",
    enabled: Boolean(nd.enabled),
    events
  };
  if (cleanUrl !== "") {
    payload.url = cleanUrl;
  }
  if (cleanSecret !== "") {
    payload.signing_secret = cleanSecret;
  } else if (nd.clear_signing_secret) {
    payload.clear_signing_secret = true;
    payload.signing_secret = "";
  }

  state.notificationBusy = "save";
  render();
  try {
    const saved = await api("/api/v1/notifications", {
      method: "PUT",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(payload)
    });
    state.vaultNotification = normalizeVaultNotification(saved);
    syncNotificationDraftFromVault(true);
    state.vaultNotice = wwText("Canal de alertas outbound gravado com cifragem AES-256-GCM.", "Outbound alert channel saved with AES-256-GCM encryption.");
    announce(wwText("Alerta outbound gravado.", "Outbound alert saved."));
    await loadVault(false);
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    state.vaultError = error.message || wwText("Falha ao gravar configuração de alertas.", "Failed to save alert settings.");
  } finally {
    state.notificationBusy = "";
    state.focusId = "save-notif-btn";
    render();
  }
}

async function clearNotificationSigningSecret() {
  const notif = state.vaultNotification || normalizeVaultNotification(null);
  const nd = state.notificationDraft;
  syncNotificationDraftFromDom();

  if (!notif.configured || !notif.signing_secret_configured) {
    nd.signing_secret = "";
    nd.clear_signing_secret = false;
    render();
    return;
  }

  state.vaultError = "";
  state.vaultNotice = "";
  state.notificationBusy = "clear-secret";
  render();
  try {
    const saved = await api("/api/v1/notifications", {
      method: "PUT",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        kind: nd.kind || notif.kind || "discord",
        enabled: Boolean(nd.enabled),
        events: Array.isArray(nd.events) && nd.events.length ? nd.events : notif.events,
        clear_signing_secret: true,
        signing_secret: ""
      })
    });
    state.vaultNotification = normalizeVaultNotification(saved);
    nd.signing_secret = "";
    nd.clear_signing_secret = false;
    state.vaultNotice = wwText("Segredo de assinatura HMAC removido do canal de alertas.", "HMAC signing secret removed from the alert channel.");
    announce(wwText("Segredo HMAC removido.", "HMAC secret removed."));
    await loadVault(false);
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    state.vaultError = error.message || wwText("Falha ao limpar segredo de assinatura HMAC.", "Failed to clear the HMAC signing secret.");
  } finally {
    state.notificationBusy = "";
    state.focusId = "notif-secret";
    render();
  }
}

async function testNotification() {
  syncNotificationDraftFromDom();
  const notif = state.vaultNotification || normalizeVaultNotification(null);
  const nd = state.notificationDraft;

  if (!notif.configured) {
    const hasPendingUrl = Boolean(String(nd.url || "").trim());
    state.notificationProbe = {
      state: "bad",
      text: hasPendingUrl ? wwText("Clique em Gravar alerta antes de testar", "Click Save alert before testing") : wwText("Grave uma URL de webhook primeiro", "Save a webhook URL first")
    };
    updateNotificationProbeDom();
    document.getElementById(hasPendingUrl ? "notif-url" : "notif-url")?.focus();
    announce(state.notificationProbe.text);
    return;
  }

  state.notificationBusy = "test";
  state.notificationProbe = { state: "running", text: wwText("Disparando...", "Sending...") };
  updateNotificationProbeDom();
  const t0 = window.performance && performance.now ? performance.now() : Date.now();

  try {
    const body = await api("/api/v1/notifications/test", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({})
    });
    const elapsed = Math.max(1, Math.round((window.performance && performance.now ? performance.now() : Date.now()) - t0));
    const res = (body && body.data && typeof body.data === "object") ? body.data : (body || {});
    const httpCode = res.http_status ?? res.status_code ?? (typeof res.status === "number" ? res.status : null) ?? res.code ?? 200;
    const ms = res.latency_ms ?? res.duration_ms ?? res.elapsed_ms ?? elapsed;
    const isOk = res.ok === true
      || res.delivered === true
      || res.status === "ok"
      || (res.ok !== false && !res.error && (typeof httpCode !== "number" || (httpCode >= 200 && httpCode < 300)));

    if (isOk) {
      const codeLabel = typeof httpCode === "number" ? `HTTP ${httpCode}` : "HTTP 200";
      state.notificationProbe = { state: "ok", text: `${codeLabel} · ${ms}ms` };
    } else {
      const codePrefix = typeof httpCode === "number" ? `HTTP ${httpCode} · ` : "";
      const errText = res.message || res.detail || res.error || wwText("Falha na entrega do webhook", "Webhook delivery failed");
      state.notificationProbe = { state: "bad", text: `${codePrefix}${errText} (${ms}ms)` };
    }
  } catch (error) {
    if (error && error.handledByAuthGate) {
      state.notificationBusy = "";
      return;
    }
    const elapsed = Math.max(1, Math.round((window.performance && performance.now ? performance.now() : Date.now()) - t0));
    const b = error && error.body;
    const httpCode = b && (b.http_status ?? b.status_code ?? (typeof b.status === "number" ? b.status : null));
    const ms = (b && (b.latency_ms ?? b.duration_ms)) || elapsed;
    const codePrefix = typeof httpCode === "number" ? `HTTP ${httpCode} · ` : "";
    const errText = error.message || wwText("Falha ao disparar teste", "Failed to send the test");
    state.notificationProbe = { state: "bad", text: `${codePrefix}${errText} (${ms}ms)` };
  } finally {
    state.notificationBusy = "";
    updateNotificationProbeDom();
    if (state.notificationProbe) {
      announce(wwText(`Teste de alerta: ${state.notificationProbe.text}`, `Alert test: ${state.notificationProbe.text}`));
    }
  }
}

async function deleteNotification() {
  state.vaultError = "";
  state.vaultNotice = "";
  state.notificationBusy = "delete";
  render();
  try {
    await api("/api/v1/notifications", { method: "DELETE" });
    state.vaultNotification = normalizeVaultNotification(null);
    state.notificationProbe = null;
    syncNotificationDraftFromVault(true);
    state.vaultNotice = wwText("Canal de alertas outbound removido do cofre local.", "Outbound alert channel removed from the local vault.");
    announce(wwText("Alerta outbound removido.", "Outbound alert removed."));
    await loadVault(false);
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    state.vaultError = error.message || wwText("Falha ao remover canal de alertas.", "Failed to remove the alert channel.");
  } finally {
    state.notificationBusy = "";
    state.focusId = "notif-url";
    render();
  }
}

async function copyOpenApiUrl() {
  const origin = window.location.origin && window.location.origin !== "null"
    ? window.location.origin
    : "http://localhost:4000";
  const fullUrl = `${origin}/api/v1/openapi.json`;
  await copyTextToClipboard(fullUrl);
  state.copiedOpenApi = true;
  const span = document.querySelector('[data-action="copy-openapi-url"] span');
  if (span) span.textContent = wwText("Copiado", "Copied");
  announce(wwText("URL do contrato OpenAPI 3.1 copiada.", "OpenAPI 3.1 contract URL copied."));
  window.setTimeout(() => {
    if (state.copiedOpenApi) {
      state.copiedOpenApi = false;
      const curSpan = document.querySelector('[data-action="copy-openapi-url"] span');
      if (curSpan) curSpan.textContent = wwText("Copiar URL", "Copy URL");
    }
  }, 1600);
}

function toggleVaultPasswordDom(button) {
  const target = button.dataset.target;
  const provider = button.dataset.provider || "";
  let nextShow = false;
  let inputEl = null;
  let labelPrefix = "";

  if (target === "token" && provider) {
    const item = state.vaultIntegrations.find((entry) => entry.provider === provider);
    if (!item) return;
    const d = ensureConnectorDraft(item);
    d.showToken = !d.showToken;
    nextShow = d.showToken;
    inputEl = document.getElementById(`conn-token-${provider}`);
    labelPrefix = wwText(`Personal Access Token de ${item.label}`, `${item.label} personal access token`);
  } else if (target === "webhook" && provider) {
    const item = state.vaultIntegrations.find((entry) => entry.provider === provider);
    if (!item) return;
    const d = ensureConnectorDraft(item);
    d.showWebhook = !d.showWebhook;
    nextShow = d.showWebhook;
    inputEl = document.getElementById(`conn-wh-${provider}`);
    labelPrefix = wwText(`Webhook Secret de ${item.label}`, `${item.label} webhook secret`);
  } else if (target === "secret-val") {
    state.secretDraft.showValue = !state.secretDraft.showValue;
    nextShow = state.secretDraft.showValue;
    inputEl = document.getElementById("secret-value");
    labelPrefix = wwText("valor do segredo", "secret value");
  } else if (target === "admin-token") {
    state.adminTokenShow = !state.adminTokenShow;
    nextShow = state.adminTokenShow;
    inputEl = document.getElementById("admin-token-input");
    labelPrefix = wwText("Token Admin", "Admin token");
  } else if (target === "salus-login-pwd") {
    state.loginDraft.showPassword = !state.loginDraft.showPassword;
    nextShow = state.loginDraft.showPassword;
    inputEl = document.getElementById("salus-login-password");
    labelPrefix = wwText("senha", "password");
  } else if (target === "user-modal-pwd") {
    state.userModal.showPassword = !state.userModal.showPassword;
    nextShow = state.userModal.showPassword;
    inputEl = document.getElementById("user-modal-password");
    labelPrefix = wwText("senha do usuário", "user password");
  } else if (target === "salus-client-secret") {
    state.mintDraft.showClientSecret = !state.mintDraft.showClientSecret;
    nextShow = state.mintDraft.showClientSecret;
    inputEl = document.getElementById("salus-mint-client-secret");
    labelPrefix = "Client Secret S2S";
  } else if (target === "salus-subject-token") {
    state.mintDraft.showSubjectToken = !state.mintDraft.showSubjectToken;
    nextShow = state.mintDraft.showSubjectToken;
    inputEl = document.getElementById("salus-mint-subject-token");
    labelPrefix = "Subject Token";
  } else if (target === "salus-inspect-token") {
    state.inspectDraft.showToken = !state.inspectDraft.showToken;
    nextShow = state.inspectDraft.showToken;
    inputEl = document.getElementById("salus-inspect-token");
    labelPrefix = wwText("token para introspecção ou revogação", "token for introspection or revocation");
  } else if (target === "notif-url") {
    state.notificationDraft.showUrl = !state.notificationDraft.showUrl;
    nextShow = state.notificationDraft.showUrl;
    inputEl = document.getElementById("notif-url");
    labelPrefix = wwText("URL do Webhook", "webhook URL");
  } else if (target === "notif-secret") {
    state.notificationDraft.showSecret = !state.notificationDraft.showSecret;
    nextShow = state.notificationDraft.showSecret;
    inputEl = document.getElementById("notif-secret");
    labelPrefix = wwText("segredo de assinatura HMAC", "HMAC signing secret");
  } else if (target === "gate-bearer") {
    state.loginDraft.showBearerToken = !state.loginDraft.showBearerToken;
    nextShow = state.loginDraft.showBearerToken;
    inputEl = document.getElementById("gate-bearer-input");
    labelPrefix = "Bearer Token";
  } else if (target === "iam-client-secret") {
    state.iamDraft.showClientSecret = !state.iamDraft.showClientSecret;
    nextShow = state.iamDraft.showClientSecret;
    inputEl = document.getElementById("iam-client-secret");
    labelPrefix = "Client Secret IAM";
  } else if (target === "runner-created-token") {
    state.runnerModal.showToken = !state.runnerModal.showToken;
    nextShow = state.runnerModal.showToken;
    labelPrefix = wwText("token do runner", "runner token");
    render();
    return;
  }

  if (inputEl) {
    if (inputEl.tagName === "TEXTAREA") {
      inputEl.classList.toggle("is-masked", !nextShow);
    } else {
      inputEl.type = nextShow ? "text" : "password";
    }
  }
  button.setAttribute("aria-pressed", nextShow ? "true" : "false");
  button.setAttribute("aria-label", `${nextShow ? wwText("Ocultar", "Hide") : wwText("Mostrar", "Show")} ${labelPrefix}`);
  button.innerHTML = vaultUiIcon(nextShow ? "eye-off" : "eye");
}

async function applyAdminTokenForm(event) {
  event.preventDefault();
  const input = document.getElementById("admin-token-input");
  const val = input ? input.value.trim() : state.adminTokenDraft.trim();
  if (!val) {
    const msg = wwText("Informe um Bearer Token válido ou clique em Limpar sessão.", "Enter a valid Bearer token or click Clear session.");
    if (route() === "docs") state.docsError = msg;
    else state.vaultError = msg;
    state.focusId = "admin-token-input";
    render();
    return;
  }
  setAdminToken(val, true);
  state.adminTokenDraft = "";
  state.adminPanelOpen = false;
  state.vaultAuthBlocked = false;
  state.docsAuthBlocked = false;
  state.vaultError = "";
  state.docsError = "";
  state.vaultNotice = wwText("Token Bearer aplicado na sessão atual.", "Bearer token applied to the current session.");
  announce(wwText("Token Bearer aplicado na sessão.", "Bearer token applied to the session."));
  fetchAuthSession().then(() => render()).catch(() => {});
  if (route() === "docs") {
    ensureDocsLoaded(true, true);
    return;
  }
  loadVault(true);
}
