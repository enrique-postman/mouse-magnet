import Testing
@testable import GestureCore

@Suite struct ReprogControlsTests {
    @Test func decodesEmptyButtonList() {
        #expect(ReprogControls.decodeDivertedButtons([UInt8](repeating: 0, count: 16)) == [])
    }

    @Test func decodesOneButton() {
        #expect(ReprogControls.decodeDivertedButtons(Array(bytes("11 FF 09 00 00 C3")[4...])) == [0x00C3])
    }

    @Test func decodesFourButtons() {
        let params: [UInt8] = [0x00, 0xC3, 0x00, 0xC4, 0x00, 0x53, 0x00, 0x56, 0x00, 0x50] + [UInt8](repeating: 0, count: 6)
        #expect(ReprogControls.decodeDivertedButtons(params) == [0xC3, 0xC4, 0x53, 0x56])
    }

    @Test func stopsAtFirstZeroCID() {
        let params: [UInt8] = [0x00, 0xC3, 0x00, 0x00, 0x00, 0xC4] + [UInt8](repeating: 0, count: 10)
        #expect(ReprogControls.decodeDivertedButtons(params) == [0xC3])
    }

    @Test func decodesSignedRawXY() {
        let (dx, dy) = ReprogControls.decodeRawXY(Array(bytes("11 FF 09 10 FF F6 00 03")[4...]))
        #expect(dx == -10)
        #expect(dy == 3)
    }

    @Test func reportingFlags() {
        // Divert only, on a control without rawXY support (plan §5.5 MVP value).
        #expect(ReprogControls.reportingFlags(divert: true, rawXY: false, rawXYCapable: false) == 0x03)
        // Divert + rawXY for gestures.
        #expect(ReprogControls.reportingFlags(divert: true, rawXY: true, rawXYCapable: true) == 0x33)
        // Divert, explicitly clearing any old rawXY divert.
        #expect(ReprogControls.reportingFlags(divert: true, rawXY: false, rawXYCapable: true) == 0x23)
        // Undivert / restore.
        #expect(ReprogControls.reportingFlags(divert: false, rawXY: false, rawXYCapable: true) == 0x22)
        #expect(ReprogControls.reportingFlags(divert: false, rawXY: true, rawXYCapable: true) == 0x22)
        #expect(ReprogControls.reportingFlags(divert: false, rawXY: false, rawXYCapable: false) == 0x02)
    }

    @Test func parsesCidInfo() throws {
        // MX Master 3S gesture button: divertable, persistable, virtual-ish flags vary; rawXY in flags2.
        let info = try #require(CidInfo(params: [0x00, 0xC3, 0x00, 0xA9, 0x70, 0x00, 0x03, 0x1F, 0x01, 0x00]))
        #expect(info.cid == 0x00C3)
        #expect(info.tid == 0x00A9)
        #expect(info.divertCapable)
        #expect(info.persistCapable)
        #expect(info.reprogrammable)
        #expect(!info.isVirtual)
        #expect(info.rawXYCapable)
        #expect(CidInfo(params: [0x00, 0xC3]) == nil)
    }

    @Test func parsesCidReporting() throws {
        let r = try #require(CidReporting(params: [0x00, 0xC3, 0x11, 0x00, 0x00]))
        #expect(r.diverted)
        #expect(r.rawXYDiverted)
        #expect(!r.persistentlyDiverted)
        #expect(r.remap == 0)
    }
}

@Suite struct ButtonStateTrackerTests {
    @Test func pressThenRelease() {
        var t = ButtonStateTracker()
        #expect(t.update([0xC3]) == [.pressed(0xC3)])
        #expect(t.update([]) == [.released(0xC3)])
    }

    @Test func overlappingButtons() {
        var t = ButtonStateTracker()
        #expect(t.update([0xC3]) == [.pressed(0xC3)])
        #expect(t.update([0xC3, 0xC4]) == [.pressed(0xC4)])
        #expect(t.update([0xC4]) == [.released(0xC3)])
        #expect(t.update([]) == [.released(0xC4)])
    }

    @Test func duplicateEventsProduceNoEdges() {
        var t = ButtonStateTracker()
        _ = t.update([0xC3])
        #expect(t.update([0xC3]) == [])
        _ = t.update([])
        #expect(t.update([]) == [])
    }

    @Test func releasesComeBeforePresses() {
        var t = ButtonStateTracker()
        _ = t.update([0xC3])
        #expect(t.update([0xC4]) == [.released(0xC3), .pressed(0xC4)])
    }

    @Test func resetReleasesEverything() {
        var t = ButtonStateTracker()
        _ = t.update([0xC3, 0xC4])
        #expect(t.reset() == [.released(0xC3), .released(0xC4)])
        #expect(t.pressed.isEmpty)
    }
}

@Suite struct GestureClassifierTests {
    func run(_ deltas: [(Int16, Int16)], threshold: Int = 50) -> Gesture {
        var c = GestureClassifier(threshold: threshold)
        c.begin()
        for (dx, dy) in deltas { c.add(dx: dx, dy: dy) }
        return c.end()
    }

    @Test func tap() {
        #expect(run([]) == .tap)
        #expect(run([(3, -2), (5, 4), (-1, 0)]) == .tap)
    }

    @Test func directions() {
        #expect(run(Array(repeating: (0, -10), count: 8)) == .up)
        #expect(run(Array(repeating: (1, 10), count: 8)) == .down)
        #expect(run(Array(repeating: (-10, 2), count: 8)) == .left)
        #expect(run(Array(repeating: (10, -3), count: 8)) == .right)
    }

    @Test func diagonalTieGoesVertical() {
        #expect(run([(40, 40)]) == .down)
        #expect(run([(-40, -40)]) == .up)
    }

    @Test func ignoresDeltasWhenNotTracking() {
        var c = GestureClassifier()
        c.add(dx: 500, dy: 0)
        c.begin()
        #expect(c.end() == .tap)
    }
}
