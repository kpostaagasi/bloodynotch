#!/bin/sh
# Signs every part of BloodyNotch.app from the inside out.
# Usage: tools/sign.sh path/to/BloodyNotch.app IDENTITY [more flags for codesign]
set -eu
cd "$(dirname "$0")/.."
app="$1"
id="$2"
shift 2
fw="$app/Contents/Frameworks/Sparkle.framework"
if [ -d "$fw" ]; then
  codesign --force "$@" --sign "$id" "$fw/Versions/B/Autoupdate"
  codesign --force "$@" --sign "$id" "$fw/Versions/B/Updater.app"
  codesign --force "$@" --sign "$id" "$fw"
fi
codesign --force "$@" --sign "$id" "$app/Contents/Frameworks/now.dylib"
codesign --force "$@" --entitlements tools/BloodyNotch.entitlements --sign "$id" "$app"
codesign --verify --deep --strict "$app"
