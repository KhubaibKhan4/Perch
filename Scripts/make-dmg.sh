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
echo "Built $DMG"
