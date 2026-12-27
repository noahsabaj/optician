import XCTest

/// The saved form of an image adjustment: what is on disk since Crisp 1.0 must keep loading.
final class GammaAdjustmentTests: XCTestCase {
    private let onDisk: [String: Any] = [
        "contrast": 12.5, "gammaVal": -40.0, "gain": 3.0, "colorTemperature": 60.0,
        "rGamma": 1.0, "gGamma": 2.0, "bGamma": 3.0, "rGain": 4.0, "gGain": 5.0, "bGain": 6.0,
        "quantizationLevels": 16, "isInverted": true, "isPaused": false
    ]
    private let adjustment = GammaAdjustment(
        contrast: 12.5, gammaVal: -40, gain: 3, colorTemperature: 60, rGamma: 1, gGamma: 2, bGamma: 3,
        rGain: 4, gGain: 5, bGain: 6, quantizationLevels: 16, isInverted: true)

    /// As XML, where a Bool, an Int and a Double read differently.
    private func xml(_ value: [String: Any]?) throws -> String {
        let data = try PropertyListSerialization.data(fromPropertyList: XCTUnwrap(value), format: .xml, options: 0)
        return try XCTUnwrap(String(data: data, encoding: .utf8))
    }

    func testSavedFormKeepsItsKeysAndTypes() throws {
        XCTAssertEqual(try xml(adjustment.saved), try xml(onDisk))
        XCTAssertEqual(GammaAdjustment(saved: onDisk), adjustment)
    }

    func testMissingValueReadsAsNeutral() {
        XCTAssertEqual(GammaAdjustment(saved: ["gain": 10.0]), GammaAdjustment(gain: 10))
    }

    func testPauseAloneIsNeutral() {
        XCTAssertTrue(GammaAdjustment(isPaused: true).isNeutral)
        XCTAssertFalse(GammaAdjustment(quantizationLevels: 255).isNeutral)
        XCTAssertFalse(GammaAdjustment(isInverted: true).isNeutral)
    }
}
