import Foundation
import GestureCore

/// Keeps the gesture button diverted across reconnects and turns its events
/// into actions.
///
///     waitingForInterface ──interface appears──► probing ──divert ok──► ready
///              ▲                                   │  ▲                   │
///              └──────── last interface gone ──────┘  └── any trigger ────┤
///                                                  waitingForDevice ◄─────┘ unreachable / link down
///
/// Re-init triggers: interface appears/disappears, receiver 0x41 link-up,
/// 0x1D4B wireless status event, Mac wake, watchdog. Triggers are debounced.
@MainActor
final class DeviceController {
    enum State: String {
        case waitingForInterface, probing, waitingForDevice, ready
    }

    /// Called for each gesture-button edge; on release with gestures on, with the gesture.
    var onEdge: ((ButtonStateTracker.Edge, Gesture?) -> Void)?
    /// Called each time the button is (re)diverted.
    var onReady: ((String) -> Void)?

    private(set) var state: State = .waitingForInterface {
        didSet {
            if state != oldValue { Log.debug("state: \(oldValue.rawValue) → \(state.rawValue)") }
        }
    }

    private final class OpenInterface {
        let info: HIDInterfaceInfo
        let transport: IOKitTransport
        let session: HIDPPSession
        var kind: InterfaceKind?
        var receiverNotificationsChecked = false

        init(info: HIDInterfaceInfo, transport: IOKitTransport, session: HIDPPSession) {
            self.info = info
            self.transport = transport
            self.session = session
        }
    }

    private struct Target {
        let interfaceID: UInt64
        let report: DeviceReport
        let reprogIndex: UInt8
        let gesture: CidInfo
        let label: String
        var deviceIndex: UInt8 { report.deviceIndex }
    }

    private var config: Config
    private let actions: ActionRunner?
    private let forceGestures: Bool

    private let watcher = DeviceWatcher()
    private var power: SystemPowerObserver?
    private var interfaces: [UInt64: OpenInterface] = [:]
    private var unopened: [UInt64: DeviceWatcher.Interface] = [:]
    private var openRetry: Task<Void, Never>?
    private var target: Target?
    private var tracker = ButtonStateTracker()
    private var classifier: GestureClassifier

    private var reinitTimer: Task<Void, Never>?
    private var reinitRunning = false
    private var reinitAgain: String?
    private var watchdog: Task<Void, Never>?
    private var stopped = false

    /// - Parameters:
    ///   - actions: nil in `monitor` mode (print only).
    ///   - forceGestures: `monitor --gestures`.
    init(config: Config, actions: ActionRunner?, forceGestures: Bool = false) {
        self.config = config
        self.actions = actions
        self.forceGestures = forceGestures
        classifier = GestureClassifier(threshold: config.gestures.threshold)
    }

    private var gesturesWanted: Bool { forceGestures || config.gestures.enabled }

    private var gesturesActive: Bool {
        gesturesWanted && (target?.gesture.rawXYCapable ?? false)
    }

    // MARK: - Lifecycle

    func start() {
        watcher.onMatch = { [weak self] in self?.interfaceAppeared($0) }
        watcher.onRemove = { [weak self] in self?.interfaceRemoved($0) }
        watcher.start()
        power = SystemPowerObserver { [weak self] in
            Log.info("Mac woke from sleep")
            self?.scheduleReinit("system wake", delay: .milliseconds(1500))
        }
        if power == nil { Log.warning("could not register for sleep/wake notifications") }
        startWatchdog()
        Log.info("watching for Logitech HID++ interfaces")
    }

    /// Best-effort undivert, then close everything. The caller caps the time.
    func stop() async {
        stopped = true
        watchdog?.cancel()
        reinitTimer?.cancel()
        openRetry?.cancel()
        if let t = target, let iface = interfaces[t.interfaceID] {
            let reprog = ReprogControls(session: iface.session, device: t.deviceIndex, featureIndex: t.reprogIndex,
                                        timeout: .seconds(2), retries: 0)
            do {
                try await reprog.setReporting(cid: ControlID.gestureButton, divert: false, rawXYCapable: t.gesture.rawXYCapable)
                Log.info("restored the gesture button on \(t.label)")
            } catch {
                Log.warning("could not restore the gesture button (\(error)); it stays inactive until the mouse reconnects")
            }
        }
        for iface in interfaces.values {
            iface.session.close()
            iface.transport.close()
        }
        interfaces.removeAll()
    }

