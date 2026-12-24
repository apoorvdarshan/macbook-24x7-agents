#!/bin/sh
# Reverts everything install.sh did, back to macOS defaults.
set -e

echo "==> Restoring default sleep behavior (needs sudo)..."
sudo pmset -a disablesleep 0
sudo pmset -a sleep 1

echo "==> Removing lid watcher..."
LABEL="com.$(whoami).lidwatch"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist" "$HOME/bin/lidwatch" \
    "$HOME/bin/lid-display-off.sh" # the watcher in version 1.0.0

AUDIO_STATE_DIR="$HOME/Library/Application Support/macbook-24x7-agents"
AUDIO_STATE_FILE="$AUDIO_STATE_DIR/audio-mute-state"
if [ -f "$AUDIO_STATE_FILE" ]; then
    read -r PREVIOUS_MUTE < "$AUDIO_STATE_FILE" || PREVIOUS_MUTE=""
    case "$PREVIOUS_MUTE" in
        true)
            osascript -e 'set volume with output muted'
            ;;
        false)
            osascript -e 'set volume without output muted'
            ;;
    esac
    rm -f "$AUDIO_STATE_FILE"
    rmdir "$AUDIO_STATE_DIR" 2>/dev/null || true
fi

echo "==> Done. Lid close sleeps the Mac again."
