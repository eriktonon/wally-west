/* ==========================================================================
   Minimalist Login Card (Dynamic OTP) & Manager Station (#/auth) (?v=craft20)
   ========================================================================== */

// Os catálogos são carregados antes de app.js; resolva o idioma na leitura.
const SALUS_PROBE_LABELS = {
  get liveness() { return wwText("Disponibilidade e testes PQC (/health)", "Liveness & PQC KATs (/health)"); },
  get readiness() { return wwText("Prontidão do PostgreSQL e do cofre (/ready)", "PostgreSQL & vault readiness (/ready)"); },
  get oidc_discovery() { return wwText("Descoberta OIDC (/.well-known/openid-configuration)", "OIDC discovery (/.well-known/openid-configuration)"); },
  get jwks() { return wwText("Chaves públicas JWKS (OIDC)", "JWKS public keys (OIDC)"); },
  get jwks_keys() { return wwText("Assinatura OIDC via JWKS (EdDSA / RS256)", "OIDC signing keys via JWKS (EdDSA / RS256)"); },
  jwks_eddsa: "JWKS EdDSA (/.well-known/jwks.json)",
  get jwks_pqc() { return wwText("JWKS PQC composto (/.well-known/pqc-jwks.json)", "Composite PQC JWKS (/.well-known/pqc-jwks.json)"); },
  get s2s_handshake() { return wwText("Handshake S2S PQC (client_credentials)", "S2S PQC handshake (client_credentials)"); },
  get local_token() { return wwText("Validador de token local / LAN", "Local token / LAN validator"); }
};

const IAM_ADAPTER_CATALOG = [
  {
    key: "none",
    get label() { return wwText("Token local / LAN", "Local token / LAN"); },
    get badge() { return wwText("Bearer local", "Local bearer"); },
    get desc() { return wwText("Autenticação estática via WALLY_ADMIN_TOKEN ou operação aberta em rede local confiável, sem dependência de IdP externo.", "Static authentication via WALLY_ADMIN_TOKEN or open access on a trusted LAN, without an external IdP."); }
  },
  {
    key: "salus",
    label: "Salus IAM (PQC)",
    badge: "OIDC + ML-DSA-65",
    get desc() { return wwText("Login com e-mail, senha e OTP, gestão de usuários RBAC, emissão e introspecção S2S e transporte híbrido pós-quântico.", "Email, password and OTP sign-in, RBAC user management, S2S token issuance and introspection, and hybrid post-quantum transport."); }
  },
  {
    key: "oidc",
    get label() { return wwText("OIDC / JWKS genérico", "Generic OIDC / JWKS"); },
    badge: "OIDC / JWT",
    get desc() { return wwText("Validação sem estado de tokens Bearer JWT via descoberta OIDC (.well-known) ou URL JWKS (Keycloak, Entra ID, Okta, Dex).", "Stateless JWT bearer token validation via OIDC discovery (.well-known) or a JWKS URL (Keycloak, Entra ID, Okta, Dex)."); }
  }
];

const MANAGER_ROLE_META = {
  admin: {
    get label() { return wwText("Administrador", "Administrator"); },
    pillCls: "is-role-admin",
    get desc() { return wwText("Acesso total ao console, cofre, gates e Manager", "Full access to the console, vault, gates and Manager"); },
    defaultPerms: [
      "wally:pipelines:read",
      "wally:runs:trigger",
      "wally:runs:approve",
      "wally:pipelines:write",
      "wally:vault:manage",
      "iam:admin"
    ]
  },
  operator: {
    get label() { return wwText("Operador", "Operator"); },
    pillCls: "is-role-operator",
    get desc() { return wwText("Opera pipelines, disparos, gates e Studio", "Manages pipelines, triggers, gates and Studio"); },
    defaultPerms: [
      "wally:pipelines:read",
      "wally:runs:trigger",
      "wally:runs:approve",
      "wally:pipelines:write"
    ]
  },
  viewer: {
    get label() { return wwText("Leitor", "Viewer"); },
    pillCls: "is-role-viewer",
    get desc() { return wwText("Leitura de pipelines, execuções, logs e fila", "Read-only access to pipelines, runs, logs and the queue"); },
    defaultPerms: [
      "wally:pipelines:read"
    ]
  }
};

const MANAGER_PERMISSIONS_CATALOG = [
  {
    key: "wally:pipelines:read",
    get shortLabel() { return wwText("Pipelines: Leitura", "Pipelines: Read"); },
    get desc() { return wwText("Visualizar pipelines, execuções, logs e fila", "View pipelines, runs, logs and the queue"); }
  },
  {
    key: "wally:runs:trigger",
    get shortLabel() { return wwText("Execuções: Disparo", "Runs: Trigger"); },
    get desc() { return wwText("Disparar, cancelar e reexecutar pipelines", "Trigger, cancel and rerun pipelines"); }
  },
  {
    key: "wally:runs:approve",
    get shortLabel() { return wwText("Execuções: Aprovação", "Runs: Approve"); },
    get desc() { return wwText("Aprovar ou rejeitar gates manuais", "Approve or reject manual gates"); }
  },
  {
    key: "wally:pipelines:write",
    get shortLabel() { return wwText("Pipelines: Escrita", "Pipelines: Write"); },
    get desc() { return wwText("Criar, editar e excluir pipelines no Studio", "Create, edit and delete pipelines in Studio"); }
  },
  {
    key: "wally:vault:manage",
    get shortLabel() { return wwText("Cofre e segredos", "Vault & secrets"); },
    get desc() { return wwText("Gerenciar conectores SCM e segredos do cofre", "Manage SCM connectors and vault secrets"); }
  },
  {
    key: "iam:admin",
    get shortLabel() { return wwText("Administração IAM", "IAM admin"); },
    get desc() { return wwText("Administrar usuários, permissões e tokens S2S no Manager", "Manage users, permissions and S2S tokens in Manager"); }
  }
];

const PERMISSION_BY_KEY = new Map([
  ...MANAGER_PERMISSIONS_CATALOG.map((p) => [p.key, p]),
  ["wally:api", { get shortLabel() { return wwText("API geral", "General API"); } }]
]);

function authMethodHumanLabel(method) {
  if (method === "salus_session") return wwText("Sessão Salus IAM (cookie HttpOnly)", "Salus IAM session (HttpOnly cookie)");
  if (method === "salus_bearer") return wwText("Token Bearer Salus PQC", "Salus PQC bearer token");
  if (method === "oidc_bearer" || method === "oidc_jwt" || method === "oidc") return wwText("Bearer JWT (OIDC / JWKS)", "JWT bearer token (OIDC / JWKS)");
  if (method === "admin_token" || method === "local_bearer") return wwText("Token de administrador estático", "Static admin token");
  if (method === "local_network") return wwText("Rede local confiável (LAN)", "Trusted local network (LAN)");
  return wwText("Não autenticado", "Not authenticated");
}

function connectivityStatusMeta(overallStatus) {
  const s = String(overallStatus || "").toLowerCase();
  if (s === "healthy") {
    return { label: wwText("CONECTADO · SAUDÁVEL", "CONNECTED · HEALTHY"), pillCls: "pill-succeeded", glyph: "succeeded" };
  }
  if (s === "degraded") {
    return { label: wwText("DEGRADADO", "DEGRADED"), pillCls: "pill-waiting_approval", glyph: "waiting_approval" };
  }
  if (s === "unreachable") {
    return { label: wwText("INDISPONÍVEL", "UNREACHABLE"), pillCls: "pill-failed", glyph: "failed" };
  }
  if (s === "unconfigured") {
    return { label: wwText("NÃO CONFIGURADO", "NOT CONFIGURED"), pillCls: "pill-open", glyph: "none" };
  }
  return { label: wwText("AGUARDANDO SONDA", "AWAITING PROBE"), pillCls: "pill-open", glyph: "pending" };
}

function connectivityStatusPillHtml(overallStatus) {
  const meta = connectivityStatusMeta(overallStatus);
  return `<span class="pill ${meta.pillCls}">${statusGlyph(meta.glyph)}<span class="pill-text">${esc(meta.label)}</span></span>`;
}

function maskTokenPreview(rawToken) {
  const clean = String(rawToken || "").trim();
  if (!clean) return "—";
  if (clean.length <= 28) {
    return `${clean.slice(0, 6)}••••••••••••${clean.slice(-4)}`;
  }
  return `${clean.slice(0, 18)}••••••••••••••••••••••••${clean.slice(-14)}`;
}

function formatIntrospectExp(expVal) {
  const num = Number(expVal);
  if (!Number.isFinite(num) || num <= 0) return expVal ? String(expVal) : "—";
  const ms = num > 1e12 ? num : num * 1000;
  const iso = new Date(ms).toISOString();
  const remSec = Math.round((ms - Date.now()) / 1000);
  const ttlPart = remSec > 0 ? ` (${wwText("expira em", "expires in")} ${formatDuration(remSec * 1000)})` : wwText(" (expirado)", " (expired)");
  return `${fullTime(iso)}${ttlPart}`;
}

function isMfaChallengeError(error) {
  if (!error) return false;
  if (error.body && error.body.mfa_required === true) return true;
  const upper = String((error.code || (error.body && error.body.error)) || "").trim().toUpperCase();
  const upperMsg = String(error.message || "").trim().toUpperCase();
  return upper === "MFA_TOTP_REQUIRED"
    || upper === "TOTP_REQUIRED"
    || upper === "MFA_REQUIRED"
    || upperMsg.includes("MFA_TOTP_REQUIRED");
}

function isInvalidTotpError(error) {
  if (!error) return false;
  const upper = String((error.code || (error.body && error.body.error)) || "").trim().toUpperCase();
  const upperMsg = String(error.message || "").trim().toUpperCase();
  return upper === "INVALID_TOTP_CODE"
    || upper === "INVALID_TOTP"
    || upperMsg.includes("INVALID_TOTP_CODE")
    || upperMsg.includes("INVALID_TOTP");
}

function translateSalusAuthError(error) {
  const rawCode = String((error && (error.code || (error.body && error.body.error))) || "").trim();
  const upper = rawCode.toUpperCase();
  const msg = String((error && error.message) || "").trim();
  const upperMsg = msg.toUpperCase();
  const status = error && error.status;

  if (isMfaChallengeError(error)) {
    return wwText("Código OTP de 6 dígitos exigido para esta conta.", "This account requires a 6-digit OTP.");
  }
  if (isInvalidTotpError(error)) {
    return wwText("Código OTP inválido ou expirado.", "Invalid or expired OTP.");
  }
  if (upper === "INVALID_CREDENTIALS" || upperMsg.includes("INVALID_CREDENTIALS") || upper === "INVALID_GRANT") {
    return wwText("E-mail ou senha inválidos.", "Invalid email or password.");
  }
  if (upper === "ACCOUNT_LOCKED" || upperMsg.includes("ACCOUNT_LOCKED") || status === 423) {
    return wwText("Conta bloqueada. Contate um administrador no Manager.", "Account locked. Contact an administrator in Manager.");
  }
  if (upper === "RATE_LIMITED" || upper === "TOO_MANY_REQUESTS" || status === 429) {
    return wwText("Limite de tentativas excedido (HTTP 429). Aguarde alguns segundos.", "Too many attempts (HTTP 429). Wait a few seconds.");
  }
  if (upper === "EMAIL_ALREADY_EXISTS" || upper === "USER_ALREADY_EXISTS" || upper === "CONFLICT" || status === 409) {
    return wwText("Já existe um usuário cadastrado com este e-mail.", "A user with this email already exists.");
  }
  if (upper === "WEAK_PASSWORD" || upper === "PASSWORD_TOO_SHORT") {
    return wwText("A senha deve possuir pelo menos 8 caracteres.", "The password must be at least 8 characters long.");
  }
  if (upper === "CANNOT_MODIFY_SELF" || upper === "SELF_LOCK_FORBIDDEN" || upper === "SELF_DELETE_FORBIDDEN") {
    return wwText("Não é permitido bloquear ou remover a própria conta em uso.", "You cannot lock or remove the account you are signed in with.");
  }
  if (upper === "TOKEN_REQUIRED_ON_URL_CHANGE" || upperMsg.includes("TOKEN_REQUIRED_ON_URL_CHANGE")) {
    return wwText("Por segurança (proteção contra SSRF), ao alterar a URL do emissor ou do JWKS, reenvie o segredo do cliente ou clique em Limpar segredo antes de salvar.", "For SSRF protection, when changing the issuer or JWKS URL, re-enter the client secret or click Clear secret before saving.");
  }
  if (upper === "IAM_PROBE_FAILED_BEFORE_ENFORCE" || upperMsg.includes("IAM_PROBE_FAILED_BEFORE_ENFORCE")) {
    return wwText("O handshake preliminar com o provedor IAM falhou. Valide o emissor e o JWKS com Testar handshake antes de exigir login.", "The IAM provider preflight handshake failed. Use Test handshake to verify the issuer and JWKS before requiring sign-in.");
  }
  if (upper === "BOT_ATTESTATION_REQUIRED" || upperMsg.includes("BOT_ATTESTATION_REQUIRED")) {
    return wwText(
      "O Salus IAM exigiu atestação anti-bot acima do Tier 0 (BOT_ATTESTATION_REQUIRED). Verifique a política de risco do tenant (require_pqc_tls_signal / TLS PQC) no Salus.",
      "Salus IAM required bot attestation above Tier 0 (BOT_ATTESTATION_REQUIRED). Check the tenant risk policy (require_pqc_tls_signal / PQC TLS) in Salus."
    );
  }
  if (upper === "FORBIDDEN_CROSS_SITE" || upperMsg.includes("FORBIDDEN_CROSS_SITE")) {
    return wwText(
      "Requisição bloqueada pela proteção contra CSRF (origem diferente da console). Recarregue a página e tente novamente.",
      "Request blocked by CSRF protection (cross-site origin). Reload the page and try again."
    );
  }
  if (upper === "HEADLESS_S2S_ONLY" || upperMsg.includes("HEADLESS_S2S_ONLY")) {
    return wwText(
      "Login por sessão/cookie está desabilitado nesta instância (WALLY_COOKIE_AUTH_ENABLED=false). Use um token Bearer.",
      "Cookie session sign-in is disabled on this instance (WALLY_COOKIE_AUTH_ENABLED=false). Use a Bearer token."
    );
  }
  if (upper === "FORBIDDEN" || upper === "INSUFFICIENT_SCOPE" || status === 403) {
    return wwText("Permissão insuficiente. Esta operação requer privilégio iam:admin.", "Insufficient permissions. This operation requires iam:admin.");
  }
  if (upper === "SALUS_NOT_CONFIGURED" || upperMsg.includes("SALUS_NOT_CONFIGURED") || upper === "IAM_LOGIN_NOT_SUPPORTED") {
    return wwText("Login por formulário não está habilitado neste adaptador IAM. Use um token Bearer.", "Form sign-in is not enabled for this IAM adapter. Use a bearer token.");
  }
  if (upper === "SALUS_UNREACHABLE" || upperMsg.includes("SALUS_UNREACHABLE") || upper === "OIDC_UNREACHABLE" || upper === "JWKS_UNREACHABLE" || upper === "UPSTREAM_UNREACHABLE" || status === 502 || status === 503 || status === 504) {
    return wwText("Provedor IAM indisponível ou inacessível no momento.", "The IAM provider is currently unavailable or unreachable.");
  }
  if (status === 422) {
    return (error && error.body && (error.body.message || error.body.detail)) || wwText("Dados informados inválidos ou incompletos.", "The information provided is invalid or incomplete.");
  }
  if (status === 401) {
    return wwText("Credenciais inválidas ou sessão não autorizada.", "Invalid credentials or unauthorized session.");
  }
  return msg || wwText("Não foi possível concluir a operação de identidade.", "Could not complete the identity operation.");
}

