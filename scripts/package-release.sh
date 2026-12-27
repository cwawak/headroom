#!/bin/bash
# Builds and packages Headroom into Headroom.app, Headroom.app.zip, and Headroom.dmg for distribution without code signing.
# Useful for automated release workflows or unsigned builds.

set -euo pipefail
cd "$(dirname "$0")/.."

HDIUTIL=/usr/bin/hdiutil
ICONUTIL=/usr/bin/iconutil
CODESIGN=/usr/bin/codesign

APP="build/Headroom.app"
APP_ZIP="build/Headroom.app.zip"
DMG="build/Headroom.dmg"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist 2>/dev/null || grep -A1 "CFBundleShortVersionString" Resources/Info.plist | grep string | sed -E 's/.*<string>(.*)<\/string>.*/\1/' | xargs)

mkdir -p build

echo "==> building release $VERSION"
if [ "${GITHUB_REF_TYPE:-}" = "tag" ]; then
    TAG_VERSION="${GITHUB_REF_NAME#v}"
    if [ "$TAG_VERSION" != "$VERSION" ]; then
        echo "Tag $GITHUB_REF_NAME does not match app version $VERSION" >&2
        exit 1
    fi
fi

# Keep release downloads native on both Intel and Apple Silicon, regardless of
# which architecture hosts the build (including the Intel CI runner pool).
swift build -c release --arch arm64 --arch x86_64
BIN_DIR=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)
/usr/bin/lipo "$BIN_DIR/Headroom" -verify_arch arm64 x86_64

echo "==> icon"
/usr/bin/xcrun --sdk macosx swiftc -O -o build/make-icon scripts/make-icon.swift
./build/make-icon build/Headroom.iconset >/dev/null
$ICONUTIL -c icns build/Headroom.iconset -o Resources/AppIcon.icns

echo "==> bundle"
rm -rf "$APP" "$APP_ZIP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Headroom" "$APP/Contents/MacOS/Headroom"
cp Resources/Info.plist      "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns    "$APP/Contents/Resources/AppIcon.icns"

echo "==> signing (ad-hoc)"
$CODESIGN --force --deep -s - "$APP"
$CODESIGN --verify --deep --strict --verbose=2 "$APP"

echo "==> zip"
/usr/bin/ditto -c -k --keepParent "$APP" "$APP_ZIP"

echo "==> dmg"
rm -rf build/dmgroot "$DMG"
mkdir -p build/dmgroot
cp -R "$APP" build/dmgroot/
ln -s /Applications build/dmgroot/Applications
$HDIUTIL create -volname "Headroom" -srcfolder build/dmgroot \
               -ov -format UDZO "$DMG" >/dev/null
$CODESIGN --force -s - "$DMG"
$CODESIGN --verify --verbose=2 "$DMG"

echo
echo "done: $DMG and $APP_ZIP"
