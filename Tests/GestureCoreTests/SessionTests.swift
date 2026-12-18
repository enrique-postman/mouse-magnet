import Testing
@testable import GestureCore

/// A transport whose replies come from a closure, delivered asynchronously
/// like real input reports.
@MainActor
final class MockTransport: HIDTransport {
    var supportsShortReports = true
    var onInputReport: (@MainActor ([UInt8]) -> Void)?
    var sent: [[UInt8]] = []
    /// Returns the reports to deliver in reply to one sent report.
    var responder: ([UInt8]) -> [[UInt8]] = { _ in [] }

    func send(_ report: [UInt8]) throws {
        sent.append(report)
        let replies = responder(report)
        Task { @MainActor in
            for r in replies { self.onInputReport?(r) }
        }
    }

    func deliver(_ report: [UInt8]) {
        onInputReport?(report)
    }

    func close() {}
}

/// Answers HID++ requests like an MX Master 3S on one device index.
@MainActor
final class FakeMouse {
    let index: UInt8
    var asleep = false
    var cidFlags: [UInt16: UInt8] = [:]
    let reprogIndex: UInt8 = 0x09
    let nameIndex: UInt8 = 0x03
    let controls: [[UInt8]] = [
        [0x00, 0x50, 0x00, 0x38, 0x01, 0x01, 0x01, 0x00, 0x00], // left
        [0x00, 0x51, 0x00, 0x39, 0x01, 0x02, 0x01, 0x00, 0x00], // right
        [0x00, 0x52, 0x00, 0x3A, 0x31, 0x03, 0x02, 0x00, 0x00], // middle
        [0x00, 0x53, 0x00, 0x3C, 0x31, 0x00, 0x02, 0x00, 0x00], // back
        [0x00, 0xC3, 0x00, 0xA9, 0x30, 0x00, 0x03, 0x00, 0x01], // gesture (divert + rawXY)
    ]

    init(index: UInt8) { self.index = index }

    func respond(_ req: [UInt8]) -> [[UInt8]] {
        guard req.count >= 4, req[1] == index else { return [] }
        if asleep { return [[0x10, index, 0x8F, req[2], req[3], 0x09, 0x00]] }
        let feature = req[2], function = req[3] >> 4
        var params = [UInt8](repeating: 0, count: 16)
        switch (feature, function) {
        case (0x00, 0): // getFeature
            let id = (UInt16(req[4]) << 8) | UInt16(req[5])
            params[0] = [0x1B04: reprogIndex, 0x0005: nameIndex][id] ?? 0
        case (0x00, 1): // ping
            params[0] = 4; params[1] = 5; params[2] = req[6]
        case (nameIndex, 0):
            params[0] = 12
        case (nameIndex, 1):
            let name = Array("MX Master 3S".utf8)
            let start = Int(req[4])
            for (i, c) in name.dropFirst(start).prefix(16).enumerated() { params[i] = c }
        case (reprogIndex, 0):
            params[0] = UInt8(controls.count)
        case (reprogIndex, 1):
            let i = Int(req[4])
            guard i < controls.count else { return [error20(req, 2)] }
            for (j, b) in controls[i].enumerated() { params[j] = b }
        case (reprogIndex, 2):
            let cid = (UInt16(req[4]) << 8) | UInt16(req[5])
            params[0] = req[4]; params[1] = req[5]; params[2] = cidFlags[cid] ?? 0
        case (reprogIndex, 3):
            let cid = (UInt16(req[4]) << 8) | UInt16(req[5])
            let f = req[6]
            var current = cidFlags[cid] ?? 0
            if f & 0x02 != 0 { current = (current & ~0x01) | (f & 0x01) }
            if f & 0x20 != 0 { current = (current & ~0x10) | (f & 0x10) }
            cidFlags[cid] = current
            params[0] = req[4]; params[1] = req[5]; params[2] = f
        default:
            return [error20(req, 7)]
        }
        return [[0x11, index, req[2], req[3]] + params]
    }

    func error20(_ req: [UInt8], _ code: UInt8) -> [UInt8] {
        [0x11, index, 0xFF, req[2], req[3], code] + [UInt8](repeating: 0, count: 14)
    }
}

/// A Bolt-like receiver: answers 0xFF with a HID++ 1.0 error, unknown slots with
/// "unknown device", and forwards to paired mice.
@MainActor
func receiverResponder(_ mice: [FakeMouse]) -> ([UInt8]) -> [[UInt8]] {
    { req in
        if let mouse = mice.first(where: { $0.index == req[1] }) { return mouse.respond(req) }
        let code: UInt8 = req[1] == 0xFF ? 0x01 : 0x08
        return [[0x10, req[1], 0x8F, req[2], req[3], code, 0x00]]
    }
}

