import XCTest

/// Headless tests for the preset HDR capture (#198).
final class DisplayPresetHDRTests: XCTestCase {
    /// HDR off is a stored value, so applying the preset turns HDR off.
    func testHDROffRoundTripsAsIncluded() throws {
        let entries = [DisplayPresetEntry(displayUUID: "ABC", hdr: false),
                       DisplayPresetEntry(displayUUID: "DEF")]
        let preset = DisplayPreset(name: "Day", icon: "sun.max", displays: entries)
        let decoded = try roundTrip(preset)
        XCTAssertTrue(decoded.includes(.hdr))
        XCTAssertEqual(decoded.displays.map(\.hdr), [false, nil])
    }
}
