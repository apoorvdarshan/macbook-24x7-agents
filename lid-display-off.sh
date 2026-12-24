#!/bin/sh
# Turns the display off the moment the lid closes.
# Needed because with system sleep disabled (pmset disablesleep 1),
# macOS no longer blanks the screen on lid close by itself.
mode="transition"
mute_when_closed="false"
for arg in "$@"; do
  case "$arg" in
    --mode=transition)
      mode="transition"
      ;;
    --mode=continuous)
      mode="continuous"
      ;;
    --mute-when-closed=true)
      mute_when_closed="true"
      ;;
    --mute-when-closed=false)
      mute_when_closed="false"
      ;;
    *)
      echo "Usage: $0 [--mode=transition|--mode=continuous] [--mute-when-closed=true|false]" >&2
      exit 64
      ;;
  esac
done

audio_state_file=${LIDWATCH_AUDIO_STATE_FILE:-"$HOME/Library/Application Support/macbook-24x7-agents/audio-mute-state"}

mute_audio() {
  # Save the pre-close state only once. A retry or watcher restart must not
  # replace it with the muted state that we applied ourselves.
  if [ ! -f "$audio_state_file" ]; then
    previous_mute=$(osascript -e 'output muted of (get volume settings)' 2>/dev/null) || return 0
    case "$previous_mute" in
      true|false)
        ;;
      *)
        return 0
        ;;
    esac

    mkdir -p "${audio_state_file%/*}" || return 0
    # Publish a complete state file before changing audio, even if interrupted.
    pending_state=$(mktemp "${audio_state_file}.XXXXXX") || return 0
    if ! printf '%s\n' "$previous_mute" > "$pending_state" ||
       ! mv -f "$pending_state" "$audio_state_file"; then
      rm -f "$pending_state"
      return 0
    fi
  fi

  # Reassert on every closed-lid poll, including after an audio-route change.
  # Keep the saved state on failure: the setter may have partially succeeded,
  # and the next poll will retry without losing the original restore value.
  osascript -e 'set volume with output muted' >/dev/null 2>&1 || return 0
}

restore_audio() {
  [ -f "$audio_state_file" ] || return 0
  read -r previous_mute < "$audio_state_file" || return 0
  case "$previous_mute" in
    true)
      osascript -e 'set volume with output muted' >/dev/null 2>&1 || return 0
      ;;
    false)
      osascript -e 'set volume without output muted' >/dev/null 2>&1 || return 0
      ;;
    *)
      return 0
      ;;
  esac
  rm -f "$audio_state_file"
}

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

read_lid() {
  ioreg -r -k AppleClamshellState -d 4 2>/dev/null | awk '/"AppleClamshellState"/ { print $NF; exit }'
}

blank_display() {
  # Muting can take seconds on a busy Mac, so the lid may have opened since
  # this poll began. Updating state also lets a quick re-close blank again.
  state=$(read_lid)
  if [ "$state" = "Yes" ]; then
    pmset displaysleepnow
  fi
}

prev=""
while true; do
  state=$(read_lid)
  if [ "$state" = "Yes" ]; then
    if [ "$mute_when_closed" = "true" ]; then
      mute_audio
    fi
    if [ "$prev" != "Yes" ]; then
      blank_display
    elif [ "$mode" = "continuous" ] && input_was_recent; then
      blank_display
    fi
  elif [ "$state" = "No" ] && [ "$mute_when_closed" = "true" ]; then
    restore_audio
  fi
  prev="$state"
  sleep 2 || exit $?
done
