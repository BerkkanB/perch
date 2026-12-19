#!/usr/bin/env bash
# Packs build/Perch.app into build/Perch-<version>.dmg, with a link to /Applications to drag it onto.
#   ./scripts/make-dmg.sh 1.2.0
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-$(tr -d '[:space:]' < VERSION)}"
APP="build/Perch.app"
DMG="build/Perch-$VERSION.dmg"
[[ -d "$APP" ]] || { echo "No $APP: run ./scripts/build-app.sh first" >&2; exit 1; }

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG"
hdiutil create -volname "Perch $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
echo "✓ Wrote $DMG"
