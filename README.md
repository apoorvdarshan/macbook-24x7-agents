# MacBook 24×7 AI Agents

Close your MacBook and let Claude Code, Codex, or a long-running shell job keep
working. The installer disables system sleep. A small watcher turns off the
displays within about two seconds of lid closure.

**Use this on a plugged-in MacBook with room for airflow.** Sleep stays disabled
on battery too, even when you choose Apple menu → Sleep. [Uninstall](#uninstall)
before carrying a running Mac in a bag.

## Quick start

Run these commands in Terminal as your usual macOS user. The installer asks
for `sudo` to change system-wide power settings. Save the `pmset -g custom`
output if you want to restore your exact idle timers later.

```sh
git clone https://github.com/apoorvdarshan/macbook-24x7-agents.git
cd macbook-24x7-agents
pmset -g custom
mkdir -p "$HOME/Library/LaunchAgents"
./install.sh
```

Start your job as usual, then close the lid. To wake the display, open the lid
and tap a key. The watcher starts at login; you’re responsible for starting
or restarting your jobs.

<p align="center">
  <a href="https://x.com/cormachayden_/status/2050773588521992642?s=20">
    <img src="assets/before-vs-after-agents.png" width="480" alt="software engineers before vs after agents — laptop carried fully closed vs slightly ajar so it doesn't sleep">
  </a>
  <br>
  <em>"software engineers before vs after agents" — <a href="https://x.com/cormachayden_/status/2050773588521992642?s=20">via @cormachayden_ on X</a>. This repo is the fix for the laptop on the right.</em>
</p>

## Choose what happens with the lid closed

Run one command from the cloned directory. Each run replaces the previous
options and reloads the same watcher.

| Install command | Displays | Output audio |
|---|---|---|
| `./install.sh` | Turn off once on close | Unchanged |
| `./install.sh --keep-displays-off` | Turn off again after keyboard or mouse input | Unchanged |
| `./install.sh --mute-when-closed` | Turn off once on close | Mute until reopened |
| `./install.sh --keep-displays-off --mute-when-closed` | Turn off again after input | Mute until reopened |

**Using an external monitor?** All connected displays go dark on close. Stick
with the default if you want to wake a monitor with your keyboard and keep
using it. With `--keep-displays-off`, it may light up briefly before the next
check turns it off again.

**Need silence?** Muting runs about every two seconds. Sound can slip through
before the next check, and alarms or apps that bypass macOS output mute may
still be audible.

## Verify it’s working

```sh
pmset -g custom                 # Look for sleep 0 on AC and battery
pmset -g | grep SleepDisabled   # Expect 1
launchctl list | grep lidwatch  # Look for a PID in the first column
```

If you already use SSH, close the lid, wait a few seconds, then connect from
another device and run this on the MacBook:

```sh
ioreg -r -k AppleClamshellState -d 4 | grep AppleClamshellState
```

`"AppleClamshellState" = Yes` means the Mac is responding with its lid closed.

## Uninstall

From the cloned directory, run:

```sh
./uninstall.sh
```

This removes the watcher, restores any saved output mute state, and enables
system sleep again. **It sets the idle sleep timer to one minute on both AC
and battery.** If your original timers differed, use the values you saved
before installation to restore them separately.

## How it works

The macOS idle sleep setting alone can still let the Mac sleep when you close
the lid. Disabling system sleep can leave the screen lit inside the closed
MacBook. This setup handles the two behaviors separately:

1. [The installer](install.sh) sets `sleep 0` and `disablesleep 1` for all
   power sources. These settings persist even when the watcher isn’t running.
2. A per-user [LaunchAgent](lidwatch.plist.template) starts
   [the watcher](lid-display-off.sh) at login and keeps it running. It polls
   `AppleClamshellState` via `ioreg` every two seconds and calls
   `pmset displaysleepnow` when it first sees a closed lid.
3. With `--keep-displays-off`, the watcher checks `HIDIdleTime` while closed.
   It repeats the display command only if input occurred in the last three
   seconds.
4. With `--mute-when-closed`, it saves the previous mute state once, then
   reapplies mute on each closed-lid check, including after audio output
   changes. The saved state survives watcher restarts. The watcher retries
   failed mute and restore commands and clears the saved state after a
   successful restore on reopening.

<details>
<summary>Manual power settings and recovery</summary>

To apply just the system-wide power changes:

```sh
sudo pmset -a sleep 0
sudo pmset -a disablesleep 1
```

For a charger-only **idle timer** change, use `sudo pmset -c sleep 0` in
place of the first command. The second command still disables system sleep
on battery. Neither command installs the display watcher.

To turn off the displays immediately, run `pmset displaysleepnow` or use
Control + Shift + Power on supported keyboards.

If the [uninstaller](uninstall.sh) is unavailable, reopen the lid and let the
watcher restore audio before removing it:

```sh
sudo pmset -a disablesleep 0
sudo pmset -a sleep 1
launchctl bootout "gui/$(id -u)/com.$(whoami).lidwatch"
rm -f "$HOME/Library/LaunchAgents/com.$(whoami).lidwatch.plist" "$HOME/bin/lid-display-off.sh"
```

These manual commands leave any pending mute state file in place. Prefer
the uninstaller if you enabled muting.

</details>

The [watcher tests](tests/test-lid-display-off.sh) use mocked macOS commands
to check display and audio behavior.

[MIT License](LICENSE) · © 2026 Apoorv Darshan
