#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/build/Cupkeeper.app"
MODULE_CACHE="$ROOT/build/module-cache"

cd "$ROOT"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Library/LaunchServices" "$APP/Contents/Library/LaunchDaemons" "$MODULE_CACHE"
/usr/bin/swiftc -target arm64-apple-macosx13.0 -parse-as-library -O -module-cache-path "$MODULE_CACHE" -o "$ROOT/build/Cupkeeper.arm64" "$ROOT/Sources/Cupkeeper/main.swift"
/usr/bin/swiftc -target x86_64-apple-macosx13.0 -parse-as-library -O -module-cache-path "$MODULE_CACHE" -o "$ROOT/build/Cupkeeper.x86_64" "$ROOT/Sources/Cupkeeper/main.swift"
/usr/bin/lipo -create "$ROOT/build/Cupkeeper.arm64" "$ROOT/build/Cupkeeper.x86_64" -output "$APP/Contents/MacOS/Cupkeeper"
/usr/bin/clang -arch arm64 -arch x86_64 -O2 -Wall -Wextra "$ROOT/Sources/Helper/CupkeeperHelper.c" -o "$APP/Contents/Library/LaunchServices/CupkeeperHelper"
/usr/bin/swiftc -module-cache-path "$MODULE_CACHE" -o "$ROOT/build/make-cupkeeper-icon" "$ROOT/Scripts/make-icon.swift"
"$ROOT/build/make-cupkeeper-icon" "$ROOT/Resources/Cupkeeper.png" "$APP/Contents/Resources/Cupkeeper.icns"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/app.cupkeeper.helper.plist" "$APP/Contents/Library/LaunchDaemons/app.cupkeeper.helper.plist"
echo "Built $APP"
