(function () {
  "use strict";

  var SVG_NS = "http://www.w3.org/2000/svg";

  var I18N = {
    "pt-BR": {
      pageTitle: "Explorador de Custos",
      pageSubtitle: "Estimativa de custos de execução por pipeline com base na duração dos runs.",
      refresh: "Atualizar",
      totalCost: "Custo Total Estimado",
      totalRuns: "Runs Contabilizados",
      totalMinutes: "Duração Total",
      rateLabel: "Tarifa Configurada",
      chartTitle: "Custo Estimado por Pipeline (USD)",
      tableTitle: "Detalhamento por Pipeline",
      colPipeline: "Pipeline",
      colRuns: "Runs",
      colDuration: "Duração (min)",
      colCost: "Custo (USD)",
      colAction: "Ação",
      openPipeline: "Abrir pipeline",
      tabTitle: "Custos da Pipeline",
      tabSubtitle: "Estimativa de custo por execução recente.",
      tabChartTitle: "Custo por Execução (USD)",
      tabTableTitle: "Execuções Recentes",
      colRun: "Execução",
      colStatus: "Status",
      colRevision: "Revisão",
      loading: "Carregando dados de custo...",
      empty: "Nenhum dado de custo disponível ainda.",
      demoNotice: "Exibindo dados determinísticos de demonstração (nenhum evento live ou resposta do Wally recebida).",
      lanNotice: "Sessão em modo local_network (não autenticada): chamadas OBO ao Wally permanecem desativadas.",
      backendDown: "Backend do plugin indisponível no momento. Verifique o serviço na porta 8710.",
      eventToast: "Novo run finalizado contabilizado no Explorador de Custos.",
      perMinute: "/min",
      minutesUnit: "min",
      unknownPipeline: "Pipeline não informada.",
      runPanelTitle: "Custo da Execução",
      runPanelSubtitle: "Estimativa FinOps desta execução e custo proporcional por step.",
      runCost: "Custo da Run",
      runDuration: "Duração",
      runRate: "Tarifa",
      runStepsCount: "Steps Contabilizados",
      stepsTableTitle: "Detalhamento por Step",
      colStep: "Step",
      colStepDuration: "Duração",
      colStepCost: "Custo (USD)",
      noSteps: "Nenhum step contabilizado para esta execução ainda.",
      unknownRun: "Execução não informada no contexto.",
      estimatedBadge: "estimado",
      recordedBadge: "contabilizado",
      homeTopPipelines: "Top Pipelines por Custo",
      homeOpenExplorer: "Abrir Explorador →",
      homeRun24h: "run 24h",
      homeRuns24h: "runs 24h",
      homePipelineSingular: "pipeline",
      homePipelinesCount: "pipelines",
      homeNoPipelines: "Nenhuma pipeline contabilizada ainda.",
      homeRunUnitSingular: "run",
      homeRunsUnit: "runs",
      homeDemoTag: "demo"
    },
    en: {
      pageTitle: "Cost Explorer",
      pageSubtitle: "Estimated pipeline execution costs based on run duration.",
      refresh: "Refresh",
      totalCost: "Estimated Total Cost",
      totalRuns: "Counted Runs",
      totalMinutes: "Total Duration",
      rateLabel: "Configured Rate",
      chartTitle: "Estimated Cost by Pipeline (USD)",
      tableTitle: "Breakdown by Pipeline",
      colPipeline: "Pipeline",
      colRuns: "Runs",
      colDuration: "Duration (min)",
      colCost: "Cost (USD)",
      colAction: "Action",
      openPipeline: "Open pipeline",
      tabTitle: "Pipeline Costs",
      tabSubtitle: "Estimated cost per recent run.",
      tabChartTitle: "Cost per Run (USD)",
      tabTableTitle: "Recent Runs",
      colRun: "Run",
      colStatus: "Status",
      colRevision: "Revision",
      loading: "Loading cost data...",
      empty: "No cost data available yet.",
      demoNotice: "Showing deterministic demo data (no live webhook events or Wally API response yet).",
      lanNotice: "Running in local_network (unauthenticated) mode: OBO calls back to Wally are disabled.",
      backendDown: "Plugin backend is currently unavailable. Check the service on port 8710.",
      eventToast: "Finished run recorded in Cost Explorer.",
      perMinute: "/min",
      minutesUnit: "min",
      unknownPipeline: "No pipeline selected.",
      runPanelTitle: "Run Cost",
      runPanelSubtitle: "FinOps estimate for this run and proportional cost per step.",
      runCost: "Run Cost",
      runDuration: "Duration",
      runRate: "Rate",
      runStepsCount: "Counted Steps",
      stepsTableTitle: "Breakdown by Step",
      colStep: "Step",
      colStepDuration: "Duration",
      colStepCost: "Cost (USD)",
      noSteps: "No steps recorded for this run yet.",
      unknownRun: "No run provided in context.",
      estimatedBadge: "estimated",
      recordedBadge: "recorded",
      homeTopPipelines: "Top Pipelines by Cost",
      homeOpenExplorer: "Open Explorer →",
      homeRun24h: "run 24h",
      homeRuns24h: "runs 24h",
      homePipelineSingular: "pipeline",
      homePipelinesCount: "pipelines",
      homeNoPipelines: "No pipelines recorded yet.",
      homeRunUnitSingular: "run",
      homeRunsUnit: "runs",
      homeDemoTag: "demo"
    }
  };

  function getMessages(lang) {
    return I18N[lang] || I18N.en;
  }

  function el(tag, className, text) {
    var node = document.createElement(tag);
    if (className) {
      node.className = className;
    }
    if (text !== undefined && text !== null) {
      node.textContent = String(text);
    }
    return node;
  }

  function svgEl(tag, attrs, text) {
    var node = document.createElementNS(SVG_NS, tag);
    if (attrs) {
      var keys = Object.keys(attrs);
      for (var i = 0; i < keys.length; i += 1) {
        node.setAttribute(keys[i], String(attrs[keys[i]]));
      }
    }
    if (text !== undefined && text !== null) {
      node.textContent = String(text);
    }
    return node;
  }

  function clearNode(node) {
    while (node.firstChild) {
      node.removeChild(node.firstChild);
    }
  }

  function formatUsd(value) {
    var num = typeof value === "number" && isFinite(value) ? value : 0;
    return "$" + num.toFixed(4);
  }

  function formatMinutes(durationMs) {
    var ms = typeof durationMs === "number" && isFinite(durationMs) && durationMs > 0 ? durationMs : 0;
    return (ms / 60000).toFixed(2);
  }

  function formatDurationCompact(durationMs, t) {
    var ms = typeof durationMs === "number" && isFinite(durationMs) && durationMs > 0 ? durationMs : 0;
    if (ms === 0) {
      return "0.0s";
    }
    if (ms < 60000) {
      return (ms / 1000).toFixed(1) + "s";
    }
    return (ms / 60000).toFixed(2) + " " + t.minutesUnit;
  }

  function parseTimestampMs(iso) {
    if (typeof iso !== "string" || !iso) {
      return null;
    }
    var parsed = Date.parse(iso);
    return isFinite(parsed) ? parsed : null;
  }

  function resolveJobDurationMs(job) {
    if (!job || typeof job !== "object") {
      return 0;
    }
    if (typeof job.duration_ms === "number" && isFinite(job.duration_ms) && job.duration_ms >= 0) {
      return job.duration_ms;
    }
    var start = parseTimestampMs(job.started_at);
    if (start === null) {
      return 0;
    }
    var end = parseTimestampMs(job.finished_at);
    if (end === null) {
      if (String(job.status || "").toLowerCase() === "running") {
        return Math.max(0, Date.now() - start);
      }
      return 0;
    }
    return Math.max(0, end - start);
  }

  function resolveRunDurationMs(run, matchedRun, jobsTotalMs) {
    if (run && typeof run.duration_ms === "number" && isFinite(run.duration_ms) && run.duration_ms > 0) {
      return run.duration_ms;
    }
    if (matchedRun && typeof matchedRun.duration_ms === "number" && isFinite(matchedRun.duration_ms) && matchedRun.duration_ms > 0) {
      return matchedRun.duration_ms;
    }
    if (typeof jobsTotalMs === "number" && isFinite(jobsTotalMs) && jobsTotalMs > 0) {
      return jobsTotalMs;
    }
    if (run) {
      var start = parseTimestampMs(run.started_at || run.inserted_at);
      var end = parseTimestampMs(run.finished_at);
      if (start !== null && end !== null && end >= start) {
        return end - start;
      }
    }
    return 0;
  }

  function extractArrayFromPayload(payload, fieldName) {
    if (!payload) {
      return [];
    }
    if (Array.isArray(payload)) {
      return payload;
    }
    if (typeof payload === "object") {
      if (fieldName && Array.isArray(payload[fieldName])) {
        return payload[fieldName];
      }
      if (Array.isArray(payload.data)) {
        return payload.data;
      }
    }
    return [];
  }

  function truncateLabel(text, maxLen) {
    var s = String(text || "");
    if (s.length <= maxLen) {
      return s;
    }
    return s.slice(0, maxLen - 1) + "…";
  }

  function renderBarChart(items, emptyText) {
    var wrap = el("div", "ce-chart-wrap");
    if (!items || items.length === 0) {
      wrap.appendChild(el("div", "ce-empty", emptyText));
      return wrap;
    }

    var width = Math.max(420, items.length * 96 + 60);
    var height = 220;
    var padTop = 26;
    var padBottom = 42;
    var padLeft = 24;
    var padRight = 24;
    var plotH = height - padTop - padBottom;

    var maxVal = 0;
    for (var i = 0; i < items.length; i += 1) {
      if (items[i].value > maxVal) {
        maxVal = items[i].value;
      }
    }
    if (maxVal <= 0) {
      maxVal = 1;
    }

    var svg = svgEl("svg", {
      class: "ce-chart-svg",
      viewBox: "0 0 " + width + " " + height,
      role: "img",
      "aria-label": "Cost bar chart"
    });

    // Horizontal baseline & mid-line
    svg.appendChild(svgEl("line", {
      class: "ce-chart-grid",
      x1: padLeft,
      y1: padTop + plotH,
      x2: width - padRight,
      y2: padTop + plotH
    }));
    svg.appendChild(svgEl("line", {
      class: "ce-chart-grid",
      x1: padLeft,
      y1: padTop + Math.round(plotH / 2),
      x2: width - padRight,
      y2: padTop + Math.round(plotH / 2)
    }));

    var slotW = (width - padLeft - padRight) / items.length;
    var barW = Math.min(54, Math.max(20, Math.floor(slotW * 0.56)));

    for (var j = 0; j < items.length; j += 1) {
      var item = items[j];
      var ratio = Math.max(0, Math.min(1, item.value / maxVal));
      var barH = Math.max(2, Math.round(ratio * plotH));
      var cx = Math.round(padLeft + j * slotW + slotW / 2);
      var bx = Math.round(cx - barW / 2);
      var by = padTop + plotH - barH;

      var barClass = "ce-chart-bar";
      if (item.status === "failed") {
        barClass = "ce-chart-bar-failed";
      } else if (item.status === "succeeded") {
        barClass = "ce-chart-bar-ok";
      }

      svg.appendChild(svgEl("rect", {
        class: barClass,
        x: bx,
        y: by,
        width: barW,
        height: barH,
        rx: 2
      }));

      svg.appendChild(svgEl("text", {
        class: "ce-chart-value",
        x: cx,
        y: Math.max(14, by - 6),
        "text-anchor": "middle"
      }, formatUsd(item.value)));

      svg.appendChild(svgEl("text", {
        class: "ce-chart-label",
        x: cx,
        y: padTop + plotH + 18,
        "text-anchor": "middle"
      }, truncateLabel(item.label, 12)));
    }

    wrap.appendChild(svg);
    return wrap;
  }

  function makeMetricCard(label, value, options) {
    var opts = options && typeof options === "object" ? options : {};
    var card = el("div", opts.compact ? "ce-card ce-card-compact" : "ce-card");
    card.appendChild(el("div", "ce-card-label", label));
    card.appendChild(el("div", "ce-card-value", value));
    if (opts.meta) {
      card.appendChild(el("div", "ce-card-meta", opts.meta));
    }
    return card;
  }

  function statusBadge(status) {
    var s = String(status || "unknown").toLowerCase();
    var cls = "ce-badge";
    if (s === "succeeded") {
      cls += " ce-badge-succeeded";
    } else if (s === "failed") {
      cls += " ce-badge-failed";
    } else if (s === "cancelled") {
      cls += " ce-badge-cancelled";
    } else if (s === "running") {
      cls += " ce-badge-running";
    } else if (s === "waiting_approval") {
      cls += " ce-badge-waiting";
    } else if (s === "queued") {
      cls += " ce-badge-queued";
    }
    return el("span", cls, s);
  }

  function measureContentHeight(root, fallback) {
    if (root && root.firstElementChild) {
      var child = root.firstElementChild;
      if (typeof child.getBoundingClientRect === "function") {
        var rect = child.getBoundingClientRect();
        if (rect && isFinite(rect.height) && rect.height > 0) {
          return Math.ceil(rect.height) + 28;
        }
      }
      if (typeof child.offsetHeight === "number" && child.offsetHeight > 0) {
        return child.offsetHeight + 28;
      }
    }
    if (typeof document !== "undefined" && document.documentElement && document.documentElement.scrollHeight > 0) {
      return document.documentElement.scrollHeight + 16;
    }
    return fallback;
  }

  function notifyResize(ctx, root, opts) {
    if (!ctx || !ctx.ui || typeof ctx.ui.resize !== "function") {
      return;
    }
    var cfg = opts && typeof opts === "object" ? opts : {};
    var minH = typeof cfg.minH === "number" ? cfg.minH : 240;
    var maxH = typeof cfg.maxH === "number" ? cfg.maxH : 3600;
    var fallback = typeof cfg.fallback === "number" ? cfg.fallback : 480;

    function send() {
      var measured = measureContentHeight(root, fallback);
      ctx.ui.resize(Math.max(minH, Math.min(maxH, measured)));
    }

    send();
    if (typeof requestAnimationFrame === "function") {
      requestAnimationFrame(send);
    }
  }

  function renderCostsPage(root, ctx) {
    var t = getMessages(ctx.lang);
    var disposed = false;

    function loadAndRender() {
      if (disposed) {
        return;
      }
      clearNode(root);
      var container = el("div", "ce-root");
      container.appendChild(el("div", "ce-empty", t.loading));
      root.appendChild(container);

      var summaryPromise = ctx.api.backend("/v1/summary");
      var pipelinesPromise = ctx.api.fetch("/api/v1/pipelines").catch(function () {
        return null;
      });

      Promise.all([summaryPromise, pipelinesPromise]).then(function (results) {
        if (disposed) {
          return;
        }
        var summaryRes = results[0];
        var pipelinesRes = results[1];
        var summary = summaryRes && summaryRes.json ? summaryRes.json : null;

        var nameById = Object.create(null);
        if (pipelinesRes && pipelinesRes.json) {
          var list = Array.isArray(pipelinesRes.json.data)
            ? pipelinesRes.json.data
            : (Array.isArray(pipelinesRes.json)
              ? pipelinesRes.json
              : (Array.isArray(pipelinesRes.json.pipelines) ? pipelinesRes.json.pipelines : []));
          for (var k = 0; k < list.length; k += 1) {
            if (list[k] && list[k].id) {
              nameById[list[k].id] = list[k].name || list[k].id;
            }
          }
        }

        clearNode(root);
        var wrap = el("div", "ce-root");

        var header = el("div", "ce-header");
        var titleGroup = el("div", "ce-title-group");
        titleGroup.appendChild(el("h2", "ce-title", t.pageTitle));
        titleGroup.appendChild(el("p", "ce-subtitle", t.pageSubtitle));
        header.appendChild(titleGroup);

        var actions = el("div", "ce-actions");
        var refreshBtn = el("button", "ce-btn", t.refresh);
        refreshBtn.type = "button";
        refreshBtn.addEventListener("click", loadAndRender);
        actions.appendChild(refreshBtn);
        header.appendChild(actions);
        wrap.appendChild(header);

        if (!summary) {
          wrap.appendChild(el("div", "ce-banner ce-banner-error", t.backendDown));
          root.appendChild(wrap);
          notifyResize(ctx, root);
          return;
        }

        if (summary.source === "demo") {
          wrap.appendChild(el("div", "ce-banner", t.demoNotice));
        }
        if (summary.authenticated_user === false) {
          wrap.appendChild(el("div", "ce-banner ce-banner-warn", t.lanNotice));
        }

        var grid = el("div", "ce-grid");
        grid.appendChild(makeMetricCard(t.totalCost, formatUsd(summary.total_cost_usd)));
        grid.appendChild(makeMetricCard(t.totalRuns, String(summary.total_runs || 0)));
        grid.appendChild(makeMetricCard(t.totalMinutes, formatMinutes(summary.total_duration_ms) + " " + t.minutesUnit));
        grid.appendChild(makeMetricCard(t.rateLabel, formatUsd(summary.cost_per_minute) + t.perMinute));
        wrap.appendChild(grid);

        var pipelines = Array.isArray(summary.pipelines) ? summary.pipelines : [];
        var chartItems = [];
        for (var i = 0; i < pipelines.length; i += 1) {
          var p = pipelines[i];
          var displayName = nameById[p.pipeline_id] || p.pipeline_name || p.pipeline_id;
          chartItems.push({ label: displayName, value: p.total_cost_usd || 0 });
        }

        var chartPanel = el("section", "ce-panel");
        chartPanel.appendChild(el("h3", "ce-panel-title", t.chartTitle));
        chartPanel.appendChild(renderBarChart(chartItems, t.empty));
        wrap.appendChild(chartPanel);

        var tablePanel = el("section", "ce-panel");
        tablePanel.appendChild(el("h3", "ce-panel-title", t.tableTitle));

        if (pipelines.length === 0) {
          tablePanel.appendChild(el("div", "ce-empty", t.empty));
        } else {
          var tableWrap = el("div", "ce-table-wrap");
          var table = el("table", "ce-table");
          var thead = el("thead");
          var headRow = el("tr");
          headRow.appendChild(el("th", "", t.colPipeline));
          headRow.appendChild(el("th", "ce-num", t.colRuns));
          headRow.appendChild(el("th", "ce-num", t.colDuration));
          headRow.appendChild(el("th", "ce-num", t.colCost));
          headRow.appendChild(el("th", "", t.colAction));
          thead.appendChild(headRow);
          table.appendChild(thead);

          var tbody = el("tbody");
          for (var r = 0; r < pipelines.length; r += 1) {
            (function (row) {
              var tr = el("tr");
              var pName = nameById[row.pipeline_id] || row.pipeline_name || row.pipeline_id;
              tr.appendChild(el("td", "", pName));
              tr.appendChild(el("td", "ce-num", String(row.run_count || 0)));
              tr.appendChild(el("td", "ce-num", formatMinutes(row.total_duration_ms)));
              tr.appendChild(el("td", "ce-num", formatUsd(row.total_cost_usd)));

              var actionCell = el("td");
              var openBtn = el("button", "ce-btn-link", t.openPipeline);
              openBtn.type = "button";
              openBtn.addEventListener("click", function () {
                if (typeof ctx.navigate === "function") {
                  ctx.navigate("#/pipelines/" + encodeURIComponent(row.pipeline_id));
                }
              });
              actionCell.appendChild(openBtn);
              tr.appendChild(actionCell);
              tbody.appendChild(tr);
            })(pipelines[r]);
          }
          table.appendChild(tbody);
          tableWrap.appendChild(table);
          tablePanel.appendChild(tableWrap);
        }

        wrap.appendChild(tablePanel);
        root.appendChild(wrap);
        notifyResize(ctx, root);
      }).catch(function () {
        if (disposed) {
          return;
        }
        clearNode(root);
        var wrap = el("div", "ce-root");
        wrap.appendChild(el("div", "ce-banner ce-banner-error", t.backendDown));
        root.appendChild(wrap);
        notifyResize(ctx, root);
      });
    }

    loadAndRender();

    var unsubscribe = null;
    if (ctx.events && typeof ctx.events.on === "function") {
      unsubscribe = ctx.events.on("run_finished", function () {
        if (!disposed) {
          if (ctx.ui && typeof ctx.ui.toast === "function") {
            ctx.ui.toast("info", t.eventToast);
          }
          loadAndRender();
        }
      });
    }

    return function cleanup() {
      disposed = true;
      if (typeof unsubscribe === "function") {
        unsubscribe();
      }
    };
  }

  function renderPipelineTab(root, ctx) {
    var t = getMessages(ctx.lang);
    var disposed = false;
    var pipeline = ctx.data && ctx.data.pipeline ? ctx.data.pipeline : null;
    var pipelineId = pipeline && pipeline.id ? String(pipeline.id) : "";

    if (!pipelineId) {
      clearNode(root);
      var emptyWrap = el("div", "ce-root");
      emptyWrap.appendChild(el("div", "ce-empty", t.unknownPipeline));
      root.appendChild(emptyWrap);
      notifyResize(ctx, root);
      return function () {};
    }

    function loadAndRender() {
      if (disposed) {
        return;
      }
      clearNode(root);
      var loadingWrap = el("div", "ce-root");
      loadingWrap.appendChild(el("div", "ce-empty", t.loading));
      root.appendChild(loadingWrap);

      var costPromise = ctx.api.backend("/v1/cost?pipeline_id=" + encodeURIComponent(pipelineId));
      var detailPromise = ctx.api.fetch("/api/v1/pipelines/" + encodeURIComponent(pipelineId)).catch(function () {
        return null;
      });

      Promise.all([costPromise, detailPromise]).then(function (results) {
        if (disposed) {
          return;
        }
        var costRes = results[0];
        var detailRes = results[1];
        var costData = costRes && costRes.json ? costRes.json : null;
        var detail = detailRes && detailRes.json ? detailRes.json : pipeline;

        clearNode(root);
        var wrap = el("div", "ce-root");

        var header = el("div", "ce-header");
        var titleGroup = el("div", "ce-title-group");
        var displayName = (detail && detail.name) || (costData && costData.pipeline_name) || pipelineId;
        titleGroup.appendChild(el("h2", "ce-title", t.tabTitle + " — " + displayName));
        titleGroup.appendChild(el("p", "ce-subtitle", t.tabSubtitle));
        header.appendChild(titleGroup);

        var actions = el("div", "ce-actions");
        var refreshBtn = el("button", "ce-btn", t.refresh);
        refreshBtn.type = "button";
        refreshBtn.addEventListener("click", loadAndRender);
        actions.appendChild(refreshBtn);
        header.appendChild(actions);
        wrap.appendChild(header);

        if (!costData) {
          wrap.appendChild(el("div", "ce-banner ce-banner-error", t.backendDown));
          root.appendChild(wrap);
          notifyResize(ctx, root);
          return;
        }

        if (costData.source === "demo") {
          wrap.appendChild(el("div", "ce-banner", t.demoNotice));
        }

        var grid = el("div", "ce-grid");
        grid.appendChild(makeMetricCard(t.totalCost, formatUsd(costData.total_cost_usd)));
        grid.appendChild(makeMetricCard(t.totalRuns, String(costData.run_count || 0)));
        grid.appendChild(makeMetricCard(t.totalMinutes, formatMinutes(costData.total_duration_ms) + " " + t.minutesUnit));
        grid.appendChild(makeMetricCard(t.rateLabel, formatUsd(costData.cost_per_minute) + t.perMinute));
        wrap.appendChild(grid);

        var runs = Array.isArray(costData.runs) ? costData.runs : [];
        var chartItems = [];
        for (var i = 0; i < runs.length; i += 1) {
          chartItems.push({
            label: runs[i].run_id,
            value: runs[i].estimated_cost_usd || 0,
            status: runs[i].status
          });
        }

        var chartPanel = el("section", "ce-panel");
        chartPanel.appendChild(el("h3", "ce-panel-title", t.tabChartTitle));
        chartPanel.appendChild(renderBarChart(chartItems, t.empty));
        wrap.appendChild(chartPanel);

        var tablePanel = el("section", "ce-panel");
        tablePanel.appendChild(el("h3", "ce-panel-title", t.tabTableTitle));

        if (runs.length === 0) {
          tablePanel.appendChild(el("div", "ce-empty", t.empty));
        } else {
          var tableWrap = el("div", "ce-table-wrap");
          var table = el("table", "ce-table");
          var thead = el("thead");
          var headRow = el("tr");
          headRow.appendChild(el("th", "", t.colRun));
          headRow.appendChild(el("th", "", t.colStatus));
          headRow.appendChild(el("th", "", t.colRevision));
          headRow.appendChild(el("th", "ce-num", t.colDuration));
          headRow.appendChild(el("th", "ce-num", t.colCost));
          thead.appendChild(headRow);
          table.appendChild(thead);

          var tbody = el("tbody");
          for (var r = 0; r < runs.length; r += 1) {
            var run = runs[r];
            var tr = el("tr");
            tr.appendChild(el("td", "", run.run_id));
            var stCell = el("td");
            stCell.appendChild(statusBadge(run.status));
            tr.appendChild(stCell);
            tr.appendChild(el("td", "", run.revision || "—"));
            tr.appendChild(el("td", "ce-num", formatMinutes(run.duration_ms)));
            tr.appendChild(el("td", "ce-num", formatUsd(run.estimated_cost_usd)));
            tbody.appendChild(tr);
          }
          table.appendChild(tbody);
          tableWrap.appendChild(table);
          tablePanel.appendChild(tableWrap);
        }

        wrap.appendChild(tablePanel);
        root.appendChild(wrap);
        notifyResize(ctx, root);
      }).catch(function () {
        if (disposed) {
          return;
        }
        clearNode(root);
        var wrap = el("div", "ce-root");
        wrap.appendChild(el("div", "ce-banner ce-banner-error", t.backendDown));
        root.appendChild(wrap);
        notifyResize(ctx, root);
      });
    }

    loadAndRender();

    var unsubscribe = null;
    if (ctx.events && typeof ctx.events.on === "function") {
      unsubscribe = ctx.events.on("run_finished", function (ev) {
        if (!disposed && (!ev || !ev.data || ev.data.pipeline_id === pipelineId)) {
          loadAndRender();
        }
      });
    }

    return function cleanup() {
      disposed = true;
      if (typeof unsubscribe === "function") {
        unsubscribe();
      }
    };
  }

  function renderRunPanel(root, ctx) {
    var t = getMessages(ctx.lang);
    var disposed = false;
    var data = ctx && ctx.data && typeof ctx.data === "object" ? ctx.data : {};
    var run = data.run && typeof data.run === "object" ? data.run : null;
    var initialJobs = Array.isArray(data.jobs) ? data.jobs : [];
    var runId = run && run.id ? String(run.id) : "";
    var pipelineId = run && run.pipeline_id ? String(run.pipeline_id) : "";
    var pipelineName = run && run.pipeline_name ? String(run.pipeline_name) : "";

    if (!run && initialJobs.length === 0) {
      clearNode(root);
      var emptyWrap = el("div", "ce-root ce-root-compact");
      emptyWrap.appendChild(el("div", "ce-empty", t.unknownRun));
      root.appendChild(emptyWrap);
      notifyResize(ctx, root, { minH: 140, maxH: 320, fallback: 160 });
      return function () {};
    }

    function loadAndRender() {
      if (disposed) {
        return;
      }
      clearNode(root);
      var loadingWrap = el("div", "ce-root ce-root-compact");
      loadingWrap.appendChild(el("div", "ce-empty", t.loading));
      root.appendChild(loadingWrap);

      var backendPath = pipelineId
        ? "/v1/cost?pipeline_id=" + encodeURIComponent(pipelineId)
        : "/v1/summary";
      var backendPromise = ctx.api && typeof ctx.api.backend === "function"
        ? ctx.api.backend(backendPath).catch(function () { return null; })
        : Promise.resolve(null);

      var jobsPromise = (initialJobs.length === 0 && runId && ctx.api && typeof ctx.api.fetch === "function")
        ? ctx.api.fetch("/api/v1/runs/" + encodeURIComponent(runId) + "/jobs").catch(function () { return null; })
        : Promise.resolve(null);

      Promise.all([backendPromise, jobsPromise]).then(function (results) {
        if (disposed) {
          return;
        }
        var backendRes = results[0];
        var jobsRes = results[1];
        var costData = backendRes && backendRes.json && typeof backendRes.json === "object" ? backendRes.json : null;

        var fetchedJobs = jobsRes && jobsRes.status === 200
          ? extractArrayFromPayload(jobsRes.json, "jobs")
          : [];
        var jobs = initialJobs.length > 0 ? initialJobs : fetchedJobs;

        var costPerMinute = costData && typeof costData.cost_per_minute === "number" && isFinite(costData.cost_per_minute)
          ? costData.cost_per_minute
          : null;

        var matchedRun = null;
        if (costData && Array.isArray(costData.runs) && runId) {
          for (var m = 0; m < costData.runs.length; m += 1) {
            if (costData.runs[m] && String(costData.runs[m].run_id) === runId) {
              matchedRun = costData.runs[m];
              break;
            }
          }
        }

        var stepEntries = [];
        var sumJobsDurationMs = 0;
        for (var j = 0; j < jobs.length; j += 1) {
          var job = jobs[j];
          if (!job || typeof job !== "object") {
            continue;
          }
          var stepDur = resolveJobDurationMs(job);
          sumJobsDurationMs += stepDur;
          stepEntries.push({
            label: String(job.step_key || job.name || job.id || ("step-" + (j + 1))),
            status: job.status || "unknown",
            durationMs: stepDur
          });
        }

        var runDurationMs = resolveRunDurationMs(run, matchedRun, sumJobsDurationMs);
        var runCostUsd = null;
        if (matchedRun && typeof matchedRun.estimated_cost_usd === "number" && isFinite(matchedRun.estimated_cost_usd)) {
          runCostUsd = matchedRun.estimated_cost_usd;
        } else if (costPerMinute !== null) {
          runCostUsd = (runDurationMs / 60000) * costPerMinute;
        }

        clearNode(root);
        var wrap = el("div", "ce-root ce-root-compact");

        var header = el("div", "ce-header");
        var titleGroup = el("div", "ce-title-group");
        titleGroup.appendChild(el("h2", "ce-title-sm", t.runPanelTitle));

        var subRow = el("div", "ce-subtitle-row");
        if (runId) {
          subRow.appendChild(el("span", "ce-mono", runId));
        }
        if (run && run.status) {
          subRow.appendChild(statusBadge(run.status));
        }
        if (pipelineName || pipelineId) {
          subRow.appendChild(el("span", "", pipelineName || pipelineId));
        }
        subRow.appendChild(el("span", "ce-pill", matchedRun ? t.recordedBadge : t.estimatedBadge));
        titleGroup.appendChild(subRow);
        header.appendChild(titleGroup);

        var actions = el("div", "ce-actions");
        var refreshBtn = el("button", "ce-btn ce-btn-sm", t.refresh);
        refreshBtn.type = "button";
        refreshBtn.addEventListener("click", loadAndRender);
        actions.appendChild(refreshBtn);
        header.appendChild(actions);
        wrap.appendChild(header);

        if (!costData) {
          wrap.appendChild(el("div", "ce-banner ce-banner-error", t.backendDown));
        }

        var grid = el("div", "ce-grid ce-grid-compact");
        grid.appendChild(makeMetricCard(
          t.runCost,
          runCostUsd !== null ? formatUsd(runCostUsd) : "—",
          { compact: true }
        ));
        grid.appendChild(makeMetricCard(
          t.runDuration,
          formatDurationCompact(runDurationMs, t),
          { compact: true }
        ));
        grid.appendChild(makeMetricCard(
          t.runRate,
          costPerMinute !== null ? (formatUsd(costPerMinute) + t.perMinute) : "—",
          { compact: true }
        ));
        grid.appendChild(makeMetricCard(
          t.runStepsCount,
          String(stepEntries.length),
          { compact: true }
        ));
        wrap.appendChild(grid);

        var stepsPanel = el("section", "ce-panel ce-panel-compact");
        stepsPanel.appendChild(el("h3", "ce-panel-title", t.stepsTableTitle));

        if (stepEntries.length === 0) {
          stepsPanel.appendChild(el("div", "ce-empty", t.noSteps));
        } else {
          var tableWrap = el("div", "ce-table-wrap");
          var table = el("table", "ce-table ce-table-compact");
          var thead = el("thead");
          var headRow = el("tr");
          headRow.appendChild(el("th", "", t.colStep));
          headRow.appendChild(el("th", "", t.colStatus));
          headRow.appendChild(el("th", "ce-num", t.colStepDuration));
          headRow.appendChild(el("th", "ce-num", t.colStepCost));
          thead.appendChild(headRow);
          table.appendChild(thead);

          var tbody = el("tbody");
          for (var s = 0; s < stepEntries.length; s += 1) {
            var step = stepEntries[s];
            var stepCost = null;
            if (runCostUsd !== null && sumJobsDurationMs > 0) {
              stepCost = runCostUsd * (step.durationMs / sumJobsDurationMs);
            } else if (costPerMinute !== null) {
              stepCost = (step.durationMs / 60000) * costPerMinute;
            }

            var tr = el("tr");
            tr.appendChild(el("td", "ce-mono", step.label));
            var stCell = el("td");
            stCell.appendChild(statusBadge(step.status));
            tr.appendChild(stCell);
            tr.appendChild(el("td", "ce-num", formatDurationCompact(step.durationMs, t)));
            tr.appendChild(el("td", "ce-num", stepCost !== null ? formatUsd(stepCost) : "—"));
            tbody.appendChild(tr);
          }
          table.appendChild(tbody);
          tableWrap.appendChild(table);
          stepsPanel.appendChild(tableWrap);
        }

        wrap.appendChild(stepsPanel);
        root.appendChild(wrap);
        notifyResize(ctx, root, { minH: 200, maxH: 1800, fallback: 320 });
      }).catch(function () {
        if (disposed) {
          return;
        }
        clearNode(root);
        var errWrap = el("div", "ce-root ce-root-compact");
        errWrap.appendChild(el("div", "ce-banner ce-banner-error", t.backendDown));
        root.appendChild(errWrap);
        notifyResize(ctx, root, { minH: 160, maxH: 480, fallback: 200 });
      });
    }

    loadAndRender();

    var unsubscribe = null;
    if (ctx.events && typeof ctx.events.on === "function") {
      unsubscribe = ctx.events.on("run_finished", function (ev) {
        if (disposed) {
          return;
        }
        var payload = ev && ev.data && typeof ev.data === "object" ? ev.data : ev;
        var matchesRun = !payload || !runId || !payload.run_id || String(payload.run_id) === runId;
        var matchesPipeline = !payload || !pipelineId || !payload.pipeline_id || String(payload.pipeline_id) === pipelineId;
        if (matchesRun || matchesPipeline) {
          loadAndRender();
        }
      });
    }

    return function cleanup() {
      disposed = true;
      if (typeof unsubscribe === "function") {
        unsubscribe();
      }
    };
  }

  function renderHomeCard(root, ctx) {
    var t = getMessages(ctx.lang);
    var disposed = false;
    var hostSummary = ctx && ctx.data && ctx.data.summary && typeof ctx.data.summary === "object"
      ? ctx.data.summary
      : null;

    function openExplorer() {
      if (typeof ctx.navigate === "function") {
        ctx.navigate("#/x/cost-explorer/");
      }
    }

    function loadAndRender() {
      if (disposed) {
        return;
      }
      clearNode(root);
      var loadingWrap = el("div", "ce-home");
      loadingWrap.appendChild(el("div", "ce-empty", t.loading));
      root.appendChild(loadingWrap);

      ctx.api.backend("/v1/summary").then(function (summaryRes) {
        if (disposed) {
          return;
        }
        var summary = summaryRes && summaryRes.json && typeof summaryRes.json === "object"
          ? summaryRes.json
          : null;

        clearNode(root);
        var wrap = el("div", "ce-home");

        if (!summary) {
          wrap.appendChild(el("div", "ce-banner ce-banner-error", t.backendDown));
          var errFooter = el("div", "ce-home-footer");
          errFooter.appendChild(el("span", "ce-home-footnote", ""));
          var errCta = el("button", "ce-btn ce-btn-cta", t.homeOpenExplorer);
          errCta.type = "button";
          errCta.addEventListener("click", openExplorer);
          errFooter.appendChild(errCta);
          wrap.appendChild(errFooter);
          root.appendChild(wrap);
          notifyResize(ctx, root, { minH: 150, maxH: 340, fallback: 200 });
          return;
        }

        var costMeta = formatUsd(summary.cost_per_minute) + t.perMinute;
        var runsMetaParts = [];
        if (hostSummary && typeof hostSummary.runs_24h === "number" && isFinite(hostSummary.runs_24h)) {
          runsMetaParts.push(
            String(hostSummary.runs_24h) + " " + (hostSummary.runs_24h === 1 ? t.homeRun24h : t.homeRuns24h)
          );
        }
        if (hostSummary && typeof hostSummary.pipelines_total === "number" && isFinite(hostSummary.pipelines_total)) {
          runsMetaParts.push(
            String(hostSummary.pipelines_total) + " " +
            (hostSummary.pipelines_total === 1 ? t.homePipelineSingular : t.homePipelinesCount)
          );
        }

        var kpis = el("div", "ce-home-kpis");
        kpis.appendChild(makeMetricCard(
          t.totalCost,
          formatUsd(summary.total_cost_usd),
          { compact: true, meta: costMeta }
        ));
        kpis.appendChild(makeMetricCard(
          t.totalRuns,
          String(summary.total_runs || 0),
          { compact: true, meta: runsMetaParts.join(" · ") }
        ));
        wrap.appendChild(kpis);

        var rawPipelines = Array.isArray(summary.pipelines) ? summary.pipelines.slice() : [];
        rawPipelines.sort(function (a, b) {
          var ca = a && typeof a.total_cost_usd === "number" ? a.total_cost_usd : 0;
          var cb = b && typeof b.total_cost_usd === "number" ? b.total_cost_usd : 0;
          return cb - ca;
        });
        var topPipelines = rawPipelines.slice(0, 3);

        var section = el("div", "ce-home-section");
        var sectionHead = el("div", "ce-home-section-head");
        sectionHead.appendChild(el("h3", "ce-home-section-title", t.homeTopPipelines));
        if (summary.source === "demo") {
          sectionHead.appendChild(el("span", "ce-pill", t.homeDemoTag));
        }
        section.appendChild(sectionHead);

        if (topPipelines.length === 0) {
          section.appendChild(el("div", "ce-home-empty", t.homeNoPipelines));
        } else {
          var list = el("ul", "ce-home-list");
          for (var i = 0; i < topPipelines.length; i += 1) {
            (function (item) {
              var li = el("li", "ce-home-item");
              var pId = item && item.pipeline_id ? String(item.pipeline_id) : "";
              var pName = (item && (item.pipeline_name || item.pipeline_id)) || "—";

              var pipeBtn = el("button", "ce-home-pipe-btn", pName);
              pipeBtn.type = "button";
              pipeBtn.addEventListener("click", function () {
                if (pId && typeof ctx.navigate === "function") {
                  ctx.navigate("#/pipelines/" + encodeURIComponent(pId));
                }
              });
              li.appendChild(pipeBtn);

              var meta = el("span", "ce-home-item-meta");
              var runCnt = item && typeof item.run_count === "number" && isFinite(item.run_count) ? item.run_count : 0;
              meta.appendChild(el(
                "span",
                "ce-home-item-runs",
                String(runCnt) + " " + (runCnt === 1 ? t.homeRunUnitSingular : t.homeRunsUnit)
              ));
              meta.appendChild(el("span", "ce-home-item-cost ce-num", formatUsd(item.total_cost_usd)));
              li.appendChild(meta);
              list.appendChild(li);
            })(topPipelines[i]);
          }
          section.appendChild(list);
        }
        wrap.appendChild(section);

        var footer = el("div", "ce-home-footer");
        footer.appendChild(el(
          "span",
          "ce-home-footnote",
          formatMinutes(summary.total_duration_ms) + " " + t.minutesUnit
        ));

        var explorerBtn = el("button", "ce-btn ce-btn-cta", t.homeOpenExplorer);
        explorerBtn.type = "button";
        explorerBtn.addEventListener("click", openExplorer);
        footer.appendChild(explorerBtn);
        wrap.appendChild(footer);

        root.appendChild(wrap);
        notifyResize(ctx, root, { minH: 180, maxH: 340, fallback: 280 });
      }).catch(function () {
        if (disposed) {
          return;
        }
        clearNode(root);
        var wrap = el("div", "ce-home");
        wrap.appendChild(el("div", "ce-banner ce-banner-error", t.backendDown));
        var errFooter = el("div", "ce-home-footer");
        errFooter.appendChild(el("span", "ce-home-footnote", ""));
        var errCta = el("button", "ce-btn ce-btn-cta", t.homeOpenExplorer);
        errCta.type = "button";
        errCta.addEventListener("click", openExplorer);
        errFooter.appendChild(errCta);
        wrap.appendChild(errFooter);
        root.appendChild(wrap);
        notifyResize(ctx, root, { minH: 150, maxH: 340, fallback: 200 });
      });
    }

    loadAndRender();

    var unsubscribe = null;
    if (ctx.events && typeof ctx.events.on === "function") {
      unsubscribe = ctx.events.on("run_finished", function () {
        if (!disposed) {
          loadAndRender();
        }
      });
    }

    return function cleanup() {
      disposed = true;
      if (typeof unsubscribe === "function") {
        unsubscribe();
      }
    };
  }

  if (window.WallyPluginSDK && typeof window.WallyPluginSDK.definePlugin === "function") {
    window.WallyPluginSDK.definePlugin({
      id: "cost-explorer",
      extensions: {
        "costs-page": renderCostsPage,
        "pipeline-costs": renderPipelineTab,
        "run-cost-panel": renderRunPanel,
        "home-cost-summary": renderHomeCard
      }
    });
  }
})();
