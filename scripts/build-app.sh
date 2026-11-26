#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Builds and signs "build/HideMyEmail OneClick.app".
#
#   scripts/build-app.sh                       # this Mac's architecture, ad-hoc signed
#   UNIVERSAL=1 scripts/build-app.sh           # arm64 + x86_64
#   SIGN_IDENTITY="Apple Development: …" scripts/build-app.sh
#
# Sign with a real identity if you can: macOS (Keychain, notifications,
# automation permissions) knows the app by its signature, and an ad-hoc one
# changes with every build. Release builds are made by scripts/release.sh.
set -euo pipefail
source "$(dirname "$0")/common.sh"
cd "$PROJECT_ROOT"

IDENTITY="${SIGN_IDENTITY:--}"
ARCH_FLAGS=()
[[ "${UNIVERSAL:-0}" == "1" ]] && ARCH_FLAGS=(--arch arm64 --arch x86_64)

say "Compiling"
swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN_DIR="$(swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN_DIR/HideMyEmailOneClick" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# ditto, not cp -R: the framework's versioned symlinks must survive the copy.
ditto "$BIN_DIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"

ENTITLEMENTS="Resources/HideMyEmailOneClick.entitlements"
if [[ "$IDENTITY" == "-" ]]; then
  TIMESTAMP="--timestamp=none"
  # Library validation only lets the app load frameworks signed by its own team,
  # and an ad-hoc signature has no team, so ad-hoc builds turn it off.
  ADHOC_ENTITLEMENTS="$(mktemp -t hidemyemail-entitlements)"
  cp "$ENTITLEMENTS" "$ADHOC_ENTITLEMENTS"
  /usr/libexec/PlistBuddy -c "Add :com.apple.security.cs.disable-library-validation bool true" \
    "$ADHOC_ENTITLEMENTS"
  ENTITLEMENTS="$ADHOC_ENTITLEMENTS"
else
  TIMESTAMP="--timestamp"
fi

say "Signing as: $([[ "$IDENTITY" == "-" ]] && echo ad-hoc || echo "$IDENTITY")"
sign_sparkle_framework "$APP/Contents/Frameworks/Sparkle.framework" "$IDENTITY" "$TIMESTAMP"
codesign --force --options runtime "$TIMESTAMP" --entitlements "$ENTITLEMENTS" \
  --sign "$IDENTITY" "$APP"
[[ -n "${ADHOC_ENTITLEMENTS:-}" ]] && rm -f "$ADHOC_ENTITLEMENTS"

codesign --verify --deep --strict "$APP"
say "Built $APP ($(plist_get CFBundleShortVersionString))"
