#!/bin/sh
# Reverts everything install.sh did, back to macOS defaults.
set -e

echo "==> Restoring default sleep behavior (needs sudo)..."
sudo pmset -a disablesleep 0
sudo pmset -a sleep 1

echo "==> Removing lid watcher..."
LABEL="com.$(whoami).lidwatch"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist" "$HOME/bin/lid-display-off.sh"

echo "==> Done. Lid close sleeps the Mac again."
