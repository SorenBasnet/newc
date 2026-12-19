#!/usr/bin/env bash
# Compiles app/AI/SimplifiedView (Foundation + CryptoKit only) + simplified_tests.swift and runs it.
# No network needed; a live test against local Ollama runs only if it is up.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$ROOT/build/ai-tests"
mkdir -p "$OUT"
swiftc -O -o "$OUT/simplified" -module-name SimplifiedTests -parse-as-library \
  "$ROOT/app/AI/AIProvider.swift" "$ROOT/app/AI/AIClient.swift" "$ROOT/app/AI/AIChat.swift" \
  "$ROOT/app/AI/AnthropicClient.swift" "$ROOT/app/AI/OpenAICompatibleClient.swift" \
  "$ROOT"/app/AI/SimplifiedView/*.swift "$ROOT/tests/ai/simplified_tests.swift"
LIVE=0
if curl -s -m 2 http://localhost:11434/v1/models >/dev/null 2>&1; then LIVE=1; fi
"$OUT/simplified" "$ROOT/app/AI/SimplifiedView/Contract" "$LIVE"
