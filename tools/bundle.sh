#!/bin/sh
# Builds BloodyNotch and puts the app together, unsigned.
# Usage: tools/bundle.sh path/to/BloodyNotch.app [flags for blood build]
set -eu
cd "$(dirname "$0")/.."
PATH="$HOME/.blood/bin:$PATH"
app="$1"
shift
# blood refuses a package with symbolic links in it, and a published app contains some.
rm -rf build/BloodyNotch.app
mkdir -p build
blood build bloodynotch.main -o build/bloodynotch "$@"
# Loaded into /usr/bin/perl, which runs as arm64e; see native/now/now.m.
clang -dynamiclib -arch arm64 -arch arm64e -mmacosx-version-min=15.0 -fobjc-arc -O2 -Wall -Wextra \
  -framework Foundation -install_name @rpath/now.dylib -o build/now.dylib native/now/now.m
rm -rf "$app/Contents"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp tools/Info.plist "$app/Contents/Info.plist"
cp tools/AppIcon.icns assets/Anton-Regular.ttf assets/Anton-OFL.txt native/now/now.pl "$app/Contents/Resources/"
cp build/now.dylib "$app/Contents/Frameworks/now.dylib"
cp build/bloodynotch "$app/Contents/MacOS/bloodynotch"
