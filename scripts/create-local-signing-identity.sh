#!/bin/bash
# Create a self-signed "macshot Local Signing" code-signing identity in your
# login keychain. Run it once per Mac, before scripts/build-local.sh.
#
# Why: macOS ties Screen Recording, Accessibility, Input Monitoring,
# microphone and camera permission to the app's code signature. An ad hoc
# signature changes with every build, so macOS forgets those permissions
# after each rebuild. A build signed with this certificate keeps them.
#
# What it changes: it adds a certificate and its private key to your login
# keychain and trusts the certificate for code signing only (macOS asks for
# your login password for that). The key never leaves this Mac.
#
# To remove it later, delete "macshot Local Signing" in Keychain Access
# (login keychain, My Certificates), or run:
#   security delete-identity -c "macshot Local Signing"
set -euo pipefail

NAME="macshot Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if grep -q "\"$NAME\"" <<<"$(security find-identity -p codesigning)"; then
  echo "\"$NAME\" already exists in your keychain."
  exit 0
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
PASSWORD=$(/usr/bin/openssl rand -hex 16)

cat > "$WORK/cert.conf" <<CONF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = $NAME
[ ext ]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
CONF

# /usr/bin/openssl is LibreSSL. Homebrew's OpenSSL 3 writes a PKCS#12 file
# that `security import` rejects unless it is given -legacy.
/usr/bin/openssl req -x509 -newkey rsa:3072 -nodes -days 3650 \
  -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -config "$WORK/cert.conf" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
  -out "$WORK/identity.p12" -passout "pass:$PASSWORD" -name "$NAME"

# -T lets codesign use the key without asking each time.
security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$PASSWORD" -T /usr/bin/codesign
echo "Trusting the certificate for code signing (macOS asks for your password)…"
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$WORK/cert.pem"

awk -v n="\"$NAME\"" 'index($0, n) { print; exit }' <<<"$(security find-identity -p codesigning)"
echo "Done. Build and install with: scripts/build-local.sh"
