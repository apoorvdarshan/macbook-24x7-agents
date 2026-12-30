#!/bin/sh
# Builds the lid watcher for this Mac, or for every Mac with --universal.
set -e
cd "$(dirname "$0")"

if ! xcrun --find swiftc >/dev/null 2>&1; then
    echo "Building the lid watcher needs Apple's command line tools: xcode-select --install" >&2
    exit 1
fi

case "${1:-}" in
    "") ARCHS=$(uname -m) ;;
    --universal) ARCHS="arm64 x86_64" ;;
    *)
        echo "Usage: $0 [--universal]" >&2
        exit 64
        ;;
esac

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
for ARCH in $ARCHS; do
    xcrun swiftc -O -parse-as-library -target "$ARCH-apple-macos11" lidwatch.swift blackout.swift menubar.swift settings.swift -o "$WORK/lidwatch-$ARCH"
done
lipo -create "$WORK"/lidwatch-* -output "$WORK/lidwatch"
if [ "${1:-}" = "--universal" ]; then
    # swiftc signs only the Apple Silicon half.
    codesign --force --sign - --identifier lidwatch "$WORK/lidwatch"
fi
mv -f "$WORK/lidwatch" lidwatch
