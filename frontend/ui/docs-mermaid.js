/* ==========================================================================
   Estação #/docs — Portal 3 Colunas Estilo Docusaurus v3 + Markdown XSS-Safe
   ========================================================================== */

function stripMarkdownInline(raw) {
  return String(raw || "")
    .replace(/`([^`]+)`/g, "$1")
    .replace(/!\[([^\]]*)\]\([^)]+\)/g, "$1")
    .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1")
    .replace(/\*\*([^*]+)\*\*/g, "$1")
    .replace(/\*([^*]+)\*/g, "$1")
    .replace(/[~_]+/g, " ")
    .replace(/\s+/g, " ")
    .trim();
}

function baseHeadingSlug(raw) {
  const plain = stripMarkdownInline(raw)
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "");
  return `doc-h-${plain || "secao"}`;
}

function makeHeadingSlugger() {
  const counts = new Map();
  return (rawText) => {
    const base = baseHeadingSlug(rawText);
    const prev = counts.get(base) || 0;
    counts.set(base, prev + 1);
    return prev === 0 ? base : `${base}-${prev + 1}`;
  };
}

function normalizeDocImageSrc(rawSrc) {
  let cleaned = String(rawSrc || "").trim();
  if (!cleaned || cleaned.includes("..") || cleaned.includes("\\")) return null;
  cleaned = cleaned.replace(/^\.\//, "");
  if (cleaned.startsWith("img/")) {
    cleaned = `/docs/${cleaned}`;
  } else if (/^[a-z0-9][a-z0-9._-]{1,95}\.(png|webp)$/i.test(cleaned)) {
    cleaned = `/docs/img/${cleaned}`;
  }
  if (/^\/docs\/img\/[a-z0-9][a-z0-9._-]{1,95}\.(png|webp)$/i.test(cleaned)) {
    return cleaned;
  }
  return null;
}

function sanitizeDocHref(rawHref, currentSlug) {
  const trimmed = String(rawHref || "").trim();
  if (!trimmed || /[\u0000-\u001F\s"'<>]/.test(trimmed)) return null;
  if (/^#\/[A-Za-z0-9_/#?-]*$/.test(trimmed)) {
    return { kind: "internal", href: trimmed };
  }
  if (trimmed.startsWith("#")) {
    const rawFrag = trimmed.slice(1);
    if (!rawFrag) return null;
    const anchorId = rawFrag.startsWith("doc-h-") ? rawFrag : baseHeadingSlug(rawFrag);
    const baseHref = currentSlug ? `#/docs/${encodeURIComponent(currentSlug)}` : "#/docs";
    return { kind: "anchor", href: baseHref, anchorId };
  }
  const imgHref = normalizeDocImageSrc(trimmed);
  if (imgHref) {
    return { kind: "external", href: imgHref };
  }
  if (/^https?:\/\/[^\s"'<>]+$/i.test(trimmed)) {
    return { kind: "external", href: trimmed };
  }
  return null;
}

function parseMarkdownTargetSpec(rawSpec) {
  const trimmed = String(rawSpec || "").trim();
  const withTitle = trimmed.match(/^(\S+)\s+["']([^"']*)["']$/);
  if (withTitle) {
    return { url: withTitle[1], title: withTitle[2].trim() };
  }
  return { url: trimmed, title: "" };
}

function formatEmphasisEscaped(escapedText) {
  return escapedText
    .replace(/\*\*([^*]+?)\*\*/g, "<strong>$1</strong>")
    .replace(/(^|[\s(])\*([^*\s][^*]*?)\*(?=[\s).,;:!?]|$)/g, "$1<em>$2</em>");
}

function renderInlineMarkdown(rawText, currentSlug) {
  const source = String(rawText ?? "");
  const codeTokens = [];
  const mediaTokens = [];

  const step1 = source.replace(/`([^`]+)`/g, (_m, code) => {
    const idx = codeTokens.length;
    codeTokens.push(`<code>${esc(code)}</code>`);
    return `\u0000DCODE_${idx}\u0000`;
  });

  const step2 = step1.replace(/!\[([^\]]*)\]\(([^)]+)\)/g, (_m, altRaw, specRaw) => {
    const { url, title } = parseMarkdownTargetSpec(specRaw);
    const validSrc = normalizeDocImageSrc(url);
    const cleanAlt = stripMarkdownInline(altRaw);
    const idx = mediaTokens.length;
    if (!validSrc) {
      mediaTokens.push(esc(cleanAlt || wwText("Imagem indisponível", "Image unavailable")));
    } else {
      mediaTokens.push(`<img class="doc-img" src="${esc(validSrc)}" alt="${esc(cleanAlt || title || wwText("Ilustração da documentação", "Documentation illustration"))}" loading="lazy" />`);
    }
    return `\u0000DMEDIA_${idx}\u0000`;
  });

  const step3 = step2.replace(/\[([^\]]+)\]\(([^)]+)\)/g, (_m, labelRaw, specRaw) => {
    const { url, title } = parseMarkdownTargetSpec(specRaw);
    const safe = sanitizeDocHref(url, currentSlug);
    const labelEscaped = formatEmphasisEscaped(esc(labelRaw));
    const idx = mediaTokens.length;
    if (!safe) {
      mediaTokens.push(labelEscaped);
    } else if (safe.kind === "anchor") {
      mediaTokens.push(`<a href="${esc(safe.href)}" data-doc-scroll="${esc(safe.anchorId)}">${labelEscaped}</a>`);
    } else if (safe.kind === "external") {
      const titleAttr = title ? ` title="${esc(title)}"` : "";
      mediaTokens.push(`<a href="${esc(safe.href)}" target="_blank" rel="noopener noreferrer"${titleAttr}>${labelEscaped}</a>`);
    } else {
      const titleAttr = title ? ` title="${esc(title)}"` : "";
      mediaTokens.push(`<a href="${esc(safe.href)}"${titleAttr}>${labelEscaped}</a>`);
    }
    return `\u0000DMEDIA_${idx}\u0000`;
  });

  let html = formatEmphasisEscaped(esc(step3));
  html = html.replace(/\u0000DMEDIA_(\d+)\u0000/g, (_m, idx) => mediaTokens[Number(idx)] || "");
  html = html.replace(/\u0000DCODE_(\d+)\u0000/g, (_m, idx) => codeTokens[Number(idx)] || "");
  return html;
}

function docAdmonitionMeta(rawKind) {
  const kind = String(rawKind || "note").toLowerCase();
  if (kind === "tip") {
    return {
      cls: "is-tip",
      label: wwText("Dica", "Tip"),
      svg: '<svg viewBox="0 0 16 16" width="15" height="15" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M6 12.5h4M6.6 14.3h2.8M5.3 9.8C4.2 8.9 3.6 7.7 3.6 6.3a4.4 4.4 0 0 1 8.8 0c0 1.4-.6 2.6-1.7 3.5-.5.4-.8 1-.9 1.6H6.2c-.1-.6-.4-1.2-.9-1.6Z"/></svg>'
    };
  }
  if (kind === "important") {
    return {
      cls: "is-important",
      label: wwText("Importante", "Important"),
      svg: '<svg viewBox="0 0 16 16" width="15" height="15" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M8 1.8 14.2 8 8 14.2 1.8 8 8 1.8Z"/><path d="M8 5.1v3.6M8 11.1h.01"/></svg>'
    };
  }
  if (kind === "warning") {
    return {
      cls: "is-warning",
      label: wwText("Atenção", "Warning"),
      svg: '<svg viewBox="0 0 16 16" width="15" height="15" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M7.1 2.6a1 1 0 0 1 1.8 0l5.3 9.8a1 1 0 0 1-.9 1.5H2.7a1 1 0 0 1-.9-1.5l5.3-9.8Z"/><path d="M8 6.2v3.4M8 11.8h.01"/></svg>'
    };
  }
  if (kind === "caution" || kind === "danger") {
    return {
      cls: "is-caution",
      label: wwText("Cuidado", "Caution"),
      svg: '<svg viewBox="0 0 16 16" width="15" height="15" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5.4 2h5.2L14 5.4v5.2L10.6 14H5.4L2 10.6V5.4L5.4 2Z"/><path d="M8 5.2v3.6M8 11.2h.01"/></svg>'
    };
  }
  return {
    cls: "is-note",
    label: wwText("Nota", "Note"),
    svg: '<svg viewBox="0 0 16 16" width="15" height="15" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="8" cy="8" r="6"/><path d="M8 7.2v3.8M8 4.9h.01"/></svg>'
  };
}

function formatCodeLangLabel(rawLang) {
  const clean = String(rawLang || "").trim().toLowerCase();
  const labels = {
    bash: "BASH",
    sh: "SHELL",
    shell: "SHELL",
    zsh: "SHELL",
    json: "JSON",
    elixir: "ELIXIR",
    ex: "ELIXIR",
    exs: "ELIXIR",
    http: "HTTP",
    yaml: "YAML",
    yml: "YAML",
    mermaid: wwText("DIAGRAMA · MERMAID", "DIAGRAM · MERMAID"),
    sql: "SQL",
    dockerfile: "DOCKERFILE",
    html: "HTML",
    css: "CSS",
    js: "JAVASCRIPT",
    javascript: "JAVASCRIPT"
  };
  return labels[clean] || (clean ? clean.toUpperCase() : wwText("CÓDIGO", "CODE"));
}

function splitGfmTableRow(line) {
  let raw = String(line || "").trim();
  if (raw.startsWith("|")) raw = raw.slice(1);
  if (raw.endsWith("|")) raw = raw.slice(0, -1);
  const cells = [];
  let cur = "";
  let inCode = false;
  for (let i = 0; i < raw.length; i += 1) {
    const ch = raw[i];
    if (ch === "`") {
      inCode = !inCode;
      cur += ch;
    } else if (ch === "\\" && i + 1 < raw.length && raw[i + 1] === "|") {
      cur += "|";
      i += 1;
    } else if (ch === "|" && !inCode) {
      cells.push(cur.trim());
      cur = "";
    } else {
      cur += ch;
    }
  }
  cells.push(cur.trim());
  return cells;
}

function isGfmSeparatorLine(line) {
  const trimmed = String(line || "").trim();
  if (!trimmed.includes("|") && !trimmed.includes("-")) return false;
  const cells = splitGfmTableRow(trimmed);
  return cells.length >= 1 && cells.every((cell) => /^:?-{3,}:?$/.test(cell));
}

function parseGfmAlignments(line) {
  return splitGfmTableRow(line).map((cell) => {
    const left = cell.startsWith(":");
    const right = cell.endsWith(":");
    if (left && right) return "doc-align-center";
    if (right) return "doc-align-right";
    return "doc-align-left";
  });
}

function renderListItemsHtml(items, ordered, currentSlug) {
  const tag = ordered ? "ol" : "ul";
  const lis = items.map((item) => {
    const headHtml = renderInlineMarkdown(item.text, currentSlug);
    const subHtml = item.children && item.children.length
      ? renderListItemsHtml(item.children, item.childrenOrdered, currentSlug)
      : "";
    return `<li>${headHtml}${subHtml}</li>`;
  }).join("");
  return `<${tag}>${lis}</${tag}>`;
}

function renderBlockImageFigure(altRaw, specRaw) {
  const { url, title } = parseMarkdownTargetSpec(specRaw);
  const validSrc = normalizeDocImageSrc(url);
  const altClean = stripMarkdownInline(altRaw);
  const caption = title || altClean;
  if (!validSrc) {
    return `<p>${esc(altClean || wwText("Imagem indisponível", "Image unavailable"))}</p>`;
  }
  return `<figure class="doc-figure">
    <div class="doc-img-frame">
      <img class="doc-img" src="${esc(validSrc)}" alt="${esc(altClean || caption || wwText("Captura da console Wally West", "Wally West console screenshot"))}" loading="lazy" />
      <div class="doc-img-fallback" aria-hidden="true">
        <strong>${wwText("Captura em preparação", "Screenshot pending")}</strong>
        <span>${esc(altClean || validSrc.replace("/docs/img/", ""))}</span>
      </div>
    </div>
    ${caption ? `<figcaption>${esc(caption)}</figcaption>` : ""}
  </figure>`;
}

/* ==========================================================================
   Deterministic CSP-Safe Mermaid -> SVG Compiler (?v=craft14)
   100% compliant with strict Content-Security-Policy (no inline CSS attributes,
   no dynamic stylesheet tags, no foreign objects, 100% entity-escaped, finite coords).
   Supports flowchart / graph (LR, RL, TD, TB, BT + subgraphs + all node shapes
   + solid/dashed/thick/labeled edges) and sequenceDiagram (participants, actors,
   sync/async/return/cross/self messages, notes, and loop/alt/opt/par frames).
   ========================================================================== */

function fmtMm(value) {
  const num = Number(value);
  return Number.isFinite(num) ? Number(num.toFixed(2)).toString() : "0";
}