    /// SIGHUP: apply a reloaded config.
    func apply(_ newConfig: Config) {
        let hadGestures = gesturesWanted
        let oldWatchdog = config.watchdogSeconds
        config = newConfig
        classifier.threshold = newConfig.gestures.threshold
        if newConfig.watchdogSeconds != oldWatchdog { startWatchdog() }
        Log.info("config reloaded")
        if gesturesWanted != hadGestures && target != nil {
            scheduleReinit("gesture mode changed", delay: .zero)
        }
    }

    // MARK: - Interfaces

    private func interfaceAppeared(_ iface: DeviceWatcher.Interface) {
        guard interfaces[iface.id] == nil else { return }
        Log.info("HID++ interface appeared: \(iface.info.summary)")
        open(iface, isRetry: false)
    }

    private func open(_ iface: DeviceWatcher.Interface, isRetry: Bool) {
        let transport = IOKitTransport(device: iface.device, info: iface.info)
        do {
            try transport.open()
        } catch {
            unopened[iface.id] = iface
            if !isRetry {
                Log.error("cannot open \(iface.info.tag): \(error)")
                if case IOKitTransport.Failure.notPermitted = error {
                    Permissions.requestInputMonitoring()
                    Log.error(Permissions.inputMonitoringHelp)
                }
            }
            scheduleOpenRetry()
            return
        }
        unopened[iface.id] = nil
        if isRetry { Log.info("opened \(iface.info.tag) on retry") }

        let session = HIDPPSession(transport: transport)
        let tag = iface.info.tag
        let id = iface.id
        session.onTraffic = { direction, bytes in Log.traffic(tag, direction, bytes) }
        session.onNotification = { [weak self] packet in self?.handleNotification(packet, from: id) }
        interfaces[id] = OpenInterface(info: iface.info, transport: transport, session: session)
        if state == .waitingForInterface { state = .waitingForDevice }
        scheduleReinit("interface appeared")
    }

