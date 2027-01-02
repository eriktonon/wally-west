/* ==========================================================================
   Estação #/queue — Frota de Runners, Slots Escopados, Tags runs_on & Fila
   ========================================================================== */

function runnerStatusMeta(runner) {
  const rawStatus = String((runner && runner.status) || "online").toLowerCase();
  const rawState = String((runner && runner.state) || "active").toLowerCase();
  if (rawStatus === "offline") {
    return { label: "Offline", pillCls: "pill-failed", glyph: "failed", isOnline: false, isDraining: false };
  }
  if (rawStatus === "draining" || rawState === "draining") {
    return { label: wwText("Drenando", "Draining"), pillCls: "pill-waiting_approval", glyph: "waiting_approval", isOnline: true, isDraining: true };
  }
  return { label: "Online", pillCls: "pill-succeeded", glyph: "succeeded", isOnline: true, isDraining: false };
}

function jobHasUnmatchedRunsOn(job) {
  if (!job || job.status !== "queued") return false;
  if (job.unmatched_runs_on === true) return true;
  const reqTags = Array.isArray(job.runs_on) ? job.runs_on.filter(Boolean) : [];
  if (!reqTags.length) return false;
  const matches = matchingOnlineRunnersForTags(reqTags);
  return matches.length === 0;
}

function runnerSlotsGridHtml(runner, runningJobs) {
  const totalSlots = Math.max(0, Number(runner.slots) || 0);
  if (totalSlots < 1) return "";
  const rId = String(runner.id || "embedded");
  const isEmbedded = runner.kind === "embedded";
  const matchingJobs = runningJobs.filter((job) => {
    if (job.runner_id) return String(job.runner_id) === rId;
    return isEmbedded;
  });

  const slotMap = new Map();
  const unassigned = [];
  matchingJobs.forEach((job) => {
    if (Number.isInteger(job.scheduler_slot) && job.scheduler_slot >= 0 && job.scheduler_slot < totalSlots && !slotMap.has(job.scheduler_slot)) {
      slotMap.set(job.scheduler_slot, job);
    } else {
      unassigned.push(job);
    }
  });
  for (let i = 0; i < totalSlots && unassigned.length; i += 1) {
    if (!slotMap.has(i)) slotMap.set(i, unassigned.shift());
  }

  const tiles = [];
  for (let i = 0; i < totalSlots; i += 1) {
    const label = String(i).padStart(2, "0");
    const scopedId = `${rId}:${label}`;
    const job = slotMap.get(i);
    if (job) {
      const pName = pipelineNameOf(job.pipeline_id);
      const since = job.started_at || job.inserted_at;
      tiles.push(`<button type="button" class="slot-tile is-busy" data-action="open-slot-job" data-trigger="${esc(job.trigger_id || job.id)}" data-pipeline="${esc(job.pipeline_id)}" data-job="${esc(job.id)}" data-step="${esc(job.step_key)}" data-focus-id="slot-${esc(rId)}-${i}" aria-label="${wwText("Slot", "Slot")} ${esc(scopedId)} ${wwText("ocupado por", "busy with")} ${esc(pName)}:${esc(job.step_key)}. ${wwText("Abrir log.", "Open log.")}">
        <span class="slot-top"><span title="${esc(scopedId)}">SLOT ${label}</span><span class="slot-state"><i class="slot-dot" aria-hidden="true"></i>${wwText("Em uso", "Busy")}</span></span>
        <strong>${esc(pName)}:${esc(job.step_key)}</strong>
        <small>${since ? `${wwText("Início", "Started")} ${esc(relativeTime(since))}` : wwText("Executando", "Running")}</small>
      </button>`);
    } else {
      tiles.push(`<div class="slot-tile is-free" data-slot-key="${esc(scopedId)}">
        <span class="slot-top"><span title="${esc(scopedId)}">SLOT ${label}</span><span class="slot-state"><i class="slot-dot" aria-hidden="true"></i>${wwText("Livre", "Free")}</span></span>
        <strong>${wwText("Disponível", "Available")}</strong>
        <small>${runnerStatusMeta(runner).isDraining ? wwText("Em drenagem", "Draining") : wwText("Pronto para despacho", "Ready to dispatch")}</small>
      </div>`);
    }
  }

  return `<div class="slot-grid runner-slot-grid">${tiles.join("")}</div>`;
}

function slotMapHtml(totalSlots, runningJobs, queuedCount, waitingCount) {
  const runners = effectiveRunnersList();
  if (!runners.length && (!Number.isInteger(totalSlots) || totalSlots < 1)) return "";
  const cards = runners.map((r) => runnerCardHtml(r, runningJobs)).join("");
  const summary = `${runningJobs.length} ${wwText("em execução", "running")} · ${queuedCount} ${wwText("na fila", "queued")} · ${waitingCount} ${wwText("em gate", "in gate")}`;
  return `<section class="fleet-section" aria-label="${wwText("Frota de runners e slots escopados", "Runner fleet and scoped slots")}">
    <div class="fleet-section-head">
      <h2>${wwText("Frota de Runners", "Runner fleet")} <em>${esc(summary)}</em></h2>
    </div>
    <div class="runner-cards-grid">${cards}</div>
  </section>`;
}

