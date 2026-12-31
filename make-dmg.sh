#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
VERSION="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$ROOT/Resources/Info.plist")"
DMG="$ROOT/build/Cupkeeper-$VERSION.dmg"
STAGING="$(/usr/bin/mktemp -d)"
trap '/bin/rm -rf "$STAGING"' EXIT

"$ROOT/build-app.sh"
/bin/chmod 755 "$STAGING"
/usr/bin/ditto "$ROOT/build/Cupkeeper.app" "$STAGING/Cupkeeper.app"
/usr/bin/codesign --verify --deep --strict "$STAGING/Cupkeeper.app"
/bin/ln -s /Applications "$STAGING/Applications"
/usr/bin/hdiutil create -quiet -ov -volname Cupkeeper -srcfolder "$STAGING" -format UDZO "$DMG"
/usr/bin/hdiutil verify -quiet "$DMG"
cd "$ROOT/build"
/usr/bin/shasum -a 256 "$(basename "$DMG")" | /usr/bin/tee "$DMG.sha256"
