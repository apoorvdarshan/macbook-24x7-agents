<img src="docs/icon.png" width="96" align="right" alt="Mac24x7 icon: a laptop almost shut, with two eyes awake inside">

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

**Mac24x7** fixes all three, as an app or a command, and everything is reversible. It can
also turn the screens black with the lid open.

## Install

### The app

**[Download Mac24x7](https://github.com/apoorvdarshan/macbook-24x7-agents/releases/latest/download/Mac24x7.dmg)**
(macOS 13 or newer, Apple Silicon and Intel), or with [Homebrew](https://brew.sh):

```sh
brew install --cask apoorvdarshan/tap/mac24x7
```

<p align="center">
  <picture>
    <source srcset="docs/app-dark.webp" media="(prefers-color-scheme: dark)">
    <img src="docs/app-light.webp" width="400" alt="The Mac24x7 window with a switch for each option">
  </picture>
</p>

Turn on the lid, the power button, or both. More at
[mac24x7.apoorvdarshan.com](https://mac24x7.apoorvdarshan.com/).

### Only the command

This also runs on macOS 11 and 12, and over SSH:

```sh
brew install apoorvdarshan/tap/macbook-24x7-agents
mac24x7 on
```

`mac24x7 on` asks for your password once, then: close the lid → Mac keeps running,
screen turns off. Reopen the lid (tap a key) to wake the display.

```sh
mac24x7 status   # is it on, and with which options?
mac24x7 off      # back to normal macOS sleep
```

The app and the command control the same thing. The app includes the command.

**Turn it off before you uninstall**, in the app or with `mac24x7 off`. Otherwise your
Mac would keep staying awake.

The app updates its watcher when you open it. With only the command, run
`mac24x7 status` after `brew upgrade`: if the watcher changed, it prints the exact
command to switch to the new one with your current options.

### Options

| Option for `mac24x7 on` | What it does |
|---|---|
| `--keep-displays-off` | Turns displays off again within about 2 seconds if input, a call, the charger or an app wakes one while the lid is closed |
| `--mute-when-closed` | Mutes while the lid is closed, then restores your sound |
| `--power-button` | Tap the power button to turn everything black, and again to come back |
| `--only-power-button` | The same, but closing the lid sleeps the Mac as usual |
| `--ignore-input` | Ignores typing and clicks while it is black (needs a permission) |
| `--menu-bar` | Shows an icon in the menu bar |

Combine them as you like. Run `mac24x7 on` again without an option to turn it off.

### Without Homebrew

```sh
git clone https://github.com/apoorvdarshan/macbook-24x7-agents.git
cd macbook-24x7-agents
./install.sh     # same options as mac24x7 on
./uninstall.sh   # same as mac24x7 off
```

This builds the watcher on your Mac, which needs Apple's command line tools
(`xcode-select --install`). `./build-app.sh` builds the app.

## Everything black, with the lid open

With `--power-button`, one tap turns the screens and the keyboard light off and mutes
the sound. Agents keep working: the displays are still on, so screenshots and remote
desktops show the real picture. Another tap brings your brightness, keyboard light and
sound back as they were.

You can't get stuck. Any of these also brings everything back:

- <kbd>Control</kbd> <kbd>Option</kbd> <kbd>Command</kbd> <kbd>B</kbd>
- closing the lid and opening it again
- `mac24x7 dark off`, for example over SSH from your phone (`mac24x7 dark` turns it black)
- restarting; holding the power button still forces the Mac off

While this is on, a tap no longer locks the screen; **Lock Screen** in the Apple menu
still does. Touch ID works as before, but rest your finger on it instead of pressing it.

`--ignore-input` also ignores the keyboard, mouse and trackpad while it is black. Clicks
and typing from agents still get through. macOS has to allow this once, in System
Settings > Privacy & Security. Up to macOS 27.2, turn it on under **Accessibility**.
Since macOS 27.3, open **System & App Protection Override**, click **+** and choose
Mac24x7Helper (or `lidwatch` if you use only the command). Nothing else here needs it.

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

### 4. Turn everything black with the lid open

With `--power-button`, the watcher looks out for a tap of the power button
([`blackout.swift`](blackout.swift)). With the permission for `--ignore-input` it gets
the button's own event. Without it, it checks the counter that the button's driver keeps
on Apple Silicon. An Intel Mac, or the Touch ID button of a Magic Keyboard, needs the
permission, and neither has been tested; the keyboard shortcut works everywhere.

A tap normally locks the screen, except while an app waits for a fingerprint, so the
watcher tells macOS it is doing that. macOS forgets this a minute after the watcher stops.

To go dark, it sets every display to show black, turns the built-in brightness and the
keyboard light to zero, and on Apple Silicon asks external monitors to dim their
backlight (DDC/CI). It saves the original levels first, so they come back even after a
crash.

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
- **Some monitors keep their backlight on.** They still show black, but adapters, docks,
  Intel Macs and some monitors don't let the Mac change their brightness.
- **Instant screen-off shortcut:** `Ctrl + Shift + Power (Touch ID key)` blanks the
  display immediately at any time without sleeping anything. Not while `--power-button`
  is on.

## Undo (manual)

```sh
sudo pmset -a disablesleep 0
sudo pmset -a sleep 1
launchctl bootout gui/$(id -u)/com.$(whoami).lidwatch
rm -f ~/Library/LaunchAgents/com.$(whoami).lidwatch.plist ~/bin/lidwatch
```

## Files

| File | Purpose |
|---|---|
| `mac24x7` | The command: `on`, `off`, `status` and `dark` |
| `app/Mac24x7App.swift` | The app: a window for the command's options |
| `install.sh`, `uninstall.sh` | Set everything up, and revert it |
| `sleep-settings.sh` | The `pmset` changes, only when needed |
| `lidwatch.swift` | Watcher: display blanking and muting while the lid is closed |
| `blackout.swift` | Watcher: turning everything black with the lid open |
| `menubar.swift` | Watcher: the optional menu bar icon |
| `settings.swift` | The options, shared by the app and the menu bar icon |
| `lidwatch.plist.template` | LaunchAgent that runs the watcher at login |
| `build.sh`, `build-app.sh`, `package.sh` | Build the watcher, the app and the release files |
| `tests/` | Tests against a pretend Mac and mocked macOS commands |
| `docs/` | The website |
