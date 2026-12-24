#!/bin/sh
# Runs mac24x7 on, off and status against mocked macOS commands and a new home.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
TEST_TMP=$(mktemp -d)
trap 'rm -rf "$TEST_TMP"' EXIT HUP INT TERM
export TEST_TMP
mkdir "$TEST_TMP/bin" "$TEST_TMP/home"
PLIST="$TEST_TMP/home/Library/LaunchAgents/com.tester.lidwatch.plist"
WATCHER="$TEST_TMP/home/bin/lid-display-off.sh"

cat > "$TEST_TMP/bin/sudo" <<'EOF'
#!/bin/sh
[ "$1 $2" = "pmset -a" ] || exit 64
printf '%s\n' "$4" > "$TEST_TMP/$3"
EOF
cat > "$TEST_TMP/bin/pmset" <<'EOF'
#!/bin/sh
[ "$1" = -g ] || exit 64
printf ' SleepDisabled\t\t%s\n' "$(cat "$TEST_TMP/disablesleep")"
EOF
# bootstrap fails while the "refusals" count is above zero, like launchd does
# when the previous watcher is still exiting.
cat > "$TEST_TMP/bin/launchctl" <<'EOF'
#!/bin/sh
case "$1" in
  bootout) [ -f "$TEST_TMP/loaded" ] && rm "$TEST_TMP/loaded" ;;
  bootstrap)
    left=$(cat "$TEST_TMP/refusals")
    if [ "$left" -gt 0 ]; then
      echo "$((left - 1))" > "$TEST_TMP/refusals"
      echo 'Bootstrap failed: 5: Input/output error' >&2
      exit 5
    fi
    [ -f "$3" ] && touch "$TEST_TMP/loaded"
    ;;
  print) [ -f "$TEST_TMP/loaded" ] && printf '\tstate = running\n' ;;
  *) exit 64 ;;
esac
EOF
printf '#!/bin/sh\necho tester\n' > "$TEST_TMP/bin/whoami"
printf '#!/bin/sh\ncat "$TEST_TMP/uid"\n' > "$TEST_TMP/bin/id"
printf '#!/bin/sh\nexit 0\n' > "$TEST_TMP/bin/sleep"
printf '#!/bin/sh\nexit 0\n' > "$TEST_TMP/bin/osascript"
chmod +x "$TEST_TMP"/bin/*
echo 0 > "$TEST_TMP/disablesleep"
echo 0 > "$TEST_TMP/refusals"
echo 501 > "$TEST_TMP/uid"

# run EXPECTED_STATUS ARGS...
run() {
  expected=$1
  shift
  set +e
  HOME="$TEST_TMP/home" PATH="$TEST_TMP/bin:/usr/bin:/bin" \
    "$ROOT/mac24x7" "$@" > "$TEST_TMP/output" 2>&1
  actual=$?
  set -e
  [ "$actual" -eq "$expected" ] || fail "mac24x7 $* exited $actual instead of $expected"
}

fail() {
  printf '%s\n' "$1" >&2
  cat "$TEST_TMP/output" >&2
  exit 1
}

says() {
  grep -qF -e "$1" "$TEST_TMP/output" || fail "output does not say: $1"
}

run 0 --version
says "mac24x7 "
run 0 --help
says "mac24x7 off"
run 64
run 64 nonsense
run 64 on --nonsense
says "Usage: mac24x7 on "
[ "$(cat "$TEST_TMP/disablesleep")" = 0 ] || fail "a bad option changed sleep settings"

run 1 status
says "Sleep:    normal"
says "Watcher:  not running"

# sudo mac24x7 would install the watcher for root.
echo 0 > "$TEST_TMP/uid"
run 1 on
run 1 off
says "without sudo"
echo 501 > "$TEST_TMP/uid"
[ ! -e "$PLIST" ] || fail "root installed a watcher"

# A new account has no ~/bin or ~/Library/LaunchAgents.
run 0 on
says "Revert anytime with mac24x7 off"
cmp -s "$ROOT/lid-display-off.sh" "$WATCHER" || fail "watcher was not installed"
[ "$(cat "$TEST_TMP/disablesleep") $(cat "$TEST_TMP/sleep")" = "1 0" ] || fail "sleep is not disabled"
/usr/bin/plutil -lint "$PLIST" > /dev/null || fail "invalid LaunchAgent"
run 0 status
says "Watcher:  running"
says "Options:  none"

# Turning it on again changes the options, even if launchd refuses at first.
echo 3 > "$TEST_TMP/refusals"
run 0 on --keep-displays-off --mute-when-closed
run 0 status
says "Options:  --keep-displays-off --mute-when-closed"

# After an upgrade, status gives the command that keeps the same options.
echo '# old version' >> "$WATCHER"
run 0 status
says 'run "mac24x7 on --keep-displays-off --mute-when-closed"'

# A watcher that never starts must not be reported as success.
echo 99 > "$TEST_TMP/refusals"
run 1 on
says "The lid watcher did not start"
run 1 status
echo 0 > "$TEST_TMP/refusals"

run 0 on
run 0 off
[ "$(cat "$TEST_TMP/disablesleep") $(cat "$TEST_TMP/sleep")" = "0 1" ] || fail "sleep was not restored"
[ ! -e "$PLIST" ] && [ ! -e "$WATCHER" ] || fail "off left files behind"
run 1 status

printf 'command tests: OK\n'
