#!/usr/bin/env bash
# Compiles the Foundation-only app/AI files + harness.swift, runs them against tests/ai/mock_server.py.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$ROOT/build/ai-tests"
mkdir -p "$OUT"
rm -f "$OUT/requests.jsonl" "$OUT/server.out"
touch "$OUT/requests.jsonl"

swiftc -O -o "$OUT/harness" -module-name AIHarness -parse-as-library \
  "$ROOT/app/AI/AIProvider.swift" "$ROOT/app/AI/AIClient.swift" "$ROOT/app/AI/AIChat.swift" \
  "$ROOT/app/AI/AnthropicClient.swift" "$ROOT/app/AI/OpenAICompatibleClient.swift" \
  "$ROOT/app/AI/AICredentialStore.swift" "$ROOT/app/AI/AIProviderStore.swift" \
  "$ROOT/app/AI/AIService.swift" "$ROOT/tests/ai/harness.swift"

python3 -I "$ROOT/tests/ai/mock_server.py" "$OUT/requests.jsonl" > "$OUT/server.out" &
SERVER=$!
trap 'kill $SERVER 2>/dev/null || true' EXIT
for _ in $(seq 1 50); do [[ -s "$OUT/server.out" ]] && break; sleep 0.1; done
PORT="$(head -n1 "$OUT/server.out")"
[[ -n "$PORT" ]] || { echo "mock server did not start" >&2; exit 1; }

LIVE=0
if curl -s -m 2 http://localhost:11434/v1/models >/dev/null 2>&1; then LIVE=1; fi
"$OUT/harness" "$PORT" "$OUT/requests.jsonl" "$LIVE"
