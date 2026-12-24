#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
TEST_TMP=$(mktemp -d)
trap 'rm -rf "$TEST_TMP"' EXIT HUP INT TERM

mkdir "$TEST_TMP/bin"
TEST_CASE_COUNT=0

# Each scenario row is one watcher poll:
# lid, external mute change (- means none), getter result, mute result,
# unmute result, optional atomic-save result, optional lid state when it is
# read again before blanking (defaults to the first). Setter "changed-fail"
# means the command changed the output but still returned an error.
cat > "$TEST_TMP/bin/ioreg" <<'EOF'
#!/bin/sh
case "$*" in
  *AppleClamshellState*)
    poll=$(cat "$LIDWATCH_TEST_DIR/poll")
    row=$(sed -n "${poll}p" "$LIDWATCH_TEST_DIR/plan")
    set -- $row
    lid=$1
    if [ "$(cat "$LIDWATCH_TEST_DIR/lid-poll")" = "$poll" ]; then
      lid=${7:-$1}
    elif [ "$2" != - ]; then
      printf '%s\n' "$2" > "$LIDWATCH_TEST_DIR/muted"
    fi
    printf '%s\n' "$poll" > "$LIDWATCH_TEST_DIR/lid-poll"
    printf '    "AppleClamshellState" = %s\n' "$lid"
    ;;
  *IOHIDSystem*)
    printf '    "HIDIdleTime" = %s\n' "$LIDWATCH_HID_IDLE_NS"
    ;;
  *) exit 64 ;;
esac
EOF

cat > "$TEST_TMP/bin/osascript" <<'EOF'
#!/bin/sh
poll=$(cat "$LIDWATCH_TEST_DIR/poll")
row=$(sed -n "${poll}p" "$LIDWATCH_TEST_DIR/plan")
case "$*" in
  *"output muted of"*)
    printf '%s get\n' "$poll" >> "$LIDWATCH_TEST_DIR/audio.log"
    set -- $row
    case "$3" in
      fail) exit 1 ;;
      invalid) printf 'unknown\n'; exit 0 ;;
      ok) cat "$LIDWATCH_TEST_DIR/muted"; exit 0 ;;
      *) exit 64 ;;
    esac
    ;;
  *"without output muted"*)
    action=unmute
    muted=false
    set -- $row
    outcome=$5
    ;;
  *"with output muted"*)
    action=mute
    muted=true
    set -- $row
    outcome=$4
    ;;
  *) exit 64 ;;
esac
printf '%s %s\n' "$poll" "$action" >> "$LIDWATCH_TEST_DIR/audio.log"
case "$outcome" in
  fail) exit 1 ;;
  ok|changed-fail) printf '%s\n' "$muted" > "$LIDWATCH_TEST_DIR/muted" ;;
  *) exit 64 ;;
esac
[ "$outcome" = ok ]
EOF

cat > "$TEST_TMP/bin/pmset" <<'EOF'
#!/bin/sh
[ "$1" = displaysleepnow ] || exit 64
printf 'blank\n' >> "$LIDWATCH_TEST_DIR/display.log"
EOF

cat > "$TEST_TMP/bin/mv" <<'EOF'
#!/bin/sh
poll=$(cat "$LIDWATCH_TEST_DIR/poll")
outcome=$(awk -v poll="$poll" 'NR == poll { print $6 }' "$LIDWATCH_TEST_DIR/plan")
[ "$outcome" != fail ] || exit 1
exec /bin/mv "$@"
EOF

cat > "$TEST_TMP/bin/sleep" <<'EOF'
#!/bin/sh
poll=$(cat "$LIDWATCH_TEST_DIR/poll")
muted=$(cat "$LIDWATCH_TEST_DIR/muted")
saved=absent
if [ -f "$LIDWATCH_AUDIO_STATE_FILE" ]; then
  saved=$(cat "$LIDWATCH_AUDIO_STATE_FILE")
fi
printf '%s %s %s\n' "$poll" "$muted" "$saved" >> "$LIDWATCH_TEST_DIR/snapshots.log"
limit=$(wc -l < "$LIDWATCH_TEST_DIR/plan")
[ "$poll" -lt "$limit" ] || exit 75
printf '%s\n' "$((poll + 1))" > "$LIDWATCH_TEST_DIR/poll"
EOF

chmod +x "$TEST_TMP/bin/ioreg" "$TEST_TMP/bin/osascript" \
  "$TEST_TMP/bin/pmset" "$TEST_TMP/bin/mv" "$TEST_TMP/bin/sleep"