function normalizeIamConfig(raw) {
  const src = raw && typeof raw === "object"
    ? (raw.data && typeof raw.data === "object" && !Array.isArray(raw.data) ? raw.data : raw)
    : {};
  const provider = ["salus", "oidc", "none"].includes(src.provider) ? src.provider : "none";
  return {
    provider,
    enabled: provider === "none" ? Boolean(src.enabled ?? true) : (src.enabled !== false),
    source: ["ui", "env", "none"].includes(src.source) ? src.source : "none",
    configured: Boolean(src.configured || provider !== "none"),
    required: Boolean(src.required),
    display_name: src.display_name || "",
    issuer_url: src.issuer_url || "",
    audience: src.audience || "wally-west-api",
    tenant_slug: src.tenant_slug || "default",
    client_id: src.client_id || "",
    client_secret_configured: Boolean(src.client_secret_configured),
    client_secret_sha256_prefix: src.client_secret_sha256_prefix || null,
    jwks_url: src.jwks_url || "",
    roles_claim: src.roles_claim || "roles",
    capabilities: (src.capabilities && typeof src.capabilities === "object") ? src.capabilities : null,
    updated_at: src.updated_at || null
  };
}

function syncIamDraftFromConfig(force = false) {
  const cfg = state.iamConfig || normalizeIamConfig(null);
  const d = state.iamDraft;
  if (!d) return;
  if (!force && d.dirty) return;
  d.provider = cfg.provider || "none";
  d.enabled = cfg.provider === "none" ? true : (cfg.enabled !== false);
  d.required = Boolean(cfg.required);
  d.display_name = cfg.display_name || "";
  d.issuer_url = cfg.issuer_url || "";
  d.audience = cfg.audience || "wally-west-api";
  d.tenant_slug = cfg.tenant_slug || "default";
  d.client_id = cfg.client_id || "";
  d.client_secret = "";
  d.clear_client_secret = false;
  d.jwks_url = cfg.jwks_url || "";
  d.roles_claim = cfg.roles_claim || "roles";
  d.dirty = false;
}

function iamSourceBadgeHtml(cfg) {
  const source = (cfg && cfg.source) || "none";
  if (source === "ui") {
    return `<span class="pill pill-succeeded">${statusGlyph("configured")}<span class="pill-text">${wwText("Configuração do cofre via interface", "Vault UI override")}</span></span>`;
  }
  if (source === "env") {
    return `<span class="pill pill-queued">${statusGlyph("configured")}<span class="pill-text">${wwText("Configurado via ENV", "Configured via ENV")}</span></span>`;
  }
  return `<span class="pill pill-open">${statusGlyph("open")}<span class="pill-text">${wwText("Token local / Padrão", "Local token / Default")}</span></span>`;
}

function iamAdapterLabel(provider) {
  const entry = IAM_ADAPTER_CATALOG.find((item) => item.key === provider);
  return entry ? entry.label : IAM_ADAPTER_CATALOG[0].label;
}

function authBootView() {
  document.title = "Wally West";
  return `<main id="conteudo" class="login-gate-shell" tabindex="-1">
    <section class="login-boot-card" role="status" aria-live="polite">
      <header class="login-minimal-head">
        <div class="login-hero-mark" aria-hidden="true">${brandEmblemSvg(64, "boot")}</div>
        <div class="login-boot-copy">
          <strong>Wally West</strong>
          <span>${wwText("Verificando sessão...", "Checking session...")}</span>
        </div>
      </header>
    </section>
  </main>`;
}

function gateBearerFormHtml(isPrimary) {
  const ld = state.loginDraft;
  const busyBearer = state.authBusy === "gate-bearer";
  const sess = state.authSession || {};
  const prov = sess.iam_provider || "none";
  const displayName = sess.iam_display_name || sess.iam_issuer || wwText("seu provedor OIDC / JWKS", "your OIDC / JWKS provider");
  const helperCopy = prov === "oidc"
    ? `${wwText("Informe um JWT Bearer válido emitido por", "Enter a valid bearer JWT issued by")} ${displayName}${sess.iam_audience ? ` (aud: ${sess.iam_audience})` : ""}.`
    : wwText("Informe o token Bearer de operador (WALLY_ADMIN_TOKEN ou token S2S) para autenticar esta sessão.", "Enter the operator bearer token (WALLY_ADMIN_TOKEN or S2S token) to authenticate this session.");

  return `<form id="gate-bearer-form" class="gate-form" novalidate>
    ${isPrimary ? `<p class="gate-form-note">${esc(helperCopy)}</p>` : ""}
    <label for="gate-bearer-input">${wwText("Token Bearer", "Bearer token")}
      <span class="pwd-wrap">
        <input id="gate-bearer-input" type="${ld.showBearerToken ? "text" : "password"}" placeholder="${prov === "oidc" ? "eyJhbGciOi..." : wwText("Cole o token Bearer de acesso...", "Paste the bearer access token...")}" value="${esc(ld.bearerToken || "")}" autocomplete="off" spellcheck="false" required ${busyBearer ? "disabled" : ""} />
        <button type="button" class="pwd-toggle" data-action="toggle-vault-pwd" data-target="gate-bearer" aria-pressed="${ld.showBearerToken ? "true" : "false"}" aria-label="${ld.showBearerToken ? wwText("Ocultar token Bearer", "Hide bearer token") : wwText("Mostrar token Bearer", "Show bearer token")}">${vaultUiIcon(ld.showBearerToken ? "eye-off" : "eye")}</button>
      </span>
    </label>
    <button type="submit" class="${isPrimary ? "primary" : "secondary"} gate-submit" data-focus-id="submit-gate-bearer" ${busyBearer ? "disabled" : ""}>${busyBearer ? wwText("Validando token...", "Validating token...") : (isPrimary ? wwText("Entrar com token Bearer", "Sign in with bearer token") : wwText("Desbloquear com token Bearer", "Unlock with bearer token"))}</button>
  </form>`;
}

function loginGateView() {
  document.title = wwText("Entrar — Wally West", "Sign in — Wally West");
  const ld = state.loginDraft;
  const sess = state.authSession || {};
  const caps = effectiveAuthCapabilities(sess);
  const hasLoginForm = caps.login_form === true;
  const allowBearer = caps.bearer_input !== false;
  const busyLogin = state.authBusy === "gate-login";
  const rawDisp = sess.iam_display_name === "Token Local / LAN"
    ? wwText("Token Local / LAN", "Local token / LAN")
    : sess.iam_display_name;
  const providerTitle = rawDisp
    || (sess.iam_provider === "salus" ? "Salus IAM" : sess.iam_provider === "oidc" ? "OIDC / JWKS" : wwText("Token Bearer", "Bearer token"));

  const otpFieldHtml = state.loginMfaRequired
    ? `<label class="login-otp-field" for="salus-login-totp">${wwText("Código OTP (6 dígitos)", "OTP (6 digits)")}
        <input id="salus-login-totp" class="num" type="text" inputmode="numeric" pattern="[0-9]*" maxlength="10" placeholder="000000" value="${esc(ld.totp)}" autocomplete="one-time-code" spellcheck="false" required ${busyLogin ? "disabled" : ""} />
      </label>`
    : "";

  const formBodyHtml = hasLoginForm
    ? `<form id="salus-login-form" class="gate-form" novalidate>
        <label for="salus-login-email">${wwText("E-mail", "Email")}
          <input id="salus-login-email" type="email" placeholder="${wwText("operador@dominio.interno", "operator@domain.internal")}" value="${esc(ld.email)}" autocomplete="username" spellcheck="false" required ${busyLogin ? "disabled" : ""} />
        </label>
        <label for="salus-login-password">${wwText("Senha", "Password")}
          <span class="pwd-wrap">
            <input id="salus-login-password" type="${ld.showPassword ? "text" : "password"}" placeholder="••••••••" value="${esc(ld.password)}" autocomplete="current-password" spellcheck="false" required ${busyLogin ? "disabled" : ""} />
            <button type="button" class="pwd-toggle" data-action="toggle-vault-pwd" data-target="salus-login-pwd" aria-pressed="${ld.showPassword ? "true" : "false"}" aria-label="${ld.showPassword ? wwText("Ocultar senha", "Hide password") : wwText("Mostrar senha", "Show password")}">${vaultUiIcon(ld.showPassword ? "eye-off" : "eye")}</button>
          </span>
        </label>
        ${otpFieldHtml}
        <button type="submit" class="primary gate-submit" data-focus-id="submit-salus-login" ${busyLogin ? "disabled" : ""}>${busyLogin ? wwText("Entrando...", "Signing in...") : wwText("Entrar", "Sign in")}</button>
      </form>
      ${allowBearer ? `<details class="gate-bearer-details"${state.loginBearerOpen ? " open" : ""}>
        <summary>${wwText("Entrar com token Bearer", "Sign in with bearer token")}</summary>
        <div class="gate-bearer-body">${gateBearerFormHtml(false)}</div>
      </details>` : ""}`
    : gateBearerFormHtml(true);

  return `<main id="conteudo" class="login-gate-shell" tabindex="-1">
    <section id="login-gate" class="login-minimal-card" aria-labelledby="login-gate-title">
      <header class="login-minimal-head">
        <div class="login-hero-mark" aria-hidden="true">${brandEmblemSvg(64, "gate")}</div>
        <h1 id="login-gate-title">Wally West</h1>
        <span class="gate-provider-pill">${esc(providerTitle)}</span>
      </header>
      ${state.loginGateError ? `<p class="banner" role="alert">${esc(state.loginGateError)}</p>` : ""}
      ${state.loginGateNotice ? `<p class="banner ok" role="status">${esc(state.loginGateNotice)}</p>` : ""}
      ${formBodyHtml}
      ${wwLanguagePicker()}
    </section>
  </main>`;
}

function userInitialsOf(nameOrEmail) {
  const clean = String(nameOrEmail || "").trim();
  if (!clean) return "WW";
  const parts = clean.replace(/@.*$/, "").split(/[\s._-]+/).filter(Boolean);
  if (parts.length >= 2) {
    return `${parts[0][0] || ""}${parts[1][0] || ""}`.toUpperCase();
  }
  return clean.slice(0, 2).toUpperCase();
}

function isCurrentLoggedUser(user) {
  if (!user) return false;
  const principal = state.authSession && state.authSession.principal;
  if (!principal) return false;
  if (principal.principal_id && user.principal_id && principal.principal_id === user.principal_id) {
    return true;
  }
  if (principal.email && user.email && String(principal.email).toLowerCase() === String(user.email).toLowerCase()) {
    return true;
  }
  return false;
}

function roleBadgeHtml(roleKey) {
  const key = String(roleKey || "viewer").toLowerCase();
  const meta = MANAGER_ROLE_META[key] || { label: roleKey || MANAGER_ROLE_META.viewer.label, pillCls: "is-role-viewer" };
  return `<span class="role-badge ${meta.pillCls}">${esc(meta.label)}</span>`;
}

function permissionChipsHtml(perms) {
  const list = Array.isArray(perms) ? perms.filter(Boolean) : [];
  if (!list.length) {
    return `<span class="perm-chip">${wwText("Nenhuma permissão explícita", "No explicit permissions")}</span>`;
  }
  const chips = list.map((perm) => {
    const label = PERMISSION_BY_KEY.get(perm)?.shortLabel || perm;
    const isIamAdmin = perm === "iam:admin";
    return `<span class="perm-chip${isIamAdmin ? " is-iam-admin" : ""}" title="${esc(perm)}">${esc(label)}</span>`;
  });
  return `<div class="perm-chips">${chips.join("")}</div>`;
}

function userStatusPillHtml(statusVal) {
  const s = String(statusVal || "active").toLowerCase();
  if (s === "locked") {
    return `<span class="pill pill-failed">${statusGlyph("failed")}<span class="pill-text">${wwText("Bloqueado", "Locked")}</span></span>`;
  }
  if (s === "offboarded") {
    return `<span class="pill pill-cancelled">${statusGlyph("cancelled")}<span class="pill-text">${wwText("Removido", "Removed")}</span></span>`;
  }
  return `<span class="pill pill-succeeded">${statusGlyph("succeeded")}<span class="pill-text">${wwText("Ativo", "Active")}</span></span>`;
}

function filteredSalusUsers() {
  const list = Array.isArray(state.salusUsers) ? state.salusUsers : [];
  const rawQ = String(state.managerUserSearch || "").trim().toLowerCase();
  if (!rawQ) return list;
  const tokens = rawQ.split(/\s+/).filter(Boolean);
  return list.filter((u) => {
    const roleKey = String(u.role || "viewer").toLowerCase();
    const roleLabel = (MANAGER_ROLE_META[roleKey] && MANAGER_ROLE_META[roleKey].label) || roleKey;
    const permLabels = (Array.isArray(u.permissions) ? u.permissions : [])
      .map((p) => `${p} ${PERMISSION_BY_KEY.get(p)?.shortLabel || ""}`)
      .join(" ");
    const statusText = u.status === "locked" ? "bloqueado locked" : "ativo active";
    const hay = `${u.display_name || ""} ${u.email || ""} ${roleKey} ${roleLabel} ${permLabels} ${statusText}`.toLowerCase();
    return tokens.every((tok) => hay.includes(tok));
  });
}

