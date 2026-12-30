#!/bin/sh
# Runs mac24x7 on, off, status and dark against mocked macOS commands and a new home.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
TEST_TMP=$(mktemp -d)
trap 'rm -rf "$TEST_TMP"' EXIT HUP INT TERM
export TEST_TMP
mkdir "$TEST_TMP/bin" "$TEST_TMP/home"
PLIST="$TEST_TMP/home/Library/LaunchAgents/com.tester.lidwatch.plist"
WATCHER="$TEST_TMP/home/bin/lidwatch"
OLD_WATCHER="$TEST_TMP/home/bin/lid-display-off.sh"

cat > "$TEST_TMP/bin/sudo" <<'EOF'
#!/bin/sh
[ "$1 $2" = "pmset -a" ] || exit 64
touch "$TEST_TMP/asked"
printf '%s\n' "$4" > "$TEST_TMP/$3"
EOF
cat > "$TEST_TMP/bin/pmset" <<'EOF'
#!/bin/sh
case "$*" in
  -g) printf ' SleepDisabled\t\t%s\n' "$(cat "$TEST_TMP/disablesleep")" ;;
  '-g custom')
    printf 'Battery Power:\n sleep                %s\n' "$(cat "$TEST_TMP/sleep")"
    printf 'AC Power:\n sleep                0\n displaysleep         10\n'
    ;;
  *) exit 64 ;;
esac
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
  kill)
    state="$TEST_TMP/home/Library/Application Support/macbook-24x7-agents/button-state"
    [ -e "$TEST_TMP/hangs" ] && exit 0
    case "$2" in
      SIGUSR1) echo 'dark needs-permission' > "$state" ;;
      SIGUSR2) echo 'ready needs-permission' > "$state" ;;
    esac
    ;;
  *) exit 64 ;;
