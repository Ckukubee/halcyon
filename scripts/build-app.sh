#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

UNIVERSAL="${UNIVERSAL:-1}"
APP_VERSION="${APP_VERSION:-1.0.0}"
APP_BUILD="${APP_BUILD:-1}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
BUNDLE_ID="${BUNDLE_ID:-io.github.Ckukubee.halcyon}"

# If using CommandLineTools without full Xcode, MacOSX27.2.sdk lacks SwiftUIMacros;
# automatically fall back to MacOSX26.5.sdk when available.
if [[ -z "${SDKROOT:-}" ]] && [[ "$(xcode-select -p 2>/dev/null)" == "/Library/Developer/CommandLineTools" ]]; then
  if [[ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]] && [[ ! -f "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]]; then
    export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
  fi
fi

if [[ "$UNIVERSAL" == "1" ]]; then
  echo "==> Building Halcyon ${APP_VERSION} (release universal: arm64 + x86_64)..."
  swift build --disable-sandbox -c release --arch arm64 --arch x86_64 --product S3ClientApp
  BIN_PATH="$(swift build --disable-sandbox -c release --arch arm64 --arch x86_64 --show-bin-path)/S3ClientApp"
else
  echo "==> Building Halcyon ${APP_VERSION} (release host arch)..."
  swift build --disable-sandbox -c release --product S3ClientApp
  BIN_PATH="$(swift build --disable-sandbox -c release --show-bin-path)/S3ClientApp"
fi

if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH"
  exit 1
fi

APP_DIR="$ROOT_DIR/dist/Halcyon.app"
STAGE_DIR="$ROOT_DIR/dist/.Halcyon.app.staging"
CONTENTS_DIR="$STAGE_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

cleanup_staging() {
  rm -rf "$STAGE_DIR"
}
trap cleanup_staging EXIT

rm -rf "$STAGE_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/Halcyon"
chmod +x "$MACOS_DIR/Halcyon"

# Generate native macOS .icns icon into staging bundle before atomic swap
swift "$ROOT_DIR/scripts/generate-icon.swift" "$RESOURCES_DIR/AppIcon.icns"
if [[ ! -s "$RESOURCES_DIR/AppIcon.icns" ]]; then
  echo "Error: AppIcon.icns was not generated"
  exit 1
fi
echo "==> Generated AppIcon.icns"

cat > "$CONTENTS_DIR/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleExecutable</key>
  <string>Halcyon</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon.icns</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Halcyon</string>
  <key>CFBundleDisplayName</key>
  <string>Halcyon</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${APP_VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${APP_BUILD}</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsArbitraryLoads</key>
    <true/>
  </dict>
</dict>
</plist>
PLIST

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo "==> Signing Halcyon.app (ad-hoc)..."
  codesign --force --deep --sign - "$STAGE_DIR"
else
  echo "==> Signing Halcyon.app with identity: $SIGN_IDENTITY..."
  codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$STAGE_DIR"
fi

rm -rf "$APP_DIR" "$ROOT_DIR/dist/S3Client.app"
mv "$STAGE_DIR" "$APP_DIR"
touch "$APP_DIR" "$APP_DIR/Contents/Info.plist" "$APP_DIR/Contents/Resources/AppIcon.icns"

LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$LSREG" ]]; then
  "$LSREG" -f "$APP_DIR" >/dev/null 2>&1 || true
fi

echo "==> Binary architectures:"
lipo -info "$APP_DIR/Contents/MacOS/Halcyon"
echo "==> Done! App bundle created at: $APP_DIR"
