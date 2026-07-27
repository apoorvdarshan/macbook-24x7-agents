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

prev=""
while true; do
  state=$(ioreg -r -k AppleClamshellState -d 4 2>/dev/null | grep -m1 '"AppleClamshellState"' | grep -o 'Yes\|No')
  if [ "$state" = "Yes" ]; then
    if [ "$mode" = "continuous" ] || [ "$prev" != "Yes" ]; then
      pmset displaysleepnow
    fi
  fi
  prev="$state"
  sleep 2 || exit $?
done