@MainActor
@Suite struct SessionTests {
    @Test func matchesResponse() async throws {
        let t = MockTransport()
        let mouse = FakeMouse(index: 0xFF)
        t.responder = mouse.respond
        let s = HIDPPSession(transport: t)
        let r = try await s.request(device: 0xFF, feature: 0x00, function: 0, params: [0x1B, 0x04])
        #expect(r[0] == 0x09)
        #expect(t.sent == [bytes("11 FF 00 0A 1B 04")])
    }

    @Test func eventsGoToNotificationsNotToPendingRequest() async throws {
        let t = MockTransport()
        var notifications: [HIDPPPacket] = []
        t.responder = { req in
            // An event for the same feature arrives before the real response.
            [bytes("11 FF 09 00 00 C3"), [0x11, 0xFF, 0x09, req[3], 0x00, 0xC3, 0x03] + [UInt8](repeating: 0, count: 13)]
        }
        let s = HIDPPSession(transport: t)
        s.onNotification = { notifications.append($0) }
        let r = try await s.request(device: 0xFF, feature: 0x09, function: 3, params: [0x00, 0xC3, 0x03])
        #expect(Array(r.prefix(3)) == [0x00, 0xC3, 0x03])
        try await Task.sleep(for: .milliseconds(10))
        #expect(notifications.count == 1)
        #expect(notifications.first?.isEvent == true)
    }

    @Test func hidpp20ErrorThrows() async {
        let t = MockTransport()
        t.responder = { req in [[0x11, req[1], 0xFF, req[2], req[3], 0x02] + [UInt8](repeating: 0, count: 14)] }
        let s = HIDPPSession(transport: t)
        await #expect(throws: HIDPPError.hidpp20(code: 2)) {
            _ = try await s.request(device: 0xFF, feature: 0x09, function: 3)
        }
    }

    @Test func receiverErrorThrows() async {
        let t = MockTransport()
        t.responder = { req in [[0x10, req[1], 0x8F, req[2], req[3], 0x09, 0x00]] }
        let s = HIDPPSession(transport: t)
        await #expect(throws: HIDPPError.hidpp10(code: 9)) {
            _ = try await s.request(device: 0x02, feature: 0x09, function: 3)
        }
    }

    @Test func errorForOtherRequestIsIgnored() async throws {
        let t = MockTransport()
        t.responder = { req in
            [[0x11, req[1], 0xFF, 0x05, 0x1A, 0x02] + [UInt8](repeating: 0, count: 14), // other request's error
             [0x11, req[1], req[2], req[3], 0x07] + [UInt8](repeating: 0, count: 15)]
        }
        let s = HIDPPSession(transport: t)
        let r = try await s.request(device: 0xFF, feature: 0x09, function: 0)
        #expect(r[0] == 0x07)
    }

    @Test func timesOutAndRetriesOnce() async {
        let t = MockTransport()
        let s = HIDPPSession(transport: t, timeout: .milliseconds(30), retries: 1)
        await #expect(throws: HIDPPError.timeout) {
            _ = try await s.request(device: 0xFF, feature: 0x00, function: 1)
        }
        #expect(t.sent.count == 2)
    }

    @Test func retrySucceedsAfterOneTimeout() async throws {
        let t = MockTransport()
        var calls = 0
        t.responder = { req in
            calls += 1
            return calls == 1 ? [] : [[0x11, req[1], req[2], req[3], 0x42] + [UInt8](repeating: 0, count: 15)]
        }
        let s = HIDPPSession(transport: t, timeout: .milliseconds(30), retries: 1)
        let r = try await s.request(device: 0xFF, feature: 0x00, function: 0)
        #expect(r[0] == 0x42)
        #expect(calls == 2)
    }

    @Test func queuesConcurrentRequestsPerDevice() async throws {
        let t = MockTransport()
        var inFlight = 0
        var maxInFlight = 0
        t.responder = { req in
            inFlight += 1
            maxInFlight = max(maxInFlight, inFlight)
            let reply = [0x11, req[1], req[2], req[3], req[4]] + [UInt8](repeating: 0, count: 15)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(5))
                inFlight -= 1
                t.deliver(reply)
            }
            return []
        }
        let s = HIDPPSession(transport: t)
        async let a = s.request(device: 0xFF, feature: 0x00, function: 0, params: [1])
        async let b = s.request(device: 0xFF, feature: 0x00, function: 0, params: [2])
        async let c = s.request(device: 0xFF, feature: 0x00, function: 0, params: [3])
        let results = try await [a[0], b[0], c[0]]
        #expect(results == [1, 2, 3])
        #expect(maxInFlight == 1)
    }

    @Test func otherDeviceIndexDoesNotCompleteRequest() async throws {
        let t = MockTransport()
        t.responder = { req in
            [[0x11, 0x02, req[2], req[3], 0x99] + [UInt8](repeating: 0, count: 15),
             [0x11, req[1], req[2], req[3], 0x01] + [UInt8](repeating: 0, count: 15)]
        }
        let s = HIDPPSession(transport: t)
        let r = try await s.request(device: 0x01, feature: 0x00, function: 0)
        #expect(r[0] == 0x01)
    }

    @Test func closeFailsPendingRequest() async {
        let t = MockTransport()
        let s = HIDPPSession(transport: t, timeout: .seconds(5))
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(10))
            s.close()
        }
        await #expect(throws: HIDPPError.transportClosed) {
            _ = try await s.request(device: 0xFF, feature: 0x00, function: 0)
        }
    }

    @Test func refusesShortReportsOnBLE() async {
        let t = MockTransport()
        t.supportsShortReports = false
        let s = HIDPPSession(transport: t)
        await #expect(throws: HIDPPError.shortReportsUnsupported) {
            _ = try await s.send(HIDPPPacket(shortDeviceIndex: 0xFF, subID: 0x81, address: 0x00))
        }
    }
}

