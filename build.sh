#!/bin/bash
# Builds DuckFree.app and a DMG. Run on a Mac with Xcode Command Line Tools (xcode-select --install).
#   ./build.sh                 release build  -> DuckFree.dmg
#   ./build.sh --diagnostics   debug build with the Diagnostics menu -> DuckFree-Diagnostics.dmg
#
# Optional signing / notarization (needs a paid Apple Developer membership):
#   DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" ./build.sh
#   DEVELOPER_ID="..." NOTARY_PROFILE=<keychain profile from notarytool store-credentials> ./build.sh
set -euo pipefail
cd "$(dirname "$0")"

FLAGS=()
DMG="DuckFree.dmg"
if [[ "${1:-}" == "--diagnostics" ]]; then
  FLAGS=(-D DIAGNOSTICS)
  DMG="DuckFree-Diagnostics.dmg"
fi

SIGN_ID="${DEVELOPER_ID:--}"      # "-" means ad-hoc
NOTARY="${NOTARY_PROFILE:-}"

APP="build/DuckFree.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS"

swiftc -O ${FLAGS[@]+"${FLAGS[@]}"} -target "$(uname -m)-apple-macos14.2" main.swift -o "$APP/Contents/MacOS/DuckFree" \
  -framework Cocoa -framework CoreAudio -framework ServiceManagement
cp Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"

if [[ "$SIGN_ID" == "-" ]]; then
  # Ad-hoc signature: no Apple account needed, but macOS will show a "could not verify" warning.
  codesign --force --sign - "$APP"
else
  codesign --force --options runtime --timestamp --entitlements DuckFree.entitlements --sign "$SIGN_ID" "$APP"
  if [[ -n "$NOTARY" ]]; then
    ditto -c -k --keepParent "$APP" build/DuckFree.zip
    xcrun notarytool submit build/DuckFree.zip --keychain-profile "$NOTARY" --wait
    xcrun stapler staple "$APP"
  fi
fi

mkdir -p build/dmg
cp -R "$APP" build/dmg/
cp README.md LICENSE build/dmg/
ln -s /Applications build/dmg/Applications
hdiutil create -volname "DuckFree" -srcfolder build/dmg -ov -format UDZO "$DMG"

if [[ "$SIGN_ID" != "-" ]]; then
  codesign --force --timestamp --sign "$SIGN_ID" "$DMG"
  if [[ -n "$NOTARY" ]]; then
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY" --wait
    xcrun stapler staple "$DMG"
  fi
fi

echo "Done: $(pwd)/$DMG"
