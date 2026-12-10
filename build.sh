#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
APP=build/ClaudeSearch.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/"
cp icon/ClaudeSearch.icns icon/MenuBar.svg "$APP/Contents/Resources/"
swiftc -swift-version 5 -O -target arm64-apple-macosx15.0 Sources/*.swift -lsqlite3 -o "$APP/Contents/MacOS/ClaudeSearch"
codesign --force -s - "$APP"
echo "built $APP"
