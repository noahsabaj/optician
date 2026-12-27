import Foundation

/// The bytes of a DDC/CI request and the check of its reply, the same on both kinds of Mac. A message here has no
/// 0x51 sub-address in front: IOAVService takes that as an argument, the Intel call wants it in the buffer.
enum DDCPacket {
    /// Starts from the address: 0x50 for a reply, 0x6E and the sub-address for a request.
    static func checksum(_ address: UInt8, _ bytes: some Sequence<UInt8>) -> UInt8 { bytes.reduce(address, ^) }

    static func message(_ payload: [UInt8]) -> [UInt8] { payload + [checksum(0x6E ^ 0x51, payload)] }

    /// Set VCP.
    static func set(_ code: UInt8, _ value: UInt16) -> [UInt8] {
        message([0x84, 0x03, code, UInt8(value >> 8), UInt8(value & 0xFF)])
    }

    /// Get VCP.
    static func get(_ code: UInt8) -> [UInt8] { message([0x82, 0x01, code]) }

    enum Reply: Equatable { case value(current: UInt16, max: UInt16), bad(String) }

    /// Eleven bytes: [0x6E, len 0x88, 0x02, result, VCP echo, type, maxHi, maxLo, curHi, curLo, checksum]. A monitor
    /// can ack the read yet return stale EDID bytes or a null frame, so nothing is trusted before the signature, the
    /// echo and the checksum (docs/ddc-notes.md).
    static func reply(_ bytes: [UInt8], to code: UInt8) -> Reply {
        guard bytes[0] == 0x6E,     // source address
              bytes[2] == 0x02,     // Get VCP Feature Reply opcode
              bytes[3] == 0x00,     // result code: no error
              bytes[4] == code else {
            let head = bytes.prefix(6).map { String(format: "%02X", $0) }.joined(separator: " ")
            return .bad("bad reply header [\(head)] (null frame, echo, or stale EDID bytes)")
        }
        // The header alone is weak: a wedged controller can pass it with garbage values.
        guard checksum(0x50, bytes[0...9]) == bytes[10] else { return .bad("bad reply checksum") }
        let max = UInt16(bytes[6]) << 8 | UInt16(bytes[7]), current = UInt16(bytes[8]) << 8 | UInt16(bytes[9])
        // Max 0 would make every write 0. Input select has no scale and some monitors report 0 for it.
        guard max > 0 || code == DDCInputSource.vcp else { return .bad("reply carries max 0") }
        return .value(current: current, max: max)
    }
}
