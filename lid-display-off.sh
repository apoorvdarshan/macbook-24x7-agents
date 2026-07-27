#!/bin/sh
# Turns the display off the moment the lid closes.
# Needed because with system sleep disabled (pmset disablesleep 1),
# macOS no longer blanks the screen on lid close by itself.
mode="transition"
case "${1:-}" in
  ""|--mode=transition)
    ;;
  --mode=continuous)
    mode="continuous"
    ;;
  *)
    echo "Usage: $0 [--mode=transition|--mode=continuous]" >&2
    exit 64
    ;;
esac

input_was_recent() {
  # HIDIdleTime is nanoseconds since the last keyboard or pointer event.
  idle_ns=$(ioreg -r -c IOHIDSystem -d 1 2>/dev/null | awk '/"HIDIdleTime"/ { print $NF; exit }')
  case "$idle_ns" in
    ""|*[!0-9]*)
      return 1
      ;;
  esac
  [ "$idle_ns" -lt 3000000000 ]
}

prev=""
while true; do
  state=$(ioreg -r -k AppleClamshellState -d 4 2>/dev/null | awk '/"AppleClamshellState"/ { print $NF; exit }')
  if [ "$state" = "Yes" ]; then
    if [ "$prev" != "Yes" ]; then
      pmset displaysleepnow
    elif [ "$mode" = "continuous" ] && input_was_recent; then
      pmset displaysleepnow
    fi
  fi
  prev="$state"
  sleep 2 || exit $?
done
