import Foundation
import GestureCore
import os

/// Timestamped lines on stderr (launchd sends them to the log file) plus the
/// unified log (`log stream --predicate 'subsystem == "com.local.gesturebtn"'`).
enum Log {
    nonisolated(unsafe) static var level: LogLevel = .info
    /// Hex dump of every HID++ report sent and received.
    nonisolated(unsafe) static var traffic = false

    private static let logger = Logger(subsystem: "com.local.gesturebtn", category: "main")
    private static let lock = NSLock()
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func debug(_ message: @autoclosure () -> String) { write(.debug, message) }
    static func info(_ message: @autoclosure () -> String) { write(.info, message) }
    static func warning(_ message: @autoclosure () -> String) { write(.warning, message) }
    static func error(_ message: @autoclosure () -> String) { write(.error, message) }

    static func traffic(_ interface: String, _ direction: HIDPPSession.Direction, _ bytes: [UInt8]) {
        guard traffic else { return }
        let arrow = direction == .sent ? "TX" : "RX"
        emit(.debug, "[\(interface)] \(arrow) \(hexBytes(bytes))")
    }

    private static func write(_ level: LogLevel, _ message: () -> String) {
        guard level >= Self.level else { return }
        emit(level, message())
    }

    private static func emit(_ level: LogLevel, _ message: String) {
        let tag: String
        let type: OSLogType
        switch level {
        case .debug: tag = "DEBUG"; type = .debug
        case .info: tag = "INFO "; type = .info
        case .warning: tag = "WARN "; type = .default
        case .error: tag = "ERROR"; type = .error
        }
        lock.lock()
        let line = "\(formatter.string(from: Date())) \(tag) \(message)\n"
        lock.unlock()
        FileHandle.standardError.write(Data(line.utf8))
        logger.log(level: type, "\(message, privacy: .public)")
    }
}
