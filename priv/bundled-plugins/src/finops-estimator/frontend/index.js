(function () {
  "use strict";

  var TARIFF_PROFILES = [
    { key: "standard_linux", ratePerMin: 0.008, label: "Standard Linux $0.008/min" },
    { key: "compute_x64", ratePerMin: 0.016, label: "Compute x64 $0.016/min" },
    { key: "gpu_runner", ratePerMin: 0.085, label: "GPU Runner $0.085/min" }
  ];

  var I18N = {
    "pt-BR": {
      pageTitle: "Custos de CI & Consumo de Runners",
      pageSub: "Estimativa Camada 1 (Zero-Daemon) a partir dos minutos consumidos pelas execuções de CI/CD.",
      pipeTitle: "Custos Estimados da Pipeline",
      pipeSub: "Consumo de minutos e custo estimado por execução desta pipeline.",
      runTitle: "Custo Estimado da Execução",
      runSub: "Distribuição de minutos e custo estimado por step desta run.",
      tariffLabel: "Perfil tarifário:",
      refresh: "Atualizar",
      loading: "Calculando minutos e custos de execução…",
      empty: "Nenhuma execução contabilizada ainda.",
      errLoad: "Falha ao consultar execuções e pipelines.",
      kpiTotalCost: "Custo Total Estimado",
      kpiMinutes: "Minutos Consumidos",
      kpiRuns: "Runs Contabilizadas",
      kpiFailedCost: "Custo em Falhas",
      kpiSteps: "Steps Contabilizados",
      kpiRate: "Tarifa Aplicada",
      tablePipelines: "Consumo por Pipeline",
      tableRuns: "Execuções Recentes",
      tableSteps: "Detalhamento por Step",
      colPipeline: "Pipeline",
      colRun: "Execução",
      colStep: "Step",
      colStatus: "Status",
      colRuns: "Runs",
      colMinutes: "Minutos",
      colShare: "Proporção",
      colCost: "Custo (USD)",
      minUnit: "min",
      openPage: "Abrir painel FinOps →",
      zeroDaemonTag: "Camada 1 · Zero-Daemon"
    },
    en: {
      pageTitle: "CI Costs & Runner Consumption",
      pageSub: "Layer 1 (Zero-Daemon) cost estimation computed directly from CI/CD run minutes.",
      pipeTitle: "Estimated Pipeline Costs",
      pipeSub: "Consumed minutes and estimated cost per run for this pipeline.",
      runTitle: "Estimated Run Cost",
      runSub: "Step-level minute distribution and estimated cost for this run.",
      tariffLabel: "Rate profile:",
      refresh: "Refresh",
      loading: "Computing runner minutes and estimated costs…",
      empty: "No runs recorded yet.",
      errLoad: "Failed to query runs and pipelines.",
      kpiTotalCost: "Estimated Total Cost",
      kpiMinutes: "Consumed Minutes",
      kpiRuns: "Counted Runs",
      kpiFailedCost: "Failed Runs Cost",
      kpiSteps: "Counted Steps",
      kpiRate: "Active Rate",
      tablePipelines: "Consumption by Pipeline",
      tableRuns: "Recent Runs",
      tableSteps: "Breakdown by Step",
      colPipeline: "Pipeline",
      colRun: "Run",
      colStep: "Step",
      colStatus: "Status",
      colRuns: "Runs",
      colMinutes: "Minutes",
      colShare: "Share",
      colCost: "Cost (USD)",
      minUnit: "min",
      openPage: "Open FinOps Page →",
      zeroDaemonTag: "Layer 1 · Zero-Daemon"
    }
  };

  var selectedProfileKey = "standard_linux";

  function getActiveProfile() {
    for (var i = 0; i < TARIFF_PROFILES.length; i += 1) {
      if (TARIFF_PROFILES[i].key === selectedProfileKey) return TARIFF_PROFILES[i];
    }
    return TARIFF_PROFILES[0];
  }

  function pickLocale(ctx) {
    var raw = (ctx && ctx.context && ctx.context.locale) || (ctx && (ctx.locale || ctx.lang)) || "pt-BR";
    return raw === "en" ? "en" : "pt-BR";
  }

  function getFetch(ctx) {
    if (ctx && ctx.api && typeof ctx.api.fetch === "function") return ctx.api.fetch;
    if (ctx && typeof ctx.fetch === "function") return ctx.fetch;
    return null;
  }

  function getCtxData(ctx) {
    if (ctx && ctx.context && ctx.context.data && typeof ctx.context.data === "object") {
      return ctx.context.data;
    }
    return (ctx && ctx.data && typeof ctx.data === "object") ? ctx.data : {};
  }

  function el(tag, className, text) {
    var node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined && text !== null) node.textContent = String(text);
    return node;
  }

  function clearNode(node) {
    while (node.firstChild) node.removeChild(node.firstChild);
  }

  function widthClass(pct) {
    var clamped = Math.max(0, Math.min(100, Number(pct) || 0));
    var snapped = Math.round(clamped / 5) * 5;
    if (clamped > 0 && snapped === 0) snapped = 5;
    return "fe-w-" + String(snapped);
  }

  function minutesFromMs(ms) {
    var n = Number(ms);
    if (!isFinite(n) || n <= 0) return 0;
    return n / 60000;
  }

  function formatMinutes(mins) {
    var n = Number(mins);
    if (!isFinite(n) || n <= 0) return "0.00";
    return n < 10 ? n.toFixed(2) : n.toFixed(1);
  }

  function formatUsd(usd) {
    var n = Number(usd);
    if (!isFinite(n) || n <= 0) return "$0.0000";
    return "$" + (n >= 10 ? n.toFixed(2) : n.toFixed(4));
  }

  function buildTariffSelect(t, selectId, onChange) {
    var wrap = el("label", "fe-rate-label");
    wrap.setAttribute("for", selectId);
    wrap.appendChild(el("span", "", t.tariffLabel));
    var sel = el("select", "fe-select");
    sel.id = selectId;
    var active = getActiveProfile();
    for (var i = 0; i < TARIFF_PROFILES.length; i += 1) {
      var p = TARIFF_PROFILES[i];
      var opt = el("option", "", p.label);
      opt.value = p.key;
      if (p.key === active.key) opt.selected = true;
      sel.appendChild(opt);
    }
    sel.addEventListener("change", function () {
      selectedProfileKey = sel.value;
      onChange();
    });
    wrap.appendChild(sel);
    return wrap;
  }

  function buildKpi(label, val, meta) {
    var card = el("div", "fe-kpi");
    card.appendChild(el("span", "fe-kpi-label", label));
    card.appendChild(el("strong", "fe-kpi-val wp-num", val));
    if (meta) card.appendChild(el("span", "fe-kpi-meta", meta));
    return card;
  }

  function notifyResize(ctx, root, isHome) {
    if (!ctx || !ctx.ui || typeof ctx.ui.resize !== "function") return;
    var h = (root && root.scrollHeight) ? root.scrollHeight + 26 : (isHome ? 260 : 420);
    ctx.ui.resize(Math.max(160, Math.min(isHome ? 360 : 1800, h)));
  }

  function aggregatePipelines(runs, pipelines) {
    var nameMap = Object.create(null);
    for (var p = 0; p < pipelines.length; p += 1) {
      var pipe = pipelines[p];
      if (pipe && pipe.id) nameMap[String(pipe.id)] = String(pipe.name || pipe.id);
    }

    var byPipe = Object.create(null);
    var totalMs = 0;
    var failedMs = 0;
    var countedRuns = 0;

    for (var i = 0; i < runs.length; i += 1) {
      var r = runs[i];
      if (!r) continue;
      var pid = String(r.pipeline_id || "unknown");
      var dur = typeof r.duration_ms === "number" && r.duration_ms > 0 ? r.duration_ms : 0;
      countedRuns += 1;
      totalMs += dur;
      if (String(r.status || "").toLowerCase() === "failed") failedMs += dur;

      if (!byPipe[pid]) {
        byPipe[pid] = {
          pipeline_id: pid,
          pipeline_name: nameMap[pid] || String(r.pipeline_name || pid),
          runs: 0,
          duration_ms: 0
        };
      }
      byPipe[pid].runs += 1;
      byPipe[pid].duration_ms += dur;
    }

    var list = Object.keys(byPipe).map(function (k) { return byPipe[k]; });
    list.sort(function (a, b) { return b.duration_ms - a.duration_ms; });

    return {
      totalMs: totalMs,
      failedMs: failedMs,
      countedRuns: countedRuns,
      pipelines: list
    };
  }

  function mountPageOrPipeline(root, ctx, mode) {
    var disposed = false;
    var isHome = mode === "home";
    var isPipe = mode === "pipeline";
    var locale = pickLocale(ctx);
    var t = I18N[locale] || I18N.en;
    var fetchApi = getFetch(ctx);
    var ctxData = getCtxData(ctx);
    var pipeId = (isPipe && ctxData && ctxData.pipeline && ctxData.pipeline.id)
      ? String(ctxData.pipeline.id)
      : "";

    var state = {
      loading: true,
      error: "",
      runs: [],
      pipelines: []
    };

    function renderView() {
      if (disposed) return;
      clearNode(root);
      var profile = getActiveProfile();
      var wrap = el("div", "fe-root" + (isHome ? " fe-root-compact" : ""));

      var head = el("div", "fe-head");
      if (!isHome) {
        var copy = el("div", "fe-head-copy");
        copy.appendChild(el("h3", "fe-title", isPipe ? t.pipeTitle : t.pageTitle));
        copy.appendChild(el("p", "fe-sub", isPipe ? t.pipeSub : t.pageSub));
        head.appendChild(copy);
      }

      var toolbar = el("div", "fe-toolbar");
      toolbar.appendChild(buildTariffSelect(t, "fe-rate-" + mode, renderView));
      if (!isHome) {
        var refBtn = el("button", "wp-btn", t.refresh);
        refBtn.type = "button";
        refBtn.disabled = state.loading;
        refBtn.addEventListener("click", loadData);
        toolbar.appendChild(refBtn);
      }
      head.appendChild(toolbar);
      wrap.appendChild(head);

      if (state.error) {
        var alertEl = el("div", "wp-alert", state.error);
        alertEl.setAttribute("role", "alert");
        wrap.appendChild(alertEl);
        root.appendChild(wrap);
        notifyResize(ctx, root, isHome);
        return;
      }

      if (state.loading) {
        wrap.appendChild(el("p", "wp-empty", t.loading));
        root.appendChild(wrap);
        notifyResize(ctx, root, isHome);
        return;
      }

      var scopedRuns = isPipe
        ? state.runs.filter(function (r) { return r && String(r.pipeline_id || "") === pipeId; })
        : state.runs;

      var agg = aggregatePipelines(scopedRuns, state.pipelines);
      var totalMins = minutesFromMs(agg.totalMs);
      var failedMins = minutesFromMs(agg.failedMs);
      var totalUsd = totalMins * profile.ratePerMin;
      var failedUsd = failedMins * profile.ratePerMin;

      if (isHome) {
        var homeKpis = el("div", "fe-kpis-2");
        homeKpis.appendChild(buildKpi(t.kpiTotalCost, formatUsd(totalUsd), "$" + profile.ratePerMin.toFixed(3) + "/" + t.minUnit));
        homeKpis.appendChild(buildKpi(t.kpiMinutes, formatMinutes(totalMins) + " " + t.minUnit, String(agg.countedRuns) + " runs"));
        wrap.appendChild(homeKpis);

        if (agg.pipelines.length > 0) {
          var ul = el("ul", "fe-home-list");
          var top = agg.pipelines.slice(0, 3);
          for (var hi = 0; hi < top.length; hi += 1) {
            (function (pItem) {
              var li = el("li", "fe-home-item");
              var pBtn = el("button", "fe-link-btn", pItem.pipeline_name);
              pBtn.type = "button";
              pBtn.addEventListener("click", function () {
                if (ctx && typeof ctx.navigate === "function") {
                  ctx.navigate("#/pipelines/" + encodeURIComponent(pItem.pipeline_id));
                }
              });
              li.appendChild(pBtn);
              var pMins = minutesFromMs(pItem.duration_ms);
              li.appendChild(el("strong", "wp-num", formatUsd(pMins * profile.ratePerMin)));
              ul.appendChild(li);
            })(top[hi]);
          }
          wrap.appendChild(ul);
        } else {
          wrap.appendChild(el("p", "wp-empty", t.empty));
        }

        var foot = el("div", "fe-foot");
        foot.appendChild(el("span", "", t.zeroDaemonTag));
        var openBtn = el("button", "wp-btn", t.openPage);
        openBtn.type = "button";
        openBtn.addEventListener("click", function () {
          if (ctx && typeof ctx.navigate === "function") {
            ctx.navigate("#/x/finops-estimator/");
          }
        });
        foot.appendChild(openBtn);
        wrap.appendChild(foot);

        root.appendChild(wrap);
        notifyResize(ctx, root, true);
        return;
      }

      var kpis = el("div", "fe-kpis");
      kpis.appendChild(buildKpi(t.kpiTotalCost, formatUsd(totalUsd), profile.label));
      kpis.appendChild(buildKpi(t.kpiMinutes, formatMinutes(totalMins) + " " + t.minUnit, ""));
      kpis.appendChild(buildKpi(t.kpiRuns, String(agg.countedRuns), ""));
      kpis.appendChild(buildKpi(t.kpiFailedCost, formatUsd(failedUsd), formatMinutes(failedMins) + " " + t.minUnit));
      wrap.appendChild(kpis);

      if (scopedRuns.length === 0) {
        wrap.appendChild(el("p", "wp-empty", t.empty));
        root.appendChild(wrap);
        notifyResize(ctx, root, false);
        return;
      }

      var panel = el("section", "fe-panel");
      panel.appendChild(el("h4", "fe-panel-title", isPipe ? t.tableRuns : t.tablePipelines));

      var tableWrap = el("div", "wp-table-wrap");
      var table = el("table", "wp-table");
      var thead = el("thead");
      var hr = el("tr");

      if (isPipe) {
        hr.appendChild(el("th", "", t.colRun));
        hr.appendChild(el("th", "", t.colStatus));
        hr.appendChild(el("th", "wp-num", t.colMinutes));
        hr.appendChild(el("th", "wp-num", t.colCost));
        thead.appendChild(hr);
        table.appendChild(thead);

        var tbodyRuns = el("tbody");
        var recentRuns = scopedRuns.slice(0, 20);
        for (var ri = 0; ri < recentRuns.length; ri += 1) {
          (function (runItem) {
            var tr = el("tr");
            var tdId = el("td");
            var rBtn = el("button", "fe-link-btn wp-mono", String(runItem.id || "—"));
            rBtn.type = "button";
            rBtn.addEventListener("click", function () {
              if (runItem.id && ctx && typeof ctx.navigate === "function") {
                ctx.navigate("#/jobs/" + encodeURIComponent(String(runItem.id)));
              }
            });
            tdId.appendChild(rBtn);
            tr.appendChild(tdId);

            tr.appendChild(el("td", "", String(runItem.status || "—")));
            var rMins = minutesFromMs(runItem.duration_ms);
            tr.appendChild(el("td", "wp-num", formatMinutes(rMins)));
            tr.appendChild(el("td", "wp-num", formatUsd(rMins * profile.ratePerMin)));
            tbodyRuns.appendChild(tr);
          })(recentRuns[ri]);
        }
        table.appendChild(tbodyRuns);
      } else {
        hr.appendChild(el("th", "", t.colPipeline));
        hr.appendChild(el("th", "wp-num", t.colRuns));
        hr.appendChild(el("th", "wp-num", t.colMinutes));
        hr.appendChild(el("th", "", t.colShare));
        hr.appendChild(el("th", "wp-num", t.colCost));
        thead.appendChild(hr);
        table.appendChild(thead);

        var tbodyPipes = el("tbody");
        var maxMs = agg.pipelines.length > 0 ? Math.max(1, agg.pipelines[0].duration_ms) : 1;
        for (var pi = 0; pi < agg.pipelines.length; pi += 1) {
          (function (pRow) {
            var tr = el("tr");
            var tdName = el("td");
            var pLink = el("button", "fe-link-btn", pRow.pipeline_name);
            pLink.type = "button";
            pLink.addEventListener("click", function () {
              if (ctx && typeof ctx.navigate === "function") {
                ctx.navigate("#/pipelines/" + encodeURIComponent(pRow.pipeline_id));
              }
            });
            tdName.appendChild(pLink);
            tr.appendChild(tdName);

            tr.appendChild(el("td", "wp-num", String(pRow.runs)));
            var pMins = minutesFromMs(pRow.duration_ms);
            tr.appendChild(el("td", "wp-num", formatMinutes(pMins)));

            var tdBar = el("td");
            var track = el("div", "fe-bar-track");
            track.appendChild(el("span", "fe-bar-fill " + widthClass((pRow.duration_ms / maxMs) * 100)));
            tdBar.appendChild(track);
            tr.appendChild(tdBar);

            tr.appendChild(el("td", "wp-num", formatUsd(pMins * profile.ratePerMin)));
            tbodyPipes.appendChild(tr);
          })(agg.pipelines[pi]);
        }
        table.appendChild(tbodyPipes);
      }

      tableWrap.appendChild(table);
      panel.appendChild(tableWrap);
      wrap.appendChild(panel);

      root.appendChild(wrap);
      notifyResize(ctx, root, false);
    }

    function loadData() {
      if (!fetchApi) {
        state.loading = false;
        renderView();
        return;
      }
      state.loading = true;
      state.error = "";
      renderView();

      Promise.all([
        fetchApi("/api/v1/runs"),
        fetchApi("/api/v1/pipelines").catch(function () { return null; })
      ])
        .then(function (pair) {
          if (disposed) return;
          var rRes = pair[0];
          var pRes = pair[1];
          state.runs = (rRes && rRes.json && Array.isArray(rRes.json.data)) ? rRes.json.data : [];
          state.pipelines = (pRes && pRes.json && Array.isArray(pRes.json.data)) ? pRes.json.data : [];
          state.loading = false;
          renderView();
        })
        .catch(function (err) {
          if (disposed) return;
          state.loading = false;
          state.error = (err && err.message) ? err.message : t.errLoad;
          renderView();
        });
    }

    loadData();

    return function cleanup() {
      disposed = true;
    };
  }

  function mountRunPanel(root, ctx) {
    var disposed = false;
    var locale = pickLocale(ctx);
    var t = I18N[locale] || I18N.en;
    var fetchApi = getFetch(ctx);
    var ctxData = getCtxData(ctx);
    var runObj = ctxData && ctxData.run ? ctxData.run : null;
    var runId = runObj && runObj.id ? String(runObj.id) : "";

    var state = {
      loading: true,
      error: "",
      durationMs: 0,
      steps: []
    };

    function computeContextSteps() {
      var jobs = Array.isArray(ctxData.jobs) ? ctxData.jobs : [];
      var out = [];
      for (var i = 0; i < jobs.length; i += 1) {
        var j = jobs[i];
        if (!j) continue;
        var dur = 0;
        if (typeof j.duration_ms === "number" && j.duration_ms > 0) {
          dur = j.duration_ms;
        } else if (j.started_at && j.finished_at) {
          var diff = Date.parse(String(j.finished_at)) - Date.parse(String(j.started_at));
          if (isFinite(diff) && diff > 0) dur = diff;
        }
        out.push({
          step_key: String(j.step_key || j.id || "step"),
          status: String(j.status || "—"),
          duration_ms: dur
        });
      }
      return out;
    }

    function renderView() {
      if (disposed) return;
      clearNode(root);
      var profile = getActiveProfile();
      var wrap = el("div", "fe-root");

      var head = el("div", "fe-head");
      var copy = el("div", "fe-head-copy");
      copy.appendChild(el("h3", "fe-title", t.runTitle));
      copy.appendChild(el("p", "fe-sub", t.runSub));
      head.appendChild(copy);

      var toolbar = el("div", "fe-toolbar");
      toolbar.appendChild(buildTariffSelect(t, "fe-rate-run", renderView));
      head.appendChild(toolbar);
      wrap.appendChild(head);

      if (state.error) {
        var alertEl = el("div", "wp-alert", state.error);
        alertEl.setAttribute("role", "alert");
        wrap.appendChild(alertEl);
        root.appendChild(wrap);
        notifyResize(ctx, root, false);
        return;
      }

      if (state.loading) {
        wrap.appendChild(el("p", "wp-empty", t.loading));
        root.appendChild(wrap);
        notifyResize(ctx, root, false);
        return;
      }

      var totalMins = minutesFromMs(state.durationMs);
      var totalUsd = totalMins * profile.ratePerMin;

      var kpis = el("div", "fe-kpis");
      kpis.appendChild(buildKpi(t.kpiTotalCost, formatUsd(totalUsd), ""));
      kpis.appendChild(buildKpi(t.kpiMinutes, formatMinutes(totalMins) + " " + t.minUnit, ""));
      kpis.appendChild(buildKpi(t.kpiSteps, String(state.steps.length), ""));
      kpis.appendChild(buildKpi(t.kpiRate, "$" + profile.ratePerMin.toFixed(3) + "/" + t.minUnit, profile.label));
      wrap.appendChild(kpis);

      if (state.steps.length > 0) {
        var panel = el("section", "fe-panel");
        panel.appendChild(el("h4", "fe-panel-title", t.tableSteps));
        var tableWrap = el("div", "wp-table-wrap");
        var table = el("table", "wp-table");
        var thead = el("thead");
        var hr = el("tr");
        hr.appendChild(el("th", "", t.colStep));
        hr.appendChild(el("th", "", t.colStatus));
        hr.appendChild(el("th", "wp-num", t.colMinutes));
        hr.appendChild(el("th", "", t.colShare));
        hr.appendChild(el("th", "wp-num", t.colCost));
        thead.appendChild(hr);
        table.appendChild(thead);

        var maxStepMs = 1;
        for (var m = 0; m < state.steps.length; m += 1) {
          if (state.steps[m].duration_ms > maxStepMs) maxStepMs = state.steps[m].duration_ms;
        }

        var tbody = el("tbody");
        for (var s = 0; s < state.steps.length; s += 1) {
          var st = state.steps[s];
          var tr = el("tr");
          var tdKey = el("td");
          tdKey.appendChild(el("code", "wp-mono", st.step_key));
          tr.appendChild(tdKey);
          tr.appendChild(el("td", "", st.status));
          var sMins = minutesFromMs(st.duration_ms);
          tr.appendChild(el("td", "wp-num", formatMinutes(sMins)));

          var tdBar = el("td");
          var track = el("div", "fe-bar-track");
          track.appendChild(el("span", "fe-bar-fill " + widthClass((st.duration_ms / maxStepMs) * 100)));
          tdBar.appendChild(track);
          tr.appendChild(tdBar);

          tr.appendChild(el("td", "wp-num", formatUsd(sMins * profile.ratePerMin)));
          tbody.appendChild(tr);
        }
        table.appendChild(tbody);
        tableWrap.appendChild(table);
        panel.appendChild(tableWrap);
        wrap.appendChild(panel);
      }

      root.appendChild(wrap);
      notifyResize(ctx, root, false);
    }

    if (!runId || !fetchApi) {
      var fallbackSteps = computeContextSteps();
      var sumFallback = 0;
      for (var f = 0; f < fallbackSteps.length; f += 1) sumFallback += fallbackSteps[f].duration_ms;
      state.steps = fallbackSteps;
      state.durationMs = sumFallback;
      state.loading = false;
      renderView();
    } else {
      fetchApi("/api/v1/runs/" + encodeURIComponent(runId))
        .then(function (res) {
          if (disposed) return;
          var doc = (res && res.json) || {};
          var apiSteps = Array.isArray(doc.steps) ? doc.steps : [];
          var mapped = [];
          var sumMs = 0;
          for (var i = 0; i < apiSteps.length; i += 1) {
            var item = apiSteps[i] || {};
            var dur = typeof item.duration_ms === "number" && item.duration_ms > 0 ? item.duration_ms : 0;
            sumMs += dur;
            mapped.push({
              step_key: String(item.key || item.name || "step"),
              status: String(item.status || "—"),
              duration_ms: dur
            });
          }
          if (mapped.length === 0) {
            mapped = computeContextSteps();
            for (var c = 0; c < mapped.length; c += 1) sumMs += mapped[c].duration_ms;
          }
          state.steps = mapped;
          state.durationMs = (typeof doc.duration_ms === "number" && doc.duration_ms > 0) ? doc.duration_ms : sumMs;
          state.loading = false;
          renderView();
        })
        .catch(function (err) {
          if (disposed) return;
          state.loading = false;
          state.error = (err && err.message) ? err.message : t.errLoad;
          renderView();
        });
    }

    return function cleanup() {
      disposed = true;
    };
  }

  if (window.WallyPluginSDK && typeof window.WallyPluginSDK.definePlugin === "function") {
    window.WallyPluginSDK.definePlugin({
      id: "finops-estimator",
      extensions: {
        "finops-page": function (root, ctx) { return mountPageOrPipeline(root, ctx, "page"); },
        "pipeline-finops": function (root, ctx) { return mountPageOrPipeline(root, ctx, "pipeline"); },
        "run-finops": mountRunPanel,
        "home-finops": function (root, ctx) { return mountPageOrPipeline(root, ctx, "home"); }
      }
    });
  }
})();
