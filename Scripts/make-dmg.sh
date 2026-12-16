#!/bin/zsh
# Builds Perch.app and packs it into build/Perch-<version>.dmg:
# drag Perch onto the Applications shortcut to install.
set -euo pipefail
cd "$(dirname "$0")/.."

./Scripts/build.sh release

VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
DMG="build/Perch-$VERSION.dmg"
STAGE="build/dmg"

rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
ditto build/Perch.app "$STAGE/Perch.app"
ln -s /Applications "$STAGE/Applications"
cp LICENSE "$STAGE/License.txt"
cat > "$STAGE/How to open Perch.txt" <<'EOF'
Installing Perch

1. Drag Perch onto the Applications folder.
2. Open Perch from Applications.

The first time, macOS may say it can't check Perch for malware,
because this early build isn't notarized by Apple yet. To open it anyway:

  • Open System Settings → Privacy & Security, scroll down,
    and click "Open Anyway" next to Perch. Then open Perch again.

  or, in Terminal:
      xattr -dr com.apple.quarantine /Applications/Perch.app

You only need to do this once. Perch lives in the notch at the top of your screen;
press ⌃⌥Space to open it.
EOF

hdiutil create -volname "Perch $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$DMG" >/dev/null
rm -rf "$STAGE"
(cd build && shasum -a 256 "Perch-$VERSION.dmg" | tee "Perch-$VERSION.dmg.sha256")

# Sparkle appcast, signed with the EdDSA key in your login Keychain (account "perch").
# Upload build/appcast.xml with the DMG; Perch checks releases/latest/download/appcast.xml.
BUILD_NUMBER="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' Resources/Info.plist)"
SIGNATURE="$(.build/artifacts/sparkle/Sparkle/bin/sign_update --account perch "$DMG")"
DOWNLOAD_BASE="${PERCH_DOWNLOAD_BASE:-https://github.com/KhubaibKhan4/Perch/releases/download/v$VERSION}"
PUB_DATE="$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")"
cat > build/appcast.xml <<APPCAST
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Perch</title>
    <item>
      <title>Perch $VERSION</title>
      <pubDate>$PUB_DATE</pubDate>
      <sparkle:version>$BUILD_NUMBER</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <sparkle:releaseNotesLink>https://github.com/KhubaibKhan4/Perch/releases/tag/v$VERSION</sparkle:releaseNotesLink>
      <enclosure url="$DOWNLOAD_BASE/Perch-$VERSION.dmg" type="application/octet-stream" $SIGNATURE />
    </item>
  </channel>
</rss>
APPCAST
echo "Built $DMG and build/appcast.xml"
