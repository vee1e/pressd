<div align="center">

# pressd

**Remap Force Click on your Mac trackpad.** Turn a deep press past the second click into a middle-click, a keyboard shortcut, a clipboard screenshot, a Raycast command, or an app switch.

![pressd overview](assets/hero.png)

</div>

## What it does

Pressing harder on a Mac Force Touch trackpad opens Look Up or Quick Look by default, which either triggers by accident or sits unused. `pressd` turns that deep press into a spare button you control, globally or per app.

- **Normal clicks stay untouched.** Regular clicks, drags, and taps pass straight through with no delay. Only a stage-2 deep press triggers your action.
- **Per-app rules.** Keep one default action everywhere, then override it in specific apps: open Quick Look in Finder, jump channels in Slack, or disable Force Click in Preview.
- **Reloads on save.** Edit `~/.config/pressd/config.json` in any editor and your new mapping applies immediately with no restart.
- **Stays out of your way.** Ships as a 648 KB universal app (Apple Silicon and Intel) that uses 0% CPU while idle. You can hide the menu bar icon completely with `"show_menu_bar": false`.

## Install

Requires macOS 14 or newer and a Mac with a Force Touch trackpad (Apple Silicon or Intel).

```bash
curl -fsSL https://raw.githubusercontent.com/vee1e/pressd/main/scripts/install.sh | bash
```

The installer downloads `pressd.app` into `~/Applications/pressd.app`, creates `~/.config/pressd/config.json` if missing, starts `pressd` at login, and opens Accessibility settings. Toggle **pressd** on there and active remapping turns on automatically with no restart.

If native Look Up still pops up in some apps, turn off **System Settings > Trackpad > Point & Click > Look up & data detectors**.

## How it works

![How pressd handles a trackpad click](assets/how-it-works.png)

## Configuration

Config file: `~/.config/pressd/config.json` (override with `PRESSD_CONFIG_PATH`).

```json
{
  "enabled": true,
  "debug": false,
  "show_menu_bar": true,
  "pressure_raw_type": 29,
  "force_stage": 2,
  "swallow_force_click": true,
  "default_action": {
    "type": "middle_click"
  },
  "per_app": {
    "com.apple.finder": {
      "type": "key_combo",
      "keys": "space"
    },
    "com.tinyspeck.slackmacgap": {
      "type": "key_combo",
      "keys": "cmd+k"
    },
    "com.apple.Preview": {
      "type": "none"
    }
  }
}
```

To find any app's bundle ID for `per_app`, run:

```bash
osascript -e 'id of app "Slack"'
```

### Action types

