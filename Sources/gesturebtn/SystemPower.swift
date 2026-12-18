import Foundation
import IOKit
import IOKit.pwr_mgt

/// Calls `onWake` when the Mac wakes from sleep. Uses IOKit power notifications,
/// which (unlike NSWorkspace) work in a process with no window-server connection.
@MainActor
final class SystemPowerObserver {
    // iokit_common_msg(…) values; the C macros aren't imported into Swift.
    private static let canSystemSleep: UInt32 = 0xE000_0270
    private static let systemWillSleep: UInt32 = 0xE000_0280
    private static let systemHasPoweredOn: UInt32 = 0xE000_0300

    private var rootPort: io_connect_t = 0
    private var notifyPort: IONotificationPortRef?
    private var notifier: io_object_t = 0
    private let onWake: () -> Void

    init?(onWake: @escaping () -> Void) {
        self.onWake = onWake
        let context = Unmanaged.passUnretained(self).toOpaque()
        rootPort = IORegisterForSystemPower(context, &notifyPort, { context, _, messageType, messageArgument in
            guard let context else { return }
            let observer = Unmanaged<SystemPowerObserver>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                observer.handle(messageType, messageArgument)
            }
        }, &notifier)
        guard rootPort != 0, let notifyPort else { return nil }
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(notifyPort).takeUnretainedValue(), .defaultMode)
    }

    private func handle(_ messageType: UInt32, _ argument: UnsafeMutableRawPointer?) {
        switch messageType {
        case Self.canSystemSleep, Self.systemWillSleep:
            // We registered, so we must answer or sleep is delayed by 30 s.
            IOAllowPowerChange(rootPort, Int(bitPattern: argument))
        case Self.systemHasPoweredOn:
            onWake()
        default:
            break
        }
    }
}