function stripMmQuotes(raw) {
  let s = String(raw ?? "").trim();
  if (
    (s.startsWith('"') && s.endsWith('"') && s.length >= 2)
    || (s.startsWith("'") && s.endsWith("'") && s.length >= 2)
  ) {
    s = s.slice(1, -1);
  }
  return s
    .replace(/\\"/g, '"')
    .replace(/#quot;/gi, '"')
    .trim();
}

function measureMmTextPx(str, fontSize = 12.5) {
  const text = String(str ?? "");
  let total = 0;
  for (let i = 0; i < text.length; i += 1) {
    const ch = text[i];
    if ("ilI1.,:;|!'`()[]{}".includes(ch)) total += fontSize * 0.36;
    else if ("WMQ@#%&".includes(ch)) total += fontSize * 0.8;
    else if (ch >= "A" && ch <= "Z") total += fontSize * 0.65;
    else if (ch >= "0" && ch <= "9") total += fontSize * 0.6;
    else if (ch === " ") total += fontSize * 0.34;
    else total += fontSize * 0.57;
  }
  return Math.ceil(total);
}

function splitLongMmToken(word, limit) {
  if (word.length <= limit + 4) return [word];
  const parts = [];
  let rest = word;
  while (rest.length > limit + 4) {
    let cut = -1;
    for (let i = Math.min(limit + 2, rest.length - 2); i >= Math.max(8, limit - 8); i -= 1) {
      if ("/-._:+=".includes(rest[i])) {
        cut = i + 1;
        break;
      }
    }
    if (cut === -1) cut = limit;
    parts.push(rest.slice(0, cut));
    rest = rest.slice(cut);
  }
  if (rest) parts.push(rest);
  return parts;
}

function wrapMermaidText(rawLabel, maxChars = 24) {
  const cleaned = stripMmQuotes(rawLabel)
    .replace(/<br\s*\/?>/gi, "\n")
    .replace(/\\n/g, "\n");
  const rawSegments = cleaned.split("\n");
  const lines = [];

  for (const seg of rawSegments) {
    const trimmed = seg.replace(/\s+/g, " ").trim();
    if (!trimmed) continue;
    const rawWords = trimmed.split(" ");
    const words = [];
    for (const rw of rawWords) {
      for (const piece of splitLongMmToken(rw, maxChars)) words.push(piece);
    }
    let current = "";
    for (const w of words) {
      if (!current) {
        current = w;
      } else if (current.length + 1 + w.length <= maxChars) {
        current += ` ${w}`;
      } else {
        lines.push(current);
        current = w;
      }
    }
    if (current) lines.push(current);
  }
  return lines.length ? lines : ["—"];
}

function stripMmLineComment(line) {
  let inQuote = false;
  for (let i = 0; i < line.length - 1; i += 1) {
    const ch = line[i];
    if (ch === '"' && line[i - 1] !== "\\") {
      inQuote = !inQuote;
    } else if (!inQuote && ch === "%" && line[i + 1] === "%") {
      return line.slice(0, i);
    }
  }
  return line;
}

function splitMmSemicolons(line) {
  const parts = [];
  let cur = "";
  let inQuote = false;
  let sq = 0;
  let par = 0;
  let br = 0;
  for (let i = 0; i < line.length; i += 1) {
    const ch = line[i];
    if (ch === '"' && line[i - 1] !== "\\") {
      inQuote = !inQuote;
      cur += ch;
      continue;
    }
    if (!inQuote) {
      if (ch === "[") sq += 1;
      else if (ch === "]" && sq > 0) sq -= 1;
      else if (ch === "(") par += 1;
      else if (ch === ")" && par > 0) par -= 1;
      else if (ch === "{") br += 1;
      else if (ch === "}" && br > 0) br -= 1;
      else if (ch === ";" && sq === 0 && par === 0 && br === 0) {
        if (cur.trim()) parts.push(cur.trim());
        cur = "";
        continue;
      }
    }
    cur += ch;
  }
  if (cur.trim()) parts.push(cur.trim());
  return parts;
}

function preprocessMermaidLines(rawCode) {
  let text = String(rawCode || "").replace(/\r\n/g, "\n").trim();
  if (text.startsWith("---\n")) {
    const endFm = text.indexOf("\n---\n", 4);
    if (endFm !== -1) text = text.slice(endFm + 5).trim();
  }
  text = text.replace(/%%\{[\s\S]*?\}%%/g, "");
  const out = [];
  for (const rawLine of text.split("\n")) {
    const withoutComment = stripMmLineComment(rawLine).trim();
    if (!withoutComment) continue;
    for (const stmt of splitMmSemicolons(withoutComment)) {
      if (stmt) out.push(stmt);
    }
  }
  return out;
}

function splitTopLevelAmpersand(segment) {
  const items = [];
  let cur = "";
  let inQuote = false;
  let sq = 0;
  let par = 0;
  let br = 0;
  for (let i = 0; i < segment.length; i += 1) {
    const ch = segment[i];
    if (ch === '"' && segment[i - 1] !== "\\") {
      inQuote = !inQuote;
      cur += ch;
      continue;
    }
    if (!inQuote) {
      if (ch === "[") sq += 1;
      else if (ch === "]" && sq > 0) sq -= 1;
      else if (ch === "(") par += 1;
      else if (ch === ")" && par > 0) par -= 1;
      else if (ch === "{") br += 1;
      else if (ch === "}" && br > 0) br -= 1;
      else if (ch === "&" && sq === 0 && par === 0 && br === 0) {
        if (cur.trim()) items.push(cur.trim());
        cur = "";
        continue;
      }
    }
    cur += ch;
  }
  if (cur.trim()) items.push(cur.trim());
  return items;
}

function findInlineEdgeEnd(str, startIdx, endTokens) {
  let inQuote = false;
  for (let i = startIdx; i < str.length; i += 1) {
    const ch = str[i];
    if (ch === '"' && str[i - 1] !== "\\") {
      inQuote = !inQuote;
      continue;
    }
    if (!inQuote) {
      for (const tok of endTokens) {
        if (str.startsWith(tok, i)) {
          return { index: i, token: tok };
        }
      }
    }
  }
  return null;
}

function matchFlowEdgeAt(stmt, idx) {
  const rest = stmt.slice(idx);

  // 1. Inline labeled dotted edge: -. label .-> or -. label .-
  if (rest.startsWith("-.") && !/^-\.+->/.test(rest) && !/^-\.+-(?:\s|$|\|)/.test(rest)) {
    const found = findInlineEdgeEnd(stmt, idx + 2, [".->", ".-"]);
    if (found && found.index > idx + 2) {
      const label = stripMmQuotes(stmt.slice(idx + 2, found.index));
      return {
        length: found.index + found.token.length - idx,
        kind: "dashed",
        arrow: found.token === ".->",
        label
      };
    }
  }

  // 2. Inline labeled thick edge: == label ==> or == label ===
  if (rest.startsWith("==") && !/^==+>/.test(rest) && !/^===+/.test(rest)) {
    const found = findInlineEdgeEnd(stmt, idx + 2, ["==>", "==="]);
    if (found && found.index > idx + 2) {
      const label = stripMmQuotes(stmt.slice(idx + 2, found.index));
      return {
        length: found.index + found.token.length - idx,
        kind: "thick",
        arrow: found.token === "==>",
        label
      };
    }
  }

  // 3. Inline labeled solid edge: -- label --> or -- label ---
  if (rest.startsWith("--") && !/^--+>/.test(rest) && !/^---+/.test(rest)) {
    const found = findInlineEdgeEnd(stmt, idx + 2, ["-->", "---"]);
    if (found && found.index > idx + 2) {
      const label = stripMmQuotes(stmt.slice(idx + 2, found.index));
      return {
        length: found.index + found.token.length - idx,
        kind: "solid",
        arrow: found.token === "-->",
        label
      };
    }
  }

  // 4. Direct arrows with optional |label| pipe suffix
  const directPatterns = [
    { re: /^<--+>/, kind: "solid", arrow: true },
    { re: /^-\.+->/, kind: "dashed", arrow: true },
    { re: /^-\.+-(?=\s|\||[A-Za-z0-9_])/, kind: "dashed", arrow: false },
    { re: /^==+>/, kind: "thick", arrow: true },
    { re: /^===+/, kind: "thick", arrow: false },
    { re: /^--+>/, kind: "solid", arrow: true },
    { re: /^---+/, kind: "solid", arrow: false },
    { re: /^->(?=\s|\||[A-Za-z0-9_])/, kind: "solid", arrow: true }
  ];

  for (const pat of directPatterns) {
    const m = rest.match(pat.re);
    if (m) {
      let consumed = m[0].length;
      let label = "";
      let p = idx + consumed;
      while (p < stmt.length && (stmt[p] === " " || stmt[p] === "\t")) p += 1;
      if (stmt[p] === "|") {
        let q = p + 1;
        let inQuote = false;
        while (q < stmt.length) {
          if (stmt[q] === '"' && stmt[q - 1] !== "\\") inQuote = !inQuote;
          else if (!inQuote && stmt[q] === "|") break;
          q += 1;
        }
        if (q < stmt.length && stmt[q] === "|") {
          label = stripMmQuotes(stmt.slice(p + 1, q));
          consumed = q + 1 - idx;
        }
      }
      return { length: consumed, kind: pat.kind, arrow: pat.arrow, label };
    }
  }
  return null;
}

function scanFlowStatement(stmt) {
  const segments = [];
  const ops = [];
  let segStart = 0;
  let inQuote = false;
  let sq = 0;
  let par = 0;
  let br = 0;
  let i = 0;

  while (i < stmt.length) {
    const ch = stmt[i];
    if (ch === '"' && stmt[i - 1] !== "\\") {
      inQuote = !inQuote;
      i += 1;
      continue;
    }
    if (!inQuote) {
      if (ch === "[") {
        sq += 1;
        i += 1;
        continue;
      }
      if (ch === "]" && sq > 0) {
        sq -= 1;
        i += 1;
        continue;
      }
      if (ch === "(") {
        par += 1;
        i += 1;
        continue;
      }
      if (ch === ")" && par > 0) {
        par -= 1;
        i += 1;
        continue;
      }
      if (ch === "{") {
        br += 1;
        i += 1;
        continue;
      }
      if (ch === "}" && br > 0) {
        br -= 1;
        i += 1;
        continue;
      }
      if (sq === 0 && par === 0 && br === 0) {
        const edgeMatch = matchFlowEdgeAt(stmt, i);
        if (edgeMatch) {
          const left = stmt.slice(segStart, i).trim();
          if (left) {
            segments.push(left);
            ops.push(edgeMatch);
            i += edgeMatch.length;
            segStart = i;
            continue;
          }
        }
      }
    }
    i += 1;
  }

  const tail = stmt.slice(segStart).trim();
  if (tail) segments.push(tail);
  return { segments, ops };
}

function stripTrailingNodeClass(rawToken) {
  let inQuote = false;
  let sq = 0;
  let par = 0;
  let br = 0;
  for (let i = 0; i < rawToken.length - 2; i += 1) {
    const ch = rawToken[i];
    if (ch === '"' && rawToken[i - 1] !== "\\") {
      inQuote = !inQuote;
      continue;
    }
    if (!inQuote) {
      if (ch === "[") sq += 1;
      else if (ch === "]" && sq > 0) sq -= 1;
      else if (ch === "(") par += 1;
      else if (ch === ")" && par > 0) par -= 1;
      else if (ch === "{") br += 1;
      else if (ch === "}" && br > 0) br -= 1;
      else if (sq === 0 && par === 0 && br === 0 && rawToken.startsWith(":::", i)) {
        return rawToken.slice(0, i).trim();
      }
    }
  }
  return rawToken.trim();
}

function parseFlowNodeToken(rawToken) {
  const cleaned = stripTrailingNodeClass(rawToken);
  const idMatch = cleaned.match(/^([A-Za-z0-9_.-]+)\s*([\s\S]*)$/);
  if (!idMatch) return null;
  const id = idMatch[1];
  const rest = idMatch[2].trim();
  if (!rest) {
    return { id, shape: null, label: null };
  }

  if (rest.startsWith("[(") && rest.endsWith(")]") && rest.length >= 4) {
    return { id, shape: "db", label: stripMmQuotes(rest.slice(2, -2)) };
  }
  if (rest.startsWith("([") && rest.endsWith("])") && rest.length >= 4) {
    return { id, shape: "stadium", label: stripMmQuotes(rest.slice(2, -2)) };
  }
  if (rest.startsWith("[[") && rest.endsWith("]]") && rest.length >= 4) {
    return { id, shape: "subroutine", label: stripMmQuotes(rest.slice(2, -2)) };
  }
  if (rest.startsWith("((") && rest.endsWith("))") && rest.length >= 4) {
    return { id, shape: "stadium", label: stripMmQuotes(rest.slice(2, -2)) };
  }
  if (rest.startsWith("{{") && rest.endsWith("}}") && rest.length >= 4) {
    return { id, shape: "diamond", label: stripMmQuotes(rest.slice(2, -2)) };
  }
  if (rest.startsWith("{") && rest.endsWith("}") && rest.length >= 2) {
    return { id, shape: "diamond", label: stripMmQuotes(rest.slice(1, -1)) };
  }
  if (rest.startsWith("(") && rest.endsWith(")") && rest.length >= 2) {
    return { id, shape: "round", label: stripMmQuotes(rest.slice(1, -1)) };
  }
  if (rest.startsWith("[") && rest.endsWith("]") && rest.length >= 2) {
    return { id, shape: "rect", label: stripMmQuotes(rest.slice(1, -1)) };
  }
  if (rest.startsWith(">") && rest.endsWith("]") && rest.length >= 2) {
    return { id, shape: "rect", label: stripMmQuotes(rest.slice(1, -1)) };
  }
  return { id, shape: null, label: null };
}

function parseSubgraphHeader(spec, fallbackIndex) {
  const trimmed = spec.trim();
  const bracketMatch = trimmed.match(/^([A-Za-z0-9_.-]+)\s*\[\s*([\s\S]+?)\s*\]$/);
  if (bracketMatch) {
    return { id: bracketMatch[1], title: stripMmQuotes(bracketMatch[2]) };
  }
  if (trimmed.startsWith('"') && trimmed.endsWith('"')) {
    const title = stripMmQuotes(trimmed);
    return { id: `sg_${fallbackIndex}`, title };
  }
  const simpleWords = trimmed.split(/\s+/);
  if (simpleWords.length === 1) {
    return { id: simpleWords[0], title: stripMmQuotes(simpleWords[0]) };
  }
  return { id: `sg_${fallbackIndex}`, title: stripMmQuotes(trimmed) };
}

function renderCenteredSvgLines(lines, cx, cy, lineH, cls) {
  const startY = cy - ((lines.length - 1) * lineH) / 2;
  const tspans = lines
    .map((ln, idx) => `<tspan x="${fmtMm(cx)}" y="${fmtMm(startY + idx * lineH)}">${esc(ln)}</tspan>`)
    .join("");
  return `<text class="${cls}" text-anchor="middle" dominant-baseline="central">${tspans}</text>`;
}

function compileMermaidFlowchart(stmtLines, initialDir, uid) {
  let dir = String(initialDir || "TD").toUpperCase();
  if (dir === "TB") dir = "TD";

  const nodesMap = new Map();
  const edges = [];
  const subgraphs = [];
  const sgStack = [];

  const ensureNode = (parsed) => {
    if (!parsed || !parsed.id) return null;
    let entry = nodesMap.get(parsed.id);
    if (!entry) {
      entry = {
        id: parsed.id,
        shape: parsed.shape || "rect",
        label: parsed.label !== null && parsed.label !== "" ? parsed.label : parsed.id,
        orderIndex: nodesMap.size,
        subgraphId: sgStack.length ? sgStack[sgStack.length - 1].id : null
      };
      nodesMap.set(parsed.id, entry);
    } else {
      if (parsed.shape) entry.shape = parsed.shape;
      if (parsed.label !== null && parsed.label !== "") entry.label = parsed.label;
      if (!entry.subgraphId && sgStack.length) entry.subgraphId = sgStack[sgStack.length - 1].id;
    }
    for (const sg of sgStack) {
      sg.nodeIds.add(entry.id);
    }
    return entry;
  };

  for (const line of stmtLines) {
    if (/^(classDef|class|style|linkStyle|click)\b/i.test(line)) continue;
    const dirMatch = line.match(/^direction\s+(TB|TD|BT|LR|RL)$/i);
    if (dirMatch) {
      if (sgStack.length === 0) {
        dir = dirMatch[1].toUpperCase() === "TB" ? "TD" : dirMatch[1].toUpperCase();
      }
      continue;
    }
    const sgMatch = line.match(/^subgraph\s+([\s\S]+)$/i);
    if (sgMatch) {
      const hdr = parseSubgraphHeader(sgMatch[1], subgraphs.length + 1);
      const sg = {
        id: hdr.id,
        title: hdr.title,
        depth: sgStack.length,
        nodeIds: new Set()
      };
      subgraphs.push(sg);
      sgStack.push(sg);
      continue;
    }
    if (/^end$/i.test(line)) {
      if (sgStack.length) sgStack.pop();
      continue;
    }

    const { segments, ops } = scanFlowStatement(line);
    if (segments.length === 1 && ops.length === 0) {
      for (const item of splitTopLevelAmpersand(segments[0])) {
        const parsed = parseFlowNodeToken(item);
        if (parsed) ensureNode(parsed);
      }
      continue;
    }

    if (segments.length >= 2 && ops.length === segments.length - 1) {
      const groupNodes = segments.map((seg) =>
        splitTopLevelAmpersand(seg)
          .map((tok) => ensureNode(parseFlowNodeToken(tok)))
          .filter(Boolean)
      );
      for (let k = 0; k < ops.length; k += 1) {
        const fromList = groupNodes[k];
        const toList = groupNodes[k + 1];
        const op = ops[k];
        for (const u of fromList) {
          for (const v of toList) {
            edges.push({
              from: u.id,
              to: v.id,
              kind: op.kind,
              arrow: op.arrow,
              label: op.label || ""
            });
          }
        }
      }
    }
  }

  const subgraphIds = new Set(subgraphs.map((s) => s.id));
  const nodes = [...nodesMap.values()].filter((n) => !subgraphIds.has(n.id) || n.label !== n.id || edges.some((e) => e.from === n.id || e.to === n.id));
  if (!nodes.length) return null;

  const validNodeIds = new Set(nodes.map((n) => n.id));
  const validEdges = edges.filter((e) => validNodeIds.has(e.from) && validNodeIds.has(e.to));

  // Measure wrapped text and intrinsic box dimensions per node
  const lineH = 16.5;
  for (const node of nodes) {
    const maxChars = node.shape === "diamond" ? 20 : 24;
    node.lines = wrapMermaidText(node.label, maxChars);
    const maxLineW = Math.max(44, ...node.lines.map((l) => measureMmTextPx(l, 12.5)));
    const textH = node.lines.length * lineH;

    if (node.shape === "diamond") {
      node.w = Math.ceil((maxLineW + 24) * 1.44);
      node.h = Math.max(58, Math.ceil((textH + 16) * 1.54));
    } else if (node.shape === "db") {
      node.w = Math.ceil(maxLineW + 36);
      node.h = Math.max(52, Math.ceil(textH + 30));
    } else if (node.shape === "subroutine") {
      node.w = Math.ceil(maxLineW + 44);
      node.h = Math.max(44, Math.ceil(textH + 22));
    } else if (node.shape === "stadium") {
      node.w = Math.ceil(maxLineW + 38);
      node.h = Math.max(44, Math.ceil(textH + 22));
    } else {
      node.w = Math.ceil(maxLineW + 32);
      node.h = Math.max(44, Math.ceil(textH + 22));
    }
  }

  // Break cycles via DFS so topological ranking is 100% deterministic
  const outAdj = new Map(nodes.map((n) => [n.id, []]));
  validEdges.forEach((e, idx) => {
    if (e.from !== e.to) outAdj.get(e.from).push({ to: e.to, idx });
  });

  const color = new Map();
  const reversedEdgeIdx = new Set();
  const dfsCycle = (u) => {
    color.set(u, 1);
    for (const next of outAdj.get(u) || []) {
      const c = color.get(next.to) || 0;
      if (c === 1) {
        reversedEdgeIdx.add(next.idx);
      } else if (c === 0) {
        dfsCycle(next.to);
      }
    }
    color.set(u, 2);
  };
  for (const n of nodes) {
    if (!color.get(n.id)) dfsCycle(n.id);
  }

  const dagOut = new Map(nodes.map((n) => [n.id, []]));
  const dagIn = new Map(nodes.map((n) => [n.id, []]));
  const inDeg = new Map(nodes.map((n) => [n.id, 0]));

  validEdges.forEach((e, idx) => {
    if (e.from === e.to) return;
    const u = reversedEdgeIdx.has(idx) ? e.to : e.from;
    const v = reversedEdgeIdx.has(idx) ? e.from : e.to;
    dagOut.get(u).push(v);
    dagIn.get(v).push(u);
    inDeg.set(v, (inDeg.get(v) || 0) + 1);
  });

  // Longest-path rank assignment (Kahn)
  const rank = new Map(nodes.map((n) => [n.id, 0]));
  const queue = nodes.filter((n) => (inDeg.get(n.id) || 0) === 0).map((n) => n.id);
  const remIn = new Map(inDeg);
  const visitedTopo = new Set();

  while (queue.length) {
    const u = queue.shift();
    visitedTopo.add(u);
    const ru = rank.get(u) || 0;
    for (const v of dagOut.get(u) || []) {
      if (ru + 1 > (rank.get(v) || 0)) rank.set(v, ru + 1);
      const nextDeg = (remIn.get(v) || 1) - 1;
      remIn.set(v, nextDeg);
      if (nextDeg === 0) queue.push(v);
    }
  }
  for (const n of nodes) {
    if (!visitedTopo.has(n.id)) rank.set(n.id, 0);
  }

  // Pull unconstrained roots closer to their immediate downstream targets
  for (const n of nodes) {
    const ins = dagIn.get(n.id) || [];
    const outs = dagOut.get(n.id) || [];
    if (ins.length === 0 && outs.length > 0) {
      const minChildRank = Math.min(...outs.map((cid) => rank.get(cid) || 0));
      if (minChildRank > 1) {
        rank.set(n.id, minChildRank - 1);
      }
    }
  }

  // Normalize ranks to contiguous 0..maxRank
  const distinctRanks = [...new Set([...rank.values()])].sort((a, b) => a - b);
  const rankRemap = new Map(distinctRanks.map((r, i) => [r, i]));
  for (const n of nodes) {
    n.rank = rankRemap.get(rank.get(n.id) || 0) || 0;
  }
  const layerCount = distinctRanks.length;
  const layers = Array.from({ length: layerCount }, () => []);
  for (const n of nodes) layers[n.rank].push(n);

  // Initial sort inside each layer: group subgraph siblings together, then appearance order
  const sgOrder = new Map(subgraphs.map((s, i) => [s.id, i + 1]));
  for (const layer of layers) {
    layer.sort((a, b) => {
      const sa = sgOrder.get(a.subgraphId) || 0;
      const sb = sgOrder.get(b.subgraphId) || 0;
      if (sa !== sb) return sa - sb;
      return a.orderIndex - b.orderIndex;
    });
  }

  // 6-pass barycenter crossing minimization
  const posInLayer = new Map();
  const refreshLayerPos = () => {
    for (const layer of layers) {
      layer.forEach((n, idx) => posInLayer.set(n.id, idx));
    }
  };
  refreshLayerPos();

  for (let pass = 0; pass < 6; pass += 1) {
    if (pass % 2 === 0) {
      for (let r = 1; r < layerCount; r += 1) {
        for (const n of layers[r]) {
          const preds = (dagIn.get(n.id) || []).filter((p) => (nodesMap.get(p)?.rank ?? -1) < r);
          n.bary = preds.length
            ? preds.reduce((acc, p) => acc + (posInLayer.get(p) ?? 0), 0) / preds.length
            : (posInLayer.get(n.id) ?? 0);
        }
        layers[r].sort((a, b) => {
          if (Math.abs(a.bary - b.bary) > 0.05) return a.bary - b.bary;
          const sa = sgOrder.get(a.subgraphId) || 0;
          const sb = sgOrder.get(b.subgraphId) || 0;
          if (sa !== sb) return sa - sb;
          return a.orderIndex - b.orderIndex;
        });
        refreshLayerPos();
      }
    } else {
      for (let r = layerCount - 2; r >= 0; r -= 1) {
        for (const n of layers[r]) {
          const succs = (dagOut.get(n.id) || []).filter((c) => (nodesMap.get(c)?.rank ?? -1) > r);
          n.bary = succs.length
            ? succs.reduce((acc, c) => acc + (posInLayer.get(c) ?? 0), 0) / succs.length
            : (posInLayer.get(n.id) ?? 0);
        }
        layers[r].sort((a, b) => {
          if (Math.abs(a.bary - b.bary) > 0.05) return a.bary - b.bary;
          const sa = sgOrder.get(a.subgraphId) || 0;
          const sb = sgOrder.get(b.subgraphId) || 0;
          if (sa !== sb) return sa - sb;
          return a.orderIndex - b.orderIndex;
        });
        refreshLayerPos();
      }
    }
  }

  // Classify multi-semantic visual accent per node (Speed-Force Entry, Slate-Indigo Engine, Emerald State/Worker, Elixir Vault, Gold Decision)
  for (const n of nodes) {
    const rawIn = validEdges.filter((e) => e.to === n.id && e.from !== n.id).length;
    const rawOut = validEdges.filter((e) => e.from === n.id && e.to !== n.id).length;
    const probe = `${n.id} ${n.label}`;
    const isRoot = rawIn === 0 && rawOut > 0 && nodes.length >= 3;
    if (n.shape === "diamond" || /\b(falha|failure|diagnostico|gate|approval|aprovacao|deny|rejeitar)\b/i.test(probe)) {
      n.tone = "is-decision";
    } else if (isRoot && /\b(client|console|webhook|prep|checkout|master|wally_master_key|trigger|req|request)\b/i.test(probe)) {
      n.tone = "is-entry";
    } else if (/\b(vault|integrations|cofre|aes-256|aead|aad|secret|segredo)\b/i.test(probe) && n.shape !== "db" && !/\.dets\b/i.test(probe)) {
      n.tone = "is-vault";
    } else if (n.shape === "db" || /\.dets\b|\b(dets|ets|queue|store|storage|capacity|slots|helper|package|pacote|artefato)\b/i.test(probe)) {
      n.tone = "is-storage";
    } else if (isRoot || n.shape === "stadium") {
      n.tone = "is-entry";
    } else if (n.shape === "subroutine" || /\b(router|bandit|dispatcher|jobsup|jobsupervisor|supervisor|proc|hkdf|lint|unit|test|build|deploy|step|api)\b/i.test(probe)) {
      n.tone = "is-proc";
    } else {
      n.tone = "is-std";
    }
  }

  // Coordinate assignment for LR/RL vs TD/BT
  const isHoriz = dir === "LR" || dir === "RL";
  const orderedLayers = (dir === "RL" || dir === "BT") ? [...layers].reverse() : layers;
  const rankToVisualIdx = new Map();
  orderedLayers.forEach((layer, vIdx) => {
    for (const n of layer) rankToVisualIdx.set(n.id, vIdx);
  });

  // Edge label clearances between adjacent visual layers
  const gapExtras = new Array(Math.max(0, orderedLayers.length - 1)).fill(0);
  for (const e of validEdges) {
    if (!e.label || e.from === e.to) continue;
    const vi = rankToVisualIdx.get(e.from) ?? 0;
    const vj = rankToVisualIdx.get(e.to) ?? 0;
    const lo = Math.min(vi, vj);
    if (lo >= 0 && lo < gapExtras.length) {
      const pillW = measureMmTextPx(e.label, 11) + 20;
      gapExtras[lo] = Math.max(gapExtras[lo], isHoriz ? pillW + 22 : 34);
    }
  }

  const hasSubgraphs = subgraphs.length > 0;
  if (isHoriz) {
    const colWidths = orderedLayers.map((layer) => Math.max(110, ...layer.map((n) => n.w)));
    const colHeights = orderedLayers.map((layer) => {
      let h = 0;
      for (let i = 0; i < layer.length; i += 1) {
        if (i > 0) {
          const crossSg = layer[i].subgraphId !== layer[i - 1].subgraphId;
          h += crossSg && hasSubgraphs ? 54 : 24;
        }
        h += layer[i].h;
      }
      return h;
    });
    const maxColH = Math.max(60, ...colHeights);

    let cursorX = 0;
    for (let c = 0; c < orderedLayers.length; c += 1) {
      const layer = orderedLayers[c];
      const colW = colWidths[c];
      let cursorY = (maxColH - colHeights[c]) / 2;
      for (let r = 0; r < layer.length; r += 1) {
        const n = layer[r];
        if (r > 0) {
          const crossSg = layer[r].subgraphId !== layer[r - 1].subgraphId;
          cursorY += crossSg && hasSubgraphs ? 54 : 24;
        }
        n.x = cursorX + (colW - n.w) / 2;
        n.y = cursorY;
        cursorY += n.h;
      }
      const baseGap = hasSubgraphs ? 72 : 52;
      cursorX += colW + Math.max(baseGap, gapExtras[c] || 0);
    }
  } else {
    const rowHeights = orderedLayers.map((layer) => Math.max(44, ...layer.map((n) => n.h)));
    const rowWidths = orderedLayers.map((layer) => {
      let w = 0;
      for (let i = 0; i < layer.length; i += 1) {
        if (i > 0) {
          const crossSg = layer[i].subgraphId !== layer[i - 1].subgraphId;
          w += crossSg && hasSubgraphs ? 48 : 24;
        }
        w += layer[i].w;
      }
      return w;
    });
    const maxRowW = Math.max(140, ...rowWidths);

    let cursorY = 0;
    for (let r = 0; r < orderedLayers.length; r += 1) {
      const layer = orderedLayers[r];
      const rowH = rowHeights[r];
      let cursorX = (maxRowW - rowWidths[r]) / 2;
      for (let c = 0; c < layer.length; c += 1) {
        const n = layer[c];
        if (c > 0) {
          const crossSg = layer[c].subgraphId !== layer[c - 1].subgraphId;
          cursorX += crossSg && hasSubgraphs ? 48 : 24;
        }
        n.x = cursorX;
        n.y = cursorY + (rowH - n.h) / 2;
        cursorX += n.w;
      }
      const baseGap = hasSubgraphs ? 72 : 54;
      cursorY += rowH + Math.max(baseGap, gapExtras[r] || 0);
    }
  }

  // Compute subgraph bounding boxes (inner-to-outer padding, emitted outer-to-inner)
  const activeSubgraphs = [];
  const sgByDepthDesc = [...subgraphs].sort((a, b) => b.depth - a.depth);
  for (const sg of sgByDepthDesc) {
    const members = nodes.filter((n) => sg.nodeIds.has(n.id));
    if (!members.length) continue;
    const padSide = 16 + (sg.depth === 0 && subgraphs.length > 1 ? 6 : 0);
    const padTop = 34;
    const padBottom = 14;
    const minX = Math.min(...members.map((m) => m.x)) - padSide;
    const minY = Math.min(...members.map((m) => m.y)) - padTop;
    const maxX = Math.max(...members.map((m) => m.x + m.w)) + padSide;
    const maxY = Math.max(...members.map((m) => m.y + m.h)) + padBottom;
    const titleW = measureMmTextPx(sg.title, 11.5) + 28;
    sg.x = minX;
    sg.y = minY;
    sg.w = Math.max(maxX - minX, titleW);
    sg.h = maxY - minY;
    activeSubgraphs.push(sg);
  }
  activeSubgraphs.sort((a, b) => a.depth - b.depth);

  // Normalize coordinate space with clean outer margin
  const outerPad = 18;
  let globalMinX = Math.min(...nodes.map((n) => n.x));
  let globalMinY = Math.min(...nodes.map((n) => n.y));
  let globalMaxX = Math.max(...nodes.map((n) => n.x + n.w));
  let globalMaxY = Math.max(...nodes.map((n) => n.y + n.h));

  for (const sg of activeSubgraphs) {
    globalMinX = Math.min(globalMinX, sg.x);
    globalMinY = Math.min(globalMinY, sg.y);
    globalMaxX = Math.max(globalMaxX, sg.x + sg.w);
    globalMaxY = Math.max(globalMaxY, sg.y + sg.h);
  }
  if (validEdges.some((e) => e.from === e.to)) {
    globalMinY -= 26;
    globalMaxX += 26;
  }

  const shiftX = outerPad - globalMinX;
  const shiftY = outerPad - globalMinY;
  for (const n of nodes) {
    n.x += shiftX;
    n.y += shiftY;
  }
  for (const sg of activeSubgraphs) {
    sg.x += shiftX;
    sg.y += shiftY;
  }

  const svgW = Math.ceil(globalMaxX - globalMinX + outerPad * 2);
  const svgH = Math.ceil(globalMaxY - globalMinY + outerPad * 2);

  // Pre-sort outgoing/incoming ports per node to minimize local port crossovers
  const outByNode = new Map(nodes.map((n) => [n.id, []]));
  const inByNode = new Map(nodes.map((n) => [n.id, []]));
  validEdges.forEach((e) => {
    if (e.from === e.to) return;
    outByNode.get(e.from).push(e);
    inByNode.get(e.to).push(e);
  });
  for (const n of nodes) {
    const outs = outByNode.get(n.id);
    outs.sort((a, b) => {
      const na = nodesMap.get(a.to);
      const nb = nodesMap.get(b.to);
      return isHoriz ? (na.y - nb.y) : (na.x - nb.x);
    });
    const ins = inByNode.get(n.id);
    ins.sort((a, b) => {
      const na = nodesMap.get(a.from);
      const nb = nodesMap.get(b.from);
      return isHoriz ? (na.y - nb.y) : (na.x - nb.x);
    });
  }

  // Render Subgraphs
  const subgraphsSvg = activeSubgraphs
    .map(
      (sg) => `<g class="mm-subgraph">
      <rect class="mm-subgraph-box" x="${fmtMm(sg.x)}" y="${fmtMm(sg.y)}" width="${fmtMm(sg.w)}" height="${fmtMm(sg.h)}" rx="10" />
      <text class="mm-subgraph-title" x="${fmtMm(sg.x + 12)}" y="${fmtMm(sg.y + 18)}">${esc(sg.title)}</text>
    </g>`
    )
    .join("");

  // Render Edges & Edge Label Pills
  const placedPills = [];
  const edgesPaths = [];
  const edgesLabels = [];

  for (const e of validEdges) {
    const u = nodesMap.get(e.from);
    const v = nodesMap.get(e.to);
    const lineCls = e.kind === "dashed"
      ? "mm-edge-line mm-edge-dashed"
      : e.kind === "thick"
        ? "mm-edge-line mm-edge-thick"
        : "mm-edge-line";
    const markerAttr = e.arrow
      ? ` marker-end="url(#${e.kind === "thick" ? `mm-arr-strong-${uid}` : `mm-arr-std-${uid}`})"`
      : "";

    let d = "";
    let midX = 0;
    let midY = 0;

    if (u.id === v.id) {
      const sx = u.x + u.w * 0.72;
      const sy = u.y;
      const ex = u.x + u.w;
      const ey = u.y + u.h * 0.38;
      d = `M ${fmtMm(sx)} ${fmtMm(sy)} C ${fmtMm(sx)} ${fmtMm(sy - 28)}, ${fmtMm(ex + 30)} ${fmtMm(sy - 24)}, ${fmtMm(ex + 24)} ${fmtMm(ey)} C ${fmtMm(ex + 20)} ${fmtMm(ey + 10)}, ${fmtMm(ex + 8)} ${fmtMm(ey)}, ${fmtMm(ex + 2)} ${fmtMm(ey)}`;
      midX = ex + 16;
      midY = sy - 16;
    } else if (isHoriz) {
      const outs = outByNode.get(u.id);
      const ins = inByNode.get(v.id);
      const outIdx = outs.indexOf(e);
      const inIdx = ins.indexOf(e);
      const outSpan = Math.min(u.h * 0.56, Math.max(0, (outs.length - 1) * 9));
      const inSpan = Math.min(v.h * 0.56, Math.max(0, (ins.length - 1) * 9));
      const outOffset = outs.length > 1 ? -outSpan / 2 + (outIdx / (outs.length - 1)) * outSpan : 0;
      const inOffset = ins.length > 1 ? -inSpan / 2 + (inIdx / (ins.length - 1)) * inSpan : 0;

      const uCenterX = u.x + u.w / 2;
      const vCenterX = v.x + v.w / 2;
      const forward = vCenterX >= uCenterX;
      const x1 = forward ? u.x + u.w : u.x;
      const y1 = u.y + u.h / 2 + outOffset;
      const x2 = forward ? v.x - (e.arrow ? 2 : 0) : v.x + v.w + (e.arrow ? 2 : 0);
      const y2 = v.y + v.h / 2 + inOffset;
      const dx = Math.max(26, Math.abs(x2 - x1) * 0.46);
      const cx1 = forward ? x1 + dx : x1 - dx;
      const cx2 = forward ? x2 - dx : x2 + dx;
      d = `M ${fmtMm(x1)} ${fmtMm(y1)} C ${fmtMm(cx1)} ${fmtMm(y1)}, ${fmtMm(cx2)} ${fmtMm(y2)}, ${fmtMm(x2)} ${fmtMm(y2)}`;
      midX = 0.125 * x1 + 0.375 * cx1 + 0.375 * cx2 + 0.125 * x2;
      midY = 0.125 * y1 + 0.375 * y1 + 0.375 * y2 + 0.125 * y2;
    } else {
      const outs = outByNode.get(u.id);
      const ins = inByNode.get(v.id);
      const outIdx = outs.indexOf(e);
      const inIdx = ins.indexOf(e);
      const outSpan = Math.min(u.w * 0.56, Math.max(0, (outs.length - 1) * 12));
      const inSpan = Math.min(v.w * 0.56, Math.max(0, (ins.length - 1) * 12));
      const outOffset = outs.length > 1 ? -outSpan / 2 + (outIdx / (outs.length - 1)) * outSpan : 0;
      const inOffset = ins.length > 1 ? -inSpan / 2 + (inIdx / (ins.length - 1)) * inSpan : 0;

      const uCenterY = u.y + u.h / 2;
      const vCenterY = v.y + v.h / 2;
      const downward = vCenterY >= uCenterY;
      const x1 = u.x + u.w / 2 + outOffset;
      const y1 = downward ? u.y + u.h : u.y;
      const x2 = v.x + v.w / 2 + inOffset;
      const y2 = downward ? v.y - (e.arrow ? 2 : 0) : v.y + v.h + (e.arrow ? 2 : 0);
      const dy = Math.max(24, Math.abs(y2 - y1) * 0.46);
      const cy1 = downward ? y1 + dy : y1 - dy;
      const cy2 = downward ? y2 - dy : y2 + dy;
      d = `M ${fmtMm(x1)} ${fmtMm(y1)} C ${fmtMm(x1)} ${fmtMm(cy1)}, ${fmtMm(x2)} ${fmtMm(cy2)}, ${fmtMm(x2)} ${fmtMm(y2)}`;
      midX = 0.125 * x1 + 0.375 * x1 + 0.375 * x2 + 0.125 * x2;
      midY = 0.125 * y1 + 0.375 * cy1 + 0.375 * cy2 + 0.125 * y2;
    }

    edgesPaths.push(`<path class="${lineCls}" d="${d}" fill="none"${markerAttr} />`);

    if (e.label) {
      const pillW = Math.max(34, measureMmTextPx(e.label, 11) + 16);
      const pillH = 20;
      let py = midY;
      for (const prev of placedPills) {
        if (Math.abs(prev.x - midX) < (prev.w + pillW) / 2 + 4 && Math.abs(prev.y - py) < pillH + 2) {
          py = prev.y + pillH + 3;
        }
      }
      placedPills.push({ x: midX, y: py, w: pillW });
      edgesLabels.push(`<g class="mm-edge-tag">
        <rect class="mm-edge-pill" x="${fmtMm(midX - pillW / 2)}" y="${fmtMm(py - pillH / 2)}" width="${fmtMm(pillW)}" height="${fmtMm(pillH)}" rx="5" />
        <text class="mm-edge-label" x="${fmtMm(midX)}" y="${fmtMm(py)}" text-anchor="middle" dominant-baseline="central">${esc(e.label)}</text>
      </g>`);
    }
  }

  // Render Nodes with Exact Shapes
  const nodesSvg = nodes
    .map((n) => {
      const cx = n.x + n.w / 2;
      const cy = n.y + n.h / 2;
      let shapeSvg = "";
      let textCy = cy;

      if (n.shape === "diamond") {
        const pts = [
          `${fmtMm(cx)},${fmtMm(n.y)}`,
          `${fmtMm(n.x + n.w)},${fmtMm(cy)}`,
          `${fmtMm(cx)},${fmtMm(n.y + n.h)}`,
          `${fmtMm(n.x)},${fmtMm(cy)}`
        ].join(" ");
        shapeSvg = `<polygon class="mm-node-shape mm-node-diamond ${n.tone}" points="${pts}" />`;
      } else if (n.shape === "db") {
        const ry = 7;
        const topY = n.y + ry;
        const botY = n.y + n.h - ry;
        const bodyD = `M ${fmtMm(n.x)} ${fmtMm(topY)} L ${fmtMm(n.x)} ${fmtMm(botY)} A ${fmtMm(n.w / 2)} ${fmtMm(ry)} 0 0 0 ${fmtMm(n.x + n.w)} ${fmtMm(botY)} L ${fmtMm(n.x + n.w)} ${fmtMm(topY)} A ${fmtMm(n.w / 2)} ${fmtMm(ry)} 0 0 1 ${fmtMm(n.x)} ${fmtMm(topY)} Z`;
        shapeSvg = `<path class="mm-node-shape mm-node-db ${n.tone}" d="${bodyD}" />
          <ellipse class="mm-node-shape mm-node-db-cap ${n.tone}" cx="${fmtMm(cx)}" cy="${fmtMm(topY)}" rx="${fmtMm(n.w / 2)}" ry="${fmtMm(ry)}" />`;
        textCy = cy + 3;
      } else if (n.shape === "subroutine") {
        shapeSvg = `<rect class="mm-node-shape mm-node-subroutine ${n.tone}" x="${fmtMm(n.x)}" y="${fmtMm(n.y)}" width="${fmtMm(n.w)}" height="${fmtMm(n.h)}" rx="6" />
          <line class="mm-node-sub-bar" x1="${fmtMm(n.x + 9)}" y1="${fmtMm(n.y)}" x2="${fmtMm(n.x + 9)}" y2="${fmtMm(n.y + n.h)}" />
          <line class="mm-node-sub-bar" x1="${fmtMm(n.x + n.w - 9)}" y1="${fmtMm(n.y)}" x2="${fmtMm(n.x + n.w - 9)}" y2="${fmtMm(n.y + n.h)}" />`;
      } else if (n.shape === "stadium") {
        const rx = Math.round(n.h / 2);
        shapeSvg = `<rect class="mm-node-shape mm-node-stadium ${n.tone}" x="${fmtMm(n.x)}" y="${fmtMm(n.y)}" width="${fmtMm(n.w)}" height="${fmtMm(n.h)}" rx="${fmtMm(rx)}" />`;
      } else if (n.shape === "round") {
        shapeSvg = `<rect class="mm-node-shape mm-node-round ${n.tone}" x="${fmtMm(n.x)}" y="${fmtMm(n.y)}" width="${fmtMm(n.w)}" height="${fmtMm(n.h)}" rx="12" />`;
      } else {
        shapeSvg = `<rect class="mm-node-shape mm-node-rect ${n.tone}" x="${fmtMm(n.x)}" y="${fmtMm(n.y)}" width="${fmtMm(n.w)}" height="${fmtMm(n.h)}" rx="8" />`;
      }

      return `<g class="mm-node ${n.tone}">
        ${shapeSvg}
        ${renderCenteredSvgLines(n.lines, cx, textCy, lineH, "mm-node-text")}
      </g>`;
    })
    .join("");

  const sizeClass = svgW > 940 ? "mm-svg mm-svg-wide" : "mm-svg mm-svg-fit";
  const isArch = /\b(WallyWest\.|Bandit|Router|Dispatcher|HKDF|AES-256-GCM|DETS|JobSupervisor)\b/i.test(stmtLines.join(" "));
  const badgeLabel = isArch ? wwText("DIAGRAMA · ARQUITETURA", "DIAGRAM · ARCHITECTURE") : wwText("DIAGRAMA · FLUXO", "DIAGRAM · FLOW");
  const ariaTitle = `${badgeLabel}: ${nodes.length} ${wwText("nós e", "nodes and")} ${validEdges.length} ${wwText("conexões", "connections")}`;

  const svgHtml = `<svg class="${sizeClass}" width="${fmtMm(svgW)}" height="${fmtMm(svgH)}" viewBox="0 0 ${fmtMm(svgW)} ${fmtMm(svgH)}" role="img" aria-label="${esc(ariaTitle)}">
    <defs>
      <marker id="mm-arr-std-${uid}" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="8.5" markerHeight="8.5" markerUnits="userSpaceOnUse" orient="auto">
        <path class="mm-arrow" d="M 0.5 1.2 L 9 5 L 0.5 8.8 Z" />
      </marker>
      <marker id="mm-arr-strong-${uid}" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="9.5" markerHeight="9.5" markerUnits="userSpaceOnUse" orient="auto">
        <path class="mm-arrow mm-arrow-strong" d="M 0.5 1 L 9.2 5 L 0.5 9 Z" />
      </marker>
    </defs>
    <g class="mm-subgraphs">${subgraphsSvg}</g>
    <g class="mm-edges">${edgesPaths.join("")}${edgesLabels.join("")}</g>
    <g class="mm-nodes">${nodesSvg}</g>
  </svg>`;

  return { svgHtml, badgeLabel, ariaTitle };
}

function compileMermaidSequence(stmtLines, uid) {
  const actorsMap = new Map();
  const events = [];
  const frames = [];
  const frameStack = [];
  let autonumber = false;
  let msgSeq = 0;

  const ensureActor = (id, label, kind = "participant") => {
    let actor = actorsMap.get(id);
    if (!actor) {
      actor = {
        id,
        label: label || id,
        kind,
        index: actorsMap.size
      };
      actorsMap.set(id, actor);
    } else {
      if (label) actor.label = label;
      if (kind === "actor") actor.kind = "actor";
    }
    return actor;
  };

  for (const line of stmtLines) {
    if (/^autonumber\b/i.test(line)) {
      autonumber = true;
      continue;
    }
    if (/^(activate|deactivate|title)\b/i.test(line)) continue;

    const partMatch = line.match(/^(participant|actor)\s+([A-Za-z0-9_.-]+)(?:\s+as\s+([\s\S]+))?$/i);
    if (partMatch) {
      ensureActor(
        partMatch[2],
        partMatch[3] ? stripMmQuotes(partMatch[3]) : partMatch[2],
        partMatch[1].toLowerCase()
      );
      continue;
    }

    const frameStart = line.match(/^(loop|alt|opt|par|critical)\b\s*(.*)$/i);
    if (frameStart) {
      const f = {
        kind: frameStart[1].toUpperCase(),
        label: stripMmQuotes(frameStart[2] || ""),
        startEventIdx: events.length,
        dividers: [],
        endEventIdx: events.length
      };
      frames.push(f);
      frameStack.push(f);
      events.push({ type: "frame-pad", delta: 22 });
      continue;
    }

    const frameElse = line.match(/^(else|and)\b\s*(.*)$/i);
    if (frameElse && frameStack.length) {
      frameStack[frameStack.length - 1].dividers.push({
        eventIdx: events.length,
        label: stripMmQuotes(frameElse[2] || "")
      });
      events.push({ type: "frame-pad", delta: 20 });
      continue;
    }

    if (/^end$/i.test(line)) {
      if (frameStack.length) {
        const f = frameStack.pop();
        events.push({ type: "frame-pad", delta: 10 });
        f.endEventIdx = events.length;
      }
      continue;
    }

    const noteMatch = line.match(/^Note\s+(left of|right of|over)\s+([^:]+):\s*([\s\S]*)$/i);
    if (noteMatch) {
      const placement = noteMatch[1].toLowerCase();
      const targets = noteMatch[2]
        .split(",")
        .map((s) => s.trim())
        .filter(Boolean);
      if (targets.length) {
        targets.forEach((t) => ensureActor(t));
        events.push({
          type: "note",
          placement,
          from: targets[0],
          to: targets[targets.length > 1 ? 1 : 0],
          lines: wrapMermaidText(noteMatch[3], 30)
        });
      }
      continue;
    }

    const msgMatch = line.match(/^([A-Za-z0-9_.-]+?)\s*(-->>|->>|-->|->|--x|-x|--\)|-\))\s*([+-]?)([A-Za-z0-9_.-]+)\s*:\s*([\s\S]*)$/);
    if (msgMatch) {
      const fromId = msgMatch[1];
      const arrow = msgMatch[2];
      const toId = msgMatch[4];
      ensureActor(fromId);
      ensureActor(toId);
      msgSeq += 1;
      const prefix = autonumber ? `${msgSeq}. ` : "";
      events.push({
        type: "msg",
        from: fromId,
        to: toId,
        dashed: arrow.startsWith("--"),
        head: arrow.endsWith("x") ? "cross" : (arrow === "->" || arrow === "-->" ? "open" : "solid"),
        lines: wrapMermaidText(`${prefix}${stripMmQuotes(msgMatch[5])}`, 34)
      });
    }
  }

  const actors = [...actorsMap.values()];
  if (!actors.length) return null;

  const actorLineH = 15.5;
  for (const a of actors) {
    a.lines = wrapMermaidText(a.label, 22);
    const maxW = Math.max(58, ...a.lines.map((l) => measureMmTextPx(l, 12.2)));
    a.w = Math.ceil(maxW + (a.kind === "actor" ? 38 : 28));
    a.h = Math.max(42, Math.ceil(a.lines.length * actorLineH + 18));
  }
  const headerH = Math.max(...actors.map((a) => a.h));

  // Compute dynamic horizontal spacing between consecutive actor lifelines
  const minGaps = new Array(Math.max(0, actors.length - 1)).fill(0);
  for (let i = 0; i < minGaps.length; i += 1) {
    minGaps[i] = Math.ceil((actors[i].w + actors[i + 1].w) / 2 + 28);
  }

  for (const ev of events) {
    if (ev.type === "msg" && ev.from !== ev.to) {
      const ia = actorsMap.get(ev.from).index;
      const ib = actorsMap.get(ev.to).index;
      const lo = Math.min(ia, ib);
      const hi = Math.max(ia, ib);
      const span = hi - lo;
      const labelW = Math.max(60, ...ev.lines.map((l) => measureMmTextPx(l, 11.8))) + 38;
      const perGap = Math.ceil(labelW / span);
      for (let g = lo; g < hi; g += 1) {
        minGaps[g] = Math.max(minGaps[g], perGap);
      }
    }
  }

  const outerPadX = 24;
  const outerPadY = 18;
  actors[0].cx = outerPadX + actors[0].w / 2;
  for (let i = 1; i < actors.length; i += 1) {
    actors[i].cx = actors[i - 1].cx + minGaps[i - 1];
  }

  // Compute vertical timeline Y coordinates & right/left bounds
  let minBoundX = outerPadX;
  let maxBoundX = actors[actors.length - 1].cx + actors[actors.length - 1].w / 2 + outerPadX;
  const topBoxY = outerPadY;
  let cursorY = topBoxY + headerH + 22;
  const eventY = new Array(events.length + 1).fill(cursorY);

  for (let idx = 0; idx < events.length; idx += 1) {
    const ev = events[idx];
    eventY[idx] = cursorY;
    if (ev.type === "frame-pad") {
      cursorY += ev.delta;
    } else if (ev.type === "note") {
      const a1 = actorsMap.get(ev.from);
      const a2 = actorsMap.get(ev.to);
      const noteTextW = Math.max(84, ...ev.lines.map((l) => measureMmTextPx(l, 11.5)));
      ev.h = Math.max(32, ev.lines.length * 15 + 14);
      if (ev.placement === "left of") {
        ev.w = noteTextW + 24;
        ev.x = a1.cx - 16 - ev.w;
      } else if (ev.placement === "right of") {
        ev.w = noteTextW + 24;
        ev.x = a1.cx + 16;
      } else {
        const minCx = Math.min(a1.cx, a2.cx);
        const maxCx = Math.max(a1.cx, a2.cx);
        ev.w = Math.max(noteTextW + 26, maxCx - minCx + 76);
        ev.x = (minCx + maxCx) / 2 - ev.w / 2;
      }
      ev.y = cursorY;
      minBoundX = Math.min(minBoundX, ev.x - 14);
      maxBoundX = Math.max(maxBoundX, ev.x + ev.w + 14);
      cursorY += ev.h + 18;
    } else if (ev.type === "msg") {
      const labelH = ev.lines.length * 14.5;
      const maxLw = Math.max(40, ...ev.lines.map((l) => measureMmTextPx(l, 11.8)));
      if (ev.from === ev.to) {
        const a = actorsMap.get(ev.from);
        ev.y = cursorY + 8;
        ev.loopH = Math.max(24, labelH + 6);
        maxBoundX = Math.max(maxBoundX, a.cx + 46 + maxLw + 22);
        cursorY = ev.y + ev.loopH + 18;
      } else {
        ev.y = cursorY + labelH + 10;
        cursorY = ev.y + 18;
      }
    }
  }
  eventY[events.length] = cursorY;

  const bottomBoxY = cursorY + 8;
  const svgH = Math.ceil(bottomBoxY + headerH + outerPadY);

  if (minBoundX < outerPadX) {
    const shift = outerPadX - minBoundX;
    for (const a of actors) a.cx += shift;
    for (const ev of events) {
      if (ev.type === "note") ev.x += shift;
    }
    maxBoundX += shift;
  }
  const svgW = Math.ceil(maxBoundX);

  // Render Lifelines
  const lifelinesSvg = actors
    .map(
      (a) =>
        `<line class="mm-seq-lifeline" x1="${fmtMm(a.cx)}" y1="${fmtMm(topBoxY + headerH)}" x2="${fmtMm(a.cx)}" y2="${fmtMm(bottomBoxY)}" />`
    )
    .join("");

  // Render Optional Interaction Frames (loop / alt / opt / par)
  const framesSvg = frames
    .map((f) => {
      const fy1 = (eventY[f.startEventIdx] ?? topBoxY + headerH + 10) - 6;
      const fy2 = (eventY[f.endEventIdx] ?? cursorY) - 4;
      const fx = outerPadX - 8;
      const fw = svgW - (outerPadX - 8) * 2;
      const fh = Math.max(36, fy2 - fy1);
      const tagW = Math.max(44, measureMmTextPx(f.kind, 10.5) + 18);
      const dividers = f.dividers
        .map((d) => {
          const dy = eventY[d.eventIdx] ?? fy1 + 24;
          return `<line class="mm-seq-frame-div" x1="${fmtMm(fx)}" y1="${fmtMm(dy)}" x2="${fmtMm(fx + fw)}" y2="${fmtMm(dy)}" />
            ${d.label ? `<text class="mm-seq-frame-label" x="${fmtMm(fx + 10)}" y="${fmtMm(dy + 14)}">[${esc(d.label)}]</text>` : ""}`;
        })
        .join("");
      return `<g class="mm-seq-frame">
        <rect class="mm-seq-frame-box" x="${fmtMm(fx)}" y="${fmtMm(fy1)}" width="${fmtMm(fw)}" height="${fmtMm(fh)}" rx="6" />
        <path class="mm-seq-frame-tab" d="M ${fmtMm(fx)} ${fmtMm(fy1)} H ${fmtMm(fx + tagW)} V ${fmtMm(fy1 + 14)} L ${fmtMm(fx + tagW - 6)} ${fmtMm(fy1 + 20)} H ${fmtMm(fx)} Z" />
        <text class="mm-seq-frame-kind" x="${fmtMm(fx + 8)}" y="${fmtMm(fy1 + 13)}">${esc(f.kind)}</text>
        ${f.label ? `<text class="mm-seq-frame-label" x="${fmtMm(fx + tagW + 8)}" y="${fmtMm(fy1 + 14)}">[${esc(f.label)}]</text>` : ""}
        ${dividers}
      </g>`;
    })
    .join("");

  // Render Messages & Notes
  const eventsSvg = events
    .map((ev) => {
      if (ev.type === "note") {
        const fold = 8;
        const nx = ev.x;
        const ny = ev.y;
        const nw = ev.w;
        const nh = ev.h;
        const cardD = `M ${fmtMm(nx)} ${fmtMm(ny)} H ${fmtMm(nx + nw - fold)} L ${fmtMm(nx + nw)} ${fmtMm(ny + fold)} V ${fmtMm(ny + nh)} H ${fmtMm(nx)} Z`;
        const foldD = `M ${fmtMm(nx + nw - fold)} ${fmtMm(ny)} V ${fmtMm(ny + fold)} H ${fmtMm(nx + nw)}`;
        return `<g class="mm-seq-note-g">
          <path class="mm-seq-note" d="${cardD}" />
          <path class="mm-seq-note-fold" d="${foldD}" fill="none" />
          ${renderCenteredSvgLines(ev.lines, nx + nw / 2, ny + nh / 2, 15, "mm-seq-note-text")}
        </g>`;
      }
      if (ev.type === "msg") {
        const aFrom = actorsMap.get(ev.from);
        const aTo = actorsMap.get(ev.to);
        const lineCls = ev.dashed ? "mm-seq-msg-line mm-edge-dashed" : "mm-seq-msg-line";
        const markerId = ev.head === "cross"
          ? `mm-arr-cross-${uid}`
          : ev.head === "open"
            ? `mm-arr-open-${uid}`
            : `mm-arr-std-${uid}`;

        if (ev.from === ev.to) {
          const x0 = aFrom.cx;
          const y0 = ev.y;
          const y1 = ev.y + ev.loopH;
          const xLoop = x0 + 34;
          const loopD = `M ${fmtMm(x0)} ${fmtMm(y0)} H ${fmtMm(xLoop - 5)} Q ${fmtMm(xLoop)} ${fmtMm(y0)} ${fmtMm(xLoop)} ${fmtMm(y0 + 5)} V ${fmtMm(y1 - 5)} Q ${fmtMm(xLoop)} ${fmtMm(y1)} ${fmtMm(xLoop - 5)} ${fmtMm(y1)} H ${fmtMm(x0 + 3)}`;
          const midLoopY = (y0 + y1) / 2;
          const startTextY = midLoopY - ((ev.lines.length - 1) * 14.5) / 2;
          const tspans = ev.lines
            .map((ln, idx) => `<tspan x="${fmtMm(xLoop + 9)}" y="${fmtMm(startTextY + idx * 14.5)}">${esc(ln)}</tspan>`)
            .join("");
          return `<g class="mm-seq-msg">
            <path class="${lineCls}" d="${loopD}" fill="none" marker-end="url(#${markerId})" />
            <text class="mm-seq-msg-label" text-anchor="start" dominant-baseline="central">${tspans}</text>
          </g>`;
        }

        const goingRight = aTo.cx > aFrom.cx;
        const x1 = aFrom.cx;
        const x2 = goingRight ? aTo.cx - 2 : aTo.cx + 2;
        const midX = (aFrom.cx + aTo.cx) / 2;
        const labelBottomY = ev.y - 10;
        const startY = labelBottomY - (ev.lines.length - 1) * 14.5;
        const pillW = Math.max(40, ...ev.lines.map((l) => measureMmTextPx(l, 11.8))) + 14;
        const pillH = ev.lines.length * 14.5 + 6;
        const pillTop = startY - 9;
        const tspans = ev.lines
          .map((ln, idx) => `<tspan x="${fmtMm(midX)}" y="${fmtMm(startY + idx * 14.5)}">${esc(ln)}</tspan>`)
          .join("");

        return `<g class="mm-seq-msg">
          <rect class="mm-seq-msg-pill" x="${fmtMm(midX - pillW / 2)}" y="${fmtMm(pillTop)}" width="${fmtMm(pillW)}" height="${fmtMm(pillH)}" rx="4" />
          <text class="mm-seq-msg-label" text-anchor="middle" dominant-baseline="central">${tspans}</text>
          <line class="${lineCls}" x1="${fmtMm(x1)}" y1="${fmtMm(ev.y)}" x2="${fmtMm(x2)}" y2="${fmtMm(ev.y)}" marker-end="url(#${markerId})" />
        </g>`;
      }
      return "";
    })
    .join("");

  // Render Top & Bottom Participant Boxes
  const renderActorRow = (boxY, isTop) =>
    actors
      .map((a) => {
        const bx = a.cx - a.w / 2;
        let accentCls = "mm-seq-actor is-bottom";
        if (isTop) {
          if (/\b(queue|dets|ets|slots)\b/i.test(a.label)) {
            accentCls = "mm-seq-actor is-top is-storage";
          } else if (/\b(vault|cofre|aes-256|integrations)\b/i.test(a.label)) {
            accentCls = "mm-seq-actor is-top is-vault";
          } else if (a.kind === "actor" || a.index === 0) {
            accentCls = "mm-seq-actor is-top is-lead";
          } else {
            accentCls = "mm-seq-actor is-top";
          }
        }
        return `<g class="mm-seq-actor-g">
          <rect class="${accentCls}" x="${fmtMm(bx)}" y="${fmtMm(boxY)}" width="${fmtMm(a.w)}" height="${fmtMm(headerH)}" rx="8" />
          ${renderCenteredSvgLines(a.lines, a.cx, boxY + headerH / 2, actorLineH, "mm-node-text")}
        </g>`;
      })
      .join("");

  const sizeClass = svgW > 940 ? "mm-svg mm-svg-wide" : "mm-svg mm-svg-fit";
  const badgeLabel = wwText("DIAGRAMA · SEQUÊNCIA", "DIAGRAM · SEQUENCE");
  const ariaTitle = `${badgeLabel}: ${actors.length} ${wwText("participantes e", "participants and")} ${msgSeq} ${wwText("interações", "interactions")}`;

  const svgHtml = `<svg class="${sizeClass}" width="${fmtMm(svgW)}" height="${fmtMm(svgH)}" viewBox="0 0 ${fmtMm(svgW)} ${fmtMm(svgH)}" role="img" aria-label="${esc(ariaTitle)}">
    <defs>
      <marker id="mm-arr-std-${uid}" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="8.5" markerHeight="8.5" markerUnits="userSpaceOnUse" orient="auto">
        <path class="mm-arrow" d="M 0.5 1.2 L 9 5 L 0.5 8.8 Z" />
      </marker>
      <marker id="mm-arr-open-${uid}" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="8.5" markerHeight="8.5" markerUnits="userSpaceOnUse" orient="auto">
        <path class="mm-arrow-open" d="M 1.2 1.4 L 8.6 5 L 1.2 8.6" fill="none" />
      </marker>
      <marker id="mm-arr-cross-${uid}" viewBox="0 0 10 10" refX="7.5" refY="5" markerWidth="8.5" markerHeight="8.5" markerUnits="userSpaceOnUse" orient="auto">
        <path class="mm-arrow-open" d="M 2 2 L 8 8 M 8 2 L 2 8" fill="none" />
      </marker>
    </defs>
    <g class="mm-seq-lifelines">${lifelinesSvg}</g>
    <g class="mm-seq-frames">${framesSvg}</g>
    <g class="mm-seq-events">${eventsSvg}</g>
    <g class="mm-seq-actors-top">${renderActorRow(topBoxY, true)}</g>
    <g class="mm-seq-actors-bottom">${renderActorRow(bottomBoxY, false)}</g>
  </svg>`;

  return { svgHtml, badgeLabel, ariaTitle };
}

