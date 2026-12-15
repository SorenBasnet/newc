#!/usr/bin/env bash
# Configure (if needed) + build newc.app out of tree into build/app.
# If third_party/cef/current now points at a different CEF version than the
# one build/app was configured for, build/app is wiped and reconfigured.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[[ -f "$ROOT/third_party/cef/current/CMakeLists.txt" ]] || { echo "Run scripts/fetch_cef.sh first" >&2; exit 1; }
CEF_DIR="$(cd "$ROOT/third_party/cef/current" && pwd -P)"   # resolved dist dir
BUILD="$ROOT/build/app"
CACHE="$BUILD/CMakeCache.txt"
if [[ -f "$CACHE" ]]; then
  OLD="$(sed -n 's/^NEWC_CEF_DIR:INTERNAL=//p' "$CACHE")"
  OLD_SRC="$(sed -n 's/^CMAKE_HOME_DIRECTORY:INTERNAL=//p' "$CACHE")"
  if [[ "$OLD" != "$CEF_DIR" || "$OLD_SRC" != "$ROOT" ]]; then
    echo "CEF version or source dir changed; wiping $BUILD"
    rm -rf "$BUILD"
  fi
fi
cmake -G Ninja -DPROJECT_ARCH=arm64 -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
  -DCEF_ROOT="$CEF_DIR" -DNEWC_CEF_DIR:INTERNAL="$CEF_DIR" \
  -S "$ROOT" -B "$BUILD"
ninja -C "$BUILD" newc
"$ROOT/scripts/sign_app.sh" "$BUILD/Release/newc.app"
