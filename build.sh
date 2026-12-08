#!/bin/bash
# Builds DuckFree.app and a DMG. Run on a Mac with Xcode Command Line Tools (xcode-select --install).
#   ./build.sh                 release build  -> DuckFree.dmg
#   ./build.sh --diagnostics   debug build with the Diagnostics menu -> DuckFree-Diagnostics.dmg
set -euo pipefail
cd "$(dirname "$0")"

FLAGS=()
DMG="DuckFree.dmg"
if [[ "${1:-}" == "--diagnostics" ]]; then
  FLAGS=(-D DIAGNOSTICS)
  DMG="DuckFree-Diagnostics.dmg"
fi

APP="build/DuckFree.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS"

swiftc -O ${FLAGS[@]+"${FLAGS[@]}"} -target "$(uname -m)-apple-macos14.2" main.swift -o "$APP/Contents/MacOS/DuckFree" \
  -framework Cocoa -framework CoreAudio -framework ServiceManagement
cp Info.plist "$APP/Contents/Info.plist"

# Ad-hoc signature (no Apple Developer account needed; first launch needs right-click > Open)
codesign --force --sign - "$APP"

mkdir -p build/dmg
cp -R "$APP" build/dmg/
cp README.md LICENSE build/dmg/
ln -s /Applications build/dmg/Applications
hdiutil create -volname "DuckFree" -srcfolder build/dmg -ov -format UDZO "$DMG"

echo "Done: $(pwd)/$DMG"