new_case() {
  TEST_CASE_COUNT=$((TEST_CASE_COUNT + 1))
  test_name=$1
  test_dir="$TEST_TMP/$test_name"
  mkdir "$test_dir"
  printf '%s\n' "$2" > "$test_dir/muted"
}

run_session() {
  test_mode=$1
  test_mute=$2
  test_idle=${3:-10000000000}
  cat > "$test_dir/plan"
  printf '1\n' > "$test_dir/poll"
  : > "$test_dir/lid-poll"
  : > "$test_dir/audio.log"
  : > "$test_dir/display.log"
  : > "$test_dir/snapshots.log"

  set +e
  PATH="$TEST_TMP/bin:/usr/bin:/bin" \
    LIDWATCH_TEST_DIR="$test_dir" \
    LIDWATCH_HID_IDLE_NS="$test_idle" \
    LIDWATCH_AUDIO_STATE_FILE="$test_dir/audio-state" \
    /bin/sh "$ROOT/lid-display-off.sh" \
      "--mode=$test_mode" "--mute-when-closed=$test_mute" \
      > "$test_dir/stdout.log" 2> "$test_dir/stderr.log"
  test_status=$?
  set -e
  if [ "$test_status" -ne 75 ]; then
    printf '%s exited with %s instead of 75\n' "$test_name" "$test_status" >&2
    cat "$test_dir/stderr.log" >&2
    exit 1
  fi
}

assert_file() {
  test_actual=$(cat "$test_dir/$1")
  if [ "$test_actual" != "$2" ]; then
    printf '%s: unexpected %s\nexpected:\n%s\nactual:\n%s\n' \
      "$test_name" "$1" "$2" "$test_actual" >&2
    exit 1
  fi
}

assert_blanks() {
  test_actual=$(wc -l < "$test_dir/display.log" | tr -d ' ')
  if [ "$test_actual" -ne "$1" ]; then
    printf '%s blanked %s times instead of %s\n' "$test_name" "$test_actual" "$1" >&2
    exit 1
  fi
}

for test_mode in transition continuous; do
  new_case "$test_mode-idle" false
  run_session "$test_mode" false <<'EOF'
Yes - ok ok ok
Yes - ok ok ok
Yes - ok ok ok
EOF
  assert_blanks 1
  assert_file audio.log ''
done

new_case continuous-active false
run_session continuous false 0 <<'EOF'
Yes - ok ok ok
Yes - ok ok ok
Yes - ok ok ok
EOF
assert_blanks 3
assert_file audio.log ''

# The lid can open while the mute command runs. Never blank an open Mac.
new_case continuous-opened-before-blank false
run_session continuous true 0 <<'EOF'
Yes - ok ok ok
Yes - ok ok ok ok No
No - ok ok ok
EOF
assert_blanks 1
assert_file snapshots.log '1 true false
2 true false
3 false absent'

# Closing again before the next poll must still count as a new close.
new_case transition-reclosed-after-skipped-blank false
run_session transition true <<'EOF'
Yes - ok ok ok ok No
Yes - ok ok ok
Yes - ok ok ok
EOF
assert_blanks 1

# Both display modes must enforce audio independently, even without input.
for test_mode in transition continuous; do
  new_case "$test_mode-external-unmute" false
  run_session "$test_mode" true <<'EOF'
Yes - ok ok ok
Yes false ok ok ok
Yes false ok ok ok
No - ok ok ok
No - ok ok ok
EOF
  assert_blanks 1
  assert_file audio.log '1 get
1 mute
2 mute
3 mute
4 unmute'
  assert_file snapshots.log '1 true false
2 true false
3 true false
4 false absent
5 false absent'
done

for test_read_outcome in fail invalid; do
  new_case "initial-read-$test_read_outcome" false
  run_session transition true <<EOF
Yes - $test_read_outcome ok ok
Yes - ok ok ok
No - ok ok ok
EOF
  assert_file audio.log '1 get
2 get
2 mute
3 unmute'
  assert_file snapshots.log '1 false absent
2 true false
3 false absent'
done

for test_mute_outcome in fail changed-fail; do
  new_case "initial-mute-$test_mute_outcome" false
  run_session transition true <<EOF
Yes - ok $test_mute_outcome ok
Yes - ok ok ok
No - ok ok ok
EOF
  assert_file audio.log '1 get
