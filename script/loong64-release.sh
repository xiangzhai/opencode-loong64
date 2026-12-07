#!/usr/bin/env bash
# Publishes the LoongArch64 OpenCode build artifacts as a GitHub Release.
#
#   GITHUB_TOKEN=<pat> bash script/loong64-release.sh v2.4.5-loong64.1
#
# The token needs "Contents: Read and write" on the target repository
# (a fine-grained PAT scoped to xiangzhai/opencode-loong64 is enough).
#
# Optional environment:
#   GITHUB_REPOSITORY  owner/repo, default: xiangzhai/opencode-loong64
#   DIST               artifact root, default: <repo>/dist
#   DRAFT=1            create the release as a draft
#   DRY_RUN=1          print what would be uploaded and exit
#
# Extra arguments after the tag are uploaded instead of the default artifacts:
#   GITHUB_TOKEN=... bash script/loong64-release.sh v2.4.5-loong64.1 path/to/*.tar.gz
set -euo pipefail

REPO="${GITHUB_REPOSITORY:-xiangzhai/opencode-loong64}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="${DIST:-$ROOT/dist}"
TAG="${1:-}"

usage() {
  echo "usage: GITHUB_TOKEN=<pat> $0 <tag> [artifact ...]" >&2
  echo "       tag must look like v2.4.5-loong64.1" >&2
  exit 2
}