function runnerCardHtml(runner, runningJobs) {
  const rId = String(runner.id || "embedded");
  const meta = runnerStatusMeta(runner);
  const isEmbedded = runner.kind === "embedded";
  const busyRow = state.runnerBusyId === rId;
  const totalSlots = Math.max(0, Number(runner.slots) || 0);
  const assignedRunning = runningJobs.filter((j) => (j.runner_id ? String(j.runner_id) === rId : isEmbedded)).length;
  const busySlots = Math.min(totalSlots || assignedRunning, Math.max(Number(runner.busy_slots) || 0, assignedRunning));
  const pct = totalSlots > 0 ? Math.min(100, Math.max(0, Math.round((busySlots / totalSlots) * 100))) : 0;
  const tags = Array.isArray(runner.tags) ? runner.tags.filter(Boolean) : [];
  const tagsHtml = tags.length
    ? tags.map((tag) => `<span class="runner-tag-pill">${esc(tag)}</span>`).join("")
    : `<span class="runner-tag-pill is-muted">${wwText("sem tags (geral)", "no tags (general)")}</span>`;
  const kindBadge = isEmbedded
    ? `<span class="scope-badge is-pipe">${wwText("Embarcado", "Embedded")}</span>`
    : `<span class="scope-badge is-branch">${wwText("Remoto", "Remote")}</span>`;
  const statusPill = `<span class="pill ${meta.pillCls}">${statusGlyph(meta.glyph)}<span class="pill-text">${esc(meta.label)}</span></span>`;
  const runtimeLabel = runner.oci_runtime && runner.oci_runtime !== "none" ? runner.oci_runtime : "sh local";
  const hostLabel = runner.hostname || (isEmbedded ? "local-node" : "—");
  const hbHtml = runner.last_heartbeat_at
    ? `heartbeat ${esc(relativeTime(runner.last_heartbeat_at))}`
    : (isEmbedded ? wwText("processo OTP local", "local OTP process") : wwText("aguardando heartbeat", "waiting for heartbeat"));
  const shaPrefix = runner.token_sha256_prefix ? String(runner.token_sha256_prefix).replace(/^sha256:/i, "") : "";

  return `<article class="card runner-card${meta.isDraining ? " is-draining" : ""}${!meta.isOnline ? " is-offline" : ""}" aria-labelledby="runner-title-${esc(rId)}">
    <header class="runner-card-head">
      <div class="runner-ident">
        <div class="runner-title-line">
          <h3 id="runner-title-${esc(rId)}">${esc(runner.name || rId)}</h3>
          ${kindBadge}
          ${statusPill}
        </div>
        <div class="runner-meta-line">
          <code>host: ${esc(hostLabel)}</code>
          <code>runtime: ${esc(runtimeLabel)}</code>
          ${runner.version ? `<code>v${esc(runner.version)}</code>` : ""}
          ${shaPrefix ? `<code title="${wwText("Fingerprint SHA-256 do token do runner", "SHA-256 fingerprint of the runner token")}">sha256:${esc(shaPrefix)}</code>` : ""}
          <span>${hbHtml}</span>
        </div>
      </div>
      <div class="runner-actions">
        <button type="button" class="secondary" data-action="toggle-runner-drain" data-runner-id="${esc(rId)}" data-focus-id="drain-runner-${esc(rId)}" ${busyRow ? "disabled" : ""}>${meta.isDraining ? wwText("Retomar", "Resume") : wwText("Drenar", "Drain")}</button>
        <button type="button" class="secondary" data-action="open-runner-edit-modal" data-runner-id="${esc(rId)}" data-focus-id="edit-runner-${esc(rId)}" ${busyRow ? "disabled" : ""}>${wwText("Editar Tags", "Edit tags")}</button>
        ${!isEmbedded ? `<button type="button" class="quiet danger-quiet" data-action="delete-runner" data-runner-id="${esc(rId)}" data-focus-id="del-runner-${esc(rId)}" ${busyRow ? "disabled" : ""}>${wwText("Remover", "Remove")}</button>` : ""}
      </div>
    </header>
    <div class="runner-tags-row" aria-label="${wwText("Tags runs_on atendidas por este runner", "runs_on tags served by this runner")}">${tagsHtml}</div>
    <div class="runner-occupancy">
      <div class="runner-occupancy-top">
        <span>${wwText("Ocupação de slots", "Slot occupancy")} (<code>${esc(rId)}:*</code>)</span>
        <strong class="num">${busySlots} / ${totalSlots} (${pct}%)</strong>
      </div>
      <svg class="runner-load-bar" viewBox="0 0 100 4" preserveAspectRatio="none" aria-hidden="true" focusable="false">
        <rect class="runner-load-track" x="0" y="0" width="100" height="4" rx="2" />
        <rect class="runner-load-fill${pct >= 90 ? " is-hot" : (meta.isDraining ? " is-warn" : "")}" x="0" y="0" width="${pct}" height="4" rx="2" />
      </svg>
    </div>
    ${runnerSlotsGridHtml(runner, runningJobs)}
  </article>`;
}

