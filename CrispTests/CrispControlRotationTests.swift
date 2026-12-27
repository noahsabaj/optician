import XCTest

/// crispctl's rotation commands (#258): which displays they reach, and which they refuse.
final class CrispControlRotationTests: XCTestCase {
    private func handle(_ request: String, displays: [CrispControlDisplay] = [.aoc]) -> CrispControlResult {
        CrispControlModel.handle(request, displays: displays, rotation: { $0 == 7 ? 90 : nil })
    }

    func testRotationIsReadAndOnlyAnotherRotationIsAChange() {
        XCTAssertEqual(handle(#"{"command":"getRotation","selector":"7"}"#).response.rotation, .init(displayID: 7, degrees: 90))
        XCTAssertEqual(handle(#"{"command":"setRotation","selector":"7","rotation":180}"#).rotationChange,
                       .init(displayID: 7, degrees: 180))
        let same = handle(#"{"command":"setRotation","selector":"7","rotation":90}"#)
        XCTAssertTrue(same.response.ok)
        XCTAssertNil(same.rotationChange)
    }

    func testRotationRefusesWhatThePanelHasNoRowFor() {
        let virtual = CrispControlDisplay(id: 8, name: "Virtual", brightness: 50, isBuiltin: false, uuid: "V")
        assertRefused([
            (#"{"command":"getRotation","selector":"8"}"#, "rotation is not available for this display"),
            (#"{"command":"getRotation","selector":"9"}"#, "display is not connected"),
            (#"{"command":"setRotation","selector":"7","rotation":45}"#, "rotation must be 0, 90, 180 or 270"),
            (#"{"command":"getRotation"}"#, "display is required")
        ]) { handle($0, displays: [.aoc, virtual, .held]) }
    }

    func testParserTakesOnlyTheFourRotations() {
        XCTAssertEqual(CrispControlCLIModel.parse(arguments: ["display", "rotation", "set", "7", "270"]),
                       .request(.init(command: .setRotation, selector: "7", rotation: 270)))
        XCTAssertEqual(CrispControlCLIModel.parse(arguments: ["display", "rotation", "set", "7", "45"]),
                       .failure("usage: crispctl display rotation set <display> 0|90|180|270"))
    }
}
