# MX Master 3S Gesture Button Listener for macOS: Implementation Plan

**Audience:** a coding agent (or engineer) implementing this from scratch.
**Target:** macOS 14+ on Apple Silicon. The mouse is a Logitech MX Master 3S connected over Bluetooth LE *or* a Logi Bolt USB receiver.
**Constraint:** Logi Options+ is not installed and must not be. Use no third-party runtime dependencies (Swift + system frameworks only).

---

## 1. Goal

Build a small local background program that:

1. Detects presses and releases of the MX Master 3S **gesture (thumb) button**.
2. Runs a user-configured action when that happens (shell command, keystroke, open app).
3. Keeps working across mouse sleep/wake, power cycles, Bluetooth reconnects, Bolt reconnects, Easy-Switch channel changes and Mac sleep/wake.

Stretch: hold-and-swipe gestures (up/down/left/right/tap), like Options+.

### Non-goals

- Remapping other buttons, DPI, SmartShift, thumb wheel, battery display, per-app profiles.
- A GUI. A CLI plus a config file plus a LaunchAgent is enough.
- Windows or Linux support. (Keep the protocol core platform-neutral so it *could* be ported.)

---

## 2. Background: why passive listening doesn't work

The gesture button is **not reported to the OS as a normal mouse button** by default. Logitech mice expose a second, vendor-defined HID channel that speaks Logitech's **HID++ 2.0** protocol. Software (Options+, Solaar, logiops, OpenLogi) uses feature **0x1B04 "Reprogrammable Controls v4" (REPROG_CONTROLS_V4)** to *divert* a control. After that, the mouse sends HID++ notifications to software whenever the control's pressed state changes.

So the program must:

1. Open the mouse's HID++ vendor interface.
2. Find the feature index of 0x1B04 on the device.
3. Send `setCidReporting` to divert control ID **0x00C3** (the gesture button).
4. Listen for `divertedButtonsEvent` notifications on that interface.
5. **Re-send the divert** whenever the mouse may have lost it, because divert state is temporary and resets when the device's configuration resets (reconnect, power cycle and similar).

---

## 3. Environment and constraints

| Item | Decision |
|---|---|
| Language | Swift 5.9+ (Swift Package Manager). Needs only Xcode Command Line Tools (`xcode-select --install`). |
| HID access | `IOKit.hid` (`IOHIDManager`, `IOHIDDevice`). No hidapi. |
| Keystroke injection | `CoreGraphics` `CGEvent` (needs Accessibility permission). |
| Config | JSON parsed with `Foundation.JSONDecoder` (no TOML dependency). |
| Run at login | User LaunchAgent in `~/Library/LaunchAgents`. |
| Network | None. The program must never make network calls. |
| Device open mode | **Non-exclusive** (`kIOHIDOptionsTypeNone`). Never seize the device, or the cursor will stop working. |

### macOS permissions (TCC)

- **Input Monitoring** *may* be required to open the HID device (`IOHIDDeviceOpen` returns `kIOReturnNotPermitted` = `0xE00002E2` if blocked). Check with `IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)` and request with `IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)`. Print a clear message telling the user where to enable it (System Settings → Privacy & Security → Input Monitoring).
- **Accessibility** is required only for the `keystroke` action. Check with `AXIsProcessTrustedWithOptions`.
- TCC ties grants to the code signature. An ad-hoc signed binary (`codesign -s -`) gets a new identity on each rebuild, so permissions may need re-granting after rebuilding. Document this in the README.
- A company MDM profile can block these permissions. If it does, the program can't work, and the README should say so plainly.

---

## 4. Architecture

```
┌──────────────────────────── gesturebtn (executable) ────────────────────────────┐
│                                                                                 │
│  CLI (list | probe | monitor | run | restore)                                    │
│        │                                                                        │
│        ▼                                                                        │
│  DeviceController  ◄── triggers: interface matched/removed, receiver 0x41,      │
│  (state machine)       0x1D4B reconnect event, system wake, watchdog, errors    │
│        │                                                                        │
│        ├──► HIDPPSession (request/response matching, timeouts)  [GestureCore]   │
│        │        │                                                               │
│        │        ▼                                                               │
│        │   HIDTransport protocol ◄── IOKitTransport (IOHIDManager/IOHIDDevice)  │
│        │                                                                        │
│        ├──► ReprogControls (0x1B04 encode/decode)                [GestureCore]  │
│        ├──► GestureClassifier (stretch: rawXY → swipe)            [GestureCore]  │
│        └──► ActionRunner (shell | keystroke | openApp)                          │
│                                                                                 │
└─────────────────────────────────────────────────────────────────────────────────┘
```

