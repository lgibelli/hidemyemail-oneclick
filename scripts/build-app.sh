#!/usr/bin/env bash
# Builds "build/HideMyEmail OneClick.app".
#
#   scripts/build-app.sh                 # this Mac's architecture, ad-hoc signed
#   UNIVERSAL=1 scripts/build-app.sh     # arm64 + x86_64
#   SIGN_IDENTITY="Apple Development: …" scripts/build-app.sh
#
# Sign with a real identity if you can: the Keychain trusts the app by its
# signature, and an ad-hoc signature changes on every build, so macOS asks
# again for access to the saved session after each rebuild.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/HideMyEmail OneClick.app"
IDENTITY="${SIGN_IDENTITY:--}"

if [[ "${UNIVERSAL:-0}" == "1" ]]; then
  ARCH_FLAGS=(--arch arm64 --arch x86_64)
else
  ARCH_FLAGS=()
fi

swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN_DIR="$(swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/HideMyEmailOneClick" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/Info.plist"

codesign --force --options runtime --timestamp=none \
  --entitlements Resources/HideMyEmailOneClick.entitlements \
  --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"

echo "Built $APP (signed: $([[ "$IDENTITY" == "-" ]] && echo ad-hoc || echo "$IDENTITY"))"