function queueView() {
  const health = state.health || { scheduler_slots: 0, connectors: {}, queue: "ets", redis: false };
  const runners = effectiveRunnersList();
  const active = state.jobs.filter((job) => !job.superseded && (job.status === "queued" || job.status === "running" || job.status === "waiting_approval"));
  const runningJobs = active.filter((job) => job.status === "running");
  const queuedJobs = active.filter((job) => job.status === "queued");
  const queuedCount = queuedJobs.length;
  const waitingCount = active.filter((job) => job.status === "waiting_approval").length;

  const onlineRunners = runners.filter((r) => runnerStatusMeta(r).isOnline && !runnerStatusMeta(r).isDraining);
  const fleetTotalSlots = runners.length
    ? runners.reduce((acc, r) => acc + (Number(r.slots) || 0), 0)
    : (Number(health.fleet_slots ?? health.scheduler_slots) || 0);
  const fleetBusySlots = runners.length
    ? Math.max(runningJobs.length, runners.reduce((acc, r) => acc + (Number(r.busy_slots) || 0), 0))
    : runningJobs.length;

  const unmatchedJobs = queuedJobs.filter((j) => jobHasUnmatchedRunsOn(j));
  const unmatchedBannerHtml = unmatchedJobs.length
    ? `<section class="runner-unmatched-alert" role="alert" aria-label="${wwText("Jobs aguardando runner compatível", "Jobs waiting for a compatible runner")}">
        <div class="runner-unmatched-copy">
          <strong>${unmatchedJobs.length} ${unmatchedJobs.length === 1 ? wwText("job na fila sem runner online compatível", "queued job without a compatible online runner") : wwText("jobs na fila sem runner online compatível", "queued jobs without a compatible online runner")}</strong>
          <p>${unmatchedJobs.slice(0, 4).map((j) => `${esc(pipelineNameOf(j.pipeline_id))}:${esc(j.step_key)} (runs_on: ${esc((j.runs_on || []).join(", ") || "—")})`).join(" · ")}</p>
        </div>
        <button type="button" class="primary" data-action="open-runner-modal" data-focus-id="alert-connect-runner">+ ${wwText("Conectar Runner", "Connect runner")}</button>
      </section>`
    : "";

  const fleetKpisHtml = `<section class="kpis fleet-kpis" aria-label="${wwText("Indicadores da frota de runners", "Runner fleet indicators")}">
    <div class="kpi"><span class="kpi-label">${wwText("Runners Ativos", "Active runners")}</span><strong class="num">${onlineRunners.length} <small>/ ${runners.length}</small></strong><span class="kpi-sub">${esc(health.role ? `${wwText("papel", "role")}: ${health.role}` : wwText("embarcado + remotos", "embedded + remote"))}</span></div>
    <div class="kpi"><span class="kpi-label">${wwText("Capacidade de Slots", "Slot capacity")}</span><strong class="num">${fleetBusySlots} <small>/ ${fleetTotalSlots}</small></strong><span class="kpi-sub">${wwText("em uso na frota", "in use across the fleet")}</span></div>
    <div class="kpi"><span class="kpi-label">${wwText("Fila", "Queue")} (${esc(health.queue || "ets")})</span><strong class="num">${queuedCount}</strong><span class="kpi-sub">${unmatchedJobs.length ? `${unmatchedJobs.length} ${wwText("sem runner compatível", "no matching runner")}` : wwText("aguardando slot", "waiting for a slot")}</span></div>
    <div class="kpi"><span class="kpi-label">${wwText("Gates Manuais", "Manual gates")}</span><strong class="num">${waitingCount}</strong><span class="kpi-sub">${wwText("aguardando aprovação", "awaiting approval")}</span></div>
  </section>`;

  const jobRows = active.map((job) => {
    const pName = pipelineNameOf(job.pipeline_id);
    const rLabel = job.runner_name || job.runner_id || "";
    const hasSlot = job.status === "running" && Number.isInteger(job.scheduler_slot);
    const reqTags = Array.isArray(job.runs_on) ? job.runs_on.filter(Boolean) : [];
    const isUnmatched = jobHasUnmatchedRunsOn(job);

    let targetCellHtml = "—";
    if (hasSlot || rLabel) {
      const slotPart = Number.isInteger(job.scheduler_slot) ? `#${String(job.scheduler_slot).padStart(2, "0")}` : "";
      targetCellHtml = `<code class="runner-slot-pill">${esc([rLabel || "local", slotPart].filter(Boolean).join(" · "))}</code>`;
    } else if (reqTags.length || isUnmatched) {
      const chips = reqTags.map((t) => `<span class="runner-tag-pill">${esc(t)}</span>`).join("");
      const warn = isUnmatched ? `<span class="pill pill-waiting_approval"><span class="pill-text">${wwText("Sem runner compatível", "No matching runner")}</span></span>` : "";
      targetCellHtml = `<div class="job-runson-cell">${chips}${warn}</div>`;
    }

    return `<tr>
      <td>
        <div class="name">${esc(pName)}</div>
        <div class="meta-inline"><code>${esc(job.step_key)}</code> · ${esc(job.kind || "manual")}</div>
      </td>
      <td>${pill(job.status)}</td>
      <td>${targetCellHtml}</td>
      <td class="when">${job.inserted_at ? `${timeTag(job.inserted_at)}<div class="meta-inline num">${esc(formatWhen(job.inserted_at))}</div>` : "—"}</td>
      <td class="actions">
        <div class="row-actions">
          ${stepActions(job)}
          <button type="button" class="quiet" data-action="open-slot-job" data-trigger="${esc(job.trigger_id || job.id)}" data-pipeline="${esc(job.pipeline_id)}" data-job="${esc(job.id)}" data-step="${esc(job.step_key)}" data-focus-id="q-${esc(job.id)}" aria-label="${wwText("Abrir logs de", "Open logs for")} ${esc(pName)} ${esc(job.step_key)}">Logs</button>
        </div>
      </td>
    </tr>`;
  }).join("");

  const scheduledPipelines = state.pipelines.filter((pipeline) => pipelineHasAgenda(pipeline));
  const scheduleRows = scheduledPipelines.map((pipeline) => {
    const last = latestRun(pipeline.id);
    const agendaLabel = pipeline.schedule && pipeline.schedule.cron
      ? `${pipeline.schedule.cron} (${pipeline.schedule.timezone || "America/Sao_Paulo"})`
      : wwText(`a cada ${pipeline.every_seconds} s`, `every ${pipeline.every_seconds} s`);
    return `<tr>
      <td>
        <div class="name"><a href="${editHref(pipeline.id)}">${esc(pipeline.name)}</a></div>
        <div class="meta-inline">${last ? `${wwText("Último", "Last")}: ${esc(statusLabel[last.status] || last.status)}` : wwText("Sem disparos ainda", "No runs yet")}</div>
      </td>
      <td class="num">${esc(agendaLabel)}</td>
      <td class="actions"><button type="button" class="quiet" data-action="open-trigger-modal" data-open-trigger="${esc(pipeline.id)}" data-focus-id="sched-run-${esc(pipeline.id)}">${wwText("Disparar", "Trigger")}</button></td>
    </tr>`;
  }).join("");

  const headerActions = `<div class="row-actions">
    <button type="button" class="primary" data-action="open-runner-modal" data-focus-id="open-runner-modal">${icon("add")}<span>${wwText("Conectar Runner", "Connect runner")}</span></button>
  </div>`;

  return shell(
    wwText("Frota de Runners & Fila", "Runner fleet & queue"),
    wwText("Orquestração de runners locais e remotos, roteamento por tags runs_on, slots escopados e fila ETS/DETS.", "Orchestration of local and remote runners, runs_on tag routing, scoped slots and the ETS/DETS queue."),
    `${fleetKpisHtml}
    ${unmatchedBannerHtml}
    ${state.runnerError ? `<p class="banner" role="alert">${esc(state.runnerError)}</p>` : ""}
    ${state.runnerNotice ? `<p class="banner ok" role="status">${esc(state.runnerNotice)}</p>` : ""}
    ${slotMapHtml(fleetTotalSlots, runningJobs, queuedCount, waitingCount)}
    <div class="split">
      <section class="card">
        <h2>${wwText("Jobs ativos &amp; fila", "Active jobs &amp; queue")} <em>${active.length}</em></h2>
        <div class="table-wrap"><table><caption class="sr-only">${wwText("Jobs na fila e slots ativos na frota de runners", "Queued jobs and active slots in the runner fleet")}</caption><thead><tr><th scope="col">Pipeline / Step</th><th scope="col">${wwText("Estado", "Status")}</th><th scope="col">Runner · Slot / runs_on</th><th scope="col" class="when">${wwText("Entrou em", "Queued at")}</th><th scope="col" class="actions">${wwText("Ações", "Actions")}</th></tr></thead>
        <tbody>${jobRows || `<tr><td colspan="5" class="empty">${wwText("Fila vazia no momento.", "The queue is empty.")}</td></tr>`}</tbody></table></div>
      </section>
      <div class="queue-side">
        <section class="card">
          <h2>${wwText("Agendas ativas", "Active schedules")} <em>${scheduledPipelines.length}</em></h2>
          ${scheduledPipelines.length
            ? `<div class="table-wrap"><table><caption class="sr-only">${wwText("Pipelines com agenda periódica ativa", "Pipelines with an active periodic schedule")}</caption><thead><tr><th scope="col">Pipeline</th><th scope="col" class="num">${wwText("Intervalo", "Interval")}</th><th scope="col" class="actions">${wwText("Ação", "Action")}</th></tr></thead><tbody>${scheduleRows}</tbody></table></div>`
            : `<p class="empty">${wwText("Nenhuma pipeline com agenda periódica ativa.", "No pipeline has an active periodic schedule.")}</p>`}
        </section>
      </div>
    </div>`,
    headerActions
  );
}

