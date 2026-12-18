import ApplicationServices
import Foundation
import IOKit.hid

enum Permissions {
    enum Status: String {
        case granted, denied, unknown
    }

    /// Input Monitoring (kIOHIDRequestTypeListenEvent).
    static func inputMonitoring() -> Status {
        let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        if access == kIOHIDAccessTypeGranted { return .granted }
        if access == kIOHIDAccessTypeDenied { return .denied }
        return .unknown
    }

    /// Shows the system prompt the first time; afterwards only System Settings can change it.
    @discardableResult
    static func requestInputMonitoring() -> Bool {
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    /// Accessibility (needed only to post keystrokes).
    static func accessibilityTrusted(prompt: Bool) -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static var executablePath: String {
        URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path
    }

    static var inputMonitoringHelp: String {
        """
        macOS refused access to the mouse's HID interface. Open System Settings → \
        Privacy & Security → Input Monitoring and enable the app that runs gesturebtn \
        (your terminal app, or \(executablePath) when it runs as a LaunchAgent), then restart it. \
        If the switch is missing or greyed out, a device-management profile may be blocking it.
        """
    }

    static var accessibilityHelp: String {
        """
        Keystroke actions need the Accessibility permission. Open System Settings → \
        Privacy & Security → Accessibility and enable the app that runs gesturebtn \
        (your terminal app, or \(executablePath) when it runs as a LaunchAgent).
        """
    }
}
