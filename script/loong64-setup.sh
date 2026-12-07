#!/usr/bin/env bash
# Prepares the LoongArch64 (loong64) native pieces that the npm registry does not
# install on this CPU by default. Run it after every `bun install`.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# Native dependencies are expected to live next to the opencode checkout:
#   $WORKSPACE/{opentui,fff,bun-pty,rolldown,lightningcss}
# Override with LOONG64_WORKSPACE or the individual *_BINDING/*_LIB variables.
WORKSPACE="${LOONG64_WORKSPACE:-$(cd "$ROOT/.." && pwd)}"

if [ "$(uname -m)" != "loongarch64" ] && [ "$(uname -m)" != "loong64" ]; then
  echo "loong64-setup: not a LoongArch64 host, nothing to do." >&2
  exit 0
fi

BUN="${BUN:-bun}"
ESBUILD_VERSIONS=(0.25.12 0.28.1 0.28.2)
ROLLUP_VERSION=4.62.4
OXIDE_VERSION=4.3.3
CACHE="${BUN_INSTALL_CACHE_DIR:-$HOME/.bun/install/cache}"

# 1. esbuild / rollup / fff optional native packages. Bun skips optional
#    dependencies whose cpu field does not include loong64, so install them
#    explicitly. They become root dependencies; that is what the V1 port did too.
for version in "${ESBUILD_VERSIONS[@]}"; do
  "$BUN" install --os="*" --cpu="*" "@esbuild/linux-loong64@${version}" >/dev/null
done
"$BUN" install --os="*" --cpu="*" "@rollup/rollup-linux-loong64-gnu@${ROLLUP_VERSION}" >/dev/null
"$BUN" install --os="*" --cpu="*" "@ff-labs/fff-bun@0.10.5" >/dev/null

# 2. Tailwind's oxide native binding has no loong64 build. Its WASI fallback is
#    still published, but Bun refuses to install cpu=wasm32 packages.
target="node_modules/@tailwindcss/oxide-wasm32-wasi"
if [ ! -f "$target/.loong64-$OXIDE_VERSION" ]; then
  tmp="$(mktemp -d)"
  curl -fsSL -o "$tmp/pkg.tgz" \
    "https://registry.npmjs.org/@tailwindcss/oxide-wasm32-wasi/-/oxide-wasm32-wasi-${OXIDE_VERSION}.tgz"
  tar -xzf "$tmp/pkg.tgz" -C "$tmp"
  rm -rf "$target"
  mkdir -p "$target"
  cp -r "$tmp/package/." "$target/"
  touch "$target/.loong64-$OXIDE_VERSION"
  rm -rf "$tmp"
fi

# 3. Bun 1.4.0's patchedDependencies writer does not truncate the target file,
#    leaving the tail of the unpatched chunk after the patched one. Reinstall the
#    package so the store copy comes from the clean patched cache.
for core in node_modules/.bun/@opentui+core@*/node_modules/@opentui/core/chunk-bun-psrb5060.js; do
  [ -f "$core" ] || continue
  if [ "$(tail -n 1 "$core")" != "//# sourceMappingURL=chunk-bun-psrb5060.js.map" ]; then
    store="$(dirname "$(dirname "$(dirname "$(dirname "$core")")")")"
    rm -rf "$store"
    "$BUN" install >/dev/null
    break
  fi
done

# 4. Bun 1.4.0 downloads the forced native packages to its cache but does not
#    always link them into the project. Link the cached copies by hand.
for version in "${ESBUILD_VERSIONS[@]}"; do
  src="$CACHE/@esbuild/linux-loong64@${version}@@@1"
  if [ -d "$src" ]; then
    mkdir -p node_modules/@esbuild
    ln -sfn "$src" "node_modules/@esbuild/linux-loong64"
  fi
done
src="$CACHE/@rollup/rollup-linux-loong64-gnu@${ROLLUP_VERSION}@@@1"
if [ -d "$src" ]; then
  mkdir -p node_modules/@rollup
  ln -sfn "$src" "node_modules/@rollup/rollup-linux-loong64-gnu"
fi

