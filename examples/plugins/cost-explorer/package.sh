#!/usr/bin/env bash
set -euo pipefail

# Packages the Cost Explorer plugin into a closed, deterministic .tgz archive
# compliant with Wally West v0.9.0 Plugin SDK (ADR-119 / E-07 / E-08):
# - Updates SHA-256 hashes of frontend/index.js and frontend/styles.css in wally-plugin.json
# - Verifies no dotfiles, no .html/.mjs/.wasm, no secrets, no inline style= or eval
# - Builds cost-explorer-<version>.tgz and cost-explorer-<version>.tgz.sha256

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

BACKEND_URL_OVERRIDE=""
POSITIONAL_OUT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --backend-url)
      BACKEND_URL_OVERRIDE="${2:?--backend-url requires a URL argument}"
      shift 2
      ;;
    --backend-url=*)
      BACKEND_URL_OVERRIDE="${1#--backend-url=}"
      shift
      ;;
    *)
      POSITIONAL_OUT="$1"
      shift
      ;;
  esac
done

OUT_DIR="${POSITIONAL_OUT:-$SCRIPT_DIR}"
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

STAGE_DIR=""
cleanup_stage() {
  if [ -n "$STAGE_DIR" ] && [ -d "$STAGE_DIR" ]; then
    rm -rf "$STAGE_DIR"
  fi
}
trap cleanup_stage EXIT

if [ -n "$BACKEND_URL_OVERRIDE" ]; then
  STAGE_DIR="$(mktemp -d)"
  mkdir -p "$STAGE_DIR/frontend"
  cp -a wally-plugin.json "$STAGE_DIR/wally-plugin.json"
  cp -a frontend/index.js "$STAGE_DIR/frontend/index.js"
  cp -a frontend/styles.css "$STAGE_DIR/frontend/styles.css"
  cd "$STAGE_DIR"
fi

BACKEND_URL_OVERRIDE="$BACKEND_URL_OVERRIDE" python3 - <<'PY'
import hashlib
import json
import os
import pathlib
import re
import sys

root = pathlib.Path(".")
manifest_path = root / "wally-plugin.json"
manifest = json.loads(manifest_path.read_text(encoding="utf-8"))

override_url = os.environ.get("BACKEND_URL_OVERRIDE", "").strip()
if override_url:
    if "backend" not in manifest or not isinstance(manifest["backend"], dict):
        manifest["backend"] = {}
    manifest["backend"]["url"] = override_url

entry_path = root / manifest["frontend"]["entry"]
if not entry_path.is_file():
    sys.exit(f"Missing frontend entry: {entry_path}")

def sha256_file(p: pathlib.Path) -> str:
    return hashlib.sha256(p.read_bytes()).hexdigest()

def validate_bundle_file(rel: str) -> None:
    if rel.startswith(".") or "/." in rel or ".." in rel.split("/"):
        sys.exit(f"Forbidden dotfile/traversal path: {rel}")
    forbidden_ext = (".html", ".htm", ".mjs", ".wasm", ".sh", ".exe")
    if rel.lower().endswith(forbidden_ext):
        sys.exit(f"Forbidden file extension in package: {rel}")
    data = (root / rel).read_bytes()
    text = data.decode("utf-8")
    if text.lstrip().startswith("<"):
        sys.exit(f"Polyglot/HTML prefix rejected in {rel}")
    for pat in (r"AKIA[0-9A-Z]{16}", r"-----BEGIN ", r"wally_plg_[0-9a-f]{8}_"):
        if re.search(pat, text):
            sys.exit(f"Potential secret detected in {rel} matching {pat}")
    if rel.endswith(".js"):
        if re.search(r"\beval\s*\(", text) or "innerHTML" in text or "style=" in text:
            sys.exit(f"Disallowed JS pattern (eval/innerHTML/style=) in {rel}")

validate_bundle_file(manifest["frontend"]["entry"])
manifest["frontend"]["sha256"] = sha256_file(entry_path)

for asset in manifest["frontend"].get("assets", []):
    rel = asset["path"]
    asset_file = root / rel
    if not asset_file.is_file():
        sys.exit(f"Missing frontend asset: {rel}")
    validate_bundle_file(rel)
    asset["sha256"] = sha256_file(asset_file)

manifest_path.write_text(
    json.dumps(manifest, indent=2, ensure_ascii=False) + "\n",
    encoding="utf-8",
)
print(f"Updated wally-plugin.json (entry sha256={manifest['frontend']['sha256'][:12]}...)")
PY

VERSION="$(python3 -c 'import json; print(json.load(open("wally-plugin.json"))["version"])')"
ID="$(python3 -c 'import json; print(json.load(open("wally-plugin.json"))["id"])')"
PKG_NAME="${ID}-${VERSION}.tgz"
PKG_PATH="${OUT_DIR}/${PKG_NAME}"
SHA_PATH="${PKG_PATH}.sha256"

# Closed package: ONLY wally-plugin.json + declared frontend files (no ./ prefix, no dotfiles).
FILES=(
  "wally-plugin.json"
  "frontend/index.js"
  "frontend/styles.css"
)

tar \
  --sort=name \
  --mtime='@0' \
  --owner=0 \
  --group=0 \
  --numeric-owner \
  -czf "$PKG_PATH" \
  "${FILES[@]}"

SHA256="$(sha256sum "$PKG_PATH" | awk '{print $1}')"
printf "%s  %s\n" "$SHA256" "$PKG_NAME" > "$SHA_PATH"

echo "Package created: $PKG_PATH"
echo "SHA-256:         $SHA256"
echo "Checksum file:   $SHA_PATH"
