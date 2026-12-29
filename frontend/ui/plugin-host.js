/* ==========================================================================
   Wally West Plugin Host Runtime (frontend/ui/plugin-host.js)
   Hospeda os 4 pontos de extensão do SDK v1:
     - page (#/x/<id>/<path>)
     - pipeline.tab (#/pipelines/<pipeline_id>?tab=x-<id>-<extId>)
     - run.panel (#/jobs/<run_id> ou #/runs/<run_id>)
     - home.card (#/inicio)
   Segurança (E-06, E-09, T-11..T-14):
     - iframe sandbox="allow-scripts" EXATAMENTE, referrerpolicy="no-referrer", allow=""
     - Handshake único por load via MessageChannel (única chamada com "*" no init)
     - Segundo load remove o iframe; ready em <= 5s; ignora message em window após init
     - Validação JSON pura (protótipo, profundidade <= 8, <= 1000 chaves, <= 1 MiB,
       rejeita __proto__/constructor/prototype/Map/Set/Date/Blob/File/ArrayBuffer/ciclos)
     - Quotas: 12 iframes, 50 msg/s (rajada 100), 10 violações/10s remove iframe,
       10 api.fetch/s (5 em voo), 10 api.backend/s, 3 toasts/10s
     - api.fetch por regex de rota + X-Wally-Plugin-Id desenhado pelo host
     - Cabeçalho do host + toast prefixado com textContent; zero atributos inline de estilo
     - Modo trusted somente se isolation === "trusted" + entry_url validado + reload em <= 60s
   ========================================================================== */