    /// Retries interfaces that failed to open (e.g. until Input Monitoring is granted).
    private func scheduleOpenRetry() {
        guard openRetry == nil else { return }
        openRetry = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard let self, !self.stopped, !self.unopened.isEmpty else { break }
                for iface in Array(self.unopened.values) {
                    self.open(iface, isRetry: true)
                }
            }
            self?.openRetry = nil
        }
    }

    private func interfaceRemoved(_ id: UInt64) {
        unopened[id] = nil
        guard let iface = interfaces.removeValue(forKey: id) else { return }
        Log.info("HID++ interface removed: \(iface.info.summary)")
        iface.session.close()
        iface.transport.close()
        if target?.interfaceID == id {
            target = nil
            deviceLost("its HID interface went away")
        }
        if interfaces.isEmpty {
            state = .waitingForInterface
            Log.info("waiting for a Logitech HID++ interface (turn the mouse on or plug in the receiver)")
        } else if target == nil {
            // The mouse may have moved to another interface (Easy-Switch, BLE ↔ Bolt).
            scheduleReinit("interface removed")
        }
    }

    // MARK: - (Re)initialization

    func scheduleReinit(_ reason: String, delay: Duration = .milliseconds(800)) {
        guard !stopped else { return }
        Log.debug("re-init requested: \(reason)")
        if reinitRunning {
            reinitAgain = reason
            return
        }
        reinitTimer?.cancel()
        reinitTimer = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self?.runReinit(reason)
        }
    }

    private func runReinit(_ firstReason: String) async {
        reinitRunning = true
        var reason = firstReason
        while !stopped {
            await reinit(reason)
            guard let again = reinitAgain, !stopped else { break }
            reinitAgain = nil
            reason = again
            try? await Task.sleep(for: .milliseconds(300))
        }
        reinitRunning = false
    }

    private func reinit(_ reason: String) async {
        guard !interfaces.isEmpty else {
            state = .waitingForInterface
            return
        }
        // Periodic retries while the mouse is off stay out of the log.
        let quiet = reason.hasPrefix("watchdog")
        if quiet { Log.debug("initializing (\(reason))") } else { Log.info("initializing (\(reason))") }
        state = .probing

        // Fast path: the device used last time.
        if let t = target, let iface = interfaces[t.interfaceID] {
            do {
                _ = try await DeviceDiscovery(session: iface.session).ping(t.deviceIndex)
                try await divert(t, on: iface)
                return
            } catch {
                Log.debug("\(t.label): \(error)")
            }
        }

        for id in interfaces.keys.sorted() {
            guard !stopped, let iface = interfaces[id] else { continue }
            let discovery = DeviceDiscovery(session: iface.session)
            if iface.kind == nil || iface.kind?.candidateDeviceIndices.isEmpty == true {
                iface.kind = await discovery.classifyInterface()
                Log.debug("[\(iface.info.tag)] \(iface.kind!)")
            }
            guard let kind = iface.kind else { continue }
            // On every receiver, so a mouse that is asleep now still announces
            // its reconnect later.
            if kind == .receiver { await enableReceiverNotifications(iface) }
            let found = await discovery.findGestureDevices(kind: kind) { Log.debug("[\(iface.info.tag)] \($0)") }
            guard let report = found.first, let reprogIndex = report.reprogIndex, let gesture = report.gestureControl,
                  interfaces[id] != nil
            else { continue }

            let place = kind == .receiver ? "receiver slot \(report.deviceIndex)" : (iface.info.isBLE ? "Bluetooth" : iface.info.transport)
            let t = Target(interfaceID: id, report: report, reprogIndex: reprogIndex, gesture: gesture,
                           label: "\(report.name ?? "mouse") (\(place))")
            do {
                try await divert(t, on: iface)
                return
            } catch {
                Log.warning("\(t.label): could not divert the gesture button: \(error)")
            }
        }

        if state == .probing { state = .waitingForDevice }
        let message = "no reachable mouse with a divertable gesture button; waiting (move the mouse to wake it)"
        if quiet { Log.debug(message) } else { Log.info(message) }
    }

    private func divert(_ t: Target, on iface: OpenInterface) async throws {
        // Set first so events that arrive right after the echo are handled.
        target = t
        let reprog = ReprogControls(session: iface.session, device: t.deviceIndex, featureIndex: t.reprogIndex)
        let rawXY = gesturesActive
        let echo = try await reprog.setReporting(cid: ControlID.gestureButton, divert: true, rawXY: rawXY,
                                                 rawXYCapable: t.gesture.rawXYCapable)
        let readback = try? await reprog.reporting(cid: ControlID.gestureButton)
        _ = tracker.reset()
        classifier.cancel()
        state = .ready

        Log.info("ready: gesture button diverted on \(t.label)"
                 + (rawXY ? " with rawXY (gestures on; the cursor holds still while the button is held)" : ""))
        Log.debug("setCidReporting echo flags 0x\(hex8(echo.flags)); readback "
                  + (readback.map { "flags 0x\(hex8($0.flags))" } ?? "unavailable"))
        if let readback, !readback.diverted {
            Log.warning("the device reports the gesture button is not diverted after setCidReporting")
        }
        if gesturesWanted && !t.gesture.rawXYCapable {
            Log.warning("this device can't send rawXY for the gesture button; every gesture will be a tap")
        }
        onReady?(t.label)
    }

    /// Bolt receivers send 0x41 link up/down notifications only with this flag set.
    /// Read-modify-write so other flags (and "software present") stay as they are.
    private func enableReceiverNotifications(_ iface: OpenInterface) async {
        guard !iface.receiverNotificationsChecked, iface.transport.supportsShortReports else { return }
        iface.receiverNotificationsChecked = true
        do {
            let flags = try await ReceiverRegisters.notificationFlags(iface.session)
            guard flags & HIDPP.NotificationFlag.wireless == 0 else { return }
            try await ReceiverRegisters.setNotificationFlags(iface.session, flags | HIDPP.NotificationFlag.wireless)
            Log.debug("[\(iface.info.tag)] enabled receiver connection notifications")
        } catch {
            Log.warning("[\(iface.info.tag)] could not enable receiver connection notifications: \(error)")
        }
    }

    private func deviceLost(_ reason: String) {
        let dropped = tracker.reset()
        classifier.cancel()
        if !dropped.isEmpty { Log.debug("forgetting held controls: \(dropped)") }
        if state != .waitingForDevice { Log.info("mouse not reachable: \(reason)") }
        state = .waitingForDevice
    }

    // MARK: - Watchdog

    private func startWatchdog() {
        watchdog?.cancel()
        let seconds = config.watchdogSeconds
        guard seconds > 0 else { return }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled, let self else { return }
                await self.watchdogTick()
            }
        }
    }

    /// One cheap request every `watchdogSeconds`: confirms the divert while
    /// ready, retries discovery while waiting for the device.
    private func watchdogTick() async {
        guard !reinitRunning, !stopped else { return }
        switch state {
        case .ready:
            guard let t = target, let iface = interfaces[t.interfaceID] else { return }
            let reprog = ReprogControls(session: iface.session, device: t.deviceIndex, featureIndex: t.reprogIndex)
            do {
                let r = try await reprog.reporting(cid: ControlID.gestureButton)
                if !r.diverted || r.rawXYDiverted != gesturesActive {
                    Log.warning("watchdog: the gesture button's divert was reset (flags 0x\(hex8(r.flags))); restoring it")
                    scheduleReinit("watchdog: divert lost", delay: .zero)
                } else {
                    Log.debug("watchdog: divert in place")
                }
            } catch {
                deviceLost("watchdog check failed (\(error))")
            }
        case .waitingForDevice:
            scheduleReinit("watchdog retry", delay: .zero)
        case .waitingForInterface, .probing:
            break
        }
    }

    // MARK: - Events

    private func handleNotification(_ p: HIDPPPacket, from id: UInt64) {
        // Receiver (HID++ 1.0): a paired device's link went up or down.
        // [0x10, devIdx, 0x41, protocol, flags, wpidLo, wpidHi]; flags & 0x40 = link down.
        if p.reportID == HIDPP.shortReportID && p.featureIndex == HIDPP.SubID.deviceConnection {
            let linkUp = p.params[0] & 0x40 == 0
            Log.debug("receiver: device \(p.deviceIndex) link \(linkUp ? "up" : "down")")
            if let t = target, t.interfaceID == id, t.deviceIndex == p.deviceIndex {
                if linkUp {
                    Log.info("\(t.label) reconnected")
                    scheduleReinit("receiver: device reconnected", delay: .milliseconds(300))
                } else {
                    deviceLost("receiver reports the link is down")
                }
            } else if target == nil && linkUp {
                scheduleReinit("receiver: device \(p.deviceIndex) connected")
            }
            return
        }

        guard let t = target, t.interfaceID == id, p.deviceIndex == t.deviceIndex, p.isEvent else { return }

        if p.featureIndex == t.reprogIndex {
            // An event proves the divert is in place.
            if state == .waitingForDevice { state = .ready }
            switch p.functionID {
            case ReprogControls.Event.divertedButtons:
                handleButtons(ReprogControls.decodeDivertedButtons(p.params))
            case ReprogControls.Event.rawXY:
                let d = ReprogControls.decodeRawXY(p.params)
                classifier.add(dx: d.dx, dy: d.dy)
            default:
                Log.debug("unhandled 0x1B04 event: \(p)")
            }
        } else if let w = t.report.wirelessStatusIndex, p.featureIndex == w {
            Log.info("\(t.label): wireless status event [\(hexBytes(Array(p.params.prefix(3))))]")
            scheduleReinit("device reconnected (0x1D4B)", delay: .milliseconds(300))
        } else {
            Log.debug("event from \(t.label): \(p)")
            if state == .waitingForDevice { scheduleReinit("device sent an event") }
        }
    }

    private func handleButtons(_ cids: [UInt16]) {
        for edge in tracker.update(cids) {
            guard edge.cid == ControlID.gestureButton else {
                Log.debug("diverted control 0x\(hex16(edge.cid)): \(edge)")
                continue
            }
            switch edge {
            case .pressed:
                if gesturesActive {
                    classifier.begin()
                    Log.debug("gesture button pressed")
                    onEdge?(edge, nil)
                } else {
                    onEdge?(edge, nil)
                    runAction(config.gestureButton.onPress, trigger: "press")
                }
            case .released:
                if gesturesActive && classifier.isTracking {
                    let (dx, dy) = (classifier.dx, classifier.dy)
                    let gesture = classifier.end()
                    Log.debug("released: \(gesture.rawValue) (dx \(dx), dy \(dy))")
                    onEdge?(edge, gesture)
                    runAction(config.gestures[gesture], trigger: "gesture \(gesture.rawValue)")
                } else {
                    onEdge?(edge, nil)
                    runAction(config.gestureButton.onRelease, trigger: "release")
                }
            }
        }
    }

    private func runAction(_ action: Action?, trigger: String) {
        guard let actions else { return } // monitor mode
        if let action {
            actions.run(action, trigger: trigger)
        } else if trigger == "release" {
            Log.debug("release: no action configured")
        } else {
            Log.info("\(trigger): no action configured")
        }
    }
}
