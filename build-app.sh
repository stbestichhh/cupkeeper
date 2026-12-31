#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/build/Cupkeeper.app"
MODULE_CACHE="$ROOT/build/module-cache"
HELPER="$APP/Contents/Library/LaunchServices/CupkeeperHelper"
DAEMON_PLIST="$APP/Contents/Library/LaunchDaemons/app.cupkeeper.helper.plist"
CHECKSUMS="$ROOT/build/helper-checksums"
ICONSET="$ROOT/build/Cupkeeper.iconset"

cd "$ROOT"
rm -rf "$APP" "$ICONSET"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Library/LaunchServices" "$APP/Contents/Library/LaunchDaemons" "$MODULE_CACHE" "$ICONSET"
/usr/bin/clang -arch arm64 -arch x86_64 -mmacosx-version-min=13.0 -O2 -Wall -Wextra "$ROOT/Sources/Helper/CupkeeperHelper.c" -o "$HELPER"
/usr/bin/codesign --force --sign - --identifier app.cupkeeper.helper "$HELPER"
cp "$ROOT/Resources/app.cupkeeper.helper.plist" "$DAEMON_PLIST"
/usr/bin/shasum -a 256 "$HELPER" "$DAEMON_PLIST" | /usr/bin/cut -c 1-64 > "$CHECKSUMS"
for ARCH in arm64 x86_64; do
    /usr/bin/swiftc -target "$ARCH-apple-macosx13.0" -parse-as-library -O -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __helper_sums -Xlinker "$CHECKSUMS" -module-cache-path "$MODULE_CACHE" -o "$ROOT/build/Cupkeeper.$ARCH" "$ROOT/Sources/Cupkeeper/main.swift"
done
/usr/bin/lipo -create "$ROOT/build/Cupkeeper.arm64" "$ROOT/build/Cupkeeper.x86_64" -output "$APP/Contents/MacOS/Cupkeeper"
for SIZE in 16 32 128 256 512; do
    /usr/bin/sips -z "$((SIZE * 2))" "$((SIZE * 2))" "$ROOT/Resources/Cupkeeper.png" --out "$ICONSET/icon_${SIZE}x${SIZE}@2x.png" >/dev/null
done
for SIZE in 128 256 512; do
    /usr/bin/sips -z "$SIZE" "$SIZE" "$ROOT/Resources/Cupkeeper.png" --out "$ICONSET/icon_${SIZE}x${SIZE}.png" >/dev/null
done
/usr/bin/iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Cupkeeper.icns"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$APP"
echo "Built $APP"
