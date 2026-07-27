#!/bin/sh
# Sets up 24x7 no-sleep mode for running AI agents with the lid closed.
set -e
cd "$(dirname "$0")"

usage() {
    echo "Usage: $0 [--keep-displays-off]"
    echo "  --keep-displays-off  Re-blank all displays every ~2s while the lid is closed."
}

MODE="transition"
case "$#" in
    0)
        ;;
    1)
        case "$1" in
            --keep-displays-off)
                MODE="continuous"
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
        ;;
    *)
        usage >&2
        exit 64
        ;;
esac

echo "==> Disabling sleep (needs sudo)..."
sudo pmset -a sleep 0
sudo pmset -a disablesleep 1

echo "==> Installing lid watcher (turns display off on lid close)..."
mkdir -p "$HOME/bin"
cp lid-display-off.sh "$HOME/bin/lid-display-off.sh"
chmod +x "$HOME/bin/lid-display-off.sh"

LABEL="com.$(whoami).lidwatch"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
sed "s|__HOME__|$HOME|g; s|__USER__|$(whoami)|g; s|__MODE__|$MODE|g" lidwatch.plist.template > "$PLIST"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"

echo "==> Done. Close the lid: the Mac stays awake and the screen turns off in ~2s."
if [ "$MODE" = "continuous" ]; then
    echo "    Keep-displays-off mode is enabled; input cannot keep a display awake while the lid is closed."
fi
echo "    Keep it plugged in. Revert anytime with ./uninstall.sh"
