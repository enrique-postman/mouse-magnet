# mouse-magnet (`gesturebtn`)

A small macOS background program that listens for the **gesture (thumb) button** on a
Logitech MX Master 3S and runs an action when it's pressed. It doesn't use Logi
Options+ and has no third-party dependencies: Swift, IOKit and CoreGraphics only. It
makes no network calls.

The full design is in [mx-master-gesture-button-plan.md](mx-master-gesture-button-plan.md).

## How it works

The gesture button isn't reported to macOS as a mouse button. The mouse also exposes
a vendor HID interface that speaks Logitech's **HID++ 2.0** protocol. `gesturebtn`:

1. finds that interface (over a Logi Bolt receiver or Bluetooth LE),
2. looks up feature **0x1B04** (Reprogrammable Controls v4) on the mouse,
3. *diverts* control **0x00C3** (the gesture button), so the mouse reports its
   presses to software,
4. turns those reports into press/release (or swipe) events and runs your actions,
5. diverts it again whenever the mouse may have forgotten. A divert is temporary and
   resets on reconnects, power cycles and similar events.

The cursor and all other buttons keep working: the interface is opened
non-exclusively, and only 0x00C3 is touched.

## Quick start

Needs macOS 14+ and the Xcode Command Line Tools (`xcode-select --install`). Xcode
itself isn't needed.

```bash
make test
```

```bash
make build
```

```bash
.build/debug/gesturebtn probe
```

```bash
.build/debug/gesturebtn monitor
```

`probe` should end with `OK: found a divertable gesture button (CID 0x00C3)`.
`monitor` prints `pressed 0x00C3` / `released 0x00C3` as you click. Ctrl-C restores
the button.

To run actions:

```bash
mkdir -p ~/.config/gesturebtn && cp support/config.example.json ~/.config/gesturebtn/config.json
```

```bash
.build/debug/gesturebtn run --verbose
```

To install it as a LaunchAgent so it runs at login, run `make install`. `make uninstall`
removes it.

> **Why `scripts/swift.sh` / `make` instead of plain `swift build`?** On this Mac the
> Command Line Tools contain leftover `PackageDescription.swiftmodule/*.private.swiftinterface`
> files from a 2024 install. They shadow the current manifest API, so *every* Swift
> package fails with "Undefined symbols … `Package.__allocating_init`". The wrapper
> points SwiftPM at a cleaned copy (in `.build/swiftpm-libs`) and adds the paths
> `swift test` needs to find the CLT's Testing framework. To fix the toolchain itself,
> delete those files, or reinstall the Command Line Tools:
> `sudo rm /Library/Developer/CommandLineTools/usr/lib/swift/pm/{ManifestAPI/PackageDescription,PluginAPI/PackagePlugin}.swiftmodule/*.private.swiftinterface`

## Settings app

