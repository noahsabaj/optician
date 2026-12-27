import XCTest

/// The bytes on the wire. Every expected value here was printed by the code before both CPU types shared it.
final class DDCPacketTests: XCTestCase {
    private let good: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x4B, 0x8B]

    private func reply(_ change: (inout [UInt8]) -> Void) -> DDCPacket.Reply {
        var bytes = good
        change(&bytes)
        return DDCPacket.reply(bytes, to: 0x10)
    }

    private func badHeader(_ head: String) -> DDCPacket.Reply {
        .bad("bad reply header [\(head)] (null frame, echo, or stale EDID bytes)")
    }

    func testSetBytes() {
        XCTAssertEqual(DDCPacket.set(0x10, 75), [0x84, 0x03, 0x10, 0x00, 0x4B, 0xE3])
        XCTAssertEqual(DDCPacket.set(0x62, 0), [0x84, 0x03, 0x62, 0x00, 0x00, 0xDA])
        XCTAssertEqual(DDCPacket.set(0x60, 0x0F), [0x84, 0x03, 0x60, 0x00, 0x0F, 0xD7])
        XCTAssertEqual(DDCPacket.set(0x10, 0x1234), [0x84, 0x03, 0x10, 0x12, 0x34, 0x8E])
        XCTAssertEqual(DDCPacket.set(0xFF, 0xFFFF), [0x84, 0x03, 0xFF, 0xFF, 0xFF, 0x47])
    }

    func testGetBytes() {
        XCTAssertEqual(DDCPacket.get(0x10), [0x82, 0x01, 0x10, 0xAC])
        XCTAssertEqual(DDCPacket.get(0x62), [0x82, 0x01, 0x62, 0xDE])
        XCTAssertEqual(DDCPacket.get(0x60), [0x82, 0x01, 0x60, 0xDC])
    }

    func testAGoodReplyGivesBothValues() {
        XCTAssertEqual(DDCPacket.reply(good, to: 0x10), .value(current: 75, max: 100))
        // High bytes, as the AOC Q27G3XMN sends them.
        XCTAssertEqual(DDCPacket.reply([0x6E, 0x88, 0x02, 0x00, 0x60, 0x00, 0x20, 0x0E, 0x0F, 0x0F, 0xFA], to: 0x60),
                       .value(current: 0x0F0F, max: 0x200E))
        // The Intel read asks for a twelfth byte, which is not part of the reply.
        XCTAssertEqual(DDCPacket.reply(good + [0xAA], to: 0x10), .value(current: 75, max: 100))
    }

    func testEachWrongHeaderByteIsRefused() {
        XCTAssertEqual(reply { $0[0] = 0x6F }, badHeader("6F 88 02 00 10 00"))
        XCTAssertEqual(reply { $0[2] = 0xE3 }, badHeader("6E 88 E3 00 10 00"))
        XCTAssertEqual(reply { $0[3] = 0x01 }, badHeader("6E 88 02 01 10 00"))
        XCTAssertEqual(DDCPacket.reply(good, to: 0x62), badHeader("6E 88 02 00 10 00"))
    }

    func testANullFrameAndAStandbyMonitorAreRefusedByTheHeader() {
        XCTAssertEqual(reply { $0 = [0x6E, 0x80, 0xBE] + [UInt8](repeating: 0, count: 8) }, badHeader("6E 80 BE 00 00 00"))
        XCTAssertEqual(reply { $0 = [UInt8](repeating: 0, count: 11) }, badHeader("00 00 00 00 00 00"))
    }

    func testAWrongChecksumIsRefused() {
        XCTAssertEqual(reply { $0[10] ^= 1 }, .bad("bad reply checksum"))
        XCTAssertEqual(reply { $0[9] = 76 }, .bad("bad reply checksum"))
    }

    /// Max 0 would turn every write into 0; an input code has no scale, so there it is fine.
    func testMaxZeroIsOnlyGoodForTheInput() {
        XCTAssertEqual(DDCPacket.reply([0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x05, 0xA1], to: 0x10),
                       .bad("reply carries max 0"))
        XCTAssertEqual(DDCPacket.reply([0x6E, 0x88, 0x02, 0x00, 0x60, 0x00, 0x00, 0x00, 0x00, 0x11, 0xC5], to: 0x60),
                       .value(current: 0x11, max: 0))
    }
}
