#!/bin/sh
# Builds dist/Mac24x7.app, or with --dmg the release disk image: for Apple
# Silicon and Intel, signed, notarized and stapled.
# --dmg needs ASC_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID for notarization.
set -e
cd "$(dirname "$0")"

IDENTITY=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application.*\)"/\1/p' | head -1)}
case "${1:-}" in
    "") ARCHS=$(uname -m); UNIVERSAL="" ;;
    --dmg)
        ARCHS="arm64 x86_64"; UNIVERSAL="--universal"
        : "${ASC_KEY_PATH:?}" "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}" "${IDENTITY:?no Developer ID certificate}"
        ;;
    *)
        echo "Usage: $0 [--dmg]" >&2
        exit 64
        ;;
esac
VERSION=$(./mac24x7 --version | cut -d ' ' -f 2)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

./build.sh $UNIVERSAL
for ARCH in $ARCHS; do
    xcrun swiftc -O -parse-as-library -target "$ARCH-apple-macos13" app/Mac24x7App.swift settings.swift -o "$WORK/app-$ARCH"
done

APP="$WORK/Mac24x7.app"
HELPER="$APP/Contents/Helpers/Mac24x7Helper.app"
for BUNDLE in "$APP" "$HELPER"; do mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"; done
lipo -create "$WORK"/app-* -output "$APP/Contents/MacOS/Mac24x7"
cp lidwatch "$HELPER/Contents/MacOS/"
cp mac24x7 install.sh uninstall.sh sleep-settings.sh lidwatch.plist.template LICENSE "$APP/Contents/Resources/"

mkdir "$WORK/icon.iconset"
for SIZE in 16 32 128 256 512; do
    sips -s format png -z $SIZE $SIZE app/icon.png --out "$WORK/icon.iconset/icon_${SIZE}x$SIZE.png" >/dev/null
    sips -s format png -z $((SIZE * 2)) $((SIZE * 2)) app/icon.png --out "$WORK/icon.iconset/icon_${SIZE}x$SIZE@2x.png" >/dev/null
done
iconutil -c icns "$WORK/icon.iconset" -o "$APP/Contents/Resources/icon.icns"
cp "$APP/Contents/Resources/icon.icns" "$HELPER/Contents/Resources/"

# info BUNDLE NAME PROGRAM IDENTIFIER MINIMUM_MACOS
info() {
    plutil -create xml1 "$1/Contents/Info.plist"
    while read -r KEY VALUE; do
        plutil -insert "$KEY" -string "$VALUE" "$1/Contents/Info.plist"
    done <<PLIST
CFBundleName $2
CFBundleDisplayName $2
CFBundleExecutable $3
CFBundleIdentifier $4
CFBundleIconFile icon
CFBundlePackageType APPL
CFBundleShortVersionString $VERSION
CFBundleVersion $VERSION
LSMinimumSystemVersion $5
LSApplicationCategoryType public.app-category.utilities
NSHumanReadableCopyright Copyright © 2026 Apoorv Darshan. MIT License.
PLIST
}
info "$APP" Mac24x7 Mac24x7 com.apoorvdarshan.mac24x7 13.0
info "$HELPER" Mac24x7Helper lidwatch com.apoorvdarshan.mac24x7.helper 11.0
plutil -insert LSUIElement -bool true "$HELPER/Contents/Info.plist"

# A stable identity keeps the Accessibility permission across updates.
if [ -n "$IDENTITY" ]; then
    for BUNDLE in "$HELPER" "$APP"; do
        codesign --force --options runtime --timestamp --sign "$IDENTITY" "$BUNDLE"
    done
else
    echo "No Developer ID certificate: macOS will ask for permission again after every build." >&2
    for BUNDLE in "$HELPER" "$APP"; do codesign --force --sign - "$BUNDLE"; done
fi
codesign --verify --deep --strict "$APP"

mkdir -p dist
if [ -z "$UNIVERSAL" ]; then
    rm -rf dist/Mac24x7.app
    mv "$APP" dist/
    echo "Built dist/Mac24x7.app"
    exit 0
fi

notarize() {
    xcrun notarytool submit "$1" --key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" --wait
}

# Staple the app too, not only the disk image: the watcher starts at login,
# maybe before the network is up, when macOS can't ask Apple about it.
ditto -c -k --keepParent "$APP" "$WORK/app.zip"
notarize "$WORK/app.zip"
xcrun stapler staple "$APP"
mkdir "$WORK/volume"
mv "$APP" "$WORK/volume/"
ln -s /Applications "$WORK/volume/Applications"
rm -f dist/Mac24x7.dmg
hdiutil create -volname Mac24x7 -srcfolder "$WORK/volume" -format UDZO dist/Mac24x7.dmg
codesign --force --timestamp --sign "$IDENTITY" dist/Mac24x7.dmg
notarize dist/Mac24x7.dmg
xcrun stapler staple dist/Mac24x7.dmg
spctl --assess --type open --context context:primary-signature -v dist/Mac24x7.dmg
