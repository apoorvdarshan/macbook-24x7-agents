#!/bin/sh
# Sets up 24x7 no-sleep mode for running AI agents with the lid closed.
set -e
cd "$(dirname "$0")"

# Name the commands the user actually typed: mac24x7 or these scripts.
if [ -n "${MAC24X7:-}" ]; then
    ON_COMMAND="mac24x7 on"
    OFF_COMMAND="mac24x7 off"
else
    ON_COMMAND="$0"
    OFF_COMMAND="./uninstall.sh"
fi

usage() {
    echo "Usage: $ON_COMMAND [--keep-displays-off] [--mute-when-closed]"
    echo "  --keep-displays-off  Turn displays off again if anything wakes them while the lid is closed."
    echo "  --mute-when-closed    Mute audio while closed and restore its previous state when opened."
}

MODE="transition"
MUTE_WHEN_CLOSED="false"
for arg in "$@"; do
    case "$arg" in
        --keep-displays-off)
            MODE="continuous"
            ;;
        --mute-when-closed)
            MUTE_WHEN_CLOSED="true"
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            usage >&2
            exit 64
            ;;
    esac
done

# Releases include the watcher; a clone builds it. Do this before changing
# anything, so a failed build leaves the Mac as it was.
if [ ! -x lidwatch ] || [ lidwatch.swift -nt lidwatch ]; then
    echo "==> Building the lid watcher..."
    ./build.sh
fi

AUDIO_STATE_DIR="$HOME/Library/Application Support/macbook-24x7-agents"
AUDIO_STATE_FILE="$AUDIO_STATE_DIR/audio-mute-state"
if [ "$MUTE_WHEN_CLOSED" = "false" ] && [ -f "$AUDIO_STATE_FILE" ]; then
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

# Create these first: a new macOS account may not have LaunchAgents yet, and
# failing later would leave sleep disabled with no watcher running.
mkdir -p "$HOME/bin" "$HOME/Library/LaunchAgents"

echo "==> Disabling sleep (needs sudo)..."
sudo pmset -a sleep 0
sudo pmset -a disablesleep 1

echo "==> Installing lid watcher (turns display off on lid close)..."
# Swap the file instead of overwriting it: macOS kills a program whose signed
# file changes underneath it.
cp lidwatch "$HOME/bin/lidwatch.new"
mv -f "$HOME/bin/lidwatch.new" "$HOME/bin/lidwatch"

LABEL="com.$(whoami).lidwatch"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
sed "s|__HOME__|$HOME|g; s|__USER__|$(whoami)|g; s|__MODE__|$MODE|g; s|__MUTE_WHEN_CLOSED__|$MUTE_WHEN_CLOSED|g" lidwatch.plist.template > "$PLIST"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
# launchd can refuse a new watcher until the old one has fully exited.
ATTEMPT=1
until ERROR=$(launchctl bootstrap "gui/$(id -u)" "$PLIST" 2>&1); do
    if [ "$ATTEMPT" -ge 15 ]; then
        echo "$ERROR" >&2
        echo "The lid watcher did not start. Run this again, or undo with: $OFF_COMMAND" >&2
        exit 1
    fi
    ATTEMPT=$((ATTEMPT + 1))
    sleep 1
done

# Version 1.0.0 used a shell script as the watcher.
rm -f "$HOME/bin/lid-display-off.sh"

echo "==> Done. Close the lid: the Mac stays awake and the screen turns off."
if [ "$MODE" = "continuous" ]; then
    echo "    Keep-displays-off mode is enabled; nothing can keep a display awake while the lid is closed."
fi
if [ "$MUTE_WHEN_CLOSED" = "true" ]; then
    echo "    Mute-when-closed mode is enabled; previous mute state returns when the lid opens."
fi
echo "    Keep it plugged in. Revert anytime with $OFF_COMMAND"