function mermaidHeaderIcon() {
  return '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="1.8" y="2.2" width="4.4" height="3.6" rx="1"/><rect x="9.8" y="2.2" width="4.4" height="3.6" rx="1"/><rect x="5.8" y="10.2" width="4.4" height="3.6" rx="1"/><path d="M4 5.8v2.2h8V5.8M8 8v2.2"/></svg>';
}

function renderMermaidFallbackBlock(rawCode, codeIdx) {
  return `<div class="doc-code-block">
    <div class="doc-code-head">
      <span class="doc-code-lang">${wwText("DIAGRAMA · MERMAID", "DIAGRAM · MERMAID")}</span>
      <button type="button" class="doc-copy-btn" data-action="copy-doc-code" data-code-idx="${codeIdx}">${vaultUiIcon("copy")}<span>${wwText("Copiar", "Copy")}</span></button>
    </div>
    <pre class="doc-pre"><code>${esc(rawCode)}</code></pre>
  </div>`;
}

function renderMermaidDiagram(rawCode, codeIdx) {
  try {
    const stmtLines = preprocessMermaidLines(rawCode);
    if (!stmtLines.length) return renderMermaidFallbackBlock(rawCode, codeIdx);

    const header = stmtLines[0];
    const rest = stmtLines.slice(1);
    const uid = `d${codeIdx}`;
    let compiled = null;

    const flowHdr = header.match(/^(?:flowchart|graph)(?:\s+(TB|TD|BT|LR|RL))?$/i);
    if (flowHdr) {
      compiled = compileMermaidFlowchart(rest, flowHdr[1] || "TD", uid);
    } else if (/^sequenceDiagram$/i.test(header)) {
      compiled = compileMermaidSequence(rest, uid);
    }

    if (!compiled || !compiled.svgHtml) {
      return renderMermaidFallbackBlock(rawCode, codeIdx);
    }

    return `<figure class="doc-mermaid-card" role="group" aria-label="${esc(compiled.ariaTitle)}">
      <div class="doc-mermaid-head">
        <span class="doc-mermaid-badge">${mermaidHeaderIcon()}<span>${esc(compiled.badgeLabel)}</span></span>
        <div class="doc-mermaid-actions">
          <button type="button" class="doc-mermaid-btn" data-action="toggle-mermaid-src" data-mermaid-idx="${codeIdx}" aria-expanded="false" aria-controls="mm-src-${codeIdx}"><span>${wwText("Código", "Source")}</span></button>
          <button type="button" class="doc-mermaid-btn" data-action="copy-doc-code" data-code-idx="${codeIdx}">${vaultUiIcon("copy")}<span>${wwText("Copiar", "Copy")}</span></button>
        </div>
      </div>
      <div class="doc-mermaid-stage">${compiled.svgHtml}</div>
      <pre id="mm-src-${codeIdx}" class="doc-pre doc-mermaid-pre" hidden><code>${esc(rawCode)}</code></pre>
    </figure>`;
  } catch (_err) {
    return renderMermaidFallbackBlock(rawCode, codeIdx);
  }
}

