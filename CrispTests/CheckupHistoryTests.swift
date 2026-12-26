import Foundation
import XCTest

final class CheckupHistoryTests: XCTestCase {
    private func finding(_ topic: CheckupFinding.Topic, _ level: CheckupFinding.Level, _ technical: String = "a") -> CheckupFinding {
        CheckupFinding(topic: topic, level: level, title: "\(topic)", technical: technical)
    }

    func testADismissedSuggestionStaysAwayUntilItChanges() {
        var history = CheckupHistory()
        let small = finding(.size, .idea, "1920 → 2560"), color = finding(.color, .idea)
        history.dismiss(small, on: "dell")
        XCTAssertEqual(history.visible([small, color], on: "dell"), [color])
        XCTAssertEqual(history.visible([small], on: "lg"), [small], "another monitor")
        let other = finding(.size, .idea, "3360 → 2560")
        XCTAssertEqual(history.visible([other], on: "dell"), [other])
        history.restoreDismissed(on: "dell")
        XCTAssertEqual(history.visible([small], on: "dell"), [small])
    }

    func testWorseIsMeasuredAgainstTheLastRecord() {
        var history = CheckupHistory()
        XCTAssertEqual(history.worse([finding(.color, .problem)], on: "dell"), [], "nothing to compare with yet")
        history.record([finding(.color, .good), finding(.motion, .idea), finding(.sharpness, .good)], on: "dell")
        let now = [finding(.color, .problem), finding(.motion, .idea), finding(.sharpness, .good)]
        XCTAssertEqual(history.worse(now, on: "dell"), [.color])
        XCTAssertEqual(history.worse([finding(.motion, .problem)], on: "dell"), [.motion])
        XCTAssertEqual(history.worse([finding(.motion, .good)], on: "dell"), [], "better is not news")
    }

    func testSizeAndDismissedFindingsAreNeverNews() {
        var history = CheckupHistory()
        history.record([finding(.size, .good), finding(.color, .good)], on: "dell")
        XCTAssertEqual(history.worse([finding(.size, .idea)], on: "dell"), [], "only a person changes the size")
        let color = finding(.color, .idea)
        history.dismiss(color, on: "dell")
        XCTAssertEqual(history.worse([color], on: "dell"), [])
    }

    func testSurvivesARoundTrip() throws {
        var history = CheckupHistory()
        history.record([finding(.color, .good)], on: "dell")
        history.dismiss(finding(.size, .idea), on: "dell")
        XCTAssertEqual(try JSONDecoder().decode(CheckupHistory.self, from: JSONEncoder().encode(history)), history)
    }
}

final class BrightnessKeyMappingTests: XCTestCase {
    private typealias Mapping = BrightnessKeyMapping
    private let capsToControl: Mapping.Entry = [Mapping.source: 0x7_0000_0039, Mapping.destination: 0x7_0000_00E0]

    func testCoversTheKeysKeyboardsSend() {
        let sent = Mapping.entries.compactMap { $0[Mapping.source] }
        // F1 and F2 on a MacBook, on a Magic Keyboard (read from ioreg), and the USB standard's codes.
        for key: UInt64 in [0xFF_0000_0005, 0xFF_0000_0004, 0xFF01_0000_0021, 0xFF01_0000_0020, 0xC_0000_0070, 0xC_0000_006F] {
            XCTAssertTrue(sent.contains(key), String(key, radix: 16))
        }
        XCTAssertEqual(Set(Mapping.entries.compactMap { $0[Mapping.destination] }), [0x7_0000_006E, 0x7_0000_006F])
    }

    func testLeavesOtherRemapsAlone() throws {
        let with = try XCTUnwrap(Mapping.adding(to: [capsToControl]))
        XCTAssertEqual(with.first, capsToControl)
        XCTAssertEqual(with.count, 1 + Mapping.entries.count)
        XCTAssertEqual(Mapping.removing(from: with), [capsToControl])
        XCTAssertEqual(Mapping.adding(to: with), with, "adding twice changes nothing")
    }

    func testRefusesAKeySomeoneElseRemapped() {
        let theirs: Mapping.Entry = [Mapping.source: 0xFF01_0000_0021, Mapping.destination: 0x7_0000_003A]
        XCTAssertNil(Mapping.adding(to: [theirs]))
        XCTAssertEqual(Mapping.removing(from: [theirs]), [theirs])
    }
}
