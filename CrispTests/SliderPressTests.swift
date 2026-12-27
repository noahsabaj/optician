import XCTest

final class SliderPressTests: XCTestCase {
    func testAClickWritesNothingAndGlides() {
        var press = SliderPress()
        press.began()
        XCTAssertFalse(press.changed(), "a click changes the value once")
        XCTAssertTrue(press.ended())
        XCTAssertTrue(press.isGliding)
        XCTAssertFalse(press.isDragging)
    }

    func testADragWritesFromItsSecondChange() {
        var press = SliderPress()
        press.began()
        XCTAssertEqual([press.changed(), press.changed(), press.changed()], [false, true, true])
        XCTAssertFalse(press.ended())
        XCTAssertFalse(press.isGliding)
        press.began()
        XCTAssertFalse(press.changed(), "the next press starts over")
    }

    /// The thumb is moved from outside too, by a fade or a key.
    func testAChangeWithoutAPressIsNotWritten() {
        var press = SliderPress()
        XCTAssertFalse(press.changed())
        XCTAssertFalse(press.changed())
        XCTAssertTrue(press.follows(30, thumb: 50))
    }

    func testTheThumbHoldsUntilTheFadeLands() {
        var press = SliderPress()
        press.began()
        XCTAssertFalse(press.follows(30, thumb: 50), "the pointer has it")
        _ = press.changed()
        _ = press.ended()
        XCTAssertFalse(press.follows(40, thumb: 50))
        XCTAssertTrue(press.isGliding)
        XCTAssertFalse(press.follows(49.5, thumb: 50), "landed: from the next change on it follows")
        XCTAssertFalse(press.isGliding)
        XCTAssertTrue(press.follows(60, thumb: 50))
    }

    func testAFadeThatNeverLandsLetsGo() {
        var press = SliderPress()
        press.began()
        _ = press.ended()
        press.glideEnded()
        XCTAssertTrue(press.follows(20, thumb: 50))
    }
}