function runnerConnectModalHtml() {
  const rm = state.runnerModal;
  if (!rm || !rm.open) return "";
  const created = rm.created;

  if (created && created.token) {
    const rawTok = String(created.token);
    const shownTok = rm.showToken ? rawTok : `${rawTok.slice(0, 12)}••••••••••••••••${rawTok.slice(-4)}`;
    const activeTab = ["linux", "docker", "podman", "binary"].includes(rm.installTab) ? rm.installTab : "linux";
    const cmdText = resolveRunnerInstallCommand(created, activeTab);
    const copiedTok = state.runnerCopiedField === "token";
    const copiedCmd = state.runnerCopiedField === "cmd";
    const tabItems = [
      { id: "linux", label: wwText("Linux (Auto-Install)", "Linux (Auto-install)") },
      { id: "docker", label: "Docker" },
      { id: "podman", label: "Podman" },
      { id: "binary", label: wwText("Binário Local", "Local binary") }
    ];
    const tabsHtml = `<div class="seg" role="tablist" aria-label="${wwText("Modo de instalação do runner", "Runner installation mode")}">${tabItems.map((t) =>
      `<button type="button" role="tab" aria-selected="${activeTab === t.id ? "true" : "false"}" class="${activeTab === t.id ? "on" : ""}" data-action="select-runner-install-tab" data-tab="${t.id}" data-focus-id="runner-tab-${t.id}">${esc(t.label)}</button>`
    ).join("")}</div>`;
    const tabHint = activeTab === "linux"
      ? wwText("Copie, cole e execute no terminal da máquina destino: baixa o pacote compatível verificando SHA-256, grava /etc/wally-west/runner.env (0600) e ativa o serviço wally-runner.service no systemd.", "Copy, paste and run on the target Linux host: downloads the matching SHA-256-verified bundle, writes /etc/wally-west/runner.env (0600) and enables wally-runner.service in systemd.")
      : (activeTab === "docker" || activeTab === "podman")
        ? wwText("Grava a credencial em /etc/wally-west/runner.env (0600, sem expor o token em ps aux) e sobe o container multi-arch oficial em background.", "Writes the credential to /etc/wally-west/runner.env (0600, keeping the token out of ps aux) and starts the official multi-arch container in the background.")
        : wwText("Para máquinas onde /opt/wally-runner já foi instalado previamente.", "For hosts where /opt/wally-runner is already installed.");

    return `<div class="modal-backdrop" data-action="backdrop-close-runner-modal">
      <div id="runner-modal" class="modal-card user-modal-card" role="dialog" aria-modal="true" aria-labelledby="runner-modal-title">
        <header class="modal-head">
          <h2 id="runner-modal-title">${wwText("Runner Registrado · Instalação em 1 Comando", "Runner registered · 1-command install")}</h2>
          <button type="button" class="quiet" data-action="close-runner-modal" data-focus-id="close-runner-modal">${wwText("Fechar", "Close")}</button>
        </header>
        <div class="modal-body">
          <p class="banner ok" role="status">Runner <strong>${esc((created.runner && created.runner.name) || rm.name)}</strong> ${wwText("registrado. Copie e execute o comando abaixo na máquina destino (o token só é exibido agora).", "registered. Copy and run the command below on the target machine (the token is only shown once).")}</p>
          <div class="minted-curl-block headless-curl-box">
            <div class="minted-curl-head" style="flex-wrap:wrap;gap:8px">
              <span>${wwText("1. Copiar, colar e executar no host do runner", "1. Copy, paste and run on the runner host")}</span>
              <button type="button" class="primary" data-action="copy-runner-cmd" data-focus-id="copy-runner-cmd">${typeof vaultUiIcon === "function" ? vaultUiIcon("copy") : ""}<span>${copiedCmd ? wwText("Comando Copiado!", "Command copied!") : wwText("Copiar Comando", "Copy command")}</span></button>
            </div>
            <div style="margin:4px 0 6px">${tabsHtml}</div>
            <pre class="minted-curl-pre"><code>${esc(cmdText)}</code></pre>
            <p class="gate-form-note" style="margin:4px 0 0">${esc(tabHint)}</p>
          </div>
          <div class="minted-preview-wrap">
            <span class="notif-field-head"><strong>${wwText("Token bruto (One-Time · opcional para K8s / API)", "Raw token (one-time · optional for K8s / API)")}</strong></span>
            <code class="minted-token-code">${esc(shownTok)}</code>
            <div class="minted-actions-bar">
              <button type="button" class="secondary" data-action="toggle-vault-pwd" data-target="runner-created-token" data-focus-id="toggle-runner-token">${typeof vaultUiIcon === "function" ? vaultUiIcon(rm.showToken ? "eye-off" : "eye") : ""}<span>${rm.showToken ? wwText("Mascarar Token", "Mask token") : wwText("Revelar Token", "Reveal token")}</span></button>
              <button type="button" class="secondary" data-action="copy-runner-token" data-focus-id="copy-runner-token">${typeof vaultUiIcon === "function" ? vaultUiIcon("copy") : ""}<span>${copiedTok ? wwText("Token Copiado", "Token copied") : wwText("Copiar Token", "Copy token")}</span></button>
            </div>
          </div>
        </div>
        <footer class="modal-foot">
          <button type="button" class="primary" data-action="close-runner-modal" data-focus-id="done-runner-modal">${wwText("Concluir", "Done")}</button>
        </footer>
      </div>
    </div>`;
  }

  return `<div class="modal-backdrop" data-action="backdrop-close-runner-modal">
    <div id="runner-modal" class="modal-card" role="dialog" aria-modal="true" aria-labelledby="runner-modal-title">
      <header class="modal-head">
        <h2 id="runner-modal-title">${wwText("Conectar Novo Runner", "Connect new runner")}</h2>
        <button type="button" class="quiet" data-action="close-runner-modal" data-focus-id="close-runner-modal" ${rm.busy ? "disabled" : ""}>${wwText("Fechar", "Close")}</button>
      </header>
      <form id="runner-modal-form" novalidate>
        <div class="modal-body">
          ${rm.error ? `<p class="banner" role="alert">${esc(rm.error)}</p>` : ""}
          <label for="runner-modal-name">${wwText("Nome do runner", "Runner name")}
            <input id="runner-modal-name" type="text" maxlength="80" placeholder="${wwText("ex.: runner-linux-oci-02", "e.g. runner-linux-oci-02")}" value="${esc(rm.name)}" autocomplete="off" spellcheck="false" required ${rm.busy ? "disabled" : ""} />
          </label>
          <div class="auth-form-grid-2">
            <label for="runner-modal-tags">${wwText("Tags atendidas", "Served tags")} (<code>runs_on</code>, ${wwText("separadas por vírgula", "comma-separated")})
              <input id="runner-modal-tags" type="text" placeholder="${wwText("ex.: linux, oci, arm64, gpu", "e.g. linux, oci, arm64, gpu")}" value="${esc(rm.tags)}" autocomplete="off" spellcheck="false" ${rm.busy ? "disabled" : ""} />
            </label>
            <label for="runner-modal-slots">${wwText("Capacidade de slots concorrentes", "Concurrent slot capacity")}
              <input id="runner-modal-slots" type="number" min="1" max="64" step="1" value="${esc(rm.slots)}" required ${rm.busy ? "disabled" : ""} />
            </label>
          </div>
          <p class="gate-form-note">${wwText("Um token exclusivo", "A unique token")} <code>wally_rnr_*</code> ${wwText("será emitido uma única vez (armazenado apenas como hash SHA-256 no servidor).", "will be issued once (stored only as a SHA-256 hash on the server).")}</p>
        </div>
        <footer class="modal-foot">
          <button type="button" class="secondary" data-action="close-runner-modal" ${rm.busy ? "disabled" : ""}>${wwText("Cancelar", "Cancel")}</button>
          <button type="submit" class="primary" data-focus-id="submit-runner-modal" ${rm.busy ? "disabled" : ""}>${rm.busy ? wwText("Registrando...", "Registering...") : wwText("Gerar Token & Registrar", "Generate token & register")}</button>
        </footer>
      </form>
    </div>
  </div>`;
}

