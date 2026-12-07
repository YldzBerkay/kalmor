#!/usr/bin/env bash
set -euo pipefail

# Build, sign, and package Kalmor into a drag-and-drop macOS DMG installer.
#
# Local build (development signature, Gatekeeper will warn on other Macs):
#   ./scripts/build-dmg.sh
#
# Release build (Developer ID + hardened runtime + notarization + stapling):
#   SIGN_IDENTITY="Developer ID Application: Berkay Arda Yildiz (DJWUWU48HK)" \
#   NOTARY_PROFILE="kalmor-notary" ./scripts/build-dmg.sh
#
# NOTARY_PROFILE is a notarytool keychain profile, created once with:
#   xcrun notarytool store-credentials kalmor-notary --apple-id <apple-id> --team-id DJWUWU48HK

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
DERIVED="$BUILD_DIR/DerivedData"
STAGING="$BUILD_DIR/dmg-staging"
OUT_DMG="$BUILD_DIR/Kalmor.dmg"
BUILD_LOG="$BUILD_DIR/xcodebuild.log"

SIGN_IDENTITY="${SIGN_IDENTITY:-Apple Development}"
TEAM_ID="${TEAM_ID:-DJWUWU48HK}"

IS_DEVELOPER_ID=false
[[ "$SIGN_IDENTITY" == "Developer ID Application"* ]] && IS_DEVELOPER_ID=true

if [[ -n "${NOTARY_PROFILE:-}" && "$IS_DEVELOPER_ID" != true ]]; then
  echo "error: notarization needs a 'Developer ID Application' SIGN_IDENTITY (got: $SIGN_IDENTITY)" >&2
  exit 1
fi

mkdir -p "$BUILD_DIR"

# Developer ID builds need a secure timestamp for notarization.
EXTRA_SIGN_FLAGS=()
# Xcode injects the debug-only get-task-allow entitlement unless told not to; notarization rejects it.
$IS_DEVELOPER_ID && EXTRA_SIGN_FLAGS+=("OTHER_CODE_SIGN_FLAGS=--timestamp" "CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO")

echo "==> Building Release binary (signed with: $SIGN_IDENTITY)..."
if ! xcodebuild \
  -project "$ROOT_DIR/Kalmor.xcodeproj" \
  -scheme Kalmor \
  -configuration Release \
  -derivedDataPath "$DERIVED" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="$SIGN_IDENTITY" \
  DEVELOPMENT_TEAM="$TEAM_ID" \
  ENABLE_HARDENED_RUNTIME=YES \
  ${EXTRA_SIGN_FLAGS[@]+"${EXTRA_SIGN_FLAGS[@]}"} \
  clean build >"$BUILD_LOG" 2>&1; then
  grep -E "error:|BUILD FAILED" "$BUILD_LOG" | tail -n 20 >&2 || tail -n 30 "$BUILD_LOG" >&2
  echo "error: xcodebuild failed, full log: $BUILD_LOG" >&2
  exit 1
fi

APP_SRC="$DERIVED/Build/Products/Release/Kalmor.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP_SRC/Contents/Info.plist")"
echo "==> Built Kalmor $VERSION"

echo "==> Verifying app signature..."
codesign --verify --strict --deep --verbose=1 "$APP_SRC"
if $IS_DEVELOPER_ID; then
  # Capture first: `codesign | grep -q` trips pipefail when grep exits early (SIGPIPE).
  SIG_INFO="$(codesign -dv "$APP_SRC" 2>&1)"
  [[ "$SIG_INFO" == *"(runtime)"* ]] || { echo "error: hardened runtime missing" >&2; exit 1; }
  [[ "$SIG_INFO" == *$'\nTimestamp='* ]] || { echo "error: secure timestamp missing" >&2; exit 1; }
  ENTITLEMENTS="$(codesign -d --entitlements - --xml "$APP_SRC" 2>/dev/null || true)"
  [[ "$ENTITLEMENTS" != *"get-task-allow"* ]] || { echo "error: get-task-allow entitlement present (notarization would reject it)" >&2; exit 1; }
fi

rm -rf "$STAGING" "$OUT_DMG"
mkdir -p "$STAGING"

echo "==> Staging Kalmor.app + /Applications symlink..."
ditto "$APP_SRC" "$STAGING/Kalmor.app"
ln -s /Applications "$STAGING/Applications"

echo "==> Creating compressed DMG at $OUT_DMG..."
hdiutil create \
  -volname "Kalmor" \
  -srcfolder "$STAGING" \
  -ov \
  -format UDZO \
  "$OUT_DMG" >/dev/null

rm -rf "$STAGING"

if $IS_DEVELOPER_ID; then
  echo "==> Signing DMG..."
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$OUT_DMG"
fi

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  echo "==> Submitting to Apple Notary Service (profile: $NOTARY_PROFILE), this can take a few minutes..."
  RESULT_JSON="$(xcrun notarytool submit "$OUT_DMG" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)"
  STATUS="$(printf '%s' "$RESULT_JSON" | plutil -extract status raw -o - -)"
  SUBMISSION_ID="$(printf '%s' "$RESULT_JSON" | plutil -extract id raw -o - -)"
  if [[ "$STATUS" != "Accepted" ]]; then
    echo "error: notarization $STATUS (submission $SUBMISSION_ID). Apple's log:" >&2
    xcrun notarytool log "$SUBMISSION_ID" --keychain-profile "$NOTARY_PROFILE" >&2 || true
    exit 1
  fi
  echo "==> Notarization accepted ($SUBMISSION_ID), stapling..."
  xcrun stapler staple "$OUT_DMG"
  xcrun stapler validate "$OUT_DMG"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$OUT_DMG"
  echo "==> Notarized and stapled!"
fi

ls -lh "$OUT_DMG"
echo "==> Done: $OUT_DMG (Kalmor $VERSION)"
