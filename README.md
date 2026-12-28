# MacBook 24×7 AI Agents — never sleep, lid closed, display off

Keep a MacBook running AI agents (Claude Code, Codex, etc.) around the clock —
**with the lid closed and the screen off** — and how to undo it all.

<p align="center">
  <a href="https://x.com/cormachayden_/status/2050773588521992642?s=20">
    <img src="assets/before-vs-after-agents.png" width="480" alt="software engineers before vs after agents — laptop carried fully closed vs slightly ajar so it doesn't sleep">
  </a>
  <br>
  <em>"software engineers before vs after agents" — <a href="https://x.com/cormachayden_/status/2050773588521992642?s=20">via @cormachayden_ on X</a>. This repo is the fix for the laptop on the right.</em>
</p>

## The problem

- macOS System Settings' "never sleep" / "Prevent automatic sleeping" option only
  prevents **idle sleep while the lid is open**.
- **Closing the lid always forces sleep**, killing every running agent, SSH session,
  and background job. There is no setting in the UI to change this.
- If you block lid-close sleep the hard way (below), macOS then leaves the **screen on
  inside the closed lid** — wasted power and heat — because the display normally only
  turns off as part of full sleep.

This repo fixes all three, and everything is reversible.

## Quick install

With [Homebrew](https://brew.sh):

```sh
brew install apoorvdarshan/tap/macbook-24x7-agents
mac24x7 on
```

That's it. `mac24x7 on` asks for your password once, then: close the lid → Mac keeps
running, screen turns off. Reopen the lid (tap a key) to wake the display.

Built for Apple Silicon and Intel MacBooks on macOS 11 or newer.

```sh
mac24x7 status   # is it on, and with which options?
mac24x7 off      # back to normal macOS sleep
```

**Run `mac24x7 off` before `brew uninstall`.** Homebrew only removes the command, so
without it your Mac would keep staying awake.

After `brew upgrade`, run `mac24x7 status`. If the watcher changed, it prints the exact
command to switch to the new one with your current options.

### Options

Keyboard or mouse input, an incoming call, plugging in the charger or an app can
wake a display while the lid is closed. To turn it off again, enable the optional
keep-displays-off mode:

```sh
mac24x7 on --keep-displays-off
```

This checks every ~2 seconds while the lid is closed, and turns all connected
displays off again only if one came back on or there was recent input.

To also silence app and notification audio while the lid is closed, preserving
and restoring your previous mute state when it opens:

```sh
mac24x7 on --keep-displays-off --mute-when-closed
```

Both options use the same lightweight lid watcher; no extra background process
is installed. Run `mac24x7 on` again without an option to turn that option off.

### Without Homebrew

```sh
git clone https://github.com/apoorvdarshan/macbook-24x7-agents.git
cd macbook-24x7-agents
./install.sh     # same options as mac24x7 on
./uninstall.sh   # same as mac24x7 off
```

This builds the watcher on your Mac, which needs Apple's command line tools
(`xcode-select --install`).

## What it does (manual steps, if you'd rather run them yourself)

### 1. Never idle-sleep

```sh
sudo pmset -a sleep 0        # never sleep on AC power or battery
# or, safer if the Mac is sometimes unplugged:
sudo pmset -c sleep 0        # never sleep on charger only
```

### 2. Don't sleep when the lid closes

```sh
sudo pmset -a disablesleep 1
```

This is the key one — it's what the Settings app can't do. After this, closing the
lid does nothing to the system.

### 3. Turn the display off when the lid closes

With `disablesleep 1`, macOS no longer blanks the screen on lid close, so a tiny
Swift program does it instead: [`lidwatch`](lidwatch.swift) asks macOS to report lid
changes and runs `pmset displaysleepnow` when the lid closes. It also reads the lid
sensor itself every 2 seconds, in case a report is missed. Only the display sleeps —
agents keep running. A LaunchAgent ([template](lidwatch.plist.template)) keeps the
watcher alive and starts it at login. It uses about 16 seconds of CPU time a day
(measured on an M4 MacBook with the lid open).

By default, display blanking happens only when the lid changes from open to closed. In
`--keep-displays-off` mode, it also checks whether a display is on, and macOS's
keyboard/mouse idle timer, while the lid is closed. It runs `pmset displaysleepnow`
again only if a display is on or there was recent input. If a display stays on
after three tries, it stops until that display turns off, you use the keyboard or
mouse, or the lid closes again.

With `--mute-when-closed`, the same watcher remembers the current macOS output
mute state once, then checks every ~2 seconds that the Mac is still muted while the
lid is closed. This retries a mute that failed and re-mutes the current output if an app,
volume control, or audio-route change unmutes it. Audio enforcement works in both
display modes; `--keep-displays-off` is not required for repeated muting.
When the lid opens, the watcher restores the remembered mute state, retrying if
restoration fails. The original state survives mute failures and watcher restarts.

## Verify it's working

`mac24x7 status` checks the sleep setting and the watcher. To look yourself:

```sh
pmset -g custom                                   # sleep should be 0
pmset -g | grep SleepDisabled                     # should be 1
ioreg -r -k AppleClamshellState -d 4 | grep Clam  # Yes = lid closed
launchctl list | grep lidwatch                    # watcher running
```

Best proof: close the lid and SSH in from your phone.

## Caveats

- **Keep it plugged in.** With `sleep 0` on battery the Mac runs until the battery
  hits 0% and dies anyway.
- **Heat.** Lid-closed running blocks some venting; avoid heavy sustained loads on
  a pillow/blanket, give it airflow.
- **Manual sleep stops working.** While `disablesleep 1` is set, Apple menu → Sleep
  does nothing. Undo first if you actually want to sleep it.
- **Keep-displays-off mode is strict.** Input, calls and apps may briefly wake a
  display, but the watcher turns it off again within about 2 seconds. Open the lid or
  turn the option off when you need to use an attached display normally.
- **Mute-when-closed affects output audio.** Alarms or other software that bypasses
  the normal macOS output-mute control may behave differently.
- **Re-muting is not instant.** If something unmutes the Mac while the lid is closed,
  sound can get through until the next ~2-second check. Outputs without a mute
  control, such as many HDMI displays, cannot be muted.
- **Instant screen-off shortcut:** `Ctrl + Shift + Power (Touch ID key)` blanks the
  display immediately at any time without sleeping anything.

## Undo (manual)

```sh
sudo pmset -a disablesleep 0
sudo pmset -a sleep 1
launchctl bootout gui/$(id -u)/com.$(whoami).lidwatch
rm ~/Library/LaunchAgents/com.$(whoami).lidwatch.plist ~/bin/lidwatch
```

## Files

| File | Purpose |
|---|---|
| `mac24x7` | The command Homebrew installs: `on`, `off` and `status` |
| `install.sh` | One-shot setup: pmset changes + installs & starts the watcher |
| `uninstall.sh` | Reverts everything to macOS defaults |
| `lidwatch.swift` | Watcher: manages display blanking and optional lid-closed muting |
| `build.sh` | Builds the watcher; `install.sh` runs it when needed |
| `lidwatch.plist.template` | LaunchAgent that runs the watcher at login |
| `tests/test-lidwatch.sh` | Verifies display and mute modes against a pretend Mac |
| `tests/test-cli.sh` | Verifies `mac24x7` on, off and status with mocked macOS commands |
