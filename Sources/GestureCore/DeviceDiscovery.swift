public struct ProtocolVersion: Equatable, Sendable, CustomStringConvertible {
    public let major: UInt8
    public let minor: UInt8

    public init(major: UInt8, minor: UInt8) {
        self.major = major
        self.minor = minor
    }

    public var description: String { "\(major).\(minor)" }
}

/// What one HID++ interface turned out to be.
public enum InterfaceKind: Equatable, Sendable, CustomStringConvertible {
    /// A Bolt/Unifying receiver: devices live in pairing slots 1…6.
    case receiver
    /// A directly connected HID++ 2.0 device (BLE or cable).
    case direct(deviceIndex: UInt8, version: ProtocolVersion)
    case unresponsive(String)

    public var candidateDeviceIndices: [UInt8] {
        switch self {
        case .receiver: return HIDPP.receiverSlots
        case .direct(let index, _): return [index]
        case .unresponsive: return []
        }
    }

    public var description: String {
        switch self {
        case .receiver: return "receiver"
        case .direct(let index, let v): return "direct device (index 0x\(hex8(index)), HID++ \(v))"
        case .unresponsive(let why): return "unresponsive (\(why))"
        }
    }
}

/// Everything `probe` learns about one device.
public struct DeviceReport: Sendable {
    public let deviceIndex: UInt8
    public let protocolVersion: ProtocolVersion
    public var name: String?
    /// Feature ID → feature index, for the features this project looks up.
    public var featureIndices: [UInt16: UInt8] = [:]
    public var controls: [CidInfo] = []
    public var gestureReporting: CidReporting?

    public init(deviceIndex: UInt8, protocolVersion: ProtocolVersion) {
        self.deviceIndex = deviceIndex
        self.protocolVersion = protocolVersion
    }

    public var reprogIndex: UInt8? { featureIndices[FeatureID.reprogControlsV4] }
    public var wirelessStatusIndex: UInt8? { featureIndices[FeatureID.wirelessDeviceStatus] }
    public var gestureControl: CidInfo? { controls.first { $0.cid == ControlID.gestureButton } }
    public var hasDivertableGestureButton: Bool { reprogIndex != nil && gestureControl?.divertCapable == true }

    public var label: String {
        "\(name ?? "device") (index 0x\(hex8(deviceIndex)))"
    }
}

/// Finds devices with a divertable gesture button on one HID++ interface.
@MainActor
public struct DeviceDiscovery {
    public let session: HIDPPSession
    /// Pings during discovery don't retry. Empty or unreachable receiver slots
    /// fail within milliseconds (the receiver answers), but an idle mouse can
    /// take over a second to answer (1.08 s measured on an MX Master 3S over Bolt).
    public var pingTimeout: Duration

    public init(session: HIDPPSession, pingTimeout: Duration = .seconds(2)) {
        self.session = session
        self.pingTimeout = pingTimeout
    }

    /// Root feature, function 1. Confirms the device answers and speaks HID++ 2.0+.
    public func ping(_ device: UInt8, timeout: Duration? = nil, retries: Int = 0) async throws -> ProtocolVersion {
        let pingByte = UInt8.random(in: 1...255)
        let r = try await session.request(
            device: device, feature: 0x00, function: 1, params: [0, 0, pingByte],
            timeout: timeout ?? pingTimeout, retries: retries
        )
        guard r[2] == pingByte else { throw HIDPPError.unexpectedResponse("ping byte mismatch") }
        return ProtocolVersion(major: r[0], minor: r[1])
    }

    /// Root feature, function 0. Returns nil when the device lacks the feature.
    public func featureIndex(_ device: UInt8, _ featureID: UInt16) async throws -> UInt8? {
        let r = try await session.request(device: device, feature: 0x00, function: 0, params: [UInt8(featureID >> 8), UInt8(featureID & 0xFF)])
        return r[0] == 0 ? nil : r[0]
    }

    /// Feature 0x0005: name length, then the name in chunks.
    public func deviceName(_ device: UInt8, featureIndex: UInt8) async throws -> String {
        let length = Int(try await session.request(device: device, feature: featureIndex, function: 0)[0])
        var bytes: [UInt8] = []
        while bytes.count < length {
            let chunk = try await session.request(device: device, feature: featureIndex, function: 1, params: [UInt8(bytes.count)])
            let take = min(length - bytes.count, chunk.count)
            if take == 0 { break }
            bytes += chunk.prefix(take)
        }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// A receiver answers a ping to 0xFF with a HID++ 1.0 error; a direct device
    /// answers with its protocol version. Some BLE stacks use index 0x00.
    public func classifyInterface() async -> InterfaceKind {
        do {
            let v = try await ping(HIDPP.directDeviceIndex)
            return v.major >= 2 ? .direct(deviceIndex: HIDPP.directDeviceIndex, version: v) : .receiver
        } catch HIDPPError.hidpp10 {
            return .receiver
        } catch HIDPPError.timeout {
            if let v = try? await ping(HIDPP.directDeviceFallbackIndex), v.major >= 2 {
                return .direct(deviceIndex: HIDPP.directDeviceFallbackIndex, version: v)
            }
            return .unresponsive("no answer at device index 0xFF or 0x00")
        } catch {
            return .unresponsive("\(error)")
        }
    }

    /// Pings the device and reads what this project needs. With
    /// `fullControlTable: false` the control table read stops at 0x00C3.
    public func probe(device: UInt8, fullControlTable: Bool) async throws -> DeviceReport {
        let version = try await ping(device)
        var report = DeviceReport(deviceIndex: device, protocolVersion: version)
        guard version.major >= 2 else { return report }

        for id in [FeatureID.reprogControlsV4, FeatureID.wirelessDeviceStatus, FeatureID.deviceName] {
            if let index = try await featureIndex(device, id) {
                report.featureIndices[id] = index
            }
        }
        if let nameIndex = report.featureIndices[FeatureID.deviceName] {
            report.name = try? await deviceName(device, featureIndex: nameIndex)
        }
        if let reprogIndex = report.reprogIndex {
            let reprog = ReprogControls(session: session, device: device, featureIndex: reprogIndex)
            report.controls = try await reprog.controls(stopAt: fullControlTable ? nil : ControlID.gestureButton)
            if report.gestureControl != nil {
                report.gestureReporting = try? await reprog.reporting(cid: ControlID.gestureButton)
            }
        }
        return report
    }

    /// Devices on this interface that have a divertable gesture button.
    public func findGestureDevices(
        kind: InterfaceKind,
        stopAtFirst: Bool = true,
        log: ((String) -> Void)? = nil
    ) async -> [DeviceReport] {
        var found: [DeviceReport] = []
        for index in kind.candidateDeviceIndices {
            do {
                let report = try await probe(device: index, fullControlTable: false)
                if report.hasDivertableGestureButton {
                    found.append(report)
                    if stopAtFirst { break }
                } else {
                    log?("\(report.label): no divertable gesture button")
                }
            } catch {
                log?("device index 0x\(hex8(index)): \(error)")
            }
        }
        return found
    }
}
