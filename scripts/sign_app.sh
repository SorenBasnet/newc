#!/usr/bin/env bash
# Sign newc.app as a whole, inside out (CEF libraries -> framework -> helpers -> app).
#
#   scripts/sign_app.sh [path/to/newc.app]
#
# Identity: $NEWC_SIGN_IDENTITY if set, else the "newc Local Signing" certificate if it is
# in the keychain (create it once with scripts/make_signing_cert.sh), else ad-hoc ("-").
# A stable certificate keeps macOS from treating every rebuild as a new app (Keychain
# "newc wants to access" prompts, camera/microphone permissions asked again).
# No hardened runtime and no notarization: that needs an Apple Developer ID.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="${1:-$ROOT/build/app/Release/newc.app}"
[[ -d "$APP" ]] || { echo "No app at $APP (run scripts/build_app.sh)" >&2; exit 1; }

LOCAL_CERT="newc Local Signing"
if [[ -n "${NEWC_SIGN_IDENTITY:-}" ]]; then
  ID="$NEWC_SIGN_IDENTITY"
# find-identity (not find-certificate): the private key must be there too. A self-signed
# certificate shows as CSSMERR_TP_NOT_TRUSTED here; codesign still signs with it, which is
# all a local build needs (no trust settings, no password prompt to change them).
elif [[ "$(security find-identity -p codesigning 2>/dev/null)" == *"\"$LOCAL_CERT\""* ]]; then
  ID="$LOCAL_CERT"
else
  ID="-"
fi

# Quiet on success (codesign always says "replacing existing signature"); loud on failure.
sign() {
  local out
  out="$(codesign --force --sign "$ID" --timestamp=none "$@" 2>&1)" || { echo "$out" >&2; return 1; }
}

FW="$APP/Contents/Frameworks/Chromium Embedded Framework.framework"
# Incremental builds copy the framework over itself, leaving broken nested links
# (Versions/A/A, Versions/A/Libraries/Libraries...). They break the seal; drop them.
find "$FW" -type l ! -exec test -e {} \; -print -delete | sed 's/^/removed broken link: /'
find "$FW" -type f -name '*.dylib' -print0 | while IFS= read -r -d '' lib; do sign "$lib"; done
sign "$FW"
for helper in "$APP/Contents/Frameworks/"*.app; do sign "$helper"; done
sign "$APP"
codesign --verify --deep --strict "$APP"
if [[ "$ID" == "-" ]]; then
  echo "Signed $(basename "$APP") ad-hoc (no local certificate; see scripts/make_signing_cert.sh)"
else
  echo "Signed $(basename "$APP") with \"$ID\""
fi