function renderMarkdown(markdown, currentTitle, currentSlug) {
  docCodeBlocks = [];
  const tocHeadings = [];
  const slugify = makeHeadingSlugger();
  const lines = String(markdown || "").replace(/\r\n/g, "\n").split("\n");
  const out = [];
  let i = 0;
  let seenFirstContent = false;
  const normalizedTitle = stripMarkdownInline(currentTitle || "").toLowerCase();

  while (i < lines.length) {
    const rawLine = lines[i];
    const trimmed = rawLine.trim();

    if (!trimmed) {
      i += 1;
      continue;
    }

    // 1. Fenced code block (```lang or ~~~lang)
    const fenceMatch = trimmed.match(/^(```|~~~)\s*([A-Za-z0-9_+.-]*)\s*$/);
    if (fenceMatch) {
      seenFirstContent = true;
      const marker = fenceMatch[1];
      const rawFenceLang = String(fenceMatch[2] || "").trim().toLowerCase();
      const langLabel = formatCodeLangLabel(rawFenceLang);
      const buf = [];
      i += 1;
      while (i < lines.length && !lines[i].trim().startsWith(marker)) {
        buf.push(lines[i]);
        i += 1;
      }
      if (i < lines.length) i += 1;
      const rawCode = buf.join("\n");
      const codeIdx = docCodeBlocks.length;
      docCodeBlocks.push(rawCode);
      if (rawFenceLang === "mermaid") {
        out.push(renderMermaidDiagram(rawCode, codeIdx));
        continue;
      }
      out.push(`<div class="doc-code-block">
        <div class="doc-code-head">
          <span class="doc-code-lang">${esc(langLabel)}</span>
          <button type="button" class="doc-copy-btn" data-action="copy-doc-code" data-code-idx="${codeIdx}">${vaultUiIcon("copy")}<span>${wwText("Copiar", "Copy")}</span></button>
        </div>
        <pre class="doc-pre"><code>${esc(rawCode)}</code></pre>
      </div>`);
      continue;
    }

    // 2. Docusaurus :::note / :::tip / :::warning / :::caution fence
    const colonFence = trimmed.match(/^:::(note|tip|info|important|warning|caution|danger)(?:\s+(.+))?$/i);
    if (colonFence) {
      seenFirstContent = true;
      const meta = docAdmonitionMeta(colonFence[1]);
      const customTitle = colonFence[2] ? stripMarkdownInline(colonFence[2]) : meta.label;
      const bodyLines = [];
      i += 1;
      while (i < lines.length && lines[i].trim() !== ":::") {
        bodyLines.push(lines[i]);
        i += 1;
      }
      if (i < lines.length) i += 1;
      const paragraphs = bodyLines.join("\n").split(/\n{2,}/).map((chunk) => chunk.trim()).filter(Boolean);
      const bodyHtml = paragraphs.map((p) => `<p>${renderInlineMarkdown(p.replace(/\n+/g, " "), currentSlug)}</p>`).join("");
      out.push(`<aside class="doc-admonition ${meta.cls}" role="note">
        <div class="doc-admonition-head">${meta.svg}<span>${esc(customTitle)}</span></div>
        <div class="doc-admonition-body">${bodyHtml}</div>
      </aside>`);
      continue;
    }

    // 3. Headings (#, ##, ###, ####)
    const headingMatch = trimmed.match(/^(#{1,4})\s+(.+?)\s*#*$/);
    if (headingMatch) {
      const hashes = headingMatch[1].length;
      const rawText = headingMatch[2].trim();
      const plainText = stripMarkdownInline(rawText);
      i += 1;
      if (!seenFirstContent && hashes === 1 && normalizedTitle && plainText.toLowerCase() === normalizedTitle) {
        seenFirstContent = true;
        continue;
      }
      seenFirstContent = true;
      const id = slugify(rawText);
      const tagLevel = hashes === 1 ? 2 : hashes;
      if (tagLevel === 2 || tagLevel === 3) {
        tocHeadings.push({ id, level: tagLevel, text: plainText });
      }
      out.push(`<h${tagLevel} id="${esc(id)}" class="doc-h${tagLevel}"><span>${renderInlineMarkdown(rawText, currentSlug)}</span><button type="button" class="doc-h-anchor" data-doc-scroll="${esc(id)}" aria-label="${wwText("Ir para seção", "Go to section")} ${esc(plainText)}">#</button></h${tagLevel}>`);
      continue;
    }

    // 4. Horizontal Rule
    if (/^(?:---|\*\*\*|___)\s*$/.test(trimmed)) {
      seenFirstContent = true;
      i += 1;
      out.push(`<hr class="doc-hr" />`);
      continue;
    }

    // 5. Standalone Image Figure
    const imgBlockMatch = trimmed.match(/^!\[([^\]]*)\]\(([^)]+)\)$/);
    if (imgBlockMatch) {
      seenFirstContent = true;
      i += 1;
      out.push(renderBlockImageFigure(imgBlockMatch[1], imgBlockMatch[2]));
      continue;
    }

    // 6. Blockquotes & GitHub Admonitions (> [!NOTE], > [!TIP], > [!IMPORTANT], > [!WARNING], > [!CAUTION])
    if (/^>\s?/.test(trimmed)) {
      seenFirstContent = true;
      const qLines = [];
      while (i < lines.length && /^>\s?/.test(lines[i].trim())) {
        qLines.push(lines[i].trim().replace(/^>\s?/, ""));
        i += 1;
      }
      const firstLine = (qLines[0] || "").trim();
      const ghAlert = firstLine.match(/^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\](?:\s+(.*))?$/i);
      if (ghAlert) {
        const meta = docAdmonitionMeta(ghAlert[1]);
        const customTitle = ghAlert[2] && ghAlert[2].trim() ? stripMarkdownInline(ghAlert[2]) : meta.label;
        const restText = qLines.slice(1).join("\n").trim();
        const paragraphs = restText
          ? restText.split(/\n{2,}/).map((chunk) => chunk.trim()).filter(Boolean)
          : [];
        const bodyHtml = paragraphs.map((p) => `<p>${renderInlineMarkdown(p.replace(/\n+/g, " "), currentSlug)}</p>`).join("");
        out.push(`<aside class="doc-admonition ${meta.cls}" role="note">
          <div class="doc-admonition-head">${meta.svg}<span>${esc(customTitle)}</span></div>
          ${bodyHtml ? `<div class="doc-admonition-body">${bodyHtml}</div>` : ""}
        </aside>`);
      } else {
        const paragraphs = qLines.join("\n").split(/\n{2,}/).map((chunk) => chunk.trim()).filter(Boolean);
        const bodyHtml = paragraphs.map((p) => `<p>${renderInlineMarkdown(p.replace(/\n+/g, " "), currentSlug)}</p>`).join("");
        out.push(`<blockquote class="doc-quote">${bodyHtml}</blockquote>`);
      }
      continue;
    }

    // 7. GFM Table
    if (trimmed.includes("|") && i + 1 < lines.length && isGfmSeparatorLine(lines[i + 1])) {
      seenFirstContent = true;
      const headers = splitGfmTableRow(trimmed);
      const aligns = parseGfmAlignments(lines[i + 1]);
      i += 2;
      const bodyRows = [];
      while (i < lines.length) {
        const rowTrim = lines[i].trim();
        if (!rowTrim || !rowTrim.includes("|") || /^(```|~~~|#|>)/.test(rowTrim)) break;
        bodyRows.push(splitGfmTableRow(rowTrim));
        i += 1;
      }
      const colCount = headers.length;
      const thHtml = headers.map((h, colIdx) => {
        const cls = aligns[colIdx] || "doc-align-left";
        return `<th scope="col" class="${cls}">${renderInlineMarkdown(h, currentSlug)}</th>`;
      }).join("");
      const trsHtml = bodyRows.map((cells) => {
        const tds = [];
        for (let c = 0; c < colCount; c += 1) {
          const cls = aligns[c] || "doc-align-left";
          tds.push(`<td class="${cls}">${renderInlineMarkdown(cells[c] || "", currentSlug)}</td>`);
        }
        return `<tr>${tds.join("")}</tr>`;
      }).join("");
      const captionLabel = headers.map(stripMarkdownInline).filter(Boolean).join(", ") || wwText("Dados de referência", "Reference data");
      out.push(`<div class="table-wrap doc-table-wrap"><table class="doc-table"><caption class="sr-only">${wwText("Tabela:", "Table:")} ${esc(captionLabel)}</caption><thead><tr>${thHtml}</tr></thead><tbody>${trsHtml}</tbody></table></div>`);
      continue;
    }

    // 8. Lists (- / * / 1.) with optional 2-space nested children
    const topListMatch = rawLine.match(/^(\s*)([-*]|\d+\.)\s+(.+)$/);
    if (topListMatch) {
      seenFirstContent = true;
      const baseIndent = topListMatch[1].length;
      const ordered = /\d+\./.test(topListMatch[2]);
      const items = [];
      while (i < lines.length) {
        const line = lines[i];
        if (!line.trim()) {
          if (i + 1 < lines.length && /^(\s*)([-*]|\d+\.)\s+/.test(lines[i + 1])) {
            i += 1;
            continue;
          }
          break;
        }
        const m = line.match(/^(\s*)([-*]|\d+\.)\s+(.+)$/);
        if (!m) {
          const contIndent = (line.match(/^(\s*)/) || ["", ""])[1].length;
          if (contIndent > baseIndent && items.length) {
            const lastItem = items[items.length - 1];
            if (lastItem.children && lastItem.children.length) {
              lastItem.children[lastItem.children.length - 1].text += ` ${line.trim()}`;
            } else {
              lastItem.text += ` ${line.trim()}`;
            }
            i += 1;
            continue;
          }
          break;
        }
        const indent = m[1].length;
        const isOrd = /\d+\./.test(m[2]);
        const itemText = m[3].trim();
        if (indent >= baseIndent + 2 && items.length) {
          const parent = items[items.length - 1];
          if (!parent.children) {
            parent.children = [];
            parent.childrenOrdered = isOrd;
          }
          parent.children.push({ text: itemText });
          i += 1;
          continue;
        }
        if (indent < baseIndent || isOrd !== ordered) break;
        items.push({ text: itemText, children: null, childrenOrdered: false });
        i += 1;
      }
      out.push(renderListItemsHtml(items, ordered, currentSlug));
      continue;
    }

    // 9. Paragraph
    seenFirstContent = true;
    const pLines = [];
    while (i < lines.length) {
      const candidate = lines[i];
      const cTrim = candidate.trim();
      if (!cTrim) break;
      if (
        /^(```|~~~|:::(note|tip|info|important|warning|caution|danger)\b|#{1,4}\s+|(?:---|\*\*\*|___)\s*$|>\s?|!\[[^\]]*\]\([^)]+\)$)/.test(cTrim)
        || /^(\s*)([-*]|\d+\.)\s+/.test(candidate)
        || (cTrim.includes("|") && i + 1 < lines.length && isGfmSeparatorLine(lines[i + 1]))
      ) {
        break;
      }
      pLines.push(cTrim);
      i += 1;
    }
    if (pLines.length) {
      out.push(`<p>${renderInlineMarkdown(pLines.join(" "), currentSlug)}</p>`);
    } else {
      out.push(`<p>${renderInlineMarkdown(trimmed, currentSlug)}</p>`);
      i += 1;
    }
  }

  return { html: out.join("\n"), tocHeadings };
}

