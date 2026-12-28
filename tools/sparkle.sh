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
cache="$(cd "$(dirname "$0")/.." && pwd)/build/sparkle-$version"
if [ ! -d "$cache/Sparkle.framework" ]; then
  rm -rf "$cache"
  mkdir -p "$cache"
  curl -fsSL --retry 3 -o "$cache/Sparkle.tar.xz" "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz"
  echo "$sha  $cache/Sparkle.tar.xz" | shasum -a 256 -c - >/dev/null || { rm -rf "$cache"; echo "Sparkle has the wrong checksum" >&2; exit 1; }
  tar xJf "$cache/Sparkle.tar.xz" -C "$cache" ./Sparkle.framework ./LICENSE
fi
fw="$app/Contents/Frameworks/Sparkle.framework"
rm -rf "$fw"
ditto "$cache/Sparkle.framework" "$fw"
cp "$cache/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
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
