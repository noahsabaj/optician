import XCTest

final class DisplayModeGeometryTests: XCTestCase {
    private typealias Geometry = DisplayModeGeometry

    /// The floor is 1280 by 720, inclusive, in either orientation.
    func testResolutionMenuEligibility() {
        for (width, height) in [(1280, 720), (1920, 1080), (3440, 1440), (3440, 1080), (1280, 1280)] {
            XCTAssertTrue(Geometry.isResolutionMenuEligible(width: width, height: height), "\(width)x\(height)")
            XCTAssertTrue(Geometry.isResolutionMenuEligible(width: height, height: width), "\(height)x\(width)")
        }
        for (width, height) in [(1280, 700), (1024, 768), (1200, 1200)] {
            XCTAssertFalse(Geometry.isResolutionMenuEligible(width: width, height: height), "\(width)x\(height)")
            XCTAssertFalse(Geometry.isResolutionMenuEligible(width: height, height: width), "\(height)x\(width)")
        }
    }

    /// A square mode goes with both.
    func testOrientation() {
        XCTAssertTrue(Geometry.hasSameOrientation(width: 1920, height: 1080, as: 2560, 1440))
        XCTAssertFalse(Geometry.hasSameOrientation(width: 1920, height: 1080, as: 1440, 2560))
        XCTAssertTrue(Geometry.hasSameOrientation(width: 1080, height: 1920, as: 1440, 2560))
        XCTAssertTrue(Geometry.hasSameOrientation(width: 1080, height: 1080, as: 1920, 1080))
        XCTAssertTrue(Geometry.hasSameOrientation(width: 1080, height: 1080, as: 1080, 1920))
    }

    func testNativeAspect() {
        /// Each mode as its size and how many pixels a point has.
        func aspect(_ modes: (Int, Int, scale: Int)...) -> Double {
            Geometry.nativeAspect(from: modes.map {
                Geometry(width: $0.0, height: $0.1, pixelWidth: $0.0 * $0.scale, pixelHeight: $0.1 * $0.scale)
            })
        }
        XCTAssertEqual(aspect((1920, 1080, scale: 1)), 1920.0 / 1080.0, accuracy: 0.001)
        XCTAssertEqual(aspect((1080, 1920, scale: 1)), 1080.0 / 1920.0, accuracy: 0.001)
        // A portrait display's own size counts, not the larger backing of a landscape HiDPI size.
        XCTAssertEqual(aspect((1440, 2560, scale: 1), (2560, 1440, scale: 2)), 1440.0 / 2560.0, accuracy: 0.001)
        // With HiDPI sizes only, the largest.
        XCTAssertEqual(aspect((2560, 1440, scale: 2), (1920, 1080, scale: 2)), 2560.0 / 1440.0, accuracy: 0.001)
        // 0 makes the callers skip the filter.
        XCTAssertEqual(aspect(), 0)
        XCTAssertEqual(aspect((1920, 0, scale: 1)), 0)
    }

    // MARK: - Notch detection (issue #63)

    func testNotchedPanelAspects() {
        // 14" MBP 3024x1964, 16" MBP 3456x2234, 13.6" Air 2560x1664, 15" Air 2880x1864
        for aspect in [3024.0 / 1964, 3456.0 / 2234, 2560.0 / 1664, 2880.0 / 1864] {
            XCTAssertTrue(Geometry.isNotchedPanelAspect(aspect), "\(aspect)")
        }
        // 16:10 Retina MBP, 16:9 11" Air, degenerate zero, rotated (portrait) notched panel
        for aspect in [2560.0 / 1600, 1366.0 / 768, 0, 1964.0 / 3024] {
            XCTAssertFalse(Geometry.isNotchedPanelAspect(aspect), "\(aspect)")
        }
    }

    func testNativeAspectFamilySplitsNotchedFromLetterboxed() {
        let native = 3024.0 / 1964.0
        // Notch-including sizes on the 14" panel
        for (width, height) in [(1512, 982), (2294, 1490), (3024, 1964)] {
            XCTAssertTrue(Geometry.matchesNativeAspect(width: width, height: height, nativeAspect: native), "\(width)x\(height)")
        }
        // Their 16:10 letterboxed twins, plus the 16:10-only sizes
        for (width, height) in [(1512, 945), (3024, 1890), (1280, 800), (1512, 0)] {
            XCTAssertFalse(Geometry.matchesNativeAspect(width: width, height: height, nativeAspect: native), "\(width)x\(height)")
        }
    }
}