function resolveActiveDocSlug() {
  const { slug } = parseDocsHash();
  if (slug) return slug;
  if (state.docsCatalog && state.docsCatalog.default_slug) return state.docsCatalog.default_slug;
  if (state.docsCatalog && Array.isArray(state.docsCatalog.articles) && state.docsCatalog.articles.length) {
    return state.docsCatalog.articles[0].slug;
  }
  return "introducao-e-arquitetura";
}

function scrollToDocHeading(anchorId) {
  if (!anchorId) return false;
  const el = document.getElementById(anchorId);
  if (!el) return false;
  const reduce = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  el.scrollIntoView({ behavior: reduce ? "auto" : "smooth", block: "start" });
  return true;
}

async function ensureDocsLoaded(shouldRender = true, forceReload = false) {
  const { slug, anchor } = parseDocsHash();
  if (anchor) {
    state.docsPendingAnchor = anchor.startsWith("doc-h-") ? anchor : baseHeadingSlug(anchor);
  }
  if (forceReload) {
    state.docsCatalog = null;
    state.docsArticlesBySlug = {};
    state.docsNotFoundSlug = "";
  }
  if (state.docsLoading) return;
  state.docsLoading = true;
  try {
    if (!state.health) {
      api("/health").then((h) => { state.health = h; }).catch(() => {});
    }
    if (!state.docsCatalog) {
      const catalog = await api(wwDocsPath("/api/v1/docs"));
      state.docsCatalog = {
        version: (catalog && catalog.version) || "0.1.0",
        default_slug: (catalog && catalog.default_slug) || "",
        categories: Array.isArray(catalog && catalog.categories) ? catalog.categories : [],
        articles: Array.isArray(catalog && catalog.articles) ? catalog.articles : []
      };
    }
    const targetSlug = slug || state.docsCatalog.default_slug || (state.docsCatalog.articles[0] && state.docsCatalog.articles[0].slug) || "";
    if (targetSlug && !state.docsArticlesBySlug[targetSlug]) {
      try {
        const article = await api(wwDocsPath(`/api/v1/docs/${encodeURIComponent(targetSlug)}`));
        if (article && article.slug) {
          state.docsArticlesBySlug[article.slug] = article;
          if (article.category) delete state.docsCollapsedCats[article.category];
        }
        state.docsNotFoundSlug = "";
      } catch (artErr) {
        if (artErr && artErr.status === 404) {
          state.docsNotFoundSlug = targetSlug;
        } else {
          throw artErr;
        }
      }
    } else if (targetSlug && state.docsArticlesBySlug[targetSlug]) {
      const cached = state.docsArticlesBySlug[targetSlug];
      if (cached && cached.category) delete state.docsCollapsedCats[cached.category];
      state.docsNotFoundSlug = "";
    }
    state.docsError = "";
    state.docsAuthBlocked = false;
  } catch (error) {
    if (error && error.handledByAuthGate) {
      state.docsLoading = false;
      return;
    }
    if (error && error.status === 401) {
      state.docsAuthBlocked = true;
      state.adminPanelOpen = true;
      state.docsError = wwText("Autenticação exigida (401). Informe um Bearer Token abaixo ou acesse o Manager (#/auth).", "Authentication required (401). Enter a Bearer token below or open Manager (#/auth).");
    } else {
      state.docsError = error.message || wwText("Falha ao carregar o catálogo de documentação.", "Failed to load the documentation catalog.");
    }
  } finally {
    state.docsLoading = false;
    if (shouldRender) render();
    if (state.docsPendingAnchor) {
      const pending = state.docsPendingAnchor;
      window.requestAnimationFrame(() => {
        if (scrollToDocHeading(pending)) {
          state.docsPendingAnchor = "";
        }
      });
    }
  }
}

