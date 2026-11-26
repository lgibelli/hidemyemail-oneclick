#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Sets the GitHub Actions secrets and variables that
# .github/workflows/release-signed.yml uses. It handles your signing
# credentials, so run it yourself:  scripts/set-ci-secrets.sh
#
# Reads paths and ids from release.env (see release.env.example).
# Needs: gh (logged in), openssl, and `swift package resolve` done once
# (for Sparkle's generate_keys).
set -euo pipefail
source "$(dirname "$0")/common.sh"
cd "$PROJECT_ROOT"
REPO="${REPO:-lgibelli/hidemyemail-oneclick}"

for var in MACOS_SIGNING_IDENTITY TEAM_ID MACOS_CERT_CER MACOS_CERT_KEY \
           APPLE_API_KEY_PATH APPLE_API_KEY_ID APPLE_API_ISSUER; do
  [ -n "${!var:-}" ] || die "$var is not set in release.env"
done
[ -x "$SPARKLE_BIN/generate_keys" ] || swift package resolve

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# Leaf-only .p12 with legacy algorithms, which `security import` on the runner
# reads reliably. A fresh random password each time.
openssl x509 -inform DER -in "$MACOS_CERT_CER" -out "$tmp/cert.pem" 2>/dev/null \
  || cp "$MACOS_CERT_CER" "$tmp/cert.pem"
PW="$(openssl rand -hex 24)"
openssl pkcs12 -export -inkey "$MACOS_CERT_KEY" -in "$tmp/cert.pem" -out "$tmp/cert.p12" \
  -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -passout "pass:$PW"

base64 < "$tmp/cert.p12" | tr -d '\n' | gh secret set MACOS_CERT_P12_BASE64 -R "$REPO"
printf '%s' "$PW" | gh secret set MACOS_CERT_PASSWORD -R "$REPO"
base64 < "$APPLE_API_KEY_PATH" | tr -d '\n' | gh secret set APPLE_API_KEY_B64 -R "$REPO"
printf '%s' "$APPLE_API_KEY_ID" | gh secret set APPLE_API_KEY_ID -R "$REPO"
printf '%s' "$APPLE_API_ISSUER" | gh secret set APPLE_API_ISSUER -R "$REPO"

# This app's own Sparkle key (macOS may ask to let generate_keys read it).
"$SPARKLE_BIN/generate_keys" --account "$SPARKLE_ACCOUNT" -x "$tmp/sparkle-key" >/dev/null
gh secret set SPARKLE_ED_PRIVATE_KEY -R "$REPO" < "$tmp/sparkle-key"

gh variable set MACOS_SIGNING_IDENTITY -R "$REPO" --body "$MACOS_SIGNING_IDENTITY"
gh variable set APPLE_TEAM_ID -R "$REPO" --body "$TEAM_ID"
echo "done: secrets and variables set on $REPO"
