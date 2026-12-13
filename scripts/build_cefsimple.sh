#!/usr/bin/env bash
# Configure + build CEF's bundled cefsimple sample out of tree into build/cef.
# If third_party/cef/current now points at a different CEF version than the
# one build/cef was configured for, build/cef is wiped and reconfigured.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[[ -f "$ROOT/third_party/cef/current/CMakeLists.txt" ]] || { echo "Run scripts/fetch_cef.sh first" >&2; exit 1; }
SRC="$(cd "$ROOT/third_party/cef/current" && pwd -P)"   # resolved dist dir, not the symlink
BUILD="$ROOT/build/cef"
CACHE="$BUILD/CMakeCache.txt"
if [[ -f "$CACHE" ]]; then
  OLD="$(sed -n 's/^CMAKE_HOME_DIRECTORY:INTERNAL=//p' "$CACHE")"
  if [[ "$OLD" != "$SRC" ]]; then
    echo "CEF version changed ($OLD -> $SRC); wiping $BUILD"
    rm -rf "$BUILD"
  fi
fi
cmake -G Ninja -DPROJECT_ARCH=arm64 -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
  -S "$SRC" -B "$BUILD"
ninja -C "$BUILD" cefsimple
