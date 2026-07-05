#!/bin/sh
# Turns the display off the moment the lid closes.
# Needed because with system sleep disabled (pmset disablesleep 1),
# macOS no longer blanks the screen on lid close by itself.
prev=""
while true; do
  state=$(ioreg -r -k AppleClamshellState -d 4 2>/dev/null | grep -m1 '"AppleClamshellState"' | grep -o 'Yes\|No')
  if [ "$state" = "Yes" ] && [ "$prev" != "Yes" ]; then
    pmset displaysleepnow
  fi
  prev="$state"
  sleep 2
done
