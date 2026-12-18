/// One HID++ report, short (0x10, 7 bytes) or long (0x11, 20 bytes).
///
/// Layout: `[reportID, deviceIndex, featureIndex, (functionID << 4) | softwareID, params…]`.
/// For HID++ 1.0 traffic, byte 2 is a sub-ID and byte 3 an address; use `byte3` for those.
public struct HIDPPPacket: Equatable, Sendable, CustomStringConvertible {
    public var reportID: UInt8
    public var deviceIndex: UInt8
    public var featureIndex: UInt8
    /// High nibble of byte 3.
    public var functionID: UInt8
    /// Low nibble of byte 3. Zero for device events.
    public var softwareID: UInt8
    /// 3 bytes (short) or 16 bytes (long), zero-padded.
    public var params: [UInt8]

    public init(
        reportID: UInt8 = HIDPP.longReportID,
        deviceIndex: UInt8,
        featureIndex: UInt8,
        functionID: UInt8,
        softwareID: UInt8,
        params: [UInt8] = []
    ) {
        self.reportID = reportID
        self.deviceIndex = deviceIndex
        self.featureIndex = featureIndex
        self.functionID = functionID & 0x0F
        self.softwareID = softwareID & 0x0F
        self.params = Self.fit(params, count: Self.paramCount(for: reportID))
    }

    /// HID++ 1.0 form: `[0x10, deviceIndex, subID, address, p0, p1, p2]`.
    public init(shortDeviceIndex deviceIndex: UInt8, subID: UInt8, address: UInt8, params: [UInt8] = []) {
        self.init(
            reportID: HIDPP.shortReportID,
            deviceIndex: deviceIndex,
            featureIndex: subID,
            functionID: address >> 4,
            softwareID: address & 0x0F,
            params: params
        )
    }

    public var byte3: UInt8 { (functionID << 4) | softwareID }
    public var isLong: Bool { reportID == HIDPP.longReportID }
    /// Device notifications carry software ID 0; responses echo ours.
    public var isEvent: Bool { softwareID == 0 }

    public static func paramCount(for reportID: UInt8) -> Int {
        reportID == HIDPP.shortReportID ? HIDPP.shortReportLength - 4 : HIDPP.longReportLength - 4
    }

    /// The full report, including the report ID as byte 0.
    public func encoded() -> [UInt8] {
        [reportID, deviceIndex, featureIndex, byte3] + params
    }

    /// Decodes a report that starts with its report ID. Returns nil for anything
    /// that isn't a HID++ short or long report (receivers emit other vendor reports too).
    public static func decode(_ bytes: [UInt8]) -> HIDPPPacket? {
        guard bytes.count >= 4, bytes[0] == HIDPP.shortReportID || bytes[0] == HIDPP.longReportID else {
            return nil
        }
        return HIDPPPacket(
            reportID: bytes[0],
            deviceIndex: bytes[1],
            featureIndex: bytes[2],
            functionID: bytes[3] >> 4,
            softwareID: bytes[3] & 0x0F,
            params: Array(bytes[4...])
        )
    }

    private static func fit(_ params: [UInt8], count: Int) -> [UInt8] {
        if params.count == count { return params }
        if params.count > count { return Array(params.prefix(count)) }
        return params + [UInt8](repeating: 0, count: count - params.count)
    }

    // MARK: Errors and response matching

    /// If this report is an error, the feature index and byte 3 of the request
    /// it refers to, plus the error.
    ///
    /// - HID++ 2.0: `[0x11, dev, 0xFF, reqFeatIdx, reqFuncSw, code, …]`
    /// - HID++ 1.0 (receiver): `[0x10, dev, 0x8F, reqSubID, reqAddress, code, 0x00]`
    ///
    /// The failed request's feature index sits in byte 3 (our `byte3`), its
    /// function/software byte in `params[0]` and the error code in `params[1]`.
    public var errorInfo: (featureIndex: UInt8, byte3: UInt8, error: HIDPPError)? {
        if featureIndex == HIDPP.errorFeatureIndex {
            return (byte3, params[0], .hidpp20(code: params[1]))
        }
        if reportID == HIDPP.shortReportID && featureIndex == HIDPP.SubID.error {
            return (byte3, params[0], .hidpp10(code: params[1]))
        }
        return nil
    }

    public var isError: Bool { errorInfo != nil }

    /// The error this report reports for `request`, or nil if it is not an error
    /// for that request (an error for a different request must not complete it).
    public func error(for request: HIDPPPacket) -> HIDPPError? {
        guard deviceIndex == request.deviceIndex, let info = errorInfo,
              info.featureIndex == request.featureIndex, info.byte3 == request.byte3
        else { return nil }
        return info.error
    }

    /// True when this is a successful response to `request`: same device index,
    /// feature index, function and software ID. The report ID may differ.
    public func isResponse(to request: HIDPPPacket) -> Bool {
        !isError && deviceIndex == request.deviceIndex
            && featureIndex == request.featureIndex && byte3 == request.byte3
    }

    public var description: String {
        let kind = isLong ? "long" : "short"
        return "\(kind) dev=\(hex8(deviceIndex)) feat=\(hex8(featureIndex)) fn=\(functionID) sw=\(hex8(softwareID)) [\(hexBytes(params))]"
    }
}

public enum HIDPPError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Error reported by a HID++ 2.0 device (feature index 0xFF form).
    case hidpp20(code: UInt8)
    /// Error reported by a receiver (sub-ID 0x8F form); usually "device unreachable".
    case hidpp10(code: UInt8)
    case timeout
    case featureNotSupported(UInt16)
    case shortReportsUnsupported
    case transportClosed
    case unexpectedResponse(String)

    /// The device is asleep, off, out of range or not paired. Wait for a reconnect
    /// signal instead of retrying.
    public var isDeviceUnreachable: Bool {
        switch self {
        case .hidpp10, .timeout: return true
        default: return false
        }
    }

    public var description: String {
        switch self {
        case .hidpp20(let code):
            return "HID++ 2.0 error 0x\(hex8(code)) (\(Self.hidpp20Name(code)))"
        case .hidpp10(let code):
            return "HID++ 1.0 error 0x\(hex8(code)) (\(Self.hidpp10Name(code)))"
        case .timeout: return "timed out"
        case .featureNotSupported(let id): return "feature \(FeatureID.name(id)) not supported"
        case .shortReportsUnsupported: return "short reports are not supported on this interface"
        case .transportClosed: return "HID interface closed"
        case .unexpectedResponse(let why): return "unexpected response: \(why)"
        }
    }

    public static func hidpp20Name(_ code: UInt8) -> String {
        switch code {
        case 0: return "no error"
        case 1: return "unknown"
        case 2: return "invalid argument"
        case 3: return "out of range"
        case 4: return "hardware error"
        case 5: return "internal error"
        case 6: return "invalid feature index"
        case 7: return "invalid function"
        case 8: return "busy"
        case 9: return "unsupported"
        default: return "unrecognized"
        }
    }

    public static func hidpp10Name(_ code: UInt8) -> String {
        switch code {
        case 0x01: return "invalid sub-ID / command"
        case 0x02: return "invalid address"
        case 0x03: return "invalid value"
        case 0x04: return "connection failed"
        case 0x05: return "too many devices"
        case 0x06: return "already exists"
        case 0x07: return "busy"
        case 0x08: return "unknown device"
        case 0x09: return "resource error (device unreachable)"
        case 0x0A: return "request unavailable"
        case 0x0B: return "invalid parameter value"
        case 0x0C: return "wrong PIN code"
        default: return "unrecognized"
        }
    }
}
