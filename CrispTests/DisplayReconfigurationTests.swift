import XCTest
import CoreGraphics

/// CoreGraphics calls back once per display; these are the sets of calls one change makes.
final class DisplayReconfigurationTests: XCTestCase {
    private func change(_ calls: [(CGDirectDisplayID, CGDisplayChangeSummaryFlags)]) -> DisplayReconfiguration {
        var change = DisplayReconfiguration()
        for (id, flags) in calls { change.add(flags, for: id) }
        return change
    }

    func testAPlugInRefreshesAndRestoresOnlyTheNewDisplay() {
        let plug = change([(1, .movedFlag), (2, [.addFlag, .setModeFlag])])
        XCTAssertTrue(plug.needsRefresh)
        XCTAssertTrue(plug.isNew(2))
        XCTAssertTrue(plug.needsColorRestore(2))
        XCTAssertFalse(plug.isNew(1))
        XCTAssertFalse(plug.needsColorRestore(1))
    }

    func testAnUnplugRefreshesTheListAndNoModes() {
        let unplug = change([(2, .removeFlag)])
        XCTAssertTrue(unplug.needsRefresh)
        XCTAssertFalse(unplug.needsModes)
        XCTAssertFalse(unplug.needsColorRestore(2))
    }

    func testANewRateReadsOnlyTheModes() {
        let rate = change([(1, .setModeFlag)])
        XCTAssertFalse(rate.needsRefresh)
        XCTAssertTrue(rate.needsModes)
        XCTAssertTrue(rate.needsColorRestore(1))
    }

    /// A monitor left of the main one moves when its size changes: both come in one call, and both count.
    func testANewSizeThatMovesTheDisplayReadsTheModesToo() {
        let size = change([(2, [.setModeFlag, .movedFlag])])
        XCTAssertTrue(size.needsRefresh)
        XCTAssertTrue(size.needsModes)
        XCTAssertTrue(size.needsColorRestore(2))
        XCTAssertFalse(size.isNew(2))
    }

    /// Another main display and nothing else: the main flag is read with the modes.
    func testAnotherMainDisplayReadsTheModes() {
        XCTAssertFalse(change([(1, .setMainFlag), (2, .setMainFlag)]).needsRefresh)
        XCTAssertTrue(change([(1, .setMainFlag), (2, .setMainFlag)]).needsModes)
    }

    /// The menu offers Disconnect by how many screens would be left lit.
    func testAMirrorOrADisplayTurnedOffChangesWhatCanBeDone() {
        XCTAssertTrue(change([(1, .setModeFlag), (2, .mirrorFlag)]).changesUse)
        XCTAssertTrue(change([(2, .disabledFlag)]).changesUse)
        XCTAssertFalse(change([(1, .setModeFlag), (2, .movedFlag)]).changesUse)
    }

    /// Two calls for one display add up.
    func testCallsForOneDisplayAddUp() {
        let both = change([(2, .removeFlag), (2, .addFlag)])
        XCTAssertTrue(both.needsRefresh)
        XCTAssertTrue(both.isNew(2))
        XCTAssertFalse(both.isEmpty)
        XCTAssertTrue(DisplayReconfiguration().isEmpty)
    }
}
