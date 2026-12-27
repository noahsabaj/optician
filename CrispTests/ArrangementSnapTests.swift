import XCTest

/// The reporter's #259 shapes: a MacBook under a larger external, and side by side.
final class ArrangementSnapTests: XCTestCase {
    private let big = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    private let laptopWidth: CGFloat = 1512
    private let laptopHeight: CGFloat = 982
    private let edge: CGFloat = 200   // the 10 canvas point edge leeway at the desk's scale
    private let center: CGFloat = 80  // the 4 canvas point center leeway

    private func snap(_ rect: CGRect, _ others: [CGRect]) -> ArrangementSnap.Result {
        ArrangementSnap.snapped(rect, others: others, edgeThreshold: edge, centerThreshold: center)
    }

    func testStackedNearCenterLinesUpHorizontalCenters() {
        let below = CGRect(x: 560, y: 1440, width: laptopWidth, height: laptopHeight)
        let result = snap(below, [big])
        XCTAssertEqual(result.rect.midX, big.midX)
        XCTAssertEqual(result.rect.minY, big.maxY)
        XCTAssertEqual(result.centerGuide, ArrangementSnap.Guide(
            from: CGPoint(x: 1280, y: 0), to: CGPoint(x: 1280, y: 1440 + laptopHeight)))
    }

    func testSideBySideNearCenterLinesUpVerticalCenters() {
        let left = CGRect(x: -laptopWidth, y: 260, width: laptopWidth, height: laptopHeight)
        let result = snap(left, [big])
        XCTAssertEqual(result.rect.midY, big.midY)
        XCTAssertEqual(result.rect.maxX, big.minX)
        XCTAssertEqual(result.centerGuide, ArrangementSnap.Guide(
            from: CGPoint(x: -laptopWidth, y: 720), to: CGPoint(x: 2560, y: 720)))
    }

    /// Between the edge and center zones the display stays where it was dropped.
    func testOutsideBothLeewaysStaysPut() {
        let below = CGRect(x: 350, y: 1440, width: laptopWidth, height: laptopHeight)
        let result = snap(below, [big])
        XCTAssertEqual(result.rect, below)
        XCTAssertNil(result.centerGuide)
    }

    /// Edge alignment still works near an edge, with no guide.
    func testNearEdgeAlignsEdgeWithoutGuide() {
        let below = CGRect(x: 50, y: 1440, width: laptopWidth, height: laptopHeight)
        let result = snap(below, [big])
        XCTAssertEqual(result.rect.minX, 0)
        XCTAssertNil(result.centerGuide)
    }

    /// Same size: the edges and centers line up at once, and the guide shows it.
    func testEqualSizeShowsGuide() {
        let below = CGRect(x: 30, y: 1440, width: 2560, height: 1440)
        let result = snap(below, [big])
        XCTAssertEqual(result.rect.minX, 0)
        XCTAssertNotNil(result.centerGuide)
    }

    /// The #259 stack: external, MacBook centered under it, 1600x900 virtual display under that.
    func testThreeStackCentersTheBottomDisplayOnTheMiddleOne() {
        let middle = CGRect(x: 524, y: 1440, width: laptopWidth, height: laptopHeight)
        let virtual = CGRect(x: 470, y: 1440 + laptopHeight, width: 1600, height: 900)
        let result = snap(virtual, [big, middle])
        XCTAssertEqual(result.rect.midX, middle.midX)
        XCTAssertEqual(result.rect.minY, middle.maxY)
        XCTAssertNotNil(result.centerGuide)
    }

    /// A center alignment that would slide into a third display is dropped.
    func testCenterThatWouldOverlapAnotherDisplayIsDropped() {
        let left = CGRect(x: 0, y: 1440, width: 550, height: 600)
        let below = CGRect(x: 600, y: 1440, width: laptopWidth, height: laptopHeight)
        let result = snap(below, [big, left])
        XCTAssertNil(result.centerGuide)
        XCTAssertEqual(result.rect, below)
    }

    // MARK: layout on a canvas

    func testLayoutKeepsTheArrangementAndCentersIt() throws {
        let left = CGRect(x: -1000, y: 500, width: 1000, height: 1000)
        let right = CGRect(x: 0, y: 0, width: 3000, height: 2000)
        let layout = try XCTUnwrap(ArrangementLayout(
            screens: [left, right], canvas: CGSize(width: 420, height: 220), padding: 10, fill: 0.5))
        XCTAssertEqual(layout.scale, 0.05)
        XCTAssertEqual(layout.rects, [CGRect(x: 110, y: 85, width: 50, height: 50), CGRect(x: 160, y: 60, width: 150, height: 100)])
    }

    func testThereIsNoLayoutWithoutASize() {
        let canvas = CGSize(width: 400, height: 200)
        XCTAssertNil(ArrangementLayout(screens: [], canvas: canvas, padding: 0))
        XCTAssertNil(ArrangementLayout(screens: [CGRect(x: 10, y: 0, width: 0, height: 0)], canvas: canvas, padding: 0))
    }

    func testTouchingScreensDoNotOverlap() {
        let screen = CGRect(x: 0, y: 0, width: 100, height: 100)
        XCTAssertFalse(screen.overlaps(screen.offsetBy(dx: 100, dy: 0)))
        XCTAssertFalse(screen.overlaps(screen.offsetBy(dx: 0, dy: 300)))
        XCTAssertTrue(screen.overlaps(screen.offsetBy(dx: 99, dy: -99)))
    }
}
