#!/bin/sh
# Builds BloodyNotch in release mode, signs it with your Developer ID Application identity
# (hardened runtime, secure timestamp) and writes build/BloodyNotch.zip, ready for notarization.
set -eu
cd "$(dirname "$0")/.."
app="build/BloodyNotch.app"
id=$(security find-identity -v -p codesigning | awk '/Developer ID Application/ { print $2; exit }')
[ -n "$id" ] || { echo "no Developer ID Application identity in the keychain" >&2; exit 1; }
./tools/bundle.sh "$app" --release
codesign --force --options runtime --timestamp --sign "$id" "$app/Contents/Frameworks/now.dylib"
codesign --force --options runtime --timestamp --entitlements tools/BloodyNotch.entitlements --sign "$id" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
ditto -c -k --keepParent "$app" build/BloodyNotch.zip
echo "build/BloodyNotch.zip"