**Mouse Magnet** is a small SwiftUI window for editing the config file described
[below](#config). `make install` puts it in `~/Applications`. To try it without installing:

```bash
make app && open ".build/Mouse Magnet.app"
```

It edits the fields the config file already has and nothing else. Saving writes the file
and tells the background agent to reload it. It accepts and rejects the same values as
`gesturebtn`. `_` comments and unchanged values are kept, but the file is reformatted, with
keys in alphabetical order. If the file has an error, the app shows it and leaves the file
alone. To edit another file, add `--args --config PATH` to the `open` command (the agent
isn't reloaded then).

## Commands

| Command | What it does |
|---|---|
| `gesturebtn list [--all]` | Lists Logitech HID++ interfaces (`--all`: every Logitech HID interface) |
| `gesturebtn probe` | Finds the mouse; prints HID++ version, feature indices, the full control table and the gesture button's state. Read-only. |
| `gesturebtn monitor [--raw] [--gestures]` | Diverts the button and prints presses and releases. `--gestures` also classifies hold-and-swipe. Ctrl-C restores the button. |
| `gesturebtn run [--config PATH]` | The daemon: keeps the button diverted and runs the configured actions |
| `gesturebtn restore` | Undiverts the gesture button and exits |
| `gesturebtn check-permissions [--request]` | Reports Input Monitoring and Accessibility; `--request` shows the macOS prompts |
| `gesturebtn check-config [--config PATH]` | Validates a config file and prints what it will do |

`-v` / `--verbose` turns on debug logging, with every HID++ report in hex.

While `run` is running, **SIGHUP** reloads the config (an invalid config is rejected
and the old one kept). **SIGINT/SIGTERM** restore the button and exit.

## Config

`~/.config/gesturebtn/config.json` (or `--config PATH`). Without a config file, `run`
only logs presses. Unknown fields are errors (so typos don't fail silently), except
fields starting with `_`, which are comments.

```json
{
  "gestureButton": {
    "onPress":   { "type": "openApp", "name": "Mission Control" },
    "onRelease": null
  },
  "gestures": {
    "enabled": false,
    "threshold": 50,
    "tap":   { "type": "openApp", "name": "Mission Control" },
    "up":    { "type": "keystroke", "key": "up",    "modifiers": ["ctrl"] },
    "down":  { "type": "keystroke", "key": "down",  "modifiers": ["ctrl"] },
    "left":  { "type": "keystroke", "key": "left",  "modifiers": ["ctrl"] },
    "right": { "type": "keystroke", "key": "right", "modifiers": ["ctrl"] }
  },
  "watchdogSeconds": 120,
  "logLevel": "info"
}
```

**Action types**

| `type` | Fields | Runs | Permission |
|---|---|---|---|
| `shell` | `command` | `/bin/zsh -lc <command>`, detached; output goes to the log | none |
| `openApp` | `name` *or* `bundleID` | `open -a <name>` / `open -b <bundleID>` | none |
| `keystroke` | `key`, `modifiers` (`cmd`, `ctrl`, `opt`, `shift`, `fn`) | a synthetic key press | Accessibility |

Key names: `a`–`z`, `0`–`9`, `space`, `return`, `tab`, `escape`, `delete`,
`forwarddelete`, `up`/`down`/`left`/`right`, `home`, `end`, `pageup`, `pagedown`,
`f1`–`f20`, punctuation (`minus`, `equal`, `comma`, `period`, `slash`, …) and keypad keys
(`keypad0`, `keypadenter`, …). Matching ignores case, spaces and underscores. The same
action triggered twice within 150 ms runs once.

**Gestures.** With `gestures.enabled`, the button is diverted with *rawXY*. While you
hold it, the mouse sends movement to `gesturebtn` instead of moving the cursor (so the
**cursor holds still while the button is held**, as expected). On release, a total
movement below `threshold` is a `tap`; otherwise the dominant direction wins.
`gestureButton` actions are ignored in this mode.

**`watchdogSeconds`.** Every N seconds, one request checks the divert is still in place
(0 turns this off; minimum 10).

## Permissions

- **Input Monitoring:** not needed in testing on this Mac. The vendor HID++ interface
  opened without it. If macOS refuses to open the interface (`kIOReturnNotPermitted`),
  `gesturebtn` says so and retries every 15 s. Grant it under System Settings → Privacy
  & Security → Input Monitoring.
- **Accessibility:** only for `keystroke` actions. Grant it under System Settings →
  Privacy & Security → Accessibility.
- Grants belong to whatever runs `gesturebtn`: your terminal app when you run it by
  hand, `~/.local/bin/gesturebtn` itself under the LaunchAgent. The installer signs the
  binary ad hoc with a fixed identifier (`com.local.gesturebtn`). macOS may still ask
  again after a rebuild; if so, remove and re-add the binary in System Settings.
- A device-management (MDM) profile can block these permissions. If it does,
  `gesturebtn` can't work, and there's nothing it can do about it.

## Run at login

`make install` (= `scripts/install.sh`) does the following:

1. builds a release binary,
2. installs it to `~/.local/bin/gesturebtn` and signs it ad hoc,
3. copies the example config, if you have no config yet,
4. installs the settings app to `~/Applications/Mouse Magnet.app`,
5. installs `~/Library/LaunchAgents/com.local.gesturebtn.plist`,
6. starts it with `launchctl bootstrap`.

| | |
|---|---|
| Log | `~/Library/Logs/gesturebtn.log`, or `log stream --predicate 'subsystem == "com.local.gesturebtn"'` |
| Reload config | `launchctl kill HUP gui/$(id -u)/com.local.gesturebtn` |
| Remove | `make uninstall` (stops it, restores the button, removes the binary, app and plist; keeps config and log) |

## Staying diverted

These events trigger a re-divert (debounced, then about 0.8 s later):

- the HID++ interface appears (receiver plugged in, Bluetooth reconnect) or disappears,
- the Bolt receiver reports the mouse's link coming up (HID++ 1.0 notification 0x41;
  `gesturebtn` turns on the receiver's "wireless notifications" flag, `0x000100`, to
  get these, and never sets "software present"),
- the mouse sends a Wireless Device Status (0x1D4B) event,
- the Mac wakes from sleep,
- the watchdog finds the divert gone, or the mouse reachable again.

If the program dies without restoring the button, the button just does nothing until
the mouse reconnects. That's harmless.

## Verified on hardware

Checked 2026-12-17 on macOS 26.6.2 (Apple Silicon) with an **MX Master 3S for
Business** (HID++ 4.5) on a **Logi Bolt receiver** (PID 0xC548), slot 2. This Mac has
four Bolt receivers; `gesturebtn` probes them all and uses the first one with a
divertable 0x00C3.

| Plan item | Finding |
|---|---|
| Report ID in IOKit buffers (§5.2) | Input reports **include** the report ID as byte 0. `IOHIDDeviceSetReport` with the report ID in the buffer works. |
| Long reports through Bolt | Work for the mouse and the receiver. A long ping to the receiver (0xFF) gets HID++ 1.0 error 0x01 (invalid sub-ID), which is how receivers are recognized. |
| Input Monitoring (§3) | `IOHIDCheckAccess` reported "unknown", yet `IOHIDDeviceOpen` succeeded: not required for this vendor-page interface. |
| Feature indices | 0x1B04 @ 0x09, 0x1D4B @ 0x04 (so **0x1D4B exists** on the 3S), 0x0005 @ 0x03. Looked up at runtime, never hard-coded. |
| Control 0x00C3 | flags1 0x31 (divertable, reprogrammable), flags2 0x05 (**rawXY-capable**). 8 controls: 0x50, 0x51, 0x52, 0x53, 0x56, 0xC3, 0xC4, 0xD7. |
| `setCidReporting` | Echoes the request. 0x23 → readback 0x01 (diverted); 0x33 → readback 0x11 (diverted + rawXY); 0x22 → readback 0x00 (restored). |
| Latency | An idle mouse answers in 0.3–1.1 s (radio wake). Empty or offline slots fail in about 2 ms with HID++ 1.0 error 0x09 or 0x04. Discovery pings and the restore on exit therefore use 2 s timeouts. |
| Receiver notifications (§5.6) | The flags register read 0x000000 (wireless notifications **off**) on all four receivers; `gesturebtn` enables the flag. |
| Real clicks (2026-12-18) | `run` with `onPress` = `openApp Mission Control`: each press opened or closed Mission Control. |

**Not yet verified:**

- the plan's §9.2 checklist (power cycle, sleep, Easy-Switch, receiver replug, Mac
  sleep, 8 h soak),
- what 0x41 and 0x1D4B notifications look like on reconnect,
- Bluetooth LE (this mouse is on Bolt),
- the rawXY dy sign (negative = up is assumed).

## Project layout

```
Package.swift
Sources/GestureCore/      pure Swift (no IOKit/AppKit), unit-tested
  Constants.swift         VID, usage pairs, feature IDs, CIDs
  Packet.swift            HID++ packet encode/decode, both error shapes
  HIDTransport.swift      transport protocol
  HIDPPSession.swift      request/response matching, per-device queue, timeout + retry
  ReprogControls.swift    0x1B04 calls, flag encoding, event decoding
  DeviceDiscovery.swift   ping, feature lookup, device name, receiver vs. direct, probing
  ButtonStateTracker.swift  CID lists → press/release edges
  GestureClassifier.swift rawXY → tap/up/down/left/right
  KeyCodes.swift          key names → macOS virtual key codes
  Config.swift            config model, strict decoding, precise errors
  ConfigEditing.swift     applies edits to an existing config file
Sources/gesturebtn/       macOS executable
  IOKitTransport.swift    IOHIDDevice transport (non-exclusive)
  DeviceWatcher.swift     IOHIDManager matching/removal
  DeviceController.swift  state machine, re-divert triggers, watchdog
  ActionRunner.swift      shell / openApp / keystroke
  SystemPower.swift       Mac wake notifications
  Permissions.swift, Log.swift, Commands.swift, CLI.swift, main.swift
Sources/gesturebtn-ui/    SwiftUI settings app
  App.swift               menus, window, unsaved-changes prompt
  ConfigEditor.swift      load, save, reload the agent
  ContentView.swift, ActionRow.swift
Tests/GestureCoreTests/   64 tests: packets, session (mock transport), discovery (fake mouse/receiver), config
support/                  LaunchAgent template, example config, app Info.plist
scripts/                  swift.sh (toolchain wrapper), build-app.sh, install.sh, uninstall.sh
```