function runnerEditModalHtml() {
  const em = state.runnerEditModal;
  if (!em || !em.open) return "";

  return `<div class="modal-backdrop" data-action="backdrop-close-runner-edit-modal">
    <div id="runner-edit-modal" class="modal-card" role="dialog" aria-modal="true" aria-labelledby="runner-edit-title">
      <header class="modal-head">
        <h2 id="runner-edit-title">${wwText("Editar Runner &amp; Tags", "Edit runner &amp; tags")} (<code>runs_on</code>)</h2>
        <button type="button" class="quiet" data-action="close-runner-edit-modal" data-focus-id="close-runner-edit-modal" ${em.busy ? "disabled" : ""}>${wwText("Fechar", "Close")}</button>
      </header>
      <form id="runner-edit-form" novalidate>
        <div class="modal-body">
          ${em.error ? `<p class="banner" role="alert">${esc(em.error)}</p>` : ""}
          <label for="runner-edit-name">${wwText("Nome do runner", "Runner name")}
            <input id="runner-edit-name" type="text" maxlength="80" value="${esc(em.name)}" autocomplete="off" spellcheck="false" required ${em.busy ? "disabled" : ""} />
          </label>
          <label for="runner-edit-tags">Tags <code>runs_on</code> (${wwText("separadas por vírgula", "comma-separated")})
            <input id="runner-edit-tags" type="text" placeholder="${wwText("ex.: linux, oci, podman", "e.g. linux, oci, podman")}" value="${esc(em.tags)}" autocomplete="off" spellcheck="false" ${em.busy ? "disabled" : ""} />
          </label>
          <label for="runner-edit-state">${wwText("Estado operacional", "Operational state")}
            <select id="runner-edit-state" ${em.busy ? "disabled" : ""}>
              <option value="active"${em.state !== "draining" ? " selected" : ""}>${wwText("Ativo (recebendo novos steps)", "Active (accepting new steps)")}</option>
              <option value="draining"${em.state === "draining" ? " selected" : ""}>${wwText("Drenando (conclui steps atuais sem aceitar novos)", "Draining (finishes current steps without accepting new ones)")}</option>
            </select>
          </label>
        </div>
        <footer class="modal-foot">
          <button type="button" class="secondary" data-action="close-runner-edit-modal" ${em.busy ? "disabled" : ""}>${wwText("Cancelar", "Cancel")}</button>
          <button type="submit" class="primary" data-focus-id="submit-runner-edit" ${em.busy ? "disabled" : ""}>${em.busy ? wwText("Salvando...", "Saving...") : wwText("Salvar alterações", "Save changes")}</button>
        </footer>
      </form>
    </div>
  </div>`;
}

