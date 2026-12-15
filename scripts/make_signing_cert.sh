#!/usr/bin/env bash
# One-time setup: create a self-signed code-signing certificate, "newc Local Signing", in your
# login keychain. scripts/sign_app.sh then uses it for every build.
#
# Why: an ad-hoc signed app gets a new identity on every rebuild, so macOS asks again for
# Keychain access ("newc wants to access...") and for camera/microphone permission.
# A stable certificate keeps the identity the same across rebuilds.
#
# What it does NOT do: it does not make newc trusted on other Macs. Downloaded copies still get
# the "unidentified developer" warning; only an Apple Developer ID + notarization removes that.
#
# The private key is created in a temporary folder, imported into your login keychain, and the
# temporary files are deleted. Nothing is written inside the repository.
# Remove it later with: security delete-identity -c "newc Local Signing"
set -euo pipefail
NAME="newc Local Signing"
KEYCHAIN="${NEWC_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"   # override only for tests
OPENSSL=/usr/bin/openssl   # macOS LibreSSL: writes a .p12 that `security import` accepts

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
  echo "\"$NAME\" already exists in $(basename "$KEYCHAIN"). Nothing to do."
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
chmod 700 "$TMP"
PASS="$("$OPENSSL" rand -hex 16)"   # random, single use: only protects the temp .p12

cat >"$TMP/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
"$OPENSSL" pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
  -out "$TMP/cert.p12" -passout "pass:$PASS"
# -T: let codesign use the key without asking each time.
security import "$TMP/cert.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null
echo "Created \"$NAME\" in $(basename "$KEYCHAIN")."
echo "Next: scripts/build_app.sh (it signs with this certificate automatically)."
echo "The first signing may ask for your login keychain password; choose Always Allow."
