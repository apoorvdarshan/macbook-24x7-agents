#!/bin/sh
# Sets up 24x7 no-sleep mode for running AI agents with the lid closed.
set -e
cd "$(dirname "$0")"

echo "==> Disabling sleep (needs sudo)..."
sudo pmset -a sleep 0
sudo pmset -a disablesleep 1

echo "==> Installing lid watcher (turns display off on lid close)..."
mkdir -p "$HOME/bin"
cp lid-display-off.sh "$HOME/bin/lid-display-off.sh"
chmod +x "$HOME/bin/lid-display-off.sh"

LABEL="com.$(whoami).lidwatch"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
sed "s|__HOME__|$HOME|g; s|__USER__|$(whoami)|g" lidwatch.plist.template > "$PLIST"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"

echo "==> Done. Close the lid: the Mac stays awake and the screen turns off in ~2s."
echo "    Keep it plugged in. Revert anytime with ./uninstall.sh"
