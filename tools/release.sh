#!/bin/sh
# Builds BloodyNotch in release mode, signs it with your Developer ID Application identity
# (hardened runtime, secure timestamp) and writes build/BloodyNotch.zip, ready for notarization.
set -eu
cd "$(dirname "$0")/.."
PATH="$HOME/.blood/bin:$PATH"
app="build/BloodyNotch.app"
id=$(security find-identity -v -p codesigning | awk '/Developer ID Application/ { print $2; exit }')
[ -n "$id" ] || { echo "no Developer ID Application identity in the keychain" >&2; exit 1; }
mkdir -p build
blood build bloodynotch.main --release -o build/bloodynotch
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp tools/Info.plist "$app/Contents/Info.plist"
cp tools/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp build/bloodynotch "$app/Contents/MacOS/bloodynotch"
codesign --force --options runtime --timestamp --sign "$id" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
ditto -c -k --keepParent "$app" build/BloodyNotch.zip
echo "build/BloodyNotch.zip"
