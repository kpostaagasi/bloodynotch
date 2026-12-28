"""Writes the feed the app reads to learn about a new version.

Usage: appcast.py BloodyNotch.zip URL_OF_THE_ZIP OUT.xml

Version, build and the oldest macOS come from the Info.plist in the zip. The zip is signed with the
Ed25519 key in the file named by BLOODYNOTCH_UPDATE_KEY_PATH: 32 bytes as base64, as Sparkle keeps it.
"""
import base64, email.utils, os, plistlib, sys, zipfile
from xml.sax.saxutils import escape, quoteattr

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

path, url, out = sys.argv[1:4]
data = open(path, "rb").read()
info = plistlib.loads(zipfile.ZipFile(path).read("BloodyNotch.app/Contents/Info.plist"))
key = Ed25519PrivateKey.from_private_bytes(base64.b64decode(open(os.environ["BLOODYNOTCH_UPDATE_KEY_PATH"]).read()))
public = base64.b64encode(key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)).decode()
if info.get("SUPublicEDKey") != public: sys.exit("The app in the zip expects another key, so nobody could update from it.")
signature = base64.b64encode(key.sign(data)).decode()
version = info["CFBundleShortVersionString"]
open(out, "w").write(f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>BloodyNotch</title>
    <item>
      <title>{escape(version)}</title>
      <pubDate>{email.utils.formatdate()}</pubDate>
      <sparkle:version>{escape(info["CFBundleVersion"])}</sparkle:version>
      <sparkle:shortVersionString>{escape(version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{escape(info["LSMinimumSystemVersion"])}</sparkle:minimumSystemVersion>
      <enclosure url={quoteattr(url)} length="{len(data)}" type="application/octet-stream" sparkle:edSignature="{signature}"/>
    </item>
  </channel>
</rss>
""")
print(f"{version} (build {info['CFBundleVersion']}), {len(data)} bytes")