function managerUsersTableResultsHtml() {
  if (state.salusUsersForbidden) {
    return `<p class="empty">${wwText("Sua conta precisa da permissão <code>iam:admin</code> para listar ou alterar usuários do tenant.", "Your account needs <code>iam:admin</code> permission to list or edit users in this tenant.")}</p>`;
  }
  if (state.salusUsersLoading && !state.salusUsersLoaded) {
    return `<p class="empty">${wwText("Carregando usuários e permissões do Salus IAM...", "Loading Salus IAM users and permissions...")}</p>`;
  }
  const allUsers = Array.isArray(state.salusUsers) ? state.salusUsers : [];
  const filtered = filteredSalusUsers();
  if (!allUsers.length) {
    return `<p class="empty">${wwText("A API Salus IAM não retornou usuários. Clique em <strong>+ Novo usuário</strong> para cadastrar a primeira conta.", "The Salus IAM API returned no users. Click <strong>+ New user</strong> to create the first account.")}</p>`;
  }
  if (!filtered.length) {
    return `<p class="empty">${wwText("Nenhum usuário corresponde a", "No users match")} "${esc(state.managerUserSearch)}". <button type="button" class="quiet" data-action="clear-manager-user-search">${wwText("Limpar busca", "Clear search")}</button></p>`;
  }

  const rows = filtered.map((u) => {
    const pid = u.principal_id || "";
    const name = u.display_name || u.email || pid || wwText("Usuário", "User");
    const email = u.email || "—";
    const isSelf = isCurrentLoggedUser(u);
    const isLocked = String(u.status || "").toLowerCase() === "locked";
    const busyRow = state.userActionBusyId === pid;
    const mfaOn = Boolean(u.mfa_totp_enabled);
    const toggleLabel = isLocked ? wwText("Ativar", "Activate") : wwText("Bloquear", "Lock");
    const selfTitle = isSelf ? ` title="${wwText("Não é permitido bloquear ou remover a própria conta logada", "You cannot lock or remove the account you are signed in with")}"` : "";

    return `<tr>
      <th scope="row">
        <div class="user-cell">
          <span class="user-avatar" aria-hidden="true">${esc(userInitialsOf(name))}</span>
          <div class="user-ident">
            <span class="user-name-line">
              <strong>${esc(name)}</strong>
              ${isSelf ? `<span class="you-pill">${wwText("Você", "You")}</span>` : ""}
            </span>
            <small>${esc(email)}</small>
          </div>
        </div>
      </th>
      <td>${roleBadgeHtml(u.role)}</td>
      <td>${permissionChipsHtml(u.permissions)}</td>
      <td><span class="mfa-pill${mfaOn ? " is-on" : ""}">${mfaOn ? wwText("Ativo", "Enabled") : wwText("Desativado", "Disabled")}</span></td>
      <td>${userStatusPillHtml(u.status)}</td>
      <td class="actions">
        <div class="row-actions">
          <button type="button" class="secondary" data-action="edit-salus-user" data-principal-id="${esc(pid)}" data-focus-id="edit-user-${esc(pid)}" ${busyRow ? "disabled" : ""}>${wwText("Editar / Permissões", "Edit / Permissions")}</button>
          <button type="button" class="quiet" data-action="toggle-salus-user-status" data-principal-id="${esc(pid)}" data-focus-id="toggle-user-${esc(pid)}" ${(isSelf || busyRow) ? "disabled" : ""}${selfTitle}>${toggleLabel}</button>
          <button type="button" class="quiet danger-quiet" data-action="delete-salus-user" data-principal-id="${esc(pid)}" data-focus-id="del-user-${esc(pid)}" ${(isSelf || busyRow) ? "disabled" : ""}${selfTitle}>${wwText("Remover", "Remove")}</button>
        </div>
      </td>
    </tr>`;
  }).join("");

  return `<div class="table-wrap">
    <table>
      <caption class="sr-only">${wwText("Usuários cadastrados, papéis RBAC e permissões ativas", "Registered users, RBAC roles and active permissions")}</caption>
      <thead>
        <tr>
          <th scope="col">${wwText("Usuário", "User")}</th>
          <th scope="col">${wwText("Papel", "Role")}</th>
          <th scope="col">${wwText("Permissões", "Permissions")}</th>
          <th scope="col">OTP / MFA</th>
          <th scope="col">Status</th>
          <th scope="col" class="actions">${wwText("Ações", "Actions")}</th>
        </tr>
      </thead>
      <tbody>${rows}</tbody>
    </table>
  </div>`;
}

function updateManagerUsersDom() {
  const slot = document.getElementById("manager-users-results");
  if (!slot) {
    render();
    return;
  }
  slot.innerHTML = managerUsersTableResultsHtml();
  lastHtml = authView();
}

function managerUsersTabHtml() {
  const users = Array.isArray(state.salusUsers) ? state.salusUsers : [];
  const totalCount = state.salusUsersTotal || users.length;
  const activeCount = users.filter((u) => String(u.status || "active").toLowerCase() === "active").length;
  const adminCount = users.filter((u) => String(u.role || "").toLowerCase() === "admin" || (Array.isArray(u.permissions) && u.permissions.includes("iam:admin"))).length;

  return `<section id="mgr-panel-users" class="card" role="tabpanel" aria-labelledby="mgr-tab-users">
    <div class="manager-toolbar">
      <div class="manager-toolbar-left">
        <div class="search-box">
          <label class="sr-only" for="manager-user-search">${wwText("Buscar usuário por nome, e-mail ou papel", "Find a user by name, email or role")}</label>
          <input id="manager-user-search" type="search" placeholder="${wwText("Buscar por nome, e-mail ou papel...", "Search by name, email or role...")}" value="${esc(state.managerUserSearch)}" autocomplete="off" spellcheck="false" />
          <kbd class="kbd-hint" aria-hidden="true">/</kbd>
        </div>
        <div class="manager-kpis" aria-label="${wwText("Resumo de contas", "Account summary")}">
          <span class="manager-kpi-pill">Total <strong>${totalCount}</strong></span>
          <span class="manager-kpi-pill">${wwText("Ativos", "Active")} <strong>${activeCount}</strong></span>
          <span class="manager-kpi-pill">Admins <strong>${adminCount}</strong></span>
        </div>
      </div>
      <div class="manager-toolbar-right">
        <button type="button" class="secondary" data-action="refresh-salus-users" data-focus-id="refresh-salus-users" ${state.salusUsersLoading ? "disabled" : ""}>${vaultUiIcon("refresh")}<span>${state.salusUsersLoading ? wwText("Atualizando...", "Refreshing...") : wwText("Atualizar", "Refresh")}</span></button>
        <button type="button" class="primary" data-action="open-user-modal" data-focus-id="open-user-modal" ${state.salusUsersForbidden ? "disabled" : ""}>${icon("add")}<span>${wwText("+ Novo usuário", "+ New user")}</span></button>
      </div>
    </div>
    <div id="manager-users-results">${managerUsersTableResultsHtml()}</div>
  </section>`;
}

function userModalHtml() {
  const um = state.userModal;
  if (!um || !um.open) return "";
  const isEdit = um.mode === "edit";
  const selectedPerms = new Set(Array.isArray(um.permissions) ? um.permissions : []);

  const roleButtonsHtml = ["admin", "operator", "viewer"].map((roleKey) => {
    const meta = MANAGER_ROLE_META[roleKey];
    const active = um.role === roleKey;
    return `<button type="button" class="role-pick-btn" data-action="select-user-role" data-role="${roleKey}" data-focus-id="user-role-${roleKey}" aria-pressed="${active ? "true" : "false"}" ${um.busy ? "disabled" : ""}>
      <strong>${esc(meta.label)}</strong>
      <span>${esc(meta.desc)}</span>
    </button>`;
  }).join("");

  const permCheckboxesHtml = MANAGER_PERMISSIONS_CATALOG.map((perm) => {
    const checked = selectedPerms.has(perm.key);
    const inputId = `user-perm-${perm.key.replace(/[^a-z0-9_-]/gi, "-")}`;
    return `<label class="perm-check-card${checked ? " is-checked" : ""}" for="${esc(inputId)}">
      <input id="${esc(inputId)}" type="checkbox" data-user-perm="${esc(perm.key)}" ${checked ? "checked" : ""} ${um.busy ? "disabled" : ""} />
      <span class="perm-check-copy">
        <strong>${esc(perm.shortLabel)}</strong>
        <code>${esc(perm.key)}</code>
        <span>${esc(perm.desc)}</span>
      </span>
    </label>`;
  }).join("");

  return `<div class="modal-backdrop" data-action="backdrop-close-user-modal">
    <div id="user-modal" class="modal-card user-modal-card" role="dialog" aria-modal="true" aria-labelledby="user-modal-title">
      <header class="modal-head">
        <h2 id="user-modal-title">${isEdit ? wwText("Editar usuário e permissões", "Edit user and permissions") : wwText("Novo usuário", "New user")}</h2>
        <button type="button" class="quiet" data-action="close-user-modal" data-focus-id="close-user-modal" ${um.busy ? "disabled" : ""}>${wwText("Fechar", "Close")}</button>
      </header>
      <form id="user-modal-form" novalidate>
        <div class="modal-body">
          ${um.error ? `<p class="banner" role="alert">${esc(um.error)}</p>` : ""}
          <div class="auth-form-grid-2">
            <label for="user-modal-name">${wwText("Nome completo", "Full name")}
              <input id="user-modal-name" type="text" maxlength="120" placeholder="${wwText("ex.: Marina Costa", "e.g., Marina Costa")}" value="${esc(um.displayName)}" autocomplete="off" required ${um.busy ? "disabled" : ""} />
            </label>
            <label for="user-modal-email">${wwText("E-mail", "Email")}${isEdit ? wwText(" (somente leitura)", " (read-only)") : ""}
              <input id="user-modal-email" type="email" maxlength="160" placeholder="marina@salus.local" value="${esc(um.email)}" autocomplete="off" spellcheck="false" ${isEdit ? "readonly disabled" : "required"} ${um.busy ? "disabled" : ""} />
            </label>
          </div>
          <label for="user-modal-password">${isEdit ? wwText("Nova senha (opcional — deixe vazio para manter)", "New password (optional — leave blank to keep current password)") : wwText("Senha inicial (mínimo 8 caracteres)", "Initial password (at least 8 characters)")}
            <span class="pwd-wrap">
              <input id="user-modal-password" type="${um.showPassword ? "text" : "password"}" placeholder="${isEdit ? wwText("Deixe em branco para manter a senha atual...", "Leave blank to keep the current password...") : wwText("Mínimo de 8 caracteres...", "At least 8 characters...")}" value="${esc(um.password)}" autocomplete="new-password" spellcheck="false" ${isEdit ? "" : "required"} ${um.busy ? "disabled" : ""} />
              <button type="button" class="pwd-toggle" data-action="toggle-vault-pwd" data-target="user-modal-pwd" aria-pressed="${um.showPassword ? "true" : "false"}" aria-label="${um.showPassword ? wwText("Ocultar senha do usuário", "Hide user password") : wwText("Mostrar senha do usuário", "Show user password")}">${vaultUiIcon(um.showPassword ? "eye-off" : "eye")}</button>
            </span>
          </label>
          <fieldset class="role-picker-fieldset">
            <legend>${wwText("Papel base (pré-seleciona permissões recomendadas)", "Base role (preselects recommended permissions)")}</legend>
            <div class="role-picker-grid">${roleButtonsHtml}</div>
          </fieldset>
          <fieldset class="perm-matrix-fieldset">
            <legend>${wwText("Permissões granulares", "Granular permissions")}</legend>
            <div class="perm-matrix-grid">${permCheckboxesHtml}</div>
          </fieldset>
        </div>
        <footer class="modal-foot">
          <button type="button" class="secondary" data-action="close-user-modal" ${um.busy ? "disabled" : ""}>${wwText("Cancelar", "Cancel")}</button>
          <button type="submit" class="primary" data-focus-id="submit-user-modal" ${um.busy ? "disabled" : ""}>${um.busy ? wwText("Salvando...", "Saving...") : (isEdit ? wwText("Salvar alterações", "Save changes") : wwText("Criar usuário", "Create user"))}</button>
        </footer>
      </form>
    </div>
  </div>`;
}

function buildMintedCurlCommand(tokenValue) {
  const origin = window.location.origin && window.location.origin !== "null"
    ? window.location.origin
    : "http://127.0.0.1:8390";
  return `curl -sS "${origin}/api/v1/pipelines" \\\n  -H "Accept: application/json" \\\n  -H "Authorization: Bearer ${tokenValue}"`;
}

function mintedTokenBoxHtml() {
  const res = state.mintedTokenResult;
  if (!res || !res.access_token) return "";
  const rawTok = String(res.access_token);
  const shownTok = state.mintedTokenReveal ? rawTok : maskTokenPreview(rawTok);
  const curlPreview = buildMintedCurlCommand(shownTok);
  const fmt = res.token_format || "Ed25519+ML-DSA-65";
  const expSec = res.expires_in != null ? `${res.expires_in}s` : "—";
  const scope = res.scope || "—";
  const aud = Array.isArray(res.audience) ? res.audience.join(", ") : (res.audience || "wally-west-api");
  const copiedTok = state.mintedCopiedKind === "token";
  const copiedCurl = state.mintedCopiedKind === "curl";

  return `<div class="minted-token-box" role="region" aria-label="${wwText("Token S2S PQC recém-emitido", "Newly issued S2S PQC token")}">
    <div class="minted-token-head">
      <strong>${wwText("Token S2S Emitido", "S2S token issued")} · ${esc(fmt)}</strong>
      <span class="sha-pill">TTL: ${esc(expSec)}</span>
    </div>
    <div class="minted-meta-chips">
      <span class="micro-tag micro-elixir">${wwText("formato", "format")}: ${esc(fmt)}</span>
      <span class="micro-tag micro-teal">${wwText("tipo", "type")}: ${esc(res.token_type || "Bearer")}</span>
      <span class="micro-tag">aud: ${esc(aud)}</span>
      <span class="micro-tag">${wwText("escopos", "scopes")}: ${esc(scope)}</span>
    </div>
    <div class="minted-preview-wrap">
      <code class="minted-token-code">${esc(shownTok)}</code>
      <div class="minted-actions-bar">
        <button type="button" class="secondary" data-action="toggle-minted-reveal" data-focus-id="toggle-minted-reveal">${vaultUiIcon(state.mintedTokenReveal ? "eye-off" : "eye")}<span>${state.mintedTokenReveal ? wwText("Mascarar Token", "Mask token") : wwText("Revelar Token", "Reveal token")}</span></button>
        <button type="button" class="primary" data-action="copy-minted-token" data-focus-id="copy-minted-token">${vaultUiIcon("copy")}<span>${copiedTok ? wwText("Token Copiado", "Token copied") : wwText("Copiar Token", "Copy token")}</span></button>
        <button type="button" class="secondary" data-action="inspect-minted-token" data-focus-id="inspect-minted-token">${vaultUiIcon("probe")}<span>${wwText("Inspecionar Token", "Inspect token")}</span></button>
      </div>
    </div>
    <div class="minted-curl-block">
      <div class="minted-curl-head">
        <span>${wwText("Chamada S2S pronta (cURL)", "Ready S2S call (cURL)")}</span>
        <button type="button" class="quiet" data-action="copy-minted-curl" data-focus-id="copy-minted-curl">${vaultUiIcon("copy")}<span>${copiedCurl ? wwText("cURL Copiado", "cURL copied") : wwText("Copiar cURL", "Copy cURL")}</span></button>
      </div>
      <pre class="minted-curl-pre"><code>${esc(curlPreview)}</code></pre>
    </div>
  </div>`;
}

