#!/bin/bash
# One-time setup: creates a free, self-signed code-signing certificate named
# "Sail Local Signing" and adds it to your login keychain.
#
# Why: macOS remembers keychain "Always Allow" answers per signing identity. Without a fixed
# identity every rebuild of Sail looks like a new app, so the keychain prompts never stop.
# scripts/bundle.sh uses this certificate automatically once it exists.
#
#   scripts/make-signing-cert.sh                  add to your login keychain
#   KEYCHAIN=/path/x.keychain-db scripts/make-signing-cert.sh   (testing: use another keychain)
set -euo pipefail

NAME="Sail Local Signing"
KEYCHAIN="${KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
OPENSSL="$(command -v openssl)"

if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "\"$NAME\""; then
    echo "'$NAME' already exists in $KEYCHAIN. Nothing to do."
    exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
PASS="sail-$(uuidgen)"   # only protects the temporary file below, which is deleted afterwards

# Certificate valid for 10 years, usable only for code signing.
"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -subj "/CN=$NAME" \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
    -addext "basicConstraints=critical,CA:false" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" 2>/dev/null

# macOS's importer only reads the older .p12 encryption formats, hence the explicit algorithms.
"$OPENSSL" pkcs12 -export -name "$NAME" \
    -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -out "$WORK/sail.p12" -passout "pass:$PASS" \
    -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1

# -T lets codesign use the key without asking each time.
security import "$WORK/sail.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null

if security find-identity -p codesigning "$KEYCHAIN" | grep -q "\"$NAME\""; then
    echo "Created '$NAME' in $KEYCHAIN."
    echo "Next: run scripts/bundle.sh, open Sail, and answer the next keychain prompt with Always Allow."
else
    echo "Import finished but the certificate wasn't found as a signing identity." >&2
    exit 1
fi
