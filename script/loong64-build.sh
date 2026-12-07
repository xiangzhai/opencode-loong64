#!/usr/bin/env bash
# Builds and packs OpenCode for LoongArch64. Run after a fresh clone/checkout:
#
#   bash script/loong64-build.sh
#
# Optional environment:
#   LOONG64_WEB_UI=1        also build the embedded Web UI (needs the native rolldown binding)
#   OPENCODE_VERSION=...    override the generated version (default: <package version>-loong64.1)
#   LOONG64_WORKSPACE=...   directory that contains opencode/, opentui/, fff/, bun-pty/, ...
#   OPENTUI_LOONG64_LIB=... libopentui.so to embed (default: $LOONG64_WORKSPACE/opentui/...)
#   FFF_LOONG64_LIB=...     libfff_c.so to embed (default: $LOONG64_WORKSPACE/fff/...)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

WORKSPACE="${LOONG64_WORKSPACE:-$(cd "$ROOT/.." && pwd)}"
export LOONG64_WORKSPACE="$WORKSPACE"
export OPENTUI_LOONG64_LIB="${OPENTUI_LOONG64_LIB:-$WORKSPACE/opentui/packages/native/lib/loongarch64-linux/libopentui.so}"
export FFF_LOONG64_LIB="${FFF_LOONG64_LIB:-$WORKSPACE/fff/target/release/libfff_c.so}"
export PARCEL_WATCHER_LOONG64_NODE="${PARCEL_WATCHER_LOONG64_NODE:-$ROOT/packages/core/node_modules/@parcel/watcher/build/Release/watcher.node}"

if [ "$(uname -m)" != "loongarch64" ] && [ "$(uname -m)" != "loong64" ]; then
  echo "loong64-build: must run on a LoongArch64 host." >&2
  exit 1
fi

# AOSC OS has no bun package; the port keeps the bootstrap binary in ~/tools/bin.
if ! command -v bun >/dev/null 2>&1; then
  export PATH="$HOME/tools/bin:$PATH"
fi
command -v bun >/dev/null 2>&1 || {
  echo "loong64-build: bun not found; install the 1.4.0 loong64 build in ~/tools/bin" >&2
  exit 1
}

version="$(bun -e 'console.log(require("./package.json").version)')"
export OPENCODE_BUN_BOOTSTRAP=1
export OPENCODE_CHANNEL="${OPENCODE_CHANNEL:-dev}"
export OPENCODE_VERSION="${OPENCODE_VERSION:-${version}-loong64.1}"
export OPENCODE_RIPGREP_BIN="${OPENCODE_RIPGREP_BIN:-/usr/bin/rg}"
export OPENCODE_TARGET=linux-loong64

for f in "$OPENTUI_LOONG64_LIB" "$FFF_LOONG64_LIB"; do
  [ -f "$f" ] || echo "loong64-build: warning: missing sidecar $f" >&2
done

bash script/loong64-setup.sh

# app-assets.ts embeds the Web UI when the loong64 rolldown binding is present and
# otherwise warns and builds the CLI without it. Set LOONG64_WEB_UI=0 to skip it explicitly.
web_ui=()
if [ "${LOONG64_WEB_UI:-1}" = "0" ]; then
  web_ui+=(--skip-web-ui)
fi

bun run --cwd packages/cli build --skip-install "${web_ui[@]}"
bun run --cwd packages/cli pack

echo
echo "artifacts:"
ls -lh dist/archives/opencode-linux-loong64.tar.gz
ls -lh dist/npm/opencode-cli-linux-loong64-*.tgz