function introspectResultBoxHtml() {
  const info = state.introspectResult;
  if (!info || typeof info !== "object") return "";
  const isActive = Boolean(info.active);
  const audText = Array.isArray(info.aud) ? info.aud.join(", ") : (info.aud || "—");
  const claims = [
    ["active", isActive ? wwText("true (Ativo)", "true (Active)") : wwText("false (Inativo / Revogado)", "false (Inactive / Revoked)")],
    ["token_format", info.token_format || "—"],
    ["sub", info.sub || "—"],
    ["aud", audText],
    ["scope", info.scope || "—"],
    ["exp", info.exp != null ? formatIntrospectExp(info.exp) : "—"]
  ];
  if (info.iss) claims.push(["iss", info.iss]);
  if (info.client_id) claims.push(["client_id", info.client_id]);
  if (info.tenant_id) claims.push(["tenant_id", info.tenant_id]);
  if (info.jti) claims.push(["jti", info.jti]);

  const itemsHtml = claims.map(([k, v]) => (
    `<div class="introspect-claim"><dt>${esc(k)}</dt><dd>${esc(String(v))}</dd></div>`
  )).join("");

  return `<div id="auth-introspect-result" class="introspect-result-box" role="region" aria-label="${wwText("Resultado da introspecção RFC 7662", "RFC 7662 introspection result")}" tabindex="-1">
    <div class="introspect-result-head ${isActive ? "is-active" : "is-inactive"}">
      <strong>RFC 7662 · ${isActive ? wwText("Token Ativo e Íntegro", "Token active and intact") : wwText("Token Inativo, Expirado ou Revogado", "Token inactive, expired or revoked")}</strong>
      <span class="pill ${isActive ? "pill-succeeded" : "pill-failed"}">${statusGlyph(isActive ? "succeeded" : "failed")}<span class="pill-text">${isActive ? "ACTIVE" : "INACTIVE"}</span></span>
    </div>
    <dl class="introspect-claims-grid">${itemsHtml}</dl>
  </div>`;
}

function managerTokensTabHtml() {
  const sess = state.authSession || {};
  const caps = effectiveAuthCapabilities(sess);
  const md = state.mintDraft;
  const idraft = state.inspectDraft;
  const isExchange = md.grantType === "urn:ietf:params:oauth:grant-type:token-exchange";
  const busyMint = state.authBusy === "mint";
  const busyInspect = state.authBusy === "introspect";
  const busyRevoke = state.authBusy === "revoke";
  const s2sHint = sess.s2s_client_configured
    ? wwText(`Cliente S2S padrão configurado no servidor (${sess.salus_client_id || "ativo"}). Deixe Client ID / Secret em branco para usá-lo.`, `Default S2S client configured on the server (${sess.salus_client_id || "active"}). Leave Client ID / Secret blank to use it.`)
    : wwText("Deixe Client ID / Secret em branco para usar a credencial S2S do servidor, ou informe um cliente consumidor explícito.", "Leave Client ID / Secret blank to use the server S2S credential, or enter an explicit consumer client.");

  const mintSectionHtml = caps.token_mint
    ? `<section class="card" aria-labelledby="auth-mint-title">
      <header class="auth-section-head">
        <div class="auth-section-title-group">
          <h2 id="auth-mint-title">${wwText("Emissor OAuth 2.1 / PQC para Serviços &amp; IdP", "OAuth 2.1 / PQC issuer for services &amp; IdP")}</h2>
          <p>${wwText("Emite tokens S2S híbridos (<code>Ed25519+ML-DSA-65</code>) via <code>POST /api/v1/auth/token</code> para runners CI/CD e integrações máquina-a-máquina.", "Issues hybrid S2S tokens (<code>Ed25519+ML-DSA-65</code>) via <code>POST /api/v1/auth/token</code> for CI/CD runners and machine-to-machine integrations.")}</p>
        </div>
      </header>
      <form id="salus-mint-form" novalidate>
        <div class="auth-form-body">
          <div class="auth-form-grid-2">
            <label for="salus-mint-grant-type">${wwText("Fluxo OAuth (grant_type)", "OAuth flow (grant_type)")}
              <select id="salus-mint-grant-type" ${busyMint ? "disabled" : ""}>
                <option value="client_credentials"${!isExchange ? " selected" : ""}>client_credentials (S2S M2M)</option>
                <option value="urn:ietf:params:oauth:grant-type:token-exchange"${isExchange ? " selected" : ""}>token-exchange (RFC 8693)</option>
              </select>
            </label>
            <label for="salus-mint-audience">Audience
              <input id="salus-mint-audience" type="text" placeholder="wally-west-api" value="${esc(md.audience)}" autocomplete="off" spellcheck="false" ${busyMint ? "disabled" : ""} />
            </label>
          </div>
          <label for="salus-mint-scope">${wwText("Escopos solicitados (separados por espaço)", "Requested scopes (space-separated)")}
            <input id="salus-mint-scope" type="text" placeholder="wally:api wally:pipelines:read wally:pipelines:write wally:runs:trigger" value="${esc(md.scope)}" autocomplete="off" spellcheck="false" ${busyMint ? "disabled" : ""} />
          </label>
          ${isExchange ? `<label for="salus-mint-subject-token">${wwText("Subject Token (obrigatório para RFC 8693 Token Exchange)", "Subject token (required for RFC 8693 Token Exchange)")}
            <span class="pwd-wrap">
              <input id="salus-mint-subject-token" type="${md.showSubjectToken ? "text" : "password"}" placeholder="${wwText("Cole o token de origem (subject_token) para delegação...", "Paste the source token (subject_token) for delegation...")}" value="${esc(md.subjectToken)}" autocomplete="off" spellcheck="false" required ${busyMint ? "disabled" : ""} />
              <button type="button" class="pwd-toggle" data-action="toggle-vault-pwd" data-target="salus-subject-token" aria-pressed="${md.showSubjectToken ? "true" : "false"}" aria-label="${md.showSubjectToken ? wwText("Ocultar", "Hide") : wwText("Mostrar", "Show")} Subject Token">${vaultUiIcon(md.showSubjectToken ? "eye-off" : "eye")}</button>
            </span>
          </label>` : ""}
          <div class="auth-form-grid-2">
            <label for="salus-mint-client-id">${wwText("Client ID S2S (opcional)", "S2S Client ID (optional)")}
              <input id="salus-mint-client-id" type="text" placeholder="${esc(sess.salus_client_id || wwText("Usar cliente S2S do servidor", "Use the server S2S client"))}" value="${esc(md.clientId)}" autocomplete="off" spellcheck="false" ${busyMint ? "disabled" : ""} />
            </label>
            <label for="salus-mint-client-secret">${wwText("Client Secret S2S (opcional)", "S2S Client Secret (optional)")}
              <span class="pwd-wrap">
                <input id="salus-mint-client-secret" type="${md.showClientSecret ? "text" : "password"}" placeholder="${wwText("Em branco = secret do servidor Wally West", "Blank = Wally West server secret")}" value="${esc(md.clientSecret)}" autocomplete="new-password" spellcheck="false" ${busyMint ? "disabled" : ""} />
                <button type="button" class="pwd-toggle" data-action="toggle-vault-pwd" data-target="salus-client-secret" aria-pressed="${md.showClientSecret ? "true" : "false"}" aria-label="${md.showClientSecret ? wwText("Ocultar", "Hide") : wwText("Mostrar", "Show")} Client Secret S2S">${vaultUiIcon(md.showClientSecret ? "eye-off" : "eye")}</button>
              </span>
            </label>
          </div>
          <p class="gate-form-note">${esc(s2sHint)}</p>
        </div>
        <footer class="auth-form-foot">
          <span class="sha-pill">${caps.pqc_transport ? "Ed25519 + ML-DSA-65" : "OAuth 2.1 S2S"}</span>
          <button type="submit" class="primary" data-focus-id="submit-salus-mint" ${busyMint ? "disabled" : ""}>${icon("key")}<span>${busyMint ? wwText("Emitindo Token...", "Issuing token...") : wwText("Emitir Token S2S", "Issue S2S token")}</span></button>
        </footer>
      </form>
      ${mintedTokenBoxHtml()}
    </section>`
    : "";

  const inspectSectionHtml = caps.token_introspect
    ? `<section class="card" aria-labelledby="auth-inspect-title">
      <header class="auth-section-head">
        <div class="auth-section-title-group">
          <h2 id="auth-inspect-title">${wwText("Introspecção &amp; Revogação (RFC 7662 / RFC 7009)", "Introspection &amp; revocation (RFC 7662 / RFC 7009)")}</h2>
          <p>${wwText("Audite claims criptográficas de um token S2S ou revogue sua validade imediatamente.", "Audit cryptographic claims of an S2S token or revoke it immediately.")}</p>
        </div>
      </header>
      <form id="salus-inspect-form" novalidate>
        <div class="auth-form-body">
          <label for="salus-inspect-token">${wwText("Token S2S para inspecionar ou revogar", "S2S token to inspect or revoke")}
            <span class="pwd-wrap">
              <input id="salus-inspect-token" type="${idraft.showToken ? "text" : "password"}" placeholder="${wwText("Cole qualquer token S2S ou JWT Bearer...", "Paste any S2S token or JWT bearer...")}" value="${esc(idraft.token)}" autocomplete="off" spellcheck="false" ${(busyInspect || busyRevoke) ? "disabled" : ""} />
              <button type="button" class="pwd-toggle" data-action="toggle-vault-pwd" data-target="salus-inspect-token" aria-pressed="${idraft.showToken ? "true" : "false"}" aria-label="${idraft.showToken ? wwText("Ocultar", "Hide") : wwText("Mostrar", "Show")} ${wwText("token para introspecção ou revogação", "token for introspection or revocation")}">${vaultUiIcon(idraft.showToken ? "eye-off" : "eye")}</button>
            </span>
          </label>
        </div>
        <footer class="auth-form-foot">
          <button type="button" class="secondary danger-btn" data-action="salus-revoke-token" data-focus-id="salus-revoke-token" ${(busyInspect || busyRevoke) ? "disabled" : ""}>${busyRevoke ? wwText("Revogando...", "Revoking...") : wwText("Revogar (RFC 7009)", "Revoke (RFC 7009)")}</button>
          <button type="submit" class="primary" data-action="salus-introspect-token" data-focus-id="salus-introspect-token" ${(busyInspect || busyRevoke) ? "disabled" : ""}>${vaultUiIcon("probe")}<span>${busyInspect ? wwText("Inspecionando...", "Inspecting...") : wwText("Inspecionar (RFC 7662)", "Inspect (RFC 7662)")}</span></button>
        </footer>
      </form>
      ${introspectResultBoxHtml()}
    </section>`
    : "";

  return `<div id="mgr-panel-tokens" class="auth-tokens-workbench" role="tabpanel" aria-labelledby="mgr-tab-tokens">
    ${mintSectionHtml}
    ${inspectSectionHtml}
  </div>`;
}

function iamProviderProbeBadgeHtml() {
  const probe = state.iamProbe;
  if (!probe) return `<span id="iam-probe-badge" class="probe-badge">${wwText("Pronto para handshake", "Ready for handshake")}</span>`;
  const cls = probe.state === "ok"
    ? "probe-badge is-ok"
    : probe.state === "bad"
      ? "probe-badge is-bad"
      : probe.state === "running"
        ? "probe-badge is-running"
        : "probe-badge";
  return `<span id="iam-probe-badge" class="${cls}" role="status">${esc(probe.text)}</span>`;
}

function iamProviderProbesTableHtml() {
  const probe = state.iamProbe;
  if (!probe || !Array.isArray(probe.probes) || !probe.probes.length) return "";
  const rows = probe.probes.map((p) => {
    const key = p.key || "probe";
    const label = p.label || SALUS_PROBE_LABELS[key] || key;
    const ok = Boolean(p.ok);
    const badge = ok
      ? `<span class="pill pill-succeeded">${statusGlyph("succeeded")}<span class="pill-text">OK</span></span>`
      : `<span class="pill pill-failed">${statusGlyph("failed")}<span class="pill-text">${wwText("FALHA", "FAIL")}</span></span>`;
    return `<tr>
      <th scope="row"><span>${esc(label)}</span> <code class="sha-pill">${esc(key)}</code></th>
      <td>${badge}</td>
      <td class="num">${esc(p.http_status != null ? String(p.http_status) : "—")}</td>
      <td class="num">${esc(p.latency_ms != null ? `${p.latency_ms} ms` : "—")}</td>
      <td>${esc(p.detail || "—")}</td>
    </tr>`;
  }).join("");
  return `<div class="table-wrap iam-probes-table">
    <table>
      <caption class="sr-only">${wwText("Resultado detalhado do handshake pré-flight IAM", "Detailed IAM preflight handshake result")}</caption>
      <thead><tr><th scope="col">${wwText("Sonda", "Probe")}</th><th scope="col">Status</th><th scope="col" class="num">HTTP</th><th scope="col" class="num">${wwText("Latência", "Latency")}</th><th scope="col">${wwText("Detalhe", "Detail")}</th></tr></thead>
      <tbody>${rows}</tbody>
    </table>
  </div>`;
}

