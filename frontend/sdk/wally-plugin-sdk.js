/* ==========================================================================
   Wally West Plugin SDK v1 — Script Clássico (IIFE, sem módulos ES)
   Expõe window.WallyPluginSDK = { version: "1", definePlugin, PluginError }.
   - Modo sandboxed (iframe allow-scripts, origin null): handshake único via
     MessageChannel (ready -> init + MessagePort); ignora message em window
     após init; toda comunicação trafega exclusivamente pela porta.
   - Modo trusted (mesma página): registra spec no host bridge e recebe a
     mesma assinatura de ctx sobre fetch same-origin com X-Wally-Plugin-Id.
   - Zero eval/new Function, zero atributos inline de estilo, zero innerHTML inseguro.
   ========================================================================== */
(function (global) {
  "use strict";

  var SDK_VERSION = "1";
  var SCRIPT_ORIGIN = "";
  try {
    if (typeof document !== "undefined" && document.currentScript && document.currentScript.src) {
      var parsedScriptUrl = new URL(document.currentScript.src, (typeof location !== "undefined" && location.href) || "http://localhost/");
      if (parsedScriptUrl.origin && parsedScriptUrl.origin !== "null" && /^https?:$/i.test(parsedScriptUrl.protocol)) {
        SCRIPT_ORIGIN = parsedScriptUrl.origin;
      }
    }
  } catch (_err) {
    SCRIPT_ORIGIN = "";
  }

  function PluginError(code, message) {
    var err = new Error(message ? String(message) : String(code || "plugin_error"));
    err.name = "PluginError";
    err.code = String(code || "plugin_error");
    if (Object.setPrototypeOf) {
      Object.setPrototypeOf(err, PluginError.prototype);
    }
    return err;
  }
  PluginError.prototype = Object.create(Error.prototype);
  PluginError.prototype.constructor = PluginError;

  var sandboxRegistered = false;
  var sandboxSpec = null;
  var sandboxPort = null;
  var sandboxInitialized = false;
  var sandboxCleanup = null;
  var reqCounter = 0;
  var pendingRequests = Object.create(null);
  var eventListeners = Object.create(null);

  function parseSandboxFragment() {
    var hash = (typeof location !== "undefined" && typeof location.hash === "string") ? location.hash : "";
    if (!hash || hash.charAt(0) !== "#") return null;
    var raw = hash.slice(1);
    if (!raw) return null;
    var out = Object.create(null);
    var parts = raw.split("&");
    for (var i = 0; i < parts.length; i++) {
      var part = parts[i];
      if (!part) continue;
      var eq = part.indexOf("=");
      var key = eq === -1 ? part : part.slice(0, eq);
      var val = eq === -1 ? "" : part.slice(eq + 1);
      try {
        out[decodeURIComponent(key)] = decodeURIComponent(val);
      } catch (_e) {
        out[key] = val;
      }
    }
    if (!out.n || !out.p || !out.e) return null;
    return { nonce: String(out.n), point: String(out.p), extId: String(out.e) };
  }

  function isSandboxEnvironment() {
    if (global.__wallyPluginHostBridge && typeof global.__wallyPluginHostBridge.register === "function") {
      return false;
    }
    var frag = parseSandboxFragment();
    return Boolean(frag && global.parent && global.parent !== global);
  }

  function sendPortRequest(method, params) {
    if (!sandboxPort) {
      return Promise.reject(new PluginError("not_connected", "Plugin port is not connected."));
    }
    reqCounter += 1;
    var id = "r" + String(reqCounter) + "_" + String(Date.now());
    return new Promise(function (resolve, reject) {
      pendingRequests[id] = { resolve: resolve, reject: reject };
      try {
        sandboxPort.postMessage({
          v: 1,
          id: id,
          type: "request",
          method: method,
          params: params || {}
        });
      } catch (err) {
        delete pendingRequests[id];
        reject(new PluginError("post_failed", err && err.message ? err.message : "Failed to send message."));
      }
    });
  }

  function syncSubscribedEvents() {
    var types = Object.keys(eventListeners).filter(function (k) {
      return Array.isArray(eventListeners[k]) && eventListeners[k].length > 0;
    });
    sendPortRequest("events.subscribe", { types: types }).catch(function () {
      // Subscription errors are surfaced only if plugin explicitly inspects events
    });
  }

  function buildSandboxContext(initCtx) {
    var raw = initCtx && typeof initCtx === "object" ? initCtx : {};
    var identityRaw = raw.identity && typeof raw.identity === "object" ? raw.identity : {};
    var userRaw = identityRaw.user && typeof identityRaw.user === "object" ? identityRaw.user : {};
    var perms = Array.isArray(raw.perms)
      ? raw.perms.slice()
      : (Array.isArray(identityRaw.perms) ? identityRaw.perms.slice() : []);

    var lang = raw.lang === "en" ? "en" : "pt-BR";
    var theme = raw.theme === "dark" ? "dark" : "light";
    var point = String(raw.point || "");
    var extensionId = String(raw.extension_id || raw.extensionId || "");
    var identityObj = {
      user: {
        id: String(userRaw.id || ""),
        name: String(userRaw.name || "")
      },
      perms: perms,
      canOperate: Boolean(identityRaw.can_operate || identityRaw.canOperate)
    };
    var dataObj = raw.data && typeof raw.data === "object" ? raw.data : {};
    var apiFetchFn = function (path, init) {
      var opts = init && typeof init === "object" ? init : {};
      var params = { path: String(path || "") };
      if (opts.method) params.method = String(opts.method).toUpperCase();
      if (opts.query && typeof opts.query === "object") params.query = opts.query;
      if (opts.body !== undefined) params.body = opts.body;
      return sendPortRequest("api.fetch", params);
    };
    var apiBackendFn = function (path, init) {
      var opts = init && typeof init === "object" ? init : {};
      var params = { path: String(path || "") };
      if (opts.method) params.method = String(opts.method).toUpperCase();
      if (opts.headers && typeof opts.headers === "object") params.headers = opts.headers;
      if (opts.body !== undefined) params.body = opts.body;
      return sendPortRequest("api.backend", params);
    };

    var ctx = {
      point: point,
      extensionId: extensionId,
      lang: lang,
      locale: lang,
      theme: theme,
      identity: identityObj,
      data: dataObj,
      context: {
        point: point,
        extensionId: extensionId,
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
          var evType = String(type || "");
          if (typeof fn !== "function" || !evType) {
            return function () {};
          }
          if (!eventListeners[evType]) eventListeners[evType] = [];
          eventListeners[evType].push(fn);
          syncSubscribedEvents();
          return function () {
            var list = eventListeners[evType];
            if (!list) return;
            var idx = list.indexOf(fn);
            if (idx >= 0) list.splice(idx, 1);
            if (list.length === 0) delete eventListeners[evType];
            syncSubscribedEvents();
          };
        }
      },
      ui: {
        resize: function (heightPx) {
          var h = Math.round(Number(heightPx) || 0);
          sendPortRequest("ui.resize", { height: h }).catch(function () {});
        },
        toast: function (kind, text) {
          sendPortRequest("ui.toast", {
            kind: String(kind || "info"),
            text: String(text || "").slice(0, 200)
          }).catch(function () {});
        }
      },
      navigate: function (hash) {
        sendPortRequest("navigate", { hash: String(hash || "") }).catch(function () {});
      }
    };
    return ctx;
  }

  function applyThemeAndLang(theme, lang) {
    if (typeof document === "undefined" || !document.documentElement) return;
    document.documentElement.setAttribute("data-theme", theme === "dark" ? "dark" : "light");
    document.documentElement.setAttribute("lang", lang === "en" ? "en" : "pt-BR");
  }

  function runCleanup() {
    if (typeof sandboxCleanup === "function") {
      try {
        sandboxCleanup();
      } catch (_err) {
        // Ignore plugin cleanup errors
      }
      sandboxCleanup = null;
    }
  }

  function handlePortMessage(event) {
    var msg = event && event.data;
    if (!msg || typeof msg !== "object" || msg.v !== 1) return;

    if (typeof msg.id === "string" && Object.prototype.hasOwnProperty.call(pendingRequests, msg.id)) {
      var entry = pendingRequests[msg.id];
      delete pendingRequests[msg.id];
      if (msg.ok === true) {
        entry.resolve(msg.result);
      } else {
        var errObj = msg.error && typeof msg.error === "object" ? msg.error : {};
        entry.reject(new PluginError(errObj.code || "request_failed", errObj.message || "Request failed."));
      }
      return;
    }

    if (msg.type === "event" && typeof msg.name === "string") {
      if (msg.name === "host:unmount") {
        runCleanup();
        return;
      }
      if (msg.name === "host:theme" && msg.data && typeof msg.data === "object") {
        applyThemeAndLang(msg.data.theme, msg.data.lang);
        return;
      }
      var listeners = eventListeners[msg.name];
      if (Array.isArray(listeners) && listeners.length > 0) {
        var copy = listeners.slice();
        for (var i = 0; i < copy.length; i++) {
          try {
            copy[i](msg.data);
          } catch (_e) {
            // Isolate listener errors
          }
        }
      }
    }
  }

  function startSandboxHandshake(spec) {
    var frag = parseSandboxFragment();
    if (!frag) return;

    function onWindowMessage(event) {
      if (sandboxInitialized) return;
      if (event.source !== global.parent) return;
      var msg = event.data;
      if (!msg || typeof msg !== "object" || msg.v !== 1 || msg.type !== "init") return;
      var ports = event.ports;
      if (!ports || !ports.length || !ports[0]) return;

      sandboxInitialized = true;
      // After init, ignore any message on window (E-06)
      if (typeof global.removeEventListener === "function") {
        global.removeEventListener("message", onWindowMessage);
      }

      sandboxPort = ports[0];
      sandboxPort.onmessage = handlePortMessage;
      if (typeof sandboxPort.start === "function") {
        sandboxPort.start();
      }

      var ctx = buildSandboxContext(msg.ctx);
      applyThemeAndLang(ctx.theme, ctx.lang);

      var extId = ctx.extensionId || frag.extId;
      var renderer = spec.extensions && Object.prototype.hasOwnProperty.call(spec.extensions, extId)
        ? spec.extensions[extId]
        : null;

      if (typeof renderer !== "function") return;
      var root = (typeof document !== "undefined" && document.body) ? document.body : null;
      if (!root) return;

      try {
        var res = renderer(root, ctx);
        if (typeof res === "function") {
          sandboxCleanup = res;
        } else if (res && typeof res.then === "function") {
          res.then(function (cleanupFn) {
            if (typeof cleanupFn === "function") sandboxCleanup = cleanupFn;
          }).catch(function () {});
        }
      } catch (_renderErr) {
        sendPortRequest("ui.toast", {
          kind: "error",
          text: "Plugin render error."
        }).catch(function () {});
      }
    }

    if (typeof global.addEventListener === "function") {
      global.addEventListener("message", onWindowMessage);
    }

    var targetOrigin = SCRIPT_ORIGIN || "*";
    global.parent.postMessage({
      v: 1,
      type: "ready",
      nonce: frag.nonce
    }, targetOrigin);
  }

  function definePlugin(spec) {
    if (!spec || typeof spec !== "object") {
      throw new PluginError("invalid_spec", "definePlugin requires an object.");
    }
    var id = String(spec.id || "").trim();
    if (!id) {
      throw new PluginError("invalid_spec", "Plugin spec requires a non-empty id.");
    }
    if (!spec.extensions || typeof spec.extensions !== "object") {
      throw new PluginError("invalid_spec", "Plugin spec requires an extensions map.");
    }

    if (!isSandboxEnvironment()) {
      if (global.__wallyPluginHostBridge && typeof global.__wallyPluginHostBridge.register === "function") {
        global.__wallyPluginHostBridge.register({ id: id, extensions: spec.extensions });
      }
      return;
    }

    if (sandboxRegistered) {
      throw new PluginError("already_defined", "definePlugin must be called exactly once.");
    }
    sandboxRegistered = true;
    sandboxSpec = { id: id, extensions: spec.extensions };
    startSandboxHandshake(sandboxSpec);
  }

  global.PluginError = PluginError;
  global.WallyPluginSDK = Object.freeze({
    version: SDK_VERSION,
    definePlugin: definePlugin,
    PluginError: PluginError
  });
})(typeof window !== "undefined" ? window : globalThis);
