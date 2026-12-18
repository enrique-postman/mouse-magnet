import Foundation
import GestureCore

/// One-shot commands: list, probe, restore, check-permissions, check-config.
@MainActor
enum Commands {
    // MARK: list

    static func list(all: Bool) -> Int32 {
        let watcher = DeviceWatcher(scope: all ? .allLogitech : .hidpp)
        let interfaces = watcher.currentInterfaces()
        let what = all ? "Logitech HID" : "Logitech HID++"
        guard !interfaces.isEmpty else {
            print("No \(what) interfaces found. Is the mouse on, or the receiver plugged in?")
            return 1
        }
        print("Found \(interfaces.count) \(what) interface(s):\n")
        for i in interfaces {
            let info = i.info
            print("  [\(info.registryID)] \(info.product)")
            print("      VID 0x\(hex16(UInt16(truncatingIfNeeded: info.vendorID)))  PID 0x\(hex16(UInt16(truncatingIfNeeded: info.productID)))  transport \(info.transport)"
                  + (info.locationID.map { "  location 0x" + String($0, radix: 16) } ?? ""))
            print("      usages \(info.usagePairs.map(\.description).joined(separator: ", "))"
                  + (info.isHIDPP ? "  ← HID++\(info.isBLE ? " (BLE, long reports only)" : "")" : ""))
            print("      report sizes: input \(info.maxInputReportSize), output \(info.maxOutputReportSize)")
        }
        return 0
    }

    // MARK: probe

    static func probe() async -> Int32 {
        let interfaces = DeviceWatcher().currentInterfaces()
        guard !interfaces.isEmpty else {
            print("No Logitech HID++ interfaces found. Is the mouse on, or the receiver plugged in?")
            return 1
        }
        print("Input Monitoring: \(Permissions.inputMonitoring().rawValue)\n")
        var foundGesture = false
        for iface in interfaces {
            print("Interface \(iface.info.summary)")
            print("  usages \(iface.info.usagePairs.map(\.description).joined(separator: ", "))")
            let transport = IOKitTransport(device: iface.device, info: iface.info)
            do {
                try transport.open()
            } catch {
                print("  cannot open: \(error)")
                if case IOKitTransport.Failure.notPermitted = error {
                    print("  " + Permissions.inputMonitoringHelp)
                }
                print("")
                continue
            }
            defer { transport.close() }
            let session = HIDPPSession(transport: transport)
            let tag = iface.info.tag
            session.onTraffic = { dir, bytes in Log.traffic(tag, dir, bytes) }
            session.onNotification = { p in Log.debug("[\(tag)] notification: \(p)") }
            let discovery = DeviceDiscovery(session: session)

            let kind = await discovery.classifyInterface()
            print("  kind: \(kind)")
            if kind == .receiver && transport.supportsShortReports {
                do {
                    let flags = try await ReceiverRegisters.notificationFlags(session)
                    let wireless = flags & HIDPP.NotificationFlag.wireless != 0
                    print("  receiver notification flags: 0x\(String(format: "%06X", flags)) (wireless notifications \(wireless ? "on" : "off"))")
                } catch {
                    print("  receiver notification flags: unreadable (\(error))")
                }
            }
            for index in kind.candidateDeviceIndices {
                let label = kind == .receiver ? "slot \(index)" : "device 0x\(hex8(index))"
                do {
                    let report = try await discovery.probe(device: index, fullControlTable: true)
                    printReport(report, label: label)
                    if report.hasDivertableGestureButton { foundGesture = true }
                } catch {
                    print("  \(label): \(describeProbeError(error))")
                }
            }
            print("")
        }
        if foundGesture {
            print("OK: found a divertable gesture button (CID 0x00C3).")
            return 0
        }
        print("No device with a divertable gesture button (CID 0x00C3) answered. If the mouse is asleep, move it and try again.")
        return 2
    }

    // MARK: restore

    /// Undiverts 0x00C3 on every reachable device that has it.
    static func restore() async -> Int32 {
        let interfaces = DeviceWatcher().currentInterfaces()
        var restored = 0
        var failed = 0
        for iface in interfaces {
            let transport = IOKitTransport(device: iface.device, info: iface.info)
            do {
                try transport.open()
            } catch {
                print("\(iface.info.tag): cannot open: \(error)")
                failed += 1
                continue
            }
            defer { transport.close() }
            let session = HIDPPSession(transport: transport)
            let tag = iface.info.tag
            session.onTraffic = { dir, bytes in Log.traffic(tag, dir, bytes) }
            let discovery = DeviceDiscovery(session: session)
            let kind = await discovery.classifyInterface()
            for report in await discovery.findGestureDevices(kind: kind, stopAtFirst: false) {
                guard let reprogIndex = report.reprogIndex, let gesture = report.gestureControl else { continue }
                let reprog = ReprogControls(session: session, device: report.deviceIndex, featureIndex: reprogIndex)
                do {
                    try await reprog.setReporting(cid: ControlID.gestureButton, divert: false, rawXYCapable: gesture.rawXYCapable)
                    print("Restored the gesture button on \(report.label) via \(iface.info.product).")
                    restored += 1
                } catch {
                    print("Could not restore \(report.label): \(error)")
                    failed += 1
                }
            }
        }
        if restored == 0 && failed == 0 {
            print("No reachable mouse with a gesture button found. Nothing to restore (the divert also clears itself when the mouse reconnects).")
        }
        return failed == 0 ? 0 : 1
    }

    // MARK: check-permissions

