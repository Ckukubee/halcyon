#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

SKIP_BUILD=0
for arg in "$@"; do
  case "$arg" in
    --skip-build)
      SKIP_BUILD=1
      ;;
    *)
      echo "Unknown option: $arg" >&2
      echo "Usage: ./scripts/build-dmg.sh [--skip-build]" >&2
      exit 1
      ;;
  esac
done

APP_DIR="$ROOT_DIR/dist/Halcyon.app"

if [[ "$SKIP_BUILD" != "1" ]] || [[ ! -d "$APP_DIR" ]]; then
  "$ROOT_DIR/scripts/build-app.sh"
fi

PLIST_PATH="$APP_DIR/Contents/Info.plist"
if [[ -z "${APP_VERSION:-}" ]]; then
  if [[ -f "$PLIST_PATH" ]] && [[ -x "/usr/libexec/PlistBuddy" ]]; then
    APP_VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST_PATH" 2>/dev/null || echo "1.0.1")"
  else
    APP_VERSION="1.0.1"
  fi
fi

ARCHS_STR="$(lipo -archs "$APP_DIR/Contents/MacOS/Halcyon" 2>/dev/null || uname -m)"
if [[ "$ARCHS_STR" == *"arm64"* ]] && [[ "$ARCHS_STR" == *"x86_64"* ]]; then
  ARCH_TAG="universal"
else
  ARCH_TAG="$(uname -m)"
fi

DMG_NAME="Halcyon-${APP_VERSION}-${ARCH_TAG}.dmg"
DMG_PATH="$ROOT_DIR/dist/$DMG_NAME"
SHA_PATH="${DMG_PATH}.sha256"
DMG_STAGE="$ROOT_DIR/dist/.dmg-staging"

cleanup_dmg_staging() {
  rm -rf "$DMG_STAGE"
}
trap cleanup_dmg_staging EXIT

rm -rf "$DMG_STAGE" "$DMG_PATH" "$SHA_PATH"
mkdir -p "$DMG_STAGE"

cp -R "$APP_DIR" "$DMG_STAGE/Halcyon.app"
ln -s /Applications "$DMG_STAGE/Applications"

ICON_SRC="$APP_DIR/Contents/Resources/AppIcon.icns"
if [[ -f "$ICON_SRC" ]]; then
  cp "$ICON_SRC" "$DMG_STAGE/.VolumeIcon.icns"
fi

echo "==> Creating DMG installer: $DMG_NAME..."
hdiutil create \
  -volname "Halcyon" \
  -srcfolder "$DMG_STAGE" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$DMG_PATH"

SIGN_IDENTITY="${SIGN_IDENTITY:--}"
if [[ "$SIGN_IDENTITY" != "-" ]]; then
  echo "==> Signing DMG with identity: $SIGN_IDENTITY..."
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"

  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    echo "==> Submitting DMG for Apple Notarization..."
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG_PATH"
  fi
fi

(
  cd "$ROOT_DIR/dist"
  shasum -a 256 "$DMG_NAME" > "${DMG_NAME}.sha256"
)

echo "==> DMG ready: $DMG_PATH"
ls -lh "$DMG_PATH" "$SHA_PATH"
cat "$SHA_PATH"
