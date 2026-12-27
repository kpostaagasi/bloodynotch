#!/bin/sh
# Builds BloodyNotch, signs it and installs it into ~/Applications.
# A stable signature keeps the macOS permissions across rebuilds; without a certificate it is ad hoc.
set -eu
cd "$(dirname "$0")/.."
PATH="$HOME/.blood/bin:$PATH"
app="$HOME/Applications/BloodyNotch.app"
mkdir -p build
blood build bloodynotch.main -o build/bloodynotch "$@"
pkill -x bloodynotch 2>/dev/null || true
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp tools/Info.plist "$app/Contents/Info.plist"
cp tools/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp build/bloodynotch "$app/Contents/MacOS/bloodynotch"
id=$(security find-identity -v -p codesigning | awk '/Apple Development|Developer ID/ { print $2; exit }')
codesign --force --sign "${id:--}" "$app"
echo "installed: $app"
