import XCTest

final class BrightnessBoostMathTests: XCTestCase {
    private typealias Math = BrightnessBoostMath

    func testSliderEndsAtTheHeadroomUpTo200() {
        // No meaningful headroom keeps the scale at 100; a little scales the boost region down.
        for (headroom, maximum) in [(1.0, 100.0), (1.04, 100), (1.3, 130), (16, 200)] {
            XCTAssertEqual(Math.sliderMax(potentialHeadroom: headroom), maximum, "\(headroom)")
        }
    }

    private func factor(_ brightness: Double, live: Double = 4, potential: Double = 16) -> Double {
        Math.overlayFactor(brightness: brightness, sliderMax: 200, currentEDR: live, potentialHeadroom: potential)
    }

    func testOverlayFactorRunsExponentiallyToTheLiveHeadroom() {
        for (brightness, expected) in [(50, 1.0), (100, 1), (100.001, 1), (150, 2), (200, 4)] {
            XCTAssertEqual(factor(brightness), expected, accuracy: 0.001, "\(brightness)")
        }
        XCTAssertEqual(factor(100), 1)
        // Headroom that sags (ABL, heat) eases the same slider position down, and is never exceeded.
        XCTAssertLessThan(factor(200, live: 2.5), factor(200))
        XCTAssertLessThanOrEqual(factor(200, live: 1.3), 1.3 + 0.001)
    }

    /// Before macOS has ramped the headroom up: a flat nudge, never the target worked out from it.
    func testOverlayFactorNudgesUntilHDRIsReady() {
        XCTAssertEqual(factor(101, live: 1), 1.12, accuracy: 0.001)
        XCTAssertEqual(factor(150, live: 1), 1.12, accuracy: 0.001)
        // A display that can never ramp gets no nudge.
        XCTAssertEqual(factor(150, live: 1, potential: 1), 1)
    }

    /// Externals: the gamma table's top, from a fixed luminance ceiling and not from what macOS reports.
    func testExternalBoostRunsExponentiallyToTheEncodedCeiling() {
        let ceiling = pow(Math.externalBoostCeilingLuminance, 1 / Math.externalDisplayGamma)
        // 2.5 washed out on hardware: mid-tones came out 7.5 times as bright.
        XCTAssertLessThan(ceiling, 2)
        for (brightness, expected) in [(50, 1), (100, 1), (100.001, 1), (150, ceiling.squareRoot()), (200, ceiling), (250, ceiling)] {
            XCTAssertEqual(Math.externalBoostFactor(brightness: brightness, sliderMax: 200), expected, accuracy: 0.001, "\(brightness)")
        }
    }
}
