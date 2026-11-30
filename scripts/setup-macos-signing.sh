#!/usr/bin/env bash
# Uploads the Developer ID Application certificate from this Mac's keychain to
# GitHub Actions secrets, so CI signs and notarizes the macOS desktop build.
#
# Prerequisites (run on a Mac):
#   1. A "Developer ID Application" certificate in your login keychain.
#      Easiest way (Account Holder only): Xcode > Settings > Accounts >
#      select the team > Manage Certificates > + > Developer ID Application.
#   2. GitHub CLI installed and logged in: `brew install gh && gh auth login`
#
# Usage: scripts/setup-macos-signing.sh [owner/repo]   (default: eddiechat/client)
set -euo pipefail

REPO="${1:-eddiechat/client}"

command -v gh >/dev/null || { echo "GitHub CLI not found: brew install gh && gh auth login"; exit 1; }

IDENTITY=$(security find-identity -v -p codesigning \
  | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)
if [ -z "$IDENTITY" ]; then
  echo "No 'Developer ID Application' certificate found in your keychain."
  echo "Create one in Xcode > Settings > Accounts > Manage Certificates > + (Account Holder only)."
  exit 1
fi
echo "Found signing identity: $IDENTITY"

WORKDIR=$(mktemp -d)
trap 'rm -rf "$WORKDIR"' EXIT
P12="$WORKDIR/developer-id.p12"
PASSWORD=$(openssl rand -base64 24)

# Export just this certificate and its private key. macOS asks for your login
# password to allow the export.
CERT_SHA=$(security find-certificate -c "$IDENTITY" -Z | awk '/SHA-1/{print $NF; exit}')
security find-certificate -c "$IDENTITY" -p > "$WORKDIR/cert.pem"
security export -k "$HOME/Library/Keychains/login.keychain-db" -t identities -f pkcs12 -P "$PASSWORD" -o "$WORKDIR/all.p12"

# The keychain export contains every identity; keep only the Developer ID one.
openssl pkcs12 -in "$WORKDIR/all.p12" -passin "pass:$PASSWORD" -nodes -legacy 2>/dev/null > "$WORKDIR/all.pem" \
  || openssl pkcs12 -in "$WORKDIR/all.p12" -passin "pass:$PASSWORD" -nodes > "$WORKDIR/all.pem"
KEY_FILE="$WORKDIR/key.pem"
CERT_MOD=$(openssl x509 -in "$WORKDIR/cert.pem" -noout -modulus)
awk -v dir="$WORKDIR" '/-----BEGIN PRIVATE KEY-----/{n++; f=dir"/k"n".pem"} f{print > f} /-----END PRIVATE KEY-----/{f=""}' "$WORKDIR/all.pem"
for k in "$WORKDIR"/k*.pem; do
  if [ "$(openssl rsa -in "$k" -noout -modulus 2>/dev/null)" = "$CERT_MOD" ]; then cp "$k" "$KEY_FILE"; break; fi
done
[ -s "$KEY_FILE" ] || { echo "Could not find the private key for $IDENTITY (cert $CERT_SHA)"; exit 1; }
openssl pkcs12 -export -legacy -in "$WORKDIR/cert.pem" -inkey "$KEY_FILE" -passout "pass:$PASSWORD" -out "$P12" 2>/dev/null \
  || openssl pkcs12 -export -in "$WORKDIR/cert.pem" -inkey "$KEY_FILE" -passout "pass:$PASSWORD" -out "$P12"

base64 < "$P12" | tr -d '\n' | gh secret set DEVELOPER_ID_CERTIFICATE --repo "$REPO"
printf '%s' "$PASSWORD" | gh secret set DEVELOPER_ID_CERTIFICATE_PASSWORD --repo "$REPO"
printf '%s' "$IDENTITY" | gh secret set DEVELOPER_ID_SIGNING_IDENTITY --repo "$REPO"

echo "Done. Secrets set on $REPO. The next macOS CI build will be signed and notarized."
