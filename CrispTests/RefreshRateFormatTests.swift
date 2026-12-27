import XCTest

/// Headless tests for the refresh-rate label formatter.
final class RefreshRateFormatTests: XCTestCase {
    func testLabels() {
        let cases: [(rate: Double, label: String, why: String)] = [
            (0, "60Hz", "display default, not a placeholder"), (-1, "60Hz", "should not occur, still no garbage"),
            (60, "60Hz", "whole"), (144, "144Hz", "whole"), (30, "30Hz", "whole"),
            (59.999, "60Hz", "float noise around a whole rate"), (60.005, "60Hz", "float noise around a whole rate"),
            (59.94, "59.94Hz", "NTSC keeps two decimals, not 60"), (29.97, "29.97Hz", "NTSC"), (119.88, "119.88Hz", "NTSC"),
            (23.976, "23.98Hz", "cinema, not 24"), (47.952, "47.95Hz", "cinema, doubled")
        ]
        for (rate, label, why) in cases { XCTAssertEqual(RefreshRateFormat.label(rate), label, "\(rate): \(why)") }
    }
}