**GestureCore** is a pure-Swift library with no IOKit or AppKit imports, so it can be unit-tested anywhere (including Linux CI). It holds packet encoding/decoding, constants, the session logic (against a transport protocol), the 0x1B04 helpers, the gesture classifier and config models.

---

## 5. HID++ protocol reference (only what this project needs)

> Byte layouts below come from public reverse-engineering docs and open-source implementations (Solaar, the Linux `hid-logitech-hidpp` driver, OpenLogi, lekensteyn's feature docs). Items marked **VERIFY** must be confirmed empirically in Phase 1 by logging raw bytes.

### 5.1 Transports and which HID interface to open

All Logitech devices use vendor ID **0x046D**. Don't hard-code product IDs. Match on the HID++ **vendor usage pair** instead:

| Connection | HID++ collection (usage page / usage) | Device index to use | Notes |
|---|---|---|---|
| Logi Bolt receiver (USB, receiver PID typically 0xC548) | 0xFF00 / 0x0002 (long reports); 0xFF00 / 0x0001 (short) | 1–6 (the pairing slot) | One interface carries traffic for *all* paired devices. Filter by device index. |
| Bluetooth LE direct (MX Master 3S over BT) | **0xFF43 / 0x0202** | **0xFF** (**VERIFY**; fall back to 0x00) | BLE exposes **long reports only**. |
| Bluetooth classic / USB wired | 0xFF00 / 0x0002 | 0xFF | Not expected for the 3S, but cheap to support. |

**Rule:** always send **long (0x11) reports**. They work on every transport, and short reports aren't available over BLE.

IOKit matching: use `kIOHIDDeviceUsagePageKey` / `kIOHIDDeviceUsageKey` ("DeviceUsagePage" / "DeviceUsage"). These match against *any* top-level collection of the device (its `DeviceUsagePairs`), not just the primary one.

### 5.2 Report format

| Report | ID | Total length (incl. ID) | Layout |
|---|---|---|---|
| Short | 0x10 | 7 bytes | `[0x10, devIdx, featIdx, funcSw, p0, p1, p2]` |
| Long | 0x11 | 20 bytes | `[0x11, devIdx, featIdx, funcSw, p0 … p15]` |

- `funcSw = (functionId << 4) | softwareId`.
- **softwareId** must be non-zero for requests (pick a fixed nibble, e.g. `0xA`). Device **notifications/events have softwareId 0**, which is how you tell an event from a response.
- Multi-byte values are **big-endian**.
- On macOS, `IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, reportID, buf, len)` is called with `buf` **including** the report ID as byte 0 (this is what hidapi does for numbered reports). The input-report callback buffer is also expected to start with the report ID. **VERIFY** by logging raw bytes in Phase 1.

### 5.3 Matching responses and errors

A response matches a request when `devIdx`, `featIdx` and `funcSw` are equal. Handle two error shapes:

| Error type | Shape | Meaning |
|---|---|---|
| HID++ 2.0 error (from device) | `[0x11, devIdx, 0xFF, reqFeatIdx, reqFuncSw, errCode, …]` | errCode: 1 unknown, 2 invalid argument, 3 out of range, 4 hardware error, 5 internal, 6 invalid feature index, 7 invalid function, 8 busy, 9 unsupported |
| HID++ 1.0 error (from receiver, e.g. device asleep/offline) | `[0x10, devIdx, 0x8F, reqFeatIdx, reqFuncSw, errCode, 0x00]` | Treat as "device not reachable right now". Don't spin; wait for a reconnect trigger. |

Requests: serialize them (one in flight per device), use a **2 s timeout**, and retry once on timeout.

### 5.4 Root feature (always at feature index 0x00)

| Function | Request params | Response params |
|---|---|---|
| 0 `getFeature(featureId)` | `[featIdHi, featIdLo]` | `[featIndex, featType, featVersion]`. featIndex 0 means not supported. |
| 1 `getProtocolVersion` / ping | `[0x00, 0x00, pingByte]` | `[major, minor, pingByte]` |

Use ping to discover which device index answers and to confirm HID++ ≥ 2.0.

### 5.5 Feature 0x1B04: Reprogrammable Controls v4

Look up its index with `getFeature(0x1B04)`. The index varies by device and firmware, so **never hard-code it**.

| Fn | Name | Request params | Response params |
|---|---|---|---|
| 0 | getCount | none | `[count]` |
| 1 | getCidInfo(index) | `[index]` | `[cidHi, cidLo, tidHi, tidLo, flags1, pos, group, gmask, flags2]` |
| 2 | getCidReporting(cid) | `[cidHi, cidLo]` | `[cidHi, cidLo, flags, remapHi, remapLo]` |
| 3 | setCidReporting | `[cidHi, cidLo, flags, remapHi, remapLo]` | echo of request |

`getCidInfo.flags1` bits: 0 mouse, 1 fkey, 2 hotkey, 3 fntog, 4 reprog, **5 divert-capable**, 6 persist-capable, 7 virtual.
`getCidInfo.flags2` bit 0: **rawXY-capable**.

`setCidReporting.flags` / `getCidReporting.flags`:

| Bit | Name | Meaning |
|---|---|---|
| 0 | divert | 1 = send this control's events to software (temporary) |
| 1 | dvalid | 1 = apply the `divert` bit in this request |
| 2 | persist | persistent divert (lower priority than temporary; don't use) |
| 3 | pvalid | 1 = apply `persist` |
| 4 | rawXY | 1 = while the control is held, send raw mouse deltas to software instead of moving the cursor |
| 5 | rvalid | 1 = apply `rawXY` |

Remap `0x0000` = leave the mapping unchanged.

Common flag values:

- **Divert (MVP):** `0x03` (divert + dvalid)
- **Divert + rawXY (gestures):** `0x33` (divert + dvalid + rawXY + rvalid)
- **Undivert / restore:** `0x22` (dvalid + rvalid, both bits cleared)

Events (softwareId = 0):

| Event | funcSw byte | Params |
|---|---|---|
| 0 divertedButtonsEvent | `0x00` | up to 4 CIDs (2 bytes each) of **currently pressed** diverted controls, packed from the start, zero-filled. Sent on any press/release change. |
| 1 divertedRawMouseXYEvent | `0x10` | `[dxHi, dxLo, dyHi, dyLo]`, signed 16-bit big-endian. Only while a rawXY-diverted control is held. |

Relevant control IDs:

- **0x00C3**: gesture button ("Mouse Gesture Button" / "App Switch Gesture"). **Primary target.**
- 0x00C4: SmartShift / mode-shift button (stretch only; diverting it disables its native ratchet toggle).
- 0x0053 / 0x0056: back / forward (already work natively; leave alone).

### 5.6 Reconnect signals (when to re-divert)

Divert state is lost when the device resets its HID++ configuration. Treat **any** of these as a "re-initialize" trigger (debounce triggers within 500 ms, then wait ~300 ms before sending):

| Trigger | Transport | How to detect |
|---|---|---|
| HID interface appears | BLE (device reconnect re-creates the IOHIDDevice), Bolt (receiver plugged in) | `IOHIDManagerRegisterDeviceMatchingCallback` |
| HID interface disappears | both | `IOHIDManagerRegisterDeviceRemovalCallback` → go to `waitingForInterface` |
| Receiver device-connection notification | Bolt | HID++ 1.0 short report `[0x10, devIdx, 0x41, protocol, flags, wpidLo, wpidHi]`. `flags & 0x40` set = link **not** established (disconnected), clear = connected. **VERIFY** bit meaning. |
| Wireless Device Status event, feature **0x1D4B** | both | Look up its index with `getFeature(0x1D4B)`. Event 0 params `[status, request, reason]`. status 0x01 = reconnection, request 0x01 = software reconfiguration needed. **VERIFY** the 3S supports it. If not, rely on the other triggers. |
| Mac woke from sleep | both | `NSWorkspace.didWakeNotification` (or `IORegisterForSystemPower`) |
| Watchdog | both | Every 120 s, *only if the device was recently reachable*, call `getCidReporting(0x00C3)`. If `divert` is 0, re-divert. Don't poll aggressively: it can keep the radio awake and drain the battery. |

**Bolt receiver notifications:** the receiver may need its "wireless notifications" flag enabled to emit 0x41. That's a HID++ 1.0 register write to receiver index 0xFF: `[0x10, 0xFF, 0x80, 0x00, 0x00, 0x01, 0x00]` (register 0x00, flags 0x000100). **VERIFY**. Phase 1 should log whether 0x41 arrives without it. Don't set the "software present" flag (0x000800), because it can change native key behavior.

### 5.7 Worked byte examples (BLE, devIdx 0xFF, softwareId 0xA)

Assume `getFeature(0x1B04)` returns index **0x09**. That value is only an example; use whatever the device returns. All long reports are padded with zeros to 20 bytes.

```
getFeature(0x1B04)         TX 11 FF 00 0A 1B 04 00 …
                           RX 11 FF 00 0A 09 00 05 …        ← featIdx=0x09 (type, version vary)
getCount                   TX 11 FF 09 0A …
getCidInfo(i)              TX 11 FF 09 1A ii …
getCidReporting(0x00C3)    TX 11 FF 09 2A 00 C3 …
setCidReporting divert     TX 11 FF 09 3A 00 C3 03 00 00 …
                           RX 11 FF 09 3A 00 C3 03 00 00 …  ← echo = success
gesture button pressed     RX 11 FF 09 00 00 C3 00 00 …     ← event 0, CID list contains 0x00C3
gesture button released    RX 11 FF 09 00 00 00 00 00 …     ← empty list
undivert                   TX 11 FF 09 3A 00 C3 22 00 00 …
rawXY delta (stretch)      RX 11 FF 09 10 FF F6 00 03 …     ← dx=-10, dy=+3
HID++2.0 error example     RX 11 FF FF 09 3A 02 …           ← invalid argument
receiver error (Bolt)      RX 10 02 8F 09 3A <err> 00       ← device 2 unreachable
```

---

## 6. Project layout

```
gesturebtn/
├── Package.swift                     # swift-tools-version:5.9, macOS(.v14)
├── Sources/
│   ├── GestureCore/                  # pure Swift, no IOKit/AppKit
│   │   ├── Constants.swift           # VID, usage pairs, feature IDs, CIDs, flag bits
│   │   ├── Packet.swift              # HIDPPPacket encode/decode, error parsing
│   │   ├── HIDTransport.swift        # protocol HIDTransport
│   │   ├── HIDPPSession.swift        # request/response matching, timeouts, event fan-out
│   │   ├── ReprogControls.swift      # 0x1B04 calls + event decoding
│   │   ├── ButtonStateTracker.swift  # turns CID lists into press/release edges
│   │   ├── GestureClassifier.swift   # stretch: rawXY accumulation → Gesture
│   │   └── Config.swift              # Codable config models + validation
│   └── gesturebtn/                   # executable (macOS only)
│       ├── main.swift                # CLI parsing, run loop
│       ├── IOKitTransport.swift      # HIDTransport over IOHIDDevice
│       ├── DeviceWatcher.swift       # IOHIDManager matching/removal
│       ├── DeviceController.swift    # state machine + re-init triggers
│       ├── ActionRunner.swift        # shell / keystroke / openApp
│       ├── Permissions.swift         # Input Monitoring + Accessibility checks
│       └── Log.swift                 # os.Logger + stderr with --verbose
├── Tests/
│   └── GestureCoreTests/             # XCTest, fixtures from §5.7
├── support/
│   ├── com.local.gesturebtn.plist    # LaunchAgent template
│   └── config.example.json
└── README.md
```

---

## 7. Component specifications

### 7.1 `Packet.swift`

```swift
public struct HIDPPPacket: Equatable {
    public var reportID: UInt8      // 0x10 short, 0x11 long
    public var deviceIndex: UInt8
    public var featureIndex: UInt8
    public var functionID: UInt8    // high nibble of byte 3
    public var softwareID: UInt8    // low nibble of byte 3
    public var params: [UInt8]      // 3 (short) or 16 (long), zero-padded

    public func encoded() -> [UInt8]              // full report incl. report ID
    public static func decode(_ bytes: [UInt8]) -> HIDPPPacket?   // nil for non-HID++ report IDs
    public var isEvent: Bool { softwareID == 0 }
}

public enum HIDPPError: Error, Equatable {
    case hidpp20(code: UInt8)           // featIdx 0xFF form
    case hidpp10(code: UInt8)           // subID 0x8F form (receiver)
    case timeout
    case featureNotSupported(UInt16)
    case transportClosed
}
```

- `decode` must ignore report IDs other than 0x10/0x11 (receivers also emit other vendor reports).
- Provide `static func errorMatching(request:)` helpers that recognize both error shapes from §5.3.

### 7.2 `HIDTransport` protocol and `IOKitTransport`

```swift
public protocol HIDTransport: AnyObject {
    var supportsShortReports: Bool { get }     // false for BLE (0xFF43/0x0202)
    var onInputReport: (([UInt8]) -> Void)? { get set }
    func send(_ report: [UInt8]) throws
    func close()
}
```

`IOKitTransport`:

- Created from an `IOHIDDevice` handed over by `DeviceWatcher`.
- `IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))`. Map `0xE00002E2` to a "grant Input Monitoring" error.
- `IOHIDDeviceRegisterInputReportCallback` with a 64-byte buffer that the object owns for its whole lifetime. Copy bytes out inside the callback.
- `send`: `IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(report[0]), ptr, report.count)` with the report ID included in the buffer (**VERIFY**; if it fails, try passing `report.dropFirst()`).
- Read `kIOHIDTransportKey` ("Bluetooth Low Energy", "USB", …), `kIOHIDProductIDKey`, `kIOHIDProductKey` and the `DeviceUsagePairs` for logging and the `list` command.

`DeviceWatcher`:

```swift
let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
let matching: [[String: Any]] = [
    [kIOHIDVendorIDKey: 0x046D, kIOHIDDeviceUsagePageKey: 0xFF00, kIOHIDDeviceUsageKey: 0x0002],
    [kIOHIDVendorIDKey: 0x046D, kIOHIDDeviceUsagePageKey: 0xFF43, kIOHIDDeviceUsageKey: 0x0202],
]
IOHIDManagerSetDeviceMatchingMultiple(manager, matching as CFArray)
IOHIDManagerRegisterDeviceMatchingCallback(manager, onMatch, ctx)
IOHIDManagerRegisterDeviceRemovalCallback(manager, onRemove, ctx)
IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
```

- Deduplicate by IORegistry entry ID (`IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device), &id)`).
- More than one candidate interface can match (for example a Bolt receiver with a keyboard, plus a BLE mouse). The controller probes each one and keeps the one that has a device with 0x1B04 **and** CID 0x00C3 that is divert-capable.

### 7.3 `HIDPPSession`

- `func request(device: UInt8, feature: UInt8, function: UInt8, params: [UInt8]) async throws -> [UInt8]`
- Keeps one in-flight request per device index. Queue the rest.
- On each input report: decode, then either complete the matching pending request (response or error), or, if `isEvent`, publish to subscribers: `onEvent: (HIDPPPacket) -> Void`.
- Timeout: 2 s, one retry. After a timeout or HID++ 1.0 error, mark the device `unreachable` and let the controller decide what to do.
- Pad long requests to 20 bytes. If `supportsShortReports == false`, never emit 0x10.
- Threading: IOKit callbacks arrive on the main run loop. Hop onto a Swift `actor` (or a serial `DispatchQueue`) for session state. Don't block the main run loop while waiting for a response.

### 7.4 `ReprogControls`

```swift
public struct CidInfo { cid: UInt16; tid: UInt16; divertCapable: Bool; rawXYCapable: Bool; persistCapable: Bool }
public struct CidReporting { cid: UInt16; diverted: Bool; rawXY: Bool; remap: UInt16 }

public final class ReprogControls {
    init(session: HIDPPSession, device: UInt8, featureIndex: UInt8)
    func count() async throws -> Int
    func info(at index: Int) async throws -> CidInfo
    func reporting(cid: UInt16) async throws -> CidReporting
    func setDivert(cid: UInt16, divert: Bool, rawXY: Bool) async throws   // builds flags per §5.5, checks the echo
    static func decodeDivertedButtons(_ params: [UInt8]) -> [UInt16]      // up to 4, stop at 0x0000
    static func decodeRawXY(_ params: [UInt8]) -> (dx: Int16, dy: Int16)
}
```

`ButtonStateTracker` keeps the set of pressed CIDs and emits `.pressed(cid)` / `.released(cid)` edges by diffing successive `divertedButtonsEvent` lists. It must handle multiple diverted buttons held at once and duplicate events (no edge, no action).

### 7.5 `DeviceController` (state machine)

```
             interfaceMatched
 ┌─────────────┐ ───────────────► ┌──────────────┐  ping ok + 0x1B04 + CID C3   ┌──────────┐
 │ waitingFor  │                  │   probing    │ ───────────────────────────► │ diverting│
 │ Interface   │ ◄─────────────── │ (try devIdx) │                               └────┬─────┘
 └─────────────┘ interfaceRemoved └──────┬───────┘                                    │ echo ok
        ▲                                │ no device reachable                        ▼
        │                                ▼                                       ┌─────────┐
        │                         ┌──────────────┐  reconnect trigger            │  ready  │──► button events → actions
        └──────────────────────── │ waitingFor   │ ◄──────────────────────────── │         │
          interfaceRemoved        │ Device       │   unreachable / 0x41 down     └─────────┘
                                  └──────────────┘ ──► (any reconnect trigger) ──► probing
```

Details:

- **probing (BLE):** devIdx 0xFF (fall back to 0x00). **probing (Bolt):** ping devIdx 1…6 and pick the first whose 0x1B04 control list contains divert-capable 0x00C3. Cache the chosen devIdx and feature indices (0x1B04, 0x1D4B) for the life of the interface, but re-ping to confirm on every re-init.
- **diverting:** `setDivert(0x00C3, divert: true, rawXY: config.gestures.enabled)`. Then read back with `getCidReporting` and log the result.
- **ready:** forward `divertedButtonsEvent` (and rawXY in stretch mode) to the tracker and classifier, then to `ActionRunner`. Ignore events from other device indices.
- Any trigger from §5.6 while `ready` or `waitingForDevice` → `probing` (debounced).
- **Shutdown (SIGINT/SIGTERM via `DispatchSource.makeSignalSource`):** best-effort undivert (`flags 0x22`) with a 500 ms cap, then exit 0. Note: if the program dies without undiverting, the button just does nothing until the mouse resets. That's harmless.

### 7.6 `ActionRunner`

Action types (from config):

| type | fields | implementation | permission |
|---|---|---|---|
| `shell` | `command: String` | `Process` with `/bin/zsh -lc <command>`, detached, stdout/stderr to log, no waiting on main | none |
| `openApp` | `name` or `bundleID` | `/usr/bin/open -a <name>` or `open -b <id>` | none |
| `keystroke` | `key: String`, `modifiers: [cmd, ctrl, opt, shift, fn]` | `CGEvent(keyboardEventSource:virtualKey:keyDown:)` down+up, set `.flags`, post to `.cghidEventTap` | Accessibility |

- Include a key-name → virtual-keycode table (letters, digits, F1–F20, arrows, space, return, tab, escape, mission control-ish keys where possible).
- Never run actions on the main run loop in a blocking way.
- Rate-limit: ignore a second trigger of the same action within 150 ms.

### 7.7 Config

Location: `~/.config/gesturebtn/config.json` (override with `--config`). Reload on `SIGHUP`.

```json
{
  "gestureButton": {
    "onPress":   { "type": "keystroke", "key": "up", "modifiers": ["ctrl"] },
    "onRelease": null
  },
  "gestures": {
    "enabled": false,
    "threshold": 50,
    "tap":   { "type": "shell", "command": "open -a 'Mission Control'" },
    "up":    { "type": "keystroke", "key": "up",    "modifiers": ["ctrl"] },
    "down":  { "type": "keystroke", "key": "down",  "modifiers": ["ctrl"] },
    "left":  { "type": "keystroke", "key": "left",  "modifiers": ["ctrl"] },
    "right": { "type": "keystroke", "key": "right", "modifiers": ["ctrl"] }
  },
  "watchdogSeconds": 120,
  "logLevel": "info"
}
```

Rules: if `gestures.enabled` is true, `gestureButton.onPress/onRelease` are ignored and the classifier decides (tap vs swipe) on release. Validate on load and fail with a precise message (unknown key name, unknown action type).

### 7.8 CLI

| Command | Purpose | Phase |
|---|---|---|
| `gesturebtn list` | Enumerate matching Logitech HID interfaces: registry ID, product, PID, transport, usage pairs | 1 |
| `gesturebtn probe` | Find the mouse; print devIdx, HID++ version, feature indices for 0x1B04/0x1D4B, the full CID table with capability flags, and the current reporting state of 0x00C3 | 1 |
| `gesturebtn monitor [--raw]` | Divert 0x00C3 and print press/release (and raw reports with `--raw`); undivert on Ctrl-C | 2 |
| `gesturebtn run [--config PATH] [--verbose]` | Daemon mode: state machine + actions | 3 |
| `gesturebtn restore` | Undivert 0x00C3 and exit | 2 |
| `gesturebtn check-permissions` | Report Input Monitoring / Accessibility status and request them | 3 |

---

## 8. Phases and acceptance criteria

### Phase 0: scaffold (no hardware needed)
- Swift package with the two targets, `swift build` succeeds, `swift test` runs.
- `Packet`, `ReprogControls` decoders, `ButtonStateTracker`, and `Config` decoding implemented with unit tests using the fixtures in §5.7.
- **Done when:** all unit tests pass; encode(decode(x)) round-trips; error shapes from §5.3 are recognized.

### Phase 1: discovery spike (hardware)
- Implement `DeviceWatcher`, `IOKitTransport`, `HIDPPSession`, and the `list` and `probe` commands.
- Log every raw TX/RX in hex under `--verbose`.
- **Resolve every VERIFY item** (§5.1 BLE devIdx, §5.2 report-ID-in-buffer behavior, §5.6 0x41 flag bit and whether 0x1D4B exists, whether Input Monitoring is needed). Write the answers into `README.md` under "Verified on hardware".
- **Done when:** `probe` prints a CID table that includes `0x00C3` with divert-capable = true, over whichever transport the user has (ideally both).

### Phase 2: divert and monitor
- Implement `setDivert`, `monitor`, `restore`, and signal handling.
- **Done when:** `monitor` prints `pressed 0x00C3` / `released 0x00C3` reliably for 20 consecutive clicks; the cursor and all other buttons behave normally while it runs; `restore` returns the button to its idle state.

### Phase 3: daemon, actions, resilience
- Implement `DeviceController`, all re-init triggers in §5.6, `ActionRunner`, config, the `run` command, and the permissions command.
- **Done when** the hardware checklist in §9.2 passes in full.

### Phase 4: install and run at login
- `make install` (or a `scripts/install.sh`): release build → copy to `~/.local/bin/gesturebtn` → ad-hoc codesign with a stable identifier (`codesign --force --sign - --identifier com.local.gesturebtn`) → install the config example if none exists → install the LaunchAgent → `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.local.gesturebtn.plist`.
- `scripts/uninstall.sh`: `launchctl bootout`, remove the plist and the binary, then run `gesturebtn restore` first.
- **Done when:** after logout/login the button works with no terminal open, and logs appear at the configured path.

### Phase 5 (stretch): gestures
- Divert with rawXY (`0x33`). While 0x00C3 is held, accumulate `dx, dy` from event 1. On release: if `|dx| + |dy| < threshold` → `tap`, else take the dominant axis → `left/right/up/down` (screen coordinates: negative dy = up; **VERIFY** sign on hardware).
- Note for the README: while the button is held with rawXY on, the cursor won't move. That's expected.
- **Done when:** 20 trials of each direction plus tap classify correctly at least 95% of the time.

---

## 9. Testing

### 9.1 Unit tests (GestureCore, runs anywhere)
- Packet encode/decode for short/long, padding, report-ID filtering.
- Error detection for both error shapes, including mismatch cases (an error for a *different* request must not complete the pending one).
- `decodeDivertedButtons`: empty, one CID, four CIDs, trailing garbage after a zero CID.
- `ButtonStateTracker`: press → release; two buttons overlapping; duplicate identical events.
- `HIDPPSession` with a `MockTransport`: response matching, event vs response separation by softwareId, timeout + single retry, queueing of concurrent requests, ignoring other device indices.
- `GestureClassifier`: synthetic delta streams for each direction, tap, diagonal tie-break.
- Config: valid example parses; each invalid case produces a specific error.

### 9.2 Hardware checklist (Phase 3 acceptance)
Run `gesturebtn run --verbose` with a visible action (e.g. `shell: say click`). For **each transport the user has**:

1. Fresh start with the mouse already connected → works within 2 s.
2. Start with the mouse **off**, then turn it on → works within 3 s of the first movement.
3. Mouse power switch off/on while running → works again.
4. Leave the mouse idle until it sleeps (≥ 10 min), then move it → works on the first click (if the first click is missed, document that as a known limitation and make sure the second click works).
5. Easy-Switch to another channel and back → works again.
6. Bolt only: unplug and replug the receiver → works again.
7. Mac sleep (lid close ≥ 1 min) and wake → works again.
8. Kill with SIGTERM → the button goes back to doing nothing; no cursor or other-button side effects.
9. Run 8 h with normal use → no crash, memory stable (check with `footprint` or Activity Monitor), no log spam while idle.
10. Battery sanity: with the watchdog on, the mouse battery drain over a day isn't noticeably worse than without the program.

---

## 10. LaunchAgent template

`support/com.local.gesturebtn.plist` (the installer substitutes `__HOME__`):

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>             <string>com.local.gesturebtn</string>
  <key>ProgramArguments</key>
  <array>
    <string>__HOME__/.local/bin/gesturebtn</string>
    <string>run</string>
  </array>
  <key>RunAtLoad</key>         <true/>
  <key>KeepAlive</key>         <true/>
  <key>ProcessType</key>       <string>Interactive</string>
  <key>StandardOutPath</key>   <string>__HOME__/Library/Logs/gesturebtn.log</string>
  <key>StandardErrorPath</key> <string>__HOME__/Library/Logs/gesturebtn.log</string>
</dict>
</plist>
```

When launched by launchd, TCC prompts are attributed to the binary itself (not Terminal). The first run may need the user to add `~/.local/bin/gesturebtn` manually under Input Monitoring / Accessibility.

---

## 11. Risks, unknowns and mitigations

| Risk | Impact | Mitigation |
|---|---|---|
| BLE device index isn't 0xFF on macOS | probe fails | Try 0xFF, then 0x00. Log both. |
| Report ID inclusion differs from expectations in IOKit send/receive | all requests fail or decode wrong | Phase 1 raw logging; transport normalizes so GestureCore always sees `[reportID, …]`. |
| Input Monitoring blocked by MDM | can't open the device | Detect `0xE00002E2`, print an actionable message; nothing else to do. |
| Mouse doesn't support 0x1D4B | slower recovery after reconnect | IOKit re-match (BLE), receiver 0x41 (Bolt), wake hook and watchdog cover it. |
| First click after deep sleep is missed (divert lost before the program notices) | minor UX glitch | Re-init as soon as any HID++ traffic or reconnect signal arrives. Document it if it remains. |
| Something else also diverts 0x00C3 (e.g. Options+ installed later) | the two fight | Detect via `getCidReporting` changes; log a warning. Options+ is not installed here. |
| Rebuilding changes the ad-hoc signature, so TCC grants are lost | "stopped working after update" | Stable `--identifier`; README note to re-grant. Optionally sign with a local self-signed certificate. |
| Firmware differences (MX Master 3S vs 3S for Mac) | different PIDs/feature indices | Never hard-code PID or feature index; discover at runtime. |
| Company software policy | compliance | The program is local-only with no network access. The user should confirm it's allowed under their IT policy. |

---

## 12. Alternatives considered

- **Passive `CGEventTap` on mouse buttons:** only works if the button emits a standard button event, which it normally doesn't without diversion. Phase 1's `probe` makes this moot.
- **Python + hidapi:** faster to prototype, but needs a pip package and a Python runtime under launchd. Fine as a throwaway Phase 1 spike if Swift tooling isn't available.
- **OpenLogi / BetterMouse / SteerMouse:** ready-made apps, but third-party installs likely fall under the same IT restriction as Options+.
- **IT-deployed Options+ with features disabled:** Logitech supports mass deployment with feature switches. A non-code option worth asking IT about.

---

## 13. References

- Solaar (Python, Linux), the most complete open HID++ implementation: `lib/logitech_receiver/` (`base.py`, `hidpp20.py`, `special_keys.py`, `notifications.py`). https://github.com/pwr-Solaar/Solaar
- Linux kernel `drivers/hid/hid-logitech-hidpp.c` (report formats, error handling, 0x1B04 diversion).
- logiops (C++, Linux), gesture handling on CID 0xC3. https://github.com/PixlOne/logiops
- OpenLogi (Rust, macOS/Linux/Windows), `openlogi-hid` crate: `transport.rs` (usage pairs, BLE long-only), `reprog_controls.rs`, `gesture.rs`. https://github.com/AprilNEA/OpenLogi
- Feature 0x1B04 layout notes (lekensteyn): https://lekensteyn.nl/files/logitech/x1b04_specialkeysmsebuttons.html
- Apple IOKit HID: `IOHIDManager`, `IOHIDDevice`, `IOHIDCheckAccess` / `IOHIDRequestAccess`.