function iamProviderCardHtml(opts = {}) {
  const inVault = Boolean(opts && opts.inVaultDrawer);
  const cfg = state.iamConfig || normalizeIamConfig(null);
  const d = state.iamDraft;
  const busy = state.iamBusy;
  const provider = d.provider || "none";
  const canRevert = cfg.source === "ui";
  const secSha = cfg.client_secret_sha256_prefix
    ? String(cfg.client_secret_sha256_prefix).replace(/^sha256:/i, "")
    : "";
  const secretPlaceholder = d.clear_client_secret
    ? wwText("(client_secret marcado para limpeza ao salvar)", "(client_secret marked for clearing on save)")
    : cfg.client_secret_configured
      ? `•••••••• (${secSha ? `sha256:${secSha} — ` : ""}${wwText("configurado — preencha apenas para rotacionar", "configured — enter a value only to rotate")})`
      : (provider === "oidc" ? wwText("Opcional para JWKS público...", "Optional for public JWKS...") : wwText("Client Secret S2S write-only...", "Write-only S2S client secret..."));

  const adapterCardsHtml = IAM_ADAPTER_CATALOG.map((item) => {
    const active = provider === item.key;
    return `<button type="button" class="role-pick-btn iam-adapter-btn" data-action="select-iam-adapter" data-iam-provider="${esc(item.key)}" data-focus-id="iam-adapter-${esc(item.key)}" aria-pressed="${active ? "true" : "false"}" ${busy ? "disabled" : ""}>
      <span class="iam-adapter-top"><strong>${esc(item.label)}</strong><code class="sha-pill">${esc(item.badge)}</code></span>
      <span>${esc(item.desc)}</span>
    </button>`;
  }).join("");

  let dynamicFieldsHtml = "";
  if (provider === "none") {
    dynamicFieldsHtml = `<p class="gate-form-note">${wwText("Modo <strong>Token Local / LAN</strong>: nenhuma chamada externa a IdP será feita. Quando <code>WALLY_ADMIN_TOKEN</code> estiver definido no ambiente (ou <em>Exigir autenticação</em> estiver marcado), a tela de entrada solicita apenas o <strong>Bearer Token</strong> sem risco de lockout 503.", "Mode <strong>Local token / LAN</strong>: no external IdP call is made. When <code>WALLY_ADMIN_TOKEN</code> is set in the environment (or <em>Require authentication</em> is checked), the sign-in screen asks only for the <strong>Bearer token</strong> with no 503 lockout risk.")}</p>`;
  } else if (provider === "salus") {
    dynamicFieldsHtml = `<div class="auth-form-grid-2">
      <label for="iam-display-name">${wwText("Nome de exibição", "Display name")}
        <input id="iam-display-name" type="text" data-iam-field="display_name" placeholder="${wwText("Salus IAM Corporativo", "Corporate Salus IAM")}" value="${esc(d.display_name)}" autocomplete="off" ${busy ? "disabled" : ""} />
      </label>
      <label for="iam-tenant-slug">Tenant Slug
        <input id="iam-tenant-slug" type="text" data-iam-field="tenant_slug" placeholder="default" value="${esc(d.tenant_slug)}" autocomplete="off" spellcheck="false" ${busy ? "disabled" : ""} />
      </label>
    </div>
    <div class="auth-form-grid-2">
      <label for="iam-issuer-url">${wwText("Issuer / Base URL do Salus IAM", "Salus IAM issuer / base URL")}
        <input id="iam-issuer-url" type="url" data-iam-field="issuer_url" placeholder="${wwText("https://iam.exemplo.interno/t/default", "https://iam.example.internal/t/default")}" value="${esc(d.issuer_url)}" autocomplete="off" spellcheck="false" ${busy ? "disabled" : ""} />
      </label>
      <label for="iam-audience">${wwText("Audience esperada", "Expected audience")} (<code>aud</code>)
        <input id="iam-audience" type="text" data-iam-field="audience" placeholder="wally-west-api" value="${esc(d.audience)}" autocomplete="off" spellcheck="false" ${busy ? "disabled" : ""} />
      </label>
    </div>
    <div class="secret-pair-grid">
      <label for="iam-client-id">${wwText("Client ID S2S", "S2S Client ID")}
        <input id="iam-client-id" type="text" data-iam-field="client_id" placeholder="siam_wally_west" value="${esc(d.client_id)}" autocomplete="off" spellcheck="false" ${busy ? "disabled" : ""} />
      </label>
      <div>
        <div class="notif-field-head">
          <label for="iam-client-secret">${wwText("Client Secret S2S (Write-Only · AES-256-GCM)", "S2S Client Secret (Write-Only · AES-256-GCM)")}</label>
          ${cfg.client_secret_configured ? `<button type="button" class="quiet danger-quiet notif-clear-secret-btn" data-action="clear-iam-secret" ${busy ? "disabled" : ""}>${wwText("Limpar secret", "Clear secret")}</button>` : ""}
        </div>
        <span class="pwd-wrap">
          <input id="iam-client-secret" type="${d.showClientSecret ? "text" : "password"}" data-iam-field="client_secret" placeholder="${esc(secretPlaceholder)}" value="${esc(d.client_secret)}" autocomplete="new-password" spellcheck="false" ${busy ? "disabled" : ""} />
          <button type="button" class="pwd-toggle" data-action="toggle-vault-pwd" data-target="iam-client-secret" aria-pressed="${d.showClientSecret ? "true" : "false"}" aria-label="${d.showClientSecret ? wwText("Ocultar", "Hide") : wwText("Mostrar", "Show")} Client Secret IAM">${vaultUiIcon(d.showClientSecret ? "eye-off" : "eye")}</button>
        </span>
      </div>
    </div>`;
  } else {
    dynamicFieldsHtml = `<div class="auth-form-grid-2">
      <label for="iam-display-name">${wwText("Nome de exibição do IdP", "IdP display name")}
        <input id="iam-display-name" type="text" data-iam-field="display_name" placeholder="${wwText("ex.: Keycloak Corporativo / Entra ID", "e.g. Corporate Keycloak / Entra ID")}" value="${esc(d.display_name)}" autocomplete="off" ${busy ? "disabled" : ""} />
      </label>
      <label for="iam-roles-claim">${wwText("Claim de papéis / escopos", "Roles / scopes claim")} (<code>roles_claim</code>)
        <input id="iam-roles-claim" type="text" data-iam-field="roles_claim" placeholder="${wwText("roles (ou groups, realm_access.roles)", "roles (or groups, realm_access.roles)")}" value="${esc(d.roles_claim)}" autocomplete="off" spellcheck="false" ${busy ? "disabled" : ""} />
      </label>
    </div>
    <div class="auth-form-grid-2">
      <label for="iam-issuer-url">${wwText("OIDC Issuer URL", "OIDC issuer URL")} (<code>iss</code>)
        <input id="iam-issuer-url" type="url" data-iam-field="issuer_url" placeholder="${wwText("https://idp.exemplo.interno/realms/platform", "https://idp.example.internal/realms/platform")}" value="${esc(d.issuer_url)}" autocomplete="off" spellcheck="false" ${busy ? "disabled" : ""} />
      </label>
      <label for="iam-audience">${wwText("Audience esperada", "Expected audience")} (<code>aud</code>)
        <input id="iam-audience" type="text" data-iam-field="audience" placeholder="wally-west-api" value="${esc(d.audience)}" autocomplete="off" spellcheck="false" ${busy ? "disabled" : ""} />
      </label>
    </div>
    <label for="iam-jwks-url">${wwText("JWKS URL explícita (opcional — em branco descobre via <code>/.well-known/openid-configuration</code>)", "Explicit JWKS URL (optional — blank discovers via <code>/.well-known/openid-configuration</code>)")}
      <input id="iam-jwks-url" type="url" data-iam-field="jwks_url" placeholder="${wwText("https://idp.exemplo.interno/realms/platform/protocol/openid-connect/certs", "https://idp.example.internal/realms/platform/protocol/openid-connect/certs")}" value="${esc(d.jwks_url)}" autocomplete="off" spellcheck="false" ${busy ? "disabled" : ""} />
    </label>
    <div class="secret-pair-grid">
      <label for="iam-client-id">${wwText("Client ID (opcional)", "Client ID (optional)")}
        <input id="iam-client-id" type="text" data-iam-field="client_id" placeholder="wally-west-cli" value="${esc(d.client_id)}" autocomplete="off" spellcheck="false" ${busy ? "disabled" : ""} />
      </label>
      <div>
        <div class="notif-field-head">
          <label for="iam-client-secret">${wwText("Client Secret (opcional · Write-Only)", "Client Secret (optional · Write-Only)")}</label>
          ${cfg.client_secret_configured ? `<button type="button" class="quiet danger-quiet notif-clear-secret-btn" data-action="clear-iam-secret" ${busy ? "disabled" : ""}>${wwText("Limpar secret", "Clear secret")}</button>` : ""}
        </div>
        <span class="pwd-wrap">
          <input id="iam-client-secret" type="${d.showClientSecret ? "text" : "password"}" data-iam-field="client_secret" placeholder="${esc(secretPlaceholder)}" value="${esc(d.client_secret)}" autocomplete="new-password" spellcheck="false" ${busy ? "disabled" : ""} />
          <button type="button" class="pwd-toggle" data-action="toggle-vault-pwd" data-target="iam-client-secret" aria-pressed="${d.showClientSecret ? "true" : "false"}" aria-label="${d.showClientSecret ? wwText("Ocultar", "Hide") : wwText("Mostrar", "Show")} Client Secret OIDC">${vaultUiIcon(d.showClientSecret ? "eye-off" : "eye")}</button>
        </span>
      </div>
    </div>`;
  }

  const closeBtnHtml = inVault
    ? `<button type="button" class="secondary vault-close-btn" data-action="close-vault-target" data-focus-id="close-vault-target" aria-label="${wwText("Fechar configuração de Identidade (IAM)", "Close identity (IAM) settings")}">${wwText("Fechar", "Close")}</button>`
    : "";

  return `<section id="iam-provider-card" class="connector-card iam-provider-card" aria-labelledby="iam-provider-title">
    <header class="connector-head">
      <div class="connector-id">
        <div class="forge-badge" aria-hidden="true">${icon("shield")}</div>
        <div class="connector-title-wrap">
          <h2 id="iam-provider-title">${wwText("Provedor de Identidade Plugável (IAM)", "Pluggable identity provider (IAM)")}</h2>
          <div class="cap-pills">
            <span class="cap-pill">${wwText("Cofre AES-256-GCM", "AES-256-GCM vault")}</span>
            <span class="cap-pill">${wwText("Rekey Guard Anti-SSRF", "Anti-SSRF rekey guard")}</span>
            <span class="cap-pill">${wwText("Pré-Flight Handshake", "Preflight handshake")}</span>
          </div>
        </div>
      </div>
      <div class="connector-head-right">
        <div class="connector-meta-right">
          ${iamSourceBadgeHtml(cfg)}
          <code class="sha-pill">${secSha ? `secret sha256:${esc(secSha)}` : `${wwText("adaptador", "adapter")}: ${esc(cfg.provider || "none")}`}</code>
        </div>
        ${closeBtnHtml}
      </div>
    </header>
    <form id="iam-provider-form" novalidate>
      <div class="connector-body">
        <fieldset class="role-picker-fieldset">
          <legend>${wwText("Adaptador de Autenticação", "Authentication adapter")}</legend>
          <div class="role-picker-grid">${adapterCardsHtml}</div>
        </fieldset>
        ${dynamicFieldsHtml}
        <div class="iam-flags-row">
          <label class="check-inline" for="iam-required-check">
            <input id="iam-required-check" type="checkbox" data-iam-field="required"${d.required ? " checked" : ""} ${busy ? "disabled" : ""} />
            ${wwText("Exigir autenticação obrigatória para operar este nó (pré-flight validado antes de aplicar)", "Require authentication to operate this node (preflight validated before apply)")}
          </label>
          ${provider !== "none" ? `<label class="check-inline" for="iam-enabled-check">
            <input id="iam-enabled-check" type="checkbox" data-iam-field="enabled"${d.enabled !== false ? " checked" : ""} ${busy ? "disabled" : ""} />
            ${wwText("Adaptador ativo", "Adapter enabled")}
          </label>` : ""}
        </div>
        <div class="notif-test-bar">
          <div class="notif-test-left">
            <button type="button" class="secondary" data-action="test-iam-handshake" data-focus-id="test-iam-btn" ${busy ? "disabled" : ""}>${vaultUiIcon("probe")}<span>${busy === "test" ? wwText("Testando...", "Testing...") : wwText("Testar Handshake", "Test handshake")}</span></button>
            ${iamProviderProbeBadgeHtml()}
          </div>
          <span class="hint">${wwText("Executa sondas reais de descoberta/JWKS sem alterar a sessão ativa.", "Runs live discovery/JWKS probes without changing the active session.")}</span>
        </div>
        ${iamProviderProbesTableHtml()}
      </div>
      <footer class="connector-foot">
        <button type="button" class="quiet danger-quiet" data-action="delete-iam-provider" data-focus-id="delete-iam-btn" ${(canRevert && !busy) ? "" : "disabled"} title="${canRevert ? wwText("Desplugar override da UI e reverter para variáveis ENV ou Token Local", "Unplug the UI override and revert to ENV variables or local token") : wwText("Disponível quando há override IAM gravado via UI", "Available when an IAM override has been saved via the UI")}">${busy === "delete" ? wwText("Desplugando...", "Unplugging...") : wwText("Desplugar / Reverter ENV", "Unplug / revert to ENV")}</button>
        <div class="connector-foot-right">
          ${cfg.updated_at ? `<span class="connector-updated" title="${esc(fullTime(cfg.updated_at))}">${wwText("Atualizado", "Updated")} ${timeTag(cfg.updated_at)}</span>` : ""}
          <button type="submit" class="primary" data-focus-id="save-iam-btn" ${busy ? "disabled" : ""}>${vaultUiIcon("save")}<span>${busy === "save" ? wwText("Salvando...", "Saving...") : wwText("Salvar Provedor", "Save provider")}</span></button>
        </div>
      </footer>
    </form>
  </section>`;
}

function managerProviderTabHtml() {
  return `<div id="mgr-panel-provider" class="stack" role="tabpanel" aria-labelledby="mgr-tab-provider">
    ${iamProviderCardHtml({ inVaultDrawer: false })}
  </div>`;
}

