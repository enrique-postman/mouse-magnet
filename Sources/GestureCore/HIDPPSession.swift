/// Request/response matching over one HID interface.
///
/// - One request in flight per device index; others queue.
/// - Each request times out (default 2 s) and is retried once on timeout.
/// - Reports that don't answer the pending request go to `onNotification`
///   (device events with software ID 0, receiver notifications such as 0x41).
@MainActor
public final class HIDPPSession {
    public enum Direction: Sendable { case sent, received }

    public let transport: HIDTransport
    public let softwareID: UInt8
    public var defaultTimeout: Duration
    public var defaultRetries: Int

    /// Unsolicited reports: HID++ 2.0 events and HID++ 1.0 receiver notifications.
    public var onNotification: ((HIDPPPacket) -> Void)?
    /// Every raw report sent or received, for `--verbose` / `--raw` logging.
    public var onTraffic: ((Direction, [UInt8]) -> Void)?

    public private(set) var isClosed = false

    private struct Pending {
        let token: Int
        let request: HIDPPPacket
        let continuation: CheckedContinuation<HIDPPPacket, Error>
        var timeoutTask: Task<Void, Never>?
    }

    private var pending: [UInt8: Pending] = [:]
    private var busy: Set<UInt8> = []
    private var waiters: [UInt8: [CheckedContinuation<Void, Never>]] = [:]
    private var nextToken = 0

    public init(
        transport: HIDTransport,
        softwareID: UInt8 = HIDPP.defaultSoftwareID,
        timeout: Duration = .seconds(2),
        retries: Int = 1
    ) {
        precondition(softwareID & 0x0F != 0, "software ID must be non-zero")
        self.transport = transport
        self.softwareID = softwareID & 0x0F
        self.defaultTimeout = timeout
        self.defaultRetries = retries
        transport.onInputReport = { [weak self] bytes in
            self?.handleInputReport(bytes)
        }
    }

    /// Sends a long HID++ 2.0 request and returns the response's 16 parameter bytes.
    public func request(
        device: UInt8,
        feature: UInt8,
        function: UInt8,
        params: [UInt8] = [],
        timeout: Duration? = nil,
        retries: Int? = nil
    ) async throws -> [UInt8] {
        let packet = HIDPPPacket(
            reportID: HIDPP.longReportID,
            deviceIndex: device,
            featureIndex: feature,
            functionID: function,
            softwareID: softwareID,
            params: params
        )
        return try await send(packet, timeout: timeout, retries: retries).params
    }

    /// Sends any packet and waits for its response (or error).
    public func send(_ packet: HIDPPPacket, timeout: Duration? = nil, retries: Int? = nil) async throws -> HIDPPPacket {
        if packet.reportID == HIDPP.shortReportID && !transport.supportsShortReports {
            throw HIDPPError.shortReportsUnsupported
        }
        let device = packet.deviceIndex
        await acquire(device)
        defer { release(device) }

        let maxRetries = retries ?? defaultRetries
        var attempt = 0
        while true {
            do {
                return try await sendOnce(packet, timeout: timeout ?? defaultTimeout)
            } catch HIDPPError.timeout where attempt < maxRetries {
                attempt += 1
            }
        }
    }

    /// Fails every pending and queued request. Call when the interface goes away.
    public func close() {
        guard !isClosed else { return }
        isClosed = true
        let all = pending
        pending.removeAll()
        for (_, p) in all {
            p.timeoutTask?.cancel()
            p.continuation.resume(throwing: HIDPPError.transportClosed)
        }
    }

    // MARK: - Internals

    private func sendOnce(_ packet: HIDPPPacket, timeout: Duration) async throws -> HIDPPPacket {
        if isClosed { throw HIDPPError.transportClosed }
        let device = packet.deviceIndex
        nextToken += 1
        let token = nextToken

        return try await withCheckedThrowingContinuation { continuation in
            pending[device] = Pending(token: token, request: packet, continuation: continuation)
            let bytes = packet.encoded()
            onTraffic?(.sent, bytes)
            do {
                try transport.send(bytes)
            } catch {
                finish(device: device, token: token, with: .failure(error))
                return
            }
            // The response may already have arrived synchronously.
            guard pending[device]?.token == token else { return }
            pending[device]?.timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                self?.finish(device: device, token: token, with: .failure(HIDPPError.timeout))
            }
        }
    }

    private func finish(device: UInt8, token: Int, with result: Result<HIDPPPacket, Error>) {
        guard let p = pending[device], p.token == token else { return }
        pending[device] = nil
        p.timeoutTask?.cancel()
        p.continuation.resume(with: result)
    }

    func handleInputReport(_ bytes: [UInt8]) {
        onTraffic?(.received, bytes)
        guard let packet = HIDPPPacket.decode(bytes) else { return }

        if let p = pending[packet.deviceIndex] {
            if let error = packet.error(for: p.request) {
                finish(device: packet.deviceIndex, token: p.token, with: .failure(error))
                return
            }
            if packet.isResponse(to: p.request) {
                finish(device: packet.deviceIndex, token: p.token, with: .success(packet))
                return
            }
        }
        // Errors for requests we no longer wait for are dropped.
        if packet.isError { return }
        onNotification?(packet)
    }

    private func acquire(_ device: UInt8) async {
        if busy.insert(device).inserted { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            waiters[device, default: []].append(c)
        }
    }

    private func release(_ device: UInt8) {
        if var queue = waiters[device], !queue.isEmpty {
            let next = queue.removeFirst()
            waiters[device] = queue.isEmpty ? nil : queue
            next.resume() // ownership passes straight to the next waiter
        } else {
            busy.remove(device)
        }
    }
}
