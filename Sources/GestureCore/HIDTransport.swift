/// A HID interface that carries HID++ reports.
///
/// Reports always include the report ID as byte 0, in both directions. Transports
/// normalize whatever the OS does so `GestureCore` never has to care.
@MainActor
public protocol HIDTransport: AnyObject {
    /// False for BLE (usage 0xFF43/0x0202), which only carries long reports.
    var supportsShortReports: Bool { get }
    /// Called on the main actor for every input report.
    var onInputReport: (@MainActor ([UInt8]) -> Void)? { get set }
    func send(_ report: [UInt8]) throws
    func close()
}