function managerConnectivityTabHtml() {
  const conn = state.authConnectivity;
  const sess = state.authSession || {};
  const caps = effectiveAuthCapabilities(sess);
  const prov = sess.iam_provider || (sess.salus_configured ? "salus" : "none");
  const principal = sess.principal || null;
  const busyConn = state.authConnectivityBusy;
  const busySync = state.authBusy === "sync-session";
  const busyLogout = state.authBusy === "logout";
  const overall = conn ? conn.overall_status : (prov === "none" ? "unconfigured" : "");
  const totalMs = conn && conn.total_latency_ms != null ? `${conn.total_latency_ms} ms` : "—";
  const checkedHtml = conn && conn.checked_at ? timeTag(conn.checked_at, true) : "—";
  const issuer = (conn && (conn.iam_issuer || conn.salus_issuer || conn.salus_base_url))
    || sess.iam_issuer
    || sess.salus_issuer
    || sess.salus_base_url
    || (prov === "none" ? wwText("Token Local / LAN", "Local token / LAN") : wwText("Não configurado", "Not configured"));
  const tenant = (conn && conn.salus_tenant_slug) || sess.salus_tenant_slug || (prov === "salus" ? "default" : "—");
  const audience = (conn && (conn.iam_audience || conn.salus_audience)) || sess.iam_audience || sess.salus_audience || "wally-west-api";
  const clientId = (conn && conn.s2s_client_id) || sess.salus_client_id || "—";
  const s2sConfigured = conn ? Boolean(conn.s2s_client_configured) : Boolean(sess.s2s_client_configured);
  const probeHeading = prov === "oidc"
    ? wwText("Sondas de Conectividade — OIDC / JWKS", "Connectivity probes — OIDC / JWKS")
    : prov === "salus"
      ? wwText("Matriz das 6 Sondas — API Salus IAM Auth", "Six-probe matrix — Salus IAM Auth API")
      : wwText("Diagnóstico do Adaptador — Token Local / LAN", "Adapter diagnosis — local token / LAN");

  let probesTableHtml = `<p class="empty">${!caps.probes ? wwText("Nenhum provedor OIDC/Salus externo acoplado no momento. Use a aba Provedor IAM para plugar um IdP.", "No external OIDC/Salus provider is attached right now. Use the IAM provider tab to plug in an IdP.") : (busyConn ? wwText("Executando sondas de conectividade contra o provedor IAM...", "Running connectivity probes against the IAM provider...") : wwText("Clique em Testar Conectividade para aferir as sondas HTTP/OIDC/JWKS.", "Click Test connectivity to run the HTTP/OIDC/JWKS probes."))}</p>`;
  if (conn && Array.isArray(conn.probes) && conn.probes.length) {
    const rows = conn.probes.map((probe) => {
      const key = probe.key || "probe";
      const label = probe.label || SALUS_PROBE_LABELS[key] || key;
      const ok = Boolean(probe.ok);
      const statusBadge = ok
        ? `<span class="pill pill-succeeded">${statusGlyph("succeeded")}<span class="pill-text">OK</span></span>`
        : `<span class="pill pill-failed">${statusGlyph("failed")}<span class="pill-text">${wwText("FALHA", "FAIL")}</span></span>`;
      const httpVal = probe.http_status != null ? String(probe.http_status) : "—";
      const latVal = probe.latency_ms != null ? `${probe.latency_ms} ms` : "—";
      return `<tr>
        <th scope="row">
          <div class="auth-probe-key">
            <span>${esc(label)}</span>
            <code class="sha-pill">${esc(key)}</code>
          </div>
        </th>
        <td>${statusBadge}</td>
        <td class="num">${esc(httpVal)}</td>
        <td class="num">${esc(latVal)}</td>
        <td><span class="auth-probe-detail">${esc(probe.detail || "—")}</span></td>
      </tr>`;
    }).join("");

    probesTableHtml = `<div class="table-wrap">
      <table>
        <caption class="sr-only">${wwText("Matriz de sondas de conectividade com o provedor IAM ativo", "Connectivity probe matrix for the active IAM provider")}</caption>
        <thead>
          <tr>
            <th scope="col">${wwText("Sonda", "Probe")}</th>
            <th scope="col">Status</th>
            <th scope="col" class="num">HTTP Status</th>
            <th scope="col" class="num">${wwText("Latência", "Latency")}</th>
            <th scope="col">${wwText("Detalhe Técnico", "Technical detail")}</th>
          </tr>
        </thead>
        <tbody>${rows}</tbody>
      </table>
    </div>`;
  } else if (conn && (!conn.probes || !conn.probes.length)) {
    probesTableHtml = `<p class="empty">${wwText("Nenhum IdP externo configurado neste servidor (modo Token Local / LAN).", "No external IdP is configured on this server (local token / LAN mode).")}</p>`;
  }

  const method = sess.auth_method || (getAdminToken() ? "admin_token" : "local_network");
  const displayName = (principal && (principal.display_name || principal.sub))
    || (method === "local_network" ? wwText("Operador Rede Local", "Local network operator") : method === "admin_token" ? wwText("Operador Token Admin", "Admin token operator") : "—");
  const email = (principal && principal.email) || "—";
  const transportLabel = caps.pqc_transport
    ? ((principal && principal.transport_pqc_suite)
        || (Array.isArray(sess.pqc_suites_supported) && sess.pqc_suites_supported.find((s) => /kem|x25519/i.test(s)))
        || "X25519MLKEM768")
    : "TLS / HTTP Same-Origin";

  return `<div id="mgr-panel-connectivity" class="stack" role="tabpanel" aria-labelledby="mgr-tab-connectivity">
    <section class="card" aria-labelledby="auth-conn-title">
      <header class="auth-section-head">
        <div class="auth-section-title-group">
          <h2 id="auth-conn-title">
            <span>${esc(probeHeading)}</span>
            ${connectivityStatusPillHtml(overall)}
          </h2>
          <p>${wwText("Diagnóstico via BFF (<code>GET /api/v1/auth/connectivity</code>): verifica disponibilidade do provedor IAM, metadados OIDC e chaves JWKS.", "BFF diagnosis (<code>GET /api/v1/auth/connectivity</code>): checks IAM provider availability, OIDC metadata and JWKS keys.")}</p>
        </div>
        <div class="auth-section-actions">
          <button type="button" class="primary" data-action="run-salus-connectivity" data-focus-id="run-salus-connectivity" ${(busyConn || !caps.probes) ? "disabled" : ""}>
            ${vaultUiIcon("probe")}
            <span>${busyConn ? wwText("Testando...", "Testing...") : wwText("Testar Conectividade", "Test connectivity")}</span>
          </button>
        </div>
      </header>
      <div class="auth-conn-meta-grid">
        <div class="auth-meta-tile">
          <span>${wwText("Latência Total", "Total latency")}</span>
          <strong>${esc(totalMs)}</strong>
          <small class="meta-inline">${wwText("Verificado:", "Checked:")} ${checkedHtml}</small>
        </div>
        <div class="auth-meta-tile">
          <span>${wwText("Issuer / Adaptador", "Issuer / adapter")}</span>
          <code title="${esc(issuer)}">${esc(issuer)}</code>
        </div>
        <div class="auth-meta-tile">
          <span>Tenant</span>
          <code>${esc(tenant)}</code>
        </div>
        <div class="auth-meta-tile">
          <span>Audience</span>
          <code>${esc(audience)}</code>
        </div>
        <div class="auth-meta-tile">
          <span>Client ID S2S</span>
          <code title="${esc(clientId)}">${esc(clientId)} · ${s2sConfigured ? wwText("Configurado", "Configured") : wwText("Opcional", "Optional")}</code>
        </div>
      </div>
      ${probesTableHtml}
    </section>

    <section class="card" aria-labelledby="auth-user-title">
      <header class="auth-section-head">
        <div class="auth-section-title-group">
          <h2 id="auth-user-title">
            <span>${wwText("Sessão Atual", "Current session")}</span>
            <span class="pill ${sess.authenticated ? "pill-succeeded" : "pill-open"}">${statusGlyph(sess.authenticated ? "succeeded" : "open")}<span class="pill-text">${sess.authenticated ? wwText("Autenticada", "Authenticated") : wwText("Aberta", "Open")}</span></span>
          </h2>
          <p>${wwText("Resumo da identidade ativa neste navegador e canal criptográfico de transporte.", "Summary of the identity active in this browser and the cryptographic transport channel.")}</p>
        </div>
        <div class="auth-section-actions">
          <button type="button" class="secondary" data-action="sync-salus-session" data-focus-id="sync-salus-session" ${busySync ? "disabled" : ""}>${vaultUiIcon("refresh")}<span>${busySync ? wwText("Sincronizando...", "Syncing...") : wwText("Sincronizar Sessão", "Sync session")}</span></button>
          <button type="button" class="secondary danger-btn" data-action="salus-logout" data-focus-id="auth-salus-logout" ${busyLogout ? "disabled" : ""}>${icon("logout")}<span>${busyLogout ? wwText("Encerrando...", "Signing out...") : wwText("Encerrar Sessão", "Sign out")}</span></button>
        </div>
      </header>
      <dl class="auth-kv-grid">
        <div class="auth-kv-item"><dt>${wwText("Usuário", "User")}</dt><dd>${esc(displayName)}</dd></div>
        <div class="auth-kv-item"><dt>${wwText("E-mail", "Email")}</dt><dd><code>${esc(email)}</code></dd></div>
        <div class="auth-kv-item"><dt>${wwText("Método", "Method")}</dt><dd>${esc(authMethodHumanLabel(method))}</dd></div>
        <div class="auth-kv-item"><dt>${caps.pqc_transport ? wwText("Transporte PQC", "PQC transport") : wwText("Transporte", "Transport")}</dt><dd><span class="pqc-suite-pill">${esc(transportLabel)}</span></dd></div>
      </dl>
    </section>
  </div>`;
}

function availableManagerTabs() {
  const caps = effectiveAuthCapabilities(state.authSession);
  const tabs = [];
  if (caps.users_crud) tabs.push("users");
  if (caps.token_mint || caps.token_introspect) tabs.push("tokens");
  tabs.push("provider");
  tabs.push("connectivity");
  return tabs;
}

function activeManagerTab() {
  const allowed = availableManagerTabs();
  if (allowed.includes(state.managerTab)) return state.managerTab;
  return allowed[0] || "provider";
}

function authView() {
  const caps = effectiveAuthCapabilities(state.authSession);
  const activeTab = activeManagerTab();
  const usersCount = (caps.users_crud && state.salusUsersLoaded)
    ? (state.salusUsersTotal || state.salusUsers.length)
    : null;

  const activePanelHtml = activeTab === "users"
    ? managerUsersTabHtml()
    : activeTab === "tokens"
      ? managerTokensTabHtml()
      : activeTab === "connectivity"
        ? managerConnectivityTabHtml()
        : managerProviderTabHtml();

  const tabButtons = [];
  if (caps.users_crud) {
    tabButtons.push(`<button type="button" id="mgr-tab-users" class="manager-tab" role="tab" data-action="switch-manager-tab" data-tab="users" data-focus-id="mgr-tab-users" aria-selected="${activeTab === "users" ? "true" : "false"}" aria-controls="mgr-panel-users" tabindex="${activeTab === "users" ? "0" : "-1"}">
      ${icon("users")}
      <span>${wwText("Usuários &amp; Permissões", "Users &amp; permissions")}</span>
      ${usersCount !== null ? `<span class="manager-tab-count">${usersCount}</span>` : ""}
    </button>`);
  }
  if (caps.token_mint || caps.token_introspect) {
    tabButtons.push(`<button type="button" id="mgr-tab-tokens" class="manager-tab" role="tab" data-action="switch-manager-tab" data-tab="tokens" data-focus-id="mgr-tab-tokens" aria-selected="${activeTab === "tokens" ? "true" : "false"}" aria-controls="mgr-panel-tokens" tabindex="${activeTab === "tokens" ? "0" : "-1"}">
      ${icon("key")}
      <span>${wwText("Tokens de Integração S2S", "S2S integration tokens")}</span>
    </button>`);
  }
  tabButtons.push(`<button type="button" id="mgr-tab-provider" class="manager-tab" role="tab" data-action="switch-manager-tab" data-tab="provider" data-focus-id="mgr-tab-provider" aria-selected="${activeTab === "provider" ? "true" : "false"}" aria-controls="mgr-panel-provider" tabindex="${activeTab === "provider" ? "0" : "-1"}">
    ${icon("hub")}
    <span>${wwText("Provedor IAM", "IAM provider")}</span>
  </button>`);
  tabButtons.push(`<button type="button" id="mgr-tab-connectivity" class="manager-tab" role="tab" data-action="switch-manager-tab" data-tab="connectivity" data-focus-id="mgr-tab-connectivity" aria-selected="${activeTab === "connectivity" ? "true" : "false"}" aria-controls="mgr-panel-connectivity" tabindex="${activeTab === "connectivity" ? "0" : "-1"}">
    ${icon("shield")}
    <span>${wwText("Conectividade &amp; Sessão", "Connectivity &amp; session")}</span>
  </button>`);

  const body = `<div id="auth-station" class="auth-station">
    ${state.authError ? `<p class="banner" role="alert">${esc(state.authError)}</p>` : ""}
    ${state.authNotice ? `<p class="banner ok" role="status">${esc(state.authNotice)}</p>` : ""}
    ${typeof managerPrefsHtml === "function" ? managerPrefsHtml() : ""}
    <div class="manager-tabs" role="tablist" aria-label="${wwText("Áreas do Manager", "Manager areas")}">
      ${tabButtons.join("")}
    </div>
    ${activePanelHtml}
  </div>`;

  return shell(
    wwText("Manager", "Manager"),
    wwText("Governança de identidade plugável (Token Local, Salus IAM PQC ou OIDC/JWKS), sessões e credenciais S2S.", "Pluggable identity governance (local token, Salus IAM PQC or OIDC/JWKS), sessions and S2S credentials."),
    body,
    "",
    {
      eyebrow: wwText("GOVERNANÇA & IDENTIDADE PLUGÁVEL", "GOVERNANCE & PLUGGABLE IDENTITY"),
      eyebrowTone: "elixir",
      emblemHtml: `<div class="vault-mark" aria-hidden="true">${brandEmblemSvg(38, "auth")}</div>`
    }
  );
}

async function loadSalusUsers(shouldRender = true) {
  const caps = effectiveAuthCapabilities(state.authSession);
  if (!caps.users_crud) {
    state.salusUsers = [];
    state.salusUsersTotal = 0;
    state.salusUsersLoaded = false;
    state.salusUsersLoading = false;
    if (shouldRender && !isAuthGateActive()) render();
    return;
  }
  if (state.salusUsersLoading) return;
  state.salusUsersLoading = true;
  if (shouldRender) render();
  try {
    const res = await api("/api/v1/auth/users");
    const list = Array.isArray(res && res.data) ? res.data : (Array.isArray(res) ? res : []);
    state.salusUsers = list;
    state.salusUsersTotal = typeof (res && res.total) === "number" ? res.total : list.length;
    state.salusUsersLoaded = true;
    state.salusUsersForbidden = false;
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    if (error && error.status === 403) {
      state.salusUsersForbidden = true;
      state.salusUsersLoaded = true;
    } else {
      state.authError = translateSalusAuthError(error);
    }
  } finally {
    state.salusUsersLoading = false;
    if (shouldRender && !isAuthGateActive()) render();
  }
}

function openCreateUserModal(returnFocusId = "open-user-modal") {
  state.cmdkOpen = false;
  state.triggerModal.open = false;
  state.userModal = {
    open: true,
    mode: "create",
    principalId: "",
    displayName: "",
    email: "",
    password: "",
    showPassword: false,
    role: "operator",
    permissions: [...MANAGER_ROLE_META.operator.defaultPerms],
    busy: false,
    error: "",
    returnFocusId
  };
  state.focusId = "user-modal-name";
  render();
}

function openEditUserModal(principalId, returnFocusId = "") {
  const cleanId = String(principalId || "").trim();
  const user = (state.salusUsers || []).find((u) => u.principal_id === cleanId);
  if (!user) return;
  const roleKey = MANAGER_ROLE_META[String(user.role || "").toLowerCase()]
    ? String(user.role).toLowerCase()
    : "viewer";
  const perms = Array.isArray(user.permissions)
    ? [...user.permissions]
    : [...MANAGER_ROLE_META[roleKey].defaultPerms];

  state.cmdkOpen = false;
  state.triggerModal.open = false;
  state.userModal = {
    open: true,
    mode: "edit",
    principalId: cleanId,
    displayName: user.display_name || "",
    email: user.email || "",
    password: "",
    showPassword: false,
    role: roleKey,
    permissions: perms,
    busy: false,
    error: "",
    returnFocusId: returnFocusId || `edit-user-${cleanId}`
  };
  state.focusId = "user-modal-name";
  render();
}

function closeUserModal() {
  if (!state.userModal.open) return;
  const back = state.userModal.returnFocusId || "open-user-modal";
  state.userModal = {
    ...state.userModal,
    open: false,
    password: "",
    busy: false,
    error: ""
  };
  state.focusId = back;
  render();
}

function selectUserModalRole(roleKey) {
  if (!state.userModal.open || !MANAGER_ROLE_META[roleKey]) return;
  const nameEl = document.getElementById("user-modal-name");
  const emailEl = document.getElementById("user-modal-email");
  const pwdEl = document.getElementById("user-modal-password");
  if (nameEl) state.userModal.displayName = nameEl.value;
  if (emailEl && state.userModal.mode === "create") state.userModal.email = emailEl.value;
  if (pwdEl) state.userModal.password = pwdEl.value;

  state.userModal.role = roleKey;
  state.userModal.permissions = [...MANAGER_ROLE_META[roleKey].defaultPerms];
  state.focusId = `user-role-${roleKey}`;
  render();
}

function toggleUserModalPerm(permKey, checked) {
  if (!state.userModal.open || !permKey) return;
  const set = new Set(Array.isArray(state.userModal.permissions) ? state.userModal.permissions : []);
  if (checked) set.add(permKey);
  else set.delete(permKey);
  state.userModal.permissions = [...set];
  const card = document.querySelector(`input[data-user-perm="${permKey}"]`)?.closest(".perm-check-card");
  if (card) card.classList.toggle("is-checked", Boolean(checked));
}

