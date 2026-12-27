import XCTest

/// Headless tests for the preset Image Adjustment capture (#188).
final class DisplayPresetImageAdjustmentTests: XCTestCase {
    /// A captured neutral adjustment stays included, so applying it resets the display.
    func testNeutralImageAdjustmentRoundTripsAsIncluded() throws {
        let entry = DisplayPresetEntry(displayUUID: "ABC", imageAdjustment: GammaAdjustment())
        let preset = DisplayPreset(name: "Day", icon: "sun.max", displays: [entry])
        let decoded = try roundTrip(preset)
        XCTAssertTrue(decoded.includes(.imageAdjustment))
        XCTAssertEqual(decoded.displays.first?.imageAdjustment, GammaAdjustment())
    }

    /// A preset fades to its adjustment: values blend, invert waits for the last step.
    func testFadeStepsBlendValuesAndEndOnTheTarget() {
        let night = GammaAdjustment(contrast: -40, colorTemperature: 60, quantizationLevels: 16, isInverted: true)
        let half = GammaAdjustment().interpolated(to: night, fraction: 0.5)
        XCTAssertEqual(half.contrast, -20)
        XCTAssertEqual(half.colorTemperature, 30)
        XCTAssertEqual(half.quantizationLevels, 136)
        XCTAssertFalse(half.isInverted)
        XCTAssertEqual(GammaAdjustment().interpolated(to: night, fraction: 1), night)
    }
}
