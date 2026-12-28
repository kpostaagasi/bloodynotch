#!/bin/sh
# Builds BloodyNotch in release mode, signs it with your Developer ID Application identity
# (hardened runtime, secure timestamp) and writes build/BloodyNotch.zip, ready for notarization.
set -eu
cd "$(dirname "$0")/.."
# Put together outside the package, because blood refuses one with the symbolic links of a framework in it.
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
app="$work/BloodyNotch.app"
id=$(security find-identity -v -p codesigning | awk '/Developer ID Application/ { print $2; exit }')
[ -n "$id" ] || { echo "no Developer ID Application identity in the keychain" >&2; exit 1; }
./tools/bundle.sh "$app" --release
./tools/sparkle.sh "$app"
./tools/sign.sh "$app" "$id" --options runtime --timestamp
rm -f build/BloodyNotch.zip
ditto -c -k --keepParent "$app" build/BloodyNotch.zip
echo "build/BloodyNotch.zip"