async function submitUserModal(event) {
  event.preventDefault();
  const um = state.userModal;
  if (!um || !um.open || um.busy) return;

  const nameEl = document.getElementById("user-modal-name");
  const emailEl = document.getElementById("user-modal-email");
  const pwdEl = document.getElementById("user-modal-password");
  if (nameEl) um.displayName = nameEl.value;
  if (emailEl && um.mode === "create") um.email = emailEl.value;
  if (pwdEl) um.password = pwdEl.value;

  const cleanName = String(um.displayName || "").trim();
  const cleanEmail = String(um.email || "").trim();
  const cleanPassword = String(um.password || "");
  const isEdit = um.mode === "edit";

  if (!cleanName) {
    um.error = wwText("Informe o nome completo do usuário.", "Enter the user's full name.");
    state.focusId = "user-modal-name";
    render();
    return;
  }
  if (!isEdit && (!cleanEmail || !cleanEmail.includes("@"))) {
    um.error = wwText("Informe um endereço de e-mail válido.", "Enter a valid email address.");
    state.focusId = "user-modal-email";
    render();
    return;
  }
  if (!isEdit && cleanPassword.length < 8) {
    um.error = wwText("A senha inicial deve ter pelo menos 8 caracteres.", "The initial password must be at least 8 characters.");
    state.focusId = "user-modal-password";
    render();
    return;
  }
  if (isEdit && cleanPassword && cleanPassword.length < 8) {
    um.error = wwText("A nova senha deve ter pelo menos 8 caracteres (ou deixe em branco para manter a atual).", "The new password must be at least 8 characters (or leave blank to keep the current one).");
    state.focusId = "user-modal-password";
    render();
    return;
  }

  um.busy = true;
  um.error = "";
  state.authError = "";
  state.authNotice = "";
  render();

  try {
    const perms = Array.isArray(um.permissions) ? um.permissions : [];
    if (isEdit) {
      const payload = {
        display_name: cleanName,
        role: um.role,
        permissions: perms
      };
      if (cleanPassword) payload.password = cleanPassword;
      await api(`/api/v1/auth/users/${encodeURIComponent(um.principalId)}`, {
        method: "PATCH",
        headers: { "content-type": "application/json" },
        body: JSON.stringify(payload)
      });
    } else {
      await api("/api/v1/auth/users", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({
          email: cleanEmail,
          display_name: cleanName,
          password: cleanPassword,
          role: um.role,
          permissions: perms
        })
      });
    }
    const returnFocus = um.returnFocusId || "open-user-modal";
    state.userModal = { ...um, open: false, password: "", busy: false, error: "" };
    await Promise.all([
      loadSalusUsers(false),
      fetchAuthSession().catch(() => null)
    ]);
    state.authNotice = isEdit
      ? wwText(`Usuário ${cleanName} e permissões atualizados com sucesso.`, `User ${cleanName} and permissions updated successfully.`)
      : wwText(`Usuário ${cleanName} (${cleanEmail}) criado com sucesso.`, `User ${cleanName} (${cleanEmail}) created successfully.`);
    announce(state.authNotice);
    state.focusId = returnFocus;
    render();
  } catch (error) {
    um.busy = false;
    if (error && error.handledByAuthGate) return;
    um.error = translateSalusAuthError(error);
    render();
  }
}

async function toggleSalusUserStatus(principalId) {
  const cleanId = String(principalId || "").trim();
  if (!cleanId || state.userActionBusyId) return;
  const user = (state.salusUsers || []).find((u) => u.principal_id === cleanId);
  if (!user || isCurrentLoggedUser(user)) return;

  const isLocked = String(user.status || "").toLowerCase() === "locked";
  const nextStatus = isLocked ? "active" : "locked";
  state.userActionBusyId = cleanId;
  state.authError = "";
  state.authNotice = "";
  render();

  try {
    await api(`/api/v1/auth/users/${encodeURIComponent(cleanId)}`, {
      method: "PATCH",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ status: nextStatus })
    });
    await loadSalusUsers(false);
    const label = user.display_name || user.email || cleanId;
    state.authNotice = nextStatus === "locked"
      ? wwText(`Conta de ${label} bloqueada.`, `Account for ${label} locked.`)
      : wwText(`Conta de ${label} reativada.`, `Account for ${label} reactivated.`);
    announce(state.authNotice);
  } catch (error) {
    if (error && error.handledByAuthGate) {
      state.userActionBusyId = "";
      return;
    }
    state.authError = translateSalusAuthError(error);
  } finally {
    state.userActionBusyId = "";
    state.focusId = `toggle-user-${cleanId}`;
    if (!isAuthGateActive()) render();
  }
}

async function deleteSalusUser(principalId) {
  const cleanId = String(principalId || "").trim();
  if (!cleanId || state.userActionBusyId) return;
  const user = (state.salusUsers || []).find((u) => u.principal_id === cleanId);
  if (!user || isCurrentLoggedUser(user)) return;

  const label = user.display_name || user.email || cleanId;
  if (!window.confirm(wwText(`Remover permanentemente o usuário "${label}"?`, `Permanently remove user "${label}"?`))) return;

  state.userActionBusyId = cleanId;
  state.authError = "";
  state.authNotice = "";
  render();

  try {
    await api(`/api/v1/auth/users/${encodeURIComponent(cleanId)}`, {
      method: "DELETE"
    });
    await loadSalusUsers(false);
    state.authNotice = wwText(`Usuário ${label} removido.`, `User ${label} removed.`);
    announce(state.authNotice);
  } catch (error) {
    if (error && error.handledByAuthGate) {
      state.userActionBusyId = "";
      return;
    }
    state.authError = translateSalusAuthError(error);
  } finally {
    state.userActionBusyId = "";
    state.focusId = "open-user-modal";
    if (!isAuthGateActive()) render();
  }
}

async function runSalusConnectivity(silent = false) {
  if (state.authConnectivityBusy) return;
  state.authConnectivityBusy = true;
  if (!silent) {
    state.authError = "";
  }
  render();
  try {
    const conn = await api("/api/v1/auth/connectivity");
    state.authConnectivity = conn;
    const statusMeta = connectivityStatusMeta(conn && conn.overall_status);
    const msText = conn && conn.total_latency_ms != null ? ` (${conn.total_latency_ms}ms)` : "";
    announce(wwText(`Conectividade Salus IAM: ${statusMeta.label}${msText}.`, `Salus IAM connectivity: ${statusMeta.label}${msText}.`));
  } catch (error) {
    if (!silent) state.authError = translateSalusAuthError(error);
  } finally {
    state.authConnectivityBusy = false;
    render();
  }
}

async function loadIamConfig(forceSync = false) {
  try {
    const iamRes = await api("/api/v1/integrations/iam");
    state.iamConfig = normalizeIamConfig(iamRes);
    syncIamDraftFromConfig(forceSync);
    return state.iamConfig;
  } catch (_err) {
    if (!state.iamConfig) {
      state.iamConfig = normalizeIamConfig(null);
      syncIamDraftFromConfig(false);
    }
    return state.iamConfig;
  }
}

function syncIamDraftFromDom() {
  const d = state.iamDraft;
  const nameEl = document.getElementById("iam-display-name");
  const issuerEl = document.getElementById("iam-issuer-url");
  const audEl = document.getElementById("iam-audience");
  const tenantEl = document.getElementById("iam-tenant-slug");
  const cidEl = document.getElementById("iam-client-id");
  const csecEl = document.getElementById("iam-client-secret");
  const jwksEl = document.getElementById("iam-jwks-url");
  const rolesEl = document.getElementById("iam-roles-claim");
  const reqEl = document.getElementById("iam-required-check");
  const enEl = document.getElementById("iam-enabled-check");

  if (nameEl) d.display_name = nameEl.value;
  if (issuerEl) d.issuer_url = issuerEl.value;
  if (audEl) d.audience = audEl.value;
  if (tenantEl) d.tenant_slug = tenantEl.value;
  if (cidEl) d.client_id = cidEl.value;
  if (csecEl) d.client_secret = csecEl.value;
  if (jwksEl) d.jwks_url = jwksEl.value;
  if (rolesEl) d.roles_claim = rolesEl.value;
  if (reqEl) d.required = Boolean(reqEl.checked);
  if (enEl) d.enabled = Boolean(enEl.checked);
}

function buildIamPayloadFromDraft() {
  syncIamDraftFromDom();
  const d = state.iamDraft;
  const payload = {
    provider: d.provider || "none",
    enabled: d.provider === "none" ? true : (d.enabled !== false),
    required: Boolean(d.required),
    display_name: String(d.display_name || "").trim(),
    issuer_url: String(d.issuer_url || "").trim(),
    audience: String(d.audience || "").trim() || "wally-west-api",
    tenant_slug: String(d.tenant_slug || "").trim() || "default",
    client_id: String(d.client_id || "").trim(),
    jwks_url: String(d.jwks_url || "").trim(),
    roles_claim: String(d.roles_claim || "").trim() || "roles"
  };
  const cleanSecret = String(d.client_secret || "").trim();
  if (cleanSecret !== "") {
    payload.client_secret = cleanSecret;
  } else if (d.clear_client_secret) {
    payload.clear_client_secret = true;
  }
  return payload;
}

function selectIamAdapter(providerKey) {
  if (!["none", "salus", "oidc"].includes(providerKey)) return;
  syncIamDraftFromDom();
  state.iamDraft.provider = providerKey;
  state.iamDraft.dirty = true;
  state.iamProbe = null;
  state.focusId = `iam-adapter-${providerKey}`;
  render();
}

function clearIamClientSecret() {
  syncIamDraftFromDom();
  state.iamDraft.client_secret = "";
  state.iamDraft.clear_client_secret = true;
  state.iamDraft.dirty = true;
  const msg = wwText("Client Secret marcado para limpeza. Clique em Salvar Provedor para confirmar.", "Client secret marked for clearing. Click Save provider to confirm.");
  if (route() === "integracoes") state.vaultNotice = msg;
  else state.authNotice = msg;
  announce(msg);
  render();
}

async function testIamHandshake() {
  if (state.iamBusy) return;
  const payload = buildIamPayloadFromDraft();
  state.iamBusy = "test";
  state.iamProbe = { state: "running", text: wwText("Testando handshake...", "Testing handshake..."), probes: [] };
  if (route() === "integracoes") state.vaultError = "";
  else state.authError = "";
  render();

  try {
    const res = await api("/api/v1/integrations/iam/test", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(payload)
    });
    const ok = Boolean(res && (res.ok !== false && res.overall_status !== "unreachable" && res.overall_status !== "failed"));
    const lat = res && res.total_latency_ms != null ? ` (${res.total_latency_ms} ms)` : "";
    const statusWord = (res && res.overall_status) ? String(res.overall_status).toUpperCase() : (ok ? "OK" : wwText("FALHA", "FAIL"));
    state.iamProbe = {
      state: ok ? "ok" : "bad",
      text: `Handshake ${statusWord}${lat}`,
      probes: Array.isArray(res && res.probes) ? res.probes : []
    };
    announce(wwText(`Handshake IAM: ${statusWord}${lat}.`, `IAM handshake: ${statusWord}${lat}.`));
  } catch (error) {
    const friendly = translateSalusAuthError(error);
    state.iamProbe = {
      state: "bad",
      text: friendly,
      probes: Array.isArray(error && error.body && error.body.probes) ? error.body.probes : []
    };
    if (route() === "integracoes") state.vaultError = friendly;
    else state.authError = friendly;
  } finally {
    state.iamBusy = "";
    state.focusId = "test-iam-btn";
    render();
  }
}

async function saveIamProvider(event) {
  if (event && typeof event.preventDefault === "function") event.preventDefault();
  if (state.iamBusy) return;
  const payload = buildIamPayloadFromDraft();
  if (payload.provider !== "none" && !payload.issuer_url) {
    const msg = wwText("Informe o Issuer URL do provedor IAM antes de salvar.", "Enter the IAM provider Issuer URL before saving.");
    if (route() === "integracoes") state.vaultError = msg;
    else state.authError = msg;
    state.focusId = "iam-issuer-url";
    render();
    return;
  }

  state.iamBusy = "save";
  state.authError = "";
  state.authNotice = "";
  state.vaultError = "";
  state.vaultNotice = "";
  render();

  try {
    const saved = await api("/api/v1/integrations/iam", {
      method: "PUT",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(payload)
    });
    state.iamConfig = normalizeIamConfig(saved);
    state.iamDraft.dirty = false;
    syncIamDraftFromConfig(true);
    await fetchAuthSession().catch(() => null);
    const caps = effectiveAuthCapabilities(state.authSession);
    if (!caps.users_crud) {
      state.salusUsers = [];
      state.salusUsersLoaded = false;
    }
    const label = iamAdapterLabel(state.iamConfig.provider);
    const okMsg = wwText(`Provedor IAM atualizado para ${label} no cofre AES-256-GCM.`, `IAM provider updated to ${label} in the AES-256-GCM vault.`);
    if (route() === "integracoes") state.vaultNotice = okMsg;
    else state.authNotice = okMsg;
    announce(okMsg);
  } catch (error) {
    if (error && error.handledByAuthGate) {
      state.iamBusy = "";
      return;
    }
    const friendly = translateSalusAuthError(error);
    if (route() === "integracoes") state.vaultError = friendly;
    else state.authError = friendly;
  } finally {
    state.iamBusy = "";
    state.focusId = "save-iam-btn";
    if (!isAuthGateActive()) render();
  }
}

async function deleteIamProvider() {
  if (state.iamBusy) return;
  if (!window.confirm(wwText("Desplugar o override IAM da UI e reverter para variáveis ENV / Token Local?", "Unplug the IAM UI override and revert to ENV variables / local token?"))) return;

  state.iamBusy = "delete";
  state.authError = "";
  state.authNotice = "";
  state.vaultError = "";
  state.vaultNotice = "";
  render();

  try {
    const res = await api("/api/v1/integrations/iam", { method: "DELETE" });
    state.iamConfig = normalizeIamConfig(res);
    state.iamDraft.dirty = false;
    syncIamDraftFromConfig(true);
    state.iamProbe = null;
    await fetchAuthSession().catch(() => null);
    const okMsg = wwText("Override IAM removido do cofre. Revertido para ENV / Token Local.", "IAM override removed from the vault. Reverted to ENV / local token.");
    if (route() === "integracoes") state.vaultNotice = okMsg;
    else state.authNotice = okMsg;
    announce(okMsg);
  } catch (error) {
    const friendly = translateSalusAuthError(error);
    if (route() === "integracoes") state.vaultError = friendly;
    else state.authError = friendly;
  } finally {
    state.iamBusy = "";
    state.focusId = "save-iam-btn";
    if (!isAuthGateActive()) render();
  }
}