esac
EOF
printf '#!/bin/sh\necho tester\n' > "$TEST_TMP/bin/whoami"
printf '#!/bin/sh\ncat "$TEST_TMP/uid"\n' > "$TEST_TMP/bin/id"
printf '#!/bin/sh\nexit 0\n' > "$TEST_TMP/bin/sleep"
printf '#!/bin/sh\nexit 0\n' > "$TEST_TMP/bin/osascript"
printf '#!/bin/sh\ncat "$TEST_TMP/macos"\n' > "$TEST_TMP/bin/sw_vers"
chmod +x "$TEST_TMP"/bin/*
echo 0 > "$TEST_TMP/disablesleep"
echo 1 > "$TEST_TMP/sleep"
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
cmp -s "$ROOT/lidwatch" "$WATCHER" || fail "watcher was not installed"
[ "$(cat "$TEST_TMP/disablesleep") $(cat "$TEST_TMP/sleep")" = "1 0" ] || fail "sleep is not disabled"
/usr/bin/plutil -lint "$PLIST" > /dev/null || fail "invalid LaunchAgent"
run 0 status
says "Watcher:  running"
says "Options:  none"

# Turning it on again changes the options, even if launchd refuses at first. It
# also replaces the shell script from version 1.0.0. The running watcher's file
# must be swapped, not overwritten, or macOS kills the new one.
echo 3 > "$TEST_TMP/refusals"
touch "$OLD_WATCHER"
before=$(stat -f %i "$WATCHER")
rm "$TEST_TMP/asked"
run 0 on --keep-displays-off --mute-when-closed
[ ! -e "$TEST_TMP/asked" ] || fail "it asked for a password without a reason"
[ ! -e "$OLD_WATCHER" ] || fail "the old watcher was left behind"
[ "$(stat -f %i "$WATCHER")" != "$before" ] || fail "the watcher was overwritten in place"
run 0 status
says "Options:  --keep-displays-off --mute-when-closed"

# After an upgrade, status gives the command that keeps the same options.
echo 'old version' > "$WATCHER"
run 0 status
says 'run "mac24x7 on --keep-displays-off --mute-when-closed"'

# A watcher that never starts must not be reported as success.
echo 99 > "$TEST_TMP/refusals"
run 1 on
says "The lid watcher did not start"
run 1 status
echo 0 > "$TEST_TMP/refusals"

# The power button, with or without the lid.
STATE_DIR="$TEST_TMP/home/Library/Application Support/macbook-24x7-agents"
run 0 on
run 1 dark
says "mac24x7 on --power-button"
run 0 on --mute-when-closed --power-button --ignore-input --menu-bar
says "mac24x7 status"
/usr/bin/plutil -lint "$PLIST" > /dev/null || fail "invalid LaunchAgent"
mkdir -p "$STATE_DIR"
echo 'ready needs-permission' > "$STATE_DIR/button-state"
echo 27.2 > "$TEST_TMP/macos"
run 0 status
says "Options:  --mute-when-closed --power-button --ignore-input --menu-bar"
says "Button:   ready"
says "Allow lidwatch in System Settings > Privacy & Security > Accessibility"
echo 27.3.1 > "$TEST_TMP/macos"
run 0 status
says "System & App Protection Override"
run 0 dark
run 0 status
says "everything is black"
run 0 dark off
touch "$TEST_TMP/hangs"
run 1 dark
says "did not respond"
rm "$TEST_TMP/hangs"
echo ready > "$STATE_DIR/button-state"
run 0 status
if grep -q "Input:" "$TEST_TMP/output"; then fail "it still asks for the permission"; fi
run 64 on --ignore-input
run 64 dark nonsense
run 64 on --only-power-button --mute-when-closed
run 64 on --keep-displays-off --only-power-button
run 0 on --only-power-button
[ "$(cat "$TEST_TMP/disablesleep") $(cat "$TEST_TMP/sleep")" = "0 1" ] || fail "sleep was not restored"
run 0 status
says "Options:  --only-power-button"

# The app uses its own helper and leaves nothing in ~/bin.
APP="$TEST_TMP/My Apps/Mac24x7.app/Contents"
mkdir -p "$APP/Resources" "$APP/Helpers/Mac24x7Helper.app/Contents/MacOS"
HELPER="$APP/Helpers/Mac24x7Helper.app/Contents/MacOS/lidwatch"
cp "$ROOT/lidwatch" "$HELPER"
cp "$ROOT"/*.sh "$ROOT/mac24x7" "$ROOT/lidwatch.plist.template" "$APP/Resources/"
CLONE=$ROOT
run 0 on
ROOT="$APP/Resources"
run 0 status
says "Update:"
run 0 on
[ ! -e "$WATCHER" ] || fail "the app left another watcher behind"
[ "$(/usr/bin/plutil -extract ProgramArguments.0 raw "$PLIST")" = "$(cd "$APP" && pwd -P)/${HELPER#"$APP/"}" ] \
  || fail "the app's helper is not used"
run 0 status
if grep -q "Update:" "$TEST_TMP/output"; then fail "the app's helper is reported as outdated"; fi
ROOT=$CLONE

run 0 on --power-button
touch "$OLD_WATCHER"
echo ready > "$STATE_DIR/button-state"
run 0 off
[ "$(cat "$TEST_TMP/disablesleep") $(cat "$TEST_TMP/sleep")" = "0 1" ] || fail "sleep was not restored"
[ ! -e "$PLIST" ] && [ ! -e "$WATCHER" ] && [ ! -e "$OLD_WATCHER" ] || fail "off left files behind"
[ ! -e "$STATE_DIR" ] || fail "off left its state behind"
run 1 status

# A clone without a built watcher, on a Mac that cannot build it.
mkdir "$TEST_TMP/clone"
cp "$ROOT"/*.sh "$ROOT/mac24x7" "$ROOT"/*.swift "$ROOT/lidwatch.plist.template" "$TEST_TMP/clone/"
printf '#!/bin/sh\nexit 1\n' > "$TEST_TMP/bin/xcrun"
chmod +x "$TEST_TMP/bin/xcrun"
ROOT="$TEST_TMP/clone"
run 1 on
says "xcode-select --install"
[ "$(cat "$TEST_TMP/disablesleep")" = 0 ] || fail "a failed build changed sleep settings"

printf 'command tests: OK\n'