(function (global) {
  "use strict";

  var MAX_ACTIVE_IFRAMES = 12;
  var READY_TIMEOUT_MS = 5000;
  var REGISTRY_POLL_MS = 60000;
  var MAX_JSON_DEPTH = 8;
  var MAX_JSON_KEYS = 1000;
  var MAX_JSON_BYTES = 1024 * 1024; // 1 MiB
  var MAX_RESPONSE_BYTES = 1024 * 1024; // 1 MiB api.fetch
  var MAX_BACKEND_RESPONSE_BYTES = 4 * 1024 * 1024; // 4 MiB api.backend

  var ENTRY_URL_RE = /^\/plugin-assets\/([a-z][a-z0-9-]{1,39})\/([0-9a-f]{64})\/([A-Za-z0-9._\/-]+\.js)$/;
  var SHELL_URL_RE = /^\/plugin-host\/([a-z][a-z0-9-]{1,39})\/([0-9a-f]{64})\/shell\.html$/;
  var NAVIGATE_HASH_RE = /^#\/[A-Za-z0-9\/_?=&.%-]{0,200}$/;

  var ALLOWED_ENVELOPE_KEYS = Object.freeze(["v", "id", "type", "method", "params"]);
  var ALLOWED_METHODS = Object.freeze([
    "api.fetch",
    "api.backend",
    "identity.get",
    "navigate",
    "events.subscribe",
    "ui.resize",
    "ui.toast"
  ]);
  var ALLOWED_EVENTS = Object.freeze([
    "run_created",
    "run_started",
    "run_finished",
    "approval_pending",
    "pipeline_updated"
  ]);
  var ALLOWED_TRIGGER_BODY_KEYS = Object.freeze(["pipeline_id", "ref", "revision", "params"]);
  var FORBIDDEN_TRIGGER_BODY_KEYS = Object.freeze(["env", "steps", "secrets", "triggered_by", "via_plugin"]);

  var FETCH_ALLOWLIST = [
    { perm: "pipelines:read", method: "GET", re: /^\/api\/v1\/pipelines$/ },
    { perm: "pipelines:read", method: "GET", re: /^\/api\/v1\/pipelines\/[A-Za-z0-9._-]{1,128}$/ },
    { perm: "runs:read", method: "GET", re: /^\/api\/v1\/runs$/ },
    { perm: "runs:read", method: "GET", re: /^\/api\/v1\/runs\/[A-Za-z0-9._-]{1,128}$/ },
    { perm: "runs:read", method: "GET", re: /^\/api\/v1\/runs\/[A-Za-z0-9._-]{1,128}\/jobs$/ },
    { perm: "runs:read", method: "GET", re: /^\/api\/v1\/jobs$/ },
    { perm: "runs:read", method: "GET", re: /^\/api\/v1\/triggers$/ },
    { perm: "runs:read", method: "GET", re: /^\/api\/v1\/triggers\/[A-Za-z0-9._-]{1,128}$/ },
    { perm: "runs:logs:read", method: "GET", re: /^\/api\/v1\/(?:runs\/[A-Za-z0-9._-]{1,128}\/)?jobs\/[A-Za-z0-9._-]{1,128}\/log$/ },
    { perm: "runs:artifacts:read", method: "GET", re: /^\/api\/v1\/jobs\/[A-Za-z0-9._-]{1,128}\/artifacts$/ },
    { perm: "runs:artifacts:read", method: "GET", re: /^\/api\/v1\/jobs\/[A-Za-z0-9._-]{1,128}\/artifacts\/[A-Za-z0-9._%-]{1,255}$/ },
    { perm: "runners:read", method: "GET", re: /^\/api\/v1\/runners$/ },
    { perm: "runs:trigger", method: "POST", re: /^\/api\/v1\/pipelines\/[A-Za-z0-9._-]{1,128}\/(?:triggers|trigger|runs)$/ }
  ];

  var registryState = {
    loaded: false,
    loading: false,
    plugins: [],
    error: "",
    pollTimer: null
  };

  var activeFrames = new Map(); // slotKey -> frameEntry
  var activeTrustedMounted = new Map(); // slotKey -> { pluginId, pkgSha, cleanup, root }
  var trustedSpecs = new Map(); // pluginId -> spec
  var trustedScriptLoads = new Map(); // entryUrl -> Promise
  var everMountedTrusted = new Map(); // pluginId -> pkgSha (for reload on disable/uninstall)
  var pluginFetchQuotas = new Map(); // pluginId -> { timestamps: [], inFlight: 0 }
  var pluginBackendQuotas = new Map(); // pluginId -> { timestamps: [] }
  var windowMessageAttached = false;

  function hostText(pt, en) {
    if (typeof wwText === "function") return wwText(pt, en);
    return pt;
  }

  function hostEsc(val) {
    if (typeof esc === "function") return esc(val);
    return String(val == null ? "" : val)
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;")
      .replace(/'/g, "&#39;");
  }

  function hostLang() {
    if (typeof wwLanguage === "string" && wwLanguage === "en") return "en";
    return "pt-BR";
  }

  function hostTheme() {
    if (typeof currentTheme === "function") return currentTheme();
    if (typeof document !== "undefined" && document.documentElement) {
      return document.documentElement.getAttribute("data-theme") === "dark" ? "dark" : "light";
    }
    return "light";
  }

  function i18nPick(obj, fallback) {
    if (!obj) return String(fallback || "");
    if (typeof obj === "string") return obj;
    var lang = hostLang();
    if (typeof obj[lang] === "string" && obj[lang].trim()) return obj[lang].trim();
    if (typeof obj["pt-BR"] === "string" && obj["pt-BR"].trim()) return obj["pt-BR"].trim();
    if (typeof obj.en === "string" && obj.en.trim()) return obj.en.trim();
    return String(fallback || "");
  }

  function hasPathTraversalOrDotSegment(pathPart) {
    var clean = String(pathPart || "");
    if (!clean || clean.indexOf("..") !== -1 || clean.indexOf("//") !== -1 || clean.indexOf("\\") !== -1) {
      return true;
    }
    var segs = clean.split("/");
    for (var i = 0; i < segs.length; i++) {
      if (!segs[i] || segs[i].charAt(0) === ".") return true;
    }
    return false;
  }

  function isValidEntryUrl(url) {
    if (typeof url !== "string") return false;
    var m = ENTRY_URL_RE.exec(url);
    if (!m) return false;
    return !hasPathTraversalOrDotSegment(m[3]);
  }

  function isValidShellUrl(url) {
    if (typeof url !== "string") return false;
    return SHELL_URL_RE.test(url);
  }

  function generateNonce() {
    var bytes = new Uint8Array(16);
    if (global.crypto && typeof global.crypto.getRandomValues === "function") {
      global.crypto.getRandomValues(bytes);
    } else {
      for (var i = 0; i < bytes.length; i++) {
        bytes[i] = Math.floor(Math.random() * 256);
      }
    }
    var out = "";
    for (var j = 0; j < bytes.length; j++) {
      out += bytes[j].toString(16).padStart(2, "0");
    }
    return out;
  }

  function constantTimeEqual(a, b) {
    if (typeof a !== "string" || typeof b !== "string") return false;
    var len = Math.max(a.length, b.length);
    var diff = a.length ^ b.length;
    for (var i = 0; i < len; i++) {
      diff |= (a.charCodeAt(i) || 0) ^ (b.charCodeAt(i) || 0);
    }
    return diff === 0;
  }

  function isPlainObject(val) {
    if (val === null || typeof val !== "object" || Array.isArray(val)) return false;
    var tag = Object.prototype.toString.call(val);
    if (tag !== "[object Object]") return false;
    var proto = Object.getPrototypeOf(val);
    if (proto === Object.prototype) return true;
    if (proto === null) return false;
    // Cross-realm Object.prototype in Node VM
    return Object.getPrototypeOf(proto) === null && proto.constructor && proto.constructor.name === "Object";
  }

  function isForbiddenNonJsonObject(val) {
    if (val === null || typeof val !== "object") return false;
    if (typeof ArrayBuffer !== "undefined" && (val instanceof ArrayBuffer || ArrayBuffer.isView(val))) return true;
    var tag = Object.prototype.toString.call(val);
    if (
      tag === "[object Map]" ||
      tag === "[object Set]" ||
      tag === "[object Date]" ||
      tag === "[object RegExp]" ||
      tag === "[object Blob]" ||
      tag === "[object File]" ||
      tag === "[object ArrayBuffer]" ||
      tag === "[object DataView]" ||
      tag === "[object Error]" ||
      tag === "[object Promise]" ||
      tag === "[object WeakMap]" ||
      tag === "[object WeakSet]"
    ) {
      return true;
    }
    return false;
  }

  function validateAndClonePureJson(value, maxBytes) {
    var limitBytes = typeof maxBytes === "number" ? maxBytes : MAX_JSON_BYTES;
    var counter = { count: 0 };
    var seen = new Set();

    function walk(node, depth) {
      if (depth > MAX_JSON_DEPTH) {
        return { ok: false, reason: "depth_exceeded" };
      }
      if (node === null) return { ok: true, value: null };
      var t = typeof node;
      if (t === "boolean" || t === "string") return { ok: true, value: node };
      if (t === "number") {
        if (!Number.isFinite(node)) return { ok: false, reason: "non_finite_number" };
        return { ok: true, value: node };
      }
      if (t !== "object") {
        return { ok: false, reason: "unsupported_type" };
      }
      if (isForbiddenNonJsonObject(node)) {
        return { ok: false, reason: "forbidden_object_type" };
      }
      if (seen.has(node)) {
        return { ok: false, reason: "cycle_detected" };
      }
      seen.add(node);

      if (Array.isArray(node)) {
        counter.count += node.length;
        if (counter.count > MAX_JSON_KEYS) {
          seen.delete(node);
          return { ok: false, reason: "too_many_keys" };
        }
        var arr = [];
        for (var i = 0; i < node.length; i++) {
          var itemRes = walk(node[i], depth + 1);
          if (!itemRes.ok) {
            seen.delete(node);
            return itemRes;
          }
          arr.push(itemRes.value);
        }
        seen.delete(node);
        return { ok: true, value: arr };
      }

      if (!isPlainObject(node)) {
        seen.delete(node);
        return { ok: false, reason: "non_plain_object" };
      }

      var ownNames = Object.getOwnPropertyNames(node);
      counter.count += ownNames.length;
      if (counter.count > MAX_JSON_KEYS) {
        seen.delete(node);
        return { ok: false, reason: "too_many_keys" };
      }

      var clean = Object.create(null);
      for (var k = 0; k < ownNames.length; k++) {
        var key = ownNames[k];
        if (key === "__proto__" || key === "constructor" || key === "prototype") {
          seen.delete(node);
          return { ok: false, reason: "forbidden_key" };
        }
        var propRes = walk(node[key], depth + 1);
        if (!propRes.ok) {
          seen.delete(node);
          return propRes;
        }
        clean[key] = propRes.value;
      }
      seen.delete(node);
      return { ok: true, value: clean };
    }

    var res = walk(value, 0);
    if (!res.ok) return res;
    try {
      var serialized = JSON.stringify(res.value);
      if (typeof serialized !== "string" || serialized.length > limitBytes) {
        return { ok: false, reason: "payload_too_large" };
      }
    } catch (_err) {
      return { ok: false, reason: "serialization_failed" };
    }
    return res;
  }

  function pruneWindow(timestamps, windowMs, now) {
    var cutoff = now - windowMs;
    while (timestamps.length > 0 && timestamps[0] <= cutoff) {
      timestamps.shift();
    }
  }

  function consumeTokenBucket(bucket, now) {
    var elapsedSec = Math.max(0, (now - bucket.lastRefill) / 1000);
    bucket.tokens = Math.min(bucket.capacity, bucket.tokens + elapsedSec * bucket.ratePerSec);
    bucket.lastRefill = now;
    if (bucket.tokens < 1) return false;
    bucket.tokens -= 1;
    return true;
  }

  function hostIdentity(pluginPerms) {
    var sess = (typeof state !== "undefined" && state && state.authSession) ? state.authSession : null;
    var userObj = (sess && sess.user && typeof sess.user === "object") ? sess.user : null;
    var id = (userObj && (userObj.id || userObj.principal_id || userObj.sub))
      || (sess && (sess.principal_id || sess.actor))
      || "local-network";
    var name = (userObj && (userObj.name || userObj.display_name || userObj.email))
      || (sess && sess.actor)
      || "Local Operator";
    var canOperate = Boolean(
      !sess
      || !sess.auth_required
      || sess.can_operate !== false
    );
    return {
      user: { id: String(id), name: String(name) },
      lang: hostLang(),
      theme: hostTheme(),
      perms: Array.isArray(pluginPerms) ? pluginPerms.slice() : [],
      can_operate: canOperate
    };
  }

  function showPluginToast(pluginTitle, kind, text) {
    var safeKind = ["info", "success", "warn", "error"].indexOf(kind) >= 0 ? kind : "info";
    var cleanText = String(text || "").slice(0, 200);
    var prefixed = "[" + String(pluginTitle || "plugin") + "] " + cleanText;

    if (typeof announce === "function") {
      announce(prefixed);
    }

    if (typeof document === "undefined") return prefixed;
    var container = document.getElementById("wph-toasts");
    if (!container) return prefixed;

    var item = document.createElement("div");
    item.className = "wph-toast is-kind-" + safeKind;
    item.setAttribute("role", safeKind === "error" ? "alert" : "status");
    item.textContent = prefixed;
    container.appendChild(item);

    while (container.children.length > 5) {
      container.removeChild(container.firstChild);
    }

    if (typeof setTimeout === "function") {
      setTimeout(function () {
        if (item.parentNode) item.parentNode.removeChild(item);
      }, 5000);
    }
    return prefixed;
  }

  function checkApiFetchPermission(pluginPerms, method, rawPath) {
    if (typeof rawPath !== "string" || !rawPath) {
      return { ok: false, code: "bad_request", message: "Invalid path." };
    }
    if (/[?#\r\n\0\\]/.test(rawPath) || rawPath.indexOf("..") !== -1 || /%2e|%2f|%0d|%0a|%00/i.test(rawPath)) {
      return { ok: false, code: "plugin_scope_denied", message: "Disallowed characters in path." };
    }
    var upperMethod = String(method || "GET").toUpperCase();
    if (upperMethod !== "GET" && upperMethod !== "POST") {
      return { ok: false, code: "plugin_scope_denied", message: "Method not allowed." };
    }
    var granted = Array.isArray(pluginPerms) ? pluginPerms : [];
    for (var i = 0; i < FETCH_ALLOWLIST.length; i++) {
      var rule = FETCH_ALLOWLIST[i];
      if (rule.method === upperMethod && rule.re.test(rawPath)) {
        if (granted.indexOf(rule.perm) >= 0) {
          return { ok: true, perm: rule.perm, method: upperMethod, path: rawPath };
        }
        return { ok: false, code: "plugin_scope_denied", message: "Missing permission: " + rule.perm };
      }
    }
    return { ok: false, code: "plugin_scope_denied", message: "Route is outside plugin allowlist." };
  }

  function validateTriggerBody(body) {
    if (body === undefined || body === null) return { ok: true, body: {} };
    if (typeof body !== "object" || Array.isArray(body)) {
      return { ok: false, code: "plugin_scope_denied", message: "Trigger body must be an object." };
    }
    var keys = Object.keys(body);
    var out = {};
    for (var i = 0; i < keys.length; i++) {
      var k = keys[i];
      if (FORBIDDEN_TRIGGER_BODY_KEYS.indexOf(k) >= 0 || ALLOWED_TRIGGER_BODY_KEYS.indexOf(k) === -1) {
        return { ok: false, code: "plugin_scope_denied", message: "Disallowed trigger body field: " + k };
      }
      out[k] = body[k];
    }
    return { ok: true, body: out };
  }

  function buildSafeQueryString(queryObj) {
    if (!queryObj || typeof queryObj !== "object" || Array.isArray(queryObj)) return "";
    var params = new URLSearchParams();
    var keys = Object.keys(queryObj);
    for (var i = 0; i < keys.length; i++) {
      var k = keys[i];
      var v = queryObj[k];
      if (v === undefined || v === null) continue;
      if (typeof v === "string" || typeof v === "number" || typeof v === "boolean") {
        params.append(k, String(v));
      }
    }
    var qs = params.toString();
    return qs ? "?" + qs : "";
  }

  function consumePluginFetchQuota(pluginId) {
    var now = Date.now();
    var rec = pluginFetchQuotas.get(pluginId);
    if (!rec) {
      rec = { timestamps: [], inFlight: 0 };
      pluginFetchQuotas.set(pluginId, rec);
    }
    pruneWindow(rec.timestamps, 1000, now);
    if (rec.timestamps.length >= 10 || rec.inFlight >= 5) {
      return { ok: false, rec: rec };
    }
    rec.timestamps.push(now);
    rec.inFlight += 1;
    return { ok: true, rec: rec };
  }

  function releasePluginFetchInFlight(pluginId) {
    var rec = pluginFetchQuotas.get(pluginId);
    if (rec && rec.inFlight > 0) rec.inFlight -= 1;
  }

  function consumePluginBackendQuota(pluginId) {
    var now = Date.now();
    var rec = pluginBackendQuotas.get(pluginId);
    if (!rec) {
      rec = { timestamps: [] };
      pluginBackendQuotas.set(pluginId, rec);
    }
    pruneWindow(rec.timestamps, 1000, now);
    if (rec.timestamps.length >= 10) return false;
    rec.timestamps.push(now);
    return true;
  }

  async function executePluginApiFetch(plugin, params) {
    var check = checkApiFetchPermission(plugin.perms, params.method || "GET", params.path);
    if (!check.ok) {
      return { ok: false, error: { code: check.code, message: check.message } };
    }
    if (params.query !== undefined && (typeof params.query !== "object" || params.query === null || Array.isArray(params.query))) {
      return { ok: false, error: { code: "bad_request", message: "query must be a plain object." } };
    }
    var bodyStr = undefined;
    if (check.method === "POST") {
      var bodyCheck = validateTriggerBody(params.body);
      if (!bodyCheck.ok) {
        return { ok: false, error: { code: bodyCheck.code, message: bodyCheck.message } };
      }
      bodyStr = JSON.stringify(bodyCheck.body);
    }

    var quota = consumePluginFetchQuota(plugin.id);
    if (!quota.ok) {
      return { ok: false, error: { code: "rate_limited", message: "api.fetch quota exceeded." } };
    }

    try {
      var url = check.path + buildSafeQueryString(params.query);
      var baseHeaders = typeof authHeaders === "function" ? authHeaders() : {};
      baseHeaders["X-Wally-Plugin-Id"] = plugin.id;
      if (bodyStr !== undefined) baseHeaders["Content-Type"] = "application/json";

      var res = await fetch(url, {
        method: check.method,
        credentials: "same-origin",
        headers: baseHeaders,
        body: bodyStr
      });
      var text = await res.text();
      if (text.length > MAX_RESPONSE_BYTES) {
        return { ok: false, error: { code: "response_too_large", message: "Response exceeded 1 MiB." } };
      }
      var ct = res.headers && typeof res.headers.get === "function" ? (res.headers.get("content-type") || "") : "";
      var etag = res.headers && typeof res.headers.get === "function" ? (res.headers.get("etag") || "") : "";
      var wallySha256 = res.headers && typeof res.headers.get === "function" ? (res.headers.get("x-wally-sha256") || "") : "";
      var result = {
        status: res.status,
        headers: { "content-type": ct, etag: etag, "x-wally-sha256": wallySha256 }
      };
      if (ct.toLowerCase().indexOf("application/json") >= 0 && text) {
        try {
          result.json = JSON.parse(text);
        } catch (_e) {
          result.text = text;
        }
      } else {
        result.text = text;
      }
      return { ok: true, result: result };
    } catch (err) {
      return { ok: false, error: { code: "fetch_failed", message: err && err.message ? err.message : "Fetch error." } };
    } finally {
      releasePluginFetchInFlight(plugin.id);
    }
  }

  async function executePluginApiBackend(plugin, params) {
    if (typeof params.path !== "string" || !params.path) {
      return { ok: false, error: { code: "bad_request", message: "Backend path is required." } };
    }
    var rawPath = params.path.charAt(0) === "/" ? params.path : "/" + params.path;
    if (/[\r\n\0\\]/.test(rawPath) || rawPath.indexOf("..") !== -1) {
      return { ok: false, error: { code: "bad_request", message: "Invalid backend path." } };
    }
    var method = String(params.method || "GET").toUpperCase();
    if (["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE"].indexOf(method) === -1) {
      return { ok: false, error: { code: "method_not_allowed", message: "Unsupported HTTP method." } };
    }
    if (!consumePluginBackendQuota(plugin.id)) {
      return { ok: false, error: { code: "rate_limited", message: "api.backend quota exceeded." } };
    }

    var baseHeaders = typeof authHeaders === "function" ? authHeaders() : {};
    var allowedHdrs = ["content-type", "accept", "idempotency-key"];
    if (params.headers && typeof params.headers === "object") {
      var hKeys = Object.keys(params.headers);
      for (var i = 0; i < hKeys.length; i++) {
        var hk = hKeys[i].toLowerCase();
        if (allowedHdrs.indexOf(hk) >= 0 && typeof params.headers[hKeys[i]] === "string") {
          baseHeaders[hk] = params.headers[hKeys[i]];
        }
      }
    }

    var bodyPayload = undefined;
    if (method !== "GET" && method !== "HEAD" && params.body !== undefined) {
      if (typeof params.body === "string") {
        bodyPayload = params.body;
      } else {
        bodyPayload = JSON.stringify(params.body);
        if (!baseHeaders["content-type"]) baseHeaders["content-type"] = "application/json";
      }
    }

    try {
      var url = "/api/v1/x/" + encodeURIComponent(plugin.id) + rawPath;
      var res = await fetch(url, {
        method: method,
        credentials: "same-origin",
        headers: baseHeaders,
        body: bodyPayload
      });
      var text = await res.text();
      if (text.length > MAX_BACKEND_RESPONSE_BYTES) {
        return { ok: false, error: { code: "gateway_response_too_large", message: "Backend response exceeded 4 MiB." } };
      }
      var ct = res.headers && typeof res.headers.get === "function" ? (res.headers.get("content-type") || "") : "";
      if (!res.ok && ct.toLowerCase().indexOf("application/json") >= 0 && text) {
        try {
          var errJson = JSON.parse(text);
          if (errJson && typeof errJson.error === "string" && (res.status === 502 || res.status === 503 || res.status === 504 || res.status === 429)) {
            return { ok: false, error: { code: errJson.error, message: errJson.message || errJson.error } };
          }
        } catch (_ignore) {
          // Fall through to standard response
        }
      }
      var resHeaders = {};
      ["content-type", "etag", "content-language", "retry-after", "cache-control"].forEach(function (name) {
        if (res.headers && typeof res.headers.get === "function") {
          var v = res.headers.get(name);
          if (v !== null) resHeaders[name] = v;
        }
      });
      var result = { status: res.status, headers: resHeaders };
      if (ct.toLowerCase().indexOf("application/json") >= 0 && text) {
        try {
          result.json = JSON.parse(text);
        } catch (_e) {
          result.text = text;
        }
      } else {
        result.text = text;
      }
      return { ok: true, result: result };
    } catch (err) {
      return { ok: false, error: { code: "plugin_backend_unavailable", message: err && err.message ? err.message : "Backend unavailable." } };
    }
  }

  function destroyFrameEntry(entry, errorMessage) {
    if (!entry) return;
    if (entry.readyTimer) {
      clearTimeout(entry.readyTimer);
      entry.readyTimer = null;
    }
    if (entry.port) {
      try {
        entry.port.postMessage({ v: 1, type: "event", name: "host:unmount", data: {} });
      } catch (_e) {
        // ignore
      }
      try {
        entry.port.onmessage = null;
        if (typeof entry.port.close === "function") entry.port.close();
      } catch (_e2) {
        // ignore
      }
      entry.port = null;
    }
    if (entry.iframe && entry.iframe.parentNode) {
      entry.iframe.parentNode.removeChild(entry.iframe);
    }
    entry.destroyed = true;
    activeFrames.delete(entry.slotKey);

    if (errorMessage && entry.bodyEl) {
      entry.bodyEl.textContent = "";
      var errP = document.createElement("p");
      errP.className = "wph-error";
      errP.setAttribute("role", "alert");
      errP.textContent = errorMessage;
      entry.bodyEl.appendChild(errP);
    }
  }

  function recordViolation(entry, reason) {
    if (!entry || entry.destroyed) return false;
    var now = Date.now();
    pruneWindow(entry.violations, 10000, now);
    entry.violations.push(now);
    if (entry.violations.length >= 10) {
      destroyFrameEntry(
        entry,
        hostText(
          "Plugin interrompido por excesso de violações de protocolo (" + reason + ").",
          "Plugin terminated due to repeated protocol violations (" + reason + ")."
        )
      );
      return true;
    }
    return false;
  }

  function snapHeightBucket(px) {
    if (px <= 1200) {
      return Math.max(120, Math.min(1200, Math.round(px / 40) * 40));
    }
    return Math.max(1400, Math.min(4000, Math.round(px / 200) * 200));
  }

  function applyIframeHeight(iframe, clamped) {
    if (!iframe || typeof iframe.setAttribute !== "function") return;
    iframe.setAttribute("height", String(clamped));
    iframe.setAttribute("data-wph-h", String(snapHeightBucket(clamped)));
  }

  function replyOnPort(entry, id, payload) {
    if (!entry || entry.destroyed || !entry.port) return;
    try {
      var msg = payload.ok
        ? { v: 1, id: id, ok: true, result: payload.result }
        : { v: 1, id: id, ok: false, error: payload.error || { code: "bad_request", message: "Request rejected." } };
      entry.port.postMessage(msg);
    } catch (_err) {
      // ignore closed port
    }
  }

  async function handlePortMessage(entry, event) {
    if (!entry || entry.destroyed) return;
    var now = Date.now();

    if (!consumeTokenBucket(entry.msgBucket, now)) {
      var killed = recordViolation(entry, "rate_limited");
      if (!killed && event && event.data && typeof event.data.id === "string") {
        replyOnPort(entry, event.data.id, { ok: false, error: { code: "rate_limited", message: "Rate limit exceeded (50 msg/s)." } });
      }
      return;
    }

    var validated = validateAndClonePureJson(event ? event.data : null, MAX_JSON_BYTES);
    if (!validated.ok) {
      var rawId = (event && event.data && typeof event.data.id === "string" && event.data.id.length <= 64) ? event.data.id : "";
      var terminated = recordViolation(entry, validated.reason);
      if (!terminated && rawId) {
        replyOnPort(entry, rawId, { ok: false, error: { code: "bad_request", message: "Invalid JSON payload: " + validated.reason } });
      }
      return;
    }

    var msg = validated.value;
    if (!msg || typeof msg !== "object" || Array.isArray(msg)) {
      recordViolation(entry, "invalid_envelope");
      return;
    }

    var envKeys = Object.keys(msg);
    for (var i = 0; i < envKeys.length; i++) {
      if (ALLOWED_ENVELOPE_KEYS.indexOf(envKeys[i]) === -1) {
        var extraId = typeof msg.id === "string" ? msg.id : "";
        if (!recordViolation(entry, "extra_envelope_field") && extraId) {
          replyOnPort(entry, extraId, { ok: false, error: { code: "bad_request", message: "Unexpected envelope field." } });
        }
        return;
      }
    }

    var reqId = typeof msg.id === "string" ? msg.id : "";
    if (msg.v !== 1 || msg.type !== "request" || !reqId || reqId.length > 64) {
      if (!recordViolation(entry, "invalid_envelope") && reqId) {
        replyOnPort(entry, reqId, { ok: false, error: { code: "bad_request", message: "Invalid envelope version, type or id." } });
      }
      return;
    }

    if (entry.pendingIds.has(reqId)) {
      if (!recordViolation(entry, "duplicate_id")) {
        replyOnPort(entry, reqId, { ok: false, error: { code: "bad_request", message: "Duplicate pending request id." } });
      }
      return;
    }

    if (typeof msg.method !== "string" || ALLOWED_METHODS.indexOf(msg.method) === -1) {
      if (!recordViolation(entry, "unknown_method")) {
        replyOnPort(entry, reqId, { ok: false, error: { code: "bad_request", message: "Unknown method." } });
      }
      return;
    }

    var params = msg.params === undefined ? Object.create(null) : msg.params;
    if (!params || typeof params !== "object" || Array.isArray(params)) {
      if (!recordViolation(entry, "invalid_params")) {
        replyOnPort(entry, reqId, { ok: false, error: { code: "bad_request", message: "params must be an object." } });
      }
      return;
    }

    entry.pendingIds.add(reqId);
    try {
      var res;
      if (msg.method === "identity.get") {
        res = { ok: true, result: hostIdentity(entry.plugin.perms) };
      } else if (msg.method === "navigate") {
        var hash = typeof params.hash === "string" ? params.hash : "";
        if (!NAVIGATE_HASH_RE.test(hash)) {
          res = { ok: false, error: { code: "bad_request", message: "Invalid navigation hash." } };
        } else {
          if (typeof location !== "undefined") location.hash = hash;
          res = { ok: true, result: {} };
        }
      } else if (msg.method === "ui.resize") {
        var rawH = Number(params.height);
        if (!Number.isFinite(rawH)) {
          res = { ok: false, error: { code: "bad_request", message: "Invalid height." } };
        } else {
          var maxH = entry.point === "home.card" ? 600 : 4000;
          var clamped = Math.max(120, Math.min(maxH, Math.round(rawH)));
          if (entry.iframe) {
            applyIframeHeight(entry.iframe, clamped);
          }
          res = { ok: true, result: { height: clamped } };
        }
      } else if (msg.method === "ui.toast") {
        pruneWindow(entry.toastTimestamps, 10000, Date.now());
        if (entry.toastTimestamps.length >= 3) {
          res = { ok: false, error: { code: "rate_limited", message: "Toast quota exceeded (3 per 10s)." } };
        } else {
          entry.toastTimestamps.push(Date.now());
          var tKind = typeof params.kind === "string" ? params.kind : "info";
          var tText = typeof params.text === "string" ? params.text : "";
          showPluginToast(i18nPick(entry.plugin.title, entry.plugin.id), tKind, tText);
          res = { ok: true, result: {} };
        }
      } else if (msg.method === "events.subscribe") {
        var perms = Array.isArray(entry.plugin.perms) ? entry.plugin.perms : [];
        var types = Array.isArray(params.types) ? params.types : [];
        if (types.length > 0 && perms.indexOf("events:read") === -1) {
          res = { ok: false, error: { code: "plugin_scope_denied", message: "Missing events:read permission." } };
        } else {
          var cleanTypes = [];
          for (var tIdx = 0; tIdx < types.length; tIdx++) {
            var evT = String(types[tIdx]);
            if (ALLOWED_EVENTS.indexOf(evT) >= 0 && cleanTypes.indexOf(evT) === -1) {
              cleanTypes.push(evT);
            }
          }
          entry.subscribedEvents = new Set(cleanTypes);
          res = { ok: true, result: { subscribed: cleanTypes } };
        }
      } else if (msg.method === "api.fetch") {
        res = await executePluginApiFetch(entry.plugin, params);
      } else if (msg.method === "api.backend") {
        res = await executePluginApiBackend(entry.plugin, params);
      } else {
        res = { ok: false, error: { code: "bad_request", message: "Unsupported method." } };
      }
      replyOnPort(entry, reqId, res);
    } finally {
      entry.pendingIds.delete(reqId);
    }
  }

  function handleWindowMessage(event) {
    if (!event || event.origin !== "null") return;
    var matchedEntry = null;
    activeFrames.forEach(function (entry) {
      if (!entry.destroyed && entry.iframe && entry.iframe.contentWindow === event.source) {
        matchedEntry = entry;
      }
    });
    if (!matchedEntry) return;

    var msg = event.data;
    if (!msg || typeof msg !== "object" || msg.v !== 1 || msg.type !== "ready") {
      if (matchedEntry.readyReceived) {
        recordViolation(matchedEntry, "window_message_after_init");
      }
      return;
    }

    if (!constantTimeEqual(String(msg.nonce || ""), matchedEntry.nonce)) {
      return; // Discard silently on nonce mismatch
    }

    if (matchedEntry.readyReceived) {
      // Second ready on same load -> discard and count violation (E-06, T-11)
      recordViolation(matchedEntry, "duplicate_ready");
      return;
    }

    matchedEntry.readyReceived = true;
    if (matchedEntry.readyTimer) {
      clearTimeout(matchedEntry.readyTimer);
      matchedEntry.readyTimer = null;
    }

    if (typeof MessageChannel === "undefined") {
      destroyFrameEntry(matchedEntry, hostText("Navegador sem suporte a MessageChannel.", "Browser does not support MessageChannel."));
      return;
    }

    var channel = new MessageChannel();
    matchedEntry.port = channel.port1;
    matchedEntry.port.onmessage = function (ev) {
      handlePortMessage(matchedEntry, ev);
    };
    if (typeof matchedEntry.port.start === "function") {
      matchedEntry.port.start();
    }

    var initCtx = {
      identity: hostIdentity(matchedEntry.plugin.perms),
      lang: hostLang(),
      theme: hostTheme(),
      point: matchedEntry.point,
      extension_id: matchedEntry.extensionId,
      data: matchedEntry.contextData || {},
      perms: Array.isArray(matchedEntry.plugin.perms) ? matchedEntry.plugin.perms.slice() : []
    };

    // Single allowed call with "*" transferring MessagePort (E-06)
    matchedEntry.iframe.contentWindow.postMessage(
      { v: 1, type: "init", ctx: initCtx },
      "*",
      [channel.port2]
    );
  }

  function ensureWindowMessageListener() {
    if (windowMessageAttached || typeof global.addEventListener !== "function") return;
    global.addEventListener("message", handleWindowMessage);
    windowMessageAttached = true;
  }

  /* --- Trusted Mode Bridge (only when isolation_effective === "trusted") --- */

  global.__wallyPluginHostBridge = {
    register: function (spec) {
      if (!spec || typeof spec.id !== "string") return;
      trustedSpecs.set(spec.id, spec);
    }
  };

  function loadTrustedEntryScript(entryUrl) {
    if (!isValidEntryUrl(entryUrl)) {
      return Promise.reject(new Error("invalid_entry_url"));
    }
    if (trustedScriptLoads.has(entryUrl)) {
      return trustedScriptLoads.get(entryUrl);
    }
    var p = new Promise(function (resolve, reject) {
      if (typeof document === "undefined") {
        reject(new Error("no_document"));
        return;
      }
      var script = document.createElement("script");
      script.src = entryUrl;
      script.async = false;
      script.onload = function () { resolve(); };
      script.onerror = function () { reject(new Error("script_load_failed")); };
      document.head.appendChild(script);
    });
    trustedScriptLoads.set(entryUrl, p);
    return p;
  }

  function buildTrustedContext(plugin, point, extId, contextData) {
    var ident = hostIdentity(plugin.perms);
    var trustedListeners = Object.create(null);
    var lang = hostLang();
    var theme = hostTheme();
    var dataObj = contextData || {};
    var identityObj = {
      user: ident.user,
      perms: ident.perms,
      canOperate: ident.can_operate
    };
    var apiFetchFn = function (path, init) {
      var opts = init && typeof init === "object" ? init : {};
      return executePluginApiFetch(plugin, {
        path: path,
        method: opts.method || "GET",
        query: opts.query,
        body: opts.body
      }).then(function (r) {
        if (r.ok) return r.result;
        throw new global.PluginError(r.error.code, r.error.message);
      });
    };
    var apiBackendFn = function (path, init) {
      var opts = init && typeof init === "object" ? init : {};
      return executePluginApiBackend(plugin, {
        path: path,
        method: opts.method || "GET",
        headers: opts.headers,
        body: opts.body
      }).then(function (r) {
        if (r.ok) return r.result;
        throw new global.PluginError(r.error.code, r.error.message);
      });
    };
    return {
      point: point,
      extensionId: extId,
      lang: lang,
      locale: lang,
      theme: theme,
      identity: identityObj,
      data: dataObj,
      context: {
        point: point,
        extensionId: extId,
        lang: lang,
        locale: lang,
        theme: theme,
        identity: identityObj,
        data: dataObj
      },
      fetch: apiFetchFn,
      api: {
        fetch: apiFetchFn,
        backend: apiBackendFn
      },
      events: {
        on: function (type, fn) {
          if (typeof fn !== "function" || ALLOWED_EVENTS.indexOf(type) === -1) return function () {};
          if (!trustedListeners[type]) trustedListeners[type] = [];
          trustedListeners[type].push(fn);
          return function () {
            var arr = trustedListeners[type];
            if (!arr) return;
            var idx = arr.indexOf(fn);
            if (idx >= 0) arr.splice(idx, 1);
          };
        },
        _listeners: trustedListeners
      },
      ui: {
        resize: function () {},
        toast: function (kind, text) {
          showPluginToast(i18nPick(plugin.title, plugin.id), kind, text);
        }
      },
      navigate: function (hash) {
        if (NAVIGATE_HASH_RE.test(String(hash || "")) && typeof location !== "undefined") {
          location.hash = hash;
        }
      }
    };
  }

  function mountSinglePluginSlot(slotEl, plugin, ext, contextData) {
    var slotKey = plugin.id + ":" + ext.point + ":" + ext.id;
    var bodyEl = slotEl.querySelector(".wph-body");
    if (!bodyEl) return;

    // Isolation MUST come from backend isolation_effective (registry.isolation)
    var effectiveIsolation = (plugin.isolation === "trusted" &&
      plugin.granted_trusted !== false &&
      (plugin.isolation_effective === undefined || plugin.isolation_effective === "trusted"))
      ? "trusted"
      : "sandboxed";

    if (effectiveIsolation === "trusted") {
      if (!isValidEntryUrl(plugin.entry_url)) {
        bodyEl.textContent = "";
        var errT = document.createElement("p");
        errT.className = "wph-error";
        errT.setAttribute("role", "alert");
        errT.textContent = hostText("entry_url do plugin rejeitada pela validação de segurança.", "Plugin entry_url rejected by security validation.");
        bodyEl.appendChild(errT);
        return;
      }

      everMountedTrusted.set(plugin.id, plugin.pkg_sha256);
      loadTrustedEntryScript(plugin.entry_url).then(function () {
        var spec = trustedSpecs.get(plugin.id);
        if (!spec || !spec.extensions || typeof spec.extensions[ext.id] !== "function") {
          bodyEl.textContent = hostText("Extensão não registrada pelo plugin trusted.", "Extension not registered by trusted plugin.");
          return;
        }
        bodyEl.textContent = "";
        var rootDiv = document.createElement("div");
        rootDiv.className = "wph-trusted-root";
        bodyEl.appendChild(rootDiv);
        var ctx = buildTrustedContext(plugin, ext.point, ext.id, contextData);
        var res = spec.extensions[ext.id](rootDiv, ctx);
        var record = { pluginId: plugin.id, pkgSha: plugin.pkg_sha256, cleanup: null, root: rootDiv, ctx: ctx };
        if (typeof res === "function") {
          record.cleanup = res;
        } else if (res && typeof res.then === "function") {
          res.then(function (fn) { if (typeof fn === "function") record.cleanup = fn; }).catch(function () {});
        }
        activeTrustedMounted.set(slotKey, record);
      }).catch(function () {
        bodyEl.textContent = hostText("Falha ao carregar script do plugin trusted.", "Failed to load trusted plugin script.");
      });
      return;
    }

    // Sandboxed iframe mode
    if (!isValidShellUrl(plugin.shell_url)) {
      bodyEl.textContent = "";
      var errS = document.createElement("p");
      errS.className = "wph-error";
      errS.setAttribute("role", "alert");
      errS.textContent = hostText("shell_url do plugin rejeitada pela validação de segurança.", "Plugin shell_url rejected by security validation.");
      bodyEl.appendChild(errS);
      return;
    }

    if (activeFrames.size >= MAX_ACTIVE_IFRAMES) {
      bodyEl.textContent = "";
      var errLim = document.createElement("p");
      errLim.className = "wph-error";
      errLim.setAttribute("role", "alert");
      errLim.textContent = hostText(
        "Limite máximo de 12 iframes simultâneos atingido.",
        "Maximum limit of 12 simultaneous plugin iframes reached."
      );
      bodyEl.appendChild(errLim);
      return;
    }

    ensureWindowMessageListener();
    var nonce = generateNonce();
    var iframe = document.createElement("iframe");
    iframe.className = "wph-iframe" + (ext.point === "home.card" ? " is-home-card" : "");
    iframe.setAttribute("sandbox", "allow-scripts");
    iframe.setAttribute("referrerpolicy", "no-referrer");
    iframe.setAttribute("allow", "");
    iframe.setAttribute("loading", "lazy");
    iframe.setAttribute("title", i18nPick(ext.title, i18nPick(plugin.title, plugin.id)));

    var entry = {
      slotKey: slotKey,
      plugin: plugin,
      point: ext.point,
      extensionId: ext.id,
      nonce: nonce,
      iframe: iframe,
      bodyEl: bodyEl,
      contextData: contextData,
      readyReceived: false,
      loadCount: 0,
      destroyed: false,
      port: null,
      readyTimer: null,
      pendingIds: new Set(),
      subscribedEvents: new Set(),
      violations: [],
      toastTimestamps: [],
      msgBucket: { tokens: 100, capacity: 100, ratePerSec: 50, lastRefill: Date.now() }
    };

    iframe.addEventListener("load", function () {
      entry.loadCount += 1;
      if (entry.loadCount > 1) {
        // Second load (iframe self-navigation) -> remove iframe immediately (E-06, T-11)
        destroyFrameEntry(
          entry,
          hostText(
            "Navegação interna do iframe bloqueada: plugin removido por segurança.",
            "Iframe navigation blocked: plugin removed for security."
          )
        );
      }
    });

    entry.readyTimer = setTimeout(function () {
      if (!entry.readyReceived && !entry.destroyed) {
        destroyFrameEntry(
          entry,
          hostText(
            "Tempo esgotado (5s) aguardando handshake do plugin.",
            "Timed out (5s) waiting for plugin handshake."
          )
        );
      }
    }, READY_TIMEOUT_MS);

    iframe.src = plugin.shell_url
      + "#n=" + encodeURIComponent(nonce)
      + "&p=" + encodeURIComponent(ext.point)
      + "&e=" + encodeURIComponent(ext.id);

    activeFrames.set(slotKey, entry);
    bodyEl.textContent = "";
    bodyEl.appendChild(iframe);
  }

  function unmountAllPluginSlots() {
    var frameList = Array.from(activeFrames.values());
    for (var i = 0; i < frameList.length; i++) {
      destroyFrameEntry(frameList[i], null);
    }
    activeTrustedMounted.forEach(function (rec) {
      if (typeof rec.cleanup === "function") {
        try { rec.cleanup(); } catch (_e) {}
      }
    });
    activeTrustedMounted.clear();
  }

  function renderPluginHostFrameHtml(plugin, ext, slotAttrKey, extraCls) {
    var pluginName = i18nPick(plugin.title, plugin.id);
    var extTitle = i18nPick(ext.title, pluginName);
    var iso = plugin.isolation === "trusted" ? "trusted" : "sandboxed";
    var health = String(plugin.health || "none").toLowerCase();
    var healthTone = health === "healthy" ? "ok" : (health === "degraded" ? "warn" : (health === "down" ? "bad" : "neutral"));
    var healthLabel = health === "none" ? "" : `<span class="wph-badge wph-badge-health is-tone-${healthTone}">${hostEsc(health)}</span>`;

    return `<section class="card wph-frame${extraCls ? " " + extraCls : ""}" data-wph-slot="${hostEsc(slotAttrKey)}" aria-label="${hostEsc(pluginName)}">
      <header class="wph-header">
        <div class="wph-header-ident">
          <strong class="wph-plugin-name">${hostEsc(pluginName)}</strong>
          ${extTitle && extTitle !== pluginName ? `<span class="wph-ext-name">${hostEsc(extTitle)}</span>` : ""}
        </div>
        <div class="wph-header-badges">
          <span class="wph-badge wph-badge-iso is-iso-${iso}">${hostEsc(iso)}</span>
          ${healthLabel}
        </div>
      </header>
      <div class="wph-body"><p class="wph-loading">${hostText("Carregando plugin…", "Loading plugin…")}</p></div>
    </section>`;
  }

  /* --- Registry Fetch & 60s Poll (Trusted Reload on Disable/Uninstall, E-09) --- */

  async function refreshPluginRegistry(force) {
    if (registryState.loading && !force) return registryState.plugins;
    registryState.loading = true;
    try {
      var res = typeof api === "function"
        ? await api("/api/v1/plugin-registry")
        : await fetch("/api/v1/plugin-registry", { credentials: "same-origin" }).then(function (r) { return r.ok ? r.json() : null; });
      var list = (res && Array.isArray(res.plugins)) ? res.plugins : [];

      // Check if any previously mounted trusted plugin was disabled/removed/changed
      if (everMountedTrusted.size > 0) {
        var shouldReload = false;
        everMountedTrusted.forEach(function (sha, id) {
          var found = list.find(function (p) { return p && p.id === id; });
          if (!found || found.isolation !== "trusted" || found.pkg_sha256 !== sha) {
            shouldReload = true;
          }
        });
        if (shouldReload && typeof location !== "undefined" && typeof location.reload === "function") {
          location.reload();
          return list;
        }
      }

      registryState.plugins = list;
      registryState.loaded = true;
      registryState.error = "";
      return list;
    } catch (err) {
      registryState.error = err && err.message ? err.message : "registry_error";
      return registryState.plugins;
    } finally {
      registryState.loading = false;
    }
  }

  function startPluginRegistrySync() {
    refreshPluginRegistry(false).then(function () {
      if (typeof render === "function") render();
    });
    if (!registryState.pollTimer && typeof setInterval === "function") {
      registryState.pollTimer = setInterval(function () {
        refreshPluginRegistry(true);
      }, REGISTRY_POLL_MS);
    }
  }

  function getRegistryPlugins() {
    return Array.isArray(registryState.plugins) ? registryState.plugins : [];
  }

  function findExtensionsByPoint(point) {
    var out = [];
    var plugins = getRegistryPlugins();
    for (var i = 0; i < plugins.length; i++) {
      var p = plugins[i];
      if (!p || !Array.isArray(p.extensions)) continue;
      for (var j = 0; j < p.extensions.length; j++) {
        var ext = p.extensions[j];
        if (ext && ext.point === point) {
          out.push({ plugin: p, ext: ext });
        }
      }
    }
    return out;
  }

  /* --- Extension Point Helpers for app.js --- */

  function parsePluginPageRoute() {
    var p = typeof pathOf === "function" ? pathOf() : "";
    var qIdx = p.indexOf("?");
    var pathOnly = qIdx >= 0 ? p.slice(0, qIdx) : p;
    var queryStr = qIdx >= 0 ? p.slice(qIdx + 1) : "";
    var m = pathOnly.match(/^\/x\/([a-z][a-z0-9-]{1,39})(?:(\/.*))?$/);
    if (!m) return null;
    var query = {};
    if (queryStr) {
      try {
        var sp = new URLSearchParams(queryStr);
        sp.forEach(function (v, k) { query[k] = v; });
      } catch (_e) {}
    }
    return { pluginId: m[1], subPath: m[2] || "/", query: query };
  }

  function pluginSidebarLinksHtml() {
    var items = findExtensionsByPoint("page").filter(function (pair) {
      return Boolean(pair.plugin && pair.plugin.pin_to_menu === true && pair.ext && pair.ext.menu !== false);
    });
    if (!items.length) return "";
    var active = parsePluginPageRoute();
    return items.map(function (pair) {
      var sub = pair.ext.path && pair.ext.path !== "/" ? pair.ext.path : "";
      var href = "#/x/" + encodeURIComponent(pair.plugin.id) + sub;
      var isCurrent = Boolean(active && active.pluginId === pair.plugin.id);
      var label = i18nPick(pair.ext.title, i18nPick(pair.plugin.title, pair.plugin.id));
      return `<a class="nav-sub-plugin" href="${hostEsc(href)}" data-focus-id="nav-x-${hostEsc(pair.plugin.id)}-${hostEsc(pair.ext.id)}"${isCurrent ? ' aria-current="page"' : ""}><span class="nav-sub-dot" aria-hidden="true"></span><span>${hostEsc(label)}</span></a>`;
    }).join("");
  }

  var pendingSlotContexts = new Map();

  function pluginPageView() {
    var parsed = parsePluginPageRoute();
    if (!parsed) {
      return typeof shell === "function"
        ? shell(hostText("Plugin não encontrado", "Plugin not found"), "", `<p class="banner" role="alert">${hostText("Rota de plugin inválida.", "Invalid plugin route.")}</p>`)
        : "";
    }
    var plugin = getRegistryPlugins().find(function (p) { return p.id === parsed.pluginId; });
    if (!plugin) {
      var msg = registryState.loaded
        ? hostText(`Plugin "${parsed.pluginId}" não está habilitado ou não foi encontrado.`, `Plugin "${parsed.pluginId}" is not enabled or was not found.`)
        : hostText("Carregando registro de plugins…", "Loading plugin registry…");
      return typeof shell === "function"
        ? shell(hostText("Plugin", "Plugin"), parsed.pluginId, `<section class="card"><p class="empty">${hostEsc(msg)}</p></section>`, `<a class="secondary button" href="#/plugins">${hostText("Voltar para Plugins", "Back to Plugins")}</a>`, { eyebrow: "PLUGIN SDK" })
        : "";
    }
    var pageExt = (plugin.extensions || []).find(function (e) {
      if (e.point !== "page") return false;
      var extPath = e.path || "/";
      return parsed.subPath === extPath || parsed.subPath.indexOf(extPath === "/" ? "/" : extPath + "/") === 0;
    }) || (plugin.extensions || []).find(function (e) { return e.point === "page"; });

    if (!pageExt) {
      return typeof shell === "function"
        ? shell(i18nPick(plugin.title, plugin.id), "", `<section class="card"><p class="empty">${hostText("Este plugin não expõe página própria.", "This plugin does not expose a page.")}</p></section>`, "", { eyebrow: "PLUGIN SDK" })
        : "";
    }

    var slotKey = "page:" + plugin.id + ":" + pageExt.id;
    pendingSlotContexts.set(slotKey, {
      plugin: plugin,
      ext: pageExt,
      data: { route: { path: parsed.subPath, query: parsed.query } }
    });

    var body = renderPluginHostFrameHtml(plugin, pageExt, slotKey, "wph-page-frame");
    return typeof shell === "function"
      ? shell(
        i18nPick(pageExt.title, i18nPick(plugin.title, plugin.id)),
        hostText(`Extensão do plugin ${plugin.id} v${plugin.version}`, `Extension from plugin ${plugin.id} v${plugin.version}`),
        body,
        `<a class="quiet" href="#/plugins">${hostText("Gerenciar plugins", "Manage plugins")}</a>`,
        { eyebrow: hostText("PLUGIN SDK · PÁGINA", "PLUGIN SDK · PAGE"), eyebrowTone: "elixir" }
      )
      : body;
  }

  function computeHomeSummary() {
    var pipes = (typeof state !== "undefined" && Array.isArray(state.pipelines)) ? state.pipelines : [];
    var runs = typeof viewRuns === "function" ? viewRuns() : [];
    var cutoff = Date.now() - 24 * 60 * 60 * 1000;
    var runs24h = 0;
    var failed24h = 0;
    var running = 0;
    var waitingApproval = 0;
    for (var i = 0; i < runs.length; i++) {
      var r = runs[i];
      if (!r) continue;
      if (r.status === "running") running += 1;
      if (r.status === "waiting_approval") waitingApproval += 1;
      var ts = r.inserted_at ? Date.parse(r.inserted_at) : 0;
      if (Number.isFinite(ts) && ts >= cutoff) {
        runs24h += 1;
        if (r.status === "failed") failed24h += 1;
      }
    }
    return {
      pipelines_total: pipes.length,
      runs_24h: runs24h,
      failed_24h: failed24h,
      running: running,
      waiting_approval: waitingApproval,
      generated_at: new Date().toISOString()
    };
  }

  function pluginHomeCardsSlotHtml() {
    var cards = findExtensionsByPoint("home.card");
    if (!cards.length) return "";
    var summary = computeHomeSummary();
    var html = cards.map(function (pair) {
      var size = ["sm", "md", "lg"].indexOf(pair.ext.size) >= 0 ? pair.ext.size : "md";
      var slotKey = "home:" + pair.plugin.id + ":" + pair.ext.id;
      pendingSlotContexts.set(slotKey, {
        plugin: pair.plugin,
        ext: pair.ext,
        data: { summary: summary }
      });
      return renderPluginHostFrameHtml(pair.plugin, pair.ext, slotKey, "wph-home-card wph-size-" + size);
    }).join("");
    return `<section class="wph-home-grid" aria-label="${hostText("Cards de plugins", "Plugin cards")}">${html}</section>`;
  }

  function activePipelineTabParam() {
    var p = typeof pathOf === "function" ? pathOf() : "";
    var qIdx = p.indexOf("?");
    if (qIdx === -1) return "";
    try {
      return String(new URLSearchParams(p.slice(qIdx + 1)).get("tab") || "").trim();
    } catch (_e) {
      return "";
    }
  }

  function publicPipelineSnapshot(pipelineId) {
    var pipes = (typeof state !== "undefined" && Array.isArray(state.pipelines)) ? state.pipelines : [];
    var p = pipes.find(function (item) { return item && item.id === pipelineId; });
    if (!p) return null;
    var last = typeof latestRun === "function" ? latestRun(p.id) : null;
    return {
      id: p.id,
      name: p.name || p.id,
      description: p.description || "",
      tags: Array.isArray(p.tags) ? p.tags.slice() : [],
      origin: p.origin || "local",
      last_run: last ? { id: last.id, status: last.status, inserted_at: last.inserted_at } : null
    };
  }

  function pluginPipelineTabsHtml(pipelineId) {
    if (!pipelineId) return { barHtml: "", activeTabHtml: "" };
    var snapshot = publicPipelineSnapshot(pipelineId);
    if (!snapshot) return { barHtml: "", activeTabHtml: "" };
    var tabs = findExtensionsByPoint("pipeline.tab");
    if (!tabs.length) return { barHtml: "", activeTabHtml: "" };

    var currentTab = activePipelineTabParam();
    var baseHref = "#/pipelines/" + encodeURIComponent(pipelineId);
    var activePair = null;

    var chips = `<a class="chip" href="${baseHref}" aria-current="${!currentTab ? "page" : "false"}">${hostText("Pipeline", "Pipeline")}</a>`
      + tabs.map(function (pair) {
        var tabKey = "x-" + pair.plugin.id + "-" + pair.ext.id;
        var isSel = currentTab === tabKey;
        if (isSel) activePair = pair;
        var label = i18nPick(pair.ext.title, i18nPick(pair.plugin.title, pair.plugin.id));
        return `<a class="chip" href="${baseHref}?tab=${encodeURIComponent(tabKey)}" aria-current="${isSel ? "page" : "false"}">${hostEsc(label)}</a>`;
      }).join("");

    var barHtml = `<nav class="chips wph-pipe-tabs" aria-label="${hostText("Abas da pipeline", "Pipeline tabs")}">${chips}</nav>`;
    var activeTabHtml = "";
    if (activePair) {
      var slotKey = "pipe:" + pipelineId + ":" + activePair.plugin.id + ":" + activePair.ext.id;
      pendingSlotContexts.set(slotKey, {
        plugin: activePair.plugin,
        ext: activePair.ext,
        data: { pipeline: snapshot }
      });
      activeTabHtml = renderPluginHostFrameHtml(activePair.plugin, activePair.ext, slotKey, "wph-pipe-frame");
    }
    return { barHtml: barHtml, activeTabHtml: activeTabHtml };
  }

  function pluginRunPanelsSlotHtml(run) {
    if (!run || !run.id) return "";
    var panels = findExtensionsByPoint("run.panel").filter(function (pair) {
      var ws = pair.ext.when_status;
      if (!Array.isArray(ws) || ws.length === 0) return true;
      return ws.indexOf(run.status) >= 0;
    });
    if (!panels.length) return "";

    var allJobs = (typeof state !== "undefined" && Array.isArray(state.jobs))
      ? state.jobs.filter(function (j) { return j && (j.trigger_id === run.id || j.run_id === run.id); })
      : [];

    var html = panels.map(function (pair) {
      var canReadLogs = Array.isArray(pair.plugin.perms) && pair.plugin.perms.indexOf("runs:logs:read") >= 0;
      var safeJobs = allJobs.map(function (j) {
        var copy = {
          id: j.id,
          step_key: j.step_key,
          status: j.status,
          started_at: j.started_at || null,
          finished_at: j.finished_at || null,
          exit_code: j.exit_code != null ? j.exit_code : null
        };
        if (canReadLogs && typeof j.log === "string") {
          copy.log = j.log;
        }
        return copy;
      });
      var safeRun = {
        id: run.id,
        pipeline_id: run.pipeline_id,
        pipeline_name: run.pipeline_name || "",
        status: run.status,
        kind: run.kind || "manual",
        inserted_at: run.inserted_at || null
      };
      var slotKey = "run:" + run.id + ":" + pair.plugin.id + ":" + pair.ext.id;
      pendingSlotContexts.set(slotKey, {
        plugin: pair.plugin,
        ext: pair.ext,
        data: { run: safeRun, jobs: safeJobs }
      });
      return renderPluginHostFrameHtml(pair.plugin, pair.ext, slotKey, "wph-run-panel");
    }).join("");

    return `<div class="wph-run-panels">${html}</div>`;
  }

  function mountPluginSlots() {
    unmountAllPluginSlots();
    if (typeof document === "undefined") return;
    var nodes = document.querySelectorAll("[data-wph-slot]");
    for (var i = 0; i < nodes.length; i++) {
      var node = nodes[i];
      var key = node.getAttribute("data-wph-slot");
      var ctxInfo = pendingSlotContexts.get(key);
      if (!ctxInfo) continue;
      mountSinglePluginSlot(node, ctxInfo.plugin, ctxInfo.ext, ctxInfo.data);
    }
    pendingSlotContexts.clear();
  }

  function translateSseToPluginEvent(eventName, payload) {
    if (!payload || typeof payload !== "object") return null;
    if (eventName === "job_log" || eventName === "job_updated") return null;
    if (eventName === "pipeline_updated") {
      return {
        name: "pipeline_updated",
        data: {
          pipeline_id: String(payload.id || payload.pipeline_id || ""),
          pipeline_name: String(payload.name || payload.pipeline_name || "")
        }
      };
    }
    if (eventName === "run_updated" || ALLOWED_EVENTS.indexOf(eventName) >= 0) {
      var st = String(payload.status || "");
      var mapped = eventName;
      if (eventName === "run_updated") {
        if (st === "queued") mapped = "run_created";
        else if (st === "running") mapped = "run_started";
        else if (st === "waiting_approval") mapped = "approval_pending";
        else if (st === "succeeded" || st === "failed" || st === "cancelled") mapped = "run_finished";
        else return null;
      }
      return {
        name: mapped,
        data: {
          pipeline_id: String(payload.pipeline_id || ""),
          pipeline_name: String(payload.pipeline_name || ""),
          run_id: String(payload.id || payload.run_id || ""),
          status: st,
          revision: payload.revision ? String(payload.revision) : "",
          duration_ms: typeof payload.duration_ms === "number" ? payload.duration_ms : null
        }
      };
    }
    return null;
  }

  function forwardSseToPlugins(eventName, payload) {
    var ev = translateSseToPluginEvent(eventName, payload);
    if (!ev) return;
    activeFrames.forEach(function (entry) {
      if (entry.destroyed || !entry.port || !entry.subscribedEvents.has(ev.name)) return;
      try {
        entry.port.postMessage({ v: 1, type: "event", name: ev.name, data: ev.data });
      } catch (_e) {}
    });
    activeTrustedMounted.forEach(function (rec) {
      var map = rec && rec.ctx && rec.ctx.events && rec.ctx.events._listeners;
      if (!map || !Array.isArray(map[ev.name])) return;
      map[ev.name].forEach(function (fn) {
        try { fn(ev.data); } catch (_e) {}
      });
    });
  }

  // Expose global hooks for app.js & Node VM verification
  global.refreshPluginRegistry = refreshPluginRegistry;
  global.startPluginRegistrySync = startPluginRegistrySync;
  global.getRegistryPlugins = getRegistryPlugins;
  global.pluginSidebarLinksHtml = pluginSidebarLinksHtml;
  global.pluginPageView = pluginPageView;
  global.pluginHomeCardsSlotHtml = pluginHomeCardsSlotHtml;
  global.pluginPipelineTabsHtml = pluginPipelineTabsHtml;
  global.pluginRunPanelsSlotHtml = pluginRunPanelsSlotHtml;
  global.mountPluginSlots = mountPluginSlots;
  global.unmountAllPluginSlots = unmountAllPluginSlots;
  global.forwardSseToPlugins = forwardSseToPlugins;
  global.WallyPluginHost = Object.freeze({
    isValidEntryUrl: isValidEntryUrl,
    isValidShellUrl: isValidShellUrl,
    validateAndClonePureJson: validateAndClonePureJson,
    checkApiFetchPermission: checkApiFetchPermission,
    validateTriggerBody: validateTriggerBody,
    mountSinglePluginSlot: mountSinglePluginSlot,
    unmountAllPluginSlots: unmountAllPluginSlots,
    handleWindowMessage: handleWindowMessage,
    handlePortMessage: handlePortMessage,
    getActiveFrames: function () { return activeFrames; },
    setRegistryPluginsForTest: function (list) {
      registryState.plugins = Array.isArray(list) ? list : [];
      registryState.loaded = true;
    },
    MAX_ACTIVE_IFRAMES: MAX_ACTIVE_IFRAMES
  });
})(typeof window !== "undefined" ? window : globalThis);
