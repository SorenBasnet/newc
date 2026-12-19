#!/usr/bin/env bash
# Compiles the AI chat views with Theme + the Foundation-only AI files and runs smoke checks.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$ROOT/build/ai-tests"
mkdir -p "$OUT"
swiftc -O -o "$OUT/ui" -module-name UITests -parse-as-library \
  "$ROOT/app/AI/AIProvider.swift" "$ROOT/app/AI/AIClient.swift" "$ROOT/app/AI/AIChat.swift" \
  "$ROOT/app/Theme.swift" "$ROOT/app/AI/Chat/AIChatViews.swift" "$ROOT/tests/ai/ui_tests.swift"
"$OUT/ui"
