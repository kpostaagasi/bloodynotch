#!/bin/sh
# Puts Sparkle and the address of the feed into an unsigned BloodyNotch.app, so that it can update itself.
# Usage: tools/sparkle.sh path/to/BloodyNotch.app
# Another feed and key, for trying it out: BLOODYNOTCH_FEED, BLOODYNOTCH_PUBLIC_KEY.
set -eu
app="$1"
version=2.11.1
sha=d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98
feed="${BLOODYNOTCH_FEED:-https://github.com/kpostaagasi/bloodynotch/releases/latest/download/appcast.xml}"
key="${BLOODYNOTCH_PUBLIC_KEY:-hyLxMqT4Qq3t98VwjefpmIudwGxnspN6LdQPAGojmlA=}"
# Unpacked outside the package, because blood refuses one with symbolic links in it.
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 -o "$work/Sparkle.tar.xz" "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz"
echo "$sha  $work/Sparkle.tar.xz" | shasum -a 256 -c - >/dev/null || { echo "Sparkle has the wrong checksum" >&2; exit 1; }
tar xJf "$work/Sparkle.tar.xz" -C "$work" ./Sparkle.framework ./LICENSE
fw="$app/Contents/Frameworks/Sparkle.framework"
rm -rf "$fw"
ditto "$work/Sparkle.framework" "$fw"
cp "$work/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
# The services are for apps in the sandbox, the headers for building, and the texts for windows never shown.
rm -rf "$fw/XPCServices" "$fw/Headers" "$fw/PrivateHeaders" "$fw/Modules"
rm -rf "$fw/Versions/B/XPCServices" "$fw/Versions/B/Headers" "$fw/Versions/B/PrivateHeaders" "$fw/Versions/B/Modules"
for f in "$fw/Versions/B/Sparkle" "$fw/Versions/B/Autoupdate" "$fw/Versions/B/Updater.app/Contents/MacOS/Updater"; do
  lipo "$f" -thin arm64 -output "$f.arm64"
  mv "$f.arm64" "$f"
done
put() { /usr/libexec/PlistBuddy -c "Add :$1 $2 $3" "$app/Contents/Info.plist"; }
put SUFeedURL string "$feed"
put SUPublicEDKey string "$key"
put SUEnableAutomaticChecks bool true
put SUScheduledCheckInterval integer 86400
put SUVerifyUpdateBeforeExtraction bool true
