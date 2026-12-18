import Foundation
import GestureCore
import IOKit
import IOKit.hid

let ioSuccess: IOReturn = 0
/// kIOReturnNotPermitted: TCC (Input Monitoring) refused access.
let ioNotPermitted = IOReturn(bitPattern: 0xE000_02E2)

func ioReturnString(_ r: IOReturn) -> String {
    "0x" + String(UInt32(bitPattern: r), radix: 16, uppercase: true)
}

/// Static facts about one IOHIDDevice, for matching and the `list` command.
struct HIDInterfaceInfo {
    let registryID: UInt64
    let product: String
    let vendorID: Int
    let productID: Int
    let transport: String
    let usagePairs: [UsagePair]
    let locationID: Int?
    let maxInputReportSize: Int
    let maxOutputReportSize: Int

    init(device: IOHIDDevice) {
        func int(_ key: String) -> Int? { (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue }
        func string(_ key: String) -> String? { IOHIDDeviceGetProperty(device, key as CFString) as? String }

        var id: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device), &id)
        registryID = id
        product = string(kIOHIDProductKey) ?? "?"
        vendorID = int(kIOHIDVendorIDKey) ?? 0
        productID = int(kIOHIDProductIDKey) ?? 0
        transport = string(kIOHIDTransportKey) ?? "?"
        locationID = int(kIOHIDLocationIDKey)
        maxInputReportSize = int(kIOHIDMaxInputReportSizeKey) ?? 0
        maxOutputReportSize = int(kIOHIDMaxOutputReportSizeKey) ?? 0
        let pairs = IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Any]] ?? []
        usagePairs = pairs.compactMap { pair in
            guard let page = (pair[kIOHIDDeviceUsagePageKey] as? NSNumber)?.intValue else { return nil }
            return UsagePair(page: page, usage: (pair[kIOHIDDeviceUsageKey] as? NSNumber)?.intValue ?? 0)
        }
    }

    var isHIDPP: Bool { usagePairs.contains(.hidppLong) || usagePairs.contains(.hidppBLE) }
    var supportsShortReports: Bool { usagePairs.contains(.hidppShort) }
    var isBLE: Bool { usagePairs.contains(.hidppBLE) || transport.localizedCaseInsensitiveContains("bluetooth") }

    /// Short name used in log lines.
    var tag: String { "\(product)#\(registryID % 100_000)" }

    var summary: String {
        "\(product) (PID 0x\(hex16(UInt16(truncatingIfNeeded: productID))), \(transport), registry ID \(registryID))"
    }
}

/// `HIDTransport` over an `IOHIDDevice`, opened non-exclusively so the cursor
/// and all other buttons keep working.
@MainActor
final class IOKitTransport: HIDTransport {
    enum Failure: Error, CustomStringConvertible {
        case notPermitted
        case openFailed(IOReturn)
        case sendFailed(IOReturn)
        case notOpen

        var description: String {
            switch self {
            case .notPermitted: return "not permitted (grant Input Monitoring)"
            case .openFailed(let r): return "IOHIDDeviceOpen failed: \(ioReturnString(r))"
            case .sendFailed(let r): return "IOHIDDeviceSetReport failed: \(ioReturnString(r))"
            case .notOpen: return "device is not open"
            }
        }
    }

    let device: IOHIDDevice
    let info: HIDInterfaceInfo
    var onInputReport: (@MainActor ([UInt8]) -> Void)?
    var supportsShortReports: Bool { info.supportsShortReports }
    private(set) var isOpen = false

    private let bufferSize: Int
    /// Owned for the transport's whole lifetime: IOKit writes into it.
    private let buffer: UnsafeMutablePointer<UInt8>
    private var notedMissingReportID = false

    init(device: IOHIDDevice, info: HIDInterfaceInfo) {
        self.device = device
        self.info = info
        bufferSize = max(64, info.maxInputReportSize)
        buffer = .allocate(capacity: bufferSize)
        buffer.initialize(repeating: 0, count: bufferSize)
    }

    deinit {
        IOHIDDeviceRegisterInputReportCallback(device, buffer, bufferSize, nil, nil)
        buffer.deallocate()
    }

    func open() throws {
        guard !isOpen else { return }
        let r = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard r == ioSuccess else {
            throw r == ioNotPermitted ? Failure.notPermitted : Failure.openFailed(r)
        }
        isOpen = true
        // Input-report callbacks only fire for a device scheduled on a run loop.
        // (A started DeviceWatcher schedules its devices too; adding the same
        // run loop and mode twice is harmless.)
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, buffer, bufferSize, { context, _, _, _, reportID, report, length in
            guard let context else { return }
            let transport = Unmanaged<IOKitTransport>.fromOpaque(context).takeUnretainedValue()
            let bytes = Array(UnsafeBufferPointer(start: report, count: max(0, length)))
            MainActor.assumeIsolated {
                transport.received(bytes, reportID: reportID)
            }
        }, context)
    }

    private func received(_ raw: [UInt8], reportID: UInt32) {
        var bytes = raw
        // GestureCore expects byte 0 to be the report ID.
        let id = UInt8(truncatingIfNeeded: reportID)
        if reportID != 0 && bytes.first != id {
            bytes.insert(id, at: 0)
            if !notedMissingReportID {
                notedMissingReportID = true
                Log.debug("[\(info.tag)] input reports arrive without their report ID; prepending it")
            }
        }
        onInputReport?(bytes)
    }

    /// `report` includes the report ID as byte 0, as IOKit expects for numbered reports.
    func send(_ report: [UInt8]) throws {
        guard isOpen, let id = report.first else { throw Failure.notOpen }
        let r = report.withUnsafeBufferPointer {
            IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(id), $0.baseAddress!, $0.count)
        }
        guard r == ioSuccess else { throw Failure.sendFailed(r) }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        IOHIDDeviceRegisterInputReportCallback(device, buffer, bufferSize, nil, nil)
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    }
}
