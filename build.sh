#!/bin/sh
# Builds SSHEdit.app in release mode and packs it as SSHEdit.dmg, the usual Mac installer: a
# window with the app, an arrow and the Applications folder to drag it into. SHA256SUMS.txt
# lets people check the download.
# Signed "ad hoc" (no Apple Developer account), so macOS asks once before the first start.
# Only tools that come with macOS and Xcode are used (xcodebuild, hdiutil, diskutil, tiffutil, osascript).
set -eu
cd "$(dirname "$0")"

xcodebuild -project SSHEdit.xcodeproj -scheme SSHEdit -configuration Release \
    -derivedDataPath build -destination 'generic/platform=macOS' \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
    build

# The disk's contents: the app, a shortcut to Applications and the hidden background picture
# (1x and 2x in one file, so it is sharp on Retina screens).
stage=build/dmg
rm -rf "$stage" build/SSHEdit-rw.dmg SSHEdit.dmg SHA256SUMS.txt
mkdir -p "$stage/.background"
ditto build/Build/Products/Release/SSHEdit.app "$stage/SSHEdit.app"
ln -s /Applications "$stage/Applications"
tiffutil -cathidpicheck installer/background.png installer/background@2x.png -out "$stage/.background/background.tiff"

hdiutil create -volname SSHEdit -srcfolder "$stage" -fs HFS+ -format UDRW -ov build/SSHEdit-rw.dmg

# Finder stores the window layout (size, background, icon places) on the disk itself, and only
# Finder can write it. That runs on GitHub's release machine (CI=true), not on a Mac someone is
# working on, where it would open Finder windows. Without it the installer still works, just
# without the arrow picture.
if [ "${CI:-}" = "true" ] || [ "${SSHEDIT_DMG_LAYOUT:-}" = "1" ]; then
    device=$(hdiutil attach -readwrite -noverify -noautoopen build/SSHEdit-rw.dmg | awk '/Apple_HFS/ {print $1}')
    if ! osascript installer/layout.applescript; then
        echo "::warning::Could not set the installer window layout; the disk image works without it."
    fi
    sync
    hdiutil detach "$device"
fi

# diskutil replaces "hdiutil convert", which Apple marks as deprecated. UDZO opens on every macOS version.
diskutil image create from --format UDZO build/SSHEdit-rw.dmg SSHEdit.dmg
shasum -a 256 SSHEdit.dmg > SHA256SUMS.txt
echo "Built SSHEdit.dmg"
