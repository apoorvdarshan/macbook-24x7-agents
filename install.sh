#!/bin/sh
# Sets up 24x7 no-sleep mode for running AI agents with the lid closed.
set -e
cd "$(dirname "$0")"

# Name the commands the user actually typed: mac24x7 or these scripts.
if [ -n "${MAC24X7:-}" ]; then
    ON_COMMAND="mac24x7 on"
    OFF_COMMAND="mac24x7 off"
    STATUS_COMMAND="mac24x7 status"
else
    ON_COMMAND="$0"
    OFF_COMMAND="./uninstall.sh"
    STATUS_COMMAND="./mac24x7 status"
fi

usage() {
    echo "Usage: $ON_COMMAND [--keep-displays-off] [--mute-when-closed] [--power-button [--ignore-input]] [--menu-bar]"
    echo "       $ON_COMMAND --only-power-button [--ignore-input] [--menu-bar]"
    echo "  --keep-displays-off  Turn displays off again if anything wakes them while the lid is closed."
    echo "  --mute-when-closed   Mute audio while closed and restore its previous state when opened."
    echo "  --power-button       Tap the power button to turn everything black; tap again to come back."
    echo "  --only-power-button  The same, but closing the lid sleeps the Mac as usual."
    echo "  --ignore-input       Ignore typing and clicks while black. Needs a permission."
    echo "  --menu-bar           Show an icon in the menu bar."
}

LID="true"
MODE="transition"
MUTE_WHEN_CLOSED="false"
POWER_BUTTON="false"
IGNORE_INPUT="false"
MENU_BAR="false"
for arg in "$@"; do
    case "$arg" in
        --keep-displays-off)
            MODE="continuous"
            ;;
        --mute-when-closed)
            MUTE_WHEN_CLOSED="true"
            ;;
        --power-button)
            POWER_BUTTON="true"
            ;;
        --only-power-button)
            POWER_BUTTON="true"
            LID="false"
            ;;
        --ignore-input)
            IGNORE_INPUT="true"
            ;;
        --menu-bar)
            MENU_BAR="true"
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

if [ "$LID" = "false" ] && [ "$MODE $MUTE_WHEN_CLOSED" != "transition false" ]; then
    echo "--only-power-button leaves the closed lid to macOS, so it can't be combined with lid options." >&2
    exit 64
fi

if [ "$IGNORE_INPUT $POWER_BUTTON" = "true false" ]; then
    echo "--ignore-input is for --power-button or --only-power-button." >&2
    exit 64
fi

# The app brings its own watcher; a clone builds it. Do this before changing
# anything, so a failed build leaves the Mac as it was.
if [ -z "${WATCHER:-}" ] && [ -n "$(find . -maxdepth 1 -name '*.swift' -newer lidwatch 2>&1)" ]; then
    echo "==> Building the lid watcher..."
    ./build.sh
fi

AUDIO_STATE_DIR="$HOME/Library/Application Support/macbook-24x7-agents"
AUDIO_STATE_FILE="$AUDIO_STATE_DIR/audio-mute-state"
if [ "$MUTE_WHEN_CLOSED $POWER_BUTTON" = "false false" ] && [ -f "$AUDIO_STATE_FILE" ]; then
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
mkdir -p "$HOME/Library/LaunchAgents"

./sleep-settings.sh "$([ "$LID" = "true" ] && echo awake || echo normal)"

echo "==> Installing the watcher..."
if [ -z "${WATCHER:-}" ]; then
    WATCHER="$HOME/bin/lidwatch"
    mkdir -p "$HOME/bin"
    # Swap the file instead of overwriting it: macOS kills a program whose signed
    # file changes underneath it.
    cp lidwatch "$WATCHER.new"
    mv -f "$WATCHER.new" "$WATCHER"
fi

LABEL="com.$(whoami).lidwatch"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
sed "s|__WATCHER__|$WATCHER|g; s|__USER__|$(whoami)|g; s|__LID__|$LID|g; s|__MODE__|$MODE|g
s|__MUTE_WHEN_CLOSED__|$MUTE_WHEN_CLOSED|g; s|__POWER_BUTTON__|$POWER_BUTTON|g
s|__IGNORE_INPUT__|$IGNORE_INPUT|g; s|__MENU_BAR__|$MENU_BAR|g
s|__VERSION__|$(./mac24x7 --version | cut -d ' ' -f 2)|g" lidwatch.plist.template > "$PLIST"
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

# Version 1.0.0 used a shell script as the watcher. The app has its own.
rm -f "$HOME/bin/lid-display-off.sh"
if [ "$WATCHER" != "$HOME/bin/lidwatch" ]; then
    rm -f "$HOME/bin/lidwatch"
fi

if [ "$LID" = "true" ]; then
    echo "==> Done. Close the lid: the Mac stays awake and the screen turns off."
else
    echo "==> Done."
fi
if [ "$MODE" = "continuous" ]; then
    echo "    Keep-displays-off mode is enabled; nothing can keep a display awake while the lid is closed."
fi
if [ "$MUTE_WHEN_CLOSED" = "true" ]; then
    echo "    Mute-when-closed mode is enabled; previous mute state returns when the lid opens."
fi
if [ "$POWER_BUTTON" = "true" ]; then
    echo "    Tap the power button, or press Control-Option-Command-B, to turn everything black and back."
fi
if [ "$IGNORE_INPUT" = "true" ]; then
    echo "    Typing and clicks are ignored once you allow it. For the steps, run: $STATUS_COMMAND"
fi
echo "    Keep it plugged in. Revert anytime with $OFF_COMMAND"
