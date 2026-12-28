#!/bin/sh
# Builds BloodyNotch, signs it and installs it into ~/Applications.
# A stable signature keeps the macOS permissions across rebuilds; without a certificate it is ad hoc.
set -eu
cd "$(dirname "$0")/.."
app="$HOME/Applications/BloodyNotch.app"
./tools/bundle.sh build/BloodyNotch.app "$@"
id=$(security find-identity -v -p codesigning | awk '/Apple Development|Developer ID/ { print $2; exit }')
codesign --force --sign "${id:--}" build/BloodyNotch.app/Contents/Frameworks/now.dylib
codesign --force --sign "${id:--}" build/BloodyNotch.app
# macOS refuses to open an app whose old copy is still on its way out.
if pkill -x bloodynotch 2>/dev/null; then while pgrep -x bloodynotch >/dev/null; do sleep 0.1; done; sleep 0.3; fi
mkdir -p "$HOME/Applications"
rm -rf "$app"
mv build/BloodyNotch.app "$app"
echo "installed: $app"
