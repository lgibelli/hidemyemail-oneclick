#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Builds a release: universal app, Developer ID signed, notarized and stapled,
# zipped, plus the signed Sparkle appcast. Output in dist/:
#
#   HideMyEmail-OneClick-<version>.zip   the release archive
#   appcast.xml                          the update feed for that archive
#
# Runs in CI (.github/workflows/release-signed.yml) or locally with release.env.
# Needs SIGN_IDENTITY (a "Developer ID Application" identity in the keychain),
# notary credentials (see common.sh), and the Sparkle private key: from the
# login keychain locally, or from $SPARKLE_PRIVATE_KEY_FILE in CI.
set -euo pipefail
source "$(dirname "$0")/common.sh"
cd "$PROJECT_ROOT"

# SIGN_IDENTITY in CI; MACOS_SIGNING_IDENTITY from release.env locally. Plain
# builds (scripts/build-app.sh) never pick up the release identity by themselves.
SIGN_IDENTITY="${SIGN_IDENTITY:-${MACOS_SIGNING_IDENTITY:-}}"
[[ "$SIGN_IDENTITY" == "Developer ID Application:"* ]] \
  || die "SIGN_IDENTITY must be a Developer ID Application identity (got '$SIGN_IDENTITY')."
set_notary_args

VERSION="$(plist_get CFBundleShortVersionString)"
BUILD="$(plist_get CFBundleVersion)"
IFS=. read -r MAJOR MINOR PATCH <<<"$VERSION"
EXPECTED=$((MAJOR * 10000 + MINOR * 100 + PATCH))
[[ "$BUILD" == "$EXPECTED" ]] \
  || die "CFBundleVersion is $BUILD but version $VERSION needs $EXPECTED (major*10000+minor*100+patch)."

DIST="$PROJECT_ROOT/dist"
ZIP="$DIST/$ZIP_BASENAME-$VERSION.zip"
rm -rf "$DIST"
mkdir -p "$DIST"

say "1/5  Build and sign $VERSION"
UNIVERSAL=1 SIGN_IDENTITY="$SIGN_IDENTITY" scripts/build-app.sh

FLAGS="$(codesign -d --verbose=2 "$APP" 2>&1 | grep -o 'flags=0x[0-9a-f]*([^)]*)' || true)"
[[ "$FLAGS" == *runtime* ]] || die "hardened runtime missing ($FLAGS); notarization would reject it."

say "2/5  Notarize (usually a few minutes)"
ditto -c -k --keepParent "$APP" "$ZIP"
RESULT="$(mktemp)"
xcrun notarytool submit "$ZIP" "${NOTARY[@]}" --wait --timeout 30m --output-format json > "$RESULT" || true
STATUS="$(plutil -extract status raw "$RESULT" 2>/dev/null || true)"
SUBMISSION="$(plutil -extract id raw "$RESULT" 2>/dev/null || true)"
rm -f "$RESULT"
if [[ "$STATUS" != "Accepted" ]]; then
  [[ -n "$SUBMISSION" ]] && xcrun notarytool log "$SUBMISSION" "${NOTARY[@]}" || true
  die "notarization status: ${STATUS:-unknown}"
fi

say "3/5  Staple and check with Gatekeeper"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
# Capture first: piping into `grep -q` under pipefail fails exactly when it matches.
ASSESSMENT="$(spctl --assess --type execute -vv "$APP" 2>&1 || true)"
echo "$ASSESSMENT"
[[ "$ASSESSMENT" == *"source=Notarized Developer ID"* ]] \
  || die "Gatekeeper does not accept the app as notarized."

say "4/5  Zip the stapled app"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

say "5/5  Sign the appcast"
STAGE="$(mktemp -d)"
cp "$ZIP" "$STAGE/"
# Release notes shown in the update alert: this version's section of docs/RELEASE-NOTES.md.
awk -v want="# $APP_NAME $VERSION" '
  $0 == want { inside = 1; next }
  inside && /^# / { exit }
  inside { print }
' docs/RELEASE-NOTES.md > "$STAGE/$ZIP_BASENAME-$VERSION.md"
[[ -s "$STAGE/$ZIP_BASENAME-$VERSION.md" ]] || rm -f "$STAGE/$ZIP_BASENAME-$VERSION.md"

KEY_ARGS=(--account "$SPARKLE_ACCOUNT")
[[ -n "${SPARKLE_PRIVATE_KEY_FILE:-}" ]] && KEY_ARGS=(--ed-key-file "$SPARKLE_PRIVATE_KEY_FILE")
"$SPARKLE_BIN/generate_appcast" "${KEY_ARGS[@]}" \
  --download-url-prefix "$REPO_URL/releases/download/v$VERSION/" \
  --link "$REPO_URL" \
  --embed-release-notes \
  --maximum-deltas 0 \
  -o "$DIST/appcast.xml" \
  "$STAGE"
rm -rf "$STAGE"
grep -q 'sparkle:edSignature=' "$DIST/appcast.xml" || die "appcast has no EdDSA signature."

printf "\n\033[1;32mDONE\033[0m  %s\n" "$VERSION"
ls -l "$DIST"
