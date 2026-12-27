import XCTest

/// Headless tests for the preset Night Shift capture (#370).
final class DisplayPresetNightShiftTests: XCTestCase {
    /// Night Shift off is a stored value, so applying the preset turns Night Shift off.
    func testNightShiftOffRoundTripsAsIncluded() throws {
        var preset = DisplayPreset(name: "Day", icon: "sun.max", displays: [DisplayPresetEntry(displayUUID: "ABC")])
        preset.nightShift = false
        let decoded = try roundTrip(preset)
        XCTAssertTrue(decoded.includes(.nightShift))
        XCTAssertEqual(decoded.nightShift, false)
    }
}
