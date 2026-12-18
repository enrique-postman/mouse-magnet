import Foundation
import GestureCore
import IOKit
import IOKit.hid

/// Finds Logitech HID++ interfaces and reports them appearing and disappearing.
/// Matches on usage pairs, never on product IDs.
@MainActor
final class DeviceWatcher {
    struct Interface {
        let id: UInt64
        let device: IOHIDDevice
        let info: HIDInterfaceInfo
    }

    enum Scope {
        /// HID++ interfaces only (0xFF00/0x0002 and 0xFF43/0x0202).
        case hidpp
        /// Every Logitech HID interface, for `list --all`.
        case allLogitech
    }

    var onMatch: ((Interface) -> Void)?
    var onRemove: ((UInt64) -> Void)?

    private let manager: IOHIDManager
    private var known: [UInt64: IOHIDDevice] = [:]
    private var started = false

    init(scope: Scope = .hidpp) {
        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [[String: Any]]
        switch scope {
        case .hidpp:
            matching = [UsagePair.hidppLong, UsagePair.hidppBLE].map {
                [kIOHIDVendorIDKey: HIDPP.vendorID, kIOHIDDeviceUsagePageKey: $0.page, kIOHIDDeviceUsageKey: $0.usage]
            }
        case .allLogitech:
            matching = [[kIOHIDVendorIDKey: HIDPP.vendorID]]
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching as CFArray)
    }

    /// Interfaces present right now, without starting the watcher.
    func currentInterfaces() -> [Interface] {
        guard let set = IOHIDManagerCopyDevices(manager) else { return [] }
        return (set as NSSet).allObjects
            .map { $0 as! IOHIDDevice }
            .map { Interface(id: HIDInterfaceInfo(device: $0).registryID, device: $0, info: HIDInterfaceInfo(device: $0)) }
            .sorted { $0.id < $1.id }
    }

    /// Delivers callbacks on the main run loop, starting with every interface
    /// already present.
    func start() {
        guard !started else { return }
        started = true
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            guard let context else { return }
            let watcher = Unmanaged<DeviceWatcher>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { watcher.matched(device) }
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context else { return }
            let watcher = Unmanaged<DeviceWatcher>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { watcher.removed(device) }
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    }

    private func matched(_ device: IOHIDDevice) {
        let info = HIDInterfaceInfo(device: device)
        guard known[info.registryID] == nil else { return }
        known[info.registryID] = device
        onMatch?(Interface(id: info.registryID, device: device, info: info))
    }

    private func removed(_ device: IOHIDDevice) {
        // The service may already be gone, so look the device up instead of
        // asking IOKit for its registry ID.
        guard let id = known.first(where: { CFEqual($0.value, device) })?.key else { return }
        known[id] = nil
        onRemove?(id)
    }
}
