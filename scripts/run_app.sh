#!/usr/bin/env bash
# Run build/app newc.app's binary directly (stderr stays in this terminal).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT/build/app/Release/newc.app/Contents/MacOS/newc"
[[ -x "$BIN" ]] || { echo "Not built; run scripts/build_app.sh" >&2; exit 1; }
exec "$BIN" "$@"