function articleSearchMatch(article, query) {
  if (!query) return { matched: true, matchedHeadings: [] };
  const hayParts = [
    article.title,
    article.summary,
    article.category_title,
    ...(Array.isArray(article.tags) ? article.tags : [])
  ].filter(Boolean).join(" ").toLowerCase();
  const baseMatched = hayParts.includes(query);

  const slugify = makeHeadingSlugger();
  const matchedHeadings = [];
  (Array.isArray(article.headings) ? article.headings : []).forEach((h) => {
    const id = slugify(h && h.text);
    const plain = stripMarkdownInline(h && h.text);
    if (plain && plain.toLowerCase().includes(query)) {
      matchedHeadings.push({ id, text: plain });
    }
  });

  return {
    matched: baseMatched || matchedHeadings.length > 0,
    matchedHeadings: matchedHeadings.slice(0, 4)
  };
}

function docsNavTreeHtml(activeSlug) {
  const catalog = state.docsCatalog;
  if (!catalog || !Array.isArray(catalog.categories) || !catalog.categories.length) {
    return state.docsLoading
      ? `<p class="empty">${wwText("Carregando índice...", "Loading index...")}</p>`
      : `<p class="empty">${wwText("Nenhum guia indexado.", "No guides indexed.")}</p>`;
  }
  const query = String(state.docsSearch || "").trim().toLowerCase();
  const groupsHtml = catalog.categories.map((cat) => {
    const catId = cat.id || cat.slug;
    const catArticles = (catalog.articles || []).filter((art) => art.category === catId);
    const filtered = [];
    catArticles.forEach((art) => {
      const res = articleSearchMatch(art, query);
      if (res.matched) filtered.push({ art, matchedHeadings: res.matchedHeadings });
    });
    if (query && !filtered.length) return "";
    if (!catArticles.length) return "";

    const expanded = query ? true : !state.docsCollapsedCats[catId];
    const itemsHtml = filtered.map(({ art, matchedHeadings }) => {
      const isActive = art.slug === activeSlug;
      const subHits = query && matchedHeadings.length
        ? `<div class="docs-hit-sublist">${matchedHeadings.map((mh) => (
          `<a class="docs-hit-heading" href="#/docs/${esc(art.slug)}" data-doc-target-slug="${esc(art.slug)}" data-doc-target-anchor="${esc(mh.id)}">↳ ${esc(mh.text)}</a>`
        )).join("")}</div>`
        : "";
      return `<li class="docs-nav-item">
        <a class="docs-nav-link${isActive ? " is-active" : ""}" href="#/docs/${esc(art.slug)}" data-doc-nav-slug="${esc(art.slug)}"${isActive ? ' aria-current="page"' : ""}>
          <span class="docs-nav-link-text">${esc(art.title)}</span>
          <span class="docs-read-pill num">${esc(art.reading_minutes || 3)} min</span>
        </a>
        ${subHits}
      </li>`;
    }).join("");

    return `<section class="docs-cat" aria-label="${esc(cat.title)}">
      <button type="button" class="docs-cat-btn" data-action="toggle-docs-cat" data-cat="${esc(catId)}" data-focus-id="docs-cat-${esc(catId)}" aria-expanded="${expanded ? "true" : "false"}">
        <span class="docs-cat-title">
          <svg class="docs-cat-chev" viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m4.5 6 3.5 4 3.5-4"/></svg>
          <span>${esc(cat.title)}</span>
        </span>
        <span class="docs-cat-count">${filtered.length}</span>
      </button>
      <ul class="docs-cat-list"${expanded ? "" : " hidden"}>${itemsHtml}</ul>
    </section>`;
  }).filter(Boolean).join("");

  return groupsHtml || `<p class="empty">${wwText("Nenhum artigo ou tópico corresponde a", "No article or topic matches")} "${esc(state.docsSearch)}". <button type="button" class="quiet" data-action="clear-docs-search">${wwText("Limpar filtro", "Clear filter")}</button></p>`;
}

