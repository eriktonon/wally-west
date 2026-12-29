(function () {
  "use strict";

  var MAX_PREVIEW_CHARS = 65536;

  var I18N = {
    "pt-BR": {
      title: "Inspetor de Artefatos & Relatórios",
      subtitle: "Lista artefatos arquivados pelos steps desta execução e analisa relatórios SARIF/Trivy, SBOM CycloneDX e Terraform Plan.",
      refresh: "Atualizar",
      kpiSteps: "Steps na Run",
      kpiArtifacts: "Artefatos Arquivados",
      kpiBytes: "Volume Total",
      colStep: "Step",
      colFile: "Arquivo",
      colSize: "Tamanho",
      colSha: "SHA-256",
      colAction: "Ação",
      inspect: "Inspecionar",
      inspecting: "Lendo…",
      close: "Fechar",
      loading: "Consultando steps e artefatos da execução…",
      empty: "Nenhum artefato arquivado pelos steps desta execução.",
      noRun: "Execução não informada no contexto do painel.",
      errLoad: "Não foi possível listar os artefatos desta execução.",
      errRead: "Falha ao ler o conteúdo do artefato.",
      truncated: "Exibindo os primeiros 64 KiB do artefato.",
      verifiedSha: "SHA-256 verificado:",
      kindSarif: "Relatório SARIF",
      kindTrivy: "Scan Trivy",
      kindSbom: "SBOM CycloneDX",
      kindTfPlan: "Terraform Plan",
      kindJunit: "Relatório JUnit",
      kindJson: "Documento JSON",
      kindText: "Texto / Log",
      findingsTotal: "Apontamentos",
      sevError: "Crítico / Erro",
      sevWarn: "Alerta / Médio",
      sevNote: "Nota / Baixo",
      sbomComponents: "Componentes",
      sbomSpec: "Especificação",
      sbomLibraries: "Bibliotecas",
      sbomContainers: "Containers / Apps",
      tfAdd: "Criar (+)",
      tfChange: "Alterar (~)",
      tfDelete: "Destruir (-)",
      tfNoop: "Sem mudança"
    },
    en: {
      title: "Artifact & Report Inspector",
      subtitle: "Lists step artifacts archived in this run and analyzes SARIF/Trivy findings, CycloneDX SBOMs and Terraform Plans.",
      refresh: "Refresh",
      kpiSteps: "Run Steps",
      kpiArtifacts: "Archived Artifacts",
      kpiBytes: "Total Volume",
      colStep: "Step",
      colFile: "File",
      colSize: "Size",
      colSha: "SHA-256",
      colAction: "Action",
      inspect: "Inspect",
      inspecting: "Reading…",
      close: "Close",
      loading: "Loading run steps and archived artifacts…",
      empty: "No step artifacts archived for this run.",
      noRun: "No run context provided to panel.",
      errLoad: "Could not list artifacts for this run.",
      errRead: "Failed to read artifact payload.",
      truncated: "Showing the first 64 KiB of artifact content.",
      verifiedSha: "Verified SHA-256:",
      kindSarif: "SARIF Report",
      kindTrivy: "Trivy Scan",
      kindSbom: "CycloneDX SBOM",
      kindTfPlan: "Terraform Plan",
      kindJunit: "JUnit Report",
      kindJson: "JSON Document",
      kindText: "Plain Text",
      findingsTotal: "Total Findings",
      sevError: "Critical / Error",
      sevWarn: "Warning / Medium",
      sevNote: "Note / Low",
      sbomComponents: "Components",
      sbomSpec: "Spec Version",
      sbomLibraries: "Libraries",
      sbomContainers: "Containers / Apps",
      tfAdd: "To Add (+)",
      tfChange: "To Change (~)",
      tfDelete: "To Destroy (-)",
      tfNoop: "Unchanged"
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

  function formatBytes(bytes) {
    var n = Number(bytes);
    if (!isFinite(n) || n <= 0) return "0 B";
    if (n < 1024) return Math.round(n) + " B";
    if (n < 1024 * 1024) return (n / 1024).toFixed(1) + " KiB";
    return (n / (1024 * 1024)).toFixed(2) + " MiB";
  }

  function notifyResize(ctx, root, fallback) {
    if (!ctx || !ctx.ui || typeof ctx.ui.resize !== "function") return;
    var h = (root && root.scrollHeight) ? root.scrollHeight + 28 : (fallback || 280);
    ctx.ui.resize(Math.max(160, Math.min(1800, h)));
  }

  function mapWithConcurrency(items, limit, worker) {
    var results = new Array(items.length);
    var nextIdx = 0;
    function next() {
      if (nextIdx >= items.length) return Promise.resolve();
      var current = nextIdx;
      nextIdx += 1;
      return Promise.resolve(worker(items[current], current)).then(function (val) {
        results[current] = val;
        return next();
      });
    }
    var lanes = [];
    var count = Math.min(limit, items.length);
    for (var i = 0; i < count; i += 1) {
      lanes.push(next());
    }
    return Promise.all(lanes).then(function () { return results; });
  }

  function classifyAndSummarizePayload(fileName, rawText, t) {
    var trimmed = String(rawText || "").trim();
    var lowerName = String(fileName || "").toLowerCase();
    var parsed = null;

    if (trimmed.charAt(0) === "{" || trimmed.charAt(0) === "[") {
      try {
        parsed = JSON.parse(trimmed);
      } catch (_e) {
        parsed = null;
      }
    }

    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
      // 1. SARIF 2.1.0
      if (Array.isArray(parsed.runs) && (String(parsed.$schema || "").toLowerCase().indexOf("sarif") >= 0 || parsed.version === "2.1.0" || lowerName.indexOf(".sarif") >= 0)) {
        var total = 0;
        var errors = 0;
        var warnings = 0;
        var notes = 0;
        var highlights = [];
        for (var r = 0; r < parsed.runs.length; r += 1) {
          var runObj = parsed.runs[r] || {};
          var driverName = (runObj.tool && runObj.tool.driver && runObj.tool.driver.name) ? String(runObj.tool.driver.name) : "SARIF";
          var resList = Array.isArray(runObj.results) ? runObj.results : [];
          for (var j = 0; j < resList.length; j += 1) {
            var item = resList[j] || {};
            total += 1;
            var lvl = String(item.level || "warning").toLowerCase();
            if (lvl === "error") errors += 1;
            else if (lvl === "note" || lvl === "none") notes += 1;
            else warnings += 1;
            if (highlights.length < 6) {
              var ruleId = item.ruleId ? String(item.ruleId) : driverName;
              var msgTxt = (item.message && item.message.text) ? String(item.message.text) : "";
              highlights.push("[" + lvl.toUpperCase() + "] " + ruleId + (msgTxt ? ": " + msgTxt.slice(0, 140) : ""));
            }
          }
        }
        return {
          kindLabel: t.kindSarif,
          badgeTone: errors > 0 ? "wp-badge-bad" : (warnings > 0 ? "wp-badge-warn" : "wp-badge-ok"),
          stats: [
            { label: t.findingsTotal, value: String(total), cls: "" },
            { label: t.sevError, value: String(errors), cls: errors > 0 ? "ai-val-bad" : "" },
            { label: t.sevWarn, value: String(warnings), cls: warnings > 0 ? "ai-val-warn" : "" },
            { label: t.sevNote, value: String(notes), cls: "" }
          ],
          highlights: highlights,
          formattedText: JSON.stringify(parsed, null, 2)
        };
      }

      // 2. Trivy JSON report
      if (Array.isArray(parsed.Results) && (parsed.SchemaVersion != null || parsed.ArtifactName || lowerName.indexOf("trivy") >= 0)) {
        var tvTotal = 0;
        var tvCritHigh = 0;
        var tvMed = 0;
        var tvLow = 0;
        var tvItems = [];
        for (var tr = 0; tr < parsed.Results.length; tr += 1) {
          var targetObj = parsed.Results[tr] || {};
          var vulns = Array.isArray(targetObj.Vulnerabilities) ? targetObj.Vulnerabilities : [];
          var misconfigs = Array.isArray(targetObj.Misconfigurations) ? targetObj.Misconfigurations : [];
          var combined = vulns.concat(misconfigs);
          for (var vi = 0; vi < combined.length; vi += 1) {
            var v = combined[vi] || {};
            tvTotal += 1;
            var sev = String(v.Severity || "UNKNOWN").toUpperCase();
            if (sev === "CRITICAL" || sev === "HIGH") tvCritHigh += 1;
            else if (sev === "MEDIUM") tvMed += 1;
            else tvLow += 1;
            if (tvItems.length < 6) {
              var idStr = String(v.VulnerabilityID || v.ID || "FINDING");
              var pkgStr = v.PkgName ? (" (" + v.PkgName + ")") : "";
              tvItems.push("[" + sev + "] " + idStr + pkgStr + (v.Title ? " — " + String(v.Title).slice(0, 110) : ""));
            }
          }
        }
        return {
          kindLabel: t.kindTrivy,
          badgeTone: tvCritHigh > 0 ? "wp-badge-bad" : (tvMed > 0 ? "wp-badge-warn" : "wp-badge-ok"),
          stats: [
            { label: t.findingsTotal, value: String(tvTotal), cls: "" },
            { label: t.sevError, value: String(tvCritHigh), cls: tvCritHigh > 0 ? "ai-val-bad" : "" },
            { label: t.sevWarn, value: String(tvMed), cls: tvMed > 0 ? "ai-val-warn" : "" },
            { label: t.sevNote, value: String(tvLow), cls: "" }
          ],
          highlights: tvItems,
          formattedText: JSON.stringify(parsed, null, 2)
        };
      }

      // 3. CycloneDX SBOM
      if (String(parsed.bomFormat || "").toLowerCase() === "cyclonedx" || (parsed.specVersion && Array.isArray(parsed.components))) {
        var comps = Array.isArray(parsed.components) ? parsed.components : [];
        var libsCount = 0;
        var appContCount = 0;
        var compPreview = [];
        for (var ci = 0; ci < comps.length; ci += 1) {
          var c = comps[ci] || {};
          var cType = String(c.type || "library").toLowerCase();
          if (cType === "library") libsCount += 1;
          else appContCount += 1;
          if (compPreview.length < 6 && c.name) {
            compPreview.push(String(c.name) + (c.version ? "@" + String(c.version) : "") + " [" + cType + "]");
          }
        }
        return {
          kindLabel: t.kindSbom,
          badgeTone: "wp-badge-ok",
          stats: [
            { label: t.sbomComponents, value: String(comps.length), cls: "" },
            { label: t.sbomSpec, value: String(parsed.specVersion || "1.x"), cls: "" },
            { label: t.sbomLibraries, value: String(libsCount), cls: "" },
            { label: t.sbomContainers, value: String(appContCount), cls: "" }
          ],
          highlights: compPreview,
          formattedText: JSON.stringify(parsed, null, 2)
        };
      }

      // 4. Terraform Plan JSON
      if (Array.isArray(parsed.resource_changes)) {
        var tfAdd = 0;
        var tfChange = 0;
        var tfDel = 0;
        var tfNoop = 0;
        var tfLines = [];
        for (var ti = 0; ti < parsed.resource_changes.length; ti += 1) {
          var rc = parsed.resource_changes[ti] || {};
          var acts = (rc.change && Array.isArray(rc.change.actions)) ? rc.change.actions : [];
          var hasCreate = acts.indexOf("create") >= 0;
          var hasDelete = acts.indexOf("delete") >= 0;
          var hasUpdate = acts.indexOf("update") >= 0;
          if (hasCreate && hasDelete) {
            tfAdd += 1;
            tfDel += 1;
          } else if (hasCreate) {
            tfAdd += 1;
          } else if (hasDelete) {
            tfDel += 1;
          } else if (hasUpdate) {
            tfChange += 1;
          } else {
            tfNoop += 1;
          }
          if ((hasCreate || hasDelete || hasUpdate) && tfLines.length < 6) {
            tfLines.push("[" + acts.join("+") + "] " + String(rc.address || rc.type || "resource"));
          }
        }
        return {
          kindLabel: t.kindTfPlan,
          badgeTone: tfDel > 0 ? "wp-badge-warn" : "wp-badge-ok",
          stats: [
            { label: t.tfAdd, value: String(tfAdd), cls: tfAdd > 0 ? "ai-val-ok" : "" },
            { label: t.tfChange, value: String(tfChange), cls: tfChange > 0 ? "ai-val-warn" : "" },
            { label: t.tfDelete, value: String(tfDel), cls: tfDel > 0 ? "ai-val-bad" : "" },
            { label: t.tfNoop, value: String(tfNoop), cls: "" }
          ],
          highlights: tfLines,
          formattedText: JSON.stringify(parsed, null, 2)
        };
      }
    }

    if (parsed !== null) {
      return {
        kindLabel: t.kindJson,
        badgeTone: "",
        stats: [],
        highlights: [],
        formattedText: JSON.stringify(parsed, null, 2)
      };
    }

    var isXmlJunit = lowerName.indexOf(".xml") >= 0 && trimmed.indexOf("<testsuite") >= 0;
    return {
      kindLabel: isXmlJunit ? t.kindJunit : t.kindText,
      badgeTone: "",
      stats: [],
      highlights: [],
      formattedText: String(rawText || "")
    };
  }

  function resolveJobsForRun(fetchApi, runId, contextJobs) {
    var byId = Object.create(null);
    var ordered = [];

    function addJob(id, stepKey, status) {
      var cleanId = String(id || "").trim();
      if (!cleanId) return;
      if (!byId[cleanId]) {
        var entry = { id: cleanId, step_key: String(stepKey || cleanId), status: String(status || "") };
        byId[cleanId] = entry;
        ordered.push(entry);
      }
    }

    if (Array.isArray(contextJobs)) {
      for (var i = 0; i < contextJobs.length; i += 1) {
        var cj = contextJobs[i];
        if (cj && cj.id) addJob(cj.id, cj.step_key, cj.status);
      }
    }

    if (ordered.length > 0) {
      return Promise.resolve(ordered);
    }

    return fetchApi("/api/v1/runs/" + encodeURIComponent(runId)).then(function (res) {
      var doc = (res && res.json) || {};
      var steps = Array.isArray(doc.steps) ? doc.steps : [];
      for (var s = 0; s < steps.length; s += 1) {
        var st = steps[s];
        if (st && st.job_id) addJob(st.job_id, st.key || st.name, st.status);
      }
      if (ordered.length > 0) return ordered;
      return fetchApi("/api/v1/jobs", { query: { include_log: "false" } }).then(function (jRes) {
        var list = (jRes && jRes.json && Array.isArray(jRes.json.data)) ? jRes.json.data : [];
        for (var k = 0; k < list.length; k += 1) {
          var j = list[k];
          if (j && (j.trigger_id === runId || j.run_id === runId) && !j.superseded) {
            addJob(j.id, j.step_key, j.status);
          }
        }
        return ordered;
      });
    });
  }

  function mountRunArtifactsInspector(root, ctx) {
    var disposed = false;
    var locale = pickLocale(ctx);
    var t = I18N[locale] || I18N.en;
    var fetchApi = getFetch(ctx);
    var ctxData = getCtxData(ctx);
    var runObj = (ctxData && ctxData.run) ? ctxData.run : null;
    var runId = runObj && runObj.id ? String(runObj.id) : "";

    var state = {
      loading: true,
      error: "",
      stepsCount: 0,
      artifacts: [],
      selectedKey: "",
      inspectLoadingKey: "",
      inspectError: "",
      inspected: null
    };

    function renderView() {
      if (disposed) return;
      clearNode(root);
      var wrap = el("div", "ai-root");

      var head = el("div", "ai-head");
      var copy = el("div", "ai-head-copy");
      copy.appendChild(el("h3", "ai-title", t.title));
      copy.appendChild(el("p", "ai-sub", t.subtitle));
      head.appendChild(copy);

      var refreshBtn = el("button", "wp-btn", t.refresh);
      refreshBtn.type = "button";
      refreshBtn.disabled = state.loading;
      refreshBtn.addEventListener("click", function () {
        loadArtifacts();
      });
      head.appendChild(refreshBtn);
      wrap.appendChild(head);

      if (!runId || !fetchApi) {
        wrap.appendChild(el("p", "wp-empty", t.noRun));
        root.appendChild(wrap);
        notifyResize(ctx, root, 180);
        return;
      }

      if (state.error) {
        var alertEl = el("div", "wp-alert", state.error);
        alertEl.setAttribute("role", "alert");
        wrap.appendChild(alertEl);
      }

      if (state.loading) {
        wrap.appendChild(el("p", "wp-empty", t.loading));
        root.appendChild(wrap);
        notifyResize(ctx, root, 200);
        return;
      }

      var totalBytes = 0;
      for (var b = 0; b < state.artifacts.length; b += 1) {
        totalBytes += Number(state.artifacts[b].size_bytes) || 0;
      }

      var kpis = el("div", "ai-kpis");
      var k1 = el("div", "ai-kpi");
      k1.appendChild(el("span", "ai-kpi-label", t.kpiSteps));
      k1.appendChild(el("strong", "ai-kpi-val wp-num", String(state.stepsCount)));
      kpis.appendChild(k1);

      var k2 = el("div", "ai-kpi");
      k2.appendChild(el("span", "ai-kpi-label", t.kpiArtifacts));
      k2.appendChild(el("strong", "ai-kpi-val wp-num", String(state.artifacts.length)));
      kpis.appendChild(k2);

      var k3 = el("div", "ai-kpi");
      k3.appendChild(el("span", "ai-kpi-label", t.kpiBytes));
      k3.appendChild(el("strong", "ai-kpi-val wp-num", formatBytes(totalBytes)));
      kpis.appendChild(k3);
      wrap.appendChild(kpis);

      if (state.artifacts.length === 0) {
        wrap.appendChild(el("p", "wp-empty", t.empty));
        root.appendChild(wrap);
        notifyResize(ctx, root, 230);
        return;
      }

      var tableBox = el("div", "ai-table-box wp-table-wrap");
      var table = el("table", "wp-table");
      var thead = el("thead");
      var hr = el("tr");
      hr.appendChild(el("th", "", t.colStep));
      hr.appendChild(el("th", "", t.colFile));
      hr.appendChild(el("th", "wp-num", t.colSize));
      hr.appendChild(el("th", "", t.colSha));
      hr.appendChild(el("th", "wp-num", t.colAction));
      thead.appendChild(hr);
      table.appendChild(thead);

      var tbody = el("tbody");
      for (var i = 0; i < state.artifacts.length; i += 1) {
        (function (art) {
          var key = art.job_id + ":" + art.name;
          var tr = el("tr", state.selectedKey === key ? "ai-row-active" : "");

          var tdStep = el("td");
          tdStep.appendChild(el("code", "wp-mono", art.step_key));
          tr.appendChild(tdStep);

          var tdName = el("td");
          tdName.appendChild(el("span", "wp-mono", art.name));
          tr.appendChild(tdName);

          tr.appendChild(el("td", "wp-num", formatBytes(art.size_bytes)));

          var tdSha = el("td");
          var shortSha = art.sha256 ? String(art.sha256).slice(0, 12) : "—";
          tdSha.appendChild(el("code", "ai-sha", shortSha));
          tr.appendChild(tdSha);

          var tdAct = el("td", "wp-num");
          var isBusy = state.inspectLoadingKey === key;
          var btn = el("button", "wp-btn" + (state.selectedKey === key ? " wp-btn-primary" : ""), isBusy ? t.inspecting : t.inspect);
          btn.type = "button";
          btn.disabled = Boolean(state.inspectLoadingKey);
          btn.addEventListener("click", function () {
            inspectArtifact(art);
          });
          tdAct.appendChild(btn);
          tr.appendChild(tdAct);

          tbody.appendChild(tr);
        })(state.artifacts[i]);
      }
      table.appendChild(tbody);
      tableBox.appendChild(table);
      wrap.appendChild(tableBox);

      if (state.inspectError) {
        var iErr = el("div", "wp-alert", state.inspectError);
        iErr.setAttribute("role", "alert");
        wrap.appendChild(iErr);
      }

      if (state.inspected) {
        var insp = state.inspected;
        var panel = el("section", "ai-inspector");
        var pHead = el("div", "ai-inspector-head");
        var pTitle = el("div", "ai-inspector-title");
        pTitle.appendChild(el("h4", "wp-mono", insp.step_key + " / " + insp.name));
        pTitle.appendChild(el("span", "wp-badge" + (insp.summary.badgeTone ? " " + insp.summary.badgeTone : ""), insp.summary.kindLabel));
        pHead.appendChild(pTitle);

        var closeBtn = el("button", "wp-btn", t.close);
        closeBtn.type = "button";
        closeBtn.addEventListener("click", function () {
          state.selectedKey = "";
          state.inspected = null;
          state.inspectError = "";
          renderView();
        });
        pHead.appendChild(closeBtn);
        panel.appendChild(pHead);

        if (insp.sha256) {
          panel.appendChild(el("div", "ai-sha", t.verifiedSha + " " + insp.sha256));
        }

        if (insp.summary.stats && insp.summary.stats.length > 0) {
          var sGrid = el("div", "ai-summary-grid");
          for (var si = 0; si < insp.summary.stats.length; si += 1) {
            var stObj = insp.summary.stats[si];
            var box = el("div", "ai-summary-stat");
            box.appendChild(el("span", "ai-summary-stat-label", stObj.label));
            box.appendChild(el("strong", "ai-summary-stat-val wp-num" + (stObj.cls ? " " + stObj.cls : ""), stObj.value));
            sGrid.appendChild(box);
          }
          panel.appendChild(sGrid);
        }

        if (insp.summary.highlights && insp.summary.highlights.length > 0) {
          var ul = el("ul", "ai-list");
          for (var hi = 0; hi < insp.summary.highlights.length; hi += 1) {
            ul.appendChild(el("li", "wp-mono", insp.summary.highlights[hi]));
          }
          panel.appendChild(ul);
        }

        var fullText = insp.summary.formattedText || "";
        var truncated = fullText.length > MAX_PREVIEW_CHARS;
        if (truncated) {
          panel.appendChild(el("div", "ai-sub", t.truncated));
        }
        panel.appendChild(el("pre", "ai-pre", truncated ? fullText.slice(0, MAX_PREVIEW_CHARS) : fullText));
        wrap.appendChild(panel);
      }

      root.appendChild(wrap);
      notifyResize(ctx, root, 360);
    }

    function inspectArtifact(art) {
      var key = art.job_id + ":" + art.name;
      state.inspectLoadingKey = key;
      state.inspectError = "";
      renderView();

      fetchApi("/api/v1/jobs/" + encodeURIComponent(art.job_id) + "/artifacts/" + encodeURIComponent(art.name))
        .then(function (res) {
          if (disposed) return;
          state.inspectLoadingKey = "";
          if (!res || res.status !== 200) {
            state.inspectError = t.errRead + " (HTTP " + String((res && res.status) || 0) + ")";
            renderView();
            return;
          }
          var rawPayload = res.json !== undefined ? JSON.stringify(res.json, null, 2) : String(res.text || "");
          var hdrSha = (res.headers && res.headers["x-wally-sha256"]) ? String(res.headers["x-wally-sha256"]) : String(art.sha256 || "");
          state.selectedKey = key;
          state.inspected = {
            job_id: art.job_id,
            step_key: art.step_key,
            name: art.name,
            sha256: hdrSha,
            summary: classifyAndSummarizePayload(art.name, rawPayload, t)
          };
          renderView();
        })
        .catch(function (err) {
          if (disposed) return;
          state.inspectLoadingKey = "";
          state.inspectError = (err && err.message) ? err.message : t.errRead;
          renderView();
        });
    }

    function loadArtifacts() {
      if (!runId || !fetchApi) {
        state.loading = false;
        renderView();
        return;
      }
      state.loading = true;
      state.error = "";
      renderView();

      resolveJobsForRun(fetchApi, runId, ctxData.jobs)
        .then(function (jobs) {
          state.stepsCount = jobs.length;
          return mapWithConcurrency(jobs, 3, function (job) {
            return fetchApi("/api/v1/jobs/" + encodeURIComponent(job.id) + "/artifacts")
              .then(function (res) {
                var items = (res && res.json && Array.isArray(res.json.data)) ? res.json.data : [];
                var out = [];
                for (var idx = 0; idx < items.length; idx += 1) {
                  var it = items[idx];
                  if (it && it.name) {
                    out.push({
                      job_id: job.id,
                      step_key: job.step_key || job.id,
                      name: String(it.name),
                      size_bytes: Number(it.size_bytes) || 0,
                      sha256: it.sha256 ? String(it.sha256) : ""
                    });
                  }
                }
                return out;
              })
              .catch(function () {
                return [];
              });
          });
        })
        .then(function (nested) {
          if (disposed) return;
          var flat = [];
          for (var n = 0; n < nested.length; n += 1) {
            var arr = nested[n] || [];
            for (var m = 0; m < arr.length; m += 1) {
              flat.push(arr[m]);
            }
          }
          state.artifacts = flat;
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

    loadArtifacts();

    return function cleanup() {
      disposed = true;
    };
  }

  if (window.WallyPluginSDK && typeof window.WallyPluginSDK.definePlugin === "function") {
    window.WallyPluginSDK.definePlugin({
      id: "artifact-inspector",
      extensions: {
        "job-artifacts-inspector": mountRunArtifactsInspector
      }
    });
  }
})();