@MainActor
@Suite struct DiscoveryTests {
    @Test func findsDirectBLEDevice() async throws {
        let t = MockTransport()
        t.supportsShortReports = false
        let mouse = FakeMouse(index: 0xFF)
        t.responder = mouse.respond
        let d = DeviceDiscovery(session: HIDPPSession(transport: t))
        let kind = await d.classifyInterface()
        #expect(kind == .direct(deviceIndex: 0xFF, version: ProtocolVersion(major: 4, minor: 5)))
        let found = await d.findGestureDevices(kind: kind)
        #expect(found.count == 1)
        #expect(found.first?.name == "MX Master 3S")
        #expect(found.first?.reprogIndex == 0x09)
        #expect(found.first?.gestureControl?.rawXYCapable == true)
        #expect(found.first?.wirelessStatusIndex == nil)
    }

    @Test func findsMouseInReceiverSlot() async throws {
        let t = MockTransport()
        let mouse = FakeMouse(index: 0x03)
        t.responder = receiverResponder([mouse])
        let d = DeviceDiscovery(session: HIDPPSession(transport: t))
        let kind = await d.classifyInterface()
        #expect(kind == .receiver)
        var log: [String] = []
        let found = await d.findGestureDevices(kind: kind, log: { log.append($0) })
        #expect(found.map(\.deviceIndex) == [0x03])
        #expect(log.count == 2) // slots 1 and 2 are empty
    }

    @Test func sleepingMouseIsSkipped() async {
        let t = MockTransport()
        let mouse = FakeMouse(index: 0x01)
        mouse.asleep = true
        t.responder = receiverResponder([mouse])
        let d = DeviceDiscovery(session: HIDPPSession(transport: t))
        #expect(await d.findGestureDevices(kind: .receiver).isEmpty)
    }

    @Test func divertAndRestoreRoundTrip() async throws {
        let t = MockTransport()
        let mouse = FakeMouse(index: 0x01)
        t.responder = receiverResponder([mouse])
        let reprog = ReprogControls(session: HIDPPSession(transport: t), device: 0x01, featureIndex: mouse.reprogIndex)

        let echo = try await reprog.setReporting(cid: 0xC3, divert: true, rawXY: true)
        #expect(echo.flags == 0x33)
        var state = try await reprog.reporting(cid: 0xC3)
        #expect(state.diverted && state.rawXYDiverted)

        try await reprog.setReporting(cid: 0xC3, divert: true, rawXY: false)
        state = try await reprog.reporting(cid: 0xC3)
        #expect(state.diverted && !state.rawXYDiverted)

        try await reprog.setReporting(cid: 0xC3, divert: false)
        state = try await reprog.reporting(cid: 0xC3)
        #expect(!state.diverted && !state.rawXYDiverted)
        #expect(t.sent.last.map { Array($0.prefix(7)) } == [0x11, 0x01, 0x09, 0x2A, 0x00, 0xC3, 0x00])
    }
}
