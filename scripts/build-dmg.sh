#!/usr/bin/env bash
set -euo pipefail

# Build, sign, and package Kalmor into a drag-and-drop macOS DMG installer.
# Usage:
#   ./scripts/build-dmg.sh
# Optional notarization (requires Developer ID Application cert + notarytool keychain profile):
#   SIGN_IDENTITY="Developer ID Application: ..." NOTARY_PROFILE="AC_PASSWORD" ./scripts/build-dmg.sh

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="$ROOT_DIR/build/DerivedData"
STAGING="$ROOT_DIR/build/dmg-staging"
OUT_DMG="$ROOT_DIR/build/Kalmor.dmg"

SIGN_IDENTITY="${SIGN_IDENTITY:-Apple Development}"
TEAM_ID="${TEAM_ID:-DJWUWU48HK}"

echo "==> Building Release binary (signed with: $SIGN_IDENTITY)..."
xcodebuild \
  -project "$ROOT_DIR/SpaceGuard.xcodeproj" \
  -scheme SpaceGuard \
  -configuration Release \
  -derivedDataPath "$DERIVED" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="$SIGN_IDENTITY" \
  DEVELOPMENT_TEAM="$TEAM_ID" \
  build | tail -n 5

APP_SRC="$DERIVED/Build/Products/Release/SpaceGuard.app"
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
  "$OUT_DMG"

rm -rf "$STAGING"

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  echo "==> Submitting to Apple Notary Service (profile: $NOTARY_PROFILE)..."
  xcrun notarytool submit "$OUT_DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$OUT_DMG"
  echo "==> Notarized and stapled!"
fi

ls -lh "$OUT_DMG"
echo "==> Done: $OUT_DMG"