function openRunnerModal(returnFocusId = "open-runner-modal") {
  state.cmdkOpen = false;
  state.triggerModal.open = false;
  if (state.userModal) state.userModal.open = false;
  state.runnerError = "";
  state.runnerNotice = "";
  state.runnerCopiedField = "";
  state.runnerModal = {
    open: true,
    name: "",
    tags: "linux, oci",
    slots: 4,
    busy: false,
    error: "",
    created: null,
    showToken: false,
    installTab: "linux",
    returnFocusId
  };
  state.focusId = "runner-modal-name";
  render();
}

function resolveRunnerInstallCommand(created, tab) {
  if (!created) return "";
  const cmds = created.install_commands && typeof created.install_commands === "object" ? created.install_commands : null;
  if (cmds && typeof cmds[tab] === "string" && cmds[tab]) return cmds[tab];
  const origin = (window.location && window.location.origin) || "http://127.0.0.1:8390";
  const tok = String(created.token || "");
  const rName = String((created.runner && created.runner.name) || "runner-01").replace(/['"\\\s]/g, "");
  const rTags = Array.isArray(created.runner && created.runner.tags) ? created.runner.tags.join(",") : "linux";
  const rSlots = Number((created.runner && created.runner.slots) || 4) || 4;
  if (tab === "docker" || tab === "podman") {
    return `SUDO=""; [ "$(id -u)" -eq 0 ] || SUDO="sudo"\n$SUDO install -d -m 0700 /etc/wally-west && $SUDO install -m 0600 /dev/null /etc/wally-west/runner.env && $SUDO tee /etc/wally-west/runner.env >/dev/null <<'EOF'\nWALLY_ROLE=runner\nWALLY_CONTROLLER_URL=${origin}\nWALLY_RUNNER_TOKEN=${tok}\nWALLY_RUNNER_NAME=${rName}\nWALLY_RUNNER_TAGS=${rTags}\nWALLY_SCHEDULER_SLOTS=${rSlots}\nEOF\n$SUDO ${tab} run -d --name wally-runner-${rName.toLowerCase()} --restart unless-stopped --env-file /etc/wally-west/runner.env ghcr.io/eriktonon/wally-west:1.2.1`;
  }
  return created.connect_command || `curl -fsSL '${origin}/install-runner.sh' | env WALLY_ROLE=runner WALLY_CONTROLLER_URL='${origin}' WALLY_RUNNER_TOKEN='${tok}' bash -s -- --name '${rName}' --tags '${rTags}' --slots ${rSlots}`;
}

function selectRunnerInstallTab(tab) {
  if (!state.runnerModal || !state.runnerModal.open) return;
  const clean = ["linux", "docker", "podman", "binary"].includes(tab) ? tab : "linux";
  state.runnerModal.installTab = clean;
  state.runnerCopiedField = "";
  state.focusId = `runner-tab-${clean}`;
  render();
}

function closeRunnerModal() {
  if (!state.runnerModal || !state.runnerModal.open) return;
  const back = state.runnerModal.returnFocusId || "open-runner-modal";
  state.runnerModal = {
    ...state.runnerModal,
    open: false,
    busy: false,
    error: "",
    created: null,
    showToken: false
  };
  state.runnerCopiedField = "";
  state.focusId = back;
  render();
}

async function submitRunnerModal(event) {
  event.preventDefault();
  const rm = state.runnerModal;
  if (!rm || !rm.open || rm.busy) return;
  const nameEl = document.getElementById("runner-modal-name");
  const tagsEl = document.getElementById("runner-modal-tags");
  const slotsEl = document.getElementById("runner-modal-slots");
  if (nameEl) rm.name = nameEl.value;
  if (tagsEl) rm.tags = tagsEl.value;
  if (slotsEl) rm.slots = Number(slotsEl.value) || 1;

  const cleanName = String(rm.name || "").trim();
  const cleanTags = listField(rm.tags);
  const cleanSlots = Math.min(64, Math.max(1, Math.round(Number(rm.slots) || 1)));
  if (!cleanName) {
    rm.error = wwText("Informe um nome identificador para o runner.", "Enter an identifying name for the runner.");
    state.focusId = "runner-modal-name";
    render();
    return;
  }

  rm.busy = true;
  rm.error = "";
  render();

  try {
    const res = await api("/api/v1/runners", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ name: cleanName, tags: cleanTags, slots: cleanSlots })
    });
    const createdRunner = (res && res.data) || null;
    rm.created = {
      runner: createdRunner,
      token: (res && res.token) || "",
      connect_command: (res && res.connect_command) || "",
      install_commands: (res && res.install_commands) || null
    };
    rm.installTab = "linux";
    rm.busy = false;
    await loadRunners();
    announce(wwText(`Runner ${cleanName} registrado com sucesso.`, `Runner ${cleanName} registered.`));
    state.focusId = "copy-runner-cmd";
    render();
  } catch (error) {
    rm.busy = false;
    if (error && error.handledByAuthGate) return;
    rm.error = error.message || wwText("Falha ao registrar o runner.", "Failed to register the runner.");
    render();
  }
}

