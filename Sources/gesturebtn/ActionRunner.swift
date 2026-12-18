import ApplicationServices
import CoreGraphics
import Foundation
import GestureCore

/// Runs configured actions without blocking the main run loop.
@MainActor
final class ActionRunner {
    /// A second trigger of the same action inside this window is ignored.
    var rateLimit: Duration = .milliseconds(150)

    private let clock = ContinuousClock()
    private var lastRun: [String: ContinuousClock.Instant] = [:]
    private var warnedAccessibility = false

    func run(_ action: Action, trigger: String) {
        let key = action.description
        let now = clock.now
        if let last = lastRun[key], now - last < rateLimit {
            Log.debug("\(trigger): skipped \(action) (rate limit)")
            return
        }
        lastRun[key] = now
        Log.info("\(trigger) → \(action)")

        switch action {
        case .shell(let command):
            launch("/bin/zsh", ["-lc", command], label: "shell")
        case .openApp(let name, let bundleID):
            if let name {
                launch("/usr/bin/open", ["-a", name], label: "openApp")
            } else if let bundleID {
                launch("/usr/bin/open", ["-b", bundleID], label: "openApp")
            }
        case .keystroke(_, let keyCode, let modifiers):
            postKeystroke(keyCode: keyCode, modifiers: modifiers)
        }
    }

    /// Detached child process; its output goes to our stderr (the log file under launchd).
    private func launch(_ executable: String, _ arguments: [String], label: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.standardError
        process.standardError = FileHandle.standardError
        process.terminationHandler = { p in
            if p.terminationStatus != 0 {
                Log.warning("\(label) exited with status \(p.terminationStatus): \(arguments.last ?? "")")
            }
        }
        do {
            try process.run()
        } catch {
            Log.error("\(label): could not start \(executable): \(error.localizedDescription)")
        }
    }

    private func postKeystroke(keyCode: UInt16, modifiers: [Modifier]) {
        guard Permissions.accessibilityTrusted(prompt: false) else {
            if !warnedAccessibility {
                warnedAccessibility = true
                Log.warning(Permissions.accessibilityHelp)
            }
            return
        }
        var flags: CGEventFlags = []
        for m in modifiers {
            switch m {
            case .cmd: flags.insert(.maskCommand)
            case .ctrl: flags.insert(.maskControl)
            case .opt: flags.insert(.maskAlternate)
            case .shift: flags.insert(.maskShift)
            case .fn: flags.insert(.maskSecondaryFn)
            }
        }
        // Real keyboards send arrow keys with these set; some shortcuts
        // (e.g. ctrl+arrow for Spaces) don't fire without them.
        if KeyCodes.isArrow(keyCode) {
            flags.insert(.maskNumericPad)
            flags.insert(.maskSecondaryFn)
        }
        let source = CGEventSource(stateID: .hidSystemState)
        for keyDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: keyDown) else {
                Log.error("keystroke: could not create key event")
                return
            }
            event.flags = flags
            event.post(tap: .cghidEventTap)
        }
    }
}
