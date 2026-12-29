// Pick a language before the other scripts build their labels and catalogs.
const wwLanguage = (() => {
  const override = new URLSearchParams(location.search).get("lang");
  if (override === "pt-BR" || override === "en") return override;
  try {
    const saved = localStorage.getItem("wally_language");
    if (saved === "pt-BR" || saved === "en") return saved;
  } catch (_) { /* Storage may be disabled. */ }
  return /^pt\b/i.test(navigator.language || "pt-BR") ? "pt-BR" : "en";
})();

function wwText(pt, en) {
  return wwLanguage === "en" ? en : pt;
}

function wwDocsPath(path) {
  if (wwLanguage !== "en") return path;
  return path + (path.includes("?") ? "&" : "?") + "lang=en";
}

function wwLanguagePicker() {
  return `<select class="ww-language" id="ww-language" aria-label="${wwText("Idioma", "Language")}">
    <option lang="pt-BR" value="pt-BR"${wwText(" selected", "")}>Português (BR)</option>
    <option lang="en" value="en"${wwText("", " selected")}>English</option>
  </select>`;
}

document.documentElement.lang = wwLanguage;
if (wwLanguage === "en") {
  document.title = "Wally West — pipeline console";
  document.querySelector(".skip").textContent = "Skip to main content";
  document.querySelector('meta[name="description"]').content =
    "Wally West — DAG pipelines, runs, forensic logs, ETS/DETS queue and local AES-256-GCM vault.";
}

// Reload to reset the article cache and all localized catalogs together.
// Never persist form contents (they may include credentials).
document.addEventListener("change", ({ target }) => {
  if (target.id !== "ww-language" || target.value === wwLanguage) return;
  const lang = target.value;
  if (lang !== "pt-BR" && lang !== "en") return;
  if (document.querySelector("#pipeline-form, input[type=password], [data-conn-field]") &&
      !window.confirm(wwText("A página será recarregada. Descartar alterações não salvas?",
        "The page will reload. Discard unsaved changes?"))) {
    target.value = wwLanguage;
    return;
  }
  const url = new URL(location.href);
  try {
    localStorage.setItem("wally_language", lang);
    url.searchParams.delete("lang");
  } catch (_) {
    url.searchParams.set("lang", lang);
  }
  if (url.href === location.href) location.reload();
  else location.replace(url.href);
});
