/// Constants for Logitech's HID++ protocol: only what this project needs.
public enum HIDPP {
    public static let vendorID = 0x046D

    public static let shortReportID: UInt8 = 0x10
    public static let longReportID: UInt8 = 0x11
    public static let shortReportLength = 7
    public static let longReportLength = 20

    /// Our software ID (low nibble of byte 3). Must be non-zero: device events use 0.
    public static let defaultSoftwareID: UInt8 = 0x0A

    /// Device index of a directly connected device (BLE, cable), and of a receiver itself.
    public static let directDeviceIndex: UInt8 = 0xFF
    /// Fallback index some BLE stacks use for a direct device.
    public static let directDeviceFallbackIndex: UInt8 = 0x00
    /// Pairing slots on a Bolt (or Unifying) receiver.
    public static let receiverSlots: [UInt8] = [1, 2, 3, 4, 5, 6]

    /// Feature index used by HID++ 2.0 error reports.
    public static let errorFeatureIndex: UInt8 = 0xFF

    /// HID++ 1.0 sub-IDs (byte 2 of a short report).
    public enum SubID {
        public static let setRegister: UInt8 = 0x80
        public static let getRegister: UInt8 = 0x81
        public static let error: UInt8 = 0x8F
        public static let deviceConnection: UInt8 = 0x41
    }

    /// HID++ 1.0 receiver registers.
    public enum Register {
        public static let notifications: UInt8 = 0x00
    }

    /// Bits of the receiver's notification-flags register (0x00), as a 24-bit value.
    public enum NotificationFlag {
        public static let wireless: UInt32 = 0x00_01_00
        /// Changes native key behavior on some devices. Never set this.
        public static let softwarePresent: UInt32 = 0x00_08_00
    }
}

/// A HID usage page / usage pair.
public struct UsagePair: Hashable, Sendable, CustomStringConvertible {
    public let page: Int
    public let usage: Int

    public init(page: Int, usage: Int) {
        self.page = page
        self.usage = usage
    }

    /// HID++ short reports (0x10) on receivers and cabled devices.
    public static let hidppShort = UsagePair(page: 0xFF00, usage: 0x0001)
    /// HID++ long reports (0x11) on receivers and cabled devices.
    public static let hidppLong = UsagePair(page: 0xFF00, usage: 0x0002)
    /// HID++ over Bluetooth Low Energy (long reports only).
    public static let hidppBLE = UsagePair(page: 0xFF43, usage: 0x0202)

    public var description: String { "0x\(hex16(UInt16(truncatingIfNeeded: page)))/0x\(hex16(UInt16(truncatingIfNeeded: usage)))" }
}

/// HID++ 2.0 feature IDs.
public enum FeatureID {
    public static let root: UInt16 = 0x0000
    public static let deviceName: UInt16 = 0x0005
    public static let reprogControlsV4: UInt16 = 0x1B04
    public static let wirelessDeviceStatus: UInt16 = 0x1D4B

    public static func name(_ id: UInt16) -> String {
        switch id {
        case root: return "ROOT"
        case deviceName: return "DEVICE_NAME"
        case reprogControlsV4: return "REPROG_CONTROLS_V4"
        case wirelessDeviceStatus: return "WIRELESS_DEVICE_STATUS"
        default: return "0x\(hex16(id))"
        }
    }
}

/// Control IDs (CIDs) for feature 0x1B04.
public enum ControlID {
    /// The MX Master thumb ("gesture") button. The control this project diverts.
    public static let gestureButton: UInt16 = 0x00C3
    public static let modeShift: UInt16 = 0x00C4
    public static let back: UInt16 = 0x0053
    public static let forward: UInt16 = 0x0056

    public static func name(_ cid: UInt16) -> String? {
        switch cid {
        case 0x0050: return "Left Button"
        case 0x0051: return "Right Button"
        case 0x0052: return "Middle Button"
        case back: return "Back Button"
        case forward: return "Forward Button"
        case gestureButton: return "Mouse Gesture Button"
        case modeShift: return "Smart Shift"
        default: return nil
        }
    }
}

// MARK: - Hex helpers

public func hex8(_ v: UInt8) -> String {
    let s = String(v, radix: 16, uppercase: true)
    return s.count == 1 ? "0" + s : s
}

public func hex16(_ v: UInt16) -> String {
    let s = String(v, radix: 16, uppercase: true)
    return String(repeating: "0", count: max(0, 4 - s.count)) + s
}

public func hexBytes(_ bytes: [UInt8]) -> String {
    bytes.map(hex8).joined(separator: " ")
}
