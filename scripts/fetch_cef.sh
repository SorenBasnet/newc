#!/usr/bin/env bash
# Fetch the CEF Standard Distribution (macOS arm64, branch 7871 / Chromium 150)
# into third_party/cef/<dist dir> and point third_party/cef/current at it.
#
# Usage:  scripts/fetch_cef.sh
#   CEF_VERSION=<full cef_version>  override, e.g. "150.0.21+ga61e9a5+chromium-150.0.7871.255"
#
# The tarball is deleted after a successful extract (the extracted tree is the
# source of truth; re-run re-downloads only if the version is not extracted).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CEF_DIR="$ROOT/third_party/cef"
INDEX_URL="https://cef-builds.spotifycdn.com/index.json"
PLATFORM="macosarm64"
BRANCH_MATCH="+chromium-150"   # branch 7871 == Chromium 150

mkdir -p "$CEF_DIR"
WORK="$(mktemp -d "$CEF_DIR/.fetch.XXXXXX")"   # fresh dir per run, inside git-ignored third_party/cef
trap 'rm -rf "$WORK"' EXIT

echo "Fetching index: $INDEX_URL"
curl -fsSL --retry 3 -o "$WORK/index.json" "$INDEX_URL"

# Prints: <cef_version> <file name> <sha1>
RESOLVED="$(/usr/bin/python3 -I - "$WORK/index.json" "$PLATFORM" "$BRANCH_MATCH" "${CEF_VERSION:-}" <<'PY'
import json, sys
path, plat, match, want = sys.argv[1:5]
with open(path) as f:
    versions = json.load(f)[plat]["versions"]
def key(v):                             # sort newest-first by numeric cef_version
    return tuple(int(x) for x in v["cef_version"].split("+")[0].split("."))
for v in sorted(versions, key=key, reverse=True):
    cv = v["cef_version"]
    if want:
        if cv != want: continue
    else:
        if v.get("channel") != "stable": continue
        if match not in cv or not v.get("chromium_version", "").startswith("150."): continue
    for fl in v["files"]:
        if fl["type"] == "standard":
            print(cv, fl["name"], fl["sha1"]); sys.exit(0)
sys.exit("no matching standard build found")
PY
)"
read -r VERSION FILE SHA1 <<<"$RESOLVED"
DIST="${FILE%.tar.bz2}"
echo "Resolved CEF version: $VERSION"
echo "Distribution:         $DIST"

if [[ -d "$CEF_DIR/$DIST" && -f "$CEF_DIR/$DIST/CMakeLists.txt" ]]; then
  echo "Already extracted: $CEF_DIR/$DIST (skipping download)"
else
  # '+' must be URL-encoded
  URL="https://cef-builds.spotifycdn.com/${FILE//+/%2B}"
  echo "Downloading $URL"
  curl -fL --progress-bar --retry 3 -o "$WORK/$FILE" "$URL"
  echo "$SHA1  $WORK/$FILE" | shasum -a 1 -c - >/dev/null \
    || { echo "SHA1 mismatch for $FILE" >&2; exit 1; }
  echo "SHA1 verified: $SHA1"
  mkdir "$WORK/extract"
  tar -xjf "$WORK/$FILE" -C "$WORK/extract"
  [[ -d "$WORK/extract/$DIST" ]] || { echo "unexpected archive layout" >&2; exit 1; }
  rm -rf "${CEF_DIR:?}/$DIST"   # drop any broken partial copy so mv cannot nest
  mv "$WORK/extract/$DIST" "$CEF_DIR/$DIST"
fi

ln -sfn "$DIST" "$CEF_DIR/current"
echo "third_party/cef/current -> $DIST"
