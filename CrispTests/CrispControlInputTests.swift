import XCTest

/// crispctl's input commands (#196): which display they reach, and which they refuse.
final class CrispControlInputTests: XCTestCase {
    private let display = CrispControlDisplay.aoc

    func testInputCommandsResolveTheDisplayAndPassTheTypedInput() {
        let list = CrispControlModel.handle(#"{"command":"listInputs","selector":"7"}"#, displays: [display])
        XCTAssertEqual(list.inputListDisplayID, display.id)
        let set = CrispControlModel.handle(
            #"{"command":"setInput","selector":"37d8832a-2d66-02ca-b9f7-8f30a301b230","input":"0x11"}"#,
            displays: [display]
        )
        XCTAssertEqual(set.inputChange, .init(displayID: display.id, input: "0x11"))
    }

    func testInputListEncodesCurrentAsNumberOrNull() throws {
        let cases: [(Int?, NSObject)] = [(17, NSNumber(value: 17)), (nil, NSNull())]
        for (current, expected) in cases {
            let response = CrispControlResponse(inputs: .init(
                displayID: display.id, uuid: "U", current: current, inputs: [.init(value: 17, name: "HDMI 1")]
            ))
            let data = CrispControlModel.encode(response)
            let inputs = try XCTUnwrap(jsonObject(data)["inputs"] as? [String: Any])
            XCTAssertEqual(inputs["current"] as? NSObject, expected)
            XCTAssertEqual(try JSONDecoder().decode(CrispControlResponse.self, from: data), response)
        }
    }

    func testInputListDecodesOlderRepliesWithoutCurrent() throws {
        let reply = #"{"ok":true,"inputs":{"displayID":7,"uuid":"U","inputs":[]}}"#
        let decoded = try JSONDecoder().decode(CrispControlResponse.self, from: Data(reply.utf8))
        XCTAssertEqual(decoded.inputs, .init(displayID: 7, uuid: "U", current: nil, inputs: []))
    }

    /// Inputs go over the display's DDC channel: a held display has none until it is
    /// reconnected, and the built-in panel has none at all.
    func testInputCommandsRefuseDisplaysWithoutAChannel() {
        let builtin = CrispControlDisplay(id: 1, name: "Built-in", brightness: 50, isBuiltin: true, uuid: "B")
        assertRefused([
            (#"{"command":"listInputs","selector":"9"}"#, "display is not connected; 'display connect' switches it back to this Mac"),
            (#"{"command":"setInput","selector":"1","input":"hdmi1"}"#, "the built-in display has no inputs"),
            (#"{"command":"setInput","selector":"7"}"#, "input is required"),
            (#"{"command":"listInputs"}"#, "display is required")
        ]) { CrispControlModel.handle($0, displays: [display, .held, builtin]) }
    }
}
