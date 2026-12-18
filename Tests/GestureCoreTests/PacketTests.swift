import Testing
@testable import GestureCore

/// Parses "11 FF 00 0A …" into bytes, zero-padding long reports to 20 bytes.
func bytes(_ hex: String) -> [UInt8] {
    var b = hex.split(separator: " ").map { UInt8($0, radix: 16)! }
    let target = b.first == 0x10 ? 7 : 20
    if b.count < target { b += [UInt8](repeating: 0, count: target - b.count) }
    return b
}

@Suite struct PacketTests {
    @Test func encodesLongRequestPaddedTo20Bytes() {
        let p = HIDPPPacket(deviceIndex: 0xFF, featureIndex: 0x00, functionID: 0, softwareID: 0xA, params: [0x1B, 0x04])
        #expect(p.encoded() == bytes("11 FF 00 0A 1B 04"))
        #expect(p.encoded().count == 20)
    }

    @Test func encodesShortReport() {
        let p = HIDPPPacket(shortDeviceIndex: 0xFF, subID: 0x80, address: 0x00, params: [0x00, 0x01, 0x00])
        #expect(p.encoded() == [0x10, 0xFF, 0x80, 0x00, 0x00, 0x01, 0x00])
    }

    @Test func roundTripsFixtures() {
        let fixtures = [
            "11 FF 00 0A 1B 04",                 // getFeature(0x1B04)
            "11 FF 00 0A 09 00 05",              // its response
            "11 FF 09 3A 00 C3 03 00 00",        // setCidReporting divert
            "11 FF 09 00 00 C3",                 // gesture button pressed
            "11 FF 09 10 FF F6 00 03",           // rawXY
            "11 FF FF 09 3A 02",                 // HID++ 2.0 error
            "10 02 8F 09 3A 09 00",              // receiver error
        ]
        for f in fixtures {
            let raw = bytes(f)
            #expect(HIDPPPacket.decode(raw)?.encoded() == raw, "\(f)")
        }
    }

    @Test func splitsFunctionAndSoftwareID() throws {
        let p = try #require(HIDPPPacket.decode(bytes("11 FF 09 3A 00 C3 03")))
        #expect(p.functionID == 3)
        #expect(p.softwareID == 0xA)
        #expect(!p.isEvent)
        let event = try #require(HIDPPPacket.decode(bytes("11 FF 09 00 00 C3")))
        #expect(event.isEvent)
    }

    @Test func ignoresNonHIDPPReports() {
        #expect(HIDPPPacket.decode([0x20, 0x01, 0x02, 0x03, 0x04]) == nil)
        #expect(HIDPPPacket.decode([0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]) == nil)
        #expect(HIDPPPacket.decode([0x11, 0xFF, 0x00]) == nil)
        #expect(HIDPPPacket.decode([]) == nil)
    }

    @Test func padsShortInput() throws {
        let p = try #require(HIDPPPacket.decode([0x11, 0xFF, 0x09, 0x00, 0x00, 0xC3]))
        #expect(p.params.count == 16)
    }

    @Test func recognizesHIDPP20Error() throws {
        let request = HIDPPPacket(deviceIndex: 0xFF, featureIndex: 0x09, functionID: 3, softwareID: 0xA, params: [0x00, 0xC3, 0x03])
        let reply = try #require(HIDPPPacket.decode(bytes("11 FF FF 09 3A 02")))
        #expect(reply.isError)
        #expect(reply.error(for: request) == .hidpp20(code: 2))
        #expect(!reply.isResponse(to: request))
    }

    @Test func recognizesHIDPP10Error() throws {
        let request = HIDPPPacket(deviceIndex: 0x02, featureIndex: 0x09, functionID: 3, softwareID: 0xA)
        let reply = try #require(HIDPPPacket.decode(bytes("10 02 8F 09 3A 09 00")))
        #expect(reply.error(for: request) == .hidpp10(code: 9))
        #expect(HIDPPError.hidpp10(code: 9).isDeviceUnreachable)
    }

    @Test func errorForAnotherRequestDoesNotMatch() throws {
        let request = HIDPPPacket(deviceIndex: 0xFF, featureIndex: 0x09, functionID: 3, softwareID: 0xA)
        let otherFunction = try #require(HIDPPPacket.decode(bytes("11 FF FF 09 2A 02")))
        let otherFeature = try #require(HIDPPPacket.decode(bytes("11 FF FF 05 3A 02")))
        let otherDevice = try #require(HIDPPPacket.decode(bytes("11 01 FF 09 3A 02")))
        #expect(otherFunction.error(for: request) == nil)
        #expect(otherFeature.error(for: request) == nil)
        #expect(otherDevice.error(for: request) == nil)
    }

    @Test func matchesResponseAcrossReportIDs() throws {
        let request = HIDPPPacket(deviceIndex: 0x01, featureIndex: 0x00, functionID: 1, softwareID: 0xA)
        let shortReply = try #require(HIDPPPacket.decode(bytes("10 01 00 1A 04 05 7F")))
        #expect(shortReply.isResponse(to: request))
        let event = try #require(HIDPPPacket.decode(bytes("11 01 00 10 04 05")))
        #expect(!event.isResponse(to: request))
    }

    @Test func longReportWithFeature8FIsNotAnError() throws {
        let p = try #require(HIDPPPacket.decode(bytes("11 FF 8F 00 01 02 03")))
        #expect(!p.isError)
    }
}
