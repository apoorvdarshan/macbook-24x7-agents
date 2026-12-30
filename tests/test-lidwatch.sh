#!/bin/sh
# Builds and runs the watcher's tests. Nothing on this Mac is changed.
set -eu
cd "$(dirname "$0")/.."
TEST_TMP=$(mktemp -d)
trap 'rm -rf "$TEST_TMP"' EXIT HUP INT TERM

xcrun swiftc -parse-as-library -D TESTING lidwatch.swift menubar.swift settings.swift tests/lidwatch-tests.swift -o "$TEST_TMP/tests"
"$TEST_TMP/tests"

./build.sh
set +e
./lidwatch --mode=invalid > /dev/null 2>&1
status=$?
set -e
[ "$status" -eq 64 ] || {
  echo "an invalid mode exited with $status instead of 64" >&2
  exit 1
}

# An updated app must run with the options of version 1.2.0 until it is opened.
./lidwatch --lid=true --mode=transition --mute-when-closed=false --power-button=true --ignore-input=true --menu-bar=false &
old=$!
sleep 1
kill "$old" 2> /dev/null || {
  echo "it stopped because of an option from version 1.2.0" >&2
  exit 1
}
