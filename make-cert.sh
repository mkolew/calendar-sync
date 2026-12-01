#!/bin/bash
# Creates a self-signed code signing certificate in the login keychain, once per Mac.
# build.sh signs with it when it exists, so macOS keeps the app's permissions across rebuilds.
set -euo pipefail

NAME="Calendar Sync Local Signing"
if security find-identity -p codesigning | grep -q "$NAME"; then
  echo "\"$NAME\" already exists"
  exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
# The password only protects the file on its way into the keychain; the file is deleted right after.
PASSWORD="$(uuidgen)"
# /usr/bin/openssl: the keychain cannot read the files that a newer Homebrew OpenSSL writes.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=$NAME" \
  -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" \
  -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" \
  -out "$WORK/identity.p12" -passout "pass:$PASSWORD"
# -T lets codesign use the key; macOS still asks once, on the first build: choose "Always Allow".
security import "$WORK/identity.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$PASSWORD" -T /usr/bin/codesign
echo "created \"$NAME\""