# 5. Link the locally built native bindings that npm does not publish for loong64.
#    rolldown is used by Vite; packages/cli/script/app-assets.ts reads this path.
ROLLDOWN_BINDING="${ROLLDOWN_BINDING:-$WORKSPACE/rolldown/target/release/rolldown-binding.linux-loong64-gnu.node}"
if [ -f "$ROLLDOWN_BINDING" ]; then
  mkdir -p packages/app/node_modules/.cache
  ln -sfn "$ROLLDOWN_BINDING" packages/app/node_modules/.cache/rolldown-binding.linux-loong64-gnu.node
else
  echo "loong64-setup: warning: rolldown binding not found at $ROLLDOWN_BINDING (set ROLLDOWN_BINDING or LOONG64_WORKSPACE; Web UI will be skipped)" >&2
fi

# lightningcss 1.32/1.33 are used by Vite/Tailwind to minify CSS.
LIGHTNINGCSS_BINDING="${LIGHTNINGCSS_BINDING:-$WORKSPACE/lightningcss/target/release/liblightningcss_node.so}"
if [ -f "$LIGHTNINGCSS_BINDING" ]; then
  for dir in node_modules/.bun/lightningcss@*/node_modules/lightningcss; do
    [ -d "$dir" ] || continue
    cp "$LIGHTNINGCSS_BINDING" "$dir/lightningcss.linux-loong64-gnu.node"
  done
else
  echo "loong64-setup: warning: lightningcss binding not found at $LIGHTNINGCSS_BINDING (set LIGHTNINGCSS_BINDING or LOONG64_WORKSPACE; Web UI will fail)" >&2
fi

# 6. rolldown's napi loader only reads NAPI_RS_NATIVE_LIBRARY_PATH. That variable is
#    global to every napi-rs package, so @tailwindcss/oxide would try to load the
#    rolldown binding too and lose its own Scanner export. Give rolldown a private
#    variable (app-assets.ts sets ROLLDOWN_NATIVE_LIBRARY_PATH on loong64).
if command -v python3 >/dev/null 2>&1; then
  python3 - <<'PY'
import glob
import io

needle = "\tfunction requireNative() {\n\t\tif (process.env.NAPI_RS_NATIVE_LIBRARY_PATH) try {"
insert = (
    "\tfunction requireNative() {\n"
    "\t\tif (process.env.ROLLDOWN_NATIVE_LIBRARY_PATH) try {\n"
    "\t\t\treturn __require(process.env.ROLLDOWN_NATIVE_LIBRARY_PATH);\n"
    "\t\t} catch (err) {\n"
    "\t\t\tloadErrors.push(err);\n"
    "\t\t}\n"
    "\t\telse if (process.env.NAPI_RS_NATIVE_LIBRARY_PATH) try {"
)
for path in glob.glob("node_modules/.bun/rolldown@*/node_modules/rolldown/dist/shared/binding-*.mjs"):
    source = io.open(path).read()
    if "ROLLDOWN_NATIVE_LIBRARY_PATH" in source or needle not in source:
        continue
    io.open(path, "w").write(source.replace(needle, insert, 1))
PY
fi

# 7. bun-pty ships x86_64/arm64 prebuilt libraries only. Build it from source
#    (see port.md) and expose it here; the CLI build embeds this file. Keep this
#    step last because any earlier `bun install` restores the x86_64 prebuild.
BUN_PTY_LIB="${BUN_PTY_LIB:-$WORKSPACE/bun-pty/rust-pty/target/release/librust_pty.so}"
if [ ! -f "$BUN_PTY_LIB" ]; then
  echo "loong64-setup: missing bun-pty library at $BUN_PTY_LIB (set BUN_PTY_LIB or LOONG64_WORKSPACE)" >&2
  exit 1
fi
for dir in \
  node_modules/bun-pty/rust-pty/target/release \
  node_modules/.bun/bun-pty@*/node_modules/bun-pty/rust-pty/target/release; do
  [ -d "$dir" ] || continue
  cp "$BUN_PTY_LIB" "$dir/librust_pty.so"
  cp "$BUN_PTY_LIB" "$dir/librust_pty_musl.so"
done

echo "loong64-setup: native dependencies ready."