async function copyRunnerToken() {
  const created = state.runnerModal && state.runnerModal.created;
  if (!created || !created.token) return;
  await copyTextToClipboard(String(created.token));
  state.runnerCopiedField = "token";
  announce(wwText("Token do runner copiado.", "Runner token copied."));
  render();
  window.setTimeout(() => {
    if (state.runnerCopiedField === "token") {
      state.runnerCopiedField = "";
      render();
    }
  }, 1600);
}

async function copyRunnerCommand() {
  const rm = state.runnerModal;
  const created = rm && rm.created;
  if (!created) return;
  const activeTab = ["linux", "docker", "podman", "binary"].includes(rm.installTab) ? rm.installTab : "linux";
  const cmd = resolveRunnerInstallCommand(created, activeTab);
  await copyTextToClipboard(cmd);
  state.runnerCopiedField = "cmd";
  announce(wwText("Comando de instalação do runner copiado.", "Runner installation command copied."));
  render();
  window.setTimeout(() => {
    if (state.runnerCopiedField === "cmd") {
      state.runnerCopiedField = "";
      render();
    }
  }, 1600);
}

function openRunnerEditModal(runnerId, returnFocusId = "") {
  const cleanId = String(runnerId || "").trim();
  const runner = effectiveRunnersList().find((r) => String(r.id) === cleanId);
  if (!runner) return;
  state.runnerEditModal = {
    open: true,
    runnerId: cleanId,
    name: runner.name || cleanId,
    tags: Array.isArray(runner.tags) ? runner.tags.join(", ") : "",
    state: runnerStatusMeta(runner).isDraining ? "draining" : "active",
    busy: false,
    error: "",
    returnFocusId: returnFocusId || `edit-runner-${cleanId}`
  };
  state.focusId = "runner-edit-tags";
  render();
}

