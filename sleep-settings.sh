#!/bin/sh
# Keeps the Mac awake, or goes back to normal sleep. Asks for a password only
# if something has to change. With --check, it only tells: exits 1 if so.
set -e

DISABLED=$(pmset -g | awk '$1 == "SleepDisabled" { print $2 }')
case "${1:-}" in
    awake)
        # Every power source must be set to never sleep.
        if [ "$DISABLED" = 1 ] && ! pmset -g custom | awk '$1 == "sleep" && $2 != 0 { found = 1 } END { exit !found }'; then
            exit 0
        fi
        if [ "${2:-}" = "--check" ]; then exit 1; fi
        echo "==> Disabling sleep (needs sudo)..."
        sudo pmset -a sleep 0
        sudo pmset -a disablesleep 1
        ;;
    normal)
        if [ "$DISABLED" != 1 ]; then exit 0; fi
        if [ "${2:-}" = "--check" ]; then exit 1; fi
        echo "==> Restoring default sleep behavior (needs sudo)..."
        sudo pmset -a disablesleep 0
        sudo pmset -a sleep 1
        ;;
    *)
        echo "Usage: $0 awake|normal [--check]" >&2
        exit 64
        ;;
esac