    static func checkPermissions(request: Bool) -> Int32 {
        let input = Permissions.inputMonitoring()
        print("Input Monitoring: \(input.rawValue)")
        // The vendor HID++ interface often opens without the grant; test it directly.
        let interfaces = DeviceWatcher().currentInterfaces()
        var blocked = false
        for iface in interfaces {
            let transport = IOKitTransport(device: iface.device, info: iface.info)
            do {
                try transport.open()
                transport.close()
                print("  opened \(iface.info.tag): ok")
            } catch {
                print("  opened \(iface.info.tag): \(error)")
                if case IOKitTransport.Failure.notPermitted = error { blocked = true }
            }
        }
        if interfaces.isEmpty { print("  (no HID++ interface present to test)") }
        if blocked {
            print("  " + Permissions.inputMonitoringHelp)
            if request { print("  request: \(Permissions.requestInputMonitoring() ? "granted" : "not granted")") }
        }

        let trusted = Permissions.accessibilityTrusted(prompt: request)
        print("Accessibility: \(trusted ? "granted" : "not granted") (only needed for keystroke actions)")
        if !trusted && !request { print("  Run 'gesturebtn check-permissions --request' to show the macOS prompt.") }
        print("Executable: \(Permissions.executablePath)")
        return blocked ? 1 : 0
    }

    // MARK: check-config

    static func checkConfig(path: String) -> Int32 {
        do {
            let config = try Config.load(path: path)
            print("\(path): OK")
            for line in describe(config) { print("  " + line) }
            return 0
        } catch {
            print("\(path): \(error)")
            return 78
        }
    }

    static func describe(_ c: Config) -> [String] {
        func show(_ a: Action?) -> String { a?.description ?? "(nothing)" }
        var lines: [String] = []
        if c.gestures.enabled {
            lines.append("mode: gestures (hold and swipe; threshold \(c.gestures.threshold))")
            for g in Gesture.allCases { lines.append("  \(g.rawValue): \(show(c.gestures[g]))") }
        } else {
            lines.append("mode: press/release")
            lines.append("  onPress:   \(show(c.gestureButton.onPress))")
            lines.append("  onRelease: \(show(c.gestureButton.onRelease))")
        }
        lines.append("watchdog: " + (c.watchdogSeconds == 0 ? "off" : "every \(c.watchdogSeconds) s"))
        lines.append("log level: \(c.logLevel.rawValue)")
        if c.needsAccessibility { lines.append("needs Accessibility (keystroke actions)") }
        return lines
    }

    private static func describeProbeError(_ error: Error) -> String {
        switch error {
        case HIDPPError.hidpp10(0x08): return "not paired"
        case HIDPPError.hidpp10(0x09): return "paired, not reachable (off or asleep)"
        case HIDPPError.timeout: return "no answer (timed out)"
        default: return "\(error)"
        }
    }

    private static func printReport(_ r: DeviceReport, label: String) {
        print("  \(label): \(r.name ?? "unnamed device")  HID++ \(r.protocolVersion)")
        guard r.protocolVersion.major >= 2 else { return }
        let features = [FeatureID.reprogControlsV4, FeatureID.wirelessDeviceStatus, FeatureID.deviceName].map { id in
            "\(FeatureID.name(id)) " + (r.featureIndices[id].map { "@ 0x\(hex8($0))" } ?? "absent")
        }
        print("    features: \(features.joined(separator: ", "))")
        guard !r.controls.isEmpty else { return }
        print("    controls (\(r.controls.count)):")
        print("      CID     TID     divert persist rawXY virtual reprog  name")
        for c in r.controls {
            func yn(_ b: Bool) -> String { b ? "yes" : "no " }
            print("      0x\(hex16(c.cid))  0x\(hex16(c.tid))  \(yn(c.divertCapable))    \(yn(c.persistCapable))     \(yn(c.rawXYCapable))   \(yn(c.isVirtual))     \(yn(c.reprogrammable))     \(ControlID.name(c.cid) ?? "")")
        }
        if let g = r.gestureControl {
            var line = "    gesture button 0x00C3: divert-capable \(g.divertCapable ? "yes" : "no"), rawXY-capable \(g.rawXYCapable ? "yes" : "no")"
            if let rep = r.gestureReporting {
                line += "; now: diverted \(rep.diverted ? "yes" : "no"), rawXY \(rep.rawXYDiverted ? "yes" : "no"), remap 0x\(hex16(rep.remap))"
            }
            print(line)
        }
    }
}

/// HID++ 1.0 register access on a receiver (device index 0xFF, short reports).
@MainActor
enum ReceiverRegisters {
    static func read(_ session: HIDPPSession, address: UInt8) async throws -> [UInt8] {
        let request = HIDPPPacket(shortDeviceIndex: HIDPP.directDeviceIndex, subID: HIDPP.SubID.getRegister, address: address)
        return try await session.send(request).params
    }

    static func write(_ session: HIDPPSession, address: UInt8, value: [UInt8]) async throws {
        let request = HIDPPPacket(shortDeviceIndex: HIDPP.directDeviceIndex, subID: HIDPP.SubID.setRegister, address: address, params: value)
        _ = try await session.send(request)
    }

    static func notificationFlags(_ session: HIDPPSession) async throws -> UInt32 {
        let p = try await read(session, address: HIDPP.Register.notifications)
        return (UInt32(p[0]) << 16) | (UInt32(p[1]) << 8) | UInt32(p[2])
    }

    static func setNotificationFlags(_ session: HIDPPSession, _ flags: UInt32) async throws {
        try await write(session, address: HIDPP.Register.notifications,
                        value: [UInt8((flags >> 16) & 0xFF), UInt8((flags >> 8) & 0xFF), UInt8(flags & 0xFF)])
    }
}
