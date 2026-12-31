#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/build/Cupkeeper.app"
MODULE_CACHE="$ROOT/build/module-cache"
HELPER="$APP/Contents/Library/LaunchServices/CupkeeperHelper"
DAEMON_PLIST="$APP/Contents/Library/LaunchDaemons/app.cupkeeper.helper.plist"
CHECKSUMS="$ROOT/build/helper-checksums"

cd "$ROOT"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Library/LaunchServices" "$APP/Contents/Library/LaunchDaemons" "$MODULE_CACHE"
/usr/bin/clang -arch arm64 -arch x86_64 -O2 -Wall -Wextra "$ROOT/Sources/Helper/CupkeeperHelper.c" -o "$HELPER"
cp "$ROOT/Resources/app.cupkeeper.helper.plist" "$DAEMON_PLIST"
/usr/bin/shasum -a 256 "$HELPER" "$DAEMON_PLIST" | /usr/bin/cut -c 1-64 > "$CHECKSUMS"
for ARCH in arm64 x86_64; do
    /usr/bin/swiftc -target "$ARCH-apple-macosx13.0" -parse-as-library -O -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __helper_sums -Xlinker "$CHECKSUMS" -module-cache-path "$MODULE_CACHE" -o "$ROOT/build/Cupkeeper.$ARCH" "$ROOT/Sources/Cupkeeper/main.swift"
done
/usr/bin/lipo -create "$ROOT/build/Cupkeeper.arm64" "$ROOT/build/Cupkeeper.x86_64" -output "$APP/Contents/MacOS/Cupkeeper"
/usr/bin/swiftc -module-cache-path "$MODULE_CACHE" -o "$ROOT/build/make-cupkeeper-icon" "$ROOT/Scripts/make-icon.swift"
"$ROOT/build/make-cupkeeper-icon" "$ROOT/Resources/Cupkeeper.png" "$APP/Contents/Resources/Cupkeeper.icns"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
echo "Built $APP"