function updateDocsNavDom() {
  const treeEl = document.getElementById("docs-nav-tree");
  if (!treeEl) {
    render();
    return;
  }
  const activeSlug = resolveActiveDocSlug();
  treeEl.innerHTML = docsNavTreeHtml(activeSlug);
  const clearBtn = document.getElementById("docs-search-clear");
  const kbdHint = document.getElementById("docs-search-kbd");
  const hasQuery = Boolean(String(state.docsSearch || "").trim());
  if (clearBtn) clearBtn.hidden = !hasQuery;
  if (kbdHint) kbdHint.hidden = hasQuery;
  lastHtml = docsView();
}

function docsView() {
  const activeSlug = resolveActiveDocSlug();
  const catalog = state.docsCatalog;
  const article = state.docsArticlesBySlug[activeSlug] || null;
  const version = (catalog && catalog.version) || "0.1.0";
  const hasToken = Boolean(getAdminToken());
  const hasQuery = Boolean(String(state.docsSearch || "").trim());
  const totalCount = catalog && Array.isArray(catalog.articles) ? catalog.articles.length : 0;

  const headerTools = `<div class="docs-header-tools">
    <span class="docs-version-pill">Docs v${esc(version)}${totalCount ? ` · ${totalCount} ${wwText("guias", "guides")}` : ""}</span>
    <button type="button" class="admin-token-btn" data-action="toggle-admin-panel" data-focus-id="toggle-admin-panel" aria-expanded="${state.adminPanelOpen ? "true" : "false"}"><i class="token-dot${hasToken ? " is-active" : ""}" aria-hidden="true"></i><span>${wwText("Token Admin", "Admin token")}</span></button>
    <button type="button" class="secondary" data-action="refresh-docs" data-focus-id="refresh-docs" ${state.docsLoading ? "disabled" : ""}>${vaultUiIcon("refresh")}<span>${state.docsLoading ? wwText("Sincronizando...", "Syncing...") : wwText("Atualizar", "Refresh")}</span></button>
  </div>`;

  let articleBodyHtml = "";
  let tocHeadings = [];

  if (state.docsNotFoundSlug === activeSlug) {
    const fallbackSlug = (catalog && catalog.default_slug) || "";
    articleBodyHtml = `<div class="docs-article-inner">
      <p class="banner" role="alert">${wwText("O guia", "Guide")} <code>${esc(activeSlug)}</code> ${wwText("não foi encontrado no manifesto local.", "was not found in the local manifest.")}</p>
      ${fallbackSlug ? `<p><a class="button secondary" href="#/docs/${esc(fallbackSlug)}">${wwText("Abrir guia inicial", "Open the first guide")}</a></p>` : ""}
    </div>`;
  } else if (!article) {
    articleBodyHtml = `<div class="docs-article-inner"><p class="empty">${state.docsLoading ? wwText("Carregando guia técnico...", "Loading technical guide...") : wwText("Selecione um guia na árvore lateral.", "Select a guide in the sidebar tree.")}</p></div>`;
  } else {
    const rendered = renderMarkdown(article.markdown || "", article.title, article.slug);
    tocHeadings = rendered.tocHeadings;
    if (!tocHeadings.length && Array.isArray(article.headings) && article.headings.length) {
      const slugify = makeHeadingSlugger();
      tocHeadings = article.headings.map((h) => ({
        id: slugify(h && h.text),
        level: (h && h.level) || 2,
        text: stripMarkdownInline(h && h.text)
      }));
    }

    const tagsHtml = Array.isArray(article.tags) && article.tags.length
      ? `<span class="docs-tags">${article.tags.map((t) => `<span class="docs-tag">#${esc(t)}</span>`).join("")}</span>`
      : "";

    const inlineCtaHtml = article.related_route
      ? `<a class="quiet doc-help-link docs-inline-cta" href="${esc(article.related_route)}">${esc(article.related_label || wwText("Abrir tela relacionada", "Open related screen"))} →</a>`
      : "";

    const prevCard = article.prev && article.prev.slug
      ? `<a class="docs-pager-card is-prev" href="#/docs/${esc(article.prev.slug)}"><span class="docs-pager-k">← ${wwText("Anterior", "Previous")}</span><strong>${esc(article.prev.title)}</strong></a>`
      : `<div></div>`;
    const nextCard = article.next && article.next.slug
      ? `<a class="docs-pager-card is-next" href="#/docs/${esc(article.next.slug)}"><span class="docs-pager-k">${wwText("Próximo →", "Next →")}</span><strong>${esc(article.next.title)}</strong></a>`
      : `<div></div>`;
    const pagerHtml = (article.prev || article.next)
      ? `<nav class="docs-pager" aria-label="${wwText("Paginação entre artigos", "Article pagination")}">${prevCard}${nextCard}</nav>`
      : "";

    articleBodyHtml = `<div class="docs-article-inner">
      <nav class="docs-breadcrumb" aria-label="${wwText("Trilha da documentação", "Documentation breadcrumb")}">
        <a href="#/docs">${wwText("Documentação", "Documentation")}</a>
        <span aria-hidden="true">›</span>
        <span>${esc(article.category_title || wwText("Guia", "Guide"))}</span>
        <span aria-hidden="true">›</span>
        <strong aria-current="page">${esc(article.title)}</strong>
      </nav>
      <div class="docs-meta-row">
        <span class="docs-version-pill">v${esc(version)}</span>
        <span class="docs-reading-meta">${esc(article.reading_minutes || 4)} ${wwText("min de leitura", "min read")}</span>
        ${tagsHtml}
        ${inlineCtaHtml}
      </div>
      <h2 class="docs-article-title">${esc(article.title)}</h2>
      ${article.summary ? `<p class="docs-article-summary">${esc(article.summary)}</p>` : ""}
      <div class="doc-prose">${rendered.html}</div>
      ${pagerHtml}
    </div>`;
  }

  const tocListHtml = tocHeadings.length
    ? `<ul class="docs-toc-list">${tocHeadings.map((h) => (
      `<li><button type="button" class="docs-toc-link${h.level === 3 ? " is-h3" : ""}" data-doc-scroll="${esc(h.id)}">${esc(h.text)}</button></li>`
    )).join("")}</ul>`
    : `<p class="docs-console-desc">${wwText("Seção única de referência rápida.", "Single quick-reference section.")}</p>`;

  const consoleBoxHtml = article && article.related_route
    ? `<div class="docs-console-box">
        <p class="docs-console-k">${wwText("Usar na console", "Use in the console")}</p>
        <p class="docs-console-desc">${wwText("Abra diretamente a estação operacional vinculada a este guia.", "Open the operations station linked to this guide.")}</p>
        <a class="secondary doc-console-cta" href="${esc(article.related_route)}">${esc(article.related_label || wwText("Abrir tela relacionada", "Open related screen"))}</a>
      </div>`
    : "";

  const body = `<div id="docs-station" class="docs-station">
    ${adminTokenPanelHtml()}
    ${state.docsError ? `<p class="banner" role="alert">${esc(state.docsError)}</p>` : ""}
    <div class="docs-mobile-bar">
      <button type="button" class="secondary docs-mobile-toggle" data-action="toggle-docs-mobile-nav" data-focus-id="toggle-docs-mobile-nav" aria-expanded="${state.docsMobileNavOpen ? "true" : "false"}" aria-controls="docs-nav-rail">
        <span>${docHelpIconSvg()} ${wwText("Índice de guias &amp; busca", "Guide index &amp; search")}</span>
        <span>${state.docsMobileNavOpen ? wwText("Recolher", "Collapse") : wwText("Expandir", "Expand")}</span>
      </button>
    </div>
    <div class="docs-grid">
      <aside id="docs-nav-rail" class="docs-nav-rail${state.docsMobileNavOpen ? " is-open" : ""}" aria-label="${wwText("Índice da documentação", "Documentation index")}">
        <div class="docs-search-wrap">
          <label class="sr-only" for="docs-search">${wwText("Filtrar documentação por título, tag ou tópico", "Filter documentation by title, tag or topic")}</label>
          <input id="docs-search" type="search" placeholder="${wwText("Filtrar guias, tags ou tópicos...", "Filter guides, tags or topics...")}" value="${esc(state.docsSearch || "")}" autocomplete="off" />
          <kbd id="docs-search-kbd" class="kbd-hint" aria-hidden="true"${hasQuery ? " hidden" : ""}>/</kbd>
          <button id="docs-search-clear" type="button" class="secondary docs-search-clear" data-action="clear-docs-search" aria-label="${wwText("Limpar busca na documentação", "Clear documentation search")}"${hasQuery ? "" : " hidden"}>${wwText("Limpar", "Clear")}</button>
        </div>
        <nav id="docs-nav-tree" class="docs-nav-tree" aria-label="${wwText("Categorias e artigos", "Categories and articles")}">${docsNavTreeHtml(activeSlug)}</nav>
      </aside>
      <article class="docs-article-card" aria-label="${esc((article && article.title) || wwText("Artigo da documentação", "Documentation article"))}">
        ${articleBodyHtml}
      </article>
      <aside class="docs-toc-rail" aria-label="${wwText("Sumário desta página", "On this page")}">
        <div class="docs-toc-card">
          <p class="docs-toc-title">${wwText("Nesta página", "On this page")}</p>
          ${tocListHtml}
        </div>
        ${consoleBoxHtml}
      </aside>
    </div>
  </div>`;

  return shell(
    wwText("Documentação", "Documentation"),
    wwText("Manual operacional embarcado: arquitetura OTP, DAG Studio, cofre AES-256-GCM, webhooks assinados, operação em produção e referência REST /api/v1.", "Embedded operations manual: OTP architecture, DAG Studio, AES-256-GCM vault, signed webhooks, production operations and the REST /api/v1 reference."),
    body,
    headerTools,
    {
      eyebrow: wwText("PORTAL TÉCNICO · DOCUSAURUS CRAFT", "TECHNICAL PORTAL"),
      eyebrowTone: "elixir"
    }
  );
}
