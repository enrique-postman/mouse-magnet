/// One entry of the 0x1B04 control table (`getCidInfo`).
public struct CidInfo: Equatable, Sendable {
    public let cid: UInt16
    public let tid: UInt16
    public let flags: UInt8
    public let position: UInt8
    public let group: UInt8
    public let groupMask: UInt8
    public let extraFlags: UInt8

    public init(cid: UInt16, tid: UInt16, flags: UInt8, position: UInt8 = 0, group: UInt8 = 0, groupMask: UInt8 = 0, extraFlags: UInt8 = 0) {
        self.cid = cid
        self.tid = tid
        self.flags = flags
        self.position = position
        self.group = group
        self.groupMask = groupMask
        self.extraFlags = extraFlags
    }

    /// Parses `[cidHi, cidLo, tidHi, tidLo, flags1, pos, group, gmask, flags2]`.
    public init?(params: [UInt8]) {
        guard params.count >= 9 else { return nil }
        self.init(
            cid: be16(params, 0), tid: be16(params, 2), flags: params[4],
            position: params[5], group: params[6], groupMask: params[7], extraFlags: params[8]
        )
    }

    public var isMouseButton: Bool { flags & 0x01 != 0 }
    public var reprogrammable: Bool { flags & 0x10 != 0 }
    public var divertCapable: Bool { flags & 0x20 != 0 }
    public var persistCapable: Bool { flags & 0x40 != 0 }
    public var isVirtual: Bool { flags & 0x80 != 0 }
    public var rawXYCapable: Bool { extraFlags & 0x01 != 0 }
}

/// A control's current reporting state (`getCidReporting`, or the `setCidReporting` echo).
public struct CidReporting: Equatable, Sendable {
    public let cid: UInt16
    public let flags: UInt8
    public let remap: UInt16

    public init(cid: UInt16, flags: UInt8, remap: UInt16 = 0) {
        self.cid = cid
        self.flags = flags
        self.remap = remap
    }

    /// Parses `[cidHi, cidLo, flags, remapHi, remapLo]`.
    public init?(params: [UInt8]) {
        guard params.count >= 5 else { return nil }
        self.init(cid: be16(params, 0), flags: params[2], remap: be16(params, 3))
    }

    public var diverted: Bool { flags & 0x01 != 0 }
    public var persistentlyDiverted: Bool { flags & 0x04 != 0 }
    public var rawXYDiverted: Bool { flags & 0x10 != 0 }
}

/// Feature 0x1B04 "Reprogrammable Controls v4" on one device.
@MainActor
public struct ReprogControls {
    public enum Function {
        public static let getCount: UInt8 = 0
        public static let getCidInfo: UInt8 = 1
        public static let getCidReporting: UInt8 = 2
        public static let setCidReporting: UInt8 = 3
    }

    public enum Event {
        /// Up to 4 CIDs of currently pressed diverted controls.
        public static let divertedButtons: UInt8 = 0
        /// Raw dx/dy while a rawXY-diverted control is held.
        public static let rawXY: UInt8 = 1
    }

    public let session: HIDPPSession
    public let device: UInt8
    public let featureIndex: UInt8
    /// Overrides the session's timeout/retries for calls made through this value.
    public var timeout: Duration?
    public var retries: Int?

    public init(session: HIDPPSession, device: UInt8, featureIndex: UInt8, timeout: Duration? = nil, retries: Int? = nil) {
        self.session = session
        self.device = device
        self.featureIndex = featureIndex
        self.timeout = timeout
        self.retries = retries
    }

    public func count() async throws -> Int {
        Int(try await call(Function.getCount)[0])
    }

    public func info(at index: Int) async throws -> CidInfo {
        let params = try await call(Function.getCidInfo, [UInt8(truncatingIfNeeded: index)])
        guard let info = CidInfo(params: params) else {
            throw HIDPPError.unexpectedResponse("short getCidInfo response")
        }
        return info
    }

    /// Reads the control table, stopping early once `stopAt` is seen (if given).
    public func controls(stopAt: UInt16? = nil) async throws -> [CidInfo] {
        let n = try await count()
        var result: [CidInfo] = []
        for i in 0..<n {
            let info = try await info(at: i)
            result.append(info)
            if let stopAt, info.cid == stopAt { break }
        }
        return result
    }

    public func reporting(cid: UInt16) async throws -> CidReporting {
        let params = try await call(Function.getCidReporting, [UInt8(cid >> 8), UInt8(cid & 0xFF)])
        guard let r = CidReporting(params: params), r.cid == cid else {
            throw HIDPPError.unexpectedResponse("getCidReporting answered for another control")
        }
        return r
    }

    /// Diverts (or undiverts) a control. Returns the device's echo.
    @discardableResult
    public func setReporting(cid: UInt16, divert: Bool, rawXY: Bool = false, rawXYCapable: Bool = true) async throws -> CidReporting {
        let flags = Self.reportingFlags(divert: divert, rawXY: rawXY, rawXYCapable: rawXYCapable)
        let params = try await call(Function.setCidReporting, [UInt8(cid >> 8), UInt8(cid & 0xFF), flags, 0x00, 0x00])
        guard let echo = CidReporting(params: params), echo.cid == cid else {
            throw HIDPPError.unexpectedResponse("setCidReporting echo names another control")
        }
        return echo
    }

    /// `setCidReporting` flags byte.
    ///
    /// | bit | 0 divert | 1 dvalid | 2 persist | 3 pvalid | 4 rawXY | 5 rvalid |
    ///
    /// When the control supports rawXY we always set `rvalid`, so switching
    /// gestures off also clears a rawXY divert left over from earlier.
    nonisolated public static func reportingFlags(divert: Bool, rawXY: Bool, rawXYCapable: Bool) -> UInt8 {
        var flags: UInt8 = 0x02 // dvalid
        if divert { flags |= 0x01 }
        if rawXYCapable {
            flags |= 0x20 // rvalid
            if divert && rawXY { flags |= 0x10 }
        }
        return flags
    }

    /// CIDs in a `divertedButtonsEvent`: up to 4, packed from the start, stop at 0x0000.
    nonisolated public static func decodeDivertedButtons(_ params: [UInt8]) -> [UInt16] {
        var cids: [UInt16] = []
        var i = 0
        while i + 1 < params.count && cids.count < 4 {
            let cid = be16(params, i)
            if cid == 0 { break }
            cids.append(cid)
            i += 2
        }
        return cids
    }

    /// `[dxHi, dxLo, dyHi, dyLo]`, signed 16-bit big-endian.
    nonisolated public static func decodeRawXY(_ params: [UInt8]) -> (dx: Int16, dy: Int16) {
        guard params.count >= 4 else { return (0, 0) }
        return (Int16(bitPattern: be16(params, 0)), Int16(bitPattern: be16(params, 2)))
    }

    private func call(_ function: UInt8, _ params: [UInt8] = []) async throws -> [UInt8] {
        try await session.request(device: device, feature: featureIndex, function: function, params: params, timeout: timeout, retries: retries)
    }
}

@inline(__always)
func be16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
    (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
}