1 mute
2 mute
3 unmute'
  if [ "$test_mute_outcome" = fail ]; then
    test_first_muted=false
  else
    test_first_muted=true
  fi
  assert_file snapshots.log "1 $test_first_muted false
2 true false
3 false absent"
done

new_case atomic-save-failure false
run_session transition true <<'EOF'
Yes - ok ok ok fail
Yes - ok ok ok
No - ok ok ok
EOF
assert_file audio.log '1 get
2 get
2 mute
3 unmute'
assert_file snapshots.log '1 false absent
2 true false
3 false absent'
# Failed atomic publication must not leave a partial or temporary state file.
for test_pending in "$test_dir"/audio-state*; do
  [ ! -e "$test_pending" ] || {
    printf '%s left a state file behind: %s\n' "$test_name" "$test_pending" >&2
    exit 1
  }
done

new_case originally-muted true
run_session transition true <<'EOF'
Yes - ok ok ok
Yes false ok ok ok
No - ok ok ok
EOF
assert_file audio.log '1 get
1 mute
2 mute
3 mute'
assert_file snapshots.log '1 true true
2 true true
3 true absent'

# Restart the actual watcher process against its previous persisted state.
for test_original in false true; do
  new_case "restart-$test_original" "$test_original"
  run_session transition true <<'EOF'
Yes - ok ok ok
EOF
  assert_file audio-state "$test_original"
  assert_file audio.log '1 get
1 mute'
  run_session transition true <<'EOF'
Yes false ok ok ok
Yes - ok ok ok
EOF
  assert_file audio.log '1 mute
2 mute'
  assert_file snapshots.log "1 true $test_original
2 true $test_original"
  run_session transition true <<'EOF'
No - ok ok ok
No - ok ok ok
EOF
  if [ "$test_original" = true ]; then
    assert_file audio.log '1 mute'
  else
    assert_file audio.log '1 unmute'
  fi
  assert_file snapshots.log "1 $test_original absent
2 $test_original absent"
done

new_case restore-retries false
run_session transition true <<'EOF'
Yes - ok ok ok
No - ok ok fail
No - ok ok changed-fail
No - ok ok ok
No - ok ok ok
EOF
assert_file audio.log '1 get
1 mute
2 unmute
3 unmute
4 unmute'
assert_file snapshots.log '1 true false
2 true false
3 false false
4 false absent
5 false absent'

new_case restore-muted-retries true
run_session transition true <<'EOF'
Yes - ok ok ok
No false ok fail ok
No - ok ok ok
EOF
assert_file audio.log '1 get
1 mute
2 mute
3 mute'
assert_file snapshots.log '1 true true
2 false true
3 true absent'

new_case rapid-reclose-after-restore-failure false
run_session transition true <<'EOF'
Yes - ok ok ok
No - ok ok changed-fail
Yes - ok ok ok
No - ok ok ok
EOF
assert_blanks 2
assert_file audio.log '1 get
1 mute
2 unmute
3 mute
4 unmute'
assert_file snapshots.log '1 true false
2 false false
3 true false
4 false absent'

new_case second-close-captures-new-original false
run_session transition true <<'EOF'
Yes - ok ok ok
No - ok ok ok
Yes true ok ok ok
No - ok ok ok
EOF
assert_file audio.log '1 get
1 mute
2 unmute
3 get
3 mute
4 mute'
assert_file snapshots.log '1 true false
2 false absent
3 true true
4 true absent'

new_case unknown-lid-preserves-state false
run_session transition true <<'EOF'
Yes - ok ok ok
Unknown - ok ok ok
Yes false ok ok ok
No - ok ok ok
EOF
assert_file audio.log '1 get
1 mute
3 mute
4 unmute'
assert_file snapshots.log '1 true false
2 true false
3 true false
4 false absent'

new_case mute-disabled-with-saved-state true
printf 'false\n' > "$test_dir/audio-state"
run_session continuous false <<'EOF'
No - ok ok ok
Yes false ok ok ok
Yes - ok ok ok
No - ok ok ok
EOF
assert_file audio.log ''
assert_file snapshots.log '1 true false
2 false false
3 false false
4 false false'

set +e
/bin/sh "$ROOT/lid-display-off.sh" --mode=invalid >/dev/null 2>&1
test_status=$?
set -e
[ "$test_status" -eq 64 ] || {
  printf 'invalid mode exited with %s instead of 64\n' "$test_status" >&2
  exit 1
}

printf 'watcher tests: OK (%s mocked scenarios plus invalid-argument validation)\n' "$TEST_CASE_COUNT"