function closeRunnerEditModal() {
  if (!state.runnerEditModal || !state.runnerEditModal.open) return;
  const back = state.runnerEditModal.returnFocusId || "open-runner-modal";
  state.runnerEditModal = {
    ...state.runnerEditModal,
    open: false,
    busy: false,
    error: ""
  };
  state.focusId = back;
  render();
}

async function submitRunnerEditModal(event) {
  event.preventDefault();
  const em = state.runnerEditModal;
  if (!em || !em.open || em.busy) return;
  const nameEl = document.getElementById("runner-edit-name");
  const tagsEl = document.getElementById("runner-edit-tags");
  const stateEl = document.getElementById("runner-edit-state");
  if (nameEl) em.name = nameEl.value;
  if (tagsEl) em.tags = tagsEl.value;
  if (stateEl) em.state = stateEl.value === "draining" ? "draining" : "active";

  const cleanName = String(em.name || "").trim();
  if (!cleanName) {
    em.error = wwText("Informe o nome do runner.", "Enter the runner name.");
    state.focusId = "runner-edit-name";
    render();
    return;
  }

  em.busy = true;
  em.error = "";
  render();

  try {
    await api(`/api/v1/runners/${encodeURIComponent(em.runnerId)}`, {
      method: "PATCH",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        name: cleanName,
        tags: listField(em.tags),
        state: em.state
      })
    });
    const back = em.returnFocusId || `edit-runner-${em.runnerId}`;
    state.runnerEditModal = { ...em, open: false, busy: false, error: "" };
    await loadRunners();
    state.runnerNotice = wwText(`Runner ${cleanName} atualizado.`, `Runner ${cleanName} updated.`);
    announce(state.runnerNotice);
    state.focusId = back;
    render();
  } catch (error) {
    em.busy = false;
    if (error && error.handledByAuthGate) return;
    em.error = error.message || wwText("Falha ao atualizar o runner.", "Failed to update the runner.");
    render();
  }
}

async function toggleRunnerDrain(runnerId) {
  const cleanId = String(runnerId || "").trim();
  if (!cleanId || state.runnerBusyId) return;
  const runner = effectiveRunnersList().find((r) => String(r.id) === cleanId);
  if (!runner) return;
  const nextState = runnerStatusMeta(runner).isDraining ? "active" : "draining";

  state.runnerBusyId = cleanId;
  state.runnerError = "";
  state.runnerNotice = "";
  render();

  try {
    await api(`/api/v1/runners/${encodeURIComponent(cleanId)}`, {
      method: "PATCH",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ state: nextState })
    });
    await loadRunners();
    state.runnerNotice = nextState === "draining"
      ? wwText(`Runner ${runner.name || cleanId} colocado em modo drenagem.`, `Runner ${runner.name || cleanId} set to draining.`)
      : wwText(`Runner ${runner.name || cleanId} retomado para receber novos steps.`, `Runner ${runner.name || cleanId} resumed to accept new steps.`);
    announce(state.runnerNotice);
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    state.runnerError = error.message || wwText("Falha ao alterar estado do runner.", "Failed to change the runner state.");
  } finally {
    state.runnerBusyId = "";
    state.focusId = `drain-runner-${cleanId}`;
    render();
  }
}

async function deleteRunner(runnerId) {
  const cleanId = String(runnerId || "").trim();
  if (!cleanId || state.runnerBusyId) return;
  const runner = effectiveRunnersList().find((r) => String(r.id) === cleanId);
  if (!runner || runner.kind === "embedded") return;
  if (!window.confirm(wwText(`Remover o runner remoto "${runner.name || cleanId}" da frota?`, `Remove remote runner "${runner.name || cleanId}" from the fleet?`))) return;

  state.runnerBusyId = cleanId;
  state.runnerError = "";
  state.runnerNotice = "";
  render();

  try {
    await api(`/api/v1/runners/${encodeURIComponent(cleanId)}`, { method: "DELETE" });
    await loadRunners();
    state.runnerNotice = wwText(`Runner ${runner.name || cleanId} removido da frota.`, `Runner ${runner.name || cleanId} removed from the fleet.`);
    announce(state.runnerNotice);
  } catch (error) {
    if (error && error.handledByAuthGate) return;
    const code = String((error && (error.code || (error.body && error.body.error))) || "").toUpperCase();
    if (error && (error.status === 409 || code === "RUNNER_BUSY")) {
      state.runnerError = wwText(`Não é possível remover ${runner.name || cleanId}: há steps em execução neste runner (409 RUNNER_BUSY). Drene-o e aguarde concluir.`, `Cannot remove ${runner.name || cleanId}: steps are running on this runner (409 RUNNER_BUSY). Drain it and wait for them to finish.`);
    } else {
      state.runnerError = error.message || wwText("Falha ao remover o runner.", "Failed to remove the runner.");
    }
  } finally {
    state.runnerBusyId = "";
    state.focusId = "open-runner-modal";
    render();
  }
}
