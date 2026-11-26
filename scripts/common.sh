#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Shared settings and helpers for the build and release scripts. Source it.

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="HideMyEmail OneClick"
APP="$PROJECT_ROOT/build/$APP_NAME.app"
ZIP_BASENAME="HideMyEmail-OneClick"
REPO_URL="https://github.com/lgibelli/hidemyemail-oneclick"
SPARKLE_ACCOUNT="hidemyemail-oneclick"   # generate_keys --account: this app's own key
SPARKLE_BIN="$PROJECT_ROOT/.build/artifacts/sparkle/Sparkle/bin"

# Account-specific values (signing identity, notary key) live in a local,
# gitignored release.env. See release.env.example.
[ -f "$PROJECT_ROOT/release.env" ] && source "$PROJECT_ROOT/release.env"

say() { printf "\n\033[1;34m==>\033[0m %s\n" "$*"; }
die() { printf "\n\033[1;31mERROR:\033[0m %s\n" "$*" >&2; exit 1; }

plist_get() { /usr/libexec/PlistBuddy -c "Print :$1" "$PROJECT_ROOT/Resources/Info.plist"; }

# sign_sparkle_framework <framework> <identity> <timestamp-flag>
#
# Inside out: Sparkle's helper tool, updater app and XPC services first, then the
# framework that holds them, all with the hardened runtime (notarization needs it
# on nested code too) and with their shipped entitlements kept. Re-signing with
# our identity is required anyway: under library validation the app may only
# load a framework signed by its own team.
sign_sparkle_framework() {
  local fw="$1" identity="$2" ts="$3" item
  for item in "$fw/Versions/B/Autoupdate" \
              "$fw/Versions/B/Updater.app" \
              "$fw"/Versions/B/XPCServices/*.xpc; do
    [ -e "$item" ] || continue
    codesign --force --options runtime "$ts" --preserve-metadata=entitlements \
      --sign "$identity" "$item" >/dev/null
  done
  codesign --force --options runtime "$ts" --sign "$identity" "$fw" >/dev/null
}

have_api_key() {
  [ -n "${APPLE_API_KEY_PATH:-}" ] && [ -n "${APPLE_API_KEY_ID:-}" ] && [ -n "${APPLE_API_ISSUER:-}" ]
}

# set_notary_args: puts notarytool credentials in the NOTARY array, from an
# App Store Connect API key (CI) or a keychain profile made with
# `xcrun notarytool store-credentials` (local).
set_notary_args() {
  if have_api_key; then
    NOTARY=(--key "$APPLE_API_KEY_PATH" --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_API_ISSUER")
  elif [ -n "${NOTARY_PROFILE:-}" ]; then
    NOTARY=(--keychain-profile "$NOTARY_PROFILE")
  else
    die "No notarization credentials: set APPLE_API_KEY_PATH, APPLE_API_KEY_ID and
       APPLE_API_ISSUER, or NOTARY_PROFILE (see release.env.example)."
  fi
}