async function submitGateBearerForm(event) {
  event.preventDefault();
  if (state.authBusy) return;
  const inputEl = document.getElementById("gate-bearer-input");
  if (inputEl) state.loginDraft.bearerToken = inputEl.value;
  const cleanTok = String(state.loginDraft.bearerToken || "").trim();
  if (!cleanTok) {
    state.loginGateError = wwText("Informe um Bearer Token válido para desbloquear a console.", "Enter a valid Bearer token to unlock the console.");
    state.focusId = "gate-bearer-input";
    render();
    return;
  }

  state.authBusy = "gate-bearer";
  state.loginGateError = "";
  state.loginGateNotice = "";
  render();

  try {
    setAdminToken(cleanTok, false);
    const session = await fetchAuthSession();
    if (session && session.auth_required && !session.authenticated) {
      setAdminToken("", false);
      state.authBusy = "";
      state.loginGateError = wwText("Bearer Token recusado pelo servidor (401). Verifique a credencial informada.", "Bearer token rejected by the server (401). Check the credential you entered.");
      state.focusId = "gate-bearer-input";
      render();
      return;
    }
    state.loginDraft.bearerToken = "";
    state.loginDraft.password = "";
    state.loginDraft.totp = "";
    state.loginMfaRequired = false;
    state.authBusy = "";
    state.authGateForced = false;
    state.authBootstrapping = false;
    state.vaultAuthBlocked = false;
    state.docsAuthBlocked = false;
    state.error = "";
    state.vaultError = "";
    state.docsError = "";
    announce(wwText("Sessão autenticada via Bearer Token.", "Session authenticated via Bearer token."));
    state.focusId = "conteudo";
    render();
    await hydratePostLoginRoute();
  } catch (error) {
    setAdminToken("", false);
    state.authBusy = "";
    state.loginGateError = translateSalusAuthError(error);
    state.focusId = "gate-bearer-input";
    render();
  }
}

async function loadAuthStation(shouldRender = true, forceRefresh = false) {
  if (state.authStationLoading) return;
  state.authStationLoading = true;
  if (shouldRender) render();
  try {
    await Promise.all([
      fetchAuthSession().catch(() => null),
      loadIamConfig(false),
      api("/health").then((h) => { state.health = h; }).catch(() => null),
      api("/api/v1/pipelines").then((p) => { state.pipelines = (p && p.data) || []; }).catch(() => null)
    ]);
    if (state.authSession && state.authSession.auth_required && !state.authSession.authenticated) {
      enterAuthGate();
      return;
    }
    const caps = effectiveAuthCapabilities(state.authSession);
    const followUp = [];
    if (caps.users_crud && (forceRefresh || !state.salusUsersLoaded)) {
      followUp.push(loadSalusUsers(false));
    } else if (!caps.users_crud) {
      state.salusUsers = [];
      state.salusUsersLoaded = false;
    }
    if (caps.probes && (forceRefresh || !state.authConnectivity)) {
      state.authConnectivityBusy = true;
      followUp.push(
        api("/api/v1/auth/connectivity")
          .then((c) => { state.authConnectivity = c; })
          .catch(() => {})
          .finally(() => { state.authConnectivityBusy = false; })
      );
    }
    if (followUp.length) await Promise.all(followUp);
    state.authStationLoaded = true;
  } finally {
    state.authStationLoading = false;
    if (shouldRender && !isAuthGateActive()) render();
  }
}

async function syncSalusSessionNow() {
  if (state.authBusy) return;
  state.authBusy = "sync-session";
  state.authError = "";
  state.authNotice = "";
  render();
  try {
    const session = await fetchAuthSession();
    if (session && session.auth_required && !session.authenticated) {
      state.authBusy = "";
      enterAuthGate();
      return;
    }
    state.authNotice = wwText(`Sessão sincronizada (${authMethodHumanLabel(session && session.auth_method)}).`, `Session synced (${authMethodHumanLabel(session && session.auth_method)}).`);
    announce(wwText("Sessão sincronizada.", "Session synced."));
  } catch (error) {
    state.authError = translateSalusAuthError(error);
  } finally {
    state.authBusy = "";
    if (!isAuthGateActive()) render();
  }
}

async function hydratePostLoginRoute() {
  const page = route();
  resetFallbackPollTimer();
  restartEventsStream();
  if (page === "integracoes") {
    state.vaultLoaded = false;
    await loadVault(true);
    return;
  }
  if (page === "audit") {
    state.auditLoaded = false;
    await loadAudit(true);
    return;
  }
  if (page === "docs") {
    await ensureDocsLoaded(true, true);
    return;
  }
  if (page === "auth") {
    state.authStationLoaded = false;
    await loadAuthStation(true, true);
    return;
  }
  await refresh();
}

async function submitSalusLoginForm(event) {
  event.preventDefault();
  if (state.authBusy) return;
  const ld = state.loginDraft;
  const emailEl = document.getElementById("salus-login-email");
  const pwdEl = document.getElementById("salus-login-password");
  const totpEl = document.getElementById("salus-login-totp");
  if (emailEl) ld.email = emailEl.value;
  if (pwdEl) ld.password = pwdEl.value;
  if (totpEl) ld.totp = totpEl.value;

  const cleanEmail = String(ld.email || "").trim();
  const cleanPassword = String(ld.password || "");
  const cleanTotp = String(ld.totp || "").trim();

  if (!cleanEmail) {
    state.loginGateError = wwText("Informe seu e-mail.", "Enter your email.");
    state.focusId = "salus-login-email";
    render();
    return;
  }
  if (!cleanPassword) {
    state.loginGateError = wwText("Informe sua senha.", "Enter your password.");
    state.focusId = "salus-login-password";
    render();
    return;
  }
  if (state.loginMfaRequired && !cleanTotp) {
    state.loginGateError = wwText("Informe o código OTP de 6 dígitos.", "Enter the 6-digit OTP.");
    state.focusId = "salus-login-totp";
    render();
    return;
  }

  state.authBusy = "gate-login";
  state.loginGateError = "";
  state.loginGateNotice = "";
  render();

  try {
    const payload = { email: cleanEmail, password: cleanPassword };
    if (state.loginMfaRequired && cleanTotp) {
      payload.totp_code = cleanTotp;
    }
    await api("/api/v1/auth/login", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(payload)
    });
    const session = await fetchAuthSession();
    ld.password = "";
    ld.totp = "";
    state.loginMfaRequired = false;
    state.authBusy = "";
    state.authGateForced = false;
    state.authBootstrapping = false;
    state.vaultAuthBlocked = false;
    state.docsAuthBlocked = false;
    state.salusUsersLoaded = false;
    state.error = "";
    state.vaultError = "";
    state.docsError = "";
    const who = (session && session.principal && (session.principal.display_name || session.principal.email)) || cleanEmail;
    announce(wwText(`Sessão iniciada para ${who}.`, `Session started for ${who}.`));
    state.focusId = "conteudo";
    render();
    await hydratePostLoginRoute();
  } catch (error) {
    state.authBusy = "";
    if (isMfaChallengeError(error)) {
      state.loginMfaRequired = true;
      state.loginGateError = "";
      state.loginGateNotice = wwText("Código OTP de 6 dígitos exigido para esta conta", "This account requires a 6-digit OTP");
      announce(wwText("Código OTP de 6 dígitos exigido para esta conta.", "This account requires a 6-digit OTP."));
      state.focusId = "salus-login-totp";
      render();
      return;
    }
    if (isInvalidTotpError(error)) {
      state.loginMfaRequired = true;
      state.loginGateNotice = "";
      state.loginGateError = wwText("Código OTP inválido ou expirado.", "Invalid or expired OTP.");
      announce(wwText("Código OTP inválido ou expirado.", "Invalid or expired OTP."));
      state.focusId = "salus-login-totp";
      render();
      return;
    }
    state.loginGateNotice = "";
    state.loginGateError = translateSalusAuthError(error);
    state.focusId = state.loginMfaRequired ? "salus-login-totp" : "salus-login-password";
    render();
  }
}

async function performSalusLogout() {
  if (state.authBusy === "logout") return;
  state.authBusy = "logout";
  state.authError = "";
  state.authNotice = "";
  render();
  try {
    await api("/api/v1/auth/logout", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: "{}"
    });
  } catch (_err) {
    // Proceed with local cleanup even if upstream session was already closed
  }
  writeStoredAdminToken("");
  state.adminTokenDraft = "";
  state.loginMfaRequired = false;
  state.loginDraft.password = "";
  state.loginDraft.totp = "";
  state.loginGateNotice = "";
  state.loginGateError = "";
  if (state.mintDraft) {
    state.mintDraft.clientSecret = "";
    state.mintDraft.subjectToken = "";
  }
  if (state.inspectDraft) {
    state.inspectDraft.token = "";
  }
  state.mintedTokenResult = null;
  state.introspectResult = null;
  state.salusUsers = [];
  state.salusUsersLoaded = false;
  state.userModal.open = false;
  state.vaultLoaded = false;
  state.vaultSecrets = [];
  state.authBusy = "";

  try {
    const session = await fetchAuthSession();
    if (session && session.auth_required && !session.authenticated) {
      announce(wwText("Sessão encerrada.", "Session ended."));
      state.focusId = "salus-login-email";
      enterAuthGate();
      return;
    }
  } catch (_err) {
    // Fallback below
  }
  restartEventsStream();
  state.authNotice = wwText("Sessão encerrada.", "Session ended.");
  announce(wwText("Sessão encerrada.", "Session ended."));
  render();
}

async function submitSalusMintForm(event) {
  event.preventDefault();
  if (state.authBusy) return;
  const md = state.mintDraft;
  const gtEl = document.getElementById("salus-mint-grant-type");
  const scEl = document.getElementById("salus-mint-scope");
  const audEl = document.getElementById("salus-mint-audience");
  const cidEl = document.getElementById("salus-mint-client-id");
  const csecEl = document.getElementById("salus-mint-client-secret");
  const subEl = document.getElementById("salus-mint-subject-token");
  if (gtEl) md.grantType = gtEl.value;
  if (scEl) md.scope = scEl.value;
  if (audEl) md.audience = audEl.value;
  if (cidEl) md.clientId = cidEl.value;
  if (csecEl) md.clientSecret = csecEl.value;
  if (subEl) md.subjectToken = subEl.value;

  const isExchange = md.grantType === "urn:ietf:params:oauth:grant-type:token-exchange";
  const cleanScope = String(md.scope || "").trim();
  const cleanAud = String(md.audience || "").trim();
  const cleanCid = String(md.clientId || "").trim();
  const cleanCsec = String(md.clientSecret || "").trim();
  const cleanSub = String(md.subjectToken || "").trim();

  if (isExchange && !cleanSub) {
    state.authError = wwText("Informe o Subject Token para executar a troca RFC 8693 (token-exchange).", "Enter the Subject token to run the RFC 8693 token-exchange.");
    state.focusId = "salus-mint-subject-token";
    render();
    return;
  }

  const payload = {
    grant_type: md.grantType,
    scope: cleanScope || "wally:api"
  };
  if (cleanAud) payload.audience = cleanAud;
  if (cleanCid) payload.client_id = cleanCid;
  if (cleanCsec) payload.client_secret = cleanCsec;
  if (isExchange && cleanSub) payload.subject_token = cleanSub;

  state.authBusy = "mint";
  state.authError = "";
  state.authNotice = "";
  render();

  try {
    const minted = await api("/api/v1/auth/token", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(payload)
    });
    state.mintedTokenResult = minted;
    state.mintedTokenReveal = false;
    state.mintedCopiedKind = "";
    state.authNotice = wwText(`Token S2S ${minted.token_format || "Ed25519+ML-DSA-65"} emitido com sucesso (TTL ${minted.expires_in || "—"}s).`, `S2S token ${minted.token_format || "Ed25519+ML-DSA-65"} issued successfully (TTL ${minted.expires_in || "—"}s).`);
    announce(wwText("Token S2S emitido com sucesso.", "S2S token issued successfully."));
    state.focusId = "copy-minted-token";
  } catch (error) {
    if (error && error.status === 401) {
      const gated = await revalidateAuthGateOn401();
      if (gated) {
        state.authBusy = "";
        return;
      }
    }
    state.authError = translateSalusAuthError(error);
  } finally {
    state.authBusy = "";
    if (!isAuthGateActive()) render();
  }
}

async function introspectSalusToken(overrideToken = "") {
  if (state.authBusy) return;
  const inputEl = document.getElementById("salus-inspect-token");
  if (overrideToken) {
    state.inspectDraft.token = overrideToken;
  } else if (inputEl) {
    state.inspectDraft.token = inputEl.value;
  }
  const cleanTok = String(state.inspectDraft.token || "").trim();
  if (!cleanTok) {
    state.authError = wwText("Cole um token S2S no campo de Introspecção & Revogação para consultar suas claims (RFC 7662).", "Paste an S2S token in the Introspection & revocation field to inspect its claims (RFC 7662).");
    state.focusId = "salus-inspect-token";
    render();
    return;
  }

  state.authBusy = "introspect";
  state.authError = "";
  state.authNotice = "";
  render();

  try {
    const res = await api("/api/v1/auth/token/introspect", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ token: cleanTok })
    });
    state.introspectResult = res;
    state.authNotice = res && res.active
      ? wwText(`Introspecção RFC 7662 concluída: token ATIVO (${res.token_format || "PQC"}).`, `RFC 7662 introspection complete: token ACTIVE (${res.token_format || "PQC"}).`)
      : wwText("Introspecção RFC 7662 concluída: token INATIVO ou revogado.", "RFC 7662 introspection complete: token INACTIVE or revoked.");
    announce(state.authNotice);
    state.focusId = "auth-introspect-result";
  } catch (error) {
    if (error && error.status === 401) {
      const gated = await revalidateAuthGateOn401();
      if (gated) {
        state.authBusy = "";
        return;
      }
    }
    state.authError = translateSalusAuthError(error);
  } finally {
    state.authBusy = "";
    if (!isAuthGateActive()) render();
  }
}

async function revokeSalusToken() {
  if (state.authBusy) return;
  const inputEl = document.getElementById("salus-inspect-token");
  if (inputEl) state.inspectDraft.token = inputEl.value;
  const cleanTok = String(state.inspectDraft.token || "").trim();
  if (!cleanTok) {
    state.authError = wwText("Cole um token S2S no campo abaixo antes de solicitar a revogação (RFC 7009).", "Paste an S2S token in the field below before requesting revocation (RFC 7009).");
    state.focusId = "salus-inspect-token";
    render();
    return;
  }

  state.authBusy = "revoke";
  state.authError = "";
  state.authNotice = "";
  render();

  try {
    await api("/api/v1/auth/token/revoke", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ token: cleanTok })
    });
    if (state.introspectResult) {
      state.introspectResult = { ...state.introspectResult, active: false };
    }
    state.authNotice = wwText("Token S2S revogado com sucesso via RFC 7009.", "S2S token revoked successfully via RFC 7009.");
    announce(state.authNotice);
  } catch (error) {
    if (error && error.status === 401) {
      const gated = await revalidateAuthGateOn401();
      if (gated) {
        state.authBusy = "";
        return;
      }
    }
    state.authError = translateSalusAuthError(error);
  } finally {
    state.authBusy = "";
    if (!isAuthGateActive()) render();
  }
}