[ -n "$TAG" ] || usage
[[ "$TAG" =~ ^v[0-9][0-9A-Za-z._-]*$ ]] || usage
if [ $# -gt 0 ]; then shift; fi

files=("$@")
if [ ${#files[@]} -eq 0 ]; then
  files=("$DIST/archives/opencode-linux-loong64.tar.gz")
  shopt -s nullglob
  files+=("$DIST"/npm/*.tgz)
  shopt -u nullglob
fi

for file in "${files[@]}"; do
  [ -f "$file" ] || { echo "missing artifact: $file" >&2; exit 1; }
done

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# Checksums use the asset file names, not the local paths.
checksums="$tmp/SHA256SUMS"
: > "$checksums"
for file in "${files[@]}"; do
  (cd "$(dirname "$file")" && sha256sum "$(basename "$file")") >> "$checksums"
done
files+=("$checksums")

echo "repository: $REPO"
echo "tag:        $TAG"
for file in "${files[@]}"; do
  printf 'asset:      %-60s %s\n' "$(basename "$file")" "$(numfmt --to=iec "$(stat -c %s "$file")" 2>/dev/null || stat -c %s "$file")"
done

if [ "${DRY_RUN:-0}" = "1" ]; then
  echo
  echo "DRY_RUN=1, nothing uploaded."
  cat "$checksums"
  exit 0
fi

[ -n "${GITHUB_TOKEN:-}" ] || { echo "GITHUB_TOKEN is required" >&2; exit 2; }
command -v python3 >/dev/null || { echo "python3 is required to parse API responses" >&2; exit 2; }

api="https://api.github.com/repos/$REPO"
auth=(-H "Authorization: Bearer $GITHUB_TOKEN" -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28")

json_field() {
  python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$1" "$2"
}

hint_403() {
  echo "GitHub returned 403: the token is valid but cannot write to $REPO." >&2
  echo "  - fine-grained PAT: Repository permissions -> Contents: Read and write" >&2
  echo "  - Repository access must include $REPO, not 'Public repositories (read-only)'" >&2
  echo "  - or use a classic PAT with the repo (or public_repo) scope" >&2
}

# find_asset_id <release-id> <name>
find_asset_id() {
  curl -sS --retry 3 --connect-timeout 30 "${auth[@]}" -o "$tmp/assets.json" "$api/releases/$1/assets?per_page=100"
  python3 -c '
import json, sys
name = sys.argv[2]
for asset in json.load(open(sys.argv[1])):
    if asset["name"] == name:
        print(asset["id"])
        break
' "$tmp/assets.json" "$2"
}

notes="$tmp/notes.md"
{
  echo "OpenCode LoongArch64 (loong64) CLI/TUI build \`$TAG\`."
  echo
  echo "Built on AOSC OS 14.0.3 / LoongArch64 3A6000. See [port.md](https://github.com/$REPO/blob/main/port.md) for the full porting guide and source patches."
  echo
  echo "## Install"
  echo
  echo '```bash'
  echo "mkdir -p ~/opencode-loong64"
  echo "curl -fLO https://github.com/$REPO/releases/download/$TAG/opencode-linux-loong64.tar.gz"
  echo "curl -fLO https://github.com/$REPO/releases/download/$TAG/SHA256SUMS"
  echo "sha256sum -c SHA256SUMS"
  echo "tar xzf opencode-linux-loong64.tar.gz -C ~/opencode-loong64"
  echo "~/opencode-loong64/opencode --version"
  echo '```'
  echo
  echo "Keep the whole directory together: \`libopentui.so\`, \`parcel-watcher.node\` and \`libfff_c.so\` are sidecars loaded from \`dirname(process.execPath)\`. Copying only the \`opencode\` binary loses the TUI, the file watcher and file search."
  echo
  echo "## Runtime requirements"
  echo
  echo "| Dependency | Requirement |"
  echo "| --- | --- |"
  echo "| glibc | >= 2.38 |"
  echo "| ICU | 78.x (\`libicui18n.so.78\`, \`libicuuc.so.78\`) |"
  echo "| libstdc++ | GLIBCXX_3.4.31 |"
  echo "| zlib | 1.x |"
  echo
  echo "## Assets"
  echo
  for file in "${files[@]}"; do
    echo "- \`$(basename "$file")\`"
  done
} > "$notes"

python3 -c '
import json, sys
print(json.dumps({
    "tag_name": sys.argv[1],
    "name": sys.argv[1],
    "target_commitish": "main",
    "body": open(sys.argv[2]).read(),
    "draft": sys.argv[3] == "1",
    "prerelease": False,
}, ensure_ascii=False))
' "$TAG" "$notes" "${DRAFT:-0}" > "$tmp/release.json"

echo "==> checking token"
code="$(curl -sS --retry 2 --connect-timeout 30 "${auth[@]}" -o "$tmp/user.json" -w '%{http_code}' https://api.github.com/user)"
case "$code" in
  200)
    echo "    authenticated as $(json_field "$tmp/user.json" login)"
    ;;
  401)
    echo "GitHub rejected the token: 401 Bad credentials." >&2
    echo "  - make sure GITHUB_TOKEN is a real PAT, not the github_pat_xxx placeholder" >&2
    echo "  - check it has not expired or been revoked" >&2
    echo '  - strip any newline from the token, e.g. GITHUB_TOKEN="$(tr -d "\r\n" < token.txt)"' >&2
    exit 1
    ;;
  *)
    cat "$tmp/user.json" >&2
    exit 1
    ;;
esac

echo "==> checking access to $REPO"
code="$(curl -sS --retry 2 --connect-timeout 30 "${auth[@]}" -o "$tmp/repo.json" -w '%{http_code}' "$api")"
case "$code" in
  200)
    if [ "$(python3 -c 'import json, sys; print(str(json.load(open(sys.argv[1]))["permissions"]["push"]).lower())' "$tmp/repo.json")" != "true" ]; then
      echo "Token can read $REPO but cannot write to it. Give it Contents: Read and write." >&2
      exit 1
    fi
    echo "    write access ok"
    ;;
  404)
    echo "Token cannot see $REPO. For a fine-grained PAT, select this repository under Repository access." >&2
    exit 1
    ;;
  *)
    cat "$tmp/repo.json" >&2
    exit 1
    ;;
esac

echo
echo "==> looking up release $TAG"
code="$(curl -sS --retry 3 --connect-timeout 30 "${auth[@]}" -o "$tmp/existing.json" -w '%{http_code}' "$api/releases/tags/$TAG")"
if [ "$code" = "200" ]; then
  release_id="$(json_field "$tmp/existing.json" id)"
  echo "    reusing release $release_id"
else
  if [ "$code" != "404" ]; then
    cat "$tmp/existing.json" >&2
    exit 1
  fi
  echo "==> creating release $TAG"
  code="$(curl -sS --retry 3 --connect-timeout 30 "${auth[@]}" -X POST -H 'Content-Type: application/json' --data-binary @"$tmp/release.json" -o "$tmp/created.json" -w '%{http_code}' "$api/releases")"
  if [ "$code" != "201" ]; then
    cat "$tmp/created.json" >&2
    [ "$code" = "403" ] && hint_403
    exit 1
  fi
  release_id="$(json_field "$tmp/created.json" id)"
fi

for file in "${files[@]}"; do
  name="$(basename "$file")"
  echo "==> uploading $name"
  asset_id="$(find_asset_id "$release_id" "$name")"
  if [ -n "$asset_id" ]; then
    echo "    replacing existing asset $asset_id"
    curl -sS --retry 3 --connect-timeout 30 "${auth[@]}" -X DELETE "$api/releases/assets/$asset_id" >/dev/null
  fi
  code="$(curl -sS --connect-timeout 30 "${auth[@]}" -X POST \
    -H "Content-Type: application/octet-stream" \
    --data-binary @"$file" \
    -o "$tmp/upload.json" -w '%{http_code}' \
    "https://uploads.github.com/repos/$REPO/releases/$release_id/assets?name=$name")"
  if [ "$code" != "201" ]; then
    cat "$tmp/upload.json" >&2
    [ "$code" = "403" ] && hint_403
    exit 1
  fi
  echo "    ok: $(json_field "$tmp/upload.json" browser_download_url)"
done

echo
echo "release: https://github.com/$REPO/releases/tag/$TAG"