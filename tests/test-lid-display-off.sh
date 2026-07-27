#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

mkdir "$TMP/bin"

cat > "$TMP/bin/ioreg" <<'EOF'
#!/bin/sh
case "$*" in
  *AppleClamshellState*)
    echo '    "AppleClamshellState" = Yes'
    ;;
  *IOHIDSystem*)
    echo "    \"HIDIdleTime\" = $LIDWATCH_HID_IDLE_NS"
    ;;
  *)
    exit 64
    ;;
esac
EOF

cat > "$TMP/bin/pmset" <<'EOF'
#!/bin/sh
[ "$1" = "displaysleepnow" ] || exit 64
echo blank >> "$LIDWATCH_TEST_LOG"
EOF

cat > "$TMP/bin/sleep" <<'EOF'
#!/bin/sh
count=0
if [ -f "$LIDWATCH_SLEEP_COUNT" ]; then
  read -r count < "$LIDWATCH_SLEEP_COUNT"
fi
count=$((count + 1))
echo "$count" > "$LIDWATCH_SLEEP_COUNT"
if [ "$count" -ge 3 ]; then
  exit 75
fi
EOF

chmod +x "$TMP/bin/ioreg" "$TMP/bin/pmset" "$TMP/bin/sleep"

run_case() {
  name=$1
  mode=$2
  expected=$3
  hid_idle_ns=$4
  log="$TMP/$name.log"
  count="$TMP/$name.count"
  : > "$log"

  set +e
  PATH="$TMP/bin:/usr/bin:/bin" \
    LIDWATCH_TEST_LOG="$log" \
    LIDWATCH_SLEEP_COUNT="$count" \
    LIDWATCH_HID_IDLE_NS="$hid_idle_ns" \
    "$ROOT/lid-display-off.sh" "--mode=$mode" >/dev/null 2>&1
  status=$?
  set -e

  [ "$status" -eq 75 ] || {
    echo "$name exited with $status instead of 75" >&2
    exit 1
  }

  actual=$(wc -l < "$log" | tr -d ' ')
  [ "$actual" -eq "$expected" ] || {
    echo "$name blanked $actual times instead of $expected" >&2
    exit 1
  }
}

run_case transition-idle transition 1 10000000000
run_case continuous-idle continuous 1 10000000000
run_case continuous-active continuous 3 0

set +e
"$ROOT/lid-display-off.sh" --mode=invalid >/dev/null 2>&1
status=$?
set -e
[ "$status" -eq 64 ] || {
  echo "invalid mode exited with $status instead of 64" >&2
  exit 1
}

echo "watcher tests: OK"
