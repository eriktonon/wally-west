(function () {
  "use strict";

  var DAY_MS = 24 * 60 * 60 * 1000;

  var I18N = {
    "pt-BR": {
      tabTitle: "Métricas DORA da Pipeline",
      tabSub: "Indicadores Four Keys calculados a partir do histórico de execuções desta pipeline.",
      refresh: "Atualizar",
      loading: "Calculando indicadores DORA…",
      empty: "Nenhuma execução concluída encontrada para calcular métricas DORA.",
      errLoad: "Falha ao consultar execuções para métricas DORA.",
      depFreq: "Deployment Frequency",
      leadTime: "Lead Time (Média / P95)",
      cfr: "Change Failure Rate",
      mttr: "MTTR (Recuperação)",
      perDay: "/dia",
      deploys7d: "sucessos na janela",
      p95Prefix: "P95:",
      failuresOf: "falhas em",
      noIncidents: "Sem incidentes",
      recoveries: "recuperações",
      chartTitle: "Throughput Diário (Últimos 7 dias UTC)",
      okShort: "ok",
      failShort: "falha",
      window7d: "Janela: 7 dias",
      windowHistory: "Janela: histórico disponível",
      pipelinesActive: "pipelines monitoradas",
      tierElite: "Elite",
      tierHigh: "Alto",
      tierMed: "Médio",
      tierLow: "Em evolução"
    },
    en: {
      tabTitle: "Pipeline DORA Metrics",
      tabSub: "DORA Four Keys computed directly from this pipeline's execution history.",
      refresh: "Refresh",
      loading: "Computing DORA indicators…",
      empty: "No completed runs found to compute DORA metrics.",
      errLoad: "Failed to query runs for DORA metrics.",
      depFreq: "Deployment Frequency",
      leadTime: "Lead Time (Avg / P95)",
      cfr: "Change Failure Rate",
      mttr: "MTTR (Recovery)",
      perDay: "/day",
      deploys7d: "succeeded in window",
      p95Prefix: "P95:",
      failuresOf: "failed of",
      noIncidents: "No incidents",
      recoveries: "recoveries",
      chartTitle: "Daily Throughput (Last 7 UTC days)",
      okShort: "ok",
      failShort: "fail",
      window7d: "Window: 7 days",
      windowHistory: "Window: available history",
      pipelinesActive: "monitored pipelines",
      tierElite: "Elite",
      tierHigh: "High",
      tierMed: "Medium",
      tierLow: "Baseline"
    }
  };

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
    return "dd-w-" + String(snapped);
  }

  function formatDuration(ms) {
    var n = Number(ms);
    if (!isFinite(n) || n <= 0) return "0s";
    var totalSec = Math.max(1, Math.round(n / 1000));
    if (totalSec < 60) return totalSec + "s";
    var mins = Math.floor(totalSec / 60);
    var secs = totalSec % 60;
    if (mins < 60) return secs > 0 ? (mins + "m " + secs + "s") : (mins + "m");
    var hrs = Math.floor(mins / 60);
    var remM = mins % 60;
    return hrs + "h " + remM + "m";
  }

  function utcDayKey(tsMs) {
    var d = new Date(tsMs);
    var m = String(d.getUTCMonth() + 1).padStart(2, "0");
    var day = String(d.getUTCDate()).padStart(2, "0");
    return m + "-" + day;
  }

  function parseRunTs(run) {
    var raw = run && (run.inserted_at || run.started_at || run.created_at);
    if (!raw) return 0;
    var parsed = Date.parse(String(raw));
    return isFinite(parsed) ? parsed : 0;
  }

  function computeDora(allRuns, filterPipelineId) {
    var scoped = [];
    for (var i = 0; i < allRuns.length; i += 1) {
      var r = allRuns[i];
      if (!r) continue;
      if (filterPipelineId && String(r.pipeline_id || "") !== filterPipelineId) continue;
      scoped.push(r);
    }

    var now = Date.now();
    var cutoff7d = now - 7 * DAY_MS;
    var in7d = scoped.filter(function (item) {
      var ts = parseRunTs(item);
      return ts >= cutoff7d;
    });

    var usedFallback = in7d.length === 0 && scoped.length > 0;
    var pool = usedFallback ? scoped : in7d;
    var daysSpan = 7;
    if (usedFallback && pool.length > 1) {
      var minTs = Infinity;
      var maxTs = 0;
      for (var p = 0; p < pool.length; p += 1) {
        var tVal = parseRunTs(pool[p]);
        if (tVal > 0 && tVal < minTs) minTs = tVal;
        if (tVal > maxTs) maxTs = tVal;
      }
      if (isFinite(minTs) && maxTs > minTs) {
        daysSpan = Math.max(1, Math.min(30, Math.ceil((maxTs - minTs) / DAY_MS)));
      }
    }

    var succeeded = 0;
    var failed = 0;
    var durations = [];

    for (var k = 0; k < pool.length; k += 1) {
      var item = pool[k];
      var st = String(item.status || "").toLowerCase();
      if (st === "succeeded") succeeded += 1;
      else if (st === "failed") failed += 1;
      if ((st === "succeeded" || st === "failed") && typeof item.duration_ms === "number" && item.duration_ms > 0) {
        durations.push(item.duration_ms);
      }
    }

    var completedTotal = succeeded + failed;
    var freqPerDay = succeeded / Math.max(1, daysSpan);
    var cfrPct = completedTotal > 0 ? (failed / completedTotal) * 100 : 0;

    durations.sort(function (a, b) { return a - b; });
    var avgMs = 0;
    var p95Ms = 0;
    if (durations.length > 0) {
      var sum = 0;
      for (var d = 0; d < durations.length; d += 1) sum += durations[d];
      avgMs = sum / durations.length;
      var idx95 = Math.min(durations.length - 1, Math.max(0, Math.ceil(durations.length * 0.95) - 1));
      p95Ms = durations[idx95];
    }

    // MTTR per pipeline chronologically
    var byPipe = Object.create(null);
    for (var m = 0; m < scoped.length; m += 1) {
      var mr = scoped[m];
      var pid = String(mr.pipeline_id || "_default");
      if (!byPipe[pid]) byPipe[pid] = [];
      byPipe[pid].push(mr);
    }
    var recoverySamples = [];
    var pipeKeys = Object.keys(byPipe);
    for (var pk = 0; pk < pipeKeys.length; pk += 1) {
      var list = byPipe[pipeKeys[pk]].slice().sort(function (a, b) {
        return parseRunTs(a) - parseRunTs(b);
      });
      var openIncidentTs = 0;
      for (var li = 0; li < list.length; li += 1) {
        var lr = list[li];
        var lst = String(lr.status || "").toLowerCase();
        var lts = parseRunTs(lr);
        if (!lts) continue;
        if (lst === "failed" && openIncidentTs === 0) {
          openIncidentTs = lts;
        } else if (lst === "succeeded" && openIncidentTs > 0 && lts >= openIncidentTs) {
          recoverySamples.push(lts - openIncidentTs);
          openIncidentTs = 0;
        }
      }
    }

    var mttrMs = null;
    if (recoverySamples.length > 0) {
      var rSum = 0;
      for (var ri = 0; ri < recoverySamples.length; ri += 1) rSum += recoverySamples[ri];
      mttrMs = rSum / recoverySamples.length;
    }

    // 7-day daily buckets (UTC)
    var buckets = [];
    var bucketMap = Object.create(null);
    for (var bIdx = 6; bIdx >= 0; bIdx -= 1) {
      var dayTs = now - bIdx * DAY_MS;
      var key = utcDayKey(dayTs);
      var bObj = { day: key, ok: 0, fail: 0 };
      buckets.push(bObj);
      bucketMap[key] = bObj;
    }
    for (var sIdx = 0; sIdx < scoped.length; sIdx += 1) {
      var sr = scoped[sIdx];
      var sts = parseRunTs(sr);
      if (!sts || sts < cutoff7d) continue;
      var dKey = utcDayKey(sts);
      var target = bucketMap[dKey];
      if (!target) continue;
      var sst = String(sr.status || "").toLowerCase();
      if (sst === "succeeded") target.ok += 1;
      else if (sst === "failed") target.fail += 1;
    }

    return {
      totalRuns: scoped.length,
      completedTotal: completedTotal,
      succeeded: succeeded,
      failed: failed,
      freqPerDay: freqPerDay,
      avgMs: avgMs,
      p95Ms: p95Ms,
      cfrPct: cfrPct,
      mttrMs: mttrMs,
      recoveriesCount: recoverySamples.length,
      usedFallback: usedFallback,
      buckets: buckets
    };
  }

  function doraTierBadge(metrics, t) {
    if (metrics.completedTotal === 0) return { label: t.tierLow, cls: "" };
    if (metrics.freqPerDay >= 1 && metrics.cfrPct <= 15) return { label: t.tierElite, cls: "wp-badge-ok" };
    if (metrics.freqPerDay >= 0.3 && metrics.cfrPct <= 25) return { label: t.tierHigh, cls: "wp-badge-ok" };
    if (metrics.cfrPct <= 40) return { label: t.tierMed, cls: "wp-badge-warn" };
    return { label: t.tierLow, cls: "wp-badge-bad" };
  }

  function buildKpiCard(label, valueText, metaText) {
    var box = el("div", "dd-kpi");
    box.appendChild(el("span", "dd-kpi-label", label));
    box.appendChild(el("strong", "dd-kpi-val wp-num", valueText));
    if (metaText) box.appendChild(el("span", "dd-kpi-meta", metaText));
    return box;
  }

  function notifyResize(ctx, root, isHome) {
    if (!ctx || !ctx.ui || typeof ctx.ui.resize !== "function") return;
    var h = (root && root.scrollHeight) ? root.scrollHeight + 24 : (isHome ? 250 : 380);
    var maxH = isHome ? 360 : 1200;
    ctx.ui.resize(Math.max(160, Math.min(maxH, h)));
  }

  function mountDoraWidget(root, ctx, isHome) {
    var disposed = false;
    var locale = pickLocale(ctx);
    var t = I18N[locale] || I18N.en;
    var fetchApi = getFetch(ctx);
    var ctxData = getCtxData(ctx);
    var pipeId = (!isHome && ctxData && ctxData.pipeline && ctxData.pipeline.id)
      ? String(ctxData.pipeline.id)
      : "";

    var state = {
      loading: true,
      error: "",
      pipelinesCount: 0,
      metrics: null
    };

    function renderView() {
      if (disposed) return;
      clearNode(root);
      var wrap = el("div", "dd-root" + (isHome ? " dd-root-home" : ""));

      if (!isHome) {
        var head = el("div", "dd-head");
        var copy = el("div", "dd-head-copy");
        copy.appendChild(el("h3", "dd-title", t.tabTitle));
        copy.appendChild(el("p", "dd-sub", t.tabSub));
        head.appendChild(copy);

        var controls = el("div", "dd-controls");
        if (state.metrics) {
          var tier = doraTierBadge(state.metrics, t);
          controls.appendChild(el("span", "wp-badge" + (tier.cls ? " " + tier.cls : ""), tier.label));
        }
        var btn = el("button", "wp-btn", t.refresh);
        btn.type = "button";
        btn.disabled = state.loading;
        btn.addEventListener("click", loadData);
        controls.appendChild(btn);
        head.appendChild(controls);
        wrap.appendChild(head);
      }

      if (state.error) {
        var errEl = el("div", "wp-alert", state.error);
        errEl.setAttribute("role", "alert");
        wrap.appendChild(errEl);
        root.appendChild(wrap);
        notifyResize(ctx, root, isHome);
        return;
      }

      if (state.loading || !state.metrics) {
        wrap.appendChild(el("p", "wp-empty", t.loading));
        root.appendChild(wrap);
        notifyResize(ctx, root, isHome);
        return;
      }

      var m = state.metrics;
      if (m.totalRuns === 0 && !isHome) {
        wrap.appendChild(el("p", "wp-empty", t.empty));
        root.appendChild(wrap);
        notifyResize(ctx, root, isHome);
        return;
      }

      var kpiGrid = el("div", isHome ? "dd-kpis-home" : "dd-kpis");
      kpiGrid.appendChild(buildKpiCard(
        t.depFreq,
        m.freqPerDay.toFixed(2) + t.perDay,
        String(m.succeeded) + " " + t.deploys7d
      ));
      kpiGrid.appendChild(buildKpiCard(
        t.leadTime,
        m.avgMs > 0 ? formatDuration(m.avgMs) : "—",
        t.p95Prefix + " " + (m.p95Ms > 0 ? formatDuration(m.p95Ms) : "—")
      ));
      kpiGrid.appendChild(buildKpiCard(
        t.cfr,
        m.cfrPct.toFixed(1) + "%",
        String(m.failed) + " " + t.failuresOf + " " + String(m.completedTotal)
      ));
      kpiGrid.appendChild(buildKpiCard(
        t.mttr,
        m.mttrMs !== null ? formatDuration(m.mttrMs) : "—",
        m.recoveriesCount > 0 ? (String(m.recoveriesCount) + " " + t.recoveries) : t.noIncidents
      ));
      wrap.appendChild(kpiGrid);

      if (!isHome) {
        var panel = el("section", "dd-panel");
        var pHead = el("div", "dd-panel-head");
        pHead.appendChild(el("h4", "dd-panel-title", t.chartTitle));
        pHead.appendChild(el("span", "wp-badge", m.usedFallback ? t.windowHistory : t.window7d));
        panel.appendChild(pHead);

        var maxDayTotal = 1;
        for (var bi = 0; bi < m.buckets.length; bi += 1) {
          var sumDay = m.buckets[bi].ok + m.buckets[bi].fail;
          if (sumDay > maxDayTotal) maxDayTotal = sumDay;
        }

        var barsWrap = el("div", "dd-bars");
        for (var d = 0; d < m.buckets.length; d += 1) {
          var bk = m.buckets[d];
          var row = el("div", "dd-bar-row");
          row.appendChild(el("span", "dd-bar-day", bk.day));

          var track = el("div", "dd-bar-track");
          var okPct = (bk.ok / maxDayTotal) * 100;
          var failPct = (bk.fail / maxDayTotal) * 100;
          if (bk.ok > 0) {
            track.appendChild(el("span", "dd-bar-fill-ok " + widthClass(okPct)));
          }
          if (bk.fail > 0) {
            track.appendChild(el("span", "dd-bar-fill-bad " + widthClass(failPct)));
          }
          row.appendChild(track);

          row.appendChild(el("span", "dd-bar-count wp-num", bk.ok + " " + t.okShort + " / " + bk.fail + " " + t.failShort));
          barsWrap.appendChild(row);
        }
        panel.appendChild(barsWrap);
        wrap.appendChild(panel);
      } else {
        var foot = el("div", "dd-foot");
        var tierHome = doraTierBadge(m, t);
        foot.appendChild(el("span", "", String(state.pipelinesCount) + " " + t.pipelinesActive + " · " + (m.usedFallback ? t.windowHistory : t.window7d)));
        foot.appendChild(el("span", "wp-badge" + (tierHome.cls ? " " + tierHome.cls : ""), tierHome.label));
        wrap.appendChild(foot);
      }

      root.appendChild(wrap);
      notifyResize(ctx, root, isHome);
    }

    function loadData() {
      if (!fetchApi) {
        state.loading = false;
        state.metrics = computeDora([], pipeId);
        renderView();
        return;
      }
      state.loading = true;
      state.error = "";
      renderView();

      var reqs = [fetchApi("/api/v1/runs")];
      if (isHome) reqs.push(fetchApi("/api/v1/pipelines").catch(function () { return null; }));

      Promise.all(reqs)
        .then(function (pair) {
          if (disposed) return;
          var runsRes = pair[0];
          var pipesRes = pair[1];
          var runsList = (runsRes && runsRes.json && Array.isArray(runsRes.json.data)) ? runsRes.json.data : [];
          if (pipesRes && pipesRes.json && Array.isArray(pipesRes.json.data)) {
            state.pipelinesCount = pipesRes.json.data.length;
          }
          state.metrics = computeDora(runsList, pipeId);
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

  if (window.WallyPluginSDK && typeof window.WallyPluginSDK.definePlugin === "function") {
    window.WallyPluginSDK.definePlugin({
      id: "dora-delivery",
      extensions: {
        "pipeline-dora": function (root, ctx) { return mountDoraWidget(root, ctx, false); },
        "home-dora-summary": function (root, ctx) { return mountDoraWidget(root, ctx, true); }
      }
    });
  }
})();
