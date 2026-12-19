#!/usr/bin/env bash
# Builds Perch.app into ./build.
#   CONFIG=debug ./scripts/build-app.sh      debug build
#   SIGN_IDENTITY="Developer ID Application: …" ./scripts/build-app.sh   sign with a real identity
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="Perch"
BUNDLE_ID="${BUNDLE_ID:-com.berkkanbutun.perch}"
CONFIG="${CONFIG:-release}"
# A real identity keeps the app's code identity the same from one build to the next, so macOS
# keeps permissions such as Accessibility; ad hoc ("-") ties them to this exact build. Put the
# identity's name or SHA-1 in .signing-identity (not committed) to use it for every build.
if [[ -z "${SIGN_IDENTITY:-}" && -f .signing-identity ]]; then
  SIGN_IDENTITY="$(tr -d '[:space:]' < .signing-identity)"
fi
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
VERSION="${VERSION:-$(tr -d '[:space:]' < VERSION)}"
BUILD_NUMBER="$(date +%Y%m%d%H%M)"

echo "› Compiling ($CONFIG)…"
swift build -c "$CONFIG" --product "$APP_NAME"
swift build -c "$CONFIG" --product perch-hook
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

if [[ ! -f Resources/AppIcon.icns ]]; then
  echo "› Generating app icon…"
  ./scripts/make-icon.sh
fi

APP="build/$APP_NAME.app"
echo "› Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
cp "$BIN_DIR/perch-hook" "$APP/Contents/Helpers/perch-hook"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
sed -e "s/__BUNDLE_ID__/$BUNDLE_ID/" \
    -e "s/__VERSION__/$VERSION/" \
    -e "s/__BUILD__/$BUILD_NUMBER/" \
    Resources/Info.plist > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "› Signing (${SIGN_IDENTITY:0:12})"
codesign --force --timestamp=none --sign "$SIGN_IDENTITY" "$APP/Contents/Helpers/perch-hook" >/dev/null
codesign --force --timestamp=none --sign "$SIGN_IDENTITY" "$APP" >/dev/null

echo "✓ Built $APP ($VERSION, build $BUILD_NUMBER)"