| `type` | Fields | Behavior |
| --- | --- | --- |
| `middle_click` | *(none)* | Sends a middle mouse click at the cursor (open links in background tabs, close tabs). |
| `key_combo` | `keys` | Sends a keyboard shortcut such as `cmd+ctrl+f`, `cmd+k`, `space`, or `opt+shift+v`. Supports `cmd`, `ctrl`, `opt`, `shift`, `fn`, `capslock`, letters, digits, punctuation, arrows, and `f1` to `f20`. |
| `shell` | `command` | Runs `/bin/sh -c "<command>"` asynchronously off the input thread. |
| `app` | `bundle_id` or `name` | Focuses the app if running, or launches it if closed. |
| `fn_tap` | `delay_ms` (optional, default `30`) | Taps the Fn/Globe key (keycode `63`), useful for Fn-key dictation tools like [vox](https://github.com/vee1e/vox). |
| `media_key` | `key` (default `play`) | Posts a system media key event (`play`, `next`, `previous`, `mute`, `sound_up`, `sound_down`, `brightness_up`, `brightness_down`). Note: recent macOS versions ignore synthetic media keys for system playback routing. |
| `none` | *(none)* | Runs no action and swallows the Force Click when `swallow_force_click` is `true`. |

### Useful setups

**Full-screen screenshot straight to clipboard** (requires granting Screen Recording to `pressd.app` once):

```json
"default_action": { "type": "shell", "command": "screencapture -c" }
```

**Open Raycast Clipboard History** (or any Raycast deeplink, including background window-snapping commands):

```json
"default_action": {
  "type": "shell",
  "command": "open 'raycast://extensions/raycast/clipboard-history/clipboard-history'"
}
```

**Trigger [vox](https://github.com/vee1e/vox) hands-free dictation** (double Force Click to lock recording, Force Click again to stop and paste):

```json
"default_action": { "type": "fn_tap" }
```

### Top-level options

| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `enabled` | `bool` | `true` | Master toggle. When `false`, all mouse and pressure events pass through untouched. |
| `show_menu_bar` | `bool` | `true` | Shows or hides the menu bar icon. Set `false` to run purely in the background via `config.json`. |
| `debug` | `bool` | `false` | Logs per-event pressure stage, swallow decisions, and shell output to `~/Library/Logs/pressd.log`. |
| `force_stage` | `int` (`1` or `2`) | `2` | Minimum pressure stage needed to fire (`1` is a normal click, `2` is a Force Click). |
| `swallow_force_click` | `bool` | `true` | Consumes stage-2 pressure events, secondary mouse-down events, and mouse-up events within 400 ms so macOS does not co-fire Look Up. |
| `pressure_raw_type` | `int` (`1` to `63`) | `29` | Raw macOS `CGEventType` for pressure events. Changing it reinstalls the tap live. |
| `default_action` | `object` | `{"type": "middle_click"}` | Fallback action when the frontmost app is not listed in `per_app`. |
| `per_app` | `object` | `{}` | Map of app bundle identifiers to action objects (matched exact first, then case-insensitive). |

## How it works under the hood

`pressd` is written in Swift 5 plus a 50-line Objective-C bridge (`SafeNSEvent.m`) against public macOS frameworks only (`AppKit`, `ApplicationServices`, `Carbon`, `CoreGraphics`, `Foundation`, and `IOKit`), with zero third-party dependencies and zero private frameworks.

- **Single session event tap.** Installs a `CGEventTap` (macOS input hook) at `kCGSessionEventTap` watching left mouse events and raw pressure event type `29`.
- **Crash-safe pressure decoding.** Wrapping `[NSEvent eventWithCGEvent:]` inside an Objective-C `@try/@catch` block catches Objective-C exceptions on non-pressure gesture payloads that Swift cannot catch.
- **400 ms swallow window.** When pressure reaches `stage >= force_stage` while the finger is down, `ForceClickStateMachine` triggers the action once on a high-priority background queue and swallows trailing stage-2 and click-release events for up to 400 ms so apps do not react to the press.
- **Loop prevention.** Every synthetic mouse or keyboard event posted by `pressd` is tagged in `eventSourceUserData`, so the tap always passes its own output straight through.
- **Automatic permission upgrade.** Without Accessibility trust, `pressd` starts in listen-only mode and checks `AXIsProcessTrusted()` every 3 seconds, upgrading to active interception as soon as permission is granted.
- **Atomic hot reload.** Watches both `~/.config/pressd/config.json` and its parent directory with `DispatchSource` (macOS kernel file watcher) so atomic editor saves reload cleanly. Broken JSON is logged and ignored while keeping the last valid config active.

## Build from source

Requires macOS 14+ and Xcode Command Line Tools (`swiftc`, `clang`, `lipo`).

```bash
git clone https://github.com/vee1e/pressd.git
cd pressd
make test      # run unit tests
make           # build universal (arm64 + x86_64) build/pressd.app
make install   # install ~/Applications/pressd.app and start LaunchAgent
```

To keep macOS Accessibility permissions valid across rebuilds without re-adding `pressd.app` each time, sign with your own certificate in Keychain:

```bash
PRESSD_SIGN_IDENTITY="Your Signing Certificate" ./scripts/build.sh
```

## Troubleshooting and uninstall

- **Logs:** `tail -f ~/Library/Logs/pressd.log` (enable `"debug": true` in `config.json` to inspect live trackpad pressure stages).
- **Restart background agent:** `launchctl kickstart -k "gui/$(id -u)/com.local.pressd"`
- **Input Monitoring:** If the log reports that `CGEventTap` creation failed even with Accessibility enabled, add `~/Applications/pressd.app` under **System Settings > Privacy & Security > Input Monitoring** and restart the agent.
- **Uninstall:** Run `./scripts/uninstall.sh` to stop and remove the LaunchAgent (keeps `~/Applications/pressd.app`, `~/.config/pressd/config.json`, and logs until you remove them).

## License

[MIT](LICENSE)
