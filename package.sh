#!/bin/sh
# Tests everything, then puts the release files into dist/release: the command
# for Homebrew and the app's disk image. Needs what build-app.sh --dmg needs.
set -e
cd "$(dirname "$0")"

tests/test-lidwatch.sh
tests/test-cli.sh
./build-app.sh --dmg

NAME="macbook-24x7-agents-$(./mac24x7 --version | cut -d ' ' -f 2)"
rm -rf dist/release "dist/$NAME"
mkdir -p dist/release "dist/$NAME"
# A stable identity keeps the permission for ignoring input across updates.
IDENTITY=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application.*\)"/\1/p' | head -1)}
codesign --force --options runtime --timestamp --identifier com.apoorvdarshan.lidwatch --sign "$IDENTITY" lidwatch
cp -p mac24x7 install.sh uninstall.sh sleep-settings.sh lidwatch lidwatch.plist.template README.md LICENSE "dist/$NAME/"
tar -czf "dist/release/$NAME.tar.gz" -C dist "$NAME"
rm -rf "dist/$NAME"
mv dist/Mac24x7.dmg dist/release/
ls -l dist/release
