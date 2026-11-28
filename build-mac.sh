#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/build/Daymark.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -target arm64-apple-macos14.0 -parse-as-library \
  "$ROOT"/Sources/*.swift -lsqlite3 -o "$APP/Contents/MacOS/Daymark"

cp "$ROOT/macOS/Info.plist" "$APP/Contents/Info.plist"
cp -R "$ROOT/macOS/Resources/"* "$APP/Contents/Resources/"
chmod +x "$APP/Contents/MacOS/Daymark"
codesign --force --deep --sign - "$APP"

echo "Built $APP"
echo "Run with: open \"$APP\""
