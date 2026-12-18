#!/usr/bin/env bash
# Compiles and runs tests/bridge/scan_rules_test.mm (Foundation only; no CEF needed).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$ROOT/build/bridge-tests"
mkdir -p "$OUT"
clang++ -std=c++20 -fobjc-arc -Wall -Werror -I "$ROOT/bridge" -framework Foundation \
  -o "$OUT/scan_rules_test" "$ROOT/tests/bridge/scan_rules_test.mm"
"$OUT/scan_rules_test"
